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
const _WEAK_ZONE_CODE = "W.PRICE.WEAK_EARTH_REFERENCE"

# The engine against the closed form, solved as `_zone_solve` does. The
# measured difference is below 2e-8 in per unit and in SI.
const ZONE_PRICE_RTOL = 1e-6
# Prices solved in SI in a zone that is fixed only weakly, by a small capacitance
# by one small load, or by loads within 1 % of equal power. The KCL rows then have coefficients near
# 1e-7 S beside others of order one, and the prices take up the rounding of the
# linear solver: over the settings of MUMPS they change by up to 3.5e-4. In per
# unit they do not, and are held to the tolerances above and below.
const ZONE_WEAK_SI_RTOL = 1e-3

# Largest relative change of an assessed price over the starts. The measured
# change is below 1e-6; a dual constant that is not fixed moves the prices to
# earth by more than 1e-3. It also holds a price to earth that only a small
# capacitance fixes, solved in per unit, where the measured error is 5e-6.
const ZONE_START_RTOL = 1e-5
# The default `self_check_tolerance`; the measured residual is below 1e-12.
const ZONE_STATIONARITY = 1e-6
# Volts. The pinned mean voltage is a linear row; at 5000 V, a relative 1e-8 of
# solver tolerance is 5e-5 V.
const ZONE_PIN_ATOL = 1e-3

# The default `earth_price_tolerance`: no price to earth may be further off and
# `:assessed`.
const ZONE_EARTH_PRICE_RTOL = 1e-3
# The estimated error of a price against its error from the closed form. The
# estimate is of first order: at an error e it is off by a share of about e, and
# the errors here are below 3 %. The absolute part covers errors too small to
# matter, where the rounding of the closed form and of the solve show.
const ZONE_ESTIMATE_RTOL = 0.05
const ZONE_ESTIMATE_ATOL = 1e-6
# The error at the solver's tolerance against √N r / (Y |μ|), which leaves out the
# impedances inside the zone.
const ZONE_AMPLIFICATION_RTOL = 1e-2
# Ipopt's default.
const ZONE_DEFAULT_TOL = 1e-8

# Ipopt tolerance. Its default of 1e-8 leaves errors of percent in the prices to
# earth of a weakly fixed zone.
const ZONE_SOLVER_TOL = 1e-10

function _zone_net(name)
    net = parse_bmopf(joinpath(_ZONE_FIXTURES, "$name.json"))
    for source in values(net["voltage_source"])
        source["cost"] = fill(_ZONE_COST, length(source["v_magnitude"]))
    end
    return net
end

# Hold the mean voltage to earth of the phases at `bus` at `volts`. In an island
# where no device carries current to earth, that voltage is free: the optimum is
# a line of points, and how far Ipopt drifts along it, or whether it stops
# there, depends on the platform. The row picks one of these points. It adds no
# current to any KCL row and its multiplier is zero, so the prices to earth stay
# undefined and all other results keep their values.
#
# One complex redundancy remains: the KCL rows of the island sum to zero with the
# current-coupling rows of its transformer. It leaves the common constant of the
# duals open, which is what is tested here, and it makes Ipopt's linear system
# singular. Ipopt regularizes that system only if its factorization reports the
# singularity, which depends on rounding. Otherwise the constant can grow to 1e9
# and more, and the differences lose their digits. `perturb_always_cd` applies the
# regularization at every step. It changes the steps, not the conditions that a
# solution meets. It chooses one constant among many, so it can hide neither a
# missing reference nor a price that depends on it: the tests below require those
# prices to be marked and compare the others with a closed form. It is used for
# these islands only: where something fixes a zone weakly, it costs accuracy.
function _zone_pin!(ctx, bus, volts)
    base = BMOPFTools.opf_coordinate_bases(ctx, bus).voltage
    model = BMOPFTools.opf_model(ctx)
    for (family, value) in ((:vr, volts / base), (:vi, 0.0))
        v = ctx.vars[family]
        JuMP.@constraint(model, sum(v[(bus, t)] for t in ("a", "b", "c")) == 3 * value)
    end
end

# `shift` moves the start of the island's voltages by a common offset in volts,
# which changes nothing that the island's equations can see. The voltages of the
# buses in `pin` are held there, one bus for each island with a free voltage.
function _zone_solve(net; per_unit=true, shift=0.0, hook=nothing, pin=(),
                     options=isempty(pin) ? () : ("perturb_always_cd" => "yes",))
    ctx = build_opf_model(net; per_unit)
    hook === nothing || hook(ctx)
    foreach(bus -> _zone_pin!(ctx, bus, shift), pin)
    model = BMOPFTools.opf_model(ctx)
    JuMP.set_silent(model)
    JuMP.set_attribute(model, "tol", ZONE_SOLVER_TOL)
    foreach(((name, value),) -> JuMP.set_attribute(model, name, value), options)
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
    # An island 5000 V off leaves the pair voltage below a tenth of the largest
    # voltage to earth, which says nothing about the pair.
    for (per_unit, shift) in ((true, 0.0), (true, 30.0), (true, 5000.0), (false, 30.0))
        ctx = _zone_solve(_zone_net("it_delta_island_unreferenced");
            per_unit, shift, pin=("it1",))
        report = opf_marginal_prices(ctx; ports=_ZONE_PORTS)
        @test report.status == :assessed

        for id in ("it1:a-earth", "it1:b-earth")
            port = _zone_probe(report, id)
            @test port.status == :indeterminate
            @test port.active_price === nothing && port.reactive_price === nothing
            @test occursin("relative to earth", port.reason)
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
        # The solution is the one asked for.
        @test abs(sum(u, ("a", "b", "c")) / 3 - shift) < ZONE_PIN_ATOL

        finding = only(_zone_findings(report))
        @test finding.severity == BMOPFTools.INFO
        @test finding.detail["n_terminals"] == 6
        @test finding.detail["n_unpriced_ports"] == 2
        # No device ends at earth in the island, so nothing is missing.
        @test report.settlement["status"] == "complete"
    end
end

