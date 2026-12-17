# Limit margins and grid strength for `check_operability`.
#
# Limit margins. Along a stress direction λ (λ = 1 at the solved point), the
# tangent dV/dλ = −J⁻¹ ∂F/∂λ comes from the Jacobian already factorized for
# the regularity check: one sparse solve per direction. Each monitored
# quantity m(V) (a voltage magnitude or a conductor current) changes at
# dm/dλ = Re(conj(x)·dx/dλ)/|x|, and its limit is reached, to first order, at
# Δλ = (limit − m) / (dm/dλ). The smallest such Δλ in each sense is the first
# limit reached. Two directions:
#
#   load              every load scaled uniformly, its constant-impedance share
#                     included; ∂F/∂λ is the full load current;
#   ibr_active_power  the active power of every IBR held at its setpoint;
#                     ∂F/∂λ is the current of that active power. A coil whose
#                     binding Volt-watt cap is closed is curtailed and does not
#                     scale.
#
# Grid strength. For each IBR, the Thevenin impedance of the passive network
# (loads removed) seen by its coils driven together in the pattern of their
# own solved voltages: Z = (Σ conj(û_k) c_kᵀ) Y_ff⁻¹ (Σ û_j c_j) / n, with û the
# unit coil-voltage phasors and c_k the coil incidence on the free nodes. For a
# single coil it is the driving-point impedance; for a balanced three-phase
# unit, the positive-sequence one. The short-circuit power is n·V²/|Z| and the
# short-circuit ratio its quotient by the unit's rating. Voltage sources are
# ideal, so only the impedance modeled in the case counts.

const _MARGIN_DIRECTIONS = (
    ("load", "every load scaled uniformly, its constant-impedance share included"),
    ("ibr_active_power", "the active power of every IBR at its setpoint scaled uniformly; " *
                         "IBRs curtailed by a binding Volt-watt cap do not scale"))

# conj(S) of a component with every term of its laws (the constant-impedance
# share included), as `_fd_conj_power_and_slope` computes without it.
function _margin_conj_power(c::LoadComponent, a::Float64)
    s = 0.0im
    for (law, unit) in ((c.p, 1.0 + 0.0im), (c.q, -1.0im))
        for t in load_law_terms(law; constant_impedance=true)
            s += unit * t.coefficient * a^t.exponent
        end
    end
    s
end

_margin_ibr_ids(net) = Set{String}(string(id) for (id, d) in get(net, "ibr", Dict()) if d isa AbstractDict)

# ∂F/∂λ over eq.free for a direction, and the active power it scales [W]
# (consumed for loads, exported for IBRs).
function _margin_direction_current(eq::FrozenDispatchEquilibrium, V::AbstractVector{ComplexF64},
                                   direction::String, ibr_ids::Set{String})
    Ffull = zeros(ComplexF64, length(eq.nodes))
    scaled = 0.0; n = 0
    for (k, (c, (p, q))) in enumerate(zip(eq.components, eq._component_rows))
        injection = startswith(c.load_id, "inj_")
        u = _fd_coil_voltage(V, p, q)
        a = abs(u)
        a > 0 || continue
        if direction == "load"
            injection && continue
            s = _margin_conj_power(c, a)
            scaled += real(s)
        else
            injection && c.load_id[5:end] in ibr_ids || continue
            closure = eq._closures[k]
            closure !== nothing && closure.p !== nothing && continue   # curtailed
            s = sum((t.coefficient * a^t.exponent for t in load_law_terms(c.p; constant_impedance=true));
                    init=0.0) + 0.0im
            scaled -= real(s)
        end
        iszero(s) && continue
        n += 1
        I = s / conj(u)
        p == 0 || (Ffull[p] += I)
        q == 0 || (Ffull[q] -= I)
    end
    Ffull[eq.free], scaled, n
end

