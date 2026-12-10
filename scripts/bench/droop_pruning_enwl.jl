# Droop-pruning benchmark on the ENWL snapshots with statutory voltage limits.
#
# Each snapshot is loaded, given the Australian statutory window on every bus
# that is not a source bus (230 V +10 % / -6 %: 216.2–253 V, on the
# phase-to-neutral limits `vpn_min`/`vpn_max` for a phase-to-neutral droop
# reference, or on `v_min`/`v_max` for a phase-to-ground one), and solved with
# and without `droop_pruning` under each smooth encoding. The modified case
# lives only in memory; the input files are not changed.
#
# For each run it records the termination status, objective, Ipopt solve time
# and barrier iterations, and for each case the structural counts: knots kept
# and pruned, caps written as rows, and the complementarity pairs an exact
# encoding would need with and without pruning (counted on a model without an
# optimizer, so no complementarity solver is needed).
#
#     julia --project=<env with JuMP, Ipopt> --startup-file=no \
#         scripts/bench/droop_pruning_enwl.jl DATA_DIR --out results.jsonl \
#         [--feeders 30bus_LN,538bus_LG] [--encodings softplus,cubic_spline] \
#         [--repeats 1] [--limit N]
#     julia ... scripts/bench/droop_pruning_enwl.jl --summarize results.jsonl
#
# DATA_DIR holds one folder per feeder (30bus_LN, ...) with
# `<feeder>_tNN_HHMM.bmopf.json` files, as in BMOPFDraftData's
# benchmarks/ENWLsnapshots. Times are the minimum of `--repeats` solves after
# one warm-up solve of the same case and arm.

using BMOPFTools, JuMP, Ipopt, JSON3, Statistics

const STATUTORY = (216.2, 253.0)
const SOLVER = ("tol" => 1e-8, "max_iter" => 3000, "print_level" => 0)

function with_statutory_limits!(net)
    sources = Set(String(vs["bus"]) for vs in values(get(net, "voltage_source", Dict())))
    refs = Set{String}()
    for p in values(get(net, "control_profile", Dict())), law in ("volt_var", "volt_watt")
        haskey(p, law) && push!(refs, uppercase(String(get(p[law], "voltage_reference", "PN_PER_PHASE"))))
    end
    pg = any(startswith(r, "PG") for r in refs)
    pn = any(startswith(r, "PN") for r in refs)
    for (id, bus) in net["bus"]
        id in sources && continue
        # One entry per phase terminal (the neutral is not a phase).
        neutral = BMOPFTools._neutral_terminal(bus)
        n = count(t -> t != neutral, bus["terminal_names"])
        pn && (bus["vpn_min"] = fill(STATUTORY[1], n); bus["vpn_max"] = fill(STATUTORY[2], n))
        pg && (bus["v_min"] = fill(STATUTORY[1], n); bus["v_max"] = fill(STATUTORY[2], n))
    end
    return net
end

quiet(f) = Base.CoreLogging.with_logger(f, Base.CoreLogging.NullLogger())

function structure(net)
    counts(prune) = quiet() do
        ctx = build_opf_model(net; model=JuMP.Model(), kcl_guard=false,
                              droop_encoding=:complementarity, droop_pruning=prune)
        opf_research_provenance(ctx)["smoothing"]
    end
    full, pruned = counts(false), counts(true)
    c = pruned["droop_compilation"]
    return Dict("pairs_full" => full["complementarity_pairs"],
                "pairs_pruned" => pruned["complementarity_pairs"],
                "laws" => c["laws"], "knots_kept" => c["knots_kept"],
                "knots_pruned" => c["knots_pruned"], "caps_as_rows" => c["laws_as_linear_rows"])
end

function solve_arm(net, encoding, prune, repeats)
    run() = solve_opf(net; droop_encoding=encoding, droop_pruning=prune, solver_options=SOLVER)
    r = run()                                            # warm-up, and the reported result
    times = Float64[]; iters = 0
    for _ in 1:repeats
        rr = run()
        push!(times, rr["opt_profile"]["solve_time_s"]); iters = rr["opt_profile"]["barrier_iterations"]
    end
    return Dict("status" => string(r["termination_status"]), "objective" => r["objective"],
                "solve_time_s" => minimum(times), "iterations" => iters)
