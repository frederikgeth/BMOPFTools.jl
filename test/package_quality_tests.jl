# Package-quality checks that do not depend on network data or a solver.
#
# Aqua covers packaging defects (method ambiguities, unbound type parameters,
# undefined exports, stale dependencies, missing compat entries, type piracy,
# tasks that block precompilation, undocumented public names). ExplicitImports
# covers import hygiene. Both run on the core package and, when JuMP is loaded,
# on the BMOPFOpfExt extension.
#
# The stricter ExplicitImports checks (no implicit imports, no use of other
# packages' non-public names) do not pass yet and are tracked in ROADMAP.md
# rather than asserted here.

using Aqua
using ExplicitImports

@testset "Package quality" begin
    @testset "Aqua" begin
        Aqua.test_all(BMOPFTools)
        Aqua.test_undocumented_names(BMOPFTools)
    end

    quality_modules = Module[BMOPFTools]
    opf_ext = Base.get_extension(BMOPFTools, :BMOPFOpfExt)
    isnothing(opf_ext) || push!(quality_modules, opf_ext)

    @testset "ExplicitImports: $(nameof(mod))" for mod in quality_modules
        @test isnothing(check_no_stale_explicit_imports(mod))
        @test isnothing(check_all_explicit_imports_via_owners(mod))
        @test isnothing(check_no_self_qualified_accesses(mod))
        # `PowerIO.parse` is PowerIO's documented entry point; it extends
        # `Base.parse`, so the owner check reports it.
        @test isnothing(check_all_qualified_accesses_via_owners(mod; ignore=(:parse,)))
    end
end
