# augmentation/conductor_snap.jl
#
# Fill linecode and wire_data entries from the standard conductor their name
# identifies (data/conductor_types.toml): the first half of augment_case pass 2, opt-in through
# [augment.conductor_snap], and ConductorSnapEdit for scenario sweeps. A
# snapped rating is the published rating of the named conductor under the
# chosen table's conditions, not a measurement of the installed line; every
# write is recorded in the manifest and in meta.provenance.conductor_snap.
#
# The pass runs before the heuristic thermal pass (augmentation/thermal.jl),
# so a linecode a standard conductor rates is not given an R11-lookup
# estimate; the thermal pass still estimates the rest.

const _CONDUCTOR_SNAP_MODES = ("fill_missing", "replace")
const _CONDUCTOR_SNAP_FIELDS = ("rating", "impedance")
# Impedance fields of a wire_data entry that a standard conductor supplies.
const _CONDUCTOR_WIRE_R_FIELDS = ("r_dc", "alpha_20", "r_ac", "temperature_ref")
const _CONDUCTOR_WIRE_GEOMETRY_FIELDS = ("gmr", "radius")

_conductor_snap_cfg(cfg=_DEFAULT_CONFIG) =
    get(get(cfg, "augment", Dict{String,Any}()), "conductor_snap", Dict{String,Any}())

# A rating table and column of the catalog, checked.
function _check_conductor_rating_column(table, column; region = nothing, library = nothing)
    tables = _conductor_type_table(_conductor_lib_path(library)).tables
    t = get(tables, table, nothing)
    t === nothing && throw(ArgumentError("unknown conductor rating table '$table'; one of " *
        join(sort!(collect(keys(tables))), ", ")))
    haskey(t["columns"], column) || throw(ArgumentError("rating table '$table' has no column " *
        "'$column'; its columns: $(join(sort!(collect(keys(t["columns"]))), ", "))"))
    # A table rates conductors under one operator's or maker's conditions; it
    # applies in its own region and the regions within it.
    region === nothing || _type_region_applies(t["region"], String(region)) ||
        throw(ArgumentError("rating table '$table' applies in region $(t["region"]), " *
                            "not in '$region'; choose a table of the region"))
    nothing
end

function _conductor_snap_options(cfg)
    o = (enabled = get(cfg, "enabled", false) === true,
         region = String(get(cfg, "region", "")),
         series = String.(collect(get(cfg, "series", String[]))),
         rating_table = String(get(cfg, "rating_table", "")),
         rating_column = String(get(cfg, "rating_column", "")),
         mode = String(get(cfg, "mode", "fill_missing")),
         fields = String.(collect(get(cfg, "fields", ["rating"]))),
         temperature_C = Float64(get(cfg, "temperature_C", 75.0)),
         resistance_rtol = Float64(get(cfg, "resistance_rtol", 0.05)),
         temperature_range_C = (Float64(get(cfg, "temperature_min_C", 20.0)),
                                Float64(get(cfg, "temperature_max_C", 90.0))))
    o.enabled || return o
    bad(name, v, ok) = throw(ArgumentError(
        "augment.conductor_snap.$name must be one of $(join(ok, ", ")), got $(repr(v))"))
    o.mode in _CONDUCTOR_SNAP_MODES || bad("mode", o.mode, _CONDUCTOR_SNAP_MODES)
    isempty(o.fields) && throw(ArgumentError(
        "augment.conductor_snap.fields must name at least one of $(join(_CONDUCTOR_SNAP_FIELDS, ", "))"))
    for f in o.fields
        f in _CONDUCTOR_SNAP_FIELDS || bad("fields", f, _CONDUCTOR_SNAP_FIELDS)
    end
    "rating" in o.fields && _check_conductor_rating_column(o.rating_table, o.rating_column;
                                                           region = o.region)
    o
end

# The published current of conductor `cid` in one rating column, or nothing.
function _conductor_column_rating(cid, table, column)
    rs = conductor_ratings(cid; table)
    i = findfirst(r -> r.column == column, rs)
    i === nothing ? nothing : rs[i]
end

# Lines of linecode `lcid` that carry their own i_max, which the OPF uses in
# place of the linecode's.
_lines_with_own_i_max(net, lcid) =
    sort!([String(k) for (k, l) in get(net, "line", Dict())
           if l isa AbstractDict && get(l, "linecode", nothing) == lcid && _conductor_supplied(l, "i_max")])

