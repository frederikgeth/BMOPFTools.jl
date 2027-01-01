# Bus voltage bounds and KCL.
#
# KCL sign convention: positive current = flowing INTO the bus.
# Each component function receives the KCL expression dicts and adds its
# contribution. At the end, _add_kcl_constraints! enforces sum == 0 at every
# declared terminal, grounded ones included: a grounded terminal's voltage is
# fixed to 0 and its free ground-injection current (cr_gnd/ci_gnd) balances it.

# Validate that a per-phase (vpn) or per-pair (vpp) voltage bound is an array of
# the expected length. These bounds are strictly per-phase arrays — a scalar is
# rejected with a clear message, and so is an array that limits the grounded return.
function _check_per_phase_bound(val, n::Int, bid::AbstractString, field::AbstractString,
                                roles, bus)
    val === nothing && return
    (val isa AbstractVector && length(val) == n) && return
    problem = BMOPFTools._return_entry_problem(roles, bus, field)
    error("Bus '$bid': $field must be a per-phase array of length $n, got " *
          (val isa AbstractVector ? "length $(length(val))" : "a scalar") *
          (problem === nothing ? "" : ". " * problem))
end

"""
    _init_kcl(bus_terminals, grounded) -> (kcl_r, kcl_i)

Allocate zero JuMP AffExpr accumulators for every (bus, terminal), **including**
perfectly grounded terminals. A grounded terminal keeps its KCL equation; its
ground-injection current (`cr_gnd`/`ci_gnd`) is the free term that balances it.
This is what lets current actually flow into earth at a grounded terminal — the
return path for an earth-return circuit or a shunt-grounded neutral.
"""
function _init_kcl(bus_terminals, _grounded=nothing)
    kcl_r = Dict{Tuple{String,String}, JuMP.AffExpr}()
    kcl_i = Dict{Tuple{String,String}, JuMP.AffExpr}()
    for (bid, terminals) in bus_terminals
        for t in terminals
            kcl_r[(bid, t)] = JuMP.AffExpr(0.0)
            kcl_i[(bid, t)] = JuMP.AffExpr(0.0)
        end
    end
    kcl_r, kcl_i
end

# Entry `k` of a voltage limit array, or `nothing` where there is none or it means "no
# limit" (`-Inf` in a lower array, `Inf` in an upper one).
function _voltage_limit(bus, field, k)
    v = get(bus, field, nothing)
    v === nothing || BMOPFTools._is_unlimited_entry(field, v[k]) ? nothing : Float64(v[k])
end

"""
    _add_voltage_bounds!(model, net, bus_terminals, grounded, vars)

Add |v|² ∈ [v_min², v_max²] at every ungrounded phase terminal that has bounds.
Grounded terminals (fixed at 0) and source-fixed terminals are skipped, as are
neutral terminals (their voltage is determined by physics, not operational limits).
An entry that means "no limit" has no row (`_voltage_limit`).
"""
function _add_voltage_bounds!(model, net, bus_terminals, grounded, vars;
                              constraint_context=nothing)
    vr = vars[:vr]; vi = vars[:vi]
    roles = BMOPFTools._terminal_roles(net)
    register(family, index, cref) = _register_semantic_constraint!(
        constraint_context, family, index, cref)
    fixed = _source_fixed_terminals(net)

    for (bid, bus) in _ordered(get(net, "bus", Dict()))
        _validate_magnitude_fields(bus, "Bus '$bid'")
        v_min = get(bus, "v_min", nothing)
        v_max = get(bus, "v_max", nothing)
        (v_min === nothing && v_max === nothing) && continue

        # Phase terminals in declaration order (neutral excluded). v_min/v_max are
        # per-phase arrays indexed by this order, so the phase index k is kept
        # aligned to the array even when a phase is grounded/source-fixed (those
        # are skipped at apply-time but do not shift k).
        phase_terms = BMOPFTools._bound_vector_terminals(bus, roles)
        _check_per_phase_bound(v_min, length(phase_terms), bid, "v_min", roles, bus)
        _check_per_phase_bound(v_max, length(phase_terms), bid, "v_max", roles, bus)

        for (k, t) in enumerate(phase_terms)
            BMOPFTools._held_by_grounding(grounded, bid, t) && continue   # vr=vi=0 already fixed
            (bid, t) in fixed   && continue   # source-fixed, skip
            lb = _voltage_limit(bus, "v_min", k); ub = _voltage_limit(bus, "v_max", k)
            lb === nothing && ub === nothing && continue
            vr_t = vr[(bid, t)]; vi_t = vi[(bid, t)]
            v2 = @expression(model, vr_t^2 + vi_t^2)
            lb !== nothing && register(:bus_voltage_lower, (bid, k),
                @constraint(model, v2 >= lb^2))
            ub !== nothing && register(:bus_voltage_upper, (bid, k),
                @constraint(model, v2 <= ub^2))
        end
    end
