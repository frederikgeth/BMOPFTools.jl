# Verified lower bound, exact reference path (issue #590 review milestone).
#
# Expected values: closed-form optima, the stored Gurobi global lower bounds of
# test/global_optimality_tests.jl, and the review's counterexamples. The
# verified bound must never exceed the optimum; where tight it is compared with
# the optimum within GB_VERIFIED_SHIFT_RTOL. The Float64 estimate (dense and
# sparse paths) is checked against it.

using JuMP
import LinearAlgebra
import Random
import JSON3

const _GBV = Base.get_extension(BMOPFTools, :BMOPFOpfExt)

# The verified bound loses the curvature shift σ·R²/2, with σ proposed as
# max(0, −λ_min) + 1e-12·max(1, |λ|) relative: on these unit-scale cases at
# most ~1e-11 relative (floor 1).
const GB_VERIFIED_SHIFT_RTOL = 1e-10

# Allocation budget for the verified path on 256 one-variable equality rows:
# the dense m×m certificate matrix it replaced allocated about 40 MB there.
const GBV_ROW_TRACKING_BYTES = 8 * 2^20

_gbv_tight(lb, value) = lb <= value && value - lb <= GB_VERIFIED_SHIFT_RTOL * max(1.0, abs(value))

function _gbv_solve!(m)
    set_optimizer(m, Ipopt.Optimizer)
    for (k, v) in SOLVER_TIGHT
        set_attribute(m, k, v)
    end
    optimize!(m)
    return m
end

_gbv(m; kw...) = (s = _GBV._qcqp_snapshot(m);
    _GBV._qcqp_verified_lower_bound(s; box=_GBV._qcqp_box(s; exact=true), kw...))

@testset "Global bound verified: closed-form cases" begin
    # min x s.t. x² = 1 from the local optimum x = 1: the global −1.
    m = Model()
    @variable(m, x, start=1.0)
    @constraint(m, x^2 == 1)
    @objective(m, Min, x)
    _gbv_solve!(m)
    r = _gbv(m)
    @test r.status == :bounded
    @test _gbv_tight(r.lower_bound, -1.0)

    # Convex QP: min (x − 2)² over −10 ≤ x ≤ 1, optimum 1.
    m = Model()
    @variable(m, -10 <= x <= 1)
    @objective(m, Min, (x - 2)^2)
    _gbv_solve!(m)
    r = _gbv(m)
    @test _gbv_tight(r.lower_bound, 1.0)
    # Zero multipliers: the Lagrangian part is the unconstrained minimum of
    # the objective, 0 (by hand); the objective's minimum over the box
    # [−10, 1], 1 at x = 1, is larger and is returned (exact here).
    z = _gbv(m; multipliers=:zero)
    @test _gbv_tight(z.terms["lagrangian_bound"], 0.0)
    @test z.lower_bound == 1.0
    @test z.diagnostics["bound_source"] == "objective_box"

    # Dependent equalities: x − y = 0, x + y = 1, 2x = 1; optimum of x + y is 1.
    m = Model()
    @variable(m, 0 <= x <= 1)
    @variable(m, 0 <= y <= 1)
    @constraint(m, x - y == 0)
    @constraint(m, x + y == 1)
    @constraint(m, 2x == 1)
    @objective(m, Min, x + y)
    _gbv_solve!(m)
    r = _gbv(m)
    @test _gbv_tight(r.lower_bound, 1.0)
    @test r.diagnostics["omitted_equality_rows"] == 1      # found exactly
end

_gbv_at(m, x; kw...) = (s = _gb_snap_at(m, x);
    _GBV._qcqp_verified_lower_bound(s; box=_GBV._qcqp_box(s; exact=true), kw...))


@testset "Global bound verified: exact semidefinite minimum with zero pivots" begin
    # _exact_psd_min(A, g) = min_w gᵀw + ½wᵀAw = −½gᵀA⁺g when A ⪰ 0 and
    # g ∈ range(A), else nothing. Closed forms: A = [2 −2; −2 2] = 4uuᵀ with
    # u = (1, −1)/√2, so A⁺ = uuᵀ/4; g = (2, −2) gives −½·(g·u)²/4 = −1, and
    # g = (0, 1) has a component on the null space (1, 1).
    Q = Rational{BigInt}
    qm(a) = Matrix{Q}(a)
    qv(v) = Vector{Q}(v)
    @test _GBV._exact_psd_min(qm([2 -2; -2 2]), qv([2, -2])) == Q(-1)
    @test _GBV._exact_psd_min(qm([2 -2; -2 2]), qv([0, 1])) === nothing
    # A zero pivot first, then a positive one: −½·4²/2 = −4.
    @test _GBV._exact_psd_min(qm([0 0; 0 2]), qv([0, 4])) == Q(-4)
    @test _GBV._exact_psd_min(qm([0 0; 0 2]), qv([1, 4])) === nothing
    # The zero matrix with g = 0: the minimum 0.
    @test _GBV._exact_psd_min(zeros(Q, 2, 2), zeros(Q, 2)) == Q(0)
    # Indefinite: a negative pivot, and a zero pivot with a nonzero column.
    @test _GBV._exact_psd_min(qm([1 0; 0 -1]), qv([0, 0])) === nothing
    @test _GBV._exact_psd_min(qm([0 1; 1 0]), qv([0, 0])) === nothing
    # Positive definite: the Newton step, −½gᵀA⁻¹g with A = [2 1; 1 2],
    # g = (1, 1): A⁻¹g = (1, 1)/3, so −1/3.
    @test _GBV._exact_psd_min(qm([2 1; 1 2]), qv([1, 1])) == Q(-1, 3)
end

