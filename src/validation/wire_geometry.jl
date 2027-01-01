# validation/wire_geometry.jl
#
# Physical realizability and model-assumption checks for the wire_data and
# line_geometry libraries, plus network-wide frequency consistency. Runs on
# the raw (uncompiled) dicts so datasets can be audited without compiling;
# `compile_linecode` independently hard-errors on the E-class violations and
# @warns on the assumption-validity ones.
#
# Split of severities (see docs/src/findings.md for the full rationale and
# literature references):
#   E — physically impossible (GMR > radius, overlapping conductors,
#       non-nesting cable layers): the data cannot describe a real conductor.
#   W — implausible values or inputs that strain the validity domain of the
#       analytical impedance models (Carson 1926; Deri et al. 1981;
#       Pollaczek 1926 / Saad et al. 1996; Kersting & Green 2011;
#       Jensen et al. 2001).
#   I — worth knowing (atypical current density).

# The plausibility windows of the W/I checks below are configuration:
# `[domain_rules.wire_geometry]` in config/default.toml states each default
# and its rationale. `domain_rules_check` reads them through
# `_wire_geometry_thresholds`.

# Validity limit of the low-order Carson series truncation, k = √(ωμ₀/ρ)·S ≪ 1
# (Carson 1926; Kersting & Green 2011). A property of the series, not of the
# data, so it is not a configuration key; `compile_linecode` warns on it too.
const _CARSON_K_MAX = 0.25

# `compile_linecode` warns against the packaged default soil window; it takes
# no configuration.
const _EARTH_RHO_RANGE = Tuple(Float64.(
    _PACKAGED_DEFAULTS["domain_rules"]["wire_geometry"]["earth_resistivity_range_ohm_m"]))

const _WIRE_GEOMETRY_RANGE_KEYS = ("implied_resistivity_range_ohm_m", "eps_r_range",
    "current_density_range_a_mm2", "earth_resistivity_range_ohm_m", "inline_z_per_m_range_ohm")
const _WIRE_GEOMETRY_SCALAR_KEYS = ("gmr_ratio_min", "clearance_min_m", "clearance_max_m")

"""
    _wire_geometry_thresholds(thresholds) -> NamedTuple

The `[domain_rules.wire_geometry]` windows from a `[domain_rules]` dict (which
may be partial), merged over the packaged defaults. Ranges come back as
`(low, high)` tuples. Throws `ArgumentError` for a range that is not two finite
numbers with `low <= high`, or a scalar that is not a finite number.
"""
function _wire_geometry_thresholds(thresholds::AbstractDict)
    cfg = _config_section(Dict{String,Any}("domain_rules" => thresholds), "domain_rules", "wire_geometry")
    vals = Pair{Symbol,Any}[]
    for key in _WIRE_GEOMETRY_RANGE_KEYS
        r = cfg[key]
        (r isa AbstractVector && length(r) == 2 &&
         all(x -> x isa Real && !(x isa Bool) && isfinite(x), r) && r[1] <= r[2]) ||
            throw(ArgumentError("domain_rules.wire_geometry.$key must be [low, high] with finite low <= high, got $(repr(r))"))
        push!(vals, Symbol(key) => (Float64(r[1]), Float64(r[2])))
    end
    for key in _WIRE_GEOMETRY_SCALAR_KEYS
        v = cfg[key]
        v isa Real && !(v isa Bool) && isfinite(v) ||
            throw(ArgumentError("domain_rules.wire_geometry.$key must be a finite number, got $(repr(v))"))
        push!(vals, Symbol(key) => Float64(v))
    end
    (; vals...)
end

"Carson series parameter k = √(ωμ₀/ρ)·S for image distance S [m]."
_carson_k(S::Float64, f::Float64, rho::Float64)::Float64 =
    sqrt(2pi * f * _MU0 / rho) * S

"""
Critical skin/proximity frequency ``f_{crit} = ρ_c / (π r^2 μ_0 μ_r)`` below which
constant `r_ac` and GMR-based internal inductance are valid (Jensen et al.
2001). ``ρ_c`` is the conductor's implied resistivity, r its radius, μᵣ = 1.
"""
_f_critical(rho_impl::Float64, r::Float64)::Float64 =
    rho_impl / (pi * r^2 * _MU0)

