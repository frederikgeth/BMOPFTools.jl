# Upstream supply: move an ideal voltage source up one voltage level and supply
# its old bus through a step-down delta-wye transformer (a ScenarioEdit). The
# transformer comes from the reference-unit library (data/transformer_types.toml)
# or from nameplate parameters; an optional Thevenin impedance
# (SourceImpedanceEdit) models the grid behind the new source.

"""
    UpstreamSupplyEdit(; source_ids=:all, v_upstream, v_setpoint_pu=1.0,
                         unit=nothing, region=nothing, series=nothing,
                         s_rating=nothing, parameters=nothing,
                         tap=:calibrate, snap_tap=false, preserve_angles=true,
                         lv_neutral_grounding=:solid,
                         s_sc=nothing, x_over_r=10.0, z0_over_z1=1.0,
                         id_prefix="upstream_")

Move selected `voltage_source` elements up one voltage level: the source moves
to a new bus at `v_upstream` and supplies its old bus through a new
three-phase `delta_wye` transformer. A [`ScenarioEdit`](@ref) for
[`apply_scenario`](@ref).

A source on the busbar under study pins that busbar's voltages (an infinite
bus). With the transformer in the case, the busbar voltage depends on the
transformer's leakage drop and tap, its unbalance and neutral voltage depend
on the loading, and the transformer's rating and losses enter the
optimization. See [Scenario edits](@ref scenario-edits) for when that matters
and when a measured busbar voltage is the better boundary.

Transformer
-----------
Give exactly one of:

- `unit`, a reference-unit id from [`transformer_units`](@ref) (a `delta_wye`
  unit). Its leakage, no-load and tap data are written through
  [`transformer_unit_parameters`](@ref).
- `region` (with `series` to choose among several series), to pick the
  smallest `delta_wye` unit of that region whose rating is at least
  `s_rating` [VA], or, when `s_rating` is `nothing`, at least the summed
  nominal apparent power of the loads in the source's AC island.
- `parameters`, a `Dict` of nameplate values: `"s_rating"` [VA],
  `"v_secondary"` [V, line-to-line], `"uk"` (short-circuit impedance, per
  unit), `"pk"` [W] (load loss; without it the leakage is a pure reactance),
  and optionally `"p0"` [W], `"i0"` (no-load current, per unit) and
  `"tap_range"` (`(tap_min, tap_max)`) with `"tap_step"`.

The unit must offer the ratio `v_upstream` to a secondary within 15 % of the
old bus's line-to-line voltage (√3 times the source's
[nominal voltage](@ref source-nominal-voltage), not its setpoint); otherwise the source is skipped (`no_matching_unit`, `voltage_base_mismatch`).
The unit's clock number is recorded but not reproduced: with the terminal
maps this edit writes, the secondary of the BMOPF `delta_wye` model lags by 30°
for a source whose angles are positive sequence in `terminal_map` order, and
leads by 30° for a negative-sequence one (see the delta–wye specification). The
transformer's star point is the old bus's neutral.

Voltage, angle and tap
----------------------
The source moves to the new bus with phase magnitude
`v_setpoint_pu·v_upstream/√3`; its bounds and cost move with it (reported by
`W.SCENARIO.SOURCE_BOUNDS_REFERRED`). With `preserve_angles = true` its angles
are the old angles plus 30° for a positive-sequence source and minus 30° for a
negative-sequence one, so the secondary phase angles match the old source's at
no load.

The delta winding shifts the positive and the negative sequence by opposite
angles and blocks the zero sequence, so it returns the old angles exactly only
when they are balanced. The edit also replaces the magnitudes by their mean, so
it does not return unbalanced magnitudes either. With ``V_0, V_1, V_2`` the
symmetrical components of the source's phase voltage phasors, in `terminal_map`
order, the dominant sequence is the larger of ``|V_1|`` and ``|V_2|``, and the
unbalance is ``|V_0|`` plus the smaller of the two, divided by the larger. The
limit is 0.05, whatever the values of `tap` and `preserve_angles`:

- a source whose angles alone (unit phasors) exceed it is skipped with
  `source_angles_unbalanced`. An example is a source with three equal angles:
  behind a delta it would leave the old bus at 0 V. For equal magnitudes and
  angles 0°, −120° + ``δ`` and 120° the limit is reached at ``δ`` ≈ 4.3°;
- a source that exceeds it only with its magnitudes included is skipped with
  `source_magnitudes_unbalanced`. For balanced angles and magnitudes 1, 1 and
  ``m`` the limit is reached at ``m`` ≈ 0.927 and ``m`` ≈ 1.077. Angles below
  their own limit count here too, so they can be the larger part.

For an accepted source, with the calibrated tap and `preserve_angles = true`,
each no-load phase-to-neutral phasor is within 1.5 times the unbalance of the
old one, to first order: at most 7.5 % of the mean magnitude, and 5 % when only
the angles or only the magnitudes are unbalanced. This is a no-load figure; the
transformer's voltage drop under load comes on top.

- `tap = :calibrate` (default) chooses the tap on the delta winding so that
  the ideal no-load ratio returns the old setpoint. The edited case then
  agrees with the original at no load up to the magnetizing current's drop
  across the leakage impedance (a fraction of a volt for library units). The
  source magnitudes are the balanced mean of the old setpoint, so an
  unbalanced setpoint becomes balanced. `snap_tap = true` rounds the tap to
  the unit's nearest position (ignored, and said so, when the unit states no
  step), and `I.SCENARIO.SUPPLY_TAP_CALIBRATED` records the residual and the
  ideal no-load voltage of each phase.
- `tap = :nominal` uses 1.0; a number fixes the tap. With these and with
  `:free`, `I.SCENARIO.SUPPLY_SOURCE_UNBALANCED` gives the no-load voltage of
  each phase when the source is not balanced.
- `tap = :free` makes the tap an OPF decision within the unit's range
  (`tap_min`, `tap_max`), starting from the calibrated value clamped to it.

A calibrated or fixed tap outside the unit's range skips the source
(`tap_out_of_range`): choose `v_setpoint_pu`, a unit with a matching
secondary, or an explicit tap.

Grounding of the old bus's neutral
----------------------------------
The source held the old bus's neutral at 0 V. After the move only the
transformer star point can:

- `:solid` (default) grounds it solidly (`r_neutral_to = x_neutral_to = 0`),
  unless the neutral is already in the bus's `perfectly_grounded_terminals`;
- a number or complex number [Ω] grounds it through that impedance; a neutral
  that is already ideally grounded is then skipped
  (`neutral_ideally_grounded`);
- `:none` adds nothing; use it when the case grounds the neutral elsewhere.

Upstream grid
-------------
`s_sc` [VA] adds the Thevenin impedance of [`SourceImpedanceEdit`](@ref) at
the new bus (`x_over_r`, `z0_over_z1`, line-to-line base `v_upstream`), so the
source sits one more bus upstream. Without it the new bus is an infinite bus
at `v_upstream`.

New ids are `<id_prefix><source id>` (bus and transformer), and
`srcz_<source id>` for the Thevenin objects; clashes get a numeric suffix.
`W.SCENARIO.SUPPLY_UNIT_UNDERSIZED` reports a transformer rated below the
summed nominal load of the source's AC island.

Selection
---------
`source_ids` is a source id, a vector of ids, or `:all`. An explicit id that
is unknown or ineligible raises an `ArgumentError`; under `:all` an ineligible
source is reported as `I.SCENARIO.EXCLUDED`. Reasons: those of
[`SourceImpedanceEdit`](@ref), and `no_matching_unit`, `ambiguous_unit`,
`voltage_base_mismatch`, `tap_out_of_range`, `no_tap_range`,
`neutral_ideally_grounded`, `multiple_neutrals`, `source_angles_unbalanced`,
`source_magnitudes_unbalanced`.

# Example
```julia
net′, manifest = apply_scenario(net, [UpstreamSupplyEdit(v_upstream = 10_000.0,
    region = "EU", series = "EU-548-T1", s_sc = 250e6)])
```
"""
struct UpstreamSupplyEdit <: ScenarioEdit
    source_ids           :: Union{Vector{String},Symbol}
    v_upstream           :: Float64
    v_setpoint_pu        :: Float64
    unit                 :: Union{String,Nothing}
    region               :: Union{String,Nothing}
    series               :: Union{String,Nothing}
    s_rating             :: Union{Float64,Nothing}
    parameters           :: Union{Dict{String,Any},Nothing}
    tap                  :: Union{Symbol,Float64}
    snap_tap             :: Bool
    preserve_angles      :: Bool
    lv_neutral_grounding :: Union{Symbol,ComplexF64}
    s_sc                 :: Union{Float64,Nothing}
    x_over_r             :: Float64
    z0_over_z1           :: Float64
    id_prefix            :: String
