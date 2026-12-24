# Length of an apparent-power limit (#897). `s_max` has one entry per coil
# (generator, IBR) or per conductor (line, linecode, switch). A shorter vector
# used to leave the trailing entries unlimited, a longer one was truncated and a
# scalar limited the first entry only; the solve reported success. The builder
# now refuses these records, and the integrity check names the element with the
# expected and the observed length.
#
# Expected dispatch: each coil is paid to generate, its box allows 9 kW at zero Q,
# and nothing else in the network binds, so the optimum is min(9 kW, s_max[k]).

using Test, BMOPFTools, JuMP, Ipopt, JSON3

const _SML_BOX_W = 9000.0
const _SML_CAP_VA = 3000.0
# Ipopt's default bound relaxation (1e-8 relative) and tolerance set the error of
# an active limit; 1e-5 is far above both and far below the 3 kW against 9 kW.
const _SML_ACTIVE_RTOL = 1e-5

function _sml_net()
    names() = ["a", "b", "c", "n"]
    lc = Dict{String,Any}("i_max" => fill(1000.0, 4))
    for i in 1:4
        lc["R_series_$(i)_$(i)"] = 1e-4; lc["X_series_$(i)_$(i)"] = 1e-4
    end
    Dict{String,Any}(
        "bus" => Dict{String,Any}(b => Dict{String,Any}("terminal_names" => names())
                                  for b in ("s", "m", "e")),
        "voltage_source" => Dict{String,Any}("vs" => Dict{String,Any}("bus" => "s",
            "terminal_map" => ["a", "b", "c"], "v_magnitude" => fill(230.0, 3),
            "v_angle" => [0.0, -2pi / 3, 2pi / 3], "cost" => fill(1.0, 3))),
        "linecode" => Dict{String,Any}("lc" => lc),
        "line" => Dict{String,Any}("l" => Dict{String,Any}("bus_from" => "s", "bus_to" => "m",
            "length" => 100.0, "linecode" => "lc",
            "terminal_map_from" => names(), "terminal_map_to" => names())),
        "switch" => Dict{String,Any}("sw" => Dict{String,Any}("bus_from" => "m", "bus_to" => "e",
            "open_switch" => false, "i_max" => fill(1000.0, 4),
            "terminal_map_from" => names(), "terminal_map_to" => names())))
end

function _sml_device(kind, topology, s_max)
    net = _sml_net()
    star = topology in ("WYE", "FOUR_LEG")
    d = Dict{String,Any}("bus" => "e", "p_min" => zeros(3), "p_max" => fill(_SML_BOX_W, 3),
        "q_min" => zeros(3), "q_max" => zeros(3), "cost" => fill(-1.0, 3),
        "terminal_map" => star ? ["a", "b", "c", "n"] : ["a", "b", "c"])
    d[kind == "generator" ? "configuration" : "topology"] = topology
    kind == "ibr" && (d["prime_mover"] = "PV")
    s_max === nothing || (d["s_max"] = s_max)
    net[kind] = Dict{String,Any}("d" => d)
    net
end

_sml_hits(net) = (f = Finding[]; integrity_check(net, f);
    [x for x in f if x.code == "W.INT.DIM_MISMATCH" && get(x.detail, "field", "") == "s_max"])
function _sml_refused(net, kind, id, expected; shape)
    hit = only(_sml_hits(net))
    @test hit.component_type == kind && hit.component_id == id
    @test hit.detail["expected_lengths"][end] == expected
    @test get(hit.detail["observed_shape"], "length", nothing) == shape
    @test JSON3.read(JSON3.write(hit.detail), Dict{String,Any}) == hit.detail
    @test_throws ArgumentError build_opf_model(net)
end
_sml_shape(v) = v isa AbstractVector ? length(v) : nothing

