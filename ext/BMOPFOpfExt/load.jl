# Load constraints — constant-power, ZIP, and exponential models, rectangular IVR.
#
# Current variables crd/cid are the TOTAL sub-load current (one per phase
# conductor for WYE/SINGLE_PHASE, one per element for DELTA; neutral excluded).
# KCL is therefore unchanged across all load models — only the power equation
# pinning crd/cid differs.
#
# Realized power per sub-load (bilinear in voltage drop Δv and current):
#   P = Δvr·crd + Δvi·cid
#   Q = Δvi·crd − Δvr·cid
#
# Remaining mixed/current/general exponential models introduce a squared-voltage-drop variable
#   W = Δvr² + Δvi²            (domain guard implied by physical bounds)
# and, only when a constant-current term is present, s = √W (s ≥ 0, s² = W).
# With a build context, s is the shared terminal-voltage magnitude of the coil
# (voltage_magnitude.jl), defined once as s² = |Δv|². A law with a
# constant-current part reaches W and s only when a bus voltage bound gives
# the coil a positive floor; without one it uses the log-magnitude variable
# below and shares nothing.
# The right-hand side is then:
#   ZIP:          P = p_nom·(αZ·W/Vnom² + αI·s/Vnom + αP)
#   exponential:  P = p_nom·(W/Vnom²)^(γP/2)
# Integer exponents γ ∈ {0,1,2} are routed to the constant-P/I/Z quadratic
# terms above so the formulation stays quadratic; only genuinely non-integer
# exponents emit the nonlinear power term.

# Remaining voltage-dependent laws use a strictly positive coil-voltage domain.
# A certified physical lower bound permits the sparse W/s formulation; otherwise
# a logarithmic magnitude lift represents the open domain without an epsilon.

# Only use bounds that were actually stamped, never merely present in net data
# (power-flow recipes may intentionally omit operational limits).
function _load_voltage_lower(ctx, vars, bus, positive, negative)
    vr, vi = vars[:vr], vars[:vi]
    fixed(t) = t === nothing || (JuMP.is_fixed(vr[(bus,t)]) && JuMP.is_fixed(vi[(bus,t)]))
    voltage(t) = t === nothing ? 0.0im : complex(JuMP.fix_value(vr[(bus,t)]), JuMP.fix_value(vi[(bus,t)]))
    if fixed(positive) && fixed(negative)
        return abs(voltage(positive) - voltage(negative))
    end
    ctx === nothing && return nothing
    b = ctx.net["bus"][bus]
    neutral = BMOPFTools._neutral_terminal(b)
    earth = BMOPFTools._earth_labels(ctx.net)
    phases = [t for t in b["terminal_names"] if t != neutral && !(t in earth)]
    function bound(family, index)
        key = BMOPFTools.OpfModelKey(:constraint, family, index)
        haskey(ctx.objects, key) || return nothing
        set = JuMP.constraint_object(ctx.objects[key]).set
        set isa MOI.GreaterThan || return nothing
        return isfinite(set.lower) && set.lower > 0 ? sqrt(set.lower) : nothing
    end
    for (p, n) in ((positive, negative), (negative, positive))
        k = findfirst(==(p), phases)
        k === nothing && continue
        if n === nothing || (fixed(n) && iszero(voltage(n)))
            lb = bound(:bus_voltage_lower, (bus, k))
            lb === nothing || return lb
        end
        if neutral !== nothing && n == neutral
            lb = bound(:bus_vpn_lower, (bus, k))
            lb === nothing || return lb
        end
    end
    pair = 0
    for i in 1:length(phases)-1, j in i+1:length(phases)
        pair += 1
        if (positive, negative) in ((phases[i], phases[j]), (phases[j], phases[i]))
            return bound(:bus_vpp_lower, (bus, pair))
        end
    end
    return nothing
end

# A zero-argument provider of the shared coil-voltage magnitude, or `nothing`
# without a build context (the load then builds its own `s`). Lazy: only a law
# with a constant-current part asks for it.
_load_magnitude(ctx, bus, t_pos, t_neg) = ctx === nothing ? nothing :
    () -> _terminal_voltage_magnitude!(ctx, bus, t_pos, t_neg)

