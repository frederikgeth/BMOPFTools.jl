# Ampacity-based zone power bases for `OpfScaling(:zonal_ampacity)` (#733).
#
# Coordinates only: the rule picks one power base per galvanic zone so that
# branch currents in low-voltage zones sit near 1 per unit. It never changes the
# physical problem, so it carries no scientific claim of its own.

# Isolating-transformer terminals, as (bus, s_rating or nothing, phase count,
# winding current rating or nothing). A declared per-conductor winding current
# (`i_max_from`/`i_max_to`, or an n-winding winding's `i_max`) is used as it is.
# Otherwise the phase count turns the rating into a per-conductor current,
# matching `S/(√3·V_LL) = S/(3·V_pn)`; a winding with fewer than three
# terminals is treated as single-phase between phase and neutral (a
# phase-to-phase winding then gets a current √3 too high; this only affects
# the fallback scale).
function _isolating_transformer_terminals(net::Dict{String,Any})
    out = Tuple{String,Union{Nothing,Float64},Int,Union{Nothing,Float64}}[]
    rating(x) = x isa Number && isfinite(x) && x > 0 ? Float64(x) : nothing
    nphase(tm) = length(tm) >= 3 ? 3 : 1
    current(v) = begin
        v === nothing && return nothing
        vals = Float64[Float64(x) for x in (v isa AbstractVector ? v : (v,))
                       if x isa Number && isfinite(x) && x > 0]
        isempty(vals) ? nothing : maximum(vals)
    end
    xfmrs = get(net, "transformer", Dict())
    for subtype in TRANSFORMER_SUBTYPES
        subtype in GALVANIC_CONTINUOUS_SUBTYPES && continue
        sub = get(xfmrs, subtype, nothing)
        sub isa AbstractDict || continue
        for (_, x) in sub
            x isa AbstractDict || continue
            if subtype in WINDING_LIST_SUBTYPES
                for w in get(x, "windings", Any[])
                    w isa AbstractDict || continue
                    bus = get(w, "bus", nothing)
                    bus isa AbstractString || continue
                    push!(out, (String(bus), rating(get(x, "s_rating", nothing)),
                                nphase(get(w, "terminal_map", String[])),
                                current(get(w, "i_max", nothing))))
                end
            else
                s = rating(get(x, "s_rating", nothing))
                for side in ("from", "to")
                    bus = get(x, "bus_$side", nothing)
                    bus isa AbstractString || continue
                    # A center-tap secondary carries the rating on two legs.
                    np = subtype == "center_tap" && side == "to" ? 2 :
                         nphase(get(x, "terminal_map_$side", String[]))
                    push!(out, (String(bus), s, np, current(get(x, "i_max_$side", nothing))))
                end
            end
        end
    end
    return out
end

# Largest per-conductor current rating of a line or switch, following the OPF's
# precedence (the element's own field overrides its linecode's). A branch rated
# only by a per-conductor apparent power `s_max` gives `s_max / V_base`, the
# conversion `augment_case` uses for power-to-current limits.
function _branch_ampacity(el::AbstractDict, lc, v_base::Float64)
    field(key) = begin
        v = get(el, key, nothing)
        v === nothing && lc isa AbstractDict && (v = get(lc, key, nothing))
        v === nothing && return nothing
        vals = Float64[Float64(x) for x in (v isa AbstractVector ? v : (v,))
                       if x isa Number && isfinite(x) && x > 0]
        isempty(vals) ? nothing : maximum(vals)
    end
    i = field("i_max")
    i === nothing || return i
    s = field("s_max")
    return s === nothing ? nothing : s / v_base
end

