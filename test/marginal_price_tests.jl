# Marginal prices of power read from the KCL duals (`opf_marginal_prices`).
#
# The price of power across a terminal pair is conj((μ_a − μ_b)/(U_a − U_b)),
# with μ the complex KCL dual. The tests pin that against an analytic case, an
# independently formulated JuMP model, the engine's own device power rows, and
# one coarse central difference, and exercise every applicability gate.

using Test
using BMOPFTools
using JuMP
using Ipopt
using JSON3
using LinearAlgebra

const _PRICE_SOURCE_COST = 0.30

# Tolerances. Prices are per kWh and of order 0.3 here.
# Two reads of one port in one solve: only rounding separates them.
const PRICE_RTOL_SAME_SOLVE = 1e-10
# The engine against an analytic value or an independent model, both solved by
# Ipopt at tol = 1e-10; the per-unit solve agrees to about 2e-7.
const PRICE_RTOL_SOLVE = 1e-6
const PRICE_ATOL = 1e-7            # per kWh or per kvarh, for a price near zero
# KCL duals between unit modes; a dual carries the solver error of both solves.
const PRICE_RTOL_UNIT_MODE = 1e-5
const PRICE_ATOL_DUAL = 1e-9       # objective units per hour per ampere
# A power at its limit: Ipopt relaxes bounds by 1e-8 in working units, which is
# about 0.01 W on a 1 MVA base.
const PRICE_RTOL_BOUND = 1e-4
# One central difference of two solves; a sign or unit check, not a precision one.
const PRICE_RTOL_DIFFERENCE = 1e-3

# `exact_bounds` turns off Ipopt's bound relaxation, which otherwise lets every
# bound move by 1e-8 in working units (0.01 W on a 1 MVA base).
function _price_solve(net; per_unit=true, exact_bounds=false, kwargs...)
    ctx = build_opf_model(net; per_unit, kwargs...)
    model = BMOPFTools.opf_model(ctx)
    JuMP.set_silent(model)
    JuMP.set_attribute(model, "tol", 1e-10)
    exact_bounds && JuMP.set_attribute(model, "bound_relax_factor", 0.0)
    optimize_opf!(ctx)
    return ctx
end

_price_port(report, kind, id, coil=1) = only(filter(
    p -> p.component_type == kind && p.component_id == id && p.coil == coil,
    report.port_prices))

_price_codes(report) = Set(f.code for f in report.findings)

function _price_two_bus(; vs=1000.0, resistance=0.5, p0=100_000.0, extra="")
    parse_bmopf("""
    {"bus":{
        "sourcebus":{"terminal_names":["1","n"],
                     "perfectly_grounded_terminals":["n"]},
        "bus1":{"terminal_names":["1","n"],
                "perfectly_grounded_terminals":["n"]$extra}},
     "voltage_source":{"vs":{"bus":"sourcebus","terminal_map":["1"],
         "v_magnitude":[$vs],"v_angle":[0.0],"cost":[$_PRICE_SOURCE_COST]}},
     "linecode":{"lc":{"R_series_1_1":$resistance}},
     "line":{"l1":{"bus_from":"sourcebus","bus_to":"bus1",
         "terminal_map_from":["1"],"terminal_map_to":["1"],
         "linecode":"lc","length":1.0}},
     "load":{"ld1":{"bus":"bus1","terminal_map":["1","n"],
         "configuration":"SINGLE_PHASE","p_nom":[$p0],"q_nom":[0.0]}}}
    """; from_string=true)
end

# A load across a 12 V port: two voltage sources at the source cost hold the
# terminals at 230 V and 218 V, with no line between them and the load.
_price_small_port() = parse_bmopf("""
    {"bus":{"b":{"terminal_names":["a","c"]}},
     "voltage_source":{"vs":{"bus":"b","terminal_map":["a","c"],
         "v_magnitude":[230.0,218.0],"v_angle":[0.0,0.0],
         "cost":[$_PRICE_SOURCE_COST,$_PRICE_SOURCE_COST]}},
     "load":{"ld":{"bus":"b","terminal_map":["a","c"],
         "configuration":"SINGLE_PHASE","p_nom":[120.0],"q_nom":[0.0]}}}
    """; from_string=true)

# One lossless bus: a generator at 0.10 per kWh up to 1 kW, and a voltage
# source at the source cost that cannot absorb power.
_price_kink(load) = parse_bmopf("""
    {"bus":{"b":{"terminal_names":["1","n"],
                 "perfectly_grounded_terminals":["n"]}},
     "voltage_source":{"vs":{"bus":"b","terminal_map":["1"],
         "v_magnitude":[230.0],"v_angle":[0.0],
         "cost":[$_PRICE_SOURCE_COST],"p_min":[0.0]}},
     "generator":{"g":{"bus":"b","terminal_map":["1","n"],
         "configuration":"SINGLE_PHASE","p_min":[0.0],"p_max":[1000.0],
         "q_min":[-1000.0],"q_max":[1000.0],"cost":[0.10]}},
     "load":{"ld":{"bus":"b","terminal_map":["1","n"],
         "configuration":"SINGLE_PHASE","p_nom":[$load],"q_nom":[0.0]}}}
    """; from_string=true)

# Four-wire feeder with a floating neutral at the load bus: phase-to-neutral
# loads on a, b and c, a phase-to-phase load on a-b, and a generator on c-n.
function _price_four_wire(; p_ab=3000.0, v_min=nothing)
    linecode = Dict{String,Any}()
    for i in 1:4, j in 1:4
        linecode["R_series_$(i)_$(j)"] = i == j ? 0.25 : 0.05
        linecode["X_series_$(i)_$(j)"] = i == j ? 0.10 : 0.04
    end
    single(tm, p, q) = Dict{String,Any}("bus" => "b2", "terminal_map" => tm,
        "configuration" => "SINGLE_PHASE", "p_nom" => [p], "q_nom" => [q])
    load_bus = Dict{String,Any}("terminal_names" => ["a", "b", "c", "n"])
    v_min === nothing || (load_bus["v_min"] = fill(v_min, 3))
    return Dict{String,Any}(
        "bus" => Dict{String,Any}(
            "src" => Dict{String,Any}("terminal_names" => ["a", "b", "c", "n"]),
            "b2" => load_bus),
        "voltage_source" => Dict{String,Any}("vs" => Dict{String,Any}(
            "bus" => "src", "terminal_map" => ["a", "b", "c"],
            "v_magnitude" => [230.0, 230.0, 230.0],
            "v_angle" => [0.0, -2π / 3, 2π / 3],
            "cost" => fill(_PRICE_SOURCE_COST, 3))),
        "linecode" => Dict{String,Any}("lc" => linecode),
        "line" => Dict{String,Any}("l1" => Dict{String,Any}(
            "bus_from" => "src", "bus_to" => "b2",
            "terminal_map_from" => ["a", "b", "c", "n"],
            "terminal_map_to" => ["a", "b", "c", "n"],
            "linecode" => "lc", "length" => 1.0)),
        "load" => Dict{String,Any}(
            "an" => single(["a", "n"], 6000.0, 1500.0),
            "bn" => single(["b", "n"], 2000.0, 500.0),
            "ab" => single(["a", "b"], p_ab, 1000.0),
            "cn" => single(["c", "n"], 1000.0, 0.0)),
        "generator" => Dict{String,Any}("der" => Dict{String,Any}(
            "bus" => "b2", "terminal_map" => ["c", "n"],
            "configuration" => "SINGLE_PHASE",
            "p_min" => [0.0], "p_max" => [2000.0],
            "q_min" => [-2000.0], "q_max" => [2000.0], "cost" => [0.20])))
end

