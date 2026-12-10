# Reactive-priority evidence in `solution_check` (`out["reactive_priority"]`).
#
# The results are written by hand at chosen voltages and powers, so every
# expected value is a closed form of the AS/NZS 4777.2:2020 Australia A
# curves and Pythagoras; no solver is involved. The voltages and the expected
# active powers 84 %, 90 % and 43 % of the rating are the three points of the
# standard's combined Volt-var/Volt-watt test (Appendix G.2.2).

import JSON3

const RP_S = 6000.0                                       # VA

function rp_net(; vw=true, p=(0.0, RP_S))
    net = JSON3.read(read(joinpath(@__DIR__, "data", "pf_ibr_droop", "rating_base.json"),
                          String), Dict{String,Any})
    inv = net["ibr"]["pv"]
    delete!(inv, "i_max")
    inv["s_max"] = [RP_S]; inv["p_min"] = [p[1]]; inv["p_max"] = [p[2]]
    vw || delete!(net["control_profile"]["aus_a"], "volt_watt")
    net
end
# A hand-written result: the unit's terminal at U (V) against a grounded
# neutral, delivering P (W) and Q (var).
rp_result(U, P, Q; extra=Dict{String,Any}()) = merge(Dict{String,Any}(
    "termination_status" => "LOCALLY_SOLVED",
    "bus" => Dict{String,Any}("b" => Dict{String,Any}(
        "a" => Dict{String,Any}("vr" => U, "vi" => 0.0, "vm" => U, "va" => 0.0),
        "n" => Dict{String,Any}("vr" => 0.0, "vi" => 0.0, "vm" => 0.0, "va" => 0.0))),
    "ibr" => Dict{String,Any}("pv" => Dict{String,Any}("a" => Dict{String,Any}(
        "pg" => P, "qg" => Q)))), extra)
function rp_check(net, result)
    f = Finding[]
    out = solution_check(net, result, f)
    rows = out["reactive_priority"]
    (row = isempty(rows) ? nothing : only(rows), codes = [x.code for x in f])
end
vw_fraction(U) = U <= 253 ? 1.0 : U <= 260 ? 1 - 0.8 * (U - 253) / 7 : 0.2