_conductor_supplied(el, k) = haskey(el, k) && el[k] !== nothing

# Decide the writes for one element without writing: (writes, kept), where a
# write is `field => value` (`nothing` deletes the field) and `kept` gives the
# reason for each field group left alone. `conductors_fit` is the match's
# per-conductor verdict (empty when the resistance was not compared or the
# conductor was chosen by the caller): a conductor of another size, usually a
# reduced neutral, never gets the named conductor's rating.
function _conductor_snap_plan(kind, el, cid, fields, replace_mode, table, column, temperature_C,
                              conductors_fit = Bool[])
    writes = Pair{String,Any}[]; kept = Dict{String,String}()
    if "rating" in fields
        r = _conductor_column_rating(cid, table, column)
        if r === nothing
            kept["rating"] = "$cid has no rating in column '$column' of table '$table'"
        elseif replace_mode || !_conductor_supplied(el, "i_max")
            if kind == "linecode"
                n = _count_conductors(el)
                if all(conductors_fit)
                    push!(writes, "i_max" => fill(r.i_max, n))
                else
                    other = findall(!, conductors_fit)
                    old = get(el, "i_max", nothing)
                    if old isa AbstractVector && length(old) == n && all(x -> x isa Real, old)
                        push!(writes, "i_max" => [k in other ? Float64(old[k]) : r.i_max for k in 1:n])
                        kept["rating_conductors"] = "conductor(s) $(join(other, ", ")) have another " *
                            "resistance than $cid and keep their rating"
                    else
                        kept["rating"] = "conductor(s) $(join(other, ", ")) have another resistance " *
                            "than $cid and no rating of their own; rate the wires of its " *
                            "line_geometry and recompile it, or set i_max"
                    end
                end
            else
                push!(writes, "i_max" => r.i_max)
            end
        else
            kept["rating"] = "i_max is supplied"
        end
    end
    if "impedance" in fields
        if kind == "linecode"
            kept["impedance"] = "a linecode's impedance depends on the line geometry; " *
                                "snap the wire_data of its line_geometry instead"
        else
            w = conductor_wire_data(cid; temperature_C)
            if replace_mode
                for k in (_CONDUCTOR_WIRE_R_FIELDS..., _CONDUCTOR_WIRE_GEOMETRY_FIELDS...)
                    # A value the calculation layer declines is removed, so the
                    # engine's recorded cross-default applies, not a stale value.
                    haskey(w, k) ? push!(writes, k => w[k]) :
                        (haskey(el, k) && push!(writes, k => nothing))
                end
            else
                # Resistance fields go together: r_dc, r_ac and temperature_ref
                # describe one resistance, so they are filled only when the
                # wire states none of them.
                if !any(k -> _conductor_supplied(el, k), ("r_dc", "r_ac"))
                    for k in ("r_dc", "r_ac")
                        haskey(w, k) && push!(writes, k => w[k])
                    end
                    # A supplied coefficient is kept. A supplied reference
                    # temperature describes a resistance the wire does not
                    # state, so it follows the one written: 20 C for an r_dc
                    # without an r_ac.
                    haskey(w, "alpha_20") && !_conductor_supplied(el, "alpha_20") &&
                        push!(writes, "alpha_20" => w["alpha_20"])
                    t = get(w, "temperature_ref", 20.0)
                    haskey(w, "r_dc") && (haskey(w, "temperature_ref") ||
                                          get(el, "temperature_ref", t) != t) &&
                        push!(writes, "temperature_ref" => t)
                else
                    kept["resistance"] = "the wire states a resistance"
                end
                for k in _CONDUCTOR_WIRE_GEOMETRY_FIELDS
                    haskey(w, k) && !_conductor_supplied(el, k) && push!(writes, k => w[k])
                end
            end
        end
    end
    writes, kept
end

