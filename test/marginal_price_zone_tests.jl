# Marginal prices in a zone with no voltage reference (an unearthed delta
# island). The KCL duals and the voltages of such a zone are defined only up to
# a common constant, so a price to earth does not exist while the price between
# two of its terminals does.
#
# The expected pair price is a closed form: a balanced constant-power delta load
# behind a wye-delta transformer and a line is one phase of a two-bus feeder.

using Test
using BMOPFTools
using JuMP
using Ipopt
using JSON3

const _ZONE_COST = 0.30           # source tariff, per kWh
const _ZONE_FIXTURES = joinpath(@__DIR__, "data", "profiler_systems")
const _ZONE_CODE = "I.PRICE.UNREFERENCED_ZONE"

# The engine against the closed form, solved by Ipopt at tol = 1e-10. The
# measured difference is 1e-11 in per unit and 3e-9 in SI.
const ZONE_PRICE_RTOL = 1e-6
# A price to earth where only a small capacitance fixes the zone, solved in SI:
# its KCL rows then have coefficients near 1e-7 S beside others of order one,
# and the measured difference is up to 4e-6.
const ZONE_WEAK_EARTH_RTOL = 1e-5

function _zone_net(name)
    net = parse_bmopf(joinpath(_ZONE_FIXTURES, "$name.json"))
    for source in values(net["voltage_source"])
        source["cost"] = fill(_ZONE_COST, length(source["v_magnitude"]))
    end
    return net
end

# `shift` moves the start of the island's voltages by a common offset in volts,
# which changes nothing that the island's equations can see.
function _zone_solve(net; per_unit=true, shift=0.0, hook=nothing)
    ctx = build_opf_model(net; per_unit)
    hook === nothing || hook(ctx)
    model = BMOPFTools.opf_model(ctx)
    JuMP.set_silent(model)
    JuMP.set_attribute(model, "tol", 1e-10)
    for ((bus, _), v) in ctx.vars[:vr]
        bus in ("it0", "it1") || continue
        base = BMOPFTools.opf_coordinate_bases(ctx, bus).voltage
        JuMP.set_start_value(v, something(JuMP.start_value(v), 0.0) + shift / base)
    end
    optimize_opf!(ctx)
    return ctx
end

const _ZONE_PORTS = [("it1", "a", nothing), ("it1", "b", nothing), ("it1", "a", "b")]
_zone_probe(report, id) = only(filter(
    p -> p.component_type == :probe && p.component_id == id, report.port_prices))
_zone_findings(report) = filter(f -> f.code == _ZONE_CODE, report.findings)

# Active and reactive price of a balanced increment, per kWh and per kvarh.
# Per phase: source E, impedance R + jX, load P + jQ, and y = |U|² from
# y² + (2(RP + XQ) − E²)y + |Z|²(P² + Q²) = 0. The source supplies
# P + R(P² + Q²)/y, and the derivatives of y follow from the same equation.
# Leakages are per-phase equivalents on each side (docs/src/spec/transformers/
# wye_delta.md); the off-diagonal line entries reduce the balanced impedance.
function _zone_closed_form()
    E2 = 400.0^2 / 3
    referral = (400.0 / 10000.0)^2
    R = 2.0 * referral + 0.0032 + 80 * (3e-4 - 5e-5)
    X = 6.0 * referral + 0.0096 + 80 * (3e-4 - 1e-4)
    P = 8000.0; Q = 2629.5
    Z2 = R^2 + X^2; S2 = P^2 + Q^2
    b = 2 * (R * P + X * Q) - E2
    y = (-b + sqrt(b^2 - 4 * Z2 * S2)) / 2
    dy(r, s) = -(2 * r * y + 2 * Z2 * s) / (2 * y + b)
    active = 1 + R * (2 * P * y - S2 * dy(R, P)) / y^2
    reactive = R * (2 * Q * y - S2 * dy(X, Q)) / y^2
    return (active=_ZONE_COST * active, reactive=_ZONE_COST * reactive)
end

