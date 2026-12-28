using Test
using BMOPFTools

# ---------------------------------------------------------------------------
# Load of a bus and connection of the unit placed there (#934). Expected values
# are worked out by hand from the loads: totals, halves of phase-to-phase
# entries, and equal shares over the coils of the unit.
# ---------------------------------------------------------------------------

_pp_load(tm, p; q = zero(p), cfg = length(tm) == 2 ? "SINGLE_PHASE" : "n" in tm ? "WYE" : "DELTA") =
    Dict{String,Any}("bus" => "svc", "terminal_map" => tm, "configuration" => cfg, "p_nom" => p, "q_nom" => q)

# src --line-- svc on a four-wire feeder; `terminals` are those of `svc`.
function _pp_net(loads...; terminals = ["a", "b", "c", "n"])
    Dict{String,Any}(
        "bus" => Dict{String,Any}("src" => Dict{String,Any}("terminal_names" => ["a", "b", "c", "n"],
                "perfectly_grounded_terminals" => ["n"]),
            "svc" => Dict{String,Any}("terminal_names" => terminals)),
        "voltage_source" => Dict{String,Any}("s" => Dict{String,Any}("bus" => "src",
            "terminal_map" => ["a", "b", "c"], "v_magnitude" => fill(230.0, 3),
            "v_angle" => [0.0, -2pi / 3, 2pi / 3])),
        "linecode" => Dict{String,Any}("lc" => Dict{String,Any}("R_series_$(k)_$(k)" => 1e-4 for k in 1:4)),
        "line" => Dict{String,Any}("l" => Dict{String,Any}("bus_from" => "src", "bus_to" => "svc",
            "terminal_map_from" => terminals, "terminal_map_to" => terminals,
            "linecode" => "lc", "length" => 10.0)),
        "load" => Dict{String,Any}("d$k" => l for (k, l) in enumerate(loads)))
end

# A center-tapped service: legs `a` and `b` 180 degrees apart, neutral `n`.
function _pp_split_net(loads...)
    net = _pp_net(loads...; terminals = ["a", "n", "b"])
    delete!(net, "line")
    net["transformer"] = Dict{String,Any}("center_tap" => Dict{String,Any}("ct" => Dict{String,Any}(
        "bus_from" => "src", "bus_to" => "svc", "terminal_map_from" => ["a", "n"],
        "terminal_map_to" => ["a", "n", "b"], "v_nom_from" => 230.0, "v_nom_to" => 120.0,
        "s_rating" => 50_000.0)))
    net
end

_pp_gen(net; kw...) = add_generators(net; recipe = GeneratorRecipe(; der_p_fraction = 1.0,
    size_basis = :fraction_of_local_load, voltage_levels = nothing, kw...))
_pp_ibr(net; kw...) = add_ibrs(net; recipe = IBRRecipe(; s_fraction = 1.0,
    size_basis = :fraction_of_local_load, voltage_levels = nothing, kw...))

# Both recipes at `svc`: one unit, same terminals, `total` split equally over
# the coils.
# `options(kind)` gives recipe keywords per kind of unit.
_pp_expect(net, tm, configuration, topology, total; kw...) =
    _pp_expect(_ -> kw, net, tm, configuration, topology, total)
function _pp_expect(options::Function, net, tm, configuration, topology, total)
    n = configuration == "SINGLE_PHASE" ? 1 : 3
    generators = _pp_gen(net; options(:generator)...)[1]["generator"]
    ibrs = _pp_ibr(net; options(:ibr)...)[1]["ibr"]
    @test collect(keys(generators)) == ["der_svc"]
    @test collect(keys(ibrs)) == ["pv_svc"]
    g, i = generators["der_svc"], ibrs["pv_svc"]
    @test g["terminal_map"] == i["terminal_map"] == tm
    @test g["configuration"] == configuration
    @test i["topology"] == topology
    for v in (g["p_max"], i["s_max"])
        @test length(v) == n
        @test all(isapprox(x, total / n; rtol = RTOL_IDENTITY) for x in v)
    end
