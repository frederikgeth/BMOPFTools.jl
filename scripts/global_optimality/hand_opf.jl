# A hand-written rectangular current-voltage OPF, for the global-optimality
# check of issue #574. It reads the raw JSON of a case (as a Dict, for example
# from JSON3) and does not call this package's parser or model builders, so
# it gives evidence independent of them. It needs only JuMP; the optimizer is
# passed in. Both scripts/global_optimality/certify_global_optimality.jl
# (with Gurobi) and test/global_optimality_tests.jl (with Ipopt) include it.
#
# Units: kV, A, kW, kvar, ohm, $/h. kV times A is kW, so a cost in $/kWh times
# a power in kW is a cost rate in $/h.
#
# Domain. The model supports a small part of the BMOPF schema and rejects
# everything else at intake, naming the field, rather than model it wrongly or
# ignore a constraint: ideal wye voltage sources with no power bounds; lines
# given by linecode and length, with series impedance only; constant-power wye
# loads; wye generators with a P/Q box and no other rating; phase-to-ground
# voltage limits. The neutral of every device must be perfectly grounded and
# its bus must have a voltage floor, which makes the device-current boxes
# below valid.

module HandOPF

using JuMP

export UnsupportedInput, check_domain, impedance, build, checked_point

"""
    UnsupportedInput(component, id, field)

Thrown by [`check_domain`](@ref) for input outside the supported domain.
`field` is the offending field, or a short description of the condition.
"""
struct UnsupportedInput <: Exception
    component::String
    id::String
    field::String
end
Base.showerror(io::IO, e::UnsupportedInput) =
    print(io, "unsupported input: ", e.component, " '", e.id, "': ", e.field)

# Fields each component may carry, with every field the model implements.
const FIELDS = Dict(
    "bus" => Set(["terminal_names", "perfectly_grounded_terminals", "v_min", "v_max"]),
    "voltage_source" => Set(["bus", "terminal_map", "configuration", "v_magnitude",
                             "v_angle", "cost"]),
    "line" => Set(["bus_from", "bus_to", "terminal_map_from", "terminal_map_to",
                   "linecode", "length"]),
    "load" => Set(["bus", "terminal_map", "configuration", "model", "p_nom", "q_nom"]),
    "generator" => Set(["bus", "terminal_map", "configuration", "p_min", "p_max",
                        "q_min", "q_max", "cost"]),
)
const COMPONENTS = Set(["bus", "voltage_source", "linecode", "line", "load", "generator"])
const MATRIX_KEY = r"^([RX])_series_(\d+)_(\d+)$"

reject(component, id, field) = throw(UnsupportedInput(component, string(id), string(field)))

"""
    check_domain(case)

Throw [`UnsupportedInput`](@ref) for the first component, field or value
outside the domain of the hand-written model.
"""
function check_domain(case)
    for k in keys(case)
        String(k) in COMPONENTS || reject("case", "", k)
    end
    for kind in ("bus", "voltage_source", "line", "load", "generator"),
        (id, el) in get(case, kind, Dict()), k in keys(el)
        String(k) in FIELDS[kind] || reject(kind, id, k)
    end
    for (id, lc) in get(case, "linecode", Dict()), k in keys(lc)
        occursin(MATRIX_KEY, String(k)) || reject("linecode", id, k)
    end
    for (id, vs) in case["voltage_source"]
        get(vs, "configuration", "WYE") == "WYE" || reject("voltage_source", id, "configuration")
    end
    for (id, ld) in get(case, "load", Dict())
        get(ld, "model", "constant_power") == "constant_power" || reject("load", id, "model")
    end
    for (id, g) in get(case, "generator", Dict()), f in ("p_min", "p_max", "q_min", "q_max")
        haskey(g, f) || reject("generator", id, "$f missing (the current bound needs it)")
    end
    for kind in ("load", "generator"), (id, dev) in get(case, kind, Dict())
        get(dev, "configuration", "WYE") in ("WYE", "SINGLE_PHASE") ||
            reject(kind, id, "configuration")
        bus = case["bus"][dev["bus"]]
        tm = String.(dev["terminal_map"])
        tm[end] in String.(get(bus, "perfectly_grounded_terminals", String[])) ||
            reject(kind, id, "neutral terminal not perfectly grounded")
        haskey(bus, "v_min") || reject(kind, id, "bus has no v_min")
    end
    return nothing
