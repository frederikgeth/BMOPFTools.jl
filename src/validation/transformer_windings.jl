# validation/transformer_windings.jl
#
# Winding currents and ratings of a transformer, read from the case and the
# reported voltages.
#
# The rating checks of `solution_check` compare a loaded quantity with a limit.
# Neither may come from the solver's annotations (`s`, `s_max`, `cm`): the
# limit is read from the case, by the rule the OPF caps each winding with, and
# the current is the winding's own equation at the reported voltages. The
# equations are the coil incidences and leakage impedances of
# `_xfmr_port_blocks`, the data `ybus_augmented` stamps; the primitive
# admittance of `transformer_yprim` is the terminal form of the same relation.
# The operability limit margins monitor the same rows.
#
# Winding quantities, as the OPF defines them. A current is positive into the
# winding at its dotted end, and the earth branch of `r/x_neutral` is never
# part of it.
#
#   subtype              reported and coil-power current   `i_max` applies to
#   single_phase         coil current without excitation   adds the to-side excitation
#   wye_delta, delta_wye terminal current without excitation   the same
#   center_tap           terminal current with excitation  the same
#   autotransformer      coil current without excitation   adds the from-side excitation
#   open_delta_regulator coil current without excitation   the same
#   n_winding            coil current without excitation   the same

# A linear form in the terminal voltages: node => coefficient.
const _VoltageRow = Dict{_Node,ComplexF64}

function _vrow_add!(row::_VoltageRow, other::_VoltageRow, scale=1.0)
    for (node, c) in other
        row[node] = get(row, node, 0.0im) + scale * c
    end
    row
end
_vrow_scale(row::_VoltageRow, scale) = _vrow_add!(_VoltageRow(), row, scale)

function _vrow(nodes, coeffs, scale=1.0)
    row = _VoltageRow()
    for (node, c) in zip(nodes, coeffs)
        key = (string(node[1]), string(node[2]))
        row[key] = get(row, key, 0.0im) + scale * c
    end
    row
end

# The value of a row at the reported voltages and the sum of the magnitudes of
# its terms (the cancellation scale of the residual tolerances). NaN when a
# voltage is missing.
function _vrow_eval(row::_VoltageRow, bus_res)
    value = 0.0im; scale = 0.0
    for (node, c) in row
        term = c * _resid_voltage(bus_res, node)
        value += term; scale += abs(term)
    end
    value, scale
end

