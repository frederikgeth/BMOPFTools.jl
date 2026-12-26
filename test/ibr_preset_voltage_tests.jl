using Test, BMOPFTools, JSON3

# The nominal voltage a grid-code Volt-var/Volt-watt preset is for, and the one a
# unit reads. The presets are volts on a 230 V phase-to-neutral supply. Expected
# voltages follow from the connection: V phase to neutral, 2V between the legs of a
# split-phase supply, √3V between two phases of three. What the OPF does with a
# scaled curve is in `ibr_preset_voltage_opf_tests.jl`.

isdefined(@__MODULE__, :_pvf_net) || include("ibr_preset_voltage_fixture.jl")

const PVF_MISMATCH = "W.IBR.PRESET_VOLTAGE_MISMATCH"
const PVF_SCALED = "I.IBR.PRESET_SCALED"
const PVF_UNKNOWN = "W.IBR.PRESET_VOLTAGE_UNKNOWN"
const PVF_RULE = "AS_NZS_4777.2:2020_Aus_A"

_pvf_law(net, law="volt_var") = net["control_profile"]["cp"][law]
_pvf_entries(m) = [e for e in m.entries if e.component_type === :control_profile]
_pvf_findings(m) = [f for f in m.edit_findings if f.code in (PVF_MISMATCH, PVF_UNKNOWN)]
_pvf_volts(f) = f.detail["units"]["pv"]["v_nominal"]

@testset "Preset voltage — installed on its own nominal" begin
    # 220 V to 250 V (a 433 V transformer secondary) are 230 V networks.
    for v in (220.0, 230.0, 240.0, 250.0),
        (map, topology, reference) in ((["a", "n"], "SINGLE_PHASE", nothing),
            (["n", "a"], "SINGLE_PHASE", nothing), (["a", "b", "c", "n"], "FOUR_LEG", nothing),
            (["a", "b", "c", "n"], "FOUR_LEG", "PN_AVERAGED"), (["a", "b", "c", "n"], "FOUR_LEG", "PG_PER_PHASE"))
        law = reference === nothing ? Dict{String,Any}() : Dict{String,Any}("voltage_reference" => reference)
        for other_voltage in ("refuse", "scale")      # scaling leaves a matching curve alone
            net, m = _pvf_augment(_pvf_net(v, PVF_THREE, map; topology, law); other_voltage)
            @test _pvf_law(net)["breakpoints"] == PVF_VV
            @test _pvf_law(net, "volt_watt")["breakpoints"] == PVF_VW
            @test isempty(_pvf_findings(m))
            @test Set(e.rule for e in _pvf_entries(m)) == Set(PVF_RULE .* ["_volt_var_default", "_volt_watt_default"])
            @test all(e -> e.confidence === :standard, _pvf_entries(m))
        end
    end
end

const PVF_CASES = [
    # name, source volts, supply, terminal map, keywords, volts read per coil
    ("120 V leg", 120.0, PVF_SPLIT, ["a", "n"], (;), [120.0]),
    ("240 V between legs", 120.0, PVF_SPLIT, ["a", "b"], (;), [240.0]),
    ("127 V", 127.0, PVF_THREE, ["a", "n"], (;), [127.0]),
    ("277 V", 277.0, PVF_THREE, ["a", "n"], (;), [277.0]),
    ("254 V", 254.0, PVF_THREE, ["a", "n"], (;), [254.0]),
    ("208 V between phases", 120.0, PVF_THREE, ["a", "b"], (;), [sqrt(3) * 120]),
    ("400 V between phases", 230.0, PVF_THREE, ["a", "b"], (;), [sqrt(3) * 230]),
    ("400 V, three phases", 230.0, PVF_THREE, ["a", "b", "c", "n"],
     (topology="FOUR_LEG", law=Dict{String,Any}("voltage_reference" => "PP_PER_PHASE")), fill(sqrt(3) * 230, 3)),
    ("400 V, three phases averaged", 230.0, PVF_THREE, ["a", "b", "c", "n"],
     (topology="FOUR_LEG", law=Dict{String,Any}("voltage_reference" => "PP_AVERAGED")), fill(sqrt(3) * 230, 3)),
    ("11 kV", 11e3 / sqrt(3), PVF_THREE, ["a", "n"], (;), [11e3 / sqrt(3)]),
]

