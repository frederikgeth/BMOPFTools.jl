# analysis/provenance/transformer_reference.jl
#
# Compare each transformer's impedance, X/R, losses and rating with the
# reference units of a declared region (data/transformer_types.toml). Opt-in:
# without a region (`provenance.region`, or the check's own
# `provenance.transformer_reference.region`) nothing is checked and no Finding
# is raised.

# Impedance tolerance of a delivered unit against its declared value:
# IEC 60076-1:2011 Table 1 item 3a and IEEE C57.12.00-2021 §9.2 both allow
# ±7.5 % of the declared impedance at 10 % and above (IEEE: above 2.5 %) and
# ±10 % below. The band takes the IEC form.
_unit_z_tolerance(uk) = uk >= 0.10 ? 0.075 : 0.10

# The bases ("source:<key>" or "assumption:<key>") of one field over a set of
# units, sorted; the evidence of a loss Finding names them, because a limit
# that rests on a labeled assumption is weaker than one a regulation prints.
_unit_field_bases(units, field) = sort!(unique(["$(String(b.kind)):$(b.key)"
    for u in units for b in (get(u.provenance, field, nothing),) if b !== nothing]))

# Total leakage of a transformer in per unit of its own rating, as reference
# units state it: the full-winding impedance and, for center_tap, also the
# half-winding impedance (primary to one leg, the other open). An absent
# reactance gives `nothing` (W.DOM.XFMR_LEAKAGE_ABSENT reports it); an absent
# resistance counts as zero, as the OPF reads it.
function _xfmr_reference_pu(t, subtype)
    S = get(t, "s_rating", nothing)
    vf, vt = get(t, "v_nom_from", nothing), get(t, "v_nom_to", nothing)
    all(_positive_number, (S, vf, vt)) || return nothing
    S, vf, vt = Float64(S), Float64(vf), Float64(vt)
    num(k) = (v = get(t, k, nothing); v isa Real && !(v isa Bool) && isfinite(v) ? Float64(v) : nothing)
    if subtype == "center_tap"
        xs = (num("x_series_from"), num("x_series_to"))
        any(isnothing, xs) && return nothing
        zh = complex(something(num("r_series_from"), 0.0), xs[1]) / (vf^2 / S)
        zl1 = complex(something(num("r_series_to"), 0.0), xs[2]) / (vt^2 / S)
        zl2 = complex(something(num("r_series_to_2"), real(zl1) * vt^2 / S),
                      something(num("x_series_to_2"), imag(zl1) * vt^2 / S)) / (vt^2 / S)
        # Full winding: both legs in series on the 2·v_nom_to base.
        return (full = zh + (zl1 + zl2) / 4, half = zh + zl1)
    end
    # As the OPF reads them: an absent field is 0 Ω, so one winding's value
    # alone still counts. The legacy lumped fields are on the wye winding.
    has(ks) = any(k -> num(k) !== nothing, ks)
    has(("x_series_from", "x_series_to", "x_series")) || return nothing
    v0(k) = something(num(k), 0.0)
    zbf, zbt = vf^2 / S, vt^2 / S
    zbw = subtype == "wye_delta" ? zbf : zbt
    r = v0("r_series_from") / zbf + v0("r_series_to") / zbt + v0("r_series") / zbw
    x = v0("x_series_from") / zbf + v0("x_series_to") / zbt + v0("x_series") / zbw
    (full = complex(r, x), half = nothing)
end

# No-load loss implied by the legacy g_no_load at rated voltage (W), or nothing.
# An explicit no_load_shunt is not compared (it gives nothing).
function _xfmr_reference_p0(net, t, subtype)
    haskey(t, "no_load_shunt") && return nothing
    g = get(t, "g_no_load", nothing)
    (g isa Real && !(g isa Bool) && isfinite(g)) || return nothing
    vt = Float64(t["v_nom_to"])
    div = _legacy_excitation_voltage_divisor(t, subtype,
              _pmd_winding_neutral_labels(net, get(t, "bus_to", "")))
    Float64(g) * (vt / div)^2
end

# The units a transformer is judged against: the compatible units at its
# rating, or else the nearest compatible rating below and above it.
function _reference_band_units(m, S)
    compat = [transformer_unit(c.unit) for c in m.candidates if c.compatible]
    isempty(compat) && return compat
    exact = filter(u -> isapprox(u.s_rating_VA, S; rtol=_UNIT_RATING_RTOL), compat)
    isempty(exact) || return exact
    ratings = sort!(unique(getfield.(compat, :s_rating_VA)))
    lo = findlast(<(S), ratings); hi = findfirst(>(S), ratings)
    keep = [r for r in (lo === nothing ? nothing : ratings[lo],
                        hi === nothing ? nothing : ratings[hi]) if r !== nothing]
    filter(u -> u.s_rating_VA in keep, compat)
end

_ref_round(x) = round(x; sigdigits=3)

