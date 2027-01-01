# Line and switch constraints.
#
# ── Lines (nominal Π model) ───────────────────────────────────────────────────
#
# Each line is modeled as a nominal Π equivalent:
#
#   from-bus ─┬─[Y_sh_fr]─ ─ ─[Z_series]─ ─ ─[Y_sh_to]─┬─ to-bus
#             └──(to ground)               (to ground)──┘
#
# Y_sh_fr = G_from + jB_from and Y_sh_to = G_to + jB_to are each the FULL
# half-section admittance at that end (a geometry compile already puts ωC/2 on
# each side); they are not halved again here.
#
# Series KVL (conductor k, total impedance Z = R + jX in Ω):
#   vr_fr[k] − vr_to[k]  =  Σ_j ( R[k,j]·cr_fr[j] − X[k,j]·ci_fr[j] )
#   vi_fr[k] − vi_to[k]  =  Σ_j ( R[k,j]·ci_fr[j] + X[k,j]·cr_fr[j] )
#
# cr_fr[k] is the only independent series current variable (from → to direction).
# The to-side series current is the AffExpr alias:
#   cr_to[k] := −cr_fr[k],  ci_to[k] := −ci_fr[k]
#
# π-shunt current leaving bus b at conductor k (AffExpr, linear in vr/vi):
#   ish^r_k = Σ_j ( G_kj · vr[b,t_j] − B_kj · vi[b,t_j] )
#   ish^i_k = Σ_j ( G_kj · vi[b,t_j] + B_kj · vr[b,t_j] )
#
# Total current (series + shunt) — AffExpr, substituted directly into KCL and limits:
#   I^tot_fr[k] = cr_fr[k] + ish^r_fr[k]      (leaving from-bus)
#   I^tot_to[k] = −cr_fr[k] + ish^r_to[k]     (leaving to-bus)
#
# KCL contributions (sign convention: positive = into bus):
#   bus_from, tmfr[k]: −I^tot_fr[k]
#   bus_to,   tmto[k]: −I^tot_to[k]
#
# Current magnitude limits:
#   (I^tot_fr[k])² ≤ I_max[k]²
#   (I^tot_to[k])² ≤ I_max[k]²
#
# When shunts are zero, I^tot_fr = cr_fr and I^tot_to = −cr_fr, so the two
# limits are symmetric and either alone would suffice; both are kept for
# generality when shunts are non-zero.

# A basis of the native, structurally ideal voltage rows (closed switch poles,
# zero-impedance line conductors, ideal fixed-ratio transformer coils). Store
# it on the model so the line, switch and transformer builders share it, but
# custom builders do not contribute fictitious native rows. Coefficients are
# resolved before recording.
#
# Regulator bonds are rows like the others, once the builder has resolved the
# redundant ones (`_record_regulator_bonds!`).
#
# It answers two questions at once (`BMOPFTools._IdealRowBasis`). An ideal
# element carries a current that no impedance sets, so only Kirchhoff's current
# law can fix it; that current enters KCL with the coefficients of the
# element's voltage row. The rows are therefore independent exactly when every
# ideal current is determined. Variables with a fixed voltage (perfect grounds,
# source terminals) are left out of a row: their voltage is data and their
# injection is free. A dependent row — parallel ideal conductors, an ideal
# ring, an ideal conductor between two fixed terminals (the neutral of a
# four-wire switch between two grounded-neutral buses closes through the
# earth), two ideal transformers in parallel, an ideal transformer bridged by a
# closed switch — is rejected.
#
# Validation reports the same condition as E.INT.IDEAL_LOOP
# (`BMOPFTools._ac_ideal_loops`), and `fix_case` removes the redundant
# conductor where both ends are earthed, or where it only repeats a regulator bond.
_ideal_voltage_basis(model) = _ideal_row_state!(model, :BMOPFIdealVoltageRows) do
    # Variable identity separates time/scenario contexts sharing one model.
    BMOPFTools._IdealRowBasis{Any}()
end

