# Voltage bound injection pass.
#
# For each bus that is missing bounds, injects v_min/v_max (solver
# regularization), vpn/vpp (power-quality standards), and vuf_max.
#
# Never overwrites existing bounds.  Source buses are skipped for vpn/vpp/vneg
# (their voltages are fixed by the voltage source, not constrained by bounds).
#
# Declared supply voltage priority:
#   1. bus["v_declared"]          — explicit field set at import time, OR the
#                                   value written by the voltage-snap pass below
#   2. recipe.v_declared_lv/mv/hv — recipe-level regional fallback
#   3. v_nom from voltage_level_analysis — last resort

# ── Voltage-level snapping ───────────────────────────────────────────────────
#
# Nominal system voltages in common use, stored PHASE-TO-NEUTRAL (per-conductor)
# to match how v_nom is reported by voltage_level_analysis. The familiar
# line-to-line name is given alongside. Used by the optional snap pass to pull
# imported 240/250 V transformers onto the standard 230 V (etc.).
#
# The presets are named after IEC 60038 and ANSI C84.1, but the lists are common
# practice: they have not been checked against the tables of either standard, and
# neither list is complete. A level missing from a list matters when a listed one
# lies within the snap tolerance of it, because a bus at the missing level is then
# moved to the wrong one.

const _VOLTAGE_PRESETS = Dict{String,Vector{Float64}}(
    # 50 Hz systems (Europe / Australia / UK). L-N values. Up to 35 kV both the
    # 3/6/10/20/30/35 kV and the 3.3/6.6/11/22/33 kV series are in use, 6 to 10 %
    # apart, so a value between two of them is often ambiguous (`_snap_candidates`).
    # 35 kV stays in the list although it is 5.7 % from 33 kV: without it a 35 kV
    # network silently becomes 33 kV. The price is that a 33 kV network whose
    # source is not at 1.0 pu is reported instead of snapped.
    "IEC_50Hz" => [
        230.0,                 # 230 V L-N  (400 V L-L)  LV
        400.0,                 # 400 V L-N  (690 V L-L)  LV
        3000.0   / sqrt(3),    # 3 kV   L-L  MV
        3300.0   / sqrt(3),    # 3.3 kV L-L
        6000.0   / sqrt(3),    # 6 kV   L-L
        6600.0   / sqrt(3),    # 6.6 kV L-L
        10000.0  / sqrt(3),    # 10 kV  L-L
        11000.0  / sqrt(3),    # 11 kV  L-L
        20000.0  / sqrt(3),    # 20 kV  L-L
        22000.0  / sqrt(3),    # 22 kV  L-L
        30000.0  / sqrt(3),    # 30 kV  L-L
        33000.0  / sqrt(3),    # 33 kV  L-L
        35000.0  / sqrt(3),    # 35 kV  L-L
        66000.0  / sqrt(3),    # 66 kV  L-L  HV
        132000.0 / sqrt(3),    # 132 kV L-L
        220000.0 / sqrt(3),    # 220 kV L-L
        275000.0 / sqrt(3),    # 275 kV L-L
        400000.0 / sqrt(3),    # 400 kV L-L  EHV
    ],
    # 60 Hz systems (North America). L-N / per-leg values. Known gaps: 12 kV snaps
    # to 12.47 kV, 13.8 kV to 13.2 kV, 22.9 kV to 24.9 kV, 127 V to 120 V and 254 V
    # to 277 V. Add them through `levels` for a network that has them.
    "ANSI_60Hz" => [
        120.0,                 # 120 V  (split-phase leg / 208Y L-N)
        277.0,                 # 277 V L-N  (480 V L-L)
        7200.0,                # 7.2 kV L-N (12.47 kV L-L)
        7620.0,                # 7.62 kV L-N (13.2 kV L-L)
        14400.0,               # 14.4 kV L-N (24.9 kV L-L)
        19920.0,               # 19.92 kV L-N (34.5 kV L-L)
    ],
    "none" => Float64[],
)