end

"""
    impedance(linecode, prefix, n) -> Matrix{Float64}

The `n × n` per-meter matrix of `prefix` (`"R_series_"` or `"X_series_"`)
under the documented input convention (docs/src/conventions.md, "Lines,
linecodes and matrices"): `prefix_i_j` is entry `[i, j]`, stored row-first;
an entry given on one side of the diagonal only is mirrored to the other
(the upper- or lower-triangular shorthand); an entry absent on both sides is
zero.
"""
function impedance(lc, prefix, n)
    entry(i, j) = get(lc, "$(prefix)$(i)_$(j)", nothing)
    Z = zeros(n, n)
    for i in 1:n, j in 1:n
        v = entry(i, j)
        v === nothing && (v = entry(j, i))
        v === nothing || (Z[i, j] = Float64(v))
    end
    return Z
end

"""
    build(case, optimizer; limits=true, dispatch=nothing)

The rectangular current-voltage OPF of `case`. With `dispatch` (generator id
=> per-phase (p, q) in kW, kvar) the generator powers are fixed and, with
`limits=false`, the model is the determined power flow at that dispatch.
"""
function build(case, optimizer; limits=true, dispatch=nothing)
    check_domain(case)
    m = Model(optimizer)
    buses = case["bus"]
    grounded(b) = String.(get(buses[b], "perfectly_grounded_terminals", String[]))
    phases(b) = [t for t in String.(buses[b]["terminal_names"]) if !(t in grounded(b))]

    # Source-fixed voltages, kV.
    fixed = Dict{Tuple{String,String},ComplexF64}()
    src_cost = Dict{Tuple{String,String},Float64}()
    for (_, vs) in case["voltage_source"]
        b = String(vs["bus"])
        for (k, t) in enumerate(String.(vs["terminal_map"]))
            fixed[(b, t)] = vs["v_magnitude"][k] / 1000 * cis(vs["v_angle"][k])
            src_cost[(b, t)] = Float64(get(vs, "cost", zeros(k))[k])
        end
    end

    # Node voltages, kV. A phase terminal's magnitude is at most v_max where
    # one is given, so the box [-v_max, v_max] on each part is implied. The
    # boxes, like the current boxes below, follow from the limits, so the power
    # flow of a candidate (limits=false) omits them: a candidate that violates
    # a limit must solve and be reported, not appear infeasible.
    vr = Dict{Tuple{String,String},Any}(); vi = Dict{Tuple{String,String},Any}()
    for (b0, bus) in buses
        b = String(b0)
        for t in String.(bus["terminal_names"])
            if t in grounded(b)
                vr[(b, t)] = 0.0; vi[(b, t)] = 0.0
            elseif haskey(fixed, (b, t))
                vr[(b, t)] = real(fixed[(b, t)]); vi[(b, t)] = imag(fixed[(b, t)])
            else
                k = findfirst(==(t), phases(b))
                ub = haskey(bus, "v_max") ? bus["v_max"][k] / 1000 : Inf
                vr[(b, t)] = @variable(m); vi[(b, t)] = @variable(m)
                if limits && isfinite(ub)
                    for v in (vr[(b, t)], vi[(b, t)])
                        set_lower_bound(v, -ub); set_upper_bound(v, ub)
                    end
                end
            end
        end
    end
    # Flat start at the source phasor of the same terminal name (power-flow use).
    for (b, t) in keys(vr)
        vr[(b, t)] isa VariableRef || continue
        src = [v for ((_, ts), v) in fixed if ts == t]
        isempty(src) && continue
        set_start_value(vr[(b, t)], real(src[1])); set_start_value(vi[(b, t)], imag(src[1]))
    end

    # Net current leaving each node into lines and devices, A.
    out_r = Dict(k => AffExpr(0.0) for k in keys(vr))
    out_i = Dict(k => AffExpr(0.0) for k in keys(vr))

    # Lines: series impedance only. Linecode matrices are ohm/m.
    for (_, line) in case["line"]
        lc = case["linecode"][line["linecode"]]
        tf = String.(line["terminal_map_from"]); tt = String.(line["terminal_map_to"])
        n = length(tf)
        R = impedance(lc, "R_series_", n) .* line["length"]
        X = impedance(lc, "X_series_", n) .* line["length"]
        bf = String(line["bus_from"]); bt = String(line["bus_to"])
        cr = @variable(m, [1:n]); ci = @variable(m, [1:n])
        for c in 1:n
            # KVL: v_from - v_to = Z i, with Z i in V and voltages in kV.
            @constraint(m, vr[(bf, tf[c])] - vr[(bt, tt[c])] ==
                           sum(R[c, d] * cr[d] - X[c, d] * ci[d] for d in 1:n) / 1000)
            @constraint(m, vi[(bf, tf[c])] - vi[(bt, tt[c])] ==
                           sum(R[c, d] * ci[d] + X[c, d] * cr[d] for d in 1:n) / 1000)
            add_to_expression!(out_r[(bf, tf[c])], cr[c]); add_to_expression!(out_i[(bf, tf[c])], ci[c])
            add_to_expression!(out_r[(bt, tt[c])], -cr[c]); add_to_expression!(out_i[(bt, tt[c])], -ci[c])
        end
    end

    # Wye devices: phase k between terminal tm[k] and the grounded neutral
    # tm[end]. |v_k| >= v_min and |S| <= s, so |i| <= s / v_min: a valid box.
    function device_current(dev, k, s_kva)
        b = String(dev["bus"]); bus = buses[b]
        t = String(dev["terminal_map"][k])
        vmin = bus["v_min"][findfirst(==(t), phases(b))] / 1000
        ib = s_kva / vmin
        cr = @variable(m); ci = @variable(m)
        if limits
            foreach(c -> (set_lower_bound(c, -ib); set_upper_bound(c, ib)), (cr, ci))
        end
        return b, t, cr, ci, vr[(b, t)], vi[(b, t)]
    end

    for (_, ld) in get(case, "load", Dict())
        tm = String.(ld["terminal_map"])
        for k in 1:(length(tm) - 1)
            p = ld["p_nom"][k] / 1000; q = ld["q_nom"][k] / 1000
            b, t, cr, ci, dvr, dvi = device_current(ld, k, hypot(p, q))
            @constraint(m, dvr * cr + dvi * ci == p)   # current drawn from the node
            @constraint(m, dvi * cr - dvr * ci == q)
            add_to_expression!(out_r[(b, t)], cr); add_to_expression!(out_i[(b, t)], ci)
            # The return into the grounded neutral needs no KCL row.
        end
    end

    pg = Dict{Tuple{String,Int},Any}(); qg = Dict{Tuple{String,Int},Any}()
    cost = AffExpr(0.0)
    for (g0, gen) in get(case, "generator", Dict())
        g = String(g0); tm = String.(gen["terminal_map"])
        for k in 1:(length(tm) - 1)
            pmin, pmax = gen["p_min"][k] / 1000, gen["p_max"][k] / 1000
            qmin, qmax = gen["q_min"][k] / 1000, gen["q_max"][k] / 1000
            s = hypot(max(abs(pmin), abs(pmax)), max(abs(qmin), abs(qmax)))
            b, t, cr, ci, dvr, dvi = device_current(gen, k, s)
            p = @variable(m, lower_bound=pmin, upper_bound=pmax)
            q = @variable(m, lower_bound=qmin, upper_bound=qmax)
            if dispatch !== nothing
                # A candidate outside the box is fixed anyway, so that the power
                # flow still solves; checked_point reports the box violation.
                fix(p, dispatch[g][k][1]; force=true); fix(q, dispatch[g][k][2]; force=true)
            end
            @constraint(m, p == dvr * cr + dvi * ci)   # current injected into the node
            @constraint(m, q == dvi * cr - dvr * ci)
            add_to_expression!(out_r[(b, t)], -cr); add_to_expression!(out_i[(b, t)], -ci)
            pg[(g, k)] = p; qg[(g, k)] = q
            add_to_expression!(cost, gen["cost"][k], p)
        end
    end

    # KCL at every free node. The current leaving a source-fixed node is the
    # source's injection; its power is linear since the voltage is fixed.
    ps = Dict{Tuple{String,String},Any}()
    for (key, _) in vr
        b, t = key
        t in grounded(b) && continue
        if haskey(fixed, key)
            ps[key] = @expression(m, vr[key] * out_r[key] + vi[key] * out_i[key])
            add_to_expression!(cost, src_cost[key], ps[key])
        else
            @constraint(m, out_r[key] == 0); @constraint(m, out_i[key] == 0)
        end
    end

    # Voltage limits, phase to ground: the annulus v_min <= |v| <= v_max.
    if limits
        for (b0, bus) in buses
            b = String(b0)
            for (k, t) in enumerate(phases(b))
                vr[(b, t)] isa VariableRef || continue
                v2 = @expression(m, vr[(b, t)]^2 + vi[(b, t)]^2)
                haskey(bus, "v_max") && @constraint(m, v2 <= (bus["v_max"][k] / 1000)^2)
                haskey(bus, "v_min") && @constraint(m, v2 >= (bus["v_min"][k] / 1000)^2)
            end
        end
    end
    dispatch === nothing ? @objective(m, Min, cost) : @objective(m, Min, 0)
    return (; model=m, vr, vi, pg, qg, ps, cost, phases)
