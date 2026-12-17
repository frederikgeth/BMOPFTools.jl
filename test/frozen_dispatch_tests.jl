# Tests for the frozen-dispatch equilibrium seam (`frozen_dispatch_equilibrium`,
# `equilibrium_residual`, `equilibrium_jacobian`).
#
# Evidence used:
#   * closed form: a source, one line and a constant-power load. The load
#     voltage solves |V|⁴ + (2(RP + XQ) − V0²)|V|² + |Z|²|S|² = 0 and
#     V = (|V|² + conj(Z)·S)/V0, and the determinant of the real Jacobian of
#     F(V) = (V − V0)/Z + conj(S)/conj(V) is 1/|Z|² − |S|²/|V|⁴ (positive on the
#     high-voltage root, negative on the low one, zero at the nose, where the
#     two roots meet at |V|² = |Z||S|);
#   * identity: the residual equals `ybus_linearized` of the
#     `dispatch_as_loads` network, assembled by a separate code path;
#   * consistency: the analytic Jacobian against central differences of the
#     residual, on a four-wire network with every load law and connection.
#
# The OPF-backed check (the residual vanishes at a solved OPF point) is in
# frozen_dispatch_opf_tests.jl.

using LinearAlgebra, SparseArrays
import JSON3
using BMOPFTools: FrozenDispatchEquilibrium, frozen_dispatch_equilibrium,
    frozen_dispatch_scope, equilibrium_voltages, equilibrium_residual, equilibrium_jacobian

# Central differences with step h·max(1, |V|) have truncation error of order
# h² relative and rounding error of order eps/h; h = 1e-5 puts both near
# 1e-10, so 1e-6 leaves a wide margin and still catches a wrong derivative,
# which is off by order one.
const FD_STEP_REL = 1e-5
const FD_JACOBIAN_RTOL = 1e-6

# At the nose the Jacobian is singular in exact arithmetic; its computed
# entries carry rounding of order eps relative, so the smallest singular value
# is that small against the largest. Away from the nose the ratio is of order
# 0.1 on this case.
const NOSE_SINGULAR_RATIO = 1e-9

# Residual at an exact solution, against the size of the terms it sums
# (|Y|·|V| plus the device current): only rounding separates them.
_fd_scale(eq, V) = abs.(eq.Y) * abs.(V)

function _fd_two_bus(; V0=230.0, R=0.5, X=0.3, P=10_000.0, Q=4_000.0)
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

# Closed-form load voltage of the two-bus case for load S, on the root `branch`
# (+1 high, −1 low, 0 the nose, where the discriminant is zero).
function _fd_two_bus_voltage(V0, Z, S, branch)
    c = real(Z) * real(S) + imag(Z) * imag(S)
    disc = branch == 0 ? 0.0 : (V0^2 - 2c)^2 - 4 * abs2(Z) * abs2(S)
    m2 = ((V0^2 - 2c) + branch * sqrt(disc)) / 2
    (m2 + conj(Z) * S) / V0
end

# Four-wire feeder: a grounded source bus, a coupled four-conductor line to a
# bus whose neutral floats, and on that bus a ZIP wye load, a constant-current
# delta load, two single-phase exponential loads (non-integer exponents), a
# constant-impedance load, a pinned wye generator and a pinned single-phase IBR.
function _fd_four_wire()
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
                "p_nom" => [1200.0], "q_nom" => [400.0], "gamma_p" => [0.8], "gamma_q" => [1.6]),
            "exp_bc" => Dict{String,Any}("bus" => "m", "terminal_map" => ["b", "c"],
                "configuration" => "SINGLE_PHASE", "model" => "exponential", "v_nom" => [400.0],
                "p_nom" => [900.0], "q_nom" => [200.0], "gamma_p" => [1.3], "gamma_q" => [2.4]),
            "z" => Dict{String,Any}("bus" => "m", "terminal_map" => ["c", "n"],
                "configuration" => "WYE", "model" => "constant_impedance", "v_nom" => [230.0],
                "p_nom" => [700.0], "q_nom" => [100.0])),
        "generator" => Dict{String,Any}("g" => Dict{String,Any}("bus" => "m",
            "terminal_map" => ["a", "b", "c", "n"], "configuration" => "WYE",
            "p_min" => [1500.0, 1000.0, 1200.0], "p_max" => [1500.0, 1000.0, 1200.0],
            "q_min" => [200.0, -100.0, 0.0], "q_max" => [200.0, -100.0, 0.0])),
        "ibr" => Dict{String,Any}("pv" => Dict{String,Any}("bus" => "m",
            "terminal_map" => ["b", "n"], "topology" => "SINGLE_PHASE",
            "p_min" => [800.0], "p_max" => [800.0], "q_min" => [-150.0], "q_max" => [-150.0])),
    )
