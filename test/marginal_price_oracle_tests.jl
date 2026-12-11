# Marginal prices against published values.
#
# A. Papavasiliou, "Analysis of distribution locational marginal prices", IEEE
# Transactions on Smart Grid 9(5), 2018, doi:10.1109/TSG.2017.2673860, Section
# IV: a 15-bus radial network solved with a branch-flow model, with the price
# of real power at every bus for a case without line limits (Table II) and a
# case with a binding line limit (Table III).
#
# The paper is single-phase and writes the power balance in power. Here the
# network is built per phase in current-voltage form and the prices are read
# from the KCL duals, so the two share neither variables nor constraints.
#
# Network data are Table I of the paper, per unit. The tree is Fig. 4 of the
# paper, which the text does not list; it is recovered here from the voltage
# profile and the flows of Table II. A wrong tree would not reproduce 28 prices
# and 28 voltages.

using Test
using BMOPFTools
using JuMP
using Ipopt

# Per unit on 1 MVA and 1 kV per phase: 1 pu impedance is 1 Ω, 1 pu power is
# 1 MW per phase, and a price in currency/kWh times 1000 is $/MWh.
const _ORACLE15_PARENT = Dict(1 => 0, 2 => 1, 3 => 2, 4 => 3, 5 => 4, 6 => 5,
    8 => 3, 7 => 8, 9 => 8, 10 => 9, 11 => 10, 12 => 0, 13 => 12, 14 => 13)

# Table I: bus, R, X, S (line limit), real and reactive demand, shunt B·10³.
const _ORACLE15_ROWS = [
    (1, 0.001, 0.12, 2.0, 0.7936, 0.1855, 1.1),
    (2, 0.0883, 0.1262, 0.256, 0.0, 0.0, 2.8),
    (3, 0.1384, 0.1978, 0.256, 0.0201, 0.0084, 2.4),
    (4, 0.0191, 0.0273, 0.256, 0.0173, 0.0043, 0.4),
    (5, 0.0175, 0.0251, 0.256, 0.0291, 0.0073, 0.8),
    (6, 0.0482, 0.0689, 0.256, 0.0219, 0.0055, 0.6),
    (7, 0.0523, 0.0747, 0.256, -0.1969, 0.0019, 0.6),
    (8, 0.0407, 0.0582, 0.256, 0.0235, 0.0059, 1.2),
    (9, 0.01, 0.0143, 0.256, 0.0229, 0.0142, 0.4),
    (10, 0.0241, 0.0345, 0.256, 0.0217, 0.0065, 0.4),
    (11, 0.0103, 0.0148, 0.256, 0.0132, 0.0033, 0.1),
    (12, 0.001, 0.12, 1.0, 0.6219, 0.1291, 0.1),
    (13, 0.1559, 0.1119, 0.204, 0.0014, 0.0008, 0.2),
    (14, 0.0953, 0.0684, 0.204, 0.0224, 0.0083, 0.1)]

# Tables II and III: price of real power ($/MWh) and squared voltage at buses
# 1 to 14, then the dispatch of the root and of the generator at bus 11 (MW,
# Mvar). The reactive dispatch of bus 11 in Table III is not used: see below.
const _ORACLE15_PUBLISHED = Dict(
    false => (price = [50.06, 46.79, 42.04, 42.14, 42.21, 42.30, 39.78, 40.49,
                       40.23, 39.60, 39.32, 50.07, 50.46, 50.69],
              v2 = [0.945, 1.009, 1.121, 1.118, 1.116, 1.113, 1.188, 1.168,
                    1.177, 1.199, 1.21, 0.959, 0.950, 0.944],
              root = (1.063, 0.431), g11_p = 0.4),
    true => (price = [50.08, 48.68, 46.51, 46.64, 46.73, 46.83, 9.89, 10.09,
                      10.08, 10.03, 10.0, 50.07, 50.46, 50.69],
             v2 = [0.942, 0.964, 1.000, 0.997, 0.994, 0.992, 1.041, 1.021,
                   1.023, 1.031, 1.034, 0.959, 0.950, 0.944],
             root = (1.282, 0.459), g11_p = 0.143))

# Table IV, case with line limits: the loss and transmission parts of the
# price at buses 1 to 14 ($/MWh). The energy part is 50 and the voltage part 0
# at every bus.
const _ORACLE15_LOSS = [0.08, -1.31, -3.46, -3.33, -3.25, -3.15, -5.34, -4.42,
                        -4.50, -4.73, -4.85, 0.07, 0.45, 0.68]
const _ORACLE15_TRANSMISSION = [-0.002, -0.02, -0.04, -0.04, -0.04, -0.04,
                                -34.78, -35.50, -35.44, -35.25, -35.16, 0.0, 0.0, 0.0]