@testset "Global bound verified: benign unboxed blocks" begin
    # min x² over free x: the block [2] is positive definite; optimum 0.
    m = Model()
    @variable(m, x, start = 1.0)
    @objective(m, Min, x^2)
    _gbv_solve!(m)
    r = _gbv(m)
    @test r.status == :bounded
    @test _gbv_tight(r.terms["lagrangian_bound"], 0.0)
    @test _gbv_tight(r.lower_bound, 0.0)
    @test r.diagnostics["unboxed_blocks"] == 1
    @test r.diagnostics["unboxed_nonbasic_accepted"] == ["x"]

    # Singular and semidefinite, with g in the range: min (x − y)² over free
    # x, y anchored at (1, 0). g = (2, −2), M = [2 −2; −2 2], so the bound is
    # 1 − ½gᵀM⁺g = 1 − 1 = 0, the optimum (closed form). The cross term with
    # free factors leaves no box bound. The estimate refuses this block.
    m = Model()
    @variable(m, x)
    @variable(m, y)
    @objective(m, Min, (x - y)^2)
    r = _gbv_at(m, [1.0, 0.0]; multipliers=:zero)
    @test r.status == :bounded
    @test r.diagnostics["bound_source"] == "lagrangian"
    @test _gbv_tight(r.lower_bound, 0.0)
    # The same anchor with a term on the null space, min (x − y)² + x, which
    # is unbounded below along x = y → −∞: g = (3, −2) is not in the range.
    @objective(m, Min, (x - y)^2 + x)
    r = _gbv_at(m, [1.0, 0.0]; multipliers=:zero)
    @test r.status == :indeterminate
    @test sort(r.diagnostics["unboxed_nonbasic"]) == ["x", "y"]

    # Free coordinates in an affine row: x + y = 1, min x² + y², optimum ½ at
    # (½, ½). Exact elimination leaves one free coordinate with curvature 4.
    # The objective's box bound (each square at least 0) is 0 and loses.
    m = Model()
    @variable(m, x)
    @variable(m, y)
    @constraint(m, x + y == 1)
    @objective(m, Min, x^2 + y^2)
    _gbv_solve!(m)
    r = _gbv(m)
    @test r.status == :bounded
    @test r.terms["objective_box_bound"] == 0.0
    @test r.diagnostics["bound_source"] == "lagrangian"
    @test _gbv_tight(r.lower_bound, 0.5)

    # Mixed block (x free, −1 ≤ y ≤ 1): f = x² + 2xy + 2y² + x, optimum −½
    # at (−1, ½) inside the box; the estimate agrees (global_bound_tests.jl).
    m = Model()
    @variable(m, x)
    @variable(m, -1 <= y <= 1)
    @objective(m, Min, x^2 + 2x * y + 2y^2 + x)
    _gbv_solve!(m)
    @test _gbv_tight(_gbv(m; multipliers=:zero).lower_bound, -0.5)

    # Genuinely unbounded: min x (zero curvature, g ∉ range) and min −x².
    for obj in (:linear, :concave)
        m = Model()
        @variable(m, x)
        obj === :linear ? @objective(m, Min, x) : @objective(m, Min, -x^2)
        r = _gbv_at(m, [0.0]; multipliers=:zero)
        @test r.status == :indeterminate
        @test r.diagnostics["unboxed_nonbasic"] == ["x"]
    end
    # The review's unbounded case: x + y = 0 and xy ≤ 0 leave min x
    # unbounded below; the proof must fail.
    m = Model()
    @variable(m, x)
    @variable(m, y)
    @constraint(m, x + y == 0)
    @constraint(m, x * y <= 0)
    @objective(m, Min, x)
    set_start_value(x, 0.0); set_start_value(y, 0.0)
    _gbv_solve!(m)
    r = _gbv(m)
    @test r.status == :indeterminate
    @test !isempty(r.diagnostics["unboxed_nonbasic"])
end

@testset "Global bound verified: decoupled blocks keep their own radius" begin
    # The two-block model of test/global_bound_tests.jl (optimum −9). The
    # proved bound meets it up to the shift margin: the shift on the concave
    # block sits just above 2, on a radius of 3.
    m, anchor, opt = _gb_two_block_model()
    r = _gbv_at(m, anchor; multipliers=:zero)
    @test r.status == :bounded
    @test r.diagnostics["curvature_blocks"] == 2
    @test _gbv_tight(r.lower_bound, opt)
end

@testset "Global bound verified: never above a feasible point on random nonconvex models" begin
    # Same generator and evidence as the estimate's test: exactly feasible
    # points by construction, objectives compared in exact rationals.
    rng = Random.MersenneTwister(591)
    bounded = 0
    for _ in 1:100
        m, xs, lo, hi = _gb_random_qcqp(rng)
        s0 = _GBV._qcqp_snapshot(m)
        best = _gb_feasible_objective(s0, xs, lo, hi, rng)
        for anchor in (xs, [lo[i] + rand(rng) * (hi[i] - lo[i]) for i in eachindex(xs)]),
            mult in (:zero, 3 .* randn(rng, length(s0.rows)))
            r = _gbv_at(m, anchor; multipliers=mult)
            r.status == :bounded || continue
            bounded += 1
            @test Rational{BigInt}(r.lower_bound) <= best
        end
    end
    @test bounded == 400            # every model is boxed, so every call bounds
end

