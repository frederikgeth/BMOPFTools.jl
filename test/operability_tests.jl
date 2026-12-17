# Tests for the post-OPF operability check (`check_operability`) and its
# integration into `profile_solution` and the execution interface.
#
# Evidence used:
#   * closed form: a source, one line and a constant-power load. The load
#     voltage solves |V|⁴ + (2(RP + XQ) − V0²)|V|² + |Z|²|S|² = 0, the nose is
#     at scale V0² / (2(Re(Z·conj S) + |Z||S|)), and the determinant of the real
#     Jacobian is 1/|Z|² − |S|²/|V|⁴. For a 2×2 matrix the product of the
#     singular values is |det|, so σ_min·σ_max must equal the closed-form
#     determinant, scaled to per unit by (V_base²/S_base)². Both roots are
#     regular below the nose (PSK-000020): the low-voltage root must pass the
#     regularity test, which shows that the test does not identify the branch;
#   * an independent algorithm: on a four-wire network with every load law,
#     the iterated σ_min against the dense singular values of LinearAlgebra;
#   * coordinates: σ scales as 1/s_base exactly; the singular verdict and the
#     ratio to the linear part do not change.

using LinearAlgebra, SparseArrays
import JSON3, JSONSchema
using BMOPFTools: frozen_dispatch_equilibrium, equilibrium_voltages,
    equilibrium_residual, equilibrium_jacobian

# Value comparisons run the iterations to a step change of 1e-13 (_OP_TIGHT); on a
# 2×2 matrix whose two singular values differ the error after stopping is
# within a small multiple of it. 1e-6 leaves margin and still catches a wrong
# determinant, which is off by order one.
const OP_SIGMA_RTOL = 1e-6
# Newton on the frozen-dispatch equations, used to build solved test points:
# stop when the step is below this fraction of the voltage magnitude.
const OP_NEWTON_STEP_RTOL = 1e-13

# Comparisons of the singular values with a closed form or svdvals run the
# iterations to a step change of 1e-13 (the packaged default, 1e-4, is set for
# the near-singular screen, not for digits).
const _OP_TIGHT = let c = BMOPFTools.load_config()
    c["solution"]["operability"]["iteration_rtol"] = 1e-13
    c["solution"]["operability"]["max_iterations"] = 5000
    c
end
# The packaged default must still place σ_min within this fraction of its
# converged value on the four-wire fixture: far below the 0.1 screen.
const OP_DEFAULT_SIGMA_RTOL = 1e-2

function _op_two_bus(; V0=230.0, R=0.5, X=0.3, P=10_000.0, Q=4_000.0)
    Dict{String,Any}(
        "bus" => Dict{String,Any}(
            "s" => Dict{String,Any}("terminal_names" => ["a", "n"],
                                    "perfectly_grounded_terminals" => ["n"]),
            "l" => Dict{String,Any}("terminal_names" => ["a", "n"],
                                    "perfectly_grounded_terminals" => ["n"])),
        "voltage_source" => Dict{String,Any}("vs" => Dict{String,Any}(
            "bus" => "s", "terminal_map" => ["a"], "v_magnitude" => [V0], "v_angle" => [0.0])),
        "line" => Dict{String,Any}("l1" => Dict{String,Any}(
            "bus_from" => "s", "bus_to" => "l",
            "terminal_map_from" => ["a"], "terminal_map_to" => ["a"],
            "R_series_1_1" => R, "X_series_1_1" => X)),
        "load" => Dict{String,Any}("ld" => Dict{String,Any}(
            "bus" => "l", "terminal_map" => ["a", "n"], "configuration" => "WYE",
            "model" => "constant_power", "p_nom" => [P], "q_nom" => [Q])))
end

function _op_two_bus_voltage(V0, Z, S, branch)
    c = real(Z) * real(S) + imag(Z) * imag(S)
    disc = branch == 0 ? 0.0 : (V0^2 - 2c)^2 - 4 * abs2(Z) * abs2(S)
    m2 = ((V0^2 - 2c) + branch * sqrt(disc)) / 2
    (m2 + conj(Z) * S) / V0
end

