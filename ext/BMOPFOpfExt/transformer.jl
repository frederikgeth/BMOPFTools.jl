# Transformer constraints — four-wire rectangular IVR formulation.
#
# All transformer constraints are linear.
#
# ── single_phase (per-phase YY) ────────────────────────────────────────────
#   N = v_nom_from / v_nom_to
#   Voltage : vr_fr − N·vr_to = −N·(R'·I_to) with the to-referred leakage
#             R' + jX' = Z_to + Z_fr/N0² (tap-independent; see below)
#   Current : N·I_series_fr + I_to = 0
#   Shunt   : I_mag = (G + jB)·V_to  added to KCL at the TO terminals
#             (OpenDSS places the exciting branch across winding 2)
#
# ── center_tap (split-phase, North American distribution) ──────────────────
#   from: bus_fr  terminal_map_from = ["1","n"]      (HV phase + neutral)
#   to:   bus_lv  terminal_map_to   = ["1","n","2"]  (leg-1, center-tap, leg-2)
#   N = v_nom_from / v_nom_to  (v_nom_to is the 120 V leg rating)
#
#   A fixed ratio with nonzero arms stamps the exact 5×5 coupled-coil Yprim. A
#   free tap, a zero arm or a near-singular star uses the T-model derived from
#   that same Yprim: HV arm Z1 = (N/N0)²(R1+jX1), leg-1 arm Z2 = R2+jX2, leg-2
#   arm Z3 = R3+jX3 (defaults to Z2). The shared Z1·I_s term couples the legs, so
#   unequal leg currents give unequal leg voltages.
#
#   Voltage (HV-side form; winding 3 reversed at the center tap):
#     V_hv − N·v1 = Z1·I_s − N·Z2·I_leg1,   v1 = V_lv[1] − V_lv[n]
#     V_hv − N·v2 = Z1·I_s + N·Z3·I_leg2,   v2 = V_lv[n] − V_lv[2]
#   (see the T-model core in _add_center_tap_transformer! for the exact rows)
#
#   Current (power conservation, normalized coordinates):
#     N·(S_from/S_to)·I_s + I_leg1_series − I_leg2 = 0
#
#   Center-tap KCL (n terminal, not a floating node):
#     I_n + I_leg1 + I_leg2 = 0
#
#   KCL uses total winding-terminal currents; leg 1 includes legacy excitation.
#
# ── wye_delta (Yd) ─────────────────────────────────────────────────────────
#   Wye side (from) : n_ph phase terminals + 1 neutral
#   Delta side (to) : n_ph terminals
#   N = v_nom_from / v_nom_to  (both v_nom are phase-to-phase voltages)
#   n_eff = √3 / N             (delta coil volts per wye coil volt)
#
#   Voltage (k = 1..n_ph, k_next = k%n_ph + 1):
#     vr_del[k] - vr_del[k_next] = n_eff * (vr_wye_ph[k] - vr_wye_neutral)
#
#   Current (T^T of voltage transform, power-conservative):
#     n_eff * (S_delta/S_wye) * cr_xf[del,k]
#       = cr_xf[wye,ph_k] - cr_xf[wye,ph_{k_prev}]
#
#   Neutral KCL at transformer star point:
#     cr_xf[wye,neutral] + Σ_k cr_xf[wye,ph_k] = 0
#
# ── delta_wye (Dy) ─────────────────────────────────────────────────────────
#   Symmetric to wye_delta with from↔to swapped; n_eff = N * √3.

# Every winding states its nominal voltage, except on a regulator, whose ratio
# comes from its `tap_ratio`. The turns ratio is the ratio of these voltages, so
# a missing one has no default: any substitute is a different transformer.
# Malformed collections and records are left to `_validate_native_transformers`.
function _validate_transformer_nominal_voltages(net)
    check(record, field, owner) = begin
        v = get(record, field, nothing)
        v isa Real && !(v isa Bool) || throw(ArgumentError(
            "$owner: $field must be an explicit positive nominal voltage in volts, got " *
            "$(v === nothing ? "none" : repr(v)); the turns ratio is undefined without it."))
    end
    for (subtype, devices) in get(net, "transformer", Dict())
        devices isa AbstractDict && subtype in BMOPFTools.TRANSFORMER_SUBTYPES || continue
        subtype in BMOPFTools.GALVANIC_CONTINUOUS_SUBTYPES && continue
        for (tid, xf) in devices
            xf isa AbstractDict || continue
            if subtype == "n_winding"
                windings = get(xf, "windings", nothing)
                windings isa AbstractVector || continue
                for (k, w) in enumerate(windings)
                    w isa AbstractDict && check(w, "v_nom", "Transformer '$tid' winding $k")
                end
            else
                foreach(f -> check(xf, f, "Transformer '$tid'"), ("v_nom_from", "v_nom_to"))
            end
        end
    end
end

# The leakage matrix and the delta coils of an `n_winding` unit are read with
# defaults, so an unstated coupling would solve as a different transformer.
function _validate_nwinding_couplings(net)
    devices = get(get(net, "transformer", Dict()), "n_winding", nothing)
    devices isa AbstractDict || return
    for (tid, xf) in devices
        xf isa AbstractDict && BMOPFTools._check_nw_couplings("Transformer '$tid'", xf)
    end
end

# Native transformer ownership is fixed by the build-spec contract. Validate
# even unknown-only collections, which otherwise have no native family IDs.
function _validate_native_transformers(net)
    buses = get(net, "bus", Dict())
    nlabels = BMOPFTools._neutral_labels(net)
    for (subtype, devices) in get(net, "transformer", Dict())
        devices isa AbstractDict || throw(ArgumentError("Transformer collection '$subtype' must be a dictionary."))
        isempty(devices) && continue
        subtype in BMOPFTools.TRANSFORMER_SUBTYPES || throw(ArgumentError(
            "Unsupported native transformer subtype '$subtype'."))
        for (tid, xf) in devices
            xf isa AbstractDict || throw(ArgumentError("Transformer '$tid' must be a dictionary."))
            _validate_magnitude_fields(xf, "Transformer '$tid'")
            # One rule for every builder and for validation
            # (E.DOM.XFMR_NEUTRAL_UNSUPPORTED): refuse a neutral impedance that
            # this subtype or this side cannot ground.
            BMOPFTools._check_xfmr_neutral_grounding(tid, xf, subtype, nlabels)
            # Malformed tap bounds used to fix the tap silently; refuse them
            # with the rule validation reports (E.DOM.XFMR_TAP_BOUNDS_INVALID).
            tap_issues = BMOPFTools._xfmr_tap_bound_issues(subtype, xf)
            isempty(tap_issues) || throw(ArgumentError(
                BMOPFTools._xfmr_tap_bound_message(tid, subtype, first(tap_issues))))
            # Likewise a stored tap that defines no turns ratio
            # (E.DOM.XFMR_TAP_INVALID); a zero regulator tap used to be read as 1.
            tap_issues = BMOPFTools._xfmr_tap_value_issues(subtype, xf)
            isempty(tap_issues) || throw(ArgumentError(
                BMOPFTools._xfmr_tap_value_message(tid, subtype, first(tap_issues))))
            if subtype == "n_winding"
                windings = get(xf, "windings", nothing)
                windings isa AbstractVector && length(windings) >= 2 || throw(ArgumentError(
                    "n_winding transformer '$tid' needs at least two windings."))
                phase_count = nothing
                for (k, w) in enumerate(windings)
                    w isa AbstractDict || throw(ArgumentError("Transformer '$tid' winding $k must be a dictionary."))
                    _validate_magnitude_fields(w, "Transformer '$tid' winding $k")
                    for field in ("i_max", "s_max")
                        value = get(w,field,nothing)
                        value === nothing || value isa Real || throw(ArgumentError(
                            "Transformer '$tid' winding $k: $field must be a scalar cap."))
                    end
                    _check_square_scale(w["v_nom"], "Transformer '$tid' winding $k nominal voltage")
                    uppercase(string(get(w,"configuration","WYE"))) in ("WYE","DELTA") ||
                        throw(ArgumentError("Transformer '$tid' winding $k: unsupported configuration."))
                    tm = get(w,"terminal_map",String[])
                    declared = get(get(buses,get(w,"bus",""),Dict()),"terminal_names",String[])
                    tm isa AbstractVector && !isempty(tm) && length(unique(tm)) == length(tm) && all(t -> t in declared,tm) ||
                        throw(ArgumentError("Transformer '$tid' winding $k: invalid terminal map."))
                    # A two-terminal map is one coil, first terminal to second,
                    # with any labels; longer maps are read by label.
                    single_coil = length(tm) == 2
                    BMOPFTools._nw_native_map(string.(tm)) || throw(ArgumentError(
                        "Transformer '$tid' winding $k: $(BMOPFTools._NW_MAP_DOMAIN); got $(repr(string.(tm)))."))
                    phases, neutral = BMOPFTools._nw_phase_terminals(string.(tm))
                    count = length(phases)
                    count > 0 && (phase_count === nothing || phase_count == count) ||
                        throw(ArgumentError("Transformer '$tid': each winding must have the same positive phase count."))
                    phase_count = count
                    if !single_coil && uppercase(string(get(w,"configuration","WYE"))) == "DELTA"
                        count >= 2 && neutral === nothing || throw(ArgumentError(
                            "Transformer '$tid' winding $k: DELTA needs at least two phases and no neutral."))
                    end
                end
                continue
            end
            for field in ("v_nom_from", "v_nom_to")
                # Absent only on a regulator: `_validate_transformer_nominal_voltages`.
                v = get(xf, field, nothing)
                v === nothing || _check_square_scale(v, "Transformer '$tid'.$field")
            end
            fr, to = get(xf,"terminal_map_from",String[]), get(xf,"terminal_map_to",String[])
            for (side, tm) in (("from",fr), ("to",to))
                declared = get(get(buses, get(xf,"bus_$side",""), Dict()), "terminal_names", String[])
                tm isa AbstractVector && !isempty(tm) && length(unique(tm)) == length(tm) &&
                    all(t -> t in declared, tm) || throw(ArgumentError(
                        "Transformer '$tid': $side map must contain distinct declared bus terminals."))
            end
            if subtype == "center_tap"
                length(fr) == 2 && length(to) == 3 || throw(ArgumentError(
                    "center_tap '$tid' requires two from terminals and three to terminals."))
            elseif subtype in ("wye_delta", "delta_wye")
                wye, delta = subtype == "wye_delta" ? (fr,to) : (to,fr)
                BMOPFTools._check_yd_three_phase(tid, wye, delta; nlabels)
            elseif subtype == "open_delta_regulator"
                connection = uppercase(strip(string(get(xf,"connection",""))))
                haskey(_OPEN_DELTA_PAIRS, connection) || throw(ArgumentError(
                    "open_delta_regulator '$tid': unsupported connection '$connection'."))
                all(tm -> length(_phase_positions(tm,nlabels)) == 3, (fr,to)) ||
                    throw(ArgumentError("open_delta_regulator '$tid' needs three phase conductors on each side."))
            elseif subtype == "single_phase_autotransformer"
                all(tm -> length(BMOPFTools._xfmr_winding_pairs(tm,nlabels)) == 1, (fr,to)) ||
                    throw(ArgumentError("single_phase_autotransformer '$tid' needs exactly one winding on each side."))
                foreach(tm -> BMOPFTools._check_regulator_coil_orientation(tid, tm, nlabels), (fr, to))
                BMOPFTools._check_regulator_earth_reference(net, tid, xf, nlabels)
            elseif subtype == "single_phase"
                count = length(BMOPFTools._xfmr_winding_pairs(fr,nlabels))
                count > 0 && count == length(BMOPFTools._xfmr_winding_pairs(to,nlabels)) || throw(ArgumentError(
                        "single_phase '$tid': winding counts must match."))
            end
        end
    end
    return nothing
end