end
_pp_codes(mf) = Set(f.code for f in mf.findings_after)

@testset "Unit connection follows the loaded phases" begin
    abcn = ["a", "b", "c", "n"]
    @testset "three phases" begin
        # Single-phase loads of 1, 2 and 3 kW on three phases.
        _pp_expect(_pp_net(_pp_load(["a", "n"], [1e3]), _pp_load(["b", "n"], [2e3]), _pp_load(["c", "n"], [3e3])),
                   abcn, "WYE", "FOUR_LEG", 6e3)
        # 4 + 4 kW of lights and a 9 kW delta motor.
        _pp_expect(_pp_net(_pp_load(["a", "n"], [4e3]), _pp_load(["b", "n"], [4e3]), _pp_load(["a", "b", "c"], fill(3e3, 3))),
                   abcn, "WYE", "FOUR_LEG", 17e3)
        # An unbalanced load still gets a balanced unit.
        _pp_expect(_pp_net(_pp_load(abcn, [1e3, 2e3, 6e3])), abcn, "WYE", "FOUR_LEG", 9e3)
        # Delta only: no neutral, although the bus has one.
        _pp_expect(_pp_net(_pp_load(["a", "b", "c"], [1e3, 2e3, 6e3])), ["a", "b", "c"], "DELTA", "THREE_LEG", 9e3)
        # Two phase-to-phase loads reach all three phases.
        _pp_expect(_pp_net(_pp_load(["a", "b"], [2e3]), _pp_load(["b", "c"], [4e3])),
                   ["a", "b", "c"], "DELTA", "THREE_LEG", 6e3)
    end
    @testset "one phase" begin
        _pp_expect(_pp_net(_pp_load(["b", "n"], [1e3]), _pp_load(["b", "n"], [2e3])), ["b", "n"], "SINGLE_PHASE", "SINGLE_PHASE", 3e3)
        # A coil listed neutral first is on the same phase.
        _pp_expect(_pp_net(_pp_load(["n", "b"], [1e3])), ["b", "n"], "SINGLE_PHASE", "SINGLE_PHASE", 1e3)
    end
    @testset "two phases" begin
        # One unit on the heavier phase, sized on both: not one unit per phase.
        _pp_expect(_pp_net(_pp_load(["a", "n"], [3e3]), _pp_load(["b", "n"], [5e3])), ["b", "n"], "SINGLE_PHASE", "SINGLE_PHASE", 8e3)
        # A tie goes to the first phase in `terminal_names`.
        tie = (_pp_load(["a", "n"], [4e3]), _pp_load(["b", "n"], [4e3]))
        _pp_expect(_pp_net(tie...), ["a", "n"], "SINGLE_PHASE", "SINGLE_PHASE", 8e3)
        _pp_expect(_pp_net(tie...; terminals = ["b", "a", "c", "n"]), ["b", "n"], "SINGLE_PHASE", "SINGLE_PHASE", 8e3)
        # The heavier phase is judged by apparent power: 5 kVA against 4 kVA.
        _pp_expect(_pp_net(_pp_load(["a", "n"], [4e3]), _pp_load(["b", "n"], [3e3]; q = [4e3])),
                   ["b", "n"], "SINGLE_PHASE", "SINGLE_PHASE", 7e3)
        # Phase-to-phase only, in either order of the terminals.
        for tm in (["a", "c"], ["c", "a"])
            _pp_expect(_pp_net(_pp_load(tm, [6e3])), ["a", "c"], "SINGLE_PHASE", "SINGLE_PHASE", 6e3)
        end
        # Half of 6 kW on each of a and b, plus 1 kW on b: 3 against 4 kW.
        _pp_expect(_pp_net(_pp_load(["a", "b"], [6e3]), _pp_load(["b", "n"], [1e3])), ["b", "n"], "SINGLE_PHASE", "SINGLE_PHASE", 7e3)
    end
    @testset "center-tapped services" begin
        # Loads on both legs: the unit goes across them, not on one.
        _pp_expect(_pp_split_net(_pp_load(["a", "n"], [3e3]), _pp_load(["b", "n"], [5e3])), ["a", "b"], "SINGLE_PHASE", "SINGLE_PHASE", 8e3)
        _pp_expect(_pp_split_net(_pp_load(["b", "n"], [5e3])), ["b", "n"], "SINGLE_PHASE", "SINGLE_PHASE", 5e3)
        # High-leg delta: 4 + 4 + 9 kW, three wires.
        fixture = parse_bmopf(joinpath(pkgdir(BMOPFTools), "test", "data", "profiler_systems", "na_high_leg_open_delta.json"))
        _pp_expect(fixture, ["a", "b", "c"], "DELTA", "THREE_LEG", 17e3)
    end
    @testset "a trace of load does not add a phase" begin
        # 5 W is below 0.1 % of 10 kW, 50 W above it. Both count in the size.
        net(w) = _pp_net(_pp_load(["a", "n"], [5e3]), _pp_load(["b", "n"], [5e3]), _pp_load(["c", "n"], [w]))
        _pp_expect(net(5.0), ["a", "n"], "SINGLE_PHASE", "SINGLE_PHASE", 10_005.0)
        _pp_expect(net(50.0), abcn, "WYE", "FOUR_LEG", 10_050.0)
    end
    @testset "demand and export on one phase do not cancel" begin
        _pp_expect(_pp_net(_pp_load(["a", "n"], [5e3]), _pp_load(["a", "n"], [-5e3]), _pp_load(["b", "n"], [1e3])),
                   ["a", "n"], "SINGLE_PHASE", "SINGLE_PHASE", 1e3)
    end
    @testset "buses without demand" begin
        # The connected phases count, so a fixed size can still be placed.
        net = _pp_net(_pp_load(["a", "n"], [0.0]), _pp_load(["b", "n"], [0.0]), _pp_load(["c", "n"], [0.0]))
        gen, _ = _pp_gen(net; size_basis = :fixed_tiers, fixed_tier_w = Dict(:LV => 6e3))
        @test gen["generator"]["der_svc"]["terminal_map"] == abcn
        @test isapprox(gen["generator"]["der_svc"]["p_max"], fill(2e3, 3); rtol = RTOL_IDENTITY)
        ibr, _ = _pp_ibr(net; size_basis = :fixed_tiers, fixed_tier_va = Dict(:LV => 6e3))
        @test ibr["ibr"]["pv_svc"]["topology"] == "FOUR_LEG"
    end
