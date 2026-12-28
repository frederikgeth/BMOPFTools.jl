# Per-unit voltage bases through windings connected between phases (issue
# #900), in the solver: the custom-base check follows the same rule as classic
# propagation, and changing the bases changes no solution. Uses the case
# builders of winding_voltage_base_tests.jl. Requires JuMP and Ipopt.

@testset "Custom voltage bases through a delta n_winding unit" begin
    ext = Base.get_extension(BMOPFTools, :BMOPFOpfExt)
    ln = 11000 / sqrt(3); lv = 400 / sqrt(3)
    policy(l) = OpfScaling(; power_base=1e6, voltage_bases=Dict("s" => ln, "l" => l))
    dyn = _wv_nw(_wv_winding("s", ("a", "b", "c"), 11000, "DELTA"), _wv_winding("l", ("a", "b", "c", "n"), lv))
    dyn["transformer"]["n_winding"]["t"]["x_sc"] = _WV_D("1_2" => 0.0)   # an ideal coupling
    pair = _wv_two("single_phase", ("a", "b"), 11000, ("a", "n"), lv)
    for net in (dyn, pair)
        @test ext._compute_bases(net, policy(lv)).v_base["l"] == lv
        for wrong in (lv / sqrt(3), lv * sqrt(3), 2lv)
            err = try ext._compute_bases(net, policy(wrong)); nothing catch e; e end
            @test err isa ArgumentError
            @test occursin("inconsistent ConsistentPerUnitScaling at transformer/", sprint(showerror, err))
            # The message states the base the unit accepts.
            accepted = parse(Float64, match(r"this unit accepts ([0-9.]+) V at \"l\"", sprint(showerror, err))[1])
            @test accepted ≈ lv rtol=RTOL_IDENTITY
        end
        # What classic propagation derives is always an admissible custom set.
        classic = ext._compute_bases(net, OpfScaling(:classic)).v_base
        @test ext._compute_bases(net, OpfScaling(; power_base=1e6, voltage_bases=classic)).v_base == classic
        # The scaling report states the ratio the check enforces beside the nameplate one.
        for per_unit in (false, true)
            ctx = build_opf_model(net; per_unit, optimizer=Ipopt.Optimizer)
            interface = only(opf_diagnostic_schema(ctx).transformer_scaling["interfaces"])
            @test interface["required_voltage_base_ratio_to_from"] ≈ lv / ln rtol=RTOL_IDENTITY
            @test interface["nameplate_voltage_ratio_to_from"] ≈ lv / 11000 rtol=RTOL_IDENTITY
            # A proposal is admissible exactly when a build accepts it.
            propose(l) = opf_diagnostic_schema(ctx; voltage_bases=Dict("s" => ln, "l" => l)).transformer_scaling
            for l in (lv, lv / sqrt(3), lv * sqrt(3), 2lv)
                accepted = try ext._compute_bases(net, policy(l)); true catch e; e isa ArgumentError || rethrow(); false end
                @test accepted == (l == lv)
                @test propose(l)["proposal_admissible"] == propose(l)["voltage_base_check_passed"] == accepted
                @test only(propose(l)["interfaces"])["voltage_base_ratio_compatible"] == accepted
            end
            @test opf_diagnostic_schema(ctx).transformer_scaling["proposal_admissible"]
            @test interface["voltage_coordinate_ratio_to_from"] ≈ (per_unit ? lv / ln : 1) rtol=RTOL_IDENTITY
        end
    end
    # Undecided (one secondary end earthed): only the raw ratio is admissible.
    earthed = _wv_two("single_phase", ("a", "n"), ln, ("a", "b"), 480;
        extra=_WV_D("l" => _wv_bus("a", "b"; perfectly_grounded_terminals=["b"])))
    @test ext._compute_bases(earthed, policy(480)).v_base["l"] == 480
    @test_throws ArgumentError ext._compute_bases(earthed, policy(480 / sqrt(3)))
    @test isempty(ext._compute_bases(earthed, policy(480)).v_base_assumptions)
    @test only(ext._compute_bases(earthed, OpfScaling(:classic)).v_base_assumptions)["reason"] == "earthed_phase"
end

