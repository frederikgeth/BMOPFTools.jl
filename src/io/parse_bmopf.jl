# Default numeric→name terminal aliases: 1≡a, 2≡b, 3≡c, 4≡neutral.
# Applied at ingest only when *every* numeric terminal token in the file is
# covered (the profiling guard) — a file with exotic terminals falls back to
# verbatim decimal strings so no information is invented.
const _DEFAULT_TERMINAL_ALIASES =
    Dict{Any,String}(1 => "1", 2 => "2", 3 => "3", 4 => "n")

# Identity numeric aliases: every numeric terminal becomes its own decimal
# string with no renaming. Used when the case declares `terminal_conventions`
# explicitly, so a declared neutral label like "4" is not force-renamed to "n".
const _IDENTITY_TERMINAL_ALIASES =
    Dict{Any,String}(1 => "1", 2 => "2", 3 => "3", 4 => "4")

"""
    parse_bmopf(path::AbstractString; terminal_aliases) -> Dict{String,Any}
    parse_bmopf(io::IO; terminal_aliases) -> Dict{String,Any}
    parse_bmopf(json::AbstractString; from_string=true, terminal_aliases) -> Dict{String,Any}

Parse a BMOPF JSON file (or IO stream, or raw JSON string) into a plain
`Dict{String,Any}` normalized for analysis and calculation. Migration and
terminal normalization can change the representation. Explicit transformer
`no_load_shunt` records become winding-connected shunts; their source values
and transformer ownership remain in `_meta["explicit_transformer_core_shunts"]`.
Use PowerIO modules when source-preserving exchange is required.

The OPF/PF dictionary build boundary reuses these normalization operations on
a private copy. Combined and split Yd/Dy leakage for the same r or x component,
or explicit and legacy excitation on one transformer, are rejected rather than
silently selecting a representation.

The returned dict is mutable — analysis functions treat it as read-only
but callers may modify it freely.

Enums from PowerModelsDistribution (e.g. `WYE`, `DELTA`) are stored as
plain strings in BMOPF JSON and remain strings after parsing.  The
`to_pmd` conversion layer handles the string → Enum translation.

# Terminal normalization
The data model requires terminal identifiers to be strings. Non-string
entries (e.g. integer terminals `[1,2,3,4]`) are coerced at ingest:

- if every numeric token is covered by `terminal_aliases` (default
  `1→"1", 2→"2", 3→"3", 4→"n"`), the alias map is applied;
- otherwise — the profiling guard — every token becomes its verbatim
  decimal string and the neutral-identification heuristic decides
  semantics downstream.

Coercion is recorded under `_meta["terminal_coercions"]` and surfaced as
a `W.SPEC.TERMINAL_TYPES` conformance finding. Pass a custom
`terminal_aliases::Dict` to override the convention.

# Raises
- `ArgumentError` if the file cannot be found or is not valid JSON.
- Does **not** validate against the BMOPF JSON Schema here; call
  [`schema_check`](@ref) and [`spec_conformance_check`](@ref) for that.
"""
function parse_bmopf(path::AbstractString; from_string::Bool=false,
                     terminal_aliases::Dict=_DEFAULT_TERMINAL_ALIASES)::Dict{String,Any}
    if from_string
        _parse_bmopf_string(path; terminal_aliases)
    else
        isfile(path) || throw(ArgumentError("File not found: $path"))
        open(path, "r") do io
            _parse_bmopf_io(io; terminal_aliases)
        end
    end
end

function parse_bmopf(io::IO; terminal_aliases::Dict=_DEFAULT_TERMINAL_ALIASES)::Dict{String,Any}
    _parse_bmopf_io(io; terminal_aliases)
end

function _parse_bmopf_io(io::IO; terminal_aliases::Dict=_DEFAULT_TERMINAL_ALIASES)::Dict{String,Any}
    raw = JSON3.read(io, Dict{String,Any})
    _postprocess(raw, terminal_aliases)
end

function _parse_bmopf_string(s::AbstractString;
                             terminal_aliases::Dict=_DEFAULT_TERMINAL_ALIASES)::Dict{String,Any}
    raw = JSON3.read(s, Dict{String,Any})
    _postprocess(raw, terminal_aliases)
end

