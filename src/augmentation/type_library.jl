# augmentation/type_library.jl
#
# Equipment type libraries: the loader and validator every catalog of
# standard equipment types shares (data/transformer_types.toml,
# data/conductor_types.toml, and a utility's own catalog in the same
# format). A library is a TOML file with
#
#   schema = "<name>/<version>"
#   [sources.<key>]        citation, kind, grade ("A" or "B"), url?, note?
#   [assumptions.<key>]    statement, basis; grade "C" by definition
#
# Grades: "A" is a regulation or a published standard, read as printed; "B" is
# any other document read as printed: a utility's standard or specification, a
# manufacturer's catalog, a government report or article that reproduces a
# standard's table. An assumption is "C".
#   [corroboration.<key>]  citation, supports = [<source or assumption key>]
#   [[series]]             id, region, description?, ...
#   [[<entry>]]            id, series, <value fields>,
#                          provenance = { <field> = "source:<key>" | "assumption:<key>" }
#
# The rule the format exists for: every value an entry carries names its basis,
# a read source or a labeled assumption, and nothing is guessed. Corroboration
# entries support a value but never define one, so their keys are disjoint
# from the source keys. This file only reads and checks; it writes nothing
# into a case.

const _TYPE_SOURCE_GRADES = ("A", "B")

"""
    _TypeLibrary

A parsed and checked equipment type library. `entries` keeps the raw TOML
tables of the entry array; the component loaders derive their own records
from them.
"""
struct _TypeLibrary
    path::String
    schema::String
    sources::Dict{String,Any}
    assumptions::Dict{String,Any}
    corroboration::Dict{String,Any}
    series::Dict{String,Dict{String,Any}}
    entries::Vector{Dict{String,Any}}
    raw::Dict{String,Any}
end

"""
    _type_basis(lib, ref) -> NamedTuple

Resolve a provenance reference (`"source:<key>"` or `"assumption:<key>"`) to
`(kind, key, grade, text, url)`: `kind` is `:source` (a value read in that
source, graded by the source) or `:assumption` (a labeled working assumption,
grade `"C"`).
"""
function _type_basis(lib::_TypeLibrary, ref::AbstractString)
    kind, key = split(ref, ":"; limit=2)
    if kind == "source"
        s = lib.sources[key]
        return (kind = :source, key = String(key), grade = s["grade"],
                text = s["citation"], url = get(s, "url", nothing))
    elseif kind == "assumption"
        a = lib.assumptions[key]
        return (kind = :assumption, key = String(key), grade = "C",
                text = a["statement"], url = nothing)
    end
    throw(ArgumentError("$(lib.path): unknown provenance kind in '$ref'"))
end

"Field name → resolved basis for one entry's `provenance` table."
_type_provenance(lib::_TypeLibrary, entry::AbstractDict) =
    Dict{String,Any}(String(k) => _type_basis(lib, v) for (k, v) in entry["provenance"])

"""
    _type_region_applies(entry_region, region) -> Bool

Whether an entry declared for `entry_region` applies in `region`. Regions are
hierarchical, separated by `-`: an entry for `"AU"` applies in `"AU-QLD"`, an
entry for `"AU-QLD"` does not apply in `"AU"` or `"AU-WA"`.
"""
_type_region_applies(entry_region::AbstractString, region::AbstractString) =
    region == entry_region || startswith(region, entry_region * "-")

# The form in which the analysis compares region codes: capitals, and the ISO code
# `GB` for `UK`. The libraries keep the codes of their files.
function _canonical_region(region::AbstractString)
    code = uppercase(strip(region))
    _type_region_applies("UK", code) ? "GB" * code[3:end] : code
end

_type_ref_ok(raw, ref) = begin
    ref isa AbstractString || return false
    parts = split(ref, ":"; limit=2)
    length(parts) == 2 || return false
    kind, key = parts
    kind == "source" ? haskey(get(raw, "sources", Dict()), key) :
    kind == "assumption" ? haskey(get(raw, "assumptions", Dict()), key) : false
end