@testset "Global bound verified: review counterexamples and edge cases" begin
    # Underflow (review P1): the exact optimum is 0; exact arithmetic has no
    # underflow, so the bound cannot exceed it.
    m = Model()
    @variable(m, 0 <= x <= 2.0^400)
    c = @constraint(m, 2.0^-1000 * x >= 2.0^-600)
    @objective(m, Min, 0.0)
    s0 = _GBV._qcqp_snapshot(m)
    snap = _GBV._QcqpSnapshot(s0.variables, s0.names, s0.families, s0.index, s0.objective,
        s0.rows, s0.refusals, [2.0^400], false, s0.provenance)
    ys = [r.ref == c ? 2.0^-100 : 0.0 for r in snap.rows]
    r = _GBV._qcqp_verified_lower_bound(snap; box=_GBV._qcqp_box(snap; exact=true),
                                        multipliers=ys)
    @test r.status == :bounded
    @test r.lower_bound <= 0.0

    # Inconsistent equalities: no feasible point, proved exactly, with the
    # combination of rows as the certificate.
    m = Model()
    @variable(m, -1 <= x <= 1)
    @variable(m, -1 <= y <= 1)
    @constraint(m, x + y == 1)
    @constraint(m, x + y == 2)
    @objective(m, Min, x)
    set_start_value(x, 0.5); set_start_value(y, 0.5)
    s0 = _GBV._qcqp_snapshot(m)
    snap = _GBV._QcqpSnapshot(s0.variables, s0.names, s0.families, s0.index, s0.objective,
        s0.rows, s0.refusals, [0.5, 0.5], false, s0.provenance)
    r = _GBV._qcqp_verified_lower_bound(snap; box=_GBV._qcqp_box(snap; exact=true))
    @test r.status == :infeasible
    @test r.lower_bound === nothing
    cert = r.diagnostics["infeasibility"]
    @test cert["kind"] == "inconsistent_equalities"
    # By hand: (x + y = 2) − (x + y = 1) gives 0 = ±1.
    @test sort([abs(c["approx"]) for c in values(cert["combination"])]) == [1.0, 1.0]
    @test abs(cert["contradiction"]["approx"]) == 1.0

    # Unbounded below: indeterminate, not a guess.
    m = Model()
    @variable(m, x)
    @variable(m, y)
    @constraint(m, x + y == 0)
    @constraint(m, x * y <= 0)
    @objective(m, Min, x)
    set_start_value(x, 0.0); set_start_value(y, 0.0)
    _gbv_solve!(m)
    @test _gbv(m).status == :indeterminate
end

const GBV_GUROBI = Dict("radial3_vmax.json" => -6.766187230199,
                        "fourwire2_vmax.json" => -1.914907280752)

function _gbv_engine(file; per_unit=true, kw...)
    net = parse_bmopf(joinpath(@__DIR__, "data", "global_optimality", file))
    ctx = build_opf_model(net; optimizer=Ipopt.Optimizer, per_unit=per_unit, kw...)
    for (k, v) in SOLVER_TIGHT
        set_attribute(opf_model(ctx), k, v)
    end
    optimize_opf!(ctx)
    return ctx
end

@testset "Global bound verified: engine cases, and the estimate checked against it" begin
    for file in ("radial3_vmax.json", "fourwire2_vmax.json"), per_unit in (false, true)
        @testset "$file per_unit=$per_unit" begin
            ctx = _gbv_engine(file; per_unit)
            bv = BMOPFTools.bound_opf_global_optimum(ctx; method=:verified)
            @test bv.status == :bounded
            @test bv.rigor == :verified
            @test bv.provenance["method"] == "verified"
            # Gurobi's bound g brackets the optimum with its checked point:
            # OPT ∈ [g, g + tol]. The verified bound is valid (≤ g + tol) and
            # tight (≥ g − tol).
            g = GBV_GUROBI[file]
            tol = max(GLOBAL_OPTIMALITY_GAP_ATOL, GLOBAL_OPTIMALITY_GAP_RTOL * abs(g))
            @test g - tol <= bv.lower_bound <= g + tol
            # The Float64 estimate (dense, and sparse forced by dense_limit=1)
            # agrees with the verified bound within the same tolerance.
            for kw in ((;), (; dense_limit=1))
                be = BMOPFTools.bound_opf_global_optimum(ctx; kw...)
                @test be.rigor == :estimate
                @test abs(be.lower_bound - bv.lower_bound) <= tol
            end
        end
    end
end

@testset "Global bound verified: refusals on the public API" begin
    ctx = _gbv_engine("radial3_vmax.json")
    codes(b) = Set(f.code for f in b.findings)
    b = BMOPFTools.bound_opf_global_optimum(ctx; method=:verified, max_variables=1)
    @test b.status == :indeterminate
    @test "W.GLOBAL.VERIFIED_TOO_LARGE" in codes(b)
    # No shift: the zero-pivot proof is still tried, but a block here is not
    # positive semidefinite with the reduced gradient in its range, so the
    # Lagrangian bound refuses and the exact box bound is returned with the
    # warning.
    b = BMOPFTools.bound_opf_global_optimum(ctx; method=:verified, shift_attempts=0)
    @test b.status == :bounded
    @test b.diagnostics["bound_source"] == "objective_box"
    @test "W.GLOBAL.CURVATURE_UNVERIFIED" in codes(b)
    @test_throws ArgumentError BMOPFTools.bound_opf_global_optimum(ctx; method=:exact)
end

