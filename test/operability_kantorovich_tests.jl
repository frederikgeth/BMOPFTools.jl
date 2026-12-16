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
#     demand approaches the nose, where the Jacobian is singular.
#
# Shares the fixtures of operability_tests.jl.

isdefined(@__MODULE__, :_op_two_bus) || include("operability_tests.jl")

# A relative perturbation of the exact root that keeps the residual inside the
# default nodal-balance tolerance (kcl_rtol = 1e-6 of the row scale). The
# residual then carries about 1e-16/1e-7 = 1e-9 relative rounding, well below
# the margin r0 − |x − x*| ~ h·η/2 that the theorem leaves.
const NK_PERTURBATION_REL = 1e-7

@testset "operability Newton–Kantorovich" begin
    V0 = 230.0; Z = 0.5 + 0.3im; S1 = 10_000.0 + 4_000.0im
    nose = V0^2 / (2 * (real(Z * conj(S1)) + abs(Z) * abs(S1)))
    pu_distance(a, b) = max(abs(real(a - b)), abs(imag(a - b))) / V0

    check(λ, V) = check_operability(_op_two_bus(P=real(λ * S1), Q=imag(λ * S1)), _op_two_bus_result(V))

    @testset "high root: unique within a ball that excludes the low root" begin
        for λ in (0.5, 1.0)
            Vh = _op_two_bus_voltage(V0, Z, λ * S1, 1)
            Vl = _op_two_bus_voltage(V0, Z, λ * S1, -1)
            op = check(λ, Vh)
            nk = op["kantorovich"]
            @test "I.SOL.OPERABILITY_LOCAL_UNIQUENESS" in _op_codes(op)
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
        if nk["outcome"] == "unique"
            @test pu_distance(Vh, Vl) > nk["uniqueness_radius"]
            @test op["tier"] == "local_uniqueness"     # never no_load_connected
        end
        @test op["tier"] != "no_load_connected"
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
