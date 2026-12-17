# IBR constraints for the four-wire IVR-EN OPF.
#
# Topology → voltage reference mapping:
#   FOUR_LEG    — phase-to-neutral; the neutral is the terminal_map entry with a
#                 neutral label (_neutral_pos), wherever it sits in the map
#   THREE_LEG   — line-to-line (delta); no neutral current; one current per
#                 conductor pair (k, k mod n + 1)
#   SINGLE_PHASE — phase-to-reference; terminal_map = [phase, ref]; one current
#
# Constant power-factor (PF) mode
# ────────────────────────────────
# When the IBR references a control_profile with a "power_factor" sub-object
# the signed field "pf" determines the Q/P coupling:
#
#   pf > 0  (lagging, absorbing VAr):  Q_k = -tan(arccos(pf))  · P_k
#   pf < 0  (leading,  injecting VAr): Q_k = +tan(arccos(|pf|))· P_k
#
# Implemented as the bilinear equality:
#   pf · Q_k + sqrt((1-abs(pf))*(1+abs(pf))) · P_k = 0
#
# which Ipopt handles exactly — no relaxation or bound approximation.
#
# Declared q_min/q_max bounds always apply, including with PF or Volt-var.
# A control law adds an equality; it does not replace reactive capability.

# Coil count, control precedence, droop bases and the DC coupling mode are read
# through `BMOPFTools`' shared IBR rules (src/validation/ibr_rules.jl), which the
# profiler uses too: one reading of the record, not two.
const _ibr_coil_count = BMOPFTools._ibr_coil_count

"""
    _ibr_reactive_law(inv, profiles) -> Union{Symbol,Nothing}

The reactive-power control equality the builder stamps for this IBR:
`:constant_pf`, `:volt_var`, or `nothing` when reactive power is left to its box.

This mirrors `_add_ibr_constraints!` rather than the declared profile, because
a declaration is not always honored: a constant power factor takes precedence
over a droop, `THREE_LEG` carries no droop at all, and a malformed or
unsupported Volt-var object falls back to the box. `solve_pf` relies on it to
decide whether reactive power is determined; a test holds the two in step.
"""
function _ibr_reactive_law(inv, profiles)
    laws = BMOPFTools._ibr_active_laws(inv, profiles)
    laws.constant_pf === nothing || return :constant_pf
    laws.volt_var === nothing && return nothing
    return first(BMOPFTools._volt_var_spec(laws.volt_var)) === nothing ? nothing : :volt_var
end

"Declare `cri`/`cii` IBR current variables (one pair per coil)."
function _add_ibr_variables!(model, net)
    cri = Dict{Tuple{String,Int}, JuMP.VariableRef}()
    cii = Dict{Tuple{String,Int}, JuMP.VariableRef}()
    nlabels = BMOPFTools._neutral_labels(net)

    for (inv_id, inv) in get(net, "ibr", Dict())
        inv isa Dict || continue
        tm   = Vector{String}(get(inv, "terminal_map", String[]))
        topo = get(inv, "topology", "FOUR_LEG")
        n_ph = _ibr_coil_count(inv, nlabels)
        for k in 1:n_ph
            cri[(inv_id, k)] = @variable(model, base_name = "cri_$(inv_id)_$(k)")
            cii[(inv_id, k)] = @variable(model, base_name = "cii_$(inv_id)_$(k)")
        end
    end
    cri, cii
end

# Seed an IBR phase current consistently with its target complex power and the
# transported voltage start, in SI or per-unit coordinates. This guides the
# nonlinear solve near the voltage start; it does not certify which root Ipopt
# will find (PSK-000013). S = V·conj(I) implies I = conj(S/V).
function _warmstart_ibr_current!(cri_var, cii_var, dvr, dvi, p_tgt, q_tgt)
    # dvr/dvi are the phase-to-reference voltage-difference expressions; read their
    # value at the current variable starts (the voltage vars are already seeded).
    vr0 = _safe_start_value(dvr); vi0 = _safe_start_value(dvi)
    v2  = vr0^2 + vi0^2
    v2 > 1e-12 || return                       # degenerate voltage — retain existing seed
    # I = conj(S/V): cri = (P·vr + Q·vi)/|V|², cii = (P·vi − Q·vr)/|V|²
    JuMP.set_start_value(cri_var, (p_tgt*vr0 + q_tgt*vi0) / v2)
    JuMP.set_start_value(cii_var, (p_tgt*vi0 - q_tgt*vr0) / v2)
    return
end

# Value of a scalar (variable or affine expression) at its start values; used to
# read the seeded voltage-difference for the IBR current warm-start. Missing
# starts count as 0 (the JuMP default before seeding).
_safe_start_value(x::JuMP.VariableRef) =
    (s = JuMP.start_value(x); s === nothing ? 0.0 : s)
function _safe_start_value(x::JuMP.AffExpr)
    v = JuMP.constant(x)
    for (var, coef) in x.terms
        s = JuMP.start_value(var)
        v += coef * (s === nothing ? 0.0 : s)
    end
    v
end

# Estimate a per-phase (P, Q) operating point for the current warm-start, in the
# model's units. Prefers the midpoint of the active-power box (pinned ⇒ the pinned
# value); reactive power comes from the constant-PF law when present, else the
# reactive box midpoint. A missing active box falls back to ~90 % of s_max (a
# sensible non-degenerate seed). Only used to steer Ipopt onto the physical root;
# the true operating point is decided by the constraints, so a rough seed suffices.
function _ibr_phase_target(idx, p_min, p_max, q_min, q_max, smax, pf_coeffs, pf_sign)
    pmid(lo, hi, i) = length(hi) >= i ?
        (length(lo) >= i ? 0.5*(lo[i] + hi[i]) : hi[i]) :
        (length(lo) >= i ? lo[i] : nothing)
    pt = pmid(p_min, p_max, idx)
    if pt === nothing
        pt = length(smax) >= idx && isfinite(smax[idx]) ? 0.9*smax[idx] : 0.0
    end
    if pf_coeffs !== nothing
        # Bounded cosine/sine coefficients preserve the signed PF convention.
        cosine, sine = pf_coeffs
        qt = -pf_sign * (sine * pt / cosine)
        # An extreme valid PF may have no finite seed at the midpoint P.
        # Zero is a finite seed on the same PF ray; constraints still own bounds.
        if !isfinite(qt)
            pt = 0.0; qt = 0.0
        end
    else
        qt = pmid(q_min, q_max, idx)
        qt === nothing && (qt = 0.0)
    end
    (Float64(pt), Float64(qt))
end

# Resolved Volt-var / Volt-watt droop curve, ready to stamp into the model.
# `triples`/`eps` are in model voltage units (SI volts, or per-unit when the
# model is solved per-unit); `ref` selects the per-phase normalization base.
struct DroopCurve{B,T,K}
    baseline::B
    triples::T
    eps::Float64
    ref::Symbol           # :S_MAX | :P_MAX | :P_AVAILABLE | :VAR_MAX
    quantity::Symbol      # :PN | :PG | :PP   (monitored voltage quantity)
    averaged::Bool        # true ⇒ every phase sees the mean phase magnitude
    knots::K              # live working-unit breakpoints (possibly parameters)
    min_gap::Float64      # fixed feasibility guard derived from nominal knots
    # The curve as declared, for the exact convex-hull encoding: ordinates as
    # given (possibly live) and SI breakpoints with the voltage scale that maps
    # them to model units (exact model knots = si_knots ./ scale, rationally).
    ordinates::Vector{Any}
    si_knots::Union{Nothing,Vector{Float64}}
    scale::Float64
end

# Build a fixed-structure ReLU representation from working-unit points. When
# every point is numeric, use the sparse representation, with one hinge per
# distinct knot. Parameterized curves retain all segment pairs, unmerged, because
# a zero nominal slope or slope change may become nonzero after an update. The smoothing width and ordering tolerance stay
# tied to the nominal points, so parameter updates do not alter model structure.
function _curve_from_points(xs, ys, nominal_xs::Vector{Float64},
                            relu_eps::Float64, ref::Symbol,
                            quantity::Symbol, averaged::Bool;
                            si_knots=nothing, scale::Float64=1.0)
    length(nominal_xs) == length(xs) || throw(ArgumentError(
        "nominal and live curve breakpoints must have equal length"))
    # Validate the source data even when a provider supplies live coefficients.
    # Provider registration must not turn malformed, non-increasing profile data
    # into a superficially feasible parameter-ordering constraint.
    breakpoints_to_triples(nominal_xs, zeros(length(nominal_xs)))
    if all(x -> x isa Real, xs) && all(y -> y isa Real, ys)
        base, numeric_triples = breakpoints_to_triples(
            Float64.(xs), Float64.(ys))
        triples = numeric_triples
        knots = Float64.(xs)
    else
        base = ys[1]
        triples = Tuple{Any,Any}[]
        for i in 1:(length(xs) - 1)
            # A structurally flat segment whose endpoints are fixed contributes
            # nothing, and should not retain a live 0/(x[i+1]-x[i]) expression.
            ys[i] isa Real && ys[i + 1] isa Real && ys[i] == ys[i + 1] && continue
            slope = (ys[i + 1] - ys[i]) / (xs[i + 1] - xs[i])
            push!(triples, (slope, xs[i]))
            push!(triples, (-slope, xs[i + 1]))
        end
        knots = Any[xs...]
    end
    # The exact (rational) knots are rebuilt from the SI breakpoints only when
    # the knots in use are the declared ones. A coefficient provider may
    # return different numbers; then the knots in use are the curve, and
    # classification, rows and evidence must all read them.
    if si_knots !== nothing && !(all(x -> x isa Real, xs) && Float64.(xs) == nominal_xs)
        si_knots = nothing
    end
    ε = relu_eps * (sum(nominal_xs) / length(nominal_xs))
    nominal_gap = minimum(diff(nominal_xs))
    min_gap = max(1e-9, 1e-6 * nominal_gap)
    return DroopCurve(base, triples, ε, ref, quantity, averaged, knots, min_gap,
                      Any[ys...], si_knots === nothing ? nothing : Float64.(si_knots),
                      scale)
