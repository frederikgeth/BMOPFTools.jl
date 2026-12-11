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
# The optional study floor (v_floor_pu, #562) is off by default. Set, it
# bounds bus b's phase-to-neutral magnitude (one phase terminal, earthed
# neutral) at v_floor_pu × 1,000 V. Past the nose V* = √(PR) ≥ √(P*R) = V_s/2,
# so a 0.5 floor (500 V) is inactive at V* and a binding floor is tested at
# 0.6 pu, where s = s(600 V). The floor is a study assumption that changes the
# feasible set; the counterexamples at the end show valid operating points it
# excludes.
#
# Every assertion reads SI outputs, so voltages and currents are in volts and
# amperes. Solves run in SI, and in per unit where stated. All use
# SOLVER_TIGHT, so the solver tolerance is not a confound (see #561).

const TB_VS = 1000.0     # V
const TB_R = 0.5         # Ω
const TB_NOSE = TB_VS^2 / (4 * TB_R)   # W, 500 kW
# Relative agreement with a closed form, set by the tight solver tolerance.
const TB_RTOL = 1e-8
# A study floor of 0.5 pu. The per-unit voltage base of bus b is the source's
# phase-to-neutral magnitude, so the floor in volts is TB_FLOOR_PU × TB_VS.
const TB_FLOOR_PU = 0.5

tb_codes(net, res) = Set(f.code for f in profile_solution(net, res).findings)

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

tb_solved(res) = res["termination_status"] in SOLVED_STATUSES
tb_vpn(res, bus, t, n) = abs(complex(res["bus"][bus][t]["vr"] - res["bus"][bus][n]["vr"],
                                     res["bus"][bus][t]["vi"] - res["bus"][bus][n]["vi"]))

# A resistive divider: 1,000 V source, 0.5 Ω line, 3 S shunt to earth at b.
# Linear, so its unique solution is V = V_s / (1 + R G) = 400 V, 0.4 pu.
const TB_G = 3.0
const TB_DIVIDER_V = TB_VS / (1 + TB_R * TB_G)
function tb_divider()
    parse_bmopf("""
    {"bus":{"sb":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]},
            "b":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]}},
     "voltage_source":{"vs":{"bus":"sb","terminal_map":["1"],"v_magnitude":[$(TB_VS)],"v_angle":[0.0]}},
     "linecode":{"lc":{"R_series_1_1":$(TB_R)}},
     "line":{"l":{"bus_from":"sb","bus_to":"b","terminal_map_from":["1"],"terminal_map_to":["1"],
                  "linecode":"lc","length":1.0}},
     "shunt":{"sh":{"bus":"b","terminal_map":["1"],"G_1_1":$(TB_G),"B_1_1":0.0}}}
    """; from_string=true)
end

# Two energized islands: the two-bus feeder at 1,000 V (load 100 kW) and a
# copy at 100 V (load 1 kW). Each solves on its own: high roots 947.214 V and
# (100 + √(100² − 4·0.5·1000))/2 = 94.721 V.
const TB_ISLAND_V2 = 100.0
const TB_ISLAND_P2 = 1e3
function tb_islands()
    parse_bmopf("""
    {"bus":{"s1":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]},
            "b1":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]},
            "s2":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]},
            "b2":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]}},
     "voltage_source":{"v1":{"bus":"s1","terminal_map":["1"],"v_magnitude":[$(TB_VS)],"v_angle":[0.0]},
                       "v2":{"bus":"s2","terminal_map":["1"],"v_magnitude":[$(TB_ISLAND_V2)],"v_angle":[0.0]}},
     "linecode":{"lc":{"R_series_1_1":$(TB_R)}},
     "line":{"l1":{"bus_from":"s1","bus_to":"b1","terminal_map_from":["1"],"terminal_map_to":["1"],"linecode":"lc","length":1.0},
             "l2":{"bus_from":"s2","bus_to":"b2","terminal_map_from":["1"],"terminal_map_to":["1"],"linecode":"lc","length":1.0}},
     "load":{"d1":{"bus":"b1","terminal_map":["1","n"],"configuration":"SINGLE_PHASE","p_nom":[100000.0],"q_nom":[0.0]},
             "d2":{"bus":"b2","terminal_map":["1","n"],"configuration":"SINGLE_PHASE","p_nom":[$(TB_ISLAND_P2)],"q_nom":[0.0]}}}
    """; from_string=true)
end