"""
    _xfmr_windings(x, subtype; neutral_labels=nothing) -> Vector{NamedTuple}

The windings of one transformer, one entry per result slot
(`result["transformer"][id][side][string(k)]`): `side`, `k`, the dotted
`terminal`, the `coil` voltage (`nothing` for a neutral or delta terminal,
which is not a coil), the winding `current` and the `excitation` its `i_max`
adds, as rows of coefficients on the terminal voltages.

`current` is `nothing` when the leakage is at or below the cutoff of
[`transformer_yprim`](@ref): the voltages then do not determine the current. A
center-tap unit with one zero star arm still has invertible leakage between its
ports, so its currents are determined although the primitive refuses it. Throws
for a record it cannot read.
"""
function _xfmr_windings(x::Dict{String,Any}, subtype::AbstractString; neutral_labels=nothing)
    subtype in TRANSFORMER_SUBTYPES ||
        throw(ArgumentError("unknown transformer subtype: $(repr(subtype))"))
    L = _nlabel_args(neutral_labels)
    tmf = string.(get(x, "terminal_map_from", String[])); tmt = string.(get(x, "terminal_map_to", String[]))
    yd = subtype in ("wye_delta", "delta_wye")
    if yd
        wye, delta = subtype == "wye_delta" ? (tmf, tmt) : (tmt, tmf)
        _check_yd_three_phase(_ybus_xfmr_name(x), wye, delta; nlabels=neutral_labels)
    end
    blocks = _xfmr_port_blocks(x, subtype; neutral_labels)
    cutoff = YbusCutoffs().xfmr_z_ohm
    solvable = subtype == "center_tap" ? minimum(svdvals(only(blocks)[2])) > cutoff :
        !_xfmr_leakage_policy(x, subtype, cutoff).needs_border
    y0 = complex(Float64(get(x, "g_no_load", 0.0)), Float64(get(x, "b_no_load", 0.0)))
    none = _VoltageRow()
    out = NamedTuple[]
    add!(side, k, terminal, coil, current, excitation=none) = push!(out,
        (; side, k, terminal=string(terminal), coil, current, excitation))
    # Current through each port of a block: Z⁻¹ times the port voltages
    # u1 − ratio·u2. Combined with real weights, `nothing` when Z is refused.
    function port_currents((incidence, Z))
        solvable || return nothing
        Y = inv(Z)
        ports = [_vrow_add!(_vrow(e.w1_nodes, e.w1_coeffs), _vrow(e.w2_nodes, e.w2_coeffs), -e.ratio)
                 for e in incidence]
        [foldl((row, q) -> _vrow_add!(row, ports[q], Y[p, q]), eachindex(ports); init=_VoltageRow())
         for p in eachindex(ports)]
    end
    combine(currents, weights) = currents === nothing ? nothing :
        foldl((row, (i, w)) -> _vrow_add!(row, i, w), zip(currents, weights); init=_VoltageRow())
    coil1(e) = _vrow(e.w1_nodes, e.w1_coeffs)
    coil2(e) = _vrow(e.w2_nodes, e.w2_coeffs)

    if subtype in ("single_phase", "single_phase_autotransformer", "open_delta_regulator")
        for (k, block) in enumerate(blocks)
            e = only(block[1]); i = port_currents(block)
            u1 = coil1(e); u2 = coil2(e)
            # The exciting branch sits across winding 2 of a two-winding unit
            # and across the from coil of a regulator; the open-delta `i_max`
            # leaves it out.
            from_exc = subtype == "single_phase_autotransformer" ? _vrow_scale(u1, y0) : none
            to_exc = subtype == "single_phase" ? _vrow_scale(u2, y0 / length(blocks)) : none
            add!("fr", k, e.w1_nodes[1][2], u1, combine(i, (1.0,)), from_exc)
            add!("to", k, e.w2_nodes[1][2], u2, combine(i, (-e.ratio,)), to_exc)
        end
    elseif yd
        cores = [only(b[1]) for b in blocks]
        solved = map(port_currents, blocks)
        currents = any(isnothing, solved) ? nothing : [only(i) for i in solved]
        side_w, side_d = subtype == "wye_delta" ? ("fr", "to") : ("to", "fr")
        phases = _phase_positions(wye, L...); np = _neutral_pos(wye, L...)
        for (k, t) in enumerate(wye)
            c = findfirst(==(k), phases)
            if c !== nothing
                add!(side_w, k, t, coil1(cores[c]), combine(currents, [Float64(c == j) for j in eachindex(cores)]))
            elseif k == np
                add!(side_w, k, t, nothing, combine(currents, fill(-1.0, length(cores))))
            end
        end
        # A delta terminal joins two coils: the reported current is the line's.
        for (k, t) in enumerate(delta)
            weights = [-e.ratio * sum((c for (nd, c) in zip(e.w2_nodes, e.w2_coeffs) if nd[2] == t); init=0.0)
                       for e in cores]
            add!(side_d, k, t, nothing, combine(currents, weights))
        end
    elseif subtype == "center_tap"
        block = only(blocks); i = port_currents(block)
        leg1, leg2 = block[1]
        turns = leg1.w1_coeffs[1]            # 1/N, ports are referred to the LV side
        u1 = coil2(leg1); u2 = coil2(leg2)
        exc(row, s) = row === nothing ? nothing : _vrow_add!(row, u1, s * y0)
        add!("fr", 1, tmf[1], _vrow(leg1.w1_nodes, (1.0, -1.0)), combine(i, (turns, turns)))
        add!("fr", 2, tmf[2], nothing, combine(i, (-turns, -turns)))
        add!("to", 1, tmt[1], u1, exc(combine(i, (-1.0, 0.0)), 1.0))
        add!("to", 2, tmt[2], nothing, exc(combine(i, (1.0, -1.0)), -1.0))
        add!("to", 3, tmt[3], u2, combine(i, (0.0, 1.0)))
    else # n_winding: port p joins winding 1 and winding p + 1
        for (leg, block) in enumerate(blocks)
            inc = block[1]; i = port_currents(block)
            add!("w1", leg, inc[1].w1_nodes[1][2], coil1(inc[1]), combine(i, ones(length(inc))))
            for (p, e) in enumerate(inc)
                add!("w$(p + 1)", leg, e.w2_nodes[1][2], coil2(e),
                     combine(i, [p == q ? -e.ratio : 0.0 for q in eachindex(inc)]))
            end
        end
    end
    out