function _conductor_snap_record(cid, mode, written, kept, table, column, temperature_C)
    c = conductor_type(cid)
    rec = Dict{String,Any}("status" => isempty(written) ? "unchanged" : "snapped", "conductor" => cid, "series" => c.series,
        "region" => c.region, "mode" => mode, "fields_written" => written, "fields_kept" => kept,
        "basis" => Dict(k => "$(String(b.kind)):$(b.key)" for (k, b) in c.provenance))
    if "i_max" in written
        r = _conductor_column_rating(cid, table, column)
        rec["rating_table"] = table; rec["rating_column"] = column
        rec["rating_conditions"] = r.conditions
        r.conditions_basis === nothing ||
            (rec["rating_conditions_basis"] = "$(String(r.conditions_basis.kind)):$(r.conditions_basis.key)")
        rec["rating_basis"] = "$(String(r.provenance.kind)):$(r.provenance.key)"
    end
    if any(k -> k in written, (_CONDUCTOR_WIRE_R_FIELDS..., _CONDUCTOR_WIRE_GEOMETRY_FIELDS...))
        p = conductor_parameters(cid; temperature_C)
        rec["parameter_model"] = p.model
        rec["parameter_temperature_C"] = temperature_C
        isempty(p.caveats) || (rec["parameter_caveats"] = p.caveats)
    end
    rec
end

function _apply_conductor_snap!(net′::Dict{String,Any}, entries::Vector{TransformEntry},
                                cfg::AbstractDict)
    o = _conductor_snap_options(cfg)
    o.enabled || return nothing
    pool = _conductor_pool(; region = o.region, series = isempty(o.series) ? nothing : o.series)
    records = Dict{String,Any}()
    for kind in _CONDUCTOR_MATCH_KINDS
        coll = get(net′, kind, nothing)
        coll isa AbstractDict || continue
        for id in sort!(collect(keys(coll)))
            el = coll[id]
            el isa AbstractDict || continue
            key = "$kind/$id"
            m = _match_conductor(net′, kind, id, el, pool; temperature_range_C = o.temperature_range_C,
                                 resistance_rtol = o.resistance_rtol)
            if m.status !== :matched
                # An element whose name identifies nothing is the common case
                # and is not recorded; one that names a conductor but cannot be
                # snapped is.
                m.status === :unnamed && continue
                push!(entries, TransformEntry(Symbol(kind), id, "(conductor_snap_skipped)",
                    nothing, nothing, "conductor_snap", :heuristic,
                    "$kind not snapped ($(m.status)): $(m.reason)"))
                records[key] = Dict{String,Any}("status" => String(m.status), "reason" => m.reason)
                continue
            end
            writes, kept = _conductor_snap_plan(kind, el, m.conductor, o.fields, o.mode == "replace",
                                                o.rating_table, o.rating_column, o.temperature_C,
                                                m.conductors_fit)
            rule = "conductor_snap:$(m.conductor)"
            c = conductor_type(m.conductor)
            note = "standard conductor $(c.id) ($(c.series)), identified by name; " *
                   ("i_max" in first.(writes) ?
                    "rating '$(o.rating_column)' of table '$(o.rating_table)'; " : "") *
                   "a published value for the named conductor, not a measurement of this line"
            for (k, v) in writes
                old = get(el, k, nothing)
                v === nothing ? delete!(el, k) : (el[k] = v)
                push!(entries, TransformEntry(Symbol(kind), id, k, old, v, rule, :heuristic, note))
            end
            rec = _conductor_snap_record(m.conductor, o.mode, first.(writes), kept,
                                         o.rating_table, o.rating_column, o.temperature_C)
            own = kind == "linecode" && "i_max" in first.(writes) ? _lines_with_own_i_max(net′, id) : String[]
            isempty(own) || (rec["lines_with_own_i_max"] = own)
            records[key] = rec
        end
    end
    isempty(records) && return nothing
    meta = get!(net′, "meta", Dict{String,Any}())
    prov = get!(meta, "provenance", Dict{String,Any}())
    snap = get!(prov, "conductor_snap", Dict{String,Any}())
    for (key, rec) in records
        # A later run that writes nothing must not erase the record of the
        # conductor whose values the case still carries.
        prior = get(snap, key, nothing)
        if prior isa AbstractDict && get(prior, "status", nothing) == "snapped" &&
           !(rec["status"] == "snapped" && !isempty(rec["fields_written"]))
            continue
        end
        snap[key] = rec
    end
    nothing
end

# ── ConductorSnapEdit ────────────────────────────────────────────────────────