# The repository's 120/240 V high-leg open-delta fixture with a 1 kW
# single-phase lateral (phase a and neutral, 0.05 Ω per conductor) off the
# service bus.
function tb_high_leg_lateral()
    net = parse_bmopf(joinpath(@__DIR__, "data", "profiler_systems", "na_high_leg_open_delta.json"))
    net["bus"]["lat"] = Dict{String,Any}("terminal_names" => ["a", "n"])
    net["linecode"]["lat_drop"] = Dict{String,Any}("R_series_1_1" => 0.05, "R_series_2_2" => 0.05)
    net["line"]["lateral"] = Dict{String,Any}("bus_from" => "svc", "bus_to" => "lat",
        "terminal_map_from" => ["a", "n"], "terminal_map_to" => ["a", "n"],
        "linecode" => "lat_drop", "length" => 1.0)
    net["load"]["lat_ld"] = Dict{String,Any}("bus" => "lat", "terminal_map" => ["a", "n"],
        "configuration" => "SINGLE_PHASE", "p_nom" => [1000.0], "q_nom" => [0.0])
    return net
end

tb_floor_V(res, bus) = only(e["floor_V"] for e in res["voltage_floor"]["floors"]
                            if e["bus"] == bus && e["kind"] != "phase_to_phase")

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
            # No study floor unless asked for.
            @test !haskey(res, "voltage_floor")
        end

        @testset "the default start is the flat nominal (high-voltage) start" begin
            # With no current flowing, the load bus sits at the source voltage:
            # the zero-current transport the start is defined by.
            for per_unit in (false, true)
                for solve in (solve_pf, solve_feasibility_opf)
                    res = solve(tb_net(P); optimizer=Ipopt.Optimizer, per_unit, solver_options=SOLVER_TIGHT)
                    @test isapprox(res["initialisation"]["b"]["1"]["vm_init"], TB_VS; rtol=RTOL_IDENTITY)
                end
            end
        end

        @testset "the second root exists and is reached from a start near it" begin
            res = solve_pf(tb_net(P); optimizer=Ipopt.Optimizer, per_unit=false,
                           solver_options=SOLVER_TIGHT, model_hook! = tb_start_at(60.0, P))
            @test res["termination_status"] in SOLVED_STATUSES
            @test isapprox(real(tb_voltage(res)), lower; rtol=TB_RTOL)
        end

        @testset "a study floor excludes the low root but does not reliably find the high one" begin
            # From the same 60 V start with a 500 V floor: in SI the solve
            # reaches the high root. In per unit the same physical start was
            # observed to stop at the low root and report LOCALLY_INFEASIBLE,
            # although the high root satisfies the floor; that is recorded, not
            # asserted. What holds in both: a floored solve never returns the
            # 52.8 V root as a solution.
            for per_unit in (false, true)
                res = solve_pf(tb_net(P); optimizer=Ipopt.Optimizer, per_unit,
                               solver_options=SOLVER_TIGHT, model_hook! = tb_start_at(60.0, P),
                               v_floor_pu=TB_FLOOR_PU)
                @test !tb_solved(res) || isapprox(real(tb_voltage(res)), upper; rtol=TB_RTOL)
                per_unit || @test tb_solved(res)
                rec = res["voltage_floor"]
                @test rec["v_floor_pu"] == TB_FLOOR_PU
                # Bus b has one phase terminal and an earthed neutral, so the
                # floor is on its phase-to-neutral magnitude; the source bus is
                # fixed, so nothing else is floored. Same volts in SI and per unit.
                e = only(rec["floors"])
                @test (e["bus"], e["kind"], e["terminals"]) == ("b", "phase_to_neutral", ["1", "n"])
                @test isapprox(e["floor_V"], TB_FLOOR_PU * TB_VS; rtol=RTOL_IDENTITY)
                @test occursin("changes the feasible set", rec["definition"])
            end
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

        @testset "above the nose, 0.5 pu study floor: the default start reaches the closed form" begin
            # Without any lower bound this solve ran to the iteration limit
            # (#562). With a 500 V study floor, V* = 509.9 V lies above it: the
            # floor is inactive at the optimum, the answer is the unbounded
            # closed form, and no floor Finding is raised.
            Pi = 1.04 * TB_NOSE
            V_star = sqrt(Pi * TB_R)
            s_min = 2 * sqrt(Pi / TB_R) - TB_VS / TB_R
            @test V_star > TB_FLOOR_PU * TB_VS
            for per_unit in (false, true)
                feas = solve_feasibility_opf(tb_net(Pi); optimizer=Ipopt.Optimizer, per_unit,
                                             solver_options=SOLVER_TIGHT, v_floor_pu=TB_FLOOR_PU)
                @test feas["termination_status"] in SOLVED_STATUSES
                @test isapprox(feas["total_slack_magnitude_A"], s_min; rtol=TB_RTOL)
                @test isapprox(abs(tb_voltage(feas)), V_star; rtol=TB_RTOL)
                rec = feas["voltage_floor"]
                @test isapprox(only(rec["floors"])["floor_V"], TB_FLOOR_PU * TB_VS; rtol=RTOL_IDENTITY)
                @test isempty(rec["at_floor"])
                codes = tb_codes(tb_net(Pi), feas)
                @test !("W.SOL.VOLTAGE_FLOOR_ACTIVE" in codes)
                @test !("E.SOL.VOLTAGE_FLOOR_VIOLATION" in codes)
                # diagnose_infeasibility separately assumes 0.85–1.1 pu on a bus
                # with no declared bounds; the study floor adds no entry here.
                d = diagnose_infeasibility(feas, tb_net(Pi))
                @test !any(startswith("at_voltage_floor"), d["top_buses"][1]["voltage_violations"])
            end
        end

        @testset "above the nose: a binding study floor moves the optimum to it" begin
            # A 0.6 pu floor (600 V) excludes V* = 509.9 V. |s(V)| grows with V
            # above V*, so the optimum sits on the floor with
            # s = P/600 − (V_s − 600)/R = 66.67 A, and the Finding fires.
            Pi = 1.04 * TB_NOSE
            floor_pu = 0.6
            V_fl = floor_pu * TB_VS
            s_floor = Pi / V_fl - (TB_VS - V_fl) / TB_R
            net = tb_net(Pi)
            for per_unit in (false, true)
                feas = solve_feasibility_opf(net; optimizer=Ipopt.Optimizer, per_unit,
                                             solver_options=SOLVER_TIGHT,
                                             v_floor_pu=floor_pu)
                @test feas["termination_status"] in SOLVED_STATUSES
                @test isapprox(feas["total_slack_magnitude_A"], s_floor; rtol=TB_RTOL)
                @test isapprox(abs(tb_voltage(feas)), V_fl; rtol=TB_RTOL)
                rec = feas["voltage_floor"]
                @test rec["v_floor_pu"] == floor_pu
                @test [(h["bus"], h["terminals"]) for h in rec["at_floor"]] == [("b", ["1", "n"])]
                report = profile_solution(net, feas)
                hits = [f for f in report.findings if f.code == "W.SOL.VOLTAGE_FLOOR_ACTIVE"]
                @test length(hits) == 1
                f = only(hits)
                @test f.component_id == "b"
                @test f.detail["measures"] == "infeasibility_within_floored_window"
                @test f.detail["not_measured"] == "distance_to_nearest_power_flow"
                @test isapprox(f.detail["three_phase_wye_effective_floor_pu_of_line_to_line"],
                               floor_pu / sqrt(3); rtol=RTOL_IDENTITY)
                @test f.detail["definition"] == rec["definition"]
                @test isapprox(only(f.detail["at_floor"])["floor_V"], V_fl; rtol=RTOL_IDENTITY)
                @test !("E.SOL.VOLTAGE_FLOOR_VIOLATION" in Set(f.code for f in report.findings))
                d = diagnose_infeasibility(feas, net)
                @test d["top_buses"][1]["failure_mode"] == "voltage_bound"
                @test any(startswith("at_voltage_floor:1"), d["top_buses"][1]["voltage_violations"])
                # Serialization: the record and the Finding survive a JSON round trip.
                back = read_result(sprint(io -> write_result(feas, io)); from_string=true)
                @test back["voltage_floor"]["v_floor_pu"] == floor_pu
                @test "W.SOL.VOLTAGE_FLOOR_ACTIVE" in tb_codes(net, back)
            end
        end

        @testset "a declared v_min is never overridden by the study floor" begin
            # v_min = 100 V on bus b, no upper bound. A 0.6 pu floor (600 V)
            # would exclude V*; the declared bound wins and the optimum is V*.
            Pi = 1.04 * TB_NOSE
            V_star = sqrt(Pi * TB_R)
            s_min = 2 * sqrt(Pi / TB_R) - TB_VS / TB_R
            for per_unit in (false, true)
                feas = solve_feasibility_opf(tb_net(Pi; v_min=100.0); optimizer=Ipopt.Optimizer,
                                             per_unit, solver_options=SOLVER_TIGHT,
                                             v_floor_pu=0.6)
                @test feas["termination_status"] in SOLVED_STATUSES
                @test isapprox(feas["total_slack_magnitude_A"], s_min; rtol=TB_RTOL)
                @test isapprox(abs(tb_voltage(feas)), V_star; rtol=TB_RTOL)
                @test isempty(feas["voltage_floor"]["floors"])
            end
        end

        @testset "v_floor_pu outside (0, 1) is rejected" begin
            for bad in (0.0, 1.0, -0.5, 1.5, NaN, Inf)
                @test_throws ArgumentError solve_feasibility_opf(tb_net(P); optimizer=Ipopt.Optimizer,
                                                                 v_floor_pu=bad)
                @test_throws ArgumentError solve_pf(tb_net(P); optimizer=Ipopt.Optimizer,
                                                    v_floor_pu=bad)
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

        # ── Counterexamples: a study floor excludes valid operating points ──
        # The per-unit voltage base is a coordinate scale, not an operating
        # limit. Without the floor each case solves as its closed form says;
        # with a 0.5 pu floor the valid point is excluded.

        @testset "counterexample: a resistive divider at 0.4 pu" begin
            net = tb_divider()
            # Floored: the feasibility OPF's least slack over V ≥ 500 V is at
            # the floor, s(V) = G V − (V_s − V)/R, s(500) = 500 A.
            V_fl = TB_FLOOR_PU * TB_VS
            s_fl = TB_G * V_fl - (TB_VS - V_fl) / TB_R
            for per_unit in (false, true)
                pf = solve_pf(net; optimizer=Ipopt.Optimizer, per_unit, solver_options=SOLVER_TIGHT)
                @test tb_solved(pf)
                @test isapprox(tb_vpn(pf, "b", "1", "n"), TB_DIVIDER_V; rtol=TB_RTOL)
                feas = solve_feasibility_opf(net; optimizer=Ipopt.Optimizer, per_unit, solver_options=SOLVER_TIGHT)
                @test tb_solved(feas)
                @test isapprox(tb_vpn(feas, "b", "1", "n"), TB_DIVIDER_V; rtol=TB_RTOL)
                # Zero slack, in amperes, against a 400 V × 3 S = 1,200 A shunt current.
                @test feas["total_slack_magnitude_A"] <= TB_RTOL * TB_DIVIDER_V * TB_G
                # The linear system has one solution, below the floor: a floored
                # power flow has none, so the solver must not claim one.
                pf_fl = solve_pf(net; optimizer=Ipopt.Optimizer, per_unit, solver_options=SOLVER_TIGHT,
                                 v_floor_pu=TB_FLOOR_PU)
                @test !tb_solved(pf_fl)
                feas_fl = solve_feasibility_opf(net; optimizer=Ipopt.Optimizer, per_unit,
                                                solver_options=SOLVER_TIGHT, v_floor_pu=TB_FLOOR_PU)
                @test tb_solved(feas_fl)
                @test isapprox(feas_fl["total_slack_magnitude_A"], s_fl; rtol=TB_RTOL)
                @test isapprox(tb_vpn(feas_fl, "b", "1", "n"), V_fl; rtol=TB_RTOL)
                @test "W.SOL.VOLTAGE_FLOOR_ACTIVE" in tb_codes(net, feas_fl)
            end
        end

        @testset "counterexample: an island energized at another voltage" begin
            # The voltage bases propagate from one source, so the second
            # island inherits the first island's base: both get the same
            # floor, 0.5 × 1,000 V or 0.5 × 100 V depending on which source
            # the bases start from. Whenever the 100 V island is floored at
            # 500 V its valid power flow (94.7 V) is excluded.
            net = tb_islands()
            hi2 = (TB_ISLAND_V2 + sqrt(TB_ISLAND_V2^2 - 4 * TB_R * TB_ISLAND_P2)) / 2
            for per_unit in (false, true)
                pf = solve_pf(net; optimizer=Ipopt.Optimizer, per_unit, solver_options=SOLVER_TIGHT)
                @test tb_solved(pf)
                @test isapprox(tb_vpn(pf, "b1", "1", "n"), upper; rtol=TB_RTOL)
                @test isapprox(tb_vpn(pf, "b2", "1", "n"), hi2; rtol=TB_RTOL)
                pf_fl = solve_pf(net; optimizer=Ipopt.Optimizer, per_unit, solver_options=SOLVER_TIGHT,
                                 v_floor_pu=TB_FLOOR_PU)
                f1 = tb_floor_V(pf_fl, "b1"); f2 = tb_floor_V(pf_fl, "b2")
                @test f1 == f2
                @test any(v -> isapprox(f1, TB_FLOOR_PU * v; rtol=RTOL_IDENTITY), (TB_VS, TB_ISLAND_V2))
                if f2 > hi2
                    @test !tb_solved(pf_fl)
                else
                    @test tb_solved(pf_fl)
                    @test isapprox(tb_vpn(pf_fl, "b2", "1", "n"), hi2; rtol=TB_RTOL)
                end
            end
        end

        @testset "counterexample: a lateral off a 120 V high-leg service" begin
            # The service bus's base is a winding rating propagated from the
            # primary: 240 V (the power unit) or 120 V (the lighting leg),
            # whichever the traversal reaches first. With 240 V the lateral is
            # floored at 120 V, the leg's nominal: its loaded phase-to-neutral
            # voltage lies below that, so the floored power flow fails.
            net = tb_high_leg_lateral()
            for per_unit in (false, true)
                pf = redirect_stdout(devnull) do
                    solve_pf(net; optimizer=Ipopt.Optimizer, per_unit, solver_options=SOLVER_TIGHT)
                end
                @test tb_solved(pf)
                v_lat = tb_vpn(pf, "lat", "a", "n")
                @test v_lat < 120.0   # below the 120 V leg nominal: loaded, passive lateral
                pf_fl = redirect_stdout(devnull) do
                    solve_pf(net; optimizer=Ipopt.Optimizer, per_unit, solver_options=SOLVER_TIGHT,
                             v_floor_pu=TB_FLOOR_PU)
                end
                f = tb_floor_V(pf_fl, "lat")
                @test any(v -> isapprox(f, TB_FLOOR_PU * v; rtol=RTOL_IDENTITY), (240.0, 120.0))
                f > v_lat && @test !tb_solved(pf_fl)
                # The multi-phase service bus is floored phase to phase only.
                @test all(e -> e["kind"] == "phase_to_phase",
                          [e for e in pf_fl["voltage_floor"]["floors"] if e["bus"] == "svc"])
            end
        end

        @testset "verifier: undershoot of a recorded floor fails, proximity warns" begin
            net = tb_divider()
            # A valid 400 V divider result carrying the record of a 500 V floor
            # it does not satisfy (the floor of a floored solve of the same case).
            pf = solve_pf(net; optimizer=Ipopt.Optimizer, per_unit=false, solver_options=SOLVER_TIGHT)
            rec = solve_feasibility_opf(net; optimizer=Ipopt.Optimizer, per_unit=false,
                                        solver_options=SOLVER_TIGHT, v_floor_pu=TB_FLOOR_PU)["voltage_floor"]
            bad = deepcopy(pf); bad["voltage_floor"] = rec
            report = profile_solution(net, bad)
            codes = Set(f.code for f in report.findings)
            @test "E.SOL.VOLTAGE_FLOOR_VIOLATION" in codes
            @test !("W.SOL.VOLTAGE_FLOOR_ACTIVE" in codes)
            @test report.results[:solution]["verification_status"] == "failed"
            @test report.results[:solution]["feasible"] == false
            viol = only(f for f in report.findings if f.code == "E.SOL.VOLTAGE_FLOOR_VIOLATION")
            @test isapprox(only(viol.detail["violations"])["shortfall_V"],
                           TB_FLOOR_PU * TB_VS - TB_DIVIDER_V; rtol=TB_RTOL)
            # The same result without the record passes the assessed checks.
            @test profile_solution(net, pf).results[:solution]["verification_status"] == "checks_passed"
            # Boundary: just inside the violation tolerance below the floor is
            # "on the floor" (active), not a violation.
            V_fl = TB_FLOOR_PU * TB_VS
            edge = deepcopy(bad)
            scale = V_fl * (1 - BMOPFTools._V_FLOOR_VIOLATION_RTOL / 2) / TB_DIVIDER_V
            for f in ("vr", "vi", "vm")
                edge["bus"]["b"]["1"][f] *= scale
            end
            codes = Set(f.code for f in profile_solution(net, edge).findings)
            @test "W.SOL.VOLTAGE_FLOOR_ACTIVE" in codes
            @test !("E.SOL.VOLTAGE_FLOOR_VIOLATION" in codes)
        end
    end
end