# A result dict carrying only bus voltages, from (bus, terminal) => voltage.
function _op_result(voltages)
    bus = Dict{String,Any}()
    for ((b, t), v) in voltages
        rec = get!(bus, b, Dict{String,Any}())
        rec[t] = Dict{String,Any}("vr" => real(v), "vi" => imag(v))
    end
    Dict{String,Any}("bus" => bus, "termination_status" => "LOCALLY_SOLVED")
end

_op_two_bus_result(V) = _op_result(Dict(("s", "a") => 230.0 + 0im, ("s", "n") => 0im,
                                        ("l", "a") => V, ("l", "n") => 0im))

# Two-bus feeder with a second, very short line before the load: its
# impedance is below the default negligible-line cutoff of the Ybus builders.
function _op_short_line(; Zs=complex(5e-5, 3e-5))
    net = _op_two_bus()
    net["bus"]["m"] = Dict{String,Any}("terminal_names" => ["a", "n"],
                                       "perfectly_grounded_terminals" => ["n"])
    net["line"]["l1"]["bus_to"] = "m"
    net["line"]["short"] = Dict{String,Any}("bus_from" => "m", "bus_to" => "l",
        "terminal_map_from" => ["a"], "terminal_map_to" => ["a"],
        "R_series_1_1" => real(Zs), "X_series_1_1" => imag(Zs))
    net
end

# Four-wire feeder with a floating neutral at the load bus: a ZIP wye load,
# a constant-current delta load and a single-phase exponential load.
function _op_four_wire()
    line = Dict{String,Any}("bus_from" => "s", "bus_to" => "m",
        "terminal_map_from" => ["a", "b", "c", "n"], "terminal_map_to" => ["a", "b", "c", "n"])
    for i in 1:4, j in 1:4
        line["R_series_$(i)_$(j)"] = i == j ? 0.08 : 0.02
        line["X_series_$(i)_$(j)"] = i == j ? 0.12 : 0.05
    end
    Dict{String,Any}(
        "bus" => Dict{String,Any}(
            "s" => Dict{String,Any}("terminal_names" => ["a", "b", "c", "n"],
                                    "perfectly_grounded_terminals" => ["n"]),
            "m" => Dict{String,Any}("terminal_names" => ["a", "b", "c", "n"])),
        "voltage_source" => Dict{String,Any}("vs" => Dict{String,Any}(
            "bus" => "s", "terminal_map" => ["a", "b", "c"],
            "v_magnitude" => [230.0, 230.0, 230.0], "v_angle" => [0.0, -2pi / 3, 2pi / 3])),
        "line" => Dict{String,Any}("l1" => line),
        "load" => Dict{String,Any}(
            "zip" => Dict{String,Any}("bus" => "m", "terminal_map" => ["a", "b", "c", "n"],
                "configuration" => "WYE", "model" => "zip", "v_nom" => [230.0],
                "p_nom" => [4000.0, 3000.0, 5000.0], "q_nom" => [1000.0, 800.0, 1500.0],
                "alpha_z" => [0.3], "alpha_i" => [0.3], "alpha_p" => [0.4],
                "beta_z" => [0.5], "beta_i" => [0.2], "beta_p" => [0.3]),
            "cc" => Dict{String,Any}("bus" => "m", "terminal_map" => ["a", "b", "c"],
                "configuration" => "DELTA", "model" => "constant_current", "v_nom" => [400.0],
                "p_nom" => [2000.0, 2500.0, 1500.0], "q_nom" => [500.0, 700.0, 300.0]),
            "exp_a" => Dict{String,Any}("bus" => "m", "terminal_map" => ["a", "n"],
                "configuration" => "WYE", "model" => "exponential", "v_nom" => [230.0],
                "p_nom" => [1200.0], "q_nom" => [400.0], "gamma_p" => [0.8], "gamma_q" => [1.6])))
end