@testset "Reactive-priority evidence after a solve" begin
    @testset "AS/NZS G.2.2 at 254.4 V: the volt-watt cap binds" begin
        # Q = -48 % (curve at 254.4 V); the circle leaves √(1 − 0.48²) = 87.7 %,
        # the cap 84 %: the cap binds and the rating takes nothing.
        U = 254.4; Q = -0.6RP_S * (U - 240) / 18
        @test Q ≈ -0.48RP_S rtol=RTOL_IDENTITY
        P = RP_S * vw_fraction(U)
        r = rp_check(rp_net(), rp_result(U, P, Q))
        @test r.row["binding"] == "volt_watt"
        @test r.row["p_autonomous_W"] ≈ 0.84RP_S rtol=RTOL_IDENTITY
        @test r.row["p_given_up_W"] == 0.0                  # the cap is below the room
        @test abs(r.row["dispatch_gap_W"]) <= RTOL_IDENTITY * RP_S
        @test !("I.SOL.VOLT_VAR_ACTIVE_CURTAILMENT" in r.codes)
        @test !("I.SOL.IBR_BELOW_AUTONOMOUS" in r.codes)
    end

    @testset "AS/NZS G.2.2 at 207 V: the rating binds" begin
        # Q = +44 %; no volt-watt cap below 253 V; the circle leaves 89.8 %.
        U = 207.0; Q = 0.44RP_S; P = sqrt(RP_S^2 - Q^2)
        r = rp_check(rp_net(), rp_result(U, P, Q))
        @test r.row["binding"] == "s_max"
        @test r.row["p_autonomous_W"] ≈ sqrt(1 - 0.44^2) * RP_S rtol=RTOL_IDENTITY
        @test r.row["p_given_up_W"] ≈ RP_S - sqrt(RP_S^2 - Q^2) rtol=RTOL_IDENTITY
        @test "I.SOL.VOLT_VAR_ACTIVE_CURTAILMENT" in r.codes
    end

    @testset "AS/NZS G.2.2 at 258 V: the cap, 43 %" begin
        U = 258.0; Q = -0.6RP_S
        r = rp_check(rp_net(), rp_result(U, RP_S * vw_fraction(U), Q))
        @test r.row["binding"] == "volt_watt"
        @test r.row["p_autonomous_W"] ≈ RP_S * (1 - 0.8 * 5 / 7) rtol=RTOL_IDENTITY
        @test round(r.row["p_autonomous_W"] / RP_S; digits=2) == 0.43
    end

    @testset "dispatch below the autonomous value" begin
        U = 254.4; Q = -0.48RP_S
        r = rp_check(rp_net(), rp_result(U, 0.7RP_S, Q))
        @test r.row["dispatch_gap_W"] ≈ 0.14RP_S rtol=RTOL_IDENTITY
        @test "I.SOL.IBR_BELOW_AUTONOMOUS" in r.codes
    end

    @testset "a power flow at the rating: priority not applied" begin
        # Fixed P at the rating with Q on the curve at 207 V: a device under
        # reactive priority would reduce P to √(s² − Q²).
        U = 207.0; Q = 0.44RP_S
        r = rp_check(rp_net(p=(RP_S, RP_S)), rp_result(U, RP_S, Q))
        @test r.row["dispatch_gap_W"] ≈ sqrt(RP_S^2 - Q^2) - RP_S rtol=RTOL_IDENTITY
        @test "W.SOL.VOLT_VAR_PRIORITY_NOT_APPLIED" in r.codes
    end

    @testset "the modeled cap separates smoothing from dispatch" begin
        # A modeled record with a quadratic-spline corner at 253 V (ε = 1 V,
        # band ±2.77 V): at 254.4 V the modeled cap is below the exact one.
        U = 254.4; Q = -0.48RP_S
        ε = 1.0; w = 4 * log(2) * ε
        spline(z) = z <= -w ? 0.0 : z >= w ? z : (z + w)^2 / (4w)
        a = 0.8 / 7 * RP_S                                  # W/V
        modeled = RP_S - a * spline(U - 253) + a * spline(U - 260)
        @test modeled < 0.84RP_S                            # the spline errs upward in the hinge
        record = Dict{String,Any}("pv" => Dict{String,Any}("1" => Dict{String,Any}(
            "units" => "SI", "mode" => "quadratic_spline", "epsilon_V" => ε,
            "baseline_W" => RP_S,
            "hinges" => [Dict{String,Any}("slope_W_per_V" => -a, "breakpoint_V" => 253.0),
                         Dict{String,Any}("slope_W_per_V" => a, "breakpoint_V" => 260.0)])))
        r = rp_check(rp_net(), rp_result(U, modeled, Q;
                                         extra=Dict{String,Any}("modeled_volt_watt" => record)))
        @test r.row["p_autonomous_modeled_W"] ≈ modeled rtol=RTOL_IDENTITY
        @test r.row["smoothing_gap_W"] ≈ 0.84RP_S - modeled rtol=RTOL_IDENTITY
        @test abs(r.row["dispatch_gap_W"]) <= RTOL_IDENTITY * RP_S
        @test !("I.SOL.IBR_BELOW_AUTONOMOUS" in r.codes)
    end

    @testset "no admissible active power, and no volt-var law" begin
        r = rp_check(rp_net(), rp_result(207.0, 0.0, 1.1RP_S))      # |Q| beyond the rating
        @test r.row["status"] == "no_feasible_active_power"
        @test r.row["binding"] == "s_max" && r.row["shortfall_unit"] == "var"
        @test r.row["shortfall"] ≈ 0.1RP_S rtol=RTOL_IDENTITY
        net = rp_net(); delete!(net["control_profile"]["aus_a"], "volt_var")
        @test rp_check(net, rp_result(230.0, 0.5RP_S, 0.0)).row === nothing
    end

    @testset "a relaxed law is not a dispatch decision" begin
        # Under the convex hull P may sit above the exact cap; the solution
        # reports the relaxation, so the record says so and raises nothing.
        U = 254.4; Q = -0.48RP_S
        relax = Dict{String,Any}("pv" => Dict{String,Any}("1" => Dict{String,Any}(
            "volt_watt" => Dict{String,Any}("units" => "SI", "p_W" => 0.9RP_S,
                                            "cap_W" => 0.84RP_S, "excess_W" => 0.06RP_S))))
        r = rp_check(rp_net(), rp_result(U, 0.9RP_S, Q;
                                         extra=Dict{String,Any}("droop_relaxation" => relax)))
        @test r.row["status"] == "relaxation"
        @test r.row["dispatch_gap_W"] ≈ (0.84 - 0.9) * RP_S rtol=RTOL_IDENTITY
        @test !("W.SOL.VOLT_VAR_PRIORITY_NOT_APPLIED" in r.codes)
        @test !("I.SOL.IBR_BELOW_AUTONOMOUS" in r.codes)
        # Without the relaxation record the same point is above what a device can do.
        @test "W.SOL.VOLT_VAR_PRIORITY_NOT_APPLIED" in rp_check(rp_net(), rp_result(U, 0.9RP_S, Q)).codes
    end

    @testset "the current limit reads the coil voltage" begin
        # Phase to ground monitored (|V_a| = 250 V), but the neutral sits at
        # 5 V, so the coil voltage is 245 V and a 20 A limit allows 4900 VA.
        # Q = curve at 250 V = -0.6·10/18 of 6 kVA = -2000 var.
        net = rp_net(vw=false)
        net["control_profile"]["aus_a"]["volt_var"]["voltage_reference"] = "PG_PER_PHASE"
        net["ibr"]["pv"]["i_max"] = [20.0]
        Q = -0.6RP_S * 10 / 18
        res = rp_result(250.0, 4000.0, Q)
        res["bus"]["b"]["n"]["vr"] = 5.0; res["bus"]["b"]["n"]["vm"] = 5.0
        r = rp_check(net, res)
        @test r.row["binding"] == "i_max"
        @test r.row["monitored_voltage_V"] == 250.0
        @test r.row["p_autonomous_W"] ≈ sqrt((245.0 * 20.0)^2 - Q^2) rtol=RTOL_IDENTITY
    end

    @testset "the record serializes" begin
        r = rp_check(rp_net(), rp_result(207.0, sqrt(RP_S^2 - (0.44RP_S)^2), 0.44RP_S))
        back = JSON3.read(JSON3.write(r.row), Dict{String,Any})
        @test back["binding"] == "s_max"
        @test back["p_given_up_W"] ≈ r.row["p_given_up_W"] rtol=RTOL_IDENTITY
    end