end

@testset "Return conductor of the placed unit" begin
    # An earth terminal, declared as such.
    swer = _pp_net(_pp_load(["a", "g"], [2e3]); terminals = ["a", "g"])
    swer["terminal_conventions"] = Dict{String,Any}("phase" => ["a", "b", "c"], "neutral" => ["n"], "earth" => ["g"])
    _pp_expect(swer, ["a", "g"], "SINGLE_PHASE", "SINGLE_PHASE", 2e3)

    # A load to earth without a return terminal. The neutral is the same node
    # where it is solidly earthed; otherwise a generator returns to earth and an
    # IBR, which needs two terminals, is not placed.
    net = _pp_net(_pp_load(["a"], [2e3]; cfg = "WYE"))
    grounded = deepcopy(net); grounded["bus"]["svc"]["perfectly_grounded_terminals"] = ["n"]
    _pp_expect(grounded, ["a", "n"], "SINGLE_PHASE", "SINGLE_PHASE", 2e3)
    @test _pp_gen(net)[1]["generator"]["der_svc"]["terminal_map"] == ["a"]
    placed, mf = _pp_ibr(net)
    @test isempty(placed["ibr"])
    skip = only(f for f in mf.findings_after if f.code == "W.IBR.LOAD_CONNECTION")
    @test skip.detail["buses"] == Dict("svc" => "no_return_terminal")

    # Three phases to earth: the generator stays a grounded star.
    star = _pp_net(_pp_load(["a", "b", "c"], fill(1e3, 3); cfg = "WYE"); terminals = ["a", "b", "c"])
    _pp_expect(star, ["a", "b", "c"], "WYE", "THREE_LEG", 3e3)
