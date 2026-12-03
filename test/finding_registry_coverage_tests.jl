# Every stable Finding code is named in at least one test file.
#
# This is a naming guard, not a behavioral test: it fails when a code is added
# to the registry without a test that mentions it. A mention is weaker than an
# observation: a code named only in an assertion that it is absent satisfies
# this guard, and deleting its emitter would not fail it. The tests that
# exercise the codes live in the files this guard scans.

using Test
using JSON3

# Codes with no test, each with the reason. Keep this empty where possible;
# an entry is a debt, not an exemption.
const _FINDING_CODES_WITHOUT_TEST = Dict{String,String}(
    "I.PRE.SINGLE_SOURCE" => "being removed from the registry; delete this entry with it",
)

@testset "Finding registry: every code is named in a test" begin
    root = normpath(joinpath(@__DIR__, ".."))
    registry = JSON3.read(read(joinpath(root, "generated", "finding-registry.json"), String))
    codes = Set(String(f.code) for f in registry.findings)
    @test length(codes) == registry.finding_count

    # The registry schema's code grammar: a severity letter and two or more
    # dot-separated segments.
    pattern = r"[EWI]\.[A-Z0-9_]+(?:\.[A-Z0-9_]+)+"
    @test all(c -> occursin(Regex("^" * pattern.pattern * "\$"), c), codes)
    named = Set{String}()
    for (dir, _, files) in walkdir(@__DIR__), file in files
        # The guard itself names codes only in its debt list.
        file == basename(@__FILE__) && continue
        endswith(file, ".jl") || endswith(file, ".json") || endswith(file, ".toml") || continue
        for m in eachmatch(pattern, read(joinpath(dir, file), String))
            push!(named, String(m.match))
        end
    end

    untested = sort!(collect(setdiff(codes, named)))
    debt = Set(keys(_FINDING_CODES_WITHOUT_TEST))
    # A code missing from tests must be listed as debt, with a reason.
    @test setdiff(untested, debt) == String[]
    # A debt entry for a code that is now tested is stale: remove it. An entry
    # whose code has left the registry is tolerated so that removing a code and
    # clearing its entry need not land in the same change.
    @test sort!(collect(intersect(setdiff(debt, untested), codes))) == String[]
    @test all(!isempty, values(_FINDING_CODES_WITHOUT_TEST))
end