@testset "Preset voltage — refused on another nominal: $name" for (name, v, supply, map, kw, volts) in PVF_CASES
    net, m = _pvf_augment(_pvf_net(v, supply, map; kw...))
    @test !haskey(_pvf_law(net), "breakpoints") && !haskey(_pvf_law(net), "q_limits")
    @test !haskey(_pvf_law(net, "volt_watt"), "breakpoints")
    @test isempty(_pvf_entries(m))
    fs = _pvf_findings(m)
    @test [f.code for f in fs] == [PVF_MISMATCH, PVF_MISMATCH]
    @test Set(f.detail["law"] for f in fs) == Set(["volt_var", "volt_watt"])
    @test all(f -> _pvf_volts(f) ≈ volts, fs)
    # The blank law is refused, not read as no law.
    codes = Finding[]; integrity_check(net, codes)
    @test "E.INT.VOLT_VAR_SHAPE" in [f.code for f in codes]
end

@testset "Preset voltage — scaled on request: $name" for (name, v, supply, map, kw, volts) in PVF_CASES
    net, m = _pvf_augment(_pvf_net(v, supply, map; kw...); other_voltage="scale")
    @test _pvf_law(net)["breakpoints"] ≈ PVF_VV .* (volts[1] / 230) rtol=RTOL_IDENTITY
    @test _pvf_law(net, "volt_watt")["breakpoints"] ≈ PVF_VW .* (volts[1] / 230) rtol=RTOL_IDENTITY
    @test _pvf_law(net)["q_limits"] == [-0.60, 0.44]         # fractions are not scaled
    @test isempty(_pvf_findings(m))
    @test Set(e.rule for e in _pvf_entries(m)) ==
        Set(PVF_RULE .* ["_volt_var_default_scaled", "_volt_watt_default_scaled"])
    @test all(e -> e.confidence === :heuristic, _pvf_entries(m))
    # The voltage used is reported, once per law.
    fs = [f for f in m.edit_findings if f.code == PVF_SCALED]
    @test Set(f.detail["law"] for f in fs) == Set(["volt_var", "volt_watt"]) && length(fs) == 2
    for f in fs
        @test f.severity == BMOPFTools.INFO
        @test f.detail["v_scaled_to"] == round(volts[1]; digits=2)
        @test f.detail["breakpoints"] == _pvf_law(net, f.detail["law"])["breakpoints"]
        @test occursin("$(round(volts[1]; digits=2)) V", f.message)
    end
end

@testset "Preset voltage — edge of the 9 % window" begin
    # 230 × 1.09 is 250.70000000000002 in floating point, and 230 × 0.91 = 209.3.
    for v in (230 * 1.09, 250.7, 230 * 0.91, 209.3)
        net, m = _pvf_augment(_pvf_net(v, PVF_THREE, ["a", "n"]))
        @test _pvf_law(net)["breakpoints"] == PVF_VV && isempty(_pvf_findings(m))
    end
    for v in (250.701, 209.299)
        @test length(_pvf_findings(last(_pvf_augment(_pvf_net(v, PVF_THREE, ["a", "n"]))))) == 2
    end
end