end

@testset "Load IDs do not affect placement" begin
    specs = [_pp_load(["a", "n"], [0.1]), _pp_load(["b", "n"], [0.2]; q = [0.7]), _pp_load(["a", "b"], [0.3]),
             _pp_load(["b", "n"], [1e3]), _pp_load(["a", "n"], [1e3])]
    for pick in (1:3, 4:5, 1:5), with_motor in (false, true)
        loads = [specs[pick]; with_motor ? [_pp_load(["a", "b", "c"], [0.1, 0.7, 0.3])] : []]
        gen = _pp_gen(_pp_net(loads...))[1]["generator"]
        ibr = _pp_ibr(_pp_net(loads...))[1]["ibr"]
        for k in 1:length(loads)
            shuffled = reverse(circshift(loads, k))
            @test _pp_gen(_pp_net(shuffled...))[1]["generator"] == gen
            @test _pp_ibr(_pp_net(shuffled...))[1]["ibr"] == ibr
        end
    end
end

@testset "Every load counts in shares, downstream totals and filters" begin
    # 100 kVA unit; svc has 17 kW in three connections, `far` 3 kW.
    net = _pp_net(_pp_load(["a", "n"], [4e3]), _pp_load(["b", "n"], [4e3]), _pp_load(["a", "b", "c"], fill(3e3, 3)))
    net["bus"]["far"] = Dict{String,Any}("terminal_names" => ["a", "b", "c", "n"])
    net["load"]["far"] = merge(_pp_load(["c", "n"], [3e3]), Dict{String,Any}("bus" => "far"))
    net["transformer"] = Dict{String,Any}("wye_delta" => Dict{String,Any}())
    line = net["line"]["l"]
    net["line"] = Dict{String,Any}("l" => merge(line, Dict{String,Any}("bus_from" => "lv")),
                                   "m" => merge(line, Dict{String,Any}("bus_from" => "svc", "bus_to" => "far")))
    net["bus"]["lv"] = Dict{String,Any}("terminal_names" => ["a", "b", "c", "n"])
    net["transformer"] = Dict{String,Any}("delta_wye" => Dict{String,Any}("t" => Dict{String,Any}(
        "bus_from" => "src", "bus_to" => "lv", "terminal_map_from" => ["a", "b", "c"],
        "terminal_map_to" => ["a", "b", "c", "n"], "v_nom_from" => 230.0, "v_nom_to" => 230.0, "s_rating" => 1e5)))
    for (place, family, field) in ((_pp_gen, "generator", "p_max"), (_pp_ibr, "ibr", "s_max"))
        size(; kw...) = Dict(d["bus"] => sum(d[field]) for d in values(place(net; kw...)[1][family]))
        share = size(size_basis = :fraction_of_transformer_rating)
        @test isapprox(share["svc"], 85e3; rtol = RTOL_IDENTITY)     # 100 kVA x 17/20
        @test isapprox(share["far"], 15e3; rtol = RTOL_IDENTITY)
        down = size(size_basis = :fraction_of_downstream_load)
        @test all(isapprox(v, 20e3; rtol = RTOL_IDENTITY) for v in values(down))
        @test keys(size(min_local_load_va = 16e3)) == Set(["svc"])   # 17 kVA passes
        @test isapprox(sum(values(size(capacity_budget = 4e3))), 4e3; rtol = RTOL_IDENTITY)
        # A load that cannot be placed on the terminals still counts downstream.
        broken = deepcopy(net); broken["load"]["d1"]["terminal_map"] = ["z", "n"]
        placed, mf = place(broken; size_basis = :fraction_of_transformer_rating)
        @test isapprox(sum(only(values(placed[family]))[field]), 15e3; rtol = RTOL_IDENTITY)
        @test any(endswith(".LOAD_CONNECTION"), _pp_codes(mf))
    end
