# DC-network constraints for the IVR-EN OPF.
#
# Models an MVDC/LVDC network that AC/DC converters (IBR objects carrying a
# `dc_bus` reference) share. DC quantities have NO angle: each DC terminal holds a
# single real, SIGNED voltage `v_dc` measured to earth (positive pole > 0, negative
# pole < 0, metallic return ~ 0). DC KCL is enforced per dc_bus terminal in exactly
# the AC pattern: ungrounded terminals get ΣI = 0; perfectly grounded terminals
# keep the equation and a free earth current balances it (earth-return path).
#
# Converters are LOSSLESS here: a converter's DC-port power equals its AC active
# power. A converter station / back-to-back SOP / MVDC tie emerges automatically
# from several converters sharing one dc_bus and balancing through DC KCL.

# ── Return-conductor recognition (DC analog of `_neutral_terminal`) ──────────
# The DC return / neutral is the terminal whose pole role is METALLIC_RETURN;
# fallback to a terminal named "m" (metallic return) or "n".
_dc_return_terminal(dcbus::Dict) = BMOPFTools._dc_return_terminal(dcbus)

# Terminals with a given pole role, in terminal_names order.
function _dc_terminals_with_role(dcbus::Dict, role::AbstractString)
    pole = get(dcbus, "pole", nothing)
    pole isa Dict || return String[]
    [t for t in string.(get(dcbus, "terminal_names", String[]))
       if String(get(pole, t, "")) == role]
end

# Pure-data DC topology (grounded and fixed terminals, node equivalence under
# ideal conductors, the voltage-reference graph, ideal-loop and conflict
# detection) lives in the core package, where validation shares it.
const _DC_EARTH              = BMOPFTools._DC_EARTH
const _dc_grounded_terminals = BMOPFTools._dc_grounded_terminals
const _dc_node_classes       = BMOPFTools._dc_node_classes
const _dc_v_nom_port         = BMOPFTools._dc_v_nom_port
const _DCReferenceGraph      = BMOPFTools._DCReferenceGraph

"""
    _add_dc_variables!(model, net) -> Dict

Declare all DC-side JuMP variables. Returns a dict merged into the main `vars`:
- `:v_dc`      `(dc_bus, terminal) → VariableRef` signed line-to-ground voltage
  (grounded terminals fixed to 0)
- `:idc_gnd`   `(dc_bus, terminal) → VariableRef` free earth current at perfect grounds
- `:idc_br`    `(branch, k) → VariableRef` per-conductor DC branch current (from→to)
- `:idc_conv`  `ibr → VariableRef` converter DC-port current (into converter at pole)
- `:idc_load`  `dc_load → VariableRef`, `:idc_src` `dc_source → VariableRef`
- `:pdc_src`   `dc_source → VariableRef` dispatched source power (bounded)
"""
function _add_dc_variables!(model, net)
    dc_grounded = _dc_grounded_terminals(net)

    v_dc    = Dict{Tuple{String,String}, JuMP.VariableRef}()
    idc_gnd = Dict{Tuple{String,String}, JuMP.VariableRef}()
    for (b, dcbus) in _ordered(get(net, "dc_bus", Dict()))
        dcbus isa Dict || continue
        terms = string.(get(dcbus, "terminal_names", String[]))
        vmin  = Float64.(get(dcbus, "v_dc_min", Float64[]))
        vmax  = Float64.(get(dcbus, "v_dc_max", Float64[]))
        for (k, t) in enumerate(terms)
            key = (b, t)
            v = @variable(model, base_name = "vdc_$(b)_$(t)")
            v_dc[key] = v
            if key in dc_grounded
                # The grounding states v = 0. A declared interval that excludes
                # zero contradicts it; fixing first would silently discard the
                # bound and return a point the case's own limits reject.
                lo = k <= length(vmin) ? vmin[k] : -Inf
                hi = k <= length(vmax) ? vmax[k] : Inf
                (lo <= 0.0 <= hi) || throw(ArgumentError(
                    "dc_bus '$b' terminal '$t' is perfectly grounded (v_dc = 0), but " *
                    "its declared bounds [$lo, $hi] exclude zero. Remove the bound or " *
                    "the grounding (E.DOM.DC_VBOUND_INVALID)."))
                fix(v, 0.0; force=true)
                idc_gnd[key] = @variable(model, base_name = "idcgnd_$(b)_$(t)")
            elseif k <= length(vmin) && k <= length(vmax) && vmin[k] == vmax[k]
                # Degenerate band (e.g. a metallic return pinned to 0): fix it so
                # the model has no redundant lb==ub pair and ideal-conductor
                # equalities to it are skipped.
                fix(v, vmin[k]; force=true)
            else
                k <= length(vmin) && set_lower_bound(v, vmin[k])
                k <= length(vmax) && set_upper_bound(v, vmax[k])
            end
        end
    end

    idc_br = Dict{Tuple{String,Int}, JuMP.VariableRef}()
    for (id, br) in _ordered(get(net, "dc_branch", Dict()))
        br isa Dict || continue
        n = length(get(br, "terminal_map_from", String[]))
        for k in 1:n
            idc_br[(id, k)] = @variable(model, base_name = "idcbr_$(id)_$(k)")
        end
    end

    idc_conv = Dict{String, JuMP.VariableRef}()
    for (id, inv) in _ordered(get(net, "ibr", Dict()))
        inv isa Dict && haskey(inv, "dc_bus") || continue
        idc_conv[id] = @variable(model, base_name = "idcconv_$(id)")
    end

    idc_load = Dict{String, JuMP.VariableRef}()
    for (id, _) in _ordered(get(net, "dc_load", Dict()))
        idc_load[id] = @variable(model, base_name = "idcload_$(id)")
    end
    idc_src = Dict{String, JuMP.VariableRef}()
    pdc_src = Dict{String, JuMP.VariableRef}()
    for (id, s) in _ordered(get(net, "dc_source", Dict()))
        s isa Dict || continue
        idc_src[id] = @variable(model, base_name = "idcsrc_$(id)")
        p = @variable(model, base_name = "pdcsrc_$(id)")
        haskey(s, "p_min") && set_lower_bound(p, Float64(s["p_min"]))
        haskey(s, "p_max") && set_upper_bound(p, Float64(s["p_max"]))
        if !haskey(s, "p_min") && !haskey(s, "p_max") && haskey(s, "p")
            fix(p, Float64(s["p"]); force=true)
        end
        pdc_src[id] = p
    end

    Dict{Symbol,Any}(:v_dc => v_dc, :idc_gnd => idc_gnd, :idc_br => idc_br,
                     :idc_conv => idc_conv, :idc_load => idc_load,
                     :idc_src => idc_src, :pdc_src => pdc_src)
