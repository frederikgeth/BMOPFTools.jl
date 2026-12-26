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
#
# OpenDSS has one rating per line. For a line built from wire data that is the
# rating of its first conductor, which can be too high for a smaller neutral, so
# such a line gets the rating of each conductor's own wire.

const _DSS_DEFAULT_NORMAMPS = 400.0
const _DSS_CONDUCTOR_PROPERTIES = ("geometry", "spacing", "wires", "cncables", "tscables")

# Properties that assign conductors, and the class of the object they name.
const _DSS_WIRE_PROPERTIES = Dict(
    "wire" => "wiredata", "cncable" => "cndata", "tscable" => "tsdata",
    "wires" => "wiredata", "cncables" => "cndata", "tscables" => "tsdata")

# Source text of every object of one class, as `(property, value)` pairs in deck
# order. PowerIO writes out the full property names, `like=` and later edits.
function _dss_definitions(dn, class)
    definitions = Dict{String,Vector{Tuple{String,String}}}()
    for object in get(dn.data, :untyped, [])
        lowercase(string(object["class"])) == class || continue
        definitions[lowercase(string(object["name"]))] = _dss_property_pairs(object["props"])
    end
    return definitions
end

_dss_property_pairs(properties) =
    [(lowercase(string(p[1])), string(p[2])) for p in properties]

_dss_linecode_definitions(dn) = _dss_definitions(dn, "linecode")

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

# The names in an OpenDSS array value.
_dss_names(value) = [lowercase(m.match) for m in eachmatch(r"[^\s,\[\](){}\"']+", value)]

"""
    _dss_assigned_wires(properties, geometries) -> Union{Nothing,Dict}

`conductor => (class, name)` of the wire data that the properties of a line or
of a `LineGeometry` assign, or `nothing` where the text does not settle it.
Conductor `k` is row `k` of the line's matrices. OpenDSS takes `wire=` for the
conductor of the last `cond=`, `wires=` for all conductors in order, and `wires=`
after a list of cables for the conductors that follow the cables.
"""
function _dss_assigned_wires(properties, geometries=nothing)
    wires = Dict{Int,Tuple{String,String}}()
    conductor, cables = nothing, 0
    for (name, value) in properties
        if name == "geometry" && geometries !== nothing
            geometry = get(geometries, lowercase(value), nothing)
            geometry === nothing && return nothing
            wires, cables = _dss_assigned_wires(geometry), 0
            wires === nothing && return nothing
        elseif name == "spacing"
            wires, cables = Dict{Int,Tuple{String,String}}(), 0
        elseif name == "cond"
            conductor = tryparse(Int, value)
        elseif name in ("wire", "cncable", "tscable")
            # Without its own `cond=` the conductor depends on whether the
            # object was edited or copied, which the text no longer shows.
            conductor === nothing && return nothing
            wires[conductor] = (_DSS_WIRE_PROPERTIES[name], lowercase(value))
            conductor = nothing
        elseif haskey(_DSS_WIRE_PROPERTIES, name)
            names = _dss_names(value)
            start = name == "wires" ? cables : 0
            for (k, wire) in enumerate(names)
                wires[start + k] = (_DSS_WIRE_PROPERTIES[name], wire)
            end
            cables = name == "wires" ? 0 : length(names)
        end
    end
    return wires
end

# The continuous rating of a wire, or `nothing` if it has none. OpenDSS takes two
# thirds of `emergamps` where only that is stated.
function _dss_wire_normamps(definition)
    last_of(name) = findlast(p -> p[1] == name, definition)
    at = last_of("normamps")
    amps = if at !== nothing
        _powerio_float(definition[at][2])
    else
        at = last_of("emergamps")
        emergency = at === nothing ? nothing : _powerio_float(definition[at][2])
        emergency === nothing ? nothing : emergency / 1.5
    end
    return amps === nothing || amps <= 0 ? nothing : amps
end

