# Witness upper bound and optimality bracket (issue #590).
#
# Expected values are closed-form optima of tiny models and the stored Gurobi
# bounds of test/global_optimality_tests.jl. The witness check is exact
# (rational) arithmetic on the stored rows, so expected violations below are
# derived by hand.

using JuMP
using SparseArrays: nonzeroinds, sparsevec

const _GBB = Base.get_extension(BMOPFTools, :BMOPFOpfExt)

# Normalized violation (the first-order distance to a row's surface in model
# units) that a solver-style feasibility test would accept: the order of
# Ipopt's default constraint tolerance. The tests contrast it with exact
# feasibility; the bracket itself never uses such a tolerance.
const GBB_NEAR_FEASIBLE = 1e-8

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

# Relative slack on a normalized violation whose exact value is 1: the gradient
# norm is one rounded Float64 operation chain (a few ulps) and the quotient is
# rounded up once more.
const GBB_NORM_ROUNDING = 8 * eps(Float64)

@testset "Global bracket: the normalized violation is scale-free at extreme scales" begin
    # a·x ≥ a at x = 0: violation a, gradient a, normalized violation exactly 1
    # for every a > 0 (by hand). Squaring 1e200 overflows and squaring 1e-200
    # underflows, which used to report 5e-324 and 1e-200 (review).
    for a in (1.0, 1e200, 1e-200)
        m = Model()
        @variable(m, 0 <= x <= 1)
        @constraint(m, a * x >= a)
        @objective(m, Min, x)
        snap = _GBB._qcqp_snapshot(m)
        wc = _GBB._qcqp_witness_check(snap, [0.0])
        @test wc.violations == 1
        @test 1.0 <= wc.max_violation <= 1.0 + GBB_NORM_ROUNDING
        # The Float64 measure the repair stops on agrees.
        @test 1.0 - GBB_NORM_ROUNDING <= _GBB._gb_float_violation(snap, [0.0]) <=
              1.0 + GBB_NORM_ROUNDING
    end
end

@testset "Global bracket: a vanishing free gradient is not normalized (review)" begin
    # u is fixed at 0 and 1e12·u + z² ≥ 1 is violated by 1 at u = z = 0. The
    # derivative along z, the only coordinate that can move, is 2z = 0, and
    # every feasible point needs |z| ≥ 1. Falling back to the pinned
    # coefficient reported 1e-12 and let the repair declare success.
    m = Model()
    @variable(m, u)
    fix(u, 0.0)
    @variable(m, -2 <= z <= 2)
    @constraint(m, 1e12 * u + z^2 >= 1)
    @objective(m, Min, z)
    snap = _GBB._qcqp_snapshot(m)
    w = zeros(2)
    wc = _GBB._qcqp_witness_check(snap, w)
    @test wc.violations == 1
    @test wc.unnormalized == 1
    @test wc.max_violation == Inf           # the "unavailable" sentinel
    @test _GBB._gb_float_violation(snap, w) == Inf
    rep = _GBB._gb_repair(snap, w)
    @test !rep.success
    @test rep.x == w                        # no first-order step exists: untouched
    # Away from the stationary point the same row has a first-order measure:
    # at z = 1/2 the violation is 3/4 and the free gradient is 2z = 1.
    w[snap.index[z]] = 0.5
    wc = _GBB._qcqp_witness_check(snap, w)
    @test wc.unnormalized == 0
    @test 0.75 <= wc.max_violation <= 0.75 * (1 + GBB_NORM_ROUNDING)
end

@testset "Global bracket: the gradient norm may overflow, the ratio may not (review)" begin
    # a·(x₁+x₂+x₃+x₄) ≥ a at x = 0: violation a, gradient norm 2a, normalized
    # violation 1/2 for every a > 0 (by hand). At a = 1e308 the norm 2e308 is
    # beyond the Float64 range, and the raw violation used to be reported.
    for a in (1.0, 1e308, 1e-300)
        m = Model()
        @variable(m, 0 <= x[1:4] <= 1)
        @constraint(m, a * sum(x) >= a)
        @objective(m, Min, sum(x))
        snap = _GBB._qcqp_snapshot(m)
        wc = _GBB._qcqp_witness_check(snap, zeros(4))
        @test wc.violations == 1 && wc.unnormalized == 0
        @test 0.5 <= wc.max_violation <= 0.5 * (1 + GBB_NORM_ROUNDING)
        fv = _GBB._gb_float_violation(snap, zeros(4))
        @test 0.5 * (1 - GBB_NORM_ROUNDING) <= fv <= 0.5 * (1 + GBB_NORM_ROUNDING)
    end
