# Profiler scaling benchmark.
#
# Times parse_bmopf, analyze and (optionally) render_json, ybus_passive and
# simplify_network on BMOPF cases and on synthetic feeders, and records a
# canonical hash of each case's findings and analysis results. Two runs on
# the same inputs (for example before and after a performance change) can be
# compared for identical outputs with --compare.
#
#     julia --project=. --startup-file=no scripts/bench/profile_scaling.jl \
#         [--out results.jsonl] [--stages analyze,render,ybus,simplify] \
#         [--synthetic 100,200,400] [--allow-unrecognized-schema] \
#         [--compare baseline.jsonl] [CASE_OR_DIR ...]
#
# A directory argument is searched for *.json files. Cases are run smallest
# first so a slow case does not hide the faster ones. --allow-unrecognized-schema
# drops `meta.$schema` in memory when the parser refuses an unknown spec URI
# (for example the PowerIO 0.2.0 proposal URI); such runs are marked
# `schema_stripped` and say nothing about whether that spec is supported.
#
# The synthetic generator is `test/synthetic_feeder.jl`.

using BMOPFTools, JSON3, Dates, SHA

const B = BMOPFTools
include(joinpath(pkgdir(BMOPFTools), "test", "synthetic_feeder.jl"))

function parse_args(args)
    opts = Dict{String,Any}("out" => nothing, "stages" => Set(["analyze"]),
        "synthetic" => Int[], "allow_schema" => false, "compare" => nothing, "cases" => String[])
    i = 1
    while i <= length(args)
        a = args[i]
        if a == "--out"
            opts["out"] = args[i += 1]
        elseif a == "--stages"
            opts["stages"] = Set(split(args[i += 1], ","))
        elseif a == "--synthetic"
            opts["synthetic"] = parse.(Int, split(args[i += 1], ","))
        elseif a == "--allow-unrecognized-schema"
            opts["allow_schema"] = true
        elseif a == "--compare"
            opts["compare"] = args[i += 1]
        elseif startswith(a, "--")
            error("unknown option $a")
        elseif isdir(a)
            append!(opts["cases"], [joinpath(r, f) for (r, _, fs) in walkdir(a) for f in fs if endswith(f, ".json")])
        else
            push!(opts["cases"], a)
        end
        i += 1
    end
    sort!(unique!(opts["cases"]), by=filesize)
    opts
end

# Key-sorted, type-stable serialization so equal results hash equally across
# processes regardless of Dict iteration order.
canonical(x::AbstractDict) = "{" * join((canonical(string(k)) * ":" * canonical(x[k])
    for k in sort!(collect(keys(x)), by=string)), ",") * "}"
canonical(x::Union{AbstractVector,Tuple}) = "[" * join((canonical(v) for v in x), ",") * "]"
canonical(x::AbstractSet) = canonical(sort!(collect(x), by=canonical))
canonical(x::AbstractFloat) = isfinite(x) ? repr(Float64(x)) : "\"$(x)\""
canonical(x::Union{AbstractString,Symbol,Char}) = JSON3.write(string(x))
canonical(x::Union{Integer,Bool,Nothing}) = JSON3.write(x)
canonical(x) = JSON3.write(string(x))

# Hash the bytes, not the String: SHA.jl on a String is quadratic in its length
# (each block's alias check hashes the whole string), which stalls on a
# multi-megabyte results dict.
digest(s) = bytes2hex(sha256(Vector{UInt8}(s)))[1:16]
finding_key(f) = (string(f.severity), f.code, string(f.component_type), string(f.component_id))

function load_case(path, allow_schema)
    try
        return parse_bmopf(path), false
    catch e
        (allow_schema && occursin("unrecognized BMOPF spec URI", sprint(showerror, e))) || rethrow()
        raw = JSON3.read(read(path, String), Dict{String,Any})
        delete!(get(raw, "meta", Dict{String,Any}()), "\$schema")
        return parse_bmopf(JSON3.write(raw); from_string=true), true
    end
end

function timed(f)
    GC.gc()
    s = @timed f()
    s.value, Dict("s" => s.time, "gb" => s.bytes / 1e9)
end