end

# Initialize per-(dc_bus, terminal) DC KCL accumulators (every terminal, including
# grounded), mirroring `_init_kcl`.
function _init_dc_kcl(net)
    Dict{Tuple{String,String}, JuMP.AffExpr}(
        key => JuMP.AffExpr(0.0) for key in _ordered_terminals(_dc_bus_terminals(net)))
end

_dc_bus_terminals(net) = Dict{String,Vector{String}}(
    b => string.(get(dcbus, "terminal_names", String[]))
    for (b, dcbus) in get(net, "dc_bus", Dict()) if dcbus isa Dict)

_dc_kcl_add!(kcl, b, t, expr) =
    (haskey(kcl, (b, t)) && JuMP.add_to_expression!(kcl[(b, t)], expr); nothing)

"""
    _add_dc_network_constraints!(model, net, vars)

Stamp DC branches, groundings, loads, and sources into the DC KCL accumulator,
and apply line-to-neutral / line-to-line voltage bounds. The converter DC-port
coupling is added separately by the IBR builder (it needs each converter's AC
active power). Stores the accumulator in `vars[:kcl_dc]` for later enforcement.
"""
function _add_dc_network_constraints!(model, net, vars;
                                      constraint_context=nothing)
    haskey(net, "dc_bus") || return
    v_dc = vars[:v_dc]
    kcl  = _init_dc_kcl(net)
    vars[:kcl_dc] = kcl
    register(family, index, cref) = _register_semantic_constraint!(
        constraint_context, family, index, cref)

    # ── Perfect-ground free earth currents ──────────────────────────────────
    for key in _ordered_terminals(_dc_bus_terminals(net), keys(vars[:idc_gnd]))
        _dc_kcl_add!(kcl, key[1], key[2], vars[:idc_gnd][key])
    end

    # ── Resistive grounding: I_earth = v_dc / r leaves the node ─────────────
    for (_, gr) in _ordered(get(net, "dc_grounding", Dict()))
        gr isa Dict || continue
        b = get(gr, "dc_bus", nothing); t = get(gr, "terminal", nothing)
        r = get(gr, "r", nothing)
        (b isa AbstractString && t isa AbstractString && r !== nothing &&
         !iszero(Float64(r)) && haskey(v_dc, (b, t))) || continue
        _dc_kcl_add!(kcl, b, t, -v_dc[(b, t)] / Float64(r))
    end

    # ── DC branches: Ohm's law per conductor + thermal limits ───────────────
    idc_br = vars[:idc_br]
    # A loop of ideal conductors is a property of the case; validation reports
    # it as E.INT.DC_IDEAL_LOOP from the same detector.
    references = get!(() -> _dc_seeded_reference_graph(vars), vars, :dc_voltage_references)
    for loop in BMOPFTools._dc_ideal_loops(net)
        throw(ArgumentError("dc_branch '$(loop.branch)' conductor $(loop.conductor) " *
            "closes a loop of ideal (zero-resistance) DC conductors between " *
            "$(loop.from) and $(loop.to). Its voltage row is implied by the others " *
            "and a current could circulate around the loop undetermined. Remove " *
            "the redundant conductor or give it its resistance (E.INT.DC_IDEAL_LOOP)."))
    end
    for (id, br) in _ordered(get(net, "dc_branch", Dict()))
        br isa Dict || continue
        bf = String(get(br, "dc_bus_from", "")); bt = String(get(br, "dc_bus_to", ""))
        tmf = string.(get(br, "terminal_map_from", String[]))
        tmt = string.(get(br, "terminal_map_to",   String[]))
        imax = Float64.(get(br, "i_max", Float64[]))
        n = min(length(tmf), length(tmt))
        rv = _dc_branch_resistance(id, br, n)
        for k in 1:n
            i = idc_br[(id, k)]
            kf = (bf, tmf[k]); kt = (bt, tmt[k])
            (haskey(v_dc, kf) && haskey(v_dc, kt)) || continue
            if !iszero(rv[k])
                register(:dc_branch_voltage_drop, (id, k),
                    @constraint(model, i == (v_dc[kf] - v_dc[kt]) / rv[k]))
            else
                # An ideal conductor states that its two ends are at one
                # voltage. Whether that statement is NEW is decided by the
                # reference graph, which already holds the fixed terminals and
                # the conductors and masters recorded so far: an independent
                # statement gets its row, an implied one does not (it would be
                # a dependent equality), and a contradictory one is an error.
                # (Whether the conductor's CURRENT is determined is a separate
                # matter: loops of ideal conductors were rejected above.)
                if _dc_reference_add!(references, kf, kt, 0.0,
                        "dc_branch '$id' conductor $k (an ideal conductor)")
                    register(:dc_branch_voltage_drop, (id, k),
                        @constraint(model, v_dc[kf] == v_dc[kt]))
                end
            end
            # current flows from→to: leaves "from" (−i into node), enters "to" (+i)
            _dc_kcl_add!(kcl, bf, tmf[k], -i)
            _dc_kcl_add!(kcl, bt, tmt[k],  i)
            k <= length(imax) && register(:dc_branch_current_thermal, (id, k),
                _soc_norm!(model, i, imax[k]))
        end
        pmax = get(br, "p_max", nothing)
        if pmax !== nothing && n >= 1 && haskey(v_dc, (bf, tmf[1]))
            # bound the pole-conductor power |v·i| ≤ p_max
            i1 = idc_br[(id, 1)]
            register(:dc_branch_power_thermal, (id, 1),
                _soc_norm!(model, (v_dc[(bf, tmf[1])] * i1), Float64(pmax)))
        end
    end

    # ── DC loads: constant-power draw across the port ───────────────────────
    for (id, l) in _ordered(get(net, "dc_load", Dict()))
        l isa Dict || continue
        b = String(get(l, "dc_bus", "")); tm = string.(get(l, "terminal_map", String[]))
        p = get(l, "p", nothing); p isa Number || continue
        I = vars[:idc_load][id]
        _dc_port_power!(model, kcl, v_dc, b, tm, I, Float64(p); inject=false,
            register_constraint=cref -> register(:dc_load_power, id, cref),
            record=(t_to, sign) -> _record_port!(constraint_context, :dc_load,
                id, 1, b, tm[1], t_to, I, nothing, sign; domain=:dc))
    end

    # ── DC sources: dispatched-power injection across the port ──────────────
    for (id, s) in _ordered(get(net, "dc_source", Dict()))
        s isa Dict || continue
        b = String(get(s, "dc_bus", "")); tm = string.(get(s, "terminal_map", String[]))
        I = vars[:idc_src][id]; p = vars[:pdc_src][id]
        _dc_port_power!(model, kcl, v_dc, b, tm, I, p; inject=true,
            register_constraint=cref -> register(:dc_source_power, id, cref),
            record=(t_to, sign) -> _record_port!(constraint_context, :dc_source,
                id, 1, b, tm[1], t_to, I, nothing, sign; domain=:dc))
    end

    # ── Line-to-neutral / line-to-line magnitude bounds ─────────────────────
    _add_dc_voltage_pair_bounds!(model, net, v_dc; vars=vars,
                                 constraint_context=constraint_context)
