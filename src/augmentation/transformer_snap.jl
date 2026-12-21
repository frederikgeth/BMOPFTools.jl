# augmentation/transformer_snap.jl
#
# Snap a case's transformers to reference units (data/transformer_types.toml):
# augment_case pass 7, opt-in through [augment.transformer_snap]. A snapped
# value describes a plausible real unit of the declared region, not the unit
# installed in the network; every write is recorded in the manifest and in
# meta.provenance.transformer_snap.

const _SNAP_MODES = ("fill_missing", "replace")
const _SNAP_FIELD_GROUPS = ("leakage", "no_load", "taps")
const _HALF_WINDING_RULES = ("unit", "kersting_interlaced", "rh15_xh20")

const _SNAP_R_FIELDS = ("r_series_from", "r_series_to")
const _SNAP_X_FIELDS = ("x_series_from", "x_series_to")
# Leakage fields a replacement removes because the written set supersedes them:
# the legacy lumped wye-side pair and a center_tap's separate second leg.
const _SNAP_SUPERSEDED = ("r_series", "x_series", "r_series_to_2", "x_series_to_2")

# Star arms of a center_tap unit in per unit: zh on v_nom_from²/S, zl on
# v_nom_to²/S (each leg, equal legs). With these bases the full-winding test
# (primary to both legs in series) measures zh + zl/2 and the half-winding test
# (primary to one leg, the other open) measures zh + zl.
#
# - "kersting_interlaced": zh = 0.5r + j0.8x, zl = r + j0.4x, the interlaced
#   split of Kersting, Distribution System Modeling and Analysis, §8.2, which
#   gives a half-winding impedance of 1.5r + j1.2x.
# - "rh15_xh20": half winding 1.5r + j2.0x, a manufacturer's rule of thumb
#   with no utility or standard source; then zl = r + j2x and zh = 0.5r.
# - "unit": the resistance split of both rules (zh = 0.5r, zl = r) with the
#   reactance split that reproduces the unit's own half-winding impedance:
#   zh = 0.5r + j(2 − s)x, zl = r + j2(s − 1)x with s = √(uk_half² − 2.25r²)/x.
#   It needs 1 ≤ s ≤ 2 (no negative arm reactance) and falls back to
#   "kersting_interlaced" otherwise, or when the unit states no half-winding
#   impedance; the fallback is recorded.
function _center_tap_arms(u, rule, r, x)
    if rule == "unit"
        if u.uk_half_pu === nothing
            zh, zl, _, _ = _center_tap_arms(u, "kersting_interlaced", r, x)
            return zh, zl, "kersting_interlaced", "the unit states no half-winding impedance"
        end
        d = u.uk_half_pu^2 - 2.25r^2
        if !(d > 0 && x > 0)
            zh, zl, _, _ = _center_tap_arms(u, "kersting_interlaced", r, x)
            return zh, zl, "kersting_interlaced",
                "the unit's half-winding impedance is not above its half-winding resistance 1.5r"
        end
        s = sqrt(d) / x
        if !(1 <= s <= 2)
            zh, zl, _, _ = _center_tap_arms(u, "kersting_interlaced", r, x)
            return zh, zl, "kersting_interlaced",
                "the unit's half-winding impedance needs a negative arm reactance"
        end
        return complex(0.5r, (2 - s) * x), complex(r, 2(s - 1) * x), "unit", nothing
    elseif rule == "kersting_interlaced"
        return complex(0.5r, 0.8x), complex(r, 0.4x), rule, nothing
    elseif rule == "rh15_xh20"
        return complex(0.5r, 0.0), complex(r, 2x), rule, nothing
    end
    throw(ArgumentError("half_winding_rule must be one of $(join(_HALF_WINDING_RULES, ", ")), got $(repr(rule))"))
end