end

# A plausible operating point of the four-wire feeder: sagged, unbalanced
# phase voltages and a displaced neutral at bus m.
function _fd_four_wire_point(eq)
    v = Dict(("m", "a") => 221.0 * cis(-0.03), ("m", "b") => 224.0 * cis(-2pi / 3 - 0.02),
             ("m", "c") => 219.0 * cis(2pi / 3 - 0.04), ("m", "n") => 2.1 + 1.3im)
    equilibrium_voltages(eq, v)
end

function _fd_central_jacobian(eq, V)
    m = length(eq.free)
    Jfd = zeros(2m, 2m)
    for (k, i) in enumerate(eq.free), (col, dir) in ((k, 1.0 + 0im), (k + m, 1.0im))
        h = FD_STEP_REL * max(1.0, abs(V[i]))
        Vp = copy(V); Vp[i] += h * dir
        Vm = copy(V); Vm[i] -= h * dir
        dF = (equilibrium_residual(eq, Vp) - equilibrium_residual(eq, Vm)) / (2h)
        Jfd[1:m, col] = real.(dF); Jfd[m+1:end, col] = imag.(dF)
    end
    Jfd
end

@testset "frozen-dispatch equilibrium" begin

    @testset "two-bus closed form: residual vanishes on both roots" begin
        V0 = 230.0; Z = 0.5 + 0.3im; S = 10_000.0 + 4_000.0im
        eq = frozen_dispatch_equilibrium(_fd_two_bus())
        @test eq isa FrozenDispatchEquilibrium
        @test eq.nodes[eq.free] == [("l", "a")]
        @test eq.nodes[eq.fixed] == [("s", "a")]
        @test eq.fixed_voltage == [V0 + 0im]
        for branch in (1, -1)
            V = equilibrium_voltages(eq, Dict(("l", "a") => _fd_two_bus_voltage(V0, Z, S, branch)))
            F = equilibrium_residual(eq, V)
            scale = _fd_scale(eq, V)[eq.free] .+ abs(S) / abs(V[eq.free[1]])
            @test all(abs.(F) .<= RTOL_IDENTITY .* scale)
        end
    end

    @testset "two-bus closed form: Jacobian determinant, sign and nose" begin
        V0 = 230.0; Z = 0.5 + 0.3im; S0 = 10_000.0 + 4_000.0im
        eq0 = frozen_dispatch_equilibrium(_fd_two_bus())
        for branch in (1, -1)
            V = equilibrium_voltages(eq0, Dict(("l", "a") => _fd_two_bus_voltage(V0, Z, S0, branch)))
            J = Matrix(equilibrium_jacobian(eq0, V))
            expected = 1 / abs2(Z) - abs2(S0) / abs(V[eq0.free[1]])^4
            @test isapprox(det(J), expected; rtol=RTOL_IDENTITY)
            @test sign(det(J)) == branch        # high root regular and positive
        end
        # Nose: λ* = V0² / (2(RP + XQ + |Z||S0|)).
        c = real(Z) * real(S0) + imag(Z) * imag(S0)
        λ = V0^2 / (2 * (c + abs(Z) * abs(S0)))
        S = λ * S0
        eq = frozen_dispatch_equilibrium(_fd_two_bus(P=real(S), Q=imag(S)))
        Vn = _fd_two_bus_voltage(V0, Z, S, 0)
        @test isapprox(abs2(Vn), abs(Z) * abs(S); rtol=RTOL_IDENTITY)   # double root
        V = equilibrium_voltages(eq, Dict(("l", "a") => Vn))
        σ = svdvals(Matrix(equilibrium_jacobian(eq, V)))
        @test σ[end] / σ[1] <= NOSE_SINGULAR_RATIO
        @test all(abs.(equilibrium_residual(eq, V)) .<= RTOL_IDENTITY .* (_fd_scale(eq, V)[eq.free] .+ abs(S) / abs(Vn)))
    end

    @testset "residual equals ybus_linearized of the dispatch-as-loads network" begin
        net = _fd_four_wire()
        eq = frozen_dispatch_equilibrium(net)
        lin = ybus_linearized(dispatch_as_loads(net))
        @test lin.nodes == eq.nodes
        V = _fd_four_wire_point(eq)
        F = equilibrium_residual(eq, V)
        G = (lin.Y * V - lin.i_comp(V))[eq.free]
        scale = (abs.(lin.Y) * abs.(V) + abs.(lin.i_comp(V)))[eq.free]
        @test all(abs.(F - G) .<= RTOL_IDENTITY .* scale)
        @test sort(eq.provenance["injections_as_loads"]) == ["g", "pv"]
        @test eq.provenance["closure"] == "frozen_dispatch"
    end

    @testset "analytic Jacobian matches central differences (every load law)" begin
        eq = frozen_dispatch_equilibrium(_fd_four_wire())
        @test length(eq.free) == 4            # a, b, c and the floating neutral of m
        V = _fd_four_wire_point(eq)
        J = equilibrium_jacobian(eq, V)
        @test J isa SparseMatrixCSC{Float64,Int}
        @test size(J) == (8, 8)
        Jfd = _fd_central_jacobian(eq, V)
        @test norm(Matrix(J) - Jfd) <= FD_JACOBIAN_RTOL * norm(Jfd)
    end

    @testset "fixed rows: source references and the source-bus neutral" begin
        net = _fd_four_wire()
        # Unground the source neutral: the OPF fixes the declared bus neutral
        # of a voltage-source bus to 0 V, so it must be a fixed row here.
        delete!(net["bus"]["s"], "perfectly_grounded_terminals")
        net["bus"]["s"]["neutral_terminal"] = "n"
        eq = frozen_dispatch_equilibrium(net)
        fixed = Dict(zip(eq.nodes[eq.fixed], eq.fixed_voltage))
        @test fixed[("s", "a")] == 230.0 * cis(0.0)
        @test fixed[("s", "b")] == 230.0 * cis(-2pi / 3)
        @test fixed[("s", "n")] == 0.0im
        @test !(eq.index[("s", "n")] in eq.free)
    end

    @testset "a generator on the source bus is dropped, not injected" begin
        net = _fd_two_bus()
        net["generator"] = Dict{String,Any}("g" => Dict{String,Any}("bus" => "s",
            "terminal_map" => ["a", "n"], "configuration" => "WYE",
            "p_min" => [100.0], "p_max" => [100.0], "q_min" => [0.0], "q_max" => [0.0]))
        eq = frozen_dispatch_equilibrium(net)
        @test eq.provenance["dropped_on_source_bus"] == ["g"]
        @test isempty(eq.provenance["injections_as_loads"])
        @test length(eq.components) == 1
    end

    @testset "equilibrium_voltages reads results and fills fixed rows" begin
        eq = frozen_dispatch_equilibrium(_fd_two_bus())
        result = Dict{String,Any}("bus" => Dict{String,Any}(
            "l" => Dict{String,Any}("a" => Dict{String,Any}("vr" => 220.0, "vi" => -3.0))))
        V = equilibrium_voltages(eq, result)
        @test V[eq.index[("l", "a")]] == 220.0 - 3.0im
        @test V[eq.index[("s", "a")]] == 230.0 + 0im      # from the source
        empty = equilibrium_voltages(eq, Dict{String,Any}("bus" => Dict{String,Any}()))
        @test isnan(empty[eq.index[("l", "a")]])
        @test all(isnan, equilibrium_residual(eq, empty))
        @test_throws DimensionMismatch equilibrium_residual(eq, ComplexF64[1.0])
        @test_throws DimensionMismatch equilibrium_jacobian(eq, ComplexF64[1.0])
    end

    @testset "zero coil voltage gives NaN, not a silent zero" begin
        eq = frozen_dispatch_equilibrium(_fd_two_bus())
        V = equilibrium_voltages(eq, Dict(("l", "a") => 0.0im))
        @test all(isnan, equilibrium_residual(eq, V))
        @test any(isnan, nonzeros(equilibrium_jacobian(eq, V)))
    end

    @testset "scope: out-of-scope cases are named, and the builder refuses them" begin
        reasons(net) = Set(r["reason"] for r in frozen_dispatch_scope(net))
        @test isempty(frozen_dispatch_scope(_fd_four_wire()))

        net = _fd_two_bus(); delete!(net, "voltage_source")
        @test "no_voltage_reference" in reasons(net)
        @test_throws ArgumentError frozen_dispatch_equilibrium(net)

        net = _fd_two_bus()
        net["dc_bus"] = Dict{String,Any}("d1" => Dict{String,Any}())
        @test "dc_network_not_modeled" in reasons(net)

        net = _fd_four_wire()
        net["generator"]["g"]["p_max"] = [2000.0, 1000.0, 1200.0]
        r = frozen_dispatch_scope(net)
        @test any(x -> x["reason"] == "missing_dispatch" && x["id"] == "g", r)
        err = try frozen_dispatch_equilibrium(net); nothing catch e; e end
        @test err isa ArgumentError && occursin("missing_dispatch", err.msg)

        net = _fd_two_bus(); net["voltage_source"]["vs"]["configuration"] = "DELTA"
        @test "unsupported_voltage_source" in reasons(net)

        net = _fd_two_bus(); net["voltage_source"]["vs"]["v_angle"] = Float64[]
        @test "unsupported_voltage_source" in reasons(net)

        ts = _fd_two_bus()
        ts["time_series"] = Dict{String,Any}("demand" => Dict("values" => [0.5, 1.5]))
        ts["load"]["ld"]["time_series"] = Dict("p_nom" => "demand")
        @test is_timeseries(ts)
        @test_throws ArgumentError frozen_dispatch_equilibrium(ts)
    end

    @testset "scope with a result: infeasible and custom formulations" begin
        net = _fd_two_bus()
        r = frozen_dispatch_scope(net, Dict{String,Any}("feasible" => false))
        @test any(x -> x["reason"] == "infeasible_result", r)
        @test_throws ArgumentError frozen_dispatch_equilibrium(net, Dict{String,Any}("feasible" => false))
        r = frozen_dispatch_scope(net, Dict{String,Any}(
            "custom_injection" => Dict{String,Any}("x" => Dict{String,Any}())))
        @test any(x -> x["reason"] == "custom_formulation", r)
    end

    @testset "scope: a zero-leakage transformer needs an ideal coupling" begin
        net = parse_bmopf(joinpath(@__DIR__, "data", "ideal_transformer_shunts.json"))
        r = frozen_dispatch_scope(net)
        @test any(x -> x["reason"] == "transformer_needs_ideal_coupling", r)
    end

    @testset "scope reasons and provenance serialize to JSON" begin
        net = _fd_two_bus(); delete!(net, "voltage_source")
        r = frozen_dispatch_scope(net)
        back = JSON3.read(JSON3.write(r))
        @test [String(x["reason"]) for x in back] == [x["reason"] for x in r]
        eq = frozen_dispatch_equilibrium(_fd_four_wire())
        back = JSON3.read(JSON3.write(eq.provenance))
        @test String(back["closure"]) == "frozen_dispatch"
        @test sort(String.(back["injections_as_loads"])) == ["g", "pv"]
    end
end
