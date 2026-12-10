# droop_encoding = :complementarity on POUNCE: the exact Volt-var, Volt-watt
# and DC droop laws, solved through POUNCE's native MOI.Complements support.
#
# Included from pounce_engine_tests.jl. Expected values are the AS/NZS 4777.2
# curves and the saturated DC droop line, evaluated here with exact kinks. A
# single inverter at a stiff source sees exactly the source voltage, so its Q
# (or its Volt-watt cap) is the kinked curve at that voltage; a droop converter
# on a DC bus held by another converter sees exactly that bus voltage. The
# smooth encodings differ from these near each knot by more than the
# tolerances below, so these checks tell them apart.

@isdefined(_cc_droop_net) || include(joinpath(@__DIR__, "droop_complementarity_fixtures.jl"))

# POUNCE re-solves a pair whose smaller side exceeds 10·tol, so every hinge
# ends complementary to about 1e-9 in the dimensionless knot scale: 2.4e-7 V
# at a 240 V knot, 5e-5 var on the steepest 203 var/V slope at tol = 1e-10.
# 1e-3 var keeps a margin of 20.
const POUNCE_DROOP_ATOL_VA = 1e-3
const POUNCE_DROOP_OPTIONS = ("tol" => 1e-10,)

# The same 1e-9 complementarity in the knot scale (805 V) on a 1000 W/V slope
# is 8e-4 W; 1e-2 W keeps a margin of 12.
const POUNCE_DC_DROOP_ATOL_W = 1e-2