# The entry `key` of `model.ext`, created on first use. `JuMP.copy_model` leaves
# `missing` in the place of an entry, and the copy then starts from an empty one. No row
# that matters is lost: every row is on the voltage variables of the context that
# records it, `_new_context` always creates those, and a context belongs to the model it
# was built in. A context built into the copy therefore shares no variable with a row
# recorded in the original, and no combination of the two can vanish.
function _ideal_row_state!(create, model, key)
    state = get(model.ext, key, missing)
    return state === missing ? (model.ext[key] = create()) : state
end

_is_fixed_voltage(v) = v isa JuMP.VariableRef && JuMP.is_fixed(v)

# Record one ideal voltage row, `Σ coefficient·variable = 0`, given as
# (variable, coefficient) pairs. Returns `nothing` when the row is independent,
# and otherwise the ids of the regulators whose bonds its loop runs through.
function _ideal_voltage_row_loop!(model, terms)
    basis = _ideal_voltage_basis(model)
    free = [(v, a) for (v, a) in terms if !_is_fixed_voltage(v)]
    BMOPFTools._ideal_row_add!(basis, free) && return nothing
    return BMOPFTools._ideal_row_bonds(basis, free)
end

# `label` marks the row of a regulator bond (`BMOPFTools._RegulatorBond`).
function _record_ideal_voltage_edge!(model, owner, p, q; label=nothing)
    terms = Any[(p, 1.0), (q, -1.0)]
    label === nothing || push!(terms, (label, 1.0))
    bonds = _ideal_voltage_row_loop!(model, terms)
    bonds === nothing && return nothing
    between_references = _is_fixed_voltage(p) && _is_fixed_voltage(q)
    throw(ArgumentError(
        "$owner closes a loop of ideal conductors at $p — $q" *
        (between_references ?
            ": both terminals are held at a fixed voltage (perfect grounds or " *
            "source terminals), so the conductor's voltage relation only repeats " *
            "data, and the conductor closes its loop through the earth or the " *
            "source, where the injection is free. Between two earthed terminals " *
            "the conductor is redundant: leave it out of the element's terminal " *
            "maps, or let `fix_case` remove it. Between two source terminals, " *
            "keep one of the two sources as the voltage reference." :
            " (parallel ideal conductors, a ring, a self-loop, a path between " *
            "two terminals held at a fixed voltage, or a path in parallel with " *
            "an ideal transformer). Its voltage row is dependent and the current " *
            "around the loop is undetermined; remove the redundant ideal " *
            "conductor or supply its physical impedance.") *
        (isempty(bonds) ? "" : BMOPFTools._ideal_loop_bond_note(bonds) *
            " Leave this conductor out of the element's terminal maps, or give it its " *
            "impedance. `fix_case` removes it where no other current depends on it in any switch state.") *
        " (E.INT.IDEAL_LOOP)"))
end

# The ideal (zero-leakage, fixed-ratio) coil row
# (V_p − V_q) − ratio·(V_p' − V_q') = 0; `q`/`q2` are `nothing` for a coil
# referred to the implicit zero reference. A ratio that is a decision variable (a free
# tap) makes the row dependent only at some ratios, and whether the range contains one
# depends on every other ideal row, so `_check_ideal_ratio_rows!` judges it once the
# devices are built.
function _record_ideal_transformer_row!(model, owner, p, q, p2, q2, ratio)
    # A reference that is not a variable is the implicit zero reference.
    coil(a, b) = Pair{Any,Float64}[v => c for (v, c) in ((a, 1.0), (b, -1.0))
                                   if v isa JuMP.VariableRef && !_is_fixed_voltage(v)]
    primary, secondary = coil(p, q), coil(p2, q2)
    lo, hi = _ideal_ratio_range(ratio)
    if !BMOPFTools._is_single_ratio(lo, hi)
        push!(_ideal_ratio_rows(model),
              (; owner, row=BMOPFTools._IdealRatioRow{Any}(primary, secondary, lo, hi)))
        return nothing
    end
    bonds = _ideal_voltage_row_loop!(model, [primary; [v => -hi * c for (v, c) in secondary]])
    bonds === nothing || _throw_ideal_winding_loop(owner, bonds)
    return nothing
