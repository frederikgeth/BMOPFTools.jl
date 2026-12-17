# Per-unit OPF and Ipopt's absolute constraint-violation tolerance (issue #561).
#
# An OPF whose limits pin every decision is a square problem, like a power
# flow. When Ipopt's iteration stalls on one it stops once the unscaled
# constraint violation is below `constr_viol_tol` (Feasible_Point_Found), and
# Ipopt.jl reports LOCALLY_SOLVED. The default tolerance, 1e-4, is absolute: in
# per unit it is 1e-4 of each row's base, on a KCL row at a 1 MVA base and a
# 120 V bus about 0.8 A. `solve_opf` and `solve_feasibility_opf` therefore set
# it to 1e-8 in per unit, as `solve_pf` does (`pf_square_tolerance_tests.jl`).
#
# Two witnesses. The first is the reproduction in issue #561 (below). The
# second is the loaded center-tap deck of the OpenDSS comparison set, with
# its ratings removed and an off-nominal tap. Every decision is fixed by the
# source and the constant-power loads, so the high-voltage winding current is
# determined. A limit 1 % below that current leaves no feasible point. Two
# independent pieces of evidence say so, neither of them the status under test:
# the SI solve, where Ipopt's default tolerance is in amperes, rejects the case,
# and any per-unit point reported solved is checked against Kirchhoff's current
# law by the solution profiler. Before the change the classic, consistent and
# zone-local per-unit solves reported the case solved at a point that violated
# KCL by 1.55 A at an LV terminal.

@isdefined(PFSQ_R) || include("pf_square_tolerance_fixture.jl")

# The tap that moves the operating point off the nominal ratio.
const OPFTOL_TAP = 0.95
# Relative offset of the current limit from the current the loads draw: the
# limit is set this far inside (infeasible) or outside (feasible).
const OPFTOL_LIMIT_OFFSET = 0.01
# Offset of the witness that Ipopt's default `constr_viol_tol` (1e-4 pu)
# accepts. Ipopt stalls at a point whose unscaled violation is about
# 9.3e-3 pu per unit of offset, so at OPFTOL_LIMIT_OFFSET it is 9.3e-5 pu,
# 7 % inside the tolerance: perturbing the limit by 1e-9 relative, as a
# different CPU or BLAS can, flipped 1 to 7 solves in 100 to
# LOCALLY_INFEASIBLE. At 0.1 % the violation is about 1e-5 pu, ten times
# inside the tolerance, and the profiler still finds KCL breached by about
# seven times its tolerance.
const OPFTOL_ACCEPTED_OFFSET = 0.001
const OPFTOL_DECK = joinpath(@__DIR__, "data", "pf_comparison", "pf_center_tap_loaded.dss")

function opftol_net()
    net = from_dss(OPFTOL_DECK)
    ct = net["transformer"]["center_tap"]["t1"]
    # The deck's only rating; the witness constrains the HV current instead.
    delete!(ct, "s_rating")
    ct["tap"] = OPFTOL_TAP
    return net
end

# The high-voltage winding current the loads draw, from an unconstrained solve.
function opftol_hv_current(net)
    res = solve_opf(net; per_unit=false, solver_options=SOLVER_TIGHT)
    @test res["termination_status"] in SOLVED_STATUSES
    return res["transformer"]["t1"]["fr"]["1"]["cm"]
end

function opftol_limited(net, limit)
    limited = deepcopy(net)
    limited["transformer"]["center_tap"]["t1"]["i_max_from"] = fill(limit, 2)
    return limited
end

# Largest KCL residual over the tolerance the profiler accepts; ≤ 1 holds KCL.
opftol_kcl_ratio(net, res) = profile_solution(net, res).results[:solution][
    "equation_residuals"]["nodal_balance"]["max_tolerance_ratio"]

