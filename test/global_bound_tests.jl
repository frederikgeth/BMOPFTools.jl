# Lagrangian lower bound on the global OPF optimum (issue #590, PR 2).
#
# Expected values: closed-form optima of tiny QCQPs, the closed-form value of
# the bound itself where it is derived by hand below, and the stored Gurobi
# global lower bounds of test/global_optimality_tests.jl (independent of this
# code). A lower bound is checked on its valid side (never above the optimum)
# and, where the theory says it is tight, against the optimum within the
# rounding allowance the bound subtracts.

using JuMP
import JSON3

const _GBL = Base.get_extension(BMOPFTools, :BMOPFOpfExt)

# The bound subtracts rounding allowances of γₙ = n·eps relative to the
# magnitudes it combines (n ≲ 100 terms on these cases) and prevfloat steps:
# a tight bound may sit this far, relatively, below the closed-form value.
const GB_ROUNDING_MARGIN_RTOL = 1e-10

_gb_tight(lb, value) = lb <= value && value - lb <= GB_ROUNDING_MARGIN_RTOL * max(1.0, abs(value))

function _gb_solve!(m)
    set_optimizer(m, Ipopt.Optimizer)
    for (k, v) in SOLVER_TIGHT
        set_attribute(m, k, v)
    end
    optimize!(m)
    return m
end

_gb_bound(m; kw...) = _GBL._qcqp_lower_bound(_GBL._qcqp_snapshot(m); kw...)

@testset "Global bound: min x s.t. x² = 1 from the wrong local optimum" begin
    # Candidate x = 1 with y = 1/2 (stationarity 1 − 2y = 0); the global optimum
    # is −1. By hand: L = x − ½(x² − 1), L(1) = 1, L' (1) = 0, L'' = −1; the box
    # |x| ≤ 1 (from the stored row x² ≤ 1 side) gives R = 2, so the bound is
    # 1 − ½·1·2² = −1: tight against the GLOBAL optimum.
    m = Model()
    @variable(m, x, start=1.0)
    @constraint(m, x^2 == 1)
    @objective(m, Min, x)
    _gb_solve!(m)
    @test value(x) ≈ 1.0
    r = _gb_bound(m)
    @test r.status == :bounded
    @test _gb_tight(r.lower_bound, -1.0)
    @test r.min_reduced_eigenvalue ≈ -1.0
    @test r.candidate_objective ≈ 1.0
end

@testset "Global bound: convex QP is tight; zero multipliers are valid" begin
    # min (x − 2)² over −10 ≤ x ≤ 1: optimum 1 at x = 1.
    m = Model()
    @variable(m, -10 <= x <= 1)
    @objective(m, Min, (x - 2)^2)
    _gb_solve!(m)
    r = _gb_bound(m)
    @test r.status == :bounded
    @test _gb_tight(r.lower_bound, 1.0)
    # Zero multipliers: L = f; over the ball |x − 1| ≤ 11 the minimum of
    # (x − 2)² is 0 (closed form of the bound), a valid but loose bound.
    z = _gb_bound(m; multipliers=:zero)
    @test z.dual_fallback
    @test _gb_tight(z.lower_bound, 0.0)
end

@testset "Global bound: adverse multipliers stay valid" begin
    m = Model()
    @variable(m, x, start=1.0)
    c = @constraint(m, x^2 == 1)
    @objective(m, Min, x)
    _gb_solve!(m)
    snap = _GBL._qcqp_snapshot(m)
    k = findfirst(r -> r.ref == c, snap.rows)
    for y in (-3.0, 0.0, 5.0, 1e6, -1e6)
        ys = zeros(length(snap.rows))
        ys[k] = y
        r = _GBL._qcqp_lower_bound(snap; multipliers=ys)
        @test r.status == :bounded
        @test r.lower_bound <= -1.0
    end
    # A wrong-signed multiplier on an inequality is projected to zero.
    m = Model()
    @variable(m, -10 <= x <= 1)
    cu = @constraint(m, x <= 1)
    @objective(m, Min, (x - 2)^2)
    _gb_solve!(m)
    snap = _GBL._qcqp_snapshot(m)
    ys = [r.ref == cu ? 7.0 : 0.0 for r in snap.rows]   # ≤ row needs y ≤ 0
    r = _GBL._qcqp_lower_bound(snap; multipliers=ys)
    @test r.diagnostics["projected_multipliers"] == 1
    @test r.lower_bound <= 1.0
