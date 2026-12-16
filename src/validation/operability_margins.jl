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
function _margin_monitors(eq::FrozenDispatchEquilibrium, net::Dict{String,Any})
    mons = NamedTuple[]
    row(bus, t) = get(eq.index, (bus, t), nothing)
    earth = _earth_labels(net)
    for (bid, bus) in get(net, "bus", Dict())
        bus isa Dict || continue
        nt = _neutral_terminal(bus)
        phases = [string(t) for t in get(bus, "terminal_names", String[]) if t != nt && !(t in earth)]
        rn = nt === nothing ? nothing : row(bid, nt)
        for (kmin, kmax, flavour) in (("v_min", "v_max", "v"), ("vpn_min", "vpn_max", "vpn"))
            lo = get(bus, kmin, nothing); hi = get(bus, kmax, nothing)
            lo === nothing && hi === nothing && continue
            flavour == "vpn" && rn === nothing && continue
            for (k, t) in enumerate(phases)
                r = row(bid, t); r === nothing && continue
                l = _rating_at(lo, k); h = _rating_at(hi, k)
                l === nothing && h === nothing && continue
                ref = flavour == "v" ? 0 : rn
                push!(mons, (kind=flavour, record=Dict{String,Any}("bus" => bid, "terminal" => t),
                             rows=((r, 1.0), (ref, -1.0)), lo=l, hi=h))
            end
        end
        lo = get(bus, "vpp_min", nothing); hi = get(bus, "vpp_max", nothing)
        (lo === nothing && hi === nothing) || begin
            idx = 0
            for i in eachindex(phases), j in (i + 1):length(phases)
                idx += 1
                ra = row(bid, phases[i]); rb = row(bid, phases[j])
                (ra === nothing || rb === nothing) && continue
                l = _rating_at(lo, idx); h = _rating_at(hi, idx)
                l === nothing && h === nothing && continue
                push!(mons, (kind="vpp", record=Dict{String,Any}("bus" => bid,
                             "pair" => "$(phases[i])-$(phases[j])"),
                             rows=((ra, 1.0), (rb, -1.0)), lo=l, hi=h))
            end
        end
    end
    linecodes = get(net, "linecode", Dict())
    n_unassessed = 0
    for (lid, line) in get(net, "line", Dict())
        line isa Dict || continue
        lcid = get(line, "linecode", nothing)
        lc = lcid isa String ? get(linecodes, lcid, Dict()) : Dict()
        imax_ln = get(line, "i_max", nothing); imax_lc = get(lc, "i_max", nothing)
        imax_ln === nothing && imax_lc === nothing && continue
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
            lim = _rating_at(imax_ln, k)
            lim === nothing && (lim = _rating_at(imax_lc, k))
            lim === nothing && continue
            for (side, a) in (("fr", k), ("to", k + n))
                push!(mons, (kind="i", record=Dict{String,Any}("line" => string(lid),
                             "terminal" => nodes[k][2], "side" => side),
                             rows=Tuple((rows[b], Y[a, b]) for b in 1:2n), lo=nothing, hi=lim))
            end
        end
    end
    mons, n_unassessed
end

_margin_eval(rows, V) = sum((r == 0 ? 0.0im : w * V[r] for (r, w) in rows); init=0.0im)

# First limit reached in each sense along the tangent dV.
function _margin_first_limits(mons, V, dV)
    best = Dict{String,Tuple{Float64,Any}}("increase" => (Inf, nothing), "decrease" => (Inf, nothing))
    for mon in mons
        x = _margin_eval(mon.rows, V)
        m = abs(x)
        m > 0 || continue
        dm = real(conj(x) * _margin_eval(mon.rows, dV)) / m
        isfinite(dm) && abs(dm) > eps(m) || continue
        for (sense, sgn) in (("increase", 1.0), ("decrease", -1.0))
            rate = sgn * dm                          # change of m per unit of Δλ in this sense
            lim, bound = rate > 0 ? (mon.hi, "max") : (mon.lo, "min")
            lim === nothing && continue
            δ = max((Float64(lim) - m) / rate, 0.0)
            δ < best[sense][1] || continue
            rec = copy(mon.record)
            unit_kind = mon.kind == "i" ? "i_max" : "$(mon.kind)_$bound"
            merge!(rec, Dict{String,Any}("delta" => _json_number(δ), "limit_kind" => unit_kind,
                "value" => _json_number(m), "limit" => Float64(lim),
                "sensitivity" => _json_number(dm), "violated" => (Float64(lim) - m) * rate < 0))
            best[sense] = (δ, rec)
        end
    end
    Dict(k => v[2] for (k, v) in best)