"Implied conductor resistivity ρ = r_dc·π·radius² [Ω·m], or `nothing`."
function _implied_resistivity(w::Dict{String,Any})::Union{Float64,Nothing}
    r = get(w, "r_dc", get(w, "r_ac", nothing))
    rad = get(w, "radius", nothing)
    (r === nothing || rad === nothing) && return nothing
    Float64(r) * pi * Float64(rad)^2
end

"Physical radius of a wire_data entry, falling back to gmr/0.7788."
function _wire_radius(w::Dict{String,Any})::Union{Float64,Nothing}
    haskey(w, "radius") && return Float64(w["radius"])
    haskey(w, "gmr")    && return Float64(w["gmr"]) / _GMR_FACTOR
    nothing
end

# ---------------------------------------------------------------------------
# wire_data checks
# ---------------------------------------------------------------------------

function _check_wire_data(net, findings, n_checks, wg=_wire_geometry_thresholds(_domain_thresholds()))
    for (id, w) in get(net, "wire_data", Dict())
        w isa Dict || continue
        n_checks[] += 1

        gmr = get(w, "gmr", nothing); rad = get(w, "radius", nothing)
        if gmr !== nothing && rad !== nothing
            g, r = Float64(gmr), Float64(rad)
            if g > r * (1 + 1e-9)
                push!(findings, Finding(ERROR, "E.DOM.WIRE_GMR_EXCEEDS_RADIUS",
                    :domain_rules, :wire_data, id,
                    "wire_data '$id': gmr ($(g) m) exceeds radius ($(r) m) — " *
                    "physically impossible; GMR ≤ radius for any internal " *
                    "current distribution (= 0.7788·radius for a solid round " *
                    "conductor, lower for stranded/ACSR).",
                    Dict{String,Any}("gmr" => g, "radius" => r)))
            elseif g / r < wg.gmr_ratio_min
                push!(findings, Finding(WARNING, "W.DOM.WIRE_GMR_RATIO",
                    :domain_rules, :wire_data, id,
                    "wire_data '$id': gmr/radius = $(round(g / r, sigdigits=3)) " *
                    "is below $(wg.gmr_ratio_min) — real conductors span " *
                    "~0.35 (ACSR 6/1) to 0.826 (61-strand); check for a " *
                    "units or transcription error.",
                    Dict{String,Any}("gmr_ratio" => g / r)))
            end
        end

        rdc = get(w, "r_dc", nothing); rac = get(w, "r_ac", nothing)
        if rdc !== nothing && rac !== nothing && Float64(rac) < Float64(rdc)
            push!(findings, Finding(WARNING, "W.DOM.WIRE_RAC_BELOW_RDC",
                :domain_rules, :wire_data, id,
                "wire_data '$id': r_ac ($(rac) Ω/m) < r_dc ($(rdc) Ω/m) — " *
                "skin and proximity effects can only increase resistance.",
                Dict{String,Any}("r_ac" => Float64(rac), "r_dc" => Float64(rdc))))
        end

        rho_impl = _implied_resistivity(w)
        if rho_impl !== nothing &&
           !(wg.implied_resistivity_range_ohm_m[1] <= rho_impl <= wg.implied_resistivity_range_ohm_m[2])
            push!(findings, Finding(WARNING, "W.DOM.WIRE_IMPLIED_RESISTIVITY",
                :domain_rules, :wire_data, id,
                "wire_data '$id': implied conductor resistivity " *
                "r·π·radius² = $(round(rho_impl, sigdigits=3)) Ω·m is outside " *
                "the metallic range [$(wg.implied_resistivity_range_ohm_m[1]), " *
                "$(wg.implied_resistivity_range_ohm_m[2])] (Cu 1.72e-8 per IEC 60228 … steel " *
                "~1.4e-7, allowing stranding/fill). A factor ~1e3 off usually " *
                "means an Ω/km value entered in the Ω/m field.",
                Dict{String,Any}("implied_resistivity" => rho_impl)))
        end

        eps_r = get(w, "eps_r", nothing)
        if eps_r !== nothing && !(wg.eps_r_range[1] <= Float64(eps_r) <= wg.eps_r_range[2])
            push!(findings, Finding(WARNING, "W.DOM.WIRE_EPS_R_RANGE",
                :domain_rules, :wire_data, id,
                "wire_data '$id': eps_r = $(eps_r) is outside the usual " *
                "insulation range [$(wg.eps_r_range[1]), $(wg.eps_r_range[2])] " *
                "(XLPE 2.3, EPR ~3, PVC 3–8; IEC 60287-1-1).",
                Dict{String,Any}("eps_r" => Float64(eps_r))))
        end

        imax = get(w, "i_max", nothing)
        radw = _wire_radius(w)
        if imax !== nothing && radw !== nothing && radw > 0
            j = Float64(imax) / (pi * radw^2 * 1e6)   # A/mm²
            if !(wg.current_density_range_a_mm2[1] <= j <= wg.current_density_range_a_mm2[2])
                push!(findings, Finding(INFO, "I.DOM.WIRE_CURRENT_DENSITY",
                    :domain_rules, :wire_data, id,
                    "wire_data '$id': i_max implies a current density of " *
                    "$(round(j, sigdigits=3)) A/mm² — outside the typical " *
                    "continuous-rating range " *
                    "[$(wg.current_density_range_a_mm2[1]), $(wg.current_density_range_a_mm2[2])] A/mm².",
                    Dict{String,Any}("current_density_A_mm2" => j)))
            end
        end

        missing_ins = _missing_insulation_fields(w)
        if !isempty(missing_ins)
            push!(findings, Finding(WARNING, "W.DOM.WIRE_INSULATION_MISSING",
                :domain_rules, :wire_data, id,
                "wire_data '$id': cable without $(join(missing_ins, " and ")), " *
                "so a linecode compiled from it has zero shunt capacitance " *
                "and no charging current for this cable. Add both insulation " *
                "dimensions and eps_r.",
                Dict{String,Any}("missing_fields" => missing_ins,
                                 "kind" => w["kind"])))
        end

        _check_cable_layers(id, w, findings)
    end
