# Run one test group of the fault-detection study in a fresh process.
#
#     julia --project=<env> --startup-file=no run_group.jl <worktree> <file>...
#
# Prints, for run_fault_study.py to parse:
#   FAULTSTUDY|package|<path of the loaded BMOPFTools source>
#   FAULTSTUDY|extension|<path of the loaded OPF extension source>
#   FAULTSTUDY|end|<status>        status: completed, aborted, selection_failed
# The test files are selected by exact name (run_selected.jl --exact), so a
# pattern cannot pull in a file whose name merely contains it.

using Test
import BMOPFTools, JuMP, Ipopt

const WORKTREE = ARGS[1]
const FILES = ARGS[2:end]

extension = Base.get_extension(BMOPFTools, :BMOPFOpfExt)
println("FAULTSTUDY|package|", pathof(BMOPFTools))
println("FAULTSTUDY|extension|", extension === nothing ? "missing" : pathof(extension))
flush(stdout)

include(joinpath(WORKTREE, "test", "run_selected.jl"))

status = "completed"
try
    # runtests.jl includes its helpers by relative path; resolve them as if
    # runtests.jl itself were running.
    code = task_local_storage(:SOURCE_PATH, joinpath(WORKTREE, "test", "runtests.jl")) do
        SelectiveRun.main(vcat(["--exact"], FILES))
    end
    code == 0 || (global status = "selection_failed")
catch err
    # Failing assertions end the outermost test set with a TestSetException
    # after every test has run: the group completed. Anything else stopped it.
    if !(err isa Test.TestSetException)
        global status = "aborted"
        println("FAULTSTUDY|exception|", first(sprint(showerror, err), 500))
    end
end
println("FAULTSTUDY|end|", status)