end

function _operability_limit_margins(eq::FrozenDispatchEquilibrium, net::Dict{String,Any},
                                    V::AbstractVector{ComplexF64}, active::AbstractVector{Int},
                                    keep::AbstractVector{Int}, scale::AbstractVector{Float64},
                                    F, s_base::Float64)
    mons, n_unassessed = _margin_monitors(eq, net)
    block = Dict{String,Any}("status" => "assessed", "reason" => nothing,
        "n_limits" => length(mons), "n_lines_unassessed" => n_unassessed,
        "estimate" => "first-order extrapolation along the tangent at the solved point; " *
            "not a certified margin. delta is the change of the scaled quantity as a " *
            "fraction of its solved value",
        "directions" => Dict{String,Any}[])
    if isempty(mons)
        block["status"] = "not_assessed"; block["reason"] = "no_limits"
        return block
    end
    m = length(active)
    ibr_ids = _margin_ibr_ids(net)
    for (direction, description) in _MARGIN_DIRECTIONS
        rec = Dict{String,Any}("direction" => direction, "description" => description,
                               "scaled_active_power_W" => nothing, "n_coils" => 0,
                               "increase" => nothing, "decrease" => nothing, "reason" => nothing)
        push!(block["directions"], rec)
        dF, scaled, n = _margin_direction_current(eq, V, direction, ibr_ids)
        rec["n_coils"] = n
        rec["scaled_active_power_W"] = _json_number(scaled)
        n == 0 && (rec["reason"] = "nothing_to_scale"; continue)
        t = F \ (-scale .* vcat(real(dF), imag(dF))[keep] ./ s_base)
        all(isfinite, t) || (rec["reason"] = "tangent_not_finite"; continue)
        dV = zeros(ComplexF64, length(eq.nodes))
        for (k, i) in enumerate(active)
            dV[i] = complex(scale[k] * t[k], scale[k + m] * t[k + m])
        end
        first_limits = _margin_first_limits(mons, V, dV)
        rec["increase"] = first_limits["increase"]
        rec["decrease"] = first_limits["decrease"]
    end
    block
end

function _operability_grid_strength(eq::FrozenDispatchEquilibrium, net::Dict{String,Any},
                                    V::AbstractVector{ComplexF64}, active::AbstractVector{Int},
                                    opts::AbstractDict)
    block = Dict{String,Any}("status" => "not_assessed", "reason" => nothing,
        "scr_min" => Float64(opts["scr_min"]), "ibrs" => Dict{String,Any}[],
        "network" => "passive network with the loads removed; voltage sources are ideal, " *
            "so only the impedance modeled in the case counts",
        "voltage_basis" => "nominal coil voltage where the case gives one, else the solved one")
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
    for id in sort!(collect(keys(coils)))
        dev = ibr[id]
        b = zeros(ComplexF64, length(active))
        vsq = 0.0; rating = 0.0; n = 0; complete = true
        for k in coils[id]
            c = eq.components[k]; (p, q) = eq._component_rows[k]
            u = _fd_coil_voltage(V, p, q)
            abs(u) > 0 || (complete = false; break)
            û = u / abs(u)
            p != 0 && pos[p] != 0 && (b[pos[p]] += û)
            q != 0 && pos[q] != 0 && (b[pos[q]] -= û)
            vn = c.v_nominal === nothing ? abs(u) : c.v_nominal
            vsq += vn^2
            r = _rating_at(get(dev, "s_max", nothing), c.index)
            r === nothing ? (complete = false) : (rating += r)
            n += 1
        end
        rec = Dict{String,Any}("ibr" => id, "bus" => string(get(dev, "bus", "")), "n_coils" => n,
            "z_thevenin_ohm" => nothing, "x_over_r" => nothing, "s_short_circuit_VA" => nothing,
            "s_rated_VA" => complete ? rating : nothing, "scr" => nothing)
        push!(block["ibrs"], rec)
        (n == 0 || all(iszero, b)) && continue
        Z = sum(conj.(b) .* (F \ b)) / n               # Σ conj(û_k) c_kᵀ Y⁻¹ Σ û_j c_j / n
        isfinite(Z) && abs(Z) > 0 || continue
        rec["z_thevenin_ohm"] = Dict{String,Any}("re" => real(Z), "im" => imag(Z))
        rec["x_over_r"] = _json_number(imag(Z) / real(Z))
        ssc = vsq / abs(Z)                              # n coils, each V²/|Z|
        rec["s_short_circuit_VA"] = ssc
        complete && rating > 0 && (rec["scr"] = ssc / rating)
    end
    block
end
