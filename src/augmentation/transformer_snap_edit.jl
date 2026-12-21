# augmentation/transformer_snap_edit.jl
#
# TransformerSnapEdit: a scenario edit that makes selected transformers one
# chosen reference unit (data/transformer_types.toml). Unlike augment_case
# pass 7, which fills gaps in one case, the edit deliberately replaces the
# transformer data, so that a sweep over scenarios (run_case_sweep) can ask
# whether a conclusion depends on which plausible unit is installed.

const _SNAP_PICKS = (:match, :lowest_uk, :highest_uk)

"""
    TransformerSnapEdit(; transformer_ids=:all, region=nothing, pick=:match,
                          unit=nothing, series=nothing, mounting=nothing,
                          fields=["leakage", "no_load"], half_winding_rule="unit",
                          rating_mismatch=:skip, voltage_rtol=0.03)

Replace the data of selected transformers with those of a
[reference unit](@ref transformer-unit-reference). A [`ScenarioEdit`](@ref)
for [`apply_scenario`](@ref) and [`CaseScenario`](@ref)'s `edits`.

Selection
---------
- `transformer_ids` — a transformer id, a vector of ids, or `:all`. An id is
  looked up across the `single_phase`, `center_tap`, `wye_delta` and
  `delta_wye` subtypes; write `"<subtype>/<id>"` for an id that two of them
  use. An unknown or ambiguous id, or an explicit id with no usable unit,
  raises an `ArgumentError`. `:all` takes every transformer of those
  subtypes (other subtypes, such as `n_winding`, are not considered); one with
  no usable unit is skipped and reported as `I.SCENARIO.EXCLUDED` with
  `reason` one of `not_applicable`, `no_match`, `ambiguous`, `off_series`,
  `unit_incompatible`, `unit_off_rating` or `unit_states_no_values`. The
  selection records each
  transformer as `"<subtype>/<id>"`.

Which unit
----------
- `pick = :match` takes the unit [`match_transformer_unit`](@ref) returns for
  `region`, `series`, `mounting`, `voltage_rtol` and `rating_mismatch`.
- `pick = :lowest_uk` or `:highest_uk` takes, among the compatible units of
  `region` at the transformer's rating (or, with `rating_mismatch = :per_unit`
  and no unit at that rating, at the nearest rating), the one with the
  smallest or largest impedance ``u_k``. Ties are broken by the smaller or
  larger load loss, then by id, so the two picks also bound the load loss
  among units of equal impedance. Ambiguity between series does not matter
  here. The picks bound ``u_k`` and, at equal ``u_k``, the load loss; they do
  not bound every quantity computed from them (the voltage drop at a low
  power factor depends on the reactance, which falls as the resistance rises).
- `unit` — a unit id for every selected transformer, or a `Dict` from
  transformer id (or `"<subtype>/<id>"`) to unit id (its keys are then the
  explicit selection). The
  unit must have the transformer's subtype, frequency (when the case states
  one) and voltages within `voltage_rtol`, and its rating unless
  `rating_mismatch = :per_unit`. `region` and `pick` are then not used.

Every selected transformer receives the unit's whole set for `fields`
(`"leakage"`, `"no_load"`, `"taps"`), converted by
[`transformer_unit_parameters`](@ref) with `half_winding_rule`. Fields the set
supersedes (the legacy lumped `r_series`/`x_series`, a separate second leg,
and an explicit `no_load_shunt` when the unit states both its no-load loss and
its no-load current) are removed; a field the unit does not state keeps
its value, and a stored `tap` outside the unit's range keeps the tap range
out. A transformer on which the unit would change nothing (its unit states
none of the selected values) is skipped with reason `unit_states_no_values`,
so that a sweep cannot mistake an unchanged case for an insensitive one. Each
change is a manifest entry for component `"<subtype>/<id>"` with rule
`scenario_transformer_snap:<unit id>` and confidence `:heuristic`; the
selection's `"choices"` give the unit chosen for each transformer, and the case
records it under `meta.provenance.transformer_snap`.

A snapped unit is a plausible unit of its region, not the installed one. The
edit does not change ratings, voltages, vector groups, taps outside `fields`,
or anything else in the case.

# Example
```julia
low  = CaseScenario(name = "lowest uk",
                    edits = [TransformerSnapEdit(region = "AU-QLD", pick = :lowest_uk)])
high = CaseScenario(name = "highest uk",
                    edits = [TransformerSnapEdit(region = "AU-QLD", pick = :highest_uk)])
rows = run_case_sweep(net, [low, high]; solve = n -> solve_pf(n; optimizer = Ipopt.Optimizer))
```
"""
struct TransformerSnapEdit <: ScenarioEdit
    transformer_ids   :: Union{Vector{String},Symbol}
    region            :: Union{String,Nothing}
    pick              :: Symbol
    unit              :: Union{String,Dict{String,String},Nothing}
    series            :: Union{Vector{String},Nothing}
    mounting          :: Union{String,Nothing}
    fields            :: Vector{String}
    half_winding_rule :: String
    rating_mismatch   :: Symbol
    voltage_rtol      :: Float64