# Monitored quantities: (kind, record, value, limit_lo, limit_hi, x(V), dx(dV))
# where the quantity is |x|. Voltage limits as the profiler reads them:
# v_min/v_max phase-to-earth, vpn phase-to-neutral, vpp per phase pair; line
# i_max per conductor at each end (line field over linecode field).
function _margin_monitors(eq::FrozenDispatchEquilibrium, net::Dict{String,Any};
                          xfmr_net::Dict{String,Any}=net)
    mons = NamedTuple[]
    row(bus, t) = get(eq.index, (bus, t), nothing)
    # The profiler's own reading of the bus voltage limits (`_bus_voltage_limits`).
    for e in _bus_voltage_limits(net)
        (e.lb === nothing && e.ub === nothing) && continue
        ra = row(e.bus, e.a); ra === nothing && continue
        rb = e.b === nothing ? 0 : row(e.bus, e.b); rb === nothing && continue
        rec = Dict{String,Any}("bus" => e.bus)
        e.flavour == "vpp" ? (rec["pair"] = e.label) : (rec["terminal"] = e.a)
        push!(mons, (kind=e.flavour, record=rec, rows=((ra, 1.0), (rb, -1.0)),
                     lo=e.lb === nothing ? nothing : Float64(e.lb),
                     hi=e.ub === nothing ? nothing : Float64(e.ub)))
    end
    linecodes = get(net, "linecode", Dict())
    n_unassessed = 0
    for (lid, line) in get(net, "line", Dict())
        line isa Dict || continue
        all(k -> _line_conductor_i_max(line, linecodes, k) === nothing,
            1:max(length(get(line, "terminal_map_from", String[])), 1)) && continue
        nodes, Y = try
            _line_yprim(line, linecodes)
        catch err
            err isa ArgumentError || rethrow()
            n_unassessed += 1; continue
        end
        n = length(nodes) ÷ 2
        n == 0 && continue
        rows = [row(nd...) for nd in nodes]
        any(isnothing, rows) && (n_unassessed += 1; continue)
        for k in 1:n
            lim = _line_conductor_i_max(line, linecodes, k)
            lim === nothing && continue
            for (side, a) in (("fr", k), ("to", k + n))
                push!(mons, (kind="i", record=Dict{String,Any}("line" => string(lid),
                             "terminal" => nodes[k][2], "side" => side),
                             rows=Tuple((rows[b], Y[a, b]) for b in 1:2n), lo=nothing, hi=lim))
            end
        end
    end
    n_xfmr_unassessed = _margin_transformer_monitors!(mons, eq, xfmr_net, row)
    n_coil_unassessed = _margin_coil_monitors!(mons, eq, net)
    mons, n_unassessed, n_xfmr_unassessed, n_coil_unassessed
end

# Transformer terminal currents against i_max_from / i_max_to, from the
# primitive admittance with the taps the equilibrium uses (`xfmr_net`, the
# projected network). The OPF reports and limits one current per terminal of
# the map on wye_delta, delta_wye and center_tap units and one per winding pair
# on single_phase units, there the current of the pair's first terminal;
# autotransformers, open-delta regulators and n-winding units report winding
# currents that are not terminal currents and are counted as unassessed.
function _margin_transformer_monitors!(mons, eq, net, row)
    n_unassessed = 0
    labels = _xfmr_neutral_labels(net)
    for (subtype, sub) in get(net, "transformer", Dict())
        sub isa AbstractDict || continue
        for (tid, x) in sub
            x isa AbstractDict || continue
            rated = any(f -> get(x, f, nothing) isa AbstractVector && !isempty(x[f]),
                        ("i_max_from", "i_max_to")) ||
                    any(w -> w isa AbstractDict && get(w, "i_max", nothing) isa AbstractVector &&
                             !isempty(w["i_max"]), get(x, "windings", ()))
            rated || continue
            if !(subtype in ("single_phase", "wye_delta", "delta_wye", "center_tap"))
                n_unassessed += 1; continue
            end
            # The OPF limits the winding currents; a neutral grounding
            # impedance (r/x_neutral) is an earth branch outside them.
            xw = filter(kv -> !startswith(kv[1], "r_neutral_") && !startswith(kv[1], "x_neutral_"), x)
            nodes, Y = try
                transformer_yprim(xw, subtype; neutral_labels=labels)
            catch err
                err isa ArgumentError || rethrow()
                n_unassessed += 1; continue
            end
            rows = [row(nd...) for nd in nodes]
            any(isnothing, rows) && (n_unassessed += 1; continue)
            for (side, field, bus_key, map_key) in (("fr", "i_max_from", "bus_from", "terminal_map_from"),
                                                    ("to", "i_max_to", "bus_to", "terminal_map_to"))
                lims = get(x, field, nothing)
                lims isa AbstractVector || continue
                tm = Vector{String}(get(x, map_key, String[]))
                bus = String(get(x, bus_key, ""))
                terminals = subtype == "single_phase" ?
                    [tm[p] for (p, _) in _xfmr_winding_pairs(tm, _nlabel_args(labels)...)] : tm
                for (k, t) in enumerate(terminals)
                    k <= length(lims) && lims[k] isa Real || continue
                    a = findfirst(==((bus, t)), nodes)
                    a === nothing && continue
                    push!(mons, (kind="i_xfmr", record=Dict{String,Any}("transformer" => string(tid),
                                 "side" => side, "winding" => k, "terminal" => t),
                                 rows=Tuple((rows[b], Y[a, b]) for b in eachindex(rows)),
                                 lo=nothing, hi=Float64(lims[k])))
                end
            end
        end
    end
    n_unassessed
