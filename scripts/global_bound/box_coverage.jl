# Box coverage for the OPF global lower bound (issue #590, PR 1).
#
#   julia --project=scripts --startup-file=no scripts/global_bound/box_coverage.jl \
#         [--per-unit] case.json ...
#
# For each case: solve the default OPF with Ipopt through the staged API, take
# the QCQP snapshot of the finalized model and report which variables have a
# finite box that holds for EVERY feasible point (explicit bounds, exact
# quadratic-form implications, affine propagation), the proposed
# basic/nonbasic split of the affine equalities, and what stays unboxed. A
# lower bound in the later PRs needs every nonbasic coordinate boxed.
#
# ENWL feeders are not in the repository; pass their paths, e.g.
# $ENWL_DIR/Network_14_Feeder_1.json. Without arguments, the script runs the
# in-repository global-optimality cases.
#
# Uses internal extension functions; the output is a measurement, not an API.

using BMOPFTools, JuMP, Ipopt

const X = Base.get_extension(BMOPFTools, :BMOPFOpfExt)

function coverage(path; per_unit)
    net = parse_bmopf(path)
    t_nlp = @elapsed begin
        ctx = build_opf_model(net; optimizer=Ipopt.Optimizer, per_unit=per_unit)
        set_silent(opf_model(ctx))
        optimize_opf!(ctx)
    end
    t_snap = @elapsed snap = X._qcqp_snapshot(ctx)
    t_box = @elapsed box = X._qcqp_box(snap)
    t_cov = @elapsed cov = X._qcqp_coverage(snap; box=box)
    return (; net, cov, status=termination_status(opf_model(ctx)),
            t_nlp, t_snap, t_box, t_cov)
end

function report(path, r)
    c = r.cov
    println("## ", basename(path), "  (", r.status, ")")
    println()
    println("| quantity | value |")
    println("|---|---|")
    for k in ("n_variables", "rows_by_kind", "refusals", "explicitly_boxed", "boxed",
              "half_boxed", "unboxed", "unboxed_by_family", "derived_forms",
              "quadratic_box_rows", "propagation_sweeps", "equality_rows", "rank",
              "nullity", "eliminated_slacks", "unboxed_nonbasic", "unboxed_nonbasic_by_family",
              "unavoidable_unboxed", "radius", "unboxed_nonbasic_examples")
        println("| ", k, " | ", c[k], " |")
    end
    println("| time NLP / snapshot / box / coverage (s) | ",
            join(round.((r.t_nlp, r.t_snap, r.t_box, r.t_cov); sigdigits=3), " / "), " |")
    println()
end

function main(args)
    per_unit = "--per-unit" in args
    paths = filter(a -> !startswith(a, "--"), args)
    if isempty(paths)
        dir = joinpath(@__DIR__, "..", "..", "test", "data", "global_optimality")
        paths = [joinpath(dir, f) for f in readdir(dir) if endswith(f, ".json")]
    end
    println("# Box coverage (", per_unit ? "per unit" : "SI", ")\n")
    for p in paths
        report(p, coverage(p; per_unit))
    end
end

main(ARGS)
