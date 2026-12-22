# Tests for the parallel test runner (test/run_parallel.jl). The end-to-end
# cases run a small suite that needs no package, so they start quickly.

isdefined(Main, :ParallelRun) || include("run_parallel.jl")

@testset "Parallel test runner" begin
    @testset "units of a suite" begin
        names(source) = SelectiveRun.unit_names(Meta.parseall(source))
        @test names("""
            include("helpers.jl")
            GATE && include("a_tests.jl")
            @testset "Outer" begin
                @testset "Leaf" begin
                    @testset "nested in a leaf" begin end
                end
                if GATE
                    @test_skip "gated"
                else
                    include("b_tests.jl")
                end
            end
            """) == ["a_tests.jl", "Leaf", "b_tests.jl"]
        # Matching is by name, so a repeated name would select two units.
        @test_throws "repeated: same" names("@testset \"Same\" begin end\n@testset \"same\" begin end")
        @test_throws "repeated" names(
            "@testset \"X\" begin\n include(\"a_tests.jl\")\n @testset \"X\" begin end\n end")
    end

    @testset "the shares of the real suite select every unit once" begin
        units = SelectiveRun.unit_names(SelectiveRun.parse_runtests())
        for n in (1, 3, 4)
            shares = ParallelRun.partition(units, ParallelRun.recorded_seconds(), n)
            @test sort(reduce(vcat, shares)) == sort(units)
            ran = String[]
            for share in shares
                SelectiveRun.select(share; exact=true, units=true, wrap=(name, ex) -> (push!(ran, name); ex))
            end
            @test sort(ran) == sort(units)
        end
        # A test set nested in one unit may share its name with another unit.
        program = Meta.parseall("@testset \"A\" begin\n @testset \"b\" begin end\nend\n@testset \"B\" begin end")
        @test SelectiveRun.unit_names(program) == ["A", "B"]
        @test last(SelectiveRun.prune(program, ["B"]; exact=true, units=true)) == 1
        @test last(SelectiveRun.prune(program, ["B"]; exact=true)) == 2
    end

    @testset "shares are balanced; an unknown unit gets the default time" begin
        seconds = Dict("a" => 10.0, "b" => 6.0, "c" => 5.0)
        @test ParallelRun.partition(["b", "new", "a", "c"], seconds, 2) == [["a", "new"], ["b", "c"]]
        @test ParallelRun.partition(["a"], seconds, 2) == [["a"], String[]]
    end

    @testset "problems with the units that ran" begin
        r(event, unit) = (; event, seconds=0.0, unit)
        both(unit) = [r("start", unit), r("end", unit)]
        gated = first(ParallelRun.OPTIONAL_UNITS)
        check(records; kw...) = ParallelRun.problems(["a", "b", gated], records; kw...)
        @test isempty(check([both("a"); both("b")]; require_all=true))
        @test check(both("a"); require_all=true) == ["did not run: b"]
        @test isempty(check(both("a")))          # a gate may skip a unit locally
        @test check([both("a"); both("a"); both("b")]) == ["ran 2 times: a"]
        @test check([both("a"); r("start", "b")]) == ["did not finish: b"]
        @test check(both("other")) == ["is not a unit of the suite: other"]
        @test all(in(SelectiveRun.unit_names(SelectiveRun.parse_runtests())), ParallelRun.OPTIONAL_UNITS)
    end

    @testset "end to end" begin
        function run_small(body; kw...)
            mktempdir() do dir
                suite = joinpath(dir, "runtests.jl")
                write(suite, "using Test\n" * body)
                io = IOBuffer()
                passed = ParallelRun.run_suite(2; suite, io, kw...)
                return passed, String(take!(io))
            end
        end
        body = """
        @testset "first" begin
            @test get(ENV, "OPENBLAS_NUM_THREADS", "") == "1"
        end
        @testset "second" begin
            @test get(ENV, "BMOPF_TEST_PROCESSES", "") == "1"
        end
        """
        passed, out = run_small(body; require_all=true)
        @test passed
        @test occursin("2 of 2 test units ran in 2 processes", out)
        # One failing unit fails the run, and the others still run.
        passed, out = run_small(body * "@testset \"wrong\" begin\n @test 1 == 2\n end\n" *
                                "@testset \"after\" begin\n @test true\n end\n")
        @test !passed
        @test occursin("1 == 2", out) && occursin("(FAILED)", out)
        @test occursin("4 of 4 test units ran", out)
        # A unit behind a closed gate is an error when every unit is required.
        gated = body * "false && @testset \"gated\" begin\n @test true\n end\n"
        passed, out = run_small(gated)
        @test passed && occursin("Not run, because of their gates: gated", out)
        passed, out = run_small(gated; require_all=true)
        @test !passed && occursin("did not run: gated", out)
        # A process that dies is reported with the unit it was running.
        passed, out = run_small("@testset \"dies\" begin\n exit(0)\n end\n")
        @test !passed && occursin("did not finish: dies", out)
    end

    @test_throws ArgumentError ParallelRun.run_suite(0)
end