end

# Generator and IBR coils: the current |S̄(|u|)|/|u| against `i_max` and the
# apparent power |S̄(|u|)| against `s_max`, as the OPF limits them: a device
# with one coil (single-phase, or a delta across two terminals) against the
# tightest `i_max` entry, otherwise coil k against `i_max[k]`, and a trailing
# entry `i_max[n + 1]` against the neutral return of a wye device's n ≥ 2
# coils. All move with the coil voltages through the frozen setpoints or the
# closed droop laws, and the IBR export direction scales the active power at
# the setpoints as well. Returns the number of coils left out (a device whose
# `i_max` has no entry for the coil).
function _margin_coil_monitors!(mons, eq, net)
    n_unassessed = 0
    coils = Dict{Tuple{String,String},Vector{Int}}()
    for (k, c) in enumerate(eq.components)
        startswith(c.load_id, "inj_") || continue
        id = c.load_id[5:end]
        family = haskey(get(net, "generator", Dict()), id) ? "generator" :
                 haskey(get(net, "ibr", Dict()), id) ? "ibr" : nothing
        family === nothing || push!(get!(coils, (family, id), Int[]), k)
    end
    for ((family, id), ks) in sort!(collect(coils); by=first)
        dev = net[family][id]
        num(key, i) = (v = _rating_at(get(dev, key, nothing), i); v isa Real ? Float64(v) : nothing)
        imaxs = get(dev, "i_max", nothing)
        imaxs isa AbstractVector || (imaxs = nothing)
        for k in ks
            c = eq.components[k]
            rec = Dict{String,Any}(family => string(id), "coil" => c.index, "terminal" => c.positive[2])
            smax = num("s_max", c.index)
            smax === nothing || push!(mons, (kind="s_coil", record=rec, component=k, lo=nothing, hi=smax))
            imaxs === nothing && continue
            imax = length(ks) == 1 ?
                minimum((Float64(v) for v in imaxs if v isa Real); init=Inf) : num("i_max", c.index)
            (imax === nothing || !isfinite(imax)) && (n_unassessed += 1; continue)
            push!(mons, (kind="i_coil", record=copy(rec), component=k, lo=nothing, hi=imax))
        end
        # The neutral return of a wye device: minus the sum of its coil currents.
        # Like the OPF, only where the coils share a neutral terminal; a wye
        # device whose coils return to earth has no neutral current to limit.
        n = length(ks)
        (imaxs !== nothing && n >= 2 && length(imaxs) == n + 1 && imaxs[end] isa Real) || continue
        cs = [eq.components[k] for k in ks]
        all(c -> c.configuration != "DELTA" && c.negative !== nothing, cs) &&
            length(unique(c.negative for c in cs)) == 1 || continue
        push!(mons, (kind="i_neutral", record=Dict{String,Any}(family => string(id), "coil" => "neutral",
                     "terminal" => cs[1].negative[2]), components=ks, lo=nothing, hi=Float64(imaxs[end])))
    end
    n_unassessed
end

# |x| and its rate along the tangent dV (per unit of the direction's scale),
# for a monitor. A coil monitor's power moves with the coil voltage and, in
# the IBR export direction, with the scaled active power `explicit`.
function _margin_value_rate(mon, V, dV, eq, explicit)
    if haskey(mon, :rows)
        x = _margin_eval(mon.rows, V)
        m = abs(x)
        return m, m > 0 ? real(conj(x) * _margin_eval(mon.rows, dV)) / m : 0.0
    end
    if mon.kind == "i_neutral"
        x = 0.0im; dx = 0.0im
        for k in mon.components
            I, dI = _margin_coil_current(k, V, dV, eq, explicit)
            x += I; dx += dI
        end
        m = abs(x)
        return m, m > 0 ? real(conj(x) * dx) / m : 0.0
    end
    k = mon.component
    p, q = eq._component_rows[k]
    u = _fd_coil_voltage(V, p, q); a = abs(u)
    a > 0 || return 0.0, 0.0
    da = real(conj(u) * _fd_coil_voltage(dV, p, q)) / a
    sbar, dsbar = _fd_conj_power_and_slope(eq.components[k], a, eq._closures[k])
    S = abs(sbar)
    S > 0 || return 0.0, 0.0
    dS = real(conj(sbar) * (dsbar * da + get(explicit, k, 0.0))) / S
    mon.kind == "s_coil" ? (S, dS) : (S / a, (dS * a - S * da) / a^2)
end

