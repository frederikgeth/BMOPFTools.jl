# The public API surface is recorded in test/public_api.toml. This test fails
# when the module's exported or public names drift from that record, so that
# an API change is always a deliberate, reviewed edit of that file.

import TOML

@testset "Public API surface" begin
    recorded = TOML.parsefile(joinpath(@__DIR__, "public_api.toml"))
    recorded_exported = Set(Symbol.(recorded["exported"]))
    recorded_public = Set(Symbol.(recorded["public"]))

    @test isempty(intersect(recorded_exported, recorded_public))

    api = filter(!=(:BMOPFTools), names(BMOPFTools))
    exported = Set(filter(n -> Base.isexported(BMOPFTools, n), api))
    # Names removed from the module, or exported without being recorded.
    @test sort!(collect(setdiff(recorded_exported, exported))) == Symbol[]
    @test sort!(collect(setdiff(exported, recorded_exported))) == Symbol[]

    # Every recorded name exists, on every supported Julia version.
    @test all(n -> isdefined(BMOPFTools, n), recorded_exported)
    @test all(n -> isdefined(BMOPFTools, n), recorded_public)

    if VERSION >= v"1.11"
        # The `public` keyword exists from Julia 1.11; on 1.10 the declaration
        # is skipped and `names` cannot report it.
        public_only = Set(filter(n -> !Base.isexported(BMOPFTools, n), api))
        @test sort!(collect(setdiff(recorded_public, public_only))) == Symbol[]
        @test sort!(collect(setdiff(public_only, recorded_public))) == Symbol[]
        @test all(n -> Base.ispublic(BMOPFTools, n), recorded_public)
        @test all(n -> Docs.hasdoc(BMOPFTools, n), union(recorded_exported, recorded_public))
    end

    # No recorded name is underscore-prefixed.
    @test !any(n -> startswith(string(n), "_"), union(recorded_exported, recorded_public))
end