"""
    _add_transformer_constraints!(model, net, vars, kcl_r, kcl_i)

Dispatch transformer constraints for all subtypes in the network:
- `single_phase` → `_add_yy_transformer!` (per-phase YY with Γ-model losses)
- `center_tap`   → `_add_center_tap_transformer!` (split-phase, coupled-coil primitive admittance)
- `wye_delta`    → `_add_yd_transformer!` with `wye_is_from=true`
- `delta_wye`    → `_add_yd_transformer!` with `wye_is_from=false`
"""
function _add_transformer_constraints!(model, net, vars, kcl_r, kcl_i;
                                       grounded::Set{Tuple{String,String}}=Set{Tuple{String,String}}(),
                                       branch_inj=nothing,
                                       constraint_context=nothing)
    vr = vars[:vr]; vi = vars[:vi]
    cr_xf = vars[:cr_xf]; ci_xf = vars[:ci_xf]
    tapd  = get(vars, :tap, Dict{Any,Any}())
    xfmr_dict = get(net, "transformer", Dict())
    nlabels = BMOPFTools._neutral_labels(net)
    # Per-winding coil apparent-power auxiliaries (P, Q), registered by the
    # nameplate cap so the result writer can report the solved |S| without
    # reconstructing coil voltages. Keyed (tid, "fr"/"to", winding-index).
    s_coil = get!(vars, :s_coil_xf, Dict{Any,Any}())

    for (tid, xfmr) in get(xfmr_dict, "single_phase", Dict())
        _add_yy_transformer!(model, tid, xfmr, vr, vi, cr_xf, ci_xf, kcl_r, kcl_i;
                              tap=get(tapd, tid, nothing), branch_inj=branch_inj,
                              scoil=s_coil, nlabels=nlabels,
                              constraint_context=constraint_context)
    end
    for (tid, xfmr) in get(xfmr_dict, "center_tap", Dict())
        _add_center_tap_transformer!(model, tid, xfmr, vr, vi, cr_xf, ci_xf, kcl_r, kcl_i;
                              tap=get(tapd, tid, nothing), branch_inj=branch_inj,
                              scoil=s_coil, constraint_context=constraint_context)
    end

    for (tid, xfmr) in get(xfmr_dict, "wye_delta", Dict())
        _add_yd_transformer!(model, tid, xfmr, vr, vi, cr_xf, ci_xf, kcl_r, kcl_i;
                              wye_is_from=true, tap=get(tapd, tid, nothing),
                              branch_inj=branch_inj, scoil=s_coil, nlabels=nlabels,
                              constraint_context=constraint_context, vars=vars)
    end
    for (tid, xfmr) in get(xfmr_dict, "delta_wye", Dict())
        _add_yd_transformer!(model, tid, xfmr, vr, vi, cr_xf, ci_xf, kcl_r, kcl_i;
                              wye_is_from=false, tap=get(tapd, tid, nothing),
                              branch_inj=branch_inj, scoil=s_coil, nlabels=nlabels,
                              constraint_context=constraint_context, vars=vars)
    end

    redundant_bonds = _redundant_regulator_bonds(xfmr_dict, nlabels, grounded)
    for (tid, xfmr) in get(xfmr_dict, "single_phase_autotransformer", Dict())
        _add_autotransformer!(model, tid, xfmr, vr, vi, cr_xf, ci_xf, kcl_r, kcl_i;
                              redundant_bond=tid in redundant_bonds,
                              tap=get(tapd, tid, nothing), branch_inj=branch_inj,
                              scoil=s_coil, nlabels=nlabels,
                              constraint_context=constraint_context)
    end
    for (tid, xfmr) in get(xfmr_dict, "open_delta_regulator", Dict())
        _add_open_delta_regulator!(model, tid, xfmr, vr, vi, cr_xf, ci_xf, kcl_r, kcl_i;
                              redundant_bond=tid in redundant_bonds,
                              tap=tapd, branch_inj=branch_inj, scoil=s_coil,
                              nlabels=nlabels,
                              constraint_context=constraint_context)
    end
    # n_winding is built by a separate pass (`_add_nwinding_constraints!`). Any
    # OTHER key under `transformer` is an unmodeled subtype whose devices would
    # be silently absent from KCL — surface it loudly rather than drop it.
    known = Set(BMOPFTools.TRANSFORMER_SUBTYPES)
    recognized = join(BMOPFTools.TRANSFORMER_SUBTYPES, ", ")
    for (subtype, sub) in xfmr_dict
        (subtype in known || !(sub isa Dict) || isempty(sub)) && continue
        throw(ArgumentError("OPF: transformer subtype '$subtype' is unsupported. Recognized subtypes: $recognized."))
    end
end

# Per-transformer KCL-add closure: records into the branch-loss ledger under
# ("transformer", tid) while forwarding to the shared accumulator. Each subtype
# builder binds `kadd = _xf_kadd(kcl_r, kcl_i, branch_inj, tid)` and uses it in
# place of `_kcl_add!(kcl_r, kcl_i, ...)` so every terminal injection (phases and
# neutral, both winding sides) is captured for the S_from+S_to loss identity.
_xf_kadd(kcl_r, kcl_i, branch_inj, tid) =
    (bus, terminal, cr, ci) -> _kcl_add!(kcl_r, kcl_i, bus, terminal, cr, ci;
                                         ledger=branch_inj, entry=("transformer", tid))

# ── YY (per-phase) ──────────────────────────────────────────────────────────

"""
    _add_yy_transformer!(model, tid, xfmr, vr, vi, cr_xf, ci_xf, kcl_r, kcl_i)

Add per-phase wye-wye (YY) transformer constraints using a Γ-equivalent model.

`cr_xf[(tid,"fr",k)]` / `ci_xf[(tid,"fr",k)]` are the **series** (ideal-core)
currents.  The TO-side terminal current is series + magnetizing shunt:

  I_term_to = I_series_to + I_mag,   I_mag = (G + jB) · V_to_coil

where `G = g_no_load`, `B = b_no_load` are the total no-load admittance (S)
referred to the TO side (OpenDSS places the exciting branch on winding 2 —
verified against its Yprim), shared equally across the `n_c` per-phase pairs.

Series impedance (Ω), referred to the from side (Γ convention):

  R = r_series_from + N² · r_series_to
  X = x_series_from + N² · x_series_to

Voltage constraints (replaces ideal `V_fr = N·V_to`):

  vr_fr − N·vr_to = R·cr_series − X·ci_series
  vi_fr − N·vi_to = R·ci_series + X·cr_series

Current coupling (ideal core, unchanged):

  N·I_series_fr + I_to = 0

KCL contributions use the terminal current (series + shunt).
`i_max_from` limits the terminal current; `i_max_to` limits `I_to`.

When all loss parameters are absent or zero the model collapses to the
previous ideal transformer.

`r/x_neutral_from` / `r/x_neutral_to` (OpenDSS rneut/xneut) add an internal
neutral-grounding branch y_n = 1/(R_n+jX_n) from the side's shared neutral
terminal to earth (verified against OpenDSS Yprim — the neutral-node diagonal
gains exactly y_n).
"""
function _add_yy_transformer!(model, tid, xfmr, vr, vi, cr_xf, ci_xf, kcl_r, kcl_i;
                              tap=nothing, branch_inj=nothing, scoil=nothing,
                              nlabels, constraint_context=nothing)
    register(family, index, cref) = _register_semantic_constraint!(
        constraint_context, family, index, cref)
    kadd = _xf_kadd(kcl_r, kcl_i, branch_inj, tid)
    b_fr       = get(xfmr, "bus_from", "")
    b_to       = get(xfmr, "bus_to",   "")
    tmfr       = Vector{String}(get(xfmr, "terminal_map_from", String[]))
    tmto       = Vector{String}(get(xfmr, "terminal_map_to",   String[]))
    # Effective from→to ratio N. Fixed: N0·tap multiplier (default 1.0, so legacy
    # data is unchanged). Free: the tap variable (= N), warm-started at N0·tap.
    N0         = _xfmr_turns_ratio(xfmr)
    current_from_factor = Float64(get(
        xfmr, "_current_coupling_from_factor", 1.0))
    N          = tap === nothing ? N0 * BMOPFTools._xfmr_tap_mult(xfmr) : tap
    # Each winding spans a terminal pair (p, q): line-to-neutral when a neutral
    # terminal is present (q = neutral, shared by all phases), line-to-line for a
    # two-terminal map with no neutral (q = the other phase), or phase-to-ground
    # otherwise. The winding voltage and the no-load shunt are both taken across
    # (V_p − V_q), and the series/shunt return current closes at q.
    pairs_fr   = BMOPFTools._xfmr_winding_pairs(tmfr, nlabels)
    pairs_to   = BMOPFTools._xfmr_winding_pairs(tmto, nlabels)
    n_c        = min(length(pairs_fr), length(pairs_to))
    i_max_fr   = Float64.(get(xfmr, "i_max_from", Float64[]))
    i_max_to_v = Float64.(get(xfmr, "i_max_to",   Float64[]))
    # Per-phase share of the nameplate (VA, per-unitized upstream). n_c windings
    # carry the total 3-phase rating, so each coil is rated s_rating / n_c. The
    # OPF enforces it; solve_pf builds it report-only.
    s_rating   = Float64(get(xfmr, "s_rating", 0.0))
    s_per      = (s_rating > 0.0 && n_c > 0) ? s_rating / n_c : 0.0

    # Series impedance referred to the from side (Ω). Zero when absent.
    r_fr = Float64(get(xfmr, "r_series_from", 0.0))
    x_fr = Float64(get(xfmr, "x_series_from", 0.0))
    r_to = Float64(get(xfmr, "r_series_to",   0.0))
    x_to = Float64(get(xfmr, "x_series_to",   0.0))
    # To-side-referred leakage (constant). An OLTC changes the from-winding turns,
    # so the from-referred leakage scales with tap²; referred to the TO side it is
    # tap-independent: R' = r_to + r_fr/N0², X' = x_to + x_fr/N0². This matches the
    # OpenDSS turns-scaled Yprim and, combined with the coupling N·Is = −I_to, keeps
    # the voltage drop degree-2 in N (see the constraint below). At N = N0 it is
    # identical to the legacy R = r_fr + N0²·r_to form.
    invN0sq = N0 == 0.0 ? 0.0 : 1.0 / N0^2
    # When the two sides use different power bases, referring the from-side
    # impedance into to-side coordinates contributes the reciprocal power-base
    # ratio in addition to the turns-ratio square.
    to_from_power_factor = inv(current_from_factor)
    Rp = r_to + to_from_power_factor * r_fr * invN0sq
    Xp = x_to + to_from_power_factor * x_fr * invN0sq

    # No-load (magnetizing) admittance (S), split equally per winding. OpenDSS
    # places the exciting branch across winding 2 (the TO coil), referred to
    # winding 2's coil voltage — verified against its Yprim. `g/b_no_load` are
    # therefore on the to-side base (`from_dss` derives them there).
    G_total = Float64(get(xfmr, "g_no_load", 0.0))
    B_total = Float64(get(xfmr, "b_no_load", 0.0))
    G = n_c > 0 ? G_total / n_c : 0.0
    B = n_c > 0 ? B_total / n_c : 0.0

    has_series = (r_fr != 0.0 || x_fr != 0.0 || r_to != 0.0 || x_to != 0.0)
    has_shunt  = (G != 0.0 || B != 0.0)

    # Winding neutral grounding impedance (OpenDSS rneut/xneut): a grounding
    # branch y_n = 1/(R_n + jX_n) from the side's shared neutral TERMINAL to
    # earth, INTERNAL to the transformer (verified against OpenDSS's Yprim: the
    # neutral-node diagonal gains exactly y_n). Stand-alone transformer
    # property — external groundings stay on buses/shunts. Applies only when
    # the side actually has a shared neutral terminal (L-N maps).
    # The grounded terminal is each side's return end (the second terminal of
    # a two-terminal coil, so a polarity-reversed coil grounds its phase end).
    # Absent fields: no branch. An explicit zero impedance is a solid ground,
    # built as a perfectly grounded terminal (`_grounded_terminals`), so nothing
    # is stamped. A side with no return terminal has coils to ground, already a
    # solid ground, so a zero there is consistent; a finite value is refused
    # (`_check_xfmr_neutral_grounding`, the rule the admittance primitive uses).
    BMOPFTools._check_xfmr_neutral_grounding(tid, xfmr, "single_phase", nlabels)
    n_pos_fr = BMOPFTools._xfmr_return_pos(tmfr, nlabels)
    n_pos_to = BMOPFTools._xfmr_return_pos(tmto, nlabels)
    for (side, n_pos) in (("from", n_pos_fr), ("to", n_pos_to))
        b, tm = side == "from" ? (b_fr, tmfr) : (b_to, tmto)
        yn = BMOPFTools._xfmr_neutral_grounding(xfmr, side)
        yn isa Complex || continue
        Gn  = real(yn); Bn = imag(yn)       # y_n = 1/(R_n + jX_n)
        t_n = tm[n_pos]
        igr = @expression(model, Gn * vr[(b, t_n)] - Bn * vi[(b, t_n)])
        igi = @expression(model, Gn * vi[(b, t_n)] + Bn * vr[(b, t_n)])
        kadd(b, t_n, -igr, -igi)
    end

    # Winding voltage V_p − V_q (q absent → reference ground, i.e. V_p).
    _vpair(b, tp, tq) = tq === nothing ?
        (vr[(b, tp)], vi[(b, tp)]) :
        (@expression(model, vr[(b, tp)] - vr[(b, tq)]),
         @expression(model, vi[(b, tp)] - vi[(b, tq)]))

    for k in 1:n_c
        (p_fr, q_fr) = pairs_fr[k]
        (p_to, q_to) = pairs_to[k]
        t_p_fr = tmfr[p_fr]; t_q_fr = q_fr === nothing ? nothing : tmfr[q_fr]
        t_p_to = tmto[p_to]; t_q_to = q_to === nothing ? nothing : tmto[q_to]

        vr_fr, vi_fr = _vpair(b_fr, t_p_fr, t_q_fr)
        vr_to, vi_to = _vpair(b_to, t_p_to, t_q_to)
        Isr = cr_xf[(tid,"fr",k)]; Isi = ci_xf[(tid,"fr",k)]
        Itr = cr_xf[(tid,"to",k)]; Iti = ci_xf[(tid,"to",k)]

        # Voltage: (V_p_fr − V_q_fr) − N·(V_p_to − V_q_to) = Z·I_series. Using the
        # ideal coupling N·I_series = −I_to and the tap²-scaled (to-referred) leakage
        # R'/X', the drop collapses to −N·(R'·I_to ∓ X'·I_to): degree-2 in N, with the
        # cubic/tap² terms eliminated. At N = N0 this equals the legacy
        # R = r_fr + N0²·r_to stamping exactly.
        if has_series
            register(:transformer_voltage_real, (tid, "fr", k),
                @constraint(model, vr_fr - N * vr_to == -N * (Rp * Itr - Xp * Iti)))
            register(:transformer_voltage_imag, (tid, "fr", k),
                @constraint(model, vi_fr - N * vi_to == -N * (Rp * Iti + Xp * Itr)))
        else
            _record_ideal_transformer_row!(model, "Transformer '$tid' winding $k",
                vr[(b_fr, t_p_fr)], t_q_fr === nothing ? nothing : vr[(b_fr, t_q_fr)],
                vr[(b_to, t_p_to)], t_q_to === nothing ? nothing : vr[(b_to, t_q_to)], N)
            register(:transformer_voltage_real, (tid, "fr", k),
                @constraint(model, vr_fr == N * vr_to))
            register(:transformer_voltage_imag, (tid, "fr", k),
                @constraint(model, vi_fr == N * vi_to))
        end

        # Ideal-core current coupling in side-local current coordinates.
        # With I_base=S_base/V_base, the physical N·I_fr + I_to = 0 becomes
        # N_model·(S_base,fr/S_base,to)·i_fr + i_to = 0. The factor is one for
        # classic per-unit and SI coordinates.
        register(:transformer_current_coupling_real, (tid, k),
            @constraint(model, current_from_factor * N * Isr + Itr == 0))
        register(:transformer_current_coupling_imag, (tid, k),
            @constraint(model, current_from_factor * N * Isi + Iti == 0))

        # From-side terminal current = series only (the magnetizing branch is on
        # the to side now). Inject −I at p and +I at q so the return closes at q.
        kadd(b_fr, t_p_fr, -Isr, -Isi)
        t_q_fr !== nothing && kadd(b_fr, t_q_fr, Isr, Isi)
        if length(i_max_fr) >= k
            register(:transformer_current_thermal, (tid, "from", k),
                _soc_norm!(model, Isr, Isi, i_max_fr[k]))
            _limit_current_box!(Isr, Isi, i_max_fr[k])
        end

        # Nameplate apparent-power cap on the from (winding-1) coil: the coil
        # voltage (phase-to-neutral / line-to-line) is never ≈0, so unlike a
        # ground-referenced conductor power this cap is well-posed. Per-phase
        # share of the total nameplate = s_rating / n_c.
        if s_per > 0.0
            _apparent_power_limit!(model, vr_fr, vi_fr, Isr, Isi, s_per;
                                   base_name = "$(tid)_w1_$(k)",
                                   ledger = scoil, key = (tid, "fr", k),
                                   register_constraint=(family, cref) -> register(
                                       Symbol("transformer_", family),
                                       (tid, "from", k), cref))
        end

        # To-side terminal current = series + magnetizing shunt across the TO
        # coil (V_p_to − V_q_to). Inject −I at p and +I at q (return at q).
        if has_shunt
            icr_mag = @expression(model,  G * vr_to - B * vi_to)
            ici_mag = @expression(model,  G * vi_to + B * vr_to)
            icr_term = @expression(model, Itr + icr_mag)
            ici_term = @expression(model, Iti + ici_mag)
            kadd(b_to, t_p_to, -icr_term, -ici_term)
            t_q_to !== nothing && kadd(b_to, t_q_to, icr_term, ici_term)
            length(i_max_to_v) >= k &&
                register(:transformer_current_thermal, (tid, "to", k),
                    _soc_norm!(model, icr_term, ici_term, i_max_to_v[k]))
        else
            kadd(b_to, t_p_to, -Itr, -Iti)
            t_q_to !== nothing && kadd(b_to, t_q_to, Itr, Iti)
            if length(i_max_to_v) >= k
                register(:transformer_current_thermal, (tid, "to", k),
                    _soc_norm!(model, Itr, Iti, i_max_to_v[k]))
                _limit_current_box!(Itr, Iti, i_max_to_v[k])
            end
        end
    end