end

# The range of a ratio: one value at a fixed tap, or the bounds of the tap variable.
_ideal_ratio_range(ratio::Real) = (Float64(ratio), Float64(ratio))
_ideal_ratio_range(tap::JuMP.VariableRef) = JuMP.is_fixed(tap) ?
    (JuMP.fix_value(tap), JuMP.fix_value(tap)) : (JuMP.lower_bound(tap), JuMP.upper_bound(tap))

# The ideal windings with a free tap recorded since the last check.
_ideal_ratio_rows(model) = _ideal_row_state!(model, :BMOPFIdealRatioRows) do
    @NamedTuple{owner::String, row::BMOPFTools._IdealRatioRow{Any}}[]
end

# Refuse an ideal winding whose row depends on the other ideal rows at a ratio within
# the range of its free tap (`BMOPFTools._ideal_ratio_row_loops`, the decision that
# validation takes). Runs after all devices are built, and empties the list, because
# contexts can share a model.
function _check_ideal_ratio_rows!(model)
    # No entry: no context of this model has recorded an ideal winding with a free tap.
    get(model.ext, :BMOPFIdealRatioRows, missing) === missing && return nothing
    windings = sort!(_ideal_ratio_rows(model); by=w -> w.owner)
    loops = BMOPFTools._ideal_ratio_row_loops(_ideal_voltage_basis(model),
        BMOPFTools._IdealRatioRow{Any}[w.row for w in windings])
    owners = [w.owner for w in windings]
    empty!(windings)
    isempty(loops) && return nothing
    loop = first(loops)
    others = [owners[k] for (k, _) in loop.ratios if k != loop.row]
    _throw_ideal_winding_loop(owners[loop.row], loop.bonds;
                              tap_note=BMOPFTools._ideal_loop_tap_note(others, loop.decided))
end

_throw_ideal_winding_loop(owner, bonds; tap_note="") =
    throw(ArgumentError(
        "$owner is ideal (zero leakage impedance) and its voltage relation is " *
        "already implied by other ideal elements or fixed voltages: another " *
        "ideal transformer in parallel, a closed switch or zero-impedance line " *
        "across it, or fixed voltages on both sides. The row is dependent and " *
        "the current through the transformer is undetermined (parallel ideal " *
        "units can share a load in any proportion). Supply the leakage " *
        "impedance of the transformer, or remove the parallel ideal path." *
        tap_note * BMOPFTools._ideal_loop_bond_note(bonds) * " (E.INT.IDEAL_LOOP)"))

# A general exact voltage relation of an ideal coupling, `Σ coefficient·V = 0`
# over real-part voltage variables: the half-windings of a center-tap unit with
# a zero LV arm, or a zero-leakage current mode of an n-winding unit. Same
# detector and same finding as the two-coil row above.
function _record_ideal_coupling_row!(model, owner, terms)
    bonds = _ideal_voltage_row_loop!(model, terms)
    bonds === nothing && return nothing
    throw(ArgumentError(
        "$owner has a zero-leakage current path whose voltage relation is " *
        "already implied by other ideal elements, fixed voltages, or the " *
        "transformer's own connection (the coil voltages around a delta sum " *
        "to zero). The row is dependent and the current along that path is " *
        "undetermined: ideal units in parallel can share a load in any " *
        "proportion, and a current can circulate between two ideally coupled " *
        "delta windings. Supply the leakage impedance, or remove the parallel " *
        "ideal path." * BMOPFTools._ideal_loop_bond_note(bonds) *
        " (E.INT.IDEAL_LOOP)"))
end

