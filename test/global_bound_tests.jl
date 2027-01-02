# Lagrangian lower bound on the global OPF optimum (issue #590).
#
# Expected values: closed-form optima of tiny QCQPs, the closed-form value of
# the bound itself where it is derived by hand below, and the stored Gurobi
# global lower bounds of test/global_optimality_tests.jl (independent of this
# code), and, on random models, the exact objective of points that are
# feasible by construction. A lower bound is checked on its valid side (never above the optimum)
# and, where the theory says it is tight, against the optimum within the
# rounding allowance the bound subtracts.

using JuMP
import JSON3
import LinearAlgebra
import Random
import SparseArrays

const _GBL = Base.get_extension(BMOPFTools, :BMOPFOpfExt)

# The bound subtracts rounding allowances of γₙ = n·eps relative to the
# magnitudes it combines (n ≲ 100 terms on these cases) and prevfloat steps:
# a tight bound may sit this far, relatively, below the closed-form value.
const GB_ROUNDING_MARGIN_RTOL = 1e-10
# The optimized shifts stop when the gap improves by less than 2 % over two
# levels, so they are that close to the best shift, relative to the gap.
const GB_OPTIMIZED_SHIFT_RTOL = 0.02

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

@testset "Global bound: one line, one load, two solutions (tech note)" begin
    # The worked example of the tech note "Global lower bounds from
    # local-solver multipliers". A source at 1 pu feeds a constant-power load
    # p through a line of resistance r: V + rI = 1 (affine) and VI = p
    # (bilinear). With r = 1/4, p = 3/4 and 0 ≤ I ≤ 4 (dyadic data, stored
    # exactly) the feasible set is the two roots of I² − 4I + 3 = 0:
    # (I, V) = (1, 3/4) and (3, 1/4). Minimizing the source current I,
    # stationarity gives y = 1/(1 − I/2) on the load row, and the curvature
    # of L along V = 1 − rI is 2yr. By hand:
    # - at I = 1: y = 2, curvature +1, L = ½(I − 1)² + 1, so the bound is 1,
    #   the global optimum, although the full Hessian −y[0 1; 1 0] is
    #   indefinite;
    # - at I = 3: y = −2, curvature −1, L = −½(I − 3)² + 3. The box 0 ≤ I ≤ 4
    #   gives |I − 3| ≤ 3, so the bound is 3 − ½·1·3² = −1.5: valid (below
    #   1) but not a certificate.
    # The closed forms use the exact multipliers ±2; Ipopt's differ from them
    # by about SOLVER_TIGHT's tol (1e-11), and the bound moves with them (by
    # ½ρ²·2r·Δy = 2.25·Δy at I = 3), to either side. Validity is therefore
    # checked against the global optimum 1, and agreement with the closed
    # form to this margin, a hundred times the solver tolerance.
    dual_margin = 1e-9
    for (start, value, curvature) in ((0.5, 1.0, 1.0), (3.5, -1.5, -1.0))
        m = Model()
        @variable(m, 0 <= V <= 1.1, start = 1 - start / 4)
        @variable(m, 0 <= I <= 4, start = start)
        @constraint(m, V + I / 4 == 1)
        @constraint(m, V * I == 3 / 4)
        @objective(m, Min, I)
        _gb_solve!(m)
        snap = _GBL._qcqp_snapshot(m)
        r = _GBL._qcqp_lower_bound(snap)
        v = _GBL._qcqp_verified_lower_bound(snap)
        @test r.status == :bounded && v.status == :bounded
        @test r.min_reduced_eigenvalue ≈ curvature rtol=dual_margin
        # The Lagrangian part; the returned bound is the larger of it and the
        # objective's box bound (0 here), see the box-bound test set.
        for lb in (r.terms["lagrangian_bound"], v.terms["lagrangian_bound"])
            @test lb <= 1.0                                  # valid: OPT = 1
            @test abs(lb - value) <= dual_margin * max(1.0, abs(value))
        end
        # Negative curvature is attributed to the rows that carry it. Only the
        # load row has a Hessian here, so its share is the whole curvature −1;
        # with positive curvature nothing is attributed.
        src = get(r.diagnostics, "negative_curvature_sources", nothing)
        if curvature < 0
            @test length(src) == 1
            @test only(values(src)) ≈ curvature rtol=dual_margin
        else
            @test src === nothing
        end
    end
end

@testset "Global bound: unequal radii in one coupled block (tech note)" begin
    # f = ½(−w1² + 2w1w2 + w2²) on |w1| ≤ 1, |w2| ≤ 10, no other rows. For
    # fixed w1 the minimum over w2 is at w2 = −w1 with value −w1², so the
    # optimum is −1. Anchored at the stationary point 0 with g = 0, the
    # eigenvalue penalty is −½·√2·(1 + 100) (eigenvalues ±√2 of
    # [−1 1; 1 1], R² = 101): valid but loose, and the estimate's value in
    # closed form. A diagonal shift charges each coordinate its own radius;
    # the verified bound must be valid and, on these coordinates (no affine
    # rows, so both paths share them), it improves on the eigenvalue penalty.
    m = Model()
    @variable(m, -1 <= w1 <= 1, start = 0.0)
    @variable(m, -10 <= w2 <= 10, start = 0.0)
    @objective(m, Min, 0.5 * (-w1^2 + 2 * w1 * w2 + w2^2))
    _gb_solve!(m)           # the gradient vanishes at the start: Ipopt stays there
    @test abs(value(w1)) <= GB_ROUNDING_MARGIN_RTOL && abs(value(w2)) <= GB_ROUNDING_MARGIN_RTOL
    snap = _GBL._qcqp_snapshot(m)
    eig = -0.5 * sqrt(2.0) * 101
    # The objective's box bound, by hand: −½w1² ≥ −½, ½w2² ≥ 0 and the
    # cross term w1w2 ≥ −10 (corner), so −10.5. It beats the eigenvalue
    # penalty, so the estimate returns it; the verified shift (−2.52) beats
    # both.
    box = -10.5
    r = _GBL._qcqp_lower_bound(snap; multipliers=:zero)
    @test r.status == :bounded
    @test _gb_tight(r.terms["lagrangian_bound"], eig)
    @test r.terms["objective_box_bound"] == box
    @test r.lower_bound == box
    @test r.diagnostics["bound_source"] == "objective_box"
    v = _GBL._qcqp_verified_lower_bound(snap; multipliers=:zero)
    @test v.status == :bounded
    @test v.lower_bound <= -1.0
    @test v.lower_bound > box
    @test v.diagnostics["bound_source"] == "lagrangian"
    # The penalty route minimizes w2 out, as the optimum does, and leaves
    # −½w1² on |w1| ≤ 1: the kept block gives −1, the optimum.
    p = _GBL._qcqp_lower_bound(snap; multipliers=:zero, full_space=:always)
    @test p.status == :bounded
    @test p.diagnostics["elimination"] == "full_space"
    @test p.diagnostics["full_space"]["route"] == "kept_block"
    @test _gb_tight(p.lower_bound, -1.0)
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
    # (x − 2)² is 0 (closed form of the Lagrangian part), valid but loose.
    # The objective's minimum over the box [−10, 1] is 1 (at x = 1, exact),
    # and the larger of the two is returned.
    z = _gb_bound(m; multipliers=:zero)
    @test z.dual_fallback
    @test _gb_tight(z.terms["lagrangian_bound"], 0.0)
    @test z.lower_bound == 1.0
    @test z.diagnostics["bound_source"] == "objective_box"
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

# Snapshot of an unsolved model with a given point as the candidate (no duals).
_gb_snap_at(m, x) = (s0 = _GBL._qcqp_snapshot(m);
    _GBL._QcqpSnapshot(s0.variables, s0.names, s0.families, s0.index, s0.objective,
                       s0.rows, s0.refusals, x, false, s0.provenance))

# Two-block model with a closed-form optimum: min −x² + (y − ½)² over |x| ≤ 3,
# |y| ≤ 1. The optimum is −9 (x = ±3, y = ½). With zero multipliers and the
# anchor (0, ½), a stationary point, the reduced gradient vanishes and the
# reduced Hessian is diag(−2, 2): two decoupled blocks. The x block pays
# ½·(−2)·3² = −9 on its own radius and the convex y block pays nothing, so the
# bound equals the optimum. Charging the x block y's radius (3/2) would give
# −9/4, above the optimum.
function _gb_two_block_model()
    m = Model()
    @variable(m, -3 <= x <= 3)
    @variable(m, -1 <= y <= 1)
    @objective(m, Min, -x^2 + (y - 0.5)^2)
    return m, [0.0, 0.5], -9.0
end

@testset "Global bound: the objective's box bound beats weak multipliers" begin
    # The tech note's worked example: a source at 1 pu feeds a constant-power
    # load through a line of resistance 1/4, V + I/4 = 1 and VI = 3/4, with
    # 0 ≤ V ≤ 1.1 and 0 ≤ I ≤ 4. The feasible set is (I, V) = (1, 3/4) and
    # (3, 1/4); min I has optimum 1. By hand: the multipliers of the
    # low-voltage point I = 3 give the Lagrangian bound 3 − ½·1·3² = −1.5,
    # while the objective I alone over the box is at least 0. Both paths
    # return the larger, 0 (exact: an explicit bound). From the good point
    # I = 1 the Lagrangian bound is the optimum 1 and wins. The multipliers
    # come from Ipopt, so the Lagrangian part agrees with its closed form to
    # a hundred times the solver tolerance (as in the tech-note test set).
    dual_margin = 1e-9
    for (start, lagrangian, bound, source) in ((3.5, -1.5, 0.0, "objective_box"),
                                               (0.5, 1.0, 1.0, "lagrangian"))
        m = Model()
        @variable(m, 0 <= V <= 1.1, start = 1 - start / 4)
        @variable(m, 0 <= I <= 4, start = start)
        @constraint(m, V + I / 4 == 1)
        @constraint(m, V * I == 3 / 4)
        @objective(m, Min, I)
        _gb_solve!(m)
        snap = _GBL._qcqp_snapshot(m)
        r = _GBL._qcqp_lower_bound(snap)
        v = _GBL._qcqp_verified_lower_bound(snap; box=_GBL._qcqp_box(snap; exact=true))
        for res in (r, v)
            @test res.status == :bounded
            @test res.diagnostics["bound_source"] == source
            @test abs(res.terms["lagrangian_bound"] - lagrangian) <= dual_margin * max(1.0, abs(lagrangian))
            @test res.terms["objective_box_bound"] == 0.0     # min I over 0 ≤ I ≤ 4
            @test res.lower_bound <= 1.0                       # valid: OPT = 1
            @test abs(res.lower_bound - bound) <= dual_margin * max(1.0, abs(bound))
            @test res.lower_bound == max(res.terms["lagrangian_bound"], res.terms["objective_box_bound"])
        end
    end
end

@testset "Global bound: objective box bound, closed forms" begin
    # _objective_box_bound minimizes each variable's own terms exactly over
    # its interval and bounds each cross term by its smallest corner product.
    m = Model()
    @variable(m, x)
    @variable(m, y)
    box(obj) = (@objective(m, Min, obj); _GBL._qcqp_snapshot(m).objective)
    ebb(p, lo, hi) = _GBL._objective_box_bound(p, lo, hi)
    Q = Rational{BigInt}
    # Affine: 3 − 2x + y over x ∈ [0, 2], y ∈ [−1, 1]: 3 − 4 − 1 = −2.
    @test ebb(box(3 - 2x + y), [0.0, -1.0], [2.0, 1.0]) == Q(-2)
    # Convex x² − 4x: vertex 2, clamped to 1 on [0, 1] (−3); free x gives −4.
    p = box(x^2 - 4x)
    @test ebb(p, [0.0, -Inf], [1.0, Inf]) == Q(-3)
    @test ebb(p, [-Inf, -Inf], [Inf, Inf]) == Q(-4)
    # Concave −x² + x on [−1, 3]: the endpoints give −2 and −6.
    @test ebb(box(-x^2 + x), [-1.0, -Inf], [3.0, Inf]) == Q(-6)
    # Cross term 2xy on [−1, 2] × [1, 3]: smallest corner 2·(−1)·3 = −6.
    @test ebb(box(2x * y), [-1.0, 1.0], [2.0, 3.0]) == Q(-6)
    # One-sided boxes: x needs its lower side, −x its upper side.
    @test ebb(box(1.0 * x), [-Inf, 0.0], [1.0, 0.0]) === nothing
    @test ebb(box(-1.0 * x), [-Inf, 0.0], [1.0, 0.0]) == Q(-1)
    # A cross term with an unbounded factor, and a concave term with an open side.
    @test ebb(box(2x * y), [-1.0, -Inf], [2.0, 3.0]) === nothing
    @test ebb(box(-x^2), [0.0, -Inf], [Inf, Inf]) === nothing
    # Infinite sides in a cross term need not make it unbounded (review):
    # xy ≥ 0 on x, y ≥ 0, and xy ≥ −2 on x ≥ −1, y ∈ [1, 2] (corner −1·2);
    # −xy on x, y ≥ 0 is unbounded below.
    @test ebb(box(x * y), [0.0, 0.0], [Inf, Inf]) == Q(0)
    @test ebb(box(x * y), [-1.0, 1.0], [Inf, 2.0]) == Q(-2)
    @test ebb(box(-x * y), [0.0, 0.0], [Inf, Inf]) === nothing
    # The result is an exact rational, never a BigFloat (a minimum over mixed
    # Rational and Float64 corners promoted to BigFloat, whose rounding
    # depends on the ambient precision).
    @test ebb(box(x * y), [0.0, 0.0], [Inf, Inf]) isa Q
    # Cross terms are bounded on their own: (x − y)² on [−1, 1]² gives
    # 1 + 1 − 2 = −2 (by hand), below its true minimum 0 over the box.
    @test ebb(box((x - y)^2), [-1.0, -1.0], [1.0, 1.0]) == Q(-2)
end

@testset "Global bound: review regressions for the box bound and unboxed coordinates" begin
    # 1. A Lagrangian refusal does not discard the box bound. min x over
    # x ≥ 0 with zero multipliers: x is unboxed, its block has zero curvature
    # and a nonzero gradient, so the Lagrangian bound refuses; the box gives
    # x ≥ 0, the optimum 0, in both paths.
    m = Model()
    @variable(m, x >= 0)
    @objective(m, Min, x)
    snap = _gb_snap_at(m, [1.0])
    for res in (_GBL._qcqp_lower_bound(snap; multipliers=:zero),
                _GBL._qcqp_verified_lower_bound(snap; box=_GBL._qcqp_box(snap; exact=true),
                                                multipliers=:zero))
        @test res.status == :bounded
        @test res.lower_bound == 0.0
        @test res.diagnostics["bound_source"] == "objective_box"
        @test res.diagnostics["unboxed_nonbasic"] == ["x"]
        @test !isempty(res.diagnostics["lagrangian_refusal"])
        @test !haskey(res.terms, "lagrangian_bound")
    end
    # A proved infeasibility keeps precedence over the box bound.
    add_constraint(m, ScalarConstraint(1.0 * x, MOI.LessThan(-Inf)))
    snap = _gb_snap_at(m, [1.0])
    @test _GBL._qcqp_lower_bound(snap; multipliers=:zero).status == :infeasible
    @test _GBL._qcqp_verified_lower_bound(snap; box=_GBL._qcqp_box(snap; exact=true),
                                          multipliers=:zero).status == :infeasible

    # 2. Underflow cannot hide the coupling of an unboxed coordinate to the
    # elimination error. 3z = 1, free x, f = x² + a·xz, anchored at x = 0,
    # z = fl(1/3): z is basic, x nonbasic and unboxed, and H[x, z] = a ≠ 0
    # couples x to ẽ_z. With a = 2⁻¹⁰⁴⁰ the computed product |a|·|ẽ| rounds
    # to zero; the coupling is decided structurally, so both values refuse.
    # The cross term with the free x leaves no box bound either.
    for a in (2.0^-990, 2.0^-1040)
        m = Model()
        @variable(m, x)
        @variable(m, z)
        @constraint(m, 3z == 1)
        @objective(m, Min, x^2 + a * x * z)
        r = _GBL._qcqp_lower_bound(_gb_snap_at(m, [0.0, 1 / 3]); multipliers=:zero)
        @test r.status == :indeterminate
        @test r.diagnostics["unboxed_nonbasic"] == ["x"]
        @test occursin("elimination error", r.reason)
    end

    # 4. A cross term with infinite sides through both public paths (review):
    # min xy over x, y ≥ 0 has the exact box minimum 0, and both paths
    # return it as a Float64. With x ≥ prevfloat(1), 1 ≤ y ≤ 2 the exact
    # minimum is prevfloat(1) (corner prevfloat(1)·1), which must not be
    # rounded up to 1 at any BigFloat precision.
    m = Model()
    @variable(m, x >= 0)
    @variable(m, y >= 0)
    @objective(m, Min, x * y)
    snap = _gb_snap_at(m, [1.0, 1.0])
    for res in (_GBL._qcqp_lower_bound(snap; multipliers=:zero),
                _GBL._qcqp_verified_lower_bound(snap; box=_GBL._qcqp_box(snap; exact=true),
                                                multipliers=:zero))
        @test res.status == :bounded
        @test res.lower_bound isa Float64 && res.lower_bound == 0.0
        @test res.diagnostics["bound_source"] == "objective_box"
    end
    m = Model()
    @variable(m, x >= prevfloat(1.0))
    @variable(m, 1 <= y <= 2)
    @objective(m, Min, x * y)
    snap = _gb_snap_at(m, [1.0, 1.0])
    setprecision(BigFloat, 24) do
        v = _GBL._qcqp_verified_lower_bound(snap; box=_GBL._qcqp_box(snap; exact=true),
                                            multipliers=:zero)
        @test v.status == :bounded
        @test v.lower_bound == prevfloat(1.0)
    end

    # 3. Overflow of a radius between two finite sides is not an unboxed
    # coordinate. min x on [−1e308, 1e308] anchored at 1e308: the distance to
    # the lower side overflows. The Lagrangian bound reports a non-finite
    # term and names the coordinate; the box bound −1e308 (the optimum) is
    # returned.
    m = Model()
    @variable(m, -1e308 <= x <= 1e308)
    @objective(m, Min, x)
    r = _GBL._qcqp_lower_bound(_gb_snap_at(m, [1e308]); multipliers=:zero)
    @test r.status == :bounded
    @test r.lower_bound == -1e308
    @test r.diagnostics["bound_source"] == "objective_box"
    @test r.diagnostics["radius_overflow"] == ["x"]
    @test r.diagnostics["nonfinite_bound"]
    @test !haskey(r.diagnostics, "unboxed_nonbasic")
    # The same for a block whose coordinate radii are finite but whose
    # Euclidean norm overflows: x, y ∈ [−1.4e308, 1.4e308] anchored at 0,
    # f = a·xy with a = 2⁻¹⁰⁴⁰ (one coupled block, indefinite). The box bound
    # is −a·1.4e308² (corner, by hand), rounded down once.
    a = 2.0^-1040
    m = Model()
    @variable(m, -1.4e308 <= x <= 1.4e308)
    @variable(m, -1.4e308 <= y <= 1.4e308)
    @objective(m, Min, a * x * y)
    r = _GBL._qcqp_lower_bound(_gb_snap_at(m, [0.0, 0.0]); multipliers=:zero)
    exact = -Rational{BigInt}(a) * Rational{BigInt}(1.4e308)^2
    @test r.status == :bounded
    @test Rational{BigInt}(r.lower_bound) <= exact < Rational{BigInt}(nextfloat(r.lower_bound))
    @test sort(r.diagnostics["radius_overflow"]) == ["x", "y"]
    @test !haskey(r.diagnostics, "unboxed_nonbasic")