@testset "Preset voltage — the Finding names the units that do not fit" begin
    net = _pvf_net(230.0, PVF_THREE, ["a", "n"])
    for k in 1:8
        net["ibr"]["aa$k"] = deepcopy(net["ibr"]["pv"])
    end
    net["ibr"]["zz"] = merge(net["ibr"]["pv"], Dict{String,Any}("terminal_map" => ["a", "b"]))
    f = first(_pvf_findings(last(_pvf_augment(net))))
    @test occursin("'zz' (398.4 V between phases)", f.message)
    @test !occursin("'aa1'", f.message) && !occursin("'pv'", f.message)
    @test occursin("fits the other 9", f.message)
    @test f.detail["units"]["zz"]["mismatch"] == ["voltage", "connection"]
    @test isempty(f.detail["units"]["pv"]["mismatch"])
    # 240 V between two legs is near 230 V: the connection is the reason, and said.
    f = first(_pvf_findings(last(_pvf_augment(_pvf_net(120.0, PVF_SPLIT, ["a", "b"])))))
    @test f.detail["units"]["pv"]["mismatch"] == ["connection"]
    @test occursin("the voltage fits, the connection does not", f.message)
    f = first(_pvf_findings(last(_pvf_augment(_pvf_net(277.0, PVF_THREE, ["a", "n"])))))
    @test f.detail["units"]["pv"]["mismatch"] == ["voltage"] && !occursin("other", split(f.message, "voltage:")[2])
    # An undecided unit is named, not the ones whose voltage is known.
    net["ibr"]["zz"]["terminal_map"] = ["a", "n"]
    net["ibr"]["zz"]["bus"] = "dark"
    net["bus"]["dark"] = deepcopy(net["bus"]["b"])
    f = first(_pvf_findings(last(_pvf_augment(net))))
    @test f.code == PVF_UNKNOWN
    @test occursin("'zz' (no_bus_level)", f.message) && !occursin("'aa1'", f.message)
end

@testset "Preset voltage — through a transformer" begin
    # 11 kV / 433 V delta-wye: 250 V behind it, 6351 V before it.
    function feeder(bus)
        net = _pvf_net(11e3 / sqrt(3), PVF_THREE, ["a", "n"]; ibr=Dict{String,Any}("bus" => bus))
        net["bus"]["lv"] = Dict{String,Any}("terminal_names" => ["a", "b", "c", "n"],
            "perfectly_grounded_terminals" => ["n"])
        net["transformer"] = Dict{String,Any}("delta_wye" => Dict{String,Any}("t" => Dict{String,Any}(
            "bus_from" => "b", "bus_to" => "lv", "terminal_map_from" => ["a", "b", "c"],
            "terminal_map_to" => ["a", "b", "c", "n"], "v_nom_from" => 11000.0, "v_nom_to" => 433.0,
            "s_rating" => 1e5)))
        net
    end
    net, m = _pvf_augment(feeder("lv"))
    @test _pvf_law(net)["breakpoints"] == PVF_VV && isempty(_pvf_findings(m))
    _, m = _pvf_augment(feeder("b"))
    @test [f.code for f in _pvf_findings(m)] == [PVF_MISMATCH, PVF_MISMATCH]
end

@testset "Preset voltage — declared nominal and undecided levels" begin
    # An operating voltage of 1.15 per unit is not another service.
    high = _pvf_net(1.15 * 230, PVF_THREE, ["a", "n"])
    @test _pvf_findings(last(_pvf_augment(high)))[1].code == PVF_MISMATCH
    high["bus"]["b"]["v_declared"] = 230.0
    net, m = _pvf_augment(high)
    @test _pvf_law(net)["breakpoints"] == PVF_VV && isempty(_pvf_findings(m))
    # No source reaches the bus, a unit with an unknown reference, no unit at all,
    # a region without a nominal: nothing is assumed, scaling or not.
    dark = _pvf_net(230.0, PVF_THREE, ["a", "n"]); delete!(dark, "voltage_source")
    odd = _pvf_net(230.0, PVF_THREE, ["a", "n"]; law=Dict{String,Any}("voltage_reference" => "XY"))
    unused = _pvf_net(230.0, PVF_THREE, ["a", "n"]); delete!(unused["ibr"]["pv"], "control_profile")
    for (case, reason) in ((dark, "no_bus_level"), (odd, "unknown_voltage_reference"), (unused, "no_unit")),
        other_voltage in ("refuse", "scale")
        net, m = _pvf_augment(case; other_voltage)
        @test !haskey(_pvf_law(net), "breakpoints") && isempty(_pvf_entries(m))
        @test [f.code for f in _pvf_findings(m)] == [PVF_UNKNOWN, PVF_UNKNOWN]
        @test all(f -> f.detail["reason"] == reason, _pvf_findings(m))
    end
    own(extra) = Dict{String,Any}("Utility" => merge(Dict{String,Any}("volt_var" => Dict{String,Any}(
        "voltage_reference" => "PP_PER_PHASE", "breakpoints" => [360.0, 380.0, 420.0, 440.0],
        "q_limits" => [-0.4, 0.4])), extra))
    _, m = _pvf_augment(_pvf_net(230.0, PVF_THREE, ["a", "b"]); region="Utility", regions=own(Dict{String,Any}()))
    @test only(_pvf_findings(m)).detail["reason"] == "no_preset_nominal"
    # A region may be written for a phase-to-phase voltage.
    pair = own(Dict{String,Any}("v_nominal" => 400.0))
    net, m = _pvf_augment(_pvf_net(230.0, PVF_THREE, ["a", "b"]); region="Utility", regions=pair)
    @test _pvf_law(net)["breakpoints"] == [360.0, 380.0, 420.0, 440.0] && isempty(_pvf_findings(m))
    _, m = _pvf_augment(_pvf_net(400.0, PVF_THREE, ["a", "n"]); region="Utility", regions=pair)
    @test only(_pvf_findings(m)).code == PVF_MISMATCH
    @test_throws ArgumentError _pvf_augment(_pvf_net(230.0, PVF_THREE, ["a", "n"]); other_voltage="stretch")
