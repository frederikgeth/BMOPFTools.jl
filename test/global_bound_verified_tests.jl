# Verified lower bound, exact reference path (issue #590 review milestone).
#
# Expected values: closed-form optima, the stored Gurobi global lower bounds of
# test/global_optimality_tests.jl, and the review's counterexamples. The
# verified bound must never exceed the optimum; where tight it is compared with
# the optimum within GB_VERIFIED_SHIFT_RTOL. The Float64 estimate (dense and
# sparse paths) is checked against it.

using JuMP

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

    # Inconsistent equalities: no feasible point, proved exactly; +Inf is a
    # valid lower bound.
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
    @test r.lower_bound == Inf
    @test r.diagnostics["equalities_inconsistent"]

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