end

"""
    _add_bus_limit_constraints!(model, net, bus_terminals, grounded, vars)

Enforce operational bus-level voltage limits (shared by OPF and feasibility OPF):

- Neutral voltage upper bound (`vn_max`, V): |v_n|² ≤ vn_max² when neutral is ungrounded.
- Phase-to-neutral voltage magnitude bounds (`vpn_min`, `vpn_max`): applied to each
  non-source phase terminal when a neutral exists.
- Phase-to-phase voltage magnitude bounds (`vpp_min`, `vpp_max`): applied to all
  unordered pairs of non-source phase terminals. A phase-to-neutral or
  phase-to-phase voltage whose two ends are both grounded is fixed at 0 V and has
  no row (`_held_by_grounding`); with one grounded end the limit can bind and is stamped.
  An entry of either that means "no limit" has no row (`_voltage_limit`).
- Intra-bus angle-difference bounds (`va_diff_min`, `va_diff_max`, radians): bilinear
  constraints enforcing the angle between every pair of ungrounded, non-source phase terminals.
"""
function _add_bus_limit_constraints!(model, net, bus_terminals, grounded, vars;
                                     constraint_context=nothing)
    vr    = vars[:vr]; vi = vars[:vi]
    fixed = _source_fixed_terminals(net)
    sequence_roles = BMOPFTools._terminal_roles(net)
    sequence_order = nothing        # traced once, when a bus has a limit that needs it
    register(family, index, cref) = _register_semantic_constraint!(
        constraint_context, family, index, cref)

    for (bid, bus) in _ordered(get(net, "bus", Dict()))
        _validate_magnitude_fields(bus, "Bus '$bid'")
        neutral = BMOPFTools._neutral_terminal(bus)

        # All phase terminals in declaration order (neutral excluded). The
        # per-phase (vpn) and per-pair (vpp/angle) bound arrays are indexed by
        # this *full* order to match the producer (src/augmentation/voltage_bounds.jl)
        # and the post-solve validator. An entry without a row (a voltage held by
        # the grounding or by a source) does NOT shift the index — collapsing onto the
        # filtered list would misalign every entry after the first such phase.
        phase_all  = BMOPFTools._bus_phase_terminals(sequence_roles, bus, neutral)
        n_phase    = length(phase_all)
        applicable(t) = !((bid, t) in grounded) && !((bid, t) in fixed)
        # Whether a limit on the voltage between `a` and `b` is stamped: not when
        # a source sets one of `set_by` or the grounding holds both ends.
        source_set(t) = (bid, t) in fixed && !((bid, t) in grounded)
        stamped(a, b; set_by=(a, b)) = !any(source_set, set_by) &&
            !BMOPFTools._held_by_grounding(grounded, bid, a, b)
        # |V_a − V_b|², without the terms of a grounded end (V = 0).
        function difference2(a, b)
            ends = [t for t in (a, b) if !((bid, t) in grounded)]
            if length(ends) == 1
                vr_t = vr[(bid, only(ends))]; vi_t = vi[(bid, only(ends))]
                return @expression(model, vr_t^2 + vi_t^2)
            end
            dvr = @expression(model, vr[(bid, a)] - vr[(bid, b)])
            dvi = @expression(model, vi[(bid, a)] - vi[(bid, b)])
            return @expression(model, dvr^2 + dvi^2)
        end

        # ── a. Neutral voltage upper bound ──────────────────────────────────
        vn_max = get(bus, "vn_max", nothing)
        if vn_max !== nothing && neutral !== nothing && !BMOPFTools._held_by_grounding(grounded, bid, neutral)
            vr_n = vr[(bid, neutral)]; vi_n = vi[(bid, neutral)]
            register(:bus_neutral_voltage_upper, (bid, neutral),
                _soc_norm!(model, vr_n, vi_n, Float64(vn_max)))
        end

        # ── b. Phase-to-neutral voltage magnitude bounds ─────────────────────
        # vpn_min/vpn_max are per-phase arrays, one element per phase terminal in
        # full terminal_names phase order.
        vpn_min = get(bus, "vpn_min", nothing)
        vpn_max = get(bus, "vpn_max", nothing)
        if neutral !== nothing && (vpn_min !== nothing || vpn_max !== nothing)
            _check_per_phase_bound(vpn_min, n_phase, bid, "vpn_min", sequence_roles, bus)
            _check_per_phase_bound(vpn_max, n_phase, bid, "vpn_max", sequence_roles, bus)
            for (k, t) in enumerate(phase_all)
                stamped(t, neutral; set_by=(t,)) || continue
                lb = _voltage_limit(bus, "vpn_min", k); ub = _voltage_limit(bus, "vpn_max", k)
                lb === nothing && ub === nothing && continue
                v2 = difference2(t, neutral)
                lb !== nothing && register(:bus_vpn_lower, (bid, k),
                    @constraint(model, v2 >= lb^2))
                ub !== nothing && register(:bus_vpn_upper, (bid, k),
                    @constraint(model, v2 <= ub^2))
            end
        end

        # ── c. Phase-to-phase voltage magnitude bounds ────────────────────────
        # vpp_min/vpp_max are per-pair arrays, one element per unordered phase
        # pair in (i<j) order over the *full* phase list. A pair without a row
        # still consumes its pair index.
        vpp_min = get(bus, "vpp_min", nothing)
        vpp_max = get(bus, "vpp_max", nothing)
        if (vpp_min !== nothing || vpp_max !== nothing) && n_phase >= 2
            n_pairs = n_phase * (n_phase - 1) ÷ 2
            _check_per_phase_bound(vpp_min, n_pairs, bid, "vpp_min", sequence_roles, bus)
            _check_per_phase_bound(vpp_max, n_pairs, bid, "vpp_max", sequence_roles, bus)
            pair_idx = 0
            for ki in 1:n_phase-1
                for kj in ki+1:n_phase
                    pair_idx += 1
                    tk = phase_all[ki]; tj = phase_all[kj]
                    stamped(tk, tj) || continue
                    lb = _voltage_limit(bus, "vpp_min", pair_idx); ub = _voltage_limit(bus, "vpp_max", pair_idx)
                    lb === nothing && ub === nothing && continue
                    v2 = difference2(tk, tj)
                    lb !== nothing && register(:bus_vpp_lower, (bid, pair_idx),
                        @constraint(model, v2 >= lb^2))
                    ub !== nothing && register(:bus_vpp_upper, (bid, pair_idx),
                        @constraint(model, v2 <= ub^2))
                end
            end
        end

        # ── d. Intra-bus angle difference ─────────────────────────────────────
        # va_diff_* are scalars bounding the angle difference of every applicable
        # phase pair, CENTERED on a nominal offset Δ = va_nom[j] − va_nom[k].
        # va_nom is an optional per-phase nominal-angle vector (radians) indexed
        # by the full phase_all order (like vpn/vpp); absent ⇒ offset 0,
        # which reduces exactly to the raw θ_j − θ_k bound (back-compatible).
        #
        # With z = conj(V_k)·V_j = c₀ + i·s₀, rotating by e^{−iΔ} gives
        #   c = c₀·cosΔ + s₀·sinΔ,   s = s₀·cosΔ − c₀·sinΔ,   s/c = tan(θ_j−θ_k−Δ).
        # The shared helper validates the centered domain and stamps scaled
        # bilinear rows; nominal centering alone does not enforce that domain.
        va_diff_min = get(bus, "va_diff_min", nothing)
        va_diff_max = get(bus, "va_diff_max", nothing)
        if (va_diff_min !== nothing || va_diff_max !== nothing) && n_phase >= 2
            lo, hi = _angle_window(va_diff_min, va_diff_max, "Bus '$bid'")
            va_nom = get(bus, "va_nom", nothing)
            if va_nom !== nothing
                (va_nom isa AbstractVector && length(va_nom) == n_phase &&
                 all(x -> x isa Real && isfinite(x) && isfinite(Float64(x)), va_nom)) ||
                    throw(ArgumentError("Bus '$bid': va_nom must contain $n_phase finite phase angles."))
            end
            nom(idx) = va_nom === nothing ? 0.0 : Float64(va_nom[idx])
            for ki in 1:n_phase-1
                for kj in ki+1:n_phase
                    tk = phase_all[ki]; tj = phase_all[kj]
                    (applicable(tk) && applicable(tj)) || continue
                    Δ = nom(kj) - nom(ki)
                    isfinite(Δ) || throw(ArgumentError("Bus '$bid': nominal angle offset is nonfinite."))
                    cosΔ = cos(Δ); sinΔ = sin(Δ)
                    s0 = @expression(model, vr[(bid,tk)]*vi[(bid,tj)] - vi[(bid,tk)]*vr[(bid,tj)])
                    c0 = @expression(model, vr[(bid,tk)]*vr[(bid,tj)] + vi[(bid,tk)]*vi[(bid,tj)])
                    s = @expression(model, s0*cosΔ - c0*sinΔ)
                    c = @expression(model, c0*cosΔ + s0*sinΔ)
                    for (suffix, cref) in pairs(_angle_window_constraints!(model, s, c, lo, hi))
                        register(Symbol(:bus_angle_, suffix), (bid, ki, kj), cref)
                    end
                end
            end
        end

        # ── e. Symmetrical-component voltage bounds (3-phase buses only) ────────
        # Fortescue transformation is linear in rectangular voltages; squared-magnitude
        # bounds are quadratic and compatible with Ipopt.
        # Phase-to-neutral voltages are used as inputs when a floating neutral exists;
        # phase-to-ground voltages are used otherwise (grounded or absent neutral).
        #
        # α = exp(j2π/3): Re(α)=-0.5, Im(α)=√3/2
        # V₁ = (Va + α·Vb + α²·Vc)/3   positive sequence
        # V₂ = (Va + α²·Vb + α·Vc)/3   negative sequence
        # V₀ = (Va + Vb + Vc)/3         zero sequence
        vpos_min  = get(bus, "vpos_min",  nothing)
        vpos_max  = get(bus, "vpos_max",  nothing)
        vneg_max  = get(bus, "vneg_max",  nothing)
        vzero_max = get(bus, "vzero_max", nothing)
        # Sequence components require the full set of three phase terminals
        # (the symmetrical-component transform is defined over all three phases),
        # so use phase_all — not a grounded/fixed-filtered subset.
        #
        # "The three phases" are the phase-role terminals: the neutral, any
        # declared protective-earth conductor and the grounded return `n_ref` are
        # not phases. Counting one of them would make a three-phase bus look
        # four-phase and silently drop the limit; preflight and the verifier use
        # the same selection.
        # Which of them is the second decides what is positive sequence. That comes
        # from the supply, not from the order of `terminal_names` (`_SequenceOrder`).
        seq_phases = BMOPFTools._sequence_phase_terminals(sequence_roles, bus)
        if length(seq_phases) == 3 &&
                (vpos_min !== nothing || vpos_max !== nothing ||
                 vneg_max !== nothing || vzero_max !== nothing ||
                 get(bus, "vuf_max", nothing) !== nothing)
            sequence_order === nothing && (sequence_order = BMOPFTools._SequenceOrder(net))
            seq_phases, _ = sequence_order(bid, seq_phases)
            # One shared definition of the Fortescue transform, so these bounds
            # and the sequence OBJECTIVE terms cannot drift apart. See
            # `_sequence_voltage_terms` in objectives.jl for the reference
            # convention (phase-to-neutral on a floating-neutral bus).
            seq = _sequence_voltage_terms(model, vr, vi, bid, seq_phases,
                BMOPFTools._declared_bus_neutral(sequence_roles, bus), grounded)

            if vpos_min !== nothing || vpos_max !== nothing
                (V1_r, V1_i) = seq.positive
                v1_sq = @expression(model, V1_r^2 + V1_i^2)
                vpos_min !== nothing && register(:bus_positive_sequence_lower, bid,
                    @constraint(model, v1_sq >= Float64(vpos_min)^2))
                vpos_max !== nothing && isfinite(vpos_max) && register(:bus_positive_sequence_upper, bid,
                    @constraint(model, v1_sq <= Float64(vpos_max)^2))
            end

            if vneg_max !== nothing
                (V2_r, V2_i) = seq.negative
                register(:bus_negative_sequence_upper, bid,
                    _soc_norm!(model, V2_r, V2_i, Float64(vneg_max)))
            end

            if vzero_max !== nothing
                (V0_r, V0_i) = seq.zero
                register(:bus_zero_sequence_upper, bid,
                    _soc_norm!(model, V0_r, V0_i, Float64(vzero_max)))
            end

            # ── VUF: a true ratio limit, |V2|/|V1| <= u ────────────────────────
            # `vneg_max` bounds |V2| ABSOLUTELY, so it only coincides with a
            # standard's unbalance limit if |V1| is treated as fixed at nominal.
            # |V1| is a decision variable, so that is an approximation. The exact
            # instantaneous constraint needs no square roots:
            #
            #     |V2|^2 <= u^2 |V1|^2
            #
            # Both sides scale as voltage squared, so `vuf_max` is dimensionless
            # and -- alone among the bus voltage bounds -- needs no per-unit
            # conversion.
            #
            # The row is stamped divided by u². The solver relaxes a row by an
            # absolute amount δ (1e-8 by default); on the undivided row that
            # admits a ratio of sqrt(u² + δ/|V1|²), a floor of 1e-4 in per unit
            # however small u is. Divided, it admits u·sqrt(1 + δ/|V1|²). At
            # u = 0 the squared row has no gradient, so V2 = 0 is stamped as
            # component equalities, as for a zero `vneg_max`.
            vuf_max = _magnitude_limit(get(bus, "vuf_max", nothing); name="Bus '$bid'.vuf_max")
            if vuf_max !== nothing
                u = Float64(vuf_max)
                u >= 0 || throw(ArgumentError(
                    "bus '$bid': vuf_max must be non-negative, got $u"))
                (V2_r, V2_i) = seq.negative
                (V1_r, V1_i) = seq.positive
                register(:bus_voltage_unbalance_factor, bid,
                    iszero(u) ? _zero_components!(model, V2_r, V2_i) :
                    _record_row_scale!(model, @constraint(model,
                        (V2_r / u)^2 + (V2_i / u)^2 <= V1_r^2 + V1_i^2), u^2))
            end
        end

        # ── f. Line and phase voltage unbalance rates (LVUR, PVUR) ──────────
        # max_k |m_k − m̄| / m̄ <= u over unsquared magnitudes m_k: the three
        # line-to-line magnitudes (LVUR, pairs ab, bc, ca in declaration
        # order) or the three phase magnitudes (PVUR, phase-to-neutral where
        # the neutral floats, phase-to-ground otherwise -- the sequence terms'
        # reference). The mean of magnitudes has no squared form, so the
        # magnitudes are variables, shared with every other part of the model
        # that takes a magnitude variable for the same terminal pair
        # (voltage_magnitude.jl). Each limit
        # is then six linear rows, (1 − u)·m̄ <= m_k <= (1 + u)·m̄. The ratio
        # is invariant under uniform scaling: `u` needs no per-unit conversion.
        if length(seq_phases) == 3
            seq_neutral = BMOPFTools._declared_bus_neutral(sequence_roles, bus)
            for (field, family) in (("lvur_max", :bus_line_voltage_unbalance),
                                    ("pvur_max", :bus_phase_voltage_unbalance))
                u = _magnitude_limit(get(bus, field, nothing); name="Bus '$bid'.$field")
                (u === nothing || !isfinite(u)) && continue
                u = Float64(u)
                pairs = field == "lvur_max" ?
                    [(seq_phases[k], seq_phases[mod1(k + 1, 3)]) for k in 1:3] :
                    [(t, seq_neutral) for t in seq_phases]
                ms = [_bus_limit_magnitude(constraint_context, model, vr, vi,
                                           bid, t, ref) for (t, ref) in pairs]
                avg = @expression(model, (ms[1] + ms[2] + ms[3]) / 3)
                for (k, m) in enumerate(ms)
                    register(Symbol(family, :_upper), (bid, k),
                        @constraint(model, m - (1 + u) * avg <= 0))
                    register(Symbol(family, :_lower), (bid, k),
                        @constraint(model, m - (1 - u) * avg >= 0))
                end
            end
        end
    end