end

# Resistance of each of the `n` conductors of a dc_branch. Every finite value has
# a meaning: zero is an ideal conductor and a negative value is Ohm's law with
# that value (validation warns on both, W.DOM.DC_R_ZERO and W.DOM.DC_R_NEGATIVE).
# A value that is absent or not finite has none, so it is refused, as a missing
# line impedance is; reading it as zero would drop the conductor's voltage drop
# and loss without a trace.
function _dc_branch_resistance(id, br, n::Int)
    r = get(br, "r", nothing)
    r === nothing && throw(ArgumentError("dc_branch '$id': no resistance 'r'. " *
        "Declare exact zero resistance explicitly for an ideal conductor."))
    length(r) == n || throw(ArgumentError("dc_branch '$id': r has " *
        "$(length(r)) entry(ies) but the branch has $n conductor(s) " *
        "(E.SPEC.DC_BRANCH_R_DIM)."))
    all(x -> x isa Real && isfinite(x), r) || throw(ArgumentError(
        "dc_branch '$id': every entry of r must be a finite number."))
    return Float64[x for x in r]
end

# Couple a 1- or 2-terminal DC port carrying current `I` to power `p` (a constant
# or a variable) and stamp it into DC KCL. `inject=true` pushes power INTO the
# dc_bus (source/converter export); `false` draws it (load).
function _dc_port_power!(model, kcl, v_dc, b, tm, I, p; inject::Bool,
                         register_constraint=nothing, record=nothing)
    if length(tm) >= 2
        ka = (b, tm[1]); kb = (b, tm[2])
        (haskey(v_dc, ka) && haskey(v_dc, kb)) || return
        cref = @constraint(model, (v_dc[ka] - v_dc[kb]) * I == p)
        register_constraint === nothing || register_constraint(cref)
        s = inject ? 1.0 : -1.0
        _dc_kcl_add!(kcl, b, tm[1],  s * I)
        _dc_kcl_add!(kcl, b, tm[2], -s * I)
        record === nothing || record(tm[2], inject ? -1 : 1)
    elseif length(tm) == 1
        ka = (b, tm[1]); haskey(v_dc, ka) || return
        cref = @constraint(model, v_dc[ka] * I == p)          # earth return
        register_constraint === nothing || register_constraint(cref)
        s = inject ? 1.0 : -1.0
        _dc_kcl_add!(kcl, b, tm[1], s * I)
        record === nothing || record(nothing, inject ? -1 : 1)
    end