@testset "zone without a voltage reference: convergence" begin
    ext = Base.get_extension(BMOPFTools, :BMOPFOpfExt)
    expected = _zone_closed_form()
    solve(; kwargs...) = _zone_solve(_zone_net("it_delta_island_unreferenced"); kwargs...)
    unconverged(report) = any(f -> f.code == "W.PRICE.SOLUTION_NOT_CONVERGED", report.findings)

    # The options of the linear solver change its rounding, as another platform
    # does. With the voltage held and the regularization the result is the same.
    # With neither, Ipopt can fail, but a price that is assessed is right.
    settings = [("mumps_pivtol" => pivot, "mumps_scaling" => scaling,
                 "mumps_permuting_scaling" => 0, "mumps_pivot_order" => order)
                for pivot in (1e-6, 1e-3, 0.1) for scaling in (0, 77) for order in (4, 7)]
    regularize = "perturb_always_cd" => "yes"
    for options in settings, (per_unit, shift) in ((true, 30.0), (false, 30.0))
        report = opf_marginal_prices(
            solve(; per_unit, shift, pin=("it1",), options=(regularize, options...));
            ports=_ZONE_PORTS)
        @test report.status == :assessed
        @test report.self_checks["stationarity_residual"] < ZONE_STATIONARITY
        @test _zone_probe(report, "it1:a-b").active_price ≈
              expected.active rtol=ZONE_PRICE_RTOL
    end
    n_assessed = 0
    for options in settings, extra in ((), (regularize,))
        report = opf_marginal_prices(solve(; options=(extra..., options...)); ports=_ZONE_PORTS)
        report.status == :assessed || continue
        n_assessed += 1
        @test _zone_probe(report, "it1:a-b").active_price ≈
              expected.active rtol=ZONE_START_RTOL
    end
    @test n_assessed > 0

    # The duals of an unfinished solve do not pass. The tolerance is the caller's.
    stopped = solve(; pin=("it1",), options=("max_iter" => 2,))
    @test JuMP.termination_status(BMOPFTools.opf_model(stopped)) == JuMP.MOI.ITERATION_LIMIT
    @test ext._relative_stationarity(BMOPFTools.opf_model(stopped)) > ZONE_STATIONARITY
    solved = solve(; pin=("it1",))
    report = opf_marginal_prices(solved; self_check_tolerance=1e-30)
    @test report.status == :indeterminate && unconverged(report)
    @test occursin("optimality conditions", report.reason)
    @test !unconverged(opf_marginal_prices(solved))
    # A solve that stops almost solved and fails the check raises one Finding.
    almost = solve(; pin=("it1",), options=("tol" => 1e-30, "acceptable_tol" => 1e-2,
                                            "acceptable_iter" => 1))
    @test JuMP.termination_status(BMOPFTools.opf_model(almost)) ==
          JuMP.MOI.ALMOST_LOCALLY_SOLVED
    report = opf_marginal_prices(almost; self_check_tolerance=1e-30)
    @test count(f -> f.code == "W.PRICE.SOLUTION_NOT_CONVERGED", report.findings) == 1
    @test occursin("almost-optimal", report.reason) &&
          occursin("optimality conditions", report.reason)

    # A maximization has the opposite sign of duals.
    function maximize!(ctx)
        model = BMOPFTools.opf_model(ctx)
        JuMP.@objective(model, Max, -JuMP.objective_function(model))
    end
    @test ext._relative_stationarity(BMOPFTools.opf_model(
        solve(; pin=("it1",), hook=maximize!))) < ZONE_STATIONARITY

    # A network without such a zone is not checked.
    report = opf_marginal_prices(_zone_solve(_zone_net("it_delta_island_capacitive")))
    @test report.self_checks["stationarity_residual"] === nothing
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
              expected.active rtol=(per_unit ? ZONE_START_RTOL : ZONE_WEAK_SI_RTOL)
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
    report = opf_marginal_prices(_zone_solve(net; pin=("it1",));
        ports=[("it1", "a", "n"), ("it1", "n", "a"), ("it1", "a", "x"),
               ("it1", "x", nothing), ("it1", "a", "b")])
    for id in ("it1:a-n", "it1:n-a", "it1:a-x")
        port = _zone_probe(report, id)
        @test port.status == :indeterminate && occursin("relative to earth", port.reason)
    end
    # The terminal that nothing touches says so.
    untouched = _zone_probe(report, "it1:x-earth")
    @test untouched.status == :indeterminate && occursin("no element", untouched.reason)
    @test occursin("no element", report.indeterminate_node_duals[("it1", "x")])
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
            _zone_solve(with_generator(map, "SINGLE_PHASE", 0.5);
                pin=("it1",)); ports=_ZONE_PORTS)
        unit = only(filter(p -> p.component_type == :generator, report.port_prices))
        @test unit.status == :indeterminate && occursin("relative to earth", unit.reason)
        @test _zone_probe(report, "it1:b-earth").status == :indeterminate
        @test _zone_probe(report, "it1:a-b").active_price ≈
              _zone_closed_form().active rtol=ZONE_PRICE_RTOL
        @test report.settlement["status"] == "complete"      # it carries no power
    end
    # Three units that supply the island. A probe on the terminals of a unit
    # gets the answer the unit gets.
    report = opf_marginal_prices(
        _zone_solve(with_generator(["a", "b", "c", "n"], "WYE", 0.301; limit=5000.0));
        ports=[_ZONE_PORTS; ("it1", "a", "n")])
    units = filter(p -> p.component_type == :generator, report.port_prices)
    @test length(units) == 3
    for port in [units; _zone_probe(report, "it1:a-n")]
        @test port.status == :indeterminate && occursin("relative to earth", port.reason)
    end
    @test all(unit -> unit.active_power < -4000, units)
    @test report.settlement["status"] == "incomplete"
    @test length(report.settlement["omitted_ports"]) == 3
end

# The response of a coil's current to a shift of its voltage, against a central
# difference of the current that the load law gives.
@testset "zone without a voltage reference: response of a coil to a shift" begin
    ext = Base.get_extension(BMOPFTools, :BMOPFOpfExt)
    laws = (Dict("model" => "constant_power"), Dict("model" => "constant_current"),
        Dict("model" => "constant_impedance"),
        Dict("model" => "zip", "alpha_z" => [0.2], "alpha_i" => [0.5], "alpha_p" => [0.3],
             "beta_z" => [0.6], "beta_i" => [0.3], "beta_p" => [0.1]),
        Dict("model" => "exponential", "gamma_p" => [1.3], "gamma_q" => [2.6]))
    u = 215.0 * cis(0.7)
    step = 1e-3                      # volts; the error falls as its square
    for law in laws, per_unit in (true, false)
        net = _zone_net("it_delta_island_unreferenced")
        load = merge(Dict{String,Any}("bus" => "it1", "terminal_map" => ["a", "b"],
            "configuration" => "SINGLE_PHASE", "p_nom" => [3000.0], "q_nom" => [1200.0],
            "v_nom" => [230.0]), law)
        net["load"]["probe"] = load
        coil = only(BMOPFTools.load_components(net, "probe"))
        power(v) = BMOPFTools.load_power(coil, abs(v))
        current(v) = conj(power(v) / v)
        ctx = build_opf_model(deepcopy(net); per_unit)
        slope = ext._load_power_slope(ctx, (id="probe", bus="it1", coil=1), u, power(u))
        response = ext._coil_shift_response(u, power(u), slope)
        for (column, direction) in enumerate((1.0, im))
            change = (current(u + step * direction) - current(u - step * direction)) / 2step
            @test complex(response[1, column], response[2, column]) ≈ change rtol=ZONE_PRICE_RTOL
        end
    end