"""
Post-processing after JSON parse:
- Ensures all nested dicts are `Dict{String,Any}` (JSON3 may return
  typed dicts in some cases).
- Normalizes non-string terminal identifiers to canonical strings.
- Records provenance metadata if not already present.
"""
function _postprocess(raw::Dict{String,Any},
                      terminal_aliases::Dict=_DEFAULT_TERMINAL_ALIASES)::Dict{String,Any}
    _normalize_bmopf!(_deep_convert(raw), terminal_aliases)
end

# Shared ingest boundary for parsed JSON and copied/snapshotted engine input.
# Consumes exchange fields once; safe to call again on a normalized network.
function _normalize_bmopf!(d::Dict{String,Any},
                           terminal_aliases::Dict=_DEFAULT_TERMINAL_ALIASES)::Dict{String,Any}
    d = migrate(d)
    _null_to_no_limit!(d)
    # When the case declares its terminal roles explicitly, honor the labels it
    # uses verbatim: suppress the default numeric `4→"n"` rename so a declared
    # neutral label like "4" survives (the whole point of the explicit block).
    # A caller-supplied alias map is always respected.
    if haskey(d, "terminal_conventions") && terminal_aliases === _DEFAULT_TERMINAL_ALIASES
        terminal_aliases = _IDENTITY_TERMINAL_ALIASES
    end
    n_coerced, mode = _normalize_terminals!(d, terminal_aliases)
    # Stamp parse time if no metadata present
    if !haskey(d, "_meta")
        d["_meta"] = Dict{String,Any}(
            "parsed_at" => string(now())
        )
    end
    if n_coerced > 0
        d["_meta"]["terminal_coercions"] = Dict{String,Any}(
            "n" => n_coerced, "mode" => mode)
    end
    # Restore tool provenance persisted by write_bmopf (meta.provenance) into
    # the in-memory _meta block, so fidelity-loss inventories and migration
    # notes survive a save/load round trip. In-memory _meta keys win.
    prov = get(get(d, "meta", Dict{String,Any}()), "provenance", nothing)
    if prov isa Dict
        for (k, v) in prov
            get!(d["_meta"], k, v)
        end
    end
    # Stamp per-bus neutral terminals from an explicit terminal_conventions block
    # so downstream per-bus resolution honors non-"n" neutral labels (no-op when
    # the roles are only inferred — see _materialize_terminal_roles!).
    _materialize_terminal_roles!(d)
    _materialize_transformer_core_shunts!(d)
    d
end

const _TERMINAL_ARRAY_KEYS = ("terminal_names", "perfectly_grounded_terminals",
                              "terminal_map", "terminal_map_from",
                              "terminal_map_to")

"""
Coerce non-string terminal identifiers (spec requires strings) to canonical
names. If every non-string token is covered by `aliases`, the alias map is
applied (default: 1→"1", 2→"2", 3→"3", 4→"n"); otherwise — the profiling
guard — every token becomes its verbatim decimal string and the standard
`_neutral_terminal` heuristic handles semantics downstream. Returns
(n_coerced, mode).
"""
function _normalize_terminals!(net::Dict{String,Any}, aliases::Dict)
    # collect all non-string tokens first (profiling pass)
    tokens = Set{Any}()
    each_terminal_array(net) do arr
        for t in arr
            t isa AbstractString || push!(tokens, t)
        end
    end
    isempty(tokens) && return (0, "none")
    use_aliases = all(t -> haskey(aliases, t), tokens)
    mode = use_aliases ? "aliases" : "verbatim-string"

    n = 0
    each_terminal_array(net) do arr
        for i in eachindex(arr)
            t = arr[i]
            t isa AbstractString && continue
            arr[i] = use_aliases ? aliases[t] : string(t)
            n += 1
        end
    end
    (n, mode)
end