end
function TransformerSnapEdit(; transformer_ids=:all, region=nothing, pick::Symbol=:match,
                             unit=nothing, series=nothing, mounting=nothing,
                             fields=["leakage", "no_load"], half_winding_rule="unit",
                             rating_mismatch::Symbol=:skip, voltage_rtol=0.03)
    str(x, name) = x === nothing ? nothing : x isa Union{AbstractString,Symbol} ? String(x) :
        throw(ArgumentError("$name must be a string, got $(repr(x))"))
    u = unit === nothing ? nothing :
        unit isa AbstractDict ? Dict{String,String}(String(k) => String(v) for (k, v) in unit) :
        str(unit, "unit")
    ser = series === nothing ? nothing : series isa AbstractString ? [String(series)] :
          _edit_ids(series, "series")
    ser isa Symbol && throw(ArgumentError("series must be a series name or a vector of them, got $(repr(series))"))
    fl = fields isa AbstractString ? [String(fields)] : _edit_ids(fields, "fields")
    fl isa Symbol && throw(ArgumentError("fields must be a vector of field groups"))
    TransformerSnapEdit(_edit_ids(transformer_ids, "transformer_ids"), str(region, "region"),
                        pick, u, ser, str(mounting, "mounting"), fl,
                        String(half_winding_rule), rating_mismatch,
                        _edit_float(voltage_rtol, "voltage_rtol"))
end

function _validate_edit(e::TransformerSnapEdit)
    if e.transformer_ids isa Symbol
        e.transformer_ids === :all ||
            throw(ArgumentError("TransformerSnapEdit transformer_ids must be :all or a vector of ids"))
    else
        isempty(e.transformer_ids) && throw(ArgumentError("TransformerSnapEdit transformer_ids must not be empty"))
        allunique(e.transformer_ids) ||
            throw(ArgumentError("TransformerSnapEdit transformer_ids contains duplicates"))
    end
    e.pick in _SNAP_PICKS || throw(ArgumentError(
        "TransformerSnapEdit pick must be one of $(join(repr.(_SNAP_PICKS), ", ")), got :$(e.pick)"))
    if e.unit === nothing
        _check_unit_region(e.region)
    else
        e.pick === :match || throw(ArgumentError("TransformerSnapEdit takes a unit or a pick, not both"))
        for uid in (e.unit isa Dict ? values(e.unit) : (e.unit,))
            haskey(_transformer_type_table(), uid) ||
                throw(ArgumentError("unknown reference transformer unit '$uid'"))
        end
    end
    isempty(e.fields) && throw(ArgumentError("TransformerSnapEdit fields must not be empty"))
    for f in e.fields
        f in _SNAP_FIELD_GROUPS || throw(ArgumentError(
            "TransformerSnapEdit fields must be among $(join(_SNAP_FIELD_GROUPS, ", ")), got $(repr(f))"))
    end
    e.half_winding_rule in _HALF_WINDING_RULES || throw(ArgumentError(
        "TransformerSnapEdit half_winding_rule must be one of $(join(_HALF_WINDING_RULES, ", "))"))
    e.rating_mismatch in (:skip, :per_unit) ||
        throw(ArgumentError("TransformerSnapEdit rating_mismatch must be :skip or :per_unit"))
    0 < e.voltage_rtol < 1 ||
        throw(ArgumentError("TransformerSnapEdit voltage_rtol must be in (0, 1)"))
    nothing
end

_reason_hint(::TransformerSnapEdit, r::AbstractString) =
    r == "ambiguous" ? "pass series or mounting, or pick :lowest_uk or :highest_uk" :
    r == "off_series" ? "pass rating_mismatch = :per_unit to use the nearest rating" :
    r == "no_match" ? "no unit of the region has this subtype, frequency and voltages" :
    r == "not_applicable" ? "the transformer cannot be compared with a reference unit" :
    r == "unit_incompatible" ? "the unit's subtype, frequency or voltages differ from the transformer's" :
    r == "unit_off_rating" ? "pass rating_mismatch = :per_unit to transfer the unit's per-unit values" :
    r == "unit_states_no_values" ? "the unit states none of the selected fields' values; choose other fields or another unit" : ""