# The complex coil current I = s̄/ū (from the positive to the negative
# terminal) and its rate along dV.
function _margin_coil_current(k, V, dV, eq, explicit)
    p, q = eq._component_rows[k]
    u = _fd_coil_voltage(V, p, q); a = abs(u)
    a > 0 || return 0.0im, 0.0im
    du = _fd_coil_voltage(dV, p, q)
    da = real(conj(u) * du) / a
    sbar, dsbar = _fd_conj_power_and_slope(eq.components[k], a, eq._closures[k])
    I = sbar / conj(u)
    I, (dsbar * da + get(explicit, k, 0.0)) / conj(u) - I * conj(du) / conj(u)
end

_margin_eval(rows, V) = sum((r == 0 ? 0.0im : w * V[r] for (r, w) in rows); init=0.0im)

# First limit reached in each sense along the tangent dV.
# A value within the profiler's violation tolerance of its limit is at the
# limit (`at_limit`, delta 0), not past it: an OPF solves to that tolerance.
function _margin_first_limits(mons, V, dV, horizon::Float64, tol;
                              eq=nothing, explicit=Dict{Int,Float64}())
    best = Dict{String,Tuple{Float64,Any}}("increase" => (Inf, nothing), "decrease" => (Inf, nothing))
    for mon in mons
        m, dm = _margin_value_rate(mon, V, dV, eq, explicit)
        m > 0 || continue
        isfinite(dm) && abs(dm) > eps(m) || continue
        for (sense, sgn) in (("increase", 1.0), ("decrease", -1.0))
            rate = sgn * dm                          # change of m per unit of Δλ in this sense
            lim, bound = rate > 0 ? (mon.hi, "max") : (mon.lo, "min")
            lim === nothing && continue
            slack = max(tol["bound_violation_rtol"] * abs(Float64(lim)), tol["bound_violation_abs"])
            gap = (Float64(lim) - m) * sign(rate)    # > 0 short of the limit, < 0 past it
            at_limit = abs(gap) <= slack
            δ = at_limit ? 0.0 : max(gap / abs(rate), 0.0)
            # Shrinking by more than the whole solved quantity reverses it: no limit.
            sense == "decrease" && δ > 1 && continue
            δ < best[sense][1] || continue
            rec = copy(mon.record)
            unit_kind = mon.kind in ("i", "i_xfmr", "i_coil", "i_neutral") ? "i_max" :
                        mon.kind == "s_coil" ? "s_max" : "$(mon.kind)_$bound"
            merge!(rec, Dict{String,Any}("delta" => _json_number(δ),
                "scale" => _json_number(1 + sgn * δ), "beyond_horizon" => δ > horizon,
                "limit_kind" => unit_kind,
                "value" => _json_number(m), "limit" => Float64(lim),
                "sensitivity" => _json_number(dm), "at_limit" => at_limit,
                "violated" => !at_limit && gap < 0))
            best[sense] = (δ, rec)
        end
    end
    Dict(k => v[2] for (k, v) in best)
end

# ∂S̄/∂λ held at fixed voltage, per component, for the coils a direction
# scales itself: the IBR export direction scales the active power at the
# setpoint of every IBR coil not curtailed by a binding Volt-watt cap.
function _margin_explicit(eq::FrozenDispatchEquilibrium, net, direction::String)
    out = Dict{Int,Float64}()
    direction == "ibr_active_power" || return out
    ibr_ids = _margin_ibr_ids(net)
    for (k, (c, (p, q))) in enumerate(zip(eq.components, eq._component_rows))
        startswith(c.load_id, "inj_") && c.load_id[5:end] in ibr_ids || continue
        closure = eq._closures[k]
        closure !== nothing && closure.p !== nothing && continue
        all(t -> iszero(t.exponent), load_law_terms(c.p; constant_impedance=true)) || continue
        out[k] = sum((t.coefficient for t in load_law_terms(c.p; constant_impedance=true)); init=0.0)
    end
    out
end

# The tangent dV/dλ along each stress direction, from the factorized
# per-unit Jacobian F: one sparse solve per direction. Returns, per direction,
# the per-unit tangent `t` over the active free nodes (real parts, then
# imaginary), the SI tangent `dV` over every node, the active power scaled,
# the coils scaled, and a `reason` when there is no tangent.
function _operability_directions(eq::FrozenDispatchEquilibrium, net::Dict{String,Any},
                                 V::AbstractVector{ComplexF64}, active::AbstractVector{Int},
                                 keep::AbstractVector{Int}, scale::AbstractVector{Float64},
                                 F, s_base::Float64)
    m = length(active)
    ibr_ids = _margin_ibr_ids(net)
    out = Dict{String,Any}()
    for (direction, _) in _MARGIN_DIRECTIONS
        dF, scaled, n = _margin_direction_current(eq, V, direction, ibr_ids)
        rec = (t=nothing, dV=nothing, scaled=scaled, n=n, reason=nothing)
        if n == 0
            rec = merge(rec, (reason="nothing_to_scale",))
        else
            t = F \ (-scale .* vcat(real(dF), imag(dF))[keep] ./ s_base)
            if all(isfinite, t)
                dV = zeros(ComplexF64, length(eq.nodes))
                for (k, i) in enumerate(active)
                    dV[i] = complex(scale[k] * t[k], scale[k + m] * t[k + m])
                end
                rec = merge(rec, (t=t, dV=dV))
            else
                rec = merge(rec, (reason="tangent_not_finite",))
            end
        end
        out[direction] = rec
    end
    out
