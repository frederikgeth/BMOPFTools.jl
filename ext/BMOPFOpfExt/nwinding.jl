# nwinding.jl
#
# General n-winding transformer — OPF variables + constraints.
#
# Deliberately INDEPENDENT of the two-bus transformer builder (transformer.jl):
# it shares none of the `_add_yy_transformer!` / `_xf_kadd` / `_kcl_add!` code,
# uses its own current variables, and its own KCL/ledger contribution closure.
#
# Model (WYE and/or DELTA windings), four-wire rectangular IVR. The leakage is
# the OpenDSS-style ZB matrix referred to winding 1 (exact for any n — see
# `_nw_zb_matrix`), with winding 1 as the reference winding. Per phase/leg, with
# referred coil currents `I_k^r = N_k f_k I_k`
# (`N_k = v_nom[k]/v_nom[1]`, `N_1 = 1`, and
# `f_k = S_base[k]/S_base[1]`; every `f_k == 1` in SI and system-base p.u.)
# and referred coil voltages `V_k^r = U_k / N_k`:
#
#   Ampere-turn (ideal core):   Σ_k N_k I_k = 0
#   Leakage (i = 1..n-1):       V_1^r − V_{i+1}^r = −Σ_{j=1}^{n-1} ZB[i,j] I_{j+1}^r
#
# The per-leg leakage/ampere-turn structure is identical for WYE and DELTA; only
# the coil↔terminal incidence differs. The coil voltage U_k is phase-to-neutral
# for a WYE winding and line-to-line (phase pk minus its delta partner) for a
# DELTA winding — whose `v_nom` is the line-to-line coil voltage, so the √3 lives
# in N_k and U_k^r stays consistent (and per-unit needs no √3 fudge, since the
# bus base is line-to-neutral). A WYE coil injects −I_k at its phase and +Σ_phase
# I_k at its neutral; a DELTA coil injects −I_k at phase pk and +I_k at its delta
# partner node. The optional no-load shunt (g+jb) is drawn across winding 2's coil
# (OpenDSS convention, verified against its Yprim).

"""
    _add_nwinding_variables!(model, net) -> (cr_nw, ci_nw)

Declare the n-winding transformer current variables `cr_nw`/`ci_nw`, keyed
`(tid, winding_idx, phase_idx)`. Independent of `_add_transformer_variables!`.
"""
function _add_nwinding_variables!(model, net)
    cr_nw = Dict{Tuple{String,Int,Int}, JuMP.VariableRef}()
    ci_nw = Dict{Tuple{String,Int,Int}, JuMP.VariableRef}()

    nwd = get(get(net, "transformer", Dict()), "n_winding", Dict())
    for (tid, xfmr) in nwd
        xfmr isa Dict || continue
        ws = BMOPFTools._nw_windings(xfmr)
        isempty(ws) && continue
        for (j, w) in enumerate(ws)
            phs, _ = BMOPFTools._nw_phase_terminals(w.terminal_map)
            for pk in eachindex(phs)
                cr_nw[(tid, j, pk)] = @variable(model, base_name = "cr_nw_$(tid)_$(j)_$(pk)")
                ci_nw[(tid, j, pk)] = @variable(model, base_name = "ci_nw_$(tid)_$(j)_$(pk)")
            end
        end
    end
    cr_nw, ci_nw
end

# Tap optimization is NOT supported for n_winding (the ratio is held fixed at the
# nominal turns ratio). If the data carries tap field(s) — on the transformer or
# any winding — reject it so the unsupported request is not silently dropped.
const _NW_TAP_KEYS = ("tap", "tap_min", "tap_max",
                      "tap_ratio", "tap_ratio_min", "tap_ratio_max")
function _assert_nwinding_supported_tap(tid, xfmr)
    hit = any(haskey(xfmr, k) for k in _NW_TAP_KEYS)
    if !hit
        ws = get(xfmr, "windings", nothing)
        ws isa AbstractVector && (hit = any(
            w isa AbstractDict && any(haskey(w, k) for k in _NW_TAP_KEYS) for w in ws))
    end
    hit && throw(ArgumentError("n_winding transformer '$(tid)' carries tap field(s), but tap " *
        "optimization is not supported for n_winding — the ratio is held FIXED at " *
        "the nominal turns ratio. Remove the tap fields, or model the regulated " *
        "winding with a supported subtype (single_phase, center_tap, wye_delta, " *
        "delta_wye, single_phase_autotransformer, open_delta_regulator)."))
