# Resolved control rules of an inverter-based resource (IBR).
#
# One reading of an IBR record, shared by the OPF/PF builder (the JuMP
# extension) and by the profiler: how many coils the device has and between
# which terminals, which control law is active once precedence is applied,
# what each law's normalization base is, and how the DC side couples the coils.
# The builder stamps constraints from these rules; the profiler reasons about
# the same rules without a model. Neither re-derives the other.
#
# Everything here is plain data in SI units. The builder scales to per-unit and
# may replace a coefficient by a live parameter; that is its own business.

"""
    _three_leg_coil_pairs(n) -> Vector{Tuple{Int,Int}}

Terminal-map positions `(positive, reference)` of the coils of a `THREE_LEG`
IBR with `n` terminals: each terminal against the next, cyclically, except that
a two-terminal map is **one** line-to-line coil `(1, 2)`. Walking two terminals
cyclically would give two antiparallel coils on the same pair, whose difference
is a circulating current that no terminal sees. Generators and loads read a
two-terminal `DELTA` map the same way.
"""
_three_leg_coil_pairs(n::Integer) =
    n == 2 ? [(1, 2)] : [(k, mod1(k + 1, n)) for k in 1:n]

"""
    _ibr_coil_count(inv, nlabels) -> Int

Number of independently controlled coils of an IBR, which is also the number of
current variable pairs and of P/Q bound entries: one for `SINGLE_PHASE`, one
per cyclic phase pair for `THREE_LEG` (one for a two-terminal map), one per
phase conductor for `FOUR_LEG`.
"""
function _ibr_coil_count(inv, nlabels)
    tm   = Vector{String}(get(inv, "terminal_map", String[]))
    topo = get(inv, "topology", "FOUR_LEG")
    topo == "THREE_LEG" && return length(_three_leg_coil_pairs(length(tm)))
    topo == "SINGLE_PHASE" && return 1
    return length(_phase_positions(tm, nlabels))   # FOUR_LEG
end

"""
    _ibr_coil_terminals(inv, nlabels) -> Vector{Tuple{String,Union{String,Nothing}}}

The `(positive, reference)` terminal labels of each coil, in coil order, as the
builder forms the coil voltage: `SINGLE_PHASE` is `tm[1]` against `tm[2]`;
`THREE_LEG` is each terminal against the next, cyclically (one coil for a
two-terminal map, `_three_leg_coil_pairs`); `FOUR_LEG` is each
phase terminal against the neutral terminal, or against earth (`nothing`) when
the map has no neutral.
"""
function _ibr_coil_terminals(inv, nlabels)
    tm   = Vector{String}(get(inv, "terminal_map", String[]))
    topo = get(inv, "topology", "FOUR_LEG")
    if topo == "SINGLE_PHASE"
        length(tm) >= 2 || throw(ArgumentError("SINGLE_PHASE needs two terminals"))
        return Tuple{String,Union{String,Nothing}}[(tm[1], tm[2])]
    elseif topo == "THREE_LEG"
        return Tuple{String,Union{String,Nothing}}[(tm[a], tm[b])
                                                   for (a, b) in _three_leg_coil_pairs(length(tm))]
    elseif topo == "FOUR_LEG"
        npos = _neutral_pos(tm, nlabels)
        ref = npos === nothing ? nothing : tm[npos]
        return Tuple{String,Union{String,Nothing}}[(tm[k], ref) for k in _phase_positions(tm, nlabels)]
    end
    throw(ArgumentError("unsupported topology '$topo'"))
end

"""
    _volt_var_spec(vv) -> (spec, reason)

Static reading of a `volt_var` object. `spec` is
`(breakpoints, q_limits, voltage_reference)` when the builder supports the
object, else `nothing` with `reason` one of `:not_an_object`, `:shape`,
`:q_unit`, `:q_ref`, `:p_min_for_q` (either active-power gate declared): the
builder then refuses the case ([`_ibr_control_refusal`](@ref)).
"""
function _volt_var_spec(vv)
    vv isa Dict || return (nothing, :not_an_object)
    bps = Float64.(get(vv, "breakpoints", Float64[]))
    ql  = Float64.(get(vv, "q_limits", Float64[]))
    length(bps) == 4 && length(ql) == 2 || return (nothing, :shape)
    get(vv, "q_unit", "VA_FRACTION") == "VA_FRACTION" || return (nothing, :q_unit)
    get(vv, "q_ref",  "VAR_MAX")     == "VAR_MAX"     || return (nothing, :q_ref)
    # Active-power gates on the reactive output (OpenDSS %PminNoVars and
    # %PminkvarMax) make Q depend on P discontinuously; not modeled.
    (haskey(vv, "p_min_for_q") || haskey(vv, "p_min_for_q_max")) &&
        return (nothing, :p_min_for_q)
    ((breakpoints=bps, q_limits=ql, ref=:VAR_MAX,
      voltage_reference=get(vv, "voltage_reference", "PN_PER_PHASE")), :ok)
end

"""
    _volt_watt_spec(vw) -> (spec, reason)

Static reading of a `volt_watt` object: `(breakpoints, p_limits, ref,
voltage_reference)` with `ref` one of `:S_MAX`, `:P_MAX`, `:P_AVAILABLE`, or
`nothing` with `reason` one of `:not_an_object`, `:shape`, `:p_unit`, `:p_ref`.
"""
function _volt_watt_spec(vw)
    vw isa Dict || return (nothing, :not_an_object)
    bps = Float64.(get(vw, "breakpoints", Float64[]))
    pl  = Float64.(get(vw, "p_limits", Float64[]))
    length(bps) == 2 && length(pl) == 2 || return (nothing, :shape)
    get(vw, "p_unit", "VA_FRACTION") == "VA_FRACTION" || return (nothing, :p_unit)
    ref = get(vw, "p_ref", "S_MAX")
    ref in ("S_MAX", "P_MAX", "P_AVAILABLE") || return (nothing, :p_ref)
    ((breakpoints=bps, p_limits=pl, ref=Symbol(ref),
      voltage_reference=get(vw, "voltage_reference", "PN_PER_PHASE")), :ok)
end