end

# Apply a magnitude band [lo, hi] to a voltage difference whose sign is known from
# the pole roles, so the constraints stay LINEAR: for an oriented difference Δ ≥ 0,
# lo ≤ Δ ≤ hi directly. `orient` is +1 if the difference is already non-negative
# (e.g. positive-pole − return), −1 if it is non-positive (negative-pole − return),
# in which case we bound −Δ.
function _bound_oriented_diff!(model, Δ, lo, hi, orient::Int;
                               on_upper=nothing, on_lower=nothing)
    s = orient > 0 ? Δ : @expression(model, -Δ)
    if hi !== nothing
        cref = @constraint(model, s <= Float64(hi))
        on_upper === nothing || on_upper(cref)
    end
    if lo !== nothing
        cref = @constraint(model, s >= Float64(lo))
        on_lower === nothing || on_lower(cref)
    end
end

# An EXACT pair bound (lo == hi) is a voltage reference, not a band: it states
# the difference of two terminal voltages outright. It goes through the
# reference graph like a fixed terminal or a voltage master, so it is stamped
# as ONE equality when it is new information, not at all when the references
# already imply it (a voltage master on the same pair, say), and reported when
# it contradicts them. Returns `true` when it handled the bound.
function _dc_exact_pair!(model, vars, Δ, a, b, lo, hi, orient::Int, owner; on_equality)
    (lo isa Real && hi isa Real && lo == hi) || return false
    graph = get!(() -> _dc_seeded_reference_graph(vars), vars, :dc_voltage_references)
    target = orient > 0 ? Float64(lo) : -Float64(lo)      # value of V(a) − V(b)
    if _dc_reference_add!(graph, a, b, target, owner)
        on_equality(@constraint(model, Δ == target))
    end
    return true
end

# Stamp line-to-neutral (pole−return) and line-to-line (positive−negative pole)
# magnitude bounds. Orientation comes from the `pole` role map (POSITIVE pole sits
# above the return, NEGATIVE pole below), so the bounds are LINEAR. A missing role
# is a hard error (validation flags it first as E.DOM.DC_POLE_ROLE_REQUIRED) — we
# never silently fall back to a nonconvex squared form.
function _add_dc_voltage_pair_bounds!(model, net, v_dc; vars,
                                      constraint_context=nothing)
    register(family, index, cref) = _register_semantic_constraint!(
        constraint_context, family, index, cref)
    for (b, dcbus) in _ordered(get(net, "dc_bus", Dict()))
        dcbus isa Dict || continue
        ret  = _dc_return_terminal(dcbus)
        pole = get(dcbus, "pole", Dict())
        role(t) = pole isa Dict ? String(get(pole, t, "")) : ""

        lnlo = get(dcbus, "vdc_ln_min", nothing); lnhi = get(dcbus, "vdc_ln_max", nothing)
        if (lnlo !== nothing || lnhi !== nothing) && ret !== nothing
            for t in string.(get(dcbus, "terminal_names", String[]))
                (t == ret || !haskey(v_dc, (b, t))) && continue
                orient = role(t) == "POSITIVE" ? 1 : role(t) == "NEGATIVE" ? -1 : 0
                orient == 0 && error("dc_bus '$b': terminal '$t' needs a POSITIVE/" *
                    "NEGATIVE pole role to orient its line-to-neutral bound.")
                Δ = @expression(model, v_dc[(b, t)] - v_dc[(b, ret)])
                if _dc_exact_pair!(model, vars, Δ, (b, t), (b, ret), lnlo, lnhi, orient,
                        "dc_bus '$b' vdc_ln bound on '$t'";
                        on_equality=cref -> register(:dc_bus_voltage_ln_equality,
                            (b, t, ret), cref))
                    continue
                end
                _bound_oriented_diff!(model, Δ, lnlo, lnhi, orient;
                    on_upper=cref -> register(:dc_bus_voltage_ln_upper,
                        (b, t, ret), cref),
                    on_lower=cref -> register(:dc_bus_voltage_ln_lower,
                        (b, t, ret), cref))
            end
        end

        lllo = get(dcbus, "vdc_ll_min", nothing); llhi = get(dcbus, "vdc_ll_max", nothing)
        if lllo !== nothing || llhi !== nothing
            pos = _dc_terminals_with_role(dcbus, "POSITIVE")
            neg = _dc_terminals_with_role(dcbus, "NEGATIVE")
            (!isempty(pos) && !isempty(neg)) ||
                error("dc_bus '$b': line-to-line bound needs both a POSITIVE and a " *
                      "NEGATIVE pole role.")
            (haskey(v_dc, (b, pos[1])) && haskey(v_dc, (b, neg[1]))) || continue
            Δ = @expression(model, v_dc[(b, pos[1])] - v_dc[(b, neg[1])])
            _dc_exact_pair!(model, vars, Δ, (b, pos[1]), (b, neg[1]), lllo, llhi, 1,
                    "dc_bus '$b' vdc_ll bound";
                    on_equality=cref -> register(:dc_bus_voltage_ll_equality,
                        (b, pos[1], neg[1]), cref)) && continue
            _bound_oriented_diff!(model, Δ, lllo, llhi, 1;
                on_upper=cref -> register(:dc_bus_voltage_ll_upper,
                    (b, pos[1], neg[1]), cref),
                on_lower=cref -> register(:dc_bus_voltage_ll_lower,
                    (b, pos[1], neg[1]), cref))   # pos − neg ≥ 0
        end
    end
