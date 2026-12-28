# Tap-bound rule (#752). Both bounds, positive and ordered: a free tap. Equal
# bounds: the tap is fixed at the bound, whatever the stored tap. No bounds: the
# stored tap. Anything else is refused by the OPF build and reported as
# E.DOM.XFMR_TAP_BOUNDS_INVALID; it used to fix the tap silently. Open-delta
# bound vectors broadcast like `tap_ratio`.
#
# Expected values come from lossless units, where the tap is the pure ratio:
# V_to = V_from / (N0·t) for a single-phase unit, and V_reg,LL = a·V_src,LL for
# an open-delta regulator (the OpenDSS-validated fixed-tap model, opf_tests T15).

using Test, BMOPFTools, JuMP, Ipopt

# A lossless unit with no load (or a 5 kW load on an ideal unit) has no voltage
# drop, so the closed form holds to the solver tolerance; 1e-6 relative is well
# above SOLVER_TIGHT's 1e-11 and far below a 1 % tap step.
const TAP_CLOSED_FORM_RTOL = 1e-6

function tap_net_1ph(; bounds=Dict{String,Any}(), tap=1.0)
    x = Dict{String,Any}("bus_from" => "hv", "bus_to" => "lv",
        "terminal_map_from" => ["1", "n"], "terminal_map_to" => ["1", "n"],
        "v_nom_from" => 11000.0, "v_nom_to" => 240.0, "s_rating" => 50000.0, "tap" => tap)
    merge!(x, bounds)
    Dict{String,Any}(
        "bus" => Dict{String,Any}(
            "hv" => Dict{String,Any}("terminal_names" => ["1", "n"], "perfectly_grounded_terminals" => ["n"]),
            "lv" => Dict{String,Any}("terminal_names" => ["1", "n"], "perfectly_grounded_terminals" => ["n"])),
        "voltage_source" => Dict{String,Any}("src" => Dict{String,Any}("bus" => "hv",
            "terminal_map" => ["1"], "v_magnitude" => [11000.0], "v_angle" => [0.0], "cost" => [1.0])),
        "load" => Dict{String,Any}("ld" => Dict{String,Any}("bus" => "lv", "terminal_map" => ["1", "n"],
            "configuration" => "SINGLE_PHASE", "p_nom" => [5000.0], "q_nom" => [0.0])),
        "transformer" => Dict{String,Any}("single_phase" => Dict{String,Any}("t1" => x)))
end

function tap_net_yd(; bounds=Dict{String,Any}())
    x = Dict{String,Any}("bus_from" => "hv", "bus_to" => "lv",
        "terminal_map_from" => ["1", "2", "3", "n"], "terminal_map_to" => ["1", "2", "3"],
        "v_nom_from" => 11000.0, "v_nom_to" => 415.0, "s_rating" => 500000.0,
        "r_series_from" => 2.42, "x_series_from" => 4.84,
        "r_series_to" => 0.0034, "x_series_to" => 0.0069, "tap" => 1.0)
    merge!(x, bounds)
    Dict{String,Any}(
        "bus" => Dict{String,Any}(
            "hv" => Dict{String,Any}("terminal_names" => ["1", "2", "3", "n"], "perfectly_grounded_terminals" => ["n"]),
            "lv" => Dict{String,Any}("terminal_names" => ["1", "2", "3"])),
        "voltage_source" => Dict{String,Any}("src" => Dict{String,Any}("bus" => "hv",
            "terminal_map" => ["1", "2", "3"], "v_magnitude" => [6350.0, 6350.0, 6350.0],
            "v_angle" => [0.0, -2.0943951, 2.0943951])),
        "transformer" => Dict{String,Any}("wye_delta" => Dict{String,Any}("yd" => x)))
end

function tap_net_odr(; fields=Dict{String,Any}())
    x = Dict{String,Any}("bus_from" => "src", "bus_to" => "reg",
        "terminal_map_from" => ["1", "2", "3", "n"], "terminal_map_to" => ["1", "2", "3", "n"],
        "connection" => "ABBC", "tap_ratio" => [1.0, 1.0], "regulator_type" => "B",
        "s_rating" => 500000.0)
    merge!(x, fields)
    Dict{String,Any}(
        "bus" => Dict{String,Any}(
            "src" => Dict{String,Any}("terminal_names" => ["1", "2", "3", "n"], "perfectly_grounded_terminals" => ["n"]),
            "reg" => Dict{String,Any}("terminal_names" => ["1", "2", "3", "n"], "perfectly_grounded_terminals" => ["n"])),
        "voltage_source" => Dict{String,Any}("vs" => Dict{String,Any}("bus" => "src",
            "terminal_map" => ["1", "2", "3"], "v_magnitude" => [2400.0, 2400.0, 2400.0],
            "v_angle" => [0.0, -2.0943951, 2.0943951])),
        "transformer" => Dict{String,Any}("open_delta_regulator" => Dict{String,Any}("od" => x)))