end

# ── Independence of the start point ──────────────────────────────────────────
# A price is established only if it does not depend on where the solver starts.
# Every port that a report marks `:assessed` is compared over five starts in per
# unit and two in SI.

# Unequal constant powers can balance at two voltages to earth, each a local
# solution with its own objective and its own prices. `solution_port` then names
# a probe whose voltage tells them apart, and starts are compared if they agree
# there to 1 V. Two solutions leave at least one pair among three starts.
#
# Ipopt can fail from one of the starts, because a zone that stays open makes the
# model singular. Its report then says so, and is not compared. Starts in per unit
# are compared with each other, and each start in SI with those in per unit, to
# `si_rtol`.
function _zone_invariant(net, ports; solution_port=nothing, pin=(),
                         si_rtol=ZONE_START_RTOL)
    solved(per_unit, shifts) = filter!(report -> report.status == :assessed,
        [opf_marginal_prices(_zone_solve(net; per_unit, shift, pin); ports) for shift in shifts])
    reports = solved(true, (0.0, 30.0, -50.0, 60.0, -20.0))
    @test length(reports) >= 3
    in_si = solved(false, (30.0, -50.0))
    @test !isempty(in_si)
    key(p) = (p.component_type, p.component_id, p.coil)
    same_solution(r, q) = solution_port === nothing ||
        abs(_zone_probe(r, solution_port).voltage - _zone_probe(q, solution_port).voltage) < 1
    pairs = [(r, q, ZONE_START_RTOL) for (i, r) in enumerate(reports)
             for q in reports[i+1:end] if same_solution(r, q)]
    @test !isempty(pairs)
    append!(pairs, [(r, q, si_rtol) for r in reports for q in in_si
                    if same_solution(r, q)])
    for (r, q, rtol) in pairs, port in r.port_prices
        twin = only(filter(p -> key(p) == key(port), q.port_prices))
        @test twin.status == port.status
        port.status == :assessed == twin.status || continue
        atol = rtol * abs(port.active_price)
        @test twin.active_price ≈ port.active_price atol=atol
        @test twin.reactive_price ≈ port.reactive_price atol=atol
    end
    return first(reports)
end

# An island with a fourth conductor at both buses, earthed at `it0`.
function _zone_net_with_pe()
    net = _zone_net("it_delta_island_unreferenced")
    foreach(b -> push!(net["bus"][b]["terminal_names"], "n"), ("it0", "it1"))
    net["bus"]["it0"]["perfectly_grounded_terminals"] = ["n"]
    net["linecode"]["pe"] = Dict{String,Any}("R_series_1_1" => 5e-4, "X_series_1_1" => 3e-4)
    net["line"]["pe"] = Dict{String,Any}("bus_from" => "it0", "bus_to" => "it1",
        "terminal_map_from" => ["n"], "terminal_map_to" => ["n"],
        "linecode" => "pe", "length" => 80.0)
    return net
end

# Keep the voltages of the island to earth, or to a neutral `n`, below `limit`.
# They are otherwise open. A model can then have a further local solution far
# out, where all phases lie on one side of earth and coils to earth cannot all
# inject. A solver can also run to a point where a coil has a huge voltage and
# almost no current. The limits do not bind at the solutions used here. Loads
# that leave a zone open are solved without them: the model is then singular, and
# the barrier terms of the limits disturb the prices.
function _zone_bounded!(net, limit; to="v_max")
    for id in ("it0", "it1")
        to == "v_max" || "n" in net["bus"][id]["terminal_names"] || continue
        net["bus"][id][to] = fill(limit, 3)
    end
    return net
end

_zone_load(map, configuration, p; model="constant_power") = Dict{String,Any}(
    "bus" => "it1", "terminal_map" => map, "configuration" => configuration,
    "model" => model, "p_nom" => p, "q_nom" => zeros(length(p)),
    "v_nom" => fill(230.94, length(p)))

