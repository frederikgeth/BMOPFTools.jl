"""
    BMOPFIpoptExt

Loaded with JuMP and Ipopt. Holds no functionality: it precompiles the path
the documentation teaches first, so that the first OPF of a session does not
spend most of its time compiling. The workload parses the bundled four-bus
feeder, solves it with `solve_opf` and
`solve_pf` using Ipopt, and checks the OPF result with
`profile_solution`.

The workload is best-effort. It runs only when `BMOPFOpfExt` is loaded in the
same precompilation process, and any error is logged at debug level, so a
failure never stops the extension from loading.
"""
module BMOPFIpoptExt

using BMOPFTools: BMOPFTools
using Ipopt: Ipopt
using JuMP: JuMP
import Logging
using PrecompileTools: @setup_workload, @compile_workload

# The precompile workload, as a function so that a test can run it and notice
# when an API change breaks it (the workload itself swallows errors). Returns
# `true` when it solved, `false` when the bundled case or `BMOPFOpfExt` is
# missing.
function _precompile_workload(case::AbstractString)
    isfile(case) || return false
    isnothing(Base.get_extension(BMOPFTools, :BMOPFOpfExt)) && return false
    optimizer = JuMP.optimizer_with_attributes(Ipopt.Optimizer,
        "print_level" => 0, "sb" => "yes")
    net = BMOPFTools.parse_bmopf(case)
    result = BMOPFTools.solve_opf(net; optimizer=optimizer)
    BMOPFTools.profile_solution(net, result)
    BMOPFTools.solve_pf(net; optimizer=optimizer)
    return true
end

_precompile_case() = joinpath(pkgdir(BMOPFTools), "test", "data", "case_development",
                              "feeder.json")

@setup_workload begin
    @compile_workload begin
        try
            Logging.with_logger(Logging.NullLogger()) do
                _precompile_workload(_precompile_case())
            end
        catch exception
            @debug "BMOPFIpoptExt precompile workload skipped" exception
        end
    end
end

end # module BMOPFIpoptExt