end

# ── Center-tap (split-phase) ────────────────────────────────────────────────

"""
    _add_center_tap_transformer!(model, tid, xfmr, vr, vi, cr_xf, ci_xf, kcl_r, kcl_i)

Add constraints for a center-tap (North American split-phase) transformer.

Terminal conventions (from the BMOPF spec arity (2,3)):
  from: `terminal_map_from = ["t_ph", "t_n"]`   — HV phase + neutral
  to:   `terminal_map_to   = ["t1",  "tn", "t2"]` — LV leg-1, center-tap, leg-2

Variable index mapping:
  `cr_xf[(tid,"fr",1)]` — HV series current (into phase terminal)
  `cr_xf[(tid,"fr",2)]` — HV mirrored neutral return (minus HV phase current)
  `cr_xf[(tid,"to",1)]` — LV leg-1 terminal current (includes legacy excitation)
  `cr_xf[(tid,"to",2)]` — LV center-tap current I_n (KCL balance at neutral)
  `cr_xf[(tid,"to",3)]` — LV leg-2 current  (flows through winding-3 resistance)

Physics (coupled-coil / primitive-admittance model):

  The split-phase transformer is a genuine 3-winding transformer — winding 1 is
  the HV coil (t_ph→t_n); windings 2 and 3 are the two LV half-windings with
  opposite terminal polarity (winding 2: t1→tn, winding 3: tn→t2). The two
  half-windings are tightly coupled on the shared core, so a per-leg decoupled
  voltage drop (which omits the mutual term) lets the legs spread apart under
  load. Instead we impose the OpenDSS-consistent 5×5 primitive admittance
  reconstructed from the symmetric star leakage arms:

    R1 = r_series_from, X1 = x_series_from  (HV winding star arm, HV side)
    R2 = r_series_to,   X2 = x_series_to    (each LV winding star arm, LV side)
    y1 = N²/(R1+jX1),  y2 = 1/(R2+jX2),  Y3 = star-reduce(y1, y2, y2)
    Yp = Cᵀ Y3 C  over nodes [t_ph, t_n, t1, tn, t2]

  with the connection matrix C mapping node voltages to winding voltages:
    winding 1: (V_t_ph − V_t_n)/N
    winding 2:  V_t1 − V_tn          (dotted at leg 1)
    winding 3:  V_tn − V_t2          (dotted at the center tap)

  The `x_series_*` data must hold the STAR arms (not XHL/2). From an OpenDSS
  3-winding short-circuit set they are, for a symmetric center tap (X2=X3):
    X1_star = (XHL + XHT − XLT)/2,  X2_star = (XHL + XLT − XHT)/2
  (`from_dss` reconstructs these from PowerIO's `pmd` export.) This Yp matches
  OpenDSS's transformer Yprim to machine precision (see `_yprim_center_tap`).

  The element current into each of the 5 nodes is I = Yp·V; the per-winding
  current variables are pinned to those injections so `i_max` limits and the
  result/loss writer see physical currents. The implied relations are the
  ampere-turn N·I_s + I_leg1_series − I_leg2 = 0 and the center-tap KCL
  I_n + I_leg1 + I_leg2 = 0.

  With distinct zone power bases, the primitive is assembled in a common
  primary-power coordinate and its secondary current rows are transformed to
  the secondary current base. The normalized Yp is then generally nonsymmetric
  even though the dimensional primitive remains reciprocal.

  For an ideal core (zero series impedance) Yp is singular, so both legs are
  pinned directly to V_hv/N (winding 3 dotted at the center tap) and the
  ampere-turn / center-tap KCL route the currents.

  Legacy no-load shunt (G+jB) across LV leg 1. Both formulations expose total
  winding-terminal currents including this shunt. Internal leakage/core equations
  subtract excitation to recover series currents. Separate neutral-to-earth
  branches are not included in the winding-current ratings.

  Winding neutral grounding (OpenDSS rneut/xneut): `r/x_neutral_from` grounds the HV
  neutral through y_n = 1/(R_n+jX_n); `r/x_neutral_to` grounds the LV center-tap
  neutral. Accepted for OpenDSS compatibility (a future data-cleanup pass should
  reify it as an explicit external shunt).
"""
function _add_center_tap_transformer!(model, tid, xfmr, vr, vi, cr_xf, ci_xf, kcl_r, kcl_i;
                                      tap=nothing, branch_inj=nothing, scoil=nothing,
                                      constraint_context=nothing)
    register(family, index, cref) = _register_semantic_constraint!(
        constraint_context, family, index, cref)
    kadd = _xf_kadd(kcl_r, kcl_i, branch_inj, tid)
    b_fr       = get(xfmr, "bus_from", "")
    b_to       = get(xfmr, "bus_to",   "")
    tmfr       = Vector{String}(get(xfmr, "terminal_map_from", String[]))
    tmto       = Vector{String}(get(xfmr, "terminal_map_to",   String[]))
    # Effective HV→LV-leg ratio N. Fixed: N0·tap multiplier (default 1.0, so legacy
    # data is unchanged). Free: the tap variable IS N (= N0·tap), warm-started at N0.
    N0         = _xfmr_turns_ratio(xfmr)
    N          = tap === nothing ? N0 * BMOPFTools._xfmr_tap_mult(xfmr) : tap
    current_from_factor = Float64(get(
        xfmr, "_current_coupling_from_factor", 1.0))
    i_max_fr   = Float64.(get(xfmr, "i_max_from", Float64[]))
    i_max_to_v = Float64.(get(xfmr, "i_max_to",   Float64[]))
    # Split-phase: the single HV coil carries the whole nameplate (VA, p.u.),
    # and each LV half winding half of it (IEEE C57.12.00-2021 Table 7), in the
    # LV power coordinate.
    s_per      = Float64(get(xfmr, "s_rating", 0.0))
    s_leg      = Float64(get(xfmr, "_s_rating_to_pu", s_per)) / 2

    # Require exactly 2 HV and 3 LV terminals.
    length(tmfr) == 2 && length(tmto) == 3 || begin
        throw(ArgumentError("center_tap '$tid': expected two from terminals and three to terminals."))
    end

    t_fr_ph = tmfr[1]; t_fr_n  = tmfr[2]   # HV phase, HV neutral
    t_lv_1  = tmto[1]; t_lv_n  = tmto[2]; t_lv_2 = tmto[3]  # leg-1, center-tap, leg-2

    # Half-winding caps: each LV leg's coil power |v_leg · conj(I_leg)| is at
    # most half the nameplate. Leg 2 is dotted at the center tap; the sign does
    # not change the magnitude.
    function cap_legs!()
        s_leg > 0.0 || return nothing
        for (k, a, b, ir, ii) in ((1, t_lv_1, t_lv_n, Il1r, Il1i), (3, t_lv_n, t_lv_2, Il2r, Il2i))
            _apparent_power_limit!(model,
                @expression(model, vr[(b_to, a)] - vr[(b_to, b)]),
                @expression(model, vi[(b_to, a)] - vi[(b_to, b)]),
                ir, ii, s_leg; base_name = "$(tid)_lv$(k)",
                ledger = scoil, key = (tid, "to", k),
                register_constraint=(family, cref) -> register(
                    Symbol("transformer_", family), (tid, "to", k), cref))
        end
        nothing
    end

    # Winding impedances in their own-side units (Ω).
    # r_series_from / x_series_from  — HV winding (Ω, HV-side)
    # r_series_to   / x_series_to    — LV leg 1, winding 2 (Ω, LV-side)
    # r_series_to_2 / x_series_to_2  — LV leg 2, winding 3 (Ω, LV-side);
    #                                  each defaults to its leg-1 value
    R1 = Float64(get(xfmr, "r_series_from", 0.0))
    X1 = Float64(get(xfmr, "x_series_from", 0.0))
    zl1, zl2 = BMOPFTools._center_tap_leg_ohms(xfmr)
    R2, X2 = real(zl1), imag(zl1)
    R3, X3 = real(zl2), imag(zl2)
    # The analytical Yprim path needs BOTH star arms finite: a zero arm makes
    # the coupling partly ideal (y = 1/Z → ∞) and the star reduction would
    # produce NaN. A zero arm is legitimate data (e.g. XHT = XHL + XLT gives an
    # exactly-zero LV arm), so any-zero-arm cases take the T-model branch below,
    # which is linear in the impedances and exact for zero arms.
    arm1 = (R1 != 0.0 || X1 != 0.0)
    arm2 = (R2 != 0.0 || X2 != 0.0) && (R3 != 0.0 || X3 != 0.0)

    # Legacy no-load admittance across winding 2 (the first LV half-winding).
    G = Float64(get(xfmr, "g_no_load", 0.0))
    B = Float64(get(xfmr, "b_no_load", 0.0))

    # HV series current: index 1 on the "fr" side.
    Isr = cr_xf[(tid,"fr",1)];  Isi = ci_xf[(tid,"fr",1)]
    # LV currents: leg-1 = index 1, center-tap = index 2, leg-2 = index 3.
    Il1r = cr_xf[(tid,"to",1)]; Il1i = ci_xf[(tid,"to",1)]
    Il2r = cr_xf[(tid,"to",3)]; Il2i = ci_xf[(tid,"to",3)]
    Inr  = cr_xf[(tid,"to",2)]; Ini  = ci_xf[(tid,"to",2)]

    # Both formulations expose the same rated winding-terminal currents.
    # Each supplied entry caps its own variable, including the HV neutral return.
    # Separate earth branches and normalized external shunts retain their own
    # identities and are not included in these winding-current variables.
    for (side, label, caps, count) in
            (("fr", "from", i_max_fr, 2), ("to", "to", i_max_to_v, 3))
        for k in 1:min(length(caps), count)
            cr = cr_xf[(tid, side, k)]; ci = ci_xf[(tid, side, k)]
            register(:transformer_current_thermal, (tid, label, k),
                _soc_norm!(model, cr, ci, caps[k]))
            _limit_current_box!(cr, ci, caps[k])
        end
    end

    # ── Winding neutral grounding (OpenDSS rneut/xneut) ───────────────────────
    # An internal grounding branch y_n = 1/(R_n + jX_n) from a shared neutral
    # terminal to earth (verified against OpenDSS's Yprim; matches the single_phase
    # and Yd/Dy builders). `r/x_neutral_from` grounds the HV neutral t_fr_n;
    # `r/x_neutral_to` grounds the LV center-tap neutral t_lv_n. Added before the
    # winding-model branch below so it applies to BOTH the fixed Yprim and the
    # free-tap T-model paths (the current sums additively into the same KCL node).
    #
    # NOTE: this is accepted for compatibility with OpenDSS-sourced data; a future
    # data-cleanup pass should express it as an explicit external `shunt` object so
    # the transformer zoo stays simpler (see the data-cleanup notes).
    # An explicit zero impedance is a solid ground, built as a perfectly
    # grounded terminal (`_grounded_terminals`), so nothing is stamped here.
    for (side, b_nt, t_nt) in (("from", b_fr, t_fr_n), ("to", b_to, t_lv_n))
        yn = BMOPFTools._xfmr_neutral_grounding(xfmr, side)
        yn isa Complex || continue
        Gn  = real(yn); Bn = imag(yn)       # y_n = 1/(R_n + jX_n) = G_n + jB_n
        igr = @expression(model, Gn * vr[(b_nt, t_nt)] - Bn * vi[(b_nt, t_nt)])
        igi = @expression(model, Gn * vi[(b_nt, t_nt)] + Bn * vr[(b_nt, t_nt)])
        kadd(b_nt, t_nt, -igr, -igi)        # grounding current leaves the node to earth
    end

    # ── Coupled-coil (primitive-admittance) formulation ───────────────────────
    # The split-phase transformer is a genuine 3-winding transformer: winding 1
    # is the HV coil (t_fr_ph→t_fr_n); windings 2 and 3 are the two LV
    # half-windings, BOTH dotted at the center tap (winding 2: t_lv_1→t_lv_n,
    # winding 3: t_lv_n→t_lv_2). Reconstructing the OpenDSS-consistent 5×5
    # primitive admittance from the star leakage arms captures the mutual
    # coupling between the two half-windings — which a per-leg decoupled voltage
    # drop omits, causing the legs to spread apart under load. This Yprim matches
    # OpenDSS's transformer Yprim to machine precision (see `_yprim_center_tap`).
    #
    # CRITICAL: winding 3 is dotted at the center tap, so its voltage is
    # V(t_lv_n) − V(t_lv_2) (NOT V(t_lv_2) − V(t_lv_n)). The opposite sign makes
    # the two LV legs identical instead of series-aiding, the original bug.
    #
    # This analytical Yprim folds N into y1 = N²/Z1(tap) and C = ±1/N, so it is only
    # used when the ratio is a FIXED number. A free tap (variable N) takes the
    # degree-2 T-model branch below, which is algebraically identical at each N
    # (derived from this same Yprim) but linear-in-leakage so the products stay
    # quadratic for Ipopt. It also requires both star arms nonzero (see arm1/arm2
    # above); a zero arm previously produced y = Inf and NaN-poisoned the stamp.
    #
    # The star reduction also divides by the sum of the referred arm
    # admittances, y1 + y2 + y3. That sum is zero when
    # zh·(zl1 + zl2) + zl1·zl2 = 0 with zh = Z1/N0² (a negative HV arm that
    # cancels the two LV arms in parallel; a passive, lossless set on the
    # realizability boundary). The full secondary voltage is then rigid and no
    # admittance exists, so that case, and its ill-conditioned neighborhood,
    # take the T-model branch too.
    star_singular = false
    if arm1 && arm2
        zh = (R1 + im * X1) / N0^2
        za = current_from_factor * (R2 + im * X2)
        zb = current_from_factor * (R3 + im * X3)
        star_singular = abs(zh * (za + zb) + za * zb) <=
            1e-8 * (abs(zh) * (abs(za) + abs(zb)) + abs(za) * abs(zb))
    end
    if arm1 && arm2 && !star_singular && tap === nothing
        Z1 = (N / N0)^2 * (R1 + im * X1)  # nominal HV ohms, turns-scaled
        # Construct the reciprocal primitive on the HV power base. The stored
        # LV impedance uses the LV power base, so referral to the HV-power
        # coordinate multiplies it by S_HV/S_LV.
        Z2 = current_from_factor * (R2 + im * X2)
        Z3 = current_from_factor * (R3 + im * X3)
        y1 = N^2 / Z1
        y2 = 1.0 / Z2
        y3 = 1.0 / Z3
        Ys = y1 + y2 + y3
        yv = (y1, y2, y3)
        # 3×3 star-equivalent winding admittance (windings [HV, LV1, LV2]).
        Y3 = Matrix{ComplexF64}(undef, 3, 3)
        for a in 1:3, c in 1:3
            Y3[a, c] = a == c ? yv[a] * (Ys - yv[a]) / Ys : -yv[a] * yv[c] / Ys
        end
        # Connection matrix C (3×5) over nodes
        #   [t_fr_ph, t_fr_n, t_lv_1, t_lv_n, t_lv_2]:
        #   winding 1: (V_frph − V_frn)/N ; winding 2: V_lv1 − V_lvn ;
        #   winding 3: V_lvn − V_lv2  (dotted at the center tap).
        C = zeros(ComplexF64, 3, 5)
        C[1, 1] =  1.0 / N; C[1, 2] = -1.0 / N
        C[2, 3] =  1.0;     C[2, 4] = -1.0
        C[3, 4] =  1.0;     C[3, 5] = -1.0
        Yp = transpose(C) * Y3 * C
        # No-load shunt across winding 2 = LV leg 1 (nodes 3-4, the t1-tn coil).
        # OpenDSS places the ENTIRE exciting branch on winding 2 at the per-leg
        # voltage — not on the HV node (verified against its Yprim).
        # The stored shunt uses the LV power base. In the intermediate
        # common-HV-power coordinate its admittance is divided by S_HV/S_LV.
        Y0 = (G + im * B) / current_from_factor
        Yp[3, 3] += Y0; Yp[4, 4] += Y0; Yp[3, 4] -= Y0; Yp[4, 3] -= Y0
        # Convert the three LV terminal-current rows from the common-HV-power
        # coordinate into their native LV current coordinate. With distinct
        # power bases the normalized operator is intentionally nonsymmetric;
        # physical reciprocity belongs to the dimensional primitive.
        Yp[3:5, :] .*= current_from_factor

        node_bt = ((b_fr, t_fr_ph), (b_fr, t_fr_n),
                   (b_to, t_lv_1),  (b_to, t_lv_n), (b_to, t_lv_2))
        # Element current INTO node m: I_m = Σ_k Yp[m,k]·V_k.
        function inj(m)
            er = JuMP.AffExpr(0.0); ei = JuMP.AffExpr(0.0)
            for k in 1:5
                (bk, tk) = node_bt[k]
                g = real(Yp[m, k]); bb = imag(Yp[m, k])
                JuMP.add_to_expression!(er,  g, vr[(bk, tk)])
                JuMP.add_to_expression!(er, -bb, vi[(bk, tk)])
                JuMP.add_to_expression!(ei,  g, vi[(bk, tk)])
                JuMP.add_to_expression!(ei,  bb, vr[(bk, tk)])
            end
            er, ei
        end
        # Pin the per-winding current variables to the nodal injections so the
        # result writer and i_max limits see physical winding currents.
        I2r = cr_xf[(tid,"fr",2)]; I2i = ci_xf[(tid,"fr",2)]
        e1r,e1i = inj(1); e2r,e2i = inj(2); e3r,e3i = inj(3); e4r,e4i = inj(4); e5r,e5i = inj(5)
        register(:transformer_current_pin_real, (tid, "from", 1), @constraint(model, Isr == e1r))
        register(:transformer_current_pin_imag, (tid, "from", 1), @constraint(model, Isi == e1i))
        register(:transformer_current_pin_real, (tid, "from", 2), @constraint(model, I2r == e2r))
        register(:transformer_current_pin_imag, (tid, "from", 2), @constraint(model, I2i == e2i))
        register(:transformer_current_pin_real, (tid, "to", 1), @constraint(model, Il1r == e3r))
        register(:transformer_current_pin_imag, (tid, "to", 1), @constraint(model, Il1i == e3i))
        register(:transformer_current_pin_real, (tid, "to", 2), @constraint(model, Inr == e4r))
        register(:transformer_current_pin_imag, (tid, "to", 2), @constraint(model, Ini == e4i))
        register(:transformer_current_pin_real, (tid, "to", 3), @constraint(model, Il2r == e5r))
        register(:transformer_current_pin_imag, (tid, "to", 3), @constraint(model, Il2i == e5i))
        # KCL: inject −I_m into each bus terminal.
        kadd(b_fr, t_fr_ph, -Isr, -Isi)
        kadd(b_fr, t_fr_n,  -I2r, -I2i)
        kadd(b_to, t_lv_1,  -Il1r, -Il1i)
        kadd(b_to, t_lv_n,  -Inr,  -Ini)
        kadd(b_to, t_lv_2,  -Il2r, -Il2i)
        # Nameplate cap on the HV coil (V_frph − V_frn) · conj(I_s).
        if s_per > 0.0
            _apparent_power_limit!(model,
                @expression(model, vr[(b_fr,t_fr_ph)] - vr[(b_fr,t_fr_n)]),
                @expression(model, vi[(b_fr,t_fr_ph)] - vi[(b_fr,t_fr_n)]),
                Isr, Isi, s_per; base_name = "$(tid)_hv",
                ledger = scoil, key = (tid, "fr", 1),
                register_constraint=(family, cref) -> register(
                    Symbol("transformer_", family), (tid, "from", 1), cref))
        end
        cap_legs!()
        return
    end

    # ── T-model core (free tap, or a zero series star arm) ────────────────────
    # Degree-2 voltage drop derived from the SAME coupled-coil Yprim as the fixed
    # path above: with the HV core EMF E = V_hv − Z1·Is and the star node V* = E/N,
    #   leg1:  V_hv − N·v1 = Z1·Is − N·Z2·Il1
    #   leg2:  V_hv − N·v2 = Z1·Is + N·Z2·Il2   (winding 3 reversed at the center tap)
    # where v1 = V_t1 − V_tn, v2 = V_tn − V_t2, Z1 = (N/N0)²(R1+jX1),
    # Z2 = R2+jX2 (leg 1, LV Ω) and leg 2 uses Z3 = R3+jX3 in place of Z2. The shared Z1·Is term carries the
    # half-winding mutual coupling that the 5×5 Yprim captured. At Z = 0 this
    # collapses to the ideal V_hv = N·v1 = N·v2. Eliminating N·Is by current
    # coupling below keeps the constraint set quadratic for a free tap.
    vr_hv = @expression(model, vr[(b_fr, t_fr_ph)] - vr[(b_fr, t_fr_n)])
    vi_hv = @expression(model, vi[(b_fr, t_fr_ph)] - vi[(b_fr, t_fr_n)])
    vr_l1 = @expression(model, vr[(b_to, t_lv_1)] - vr[(b_to, t_lv_n)])
    vi_l1 = @expression(model, vi[(b_to, t_lv_1)] - vi[(b_to, t_lv_n)])
    vr_l2 = @expression(model, vr[(b_to, t_lv_n)] - vr[(b_to, t_lv_2)])
    vi_l2 = @expression(model, vi[(b_to, t_lv_n)] - vi[(b_to, t_lv_2)])
    # Subtract the winding-2 excitation for the series/core equations only.
    # At the neutral it has the opposite sign, leaving total LV KCL unchanged.
    Il1sr = @expression(model, Il1r - (G * vr_l1 - B * vi_l1))
    Il1si = @expression(model, Il1i - (G * vi_l1 + B * vr_l1))
    # Primary leakage uses nominal ohms, so the physical drop is
    # (N/N0)² Z1 Is. Substitute N*f*Is = Il2-Il1_series to retain degree two even
    # for a free ratio; this is also exact when either star arm is zero.
    z1r_Is = @expression(model, N / (N0^2 * current_from_factor) *
        (R1 * (Il2r - Il1sr) - X1 * (Il2i - Il1si)))
    z1i_Is = @expression(model, N / (N0^2 * current_from_factor) *
        (R1 * (Il2i - Il1si) + X1 * (Il2r - Il1sr)))
    register(:transformer_voltage_real, (tid, "to", 1),
        @constraint(model, vr_hv - N * vr_l1 == z1r_Is - N * (R2 * Il1sr - X2 * Il1si)))
    register(:transformer_voltage_imag, (tid, "to", 1),
        @constraint(model, vi_hv - N * vi_l1 == z1i_Is - N * (R2 * Il1si + X2 * Il1sr)))
    register(:transformer_voltage_real, (tid, "to", 2),
        @constraint(model, vr_hv - N * vr_l2 == z1r_Is + N * (R3 * Il2r - X3 * Il2i)))
    register(:transformer_voltage_imag, (tid, "to", 2),
        @constraint(model, vi_hv - N * vi_l2 == z1i_Is + N * (R3 * Il2i + X3 * Il2r)))

    # Exact voltage relations of a fixed-ratio unit, recorded with the shared
    # ideal-row detector so that ideal units in parallel (or one bridged by
    # another ideal path) are rejected as E.INT.IDEAL_LOOP. A rigid relation
    # needs two zero star arms (the terminals they join then coincide):
    #   HV arm and leg 1 zero   V_hv = N·v1
    #   HV arm and leg 2 zero   V_hv = N·v2
    #   both legs zero          v1 = v2
    #   singular star           V_hv = (N/2)·(V_t1 − V_t2)   (equal legs)
    if tap === nothing
        hvp = vr[(b_fr, t_fr_ph)]; hvn = vr[(b_fr, t_fr_n)]
        l1 = vr[(b_to, t_lv_1)]; ln = vr[(b_to, t_lv_n)]; l2 = vr[(b_to, t_lv_2)]
        owner = "Transformer '$tid'"
        leg1_zero = R2 == 0.0 && X2 == 0.0
        leg2_zero = R3 == 0.0 && X3 == 0.0
        if !arm1 && leg1_zero
            _record_ideal_coupling_row!(model, owner,
                Any[(hvp, 1.0), (hvn, -1.0), (l1, -Float64(N)), (ln, Float64(N))])
        end
        if !arm1 && leg2_zero
            _record_ideal_coupling_row!(model, owner,
                Any[(hvp, 1.0), (hvn, -1.0), (ln, -Float64(N)), (l2, Float64(N))])
        end
        if leg1_zero && leg2_zero && arm1
            _record_ideal_coupling_row!(model, owner,
                Any[(l1, 1.0), (ln, -2.0), (l2, 1.0)])
        end
        if arm1 && arm2 && star_singular && get(() -> BMOPFTools._center_tap_exact_cancellation(xfmr),
                                    xfmr, "_exact_star_cancellation")
            # With unequal legs the rigid relation has complex coefficients
            # (y2·v1 + y3·v2 = (y2 + y3)·V_hv/N), which the real-row detector
            # cannot record; refuse rather than leave the relation unchecked.
            (R2 == R3 && X2 == X3) || throw(ArgumentError(
                "center_tap '$tid': the star arms cancel exactly with unequal legs; " *
                "this realizability-boundary case is not supported"))
            _record_ideal_coupling_row!(model, owner,
                Any[(hvp, 1.0), (hvn, -1.0), (l1, -Float64(N) / 2), (l2, Float64(N) / 2)])
        end
    end

    # Winding 3 has reversed polarity. Refer primary current to the secondary
    # power coordinate and use bare leg-1 current in the ideal-core balance:
    # N * (S_from/S_to) * Is + Il1_series - Il2 = 0.
    register(:transformer_current_coupling_real, (tid, 1),
        @constraint(model, N * current_from_factor * Isr + Il1sr - Il2r == 0))
    register(:transformer_current_coupling_imag, (tid, 1),
        @constraint(model, N * current_from_factor * Isi + Il1si - Il2i == 0))

    # All reported LV currents point into the transformer. The excitation
    # branch returns through the center tap, so the total currents sum to zero.
    register(:transformer_neutral_balance_real, (tid, 1),
        @constraint(model, Inr + Il1r + Il2r == 0))
    register(:transformer_neutral_balance_imag, (tid, 1),
        @constraint(model, Ini + Il1i + Il2i == 0))

    # ── Pin the HV neutral winding-current variable (fr,2) ────────────────────
    # The HV coil is phase-to-neutral, so the series current returns entirely
    # through the neutral: I_neutral = −I_s. The fixed Yprim path pins this via
    # the nodal injection; the T-model path pins it explicitly so the result
    # writer and loss accounting (which read the fr,2 variable) see the physical
    # neutral current.
    I2r = cr_xf[(tid,"fr",2)]; I2i = ci_xf[(tid,"fr",2)]
    register(:transformer_current_return_real, (tid, 1),
        @constraint(model, I2r == -Isr))
    register(:transformer_current_return_imag, (tid, 1),
        @constraint(model, I2i == -Isi))

    # ── HV side KCL (pure series current; the exciting branch is on winding 2) ──
    kadd(b_fr, t_fr_ph, -Isr, -Isi)
    # Nameplate cap on the HV coil (vr_hv = V_frph − V_frn, computed above).
    if s_per > 0.0
        _apparent_power_limit!(model, vr_hv, vi_hv, Isr, Isi, s_per;
                               base_name = "$(tid)_hv",
                               ledger = scoil, key = (tid, "fr", 1),
                               register_constraint=(family, cref) -> register(
                                   Symbol("transformer_", family),
                                   (tid, "from", 1), cref))
    end
    cap_legs!()
    kadd(b_fr, t_fr_n, Isr, Isi)   # HV neutral: series return

    # Excitation is already included in the LV terminal-current variables.
    kadd(b_to, t_lv_1, -Il1r, -Il1i)
    kadd(b_to, t_lv_n, -Inr, -Ini)
    kadd(b_to, t_lv_2, -Il2r, -Il2i)