# Largest per-conductor current-scale hint recorded by `augment_case` or
# `fix_case` in `:scale_only` mode (meta.provenance.current_scale_hints).
function _current_scale_hint(hints, kind::AbstractString, id)
    hints isa AbstractDict || return nothing
    bykind = get(hints, kind, nothing)
    bykind isa AbstractDict || return nothing
    rec = get(bykind, string(id), nothing)
    rec isa AbstractDict || return nothing
    v = get(rec, "i_scale_A", nothing)
    v === nothing && return nothing
    vals = Float64[Float64(x) for x in (v isa AbstractVector ? v : (v,))
                   if x isa Number && isfinite(x) && x > 0]
    return isempty(vals) ? nothing : maximum(vals)
end

"""
    zonal_ampacity_bases(net; mv_power_base=1e6, fallback_power_base=1e6,
                         lv_threshold=1000.0) -> Dict{String,Any}

Compute the per-bus voltage and power bases that
[`OpfScaling(:zonal_ampacity)`](@ref OpfScaling) uses, without building a
model. Voltage bases are the classic ones, propagated from the source through
isolating transformers. Power bases are constant inside each galvanic zone
(buses joined by lines, closed switches, regulators or neutral-only bonds):

1. A zone gets the fixed `mv_power_base` (VA) when it contains a voltage
   source, touches no isolating transformer, or has a voltage base above
   `lv_threshold` volts line-to-line (`√3·V_base > lv_threshold`).
2. Every other zone gets `S_base = V_base × I_base`, where `I_base` is the
   largest per-conductor `i_max` of the zone's lines and closed switches. A
   branch with no `i_max` but a per-conductor `s_max` counts as
   `s_max / V_base`.
   Branch currents in the zone are then at most about 1 per unit.
3. A zone with no rated branch uses the largest current-scale hint of its
   branches, recorded in `meta.provenance.current_scale_hints` by
   [`augment_case`](@ref) (`thermal_mode = :scale_only`) or [`fix_case`](@ref)
   (`adjacent_current_bound_mode = :scale_only`); a line's own hint takes
   precedence over its linecode's. A hint scales currents and is never an
   enforced limit.
4. A zone with neither falls back to the largest per-conductor rated
   current of the isolating transformers that touch it (the winding's
   `i_max_from`/`i_max_to` or `i_max` if declared, otherwise `s_rating`
   divided by the phase count and `V_base`), then to `fallback_power_base`.

The result has keys `"voltage_bases"` and `"power_bases"` (bus => value) and
`"zones"`, one record per zone with `"zone"` (its first bus name),
`"n_buses"`, `"bus_share"`, `"v_base"`, `"s_base"`, `"i_base"`,
`"base_source"` (`"fixed"`, `"ampacity"`, `"inferred_scale"`,
`"transformer_rating"` or `"default"`), `"fixed_reason"` (`"source_zone"`,
`"above_lv_threshold"`, `"no_isolating_transformer"` or `nothing`),
`"n_rated_branches"`, `"n_unrated_branches"` (branches without `i_max` or
`s_max`), `"n_hinted_branches"` (unrated branches with a hint) and
`"single_bus"`. Zones are sorted by their first bus
name. `"parameters"` echoes the keyword arguments.

A network with one galvanic zone gets `mv_power_base` everywhere, which is the
classic 1 MVA convention.
"""
function zonal_ampacity_bases(net::Dict{String,Any};
                              mv_power_base::Real=1.0e6,
                              fallback_power_base::Real=1.0e6,
                              lv_threshold::Real=1000.0)
    mv = _positive_base(mv_power_base, "mv_power_base")
    fb = _positive_base(fallback_power_base, "fallback_power_base")
    thr = _positive_base(lv_threshold, "lv_threshold")

    vb = Dict{String,Float64}(String(k) => Float64(v)
                              for (k, v) in _compute_classic_bases(net, 1.0).v_base)
    zones = sort!([sort!(String.(collect(z))) for z in
                   _galvanic_zones(net; include_neutral_only=true)]; by=first)
    zone_of = Dict{String,Int}()
    for (k, z) in enumerate(zones), b in z
        zone_of[b] = k
    end
    nz = length(zones)
    n_total = max(length(zone_of), 1)

    has_source = falses(nz)
    for (_, vs) in get(net, "voltage_source", Dict())
        vs isa AbstractDict || continue
        k = get(zone_of, String(get(vs, "bus", "")), 0)
        k > 0 && (has_source[k] = true)
    end

    touches_xfmr = falses(nz)
    xfmr_current = zeros(nz)     # largest rated per-conductor current, A
    for (bus, s, np, imax) in _isolating_transformer_terminals(net)
        k = get(zone_of, bus, 0)
        k > 0 || continue
        touches_xfmr[k] = true
        i = imax !== nothing ? imax : s === nothing ? 0.0 : s / (np * vb[bus])
        xfmr_current[k] = max(xfmr_current[k], i)
    end

    amp_power = zeros(nz)        # V_base × largest i_max, VA
    hint_power = zeros(nz)       # V_base × largest current-scale hint, VA
    n_rated = zeros(Int, nz)
    n_unrated = zeros(Int, nz)
    n_hinted = zeros(Int, nz)
    linecodes = get(net, "linecode", Dict())
    hints = get(get(get(net, "meta", Dict()), "provenance", Dict()),
                "current_scale_hints", nothing)
    for (family, branches) in (("line", get(net, "line", Dict())),
                               ("switch", get(net, "switch", Dict())))
        for (id, br) in branches
            br isa AbstractDict || continue
            family == "switch" && get(br, "open_switch", false) === true && continue
            bus = get(br, "bus_from", nothing)
            bus isa AbstractString || continue
            k = get(zone_of, String(bus), 0)
            k > 0 || continue
            lc = family == "line" ?
                get(linecodes, string(get(br, "linecode", "")), nothing) : nothing
            a = _branch_ampacity(br, lc, vb[String(bus)])
            if a === nothing
                n_unrated[k] += 1
                h = _current_scale_hint(hints, family, id)
                h === nothing && family == "line" &&
                    (h = _current_scale_hint(hints, "linecode", get(br, "linecode", "")))
                if h !== nothing
                    n_hinted[k] += 1
                    hint_power[k] = max(hint_power[k], vb[String(bus)] * h)
                end
            else
                n_rated[k] += 1
                amp_power[k] = max(amp_power[k], vb[String(bus)] * a)
            end
        end
    end

    power_bases = Dict{String,Float64}()
    records = Dict{String,Any}[]
    for (k, z) in enumerate(zones)
        v = maximum(vb[b] for b in z)
        reason = has_source[k] ? "source_zone" :
                 sqrt(3.0) * v > thr ? "above_lv_threshold" :
                 !touches_xfmr[k] ? "no_isolating_transformer" : nothing
        s, source = if reason !== nothing
            (mv, "fixed")
        elseif amp_power[k] > 0
            (amp_power[k], "ampacity")
        elseif hint_power[k] > 0
            (hint_power[k], "inferred_scale")
        elseif xfmr_current[k] > 0
            (v * xfmr_current[k], "transformer_rating")
        else
            (fb, "default")
        end
        for b in z
            power_bases[b] = s
        end
        push!(records, Dict{String,Any}(
            "zone" => first(z), "n_buses" => length(z),
            "bus_share" => length(z) / n_total,
            "v_base" => v, "s_base" => s, "i_base" => s / v,
            "base_source" => source, "fixed_reason" => reason,
            "n_rated_branches" => n_rated[k],
            "n_unrated_branches" => n_unrated[k],
            "n_hinted_branches" => n_hinted[k],
            "single_bus" => length(z) == 1))
    end
    return Dict{String,Any}(
        "rule" => "zonal_ampacity",
        "voltage_bases" => vb,
        "power_bases" => power_bases,
        "zones" => records,
        "parameters" => Dict{String,Any}(
            "mv_power_base" => mv, "fallback_power_base" => fb,
            "lv_threshold" => thr),
    )