# The units a case of `region` is compared with: those declared for it or for a
# region it lies in, or else those of the regions within it (`AU` has units only
# for two of its states). Each transformer is then compared with the units of either
# region that match its voltages. Only the check pools regions: a pass that writes
# values needs the region of one unit.
function _reference_units(region)
    wanted = _canonical_region(region)
    units = collect(values(_transformer_type_table()))
    own = filter(u -> _type_region_applies(_canonical_region(u.region), wanted), units)
    isempty(own) ? filter(u -> _type_region_applies(wanted, _canonical_region(u.region)), units) : own
end

function _check_transformer_reference(net::Dict{String,Any}, findings::Vector{Finding};
                                      cfg::AbstractDict=_DEFAULT_CONFIG["provenance"]["transformer_reference"],
                                      region=_effective_region(
                                          Dict("provenance" => Dict("transformer_reference" => cfg)),
                                          "transformer_reference"))
    region, source = region.region, region.source
    isempty(region) && return Dict{String,Any}("status" => "skipped",
        "reason" => source == "off" ? "turned off (provenance.transformer_reference.region)" :
            "no region declared (provenance.region)")
    units = _reference_units(region)
    if isempty(units)
        # A region asked for by this check is a mistake; the shared one is not.
        source == "shared" || _no_region_data("transformer_reference", region, _unit_regions())
        return Dict{String,Any}("status" => "not_covered", "region" => region,
            "reason" => "no reference transformer units for this region",
            "available_regions" => _unit_regions())
    end
    series = String.(collect(get(cfg, "series", String[])))
    rtol = Float64(get(cfg, "voltage_rtol", 0.03))
    xr_factor = Float64(get(cfg, "xr_band_factor", 2.0))
    loss_tol = Float64(get(cfg, "loss_tolerance", 0.15))
    z_factor = Float64(get(cfg, "z_band_factor", 1.5))
    isfinite(z_factor) && z_factor >= 1 || throw(ArgumentError(
        "provenance.transformer_reference.z_band_factor must be at least 1, got $z_factor"))
    isfinite(xr_factor) && xr_factor >= 1 || throw(ArgumentError(
        "provenance.transformer_reference.xr_band_factor must be at least 1, got $xr_factor"))
    isfinite(loss_tol) && 0 <= loss_tol < 1 || throw(ArgumentError(
        "provenance.transformer_reference.loss_tolerance must be in [0, 1), got $loss_tol"))
    by = Dict{String,Any}()
    unmatched = String[]; off_series = String[]; n_checked = 0
    off_reference = Dict{String,Any}[]
    pool = _unit_pool_of(units, region; series=isempty(series) ? nothing : series)
    xfmrs = get(net, "transformer", Dict())
    for subtype in _UNIT_MATCH_SUBTYPES
        coll = get(xfmrs, subtype, nothing)
        coll isa AbstractDict || continue
        for id in sort!(collect(keys(coll)))
            t = coll[id]
            t isa AbstractDict || continue
            key = "$subtype/$id"
            m = _match_unit(net, subtype, id, t; pool, voltage_rtol=rtol)
            rec = Dict{String,Any}("status" => String(m.status), "unit" => m.unit,
                                   "reason" => m.reason)
            by[key] = rec
            if m.status in (:no_match, :not_applicable)
                push!(unmatched, key)
                continue
            end
            m.status === :off_series && push!(off_series, key)
            S = Float64(t["s_rating"])
            band = _reference_band_units(m, S)
            rec["band_units"] = sort!(getfield.(band, :id))
            n_checked += 1
            z = _xfmr_reference_pu(t, subtype)
            z === nothing && continue
            nearest(f) = band[argmin([abs(f(u)) for u in band])].id
            ev_base() = Dict{String,Any}("region" => region, "subtype" => subtype,
                                         "units" => rec["band_units"])

            # Impedance: the units' values widened by the delivery tolerance.
            # A value outside that band differs from the units of the region,
            # which another supplier's or an older unit also does, so it is
            # only listed. Beyond the band widened by the screening factor the
            # usual cause is a wrong base (√3, 3 or 4), and it is a warning.
            for (label, zc, getuk) in (("full", z.full, u -> u.uk_pu),
                                       ("half", z.half, u -> u.uk_half_pu))
                zc === nothing && continue
                uks = [getuk(u) for u in band if getuk(u) !== nothing]
                isempty(uks) && continue
                lo, hi = minimum(uks), maximum(uks)
                lo *= 1 - _unit_z_tolerance(lo); hi *= 1 + _unit_z_tolerance(hi)
                v = abs(zc)
                rec["z_$(label)_pu"] = v; rec["z_$(label)_band_pu"] = [lo, hi]
                lo <= v <= hi && continue
                if lo / z_factor <= v <= hi * z_factor
                    push!(off_reference, Dict{String,Any}("transformer" => key, "winding" => label,
                                                         "value_pu" => v, "band_pu" => [lo, hi]))
                    continue
                end
                ev = ev_base(); ev["winding"] = label; ev["value_pu"] = v
                ev["band_pu"] = [lo, hi]; ev["z_band_factor"] = z_factor
                ev["nearest_unit"] = nearest(u -> getuk(u) === nothing ? Inf : getuk(u) - v)
                push!(findings, Finding(WARNING, "W.PROV.XFMR_Z_ATYPICAL", :provenance,
                    :transformer, id,
                    "Transformer '$id' ($subtype) has a $(label == "half" ? "half-winding " : "")" *
                    "impedance of $(_ref_round(100v)) %, more than a factor of $(z_factor) outside the " *
                    "$(_ref_round(100lo))–$(_ref_round(100hi)) % of the $region reference " *
                    "units at its rating and voltage (delivery tolerance included). A " *
                    "deviation of this size usually means a wrong impedance base. " *
                    "Check the impedance and its base, or the declared region.", ev))
            end

            # X/R: the units' spread widened by a screening factor.
            r_, x_ = real(z.full), imag(z.full)
            xrs = [u.x_pu / u.r_pu for u in band if u.r_pu !== nothing && u.r_pu > 0]
            if r_ > 0 && !isempty(xrs)
                lo, hi = minimum(xrs) / xr_factor, maximum(xrs) * xr_factor
                v = x_ / r_
                rec["xr"] = v; rec["xr_band"] = [lo, hi]
                if !(lo <= v <= hi)
                    ev = ev_base(); ev["value"] = v; ev["band"] = [lo, hi]
                    ev["xr_band_factor"] = xr_factor
                    push!(findings, Finding(WARNING, "W.PROV.XFMR_XR_ATYPICAL", :provenance,
                        :transformer, id,
                        "Transformer '$id' ($subtype) has X/R = $(_ref_round(v)), outside " *
                        "$(_ref_round(lo))–$(_ref_round(hi)) (the $region reference units " *
                        "at its rating, widened by a factor of $(xr_factor)). Check the " *
                        "split between resistance and reactance.", ev))
                end
            end

            # Losses above every unit's value plus the tolerance on component losses.
            for (kind, field, value, ulim) in (
                    ("load", "pk_W", r_ > 0 ? r_ * S : nothing,
                     [u.pk_W * S / u.s_rating_VA for u in band if u.pk_W !== nothing]),
                    ("no_load", "p0_W", _xfmr_reference_p0(net, t, subtype),
                     [u.p0_W * S / u.s_rating_VA for u in band if u.p0_W !== nothing]))
                (value === nothing || isempty(ulim)) && continue
                limit = maximum(ulim) * (1 + loss_tol)
                rec["$(kind)_loss_W"] = value; rec["$(kind)_loss_limit_W"] = limit
                value <= limit && continue
                ev = ev_base(); ev["loss"] = kind; ev["value_W"] = value
                ev["limit_W"] = limit; ev["loss_tolerance"] = loss_tol
                bases = _unit_field_bases(band, field)
                ev["basis"] = bases
                assumed = [b[12:end] for b in bases if startswith(b, "assumption:")]
                push!(findings, Finding(WARNING, "W.PROV.XFMR_LOSS_ATYPICAL", :provenance,
                    :transformer, id,
                    "Transformer '$id' ($subtype) implies a $(replace(kind, "_" => "-")) " *
                    "loss of $(_ref_round(value)) W, more than every $region reference unit " *
                    "at its rating ($(_ref_round(limit)) W with the $(round(Int, 100loss_tol)) % " *
                    "loss tolerance). " *
                    (isempty(assumed) ? "" : "The reference losses rest on a labeled assumption " *
                        "($(join(assumed, ", "))), not on loss values that a source prints. ") *
                    "Check the $(kind == "load" ? "series resistance" : "no-load conductance") " *
                    "and its base.", ev))
            end
        end
    end
    isempty(off_reference) || push!(findings, Finding(INFO, "I.PROV.XFMR_Z_OFF_REFERENCE",
        :provenance, :transformer, nothing,
        "$(length(off_reference)) transformer impedance(s) lie outside the range of the $region " *
        "reference units at their rating and voltage, delivery tolerance included, but within " *
        "a factor of $(z_factor) of it: " *
        join(unique([d["transformer"] for d in off_reference]), ", ") *
        ". Units of another supplier or period differ by this much; confirm the values if " *
        "they were meant to be the region's units.",
        Dict{String,Any}("region" => region, "z_band_factor" => z_factor,
                         "transformers" => off_reference)))
    isempty(off_series) || push!(findings, Finding(INFO, "I.PROV.XFMR_RATING_OFF_SERIES",
        :provenance, :transformer, nothing,
        "$(length(off_series)) transformer(s) have a rating that no $region reference unit " *
        "of their type and voltage has; they are compared with the nearest ratings: " *
        join(off_series, ", ") * ".",
        Dict{String,Any}("region" => region, "transformers" => off_series)))
    isempty(unmatched) || push!(findings, Finding(INFO, "I.PROV.XFMR_REFERENCE_UNMATCHED",
        :provenance, :transformer, nothing,
        "$(length(unmatched)) transformer(s) have no comparable $region reference unit " *
        "(type, frequency or voltage) and were not checked: " * join(unmatched, ", ") * ".",
        Dict{String,Any}("region" => region, "transformers" => unmatched,
                         "reasons" => Dict(k => by[k]["reason"] for k in unmatched))))
    Dict{String,Any}("status" => "checked", "region" => region, "n_checked" => n_checked,
                     "by_transformer" => by)
end