end

# ── YD / DY ─────────────────────────────────────────────────────────────────

"""
    _add_yd_transformer!(model, tid, xfmr, vr, vi, cr_xf, ci_xf, kcl_r, kcl_i; wye_is_from)

Add wye-delta (Yd) or delta-wye (Dy) transformer constraints.

`wye_is_from=true`  → wye side is `bus_from` (Yd: wye is HV primary).
`wye_is_from=false` → wye side is `bus_to`   (Dy: delta is HV primary).

The rows are written in coil quantities. `n_eff` is the ratio of the coil voltages,
delta coil volts per wye coil volt, which `_yd_coil_ratio` reads from the two
phase-to-phase `v_nom` fields.

Voltage constraints (k = 1..n_ph, k_next = (k % n_ph) + 1):
```
  vr_del[k] − vr_del[k_next] = n_eff · (vr_wye_ph[k] − vr_wye_neutral)
```

Current constraints (T^T of voltage transform, power-conservative; the
`S_delta/S_wye` factor is one in SI and global-base per-unit coordinates):
```
  n_eff · (S_delta/S_wye) · cr_xf[del,k]
      = cr_xf[wye, ph_k] − cr_xf[wye, ph_{k_prev}]
```

Neutral KCL at the transformer star point:
```
  cr_xf[wye,neutral] + Σ_k cr_xf[wye,ph_k] = 0
```

Loss model (per-winding T behind the ideal transform — matches OpenDSS / PMD):
  - `r/x_series_from` → series impedance on the from-side winding branch
  - `r/x_series_to`   → series impedance on the to-side winding branch
  - `g/b_no_load`     → magnetizing shunt across the winding-2 (to-side) coils
    (delta of branches for a delta winding 2, phase-to-neutral for a wye
    winding 2) — OpenDSS places the exciting branch on winding 2
  - `r/x_neutral_*` (wye side) → internal neutral-grounding branch
    y_n = 1/(R_n+jX_n) from the wye neutral terminal to earth (OpenDSS
    rneut/xneut; verified against OpenDSS Yprim)

The series drop enters the voltage constraint; with all impedance fields zero
the model collapses to the previous ideal transform.  A legacy single
`r_series`/`x_series` is read by the converter/migration as `*_series_from`
(wye side) with the to-side branch zero.
"""
function _add_yd_transformer!(model, tid, xfmr, vr, vi, cr_xf, ci_xf, kcl_r, kcl_i;
                               wye_is_from::Bool, tap=nothing, branch_inj=nothing,
                               scoil=nothing, nlabels, constraint_context=nothing,
                               vars=nothing)
    register(family, index, cref) = _register_semantic_constraint!(
        constraint_context, family, index, cref)
    kadd = _xf_kadd(kcl_r, kcl_i, branch_inj, tid)
    subtype = wye_is_from ? "wye_delta" : "delta_wye"
    i_max_fr   = Float64.(get(xfmr, "i_max_from", Float64[]))
    i_max_to_v = Float64.(get(xfmr, "i_max_to",   Float64[]))
    if wye_is_from
        b_wye    = get(xfmr, "bus_from", "")
        b_del    = get(xfmr, "bus_to",   "")
        tm_wye   = Vector{String}(get(xfmr, "terminal_map_from", String[]))
        tm_del   = Vector{String}(get(xfmr, "terminal_map_to",   String[]))
        side_wye = "fr"; side_del = "to"
    else
        b_del    = get(xfmr, "bus_from", "")
        b_wye    = get(xfmr, "bus_to",   "")
        tm_del   = Vector{String}(get(xfmr, "terminal_map_from", String[]))
        tm_wye   = Vector{String}(get(xfmr, "terminal_map_to",   String[]))
        side_del = "fr"; side_wye = "to"
    end
    # `s_rating` is enforced on the wye coils. In zone-local coordinates the
    # same physical nameplate therefore uses the wye-side power base (the
    # legacy `s_rating` field is stored in from-side coordinates).
    s_rating = if wye_is_from
        Float64(get(xfmr, "_s_rating_from_pu", get(xfmr, "s_rating", 0.0)))
    else
        Float64(get(xfmr, "_s_rating_to_pu", get(xfmr, "s_rating", 0.0)))
    end
    # Terminal-current coordinates differ when the two isolated zones use
    # different power bases. The delta current term is converted into wye
    # current coordinates by S_delta/S_wye. Conversely, a delta-side impedance
    # acting on a wye-coordinate current needs S_wye/S_delta. Keeping both
    # reciprocal factors explicit makes the V*I=S power identity inspectable.
    delta_current_factor = Float64(get(
        xfmr, "_delta_to_wye_power_factor", 1.0))
    delta_impedance_factor = Float64(get(
        xfmr, "_wye_to_delta_power_factor", inv(delta_current_factor)))

    # Effective from→to ratio n_eff. Fixed: from N0·tap multiplier (default 1.0, so
    # legacy data is unchanged). Free: the tap variable IS n_eff, the ratio of the
    # coil voltages, warm-started at nominal. `inv_neff` carries the 1/n_eff factor of
    # the delta-arm referral: a Float64 when fixed, else an auxiliary variable pinned
    # by n_eff·inv_neff = 1 so the rows stay degree-2 (no rational term).
    if tap === nothing
        N     = _xfmr_turns_ratio(xfmr) * BMOPFTools._xfmr_tap_mult(xfmr)
        n_eff = BMOPFTools._yd_coil_ratio(subtype, N)
        inv_neff = 1.0 / n_eff
    else
        n_eff = tap
        lo = JuMP.lower_bound(tap); hi = JuMP.upper_bound(tap)
        inv_neff = @variable(model, base_name = "inv_neff_$(tid)",
                             lower_bound = 1.0 / hi, upper_bound = 1.0 / lo)
        s0 = JuMP.start_value(tap)
        s0 === nothing || JuMP.set_start_value(inv_neff, 1.0 / s0)
        # Keep it in the variable collection beside `tap`, so the registry gives
        # it a key (`:inv_neff`) and keys its two bound rows.
        vars === nothing || (get!(vars, :inv_neff, Dict{Any,Any}())[tid] = inv_neff)
        register(:transformer_tap_reciprocal, (tid, 1),
            @constraint(model, n_eff * inv_neff == 1))
    end

    n_ph  = length(tm_del)             # number of delta (phase) conductors
    n_wye = length(tm_wye)

    n_pos  = _neutral_pos(tm_wye, nlabels)       # position of neutral in tm_wye (or nothing)
    ph_idx = _phase_positions(tm_wye, nlabels)   # positions of phase conductors in tm_wye

    length(ph_idx) == n_ph || throw(ArgumentError("Transformer '$tid': wye phase count must match delta conductors."))

    # Series impedance per winding (Ω). r/x_series_from is the from-side winding,
    # r/x_series_to the to-side winding. Map to wye/delta branches by side.
    r_fr = Float64(get(xfmr, "r_series_from", 0.0))
    x_fr = Float64(get(xfmr, "x_series_from", 0.0))
    r_to = Float64(get(xfmr, "r_series_to",   0.0))
    x_to = Float64(get(xfmr, "x_series_to",   0.0))
    if wye_is_from
        Rw, Xw = r_fr, x_fr   # wye branch = from
        Rd, Xd = r_to, x_to   # delta branch = to
    else
        Rd, Xd = r_fr, x_fr   # delta branch = from
        Rw, Xw = r_to, x_to   # wye branch = to
    end
    has_series = (Rw != 0.0 || Xw != 0.0 || Rd != 0.0 || Xd != 0.0)

    # Winding neutral grounding impedance (OpenDSS rneut/xneut): a grounding
    # branch y_n = 1/(R_n + jX_n) from the wye winding's neutral TERMINAL to
    # earth, INTERNAL to the transformer (verified against OpenDSS's Yprim:
    # the neutral-node diagonal gains exactly y_n; the star point itself stays
    # solidly on the neutral node). Stand-alone transformer property — external
    # groundings stay on buses/shunts. The delta side has no neutral.
    # Absent fields: no branch. An explicit zero impedance is a solid ground,
    # built as a perfectly grounded terminal (`_grounded_terminals`), so it
    # stamps nothing here. A zero on the delta side, or on a wye side with no
    # neutral terminal (coils already returning to ground), changes nothing and
    # is accepted, as OpenDSS ignores rneut there; a finite value is refused.
    BMOPFTools._check_xfmr_neutral_grounding(tid, xfmr,
        wye_is_from ? "wye_delta" : "delta_wye", nlabels)
    yn_w = BMOPFTools._xfmr_neutral_grounding(xfmr, wye_is_from ? "from" : "to")
    has_zn = yn_w isa Complex
    Gn  = has_zn ? real(yn_w) : 0.0   # y_n = 1/(R_n + jX_n) = G_n + jB_n
    Bn  = has_zn ? imag(yn_w) : 0.0

    # Voltage constraints.
    # For Yd (wye_is_from=true):  V_del[k] - V_del[k_next] = n_eff*(V_wye[k] - V_n)
    # For Dy (wye_is_from=false): V_del[k] - V_del[k_prev] = n_eff*(V_wye[k] - V_n)
    # The Dy direction matches the ODS backward-delta convention.
    #
    # Per-winding T: subtract the series drop across the wye coil (winding
    # current I_wye,k) and the delta coil k (arm current I_arm,k):
    #   ΔV_del = n_eff·ΔV_wye − n_eff·(Rw+jXw)·I_wye,k − (Rd_coil+jXd_coil)·I_arm,k
    #
    # Both drops are driven by the WYE phase current I_wye,k.  The delta-arm
    # current is the magnetizing image of the wye winding current:
    #   I_arm,k = (1/n_eff)·I_wye,k    (amp-turn balance; verified numerically to
    #   match the OpenDSS terminal-Y oracle to 3 d.p. on the unbalanced fixture).
    # NB: the delta CURRENT variable cr_xf[del,k] is the delta LINE current
    # (= I_arm,k − I_arm,k_other, set by the current-coupling constraint below and
    # injected at the delta node by KCL) — NOT the arm current, so it must NOT be
    # used for the coil voltage drop.  Using the line current here was the cause
    # of the historical mis-referral (wrong-direction sensitivity, negative
    # transformer losses).
    #
    # Delta-coil impedance base (matches OpenDSS Transformer.pas exactly).
    # OpenDSS builds Y_term[i,j] = Y_1volt[i,j]/(VBase_i·VBase_j) with the
    # per-winding VBase line-to-NEUTRAL for a wye winding (kVLL/√3) but the full
    # line-to-LINE coil voltage (kVLL) for a delta winding — the √3 lives
    # entirely in VBase_delta.  Our `r/x_series_to` (delta side) arrive referred
    # to the delta BUS line-to-neutral base, which is 1/n_ph of the delta-COIL
    # (line-to-line) base, so Zd_coil = n_ph·(Rd+jXd).
    #
    # EXACT tap scaling (verified against OpenDSS's short-circuit Yprim). OpenDSS
    # scales winding 1's self-impedance by tap², so the short-circuit impedance
    # referred to the TAPPED (winding-1 / from) side scales as tap² while the
    # NON-tapped (to) side referral is held at nominal. Expressing the drop on
    # the wye phase current as Reff·I_wye (delta-side voltage), Reff = n_eff·Z_sc
    # with Z_sc the wye-referred short-circuit impedance:
    #   Z_sc_nom = Zw + (n_ph/n_eff0²)·Zd          (nominal, tap-independent)
    #   Yd (wye = from, tapped) : Z_sc = (n_eff0/n_eff)²·Z_sc_nom  ⇒ ∝ tap²
    #     Reff = n_eff·Z_sc = inv_neff·(n_eff0²·Zw + n_ph·Zd)
    #   Dy (delta = from, tapped): Z_sc = Z_sc_nom (constant on the non-tapped wye)
    #     Reff = n_eff·Z_sc = n_eff·(Zw + (n_ph/n_eff0²)·Zd)
    # At n_eff = n_eff0 both reduce to the legacy n_eff·Zw + (n_ph/n_eff)·Zd.
    # `n_eff0` is the NOMINAL effective ratio (before the tap). Both coefficients
    # are degree-1 in {n_eff, inv_neff}, so the drop stays quadratic for a free tap.
    N0     = _xfmr_turns_ratio(xfmr)
    n_eff0 = BMOPFTools._yd_coil_ratio(subtype, N0)
    if wye_is_from      # Yd: the wye (from) winding is tapped
        Rw_coef = n_eff0^2 * inv_neff
        Rd_coef = delta_impedance_factor * n_ph * inv_neff
    else                # Dy: the delta (from) winding is tapped
        Rw_coef = n_eff
        Rd_coef = delta_impedance_factor * (n_ph / n_eff0^2) * n_eff
    end
    for k in 1:n_ph
        t_del_k   = tm_del[k]
        ph_pos    = ph_idx[k]
        t_wye_ph  = tm_wye[ph_pos]
        if wye_is_from
            k_other = (k % n_ph) + 1          # k_next for Yd
        else
            k_other = ((k - 2 + n_ph) % n_ph) + 1  # k_prev for Dy
        end
        t_del_other = tm_del[k_other]

        # Wye phase-to-neutral voltage (neutral implicitly zero if absent)
        if n_pos !== nothing
            t_wye_n = tm_wye[n_pos]
            vr_wye_pn = vr[(b_wye, t_wye_ph)] - vr[(b_wye, t_wye_n)]
            vi_wye_pn = vi[(b_wye, t_wye_ph)] - vi[(b_wye, t_wye_n)]
        else
            vr_wye_pn = vr[(b_wye, t_wye_ph)]
            vi_wye_pn = vi[(b_wye, t_wye_ph)]
        end

        if has_series
            Iwr = cr_xf[(tid, side_wye, ph_pos)]; Iwi = ci_xf[(tid, side_wye, ph_pos)]
            # Delta-side voltage drop on the wye phase current, with the exact
            # tap² referral (Rw_coef/Rd_coef derived above).
            Reff = Rw_coef * Rw + Rd_coef * Rd
            Xeff = Rw_coef * Xw + Rd_coef * Xd
            register(:transformer_voltage_real, (tid, side_wye, k), @constraint(model,
                vr[(b_del, t_del_k)] - vr[(b_del, t_del_other)] ==
                n_eff * vr_wye_pn
                - (Reff * Iwr - Xeff * Iwi)))
            register(:transformer_voltage_imag, (tid, side_wye, k), @constraint(model,
                vi[(b_del, t_del_k)] - vi[(b_del, t_del_other)] ==
                n_eff * vi_wye_pn
                - (Reff * Iwi + Xeff * Iwr)))
        else
            _record_ideal_transformer_row!(model, "Transformer '$tid' winding $k",
                vr[(b_del, t_del_k)], vr[(b_del, t_del_other)],
                vr[(b_wye, t_wye_ph)], n_pos === nothing ? nothing : vr[(b_wye, tm_wye[n_pos])],
                n_eff)
            register(:transformer_voltage_real, (tid, side_wye, k), @constraint(model,
                vr[(b_del, t_del_k)] - vr[(b_del, t_del_other)] == n_eff * vr_wye_pn))
            register(:transformer_voltage_imag, (tid, side_wye, k), @constraint(model,
                vi[(b_del, t_del_k)] - vi[(b_del, t_del_other)] == n_eff * vi_wye_pn))
        end

        # Nameplate cap on the wye (phase-to-neutral) coil: S = V_wye,pn · conj(I_wye).
        # Per-phase share = s_rating / n_ph.
        if s_rating > 0.0 && n_ph > 0
            _apparent_power_limit!(model, vr_wye_pn, vi_wye_pn,
                cr_xf[(tid, side_wye, ph_pos)], ci_xf[(tid, side_wye, ph_pos)],
                s_rating / n_ph; base_name = "$(tid)_wye_$(k)",
                ledger = scoil, key = (tid, side_wye, ph_pos),
                register_constraint=(family, cref) -> register(
                    Symbol("transformer_", family),
                    (tid, side_wye, ph_pos), cref))
        end
    end

    # Current constraints (transpose of voltage transformation). `f_dy` converts
    # delta terminal-current coordinates into wye current coordinates:
    # For Yd: n_eff*f_dy*I_del[k] = I_wye[k] - I_wye[k_prev]
    # For Dy: n_eff*f_dy*I_del[k] = I_wye[k] - I_wye[k_next]
    for k in 1:n_ph
        ph_pos = ph_idx[k]
        if wye_is_from
            k_other = ((k - 2 + n_ph) % n_ph) + 1  # k_prev for Yd
        else
            k_other = (k % n_ph) + 1                # k_next for Dy
        end
        ph_other = ph_idx[k_other]
        register(:transformer_current_coupling_real, (tid, side_del, k), @constraint(model,
            n_eff * delta_current_factor * cr_xf[(tid, side_del, k)] ==
            -(cr_xf[(tid, side_wye, ph_pos)] - cr_xf[(tid, side_wye, ph_other)])))
        register(:transformer_current_coupling_imag, (tid, side_del, k), @constraint(model,
            n_eff * delta_current_factor * ci_xf[(tid, side_del, k)] ==
            -(ci_xf[(tid, side_wye, ph_pos)] - ci_xf[(tid, side_wye, ph_other)])))
    end

    # Neutral KCL at the transformer star point:
    #   I_neutral + Σ I_phase = 0
    if n_pos !== nothing
        register(:transformer_neutral_balance_real, (tid, side_wye, n_pos), @constraint(model,
            cr_xf[(tid, side_wye, n_pos)] +
            sum(cr_xf[(tid, side_wye, ph)] for ph in ph_idx) == 0))
        register(:transformer_neutral_balance_imag, (tid, side_wye, n_pos), @constraint(model,
            ci_xf[(tid, side_wye, n_pos)] +
            sum(ci_xf[(tid, side_wye, ph)] for ph in ph_idx) == 0))
    end

    # ── No-load (magnetizing) shunt across the WINDING-2 (to-side) coils ───────
    # OpenDSS places the exciting branch on winding 2, referred to winding 2's
    # coil voltage (verified against its Yprim): a delta of branches across the
    # LV delta coils when the delta is winding 2 (Yd), phase-to-neutral across
    # the LV wye coils when the wye is winding 2 (Dy). `g/b_no_load` are the
    # total on the to-side coil base, split equally over the n_ph coils.
    G_total = Float64(get(xfmr, "g_no_load", 0.0))
    B_total = Float64(get(xfmr, "b_no_load", 0.0))
    Gp = n_ph > 0 ? G_total / n_ph : 0.0
    Bp = n_ph > 0 ? B_total / n_ph : 0.0
    has_shunt = (Gp != 0.0 || Bp != 0.0)

    # ── KCL contributions: winding currents (+ rneut branch at the wye neutral) ─
    for k in 1:n_wye
        t = tm_wye[k]
        if has_zn && n_pos !== nothing && k == n_pos
            icr = @expression(model, cr_xf[(tid, side_wye, k)] +
                              Gn * vr[(b_wye, t)] - Bn * vi[(b_wye, t)])
            ici = @expression(model, ci_xf[(tid, side_wye, k)] +
                              Gn * vi[(b_wye, t)] + Bn * vr[(b_wye, t)])
            kadd(b_wye, t, -icr, -ici)
        else
            kadd(b_wye, t, -cr_xf[(tid, side_wye, k)], -ci_xf[(tid, side_wye, k)])
        end
    end
    for k in 1:n_ph
        kadd(b_del, tm_del[k], -cr_xf[(tid, side_del, k)], -ci_xf[(tid, side_del, k)])
    end

    # ── Magnetizing-shunt injections on the to-side coils ──────────────────────
    if has_shunt
        if wye_is_from
            # to = delta: a branch across each coil (del_k, del_{k_next}).
            for k in 1:n_ph
                ta = tm_del[k]; tb = tm_del[(k % n_ph) + 1]
                vdr = @expression(model, vr[(b_del, ta)] - vr[(b_del, tb)])
                vdi = @expression(model, vi[(b_del, ta)] - vi[(b_del, tb)])
                imr = @expression(model, Gp * vdr - Bp * vdi)
                imi = @expression(model, Gp * vdi + Bp * vdr)
                kadd(b_del, ta, -imr, -imi)
                kadd(b_del, tb,  imr,  imi)
            end
        else
            # to = wye: a branch phase-to-neutral (implicit ground if no neutral).
            t_n = n_pos !== nothing ? tm_wye[n_pos] : nothing
            for k in 1:n_ph
                tph = tm_wye[ph_idx[k]]
                vwr = t_n === nothing ? vr[(b_wye, tph)] :
                      @expression(model, vr[(b_wye, tph)] - vr[(b_wye, t_n)])
                vwi = t_n === nothing ? vi[(b_wye, tph)] :
                      @expression(model, vi[(b_wye, tph)] - vi[(b_wye, t_n)])
                imr = @expression(model, Gp * vwr - Bp * vwi)
                imi = @expression(model, Gp * vwi + Bp * vwr)
                kadd(b_wye, tph, -imr, -imi)
                t_n !== nothing && kadd(b_wye, t_n, imr, imi)
            end
        end
    end

    # ── Current magnitude limits (bare winding-current variables, so the
    #    magnitude limit also tightens each component's box bound) ───────────────
    _limit_xf_current!(s, t, ilim, index) = begin
        register(:transformer_current_thermal, index,
            _soc_norm!(model, s, t, ilim))
        _limit_current_box!(s, t, ilim)
    end
    for k in 1:n_wye
        length(i_max_fr)   >= k && side_wye == "fr" &&
            _limit_xf_current!(cr_xf[(tid,"fr",k)], ci_xf[(tid,"fr",k)], i_max_fr[k],
                (tid, "from", k))
        length(i_max_to_v) >= k && side_wye == "to" &&
            _limit_xf_current!(cr_xf[(tid,"to",k)], ci_xf[(tid,"to",k)], i_max_to_v[k],
                (tid, "to", k))
    end
    for k in 1:n_ph
        length(i_max_fr)   >= k && side_del == "fr" &&
            _limit_xf_current!(cr_xf[(tid,"fr",k)], ci_xf[(tid,"fr",k)], i_max_fr[k],
                (tid, "from", k))
        length(i_max_to_v) >= k && side_del == "to" &&
            _limit_xf_current!(cr_xf[(tid,"to",k)], ci_xf[(tid,"to",k)], i_max_to_v[k],
                (tid, "to", k))
    end
