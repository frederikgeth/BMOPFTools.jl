# A two-bus case that separates a verified power flow, a second power-flow
# root, a proven infeasibility and a solver failure (issue #552).
#
# A 1,000 V source feeds a constant-power load P (no reactive power) through a
# 0.5 Ω resistive line, single phase, with the return earthed at both ends. The
# load voltage is real, and Kirchhoff's current law at the load,
#
#     (V_s − V) / R = P / V,   i.e.   V² − V_s V + R P = 0,
#
# has the roots V = (V_s ± √(V_s² − 4RP)) / 2. They are real for P below the
# nose P* = V_s² / (4R) = 500 kW, coalesce at it, and do not exist above it.
# At 100 kW they are 947.214 V and 52.786 V.
#
# Above the nose the feasibility OPF, which adds a slack current s at the load
# terminal and minimizes its square, has a closed-form optimum too: with
# s(V) = P/V − (V_s − V)/R, the smallest |s| is at V* = √(PR), where
# s_min = 2√(P/R) − V_s/R. A complex voltage does not lower it: the magnitude
# |e^{iθ}(P/r + r/R) − V_s/R| is smallest at θ = 0.
#
# Whether the feasibility OPF reaches that optimum depends on its start and on
# the voltage window (issue #562). Observed with this fixture, in SI and per
# unit (with the start values scaled to the working coordinates, see
# tb_start_at), with tight and default solver settings: without bounds it converged
# only when started at the optimum itself, currents included; started at V*
# with the default currents, or at 0.9, 1.1 or 1.5 V*, or from the default
# start, it ran to the iteration limit. With a 100–1,100 V window it reached
# the optimum from every one of those starts. A window is part of the
# feasible set, not only a numerical aid: one that excludes V* moves the
# optimum to its bound, where s = s(V_bound) is again in closed form. The test
# asserts the converged cases only; a failure to converge is not evidence.
#
# Every assertion reads SI outputs, so voltages and currents are in volts and
# amperes. The power-flow solves run in SI; the feasibility cases run in both
# working coordinate systems, SI and per unit. All use SOLVER_TIGHT, so the
# solver tolerance is not a confound (see #561).

const TB_VS = 1000.0     # V
const TB_R = 0.5         # Ω
const TB_NOSE = TB_VS^2 / (4 * TB_R)   # W, 500 kW
# Relative agreement with a closed form, set by the tight solver tolerance.
const TB_RTOL = 1e-8

tb_roots(P) = ((TB_VS + sqrt(TB_VS^2 - 4 * TB_R * P)) / 2, (TB_VS - sqrt(TB_VS^2 - 4 * TB_R * P)) / 2)

function tb_net(P; v_min=nothing, v_max=nothing)
    floor = (v_min === nothing ? "" : ",\"v_min\":[$(v_min)]") *
            (v_max === nothing ? "" : ",\"v_max\":[$(v_max)]")
    parse_bmopf("""
    {"bus":{"sb":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]},
            "b":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]$(floor)}},
     "voltage_source":{"vs":{"bus":"sb","terminal_map":["1"],"v_magnitude":[$(TB_VS)],"v_angle":[0.0]}},
     "linecode":{"lc":{"R_series_1_1":$(TB_R)}},
     "line":{"l":{"bus_from":"sb","bus_to":"b","terminal_map_from":["1"],"terminal_map_to":["1"],
                  "linecode":"lc","length":1.0}},
     "load":{"ld":{"bus":"b","terminal_map":["1","n"],"configuration":"SINGLE_PHASE",
                   "p_nom":[$(P)],"q_nom":[0.0]}}}
    """; from_string=true)
end

tb_voltage(res) = complex(res["bus"]["b"]["1"]["vr"], res["bus"]["b"]["1"]["vi"])

# Start the load-bus voltage, and the currents it implies, at V0 (volts). The
# model's variables are in its working coordinates, per unit in a per-unit
# solve, so the start values are divided by the bus's coordinate bases.
function tb_start_at(V0, P)
    return function (ctx)
        base = BMOPFTools.opf_ac_coordinate_bases(ctx, "b")
        JuMP.set_start_value(ctx.vars[:vr][("b", "1")], V0 / base.voltage)
        JuMP.set_start_value(ctx.vars[:vi][("b", "1")], 0.0)
        for key in keys(ctx.vars[:crd])
            JuMP.set_start_value(ctx.vars[:crd][key], P / V0 / base.current)
            JuMP.set_start_value(ctx.vars[:cid][key], 0.0)
        end
    end
end

