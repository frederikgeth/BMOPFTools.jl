# precompile.jl — precompile building the OPF model.
#
# Without this, the first `solve_opf` in a session spends most of its time
# compiling the model builder. The workload builds the bundled four-bus feeder
# into a JuMP model with no optimizer attached and adds KCL; it does not solve,
# because this extension does not depend on a solver. `BMOPFIpoptExt`, loaded
# when Ipopt is also present, precompiles the solve, result extraction and
# solution profiling. Both workloads are best-effort: a failure here must never
# stop the extension from loading, so it only logs at debug level.

using PrecompileTools: @setup_workload, @compile_workload

@setup_workload begin
    _precompile_case = joinpath(pkgdir(BMOPFTools), "test", "data", "case_development",
                                "feeder.json")
    @compile_workload begin
        try
            Logging.with_logger(Logging.NullLogger()) do
                isfile(_precompile_case) || return
                net = BMOPFTools.parse_bmopf(_precompile_case)
                ctx = BMOPFTools.build_opf_model(net; model=JuMP.Model())
                BMOPFTools.enforce_kcl!(ctx)
            end
        catch exception
            @debug "BMOPFOpfExt precompile workload skipped" exception
        end
    end
end