end

# ── Autotransformer / step voltage regulator ──────────────────────────────────
#
# A step voltage regulator is an autotransformer: a SERIES winding and a COMMON
# (shunt) winding share a node, so the from (source) and to (regulated) sides are
# galvanically tied — NOT isolated like a two-winding transformer. With a FIXED
# tap ratio `a` (regulated/source) and ANSI connection type, define the effective
# from→to ratio (BMOPFTools._autotransformer_neff):
#
#   Type B (standard SVR, default):  n_eff = 1/a
#   Type A:                          n_eff = a
#
# The voltage and current-coupling constraints are then IDENTICAL in form to the
# wye-wye transformer with N := n_eff and series impedance Z = R + jX referred to
# the from side. The series fields are ohms at the nominal ratio, and the
# referral follows OpenDSS's convention: each winding's per-unit leakage is
# constant on its TAPPED voltage base. The regulator's two-winding equivalent is
# tapped on the regulated winding (tap a for Type B, 1/a for Type A), so that
# winding's ohms are r_series_to/n_eff² and the from-referred impedance is
# tap-independent (#559):
#
#   R = r_series_from + r_series_to,   X = x_series_from + x_series_to
#
# This is a convention for OpenDSS parity in the absence of per-tap impedance
# data; a physical regulator's impedance varies slightly with the tap.
#
#   Voltage : ΔV_fr − n_eff·ΔV_to = R·cr_series − X·ci_series   (+ conjugate for imag)
#   Current : n_eff·I_series_fr + I_to = 0
#
# where ΔV is phase-to-neutral (single-phase) or line-to-line (open-delta).
#
# The DEPARTURE from the isolated YY model is at the shared node. For the single-
# phase regulator the from and to share the neutral, and the common-winding return
# flows there, so the neutral KCL closes BOTH returns:
#
#   I_n + I_series_fr + I_to = 0       (= I_n + (1 − n_eff)·I_series_fr = 0)
#
# Getting this sign wrong yields negative transformer losses (cf. the Yd notes).
# A lossless ideal regulator (R=X=G=B=0) collapses to V_fr = n_eff·V_to.