"""
    _dss_conductor_limits(item, n, normamps, catalog) -> (limits, record)

The rating of each of the `n` conductors of a line whose rating comes from its
conductors. `limits` is `nothing` where the single `normamps` applies to all of
them: the geometry states it, or the wires cannot be resolved. A reduced line has
its phase conductors, the first `n` of the geometry. A conductor without a rating
of its own keeps `normamps`. If the first conductor has none, `normamps` is 0,
which OpenDSS reads as no limit for the line; the conductors without a rating then
get the largest rating among the others, because `i_max` has no entry for "no
limit". Without any rating the line has no limit. `record` goes to `_meta`, or is
`nothing` if the wires add nothing to `normamps`.
"""
function _dss_conductor_limits(item, n, normamps, catalog)
    properties = _dss_property_pairs(
        something(_powerio_extra(item, "dss_flattened_properties"), ()))
    # A `normamps` in the geometry overrides its wires wherever it is written.
    last_geometry = findlast(p -> p[1] in _DSS_CONDUCTOR_PROPERTIES, properties)
    if last_geometry !== nothing && properties[last_geometry][1] == "geometry"
        geometry = get(catalog["linegeometry"], lowercase(properties[last_geometry][2]), ())
        any(p -> p[1] == "normamps", geometry) && return nothing, nothing
    end
    wires = _dss_assigned_wires(properties, catalog["linegeometry"])
    known = wires !== nothing &&
        all(k -> haskey(wires, k) && haskey(catalog[wires[k][1]], wires[k][2]), 1:n)
    known || return nothing, normamps <= 0 ? nothing :
        Dict{String,Any}("normamps" => normamps, "resolved" => false)
    ratings = [_dss_wire_normamps(catalog[wires[k][1]][wires[k][2]]) for k in 1:n]
    all(isnothing, ratings) && return nothing, nothing
    assumed = normamps > 0 ? normamps : maximum(something(r, 0.0) for r in ratings)
    limits = Float64[something(r, assumed) for r in ratings]
    unrated = findall(isnothing, ratings)
    isempty(unrated) && all(==(normamps), limits) && return limits, nothing
    return limits, Dict{String,Any}("normamps" => normamps, "resolved" => true,
        "i_max" => copy(limits), "unrated_conductors" => unrated)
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

A line built from wire data gets the rating of each conductor's own wire, where
OpenDSS reports that of the first conductor for the line. A `normamps` on the
line or its geometry applies to every conductor, as in OpenDSS.

`_meta["opendss_line_ratings"]` records what `i_max` does not show:

- `default_normamps`: lines whose deck states no `normamps`. They get no limit;
  OpenDSS reports a default, 400 A for a line;
- `unlimited`: lines with `normamps=0`, which OpenDSS reads as no limit;
- `emergency`: the `emergamps` of each line that has one other than the OpenDSS
  default, with its `normamps` if stated. Nothing enforces these;
- `conductors`: lines whose wire data say more than the one `normamps` OpenDSS
  reports, which is recorded beside the imported `i_max`. `unrated_conductors`
  have no rating in their wire data and got `normamps`, or the largest rating
  among the other conductors where `normamps` is 0. With `resolved = false`
  the wires could not be told apart and every conductor has `normamps`.
  `W.PROV.DSS_CONDUCTOR_RATING_ASSUMED` reports both.
