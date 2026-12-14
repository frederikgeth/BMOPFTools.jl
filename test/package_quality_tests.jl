# Package-quality checks that do not depend on network data or a solver.
#
# Aqua covers packaging defects (method ambiguities, unbound type parameters,
# undefined exports, stale dependencies, missing compat entries, type piracy,
# tasks that block precompilation, undocumented public names). ExplicitImports
# covers import hygiene. Both run on the core package and on each loaded
# extension (BMOPFOpfExt with JuMP; BMOPFIpoptExt with JuMP and Ipopt;
# BMOPFMathOptComplementsExt with JuMP and MathOptComplements;
# BMOPFRecipesBaseExt with RecipesBase).
#
# One stricter ExplicitImports check is not asserted: that every name taken from
# another package is public there. JSON3 and MathOptInterface do not declare
# their API with `public`, and the extension imports underscore-prefixed
# helpers from its own parent package, so that check cannot pass as written.

using Aqua
using ExplicitImports

@testset "Package quality" begin
    @testset "Aqua" begin
        Aqua.test_all(BMOPFTools)
        Aqua.test_undocumented_names(BMOPFTools)
    end

    quality_modules = Module[BMOPFTools]
    for name in (:BMOPFOpfExt, :BMOPFIpoptExt, :BMOPFMathOptComplementsExt,
                 :BMOPFRecipesBaseExt)
        ext = Base.get_extension(BMOPFTools, name)
        isnothing(ext) || push!(quality_modules, ext)
    end

    @testset "ExplicitImports: $(nameof(mod))" for mod in quality_modules
        # Every name from another package is imported by name, so a new export
        # upstream cannot silently change what a name here refers to.
        @test isnothing(check_no_implicit_imports(mod))
        @test isnothing(check_no_stale_explicit_imports(mod))
        @test isnothing(check_all_explicit_imports_via_owners(mod))
        @test isnothing(check_no_self_qualified_accesses(mod))
        # `PowerIO.parse` is PowerIO's documented entry point; it extends
        # `Base.parse`, so the owner check reports it.
        @test isnothing(check_all_qualified_accesses_via_owners(mod; ignore=(:parse,)))
    end
end