@testset "zone without a voltage reference: assessed prices do not depend on the start" begin
    # The earthed conductor at it1 is the only terminal outside the zone. Its
    # voltage is a rounding error, and the voltages between phases show that.
    net = _zone_net_with_pe()
    net["ibr"] = Dict{String,Any}("pv" => Dict{String,Any}(
        "bus" => "it1", "terminal_map" => ["a", "b", "c", "n"],
        "topology" => "FOUR_LEG", "s_max" => fill(1000.0, 3),
        "p_min" => zeros(3), "p_max" => fill(300.0, 3),
        "q_min" => zeros(3), "q_max" => zeros(3), "cost" => zeros(3)))
    _zone_bounded!(net, 300.0)
    report = _zone_invariant(net, [("it1", "n", nothing), ("it1", "a", "n"), ("it1", "a", "b")])
    neutral = _zone_probe(report, "it1:n-earth")
    @test neutral.status == :indeterminate && occursin("too small", neutral.reason)
    @test count(f -> f.code == "W.PRICE.PORT_VOLTAGE_TOO_SMALL", report.findings) == 1
    coils = filter(p -> p.component_type == :ibr, report.port_prices)
    for port in [coils; _zone_probe(report, "it1:a-n")]
        @test port.status == :indeterminate
    end
    @test _zone_probe(report, "it1:a-b").status == :assessed
    # A load of any size elsewhere does not change that.
    net["load"]["mv"] = merge(_zone_load(["a", "b", "c", "n"], "WYE", fill(12e6, 3)),
        Dict{String,Any}("bus" => "mv"))
    loaded = opf_marginal_prices(_zone_solve(net); ports=_ZONE_PORTS)
    @test all(p -> p.status == :indeterminate,
        filter(p -> p.component_type == :ibr, loaded.port_prices))

    # Loads to earth. `fixed` says whether they fix the island: equal powers on
    # three balanced phases do not respond to a small common shift. Unequal
    # powers do, and so does a balanced load whose current follows the voltage.
    star = ["a", "b", "c"]
    # These two fix the island only weakly: solved in SI, the prices are off by up
    # to 1e-5 and 6e-5. With the other loads it is less than 4e-6.
    lone = _zone_load(["a"], "SINGLE_PHASE", [1000.0]; model="constant_impedance")
    nearly_equal = _zone_load(star, "WYE", [1000.0, 1000.0, 990.0])
    for (load, fixed) in (
            (lone, true),
            (_zone_load(["a", "b"], "WYE", fill(1000.0, 2)), true),
            (_zone_load(star, "WYE", fill(1000.0, 3)), false),
            (_zone_load(star, "WYE", [1000.0, 700.0, 400.0]), true),
            (nearly_equal, true),
            (_zone_load(star, "WYE", fill(1000.0, 3); model="constant_current"), true),
            (_zone_load(star, "WYE", fill(1000.0, 3); model="constant_impedance"), true))
        net = _zone_net("it_delta_island_unreferenced")
        net["load"]["earth"] = load
        fixed && _zone_bounded!(net, 400.0)
        report = _zone_invariant(net, _ZONE_PORTS;
            solution_port=allequal(load["p_nom"]) ? nothing : "it1:a-earth",
            si_rtol=load in (lone, nearly_equal) ? ZONE_WEAK_SI_RTOL : ZONE_START_RTOL)
        @test isempty(report.indeterminate_node_duals) == fixed
        @test (_zone_probe(report, "it1:b-earth").status == :assessed) == fixed
        @test _zone_probe(report, "it1:a-b").status == :assessed
    end

    # A constant power whose current only a generator of free power returns. The
    # generator absorbs a common shift, so nothing fixes the island. Two such
    # loads on one phase act as one.
    for at in (["it1"], ["it0", "it1"])
        net = _zone_bounded!(_zone_net("it_delta_island_unreferenced"), 300.0)
        for bus in at
            net["load"]["earth_$bus"] = merge(_zone_load(["a"], "SINGLE_PHASE", [1000.0]),
                Dict{String,Any}("bus" => bus))
        end
        net["generator"] = Dict{String,Any}("g" => Dict{String,Any}(
            "bus" => "it1", "terminal_map" => ["b"], "configuration" => "SINGLE_PHASE",
            "p_min" => [-5000.0], "p_max" => [5000.0],
            "q_min" => [-5000.0], "q_max" => [5000.0], "cost" => [_ZONE_COST]))
        report = opf_marginal_prices(_zone_solve(net); ports=_ZONE_PORTS)
        @test length(report.indeterminate_node_duals) == 6
        for port in report.port_prices
            port.terminal_to === nothing && @test port.status == :indeterminate
        end
        # Without the generator the model has no solution. Whether Ipopt still
        # reports one, with a voltage to earth far off, depends on the platform.
        # If it does, the ports to earth must not be priced; if not, there is no
        # report to judge.
        delete!(net, "generator")
        foreach(bus -> delete!(bus, "v_max"), (net["bus"]["it0"], net["bus"]["it1"]))
        report = opf_marginal_prices(_zone_solve(net; shift=30.0); ports=_ZONE_PORTS)
        if isempty(report.port_prices)
            @test report.status == :inapplicable
        else
            @test all(p -> p.terminal_to !== nothing || p.status == :indeterminate,
                report.port_prices)
        end
    end

    # The same rule fixes a neutral that is not earthed to the phases, or not.
    for (p, fixed) in ((fill(1000.0, 3), false), ([1000.0, 700.0, 400.0], true))
        net = _zone_net("it_delta_island_unreferenced")
        push!(net["bus"]["it1"]["terminal_names"], "n")
        net["load"]["star"] = _zone_load(["a", "b", "c", "n"], "WYE", p)
        fixed && _zone_bounded!(net, 400.0; to="vpn_max")
        report = _zone_invariant(net, [("it1", "a", "n"); _ZONE_PORTS];
            solution_port=allequal(p) ? nothing : "it1:a-n", pin=("it1",))
        coils = filter(p -> p.component_id == "star", report.port_prices)
        for port in [coils; _zone_probe(report, "it1:a-n")]
            @test (port.status == :assessed) == fixed
        end
        @test sort([f.detail["n_terminals"] for f in _zone_findings(report)]) ==
              (fixed ? [7] : [1, 6])
        @test _zone_probe(report, "it1:a-earth").status == :indeterminate
    end
end

