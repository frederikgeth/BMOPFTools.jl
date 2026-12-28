# The nominal voltage of a source against its set-point (issue #900). The case is
# an 11 kV source and an 11 kV/415 V Dyn unit; the expected nominal is worked out
# by hand from the nameplates and must not move with the set-point. No solver.
# Uses the case builders of winding_voltage_base_tests.jl.

const _SN_MV = 11000 / sqrt(3)
const _SN_LV = 415 / sqrt(3)
const _SN_CODES = ("I.VOLT.SOURCE_NOMINAL_INFERRED", "W.VOLT.SOURCE_NOMINAL_UNDECIDED",
                   "W.VOLT.SOURCE_NOMINAL_CONFLICT")

_sn_feeder(pu) = _wv_two("delta_wye", ("a", "b", "c"), 11000, ("a", "b", "c", "n"), 415;
                         v_source=pu * _SN_MV)

# A source and, by a line, one more bus; no transformer.
function _sn_line(magnitudes; load_v=nothing, frequency=nothing, declared=nothing)
    net = _wv_net(_WV_D())
    net["voltage_source"]["vs"]["v_magnitude"] = collect(Float64, magnitudes)
    net["line"] = _WV_D("x" => _WV_D("bus_from" => "s", "bus_to" => "l", "length" => 1.0,
        "terminal_map_from" => ["a", "b", "c", "n"], "terminal_map_to" => ["a", "b", "c", "n"]))
    load_v === nothing || (net["load"] = _WV_D("d" => _WV_D("bus" => "l", "configuration" => "WYE",
        "terminal_map" => ["a", "b", "c", "n"], "p_nom" => fill(1e3, 3), "q_nom" => zeros(3),
        "v_nom" => fill(float(load_v), 3))))
    frequency === nothing || (net["meta"] = _WV_D("frequency" => frequency))
    declared === nothing || (net["bus"]["s"]["v_declared"] = declared)
    net
end

function _sn_result(net)
    findings = Finding[]
    levels = voltage_level_analysis(net, findings)
    (levels=levels["bus_voltage_map"], records=levels["source_nominals"],
     findings=[f for f in findings if f.code in _SN_CODES], bases=_wv_bases(net))
end
_sn_codes(r) = [f.code for f in r.findings]
_sn_bounds(net) = (out = first(augment_case(net));
    Dict(bus => filter(field -> startswith(first(field), "v") && first(field) != "v_declared", record)
         for (bus, record) in out["bus"]))

