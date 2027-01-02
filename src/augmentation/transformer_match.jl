# augmentation/transformer_match.jl
#
# Match a case's transformer to the reference units of data/transformer_types.toml.
# Read-only: nothing here writes into a case. The analysis check
# (analysis/provenance/transformer_reference.jl) and the snap pass
# (augmentation/transformer_snap.jl) use it.

# Subtypes a reference unit can describe. Regulators and n-winding units have
# no unit in the library and are never matched.
const _UNIT_MATCH_SUBTYPES = ("single_phase", "center_tap", "wye_delta", "delta_wye")

# Two ratings are the same rating when they agree to this relative tolerance:
# ratings are nameplate numbers, so only floating-point noise is forgiven.
const _UNIT_RATING_RTOL = 1e-6

_unit_regions() = sort!(unique([u.region for u in values(_transformer_type_table())]))

function _check_unit_region(region)
    region isa AbstractString && !isempty(region) ||
        throw(ArgumentError("a region is required to match reference transformer units; one of $(join(_unit_regions(), ", "))"))
    String(region) in _unit_regions() ||
        throw(ArgumentError("unknown reference-unit region '$region'; one of $(join(_unit_regions(), ", "))"))
    String(region)
end

_positive_number(v) = v isa Real && !(v isa Bool) && isfinite(v) && v > 0

# The case's frequency, when it states one (meta.frequency, Hz). A frequency
# from_dss took from PowerIO is not a statement: OpenDSS supplies 60 Hz to
# every deck that does not set its base frequency, so it would rule out the
# 50 Hz regions on a deck that says nothing (_meta.frequency_source = "powerio").
function _case_frequency(net)
    meta = get(net, "meta", nothing)
    meta isa AbstractDict || return nothing
    m_ = get(net, "_meta", nothing)
    m_ isa AbstractDict && get(m_, "frequency_source", nothing) == "powerio" && return nothing
    f = get(meta, "frequency", nothing)
    _positive_number(f) ? Float64(f) : nothing
end

# The winding voltages a unit's `ratios_V` pair is compared with: the case's
# (v_nom_from, v_nom_to), except that a center_tap's v_nom_to is the per-leg
# voltage and a unit lists the full secondary winding.
function _case_unit_voltages(t, subtype)
    vf, vt = get(t, "v_nom_from", nothing), get(t, "v_nom_to", nothing)
    (_positive_number(vf) && _positive_number(vt)) || return nothing
    (Float64(vf), subtype == "center_tap" ? 2 * Float64(vt) : Float64(vt))
end

# A single_phase record can hold a bank of coils; a reference unit is one coil
# per side, so only a one-coil record is comparable.
function _single_coil(net, t)
    tm_to = get(t, "terminal_map_to", nothing)
    tm_to isa AbstractVector || return false
    labels = _pmd_winding_neutral_labels(net, get(t, "bus_to", ""))
    length(_xfmr_winding_pairs(tm_to, labels)) == 1
end

# Why a transformer cannot be compared with any unit, or `nothing`.
function _unit_inapplicable_reason(net, subtype, t)
    subtype in _UNIT_MATCH_SUBTYPES ||
        return "no reference unit describes a $subtype transformer"
    _case_unit_voltages(t, subtype) === nothing &&
        return "v_nom_from and v_nom_to must be positive numbers"
    _positive_number(get(t, "s_rating", nothing)) ||
        return "s_rating must be a positive number"
    subtype == "single_phase" && !_single_coil(net, t) &&
        return "a single_phase record with more than one coil per side is a bank; reference units are single coils"
    nothing
end

# Compare one unit with the transformer; returns the evidence of each criterion.
function _unit_evidence(u, net, subtype, t, voltage_rtol)
    ev = Dict{String,Any}()
    ev["subtype"] = (ok = u.subtype == subtype, case = subtype, unit = u.subtype)
    f = _case_frequency(net)
    ev["frequency"] = f === nothing ?
        (ok = true, case = nothing, unit = u.frequency_Hz, note = "case states no frequency") :
        (ok = isapprox(f, u.frequency_Hz; rtol=_UNIT_RATING_RTOL), case = f, unit = u.frequency_Hz)
    vv = _case_unit_voltages(t, subtype)
    best = nothing
    for (vp, vs) in u.ratios_V
        dev = max(abs(vp / vv[1] - 1), abs(vs / vv[2] - 1))
        (best === nothing || dev < best[1]) && (best = (dev, (vp, vs)))
    end
    ev["voltage"] = (ok = best[1] <= voltage_rtol, case = vv, unit = best[2],
                     deviation = best[1], rtol = voltage_rtol)
    S = Float64(t["s_rating"])
    ev["rating"] = (ok = isapprox(u.s_rating_VA, S; rtol=_UNIT_RATING_RTOL),
                    case = S, unit = u.s_rating_VA)
    ev
end

_unit_compatible(ev) = ev["subtype"].ok && ev["frequency"].ok && ev["voltage"].ok