# Nominal voltage for sub-load k (length-1 v_nom broadcasts to all sub-loads).
function _load_vnom_k(load, k::Int)
    v = get(load, "v_nom", nothing)
    v === nothing && error("Load model requires v_nom but none is present.")
    vv = v isa AbstractVector ? Float64.(v) : [Float64(v)]
    vnom = length(vv) == 1 ? vv[1] : vv[k]
    # Every voltage-dependent model divides by v_nom (or v_nom²), so a zero or
    # negative nominal voltage yields Inf/NaN coefficients with no well-posed
    # substitution — reject it rather than emit a poisoned model. (Constant-power
    # loads never reach this path.)
    isfinite(vnom) && vnom > 0.0 || error("Load model requires a finite, strictly positive v_nom " *
        "(got $vnom); a voltage-dependent load divides by v_nom, which is " *
        "undefined at zero. Set the sub-load's nominal voltage, or use " *
        "model=\"constant_power\".")
    return _check_square_scale(vnom, "Load nominal voltage")
end

# A structural impedance law remains an impedance law after a nominal-power
# parameter update, including through zero. Do not classify it from p0/q0's
# current numerical values or cancel a voltage factor in general P/Q equations.
function _pure_impedance_load(load, k)
    model = get(load, "model", "constant_power")
    model == "constant_impedance" && return true
    if model == "zip"
        p = _zip_coeffs(load, "alpha_z", "alpha_i", "alpha_p", k)
        q = _zip_coeffs(load, "beta_z", "beta_i", "beta_p", k)
        return iszero(p[2]) && iszero(p[3]) && iszero(q[2]) && iszero(q[3])
    end
    return model == "exponential" && _coeff_k(load, "gamma_p", k) == 2.0 &&
           _coeff_k(load, "gamma_q", k) == 2.0
end

# Scalar coefficient at sub-load k (length-1 broadcasts; absent → 0).
function _coeff_k(load, key::String, k::Int)
    c = get(load, key, nothing)
    c === nothing && return 0.0
    value = c isa AbstractVector ? Float64(length(c) == 1 ? c[1] : c[k]) : Float64(c)
    isfinite(value) || throw(ArgumentError("Load coefficient '$key' must be finite."))
    return value
end

# ZIP coefficients (Z, I, P) for one component family at sub-load k.
# If the family is entirely absent → constant power (0,0,1); otherwise missing
# members default to 0 (the validator warns if Z+I+P ≠ 1).
function _zip_coeffs(load, zkey, ikey, pkey, k::Int)
    if get(load, zkey, nothing) === nothing &&
       get(load, ikey, nothing) === nothing &&
       get(load, pkey, nothing) === nothing
        return (0.0, 0.0, 1.0)
    end
    (_coeff_k(load, zkey, k), _coeff_k(load, ikey, k), _coeff_k(load, pkey, k))
end

# Component right-hand-side as (const, W-coef, s-coef, nonlinear) terms.
# `nl` is `nothing` for the quadratic-representable cases, or `(base, γ)` for a
# genuinely non-integer exponential exponent.
function _component_terms(load, zkeys, gkey, base, Vnom::Float64, k::Int)
    model = get(load, "model", "constant_power")
    if model == "constant_impedance"
        return (cc = 0.0, cW = base / Vnom^2, cs = 0.0, nl = nothing)
    elseif model == "constant_current"
        return (cc = 0.0, cW = 0.0, cs = base / Vnom, nl = nothing)
    elseif model == "zip"
        (cz, ci, cp) = _zip_coeffs(load, zkeys[1], zkeys[2], zkeys[3], k)
        return (cc = base * cp, cW = base * cz / Vnom^2, cs = base * ci / Vnom, nl = nothing)
    else  # exponential
        γ = _coeff_k(load, gkey, k)
        γ == 0.0 && return (cc = base,            cW = 0.0,             cs = 0.0,            nl = nothing)
        γ == 2.0 && return (cc = 0.0,             cW = base / Vnom^2,   cs = 0.0,            nl = nothing)
        γ == 1.0 && return (cc = 0.0,             cW = 0.0,             cs = base / Vnom,    nl = nothing)
        return (cc = 0.0, cW = 0.0, cs = 0.0, nl = (base, γ))
    end
