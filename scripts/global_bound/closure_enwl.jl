# Closure-rate study for the OPF global lower bound (issue #590). Not run in CI.
#
#   ENWL_DIR=~/path/to/ENWLbenchmark/reduced \
#   julia --project=scripts --startup-file=no scripts/global_bound/closure_enwl.jl \
#         --out closure.tsv [--full-space auto|always|never] [--tol T] [feeder ...]
#   julia --project=scripts --startup-file=no scripts/global_bound/closure_enwl.jl \
#         --summarize closure.tsv [more.tsv ...]
#
# For every feeder (default: every `*.json` in ENWL_DIR), both scenarios of
# benchmark_enwl.jl (`base`, `der2`) and Ipopt tolerances 1e-6 and 1e-10, it
# solves the OPF, calls `bound_opf_global_optimum` with its defaults
# (method = :estimate) and appends one tab-separated row to `--out`.
# `--full-space always` runs the penalty route on these feeders, which are
# below `dense_limit`; `--tol` keeps one of the two tolerances. The
# scenario settings, the import objective and the other Ipopt options are
# those of benchmark_enwl.jl, which this file includes.
#
# Feeder lists can be split over several processes with separate `--out`
# files; `--summarize` reads any number of them and prints the Markdown tables
# of the tech note (docs/src/global_bound_method.md, "Closure on ENWL
# feeders"). Timings from concurrent processes compete for the linear-algebra
# threads and are not performance measurements; use benchmark_enwl.jl for those.
#
# Columns: feeder, scenario, tol, variables, NLP status, bound status, lower
# bound, candidate objective, relative gap, smallest reduced eigenvalue,
# largest normalized candidate violation, bound source, Finding codes,
# complementarity, reduced gradient and curvature, NLP seconds, bound seconds,
# then the shares of the negative curvature by row name (`name=share;...`).

include(joinpath(@__DIR__, "benchmark_enwl.jl"))

const TOLS = (1e-6, 1e-10)
const COLUMNS = ["feeder", "scenario", "tol", "variables", "nlp", "status", "lower_bound",
    "objective", "gap_rel", "lambda_min", "violation", "source", "findings",
    "complementarity", "gradient_curvature", "t_nlp", "t_bound", "curvature_sources"]

cell(x) = x === nothing ? "NA" : replace(string(x), r"[\t\n]" => " ")

function closure_case(path, scenario, tol; full_space=:auto)
    net = scenario!(parse_bmopf(path), scenario)
    t_nlp = @elapsed begin
        ctx = build_opf_model(net; optimizer=Ipopt.Optimizer, model_hook! = import_objective!)
        for (k, v) in IPOPT_OPTIONS
            set_attribute(opf_model(ctx), k, k in ("tol", "constr_viol_tol") ? tol : v)
        end
        optimize_opf!(ctx)
    end
    t_bound = @elapsed b = BMOPFTools.bound_opf_global_optimum(ctx; full_space)
    d = b.diagnostics
    viol = get(d, "max_candidate_violation", nothing)
    src = get(d, "negative_curvature_sources", Dict{String,Float64}())
    return [replace(basename(path), ".json" => ""), scenario, tol,
        num_variables(opf_model(ctx)), termination_status(opf_model(ctx)), b.status,
        b.lower_bound, b.candidate_objective,
        # Relative to |f|, as in Section 10 of the tech note; the package's
        # `candidate_gap_relative` divides by the larger of |f| and |LB|.
        b.candidate_gap === nothing || iszero(b.candidate_objective) ? nothing :
            b.candidate_gap / abs(b.candidate_objective),
        b.min_reduced_eigenvalue, viol === nothing ? nothing : viol["normalized"],
        get(d, "bound_source", nothing), join(unique(f.code for f in b.findings), ","),
        get(b.terms, "complementarity", nothing),
        get(b.terms, "reduced_gradient_and_curvature", nothing), t_nlp, t_bound,
        join(("$k=$v" for (k, v) in sort(collect(src); by=last)), ";")]
end

function run_study(out, feeders; full_space=:auto, tols=TOLS)
    dir = get(ENV, "ENWL_DIR", joinpath(homedir(),
        "Documents/GitHub/BMOPFDraftData/benchmarks/ENWLbenchmark/reduced"))
    isempty(feeders) && (feeders = sort(filter(endswith(".json"), readdir(dir))))
    open(out, "a") do io
        for f in feeders, s in ("base", "der2"), tol in tols
            path = isfile(f) ? f : joinpath(dir, endswith(f, ".json") ? f : f * ".json")
            row = try
                closure_case(path, s, tol; full_space)
            catch err
                [basename(f), s, tol, "error: " * sprint(showerror, err)[1:min(end, 200)]]
            end
            println(io, join(cell.(row), "\t"))
            flush(io)
        end
    end
end

num(x) = something(tryparse(Float64, x), NaN)
quantile_sorted(v, q) = v[clamp(ceil(Int, q * length(v)), 1, length(v))]