end

function _enforce_curve_order!(model, curve::Union{DroopCurve,Nothing},
                               profile_id, law::Symbol; mode::Symbol=:user_defined)
    curve === nothing && return
    all(x -> x isa Real, curve.knots) && return
    # Under a spline encoding, neighboring transition bands must not
    # overlap: live breakpoints keep the documented 2Δ spacing, so a parameter
    # update that would break it makes the solve infeasible instead of
    # silently changing the curve.
    encoding = _spline_encoding(mode)
    gap = encoding === nothing ? curve.min_gap :
        max(curve.min_gap, 2 * BMOPFTools._spline_halfwidth(curve.eps, encoding))
    for i in 1:(length(curve.knots) - 1)
        @constraint(model,
            curve.knots[i + 1] - curve.knots[i] >= gap,
            base_name="$(law)_order_$(profile_id)_$(i)")
    end
    return
end

# The six `voltage_reference_type` enum values split into a monitored quantity
# (phase-to-neutral / phase-to-ground / phase-to-phase) and a per-phase-vs-average
# aggregation. Unknown values fall back to the PN-per-phase default with a warning.
const _VREF_VALUES = ("PN_PER_PHASE","PG_PER_PHASE","PP_PER_PHASE",
                      "PN_AVERAGED","PG_AVERAGED","PP_AVERAGED")
function _split_voltage_reference(raw)
    s = uppercase(String(raw))
    if !(s in _VREF_VALUES)
        @warn "volt-var/watt: unsupported voltage_reference '$raw' — using PN_PER_PHASE."
        return (:PN, false)
    end
    quantity = startswith(s, "PG") ? :PG : startswith(s, "PP") ? :PP : :PN
    (quantity, endswith(s, "AVERAGED"))
end

"""
    _monitor_U(ctx, vr, vi, bus, ph_terms, t_n, c, override_avg,
               inv_id, controller) -> Vector

Per-phase monitored-voltage magnitude expressions for droop curve `c`, one entry
per controlled phase in `ph_terms`:

- `:PG` → `|V_φ|` (phase-to-ground; ground is the rectangular-frame zero)
- `:PN` → `|V_φ − V_n|` (phase-to-neutral; falls back to PG with a warning if the
  IBR has no neutral terminal)
- `:PP` → `|V_φ − V_ψ|` with ψ the next phase cyclically (phase-to-phase)

When the effective aggregation is averaged (`override_avg`, else the curve's own
`averaged` flag) every phase is fed the mean of the per-phase magnitudes.
`override_avg` lets the IBR-level legacy `voltage_aggregation` field win when present.
The per-phase magnitudes are registered under `:pg`, `:pn`, or `:pp`; the actual
shared controller input is registered under the corresponding `:_averaged` key.
"""
function _monitor_U(ctx, vr, vi, bus, ph_terms, t_n, c::DroopCurve, override_avg,
                    inv_id, controller::Symbol)
    model = ctx.model
    n = length(ph_terms)
    averaged = override_avg === nothing ? c.averaged : override_avg
    quantity = c.quantity
    if quantity == :PN && t_n === nothing
        @warn "IBR at bus '$bus': PN voltage_reference but no neutral terminal — using PG."
        quantity = :PG
    elseif quantity == :PP && n < 2
        @warn "IBR at bus '$bus': PP voltage_reference needs ≥2 phases — using PG."
        quantity = :PG
    end
    quantity_ref = lowercase(String(quantity)) |> Symbol
    monitor_ref = averaged ? Symbol("$(String(quantity_ref))_averaged") : quantity_ref

    # Volt-var and Volt-watt can share the same monitored quantity. Reuse the
    # magnitude variables and quadratic constraints in that case, while still
    # registering the same live object under each controller-specific semantic
    # key. The cache is scoped to this build context and includes aggregation.
    cache = get!(ctx.extension_state, :BMOPFOpfExt_ibr_voltage_monitor_cache,
                 Dict{Any,Any}())
    cache_key = (String(inv_id), String(bus), Tuple(String.(ph_terms)),
                 t_n === nothing ? nothing : String(t_n), quantity, averaged)
    cached = get(cache, cache_key, nothing)
    if cached === nothing
        perphase = Vector{Any}(undef, n)
        for k in 1:n
            tk = ph_terms[k]
            semantic_index = (String(inv_id), quantity_ref, k)
            definition_callback = cref -> _register_semantic_constraint!(ctx,
                :ibr_voltage_magnitude_definition, semantic_index, cref)
            lower_callback = cref -> _register_semantic_constraint!(ctx,
                :ibr_voltage_magnitude_lower_bound, semantic_index, cref)
            if quantity == :PG
                perphase[k] = umag_var(model, vr[(bus,tk)], vi[(bus,tk)];
                    on_definition=definition_callback,
                    on_lower_bound=lower_callback)
            elseif quantity == :PN
                perphase[k] = umag_var(model,
                    @expression(model, vr[(bus,tk)] - vr[(bus,t_n)]),
                    @expression(model, vi[(bus,tk)] - vi[(bus,t_n)]);
                    on_definition=definition_callback,
                    on_lower_bound=lower_callback)
            else # :PP
                tj = ph_terms[mod1(k+1, n)]
                perphase[k] = umag_var(model,
                    @expression(model, vr[(bus,tk)] - vr[(bus,tj)]),
                    @expression(model, vi[(bus,tk)] - vi[(bus,tj)]);
                    on_definition=definition_callback,
                    on_lower_bound=lower_callback)
            end
        end
        ubar = averaged && n >= 1 ? @expression(model, sum(perphase) / n) : nothing
        cached = (perphase=perphase, averaged=ubar, quantity_ref=quantity_ref,
                  monitor_ref=monitor_ref)
        cache[cache_key] = cached
    end

    perphase = cached.perphase
    quantity_ref = cached.quantity_ref
    monitor_ref = cached.monitor_ref
    for k in 1:n
        BMOPFTools.register_opf_object!(ctx,
            BMOPFTools.opf_ibr_voltage_magnitude_key(inv_id, k;
                reference=quantity_ref, controller), perphase[k])
        averaged && BMOPFTools.register_opf_object!(ctx,
            BMOPFTools.opf_ibr_voltage_magnitude_key(inv_id, k;
                reference=monitor_ref, controller), cached.averaged)
    end
    if averaged && n >= 1
        return Any[cached.averaged for _ in 1:n]
    end
    perphase
end

"""
    _resolve_volt_var(vv, Uscale, relu_eps) -> DroopCurve | nothing

Build the reactive-power droop curve Q/Q_base = f(U) from a `volt_var` sub-object.
The monitored-voltage quantity/aggregation is taken from `voltage_reference` (any
of the six `voltage_reference_type` values; see [`_split_voltage_reference`]).
`q_unit` must be VA_FRACTION and `q_ref` VAR_MAX; other variants warn and skip so
the IBR falls back to its box bounds.
"""
function _resolve_volt_var(vv, Uscale::Float64, relu_eps::Float64;
                           coefficient=nothing, profile_id="")
    spec, reason = BMOPFTools._volt_var_spec(vv)
    if spec === nothing
        reason === :shape  && @warn "volt_var needs 4 breakpoints and 2 q_limits — skipping"
        reason === :q_unit && @warn "volt_var q_unit ≠ VA_FRACTION not yet supported — skipping"
        reason === :q_ref  && @warn "volt_var q_ref ≠ VAR_MAX not yet supported — skipping"
        reason === :p_min_for_q &&
            @warn "volt_var p_min_for_q / p_min_for_q_max not yet supported — skipping"
        return nothing
    end
    bps_si = spec.breakpoints; ql_default = spec.q_limits
    bps_default = bps_si ./ Uscale
    bps = coefficient === nothing ? bps_default : Any[
        coefficient(:controller, :control_profile, profile_id,
                    :volt_var_breakpoints, i, value)
        for (i, value) in enumerate(bps_default)]
    ql = coefficient === nothing ? ql_default : Any[
        coefficient(:controller, :control_profile, profile_id,
                    :volt_var_q_limits, i, value)
        for (i, value) in enumerate(ql_default)]
    # ys: [inject (≥0) at U1, 0 at U2, 0 at U3, absorb (≤0) at U4]
    q_absorb, q_inject = ql[1], ql[2]
    ys = [q_inject, 0.0, 0.0, q_absorb]
    quantity, averaged = _split_voltage_reference(spec.voltage_reference)
    return _curve_from_points(bps, ys, bps_default, relu_eps,
                              :VAR_MAX, quantity, averaged;
                              si_knots=bps_si, scale=Uscale)
end

"""
    _resolve_volt_watt(vw, Uscale, relu_eps) -> DroopCurve | nothing

Build the active-power cap curve P/P_base = f(U) from a `volt_watt` sub-object.
Supports VA_FRACTION p_unit with p_ref ∈ {S_MAX, P_MAX, P_AVAILABLE}; other
variants warn and skip.
"""
function _resolve_volt_watt(vw, Uscale::Float64, relu_eps::Float64;
                            coefficient=nothing, profile_id="")
    spec, reason = BMOPFTools._volt_watt_spec(vw)
    if spec === nothing
        reason === :shape  && @warn "volt_watt needs 2 breakpoints and 2 p_limits — skipping"
        reason === :p_unit && @warn "volt_watt p_unit ≠ VA_FRACTION not yet supported — skipping"
        reason === :p_ref  && @warn "volt_watt p_ref '$(get(vw, "p_ref", "S_MAX"))' not supported — skipping"
        return nothing
    end
    bps_si = spec.breakpoints; pl_default = spec.p_limits
    bps_default = bps_si ./ Uscale
    bps = coefficient === nothing ? bps_default : Any[
        coefficient(:controller, :control_profile, profile_id,
                    :volt_watt_breakpoints, i, value)
        for (i, value) in enumerate(bps_default)]
    pl = coefficient === nothing ? pl_default : Any[
        coefficient(:controller, :control_profile, profile_id,
                    :volt_watt_p_limits, i, value)
        for (i, value) in enumerate(pl_default)]
    # ys: [p_high at U5, p_low at U6]  (p_limits given as [p_low, p_high])
    p_low, p_high = pl[1], pl[2]
    ys = [p_high, p_low]
    quantity, averaged = _split_voltage_reference(spec.voltage_reference)
    return _curve_from_points(bps, ys, bps_default, relu_eps,
                              spec.ref, quantity, averaged;
                              si_knots=bps_si, scale=Uscale)