end

# Cable layer radii must nest: core < insulation outer ≤ shield/strand circle
# ≤ overall. Violations make the construction unbuildable → ERROR.
function _check_cable_layers(id, w, findings)
    kind = get(w, "kind", "")
    kind in ("cn_cable", "ts_cable") || return
    layer_error(msg) = push!(findings, Finding(ERROR, "E.DOM.WIRE_CABLE_LAYERS",
        :domain_rules, :wire_data, id,
        "wire_data '$id': $msg — cable layers must nest radially.", nothing))

    radw  = _wire_radius(w)
    d_ins = get(w, "d_insulation", nothing)
    t_ins = get(w, "t_insulation", nothing)
    if d_ins !== nothing
        r_ins = Float64(d_ins) / 2
        radw !== nothing && radw >= r_ins &&
            layer_error("core radius ($(radw) m) ≥ insulation outer radius ($(r_ins) m)")
        t_ins !== nothing && Float64(t_ins) >= r_ins &&
            layer_error("t_insulation ($(t_ins) m) ≥ d_insulation/2 ($(r_ins) m)")
        t_ins !== nothing && Float64(t_ins) <= 0 &&
            layer_error("t_insulation ($(t_ins) m) is not positive, so the " *
                        "insulation capacitance is undefined")
    end
    if kind == "cn_cable" && haskey(w, "d_cable") && haskey(w, "d_strand")
        R = (Float64(w["d_cable"]) - Float64(w["d_strand"])) / 2
        R <= 0 &&
            layer_error("d_strand ($(w["d_strand"]) m) ≥ d_cable ($(w["d_cable"]) m)")
        d_ins !== nothing && R > 0 && R < Float64(d_ins) / 2 &&
            layer_error("concentric-neutral strand circle radius ($(R) m) lies " *
                        "inside the insulation (d_insulation/2 = $(Float64(d_ins)/2) m)")
    end
    if kind == "ts_cable" && haskey(w, "d_shield")
        d_ins !== nothing && Float64(w["d_shield"]) < Float64(d_ins) &&
            layer_error("d_shield ($(w["d_shield"]) m) < d_insulation ($(d_ins) m)")
        haskey(w, "d_cable") && Float64(w["d_shield"]) > Float64(w["d_cable"]) &&
            layer_error("d_shield ($(w["d_shield"]) m) > d_cable ($(w["d_cable"]) m)")
    end