@testset "Two-bus feasibility: roots, a floor, and proven infeasibility" begin
    if !_HAS_JUMP_IPOPT
        @test_skip "JuMP/Ipopt not in load path"
    else
        P = 100e3
        upper, lower = tb_roots(P)

        @testset "candidate verified: the high-voltage root" begin
            res = solve_pf(tb_net(P); optimizer=Ipopt.Optimizer, per_unit=false, solver_options=SOLVER_TIGHT)
            @test res["termination_status"] in SOLVED_STATUSES
            V = tb_voltage(res)
            @test isapprox(real(V), upper; rtol=TB_RTOL)
            @test abs(imag(V)) <= TB_RTOL * upper
            # The residual of Kirchhoff's current law, recomputed from the
            # voltage alone, independently of the solver's own rows.
            @test abs((TB_VS - real(V)) * real(V) / TB_R - P) <= TB_RTOL * P
        end

        @testset "the second root exists and is reached from a start near it" begin
            res = solve_pf(tb_net(P); optimizer=Ipopt.Optimizer, per_unit=false,
                           solver_options=SOLVER_TIGHT, model_hook! = tb_start_at(60.0, P))
            @test res["termination_status"] in SOLVED_STATUSES
            @test isapprox(real(tb_voltage(res)), lower; rtol=TB_RTOL)
        end

        @testset "a voltage floor excludes the low root" begin
            # From the same low start, a 900 V floor leaves only the high root.
            res = solve_opf(tb_net(P; v_min=900.0); optimizer=Ipopt.Optimizer, per_unit=false,
                            solver_options=SOLVER_TIGHT, model_hook! = tb_start_at(60.0, P))
            @test res["termination_status"] in SOLVED_STATUSES
            @test isapprox(real(tb_voltage(res)), upper; rtol=TB_RTOL)
        end

        @testset "just below the nose both roots are still found" begin
            Pn = 0.99 * TB_NOSE
            hi, lo = tb_roots(Pn)
            res = solve_pf(tb_net(Pn); optimizer=Ipopt.Optimizer, per_unit=false, solver_options=SOLVER_TIGHT)
            @test res["termination_status"] in SOLVED_STATUSES
            @test isapprox(real(tb_voltage(res)), hi; rtol=TB_RTOL)
            res = solve_pf(tb_net(Pn); optimizer=Ipopt.Optimizer, per_unit=false,
                           solver_options=SOLVER_TIGHT, model_hook! = tb_start_at(lo, Pn))
            @test res["termination_status"] in SOLVED_STATUSES
            @test isapprox(real(tb_voltage(res)), lo; rtol=TB_RTOL)
        end

        @testset "above the nose: infeasibility is proved, not inferred from the solver" begin
            Pi = 1.04 * TB_NOSE
            # The proof: the discriminant is negative, so no real root exists.
            @test TB_VS^2 - 4 * TB_R * Pi < 0
            # The solver must not claim a power flow. Its failure is consistent
            # with the proof but is not the proof.
            res = solve_pf(tb_net(Pi); optimizer=Ipopt.Optimizer, per_unit=false, solver_options=SOLVER_TIGHT)
            @test !(res["termination_status"] in SOLVED_STATUSES)
            # The feasibility OPF reaches the closed-form least slack current,
            # in SI and in per unit, given a loose voltage window (#562).
            V_star = sqrt(Pi * TB_R)
            s_min = 2 * sqrt(Pi / TB_R) - TB_VS / TB_R
            windowed = tb_net(Pi; v_min=100.0, v_max=1100.0)
            for per_unit in (false, true)
                feas = solve_feasibility_opf(windowed; optimizer=Ipopt.Optimizer, per_unit,
                                             solver_options=SOLVER_TIGHT)
                @test feas["termination_status"] in SOLVED_STATUSES
                @test isapprox(feas["total_slack_magnitude_A"], s_min; rtol=TB_RTOL)
                @test isapprox(abs(tb_voltage(feas)), V_star; rtol=TB_RTOL)
                d = diagnose_infeasibility(feas, windowed)
                @test d["is_feasible"] == false
                @test d["top_buses"][1]["bus"] == "b"
            end
        end

        @testset "above the nose, unbounded: the closed-form optimum is a solution" begin
            # Started at the optimum, currents included, the unbounded
            # feasibility OPF stays there: the closed form is a stationary
            # point of the implemented model. From other starts it does not
            # converge (#562); that is recorded above, not asserted.
            Pi = 1.04 * TB_NOSE
            V_star = sqrt(Pi * TB_R)
            s_min = 2 * sqrt(Pi / TB_R) - TB_VS / TB_R
            for per_unit in (false, true)
                # The start the model actually received, read back in volts:
                # a start written in the wrong coordinates would show here
                # even when the solver converges from it anyway.
                start_V = Ref(NaN)
                start_and_record = ctx -> begin
                    tb_start_at(V_star, Pi)(ctx)
                    base = BMOPFTools.opf_ac_coordinate_bases(ctx, "b")
                    start_V[] = JuMP.start_value(ctx.vars[:vr][("b", "1")]) * base.voltage
                end
                feas = solve_feasibility_opf(tb_net(Pi); optimizer=Ipopt.Optimizer, per_unit,
                                             solver_options=SOLVER_TIGHT,
                                             model_hook! = start_and_record)
                @test isapprox(start_V[], V_star; rtol=TB_RTOL)
                @test feas["termination_status"] in SOLVED_STATUSES
                @test isapprox(feas["total_slack_magnitude_A"], s_min; rtol=TB_RTOL)
                @test isapprox(abs(tb_voltage(feas)), V_star; rtol=TB_RTOL)
            end
        end

        @testset "above the nose: a window that excludes V* moves the optimum to its bound" begin
            # A 600–1,000 V window excludes V* = 509.9 V. |s(V)| grows with V
            # above V*, so the optimum is the lower bound, with
            # s = P/600 − (V_s − 600)/R = 66.67 A instead of 39.61 A.
            Pi = 1.04 * TB_NOSE
            V_lo = 600.0
            s_bound = Pi / V_lo - (TB_VS - V_lo) / TB_R
            for per_unit in (false, true)
                feas = solve_feasibility_opf(tb_net(Pi; v_min=V_lo, v_max=1000.0); optimizer=Ipopt.Optimizer,
                                             per_unit, solver_options=SOLVER_TIGHT)
                @test feas["termination_status"] in SOLVED_STATUSES
                @test isapprox(feas["total_slack_magnitude_A"], s_bound; rtol=TB_RTOL)
                @test isapprox(abs(tb_voltage(feas)), V_lo; rtol=TB_RTOL)
            end
        end

        # At the nose itself the two roots coincide and the Jacobian is
        # singular; a solver may or may not converge there. No assertion is
        # made about it: a fragile solve is not evidence either way.
    end
end