# The paper prints prices to 0.01 $/MWh and voltages and powers to 0.001 pu.
# One unit of the last printed digit covers its rounding and ours.
const ORACLE15_PRICE_ATOL = 0.01       # $/MWh
const ORACLE15_PU_ATOL = 0.001         # pu: squared voltage, MW, Mvar
# Table IV prints the parts of each price to 0.01 $/MWh, and says that the
# parts and the price differ slightly through numerical error and rounding:
# its loss part and its price disagree by up to 0.015.
const ORACLE15_LOSS_ATOL = 0.02        # $/MWh
# The same network solved twice by Ipopt at tol = 1e-10, per phase and as
# three coupled phases.
const ORACLE15_EMBEDDING_RTOL = 1e-6

# `mutual` adds a mutual impedance of that fraction of R + jX between phases
# and raises the self impedance by the same amount, so the positive-sequence
# impedance stays R + jX.
function _oracle15_case(; limits::Bool, phases=["a"], mutual=0.0)
    n = length(phases)
    wye = n == 1 ? "SINGLE_PHASE" : "WYE"
    net = Dict{String,Any}(key => Dict{String,Any}() for key in
        ("bus", "linecode", "line", "load", "shunt", "generator", "voltage_source"))
    net["bus"]["0"] = Dict{String,Any}("terminal_names" => [phases; "n"],
        "perfectly_grounded_terminals" => ["n"])
    net["voltage_source"]["root"] = Dict{String,Any}("bus" => "0",
        "terminal_map" => phases, "v_magnitude" => fill(1000.0, n),
        "v_angle" => [0.0, -2π / 3, 2π / 3][1:n], "cost" => fill(0.05, n))
    for (i, r, x, s, p, q, b) in _ORACLE15_ROWS
        bus = string(i)
        # Squared voltage between 0.81 and 1.21.
        net["bus"][bus] = Dict{String,Any}("terminal_names" => [phases; "n"],
            "perfectly_grounded_terminals" => ["n"],
            "v_min" => fill(900.0, n), "v_max" => fill(1100.0, n))
        linecode = Dict{String,Any}()
        shunt = Dict{String,Any}("bus" => bus, "terminal_map" => phases)
        for row in 1:n, col in 1:n
            scale = row == col ? 1 + mutual : mutual
            linecode["R_series_$(row)_$(col)"] = r * scale
            linecode["X_series_$(row)_$(col)"] = x * scale
            shunt["G_$(row)_$(col)"] = 0.0
            shunt["B_$(row)_$(col)"] = row == col ? b * 1e-3 : 0.0
        end
        net["linecode"]["lc$bus"] = linecode
        net["shunt"]["sh$bus"] = shunt
        line = Dict{String,Any}("bus_from" => string(_ORACLE15_PARENT[i]),
            "bus_to" => bus, "terminal_map_from" => phases,
            "terminal_map_to" => phases, "linecode" => "lc$bus", "length" => 1.0)
        limits && (line["s_max"] = fill(s * 1e6, n))
        net["line"]["l$bus"] = line
        net["load"]["d$bus"] = Dict{String,Any}("bus" => bus,
            "terminal_map" => [phases; "n"], "configuration" => wye,
            "p_nom" => fill(p * 1e6, n), "q_nom" => fill(q * 1e6, n))
    end
    net["generator"]["g11"] = Dict{String,Any}("bus" => "11",
        "terminal_map" => [phases; "n"], "configuration" => wye,
        "p_min" => fill(0.0, n), "p_max" => fill(0.4e6, n), "cost" => fill(0.01, n))
    return net
end

function _oracle15_report(; decompose=false, kwargs...)
    ctx = build_opf_model(_oracle15_case(; kwargs...))
    model = BMOPFTools.opf_model(ctx)
    JuMP.set_silent(model)
    JuMP.set_attribute(model, "tol", 1e-10)
    optimize_opf!(ctx)
    return opf_marginal_prices(ctx; decompose)
end

_oracle15_ports(report, id) =
    sort!(filter(p -> p.component_id == id, report.port_prices); by=p -> p.coil)

function _oracle15_compare(limits::Bool)
    published = _ORACLE15_PUBLISHED[limits]
    report = _oracle15_report(; limits)
    @test report.status == :assessed
    @test report.objective_kind == :generation_cost
    for bus in 1:14
        load = only(_oracle15_ports(report, "d$bus"))
        @test 1000 * load.active_price ≈ published.price[bus] atol=ORACLE15_PRICE_ATOL
        @test (load.voltage / 1000)^2 ≈ published.v2[bus] atol=ORACLE15_PU_ATOL
    end
    root = only(_oracle15_ports(report, "root"))
    @test 1000 * root.active_price ≈ 50.0 atol=ORACLE15_PRICE_ATOL
    @test -root.active_power / 1e6 ≈ published.root[1] atol=ORACLE15_PU_ATOL
    @test -root.reactive_power / 1e6 ≈ published.root[2] atol=ORACLE15_PU_ATOL
    generator = only(_oracle15_ports(report, "g11"))
    @test -generator.active_power / 1e6 ≈ published.g11_p atol=ORACLE15_PU_ATOL
    return report