"""
    each_terminal_array(f, net::Dict{String,Any})

Apply `f` to every terminal-bearing array in the network, in place. An array
qualifies if its key is one of `_TERMINAL_ARRAY_KEYS` (`terminal_names`,
`perfectly_grounded_terminals`, `terminal_map`, `terminal_map_from`,
`terminal_map_to`) on any component instance.

Coverage is driven by `COMPONENT_COLLECTIONS`, plus a dedicated pass over the
transformer subtypes in `TRANSFORMER_SUBTYPES` (whose instances live one level
deeper, under `net["transformer"][subtype][id]`). Components that carry none of
those keys are visited and skipped, so registering a new component type costs
nothing here.

This is the canonical iteration helper for terminal normalization at ingest —
the spec requires terminal identifiers to be strings, and callers use this to
coerce integer terminals that arrive from looser sources.

`f` receives the array itself and may mutate it element-wise.
"""
function each_terminal_array(f, net::Dict{String,Any})
    visit(comp) = begin
        comp isa Dict || return
        for k in _TERMINAL_ARRAY_KEYS
            v = get(comp, k, nothing)
            v isa AbstractVector && f(v)
        end
    end
    for comp_type in COMPONENT_COLLECTIONS
        components = get(net, comp_type, nothing)
        components isa Dict || continue
        foreach(visit, values(components))
    end
    xfmr = get(net, "transformer", nothing)
    if xfmr isa Dict
        for subtype in TRANSFORMER_SUBTYPES
            sub = get(xfmr, subtype, nothing)
            sub isa Dict || continue
            for t in values(sub)
                visit(t)
                # Winding-list (n_winding) transformers carry terminal maps inside
                # windings[i], which the top-level visit does not reach.
                if subtype in WINDING_LIST_SUBTYPES && t isa Dict
                    ws = get(t, "windings", nothing)
                    ws isa AbstractVector && foreach(visit, ws)
                end
            end
        end
    end
    nothing
end

"""
Recursively convert any nested JSON3 objects/arrays into plain
`Dict{String,Any}` and `Vector{Any}` so that callers can use standard
Julia dict operations throughout.
"""
function _deep_convert(@nospecialize(x))
    if x isa Dict
        Dict{String,Any}(string(k) => _deep_convert(v) for (k, v) in x)
    elseif x isa AbstractVector
        Any[_deep_convert(v) for v in x]
    else
        x
    end
end

# Copy programmatic input for normalization in one traversal. Canonicalize
# dictionaries, while retaining concrete numeric/string array types and private
# ownership of arbitrary payloads such as matrices. Only terminal arrays that
# need string coercion are widened so _normalize_terminals! can edit them.
function _copy_for_normalization(x::AbstractDict)
    Dict{String,Any}(string(k) =>
        (string(k) in _TERMINAL_ARRAY_KEYS && v isa AbstractVector &&
         any(t -> !(t isa AbstractString), v) ? Any[deepcopy(t) for t in v] :
         _copy_for_normalization(v)) for (k, v) in x)
end
_copy_for_normalization(x::AbstractVector) = map(_copy_for_normalization, x)
_copy_for_normalization(x) = deepcopy(x)

# ---------------------------------------------------------------------------
# Time-series helpers
# ---------------------------------------------------------------------------

"""
    is_timeseries(net::Dict{String,Any}) -> Bool

Return `true` if the network dict contains a root-level `"time_series"`
collection with at least one entry, *and* at least one component references
it via a `"time_series"` sub-dict.

This follows PMD's convention: a network with a `"time_series"` key but
no component references is treated as a snapshot network.
"""
function is_timeseries(net::Dict{String,Any})::Bool
    ts = get(net, "time_series", nothing)
    ts isa Dict && !isempty(ts) && _any_component_has_ts_ref(net)
end

"""
    _any_component_has_ts_ref(net::Dict{String,Any}) -> Bool

`true` if any component instance carries a non-empty `"time_series"` sub-dict,
i.e. references a root-level series. Used by `is_timeseries` to decide whether a
network is a time-series network at all; a root `"time_series"` collection that
nothing references is treated as a snapshot network (PMD convention).

Scans `TS_COMPONENT_COLLECTIONS`, then the transformer subtypes separately —
`net["transformer"]` is keyed by subtype rather than by instance, so a flat scan
of it would inspect the subtype dicts and never see an instance's references.

Returns on the first reference found; it answers "any?", not "how many?".
"""
function _any_component_has_ts_ref(net::Dict{String,Any})::Bool
    for key in TS_COMPONENT_COLLECTIONS
        components = get(net, key, nothing)
        components isa Dict || continue
        for (_, comp) in components
            comp isa Dict || continue
            ts_ref = get(comp, "time_series", nothing)
            if ts_ref isa Dict && !isempty(ts_ref)
                return true
            end
        end
    end
    # also check nested transformer subtypes
    xfmr = get(net, "transformer", nothing)
    if xfmr isa Dict
        for subtype in TRANSFORMER_SUBTYPES
            sub = get(xfmr, subtype, nothing)
            sub isa Dict || continue
            for (_, comp) in sub
                comp isa Dict || continue
                ts_ref = get(comp, "time_series", nothing)
                if ts_ref isa Dict && !isempty(ts_ref)
                    return true
                end
            end
        end
    end
    false