@testset "zone without a voltage reference: order of the data" begin
    # The verdict on a block of zones does not depend on how its coils are listed
    # or which way they point. The responses run from nearly canceling to not.
    ext = Base.get_extension(BMOPFTools, :BMOPFOpfExt)
    u, turn = 230.0, cis(2pi / 3)
    coil(a, b, s, angle) = (a, b, ext._coil_shift_response(u * angle, s, 0.0im),
                            conj(s / (u * angle)))
    flip((a, b, response, current)) = (b, a, response, -current)
    verdicts = map((0.0, 0.05, 0.1, 0.15, 0.2, 0.3, 0.6)) do unequal
        star(a, b, size) = [coil(a, b, size * (1 + unequal * (k == 1)), turn^k) for k in 0:2]
        links = [star(1, 2, 1000.0); star(2, 3, 40.0); star(1, 3, 5000.0)]
        renumber(p, (a, b, response, current)) = (p[a], p[b], response, current)
        found = [ext._block_is_fixed([renumber(p, isodd(k) ? flip(l) : l)
                                      for (k, l) in enumerate(circshift(links, n))])
                 for p in ((1, 2, 3), (2, 3, 1), (3, 1, 2), (2, 1, 3)) for n in 0:8]
        @test allequal(found)
        first(found)
    end
    @test !first(verdicts) && last(verdicts)

    # The report of a network whose tables are rebuilt in another order, with
    # other element names, marks the same terminals and ports.
    base = _zone_net("it_delta_island_unreferenced")
    push!(base["bus"]["it1"]["terminal_names"], "n")
    base["load"]["star"] = _zone_load(["a", "b", "c", "n"], "WYE", fill(1000.0, 3))
    function reordered(net, prefix)
        copied = deepcopy(net)
        for table in ("line", "load")
            copied[table] = Dict{String,Any}("$prefix$id" => net[table][id]
                for id in sort!(collect(keys(net[table])); rev=true))
        end
        copied["bus"] = sizehint!(Dict{String,Any}(), 200)
        foreach(id -> copied["bus"][id] = deepcopy(net["bus"][id]),
                sort!(collect(keys(net["bus"])); rev=true))
        return copied
    end
    function marks(net)
        report = opf_marginal_prices(_zone_solve(net; pin=("it1",)); ports=[("it1", "a", "n"); _ZONE_PORTS])
        return (sort!(collect(keys(report.indeterminate_node_duals))),
            [f.detail["terminals"] for f in _zone_findings(report)],
            sort!([(p.component_type, p.coil, p.terminal_from, something(p.terminal_to, ""),
                    p.status) for p in report.port_prices]))
    end
    expected = marks(base)
    @test length.(expected[2]) == [6, 1]
    for prefix in ("", "z", "7_", "long prefix ")
        @test marks(reordered(base, prefix)) == expected
    end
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
        _zone_solve(net; hook=ctx -> resistor!(ctx, "a", "b"), pin=("it1",));
        ports=_ZONE_PORTS)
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
    report = opf_marginal_prices(_zone_solve(net; hook=paired!, pin=("it1",));
        ports=_ZONE_PORTS)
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
    for (hook, sizes, pin) in ((nothing, [6, 6], ("it1", "zit1")), (link!, [12], ("it1",)))
        report = opf_marginal_prices(_zone_solve(twin; hook, pin); ports=_ZONE_PORTS)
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
        "print_level" => 0, "tol" => ZONE_SOLVER_TOL, "perturb_always_cd" => "yes")
    # The unit is dearer than the source and, alone, has no return path.
    single = solve_opf(net; optimizer, marginal_prices=true,
        model_hook! = ctx -> _zone_pin!(ctx, "it1", 0.0))
    several = BMOPFTools.solve_multiperiod_opf([net, net]; optimizer,
        model_hook! = (ctx, k) -> _zone_pin!(ctx, "it1", 0.0),
        duration_hours=[1.0, 2.0], marginal_prices=true)
    @test length(several["periods"]) == 2
    for result in [single; several["periods"]]
        prices = JSON3.read(JSON3.write(result["marginal_prices"]))
        @test prices.node_dual.it1.a.status == "indeterminate"
        @test occursin("relative to earth", prices.node_dual.it1.a.reason)
        @test prices.node_dual.mv.a.status == "assessed"
        @test isempty(prices.node_dual.mv.a.reason)
        port(kind) = first(p for p in prices.port if p.component_type == kind)
        @test port("generator").status == "indeterminate"
        @test port("generator").active_price === nothing
        @test occursin("relative to earth", port("generator").reason)
        @test port("load").status == "assessed" && isempty(port("load").reason)
        @test port("load").active_price ≈ _zone_closed_form().active rtol=ZONE_PRICE_RTOL
        @test count(f -> f.code == _ZONE_CODE, prices.findings) == 1
    end
end

# ── Zones that are only weakly tied to earth ─────────────────────────────────
# The island with line capacitance is symmetric under a rotation of the phases, so
# its price to earth is the pair price, for any size of the capacitance.

function _zone_capacitive(scale)
    net = _zone_net("it_delta_island_capacitive")
    code = net["linecode"]["cable"]
    for key in collect(keys(code))
        startswith(key, "B_") && (code[key] *= scale)
    end
    return net
end
_weak_findings(report) = filter(f -> f.code == _WEAK_ZONE_CODE, report.findings)
_default_tol(options...) = ("tol" => ZONE_DEFAULT_TOL, options...)

# The complex price to earth at (`bus`, `t`) from the duals, whatever its status.
function _zone_raw_price(ctx, report, bus, t)
    u = complex(JuMP.value(ctx.vars[:vr][(bus, t)]), JuMP.value(ctx.vars[:vi][(bus, t)])) *
        BMOPFTools.opf_coordinate_bases(ctx, bus).voltage
    return 1000 * conj(report.node_duals[(bus, t)] / u)
end

@testset "weakly earthed zone: no wrong price to earth is assessed" begin
    closed = _zone_closed_form()
    expected = complex(closed.active, closed.reactive)
    settings = [("mumps_pivtol" => pivot, "mumps_scaling" => scaling,
                 "mumps_permuting_scaling" => 0, "mumps_pivot_order" => order)
                for pivot in (1e-6, 1e-3, 0.1) for scaling in (0, 77) for order in (4, 7)]
    n_assessed = Dict(true => 0, false => 0)
    worst = 0.0
    for options in settings, per_unit in (true, false), shift in (0.0, 30.0)
        ctx = _zone_solve(_zone_net("it_delta_island_capacitive"); per_unit, shift,
                          options=_default_tol(options...))
        report = opf_marginal_prices(ctx; ports=_ZONE_PORTS)
        raw = _zone_raw_price(ctx, report, "it1", "a")
        error = abs(raw / expected - 1)
        worst = max(worst, error)
        port = _zone_probe(report, "it1:a-earth")
        @test report.status == port.status
        if port.status == :assessed
            n_assessed[per_unit] += 1
            @test error <= ZONE_EARTH_PRICE_RTOL
            @test isempty(_weak_findings(report)) && isempty(report.indeterminate_node_duals)
        else
            @test port.active_price === nothing && port.reactive_price === nothing
            @test occursin("weakly tied", port.reason) && occursin("it0.a", port.reason)
            detail = only(_weak_findings(report)).detail
            # The first-order estimate of the error is the error.
            @test detail["error_at_solution"] ≈ error rtol=ZONE_ESTIMATE_RTOL atol=ZONE_ESTIMATE_ATOL
            @test detail["price_error_estimate"] > ZONE_EARTH_PRICE_RTOL
            @test length(report.indeterminate_node_duals) == 6
        end
        # Prices inside the zone are not touched.
        pair = _zone_probe(report, "it1:a-b")
        @test pair.status == :assessed
        @test pair.active_price ≈ closed.active rtol=ZONE_PRICE_RTOL
        @test isempty(_zone_findings(report))
    end
    # In SI the tolerance permits an error of 1.5 %, whatever the run left of it.
    @test n_assessed[false] == 0 && n_assessed[true] > 0
    # How wrong the worst price is depends on the platform (up to 1.6 % in 576 runs in
    # SI), but some error is above the absolute part of the comparison.
    @test worst > 10 * ZONE_ESTIMATE_ATOL

    # At a smaller solver tolerance the price is established, in both.
    for per_unit in (true, false)
        report = opf_marginal_prices(
            _zone_solve(_zone_net("it_delta_island_capacitive"); per_unit); ports=_ZONE_PORTS)
        @test report.status == :assessed && isempty(_weak_findings(report))
    end
    # The tolerance on the price is the caller's.
    ctx = _zone_solve(_zone_net("it_delta_island_capacitive"); per_unit=false,
                      options=_default_tol())
    @test opf_marginal_prices(ctx; ports=_ZONE_PORTS).status == :indeterminate
    loose = opf_marginal_prices(ctx; ports=_ZONE_PORTS, earth_price_tolerance=0.1)
    @test loose.status == :assessed && isempty(_weak_findings(loose))
    @test_throws ArgumentError opf_marginal_prices(ctx; earth_price_tolerance=0.0)
    # Without a port to earth the duals are still marked, and the report stands.
    report = opf_marginal_prices(ctx)
    @test report.status == :assessed && report.settlement["status"] == "complete"
    unaffected = only(_weak_findings(report))
    affected = only(_weak_findings(opf_marginal_prices(ctx; ports=_ZONE_PORTS)))
    @test unaffected.detail["n_unpriced_ports"] == 0
    @test affected.detail["n_unpriced_ports"] == count(p -> p[3] === nothing, _ZONE_PORTS)
    @test unaffected.detail["price_error_estimate"] == affected.detail["price_error_estimate"]
    # The two cases are not described in the same words.
    @test unaffected.message != affected.message
    @test length(report.indeterminate_node_duals) == 6