end

# Per-phase normalization base for a resolved curve, in model units.
_droop_base(c::DroopCurve, idx::Int, smax, p_max, p_avail_per) =
    BMOPFTools._ibr_droop_base(c.ref, idx, smax, p_max, p_avail_per)

_same_working_voltage_base(a::Float64, b::Float64) =
    isapprox(a, b; rtol=1e-12, atol=0.0)

"""
    _add_ibr_constraints!(ctx, kcl_r, kcl_i; parameterized_profiles, coefficient)

Add P/Q power constraints and KCL contributions for all IBR objects.

For each phase k the bilinear power equations are formed from the voltage
difference (dvr, dvi) appropriate to the inverter topology and the IBR
current variables (cri, cii):

    P_k = dvr·cri[k] + dvi·cii[k]
    Q_k = dvi·cri[k] − dvr·cii[k]

Constraints applied per phase:
- `p_min[k] ≤ P_k`; the available-power box `P_k ≤ p_max[k]` always applies, and a
  `volt_watt` profile adds the curtailment cap `P_k ≤ p_base · f^VW(|U_k|)` on top,
  so the effective upper bound is the tighter of the two.
- `P_k² + Q_k² ≤ s_max[k]²`  (apparent-power circle)
- `cri[k]² + cii[k]² ≤ i_max[k]²`  (optional converter current-magnitude limit;
  only stamped when `i_max` is present, so `Q_k` rolls off ≈ linearly with voltage
  rather than staying flat at `s_max`)
- Reactive bounds `q_min[k] ≤ Q_k ≤ q_max[k]` apply whenever declared.
- Reactive control additionally imposes constant-PF `pf·Q_k + sqrt(1-pf²)·P_k = 0`, or —
  under a `volt_var` profile — the droop equality `Q_k = q_base · f^VV(|U_k|)`,
  otherwise Q remains dispatchable within its declared limits.

Volt-var/Volt-watt droop is applied for SINGLE_PHASE and FOUR_LEG IBRs only;
for THREE_LEG (delta) there are too few degrees of freedom for a per-phase droop,
so a profile is ignored (box bounds retained) with a warning.
"""
function _add_ibr_constraints!(ctx, kcl_r, kcl_i;
                               parameterized_profiles::Set{String}=Set{String}(),
                               coefficient=nothing)
    model = ctx.model
    net = ctx.net
    vars = ctx.vars
    bases = ctx.bases
    relu_eps = ctx.relu_eps
    relu_ops = ctx.relu_ops
    softplus = ctx.softplus
    vr  = vars[:vr];  vi  = vars[:vi]
    cri = vars[:cri]; cii = vars[:cii]
    minimum_pf, _ = BMOPFTools._power_factor_config_check!(net, BMOPFTools.Finding[]; strict=true)
    profiles = get(net, "control_profile", Dict())
    nlabels = BMOPFTools._neutral_labels(net)
    curve_cache = Dict{Tuple{String,Float64},Tuple{Any,Any}}()
    parameterized_profile_scale = Dict{String,Float64}()

    for (inv_id, inv) in get(net, "ibr", Dict())
        inv isa Dict || continue
        bus   = get(inv, "bus", "")
        tm    = Vector{String}(get(inv, "terminal_map", String[]))
        topo  = get(inv, "topology", "FOUR_LEG")
        smax  = Float64.(get(inv, "s_max",  Float64[]))
        imax  = Float64.(get(inv, "i_max",  Float64[]))
        p_min = Float64.(get(inv, "p_min",  Float64[]))
        p_max = Float64.(get(inv, "p_max",  Float64[]))
        q_min = Float64.(get(inv, "q_min",  Float64[]))
        q_max = Float64.(get(inv, "q_max",  Float64[]))
        # A supplied P/Q bound vector has one entry per coil. A shorter one
        # would leave the remaining coils as free, unbounded injections.
        let ncoils = _ibr_coil_count(inv, nlabels)
            for (field, values) in (("p_min", p_min), ("p_max", p_max),
                                    ("q_min", q_min), ("q_max", q_max))
                (isempty(values) || length(values) == ncoils) || throw(ArgumentError(
                    "IBR '$inv_id': $field has $(length(values)) entries but the " *
                    "device has $ncoils coil(s); supply one entry per coil."))
            end
        end
        p_min_model = coefficient === nothing ? p_min : Any[
            coefficient(:limit, :ibr, inv_id, :p_min, i, value)
            for (i, value) in enumerate(p_min)]
        p_max_model = coefficient === nothing ? p_max : Any[
            coefficient(:availability, :ibr, inv_id, :p_max, i, value)
            for (i, value) in enumerate(p_max)]
        q_min_model = coefficient === nothing ? q_min : Any[
            coefficient(:limit, :ibr, inv_id, :q_min, i, value)
            for (i, value) in enumerate(q_min)]
        q_max_model = coefficient === nothing ? q_max : Any[
            coefficient(:limit, :ibr, inv_id, :q_max, i, value)
            for (i, value) in enumerate(q_max)]

        # Control objects after precedence (constant power factor over droop,
        # no droop on THREE_LEG): the shared reading of the record.
        laws   = BMOPFTools._ibr_active_laws(inv, profiles)
        pf_val = laws.constant_pf
        vv_obj = laws.volt_var
        vw_obj = laws.volt_watt
        cp_id  = get(inv, "control_profile", nothing)
        # Only reactive power priority is modeled (a reactive law keeps Q and
        # the rating reduces P); a declared ACTIVE priority is refused rather
        # than silently modeled as reactive.
        cp_id isa AbstractString &&
            BMOPFTools._control_priority(get(profiles, cp_id, nothing)) === :ACTIVE &&
            throw(ArgumentError("IBR '$inv_id': control_profile '$cp_id' declares " *
                "priority = \"ACTIVE\", which is not modeled (only reactive power " *
                "priority is); see E.INT.IBR_PRIORITY_UNSUPPORTED."))
        laws.dropped === :three_leg &&
            @warn "IBR '$inv_id': Volt-var/Volt-watt not supported for THREE_LEG — using box bounds."
        laws.dropped === :constant_pf &&
            @warn "IBR '$inv_id': control_profile has both power_factor and Volt-var/Volt-watt — using power_factor."

        # Voltage scale for SI→model-unit conversion of breakpoints.
        Uscale = bases === nothing ? 1.0 : Float64(get(bases.v_base, bus, 1.0))

        # Resolve droop curves (only for the supported topologies).
        vv = nothing
        vw = nothing
        if vv_obj !== nothing || vw_obj !== nothing
            begin
                profile_id = string(cp_id)
                if profile_id in parameterized_profiles &&
                   haskey(parameterized_profile_scale, profile_id)
                    established_scale = parameterized_profile_scale[profile_id]
                    _same_working_voltage_base(established_scale, Uscale) ||
                        throw(ArgumentError(
                        "parameterized control profile '$profile_id' is shared " *
                        "across different voltage bases; one profile-scoped " *
                        "working-unit coefficient cannot represent both bases"))
                    # Canonicalize arithmetic-equivalent bases so the shared
                    # provider is resolved once under one cache key.
                    Uscale = established_scale
                end
                profile_id in parameterized_profiles &&
                    (parameterized_profile_scale[profile_id] = Uscale)
                cache_key = (profile_id, Uscale)
                if !haskey(curve_cache, cache_key)
                    resolved_vv = _resolve_volt_var(vv_obj, Uscale, relu_eps;
                        coefficient, profile_id=profile_id)
                    resolved_vw = _resolve_volt_watt(vw_obj, Uscale, relu_eps;
                        coefficient, profile_id=profile_id)
                    _enforce_curve_order!(model, resolved_vv, cp_id, :volt_var; mode=softplus)
                    _enforce_curve_order!(model, resolved_vw, cp_id, :volt_watt; mode=softplus)
                    curve_cache[cache_key] = (resolved_vv, resolved_vw)
                end
                vv, vw = curve_cache[cache_key]
            end
        end

        # Per-coil available active power (model units) for p_ref=P_AVAILABLE,
        # split by the one rule shared with augmentation and solution_check.
        # Divide over COILS, not phase terminals: a two-terminal SINGLE_PHASE
        # unit is one coil even when both terminals are phases.
        p_avail_per = BMOPFTools._ibr_p_avail_per_coil(inv, _ibr_coil_count(inv, nlabels)) ./
            (bases === nothing ? 1.0 : _ac_power_base(bases, bus))

        policy = get(minimum_pf, inv_id, nothing)
        min_pf = policy === nothing ? nothing : policy.pf_min
        pf_coeffs = pf_val === nothing ? nothing :
            (abs(pf_val), BMOPFTools._pf_law_coefficients(pf_val)[2])
        # Use bounded coefficients: acos rounds tiny PF to pi/2 and its
        # tangent cannot represent the requested ratio accurately.
        pf_sign  = pf_val !== nothing ? sign(pf_val) : 0.0

        # Aggregation across phases is normally taken from each curve's
        # `voltage_reference` (the _AVERAGED suffix). The legacy IBR-level
        # `voltage_aggregation` field, when explicitly present, overrides it (PER_PHASE /
        # AVERAGE) for backward compatibility. `override_avg === nothing` means
        # "defer to the curve".
        has_vref_field = haskey(inv, "voltage_aggregation")
        volt_ref    = uppercase(String(get(inv, "voltage_aggregation", "PER_PHASE")))
        avg_ref     = volt_ref == "AVERAGE"
        override_avg = has_vref_field ? avg_ref : nothing

        # Shared-DC-link coupling: collect each phase's active-power expression
        # so the net active power can be bounded by [p_dc_min, p_dc_max] after the
        # per-phase constraints are stamped (Heidari & Geth 2024; Deakin, Heidari
        # & Deng 2025). Only assembled when the IBR declares dc_link_coupled.
        dc_mode    = BMOPFTools._ibr_dc_mode(inv)
        dc_coupled = dc_mode.kind === :isolated
        has_dc_bus = dc_mode.kind === :bus
        collect_p  = dc_coupled || has_dc_bus
        p_exprs    = JuMP.QuadExpr[]

        if topo == "SINGLE_PHASE"
            # Skipping the device would leave its current variables free and
            # outside KCL: the unit would vanish from the network silently.
            length(tm) >= 2 || throw(ArgumentError(
                "IBR '$inv_id': SINGLE_PHASE needs two terminals."))
            t_ph  = tm[1]
            t_ref = tm[2]
            dvr = @expression(model, vr[(bus, t_ph)] - vr[(bus, t_ref)])
            dvi = @expression(model, vi[(bus, t_ph)] - vi[(bus, t_ref)])

            p_expr = @expression(model, dvr*cri[(inv_id,1)] + dvi*cii[(inv_id,1)])
            q_expr = @expression(model, dvi*cri[(inv_id,1)] - dvr*cii[(inv_id,1)])
            collect_p && push!(p_exprs, p_expr)

            let (pt, qt) = _ibr_phase_target(1, p_min, p_max, q_min, q_max, smax, pf_coeffs, pf_sign)
                _warmstart_ibr_current!(cri[(inv_id,1)], cii[(inv_id,1)], dvr, dvi, pt, qt)
            end

            # Per-conductor i_max: a single-phase IBR has ONE current (phase and
            # return carry the same magnitude), so stamp one circle at the tighter
            # of the (≤2) entries — never constrain the same variable twice.
            if !isempty(imax)
                ilim_sp = minimum(imax)
                _register_semantic_constraint!(ctx, :ibr_current_thermal,
                    (String(inv_id), 1),
                    _soc_norm!(model, cri[(inv_id,1)], cii[(inv_id,1)], ilim_sp))
            end

            avg_ref && @warn "IBR '$inv_id': voltage_aggregation=AVERAGE has no effect for SINGLE_PHASE — using per-phase magnitude."
            # PG monitors |V_φ|; PN/PP both monitor the terminal-pair difference
            # |V_φ − V_ref| (ref = tm[2], a neutral for PN-wired or the second
            # phase for PP-wired units). Aggregation is moot for one phase.
            key_pg = BMOPFTools.opf_ibr_voltage_magnitude_key(inv_id, 1;
                reference=:single_pg, controller=:single)
            key_diff = BMOPFTools.opf_ibr_voltage_magnitude_key(inv_id, 1;
                reference=:single_diff, controller=:single)
            magnitude_variable(reference, dvr_value, dvi_value) = umag_var(
                model, dvr_value, dvi_value;
                on_definition=cref -> _register_semantic_constraint!(ctx,
                    :ibr_voltage_magnitude_definition,
                    (String(inv_id), reference, 1), cref),
                on_lower_bound=cref -> _register_semantic_constraint!(ctx,
                    :ibr_voltage_magnitude_lower_bound,
                    (String(inv_id), reference, 1), cref))
            # Each magnitude is built only when a curve monitors it: an unused
            # one would add a variable and a quadratic equality that nothing
            # reads (the FOUR_LEG branch builds its magnitudes the same way).
            monitors(pg) = any(c -> c !== nothing && (c.quantity == :PG) == pg, (vv, vw))
            U_pg = monitors(true) ? magnitude_variable(:single_pg,
                vr[(bus, t_ph)], vi[(bus, t_ph)]) : nothing
            U_diff = monitors(false) ? magnitude_variable(:single_diff, dvr, dvi) : nothing
            U_pg === nothing || BMOPFTools.register_opf_object!(ctx, key_pg, U_pg)
            U_diff === nothing || BMOPFTools.register_opf_object!(ctx, key_diff, U_diff)
            single_U(c) = c === nothing ? nothing : (c.quantity == :PG ? U_pg : U_diff)
            single_window(c) = c === nothing || !_needs_droop_window(ctx) ? nothing :
                _monitored_window(ctx, bus, t_ph, c.quantity == :PG ? nothing : t_ref)
            _apply_ibr_phase!(ctx, inv_id, 1, p_expr, q_expr, single_U(vv), single_U(vw),
                p_min_model, p_max_model, q_min_model, q_max_model,
                smax, pf_coeffs, pf_sign, min_pf,
                vv, vw, p_avail_per, relu_ops, softplus;
                vv_window=single_window(vv), vw_window=single_window(vw))

            _record_port!(ctx, :ibr, inv_id, 1, bus, t_ph, t_ref, cri[(inv_id,1)], cii[(inv_id,1)], -1)
            _kcl_add!(kcl_r, kcl_i, bus, t_ph,   cri[(inv_id,1)],  cii[(inv_id,1)])
            _kcl_add!(kcl_r, kcl_i, bus, t_ref,  -cri[(inv_id,1)], -cii[(inv_id,1)])

        elseif topo == "FOUR_LEG"
            ph_pos    = _phase_positions(tm, nlabels)
            n_pos_idx = _neutral_pos(tm, nlabels)
            t_n       = n_pos_idx !== nothing ? tm[n_pos_idx] : nothing
            ph_terms  = [tm[ph] for ph in ph_pos]

            # First pass: build the per-phase power voltage differences (phase-to-
            # neutral, the inverter's own terminal pair), P/Q expressions, KCL.
            phase = NamedTuple[]
            for (idx, ph) in enumerate(ph_pos)
                t_ph = tm[ph]
                dvr  = t_n !== nothing ?
                       @expression(model, vr[(bus,t_ph)] - vr[(bus,t_n)]) :
                       vr[(bus, t_ph)]
                dvi  = t_n !== nothing ?
                       @expression(model, vi[(bus,t_ph)] - vi[(bus,t_n)]) :
                       vi[(bus, t_ph)]

                p_expr = @expression(model, dvr*cri[(inv_id,idx)] + dvi*cii[(inv_id,idx)])
                q_expr = @expression(model, dvi*cri[(inv_id,idx)] - dvr*cii[(inv_id,idx)])

                pt, qt = _ibr_phase_target(idx, p_min, p_max, q_min, q_max, smax, pf_coeffs, pf_sign)
                _warmstart_ibr_current!(cri[(inv_id,idx)], cii[(inv_id,idx)], dvr, dvi, pt, qt)

                push!(phase, (idx=idx, p_expr=p_expr, q_expr=q_expr))
                collect_p && push!(p_exprs, p_expr)

                length(imax) >= idx && _register_semantic_constraint!(ctx,
                    :ibr_current_thermal, (String(inv_id), idx),
                    _soc_norm!(model, cri[(inv_id,idx)], cii[(inv_id,idx)], imax[idx]))

                _record_port!(ctx, :ibr, inv_id, idx, bus, t_ph, t_n, cri[(inv_id,idx)], cii[(inv_id,idx)], -1)
                _kcl_add!(kcl_r, kcl_i, bus, t_ph,  cri[(inv_id,idx)],  cii[(inv_id,idx)])
                t_n !== nothing &&
                    _kcl_add!(kcl_r, kcl_i, bus, t_n, -cri[(inv_id,idx)], -cii[(inv_id,idx)])
            end

            # Neutral-conductor current limit: when i_max carries one extra
            # (per-conductor) entry beyond the phases, cap the neutral return
            # current = −Σ phase currents.
            n_ph = length(ph_pos)
            if t_n !== nothing && length(imax) == n_ph + 1
                neutral_limit = _neutral_current_limit!(model,
                    [cri[(inv_id,idx)] for idx in 1:n_ph],
                    [cii[(inv_id,idx)] for idx in 1:n_ph], imax[n_ph + 1])
                neutral_limit === nothing || _register_semantic_constraint!(ctx,
                    :ibr_neutral_current_thermal,
                    (String(inv_id), n_ph + 1), neutral_limit)
            end

            # Monitored droop voltages, per curve (quantity + aggregation from each
            # curve's voltage_reference; legacy voltage_aggregation overrides aggregation).
            U_vv = vv !== nothing ? _monitor_U(ctx, vr, vi, bus, ph_terms, t_n, vv, override_avg, inv_id, :volt_var) : nothing
            U_vw = vw !== nothing ? _monitor_U(ctx, vr, vi, bus, ph_terms, t_n, vw, override_avg, inv_id, :volt_watt) : nothing

            # Voltage windows of the monitored quantities (convex-hull encoding).
            function multi_windows(c)
                (c === nothing || !_needs_droop_window(ctx)) &&
                    return fill(nothing, length(ph_terms))
                averaged = override_avg === nothing ? c.averaged : override_avg
                quantity = c.quantity == :PN && t_n === nothing ? :PG :
                           c.quantity == :PP && length(ph_terms) < 2 ? :PG : c.quantity
                n_ph = length(ph_terms)
                w = [quantity == :PG ? _monitored_window(ctx, bus, t, nothing) :
                     quantity == :PN ? _monitored_window(ctx, bus, t, t_n) :
                     _monitored_window(ctx, bus, t, ph_terms[mod1(k + 1, n_ph)])
                     for (k, t) in enumerate(ph_terms)]
                return averaged ? fill(_averaged_window(w), length(w)) : w
            end
            W_vv = multi_windows(vv)
            W_vw = multi_windows(vw)

            # Second pass: stamp the per-phase constraints.
            for p in phase
                _apply_ibr_phase!(ctx, inv_id, p.idx, p.p_expr, p.q_expr,
                    U_vv === nothing ? nothing : U_vv[p.idx],
                    U_vw === nothing ? nothing : U_vw[p.idx],
                    p_min_model, p_max_model, q_min_model, q_max_model,
                    smax, pf_coeffs, pf_sign, min_pf,
                    vv, vw, p_avail_per, relu_ops, softplus;
                    vv_window=W_vv[p.idx], vw_window=W_vw[p.idx])
            end

        elseif topo == "THREE_LEG"
            # A two-terminal map is ONE line-to-line coil, as for generators and
            # loads; both conductor ratings then bound that one current.
            coil_pairs = BMOPFTools._three_leg_coil_pairs(length(tm))
            pair_map = length(tm) == 2
            for (k, (a, b)) in enumerate(coil_pairs)
                t_pos = tm[a]
                t_neg = tm[b]
                dvr = @expression(model, vr[(bus,t_pos)] - vr[(bus,t_neg)])
                dvi = @expression(model, vi[(bus,t_pos)] - vi[(bus,t_neg)])

                p_expr = @expression(model, dvr*cri[(inv_id,k)] + dvi*cii[(inv_id,k)])
                q_expr = @expression(model, dvi*cri[(inv_id,k)] - dvr*cii[(inv_id,k)])
                collect_p && push!(p_exprs, p_expr)

                let (pt, qt) = _ibr_phase_target(k, p_min, p_max, q_min, q_max, smax, pf_coeffs, pf_sign)
                    _warmstart_ibr_current!(cri[(inv_id,k)], cii[(inv_id,k)], dvr, dvi, pt, qt)
                end

                coil_ilim = pair_map ? (isempty(imax) ? nothing : minimum(imax)) :
                            (length(imax) >= k ? imax[k] : nothing)
                coil_ilim === nothing || _register_semantic_constraint!(ctx,
                    :ibr_current_thermal, (String(inv_id), k),
                    _soc_norm!(model, cri[(inv_id,k)], cii[(inv_id,k)], coil_ilim))

                # THREE_LEG never carries droop (vv = vw = nothing); U is unused.
                _apply_ibr_phase!(ctx, inv_id, k, p_expr, q_expr, nothing, nothing,
                    p_min_model, p_max_model, q_min_model, q_max_model,
                    smax, pf_coeffs, pf_sign, min_pf,
                    nothing, nothing, p_avail_per, relu_ops, softplus)

                _record_port!(ctx, :ibr, inv_id, k, bus, t_pos, t_neg, cri[(inv_id,k)], cii[(inv_id,k)], -1)
                _kcl_add!(kcl_r, kcl_i, bus, t_pos,  cri[(inv_id,k)],  cii[(inv_id,k)])
                _kcl_add!(kcl_r, kcl_i, bus, t_neg, -cri[(inv_id,k)], -cii[(inv_id,k)])
            end

        else
            throw(ArgumentError("IBR '$inv_id': unsupported topology '$topo' " *
                "(expected SINGLE_PHASE, FOUR_LEG, or THREE_LEG)."))
        end

        # DC-side active-power coupling of the per-phase active powers.
        if has_dc_bus && !isempty(p_exprs)
            # Shared DC bus: the converter's AC active power equals the power
            # drawn from the DC node (lossless), balanced against the other
            # converters/loads/sources through DC KCL. This forms a converter
            # station / back-to-back SOP / MVDC tie.
            p_ac = @expression(model, sum(p_exprs))
            # The same power as an affine sum of the per-phase auxiliaries,
            # which `_apply_ibr_phase!` tied to each phase's v·i. The smooth
            # droop row is written on it so it holds no product of variables.
            p_ac_aux = @expression(model, sum(BMOPFTools.opf_object(ctx,
                BMOPFTools.opf_ibr_power_key(string(inv_id), idx))
                for idx in eachindex(p_exprs)))
            _couple_converter_to_dc!(model, vars, inv_id, inv, p_ac, smax,
                                     p_min, p_max; p_ac_aux,
                                     relu_eps=relu_eps, relu_ops=relu_ops,
                                     softplus=softplus, net=net,
                                     constraint_context=ctx)
        elseif dc_coupled && !isempty(p_exprs)
            # Isolated DC link: bound the net (sum of per-phase) active power,
            # letting the converter circulate active power between phases.
            # p_dc_min/p_dc_max default to 0/0 for a STATCOM (pure circulation)
            # — see the augmentation pass and `add_statcom!`.
            p_net = @expression(model, sum(p_exprs))
            p_dc_min = dc_mode.p_min
            p_dc_max = dc_mode.p_max
            # The STATCOM default p_dc_min == p_dc_max == 0 is a balance, not a
            # range. `_box_constraints!` stamps it as ONE equality
            # (:ibr_dc_power_equality); two opposing inequalities would have no
            # interior and non-unique multipliers.
            #
            # When every coil's active power is itself pinned by a static
            # equality that already sums to the balance, the balance row would
            # be a linear combination of those rows — more equalities than
            # degrees of freedom. It is then implied and is not stamped.
            #
            # "Pinned" is read from the RESOLVED coefficients, never from the
            # input defaults: a coefficient provider can turn a bound into a
            # live parameter, and a bound that may move on a re-solve implies
            # nothing. Only plain numbers count.
            pins = [_static_pin(p_min_model, p_max_model, k) for k in eachindex(p_exprs)]
            implied = all(!isnothing, pins) && Float64(p_dc_min) == Float64(p_dc_max) &&
                      isapprox(sum(pins), Float64(p_dc_min);
                               atol=1e-12 * max(1.0, sum(abs, pins)))
            if !implied
                for (side, cref) in pairs(_box_constraints!(
                        model, p_net, Float64(p_dc_min), Float64(p_dc_max);
                        scale=_bound_row_scale(smax..., p_min..., p_max...)))
                    _register_semantic_constraint!(ctx,
                        Symbol(:ibr_dc_power_, side), String(inv_id), cref)
                end
            end
        end
    end
