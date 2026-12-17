# Objective scaling (`objective_scale`, ext/BMOPFOpfExt/objective_scaling.jl).
#
# Evidence:
# - A two-variable convex QP whose optimum, objective and multipliers follow in
#   closed form, solved through the layer at an objective gradient of 4e-7.
# - Invariance under a positive rescale of every price that keeps the start
#   gradient below 1: with `:auto` the solver sees the same problem, so the
#   objective and every dual scale by the factor.
# - SI against per-unit on the same case at prices of 4e-4 currency/kWh, the
#   size at which unscaled SI solves stop short of the optimum.
# - The negative case: a fixed scale too large for the objective misses the
#   optimum and `profile_solution` raises W.SOL.OBJECTIVE_NEGLIGIBLE.

using JSON3

const _OBJSCALE_EXT = Base.get_extension(BMOPFTools, :BMOPFOpfExt)

"""
Relative agreement of two solves that hand the solver the same scaled problem
up to rounding of the prices. Measured 9e-15 on `S1_vpos_max` (December
2026); the margin covers solver builds that amplify rounding differently.
"""
const SCALE_INVARIANCE_RTOL = 1e-9

"""
Relative agreement of the SI and per-unit optima of one case at Ipopt's
default tolerances, whose absolute constraint tolerance (1e-4 in the working
units) lets the two stop at slightly different points. Measured 5.1e-7 on
`S1_vpos_max` and at most 3e-6 on the 15 `pmd_bounds` and global-optimality
cases (December 2026). `S1_vpos_max` has a second local optimum, with phases 1
and 2 exchanged, 4.6e-5 worse; the comparison is meaningful only when both
solves reach the same one, so it gives both the same barrier strategy.
"""
const SI_PU_OPTIMUM_RTOL = 1e-5

"""
Agreement of the closed-form QP's solution with its analytic optimum at
SOLVER_TIGHT tolerances, relative to the size of each quantity.
"""
const QP_ANALYTIC_RTOL = 1e-7

_objscale_case() = parse_bmopf(joinpath(@__DIR__, "data", "pmd_bounds", "S1_vpos_max.json"))

# The case with every generator price multiplied by `factor`. Its largest
# price is 3 currency/kWh, so factor 4e-4/3 gives the 4e-4 of the ENWL
# benchmark sources.
function _objscale_priced(factor)
    net = _objscale_case()
    for g in values(net["generator"])
        g["cost"] = Float64.(g["cost"]) .* factor
    end
    return net
end

const _ENWL_PRICE_FACTOR = 4e-4 / 3
const _TINY_PRICE_FACTOR = 4e-7 / 3

# Ipopt with an explicit barrier strategy, so that SI and per-unit solves (which
# otherwise default differently) take the same algorithm. Monotone μ is
# reproducible under a rescale of the prices; on `S1_vpos_max`, whose phase
# magnitudes are only weakly determined at the optimum, the adaptive strategy
# amplifies the rounding of the prices into per-unit duals that differ by 5e-4.
_objscale_opt(mu="monotone") = JuMP.optimizer_with_attributes(
    Ipopt.Optimizer, "print_level" => 0, "mu_strategy" => mu)

# min a(x−3)² + a·y²  s.t.  x + y = 1,  0 ≤ x ≤ 1.5.
# The bound x ≤ 1.5 is active, so x = 1.5, y = −0.5 and the objective is
# a(2.25 + 0.25) = 2.5a. In JuMP's sign convention the multipliers satisfy
# ∇f = λ_c ∇(x + y) + λ_b ∇x: from y, 2a·y = λ_c, so λ_c = −a; from x,
# 2a(x − 3) = λ_c + λ_b, so λ_b = −3a + a = −2a. At the start (x, y) = (1, 2)
# the gradient is (2a(1 − 3), 2a·2) = (−4a, 4a), whose largest entry is 4a.
function _objscale_qp(mode; a=1e-7, tight=true)
    m = JuMP.Model(_OBJSCALE_EXT._with_objective_scaling(Ipopt.Optimizer, mode))
    JuMP.set_silent(m)
    tight && for (k, v) in SOLVER_TIGHT
        JuMP.set_attribute(m, k, v)
    end
    JuMP.@variable(m, x >= 0, start = 1.0)
    JuMP.@variable(m, y, start = 2.0)
    JuMP.@constraint(m, c, x + y == 1)
    JuMP.@constraint(m, b, x <= 1.5)
    JuMP.@objective(m, Min, a * (x - 3)^2 + a * y^2)
    JuMP.optimize!(m)
    return (; m, x, y, c, b, a)
