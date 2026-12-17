# Tests for the Newton–Kantorovich stage of `check_operability`.
#
# Evidence used:
#   * soundness against the closed form: on the two-bus constant-power case
#     the two roots are known exactly. When the conditions hold at the high
#     root, the uniqueness ball must not contain the low root; when they hold
#     at the low root, the ball must not contain the high root. The existence
#     radius must contain the exact root when the candidate is perturbed off
#     it (within the nodal-balance tolerance);
#   * monotonicity toward the nose: the uniqueness radius shrinks as the
#     demand approaches the nose, where the Jacobian is singular;
#   * β = 1/s bounds ‖J⁻¹‖₂ = 1/σ_min from a dense SVD, and the certified s
#     stays below σ_min when the starting estimate is too large;
#   * γ bounds the 2-norm Lipschitz constant of J sampled in the ball.
#
# Shares the fixtures of operability_tests.jl.

using Random: Random
using LinearAlgebra: opnorm, svdvals, norm as _norm2
using SparseArrays: sparse, sprandn
isdefined(@__MODULE__, :_op_two_bus) || include("operability_tests.jl")

# A relative perturbation of the exact root that keeps the residual inside the
# default nodal-balance tolerance (kcl_rtol = 1e-6 of the row scale). The
# residual then carries about 1e-16/1e-7 = 1e-9 relative rounding, well below
# the margin r0 − |x − x*| ~ h·η/2 that the theorem leaves.
const NK_PERTURBATION_REL = 1e-7
# h, r0 and r1 are dimensionless or per unit; changing the power base changes
# β and γ by reciprocal factors, so only rounding separates the radii. r0 is
# of the order of the residual (1e-16 pu) and needs an absolute floor.
const NK_BASE_RTOL = 1e-9
const NK_BASE_ATOL = 1e-14
# Pairs of points sampled in the Kantorovich ball for the Lipschitz check.
const NK_SAMPLES = 2000