end

_xfmr_cap(v) = v isa Real && !(v isa Bool) && isfinite(v) && v >= 0 ? Float64(v) : nothing
# The OPF reads a scalar `i_max_from`/`i_max_to` as the rating of winding 1.
_xfmr_entries(v) = v isa AbstractVector ? v : v === nothing ? () : (v,)
_xfmr_nameplate(x) = (s = _xfmr_cap(get(x, "s_rating", nothing)); s === nothing || iszero(s) ? nothing : s)

"""
    _xfmr_winding_caps(x, subtype, windings) -> Vector{NamedTuple}

The ratings the case puts on each winding, by the rule the OPF enforces:
`(winding, quantity, limit, field)` with `quantity` `:current` (A) or `:power`
(VA). `i_max_from` and `i_max_to` rate the winding currents one entry each.
`s_rating` rates coil power:

- `single_phase`: `s_rating / n` on each of the `n` from-side coils;
- `wye_delta`, `delta_wye`: `s_rating / 3` on each wye coil;
- `center_tap`: `s_rating` on the HV coil, half of it on each LV half winding;
- `single_phase_autotransformer`: `s_rating` on the from-side through power;
- `open_delta_regulator`: `s_rating` on the from side of each regulator;
- `n_winding`: no cap from `s_rating`; winding `j` is rated by its own `i_max`
  per leg and `s_max / n_legs`.

An absent or infinite value is not a rating. An invalid one, which includes
`s_rating = 0`, is listed by `_xfmr_invalid_ratings`.
"""
function _xfmr_winding_caps(x, subtype::AbstractString, windings)
    caps = NamedTuple[]
    add!(w, quantity, limit, field) = push!(caps, (; winding=w, quantity, limit, field))
    if subtype == "n_winding"
        for w in windings
            j = parse(Int, w.side[2:end])
            rec = x["windings"][j]
            imax = _xfmr_cap(get(rec, "i_max", nothing)); smax = _xfmr_cap(get(rec, "s_max", nothing))
            legs = count(v -> v.side == w.side, windings)
            imax === nothing || add!(w, :current, imax, "i_max")
            smax === nothing || add!(w, :power, smax / legs, "s_max")
        end
        return caps
    end
    for w in windings
        field = w.side == "fr" ? "i_max_from" : "i_max_to"
        v = _xfmr_entries(get(x, field, nothing))
        limit = w.k <= length(v) ? _xfmr_cap(v[w.k]) : nothing
        limit === nothing || add!(w, :current, limit, field)
    end
    s = _xfmr_nameplate(x)
    s === nothing && return caps
    rated_side = subtype == "delta_wye" ? "to" : "fr"
    coils = [w for w in windings if w.side == rated_side && w.coil !== nothing]
    share = subtype in ("single_phase", "wye_delta", "delta_wye") ? s / length(coils) : s
    foreach(w -> add!(w, :power, share, "s_rating"), coils)
    if subtype == "center_tap"
        foreach(w -> w.side == "to" && w.coil !== nothing && add!(w, :power, s / 2, "s_rating"), windings)
    end
    caps
end

# Every rating field the case fills in, as (field, value).
function _xfmr_rating_entries(x, subtype)
    s = get(x, "s_rating", nothing)
    nameplate = Tuple{String,Any}[("s_rating", v) for v in (s,) if v !== nothing]
    subtype == "n_winding" || return append!(nameplate, Tuple{String,Any}[(f, v)
        for f in ("i_max_from", "i_max_to") for v in _xfmr_entries(get(x, f, nothing))])
    ws = get(x, "windings", ())
    append!(nameplate, Tuple{String,Any}[(f, w[f]) for w in (ws isa AbstractVector ? ws : ()) if w isa AbstractDict
        for f in ("i_max", "s_max") if get(w, f, nothing) !== nothing])
end
# Whether a record the winding reader cannot read still declares a rating.
_xfmr_declares_rating(x, subtype) = any(((f, v),) -> _xfmr_cap(v) !== nothing && !(f == "s_rating" && (iszero(v) || subtype == "n_winding")),
                                        _xfmr_rating_entries(x, subtype))