"""
    ConductorSnapEdit(; kind="linecode", ids=:all, conductor=nothing,
                        region=nothing, series=nothing, rating=nothing,
                        fields=["rating"], temperature_C=75,
                        resistance_rtol=0.05, temperature_range_C=(20, 90))

Replace the rating (and, for `wire_data`, the impedance data) of selected
linecodes or wires with those of a
[standard conductor](@ref conductor-type-reference). A [`ScenarioEdit`](@ref)
for [`apply_scenario`](@ref) and [`CaseScenario`](@ref)'s `edits`. Unlike
the opt-in `[augment.conductor_snap]` pass, which fills gaps, the edit
replaces, so that a sweep can ask whether a conclusion depends on which
conductor, or which rating set, the network has.

Selection
---------
- `kind` — `"linecode"` or `"wire_data"`.
- `ids` — an id, a vector of ids, or `:all`. An unknown id raises an
  `ArgumentError`; an explicit id with no usable conductor too. `:all` takes
  every element of `kind`; one with no usable conductor is skipped and
  reported as `I.SCENARIO.EXCLUDED` with `reason` one of `unnamed`,
  `ambiguous`, `inconsistent`, `inapplicable`, `mixed_conductors`,
  `no_rating` or `no_values`.

Which conductor
---------------
- `conductor = nothing` takes the conductor the element's name identifies in
  `region` (see [`match_conductor_type`](@ref), with `series`,
  `resistance_rtol` and `temperature_range_C`).
- `conductor` — a conductor id for every selected element, or a `Dict` from
  element id to conductor id (its keys are then the explicit selection). The
  name is not consulted, and every conductor of a linecode gets the rating.

`rating = (table, column)` names the rating written as `i_max`. In a linecode
matched by name, a conductor whose resistance lies outside the named
conductor's band (a reduced neutral) keeps its own `i_max` entry; if it has
none, the linecode is not rated (`mixed_conductors`). A line's own `i_max`
overrides its linecode's in the OPF, so `W.SCENARIO.LINE_RATING_OVERRIDES`
lists the lines where the written rating has no effect. `fields` takes `"rating"` and, for
`wire_data`, `"impedance"`, which writes the conductor's `r_dc`, `alpha_20`,
`radius`, and the derived `gmr` and `r_ac` at `temperature_C`
([`conductor_wire_data`](@ref)), removing a stored `gmr` or `r_ac` the
calculation layer declines. A wire's values reach a linecode only when
[`compile_linecodes!`](@ref) recompiles it. Each change is a manifest entry with rule
`scenario_conductor_snap:<conductor id>`; the case records the choice under
`meta.provenance.conductor_snap`.

# Example
```julia
summer = CaseScenario(name = "summer rating",
    edits = [ConductorSnapEdit(region = "GB-NGED",
                               rating = ("nged_sd8a3", "pre_fault_summer_50C"))])
winter = CaseScenario(name = "winter rating",
    edits = [ConductorSnapEdit(region = "GB-NGED",
                               rating = ("nged_sd8a3", "pre_fault_winter_50C"))])
```
"""
struct ConductorSnapEdit <: ScenarioEdit
    kind                :: String
    ids                 :: Union{Vector{String},Symbol}
    conductor           :: Union{String,Dict{String,String},Nothing}
    region              :: Union{String,Nothing}
    series              :: Union{Vector{String},Nothing}
    rating              :: Union{Tuple{String,String},Nothing}
    fields              :: Vector{String}
    temperature_C       :: Float64
    resistance_rtol     :: Float64
    temperature_range_C :: Tuple{Float64,Float64}
end
function ConductorSnapEdit(; kind = "linecode", ids = :all, conductor = nothing, region = nothing,
                           series = nothing, rating = nothing, fields = ["rating"],
                           temperature_C = 75.0, resistance_rtol = 0.05,
                           temperature_range_C = (20.0, 90.0))
    str(x, name) = x === nothing ? nothing : x isa Union{AbstractString,Symbol} ? String(x) :
        throw(ArgumentError("$name must be a string, got $(repr(x))"))
    c = conductor === nothing ? nothing :
        conductor isa AbstractDict ? Dict{String,String}(String(k) => String(v) for (k, v) in conductor) :
        str(conductor, "conductor")
    ser = series === nothing ? nothing : series isa AbstractString ? [String(series)] :
          _edit_ids(series, "series")
    ser isa Symbol && throw(ArgumentError("series must be a series name or a vector of them"))
    rt = rating === nothing ? nothing :
         (rating isa Union{Tuple,AbstractVector} && length(rating) == 2) ?
         (String(rating[1]), String(rating[2])) :
         throw(ArgumentError("rating must be a (table, column) pair, got $(repr(rating))"))
    fl = fields isa AbstractString ? [String(fields)] : _edit_ids(fields, "fields")
    fl isa Symbol && throw(ArgumentError("fields must be a vector of field groups"))
    tr = Tuple(Float64.(collect(temperature_range_C)))
    length(tr) == 2 || throw(ArgumentError("temperature_range_C must be a pair"))
    ConductorSnapEdit(String(kind), _edit_ids(ids, "ids"), c, str(region, "region"), ser, rt, fl,
                      _edit_float(temperature_C, "temperature_C"),
                      _edit_float(resistance_rtol, "resistance_rtol"), (tr[1], tr[2]))
