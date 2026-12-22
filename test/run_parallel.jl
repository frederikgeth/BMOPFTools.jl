# Run the whole test suite in several Julia processes on one machine.
#
#     julia --project=test --startup-file=no test/run_parallel.jl [N]
#     julia --project=test --startup-file=no test/run_parallel.jl [N] --update-times
#     BMOPF_TEST_PROCESSES=N  (with test/runtests.jl or Pkg.test)
#
# Most of the suite's time is compilation in one thread, so several processes
# finish sooner although each compiles some of the same code. Every process
# needs about 3.5 GB of memory. The default is N = 3.
#
# Nothing is listed twice: the units (included test files, and test sets of
# `runtests.jl` that include no file) are read from `runtests.jl`, and each
# process evaluates its share through `run_selected.jl`, as
# `run_selected.jl --exact` would. A new test file therefore needs no entry
# here. Units are assigned by the times recorded in `test_unit_seconds.toml`;
# a missing or outdated time only makes the shares less even.
#
# Each process reports when a unit starts and ends. The run fails if a process
# fails, if a unit ran in no process or more than once, or, with
# BMOPF_REQUIRE_TEST_DEPS=true, if a unit was skipped that is not listed in
# OPTIONAL_UNITS.

isdefined(Main, :SelectiveRun) || include("run_selected.jl")

module ParallelRun

using ..SelectiveRun: SelectiveRun
import TOML

const TIMES_FILE = joinpath(@__DIR__, "test_unit_seconds.toml")
const DEFAULT_PROCESSES = 3
# Seconds assumed for a unit without a recorded time, and the smallest time
# worth recording.
const DEFAULT_SECONDS = 1.0

# Units gated on something CI does not provide: a license, a native library, a
# separate environment, or a restricted dataset.
const OPTIONAL_UNITS = ("gurobi_engine_tests.jl", "pounce_engine_tests.jl",
                        "examodels_engine_tests.jl", "restricted_data_tests.jl")

"""
    partition(units, seconds, n) -> Vector{Vector{String}}

Split `units` into `n` shares of similar total time: longest unit first, each
to the share with the least time so far.
"""
function partition(units, seconds, n::Integer)
    cost(unit) = Float64(get(seconds, unit, DEFAULT_SECONDS))
    shares = [String[] for _ in 1:n]
    totals = zeros(n)
    for unit in sort(units; by=cost, rev=true)
        k = argmin(totals)
        push!(shares[k], unit)
        totals[k] += cost(unit)
    end
    return shares
end

recorded_seconds(path=TIMES_FILE) = isfile(path) ? TOML.parsefile(path) : Dict{String,Any}()

# ── Worker ───────────────────────────────────────────────────────────────────

const RECORDS = Ref{IO}(devnull)

function record(event, unit, seconds=0.0)
    println(RECORDS[], event, '\t', round(seconds; digits=1), '\t', unit)
    flush(RECORDS[])
end

# Report the start and the end of a unit around the statement that runs it.
function _recorded(unit, ex)
    started = gensym(:started)
    return quote
        $started = time()
        Main.ParallelRun.record("start", $unit)
        $ex
        Main.ParallelRun.record("end", $unit, time() - $started)
    end
end

function worker(suite, units_file, records_file)
    units = readlines(units_file)
    statements, _ = SelectiveRun.select(units; path=suite, exact=true, units=true, wrap=_recorded)
    failed = false
    open(records_file, "w") do io
        RECORDS[] = io
        for statement in statements
            # Go on after a failed test set, so that one run reports them all.
            try
                Core.eval(Main, statement)
            catch err
                failed = true
                showerror(stderr, err, catch_backtrace())
                println(stderr)
            end
        end
    end
    return failed ? 1 : 0
end

# ── Parent ───────────────────────────────────────────────────────────────────

function _read_records(path)
    isfile(path) || return NamedTuple[]
    complete = filter(line -> count(==('\t'), line) >= 2, readlines(path))
    return map(complete) do line
        event, seconds, unit = split(line, '\t'; limit=3)
        (event=String(event), seconds=parse(Float64, seconds), unit=String(unit))
    end
end

"""
    problems(units, records; require_all) -> Vector{String}

What is wrong with the units that ran, given the records of all processes.
"""
function problems(units, records; require_all::Bool=false)
    found = String[]
    for unit in units
        started = count(r -> r.event == "start" && r.unit == unit, records)
        ended = count(r -> r.event == "end" && r.unit == unit, records)
        started > 1 && push!(found, "ran $started times: $unit")
        started > ended && push!(found, "did not finish: $unit")
        started == 0 && require_all && !(unit in OPTIONAL_UNITS) &&
            push!(found, "did not run: $unit")
    end
    for unit in unique(r.unit for r in records)
        unit in units || push!(found, "is not a unit of the suite: $unit")
    end
    return found