@testset "Global bound verified: an exactly feasible witness closes the bracket" begin
    # min z s.t. z² = 1 on the zero-load radial3 network (as in the bracket
    # tests): with the verified lower bound and the exactly feasible witness
    # z = −1 the bracket closes as :closed, not :closed_estimate.
    net = parse_bmopf(joinpath(@__DIR__, "data", "global_optimality", "radial3_vmax.json"))
    for l in values(net["load"])
        l["p_nom"] = [0.0]
        l["q_nom"] = [0.0]
    end
    function hook!(ctx)
        m = opf_model(ctx)
        @variable(m, z, base_name = "z_witness", start = 1.0)
        @constraint(m, z^2 == 1)
        @objective(m, Min, z)
    end
    ctx = build_opf_model(net; optimizer=Ipopt.Optimizer, model_hook! = hook!)
    for (k, v) in SOLVER_TIGHT
        set_attribute(opf_model(ctx), k, v)
    end
    optimize_opf!(ctx)
    snap = _GBV._qcqp_snapshot(ctx)
    w = zeros(length(snap.variables))
    for r in snap.rows
        r.kind == :variable && r.lo == r.hi && (w[only(r.poly.a.nzind)] = r.lo)
    end
    for (i, nm) in enumerate(snap.names)
        mt = match(r"^(vr|vi)_(b2|b3)_1$", nm)
        mt === nothing && continue
        w[i] = w[findfirst(==(string(mt[1], "_sourcebus_1")), snap.names)]
    end
    w[findfirst(==("z_witness"), snap.names)] = -1.0
    b = BMOPFTools.assess_opf_global_optimality(ctx; witness=w, method=:verified)
    @test b.rigor == :verified
    @test b.witness["feasible_exactly"]
    @test b.upper_bound == -1.0
    @test b.lower_bound <= -1.0
    @test b.status == :closed

    # The endpoints do not depend on the ambient BigFloat precision (review).
    # With the constant objective c = 1 + 2⁻²⁶ and the same feasible network
    # point, the optimum is c. Rounding through a 24-bit BigFloat reported the
    # closed bracket [1, 1 + 2⁻⁵²], which excludes c.
    c = 1.0 + 2.0^-26
    ctx2 = build_opf_model(net; optimizer=Ipopt.Optimizer,
                           model_hook! = cc -> @objective(opf_model(cc), Min, c))
    for (k, v) in SOLVER_TIGHT
        set_attribute(opf_model(ctx2), k, v)
    end
    optimize_opf!(ctx2)
    w2 = w[1:end-1]                                  # the same point without z
    @test _GBV._qcqp_snapshot(ctx2).names == snap.names[1:end-1]
    for precision in (24, 256)
        setprecision(BigFloat, precision) do
            b2 = BMOPFTools.assess_opf_global_optimality(ctx2; witness=w2, method=:verified)
            @test b2.witness["feasible_exactly"]
            @test b2.upper_bound == c                # c is a Float64: exact
            @test Rational{BigInt}(b2.lower_bound) <= Rational{BigInt}(c)
            @test b2.status == :closed
        end
    end
end

# Re-review findings (issue #590): regressions from the reviewer's examples.

_gbv_snap(m, x) = (s0 = _GBV._qcqp_snapshot(m);
    _GBV._QcqpSnapshot(s0.variables, s0.names, s0.families, s0.index, s0.objective,
                       s0.rows, s0.refusals, x, false, s0.provenance))

@testset "Global bound verified: impossible bounds prove infeasibility" begin
    # x ≤ −Inf submitted as an affine row: no point satisfies it. It must not
    # be read as an absent side.
    m = Model()
    @variable(m, 0 <= x <= 1)
    add_constraint(m, ScalarConstraint(1.0 * x, MOI.LessThan(-Inf)))
    @objective(m, Min, 0.0)
    snap = _gbv_snap(m, [0.0])
    @test any(r -> r.reason == :impossible_bounds, snap.refusals)
    for r in (_GBV._qcqp_verified_lower_bound(snap; box=_GBV._qcqp_box(snap; exact=true)),
              _GBV._qcqp_lower_bound(snap))
        @test r.status == :infeasible
        @test r.lower_bound === nothing
        @test r.diagnostics["infeasibility"]["kind"] == "impossible_bounds"
    end
    # Even if such a row reached the witness check, it counts as violated.
    m2 = Model()
    @variable(m2, 0 <= y <= 1)
    @objective(m2, Min, 0.0)
    snap2 = _gbv_snap(m2, [0.0])
    bad = _GBV._QcqpRow("impossible", :affine, nothing, 0, -Inf, -Inf,
        _GBV._QcqpPoly(0.0, _GBV._sparse_vector([1], [1.0], 1), _GBV._QTriplets(1)),
        nothing, nothing)
    push!(snap2.rows, bad)
    wc = _GBV._qcqp_witness_check(snap2, [0.0])
    @test wc.checked && wc.violations >= 1
end

@testset "Global bound verified: overflowing Float64 copy does not abort" begin
    # x = 2⁶⁰⁰y, |x| ≤ 1, |y| ≤ 2⁻⁶⁰⁰, |z| ≤ 1, min −x² + xz: exact optimum −2
    # (x = ±1, z = ∓1). The reduced Hessian in y has entries of order 2¹²⁰⁰,
    # whose Float64 copy overflows; exact power-of-two scaling keeps the
    # proposal finite, and the bound stays valid.
    m = Model()
    @variable(m, -1 <= x <= 1)
    @variable(m, -2.0^-600 <= y <= 2.0^-600)
    @variable(m, -1 <= z <= 1)
    @constraint(m, x == 2.0^600 * y)
    @objective(m, Min, -x^2 + x * z)
    snap = _gbv_snap(m, [1.0, 2.0^-600, -1.0])
    r = _GBV._qcqp_verified_lower_bound(snap; box=_GBV._qcqp_box(snap; exact=true))
    @test r.status == :bounded
    @test r.lower_bound <= -2.0

    # The exact Gershgorin fallback, with no floating point at all, also
    # proves a shift on an indefinite block. With g = 0 and |w_i| ≤ 1 the
    # block's exact minimum is −2 (½wᵀMw = −w₁² + w₁w₂ at w = (1, −1)), and
    # the bound is −½ΣS_i: valid, and tight up to the shift's margin, since
    # Gershgorin gives S = (3, 1) plus a relative 2⁻⁵² each.
    Q = Rational{BigInt}
    M = Q[-2 1; 1 0]
    ρ2 = Q[1, 1]
    res = _GBV._prove_diagonal_shift(M, Q[0, 0], ρ2, 1; propose=false)
    @test res !== nothing && res[3]                     # fallback used
    (L, D), S, _ = res
    # The factors reproduce M + diag(S) exactly, with positive pivots.
    @test L * LinearAlgebra.Diagonal(D) * L' == M + LinearAlgebra.Diagonal(S)
    @test all(>(0), D) && all(>=(0), S)
    @test _gbv_tight(Float64(-sum(S .* ρ2) / 2, RoundDown), -2.0)
