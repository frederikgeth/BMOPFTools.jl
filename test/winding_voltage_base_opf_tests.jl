# Per-unit voltage bases through windings connected between phases (issue
# #900), in the solver: the custom-base check follows the same rule as classic
# propagation, and changing the bases changes no solution. Uses the case
# builders of winding_voltage_base_tests.jl. Requires JuMP and Ipopt.

@testset "Custom voltage bases through a delta n_winding unit" begin
    ext = Base.get_extension(BMOPFTools, :BMOPFOpfExt)
    ln = 11000 / sqrt(3); lv = 400 / sqrt(3)
    policy(l) = OpfScaling(; power_base=1e6, voltage_bases=Dict("s" => ln, "l" => l))
    dyn = _wv_nw(_wv_winding("s", ("a", "b", "c"), 11000, "DELTA"), _wv_winding("l", ("a", "b", "c", "n"), lv))
    pair = _wv_two("single_phase", ("a", "b"), 11000, ("a", "n"), lv)
    for net in (dyn, pair)
        @test ext._compute_bases(net, policy(lv)).v_base["l"] == lv
        for wrong in (lv / sqrt(3), lv * sqrt(3), 2lv)
            err = try ext._compute_bases(net, policy(wrong)); nothing catch e; e end
            @test err isa ArgumentError
            @test occursin("inconsistent ConsistentPerUnitScaling at transformer/", sprint(showerror, err))
            @test occursin("does not match nominal turns ratio", sprint(showerror, err))
        end
        # What classic propagation derives is always an admissible custom set.
        classic = ext._compute_bases(net, OpfScaling(:classic)).v_base
        @test ext._compute_bases(net, OpfScaling(; power_base=1e6, voltage_bases=classic)).v_base == classic
    end
    # Two isolated conductors: grounded at one end, balanced to earth in a
    # three-phase bank, or center-grounded. The case says none of these, so each
    # is admissible, and anything else is not.
    lone = _wv_two("single_phase", ("a", "b"), 11000, ("a", "b"), 400)
    for k in (1, sqrt(3), 2)
        @test ext._compute_bases(lone, policy(400 / k)).v_base["l"] == 400 / k
    end
    @test_throws ArgumentError ext._compute_bases(lone, policy(400 / 3))
    # A closed high-leg delta: its service bus is referred to the 120 V legs.
    bank = _wv_net(_WV_D(
        "center_tap" => _WV_D("t" => _wv_unit("s", ("a", "b"), 11000, "l", ("a", "n", "b"), 120)),
        "single_phase" => _WV_D("p1" => _wv_unit("s", ("b", "c"), 11000, "l", ("b", "c"), 240),
                                "p2" => _wv_unit("s", ("c", "a"), 11000, "l", ("c", "a"), 240))))
    @test ext._compute_bases(bank, policy(120)).v_base["l"] == 120
    @test_throws ArgumentError ext._compute_bases(bank, policy(240 / sqrt(3)))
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