end

# Sensitivity of the voltages to the load: the largest per-unit change per
# unit of load scale (the `load` direction), and where it occurs.
function _operability_tangent(eq::FrozenDispatchEquilibrium, active::AbstractVector{Int}, dirs)
    d = dirs["load"]
    d.t === nothing && return nothing
    m = length(active)
    mags = [hypot(d.t[k], d.t[k + m]) for k in 1:m]
    k = argmax(mags)
    node = eq.nodes[active[k]]
    Dict{String,Any}("max_sensitivity_pu" => _json_number(mags[k]),
        "node" => "$(node[1]).$(node[2])", "bus" => node[1], "direction" => "load",
        "description" => first(x[2] for x in _MARGIN_DIRECTIONS if x[1] == "load"),
        "estimate" => "first-order sensitivity at the solved point; not a margin")
end

function _operability_limit_margins(eq::FrozenDispatchEquilibrium, net::Dict{String,Any},
                                    V::AbstractVector{ComplexF64}, dirs, horizon::Float64,
                                    tol=_solution_tolerances(); xfmr_net::Dict{String,Any}=net)
    mons, n_unassessed, n_xfmr, n_coil = _margin_monitors(eq, net; xfmr_net)
    block = Dict{String,Any}("status" => "assessed", "reason" => nothing,
        "n_limits" => length(mons), "n_lines_unassessed" => n_unassessed,
        "n_transformers_unassessed" => n_xfmr, "n_coils_unassessed" => n_coil,
        "horizon" => horizon,
        "estimate" => "first-order extrapolation along the tangent at the solved point; " *
            "not a certified margin. delta is the change of the scaled quantity as a " *
            "fraction of its solved value, scale = 1 ± delta the resulting multiple of it; " *
            "beyond_horizon marks a delta above horizon, where the second-order error " *
            "can dominate",
        "directions" => Dict{String,Any}[])
    if isempty(mons)
        block["status"] = "not_assessed"; block["reason"] = "no_limits"
        return block
    end
    for (direction, description) in _MARGIN_DIRECTIONS
        d = dirs[direction]
        rec = Dict{String,Any}("direction" => direction, "description" => description,
                               "scaled_active_power_W" => _json_number(d.scaled), "n_coils" => d.n,
                               "increase" => nothing, "decrease" => nothing, "reason" => d.reason)
        push!(block["directions"], rec)
        d.dV === nothing && continue
        first_limits = _margin_first_limits(mons, V, d.dV, horizon, tol; eq,
                                            explicit=_margin_explicit(eq, net, direction))
        rec["increase"] = first_limits["increase"]
        rec["decrease"] = first_limits["decrease"]
    end
    block
end

# Solve T x = b for a lower-triangular CSC matrix T (diagonal stored first in
# each column) and a sparse b, touching only the reach of b's nonzeros in the
# graph of T (Gilbert and Peierls 1988): the cost is proportional to the
# entries of T in that reach, not to the size of T. `x` (zeros on entry) and
# `mark` (false on entry) are work arrays of length size(T, 1), returned to that
# state; the result is the reach in topological order and the solution there.
function _sparse_lower_solve!(x::Vector{T}, mark::Vector{Bool}, L::SparseMatrixCSC{T},
                              idx::AbstractVector{Int}, val::AbstractVector) where {T}
    colptr, rowval, nzval = L.colptr, L.rowval, L.nzval
    order = Int[]                      # post-order of the depth-first search
    stack = Int[]; next = Int[]
    for s in idx
        mark[s] && continue
        mark[s] = true
        push!(stack, s); push!(next, colptr[s] + 1)
        while !isempty(stack)
            j = stack[end]; p = next[end]
            if p < colptr[j + 1]
                next[end] = p + 1
                i = rowval[p]
                mark[i] || (mark[i] = true; push!(stack, i); push!(next, colptr[i] + 1))
            else
                pop!(stack); pop!(next); push!(order, j)
            end
        end
    end
    reverse!(order)                    # topological: every j before the rows it updates
    for (k, s) in enumerate(idx)
        x[s] += val[k]
    end
    vals = Vector{T}(undef, length(order))
    for (k, j) in enumerate(order)
        xj = x[j] / nzval[colptr[j]]
        for p in (colptr[j] + 1):(colptr[j + 1] - 1)
            x[rowval[p]] -= nzval[p] * xj
        end
        vals[k] = xj
    end
    for j in order
        x[j] = zero(T); mark[j] = false
    end
    order, vals