@testset "zone without a voltage reference: pair prices only" begin
    expected = _zone_closed_form()
    # A start 5000 V off leaves the pair voltage below a tenth of the largest
    # voltage to earth, which says nothing about the pair.
    for (per_unit, shift) in ((true, 0.0), (true, 30.0), (true, 5000.0), (false, 30.0))
        ctx = _zone_solve(_zone_net("it_delta_island_unreferenced"); per_unit, shift)
        report = opf_marginal_prices(ctx; ports=_ZONE_PORTS)
        @test report.status == :assessed

        for id in ("it1:a-earth", "it1:b-earth")
            port = _zone_probe(report, id)
            @test port.status == :indeterminate
            @test port.active_price === nothing && port.reactive_price === nothing
            @test occursin("voltage to earth", port.reason)
            @test occursin("it0.a", port.reason)          # names the zone
        end

        coils = filter(p -> p.component_type == :load, report.port_prices)
        @test length(coils) == 3
        for port in [coils; _zone_probe(report, "it1:a-b")]
            @test port.status == :assessed && isempty(port.reason)
            @test port.active_price ≈ expected.active rtol=ZONE_PRICE_RTOL
            @test port.reactive_price ≈ expected.reactive rtol=ZONE_PRICE_RTOL
        end

        # The duals are marked, in the zone and nowhere else, and their
        # differences still give the pair price.
        @test Set(keys(report.indeterminate_node_duals)) ==
            Set((bus, t) for bus in ("it0", "it1") for t in ("a", "b", "c"))
        mu = report.node_duals
        u(t) = complex(JuMP.value(ctx.vars[:vr][("it1", t)]),
                       JuMP.value(ctx.vars[:vi][("it1", t)])) *
               BMOPFTools.opf_coordinate_bases(ctx, "it1").voltage
        pair = 1000 * conj((mu[("it1", "a")] - mu[("it1", "b")]) / (u("a") - u("b")))
        @test real(pair) ≈ expected.active rtol=ZONE_PRICE_RTOL

        finding = only(_zone_findings(report))
        @test finding.severity == BMOPFTools.INFO
        @test finding.detail["n_terminals"] == 6
        @test finding.detail["n_unpriced_ports"] == 2
        # No device ends at earth in the island, so nothing is missing.
        @test report.settlement["status"] == "complete"
    end
end

@testset "zone without a voltage reference: referenced zones stay assessed" begin
    expected = _zone_closed_form()
    # Line capacitance to earth. The network and the load are symmetric under a
    # rotation of the phases, so duals and voltages sum to zero over the phases
    # and the price to earth is the pair price.
    for per_unit in (true, false)
        report = opf_marginal_prices(
            _zone_solve(_zone_net("it_delta_island_capacitive"); per_unit);
            ports=_ZONE_PORTS)
        @test report.status == :assessed
        @test isempty(report.indeterminate_node_duals)
        @test isempty(_zone_findings(report))
        @test all(p -> p.status == :assessed && isempty(p.reason), report.port_prices)
        @test _zone_probe(report, "it1:a-b").active_price ≈
              expected.active rtol=ZONE_PRICE_RTOL
        @test _zone_probe(report, "it1:a-earth").active_price ≈
              expected.active rtol=(per_unit ? ZONE_PRICE_RTOL : ZONE_WEAK_EARTH_RTOL)
    end

    # One corner earthed: the b-earth port is then the b-a pair.
    net = _zone_net("it_delta_island_unreferenced")
    net["bus"]["it1"]["perfectly_grounded_terminals"] = ["a"]
    report = opf_marginal_prices(_zone_solve(net); ports=_ZONE_PORTS)
    @test isempty(report.indeterminate_node_duals)
    @test _zone_probe(report, "it1:b-earth").active_price ≈
          expected.active rtol=ZONE_PRICE_RTOL
    corner = _zone_probe(report, "it1:a-earth")
    @test corner.status == :indeterminate && occursin("too small", corner.reason)

    # A star winding without a neutral in its map is built from phase to earth,
    # so it fixes the zone behind it. The per-phase impedance and the turns ratio
    # are those of the delta winding it replaces, and so is the closed form.
    # In the first unit both windings are built so; the source fixes the other.
    unit = net -> net["transformer"]["wye_delta"]["iso"]
    function star_star!(net)
        t = unit(net)
        t["terminal_map_from"] = ["a", "b", "c"]
        net["transformer"] = Dict{String,Any}("single_phase" => Dict{String,Any}("iso" => t))
    end
    function delta_star!(net)
        t = unit(net)
        t["terminal_map_from"] = ["a", "b", "c"]
        net["transformer"] = Dict{String,Any}("delta_wye" => Dict{String,Any}("iso" => t))
    end
    for replace! in (star_star!, delta_star!)
        net = _zone_net("it_delta_island_unreferenced")
        replace!(net)
        report = opf_marginal_prices(_zone_solve(net; shift=30.0); ports=_ZONE_PORTS)
        @test isempty(report.indeterminate_node_duals)
        for id in ("it1:a-earth", "it1:b-earth", "it1:a-b")
            @test _zone_probe(report, id).active_price ≈ expected.active rtol=ZONE_PRICE_RTOL
        end
    end
    # The same rule for a winding of an n-winding unit, on the data alone.
    # A unit whose windings all return to earth fixes nothing by itself.
    winding(bus, map, connection) = Dict{String,Any}(
        "bus" => bus, "terminal_map" => map, "configuration" => connection)
    function n_winding_groups(primary, secondary)
        net = Dict{String,Any}("transformer" => Dict{String,Any}(
            "n_winding" => Dict{String,Any}("t" => Dict{String,Any}(
                "windings" => Any[winding("p", ["a", "b", "c"], primary),
                                  winding("s", ["a", "b", "c"], secondary)]))))
        return BMOPFTools._unreferenced_groups(
            BMOPFTools._reference_evidence(net; for_multipliers=true))
    end
    side(bus) = [(bus, t) for t in ("a", "b", "c")]
    @test n_winding_groups("DELTA", "WYE") == [side("p")]
    @test n_winding_groups("DELTA", "DELTA") == [side("p"), side("s")]
    @test n_winding_groups("WYE", "WYE") == [[side("p"); side("s")]]

    # A grounded four-wire system has no such zone.
    report = opf_marginal_prices(_zone_solve(_zone_net("au_men_four_wire")))
    @test isempty(report.indeterminate_node_duals)
    @test isempty(_zone_findings(report))
    @test all(p -> p.status == :assessed, report.port_prices)