"""
    _ibr_active_laws(inv, profiles) -> (constant_pf, volt_var, volt_watt, dropped)

The control objects the builder acts on for this IBR: `THREE_LEG` carries no
droop, and a constant power factor sets a Volt-var law aside, because both fix
the reactive power. A Volt-watt cap stays beside a constant power factor: one is
an inequality on P, the other an equality between P and Q. `volt_var`/`volt_watt`
are the raw profile objects (still to be read by
[`_volt_var_spec`](@ref) / [`_volt_watt_spec`](@ref)) or `nothing`. `dropped`
says why declared droop objects were set aside: `:three_leg`,
`:constant_pf`, or `nothing`. The builder refuses a case with a set-aside
droop object ([`_ibr_control_refusal`](@ref)).
"""
function _ibr_active_laws(inv, profiles)
    pf = nothing; vv = nothing; vw = nothing
    cp_id = get(inv, "control_profile", nothing)
    if cp_id isa String
        cp = get(profiles, cp_id, nothing)
        if cp isa Dict
            pf = _constant_pf_value(cp)
            vv = get(cp, "volt_var",  nothing)
            vw = get(cp, "volt_watt", nothing)
        end
    end
    dropped = nothing
    if vv !== nothing || vw !== nothing
        if get(inv, "topology", "FOUR_LEG") == "THREE_LEG"
            dropped = :three_leg
            vv = nothing; vw = nothing
        elseif pf !== nothing && vv !== nothing
            dropped = :constant_pf
            vv = nothing
        end
    end
    (constant_pf=pf, volt_var=vv, volt_watt=vw, dropped=dropped)
end

"""
    _can_supply(device, profiles) -> Bool

Whether a generator or IBR can follow a demand. It cannot when both ends of its
active and reactive power ranges are given and equal, or when a constant power
factor fixes the reactive power instead. A Volt-var law and a DC-side
connection both let the power move. `grid_forming` is not read, because the
model does not use it.
"""
function _can_supply(d, profiles)
    haskey(d, "dc_bus") && return true
    laws = _ibr_active_laws(d, profiles)
    laws.volt_var === nothing || return true
    function fixed(q)
        lo = get(d, "$(q)_min", Float64[]); hi = get(d, "$(q)_max", Float64[])
        # Equal as solve_pf's setpoint check reads it.
        return !isempty(lo) && length(lo) == length(hi) &&
            all(isapprox(a, b; rtol=1e-9) for (a, b) in zip(lo, hi))
    end
    return !(fixed("p") && (fixed("q") || laws.constant_pf !== nothing))
end

const _VOLTAGE_REFERENCE_VALUES = ("PN_PER_PHASE", "PG_PER_PHASE", "PP_PER_PHASE",
                                   "PN_AVERAGED", "PG_AVERAGED", "PP_AVERAGED")

_known_voltage_reference(raw) =
    raw isa AbstractString && uppercase(raw) in _VOLTAGE_REFERENCE_VALUES

# Control laws the data model reserves a name for and no solve applies.
const _UNMODELED_CONTROL_LAWS = ("watt_var", "watt_pf", "power_sharing",
                                 "sequence_current_limits", "droop", "gfm_voltage")

_unmodeled_control_laws(cp) =
    [law for law in _UNMODELED_CONTROL_LAWS if get(cp, law, nothing) !== nothing]

"""
    _ibr_droop_device_issue(inv, curves, nlabels) -> Union{Nothing,String}

Why this device cannot carry the droop objects `curves` (`law => object` pairs)
although the engine supports the objects themselves: a `THREE_LEG` unit carries
no droop, and a phase-to-phase reference needs two phases unless the unit is
`SINGLE_PHASE`, whose reference is its own terminal pair. A curve that is a
fraction of `s_max` needs a finite rating on every coil.
"""
function _ibr_droop_device_issue(inv, curves, nlabels)
    topology = get(inv, "topology", "FOUR_LEG")
    topology == "THREE_LEG" &&
        return "a THREE_LEG unit does not support $(join(first.(curves), " or "))"
    if topology == "FOUR_LEG" && _ibr_coil_count(inv, nlabels) < 2
        for (law, obj) in curves
            ref = obj isa AbstractDict ? get(obj, "voltage_reference", nothing) : nothing
            ref isa AbstractString && startswith(uppercase(ref), "PP") &&
                return "$law voltage_reference '$ref' needs at least two phases"
        end
    end
    # The curve is a fraction of the coil's rating, so "no limit" is no base.
    ratings = get(inv, "s_max", nothing)
    if ratings isa AbstractVector && any(x -> x isa Real && !isfinite(x), ratings)
        for (law, obj) in curves
            law == "volt_var" || (obj isa AbstractDict &&
                _volt_watt_base_field(get(obj, "p_ref", "S_MAX")) == "s_max") || continue
            return "$law is a fraction of s_max, which must then be finite on every coil"
        end
    end
    return nothing
end

"""
    _ibr_control_refusal(inv, profiles, nlabels) -> Union{Nothing,NamedTuple}

`(; code, reason)` when this IBR asks for a control the engine cannot apply as
declared, else `nothing`. `code` is the Finding validation reports for the same
data. The OPF and the power flow refuse such a case: leaving the law out or
replacing it would return a solution of a different device. Only profiles an
IBR refers to are read.

A `PN` reference on a unit without a neutral terminal is not refused: its coils
return to the 0 V reference, so its phase-to-neutral voltage is the
phase-to-earth voltage. Invalid `power_factor` values, breakpoints that do not
increase and `priority` have their own checks.
"""
function _ibr_control_refusal(inv, profiles, nlabels)
    refuse(code, reason) = (; code, reason)
    cp_id = get(inv, "control_profile", nothing)
    cp_id === nothing && return nothing
    cp = cp_id isa AbstractString && profiles isa AbstractDict ?
        get(profiles, cp_id, nothing) : nothing
    cp isa AbstractDict || return refuse("E.INT.UNKNOWN_CONTROL_PROFILE",
        "control_profile $(repr(cp_id)) is not defined")
    in_profile(reason) = "control_profile '$cp_id': $reason"
    unmodeled = _unmodeled_control_laws(cp)
    isempty(unmodeled) || return refuse("E.INT.CONTROL_LAW_UNSUPPORTED",
        in_profile("$(join(unmodeled, ", ")) not supported"))
    curves = [law => cp[law] for law in ("volt_var", "volt_watt")
              if get(cp, law, nothing) !== nothing]
    isempty(curves) && return nothing

    get(cp, "volt_var", nothing) === nothing || _constant_pf_value(cp) === nothing ||
        return refuse("E.INT.CONTROL_PROFILE_CONFLICT",
            in_profile("power_factor cannot be combined with volt_var"))
    for (law, obj) in curves
        spec, why = law == "volt_var" ? _volt_var_spec(obj) : _volt_watt_spec(obj)
        shape = law == "volt_var" ? "4 breakpoints and 2 q_limits" :
                                    "2 breakpoints and 2 p_limits"
        why === :shape && return refuse(
            law == "volt_var" ? "E.INT.VOLT_VAR_SHAPE" : "E.INT.VOLT_WATT_SHAPE",
            in_profile("$law needs $shape"))
        why === :not_an_object && return refuse("E.INT.DROOP_UNSUPPORTED",
            in_profile("$law must be an object"))
        why === :p_min_for_q && return refuse("E.INT.DROOP_UNSUPPORTED",
            in_profile("volt_var p_min_for_q and p_min_for_q_max are not supported"))
        spec === nothing && return refuse("E.INT.DROOP_UNSUPPORTED",
            in_profile("$law $why = $(repr(obj[String(why)])) is not supported"))
        _known_voltage_reference(spec.voltage_reference) || return refuse(
            "E.INT.DROOP_UNSUPPORTED", in_profile("$law voltage_reference " *
            "$(repr(spec.voltage_reference)) is not one of " *
            join(_VOLTAGE_REFERENCE_VALUES, ", ")))
    end
    issue = _ibr_droop_device_issue(inv, curves, nlabels)
    issue === nothing || return refuse("E.INT.DROOP_UNSUPPORTED", in_profile(issue))
    aggregation = get(inv, "voltage_aggregation", nothing)
    aggregation === nothing || (aggregation isa AbstractString &&
        uppercase(aggregation) in ("PER_PHASE", "AVERAGE")) ||
        return refuse("E.INT.VOLTAGE_AGGREGATION_INVALID",
            "voltage_aggregation $(repr(aggregation)) is not PER_PHASE or AVERAGE")
    return nothing
