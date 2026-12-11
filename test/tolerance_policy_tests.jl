# A tripwire on raw tolerance literals in the test suite.
#
# New comparisons take a named tolerance from test/tolerances.jl, or a local
# named constant with a comment that says what sets it. The count below is the
# number of `atol` and `rtol` arguments given as a bare number that predate the
# policy. The test fails when the count goes up. When you replace literals
# with named tolerances, lower the recorded count in the same pull request.
#
# The count is taken from the parsed code, so a comment or a string does not
# count, and `rtol=(1e-3)` or `atol=2*0.5` counts like `rtol=1e-3`. It is a
# tripwire against drift, not a proof: a literal bound to a local name first
# is not seen. Review, with the style guide, decides whether a tolerance is
# justified.

# A number, or arithmetic on numbers only.
_tolerance_literal(x) = x isa Number ||
    (x isa Expr && x.head === :call && length(x.args) > 1 &&
     all(_tolerance_literal, x.args[2:end]))

function _count_raw_tolerances(ex)
    ex isa Expr || return 0
    own = ex.head in (:kw, :(=)) && length(ex.args) == 2 &&
          ex.args[1] in (:atol, :rtol) && _tolerance_literal(ex.args[2])
    return own + sum(_count_raw_tolerances, ex.args; init=0)
end

@testset "Tolerance policy" begin
    count = 0
    for (dir, _, files) in walkdir(@__DIR__), file in files
        endswith(file, ".jl") || continue
        path = joinpath(dir, file)
        count += _count_raw_tolerances(Meta.parseall(read(path, String); filename=path))
    end
    recorded = RAW_TOLERANCE_LITERALS
    if count > recorded
        @error "A raw tolerance literal was added. Use a named tolerance from " *
               "test/tolerances.jl, or name a local constant and say what sets it." count recorded
    elseif count < recorded
        @warn "Raw tolerance literals were removed. Lower RAW_TOLERANCE_LITERALS " *
              "in test/tolerances.jl to the new count." count recorded
    end
    @test count <= recorded

    # The counter sees through parentheses and arithmetic, and ignores
    # comments, strings and named tolerances.
    counted(source) = _count_raw_tolerances(Meta.parseall(source))
    @test counted("@test a ≈ b atol=1e-3") == 1
    @test counted("isapprox(a, b; rtol=(1e-3), atol=2*0.5)") == 2
    @test counted("f(a; atol=0.3) = a") == 1
    @test counted("# atol=1e-3\nx = \"rtol=1e-3\"") == 0
    @test counted("isapprox(a, b; atol=ORACLE_PF_ATOL_V, rtol=tight)") == 0

    # The named tolerances keep their documented relationships.
    @test 0 < RTOL_IDENTITY < ORACLE_PF_RTOL < ORACLE_COARSE_RTOL < 1
    @test 0 < ORACLE_PF_ATOL_V < ORACLE_COARSE_ATOL_V
    @test last(first(SOLVER_TIGHT)) < last(first(SOLVER_TIGHT_HINGE))
    @test all(status -> status isa String, SOLVED_STATUSES)
end
