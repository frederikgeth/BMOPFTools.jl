# Certify the global optimality of the engine's OPF on small dispatch cases
# (issue #574).
#
#   julia --project=scripts/global_optimality -e 'using Pkg; Pkg.instantiate()'
#   julia --project=scripts/global_optimality --startup-file=no \
#         scripts/global_optimality/certify_global_optimality.jl [case.json ...]
#
# Needs a Gurobi license; it does not run in CI. With no arguments it runs the
# cases under test/data/global_optimality/.
#
# For each case:
#
# 1. Lower bound. The rectangular current-voltage OPF is written by hand in
#    plain JuMP from the raw JSON of the case (read with JSON3, not through the
#    package's parser or model builders) and solved by Gurobi's spatial
#    branch-and-bound for nonconvex QCQPs (`NonConvex = 2`). Gurobi's best bound
#    is a lower bound on the global optimum.
# 2. Feasible point. `solve_opf` (Ipopt, SOLVER_TIGHT, SI) gives a dispatch.
#    The hand-written network equations are re-solved as a determined power
#    flow at that dispatch, the limits are checked on the result, and the
#    objective is recomputed from the power-flow solution in physical units.
#    This is an upper bound on the global optimum.
# 3. Certificate. The gap between the two bounds must be within GAP_RTOL,
#    GAP_ATOL. The certificate compares objectives and feasibility, not
#    dispatches, so it holds whether or not the optimum is unique.
#
# Units of the hand-written model: kV, A, kW, kvar, ohm, $/h. kV times A is kW,
# so a cost in $/kWh times a power in kW is a cost rate in $/h.

using BMOPFTools, JuMP, Ipopt, Gurobi, JSON3, Printf, Dates

const ROOT = normpath(joinpath(@__DIR__, "..", ".."))
include(joinpath(ROOT, "test", "tolerances.jl"))   # SOLVER_TIGHT, gap tolerances

# Gurobi settings. MIPGap and MIPGapAbs stop the search once the incumbent is
# within 1e-7 (relative) or 1e-7 $/h (absolute) of the bound. FeasibilityTol
# is how far Gurobi lets a constraint be violated (kV, kW): the bound is a
# bound on the problem with every constraint relaxed by that much.
const GRB_MIPGAP = 1e-7
const GRB_MIPGAP_ABS = 1e-7
const GRB_FEASTOL = 1e-9
const GRB_TIME_LIMIT = 600.0

# The certificate tolerance on (upper bound - lower bound) is
# GLOBAL_OPTIMALITY_GAP_RTOL relative to the objective, with the absolute floor
# GLOBAL_OPTIMALITY_GAP_ATOL in $/h, both from test/tolerances.jl, where the
# reasoning is recorded: ten times Gurobi's MIPGap.
const GAP_RTOL = GLOBAL_OPTIMALITY_GAP_RTOL
const GAP_ATOL = GLOBAL_OPTIMALITY_GAP_ATOL

# A limit counts as satisfied by the power-flow solution if it is violated by
# less than this, in V: the scale of Ipopt's SOLVER_TIGHT constraint
# residual (1e-11 on the scaled problem) times the voltage scale.
const LIMIT_VIOLATION_TOL_V = 1e-6

# The control moves the cheapest generator this far below the engine's dispatch.
# With a cost difference of a few cents per kWh against the source, its
# objective is about 1e-2 $/h above the optimum, far outside the certificate's
# tolerance.
const CONTROL_STEP_KW = 1.0

# ── the hand-written formulation ─────────────────────────────────────────────

const SUPPORTED = Set(["bus", "voltage_source", "linecode", "line", "load", "generator"])

matrix(lc, prefix, n) = [Float64(get(lc, "$(prefix)$(i)_$(j)", 0.0)) for i in 1:n, j in 1:n]