end

# conj(b)ᵀ Y⁻¹ b for a sparse b, from the LU factors of Y: with
# (R Y)[p, q] = L U, conj(b)ᵀ Y⁻¹ b = (U⁻ᵀ conj(b)[q])ᵀ (L⁻¹ (R b)[p]), two
# triangular solves over the reach of b's nonzeros only.
struct _ReachLU
    L::SparseMatrixCSC{ComplexF64,Int}
    Ut::SparseMatrixCSC{ComplexF64,Int}
    pinv::Vector{Int}
    qinv::Vector{Int}
    Rs::Vector{Float64}
    x::Vector{ComplexF64}
    mark::Vector{Bool}
end

function _ReachLU(F)
    n = length(F.p)
    _ReachLU(F.L, sparse(transpose(F.U)), invperm(F.p), invperm(F.q), F.Rs,
             zeros(ComplexF64, n), zeros(Bool, n))
end

function _quadratic_form(R::_ReachLU, idx::Vector{Int}, val::Vector{ComplexF64})
    oh, h = _sparse_lower_solve!(R.x, R.mark, R.L, R.pinv[idx], R.Rs[idx] .* val)
    og, g = _sparse_lower_solve!(R.x, R.mark, R.Ut, R.qinv[idx], conj.(val))
    for (k, j) in enumerate(og)
        R.x[j] = g[k]
    end
    total = sum((R.x[j] * h[k] for (k, j) in enumerate(oh)); init=0.0im)
    for j in og
        R.x[j] = 0.0im
    end
    total
end

function _operability_grid_strength(eq::FrozenDispatchEquilibrium, net::Dict{String,Any},
                                    V::AbstractVector{ComplexF64}, active::AbstractVector{Int},
                                    opts::AbstractDict)
    block = Dict{String,Any}("status" => "not_assessed", "reason" => nothing,
        "scr_min" => Float64(opts["scr_min"]), "ibrs" => Dict{String,Any}[],
        "network" => "passive network with the loads removed; voltage sources are ideal, " *
            "so only the impedance modeled in the case counts",
        "voltage_basis" => "nominal coil voltage where the case gives one, else the solved one",
        "interaction" => nothing)
    ibr = get(net, "ibr", Dict())
    coils = Dict{String,Vector{Int}}()
    for (k, c) in enumerate(eq.components)
        startswith(c.load_id, "inj_") || continue
        id = c.load_id[5:end]
        haskey(ibr, id) && push!(get!(coils, id, Int[]), k)
    end
    isempty(coils) && (block["reason"] = "no_ibr"; return block)
    length(coils) > Int(opts["grid_strength_max_ibrs"]) &&
        (block["reason"] = "ibr_budget_exceeded"; return block)
    # The passive network: eq.Y less the constant-impedance share of each load,
    # which ybus_linearized folded in (I = (p₂ − j q₂)·u for a ZIP load).
    Y = copy(eq.Y)
    for (c, (p, q)) in zip(eq.components, eq._component_rows)
        y = 0.0im
        for (law, unit) in ((c.p, 1.0 + 0.0im), (c.q, -1.0im))
            law.exponential === nothing && (y += unit * law.quadratic)
        end
        iszero(y) && continue
        p == 0 || (Y[p, p] -= y)
        q == 0 || (Y[q, q] -= y)
        p == 0 || q == 0 || (Y[p, q] += y; Y[q, p] += y)
    end
    pos = zeros(Int, length(eq.nodes))
    for (k, i) in enumerate(active)
        pos[i] = k
    end
    F = try
        lu(Y[active, active]; check=false)
    catch err
        err isa LinearAlgebra.SingularException || rethrow()
        nothing
    end
    (F === nothing || !issuccess(F)) && (block["reason"] = "network_singular_without_loads"; return block)
    block["status"] = "assessed"
    # One small quadratic form per IBR over the reach of its terminals in the
    # factors, instead of a full solve each (`_quadratic_form`).
    R = _ReachLU(F)
    pattern = Dict{String,Any}()      # per IBR: terminal pattern, coils, Z_ii, rating
    for id in sort!(collect(keys(coils)))
        dev = ibr[id]
        b = Dict{Int,ComplexF64}()
        vsq = 0.0; rating = 0.0; n = 0; complete = true
        for k in coils[id]
            c = eq.components[k]; (p, q) = eq._component_rows[k]
            u = _fd_coil_voltage(V, p, q)
            abs(u) > 0 || (complete = false; break)
            û = u / abs(u)
            p != 0 && pos[p] != 0 && (b[pos[p]] = get(b, pos[p], 0.0im) + û)
            q != 0 && pos[q] != 0 && (b[pos[q]] = get(b, pos[q], 0.0im) - û)
            vn = c.v_nominal === nothing ? abs(u) : c.v_nominal
            vsq += vn^2
            r = _rating_at(get(dev, "s_max", nothing), c.index)
            r === nothing ? (complete = false) : (rating += r)
            n += 1
        end
        rec = Dict{String,Any}("ibr" => id, "bus" => string(get(dev, "bus", "")), "n_coils" => n,
            "z_thevenin_ohm" => nothing, "x_over_r" => nothing, "s_short_circuit_VA" => nothing,
            "s_rated_VA" => complete ? rating : nothing, "scr" => nothing,
            "scr_interaction" => nothing, "strongest_neighbor" => nothing,
            "section" => nothing, "section_transformers" => String[],
            "neighbor_rating_weighted_VA" => nothing)
        push!(block["ibrs"], rec)
        filter!(kv -> !iszero(kv[2]), b)
        (n == 0 || isempty(b)) && continue
        idx = collect(keys(b))
        Z = _quadratic_form(R, idx, [b[i] for i in idx]) / n   # Σ conj(û_k) c_kᵀ Y⁻¹ Σ û_j c_j / n
        isfinite(Z) && abs(Z) > 0 || continue
        rec["z_thevenin_ohm"] = Dict{String,Any}("re" => real(Z), "im" => imag(Z))
        rec["x_over_r"] = _json_number(imag(Z) / real(Z))
        ssc = vsq / abs(Z)                              # n coils, each V²/|Z|
        rec["s_short_circuit_VA"] = ssc
        complete && rating > 0 && (rec["scr"] = ssc / rating)
        pattern[id] = (idx=idx, val=[b[i] for i in idx], n=n, z=Z,
                       rating=complete && rating > 0 ? rating : nothing, rec=rec)
    end
    # IBRs without a usable Thevenin impedance (a zero coil voltage, or a
    # zero or non-finite Z) are neither assessed nor neighbors.
    block["interaction"] = _grid_strength_interaction!(pattern, F, length(active), opts;
                                                       n_left_out=length(block["ibrs"]) - length(pattern))
    # Feeder sections: the buses joined by lines and closed switches, so that
    # transformers separate them. Units on one section share its impedance.
    section, fed_by = _feeder_sections(net)
    for rec in block["ibrs"]
        sid = get(section, rec["bus"], rec["bus"])
        rec["section"] = sid
        rec["section_transformers"] = get(fed_by, sid, String[])
    end
    block
