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
#    flow at that dispatch, every supported limit is checked (the voltage
#    limits on the power flow, the generator boxes on the dispatch), and the
#    objective is recomputed from the power-flow solution in physical units.
#    This is an upper bound on the global optimum.
# 3. Certificate. The gap between the two bounds must be within GAP_RTOL,
#    GAP_ATOL. The certificate compares objectives and feasibility, not
#    dispatches, so it holds whether or not the optimum is unique.
#
# The hand-written model (hand_opf.jl) rejects input outside its domain at
# intake, naming the field, so the bound always applies to the circuit the
# engine solves. It mirrors a linecode matrix given in triangular shorthand,
# and the script checks that the shorthand gives the same bound.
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

# A limit counts as satisfied by the candidate if it is violated by less than
# these, in V and in W or var (test/tolerances.jl gives the reasoning).
const LIMIT_VIOLATION_TOL_V = GLOBAL_OPTIMALITY_LIMIT_TOL_V
const LIMIT_VIOLATION_TOL_W = GLOBAL_OPTIMALITY_LIMIT_TOL_W

# The control moves the cheapest generator this far below the engine's dispatch.
# With a cost difference of a few cents per kWh against the source, its
# objective is about 1e-2 $/h above the optimum, far outside the certificate's
# tolerance.
const CONTROL_STEP_KW = 1.0

# The hand-written formulation, its intake check and the candidate check.
include(joinpath(@__DIR__, "hand_opf.jl"))
using .HandOPF

"""
    triangular(case)

The case with every linecode matrix in the upper-triangular shorthand the
input convention allows: entries below the diagonal removed.
"""
function triangular(case)
    out = deepcopy(case)
    for (_, lc) in out["linecode"], k in collect(keys(lc))
        mm = match(r"^[RX]_series_(\d+)_(\d+)$", k)
        parse(Int, mm[1]) > parse(Int, mm[2]) && delete!(lc, k)
    end
    return out
end

"""
    lower_bound(case, grb_env) -> (bound, incumbent, time, model)

Gurobi's global lower bound on the hand-written OPF of `case`.
"""
function lower_bound(case, grb_env)
    hw = build(case, () -> Gurobi.Optimizer(grb_env))
    for (k, v) in ("NonConvex" => 2, "MIPGap" => GRB_MIPGAP, "MIPGapAbs" => GRB_MIPGAP_ABS,
                   "FeasibilityTol" => GRB_FEASTOL, "TimeLimit" => GRB_TIME_LIMIT,
                   "OutputFlag" => 0)
        set_attribute(hw.model, k, v)
    end
    optimize!(hw.model)
    termination_status(hw.model) == MOI.OPTIMAL || error("Gurobi did not close the gap")
    return objective_bound(hw.model), objective_value(hw.model), solve_time(hw.model), hw
end

const PF_OPTIONS = [k => v for (k, v) in SOLVER_TIGHT if k != "print_level"]

# ── one case ────────────────────────────────────────────────────────────────

function certify(path; grb_env)
    name = splitext(basename(path))[1]
    case = JSON3.read(read(path, String), Dict{String,Any})
    check_domain(case)
    println("\n== ", name, " ==")

    # 1. Global lower bound from Gurobi.
    lower, incumbent, grb_time, hw = lower_bound(case, grb_env)
    @printf("Gurobi:  %.2f s, bound %.12f \$/h, incumbent %.12f \$/h\n",
            grb_time, lower, incumbent)

    # The same case in the upper-triangular matrix shorthand must give the same
    # bound: the hand-written model mirrors the missing entries, as the input
    # convention says, rather than reading them as zero.
    tri_lower, = lower_bound(triangular(case), grb_env)
    tol = max(GAP_ATOL, GAP_RTOL * abs(lower))
    tri_same = abs(tri_lower - lower) <= tol
    @printf("         upper-triangular input: bound %.12f \$/h: %s\n", tri_lower,
            tri_same ? "the same" : "DIFFERENT")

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

    start = Dict((b, t) => complex(res["bus"][b][t]["vr"], res["bus"][b][t]["vi"])
                 for (b, bus) in case["bus"] for t in String.(bus["terminal_names"]))
    point = checked_point(case, dispatch, Ipopt.Optimizer; start, options=PF_OPTIONS)
    upper = point.objective
    @printf("Engine:  objective %.9f \$/h as reported; %.9f \$/h recomputed from the power flow at its dispatch\n",
            res["objective"], upper)
    @printf("         largest limit violation of that point: %.2e V (voltage), %.2e W (generator box)\n",
            point.voltage_violation, point.dispatch_violation)
    println("         voltages: ", join((@sprintf("%s.%s %.6f V", k..., v)
                                        for (k, v) in sort(collect(point.voltages))), "; "))
    feasible = point.voltage_violation <= LIMIT_VIOLATION_TOL_V &&
               point.dispatch_violation <= LIMIT_VIOLATION_TOL_W
    feasible || error("the engine's point violates a limit")

    for g in sort(collect(keys(dispatch))), (k, (p, q)) in enumerate(dispatch[g])
        pgr = value(hw.pg[(g, k)]); qgr = value(hw.qg[(g, k)])
        @printf("         %s phase %d: engine %.4f kW %.4f kvar; Gurobi incumbent %.4f kW %.4f kvar\n",
                g, k, p, q, pgr, qgr)
    end

    # 3. Certificate.
    gap = upper - lower
    certified = -tol <= gap <= tol
    @printf("Gap:     upper - lower = %.3e \$/h (%.2e relative); tolerance %.1e \$/h: %s\n",
            gap, gap / abs(lower), tol, certified ? "CERTIFIED" : "NOT CERTIFIED")

    # Control: a feasible point that is not optimal must fail the certificate.
    # Move the cheapest unit CONTROL_STEP_KW toward its minimum (which lowers
    # the voltage rise, so the point stays feasible) and repeat the check.
    g = argmin(g -> case["generator"][g]["cost"][1], collect(keys(dispatch)))
    off = deepcopy(dispatch)
    off[g][1] = (off[g][1][1] - CONTROL_STEP_KW, off[g][1][2])
    off_point = checked_point(case, off, Ipopt.Optimizer; start, options=PF_OPTIONS)
    off_point.voltage_violation <= LIMIT_VIOLATION_TOL_V &&
        off_point.dispatch_violation <= LIMIT_VIOLATION_TOL_W ||
        error("the control point violates a limit")
    control_gap = off_point.objective - lower
    control_rejected = control_gap > tol
    @printf("Control: %s %.0f kW lower: gap %.3e \$/h: %s\n", g, CONTROL_STEP_KW,
            control_gap, control_rejected ? "rejected, as it must be" : "NOT REJECTED")
    return (; name, lower, incumbent, upper, engine=res["objective"], gap, tol, certified,
            grb_time, tri_same, control_gap, control_rejected)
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
    all(r -> r.certified && r.control_rejected && r.tri_same, results) || exit(1)
    return results
end

paths = isempty(ARGS) ?
    sort(filter(p -> endswith(p, ".json"),
                readdir(joinpath(ROOT, "test", "data", "global_optimality"); join=true))) :
    ARGS
main(paths)