"""
    check_domain(case)

Reject a case outside the domain of the hand-written formulation, rather than
model it wrongly: ideal voltage sources; lines given by linecode and length,
with series impedance only; constant-power wye loads and wye generators with
their neutral terminal perfectly grounded and a voltage floor on every phase.
The last condition is what makes the current bounds below valid.
"""
function check_domain(case)
    extra = setdiff(Set(String.(keys(case))), SUPPORTED)
    isempty(extra) || error("unsupported components: $(collect(extra))")
    for (id, lc) in case["linecode"], k in keys(lc)
        startswith(String(k), "R_series_") || startswith(String(k), "X_series_") ||
            error("linecode $id: unsupported field $k (shunts are not modeled)")
    end
    for (id, line) in case["line"]
        haskey(line, "linecode") && haskey(line, "length") ||
            error("line $id: only linecode + length is supported")
    end
    for kind in ("load", "generator"), (id, dev) in get(case, kind, Dict())
        dev["configuration"] in ("WYE", "SINGLE_PHASE") || error("$kind $id: not wye")
        get(dev, "model", "POWER") in ("POWER", "CONSTANT_POWER") ||
            error("$kind $id: only constant power is supported")
        bus = case["bus"][dev["bus"]]
        tm = String.(dev["terminal_map"])
        tm[end] in String.(get(bus, "perfectly_grounded_terminals", String[])) ||
            error("$kind $id: neutral terminal must be perfectly grounded")
        haskey(bus, "v_min") || error("$kind $id: bus needs a voltage floor")
    end
    return nothing
end

"""
    build(case, optimizer; limits=true, dispatch=nothing)

The rectangular current-voltage OPF of `case`. With `dispatch` (generator id
=> per-phase (p, q) in kW, kvar) the generator powers are fixed and, with
`limits=false`, the model is the determined power flow at that dispatch.
"""
function build(case, optimizer; limits=true, dispatch=nothing)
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
    # one is given, so the box [-v_max, v_max] on each part is implied.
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
                if isfinite(ub)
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
        R = matrix(lc, "R_series_", n) .* line["length"]
        X = matrix(lc, "X_series_", n) .* line["length"]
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
        cr = @variable(m, lower_bound=-ib, upper_bound=ib)
        ci = @variable(m, lower_bound=-ib, upper_bound=ib)
        dvr = vr[(b, t)]; dvi = vi[(b, t)]
        return b, t, cr, ci, dvr, dvi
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
    for (key, v) in vr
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

# ── one case ────────────────────────────────────────────────────────────────

function certify(path; grb_env)
    name = splitext(basename(path))[1]
    case = JSON3.read(read(path, String), Dict{String,Any})
    check_domain(case)
    println("\n== ", name, " ==")

    # 1. Global lower bound from Gurobi.
    hw = build(case, () -> Gurobi.Optimizer(grb_env))
    for (k, v) in ("NonConvex" => 2, "MIPGap" => GRB_MIPGAP, "MIPGapAbs" => GRB_MIPGAP_ABS,
                   "FeasibilityTol" => GRB_FEASTOL, "TimeLimit" => GRB_TIME_LIMIT,
                   "OutputFlag" => 0)
        set_attribute(hw.model, k, v)
    end
    optimize!(hw.model)
    grb_status = termination_status(hw.model)
    lower = objective_bound(hw.model)
    incumbent = objective_value(hw.model)
    grb_time = solve_time(hw.model)
    @printf("Gurobi:  %s in %.2f s, bound %.12f \$/h, incumbent %.12f \$/h\n",
            grb_status, grb_time, lower, incumbent)
    grb_status == MOI.OPTIMAL || error("Gurobi did not close the gap")

    # 2. The engine's optimum.
    net = parse_bmopf(path)
    res = solve_opf(net; optimizer=Ipopt.Optimizer, per_unit=false, solver_options=SOLVER_TIGHT)
    res["termination_status"] in SOLVED_STATUSES || error("engine: $(res["termination_status"])")
    dispatch = Dict{String,Vector{Tuple{Float64,Float64}}}()
    for (g, gen) in case["generator"]
        tm = String.(gen["terminal_map"])
        dispatch[g] = [(res["generator"][g][tm[k]]["pg"] / 1000,
                        res["generator"][g][tm[k]]["qg"] / 1000) for k in 1:(length(tm) - 1)]
    end

    upper, worst_v, margins = checked_point(case, dispatch, res)
    @printf("Engine:  objective %.9f \$/h as reported; %.9f \$/h recomputed from the power flow at its dispatch\n",
            res["objective"], upper)
    @printf("         largest voltage-limit violation of that power flow: %.2e V\n", worst_v)
    println("         voltages: ", join(margins, "; "))
    worst_v <= LIMIT_VIOLATION_TOL_V || error("the engine's point violates a voltage limit")

    for g in sort(collect(keys(dispatch))), (k, (p, q)) in enumerate(dispatch[g])
        pgr = value(hw.pg[(g, k)]); qgr = value(hw.qg[(g, k)])
        @printf("         %s phase %d: engine %.4f kW %.4f kvar; Gurobi incumbent %.4f kW %.4f kvar\n",
                g, k, p, q, pgr, qgr)
    end

    # 3. Certificate.
    gap = upper - lower
    tol = max(GAP_ATOL, GAP_RTOL * abs(lower))
    certified = -tol <= gap <= tol
    @printf("Gap:     upper - lower = %.3e \$/h (%.2e relative); tolerance %.1e \$/h: %s\n",
            gap, gap / abs(lower), tol, certified ? "CERTIFIED" : "NOT CERTIFIED")

    # Control: a feasible point that is not optimal must fail the certificate.
    # Move the cheapest unit CONTROL_STEP_KW toward its minimum (which lowers
    # the voltage rise, so the point stays feasible) and repeat the check.
    g = argmin(g -> case["generator"][g]["cost"][1], collect(keys(dispatch)))
    off = deepcopy(dispatch)
    off[g][1] = (off[g][1][1] - CONTROL_STEP_KW, off[g][1][2])
    off_upper, off_v, _ = checked_point(case, off, res)
    off_v <= LIMIT_VIOLATION_TOL_V || error("the control point violates a voltage limit")
    control_gap = off_upper - lower
    control_rejected = control_gap > tol
    @printf("Control: %s %.0f kW lower: gap %.3e \$/h: %s\n", g, CONTROL_STEP_KW,
            control_gap, control_rejected ? "rejected, as it must be" : "NOT REJECTED")
    return (; name, lower, incumbent, upper, engine=res["objective"], gap, tol, certified,
            grb_time, worst_v, control_gap, control_rejected)