end

@testset "Global bound verified: proved infeasibility has its own status" begin
    # Contradictory affine equalities added to an Ipopt-backed OPF: the exact
    # elimination finds them and returns :infeasible with a certificate, and
    # the result serializes (no Inf).
    function hook!(c)
        mm = opf_model(c)
        @variable(mm, q, base_name = "q_contra")
        @constraint(mm, q == 0)
        @constraint(mm, q == 1)
    end
    ctx = _gbv_engine("radial3_vmax.json"; model_hook! = hook!)
    b = BMOPFTools.bound_opf_global_optimum(ctx; method=:verified)
    @test b.status == :infeasible
    @test b.lower_bound === nothing && b.candidate_gap === nothing
    f = only(x for x in b.findings if x.code == "E.GLOBAL.PROVEN_INFEASIBLE")
    @test f.detail["kind"] == "inconsistent_equalities"
    @test length(f.detail["combination"]) == 2
    d = BMOPFTools.global_bound_to_dict(b)
    back = JSON3.read(JSON3.write(d), Dict{String,Any})
    @test back["status"] == "infeasible" && back["lower_bound"] === nothing
    br = BMOPFTools.assess_opf_global_optimality(ctx; method=:verified)
    @test br.status == :infeasible
    @test br.upper_bound === nothing
    JSON3.write(BMOPFTools.optimality_bracket_to_dict(br))   # does not throw
end

@testset "Global bound verified: non-finite witness and exact closure" begin
    ctx = _gbv_engine("radial3_vmax.json")
    n = length(all_variables(opf_model(ctx)))
    w = fill(NaN, n)
    b = BMOPFTools.assess_opf_global_optimality(ctx; witness=w, method=:verified)
    @test !b.witness["feasible_exactly"]
    @test b.upper_bound === nothing
    f = only(x for x in b.findings if x.code == "W.GLOBAL.WITNESS_INFEASIBLE")
    @test f.detail["nonfinite_coordinates"] == n
    @test b.witness["repair"] === nothing                # nothing to repair from

    # A gap exactly at the tolerance closes (exact comparison).
    close(lb, ub, at, rt) = _GBV._gb_bracket_close(lb, ub, :verified, :bounded, at, rt)
    @test close(1.0, 1.0, 0.0, 0.0)[1] == :closed
    @test close(0.0, 1.0, 1.0, 0.0)[1] == :closed
    @test close(0.0, nextfloat(1.0), 1.0, 0.0)[1] == :open
    @test_throws ArgumentError close(0.0, 1.0, -1.0, 0.0)
end

# Third review (issue #590): regressions from the reviewer's examples.

struct _GBVDummyNLP <: MOI.AbstractNLPEvaluator end

@testset "Global bound verified: backend nonlinear blocks are refused" begin
    # An MOI NLPBlock set directly on the backend (a nonlinear row, or a
    # nonlinear objective) is invisible to JuMP's constraint lists; it must
    # make the model inapplicable, never be silently omitted.
    for has_objective in (false, true)
        m = Model()
        @variable(m, 0 <= z <= 2)
        @objective(m, Min, z)
        MOI.set(backend(m), MOI.NLPBlock(),
                MOI.NLPBlockData(MOI.NLPBoundsPair.([1.0], [Inf]), _GBVDummyNLP(), has_objective))
        snap = _GBV._qcqp_snapshot(m)
        @test any(r -> r.reason == :nonlinear_block, snap.refusals)
    end
    # Through the public bracket API on an engine model with a supplied
    # witness: inapplicable, no upper bound, no closure.
    function hook!(c)
        mm = opf_model(c)
        @variable(mm, 0 <= z <= 2, base_name = "z_nlp")
        @objective(mm, Min, z)
    end
    ctx = _gbv_engine("radial3_vmax.json"; model_hook! = hook!)
    vars = all_variables(opf_model(ctx))
    w = value.(vars)
    w[findfirst(v -> name(v) == "z_nlp", vars)] = 0.0
    MOI.set(backend(opf_model(ctx)), MOI.NLPBlock(),
            MOI.NLPBlockData(MOI.NLPBoundsPair.([1.0], [Inf]), _GBVDummyNLP(), false))
    br = BMOPFTools.assess_opf_global_optimality(ctx; method=:verified, witness=w)
    @test br.status == :inapplicable
    @test br.upper_bound === nothing
    @test !(br.status in (:closed, :closed_estimate))
end