end

@testset "A load that does not fit the rule leaves the bus out" begin
    fine = _pp_load(["a", "n"], [1e3])
    cases = (_pp_load(["z", "n"], [1e3]) => "unknown_terminal",
             _pp_load(["a", "a"], [1e3]) => "duplicate_terminal",
             _pp_load(["a", "b", "c"], [1e3, 1e3]) => "power_shape",
             _pp_load(["a", "n"], [NaN]) => "power_shape",
             _pp_load(["a", "n"], [1e3]; q = [1.0, 2.0]) => "power_shape",
             _pp_load(["a", "b", "c", "n"], fill(1e3, 4); cfg = "DELTA") => "unsupported_connection",
             _pp_load(["n"], Float64[]; cfg = "WYE") => "no_phase_terminal",
             _pp_load(String[], [1e3]) => "terminal_map_shape")
    for (bad, reason) in cases, (place, family, code) in ((_pp_gen, "generator", "W.DER.LOAD_CONNECTION"),
                                                         (_pp_ibr, "ibr", "W.IBR.LOAD_CONNECTION"))
        net = _pp_net(fine, bad)
        placed, mf = place(net)
        @test isempty(placed[family])
        f = only(f for f in mf.findings_after if f.code == code)
        @test f.severity == WARNING
        @test f.detail["buses"] == Dict("svc" => "$reason (load 'd2')")
        @test_throws ArgumentError place(net; bus_ids = ["svc"])
        # A bus that the filters leave out is not reported.
        @test !(code in _pp_codes(place(net; min_local_load_va = 1e6)[2]))
        # An explicit phase needs no reading of the loads.
        @test place(net; phase_by_bus = Dict("svc" => "b"))[1][family] |> values |> only |>
              (d -> d["terminal_map"]) == ["b", "n"]
    end
    four = _pp_net((_pp_load([p, "n"], [1e3]) for p in ("a", "b", "c", "d"))...; terminals = ["a", "b", "c", "d", "n"])
    @test only(f for f in _pp_gen(four)[2].findings_after if f.code == "W.DER.LOAD_CONNECTION").detail["buses"] ==
          Dict("svc" => "more_than_three_phases")
end