end

"""
    _add_nwinding_constraints!(model, net, vars, kcl_r, kcl_i; branch_inj=nothing)

Add the n-winding transformer leakage (ZB) + ampere-turn constraints and KCL
contributions. Handles WYE and DELTA windings (connection-aware coil incidence);
independent of `_add_transformer_constraints!`.
"""
function _add_nwinding_constraints!(model, net, vars, kcl_r, kcl_i;
                                    branch_inj=nothing,
                                    constraint_context=nothing)
    vr = vars[:vr]; vi = vars[:vi]
    cr = vars[:cr_nw]; ci = vars[:ci_nw]
    scoil = get!(vars, :s_coil_xf, Dict{Any,Any}())   # per-winding coil (P,Q) ledger
    register(family, index, cref) = _register_semantic_constraint!(
        constraint_context, family, index, cref)

    nwd = get(get(net, "transformer", Dict()), "n_winding", Dict())
    for (tid, xfmr) in nwd
        xfmr isa Dict || continue
        _assert_nwinding_supported_tap(tid, xfmr)
        ws = BMOPFTools._nw_windings(xfmr)
        n  = length(ws)
        n >= 2 || throw(ArgumentError("n_winding transformer '$tid' needs at least two windings."))

        # Every winding needs a strictly positive nominal voltage: the turns
        # ratios N_k = v_nom_k/v_nom_1 and the referred coil voltage U_k/N_k are
        # undefined otherwise (a zero downstream v_nom divides by zero at the
        # leakage constraint; a zero reference v_nom is silently masked to unity
        # by `_nw_turns_ratios`). Reject rather than emit a poisoned model.
        all(w -> isfinite(w.v_nom) && w.v_nom > 0.0, ws) || error("n_winding transformer '$tid': " *
            "every winding needs a strictly positive v_nom (got " *
            "$(round.([w.v_nom for w in ws], sigdigits=4))).")
        N  = BMOPFTools._nw_turns_ratios(xfmr)
        power_factors = Float64.(get(
            xfmr, "_ampere_turn_power_factors", ones(length(ws))))
        length(power_factors) == n || error("n_winding transformer '$tid': " *
            "expected one ampere-turn power factor per winding")
        ZB = BMOPFTools._nw_zb_for_opf(xfmr)          # (n-1)×(n-1), model units
        phases1, _ = BMOPFTools._nw_phase_terminals(ws[1].terminal_map)
        nph = length(phases1)

        # Independent KCL/ledger contribution (current flowing INTO the element).
        kadd = (bus, term, cr_e, ci_e) -> begin
            key = (bus, term)
            if haskey(kcl_r, key)
                JuMP.add_to_expression!(kcl_r[key], cr_e)
                JuMP.add_to_expression!(kcl_i[key], ci_e)
            end
            if branch_inj !== nothing
                dev = get!(get!(branch_inj, "transformer", Dict{String,Any}()),
                           tid, Vector{Any}())
                push!(dev, (bus, term, cr_e, ci_e))
            end
        end

        # Coil phase voltage of winding k at leg pk: phase-to-neutral for a WYE
        # winding, line-to-line (phase pk minus its delta partner) for a DELTA
        # winding. The delta v_nom is the line-to-line coil voltage, so U_k/N_k
        # stays referred consistently (the √3 lives in N_k).
        upn(k, pk) = begin
            w = ws[k]; phs, neu = BMOPFTools._nw_phase_terminals(w.terminal_map)
            if w.connection == "DELTA"
                po = BMOPFTools._nw_delta_other(pk, length(phs), w.delta_roll)
                ur = @expression(model, vr[(w.bus, phs[pk])] - vr[(w.bus, phs[po])])
                ui = @expression(model, vi[(w.bus, phs[pk])] - vi[(w.bus, phs[po])])
                return (ur, ui)
            end
            ur = neu === nothing ? @expression(model, vr[(w.bus, phs[pk])]) :
                                   @expression(model, vr[(w.bus, phs[pk])] - vr[(w.bus, neu)])
            ui = neu === nothing ? @expression(model, vi[(w.bus, phs[pk])]) :
                                   @expression(model, vi[(w.bus, phs[pk])] - vi[(w.bus, neu)])
            (ur, ui)
        end

        # The real-part voltage variables (dotted end, other end) of a coil; the
        # other end is `nothing` for a WYE coil that returns to ground.
        coil_voltage_refs(k, pk) = begin
            w = ws[k]; phs, neu = BMOPFTools._nw_phase_terminals(w.terminal_map)
            if w.connection == "DELTA"
                po = BMOPFTools._nw_delta_other(pk, length(phs), w.delta_roll)
                (vr[(w.bus, phs[pk])], vr[(w.bus, phs[po])])
            else
                (vr[(w.bus, phs[pk])], neu === nothing ? nothing : vr[(w.bus, neu)])
            end
        end
        # Zero-leakage current modes. A real vector w with Z_B·w = 0 is a pattern
        # of referred currents that causes no leakage drop, and (Z_B symmetric)
        # the same w gives an exact voltage relation per leg,
        #   Σ_i w_i (V_1^r − V_{i+1}^r) = 0.
        # Z_B = 0 is the fully ideal unit (every w); a singular nonzero Z_B has
        # some. Each relation is recorded with the shared ideal-row detector, so
        # a dependent one is rejected (E.INT.IDEAL_LOOP) instead of leaving a
        # current to the solver: ideal units in parallel, or one unit whose own
        # rows are dependent because the mode circulates between two delta
        # windings (the coil voltages around a delta sum to zero). A singular
        # Z_B alone proves nothing either way; the row test decides.
        ideal_modes = if all(iszero, ZB)
            Matrix{Float64}(LinearAlgebra.I, n - 1, n - 1)
        else
            LinearAlgebra.nullspace(vcat(real.(ZB), imag.(ZB)); rtol=1e-10)
        end

        for pk in 1:nph
            # Referred winding currents in winding-1 current coordinates:
            # I_k^r = N_k (S_k/S_1) I_k. The explicit power factor is unity in
            # SI and ordinary system-base p.u.; it is essential when isolated
            # windings use different local power bases.
            irr = [@expression(model,
                N[k] * power_factors[k] * cr[(tid, k, pk)]) for k in 1:n]
            iri = [@expression(model,
                N[k] * power_factors[k] * ci[(tid, k, pk)]) for k in 1:n]

            # Ampere-turn (ideal core): Σ_k N_k I_k = 0.
            register(:nwind_ampere_turn_real, (tid, pk),
                @constraint(model, sum(irr[k] for k in 1:n) == 0))
            register(:nwind_ampere_turn_imag, (tid, pk),
                @constraint(model, sum(iri[k] for k in 1:n) == 0))

            # Leakage: V_1^r − V_{i+1}^r = −Σ_j ZB[i,j] I_{j+1}^r  (i = 1..n-1).
            # The minus sign is the current-into-element convention (derived from
            # the equivalent star form U_j − N_j V_core = Z_j I_j).
            for m in axes(ideal_modes, 2)
                w = ideal_modes[:, m]
                terms = Any[]
                addcoil(k, coefficient) = begin
                    iszero(coefficient) && return
                    p, q = coil_voltage_refs(k, pk)
                    push!(terms, (p, coefficient))
                    q === nothing || push!(terms, (q, -coefficient))
                end
                addcoil(1, sum(w))
                for i in 1:n-1
                    addcoil(i + 1, -w[i] / N[i+1])
                end
                _record_ideal_coupling_row!(model,
                    "Transformer '$tid' leg $pk", terms)
            end

            u1r, u1i = upn(1, pk)                      # V_1^r (N_1 = 1)
            for i in 1:n-1
                uir, uii = upn(i + 1, pk)
                lhs_r = @expression(model, u1r - uir / N[i+1])
                lhs_i = @expression(model, u1i - uii / N[i+1])
                rhs_r = @expression(model,
                    sum(real(ZB[i, j]) * irr[j+1] - imag(ZB[i, j]) * iri[j+1] for j in 1:n-1))
                rhs_i = @expression(model,
                    sum(real(ZB[i, j]) * iri[j+1] + imag(ZB[i, j]) * irr[j+1] for j in 1:n-1))
                register(:nwind_voltage_drop_real, (tid, pk, i),
                    @constraint(model, lhs_r + rhs_r == 0))
                register(:nwind_voltage_drop_imag, (tid, pk, i),
                    @constraint(model, lhs_i + rhs_i == 0))
            end

            # Inject coil currents into bus terminals (connection-aware). The coil
            # current cr/ci[(tid,k,pk)] is the winding/arm current of leg pk: a WYE
            # coil returns it through the neutral (added below); a DELTA coil flows
            # from node pk to its delta partner, so it injects −I at pk and +I at
            # the partner node (the line current emerges as the node-wise sum).
            for k in 1:n
                w = ws[k]; phs, _ = BMOPFTools._nw_phase_terminals(w.terminal_map)
                kadd(w.bus, phs[pk], @expression(model, -cr[(tid, k, pk)]),
                                     @expression(model, -ci[(tid, k, pk)]))
                if w.connection == "DELTA"
                    po = BMOPFTools._nw_delta_other(pk, length(phs), w.delta_roll)
                    kadd(w.bus, phs[po], @expression(model, cr[(tid, k, pk)]),
                                         @expression(model, ci[(tid, k, pk)]))
                end
                # Per-winding current-magnitude limit on the (bare) coil current
                # of each phase leg: |I_{k,pk}| ≤ i_max_k. Optional per winding.
                ilim = w.i_max
                if ilim !== nothing && ilim >= 0.0
                    register(:nwind_current_thermal, (tid, k, pk),
                        _soc_norm!(model, cr[(tid, k, pk)], ci[(tid, k, pk)], ilim))
                    _limit_current_box!(cr[(tid, k, pk)], ci[(tid, k, pk)], ilim)
                end
                # Per-winding apparent-power cap on the coil: S = U_k ∘ conj(I_k)
                # with U_k the coil voltage (phase-to-neutral / line-to-line). The
                # per-winding rating is the total 3-phase VA, so the per-phase-leg
                # share is s_max_k / nph. Optional per winding.
                if w.s_max !== nothing && w.s_max >= 0.0 && nph > 0
                    ukr, uki = upn(k, pk)
                    _apparent_power_limit!(model, ukr, uki,
                        cr[(tid, k, pk)], ci[(tid, k, pk)], w.s_max / nph;
                        base_name = "$(tid)_w$(k)_$(pk)",
                        ledger = scoil, key = (tid, k, pk),
                        register_constraint=(family, cref) -> register(
                            Symbol("nwind_", family), (tid, k, pk), cref))
                end
            end
        end

        # Neutral return current for each winding: +Σ_phase I_k.
        for k in 1:n
            w = ws[k]; phs, neu = BMOPFTools._nw_phase_terminals(w.terminal_map)
            neu === nothing && continue
            kadd(w.bus, neu,
                 @expression(model, sum(cr[(tid, k, pk)] for pk in 1:length(phs))),
                 @expression(model, sum(ci[(tid, k, pk)] for pk in 1:length(phs))))
        end

        # Optional no-load (magnetizing) shunt across WINDING 2's coil — OpenDSS
        # places the exciting branch on winding 2 (verified against its Yprim),
        # referred to winding 2's coil voltage.
        g = Float64(get(xfmr, "_g_no_load_pu", get(xfmr, "g_no_load", 0.0)))
        b = Float64(get(xfmr, "_b_no_load_pu", get(xfmr, "b_no_load", 0.0)))
        if (g != 0.0 || b != 0.0) && n >= 2
            w2 = ws[2]; phs2, neu2 = BMOPFTools._nw_phase_terminals(w2.terminal_map)
            for pk in 1:nph
                ur, ui = upn(2, pk)
                Imr = @expression(model, g * ur - b * ui)
                Imi = @expression(model, g * ui + b * ur)
                kadd(w2.bus, phs2[pk], @expression(model, -Imr), @expression(model, -Imi))
                if w2.connection == "DELTA"
                    po = BMOPFTools._nw_delta_other(pk, length(phs2), w2.delta_roll)
                    kadd(w2.bus, phs2[po], Imr, Imi)
                elseif neu2 !== nothing
                    kadd(w2.bus, neu2, Imr, Imi)
                end
            end
        end
    end
end