@testset "Global bound verified: the infeasibility certificate replays exactly" begin
    # 3x = 0 and x = 1: the combination (−1/3)·row₁ + row₂ cancels x exactly.
    # A Float64 export of −1/3 would leave 2⁻⁵⁴ on x; the exact rationals,
    # read back after a JSON round trip, must cancel.
    m = Model()
    @variable(m, -5 <= x <= 5)
    @constraint(m, 3x == 0)
    @constraint(m, x == 1)
    @objective(m, Min, x)
    snap = _gbv_snap(m, [0.5])
    r = _GBV._qcqp_verified_lower_bound(snap; box=_GBV._qcqp_box(snap; exact=true))
    @test r.status == :infeasible
    cert = JSON3.read(JSON3.write(r.diagnostics["infeasibility"]), Dict{String,Any})
    Q = Rational{BigInt}
    parseq(t) = (p = split(t, "/"); Q(parse(BigInt, p[1]), parse(BigInt, p[2])))
    lhs = zero(Q)        # Σ c_k a_k (one variable here)
    rhs = zero(Q)        # Σ c_k b_k
    for (id, c) in cert["combination"]
        row = only(rr for rr in snap.rows if rr.id == id)
        ck = parseq(c["exact"])
        lhs += ck * Q(only(row.poly.a.nzval))
        rhs += ck * (Q(row.lo) - Q(row.poly.constant))
    end
    @test lhs == 0
    @test rhs == parseq(cert["contradiction"]["exact"]) && rhs != 0
end

@testset "Global bound verified: candidate objective is exact, rounded up" begin
    # x = y = 1 fixed, objective 2⁵³ + x − 2⁵³y²: exactly 1 at the point; a
    # Float64 evaluation gives 0 and a spurious negative gap.
    m = Model()
    @variable(m, x)
    @variable(m, y)
    fix(x, 1.0)
    fix(y, 1.0)
    @objective(m, Min, 2.0^53 + x - 2.0^53 * y^2)
    snap = _gbv_snap(m, [1.0, 1.0])
    r = _GBV._qcqp_verified_lower_bound(snap; box=_GBV._qcqp_box(snap; exact=true))
    @test r.candidate_objective == 1.0
    @test r.lower_bound <= 1.0
end

@testset "Global bound verified: repeated stored terms are summed exactly (review)" begin
    # The objective is stored as −2⁵³x − x + 2⁵³x on x fixed at 1: exactly −x,
    # so the optimum is −1. Summing the stored terms in Float64 gives 0 and a
    # "verified" bound of about 0, above the optimum.
    m = Model()
    @variable(m, x == 1)
    _gb_set_objective!(m, MOI.ScalarAffineFunction(
        MOI.ScalarAffineTerm.([-2.0^53, -1.0, 2.0^53], fill(index(x), 3)), 0.0))
    snap = _gbv_snap(m, [1.0])
    r = _GBV._qcqp_verified_lower_bound(snap; box=_GBV._qcqp_box(snap; exact=true))
    @test r.status == :bounded
    @test _gbv_tight(r.lower_bound, -1.0)
    # The estimate reads the same snapshot: never above the optimum.
    @test _GBV._qcqp_lower_bound(snap).lower_bound <= -1.0
end

@testset "Global bound verified: a bound below the Float64 range is not reported (review)" begin
    # min −floatmax·x with x fixed at 2: the exact bound −2·floatmax rounds
    # down to −Inf. No finite number can be reported, so the result is
    # indeterminate (W.GLOBAL.BOUND_NOT_FINITE), not `:bounded` with no bound.
    m = Model()
    @variable(m, x == 2)
    @objective(m, Min, -floatmax(Float64) * x)
    snap = _gbv_snap(m, [2.0])
    r = _GBV._qcqp_verified_lower_bound(snap; box=_GBV._qcqp_box(snap; exact=true))
    @test r.status == :indeterminate
    @test r.lower_bound === nothing
    @test r.diagnostics["nonfinite_bound"]
end

@testset "Global bound verified: the bound does not depend on BigFloat precision (review)" begin
    # min z s.t. 3z = 1: the optimum is 1/3, not a Float64. Rounding the exact
    # bound through a 24-bit BigFloat returned 0.33333334…, above 1/3. The
    # proved bound must sit at or below 1/3 (compared in exact rationals) at
    # any ambient precision, internally and through the API on an OPF model.
    third = Rational{BigInt}(1, 3)
    m = Model()
    @variable(m, -1 <= z <= 1)
    @constraint(m, 3z == 1)
    @objective(m, Min, z)
    function hook!(c)
        mm = opf_model(c)
        @variable(mm, -1 <= z3 <= 1, base_name = "z_third")
        @constraint(mm, 3z3 == 1)
        @objective(mm, Min, z3)
    end
    ctx = _gbv_engine("radial3_vmax.json"; model_hook! = hook!)
    for precision in (24, 53, 256)
        setprecision(BigFloat, precision) do
            r = _gbv_at(m, [0.3])
            @test r.status == :bounded
            @test Rational{BigInt}(r.lower_bound) <= third
            @test _gbv_tight(r.lower_bound, 1 / 3)
            b = BMOPFTools.bound_opf_global_optimum(ctx; method=:verified)
            @test b.status == :bounded && b.rigor == :verified
            @test Rational{BigInt}(b.lower_bound) <= third
            @test _gbv_tight(b.lower_bound, 1 / 3)
        end
    end
end