end

# Settings of the linear solver that leave residuals of very different size.
const _ZONE_MUMPS = [("mumps_pivtol" => pivot, "mumps_scaling" => scaling,
                      "mumps_permuting_scaling" => permuting, "mumps_pivot_order" => order)
    for (pivot, scaling, permuting, order) in
        ((1e-6, 77, 7, 7), (0.0, 0, 0, 0), (0.0, 77, 7, 7), (1e-3, 0, 7, 2), (0.1, 8, 5, 4))]

# Whether the solver failed, which a platform may do with any setting but the first, a
# usual one.
_zone_unsolved(report, options) =
    options != first(_ZONE_MUMPS) && report.status == :inapplicable

# Phase a of the island is held at earth potential through `n` lines in series that
# carry no current, so the price from b to earth is that of the pair b-a.
function _zone_tied(ohms; n=1)
    net = _zone_net("it_delta_island_unreferenced")
    net["linecode"]["resistor"] =
        Dict{String,Any}("R_series_1_1" => ohms, "X_series_1_1" => 0.0)
    from = ("it1", "a")
    for k in 1:n
        net["bus"]["tie$k"] = Dict{String,Any}("terminal_names" => ["n"])
        net["line"]["tie$k"] = Dict{String,Any}("bus_from" => from[1], "bus_to" => "tie$k",
            "terminal_map_from" => [from[2]], "terminal_map_to" => ["n"],
            "linecode" => "resistor", "length" => 1.0)
        from = ("tie$k", "n")
    end
    net["bus"]["tie$n"]["perfectly_grounded_terminals"] = ["n"]
    return net
end

@testset "weakly earthed zone: earthed through lines in series" begin
    closed = _zone_closed_form()
    expected = complex(closed.active, closed.reactive)
    # The first three are firm ties, whatever the units. The path impedance counts: the
    # last two have no line above 100 Ω.
    for (n, ohms, refused_si, refused_pu) in ((1, 1.0, false, false), (2, 6.0, false, false),
            (20, 9.0, false, false), (110, 99.0, true, nothing), (1000, 90.0, true, nothing)),
            per_unit in (true, false), options in (n > 500 ? _ZONE_MUMPS[1:3] : _ZONE_MUMPS)
        ctx = _zone_solve(_zone_tied(ohms; n); per_unit, options=_default_tol(options...))
        report = opf_marginal_prices(ctx; ports=_ZONE_PORTS)
        _zone_unsolved(report, options) && continue
        port = _zone_probe(report, "it1:b-earth")
        refused = port.status == :indeterminate
        wanted = per_unit ? refused_pu : refused_si
        wanted === nothing || @test refused == wanted
        error = abs(_zone_raw_price(ctx, report, "it1", "b") / expected - 1)
        @test refused || error <= ZONE_EARTH_PRICE_RTOL
        # One Finding for the zone, however many lines tie it.
        @test length(_weak_findings(report)) <= 1
        @test !refused || length(_weak_findings(report)) == 1
        @test _zone_probe(report, "it1:a-b").status == :assessed
        @test isempty(_zone_findings(report))
    end
end

@testset "weakly earthed zone: path impedance in ohms" begin
    extension = Base.get_extension(BMOPFTools, :BMOPFOpfExt)
    n, ohms = 20, 9.0
    for (per_unit, s_base) in ((false, 1e6), (true, 1e4), (true, 1e6), (true, 1e8))
        ctx = build_opf_model(_zone_tied(ohms; n); per_unit, s_base)
        JuMP.set_silent(BMOPFTools.opf_model(ctx))
        optimize_opf!(ctx)
        voltage = extension._terminal_voltage(ctx)
        ties = extension._tie_structure(ctx, voltage)
        # Lines add up from the earthed end. Those within 10 Ω of it are rigid.
        zone = only(ties.zones)
        @test !(("tie$n", "n") in zone) && !(("tie$(n - 1)", "n") in zone)
        @test ("tie$(n - 2)", "n") in zone && ("it1", "a") in zone
        # The source is on the other side of an isolating transformer.
        @test all(node -> node[1] != "mv", zone)
        root = first(zone)
        @test root[1] in ("it0", "it1")
        # Inside the zone the lines add up from the root, which is on the island. The
        # last member of the zone is n - 2 lines away from phase a.
        spread = ties.impedance[("tie$(n - 2)", "n")] - ties.impedance[("it1", "a")]
        @test spread ≈ (n - 2) * ohms rtol=ZONE_PRICE_RTOL
        @test extension._rigidly_tied(ties, ("it1", "a"), ("it1", "b"))
        @test !extension._rigidly_tied(ties, ("it1", "a"), nothing)
        # The verdict on two lines of 6 Ω does not depend on the base either.
        firm = build_opf_model(_zone_tied(6.0; n=2); per_unit, s_base)
        JuMP.set_silent(BMOPFTools.opf_model(firm))
        optimize_opf!(firm)
        report = opf_marginal_prices(firm; ports=_ZONE_PORTS)
        @test _zone_probe(report, "it1:b-earth").status == :assessed
        @test isempty(_weak_findings(report)) && isempty(report.indeterminate_node_duals)
    end