# Fields holding something that is not a rating: not a number, NaN, negative, or
# a zero `s_rating`, which the OPF refuses. A `null` in place of a whole field is
# an absent rating; a `null` entry of an `i_max` list is not a rating.
_xfmr_invalid_ratings(x, subtype) = sort!(unique!(String[f for (f, v) in _xfmr_rating_entries(x, subtype)
    if !(v isa Real) || v isa Bool || isnan(v) || v < 0 || (f == "s_rating" && iszero(v))]))

# The record at the tap of the operating point. A tap is a decision when the
# case gives it a range; its solved value is then part of the result. A result
# that reports none (or `null`) is read at the tap the case fixes: the single
# value of its range, else the stored tap. Returns the record, the reason the
# tap is unusable or `nothing`, and whether the stored tap was assumed. The
# nodal balance tests that assumption, since a point solved at another tap does
# not balance, except for a unit without a usable leakage impedance: callers
# must treat such a unit as missing its tap. A stored tap outside the range
# cannot be the solved one, so it is never assumed.
function _xfmr_at_solved_tap(x::Dict{String,Any}, subtype, rec)
    value(v) = (t = _evidence(v); t > 0 ? t : nothing)
    # The tap, the reason it is unusable, and whether it was assumed.
    function solved(reported, stored, lo, hi)
        if reported !== nothing
            t = value(reported)
            return t, t === nothing ? "invalid_transformer_tap" : nothing, false
        end
        lo == hi && return lo, nothing, false
        t = value(stored)
        t === nothing || !(lo <= t <= hi) ? (nothing, "missing_transformer_tap", true) : (t, nothing, true)
    end
    if subtype == "open_delta_regulator"
        free = [_odr_ratio_coeff_bounds(x, k) !== nothing for k in 1:2]
        any(free) || return x, nothing, false
        reported = get(rec, "tap_ratio", nothing)
        reported === nothing || (reported isa AbstractVector && length(reported) >= 2) ||
            return x, "invalid_transformer_tap", false
        taps = map(1:2) do k
            stored = _odr_entry(get(x, "tap_ratio", nothing), k, 1.0)
            free[k] || return stored, nothing, false
            lo, hi = (_odr_entry(x[f], k, nothing) for f in ("tap_ratio_min", "tap_ratio_max"))
            solved(reported === nothing ? nothing : reported[k], stored, lo, hi)
        end
        assumed = any(last, taps)
        for (_, reason, _) in taps
            reason === nothing || return x, reason, assumed
        end
        return merge(x, Dict{String,Any}("tap_ratio" => Float64[first(t) for t in taps])), nothing, assumed
    end
    (subtype == "n_winding" || _xfmr_ratio_coeff_bounds(subtype, x) === nothing) && return x, nothing, false
    key = subtype == "single_phase_autotransformer" ? "tap_ratio" : "tap"
    t, reason, assumed = solved(get(rec, key, nothing), get(x, key, 1.0), x[key * "_min"], x[key * "_max"])
    reason === nothing || return x, reason, assumed
    merge(x, Dict{String,Any}(key => t)), nothing, assumed
end

const _XFMR_UNASSESSED_TEXT = Dict(
    "transformer_needs_ideal_coupling" =>
        "its leakage impedance is zero or too small for the voltages to determine a winding current",
    "invalid_transformer_tap" => "the result reports a tap for it that is not a positive number",
    "missing_transformer_tap" =>
        "the result reports no tap for it, and the case's tap is outside its range or cannot be " *
        "tested without a leakage impedance",
    "missing_voltage" => "the result has no voltage for one of its terminals",
    "current_not_resolved" =>
        "the loading is closer to the rating than the reported voltages can resolve, and no " *
        "reported winding current settles it",
    "invalid_rating" => "the case gives it a value that is not a valid rating",
    "transformer_record_unreadable" => "its winding equations cannot be read from the case")