end

"""
    _ibr_droop_base(ref, idx, s_max, p_max, p_avail_per)

Normalization base of a droop curve for coil `idx`: the coil's `s_max` entry
for `:VAR_MAX` and `:S_MAX`, its `p_max` entry for `:P_MAX`, its entry of the
per-coil available power `p_avail_per` ([`_ibr_p_avail_per_coil`](@ref)) for
`:P_AVAILABLE`. A missing entry is a zero base; the integrity check reports a
selected base the device does not declare (`E.INT.VOLT_WATT_BASE_MISSING`).

`:VAR_MAX` is the apparent-power rating, not the coil's `q_max`. OpenDSS's
`RefReactivePower=VARMAX` uses `kvarMax` and `kvarMaxAbs` instead, so the two
agree only when those equal the kVA rating.
"""
function _ibr_droop_base(ref::Symbol, idx::Int, s_max, p_max, p_avail_per)
    (ref === :VAR_MAX || ref === :S_MAX) && return idx <= length(s_max) ? s_max[idx] : 0.0
    ref === :P_MAX       && return idx <= length(p_max) ? p_max[idx] : 0.0
    ref === :P_AVAILABLE && return idx <= length(p_avail_per) ? p_avail_per[idx] : 0.0
    return 0.0
end

"""
    _ibr_p_avail_per_coil(inv, ncoils) -> Vector{Float64}

The scalar device `p_avail` divided over its `ncoils` coils (SI), one entry per
coil. This is the one rule for that split, used by augmentation (to derive a
missing `p_max`), by the builder and by `solution_check` (the `P_AVAILABLE`
Volt-Watt base):

- in proportion to the coils' `s_max` ratings when `s_max` has at least
  `ncoils` finite, nonnegative entries with a positive sum: every coil then
  gets the same fraction of its rating, and no share exceeds its coil's
  rating unless `p_avail` exceeds the total rating;
- otherwise in equal shares.

All entries are zero when `p_avail` is absent or not a number.
"""
function _ibr_p_avail_per_coil(inv, ncoils::Int)
    n = max(ncoils, 1)
    pa = get(inv, "p_avail", nothing)
    (pa isa Real && !(pa isa Bool)) || return zeros(n)
    s = get(inv, "s_max", nothing)
    ratings = s isa AbstractVector && length(s) >= n &&
              all(x -> x isa Real && !(x isa Bool), @view s[1:n]) ?
              Float64.(s[1:n]) : Float64[]
    if !isempty(ratings) && all(x -> isfinite(x) && x >= 0, ratings)
        total = sum(ratings)
        isfinite(total) && total > 0 && return Float64(pa) .* (ratings ./ total)
    end
    fill(Float64(pa) / n, n)
end

"""
    _volt_watt_base_field(ref) -> String

The device field a Volt-Watt `p_ref` selects as its base: `s_max` for
`S_MAX` (the default), `p_max` for `P_MAX`, `p_avail` for `P_AVAILABLE`.
"""
_volt_watt_base_field(ref) = ref == "P_MAX" ? "p_max" : ref == "P_AVAILABLE" ? "p_avail" : "s_max"

"""
    _volt_watt_base_admissible(x) -> Bool

Whether one declared Volt-Watt base value is a generation base: finite and
nonnegative. The curve caps generation, `P ≤ base·f(U)` with `f` nonincreasing
in the voltage; a negative base inverts it into a ceiling that rises with the
voltage, so a charging-only device has no meaningful Volt-Watt curtailment.
Shared by the integrity check (`E.INT.VOLT_WATT_BASE_NEGATIVE`) and the
minimum-power-factor support check.
"""
_volt_watt_base_admissible(x) = x isa Real && !(x isa Bool) && isfinite(x) && x >= 0

"""
    _ibr_dc_mode(inv) -> NamedTuple

How the DC side couples the coils' active powers: `(kind=:bus,)` for a shared
`dc_bus` (the sum follows DC KCL), `(kind=:isolated, p_min, p_max)` for an
isolated link (`dc_link_coupled`; the sum is bounded, both bounds defaulting to
zero), `(kind=:none,)` otherwise. A `dc_bus` takes precedence.
"""
function _ibr_dc_mode(inv)
    kind = _ibr_dc_kind(inv)
    kind === :isolated || return (; kind, p_min=-Inf, p_max=Inf)
    (kind=:isolated, p_min=Float64(get(inv, "p_dc_min", 0.0)), p_max=Float64(get(inv, "p_dc_max", 0.0)))
end

# The `kind` of `_ibr_dc_mode` alone, which needs no readable number.
_ibr_dc_kind(inv) = haskey(inv, "dc_bus") ? :bus :
    get(inv, "dc_link_coupled", false) === true ? :isolated : :none

