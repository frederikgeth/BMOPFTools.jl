# Tests for the droop closure of `check_operability` (`controllers = "droop"`):
# the frozen-dispatch equations closed on each IBR's Volt-var law, and on its
# Volt-watt cap where that binds, as the OPF modeled them.
#
# Evidence used:
#   * the curves in closed form: the AS/NZS 4777.2-style Volt-var and
#     Volt-watt curves of the droop tests, smoothed here independently of the
#     implementation, give the record the OPF writes and the law it evaluates;
#   * the closed two-bus equations solved here by Newton's method with a
#     finite-difference Jacobian: the solution must pass the residual check,
#     and the product of the extreme singular values of the 2×2 per-unit
#     Jacobian must equal the absolute determinant of the finite-difference
#     Jacobian of the same equations (closed and frozen alike);
#   * sampling: the sup bounds of the law, its slope and its curvature must
#     hold at sampled voltages, and the Kantorovich Lipschitz bound and the
#     certificate's self-map and contraction must hold at sampled points of
#     their regions with the droop closure in the equations;
#   * an OPF solve: the exported `modeled_volt_var` record reproduces the
#     solved reactive power at the solved voltage under each smooth encoding.
#
# Shares the fixtures of operability_tests.jl.

using Random: Random
using LinearAlgebra: det, opnorm
using JuMP: JuMP, optimizer_with_attributes
using Ipopt: Ipopt
isdefined(@__MODULE__, :_op_two_bus) || include("operability_tests.jl")

# The record and the independent curve differ only by the rounding of a few
# floating-point operations on values of order 1e3 var.
const DROOP_LAW_RTOL = 1e-12
# Central differences with a step of 1e-5 of the smoothing width: truncation
# error of order (step)² times the third derivative, far below this margin.
const DROOP_FD_RTOL = 1e-6
# Second derivative by nested central differences (steps 1e-5ε and 1e-3ε):
# rounding of f (1e-13 relative on 1e3 var) leaves a noise floor near 1e-4
# var/V², and truncation about 1e-6 relative where the bound is attained (a
# softplus knot, where it is exact).
const DROOP_FD2_RTOL = 1e-5
const DROOP_FD2_ATOL = 1e-3
# Finite-difference determinant of the 2×2 Jacobian (step 1e-4 V on 248 V):
# truncation of order 1e-8 relative, well below this margin.
const DROOP_DET_RTOL = 1e-6
# The closed and frozen Jacobian determinants must differ by far more than the
# finite-difference error (DROOP_DET_RTOL): the droop slope of 200 var/V moves
# the determinant by a few percent at least on this case.
const DROOP_DISTINCT_RTOL = 1e-2
# Ipopt converges to 1e-10 on per-unit rows of order one, about 1e-6 VA on the
# 6 kVA unit; 1e-3 VA is a margin of three orders (as droop_encoding_tests.jl).
const DROOP_RECORD_ATOL_VA = 1e-3
# Newton on the closed two-bus equations stops below this step [V].
const DROOP_NEWTON_STEP_V = 1e-12
# Samples per bound check and per region.
const DROOP_SAMPLES = 2000

const DR_V0 = 240.0
const DR_Z = 0.8 + 0.4im
const DR_REL_EPS = 2e-3                              # the engine's default relu_eps
const DR_VV_BPS = (207.0, 220.0, 240.0, 258.0)
const DR_VW_BPS = (253.0, 260.0)
dr_eps(bps) = DR_REL_EPS * sum(bps) / length(bps)

# Hinges, written independently of src/io/droop_law.jl.
dr_softplus(z, ε) = max(z, 0.0) + ε * log1p(exp(-abs(z) / ε))
dr_quadratic(z, ε) = (w = 4log(2) * ε; z <= -w ? 0.0 : z >= w ? z : (z + w)^2 / (4w))
dr_cubic(z, ε) = (w = 6log(2) * ε;
    z <= -w ? 0.0 : z >= w ? z : z <= 0 ? (z + w)^3 / (6w^2) : z + (w - z)^3 / (6w^2))