"""
    _transformer_winding_states(net, result, tol) -> Vector{NamedTuple}

Every winding of every transformer at the reported operating point, grouped
per unit as `(id, subtype, x, reason, states)`. A state holds the `winding`,
its recomputed `current` (A), the `rated` current (the one `i_max` applies
to), the cancellation scale of each, the coil `voltage` (V) and the `reported`
record. A quantity the reported voltages do not determine is NaN, and `reason`
says why. `states` is `nothing` when the record is unreadable.
"""
function _transformer_winding_states(net, result)
    units = NamedTuple[]
    bus_res = _record(result, "bus"); xfmr_res = _record(result, "transformer")
    labels = _xfmr_neutral_labels(net)
    xfmrs = get(net, "transformer", Dict())
    for (subtype, sub) in (xfmrs isa AbstractDict ? xfmrs : Dict())
        sub isa AbstractDict || continue
        for (tid, raw) in sub
            raw isa AbstractDict || continue
            id = string(tid); rec = _record(xfmr_res, id)
            x = raw isa Dict{String,Any} ? raw : Dict{String,Any}(string(k) => v for (k, v) in raw)
            # A malformed record is reported by the validation checks; here it
            # leaves the unit unassessed and never stops the profile.
            windings, reason = try
                at_tap, tap_reason, assumed = _xfmr_at_solved_tap(x, subtype, rec)
                ws = _xfmr_windings(at_tap, subtype; neutral_labels=labels)
                # Nothing tests an assumed tap on a unit without winding equations.
                untested = assumed && any(w -> w.current === nothing, ws)
                ws, tap_reason === nothing && untested ? "missing_transformer_tap" : tap_reason
            catch err
                err isa InterruptException && rethrow()
                nothing, "transformer_record_unreadable"
            end
            if windings === nothing
                push!(units, (; id, subtype, x, reason, states=nothing)); continue
            end
            if reason === nothing && any(w -> w.current === nothing, windings)
                reason = "transformer_needs_ideal_coupling"
            end
            nan = complex(NaN, NaN)
            states = map(windings) do w
                voltage = w.coil === nothing ? nan : first(_vrow_eval(w.coil, bus_res))
                excitation = first(_vrow_eval(w.excitation, bus_res))
                current, scale = nan, NaN
                rated, rated_scale = nan, NaN
                if reason === nothing
                    current, scale = _vrow_eval(w.current, bus_res)
                    rated, rated_scale = _vrow_eval(_vrow_add!(copy(w.current), w.excitation), bus_res)
                end
                leaf = _record(_record(rec, w.side), string(w.k))
                (; winding=w, voltage, excitation, current, scale, rated, rated_scale, reported=leaf)
            end
            if reason === nothing && any(s -> !isfinite(s.current), states)
                reason = "missing_voltage"
            end
            push!(units, (; id, subtype, x, reason, states))
        end
    end
    units
end

_xfmr_reported_current(leaf) = _resid_complex(leaf, "cr", "ci")
# The magnitude alone, for a record without the rectangular current. A record
# with one of its two parts states no current.
function _xfmr_reported_magnitude(leaf)
    haskey(leaf, "cr") == haskey(leaf, "ci") || return NaN
    i = _xfmr_reported_current(leaf)
    isfinite(i) ? abs(i) : _evidence(get(leaf, "cm", nothing))
end

# Reported winding currents against the winding equations. The slots are
# counted from the case, so a winding the result leaves out is missing evidence.
function _transformer_current_residuals(units, findings, tol)
    rtol = tol["branch_current_rtol"]; atol = tol["branch_current_abs"]
    cap = tol["current_residual_max_A"]
    rows = _ResidRow[]
    unassessed = _SkippedRows()
    n_total = 0
    for unit in units
        if unit.states === nothing
            n_total += 1; _skip!(unassessed, unit.reason, "transformer '$(unit.id)'"); continue
        end
        for s in unit.states
            n_total += 1
            w = s.winding
            where = "transformer '$(unit.id)' winding $(w.side)/$(w.k)"
            reported = _xfmr_reported_current(s.reported)
            magnitude = _xfmr_reported_magnitude(s.reported)
            if !isfinite(s.current)
                _skip!(unassessed, something(unit.reason, "missing_voltage"), where); continue
            elseif !isfinite(magnitude)
                _skip!(unassessed, "missing_winding_current", where); continue
            end
            residual = isfinite(reported) ? abs(reported - s.current) : abs(magnitude - abs(s.current))
            scale = s.scale + magnitude
            push!(rows, _current_row(() -> (where, Dict{String,Any}("transformer" => unit.id, "side" => w.side, "winding" => w.k)),
                                     residual, magnitude + abs(s.current), scale, tol, "branch_current"))
        end
    end
    summary = _residual_summary(rows, n_total, unassessed, "A", rtol, atol,
                                _CURRENT_TOLERANCE_DEFINITION; cap)
    _residual_finding!(findings, "E.SOL.BRANCH_CURRENT_RESIDUAL", summary, "transformer winding currents",
        "the reported winding current differs from the current recomputed from the case " *
        "impedances and the reported voltages.")
    return summary