end
function UpstreamSupplyEdit(; source_ids=:all, v_upstream, v_setpoint_pu=1.0,
                            unit=nothing, region=nothing, series=nothing, s_rating=nothing,
                            parameters=nothing, tap=:calibrate, snap_tap::Bool=false,
                            preserve_angles::Bool=true, lv_neutral_grounding=:solid,
                            s_sc=nothing, x_over_r=10.0, z0_over_z1=1.0,
                            id_prefix::AbstractString="upstream_")
    str(x, name) = x === nothing ? nothing : x isa Union{AbstractString,Symbol} ? String(x) :
        throw(ArgumentError("$name must be a string, got $(repr(x))"))
    opt(x, name) = x === nothing ? nothing : _edit_float(x, name)
    params = parameters === nothing ? nothing :
        parameters isa AbstractDict ? Dict{String,Any}(string(k) => v for (k, v) in parameters) :
        throw(ArgumentError("parameters must be a Dict, got $(repr(parameters))"))
    tp = tap isa Symbol ? tap : _edit_float(tap, "tap")
    gnd = lv_neutral_grounding isa Symbol ? lv_neutral_grounding :
          _edit_complex(lv_neutral_grounding, "lv_neutral_grounding")
    UpstreamSupplyEdit(_edit_ids(source_ids, "source_ids"), _edit_float(v_upstream, "v_upstream"),
        _edit_float(v_setpoint_pu, "v_setpoint_pu"), str(unit, "unit"), str(region, "region"),
        str(series, "series"), opt(s_rating, "s_rating"), params, tp, snap_tap, preserve_angles,
        gnd, opt(s_sc, "s_sc"), _edit_float(x_over_r, "x_over_r"),
        _edit_float(z0_over_z1, "z0_over_z1"), String(id_prefix))