end

function _write_times(records, path)
    seconds = Dict(r.unit => r.seconds for r in records
                   if r.event == "end" && r.seconds > DEFAULT_SECONDS)
    open(path, "w") do io
        println(io, "# Seconds per test unit, used by run_parallel.jl to balance its processes.")
        println(io, "# Only the relative size matters. Regenerate with:")
        println(io, "#   julia --project=test --startup-file=no test/run_parallel.jl --update-times")
        TOML.print(io, seconds; sorted=true)
    end
end

"""
    run_suite(n; suite, update_times=false, require_all=false, io=stdout) -> Bool

Run `suite` in `n` processes and return whether everything passed.
"""
function run_suite(n::Integer; suite::AbstractString=SelectiveRun.RUNTESTS,
                   update_times::Bool=false, require_all::Bool=false, io::IO=stdout)
    n >= 1 || throw(ArgumentError("the number of test processes must be at least 1, got $n"))
    units = SelectiveRun.unit_names(SelectiveRun.parse_runtests(suite))
    shares = partition(units, recorded_seconds(), n)
    started = time()
    return mktempdir() do dir
        records_file(k) = joinpath(dir, "records$k.tsv")
        log_file(k) = joinpath(dir, "log$k.txt")
        processes = map(1:n) do k
            write(joinpath(dir, "units$k.txt"), join(shares[k], '\n'))
            # The flags of this process (coverage, bounds checks) and its
            # environment carry over. BLAS threads are limited because several
            # processes that each start one per core slow each other down.
            command = addenv(
                `$(Base.julia_cmd()) --startup-file=no --project=$(Base.active_project()) $(@__FILE__) --worker $suite $(joinpath(dir, "units$k.txt")) $(records_file(k))`,
                "BMOPF_TEST_PROCESSES" => "1", "OPENBLAS_NUM_THREADS" => "1")
            run(pipeline(ignorestatus(command); stdout=log_file(k), stderr=log_file(k), append=true); wait=false)
        end
        try
            # Progress, so that a run that hangs shows where.
            seen = zeros(Int, n)
            while true
                running = any(process_running, processes)
                for k in 1:n
                    records = _read_records(records_file(k))
                    for r in records[seen[k]+1:end]
                        println(io, "[$k] ", r.event == "start" ? "started  $(r.unit)" :
                                "finished $(r.unit) ($(r.seconds) s)")
                    end
                    seen[k] = length(records)
                end
                flush(io)
                running || break
                sleep(1)
            end
        finally
            foreach(p -> process_running(p) && kill(p), processes)
        end
        records = reduce(vcat, (_read_records(records_file(k)) for k in 1:n))
        found = problems(units, records; require_all)
        order = sortperm([success(p) for p in processes]; rev=true)   # failures last
        for k in order
            ok = success(processes[k])
            println(io, "\n════ Output of test process $k of $n ", ok ? "(passed)" : "(FAILED)", " ════")
            write(io, read(log_file(k)))
            ok || push!(found, "test process $k failed; its output is above")
        end
        ran = Set(r.unit for r in records)
        skipped = filter(!in(ran), units)
        println(io, "\n", length(ran), " of ", length(units), " test units ran in $n processes, ",
                round(Int, time() - started), " s.")
        isempty(skipped) || println(io, "Not run, because of their gates: ", join(skipped, ", "))
        foreach(p -> println(io, "ERROR: ", p), found)
        update_times && isempty(found) && _write_times(records, TIMES_FILE)
        return isempty(found)
    end
end

require_all_units() = get(ENV, "BMOPF_REQUIRE_TEST_DEPS", "false") == "true"

function main(args)
    if !isempty(args) && args[1] == "--worker"
        return worker(args[2:4]...)
    end
    update_times = "--update-times" in args
    rest = filter(!=("--update-times"), args)
    n = isempty(rest) ? DEFAULT_PROCESSES : tryparse(Int, only(rest))
    if n === nothing || n < 1
        println(stderr, "usage: run_parallel.jl [N] [--update-times]")
        return 2
    end
    return run_suite(n; update_times, require_all=require_all_units()) ? 0 : 1
end

end # module

if abspath(PROGRAM_FILE) == @__FILE__
    exit(ParallelRun.main(ARGS))
end