end

"""
    get_snapshot(net::Dict{String,Any}, t_index::Int) -> Dict{String,Any}

Materialize a snapshot of a time-series network at time step `t_index`
(1-based).

Returns a deep copy of `net` with all `"time_series"` parameter references
resolved to concrete scalar/vector values and all component-level
`"time_series"` sub-dicts removed. The root-level `"time_series"` key is
also removed from the result.

For a network without time series, returns a deep copy unchanged.

References are resolved on every collection in `TS_COMPONENT_COLLECTIONS`, and
on transformers via their subtype keys. `control_profile` is the one component
type deliberately *not* resolved — its scalable values are nested inside
control-law sub-objects, which the resolver cannot reach; see
`TS_COMPONENT_COLLECTIONS`. A time-series reference on a control profile is
therefore left untouched rather than materialized.

PMD convention: time series values are **scaling factors** applied
multiplicatively to the static parameter value:

    resolved_value = static_value * scale_factor[t_index]

A Boolean field (a switch's `open_switch`, an IBR's `grid_forming` or
`dc_link_coupled`) takes a Boolean profile. The product of two Booleans is their
logical AND, so a profile changes a field whose static value is `true` and has no
effect on one whose static value is `false`.

# Raises
- `BoundsError` if `t_index` is out of range for any referenced series.
- `ArgumentError` if the entry at `t_index` of a Boolean field's profile is not
  `true` or `false`, 0 and 1 included (`E.INT.NON_BOOLEAN_VALUE`), or the entry of a
  numeric field's profile is not a number (`E.SCHEMA.TYPE`).
"""
function get_snapshot(net::Dict{String,Any}, t_index::Int)::Dict{String,Any}
    _get_snapshot!(deepcopy(net), t_index)
end

# Resolve an already privately owned network without copying it again.
function _get_snapshot!(snap::Dict{String,Any}, t_index::Int)::Dict{String,Any}
    !is_timeseries(snap) && return snap
    _refuse_non_boolean_values(snap; static=false, t_index)
    _refuse_unreadable_profiles(snap, t_index)

    ts_root = snap["time_series"]

    for key in TS_COMPONENT_COLLECTIONS
        components = get(snap, key, nothing)
        components isa Dict || continue
        for (cid, comp) in components
            comp isa Dict || continue
            _resolve_component_ts!(comp, ts_root, t_index, cid)
        end
    end

    # transformer subtypes
    xfmr = get(snap, "transformer", nothing)
    if xfmr isa Dict
        for subtype in TRANSFORMER_SUBTYPES
            sub = get(xfmr, subtype, nothing)
            sub isa Dict || continue
            for (cid, comp) in sub
                comp isa Dict || continue
                _resolve_component_ts!(comp, ts_root, t_index, cid)
            end
        end
    end

    delete!(snap, "time_series")
    snap
end

