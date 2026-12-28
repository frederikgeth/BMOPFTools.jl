# `droop_pruning = true`: IBR droop curves restricted to the voltage window of
# their monitored quantity.
#
# Evidence, independent of the code under test:
# - knot counts follow from the AS/NZS 4777.2 Australia A breakpoints and the
#   declared vpn limits by inspection (a knot is kept when strictly inside);
# - where the dropped knots' smoothing never reaches the window, the pruned and
#   unpruned models are the same function on the window, so their optima agree;
# - where pruning removes smoothing, the solved active and reactive powers are
#   compared with the exact piecewise-linear laws evaluated here in closed form.

using Test, BMOPFTools, JuMP, Ipopt, JSON3

# Four 100 m spans of a two-wire LV feeder, an 8 kVA AS/NZS PV unit and a
# 600 W load at each bus; minimizing import makes the units export as much as
# their laws allow. `vhi` sets the vpn_max of every bus (the window's top).
function dp_feeder(; vhi=253.0, vlo=216.2, v_head=247.0, limits=true)
    lc = Dict{String,Any}()
    for i in 1:2, j in 1:2
        lc["R_series_$(i)_$(j)"] = i == j ? 4.0e-4 : 0.0
        lc["X_series_$(i)_$(j)"] = i == j ? 3.0e-4 : 1.2e-4
    end
    terminals() = Dict{String,Any}("terminal_names" => ["a", "n"])
    bus = Dict{String,Any}("src" => merge(terminals(),
        Dict{String,Any}("perfectly_grounded_terminals" => ["n"])))
    line, ibr, load = Dict{String,Any}(), Dict{String,Any}(), Dict{String,Any}()
    prev = "src"
    for k in 1:4
        b = "b$k"
        bus[b] = terminals()
        limits && merge!(bus[b], Dict{String,Any}("vpn_min" => [vlo], "vpn_max" => [vhi]))
        bus[b]["vn_max"] = 10.0
        line["l$k"] = Dict{String,Any}("bus_from" => prev, "bus_to" => b,
            "terminal_map_from" => ["a", "n"], "terminal_map_to" => ["a", "n"],
            "linecode" => "lc", "length" => 100.0)
        ibr["pv$k"] = Dict{String,Any}("bus" => b, "terminal_map" => ["a", "n"],
            "topology" => "SINGLE_PHASE", "prime_mover" => "PV", "s_max" => [8000.0],
            "p_min" => [0.0], "p_max" => [8000.0], "control_profile" => "asnzs")
        load["d$k"] = Dict{String,Any}("bus" => b, "terminal_map" => ["a", "n"],
            "configuration" => "SINGLE_PHASE", "p_nom" => [600.0], "q_nom" => [180.0])
        prev = b
    end
    bus["b4"]["perfectly_grounded_terminals"] = ["n"]
    asnzs = Dict{String,Any}(
        "volt_var" => Dict{String,Any}("voltage_reference" => "PN_PER_PHASE",
            "breakpoints" => [207.0, 220.0, 240.0, 258.0], "q_limits" => [-0.6, 0.44],
            "q_unit" => "VA_FRACTION", "q_ref" => "VAR_MAX"),
        "volt_watt" => Dict{String,Any}("voltage_reference" => "PN_PER_PHASE",
            "breakpoints" => [253.0, 260.0], "p_limits" => [0.2, 1.0],
            "p_unit" => "VA_FRACTION", "p_ref" => "S_MAX"))
    return Dict{String,Any}("bus" => bus, "line" => line, "ibr" => ibr, "load" => load,
        "linecode" => Dict{String,Any}("lc" => lc),
        "voltage_source" => Dict{String,Any}("source" => Dict{String,Any}("bus" => "src",
            "terminal_map" => ["a"], "v_magnitude" => [v_head], "v_angle" => [0.0],
            "cost" => [1.0])),
        "control_profile" => Dict{String,Any}("asnzs" => asnzs))
end

dp_compilation(net; kw...) =
    opf_research_provenance(build_opf_model(net; kcl_guard=false, kw...))["smoothing"]

# The exact laws of an 8 kVA unit, in W and var, at phase-to-neutral voltage U.
dp_vv_exact(U) = 8000 * (U <= 207 ? 0.44 : U <= 220 ? 0.44 * (220 - U) / 13 :
                         U <= 240 ? 0.0 : U <= 258 ? -0.6 * (U - 240) / 18 : -0.6)
dp_vw_exact(U) = 8000 * (U <= 253 ? 1.0 : U <= 260 ? 1 - 0.8 * (U - 253) / 7 : 0.2)
dp_vpn(result, b) = (a = result["bus"][b]["a"]; n = result["bus"][b]["n"];
                     hypot(a["vr"] - n["vr"], a["vi"] - n["vi"]))