"""
    _add_line_constraints!(model, net, vars, kcl_r, kcl_i)

Add nominal Π-model constraints for all lines and register their KCL
contributions.

For each line this adds:
- KVL across the series impedance (real and imaginary parts per conductor)
- π-shunt KCL contributions at both buses (linear in voltage variables)
- Thermal current magnitude limits on the **total** current (series + π-shunt)
  at both the from- and to-ends

`cr_to`/`ci_to` are `AffExpr` aliases (`−cr_fr`) — no equality constraints needed.

Impedance comes from the line's single source: the referenced linecode
(per-meter matrices × `length`) or inline absolute matrices on the line
(Ω/S, used as-is). Shunt conductance (`G_from`, `G_to`) and susceptance
(`B_from`, `B_to`) follow the same rule. Missing or all-zero shunt fields
are a no-op. `coefficient`, when supplied, resolves each existing `R_series`
and `X_series` matrix entry in model working coordinates; it cannot alter the
matrix dimension or terminal mapping.
"""
function _add_line_constraints!(model, net, vars, kcl_r, kcl_i;
                                grounded::Set{Tuple{String,String}}=Set{Tuple{String,String}}(),
                                branch_inj=nothing,
                                coefficient=nothing,
                                constraint_context=nothing)
    linecodes = get(net, "linecode", Dict())
    buses = get(net, "bus", Dict())
    vr = vars[:vr]; vi = vars[:vi]
    cr_fr = vars[:cr_fr]; ci_fr = vars[:ci_fr]
    roles = BMOPFTools._terminal_roles(net)
    cr_to = vars[:cr_to]; ci_to = vars[:ci_to]
    register(family, index, cref) = _register_semantic_constraint!(
        constraint_context, family, index, cref)

    for (lid, line) in _ordered(get(net, "line", Dict()))
        R, X, n_c = _line_z_matrix(line, linecodes)
        if n_c == 0
            throw(ArgumentError("Line '$lid': no impedance source (missing/unknown linecode or series matrices). Declare exact zero impedance explicitly for an ideal line."))
        end

        b_fr  = line["bus_from"]
        b_to  = line["bus_to"]
        tmfr  = Vector{String}(get(line, "terminal_map_from", String[]))
        tmto  = Vector{String}(get(line, "terminal_map_to",   String[]))
        # The impedance matrix is n_c×n_c and matrix row k is the impedance seen
        # by conductor k of each terminal map. The counts must match exactly —
        # silently truncating to the minimum (as admittance tools do) would drop
        # conductors and mutual coupling, or misalign rows with terminal roles,
        # and solve to a plausible-but-wrong answer. Refuse instead.
        if length(tmfr) != n_c || length(tmto) != n_c
            error("Line '$lid': impedance matrix is $(n_c)×$(n_c) but the " *
                  "terminal maps have lengths ($(length(tmfr)), $(length(tmto))). " *
                  "A $(n_c)-conductor linecode/inline matrix must be used on a " *
                  "$(n_c)-terminal line; there is no meaningful truncation. " *
                  "Fix the linecode/geometry or the terminal maps " *
                  "(validation reports this as E.INT.LINE_DIM_MISMATCH).")
        end
        n_map = n_c

        # Each existing matrix entry is a scalar coefficient location. Providers
        # may replace its value or return a JuMP parameter/expression, but may
        # not change the matrix dimensions or conductor mapping. The defaults
        # are already in model working coordinates (ohms in SI, pu otherwise).
        R_model = coefficient === nothing ? R : Any[
            coefficient(:physics, :line, lid, :R_series, (k, j), R[k, j])
            for k in 1:n_map, j in 1:n_map]
        X_model = coefficient === nothing ? X : Any[
            coefficient(:physics, :line, lid, :X_series, (k, j), X[k, j])
            for k in 1:n_map, j in 1:n_map]

        # Same rule as validation, on the coefficients the model is built with: a
        # parameter or expression in place of a self-impedance is not a zero.
        for c in BMOPFTools._zero_self_couplings(
                (k, j) -> _is_structural_zero(R_model[k, j]) && _is_structural_zero(X_model[k, j]), n_map)
            throw(ArgumentError("Line '$lid' conductor $(c.conductor) has zero series " *
                "self-impedance but nonzero mutual impedance to conductor(s) " *
                "$(join(c.mutuals, ", ")). " * BMOPFTools._ZERO_SELF_IMPEDANCE_REASON *
                " (E.INT.ZERO_SELF_IMPEDANCE)"))
        end

        for k in 1:n_map
            if all(_is_structural_zero, R_model[k,:]) && all(_is_structural_zero, X_model[k,:])
                _record_ideal_voltage_edge!(model, "Line '$lid' conductor $k",
                    vr[(b_fr, tmfr[k])], vr[(b_to, tmto[k])])
            end
        end

        # ── KVL ───────────────────────────────────────────────────────────────
        for k in 1:n_map
            t_fr = tmfr[k]; t_to = tmto[k]
            register(:line_voltage_drop_real, (string(lid), k),
                @constraint(model,
                    vr[(b_fr, t_fr)] - vr[(b_to, t_to)] ==
                    sum(R_model[k,j]*cr_fr[(lid,j)] -
                        X_model[k,j]*ci_fr[(lid,j)] for j in 1:n_map)))
            register(:line_voltage_drop_imag, (string(lid), k),
                @constraint(model,
                    vi[(b_fr, t_fr)] - vi[(b_to, t_to)] ==
                    sum(R_model[k,j]*ci_fr[(lid,j)] +
                        X_model[k,j]*cr_fr[(lid,j)] for j in 1:n_map)))
        end

        # ── π-shunt currents (linear in voltage variables) ────────────────────
        G_fr, B_fr, G_to, B_to = _line_pi_shunt(line, linecodes)

        ish_fr_r = [JuMP.AffExpr(0.0) for _ in 1:n_map]
        ish_fr_i = [JuMP.AffExpr(0.0) for _ in 1:n_map]
        ish_to_r = [JuMP.AffExpr(0.0) for _ in 1:n_map]
        ish_to_i = [JuMP.AffExpr(0.0) for _ in 1:n_map]

        _shunt_current!(ish_fr_r, ish_fr_i, vr, vi, G_fr, B_fr, b_fr, tmfr[1:n_map])
        _shunt_current!(ish_to_r, ish_to_i, vr, vi, G_to, B_to, b_to, tmto[1:n_map])

        # ── KCL: series currents + π-shunt currents, both leaving their bus ───
        entry = ("line", lid)
        for k in 1:n_map
            _kcl_add!(kcl_r, kcl_i, b_fr, tmfr[k],
                      -cr_fr[(lid,k)] - ish_fr_r[k],
                      -ci_fr[(lid,k)] - ish_fr_i[k]; ledger=branch_inj, entry=entry)
            _kcl_add!(kcl_r, kcl_i, b_to, tmto[k],
                      -cr_to[(lid,k)] - ish_to_r[k],
                      -ci_to[(lid,k)] - ish_to_i[k]; ledger=branch_inj, entry=entry)
        end

        # ── Thermal current limits on total current at each end ───────────────
        # The to-side total current is cr_to + ish_to = −cr_fr + ish_to. It has
        # the same magnitude as the from-side total (cr_fr + ish_fr) only when
        # BOTH π-shunts vanish (then both ends are ±cr_fr). If either side has a
        # shunt the two magnitudes differ, so the to-side needs its own cone;
        # otherwise the from-side cone alone would leave |cr_fr| unbounded up to
        # i_max + |ish_fr|. Add the to-side cone whenever any shunt is present.
        has_any_shunt = !(G_fr === nothing && B_fr === nothing &&
                          G_to === nothing && B_to === nothing)
        lc = get(linecodes, get(line, "linecode", ""), nothing)
        # line-level i_max overrides the linecode's (and is the only rating
        # source for lines carrying inline absolute matrices)
        i_max = get(line, "i_max", nothing)
        i_max === nothing && lc !== nothing && (i_max = get(lc, "i_max", nothing))
        begin
            if i_max !== nothing
                # Sound box bound on the bare series current variable. The cone
                # limits the *total* current I_tot = c_series + I_shunt, so
                #   |c_series| ≤ |I_tot| + |I_shunt| ≤ i_max + |I_shunt|^max,
                # with |I_shunt,k|^max ≤ Σ_j |Y_fr,kj|·V^max_fr,j. The box is added
                # only when every voltage cap feeding row k is known (else the
                # row's shunt term is unbounded and we must leave c_fr[k] free).
                bus_fr = get(buses, b_fr, Dict{String,Any}())
                vmax_fr = Union{Float64,Nothing}[
                    _terminal_vmax_to_ground(bus_fr, tmfr[j], grounded, b_fr; roles=roles)
                    for j in 1:n_map]
                bus_to = get(buses, b_to, Dict{String,Any}())
                vmax_to = Union{Float64,Nothing}[
                    _terminal_vmax_to_ground(bus_to, tmto[j], grounded, b_to; roles=roles)
                    for j in 1:n_map]
                for k in 1:min(n_map, length(i_max))
                    ilim = Float64(i_max[k])
                    cfr_r = @expression(model, cr_fr[(lid,k)] + ish_fr_r[k])
                    cfr_i = @expression(model, ci_fr[(lid,k)] + ish_fr_i[k])
                    register(:line_current_thermal, (lid, :from, k),
                        _soc_norm!(model, cfr_r, cfr_i, ilim))
                    if has_any_shunt
                        cto_r = @expression(model, cr_to[(lid,k)] + ish_to_r[k])
                        cto_i = @expression(model, ci_to[(lid,k)] + ish_to_i[k])
                        register(:line_current_thermal, (lid, :to, k),
                            _soc_norm!(model, cto_r, cto_i, ilim))
                    end

                    # Series-current variable boxes. The one series current
                    # appears at both ends: the from-total is cr_fr + ish_fr and
                    # the to-total is −cr_fr + ish_to, so a valid outer box on the
                    # bare series variable is |cr_fr| ≤ ilim + |ish_end| at each
                    # end. Applying both keeps the tighter (min). These hard
                    # variable bounds backstop the (soft) SOC cones: at a large
                    # per-unit base the cone values fall below Ipopt's constraint
                    # tolerance, so without a to-side box a from-side-only shunt
                    # would leave the to-end current effectively unconstrained
                    # (issue #299). With no to-side shunt the to-side box is a
                    # tight |cr_fr| ≤ ilim.
                    ish_fr_bound = _line_shunt_row_bound(G_fr, B_fr, vmax_fr, k, n_map)
                    ish_fr_bound !== nothing &&
                        _limit_current_box!(cr_fr[(lid,k)], ci_fr[(lid,k)], ilim + ish_fr_bound)
                    ish_to_bound = _line_shunt_row_bound(G_to, B_to, vmax_to, k, n_map)
                    ish_to_bound !== nothing &&
                        _limit_current_box!(cr_fr[(lid,k)], ci_fr[(lid,k)], ilim + ish_to_bound)
                end
            end
        end

        # ── Apparent-power limit on total current at each end (optional) ───────
        # Ground-referenced per conductor: S_k = V_k ∘ conj(I_tot,k) with V_k the
        # node-to-ground voltage. Same element→linecode precedence as i_max. Both
        # limits may coexist; enforcing both is generally redundant (see
        # W.RED.DUAL_THERMAL_LIMIT) and the neutral entry is degenerate (V_n ≈ 0,
        # see W.DOM.POWER_LIMIT_NEUTRAL).
        inherited = !haskey(line, "s_max") && lc !== nothing
        s_max = get(inherited ? lc : line, "s_max", missing)
        _check_s_max_shape(inherited ? "Line '$lid', linecode '$(line["linecode"])'" :
                           "Line '$lid'", s_max, n_map, "conductor"; empty_is_absent=false)
        if s_max !== missing
            for k in 1:n_map
                slim = Float64(s_max[k])
                cfr_r = @expression(model, cr_fr[(lid,k)] + ish_fr_r[k])
                cfr_i = @expression(model, ci_fr[(lid,k)] + ish_fr_i[k])
                _apparent_power_limit!(model,
                    vr[(b_fr, tmfr[k])], vi[(b_fr, tmfr[k])], cfr_r, cfr_i, slim;
                    base_name = "$(lid)_fr_$(k)",
                    register_constraint=(family, cref) -> register(
                        Symbol("line_", family), (lid, :from, k), cref))
                # Equal series-current magnitudes do not imply equal powers:
                # |S_end| = |V_end| |I_end| and the end voltages can differ even
                # without shunts. In reverse flow the to-end can be limiting.
                begin
                    cto_r = @expression(model, cr_to[(lid,k)] + ish_to_r[k])
                    cto_i = @expression(model, ci_to[(lid,k)] + ish_to_i[k])
                    _apparent_power_limit!(model,
                        vr[(b_to, tmto[k])], vi[(b_to, tmto[k])], cto_r, cto_i, slim;
                        base_name = "$(lid)_to_$(k)",
                        register_constraint=(family, cref) -> register(
                            Symbol("line_", family), (lid, :to, k), cref))
                end
            end
        end
    end