end

# The value a coil's power is pinned to by a STATIC box equality, or `nothing`.
# `lo`/`hi` are the resolved bound vectors: an entry that is a JuMP parameter or
# expression is live and may change on a re-solve, so it never counts as a pin.
function _static_pin(lo, hi, idx)
    (length(lo) >= idx && length(hi) >= idx) || return nothing
    a, b = lo[idx], hi[idx]
    (a isa Real && b isa Real && isfinite(a) && a == b) || return nothing
    return Float64(a)
end

# Stamp the per-phase active/reactive constraints and apparent-power circle for a
# single IBR phase `idx`, given the bilinear P/Q expressions and (optionally)
# resolved Volt-var (`vv`) / Volt-watt (`vw`) droop curves.
#
# `U` is the reference voltage-magnitude expression fed into the droop curves. The
# caller chooses it per the IBR's `voltage_aggregation` field: the per-phase magnitude
# √(dvr²+dvi²) for PER_PHASE, or the mean of the phase magnitudes for AVERAGE.
# ── Window compilation of droop curves (`droop_pruning = true`) ─────────────
#
# On the voltage window of its monitored quantity a droop curve may have knots
# that cannot bend it: a knot at or above the window's upper end contributes a
# zero hinge, a knot at or below its lower end an affine one (see
# `droop_window_restriction` and the page "Droop curves on the voltage
# window"). The builder then stamps only the knots inside the window and
# writes the others as their exact value on the window, under every encoding.
# That removes the smoothing error of the dropped knots; it adds none.
#
# A cap whose remaining knots are all concave (or that has none left) is the
# region under a concave function on the window: the builder writes it as the
# exact linear rows of its hull, the rows `:convex_hull` writes, with no hinge.
# An equality keeps its equality row; with no knot left that row is linear.
# (Hull rows are not used for an equality: covering the rounded base by an
# interval would turn it into a band a few ulps wide, which has no interior.)
#
# The window must hold at every feasible point, so it is read from the limit
# rows the OPF enforces (`_monitored_window`, already widened by one ulp), and
# pruning is off in a power flow. Each side is decided in exact arithmetic on
# the declared knots. A curve with live (parameterized) knots or ordinates is
# not pruned: an update could move a knot into the window.