@testset "Global bound verified: a singular convex Hessian is tight on a box (review)" begin
    # min (x − y)² over [−10⁸, 10⁸]², zero multipliers: the optimum is 0
    # (x = y). The reduced Hessian [2 −2; −2 2] is positive semidefinite but
    # singular. A proved shift needs M + S ≻ 0 and pays ½ΣSᵢρᵢ² on a squared
    # radius of 10¹⁶ (about −4·10⁴ before). The zero-pivot proof gives the
    # unconstrained minimum −½gᵀM⁺g, which bounds the box minimum, and wins.
    m = Model()
    @variable(m, -1e8 <= x <= 1e8)
    @variable(m, -1e8 <= y <= 1e8)
    @objective(m, Min, (x - y)^2)
    r = _gbv_at(m, [0.0, 0.0]; multipliers=:zero)
    @test r.status == :bounded
    @test _gbv_tight(r.lower_bound, 0.0)
    @test r.diagnostics["boxed_block_treatment"] == ["semidefinite_minimum"]
    @test r.diagnostics["semidefinite_boxed_blocks"] == 1
    @test r.diagnostics["bound_source"] == "lagrangian"
    # Away from the optimum, at (3, 0): f = 9, gradient (6, −6) = M·(3, 0)
    # lies in the range of M, and 9 − ½gᵀM⁺g = 9 − ½·36/4·2 = 0 by hand.
    r = _gbv_at(m, [3.0, 0.0]; multipliers=:zero)
    @test _gbv_tight(r.lower_bound, 0.0)
    @test r.diagnostics["boxed_block_treatment"] == ["semidefinite_minimum"]
end

@testset "Global bound verified: boxed blocks fall back to the proved shift" begin
    # Negative: the semidefinite proof refuses, the shift decides.
    # (a) Singular with the gradient off the range: min (x − y)² + x over
    # [−1, 1]². f ≥ x ≥ −1 with equality at (−1, −1), so the optimum is −1.
    # At (0, 0), g = (1, 0) has a component on the null space (1, 1).
    m = Model()
    @variable(m, -1 <= x <= 1)
    @variable(m, -1 <= y <= 1)
    @objective(m, Min, (x - y)^2 + x)
    r = _gbv_at(m, [0.0, 0.0]; multipliers=:zero)
    @test r.status == :bounded
    @test r.lower_bound <= -1.0
    @test r.diagnostics["boxed_block_treatment"] == ["diagonal_shift"]
    @test r.diagnostics["semidefinite_boxed_blocks"] == 0
    @test r.terms["lagrangian_bound"] <= -1.0
    # (b) Indefinite: min x·y over [−1, 1]², optimum −1 at (1, −1). The
    # Hessian [0 1; 1 0] has a zero pivot with a nonzero column.
    m = Model()
    @variable(m, -1 <= x <= 1)
    @variable(m, -1 <= y <= 1)
    @objective(m, Min, x * y)
    r = _gbv_at(m, [0.0, 0.0]; multipliers=:zero)
    @test r.status == :bounded
    @test r.terms["lagrangian_bound"] <= -1.0
    @test r.diagnostics["boxed_block_treatment"] == ["diagonal_shift"]
end

@testset "Global bound verified: semidefinite boxed blocks at the boundary" begin
    # M = 0 with g = 0: a boxed coordinate that does not occur in the
    # objective, min z² + 0·w over z, w ∈ [−1, 1] with z = 0 fixed by the
    # anchor (optimum 0). Two decoupled blocks with g = 0. On [2] the shift
    # S = 0 is proved and both treatments give 0: a tie keeps the shift. On
    # [0] a shift must pay ½Sρ² > 0, while the zero-pivot proof gives 0.
    m = Model()
    @variable(m, -1 <= z <= 1)
    @variable(m, -1 <= w <= 1)
    @objective(m, Min, z^2 + 0 * w)
    r = _gbv_at(m, [0.0, 0.5]; multipliers=:zero)
    @test r.status == :bounded
    @test _gbv_tight(r.terms["lagrangian_bound"], 0.0)
    @test r.diagnostics["boxed_block_treatment"] == ["diagonal_shift", "semidefinite_minimum"]
    # M = 0 with g ≠ 0: min x over [−1, 1], zero multipliers. g is outside
    # the range of M = 0, so only the shift applies; its best value
    # −½g²/S − ½Sρ² ≤ −|g|ρ = −1 is valid and below the optimum −1, and the
    # objective's box bound −1 (exact) is returned.
    m = Model()
    @variable(m, -1 <= x <= 1)
    @objective(m, Min, x)
    r = _gbv_at(m, [0.0]; multipliers=:zero)
    @test r.diagnostics["boxed_block_treatment"] == ["diagonal_shift"]
    @test r.terms["lagrangian_bound"] <= -1.0
    @test r.lower_bound == -1.0
end

@testset "Global bound verified: the shift wins when both proofs succeed (review)" begin
    # min (x − y − 3)² over [−1, 1]², anchored at the origin, zero
    # multipliers. M = [2 −2; −2 2] is singular, g = (−6, 6) lies in its
    # range, and the unconstrained minimum is 0 (x − y = 3). On the box
    # x − y ≤ 2, so the optimum is 1, at (1, −1). Both proofs succeed; the
    # shift uses the box and wins.
    m = Model()
    @variable(m, -1 <= x <= 1)
    @variable(m, -1 <= y <= 1)
    @objective(m, Min, (x - y - 3)^2)
    r = _gbv_at(m, [0.0, 0.0]; multipliers=:zero)
    @test r.status == :bounded
    @test r.diagnostics["boxed_block_treatment"] == ["diagonal_shift"]
    @test r.diagnostics["bound_source"] == "lagrangian"
    @test _gbv_tight(r.lower_bound, 1.0)
    # The zero-pivot candidate alone: f(0) = 9, and −½gᵀM⁺g = −9 by hand,
    # so the unconstrained minimum 0.
    Q = Rational{BigInt}
    @test _GBV._exact_psd_min(Matrix{Q}([2 -2; -2 2]), Vector{Q}([-6, 6])) == Q(-9)
end

