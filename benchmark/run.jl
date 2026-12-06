# Check the benchmark cases against the recorded baseline, and optionally time
# them.
#
#     julia --project=benchmark benchmark/run.jl              # behavior check
#     julia --project=benchmark benchmark/run.jl --time       # also time every stage
#     julia --project=benchmark benchmark/run.jl --time --save new.json
#     julia --project=benchmark benchmark/run.jl --time --against old.json
#     julia --project=benchmark benchmark/run.jl --update     # rewrite the baseline
#
# The behavior check compares machine-independent metrics (model size,
# iteration count, optimum) with benchmark/baseline.toml and exits with status
# 1 on a departure. Timings are machine-dependent: compare two runs made on the
# same machine with --save and --against. See benchmark/README.md.

include(joinpath(@__DIR__, "metrics.jl"))
using .BenchmarkMetrics
import TOML, Dates
using BMOPFTools, JuMP, Ipopt

function environment()
    Dict{String,Any}(
        "recorded" => string(Dates.today()),
        "julia" => string(VERSION),
        "machine" => string(Sys.MACHINE),
        "bmopftools" => string(pkgversion(BMOPFTools)),
        "jump" => string(pkgversion(JuMP)),
        "ipopt" => string(pkgversion(Ipopt)),
    )
end

function measure_all()
    Dict{String,Any}(string(name) => case_metrics(n) for (name, n) in pairs(CASE_SIZES))
end

function write_baseline(metrics)
    open(BASELINE_PATH, "w") do io
        println(io, "# Recorded behavior of the benchmark cases. Written by")
        println(io, "# `julia --project=benchmark benchmark/run.jl --update`; do not edit by hand.")
        println(io, "# Structural quantities must match exactly. The iteration count may rise to")
        println(io, "# 1.5 times the recorded value plus 5 before the check fails, because it")
        println(io, "# depends on the solver build; see benchmark/README.md.")
        println(io)
        TOML.print(io, Dict{String,Any}("environment" => environment(), "case" => metrics);
                   sorted=true)
    end
end

# BenchmarkTools and the suite are loaded only when timings are asked for, so
# the behavior check stays quick and needs nothing beyond the solver.
if "--time" in ARGS
    include(joinpath(@__DIR__, "benchmarks.jl"))

    function time_all()
        results = Dict{String,Any}()
        for case in string.(keys(CASE_SIZES)), stage in sort!(collect(keys(SUITE[case])))
            trial = BenchmarkTools.run(SUITE[case][stage]; seconds=5, samples=20, evals=1)
            estimate = BenchmarkTools.median(trial)
            results["$case/$stage"] = Dict{String,Any}(
                "median_ms" => estimate.time / 1e6,
                "allocations" => estimate.allocs,
                "memory_mb" => estimate.memory / 2.0^20)
        end
        results
    end
end

function print_timings(results, reference)
    println()
    println(rpad("stage", 28), lpad("median ms", 12), lpad("allocs", 12), lpad("MiB", 10),
            reference === nothing ? "" : lpad("vs reference", 14))
    for key in sort!(collect(keys(results)))
        r = results[key]
        ratio = ""
        if reference !== nothing && haskey(reference, key)
            ratio = lpad(string(round(r["median_ms"] / reference[key]["median_ms"]; digits=2), "x"), 14)
        end
        println(rpad(key, 28), lpad(string(round(r["median_ms"]; digits=2)), 12),
                lpad(string(r["allocations"]), 12),
                lpad(string(round(r["memory_mb"]; digits=1)), 10), ratio)
    end
end

function main(args)
    option(name) = (i = findfirst(==(name), args); i === nothing ? nothing : args[i + 1])
    metrics = measure_all()
    if "--update" in args
        write_baseline(metrics)
        println("Wrote ", BASELINE_PATH)
        return 0
    end
    recorded = load_baseline()["case"]
    failures = 0
    for case in string.(keys(CASE_SIZES))
        problems = compare_metrics(metrics[case], recorded[case])
        println(rpad(case, 8), isempty(problems) ? "matches the baseline" : "DEPARTS from the baseline")
        foreach(p -> println("         ", p), problems)
        failures += length(problems)
    end
    if "--time" in args
        results = time_all()
        reference = option("--against")
        reference === nothing || (reference = TOML.parsefile(reference)["timing"])
        print_timings(results, reference)
        save = option("--save")
        if save !== nothing
            open(save, "w") do io
                TOML.print(io, Dict{String,Any}("environment" => environment(),
                                                "timing" => results); sorted=true)
            end
            println("\nSaved timings to ", save)
        end
    end
    failures == 0 ? 0 : 1
end

if abspath(PROGRAM_FILE) == @__FILE__
    exit(main(ARGS))
end