end

function _rhs_expr(model, t, W, s, Vnom::Float64)
    if t.nl !== nothing
        base, γ = t.nl
        return @expression(model, base * (W / Vnom^2)^(γ / 2))
    end
    e = @expression(model, t.cc + t.cW * W)
    t.cs != 0.0 && (e = @expression(model, e + t.cs * s))
    e
end

# Seed a power-injecting current pair from a target complex power and the
# already-seeded voltage start, I = conj(S/V). Without this the current starts at
# 0 and every power row starts violated by its full target. An existing start
# (for example one set by a caller or a previous solve) is kept, as is any
# target that is not a plain number (a parameter or expression coefficient).
function _seed_power_current!(cr, ci, dvr, dvi, p, q)
    (cr isa JuMP.VariableRef && ci isa JuMP.VariableRef) || return
    (p isa Real && q isa Real && isfinite(p) && isfinite(q)) || return
    (JuMP.start_value(cr) === nothing && JuMP.start_value(ci) === nothing) || return
    _warmstart_ibr_current!(cr, ci, dvr, dvi, Float64(p), Float64(q))
    return
end

# Pin one sub-load's realized power (P_tot, Q_tot) to its model.
function _add_subload_power!(model, load, lid, k, P_tot, Q_tot, p0, q0, dvr, dvi;
                             cr, ci, voltage_lower=nothing,
                             register_constraint=nothing,
                             register_variable=nothing,
                             magnitude=nothing)
    register(family, cref) = register_constraint === nothing ? cref :
        register_constraint(family, (string(lid), k), cref)
    if get(load, "model", "constant_power") == "constant_power"
        # Only constant-power loads are seeded: their power at the start point
        # is exactly (p0, q0). A voltage-dependent law seeded from nominal power
        # gave poor starts far from nominal voltage.
        _seed_power_current!(cr, ci, dvr, dvi, p0, q0)
        register(:load_power_real, @constraint(model, P_tot == p0))
        register(:load_power_imag, @constraint(model, Q_tot == q0))
        return
    end

    Vnom = _load_vnom_k(load, k)
    pt = _component_terms(load, ("alpha_z","alpha_i","alpha_p"), "gamma_p", p0, Vnom, k)
    qt = _component_terms(load, ("beta_z","beta_i","beta_p"),    "gamma_q", q0, Vnom, k)

    if _pure_impedance_load(load, k)
        # I = conj(S_nom)/V_nom² * ΔV, including the physical zero-voltage
        # boundary. Keep public current handles but replace bilinear power rows
        # and the W lift with current-law rows (affine for fixed coefficients).
        register(:load_impedance_current_real,
            @constraint(model, cr == pt.cW * dvr + qt.cW * dvi))
        register(:load_impedance_current_imag,
            @constraint(model, ci == pt.cW * dvi - qt.cW * dvr))
        return
    elseif pt.nl === nothing && qt.nl === nothing &&
           all(_is_structural_zero, (pt.cW, pt.cs, qt.cW, qt.cs))
        # A constant-P equivalent needs no W/s variables or artificial voltage
        # band. Symbolic nominal powers remain in the right-hand sides.
        register(:load_power_real, @constraint(model, P_tot == pt.cc))
        register(:load_power_imag, @constraint(model, Q_tot == qt.cc))
        return
    end

    voltage_lower == 0.0 && throw(ArgumentError(
        "Load '$lid' coil $k: this voltage-dependent law requires positive voltage; its terminals are fixed at equal voltages."))
    mag_start = _magnitude_start(dvr, dvi, Vnom)
    if voltage_lower === nothing || !isfinite(voltage_lower^2) || voltage_lower^2 == 0
        # ell = log(|ΔV|/Vnom). Every finite ell represents positive voltage;
        # unlike fractional powers of W, these expressions have no negative-base
        # evaluation domain. Extreme exponential trial values can still overflow.
        reference = _check_square_scale(mag_start, "Load '$lid' voltage start")
        log_start = log(reference) - log(Vnom)
        ell = @variable(model, base_name="log_v_$(lid)_$(k)", start=log_start)
        register_variable !== nothing &&
            register_variable(:load_log_voltage_magnitude, (string(lid), k), ell)
        register(:load_log_voltage_definition,
            @constraint(model, (dvr/reference)^2 + (dvi/reference)^2 == exp(2 * (ell - log_start))))
        rhs(t) = t.nl === nothing ?
            @expression(model, t.cc + t.cW * Vnom^2 * exp(2ell) + t.cs * Vnom * exp(ell)) :
            @expression(model, t.nl[1] * exp(t.nl[2] * ell))
        register(:load_power_real, @constraint(model, P_tot == rhs(pt)))
        register(:load_power_imag, @constraint(model, Q_tot == rhs(qt)))
        return
    end
    # Loosen the certified bound so this redundant domain guard stays inactive
    # at the physical boundary. It does not narrow the feasible voltage set.
    floor = voltage_lower / 2
    mag_start = max(mag_start, voltage_lower)
    W = @variable(model, base_name = "W_$(lid)_$(k)",
                  lower_bound = floor^2, start = mag_start^2)
    register_variable !== nothing &&
        register_variable(:load_voltage_squared, (string(lid), k), W)
    register(:load_voltage_squared_definition,
        @constraint(model, W == dvr^2 + dvi^2))
    register(:load_voltage_squared_lower_bound, JuMP.LowerBoundRef(W))

    s = nothing
    if (pt.cs != 0.0 || qt.cs != 0.0) && magnitude !== nothing
        # The coil-voltage magnitude is shared with every other part of the
        # model that reads the same terminal pair (see voltage_magnitude.jl):
        # its definition u² == |ΔV|² (= W) is registered once, under the bus
        # families. The floor stays a load row, although W ≥ floor² implies
        # it: `:load_voltage_magnitude_lower_bound` is a registered key of the
        # load, and a bound on the shared variable would belong to the bus.
        s = magnitude()
        # The shared variable starts at the magnitude of the voltage start;
        # keep the load's start at or above its floor, as W's start is.
        something(JuMP.start_value(s), 0.0) < mag_start &&
            JuMP.set_start_value(s, mag_start)
        register_variable !== nothing &&
            register_variable(:load_voltage_magnitude, (string(lid), k), s)
        register(:load_voltage_magnitude_lower_bound, @constraint(model, s >= floor))
    elseif pt.cs != 0.0 || qt.cs != 0.0
        s = @variable(model, base_name = "s_$(lid)_$(k)",
                      lower_bound = floor, start = mag_start)
        register_variable !== nothing &&
            register_variable(:load_voltage_magnitude, (string(lid), k), s)
        register(:load_voltage_magnitude_definition, @constraint(model, s^2 == W))
        register(:load_voltage_magnitude_lower_bound, JuMP.LowerBoundRef(s))
    end

    register(:load_power_real,
        @constraint(model, P_tot == _rhs_expr(model, pt, W, s, Vnom)))
    register(:load_power_imag,
        @constraint(model, Q_tot == _rhs_expr(model, qt, W, s, Vnom)))
