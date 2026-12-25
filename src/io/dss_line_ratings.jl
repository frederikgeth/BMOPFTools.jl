# io/dss_line_ratings.jl
#
# OpenDSS line ratings and the BMOPF current limit.
#
# OpenDSS gives a line two ratings: `normamps`, the continuous one, and
# `emergamps`, the emergency one. BMOPF has one limit, `i_max`, which an OPF
# enforces at all times, so it is `normamps`. PowerIO writes `emergamps` to
# `i_max` and leaves `normamps` among the source extras; its OpenDSS writer has
# the same mapping. Both directions are repaired here.
#
# PowerIO resolves `normamps` as OpenDSS does (the last of the line, linecode or
# geometry assignments wins) and fills in the OpenDSS default where the deck
# states nothing. That default is a placeholder, not data, and would bind, so it
# is not imported.

const _DSS_DEFAULT_NORMAMPS = 400.0
const _DSS_CONDUCTOR_PROPERTIES = ("geometry", "spacing", "wires", "cncables", "tscables")

# Source text of every `LineCode`, as `(property, value)` pairs in deck order.
function _dss_linecode_definitions(dn)
    definitions = Dict{String,Vector{Tuple{String,String}}}()
    for object in get(dn.data, :untyped, [])
        lowercase(string(object["class"])) == "linecode" || continue
        definitions[lowercase(string(object["name"]))] =
            [(lowercase(string(p[1])), string(p[2])) for p in object["props"]]
    end
    return definitions
end

# The assignment that set a line's ratings last: `:line`, `:linecode`,
# `:conductors` or `:default`, with the linecode it names. In OpenDSS a
# `linecode` assignment replaces the ratings, including a `normamps` written
# before it.
function _dss_rating_setter(item)
    setter, code = :default, ""
    for property in something(_powerio_extra(item, "dss_flattened_properties"), ())
        name = lowercase(string(property[1]))
        if name == "normamps"
            setter = :line
        elseif name == "linecode"
            setter, code = :linecode, lowercase(string(property[2]))
        elseif name in _DSS_CONDUCTOR_PROPERTIES
            setter = :conductors
        end
    end
    return setter, code
end

# Whether the deck states the resolved rating. Without an assignment it is an
# OpenDSS default: 400 A for a line, and for a series reactor, which PowerIO also
# emits as a line, a value derived from its (often default) kvar. A linecode
# hands on 400 A when it states no rating itself.
function _dss_normamps_is_stated(normamps, setter, code, definitions)
    setter == :default && return false
    setter == :linecode || return true
    return normamps != _DSS_DEFAULT_NORMAMPS ||
        any(p -> p[1] == "normamps", get(definitions, code, ()))
end

_dss_uniform_limit(line, amps) = fill(amps, length(line["terminal_map_from"]))

"""
    _import_dss_line_ratings!(net, dn) -> Vector{String}

Write the continuous rating `normamps` of every OpenDSS line to `i_max`, in place
of the emergency rating PowerIO writes there, and return the ledger scopes of the
lines assessed.

A rating a line takes from its linecode goes on the BMOPF linecode, and one the
line sets itself goes on the line, which overrides the linecode. A linecode
stays without `i_max` when one value cannot serve every line on it: a line with
`normamps=0` has no limit in OpenDSS, but would inherit one here.

`_meta["opendss_line_ratings"]` records what `i_max` does not show:

- `default_normamps`: lines whose deck states no `normamps`. They get no limit;
  OpenDSS reports a default, 400 A for a line;
- `unlimited`: lines with `normamps=0`, which OpenDSS reads as no limit;
- `emergency`: the `emergamps` of each line that has one other than the OpenDSS
  default, with its `normamps` if stated. Nothing enforces these.
"""
function _import_dss_line_ratings!(net, dn)
    lines = get(net, "line", Dict{String,Any}())
    codes = get(net, "linecode", Dict{String,Any}())
    definitions = _dss_linecode_definitions(dn)
    scopes = String[]; unstated = String[]; unlimited = String[]
    emergency = Dict{String,Any}()
    limits = Dict{String,Union{Nothing,Float64}}()
    inheriting = Dict{String,Vector{String}}(); overriding = Dict{String,Vector{String}}()
    for item in dn.data.lines
        # A branch PowerIO generates (a source impedance) carries no `normamps`
        # and keeps what PowerIO wrote.
        normamps = _powerio_float(_powerio_extra(item, "normamps"))
        normamps === nothing && continue
        id = lowercase(string(item.name))
        line = get(lines, id, nothing)
        line isa AbstractDict || continue
        push!(scopes, _powerio_scope("line", id))
        setter, source_code = _dss_rating_setter(item)
        stated = _dss_normamps_is_stated(normamps, setter, source_code, definitions)
        stated || push!(unstated, id)
        stated && normamps <= 0 && push!(unlimited, id)
        limits[id] = stated && normamps > 0 ? normamps : nothing
        old = pop!(line, "i_max", nothing)
        if old isa AbstractVector && !isempty(old)
            record = Dict{String,Any}("emergamps" => Float64(first(old)))
            stated && (record["normamps"] = normamps)
            emergency[id] = record
        end
        users = setter == :linecode ? inheriting : overriding
        push!(get!(users, string(get(line, "linecode", "")), String[]), id)
    end
    for code in union(keys(inheriting), keys(overriding))
        inherit, override = get(inheriting, code, String[]), get(overriding, code, String[])
        rating = if isempty(inherit)
            _dss_defined_normamps(get(definitions, code, ()))
        else
            values = unique(limits[id] for id in inherit)
            length(values) == 1 ? only(values) : nothing
        end
        any(id -> limits[id] === nothing, override) && (rating = nothing)
        on_code = rating !== nothing && haskey(codes, code)
        on_code && (codes[code]["i_max"] =
            _dss_uniform_limit(lines[first(vcat(inherit, override))], rating))
        for id in (on_code ? override : vcat(inherit, override))
            limits[id] === nothing ||
                (lines[id]["i_max"] = _dss_uniform_limit(lines[id], limits[id]))
        end
    end
    if !isempty(unstated) || !isempty(unlimited) || !isempty(emergency)
        get!(net, "_meta", Dict{String,Any}())["opendss_line_ratings"] = Dict{String,Any}(
            "default_normamps" => sort!(unstated), "unlimited" => sort!(unlimited),
            "emergency" => emergency)
    end
    return sort!(scopes)