end

@testset "Global bound: cancelling multipliers in assembly" begin
    # Two rows with opposite huge multipliers cancel in the Hessian; the bound
    # must stay valid (optimum 1, as above).
    m = Model()
    @variable(m, -10 <= x <= 1)
    c1 = @constraint(m, x^2 <= 4)
    c2 = @constraint(m, x^2 >= 0)
    @objective(m, Min, (x - 2)^2)
    _gb_solve!(m)
    snap = _GBL._qcqp_snapshot(m)
    ys = [r.ref == c1 ? -1e8 : r.ref == c2 ? 1e8 : 0.0 for r in snap.rows]
    r = _GBL._qcqp_lower_bound(snap; multipliers=ys)
    @test r.status == :bounded
    @test r.lower_bound <= 1.0
end

@testset "Global bound: dependent and nearly dependent equalities" begin
    # Redundant row: x − y = 0, x + y = 1, 2x = 1; optimum of x + y is 1.
    m = Model()
    @variable(m, 0 <= x <= 1)
    @variable(m, 0 <= y <= 1)
    @constraint(m, x - y == 0)
    @constraint(m, x + y == 1)
    @constraint(m, 2x == 1)
    @objective(m, Min, x + y)
    _gb_solve!(m)
    r = _gb_bound(m)
    @test r.status == :bounded
    @test _gb_tight(r.lower_bound, 1.0)
    @test r.diagnostics["omitted_equality_rows"] == 1

    # Nearly dependent: x + y = 1 and x + a·y = c with a, c the stored floats
    # of 1 + 1e-12 and 1 + 0.5e-12. The unique point has y = (c − 1)/(a − 1),
    # computed exactly in rationals from the stored values.
    a, c = 1 + 1e-12, 1 + 0.5e-12
    m = Model()
    @variable(m, -2 <= x <= 2)
    @variable(m, -2 <= y <= 2)
    @constraint(m, x + y == 1)
    @constraint(m, x + a * y == c)
    @objective(m, Min, x)
    _gb_solve!(m)
    Rq = Rational{BigInt}
    yopt = (Rq(c) - 1) / (Rq(a) - 1)
    xopt = Float64(1 - yopt)
    r = _gb_bound(m)
    @test r.status == :bounded
    @test r.lower_bound <= xopt
end

@testset "Global bound: indeterminate and inapplicable" begin
    # x free and unbounded below along x + y = 0: no finite bound exists.
    m = Model()
    @variable(m, x)
    @variable(m, y)
    @constraint(m, x + y == 0)
    @constraint(m, x * y <= 0)
    @objective(m, Min, x)
    set_start_value(x, 0.0); set_start_value(y, 0.0)
    _gb_solve!(m)
    r = _gb_bound(m)
    @test r.status == :indeterminate
    @test r.lower_bound === nothing
    @test !isempty(r.diagnostics["unboxed_nonbasic"])

    m = Model()
    @variable(m, -1 <= x <= 1)
    @constraint(m, sin(x) <= 0.5)
    @objective(m, Min, x)
    _gb_solve!(m)
    r = _gb_bound(m)
    @test r.status == :inapplicable
    @test r.lower_bound === nothing
    @test any(d -> d["reason"] == "nonlinear", r.diagnostics["refusals"])

    # No solve: no candidate.
    m = Model()
    @variable(m, -1 <= x <= 1)
    @objective(m, Min, x)
    @test _gb_bound(m).status == :indeterminate
end

# Stored Gurobi global lower bounds (test/global_optimality_tests.jl).
const GB_GUROBI = Dict("radial3_vmax.json" => -6.766187230199,
                       "fourwire2_vmax.json" => -1.914907280752)