# Units are interchangeable when every parameter a snap could write agrees.
_unit_params(u) = (u.uk_pu, u.uk_half_pu, u.r_pu, u.x_pu, u.p0_W, u.i0_pu, u.taps)

"""
    match_transformer_unit(net, subtype, id; region, series=nothing,
                           mounting=nothing, voltage_rtol=0.03,
                           rating_mismatch=:skip, units=nothing) -> NamedTuple

Match transformer `net["transformer"][subtype][id]` to the reference units of
`region` (see [`transformer_units`](@ref)). Reads the case; writes nothing.

A unit is **compatible** when it has the same subtype, the same frequency (when
the case states `meta.frequency`), and a rated voltage pair within
`voltage_rtol` of `(v_nom_from, v_nom_to)` on both windings. For a
`center_tap` record the unit's full secondary voltage is compared with twice
the per-leg `v_nom_to`. Among compatible units, one with the same `s_rating`
**matches**. `series` (a name or a vector of names, in order of preference)
restricts the candidates, and `mounting` keeps the units whose mounting
contains that word, in any case (`"pad"` keeps `pad` and `pole_and_padmount`
units). A series or mounting that no unit of the region has is an
`ArgumentError`. A `meta.frequency` that `from_dss` took from PowerIO
(`_meta.frequency_source = "powerio"`) is not compared: OpenDSS supplies 60 Hz
to every deck that does not state a base frequency.

Returns `(status, unit, rating_transfer, reason, candidates)`:

- `status = :matched`: `unit` is the id of the one unit, or of the first of
  units with identical parameters. With `rating_mismatch = :per_unit` and no
  unit at the case's rating, the nearest-rated compatible unit (by the ratio
  of ratings) matches and `rating_transfer = true`: its per-unit values would
  be applied on the case's own rating, so the result is no longer the
  reference unit itself.
- `:ambiguous`: several units with different parameters match (for example
  the EU Tier 1 and Tier 2 units of one rating, or pad-mounted and overhead
  North American units); `unit` is `nothing`. Pass `series` or `mounting`.
- `:off_series`: compatible units exist, none at the case's rating, and
  `rating_mismatch = :skip`; `unit` is `nothing` and `reason` names the
  nearest ratings.
- `:no_match`: no unit is compatible; `reason` says which criterion failed.
- `:not_applicable`: the transformer cannot be compared (a regulator or
  `n_winding` unit, missing voltages or rating, or a single-phase bank).

`candidates` lists every unit of the region that passed the subtype check, each
as `(unit, compatible, evidence)`, where `evidence` gives, per criterion
(`subtype`, `frequency`, `voltage`, `rating`), whether it held and the values
compared. `units` replaces the library with a vector of unit records, as
[`transformer_unit`](@ref) returns them.

# Example
```julia
m = match_transformer_unit(net, "delta_wye", "tx1"; region = "AU-QLD")
m.status, m.unit
```
"""
function match_transformer_unit(net::AbstractDict, subtype::AbstractString, id::AbstractString;
                                region, series=nothing, mounting=nothing,
                                voltage_rtol::Real=0.03, rating_mismatch::Symbol=:skip,
                                units=nothing)
    xs = get(get(net, "transformer", Dict()), subtype, nothing)
    t = xs isa AbstractDict ? get(xs, id, nothing) : nothing
    t isa AbstractDict || throw(ArgumentError("no transformer '$id' of subtype $subtype"))
    _match_unit(net, String(subtype), String(id), t; region, series, mounting,
                voltage_rtol, rating_mismatch, units)
end

# The units one matching run draws from: those of `region`, restricted by
# `series` and `mounting`, sorted by id, with the series preference order and a
# memo of results. A loop over a case's transformers builds it once: the
# filtering and its checks do not depend on the transformer, and transformers
# of one subtype, rating and voltage pair get the same answer.
function _unit_pool(; region, series=nothing, mounting=nothing, units=nothing)
    pool = units === nothing ? collect(values(_transformer_type_table())) : collect(units)
    region = units === nothing ? _check_unit_region(region) : String(region)
    _unit_pool_of(filter(u -> u.region == region, pool), region; series, mounting)
end

# The same for a selection of units that is called `region` in messages.
function _unit_pool_of(pool, region; series=nothing, mounting=nothing)
    order = series === nothing ? String[] :
            series isa AbstractString ? [String(series)] : String.(collect(series))
    # A series or mounting that no unit of the region has is a typo, not a
    # filter that should silently leave nothing to match.
    for s in order
        any(u -> u.series == s, pool) || throw(ArgumentError(
            "unknown series '$s' in region $region; one of " *
            join(sort!(unique(getfield.(pool, :series))), ", ")))
    end
    if mounting !== nothing
        mt = lowercase(String(mounting))
        known = sort!(unique([u.mounting for u in pool if u.mounting !== nothing]))
        any(k -> occursin(mt, lowercase(k)), known) || throw(ArgumentError(
            "no unit in region $region has a mounting matching '$mounting'; " *
            "mountings: $(join(known, ", "))"))
    end
    isempty(order) || (pool = filter(u -> u.series in order, pool))
    mounting === nothing || (pool = filter(u -> u.mounting !== nothing &&
                                           occursin(lowercase(String(mounting)), lowercase(u.mounting)), pool))
    pool = sort(pool; by = u -> u.id)
    (region = region, order = order, units = pool, memo = Dict{Any,Any}())