end

function _positive_base(value::Real, label::AbstractString)
    x = Float64(value)
    isfinite(x) && x > 0 || throw(ArgumentError(
        "$label must be finite and positive, got $value"))
    return x
end

# Resolve the network-dependent policy into the concrete zone-local policy that
# the OPF builders stamp. The derivation travels with it into
# `opf_scaling_policy_data`, the diagnostic schema and the research provenance.
function _resolve_zonal_ampacity(net::Dict{String,Any}, policy::ZonalAmpacityScaling)
    bases = zonal_ampacity_bases(net;
        mv_power_base=policy.mv_power_base,
        fallback_power_base=policy.fallback_power_base,
        lv_threshold=policy.lv_threshold)
    derivation = Dict{String,Any}(
        "rule" => bases["rule"],
        "parameters" => bases["parameters"],
        "zones" => bases["zones"],
    )
    return ZonePerUnitScaling(;
        name=policy.name,
        voltage_bases=bases["voltage_bases"],
        power_bases=bases["power_bases"],
        derivation=derivation)
end

"""
    _check_zone_current_bases(net, findings) -> Dict{String,Any}

Provenance pass: report the low-voltage zones whose
[`zonal_ampacity_bases`](@ref) power base would come from a fallback (a
transformer rating or the default) because none of their lines or closed
switches carries an `i_max` or `s_max`. Raises `W.SCALE.ZONE_CURRENT_BASE_FALLBACK` for
zones of two or more buses; single-bus zones, such as a transformer terminal
bus with no branch, are counted in the detail but do not raise it. The result
is `"indeterminate"` when the bases cannot be computed from the data.
"""
function _check_zone_current_bases(net::Dict{String,Any},
                                   findings::Vector{Finding})::Dict{String,Any}
    bases = try
        zonal_ampacity_bases(net)
    catch err
        err isa Union{ArgumentError,MethodError,InexactError,KeyError,TypeError} ||
            rethrow()
        return Dict{String,Any}("status" => "indeterminate",
                                "reason" => sprint(showerror, err))
    end
    fallback = [z for z in bases["zones"]
                if z["base_source"] in ("transformer_rating", "default")]
    escalated = [z for z in fallback if !z["single_bus"]]
    counts = Dict{String,Int}("ampacity" => 0, "fixed" => 0, "inferred_scale" => 0,
                              "transformer_rating" => 0, "default" => 0)
    for z in bases["zones"]
        counts[z["base_source"]] += 1
    end
    summary = Dict{String,Any}(
        "status" => isempty(escalated) ? "complete" : "fallback",
        "n_zones" => length(bases["zones"]),
        "base_source_counts" => counts,
        "n_fallback_zones" => length(escalated),
        "n_single_bus_fallback_zones" => length(fallback) - length(escalated),
        "fallback_bus_share" => sum((z["bus_share"] for z in escalated); init=0.0),
    )
    isempty(escalated) && return summary
    # A rating that cannot be read is not an absent one.
    _has_unreadable_rating(net) && return Dict{String,Any}("status" => "indeterminate",
        "reason" => "an i_max or s_max of a line or linecode cannot be read")
    zones = [Dict{String,Any}(k => z[k] for k in (
                "zone", "n_buses", "bus_share", "base_source", "s_base",
                "i_base", "n_unrated_branches"))
             for z in escalated]
    detail = merge(Dict{String,Any}("zones" => zones), summary)
    n = length(escalated)
    share = round(100 * summary["fallback_bus_share"]; digits=1)
    push!(findings, Finding(WARNING, "W.SCALE.ZONE_CURRENT_BASE_FALLBACK",
        :provenance, :network, nothing,
        "$n low-voltage zone(s) behind an isolating transformer ($share % of " *
        "buses) have no `i_max` or `s_max` on any line or closed switch, so " *
        "`OpfScaling(:zonal_ampacity)` takes their current base from a " *
        "transformer rating or the default power base instead of a branch " *
        "rating. Their branch currents may then be far from 1 per unit. Restore " *
        "the ratings, or record inferred ones as scale hints with " *
        "`augment_case` (`apply_thermal = true, thermal_mode = :scale_only`).",
        detail))
    return summary
end