"""
    transformer_unit_parameters(unit, transformer, subtype; net=nothing,
                                half_winding_rule="unit") -> NamedTuple

The fields of reference unit `unit` (an id or a record from
[`transformer_unit`](@ref)) written on the bases of `transformer`, a BMOPF
transformer record of `subtype`: its `s_rating`, `v_nom_from` and `v_nom_to`.
The unit's per-unit values are used, so the result reproduces the unit when
the ratings and voltages match, and is a per-unit transfer when they do not
(no voltage check is made here; [`match_transformer_unit`](@ref) makes one). Returns
`(fields, rule, note)`: `fields` maps field names to values, `rule` is the
half-winding rule applied (`nothing` except for `center_tap`) and `note`
explains a fallback.

- **Leakage** (`r/x_series_from`, `r/x_series_to`, Ω): for `single_phase`,
  `wye_delta` and `delta_wye` the unit's resistance `r = Pk/S` and reactance
  `x = √(uk² − r²)` are split equally between the windings in per unit, each
  on its own base `v_nom²/s_rating` (a delta winding's per-phase equivalent and
  a wye coil both use the line-to-line voltage). For `center_tap` the star arms
  follow `half_winding_rule` (see below); the two legs are equal.
- **No-load** (`g_no_load`, `b_no_load`, S): `g = P0/V²` and
  `b = −√(I0² − (P0/S)²)·S/V²`, the reactive part of the no-load current
  `I0` (the loss component is `P0/S`; without a no-load loss, `b = −I0·S/V²`),
  where `V` is the voltage of the excited coils as the
  data model defines `g/b_no_load` (the wye coil's phase-to-neutral voltage for
  `delta_wye`, the delta coil's line-to-line voltage for `wye_delta`, the coil
  voltage for `single_phase`, the leg voltage for `center_tap`), as
  [`from_dss`](@ref) converts OpenDSS `%noloadloss` and `%imag`. A value
  the unit does not give is left out.
- **Taps** (`tap_min`, `tap_max`): the unit's off-circuit range on the primary.

Half-winding rules for `center_tap`, with `r` and `x` the full-winding
resistance and reactance:

- `"unit"` (default): reproduces the unit's stated half-winding impedance with
  the resistance split `0.5r` (primary) and `r` (each leg); falls back to
  `"kersting_interlaced"` when the unit states none or it cannot be reproduced
  without a negative reactance, and `note` says so;
- `"kersting_interlaced"`: primary `0.5r + j0.8x`, each leg `r + j0.4x`
  (interlaced secondary; half-winding impedance `1.5r + j1.2x`);
- `"rh15_xh20"`: half-winding impedance `1.5r + j2.0x`, a manufacturer's rule
  of thumb. No utility document or standard read for the library states it,
  and it overestimates every unit that publishes a half-winding value, so use
  it only to reproduce a study that used it.

A unit without a load loss gives no leakage, since its X/R is unknown.
Throws an `ArgumentError` for a subtype other than the four above, a single-phase
bank, or missing voltages or rating (`net` resolves a `single_phase` record's
neutral labels).
"""
function transformer_unit_parameters(unit, t::AbstractDict, subtype::AbstractString;
                                     net=nothing, half_winding_rule::AbstractString="unit")
    u = unit isa AbstractString ? transformer_unit(unit) : unit
    subtype = String(subtype)
    why = _unit_inapplicable_reason(net === nothing ? Dict{String,Any}() : net, subtype, t)
    why === nothing || throw(ArgumentError("cannot apply a reference unit: $why"))
    u.subtype == subtype ||
        throw(ArgumentError("unit $(u.id) is a $(u.subtype) unit, not $subtype"))
    String(half_winding_rule) in _HALF_WINDING_RULES ||
        throw(ArgumentError("half_winding_rule must be one of $(join(_HALF_WINDING_RULES, ", ")), got $(repr(half_winding_rule))"))
    S = Float64(t["s_rating"]); vf = Float64(t["v_nom_from"]); vt = Float64(t["v_nom_to"])
    zbf, zbt = vf^2 / S, vt^2 / S
    fields = Dict{String,Float64}()
    rule = nothing; note = nothing
    if u.r_pu !== nothing
        r, x = u.r_pu, u.x_pu
        if subtype == "center_tap"
            zh, zl, rule, note = _center_tap_arms(u, String(half_winding_rule), r, x)
        else
            zh, zl = complex(r / 2, x / 2), complex(r / 2, x / 2)
        end
        fields["r_series_from"] = real(zh) * zbf; fields["x_series_from"] = imag(zh) * zbf
        fields["r_series_to"] = real(zl) * zbt;   fields["x_series_to"] = imag(zl) * zbt
    end
    labels = _pmd_winding_neutral_labels(net === nothing ? Dict{String,Any}() : net,
                                         get(t, "bus_to", ""))
    vexc = vt / _legacy_excitation_voltage_divisor(t, subtype, labels)
    u.p0_W === nothing || (fields["g_no_load"] = u.p0_W / u.s_rating_VA * S / vexc^2)
    if u.i0_pu !== nothing
        # The no-load current is the whole exciting current; the susceptance
        # carries its reactive part, what is left after the loss component.
        g_pu = u.p0_W === nothing ? 0.0 : u.p0_W / u.s_rating_VA
        fields["b_no_load"] = -sqrt(max(u.i0_pu^2 - g_pu^2, 0.0)) * S / vexc^2
    end
    if u.taps !== nothing
        fields["tap_min"] = u.taps.tap_min; fields["tap_max"] = u.taps.tap_max
    end
    (fields = fields, rule = rule, note = note)