end

function _validate_edit(e::ConductorSnapEdit)
    e.kind in _CONDUCTOR_MATCH_KINDS || throw(ArgumentError(
        "ConductorSnapEdit kind must be one of $(join(_CONDUCTOR_MATCH_KINDS, ", ")), got '$(e.kind)'"))
    if e.ids isa Symbol
        e.ids === :all || throw(ArgumentError("ConductorSnapEdit ids must be :all or a vector of ids"))
    else
        isempty(e.ids) && throw(ArgumentError("ConductorSnapEdit ids must not be empty"))
        allunique(e.ids) || throw(ArgumentError("ConductorSnapEdit ids contains duplicates"))
    end
    isempty(e.fields) && throw(ArgumentError("ConductorSnapEdit fields must not be empty"))
    for f in e.fields
        f in _CONDUCTOR_SNAP_FIELDS || throw(ArgumentError(
            "ConductorSnapEdit fields must be among $(join(_CONDUCTOR_SNAP_FIELDS, ", ")), got $(repr(f))"))
    end
    if "rating" in e.fields
        e.rating === nothing && throw(ArgumentError(
            "ConductorSnapEdit needs rating = (table, column) to write a rating"))
        _check_conductor_rating_column(e.rating...; region = e.region)
    end
    "impedance" in e.fields && e.kind == "linecode" && throw(ArgumentError(
        "ConductorSnapEdit cannot write a linecode's impedance: it depends on the line geometry; " *
        "use kind = \"wire_data\""))
    if e.conductor === nothing
        e.region === nothing && throw(ArgumentError(
            "ConductorSnapEdit needs a region to match conductors by name, or a conductor"))
        _conductor_pool(; region = e.region, series = e.series)
    else
        for cid in (e.conductor isa Dict ? values(e.conductor) : (e.conductor,))
            haskey(_conductor_type_table(_CONDUCTOR_TYPES_PATH).conductors, cid) ||
                throw(ArgumentError("unknown standard conductor '$cid'"))
        end
    end
    0 <= e.resistance_rtol < 1 || throw(ArgumentError("ConductorSnapEdit resistance_rtol must be in [0, 1)"))
    e.temperature_range_C[1] <= e.temperature_range_C[2] ||
        throw(ArgumentError("ConductorSnapEdit temperature_range_C must be increasing"))
    nothing
end

_reason_hint(::ConductorSnapEdit, r::AbstractString) =
    r == "unnamed" ? "the name identifies no standard conductor; pass conductor" :
    r == "ambiguous" ? "pass series, or conductor" :
    r == "inconsistent" ? "the resistance contradicts the name; check the data, or pass conductor" :
    r == "inapplicable" ? "the wire is a cable; the catalog holds bare overhead conductors" :
    r == "mixed_conductors" ? "a conductor has another resistance and no rating of its own; set the " *
                              "linecode's i_max first, or pass conductor to rate every conductor alike" :
    r == "no_rating" ? "the conductor has no rating in the chosen column" :
    r == "no_values" ? "the conductor supplies none of the selected fields" : ""