@testset "An undeclared neutral is not a phase" begin
    # No `terminal_conventions` and no conventional name: "4" is the neutral.
    function net4(loads...; terminals = ["1", "2", "3", "4"], grounded = "svc")
        net = _pp_net(loads...; terminals)
        net["bus"]["src"]["terminal_names"] = ["1", "2", "3", "4"]
        net["voltage_source"]["s"]["terminal_map"] = ["1", "2", "3"]
        delete!(net["bus"]["src"], "perfectly_grounded_terminals")
        grounded === nothing || (net["bus"][grounded]["perfectly_grounded_terminals"] = ["4"])
        net
    end
    function skipped(net; kw...)
        for (place, family) in ((_pp_gen, "generator"), (_pp_ibr, "ibr"))
            @test isempty(place(net; kw...)[1][family])
        end
        only(only(f for f in _pp_ibr(net; kw...)[2].findings_after if f.code == "W.IBR.LOAD_CONNECTION").detail["buses"]).second
    end
    uneven = (_pp_load(["1", "4"], [3e3]), _pp_load(["2", "4"], [5e3]))
    # Earthed at the bus, earthed at the source only, or where all loads return.
    for grounded in ("svc", "src", nothing), terminals in (["1", "2", "3", "4"], ["4", "3", "2", "1"], ["2", "4", "1", "3"])
        _pp_expect(net4(uneven...; terminals, grounded), ["2", "4"], "SINGLE_PHASE", "SINGLE_PHASE", 8e3)
    end
    # A coil listed neutral first, and a bus with two phases.
    _pp_expect(net4(_pp_load(["4", "1"], [3e3]), uneven[2]), ["2", "4"], "SINGLE_PHASE", "SINGLE_PHASE", 8e3)
    _pp_expect(net4(uneven...; terminals = ["1", "2", "4"]), ["2", "4"], "SINGLE_PHASE", "SINGLE_PHASE", 8e3)
    # Phase-to-phase and phase-to-neutral: 3 kW on 1, 3 + 1 kW on 2.
    _pp_expect(net4(_pp_load(["1", "2"], [6e3]), _pp_load(["2", "4"], [1e3])), ["2", "4"], "SINGLE_PHASE", "SINGLE_PHASE", 7e3)
    # A delta load leaves the neutral out.
    for grounded in ("svc", nothing)
        _pp_expect(net4(_pp_load(["1", "2", "3"], fill(1e3, 3); cfg = "DELTA"); grounded), ["1", "2", "3"], "DELTA", "THREE_LEG", 3e3)
    end

    # The solver takes "4" for a phase of a four-wire unit, so none is placed;
    # with the roles declared it is.
    three = net4(uneven..., _pp_load(["3", "4"], [1e3]))
    @test skipped(three) == "undeclared_neutral '4'"
    _pp_expect(three, ["1", "2", "3"], "DELTA", "THREE_LEG", 9e3) do kind
        kind === :generator ? (; configuration = "DELTA") : (; inverter_topology = :THREE_LEG)
    end
    declared = deepcopy(three)
    declared["terminal_conventions"] = Dict{String,Any}("phase" => ["1", "2", "3"], "neutral" => ["4"], "earth" => String[])
    _pp_expect(declared, ["1", "2", "3", "4"], "WYE", "FOUR_LEG", 9e3)

    # On three terminals an earthed one may be the corner of a delta. Declared
    # as a phase it is one.
    corner = net4(_pp_load(["1", "2"], [1e3]), _pp_load(["2", "4"], [1e3]), _pp_load(["4", "1"], [1e3]); terminals = ["1", "2", "4"])
    @test skipped(corner) == "undeclared_earthed_terminal '4'"
    corner["terminal_conventions"] = Dict{String,Any}("phase" => ["1", "2", "3", "4"], "neutral" => String[], "earth" => String[])
    _pp_expect(corner, ["1", "2", "4"], "DELTA", "THREE_LEG", 3e3)
    # Nothing tells which of four terminals is the return.
    @test skipped(net4(_pp_load(["1", "2"], [1e3]), _pp_load(["3", "4"], [1e3]); grounded = nothing)) == "undeclared_terminal_roles"
    # An earthed terminal beside a named neutral is not a phase either.
    both = _pp_net(_pp_load(["a", "n"], [5e3]), _pp_load(["b", "g"], [3e3]); terminals = ["a", "b", "c", "g", "n"])
    both["bus"]["svc"]["perfectly_grounded_terminals"] = ["g"]
    _pp_expect(both, ["a", "n"], "SINGLE_PHASE", "SINGLE_PHASE", 8e3)
end