"""
    _pf_law_coefficients(pf) -> (a, b)

The constant-power-factor law as the builder stamps it, `a·Q + b·P = 0`, with
`a = sign(pf)·|pf|` and `b = sin(phi) = sqrt(1 - pf²)`, computed without `acos`
so that a power factor near zero stays representable.
"""
function _pf_law_coefficients(pf::Real)
    m = abs(Float64(pf))
    (sign(Float64(pf)) * m, sqrt((1 - m) * (1 + m)))
end

"""
    _ibr_control_rules(inv, profiles, nlabels, minimum_pf) -> NamedTuple

Everything the builder's per-coil constraints depend on, for one IBR record,
in SI. `minimum_pf` is the policy entry of this device from
`_power_factor_config_check!`, or `nothing`. Throws `ArgumentError` (or a
conversion error) on a record the builder would reject; callers that must not
fail catch it and treat the device as unconstrained.

Fields: `topology`, `n_coils`, `coils` (terminal pairs), the bound vectors
`p_min`, `p_max`, `q_min`, `q_max`, `s_max`, `i_max` (empty when absent),
`constant_pf`, `min_pf`, `volt_var` and `volt_watt` (specs, or `nothing` when
inactive), `p_avail_per` (one entry per coil), and `dc`.
"""
function _ibr_control_rules(inv, profiles, nlabels, minimum_pf)
    topo = String(get(inv, "topology", "FOUR_LEG"))
    coils = _ibr_coil_terminals(inv, nlabels)
    n = length(coils)
    vec(key) = (v = get(inv, key, Float64[]); Float64.(v isa Real ? [v] : v))
    p_min = vec("p_min"); p_max = vec("p_max"); q_min = vec("q_min"); q_max = vec("q_max")
    for (field, values) in (("p_min", p_min), ("p_max", p_max), ("q_min", q_min), ("q_max", q_max))
        (isempty(values) || length(values) == n) || throw(ArgumentError(
            "$field has $(length(values)) entries but the device has $n coil(s); supply one entry per coil."))
    end
    laws = _ibr_active_laws(inv, profiles)
    vv = laws.volt_var === nothing ? nothing : first(_volt_var_spec(laws.volt_var))
    vw = laws.volt_watt === nothing ? nothing : first(_volt_watt_spec(laws.volt_watt))
    pf_min = minimum_pf === nothing ? nothing : Float64(minimum_pf.pf_min)
    (topology=topo, n_coils=n, coils=coils, p_min=p_min, p_max=p_max, q_min=q_min, q_max=q_max,
     s_max=vec("s_max"), i_max=vec("i_max"), constant_pf=laws.constant_pf, min_pf=pf_min,
     volt_var=vv, volt_watt=vw, p_avail_per=_ibr_p_avail_per_coil(inv, n), dc=_ibr_dc_mode(inv))
end

"""
    _ibr_power_ranges(rules) -> Union{Nothing,Vector{NamedTuple}}

The range each coil's active and reactive power can take under the
voltage-independent part of the builder's constraints, as
`(p=(lo, hi), q=(lo, hi))` per coil, or `nothing` when those constraints are
contradictory.

Constraints used, in the builder's own form:

- the P and Q boxes (a missing bound is no bound);
- a zero `s_max` entry, or a zero current limit, pins both powers at zero,
  except beside a live Volt-var law or a shared DC bus, where the power flow
  (which enforces no ratings) could still carry current;
- a constant power factor, `a·Q + b·P = 0` ([`_pf_law_coefficients`](@ref));
- a minimum power factor, `P >= 0` and `pf_min·|Q| <= sin(phi)·P` (beside a
  constant power factor below it, only the origin satisfies both);
- a Volt-var law `Q = base·f(U)` and a Volt-watt cap `P <= base·f(U)`, only
  where they hold at every voltage: a zero base or an all-zero curve;
- the isolated DC-link balance on the sum of the coil powers.

Each coil's constraints are projected onto its P and Q ranges, then the DC
balance onto each coil given the others, repeated to a fixed point. Every
projection is exact for these constraint shapes, so a range is a single point
exactly when the constraints force it. Voltage-dependent limits (a nonzero
droop curve, the apparent-power circle, a current limit) only ever narrow a
range further and are not used: a coil reported as free may still be limited,
never the reverse.
"""
function _ibr_power_ranges(rules)
    n = rules.n_coils
    at(v, k, default) = k <= length(v) ? v[k] : default
    plo = [at(rules.p_min, k, -Inf) for k in 1:n]; phi = [at(rules.p_max, k, Inf) for k in 1:n]
    qlo = [at(rules.q_min, k, -Inf) for k in 1:n]; qhi = [at(rules.q_max, k, Inf) for k in 1:n]
    for k in 1:n
        # Ratings: one current per SINGLE_PHASE unit, limited by its tightest entry.
        no_current = rules.topology == "SINGLE_PHASE" ?
            (!isempty(rules.i_max) && iszero(minimum(rules.i_max))) :
            (k <= length(rules.i_max) && iszero(rules.i_max[k]))
        # A zero rating is enforced by the OPF but not by the power flow, which
        # drops current limits and the apparent-power circle. It is used only
        # where the power flow cannot disagree: there, P is a fixed setpoint and
        # Q a setpoint or a power-factor multiple of P, so a zero rating either
        # agrees with them or contradicts them (and a contradiction drops
        # nothing). Two cases escape that argument and are left alone: a live
        # Volt-var law, whose Q follows the voltage, and a shared DC bus, whose
        # P follows the DC network.
        live_volt_var = rules.volt_var !== nothing && !all(iszero, rules.volt_var.q_limits) &&
            !iszero(_ibr_droop_base(:VAR_MAX, k, rules.s_max, rules.p_max, rules.p_avail_per))
        rating_applies = rules.dc.kind != :bus && !live_volt_var
        if rating_applies && (no_current || (k <= length(rules.s_max) && iszero(rules.s_max[k])))
            plo[k] = max(plo[k], 0.0); phi[k] = min(phi[k], 0.0)
            qlo[k] = max(qlo[k], 0.0); qhi[k] = min(qhi[k], 0.0)
        end
        if rules.volt_watt !== nothing
            base = _ibr_droop_base(rules.volt_watt.ref, k, rules.s_max, rules.p_max, rules.p_avail_per)
            (iszero(base) || all(iszero, rules.volt_watt.p_limits)) && (phi[k] = min(phi[k], 0.0))
        end
        if rules.volt_var !== nothing
            base = _ibr_droop_base(:VAR_MAX, k, rules.s_max, rules.p_max, rules.p_avail_per)
            if iszero(base) || all(iszero, rules.volt_var.q_limits)
                qlo[k] = max(qlo[k], 0.0); qhi[k] = min(qhi[k], 0.0)
            end
        end
    end
    # A constant power factor below the minimum one puts the coil's line
    # outside its wedge everywhere but at the origin. Interval projection
    # alone would only approach that point; it is stated here.
    if rules.constant_pf !== nothing && rules.min_pf !== nothing && abs(rules.constant_pf) < rules.min_pf
        for k in 1:n
            plo[k] = max(plo[k], 0.0); phi[k] = min(phi[k], 0.0)
            qlo[k] = max(qlo[k], 0.0); qhi[k] = min(qhi[k], 0.0)
        end
    end
    times(m, x) = iszero(x) ? 0.0 : m * x                 # 0·Inf is not a bound
    for _ in 1:4n + 8
        before = (copy(plo), copy(phi), copy(qlo), copy(qhi))
        for k in 1:n
            if rules.constant_pf !== nothing
                a, b = _pf_law_coefficients(rules.constant_pf)
                if iszero(b)                              # unity: Q = 0
                    qlo[k] = max(qlo[k], 0.0); qhi[k] = min(qhi[k], 0.0)
                else
                    m = -a / b                            # P = m·Q
                    x, y = times(m, qlo[k]), times(m, qhi[k])
                    plo[k] = max(plo[k], min(x, y)); phi[k] = min(phi[k], max(x, y))
                    x, y = times(1 / m, plo[k]), times(1 / m, phi[k])
                    qlo[k] = max(qlo[k], min(x, y)); qhi[k] = min(qhi[k], max(x, y))
                end
            end
            if rules.min_pf !== nothing
                sine = sqrt((1 - rules.min_pf) * (1 + rules.min_pf))
                plo[k] = max(plo[k], 0.0)
                if iszero(sine)
                    qlo[k] = max(qlo[k], 0.0); qhi[k] = min(qhi[k], 0.0)
                else
                    t = sine / rules.min_pf               # |Q| <= t·P
                    least = qlo[k] > 0 ? qlo[k] : qhi[k] < 0 ? -qhi[k] : 0.0
                    plo[k] = max(plo[k], least / t)
                    qlo[k] = max(qlo[k], -times(t, phi[k])); qhi[k] = min(qhi[k], times(t, phi[k]))
                end
            end
        end
        if rules.dc.kind == :isolated
            for k in 1:n
                others_hi = sum(phi[j] for j in 1:n if j != k; init=0.0)
                others_lo = sum(plo[j] for j in 1:n if j != k; init=0.0)
                plo[k] = max(plo[k], rules.dc.p_min - others_hi)
                phi[k] = min(phi[k], rules.dc.p_max - others_lo)
            end
        end
        (any(isnan, plo) || any(isnan, phi) || any(isnan, qlo) || any(isnan, qhi)) && return nothing
        before == (plo, phi, qlo, qhi) && break
    end
    scale = maximum(abs(x) for v in (plo, phi, qlo, qhi) for x in v if isfinite(x); init=1.0)
    tol = 1e-9 * max(1.0, scale)
    for k in 1:n
        (plo[k] <= phi[k] + tol && qlo[k] <= qhi[k] + tol) || return nothing
    end
    [(p=(plo[k], phi[k]), q=(qlo[k], qhi[k])) for k in 1:n]
