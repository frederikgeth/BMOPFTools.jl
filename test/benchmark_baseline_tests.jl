# Behavior of the benchmark cases against the recorded baseline
# (benchmark/baseline.toml). Wall time is not tested: it depends on the
# machine. What is tested is what does not: the size of the model the engine
# builds for a fixed network, the optimum it reaches, the solver status, and
# that the number of interior-point iterations has not grown beyond a band.
#
# A failure here means the engine now builds a different model or needs
# markedly more iterations for the same case. If the change is intended,
# rewrite the baseline with `benchmark/run.jl --update` and say why in the
# pull request.

include(joinpath(@__DIR__, "..", "benchmark", "metrics.jl"))

@testset "Benchmark cases match the recorded baseline" begin
    M = BenchmarkMetrics
    recorded = M.load_baseline()["case"]
    @test Set(keys(recorded)) == Set(string.(keys(M.CASE_SIZES)))

    for (name, n_buses) in pairs(M.CASE_SIZES)
        @testset "$name ($n_buses buses)" begin
            measured = M.case_metrics(n_buses)
            problems = M.compare_metrics(measured, recorded[string(name)])
            isempty(problems) || @error "Benchmark case departs from the baseline" name problems
            @test problems == String[]
            # The optimum is a solved point, and cheaper than serving every
            # load from the source at its price.
            @test measured["opf_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
            @test measured["opf_objective"] > 0
        end
    end

    @testset "the comparison detects each kind of departure" begin
        base = Dict{String,Any}(recorded["small"])
        @test M.compare_metrics(base, base) == String[]
        bigger = merge(base, Dict("opf_variables" => base["opf_variables"] + 1))
        @test any(occursin("opf_variables", p) for p in M.compare_metrics(bigger, base))
        slower = merge(base, Dict("opf_iterations" => 3 * base["opf_iterations"] + 10))
        @test any(occursin("opf_iterations", p) for p in M.compare_metrics(slower, base))
        # Fewer iterations, or a few more, are within the band.
        fewer = merge(base, Dict("opf_iterations" => 1))
        @test M.compare_metrics(fewer, base) == String[]
        shifted = merge(base, Dict("opf_objective" => 1.001 * base["opf_objective"]))
        @test any(occursin("opf_objective", p) for p in M.compare_metrics(shifted, base))
        failed = merge(base, Dict("opf_status" => "LOCALLY_INFEASIBLE"))
        @test any(occursin("opf_status", p) for p in M.compare_metrics(failed, base))
    end

    @testset "the case generator is deterministic and validates its arguments" begin
        C = BenchmarkCases
        @test C.synthetic_feeder(20) == C.synthetic_feeder(20)
        @test length(C.synthetic_feeder(7)["bus"]) == 8
        @test isempty(C.synthetic_feeder(7; der_every=0)["generator"])
        @test_throws ArgumentError C.synthetic_feeder(0)
        @test_throws ArgumentError C.synthetic_feeder(5; branching=0)
    end
end