"""
    _type_library_problems(raw; schema, entry_key, value_fields, exempt) -> Vector{String}

Every way `raw` (a parsed library) breaks the format: the schema string, the
source, assumption and corroboration tables, unique series and entry ids,
entries naming a known series, and the provenance rule (each value field an
entry carries names a basis, each basis names a field the entry carries and
resolves). `exempt(entry, field)` lets a component waive the rule for a
placeholder value, such as the empty vector group of a single-phase
transformer.
"""
function _type_library_problems(raw::AbstractDict; schema::AbstractString,
                                entry_key::AbstractString,
                                value_fields, exempt = (e, f) -> false)
    p = String[]
    get(raw, "schema", nothing) == schema ||
        push!(p, "schema is $(repr(get(raw, "schema", nothing))), expected \"$schema\"")
    sources = get(raw, "sources", Dict{String,Any}())
    assumptions = get(raw, "assumptions", Dict{String,Any}())
    corroboration = get(raw, "corroboration", Dict{String,Any}())
    for (k, s) in sources
        haskey(s, "citation") || push!(p, "source '$k' has no citation")
        haskey(s, "kind") || push!(p, "source '$k' has no kind")
        get(s, "grade", nothing) in _TYPE_SOURCE_GRADES ||
            push!(p, "source '$k' has grade $(repr(get(s, "grade", nothing))); a source is graded A or B")
    end
    for (k, a) in assumptions
        haskey(a, "statement") || push!(p, "assumption '$k' has no statement")
        haskey(a, "basis") || push!(p, "assumption '$k' has no basis")
    end
    for (k, c) in corroboration
        haskey(sources, k) &&
            push!(p, "corroboration '$k' is also a source: corroboration supports a value, it never defines one")
        haskey(c, "citation") || push!(p, "corroboration '$k' has no citation")
        for s in get(c, "supports", String[])
            haskey(sources, s) || haskey(assumptions, s) ||
                push!(p, "corroboration '$k' supports unknown key '$s'")
        end
    end
    series = get(raw, "series", Any[])
    sids = [get(s, "id", nothing) for s in series]
    allunique(sids) || push!(p, "series ids are not unique")
    for s in series
        haskey(s, "id") || push!(p, "a series has no id")
        haskey(s, "region") || push!(p, "series $(repr(get(s, "id", nothing))) has no region")
    end
    entries = get(raw, entry_key, Any[])
    isempty(entries) && push!(p, "no [[$entry_key]] entries")
    eids = [get(e, "id", nothing) for e in entries]
    allunique(eids) || push!(p, "$entry_key ids are not unique: " *
        join(unique(filter(x -> count(==(x), eids) > 1, eids)), ", "))
    for e in entries
        id = get(e, "id", "<no id>")
        get(e, "series", nothing) in sids ||
            push!(p, "$entry_key '$id' names unknown series $(repr(get(e, "series", nothing)))")
        _type_provenance_problems!(p, raw, "$entry_key '$id'", e, value_fields, exempt)
    end
    p
end

"""
    _type_provenance_problems!(problems, raw, label, entry, value_fields, exempt=(e, f) -> false)

Append the provenance-rule violations of one record (`label` names it in the
messages): a value field without a basis, a basis for a field the record does
not carry, or a basis that does not resolve. Component loaders call it for
records outside the main entry array, such as rating rows.
"""
function _type_provenance_problems!(p::Vector{String}, raw::AbstractDict, label::AbstractString,
                                    e::AbstractDict, value_fields, exempt = (e, f) -> false)
    prov = get(e, "provenance", nothing)
    prov isa AbstractDict || (push!(p, "$label has no provenance table"); return p)
    for f in value_fields
        haskey(e, f) || continue
        exempt(e, f) && continue
        haskey(prov, f) || push!(p, "$label carries '$f' without a basis in its provenance")
    end
    for (f, ref) in prov
        haskey(e, f) || push!(p, "$label gives a basis for '$f', which it does not carry")
        _type_ref_ok(raw, ref) || push!(p, "$label field '$f' names an unresolvable basis $(repr(ref))")
    end
    p
end

"""
    _read_type_library(path; schema, entry_key, value_fields, exempt) -> _TypeLibrary

Parse and check a type library. Throws an `ArgumentError` listing every
problem `_type_library_problems` and the component's own `extra_problems(raw)`
find, so a broken catalog never loads half-way.
"""
function _read_type_library(path::AbstractString; schema::AbstractString,
                            entry_key::AbstractString, value_fields,
                            exempt = (e, f) -> false, extra_problems = raw -> String[])
    isfile(path) || throw(ArgumentError("type library not found: $path"))
    raw = TOML.parsefile(path)
    problems = _type_library_problems(raw; schema, entry_key, value_fields, exempt)
    append!(problems, extra_problems(raw))
    isempty(problems) ||
        throw(ArgumentError("type library $path is invalid:\n  - " * join(problems, "\n  - ")))
    _TypeLibrary(String(path), raw["schema"],
                 get(raw, "sources", Dict{String,Any}()),
                 get(raw, "assumptions", Dict{String,Any}()),
                 get(raw, "corroboration", Dict{String,Any}()),
                 Dict{String,Dict{String,Any}}(s["id"] => s for s in raw["series"]),
                 Vector{Dict{String,Any}}(raw[entry_key]), raw)
end