dr_swish(z, ε) = z / (1 + exp(-z / ε))
dr_exact(z, ε) = max(z, 0.0)
const DR_HINGES = Dict("user_defined" => dr_softplus, "quadratic_spline" => dr_quadratic,
                       "cubic_spline" => dr_cubic, "swish" => dr_swish,
                       "complementarity" => dr_exact)

# Q(U) [var] of the 6 kVA unit and its Volt-watt cap [W].
dr_vv(U, h) = (ε = dr_eps(DR_VV_BPS);
    6000 * (0.44 - 0.44 / 13 * (h(U - 207, ε) - h(U - 220, ε)) -
                   0.6 / 18 * (h(U - 240, ε) - h(U - 258, ε))))
dr_vw(U, h) = (ε = dr_eps(DR_VW_BPS); 6000 * (1 - 0.8 / 7 * (h(U - 253, ε) - h(U - 260, ε))))

# The records the OPF writes for these curves (slopes with the base folded in).
function dr_vv_record(mode)
    s1 = 6000 * 0.44 / 13; s2 = 6000 * 0.6 / 18
    Dict{String,Any}("units" => "SI", "mode" => mode,
        "epsilon_V" => mode == "complementarity" ? nothing : dr_eps(DR_VV_BPS),
        "baseline_var" => 6000 * 0.44,
        "hinges" => [Dict{String,Any}("slope_var_per_V" => a, "breakpoint_V" => x)
                     for (a, x) in ((-s1, 207.0), (s1, 220.0), (-s2, 240.0), (s2, 258.0))])
end
function dr_vw_record(mode)
    s = 6000 * 0.8 / 7
    Dict{String,Any}("units" => "SI", "mode" => mode,
        "epsilon_V" => mode == "complementarity" ? nothing : dr_eps(DR_VW_BPS),
        "baseline_W" => 6000.0,
        "hinges" => [Dict{String,Any}("slope_W_per_V" => a, "breakpoint_V" => x)
                     for (a, x) in ((-s, 253.0), (s, 260.0))])
end

# Two buses: a 240 V source, a line, and a load bus with a 500 W load and a
# 6 kVA PV unit on both curves.
function dr_net(; P=4000.0, p_max=P, vref="PN_PER_PHASE", load_p=500.0, Z=DR_Z)
    Dict{String,Any}(
        "bus" => Dict{String,Any}(
            "s" => Dict{String,Any}("terminal_names" => ["a", "n"], "perfectly_grounded_terminals" => ["n"]),
            "l" => Dict{String,Any}("terminal_names" => ["a", "n"], "perfectly_grounded_terminals" => ["n"])),
        "voltage_source" => Dict{String,Any}("vs" => Dict{String,Any}(
            "bus" => "s", "terminal_map" => ["a"], "v_magnitude" => [DR_V0], "v_angle" => [0.0])),
        "line" => Dict{String,Any}("l1" => Dict{String,Any}(
            "bus_from" => "s", "bus_to" => "l", "terminal_map_from" => ["a"], "terminal_map_to" => ["a"],
            "R_series_1_1" => real(Z), "X_series_1_1" => imag(Z))),
        "load" => Dict{String,Any}("ld" => Dict{String,Any}(
            "bus" => "l", "terminal_map" => ["a", "n"], "configuration" => "WYE",
            "model" => "constant_power", "p_nom" => [load_p], "q_nom" => [0.0])),
        "control_profile" => Dict{String,Any}("aus" => Dict{String,Any}(
            "volt_var" => Dict{String,Any}("voltage_reference" => vref,
                "breakpoints" => collect(DR_VV_BPS), "q_limits" => [-0.6, 0.44],
                "q_unit" => "VA_FRACTION", "q_ref" => "VAR_MAX"),
            "volt_watt" => Dict{String,Any}("voltage_reference" => vref,
                "breakpoints" => collect(DR_VW_BPS), "p_limits" => [0.2, 1.0],
                "p_unit" => "VA_FRACTION", "p_ref" => "S_MAX"))),
        "ibr" => Dict{String,Any}("pv" => Dict{String,Any}(
            "bus" => "l", "terminal_map" => ["a", "n"], "topology" => "SINGLE_PHASE",
            "prime_mover" => "PV", "s_max" => [6000.0], "p_min" => [P], "p_max" => [p_max],
            "control_profile" => "aus")))