"""
    _add_regulating_winding!(model, refs, n_eff, r_fr, x_fr, r_to, x_to) -> nothing

Apply the per-winding autotransformer voltage and current-coupling constraints
for one regulating winding spanning a `from` terminal pair (p_fr, q_fr) and a
`to` terminal pair (p_to, q_to), driven by series-current variables
`(Isr, Isi)` on the from side and `(Itr, Iti)` on the to side.

`refs` is a NamedTuple with fields `vr_fr_p, vr_fr_q, vi_fr_p, vi_fr_q` and the
matching `*_to_*` voltage variable refs, plus `Isr, Isi, Itr, Iti`. The voltage
drop is taken across (p − q) on each side, so a phase-to-neutral pair gives the
single-phase regulator and a phase-to-phase pair gives an open-delta winding.

Voltage : (V_fr_p − V_fr_q) − n_eff·(V_to_p − V_to_q) = R·Isr − X·Isi  (+ imag),
          with R = r_fr + r_to and X = x_fr + x_to independent of the tap
Current : n_eff·Isr + Itr = 0  (+ imag)
"""
function _add_regulating_winding!(model, refs, n_eff,
                                  r_fr::Float64, x_fr::Float64,
                                  r_to::Float64, x_to::Float64;
                                  register_constraint=nothing)
    register(family, cref) = register_constraint === nothing ? cref :
        register_constraint(family, cref)
    dvr_fr = @expression(model, refs.vr_fr_p - refs.vr_fr_q)
    dvi_fr = @expression(model, refs.vi_fr_p - refs.vi_fr_q)
    dvr_to = @expression(model, refs.vr_to_p - refs.vr_to_q)
    dvi_to = @expression(model, refs.vi_to_p - refs.vi_to_q)

    has_series = (r_fr != 0.0 || x_fr != 0.0 || r_to != 0.0 || x_to != 0.0)
    if has_series
        # Series drop with the tap-independent from-referred impedance
        # R = r_fr + r_to, X = x_fr + x_to (OpenDSS's tapped-base convention,
        # see the section header). It matches OpenDSS's two-winding
        # equivalent at every tap (#559), and the row stays degree-2
        # when n_eff is a tap VARIABLE (it multiplies only dv_to).
        R = r_fr + r_to
        X = x_fr + x_to
        register(:transformer_voltage_real, @constraint(model, dvr_fr - n_eff * dvr_to ==
            R * refs.Isr - X * refs.Isi))
        register(:transformer_voltage_imag, @constraint(model, dvi_fr - n_eff * dvi_to ==
            R * refs.Isi + X * refs.Isr))
    else
        _record_ideal_transformer_row!(model, "A regulating winding",
            refs.vr_fr_p, refs.vr_fr_q, refs.vr_to_p, refs.vr_to_q, n_eff)
        register(:transformer_voltage_real,
            @constraint(model, dvr_fr == n_eff * dvr_to))
        register(:transformer_voltage_imag,
            @constraint(model, dvi_fr == n_eff * dvi_to))
    end

    # Ideal-core current coupling (power-conservative): n_eff·I_series_fr + I_to = 0
    register(:transformer_current_coupling_real,
        @constraint(model, n_eff * refs.Isr + refs.Itr == 0))
    register(:transformer_current_coupling_imag,
        @constraint(model, n_eff * refs.Isi + refs.Iti == 0))
    return nothing