end

"""
    _add_kcl_constraints!(model, bus_terminals, kcl_r, kcl_i)

Enforce KCL: for every (bus, terminal) accumulator, add == 0 constraints.
"""
function _add_kcl_constraints!(model, bus_terminals, kcl_r, kcl_i)
    refs_r = Dict{Any,Any}()
    refs_i = Dict{Any,Any}()
    for key in _ordered_terminals(bus_terminals, keys(kcl_r))
        refs_r[key] = @constraint(model, kcl_r[key] == 0)
        refs_i[key] = @constraint(model, kcl_i[key] == 0)
    end
    return refs_r, refs_i
end

# ---------------------------------------------------------------------------
# KCL contribution helpers — called by branch/load/generator/source/transformer
# ---------------------------------------------------------------------------

"""
    _kcl_add!(kcl_r, kcl_i, bus, terminal, cr_expr, ci_expr;
              ledger=nothing, entry=nothing)

Add (cr_expr, ci_expr) to the KCL accumulator at (bus, terminal).
Silently skips a terminal the bus does not declare (not present in the dict);
grounded terminals are present and accumulate like any other.

When `ledger`/`entry` are supplied (two-port elements), the injection is *also*
recorded in the per-device ledger via `_ledger_add!`, so the element's complex
loss can be computed exactly from terminal powers. The ledger record happens
regardless of whether the terminal is grounded — a grounded terminal still
carries the element's current (into earth), and its zero voltage simply makes
that terminal's `V·conj(I)` contribution zero in the loss sum.
"""
function _kcl_add!(kcl_r, kcl_i, bus, terminal, cr_expr, ci_expr;
                   ledger=nothing, entry=nothing)
    _ledger_add!(ledger, entry, bus, terminal, cr_expr, ci_expr)
    key = (bus, terminal)
    haskey(kcl_r, key) || return
    JuMP.add_to_expression!(kcl_r[key], cr_expr)
    JuMP.add_to_expression!(kcl_i[key], ci_expr)
end