end

"""
    checked_point(case, dispatch, res)

Re-solve the determined power flow of the hand-written equations at
`dispatch`, started from the engine's voltages in `res`, and return the
objective of the solution in \$/h, the largest voltage-limit violation in V,
and the phase voltages against their caps.
"""
function checked_point(case, dispatch, res)
    pf = build(case, Ipopt.Optimizer; limits=false, dispatch)
    set_silent(pf.model)
    for (k, v) in SOLVER_TIGHT
        k == "print_level" || set_attribute(pf.model, k, v)
    end
    for ((b, t), v) in pf.vr
        v isa VariableRef || continue
        set_start_value(v, res["bus"][b][t]["vr"] / 1000)
        set_start_value(pf.vi[(b, t)], res["bus"][b][t]["vi"] / 1000)
    end
    optimize!(pf.model)
    string(termination_status(pf.model)) in SOLVED_STATUSES ||
        error("power flow at the dispatch: $(termination_status(pf.model))")
    worst_v = 0.0
    margins = String[]
    for b in sort(collect(keys(case["bus"]))), (k, t) in enumerate(pf.phases(b))
        bus = case["bus"][b]
        pf.vr[(b, t)] isa VariableRef || continue
        vm = 1000 * hypot(value(pf.vr[(b, t)]), value(pf.vi[(b, t)]))
        haskey(bus, "v_max") && (worst_v = max(worst_v, vm - bus["v_max"][k]))
        haskey(bus, "v_min") && (worst_v = max(worst_v, bus["v_min"][k] - vm))
        haskey(bus, "v_max") && push!(margins, @sprintf("%s.%s %.6f V (v_max %.1f)",
                                                       b, t, vm, bus["v_max"][k]))
    end
    return value(pf.cost), worst_v, margins
end

function main(paths)
    grb_env = Gurobi.Env()
    major, minor, tech = Ref{Cint}(), Ref{Cint}(), Ref{Cint}()
    Gurobi.GRBversion(major, minor, tech)
    @printf("Gurobi %d.%d.%d, %s\n", major[], minor[], tech[], Dates.today())
    results = [certify(p; grb_env) for p in paths]
    println("\nSummary")
    for r in results
        @printf("  %-16s lower %.6f  upper %.6f  gap %.2e \$/h  Gurobi %.2f s  %s\n",
                r.name, r.lower, r.upper, r.gap, r.grb_time,
                r.certified ? "certified" : "NOT certified")
    end
    all(r -> r.certified && r.control_rejected, results) || exit(1)
    return results
end

paths = isempty(ARGS) ?
    sort(filter(p -> endswith(p, ".json"),
                readdir(joinpath(ROOT, "test", "data", "global_optimality"); join=true))) :
    ARGS
main(paths)