end

"""
    checked_point(case, dispatch, optimizer; start=nothing, options=())

Check a candidate `dispatch` (generator id => per-phase (p, q) in kW, kvar)
against every constraint the model supports. The determined power flow of
the hand-written equations is solved at the dispatch, from `start`
((bus, terminal) => complex voltage in V) if given, and the result is read
against the voltage limits; the dispatch itself is read against the P/Q
boxes. Returns `(; objective, voltage_violation, dispatch_violation,
voltages)`: the objective in \$/h, the largest violation of a voltage limit
in V and of a generator box in W or var (zero or negative when satisfied),
and the phase-voltage magnitudes in V.
"""
function checked_point(case, dispatch, optimizer; start=nothing, options=())
    pf = build(case, optimizer; limits=false, dispatch)
    set_silent(pf.model)
    for (k, v) in options
        set_attribute(pf.model, k, v)
    end
    if start !== nothing
        for (key, v) in pf.vr
            v isa VariableRef || continue
            set_start_value(v, real(start[key]) / 1000)
            set_start_value(pf.vi[key], imag(start[key]) / 1000)
        end
    end
    optimize!(pf.model)
    string(termination_status(pf.model)) in ("LOCALLY_SOLVED", "OPTIMAL") ||
        error("power flow at the dispatch: $(termination_status(pf.model))")

    voltage_violation = -Inf
    voltages = Dict{Tuple{String,String},Float64}()
    for (b, bus) in case["bus"], (k, t) in enumerate(pf.phases(b))
        pf.vr[(b, t)] isa VariableRef || continue
        vm = 1000 * hypot(value(pf.vr[(b, t)]), value(pf.vi[(b, t)]))
        voltages[(b, t)] = vm
        haskey(bus, "v_max") && (voltage_violation = max(voltage_violation, vm - bus["v_max"][k]))
        haskey(bus, "v_min") && (voltage_violation = max(voltage_violation, bus["v_min"][k] - vm))
    end
    dispatch_violation = -Inf
    for (g, gen) in case["generator"], (k, (p, q)) in enumerate(dispatch[g])
        dispatch_violation = max(dispatch_violation,
            gen["p_min"][k] - 1000p, 1000p - gen["p_max"][k],
            gen["q_min"][k] - 1000q, 1000q - gen["q_max"][k])
    end
    return (; objective=value(pf.cost), voltage_violation, dispatch_violation, voltages)
end

end # module