# The per-unit policies of the witness. Voltage bases follow the deck's
# 7.2 kV / 120 V windings; the zone-local policy uses one power base, the form
# in which the pre-change default accepted the witness.
function opftol_policies(net)
    vb = Dict(b => (b == "lv" ? 120.0 : 7200.0) for b in keys(net["bus"]))
    pb = Dict(b => 1e6 for b in keys(net["bus"]))
    return ("classic" => OpfScaling(:classic),
            "consistent" => OpfScaling(; voltage_bases=vb, power_base=1e6),
            "zone" => OpfScaling(; voltage_bases=vb, power_bases=pb))
end

# The raw `constr_viol_tol` on the model as built, or `nothing` if unset.
function opftol_constr_viol_tol(solve, net; kwargs...)
    seen = Ref{Any}(nothing)
    hook(ctx) = (seen[] = try
        JuMP.get_attribute(ctx.model, "constr_viol_tol")
    catch err
        err isa KeyError || err isa MOI.GetAttributeNotAllowed || rethrow()
        nothing
    end)
    solve(net; model_hook! = hook, kwargs...)
    return seen[]
end

# The reproduction in issue #561: a 230 V source feeds a fixed 8 kW + 2 kvar
# constant-power load through a 0.05 Ω line. The source supplies the load and
# the line loss, V_s I* = S + R|I|², so x = |I|² solves
# V_s² x = (P + R x)² + Q²; every operating point carries one of its two roots,
# the smaller at the high-voltage solution. A line limit 1 % below that current
# leaves no feasible point.
const OPFTOL_P = 8000.0     # W
const OPFTOL_Q = 2000.0     # var

function opftol_line_net(limit)
    net = parse_bmopf("""
    {"bus":{"src":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]},
            "b":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]}},
     "voltage_source":{"vs":{"bus":"src","terminal_map":["1"],"v_magnitude":[$(PFSQ_VS)],"v_angle":[0.0]}},
     "linecode":{"lc":{"R_series_1_1":$(PFSQ_R)}},
     "line":{"l":{"bus_from":"src","bus_to":"b","terminal_map_from":["1"],
                  "terminal_map_to":["1"],"linecode":"lc","length":1.0}},
     "load":{"ld":{"bus":"b","terminal_map":["1","n"],"configuration":"SINGLE_PHASE",
                   "p_nom":[$(OPFTOL_P)],"q_nom":[$(OPFTOL_Q)]}}}
    """; from_string=true)
    net["line"]["l"]["i_max"] = [limit]
    return net
end

function opftol_line_current()
    b = 2 * OPFTOL_P * PFSQ_R - PFSQ_VS^2
    x = (-b - sqrt(b^2 - 4 * PFSQ_R^2 * (OPFTOL_P^2 + OPFTOL_Q^2))) / (2 * PFSQ_R^2)
    return sqrt(x)
end