end

_reason_hint(::UpstreamSupplyEdit, r::AbstractString) =
    r == "no_matching_unit" ? "no delta_wye unit of the region (or the named unit) offers v_upstream to a secondary near the bus voltage at the required rating; see transformer_units(region=…, subtype=\"delta_wye\")" :
    r == "ambiguous_unit" ? "several series of the region fit; pass series or unit" :
    r == "voltage_base_mismatch" ? "the transformer secondary is more than 15 % from the bus's line-to-line voltage" :
    r == "tap_out_of_range" ? "set v_setpoint_pu, choose a unit whose secondary matches the bus, or give tap explicitly" :
    r == "no_tap_range" ? "tap = :free needs a tap range: a unit with taps, or \"tap_range\" in parameters" :
    r == "neutral_ideally_grounded" ? "the neutral is in perfectly_grounded_terminals; use lv_neutral_grounding = :solid or :none" :
    r == "multiple_neutrals" ? "the bus has more than one neutral-role terminal; the transformer star point needs exactly one" :
    r == "source_angles_unbalanced" ? "a delta winding blocks zero sequence and shifts positive and negative sequence by opposite angles, so it cannot return these angles; correct v_angle to a balanced set in terminal_map order" :
    r == "source_magnitudes_unbalanced" ? "the angles alone are within the limit, but angles and magnitudes together are not, and the edit replaces the phase magnitudes by their mean, so it would not return these voltages; correct v_magnitude or v_angle, or keep the source where it is if the unbalance is measured" :
    _reason_hint(SourceImpedanceEdit(s_sc=1.0), r)

function _reason_evidence(::UpstreamSupplyEdit, r::AbstractString, detail)
    r in ("source_angles_unbalanced", "source_magnitudes_unbalanced") || return ""
    n(x) = round(x; sigdigits=3)
    v0, v1, v2 = n.(detail["sequence_pu"])
    # Equal angles have no dominant sequence: the ratio is a division by rounding error.
    unbalance = detail["unbalance"] < 1000 ? "unbalance $(n(detail["unbalance"]))" : "unbalance above 1000"
    " (|V0| = $v0, |V1| = $v1, |V2| = $v2 per unit; $unbalance, " *
    "limit $(detail["tolerance"]))"
end

_UPSTREAM_TAPS = (:calibrate, :nominal, :free)
_UPSTREAM_PARAM_KEYS = ("s_rating", "v_secondary", "uk", "pk", "p0", "i0", "tap_range", "tap_step")