end

function _match_unit(net, subtype, id, t; region=nothing, series=nothing, mounting=nothing,
                     voltage_rtol=0.03, rating_mismatch=:skip, units=nothing, pool=nothing)
    rating_mismatch in (:skip, :per_unit) ||
        throw(ArgumentError("rating_mismatch must be :skip or :per_unit, got :$rating_mismatch"))
    _positive_number(voltage_rtol) && voltage_rtol < 1 ||
        throw(ArgumentError("voltage_rtol must be in (0, 1), got $voltage_rtol"))
    p = pool === nothing ? _unit_pool(; region, series, mounting, units) : pool
    region, order, pool = p.region, p.order, p.units
    result(status, unit, transfer, reason, cands) =
        (status = status, unit = unit, rating_transfer = transfer, reason = reason,
         candidates = cands)

    why = _unit_inapplicable_reason(net, subtype, t)
    why === nothing || return result(:not_applicable, nothing, false, why, NamedTuple[])
    # Everything below depends on the transformer only through these values.
    memo_key = (subtype, _case_unit_voltages(t, subtype), Float64(t["s_rating"]),
                _case_frequency(net), Float64(voltage_rtol), rating_mismatch)
    get!(p.memo, memo_key) do
        _match_unit_uncached(net, subtype, t, region, order, pool, voltage_rtol,
                             rating_mismatch, result)
    end
end

function _match_unit_uncached(net, subtype, t, region, order, pool, voltage_rtol,
                              rating_mismatch, result)
    same = filter(u -> u.subtype == subtype, pool)
    isempty(same) && return result(:no_match, nothing, false,
        "no $subtype unit in region $region" *
        (isempty(order) ? "" : " and series $(join(order, ", "))"), NamedTuple[])

    cands = [(unit = u.id, compatible = _unit_compatible(ev), evidence = ev)
             for (u, ev) in ((u, _unit_evidence(u, net, subtype, t, voltage_rtol)) for u in same)]
    byid = Dict(u.id => u for u in same)
    compat = [byid[c.unit] for c in cands if c.compatible]
    if isempty(compat)
        f = [c for c in cands if !c.evidence["frequency"].ok]
        reason = length(f) == length(cands) ?
            "no $subtype unit in region $region at $(_case_frequency(net)) Hz" :
            "no $subtype unit in region $region within $(round(100voltage_rtol; digits=2)) % " *
            "of $(join(round.(Int, _case_unit_voltages(t, subtype)), "/")) V; offered: " *
            join(sort!(unique(["$(round(Int, p[1]))/$(round(Int, p[2]))"
                               for (u, c) in zip(same, cands) if c.evidence["frequency"].ok
                               for p in u.ratios_V])), ", ") * " V"
        return result(:no_match, nothing, false, reason, cands)
    end

    S = Float64(t["s_rating"])
    pick(us) = begin
        # Series order decides first; then units must agree on every parameter.
        if !isempty(order)
            first_series = order[findfirst(s -> any(u -> u.series == s, us), order)]
            us = filter(u -> u.series == first_series, us)
        end
        length(unique(_unit_params.(us))) == 1 ? first(us).id : nothing
    end
    exact = filter(u -> isapprox(u.s_rating_VA, S; rtol=_UNIT_RATING_RTOL), compat)
    if !isempty(exact)
        id_ = pick(exact)
        return id_ === nothing ?
            result(:ambiguous, nothing, false,
                   "units with different parameters match: $(join(getfield.(exact, :id), ", "))", cands) :
            result(:matched, id_, false, "", cands)
    end
    ratings = sort!(unique(getfield.(compat, :s_rating_VA)))
    lo = findlast(<(S), ratings); hi = findfirst(>(S), ratings)
    near = [r for r in (lo === nothing ? nothing : ratings[lo],
                        hi === nothing ? nothing : ratings[hi]) if r !== nothing]
    names = join(["$(r / 1e3 |> x -> isinteger(x) ? Int(x) : x) kVA" for r in near], " and ")
    rating_mismatch === :skip && return result(:off_series, nothing, false,
        "no unit at $(S / 1e3) kVA; the nearest ratings are $names", cands)
    d = [abs(log(r / S)) for r in near]
    if length(near) == 2 && isapprox(d[1], d[2]; rtol=_UNIT_RATING_RTOL)
        return result(:ambiguous, nothing, true,
                      "$(S / 1e3) kVA is equally far from $names", cands)
    end
    nearest = near[argmin(d)]
    id_ = pick(filter(u -> u.s_rating_VA == nearest, compat))
    id_ === nothing && return result(:ambiguous, nothing, true,
        "units with different parameters at the nearest rating $(nearest / 1e3) kVA", cands)
    result(:matched, id_, true, "rating transferred from $(nearest / 1e3) kVA", cands)
end