# The same case written directly in JuMP, with explicit power rows for every
# port. It shares no code with the engine; the dual of a power row is the port
# price by definition.
function _price_four_wire_reference()
    zs, zm = 0.25 + 0.10im, 0.05 + 0.04im
    Y = inv([i == j ? zs : zm for i in 1:4, j in 1:4])
    V1 = [230.0 + 0im, 230cis(-2π / 3), 230cis(2π / 3), 0.0 + 0im]
    ports = [(1, 4, 6000.0, 1500.0), (2, 4, 2000.0, 500.0),
             (1, 2, 3000.0, 1000.0), (3, 4, 1000.0, 0.0), (2, 3, 0.0, 0.0)]
    m = Model(Ipopt.Optimizer)
    set_silent(m); set_attribute(m, "tol", 1e-10)
    @variable(m, vr[k = 1:4], start = real(V1[k]))
    @variable(m, vi[k = 1:4], start = imag(V1[k]))
    @variable(m, ir[1:5]); @variable(m, ii[1:5])
    @variable(m, gr); @variable(m, gi)
    @variable(m, 0 <= pg <= 2000); @variable(m, -2000 <= qg <= 2000)
    Yr, Yi = real(Y), imag(Y)
    lr = [sum(Yr[k, j] * (real(V1[j]) - vr[j]) - Yi[k, j] * (imag(V1[j]) - vi[j])
              for j in 1:4) for k in 1:4]
    li = [sum(Yr[k, j] * (imag(V1[j]) - vi[j]) + Yi[k, j] * (real(V1[j]) - vr[j])
              for j in 1:4) for k in 1:4]
    A(k, f, t) = (k == f) - (k == t)
    @constraint(m, [k = 1:4], lr[k] - sum(A(k, p[1], p[2]) * ir[d]
        for (d, p) in enumerate(ports)) + A(k, 3, 4) * gr == 0)
    @constraint(m, [k = 1:4], li[k] - sum(A(k, p[1], p[2]) * ii[d]
        for (d, p) in enumerate(ports)) + A(k, 3, 4) * gi == 0)
    ur(f, t) = vr[f] - vr[t]; ui(f, t) = vi[f] - vi[t]
    @constraint(m, prow[d = 1:5], ur(ports[d][1], ports[d][2]) * ir[d] +
        ui(ports[d][1], ports[d][2]) * ii[d] == ports[d][3])
    @constraint(m, qrow[d = 1:5], ui(ports[d][1], ports[d][2]) * ir[d] -
        ur(ports[d][1], ports[d][2]) * ii[d] == ports[d][4])
    @constraint(m, ur(3, 4) * gr + ui(3, 4) * gi - pg == 0)
    @constraint(m, ui(3, 4) * gr - ur(3, 4) * gi - qg == 0)
    source_power = sum(real(V1[k]) * lr[k] + imag(V1[k]) * li[k] for k in 1:4)
    @objective(m, Min, (_PRICE_SOURCE_COST * source_power + 0.20 * pg) / 1000)
    optimize!(m)
    @assert termination_status(m) == MOI.LOCALLY_SOLVED
    names = ["an", "bn", "ab", "cn", "bc"]
    return Dict(names[d] => 1000 .* (dual(prow[d]), dual(qrow[d])) for d in 1:5),
           objective_value(m)
end

# A converter at the AC source holds `v0` on a DC bus; a DC branch of
# resistance `resistance` feeds a DC load `p`.
function _price_dc_feeder(v0, resistance, p)
    return parse_bmopf("""
    {"bus":{"ac":{"terminal_names":["a","n"],
        "perfectly_grounded_terminals":["n"]}},
     "voltage_source":{"grid":{"bus":"ac","terminal_map":["a","n"],
        "v_magnitude":[230.0,0.0],"v_angle":[0.0,0.0],
        "cost":[$_PRICE_SOURCE_COST]}},
     "ibr":{"vsc":{"bus":"ac","terminal_map":["a","n"],
        "topology":"SINGLE_PHASE","prime_mover":"GENERIC",
        "s_max":[100000.0],"dc_bus":"dcA","dc_terminal_map":["p","m"],
        "dc_control":"V","dc_v_set":$v0}},
     "dc_bus":{
        "dcA":{"terminal_names":["p","m"],
               "pole":{"p":"POSITIVE","m":"METALLIC_RETURN"},
               "v_dc_min":[600.0,0.0],"v_dc_max":[900.0,0.0]},
        "dcB":{"terminal_names":["p","m"],
               "pole":{"p":"POSITIVE","m":"METALLIC_RETURN"},
               "v_dc_min":[600.0,0.0],"v_dc_max":[900.0,0.0]}},
     "dc_grounding":{"gA":{"dc_bus":"dcA","terminal":"m","r":0.0},
                     "gB":{"dc_bus":"dcB","terminal":"m","r":0.0}},
     "dc_branch":{"line":{"dc_bus_from":"dcA","dc_bus_to":"dcB",
        "terminal_map_from":["p"],"terminal_map_to":["p"],"r":[$resistance]}},
     "dc_load":{"dl":{"dc_bus":"dcB","terminal_map":["p","m"],"p":$p}}}
    """; from_string=true)
end

# An IBR on a Volt-var curve with its active power fixed by equal bounds: both
# of its powers are determined by equations of the model.
_price_volt_var_net() = parse_bmopf("""
    {"bus":{
        "src":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"],
               "v_min":[200.0],"v_max":[280.0]},
        "b1": {"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"],
               "v_min":[200.0],"v_max":[280.0]}},
     "voltage_source":{"vs":{"bus":"src","terminal_map":["1"],
         "v_magnitude":[258.0],"v_angle":[0.0],"cost":[$_PRICE_SOURCE_COST]}},
     "linecode":{"lc":{"R_series_1_1":0.02}},
     "line":{"l1":{"bus_from":"src","bus_to":"b1",
         "terminal_map_from":["1"],"terminal_map_to":["1"],
         "linecode":"lc","length":1.0}},
     "load":{"ld":{"bus":"b1","terminal_map":["1","n"],
         "configuration":"SINGLE_PHASE","p_nom":[200.0],"q_nom":[0.0]}},
     "control_profile":{"vv":{"volt_var":{
         "voltage_reference":"PN_PER_PHASE",
         "breakpoints":[207.0,220.0,240.0,258.0],"q_limits":[-0.60,0.44],
         "q_unit":"VA_FRACTION","q_ref":"VAR_MAX"}}},
     "ibr":{"pv1":{"bus":"b1","terminal_map":["1","n"],
         "topology":"SINGLE_PHASE","prime_mover":"PV",
         "s_max":[3000.0],"p_max":[0.0],"p_min":[0.0],
         "control_profile":"vv","cost":[0.1]}}}
    """; from_string=true)

# Two voltage zones joined by a transformer, with a source in each.
function _price_two_zone_net(lv_cost)
    parse_bmopf("""
    {"bus":{
        "hv":{"terminal_names":["a","n"],"perfectly_grounded_terminals":["n"]},
        "lv":{"terminal_names":["x","n"],"perfectly_grounded_terminals":["n"]},
        "loadbus":{"terminal_names":["x","n"],
                   "perfectly_grounded_terminals":["n"]}},
     "voltage_source":{
        "source":{"bus":"hv","terminal_map":["a"],
            "v_magnitude":[2400.0],"v_angle":[0.0],"cost":[0.2]},
        "local":{"bus":"loadbus","terminal_map":["x"],
            "v_magnitude":[238.0],"v_angle":[0.0],"cost":[$lv_cost],
            "p_min":[0.0],"p_max":[4000.0]}},
     "transformer":{"single_phase":{"tx":{"bus_from":"hv","bus_to":"lv",
         "terminal_map_from":["a","n"],"terminal_map_to":["x","n"],
         "v_nom_from":2400.0,"v_nom_to":240.0,"s_rating":50000.0,
         "r_series_from":1.0,"x_series_from":2.0,
         "r_series_to":0.01,"x_series_to":0.02}}},
     "linecode":{"lc":{"R_series_1_1":0.02,"X_series_1_1":0.01}},
     "line":{"line":{"bus_from":"lv","bus_to":"loadbus",
         "terminal_map_from":["x"],"terminal_map_to":["x"],
         "linecode":"lc","length":1.0}},
     "load":{"load":{"bus":"lv","terminal_map":["x","n"],
         "configuration":"SINGLE_PHASE","p_nom":[10000.0],"q_nom":[3000.0]}}}
    """; from_string=true)
end