end

# DC-port-voltage expression U = v_dc[pole] − v_dc[return] (or v_dc[pole] for a
# 1-terminal earth-return port), and the (b, pole/return) keys, for a converter.
function _dc_port_voltage(model, vars, inv)
    v_dc = vars[:v_dc]
    b  = String(get(inv, "dc_bus", "")); tm = string.(get(inv, "dc_terminal_map", String[]))
    if length(tm) >= 2 && haskey(v_dc, (b, tm[1])) && haskey(v_dc, (b, tm[2]))
        return (@expression(model, v_dc[(b, tm[1])] - v_dc[(b, tm[2])]), b, tm)
    elseif length(tm) == 1 && haskey(v_dc, (b, tm[1]))
        return (v_dc[(b, tm[1])], b, tm)
    end
    return (nothing, b, tm)
end

# Build the strictly-increasing breakpoint pairs (xs in DC volts, ys in AC watts)
# of a SATURATED V–P droop characteristic: P_ac rises with the DC-port voltage
# (high DC voltage ⇒ export more to AC ⇒ relieve the bus), is flat at p_ref inside
# an optional ±deadband around v_set, and clamps to the converter power limits
# [P_lo, P_hi] outside the droop band. Returns (xs, ys) or nothing when degenerate.
function _droop_breakpoints(v_set, k, p_ref, deadband, P_lo, P_hi)
    (k > 0 && P_hi > P_lo) || return nothing
    pr = clamp(p_ref, P_lo, P_hi)
    db = max(deadband, 0.0)
    U_lo = (v_set - db) - k * (pr - P_lo)    # P_ac reaches P_lo here
    U_hi = (v_set + db) + k * (P_hi - pr)    # P_ac reaches P_hi here
    # Without a deadband the line through (v_set, pr) is straight from U_lo to
    # U_hi (slope 1/k on both sides), so v_set is no knot. Listing it would
    # leave a rounding-sized slope change there: a spurious hinge, and under
    # the exact encoding a pair at the very voltage the port regulates to.
    xs = db > 0 ? [U_lo, v_set - db, v_set + db, U_hi] : [U_lo, U_hi]
    ys = db > 0 ? [P_lo, pr, pr, P_hi]               : [P_lo, P_hi]
    # keep only strictly increasing x (drop degenerate coincident breakpoints)
    xk = Float64[xs[1]]; yk = Float64[ys[1]]
    for i in 2:length(xs)
        if xs[i] > xk[end] + 1e-9
            push!(xk, xs[i]); push!(yk, ys[i])
        end
    end
    length(xk) >= 2 ? (xk, yk) : nothing
end

"""
    _dc_seeded_reference_graph(vars) -> _DCReferenceGraph

The reference graph, seeded with every DC terminal whose voltage is already
FIXED in the model (a perfect ground, or equal `v_dc_min`/`v_dc_max`). Those
are voltage references too: a master that restates one is dependent and is not
stamped, and a master that contradicts one is reported when the model is built
rather than left for the solver to find infeasible.
"""
function _dc_seeded_reference_graph(vars)
    graph = _DCReferenceGraph()
    v_dc = get(vars, :v_dc, Dict())
    for key in sort!(collect(keys(v_dc)); by=key -> JuMP.index(v_dc[key]).value)
        JuMP.is_fixed(v_dc[key]) || continue
        _dc_reference_add!(graph, key, _DC_EARTH, JuMP.fix_value(v_dc[key]),
            "The fixed voltage of DC terminal $key")
    end
    return graph
end

"""
    _dc_reference_add!(graph, a, b, U, owner) -> Bool

Record the reference V(a) − V(b) = U in the model's reference graph. Returns
`true` when it is independent of those already recorded (its row must be
stamped) and `false` when they already imply it. Throws when they contradict
it — the condition validation reports as `E.INT.DC_REFERENCE_CONFLICT`.
"""
function _dc_reference_add!(g::_DCReferenceGraph, a, b, U::Real, owner)
    status, implied = BMOPFTools._dc_reference_record!(g, a, b, U)
    status == :conflict && throw(ArgumentError("$owner sets $U (working units) " *
        "between DC nodes $a and $b, but the voltage references already recorded " *
        "(other voltage masters, or terminals fixed by equal voltage bounds) fix " *
        "that difference at $implied. The references contradict each other " *
        "(E.INT.DC_REFERENCE_CONFLICT)."))
    return status == :independent