end

"""
    _add_line_angle_constraints!(model, net, vars)

Enforce per-line angle-difference bounds (`va_diff_min`, `va_diff_max`, radians) between
the from- and to-end voltages on each **phase** conductor. Neutral and
protective-earth conductors are skipped (`_line_angle_phase_test`): neither has
an operating angle. Shared by OPF and feasibility OPF.

For each phase conductor k:
  s = vi_fr·vr_to − vr_fr·vi_to   (imaginary part of V_fr · conj(V_to))
  c = vr_fr·vr_to + vi_fr·vi_to   (real part)
  tan(va_diff_min)·c ≤ s ≤ tan(va_diff_max)·c

The actual rows are scaled by the positive cosine of each endpoint to keep
coefficients bounded. Equal endpoints use a single equality and `c ≥ 0`.

Bounds describe θ_from − θ_to. Both endpoints must be supplied and strictly
between −π/2 and π/2. A lone endpoint does not declare the angular domain
needed by the tangent encoding, so it is rejected rather than completed with
an implicit bound. Zero voltage has no defined angle; these homogeneous rows
do not supply a voltage lower bound.
"""
function _add_line_angle_constraints!(model, net, vars; constraint_context=nothing)
    vr = vars[:vr]; vi = vars[:vi]
    register(family, index, cref) = _register_semantic_constraint!(
        constraint_context, family, index, cref)

    # Terminal roles are resolved once for the whole case.
    is_phase = BMOPFTools._line_angle_phase_test(net)

    for (lid, line) in _ordered(get(net, "line", Dict()))
        va_diff_min = get(line, "va_diff_min", nothing)
        va_diff_max = get(line, "va_diff_max", nothing)
        (va_diff_min === nothing && va_diff_max === nothing) && continue
        lo, hi = _angle_window(va_diff_min, va_diff_max, "Line '$lid'")

        b_fr  = line["bus_from"]
        b_to  = line["bus_to"]
        tmfr  = Vector{String}(get(line, "terminal_map_from", String[]))
        tmto  = Vector{String}(get(line, "terminal_map_to",   String[]))
        n_c   = min(length(tmfr), length(tmto))

        for k in 1:n_c
            t_fr = tmfr[k]; t_to = tmto[k]
            haskey(vr, (b_fr, t_fr)) || continue
            haskey(vr, (b_to, t_to)) || continue
            # Only a PHASE conductor has an operating angle to bound. A neutral
            # voltage is a small residual set by the return current, and its
            # phasors at the two ends of a healthy line routinely differ by tens
            # of degrees; a protective-earth conductor sits at or near zero
            # volts, where an angle is undefined.
            (is_phase(b_fr, t_fr) && is_phase(b_to, t_to)) || continue
            s = @expression(model, vi[(b_fr,t_fr)]*vr[(b_to,t_to)] - vr[(b_fr,t_fr)]*vi[(b_to,t_to)])
            c = @expression(model, vr[(b_fr,t_fr)]*vr[(b_to,t_to)] + vi[(b_fr,t_fr)]*vi[(b_to,t_to)])
            for (suffix, cref) in pairs(_angle_window_constraints!(model, s, c, lo, hi))
                register(Symbol(:line_angle_, suffix), (lid, k), cref)
            end
        end
    end