end

@testset "zone without a voltage reference: ports that leave the zone" begin
    # An earthed terminal and one nothing touches, at a bus of the island.
    net = _zone_net("it_delta_island_unreferenced")
    append!(net["bus"]["it1"]["terminal_names"], ["n", "x"])
    net["bus"]["it1"]["perfectly_grounded_terminals"] = ["n"]
    report = opf_marginal_prices(_zone_solve(net);
        ports=[("it1", "a", "n"), ("it1", "n", "a"), ("it1", "a", "x"),
               ("it1", "x", nothing), ("it1", "a", "b")])
    for id in ("it1:a-n", "it1:n-a", "it1:a-x", "it1:x-earth")
        port = _zone_probe(report, id)
        @test port.status == :indeterminate && occursin("voltage to earth", port.reason)
    end
    @test _zone_probe(report, "it1:a-b").status == :assessed
    @test haskey(report.indeterminate_node_duals, ("it1", "x"))
    @test !haskey(report.indeterminate_node_duals, ("it1", "n"))
    @test sort([f.detail["n_terminals"] for f in _zone_findings(report)]) == [1, 6]

end

@testset "zone without a voltage reference: generators to earth" begin
    function with_generator(map, configuration, cost; limit=1000.0)
        net = _zone_net("it_delta_island_unreferenced")
        push!(net["bus"]["it1"]["terminal_names"], "n")
        net["bus"]["it1"]["perfectly_grounded_terminals"] = ["n"]
        n = configuration == "WYE" ? 3 : 1
        net["generator"] = Dict{String,Any}("g" => Dict{String,Any}(
            "bus" => "it1", "terminal_map" => map, "configuration" => configuration,
            "p_min" => fill(-limit, n), "p_max" => fill(limit, n),
            "q_min" => fill(-limit, n), "q_max" => fill(limit, n),
            "cost" => fill(cost, n)))
        return net
    end
    # The output of a lone unit is forced to zero, and it does not fix the
    # island's voltage: the price from b to earth depends on the start point.
    # Its return through an earthed neutral conductor is electrically the same.
    for map in (["a"], ["a", "n"])
        report = opf_marginal_prices(
            _zone_solve(with_generator(map, "SINGLE_PHASE", 0.5)); ports=_ZONE_PORTS)
        unit = only(filter(p -> p.component_type == :generator, report.port_prices))
        @test unit.status == :indeterminate && occursin("voltage to earth", unit.reason)
        @test _zone_probe(report, "it1:b-earth").status == :indeterminate
        @test _zone_probe(report, "it1:a-b").active_price ≈
              _zone_closed_form().active rtol=ZONE_PRICE_RTOL
        @test report.settlement["status"] == "complete"      # it carries no power
    end
    # Three units that supply the island inside their limits: each is priced at
    # its own marginal cost, whatever the voltage of the island. The price at a
    # port that carries no device there stays open.
    for map in (["a", "b", "c"], ["a", "b", "c", "n"]), shift in (0.0, 30.0)
        report = opf_marginal_prices(_zone_solve(
            with_generator(map, "WYE", 0.301; limit=5000.0); shift); ports=_ZONE_PORTS)
        units = filter(p -> p.component_type == :generator, report.port_prices)
        @test length(units) == 3
        for unit in units
            @test unit.status == :assessed && unit.active_power < -4000
            @test unit.active_price ≈ 0.301 rtol=ZONE_PRICE_RTOL
        end
        @test _zone_probe(report, "it1:a-earth").status == :indeterminate
        @test report.settlement["status"] == "complete"
    end
    # A small inverter in the island of a system with a load 40000 times its
    # size elsewhere: that load does not decide whether the inverter is priced.
    net = with_generator(["a"], "SINGLE_PHASE", 0.0)
    delete!(net, "generator")
    net["ibr"] = Dict{String,Any}("pv" => Dict{String,Any}(
        "bus" => "it1", "terminal_map" => ["a", "b", "c", "n"],
        "topology" => "FOUR_LEG", "s_max" => fill(1000.0, 3),
        "p_min" => zeros(3), "p_max" => fill(300.0, 3),
        "q_min" => zeros(3), "q_max" => zeros(3), "cost" => zeros(3)))
    net["load"]["mv"] = Dict{String,Any}(
        "bus" => "mv", "terminal_map" => ["a", "b", "c", "n"],
        "configuration" => "WYE", "p_nom" => fill(12e6, 3), "q_nom" => zeros(3))
    report = opf_marginal_prices(_zone_solve(net); ports=_ZONE_PORTS)
    coils = filter(p -> p.component_type == :ibr, report.port_prices)
    @test length(coils) == 3
    for coil in coils
        @test coil.status == :assessed
        # The power it delivers displaces power from the source.
        @test coil.active_power < -299 && coil.active_price > _ZONE_COST
    end
    @test _zone_probe(report, "it1:a-earth").status == :indeterminate
    @test report.settlement["status"] == "complete"