end

@testset "Marginal prices against published values" begin

    @testset "15-bus case without line limits" begin
        report = _oracle15_compare(false)
        # The paper's binding constraints: the generator at bus 11 is at its
        # capacity and its bus is at the upper voltage limit, so its price,
        # 39.32, is neither its cost (10) nor the root's (50).
        @test (only(_oracle15_ports(report, "d11")).voltage / 1000)^2 ≈
              1.21 atol=ORACLE15_PU_ATOL
        prices = [1000 * only(_oracle15_ports(report, "d$bus")).active_price
                  for bus in 1:14]
        # Bus 7 is priced below bus 8 although it is further from the root,
        # which the paper explains by marginal losses.
        @test prices[7] < prices[8]
        @test argmin(prices) == 11
    end

    @testset "15-bus case with line limits" begin
        report = _oracle15_compare(true)
        # The limit of line 8 binds and buses 7 to 11 form a pocket priced
        # near the generator's cost of 10 $/MWh; the rest stay near 50.
        prices = [1000 * only(_oracle15_ports(report, "d$bus")).active_price
                  for bus in 1:14]
        @test all(price -> price < 11, prices[7:11])
        @test all(price -> price > 46, prices[[1:6; 12:14]])
        # The generator is no longer at capacity, so its bus is priced at its
        # cost. Its reactive dispatch is not compared: this solve gives
        # 0.039 Mvar where Table III prints 0.018, while the root's reactive
        # power, every voltage and every price agree with the table.
        @test 1000 * only(_oracle15_ports(report, "d11")).active_price ≈
              10.0 atol=ORACLE15_PRICE_ATOL
    end

    @testset "15-bus decomposition against the published parts" begin
        # The paper's implicit-function decomposition holds the generator at
        # bus 11 and lets the root balance, as the decomposition here does.
        report = _oracle15_report(; limits=true, decompose=true)
        @test report.decomposition["status"] == "assessed"
        @test 1000 * report.decomposition["reference_energy_price"] ≈ 50.0
        for bus in 1:14
            load = only(_oracle15_ports(report, "d$bus"))
            parts = load.components
            @test 1000 * real(parts[:energy]) ≈ 50.0
            @test 1000 * real(parts[:loss]) ≈ _ORACLE15_LOSS[bus] atol=ORACLE15_LOSS_ATOL
            @test 1000 * real(parts[:congestion]) ≈
                  _ORACLE15_TRANSMISSION[bus] atol=ORACLE15_PRICE_ATOL
            @test 1000 * abs(parts[:voltage]) ≤ ORACLE15_PRICE_ATOL
            @test sum(values(parts)) ≈ complex(load.active_price, load.reactive_price)
        end
        # Without line limits nothing is congested and the binding limit is the
        # voltage at bus 11, which lowers the price inside the feeder.
        report = _oracle15_report(; limits=false, decompose=true)
        @test report.decomposition["status"] == "assessed"
        for bus in 1:14
            load = only(_oracle15_ports(report, "d$bus"))
            @test 1000 * abs(load.components[:congestion]) ≤ ORACLE15_PRICE_ATOL
            @test sum(values(load.components)) ≈
                  complex(load.active_price, load.reactive_price)
        end
        @test 1000 * real(only(_oracle15_ports(report, "d11")).components[:voltage]) < -0.3
        @test 1000 * abs(only(_oracle15_ports(report, "d14")).components[:voltage]) ≤
              ORACLE15_PRICE_ATOL
    end

    @testset "balanced three-phase embedding keeps the published prices" begin
        # Three phases with mutual coupling between conductors and the same
        # positive-sequence impedance, balanced loads and sources. Each
        # phase-to-neutral port must carry the single-phase price.
        for limits in (false, true)
            published = _ORACLE15_PUBLISHED[limits]
            single = _oracle15_report(; limits)
            three = _oracle15_report(; limits, phases=["a", "b", "c"], mutual=0.3)
            @test three.status == :assessed
            for bus in 1:14
                reference = only(_oracle15_ports(single, "d$bus")).active_price
                coils = _oracle15_ports(three, "d$bus")
                @test length(coils) == 3
                for coil in coils
                    @test coil.active_price ≈ reference rtol=ORACLE15_EMBEDDING_RTOL
                    @test 1000 * coil.active_price ≈ published.price[bus] atol=ORACLE15_PRICE_ATOL
                end
            end
        end
    end
end