end

tap_dom(net) = (f = Finding[]; domain_rules_check(net, f); f)
tap_hits(net, code) = filter(x -> x.code == code, tap_dom(net))
solved(r) = r["termination_status"] in SOLVED_STATUSES
vmag(r, b, t) = hypot(r["bus"][b][t]["vr"], r["bus"][b][t]["vi"])
vll(r, b, p, q) = hypot(r["bus"][b][p]["vr"] - r["bus"][b][q]["vr"],
                        r["bus"][b][p]["vi"] - r["bus"][b][q]["vi"])

@testset "Transformer tap bounds (#752)" begin
    @testset "malformed bounds: Finding and OPF refusal" begin
        cases = [
            (tap_net_1ph(bounds=Dict{String,Any}("tap_min" => 0.9)), "one_sided", nothing),
            (tap_net_1ph(bounds=Dict{String,Any}("tap_max" => 1.1)), "one_sided", nothing),
            (tap_net_1ph(bounds=Dict{String,Any}("tap_min" => 1.1, "tap_max" => 0.9)), "inverted", nothing),
            (tap_net_yd(bounds=Dict{String,Any}("tap_min" => 0.0, "tap_max" => 1.1)), "nonpositive", nothing),
            (tap_net_yd(bounds=Dict{String,Any}("tap_min" => 1.1, "tap_max" => 0.9)), "inverted", nothing),
            (tap_net_odr(fields=Dict{String,Any}("tap_ratio_min" => [0.9, 1.0],
                                                 "tap_ratio_max" => [1.1, 0.95])), "inverted", 2),
            (tap_net_odr(fields=Dict{String,Any}("tap_ratio_min" => [0.9, 0.9, 0.9],
                                                 "tap_ratio_max" => [1.1, 1.1, 1.1])), "malformed", nothing),
        ]
        for (net, reason, reg) in cases
            hit = only(tap_hits(net, "E.DOM.XFMR_TAP_BOUNDS_INVALID"))
            @test hit.detail["reason"] == reason
            @test hit.detail["regulator"] == reg
            @test_throws ArgumentError build_opf_model(net; per_unit=false, add_objective=false)
        end
    end

    @testset "valid and absent bounds raise nothing" begin
        for net in (tap_net_1ph(), tap_net_1ph(bounds=Dict{String,Any}("tap_min" => 0.9, "tap_max" => 1.1)),
                    tap_net_yd(bounds=Dict{String,Any}("tap_min" => 0.9, "tap_max" => 1.1)),
                    tap_net_odr(fields=Dict{String,Any}("tap_ratio_min" => [0.9], "tap_ratio_max" => [1.1])))
            f = tap_dom(net)
            @test !any(x -> x.code in ("E.DOM.XFMR_TAP_BOUNDS_INVALID",
                                       "I.DOM.XFMR_TAP_FIXED_AT_BOUND"), f)
        end
    end

    @testset "equal bounds fix the tap at the bound" begin
        # Stored tap 1.0, bounds 0.98: the OPF must use 0.98. Ideal unit, so
        # |V_lv| = 11000 / (N0 · 0.98) = 240 / 0.98 V exactly.
        net = tap_net_1ph(bounds=Dict{String,Any}("tap_min" => 0.98, "tap_max" => 0.98))
        hit = only(tap_hits(net, "I.DOM.XFMR_TAP_FIXED_AT_BOUND"))
        @test hit.detail["bound"] == 0.98 && hit.detail["stored_tap"] == 1.0
        for pu in (false, true)
            r = solve_opf(net; optimizer=Ipopt.Optimizer, per_unit=pu, solver_options=SOLVER_TIGHT)
            @test solved(r)
            @test isapprox(r["transformer"]["t1"]["tap"], 0.98; rtol=TAP_CLOSED_FORM_RTOL)
            @test isapprox(vmag(r, "lv", "1"), 240.0 / 0.98; rtol=TAP_CLOSED_FORM_RTOL)
        end
    end

    @testset "open-delta: equal bounds per regulator and broadcast" begin
        # Lossless open-delta, no load: V_reg,LL = a_j · V_src,LL on each pair.
        for (fields, a) in (
                (Dict{String,Any}("tap_ratio_min" => [1.05, 1.025], "tap_ratio_max" => [1.05, 1.025]), (1.05, 1.025)),
                # One entry applies to both regulators, as for tap_ratio.
                (Dict{String,Any}("tap_ratio_min" => [1.05], "tap_ratio_max" => [1.05]), (1.05, 1.05)),
                (Dict{String,Any}("tap_ratio_min" => 1.04, "tap_ratio_max" => 1.04), (1.04, 1.04)))
            net = tap_net_odr(; fields)
            # The schema accepts the scalar and one-entry forms the engine reads.
            # Declaring the draft spec makes schema_check run the JSON Schema layer.
            declared = merge(net, Dict{String,Any}("meta" => Dict{String,Any}("\$schema" =>
                "https://raw.githubusercontent.com/frederikgeth/bmopf-report/main/draft_schema_and_networks/draft_bmopf_schema.json")))
            schema = schema_check(declared, Finding[])
            @test schema["jsonschema_ran"] && schema["jsonschema_valid"]
            @test length(tap_hits(net, "I.DOM.XFMR_TAP_FIXED_AT_BOUND")) == 2
            r = solve_opf(net; optimizer=Ipopt.Optimizer, solver_options=SOLVER_TIGHT)
            @test solved(r)
            @test isapprox(r["transformer"]["od"]["tap_ratio"], collect(a); rtol=TAP_CLOSED_FORM_RTOL)
            @test isapprox(vll(r, "reg", "1", "2"), a[1] * vll(r, "src", "1", "2"); rtol=TAP_CLOSED_FORM_RTOL)
            @test isapprox(vll(r, "reg", "2", "3"), a[2] * vll(r, "src", "2", "3"); rtol=TAP_CLOSED_FORM_RTOL)
        end
        # A one-entry free range frees both regulators (it used to free only
        # regulator 1).
        net = tap_net_odr(fields=Dict{String,Any}("tap_ratio_min" => [0.9], "tap_ratio_max" => [1.1]))
        m = build_opf_model(net; per_unit=false, add_objective=false)
        @test count(v -> startswith(JuMP.name(v), "tap_od_"), JuMP.all_variables(m.model)) == 2
    end