end

if isdefined(@__MODULE__, :JuMP)
    @testset "Reactive-priority evidence on a solved OPF" begin
        # Stiff 250 V source at the unit's bus, export maximized: Q follows the
        # curve, -1/3 of the rating, and the rating leaves √(1 − 1/9) of it.
        net = rp_net(); delete!(net["control_profile"]["aus_a"], "volt_watt")
        net["voltage_source"]["source"]["cost"] = [1.0]
        r = solve_opf(net; droop_encoding=:quadratic_spline,
                      solver_options=("tol" => 1e-10, "constr_viol_tol" => 1e-10,
                                      "bound_relax_factor" => 0.0, "print_level" => 0))
        @test r["termination_status"] in SOLVED_STATUSES
        f = Finding[]; row = only(solution_check(net, r, f)["reactive_priority"])
        @test row["binding"] == "s_max"
        # Ipopt at 1e-10 on per-unit rows: about 1e-6 VA on 6 kVA; 1e-3 W of margin.
        evidence_atol_W = 1e-3
        @test row["p_autonomous_W"] ≈ sqrt(1 - 1 / 9) * RP_S atol=evidence_atol_W
        @test abs(row["dispatch_gap_W"]) <= evidence_atol_W
        @test row["p_given_up_W"] ≈ RP_S * (1 - sqrt(1 - 1 / 9)) atol=evidence_atol_W
        @test any(x -> x.code == "I.SOL.VOLT_VAR_ACTIVE_CURTAILMENT", f)
    end
end
