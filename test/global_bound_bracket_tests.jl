# Witness upper bound and optimality bracket (issue #590).
#
# Expected values are closed-form optima of tiny models and the stored Gurobi
# bounds of test/global_optimality_tests.jl. The witness check is exact
# (rational) arithmetic on the stored rows, so expected violations below are
# derived by hand.

using JuMP
using SparseArrays: nonzeroinds

const _GBB = Base.get_extension(BMOPFTools, :BMOPFOpfExt)

# Default feasibility tolerance of BMOPFTools.assess_opf_global_optimality (a normalized
# violation, the first-order distance to a row's surface in model units).
const GBB_FEASIBILITY_TOL = 1e-8

@testset "Global bracket: witness check is exact and scale-invariant" begin
    # min x over 0 ≤ x ≤ 1 with ε·x ≥ ε: optimum 1. At x = 0 the residual is
    # only ε, but the normalized violation is ε/ε = 1 for every ε: the
    # infeasible point can never pass the feasibility tolerance.
    for ε in (1e-3, 1e-12)
        m = Model()
        @variable(m, 0 <= x <= 1)
        @constraint(m, ε * x >= ε)
        @objective(m, Min, x)
        snap = _GBB._qcqp_snapshot(m)
        wc = _GBB._qcqp_witness_check(snap, [0.0])
        @test wc.objective == 0.0
        @test wc.max_violation >= 1.0
        @test wc.violations == 1
        ok = _GBB._qcqp_witness_check(snap, [1.0])
        @test ok.max_violation == 0.0
        @test ok.objective == 1.0
    end

    # The objective is evaluated exactly and rounded up: the reported value is
    # never below the exact rational 3·fl(0.1).
    m = Model()
    @variable(m, 0 <= x <= 10)
    @objective(m, Min, 0.1 * x)
    snap = _GBB._qcqp_snapshot(m)
    wc = _GBB._qcqp_witness_check(snap, [3.0])
    @test Rational{BigInt}(wc.objective) >= 3 * Rational{BigInt}(0.1)
end

const GBB_GUROBI = Dict("radial3_vmax.json" => -6.766187230199,
                        "fourwire2_vmax.json" => -1.914907280752)

function _gbb_engine(file; per_unit=true, kw...)
    net = parse_bmopf(joinpath(@__DIR__, "data", "global_optimality", file))
    ctx = build_opf_model(net; optimizer=Ipopt.Optimizer, per_unit=per_unit, kw...)
    for (k, v) in SOLVER_TIGHT
        set_attribute(opf_model(ctx), k, v)
    end
    optimize_opf!(ctx)
    return ctx
end

# Exactly feasible point of radial3 with its loads set to zero: every bus
# voltage equal to the source's (read from its fixing rows), every current
# zero. Ohm's law, KCL and the power rows then hold exactly, and the voltage
# limits hold (1000 V within [950, 1030] V).
function _gbb_zero_load_ctx(; kw...)
    net = parse_bmopf(joinpath(@__DIR__, "data", "global_optimality", "radial3_vmax.json"))
    for l in values(net["load"])
        l["p_nom"] = [0.0]
        l["q_nom"] = [0.0]
    end
    ctx = build_opf_model(net; optimizer=Ipopt.Optimizer, kw...)
    for (k, v) in SOLVER_TIGHT
        set_attribute(opf_model(ctx), k, v)
    end
    optimize_opf!(ctx)
    return ctx
end

function _gbb_zero_load_point(ctx)
    snap = _GBB._qcqp_snapshot(ctx)
    w = zeros(length(snap.variables))
    for r in snap.rows
        r.kind == :variable && r.lo == r.hi && (w[only(nonzeroinds(r.poly.a))] = r.lo)
    end
    src(nm) = w[findfirst(==(nm), snap.names)]
    for (i, nm) in enumerate(snap.names)
        m = match(r"^(vr|vi)_(b2|b3)_1$", nm)
        m === nothing || (w[i] = src(string(m[1], "_sourcebus_1")))
    end
    return snap, w
end

@testset "Global bracket: a solver candidate gives diagnostics, not an upper bound" begin
    # A floating-point solver point does not satisfy the equalities exactly,
    # so it gives no upper bound; its exactly evaluated objective is reported
    # as a diagnostic and lies within the gap tolerance of Gurobi's bound.
    for file in ("radial3_vmax.json", "fourwire2_vmax.json")
        ctx = _gbb_engine(file)
        b = BMOPFTools.assess_opf_global_optimality(ctx)
        @test b.status == :open
        @test b.rigor == :estimate
        @test b.upper_bound === nothing
        @test b.witness["kind"] == "candidate"
        @test !b.witness["feasible_exactly"]
        @test b.witness["rows_violated"] > 0
        @test any(f -> f.code == "W.GLOBAL.WITNESS_INFEASIBLE", b.findings)
        g = GBB_GUROBI[file]
        tol = max(GLOBAL_OPTIMALITY_GAP_ATOL, GLOBAL_OPTIMALITY_GAP_RTOL * abs(g))
        @test b.lower_bound <= g + tol
        @test abs(b.witness["objective"] - g) <= tol
        d = BMOPFTools.optimality_bracket_to_dict(b)
        @test d["status"] == "open" && d["upper_bound"] === nothing
    end