"""
    _resolve_snap_levels(snap_cfg) -> Vector{Float64}

Merge the named-preset level list with any user `levels` (custom phase-to-neutral
volts), de-duplicated and sorted. Unknown presets fall back to an empty list
(custom `levels` only).
"""
function _resolve_snap_levels(snap_cfg::Dict)::Vector{Float64}
    preset  = string(get(snap_cfg, "preset", "IEC_50Hz"))
    base    = get(_VOLTAGE_PRESETS, preset, Float64[])
    custom  = Float64.(get(snap_cfg, "levels", Float64[]))
    sort(unique(vcat(base, custom)))
end

# With two levels in the tolerance band, the nearest one is taken only when it is
# at least this many times closer than the other. The value is a judgment: 10.5 kV,
# the usual no-load voltage of a transformer feeding a 10 kV network, is 5 % from
# 10 kV and 4.5 % from 11 kV, so the distances alone must not decide it.
const _SNAP_CLEAR_RATIO = 2.0

# `v` may come from a source setpoint, which is often a few percent off the nominal
# voltage. A second level this near is therefore never ruled out by a nearer one: a
# 33 kV network with its source at 1.05 pu is at 34.65 kV, 1 % from 35 kV. The value
# covers setpoints of about ±6 % and stays below the 7.3 % between 10.2 and 11 kV,
# so that a value 2 % off a 10 or 11 kV level still snaps.
const _SNAP_SETPOINT_RANGE = 0.07

# A value this near a level is that level, whatever its neighbors: 33 kV is not
# reported although 35 kV is 5.7 % away. It covers rounded names only (13.2 kV/√3
# is 7621 V for the 7620 V level, 1.3e-4) and stays below the 5.7e-4 between
# 1.06 · 33 kV and 35 kV.
const _SNAP_AT_LEVEL = 2e-4

# Levels nearer to each other than this are two values of one level and never make
# a voltage ambiguous. It is above the difference between the two usual values of
# a level (400 V/√3 = 230.94 V and 230 V, 0.4 %) and below the smallest gap between
# different levels of a preset (33 and 35 kV, 5.7 %).
const _SNAP_SAME_LEVEL = 0.01

"""
    _snap_candidates(v, levels, tol) -> Vector{Float64}

The levels `v` may stand for, nearest first: empty when no level has a relative
distance `|v/std − 1|` within `tol`, one level when the nearest is the clear
choice, and two when another level is also plausible. The nearest is clear when
`v` is at that level (`_SNAP_AT_LEVEL`). Otherwise another level rules it out when
it is within `_SNAP_SETPOINT_RANGE`, or within `tol` and less than
`_SNAP_CLEAR_RATIO` times as far. Levels that are nearly equal
(`_SNAP_SAME_LEVEL`) count as one, and the nearest of them is returned.
"""
function _snap_candidates(v::Float64, levels::AbstractVector{<:Real}, tol::Float64)::Vector{Float64}
    rel(std) = abs(v / std - 1.0)
    near = sort!(Float64[std for std in levels if std > 0 && rel(std) <= max(tol, _SNAP_SETPOINT_RANGE)]; by=rel)
    isempty(near) && return near
    best = first(near)
    rel(best) <= tol || return Float64[]
    rel(best) <= _SNAP_AT_LEVEL && return [best]
    i = findfirst(std -> abs(std / best - 1.0) > _SNAP_SAME_LEVEL, near)
    i === nothing && return [best]
    other = near[i]
    clear = rel(other) > _SNAP_SETPOINT_RANGE && rel(other) >= _SNAP_CLEAR_RATIO * rel(best)
    clear ? [best] : [best, other]
end

