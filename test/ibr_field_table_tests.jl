# The field tables of the `ibr` and `control_profile` objects are kept once, on
# the reference pages docs/src/spec/ibr.md and docs/src/spec/control-profile.md.
# Each table must name exactly the fields the bundled BMOPF schema accepts and
# mark as required exactly the fields the schema requires. The expected names
# are read from the schema, never from the pages under test. The staged
# specification pages under docs/src/spec/ibr/ carry symbol tables only, so the
# two descriptions of a field cannot drift apart again.

using Test
using BMOPFTools
import JSON3

const _FIELD_TABLE_SPEC = joinpath(pkgdir(BMOPFTools), "docs", "src", "spec")

# The rows of the first Markdown table after the line `heading`, before the
# next heading, as vectors of trimmed cells (header and separator excluded).
function _field_table_rows(path::AbstractString, heading::AbstractString)
    lines = readlines(path)
    start = findfirst(==(heading), lines)
    start === nothing && error("$(basename(path)): no heading \"$heading\"")
    rows = Vector{Vector{String}}()
    header = String[]
    for line in lines[start+1:end]
        startswith(line, "#") && break
        if startswith(line, "|")
            cells = strip.(split(strip(line), "|")[2:end-1])
            if isempty(header)
                header = String.(cells)
            elseif !all(c -> occursin(r"^:?-+:?$", c), cells)
                push!(rows, String.(cells))
            end
        elseif !isempty(header)
            break
        end
    end
    isempty(header) && error("$(basename(path)): no table under \"$heading\"")
    return header, rows
end

# Field names and required fields a table documents. The first cell lists one
# or more backticked names; a "Req." column marks required fields with ✔.
function _documented_fields(header, rows)
    req = findfirst(==("Req."), header)
    names = String[]
    required = Set{String}()
    for cells in rows
        row_names = [m.captures[1] for m in eachmatch(r"`([A-Za-z_]+)`", cells[1])]
        append!(names, row_names)
        req !== nothing && occursin("✔", cells[req]) && union!(required, row_names)
    end
    return names, required
end

# What a documented table gets wrong against the schema: fields the schema has
# and the table lacks, fields the table names and the schema lacks, fields
# listed twice, and the required set when the table has a "Req." column.
function _field_table_mismatch(names, required, schema_object; check_required::Bool=true)
    props = Set(String.(keys(schema_object[:properties])))
    want_required = Set(String.(get(schema_object, :required, String[])))
    (missing_fields = setdiff(props, Set(names)),
     extra_fields = setdiff(Set(names), props),
     duplicates = Set(n for n in names if count(==(n), names) > 1),
     required_ok = !check_required || required == want_required)
end

_no_mismatch(m) = isempty(m.missing_fields) && isempty(m.extra_fields) &&
                  isempty(m.duplicates) && m.required_ok

@testset "IBR and control-profile field tables match the schema" begin
    schema = JSON3.read(read(BMOPFTools._SCHEMA_FILES[:draft], String))
    ibr_schema = schema[:properties][:ibr][:additionalProperties]
    cp_schema = schema[:properties][:control_profile][:additionalProperties]

    @testset "spec/ibr.md: one row per schema field, required as in the schema" begin
        header, rows = _field_table_rows(joinpath(_FIELD_TABLE_SPEC, "ibr.md"), "## Fields")
        names, required = _documented_fields(header, rows)
        m = _field_table_mismatch(names, required, ibr_schema)
        @test isempty(m.missing_fields)
        @test isempty(m.extra_fields)
        @test isempty(m.duplicates)
        @test m.required_ok
    end

    @testset "spec/control-profile.md: top level and each law's sub-object" begin
        path = joinpath(_FIELD_TABLE_SPEC, "control-profile.md")
        header, rows = _field_table_rows(path, "## Fields")
        names, required = _documented_fields(header, rows)
        @test _no_mismatch(_field_table_mismatch(names, required, cp_schema;
                                                 check_required=false))
        for law in ("power_factor", "volt_var", "volt_watt")
            header, rows = _field_table_rows(path, "### `$law`")
            names, required = _documented_fields(header, rows)
            m = _field_table_mismatch(names, required, cp_schema[:properties][Symbol(law)])
            @test isempty(m.missing_fields)
            @test isempty(m.extra_fields)
            @test isempty(m.duplicates)
            @test m.required_ok
        end
    end

    @testset "a dropped, extra, repeated or wrongly required row is caught" begin
        header, rows = _field_table_rows(joinpath(_FIELD_TABLE_SPEC, "ibr.md"), "## Fields")
        names, required = _documented_fields(header, rows)
        drop = first(String.(keys(ibr_schema[:properties])))
        m = _field_table_mismatch(filter(!=(drop), names), required, ibr_schema)
        @test m.missing_fields == Set([drop])
        m = _field_table_mismatch(vcat(names, "not_a_field"), required, ibr_schema)
        @test m.extra_fields == Set(["not_a_field"])
        m = _field_table_mismatch(vcat(names, drop), required, ibr_schema)
        @test m.duplicates == Set([drop])
        optional = first(setdiff(Set(names), Set(String.(ibr_schema[:required]))))
        m = _field_table_mismatch(names, union(required, Set([optional])), ibr_schema)
        @test !m.required_ok
    end

    @testset "the staged pages carry no second field table" begin
        for page in ("ac_model.md", "control_profile.md")
            text = read(joinpath(_FIELD_TABLE_SPEC, "ibr", page), String)
            @test !occursin(r"^\| Field \| Type"m, text)
        end
    end
end