function run_case(name, loader, stages)
    rec = Dict{String,Any}("case" => name, "started" => string(now()))
    try
        (net, stripped), rec["parse"] = timed(loader)
        stripped && (rec["schema_stripped"] = true)
        rec["n_bus"] = length(get(net, "bus", Dict()))
        rec["n_transformer"] = sum((length(v) for v in values(get(net, "transformer", Dict())) if v isa AbstractDict); init=0)
        if "analyze" in stages
            report, rec["analyze"] = timed(() -> analyze(net))
            keys_ = sort!([finding_key(f) for f in report.findings])
            rec["n_findings"] = length(keys_)
            rec["findings_hash"] = digest(canonical(keys_))
            results = Dict(string(k) => v for (k, v) in report.results)
            rec["results_hash"] = digest(canonical(results))
            if "render" in stages
                json, rec["render_json"] = timed(() -> sprint(io -> B.render_json(report, io)))
                rec["render_json"]["mb"] = sizeof(json) / 1e6
            end
        end
        "ybus" in stages && ((_, rec["ybus"]) = timed(() -> ybus_passive(net)))
        "simplify" in stages && ((_, rec["simplify"]) = timed(() -> simplify_network(net)))
        rec["ok"] = true
    catch e
        rec["ok"] = false
        rec["error"] = first(sprint(showerror, e), 2000)
    end
    rec["maxrss_gb"] = Sys.maxrss() / 1e9
    rec
end

fmt(x) = x === nothing ? "-" : string(round(x, digits=1))
function print_row(io, r)
    g(k, f="s") = haskey(r, k) ? r[k][f] : nothing
    println(io, rpad(first(r["case"], 40), 41), lpad(get(r, "n_bus", 0), 7), lpad(get(r, "n_transformer", 0), 6),
        lpad(fmt(g("parse")), 7), lpad(fmt(g("analyze")), 8), lpad(fmt(g("analyze", "gb")), 8),
        lpad(fmt(g("render_json")), 7), lpad(fmt(g("simplify")), 8), lpad(fmt(g("ybus")), 7), "  ",
        get(r, "ok", false) ? get(r, "findings_hash", "") * "/" * get(r, "results_hash", "") :
        "ERROR " * first(replace(get(r, "error", ""), '\n' => ' '), 80))
end

function main(args)
    opts = parse_args(args)
    stages = opts["stages"]
    # Compile on a small synthetic case so the first real case is not charged for it.
    run_case("warmup", () -> (B._normalize_bmopf!(synthetic_feeder(5)), false), stages)
    println(rpad("case", 41), lpad("buses", 7), lpad("xfmr", 6), lpad("parse", 7), lpad("analyze", 8),
        lpad("GB", 8), lpad("json", 7), lpad("simplify", 8), lpad("ybus", 7), "  findings/results hash")
    records = Dict{String,Any}[]
    jobs = vcat([("synthetic_$n", () -> (B._normalize_bmopf!(synthetic_feeder(n)), false)) for n in opts["synthetic"]],
        [(c, () -> load_case(c, opts["allow_schema"])) for c in opts["cases"]])
    for (name, loader) in jobs
        r = run_case(name, loader, stages)
        push!(records, r)
        print_row(stdout, r)
        opts["out"] === nothing || open(io -> println(io, JSON3.write(r)), opts["out"], "a")
    end
    if opts["compare"] !== nothing
        base = Dict(r["case"] => r for r in (JSON3.read(l, Dict{String,Any}) for l in eachline(opts["compare"])))
        mismatches = 0
        println("\ncomparison against ", opts["compare"])
        for r in records
            b = get(base, r["case"], nothing)
            b === nothing && continue
            same = all(get(r, k, nothing) == get(b, k, nothing) for k in ("findings_hash", "results_hash"))
            same || (mismatches += 1)
            speed = haskey(r, "analyze") && haskey(b, "analyze") ? b["analyze"]["s"] / r["analyze"]["s"] : NaN
            println(rpad(first(r["case"], 40), 41), same ? "identical" : "DIFFERENT", "  analyze speedup ×", round(speed, digits=2))
        end
        mismatches == 0 || exit(1)
    end
end

main(ARGS)
