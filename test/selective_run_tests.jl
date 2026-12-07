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
    # A test file runs in full, or only its setup is evaluated.
    runs(out, file) = occursin("include(\"$file\")", out)
    setup(out, file) = occursin("include(SelectiveRun.setup_only, \"$file\")", out)

    @testset "an included file is selected by name" begin
        out = text(["alpha"])
        @test count(["alpha"]) == 1
        @test runs(out, "alpha_tests.jl")
        @test !runs(out, "beta_tests.jl")
        @test !occursin("Outer", out)
        # Setup statements always survive.
        @test occursin("using Test", out)
        @test occursin("helper()", out)
        # So does an include of a file that is not a test file.
        @test occursin("shared_helpers.jl", out)
        @test count(["shared_helpers"]) == 0
    end

    @testset "exact matching selects only the named file" begin
        exact_count(patterns) = last(prune(program, patterns; exact=true))
        @test exact_count(["alpha_tests.jl"]) == 1
        @test exact_count(["alpha"]) == 0        # a substring no longer matches
        @test runs(string(first(prune(program, ["alpha_tests.jl"]; exact=true))), "alpha_tests.jl")
        @test count(["alpha"]) == 1              # substring matching is the default
    end

    @testset "exact mode is not global state" begin
        # Selecting with exact=true leaves later calls on substring matching,
        # so the runner's own tests behave the same inside an exact run.
        prune(program, ["alpha_tests.jl"]; exact=true)
        @test count(["alpha"]) == 1
    end

    @testset "exact mode names every unmatched name" begin
        mktempdir() do dir
            path = joinpath(dir, "runtests.jl")
            write(path, source)
            @test SelectiveRun.unmatched(["alpha_tests.jl", "Other"]; path) == String[]
            @test SelectiveRun.unmatched(["alpha_tests.jl", "alpah_tests.jl"]; path) == ["alpah_tests.jl"]
            @test SelectiveRun.unmatched(["alpha"]; path) == ["alpha"]
        end
    end

    @testset "a gated include keeps its gate" begin
        out = text(["beta"])
        @test count(["beta"]) == 1
        @test occursin("HAS_BACKEND && include(\"beta_tests.jl\")", out)
        @test !runs(out, "alpha_tests.jl")
    end

    @testset "a nested test set keeps its container and setup" begin
        out = text(["inner one"])           # matching is case-insensitive
        @test count(["inner one"]) == 1
        @test occursin("Outer", out)
        @test occursin("fixture = helper()", out)
        @test occursin("Inner one", out)
        @test !occursin("Inner two", out)
        @test !runs(out, "gamma_tests.jl")
        @test !occursin("Other", out)
    end

    @testset "an include inside a conditional keeps the conditional" begin
        out = text(["gamma"])
        @test count(["gamma"]) == 1
        @test occursin("HAS_BACKEND", out)
        @test occursin("@test_skip", out)
        @test runs(out, "gamma_tests.jl")
        @test !runs(out, "delta_tests.jl")
        @test !occursin("Inner one", out)
    end

    @testset "a matching container is kept whole" begin
        out = text(["Outer"])
        @test count(["Outer"]) == 1
        @test occursin("Inner one", out) && occursin("Inner two", out)
        @test runs(out, "gamma_tests.jl") && runs(out, "delta_tests.jl")
        @test !occursin("Other", out)
    end

    @testset "several patterns, and no match" begin
        @test count(["alpha", "Other"]) == 2
        @test count(["no such test"]) == 0
        @test !occursin("@test", text(["no such test"]))
    end

    @testset "an unselected test file still contributes its setup" begin
        # Test files share helpers and imports, so a file that matches no
        # pattern is reduced to its setup, under the same gates.
        out = text(["alpha"])
        @test setup(out, "beta_tests.jl")
        @test occursin("HAS_BACKEND && include(SelectiveRun.setup_only, \"beta_tests.jl\")", out)
        @test setup(out, "gamma_tests.jl") && setup(out, "delta_tests.jl")
        @test occursin("!HAS_BACKEND", out)
        # Nothing of the unselected test sets themselves survives.
        @test !occursin("@test", out)
        @test !occursin("fixture", out)
        # Inside a partly selected test set too.
        out = text(["gamma"])
        @test runs(out, "gamma_tests.jl") && setup(out, "delta_tests.jl")
        @test setup(out, "alpha_tests.jl")
    end

    @testset "the setup of a test file" begin
        keep(source) = string(SelectiveRun.setup_only(Meta.parse(source)))
        drop(source) = SelectiveRun.setup_only(Meta.parse(source)) === nothing
        @test keep("using LinearAlgebra") == "using LinearAlgebra"
        @test occursin("helper", keep("helper(x) = x + 1"))
        @test occursin("FIXTURE", keep("const FIXTURE = load()"))
        @test occursin("shared_helpers.jl", keep("include(\"shared_helpers.jl\")"))
        @test drop("@testset \"a\" begin\n @test true\n end")
        @test drop("@test helper(1) == 2")
        @test drop("for case in CASES\n @testset \"c\" begin\n @test true\n end\n end")
        # A loop or block without tests is setup.
        @test occursin("push!", keep("for case in CASES\n push!(SEEN, case)\n end"))
        # A conditional keeps its condition and the setup of its branches.
        out = keep("if HAS_BACKEND\n using Backend\n @testset \"b\" begin\n @test true\n end\n end")
        @test occursin("HAS_BACKEND", out) && occursin("using Backend", out)
        @test !occursin("@test", out)
        # A nested test file is reduced in turn, wherever it is included.
        out = keep("@testset \"wrap\" begin\n include(\"inner_tests.jl\")\n @test true\n end")
        @test setup(out, "inner_tests.jl") && !occursin("@test", out)
        @test setup(keep("HAS_BACKEND && include(\"inner_tests.jl\")"), "inner_tests.jl")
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
