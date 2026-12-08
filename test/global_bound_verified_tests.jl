# Verified lower bound, exact reference path (issue #590 review milestone).
#
# Expected values: closed-form optima, the stored Gurobi global lower bounds of
# test/global_optimality_tests.jl, and the review's counterexamples. The
# verified bound must never exceed the optimum; where tight it is compared with
# the optimum within GB_VERIFIED_SHIFT_RTOL. The Float64 estimate (dense and
# sparse paths) is checked against it.

using JuMP
import JSON3

const _GBV = Base.get_extension(BMOPFTools, :BMOPFOpfExt)

# The verified bound loses the curvature shift σ·R²/2, with σ proposed as
# max(0, −λ_min) + 1e-12·max(1, |λ|) relative: on these unit-scale cases at
# most ~1e-11 relative (floor 1).
const GB_VERIFIED_SHIFT_RTOL = 1e-10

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
    # Zero multipliers: the unconstrained minimum of the objective, 0 (by hand).
    @test _gbv_tight(_gbv(m; multipliers=:zero).lower_bound, 0.0)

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
    @test sort(abs.(collect(values(cert["combination"])))) == [1.0, 1.0]
    @test abs(cert["contradiction"]) == 1.0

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
    b = BMOPFTools.bound_opf_global_optimum(ctx; method=:verified, shift_attempts=0)
    @test b.status == :indeterminate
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
    # proves a shift and gives a valid (looser) bound on an indefinite block.
    Q = Rational{BigInt}
    M = Q[-2 1; 1 0]
    res = _GBV._prove_diagonal_shift(M, Q[0, 0], Q[1, 1], 1; propose=false)
    @test res !== nothing && res[3]                     # fallback used
    (L, D), S, _ = res
    @test all(>(0), D)                                  # M + diag(S) ≻ 0, exactly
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