@testset "s_max length (#897)" begin
    bad = (fill(_SML_CAP_VA, 2), fill(_SML_CAP_VA, 1), fill(_SML_CAP_VA, 4), _SML_CAP_VA)

    @testset "$kind $topology" for (kind, topology) in (("generator", "WYE"),
            ("generator", "DELTA"), ("ibr", "FOUR_LEG"), ("ibr", "THREE_LEG"))
        for s in bad
            _sml_refused(_sml_device(kind, topology, s), Symbol(kind), "d", 3; shape=_sml_shape(s))
        end
        # Full length: every coil is capped. An explicit Inf frees its coil only.
        for s in (fill(_SML_CAP_VA, 3), [_SML_CAP_VA, _SML_CAP_VA, Inf])
            net = _sml_device(kind, topology, s)
            @test isempty(_sml_hits(net))
            res = solve_opf(net)
            @test res["termination_status"] in SOLVED_STATUSES
            for (k, t) in enumerate(("a", "b", "c"))
                @test isapprox(res[kind]["d"][t]["pg"], min(_SML_BOX_W, s[k]); rtol=_SML_ACTIVE_RTOL)
            end
        end
        # Empty means "no authored limits" on a device.
        net = _sml_device(kind, topology, Float64[])
        @test isempty(_sml_hits(net))
        @test build_opf_model(net) !== nothing
    end

    # An IBR keeps s_max as a droop base in a power flow, so that refuses it too.
    @test_throws ArgumentError solve_pf(_sml_device("ibr", "FOUR_LEG", fill(_SML_CAP_VA, 2)))
    # A generator's s_max is an operating limit, which a power flow drops.
    fixed = _sml_device("generator", "WYE", fill(_SML_CAP_VA, 2))
    fixed["generator"]["d"]["p_min"] = fill(_SML_BOX_W, 3)
    @test solve_pf(fixed)["termination_status"] in SOLVED_STATUSES
    # `analyze` summarizes an empty IBR rating instead of failing on it.
    @test analyze(_sml_device("ibr", "FOUR_LEG", Float64[])).results[:inventory]["ibr"]["total_s_max_va"] == 0.0

    @testset "$family" for (family, id, kind) in (("line", "l", :line), ("switch", "sw", :switch),
                                                  ("linecode", "lc", :linecode))
        # An empty vector is refused here: on a line it would cancel the
        # linecode's rating without saying so.
        for s in (fill(5e4, 3), fill(5e4, 5), Float64[], 5e4)
            net = _sml_net(); net[family][id]["s_max"] = s
            _sml_refused(net, kind, id, 4; shape=_sml_shape(s))
        end
        for s in (fill(5e4, 4), [5e4, 5e4, 5e4, Inf])
            net = _sml_net(); net[family][id]["s_max"] = s
            @test isempty(_sml_hits(net))
            @test build_opf_model(net) !== nothing
        end
    end
    # A line that overrides a malformed linecode rating is built; the linecode is
    # still reported.
    net = _sml_net()
    net["linecode"]["lc"]["s_max"] = fill(5e4, 3); net["line"]["l"]["s_max"] = fill(5e4, 4)
    @test only(_sml_hits(net)).component_type == :linecode
    @test build_opf_model(net) !== nothing
    # The same for a rating taken from a linecode without a series matrix of its
    # own: the line is named, since the linecode has no dimension.
    net = _sml_net()
    for i in 1:4, q in ("R", "X")
        net["line"]["l"]["$(q)_series_$(i)_$(i)"] = 1e-2
    end
    delete!(net["line"]["l"], "length")
    net["linecode"]["lc"] = Dict{String,Any}("s_max" => fill(5e4, 3))
    _sml_refused(net, :line, "l", 4; shape=3)

    # A droop curve is a fraction of s_max, so an unlimited coil has no curve.
    droop(s) = (n = _sml_device("ibr", "FOUR_LEG", s); n["ibr"]["d"]["control_profile"] = "v";
        n["control_profile"] = Dict{String,Any}("v" => Dict{String,Any}("volt_var" =>
            Dict{String,Any}("breakpoints" => [207.0, 220.0, 240.0, 253.0], "q_limits" => [0.44, -0.6])));
        foreach(k -> delete!(n["ibr"]["d"], k), ("q_min", "q_max")); n)
    unsupported(n) = any(x -> x.code == "E.INT.DROOP_UNSUPPORTED", analyze(n).findings)
    @test !unsupported(droop(fill(_SML_CAP_VA, 3))) && build_opf_model(droop(fill(_SML_CAP_VA, 3))) !== nothing
    unlimited = droop([_SML_CAP_VA, _SML_CAP_VA, Inf])
    @test unsupported(unlimited)
    @test_throws ArgumentError build_opf_model(unlimited)
    @test_throws ArgumentError solve_pf(unlimited)

    # An explicit "no limit" on the neutral is not a power limit on the neutral.
    neutral_hits(net) = (f = Finding[]; domain_rules_check(net, f);
        [x for x in f if x.code == "W.DOM.POWER_LIMIT_NEUTRAL"])
    net = _sml_net(); net["line"]["l"]["s_max"] = [5e4, 5e4, 5e4, Inf]
    @test isempty(neutral_hits(net))
    net["line"]["l"]["s_max"] = fill(5e4, 4)
    @test length(neutral_hits(net)) == 1
end