end

# ---------------------------------------------------------------------------
# line_geometry checks
# ---------------------------------------------------------------------------

function _check_line_geometry(net, findings, n_checks, wg=_wire_geometry_thresholds(_domain_thresholds()))
    wire_lib = get(net, "wire_data", Dict())
    for (id, geo) in get(net, "line_geometry", Dict())
        geo isa Dict || continue
        conds = get(geo, "conductors", nothing)
        conds isa AbstractVector || continue
        n_checks[] += 1

        model = string(get(geo, "earth_model", "modified_carson"))
        rho   = Float64(get(geo, "earth_resistivity", 100.0))
        f     = haskey(geo, "frequency") ? Float64(geo["frequency"]) : nothing

        if !(wg.earth_resistivity_range_ohm_m[1] <= rho <= wg.earth_resistivity_range_ohm_m[2])
            push!(findings, Finding(WARNING, "W.DOM.GEOM_EARTH_RESISTIVITY",
                :domain_rules, :line_geometry, id,
                "line_geometry '$id': earth_resistivity = $rho Ω·m is outside " *
                "[$(wg.earth_resistivity_range_ohm_m[1]), $(wg.earth_resistivity_range_ohm_m[2])] — practical " *
                "soils span ~10–1000 Ω·m.",
                Dict{String,Any}("earth_resistivity" => rho)))
        end

        # gather positions / radii / wire refs (skip unresolved wires —
        # E.INT.UNKNOWN_WIRE_DATA covers those)
        xs = Float64[]; ys = Float64[]; radii = Union{Float64,Nothing}[]
        cap_radii = Union{Float64,Nothing}[]
        kinds = String[]; wids = String[]
        for c in conds
            c isa Dict || continue
            haskey(c, "x") && haskey(c, "y") || continue
            push!(xs, Float64(c["x"])); push!(ys, Float64(c["y"]))
            w = get(wire_lib, string(get(c, "wire_data", "")), nothing)
            # Outside radius of the whole construction (the cable, not its core).
            push!(radii, w isa Dict ? (r = _wire_radius(w);
                r === nothing ? nothing : _construction_radius(w, r)) : nothing)
            push!(cap_radii, w isa Dict ? (haskey(w, "cap_radius") ?
                Float64(w["cap_radius"]) : _wire_radius(w)) : nothing)
            push!(kinds, w isa Dict ? string(get(w, "kind", "")) : "")
            push!(wids,  string(get(c, "wire_data", "")))
        end
        n = length(xs)

        # conductor circles must not overlap
        for i in 1:n, j in i+1:n
            (radii[i] === nothing || radii[j] === nothing) && continue
            d = hypot(xs[i] - xs[j], ys[i] - ys[j])
            if d < radii[i] + radii[j] - 1e-12
                push!(findings, Finding(ERROR, "E.DOM.GEOM_CONDUCTOR_OVERLAP",
                    :domain_rules, :line_geometry, id,
                    "line_geometry '$id': conductors $i and $j overlap — " *
                    "center distance $(round(d, sigdigits=4)) m < sum of " *
                    "radii $(round(radii[i] + radii[j], sigdigits=4)) m.",
                    Dict{String,Any}("conductors" => [i, j], "distance" => d)))
            end
        end

        # a bare conductor above ground must clear the earth surface
        for i in 1:n
            (kinds[i] == "overhead" && cap_radii[i] !== nothing) || continue
            if 0 < ys[i] <= cap_radii[i]
                push!(findings, Finding(ERROR, "E.DOM.GEOM_CONDUCTOR_OVERLAP",
                    :domain_rules, :line_geometry, id,
                    "line_geometry '$id': conductor $i at height $(ys[i]) m " *
                    "touches or intersects the earth surface (radius " *
                    "$(cap_radii[i]) m).",
                    Dict{String,Any}("conductors" => [i], "with" => "earth",
                                     "height" => ys[i], "radius" => cap_radii[i])))
            end
        end

        # overhead clearance plausibility (unit-slip catcher: ft as m)
        for i in 1:n
            kinds[i] == "overhead" || continue
            if 0 < ys[i] < wg.clearance_min_m || ys[i] > wg.clearance_max_m
                push!(findings, Finding(WARNING, "W.DOM.GEOM_CLEARANCE",
                    :domain_rules, :line_geometry, id,
                    "line_geometry '$id': overhead conductor $i at height " *
                    "$(ys[i]) m — below typical statutory clearance " *
                    "($(wg.clearance_min_m) m) or implausibly high " *
                    "(> $(wg.clearance_max_m) m); check for a feet-as-meters slip.",
                    Dict{String,Any}("conductor" => i, "y" => ys[i])))
                break   # one finding per geometry suffices
            end
        end

        # thin-wire capacitance validity: (r_i + r_j)/d over overhead pairs,
        # with the electrostatic radius (cap_radius, else radius)
        if string(get(geo, "capacitance_model", "thin_wire")) == "thin_wire"
            oh = [i for i in 1:n if kinds[i] == "overhead" && ys[i] > 0 &&
                                    radii[i] !== nothing]
            caps = Float64[haskey(wire_lib[wids[i]], "cap_radius") ?
                           Float64(wire_lib[wids[i]]["cap_radius"]) : radii[i]
                           for i in oh]
            ratio, (a, b) = _thin_wire_ratio(caps, xs[oh], ys[oh])
            if ratio > _THIN_WIRE_RATIO_MAX
                push!(findings, Finding(WARNING, "W.DOM.GEOM_THIN_WIRE",
                    :domain_rules, :line_geometry, id,
                    "line_geometry '$id': conductors $(oh[a]) and $(oh[b]) " *
                    "are close for their size ((r_i + r_j)/d = " *
                    "$(round(ratio, sigdigits=3)) > $(_THIN_WIRE_RATIO_MAX)) — " *
                    "the thin-wire capacitance model is inaccurate there " *
                    "(about 5 % error in the mutual capacitance at 0.5, more " *
                    "beyond) and, for touching insulated cores, gives a " *
                    "positive mutual between opposite cores. Set " *
                    "capacitance_model = \"charge_simulation\".",
                    Dict{String,Any}("ratio" => ratio,
                                     "conductors" => [oh[a], oh[b]],
                                     "threshold" => _THIN_WIRE_RATIO_MAX)))
            end
        end

        # a requested temperature that some conductor or cable screen is not at.
        # A malformed number is E.SCHEMA.TYPE's to report.
        t = get(geo, "temperature", nothing)
        if _is_number(t)
            used = Dict(wid => wire_lib[wid] for wid in unique(wids)
                        if get(wire_lib, wid, nothing) isa Dict &&
                           _is_number(get(wire_lib[wid], "temperature_ref", 20.0)))
            kept = Dict{String,Any}(wid => _wire_temperature_ref(w) for (wid, w) in used
                                    if _temperature_uncorrected(w, t))
            screens = Dict{String,Any}(wid => _screen_temperature(w) for (wid, w) in used
                                       if !(_screen_temperature(w) in (nothing, Float64(t))))
            if !isempty(kept) || !isempty(screens)
                push!(findings, Finding(WARNING, "W.DOM.GEOM_TEMPERATURE_NOT_APPLIED",
                    :domain_rules, :line_geometry, id,
                    _temperature_not_applied_message(id, Float64(t), kept, screens),
                    Dict{String,Any}("temperature" => Float64(t),
                                     "resistance_temperatures" => kept,
                                     "screen_temperatures" => screens)))
            end
        end

        f === nothing && continue   # remaining checks need the frequency

        # Carson truncation validity: k = √(ωμ₀/ρ)·S must stay ≪ 1
        # (Carson 1926; Kersting & Green 2011). Image distances need heights;
        # buried conductors sit at the surface for this estimate.
        if model in ("modified_carson", "full_carson") && n >= 1
            kmax = 0.0
            for i in 1:n
                hi = max(ys[i], 0.0)
                kmax = max(kmax, _carson_k(max(2hi, 1e-3), f, rho))
                for j in i+1:n
                    S = hypot(xs[i] - xs[j], max(ys[i], 0.0) + max(ys[j], 0.0))
                    kmax = max(kmax, _carson_k(max(S, 1e-3), f, rho))
                end
            end
            if kmax > _CARSON_K_MAX
                push!(findings, Finding(WARNING, "W.DOM.GEOM_CARSON_VALIDITY",
                    :domain_rules, :line_geometry, id,
                    "line_geometry '$id': Carson series parameter " *
                    "k = √(ωμ₀/ρ)·S reaches $(round(kmax, sigdigits=3)) " *
                    "(> $(_CARSON_K_MAX)) — the low-order truncation used by " *
                    "$(model) degrades for wide spacings, low earth " *
                    "resistivity, or high frequency (Carson 1926; Kersting & " *
                    "Green 2011). Consider earth_model = \"deri\".",
                    Dict{String,Any}("k_max" => kmax)))
            end
        end

        # buried conductors vs earth model
        if any(<(0.0), ys)
            if model == "full_carson"
                push!(findings, Finding(WARNING, "W.DOM.GEOM_BURIED_EARTH_MODEL",
                    :domain_rules, :line_geometry, id,
                    "line_geometry '$id': buried conductor(s) with " *
                    "earth_model = \"full_carson\" — the engine evaluates them " *
                    "at the surface; the rigorous buried-conductor theory is " *
                    "Pollaczek (1926) / Saad et al. (1996). Negligible at " *
                    "power frequency (burial depth ≪ earth skin depth), but " *
                    "the approximation is now explicit.", nothing))
            elseif model == "deri"
                p_mag = sqrt(rho / (2pi * f * _MU0))   # |complex depth| ~ /√2 factor omitted, conservative
                dmax = -minimum(ys)
                if dmax > 0.1 * p_mag
                    push!(findings, Finding(WARNING, "W.DOM.GEOM_BURIED_EARTH_MODEL",
                        :domain_rules, :line_geometry, id,
                        "line_geometry '$id': burial depth $(dmax) m exceeds " *
                        "10 % of the complex-depth magnitude " *
                        "($(round(p_mag, sigdigits=3)) m) — Deri's image " *
                        "approximation assumes |y| ≪ |p| (Deri et al. 1981).",
                        Dict{String,Any}("depth" => dmax, "p_mag" => p_mag)))
                end
            end
        end

        # skin/proximity validity: f must stay below f_crit for every wire
        for i in 1:n
            w = get(wire_lib, wids[i], nothing)
            w isa Dict || continue
            rho_impl = _implied_resistivity(w)
            r = radii[i]
            (rho_impl === nothing || r === nothing || r <= 0) && continue
            fc = _f_critical(rho_impl, r)
            if f > fc
                push!(findings, Finding(WARNING, "W.DOM.WIRE_SKIN_FREQUENCY",
                    :domain_rules, :line_geometry, id,
                    "line_geometry '$id': frequency $(f) Hz exceeds the " *
                    "critical skin frequency $(round(fc, sigdigits=3)) Hz of " *
                    "wire '$(wids[i])' — constant r_ac and GMR-based internal " *
                    "inductance degrade above f_crit = ρ/(π r² μ₀) (Jensen et " *
                    "al. 2001; Urquhart & Thomson 2015).",
                    Dict{String,Any}("wire_data" => wids[i], "f_critical" => fc)))
                break
            end
        end
    end