end

# The current leaving bus l [A] at voltage v: line, load, and the unit
# injecting P(|v|) + jQ(|v|).
dr_residual(v, Pf, Qf; Z=DR_Z, load_p=500.0) =
    (v - DR_V0) / Z + (load_p - (Pf(abs(v)) - 1im * Qf(abs(v)))) / conj(v)

# Its real 2×2 Jacobian in (Re v, Im v), by central differences.
function dr_jacobian(v, Pf, Qf; step=1e-4, kw...)
    J = zeros(2, 2)
    for (k, dv) in enumerate((step + 0im, step * 1im))
        dF = (dr_residual(v + dv, Pf, Qf; kw...) - dr_residual(v - dv, Pf, Qf; kw...)) / (2step)
        J[:, k] = [real(dF), imag(dF)]
    end
    J
end

function dr_solve(Pf, Qf; v0=DR_V0, kw...)
    v = complex(v0)
    for _ in 1:100
        F = dr_residual(v, Pf, Qf; kw...)
        dx = dr_jacobian(v, Pf, Qf; kw...) \ [real(F), imag(F)]
        v -= complex(dx[1], dx[2])
        maximum(abs, dx) <= DROOP_NEWTON_STEP_V && break
    end
    v
end

function dr_result(v, Pf, Qf; records=Dict("pv" => Dict("1" => dr_vv_record("user_defined"))),
                   vw_records=Dict("pv" => Dict("1" => dr_vw_record("user_defined"))),
                   encoding="softplus")
    U = abs(v)
    Dict{String,Any}("termination_status" => "LOCALLY_SOLVED",
        "bus" => Dict{String,Any}(
            "s" => Dict{String,Any}("a" => Dict{String,Any}("vr" => DR_V0, "vi" => 0.0),
                                    "n" => Dict{String,Any}("vr" => 0.0, "vi" => 0.0)),
            "l" => Dict{String,Any}("a" => Dict{String,Any}("vr" => real(v), "vi" => imag(v)),
                                    "n" => Dict{String,Any}("vr" => 0.0, "vi" => 0.0))),
        "ibr" => Dict{String,Any}("pv" => Dict{String,Any}("a" => Dict{String,Any}(
            "pg" => Pf(U), "qg" => Qf(U)))),
        "modeled_volt_var" => records, "modeled_volt_watt" => vw_records,
        "provenance" => Dict{String,Any}("droop_encoding" => encoding))
end

function dr_config(controllers="droop"; tight=true)
    cfg = tight ? deepcopy(_OP_TIGHT) : BMOPFTools.load_config()
    cfg["solution"]["operability"]["controllers"] = controllers
    cfg
end

dr_frozen(op) = get(op["equilibrium"]["provenance"], "droop_laws_frozen", Dict{String,Any}[])
dr_closed(op) = [(l["law"], l["reason"]) for l in get(op["equilibrium"]["provenance"], "droop_laws", [])]