"""
function _import_dss_line_ratings!(net, dn)
    lines = get(net, "line", Dict{String,Any}())
    codes = get(net, "linecode", Dict{String,Any}())
    definitions = _dss_linecode_definitions(dn)
    catalog = Dict(class => _dss_definitions(dn, class)
                   for class in ("linegeometry", "wiredata", "cndata", "tsdata"))
    scopes = String[]; unstated = String[]; unlimited = String[]
    emergency = Dict{String,Any}()
    limits = Dict{String,Union{Nothing,Float64}}()
    conductor_limits = Dict{String,Vector{Float64}}(); conductors = Dict{String,Any}()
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
        limits[id] = stated && normamps > 0 ? normamps : nothing
        if setter == :conductors
            own, record = _dss_conductor_limits(
                item, length(line["terminal_map_from"]), normamps, catalog)
            if own !== nothing
                conductor_limits[id] = own
                limits[id] = first(own)
            end
            record === nothing || (conductors[id] = record)
        end
        stated && limits[id] === nothing && push!(unlimited, id)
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
            limits[id] === nothing || (lines[id]["i_max"] =
                get(() -> _dss_uniform_limit(lines[id], limits[id]), conductor_limits, id))
        end
    end
    if !isempty(unstated) || !isempty(unlimited) || !isempty(emergency) ||
       !isempty(conductors)
        get!(net, "_meta", Dict{String,Any}())["opendss_line_ratings"] = Dict{String,Any}(
            "default_normamps" => sort!(unstated), "unlimited" => sort!(unlimited),
            "emergency" => emergency, "conductors" => conductors)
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

Read from `_meta["opendss_line_ratings"]`:

- `W.PROV.DSS_EMERGENCY_RATING_ONLY`: lines rated only for emergencies, which
  therefore import without a limit;
- `W.PROV.DSS_CONDUCTOR_RATING_ASSUMED`: conductors with an assumed rating.
"""
function _dss_line_rating_findings(net::Dict{String,Any})
    record = get(get(net, "_meta", Dict()), "opendss_line_ratings", nothing)
    record isa AbstractDict || return Finding[]
    return vcat(_dss_emergency_only_findings(record), _dss_assumed_rating_findings(net, record))
end

# Conductors that still have the rating the import assumed for them. A rating
# changed since, or a line reduced since, is no longer the import's assumption.
function _dss_assumed_rating_findings(net, record)
    by_line = Dict{String,Any}(); texts = String[]
    conductors = something(get(record, "conductors", nothing), Dict())
    for id in sort!(string.(collect(keys(conductors))))
        r = conductors[id]
        line = get(get(net, "line", Dict()), id, nothing)
        limit = line isa AbstractDict ? get(line, "i_max", nothing) : nothing
        limit isa AbstractVector || continue
        n = length(limit)
        if r["resolved"]
            length(r["i_max"]) == n || continue
            at = [Int(k) for k in r["unrated_conductors"] if limit[k] == r["i_max"][k]]
            reason = "no_wire_rating"
        else
            # The first conductor's rating is the one OpenDSS reports.
            at = [k for k in 2:n if limit[k] == r["normamps"]]
            reason = "wires_not_identified"
        end
        isempty(at) && continue
        map_from = something(get(line, "terminal_map_from", nothing), ())
        terminals = [string(get(map_from, k, "?")) for k in at]
        amps = Float64(limit[first(at)])
        by_line[id] = Dict{String,Any}("conductors" => at, "terminals" => terminals,
            "i_max" => amps, "normamps" => r["normamps"], "reason" => reason)
        push!(texts, "$id, conductor(s) $(join(at, ", ")) (terminal(s) " *
                     "$(join(terminals, ", "))) at $amps A")
    end
    isempty(by_line) && return Finding[]
    return [Finding(WARNING, "W.PROV.DSS_CONDUCTOR_RATING_ASSUMED", :provenance, :line, nothing,
        "$(length(by_line)) OpenDSS line(s) have conductors whose own rating the deck does not " *
        "give, and they were imported with an assumed current limit: " * _dss_listed(texts) *
        ". The limit comes from another conductor and is too high for a thinner one, such as a " *
        "reduced neutral. Write normamps on the wire data of each conductor, or set its entry " *
        "of i_max.",
        Dict{String,Any}("lines" => sort!(collect(keys(by_line))), "by_line" => by_line))]
end

function _dss_emergency_only_findings(record)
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
    conductors = something(get(record, "conductors", nothing), Dict())
    for id in sort!(string.(collect(keys(emergency))))
        line = get(lines, id, nothing)
        line isa AbstractDict || continue
        limit = get(line, "i_max", nothing)
        limit === nothing &&
            (limit = get(get(codes, get(line, "linecode", ""), Dict()), "i_max", nothing))
        normamps = get(emergency[id], "normamps", nothing)
        unchanged = normamps === nothing || normamps <= 0 ? limit === nothing :
            limit isa AbstractVector && !isempty(limit) &&
            (all(==(normamps), limit) ||
             limit == something(get(get(conductors, id, Dict()), "i_max", nothing), ()))
        unchanged && push!(edits, (id, emergency[id]["emergamps"]))
    end
    return edits
end