function _validate_edit(e::UpstreamSupplyEdit)
    _validate_source_ids(e.source_ids, "UpstreamSupplyEdit")
    pos(x) = isfinite(x) && x > 0
    pos(e.v_upstream) || throw(ArgumentError("v_upstream must be finite and positive"))
    pos(e.v_setpoint_pu) || throw(ArgumentError("v_setpoint_pu must be finite and positive"))
    count(!isnothing, (e.unit, e.region, e.parameters)) == 1 || throw(ArgumentError(
        "UpstreamSupplyEdit needs exactly one of unit, region or parameters"))
    e.series === nothing || e.region !== nothing ||
        throw(ArgumentError("series selects among the units of a region; pass region too"))
    e.s_rating === nothing || e.region !== nothing ||
        throw(ArgumentError("s_rating is the minimum rating of a region pick; pass region too"))
    e.s_rating === nothing || pos(e.s_rating) || throw(ArgumentError("s_rating must be finite and positive"))
    if e.parameters !== nothing
        p = e.parameters
        bad = setdiff(keys(p), _UPSTREAM_PARAM_KEYS)
        isempty(bad) || throw(ArgumentError("unknown parameters keys $(sort!(collect(bad))); " *
                                            "allowed: $(join(_UPSTREAM_PARAM_KEYS, ", "))"))
        for k in ("s_rating", "v_secondary", "uk")
            haskey(p, k) || throw(ArgumentError("parameters needs \"$k\""))
        end
        num(k) = p[k] isa Real && !(p[k] isa Bool) && isfinite(p[k])
        for k in ("s_rating", "v_secondary", "uk", "pk", "p0", "i0", "tap_step")
            haskey(p, k) || continue
            num(k) && (p[k] > 0 || (k in ("pk", "p0", "i0") && p[k] == 0)) ||
                throw(ArgumentError("parameters \"$k\" must be a finite positive number"))
        end
        haskey(p, "pk") && p["pk"] / p["s_rating"] >= p["uk"] &&
            throw(ArgumentError("parameters: the load loss pk/s_rating must be below uk"))
        if haskey(p, "tap_range")
            tr = p["tap_range"]
            tr isa Union{AbstractVector,Tuple} && length(tr) == 2 && all(x -> x isa Real && isfinite(x) && x > 0, tr) &&
                tr[1] < tr[2] || throw(ArgumentError("parameters \"tap_range\" must be (tap_min, tap_max) with 0 < tap_min < tap_max"))
        end
        haskey(p, "tap_step") && !haskey(p, "tap_range") &&
            throw(ArgumentError("parameters \"tap_step\" needs \"tap_range\""))
    end
    if e.tap isa Symbol
        e.tap in _UPSTREAM_TAPS || throw(ArgumentError(
            "tap must be a number or one of $(join(repr.(_UPSTREAM_TAPS), ", ")), got $(repr(e.tap))"))
    else
        pos(e.tap) || throw(ArgumentError("tap must be finite and positive"))
    end
    e.snap_tap && e.tap !== :calibrate && throw(ArgumentError("snap_tap applies only to tap = :calibrate"))
    if e.lv_neutral_grounding isa Symbol
        e.lv_neutral_grounding in (:solid, :none) || throw(ArgumentError(
            "lv_neutral_grounding must be :solid, :none or an impedance in Ω"))
    else
        z = e.lv_neutral_grounding
        isfinite(z) && real(z) >= 0 && abs(z) > 0 || throw(ArgumentError(
            "lv_neutral_grounding impedance must be finite and nonzero with a nonnegative resistance (use :solid for zero)"))
    end
    e.s_sc === nothing || _validate_edit(_upstream_srcz(e))
    isempty(strip(e.id_prefix)) && throw(ArgumentError("id_prefix must not be empty"))
    nothing
end

_upstream_srcz(e::UpstreamSupplyEdit) = SourceImpedanceEdit(s_sc=e.s_sc, x_over_r=e.x_over_r,
    z0_over_z1=e.z0_over_z1, v_base=e.v_upstream)