@testset "Recipe configuration is fitted to the loaded phases" begin
    wye = _pp_net(_pp_load(["a", "b", "c", "n"], [1e3, 3e3, 2e3]))
    gen(net, c) = _pp_gen(net; configuration = c)[1]["generator"]
    ibr(net, t) = _pp_ibr(net; inverter_topology = t)[1]["ibr"]
    three = gen(wye, "DELTA")["der_svc"]
    @test three["terminal_map"] == ibr(wye, :THREE_LEG)["pv_svc"]["terminal_map"] == ["a", "b", "c"]
    @test isapprox(three["p_max"], fill(2e3, 3); rtol = RTOL_IDENTITY)
    single = gen(wye, "SINGLE_PHASE")["der_svc"]
    @test single["terminal_map"] == ibr(wye, :single_phase)["pv_svc"]["terminal_map"] == ["b", "n"]
    @test isapprox(single["p_max"], [6e3]; rtol = RTOL_IDENTITY)
    delta = _pp_net(_pp_load(["a", "b", "c"], [1e3, 4e3, 2e3]))   # phases: 1.5, 2.5, 3 kW
    @test gen(delta, "SINGLE_PHASE")["der_svc"]["terminal_map"] == ["b", "c"]
    @test gen(delta, "WYE")["der_svc"]["terminal_map"] == ["a", "b", "c", "n"]
    pair = _pp_net(_pp_load(["a", "b"], [1e3]))
    @test gen(pair, "DELTA")["der_svc"]["terminal_map"] == ["a", "b"]
    @test isempty(gen(pair, "WYE"))
    one = _pp_net(_pp_load(["a", "n"], [1e3]))
    @test isempty(gen(one, "DELTA")) && isempty(ibr(one, :THREE_LEG))
    @test gen(one, "WYE")["der_svc"]["configuration"] == "WYE"
    @test_throws ArgumentError gen(one, "STAR")
end

@testset "Manifest and Findings record the choice" begin
    mixed = _pp_net(_pp_load(["a", "n"], [4e3]; q = [1e3]), _pp_load(["a", "b", "c"], fill(3e3, 3)))
    for (place, code) in ((_pp_gen, "I.DER.MIXED_LOADS"), (_pp_ibr, "I.IBR.MIXED_LOADS"))
        _, mf = place(mixed)
        note = only(e.note for e in mf.entries if e.field == "terminal_map")
        @test occursin("three phases carry load, neutral 'n'", note)
        @test occursin("loads: d1, d2;", note)
        # The delta puts 3 kW on every phase; the lights add 4 kW on a.
        @test occursin("a 7000.0 W / 1000.0 var, b 3000.0 W / 0.0 var, c 3000.0 W / 0.0 var", note)
        f = only(f for f in manifest_to_dict(mf)["findings_after"] if f["code"] == code)
        @test f["severity"] == "INFO"
        d = only(f for f in mf.findings_after if f.code == code).detail["buses"]["svc"]
        @test d["loads"] == ["d1", "d2"]
        @test d["terminal_map"] == ["a", "b", "c", "n"]
        # Loads with one connection are not a mix, whatever their number.
        for same in (_pp_net(_pp_load(["a", "n"], [1e3]), _pp_load(["a", "n"], [2e3])),
                     _pp_net(_pp_load(["a", "b", "c", "n"], fill(1e3, 3))))
            @test !(code in _pp_codes(place(same)[2]))
        end
    end
end

if @isdefined(_HAS_JUMP_IPOPT) && _HAS_JUMP_IPOPT
    @testset "The OPF dispatches units on the chosen terminals" begin
        fixture(parts...) = joinpath(pkgdir(BMOPFTools), "test", "data", parts...)
        split = parse_bmopf(fixture("profiler_systems", "na_mgn_split_phase.json"))      # across two legs
        delta = from_dss(fixture("pf_comparison", "pf_delta_load.dss"))                  # three-wire
        four = parse_bmopf(fixture("profiler_systems", "eu_tn_four_wire.json"))          # four-wire
        for net in (split, delta, four), (place, family) in ((_pp_gen, "generator"), (_pp_ibr, "ibr"))
            placed, _ = place(net)
            @test !isempty(placed[family])
            result = solve_opf(augment_case(placed)[1])
            @test result["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
            @test keys(result[family]) == keys(placed[family])
        end
    end
end