# Ipopt with tol 1e-9 on per-unit rows of order one is about 1e-5 W on an
# 8 kVA unit; 1e-2 W and var leave three orders of magnitude.
const DP_ATOL_W = 1e-2
# Objective agreement of two solves of the same model on the window: the
# objective is the head's import in $/s at unit cost per W, so the same
# 1e-2 W per unit summed over four units.
const DP_OBJECTIVE_ATOL = 4 * DP_ATOL_W
const DP_SOLVER = ("tol" => 1e-9, "constr_viol_tol" => 1e-9,
                   "bound_relax_factor" => 0.0, "print_level" => 0)

@testset "Droop pruning on the voltage window" begin
    @testset "off by default, and recorded" begin
        s = dp_compilation(dp_feeder())
        @test s["droop_pruning"] === false
        @test s["droop_compilation"]["laws"] == 0
        @test dp_compilation(dp_feeder(); droop_pruning=true)["droop_pruning"] === true
    end

    @testset "knot counts per window" begin
        # Statutory window 216.2–253 V (widened by one ulp): volt-var keeps 220
        # and 240 and drops 207 and 258; volt-watt keeps its 253 V knot (inside
        # by an ulp, concave) and drops 260: the cap becomes linear rows.
        c = dp_compilation(dp_feeder(); droop_pruning=true)["droop_compilation"]
        @test c == Dict("laws" => 8, "knots_kept" => 4 * (2 + 1),
                        "knots_pruned" => 4 * (2 + 1), "laws_as_linear_rows" => 4)
        # Window to 258 V: volt-var keeps 220, 240, 258; volt-watt as before.
        c = dp_compilation(dp_feeder(vhi=258.0); droop_pruning=true)["droop_compilation"]
        @test c == Dict("laws" => 8, "knots_kept" => 4 * (3 + 1),
                        "knots_pruned" => 4 * (1 + 1), "laws_as_linear_rows" => 4)
        # Window to 262 V: the 260 V convex knot is inside, so the cap keeps
        # its hinges.
        c = dp_compilation(dp_feeder(vhi=262.0); droop_pruning=true)["droop_compilation"]
        @test c == Dict("laws" => 8, "knots_kept" => 4 * (3 + 2),
                        "knots_pruned" => 4 * 1, "laws_as_linear_rows" => 0)
        # No voltage limits: no window, nothing is pruned.
        c = dp_compilation(dp_feeder(limits=false); droop_pruning=true)["droop_compilation"]
        @test c["laws"] == 0
        # An entry can mean "no limit". Without an upper one there is no window (pv1),
        # and without a lower one the window starts at 0 V, so 207 V stays (pv2).
        for none in (nothing, Inf)
            net = dp_feeder()
            net["bus"]["b1"]["vpn_max"] = [none]
            net["bus"]["b2"]["vpn_min"] = [none === nothing ? nothing : -Inf]
            c = dp_compilation(net; droop_pruning=true)["droop_compilation"]
            @test c == Dict("laws" => 6, "knots_kept" => (3 + 1) + 2 * (2 + 1),
                            "knots_pruned" => (1 + 1) + 2 * (2 + 1), "laws_as_linear_rows" => 3)
            pruned = solve_opf(net; droop_encoding=:cubic_spline, droop_pruning=true, solver_options=DP_SOLVER)
            @test pruned["termination_status"] in SOLVED_STATUSES
        end
    end

    @testset "complementarity pairs: 5 per coil become 2" begin
        # A model without an optimizer accepts the pairs, so they can be
        # counted without a complementarity solver.
        pairs(prune) = dp_compilation(dp_feeder(); model=JuMP.Model(),
            droop_encoding=:complementarity, droop_pruning=prune)["complementarity_pairs"]
        @test pairs(false) == 4 * 5           # 4 volt-var + the 260 V volt-watt knot
        @test pairs(true) == 4 * 2            # 220 V and 240 V only
    end

    @testset "rows replace the cap's hinge on the statutory window" begin
        ctx = build_opf_model(dp_feeder(); droop_pruning=true, kcl_guard=false)
        row = OpfModelKey(:constraint, :ibr_p_volt_watt_window_row, ("pv1", 1, 1))
        @test opf_object(ctx, row) isa JuMP.ConstraintRef
        @test_throws Exception opf_object(ctx,
            OpfModelKey(:constraint, :ibr_p_volt_watt, ("pv1", 1)))
    end

    @testset "same optimum where the dropped knots' smoothing misses the window" begin
        # Window to 262 V drops only 207 V. Its cubic-spline band has
        # half-width 6·ln2·(2e-3 · 231.25 V) = 1.92 V, far below the 216.2 V
        # window end, so the two models are one function on the window.
        net = dp_feeder(vhi=262.0)
        full = solve_opf(net; droop_encoding=:cubic_spline, solver_options=DP_SOLVER)
        pruned = solve_opf(net; droop_encoding=:cubic_spline, droop_pruning=true,
                           solver_options=DP_SOLVER)
        @test full["termination_status"] in SOLVED_STATUSES
        @test pruned["termination_status"] in SOLVED_STATUSES
        @test pruned["objective"] ≈ full["objective"] atol=DP_OBJECTIVE_ATOL
    end

    @testset "exact cap where pruning removes the 253 V smoothing" begin
        # Window to 258 V: the cap is exact rows, so each unit exports up to
        # the exact volt-watt value at its voltage; smoothed hinges err upward
        # and make the unpruned cap slightly lower.
        net = dp_feeder(vhi=258.0)
        full = solve_opf(net; droop_encoding=:cubic_spline, solver_options=DP_SOLVER)
        pruned = solve_opf(net; droop_encoding=:cubic_spline, droop_pruning=true,
                           solver_options=DP_SOLVER)
        @test pruned["termination_status"] in SOLVED_STATUSES
        @test pruned["objective"] <= full["objective"] + DP_OBJECTIVE_ATOL
        binding = 0
        for k in 1:4
            U = dp_vpn(pruned, "b$k")
            P = pruned["ibr"]["pv$k"]["a"]["pg"]
            @test P <= min(8000.0, dp_vw_exact(U)) + DP_ATOL_W
            # P ≤ min(p_max, cap) ≤ the rating circle with the volt-var Q.
            Q = pruned["ibr"]["pv$k"]["a"]["qg"]
            room = sqrt(max(8000.0^2 - Q^2, 0.0))
            if U > 253.0 && dp_vw_exact(U) < room - DP_ATOL_W
                binding += 1
                @test P ≈ dp_vw_exact(U) atol=DP_ATOL_W
            end
        end
        @test binding >= 1        # the case does reach the volt-watt ramp
        # The serialized modeled cap marks the exact hinges, and the solution
        # check accepts the point against it.
        @test all(h -> get(h, "exact", false) === true,
                  pruned["modeled_volt_watt"]["pv1"]["1"]["hinges"])
        restored = JSON3.read(JSON3.write(pruned), Dict{String,Any})
        @test restored["modeled_volt_watt"] == pruned["modeled_volt_watt"]
        findings = Finding[]
        solution_check(net, pruned, findings)
        @test !any(f -> f.code == "E.SOL.IBR_VIOLATION", findings)
    end

    @testset "volt-var follows the exact law away from the kept knots" begin
        # On the statutory window the 207 V and 258 V knots are written
        # exactly. Away from the kept knots' bands (half-width 1.92 V around
        # 220 V and 240 V) the cubic spline is the exact curve, so Q must be
        # the closed form there.
        net = dp_feeder(v_head=250.0)
        r = solve_opf(net; droop_encoding=:cubic_spline, droop_pruning=true,
                      solver_options=DP_SOLVER)
        @test r["termination_status"] in SOLVED_STATUSES
        band = 6 * log(2) * 2e-3 * (207 + 220 + 240 + 258) / 4
        checked = 0
        for k in 1:4
            U = dp_vpn(r, "b$k")
            abs(U - 220) >= band && abs(U - 240) >= band || continue
            checked += 1
            @test r["ibr"]["pv$k"]["a"]["qg"] ≈ dp_vv_exact(U) atol=DP_ATOL_W
        end
        @test checked >= 1
    end

    @testset "a numeric coefficient override is the curve that is pruned" begin
        # A provider moves the volt-watt knots from 253/260 V to 244/251 V,
        # returning numbers (in model units, scaled from the defaults). Both
        # new knots lie inside the statutory window, so the cap keeps its
        # hinges; it must not be classified on the declared 253/260 V.
        net = dp_feeder()
        moved = Dict(1 => 244.0 / 253.0, 2 => 251.0 / 260.0)
        keys = [OpfCoefficientKey(:controller, :control_profile, "asnzs",
                                  :volt_watt_breakpoints, i) for i in 1:2]
        providers = Dict(key => OpfCoefficientProvider(:OverrideTest,
            (ctx, seen, default) -> default * moved[seen.index]) for key in keys)
        spec = OpfBuildSpec(coefficient_providers=providers)
        c = dp_compilation(net; droop_pruning=true, build_spec=spec)["droop_compilation"]
        @test c["laws_as_linear_rows"] == 0
        r = solve_opf(net; droop_encoding=:cubic_spline, droop_pruning=true,
                      build_spec=spec, solver_options=DP_SOLVER)
        @test r["termination_status"] in SOLVED_STATUSES
        cap(U) = 8000 * (U <= 244 ? 1.0 : U <= 251 ? 1 - 0.8 * (U - 244) / 7 : 0.2)
        # The cubic spline raises the cap near the convex 251 V knot by at
        # most |a|·ε·ln2 (ε from the declared knots' mean, 256.5 V).
        smoothing = 8000 * 0.8 / 7 * 2e-3 * 256.5 * log(2)
        reached = 0
        for k in 1:4
            U = dp_vpn(r, "b$k")
            @test r["ibr"]["pv$k"]["a"]["pg"] <= cap(U) + smoothing + DP_ATOL_W
            U > 244 && (reached += 1)
        end
        @test reached >= 1          # the case reaches the moved volt-watt ramp
    end

    @testset "no pruning against limits a staged build did not stamp" begin
        # Skip the operational-limits stage: no vpn row bounds the voltage,
        # so the declared vpn_max must not shape the curves.
        ctx = initialize_opf_model(dp_feeder(); droop_pruning=true, kcl_guard=false)
        set_opf_start_values!(ctx)
        add_opf_device_constraints!(ctx)
        @test !opf_stage_completed(ctx, :operational_limits)
        s = opf_research_provenance(ctx)["smoothing"]
        @test s["droop_pruning"] === true
        @test s["droop_compilation"]["laws"] == 0
        @test_throws Exception opf_object(ctx,
            OpfModelKey(:constraint, :ibr_p_volt_watt_window_row, ("pv1", 1, 1)))
    end

    @testset "a cap written as rows keeps its exact-law evidence" begin
        net = dp_feeder()
        delete!(net["control_profile"]["asnzs"], "volt_var")
        ctx = build_opf_model(net; model=JuMP.Model(), kcl_guard=false,
                              droop_encoding=:complementarity, droop_pruning=true)
        @test opf_object(ctx,
            OpfModelKey(:constraint, :ibr_p_volt_watt_window_row, ("pv1", 1, 1))) isa
              JuMP.ConstraintRef
        # The evidence `droop_law_residual` is computed from at solve time.
        @test haskey(ctx.vars[:droop_exact_evidence], ("pv1", 1, :volt_watt))
    end

    @testset "a law constant on the window is not restated" begin
        # Window 224–236 V lies inside the volt-var deadband: Q = 0 there.
        net = dp_feeder(vlo=224.0, vhi=236.0, v_head=230.0)
        key = OpfModelKey(:constraint, :ibr_q_volt_var, ("pv1", 1))
        # Without a reactive box the law is the constant row Q = 0.
        ctx = build_opf_model(net; droop_pruning=true, kcl_guard=false)
        @test opf_object(ctx, key) isa JuMP.ConstraintRef
        # With the box pinned at zero the law is implied and not stamped.
        for inv in values(net["ibr"])
            inv["q_min"] = [0.0]; inv["q_max"] = [0.0]
        end
        ctx = build_opf_model(net; droop_pruning=true, kcl_guard=false)
        @test_throws Exception opf_object(ctx, key)
        r = solve_opf(net; droop_pruning=true, solver_options=DP_SOLVER)
        @test r["termination_status"] in SOLVED_STATUSES
    end

    @testset "feasibility OPF accepts the option; live curves are not pruned" begin
        r = solve_feasibility_opf(dp_feeder(); droop_pruning=true, solver_options=DP_SOLVER)
        @test r["termination_status"] in SOLVED_STATUSES
        # A coefficient provider makes the volt-var breakpoints live
        # parameters: an update could move a knot into the window, so that law
        # is not pruned. The volt-watt law, still numeric, is.
        keys = [OpfCoefficientKey(:controller, :control_profile, "asnzs",
                                  :volt_var_breakpoints, i) for i in 1:4]
        providers = Dict(key => OpfCoefficientProvider(:PruningTest,
            (ctx, seen, default) -> JuMP.@variable(opf_model(ctx),
                set=JuMP.Parameter(default))) for key in keys)
        ctx = build_opf_model(dp_feeder(); droop_pruning=true, kcl_guard=false,
            build_spec=OpfBuildSpec(coefficient_providers=providers))
        c = opf_research_provenance(ctx)["smoothing"]["droop_compilation"]
        @test c["laws"] == 4 && c["laws_as_linear_rows"] == 4
    end
end