# A unit-shaped record (the fields transformer_unit_parameters reads) built from
# nameplate parameters.
function _upstream_param_unit(e)
    p = e.parameters
    S = Float64(p["s_rating"]); uk = Float64(p["uk"])
    r = haskey(p, "pk") ? Float64(p["pk"]) / S : 0.0
    taps = haskey(p, "tap_range") ? (kind = "parameters", tap_min = Float64(p["tap_range"][1]),
        tap_max = Float64(p["tap_range"][2]),
        step = haskey(p, "tap_step") ? Float64(p["tap_step"]) : nothing, positions = nothing) : nothing
    (id = "parameters", subtype = "delta_wye", vector_group = "Dyn", s_rating_VA = S,
     ratios_V = [(e.v_upstream, Float64(p["v_secondary"]))], uk_pu = uk, r_pu = r,
     x_pu = sqrt(uk^2 - r^2), p0_W = haskey(p, "p0") ? Float64(p["p0"]) : nothing,
     i0_pu = haskey(p, "i0") ? Float64(p["i0"]) : nothing, taps = taps, uk_half_pu = nothing)
end

# Secondary voltage of unit `u` for primary `v_up`, or `nothing`.
function _upstream_secondary(u, v_up)
    for (vp, vs) in u.ratios_V
        abs(vp - v_up) <= 1e-6 * v_up && return vs
    end
    nothing
end

# Largest unbalance (`_upstream_unbalance`) the edit accepts, for the angles alone
# and for the full phasors. The value is a judgment: it admits a measured busbar
# with 2 % negative sequence (the usual EN 50160 limit) and as much zero sequence.
#
# It limits the no-load error of each phase phasor relative to the mean magnitude.
# To first order, let p and q be the zero and minor sequence of the source over its
# dominant one. Writing the mean magnitude leaves minor sequence (q − p')/2, where
# p' is p up to conjugation; the delta turns that by 60° and drops the zero
# sequence. The error is then at most |p| + |q − (q − p')∠±60°/2| ≤ 1.5|p| + 0.87|q|,
# that is 1.5 × 0.05 = 7.5 %. With balanced angles or equal magnitudes it is
# |p| + |q|, 5 %.
const _UPSTREAM_UNBALANCE_MAX = 0.05

# Below this unbalance the Findings call the source balanced. The messages give
# volts to six significant digits, so a smaller one would read "230.94 to 230.94 V".
const _UPSTREAM_BALANCED_TOL = 1e-5

# [|V0|, |V1|, |V2|] of three phase phasors, in the order of the terminal maps.
function _upstream_sequence(u)
    a = cis(2π / 3)
    [abs(sum(u)) / 3, abs(u[1] + a * u[2] + a^2 * u[3]) / 3, abs(u[1] + a^2 * u[2] + a * u[3]) / 3]
end

# (|V0| + |minor|) / |dominant| of the magnitudes `_upstream_sequence` returns.
_upstream_unbalance((v0, v1, v2)) = (v0 + min(v1, v2)) / max(v1, v2)

# What the delta winding does to a source with phase angles `θ`, in the order of
# the transformer's terminal maps:
# - `shift`, the angle to add to `θ` so that the secondary returns its dominant
#   sequence at no load. The delta_wye model has U_from,k − U_from,k−1 across the
#   coil of wye phase k: the secondary lags by 30° in positive sequence and leads
#   by 30° in negative sequence;
# - `unbalance`, `_upstream_unbalance` of the unit phasors. The delta drops V0, and
#   after `shift` the minor sequence is 60° out of place, an error of its own
#   magnitude;
# - `sequence_pu`, [|V0|, |V1|, |V2|] of the unit phasors;
# - `magnitude`, the no-load magnitude of each phase relative to a balanced
#   source of the same phase magnitude. The edit writes equal source magnitudes,
#   so this holds whatever the old magnitudes were.
function _upstream_angle_sequence(θ)
    u = cis.(θ)
    sequence_pu = _upstream_sequence(u)
    (shift = sequence_pu[3] > sequence_pu[2] ? -π / 6 : π / 6,
     unbalance = _upstream_unbalance(sequence_pu), sequence_pu = sequence_pu,
     magnitude = [abs(u[k] - u[mod1(k - 1, 3)]) / sqrt(3) for k in 1:3])
end