end

# ── augment_case pass 7 ──────────────────────────────────────────────────────

_transformer_snap_cfg(cfg=_DEFAULT_CONFIG) =
    get(get(cfg, "augment", Dict{String,Any}()), "transformer_snap", Dict{String,Any}())

function _snap_options(cfg)
    o = (enabled = get(cfg, "enabled", false) === true,
         region = String(get(cfg, "region", "")),
         series = String.(collect(get(cfg, "series", String[]))),
         mounting = String(get(cfg, "mounting", "")),
         mode = String(get(cfg, "mode", "fill_missing")),
         rating_mismatch = String(get(cfg, "rating_mismatch", "skip")),
         fields = String.(collect(get(cfg, "fields", ["leakage", "no_load"]))),
         half_winding_rule = String(get(cfg, "half_winding_rule", "unit")),
         treat_zero_as_missing = get(cfg, "treat_zero_as_missing", false) === true,
         voltage_rtol = Float64(get(cfg, "voltage_rtol", 0.03)))
    o.enabled || return o
    bad(name, v, ok) = throw(ArgumentError(
        "augment.transformer_snap.$name must be one of $(join(ok, ", ")), got $(repr(v))"))
    _check_unit_region(o.region)
    o.mode in _SNAP_MODES || bad("mode", o.mode, _SNAP_MODES)
    o.rating_mismatch in ("skip", "per_unit") || bad("rating_mismatch", o.rating_mismatch, ("skip", "per_unit"))
    o.half_winding_rule in _HALF_WINDING_RULES || bad("half_winding_rule", o.half_winding_rule, _HALF_WINDING_RULES)
    isempty(o.fields) && throw(ArgumentError(
        "augment.transformer_snap.fields must name at least one of $(join(_SNAP_FIELD_GROUPS, ", "))"))
    for f in o.fields
        f in _SNAP_FIELD_GROUPS || bad("fields", f, _SNAP_FIELD_GROUPS)
    end
    0 < o.voltage_rtol < 1 || throw(ArgumentError(
        "augment.transformer_snap.voltage_rtol must be in (0, 1), got $(o.voltage_rtol)"))
    o
end

# A field counts as supplied when present with a value, unless it is an exact
# zero and zeros are treated as missing (imports that write 0 placeholders).
_snap_supplied(t, k, zero_missing) = haskey(t, k) && t[k] !== nothing &&
    !(zero_missing && t[k] isa Real && iszero(t[k]))

function _snap_write!(t, entries, id, k, v, rule, note)
    old = get(t, k, nothing)
    v === nothing ? delete!(t, k) : (t[k] = v)
    push!(entries, TransformEntry(:transformer, id, k, old, v, rule, :heuristic, note))