_droop_pruning_active(ctx) = ctx.droop_pruning
_needs_droop_window(ctx) = ctx.droop_encoding === :convex_hull || _droop_pruning_active(ctx)

"""
    _droop_compile(ctx, c, window, law) -> NamedTuple | nothing

The window compilation of droop curve `c` (`law` `:cap` or `:equality`), or
`nothing` when pruning is off or does not apply: no window, or live curve data.
Returns `(; class, kept, below, above)`: `kept` are the curve's `(a, x̄)` hinges
inside the window, `below` those at or below it (an affine term `a·(U − x̄)` on
the window) and `above` those at or above it (zero on the window); `class` is
`:affine` (no hinge kept), `:convex` (a cap whose kept hinges are all concave,
`a < 0`) or `:nonconvex`.
"""
function _droop_compile(ctx, c::DroopCurve, window, law::Symbol)
    _droop_pruning_active(ctx) || return nothing
    window === nothing && return nothing
    (all(x -> x isa Real, c.knots) && all(y -> y isa Real, c.ordinates) &&
     all(t -> t[1] isa Real && t[2] isa Real, c.triples)) || return nothing
    Rq = Rational{BigInt}
    exact_knots = c.si_knots === nothing ? Rq.(Float64.(c.knots)) :
                  Rq.(c.si_knots) ./ Rq(c.scale)
    l, h = Rq(window[1]), Rq(window[2])
    kept = Tuple{Float64,Float64}[]; below = Tuple{Float64,Float64}[]
    above = Tuple{Float64,Float64}[]
    for (a, x̄) in c.triples
        i = findfirst(==(x̄), c.knots)
        i === nothing && return nothing          # not a declared knot: do not guess
        x = exact_knots[i]
        x <= l ? push!(below, (a, x̄)) : x >= h ? push!(above, (a, x̄)) : push!(kept, (a, x̄))
    end
    class = isempty(kept) ? :affine :
            law === :cap && all(t -> t[1] < 0, kept) ? :convex : :nonconvex
    return (class=class, kept=kept, below=below, above=above)