end

# ---------------------------------------------------------------------------
# frequency consistency — check-only; nothing is ever defaulted or rescaled
# ---------------------------------------------------------------------------

function _check_frequency_consistency(net, findings, n_checks)
    entries = Tuple{String,String,Float64}[]   # (component_type, id, f)
    for (id, geo) in get(net, "line_geometry", Dict())
        geo isa Dict && haskey(geo, "frequency") &&
            push!(entries, ("line_geometry", id, Float64(geo["frequency"])))
    end
    for (id, lc) in get(net, "linecode", Dict())
        lc isa Dict || continue
        d = get(lc, "derivation", nothing)
        d isa Dict && _is_finite_number(get(d, "frequency", nothing)) &&
            push!(entries, ("linecode", id, Float64(d["frequency"])))
    end
    isempty(entries) && return
    n_checks[] += 1

    f_meta = get(get(net, "meta", Dict()), "frequency", nothing)
    if f_meta !== nothing
        fm = Float64(f_meta)
        off = [(t, id, f) for (t, id, f) in entries if !isapprox(f, fm; rtol=1e-9)]
        if !isempty(off)
            desc = join(("$t '$id' ($(f) Hz)" for (t, id, f) in off), ", ")
            push!(findings, Finding(WARNING, "W.DOM.FREQUENCY_MISMATCH",
                :domain_rules, :network, nothing,
                "meta.frequency is $(fm) Hz but $(length(off)) object(s) " *
                "declare a different frequency: $desc. Frequencies are never " *
                "rescaled — recompile or fix the data.",
                Dict{String,Any}("meta_frequency" => fm,
                                 "offenders" => [Dict("type" => t, "id" => id,
                                                      "frequency" => f)
                                                 for (t, id, f) in off])))
        end
    else
        fs = sort(unique(round.(getindex.(entries, 3), digits=6)))
        if length(fs) > 1
            push!(findings, Finding(WARNING, "W.DOM.MIXED_FREQUENCY",
                :domain_rules, :network, nothing,
                "line_geometry / linecode-derivation frequencies disagree " *
                "within one network: $(fs) Hz. Set meta.frequency and " *
                "recompile the outliers — impedances at different " *
                "frequencies must not share a network.",
                Dict{String,Any}("frequencies" => fs)))
        end
    end