end

@testset "Preset voltage — stated breakpoints and shared profiles" begin
    # Stated volts are the case's data on any bus; the rest is filled as before.
    stated = [6000.0, 6200.0, 6500.0, 6700.0]
    net = _pvf_net(11e3 / sqrt(3), PVF_THREE, ["a", "n"])
    net["control_profile"]["cp"]["volt_var"]["breakpoints"] = stated
    out, m = _pvf_augment(net)
    @test _pvf_law(out)["breakpoints"] == stated && _pvf_law(out)["q_limits"] == [-0.60, 0.44]
    @test [f.detail["law"] for f in _pvf_findings(m)] == ["volt_watt"]
    # One curve cannot serve a phase-to-neutral and a phase-to-phase unit.
    shared = _pvf_net(230.0, PVF_THREE, ["a", "n"])
    shared["ibr"]["pair"] = merge(shared["ibr"]["pv"], Dict{String,Any}("terminal_map" => ["b", "c"]))
    for other_voltage in ("refuse", "scale")
        out, m = _pvf_augment(shared; other_voltage)
        @test !haskey(_pvf_law(out), "breakpoints")
        @test all(f -> f.code == PVF_MISMATCH && !f.detail["one_voltage"] &&
                       Set(keys(f.detail["units"])) == Set(["pv", "pair"]), _pvf_findings(m))
    end
    # A profile of its own settles it.
    shared["control_profile"]["cp2"] = deepcopy(shared["control_profile"]["cp"])
    shared["ibr"]["pair"]["control_profile"] = "cp2"
    out, m = _pvf_augment(shared)
    @test _pvf_law(out)["breakpoints"] == PVF_VV
    @test all(f -> f.component_id == "cp2", _pvf_findings(m)) && length(_pvf_findings(m)) == 2
end

@testset "Preset voltage — serialization" begin
    leg(; kw...) = _pvf_augment(_pvf_net(120.0, PVF_SPLIT, ["a", "n"]); kw...)
    read_back(m) = JSON3.read(JSON3.write(manifest_to_dict(m)))
    d = read_back(last(leg(other_voltage="scale")))
    e = only(filter(e -> e["field"] == "volt_var.breakpoints", collect(d["entries"])))
    @test e["rule"] == PVF_RULE * "_volt_var_default_scaled" && e["confidence"] == "heuristic"
    @test collect(e["new_value"]) ≈ PVF_VV .* (120 / 230) rtol=RTOL_IDENTITY
    f = only(f for f in d["edit_findings"] if f["code"] == PVF_SCALED && f["detail"]["law"] == "volt_var")
    @test f["detail"]["v_scaled_to"] == 120.0
    @test occursin("scaled", e["note"]) && occursin("230", e["note"])
    d = read_back(last(leg()))
    fs = [f for f in d["edit_findings"] if f["code"] == PVF_MISMATCH]
    @test length(fs) == 2 && all(f -> f["detail"]["v_preset"] == 230.0, fs)
    @test occursin(PVF_MISMATCH, sprint(io -> render_manifest(last(leg()); io)))
end

