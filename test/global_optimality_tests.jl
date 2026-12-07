# The engine's OPF optimum against a global lower bound computed
# independently of it (issue #574).
#
# scripts/global_optimality/certify_global_optimality.jl computes the bounds:
# it solves the hand-written rectangular current-voltage OPF of
# scripts/global_optimality/hand_opf.jl to global optimality with Gurobi's
# nonconvex QCQP branch-and-bound. The hand-written model reads the raw JSON
# (not through this package's parser or model builders) and rejects input
# outside its domain. Gurobi cannot run in CI, so the bounds are stored here,
# and the comparison of the engine's objective with them is a regression
# against a stored bound: CI does not recompute the bound.
#
# What CI does check independently is the candidate. The engine's dispatch is
# passed to the same hand-written model, its power flow is solved with Ipopt,
# and the point is read against every limit the model supports; the objective
# of that point is recomputed in physical units. A zero gap between that
# objective and the stored bound, to tolerance, certifies the engine's local
# optimum as global on these two cases, provided the stored bound is current.
# The comparison is on the objective, so it holds whether or not the optimal
# dispatch is unique.
#
# Both cases put a cheap generator behind a phase-to-ground voltage cap, so the
# cap binds at the optimum and the dispatch is not at its box.

import JSON3
@isdefined(HandOPF) ||
    include(joinpath(@__DIR__, "..", "scripts", "global_optimality", "hand_opf.jl"))

# Gurobi 13.0.3, MIPGap 1e-7, December 2026 ($/h). Regression values: rerun the
# script after changing a case or the hand-written model.
const GO_LOWER_BOUND = Dict(
    "radial3_vmax.json" => -6.766187230199,
    "fourwire2_vmax.json" => -1.914907280752,
)
const GO_DIR = joinpath(@__DIR__, "data", "global_optimality")
const GO_PF_OPTIONS = [k => v for (k, v) in SOLVER_TIGHT if k != "print_level"]

go_raw(file) = JSON3.read(read(joinpath(GO_DIR, file), String), Dict{String,Any})
go_tol(lower) = max(GLOBAL_OPTIMALITY_GAP_ATOL, GLOBAL_OPTIMALITY_GAP_RTOL * abs(lower))

# The engine's optimum: its result, and its dispatch in kW, kvar per phase.
function go_engine(net)
    res = solve_opf(net; optimizer=Ipopt.Optimizer, per_unit=false, solver_options=SOLVER_TIGHT)
    dispatch = Dict(g => [(res["generator"][g][gen["terminal_map"][k]]["pg"] / 1000,
                           res["generator"][g][gen["terminal_map"][k]]["qg"] / 1000)
                          for k in 1:(length(gen["terminal_map"]) - 1)]
                    for (g, gen) in net["generator"])
    return res, dispatch
end

@testset "Global optimality: engine objective against an independent Gurobi lower bound" begin
    for file in ("radial3_vmax.json", "fourwire2_vmax.json")
        @testset "$file" begin
            net = parse_bmopf(joinpath(GO_DIR, file))
            res, dispatch = go_engine(net)
            @test res["termination_status"] in SOLVED_STATUSES

            # The candidate, checked by the hand-written model against every
            # limit it supports, and its objective recomputed there.
            point = HandOPF.checked_point(go_raw(file), dispatch, Ipopt.Optimizer;
                                          options=GO_PF_OPTIONS)
            @test point.voltage_violation <= GLOBAL_OPTIMALITY_LIMIT_TOL_V
            @test point.dispatch_violation <= GLOBAL_OPTIMALITY_LIMIT_TOL_W

            lower = GO_LOWER_BOUND[file]
            tol = go_tol(lower)
            @test point.objective ≈ res["objective"] atol=tol
            # Regression against the stored bound: the checked point's
            # objective is at the global lower bound, on both sides.
            @test abs(point.objective - lower) <= tol
        end
    end
end

# Control: a feasible point that is not the global optimum must fail the
# certificate. The cheapest generator is forced GO_CONTROL_STEP_W below its
# optimal output (which lowers the voltage rise, so the point stays feasible).
# Its objective lies about 4e-2 $/h above the bound, far outside the
# tolerance: this is what a local optimum that is not global would look like.
const GO_CONTROL_STEP_W = 1000.0

@testset "Global optimality control: a feasible non-optimal point fails the certificate" begin
    for file in ("radial3_vmax.json", "fourwire2_vmax.json")
        @testset "$file" begin
            net = parse_bmopf(joinpath(GO_DIR, file))
            res, _ = go_engine(net)
            @test res["termination_status"] in SOLVED_STATUSES
            gid = argmin(g -> net["generator"][g]["cost"][1], collect(keys(net["generator"])))
            gen = net["generator"][gid]
            p = res["generator"][gid][gen["terminal_map"][1]]["pg"] - GO_CONTROL_STEP_W
            gen["p_min"] = [p]; gen["p_max"] = [p]
            forced, dispatch = go_engine(net)
            @test forced["termination_status"] in SOLVED_STATUSES
            point = HandOPF.checked_point(go_raw(file), dispatch, Ipopt.Optimizer;
                                          options=GO_PF_OPTIONS)
            @test point.voltage_violation <= GLOBAL_OPTIMALITY_LIMIT_TOL_V
            lower = GO_LOWER_BOUND[file]
            @test point.objective - lower > go_tol(lower)
        end
    end