end

"""
    _couple_converter_to_dc!(model, vars, inv_id, inv, p_ac_expr, smax; relu_eps, relu_ops)

Lossless converter DC-port coupling plus its DC-side control law.

Always: the power drawn from the DC bus equals the converter's AC active power
`p_ac_expr` (= Σ phase P) — the bilinear `(v_pole − v_ret)·I == p_ac` — and the
port current `I` is injected into the shared DC KCL.

Control mode (`dc_control`):
- `"P"` (default): no extra constraint — the OPF dispatches the converter power.
- `"V"`: DC-voltage master — pins `v_pole − v_ret == dc_v_set` (the AC power floats
  to balance the zone). `dc_v_set` defaults to the pole-to-return `v_dc_nom`.
- `"droop"`: saturated V–P droop — `p_ac == f(v_port)` where `f` is the smooth
  piecewise-linear curve from `_droop_breakpoints` (Volt-watt/Volt-var machinery),
  rising with DC voltage and clamped at the converter power limits ±Σ s_max.

`p_ac_aux` is the same power written without products of variables (the sum
of the IBR's per-phase power auxiliaries). The smooth droop row uses it: see
the comment there.
"""
function _couple_converter_to_dc!(model, vars, inv_id, inv, p_ac_expr, smax,
                                  p_min, p_max;
                                  p_ac_aux=p_ac_expr,
                                  relu_eps::Float64=2e-3,
                                  relu_ops::Dict{Float64,Any}=Dict{Float64,Any}(),
                                  softplus::Symbol=:user_defined,
                                  net=nothing,
                                  constraint_context=nothing)
    haskey(vars, :kcl_dc) || return
    kcl = vars[:kcl_dc]
    Uport, b, tm = _dc_port_voltage(model, vars, inv)
    Uport === nothing && return
    I = vars[:idc_conv][inv_id]
    register(family, cref) = _register_semantic_constraint!(
        constraint_context, family, String(inv_id), cref)

    # Lossless power balance + KCL injection (all modes).  Uport*I is in the
    # DC-network power coordinate, while p_ac_expr is in this converter's AC-bus
    # power coordinate.  SI/classic policies store no factor (unity); zone-local
    # scaling stores S_ac/S_dc on the prepared IBR record.
    ac_to_dc = Float64(get(inv, "_ac_to_dc_power_factor", 1.0))
    register(:dc_converter_power_balance,
        @constraint(model, Uport * I == ac_to_dc * p_ac_expr))
    _dc_kcl_add!(kcl, b, tm[1], -I)                 # current drawn from pole
    length(tm) >= 2 && _dc_kcl_add!(kcl, b, tm[2], I)   # returned at the return
    _record_port!(constraint_context, :dc_converter, inv_id, 1, b, tm[1],
                  length(tm) >= 2 ? tm[2] : nothing, I, nothing, 1; domain=:dc)

    mode = String(get(inv, "dc_control", "P"))
    v_set = let s = get(inv, "dc_v_set", nothing)
        s isa Number ? Float64(s) : _dc_v_nom_port(net, b, tm)
    end

    if mode == "V"
        v_set === nothing &&
            error("IBR '$inv_id': dc_control=\"V\" needs dc_v_set (or dc_bus v_dc_nom).")
        # Voltage masters assert relations V(a) − V(b) = U between DC nodes.
        # Taken together they form a graph, and only a spanning forest of it is
        # independent: a second master on a port, a master at the far end of an
        # ideal tie, or the third side of a triangle (p−m, m−n, p−n on a
        # bipolar bus) each restate what the others already fix. A dependent
        # reference is checked for consistency and not stamped; an inconsistent
        # one is a data error. `_dc_reference_add!` does the bookkeeping.
        graph = get!(() -> _dc_seeded_reference_graph(vars), vars, :dc_voltage_references)
        a = (b, tm[1])
        c = length(tm) >= 2 ? (b, tm[2]) : _DC_EARTH
        independent = _dc_reference_add!(graph, a, c, v_set,
            "IBR '$inv_id' (dc_control=\"V\")")
        independent && register(:dc_converter_voltage_control,
            @constraint(model, Uport == v_set))

    elseif mode == "droop"
        v_set === nothing &&
            error("IBR '$inv_id': dc_control=\"droop\" needs dc_v_set (or dc_bus v_dc_nom).")
        k = Float64(get(inv, "dc_droop", 0.0))
        k > 0 || error("IBR '$inv_id': dc_control=\"droop\" needs dc_droop > 0.")
        p_ref = Float64(get(inv, "dc_p_ref", 0.0))
        db    = Float64(get(inv, "dc_deadband", 0.0))
        # Saturate at the converter's ACTUAL net active-power capability so the droop
        # clamps exactly where the P box would bind (no droop-vs-box conflict): use
        # the per-phase p_max/p_min sums when given, else ±Σs_max.
        P_hi = isempty(p_max) ? (isempty(smax) ? 0.0 : sum(smax))  : sum(p_max)
        P_lo = isempty(p_min) ? (isempty(smax) ? 0.0 : -sum(smax)) : sum(p_min)
        isfinite(P_hi) && isfinite(P_lo) || throw(ArgumentError(
            "IBR '$inv_id': dc_control=\"droop\" saturates at the active-power limits, " *
            "which must be finite; give finite p_min/p_max, or a finite s_max."))
        # The droop law is about the port voltage MAGNITUDE: a heavily loaded
        # DC bus sags towards zero whichever pole the port sits on. `Uport` is
        # signed (first minus second terminal), so on a negative pole — or a
        # reversed `dc_terminal_map` — write the curve on −Uport against
        # |v_set|. Writing it on the signed value would make the magnitude
        # RISE under load there.
        v_set == 0 && error("IBR '$inv_id': dc_control=\"droop\" needs a nonzero dc_v_set.")
        polarity = v_set < 0 ? -1.0 : 1.0
        bp = _droop_breakpoints(abs(v_set), k, p_ref, db, P_lo, P_hi)
        if bp === nothing
            error("IBR '$inv_id': degenerate droop (need dc_droop>0 and a non-empty " *
                  "s_max for the saturation limits).")
        end
        xs, ys = bp
        Ũ = polarity == 1.0 ? Uport : -Uport
        if softplus === :hull
            _dc_droop_hull!(constraint_context, model, vars, inv_id, inv, b, tm, Ũ,
                            p_ac_expr, v_set, k, p_ref, db, smax, p_min, p_max, polarity)
            return
        end
        base, triples = breakpoints_to_triples(xs, ys)
        ε  = max(relu_eps * (xs[end] - xs[1]), 1e-6)
        _check_hinge_width(softplus, triples, ε)
        op = relu_operator_for!(relu_ops, model, ε; mode=softplus)
        # Exact-encoding hinges: variable `:dc_converter_droop_hinge` and pair
        # `:dc_converter_droop_hinge`, indexed (ibr, k) in ascending knot order.
        hinge_keys = constraint_context === nothing ? nothing : (k, t, cref, _) -> begin
            index = (String(inv_id), k)
            BMOPFTools.register_opf_object!(constraint_context,
                BMOPFTools.OpfModelKey(:variable, :dc_converter_droop_hinge, index), t)
            BMOPFTools.register_opf_object!(constraint_context,
                BMOPFTools.OpfModelKey(:constraint, :dc_converter_droop_hinge, index), cref)
        end
        # Write the nonlinear row on the power auxiliaries, not on the
        # bilinear Σ v·i. Inside a nonlinear row a term such as `-vr·ci`
        # reaches MOI's ReverseAD as a three-factor product, whose
        # forward-over-reverse Hessian divides by each factor. A converter
        # pinned at zero power in a flat droop region drives its AC current to
        # tiny nonzero values, and the Hessian entries then grow like eps/|i|
        # (see `_apply_ibr_phase!`, which does the same for the IBR curves).
        register(:dc_converter_droop,
            @constraint(model, p_ac_aux == curve_expr(op, Ũ, base, triples;
                                                      register=hinge_keys)))
        softplus === :complementarity && constraint_context !== nothing &&
            _record_hull_evidence!(constraint_context, inv_id, 0, :dc_droop,
                                   Float64.(xs), Float64.(ys), 1.0, Ũ, p_ac_expr, nothing;
                                   dc_bus=b, key=:droop_exact_evidence)
    end