_gb_case(file) = parse_bmopf(joinpath(@__DIR__, "data", "global_optimality", file))

function _gb_engine(net; per_unit, kw...)
    ctx = build_opf_model(net; optimizer=Ipopt.Optimizer, per_unit=per_unit, kw...)
    for (k, v) in SOLVER_TIGHT
        set_attribute(opf_model(ctx), k, v)
    end
    optimize_opf!(ctx)
    return ctx
end

@testset "Global bound: engine cases against independent Gurobi bounds" begin
    for file in ("radial3_vmax.json", "fourwire2_vmax.json"), per_unit in (false, true)
        @testset "$file per_unit=$per_unit" begin
            ctx = _gb_engine(_gb_case(file); per_unit)
            b = BMOPFTools.bound_opf_global_optimum(ctx)
            @test b.status == :bounded
            @test b.rigor == :estimate
            @test isempty(b.findings)
            # Gurobi's bound g and its checked feasible point bracket the
            # optimum within tol: OPT ∈ [g, g + tol]. A valid lower bound is
            # ≤ OPT ≤ g + tol; this one is also expected tight (PSD reduced
            # Hessian), so ≥ g − tol.
            g = GB_GUROBI[file]
            tol = max(GLOBAL_OPTIMALITY_GAP_ATOL, GLOBAL_OPTIMALITY_GAP_RTOL * abs(g))
            @test b.lower_bound <= g + tol
            @test b.lower_bound >= g - tol
            @test b.lower_bound <= b.candidate_objective
            @test b.candidate_gap ≈ b.candidate_objective - b.lower_bound
            @test b.min_reduced_eigenvalue >= -GB_ROUNDING_MARGIN_RTOL
            @test b.provenance["per_unit"] == per_unit
            @test b.diagnostics["radius"] < Inf
        end
    end
end

@testset "Global bound: serialization" begin
    ctx = _gb_engine(_gb_case("radial3_vmax.json"); per_unit=true)
    b = BMOPFTools.bound_opf_global_optimum(ctx)
    d = BMOPFTools.global_bound_to_dict(b)
    back = JSON3.read(JSON3.write(d), Dict{String,Any})
    @test back["status"] == "bounded"
    @test back["rigor"] == "estimate"
    @test back["lower_bound"] == b.lower_bound
    @test haskey(back, "runtime") && haskey(back, "provenance")
    @test back["provenance"]["coefficient_hash"] == b.provenance["coefficient_hash"]

    # An unavailable bound serializes as null.
    net = _gb_case("radial3_vmax.json")
    hook!(ctx) = @constraint(opf_model(ctx), sin(first(all_variables(opf_model(ctx)))) <= 2)
    ctx = _gb_engine(net; per_unit=true, model_hook! = hook!)
    b = BMOPFTools.bound_opf_global_optimum(ctx)
    @test b.status == :inapplicable
    @test only(b.findings).code == "I.GLOBAL.NOT_APPLICABLE"
    back = JSON3.read(JSON3.write(BMOPFTools.global_bound_to_dict(b)), Dict{String,Any})
    @test back["lower_bound"] === nothing
    @test back["candidate_gap"] === nothing
end

@testset "Global bound: generator without a reactive limit is indeterminate" begin
    # Two generators at b3 without reactive limits can circulate any reactive
    # current between them (the cost depends on active power only), so their
    # currents are genuinely unbounded: no valid box exists and the bound
    # must refuse rather than guess a radius. (With one such generator, KCL
    # and the boxed line and load currents still bound it.)
    net = _gb_case("radial3_vmax.json")
    delete!(net["generator"]["g3"], "q_min")
    delete!(net["generator"]["g3"], "q_max")
    net["generator"]["g3b"] = deepcopy(net["generator"]["g3"])
    ctx = _gb_engine(net; per_unit=true)
    b = BMOPFTools.bound_opf_global_optimum(ctx)
    @test b.status == :indeterminate
    # (The degenerate circulation may also leave Ipopt short of convergence,
    # which adds I.GLOBAL.CANDIDATE_NOT_CONVERGED.)
    f = only(x for x in b.findings if x.code == "W.GLOBAL.UNBOXED_COORDINATE")
    @test any(startswith("crg_g3") ∘ string, f.detail["variables"]) ||
          any(startswith("cig_g3") ∘ string, f.detail["variables"])