end

# A stored tap that defines no turns ratio. A regulator's `tap_ratio = 0` used to
# solve as tap 1 while the Ybus refused it, and a negative ordinary `tap` was
# read as a polarity reversal; both now stop at one rule (#897).
@testset "stored tap that defines no turns ratio (#897)" begin
    tap_net_reg(a) = begin
        net = tap_net_1ph()
        x = pop!(net["transformer"], "single_phase")["t1"]
        delete!(x, "tap")
        x["v_nom_to"] = x["v_nom_from"]; x["tap_ratio"] = a
        # Leakage, so that the unit has a primitive admittance.
        merge!(x, Dict{String,Any}("r_series_from" => 1.0, "x_series_from" => 1.0,
                                   "r_series_to" => 1.0, "x_series_to" => 1.0))
        net["transformer"]["single_phase_autotransformer"] = Dict{String,Any}("t1" => x)
        net
    end
    tap_net_1ph_z(t) = (net = tap_net_1ph(; tap=t);
        merge!(net["transformer"]["single_phase"]["t1"], Dict{String,Any}(
            "r_series_from" => 24.0, "x_series_from" => 48.0)); net)
    code = "E.DOM.XFMR_TAP_INVALID"

    # 1e-320 is positive and finite, but its reciprocal overflows.
    for bad in (0, 0.0, -1.0, NaN, Inf, 1e-320, true), make in (tap_net_reg, tap_net_1ph_z)
        net = make(bad)
        hit = only(tap_hits(net, code))
        @test hit.severity == ERROR && hit.component_id == "t1"
        @test hit.detail["reason"] == "invalid_value"
        @test hit.detail["field"] == (make === tap_net_reg ? "tap_ratio" : "tap")
        @test_throws ArgumentError build_opf_model(net; per_unit=false, add_objective=false)
        @test_throws ArgumentError solve_pf(net)
        @test_throws ArgumentError ybus_passive(net)
        @test code in [f.code for f in analyze(net).findings]
    end
    @test_throws ArgumentError BMOPFTools._autotransformer_neff(0.0, "B")
    @test_throws ArgumentError BMOPFTools._autotransformer_neff(0.0, "A")

    # Open delta: the entry is named; a vector of the wrong length is malformed.
    hit = only(tap_hits(tap_net_odr(fields=Dict{String,Any}("tap_ratio" => [1.0, 0.0])), code))
    @test hit.detail["regulator"] == 2
    for v in (Float64[], [1.0, 1.0, 1.0])
        net = tap_net_odr(fields=Dict{String,Any}("tap_ratio" => v))
        @test only(tap_hits(net, code)).detail["reason"] == "malformed"
        @test_throws ArgumentError build_opf_model(net; per_unit=false, add_objective=false)
    end
    @test JSON3.read(JSON3.write(hit.detail), Dict{String,Any}) == hit.detail

    # A plain number applies to both regulators in every builder, as a one-entry
    # vector does; the Ybus used to refuse it.
    odr(v) = (net = parse_bmopf(joinpath(@__DIR__, "data", "open_delta_shared_bond.json"));
        net["transformer"]["open_delta_regulator"]["t"]["tap_ratio"] = v; net)
    both = ybus_passive(odr([1.05, 1.05]))
    for v in (1.05, [1.05])
        net = odr(v)
        @test isempty(tap_hits(net, code))
        @test ybus_passive(net).Y == both.Y
        @test ybus_augmented(net) !== nothing
        @test build_opf_model(net; add_objective=false) !== nothing
    end
    for v in (0.0, -1.05)
        err = try ybus_passive(odr(v)); nothing catch e; e end
        @test err isa ArgumentError && occursin("tap_ratio", err.msg) && occursin("between h and l", err.msg)
        @test length(tap_hits(odr(v), code)) == 1
        @test_throws ArgumentError build_opf_model(odr(v); add_objective=false)
    end
    # Projecting a solved free arm keeps the other arm's stored value.
    for (stored, other) in ((1.02, 1.02), ([1.02], 1.02), (nothing, 1.0))
        net = odr(stored)
        stored === nothing && delete!(net["transformer"]["open_delta_regulator"]["t"], "tap_ratio")
        res = Dict{String,Any}("transformer" => Dict{String,Any}("t" =>
            Dict{String,Any}("tap_ratio" => Any[0.98, missing])))
        out = project_solution(net, res)
        @test out["transformer"]["open_delta_regulator"]["t"]["tap_ratio"] == [0.98, other]
    end

    # A bound follows the rule of the stored tap: 1e-320 is positive, but its
    # reciprocal overflows. The refusal names the transformer.
    for (net, tid) in ((tap_net_1ph(bounds=Dict{String,Any}("tap_min" => 1e-320, "tap_max" => 1.1)), "t1"),
                       (tap_net_odr(fields=Dict{String,Any}("tap_ratio_min" => 1e-320, "tap_ratio_max" => 1.1)), "od"))
        @test all(h -> h.detail["reason"] == "malformed", tap_hits(net, "E.DOM.XFMR_TAP_BOUNDS_INVALID"))
        @test !isempty(tap_hits(net, "E.DOM.XFMR_TAP_BOUNDS_INVALID"))
        err = try build_opf_model(net; per_unit=false, add_objective=false); nothing catch e; e end
        @test err isa ArgumentError && occursin("'$tid'", err.msg)
    end

    # Bounds do not excuse an invalid stored tap: a power flow drops the bounds.
    free = tap_net_1ph(; tap=0.0, bounds=Dict{String,Any}("tap_min" => 0.9, "tap_max" => 1.1))
    @test length(tap_hits(free, code)) == 1
    @test_throws ArgumentError build_opf_model(free; per_unit=false, add_objective=false)

    # Valid and absent taps raise nothing.
    absent = tap_net_1ph(); delete!(absent["transformer"]["single_phase"]["t1"], "tap")
    for net in (tap_net_reg(0.9), tap_net_reg(1.1), tap_net_1ph_z(1), absent, tap_net_odr(),
                tap_net_odr(fields=Dict{String,Any}("tap_ratio" => [1.05])), tap_net_yd())
        @test isempty(tap_hits(net, code))
    end
    # Closed form for a small valid tap on a lossless unit: V_to = a·V_from.
    net = tap_net_reg(0.5); x = net["transformer"]["single_phase_autotransformer"]["t1"]
    foreach(k -> delete!(x, k), ("r_series_from", "x_series_from", "r_series_to", "x_series_to"))
    @test isapprox(vmag(solve_pf(net), "lv", "1"), 0.5 * 11000.0; rtol=TAP_CLOSED_FORM_RTOL)
end