end

# The reported coil power `s` against |U|·|I| of the reported winding current,
# and the reported cap `s_max` against the rating of the case. Only a result
# that carries the annotations has such rows; `add!` receives each one.
function _transformer_annotation_rows!(add!, unit)
    unit.states === nothing && return
    caps = _xfmr_winding_caps(unit.x, unit.subtype, [s.winding for s in unit.states])
    for s in unit.states
        w = s.winding
        w.coil === nothing && continue
        where = "transformer '$(unit.id)' winding $(w.side)/$(w.k)"
        reported = _evidence(get(s.reported, "s", nothing))
        computed = abs(s.voltage) * _xfmr_reported_magnitude(s.reported)
        isfinite(reported) && add!("$where coil power", w, reported, computed)
        reported = _evidence(get(s.reported, "s_max", nothing))
        c = findfirst(c -> c.quantity === :power && c.winding === w, caps)
        isfinite(reported) && c !== nothing && add!("$where power cap", w, reported, caps[c].limit)
    end
end

"""
    _transformer_rating_checks(units, tol, bound_status) -> Vector{NamedTuple}

Compare each rating of the case with the loading of its winding, as
`(unit, cap, value, basis, status, reason)` with `status` `:within`,
`:active`, `:violated` or `:unassessed`.

The loading is the recomputed current, or the coil voltage times it. Voltage
errors of `branch_current_rtol` move that current by up to the failure limit of
the winding current check; when that interval straddles the acceptance limit, the
reported winding current decides if it satisfies the winding equation within its
tolerance. When the voltages do not determine the current at all, a reported
loading above the rating is a violation, and one below it is not evidence of
compliance: the rating stays unassessed.
"""
function _transformer_rating_checks(units, tol, bound_status)
    out = NamedTuple[]
    status(value, limit) = ((viol, act) = bound_status(value, nothing, limit);
                            viol ? :violated : act ? :active : :within)
    for unit in units
        if !isempty(_xfmr_invalid_ratings(unit.x, unit.subtype))
            push!(out, (; unit, cap=nothing, value=NaN, basis="none", status=:unassessed, reason="invalid_rating"))
        end
        if unit.states === nothing
            _xfmr_declares_rating(unit.x, unit.subtype) && push!(out, (; unit, cap=nothing,
                value=NaN, basis="none", status=:unassessed, reason=unit.reason))
            continue
        end
        for cap in _xfmr_winding_caps(unit.x, unit.subtype, [s.winding for s in unit.states])
            s = unit.states[findfirst(s -> s.winding === cap.winding, unit.states)]
            power = cap.quantity === :power
            scale = power ? abs(s.voltage) : 1.0
            value = power ? scale * abs(s.current) : abs(s.rated)
            # The same loading from the reported winding current.
            reported_i = _xfmr_reported_current(s.reported)
            reported = power ? scale * _xfmr_reported_magnitude(s.reported) :
                iszero(s.excitation) ? _xfmr_reported_magnitude(s.reported) : abs(reported_i + s.excitation)
            power && !isfinite(reported) && (reported = _evidence(get(s.reported, "s", nothing)))
            agreement, u = scale .* _current_limits(tol, "branch_current", 2abs(power ? s.current : s.rated),
                                                    power ? s.scale : s.rated_scale)
            add!(value, basis, status, reason=nothing) = push!(out, (; unit, cap, value, basis, status, reason))
            if isfinite(value)
                if status(max(value - u, 0.0), cap.limit) === :violated
                    add!(value, "recomputed", :violated)
                elseif status(value + u, cap.limit) !== :violated
                    add!(value, "recomputed", status(value, cap.limit))
                elseif isfinite(reported) && abs(reported - value) <= agreement
                    add!(reported, "reported", status(reported, cap.limit))
                else
                    add!(value, "recomputed", :unassessed, "current_not_resolved")
                end
            elseif isfinite(reported) && status(reported, cap.limit) === :violated
                add!(reported, "reported", :violated)
            else
                add!(reported, "none", :unassessed, something(unit.reason, "missing_voltage"))
            end
        end
    end
    out
end