end

# True where a range is the single point zero, to the tolerance of its data.
function _range_is_zero(range, tol)
    isfinite(range[1]) && isfinite(range[2]) && abs(range[1]) <= tol && abs(range[2]) <= tol
end

"""
    _ibr_coil_states(rules) -> Vector{Symbol}

Per coil: `:zero` when the constraints force both its powers to zero (it
carries no current at any voltage), `:fixed` when both are forced to one
nonzero operating point, `:free` otherwise, including when the constraints are
contradictory: only a proven zero removes a coil.
"""
function _ibr_coil_states(rules)
    ranges = _ibr_power_ranges(rules)
    ranges === nothing && return fill(:free, rules.n_coils)
    # Zero is an absolute statement (1e-9 W or var), whatever the size of the
    # device's other numbers: a coil limited to a milliwatt beside one rated in
    # megawatts still carries current. Rounding left by large numbers can only
    # make a forced zero go unrecognized, never the reverse.
    zero(x) = _range_is_zero(x, 1e-9)
    map(ranges) do r
        zero(r.p) && zero(r.q) && return :zero
        point(x) = isfinite(x[1]) && isfinite(x[2]) && abs(x[2] - x[1]) <= 1e-9 * max(1.0, abs(x[1]), abs(x[2]))
        point(r.p) && point(r.q) ? :fixed : :free
    end
end

# ── Volt-var demand against the coil's capability ─────────────────────────────

"""
    _volt_var_ordinates(q_limits, base) -> Vector{Float64}

The Volt-var ordinates in var for the four breakpoints, as the builder forms
them: `[q_inject, 0, 0, q_absorb] .* base` with `q_limits = [q_absorb,
q_inject]` as fractions of `base` (the coil's `s_max` for `q_ref = VAR_MAX`).
"""
_volt_var_ordinates(q_limits, base::Real) =
    Float64[q_limits[2] * base, 0.0, 0.0, q_limits[1] * base]

# Clamped piecewise-linear value at `u`; breakpoints non-decreasing (an equal
# pair is a step of zero width and contributes no interior point).
function _clamped_pwl(xs, ys, u)
    u <= xs[1] && return ys[1]
    u >= xs[end] && return ys[end]
    k = searchsortedlast(xs, u)
    k >= length(xs) && return ys[end]
    xs[k+1] == xs[k] && return ys[k+1]
    return ys[k] + (ys[k+1] - ys[k]) * (u - xs[k]) / (xs[k+1] - xs[k])
end

