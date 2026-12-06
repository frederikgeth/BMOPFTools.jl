# The validation matrix (knowledge/validation_matrix.toml) is the source of the
# matrix on the validation page. These tests keep it honest: every cited test
# file and fixture exists, a file cited as a comparison with another tool
# really references that tool, and named tolerances are defined.

import TOML

@testset "Validation matrix" begin
    root = normpath(joinpath(@__DIR__, ".."))
    matrix = TOML.parsefile(joinpath(root, "knowledge", "validation_matrix.toml"))
    kinds = matrix["kinds"]
    rows = matrix["row"]

    @test matrix["schema"] == "bmopftools.validation_matrix/v1"
    @test allunique(kinds)
    @test allunique(row["id"] for row in rows)

    # What a cited test file must contain to count as each comparative kind.
    marker = Dict(
        "opendss" => r"OpenDSSDirect|_ods_volts|_cmp_volts|ODS\.|opendss"i,
        "cross_tool" => r"PowerModelsDistribution|PMD",
    )

    for row in rows
        @testset "$(row["id"])" begin
            @test !isempty(strip(row["component"]))
            evidence = get(row, "evidence", [])
            gaps = get(row, "gaps", Dict())
            @test !isempty(evidence)
            # One cell per kind, and a kind is evidence or a stated gap, not both.
            evidence_kinds = [cell["kind"] for cell in evidence]
            @test allunique(evidence_kinds)
            @test issubset(evidence_kinds, kinds)
            @test issubset(keys(gaps), kinds)
            @test isempty(intersect(evidence_kinds, keys(gaps)))
            @test all(reason -> !isempty(strip(reason)), values(gaps))

            for cell in evidence
                tests = cell["tests"]
                @test !isempty(tests)
                for path in tests
                    @test startswith(path, "test/") && endswith(path, "_tests.jl")
                    @test isfile(joinpath(root, path))
                end
                for path in get(cell, "fixtures", String[])
                    @test isfile(joinpath(root, path))
                    # The fixture is named in at least one of the cited tests.
                    name = first(splitext(basename(path)))
                    @test any(t -> occursin(name, read(joinpath(root, t), String)), tests)
                end
                if haskey(marker, cell["kind"])
                    @test all(t -> occursin(marker[cell["kind"]],
                                            read(joinpath(root, t), String)), tests)
                end
                for name in get(cell, "tolerances", String[])
                    @test isdefined(Main, Symbol(name))
                end
            end
        end
    end
end