end

@testset "zone without a voltage reference: currents added by the caller" begin
    # `model_hook!`-style additions are not in the data, only in the KCL rows.
    function resistor!(ctx, from, to)
        base = BMOPFTools.opf_coordinate_bases(ctx, "it1")
        g = 1e-3 * base.voltage / base.current        # 1 mS
        node(t) = (ctx.vars[:vr][("it1", t)], ctx.vars[:vi][("it1", t)])
        far = to === nothing ? (0.0, 0.0) : node(to)
        i = g .* (node(from) .- far)
        BMOPFTools.add_terminal_injection!(ctx, "it1", from, -i[1], -i[2])
        to === nothing || BMOPFTools.add_terminal_injection!(ctx, "it1", to, i...)
    end
    net = _zone_net("it_delta_island_unreferenced")
    earthed = opf_marginal_prices(
        _zone_solve(net; hook=ctx -> resistor!(ctx, "a", nothing)); ports=_ZONE_PORTS)
    @test isempty(earthed.indeterminate_node_duals)
    @test isempty(_zone_findings(earthed))
    # The resistor holds a at earth potential, so b-earth is the b-a pair.
    @test _zone_probe(earthed, "it1:b-earth").active_price ≈
          _zone_closed_form().active rtol=ZONE_PRICE_RTOL

    inside = opf_marginal_prices(
        _zone_solve(net; hook=ctx -> resistor!(ctx, "a", "b")); ports=_ZONE_PORTS)
    @test _zone_probe(inside, "it1:a-earth").status == :indeterminate
    @test length(inside.indeterminate_node_duals) == 6

    # The same device written with one current variable per terminal. The rows
    # do not show that it draws nothing to earth, so nothing is concluded.
    function paired!(ctx)
        base = BMOPFTools.opf_coordinate_bases(ctx, "it1")
        g = 1e-3 * base.voltage / base.current
        i = JuMP.@variable(BMOPFTools.opf_model(ctx), [1:4])
        model = BMOPFTools.opf_model(ctx)
        for (k, family) in enumerate((:vr, :vi))
            v = ctx.vars[family]
            JuMP.@constraint(model, i[k] == g * (v[("it1", "a")] - v[("it1", "b")]))
            JuMP.@constraint(model, i[k] + i[k+2] == 0)
        end
        BMOPFTools.add_terminal_injection!(ctx, "it1", "a", -i[1], -i[2])
        BMOPFTools.add_terminal_injection!(ctx, "it1", "b", -i[3], -i[4])
    end
    report = opf_marginal_prices(_zone_solve(net; hook=paired!); ports=_ZONE_PORTS)
    @test _zone_probe(report, "it1:a-earth").status == :indeterminate

    # A resistance between two islands joins them into one zone, still floating.
    twin = _zone_net("it_delta_island_unreferenced")
    rename(b) = b == "mv" ? b : "z$b"
    for b in ("it0", "it1")
        twin["bus"]["z$b"] = deepcopy(twin["bus"][b])
    end
    for (table, id) in ((twin["line"], "run"), (twin["transformer"]["wye_delta"], "iso"),
                        (twin["load"], "drive"))
        copied = deepcopy(table[id])
        for key in ("bus", "bus_from", "bus_to")
            haskey(copied, key) && (copied[key] = rename(copied[key]))
        end
        table["z$id"] = copied
    end
    function link!(ctx)
        base = BMOPFTools.opf_coordinate_bases(ctx, "it1")
        g = 1e-3 * base.voltage / base.current
        i = [g * (ctx.vars[f][("it1", "a")] - ctx.vars[f][("zit1", "a")])
             for f in (:vr, :vi)]
        BMOPFTools.add_terminal_injection!(ctx, "it1", "a", -i[1], -i[2])
        BMOPFTools.add_terminal_injection!(ctx, "zit1", "a", i[1], i[2])
    end
    for (hook, sizes) in ((nothing, [6, 6]), (link!, [12]))
        report = opf_marginal_prices(_zone_solve(twin; hook); ports=_ZONE_PORTS)
        @test [f.detail["n_terminals"] for f in _zone_findings(report)] == sizes
        @test _zone_probe(report, "it1:a-earth").status == :indeterminate
    end
