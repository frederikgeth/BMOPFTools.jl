# Witness upper bound and optimality bracket (issue #590, PR 4).
#
# Expected values are closed-form optima of tiny models and the stored Gurobi
# bounds of test/global_optimality_tests.jl. The witness check is exact
# (rational) arithmetic on the stored rows, so expected violations below are
# derived by hand.

using JuMP

const _GBB = Base.get_extension(BMOPFTools, :BMOPFOpfExt)

# Default feasibility tolerance of assess_opf_global_optimality (a normalized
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

@testset "Global bracket: closed on the engine cases" begin
    for file in ("radial3_vmax.json", "fourwire2_vmax.json")
        ctx = _gbb_engine(file)
        b = assess_opf_global_optimality(ctx)
        @test b.status == :closed
        @test b.witness["kind"] == "candidate"
        @test b.witness["feasible_to_tolerance"]
        # The bracket contains Gurobi's bound within the gap tolerance.
        g = GBB_GUROBI[file]
        tol = max(GLOBAL_OPTIMALITY_GAP_ATOL, GLOBAL_OPTIMALITY_GAP_RTOL * abs(g))
        @test b.lower_bound <= g + tol
        @test b.upper_bound >= g - tol
        @test 0 <= b.gap <= b.tolerance
        d = optimality_bracket_to_dict(b)
        @test d["status"] == "closed" && d["bound"]["status"] == "bounded"
    end
end

@testset "Global bracket: wrong local optimum stays open; a supplied witness closes it" begin
    # min x s.t. x² = 1 solved from x = 1: the candidate's objective 1 is far
    # above the lower bound −1, so the bracket is open. The supplied witness
    # x = −1 (the global optimum) closes it. A JuMP model is wrapped in a
    # staged OPF context through a model_hook! that replaces the objective
    # and adds the row, so the public API applies.
    function hook!(ctx)
        m = opf_model(ctx)
        @variable(m, z, base_name = "z_witness", start = 1.0)
        @constraint(m, z^2 == 1)
        @objective(m, Min, z)
    end
    ctx = _gbb_engine("radial3_vmax.json"; model_hook! = hook!)
    m = opf_model(ctx)
    z = variable_by_name(m, "z_witness")
    @test value(z) ≈ 1.0
    b = assess_opf_global_optimality(ctx)
    @test b.status == :open
    @test b.lower_bound <= -1.0
    @test b.upper_bound ≈ 1.0
    @test any(f -> f.code == "I.GLOBAL.BRACKET_OPEN", b.findings)

    b2 = assess_opf_global_optimality(ctx; witness=Dict("z_witness" => -1.0))
    @test b2.status == :closed
    @test b2.witness["kind"] == "supplied"
    @test b2.upper_bound == -1.0
end

@testset "Global bracket: infeasible witness gives no upper bound" begin
    ctx = _gbb_engine("radial3_vmax.json")
    m = opf_model(ctx)
    # Move one voltage far outside its 1030 V cap (per unit: any large value).
    vr = opf_object(ctx, OpfModelKey(:variable, :vr, ("b3", "1")))
    b = assess_opf_global_optimality(ctx; witness=Dict(vr => 10.0), repair=false)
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
    b = assess_opf_global_optimality(ctx)
    @test b.status == :inapplicable
    @test b.upper_bound === nothing && b.lower_bound === nothing
    @test any(f -> f.code == "W.GLOBAL.WITNESS_UNCHECKED", b.findings)
end

@testset "Global bracket: crossed bounds are an inconsistency" begin
    # min z s.t. z² = 1 has lower bound ≈ −1. The witness z = −2 violates the
    # row (normalized violation |4 − 1| / |2·(−2)| = 0.75) but passes a
    # deliberately loose tolerance of 1, and its objective −2 lies below the
    # lower bound: the bracket must report the inconsistency, not close.
    function hook!(ctx)
        m = opf_model(ctx)
        @variable(m, z, base_name = "z_witness", start = 1.0)
        @constraint(m, z^2 == 1)
        @objective(m, Min, z)
    end
    ctx = _gbb_engine("radial3_vmax.json"; model_hook! = hook!)
    b = assess_opf_global_optimality(ctx; witness=Dict("z_witness" => -2.0),
                                     feasibility_tolerance=1.0)
    @test b.upper_bound == -2.0
    @test b.status == :indeterminate
    @test any(f -> f.code == "E.GLOBAL.CROSSED_BOUNDS", b.findings)
end

@testset "Global bracket: repaired witness" begin
    # The ε·x ≥ ε example: projection takes the infeasible x = 0 to x ≈ 1, the
    # optimum, where the exact check passes.
    m = Model()
    @variable(m, 0 <= x <= 1)
    @constraint(m, 1e-12 * x >= 1e-12)
    @objective(m, Min, x)
    snap = _GBB._qcqp_snapshot(m)
    rep = _GBB._gb_repair(snap, [0.0])
    @test rep.success
    @test _GBB._qcqp_witness_check(snap, rep.x).max_violation <= GBB_FEASIBILITY_TOL

    # Engine: the candidate with every coordinate scaled by 1 + 1e-7 misses the
    # 1e-8 tolerance; the repaired point passes, gives a valid upper bound
    # (not below Gurobi's bound minus tolerance) and closes the bracket.
    ctx = _gbb_engine("radial3_vmax.json")
    xs = value.(all_variables(opf_model(ctx)))
    pert = (1 + 1e-7) .* xs
    b0 = assess_opf_global_optimality(ctx; witness=pert, repair=false)
    @test b0.upper_bound === nothing
    b = assess_opf_global_optimality(ctx; witness=pert)
    @test b.witness["kind"] == "repaired_supplied"
    @test b.witness["feasible_to_tolerance"]
    @test b.witness["repair"]["accepted"]
    @test b.witness["repair"]["original_max_normalized_violation"] > GBB_FEASIBILITY_TOL
    @test any(f -> f.code == "I.GLOBAL.WITNESS_REPAIRED", b.findings)
    g = GBB_GUROBI["radial3_vmax.json"]
    tol = max(GLOBAL_OPTIMALITY_GAP_ATOL, GLOBAL_OPTIMALITY_GAP_RTOL * abs(g))
    @test b.upper_bound >= g - tol
    @test b.status == :closed

    # A large displacement: whatever the projection reaches, an accepted
    # repair must still give a valid upper bound.
    vr = opf_object(ctx, OpfModelKey(:variable, :vr, ("b3", "1")))
    b = assess_opf_global_optimality(ctx; witness=Dict(vr => 10.0))
    if b.upper_bound !== nothing
        @test b.upper_bound >= g - tol
        @test b.witness["repair"]["accepted"]
    else
        @test any(f -> f.code == "W.GLOBAL.WITNESS_INFEASIBLE", b.findings)
    end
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
    @test_throws ArgumentError assess_opf_global_optimality(ctx;
        witness=Dict("vr_b3_1" => 1.0))
end
