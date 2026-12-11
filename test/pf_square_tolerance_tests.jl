# Per-unit power flow and Ipopt's square-problem exit (issue #561).
#
# A power flow has as many equality constraints as free variables. When
# Ipopt's iteration stalls on such a square problem, it stops once the
# unscaled constraint violation is below `constr_viol_tol` and returns
# Feasible_Point_Found, which Ipopt.jl reports as LOCALLY_SOLVED. Ipopt's
# default `constr_viol_tol`, 1e-4, is absolute: in per unit at a 1 MVA base it
# accepts 100 W missing from a power-balance row. `solve_pf` therefore sets it
# to 1e-8 by default in per unit.
#
# The fixture: a 230 V source feeds a constant-power load through a purely
# resistive line of R = 0.05 Ω. With V_s the source voltage and I the line
# current, the power delivered to the load is P = V_s I - R I², which is at
# most V_s² / (4R) = 264.5 kW (at I = V_s / 2R). Above that no power-flow
# solution exists; that closed form, not a solver status, is the evidence.
# The delivered power is recomputed from the bus voltages and the series
# resistance, P = Re(V_b · conj((V_s - V_b) / R)), not read from the load's
# reported `pd`.

@isdefined(PFSQ_R) || include("pf_square_tolerance_fixture.jl")

@testset "Per-unit power flow: square-problem feasibility tolerance (#561)" begin
    if !_HAS_JUMP_IPOPT
        @test_skip "JuMP/Ipopt not in load path"
    else
    quiet = ("print_level" => 0,)

    @testset "the default is set in per unit only, before solver_options" begin
        @test pfsq_constr_viol_tol(solver_options=quiet) == PFSQ_DEFAULT_TOL
        @test pfsq_constr_viol_tol(per_unit=false, solver_options=quiet) === nothing
        @test pfsq_constr_viol_tol(
            scaling_policy=BMOPFTools.SIUnitsScaling(), solver_options=quiet) === nothing
        caller = 1e-6
        @test pfsq_constr_viol_tol(
            solver_options=(quiet..., "constr_viol_tol" => caller)) == caller
    end

    @testset "load beyond voltage collapse is not reported solved" begin
        res = solve_pf(pfsq_net(PFSQ_PMAX + PFSQ_EXCESS); solver_options=quiet)
        @test res["termination_status"] in PFSQ_REJECTED
        # Whatever the status, a solved result must deliver the nameplate.
        res["termination_status"] in SOLVED_STATUSES &&
            @test abs(pfsq_delivered(res) - (PFSQ_PMAX + PFSQ_EXCESS)) <= PFSQ_RESIDUAL_W
    end

    @testset "solver_options restore Ipopt's default and its square-problem exit" begin
        # With Ipopt's own default the same case is reported solved, and the
        # load receives the collapse limit instead of its nameplate: the
        # residual the per-unit default removes.
        res = solve_pf(pfsq_net(PFSQ_PMAX + PFSQ_EXCESS);
                       solver_options=(quiet..., "constr_viol_tol" => PFSQ_IPOPT_DEFAULT_TOL))
        @test res["termination_status"] in SOLVED_STATUSES
        shortfall = (PFSQ_PMAX + PFSQ_EXCESS) - pfsq_delivered(res)
        @test shortfall > PFSQ_RESIDUAL_W
        @test pfsq_delivered(res) <= PFSQ_PMAX + PFSQ_RESIDUAL_W
    end

    @testset "the residual a solved status admits grows with the power base" begin
        # Known limitation, documented rather than fixed (issue #561): the
        # default is 1e-8 in model coordinates, so its physical size is
        # proportional to s_base. At 1 GVA a load 5 W beyond collapse can be
        # reported solved with the excess missing.
        P = PFSQ_PMAX + PFSQ_LARGE_BASE_EXCESS
        res = solve_pf(pfsq_net(P); s_base=PFSQ_LARGE_BASE, solver_options=quiet)
        status = res["termination_status"]
        # The run must end in a definite outcome: solved (the documented
        # limitation) or rejected. An iteration limit or a solver error fails
        # here, as a status, not as a residual.
        @test status in SOLVED_STATUSES || status in PFSQ_REJECTED
        if status in SOLVED_STATUSES
            shortfall = P - pfsq_delivered(res)
            # Whatever a solved status accepts stays within tolerance × base.
            @test shortfall <= PFSQ_ROWS * PFSQ_DEFAULT_TOL * PFSQ_LARGE_BASE
            # The base-independent behavior #561 asks for; marked broken until
            # a physical-residual check exists. Fails loudly once it holds.
            @test_broken shortfall <= PFSQ_RESIDUAL_W
        end
    end

    @testset "a solvable case near collapse still solves to the nameplate" begin
        P = PFSQ_PMAX - PFSQ_MARGIN
        res = solve_pf(pfsq_net(P); solver_options=quiet)
        @test res["termination_status"] in SOLVED_STATUSES
        @test abs(pfsq_delivered(res) - P) <= PFSQ_RESIDUAL_W
        # The high-voltage root: the line current is below V_s / 2R.
        @test abs((pfsq_v(res, "src") - pfsq_v(res, "b")) / PFSQ_R) < PFSQ_VS / (2 * PFSQ_R)
        # SI mode, where Ipopt's default is in watts, reaches the same point.
        si = solve_pf(pfsq_net(P); per_unit=false, solver_options=quiet)
        @test si["termination_status"] in SOLVED_STATUSES
        @test abs(pfsq_delivered(si) - P) <= PFSQ_RESIDUAL_W
    end
    end
end