"""
    _volt_var_active_interval(q, u, p_range, q_range, s_max, i_max, tanφ, vw_cap)

The active powers a coil's rows allow at monitored voltage `u` [V] while it
delivers reactive power `q` [var] (SI throughout): the reactive box
`q_range`, the active-power range `p_range`, the apparent-power circle
`s_max` [VA], the current circle `‖(P, q)‖ ≤ u·i_max` (`i_max = Inf` when it
does not apply), the minimum power factor `|q| ≤ tanφ·P` (`tanφ = Inf` when
absent, `0` at unity), and the Volt-watt cap `P ≤ vw_cap` [W] (`Inf` when
absent).

Returns `(; lo, hi, lo_bound, hi_bound, lo_kind, hi_kind, excess, limit, unit)`.
When the rows admit some `P`, `excess === nothing` and `[lo, hi]` is the
interval; `lo_kind`/`hi_kind` name the binding row of each end (`:p_box`,
`:min_pf`, `:s_max`, `:i_max`, `:volt_watt`). `[lo_bound, hi_bound]` is the
interval the reactive power alone allows (circles and minimum power factor,
without the dispatch box and the Volt-watt cap), which priority neutrality
compares with the dispatch interval. When no `P`
fits, `excess` is how far the rows miss (in var for the reactive box, for a
unity minimum power factor, and for `|q|` beyond a circle; in W for a gap
between the active-power bounds; `unit` says which) and `limit` names the
row responsible.
"""
function _volt_var_active_interval(q::Real, u::Real, p_range, q_range, s_max::Real,
                                   i_max::Real, tanφ::Real, vw_cap::Real)
    p_lo, p_hi = p_range; q_lo, q_hi = q_range
    fail(excess, limit, unit) = (lo=NaN, hi=NaN, lo_bound=NaN, hi_bound=NaN, lo_kind=nothing,
                                 hi_kind=nothing, excess=excess, limit=limit, unit=unit)
    q > q_hi && return fail(q - q_hi, :q_max, "var")
    q < q_lo && return fail(q_lo - q, :q_min, "var")
    caps = Tuple{Float64,Symbol}[]
    isfinite(s_max) && push!(caps, (Float64(s_max), :s_max))
    isfinite(i_max) && push!(caps, (u * i_max, :i_max))
    r, ckind = Inf, :s_max
    if !isempty(caps)
        cap, ckind = minimum(caps)
        abs(q) > cap && return fail(abs(q) - cap, ckind, "var")
        r = sqrt((cap - abs(q)) * (cap + abs(q)))
    end
    tanφ == 0 && q != 0 && return fail(abs(q), :min_pf, "var")
    lowers = Tuple{Float64,Symbol}[(-r, ckind)]
    isfinite(tanφ) && push!(lowers, (tanφ > 0 ? abs(q) / tanφ : 0.0, :min_pf))
    uppers = Tuple{Float64,Symbol}[(r, ckind)]
    # The bounds the reactive power alone imposes (circle, minimum power
    # factor), before the dispatch-side box and Volt-watt cap.
    lo_bound, hi_bound = first(maximum(lowers)), r
    isfinite(vw_cap) && push!(uppers, (Float64(vw_cap), :volt_watt))
    (lo, lo_kind) = maximum(vcat(lowers, [(Float64(p_lo), :p_box)]))
    (hi, hi_kind) = minimum(vcat(uppers, [(Float64(p_hi), :p_box)]))
    if lo > hi
        limit = (lo_kind === ckind || hi_kind === ckind) ? ckind :
                hi_kind === :volt_watt ? :volt_watt : lo_kind === :min_pf ? :min_pf : :p_box
        return fail(lo - hi, limit, "W")
    end
    return (lo=lo, hi=hi, lo_bound=lo_bound, hi_bound=hi_bound, lo_kind=lo_kind,
            hi_kind=hi_kind, excess=nothing, limit=nothing, unit=nothing)
end