function _resolve_component_ts!(comp::Dict{String,Any},
                                ts_root::AbstractDict,
                                t_index::Int,
                                comp_id::AbstractString="")
    ts_refs = get(comp, "time_series", nothing)
    ts_refs isa Dict || return

    for (param, ts_id) in ts_refs
        ts_id = string(ts_id)
        where_ = isempty(comp_id) ? "a component" : "component '$comp_id'"
        haskey(ts_root, ts_id) ||
            throw(ArgumentError(
                "time_series id '$ts_id' (referenced by $where_ for parameter " *
                "'$param') not found in the root-level \"time_series\" collection"))

        ts = ts_root[ts_id]
        values = ts["values"]
        1 <= t_index <= length(values) ||
            throw(BoundsError(values, t_index))

        scale = values[t_index]
        static_val = get(comp, param, nothing)

        if haskey(_NO_LIMIT_VALUE, param) && static_val isa AbstractVector
            # No limit stays no limit, whatever the factor (also zero).
            comp[param] = [_is_unlimited_entry(param, x) ? _NO_LIMIT_VALUE[param] : x * scale
                           for x in static_val]
        elseif static_val isa AbstractVector
            comp[param] = static_val .* scale
        elseif static_val isa Number
            comp[param] = static_val * scale
        else
            # Storing the bare scale factor would silently corrupt units.
            throw(ArgumentError(
                "Time series reference for parameter '$param' (series '$ts_id') " *
                "has no static value on the component to scale. PMD convention " *
                "requires a concrete base value; refusing to materialize snapshot."))
        end
    end

    delete!(comp, "time_series")
    nothing
end

"""
Materialize an explicit transformer terminal-coil shunt as an ordinary bus shunt.
The selected winding keeps its terminal voltage; no impedance referral or ideal
ratio approximation moves the branch across transformer leakage.
"""
function _materialize_transformer_core_shunts!(net::Dict{String,Any})
    roles = _terminal_roles(net)
    buses = get(net, "bus", Dict())
    for (subtype, table) in get(net, "transformer", Dict())
        table isa AbstractDict || continue
        for (name, transformer) in table
            transformer isa AbstractDict || continue
            haskey(transformer, "no_load_shunt") || continue
            shunt = transformer["no_load_shunt"]
            shunt isa AbstractDict || throw(ArgumentError("transformer $name: no_load_shunt must be an object"))
            any(haskey(transformer, key) for key in ("g_no_load", "b_no_load")) &&
                throw(ArgumentError("transformer $name: competing no-load admittance representations"))
            winding = get(shunt, "winding", nothing)
            count = subtype == "n_winding" ? length(get(transformer, "windings", [])) : subtype == "center_tap" ? 3 : 2
            winding isa Integer && !(winding isa Bool) && 1 <= winding <= count ||
                throw(ArgumentError("transformer $name: no-load shunt winding does not exist"))
            g, b = get(shunt, "g", nothing), get(shunt, "b", nothing)
            g isa Real && b isa Real && !(g isa Bool) && !(b isa Bool) && isfinite(g) && isfinite(b) && g >= 0 ||
                throw(ArgumentError("transformer $name: no-load shunt requires nonnegative finite g and finite b"))
            side = winding == 1 ? "from" : "to"
            if subtype == "n_winding"
                w = transformer["windings"][winding]
                bus, terminals = string(w["bus"]), string.(w["terminal_map"])
                delta = uppercase(string(get(w, "configuration", "WYE"))) == "DELTA"
            else
                bus, terminals = string(transformer["bus_" * side]), string.(transformer["terminal_map_" * side])
                delta = subtype == "wye_delta" && winding == 2 || subtype == "delta_wye" && winding == 1
            end
            # A bus can explicitly name a neutral or declare none. Otherwise
            # classify the winding terminals even if the bus record is absent.
            bus_data = get(buses, bus, nothing)
            # The n-winding equations accept only the labels a/b/c and one
            # neutral (`_nw_native_map`) and identify coils by them alone; on
            # such a map the shunt must sit across those same coils. Any other
            # map (labels not yet canonical at parse time) is classified by the
            # declared roles below.
            nw_native = subtype == "n_winding" &&
                all(t -> lowercase(t) in ("a", "b", "c") || _is_convention_neutral(t), terminals) &&
                _nw_native_map(terminals)
            nw_phases, nw_neutral = nw_native ? _nw_phase_terminals(terminals) : (String[], nothing)
            nw_pos = [findfirst(==(p), terminals) for p in nw_phases]
            neutral = if nw_native
                nw_neutral
            elseif bus_data isa AbstractDict && haskey(bus_data, "neutral_terminal")
                bus_data["neutral_terminal"]
            elseif roles.inferred
                _neutral_terminal(terminals)
            else
                _neutral_terminal(terminals, roles.neutral)
            end
            pairs = if subtype == "n_winding" && length(terminals) == 2
                # One coil from the first terminal to the second, whatever the
                # labels or configuration (see `_nw_phase_terminals`).
                [(1, 2)]
            elseif subtype == "center_tap" && winding > 1
                length(terminals) == 3 || throw(ArgumentError("center tap requires three secondary terminals"))
                [(winding - 1, winding)]
            elseif subtype == "open_delta_regulator"
                collect(get(_OPEN_DELTA_YPRIM_PAIRS, get(transformer, "connection", "")) do
                    throw(ArgumentError("open delta regulator requires a supported connection"))
                end)
            elseif delta
                roll = subtype == "n_winding" ? Int(get(w, "delta_roll", 1)) : 1
                pos = nw_native ? nw_pos : collect(eachindex(terminals))
                [(pos[i], pos[_nw_delta_other(i, length(pos), roll)]) for i in eachindex(pos)]
            else
                np = findfirst(==(neutral), terminals)
                if nw_native
                    [(i, np) for i in nw_pos]
                elseif subtype in ("n_winding", "wye_delta", "delta_wye")
                    [(i, np) for i in eachindex(terminals) if i != np]
                else
                    _xfmr_winding_pairs(terminals, np)
                end
            end
            isempty(pairs) && throw(ArgumentError("transformer $name: no-load winding has no coils"))
            matrix = zeros(Float64, length(terminals), length(terminals))
            for (i, j) in pairs
                matrix[i,i] += 1
                if j !== nothing
                    matrix[j,j] += 1
                    matrix[i,j] -= 1
                    matrix[j,i] -= 1
                end
            end
            if neutral !== nothing
                order = vcat(findall(!=(neutral), terminals), findall(==(neutral), terminals))
                terminals = terminals[order]
                matrix = matrix[order, order]
            end
            collection = get!(net, "shunt", Dict{String,Any}())
            base = "powerio_core_$(subtype)_$(name)"
            id = base
            suffix = 0
            while haskey(collection, id)
                suffix += 1
                id = "$(base)_$(suffix)"
            end
            element = Dict{String,Any}("bus" => bus, "terminal_map" => terminals)
            for i in eachindex(terminals), j in eachindex(terminals)
                element["G_$(i)_$(j)"] = Float64(g) * matrix[i,j]
                element["B_$(i)_$(j)"] = Float64(b) * matrix[i,j]
            end
            collection[id] = element
            meta = get!(net, "_meta", Dict{String,Any}())
            records = get!(meta, "explicit_transformer_core_shunts", Dict{String,Any}())
            records["$(lowercase(subtype))/$(lowercase(name))"] = Dict(
                "shunt_id" => id, "transformer_id" => string(name), "subtype" => string(subtype), "source" => deepcopy(shunt))
            delete!(transformer, "no_load_shunt")
        end
    end
    net