"""
    _snap_voltage(v, levels, tol) -> Float64

Snap `v` to the nearest standard level in `levels` within the relative tolerance
`tol`. Return `v` unchanged when no level qualifies or when two are plausible
(`_snap_candidates`).
"""
function _snap_voltage(v::Float64, levels::AbstractVector{<:Real}, tol::Float64)::Float64
    near = _snap_candidates(v, levels, tol)
    length(near) == 1 ? only(near) : v
end

"""
    _apply_voltage_snap!(net′, entries, snap_cfg, bus_voltage_map; findings)

Optional augment pass: when `snap_cfg["enabled"]`, snap each bus's derived
nominal (`v_nom`) to the nearest standard level (within tolerance) and write the
result as `bus["v_declared"]`, so the downstream bounds passes reference the
standardized voltage. Buses that already carry an explicit `v_declared`, or
whose `v_nom` does not move under snapping, are left untouched. Each write is
recorded as a `TransformEntry`. Buses left alone because two levels are
plausible are reported as `I.PROV.VOLTAGE_SNAP_AMBIGUOUS`, one Finding per
pair of levels.
"""
function _apply_voltage_snap!(net′::Dict{String,Any},
                               entries::Vector{TransformEntry},
                               snap_cfg::Dict,
                               bus_voltage_map::Dict{String,Float64};
                               findings::Vector{Finding}=Finding[])
    get(snap_cfg, "enabled", false) === true || return
    levels = _resolve_snap_levels(snap_cfg)
    isempty(levels) && return
    tol = Float64(get(snap_cfg, "tolerance", 0.10))

    ambiguous = Dict{Vector{Float64},Vector{Tuple{String,Float64}}}()   # levels => (bus, v_nom)
    for (bid, bus) in get(net′, "bus", Dict())
        bus isa Dict || continue
        haskey(bus, "v_declared") && continue        # respect explicit value
        v_nom = get(bus_voltage_map, bid, nothing)
        v_nom === nothing && continue                 # islanded bus
        near = _snap_candidates(Float64(v_nom), levels, tol)
        length(near) == 2 && push!(get!(ambiguous, sort(near), Tuple{String,Float64}[]), (bid, v_nom))
        length(near) == 1 || continue                 # no level, or no clear one
        snapped = only(near)
        snapped == v_nom && continue                  # already standard

        bus["v_declared"] = snapped
        push!(entries, TransformEntry(
            :bus, bid, "v_declared", nothing, snapped,
            "IEC60038_snap", :heuristic,
            "v_nom=$(round(v_nom, digits=1)) V snapped to standard level " *
            "$(round(snapped, digits=1)) V (tol $(round(Int, tol*100))%)"))
    end
    for pair in sort!(collect(keys(ambiguous)))
        buses = sort!(ambiguous[pair])
        ids = first.(buses); lo, hi = extrema(last, buses)
        volts(v) = "$(round(v; digits=1)) V"
        push!(findings, Finding(INFO, "I.PROV.VOLTAGE_SNAP_AMBIGUOUS", :provenance, :bus, nothing,
            "$(length(ids)) bus(es) ($(join(first(ids, 5), ", "))$(length(ids) > 5 ? ", …" : "")) " *
            "with a nominal voltage of $(volts(lo))$(hi > lo ? " to $(volts(hi))" : "") phase-to-neutral " *
            "may belong to the standard level $(volts(pair[1])) or $(volts(pair[2])), so the voltage " *
            "was not snapped and the bounds use it as it is. Set v_declared on these buses.",
            Dict{String,Any}("buses" => ids, "v_nom" => last.(buses), "levels" => pair)))
    end
end

# Return the declared supply voltage (phase-to-ground, V) for a bus.
function _v_declared(bus::Dict{String,Any}, v_nom::Float64,
                     r::AugmentationRecipe)::Float64
    vd = get(bus, "v_declared", nothing)
    vd isa Number && return Float64(vd)
    level = _level_name(v_nom)
    tol = r.v_declared_lv_tol
    level == "LV" && tol !== nothing && r.v_declared_lv !== nothing &&
        abs(v_nom - r.v_declared_lv) > tol * r.v_declared_lv && return v_nom
    fallback = level == "LV" ? r.v_declared_lv :
               level == "MV" ? r.v_declared_mv :
                               r.v_declared_hv
    fallback isa Number ? Float64(fallback) : v_nom
