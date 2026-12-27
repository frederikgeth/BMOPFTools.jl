# Solved witnesses for UpstreamSupplyEdit. The authored 10 kV / 400 V
# teaching fixture (eu_tn_four_wire.json), stripped to an LV-only case and
# rebuilt by the edit from its nameplate, must solve to the authored case's
# voltages; at no load the calibrated tap must return the old busbar setpoint
# (the closed-form ratio V_mv · v_sec / (v_upstream · tap)); a free tap must
# solve inside the unit's range. Uses _srcz_lv_only and _UPS_FIXTURE_PARAMS
# from the scenario test files.
using Test, BMOPFTools, JuMP, Ipopt

# Both cases are the same circuit solved to SOLVER_TIGHT (1e-11 scaled
# residuals); 1e-6 V on 230 V phasors is far above solver noise and far below
# any modeling difference (the transformer drop is volts).
const ATOL_UPS_SAME_CIRCUIT_V = 1e-6
# Ipopt may sit on a variable bound up to its bound relaxation (1e-8 relative
# by default); 1e-8 absolute on a tap near 1 allows for that.
const ATOL_UPS_TAP_BOUND = 1e-8
# The leakage drop of the authored unit at this load is volts; 0.1 V shows the
# rebuilt busbar is a result, not the pinned setpoint.
const ATOL_UPS_DROP_V = 0.1

_ups_v(res, bus, t) = complex(res["bus"][bus][t]["vr"], res["bus"][bus][t]["vi"])