end

@testset "Objective scaling" begin
    @testset "closed-form QP through the layer" begin
        q = _objscale_qp(:auto)
        @test string(JuMP.termination_status(q.m)) in SOLVED_STATUSES
        @test isapprox(JuMP.value(q.x), 1.5; rtol=QP_ANALYTIC_RTOL)
        @test isapprox(JuMP.value(q.y), -0.5; rtol=QP_ANALYTIC_RTOL)
        @test isapprox(JuMP.objective_value(q.m), 2.5 * q.a; rtol=QP_ANALYTIC_RTOL)
        @test isapprox(JuMP.dual(q.c), -q.a; rtol=QP_ANALYTIC_RTOL)
        @test isapprox(JuMP.dual(q.b), -2 * q.a; rtol=QP_ANALYTIC_RTOL)
        rec = _OBJSCALE_EXT._objective_scaling_record(q.m)
        @test rec.mode == "auto"
        @test isapprox(rec.gradient_max, 4 * q.a; rtol=RTOL_IDENTITY)
        @test rec.scale == rec.gradient_max
        @test rec.reason === nothing
        # The JuMP model keeps the objective as written.
        @test isapprox(JuMP.coefficient(JuMP.objective_function(q.m), q.y, q.y), q.a;
                       rtol=RTOL_IDENTITY)

        # A fixed scale is used as given; the gradient is still recorded.
        f = _objscale_qp(1e-3)
        rec = _OBJSCALE_EXT._objective_scaling_record(f.m)
        @test rec.mode == "fixed" && rec.scale == 1e-3
        @test isapprox(rec.gradient_max, 4 * f.a; rtol=RTOL_IDENTITY)
        @test isapprox(JuMP.objective_value(f.m), 2.5 * f.a; rtol=QP_ANALYTIC_RTOL)
        @test isapprox(JuMP.dual(f.c), -f.a; rtol=QP_ANALYTIC_RTOL)

        # unsafe_backend reaches the solver through the layer.
        @test JuMP.unsafe_backend(q.m) isa Ipopt.Optimizer

        # :off attaches no layer and records nothing.
        o = _objscale_qp(:off)
        @test _OBJSCALE_EXT._objective_scaling_record(o.m) === nothing
    end

    @testset "scale stays 1 without a usable gradient" begin
        m = JuMP.Model(_OBJSCALE_EXT._with_objective_scaling(Ipopt.Optimizer, :auto))
        JuMP.set_silent(m)
        JuMP.@variable(m, 0 <= x <= 1, start = 0.5)
        JuMP.optimize!(m)
        rec = _OBJSCALE_EXT._objective_scaling_record(m)
        @test rec.scale == 1.0 && rec.reason == "no_objective"

        JuMP.@objective(m, Min, exp(x))
        JuMP.optimize!(m)
        rec = _OBJSCALE_EXT._objective_scaling_record(m)
        @test rec.scale == 1.0 && rec.reason == "nonlinear_objective"
        @test isapprox(JuMP.value(x), 0.0; atol=QP_ANALYTIC_RTOL)

        # A start gradient of at least 1 is left as written: 3x has gradient 3.
        JuMP.@objective(m, Min, 3x)
        JuMP.optimize!(m)
        rec = _OBJSCALE_EXT._objective_scaling_record(m)
        @test rec.scale == 1.0 && rec.reason == "gradient_at_least_one"
        @test rec.gradient_max == 3.0

        # A gradient that is round-off from cancelling terms counts as zero:
        # ∂(x·y − x·z)/∂x = 0.3 − (0.1 + 0.2) = −5.6e-17 from contributions of
        # 0.3, so dividing by it would multiply the objective by ~2e16.
        mc = JuMP.Model(with_objective_scaling(_objscale_opt()))
        JuMP.@variable(mc, 0 <= xc <= 1, start = 0.0)
        JuMP.@variable(mc, 0 <= yc <= 1, start = 0.3)
        JuMP.@variable(mc, 0 <= zc <= 1, start = 0.1 + 0.2)
        JuMP.@objective(mc, Min, xc * yc - xc * zc)
        JuMP.optimize!(mc)
        rec = _OBJSCALE_EXT._objective_scaling_record(mc)
        @test 0.3 - (0.1 + 0.2) != 0                # the cancellation is real
        @test rec.scale == 1.0 && rec.reason == "zero_gradient"

        # (x − 0.5)² has zero gradient at its start.
        JuMP.@objective(m, Min, (x - 0.5)^2)
        JuMP.optimize!(m)
        rec = _OBJSCALE_EXT._objective_scaling_record(m)
        @test rec.scale == 1.0 && rec.reason == "zero_gradient"
    end

    @testset "dual starts are held unscaled" begin
        inner = MOI.instantiate(Ipopt.Optimizer)
        o = _OBJSCALE_EXT._ObjectiveScalingOptimizer(inner; mode=1e-3)
        x = MOI.add_variable(o)
        ci = MOI.add_constraint(o, 1.0 * x, MOI.EqualTo(1.0))
        MOI.set(o, MOI.ConstraintDualStart(), ci, 2.0)
        @test MOI.get(o, MOI.ConstraintDualStart(), ci) == 2.0
        MOI.set(o, MOI.ObjectiveSense(), MOI.MIN_SENSE)
        MOI.set(o, MOI.ObjectiveFunction{MOI.ScalarAffineFunction{Float64}}(), 1.0 * x)
        MOI.set(o, MOI.Silent(), true)
        MOI.optimize!(o)
        # The solver was handed the start divided by the scale.
        @test MOI.get(inner, MOI.ConstraintDualStart(), ci) == 2.0 / 1e-3
        @test MOI.get(o, MOI.ConstraintDualStart(), ci) == 2.0
        # Objective-denominated results come back unscaled.
        @test isapprox(MOI.get(o, MOI.ObjectiveValue()), 1.0; rtol=QP_ANALYTIC_RTOL)
        @test MOI.get(o, MOI.ObjectiveFunction{MOI.ScalarAffineFunction{Float64}}()) ≈ 1.0 * x
    end

    @testset "invariance under a positive rescale of every price" begin
        # Both price levels give a start gradient below 1, so both are scaled
        # and the solver sees the same problem; the factor between them is 1e-3.
        ratio = _TINY_PRICE_FACTOR / _ENWL_PRICE_FACTOR
        for per_unit in (true, false)
            ref = solve_opf(_objscale_priced(_ENWL_PRICE_FACTOR); optimizer=_objscale_opt(),
                            per_unit, duals=true)
            tiny = solve_opf(_objscale_priced(_TINY_PRICE_FACTOR); optimizer=_objscale_opt(),
                             per_unit, duals=true)
            @test ref["termination_status"] in SOLVED_STATUSES
            @test tiny["termination_status"] in SOLVED_STATUSES
            @test isapprox(tiny["objective"], ratio * ref["objective"];
                           rtol=SCALE_INVARIANCE_RTOL)
            # Every physical dual scales with the prices.
            vals(r) = Dict((fam, Tuple(row["index"])) => row["value"]
                           for (fam, f) in r["duals"]["families"] for row in f["rows"])
            vr, vt = vals(ref), vals(tiny)
            @test keys(vr) == keys(vt) && !isempty(vr)
            floor = SCALE_INVARIANCE_RTOL * maximum(abs, values(vr))
            @test all(isapprox(vt[k], ratio * vr[k];
                               rtol=SCALE_INVARIANCE_RTOL,
                               atol=ratio * floor) for k in keys(vr))
            # The scale follows the prices, so the solver saw a gradient of 1.
            pr, pt = ref["opt_profile"], tiny["opt_profile"]
            @test pr["objective_scale_mode"] == "auto"
            @test pr["objective_scale"] == pr["objective_gradient_start"] < 1
            @test isapprox(pt["objective_scale"], ratio * pr["objective_scale"];
                           rtol=SCALE_INVARIANCE_RTOL)
        end
    end

    @testset "SI matches per-unit at small prices" begin
        net = _objscale_priced(_ENWL_PRICE_FACTOR)
        # Monotone μ reaches the worse local optimum in SI and the better one
        # in per unit; the adaptive strategy reaches the better one in both.
        pu = solve_opf(deepcopy(net); optimizer=_objscale_opt("adaptive"), per_unit=true)
        si = solve_opf(deepcopy(net); optimizer=_objscale_opt("adaptive"), per_unit=false)
        @test si["termination_status"] in SOLVED_STATUSES
        @test isapprox(si["objective"], pu["objective"]; rtol=SI_PU_OPTIMUM_RTOL)
        @test !any(f -> f.code == "W.SOL.OBJECTIVE_NEGLIGIBLE",
                   profile_solution(net, si).findings)
    end

    @testset "negative: a fixed scale too large for the objective" begin
        net = _objscale_priced(_TINY_PRICE_FACTOR)
        pu = solve_opf(deepcopy(net); optimizer=_objscale_opt(), per_unit=true)
        unscaled = solve_opf(deepcopy(net); optimizer=_objscale_opt(), per_unit=false,
                             objective_scale=1.0)
        # The solver reports success at a point that is not the optimum.
        @test unscaled["termination_status"] in SOLVED_STATUSES
        @test !isapprox(unscaled["objective"], pu["objective"]; rtol=SI_PU_OPTIMUM_RTOL)
        report = profile_solution(net, unscaled)
        hits = [f for f in report.findings if f.code == "W.SOL.OBJECTIVE_NEGLIGIBLE"]
        @test length(hits) == 1
        ev = only(hits).detail
        @test ev["objective_scale"] == 1.0
        @test ev["objective_gradient_seen"] == ev["objective_gradient_start"]
        @test ev["objective_gradient_seen"] < ev["threshold"]
        back = JSON3.read(BMOPFTools._finding_to_json(only(hits)) |> JSON3.write,
                          Dict{String,Any})
        @test back["code"] == "W.SOL.OBJECTIVE_NEGLIGIBLE"
        @test back["detail"]["objective_scale"] == 1.0
    end

    @testset "Finding boundary" begin
        check(g, s) = (f = BMOPFTools.Finding[]; out = Dict{String,Any}();
            BMOPFTools._check_objective_scaling(Dict{String,Any}("opt_profile" =>
                Dict{String,Any}("objective_gradient_start" => g, "objective_scale" => s,
                                 "objective_scale_mode" => "fixed")), f, out);
            ([x.code for x in f], out))
        threshold = BMOPFTools._OBJECTIVE_GRADIENT_MIN
        @test first(check(threshold, 1.0)) == String[]
        @test first(check(prevfloat(threshold), 1.0)) == ["W.SOL.OBJECTIVE_NEGLIGIBLE"]
        @test first(check(1.0, 1.0)) == String[]
        # Not assessed: zero gradient, or no record.
        codes, out = check(0.0, 1.0)
        @test isempty(codes) && !haskey(out, "objective_gradient_seen")
        codes, out = check(nothing, nothing)
        @test isempty(codes) && !haskey(out, "objective_gradient_seen")
    end

    @testset "staged build matches solve_opf" begin
        net = _objscale_priced(_ENWL_PRICE_FACTOR)
        ctx = build_opf_model(net; optimizer=_objscale_opt(), per_unit=false)
        optimize_opf!(ctx)
        si = solve_opf(deepcopy(net); optimizer=_objscale_opt(), per_unit=false)
        @test isapprox(JuMP.objective_value(opf_model(ctx)), si["objective"];
                       rtol=SCALE_INVARIANCE_RTOL)
    end

    @testset "objective_scale is validated" begin
        net = _objscale_case()
        for bad in (0.0, -1.0, NaN, Inf, :bogus)
            @test_throws ArgumentError solve_opf(net; optimizer=_objscale_opt(),
                                                 objective_scale=bad)
            @test_throws ArgumentError build_opf_model(net; optimizer=_objscale_opt(),
                                                       objective_scale=bad)
        end
        r = solve_opf(net; optimizer=_objscale_opt(), objective_scale=:off)
        @test r["opt_profile"]["objective_scale"] === nothing
    end
end