end

@testset "Global bracket: joint infeasibility cannot close the bracket (review P1)" begin
    # Issue #590 review: with −1 ≤ x ≤ 0, 0 ≤ y ≤ 1 and x + 2⁻⁶⁰y ≥ 2⁻⁶⁰ the only
    # feasible point is x = 0, y = 1, so min y² has optimum 1. The point
    # x = y = 0 violates the last row by a tiny normalized amount and has
    # objective 0. With zero multipliers it used to close the bracket at 0.
    function hook!(ctx)
        m = opf_model(ctx)
        @variable(m, -1 <= xh <= 0, base_name = "xh")
        @variable(m, 0 <= yh <= 1, base_name = "yh")
        @constraint(m, xh + 2.0^-60 * yh >= 2.0^-60)
        @objective(m, Min, yh^2)
    end
    ctx = _gbb_engine("radial3_vmax.json"; model_hook! = hook!)
    b = BMOPFTools.assess_opf_global_optimality(ctx;
        witness=Dict("xh" => 0.0, "yh" => 0.0), multipliers=:zero, repair=false)
    @test b.upper_bound === nothing
    @test !(b.status in (:closed, :closed_estimate))
    @test b.witness["max_normalized_violation"] <= GBB_FEASIBILITY_TOL   # tiny, yet infeasible
    @test b.witness["rows_violated"] >= 1
end

@testset "Global bracket: an exactly feasible witness closes the bracket as an estimate" begin
    # min z s.t. z² = 1 added to the zero-load radial3 network: solved from
    # z = 1 (local), global optimum −1. The witness is the exactly feasible
    # network point with z = −1, which satisfies every row exactly.
    function hook!(ctx)
        m = opf_model(ctx)
        @variable(m, z, base_name = "z_witness", start = 1.0)
        @constraint(m, z^2 == 1)
        @objective(m, Min, z)
    end
    ctx = _gbb_zero_load_ctx(; model_hook! = hook!)
    @test value(variable_by_name(opf_model(ctx), "z_witness")) ≈ 1.0
    snap, w = _gbb_zero_load_point(ctx)
    w[findfirst(==("z_witness"), snap.names)] = -1.0
    @test _GBB._qcqp_witness_check(snap, w).violations == 0
    b = BMOPFTools.assess_opf_global_optimality(ctx; witness=w)
    @test b.witness["feasible_exactly"]
    @test b.upper_bound == -1.0
    @test b.lower_bound <= -1.0
    @test b.status == :closed_estimate          # :closed needs a verified bound

    # The candidate (z = 1, network point from the solver) stays open.
    b1 = BMOPFTools.assess_opf_global_optimality(ctx)
    @test b1.status == :open
    @test b1.upper_bound === nothing
end

@testset "Global bracket: status helper and crossed bounds" begin
    close(lb, ub; rigor=:estimate) = _GBB._gb_bracket_close(lb, ub, rigor, :bounded, 1e-6, 1e-6)
    st, gap, tol, f = close(-1.0, -1.0)
    @test st == :closed_estimate && isempty(f)
    @test close(-1.0, -1.0; rigor=:verified)[1] == :closed
    st, _, _, f = close(-2.0, 0.0)
    @test st == :open && only(f).code == "I.GLOBAL.BRACKET_OPEN"
    # An exactly feasible witness below the lower bound: the estimate is wrong.
    st, _, _, f = close(0.0, -1.0)
    @test st == :indeterminate && only(f).code == "E.GLOBAL.CROSSED_BOUNDS"
    # Crossed endpoints never close, however small the crossing and whatever
    # the tolerance (review): the smallest possible crossing at 1.
    for rigor in (:verified, :estimate)
        st, _, _, f = close(nextfloat(1.0), 1.0; rigor)
        @test st == :indeterminate && only(f).code == "E.GLOBAL.CROSSED_BOUNDS"
    end
    @test close(nothing, 1.0)[1] == :open
end

@testset "Global bracket: infeasible witness gives no upper bound" begin
    ctx = _gbb_engine("radial3_vmax.json")
    # Move one voltage far outside its 1030 V cap (per unit: any large value).
    vr = opf_object(ctx, OpfModelKey(:variable, :vr, ("b3", "1")))
    b = BMOPFTools.assess_opf_global_optimality(ctx; witness=Dict(vr => 10.0), repair=false)
    @test b.status == :open
    @test b.upper_bound === nothing
    f = only(x for x in b.findings if x.code == "W.GLOBAL.WITNESS_INFEASIBLE")
    @test f.detail["normalized_violation"] > GBB_FEASIBILITY_TOL
    @test f.detail["repair_attempted"] == false
    @test b.lower_bound !== nothing      # the lower bound stays available
end