# Every transformer of the snappable subtypes as (subtype, id), sorted.
function _snap_edit_all(net)
    xs = get(net, "transformer", Dict())
    out = Tuple{String,String}[]
    for st in _UNIT_MATCH_SUBTYPES
        coll = get(xs, st, nothing)
        coll isa AbstractDict || continue
        for (id, t) in coll
            t isa AbstractDict && push!(out, (st, String(id)))
        end
    end
    sort!(out)
end

# Resolve one selected name, `id` or `"<subtype>/<id>"`, to (subtype, id). An
# id that itself contains "/" is taken as an id first.
function _snap_edit_resolve(all_, name)
    if occursin('/', name) && !any(p -> p[2] == name, all_)
        st, id = split(name, '/'; limit=2)
        (String(st), String(id)) in all_ && return (String(st), String(id))
        throw(ArgumentError("no $st transformer '$id' (TransformerSnapEdit selects " *
                            "$(join(_UNIT_MATCH_SUBTYPES, ", ")))"))
    end
    hits = [p for p in all_ if p[2] == name]
    isempty(hits) && throw(ArgumentError(
        "no $(join(_UNIT_MATCH_SUBTYPES, ", ")) transformer '$name'"))
    length(hits) > 1 && throw(ArgumentError(
        "transformer id '$name' is used by $(join(first.(hits), " and ")); select " *
        join(["\"$(p[1])/$name\"" for p in hits], " or ")))
    only(hits)
end

# The unit for one transformer: (unit record, rating transfer, nothing) or
# (nothing, false, reason).
function _snap_edit_unit(net, e, subtype, id, t, uid, pool)
    if uid !== nothing
        u = transformer_unit(uid)
        why = _unit_inapplicable_reason(net, subtype, t)
        why === nothing || return (nothing, false, "not_applicable")
        ev = _unit_evidence(u, net, subtype, t, e.voltage_rtol)
        _unit_compatible(ev) || return (nothing, false, "unit_incompatible")
        ev["rating"].ok && return (u, false, nothing)
        e.rating_mismatch === :per_unit || return (nothing, false, "unit_off_rating")
        return (u, true, nothing)
    end
    m = _match_unit(net, subtype, id, t; pool, voltage_rtol=e.voltage_rtol,
                    rating_mismatch=e.rating_mismatch)
    if e.pick === :match
        m.status === :matched || return (nothing, false, String(m.status))
        return (transformer_unit(m.unit), m.rating_transfer, nothing)
    end
    # Bracketing picks: every compatible unit at the rating, or at the nearest
    # rating when the transfer is allowed; series ambiguity does not matter.
    m.status in (:not_applicable, :no_match) && return (nothing, false, String(m.status))
    compat = [transformer_unit(c.unit) for c in m.candidates if c.compatible]
    S = Float64(t["s_rating"])
    at = filter(u -> isapprox(u.s_rating_VA, S; rtol=_UNIT_RATING_RTOL), compat)
    transfer = false
    if isempty(at)
        e.rating_mismatch === :per_unit || return (nothing, false, "off_series")
        # The nearest rating by ratio, as in matching; two equally near ratings
        # leave the transfer undefined. Series or mounting ambiguity at that
        # rating does not matter: the pick chooses among all its units.
        d = Dict(r => abs(log(r / S)) for r in unique(getfield.(compat, :s_rating_VA)))
        dmin = minimum(values(d))
        near = [r for (r, x) in d if isapprox(x, dmin; rtol=_UNIT_RATING_RTOL)]
        length(near) == 1 || return (nothing, false, "ambiguous")
        at = filter(u -> u.s_rating_VA == only(near), compat)
        transfer = true
    end
    # A unit with no load loss writes no leakage (its X/R is unknown), so it
    # ranks after the units with one at the same impedance.
    noloss(u) = u.pk_W === nothing ? 1 : 0
    loss(u) = u.pk_W === nothing ? 0.0 : u.pk_W
    key(u) = e.pick === :lowest_uk ? (u.uk_pu, noloss(u), loss(u), u.id) :
                                     (-u.uk_pu, noloss(u), -loss(u), u.id)
    (first(sort(at; by=key)), transfer, nothing)
end