@testset "Preset voltage — a saved case with a curve of another voltage" begin
    function flags(net; limits=Dict{String,Any}())
        merge!(net["bus"]["b"], limits)
        for (law, b, field, y) in (("volt_var", PVF_VV, "q_limits", [-0.6, 0.44]),
                                   ("volt_watt", PVF_VW, "p_limits", [0.2, 1.0]))
            merge!(_pvf_law(net, law), Dict{String,Any}("breakpoints" => b, field => y))
        end
        fs = expand_findings(redirect_stderr(() -> analyze(net), devnull))
        Set((f.detail["law"], f.detail["side"], f.detail["basis"]) for f in fs
            if f.code == "W.DOM.DROOP_BREAKPOINT_OUTSIDE_BAND")
    end
    pp = Dict{String,Any}("voltage_reference" => "PP_PER_PHASE")
    three = ["a", "b", "c", "n"]
    # No limits: the nominal voltage decides. A Volt-watt curve above it is normal.
    both_below = Set([("volt_var", "below", "nominal"), ("volt_watt", "below", "nominal")])
    @test isempty(flags(_pvf_net(230.0, PVF_THREE, ["a", "n"])))
    @test flags(_pvf_net(120.0, PVF_SPLIT, ["a", "n"])) ==
        Set([("volt_var", "above", "nominal"), ("volt_watt", "above", "nominal")])
    # On a 230 V unit without limits: flagged from 21 % above nominal (278.3 V), in
    # both laws alike. 253 V stays normal on the lowest voltage pass 5 installs it on.
    @test isempty(flags(_pvf_net(209.3, PVF_THREE, ["a", "n"])))
    for (curve, flagged) in (([278.0, 285.0], false), ([279.0, 285.0], true),
                             ([400.0, 410.0], true), ([6900.0, 7100.0], true))
        net = _pvf_net(230.0, PVF_THREE, ["a", "n"])
        merge!(_pvf_law(net, "volt_watt"), Dict{String,Any}("breakpoints" => curve, "p_limits" => [0.2, 1.0]))
        f = Finding[]; BMOPFTools._check_droop_breakpoint_band(net, f, Ref(0))
        @test [(g.detail["law"], g.detail["side"]) for g in f] == (flagged ? [("volt_watt", "above")] : [])
    end
    @test flags(_pvf_net(230.0, PVF_THREE, ["a", "b"])) == both_below
    @test flags(_pvf_net(230.0, PVF_THREE, three; topology="FOUR_LEG", law=pp)) == both_below
    @test flags(_pvf_net(11e3 / sqrt(3), PVF_THREE, ["a", "n"])) == both_below
    # Phase-to-earth limits do not describe a phase-to-phase curve ...
    earth = Dict{String,Any}("v_min" => fill(207.0, 3), "v_max" => fill(260.0, 3))
    @test flags(_pvf_net(230.0, PVF_THREE, ["a", "b"]); limits=earth) == both_below
    # ... phase-to-phase limits do, and win over the nominal voltage.
    pair = merge(earth, Dict{String,Any}("vpp_min" => fill(360.0, 3), "vpp_max" => fill(440.0, 3)))
    @test flags(_pvf_net(230.0, PVF_THREE, ["a", "b"]); limits=pair) ==
        Set([("volt_var", "below", "limits"), ("volt_watt", "below", "limits")])
    # Volt-watt starts at the +10 % limit of a 230 V supply: normal there, and a
    # curve of another voltage against the limits of a 120 V leg.
    pn(v, n) = Dict{String,Any}("vpn_min" => fill(0.9v, n), "vpn_max" => fill(1.1v, n))
    @test isempty(flags(_pvf_net(230.0, PVF_THREE, ["a", "n"]); limits=pn(230.0, 3)))
    @test flags(_pvf_net(120.0, PVF_SPLIT, ["a", "n"]); limits=pn(120.0, 2)) ==
        Set([("volt_var", "above", "limits"), ("volt_watt", "above", "limits")])
    # A curve written for 400 V is not a defect, whatever the earth limits.
    scaled, _ = _pvf_augment(_pvf_net(230.0, PVF_THREE, ["a", "b"]; bus=earth); other_voltage="scale")
    f = Finding[]; BMOPFTools._check_droop_breakpoint_band(scaled, f, Ref(0))
    @test isempty(f)
end