end

# Exact breakpoints of the saturated droop as DECLARED (SI volts and watts,
# the same law as `_droop_breakpoints`), mapped into working units by the exact
# quotients U/v_base and P/p_base. Built from the SI data, not from the scaled
# fields, so the law is the same whatever the scaling. Only exactly coincident
# knots merge: a tolerance would drop a distinct saturation knot, and the hull
# would then exclude points that satisfy the declared law.
function _droop_breakpoints_exact(inv, v_set, k, p_ref, deadband, smax, p_min, p_max)
    Rq = Rational{BigInt}
    si = get(inv, "_dc_droop_si", nothing)
    if si === nothing      # SI build: the fields are the declared data
        si = Dict{String,Any}("dc_v_set" => v_set, "dc_droop" => k, "dc_p_ref" => p_ref,
            "dc_deadband" => deadband, "s_max" => smax, "p_min" => p_min,
            "p_max" => p_max, "v_base" => 1.0, "p_base" => 1.0)
    end
    rsum(f) = sum(Rq.(Float64.(get(si, f, Float64[]))); init=Rq(0))
    nonempty(f) = !isempty(get(si, f, Float64[]))
    hi = nonempty("p_max") ? rsum("p_max") : rsum("s_max")
    lo = nonempty("p_min") ? rsum("p_min") : -rsum("s_max")
    v = abs(Rq(Float64(si["dc_v_set"])))
    kk = Rq(Float64(si["dc_droop"]))
    pr = clamp(Rq(Float64(get(si, "dc_p_ref", 0.0))), lo, hi)
    db = max(Rq(Float64(get(si, "dc_deadband", 0.0))), Rq(0))
    U_lo = (v - db) - kk * (pr - lo)
    U_hi = (v + db) + kk * (hi - pr)
    xs = db > 0 ? [U_lo, v - db, v + db, U_hi] : [U_lo, v, U_hi]
    ys = db > 0 ? [lo, pr, pr, hi] : [lo, pr, hi]
    xk = [xs[1]]; yk = [ys[1]]
    for i in 2:length(xs)
        xs[i] > xk[end] && (push!(xk, xs[i]); push!(yk, ys[i]))
    end
    vb, pb = Rq(Float64(si["v_base"])), Rq(Float64(si["p_base"]))
    return xk ./ vb, yk ./ pb