end

# Recipe level of a nominal voltage: the band of `_voltage_band`, with EHV
# folded into HV (recipes carry LV/MV/HV settings only).
function _level_name(v_nom::Float64)::String
    band = _voltage_band(v_nom)
    band == "EHV" ? "HV" : band
end

# Manifest rule and confidence of the vpn and vpp bounds. Each names the source of
# the value `_vpn_pu` or `_vpp_pu` returns, so an HV vpn bound, which takes the MV
# band, takes the MV rule.
function _limit_rule(field::AbstractString, v_nom::Float64, r::AugmentationRecipe)::Tuple{String,Symbol}
    level = _level_name(v_nom)
    rule = level == "LV" ? r.lv_limit_rule :
           level == "HV" && startswith(field, "vpp") ? r.hv_limit_rule : r.mv_limit_rule
    rule, rule == _PLANNING_PRACTICE_RULE ? :heuristic : :standard
end

function _vpn_pu(v_nom::Float64, r::AugmentationRecipe)::Tuple{Float64,Float64}
    _level_name(v_nom) == "LV" ? r.vpn_lv_pu : r.vpn_mv_pu
end

function _vpp_pu(v_nom::Float64, r::AugmentationRecipe)::Tuple{Float64,Float64}
    level = _level_name(v_nom)
    level == "LV" ? r.vpp_lv_pu :
    level == "MV" ? r.vpp_mv_pu :
                    r.vpp_hv_pu
end