end

# The curve expression on the window: baseline plus the exact affine terms of
# the knots below the window, plus the encoded hinges of the kept knots.
function _compiled_curve_expr(op, U, base, c::DroopCurve, comp; cap=false, register=nothing)
    baseline = base * c.baseline
    for (a, x̄) in comp.below
        baseline = baseline + base * a * (U - x̄)
    end
    return curve_expr(op, U, baseline, [(base * a, x̄) for (a, x̄) in comp.kept];
                      cap=cap, register=register)
end

function _record_compilation_evidence!(ctx, inv_id, idx, controller, comp, as_rows::Bool)
    ev = get!(ctx.vars, :droop_compilation_evidence, Dict{Tuple{String,Int,Symbol},Any}())
    ev[(string(inv_id), idx, controller)] = (class=comp.class,
        kept=[x̄ for (_, x̄) in comp.kept],
        pruned=vcat([x̄ for (_, x̄) in comp.below], [x̄ for (_, x̄) in comp.above]),
        linear_rows=as_rows)
    return nothing
end

# The exact law on the window as `intercept + slope·U` (model units), for a
# curve with no knot strictly inside the window: the line through the exact
# curve values at the window ends, rounded to the nearest Float64.
function _window_line(c::DroopCurve, window, inv_id)
    Rq = Rational{BigInt}
    xs, ys = _declared_curve(c, inv_id, :volt_var)
    l, h = Rq(window[1]), Rq(window[2])
    yl, yh = _declared_value(xs, ys, l), _declared_value(xs, ys, h)
    slope = h > l ? (yh - yl) / (h - l) : zero(Rq)
    return (intercept=Float64(yl - slope * l), slope=Float64(slope))
end

# Provenance summary of the window compilation: how many laws were compiled,
# how many knots were kept and pruned, and how many caps became linear rows.
function _droop_compilation_summary(ctx)
    ev = get(ctx.vars, :droop_compilation_evidence, nothing)
    ev === nothing && return Dict{String,Any}("laws" => 0, "knots_kept" => 0,
        "knots_pruned" => 0, "laws_as_linear_rows" => 0)
    vals = collect(values(ev))
    return Dict{String,Any}(
        "laws" => length(vals),
        "knots_kept" => sum(length(v.kept) for v in vals; init=0),
        "knots_pruned" => sum(length(v.pruned) for v in vals; init=0),
        "laws_as_linear_rows" => count(v -> v.linear_rows, vals))
end

# ── Convex-hull droop encoding ─────────────────────────────────────────────
#
# Under `droop_encoding = :convex_hull` a droop law y = base·f(U) is relaxed to
# the convex hull of its graph over a voltage window [U_lo, U_hi]: rows
# y − α·U ≤ β (concave envelope) and, for an equality law, y − α·U ≥ β
# (convex envelope). The relaxation must CONTAIN the declared law exactly,
# because a valid lower bound on the relaxed OPF transfers to the original law
# only then. So:
# - the window holds at every feasible point: it is read only from limit rows
#   the OPF stamps on the same monitored quantity, and widened by one ulp
#   (the stored row is U² ≤ fl(hi²), so U can sit just outside [lo, hi]);
# - the vertices are computed in exact rationals from the declared data: the
#   SI breakpoints divided by the voltage scale, and the ordinates as given
#   (never re-evaluated from the floating-point hinge sum);
# - the rating base is covered by a ±2-ulp interval, so its own rounding into
#   model units cannot cut the curve;
# - each stored (α, β) is rounded outward against every vertex, and a row is
#   written as y − α·U ≤ β so that these are the stored coefficients.

# Window of the monitored magnitude |V_t − V_ref| (ref === nothing:
# phase-to-ground) implied by the bus limit rows, in model units, or nothing.
function _monitored_window(ctx, bus, t, ref)
    # The window is only as good as the rows behind it: a staged build may
    # skip the operational limits, and then no limit row bounds the voltage.
    BMOPFTools.opf_stage_completed(ctx, :operational_limits) || return nothing
    b = get(get(ctx.net, "bus", Dict()), bus, nothing)
    b isa AbstractDict || return nothing
    fixed(x) = (bus, x) in ctx.grounded || (bus, x) in _source_fixed_terminals(ctx.net)
    fixed(t) && return nothing
    # A phase-to-phase reference fixed by a ground or a source pins the pair.
    ref === nothing || ref == BMOPFTools._neutral_terminal(b) || !fixed(ref) || return nothing
    w = BMOPFTools._declared_droop_window(ctx.net, bus, t, ref)
    w === nothing && return nothing
    # The stored row is U² ≤ fl(hi²), so U can sit one ulp outside [lo, hi].
    lo = w[1] > 0 ? prevfloat(w[1]) : 0.0
    return (lo, nextfloat(w[2]))
end

# Window of an averaged magnitude: the mean of the phase windows, when all
# exist, widened by a relative 2⁻⁵⁰ to cover the rounded 1/n coefficients of
# the model's mean expression.
function _averaged_window(windows)
    any(isnothing, windows) && return nothing
    Rq = Rational{BigInt}
    n = length(windows)
    lo = sum(Rq(first(w)) for w in windows) / n * (1 - Rq(1, 2^50))
    hi = sum(Rq(last(w)) for w in windows) / n * (1 + Rq(1, 2^50))
    return (max(BMOPFTools._round_outward(lo, :lower), 0.0),
            BMOPFTools._round_outward(hi, :upper))
end

# The declared curve in exact model units: knots and ordinates as rationals.
function _declared_curve(c::DroopCurve, inv_id, controller)
    (all(x -> x isa Real, c.knots) && all(y -> y isa Real, c.ordinates)) ||
        throw(ArgumentError(
            "droop_encoding=:convex_hull needs numeric curve data; IBR " *
            "'$inv_id' has a parameterized $controller curve"))
    Rq = Rational{BigInt}
    xs = c.si_knots === nothing ? Rq.(Float64.(c.knots)) :
         Rq.(c.si_knots) ./ Rq(c.scale)
    return xs, Rq.(Float64.(c.ordinates))
end

# Linear interpolation of the clamped curve at a rational point, exactly.
function _declared_value(xs, ys, x)
    x <= xs[1] && return ys[1]
    x >= xs[end] && return ys[end]
    k = searchsortedlast(xs, x)
    return ys[k] + (ys[k+1] - ys[k]) * (x - xs[k]) / (xs[k+1] - xs[k])
end

# Rows (α, β) of the hull of {(U, b·f(U)) : U ∈ window, b in the base's ±2-ulp
# interval}, outward rounded. Without a window, the flat range bounds.
function _exact_hull_rows(c::DroopCurve, window, base, inv_id, controller)
    base isa Real || throw(ArgumentError(
        "droop_encoding=:convex_hull needs a numeric rating base; IBR '$inv_id' " *
        "has a parameterized $controller base"))
    Rq = Rational{BigInt}
    xs, ys = _declared_curve(c, inv_id, controller)
    b = Float64(base)
    return _hull_rows_exact(xs, ys, window,
        (Rq(prevfloat(prevfloat(b))), Rq(nextfloat(nextfloat(b)))), inv_id, controller)
end

# The hull rows of the exact curve (xs, ys) scaled by every b ∈ [bs[1], bs[2]]
# (bs === nothing: unscaled), over a window in the curve's input units.
function _hull_rows_exact(xs, ys, window, bs, inv_id, controller)
    Rq = Rational{BigInt}
    ymax(y) = bs === nothing ? y : max(y * bs[1], y * bs[2])
    ymin(y) = bs === nothing ? y : min(y * bs[1], y * bs[2])
    if window === nothing
        @warn "IBR '$inv_id': no voltage limit bounds the monitored voltage " *
              "of its $controller curve, so its convex hull is the curve's range " *
              "[$(Float64(minimum(ys))), $(Float64(maximum(ys)))]" *
              (bs === nothing ? "" : " of its base") * ". Declare the matching " *
              "voltage limits for a tighter relaxation."
        return (upper=[(0.0, BMOPFTools._round_outward(maximum(ymax, ys), :upper))],
                lower=[(0.0, BMOPFTools._round_outward(minimum(ymin, ys), :lower))])
    end
    l, h = Rq(window[1]), Rq(window[2])
    # Points: the window ends, the breakpoints inside, and any zero crossing
    # inside a segment (where max/min over the base interval switch branch, so
    # the scaled envelope is linear between consecutive points).
    us = Set{Rq}([l, h])
    for x in xs
        l < x < h && push!(us, x)
    end
    if bs !== nothing
        for k in 1:length(xs)-1
            if ys[k] * ys[k+1] < 0
                x0 = xs[k] - ys[k] * (xs[k+1] - xs[k]) / (ys[k+1] - ys[k])
                l < x0 < h && push!(us, x0)
            end
        end
    end
    us = sort!(collect(us))
    up = [(u, ymax(_declared_value(xs, ys, u))) for u in us]
    dn = [(u, ymin(_declared_value(xs, ys, u))) for u in us]
    rows = if length(us) == 1
        (upper=[(0.0, BMOPFTools._round_outward(up[1][2], :upper))],
         lower=[(0.0, BMOPFTools._round_outward(dn[1][2], :lower))])
    else
        (upper=BMOPFTools._outward_pieces(BMOPFTools._exact_hull_chain(up, :upper), :upper),
         lower=BMOPFTools._outward_pieces(BMOPFTools._exact_hull_chain(dn, :lower), :lower))
    end
    # The stored (rounded) rows must contain every vertex of the declared law
    # in the window; between consecutive points the envelopes are linear, so
    # that is containment of the whole graph.
    _assert_rows_contain(rows, up, dn, inv_id, controller)
    return rows
end