end

@testset "Global bound: benign unboxed blocks (estimate)" begin
    # min x² over free x: optimum 0. The box bounds nothing, but the reduced
    # Hessian [2] is positive definite, so the block's minimum −½g²/2 is
    # finite (the tech note's second open problem). The objective's own box
    # bound (vertex 0) is also 0.
    m = Model()
    @variable(m, x, start = 1.0)
    @objective(m, Min, x^2)
    _gb_solve!(m)
    r = _gb_bound(m)
    @test r.status == :bounded
    @test _gb_tight(r.terms["lagrangian_bound"], 0.0)
    @test _gb_tight(r.lower_bound, 0.0)
    @test r.diagnostics["unboxed_nonbasic_accepted"] == ["x"]
    # Anchored away from the optimum, at x = 3: L = 9, g = 6, M = 2, and the
    # bound 9 − 36/4 = 0 is still the optimum (closed form).
    r = _GBL._qcqp_lower_bound(_gb_snap_at(m, [3.0]); multipliers=:zero)
    @test r.status == :bounded
    @test _gb_tight(r.terms["lagrangian_bound"], 0.0)

    # A mixed block: x free, −1 ≤ y ≤ 1, f = x² + 2xy + 2y² + x. Stationary
    # at (x, y) = (−1, ½), inside the box, so the optimum is −½ (by hand).
    # The cross term with the free x leaves no box bound; the block
    # [2 2; 2 4] is positive definite, and its unconstrained minimum is −½.
    m = Model()
    @variable(m, x)
    @variable(m, -1 <= y <= 1)
    @objective(m, Min, x^2 + 2x * y + 2y^2 + x)
    _gb_solve!(m)
    r = _gb_bound(m; multipliers=:zero)
    @test r.status == :bounded
    @test r.diagnostics["bound_source"] == "lagrangian"
    @test !haskey(r.terms, "objective_box_bound")
    @test _gb_tight(r.lower_bound, -0.5)

    # Refused, conservatively: an unboxed coordinate in a retained affine row
    # (its elimination error would grow with it), and a semidefinite block,
    # where the range condition cannot be checked in floating point. The
    # verified path proves both (global_bound_verified_tests.jl). In the first
    # case the objective's box bound (each square at least 0) is finite, so it
    # is returned in place of the refused Lagrangian bound.
    m = Model()
    @variable(m, x)
    @variable(m, y)
    @constraint(m, x + y == 1)
    @objective(m, Min, x^2 + y^2)
    _gb_solve!(m)
    r = _gb_bound(m)
    @test r.status == :bounded
    @test r.diagnostics["bound_source"] == "objective_box"
    @test r.lower_bound == 0.0
    @test !isempty(r.diagnostics["unboxed_nonbasic"])
    @test occursin("retained affine equality", r.diagnostics["lagrangian_refusal"])
    m = Model()
    @variable(m, x)
    @variable(m, y)
    @objective(m, Min, (x - y)^2)
    r = _GBL._qcqp_lower_bound(_gb_snap_at(m, [1.0, 0.0]); multipliers=:zero)
    @test r.status == :indeterminate
    @test sort(r.diagnostics["unboxed_nonbasic"]) == ["x", "y"]

    # Genuinely unbounded below: min x and min −x² over free x.
    for obj in (:linear, :concave)
        m = Model()
        @variable(m, x)
        obj === :linear ? @objective(m, Min, x) : @objective(m, Min, -x^2)
        r = _GBL._qcqp_lower_bound(_gb_snap_at(m, [0.0]); multipliers=:zero)
        @test r.status == :indeterminate
        @test r.diagnostics["unboxed_nonbasic"] == ["x"]
    end
end

@testset "Global bound: decoupled blocks keep their own radius" begin
    m, anchor, opt = _gb_two_block_model()
    r = _GBL._qcqp_lower_bound(_gb_snap_at(m, anchor); multipliers=:zero)
    @test r.status == :bounded
    @test r.diagnostics["curvature_blocks"] == 2
    @test _gb_tight(r.lower_bound, opt)
end

# Random nonconvex QCQPs with an exactly feasible point known by construction:
# integer coefficients and a point on a quarter grid, so every row value is an
# exact Float64 and each bound is set from it. `rows` returns the model, that
# point and the box. Independent evidence for validity: a lower bound may never
# exceed the objective of a feasible point, evaluated in exact rationals.
function _gb_random_qcqp(rng)
    n = rand(rng, 2:6)
    m = Model()
    lo = [-Float64(rand(rng, 1:3)) for _ in 1:n]
    hi = [Float64(rand(rng, 1:3)) for _ in 1:n]
    @variable(m, lo[i] <= x[i=1:n] <= hi[i])
    xs = [rand(rng, Int(4lo[i]):Int(4hi[i])) / 4 for i in 1:n]
    at(e) = value(v -> xs[index(v).value], e)
    quad() = (Q = rand(rng, -2:2, n, n) .* (rand(rng, n, n) .< 0.5); a = rand(rng, -3:3, n);
              sum(Q[i, j] * x[i] * x[j] for i in 1:n, j in 1:n) + sum(a[i] * x[i] for i in 1:n))
    lin() = (a = rand(rng, -3:3, n); a[rand(rng, 1:n)] = 1; sum(a[i] * x[i] for i in 1:n))
    for _ in 1:rand(rng, 0:min(2, n - 1))
        e = lin()
        @constraint(m, e == at(e))
    end
    for _ in 1:rand(rng, 0:3)
        e = quad()
        s = rand(rng, 0:4) / 4
        t = rand(rng, 1:3)
        t == 1 ? @constraint(m, e <= at(e) + s) :
        t == 2 ? @constraint(m, e >= at(e) - s) : @constraint(m, e == at(e))
    end
    for _ in 1:rand(rng, 0:2)
        e = lin()
        @constraint(m, e <= at(e) + rand(rng, 0:4) / 4)
    end
    @objective(m, Min, quad())
    return m, xs, lo, hi
end

# Smallest exact objective over the constructed point and the exactly feasible
# points of a random sample of the quarter grid.
function _gb_feasible_objective(snap, xs, lo, hi, rng; samples=50)
    Rq = Rational{BigInt}
    value_at(p, x) = _GBL._exact_poly_value(p, x)
    feasible(x) = all(r -> (v = value_at(r.poly, x);
        (r.lo == -Inf || v >= Rq(r.lo)) && (r.hi == Inf || v <= Rq(r.hi))), snap.rows)
    feasible(xs) || error("the constructed point is not feasible")
    best = value_at(snap.objective, xs)
    for _ in 1:samples
        x = [rand(rng, Int(4lo[i]):Int(4hi[i])) / 4 for i in eachindex(xs)]
        feasible(x) && (best = min(best, value_at(snap.objective, x)))
    end
    return best
end

@testset "Global bound: never above a feasible point on random nonconvex models" begin
    rng = Random.MersenneTwister(590)
    bounded = 0
    for _ in 1:200
        m, xs, lo, hi = _gb_random_qcqp(rng)
        s0 = _GBL._qcqp_snapshot(m)
        best = _gb_feasible_objective(s0, xs, lo, hi, rng)
        # Candidates: the feasible point, and an arbitrary point of the box.
        for anchor in (xs, [lo[i] + rand(rng) * (hi[i] - lo[i]) for i in eachindex(xs)]),
            mult in (:zero, 3 .* randn(rng, length(s0.rows)))
            r = _GBL._qcqp_lower_bound(_gb_snap_at(m, anchor); multipliers=mult)
            r.status == :bounded || continue
            bounded += 1
            @test Rational{BigInt}(r.lower_bound) <= best
        end
    end
    @test bounded == 800            # every model is boxed, so every call bounds
end

@testset "Global bound: underflow in the box cannot lift the estimate (review)" begin
    # The model of the box regression in test/global_bound_snapshot_tests.jl:
    # x = 3/2, ηx + ηy ≤ η, so y ≤ −1/2 and min −y is 1/2. A box that cut the
    # feasible point off gave an estimate of about 1 from the anchor y = −1.
    η = nextfloat(0.0)
    m = Model()
    @variable(m, x == 1.5)
    @variable(m, -1 <= y <= 1)
    @constraint(m, η * x + η * y <= η)
    @objective(m, Min, -y)
    r = _GBL._qcqp_lower_bound(_gb_snap_at(m, [1.5, -1.0]))
    @test r.status == :bounded
    @test r.lower_bound <= 0.5
end

@testset "Global bound: the anchor's move is not complementarity (review)" begin
    # min z s.t. z = 0 with candidate z = 1 and zero multipliers: L = f, so
    # f(x) − L(x) = 0 at the candidate. Projecting the anchor onto z = 0
    # changes the Lagrangian by 1, and the bound is the optimum 0.
    m = Model()
    @variable(m, -2 <= z <= 2)
    @constraint(m, z == 0)
    @objective(m, Min, z)
    r = _GBL._qcqp_lower_bound(_gb_snap_at(m, [1.0]); multipliers=:zero)
    @test abs(r.terms["complementarity"]) <= GB_ROUNDING_MARGIN_RTOL
    @test abs(r.terms["anchor_projection"] - 1.0) <= GB_ROUNDING_MARGIN_RTOL
    @test _gb_tight(r.lower_bound, 0.0)

    # A candidate with a non-finite coordinate is unusable: indeterminate, with
    # the count, not an exception or a non-finite term.
    r = _GBL._qcqp_lagrangian_lower_bound(_gb_snap_at(m, [NaN]))
    @test r.status == :indeterminate
    @test r.lower_bound === nothing
    @test r.diagnostics["nonfinite_candidate"] == 1
end

@testset "Global bound: complementarity is not objective rounding (review)" begin
    # min 2⁵³ + x with x fixed at 1 and no multipliers: no row is dualized, so
    # the multiplier–residual sum is empty and complementarity is zero by
    # construction. Subtracting the Lagrangian from the candidate's objective
    # (2⁵³ + 1, not a Float64, rounded up) reported 2 instead.
    m = Model()
    @variable(m, x == 1)
    @objective(m, Min, 2.0^53 + x)
    r = _GBL._qcqp_lower_bound(_gb_snap_at(m, [1.0]); multipliers=:zero)
    @test r.status == :bounded
    @test r.terms["complementarity"] == 0.0
    @test r.lower_bound <= 2.0^53 + 2            # never above the optimum 2⁵³ + 1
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

    # No solve: no candidate, so no Lagrangian bound; the box alone still
    # bounds x below by −1 (closed form), with no candidate objective.
    m = Model()
    @variable(m, -1 <= x <= 1)
    @objective(m, Min, x)
    snap = _GBL._qcqp_snapshot(m)
    @test _GBL._qcqp_lagrangian_lower_bound(snap).status == :indeterminate
    r = _GBL._qcqp_lower_bound(snap)
    @test r.status == :bounded
    @test r.lower_bound == -1.0
    @test r.candidate_objective === nothing
    @test r.diagnostics["bound_source"] == "objective_box"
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

@testset "Global bound: a binding line current limit in either orientation" begin
    # radial3_vmax with a 250 A rating on line l12, below the 289 A it
    # carries at the unconstrained optimum, so the limit binds: the optimum
    # rises above the stored Gurobi bound of the unconstrained case. Reversing
    # the line's orientation (bus_from ↔ bus_to with the terminal maps) leaves
    # the circuit unchanged, so the optimum and every valid bound are the
    # same; the multiplier of the limit row changes side, which is what this
    # checks. The estimate is checked against the exact verified bound.
    function limited(reverse)
        net = _gb_case("radial3_vmax.json")
        net["linecode"]["lc12"]["i_max"] = [250.0]
        if reverse
            l = net["line"]["l12"]
            l["bus_from"], l["bus_to"] = l["bus_to"], l["bus_from"]
            l["terminal_map_from"], l["terminal_map_to"] = l["terminal_map_to"], l["terminal_map_from"]
        end
        return net
    end
    g = GB_GUROBI["radial3_vmax.json"]
    gtol = max(GLOBAL_OPTIMALITY_GAP_ATOL, GLOBAL_OPTIMALITY_GAP_RTOL * abs(g))
    for per_unit in (false, true)
        bs = map((false, true)) do reverse
            ctx = _gb_engine(limited(reverse); per_unit)
            fstar = objective_value(opf_model(ctx))
            @test fstar > g + gtol                       # the limit binds
            # Directly: the line carries its rating at the optimum, at both
            # ends (a series line without shunts).
            ln = extract_result(ctx)["line"]["l12"]["1"]
            @test isapprox(ln["cm_fr"], 250.0; rtol=GLOBAL_OPTIMALITY_GAP_RTOL)
            @test isapprox(ln["cm_to"], 250.0; rtol=GLOBAL_OPTIMALITY_GAP_RTOL)
            be = BMOPFTools.bound_opf_global_optimum(ctx)
            bv = BMOPFTools.bound_opf_global_optimum(ctx; method=:verified)
            @test be.status == :bounded && bv.status == :bounded
            @test bv.lower_bound <= be.candidate_objective
            @test isapprox(be.lower_bound, bv.lower_bound;
                           rtol=GLOBAL_OPTIMALITY_GAP_RTOL, atol=GLOBAL_OPTIMALITY_GAP_ATOL)
            @test 0 <= be.candidate_gap_relative <= GLOBAL_OPTIMALITY_GAP_RTOL
            (estimate=be.lower_bound, verified=bv.lower_bound, objective=fstar)
        end
        @test isapprox(bs[1].objective, bs[2].objective;
                       rtol=GLOBAL_OPTIMALITY_GAP_RTOL, atol=GLOBAL_OPTIMALITY_GAP_ATOL)
        @test isapprox(bs[1].estimate, bs[2].estimate;
                       rtol=GLOBAL_OPTIMALITY_GAP_RTOL, atol=GLOBAL_OPTIMALITY_GAP_ATOL)
        @test isapprox(bs[1].verified, bs[2].verified;
                       rtol=GLOBAL_OPTIMALITY_GAP_RTOL, atol=GLOBAL_OPTIMALITY_GAP_ATOL)
    end
end