@testset "operability Newton–Kantorovich" begin
    V0 = 230.0; Z = 0.5 + 0.3im; S1 = 10_000.0 + 4_000.0im
    nose = V0^2 / (2 * (real(Z * conj(S1)) + abs(Z) * abs(S1)))
    pu_distance(a, b) = abs(a - b) / V0     # 2-norm of the per-unit real and imaginary parts

    check(λ, V) = check_operability(_op_two_bus(P=real(λ * S1), Q=imag(λ * S1)), _op_two_bus_result(V))

    @testset "high root: unique within a ball that excludes the low root" begin
        for λ in (0.5, 1.0)
            Vh = _op_two_bus_voltage(V0, Z, λ * S1, 1)
            Vl = _op_two_bus_voltage(V0, Z, λ * S1, -1)
            op = check(λ, Vh)
            nk = op["kantorovich"]
            @test "I.SOL.OPERABILITY_LOCAL_UNIQUENESS" in _op_codes(op)
            f = only(f for f in op["findings"] if f["code"] == "I.SOL.OPERABILITY_LOCAL_UNIQUENESS")
            @test f["detail"]["norm"] == nk["norm"]
            @test nk["status"] == "assessed"
            @test nk["outcome"] == "unique"
            @test nk["existence_radius"] <= nk["uniqueness_radius"]
            @test pu_distance(Vh, Vl) > nk["uniqueness_radius"]
        end
    end

    @testset "low root: the ball excludes the high root" begin
        Vh = _op_two_bus_voltage(V0, Z, S1, 1)
        Vl = _op_two_bus_voltage(V0, Z, S1, -1)
        op = check(1.0, Vl)
        nk = op["kantorovich"]
        @test nk["status"] == "assessed"
        # Both roots satisfy the conditions (the docs say so): local
        # uniqueness does not identify the branch.
        @test nk["outcome"] == "unique"
        @test pu_distance(Vh, Vl) > nk["uniqueness_radius"]
        @test op["tier"] == "local_uniqueness"     # never no_load_connected
    end

    @testset "radii do not depend on the power base" begin
        Vh = _op_two_bus_voltage(V0, Z, S1, 1)
        radii = map((1e3, 1e6, 1e9)) do s_base
            cfg = BMOPFTools.load_config()
            cfg["solution"]["operability"]["s_base_VA"] = s_base
            nk = check_operability(_op_two_bus(P=real(S1), Q=imag(S1)), _op_two_bus_result(Vh);
                                   config=cfg)["kantorovich"]
            (nk["h"], nk["existence_radius"], nk["uniqueness_radius"])
        end
        for r in radii[2:end], k in 1:3
            @test isapprox(r[k], radii[1][k]; rtol=NK_BASE_RTOL, atol=NK_BASE_ATOL)
        end
    end

    @testset "four-wire: γ bounds the sampled Lipschitz constant of J" begin
        # Independent of the bound: sample pairs of points in the ball and
        # compare ‖J_pu(x) − J_pu(y)‖₂ / ‖x − y‖₂ with γ = h / (β η).
        net = _op_four_wire()
        eq = frozen_dispatch_equilibrium(net)
        V = _op_newton(eq)
        op = check_operability(net, _op_result(Dict(node => V[i] for (node, i) in eq.index if i != 0)))
        nk = op["kantorovich"]
        @test nk["outcome"] == "unique"
        γ = nk["h"] / (nk["beta"] * nk["eta"])
        R = nk["ball_radius"]
        m = length(eq.free); d = 230.0; s_base = op["jacobian"]["s_base_VA"]
        Jpu(Vx) = Matrix(equilibrium_jacobian(eq, Vx)) .* (d^2 / s_base)
        Vof(x) = (W = copy(V); W[eq.free] .= V[eq.free] .+ d .* complex.(x[1:m], x[m+1:end]); W)
        rng = Random.Xoshiro(20261216)
        worst = 0.0
        ball(on_sphere) = (v = randn(rng, 2m); v .* (R / _norm2(v)) .* (on_sphere ? 1 : rand(rng)^(1 / 2m)))
        for k in 1:NK_SAMPLES
            x = ball(iseven(k)); y = ball(iseven(k))
            δ = _norm2(x - y); δ > 0 || continue
            worst = max(worst, opnorm(Jpu(Vof(x)) - Jpu(Vof(y)), 2) / δ)
        end
        @test worst <= γ
        # β bounds ‖J⁻¹‖₂ = 1/σ_min, from a dense SVD of the per-unit Jacobian.
        @test nk["beta"] >= 1 / minimum(svdvals(Jpu(V)))
    end

    @testset "certified σ_min: below the true value, also from a bad estimate" begin
        rng = Random.Xoshiro(17)
        for n in (8, 40)
            A = sprandn(rng, n, n, 0.3) + 3.0 * sparse(1:n, 1:n, ones(n))
            σ = minimum(svdvals(Matrix(A)))
            for est in (σ, 1.001σ, 10σ, 50σ)
                s = BMOPFTools._certified_sigma_lower_bound(A, est)
                @test s !== nothing && 0 < s <= σ
            end
        end
        # No certificate from a far too large estimate, or none at all.
        A = sparse([1.0 0; 0 1e-3])
        @test BMOPFTools._certified_sigma_lower_bound(A, 1e6) === nothing
        @test BMOPFTools._certified_sigma_lower_bound(A, NaN) === nothing
    end

    @testset "existence radius contains the exact root" begin
        Vh = _op_two_bus_voltage(V0, Z, S1, 1)
        Vp = Vh * (1 + NK_PERTURBATION_REL * (1 + 1im))
        op = check(1.0, Vp)
        @test op["status"] == "evaluated"
        nk = op["kantorovich"]
        @test nk["outcome"] == "unique"
        @test pu_distance(Vp, Vh) <= nk["existence_radius"]
        @test nk["eta"] > 0
    end

    @testset "the uniqueness radius shrinks toward the nose" begin
        radii = [check(f * nose, _op_two_bus_voltage(V0, Z, f * nose * S1, 1))["kantorovich"]
                 for f in (0.3, 0.6, 0.9)]
        r = [k["outcome"] == "unique" ? k["uniqueness_radius"] : 0.0 for k in radii]
        @test r[1] > r[2] > r[3]
    end

    @testset "budget" begin
        cfg = BMOPFTools.load_config()
        cfg["solution"]["operability"]["kantorovich_max_size"] = 1
        op = check_operability(_op_two_bus(P=real(S1), Q=imag(S1)),
            _op_two_bus_result(_op_two_bus_voltage(V0, Z, S1, 1)); config=cfg)
        @test op["kantorovich"]["status"] == "not_assessed"
        @test op["kantorovich"]["reason"] == "size_budget_exceeded"
    end
end
