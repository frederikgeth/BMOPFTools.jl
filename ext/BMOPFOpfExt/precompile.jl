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

# The precompile workload, as a function so that a test can run it and notice
# when an API change breaks it (the workload itself swallows errors). Returns
# `true` when it ran, `false` when the bundled case is not present.
function _precompile_workload(case::AbstractString)
    isfile(case) || return false
    net = BMOPFTools.parse_bmopf(case)
    ctx = BMOPFTools.build_opf_model(net; model=JuMP.Model())
    BMOPFTools.enforce_kcl!(ctx)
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
            @debug "BMOPFOpfExt precompile workload skipped" exception
        end
    end
end