function _apply_voltage_bounds!(net′::Dict{String,Any},
                                 entries::Vector{TransformEntry},
                                 r::AugmentationRecipe,
                                 bus_voltage_map::Dict{String,Float64})
    earth = _earth_labels(net′)
    buses = get(net′, "bus", Dict())

    source_buses = Set{String}()
    for (_, vs) in get(net′, "voltage_source", Dict())
        b = get(vs, "bus", nothing)
        b isa String && push!(source_buses, b)
    end

    split_phase_buses = Set{String}()
    for zone in _classify_zones(net′)
        zone.topology == :split_phase && union!(split_phase_buses, zone.buses)
    end

    for (bid, bus) in buses
        bus isa Dict || continue
        v_nom = get(bus_voltage_map, bid, nothing)
        v_nom === nothing && continue   # islanded bus — skip

        lvl = _level_name(v_nom)
        v_dec = _v_declared(bus, v_nom, r)
        is_source = bid in source_buses

        nt       = _neutral_terminal(bus)
        terms    = get(bus, "terminal_names", String[])
        n_phase  = count(t -> string(t) != nt && !(string(t) in earth), terms)
        has_neutral = nt !== nothing && any(t -> string(t) == nt, terms)
        is_four_wire = has_neutral && n_phase >= 1

        # ── v_min / v_max (solver regularization) ────────────────────────────
        # Per-phase arrays, one entry per phase conductor (phase-to-ground).
        if r.apply_v_bounds && r.v_min_pu !== nothing && r.v_max_pu !== nothing && n_phase >= 1
            for (field, pu) in (("v_min", r.v_min_pu), ("v_max", r.v_max_pu))
                if !haskey(bus, field)
                    val = fill(v_dec * pu, n_phase)
                    bus[field] = val
                    push!(entries, TransformEntry(
                        :bus, bid, field, nothing, val,
                        "solver_regularisation", :heuristic,
                        "$lvl bus; v_declared=$(round(v_dec, digits=1)) V × $pu × $n_phase phases"))
                end
            end
        end

        is_source && continue   # skip power-quality bounds on source buses

        # ── vpn_min / vpn_max (four-wire only) ───────────────────────────────
        # Per-phase arrays, one entry per phase conductor (length = n_phase).
        if r.apply_vpn_bounds && is_four_wire
            # v_dec is the declared per-conductor (phase-to-ground ≈ phase-to-
            # neutral) voltage — exactly the basis the phase-to-neutral bounds
            # need, so vpn_nom = v_dec directly. (EN 50160 LV: 230 V L-N.)
            v_pn_dec = v_dec
            lo_pu, hi_pu = _vpn_pu(v_nom, r)

            for (field, pu) in (("vpn_min", lo_pu), ("vpn_max", hi_pu))
                if !haskey(bus, field)
                    val = fill(v_pn_dec * pu, n_phase)
                    bus[field] = val
                    push!(entries, TransformEntry(
                        :bus, bid, field, nothing, val,
                        _limit_rule(field, v_nom, r)...,
                        "vpn_declared=$(round(v_pn_dec, digits=1)) V × $pu ($(n_phase) phase(s))"))
                end
            end

        end

        # A true instantaneous ratio constraint, not a fixed nominal-voltage cap.
        # Legacy recipe field names are retained for keyword compatibility.
        if r.apply_vneg_bounds && n_phase == 3 && !haskey(bus, "vuf_max")
            bus["vuf_max"] = r.vneg_max_pu
            push!(entries, TransformEntry(:bus, bid, "vuf_max", nothing, r.vneg_max_pu,
                "instantaneous_voltage_unbalance_ratio", :heuristic,
                "Study constraint |V2|/|V1| ≤ $(r.vneg_max_pu); not a time-aggregated compliance claim"))
        end

        # ── vpp_min / vpp_max ─────────────────────────────────────────────────
        # Per phase-pair arrays, length = n_phase*(n_phase-1)/2.
        # v_dec is the per-conductor (phase-to-ground) declared voltage, so the
        # pair nominal depends on the declared angle arrangement. Balanced three-
        # phase uses √3; center-tapped split phase uses 2.
        # Requires ≥ 2 phase terminals (spec: only meaningful if |Nᵢ| ≥ 3,
        # but we also support the single phase-pair case, length 1).
        if r.apply_vpp_bounds && n_phase >= 2
            n_pairs = n_phase * (n_phase - 1) ÷ 2
            factors = _pair_voltage_factors(bus, n_phase, bid in split_phase_buses)
            pair_nominals = if factors !== nothing
                v_dec .* factors
            else
                # Two unspecified terminals could be 120° or 180° apart.
                push!(entries, TransformEntry(:bus, bid, "vpp_min/vpp_max", nothing, nothing,
                    "pair_voltage_reference_unknown", :heuristic,
                    "skipped: nominal phase arrangement is not declared; supply va_nom"))
                continue
            end
            lo_pu, hi_pu = _vpp_pu(v_nom, r)

            for (field, pu) in (("vpp_min", lo_pu), ("vpp_max", hi_pu))
                if !haskey(bus, field)
                    val = pair_nominals .* pu
                    bus[field] = val
                    push!(entries, TransformEntry(
                        :bus, bid, field, nothing, val,
                        _limit_rule(field, v_nom, r)...,
                        "pair nominal voltages=$(pair_nominals) V × $pu ($(n_pairs) pair(s))"))
                end
            end
        end
    end
end