end

@testset "Global bound: finalized context required" begin
    ctx = build_opf_model(_gb_case("radial3_vmax.json"); optimizer=Ipopt.Optimizer)
    @test_throws ArgumentError BMOPFTools.bound_opf_global_optimum(ctx)
end

@testset "Global bound: findings on the public API" begin
    net = _gb_case("radial3_vmax.json")
    codes(b) = Set(f.code for f in b.findings)

    # Zero multipliers: valid, flagged, and no better than the solver's.
    ctx = _gb_engine(net; per_unit=true)
    bs = BMOPFTools.bound_opf_global_optimum(ctx)
    bz = BMOPFTools.bound_opf_global_optimum(ctx; multipliers=:zero)
    @test bz.status == :bounded
    @test "W.GLOBAL.DUALS_UNAVAILABLE" in codes(bz)
    @test bz.lower_bound <= bs.lower_bound

    # A basic block larger than max_basic_size is refused, not approximated.
    b = BMOPFTools.bound_opf_global_optimum(ctx; max_basic_size=1)
    @test b.status == :indeterminate
    @test "W.GLOBAL.BASIS_UNVERIFIED" in codes(b)

    # The sparse path (forced by dense_limit=1) is valid and, with its
    # norm-wise error bound, no tighter than the dense componentwise one;
    # both meet the Gurobi bound within tolerance here.
    sp = BMOPFTools.bound_opf_global_optimum(ctx; dense_limit=1)
    @test sp.status == :bounded
    @test sp.diagnostics["elimination"] == "sparse"
    @test bs.diagnostics["elimination"] == "dense"
    g = GB_GUROBI["radial3_vmax.json"]
    tol = max(GLOBAL_OPTIMALITY_GAP_ATOL, GLOBAL_OPTIMALITY_GAP_RTOL * abs(g))
    @test g - tol <= sp.lower_bound <= g + tol

    # An overflowing multiplier on a quadratic row is reported, not turned into
    # a :bounded result with a non-finite value.
    snapo = _GBL._qcqp_snapshot(ctx)
    yo = [r.kind == :quadratic && r.lo == r.hi ? 1e308 : 0.0 for r in snapo.rows]
    b = BMOPFTools.bound_opf_global_optimum(ctx; multipliers=yo)
    @test b.status == :indeterminate
    @test "W.GLOBAL.BOUND_NOT_FINITE" in codes(b)
    @test b.lower_bound === nothing

    # Finalized but never solved: no candidate.
    ctx2 = build_opf_model(net; optimizer=Ipopt.Optimizer)
    enforce_kcl!(ctx2)
    b = BMOPFTools.bound_opf_global_optimum(ctx2)
    @test b.status == :indeterminate
    @test "W.GLOBAL.NO_CANDIDATE" in codes(b)
    @test b.lower_bound === nothing

    # Adverse multipliers: the free multipliers of the quadratic equality rows
    # (load power rows) flipped and tripled. Weak duality keeps the bound valid
    # (below Gurobi's bound plus tolerance), but the Lagrangian now has
    # negative curvature on the feasible directions: loose and flagged.
    snap = _GBL._qcqp_snapshot(ctx)
    ys = [r.kind == :quadratic && r.lo == r.hi ? -3 * r.dual : something(r.dual, 0.0)
          for r in snap.rows]
    b = BMOPFTools.bound_opf_global_optimum(ctx; multipliers=ys)
    @test b.status == :bounded
    @test "I.GLOBAL.NEGATIVE_CURVATURE" in codes(b)
    @test b.min_reduced_eigenvalue < 0
    @test !isempty(b.diagnostics["negative_curvature_direction"])
    @test b.lower_bound <= g + tol
    @test b.lower_bound <= b.candidate_objective