"""
    _volt_var_capability_status(xs, qs, window, p_range, q_range, s_max,
                                i_max, min_pf; current_applies=false, vw=nothing)

Whether a coil can follow its Volt-var curve at every voltage of the window
under reactive power priority with the builder's constraints, and whether the
priority rule matters at all. All quantities are SI: breakpoints `xs` [V],
curve ordinates `qs` [var], `window = (lo, hi)` [V] of the monitored
magnitude or `nothing`, `p_range = (lo, hi)` [W] the coil's voltage-independent
active-power range ([`_ibr_power_ranges`](@ref)), `q_range` [var] its reactive
box, `s_max` [VA], `i_max` [A] (`Inf` when absent), `min_pf` (or `nothing`),
and `vw = (xs, ps)` the coil's Volt-watt cap in W on the same monitored
magnitude (or `nothing`). `current_applies` says whether the monitored
magnitude is the coil voltage itself, so that the current circle reads
`‖(P, Q)‖ ≤ U·i_max`.

At each voltage `U`, with `Q = f(U)`, the active powers the builder's rows
allow form one interval

    F(U) = [max(p_lo, |Q|/tanφ, -r(U)),  min(p_hi, f_VW(U), r(U))],
    r(U) = sqrt(min(s_max², U²·i_max²) - Q²),

empty when `Q` leaves the reactive box or exceeds the circles. Two questions
are asked of it:

- **Followable** (`status`): `F(U)` is nonempty at every `U` of the window.
  Reactive priority keeps `Q` on the curve and picks `P` in `F(U)`. The
  builder has no rule that clips `Q` instead, so where `F(U)` is empty the OPF
  can only keep `U` away from that voltage: an implied voltage limit the
  device itself does not have.
- **Priority-neutral**: `F(U)` contains the whole dispatch interval
  `D(U) = [p_lo, min(p_hi, f_VW(U))]` at every `U`. Then no admissible active
  power conflicts with the curve, and active and reactive priority give the
  same law.

The check is exact on the window and needs no search. Between consecutive
candidate voltages (window ends, both curves' breakpoints, and the voltages
where `f_VW` crosses `p_hi`) `Q`, `f_VW` and `min(p_hi, f_VW)` are affine.
`r` is concave there: `{(U, P) : ‖(P, Q)‖ ≤ U·i_max}` is a second-order cone
in `(U, P)` for any slope of `Q`, and so is the apparent-power disk. Each
measure below is therefore a maximum of convex functions of `U`, which peaks
at an end point of the interval:

- followability: the reactive-box excess, the circle excess `|Q| - cap`, and
  the interval gap `max(lower bounds) - min(upper bounds)`;
- neutrality: the same box and circle excesses, `-r - p_lo`,
  `min(p_hi, f_VW) - r`, and `|Q|/tanφ - p_lo`.

Returns `(; status, priority_neutral, limit, witness, excess, unit, reason)`:

- `status`: `:reactive_exact`, `:implied_voltage_limit`, or `:indeterminate`;
- `priority_neutral`: `true`/`false`, or `nothing` when indeterminate;
- `limit`, for `:implied_voltage_limit`, the limit that empties `F(U)`:
  `:q_max`, `:q_min` (reactive box, excess in var), `:s_max`, `:i_max` (the
  circle: in var when `|Q|` alone exceeds it, else in W of missing active
  range), `:min_pf` (in W; in var for a unity minimum power factor),
  `:volt_watt` (in W, the cap below the active power the curve needs), or
  `:p_box` (in W, the active-power range itself);
- `witness` [V], `excess` and its `unit` (`"var"` or `"W"`) at the worst
  candidate voltage;
- `reason` for `:indeterminate`: `:no_window` or `:no_lower_voltage_bound`
  (a current limit needs the lowest voltage), `:current_limit_other_quantity`
  (the monitored magnitude is not the coil voltage), `:empty_power_range`.
"""
function _volt_var_capability_status(xs::AbstractVector{<:Real}, qs::AbstractVector{<:Real},
                                     window, p_range, q_range, s_max::Real, i_max::Real,
                                     min_pf; current_applies::Bool=false, vw=nothing)
    indeterminate(reason) = (status=:indeterminate, priority_neutral=nothing,
                             limit=nothing, witness=nothing, excess=nothing, unit=nothing,
                             reason=reason)
    xs = Float64.(xs); qs = Float64.(qs)
    p_lo, p_hi = Float64.(p_range); q_lo, q_hi = Float64.(q_range)
    S = Float64(s_max); I = Float64(i_max)
    p_lo <= p_hi || return indeterminate(:empty_power_range)
    current = isfinite(I)
    if current && !current_applies
        return indeterminate(:current_limit_other_quantity)
    end
    vxs, vps = vw === nothing ? (Float64[], Float64[]) : (Float64.(vw[1]), Float64.(vw[2]))
    # Without a window every voltage is possible. Both curves are flat outside
    # the span of their breakpoints, so that span covers every case.
    knots = vcat(xs, vxs)
    lo, hi = window === nothing ? (minimum(knots), maximum(knots)) : Float64.(window)
    if current
        window === nothing && return indeterminate(:no_window)
        lo > 0 || return indeterminate(:no_lower_voltage_bound)
    end
    # tanφ of the minimum power factor: |Q| ≤ t·P. Unity gives t = 0.
    t = min_pf === nothing ? Inf :
        sqrt((1 - Float64(min_pf)) * (1 + Float64(min_pf))) / Float64(min_pf)
    f(u) = _clamped_pwl(xs, qs, u)
    cap_vw(u) = vw === nothing ? Inf : _clamped_pwl(vxs, vps, u)
    # Candidate voltages: window ends, both curves' breakpoints inside the
    # window, and where the volt-watt cap crosses p_hi.
    cands = Float64[lo, hi]
    append!(cands, filter(x -> lo < x < hi, vcat(xs, vxs)))
    if vw !== nothing && isfinite(p_hi)
        for i in 1:length(vxs)-1
            a, b = vps[i] - p_hi, vps[i+1] - p_hi
            a * b < 0 || continue
            u = vxs[i] + a * (vxs[i+1] - vxs[i]) / (a - b)
            lo < u < hi && push!(cands, u)
        end
    end
    sort!(unique!(cands))
    interval(u) = _volt_var_active_interval(f(u), u, (p_lo, p_hi), (q_lo, q_hi), S,
                                            current ? I : Inf, t, cap_vw(u))
    # Followability measure at one voltage: (excess, limit), positive when
    # F(U) is empty.
    function followability(u)
        F = interval(u)
        F.excess === nothing && return (F.lo - F.hi, nothing, nothing)
        return (F.excess, F.limit, F.unit)
    end
    # Neutrality measure at one voltage: positive when some P in the dispatch
    # interval D(U) = [p_lo, min(p_hi, f_VW(U))] cannot carry Q = f(U).
    function neutrality(u)
        F = interval(u)
        F.excess === nothing || return F.excess
        return max(F.lo_bound - p_lo, min(p_hi, cap_vw(u)) - F.hi_bound)
    end
    scale = max(1.0, maximum(abs, qs), isfinite(S) ? S : 0.0)
    tol = 1e-9 * scale
    reactive = (excess=-Inf, limit=nothing, witness=lo, unit=nothing)
    for u in cands
        e, l, un = followability(u)
        e > reactive.excess && (reactive = (excess=e, limit=l, witness=u, unit=un))
    end
    neutral = maximum(neutrality, cands) <= tol
    if reactive.excess <= tol
        return (status=:reactive_exact, priority_neutral=neutral, limit=nothing,
                witness=nothing, excess=nothing, unit=nothing, reason=nothing)
    end
    return (status=:implied_voltage_limit, priority_neutral=false, limit=reactive.limit,
            witness=reactive.witness, excess=reactive.excess, unit=reactive.unit,
            reason=nothing)
end

"""
    _ibr_volt_var_capability_status(rules, k, window; current_applies=false,
                                    ranges=_ibr_power_ranges(rules))

[`_volt_var_capability_status`](@ref) for coil `k` of an IBR, read from its
[`_ibr_control_rules`](@ref): the Volt-var curve in var on the coil's `s_max`
base, the active Volt-watt cap in W on its own base, the coil's active-power
range from [`_ibr_power_ranges`](@ref), its reactive box, `s_max`, its current
limit (the tightest entry for `SINGLE_PHASE`), and the minimum power factor.
Pass `ranges` to reuse one [`_ibr_power_ranges`](@ref) result across the coils
of a device. Returns `status = :no_volt_var` when no Volt-var law acts on the
coil, and `:indeterminate` with reason `:volt_watt_other_quantity` when the
Volt-watt law monitors a different voltage than the Volt-var law: its cap at
the Volt-var voltage is then not known.
"""
function _ibr_volt_var_capability_status(rules, k::Int, window; current_applies::Bool=false,
                                         ranges=_ibr_power_ranges(rules))
    vv = rules.volt_var
    none(status, reason) = (status=status, priority_neutral=nothing, limit=nothing,
                            witness=nothing, excess=nothing, unit=nothing, reason=reason)
    vv === nothing && return none(:no_volt_var, nothing)
    ranges === nothing && return none(:indeterminate, :empty_power_range)
    at(v, default) = k <= length(v) ? v[k] : default
    base = _ibr_droop_base(:VAR_MAX, k, rules.s_max, rules.p_max, rules.p_avail_per)
    imax = isempty(rules.i_max) ? Inf :
           rules.topology == "SINGLE_PHASE" ? minimum(rules.i_max) : at(rules.i_max, Inf)
    vwc = rules.volt_watt
    vw = nothing
    if vwc !== nothing
        uppercase(String(vwc.voltage_reference)) == uppercase(String(vv.voltage_reference)) ||
            return none(:indeterminate, :volt_watt_other_quantity)
        pbase = _ibr_droop_base(vwc.ref, k, rules.s_max, rules.p_max, rules.p_avail_per)
        vw = (vwc.breakpoints, Float64[vwc.p_limits[2] * pbase, vwc.p_limits[1] * pbase])
    end
    return _volt_var_capability_status(vv.breakpoints, _volt_var_ordinates(vv.q_limits, base),
        window, ranges[k].p, (at(rules.q_min, -Inf), at(rules.q_max, Inf)),
        at(rules.s_max, Inf), imax, rules.min_pf; current_applies=current_applies, vw=vw)