end

@testset "weakly earthed zone: tied through the leakage of a winding" begin
    # Phase a of an unloaded island is earthed, and b is held by the winding alone. No
    # current flows and nothing is lost, so every price is the tariff.
    tariff = 0.3
    for (ohms, firm) in ((1.0, true), (1e8, false)), per_unit in (true, false),
            options in _ZONE_MUMPS
        net = _zone_net("it_delta_island_unreferenced")
        delete!(net, "load")
        winding = net["transformer"]["wye_delta"]["iso"]
        winding["x_series_to"] = ohms
        net["bus"]["it1"]["perfectly_grounded_terminals"] = ["a"]
        ctx = _zone_solve(net; per_unit, options=_default_tol(options...))
        report = opf_marginal_prices(ctx; ports=[("it1", "b", nothing), ("it1", "b", "a")])
        _zone_unsolved(report, options) && continue
        for id in ("it1:b-earth", "it1:b-a")
            port = _zone_probe(report, id)
            @test (port.status == :assessed) == firm
            firm && @test port.active_price ≈ tariff rtol=ZONE_EARTH_PRICE_RTOL
        end
        @test length(_weak_findings(report)) == !firm
    end
end

@testset "weakly earthed zone: a current that the model leaves free" begin
    # A generator between the phases supplies what the current limit of the cable does
    # not let through. A current that circulates in its three coils changes no
    # equation and no cost, so the optimality conditions are singular in it. The
    # marginal unit is the generator at the bus of the port: the price is its cost.
    cost = 0.6
    net = _zone_net("it_delta_island_capacitive")
    net["linecode"]["cable"]["i_max"] = fill(32.0, 3)
    net["generator"] = Dict{String,Any}("local" => Dict{String,Any}(
        "bus" => "it1", "terminal_map" => ["a", "b", "c"], "configuration" => "DELTA",
        "p_min" => zeros(3), "p_max" => fill(8000.0, 3),
        "q_min" => fill(-3000.0, 3), "q_max" => fill(3000.0, 3), "cost" => fill(cost, 3)))
    # Its reactive output is free and costs nothing, so the reactive price is zero.
    n_assessed = 0
    for per_unit in (true, false), options in _ZONE_MUMPS
        ctx = _zone_solve(deepcopy(net); per_unit, options)
        report = opf_marginal_prices(ctx; ports=_ZONE_PORTS)
        _zone_unsolved(report, options) && continue
        # With some settings the solver stops at its acceptable level, and prices are off
        # by some 0.1 %. Which ones depends on the platform. The port is judged by its
        # own error, not by a larger one elsewhere in the zone, so it is refused only
        # if its price is wrong or the error could not be computed.
        error = abs(_zone_raw_price(ctx, report, "it1", "a") / cost - 1)
        port = _zone_probe(report, "it1:a-earth")
        if port.status == :assessed
            n_assessed += 1
            @test error <= ZONE_EARTH_PRICE_RTOL
            @test !haskey(report.indeterminate_node_duals, ("it1", "a"))
        else
            @test error >= (1 - ZONE_ESTIMATE_RTOL) * ZONE_EARTH_PRICE_RTOL ||
                only(_weak_findings(report)).detail["not_computed"] !== nothing
        end
    end
    @test n_assessed > 0
    # A solve to a smaller tolerance is accurate, and so is the estimate of its error.
    for per_unit in (true, false)
        ctx = _zone_solve(deepcopy(net); per_unit, options=("tol" => 1e-11,))
        report = opf_marginal_prices(ctx; ports=_ZONE_PORTS, earth_price_tolerance=1e-12)
        error = abs(_zone_raw_price(ctx, report, "it1", "a") / cost - 1)
        @test only(_weak_findings(report)).detail["error_at_solution"] ≈ error atol=ZONE_ESTIMATE_ATOL
    end
end

@testset "weakly earthed zone: status against the admittance to earth" begin
    scales = exp10.(4:-1:-5)
    for per_unit in (true, false)
        reports = map(scales) do scale
            ctx = _zone_solve(_zone_capacitive(scale); per_unit, options=_default_tol())
            report = opf_marginal_prices(ctx; ports=_ZONE_PORTS)
            (scale, report)
        end
        # With almost no tie the model is almost singular, and a solve may fail.
        @test all(((scale, report),) -> scale < 1e-3 || !isempty(report.port_prices), reports)
        filter!(((_, report),) -> !isempty(report.port_prices), reports)
        assessed = [_zone_probe(r, "it1:a-earth").status == :assessed for (_, r) in reports]
        # Assessed where the tie is firm, not where it is weak, with one change.
        @test first(assessed) && !last(assessed)
        @test issorted(assessed; rev=true)
        # A firm tie raises nothing at all.
        @test isempty(first(reports)[2].findings)
        for ((_, report), ok) in zip(reports, assessed)
            port = _zone_probe(report, "it1:a-earth")
            @test report.status == port.status
            @test length(_weak_findings(report)) == !ok
            pair = _zone_probe(report, "it1:a-b")
            ok && @test abs(port.active_price - pair.active_price) <=
                        ZONE_EARTH_PRICE_RTOL * pair.active_price
        end
        # The permitted residuals r on the voltages of N = 6 terminals add up to √N r,
        # and the capacitance Y of both line ends (3 × 2 × 50 nS/m × 80 m) balances it.
        # The solves are accurate, so that the duals of the three phases have one size,
        # and the tolerance on the price is one that none of them meets.
        for scale in (10.0, 1.0, 0.1)
            ctx = _zone_solve(_zone_capacitive(scale); per_unit)
            report = opf_marginal_prices(ctx; ports=_ZONE_PORTS, earth_price_tolerance=1e-10)
            base = BMOPFTools.opf_coordinate_bases(ctx, "it1").voltage
            residual = sqrt(6) * ZONE_SOLVER_TOL / base
            admittance = 6 * 50e-9 * 80 * scale
            @test only(_weak_findings(report)).detail["error_at_solver_tolerance"] ≈
                residual / (admittance * abs(report.node_duals[("it1", "a")])) rtol=ZONE_AMPLIFICATION_RTOL
        end
        # With no tie the zone is open. It is then reported as that and nothing else.
        open = opf_marginal_prices(
            _zone_solve(_zone_capacitive(0.0); per_unit, pin=("it1",)); ports=_ZONE_PORTS)
        @test isempty(_weak_findings(open)) && length(_zone_findings(open)) == 1
        @test _zone_probe(open, "it1:a-earth").status == :indeterminate
        @test length(open.indeterminate_node_duals) == 6
    end
    # Systems earthed through electrodes and neutral conductors stay as they were.
    for name in ("au_men_four_wire", "eu_tn_four_wire", "na_mgn_split_phase",
                 "na_high_leg_open_delta", "jp_three_wire_v_connection"),
            per_unit in (true, false)
        report = opf_marginal_prices(
            _zone_solve(_zone_net(name); per_unit, options=_default_tol()))
        @test isempty(_weak_findings(report))
    end