end

# Window of the oriented port voltage Ũ = σ(v_a − v_b) (or σ·v_a) from the DC
# terminal voltages' stamped bounds and fixings, by exact interval arithmetic,
# rounded outward; nothing when a side is unbounded.
function _dc_port_window(vars, b, tm, polarity)
    v_dc = vars[:v_dc]
    Rq = Rational{BigInt}
    function box(v)
        JuMP.is_fixed(v) && return (Rq(JuMP.fix_value(v)), Rq(JuMP.fix_value(v)))
        (JuMP.has_lower_bound(v) && JuMP.has_upper_bound(v)) || return nothing
        return (Rq(JuMP.lower_bound(v)), Rq(JuMP.upper_bound(v)))
    end
    a = box(v_dc[(b, tm[1])])
    a === nothing && return nothing
    lo, hi = a
    if length(tm) >= 2
        c = box(v_dc[(b, tm[2])])
        c === nothing && return nothing
        lo, hi = lo - c[2], hi - c[1]
    end
    polarity < 0 && ((lo, hi) = (-hi, -lo))
    return (BMOPFTools._round_outward(lo, :lower), BMOPFTools._round_outward(hi, :upper))
end

# The convex hull of the droop law P_ac = f(Ũ) over the port's voltage window:
# rows P_ac − α·Ũ ≤ β and ≥ β, built exactly (see the IBR hull encoding). A
# window inside one affine segment gives the same line on both sides: that is
# one equality row, not two dependent inequalities.
function _dc_droop_hull!(ctx, model, vars, inv_id, inv, b, tm, Ũ, p_ac_expr,
                         v_set, k, p_ref, db, smax, p_min, p_max, polarity)
    xs, ys = _droop_breakpoints_exact(inv, v_set, k, p_ref, db, smax, p_min, p_max)
    window = _dc_port_window(vars, b, tm, polarity)
    rows = _hull_rows_exact(xs, ys, window, nothing, inv_id, :dc_droop)
    register(family, j, cref) = BMOPFTools.register_opf_object!(ctx,
        BMOPFTools.OpfModelKey(:constraint, family, (String(inv_id), j)), cref)
    if _hull_rows_coincide(rows)
        α, β = only(rows.upper)
        register(:dc_converter_droop_hull_equality, 1,
                 @constraint(model, p_ac_expr - α * Ũ == β))
    else
        for (j, (α, β)) in enumerate(rows.upper)
            register(:dc_converter_droop_hull_upper, j, @constraint(model, p_ac_expr - α * Ũ <= β))
        end
        for (j, (α, β)) in enumerate(rows.lower)
            register(:dc_converter_droop_hull_lower, j, @constraint(model, p_ac_expr - α * Ũ >= β))
        end
    end
    _record_hull_evidence!(ctx, inv_id, 0, :dc_droop, Float64.(xs), Float64.(ys), 1.0,
                           Ũ, p_ac_expr, window; dc_bus=b)
    return nothing
end

"""
    _set_dc_start_values!(vars, net)

Warm-start the signed DC node voltages at their nominal (`v_dc_nom`) or the
midpoint of `[v_dc_min, v_dc_max]`, so Ipopt starts the bilinear converter
power-balance `(v_p − v_m)·I = P` away from the degenerate `v = 0` point.
"""
function _set_dc_start_values!(vars, net)
    haskey(vars, :v_dc) || return
    v_dc = vars[:v_dc]
    for (b, dcbus) in _ordered(get(net, "dc_bus", Dict()))
        dcbus isa Dict || continue
        terms = string.(get(dcbus, "terminal_names", String[]))
        nom   = Float64.(get(dcbus, "v_dc_nom", Float64[]))
        vmin  = Float64.(get(dcbus, "v_dc_min", Float64[]))
        vmax  = Float64.(get(dcbus, "v_dc_max", Float64[]))
        for (k, t) in enumerate(terms)
            haskey(v_dc, (b, t)) || continue
            v = v_dc[(b, t)]
            JuMP.is_fixed(v) && continue
            start = k <= length(nom) ? nom[k] :
                    (k <= length(vmin) && k <= length(vmax)) ? (vmin[k] + vmax[k]) / 2 :
                    nothing
            start === nothing || JuMP.set_start_value(v, start)
        end
    end
end

"Enforce DC KCL == 0 at every dc_bus terminal."
function _add_dc_kcl_constraints!(model, net, vars; constraint_context=nothing)
    haskey(vars, :kcl_dc) || return
    for index in _ordered_terminals(_dc_bus_terminals(net), keys(vars[:kcl_dc]))
        expr = vars[:kcl_dc][index]
        _register_semantic_constraint!(constraint_context, :kcl_dc, index,
            @constraint(model, expr == 0))
    end
end