end

# Each bus's feeder section (named by its first bus in sorted order) and, per
# section, the transformers with a terminal bus in it.
function _feeder_sections(net)
    parent = Dict{String,String}()
    find(b) = (p = get!(parent, b, b); p == b ? b : (r = find(p); parent[b] = r; r))
    unite(a, b) = ((ra, rb) = (find(a), find(b)); ra == rb || (ra < rb ? parent[rb] = ra : parent[ra] = rb))
    for b in keys(get(net, "bus", Dict()))
        find(String(b))
    end
    for kind in ("line", "switch"), (id, br) in get(net, kind, Dict())
        br isa AbstractDict || continue
        kind == "switch" && get(br, "open_switch", false) === true && continue
        a = get(br, "bus_from", nothing); b = get(br, "bus_to", nothing)
        a isa AbstractString && b isa AbstractString && unite(String(a), String(b))
    end
    section = Dict(b => find(b) for b in collect(keys(parent)))
    fed_by = Dict{String,Vector{String}}()
    for (_, sub) in get(net, "transformer", Dict())
        sub isa AbstractDict || continue
        for (tid, x) in sub
            x isa AbstractDict || continue
            buses = [get(x, k, nothing) for k in ("bus_from", "bus_to")]
            for w in get(x, "windings", ())
                w isa AbstractDict && push!(buses, get(w, "bus", nothing))
            end
            for b in unique(filter(b -> b isa AbstractString && haskey(section, b), buses))
                push!(get!(fed_by, section[b], String[]), string(tid))
            end
        end
    end
    foreach(sort!, values(fed_by))
    section, fed_by
end

