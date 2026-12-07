# Run one test group of the fault-detection study in a fresh process.
#
#     julia --project=<env> --startup-file=no run_group.jl <worktree> <file>...
#
# Prints, for run_fault_study.py to parse:
#   FAULTSTUDY|package|<path of the loaded BMOPFTools source>
#   FAULTSTUDY|extension|<path of the loaded OPF extension source>
#   FAULTSTUDY|unmatched|<file>      a requested file runtests.jl does not include
#   FAULTSTUDY|counts|<pass>|<fail>|<error>|<broken>
#   FAULTSTUDY|end|<status>          status: finished, aborted, selection_failed
#
# The files are selected by exact name. Every requested file must be one that
# the worktree's runtests.jl includes, or the run stops before any test.
#
# The selection runs inside one outer test set, so the counts are read from
# Julia's own record of every test, not parsed from printed summaries. A test
# set that throws records an error and skips its remaining tests; "finished"
# therefore means only that the process reached the end, and the driver
# reconciles the counts with the printed failures and with the baseline's
# assertion count.

using Test
import BMOPFTools, JuMP, Ipopt

const WORKTREE = ARGS[1]
const FILES = ARGS[2:end]

extension = Base.get_extension(BMOPFTools, :BMOPFOpfExt)
println("FAULTSTUDY|package|", pathof(BMOPFTools))
println("FAULTSTUDY|extension|", extension === nothing ? "missing" : pathof(extension))
flush(stdout)

include(joinpath(WORKTREE, "test", "run_selected.jl"))

runtests = joinpath(WORKTREE, "test", "runtests.jl")
known = Set(lowercase(strip(n)) for n in SelectiveRun.selectable_names(SelectiveRun.parse_runtests(runtests)))
unmatched = [f for f in FILES if !(lowercase(f) in known)]
if !isempty(unmatched)
    foreach(f -> println("FAULTSTUDY|unmatched|", f), unmatched)
    println("FAULTSTUDY|end|selection_failed")
    exit(0)
end

# Cumulative pass, fail, error and broken counts of a finished test set
# (`Test.TestCounts` on Julia 1.11 and later, a tuple before).
function cumulative(ts)
    c = Test.get_test_counts(ts)
    c isa Tuple && return (c[1] + c[5], c[2] + c[6], c[3] + c[7], c[4] + c[8])
    return (c.passes + c.cumulative_passes, c.fails + c.cumulative_fails,
            c.errors + c.cumulative_errors, c.broken + c.cumulative_broken)
end

status = "finished"
counts = nothing
try
    # runtests.jl includes its helpers by relative path; resolve them as if
    # runtests.jl itself were running.
    ts = @testset "FAULTSTUDY" begin
        code = task_local_storage(:SOURCE_PATH, runtests) do
            SelectiveRun.main(vcat(["--exact"], FILES))
        end
        code == 0 || (global status = "selection_failed")
    end
    global counts = cumulative(ts)
catch err
    if err isa Test.TestSetException
        # The outer test set ends with this exception when anything inside
        # failed or errored; it carries the totals.
        global counts = (err.pass, err.fail, err.error, err.broken)
    else
        global status = "aborted"
        println("FAULTSTUDY|exception|", first(sprint(showerror, err), 500))
    end
end
counts === nothing || println("FAULTSTUDY|counts|", join(counts, "|"))
println("FAULTSTUDY|end|", status)