end

"""
    _add_load_constraints!(model, net, vars, kcl_r, kcl_i)

Add load power-balance constraints (constant-power / ZIP / exponential) for all
loads and register load currents in the KCL accumulators. Both WYE/SINGLE_PHASE
and DELTA topologies are supported; the neutral return current flows through KCL
automatically and is not an independent variable.
"""
function _add_load_constraints!(model, net, vars, kcl_r, kcl_i;
                                coefficient=nothing,
                                constraint_context=nothing)
    vr = vars[:vr]; vi = vars[:vi]
    crd = vars[:crd]; cid = vars[:cid]
    nlabels = BMOPFTools._neutral_labels(net)
    register(family, index, cref) = _register_semantic_constraint!(
        constraint_context, family, index, cref)
    register_load_variable(family, index, variable) =
        constraint_context === nothing ? variable :
        BMOPFTools.register_opf_object!(constraint_context,
            BMOPFTools.OpfModelKey(:variable, family, index), variable)

    delta_roles = _delta_load_roles(net)
    for (lid, load) in _ordered(get(net, "load", Dict()))
        bus = get(load, "bus", "")
        tm  = Vector{String}(get(load, "terminal_map", String[]))
        cfg = get(load, "configuration", "WYE")
        delta_coils = cfg == "DELTA" ? BMOPFTools._delta_load_coils(load, net; id=lid, roles=delta_roles) : nothing
        p_nom = Float64.(get(load, "p_nom", Float64[]))
        q_nom = Float64.(get(load, "q_nom", Float64[]))

        load_model = get(load, "model", "constant_power")
        load_model in ("constant_power", "constant_impedance", "constant_current", "zip", "exponential") ||
            throw(ArgumentError("Load '$lid': unsupported model '$load_model'."))
        ncoils = cfg == "DELTA" ? length(delta_coils) :
                 cfg == "SINGLE_PHASE" && length(tm) == 2 ? 1 : length(_phase_positions(tm, nlabels))
        length(p_nom) == length(q_nom) == ncoils && ncoils > 0 ||
            throw(ArgumentError("Load '$lid': p_nom and q_nom must cover all $ncoils coils."))
        all(isfinite, p_nom) && all(isfinite, q_nom) ||
            throw(ArgumentError("Load '$lid': nominal powers must be finite."))

        if cfg == "SINGLE_PHASE" && length(tm) == 2
            # A single-phase load is ONE two-terminal element connected between
            # the two listed terminals — whether that is phase-to-neutral
            # (["a","n"]) or phase-to-phase (["a","b"], e.g. a 240 V load across
            # the two legs of a split-phase service). The generic WYE path below
            # would mis-read a phase-to-phase map as a phase-to-ground load on
            # the first terminal (and silently drop the second), so handle the
            # two-terminal case explicitly here.
            t_pos, t_neg = tm[1], tm[2]
            if length(p_nom) >= 1
                dvr = @expression(model, vr[(bus, t_pos)] - vr[(bus, t_neg)])
                dvi = @expression(model, vi[(bus, t_pos)] - vi[(bus, t_neg)])

                P_tot = @expression(model, dvr * crd[(lid,1)] + dvi * cid[(lid,1)])
                Q_tot = @expression(model, dvi * crd[(lid,1)] - dvr * cid[(lid,1)])
                p0 = coefficient === nothing ? p_nom[1] : coefficient(
                    :load, :load, lid, :p_nom, 1, p_nom[1])
                q0 = coefficient === nothing ? q_nom[1] : coefficient(
                    :load, :load, lid, :q_nom, 1, q_nom[1])
                _add_subload_power!(model, load, lid, 1, P_tot, Q_tot,
                                    p0, q0, dvr, dvi;
                                    cr=crd[(lid,1)], ci=cid[(lid,1)],
                                    voltage_lower=_load_voltage_lower(constraint_context, vars, bus, t_pos, t_neg),
                                    magnitude=_load_magnitude(constraint_context, bus, t_pos, t_neg),
                                    register_constraint=(family, index, cref) ->
                                        register(family, index, cref),
                                    register_variable=register_load_variable)

                _record_port!(constraint_context, :load, lid, 1, bus, t_pos, t_neg, crd[(lid,1)], cid[(lid,1)], 1)
                _kcl_add!(kcl_r, kcl_i, bus, t_pos, -crd[(lid,1)], -cid[(lid,1)])
                _kcl_add!(kcl_r, kcl_i, bus, t_neg,  crd[(lid,1)],  cid[(lid,1)])
            end

        elseif cfg in ("WYE", "SINGLE_PHASE")
            ph_pos = _phase_positions(tm, nlabels)
            n_pos_idx = _neutral_pos(tm, nlabels)
            t_n = n_pos_idx !== nothing ? tm[n_pos_idx] : nothing

            for (idx, ph) in enumerate(ph_pos)
                length(p_nom) >= idx || continue
                t_ph = tm[ph]
                vr_ph = vr[(bus, t_ph)]; vi_ph = vi[(bus, t_ph)]
                if t_n !== nothing
                    dvr = @expression(model, vr_ph - vr[(bus, t_n)])
                    dvi = @expression(model, vi_ph - vi[(bus, t_n)])
                else
                    dvr = vr_ph; dvi = vi_ph
                end

                P_tot = @expression(model, dvr * crd[(lid,idx)] + dvi * cid[(lid,idx)])
                Q_tot = @expression(model, dvi * crd[(lid,idx)] - dvr * cid[(lid,idx)])
                p0 = coefficient === nothing ? p_nom[idx] : coefficient(
                    :load, :load, lid, :p_nom, idx, p_nom[idx])
                q0 = coefficient === nothing ? q_nom[idx] : coefficient(
                    :load, :load, lid, :q_nom, idx, q_nom[idx])
                _add_subload_power!(model, load, lid, idx, P_tot, Q_tot,
                                    p0, q0, dvr, dvi;
                                    cr=crd[(lid,idx)], ci=cid[(lid,idx)],
                                    voltage_lower=_load_voltage_lower(constraint_context, vars, bus, t_ph, t_n),
                                    magnitude=_load_magnitude(constraint_context, bus, t_ph, t_n),
                                    register_constraint=(family, index, cref) ->
                                        register(family, index, cref),
                                    register_variable=register_load_variable)

                _record_port!(constraint_context, :load, lid, idx, bus, t_ph, t_n, crd[(lid,idx)], cid[(lid,idx)], 1)
                _kcl_add!(kcl_r, kcl_i, bus, t_ph, -crd[(lid,idx)], -cid[(lid,idx)])
                t_n !== nothing &&
                    _kcl_add!(kcl_r, kcl_i, bus, t_n, crd[(lid,idx)], cid[(lid,idx)])
            end

        elseif cfg == "DELTA"
            for (k, (t_pos, t_neg)) in enumerate(delta_coils)
                dvr = @expression(model, vr[(bus, t_pos)] - vr[(bus, t_neg)])
                dvi = @expression(model, vi[(bus, t_pos)] - vi[(bus, t_neg)])

                P_tot = @expression(model, dvr * crd[(lid,k)] + dvi * cid[(lid,k)])
                Q_tot = @expression(model, dvi * crd[(lid,k)] - dvr * cid[(lid,k)])
                p0 = coefficient === nothing ? p_nom[k] : coefficient(
                    :load, :load, lid, :p_nom, k, p_nom[k])
                q0 = coefficient === nothing ? q_nom[k] : coefficient(
                    :load, :load, lid, :q_nom, k, q_nom[k])
                _add_subload_power!(model, load, lid, k, P_tot, Q_tot,
                                    p0, q0, dvr, dvi;
                                    cr=crd[(lid,k)], ci=cid[(lid,k)],
                                    voltage_lower=_load_voltage_lower(constraint_context, vars, bus, t_pos, t_neg),
                                    magnitude=_load_magnitude(constraint_context, bus, t_pos, t_neg),
                                    register_constraint=(family, index, cref) ->
                                        register(family, index, cref),
                                    register_variable=register_load_variable)

                _record_port!(constraint_context, :load, lid, k, bus, t_pos, t_neg, crd[(lid,k)], cid[(lid,k)], 1)
                _kcl_add!(kcl_r, kcl_i, bus, t_pos, -crd[(lid,k)], -cid[(lid,k)])
                _kcl_add!(kcl_r, kcl_i, bus, t_neg,  crd[(lid,k)],  cid[(lid,k)])
            end
        else
            throw(ArgumentError("Load '$lid': unsupported configuration '$cfg'."))
        end
    end
end