end

# The last positive `normamps` of a linecode that only lines with their own
# rating use.
function _dss_defined_normamps(definition)
    at = findlast(p -> p[1] == "normamps", definition)
    amps = at === nothing ? nothing : _powerio_float(definition[at][2])
    return amps === nothing || amps <= 0 ? nothing : amps
end

"""
    _dss_line_rating_findings(net) -> Vector{Finding}

`W.PROV.DSS_EMERGENCY_RATING_ONLY`, read from `_meta["opendss_line_ratings"]`:
lines rated only for emergencies, which therefore import without a limit.
"""
function _dss_line_rating_findings(net::Dict{String,Any})
    record = get(get(net, "_meta", Dict()), "opendss_line_ratings", nothing)
    record isa AbstractDict || return Finding[]
    only_emergency = sort!([string(id) for (id, r) in record["emergency"] if !haskey(r, "normamps")])
    isempty(only_emergency) && return Finding[]
    amps = Dict{String,Any}(id => record["emergency"][id]["emergamps"] for id in only_emergency)
    return [Finding(WARNING, "W.PROV.DSS_EMERGENCY_RATING_ONLY", :provenance, :line, nothing,
        "$(length(only_emergency)) OpenDSS line(s) have an emergency rating (emergamps) but no " *
        "normal rating (normamps) and were imported without a current limit: " *
        _dss_listed(["$id at $(amps[id]) A" for id in only_emergency]) *
        ". i_max is the continuous rating. Write normamps in the deck, or set i_max, to limit " *
        "these lines.",
        Dict{String,Any}("lines" => only_emergency, "emergamps" => amps))]
end

# PowerIO writes `i_max` as the `emergamps` of a line or linecode, and leaves
# `normamps` to the OpenDSS default. The property is the last one of its command.
const _DSS_EMITTED_RATING = r"^(New Line(?:code)?\..*) emergamps=(\S+)[ \t]*$"mi

_write_dss_normal_ratings(text) = replace(text, _DSS_EMITTED_RATING => s"\1 normamps=\2")

# `Edit` arguments that restore the emergency ratings recorded on import, for
# lines that still have the normal rating they were imported with.
function _dss_emergency_rating_edits(net)
    record = get(get(net, "_meta", Dict()), "opendss_line_ratings", nothing)
    emergency = record isa AbstractDict ? get(record, "emergency", nothing) : nothing
    edits = Tuple{String,Any}[]
    emergency isa AbstractDict || return edits
    lines, codes = get(net, "line", Dict()), get(net, "linecode", Dict())
    for id in sort!(string.(collect(keys(emergency))))
        line = get(lines, id, nothing)
        line isa AbstractDict || continue
        limit = get(line, "i_max", nothing)
        limit === nothing &&
            (limit = get(get(codes, get(line, "linecode", ""), Dict()), "i_max", nothing))
        normamps = get(emergency[id], "normamps", nothing)
        unchanged = normamps === nothing || normamps <= 0 ? limit === nothing :
            limit isa AbstractVector && !isempty(limit) && all(==(normamps), limit)
        unchanged && push!(edits, (id, emergency[id]["emergamps"]))
    end
    return edits
end
