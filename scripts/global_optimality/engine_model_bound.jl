# Gurobi's global bound on the engine's own OPF model of an ENWL feeder
# (issue #590). Needs a Gurobi license; not run in CI.
#
#   julia --project=scripts/global_optimality -e 'using Pkg; Pkg.instantiate()'
#   ENWL_DIR=~/path/to/ENWLbenchmark/reduced \
#   julia --project=scripts/global_optimality --startup-file=no \
#         scripts/global_optimality/engine_model_bound.jl FEEDER SCENARIO [TIME_LIMIT_S]
#
# It answers one question for a feeder on which `bound_opf_global_optimum`
# reports negative curvature: is the local solver's point nevertheless
# globally optimal? Unlike certify_global_optimality.jl, the model is not
# independent of the engine: the JuMP model that Ipopt solved is handed to
# Gurobi's spatial branch and bound (`NonConvex = 2`) unchanged, apart from
# variable bounds. Gurobi needs finite bounds on the variables of bilinear
# terms, so every variable gets the box the package derives from the stored
# rows (`_qcqp_box`, an internal function); those bounds hold at every
# feasible point, so they do not change the feasible set.
#
# Scenario, objective and Ipopt options are those of
# scripts/global_bound/benchmark_enwl.jl. Gurobi: MIPGap 1e-6,
# FeasibilityTol 1e-9, 8 threads, started from Ipopt's point. Its bound holds
# for the model with each constraint relaxed by the feasibility tolerance.

include(joinpath(@__DIR__, "..", "global_bound", "benchmark_enwl.jl"))
using Gurobi

function engine_model_bound(feeder, scenario, time_limit)
    ext = Base.get_extension(BMOPFTools, :BMOPFOpfExt)
    dir = get(ENV, "ENWL_DIR", joinpath(homedir(),
        "Documents/GitHub/BMOPFDraftData/benchmarks/ENWLbenchmark/reduced"))
    net = scenario!(parse_bmopf(joinpath(dir, feeder * ".json")), scenario)
    ctx = build_opf_model(net; optimizer=Ipopt.Optimizer, model_hook! = import_objective!)
    model = opf_model(ctx)
    for (k, v) in IPOPT_OPTIONS
        set_attribute(model, k, v)
    end
    optimize_opf!(ctx)
    local_objective = objective_value(model)
    b = BMOPFTools.bound_opf_global_optimum(ctx)
    @printf("%s %s: %d variables\n", feeder, scenario, num_variables(model))
    @printf("  Ipopt objective           %.12g (%s)\n", local_objective, termination_status(model))
    @printf("  lower-bound estimate      %.12g (gap %.3g, relative gap %.3g, λ_min %.3g)\n",
            b.lower_bound, b.candidate_gap, something(b.candidate_gap_relative, NaN),
            b.min_reduced_eigenvalue)

    snap = ext._qcqp_snapshot(ctx)
    box = ext._qcqp_box(snap)
    start = Dict(v => value(v) for v in all_variables(model))
    unboxed = 0
    for (j, v) in enumerate(snap.variables)
        is_fixed(v) && continue
        (isfinite(box.lo[j]) && isfinite(box.hi[j])) || (unboxed += 1)
        isfinite(box.lo[j]) && !(has_lower_bound(v) && lower_bound(v) >= box.lo[j]) &&
            set_lower_bound(v, box.lo[j])
        isfinite(box.hi[j]) && !(has_upper_bound(v) && upper_bound(v) <= box.hi[j]) &&
            set_upper_bound(v, box.hi[j])
    end
    @printf("  variables without a finite box: %d\n", unboxed)

    set_optimizer(model, Gurobi.Optimizer)
    set_silent(model)
    for (k, v) in ("NonConvex" => 2, "TimeLimit" => time_limit, "MIPGap" => 1e-6,
                   "FeasibilityTol" => 1e-9, "Threads" => 8)
        set_attribute(model, k, v)
    end
    for (v, x) in start
        set_start_value(v, x)
    end
    optimize!(model)
    bound = objective_bound(model)
    @printf("  Gurobi status             %s after %.0f s\n", termination_status(model), solve_time(model))
    has_values(model) && @printf("  Gurobi best objective     %.12g\n", objective_value(model))
    @printf("  Gurobi global bound       %.12g\n", bound)
    @printf("  (Ipopt objective − Gurobi bound) / max(|objective|, |bound|) = %.3g\n",
            something(BMOPFTools._global_gap_relative(local_objective - bound, local_objective, bound;
                                                      atol=BMOPFTools.GLOBAL_GAP_ATOL), NaN))
end

if abspath(PROGRAM_FILE) == @__FILE__()
    length(ARGS) >= 2 || error("usage: engine_model_bound.jl FEEDER SCENARIO [TIME_LIMIT_S]")
    engine_model_bound(ARGS[1], ARGS[2], length(ARGS) >= 3 ? parse(Float64, ARGS[3]) : 600.0)
end