end

"""
    _add_switch_constraints!(model, net, vars, kcl_r, kcl_i)

Add constraints for all switches and register switch currents in the KCL
accumulators.

A *closed* switch short-circuits its two terminals (zero-impedance coupling):
  `vr[from,k] == vr[to,k]`,  `vi[from,k] == vi[to,k]`

An *open* switch has its current fixed to zero by `_add_switch_variables!`; no
voltage coupling is imposed (terminals are electrically disconnected).

If the switch carries an `i_max` vector (A, one entry per conductor), a thermal
current limit is enforced on the from-side current. No to-side constraint is
needed because switches have no shunt (from and to magnitudes are equal).
"""
function _add_switch_constraints!(model, net, vars, kcl_r, kcl_i;
                                  constraint_context=nothing)
    vr = vars[:vr]; vi = vars[:vi]
    cr_sw = vars[:cr_sw]; ci_sw = vars[:ci_sw]
    register(family, index, cref) = _register_semantic_constraint!(
        constraint_context, family, index, cref)

    for (sid, sw) in _ordered(get(net, "switch", Dict()))
        b_fr  = sw["bus_from"]
        b_to  = sw["bus_to"]
        tmfr  = Vector{String}(get(sw, "terminal_map_from", String[]))
        tmto  = Vector{String}(get(sw, "terminal_map_to",   String[]))
        is_open = get(sw, "open_switch", false)
        i_max   = get(sw, "i_max", nothing)
        s_max   = get(sw, "s_max", missing)
        length(tmfr) == length(tmto) && !isempty(tmfr) || throw(ArgumentError(
            "Switch '$sid': terminal maps must have equal, nonzero length."))
        n_c = length(tmfr)
        _check_s_max_shape("Switch '$sid'", s_max, n_c, "conductor"; empty_is_absent=false)

        for k in 1:n_c
            if !is_open
                _record_ideal_voltage_edge!(model, "Switch '$sid' conductor $k",
                    vr[(b_fr, tmfr[k])], vr[(b_to, tmto[k])])
                register(:switch_voltage_coupling_real, (sid, k),
                    @constraint(model, vr[(b_fr, tmfr[k])] == vr[(b_to, tmto[k])]))
                register(:switch_voltage_coupling_imag, (sid, k),
                    @constraint(model, vi[(b_fr, tmfr[k])] == vi[(b_to, tmto[k])]))
            end
            _kcl_add!(kcl_r, kcl_i, b_fr, tmfr[k], -cr_sw[(sid,k)], -ci_sw[(sid,k)])
            _kcl_add!(kcl_r, kcl_i, b_to, tmto[k],  cr_sw[(sid,k)],  ci_sw[(sid,k)])
            # Open-switch currents are fixed to zero. Their limits are already
            # satisfied; adding variable bounds to a fixed JuMP variable throws.
            # Avoid vacuous power auxiliaries and thermal rows as well.
            is_open && continue
            if i_max !== nothing && k <= length(i_max)
                ilim = Float64(i_max[k])
                register(:switch_current_thermal, (sid, k),
                    _soc_norm!(model, cr_sw[(sid,k)], ci_sw[(sid,k)], ilim))
                _limit_current_box!(cr_sw[(sid,k)], ci_sw[(sid,k)], ilim)
            end
            # Apparent-power limit (ground-referenced per conductor). A switch has
            # no shunt, so from and to magnitudes are equal — one cone suffices.
            if s_max !== missing
                _apparent_power_limit!(model,
                    vr[(b_fr, tmfr[k])], vi[(b_fr, tmfr[k])],
                    cr_sw[(sid,k)], ci_sw[(sid,k)], Float64(s_max[k]);
                    base_name = "$(sid)_$(k)",
                    register_constraint=(family, cref) -> register(
                        Symbol("switch_", family), (sid, k), cref))
            end
        end
    end
end