"""
    _apply_angle_diff_bounds!(net′, entries, r)

Inject the intra-bus angle-difference centering reference (`va_nom`) and the
symmetric bound window (`va_diff_min`/`va_diff_max`) for multiphase, non-source
buses, following the PSCC-2026 centered formulation. Only buses with an
unambiguous nominal phasor arrangement are touched:

- **split-phase** (in a `center_tap`-fed zone, exactly 2 phase terminals) →
  `va_nom = [0, π]` (the two legs are anti-phase);
- **three-phase** (exactly 3 phase terminals) → `va_nom = [0, −2π/3, 2π/3]`
  (positive sequence, declaration order a,b,c).

All other buses (single-phase, or ambiguous phase counts) are skipped — the
nominal offset is never guessed. Existing `va_nom`/`va_diff_*` are never
overwritten. `va_nom` is indexed in the full phase order (`terminal_names` minus
neutral), matching the OPF and `vpn`/`vpp`.
"""
function _apply_angle_diff_bounds!(net′::Dict{String,Any},
                                    entries::Vector{TransformEntry},
                                    r::AugmentationRecipe)
    buses = get(net′, "bus", Dict())
    earth = _earth_labels(net′)

    source_buses = Set{String}()
    for (_, vs) in get(net′, "voltage_source", Dict())
        b = get(vs, "bus", nothing)
        b isa String && push!(source_buses, b)
    end

    split_phase_buses = Set{String}()
    for z in _classify_zones(net′)
        z.topology == :split_phase && union!(split_phase_buses, z.buses)
    end

    w = r.va_diff_window_rad
    for (bid, bus) in buses
        bus isa Dict || continue
        bid in source_buses && continue                 # source phasors are pinned

        nt      = _neutral_terminal(bus)
        terms   = get(bus, "terminal_names", String[])
        n_phase = count(t -> string(t) != nt && !(string(t) in earth), terms)

        va_nom =
            (bid in split_phase_buses && n_phase == 2) ? [0.0, π]             :
            (n_phase == 3)                             ? [0.0, -2π/3, 2π/3]   :
                                                          nothing
        va_nom === nothing && continue                  # never guess the offset

        kind = (bid in split_phase_buses && n_phase == 2) ? "split-phase (180°)" :
                                                            "three-phase (±120°)"
        if !haskey(bus, "va_nom")
            bus["va_nom"] = va_nom
            push!(entries, TransformEntry(
                :bus, bid, "va_nom", nothing, va_nom,
                "PSCC2026_anglediff", :heuristic,
                "$kind nominal phase angles (rad)"))
        end
        for (field, val) in (("va_diff_min", -w), ("va_diff_max", w))
            if !haskey(bus, field)
                bus[field] = val
                push!(entries, TransformEntry(
                    :bus, bid, field, nothing, val,
                    "PSCC2026_anglediff", :heuristic,
                    "±$(round(rad2deg(w), digits=1))° window around $kind nominal"))
            end
        end
    end
end

# Nominal phase-pair voltage factors for a bus: the pair voltage is the factor
# times the per-conductor (phase-to-neutral) nominal voltage. Pairs are ordered
# (1,2), (1,3), …, (n-1,n) over the bus's phase terminals (terminal_names minus
# neutral and earth), as `vpp_*` and `va_nom` are. The arrangement comes from a
# declared `va_nom`; otherwise a recognized split-phase bus (two legs, 180°) or
# a three-phase bus (balanced, 120°). `nothing` when it is not known: two
# undeclared terminals could be 120° or 180° apart. Shared by the voltage-bound
# pass and `LoadLawEdit(reference = :connection_nominal)`.
function _pair_voltage_factors(bus, n_phase::Int, split_phase::Bool)
    angles = get(bus, "va_nom", nothing)
    if angles isa AbstractVector && length(angles) == n_phase &&
       all(a -> a isa Real && isfinite(a), angles)
        return [abs(cis(angles[i]) - cis(angles[j])) for i in 1:n_phase for j in i+1:n_phase]
    elseif split_phase && n_phase == 2
        return [2.0]
    elseif n_phase == 3
        return fill(sqrt(3.0), 3)
    end
    nothing
end

function _split_phase_buses(net)
    s = Set{String}()
    for zone in _classify_zones(net)
        zone.topology == :split_phase && union!(s, zone.buses)
    end
    s
end