function _assert_rows_contain(rows, up, dn, inv_id, controller)
    Rq = Rational{BigInt}
    for (α, β) in rows.upper, (u, y) in up
        y - Rq(α) * u <= Rq(β) || error("internal: an upper hull row of IBR " *
            "'$inv_id' ($controller) excludes the declared vertex ($(Float64(u)), $(Float64(y)))")
    end
    for (α, β) in rows.lower, (u, y) in dn
        y - Rq(α) * u >= Rq(β) || error("internal: a lower hull row of IBR " *
            "'$inv_id' ($controller) excludes the declared vertex ($(Float64(u)), $(Float64(y)))")
    end
    return nothing
end

# Upper and lower envelopes that are the same single line (a window inside one
# affine segment): stamp one equality, since the two inequalities would be
# active together with dependent gradients and nonunique multipliers.
_hull_rows_coincide(rows) =
    length(rows.upper) == 1 && length(rows.lower) == 1 && rows.upper[1] == rows.lower[1]

# The variable the hull rows act on: the monitored magnitude itself, or, for an
# averaged input (an expression), one auxiliary variable defined by the model's
# own mean expression, so the stored rows carry exactly the rounded α.
function _hull_input!(ctx, inv_id, controller, U)
    U isa JuMP.VariableRef && return U
    cache = get!(ctx.extension_state, :BMOPFOpfExt_droop_hull_inputs, Dict{Any,Any}())
    get!(cache, (string(inv_id), controller, objectid(U))) do
        w = @variable(ctx.model, base_name = "u_hull_$(inv_id)_$(controller)")
        @constraint(ctx.model, w == U)
        w
    end
end

function _record_hull_evidence!(ctx, inv_id, idx, controller, curve, base, U, expr, window)
    _record_hull_evidence!(ctx, inv_id, idx, controller, Float64.(curve.knots),
                           Float64.(curve.ordinates), base, U, expr, window)
end

# Model keys for the exact encoding's hinges (`droop_encoding =
# :complementarity`), indexed (ibr, coil, k) with k the hinge's position in
# ascending knot order: the variable under `:ibr_volt_var_hinge` /
# `:ibr_volt_watt_hinge`, its pair under `:ibr_q_volt_var_hinge` /
# `:ibr_p_volt_watt_hinge`, and a Volt-watt epigraph row (a concave kink,
# no pair) under `:ibr_p_volt_watt_hinge_epigraph`.
function _hinge_registrar(ctx, inv_id, idx, controller::Symbol)
    vfam = controller === :volt_var ? :ibr_volt_var_hinge : :ibr_volt_watt_hinge
    cfam = controller === :volt_var ? :ibr_q_volt_var_hinge : :ibr_p_volt_watt_hinge
    return (k, t, cref, epigraph) -> begin
        index = (string(inv_id), idx, k)
        BMOPFTools.register_opf_object!(ctx, BMOPFTools.OpfModelKey(:variable, vfam, index), t)
        BMOPFTools.register_opf_object!(ctx, BMOPFTools.OpfModelKey(:constraint,
            epigraph ? Symbol(cfam, :_epigraph) : cfam, index), cref)
    end
end

# Exact-law evidence for `droop_encoding = :complementarity`: the declared
# curve (knots and ordinates, possibly live) to re-evaluate at the solution.
_record_exact_evidence!(ctx, inv_id, idx, controller, curve, base, U, expr) =
    _record_hull_evidence!(ctx, inv_id, idx, controller, Any[curve.knots...],
                           Any[curve.ordinates...], base, U, expr, nothing;
                           key=:droop_exact_evidence)

function _record_hull_evidence!(ctx, inv_id, idx, controller, xs::AbstractVector,
                                ys::AbstractVector, base, U, expr, window; dc_bus=nothing,
                                key::Symbol=:droop_hull_evidence)
    ev = get!(ctx.vars, key, Dict{Tuple{String,Int,Symbol},Any}())
    ev[(string(inv_id), idx, controller)] =
        (xs=xs, ys=ys, base=base, U=U, expr=expr, window=window, dc_bus=dc_bus)
    return nothing
end

