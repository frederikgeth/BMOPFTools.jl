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

@setup_workload begin
    _precompile_case = joinpath(pkgdir(BMOPFTools), "test", "data", "case_development",
                                "feeder.json")
    @compile_workload begin
        try
            Logging.with_logger(Logging.NullLogger()) do
                isfile(_precompile_case) || return
                isnothing(Base.get_extension(BMOPFTools, :BMOPFOpfExt)) && return
                optimizer = JuMP.optimizer_with_attributes(Ipopt.Optimizer,
                    "print_level" => 0, "sb" => "yes")
                net = BMOPFTools.parse_bmopf(_precompile_case)
                result = BMOPFTools.solve_opf(net; optimizer=optimizer)
                BMOPFTools.profile_solution(net, result)
                BMOPFTools.solve_pf(net; optimizer=optimizer)
            end
        catch exception
            @debug "BMOPFIpoptExt precompile workload skipped" exception
        end
    end
end

end # module BMOPFIpoptExt