end

@testset "Global bracket: rounding up cannot hide a crossed witness (review)" begin
    # min 1 − 2⁻⁵⁵x with x fixed at 1: the exact objective 1 − 2⁻⁵⁵ is not a
    # Float64, and it rounds up to 1.0. Against a lower bound of 1.0 the exact
    # value is crossed, although the reported endpoint equals the bound.
    m = Model()
    @variable(m, 1 <= x <= 1)
    @objective(m, Min, 1 - 2.0^-55 * x)
    snap = _GBB._qcqp_snapshot(m)
    wc = _GBB._qcqp_witness_check(snap, [1.0])
    @test wc.violations == 0
    @test wc.objective == 1.0                                  # rounded up, by hand
    @test wc.objective_exact == 1 - big(1) // big(2)^55        # the exact rational
    for rigor in (:verified, :estimate)
        st, _, _, f = _GBB._gb_bracket_close(1.0, wc.objective, rigor, :bounded, 0.0, 0.0;
                                             ub_exact=wc.objective_exact)
        @test st == :indeterminate && only(f).code == "E.GLOBAL.CROSSED_BOUNDS"
        # An objective that equals the bound exactly still closes.
        st, _, _, f = _GBB._gb_bracket_close(1.0, 1.0, rigor, :bounded, 0.0, 0.0;
                                             ub_exact=big(1) // 1)
        @test st == (rigor == :verified ? :closed : :closed_estimate) && isempty(f)
    end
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

# Slack on the objective of a repaired point above the bound it was pulled
# onto: the default repair margin (1e-9, a normalized distance) times the
# row's gradient norm in the units of Σx (2 for four unit coefficients), with
# a factor of five for the rounding of the step.
const GBB_REPAIR_OVERSHOOT = 1e-8

@testset "Global bracket: the repair projects rows at any scale (review)" begin
    # a·(x₁+x₂+x₃+x₄) ≥ a with 0 ≤ xᵢ ≤ 1, supplied at x = 0 on top of the
    # exactly feasible zero-load network point, through the public API. The
    # row is Σx ≥ 1 for every a > 0, so the minimum-norm projection is
    # xᵢ = 1/4 (plus the margin) and min Σx has the optimum 1 (by hand). At
    # a = 1e308 the gradient norm 2e308 overflows; the projection used to skip
    # the row and leave the witness infeasible.
    for a in (1.0, 1e308)
        function hook!(ctx)
            m = opf_model(ctx)
            @variable(m, 0 <= xs[i=1:4] <= 1, base_name = "x_scale", start = 0.5)
            @constraint(m, a * sum(xs) >= a)
            @objective(m, Min, sum(xs))
        end
        ctx = _gbb_zero_load_ctx(; model_hook! = hook!)
        snap, w = _gbb_zero_load_point(ctx)
        ix = findall(startswith("x_scale"), snap.names)
        @test length(ix) == 4
        w[ix] .= 0.0
        b0 = BMOPFTools.assess_opf_global_optimality(ctx; witness=w)
        @test b0.upper_bound === nothing
        @test 0.5 <= b0.witness["max_normalized_violation"] <= 0.5 * (1 + GBB_NORM_ROUNDING)
        b = BMOPFTools.assess_opf_global_optimality(ctx; witness=w, repair=true)
        @test b.witness["kind"] == "repaired_supplied"
        @test b.witness["feasible_exactly"]
        @test b.witness["repair"]["accepted"] && b.witness["repair"]["iterations"] == 1
        @test 1.0 <= b.upper_bound <= 1.0 + GBB_REPAIR_OVERSHOOT
        @test all(x -> 0.25 <= x <= 0.25 + GBB_REPAIR_OVERSHOOT, b.point[ix])
    end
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
        # The repair is opt-in, and the point reported on is the candidate.
        @test b.witness["repair"] === nothing
        @test !haskey(b.witness, "feasibility_tolerance")
        @test b.point == value.(all_variables(opf_model(ctx)))   # a copy of stored values
        g = GBB_GUROBI[file]
        tol = max(GLOBAL_OPTIMALITY_GAP_ATOL, GLOBAL_OPTIMALITY_GAP_RTOL * abs(g))
        @test b.lower_bound <= g + tol
        @test abs(b.witness["objective"] - g) <= tol
        d = BMOPFTools.optimality_bracket_to_dict(b)
        @test d["status"] == "open" && d["upper_bound"] === nothing
        @test !haskey(d, "point")
        @test BMOPFTools.optimality_bracket_to_dict(b; include_point=true)["point"] == b.point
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
    @test b.witness["max_normalized_violation"] <= GBB_NEAR_FEASIBLE   # tiny, yet infeasible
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
    # An exactly feasible witness refutes an infeasibility report, verified or
    # not: the status is indeterminate and no gap is reported.
    for rigor in (:verified, :estimate)
        st, gap, tol, f = _GBB._gb_bracket_close(nothing, 1.0, rigor, :infeasible, 1e-6, 1e-6)
        @test st == :indeterminate && gap === nothing && tol === nothing
        @test only(f).code == "E.GLOBAL.INFEASIBILITY_CONTRADICTED"
        @test only(f).detail["rigor"] == string(rigor)
    end
    # Without a witness the infeasibility report stands.
    st, _, _, f = _GBB._gb_bracket_close(nothing, nothing, :verified, :infeasible, 1e-6, 1e-6)
    @test st == :infeasible && isempty(f)
end

@testset "Global bracket: invalid arguments are refused" begin
    # Tolerances and repair settings outside their documented domains throw
    # instead of producing a bracket.
    ctx = _gbb_engine("radial3_vmax.json")
    for kw in ((; gap_atol=-1.0), (; gap_rtol=NaN), (; gap_atol=Inf),
               (; repair_margin=-1.0), (; repair_margin=NaN),
               (; repair_target=0.0), (; repair_target=-1.0), (; repair_target=NaN))
        @test_throws ArgumentError BMOPFTools.assess_opf_global_optimality(ctx; kw...)
    end
    # The removed keyword is not silently accepted.
    @test_throws MethodError BMOPFTools.assess_opf_global_optimality(ctx;
        feasibility_tolerance=1e-8)
end

@testset "Global bracket: a shared variable name is refused in a witness" begin
    second = Ref{Any}()
    function hook!(ctx)
        m = opf_model(ctx)
        @variable(m, 0 <= d1 <= 1, base_name = "dup_name")
        @variable(m, 0 <= d2 <= 1, base_name = "dup_name")
        second[] = d2
    end
    ctx = _gbb_engine("radial3_vmax.json"; model_hook! = hook!)
    @test_throws ArgumentError BMOPFTools.assess_opf_global_optimality(ctx;
        witness=Dict("dup_name" => 0.5))
    # Keyed by the variable, the entry is unambiguous.
    v = second[]
    b = BMOPFTools.assess_opf_global_optimality(ctx; witness=Dict(v => 0.5))
    i = findfirst(==(v), all_variables(opf_model(ctx)))
    @test b.point[i] == 0.5        # the supplied value, stored unchanged
end

@testset "Global bracket: infeasible witness gives no upper bound" begin
    ctx = _gbb_engine("radial3_vmax.json")
    # Move one voltage far outside its 1030 V cap (per unit: any large value).
    vr = opf_object(ctx, OpfModelKey(:variable, :vr, ("b3", "1")))
    b = BMOPFTools.assess_opf_global_optimality(ctx; witness=Dict(vr => 10.0), repair=false)
    @test b.status == :open
    @test b.upper_bound === nothing
    f = only(x for x in b.findings if x.code == "W.GLOBAL.WITNESS_INFEASIBLE")
    @test f.detail["normalized_violation"] > GBB_NEAR_FEASIBLE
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
    @test _GBB._qcqp_witness_check(snap, rep.x).max_violation <= GBB_NEAR_FEASIBLE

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
    # The repair is opt-in: by default the violating witness is only reported.
    bd = BMOPFTools.assess_opf_global_optimality(ctx; witness=w)
    @test bd.upper_bound === nothing && bd.witness["repair"] === nothing
    @test bd.point == w            # the supplied point, stored unchanged
    b = BMOPFTools.assess_opf_global_optimality(ctx; witness=w, repair=true)
    @test b.witness["kind"] == "repaired_supplied"
    @test b.witness["feasible_exactly"]
    @test b.witness["repair"]["accepted"]
    @test any(f -> f.code == "I.GLOBAL.WITNESS_REPAIRED", b.findings)
    @test 0 <= b.upper_bound <= 1
    # The upper bound is the objective of the returned point, which is the
    # repaired one: exactly feasible, with q inside its bounds.
    @test b.point != w
    wcp = _GBB._qcqp_witness_check(snap, b.point)
    @test wcp.violations == 0
    @test wcp.objective == b.upper_bound   # both the same exact value rounded up
    @test b.point[iq] == b.upper_bound     # the objective is q itself
    @test b.witness["repair"]["target"] == 1e-10   # the documented default, echoed
    @test b.lower_bound <= 0 + GBB_NEAR_FEASIBLE

    # A perturbed solver candidate: the projection gets close but not exactly
    # feasible, so it is reported and not used.
    ctx = _gbb_engine("radial3_vmax.json")
    pert = (1 + 1e-7) .* value.(all_variables(opf_model(ctx)))
    b = BMOPFTools.assess_opf_global_optimality(ctx; witness=pert, repair=true)
    @test b.upper_bound === nothing
    @test b.point == pert          # a rejected projection does not replace the witness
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
    @test wc.max_violation > GBB_NEAR_FEASIBLE
    # The repair keeps the pinned variable exactly at its value and moves y.
    rep = _GBB._gb_repair(snap, w)
    @test rep.success
    @test rep.x[ix] == 0.0          # a fixing row's value, a sentinel
    @test _GBB._qcqp_witness_check(snap, rep.x).max_violation <= GBB_NEAR_FEASIBLE
end

@testset "Global bracket: witness input is resolved to distinct variables" begin
    # Unsolved model: nothing can fill a missing coordinate. One variable named
    # twice (by name and by reference) gives n keys but only n − 1 distinct
    # variables; that used to pass the coverage check and fill the missing
    # coordinate with zero (review).
    net = parse_bmopf(joinpath(@__DIR__, "data", "global_optimality", "radial3_vmax.json"))
    ctx = build_opf_model(net; optimizer=Ipopt.Optimizer)
    enforce_kcl!(ctx)
    vars = all_variables(opf_model(ctx))
    twice = variable_by_name(opf_model(ctx), "vr_b3_1")
    omitted = first(v for v in vars if v != twice)
    w = Dict{Any,Float64}(v => 0.0 for v in vars if v != omitted)
    w["vr_b3_1"] = 0.0
    @test length(w) == length(vars)
    @test_throws ArgumentError BMOPFTools.assess_opf_global_optimality(ctx; witness=w)
    # On a solved model the same variable given twice is refused as well.
    solved = _gbb_zero_load_ctx()
    t = variable_by_name(opf_model(solved), "vr_b3_1")
    @test_throws ArgumentError BMOPFTools.assess_opf_global_optimality(solved;
        witness=Dict{Any,Float64}(t => 1.0, "vr_b3_1" => 1.0))

    # A sparse vector is the same point as its dense form.
    snap, p = _gbb_zero_load_point(solved)
    dense = BMOPFTools.assess_opf_global_optimality(solved; witness=p)
    sparse = BMOPFTools.assess_opf_global_optimality(solved; witness=sparsevec(p))
    @test dense.witness["feasible_exactly"] && sparse.witness["feasible_exactly"]
    @test sparse.point == p                         # stored unchanged
    @test sparse.upper_bound == dense.upper_bound   # the same exact evaluation
end

@testset "Global bracket: partial witness on an unsolved model is refused" begin
    net = parse_bmopf(joinpath(@__DIR__, "data", "global_optimality", "radial3_vmax.json"))
    ctx = build_opf_model(net; optimizer=Ipopt.Optimizer)
    enforce_kcl!(ctx)
    @test_throws ArgumentError BMOPFTools.assess_opf_global_optimality(ctx;
        witness=Dict("vr_b3_1" => 1.0))
end