@testset "Global bound: objectives built after the model" begin
    # The intake decides by the objective's function type. A term added with
    # a JuMP nonlinear operator makes the model inapplicable; a quadratic
    # term and an affine epigraph variable are accepted. The epigraph
    # variable t ≥ |x| is given an upper bound here: without one it is a
    # coordinate the box cannot bound.
    function hooked(kind)
        ctx = build_opf_model(_gb_case("radial3_vmax.json"); optimizer=Ipopt.Optimizer)
        m = opf_model(ctx)
        f0 = objective_function(m)
        x = first(keys(f0.terms)).a              # a voltage of the cost term
        if kind == :nonlinear
            @objective(m, Min, f0 + 1e-3 * exp(x))
        elseif kind == :quadratic
            @objective(m, Min, f0 + 1e-3 * x^2)
        elseif kind in (:epigraph, :open_epigraph)
            t = kind == :epigraph ? @variable(m, base_name = "hook_t", upper_bound = 1e4) :
                                    @variable(m, base_name = "hook_t")
            @constraint(m, t >= x)
            @constraint(m, t >= -x)
            @objective(m, Min, f0 + 1e-3 * t)
        end
        for (k, v) in SOLVER_TIGHT
            set_attribute(m, k, v)
        end
        optimize_opf!(ctx)
        return ctx
    end
    codes(b) = Set(f.code for f in b.findings)
    b = BMOPFTools.bound_opf_global_optimum(hooked(:nonlinear))
    @test b.status == :inapplicable
    @test b.lower_bound === nothing
    @test "I.GLOBAL.NOT_APPLICABLE" in codes(b)
    @test any(r -> r["id"] == "objective" && r["reason"] == "unsupported_objective",
              b.diagnostics["refusals"])
    for kind in (:quadratic, :epigraph)
        ctx = hooked(kind)
        b = BMOPFTools.bound_opf_global_optimum(ctx)
        @test b.status == :bounded
        @test !("I.GLOBAL.NOT_APPLICABLE" in codes(b))
        @test b.diagnostics["bound_source"] == "lagrangian"
        # Valid on the hooked objective's own candidate, and tight: both
        # added terms are convex.
        @test b.lower_bound <= b.candidate_objective
        @test b.candidate_gap_relative <= GLOBAL_OPTIMALITY_GAP_RTOL
    end
    # Negative: without an upper bound the epigraph variable has no box and a
    # linear Lagrangian term that is zero only to solver accuracy, so the
    # Lagrangian bound refuses and names it. What is returned is the
    # objective's bound over the box, which is valid and loose.
    b = BMOPFTools.bound_opf_global_optimum(hooked(:open_epigraph))
    @test "W.GLOBAL.UNBOXED_COORDINATE" in codes(b)
    f = only(filter(f -> f.code == "W.GLOBAL.UNBOXED_COORDINATE", b.findings))
    @test "hook_t" in f.detail["variables"]
    @test b.status == :bounded
    @test b.diagnostics["bound_source"] == "objective_box"
    @test b.lower_bound <= b.candidate_objective
    @test b.candidate_gap > abs(b.candidate_objective)    # loose, as stated
end

@testset "Global bound: inert coordinates need no radius" begin
    # A variable w added after the build that occurs in no row the bound
    # keeps and in no term of the Lagrangian contributes exactly zero, so
    # the bound must equal the bound of the model without it, whatever its
    # box: wide enough that its radius overflows Float64 (2^1200), not
    # boxed by its row (2^-1060 w² ≤ 2^1000), or free. The verified bound
    # (exact arithmetic) is the independent reference. A w with a linear
    # objective term is not inert: unbounded, the bound is refused.
    function with_w(kind)
        ctx = build_opf_model(_gb_case("radial3_vmax.json"); optimizer=Ipopt.Optimizer)
        m = opf_model(ctx)
        if kind != :none
            w = @variable(m, base_name = "w")
            kind == :wide && @constraint(m, 2.0^-600 * w^2 <= 2.0^600)
            kind == :open && @constraint(m, 2.0^-1060 * w^2 <= 2.0^1000)
            kind == :linear && @objective(m, Min, objective_function(m) + 1e-12 * w)
        end
        for (k, v) in SOLVER_TIGHT
            set_attribute(m, k, v)
        end
        optimize_opf!(ctx)
        return ctx
    end
    ref = BMOPFTools.bound_opf_global_optimum(with_w(:none))
    @test ref.diagnostics["inert_coordinates"] == 0
    for kind in (:wide, :open, :free)
        ctx = with_w(kind)
        b = BMOPFTools.bound_opf_global_optimum(ctx)
        bv = BMOPFTools.bound_opf_global_optimum(ctx; method=:verified)
        @test b.status == :bounded && bv.status == :bounded
        @test b.diagnostics["bound_source"] == "lagrangian"
        @test b.diagnostics["inert_coordinates"] == 1
        @test isempty(b.findings)
        @test isapprox(b.lower_bound, ref.lower_bound;
                       rtol=GLOBAL_OPTIMALITY_GAP_RTOL, atol=GLOBAL_OPTIMALITY_GAP_ATOL)
        @test isapprox(b.lower_bound, bv.lower_bound;
                       rtol=GLOBAL_OPTIMALITY_GAP_RTOL, atol=GLOBAL_OPTIMALITY_GAP_ATOL)
        back = JSON3.read(JSON3.write(BMOPFTools.global_bound_to_dict(b)), Dict{String,Any})
        @test back["diagnostics"]["inert_coordinates"] == 1
        # The penalty route keeps such a coordinate with a zero radius.
        bf = BMOPFTools.bound_opf_global_optimum(ctx; full_space=:always)
        @test bf.status == :bounded
        @test bf.diagnostics["elimination"] == "full_space"
        @test bf.diagnostics["inert_coordinates"] == 1
        @test isapprox(bf.lower_bound, bv.lower_bound;
                       rtol=GLOBAL_OPTIMALITY_GAP_RTOL, atol=GLOBAL_OPTIMALITY_GAP_ATOL)
    end
    b = BMOPFTools.bound_opf_global_optimum(with_w(:linear))
    @test b.status == :indeterminate
    @test "W.GLOBAL.UNBOXED_COORDINATE" in Set(f.code for f in b.findings)
end

@testset "Global bound: the Ipopt options preset" begin
    # `solve_opf` with the preset closes the gap on both engine cases: the
    # bound in the result agrees with the stored Gurobi bound and lies at or
    # below the candidate. At Ipopt's defaults the candidate lies below the
    # bound (its variable bounds are relaxed), which the preset prevents.
    for file in ("radial3_vmax.json", "fourwire2_vmax.json")
        g = GB_GUROBI[file]
        tol = max(GLOBAL_OPTIMALITY_GAP_ATOL, GLOBAL_OPTIMALITY_GAP_RTOL * abs(g))
        r = solve_opf(_gb_case(file); global_bound=true,
                      solver_options=BMOPFTools.GLOBAL_BOUND_IPOPT_OPTIONS)
        gb = r["global_bound"]
        @test gb["status"] == "bounded"
        @test g - tol <= gb["lower_bound"] <= g + tol
        @test 0 <= gb["candidate_gap_relative"] <= GLOBAL_OPTIMALITY_GAP_RTOL
        r0 = solve_opf(_gb_case(file); global_bound=true)
        @test r0["global_bound"]["candidate_gap"] < 0
    end
end

@testset "Global bound: the runtime covers a full-space attempt that is not used" begin
    # Multipliers of the bilinear equality rows with the opposite sign are
    # valid, but make the Lagrangian indefinite: the basis stage gives the
    # better bound, after the full-space stage has run.
    ctx = _gb_engine(_gb_case("fourwire2_vmax.json"); per_unit=true)
    rows = _GBL._qcqp_snapshot(ctx).rows
    y = [(r.dual === nothing ? 0.0 : r.dual) *
         (r.kind == :quadratic && _GBL._is_equality(r) ? -1 : 1) for r in rows]
    b = BMOPFTools.bound_opf_global_optimum(ctx; full_space=:always, multipliers=y,
                                            shift_factorizations=0)
    @test b.status == :bounded
    @test b.diagnostics["elimination"] == "dense"
    # "bound" can never be shorter than one stage it covers. Were a stage left
    # out, a single run could still pass when the other stage happened to take
    # longer, so repeat it.
    for _ in 1:20
        r = BMOPFTools.bound_opf_global_optimum(ctx; full_space=:always, multipliers=y,
                                            shift_factorizations=0)
        rt = r.runtime
        @test rt["bound"] >= r.diagnostics["full_space"]["seconds"] > 0
        @test rt["snapshot"] + rt["box"] + rt["bound"] <= rt["total"]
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
    @test back["diagnostics"]["bound_source"] == b.diagnostics["bound_source"]
    @test back["terms"]["lagrangian_bound"] == b.terms["lagrangian_bound"]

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

@testset "Global bound: impossible row bounds prove infeasibility" begin
    # A row `q ≤ −Inf` admits no point: −Inf on an upper side is not an absent
    # side. The model is proved infeasible before any solve is needed.
    function hook!(c)
        mm = opf_model(c)
        @variable(mm, q, base_name = "q_impossible")
        add_constraint(mm, ScalarConstraint(1.0 * q, MOI.LessThan(-Inf)))
    end
    ctx = build_opf_model(_gb_case("radial3_vmax.json"); optimizer=Ipopt.Optimizer,
                          model_hook! = hook!)
    enforce_kcl!(ctx)
    b = BMOPFTools.bound_opf_global_optimum(ctx)
    @test b.status == :infeasible
    @test b.lower_bound === nothing
    f = only(x for x in b.findings if x.code == "E.GLOBAL.PROVEN_INFEASIBLE")
    @test f.detail["kind"] == "impossible_bounds"
    @test length(f.detail["rows"]) == 1
end

# Witness for a basis proposed on a small pivot. With ε = 2⁻³⁰ (so 1 + ε is
# stored exactly) the rows are
#     x + y + z = 0,   x + (1 + ε) y + 2z = 0,
# x free, y and z in [−1, 1]. Their difference is ε y + z = 0, so z = −ε y and
# x = −(1 − ε) y: the minimum of x is −(1 − ε), at y = 1. After x, the column
# of y is independent of x's only through ε, and z's through a coefficient
# of 1. {x, z} is a sound basis; {x, y} is singular to working precision.
const GB_PIVOT_WITNESS_EPS = 2.0^-30
const GB_PIVOT_WITNESS_OPTIMUM = -(1 - GB_PIVOT_WITNESS_EPS)

function _gb_pivot_witness_rows!(m)
    @variable(m, x, base_name = "witness_x")
    @variable(m, -1 <= y <= 1, base_name = "witness_y")
    @variable(m, -1 <= z <= 1, base_name = "witness_z")
    @constraint(m, x + y + z == 0)
    @constraint(m, x + (1 + GB_PIVOT_WITNESS_EPS) * y + 2z == 0)
    return x
end

@testset "Global bound: a small pivot is kept out of the basis" begin
    m = Model()
    x = _gb_pivot_witness_rows!(m)
    @objective(m, Min, x)
    _gb_solve!(m)
    snap = _GBL._qcqp_snapshot(m)
    part = _GBL._qcqp_partition(snap, _GBL._qcqp_box(snap))
    # The ε pivot on y is refused as a rank decision: z takes the row.
    @test part.rank == 2
    @test snap.names[part.basic] == ["witness_x", "witness_z"]
    @test isempty(part.small_pivots)
    @test part.pivot_tolerance == _GBL._GB_SMALL_PIVOT

    # On that basis the Lagrangian bound meets the closed-form optimum.
    r = _GBL._qcqp_lower_bound(snap)
    @test r.status == :bounded
    @test r.diagnostics["bound_source"] == "lagrangian"
    @test r.diagnostics["basis_pivot_tolerance"] == _GBL._GB_SMALL_PIVOT
    @test !haskey(r.diagnostics, "small_pivot_columns")
    @test _gb_tight(r.lower_bound, GB_PIVOT_WITNESS_OPTIMUM)

    # The same on the public API, with the witness rows decoupled from the
    # network: the network's bound is unchanged by them.
    ctx = build_opf_model(_gb_case("radial3_vmax.json"); optimizer=Ipopt.Optimizer,
                          model_hook! = c -> _gb_pivot_witness_rows!(opf_model(c)))
    for (k, v) in SOLVER_TIGHT
        set_attribute(opf_model(ctx), k, v)
    end
    optimize_opf!(ctx)
    b = BMOPFTools.bound_opf_global_optimum(ctx)
    @test b.status == :bounded
    @test b.diagnostics["bound_source"] == "lagrangian"
    @test !haskey(b.diagnostics, "small_pivot_columns")
    back = JSON3.read(JSON3.write(BMOPFTools.global_bound_to_dict(b)), Dict{String,Any})
    @test back["diagnostics"]["basis_pivot_tolerance"] == _GBL._GB_SMALL_PIVOT
    g = GB_GUROBI["radial3_vmax.json"]
    @test b.lower_bound <= g + max(GLOBAL_OPTIMALITY_GAP_ATOL, GLOBAL_OPTIMALITY_GAP_RTOL * abs(g))

    # A sound basis is not factorized again.
    ok = BMOPFTools.bound_opf_global_optimum(_gb_engine(_gb_case("radial3_vmax.json"); per_unit=true))
    @test !haskey(ok.diagnostics, "basis_pivot_tolerance")
    @test !haskey(ok.diagnostics, "small_pivot_columns")
end

@testset "Global bound: a small pivot that carries the rank is kept and reported" begin
    # Without z the rows x + y = 0 and x + (1 + ε) y = 0 have rank 2 only
    # through ε: the single feasible point is x = y = 0, so the optimum of
    # min x is 0. Refusing the ε pivot would lose a row, so the first basis
    # stays, the column is reported, and the bound remains valid.
    m = Model()
    @variable(m, x, base_name = "witness_x")
    @variable(m, -1 <= y <= 1, base_name = "witness_y")
    @constraint(m, x + y == 0)
    @constraint(m, x + (1 + GB_PIVOT_WITNESS_EPS) * y == 0)
    @objective(m, Min, x)
    snap = _gb_snap_at(m, [0.0, 0.0])
    part = _GBL._qcqp_partition(snap, _GBL._qcqp_box(snap))
    @test part.rank == 2
    @test part.pivot_tolerance === nothing
    @test snap.names[only(part.small_pivots).column] == "witness_y"
    r = _GBL._qcqp_lower_bound(snap; multipliers=:zero)
    @test r.status == :bounded
    @test r.lower_bound <= 0.0
    d = r.diagnostics["small_pivot_columns"]
    @test d["threshold"] == _GBL._GB_SMALL_PIVOT
    @test d["count"] == 1
    @test only(d["columns"])["variable"] == "witness_y"
    @test only(d["columns"])["pivot"] < _GBL._GB_SMALL_PIVOT
end

@testset "Global bound: independent rows of a basic block" begin
    # Columns that differ by 2⁻⁵⁰ in one entry are dependent to working
    # precision: one independent row. With an entry of 2 instead, two.
    A = SparseArrays.sparse([1.0 1.0; 1.0 1 + 2.0^-50])
    @test _GBL._gb_independent_rows(A, [1, 2]) == (1, [1])
    A = SparseArrays.sparse([1.0 1.0; 1.0 2.0])
    @test _GBL._gb_independent_rows(A, [1, 2]) == (2, [1, 2])
    # Only the listed columns count: the first row is zero on column 3.
    A = SparseArrays.sparse([1.0 1.0 0.0; 0.0 0.0 1.0])
    @test _GBL._gb_independent_rows(A, [3]) == (1, [2])
end

@testset "Global bound: sparse QR runs on one BLAS thread and restores the count" begin
    # Issue #730. Expected values are the thread counts themselves: one inside
    # the wrapper, the caller's count after it, also when the body throws.
    before = LinearAlgebra.BLAS.get_num_threads()
    try
        LinearAlgebra.BLAS.set_num_threads(2)
        outer = LinearAlgebra.BLAS.get_num_threads()
        @test _GBL._gb_one_blas_thread(() -> LinearAlgebra.BLAS.get_num_threads()) == 1
        @test LinearAlgebra.BLAS.get_num_threads() == outer
        @test_throws ErrorException _GBL._gb_one_blas_thread(() -> error("stop"))
        @test LinearAlgebra.BLAS.get_num_threads() == outer
        # The partition leaves the count as it found it.
        m = Model(); @variable(m, -1 <= x[1:3] <= 1); @constraint(m, x[1] + x[2] + x[3] == 0)
        @objective(m, Min, x[1])
        snap = _GBL._qcqp_snapshot(m)
        part = _GBL._qcqp_partition(snap, _GBL._qcqp_box(snap))
        @test part.rank == 1
        @test LinearAlgebra.BLAS.get_num_threads() == outer
    finally
        LinearAlgebra.BLAS.set_num_threads(before)
    end
end

# Largest row sum of |B⁻¹| D_s from a dense inverse: the quantity the sparse
# path's norm estimate targets, computed independently of the estimator.
_gb_exact_error_norm(B, s) = maximum(abs.(inv(Matrix(B))) * s)