@testset "POUNCE: exact droop via complementarity (PSK-000013)" begin
    @testset "Volt-var in the power flow lands on the kinked curve" begin
        # Deadband, exactly at a knot (a biactive pair), just past a knot
        # (where the smooth encodings are off by ~1e2 var), on the slope, and
        # beyond the last knot.
        for voltage in (230.0, 240.0, 240.5, 250.0, 262.0),
            topology in ("SINGLE_PHASE", "FOUR_LEG"), per_unit in (false, true)
            net = _cc_droop_net(; voltage, topology, vw=false)
            result = solve_pf(net; per_unit, droop_encoding=:complementarity,
                              optimizer=Pounce.Optimizer, verbose=false,
                              solver_options=POUNCE_DROOP_OPTIONS)
            @test result["termination_status"] == "LOCALLY_SOLVED"
            for phase in net["voltage_source"]["source"]["terminal_map"]
                @test result["ibr"]["pv"][phase]["qg"] ≈ _cc_vv(voltage) atol=POUNCE_DROOP_ATOL_VA
            end
            for row in values(result["droop_law_residual"]["pv"])
                @test abs(row["volt_var"]["deviation_var"]) <= POUNCE_DROOP_ATOL_VA
                @test row["volt_var"]["monitored_voltage_V"] ≈ voltage rtol=RTOL_IDENTITY
            end
        end
        # The closed form at 240.5 V differs from the softplus surrogate by far
        # more than the tolerance, so the check above is about exactness.
        ε = 2e-3 * (207 + 220 + 240 + 258) / 4
        soft(z) = max(z, 0.0) + ε * log1p(exp(-abs(z) / ε))
        softplus_vv = 6000 * (0.44 - 0.44/13 * (soft(240.5 - 207) - soft(240.5 - 220)) -
                                     0.6/18 * (soft(240.5 - 240) - soft(240.5 - 258)))
        @test abs(softplus_vv - _cc_vv(240.5)) > 1000 * POUNCE_DROOP_ATOL_VA
    end

    @testset "Volt-watt cap in the OPF is the kinked curve" begin
        # Export is priced, so P rises to the cap: below the first knot the cap
        # is the full 6 kW, on the slope it is the kinked line, past the last
        # knot it is 20 %.
        for voltage in (250.0, 253.0, 255.0, 256.5, 262.0), per_unit in (false, true)
            net = _cc_droop_net(; voltage, vv=false)
            inv = net["ibr"]["pv"]
            inv["p_min"] = [0.0]; inv["p_max"] = [6000.0]
            inv["q_min"] = [0.0]; inv["q_max"] = [0.0]
            net["voltage_source"]["source"]["cost"] = [1.0]
            result = solve_opf(net; per_unit, droop_encoding=:complementarity,
                               optimizer=Pounce.Optimizer, verbose=false,
                               solver_options=POUNCE_DROOP_OPTIONS)
            @test result["termination_status"] == "LOCALLY_SOLVED"
            @test result["ibr"]["pv"]["a"]["pg"] ≈ _cc_vw(voltage) atol=POUNCE_DROOP_ATOL_VA
            row = result["droop_law_residual"]["pv"]["1"]["volt_watt"]
            @test row["excess_W"] <= POUNCE_DROOP_ATOL_VA
            @test row["cap_W"] ≈ _cc_vw(voltage) rtol=RTOL_IDENTITY
            modeled = result["modeled_volt_watt"]["pv"]["1"]
            @test modeled["mode"] == "complementarity"
            @test BMOPFTools._modeled_volt_watt_cap(modeled, voltage) ≈ _cc_vw(voltage) rtol=RTOL_IDENTITY
        end
    end

    @testset "DC converter droop in the power flow lands on the saturated law" begin
        # Saturated below the low knot, exactly at each knot (a biactive
        # pair), on the slope, and saturated above the high knot.
        for v_master in (780.0, 789.0, 795.0, 800.0, 802.0, 805.0, 810.0),
            per_unit in (false, true)
            result = solve_pf(_cc_dc_droop_net(v_master); per_unit,
                              droop_encoding=:complementarity,
                              optimizer=Pounce.Optimizer, verbose=false,
                              solver_options=POUNCE_DROOP_OPTIONS)
            @test result["termination_status"] == "LOCALLY_SOLVED"
            @test result["ibr"]["vD"]["a"]["pg"] ≈ _cc_dc_law(v_master) atol=POUNCE_DC_DROOP_ATOL_W
            row = result["droop_law_residual"]["vD"]["dc"]
            @test row["port_voltage_V"] ≈ v_master rtol=RTOL_IDENTITY
            @test row["law_p_W"] ≈ _cc_dc_law(v_master) atol=POUNCE_DC_DROOP_ATOL_W
            @test abs(row["deviation_W"]) <= POUNCE_DC_DROOP_ATOL_W
            block = result["complementarity"]
            @test block["n_pairs"] == 2
            @test block["solver_certificate"]["certificate"] == "S"
            @test block["n_biactive"] == (v_master in (789.0, 805.0) ? 1 : 0)
        end
    end

    @testset "certificate, biactive pairs, and refused duals and prices" begin
        # 250 V lies on the Volt-var slope, away from every knot: each pair is
        # strictly complementary, POUNCE certifies S, duals and prices exist.
        # 240 V is exactly the third knot: that pair is biactive, so its
        # multipliers are not unique and duals and prices are refused.
        for (voltage, biactive) in ((250.0, false), (240.0, true))
            net = _cc_droop_net(; voltage, vw=false)
            result = solve_opf(net; droop_encoding=:complementarity,
                               optimizer=Pounce.Optimizer, verbose=false,
                               solver_options=POUNCE_DROOP_OPTIONS,
                               duals=true, marginal_prices=true)
            @test result["termination_status"] == "LOCALLY_SOLVED"
            block = result["complementarity"]
            @test block["n_pairs"] == 4
            @test block["solver_certificate"]["solver"] == "POUNCE"
            @test block["solver_certificate"]["certificate"] == "S"
            @test block["solver_certificate"]["n_pairs"] == 4
            @test block["n_biactive"] == (biactive ? 1 : 0)
            @test result["duals"]["status"] == (biactive ? "inapplicable" : "assessed")
            @test (result["marginal_prices"]["status"] == "inapplicable") == biactive
            biactive && @test occursin("biactive", result["duals"]["reason"])
            # The hinge variables carry max(0, z): at 250 V the hinges at
            # 207, 220 and 240 V are on, the one at 258 V is off.
            findings = BMOPFTools.Finding[]
            BMOPFTools.solution_check(net, result, findings)
            codes = Set(f.code for f in findings)
            @test ("I.SOL.COMPLEMENTARITY_BIACTIVE" in codes) == biactive
            @test !("W.SOL.COMPLEMENTARITY_WEAK" in codes)
            @test !("W.SOL.COMPLEMENTARITY_UNCERTIFIED" in codes)
        end
        # A single physical dual is refused the same way at the biactive point.
        net = _cc_droop_net(; voltage=240.0, vw=false)
        ctx = build_opf_model(net; droop_encoding=:complementarity,
                              optimizer=Pounce.Optimizer)
        for (k, v) in POUNCE_DROOP_OPTIONS
            JuMP.set_attribute(opf_model(ctx), k, v)
        end
        JuMP.set_silent(opf_model(ctx))
        optimize_opf!(ctx)
        key = first(k for k in opf_object_keys(ctx; kind=:constraint) if k.family === :kcl_r)
        @test_throws ArgumentError opf_physical_dual(ctx, key)
        # Hinge variables are reachable by key and hold max(0, z).
        t(k) = JuMP.value(opf_object(ctx, OpfModelKey(:variable, :ibr_volt_var_hinge, ("pv", 1, k))))
        @test t(1) > 0 && t(2) > 0                 # 207 and 220 V knots: on
        @test abs(t(3)) <= POUNCE_DROOP_ATOL_VA     # the 240 V knot itself
        @test abs(t(4)) <= POUNCE_DROOP_ATOL_VA     # 258 V: off
    end
end