end

"""
    _redundant_regulator_bonds(xfmr_dict, nlabels, grounded) -> Set{String}

Ids of the regulators whose galvanic bond repeats a voltage relation that the
perfect grounds and the bonds of the other regulators already state: a bond
between two earthed terminals, and all but one of the bonds a regulator bank
has in parallel.

A bond is an ideal conductor. A redundant one adds a dependent voltage row
(`0 = 0` between two earthed terminals) and a current that nothing determines,
since it closes through the earth or through the other bonds. That makes the
KKT matrix singular, and Ipopt then solves or stops in `Restoration_Failed`
depending on rounding (issue #979). For lines and switches the same condition
is refused (`E.INT.IDEAL_LOOP`); a bond is part of the regulator, so there is
no element the case could leave out, and it is resolved here instead.

A bond in a loop with a closed switch or a zero-impedance line is not looked
for: how the current divides there matters to the rating of that conductor.
"""
function _redundant_regulator_bonds(xfmr_dict, nlabels, grounded)
    redundant = Set{String}()
    basis = BMOPFTools._IdealRowBasis{Tuple{String,String}}()
    for (subtype, bond_of) in (
            ("single_phase_autotransformer", BMOPFTools._autotransformer_bond),
            ("open_delta_regulator", BMOPFTools._open_delta_bond))
        # Sorted, so that the unit that keeps a bank's bond does not depend on
        # dictionary order.
        for (tid, xfmr) in sort!(collect(get(xfmr_dict, subtype, Dict())); by=first)
            bond = bond_of(xfmr; neutral_labels=nlabels)
            bond === nothing && continue
            (from, to) = bond
            free = [(node, a) for (node, a) in ((from, 1.0), (to, -1.0))
                    if !(node in grounded)]
            BMOPFTools._ideal_row_add!(basis, free) || push!(redundant, tid)
        end
    end
    return redundant
end

# The bond of a regulator between the terminals `from` and `to`, whose current
# (Ir, Ii) the caller puts into KCL. A redundant bond
# (`_redundant_regulator_bonds`) has no voltage row and its current is zero,
# which is what a bond of any small resistance carries between two perfectly
# earthed terminals. In a bank, the unit that keeps its bond carries the total.
function _add_regulator_bond!(model, register, index, vr, vi, from, to, Ir, Ii;
                              redundant::Bool)
    if redundant
        fix(Ir, 0.0; force=true)
        fix(Ii, 0.0; force=true)
        return nothing
    end
    register(:transformer_galvanic_bond_real, index,
        @constraint(model, vr[from] == vr[to]))
    register(:transformer_galvanic_bond_imag, index,
        @constraint(model, vi[from] == vi[to]))
    return nothing
end

"""
    _add_autotransformer!(model, tid, xfmr, vr, vi, cr_xf, ci_xf, kcl_r, kcl_i)

Single-phase step voltage regulator (autotransformer). Terminal arity (2,2):
either line-to-neutral (`["ph","n"]`) or line-to-line (`["ph1","ph2"]`). Uses one
series-current variable per side (index 1). The regulating winding spans the pair
`(p, q)` where q = the neutral (L-N) or the second phase (L-L). The SVR shares a
single physical bushing (the neutral, or the common phase); since the data exposes
it as two terminals (`t_fr_q`, `t_to_q`), each coil returns at its own reference
(matching the Yprim) and a galvanic bond — V equal + a bond current (the extra
"fr" index 2) — ties them, the open-delta straight-through pattern. Without the
bond the secondary return would leak to earth / dangle.
"""
function _add_autotransformer!(model, tid, xfmr, vr, vi, cr_xf, ci_xf, kcl_r, kcl_i;
                               redundant_bond::Bool=false,
                               tap=nothing, branch_inj=nothing, scoil=nothing,
                               nlabels, constraint_context=nothing)
    register(family, index, cref) = _register_semantic_constraint!(
        constraint_context, family, index, cref)
    kadd = _xf_kadd(kcl_r, kcl_i, branch_inj, tid)
    b_fr  = get(xfmr, "bus_from", "")
    b_to  = get(xfmr, "bus_to",   "")
    tmfr  = Vector{String}(get(xfmr, "terminal_map_from", String[]))
    tmto  = Vector{String}(get(xfmr, "terminal_map_to",   String[]))
    # Effective ratio n_eff: fixed from `tap_ratio` (default 1.0) or the free tap
    # variable (= n_eff, warm-started at the nominal regulation ratio).
    n_eff = tap === nothing ? BMOPFTools._autotransformer_ratio(xfmr) : tap

    # Winding terminal pairs (p, q): q = neutral for a line-to-neutral SVR, or the
    # second phase for a line-to-line SVR. The regulating winding spans (V_p − V_q)
    # on each side, and the return closes at q.
    pairs_fr = BMOPFTools._xfmr_winding_pairs(tmfr, nlabels)
    pairs_to = BMOPFTools._xfmr_winding_pairs(tmto, nlabels)
    if isempty(pairs_fr) || isempty(pairs_to)
        throw(ArgumentError("single_phase_autotransformer '$tid' needs a phase conductor on each side."))
    end
    (p_fr, q_fr) = pairs_fr[1]
    (p_to, q_to) = pairs_to[1]
    t_fr_ph = tmfr[p_fr]; t_fr_q = q_fr === nothing ? nothing : tmfr[q_fr]
    t_to_ph = tmto[p_to]; t_to_q = q_to === nothing ? nothing : tmto[q_to]

    # Winding impedances (Γ convention, identical to YY). The regulating-winding
    # helper refers the to-side branch via I_to so n_eff may be a tap variable.
    r_fr = Float64(get(xfmr, "r_series_from", 0.0))
    x_fr = Float64(get(xfmr, "x_series_from", 0.0))
    r_to = Float64(get(xfmr, "r_series_to",   0.0))
    x_to = Float64(get(xfmr, "x_series_to",   0.0))

    G = Float64(get(xfmr, "g_no_load", 0.0))
    B = Float64(get(xfmr, "b_no_load", 0.0))
    has_shunt = (G != 0.0 || B != 0.0)

    i_max_fr   = Float64.(get(xfmr, "i_max_from", Float64[]))
    i_max_to_v = Float64.(get(xfmr, "i_max_to",   Float64[]))
    # Regulators PREFER current (tap-changer limit); the nameplate is still
    # accepted. Measuring the FROM-TERMINAL power (V_fr,p − V_fr,q)·conj(I_series)
    # gives the through-kVA — correct for the autotransformer advantage, where the
    # internal winding kVA is smaller than the through rating.
    s_rating   = Float64(get(xfmr, "s_rating", 0.0))

    Isr = cr_xf[(tid,"fr",1)]; Isi = ci_xf[(tid,"fr",1)]
    Itr = cr_xf[(tid,"to",1)]; Iti = ci_xf[(tid,"to",1)]

    # Winding-reference voltages V_q (implicitly 0 when q absent — phase-to-ground).
    vr_fr_q = t_fr_q !== nothing ? vr[(b_fr, t_fr_q)] : JuMP.AffExpr(0.0)
    vi_fr_q = t_fr_q !== nothing ? vi[(b_fr, t_fr_q)] : JuMP.AffExpr(0.0)
    vr_to_q = t_to_q !== nothing ? vr[(b_to, t_to_q)] : JuMP.AffExpr(0.0)
    vi_to_q = t_to_q !== nothing ? vi[(b_to, t_to_q)] : JuMP.AffExpr(0.0)

    refs = (vr_fr_p = vr[(b_fr, t_fr_ph)], vr_fr_q = vr_fr_q,
            vi_fr_p = vi[(b_fr, t_fr_ph)], vi_fr_q = vi_fr_q,
            vr_to_p = vr[(b_to, t_to_ph)], vr_to_q = vr_to_q,
            vi_to_p = vi[(b_to, t_to_ph)], vi_to_q = vi_to_q,
            Isr = Isr, Isi = Isi, Itr = Itr, Iti = Iti)
    _add_regulating_winding!(model, refs, n_eff, r_fr, x_fr, r_to, x_to;
        register_constraint=(family, cref) -> register(
            family, (tid, "from", 1), cref))

    # Nameplate cap on the from-side through-power (V_fr,p − V_fr,q)·conj(I_series).
    # Regulators prefer current, but the nameplate is still enforced when present.
    if s_rating > 0.0
        _apparent_power_limit!(model,
            @expression(model, refs.vr_fr_p - refs.vr_fr_q),
            @expression(model, refs.vi_fr_p - refs.vi_fr_q),
            Isr, Isi, s_rating; base_name = "$(tid)_reg",
            ledger = scoil, key = (tid, "fr", 1),
            register_constraint=(family, cref) -> register(
                Symbol("transformer_", family), (tid, "from", 1), cref))
    end

    # From-side phase terminal current = series + magnetizing shunt (V_p − V_q).
    if has_shunt
        vr_pn = t_fr_q !== nothing ?
            @expression(model, vr[(b_fr, t_fr_ph)] - vr[(b_fr, t_fr_q)]) : vr[(b_fr, t_fr_ph)]
        vi_pn = t_fr_q !== nothing ?
            @expression(model, vi[(b_fr, t_fr_ph)] - vi[(b_fr, t_fr_q)]) : vi[(b_fr, t_fr_ph)]
        icr = @expression(model, Isr + G * vr_pn - B * vi_pn)
        ici = @expression(model, Isi + G * vi_pn + B * vr_pn)
        kadd(b_fr, t_fr_ph, -icr, -ici)
        length(i_max_fr) >= 1 && register(:transformer_current_thermal,
            (tid, "from", 1), _soc_norm!(model, icr, ici, i_max_fr[1]))
    else
        kadd(b_fr, t_fr_ph, -Isr, -Isi)
        if length(i_max_fr) >= 1
            register(:transformer_current_thermal, (tid, "from", 1),
                _soc_norm!(model, Isr, Isi, i_max_fr[1]))
            _limit_current_box!(Isr, Isi, i_max_fr[1])
        end
    end

    # To-side phase terminal: transformer injects I_to.
    kadd(b_to, t_to_ph, -Itr, -Iti)
    if length(i_max_to_v) >= 1
        register(:transformer_current_thermal, (tid, "to", 1),
            _soc_norm!(model, Itr, Iti, i_max_to_v[1]))
        _limit_current_box!(Itr, Iti, i_max_to_v[1])
    end

    # Reference-terminal KCL + galvanic bond. The SVR shares one physical bushing
    # (the neutral for an L-N regulator, the common phase for an L-L regulator),
    # exposed as two terminals (t_fr_q, t_to_q) on two buses. We match the Yprim —
    # each coil returns at its own reference terminal (primary + no-load shunt at
    # t_fr_q, secondary at t_to_q) — and impose the shared bushing as a galvanic
    # bond: a zero-impedance through-branch (V equal + bond current, the extra "fr"
    # index), the open-delta straight-through pattern. The four terminal injections
    # still sum to zero, so the loss identity stays exact.
    if t_fr_q !== nothing && t_to_q !== nothing
        # Primary coil return (+ no-load shunt return) at the from reference.
        icr_fr = @expression(model, Isr)
        ici_fr = @expression(model, Isi)
        if has_shunt
            vr_pn = @expression(model, vr[(b_fr, t_fr_ph)] - vr[(b_fr, t_fr_q)])
            vi_pn = @expression(model, vi[(b_fr, t_fr_ph)] - vi[(b_fr, t_fr_q)])
            icr_fr = @expression(model, icr_fr + G * vr_pn - B * vi_pn)
            ici_fr = @expression(model, ici_fr + G * vi_pn + B * vr_pn)
        end
        # Bond current (extra "fr" index): flows from the from-reference to the
        # to-reference through the shared bushing.
        Ibnr = cr_xf[(tid,"fr",2)]; Ibni = ci_xf[(tid,"fr",2)]
        _add_regulator_bond!(model, register, (tid, 1), vr, vi,
            (b_fr, t_fr_q), (b_to, t_to_q), Ibnr, Ibni; redundant=redundant_bond)
        kadd(b_fr, t_fr_q, @expression(model, icr_fr - Ibnr),
                           @expression(model, ici_fr - Ibni))
        kadd(b_to, t_to_q, @expression(model, Itr + Ibnr),
                           @expression(model, Iti + Ibni))
    elseif t_fr_q !== nothing
        # No to-side reference terminal: the secondary return folds into the shared
        # from reference (galvanic tie). I_ref + I_series_fr + I_to = 0.
        icr_n = @expression(model, Isr + Itr)
        ici_n = @expression(model, Isi + Iti)
        if has_shunt
            vr_pn = @expression(model, vr[(b_fr, t_fr_ph)] - vr[(b_fr, t_fr_q)])
            vi_pn = @expression(model, vi[(b_fr, t_fr_ph)] - vi[(b_fr, t_fr_q)])
            icr_n = @expression(model, icr_n + G * vr_pn - B * vi_pn)
            ici_n = @expression(model, ici_n + G * vi_pn + B * vr_pn)
        end
        kadd(b_fr, t_fr_q, icr_n, ici_n)
    elseif t_to_q !== nothing
        # Only a to-side reference: the combined return closes there.
        kadd(b_to, t_to_q, @expression(model, Isr + Itr),
                           @expression(model, Isi + Iti))
    end
