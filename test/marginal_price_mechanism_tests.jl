# Mechanisms that move multiconductor marginal prices, one test set each.
#
# These are the worked cases of the technical note `docs/src/dlmp_explained.md`.
# Each pins a claim of that note against evidence that does not read the
# engine's duals:
#
# - Balanced: equal phase-to-neutral loads leave the neutral without current,
#   so each phase has the single-phase two-bus price (closed form).
# - Case 1: on a four-wire feeder, load added on an unloaded phase cancels part of
#   the neutral current, so its marginal loss is negative although no power
#   flows backwards. Exact derivative of the losses (closed form), away from
#   and near the loadability limit, where it alone makes the price negative.
# - Case 2: a neutral current rating that binds makes the price on that phase
#   negative. Exact derivative of the optimal cost and its zero crossing
#   (closed form).
# - Case 3: mutual reactance raises the voltage of another phase. The no-limit
#   voltages are a closed form; the prices under a binding overvoltage are
#   the duals of explicit power rows in an independent JuMP model.
# - Case 4: a shift of the floating neutral raises the phase-to-neutral voltage of
#   the light phase. Same evidence as Case 3.
#
# All cases share one feeder: an ideal three-phase source with an earthed
# neutral, one four-conductor line, and a load bus whose neutral floats
# unless a test earths it.

using Test
using BMOPFTools
using JuMP
using Ipopt
using LinearAlgebra

const _MECH_COST = 0.30           # source tariff, currency per kWh
const _MECH_V = 230.0             # source phase-to-earth voltage, V
const _MECH_A2 = cis(-2π / 3)     # phase-b rotation

# Tolerances.
# The engine against a closed form, solved by Ipopt at tol = 1e-10. The same
# solver setting gives 1e-6 relative on the two-bus closed form in
# marginal_price_tests.jl; the cases here agree to about 1e-10.
const MECH_PRICE_RTOL = 1e-6
# Case 1 near the loadability limit: the price carries the factor 1/(1 − κ) = 1000,
# which amplifies the solver's error by the same factor. Measured 1.1e-5 on
# Julia 1.10 (CI, December 2026) and 1e-9 on Julia 1.12; this is a margin of 9
# over the worst measured.
const MECH_NOSE_PRICE_RTOL = 1e-4
# A price that is zero by construction is compared absolutely, per kWh.
const MECH_PRICE_ATOL = 1e-7
# The engine against the independent JuMP model: two solves at tol = 1e-10.
const MECH_REFERENCE_RTOL = 1e-6
# Load-flow voltages against a closed form, in volts: rounding of one solve.
const MECH_VOLTAGE_ATOL_V = 1e-6

# Four-conductor line: phase resistance `r`, neutral resistance `rn`, phase
# self reactance `xs`, and mutual reactance `xm` between phases only. The
# load bus carries a constant-power load `p` on a-n, and on b-n and c-n too
# when `balanced`.
function _mech_feeder(; r=0.1, rn=0.1, xs=0.0, xm=0.0, p=10_000.0,
                      generator=nothing, neutral_rating=nothing,
                      earthed_neutral=false, load_bus=Dict{String,Any}(),
                      balanced=false)
    lc = Dict{String,Any}()
    for i in 1:4, j in 1:4
        lc["R_series_$(i)_$(j)"] = i == j ? (i == 4 ? rn : r) : 0.0
        phase_pair = i <= 3 && j <= 3
        lc["X_series_$(i)_$(j)"] = !phase_pair ? 0.0 : (i == j ? xs : xm)
    end
    neutral_rating === nothing ||
        (lc["i_max"] = [1e4, 1e4, 1e4, neutral_rating])
    b2 = Dict{String,Any}("terminal_names" => ["a", "b", "c", "n"])
    earthed_neutral && (b2["perfectly_grounded_terminals"] = ["n"])
    merge!(b2, load_bus)
    net = Dict{String,Any}(
        "bus" => Dict{String,Any}(
            "src" => Dict{String,Any}(
                "terminal_names" => ["a", "b", "c", "n"],
                "perfectly_grounded_terminals" => ["n"]),
            "b2" => b2),
        "voltage_source" => Dict{String,Any}("vs" => Dict{String,Any}(
            "bus" => "src", "terminal_map" => ["a", "b", "c"],
            "v_magnitude" => fill(_MECH_V, 3),
            "v_angle" => [0.0, -2π / 3, 2π / 3],
            "cost" => fill(_MECH_COST, 3))),
        "linecode" => Dict{String,Any}("lc" => lc),
        "line" => Dict{String,Any}("l1" => Dict{String,Any}(
            "bus_from" => "src", "bus_to" => "b2",
            "terminal_map_from" => ["a", "b", "c", "n"],
            "terminal_map_to" => ["a", "b", "c", "n"],
            "linecode" => "lc", "length" => 1.0)),
        "load" => Dict{String,Any}("an" => Dict{String,Any}(
            "bus" => "b2", "terminal_map" => ["a", "n"],
            "configuration" => "SINGLE_PHASE",
            "p_nom" => [p], "q_nom" => [0.0])))
    generator === nothing ||
        (net["generator"] = Dict{String,Any}("g" => generator))
    if balanced
        for phase in ("b", "c")
            net["load"]["$(phase)n"] = Dict{String,Any}(
                "bus" => "b2", "terminal_map" => [phase, "n"],
                "configuration" => "SINGLE_PHASE",
                "p_nom" => [p], "q_nom" => [0.0])
        end
    end
    return net