end


"""Map materialized core shunts to their owning transformer for loss accounting."""
function _core_shunt_owners(net::Dict{String,Any})
    records = get(get(net, "_meta", Dict()), "explicit_transformer_core_shunts", Dict())
    Dict(string(record["shunt_id"]) => string(record["transformer_id"])
         for record in values(records) if record isa AbstractDict &&
         haskey(record, "shunt_id") && haskey(record, "transformer_id"))
end

# A shallow copy of `net` without the time it was parsed, for hashes that
# identify a case. The stamp is bookkeeping, not model evidence: with it, two
# parses of one file would hash differently. Everything else in `_meta` and
# `meta.provenance` stays. A block that held only the stamp is dropped, so the
# result equals that of a network that was never stamped.
function _without_parse_time(net)
    out = copy(net)
    if get(net, "_meta", nothing) isa AbstractDict
        tool = copy(net["_meta"])
        delete!(tool, "parsed_at")
        isempty(tool) ? delete!(out, "_meta") : (out["_meta"] = tool)
    end
    if get(net, "meta", nothing) isa AbstractDict &&
       get(net["meta"], "provenance", nothing) isa AbstractDict
        meta = copy(net["meta"])
        provenance = copy(meta["provenance"])
        delete!(provenance, "parsed_at")
        isempty(provenance) ? delete!(meta, "provenance") : (meta["provenance"] = provenance)
        out["meta"] = meta
    end
    return out
end