@testset "Global bound: norm estimate of the sparse elimination error (#731)" begin
    # B = I + N + N² (N the lower shift): B⁻¹ = (I − N)(I + N³ + N⁶ + …), with
    # entries +1 at column distances 3k and −1 at 3k + 1. The last row has
    # ⌊(n−1)/3⌋ + 1 entries +1 and ⌊(n−2)/3⌋ + 1 entries −1, so
    # ‖|B⁻¹|𝟙‖∞ = 134 for n = 200 (closed form).
    n = 200
    B = SparseArrays.spdiagm(0 => ones(n), -1 => ones(n - 1), -2 => ones(n - 2))
    exact = (n - 1) ÷ 3 + (n - 2) ÷ 3 + 2
    @test exact == 134
    ee = _GBL._gb_sparse_error_estimate(B, LinearAlgebra.lu(B), ones(n))
    # The estimator returns a lower bound on the norm; u carries the factor.
    @test exact / _GBL._GB_NORM_ESTIMATE_FACTOR <= ee.estimate <= exact * (1 + ee.ratio)
    @test ee.u >= exact
    @test ee.ratio < _GBL._GB_SOLVE_ERROR_LIMIT

    # Two thirds of the entries of B⁻ᵀ𝟙 are zero up to rounding, and a
    # one-column estimator follows the sign rounding gives them: it returned
    # 1.23 for the norm 134 on Linux at n = 200 and on macOS at n = 201. The
    # block estimator must not depend on that, so neighboring orders, the
    # transpose (the first column of B⁻¹ has the same entries as its last
    # row, so the same closed form) and row and column permutations (which
    # permute |B⁻¹| and leave the norm unchanged) are all checked.
    prng = Random.MersenneTwister(734)
    for m in (199, 200, 201, 202)
        Bm = SparseArrays.spdiagm(0 => ones(m), -1 => ones(m - 1), -2 => ones(m - 2))
        ex = (m - 1) ÷ 3 + (m - 2) ÷ 3 + 2
        variants = Any[Bm, SparseArrays.sparse(Bm')]
        for _ in 1:3
            push!(variants, Bm[Random.randperm(prng, m), Random.randperm(prng, m)])
        end
        for V in variants
            ev = _GBL._gb_sparse_error_estimate(V, LinearAlgebra.lu(V), ones(m))
            @test ex / _GBL._GB_NORM_ESTIMATE_FACTOR <= ev.estimate <= ex * (1 + ev.ratio)
            @test ev.u >= ex
        end
    end

    # The comparison matrix of the same triangle is I − N − N²: its inverse
    # has the Fibonacci numbers down each column, so the bound it gives grows
    # like 1.618ⁿ while the norm above grows like 2n/3. F₂₀₀ > 10⁴¹.
    Mc = _GBL._comparison(B)
    grown = maximum(LinearAlgebra.LowerTriangular(Mc) \ ones(n))
    @test grown > 1e41

    # Random sparse blocks, diagonally dominant by construction: against the
    # dense inverse.
    rng = Random.MersenneTwister(731)
    for _ in 1:5
        m = 120
        R = SparseArrays.sprandn(rng, m, m, 0.05)
        Bm = R + SparseArrays.spdiagm(0 => 1 .+ vec(sum(abs, R; dims=2)))
        sv = 10.0 .^ (-6 .* rand(rng, m))
        ex = _gb_exact_error_norm(Bm, sv)
        em = _GBL._gb_sparse_error_estimate(Bm, LinearAlgebra.lu(Bm), sv)
        @test ex / _GBL._GB_NORM_ESTIMATE_FACTOR <= em.estimate <= ex * (1 + em.ratio)
        @test em.u >= ex
    end

    # The Hilbert matrix of order 13 has a 2-norm condition number above
    # 10¹⁷ (Todd 1954 gives the growth e^{3.5n}), beyond 1/eps: solves with
    # its factors do not survive a refinement step, and the estimate refuses.
    H = SparseArrays.sparse([1 / (i + j - 1) for i in 1:13, j in 1:13])
    FH = LinearAlgebra.lu(H; check=false)
    eh = _GBL._gb_sparse_error_estimate(H, FH, ones(13))
    @test eh.u === nothing
    @test !(eh.ratio < _GBL._GB_SOLVE_ERROR_LIMIT)
end

@testset "Global bound: a long elimination chain on the sparse path (#731)" begin
    # min Σ wᵢ zᵢ over −1 ≤ zᵢ ≤ 1 with xᵢ + xᵢ₋₁ + xᵢ₋₂ = zᵢ and free x: the
    # x block is the triangle I + N + N² of the previous test set, always
    # solvable for x, so the optimum is −Σ|wᵢ| (closed form). The model is
    # linear: with the solver's multipliers the bound is tight.
    n = 200
    w = [1 + (i % 7) / 7 for i in 1:n]
    m = Model()
    @variable(m, x[1:n]); @variable(m, -1 <= z[1:n] <= 1)
    @constraint(m, [i in 1:n], x[i] + (i > 1 ? x[i-1] : 0.0) + (i > 2 ? x[i-2] : 0.0) == z[i])
    @objective(m, Min, sum(w[i] * z[i] for i in 1:n))
    _gb_solve!(m)
    opt = -sum(abs, w)
    res = _gb_bound(m; dense_limit=0, full_space=:never)
    @test res.status == :bounded
    @test res.diagnostics["elimination"] == "sparse"
    @test res.diagnostics["solve_error_ratio"] < _GBL._GB_SOLVE_ERROR_LIMIT
    @test res.lower_bound <= opt
    # Ipopt's multipliers at SOLVER_TIGHT leave a complementarity residual;
    # the dense path, which has the componentwise proof, sets the reference.
    dn = _gb_bound(m)
    @test dn.diagnostics["elimination"] == "dense"
    @test dn.lower_bound <= opt
    @test abs(res.lower_bound - dn.lower_bound) <= GB_ROUNDING_MARGIN_RTOL * abs(opt)
end

@testset "Global bound: full-space stage, closed forms" begin
    # Convex QP with one affine equality: min Σ (xᵢ − i/4)² with Σ xᵢ = 1/2 on
    # [−1, 1]³. The targets sum to 3/2, so the projection onto the plane
    # moves each coordinate by −1/3 (inside the box): optimum 3·(1/3)² = 1/3.
    m = Model()
    @variable(m, -1 <= x[1:3] <= 1)
    @constraint(m, sum(x) == 0.5)
    @objective(m, Min, sum((x[i] - i / 4)^2 for i in 1:3))
    _gb_solve!(m)
    fs = _gb_bound(m; full_space=:always)
    @test fs.status == :bounded
    @test fs.diagnostics["elimination"] == "full_space"
    @test fs.diagnostics["full_space"]["status"] == "accepted"
    @test fs.diagnostics["full_space"]["kept_coordinates"] == 0
    # Nothing kept: the eigenvalue is 0 by convention, and the result says so.
    @test fs.min_reduced_eigenvalue == 0
    @test fs.diagnostics["min_reduced_eigenvalue_matrix"] == "none"
    att = fs.diagnostics["full_space"]["attempts"]
    @test length(att) == fs.diagnostics["full_space"]["weights_tried"] >= 1
    @test att[end]["outcome"] == "bound"
    # No kept coordinate: nothing of the kept block is charged (sentinels).
    kr = fs.diagnostics["full_space"]["kept_block_rounding"]
    @test kr["entrywise_bound"] == 0 && kr["residual_term_estimate"] == 0 && kr["residual_term_bound"] == 0
    @test _gb_tight(fs.lower_bound, 1 / 3)
    # Zero multipliers are valid: the penalty alone holds the equality.
    fz = _gb_bound(m; full_space=:always, multipliers=:zero)
    @test fz.status == :bounded && fz.dual_fallback
    @test fz.lower_bound <= 1 / 3

    # `:auto` takes the stage above `dense_limit` affine equalities, `:never`
    # does not, and the default leaves a small model on the basis path.
    @test _gb_bound(m; dense_limit=0).diagnostics["elimination"] == "full_space"
    @test _gb_bound(m; dense_limit=0, full_space=:never).diagnostics["elimination"] == "sparse"
    @test _gb_bound(m).diagnostics["elimination"] == "dense"
    @test !haskey(_gb_bound(m).diagnostics, "full_space")
    @test_throws ArgumentError _gb_bound(m; full_space=:sometimes)

    # The chain model of the sparse-path test set: the Lagrangian is affine,
    # so every zᵢ is a flat boxed coordinate on the affine set and all 200
    # are kept. Optimum −Σ|wᵢ| (closed form).
    n = 200
    w = [1 + (i % 7) / 7 for i in 1:n]
    mc = Model()
    @variable(mc, xc[1:n]); @variable(mc, -1 <= z[1:n] <= 1)
    @constraint(mc, [i in 1:n], xc[i] + (i > 1 ? xc[i-1] : 0.0) + (i > 2 ? xc[i-2] : 0.0) == z[i])
    @objective(mc, Min, sum(w[i] * z[i] for i in 1:n))
    _gb_solve!(mc)
    opt = -sum(abs, w)
    fc = _gb_bound(mc; full_space=:always)
    @test fc.diagnostics["elimination"] == "full_space"
    @test fc.diagnostics["full_space"]["kept_coordinates"] == n
    @test fc.lower_bound <= opt
    dn = _gb_bound(mc; full_space=:never)
    @test abs(fc.lower_bound - dn.lower_bound) <= GB_ROUNDING_MARGIN_RTOL * abs(opt)

    # min x s.t. x² = 1 from x = 1: the Lagrangian is concave (L″ = −1), so
    # the stage refuses and the basis path gives its closed-form bound −1.
    mw = Model()
    @variable(mw, xw, start = 1.0)
    @constraint(mw, xw^2 == 1)
    @objective(mw, Min, xw)
    _gb_solve!(mw)
    rw = _gb_bound(mw; full_space=:always, shift_factorizations=0)
    @test rw.status == :bounded
    @test rw.diagnostics["elimination"] == "dense"
    @test rw.diagnostics["full_space"]["status"] == "refused"
    @test rw.diagnostics["full_space"]["weights_tried"] == length(_GBL._GB_FS_WEIGHTS)
    @test _gb_tight(rw.lower_bound, -1.0)
end

@testset "Global bound: full-space stage, decoupled blocks (#809)" begin
    # T copies of: min w·z with a = z, a free, −1 ≤ z ≤ 1. The Lagrangian is
    # affine, so each z is kept and each a is its own component of the
    # factored block. Optimum −Σ|wₜ| (closed form). The kept block must split
    # into one group per copy, with the same bound as the basis path.
    T = 12
    w = [1 + (t % 5) / 5 for t in 1:T]
    opt = -sum(abs, w)
    m = Model()
    @variable(m, a[1:T]); @variable(m, -1 <= z[1:T] <= 1)
    @constraint(m, [t in 1:T], a[t] == z[t])
    @objective(m, Min, sum(w[t] * z[t] for t in 1:T))
    _gb_solve!(m)
    fs = _gb_bound(m; full_space=:always)
    d = fs.diagnostics["full_space"]
    @test fs.diagnostics["elimination"] == "full_space"
    @test d["kept_coordinates"] == T
    @test d["factored_components"] == T
    @test d["kept_groups"] == T && d["largest_kept_group"] == 1
    @test fs.lower_bound <= opt
    dn = _gb_bound(m; full_space=:never)
    @test abs(fs.lower_bound - dn.lower_bound) <= GB_ROUNDING_MARGIN_RTOL * abs(opt)

    # Linked copies: c[t] = z[t] + z[t+1] couples neighboring kept coordinates
    # through a component of its own, so a column of W spans up to three
    # components and all kept coordinates form one group. Same optimum.
    ml = Model()
    @variable(ml, al[1:T]); @variable(ml, cl[1:T-1]); @variable(ml, -1 <= zl[1:T] <= 1)
    @constraint(ml, [t in 1:T], al[t] == zl[t])
    @constraint(ml, [t in 1:T-1], cl[t] == zl[t] + zl[t+1])
    @objective(ml, Min, sum(w[t] * zl[t] for t in 1:T))
    _gb_solve!(ml)
    fl = _gb_bound(ml; full_space=:always)
    dl = fl.diagnostics["full_space"]
    @test fl.diagnostics["elimination"] == "full_space"
    @test dl["kept_coordinates"] == T
    @test dl["factored_components"] == 2T - 1
    @test dl["kept_groups"] == 1 && dl["largest_kept_group"] == T
    @test fl.lower_bound <= opt
    ln = _gb_bound(ml; full_space=:never)
    @test abs(fl.lower_bound - ln.lower_bound) <= GB_ROUNDING_MARGIN_RTOL * abs(opt)
end

@testset "Global bound: full-space stage, kept-set proposal" begin
    # Ks = [1 0 0; 0 1 1; 0 1 1]: the block on coordinates 2, 3 has
    # eigenvalues 2 and 0 (a flat direction). Keeping one of the two leaves a
    # positive definite block; coordinate 1 is never kept.
    Ks = SparseArrays.sparse([1.0 0 0; 0 1 1; 0 1 1])
    ks = _GBL._gb_fs_kept_set(Ks, [true, true, true], falses(3), _GBL._GB_FS_PIVOT)
    @test ks.factor !== nothing
    @test ks.negative == 0
    @test count(ks.C) == 1 && !ks.C[1]
    # With coordinates 2 and 3 unboxed neither can be kept, and coordinate 1
    # is not their neighbor: no positive definite block exists.
    ku = _GBL._gb_fs_kept_set(Ks, [true, false, false], falses(3), _GBL._GB_FS_PIVOT)
    @test ku.factor === nothing
    @test ku.flagged_unboxed >= 1
    # An unboxed coordinate is replaced by its boxed neighbor.
    kn = _GBL._gb_fs_kept_set(Ks, [true, true, false], falses(3), _GBL._GB_FS_PIVOT)
    @test kn.factor !== nothing
    @test kn.C == [false, true, false]
    # [1 2; 2 1] has eigenvalues 3 and −1: one negative pivot (1 − 4 = −3 or
    # its symmetric counterpart), and the proposal stops.
    kneg = _GBL._gb_fs_kept_set(SparseArrays.sparse([1.0 2; 2 1]), [true, true], falses(2),
                                _GBL._GB_FS_PIVOT)
    @test kneg.factor === nothing
    @test kneg.negative == 1
end

@testset "Global bound: kept-block kernels" begin
    # Small integers, so every product and sum is exact and `==` is the right
    # comparison; the expected values are dense matrix products.
    K = SparseArrays.sparse([2.0 0 -1; 0 3 0; 0 0 0; 4 0 5])
    F = SparseArrays.sparse([1.0 0 2; 0 0 0; 0 7 0; 1 0 1])   # pattern not nested in K's
    X = [1.0 -2; 3 4; -5 6]
    P = _GBL._gb_fs_pair(K, F)
    Yt = ones(2, 4); Zt = fill(2.0, 2, 4)
    _GBL._gb_fs_pair_mul!(Yt, Zt, P, permutedims(X))
    @test Yt == 1 .+ permutedims(Matrix(K) * X)
    @test Zt == 2 .+ permutedims(Matrix(F) * abs.(X))
    Yt = ones(2, 4)
    _GBL._gb_fs_mul!(Yt, K, permutedims(X))
    @test Yt == 1 .+ permutedims(Matrix(K) * X)
    @test _GBL._gb_fs_columns_t!(fill(9.0, 2, 4), K, 2:3) == permutedims(Matrix(K)[:, 2:3])
    # The inner loops skip bounds checks, so the sizes are checked before them.
    @test_throws DimensionMismatch _GBL._gb_fs_pair(K, F[:, 1:2])
    @test_throws DimensionMismatch _GBL._gb_fs_pair_mul!(ones(2, 3), ones(2, 4), P, permutedims(X))
    @test_throws DimensionMismatch _GBL._gb_fs_mul!(ones(2, 4), K, ones(2, 4))
end

@testset "Global bound: kept block formed by several workers" begin
    # min w·z with y = Σ zᵢ, y free: every zᵢ is flat once y is eliminated, and
    # all are coupled to the one factored component, so the kept block needs
    # several column blocks. Optimum −Σ|wᵢ|.
    n = 3 * _GBL._GB_FS_BLOCK + 8
    w = [1 + (i % 7) / 7 for i in 1:n]
    m = Model()
    @variable(m, y); @variable(m, -1 <= z[1:n] <= 1)
    @constraint(m, y == sum(z))
    @objective(m, Min, sum(w[i] * z[i] for i in 1:n))
    _gb_solve!(m)
    opt = -sum(abs, w)
    one = _gb_bound(m; full_space=:always)
    @test one.diagnostics["full_space"]["threads"] == 1
    @test one.diagnostics["full_space"]["factored_components"] == 1
    @test one.diagnostics["full_space"]["coupled_kept_coordinates"] > 3 * _GBL._GB_FS_BLOCK
    @test one.lower_bound <= opt
    @test opt - one.lower_bound <= GB_ROUNDING_MARGIN_RTOL * abs(opt)
    # The same bits for any number of workers: the blocks share no output.
    many = _gb_bound(m; full_space=:always, threads=4)
    @test many.diagnostics["full_space"]["threads"] == min(4, Threads.nthreads())
    @test many.lower_bound === one.lower_bound
    @test many.terms == one.terms
    # The workspace limit reduces the workers before it refuses the model:
    # room for the kept block (four k × k arrays) and one worker's arrays on
    # the n + 1 − k factored coordinates, not for two workers.
    k = one.diagnostics["full_space"]["kept_coordinates"]
    arrays = 8 * _GBL._GB_FS_BLOCK_ARRAYS * (n + 1 - k) * _GBL._GB_FS_BLOCK
    tight = _gb_bound(m; full_space=:always, threads=4,
                      max_workspace_bytes=8 * 4 * k^2 + 1.5 * arrays)
    @test tight.diagnostics["full_space"]["threads"] == 1
    @test tight.lower_bound === one.lower_bound

    ctx = _gb_engine(_gb_case("radial3_vmax.json"); per_unit=true)
    @test_throws ArgumentError BMOPFTools.bound_opf_global_optimum(ctx; threads=0)
    a = BMOPFTools.bound_opf_global_optimum(ctx; full_space=:always)
    b = BMOPFTools.bound_opf_global_optimum(ctx; full_space=:always, threads=2)
    @test a.lower_bound === b.lower_bound
end

# The full-space stage with the diagonal-shift route tried at any model size.
_gb_shifted(snap; kw...) = _GBL._gb_full_space_bound(snap, _GBL._qcqp_box(snap); shift_work=0.0, kw...)

@testset "Global bound: diagonal-shift route, closed forms" begin
    # min w·z with y = Σ zᵢ, y free, −1 ≤ z ≤ 1: the Lagrangian is affine, so
    # every curvature the bound needs must come from the shift. Optimum −Σ|wᵢ|.
    n = 40
    w = [(-1)^i * (1 + (i % 7) / 7) for i in 1:n]
    opt = -sum(abs, w)
    m = Model()
    @variable(m, y); @variable(m, -1 <= z[1:n] <= 1)
    @constraint(m, y == sum(z))
    @objective(m, Min, sum(w[i] * z[i] for i in 1:n))
    _gb_solve!(m)
    snap = _GBL._qcqp_snapshot(m)
    r = _gb_shifted(snap)
    d = r.diagnostics["full_space"]
    @test r.status == :bounded
    @test d["route"] == "diagonal_shift"
    @test d["shifted_coordinates"] > 0 && d["kept_coordinates"] == 0
    @test r.diagnostics["min_reduced_eigenvalue_matrix"] == "none"
    @test 0 < d["pivot_threshold"] <= _GBL._GB_FS_PIVOT
    @test r.lower_bound <= opt
    tol(rtol) = BMOPFTools._global_gap_tolerance(r.candidate_objective, r.lower_bound;
                                                 atol=_GBL._GB_OPEN_GAP_ATOL, rtol=rtol)
    @test r.candidate_objective - r.lower_bound <= tol(_GBL._GB_FS_ACCEPT_GAP_RTOL)

    # A zero gap tolerance rules the shift out: the kept block gives the bound.
    k = _gb_shifted(snap; gap_rtol=0.0, gap_atol=0.0)
    @test k.diagnostics["full_space"]["route"] == "kept_block"
    @test _gb_tight(k.lower_bound, opt)
    # A small model takes the kept block by default, with the same bound.
    kd = _gb_bound(m; full_space=:always)
    @test kd.diagnostics["full_space"]["route"] == "kept_block"
    @test kd.lower_bound === k.lower_bound

    # The work estimate: components of sizes 2 and 1, coupled to 2 and 1 of
    # the kept coordinates 4 and 5, so 2·2 + 1·1.
    K = SparseArrays.sparse([4.0 1 0 1 0; 1 4 0 0 1; 0 0 4 0 1; 1 0 0 4 0; 0 1 1 0 4])
    @test _GBL._gb_fs_work(K, K, (; U=[1, 2, 3], C=[false, false, false, true, true])) == 5

    # min z with y = z, −1 ≤ z ≤ 1, no multipliers. With a shift of 1 the
    # function is z − ½(1 − z²) = ½(z + 1)² − 1, whose minimum over all z is
    # −1, so the bound is −1 from any candidate. The gap tolerance is chosen
    # so that the smallest shift of the grid, 2·10⁻⁴ tol/ρ², is 1. This fixes
    # the sign and size of the shift's constant and gradient.
    ms = Model()
    @variable(ms, ys); @variable(ms, -1 <= zs <= 1)
    @constraint(ms, ys == zs)
    @objective(ms, Min, zs)
    _gb_solve!(ms)
    for z0 in (1.0, 0.5, -0.25, -1.0)
        radius = 1 + abs(z0)
        rs = _gb_shifted(_gb_snap_at(ms, [z0, z0]); multipliers=:zero,
                         gap_atol=radius^2 / 2e-4, gap_rtol=0.0)
        @test rs.diagnostics["full_space"]["route"] == "diagonal_shift"
        @test _gb_tight(rs.terms["lagrangian_bound"], -1.0)
        # ½·(z₀ + 1)(1 − z₀) is taken off at the candidate.
        @test rs.diagnostics["full_space"]["shift_cost"] ≈ (1 - z0^2) / 2 rtol=GB_ROUNDING_MARGIN_RTOL atol=GB_ROUNDING_MARGIN_RTOL
    end

    # x = 1 is feasible for x² = 1 and the Lagrangian is concave there. The
    # shift route must not turn the refusal into a bound above the optimum −1.
    mw = Model()
    @variable(mw, xw, start = 1.0)
    @constraint(mw, xw^2 == 1)
    @objective(mw, Min, xw)
    _gb_solve!(mw)
    rw = _gb_shifted(_GBL._qcqp_snapshot(mw); gap_atol=10.0)
    @test rw.status != :bounded || rw.lower_bound <= -1
end

@testset "Global bound: diagonal-shift route on engine cases and random models" begin
    # Against independent Gurobi bounds.
    for file in ("radial3_vmax.json", "fourwire2_vmax.json"), per_unit in (false, true)
        @testset "$file per_unit=$per_unit" begin
            r = _gb_shifted(_GBL._qcqp_snapshot(_gb_engine(_gb_case(file); per_unit).model))
            @test r.status == :bounded
            g = GB_GUROBI[file]
            tol = GLOBAL_OPTIMALITY_GAP_ATOL + _GBL._GB_FS_ACCEPT_GAP_RTOL * abs(g)
            @test g - tol <= r.lower_bound <= g + GLOBAL_OPTIMALITY_GAP_RTOL * abs(g)
        end
    end
    # Never above the exact objective of a feasible point, for arbitrary
    # candidates (also outside the box) and multipliers. A wide absolute gap
    # tolerance lets the route accept, and shift, far from an optimum.
    rng = Random.MersenneTwister(809)
    shifted = 0
    for _ in 1:200
        m, xs, lo, hi = _gb_random_qcqp(rng)
        s0 = _GBL._qcqp_snapshot(m)
        best = _gb_feasible_objective(s0, xs, lo, hi, rng)
        for anchor in (xs, [lo[i] + (1.4 * rand(rng) - 0.2) * (hi[i] - lo[i]) for i in eachindex(xs)]),
            mult in (:zero, 3 .* randn(rng, length(s0.rows))), gap_atol in (1e2, 1e6)
            r = _gb_shifted(_gb_snap_at(m, anchor); multipliers=mult, gap_atol)
            (r !== nothing && r.status == :bounded) || continue
            r.diagnostics["full_space"]["route"] == "diagonal_shift" || continue
            shifted += 1
            @test Rational{BigInt}(r.terms["lagrangian_bound"]) <= best
        end
    end
    @test shifted > 0
end

@testset "Global bound: optimized shifts, helpers" begin
    # Diagonal of the inverse from the Cholesky factor, against a dense inverse,
    # on a pattern with fill and a permutation.
    A = SparseArrays.sparse([4.0 1 0 0 1; 1 5 2 0 0; 0 2 6 1 0; 0 0 1 3 1; 1 0 0 1 7])
    F = LinearAlgebra.cholesky(LinearAlgebra.Symmetric(A))
    z = _GBL._gb_fs_inverse_diagonal(SparseArrays.sparse(F.L), F.p)
    @test z ≈ LinearAlgebra.diag(inv(Matrix(A))) rtol=GB_ROUNDING_MARGIN_RTOL
end

@testset "Global bound: optimized shifts, closed forms" begin
    # min −x² + y²/2 with y = x/2 + t, −1 ≤ x, t ≤ 1, from the stationary point
    # 0 with zero multipliers. On the box f ≥ −x² + y²/2 ≥ −1 + 0, attained
    # at x = 1, t = −1/2: optimum −1. The shift 2 on x alone gives
    # −x² − (1 − x²) + y²/2 ≥ −1, so the best shifted bound is the optimum.
    # The kept block charges the curvature twice over from here.
    m = Model()
    @variable(m, -1 <= x <= 1); @variable(m, -1 <= t <= 1); @variable(m, y)
    @constraint(m, y == x / 2 + t)
    @objective(m, Min, -x^2 + y^2 / 2)
    snap = _gb_snap_at(m, [0.0, 0.0, 0.0])
    opt = -1.0
    box = _GBL._qcqp_box(snap)
    stage(; kw...) = _GBL._gb_full_space_bound(snap, box; multipliers=:zero, kw...)
    r = stage()
    lag = r.terms["lagrangian_bound"]
    @test r.diagnostics["full_space"]["route"] == "optimized_shift"
    @test lag <= opt
    @test opt - lag <= GB_OPTIMIZED_SHIFT_RTOL
    @test r.diagnostics["full_space"]["shifted_coordinates"] >= 1
    # The same bits on a second run: the limit is a count, not a time.
    @test stage().terms["lagrangian_bound"] === lag
    # A limit of 0 switches the route off, and a small one is respected apart
    # from the few factorizations of the bound itself.
    off = stage(; shift_factorizations=0)
    @test all(a -> a["route"] != "optimized_shift", off.diagnostics["full_space"]["attempts"])
    few = stage(; shift_factorizations=20).diagnostics["full_space"]["attempts"][end]
    @test few["route"] == "optimized_shift" && few["factorizations"] <= 20 + 6

    # Multipliers of the affine equality: min z with y = z from zero
    # multipliers. The Lagrangian z + λ(y − z) is optimized over λ as well;
    # the optimum is −1.
    ms = Model()
    @variable(ms, ys); @variable(ms, -1 <= zs <= 1)
    @constraint(ms, ys == zs)
    @objective(ms, Min, zs - zs^2 / 4)
    ss = _gb_snap_at(ms, [0.5, 0.5])
    rs = _GBL._gb_full_space_bound(ss, _GBL._qcqp_box(ss); multipliers=:zero)
    @test rs.terms["lagrangian_bound"] <= -1.25
    @test -1.25 - rs.terms["lagrangian_bound"] <= GB_OPTIMIZED_SHIFT_RTOL * (rs.candidate_objective + 1.25)

    # The certificate alone, for a shift and a multiplier given by hand. With
    # y = z, objective z, shift 1 and multiplier λ on the scaled row y − z, the
    # function is z + λ(y − z) + ½σ(y − z)² − ½(1 − z²). With e = y − z it
    # splits into ½(z + 1)² − 1 and λe + ½σe², whose minima are −1 and −λ²/(2σ).
    mc = Model()
    @variable(mc, yc); @variable(mc, -1 <= zc <= 1)
    @constraint(mc, yc == zc)
    @objective(mc, Min, zc)
    for x0 in ([0.5, 0.5], [0.25, 0.75]), λ in (0.0, 3.0, -7.0)
        σ = 100.0
        g0 = σ * (x0[1] - x0[2])                # the penalty's gradient at x0
        spz(M) = SparseArrays.sparse(M)
        K = spz(σ * [1.0 -1; -1 1])
        zero2 = spz(zeros(2, 2))
        asm = (; K, Kabs=abs.(K), Kerr=zero2, g=[g0, 1 - g0], gerr=zeros(2))
        bx = (; lo=[-Inf, -1.0], hi=[Inf, 1.0])
        w = _GBL._gb_fs_shifted(asm, bx, x0, falses(2))
        At = spz(reshape([1.0, -1.0], 2, 1))
        eq = (; At, absAt=abs.(At), res=[x0[1] - x0[2]], reserr=[0.0])
        out = _GBL._gb_fs_shifted_bound(σ, w, [0.0, 1.0], _GBL._GB_FS_SHIFT_PIVOT; λ=[λ], eq)
        @test out.ok
        # q at x0 is the objective plus the penalty.
        lb = x0[2] + σ / 2 * (x0[1] - x0[2])^2 + out.c0 - out.c0err - out.eloss + out.kept_penalty
        exact = -1 - λ^2 / (2σ)
        @test lb <= exact
        @test exact - lb <= GB_ROUNDING_MARGIN_RTOL * abs(exact)
    end
    # A shift that leaves the Hessian indefinite is refused, not charged.
    K = SparseArrays.sparse([-1.0 0; 0 1])
    asm = (; K, Kabs=abs.(K), Kerr=0 * K, g=zeros(2), gerr=zeros(2))
    w = _GBL._gb_fs_shifted(asm, (; lo=[-1.0, -1], hi=[1.0, 1]), zeros(2), falses(2))
    @test !_GBL._gb_fs_shifted_bound(1.0, w, [0.5, 0.0], _GBL._GB_FS_SHIFT_PIVOT).ok
    @test _GBL._gb_fs_shifted_bound(1.0, w, [2.0, 0.0], _GBL._GB_FS_SHIFT_PIVOT).ok
    @test !_GBL._gb_fs_shifted_bound(1.0, w, [2.0, -0.1], _GBL._GB_FS_SHIFT_PIVOT).ok
end

@testset "Global bound: steps left out after the optimized shifts" begin
    # min −x² + y + z with y + z = 0 on [−1, 1]³: optimum −1, box bound −3. The
    # concave x is kept and needs a shift of 2, which no small shift reaches, so
    # the optimized shifts run before the kept block and, because they gain,
    # instead of it.
    m = Model()
    @variable(m, -1 <= x <= 1); @variable(m, -1 <= y <= 1); @variable(m, -1 <= z <= 1)
    @constraint(m, y + z == 0)
    @objective(m, Min, -x^2 + y + z)
    snap = _gb_snap_at(m, [0.0, 0.0, 0.0])
    routes(r) = [a["route"] for a in r.diagnostics["full_space"]["attempts"]]
    r = _gb_shifted(snap; multipliers=:zero)
    fs = r.diagnostics["full_space"]
    @test fs["route"] == "optimized_shift"
    @test fs["weights_skipped"] >= 1
    @test !("kept_block" in routes(r))
    @test -1 - GB_OPTIMIZED_SHIFT_RTOL <= r.terms["lagrangian_bound"] <= -1
    # A smaller gap tolerance, or no optimized shifts, asks for the kept block.
    for kw in ((gap_rtol=1e-6,), (shift_factorizations=0,))
        k = _gb_shifted(snap; multipliers=:zero, kw...)
        @test !haskey(k.diagnostics["full_space"], "weights_skipped")
        @test "kept_block" in routes(k)
    end

    # Without y + z in the objective its box bound −1 is the optimum, so the
    # optimized shifts cannot gain and the kept block runs after them.
    @objective(m, Min, -x^2)
    rb = _gb_shifted(_gb_snap_at(m, [0.0, 0.0, 0.0]); multipliers=:zero)
    @test !haskey(rb.diagnostics["full_space"], "weights_skipped")
    @test findfirst(==("optimized_shift"), routes(rb)) < findlast(==("kept_block"), routes(rb))
    @test rb.lower_bound == -1

    # The basis elimination: left out on a model above `dense_limit`, where its
    # own bound is the lower one, and run at or below it.
    net = _gb_case("radial3_vmax.json")
    for c in values(net["generator"]); haskey(c, "cost") && (c["cost"] = -1 .* c["cost"]); end
    s = _GBL._qcqp_snapshot(_gb_engine(net; per_unit=true))
    bound(sn; kw...) = _GBL._qcqp_lower_bound(sn; kw...)
    large = bound(s; full_space=:always, dense_limit=0)
    small = bound(s; full_space=:always)
    @test large.diagnostics["full_space"]["basis_path"] == "skipped"
    @test small.diagnostics["full_space"]["basis_path"] != "skipped"
    @test large.lower_bound === small.lower_bound
    @test bound(s; full_space=:never).lower_bound <= large.lower_bound
    # It still runs for a candidate that violates a row.
    off = _GBL._qcqp_lower_bound(_gb_snap_at(m, [0.0, 0.0, 0.1]);
                                 multipliers=:zero, full_space=:always, dense_limit=0)
    @test get(off.diagnostics["full_space"], "basis_path", "") != "skipped"
end

@testset "Global bound: optimized shifts on engine cases and random models" begin
    # Negated generator costs leave radial3_vmax a gap from negative curvature.
    # The bound may only rise, and stays below the solved candidate.
    net = _gb_case("radial3_vmax.json")
    for c in values(net["generator"]); haskey(c, "cost") && (c["cost"] = -1 .* c["cost"]); end
    ctx = _gb_engine(net; per_unit=true)
    bn = BMOPFTools.bound_opf_global_optimum(ctx; full_space=:always, shift_factorizations=0)
    bo = BMOPFTools.bound_opf_global_optimum(ctx; full_space=:always)
    @test bo.diagnostics["full_space"]["route"] == "optimized_shift"
    @test bn.lower_bound < bo.lower_bound <= bo.candidate_objective
    @test_throws ArgumentError BMOPFTools.bound_opf_global_optimum(ctx; shift_factorizations=-1)

    # Never above the exact objective of a feasible point, for arbitrary
    # candidates and multipliers.
    rng = Random.MersenneTwister(1009)
    optimized = 0
    for _ in 1:150
        mr, xs, lo, hi = _gb_random_qcqp(rng)
        s0 = _GBL._qcqp_snapshot(mr)
        best = _gb_feasible_objective(s0, xs, lo, hi, rng)
        for anchor in (xs, [lo[i] + rand(rng) * (hi[i] - lo[i]) for i in eachindex(xs)]),
            mult in (:zero, 3 .* randn(rng, length(s0.rows)))
            s1 = _gb_snap_at(mr, anchor)
            r = _GBL._gb_full_space_bound(s1, _GBL._qcqp_box(s1); multipliers=mult)
            (r !== nothing && r.status == :bounded) || continue
            r.diagnostics["full_space"]["route"] == "optimized_shift" || continue
            optimized += 1
            @test Rational{BigInt}(r.terms["lagrangian_bound"]) <= best
        end
    end
    @test optimized > 0
end

@testset "Global bound: full-space stage on engine cases and random models" begin
    # Against the independent Gurobi bounds, as for the basis path.
    for file in ("radial3_vmax.json", "fourwire2_vmax.json"), per_unit in (false, true)
        @testset "$file per_unit=$per_unit" begin
            ctx = _gb_engine(_gb_case(file); per_unit)
            b = BMOPFTools.bound_opf_global_optimum(ctx; full_space=:always)
            @test b.status == :bounded
            @test b.diagnostics["elimination"] == "full_space"
            g = GB_GUROBI[file]
            tol = max(GLOBAL_OPTIMALITY_GAP_ATOL, GLOBAL_OPTIMALITY_GAP_RTOL * abs(g))
            @test g - tol <= b.lower_bound <= g + tol
        end
    end
    # Never above the exact objective of a point feasible by construction,
    # for arbitrary candidates and multipliers. Where the stage refuses, the
    # basis path answers; both are counted.
    rng = Random.MersenneTwister(731)
    accepted = 0
    for _ in 1:200
        m, xs, lo, hi = _gb_random_qcqp(rng)
        s0 = _GBL._qcqp_snapshot(m)
        best = _gb_feasible_objective(s0, xs, lo, hi, rng)
        for anchor in (xs, [lo[i] + rand(rng) * (hi[i] - lo[i]) for i in eachindex(xs)]),
            mult in (:zero, 3 .* randn(rng, length(s0.rows)))
            r = _GBL._qcqp_lower_bound(_gb_snap_at(m, anchor); multipliers=mult, full_space=:always)
            r.status == :bounded || continue
            @test Rational{BigInt}(r.lower_bound) <= best
            # The stage costs at most its acceptance gap: the bound is either
            # within that gap of the candidate, or not below the basis path's.
            rn = _GBL._qcqp_lower_bound(_gb_snap_at(m, anchor); multipliers=mult, full_space=:never)
            if rn.status == :bounded
                c = r.candidate_objective
                @test r.lower_bound >= min(rn.lower_bound, c - _GBL._GB_FS_ACCEPT_GAP_RTOL * abs(c))
            end
            if r.diagnostics["elimination"] == "full_space"
                accepted += 1
                @test Rational{BigInt}(r.terms["lagrangian_bound"]) <= best
            end
        end
    end
    @test accepted > 0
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
    # The objective's box bound is still returned, with the warning.
    b = BMOPFTools.bound_opf_global_optimum(ctx; max_basic_size=1)
    @test b.status == :bounded
    @test b.diagnostics["bound_source"] == "objective_box"
    @test "W.GLOBAL.BASIS_UNVERIFIED" in codes(b)
    @test b.lower_bound <= bs.lower_bound

    # The sparse path (forced by dense_limit=1) is valid and, with its
    # norm-wise error bound, no tighter than the dense componentwise one;
    # both meet the Gurobi bound within tolerance here.
    sp = BMOPFTools.bound_opf_global_optimum(ctx; dense_limit=1, full_space=:never)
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
    # The Lagrangian refuses; the finite box bound is returned and is valid.
    b = BMOPFTools.bound_opf_global_optimum(ctx; multipliers=yo)
    @test b.status == :bounded
    @test b.diagnostics["bound_source"] == "objective_box"
    @test "W.GLOBAL.BOUND_NOT_FINITE" in codes(b)
    @test b.lower_bound <= g + tol

    # Finalized but never solved: no candidate.
    ctx2 = build_opf_model(net; optimizer=Ipopt.Optimizer)
    enforce_kcl!(ctx2)
    # Finalized but never solved: no candidate, so no Lagrangian bound and
    # no gap; the box bound alone is valid.
    b = BMOPFTools.bound_opf_global_optimum(ctx2)
    @test b.status == :bounded
    @test "W.GLOBAL.NO_CANDIDATE" in codes(b)
    @test b.candidate_objective === nothing && b.candidate_gap === nothing
    @test b.lower_bound <= g + tol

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
    @test b.diagnostics["min_reduced_eigenvalue_matrix"] == "reduced_hessian"
    @test !isempty(b.diagnostics["negative_curvature_direction"])
    @test b.lower_bound <= g + tol
    @test b.lower_bound <= b.candidate_objective
end

@testset "Global bound: gap from complementarity" begin
    # min (x−2)² + (y−2)² s.t. x + y ≤ 2 (active: x = y = 1, f = 2, multiplier
    # −2) and x − y ≤ 5 (inactive, slack 5), on the box [−10, 10]². With the
    # solver's multiplier on the active row and −t on the inactive one, by hand:
    # complementarity f(x̂) − L(x̂) = 5t; L is minimized at x = 1 − t/2,
    # y = 1 + t/2 (inside the box, Hessian 2I), so LB = 2 − 5t − t²/2 and the
    # gap 5t + t²/2 is complementarity for a share 1/(1 + t/10). The open-gap
    # threshold is 10⁻⁴·|f| = 2·10⁻⁴: t = 10⁻⁵ (gap 5·10⁻⁵) stays below it,
    # t = 10⁻⁴ (gap ≈ 5·10⁻⁴) lies above. At t = 20 the box bound 0 exceeds the
    # Lagrangian bound −298, and the decomposition does not describe it.
    m = Model()
    @variable(m, -10 <= x <= 10)
    @variable(m, -10 <= y <= 10)
    @constraint(m, x + y <= 2)
    c2 = @constraint(m, x - y <= 5)
    @objective(m, Min, (x - 2)^2 + (y - 2)^2)
    _gb_solve!(m)
    snap = _GBL._qcqp_snapshot(m)
    function at(t)
        ys = [r.ref == c2 ? -t : something(r.dual, 0.0) for r in snap.rows]
        r = _GBL._qcqp_lower_bound(snap; multipliers=ys)
        return r, _GBL._gb_complementarity_finding(r.terms, r.candidate_objective, r.diagnostics)
    end
    for t in (0.0, 1e-5)
        r, f = at(t)
        @test _gb_tight(r.lower_bound, 2 - 5t - t^2 / 2)
        @test f === nothing
    end
    for t in (1e-4, 0.1)
        r, f = at(t)
        @test _gb_tight(r.lower_bound, 2 - 5t - t^2 / 2)
        @test f !== nothing && f.code == "I.GLOBAL.GAP_FROM_COMPLEMENTARITY"
        @test f.severity == BMOPFTools.INFO
        @test f.detail["lagrangian_gap"] ≈ 5t + t^2 / 2 rtol=GB_ROUNDING_MARGIN_RTOL / t
        @test f.detail["complementarity"] ≈ 5t rtol=GB_ROUNDING_MARGIN_RTOL / t
        @test f.detail["share"] ≈ 1 / (1 + t / 10) rtol=GB_ROUNDING_MARGIN_RTOL / t
    end
    r, f = at(20.0)
    @test r.diagnostics["bound_source"] == "objective_box"
    @test f === nothing

    # The threshold is the keyword `gap_rtol`: at t = 10⁻⁵ the relative gap is
    # 2.5·10⁻⁵, open against 10⁻⁵ and closed against the default 10⁻⁴; the
    # detail records the value used.
    r = _GBL._qcqp_lower_bound(snap; multipliers=[r.ref == c2 ? -1e-5 : something(r.dual, 0.0)
                                                  for r in snap.rows])
    f = _GBL._gb_complementarity_finding(r.terms, r.candidate_objective, r.diagnostics;
                                         gap_rtol=1e-5)
    @test f !== nothing && f.detail["gap_rtol"] == 1e-5
    @test _GBL._gb_complementarity_finding(r.terms, r.candidate_objective, r.diagnostics) === nothing

    # A residual on a dualized equality counts as complementarity too:
    # min (x − 1/2)² s.t. x² = 1 from x = 1 has f = 1/4 and the multiplier 1/2
    # on the row (2(x − 1/2) = 2yx), and L = x²/2 − x + 3/4 is convex with
    # minimum 1/4 at x = 1. (The row boxes x to [−1, 1], where the objective
    # alone goes down to 0, so the Lagrangian bound is the one returned.) At a
    # candidate x̂ = 1 + δ, which misses the equality by 2δ + δ², by hand:
    # f(x̂) = (1/2 + δ)², gap δ + δ², complementarity f(x̂) − L(x̂) =
    # (x̂² − 1)/2 = δ + δ²/2, share (1 + δ/2)/(1 + δ). No limit is inactive
    # here: the whole term is the equality's residual.
    m = Model()
    @variable(m, -10 <= x <= 10, start=1.0)
    ceq = @constraint(m, x^2 == 1)
    @objective(m, Min, (x - 0.5)^2)
    _gb_solve!(m)
    snap = _GBL._qcqp_snapshot(m)
    δ = 2.0^-10
    snap.primal[_gb_idx(snap, x)] = 1 + δ
    for (i, rw) in enumerate(snap.rows)        # row values follow the candidate
        snap.rows[i] = typeof(rw)(rw.id, rw.kind, rw.ref, rw.component, rw.lo, rw.hi,
                                  rw.poly, nothing, rw.dual)
    end
    r = _GBL._qcqp_lower_bound(snap; multipliers=[rw.ref == ceq ? 0.5 : 0.0 for rw in snap.rows])
    @test r.diagnostics["bound_source"] == "lagrangian"
    @test _gb_tight(r.lower_bound, 0.25)
    f = _GBL._gb_complementarity_finding(r.terms, r.candidate_objective, r.diagnostics)
    @test f !== nothing && f.code == "I.GLOBAL.GAP_FROM_COMPLEMENTARITY"
    @test f.detail["lagrangian_gap"] ≈ δ + δ^2 rtol=GB_ROUNDING_MARGIN_RTOL / δ
    @test f.detail["complementarity"] ≈ δ + δ^2 / 2 rtol=GB_ROUNDING_MARGIN_RTOL / δ
    @test f.detail["share"] ≈ (1 + δ / 2) / (1 + δ) rtol=GB_ROUNDING_MARGIN_RTOL / δ

    # Curvature, not complementarity: min x s.t. x² = 1 from x = 1 has gap 2
    # and zero complementarity.
    m = Model()
    @variable(m, x, start=1.0)
    @constraint(m, x^2 == 1)
    @objective(m, Min, x)
    _gb_solve!(m)
    r = _gb_bound(m)
    @test _GBL._gb_complementarity_finding(r.terms, r.candidate_objective, r.diagnostics) === nothing

    # On the public API: Ipopt's `mu_target` stops the barrier at a point that
    # is stationary but whose inequality multipliers keep complementarity of
    # about `mu_target` per row, a controlled version of a loose solve. The
    # same case solved tightly gets no such finding. Both per-unit engine
    # cases, which have no negative curvature.
    codes(b) = Set(f.code for f in b.findings)
    for file in ("radial3_vmax.json", "fourwire2_vmax.json")
        ctx = _gb_engine(_gb_case(file); per_unit=true)
        @test !("I.GLOBAL.GAP_FROM_COMPLEMENTARITY" in codes(BMOPFTools.bound_opf_global_optimum(ctx)))
        loose = build_opf_model(_gb_case(file); optimizer=Ipopt.Optimizer, per_unit=true)
        for (k, v) in (SOLVER_TIGHT..., "mu_target" => 1e-3)
            set_attribute(opf_model(loose), k, v)
        end
        optimize_opf!(loose)
        b = BMOPFTools.bound_opf_global_optimum(loose)
        @test b.status == :bounded
        @test "I.GLOBAL.GAP_FROM_COMPLEMENTARITY" in codes(b)
        @test !("I.GLOBAL.NEGATIVE_CURVATURE" in codes(b))
        f = only(filter(f -> f.code == "I.GLOBAL.GAP_FROM_COMPLEMENTARITY", b.findings))
        @test f.detail["share"] >= _GBL._GB_COMPLEMENTARITY_SHARE
        @test b.candidate_gap_relative > _GBL._GB_OPEN_GAP_RTOL
        # The verified path reports it as well, and so does a call that tries
        # the penalty route first; a threshold above the gap silences it.
        bv = BMOPFTools.bound_opf_global_optimum(loose; method=:verified)
        @test bv.status == :bounded && "I.GLOBAL.GAP_FROM_COMPLEMENTARITY" in codes(bv)
        bf = BMOPFTools.bound_opf_global_optimum(loose; full_space=:always)
        @test haskey(bf.diagnostics, "full_space")       # the route was tried
        @test "I.GLOBAL.GAP_FROM_COMPLEMENTARITY" in codes(bf)
        quiet = BMOPFTools.bound_opf_global_optimum(loose; gap_rtol=2 * b.candidate_gap_relative)
        @test !("I.GLOBAL.GAP_FROM_COMPLEMENTARITY" in codes(quiet))
        @test_throws ArgumentError BMOPFTools.bound_opf_global_optimum(loose; gap_rtol=-1.0)
        # Serialized with the rest of the result.
        d = BMOPFTools.global_bound_to_dict(b)
        @test "I.GLOBAL.GAP_FROM_COMPLEMENTARITY" in [x["code"] for x in d["findings"]]
    end
end

# Codes and result of each route on one snapshot: the finding is judged on the
# internal result, so that multipliers and candidate are the test's own. The
# absolute part of the gap tolerance is zero here: these cases scale the prices
# down to 2⁻¹⁷ and check that the relative rule does not notice. The absolute
# part is tested at the end of this file.
_gb_curvature(r; kw...) = _GBL._gb_negative_curvature_finding(r; gap_atol=0.0, kw...)
_gb_routes(snap, ys) = (
    never = _GBL._qcqp_lower_bound(snap; multipliers=ys, full_space=:never),
    always = _GBL._qcqp_lower_bound(snap; multipliers=ys, full_space=:always,
                                     shift_factorizations=0),
    verified = _GBL._qcqp_verified_lower_bound(snap; box=_GBL._qcqp_box(snap; exact=true),
                                               multipliers=ys))

@testset "Global bound: the negative-curvature finding has no units (#892)" begin
    # min c·x + c·y² s.t. x² = 1 from x = 1, y = 0, with y in [−1, 1], written
    # in the coordinate u = x/s. By hand, for the multiplier c/2 on the row
    # x² = 1 (stationarity: c = 2(c/2)x): L = c·x − (c/2)(x² − 1) + c·y²; its
    # curvature in x is −c, the box |x| ≤ 1 gives the radius 2, so the
    # curvature costs ½·c·2² = 2c. The candidate's objective is c, the
    # Lagrangian bound −c, the gap 2c: the share is 1 for every s and c. In u
    # the eigenvalue is −c·s² and the radius 2/s. y² gives the penalty route a
    # coordinate to factor, so that it keeps x and does not refuse. In the
    # last model u is scaled and y is not, as with separate voltage and
    # current bases.
    function model(s, c)
        m = Model()
        @variable(m, u)
        @variable(m, -1 <= y <= 1)
        row = @constraint(m, s^2 * u^2 == 1)
        @objective(m, Min, c * s * u + c * y^2)
        snap = _gb_snap_at(m, [1 / s, 0.0])
        return snap, [r.ref == row ? c / 2 : 0.0 for r in snap.rows]
    end
    # The verified bound is that of a proved shift, proposed above |λ_min| by
    # 1e-12·max(1, ‖M‖) in coordinates divided by their radius up to a factor 2,
    # where the eigenvalue is at most 4c: at most ½·4 times that on the gap.
    shift_margin(c) = 2e-12 * max(1, 4c)
    for s in (2.0^-10, 1.0, 2.0^10), c in (2.0^-17, 1.0, 2.0^17)
        snap, ys = model(s, c)
        # The penalty route is called directly: the bounds are equal, and the
        # estimate would return the basis route's.
        routes = merge(_gb_routes(snap, ys), (always = _GBL._gb_full_space_bound(
            snap, _GBL._qcqp_box(snap); multipliers=ys),))
        for (route, r) in pairs(routes)
            @test r.status == :bounded
            f = _gb_curvature(r)
            @test f !== nothing && f.code == "I.GLOBAL.NEGATIVE_CURVATURE"
            f === nothing && continue
            rtol = GB_ROUNDING_MARGIN_RTOL
            atol = route == :verified ? shift_margin(c) : 0.0
            @test f.severity == BMOPFTools.INFO
            @test f.detail["min_reduced_eigenvalue"] ≈ -c * s^2 rtol=rtol
            @test f.detail["curvature_payment"] ≈ 2c rtol=rtol
            @test f.detail["lagrangian_gap"] ≈ 2c rtol=rtol atol=atol
            @test f.detail["share"] ≈ 1 rtol=rtol atol=atol/c
            @test f.detail["negative_blocks"] == 1
            @test f.detail["largest_block"]["eigenvalue"] ≈ -c * s^2 rtol=rtol
            @test f.detail["largest_block"]["radius"] ≈ 2 / s rtol=rtol
            @test f.detail["largest_block"]["payment"] ≈ 2c rtol=rtol
            @test f.detail["largest_block"]["coordinates"] == "model"
            # The value names its matrix.
            @test r.diagnostics["min_reduced_eigenvalue_matrix"] ==
                  f.detail["matrix"] == (route == :always ? "kept_block" : "reduced_hessian")
        end
    end

    # The threshold, gap_rtol·max(|f(x̂)|, gap) with gap_rtol = 10⁻⁴, against
    # the cost 2c. A constant K in the objective and a row z ≤ 1 on a boxed z in
    # [−1, 1] with the multiplier −ct at z = 0 change the other two amounts: the
    # row adds t(z − 1) to L/c, by hand complementarity t and gradient price t,
    # so f(x̂) = c(1 + K) and the gap is c(2 + 2t).
    #   gap:        10⁻⁴(2 + 2t) = 1.6 < 2 at t = 2¹³, 3.3 > 2 at t = 2¹⁴;
    #   objective:  10⁻⁴(1 + K) = 1.6 < 2 at K = 2¹⁴, 3.3 > 2 at K = 2¹⁵;
    #   K = −1 makes the objective zero, where only the gap gives a scale.
    for (t, K, fires) in ((2.0^13, 0.0, true), (2.0^14, 0.0, false), (0.0, 2.0^14, true),
                          (0.0, 2.0^15, false), (0.0, -1.0, true)), c in (2.0^-17, 1.0)
        m = Model()
        @variable(m, x)
        @variable(m, -1 <= z <= 1)
        row = @constraint(m, x^2 == 1)
        lim = @constraint(m, 1.0 * z <= 1)
        @objective(m, Min, c * x + c * K)
        snap = _gb_snap_at(m, [1.0, 0.0])
        ys = [r.ref == row ? c / 2 : r.ref == lim ? -c * t : 0.0 for r in snap.rows]
        r = _GBL._qcqp_lower_bound(snap; multipliers=ys)
        @test r.candidate_objective == c * (1 + K)
        @test r.candidate_objective - r.terms["lagrangian_bound"] ≈ (2 + 2t) * c rtol=GB_ROUNDING_MARGIN_RTOL
        f = _gb_curvature(r)
        @test (f !== nothing) == fires
        f === nothing || @test f.detail["share"] ≈ 1 / (1 + t) rtol=GB_ROUNDING_MARGIN_RTOL
        # A stricter threshold reports it, and the detail records the one used.
        f = _gb_curvature(r; gap_rtol=1e-5)
        @test f !== nothing && f.detail["gap_rtol"] == 1e-5
    end
end

@testset "Global bound: what the negative-curvature finding does not bill (#892)" begin
    at(m, x; ys=:zero) = _gb_routes(_gb_snap_at(m, x), ys)
    # The gradient. min x − εx² on [−1, 1] from x = 0 with ε = 1e-10: the gap is
    # 1 + ε, the curvature costs ½·2ε·1² = ε, the rest is the gradient.
    ε = 1e-10
    m = Model()
    @variable(m, -1 <= x <= 1)
    @objective(m, Min, x - ε * x^2)
    for r in at(m, [0.0])
        @test r.min_reduced_eigenvalue ≈ -2ε rtol=GB_ROUNDING_MARGIN_RTOL
        @test _gb_curvature(r) === nothing
        f = _gb_curvature(r; gap_rtol=ε / 10)
        @test f !== nothing
        f === nothing || @test f.detail["curvature_payment"] ≈ ε rtol=GB_ROUNDING_MARGIN_RTOL
    end
    # min −x² on [−1, 1] from x = 1: eigenvalue −2, radius 2, cost 4 on every
    # route, with a gradient. The objective's box bound −1 is the optimum and is
    # returned, and the message says so.
    m = Model()
    @variable(m, -1 <= x <= 1)
    @objective(m, Min, -x^2)
    for r in at(m, [1.0])
        f = _gb_curvature(r)
        @test r.lower_bound == -1
        @test f !== nothing
        f === nothing && continue
        @test f.detail["curvature_payment"] ≈ 4 rtol=GB_ROUNDING_MARGIN_RTOL
        @test r.diagnostics["bound_source"] == "objective_box"
        @test occursin("over the box", f.message)
    end
    # A candidate outside its limits: min x + w, x² = 1, 0 ≤ w ≤ 10 at x = 1.
    # L = x − ½(x² − 1) + w − w with the multiplier 1 on w ≥ 0, so the Lagrangian
    # bound is −1 and the curvature costs 2. At w = −2.5 the objective −1.5 lies
    # below the bound: the gap is −0.5, which curvature does not explain.
    m = Model()
    @variable(m, x)
    @variable(m, w)
    row = @constraint(m, x^2 == 1)
    floor = @constraint(m, 1.0 * w >= 0)
    @constraint(m, 1.0 * w <= 10)
    @objective(m, Min, x + w)
    for (w0, fires) in ((0.0, true), (-2.5, false))
        snap = _gb_snap_at(m, [1.0, w0])
        ys = [r.ref == row ? 0.5 : r.ref == floor ? 1.0 : 0.0 for r in snap.rows]
        for r in _gb_routes(snap, ys)
            @test r.terms["lagrangian_bound"] ≈ -1 rtol=GB_ROUNDING_MARGIN_RTOL
            @test (_gb_curvature(r) !== nothing) == fires
        end
    end
    # Coordinates of different scale in one block: −p² + ½pq + q² with p = u and
    # q = bv, both in [−1, 1]. The negative curvature is the same for every b,
    # but in u and v it is lost in the rounding of b² beyond b = 2²². In p and q
    # the Hessian [−2 ½; ½ 2] has the eigenvalue −√4.25 and the radius √2: cost
    # √4.25. In u and v the cost falls with b towards ½(2 + ¼/2)·1² = 17/16. The
    # constant puts the threshold at 1, so that a cost understated for some b
    # changes the finding.
    for e in (0, 10, 20, 22, 24, 26, 27, 28, 29, 30)
        b = 2.0^e
        m = Model()
        @variable(m, -1 <= u <= 1)
        @variable(m, -1 / b <= v <= 1 / b)
        @objective(m, Min, -u^2 + 0.5 * b * u * v + b^2 * v^2 + 1e4)
        for r in at(m, [0.0, 0.0])
            f = _gb_curvature(r)
            @test f !== nothing
            f === nothing && continue
            @test 17 / 16 * (1 - GB_ROUNDING_MARGIN_RTOL) <= f.detail["curvature_payment"]
            @test f.detail["curvature_payment"] <= sqrt(4.25) * (1 + GB_ROUNDING_MARGIN_RTOL)
            # The reported eigenvalue is the one that shows the curvature.
            big = f.detail["largest_block"]
            @test big["eigenvalue"] < 0
            big["coordinates"] == "model" ||
                @test big["eigenvalue"] ≈ -sqrt(4.25) rtol=GB_ROUNDING_MARGIN_RTOL
        end
    end
    # The reverse: −p² + ½pv + Cv² with p = au, a² = C = 2⁵⁰. In u and v the
    # eigenvalue −2C is plain, in p and v it is lost in the rounding of C. The
    # verified path pays for the second scaling, so it must bill that one.
    a = 2.0^25
    m = Model()
    @variable(m, -1 / a <= u <= 1 / a)
    @variable(m, -1 <= v <= 1)
    @objective(m, Min, -(a * u)^2 + 0.5 * a * u * v + a^2 * v^2)
    for r in at(m, [0.0, 0.0])
        f = _gb_curvature(r)
        @test f !== nothing
        f === nothing && continue
        @test 1 <= f.detail["curvature_payment"] <= f.detail["lagrangian_gap"]
        @test f.detail["largest_block"]["coordinates"] == "model"
    end
end

@testset "Global bound: no negative-curvature finding on convex models (#892)" begin
    # min xᵀ(BᵀB)x + aᵀx with integer B of fewer rows than columns, so the
    # Hessian is positive semidefinite and singular by construction and any
    # negative computed eigenvalue is rounding. Coordinates are scaled by
    # powers of two (exact), jointly and one by one, and so is the objective.
    # The gap is open here (zero multipliers, arbitrary candidate).
    rng = Random.MersenneTwister(892)
    negative = 0
    for _ in 1:40
        n = rand(rng, 3:6)
        B = rand(rng, -3:3, n - 2, n)
        a = rand(rng, -3:3, n)
        x0 = rand(rng, -4:4, n) ./ 4
        e0 = rand(rng, -20:20)
        for e in (fill(e0, n), rand(rng, -10:10, n)), c in (2.0^-17, 1.0, 2.0^17)
            s = 2.0 .^ e
            m = Model()
            @variable(m, -1 / s[i] <= u[i=1:n] <= 1 / s[i])
            y = B * (s .* u)
            @objective(m, Min, c * (sum(y[i]^2 for i in 1:n-2) + sum(a[i] * s[i] * u[i] for i in 1:n)))
            snap = _gb_snap_at(m, x0 ./ s)
            for r in _gb_routes(snap, :zero)
                r.status == :bounded || continue
                r.min_reduced_eigenvalue === nothing && continue
                negative += r.min_reduced_eigenvalue < 0
                # With a threshold of zero the method's allowance is reported,
                # but as an allowance, and nothing is billed as curvature.
                f = _gb_curvature(r; gap_rtol=0.0)
                @test f === nothing ||
                      (f.detail["cause"] == "allowance" && f.detail["curvature_payment"] == 0)
            end
        end
    end
    @test negative > 0          # the rounding test had something to reject
end

@testset "Global bound: findings do not depend on units or prices (#892)" begin
    codes(b) = sort([f["code"] for f in b["findings"]])
    # radial3_vmax as published is convex at the optimum (its bound meets
    # Gurobi's); with the generator costs negated it has a 76 % gap from
    # negative curvature. fourwire2_vmax closes with either sign, which shows
    # that its Lagrangian has none to report.
    for (file, sign, expected) in (("radial3_vmax.json", 1, String[]),
                                   ("radial3_vmax.json", -1, ["I.GLOBAL.NEGATIVE_CURVATURE"]),
                                   ("fourwire2_vmax.json", 1, String[]),
                                   ("fourwire2_vmax.json", -1, String[])),
        scale in (1e-5, 1.0, 1e5), per_unit in (true, false)

        net = _gb_case(file)
        for kind in ("generator", "voltage_source"), c in values(get(net, kind, Dict()))
            haskey(c, "cost") && (c["cost"] = (kind == "generator" ? sign * scale : scale) .* c["cost"])
        end
        # `objective_scale = :off`: otherwise the engine undoes a small price.
        ctx = _gb_engine(net; per_unit, objective_scale=:off)
        for kw in ((full_space=:never,), (full_space=:always, shift_factorizations=0),
                   (full_space=:always,), (method=:verified,))
            b = BMOPFTools.global_bound_to_dict(BMOPFTools.bound_opf_global_optimum(ctx; kw...))
            @test b["status"] == "bounded"
            @test codes(b) == expected
            isempty(expected) && continue
            d = only(b["findings"])["detail"]
            # The rest is gradient; how much depends on the free coordinates chosen.
            # With optimized shifts the gradient's part is the optimizer's
            # choice, so only the cause is fixed.
            shifted = kw == (full_space=:always,)
            @test d["cause"] == (shifted ? "shift" : "curvature")
            shifted || @test d["share"] > 0.9
            @test d["curvature_payment"] <= d["lagrangian_gap"] * (1 + GB_ROUNDING_MARGIN_RTOL)
            @test d["min_reduced_eigenvalue"] == b["min_reduced_eigenvalue"]
        end
    end

    # Zero-objective optima. The fixtures sell generation (cost < 0); with the
    # sign flipped the only cost is that of generation, p ≥ 0 and p = 0 is
    # feasible, so the optimum is 0 by hand and the objective, the gap and any
    # curvature are solver residue. The generators alone span an objective
    # range of at least 3 phases · 100 kW · 1 per kWh = 300 (`A_vmax`; the
    # others add 6 kW units), so the rule counts a gap below 300·gap_rtol as
    # closed. The solver tolerance scales the residue and must not matter.
    for file in ("A_vmax.json", "S1_vpos_max.json", "D1_va_diff.json"),
        # `relax`: the solver may leave a limit by that much, which gives the
        # active rows a negative and the others a positive complementarity.
        (tol, scale, relax) in ((1e-8, 1.0, 0.0), (1e-10, 1.0, 0.0), (1e-11, 1.0, 0.0), (1e-11, 1e-3, 0.0),
                                (1e-8, 1.0, 1e-8), (1e-8, 1.0, 1e-9), (1e-8, 1.0, 1e-10), (1e-10, 1.0, 2e-11)),
        per_unit in (true, false)

        net = parse_bmopf(joinpath(@__DIR__, "data", "pmd_bounds", file))
        @test all(all(<(0), g["cost"]) && all(iszero, g["p_min"]) for g in values(net["generator"]))
        for g in values(net["generator"])
            g["cost"] = -scale .* g["cost"]
        end
        ctx = build_opf_model(net; optimizer=Ipopt.Optimizer, per_unit, objective_scale=:off)
        for (k, v) in SOLVER_TIGHT
            set_attribute(opf_model(ctx), k, k in ("tol", "constr_viol_tol") ? tol : v)
        end
        set_attribute(opf_model(ctx), "bound_relax_factor", relax)
        optimize_opf!(ctx)
        for kw in ((full_space=:never,), (full_space=:always,), (method=:verified,))
            b = BMOPFTools.bound_opf_global_optimum(ctx; kw...)
            @test b.status == :bounded
            gap = b.candidate_objective - b.terms["lagrangian_bound"]
            @test gap <= _GBL._GB_OPEN_GAP_RTOL * 300 * scale
            @test !("I.GLOBAL.NEGATIVE_CURVATURE" in [f.code for f in b.findings])
        end
    end

    # Negative curvature that the penalty route itself pays for.
    for per_unit in (true, false)
        net = parse_bmopf(joinpath(@__DIR__, "data", "pmd_bounds", "W1_imax_shunt.json"))
        b = BMOPFTools.bound_opf_global_optimum(_gb_engine(net; per_unit); full_space=:always,
                                                shift_factorizations=0)
        @test b.diagnostics["elimination"] == "full_space"
        @test b.diagnostics["min_reduced_eigenvalue_matrix"] == "kept_block"
        @test [f.code for f in b.findings] == ["I.GLOBAL.NEGATIVE_CURVATURE"]
    end
end

@testset "Global bound: curvature of solver residue at a zero optimum (#892)" begin
    # min c·x with the rows x ≥ 0 and y² ≥ −1 on 0 ≤ x ≤ 1, |y| ≤ 1: the optimum
    # is 0 at x = 0. A barrier method stops at x = μ/c with the multipliers c on
    # the active row and μ on the other. By hand L = cx − cx − μ(y² + 1), so
    # f = μ, the complementarity is 2μ, the Lagrangian bound −2μ, the gap 3μ and
    # the curvature costs ½·2μ·1² = μ: a third of the gap for every μ. The
    # objective spans [0, c], so the cost counts when μ > 10⁻⁴·(c − μ). Its box
    # bound 0 is the optimum itself: a scale taken from that side would be μ.
    for μ in (2.0^-40, 2.0^-20, 2.0^-14, 2.0^-13, 2.0^-10), c in (2.0^-17, 1.0, 2.0^17), s in (2.0^-10, 1.0)
        m = Model()
        @variable(m, 0 <= x <= 1)
        @variable(m, -1 / s <= v <= 1 / s)
        active = @constraint(m, 1.0 * x >= 0)
        inactive = @constraint(m, s^2 * v^2 >= -1)
        @objective(m, Min, c * x)
        snap = _gb_snap_at(m, [μ, 0.0])
        ys = [r.ref == active ? c : r.ref == inactive ? c * μ : 0.0 for r in snap.rows]
        for r in (_GBL._qcqp_lower_bound(snap; multipliers=ys, full_space=:never),
                  _GBL._qcqp_verified_lower_bound(snap; box=_GBL._qcqp_box(snap; exact=true),
                                                  multipliers=ys))
            @test r.candidate_objective == c * μ
            @test r.terms["complementarity"] ≈ 2c * μ rtol=GB_ROUNDING_MARGIN_RTOL
            f = _gb_curvature(r)
            @test (f !== nothing) == (μ > 1e-4 * (1 - μ))
            f === nothing && continue
            @test f.detail["cause"] == "curvature"
            @test f.detail["objective_scale"] ≈ c * (1 - μ) rtol=GB_ROUNDING_MARGIN_RTOL
            @test f.detail["curvature_payment"] ≈ c * μ rtol=GB_ROUNDING_MARGIN_RTOL
        end
    end
end

@testset "Global bound: a gap that is the method's own allowance (#892)" begin
    # min a(x − y)² − ½δ(x² + y²) + K on [−R, R]² from the origin, a = 10⁶,
    # δ = 10⁻⁸, R = 100. By hand the smallest eigenvalue is −δ, along x = y, and
    # the minimum over the box K − δR² = K − 10⁻⁴. Next to entries of 2a the
    # eigensolver cannot tell −δ from zero (2a·eps ≈ 4·10⁻¹⁰, times the factors of
    # the allowance), so the charge is an allowance, not curvature found. There
    # is no gradient and no multiplier: the charge is the whole gap.
    a, δ, R = 1e6, 1e-8, 100.0
    function bound(K, s, c)
        m = Model()
        @variable(m, -R / s <= u[1:2] <= R / s)
        @objective(m, Min, c * (a * s^2 * (u[1] - u[2])^2 - 0.5 * δ * s^2 * (u[1]^2 + u[2]^2) + K))
        _GBL._qcqp_lower_bound(_gb_snap_at(m, [0.0, 0.0]); multipliers=:zero, full_space=:never)
    end
    for s in (2.0^-10, 1.0, 2.0^10), c in (2.0^-17, 1.0, 2.0^17)
        r = bound(1e-3, s, c)
        lag = r.terms["lagrangian_bound"]
        @test lag <= c * (1e-3 - δ * R^2)
        f = _gb_curvature(r)
        @test f !== nothing && f.code == "I.GLOBAL.NEGATIVE_CURVATURE"
        f === nothing && continue
        @test f.detail["cause"] == "allowance"
        @test f.detail["curvature_payment"] == 0
        @test f.detail["negative_blocks"] == 0
        @test f.detail["allowance_payment"] ≈ c * 1e-3 - lag rtol=GB_ROUNDING_MARGIN_RTOL
        @test f.detail["largest_block"]["payment"] == f.detail["allowance_payment"]
        @test occursin("not evidence of negative curvature", f.message)
        # The same loss next to an objective of 10³ is far below the threshold.
        @test _gb_curvature(bound(1e3, s, c)) === nothing
    end

    # The other two routes have allowances of their own. Without δ the model is
    # convex with the minimum K, so by hand the whole gap is allowance. The
    # term 10⁻⁹x moves the minimum by at most 10⁻⁷ and keeps the verified path
    # from its exact semidefinite minimum: the gradient is not in the range.
    m = Model()
    @variable(m, -R <= x <= R)
    @variable(m, -R <= y <= R)
    @objective(m, Min, a * (x - y)^2 + 1e-9 * x + 1e-3)
    snap = _gb_snap_at(m, [0.0, 0.0])
    for r in (_GBL._gb_full_space_bound(snap, _GBL._qcqp_box(snap); multipliers=:zero),
              _GBL._qcqp_verified_lower_bound(snap; box=_GBL._qcqp_box(snap; exact=true), multipliers=:zero))
        @test r.status == :bounded
        gap = r.candidate_objective - r.terms["lagrangian_bound"]
        f = _gb_curvature(r)
        @test f !== nothing
        f === nothing && continue
        @test f.detail["cause"] == "allowance"
        @test f.detail["curvature_payment"] == 0
        # All of the gap but the gradient's share, at most 2·10⁻⁹R.
        @test gap - 2e-9 * R - 1e-9 * gap <= f.detail["allowance_payment"] <= gap * (1 + 1e-9)
    end

    # The verified path's allowance is what the margin really costs. With the
    # gradient p(1, 1) the bound for a shift σ along x = y is
    # φ(σ) = −p²/σ − σR² (radius √2·R), largest at σ* = p/R. The margin is
    # m = 10⁻¹² times the largest eigenvalue 4a, and with p = r·mR the proposal is
    # σ = m for r ≤ 1. By hand it costs φ(σ*) − φ(m) = mR²(1 − r)², nothing
    # for the finding once that is below 10⁻⁴ of the objective 1, although the
    # gap 2pR of the candidate stays open. The eigensolver's error on the zero
    # eigenvalue, about 4a·eps, is up to 10⁻³ of m: hence the tolerance.
    margin_rtol = 1e-2
    mgn = 1e-12 * 4a
    for (r, fires) in ((0.5, true), (0.8, true), (0.97, false), (0.99, false))
        p = r * mgn * R
        m = Model()
        @variable(m, -R <= x <= R)
        @variable(m, -R <= y <= R)
        @objective(m, Min, a * (x - y)^2 + p * (x + y) + 1)
        snap = _gb_snap_at(m, [0.0, 0.0])
        v = _GBL._qcqp_verified_lower_bound(snap; box=_GBL._qcqp_box(snap; exact=true), multipliers=:zero)
        @test v.candidate_objective - v.terms["lagrangian_bound"] >= 2p * R
        @test v.curvature_allowance ≈ mgn * R^2 * (1 - r)^2 rtol=margin_rtol atol=margin_rtol * 1e-4
        @test (_gb_curvature(v) !== nothing) == fires
    end

    # A squared gradient beyond the Float64 range leaves the margin's cost
    # unknown; the curvature is reported all the same. min c(x − x² − 10⁶y²) on
    # [−1, 1]² from 0 has the eigenvalues −2c and −2·10⁶c, each with the radius
    # 1, so the curvature costs c + 10⁶c.
    for c in (1.0, 1e160)
        m = Model()
        @variable(m, -1 <= x <= 1)
        @variable(m, -1 <= y <= 1)
        @objective(m, Min, c * x - c * x^2 - 1e6 * c * y^2)
        snap = _gb_snap_at(m, [0.0, 0.0])
        v = _GBL._qcqp_verified_lower_bound(snap; box=_GBL._qcqp_box(snap; exact=true), multipliers=:zero)
        f = _gb_curvature(v)
        @test f !== nothing && f.detail["cause"] == "curvature"
        f === nothing || @test f.detail["curvature_payment"] ≈ c + 1e6 * c rtol=GB_ROUNDING_MARGIN_RTOL
    end

    # A curvature block and a flat block in one model: both amounts, kept apart.
    # z adds −z² on [−1, 1], whose cost is 1.
    m = Model()
    @variable(m, -R <= u[1:2] <= R)
    @variable(m, -1 <= z <= 1)
    @objective(m, Min, a * (u[1] - u[2])^2 - 0.5 * δ * (u[1]^2 + u[2]^2) - z^2)
    f = _gb_curvature(_GBL._qcqp_lower_bound(_gb_snap_at(m, zeros(3)); multipliers=:zero, full_space=:never))
    @test f.detail["cause"] == "curvature"
    @test f.detail["curvature_payment"] ≈ 1 rtol=GB_ROUNDING_MARGIN_RTOL
    @test f.detail["allowance_payment"] ≈ f.detail["lagrangian_gap"] - 1 rtol=1e3 * GB_ROUNDING_MARGIN_RTOL
    @test f.detail["negative_blocks"] == 1

    # The engine case: no cost at all, so the optimum is 0 and so is the box
    # bound, which is returned; the penalty route's Lagrangian bound falls short
    # by its allowance on one kept block, by much more in SI than in per unit.
    # The basis route has no curvature at all, only an allowance for underflow.
    # With no absolute tolerance the finding reports that allowance however small
    # it is; the default one reports it only above 10⁻⁶.
    for per_unit in (true, false)
        net = parse_bmopf(joinpath(@__DIR__, "data", "profiler_systems", "au_men_four_wire.json"))
        ctx = _gb_engine(net; per_unit)
        b = BMOPFTools.bound_opf_global_optimum(ctx; full_space=:always)
        @test b.candidate_gap_relative === nothing
        @test ("I.GLOBAL.NEGATIVE_CURVATURE" in [f.code for f in b.findings]) ==
              (-b.terms["lagrangian_bound"] > _GBL._GB_OPEN_GAP_ATOL)
        b = BMOPFTools.bound_opf_global_optimum(ctx; full_space=:always, gap_atol=0)
        @test b.lower_bound == b.candidate_objective == 0
        @test b.diagnostics["elimination"] == "full_space"
        f = only(filter(f -> f.code == "I.GLOBAL.NEGATIVE_CURVATURE", b.findings))
        @test f.detail["cause"] == "allowance"
        @test f.detail["curvature_payment"] == 0
        @test f.detail["allowance_payment"] == b.diagnostics["curvature_allowance"]
        per_unit || @test f.detail["allowance_payment"] > f.detail["lagrangian_gap"] / 2
        @test occursin("over the box", f.message)
        b = BMOPFTools.bound_opf_global_optimum(ctx; full_space=:never)
        @test -floatmin(Float64) < b.terms["lagrangian_bound"] <= 0
        @test !("I.GLOBAL.NEGATIVE_CURVATURE" in [f.code for f in b.findings])
    end

    # The keyword that set the old threshold is refused by name.
    ctx = _gb_engine(_gb_case("radial3_vmax.json"); per_unit=true)
    err = try
        BMOPFTools.bound_opf_global_optimum(ctx; negative_curvature_tolerance=1e-9)
    catch e
        e
    end
    @test err isa ArgumentError
    @test occursin("removed", err.msg) && occursin("gap_rtol", err.msg)
end

@testset "Global bound: the eigenvalue's matrix is named without a Float64 copy (#892)" begin
    # Four equal variables with the coefficient −4·10³⁰⁷ each: whichever one
    # is free, its Hessian entry −2·4·4·10³⁰⁷ lies below the Float64 range, so
    # the verified path has no eigenvalue to report. The bound is still proved.
    m = Model()
    @variable(m, -1e-10 <= x[1:4] <= 1e-10)
    @constraint(m, [i in 1:3], x[i] == x[i+1])
    @objective(m, Min, sum(-4e307 * x[i]^2 for i in 1:4))
    snap = _gb_snap_at(m, zeros(4))
    r = _GBL._qcqp_verified_lower_bound(snap; box=_GBL._qcqp_box(snap; exact=true),
                                        multipliers=:zero)
    @test r.status == :bounded
    @test r.min_reduced_eigenvalue === nothing
    @test r.diagnostics["min_reduced_eigenvalue_matrix"] == "reduced_hessian"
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
    r = _GBL._qcqp_lagrangian_lower_bound(snap; multipliers=ys)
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
    r = _GBL._qcqp_lagrangian_lower_bound(snap; max_workspace_bytes=1e5)
    @test r.status == :indeterminate
    @test r.diagnostics["workspace_bytes"] >= 2 * 8 * 300^2
    @test _GBL._qcqp_lower_bound(snap).status == :bounded
end

@testset "Global bound: gap decisions at any sign of the objective (#894)" begin
    # The default of `profile_solution` and that of the Findings are one rule.
    cfg = load_config()["solution"]
    @test _GBL._GB_OPEN_GAP_RTOL == cfg["global_gap_rtol"]
    @test _GBL._GB_OPEN_GAP_ATOL == cfg["global_gap_abs"]

    # min (x−2)² + (y−2)² + K s.t. x + y ≤ 2, x − y ≤ 5 on [−10, 10]², as in "gap
    # from complementarity": f = 2 + K, and with the multiplier −t on the
    # inactive row LB = f − 5t − t²/2, a gap that is complementarity alone. The
    # default rule reports it when 5t + t²/2 > 10⁻⁶ + 10⁻⁴·max(|f|, |LB|), by hand:
    #   f = ±2:   2.01·10⁻⁴, between t = 10⁻⁵ (5·10⁻⁵) and t = 10⁻⁴ (5·10⁻⁴);
    #   f = 0:    10⁻⁶, between t = 10⁻⁷ (5·10⁻⁷) and t = 10⁻⁶ (5·10⁻⁶);
    #   f = 10⁻⁵: 10⁻⁶ again, where LB < 0 < f for both t of the last line but
    #             t = 10⁻⁷ (LB = 9.5·10⁻⁶).
    function at(K, t; kw...)
        m = Model()
        @variable(m, -10 <= x <= 10)
        @variable(m, -10 <= y <= 10)
        @constraint(m, x + y <= 2)
        c2 = @constraint(m, x - y <= 5)
        @objective(m, Min, (x - 2)^2 + (y - 2)^2 + K)
        _gb_solve!(m)
        snap = _GBL._qcqp_snapshot(m)
        r = _GBL._qcqp_lower_bound(snap;
            multipliers=[q.ref == c2 ? -t : something(q.dual, 0.0) for q in snap.rows])
        return r, _GBL._gb_complementarity_finding(r.terms, r.candidate_objective, r.diagnostics; kw...)
    end
    for (K, t, open) in ((0.0, 1e-5, false), (0.0, 1e-4, true), (-4.0, 1e-5, false), (-4.0, 1e-4, true),
                         (-2.0, 1e-7, false), (-2.0, 1e-6, true),
                         (-2.0 + 1e-5, 1e-7, false), (-2.0 + 1e-5, 1e-5, true))
        r, f = at(K, t)
        @test _gb_tight(r.lower_bound, 2 + K - 5t - t^2 / 2)
        @test (f !== nothing) == open
        # Without the absolute part any gap at a zero objective is open.
        K == -2.0 && @test at(K, t; gap_atol=0.0)[2] !== nothing
    end
end

@testset "Global bound: same decision in SI, per unit and with objective scaling (#894)" begin
    # A 1 kV source feeds one load P through R = 1/2 Ω, V² − V_s·V + RP = 0. The
    # source earns or costs c per kWh, so the objective is c·V_s·I/1000 with
    # I = P/V on the root V = (V_s + √(V_s² − 4RP))/2, which the voltage band
    # [500, 1500] V selects for each of the three P: positive for a load, zero for
    # none, and negative for an injection.
    Vs, R, c = 1000.0, 0.5, 0.2
    network(P) = parse_bmopf("""
        {"bus":{"src":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]},
                "load":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"],
                        "v_min":[500.0],"v_max":[1500.0]}},
         "voltage_source":{"vs":{"bus":"src","terminal_map":["1"],"v_magnitude":[$Vs],
             "v_angle":[0.0],"cost":[$c]}},
         "linecode":{"lc":{"R_series_1_1":$R,"X_series_1_1":0.0,"i_max":[400.0]}},
         "line":{"l1":{"bus_from":"src","bus_to":"load","terminal_map_from":["1"],
             "terminal_map_to":["1"],"linecode":"lc","length":1.0}},
         "load":{"ld":{"bus":"load","terminal_map":["1","n"],"configuration":"SINGLE_PHASE",
             "p_nom":[$P],"q_nom":[0.0]}}}
        """; from_string=true)
    modes = [(per_unit, scale) for per_unit in (true, false) for scale in (:off, :auto, 2.0^10)]
    options = ("tol" => 1e-10, "constr_viol_tol" => 1e-10, "bound_relax_factor" => 0.0)
    function evidence(net, per_unit, objective_scale)
        r = solve_opf(net; optimizer=Ipopt.Optimizer, per_unit, objective_scale,
                      solver_options=options, global_bound=true)
        # Through JSON, as another tool reads it.
        r = JSON3.read(JSON3.write(r), Dict{String,Any})
        return r["global_bound"], profile_solution(net, r).results[:verdict]["optimality"]["global_bound"]
    end
    for P in (100e3, 0.0, -100e3)
        net = network(P)
        optimum = c * Vs * (P / ((Vs + sqrt(Vs^2 - 4 * R * P)) / 2)) / 1000
        @test sign(optimum) == sign(P)
        for (per_unit, scale) in modes
            gb, seen = evidence(net, per_unit, scale)
            @test isapprox(gb["candidate_objective"], optimum;
                           rtol=GLOBAL_OPTIMALITY_GAP_RTOL, atol=GLOBAL_OPTIMALITY_GAP_ATOL)
            @test gb["lower_bound"] <= optimum + GLOBAL_OPTIMALITY_GAP_ATOL +
                                       GLOBAL_OPTIMALITY_GAP_RTOL * abs(optimum)
            @test seen["outcome"] == "closed" && seen["gap_closed"] === true
            @test (gb["candidate_gap_relative"] === nothing) == iszero(P)
            @test (seen["candidate_gap_relative"] === nothing) == iszero(P)
        end
    end

    # Fixtures whose optimum is 0 by hand (generation costs, p = 0 is feasible;
    # see the zero-objective optima above). What is left of the gap is solver
    # residue, below 10⁻⁶ in every mode but of a different size in each: the
    # ratio to |f(x̂)| was between 5 and 130, and the outcome depended on the mode.
    for file in ("S1_vpos_max.json", "D1_va_diff.json")
        net = parse_bmopf(joinpath(@__DIR__, "data", "pmd_bounds", file))
        for g in values(net["generator"])
            g["cost"] = -1 .* g["cost"]
        end
        for (per_unit, scale) in modes[[1, 2, 4, 5]]
            gb, seen = evidence(net, per_unit, scale)
            @test abs(gb["candidate_objective"]) <= GLOBAL_OPTIMALITY_GAP_ATOL
            @test seen["outcome"] == "closed"
            @test gb["candidate_gap_relative"] === nothing
            @test isempty(gb["findings"])
            @test 0 <= gb["diagnostics"]["gap_box_fraction"] <= 1
        end
    end

    # S1 as published returns the objective's box bound, so the whole box range
    # stays open: the fraction is 1 by definition, and rounding must not pass it.
    net = parse_bmopf(joinpath(@__DIR__, "data", "pmd_bounds", "S1_vpos_max.json"))
    for per_unit in (true, false)
        diagnostics = evidence(net, per_unit, :auto)[1]["diagnostics"]
        @test diagnostics["bound_source"] == "objective_box"
        @test diagnostics["gap_box_fraction"] == 1
    end

    # An open gap at a negative objective. A constant K in the objective moves the
    # objective and the bound alike: the gap and its fraction of the box range
    # stay, and no K below the gap's own size hides it. Moving the objective to
    # zero makes the relative gap 1 by its definition, not infinite.
    net = parse_bmopf(joinpath(@__DIR__, "data", "pmd_bounds", "A_vmax.json"))
    reference = BMOPFTools.bound_opf_global_optimum(_gb_engine(net; per_unit=true))
    f0, gap0 = reference.candidate_objective, reference.candidate_gap
    @test f0 < 0 < gap0
    for per_unit in (true, false), K in (0.0, -f0, -f0 + gap0 / 2)
        ctx = build_opf_model(net; optimizer=Ipopt.Optimizer, per_unit)
        for (k, v) in SOLVER_TIGHT
            set_attribute(opf_model(ctx), k, v)
        end
        @objective(opf_model(ctx), Min, objective_function(opf_model(ctx)) + K)
        optimize_opf!(ctx)
        b = BMOPFTools.bound_opf_global_optimum(ctx)
        shifted(x, y) = isapprox(x, y; rtol=GLOBAL_OPTIMALITY_GAP_RTOL, atol=GLOBAL_OPTIMALITY_GAP_ATOL)
        @test shifted(b.candidate_objective, f0 + K)
        @test shifted(b.candidate_gap, gap0)
        @test shifted(b.candidate_gap_relative, gap0 / max(abs(f0 + K), abs(f0 + K - gap0)))
        @test shifted(b.diagnostics["gap_box_fraction"], reference.diagnostics["gap_box_fraction"])
        @test 0 < b.diagnostics["gap_box_fraction"] <= 1
        @test "I.GLOBAL.NEGATIVE_CURVATURE" in [f.code for f in b.findings]
    end

    ctx = _gb_engine(network(100e3); per_unit=true)
    @test_throws ArgumentError BMOPFTools.bound_opf_global_optimum(ctx; gap_atol=-1.0)
    @test_throws ArgumentError BMOPFTools.bound_opf_global_optimum(ctx; gap_atol=Inf)
end