end

# Decide which fields to write for one matched transformer, without writing:
# returns the writes in order (`field => value`, `nothing` deletes the field)
# and the reasons for each field group left alone. `f` holds the unit's values
# on the transformer's bases (transformer_unit_parameters). Shared by the
# augment pass and TransformerSnapEdit (always `replace_mode`).
function _snap_plan(t, f, groups, replace_mode::Bool, zero_missing::Bool)
    writes = Pair{String,Any}[]; kept = Dict{String,String}()
    sup(k) = _snap_supplied(t, k, zero_missing)
    write!(k, v) = push!(writes, k => v)
    if "leakage" in groups
        if !haskey(f, "r_series_from")
            kept["leakage"] = "the unit states no load loss, so its X/R is unknown"
        elseif replace_mode
            for k in (_SNAP_R_FIELDS..., _SNAP_X_FIELDS...)
                write!(k, f[k])
            end
            for k in _SNAP_SUPERSEDED
                haskey(t, k) && write!(k, nothing)
            end
        else
            # Resistances and reactances are filled as pairs: one winding's value
            # without the other's has no defined split, so a half-filled pair is
            # left alone. The legacy lumped field and a separate second leg also
            # count as supplied.
            for (pair, legacy, leg2) in ((_SNAP_R_FIELDS, "r_series", "r_series_to_2"),
                                         (_SNAP_X_FIELDS, "x_series", "x_series_to_2"))
                n = count(sup, pair)
                if n == 0 && !sup(legacy) && !sup(leg2)
                    for k in pair
                        write!(k, f[k])
                    end
                    # Zero placeholders read as missing would otherwise stay
                    # beside the new values: a zero second leg makes one leg
                    # ideal, and a lumped field beside split ones is refused.
                    for k in (legacy, leg2)
                        haskey(t, k) && write!(k, nothing)
                    end
                elseif n == 1
                    kept[join(pair, "/")] = "only one winding's value is supplied"
                elseif n == 0
                    kept[join(pair, "/")] = "supplied as $(sup(legacy) ? legacy : leg2)"
                end
            end
        end
    end
    if "no_load" in groups
        if haskey(t, "no_load_shunt") && !replace_mode
            kept["no_load"] = "an explicit no_load_shunt is supplied"
        elseif haskey(t, "no_load_shunt") && !(haskey(f, "g_no_load") && haskey(f, "b_no_load"))
            # Replacing the shunt with half of the unit's branch would drop the
            # other component (EU units state no magnetizing current).
            kept["no_load"] = "an explicit no_load_shunt is kept: the unit states no " *
                (haskey(f, "g_no_load") ? "magnetizing current" : "no-load loss") *
                ", so replacing the shunt would drop that component"
        else
            replace_mode && haskey(t, "no_load_shunt") && write!("no_load_shunt", nothing)
            for k in ("g_no_load", "b_no_load")
                if !haskey(f, k)
                    kept[k] = "the unit states no $(k == "g_no_load" ? "no-load loss" : "magnetizing current")"
                elseif replace_mode || !sup(k)
                    write!(k, f[k])
                end
            end
        end
    end
    if "taps" in groups
        tap = get(t, "tap", nothing)
        taps = tap isa Real ? [tap] : tap isa AbstractVector ? filter(v -> v isa Real, tap) : Real[]
        if !haskey(f, "tap_min")
            kept["taps"] = "the unit states no tap range"
        elseif any(v -> !(f["tap_min"] <= v <= f["tap_max"]), taps)
            # A range that excludes the stored tap would make the case
            # inconsistent (and the tap an OPF decision starting outside it).
            kept["taps"] = "the stored tap $(repr(tap)) lies outside the unit's range " *
                           "[$(f["tap_min"]), $(f["tap_max"])]"
        elseif replace_mode || (!sup("tap_min") && !sup("tap_max"))
            write!("tap_min", f["tap_min"]); write!("tap_max", f["tap_max"])
        elseif sup("tap_min") != sup("tap_max")
            kept["taps"] = "only one of tap_min and tap_max is supplied"
        end
    end
    writes, kept