# Solve the frozen-dispatch equations by Newton from the source voltages, to
# build a solved point for the tests (the check itself never solves).
function _op_newton(eq)
    V = equilibrium_voltages(eq, Dict{Tuple{String,String},ComplexF64}())
    for i in eq.free
        node = eq.nodes[i]
        V[i] = node[2] == "a" ? 230.0 : node[2] == "b" ? 230.0 * cis(-2pi / 3) :
               node[2] == "c" ? 230.0 * cis(2pi / 3) : 0.0im
    end
    m = length(eq.free)
    for _ in 1:50
        F = equilibrium_residual(eq, V)
        dx = equilibrium_jacobian(eq, V) \ vcat(real(F), imag(F))
        V[eq.free] .-= complex.(dx[1:m], dx[m+1:end])
        maximum(abs, dx) <= OP_NEWTON_STEP_RTOL * 230.0 && break
    end
    V
end

_op_codes(op) = Set(String(f["code"]) for f in op["findings"])

@testset "check_operability" begin
    V0 = 230.0; Z = 0.5 + 0.3im; S1 = 10_000.0 + 4_000.0im
    nose = V0^2 / (2 * (real(Z * conj(S1)) + abs(Z) * abs(S1)))
    pu = V0^2 / 1e6          # J_pu = J_SI · V_base² / S_base (one voltage base)
    # Below this scale the no-load certificate holds at the high root and
    # raises the tier above local regularity (operability_certificate_tests.jl).
    λc = V0^2 / (4 * abs(Z) * abs(S1))

    @testset "two-bus closed form: regular high root, σ_min·σ_max = |det|" begin
        for λ in (0.5, 1.0, 0.9 * nose)
            S = λ * S1
            V = _op_two_bus_voltage(V0, Z, S, 1)
            op = check_operability(_op_two_bus(P=real(S), Q=imag(S)), _op_two_bus_result(V); config=_OP_TIGHT)
            @test op["status"] == "evaluated"
            @test λ < λc ? op["tier"] == "no_load_connected" :
                           op["tier"] in ("local_regularity", "local_uniqueness")
            @test op["regular"] === true
            @test op["near_singular"] === false
            @test "I.SOL.OPERABILITY_LOCAL_REGULARITY" in _op_codes(op)
            @test op["residual"]["passed"]
            jac = op["jacobian"]
            @test jac["size"] == 2
            @test jac["converged"]
            det_closed = 1 / abs2(Z) - abs2(S) / abs(V)^4
            @test isapprox(jac["sigma_min"] * jac["sigma_max"], det_closed * pu^2; rtol=OP_SIGMA_RTOL)
            # No load law beyond constant power: the linear part is the line,
            # whose two singular values are both 1/|Z|.
            @test isapprox(jac["sigma_min_linear_part"], pu / abs(Z); rtol=OP_SIGMA_RTOL)
            @test op["critical_buses"] == [Dict{String,Any}("bus" => "l", "share" => 1.0)]
            @test op["knowledge_ids"] == ["PSK-000020", "PSK-000021"]
        end
    end

    @testset "two-bus: the low-voltage root is also regular (PSK-000020)" begin
        S = 1.0 * S1
        V_low = _op_two_bus_voltage(V0, Z, S, -1)
        op = check_operability(_op_two_bus(P=real(S), Q=imag(S)), _op_two_bus_result(V_low); config=_OP_TIGHT)
        @test op["status"] == "evaluated"
        @test op["regular"] === true
        @test op["tier"] in ("local_regularity", "local_uniqueness")   # never no_load_connected
        det_closed = 1 / abs2(Z) - abs2(S) / abs(V_low)^4
        @test det_closed < 0
        @test isapprox(op["jacobian"]["sigma_min"] * op["jacobian"]["sigma_max"],
                       abs(det_closed) * pu^2; rtol=OP_SIGMA_RTOL)
        @test op["near_singular"] === false
        @test any(s -> occursin("high-voltage", s), op["does_not_establish"])
    end

    @testset "two-bus: singular at the nose, near singular just below it" begin
        S = nose * S1
        op = check_operability(_op_two_bus(P=real(S), Q=imag(S)),
                               _op_two_bus_result(_op_two_bus_voltage(V0, Z, S, 0)))
        @test op["status"] == "evaluated"
        @test op["regular"] === false
        @test op["tier"] == "none"
        @test "W.SOL.JACOBIAN_SINGULAR" in _op_codes(op)
        @test !("I.SOL.OPERABILITY_LOCAL_REGULARITY" in _op_codes(op))

        S = 0.999 * nose * S1
        op = check_operability(_op_two_bus(P=real(S), Q=imag(S)),
                               _op_two_bus_result(_op_two_bus_voltage(V0, Z, S, 1)))
        @test op["regular"] === true
        @test op["near_singular"] === true
        @test op["jacobian"]["sigma_min_ratio"] < 0.1
        @test "W.SOL.JACOBIAN_NEAR_SINGULAR" in _op_codes(op)
    end

    @testset "coordinates: σ scales with 1/s_base, the verdict does not" begin
        S = 1.0 * S1
        net = _op_two_bus(P=real(S), Q=imag(S))
        res = _op_two_bus_result(_op_two_bus_voltage(V0, Z, S, 1))
        cfg = BMOPFTools.load_config()
        cfg["solution"]["operability"]["s_base_VA"] = 1e3
        a = check_operability(net, res)
        b = check_operability(net, res; config=cfg)
        @test isapprox(b["jacobian"]["sigma_min"], a["jacobian"]["sigma_min"] * 1e3; rtol=OP_SIGMA_RTOL)
        @test isapprox(b["jacobian"]["sigma_min_ratio"], a["jacobian"]["sigma_min_ratio"];
                       rtol=OP_SIGMA_RTOL)
        @test a["regular"] === b["regular"] === true
    end

    @testset "a line below the negligible-line cutoff keeps its node" begin
        # The OPF stamps every line with its impedance; merging this one would
        # put its voltage drop into the residual. Exact voltages from the
        # closed form for the series impedance must pass the residual check.
        Zs = complex(5e-5, 3e-5)
        @test abs(Zs) < BMOPFTools.YbusCutoffs().line_z_ohm
        Ztot = complex(0.5, 0.3) + Zs; Sl = complex(10_000.0, 4_000.0)
        Vl = _op_two_bus_voltage(230.0, Ztot, Sl, 1)
        Vm = Vl + Zs * conj(Sl / Vl)
        res = _op_result(Dict(("s", "a") => 230.0 + 0im, ("s", "n") => 0im, ("m", "a") => Vm,
                              ("m", "n") => 0im, ("l", "a") => Vl, ("l", "n") => 0im))
        op = check_operability(_op_short_line(; Zs), res)
        @test op["status"] == "evaluated"
        @test op["equilibrium"]["n_free_nodes"] == 2
        @test op["residual"]["worst_tolerance_ratio"] < 1
    end

    @testset "four-wire feeder: σ_min against dense singular values" begin
        net = _op_four_wire()
        eq = frozen_dispatch_equilibrium(net)
        V = _op_newton(eq)
        res = _op_result(Dict(node => V[i] for (node, i) in eq.index if i != 0))
        op = check_operability(net, res; config=_OP_TIGHT)
        @test op["status"] == "evaluated"
        @test op["residual"]["passed"]
        @test op["regular"] === true
        σ = svdvals(Matrix(equilibrium_jacobian(eq, V))) .* pu
        @test isapprox(op["jacobian"]["sigma_min"], minimum(σ); rtol=OP_SIGMA_RTOL)
        # σ_min is ‖J v‖ for a unit v, so never below the true value; σ_max is
        # ‖J x‖ for a unit x, so never above it. Power iteration on clustered
        # top singular values converges slowly, so σ_max is held to the bound
        # (it enters only the singular test, as a relative scale).
        @test op["jacobian"]["sigma_min"] >= minimum(σ) * (1 - OP_SIGMA_RTOL)
        @test op["jacobian"]["sigma_max"] <= maximum(σ) * (1 + OP_SIGMA_RTOL)
        @test op["critical_buses"][1]["bus"] == "m"
        @test op["equilibrium"]["n_free_nodes"] == length(eq.free)
        default = check_operability(net, res)
        @test default["jacobian"]["converged"]
        @test isapprox(default["jacobian"]["sigma_min"], minimum(σ); rtol=OP_DEFAULT_SIGMA_RTOL)
    end

    @testset "indeterminate: voltages that do not solve the equations" begin
        S = 1.0 * S1
        V = _op_two_bus_voltage(V0, Z, S, 1)
        op = check_operability(_op_two_bus(P=real(S), Q=imag(S)), _op_two_bus_result(1.01 * V))
        @test op["status"] == "indeterminate"
        @test op["reason"] == "equations_not_satisfied"
        @test op["regular"] === nothing
        @test op["jacobian"] === nothing
        @test !op["residual"]["passed"]
        @test "W.SOL.OPERABILITY_INDETERMINATE" in _op_codes(op)
    end

    @testset "indeterminate: a missing voltage" begin
        net = _op_two_bus()
        res = _op_result(Dict(("s", "a") => 230.0 + 0im))
        op = check_operability(net, res)
        @test op["status"] == "indeterminate"
        @test op["reason"] == "missing_voltages"
    end

    @testset "not applicable: outside the frozen-dispatch scope" begin
        net = _op_two_bus()
        res = _op_two_bus_result(_op_two_bus_voltage(V0, Z, S1, 1))
        res["feasible"] = false
        op = check_operability(net, res)
        @test op["status"] == "not_applicable"
        @test "infeasible_result" in [r["reason"] for r in op["reasons"]]
        @test op["tier"] == "none"
        @test "I.SOL.OPERABILITY_NOT_APPLICABLE" in _op_codes(op)

        nosource = _op_two_bus(); delete!(nosource, "voltage_source")
        op = check_operability(nosource, _op_two_bus_result(1.0 + 0im))
        @test op["status"] == "not_applicable"
        @test "no_voltage_reference" in [r["reason"] for r in op["reasons"]]
    end

    @testset "configuration is validated" begin
        res = _op_two_bus_result(_op_two_bus_voltage(V0, Z, S1, 1))
        for (key, bad) in (("near_singular_ratio", -1.0), ("singular_rtol", 1.0),
                           ("max_iterations", true), ("enabled", 1))
            cfg = BMOPFTools.load_config()
            cfg["solution"]["operability"][key] = bad
            @test_throws ArgumentError check_operability(_op_two_bus(), res; config=cfg)
        end
    end

    @testset "a spare terminal is left out, not reported singular" begin
        S = 1.0 * S1
        net = _op_two_bus(P=real(S), Q=imag(S))
        push!(net["bus"]["l"]["terminal_names"], "x")
        V = _op_two_bus_voltage(V0, Z, S, 1)
        op = check_operability(net, _op_two_bus_result(V); config=_OP_TIGHT)   # no voltage for l.x
        @test op["status"] == "evaluated"
        @test op["regular"] === true
        @test op["equilibrium"]["n_isolated_nodes"] == 1
        @test op["equilibrium"]["isolated_nodes"] == ["l.x"]
        @test op["jacobian"]["size"] == 2
        det_closed = 1 / abs2(Z) - abs2(S) / abs(V)^4
        @test isapprox(op["jacobian"]["sigma_min"] * op["jacobian"]["sigma_max"],
                       det_closed * pu^2; rtol=OP_SIGMA_RTOL)
    end

    @testset "zero voltage across a loaded coil: indeterminate, no exception" begin
        # A constant-power coil draws an undefined current at zero voltage, so
        # its row has no finite residual to report.
        net = _op_two_bus(P=real(S1), Q=imag(S1))
        res = _op_two_bus_result(0.0im)
        op = check_operability(net, res)
        @test op["status"] == "indeterminate"
        @test op["reason"] == "equations_not_satisfied"
        @test op["residual"]["passed"] === false
        @test op["residual"]["worst_residual_A"] === nothing
        @test "W.SOL.OPERABILITY_INDETERMINATE" in _op_codes(op)
        @test JSON3.read(JSON3.write(op))["status"] == "indeterminate"
        cfg = BMOPFTools.load_config()
        cfg["solution"]["operability"]["enabled"] = true
        v = profile_solution(net, res; config=cfg).results[:verdict]
        @test v["operability"]["status"] == "indeterminate"
    end

    @testset "equations that cannot be built: not applicable, no exception" begin
        net = _op_two_bus()
        net["load"]["ld"]["model"] = "no_such_model"
        res = _op_two_bus_result(_op_two_bus_voltage(V0, Z, S1, 1))
        op = check_operability(net, res)
        @test op["status"] == "not_applicable"
        @test op["reason"] == "equations_not_constructed"
        cfg = BMOPFTools.load_config()
        cfg["solution"]["operability"]["enabled"] = true
        v = profile_solution(net, res; config=cfg).results[:verdict]
        @test v["operability"]["status"] == "not_applicable"
        @test "operability" in v["coverage"]["not_applicable"]
    end

    @testset "an unconverged iteration is indeterminate, not regular" begin
        cfg = BMOPFTools.load_config()
        cfg["solution"]["operability"]["max_iterations"] = 1
        S = 1.0 * S1
        op = check_operability(_op_two_bus(P=real(S), Q=imag(S)),
            _op_two_bus_result(_op_two_bus_voltage(V0, Z, S, 1)); config=cfg)
        @test op["status"] == "indeterminate"
        @test op["reason"] == "iteration_not_converged"
        @test op["regular"] === nothing
        @test op["tier"] == "none"
    end

    @testset "below resolution: indeterminate when the linear part is below the cutoff too" begin
        # A cutoff that the linear part also falls below stands in for a stiff
        # feeder: on the four-wire case the passive network's σ_min is a small
        # fraction of σ_max, so with singular_rtol = 0.5 both fall under it.
        net = _op_four_wire()
        eq = frozen_dispatch_equilibrium(net)
        V = _op_newton(eq)
        res = _op_result(Dict(node => V[i] for (node, i) in eq.index if i != 0))
        base = check_operability(net, res)
        @test base["regular"] === true
        @test base["jacobian"]["sigma_min_linear_part"] <= 0.5 * base["jacobian"]["sigma_max"]
        cfg = BMOPFTools.load_config()
        cfg["solution"]["operability"]["singular_rtol"] = 0.5
        op = check_operability(net, res; config=cfg)
        @test op["status"] == "indeterminate"
        @test op["reason"] == "below_resolution"
        @test op["regular"] === nothing
        @test op["tier"] == "none"
        @test "W.SOL.OPERABILITY_INDETERMINATE" in _op_codes(op)
        @test !("W.SOL.JACOBIAN_SINGULAR" in _op_codes(op))
        @test JSON3.read(JSON3.write(op))["reason"] == "below_resolution"
        # At the nose the linear part stays above the default cutoff, so the
        # Jacobian is still reported singular (the nose testset above).
        S = nose * S1
        opn = check_operability(_op_two_bus(P=real(S), Q=imag(S)),
                                _op_two_bus_result(_op_two_bus_voltage(V0, Z, S, 0)))
        @test opn["jacobian"]["sigma_min_linear_part"] > BMOPFTools.load_config()["solution"]["operability"]["singular_rtol"] * opn["jacobian"]["sigma_max"]
        @test "W.SOL.JACOBIAN_SINGULAR" in _op_codes(opn)
    end

    @testset "time series: the snapshot of t_index" begin
        ts = _op_two_bus()
        ts["time_series"] = Dict{String,Any}("demand" => Dict("values" => [0.5, 1.5]))
        ts["load"]["ld"]["time_series"] = Dict("p_nom" => "demand")
        snap = get_snapshot(ts, 2)
        S = snap["load"]["ld"]["p_nom"][1] + im * snap["load"]["ld"]["q_nom"][1]
        @test real(S) != real(S1)        # the snapshot differs from the base case
        V = _op_two_bus_voltage(V0, Z, S, 1)
        op = check_operability(ts, _op_two_bus_result(V); t_index=2, config=_OP_TIGHT)
        @test op["status"] == "evaluated"
        @test op["residual"]["passed"]
        det_closed = 1 / abs2(Z) - abs2(S) / abs(V)^4
        @test isapprox(op["jacobian"]["sigma_min"] * op["jacobian"]["sigma_max"],
                       det_closed * pu^2; rtol=OP_SIGMA_RTOL)
        # The same voltages are not a solution at t_index = 1.
        @test check_operability(ts, _op_two_bus_result(V); t_index=1)["status"] == "indeterminate"
    end

    @testset "the case and result are not modified" begin
        net = _op_two_bus()
        res = _op_two_bus_result(_op_two_bus_voltage(V0, Z, S1, 1))
        net0 = deepcopy(net); res0 = deepcopy(res)
        check_operability(net, res)
        @test net == net0
        @test res == res0
    end

    @testset "profile_solution: verdict block, never feasibility" begin
        S = 1.0 * S1
        net = _op_two_bus(P=real(S), Q=imag(S))
        res = _op_two_bus_result(_op_two_bus_voltage(V0, Z, S, 1))
        off = profile_solution(net, res).results[:verdict]
        @test !haskey(off, "operability")
        @test !any(r -> r["id"] == "operability", off["checks"])

        cfg = BMOPFTools.load_config()
        cfg["solution"]["operability"]["enabled"] = true
        on = profile_solution(net, res; config=cfg).results[:verdict]
        @test on["operability"]["tier"] == "no_load_connected"
        @test on["status"] == off["status"]
        @test on["feasibility"] == off["feasibility"]
        record = only(r for r in on["checks"] if r["id"] == "operability")
        @test record["category"] == "operability"
        @test record["outcome"] == "passed"
        @test "operability" in on["coverage"]["assessed"]
        @test occursin("operability: no load connected", on["summary"])

        # A result that carries a block (solve_opf(...; operability=true)) is
        # rechecked even with the default configuration.
        carried = merge(res, Dict{String,Any}("operability" => Dict{String,Any}("tier" => "stale")))
        v = profile_solution(net, carried).results[:verdict]
        @test v["operability"]["tier"] == "no_load_connected"

        # At the nose the check fails, and feasibility is unchanged.
        Sn = nose * S1
        netn = _op_two_bus(P=real(Sn), Q=imag(Sn))
        resn = _op_two_bus_result(_op_two_bus_voltage(V0, Z, Sn, 0))
        vn = profile_solution(netn, resn; config=cfg).results[:verdict]
        vn_off = profile_solution(netn, resn).results[:verdict]
        @test vn["operability"]["regular"] === false
        @test only(r for r in vn["checks"] if r["id"] == "operability")["outcome"] == "failed"
        @test vn["status"] == vn_off["status"]
        @test occursin("Jacobian singular", vn["summary"])
        @test occursin("singular", vn["operability"]["summary"]["headline"])

        # The low-voltage root is regular, yet the certificate places it
        # outside the region of the no-load-connected solution: not a pass.
        resl = _op_two_bus_result(_op_two_bus_voltage(V0, Z, S, -1))
        vl = profile_solution(net, resl; config=cfg).results[:verdict]
        @test vl["operability"]["regular"] === true
        @test vl["operability"]["certificate"]["outcome"] == "excludes_candidate"
        low = only(r for r in vl["checks"] if r["id"] == "operability")
        @test low["outcome"] == "failed"
        @test "W.SOL.OPERABILITY_OUTSIDE_CERTIFIED_REGION" in low["finding_codes"]
        @test vl["status"] == profile_solution(net, resl).results[:verdict]["status"]

        # The Markdown report renders the block's own headline.
        io = IOBuffer()
        rep = profile_solution(net, res; config=cfg)
        render_solution(rep, io)
        headline = rep.results[:verdict]["operability"]["summary"]["headline"]
        @test !isempty(headline)
        @test occursin(headline, String(take!(io)))
    end

    @testset "Markdown report: an Operability section, stage by stage" begin
        S = 1.0 * S1
        net = _op_two_bus(P=real(S), Q=imag(S))
        cfg = BMOPFTools.load_config()
        cfg["solution"]["operability"]["enabled"] = true
        markdown(res; config=cfg) = let io = IOBuffer()
            render_solution(profile_solution(net, res; config=config), io); String(take!(io))
        end
        high = _op_two_bus_result(_op_two_bus_voltage(V0, Z, S, 1))

        # Without the check there is no section.
        @test !occursin("## Operability", markdown(high; config=BMOPFTools.load_config()))

        # It follows the verdict and precedes the numbered sections.
        text = markdown(high)
        i_verdict, i_op, i_first = (first(findfirst(h, text)) for h in
            ("## Verdict", "## Operability", "## 1."))
        @test i_verdict < i_op < i_first
        @test occursin("The Operability section below gives the evidence.", text)
        @test occursin("(`no_load_connected`)", text)
        @test occursin("| Residual at the solved point | passed |", text)
        @test occursin("| Jacobian | regular |", text)
        @test occursin("| No-load certificate | contains candidate |", text)
        op = check_operability(net, high)
        @test occursin("smallest singular value $(round(op["jacobian"]["sigma_min"]; sigdigits=3)) per unit", text)
        @test all(x -> occursin("- " * x, text), op["does_not_establish"])
        # Stages with nothing to assess say why.
        @test occursin("Grid strength: not assessed (no IBR).", text)
        @test occursin("Regulation reserve: not assessed (no regulating device).", text)

        # The low-voltage root: regular, but outside the certified region.
        low = markdown(_op_two_bus_result(_op_two_bus_voltage(V0, Z, S, -1)))
        @test occursin("| No-load certificate | excludes candidate |", low)
        @test occursin("(`local_uniqueness`)", low)

        # At the nose the Jacobian is singular.
        Sn = nose * S1
        nose_text = let io = IOBuffer()
            render_solution(profile_solution(_op_two_bus(P=real(Sn), Q=imag(Sn)),
                _op_two_bus_result(_op_two_bus_voltage(V0, Z, Sn, 0)); config=cfg), io)
            String(take!(io))
        end
        @test occursin("| Jacobian | singular", nose_text)

        # Indeterminate blocks render without the stages that did not run.
        bad = markdown(_op_two_bus_result(1.01 * _op_two_bus_voltage(V0, Z, S, 1)))
        @test occursin("did not evaluate the solved point: indeterminate (equations not satisfied)", bad)
        @test occursin("| Residual at the solved point | failed |", bad)
        @test occursin("| Jacobian | not run |", bad)
        missing_v = markdown(_op_result(Dict(("s", "a") => 230.0 + 0im)))
        @test occursin("indeterminate (missing voltages)", missing_v)
        # Not applicable: the reasons are listed, and no closure is claimed.
        infeasible = _op_two_bus_result(_op_two_bus_voltage(V0, Z, S, 1)); infeasible["feasible"] = false
        na = markdown(infeasible)
        @test occursin("did not evaluate the solved point: not applicable", na)
        @test occursin("- infeasible result (result feasible)", na)
        @test !occursin("Closure:", na)
        # The certificate row states its radius as a share of the no-load voltage.
        @test occursin(r"within [0-9.]+ % of the no-load coil voltages", text)
    end

    @testset "execution interface: operability flag and response schema" begin
        S = 1.0 * S1
        net = _op_two_bus(P=real(S), Q=imag(S))
        res = _op_two_bus_result(_op_two_bus_voltage(V0, Z, S, 1))
        response = execute_solution_verification(net, res; operability=true)
        verdict = response["result"]["results"]["verdict"]
        @test verdict["operability"]["status"] == "evaluated"
        @test response["request"]["parameters"]["operability"] === true
        root = pkgdir(BMOPFTools)
        schema = JSONSchema.Schema(JSON3.read(read(
            joinpath(root, "schemas", "execution-response.schema.json"), String)))
        @test JSONSchema.validate(schema, JSON3.read(JSON3.write(response))) === nothing

        # Not applicable and indeterminate blocks validate too.
        res_bad = _op_two_bus_result(1.01 * _op_two_bus_voltage(V0, Z, S, 1))
        bad = execute_solution_verification(net, res_bad; operability=true)
        @test bad["result"]["results"]["verdict"]["operability"]["status"] == "indeterminate"
        @test JSONSchema.validate(schema, JSON3.read(JSON3.write(bad))) === nothing
    end

    @testset "JSON round trip" begin
        op = check_operability(_op_two_bus(), _op_two_bus_result(_op_two_bus_voltage(V0, Z, S1, 1)))
        back = JSON3.read(JSON3.write(op))
        @test back["status"] == "evaluated"
        @test back["jacobian"]["sigma_min"] == op["jacobian"]["sigma_min"]
        @test Set(String(f["code"]) for f in back["findings"]) == _op_codes(op)
    end
end