# Summed nominal apparent power of the loads in the AC island of bus `bid`.
function _upstream_island_load(net, bid)
    ds = _svedit_ac_islands(net)
    root = _ds_find!(ds, bid)
    total = 0.0
    for (_, ld) in get(net, "load", Dict())
        ld isa AbstractDict || continue
        b = get(ld, "bus", nothing)
        b isa AbstractString && haskey(get(net, "bus", Dict()), b) && _ds_find!(ds, b) == root || continue
        p = get(ld, "p_nom", Float64[]); q = get(ld, "q_nom", Float64[])
        (p isa AbstractVector && all(x -> x isa Real, p)) || continue
        qs = q isa AbstractVector && all(x -> x isa Real, q) ? sum(q; init=0.0) : 0.0
        total += abs(complex(sum(p; init=0.0), qs))
    end
    total
end

# Resolve the unit for one source: (unit, secondary voltage, reason).
function _upstream_resolve_unit(e, v_lv, island_load)
    within(vs) = abs(vs - v_lv) <= 0.15 * v_lv
    if e.parameters !== nothing
        u = _upstream_param_unit(e)
        vs = u.ratios_V[1][2]
        return within(vs) ? (u, vs, nothing) : (u, vs, "voltage_base_mismatch")
    elseif e.unit !== nothing
        u = transformer_unit(e.unit)
        u.subtype == "delta_wye" || throw(ArgumentError(
            "UpstreamSupplyEdit needs a delta_wye unit; $(e.unit) is a $(u.subtype) unit"))
        vs = _upstream_secondary(u, e.v_upstream)
        vs === nothing && return (u, nothing, "no_matching_unit")
        return within(vs) ? (u, vs, nothing) : (u, vs, "voltage_base_mismatch")
    end
    _check_unit_region(e.region)
    floor = something(e.s_rating, island_load)
    cands = Tuple{Any,Float64}[]
    for id in transformer_units(region=e.region, series=e.series, subtype="delta_wye")
        u = transformer_unit(id)
        vs = _upstream_secondary(u, e.v_upstream)
        vs === nothing || !within(vs) || u.s_rating_VA < floor || push!(cands, (u, vs))
    end
    isempty(cands) && return (nothing, nothing, "no_matching_unit")
    smin = minimum(c[1].s_rating_VA for c in cands)
    best = [c for c in cands if c[1].s_rating_VA == smin]
    length(unique(c[1].series for c in best)) == 1 || return (nothing, nothing, "ambiguous_unit")
    (first(best)[1], first(best)[2], nothing)
end