end

# Apply the plan for one matched transformer; returns the written field names
# and the reasons for anything left alone.
function _snap_one!(t, entries, id, subtype, u, params, o, rule, note)
    writes, kept = _snap_plan(t, params.fields, o.fields, o.mode == "replace",
                              o.treat_zero_as_missing)
    for (k, v) in writes
        _snap_write!(t, entries, id, k, v, rule, note)
    end
    first.(writes), kept
end

function _apply_transformer_snap!(net′::Dict{String,Any}, entries::Vector{TransformEntry},
                                  cfg::AbstractDict)
    o = _snap_options(cfg)
    o.enabled || return nothing
    records = Dict{String,Any}()
    xfmrs = get(net′, "transformer", Dict())
    pool = _unit_pool(; region=o.region, series=isempty(o.series) ? nothing : o.series,
                      mounting=isempty(o.mounting) ? nothing : o.mounting)
    for subtype in _UNIT_MATCH_SUBTYPES
        coll = get(xfmrs, subtype, nothing)
        coll isa AbstractDict || continue
        for id in sort!(collect(keys(coll)))
            t = coll[id]
            t isa AbstractDict || continue
            key = "$subtype/$id"
            m = _match_unit(net′, subtype, id, t; pool, voltage_rtol=o.voltage_rtol,
                            rating_mismatch=Symbol(o.rating_mismatch))
            if m.status !== :matched
                push!(entries, TransformEntry(:transformer, key, "(transformer_snap_skipped)",
                    nothing, nothing, "transformer_snap", :heuristic,
                    "$subtype transformer not snapped ($(m.status)): $(m.reason)"))
                records[key] = Dict{String,Any}("status" => String(m.status), "reason" => m.reason)
                continue
            end
            u = transformer_unit(m.unit)
            params = transformer_unit_parameters(u, t, subtype; net=net′,
                                                 half_winding_rule=o.half_winding_rule)
            src = join(unique([b.key for b in values(u.provenance)]), ", ")
            note = "reference unit $(u.id) ($(u.series), $(u.region)); " *
                   (m.rating_transfer ?
                    "per-unit values of the $(u.s_rating_VA / 1e3) kVA unit on this transformer's " *
                    "$(Float64(t["s_rating"]) / 1e3) kVA rating, no longer the reference unit itself; " : "") *
                   (params.rule === nothing ? "" : "half-winding rule $(params.rule); ") *
                   (params.note === nothing ? "" : "$(params.note); ") *
                   "a plausible unit of the region, not the installed one; basis: $src"
            rule = "transformer_snap:$(u.id)"
            written, kept = _snap_one!(t, entries, key, subtype, u, params, o, rule, note)
            records[key] = Dict{String,Any}(
                "status" => "snapped", "unit" => u.id, "series" => u.series,
                "region" => u.region, "mode" => o.mode, "rating_transfer" => m.rating_transfer,
                "unit_s_rating_VA" => u.s_rating_VA, "half_winding_rule" => params.rule,
                "fields_written" => written, "fields_kept" => kept,
                "basis" => Dict(k => "$(String(b.kind)):$(b.key)" for (k, b) in u.provenance))
            params.note === nothing || (records[key]["fallback"] = params.note)
        end
    end
    isempty(records) && return nothing
    meta = get!(net′, "meta", Dict{String,Any}())
    prov = get!(meta, "provenance", Dict{String,Any}())
    snap = get!(prov, "transformer_snap", Dict{String,Any}())
    for (key, rec) in records
        # A later run that writes nothing (fill_missing finds the fields
        # supplied, or the unit no longer matches) must not erase the record
        # of the unit whose values the case still carries.
        prior = get(snap, key, nothing)
        if prior isa AbstractDict && get(prior, "status", nothing) == "snapped" &&
           !(rec["status"] == "snapped" && !isempty(rec["fields_written"]))
            continue
        end
        snap[key] = rec
    end
    nothing
end