function _plan_edit(net, e::ConductorSnapEdit, plan::_ScenarioPlan)
    _validate_edit(e)
    coll = get(net, e.kind, Dict())
    all_ = sort!([String(k) for (k, v) in coll if v isa AbstractDict])
    explicit = e.ids isa Vector || e.conductor isa Dict
    names = e.ids isa Vector ? e.ids : e.conductor isa Dict ? sort!(collect(keys(e.conductor))) : all_
    for n in names
        n in all_ || throw(ArgumentError("no $(e.kind) '$n'"))
    end
    if e.conductor isa Dict && e.ids isa Vector
        Set(keys(e.conductor)) == Set(e.ids) || throw(ArgumentError(
            "ConductorSnapEdit conductor keys must name the elements of ids"))
    end
    pool = e.conductor === nothing ? _conductor_pool(; region = e.region, series = e.series) : nothing
    hidden = Dict{String,Vector{String}}()
    writes = _FieldWrite[]; selected = String[]; choices = Dict{String,Any}[]
    table, column = e.rating === nothing ? ("", "") : e.rating
    for id in names
        el = coll[id]
        key = "$(e.kind)/$id"
        cid = e.conductor isa Dict ? e.conductor[id] : e.conductor
        if e.kind == "wire_data" && get(el, "kind", "overhead") != "overhead"
            _scenario_reject!(plan, e, explicit, e.kind, id, "inapplicable")
            continue
        end
        conductors_fit = Bool[]
        if cid === nothing
            m = _match_conductor(net, e.kind, id, el, pool; temperature_range_C = e.temperature_range_C,
                                 resistance_rtol = e.resistance_rtol)
            if m.status !== :matched
                _scenario_reject!(plan, e, explicit, e.kind, id, String(m.status))
                continue
            end
            cid = m.conductor
            conductors_fit = m.conductors_fit
        end
        tw, kept = _conductor_snap_plan(e.kind, el, cid, e.fields, true, table, column, e.temperature_C,
                                        conductors_fit)
        # A requested rating the conductor lacks rejects the element, even
        # when other fields could be written: a sweep over rating columns must
        # not mix rated and unrated elements silently.
        if isempty(tw) || ("rating" in e.fields && haskey(kept, "rating"))
            _scenario_reject!(plan, e, explicit, e.kind, id,
                              !haskey(kept, "rating") ? "no_values" :
                              _conductor_column_rating(cid, table, column) === nothing ? "no_rating" :
                              "mixed_conductors")
            continue
        end
        rule = "scenario_conductor_snap:$cid"
        how = e.conductor === nothing ? "identified by name" : "chosen"
        note = "$(plan.name): standard conductor $cid, $how" *
               (e.rating === nothing ? "" : "; rating '$column' of table '$table'")
        for (k, v) in tw
            push!(writes, _FieldWrite([e.kind, id, k], v === nothing ? _DELETE_FIELD : v))
            push!(plan.entries, TransformEntry(Symbol(e.kind), id, k, deepcopy(get(el, k, nothing)),
                                               deepcopy(v), rule, :heuristic, note))
        end
        rec = _conductor_snap_record(cid, "scenario", first.(tw), kept, table, column, e.temperature_C)
        rec["scenario"] = plan.name
        old = get(get(get(get(net, "meta", Dict()), "provenance", Dict()), "conductor_snap", Dict()), key, nothing)
        push!(writes, _FieldWrite(["meta", "provenance", "conductor_snap", key], rec))
        push!(plan.entries, TransformEntry(:meta, "provenance.conductor_snap", key,
            deepcopy(old), deepcopy(rec), rule, :heuristic, "$(plan.name): record of the conductor chosen"))
        if e.kind == "linecode" && "rating" in e.fields
            own = _lines_with_own_i_max(net, id)
            isempty(own) || (hidden[id] = own)
        end
        push!(selected, key)
        push!(choices, Dict{String,Any}("element" => key, "conductor" => cid, "how" => how))
    end
    if !isempty(hidden)
        n = sum(length, values(hidden))
        push!(plan.findings, Finding(WARNING, "W.SCENARIO.LINE_RATING_OVERRIDES", :scenario,
            :linecode, nothing,
            "$n line(s) carry their own i_max, which the OPF uses in place of the rating " *
            "ConductorSnapEdit wrote on their linecode ($(join(sort!(collect(keys(hidden))), ", "))): " *
            "the edit does not change their limit. Remove the lines' i_max to use the linecode's.",
            Dict{String,Any}("edit" => "ConductorSnapEdit", "edit_index" => plan.edit_index,
                             "lines" => hidden)))
    end
    push!(plan.selections, Dict{String,Any}("edit" => "ConductorSnapEdit", "selected" => selected,
                                            "explicit" => explicit, "choices" => choices))
    writes
end