@testset "UpstreamSupplyEdit solved witnesses" begin
    opt = optimizer_with_attributes(Ipopt.Optimizer, SOLVER_TIGHT...)
    @testset "rebuilt fixture equals the authored case" begin
        orig = parse_bmopf(joinpath(@__DIR__, "data", "profiler_systems", "eu_tn_four_wire.json"))
        net, _ = apply_scenario(_srcz_lv_only(), [UpstreamSupplyEdit(v_upstream=10_000.0,
            parameters=_UPS_FIXTURE_PARAMS, tap=:nominal, preserve_angles=false)])
        r0 = solve_pf(orig; optimizer=opt); r1 = solve_pf(net; optimizer=opt)
        @test r0["termination_status"] in SOLVED_STATUSES && r1["termination_status"] in SOLVED_STATUSES
        for b in ("lv0", "lv1", "lv2"), t in ("a", "b", "c", "n")
            @test abs(_ups_v(r1, b, t) - _ups_v(r0, b, t)) < ATOL_UPS_SAME_CIRCUIT_V
        end
        # The transformer drop is real: lv0 is not at the old 230.94 V setpoint.
        @test abs(abs(_ups_v(r1, "lv0", "a")) - 400 / sqrt(3)) > ATOL_UPS_DROP_V
    end
    @testset "no load: calibrated tap returns the old setpoint" for sequence in (1, -1)
        lv = _srcz_lv_only()
        delete!(lv, "load")
        lv["voltage_source"]["grid"]["v_angle"] = [0.0, -sequence * 2π / 3, sequence * 2π / 3, 0.0]
        p433 = merge(_UPS_FIXTURE_PARAMS, Dict("v_secondary" => 433.0))
        net, _ = apply_scenario(lv, [UpstreamSupplyEdit(v_upstream=11_000.0, v_setpoint_pu=1.03,
                                                        parameters=p433)])
        res = solve_pf(net; optimizer=opt)
        @test res["termination_status"] in SOLVED_STATUSES
        vs = lv["voltage_source"]["grid"]
        for (k, t) in enumerate(("a", "b", "c"))
            target = vs["v_magnitude"][k] * cis(vs["v_angle"][k])
            @test abs(_ups_v(res, "lv0", t) - _ups_v(res, "lv0", "n") - target) < ATOL_UPS_SAME_CIRCUIT_V
        end
    end
    @testset "no load: reported voltages of an unbalanced source" for sequence in (1, -1)
        lv = _srcz_lv_only()
        delete!(lv, "load")
        lv["voltage_source"]["grid"]["v_angle"] = [0.0, sequence * deg2rad(-118), sequence * deg2rad(121), 0.0]
        net, mf = apply_scenario(lv, [UpstreamSupplyEdit(v_upstream=10_000.0, parameters=_UPS_FIXTURE_PARAMS)])
        f = only(f for f in mf.edit_findings if f.code == "I.SCENARIO.SUPPLY_TAP_CALIBRATED")
        res = solve_pf(net; optimizer=opt)
        @test res["termination_status"] in SOLVED_STATUSES
        solved = [abs(_ups_v(res, "lv0", t) - _ups_v(res, "lv0", "n")) for t in ("a", "b", "c")]
        @test maximum(abs, solved - f.detail["v_no_load"]) < ATOL_UPS_SAME_CIRCUIT_V
        # The phases differ by volts, so one voltage would not describe the bus.
        @test maximum(solved) - minimum(solved) > ATOL_UPS_DROP_V
    end
    @testset "no load: reported voltages with unbalanced magnitudes, tap $tap" for tap in (:calibrate, :nominal), sequence in (1, -1)
        # Closed form: the source keeps its angles and gets equal magnitudes. The
        # delta blocks the zero sequence of those unit phasors and turns positive
        # and negative sequence by opposite angles.
        mags = 230.0 .* [1.0, 0.98, 1.01]
        θ = sequence .* deg2rad.([0, -119, 120.5])
        lv = _srcz_lv_only()
        delete!(lv, "load")
        merge!(lv["voltage_source"]["grid"], Dict("v_magnitude" => [mags; 0.0], "v_angle" => [θ; 0.0]))
        net, mf = apply_scenario(lv, [UpstreamSupplyEdit(; v_upstream=10_000.0, parameters=_UPS_FIXTURE_PARAMS, tap)])
        code = tap === :calibrate ? "I.SCENARIO.SUPPLY_TAP_CALIBRATED" : "I.SCENARIO.SUPPLY_SOURCE_UNBALANCED"
        f = only(f for f in mf.edit_findings if f.code == code)
        a = cis(2π / 3); u = cis.(θ)
        v1 = (u[1] + a * u[2] + a^2 * u[3]) / 3
        v2 = (u[1] + a^2 * u[2] + a * u[3]) / 3
        level = tap === :calibrate ? sum(mags) / 3 : 400 / sqrt(3)
        # A 30° lag in positive and a 30° lead in negative sequence, after the edit's
        # own shift of ±30° for the dominant one.
        s = sequence * π / 6
        expected = [level * (v1 * cis(s - π / 6) * [1, a^2, a][k] + v2 * cis(s + π / 6) * [1, a, a^2][k]) for k in 1:3]
        res = solve_pf(net; optimizer=opt)
        @test res["termination_status"] in SOLVED_STATUSES
        solved = [_ups_v(res, "lv0", t) - _ups_v(res, "lv0", "n") for t in ("a", "b", "c")]
        @test maximum(abs, solved - expected) < ATOL_UPS_SAME_CIRCUIT_V
        @test maximum(abs, abs.(solved) - f.detail["v_no_load"]) < ATOL_UPS_SAME_CIRCUIT_V
        # The stated limit on the phase error, 1.5 times the unbalance, holds here.
        if tap === :calibrate
            @test maximum(abs, solved - mags .* u) < 1.5 * f.detail["unbalance"] * level
        end
    end
    @testset "no load: equal source angles give 0 V behind the delta" begin
        # Why the edit refuses them: turn the moved source's phases to one angle.
        lv = _srcz_lv_only()
        delete!(lv, "load")
        net, _ = apply_scenario(lv, [UpstreamSupplyEdit(v_upstream=10_000.0, parameters=_UPS_FIXTURE_PARAMS)])
        net["voltage_source"]["grid"]["v_angle"] = fill(0.0, 3)
        res = solve_pf(net; optimizer=opt)
        @test res["termination_status"] in SOLVED_STATUSES
        @test all(t -> abs(_ups_v(res, "lv0", t) - _ups_v(res, "lv0", "n")) < ATOL_UPS_SAME_CIRCUIT_V, ("a", "b", "c"))
    end
    @testset "free tap solves inside the unit's range" begin
        net, _ = apply_scenario(_srcz_lv_only(), [UpstreamSupplyEdit(v_upstream=11_000.0,
            unit="AU-QLD-3P-Dyn11-433V-100kVA", tap=:free)])
        res = solve_opf(net; optimizer=opt)
        @test res["termination_status"] in SOLVED_STATUSES
        tap = only(values(res["transformer"]))["tap"]
        @test all(x -> 0.95 - ATOL_UPS_TAP_BOUND <= x <= 1.1 + ATOL_UPS_TAP_BOUND, tap isa AbstractVector ? tap : [tap])
    end
end