@testset "Global bound verified: shift_attempts = 0 keeps the semidefinite proof" begin
    # Boxed (x − y)² (optimum 0): with the shift disabled, the zero-pivot
    # proof still gives a verified 0. min x·y (indefinite) has no curvature
    # proof left: the Lagrangian path refuses, and the public result is the
    # objective's box bound, −1 = min of xy over [−1, 1]² (the optimum).
    m = Model()
    @variable(m, -1e8 <= x <= 1e8)
    @variable(m, -1e8 <= y <= 1e8)
    @objective(m, Min, (x - y)^2)
    r = _gbv_at(m, [0.0, 0.0]; multipliers=:zero, shift_attempts=0)
    @test r.status == :bounded
    @test _gbv_tight(r.lower_bound, 0.0)
    @test r.diagnostics["boxed_block_treatment"] == ["semidefinite_minimum"]
    m = Model()
    @variable(m, -1 <= x <= 1)
    @variable(m, -1 <= y <= 1)
    @objective(m, Min, x * y)
    s = _gb_snap_at(m, [0.0, 0.0])
    box = _GBV._qcqp_box(s; exact=true)
    inner = _GBV._qcqp_verified_lagrangian_bound(s; box=box, multipliers=:zero, shift_attempts=0)
    @test inner.status == :indeterminate
    @test inner.diagnostics["curvature_unverified"] == true
    r = _gbv_at(m, [0.0, 0.0]; multipliers=:zero, shift_attempts=0)
    @test r.status == :bounded
    @test r.diagnostics["bound_source"] == "objective_box"
    @test haskey(r.diagnostics, "lagrangian_refusal")
    @test r.lower_bound == -1.0                 # exact rational box bound
end

@testset "Global bound verified: terms and an unusable candidate (review)" begin
    # min z s.t. z = 0, candidate z = 1, zero multipliers: f(x) − L(x) = 0
    # exactly, and the anchor's projection onto z = 0 accounts for the 1.
    m = Model()
    @variable(m, -2 <= z <= 2)
    @constraint(m, z == 0)
    @objective(m, Min, z)
    r = _gbv_at(m, [1.0]; multipliers=:zero)
    @test r.terms["complementarity"] == 0.0 && r.terms["anchor_projection"] == 1.0   # exact rationals
    @test _gbv_tight(r.lower_bound, 0.0)
    # min 2⁵³ + x with x fixed at 1 and zero multipliers: f(x) − L(x) = 0
    # exactly. The objective 2⁵³ + 1 is not a Float64; subtracting from its
    # rounded-up report gave 1.
    m2 = Model()
    @variable(m2, x == 1)
    @objective(m2, Min, 2.0^53 + x)
    r = _gbv_at(m2, [1.0]; multipliers=:zero)
    @test r.terms["complementarity"] == 0.0 && r.terms["anchor_projection"] == 0.0   # exact rationals
    @test Rational{BigInt}(r.lower_bound) <= Rational{BigInt}(2)^53 + 1
    # A non-finite candidate coordinate used to throw from the rational
    # conversion; it is an unusable candidate.
    s = _gb_snap_at(m, [NaN])
    r = _GBV._qcqp_verified_lagrangian_bound(s; box=_GBV._qcqp_box(s; exact=true))
    @test r.status == :indeterminate
    @test r.diagnostics["nonfinite_candidate"] == 1
end

@testset "Global bound verified: certificate tracking stays sparse" begin
    # Repeated copies of x = 1 (consistent): no tracking pass at all. With one
    # contradictory copy, tracking is sparse. Before, a dense m×m rational
    # matrix was built up front (≈ 40 MB at 256 rows).
    function rows_model(k; contradiction=false)
        m = Model()
        @variable(m, -2 <= x <= 2)
        for _ in 1:k
            @constraint(m, x == 1)
        end
        contradiction && @constraint(m, x == 2)
        @objective(m, Min, x)
        return _gbv_snap(m, [1.0])
    end
    for contra in (false, true)
        snap = rows_model(255; contradiction=contra)
        box = _GBV._qcqp_box(snap; exact=true)
        _GBV._qcqp_verified_lower_bound(snap; box=box)          # compile
        bytes = @allocated _GBV._qcqp_verified_lower_bound(snap; box=box)
        @test bytes < GBV_ROW_TRACKING_BYTES
    end
    # Beyond the row budget the verified path refuses before allocating.
    snap = rows_model(1024)
    r = _GBV._qcqp_verified_lagrangian_bound(snap; box=_GBV._qcqp_box(snap; exact=true))
    @test r.status == :indeterminate && r.diagnostics["verified_too_large"]
end

@testset "Global bound snapshot: the hash is framed" begin
    # Unframed, an affine objective with coefficients (reinterpret(Float64, 4),
    # 1, 1) on x₁..x₃ and a quadratic one x₁x₃ + x₂x₄ wrote the same bytes:
    # [c, 1, 2, 3, bits 4, 1.0, 1.0]. Both models are shown to collide under
    # that encoding, and to differ under the framed one.
    tiny = reinterpret(Float64, Int64(4))
    function model(kind)
        m = Model()
        @variable(m, x[1:4])
        foreach(v -> fix(v, 1.0), x)
        kind == :affine ? @objective(m, Min, tiny * x[1] + x[2] + x[3]) :
                          @objective(m, Min, x[1] * x[3] + x[2] * x[4])
        return _GBV._qcqp_snapshot(m)
    end
    old_stream(p) = (io = IOBuffer(); write(io, p.constant);
                     write(io, p.a.nzind, p.a.nzval);
                     write(io, p.Q.I, p.Q.J, p.Q.V); take!(io))
    sa, sq = model(:affine), model(:quadratic)
    @test old_stream(sa.objective) == old_stream(sq.objective)      # the collision
    @test sa.provenance["coefficient_hash"] != sq.provenance["coefficient_hash"]
end