function _apply_ibr_phase!(ctx, inv_id, idx, p_expr, q_expr, U_vv, U_vw,
                                p_min, p_max, q_min, q_max, smax, pf_coeffs, pf_sign, min_pf,
                                vv, vw, p_avail_per, relu_ops, softplus;
                                vv_window=nothing, vw_window=nothing)
    model = ctx.model
    register_constraint(family, cref) = BMOPFTools.register_opf_object!(ctx,
        BMOPFTools.OpfModelKey(:constraint, family, (string(inv_id), idx)), cref)
    # Register the native active/reactive power auxiliaries uniformly, even
    # when no apparent-power rating is declared. Consumers should not need a
    # separate s_max precondition just to access the IBR operating point.
    #
    # The smooth droop rows below are written on these auxiliaries, not on the
    # bilinear `p_expr`/`q_expr`. Inside a nonlinear row, JuMP passes a term
    # such as `-vr·ci` to MOI's ReverseAD as a three-factor product, and the
    # forward-over-reverse Hessian of a product with three or more factors
    # divides by each factor. When a coil's current is tiny but not exactly
    # zero (a unit with no available power in a flat curve region converges to
    # currents near 1e-46), that division cancels catastrophically and puts
    # entries near eps/|i| (about 1e30) on the Hessian diagonal, and Ipopt's
    # step computation fails. The quadratic link rows reach Ipopt with exact
    # second derivatives, so the nonlinear rows keep no product of variables.
    p_aux = @variable(model, base_name = "pi_$(inv_id)_$(idx)")
    q_aux = @variable(model, base_name = "qi_$(inv_id)_$(idx)")
    # Seed the auxiliaries only where a droop row is written on them: there a
    # start consistent with the bilinear expressions keeps MadNLP from stalling
    # (madnlp_engine_tests.jl). Elsewhere they start unset, as they did before
    # the rows moved onto them; seeding them sent the degenerate two-limit DC
    # reference case (dc_voltage_reference_tests.jl, #522) to Ipopt's
    # iteration limit.
    if vv !== nothing || vw !== nothing
        sv = v -> something(JuMP.start_value(v), 0.0)
        JuMP.set_start_value(p_aux, JuMP.value(sv, p_expr))
        JuMP.set_start_value(q_aux, JuMP.value(sv, q_expr))
    end
    BMOPFTools.register_opf_object!(ctx,
        BMOPFTools.opf_ibr_power_key(string(inv_id), idx), p_aux)
    BMOPFTools.register_opf_object!(ctx,
        BMOPFTools.opf_ibr_power_key(string(inv_id), idx; component = :reactive), q_aux)
    register_constraint(:ibr_power_link_p, @constraint(model, p_aux == p_expr))
    register_constraint(:ibr_power_link_q, @constraint(model, q_aux == q_expr))
    # P box bounds (:ibr_p_lower/:ibr_p_upper, or :ibr_p_equality when a static
    # p_min equals p_max). The available-power bound `p_max` always applies — you
    # cannot generate more active power than is available, regardless of any
    # curtailment curve. A Volt-watt profile adds a voltage-dependent curtailment
    # cap on top, so the effective bound is the tighter of the two
    # (P ≤ min(p_max, p_base·f^VW)). (When p_ref=P_MAX the cap is already ≤ p_max
    # and binds first; when p_ref=S_MAX the cap is a fraction of rated and p_max
    # is what enforces availability.)
    # One row scale for the coil's P and Q bound rows: its largest static
    # power rating (see `_box_constraints!`).
    power_scale = _bound_row_scale(
        (length(v) >= idx ? v[idx] : nothing for v in (p_min, p_max, q_min, q_max, smax))...,
        (p_avail_per !== nothing && length(p_avail_per) >= idx ? p_avail_per[idx] : nothing))
    for (side, cref) in pairs(_box_constraints!(model, p_expr,
            length(p_min) >= idx ? p_min[idx] : nothing,
            length(p_max) >= idx ? p_max[idx] : nothing; scale=power_scale))
        register_constraint(Symbol(:ibr_p_, side), cref)
    end
    if vw !== nothing && ctx.droop_encoding === :convex_hull
        # Hypograph hull: only the concave envelope is needed for a cap.
        base = _droop_base(vw, idx, smax, p_max, p_avail_per)
        rows = _exact_hull_rows(vw, vw_window, base, inv_id, :volt_watt)
        Uh = _hull_input!(ctx, inv_id, :volt_watt, U_vw)
        for (k, (α, β)) in enumerate(rows.upper)
            BMOPFTools.register_opf_object!(ctx, BMOPFTools.OpfModelKey(:constraint,
                :ibr_p_volt_watt_hull, (string(inv_id), idx, k)),
                @constraint(model, p_expr - α * Uh <= β))
        end
        _record_hull_evidence!(ctx, inv_id, idx, :volt_watt, vw, base, U_vw, p_expr, vw_window)
    elseif vw !== nothing
        base = _droop_base(vw, idx, smax, p_max, p_avail_per)
        comp = _droop_compile(ctx, vw, vw_window, :cap)
        # Retain live curve coefficients for auditable modeled-cap reporting.
        evidence = get!(ctx.vars, :volt_watt_evidence, Dict{Tuple{String,Int},Any}())
        rows_path = comp !== nothing && comp.class !== :nonconvex && base isa Real
        # Knots whose modeled term is their exact value on the window: the
        # pruned ones, or every knot when the cap is written as linear rows.
        exact_knots = comp === nothing ? Float64[] : rows_path ?
            [x̄ for (_, x̄) in vw.triples] :
            vcat([x̄ for (_, x̄) in comp.below], [x̄ for (_, x̄) in comp.above])
        evidence[(string(inv_id), idx)] = (curve=vw, base=base, mode=softplus,
                                           exact_knots=exact_knots)
        if rows_path
            # Concave on the window: its hull rows are the cap itself.
            rows = _exact_hull_rows(vw, vw_window, base, inv_id, :volt_watt)
            Uh = _hull_input!(ctx, inv_id, :volt_watt, U_vw)
            for (k, (α, β)) in enumerate(rows.upper)
                BMOPFTools.register_opf_object!(ctx, BMOPFTools.OpfModelKey(:constraint,
                    :ibr_p_volt_watt_window_row, (string(inv_id), idx, k)),
                    @constraint(model, p_aux - α * Uh <= β))
            end
            _record_compilation_evidence!(ctx, inv_id, idx, :volt_watt, comp, true)
            softplus === :complementarity &&
                _record_exact_evidence!(ctx, inv_id, idx, :volt_watt, vw, base, U_vw, p_expr)
        else
            hinges = comp === nothing ? vw.triples : comp.kept
            _check_hinge_width(softplus, hinges, vw.eps)
            op = isempty(hinges) ? nothing :
                 relu_operator_for!(relu_ops, model, vw.eps; mode=softplus)
            registrar = _hinge_registrar(ctx, inv_id, idx, :volt_watt)
            # A cap: under the exact encoding, concave kinks need no pair.
            cap_expr = comp === nothing ?
                curve_expr(op, U_vw, base * vw.baseline,
                           [(base*a, x̄) for (a, x̄) in vw.triples]; cap=true,
                           register=registrar) :
                _compiled_curve_expr(op, U_vw, base, vw, comp; cap=true, register=registrar)
            register_constraint(:ibr_p_volt_watt, @constraint(model, p_aux <= cap_expr))
            comp === nothing ||
                _record_compilation_evidence!(ctx, inv_id, idx, :volt_watt, comp, false)
            softplus === :complementarity &&
                _record_exact_evidence!(ctx, inv_id, idx, :volt_watt, vw, base, U_vw, p_expr)
        end
    end

    # Minimum PF is a separate operating envelope, composed with all controls.
    # Coefficients are bounded even for PF close to zero; P>=0 is explicit at unity.
    if min_pf !== nothing
        sine = sqrt((1-min_pf)*(1+min_pf))
        register_constraint(:ibr_minimum_pf_generation, @constraint(model, p_expr >= 0))
        if sine == 0
            # Unity minimum power factor: the wedge |Q| <= tan(phi)·P closes to
            # the half-line Q = 0. Stamp it as ONE equality; the two wedge rows
            # would read Q <= 0 and -Q <= 0, a pair with no interior and
            # non-unique multipliers. `min_pf` is static policy data.
            #
            # Another row may already say Q = 0 for this coil: a reactive box
            # pinned at zero (:ibr_q_equality) or a unity constant power
            # factor (:ibr_power_factor). A second identical equality would
            # leave the coil with more equalities than degrees of freedom, so
            # the envelope is then implied and is not stamped again.
            box_pins_zero = _static_pin(q_min, q_max, idx) == 0
            pf_pins_zero = pf_coeffs !== nothing && pf_coeffs[2] isa Real &&
                iszero(pf_coeffs[2])
            (box_pins_zero || pf_pins_zero) ||
                register_constraint(:ibr_minimum_pf_equality, @constraint(model, q_expr == 0))
        else
            register_constraint(:ibr_minimum_pf_upper, @constraint(model, min_pf*q_expr <= sine*p_expr))
            register_constraint(:ibr_minimum_pf_lower, @constraint(model, -min_pf*q_expr <= sine*p_expr))
        end
    end

    # Reactive capability remains hard under every control mode. Keep the live
    # coefficient expressions, and do not clip a controller to fit these bounds.
    # Equal static bounds become one :ibr_q_equality row, as for P.
    for (side, cref) in pairs(_box_constraints!(model, q_expr,
            length(q_min) >= idx ? q_min[idx] : nothing,
            length(q_max) >= idx ? q_max[idx] : nothing; scale=power_scale))
        register_constraint(Symbol(:ibr_q_, side), cref)
    end
    # Reactive control: constant-PF or Volt-var equality, in addition to capability.
    if pf_coeffs !== nothing
        # The constant-power-factor law is one linear relation between P and Q.
        # If static box equalities already fix what it relates, and the fixed
        # values satisfy it, the row is a combination of rows already present:
        # a coil pinned at Q = 0 under a unity power factor, or a coil with both
        # P and Q pinned on the power-factor line. Stamping it again would
        # leave more equalities than unknowns. Values that do NOT satisfy the
        # law keep the row, so the conflict stays visible.
        q_pin = _static_pin(q_min, q_max, idx)
        p_pin = _static_pin(p_min, p_max, idx)
        implied = q_pin !== nothing && if iszero(pf_coeffs[2])
            iszero(q_pin)
        else
            p_pin !== nothing && isapprox(
                pf_sign * pf_coeffs[1] * q_pin + pf_coeffs[2] * p_pin, 0.0;
                atol=1e-12 * max(1.0, abs(q_pin), abs(p_pin)))
        end
        implied || register_constraint(:ibr_power_factor, @constraint(model,
            pf_sign * pf_coeffs[1] * q_expr + pf_coeffs[2] * p_expr == 0))
    elseif vv !== nothing && ctx.droop_encoding === :convex_hull &&
           !all(t -> t[1] isa Real && iszero(t[1]), vv.triples)
        # Equality law relaxed to its hull: both envelopes.
        base = _droop_base(vv, idx, smax, p_max, p_avail_per)
        rows = _exact_hull_rows(vv, vv_window, base, inv_id, :volt_var)
        Uh = _hull_input!(ctx, inv_id, :volt_var, U_vv)
        if _hull_rows_coincide(rows)
            α, β = only(rows.upper)
            BMOPFTools.register_opf_object!(ctx, BMOPFTools.OpfModelKey(:constraint,
                :ibr_q_volt_var_hull_equality, (string(inv_id), idx, 1)),
                @constraint(model, q_expr - α * Uh == β))
            rows = (upper=Tuple{Float64,Float64}[], lower=Tuple{Float64,Float64}[])
        end
        for (k, (α, β)) in enumerate(rows.upper)
            BMOPFTools.register_opf_object!(ctx, BMOPFTools.OpfModelKey(:constraint,
                :ibr_q_volt_var_hull_upper, (string(inv_id), idx, k)),
                @constraint(model, q_expr - α * Uh <= β))
        end
        for (k, (α, β)) in enumerate(rows.lower)
            BMOPFTools.register_opf_object!(ctx, BMOPFTools.OpfModelKey(:constraint,
                :ibr_q_volt_var_hull_lower, (string(inv_id), idx, k)),
                @constraint(model, q_expr - α * Uh >= β))
        end
        _record_hull_evidence!(ctx, inv_id, idx, :volt_var, vv, base, U_vv, q_expr, vv_window)
    elseif vv !== nothing
        comp = _droop_compile(ctx, vv, vv_window, :equality)
        hinges = comp === nothing ? vv.triples : comp.kept
        _check_hinge_width(softplus, hinges, vv.eps)
        # A flat curve needs no hinge (and the hull encoding has no operator).
        op   = isempty(hinges) ? nothing :
               relu_operator_for!(relu_ops, model, vv.eps; mode=softplus)
        base = _droop_base(vv, idx, smax, p_max, p_avail_per)
        # A FLAT Volt-var curve (all slopes zero) is the constant equality
        # Q = base·baseline. When the reactive box already pins Q at that
        # value the law is implied; restating it would leave more equalities
        # than unknowns. Live curve coefficients are never treated as flat.
        flat = base isa Real && vv.baseline isa Real &&
               all(t -> t[1] isa Real && iszero(t[1]), vv.triples)
        flat_value = flat ? vv.baseline : nothing
        # With no knot left on the window, the law there is one line through
        # the exact curve values at the window ends. Written from those (not
        # from the sum of pruned hinges, whose slopes may cancel only up to
        # rounding), a curve that is constant on the window, such as a window
        # inside the deadband, is recognized as flat.
        line = comp !== nothing && isempty(comp.kept) && base isa Real ?
            _window_line(vv, vv_window, inv_id) : nothing
        if line !== nothing && iszero(line.slope)
            flat, flat_value = true, line.intercept
        end
        q_pin = _static_pin(q_min, q_max, idx)
        implied = flat && q_pin !== nothing && isapprox(q_pin, base * flat_value;
            atol=1e-12 * max(1.0, abs(q_pin)))
        # The law as written, for the result's `modeled_volt_var` record: the
        # hinges, their encoding, and the knots written as their exact value
        # on the window (pruned: below or above it). When the box implies a
        # flat law the record still holds it: Q = base·baseline either way.
        get!(ctx.vars, :volt_var_evidence, Dict{Tuple{String,Int},Any}())[(string(inv_id), idx)] =
            (curve=vv, base=base, mode=softplus,
             exact_knots=comp === nothing ? Float64[] :
                vcat([x̄ for (_, x̄) in comp.below], [x̄ for (_, x̄) in comp.above]))
        if !implied
            registrar = _hinge_registrar(ctx, inv_id, idx, :volt_var)
            law_expr = comp === nothing ?
                curve_expr(op, U_vv, base * vv.baseline,
                           [(base*a, x̄) for (a, x̄) in vv.triples]; register=registrar) :
                line !== nothing ?
                (iszero(line.slope) ? base * line.intercept :
                    base * line.intercept + base * line.slope * U_vv) :
                _compiled_curve_expr(op, U_vv, base, vv, comp; register=registrar)
            register_constraint(:ibr_q_volt_var, @constraint(model, q_aux == law_expr))
        end
        comp === nothing ||
            _record_compilation_evidence!(ctx, inv_id, idx, :volt_var, comp, false)
        softplus === :complementarity && !implied &&
            _record_exact_evidence!(ctx, inv_id, idx, :volt_var, vv, base, U_vv, q_expr)
    end

    # PF keeps the rating for droop normalization but omits this operational
    # capability constraint. OPF/feasibility OPF continue to enforce the circle.
    if ctx.manifest.problem != :power_flow && length(smax) >= idx
        register_constraint(:ibr_power_circle,
            _soc_norm!(model, p_aux, q_aux, smax[idx]))
    end
end
