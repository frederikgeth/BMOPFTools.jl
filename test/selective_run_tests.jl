# Tests for the selective test runner (test/run_selected.jl), and a guard that
# no test file is left out of the suite.

# Under a selected run the runner module is already loaded; including the
# script again would re-enter its entry point.
isdefined(Main, :SelectiveRun) || include("run_selected.jl")

@testset "Selective test runner" begin
    prune = SelectiveRun.prune
    source = """
    using Test
    helper() = 1
    include("shared_helpers.jl")
    include("alpha_tests.jl")
    HAS_BACKEND && include("beta_tests.jl")
    @testset "Outer" begin
        fixture = helper()
        @testset "Inner one" begin
            @test fixture == 1
        end
        @testset "Inner two" begin
            @test true
        end
        if !HAS_BACKEND
            @test_skip "no backend"
        else
            include("gamma_tests.jl")
            include("delta_tests.jl")
        end
    end
    @testset "Other" begin
        @test true
    end
    """
    program = Meta.parseall(source)
    text(patterns) = string(first(prune(program, patterns)))
    count(patterns) = last(prune(program, patterns))

    @testset "an included file is selected by name" begin
        out = text(["alpha"])
        @test count(["alpha"]) == 1
        @test occursin("alpha_tests.jl", out)
        @test !occursin("beta_tests.jl", out)
        @test !occursin("Outer", out)
        # Setup statements always survive.
        @test occursin("using Test", out)
        @test occursin("helper()", out)
        # So does an include of a file that is not a test file.
        @test occursin("shared_helpers.jl", out)
        @test count(["shared_helpers"]) == 0
    end

    @testset "a gated include keeps its gate" begin
        out = text(["beta"])
        @test count(["beta"]) == 1
        @test occursin("HAS_BACKEND && include(\"beta_tests.jl\")", out)
    end

    @testset "a nested test set keeps its container and setup" begin
        out = text(["inner one"])           # matching is case-insensitive
        @test count(["inner one"]) == 1
        @test occursin("Outer", out)
        @test occursin("fixture = helper()", out)
        @test occursin("Inner one", out)
        @test !occursin("Inner two", out)
        @test !occursin("gamma_tests.jl", out)
        @test !occursin("Other", out)
    end

    @testset "an include inside a conditional keeps the conditional" begin
        out = text(["gamma"])
        @test count(["gamma"]) == 1
        @test occursin("HAS_BACKEND", out)
        @test occursin("@test_skip", out)
        @test occursin("gamma_tests.jl", out)
        @test !occursin("delta_tests.jl", out)
        @test !occursin("Inner one", out)
    end

    @testset "a matching container is kept whole" begin
        out = text(["Outer"])
        @test count(["Outer"]) == 1
        @test occursin("Inner one", out) && occursin("Inner two", out)
        @test occursin("gamma_tests.jl", out) && occursin("delta_tests.jl", out)
        @test !occursin("Other", out)
    end

    @testset "several patterns, and no match" begin
        @test count(["alpha", "Other"]) == 2
        @test count(["no such test"]) == 0
        @test !occursin("@testset", text(["no such test"]))
    end

    @testset "every test file is part of the suite" begin
        listed = Set(strip.(SelectiveRun.selectable_names(SelectiveRun.parse_runtests())))
        all_files = filter(f -> endswith(f, ".jl"), readdir(@__DIR__))
        sources = Dict(f => read(joinpath(@__DIR__, f), String) for f in all_files)
        # A test file is run either from runtests.jl or from another test file.
        orphans = String[]
        for file in all_files
            endswith(file, "_tests.jl") || continue
            file in listed && continue
            any(((other, text),) -> other != file && occursin("\"$file\"", text),
                sources) && continue
            push!(orphans, file)
        end
        @test orphans == String[]
    end
end
