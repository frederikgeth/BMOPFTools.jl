# The weak-activity screens of opt_profile and opf_differentiability_report
# classify a binding row by its dimensionless multiplier elasticity, so the
# same solution gives the same classification in SI and in per unit.
#
# Evidence: the 11 kV feeder below has one binding voltage cap whose raw dual
# is about 9e-7 per V² in SI and about 35 in per unit. An absolute threshold on
# the raw dual (the previous screen, 1e-6) called it weakly active in SI only.
# The elasticity is a property of the solution, so both solves must agree.

using Test
using BMOPFTools
using JuMP
using Ipopt

# Two solves at Ipopt tol = 1e-10 in different coordinates: the elasticity
# of an active row agrees to about 1e-8 relative; 1e-5 leaves margin.
const ACTIVITY_RTOL_MODE = 1e-5

const _ACTIVITY_RATIO = 6350 / 240

# A cheap generator exports through a resistive line until the receiving
# 11 kV-class bus reaches its voltage cap.
_activity_mv_net() = parse_bmopf("""
    {"bus":{
        "src":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]},
        "b1": {"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"],
               "v_min":[$(200 * _ACTIVITY_RATIO)],"v_max":[$(245 * _ACTIVITY_RATIO)]}},
     "voltage_source":{"vs":{"bus":"src","terminal_map":["1"],
         "v_magnitude":[$(240 * _ACTIVITY_RATIO)],"v_angle":[0.0],"cost":[0.30]}},
     "linecode":{"lc":{"R_series_1_1":$(0.2 * _ACTIVITY_RATIO^2)}},
     "line":{"l1":{"bus_from":"src","bus_to":"b1",
         "terminal_map_from":["1"],"terminal_map_to":["1"],
         "linecode":"lc","length":1.0}},
     "load":{"ld":{"bus":"b1","terminal_map":["1","n"],
         "configuration":"SINGLE_PHASE","p_nom":[2000.0],"q_nom":[0.0]}},
     "generator":{"g":{"bus":"b1","terminal_map":["1","n"],
         "configuration":"SINGLE_PHASE",
         "p_min":[0.0],"p_max":[20000.0],"q_min":[0.0],"q_max":[0.0],
         "cost":[0.05]}}}
    """; from_string=true)

_activity_optimizer() = optimizer_with_attributes(Ipopt.Optimizer,
    "print_level" => 0, "tol" => 1e-10)

@testset "weak-activity screens are scale-invariant" begin
    net = _activity_mv_net()
    profiles = Dict{Bool,Dict{String,Any}}()
    for per_unit in (false, true)
        result = solve_opf(net; per_unit, optimizer = _activity_optimizer())
        @test result["termination_status"] == "LOCALLY_SOLVED"
        profiles[per_unit] = result["opt_profile"]
    end
    si, pu = profiles[false], profiles[true]
    @test si["n_active"] == pu["n_active"] >= 1
    @test si["n_weakly_active"] == pu["n_weakly_active"] == 0
    @test si["strict_complementarity"] == pu["strict_complementarity"] == true
    @test isapprox(si["median_active_elasticity"], pu["median_active_elasticity"];
                   rtol = ACTIVITY_RTOL_MODE)
    @test isapprox(si["max_active_elasticity"], pu["max_active_elasticity"];
                   rtol = ACTIVITY_RTOL_MODE)

    # The raw duals of the binding cap differ by its base, by more than six
    # orders of magnitude; the previous absolute screen (1e-6) lay between them.
    elasticity = pu["max_active_elasticity"]
    raw = Dict{Bool,Float64}()
    for per_unit in (false, true)
        ctx = build_opf_model(net; per_unit, optimizer = _activity_optimizer())
        optimize_opf!(ctx)
        key = only(filter(k -> k.family == :bus_voltage_upper,
                          opf_object_keys(ctx; kind = :constraint)))
        raw[per_unit] = abs(JuMP.dual(opf_object(ctx, key)))
        report(tolerance) = opf_differentiability_report(ctx;
            dual_tolerance = tolerance).weakly_active_constraints
        # Positive: the cap is strongly active at the old absolute threshold.
        @test isempty(report(1e-6))
        # Boundary: the classification switches at the elasticity, in both modes.
        @test isempty(report(0.5 * elasticity))
        @test length(report(2.0 * elasticity)) == 1
    end
    @test raw[false] < 1e-6 < raw[true]
    @test raw[true] / raw[false] > 1e6
end

@testset "weak activity at a vanishing objective" begin
    # min (x - θ)² s.t. x ≤ 0 at θ = 0: the optimum x = 0 is a kink where the
    # bound is active with a zero multiplier and the objective is zero, so a
    # relative measure is 0/0. The screen falls back to the raw multiplier.
    net = parse_bmopf("""
    {"bus":{"b":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]}},
     "voltage_source":{"grid":{"bus":"b","terminal_map":["1"],
         "v_magnitude":[1000.0],"v_angle":[0.0]}}}
    """; from_string=true)
    ctx = build_opf_model(net; optimizer = _activity_optimizer(),
                          per_unit = false, add_objective = false)
    model = BMOPFTools.opf_model(ctx)
    x = JuMP.@variable(model, kink_decision)
    JuMP.@constraint(model, kink_bound, x <= 0.0)
    JuMP.@objective(model, Min, x^2)
    enforce_kcl!(ctx)
    JuMP.optimize!(model)
    report = opf_differentiability_report(ctx;
        active_tolerance = 5e-5, transition_tolerance = 1e-4, dual_tolerance = 1e-4)
    @test "kink_bound" in report.active_constraints
    @test "kink_bound" in report.weakly_active_constraints
end