end

function run_bench(data, out; feeders, encodings, repeats, limit)
    open(out, "w") do io
        for feeder in feeders
            dir = joinpath(data, feeder)
            files = sort(filter(f -> endswith(f, ".bmopf.json"), readdir(dir)))
            limit === nothing || (files = files[1:min(limit, end)])
            for f in files
                case = replace(f, ".bmopf.json" => "")
                net = with_statutory_limits!(parse_bmopf(joinpath(dir, f)))
                row = Dict{String,Any}("feeder" => feeder, "case" => case,
                                       "structure" => structure(net), "arms" => Dict{String,Any}())
                for enc in encodings, prune in (false, true)
                    arm = "$(enc)_$(prune ? "pruned" : "full")"
                    row["arms"][arm] = try
                        solve_arm(net, enc, prune, repeats)
                    catch err
                        Dict("status" => "ERROR", "error" => sprint(showerror, err))
                    end
                end
                println(io, JSON3.write(row)); flush(io)
                println(case, " ", Dict(k => v["status"] for (k, v) in row["arms"]))
            end
        end
    end
end

geomean(x) = isempty(x) ? NaN : exp(mean(log.(x)))
solved(a) = a["status"] in ("LOCALLY_SOLVED", "OPTIMAL")

function summarize(path)
    rows = [JSON3.read(l, Dict{String,Any}) for l in eachline(path) if !isempty(strip(l))]
    encodings = sort(unique(first(rsplit(k, "_"; limit=2)) for r in rows for k in keys(r["arms"])))
    println("| feeder | encoding | solved full / pruned | time ratio (geomean) | iteration ratio (geomean) | max abs Δobjective | pairs full → pruned | knots kept / pruned |")
    println("|---|---|---|---|---|---|---|---|")
    for feeder in sort(unique(r["feeder"] for r in rows)), enc in encodings
        fr = [r for r in rows if r["feeder"] == feeder]
        nf = count(r -> solved(r["arms"]["$(enc)_full"]), fr)
        np = count(r -> solved(r["arms"]["$(enc)_pruned"]), fr)
        both = [r for r in fr if solved(r["arms"]["$(enc)_full"]) && solved(r["arms"]["$(enc)_pruned"])]
        tr = [r["arms"]["$(enc)_pruned"]["solve_time_s"] / r["arms"]["$(enc)_full"]["solve_time_s"] for r in both]
        ir = [max(r["arms"]["$(enc)_pruned"]["iterations"], 1) / max(r["arms"]["$(enc)_full"]["iterations"], 1) for r in both]
        dobj = isempty(both) ? NaN : maximum(abs(r["arms"]["$(enc)_pruned"]["objective"] - r["arms"]["$(enc)_full"]["objective"]) for r in both)
        s = fr[1]["structure"]
        println("| $feeder | $enc | $nf / $np of $(length(fr)) | $(round(geomean(tr); digits=3)) | $(round(geomean(ir); digits=3)) | $(round(dobj; sigdigits=3)) | $(s["pairs_full"]) → $(s["pairs_pruned"]) | $(s["knots_kept"]) / $(s["knots_pruned"]) |")
    end
end

function main(args)
    if !isempty(args) && args[1] == "--summarize"
        return summarize(args[2])
    end
    data = args[1]
    opt(name, default) = (i = findfirst(==(name), args); i === nothing ? default : args[i+1])
    feeders = split(opt("--feeders", "30bus_LN,30bus_LG,99bus_LN,99bus_LG,538bus_LN,538bus_LG"), ",")
    encodings = Symbol.(split(opt("--encodings", "softplus,quadratic_spline,cubic_spline"), ","))
    limit = opt("--limit", nothing); limit === nothing || (limit = parse(Int, limit))
    run_bench(data, opt("--out", "droop_pruning_enwl.jsonl"); feeders=String.(feeders),
              encodings, repeats=parse(Int, opt("--repeats", "1")), limit)
end

main(ARGS)