end

# ── Open-delta regulator (monolithic three-phase) ─────────────────────────────
#
# Two single-phase autotransformer windings connected LINE-TO-LINE across the
# phase pairs implied by `connection` (GridLAB-D convention). Each winding uses
# the same line-to-line regulating constraint as the single-phase case, but with
# the voltage drop taken across two PHASE terminals (no neutral path). The third
# phase and the neutral are determined by KCL.
#
#   "ABBC" => regulator 1 across (1,2), regulator 2 across (2,3)
#   "BCAC" => regulator 1 across (2,3), regulator 2 across (1,3)
#   "CABA" => regulator 1 across (3,1), regulator 2 across (2,1)
#
# Variable indices: series current per regulator on each side — index 1 and 2.

const _OPEN_DELTA_PAIRS = Dict{String,Tuple{Tuple{Int,Int},Tuple{Int,Int}}}(
    "ABBC" => ((1, 2), (2, 3)),
    "BCAC" => ((2, 3), (1, 3)),
    "CABA" => ((3, 1), (2, 1)),
)

"""
    _add_open_delta_regulator!(model, tid, xfmr, vr, vi, cr_xf, ci_xf, kcl_r, kcl_i)

Monolithic open-delta regulator: two line-to-line regulating windings. Terminal
arity (4,4): `["1","2","3","n"]` on both sides. The neutral carries no winding
current and the bank does not connect its two neutral terminals: neutral
continuity across the bank is modeled explicitly, with a neutral-only line or
closed switch (provenance reports an unconnected downstream neutral as
`E.PROV.FLOATING_NEUTRAL`). `tap_ratio` is `[a1, a2]` (per regulator);
`regulator_type` shared.
"""
function _add_open_delta_regulator!(model, tid, xfmr, vr, vi, cr_xf, ci_xf, kcl_r, kcl_i;
                                    redundant_bond::Bool=false,
                                    tap=nothing, branch_inj=nothing, scoil=nothing,
                                    nlabels, constraint_context=nothing)
    register(family, index, cref) = _register_semantic_constraint!(
        constraint_context, family, index, cref)
    kadd = _xf_kadd(kcl_r, kcl_i, branch_inj, tid)
    b_fr = get(xfmr, "bus_from", "")
    b_to = get(xfmr, "bus_to",   "")
    tmfr = Vector{String}(get(xfmr, "terminal_map_from", String[]))
    tmto = Vector{String}(get(xfmr, "terminal_map_to",   String[]))

    conn = uppercase(strip(string(get(xfmr, "connection", ""))))
    pairs = get(_OPEN_DELTA_PAIRS, conn, nothing)
    if pairs === nothing
        throw(ArgumentError("open_delta_regulator '$tid': unknown connection '$conn' (expected ABBC/BCAC/CABA)."))
    end
    ph_fr = BMOPFTools._phase_positions(tmfr, nlabels)
    ph_to = BMOPFTools._phase_positions(tmto, nlabels)
    if length(ph_fr) < 3 || length(ph_to) < 3
        throw(ArgumentError("open_delta_regulator '$tid' needs three phase conductors on each side."))
    end

    # Per-regulator tap ratios → effective ratios.
    rt   = string(get(xfmr, "regulator_type", "B"))
    a1   = Float64(BMOPFTools._odr_entry(get(xfmr, "tap_ratio", nothing), 1, 1.0))
    a2   = Float64(BMOPFTools._odr_entry(get(xfmr, "tap_ratio", nothing), 2, 1.0))
    n_eff = (BMOPFTools._autotransformer_neff(a1, rt),
             BMOPFTools._autotransformer_neff(a2, rt))

    r_fr = Float64(get(xfmr, "r_series_from", 0.0))
    x_fr = Float64(get(xfmr, "x_series_from", 0.0))
    r_to = Float64(get(xfmr, "r_series_to",   0.0))
    x_to = Float64(get(xfmr, "x_series_to",   0.0))

    i_max_fr   = Float64.(get(xfmr, "i_max_from", Float64[]))
    i_max_to_v = Float64.(get(xfmr, "i_max_to",   Float64[]))
    # Each of the two windings is an identical single-phase regulator, rated at
    # the per-regulator through nameplate `s_rating` (undivided, matching the
    # single_phase_autotransformer convention). Regulators prefer current.
    s_rating   = Float64(get(xfmr, "s_rating", 0.0))

    # Per-regulator no-load (core-loss) shunt, stamped across each from-side
    # line-to-line pair (V_p − V_q), consistent with the single-phase and Yd
    # builders and with `_yprim_open_delta`.
    G0 = Float64(get(xfmr, "g_no_load", 0.0))
    B0 = Float64(get(xfmr, "b_no_load", 0.0))
    has_shunt = (G0 != 0.0 || B0 != 0.0)

    for (j, (pj, qj)) in enumerate(pairs)
        # Per-regulator effective ratio: the free tap variable when present, else the
        # fixed n_eff. The winding helper refers the to-side branch via I_to so a
        # variable ratio keeps the rows degree-2.
        ne = (tap isa AbstractDict && haskey(tap, (tid, j))) ? tap[(tid, j)] : n_eff[j]
        # Phase terminals spanned by this regulator (line-to-line).
        t_fr_p = tmfr[ph_fr[pj]]; t_fr_q = tmfr[ph_fr[qj]]
        t_to_p = tmto[ph_to[pj]]; t_to_q = tmto[ph_to[qj]]

        Isr = cr_xf[(tid,"fr",j)]; Isi = ci_xf[(tid,"fr",j)]
        Itr = cr_xf[(tid,"to",j)]; Iti = ci_xf[(tid,"to",j)]

        refs = (vr_fr_p = vr[(b_fr, t_fr_p)], vr_fr_q = vr[(b_fr, t_fr_q)],
                vi_fr_p = vi[(b_fr, t_fr_p)], vi_fr_q = vi[(b_fr, t_fr_q)],
                vr_to_p = vr[(b_to, t_to_p)], vr_to_q = vr[(b_to, t_to_q)],
                vi_to_p = vi[(b_to, t_to_p)], vi_to_q = vi[(b_to, t_to_q)],
                Isr = Isr, Isi = Isi, Itr = Itr, Iti = Iti)
        _add_regulating_winding!(model, refs, ne, r_fr, x_fr, r_to, x_to;
            register_constraint=(family, cref) -> register(
                family, (tid, "from", j), cref))

        # KCL: the from-side series current enters at phase p and returns at q;
        # the to-side current is injected at p and returned at q (line-to-line).
        # The from-side current also carries the no-load shunt Y0·(V_p − V_q).
        if has_shunt
            vr_ll = @expression(model, refs.vr_fr_p - refs.vr_fr_q)
            vi_ll = @expression(model, refs.vi_fr_p - refs.vi_fr_q)
            imr = @expression(model, Isr + G0 * vr_ll - B0 * vi_ll)
            imi = @expression(model, Isi + G0 * vi_ll + B0 * vr_ll)
            kadd(b_fr, t_fr_p, -imr, -imi)
            kadd(b_fr, t_fr_q,  imr,  imi)
        else
            kadd(b_fr, t_fr_p, -Isr, -Isi)
            kadd(b_fr, t_fr_q,  Isr,  Isi)
        end
        kadd(b_to, t_to_p, -Itr, -Iti)
        kadd(b_to, t_to_q,  Itr,  Iti)

        if length(i_max_fr) >= j
            register(:transformer_current_thermal, (tid, "from", j),
                _soc_norm!(model, Isr, Isi, i_max_fr[j]))
            _limit_current_box!(Isr, Isi, i_max_fr[j])
        end
        if length(i_max_to_v) >= j
            register(:transformer_current_thermal, (tid, "to", j),
                _soc_norm!(model, Itr, Iti, i_max_to_v[j]))
            _limit_current_box!(Itr, Iti, i_max_to_v[j])
        end
        # Nameplate cap on the from-side line-to-line through-power for this regulator.
        if s_rating > 0.0
            _apparent_power_limit!(model,
                @expression(model, refs.vr_fr_p - refs.vr_fr_q),
                @expression(model, refs.vi_fr_p - refs.vi_fr_q),
                Isr, Isi, s_rating; base_name = "$(tid)_odreg_$(j)",
                ledger = scoil, key = (tid, "fr", j),
                register_constraint=(family, cref) -> register(
                    Symbol("transformer_", family), (tid, "from", j), cref))
        end
    end

    # ── Galvanic straight-through of the shared phase (common-neutral model) ───
    # In a real open-delta SVR the phase common to both regulators (B in the
    # AB-CB / ABBC arrangement) is a copper wire straight through the bank, so
    # V_shared_from = V_shared_to (Yan et al. 2018, Eq. 14 — the "common neutral"
    # model that matches OpenDSS and field measurement). Without this the
    # line-to-line voltages are still correct but the per-phase/neutral reference
    # floats (the unphysical "unspecified neutral" model, 4.9–6.5 pu in the paper).
    #
    # The shared phase is the terminal appearing in BOTH regulator pairs. We tie
    # its from/to voltages and inject the wire current (a free variable, index 3
    # on the "fr" side) as a zero-impedance through-branch so KCL stays balanced.
    (p1, q1), (p2, q2) = pairs
    shared = intersect((p1, q1), (p2, q2))
    if length(shared) == 1
        (_,t_fr_s),(_,t_to_s)=BMOPFTools._open_delta_bond(xfmr;neutral_labels=nlabels)
        # Wire current: leaves src.shared, enters reg.shared (through-branch).
        Iwr = cr_xf[(tid,"fr",3)]; Iwi = ci_xf[(tid,"fr",3)]
        # Straight-through: equal voltage on both sides of the shared phase.
        _add_regulator_bond!(model, register, (tid, :shared), vr, vi,
            (b_fr, t_fr_s), (b_to, t_to_s), Iwr, Iwi; redundant=redundant_bond)
        kadd(b_fr, t_fr_s, -Iwr, -Iwi)
        kadd(b_to, t_to_s,  Iwr,  Iwi)
    end
end