end

@testset "zone without a voltage reference: result dictionaries" begin
    net = _zone_net("it_delta_island_unreferenced")
    net["generator"] = Dict{String,Any}("g" => Dict{String,Any}(
        "bus" => "it1", "terminal_map" => ["a"], "configuration" => "SINGLE_PHASE",
        "p_min" => [-1000.0], "p_max" => [1000.0],
        "q_min" => [-1000.0], "q_max" => [1000.0], "cost" => [0.5]))
    optimizer = optimizer_with_attributes(Ipopt.Optimizer,
        "print_level" => 0, "tol" => 1e-10)
    single = solve_opf(net; optimizer, marginal_prices=true)
    several = BMOPFTools.solve_multiperiod_opf([net, net]; optimizer,
        duration_hours=[1.0, 2.0], marginal_prices=true)
    @test length(several["periods"]) == 2
    for result in [single; several["periods"]]
        prices = JSON3.read(JSON3.write(result["marginal_prices"]))
        @test prices.node_dual.it1.a.status == "indeterminate"
        @test occursin("voltage to earth", prices.node_dual.it1.a.reason)
        @test prices.node_dual.mv.a.status == "assessed"
        @test isempty(prices.node_dual.mv.a.reason)
        port(kind) = first(p for p in prices.port if p.component_type == kind)
        @test port("generator").status == "indeterminate"
        @test port("generator").active_price === nothing
        @test occursin("voltage to earth", port("generator").reason)
        @test port("load").status == "assessed" && isempty(port("load").reason)
        @test port("load").active_price ≈ _zone_closed_form().active rtol=ZONE_PRICE_RTOL
        @test count(f -> f.code == _ZONE_CODE, prices.findings) == 1
    end
end