@testset "Global bracket: refused content blocks the witness and the bound" begin
    hook!(ctx) = @constraint(opf_model(ctx), sin(first(all_variables(opf_model(ctx)))) <= 2)
    ctx = _gbb_engine("radial3_vmax.json"; model_hook! = hook!)
    b = BMOPFTools.assess_opf_global_optimality(ctx)
    @test b.status == :inapplicable
    @test b.upper_bound === nothing && b.lower_bound === nothing
    @test any(f -> f.code == "W.GLOBAL.WITNESS_UNCHECKED", b.findings)
end

@testset "Global bracket: repaired witness" begin
    # The repair reaches the ε·x ≥ ε optimum only to rounding, x ≈ 1: a
    # diagnostic. It is accepted only where the projection is exactly feasible.
    m = Model()
    @variable(m, 0 <= x <= 1)
    @constraint(m, 1e-12 * x >= 1e-12)
    @objective(m, Min, x)
    snap = _GBB._qcqp_snapshot(m)
    rep = _GBB._gb_repair(snap, [0.0])
    @test rep.success
    @test _GBB._qcqp_witness_check(snap, rep.x).max_violation <= GBB_FEASIBILITY_TOL

    # Zero-load network point plus a variable q ∈ [0, 1] supplied at 2: only
    # the q bound is violated, the projection moves q inside its bound and
    # leaves the exact network rows untouched, so the repaired point is
    # exactly feasible and gives an upper bound. Optimum of min q is 0; the
    # repaired q ≈ 1 is feasible but not optimal, so the bracket stays open.
    function hook!(ctx)
        m = opf_model(ctx)
        @variable(m, 0 <= q <= 1, base_name = "q_repair", start = 0.5)
        @objective(m, Min, q)
    end
    ctx = _gbb_zero_load_ctx(; model_hook! = hook!)
    snap, w = _gbb_zero_load_point(ctx)
    iq = findfirst(==("q_repair"), snap.names)
    w[iq] = 2.0
    b0 = BMOPFTools.assess_opf_global_optimality(ctx; witness=w, repair=false)
    @test b0.upper_bound === nothing
    b = BMOPFTools.assess_opf_global_optimality(ctx; witness=w)
    @test b.witness["kind"] == "repaired_supplied"
    @test b.witness["feasible_exactly"]
    @test b.witness["repair"]["accepted"]
    @test any(f -> f.code == "I.GLOBAL.WITNESS_REPAIRED", b.findings)
    @test 0 <= b.upper_bound <= 1
    @test b.lower_bound <= 0 + GBB_FEASIBILITY_TOL

    # A perturbed solver candidate: the projection gets close but not exactly
    # feasible, so it is reported and not used.
    ctx = _gbb_engine("radial3_vmax.json")
    pert = (1 + 1e-7) .* value.(all_variables(opf_model(ctx)))
    b = BMOPFTools.assess_opf_global_optimality(ctx; witness=pert)
    @test b.upper_bound === nothing
    @test b.witness["repair"]["attempted"]
    @test !b.witness["repair"]["accepted"]
    @test b.witness["repair"]["repaired_max_normalized_violation"] <
          b.witness["repair"]["original_max_normalized_violation"]
end

@testset "Global bracket: a pinned variable cannot hide a violation" begin
    # x is fixed to 0 and appears with a huge coefficient in 1e9·x + y = 0, as
    # a grounding admittance on a neutral fixed at zero does in a KCL row. At
    # y = 1e-3 the row is violated by 1e-3; divided by the full gradient
    # (≈ 1e9) that would look like 1e-12, but x cannot move, so the
    # normalization uses the gradient over the free variable y only: the
    # normalized violation is 1e-3 (by hand), far above the tolerance.
    m = Model()
    @variable(m, x)
    fix(x, 0.0)
    @variable(m, -1 <= y <= 1)
    @constraint(m, 1e9 * x + y == 0)
    @objective(m, Min, y)
    snap = _GBB._qcqp_snapshot(m)
    ix, iy = snap.index[x], snap.index[y]
    w = zeros(2); w[iy] = 1e-3
    wc = _GBB._qcqp_witness_check(snap, w)
    @test wc.max_violation >= 1e-3
    @test wc.max_violation > GBB_FEASIBILITY_TOL
    # The repair keeps the pinned variable exactly at its value and moves y.
    rep = _GBB._gb_repair(snap, w)
    @test rep.success
    @test rep.x[ix] == 0.0          # a fixing row's value, a sentinel
    @test _GBB._qcqp_witness_check(snap, rep.x).max_violation <= GBB_FEASIBILITY_TOL
end

@testset "Global bracket: partial witness on an unsolved model is refused" begin
    net = parse_bmopf(joinpath(@__DIR__, "data", "global_optimality", "radial3_vmax.json"))
    ctx = build_opf_model(net; optimizer=Ipopt.Optimizer)
    enforce_kcl!(ctx)
    @test_throws ArgumentError BMOPFTools.assess_opf_global_optimality(ctx;
        witness=Dict("vr_b3_1" => 1.0))
end