end

@testset "weakly earthed zone: ties through loads" begin
    # A resistance from one phase to earth holds that phase at earth potential, so the
    # price from b to earth is that of the pair b-a. At 1 W it conducts about as much
    # as the cable capacitance above, and per unit can settle the price.
    expected = _zone_closed_form().active
    for (watts, per_unit) in ((1.0, true), (1.0, false), (1e-2, true), (1e-2, false))
        net = _zone_net("it_delta_island_unreferenced")
        net["load"]["earth"] = _zone_load(["a"], "SINGLE_PHASE", [watts];
                                          model="constant_impedance")
        ctx = _zone_solve(net; per_unit, options=_default_tol())
        report = opf_marginal_prices(ctx; ports=_ZONE_PORTS)
        port = _zone_probe(report, "it1:b-earth")
        refused = port.status == :indeterminate
        @test refused || (per_unit && watts == 1.0)
        refused || @test port.active_price ≈ expected rtol=ZONE_EARTH_PRICE_RTOL
        @test _zone_probe(report, "it1:a-b").status == :assessed
        @test length(_weak_findings(report)) == refused && isempty(_zone_findings(report))
    end

    # A star point held by three resistances, in an island that is open. The
    # star point is weakly tied to the phases, and neither is tied to earth. Each
    # port is refused for its own reason.
    net = _zone_net("it_delta_island_unreferenced")
    push!(net["bus"]["it1"]["terminal_names"], "n")
    ports = [("it1", "a", "n"); _ZONE_PORTS]
    for (watts, weak) in ((1e-3, true), (1000.0, false))
        net["load"]["star"] = _zone_load(["a", "b", "c", "n"], "WYE", fill(watts, 3);
                                         model="constant_impedance")
        ctx = _zone_solve(net; pin=("it1",),
            options=_default_tol("perturb_always_cd" => "yes"))
        report = opf_marginal_prices(ctx; ports)
        to_star = _zone_probe(report, "it1:a-n")
        @test to_star.status == (weak ? :indeterminate : :assessed)
        weak && @test occursin("weakly tied", to_star.reason)
        @test occursin("relative to earth", _zone_probe(report, "it1:a-earth").reason)
        @test _zone_probe(report, "it1:a-b").status == :assessed
        @test length(_zone_findings(report)) == 1 && length(_weak_findings(report)) == weak
    end
end

@testset "weakly earthed zone: model that cannot be differentiated twice" begin
    # An operator without second derivatives, in a row that never binds.
    function opaque!(ctx)
        model = BMOPFTools.opf_model(ctx)
        square_sum(x, y) = x^2 + y^2
        JuMP.@operator(model, zone_square_sum, 2, square_sum)
        v = (ctx.vars[:vr][("it1", "a")], ctx.vars[:vi][("it1", "a")])
        JuMP.@constraint(model, zone_square_sum(v...) <= 1e6)
    end
    for (scale, firm) in ((1.0, false), (1e4, true))
        report = opf_marginal_prices(_zone_solve(_zone_capacitive(scale); hook=opaque!,
            options=_default_tol()); ports=_ZONE_PORTS)
        @test (_zone_probe(report, "it1:a-earth").status == :assessed) == firm
        @test length(_weak_findings(report)) == !firm
        firm && continue
        detail = only(_weak_findings(report)).detail
        @test occursin("second derivatives", detail["not_computed"])
        @test detail["price_error_estimate"] === nothing
        @test !isempty(JSON3.write(detail))
    end
end

@testset "weakly earthed zone: result dictionaries" begin
    # A small load from one phase to earth makes a device port that is refused.
    net = _zone_net("it_delta_island_capacitive")
    net["load"]["sensor"] = _zone_load(["a"], "SINGLE_PHASE", [0.5]; model="constant_impedance")
    optimizer = optimizer_with_attributes(Ipopt.Optimizer, "print_level" => 0,
                                          "tol" => ZONE_DEFAULT_TOL)
    single = solve_opf(net; optimizer, per_unit=false, marginal_prices=true)
    several = BMOPFTools.solve_multiperiod_opf([net, net]; optimizer, per_unit=false,
        duration_hours=[1.0, 2.0], marginal_prices=true)
    for result in [single; several["periods"]]
        prices = JSON3.read(JSON3.write(result["marginal_prices"]))
        @test prices.status == "indeterminate" && occursin("weakly earthed", prices.reason)
        finding = only(f for f in prices.findings if f.code == _WEAK_ZONE_CODE)
        @test finding.severity == "WARNING"
        @test finding.detail.n_unpriced_ports == 1 && finding.detail.n_terminals == 6
        @test finding.detail.price_error_estimate ==
              max(finding.detail.error_at_solution, finding.detail.error_at_solver_tolerance)
        @test finding.detail.price_error_estimate > finding.detail.earth_price_tolerance
        @test finding.detail.solver_tolerance == ZONE_DEFAULT_TOL
        @test finding.detail.not_computed === nothing
        @test prices.node_dual.it1.a.status == "indeterminate"
        @test occursin("weakly tied", prices.node_dual.it1.a.reason)
        @test prices.node_dual.mv.a.status == "assessed"
        sensor = only(p for p in prices.port if p.component_id == "sensor")
        @test sensor.status == "indeterminate" && sensor.active_price === nothing
    end
end