function _plan_edit(net, e::TransformerSnapEdit, plan::_ScenarioPlan)
    _validate_edit(e)
    all_ = _snap_edit_all(net)
    explicit = e.transformer_ids isa Vector || e.unit isa Dict
    names = e.transformer_ids isa Vector ? e.transformer_ids :
            e.unit isa Dict ? sort!(collect(keys(e.unit))) : nothing
    # (subtype, id, name in the edit's parameters)
    candidates = names === nothing ? [(st, id, "$st/$id") for (st, id) in all_] :
                 [(_snap_edit_resolve(all_, n)..., n) for n in names]
    keys_ = ["$(c[1])/$(c[2])" for c in candidates]
    allunique(keys_) || throw(ArgumentError(
        "TransformerSnapEdit selects a transformer twice: $(join(unique(filter(k -> count(==(k), keys_) > 1, keys_)), ", "))"))
    # A per-transformer unit, keyed by the resolved transformer, so that "t1"
    # and "center_tap/t1" name the same one.
    unitmap = e.unit isa Dict ?
        Dict("$(r[1])/$(r[2])" => uid for (n, uid) in e.unit for r in (_snap_edit_resolve(all_, n),)) :
        nothing
    if unitmap !== nothing
        length(unitmap) == length(e.unit) || throw(ArgumentError(
            "TransformerSnapEdit unit names one transformer twice"))
        Set(keys(unitmap)) == Set(keys_) ||
            throw(ArgumentError("TransformerSnapEdit unit keys must name the transformers of transformer_ids"))
    end
    # One pool for the whole edit: its filtering does not depend on the transformer.
    pool = e.unit === nothing ?
        _unit_pool(; region=e.region, series=e.series, mounting=e.mounting) : nothing
    writes = _FieldWrite[]
    selected = String[]
    choices = Dict{String,Any}[]
    for (subtype, id, name) in candidates
        t = net["transformer"][subtype][id]
        key = "$subtype/$id"
        uid = unitmap !== nothing ? unitmap[key] : e.unit
        u, transfer, reason = _snap_edit_unit(net, e, subtype, id, t, uid, pool)
        if reason !== nothing
            _scenario_reject!(plan, e, explicit, "transformer", "$subtype/$id", reason)
            continue
        end
        params = transformer_unit_parameters(u, t, subtype; net, half_winding_rule=e.half_winding_rule)
        tw, kept = _snap_plan(t, params.fields, e.fields, true, false)
        if isempty(tw)
            _scenario_reject!(plan, e, explicit, "transformer", key, "unit_states_no_values")
            continue
        end
        rule = "scenario_transformer_snap:$(u.id)"
        pickname = e.unit === nothing ? String(e.pick) : "unit"
        note = "$(plan.name): reference unit $(u.id) ($(u.series), $(u.region)), pick $pickname; " *
               (transfer ? "per-unit values of the $(u.s_rating_VA / 1e3) kVA unit on this " *
                           "transformer's $(Float64(t["s_rating"]) / 1e3) kVA rating; " : "") *
               (params.rule === nothing ? "" : "half-winding rule $(params.rule); ") *
               (params.note === nothing ? "" : "$(params.note); ") *
               "a plausible unit of the region, not the installed one"
        for (k, v) in tw
            push!(writes, _FieldWrite(["transformer", subtype, id, k], v === nothing ? _DELETE_FIELD : v))
            push!(plan.entries, TransformEntry(:transformer, key, k, deepcopy(get(t, k, nothing)),
                                               deepcopy(v), rule, :heuristic, note))
        end
        rec = Dict{String,Any}(
            "status" => "snapped", "unit" => u.id, "series" => u.series, "region" => u.region,
            "mode" => "scenario", "scenario" => plan.name, "pick" => pickname,
            "rating_transfer" => transfer, "unit_s_rating_VA" => u.s_rating_VA,
            "half_winding_rule" => params.rule, "fields_written" => first.(tw),
            "fields_kept" => kept,
            "basis" => Dict(k => "$(String(b.kind)):$(b.key)" for (k, b) in u.provenance))
        params.note === nothing || (rec["fallback"] = params.note)
        old = get(get(get(get(net, "meta", Dict()), "provenance", Dict()), "transformer_snap", Dict()), key, nothing)
        push!(writes, _FieldWrite(["meta", "provenance", "transformer_snap", key], rec))
        push!(plan.entries, TransformEntry(:meta, "provenance.transformer_snap", key,
            deepcopy(old), deepcopy(rec), rule, :heuristic, "$(plan.name): record of the unit chosen"))
        push!(selected, key)
        push!(choices, Dict{String,Any}("transformer" => key, "unit" => u.id, "pick" => pickname,
                                        "uk_pu" => u.uk_pu, "rating_transfer" => transfer))
    end
    push!(plan.selections, Dict{String,Any}("edit" => "TransformerSnapEdit", "selected" => selected,
                                            "explicit" => explicit, "choices" => choices))
    writes
end