end

"""
    _declared_droop_window(net, bus, t, ref) -> Union{Nothing,Tuple{Float64,Float64}}

The voltage range that `bus`'s declared limits give the magnitude a droop
curve monitors at terminal `t` against `ref` (SI volts): `v_min`/`v_max` for
phase to ground (`ref === nothing`), `vpn_min`/`vpn_max` when `ref` is the
bus's neutral, and `vpp_min`/`vpp_max` for a phase pair, read at the entry of
`t` (or of the pair, in `(i < j)` order over the bus's phases). A missing
lower limit reads as 0; a missing or nonfinite upper limit gives `nothing`.

This reads declared data only. The OPF builder narrows it to rows it has
stamped and widens it by one ulp (`_monitored_window` in the extension); the
profiler uses the declared range as is.
"""
function _declared_droop_window(net, bus, t, ref)
    b = get(get(net, "bus", Dict()), bus, nothing)
    b isa AbstractDict || return nothing
    roles = _roles_or_none(net)
    if ref === nothing
        neutral = _neutral_terminal(b, _neutral_labels(net))
        lo_f, hi_f = "v_min", "v_max"
    else
        neutral = _neutral_terminal(b)
        lo_f, hi_f = neutral !== nothing && ref == neutral ? ("vpn_min", "vpn_max") :
                                                             ("vpp_min", "vpp_max")
    end
    phases = _bus_phase_terminals(roles, b, neutral)
    k = findfirst(==(t), phases)
    k === nothing && return nothing
    if lo_f == "vpp_min"
        j = findfirst(==(ref), phases)
        (j === nothing || j == k) && return nothing
        i1, i2 = minmax(k, j)
        n = length(phases)
        k = (i1 - 1) * n - (i1 - 1) * i1 ÷ 2 + (i2 - i1)   # (i<j) pair index
    end
    pick(v) = v isa AbstractVector ? (k <= length(v) ? v[k] : nothing) : v
    hi = pick(get(b, hi_f, nothing))
    (hi isa Real && !(hi isa Bool) && isfinite(hi)) || return nothing
    lo = pick(get(b, lo_f, nothing))
    lo = lo isa Real && !(lo isa Bool) && isfinite(lo) && lo > 0 ? Float64(lo) : 0.0
    return (lo, Float64(hi))
end

"""
    _control_priority(cp) -> Union{Symbol,Nothing}

The power priority a control profile declares: `:REACTIVE` (the default, also
when the field is absent) or `:ACTIVE`; `nothing` for any other value, which
the schema rejects. Only `:REACTIVE` is modeled: the builder keeps a reactive
law's `Q` and lets the rating reduce `P`.
"""
function _control_priority(cp)
    cp isa AbstractDict || return :REACTIVE
    v = get(cp, "priority", "REACTIVE")
    v isa AbstractString || return nothing
    s = uppercase(String(v))
    return s == "REACTIVE" ? :REACTIVE : s == "ACTIVE" ? :ACTIVE : nothing
end

"""
    _ibr_coil_droop_window(net, inv, k, vv_spec) -> (window, current_applies)

The declared voltage window of the magnitude that coil `k`'s Volt-var law
monitors, and whether that magnitude is the coil's own voltage (so a current
limit reads `‖(P, Q)‖ ≤ U·i_max` against it). Mirrors the builder's choice of
monitored magnitude (`_monitor_U` in the extension): the quantity and the
aggregation come from the law's `voltage_reference`, the IBR-level
`voltage_aggregation` overrides the aggregation, a phase-to-neutral reference
without a neutral terminal falls back to phase to ground, and an averaged
magnitude gets the mean of the phase windows. `window` is `nothing` when a
needed limit is not declared.
"""
function _ibr_coil_droop_window(net, inv, k::Int, vv_spec)
    nl = _neutral_labels(net)
    topo = get(inv, "topology", "FOUR_LEG")
    tm = Vector{String}(get(inv, "terminal_map", String[]))
    bus = get(inv, "bus", "")
    ref_str = uppercase(String(vv_spec.voltage_reference))
    quantity = startswith(ref_str, "PG") ? :PG : startswith(ref_str, "PP") ? :PP : :PN
    averaged = endswith(ref_str, "AVERAGED")
    agg = get(inv, "voltage_aggregation", nothing)
    agg isa AbstractString && (averaged = uppercase(String(agg)) == "AVERAGE")
    if topo == "SINGLE_PHASE"
        quantity === :PG && return (_declared_droop_window(net, bus, tm[1], nothing), false)
        return (_declared_droop_window(net, bus, tm[1], tm[2]), true)
    end
    topo == "FOUR_LEG" || return (nothing, false)
    phases = [tm[i] for i in _phase_positions(tm, nl)]
    npos = _neutral_pos(tm, nl)
    t_n = npos === nothing ? nothing : tm[npos]
    quantity === :PN && t_n === nothing && (quantity = :PG)
    quantity === :PP && length(phases) < 2 && (quantity = :PG)
    window(i) = quantity === :PG ? _declared_droop_window(net, bus, phases[i], nothing) :
                quantity === :PN ? _declared_droop_window(net, bus, phases[i], t_n) :
                _declared_droop_window(net, bus, phases[i], phases[mod1(i + 1, length(phases))])
    if averaged
        ws = [window(i) for i in eachindex(phases)]
        any(isnothing, ws) && return (nothing, false)
        return ((sum(first, ws) / length(ws), sum(last, ws) / length(ws)), false)
    end
    coil_is_monitored = (quantity === :PN) || (quantity === :PG && t_n === nothing)
    return (window(k), coil_is_monitored)
end