@testset "Bases through phase-to-phase windings leave the solution alone" begin
    data(parts...) = joinpath(@__DIR__, "data", parts...)
    # SOLVER_TIGHT's constraint tolerance is out of reach in volts and amperes
    # on these cases; the default one with a tight convergence tolerance is not.
    tight = JuMP.optimizer_with_attributes(Ipopt.Optimizer, "print_level" => 0, "tol" => 1e-10)

    for path in (data("pf_comparison", "pf_4wdg_dyyn.dss"), data("pf_comparison", "pf_3wdg_unequal_kva.dss"),
                 data("transformer_neutral_grounding", "single_phase_nwinding_rneut.dss"),
                 data("SWER", "Master.dss"))
        net = from_dss(path)
        # A price on the source makes the objective the energy it supplies.
        for (_, vs) in net["voltage_source"]
            vs["cost"] = fill(0.3, length(vs["terminal_map"]))
        end
        reference = solve_opf(deepcopy(net); per_unit=false, optimizer=tight)
        @test reference["termination_status"] in SOLVED_STATUSES
        @test reference["objective"] > 0
        for policy in (OpfScaling(:classic), OpfScaling(:zonal_ampacity))
            result = solve_opf(deepcopy(net); scaling_policy=policy, optimizer=tight)
            @test result["termination_status"] in SOLVED_STATUSES
            @test result["objective"] ≈ reference["objective"] rtol=RTOL_BASE_INVARIANCE
            for (bus, terminals) in reference["bus"], (t, v) in terminals
                @test abs(complex(v["vr"], v["vi"]) -
                    complex(result["bus"][bus][t]["vr"], result["bus"][bus][t]["vi"])) <=
                    RTOL_BASE_INVARIANCE * BMOPFTools._compute_classic_bases(net, 1e6).v_base[bus]
            end
        end
    end
end

@testset "Bases and a binding voltage limit" begin
    # Cheap generation at lv2 is held back by the voltage limit there. Ipopt relaxes
    # the limit in the units of its row, so the optimum depends on the base; with
    # the relaxation off, it does not.
    net = from_dss(joinpath(@__DIR__, "data", "transformer_neutral_grounding", "single_phase_nwinding_rneut.dss"))
    for (_, vs) in net["voltage_source"]
        vs["cost"] = fill(0.3, length(vs["terminal_map"]))
    end
    net["generator"] = _WV_D("g" => _WV_D("bus" => "lv2", "terminal_map" => ["a", "n"], "configuration" => "SINGLE_PHASE",
        "p_min" => [0.0], "p_max" => [80e3], "q_min" => [-1e3], "q_max" => [1e3], "cost" => [0.05]))
    net["bus"]["lv2"]["v_max"] = [229.0, 1e4]
    for (relaxation, rtol) in ((1e-8, RTOL_BASE_INVARIANCE_AT_LIMIT), (0.0, RTOL_BASE_INVARIANCE))
        optimizer = JuMP.optimizer_with_attributes(Ipopt.Optimizer, "print_level" => 0, "tol" => 1e-10,
            "bound_relax_factor" => relaxation)
        run(; kw...) = solve_opf(deepcopy(net); optimizer, marginal_prices=true, kw...)
        prices(result) = Dict((p["component_type"], p["component_id"], p["coil"]) => (p["active_price"], p["reactive_price"])
            for p in result["marginal_prices"]["port"])
        reference = run(per_unit=false)
        @test reference["termination_status"] in SOLVED_STATUSES
        @test reference["bus"]["lv2"]["a"]["vm"] ≈ 229 rtol=RTOL_BASE_INVARIANCE
        @test 0 < reference["generator"]["g"]["a"]["pg"] < 80e3     # the limit, not the capacity
        for policy in (OpfScaling(:classic), OpfScaling(:zonal_ampacity))
            result = run(scaling_policy=policy)
            @test result["termination_status"] in SOLVED_STATUSES
            @test result["objective"] ≈ reference["objective"] rtol=rtol
            @test result["generator"]["g"]["a"]["pg"] ≈ reference["generator"]["g"]["a"]["pg"] rtol=rtol
            expected = prices(reference)
            @test keys(prices(result)) == keys(expected)
            for (port, found) in prices(result)
                # Relative to 0.3 per kWh, the price at the source.
                @test maximum(abs.(found .- expected[port])) <= rtol * 0.3
            end
        end
    end
end