@testset "Marginal prices" begin

    @testset "analytic two-bus price, SI and per-unit" begin
        # V² − Vs·V + R·P = 0 and P_source = Vs·(Vs − V)/R, so
        # dP_source/dP = Vs/(2V − Vs).
        vs, resistance, p0 = 1000.0, 0.5, 100_000.0
        v = (vs + sqrt(vs^2 - 4resistance * p0)) / 2
        expected = _PRICE_SOURCE_COST * vs / (2v - vs)
        for per_unit in (false, true)
            ctx = _price_solve(_price_two_bus(; vs, resistance, p0); per_unit)
            report = opf_marginal_prices(ctx)
            @test report.status == :assessed
            @test report.objective_kind == :generation_cost
            load = _price_port(report, :load, "ld1")
            @test load.active_price ≈ expected rtol=PRICE_RTOL_SOLVE
            @test load.reactive_price ≈ 0.0 atol=PRICE_ATOL
            @test load.active_power ≈ p0 rtol=PRICE_RTOL_SOLVE
            @test load.voltage ≈ v rtol=PRICE_RTOL_SOLVE
            # The source is the marginal unit: its port price is its cost.
            source = _price_port(report, :voltage_source, "vs")
            @test source.active_price ≈ _PRICE_SOURCE_COST rtol=PRICE_RTOL_SOLVE
            @test source.active_power < 0
            # The dual of the KCL row is the cost of withdrawing current.
            @test real(report.node_duals[("bus1", "1")]) ≈
                  expected * v / 1000 rtol=PRICE_RTOL_SOLVE
            @test report.self_checks["max_grounded_terminal_dual"] ≤ 1e-12
            # Payments exceed revenues by the marginal loss rent.
            @test report.settlement["surplus"] ≈
                  report.settlement["payments"] - report.settlement["revenues"]
            @test report.settlement["surplus"] > 0
        end
    end

    @testset "four-wire feeder against an independent formulation" begin
        reference, reference_objective = _price_four_wire_reference()
        reports = map((false, true)) do per_unit
            ctx = _price_solve(_price_four_wire(); per_unit)
            # Ipopt relaxes bounds by 1e-8 in working units, which moves the
            # per-unit solve by about 0.01 W on a 1 MVA base.
            @test JuMP.objective_value(BMOPFTools.opf_model(ctx)) ≈
                  reference_objective rtol=PRICE_RTOL_SOLVE
            opf_marginal_prices(ctx; ports=[("b2", "b", "c"),
                ("b2", "a", nothing), ("b2", "n", nothing)])
        end
        for report in reports
            @test report.status == :assessed
            for id in ("an", "bn", "ab", "cn")
                port = _price_port(report, :load, id)
                @test port.active_price ≈ reference[id][1] rtol=PRICE_RTOL_SOLVE
                @test port.reactive_price ≈ reference[id][2] atol=PRICE_ATOL
                # The engine's own power row agrees with the KCL-dual price.
                @test port.row_mismatch ≤ 1e-9
            end
            probe = _price_port(report, :probe, "b2:b-c")
            @test probe.active_price ≈ reference["bc"][1] rtol=PRICE_RTOL_SOLVE
            @test probe.reactive_price ≈ reference["bc"][2] atol=PRICE_ATOL
            @test probe.active_power == 0.0
            @test report.self_checks["n_row_checks"] == 4

            # A generator and a load on the same port see the same price.
            @test _price_port(report, :generator, "der").active_price ≈
                  _price_port(report, :load, "cn").active_price rtol=PRICE_RTOL_SAME_SOLVE
            @test _price_port(report, :generator, "der").active_power ≈ -2000 rtol=PRICE_RTOL_BOUND
            for coil in 1:3
                @test _price_port(report, :voltage_source, "vs", coil).active_price ≈
                      _PRICE_SOURCE_COST rtol=PRICE_RTOL_SOLVE
            end

            # Phases differ, and phase-to-phase is not phase-to-neutral.
            an = _price_port(report, :load, "an").active_price
            bn = _price_port(report, :load, "bn").active_price
            ab = _price_port(report, :load, "ab").active_price
            @test an > ab > bn > _PRICE_SOURCE_COST
            # Neutral shift: phase to neutral is not phase to earth.
            earth = _price_port(report, :probe, "b2:a-earth")
            @test earth.status == :assessed
            @test abs(earth.active_price - an) > 5e-3

            # The floating neutral sits a few volts from earth: no price.
            neutral = _price_port(report, :probe, "b2:n-earth")
            @test neutral.status == :indeterminate
            @test neutral.active_price === nothing
            @test neutral.voltage < 10
            @test "W.PRICE.PORT_VOLTAGE_TOO_SMALL" in _price_codes(report)
            @test report.self_checks["n_indeterminate_ports"] == 1
        end
        # Unit mode does not change a price.
        for (si, pu) in zip(reports[1].port_prices, reports[2].port_prices)
            si.status == :assessed || continue
            @test si.active_price ≈ pu.active_price rtol=PRICE_RTOL_SOLVE
            @test si.reactive_price ≈ pu.reactive_price atol=PRICE_ATOL
        end
        for (key, mu) in reports[1].node_duals
            @test mu ≈ reports[2].node_duals[key] rtol=PRICE_RTOL_UNIT_MODE atol=PRICE_ATOL_DUAL
        end
    end

    @testset "one central difference pins sign and unit end to end" begin
        h = 1.0
        cost(p_ab) = JuMP.objective_value(BMOPFTools.opf_model(
            _price_solve(_price_four_wire(; p_ab))))
        difference = 1000 * (cost(3000.0 + h) - cost(3000.0 - h)) / 2h
        report = opf_marginal_prices(_price_solve(_price_four_wire()))
        @test _price_port(report, :load, "ab").active_price ≈ difference rtol=PRICE_RTOL_DIFFERENCE
    end

    @testset "wye, delta and IBR coils are priced" begin
        net = _price_four_wire()
        net["load"]["wye"] = Dict{String,Any}("bus" => "b2",
            "terminal_map" => ["a", "b", "c", "n"], "configuration" => "WYE",
            "p_nom" => [500.0, 400.0, 300.0], "q_nom" => [50.0, 40.0, 30.0])
        net["load"]["delta"] = Dict{String,Any}("bus" => "b2",
            "terminal_map" => ["a", "b", "c"], "configuration" => "DELTA",
            "p_nom" => [600.0, 500.0, 400.0], "q_nom" => [60.0, 50.0, 40.0])
        net["ibr"] = Dict{String,Any}("pv" => Dict{String,Any}("bus" => "b2",
            "terminal_map" => ["b", "n"], "topology" => "SINGLE_PHASE",
            "prime_mover" => "PV", "s_max" => [1500.0], "p_min" => [0.0],
            "p_max" => [1000.0], "q_min" => [-500.0], "q_max" => [500.0],
            "cost" => [0.0]))
        report = opf_marginal_prices(_price_solve(net))
        @test report.status == :assessed
        @test report.self_checks["n_row_checks"] == 10
        @test report.self_checks["max_row_mismatch"] ≤ 1e-9
        @test count(p -> p.component_id == "delta", report.port_prices) == 3
        @test count(p -> p.component_id == "wye", report.port_prices) == 3
        # A wye coil on a-n and the single-phase a-n load share a port.
        @test _price_port(report, :load, "wye", 1).active_price ≈
              _price_port(report, :load, "an").active_price rtol=PRICE_RTOL_SAME_SOLVE
        delta = [_price_port(report, :load, "delta", k) for k in 1:3]
        @test Set((p.terminal_from, p.terminal_to) for p in delta) ==
              Set((("a", "b"), ("b", "c"), ("c", "a")))
        @test _price_port(report, :load, "delta", findfirst(
                  p -> (p.terminal_from, p.terminal_to) == ("a", "b"), delta)).active_price ≈
              _price_port(report, :load, "ab").active_price rtol=PRICE_RTOL_SAME_SOLVE
        pv = _price_port(report, :ibr, "pv")
        @test pv.active_price ≈ _price_port(report, :load, "bn").active_price rtol=PRICE_RTOL_SAME_SOLVE
        @test pv.active_power ≈ -1000 rtol=PRICE_RTOL_BOUND
    end

    @testset "nominal-demand price of a voltage-dependent load" begin
        # A constant-impedance load of nominal power p0 at Vn is a conductance
        # G = p0/Vn². On a resistive feeder V = Vs/(1 + R·G) and the source
        # delivers Vs²·G/(1 + R·G), whose derivative with respect to p0 is
        # (V/Vn)². The price of nominal demand is the source cost times that.
        vs, resistance, p0, vn = 1000.0, 0.5, 100_000.0, 1000.0
        v = vs / (1 + resistance * p0 / vn^2)
        expected = _PRICE_SOURCE_COST * (v / vn)^2
        for per_unit in (false, true)
            net = _price_two_bus(; vs, resistance, p0)
            merge!(net["load"]["ld1"], Dict{String,Any}(
                "model" => "constant_impedance", "v_nom" => [vn]))
            report = opf_marginal_prices(_price_solve(net; per_unit))
            @test report.status == :assessed
            load = _price_port(report, :load, "ld1")
            @test load.voltage ≈ v rtol=PRICE_RTOL_SOLVE
            @test load.active_power ≈ p0 * (v / vn)^2 rtol=PRICE_RTOL_SOLVE
            @test load.nominal_active_price ≈ expected rtol=PRICE_RTOL_SOLVE
            # The delivered-power price is that of a constant-power probe on
            # the same port, and it is not the nominal-demand price.
            @test load.active_price ≈ load.nominal_active_price * (vn / v)^2 rtol=PRICE_RTOL_SAME_SOLVE
            @test load.row_mismatch === nothing
        end
        # For a constant-power load the two prices are the same number.
        report = opf_marginal_prices(_price_solve(_price_two_bus()))
        load = _price_port(report, :load, "ld1")
        @test load.nominal_active_price == load.active_price
        @test load.nominal_reactive_price == load.reactive_price
        @test _price_port(report, :voltage_source, "vs").nominal_active_price === nothing

        # One central difference on the nominal demand of a ZIP load.
        zip_net(p) = begin
            net = _price_two_bus(; vs, resistance, p0=p)
            merge!(net["load"]["ld1"], Dict{String,Any}("model" => "zip",
                "v_nom" => [vn], "q_nom" => [20_000.0],
                "alpha_z" => [0.3], "alpha_i" => [0.3], "alpha_p" => [0.4],
                "beta_z" => [0.5], "beta_i" => [0.2], "beta_p" => [0.3]))
            net
        end
        h = 10.0
        cost(p) = JuMP.objective_value(BMOPFTools.opf_model(_price_solve(zip_net(p))))
        difference = 1000 * (cost(p0 + h) - cost(p0 - h)) / 2h
        load = _price_port(opf_marginal_prices(_price_solve(zip_net(p0))), :load, "ld1")
        @test load.nominal_active_price ≈ difference rtol=PRICE_RTOL_DIFFERENCE
        @test load.nominal_active_price < load.active_price
    end

    @testset "DC network ports" begin
        # A converter at the AC source holds 800 V on a DC bus; a DC branch of
        # resistance R feeds a DC load P. V² − V0·V + R·P = 0, the converter is
        # lossless and sits at the source, so the price at the DC load is the
        # source cost times V0/(2V − V0).
        v0, resistance, p = 800.0, 2.0, 20_000.0
        v = (v0 + sqrt(v0^2 - 4resistance * p)) / 2
        expected = _PRICE_SOURCE_COST * v0 / (2v - v0)
        net = _price_dc_feeder(v0, resistance, p)
        for per_unit in (false, true)
            report = opf_marginal_prices(_price_solve(net; per_unit))
            @test report.status == :assessed
            load = _price_port(report, :dc_load, "dl")
            @test load.bus == "dcB"
            @test load.voltage ≈ v rtol=PRICE_RTOL_SOLVE
            @test load.active_power ≈ p rtol=PRICE_RTOL_SOLVE
            @test load.active_price ≈ expected rtol=PRICE_RTOL_SOLVE
            @test load.reactive_price === nothing
            @test load.nominal_active_price == load.active_price
            # The DC load's own power row agrees with the KCL-dual price.
            @test load.row_mismatch ≤ 1e-9
            # The converter draws from the DC bus it regulates at the AC price.
            converter = _price_port(report, :dc_converter, "vsc")
            @test converter.active_price ≈ _PRICE_SOURCE_COST rtol=PRICE_RTOL_SOLVE
            @test converter.active_power ≈ -(p + resistance * (p / v)^2) rtol=PRICE_RTOL_SOLVE
            @test _price_port(report, :ibr, "vsc").active_price ≈
                  _PRICE_SOURCE_COST rtol=PRICE_RTOL_SOLVE
            @test report.dc_node_duals[("dcB", "p")] ≈ expected * v / 1000 rtol=PRICE_RTOL_SOLVE
            @test report.self_checks["n_row_checks"] == 1
        end
        prices = solve_opf(net; marginal_prices=true)["marginal_prices"]
        @test prices["dc_node_dual"]["dcB"]["p"] ≈ expected * v / 1000 rtol=PRICE_RTOL_SOLVE
        dc = only(filter(port -> port["component_type"] == "dc_load", prices["port"]))
        @test dc["reactive_price"] === nothing
    end

    @testset "decomposition into energy, loss and limit parts" begin
        # Four-wire feeder with a binding phase-to-neutral voltage limit.
        net = _price_four_wire()
        net["bus"]["b2"]["vpn_min"] = [219.0, 200.0, 200.0]
        ctx = _price_solve(net)
        plain = opf_marginal_prices(ctx)
        @test plain.decomposition["status"] == "not_requested"
        @test all(port -> isempty(port.components), plain.port_prices)

        report = opf_marginal_prices(ctx; decompose=true)
        @test report.status == :assessed
        @test report.decomposition["status"] == "assessed"
        @test 1000 * report.decomposition["reference_energy_price"] ≈
              1000 * _PRICE_SOURCE_COST
        @test report.decomposition["sum_mismatch"] ≤ 1e-9
        # The parts sum to the price, for the active and the reactive price.
        for port in report.port_prices
            port.status == :assessed || continue
            @test Set(keys(port.components)) == Set((:energy, :loss, :demand,
                  :voltage, :congestion, :device, :other))
            # Every load here is constant power, so no demand responds.
            @test abs(port.components[:demand]) ≤ PRICE_ATOL
            @test sum(values(port.components)) ≈
                  complex(port.active_price, port.reactive_price) atol=PRICE_ATOL
            @test real(port.components[:energy]) ≈ _PRICE_SOURCE_COST
            @test abs(port.components[:congestion]) ≤ PRICE_ATOL
        end
        # The limit on a-n raises the price of ports that load phase a, and
        # leaves the ideal source alone.
        an = _price_port(report, :load, "an")
        @test real(an.components[:voltage]) > 0.05
        @test real(an.components[:loss]) > 0
        @test abs(_price_port(report, :voltage_source, "vs").components[:voltage]) ≤ PRICE_ATOL
        @test abs(_price_port(report, :voltage_source, "vs").components[:loss]) ≤ PRICE_ATOL

        # Independent route to the energy and loss parts. Fix the generator at
        # the dispatch found above and drop the voltage limit: what is left is
        # a power flow with a cost, at the same operating point, whose price is
        # the source cost times the response of the source with the dispatch
        # held. That is the definition of the energy and loss parts.
        der = _price_port(report, :generator, "der")
        held = _price_four_wire()
        merge!(held["generator"]["der"], Dict{String,Any}(
            "p_min" => [-der.active_power], "p_max" => [-der.active_power],
            "q_min" => [-der.reactive_power], "q_max" => [-der.reactive_power]))
        reference = opf_marginal_prices(_price_solve(held))
        for id in ("an", "bn", "ab", "cn")
            parts = _price_port(report, :load, id).components
            expected = _price_port(reference, :load, id)
            @test parts[:energy] + parts[:loss] ≈
                  complex(expected.active_price, expected.reactive_price) rtol=PRICE_RTOL_UNIT_MODE
        end

        # Unit mode does not change a part.
        si = opf_marginal_prices(_price_solve(net; per_unit=false); decompose=true)
        for (a, b) in zip(report.port_prices, si.port_prices)
            a.status == :assessed || continue
            for name in keys(a.components)
                @test a.components[name] ≈ b.components[name] rtol=PRICE_RTOL_UNIT_MODE atol=PRICE_ATOL
            end
        end

        # The one-call form writes the parts to the result dictionary.
        result = solve_opf(net; marginal_prices=:decomposed,
                           solver_options=("tol" => 1e-10,))
        prices = result["marginal_prices"]
        @test prices["decomposition"]["status"] == "assessed"
        port = only(filter(p -> p["component_id"] == "an", prices["port"]))
        @test port["components"]["voltage"]["active"] ≈
              real(an.components[:voltage]) rtol=PRICE_RTOL_UNIT_MODE
        @test JSON3.read(JSON3.write(prices), Dict{String,Any})["port"][1]["components"] isa AbstractDict
        @test_throws ArgumentError solve_opf(net; marginal_prices=:parts)

        # A generator whose active power is fixed by equal bounds: that power
        # is already determined by an equation, so only its reactive power is
        # held, and the decomposition still closes.
        fixed = _price_four_wire()
        merge!(fixed["generator"]["der"], Dict{String,Any}(
            "p_min" => [1500.0], "p_max" => [1500.0]))
        report = opf_marginal_prices(_price_solve(fixed); decompose=true)
        @test report.decomposition["status"] == "assessed"
        @test report.decomposition["n_hold_candidates"] == 2
        @test report.decomposition["n_hold_rows"] == 1
        port = _price_port(report, :load, "an")
        @test sum(values(port.components)) ≈
              complex(port.active_price, port.reactive_price) atol=PRICE_ATOL

        # A maximization is priced but not decomposed. The objective is the
        # negative cost, so a withdrawal lowers it: the price is negative.
        ctx = build_opf_model(_price_two_bus(); add_objective=false)
        model = BMOPFTools.opf_model(ctx)
        JuMP.set_silent(model)
        JuMP.@objective(model, Max, -BMOPFTools.generation_cost(ctx))
        optimize_opf!(ctx)
        report = opf_marginal_prices(ctx; decompose=true)
        @test report.decomposition["status"] == "indeterminate"
        @test "W.PRICE.DECOMPOSITION_INDETERMINATE" in _price_codes(report)
        @test _price_port(report, :load, "ld1").active_price < -_PRICE_SOURCE_COST
        @test isempty(_price_port(report, :load, "ld1").components)
    end

    @testset "decomposition: loss and demand response are separate parts" begin
        # A resistive feeder with a constant-impedance load G. A constant-power
        # withdrawal at the load bus lowers the voltage, which raises the line
        # loss and lowers what the impedance draws by the same amount. The
        # source's response is the withdrawal alone, so the price is the
        # tariff, while the marginal loss is 2(Vs − V)/(V(1 + R·G)).
        vs, resistance, p0, vn = 1000.0, 0.5, 100_000.0, 1000.0
        conductance = p0 / vn^2
        v = vs / (1 + resistance * conductance)
        marginal_loss = 2 * (vs - v) / (v * (1 + resistance * conductance))
        net = _price_two_bus(; vs, resistance, p0)
        merge!(net["load"]["ld1"], Dict{String,Any}(
            "model" => "constant_impedance", "v_nom" => [vn]))
        for per_unit in (false, true)
            report = opf_marginal_prices(_price_solve(net; per_unit);
                decompose=true, ports=[("bus1", "1", "n")])
            @test report.decomposition["status"] == "assessed"
            for port in (_price_port(report, :load, "ld1"),
                         _price_port(report, :probe, "bus1:1-n"))
                @test port.active_price ≈ _PRICE_SOURCE_COST rtol=PRICE_RTOL_SOLVE
                parts = port.components
                @test real(parts[:energy]) ≈ _PRICE_SOURCE_COST
                @test real(parts[:loss]) ≈ _PRICE_SOURCE_COST * marginal_loss rtol=PRICE_RTOL_SOLVE
                @test real(parts[:demand]) ≈ -_PRICE_SOURCE_COST * marginal_loss rtol=PRICE_RTOL_SOLVE
                @test marginal_loss > 0.09
            end
        end
    end

    @testset "decomposition: the energy split needs a closed inventory" begin
        # A standalone shunt conductance in place of the load. The package's
        # loss total does not count what a shunt draws, so the line loss rises
        # by 95 W per kW withdrawn and the shunt draws 95 W less.
        vs, resistance, conductance = 1000.0, 0.5, 0.1
        v = vs / (1 + resistance * conductance)
        marginal_loss = 2 * (vs - v) / (v * (1 + resistance * conductance))
        net = _price_two_bus(; vs, resistance, p0=0.0)
        net["shunt"] = Dict{String,Any}("sh" => Dict{String,Any}("bus" => "bus1",
            "terminal_map" => ["1"], "G_1_1" => conductance, "B_1_1" => 0.0))
        for per_unit in (false, true)
            ctx = _price_solve(net; per_unit)
            report = opf_marginal_prices(ctx; decompose=true,
                                         ports=[("bus1", "1", "n")])
            @test report.decomposition["energy_split"]
            parts = _price_port(report, :probe, "bus1:1-n").components
            @test real(parts[:energy]) ≈ _PRICE_SOURCE_COST rtol=PRICE_RTOL_SOLVE
            @test real(parts[:loss]) ≈ _PRICE_SOURCE_COST * marginal_loss rtol=PRICE_RTOL_SOLVE
            @test real(parts[:demand]) ≈ -_PRICE_SOURCE_COST * marginal_loss rtol=PRICE_RTOL_SOLVE
        end

        # A consumption at a terminal near earth. Independent 230 V and 12 V
        # source terminals at one tariff feed a two-wire line of 0.2 Ω per
        # wire; a 1 S conductance from the second receiving terminal to earth
        # holds it at 12/(1 + 0.2) = 10 V. A current I withdrawn through the
        # 220 V port between the receiving terminals raises the second terminal
        # by I/6, so per ampere the 12 V source supplies 10 W less, the second
        # wire loses 2·0.2·10·5/6 = 10/3 W less and the conductance draws 10/3 W
        # more, out of 220 W delivered.
        loss_share = -_PRICE_SOURCE_COST * (10 / 3) / 220
        function low_terminal_net(native)
            net = parse_bmopf("""
            {"bus":{
              "src":{"terminal_names":["1","2","n"],"perfectly_grounded_terminals":["n"]},
              "b":{"terminal_names":["1","2","n"],"perfectly_grounded_terminals":["n"]}},
             "voltage_source":{"vs":{"bus":"src","terminal_map":["1","2"],
                 "v_magnitude":[230.0,12.0],"v_angle":[0.0,0.0],
                 "cost":[$_PRICE_SOURCE_COST,$_PRICE_SOURCE_COST]}},
             "linecode":{"lc":{"R_series_1_1":0.2,"R_series_2_2":0.2}},
             "line":{"l":{"bus_from":"src","bus_to":"b","terminal_map_from":["1","2"],
                 "terminal_map_to":["1","2"],"linecode":"lc","length":1.0}}}
            """; from_string=true)
            native && (net["shunt"] = Dict{String,Any}("sh" => Dict{String,Any}(
                "bus" => "b", "terminal_map" => ["2"], "G_1_1" => 1.0,
                "B_1_1" => 0.0)))
            return net
        end
        # As a native shunt the inventory lists the consumption: the split is
        # made, with the terminal at 10 V checked like any other.
        for per_unit in (false, true)
            report = opf_marginal_prices(_price_solve(low_terminal_net(true); per_unit);
                decompose=true, ports=[("b", "1", "2")])
            @test report.decomposition["energy_split"]
            port = _price_port(report, :probe, "b:1-2")
            @test port.voltage ≈ 220.0 rtol=PRICE_RTOL_SOLVE
            @test port.active_price ≈ _PRICE_SOURCE_COST rtol=PRICE_RTOL_SOLVE
            @test real(port.components[:energy]) ≈ _PRICE_SOURCE_COST rtol=PRICE_RTOL_SOLVE
            @test real(port.components[:loss]) ≈ loss_share rtol=PRICE_RTOL_SOLVE
            @test real(port.components[:demand]) ≈ -loss_share rtol=PRICE_RTOL_SOLVE
        end
        # The same conductance through `add_terminal_injection!`, in SI units so
        # that 1 S is 1 in working units. The inventory does not list it, so the
        # objective part is left whole instead of passing it off as energy.
        ctx = build_opf_model(low_terminal_net(false); per_unit=false)
        vr = opf_object(ctx, OpfModelKey(:variable, :vr, ("b", "2")))
        vi = opf_object(ctx, OpfModelKey(:variable, :vi, ("b", "2")))
        add_terminal_injection!(ctx, "b", "2", -1.0 * vr, -1.0 * vi)
        JuMP.set_silent(BMOPFTools.opf_model(ctx))
        JuMP.set_attribute(BMOPFTools.opf_model(ctx), "tol", 1e-10)
        optimize_opf!(ctx)
        report = opf_marginal_prices(ctx; decompose=true, ports=[("b", "1", "2")])
        @test report.decomposition["status"] == "assessed"
        @test !report.decomposition["energy_split"]
        @test report.decomposition["reference_energy_price"] === nothing
        port = _price_port(report, :probe, "b:1-2")
        @test port.active_price ≈ _PRICE_SOURCE_COST rtol=PRICE_RTOL_SOLVE
        @test real(port.components[:objective]) ≈ _PRICE_SOURCE_COST rtol=PRICE_RTOL_SOLVE
        @test !haskey(port.components, :energy)
        @test !haskey(port.components, :loss)

        # A lossless DC feeder whose voltage-controlling converter has a cost.
        # Its active power is fixed by the DC voltage control, not held, so it
        # moves with a DC withdrawal and its cost enters the price. No loss
        # exists to explain the difference from the tariff, and none is named.
        net = _price_dc_feeder(800.0, 0.0, 20_000.0)
        net["ibr"]["vsc"]["cost"] = [0.10]
        for per_unit in (false, true)
            report = opf_marginal_prices(_price_solve(net; per_unit); decompose=true)
            @test report.decomposition["status"] == "assessed"
            @test !report.decomposition["energy_split"]
            @test report.decomposition["inventory_mismatch"] > 0.05
            load = _price_port(report, :dc_load, "dl")
            @test load.active_price ≈ _PRICE_SOURCE_COST - 0.10 rtol=PRICE_RTOL_SOLVE
            @test real(load.components[:objective]) ≈ load.active_price rtol=PRICE_RTOL_SOLVE
            @test !haskey(load.components, :loss)
            @test !haskey(load.components, :energy)
        end

        # Zero tariffs: the split is assessed and every documented key is there.
        net = _price_two_bus()
        net["voltage_source"]["vs"]["cost"] = [0.0]
        report = opf_marginal_prices(_price_solve(net); decompose=true)
        @test report.decomposition["status"] == "assessed"
        @test report.decomposition["reference_energy_price"] == 0.0
        parts = _price_port(report, :load, "ld1").components
        @test Set(keys(parts)) == Set((:energy, :loss, :demand, :voltage,
                                       :congestion, :device, :other))
        @test all(part -> abs(part) ≤ PRICE_ATOL, values(parts))
    end

    @testset "decomposition: the energy tariff is that of the solved objective" begin
        # A staged caller minimizes twice the registered cost. The objective is
        # then not the generation cost, and no energy tariff is assigned.
        ctx = build_opf_model(_price_two_bus(); add_objective=false)
        model = BMOPFTools.opf_model(ctx)
        JuMP.set_silent(model)
        JuMP.set_attribute(model, "tol", 1e-10)
        JuMP.@objective(model, Min, 2 * BMOPFTools.generation_cost(ctx))
        optimize_opf!(ctx)
        report = opf_marginal_prices(ctx; decompose=true)
        @test report.objective_kind == :custom
        @test "I.PRICE.OBJECTIVE_NOT_PURE_COST" in _price_codes(report)
        @test report.decomposition["status"] == "assessed"
        @test report.decomposition["reference_energy_price"] === nothing
        load = _price_port(report, :load, "ld1")
        @test haskey(load.components, :objective)
        @test !haskey(load.components, :energy)
        @test real(load.components[:objective]) ≈ load.active_price rtol=PRICE_RTOL_SOLVE
        plain = opf_marginal_prices(_price_solve(_price_two_bus()))
        @test plain.objective_kind == :generation_cost
        @test load.active_price ≈ 2 * _price_port(plain, :load, "ld1").active_price rtol=PRICE_RTOL_SOLVE

        # Tariffs are compared in physical units. Under zone-local scaling the
        # two sources store different working costs for one tariff, and equal
        # working costs for two different tariffs.
        zone = OpfScaling(name=:two_zone,
            voltage_bases=Dict("hv" => 2400.0, "lv" => 240.0, "loadbus" => 240.0),
            power_bases=Dict("hv" => 1.0e6, "lv" => 25.0e3, "loadbus" => 25.0e3))
        for (lv_cost, shared) in ((0.2, true), (0.2 * 1.0e6 / 25.0e3, false))
            for scaling in (OpfScaling(:si), zone)
                ctx = build_opf_model(_price_two_zone_net(lv_cost);
                                      scaling_policy=scaling)
                model = BMOPFTools.opf_model(ctx)
                JuMP.set_silent(model)
                optimize_opf!(ctx)
                report = opf_marginal_prices(ctx; decompose=true)
                @test report.decomposition["status"] == "assessed"
                load = _price_port(report, :load, "load")
                if shared
                    @test report.decomposition["reference_energy_price"] ≈ 0.2
                    @test real(load.components[:energy]) ≈ 0.2
                else
                    @test report.decomposition["reference_energy_price"] === nothing
                    @test haskey(load.components, :objective)
                end
            end
        end
    end

    @testset "decomposition: the response must be unique" begin
        # An auxiliary variable that no equation determines and nothing holds.
        # At z = 0 its objective gradient vanishes, so every adjoint residual
        # is small; the rank of the system is what shows the gap.
        ctx = build_opf_model(_price_two_bus(); add_objective=false)
        model = BMOPFTools.opf_model(ctx)
        JuMP.set_silent(model)
        z = JuMP.@variable(model, base_name="auxiliary")
        JuMP.@objective(model, Min, BMOPFTools.generation_cost(ctx) + z^2)
        optimize_opf!(ctx)
        report = opf_marginal_prices(ctx; decompose=true)
        @test report.decomposition["status"] == "indeterminate"
        @test occursin("not unique", report.decomposition["reason"])
        @test "W.PRICE.DECOMPOSITION_INDETERMINATE" in _price_codes(report)
        @test isempty(_price_port(report, :load, "ld1").components)
        @test _price_port(report, :load, "ld1").active_price > _PRICE_SOURCE_COST

        # The same variable fixed by an equation written in small numbers is
        # determined, in SI and in per unit: the system is scaled before its
        # rank is taken.
        for per_unit in (false, true)
            ctx = build_opf_model(_price_two_bus(); add_objective=false, per_unit)
            model = BMOPFTools.opf_model(ctx)
            JuMP.set_silent(model)
            z = JuMP.@variable(model, base_name="auxiliary")
            JuMP.@constraint(model, 1e-11 * z == 0)
            JuMP.@objective(model, Min, BMOPFTools.generation_cost(ctx) + z^2)
            optimize_opf!(ctx)
            report = opf_marginal_prices(ctx; decompose=true)
            @test report.decomposition["status"] == "assessed"
            @test report.decomposition["rank"] == report.decomposition["n_variables"]
        end
    end

    @testset "decomposition: an inverter current limit is a device limit" begin
        net = _price_four_wire()
        net["ibr"] = Dict{String,Any}("pv" => Dict{String,Any}("bus" => "b2",
            "terminal_map" => ["b", "n"], "topology" => "SINGLE_PHASE",
            "prime_mover" => "PV", "s_max" => [3000.0], "p_min" => [0.0],
            "p_max" => [2500.0], "q_min" => [-1500.0], "q_max" => [1500.0],
            "i_max" => [6.0, 6.0], "cost" => [0.0]))
        report = opf_marginal_prices(_price_solve(net); decompose=true)
        @test report.decomposition["status"] == "assessed"
        pv = _price_port(report, :ibr, "pv")
        # The cap binds: the inverter injects less than its power limit.
        @test hypot(pv.active_power, pv.reactive_power) / pv.voltage ≈ 6.0 rtol=PRICE_RTOL_BOUND
        @test -pv.active_power < 2400
        # Its power is held, but its current still moves with the voltage, so
        # the cap prices the ports near it, as a device limit.
        bn = _price_port(report, :load, "bn")
        @test abs(bn.components[:device]) > 1e-5
        @test abs(bn.components[:congestion]) ≤ PRICE_ATOL
        @test sum(values(bn.components)) ≈
              complex(bn.active_price, bn.reactive_price) atol=PRICE_ATOL
    end

    @testset "decomposition: DC network, held DC source, free tap, control law" begin
        # Converter-fed DC feeder: the DC load price is energy plus DC loss.
        v0, resistance, p = 800.0, 2.0, 20_000.0
        v = (v0 + sqrt(v0^2 - 4resistance * p)) / 2
        for per_unit in (false, true)
            report = opf_marginal_prices(_price_solve(
                _price_dc_feeder(v0, resistance, p); per_unit); decompose=true)
            @test report.decomposition["status"] == "assessed"
            @test report.decomposition["price_status"] == "assessed"
            load = _price_port(report, :dc_load, "dl")
            @test real(load.components[:energy]) ≈ _PRICE_SOURCE_COST
            @test real(load.components[:loss]) ≈
                  _PRICE_SOURCE_COST * (v0 / (2v - v0) - 1) rtol=PRICE_RTOL_UNIT_MODE
            @test abs(load.components[:demand]) ≤ PRICE_ATOL
            @test real(sum(values(load.components))) ≈ load.active_price rtol=PRICE_RTOL_SOLVE
            # Settlement is what the load pays and the external source earns;
            # the two sides of the converter are inside the network.
            source = _price_port(report, :voltage_source, "grid")
            @test report.settlement["payments"] ≈ load.active_price * p / 1000 rtol=PRICE_RTOL_SOLVE
            @test report.settlement["revenues"] ≈
                  -source.active_price * source.active_power / 1000 rtol=PRICE_RTOL_SOLVE
            @test report.settlement["surplus"] > 0
            @test abs(report.settlement["converter_net"]) ≤ PRICE_ATOL
        end

        # A DC source at its limit is held like a generator.
        net = _price_dc_feeder(v0, resistance, p)
        net["dc_source"] = Dict{String,Any}("ds" => Dict{String,Any}(
            "dc_bus" => "dcB", "terminal_map" => ["p", "m"],
            "p_min" => 0.0, "p_max" => 5000.0))
        report = opf_marginal_prices(_price_solve(net); decompose=true)
        @test report.decomposition["status"] == "assessed"
        @test _price_port(report, :dc_source, "ds").active_power ≈ -5000 rtol=PRICE_RTOL_BOUND
        load = _price_port(report, :dc_load, "dl")
        @test real(sum(values(load.components))) ≈ load.active_price rtol=PRICE_RTOL_SOLVE

        # A free transformer tap is held at its position.
        tap_net = parse_bmopf("""
        {"bus":{
            "hv":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]},
            "lv":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"],
                  "v_min":[225.0],"v_max":[250.0]}},
         "voltage_source":{"src":{"bus":"hv","terminal_map":["1"],
             "v_magnitude":[11000.0],"v_angle":[0.0],"cost":[$_PRICE_SOURCE_COST]}},
         "load":{"ld":{"bus":"lv","terminal_map":["1","n"],
             "configuration":"SINGLE_PHASE","p_nom":[5000.0],"q_nom":[0.0]}},
         "transformer":{"single_phase":{"t1":{
             "bus_from":"hv","bus_to":"lv",
             "terminal_map_from":["1","n"],"terminal_map_to":["1","n"],
             "v_nom_from":11000.0,"v_nom_to":240.0,"s_rating":50000.0,
             "r_series_to":0.05,"x_series_to":0.1,
             "tap":1.0,"tap_min":0.9,"tap_max":1.1}}}}
        """; from_string=true)
        report = opf_marginal_prices(_price_solve(tap_net); decompose=true)
        @test report.decomposition["status"] == "assessed"
        @test report.decomposition["n_hold_rows"] == 1
        @test isempty(report.decomposition["dropped_holds"])
        load = _price_port(report, :load, "ld")
        @test real(sum(values(load.components))) ≈ load.active_price rtol=PRICE_RTOL_SOLVE

        # Volt-var with fixed active power: both candidates are dropped, and
        # the report says which.
        report = opf_marginal_prices(_price_solve(_price_volt_var_net());
                                     decompose=true)
        @test report.decomposition["status"] == "assessed"
        @test report.decomposition["n_hold_rows"] == 0
        @test Set(report.decomposition["dropped_holds"]) ==
              Set(["ibr/pv1/1/P", "ibr/pv1/1/Q"])
        load = _price_port(report, :load, "ld")
        @test real(sum(values(load.components))) ≈ load.active_price rtol=PRICE_RTOL_SOLVE
    end

    @testset "settlement completeness" begin
        # Two sources hold terminals a and c at 230 V and 218 V, both at the
        # source cost, and a 120 W load sits across the 12 V port between them.
        # The supply is lossless, so the load pays 0.30 × 0.120 per hour and
        # the sources earn the same: the surplus is zero.
        net = _price_small_port()
        expected = _PRICE_SOURCE_COST * 120.0 / 1000
        ctx = _price_solve(net)

        # Negative: 12 V is below the default cutoff of 0.1 × 230 V, so the
        # load has no price and its payment is missing from the totals.
        report = opf_marginal_prices(ctx)
        @test _price_port(report, :load, "ld").status == :indeterminate
        @test report.settlement["status"] == "incomplete"
        @test report.settlement["payments"] == 0.0   # sentinel: nothing settled
        @test report.settlement["revenues"] ≈ expected rtol=PRICE_RTOL_SOLVE
        @test report.settlement["surplus"] ≈ -expected rtol=PRICE_RTOL_SOLVE
        omitted = only(report.settlement["omitted_ports"])
        @test omitted["component_type"] == "load"
        @test omitted["component_id"] == "ld"
        @test (omitted["terminal_from"], omitted["terminal_to"]) == ("a", "c")
        @test omitted["active_power"] ≈ 120.0 rtol=PRICE_RTOL_SOLVE
        @test "W.PRICE.SETTLEMENT_INCOMPLETE" in _price_codes(report)
        @test "W.PRICE.PORT_VOLTAGE_TOO_SMALL" in _price_codes(report)
        # Completeness of the settlement is not a property of the prices.
        @test report.status == :assessed

        # Positive: with a lower cutoff the port is priced and settled.
        report = opf_marginal_prices(ctx; min_port_voltage=0.01)
        @test report.settlement["status"] == "complete"
        @test isempty(report.settlement["omitted_ports"])
        @test report.settlement["payments"] ≈ expected rtol=PRICE_RTOL_SOLVE
        @test abs(report.settlement["surplus"]) ≤ PRICE_RTOL_SOLVE * expected
        @test "W.PRICE.SETTLEMENT_INCOMPLETE" ∉ _price_codes(report)

        # Boundary: a probe below the cutoff carries no power and leaves the
        # settlement complete, though the probe itself has no price.
        report = opf_marginal_prices(_price_solve(_price_two_bus());
                                     ports=[("bus1", "n", nothing)])
        probe = _price_port(report, :probe, "bus1:n-earth")
        @test probe.status == :indeterminate
        @test "W.PRICE.PORT_VOLTAGE_TOO_SMALL" in _price_codes(report)
        @test report.settlement["status"] == "complete"
        @test isempty(report.settlement["omitted_ports"])
        @test "W.PRICE.SETTLEMENT_INCOMPLETE" ∉ _price_codes(report)

        @test_throws ArgumentError opf_marginal_prices(ctx; settlement_tolerance=1.0)

        # Serialization through the result dictionary.
        result = solve_opf(net; marginal_prices=true,
                           solver_options=("tol" => 1e-10,))
        decoded = JSON3.read(JSON3.write(result["marginal_prices"]),
                             Dict{String,Any})
        settlement = decoded["settlement"]
        @test settlement["status"] == "incomplete"
        @test settlement["surplus"] ≈ -expected rtol=PRICE_RTOL_SOLVE
        omitted = only(settlement["omitted_ports"])
        @test omitted["component_id"] == "ld"
        @test omitted["active_power"] ≈ 120.0 rtol=PRICE_RTOL_SOLVE
        @test "W.PRICE.SETTLEMENT_INCOMPLETE" in
              Set(f["code"] for f in decoded["findings"])
    end

    @testset "a kink in the marginal cost: the price is a supporting multiplier" begin
        # One lossless bus. A generator supplies the first 1 kW at 0.10 per kWh
        # and the voltage source the rest at 0.30 per kWh. At a 1 kW load the
        # generator is at its upper limit and the source at its lower limit, so
        # by dispatch arithmetic the cost falls at 0.10 per kWh with less load
        # and rises at 0.30 per kWh with more. Every price in [0.10, 0.30] is a
        # valid multiplier; none is a two-sided derivative.
        #
        # The solves use exact bounds. With Ipopt's default bound relaxation
        # the source absorbs 0.01 W below `p_min = 0` and the generator exceeds
        # `p_max` by 0.01 W, so the dispatch, and the difference quotients
        # below, depend on the solver's relaxation rather than on the case.
        left_slope, right_slope = 0.10, 0.30
        cost(load) = JuMP.objective_value(BMOPFTools.opf_model(
            _price_solve(_price_kink(load); exact_bounds=true)))
        # The case behaves as the arithmetic says.
        @test 1000 * (cost(1000.0) - cost(999.0)) ≈ left_slope rtol=PRICE_RTOL_DIFFERENCE
        @test 1000 * (cost(1001.0) - cost(1000.0)) ≈ right_slope rtol=PRICE_RTOL_DIFFERENCE

        for per_unit in (true, false)
            report = opf_marginal_prices(
                _price_solve(_price_kink(1000.0); per_unit, exact_bounds=true))
            price = _price_port(report, :load, "ld").active_price
            @test left_slope * (1 - PRICE_RTOL_SOLVE) ≤ price ≤
                  right_slope * (1 + PRICE_RTOL_SOLVE)
            # Current behavior, pinned: both limits carry a nonzero multiplier,
            # so no active limit has a vanishing one and the report is
            # `:assessed`. `:assessed` means the implemented checks passed, not
            # that the price is the same for a withdrawal and an injection.
            @test report.status == :assessed
            @test report.self_checks["n_weakly_active"] == 0
            @test "W.PRICE.SENSITIVITY_UNCERTAIN" ∉ _price_codes(report)
        end
    end

    @testset "a limit at zero on an idle source is not weakly active" begin
        # At a 900 W load the generator is between its limits and sets the
        # price, 0.10 per kWh, and the source is at `p_min = 0` with a
        # multiplier of 0.30 − 0.10 per kWh. The source row's terms all vanish
        # (it carries no current), so its magnitude is only the barrier slack.
        # A screen that scaled the multiplier by that magnitude called the limit
        # weakly active, in SI even with the default bound relaxation.
        for per_unit in (true, false), exact_bounds in (true, false)
            report = opf_marginal_prices(
                _price_solve(_price_kink(900.0); per_unit, exact_bounds))
            @test _price_port(report, :load, "ld").active_price ≈ 0.10 rtol=PRICE_RTOL_SOLVE
            @test report.status == :assessed
            @test report.self_checks["n_weakly_active"] == 0
            @test "W.PRICE.SENSITIVITY_UNCERTAIN" ∉ _price_codes(report)
        end
    end

    @testset "applicability gates" begin
        # Called before the KCL rows exist.
        staged = build_opf_model(_price_two_bus())
        @test_throws ArgumentError opf_marginal_prices(staged)

        # Infeasible: no prices at all.
        infeasible = _price_solve(_price_two_bus(; extra=""", "v_min":[999.0]"""))
        @test JuMP.termination_status(BMOPFTools.opf_model(infeasible)) ∉
              (JuMP.MOI.LOCALLY_SOLVED, JuMP.MOI.OPTIMAL)
        report = opf_marginal_prices(infeasible)
        @test report.status == :inapplicable
        @test isempty(report.port_prices)
        @test isempty(report.node_duals)
        @test _price_codes(report) == Set(["I.PRICE.NOT_APPLICABLE"])

        # No objective: a feasibility problem has no prices.
        feasibility = _price_solve(_price_two_bus(); add_objective=false)
        report = opf_marginal_prices(feasibility)
        @test report.status == :inapplicable
        @test occursin("no objective", report.reason)

        # A blocking nonsmooth declaration makes the multipliers unreliable.
        ctx = build_opf_model(_price_two_bus())
        register_opf_differentiability_annotation!(ctx, :price_test_projection;
            kind=:nonsmooth_operator, owner=:MarginalPriceTests,
            description="Hard projection declared by a downstream extension")
        model = BMOPFTools.opf_model(ctx)
        JuMP.set_silent(model)
        optimize_opf!(ctx)
        report = opf_marginal_prices(ctx)
        @test report.status == :indeterminate
        @test "W.PRICE.SENSITIVITY_UNCERTAIN" in _price_codes(report)
        @test _price_port(report, :load, "ld1").active_price !== nothing

        # A loss objective is priced in its own unit and says so.
        ctx = build_opf_model(_price_two_bus(); add_objective=false)
        BMOPFTools.set_opf_objective!(ctx, [BMOPFTools.opf_loss_term(ctx)])
        model = BMOPFTools.opf_model(ctx)
        JuMP.set_silent(model)
        optimize_opf!(ctx)
        report = opf_marginal_prices(ctx)
        @test report.objective_kind == :composed
        @test "I.PRICE.OBJECTIVE_NOT_PURE_COST" in _price_codes(report)
        # Marginal loss in W per kW delivered: 1000·(Vs/(2V − Vs) − 1).
        v = (1000.0 + sqrt(1000.0^2 - 4 * 0.5 * 100_000.0)) / 2
        @test _price_port(report, :load, "ld1").active_price ≈
              1000 * (1000.0 / (2v - 1000.0) - 1) rtol=PRICE_RTOL_SOLVE

        # Stopped at Ipopt's acceptable level: prices are read, not trusted.
        ctx = build_opf_model(_price_four_wire())
        model = BMOPFTools.opf_model(ctx)
        JuMP.set_silent(model)
        JuMP.set_attribute(model, "tol", 1e-30)
        JuMP.set_attribute(model, "acceptable_tol", 1e-2)
        JuMP.set_attribute(model, "acceptable_iter", 1)
        optimize_opf!(ctx)
        @test JuMP.termination_status(model) == JuMP.MOI.ALMOST_LOCALLY_SOLVED
        report = opf_marginal_prices(ctx)
        @test report.status == :indeterminate
        @test "W.PRICE.SOLUTION_NOT_CONVERGED" in _price_codes(report)
        @test !isempty(report.port_prices)

        # The device-row cross-check trips when asked for more than roundoff.
        report = opf_marginal_prices(_price_solve(_price_four_wire());
                                     self_check_tolerance=1e-30)
        @test report.status == :indeterminate
        @test "W.PRICE.SELF_CHECK_FAILED" in _price_codes(report)
        @test occursin("self-check", report.reason)

        # Argument checks.
        solved = _price_solve(_price_two_bus())
        @test_throws ArgumentError opf_marginal_prices(solved; min_port_voltage=0.0)
        @test_throws ArgumentError opf_marginal_prices(solved; ports=:all)
        @test_throws ArgumentError opf_marginal_prices(solved;
            ports=[("nowhere", "1", nothing)])
        @test_throws ArgumentError opf_marginal_prices(solved;
            ports=[("bus1", "x", nothing)])
    end

    @testset "a port priced near zero does not trip the self-check" begin
        # Phase prices in this case span zero. The device-row cross-check is
        # judged against the largest price in the report, not each port's own.
        net = parse_bmopf(joinpath(@__DIR__, "data", "pmd_bounds",
                                   "H1_vpp_max.json"))
        prices = solve_opf(net; marginal_prices=true)["marginal_prices"]
        @test prices["status"] == "assessed"
        @test prices["self_checks"]["n_row_checks"] == 6
        @test prices["self_checks"]["max_row_mismatch"] < 1e-8
        values = [p["active_price"] for p in prices["port"]]
        @test minimum(abs, values) < 1e-6
        @test maximum(abs, values) > 0.5
    end

    @testset "solve_opf result and serialization" begin
        net = _price_four_wire()
        @test !haskey(solve_opf(net), "marginal_prices")
        result = solve_opf(net; marginal_prices=true,
                           solver_options=("tol" => 1e-10,))
        prices = result["marginal_prices"]
        @test prices["status"] == "assessed"
        @test prices["price_unit"] == "objective_unit_per_kWh"
        decoded = JSON3.read(JSON3.write(prices), Dict{String,Any})
        @test decoded["status"] == "assessed"
        @test decoded["objective_kind"] == "generation_cost"
        @test length(decoded["port"]) == 8
        ab = only(filter(p -> p["component_id"] == "ab", decoded["port"]))
        report = opf_marginal_prices(_price_solve(net))
        @test ab["active_price"] ≈ _price_port(report, :load, "ab").active_price rtol=PRICE_RTOL_SOLVE
        @test ab["terminal_from"] == "a" && ab["terminal_to"] == "b"
        @test decoded["node_dual"]["b2"]["a"]["re"] ≈
              real(report.node_duals[("b2", "a")]) rtol=PRICE_RTOL_SOLVE
        @test decoded["settlement"]["surplus"] ≈ report.settlement["surplus"] rtol=PRICE_RTOL_UNIT_MODE
        @test decoded["settlement"]["status"] == "complete"

        # The staged path writes the same block.
        ctx = _price_solve(net)
        staged = extract_result(ctx; marginal_prices=true)
        @test staged["marginal_prices"]["status"] == "assessed"

        # A failed solve reports why instead of prices.
        failed = solve_opf(_price_two_bus(; extra=""", "v_min":[999.0]""");
                           marginal_prices=true)
        @test failed["marginal_prices"]["status"] == "inapplicable"
        @test failed["marginal_prices"]["findings"][1]["code"] ==
              "I.PRICE.NOT_APPLICABLE"
    end
end
