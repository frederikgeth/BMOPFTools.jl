# The result-key reference (docs/src/analysis_results.md) against what `analyze`
# returns: every top-level key is listed in the section of its pass, and every key
# listed there is produced by one of the cases below. Nested keys are not compared;
# the page says it documents a selection of them.

using Test
using BMOPFTools

module AnalysisResultsReferenceTests
using BMOPFTools
const PAGE = joinpath(pkgdir(BMOPFTools), "docs", "src", "analysis_results.md")

# The section of the page for each entry of `results`. `:completeness` is keyed by
# component type, which its section says in words.
const SECTIONS = Dict(
    :inventory => "Inventory", :voltage_levels => "Voltage levels", :connectivity => "Connectivity",
    :service_areas => "Service areas", :diversity => "Diversity", :operational => "Operational",
    :load_models => "Load models", :provenance => "Provenance", :preflight => "Pre-flight",
    :schema => "Schema", :domain_rules => "Domain rules", :redundancy => "Redundancy",
    :integrity => "Integrity", :spec => "Spec conformance", :benchmark => "Benchmark readiness",
    :assessment => "Assessment coverage", :regional_checks => "Regional checks",
    :consolidation => "Consolidation", :config => "Configuration")

# The keys in the first column of the first table of each section, by its title.
function listed_keys(page=PAGE)
    out = Dict{String,Set{String}}()
    title, tables, in_table = "", 0, false
    for line in eachline(page)
        m = match(r"^##+ (.*)$", line)
        if m !== nothing
            title, tables, in_table = String(m[1]), 0, false
        elseif startswith(line, "|")
            in_table || (tables += 1)
            in_table = true
            tables == 1 || continue
            cell = first(split(line, " | "))
            for key in eachmatch(r"`([^`]+)`", cell)
                push!(get!(Set{String}, out, title), key[1])
            end
        else
            in_table = false
        end
    end
    out
end

data(parts...) = joinpath(@__DIR__, "data", parts...)
function emitted_keys(cases)
    out = Dict{Symbol,Set{String}}()
    for net in cases, (section, result) in analyze(net).results
        union!(get!(Set{String}, out, section), keys(result))
    end
    out
end
end
const _ARR = AnalysisResultsReferenceTests

@testset "Result-key reference matches analyze" begin
    cases = [parse_bmopf(_ARR.data(path...)) for path in (
        ("schema_alias", "powerio_archive.json"),                 # states its schema version
        ("profiler_systems", "au_men_four_wire.json"),
        ("spatial_cartesian.json",),                              # coordinates, no source
        ("spatial_discrepancies.json",),                          # coordinates, review items
        ("profiler_evidence", "two_boundary_chain.json"),         # enough lines for the impedance spread
        ("droop_flat_region", "zero_output_dc_converter.json"))]  # DC network
    listed, emitted = _ARR.listed_keys(), _ARR.emitted_keys(cases)

    @test setdiff(keys(emitted), keys(_ARR.SECTIONS)) == Set([:completeness])
    @testset "$section" for (section, title) in _ARR.SECTIONS
        keys_listed = get(listed, title, Set{String}())
        @test sort!(collect(setdiff(emitted[section], keys_listed))) == String[]  # not in the reference
        @test sort!(collect(setdiff(keys_listed, emitted[section]))) == String[]  # listed, never returned
    end
end

@testset "A copy of a compact result list can be edited" begin
    results = analyze(parse_bmopf(_ARR.data("profiler_systems", "au_men_four_wire.json"))).results
    spatial = analyze(parse_bmopf(_ARR.data("spatial_discrepancies.json"))).results[:connectivity]["spatial"]
    lists = [results[:voltage_levels]["transformer_transitions"],
             results[:provenance]["earth_points"]["points"],
             spatial["cleanup_review"]["items"], spatial["cleanup_review"]["locations"]]
    for list in lists
        @test !isempty(list) && !(list isa Vector)
        edited = copy(list)
        @test edited isa Vector && isequal(edited, collect(list))
        edited[1]["note"] = "checked"
        @test haskey(edited[1], "note") && !haskey(list[1], "note")
        list[1]["note"] = "lost"                # as the how-to page says
        @test !haskey(list[1], "note")
    end
    table = results[:inventory]["transformer"]["phase_relations"]["delta_wye"]
    edited = copy(table)
    @test edited isa Dict && !(table isa Dict)
    edited["sub"]["note"] = "checked"
    @test haskey(edited["sub"], "note") && !haskey(table["sub"], "note")
end