end

# A single-phase generator with its reactive power fixed at zero.
_mech_generator(terminals, cost; p_max=20_000.0) = Dict{String,Any}(
    "bus" => "b2", "terminal_map" => terminals,
    "configuration" => "SINGLE_PHASE", "p_min" => [0.0], "p_max" => [p_max],
    "q_min" => [0.0], "q_max" => [0.0], "cost" => [cost])

const _MECH_PROBES = [("b2", "a", "n"), ("b2", "b", "n"), ("b2", "c", "n"),
                      ("b2", "b", nothing)]

function _mech_solve(net)
    ctx = build_opf_model(net)
    model = BMOPFTools.opf_model(ctx)
    JuMP.set_silent(model)
    JuMP.set_attribute(model, "tol", 1e-10)
    optimize_opf!(ctx)
    @test string(JuMP.termination_status(model)) in SOLVED_STATUSES
    report = opf_marginal_prices(ctx; decompose=true, ports=_MECH_PROBES)
    @test report.status == :assessed
    @test report.decomposition["status"] == "assessed"
    return report
end

_mech_probe(report, id) = only(filter(
    p -> p.component_type == :probe && p.component_id == id, report.port_prices))
_mech_device(report, kind, id, coil=1) = only(filter(
    p -> p.component_type == kind && p.component_id == id && p.coil == coil,
    report.port_prices))

# The source injects on each listed phase, or carries nothing there: no
# power flows back to the source on those phases.
function _mech_no_reverse_flow(report, coils=1:3)
    for coil in coils
        @test _mech_device(report, :voltage_source, "vs", coil).active_power ≤
              MECH_PRICE_ATOL
    end
end

# The same feeder written directly in JuMP, sharing no code with the engine.
# Every device and probe has explicit power rows, so the dual of a row is the
# price of that port by definition. `ports` are (from, to, p) with terminal
# indices 1:4 = a, b, c, n and 0 = earth; `generator` is (from, to, cost) and
# `limit` is (from, to, v_max) on a port voltage.
function _mech_reference(Z; ports, generator, limit, earthed_neutral)
    Y = inv(Z)
    vs = [_MECH_V, _MECH_V * _MECH_A2, _MECH_V * conj(_MECH_A2), 0.0 + 0im]
    m = Model(Ipopt.Optimizer)
    set_silent(m); set_attribute(m, "tol", 1e-10)
    @variable(m, vr[k = 1:4], start = real(vs[k]))
    @variable(m, vi[k = 1:4], start = imag(vs[k]))
    earthed_neutral && (fix(vr[4], 0.0; force=true); fix(vi[4], 0.0; force=true))
    np = length(ports)
    @variable(m, ir[1:np + 1]); @variable(m, ii[1:np + 1])
    @variable(m, 0 <= pg <= 20_000.0)
    all_ports = [ports; [(generator[1], generator[2], 0.0)]]
    Yr, Yi = real(Y), imag(Y)
    # Line current into the load bus, I = Y (Vs − V).
    lr = [sum(Yr[k, j] * (real(vs[j]) - vr[j]) - Yi[k, j] * (imag(vs[j]) - vi[j])
              for j in 1:4) for k in 1:4]
    li = [sum(Yr[k, j] * (imag(vs[j]) - vi[j]) + Yi[k, j] * (real(vs[j]) - vr[j])
              for j in 1:4) for k in 1:4]
    A(k, f, t) = (k == f) - (k == t)
    kcl = earthed_neutral ? (1:3) : (1:4)
    @constraint(m, [k = kcl], lr[k] - sum(A(k, q[1], q[2]) * ir[d]
        for (d, q) in enumerate(all_ports)) == 0)
    @constraint(m, [k = kcl], li[k] - sum(A(k, q[1], q[2]) * ii[d]
        for (d, q) in enumerate(all_ports)) == 0)
    ur(f, t) = vr[f] - (t == 0 ? 0.0 : vr[t])
    ui(f, t) = vi[f] - (t == 0 ? 0.0 : vi[t])
    @constraint(m, prow[d = 1:np], ur(ports[d][1], ports[d][2]) * ir[d] +
        ui(ports[d][1], ports[d][2]) * ii[d] == ports[d][3])
    @constraint(m, [d = 1:np], ui(ports[d][1], ports[d][2]) * ir[d] -
        ur(ports[d][1], ports[d][2]) * ii[d] == 0)
    g = np + 1
    @constraint(m, ur(generator[1], generator[2]) * ir[g] +
        ui(generator[1], generator[2]) * ii[g] == -pg)
    @constraint(m, ui(generator[1], generator[2]) * ir[g] -
        ur(generator[1], generator[2]) * ii[g] == 0)
    @constraint(m, ur(limit[1], limit[2])^2 + ui(limit[1], limit[2])^2 <=
        limit[3]^2)
    source_power = sum(real(vs[k]) * lr[k] + imag(vs[k]) * li[k] for k in 1:3)
    @objective(m, Min, (_MECH_COST * source_power + generator[3] * pg) / 1000)
    optimize!(m)
    @assert termination_status(m) == MOI.LOCALLY_SOLVED
    return [1000 * dual(prow[d]) for d in 1:np]
