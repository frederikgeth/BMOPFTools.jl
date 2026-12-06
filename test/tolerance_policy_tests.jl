# A ratchet on raw tolerance literals in the test suite.
#
# New comparisons take a named tolerance from test/tolerances.jl, or a local
# named constant with a comment that says what sets it. The count below is the
# number of `atol=<number>` and `rtol=<number>` arguments that predate the
# policy. It may only go down: when you replace literals with named
# tolerances, lower it to the new count in the same pull request.

@testset "Tolerance policy" begin
    literal = r"\b[ar]tol\s*=\s*[0-9.]"
    count = 0
    for (dir, _, files) in walkdir(@__DIR__), file in files
        endswith(file, ".jl") || continue
        file == basename(@__FILE__) && continue
        count += length(collect(eachmatch(literal, read(joinpath(dir, file), String))))
    end
    recorded = RAW_TOLERANCE_LITERALS
    if count > recorded
        @error "A raw tolerance literal was added. Use a named tolerance from " *
               "test/tolerances.jl, or name a local constant and say what sets it." count recorded
    elseif count < recorded
        @error "Raw tolerance literals were removed. Lower RAW_TOLERANCE_LITERALS " *
               "in test/tolerances.jl to the new count." count recorded
    end
    @test count == recorded

    # The named tolerances keep their documented relationships.
    @test 0 < RTOL_IDENTITY < ORACLE_PF_RTOL < ORACLE_COARSE_RTOL < 1
    @test 0 < ORACLE_PF_ATOL_V < ORACLE_COARSE_ATOL_V
    @test last(first(SOLVER_TIGHT)) < last(first(SOLVER_TIGHT_HINGE))
    @test all(status -> status isa String, SOLVED_STATUSES)
end