end

# ---------------------------------------------------------------------------
# Inline absolute line impedances — plausibility of the implied per-length
# values when a descriptive length is present. Catches per-meter data
# mislabeled as section totals (and vice versa).
# ---------------------------------------------------------------------------

# The plausible per-meter self-impedance window is
# `domain_rules.wire_geometry.inline_z_per_m_range_ohm`.
function _check_inline_line_impedance(net, findings, n_checks, wg=_wire_geometry_thresholds(_domain_thresholds()))
    for (id, l) in get(net, "line", Dict())
        l isa Dict && _line_has_inline_z(l) || continue
        len = get(l, "length", nothing)
        len isa Number && Float64(len) > 0 || continue
        n_checks[] += 1
        R = _pattern_keys_to_matrix(l, "R_series_")
        X = _pattern_keys_to_matrix(l, "X_series_")
        R isa AbstractMatrix && _all_finite(R) && _all_finite(X) || continue
        n = size(R, 1)
        Xm = (X isa AbstractMatrix && size(X) == size(R)) ? X : zeros(n, n)
        z_self = maximum(hypot(R[i, i], Xm[i, i]) for i in 1:n)
        z_pm = z_self / Float64(len)
        if !(wg.inline_z_per_m_range_ohm[1] <= z_pm <= wg.inline_z_per_m_range_ohm[2])
            push!(findings, Finding(WARNING, "W.DOM.LINE_IMPLIED_PER_LENGTH",
                :domain_rules, :line, id,
                "Line '$id' carries inline ABSOLUTE matrices and a length of " *
                "$(len) m, implying $(round(z_pm, sigdigits=3)) Ω/m self " *
                "impedance — outside the plausible distribution range " *
                "$(wg.inline_z_per_m_range_ohm) Ω/m. Inline line matrices are section " *
                "totals [Ω], never scaled by length; check the values are " *
                "not per-meter data mislabeled as totals.",
                Dict{String,Any}("implied_z_per_m" => z_pm,
                                 "z_self_ohm" => z_self,
                                 "length" => Float64(len))))
        end
    end
end