@testset "Per-unit OPF: absolute constraint-violation tolerance (#561)" begin
    if !_HAS_JUMP_IPOPT
        @test_skip "JuMP/Ipopt not in load path"
    else
    quiet = ("print_level" => 0,)
    net = opftol_net()

    @testset "the default is set in per unit only, before solver_options" begin
        small = pfsq_net(8000.0)
        for solve in (solve_opf, solve_feasibility_opf)
            @test opftol_constr_viol_tol(solve, small; solver_options=quiet) ==
                  PFSQ_DEFAULT_TOL
            for (_, policy) in opftol_policies(net)[2:end]
                # Explicit per-unit policies on the witness's own buses.
                @test opftol_constr_viol_tol(solve, net; scaling_policy=policy,
                                             solver_options=quiet) == PFSQ_DEFAULT_TOL
            end
            @test opftol_constr_viol_tol(solve, small; per_unit=false,
                                         solver_options=quiet) === nothing
            @test opftol_constr_viol_tol(solve, small; scaling_policy=OpfScaling(:si),
                                         solver_options=quiet) === nothing
            caller = 1e-6
            @test opftol_constr_viol_tol(solve, small;
                solver_options=(quiet..., "constr_viol_tol" => caller)) == caller
        end
    end

    cm = opftol_hv_current(net)
    tight = opftol_limited(net, (1 - OPFTOL_LIMIT_OFFSET) * cm)
    loose = opftol_limited(net, (1 + OPFTOL_LIMIT_OFFSET) * cm)

    @testset "a current limit below the drawn current is rejected" begin
        # Reference: in SI the default tolerance is in amperes.
        si = solve_opf(tight; per_unit=false, solver_options=quiet)
        @test si["termination_status"] in PFSQ_REJECTED
        for (name, policy) in opftol_policies(net)
            @testset "$name" begin
                res = solve_opf(tight; scaling_policy=policy, solver_options=quiet)
                @test res["termination_status"] in PFSQ_REJECTED
                # Whatever the status, a solved point must satisfy KCL.
                res["termination_status"] in SOLVED_STATUSES &&
                    @test opftol_kcl_ratio(tight, res) <= 1
            end
        end
    end

    @testset "solver_options restore Ipopt's default and the KCL violation" begin
        # With Ipopt's own default the case is reported solved at a point the
        # profiler finds in breach of Kirchhoff's current law: the residual
        # the per-unit default removes. The witness is the limit
        # OPFTOL_ACCEPTED_OFFSET below the drawn current, whose least
        # violation sits well inside Ipopt's default (see the constant).
        near = opftol_limited(net, (1 - OPFTOL_ACCEPTED_OFFSET) * cm)
        @test solve_opf(near; solver_options=quiet)["termination_status"] in
              PFSQ_REJECTED
        res = solve_opf(near; solver_options=(quiet...,
            "constr_viol_tol" => PFSQ_IPOPT_DEFAULT_TOL))
        @test res["termination_status"] in SOLVED_STATUSES
        @test opftol_kcl_ratio(near, res) > 1
    end

    @testset "a limit above the drawn current still solves and holds KCL" begin
        for (name, policy) in (opftol_policies(net)..., "SI" => OpfScaling(:si))
            @testset "$name" begin
                res = solve_opf(loose; scaling_policy=policy, solver_options=quiet)
                @test res["termination_status"] in SOLVED_STATUSES
                @test opftol_kcl_ratio(loose, res) <= 1
            end
        end
    end

    @testset "issue #561 reproduction: a line limit below the load current" begin
        limit = (1 - OPFTOL_LIMIT_OFFSET) * opftol_line_current()
        net561 = opftol_line_net(limit)
        si = solve_opf(net561; per_unit=false, solver_options=quiet)
        @test si["termination_status"] in PFSQ_REJECTED
        res = solve_opf(net561; solver_options=quiet)
        @test res["termination_status"] in PFSQ_REJECTED
        # Whatever the status, a solved result must deliver the setpoint,
        # recomputed from the bus voltages and the line resistance.
        res["termination_status"] in SOLVED_STATUSES &&
            @test abs(pfsq_delivered(res) - OPFTOL_P) <= PFSQ_RESIDUAL_W
        # At Ipopt's own default the case is reported solved with load
        # power missing (84 W in the issue).
        old = solve_opf(net561; solver_options=(quiet...,
            "constr_viol_tol" => PFSQ_IPOPT_DEFAULT_TOL))
        @test old["termination_status"] in SOLVED_STATUSES
        @test OPFTOL_P - pfsq_delivered(old) > PFSQ_RESIDUAL_W
        # Boundary: a limit 1 % above the current solves to the setpoint.
        ok = solve_opf(opftol_line_net((1 + OPFTOL_LIMIT_OFFSET) * opftol_line_current());
                       solver_options=quiet)
        @test ok["termination_status"] in SOLVED_STATUSES
        @test abs(pfsq_delivered(ok) - OPFTOL_P) <= PFSQ_RESIDUAL_W
    end

    @testset "the feasibility OPF reports the shortfall as slack" begin
        # Lowering the HV current by δ = OPFTOL_LIMIT_OFFSET · cm takes slack
        # current at the LV legs of about δ times the 60:1 turns ratio, so
        # the total slack is at least δ.
        res = solve_feasibility_opf(tight; solver_options=quiet)
        @test res["termination_status"] in SOLVED_STATUSES
        @test res["total_slack_magnitude_A"] > OPFTOL_LIMIT_OFFSET * cm
    end
    end
end