@testset "operability droop closure" begin
    @testset "the record evaluates the smoothed curve" begin
        for (mode, h) in DR_HINGES
            law = BMOPFTools._modeled_law(dr_vv_record(mode), "baseline_var", "slope_var_per_V")
            @test law !== nothing
            for U in range(200.0, 265.0; length=131)
                f, f1 = BMOPFTools._law_value(law, U)
                @test isapprox(f, dr_vv(U, h); rtol=DROOP_LAW_RTOL, atol=DROOP_LAW_RTOL * 6000)
                mode == "complementarity" && U in DR_VV_BPS && continue
                δ = 1e-5 * dr_eps(DR_VV_BPS)
                fd = (dr_vv(U + δ, h) - dr_vv(U - δ, h)) / (2δ)
                @test isapprox(f1, fd; rtol=DROOP_FD_RTOL, atol=DROOP_FD_RTOL * 6000 / 13)
            end
        end
        # A hinge marked exact is evaluated unsmoothed under a smooth mode.
        rec = dr_vv_record("user_defined"); rec["hinges"][1]["exact"] = true
        law = BMOPFTools._modeled_law(rec, "baseline_var", "slope_var_per_V")
        ε = dr_eps(DR_VV_BPS)
        exact_first(U) = 6000 * (0.44 - 0.44 / 13 * (max(U - 207, 0) - dr_softplus(U - 220, ε)) -
                                 0.6 / 18 * (dr_softplus(U - 240, ε) - dr_softplus(U - 258, ε)))
        @test isapprox(first(BMOPFTools._law_value(law, 207.0)), exact_first(207.0);
                       rtol=DROOP_LAW_RTOL)
        # Malformed rows are refused.
        for bad in (Dict("units" => "pu"), merge(dr_vv_record("user_defined"), Dict("epsilon_V" => 0.0)),
                    merge(dr_vv_record("convex_hull"), Dict()), Dict{String,Any}())
            @test BMOPFTools._modeled_law(bad, "baseline_var", "slope_var_per_V") === nothing
        end
    end

    @testset "sup bounds of the law hold at sampled voltages" begin
        # The swish constants of src/io/droop_law.jl, sampled.
        σ(t) = 1 / (1 + exp(-t)); σ1(t) = σ(t) * (1 - σ(t)); σ2(t) = σ1(t) * (1 - 2σ(t))
        ts = range(-40, 40; length=400_001)
        @test maximum(t -> abs(t * σ(t) - max(t, 0)), ts) <= 0.279
        @test maximum(t -> abs(σ(t) * (1 + t * (1 - σ(t)))), ts) <= 1.1
        @test maximum(t -> abs(2σ1(t) + t * σ2(t)), ts) <= 0.5
        rng = Random.Xoshiro(20261217)
        for (mode, h) in DR_HINGES
            law = BMOPFTools._modeled_law(dr_vv_record(mode), "baseline_var", "slope_var_per_V")
            ε = dr_eps(DR_VV_BPS)
            fd1(U) = (δ = 1e-5 * ε; (dr_vv(U + δ, h) - dr_vv(U - δ, h)) / (2δ))
            fd2(U) = (δ = 1e-3 * ε; (fd1(U + δ) - fd1(U - δ)) / (2δ))
            # Bounds may be attained (an end of the interval on a flat part):
            # allow the rounding of the evaluation.
            @test BMOPFTools._law_value_bound(law) * (1 + DROOP_LAW_RTOL) >=
                  maximum(U -> abs(dr_vv(U, h)), range(0, 400; length=40_001))
            @test BMOPFTools._law_slope_bound(law) * (1 + DROOP_FD_RTOL) >=
                  maximum(U -> abs(fd1(U)), range(195, 270; length=40_001))
            for _ in 1:20
                lo = 195 + 70 * rand(rng); hi = lo + 10 * rand(rng)
                Us = range(lo, hi; length=DROOP_SAMPLES)
                @test BMOPFTools._law_value_bound(law, lo, hi) * (1 + DROOP_LAW_RTOL) >=
                      maximum(U -> abs(dr_vv(U, h)), Us)
                mode == "complementarity" && continue
                c = BMOPFTools._law_curvature_bound(law, lo, hi)
                @test c * (1 + DROOP_FD2_RTOL) + DROOP_FD2_ATOL >= maximum(U -> abs(fd2(U)), Us)
            end
        end
        # Exact knots: no curvature away from them, unbounded across one.
        law = BMOPFTools._modeled_law(dr_vv_record("complementarity"), "baseline_var", "slope_var_per_V")
        @test BMOPFTools._law_curvature_bound(law, 225.0, 235.0) == 0
        @test BMOPFTools._law_curvature_bound(law, 235.0, 245.0) == Inf
    end

    Qs = U -> dr_vv(U, dr_softplus)
    Pc = U -> 4000.0

    @testset "two-bus: the closed equations, their residual and Jacobian" begin
        v = dr_solve(Pc, Qs)
        @test 240 < abs(v) < 258                       # on the Volt-var slope
        res = dr_result(v, Pc, Qs)
        op = check_operability(dr_net(), res; config=dr_config("droop"))
        @test op["status"] == "evaluated"
        @test op["closure"] == "droop"
        @test op["residual"]["passed"]
        @test ("volt_var", "closed") in dr_closed(op)
        @test ("volt_watt", "not_binding") in dr_closed(op)
        @test isempty(dr_frozen(op))
        pu = DR_V0^2 / op["jacobian"]["s_base_VA"]
        J = op["jacobian"]
        @test isapprox(J["sigma_min"] * J["sigma_max"], abs(det(dr_jacobian(v, Pc, Qs))) * pu^2;
                       rtol=DROOP_DET_RTOL)
        # The frozen closure holds Q at its solved value: its Jacobian is that
        # of a constant-power injection, which differs.
        Qfix = U -> Qs(abs(v))
        opf = check_operability(dr_net(), res; config=dr_config("frozen"))
        @test opf["closure"] == "frozen_dispatch"
        Jf = opf["jacobian"]
        @test isapprox(Jf["sigma_min"] * Jf["sigma_max"], abs(det(dr_jacobian(v, Pc, Qfix))) * pu^2;
                       rtol=DROOP_DET_RTOL)
        @test !isapprox(det(dr_jacobian(v, Pc, Qfix)), det(dr_jacobian(v, Pc, Qs)); rtol=DROOP_DISTINCT_RTOL)
        # The default configuration closes the laws.
        @test check_operability(dr_net(), res)["closure"] == "droop"
    end

    @testset "two-bus: a binding Volt-watt cap is closed too" begin
        # A weaker line pushes the unit's voltage onto its cap. These
        # equations have another solution near 235 V; start Newton high.
        Pcap = U -> dr_vw(U, dr_softplus)
        v = dr_solve(Pcap, Qs; v0=256.0, load_p=0.0, Z=1.6 + 0.8im)
        @test 253 < abs(v) < 260
        res = dr_result(v, Pcap, Qs)
        net = dr_net(P=Pcap(abs(v)), p_max=6000.0, load_p=0.0, Z=1.6 + 0.8im)
        net["ibr"]["pv"]["s_max"] = [6000.0]
        op = check_operability(net, res; config=dr_config("droop"))
        @test op["residual"]["passed"]
        @test ("volt_watt", "closed") in dr_closed(op)
        # Curtailed by its cap, the unit does not scale with more available power.
        lim = deepcopy(net); lim["bus"]["l"]["v_max"] = [262.0]
        mg = check_operability(lim, res; config=dr_config("droop"))["limit_margins"]
        @test only(d for d in mg["directions"] if d["direction"] == "ibr_active_power")["reason"] ==
              "nothing_to_scale"
        pu = DR_V0^2 / op["jacobian"]["s_base_VA"]
        @test isapprox(op["jacobian"]["sigma_min"] * op["jacobian"]["sigma_max"],
                       abs(det(dr_jacobian(v, Pcap, Qs; load_p=0.0, Z=1.6 + 0.8im))) * pu^2;
                       rtol=DROOP_DET_RTOL)
        # At p_max, or at the rating, the cap binds with another limit: frozen.
        atkink = deepcopy(net); atkink["ibr"]["pv"]["p_max"] = [Pcap(abs(v))]
        op = check_operability(atkink, res; config=dr_config("droop"))
        @test [f["reason"] for f in dr_frozen(op)] == ["volt_watt_at_kink"]
        @test "I.SOL.OPERABILITY_CONTROLLERS_FROZEN" in _op_codes(op)
        rated = deepcopy(net); rated["ibr"]["pv"]["s_max"] = [hypot(Pcap(abs(v)), Qs(abs(v)))]
        op = check_operability(rated, res; config=dr_config("droop"))
        @test [f["reason"] for f in dr_frozen(op)] == ["rating_binding"]
        # Under a constant power factor Q would follow the cap: frozen.
        tied = deepcopy(net)
        tied["control_profile"]["aus"]["power_factor"] = Dict{String,Any}("pf" => 0.95)
        delete!(tied["control_profile"]["aus"], "volt_var")
        op = check_operability(tied, res; config=dr_config("droop"))
        @test [(f["law"], f["reason"]) for f in dr_frozen(op)] ==
              [("volt_watt", "power_factor_ties_q")]
    end

    @testset "laws that stay frozen, with a reason" begin
        v = dr_solve(Pc, Qs)
        # No record: an older result, or another solver.
        res = dr_result(v, Pc, Qs; records=Dict(), vw_records=Dict())
        op = check_operability(dr_net(), res; config=dr_config("droop"))
        @test op["status"] == "evaluated"
        @test [(f["law"], f["reason"]) for f in dr_frozen(op)] ==
              [("volt_var", "no_modeled_law"), ("volt_watt", "no_modeled_law")]
        @test "I.SOL.OPERABILITY_CONTROLLERS_FROZEN" in _op_codes(op)
        @test any(contains("other than the Volt-var"), op["does_not_establish"])
        res = dr_result(v, Pc, Qs; records=Dict(), vw_records=Dict(), encoding="convex_hull")
        @test unique([f["reason"] for f in dr_frozen(check_operability(dr_net(), res;
              config=dr_config("droop")))]) == ["relaxed_encoding"]
        # PG on a grounded neutral reads the coil voltage: closed. PP on a
        # single-phase unit reads its coil voltage as well.
        for vref in ("PG_PER_PHASE", "PP_PER_PHASE", "PN_AVERAGED")
            op = check_operability(dr_net(vref=vref), dr_result(v, Pc, Qs); config=dr_config("droop"))
            @test ("volt_var", "closed") in dr_closed(op)
        end
        # PG with a neutral that is not grounded at the unit's bus monitors
        # another voltage than the coil's.
        net = dr_net(vref="PG_PER_PHASE")
        net["bus"]["l"]["perfectly_grounded_terminals"] = String[]
        net["shunt"] = Dict{String,Any}("men" => Dict{String,Any}("bus" => "l",
            "terminal_map" => ["n"], "G_1_1" => 10.0, "B_1_1" => 0.0))
        eq = frozen_dispatch_equilibrium(net, dr_result(v, Pc, Qs); controllers=:droop)
        @test unique([f["reason"] for f in eq.provenance["droop_laws_frozen"]]) == ["monitors_other_voltage"]
        # No droop law at all: nothing to list, no Finding.
        plain = dr_net(); delete!(plain["ibr"]["pv"], "control_profile")
        op = check_operability(plain, dr_result(v, Pc, U -> Qs(abs(v))); config=dr_config("droop"))
        @test !("I.SOL.OPERABILITY_CONTROLLERS_FROZEN" in _op_codes(op))
        @test isempty(dr_closed(op))
    end

    @testset "Kantorovich: γ bounds the sampled Lipschitz constant of J with the closure" begin
        v = dr_solve(Pc, Qs)
        net = dr_net(); res = dr_result(v, Pc, Qs)
        op = check_operability(net, res; config=dr_config("droop"))
        nk = op["kantorovich"]
        @test nk["outcome"] == "unique"
        eq = frozen_dispatch_equilibrium(net, res; controllers=:droop)
        @test any(!isnothing, eq._closures)
        V = equilibrium_voltages(eq, res)
        γ = nk["h"] / (nk["beta"] * nk["eta"])
        R = nk["ball_radius"]
        m = length(eq.free); d = DR_V0; s_base = op["jacobian"]["s_base_VA"]
        Jpu(Vx) = Matrix(equilibrium_jacobian(eq, Vx)) .* (d^2 / s_base)
        Vof(x) = (W = copy(V); W[eq.free] .= V[eq.free] .+ d .* complex.(x[1:m], x[m+1:end]); W)
        rng = Random.Xoshiro(20261217)
        worst = 0.0
        for k in 1:DROOP_SAMPLES
            x = (2 .* rand(rng, 2m) .- 1) .* R; y = (2 .* rand(rng, 2m) .- 1) .* R
            iseven(k) && (x = sign.(randn(rng, 2m)) .* R; y = sign.(randn(rng, 2m)) .* R)
            δ = maximum(abs, x - y); δ > 0 || continue
            worst = max(worst, opnorm(Jpu(Vof(x)) - Jpu(Vof(y)), Inf) / δ)
        end
        @test worst <= γ
    end

    @testset "certificate: sampled self-map and contraction with the closure" begin
        # A stiffer line, so that the certificate holds with the droop law.
        Z = 0.2 + 0.1im
        v = dr_solve(Pc, Qs; Z)
        net = dr_net(; Z); res = dr_result(v, Pc, Qs)
        op = check_operability(net, res; config=dr_config("droop"))
        cert = op["certificate"]
        @test cert["outcome"] == "contains_candidate"
        @test op["tier"] == "no_load_connected"
        eq = frozen_dispatch_equilibrium(net, res; controllers=:droop)
        V = equilibrium_voltages(eq, res)
        keys_c, _, droop = BMOPFTools._cert_coils(eq)
        @test any(!isempty, droop)
        # Chunked sums with a droop coil: move the load one line further, so
        # that it and the IBR are two coils, and split them over two chunks,
        # one coil each. The droop accumulator of the chunk that holds the IBR
        # adds to one that holds none; only the order of additions changes,
        # so the bound agrees to rounding and the outcome exactly. (The point
        # need not solve this network: both runs certify around the same V.)
        net2 = dr_net(; Z)
        net2["bus"]["k"] = deepcopy(net2["bus"]["l"])
        net2["line"]["l2"] = merge(deepcopy(net2["line"]["l1"]), Dict{String,Any}("bus_from" => "l", "bus_to" => "k"))
        net2["load"]["ld"]["bus"] = "k"
        res2 = deepcopy(res); res2["bus"]["k"] = deepcopy(res2["bus"]["l"])
        eq2 = frozen_dispatch_equilibrium(net2, res2; controllers=:droop)
        V2 = equilibrium_voltages(eq2, res2)
        opts = BMOPFTools._operability_config(dr_config("droop"))
        serial = BMOPFTools._operability_certificate(eq2, V2, opts; n_chunks=1)
        @test serial["n_coils"] == 2
        @test any(!isempty, BMOPFTools._cert_coils(eq2)[3])
        split = BMOPFTools._operability_certificate(eq2, V2, opts; n_chunks=2, block=1)
        @test split["outcome"] == serial["outcome"]
        for (a, b) in zip(split["regions"], serial["regions"])
            for key in ("load_scale_lower_bound", "valid_radius_max")
                a[key] === nothing ? (@test b[key] === nothing) :
                    (@test isapprox(a[key], b[key]; rtol=RTOL_IDENTITY))
            end
        end
        @test_throws ArgumentError BMOPFTools._operability_certificate(eq2, V2, opts; block=0)
        free = eq.free; pos = eq._free_position
        Yff = Matrix(eq.Y[free, free]); Yfs = Matrix(eq.Y[free, eq.fixed])
        Vnl = copy(V); Vnl[free] .= -(Yff \ (Yfs * V[eq.fixed]))
        W = [BMOPFTools._fd_coil_voltage(Vnl, p, q) for (p, q) in keys_c]
        C = zeros(length(keys_c), length(free))
        for (c, (p, q)) in enumerate(keys_c)
            p != 0 && pos[p] != 0 && (C[c, pos[p]] += 1)
            q != 0 && pos[q] != 0 && (C[c, pos[q]] -= 1)
        end
        K = C * (Yff \ C')
        icoil(c, u, λ) = λ * sum((BMOPFTools._fd_conj_power_and_slope(cmp, abs(u), eq._closures[k])[1]
            for (k, (cmp, rows)) in enumerate(zip(eq.components, eq._component_rows)) if rows == keys_c[c]);
            init=0.0im) / conj(u)
        T(u, λ) = W .- K * [icoil(c, u[c], λ) for c in eachindex(u)]
        rng = Random.Xoshiro(20261217)
        draw(ρ) = [W[c] + ρ * abs(W[c]) * sqrt(rand(rng)) * cis(2π * rand(rng)) for c in eachindex(W)]
        ucert = only(r for r in cert["regions"] if r["name"] == "no_load_uniform")
        @test cert["region"] == "no_load_uniform"
        for (ρ, λ) in ((ucert["radius_at_bound"], 0.999 * ucert["load_scale_lower_bound"]),
                       (cert["radius"], 1.0))
            selfmap = 0.0; lipschitz = 0.0
            for _ in 1:DROOP_SAMPLES
                u = draw(ρ); w = draw(ρ)
                Tu = T(u, λ)
                selfmap = max(selfmap, maximum(abs.(Tu .- W) ./ (ρ .* abs.(W))))
                du = maximum(abs.(u .- w) ./ abs.(W))
                lipschitz = max(lipschitz, maximum(abs.(Tu .- T(w, λ)) ./ abs.(W)) / du)
            end
            @test selfmap <= 1
            @test lipschitz < 1
        end
    end

    @testset "configuration and keyword validation" begin
        v = dr_solve(Pc, Qs); res = dr_result(v, Pc, Qs)
        for (key, bad) in (("controllers", "auto"), ("controllers", true), ("droop_binding_rtol", 0.0))
            cfg = BMOPFTools.load_config()
            cfg["solution"]["operability"][key] = bad
            @test_throws ArgumentError check_operability(dr_net(), res; config=cfg)
        end
        @test_throws ArgumentError frozen_dispatch_equilibrium(dr_net(), res; controllers=:bogus)
        # The seam keeps its frozen default.
        eq = frozen_dispatch_equilibrium(dr_net(), res)
        @test eq.provenance["closure"] == "frozen_dispatch"
        @test all(isnothing, eq._closures)
    end

    @testset "OPF: the exported record reproduces the solved reactive power" begin
        opt = optimizer_with_attributes(Ipopt.Optimizer, SOLVER_TIGHT...)
        for enc in (:softplus, :quadratic_spline, :cubic_spline)
            net = dr_net()
            res = solve_opf(net; optimizer=opt, droop_encoding=enc)
            @test res["termination_status"] in SOLVED_STATUSES
            row = res["modeled_volt_var"]["pv"]["1"]
            law = BMOPFTools._modeled_law(row, "baseline_var", "slope_var_per_V")
            U = res["bus"]["l"]["a"]["vm"]
            @test isapprox(first(BMOPFTools._law_value(law, U)), res["ibr"]["pv"]["a"]["qg"];
                           atol=DROOP_RECORD_ATOL_VA)
            h = enc === :softplus ? dr_softplus : enc === :quadratic_spline ? dr_quadratic : dr_cubic
            @test isapprox(first(BMOPFTools._law_value(law, U)), dr_vv(U, h);
                           rtol=DROOP_LAW_RTOL, atol=DROOP_LAW_RTOL * 6000)
            op = check_operability(net, res)
            @test op["closure"] == "droop"
            @test op["residual"]["passed"]
            @test ("volt_var", "closed") in dr_closed(op)
        end
        res = solve_opf(dr_net(); optimizer=opt, droop_encoding=:convex_hull)
        @test isempty(res["modeled_volt_var"])
        op = check_operability(dr_net(), res)
        @test "relaxed_encoding" in [f["reason"] for f in dr_frozen(op)]
    end
end