@testset "Source nominal voltage" begin
    @testset "levels, bases and bounds do not move with the set-point" begin
        # Declared or taken from the winding rating: the same nominal.
        for declare in (false, true)
            results = map((1.0, 1.05, 0.95)) do pu
                net = _sn_feeder(pu)
                declare && (net["bus"]["s"]["v_declared"] = _SN_MV)
                r = _sn_result(net)
                @test r.levels["s"] ≈ _SN_MV rtol=RTOL_IDENTITY
                @test r.levels["l"] ≈ _SN_LV rtol=RTOL_IDENTITY
                @test r.bases.v_base["l"] ≈ _SN_LV rtol=RTOL_IDENTITY
                source = r.bases.v_base_source
                @test source["basis"] == (declare ? "v_declared" : "transformer_winding")
                @test source["setpoint_v"] ≈ pu * _SN_MV rtol=RTOL_IDENTITY
                @test [source] == r.records
                # Off nominal, an inferred value is reported and a declared one is not.
                @test _sn_codes(r) == (declare || pu == 1 ? String[] : ["I.VOLT.SOURCE_NOMINAL_INFERRED"])
                (r.levels, r.bases.v_base, _sn_bounds(net))
            end
            @test results[1] == results[2] == results[3]
            # EN 50160: 10 % around the nominal of the LV bus.
            @test all(isapprox.(results[2][3]["l"]["vpn_max"], 1.1 * _SN_LV; rtol=RTOL_IDENTITY))
        end
    end

    @testset "order of the evidence" begin
        at(net) = only(_sn_result(net).records)
        # A declared nominal wins over ratings, a winding over a load.
        net = _sn_feeder(1.05); net["bus"]["s"]["v_declared"] = 6600.0
        @test (at(net)["nominal_v"], at(net)["basis"]) == (6600.0, "v_declared")
        net = _sn_feeder(1.05)
        net["load"] = _WV_D("d" => _WV_D("bus" => "s", "configuration" => "WYE",
            "terminal_map" => ["a", "n"], "p_nom" => [1e3], "q_nom" => [0.0], "v_nom" => [6600.0]))
        @test at(net)["basis"] == "transformer_winding"
        # A load on its own; a delta load is rated between phases.
        @test (at(_sn_line(fill(242, 3); load_v=230))["nominal_v"],
               at(_sn_line(fill(242, 3); load_v=230))["basis"]) == (230.0, "load_v_nom")
        delta = _sn_line(fill(242, 3); load_v=400)
        merge!(delta["load"]["d"], _WV_D("configuration" => "DELTA", "terminal_map" => ["a", "b", "c"]))
        @test at(delta)["nominal_v"] ≈ 400 / sqrt(3) rtol=RTOL_IDENTITY
        # The most common rating counts; one more than 10 % away does not.
        mixed = _sn_line(fill(242, 3); load_v=230)
        for (id, v) in ("e" => 230, "f" => 240, "g" => 120, "h" => 120, "i" => 120)
            mixed["load"][id] = merge(mixed["load"]["d"], _WV_D("v_nom" => fill(float(v), 3)))
        end
        @test (at(mixed)["nominal_v"], at(mixed)["n_evidence"]) == (230.0, 6)   # two loads, three phases
        # An unusable declaration is not a nominal.
        for bad in (0.0, -230.0, NaN, "230", true)
            @test at(_sn_line(fill(242, 3); load_v=230, declared=bad))["basis"] == "load_v_nom"
        end
    end

    @testset "no evidence: a standard voltage, or the set-point and a Finding" begin
        run(v; kw...) = (r = _sn_result(_sn_line(fill(v, 3); kw...)); (only(r.records), _sn_codes(r)))
        # At a common nominal voltage the source stays there, silently.
        for v in (230.0, 400 / sqrt(3), 240.0, 415 / sqrt(3), 11000 / sqrt(3), 120.0, 7200.0,
                  12470 / sqrt(3), 13800 / sqrt(3), 230000 / sqrt(3), 12700.0, 6350.0)
            record, codes = run(v)
            @test record["nominal_v"] ≈ v rtol=RTOL_IDENTITY
            @test record["basis"] == "standard_level" && isempty(codes)
        end
        # 11 kV is the only 50 Hz level within 10 % of these.
        for pu in (1.02, 1.05)
            record, codes = run(pu * _SN_MV; frequency=50.0)
            @test record["nominal_v"] ≈ _SN_MV rtol=RTOL_IDENTITY
            @test codes == ["I.VOLT.SOURCE_NOMINAL_INFERRED"]
        end
        # 241.5 V is 230 V at 1.05 or 240 V at 1.006, 10.45 kV is 11 kV at 0.95 or
        # 10 kV at 1.045, 7560 V is 7200 V at 1.05 or 7620 V at 0.99, and nothing
        # is near 1000 V. Further from its level a set-point can be nearer to another:
        # 230 V at 1.07 to 1.10 is close to 240 V, 11 kV at 0.93 to 10 kV and 120 V
        # at 1.07 to 127 V. 11000 V and 3300 V are line-to-line values.
        for (v, f) in ((1.05 * 230, 50.0), (0.95 * _SN_MV, 50.0), (7560.0, 60.0), (1000.0, nothing),
                       (246.1, 50.0), (250.0, 50.0), (253.0, 50.0), (0.93 * _SN_MV, 50.0),
                       (1.07 * 120, 60.0), (11000.0, 50.0), (3300.0, 50.0))
            record, codes = run(v; frequency=f)
            @test record["nominal_v"] == v && record["basis"] == "setpoint"
            @test codes == ["W.VOLT.SOURCE_NOMINAL_UNDECIDED"]
        end
    end

    @testset "unequal phases" begin
        # The median, 230 V, not the highest phase, 251 V.
        r = _sn_result(_sn_line((230, 207, 251)))
        @test only(r.records)["setpoint_v"] == 230.0
        @test r.levels["l"] == 230.0
        # A zero entry is a return conductor, not a phase.
        @test only(_sn_result(_sn_line((0, 230, 230))).records)["setpoint_v"] == 230.0
    end

    @testset "several sources" begin
        # Two sources of one 11 kV network at different set-points: one nominal.
        net = _sn_feeder(1.05)
        net["bus"]["t"] = _wv_bus("a", "b", "c", "n")
        net["voltage_source"]["vt"] = merge(net["voltage_source"]["vs"],
            _WV_D("bus" => "t", "v_magnitude" => fill(0.98 * _SN_MV, 3)))
        net["line"] = _WV_D("x" => _WV_D("bus_from" => "s", "bus_to" => "t", "length" => 1.0,
            "terminal_map_from" => ["a", "b", "c", "n"], "terminal_map_to" => ["a", "b", "c", "n"]))
        r = _sn_result(net)
        @test all(s -> isapprox(s["nominal_v"], _SN_MV; rtol=RTOL_IDENTITY), r.records)
        @test r.levels["s"] == r.levels["t"]
        @test !("W.VOLT.SOURCE_NOMINAL_CONFLICT" in _sn_codes(r))
        # Declared differently on one network they contradict each other.
        net["bus"]["s"]["v_declared"] = _SN_MV
        net["bus"]["t"]["v_declared"] = 1.05 * _SN_MV
        conflict = only(_sn_result(net).findings)
        @test conflict.code == "W.VOLT.SOURCE_NOMINAL_CONFLICT"
        @test conflict.detail["reason"] == "sources_disagree"
        @test [s["source"] for s in conflict.detail["sources"]] == ["vs", "vt"]
        # Without the line they are two networks and may differ.
        delete!(net, "line")
        @test isempty(_sn_result(net).findings)
        # A source at zero volts has no nominal and takes no part.
        net = _sn_feeder(1.05)
        net["voltage_source"]["earth"] = _WV_D("bus" => "l", "terminal_map" => ["n"],
            "v_magnitude" => [0.0], "v_angle" => [0.0])
        r = _sn_result(net)
        @test first(r.records)["basis"] == "zero_reference"
        @test r.bases.v_base_source["source"] == "vs"
        @test _sn_codes(r) == ["I.VOLT.SOURCE_NOMINAL_INFERRED"]
    end

    @testset "a line-to-line value in v_declared is reported" begin
        conflict = only(_sn_result(_sn_line(fill(230, 3); declared=400.0)).findings)
        @test conflict.code == "W.VOLT.SOURCE_NOMINAL_CONFLICT"
        @test conflict.detail["reason"] == "declared_far_from_setpoint"
        @test conflict.detail["nominal_v"] == 400.0
    end

    @testset "schema and serialization" begin
        net = _sn_feeder(1.05); net["bus"]["s"]["v_declared"] = _SN_MV
        io = IOBuffer(); write_bmopf(net, io)
        back = parse_bmopf(String(take!(io)); from_string=true)
        @test back["bus"]["s"]["v_declared"] == _SN_MV
        # Structural validation needs a case that names its schema.
        feeder = parse_bmopf(joinpath(@__DIR__, "data", "schema_alias", "powerio_archive.json"))
        source_bus = first(values(feeder["voltage_source"]))["bus"]
        valid(value) = (feeder["bus"][source_bus]["v_declared"] = value;
            findings = Finding[];
            schema = BMOPFTools.schema_check(feeder, findings);
            schema["jsonschema_valid"] && isempty(schema["unknown_fields_by_type"]))
        @test valid(230.0)
        @test !valid(-1.0)
    end

    @testset "scenario edits use the nominal" begin
        impedance(pu) = first(apply_scenario(_sn_feeder(pu),
            [SourceImpedanceEdit(s_sc=100e6)]))["linecode"]["srcz_vs"]["X_series_1_1"]
        @test impedance(1.05) ≈ impedance(1.0) rtol=RTOL_IDENTITY
        # The Thevenin bus keeps the declared nominal of the bus it feeds.
        net = _sn_feeder(1.05); net["bus"]["s"]["v_declared"] = _SN_MV
        out, _ = apply_scenario(net, [SourceImpedanceEdit(s_sc=100e6)])
        @test out["bus"]["srcz_vs"]["v_declared"] == _SN_MV
    end

    @testset "OpenDSS decks state the nominal as basekv" begin
        source_bus(net) = only(values(net["voltage_source"]))["bus"]
        nominal(net) = net["bus"][source_bus(net)]["v_declared"]
        setpoint(net) = first(only(values(net["voltage_source"]))["v_magnitude"])
        mktempdir() do dir
            for (name, text, expected) in (
                    ("three", "New Circuit.three basekv=11 pu=1.05 bus1=s.1.2.3 phases=3", _SN_MV),
                    ("one", "New Circuit.one basekv=0.24 pu=1.05 bus1=s.1 phases=1", 240.0))
                phases = name == "three" ? 3 : 1
                nodes = name == "three" ? ".1.2.3" : ".1"
                path = joinpath(dir, "$name.dss")
                write(path, """
                Clear
                $text
                New Line.x bus1=s$nodes bus2=l$nodes phases=$phases r1=0.1 x1=0.1 r0=0.1 x0=0.1 c1=0 c0=0 length=1
                New Load.d bus1=l$nodes phases=$phases kv=$(name == "three" ? 11 : 0.24) kw=1 kvar=0
                Set voltagebases=[11, 0.415]
                """)
                net = from_dss(path)
                @test nominal(net) ≈ expected rtol=RTOL_IDENTITY
                @test setpoint(net) ≈ 1.05 * expected rtol=RTOL_IDENTITY
                @test all(v -> isapprox(v, expected; rtol=RTOL_IDENTITY), values(_sn_result(net).levels))
                # Export and import again: both voltages survive.
                exported = joinpath(dir, "$name-again.dss")
                to_dss(net, exported; allow_unverified_ratings=true)
                again = from_dss(exported)
                @test nominal(again) ≈ expected rtol=RTOL_IDENTITY
                @test setpoint(again) ≈ 1.05 * expected rtol=RTOL_IDENTITY
            end
        end
    end

    @testset "export keeps the inferred nominal and the bounds" begin
        # No v_declared: 11 kV from the winding, 250 V undecided, 230 V from a load.
        for (net, nominal) in ((_sn_feeder(1.05), _SN_MV), (_sn_feeder(0.95), _SN_MV),
                               (_sn_line(fill(250.0, 3); frequency=50.0), 250.0),
                               (_sn_line(fill(242.0, 3); load_v=230), 230.0))
            setpoint = first(net["voltage_source"]["vs"]["v_magnitude"])
            if haskey(net, "line")
                net["linecode"] = _WV_D("lc" => _WV_D("R_series_$(i)_$i" => 0.1 for i in 1:4))
                net["line"]["x"]["linecode"] = "lc"
            end
            mktempdir() do dir
                path = joinpath(dir, "again.dss")
                before = deepcopy(net)
                to_dss(net, path; allow_unverified_ratings=true)
                @test net == before
                again = from_dss(path)
                record = first(_sn_result(again).records)
                @test only(_sn_result(net).records)["nominal_v"] ≈ nominal rtol=RTOL_IDENTITY
                @test record["nominal_v"] ≈ nominal rtol=RTOL_IDENTITY
                @test record["setpoint_v"] ≈ setpoint rtol=RTOL_IDENTITY
                # Without a transformer nothing holds the neutral of the imported case, so
                # it has no limit to the neutral (`isolated_neutral`).
                for field in (haskey(net, "line") ? ("v_max",) : ("v_max", "vpn_max"))
                    @test first(_sn_bounds(again)["l"][field]) ≈ first(_sn_bounds(net)["l"][field]) rtol=RTOL_IDENTITY
                end
            end
        end
    end

    @testset "the exported impedance does not move with basekv" begin
        line(z) = "New Circuit.c phases=3 bus1=s.1.2.3 basekv=11.55 pu=1 angle=0$z"
        write_(z) = BMOPFTools._write_dss_source_nominals(line(z), [(1.05 * _SN_MV, _SN_MV)])
        field(text, name) = parse(Float64, match(Regex("\\s$name=(\\S+)"), text)[1])
        # Ohms are kV^2/MVA: 11.55^2/55.125 = 11^2/50.
        text = write_(" mvasc3=55.125 mvasc1=57.88125 x1r1=4 x0r0=3")
        @test field(text, "mvasc3") ≈ 50 rtol=RTOL_IDENTITY
        @test field(text, "mvasc1") ≈ 52.5 rtol=RTOL_IDENTITY
        @test field(text, "basekv") ≈ 11 rtol=RTOL_IDENTITY
        @test endswith(text, " x1r1=4 x0r0=3")
        @test endswith(write_(" z0=[0.6 3] z1=[0.5 2]"), " z0=[0.6 3] z1=[0.5 2]")
        # Unstated ohms would follow basekv: nothing is rewritten.
        @test write_("") == line("") && write_(" isc3=3000") == line(" isc3=3000")
    end
end