end

@testset "Marginal price mechanisms" begin

    @testset "balanced withdrawal sees the positive-sequence price" begin
        # Equal loads on a-n, b-n and c-n: the neutral carries no current, so
        # each phase is the two-bus closed form with loop resistance r alone.
        r, rn, p = 0.1, 0.1, 10_000.0
        u = (_MECH_V + sqrt(_MECH_V^2 - 4r * p)) / 2
        report = _mech_solve(_mech_feeder(; r, rn, p, balanced=true))
        for id in ("b2:a-n", "b2:b-n", "b2:c-n")
            port = _mech_probe(report, id)
            @test port.voltage ≈ u atol=MECH_VOLTAGE_ATOL_V
            @test port.active_price ≈ _MECH_COST * _MECH_V / (2u - _MECH_V) rtol=MECH_PRICE_RTOL
        end
    end

    @testset "Case 1: negative marginal loss on the light phase" begin
        r, rn, p = 0.1, 0.1, 10_000.0
        # Phase a loop: U = V − (r + rn) I with I = p/U, all real.
        u = (_MECH_V + sqrt(_MECH_V^2 - 4(r + rn) * p)) / 2
        i = p / u
        κ = i * (r + rn) / u
        u_bn = _MECH_V * _MECH_A2 - rn * i
        # d(losses)/dp_bn: neutral cross term plus the response of the
        # constant-power load on a to the shifted neutral, both exact.
        dloss_bn = 2i * rn * real(1 / u_bn) / (1 - κ)
        @test dloss_bn < 0

        report = _mech_solve(_mech_feeder(; r, rn, p))
        _mech_no_reverse_flow(report)
        bn = _mech_probe(report, "b2:b-n")
        @test bn.active_price ≈ _MECH_COST * (1 + dloss_bn) rtol=MECH_PRICE_RTOL
        @test bn.active_price < _MECH_COST
        @test real(bn.components[:energy]) ≈ _MECH_COST rtol=MECH_PRICE_RTOL
        @test real(bn.components[:loss]) ≈ _MECH_COST * dloss_bn rtol=MECH_PRICE_RTOL
        # The heavy phase: the two-bus closed form with loop resistance r + rn.
        @test _mech_probe(report, "b2:a-n").active_price ≈
              _MECH_COST * _MECH_V / (2u - _MECH_V) rtol=MECH_PRICE_RTOL
        # Phase b to earth returns through ideal earth, not the neutral: the
        # neutral current does not change, so the price is the tariff.
        @test _mech_probe(report, "b2:b-earth").active_price ≈
              _MECH_COST atol=MECH_PRICE_ATOL

        # A balanced increment at this unbalanced point costs the average of
        # the three port prices; c-n mirrors b-n (Re(1/U_cn) = Re(1/U_bn)).
        # A positive-sequence model of the same total load spread evenly is
        # the balanced closed form at p/3, a different number.
        price_an = _MECH_COST * _MECH_V / (2u - _MECH_V)
        increment = (price_an + 2 * _MECH_COST * (1 + dloss_bn)) / 3
        @test (_mech_probe(report, "b2:a-n").active_price +
               _mech_probe(report, "b2:b-n").active_price +
               _mech_probe(report, "b2:c-n").active_price) / 3 ≈
              increment rtol=MECH_PRICE_RTOL
        u_spread = (_MECH_V + sqrt(_MECH_V^2 - 4r * p / 3)) / 2
        spread = _MECH_COST * _MECH_V / (2u_spread - _MECH_V)
        report_spread = _mech_solve(_mech_feeder(; r, rn, p=p / 3, balanced=true))
        @test _mech_probe(report_spread, "b2:a-n").active_price ≈ spread rtol=MECH_PRICE_RTOL
        @test increment - spread > 100 * MECH_PRICE_RTOL * spread

        # Near the loadability limit the factor 1/(1 − κ) amplifies a small
        # neutral drop: a negative price from the loss part alone. Pick κ on
        # the high-voltage branch, where V = U (1 + κ).
        r, rn, κ = 0.1, 0.001, 0.999
        u = _MECH_V / (1 + κ)
        i = κ * u / (r + rn)
        u_bn = _MECH_V * _MECH_A2 - rn * i
        price_bn = _MECH_COST * (1 + 2i * rn * real(1 / u_bn) / (1 - κ))
        @test rn * i < 2.0          # the neutral rises by about a volt
        @test price_bn < 0
        report = _mech_solve(_mech_feeder(; r, rn, p=u * i))
        @test _mech_device(report, :load, "an").voltage ≈ u atol=MECH_VOLTAGE_ATOL_V
        @test _mech_probe(report, "b2:b-n").active_price ≈ price_bn rtol=MECH_NOSE_PRICE_RTOL
    end

    @testset "Case 2: a binding neutral rating makes the light-phase price negative" begin
        r, rn, p, i_max, cg = 0.1, 0.1, 10_000.0, 30.0, 1.20
        # The generator on a-n is dispatched only to hold the neutral current
        # at its rating, so the phase-a line current is i_max.
        u = _MECH_V - (r + rn) * i_max
        u_bn = _MECH_V * _MECH_A2 - rn * i_max
        β = real(1 / u_bn)
        # Keeping |I_a + I_b| = i_max: d Re(I_a) = −β dp. Then
        # dP_gen/dp = (u − r i_max) β and dP_source/dp = −V β + Re(V a²/u_bn).
        price_bn = _MECH_COST * (-_MECH_V * β + real(_MECH_V * _MECH_A2 / u_bn)) +
                   cg * (u - r * i_max) * β
        @test price_bn < 0
        # With the dispatch held, the a-n withdrawal is constant power and
        # the loss part is that of Case 1 at the current i_max.
        κ = i_max * (r + rn) / u
        loss_bn = _MECH_COST * 2i_max * rn * β / (1 - κ)

        report = _mech_solve(_mech_feeder(; r, rn, p, neutral_rating=i_max,
            generator=_mech_generator(["a", "n"], cg)))
        _mech_no_reverse_flow(report)
        generator = _mech_device(report, :generator, "g")
        @test 0 < -generator.active_power < 20_000.0
        bn = _mech_probe(report, "b2:b-n")
        @test bn.active_price ≈ price_bn rtol=MECH_PRICE_RTOL
        @test real(bn.components[:loss]) ≈ loss_bn rtol=MECH_PRICE_RTOL
        @test real(bn.components[:congestion]) < -_MECH_COST
        # The marginal unit on a-n is the generator.
        @test _mech_probe(report, "b2:a-n").active_price ≈ cg rtol=MECH_PRICE_RTOL
        # A withdrawal to earth leaves the neutral current unchanged.
        @test _mech_probe(report, "b2:b-earth").active_price ≈
              _MECH_COST atol=MECH_PRICE_ATOL

        # The exact crossover: at this generator cost the b-n price is zero.
        # The small-drop reading 1.5c − c_g/2 would put it at c_g = 3c.
        cg_zero = _MECH_COST * (-_MECH_V * β + real(_MECH_V * _MECH_A2 / u_bn)) /
                  (-(u - r * i_max) * β)
        @test 3.0 < cg_zero / _MECH_COST < 3.1
        report = _mech_solve(_mech_feeder(; r, rn, p, neutral_rating=i_max,
            generator=_mech_generator(["a", "n"], cg_zero)))
        @test _mech_probe(report, "b2:b-n").active_price ≈ 0.0 atol=MECH_PRICE_ATOL
    end

    @testset "Case 3: mutual reactance couples a limit on one phase to the others" begin
        r, xs, xm, p = 0.1, 0.3, 0.15, 20_000.0
        zs, zm = r + xs * im, xm * im
        # Closed form without a limit: only phase a carries current, so the
        # other phases see −zm I_a. With U_a = V − zs conj(p/U_a) and p real,
        # V conj(U_a) = |U_a|² + zs p, so |U_a|² is the high-voltage root of
        # |U|⁴ − (V² − 2 r p)|U|² + |zs|² p² = 0 and U_a = (|U_a|² + conj(zs) p)/V.
        b = _MECH_V^2 - 2r * p
        u_a_sq = (b + sqrt(b^2 - 4abs2(zs) * p^2)) / 2
        u_a = (u_a_sq + conj(zs) * p) / _MECH_V
        i_a = conj(p / u_a)
        u_b = _MECH_V * _MECH_A2 - zm * i_a
        u_c = _MECH_V * conj(_MECH_A2) - zm * i_a
        @test abs(u_b) > _MECH_V > abs(u_c)
        report = _mech_solve(_mech_feeder(; r, xs, xm, p, earthed_neutral=true))
        @test _mech_probe(report, "b2:b-n").voltage ≈ abs(u_b) atol=MECH_VOLTAGE_ATOL_V
        @test _mech_probe(report, "b2:c-n").voltage ≈ abs(u_c) atol=MECH_VOLTAGE_ATOL_V

        # A free generator on b-earth, curtailed by an upper voltage limit on
        # phase b. Load on a pushes U_b up; load on c pulls it down.
        v_max = 245.0
        report = _mech_solve(_mech_feeder(; r, xs, xm, p, earthed_neutral=true,
            generator=_mech_generator(["b", "n"], 0.0),
            load_bus=Dict{String,Any}("v_max" => [1e4, v_max, 1e4])))
        Z = zeros(ComplexF64, 4, 4)
        for i in 1:3, j in 1:3
            Z[i, j] = i == j ? zs : zm
        end
        Z[4, 4] = 0.1
        reference = _mech_reference(Z; earthed_neutral=true,
            ports=[(1, 0, p), (3, 0, 0.0)], generator=(2, 0, 0.0),
            limit=(2, 0, v_max))
        a = _mech_device(report, :load, "an")
        c = _mech_probe(report, "b2:c-n")
        @test a.active_price ≈ reference[1] rtol=MECH_REFERENCE_RTOL
        @test c.active_price ≈ reference[2] rtol=MECH_REFERENCE_RTOL
        # Phase b exports to the source; phases a and c do not.
        _mech_no_reverse_flow(report, (1, 3))
        # Phase c has no limit and no generator, and still a negative price.
        @test c.active_price < 0
        @test real(c.components[:voltage]) < 0
        # More load on a worsens the overvoltage on b.
        @test real(a.components[:voltage]) > 0
    end

    @testset "Case 4: neutral shift couples the light phase to the heavy one" begin
        r, rn, p = 0.1, 0.1, 20_000.0
        # Closed form without a limit: the neutral rises to rn I.
        u = (_MECH_V + sqrt(_MECH_V^2 - 4(r + rn) * p)) / 2
        u_bn = _MECH_V * _MECH_A2 - rn * p / u
        @test abs(u_bn) > _MECH_V
        report = _mech_solve(_mech_feeder(; r, rn, p))
        @test _mech_probe(report, "b2:b-n").voltage ≈ abs(u_bn) atol=MECH_VOLTAGE_ATOL_V

        # A free generator on b-n, curtailed by a phase-to-neutral limit.
        vpn_max = 245.0
        report = _mech_solve(_mech_feeder(; r, rn, p,
            generator=_mech_generator(["b", "n"], 0.0),
            load_bus=Dict{String,Any}("vpn_max" => [1e4, vpn_max, 1e4])))
        Z = Matrix{ComplexF64}(Diagonal([r, r, r, rn]))
        reference = _mech_reference(Z; earthed_neutral=false,
            ports=[(1, 4, p), (3, 4, 0.0)], generator=(2, 4, 0.0),
            limit=(2, 4, vpn_max))
        a = _mech_device(report, :load, "an")
        c = _mech_probe(report, "b2:c-n")
        @test a.active_price ≈ reference[1] rtol=MECH_REFERENCE_RTOL
        @test c.active_price ≈ reference[2] rtol=MECH_REFERENCE_RTOL
        _mech_no_reverse_flow(report, (1, 3))
        # Load on the heavy phase shifts the neutral further and worsens the
        # overvoltage on the light phase.
        @test real(a.components[:voltage]) > 0
        @test real(c.components[:voltage]) > 0
    end
end