function summarize(files)
    rows = [Dict(zip(COLUMNS, split(l, '\t'))) for f in files for l in eachline(f)]
    bad = filter(r -> !haskey(r, "gap_rel"), rows)
    isempty(bad) || println("rows with errors: ", length(bad))
    rows = filter(r -> haskey(r, "gap_rel"), rows)
    nv = [parse(Int, r["variables"]) for r in rows]
    println(length(rows), " solves, ", length(unique(r["feeder"] for r in rows)),
            " feeders, ", minimum(nv), "–", maximum(nv), " variables\n")
    println("| Ipopt `tol` | scenario | solves | locally solved | median gap | gap ≤ 1e-6 | gap ≤ 1e-4 | gap ≤ 1e-2 | negative curvature |")
    println("|---|---|---|---|---|---|---|---|---|")
    for tol in TOLS, s in ("base", "der2")
        S = filter(r -> num(r["tol"]) == tol && r["scenario"] == s, rows)
        isempty(S) && continue
        g = sort([num(r["gap_rel"]) for r in S])
        neg = count(r -> occursin("NEGATIVE_CURVATURE", r["findings"]), S)
        println("| ", join([tol, s, length(S), count(r -> r["nlp"] == "LOCALLY_SOLVED", S),
            @sprintf("%.2g", quantile_sorted(g, 0.5)), count(<=(1e-6), g), count(<=(1e-4), g),
            count(<=(1e-2), g), neg], " | "), " |")
    end
    # Gap by curvature, and the rows that carry the negative curvature.
    for tol in TOLS
        S = filter(r -> num(r["tol"]) == tol, rows)
        for (label, pick) in (("without", false), ("with", true))
            g = sort([num(r["gap_rel"]) for r in S
                      if occursin("NEGATIVE_CURVATURE", r["findings"]) == pick])
            isempty(g) && continue
            @printf("\ntol %g, %s negative curvature: %d solves, gap min %.2g, median %.2g, max %.2g",
                    tol, label, length(g), g[1], quantile_sorted(g, 0.5), g[end])
        end
    end
    println("\n\n| share of the negative curvature | median | minimum |")
    println("|---|---|---|")
    S = filter(r -> num(r["tol"]) == minimum(TOLS) && occursin("NEGATIVE_CURVATURE", r["findings"]) &&
                    r["nlp"] == "LOCALLY_SOLVED" && !isempty(r["curvature_sources"]), rows)
    shares = Dict{String,Vector{Float64}}()
    for r in S
        src = Dict(String(a) => parse(Float64, b) for (a, b) in
                   (split(kv, '=') for kv in split(r["curvature_sources"], ';'; keepempty=false)))
        negsum = sum((v for v in values(src) if v < 0); init=0.0)
        fam = Dict{String,Float64}()
        for (k, v) in src
            v < 0 || continue
            key = replace(k, r"_(real|imag)$" => "")
            fam[key] = get(fam, key, 0.0) + v / negsum
        end
        for k in union(keys(fam), keys(shares))
            push!(get!(shares, k, zeros(0)), get(fam, k, 0.0))
        end
    end
    for (k, v) in sort(collect(shares); by=x -> -sum(x[2]))
        w = sort(vcat(v, zeros(length(S) - length(v))))
        @printf("| `%s` | %.3f | %.3f |\n", k, quantile_sorted(w, 0.5), w[1])
    end
    println("\n(", length(S), " locally solved cases with negative curvature and a basis elimination at tol ", minimum(TOLS), ")")
    nlp(tol) = Dict((r["feeder"], r["scenario"]) => num(r["t_nlp"]) for r in rows if num(r["tol"]) == tol)
    tight, loose = nlp(1e-10), nlp(1e-6)
    t = sort([tight[k] / loose[k] for k in keys(tight) if haskey(loose, k)])
    isempty(t) || @printf("NLP time at tol 1e-10 over tol 1e-6: median %.2f, 90th percentile %.2f (concurrent runs)\n",
                          quantile_sorted(t, 0.5), quantile_sorted(t, 0.9))
end

function closure_main(args)
    if !isempty(args) && args[1] == "--summarize"
        return summarize(args[2:end])
    end
    usage = "usage: --out FILE [--full-space MODE] [--tol T] [feeder ...] | --summarize FILE ..."
    (length(args) >= 2 && args[1] == "--out") || error(usage)
    full_space, tols, feeders = :auto, TOLS, String[]
    i = 3
    while i <= length(args)
        if args[i] in ("--full-space", "--tol")
            i < length(args) || error(usage)
            args[i] == "--full-space" ? (full_space = Symbol(args[i + 1])) :
                                        (tols = (parse(Float64, args[i + 1]),))
            i += 2
        else
            push!(feeders, args[i]); i += 1
        end
    end
    run_study(args[2], feeders; full_space, tols)
end

abspath(PROGRAM_FILE) == @__FILE__() && closure_main(ARGS)