end

# The oracle must model the circuit the engine solves, or its bound applies to
# a different problem. Input it does not implement is rejected at intake,
# naming the field, rather than ignored.
@testset "Global optimality oracle: unsupported input is rejected" begin
    function rejected_field(edit!)
        case = go_raw("radial3_vmax.json")
        edit!(case)
        try
            HandOPF.check_domain(case)
        catch e
            e isa HandOPF.UnsupportedInput && return (e.component, e.field)
            rethrow()
        end
        return nothing
    end
    @test rejected_field(c -> nothing) === nothing
    # A source power bound (for example, no export) is a constraint.
    @test rejected_field(c -> c["voltage_source"]["vs"]["p_min"] = [0.0]) ==
          ("voltage_source", "p_min")
    # A generator apparent-power rating is a constraint.
    @test rejected_field(c -> c["generator"]["g3"]["s_max"] = [300000.0]) ==
          ("generator", "s_max")
    @test rejected_field(c -> c["load"]["d3"]["model"] = "constant_current") ==
          ("load", "model")
    @test rejected_field(c -> c["linecode"]["lc23"]["B_from_1_1"] = 1e-6) ==
          ("linecode", "B_from_1_1")
    @test rejected_field(c -> c["line"]["l23"]["i_max"] = [100.0]) == ("line", "i_max")
    @test rejected_field(c -> c["bus"]["b3"]["vpp_max"] = [1.0]) == ("bus", "vpp_max")
    @test rejected_field(c -> c["transformer"] = Dict()) == ("case", "transformer")
    @test first(rejected_field(c -> c["bus"]["b3"]["perfectly_grounded_terminals"] = [])) == "load"
end

# The input convention lets a linecode matrix be given in upper- or
# lower-triangular shorthand, with the missing entries mirrored
# (docs/src/conventions.md). Read as zero, the four-wire case would lose its
# mutual coupling and Gurobi would bound a different circuit.
@testset "Global optimality oracle: triangular matrices are mirrored" begin
    full = go_raw("fourwire2_vmax.json")
    function drop(case, below)
        out = deepcopy(case)
        for (_, lc) in out["linecode"], k in collect(keys(lc))
            i, j = parse.(Int, match(r"_(\d+)_(\d+)$", k).captures)
            (below ? i > j : i < j) && delete!(lc, k)
        end
        return out
    end
    upper = drop(full, true); lower = drop(full, false)
    for prefix in ("R_series_", "X_series_")
        Z = HandOPF.impedance(full["linecode"]["lc4"], prefix, 4)
        @test HandOPF.impedance(upper["linecode"]["lc4"], prefix, 4) == Z
        @test HandOPF.impedance(lower["linecode"]["lc4"], prefix, 4) == Z
        # Sentinel: the mutual entries are nonzero, so a zero fill would show.
        @test all(!iszero, Z)
    end
    _, dispatch = go_engine(parse_bmopf(joinpath(GO_DIR, "fourwire2_vmax.json")))
    ref = HandOPF.checked_point(full, dispatch, Ipopt.Optimizer; options=GO_PF_OPTIONS)
    tri = HandOPF.checked_point(upper, dispatch, Ipopt.Optimizer; options=GO_PF_OPTIONS)
    @test tri.objective ≈ ref.objective atol=go_tol(ref.objective)
end

# The candidate check reads every supported limit: a dispatch that pushes the
# feeder end over its cap, and one outside a generator's box, are reported.
@testset "Global optimality oracle: the candidate check reports violations" begin
    case = go_raw("radial3_vmax.json")
    base = Dict("g2" => [(40.0, -20.0)], "g3" => [(324.9917, -60.0)])
    ok = HandOPF.checked_point(case, base, Ipopt.Optimizer; options=GO_PF_OPTIONS)
    @test ok.dispatch_violation <= GLOBAL_OPTIMALITY_LIMIT_TOL_W
    # 500 kW from g3, inside its box, raises b3 above its 1030 V cap.
    over_v = HandOPF.checked_point(case, merge(base, Dict("g3" => [(500.0, -60.0)])),
                                   Ipopt.Optimizer; options=GO_PF_OPTIONS)
    @test over_v.voltage_violation > GLOBAL_OPTIMALITY_LIMIT_TOL_V
    @test over_v.dispatch_violation <= GLOBAL_OPTIMALITY_LIMIT_TOL_W
    # g3 absorbing 80 kvar is outside its q_min of -60 kvar by 20 kvar.
    over_q = HandOPF.checked_point(case, merge(base, Dict("g3" => [(324.9917, -80.0)])),
                                   Ipopt.Optimizer; options=GO_PF_OPTIONS)
    @test over_q.dispatch_violation ≈ 20_000.0 atol=GLOBAL_OPTIMALITY_LIMIT_TOL_W
end