end

@testset "Global bound: non-finite multipliers, duals and terms" begin
    m = Model()
    @variable(m, x, start=1.0)
    c = @constraint(m, x^2 == 1)
    @objective(m, Min, x)
    _gb_solve!(m)
    snap = _GBL._qcqp_snapshot(m)
    k = findfirst(r -> r.ref == c, snap.rows)

    # Supplied multipliers must be finite.
    ys = zeros(length(snap.rows)); ys[k] = Inf
    @test_throws ArgumentError _GBL._qcqp_lower_bound(snap; multipliers=ys)

    # A finite but overflowing multiplier (2·1e308 = Inf in the Hessian) must
    # not produce a :bounded result with a non-finite value.
    ys[k] = 1e308
    r = _GBL._qcqp_lower_bound(snap; multipliers=ys)
    @test r.status == :indeterminate
    @test r.lower_bound === nothing
    @test r.diagnostics["nonfinite_bound"]

    # A non-finite solver dual is replaced by zero, counted apart from
    # wrong-signed ones, and the bound stays valid (optimum −1).
    rows = copy(snap.rows)
    rr = rows[k]
    rows[k] = _GBL._QcqpRow(rr.id, rr.kind, rr.ref, rr.component, rr.lo, rr.hi,
                            rr.poly, rr.value, NaN)
    snap2 = _GBL._QcqpSnapshot(snap.variables, snap.names, snap.families, snap.index,
        snap.objective, rows, snap.refusals, snap.primal, snap.has_duals, snap.provenance)
    r = _GBL._qcqp_lower_bound(snap2)
    @test r.status == :bounded
    @test r.diagnostics["nonfinite_duals"] == 1
    @test r.diagnostics["projected_multipliers"] == 0
    @test r.lower_bound <= -1.0
end

@testset "Global bound: underflow cannot inflate the bound (review P1)" begin
    # Issue #590 review: min 0 over 0 ≤ x ≤ 2⁴⁰⁰ with 2⁻¹⁰⁰⁰x ≥ 2⁻⁶⁰⁰ and
    # multiplier 2⁻¹⁰⁰: the linear coefficient −2⁻¹¹⁰⁰ underflows to zero while
    # the constant 2⁻⁷⁰⁰ survives. The exact optimum is 0, so the estimate must
    # not exceed it.
    m = Model()
    @variable(m, 0 <= x <= 2.0^400)
    c = @constraint(m, 2.0^-1000 * x >= 2.0^-600)
    @objective(m, Min, 0.0)
    s0 = _GBL._qcqp_snapshot(m)
    snap = _GBL._QcqpSnapshot(s0.variables, s0.names, s0.families, s0.index, s0.objective,
        s0.rows, s0.refusals, [2.0^400], false, s0.provenance)
    ys = [r.ref == c ? 2.0^-100 : 0.0 for r in snap.rows]
    r = _GBL._qcqp_lower_bound(snap; multipliers=ys)
    @test r.status == :bounded
    @test r.lower_bound <= 0.0
end

@testset "Global bound: workspace guard counts the reduced dimension" begin
    # r = 0 (no equalities) and k free coordinates: M and Merr alone need
    # 2·8·k² bytes; a tiny workspace cap must refuse before allocating them.
    m = Model()
    @variable(m, -1 <= x[1:300] <= 1)
    @objective(m, Min, sum(x))
    snap = _GBL._qcqp_snapshot(m)
    snap = _GBL._QcqpSnapshot(snap.variables, snap.names, snap.families, snap.index,
        snap.objective, snap.rows, snap.refusals, zeros(300), false, snap.provenance)
    r = _GBL._qcqp_lower_bound(snap; max_workspace_bytes=1e5)
    @test r.status == :indeterminate
    @test r.diagnostics["workspace_bytes"] >= 2 * 8 * 300^2
    @test _GBL._qcqp_lower_bound(snap).status == :bounded
end
