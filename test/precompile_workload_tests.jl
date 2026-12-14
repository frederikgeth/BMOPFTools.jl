# precompile_workload_tests.jl
#
# The precompile workloads of BMOPFOpfExt and BMOPFIpoptExt swallow errors so
# that a failure never stops an extension from loading. These tests run the
# same workload functions directly, so an API change that breaks a workload,
# and with it the first-solve speedup, fails here instead of going unnoticed.

@testset "Precompile workloads run" begin
    opf_ext = Base.get_extension(BMOPFTools, :BMOPFOpfExt)
    ipopt_ext = Base.get_extension(BMOPFTools, :BMOPFIpoptExt)
    @test opf_ext !== nothing
    @test ipopt_ext !== nothing
    case = opf_ext._precompile_case()
    @test isfile(case)
    @test opf_ext._precompile_workload(case) === true
    @test ipopt_ext._precompile_workload(case) === true
    # A missing case skips the workload rather than throwing.
    @test opf_ext._precompile_workload(joinpath(@__DIR__, "no_such_case.json")) === false
end