function _plan_edit(net, e::UpstreamSupplyEdit, plan::_ScenarioPlan)
    _validate_edit(e)
    candidates, explicit = _srcmove_candidates(net, e.source_ids)
    sources = get(net, "voltage_source", Dict())
    roles = _index_roles(net)
    taken = Dict(f => Set{String}(keys(get(net, f, Dict()))) for f in ("bus", "line", "linecode"))
    taken["transformer"] = Set{String}(String(id) for (_, sub) in get(net, "transformer", Dict())
                                       if sub isa AbstractDict for id in keys(sub))
    writes = _FieldWrite[]
    selected = String[]
    choices = Dict{String,Any}[]
    reject(sid, reason) = _scenario_reject!(plan, e, explicit, "voltage_source", sid, reason)
    editname = "UpstreamSupplyEdit"
    rule = "scenario_upstream_supply"
    for sid in candidates
        vs = sources[sid]
        phases, neutrals, reason = _srcmove_eligibility(net, sid, vs, roles)
        reason === nothing || (reject(sid, reason); continue)
        length(neutrals) <= 1 || (reject(sid, "multiple_neutrals"); continue)
        bid = vs["bus"]
        bus = net["bus"][bid]
        seq = _upstream_angle_sequence(Float64.(vs["v_angle"])[phases])
        v_source = Float64.(vs["v_magnitude"])[phases]
        v_old = sum(v_source) / 3       # phase magnitude
        # The angles are judged first, on unit phasors, so that magnitudes never
        # make up for angles; then both together, per unit of the mean magnitude.
        # All magnitudes 0 leave no mean; the nominal of such a source is 0 too, so
        # `_upstream_resolve_unit` below finds no secondary that fits.
        full_pu = _upstream_sequence(v_source ./ v_old .* cis.(Float64.(vs["v_angle"])[phases]))
        unbalance = _upstream_unbalance(full_pu)
        bad = !(seq.unbalance <= _UPSTREAM_UNBALANCE_MAX) ? ("source_angles_unbalanced", seq.sequence_pu, seq.unbalance) :
              v_old > 0 && !(unbalance <= _UPSTREAM_UNBALANCE_MAX) ? ("source_magnitudes_unbalanced", full_pu, unbalance) : nothing
        if bad !== nothing
            _scenario_reject!(plan, e, explicit, "voltage_source", sid, bad[1],
                Dict{String,Any}("sequence_pu" => bad[2], "unbalance" => bad[3],
                                 "tolerance" => _UPSTREAM_UNBALANCE_MAX))
            continue
        end
        v_lv = _srcmove_v_ll(net, sid)      # the nominal chooses the unit, the setpoint its tap
        island_load = _upstream_island_load(net, bid)
        u, v_sec, reason = _upstream_resolve_unit(e, v_lv, island_load)
        reason === nothing || (reject(sid, reason); continue)
        # Tap on the delta winding: no-load wye phase voltage is
        # V_mv_ph · v_sec / (v_upstream · tap).
        v_mv_ph = e.v_setpoint_pu * e.v_upstream / sqrt(3)
        tap_cal = v_mv_ph * v_sec / (e.v_upstream * v_old)
        trange = u.taps === nothing ? nothing : (u.taps.tap_min, u.taps.tap_max)
        tap = e.tap === :nominal ? 1.0 : e.tap isa Float64 ? e.tap : tap_cal
        snapped = false
        if e.snap_tap && u.taps !== nothing && u.taps.step !== nothing
            # Nearest position of the unit, clamped to its range.
            n_pos = floor(Int, (u.taps.tap_max - u.taps.tap_min) / u.taps.step + 1e-9)
            k = clamp(round(Int, (tap - u.taps.tap_min) / u.taps.step), 0, n_pos)
            tap = u.taps.tap_min + k * u.taps.step
            snapped = true
        end
        e.tap === :free && trange === nothing && (reject(sid, "no_tap_range"); continue)
        # A free tap only starts at the calibrated value; the OPF may move it.
        e.tap === :free && (tap = clamp(tap, trange...))
        if trange !== nothing && e.tap !== :nominal &&
           !(trange[1] - 1e-12 <= tap <= trange[2] + 1e-12)
            reject(sid, "tap_out_of_range"); continue
        end
        grounded = String.(get(bus, "perfectly_grounded_terminals", String[]))
        n = isempty(neutrals) ? nothing : only(neutrals)
        if n !== nothing && n in grounded && e.lv_neutral_grounding isa ComplexF64
            reject(sid, "neutral_ideally_grounded"); continue
        end
        push!(selected, sid)
        ph = String.(vs["terminal_map"])[phases]
        base = "$(e.id_prefix)$sid"
        mv = _scenario_fresh_id!(taken["bus"], base)
        tid = _scenario_fresh_id!(taken["transformer"], base)
        note = "$(plan.name): voltage_source '$sid' moved to $(e.v_upstream) V bus '$mv', " *
               "supplying '$bid' through delta_wye '$tid' ($(u.id), $(u.s_rating_VA) VA, tap $(round(tap; sigdigits=6)))"
        _scenario_add_object!(writes, plan, ["bus", mv], Dict{String,Any}("terminal_names" => copy(ph)),
            rule, note, editname, Dict{String,Any}("source" => sid))
        t = Dict{String,Any}("bus_from" => mv, "bus_to" => bid, "terminal_map_from" => copy(ph),
            "terminal_map_to" => n === nothing ? copy(ph) : vcat(ph, n),
            "v_nom_from" => e.v_upstream, "v_nom_to" => v_sec, "s_rating" => u.s_rating_VA)
        fields = transformer_unit_parameters(u, t, "delta_wye"; net=net).fields
        for (k, v) in fields
            k in ("tap_min", "tap_max") && continue
            t[k] = v
        end
        t["tap"] = tap
        if e.tap === :free
            t["tap_min"], t["tap_max"] = trange
        end
        if n !== nothing && !(n in grounded) && e.lv_neutral_grounding !== :none
            zg = e.lv_neutral_grounding === :solid ? 0.0im : e.lv_neutral_grounding
            t["r_neutral_to"] = real(zg); t["x_neutral_to"] = imag(zg)
        end
        _scenario_add_object!(writes, plan, ["transformer", "delta_wye", tid], t, rule, note,
            editname, Dict{String,Any}("source" => sid, "subtype" => "delta_wye"))
        src_bus = mv
        thev = nothing
        if e.s_sc !== nothing
            nb, lid, lcid, _ = _srcz_branch!(writes, plan, taken, _upstream_srcz(e), sid, ph,
                                             e.v_upstream, mv, editname)
            src_bus = nb
            thev = Dict{String,Any}("bus" => nb, "line" => lid, "linecode" => lcid)
        end
        shift = e.preserve_angles ? seq.shift : 0.0
        old = _srcmove_plan!(writes, plan, net, sid, vs, phases, neutrals, src_bus, shift, rule,
                             note, editname; ground_neutrals=false, added="transformer",
                             magnitudes=fill(v_mv_ph, 3))
        choice = Dict{String,Any}("source" => sid, "unit" => u.id, "s_rating" => u.s_rating_VA,
            "v_secondary" => v_sec, "vector_group" => u.vector_group, "tap" => tap,
            "tap_policy" => string(e.tap), "tap_calibrated" => tap_cal, "bus" => mv,
            "transformer" => tid, "thevenin" => thev)
        push!(choices, choice)
        push!(plan.baselines, ("voltage_source/$sid/upstream_supply", Dict{String,Any}(
            "baseline" => old, "edit" => editname, "scenario" => plan.name,
            "bus" => mv, "transformer" => "delta_wye/$tid", "thevenin" => thev)))
        # Ideal no-load phase-to-neutral voltage of each phase, in phase order.
        v_no_load = (v_old * tap_cal / tap) .* seq.magnitude
        balanced = unbalance <= _UPSTREAM_BALANCED_TOL   # otherwise the phases differ
        volts(v) = round(v; sigdigits=6)
        phase_range = "The source is not balanced: its phases were at $(volts(minimum(v_source))) to " *
                      "$(volts(maximum(v_source))) V, and at no load those of '$bid' are at " *
                      "$(volts(minimum(v_no_load))) to $(volts(maximum(v_no_load))) V"
        evidence = Dict{String,Any}("edit" => editname, "edit_index" => plan.edit_index,
            "tap" => tap, "tap_calibrated" => tap_cal, "v_target" => v_old, "v_source" => v_source,
            "v_no_load" => v_no_load, "unbalance" => unbalance, "angle_unbalance" => seq.unbalance)
        if e.tap === :calibrate
            push!(plan.findings, Finding(INFO, "I.SCENARIO.SUPPLY_TAP_CALIBRATED", :scenario,
                :transformer, tid,
                "UpstreamSupplyEdit set the tap of '$tid' to $(round(tap; sigdigits=6))" *
                (snapped ? " (calibrated $(round(tap_cal; sigdigits=6)), snapped to the unit's step)" : "") *
                (balanced ? " so that '$bid' is at $(volts(v_old)) V phase-to-neutral at no load" :
                 " for a target of $(volts(v_old)) V phase-to-neutral at '$bid', the mean of the " *
                 "source's phase magnitudes. $phase_range") *
                (!balanced ? (e.snap_tap && !snapped ? "; the tap is not snapped, because the unit states no tap step." : ".") :
                 snapped ? " within $(round(100 * abs(tap_cal / tap - 1); sigdigits=3)) %." :
                 e.snap_tap ? "; not snapped, because the unit states no tap step." : "."),
                merge(evidence, Dict{String,Any}("snapped" => snapped, "residual" => tap_cal / tap - 1))))
        elseif !balanced
            push!(plan.findings, Finding(INFO, "I.SCENARIO.SUPPLY_SOURCE_UNBALANCED", :scenario,
                :transformer, tid,
                "$phase_range with the tap of '$tid' at $(round(tap; sigdigits=6))" *
                (e.tap === :free ? ", the start value of the free tap." : "."), evidence))
        end
        if island_load > u.s_rating_VA
            push!(plan.findings, Finding(WARNING, "W.SCENARIO.SUPPLY_UNIT_UNDERSIZED", :scenario,
                :transformer, tid,
                "UpstreamSupplyEdit sized '$tid' at $(u.s_rating_VA) VA, below the " *
                "$(round(island_load; sigdigits=4)) VA summed nominal load of the loads it supplies; " *
                "its rating may bind or make the case infeasible. Choose a larger unit or s_rating.",
                Dict{String,Any}("edit" => editname, "edit_index" => plan.edit_index,
                    "s_rating" => u.s_rating_VA, "load_VA" => island_load)))
        end
    end
    push!(plan.selections, Dict{String,Any}("edit" => editname, "selected" => selected,
                                            "explicit" => explicit, "choices" => choices))
    writes
end