# Multi-infeed interaction (CIGRE TB 364). With b_j the terminal pattern of
# IBR j (unit vectors along its coil voltages) and n_j its coils, a current I
# per coil injected by j changes the coil voltages of i by Z_ij·I on average,
# Z_ij = conj(b_i)ᵀ Y⁻¹ b_j / n_i, and those of i by its own current Z_ii·I.
# The voltage at i therefore moves by Z_ii·I_i + Σ_j Z_ij·I_j, and neighbor j
# weighs in i's ratio with MIIF_ij = |Z_ij|/|Z_ii|: the voltage change at i
# from a current at j, relative to the change from the same current at i (by
# reciprocity, CIGRE's voltage change at j per 1 % step applied at i). The
# ratios are per coil, so a neighbor counts with its rating per coil, S_j/n_j,
# against i's S_i/n_i:
#   scr_interaction_i = S_sc,i / (S_i + n_i Σ_{j≠i} MIIF_ij S_j/n_j)
#                     = n_i V² / (|Z_ii| S_i + n_i Σ_{j≠i} |Z_ij| S_j/n_j),
# which is CIGRE's S_sc,i / (S_i + Σ MIIF S_j) when every unit has as many
# coils, and scr for a unit alone. One solve per rated IBR, in blocks.
const _GRID_BLOCK_MEMORY = 2^28   # bytes for the right-hand sides and solutions of one block

function _grid_strength_interaction!(pattern, F, m::Int, opts; n_left_out::Int=0)
    out = Dict{String,Any}("status" => "not_assessed", "reason" => nothing,
        "method" => "multi-infeed interaction factors |Z_ij|/|Z_ii| (CIGRE TB 364); " *
                    "scr_interaction = S_sc / (S + Σ MIIF·S_neighbor)",
        "n_unrated_ibrs" => count(p -> p.rating === nothing, values(pattern)),
        "n_ibrs_left_out" => n_left_out)
    ids = sort!(collect(keys(pattern)))
    isempty(ids) && (out["reason"] = "no_ibr"; return out)
    length(ids) > Int(opts["grid_strength_interaction_max_ibrs"]) &&
        (out["reason"] = "ibr_budget_exceeded"; return out)
    out["status"] = "assessed"
    nI = length(ids)
    load = zeros(nI)                                  # Σ_{j≠i} |Z_ij| S_j/n_j, then ÷ |Z_ii|
    strongest = [(0.0, "") for _ in 1:nI]
    rated = [j for j in 1:nI if pattern[ids[j]].rating !== nothing]
    # Rows conj(b_i)/n_i: a block of solves X = Y⁻¹ [b_j …] gives every Z_ij
    # of the block in one sparse-dense product.
    Ir = Int[]; Jc = Int[]; Vv = ComplexF64[]
    for (i, id) in enumerate(ids), (r, v) in zip(pattern[id].idx, pattern[id].val)
        push!(Ir, i); push!(Jc, r); push!(Vv, conj(v) / pattern[id].n)
    end
    Bt = sparse(Ir, Jc, Vv, nI, m)
    # Two dense complex m×width blocks (32 bytes per row and column): at most
    # 64 columns, fewer where the network is large enough that they would
    # pass _GRID_BLOCK_MEMORY.
    width = clamp(min(length(rated), _GRID_BLOCK_MEMORY ÷ max(32m, 1)), 1, 64)
    Bm = zeros(ComplexF64, m, width); X = zeros(ComplexF64, m, width)
    for first_ in 1:width:length(rated)
        js = rated[first_:min(first_ + width - 1, length(rated))]
        w = length(js)
        fill!(Bm, 0)
        for (c, j) in enumerate(js), (i, v) in zip(pattern[ids[j]].idx, pattern[ids[j]].val)
            Bm[i, c] = v
        end
        ldiv!(view(X, :, 1:w), F, view(Bm, :, 1:w))
        M = abs.(Bt * view(X, :, 1:w))                 # |Z_ij|, i over all IBRs, j in the block
        for (c, j) in enumerate(js)
            M[j, c] = 0.0                              # not its own neighbor
        end
        load .+= M * [pattern[ids[j]].rating / pattern[ids[j]].n for j in js]
        best, at = findmax(M; dims=2)
        for i in 1:nI
            best[i] > strongest[i][1] && (strongest[i] = (best[i], ids[js[at[i][2]]]))
        end
    end
    for (i, id) in enumerate(ids)
        p = pattern[id]; rec = p.rec
        zi = abs(p.z)                                  # row i: MIIF_ij = |Z_ij|/|Z_ii|
        load[i] *= p.n / zi                            # in i's own units: n_i Σ MIIF_ij S_j/n_j
        rec["strongest_neighbor"] = strongest[i][2] == "" ? nothing :
            Dict{String,Any}("ibr" => strongest[i][2], "miif" => strongest[i][1] / zi)
        rec["neighbor_rating_weighted_VA"] = load[i]
        p.rating === nothing && continue
        rec["scr_interaction"] = rec["s_short_circuit_VA"] / (p.rating + load[i])
    end
    out
end
