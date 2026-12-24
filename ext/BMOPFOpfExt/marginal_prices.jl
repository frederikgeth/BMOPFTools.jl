# Marginal prices of power from the duals of the KCL rows.
#
# The KCL rows are written in current, and a device draws power between two
# terminals of a bus rather than from a node to ground. Both are handled by
# keeping the complex KCL dual μ per (bus, terminal) as the primitive and
# pricing power on a terminal pair (a port):
#
#     π_P + j π_Q = conj((μ_a − μ_b) / (U_a − U_b))
#
# A KCL row is `Σ currents into the node == 0`. Raising its right-hand side by ε
# means ε more current leaves the node through an unmodeled element, so for a
# minimization the dual is the marginal objective change per unit of current
# withdrawn. A constant-power withdrawal ΔS across (a, b) draws
# ΔI = conj(ΔS / U_ab) out of a and returns it into b, which gives the expression
# above. It is the stationarity condition of a device current variable, so it
# equals the dual of an explicit `P == Re(U conj I)` row where one exists.

# ── Port ledger ─────────────────────────────────────────────────────────────
# Device builders record each coil's terminal pair next to its KCL stamp, so the
# pricing pass reads the connection the model was built with instead of deriving
# it a second time.

const _PORT_LEDGER_KEY = :BMOPFToolsDevicePorts

struct _DevicePort
    kind::Symbol
    id::String
    coil::Int
    bus::String
    terminal_from::String
    terminal_to::Union{String,Nothing}
    cr
    ci
    # +1: the coil current flows from `terminal_from` to `terminal_to` through
    # the device (a load). −1: the device injects at `terminal_from`.
    withdrawal_sign::Int
    # `:ac`, or `:dc` for a port of the DC network: `bus` is then a `dc_bus`,
    # `cr` is the port current and `ci` is unused.
    domain::Symbol
end

# A builder called without a context (a bare model, as in unit tests) has
# nowhere to record a port and nothing that will read one.
_record_port!(::Nothing, args...) = nothing

function _record_port!(ctx, kind::Symbol, id, coil::Integer, bus, terminal_from,
                       terminal_to, cr, ci, withdrawal_sign::Integer;
                       domain::Symbol=:ac)
    ledger = get!(() -> Dict{Tuple{Symbol,String,Int},_DevicePort}(),
                  ctx.extension_state, _PORT_LEDGER_KEY)
    ledger[(kind, String(id), Int(coil))] = _DevicePort(
        kind, String(id), Int(coil), String(bus), String(terminal_from),
        terminal_to === nothing ? nothing : String(terminal_to),
        cr, ci, Int(withdrawal_sign), domain)
    return nothing
end

# Registered power rows whose dual is the port price directly. A load's rows are
# `P_tot == rhs` and `Q_tot == rhs` in the bus power base.
const _PORT_POWER_ROWS = Dict{Symbol,Tuple{Symbol,Symbol}}(
    :load => (:load_power_real, :load_power_imag),
)
# No such check is made for generators and IBRs: their cost is written on the
# same coil current, so the dual of an IBR power-link row is the port price
# less the device's own cost, and a current limit on the coil shifts it again.

# Ratio of a load coil's delivered power to its nominal power at the solved
# voltage, as (active, reactive). The voltage laws are linear in the nominal
# power, so the ratio is the law of a unit load. `voltage` is in the working
# unit of the context's network.
function _load_nominal_ratio(ctx::OpfContext, id::String, coil::Int, voltage::Float64)
    load = ctx.net["load"][id]
    get(load, "model", "constant_power") == "constant_power" && return (1.0, 1.0)
    unit = copy(load)
    unit["p_nom"] = ones(length(load["p_nom"]))
    unit["q_nom"] = ones(length(load["q_nom"]))
    net = copy(ctx.net)
    net["load"] = Dict{String,Any}(id => unit)
    component = BMOPFTools.load_components(net, id)[coil]
    power = BMOPFTools.load_power(component, voltage)
    return (real(power), imag(power))
end

const _PRICE_SECTION = :marginal_prices

_price_finding(severity, code, message; component_type::Symbol=:network,
               component_id=nothing, detail=nothing) =
    BMOPFTools.Finding(severity, code, _PRICE_SECTION, component_type,
                       component_id, message, detail)

# A registered generation-cost expression says what the cost is, not what was
# minimized: a staged caller can scale it, add to it, or sum several snapshots.
# The objective is the generation cost only if it is that expression.
# A context built into a shared objective cannot be compared with that
# objective directly; its builder records the kind instead (see
# `solve_multiperiod_opf`, which records `:generation_cost` when each period
# enters only through its duration-weighted generation cost).
const _OBJECTIVE_KIND_KEY = :BMOPFToolsObjectiveKind

function _price_objective_kind(ctx::OpfContext)
    recorded = get(ctx.extension_state, _OBJECTIVE_KIND_KEY, nothing)
    recorded === nothing || return recorded::Symbol
    families = Set(key.family for key in keys(ctx.objects)
                   if key.kind == :objective)
    :composed in families && return :composed
    cost = get(ctx.objects, _GENERATION_COST_KEY, nothing)
    cost isa JuMP.AbstractJuMPScalar || return :custom
    same = try
        JuMP.isequal_canonical(JuMP.objective_function(ctx.model, typeof(cost)), cost)
    catch err
        _rethrow_fatal(err)
        false
    end
    return same ? :generation_cost : :custom
end

function _wants_marginal_prices(option)
    option isa Bool && return option
    option === :decomposed && return true
    throw(ArgumentError(
        "marginal_prices must be true, false, or :decomposed; got $(repr(option))"))
end

const _NO_DECOMPOSITION = Dict{String,Any}("status" => "not_requested")

function _inapplicable_price_report(status, objective_kind, reason)
    finding = _price_finding(BMOPFTools.INFO, "I.PRICE.NOT_APPLICABLE",
        "Marginal prices were not computed: $reason";
        detail=Dict{String,Any}("termination_status" => string(status)))
    return BMOPFTools.OpfMarginalPriceReport(
        :inapplicable, reason, string(status), objective_kind,
        Dict{Tuple{String,String},ComplexF64}(),
        Dict{Tuple{String,String},Float64}(), BMOPFTools.OpfPortPrice[],
        Dict{String,Any}(), Dict{String,Any}(), copy(_NO_DECOMPOSITION),
        [finding], Dict{Tuple{String,String},String}())
end

function _probe_ports(ports)
    ports === :devices && return Tuple{String,String,Union{String,Nothing}}[]
    ports isa AbstractVector || throw(ArgumentError(
        "ports must be :devices or a vector of (bus, terminal_a, terminal_b) tuples"))
    return map(ports) do port
        port isa Tuple && length(port) == 3 || throw(ArgumentError(
            "a probe port is a (bus, terminal_a, terminal_b) tuple; got $(repr(port))"))
        (String(port[1]), String(port[2]),
         port[3] === nothing ? nothing : String(port[3]))
    end
end

function _check_probe(ctx::OpfContext, bus, t_from, t_to)
    haskey(ctx.bus_terminals, bus) || throw(ArgumentError(
        "probe port names unknown bus '$bus'"))
    for t in (t_from, t_to)
        t === nothing || t in ctx.bus_terminals[bus] || throw(ArgumentError(
            "probe port names unknown terminal '$t' at bus '$bus'"))
    end
    return
end

# Both ends of every AC port of the report, as nodes; `nothing` is earth.
function _ac_port_ends(ledger, probes)
    # Typed: probes that all end at earth would otherwise give a vector that cannot
    # hold a port between two terminals.
    ends = Tuple{String,String,Union{String,Nothing}}[port for port in probes]
    ledger === nothing || append!(ends, ((port.bus, port.terminal_from, port.terminal_to)
        for port in values(ledger) if port.domain == :ac))
    return Tuple{Tuple{String,String},Union{Tuple{String,String},Nothing}}[
        ((bus, a), b === nothing ? nothing : (bus, b)) for (bus, a, b) in ends]
end

function BMOPFTools.opf_marginal_prices(ctx::OpfContext;
        ports=:devices, min_port_voltage::Real=0.1,
        active_tolerance::Real=1e-7, dual_tolerance::Real=1e-7,
        self_check_tolerance::Real=1e-6, decompose::Bool=false,
        decomposition_tolerance::Real=1e-7, settlement_tolerance::Real=1e-6,
        earth_price_tolerance::Real=1e-3)
    return _opf_marginal_prices(ctx; ports, min_port_voltage, active_tolerance,
        dual_tolerance, self_check_tolerance, decompose, decomposition_tolerance,
        settlement_tolerance, earth_price_tolerance)
end

# The active inequality rows of `model` whose multiplier vanishes, as the
# price report's sensitivity gate reads them. It scans every row of the model,
# so a caller pricing several contexts of one shared model computes it once
# and passes it to `_opf_marginal_prices` as `weak_activity`.
function _price_weak_activity(model; active_tolerance::Real=1e-7,
                              dual_tolerance::Real=1e-7)
    _, _, weak, _, _, _ = _constraint_activity(model;
        active_tolerance=Float64(active_tolerance),
        transition_tolerance=max(1e-5, 10 * Float64(active_tolerance)),
        dual_tolerance=Float64(dual_tolerance))
    return weak
end

# The solved voltage to earth of a terminal, in volts; zero where there is none.
function _terminal_voltage(ctx::OpfContext)
    vr = ctx.vars[:vr]; vi = ctx.vars[:vi]
    return (bus, terminal) -> haskey(vr, (bus, terminal)) ?
        complex(JuMP.value(vr[(bus, terminal)]), JuMP.value(vi[(bus, terminal)])) *
            BMOPFTools.opf_physical_scale(ctx, :V; bus=bus) : zero(ComplexF64)
end

function _opf_marginal_prices(ctx::OpfContext;
        ports=:devices, min_port_voltage::Real=0.1,
        active_tolerance::Real=1e-7, dual_tolerance::Real=1e-7,
        self_check_tolerance::Real=1e-6, decompose::Bool=false,
        decomposition_tolerance::Real=1e-7, settlement_tolerance::Real=1e-6,
        earth_price_tolerance::Real=1e-3,
        weak_activity::Union{Vector{String},Nothing}=nothing,
        optimality=nothing)
    ctx.lifecycle[] == :kcl_finalized || throw(ArgumentError(
        "opf_marginal_prices needs the KCL rows; call enforce_kcl! and solve first"))
    0.0 < min_port_voltage < 1.0 || throw(ArgumentError(
        "min_port_voltage must lie strictly between 0 and 1"))
    0.0 <= settlement_tolerance < 1.0 || throw(ArgumentError(
        "settlement_tolerance must lie in [0, 1)"))
    0.0 < earth_price_tolerance < 1.0 || throw(ArgumentError(
        "earth_price_tolerance must lie strictly between 0 and 1"))
    probes = _probe_ports(ports)
    model = ctx.model
    status = JuMP.termination_status(model)
    objective_kind = _price_objective_kind(ctx)

    # ── Applicability ───────────────────────────────────────────────────────
    status in (MOI.OPTIMAL, MOI.LOCALLY_SOLVED, MOI.ALMOST_OPTIMAL,
               MOI.ALMOST_LOCALLY_SOLVED) ||
        return _inapplicable_price_report(status, objective_kind,
            "the model is not solved to a locally optimal point")
    sense = JuMP.objective_sense(model)
    sense == MOI.FEASIBILITY_SENSE &&
        return _inapplicable_price_report(status, objective_kind,
            "the model has no objective")
    has_duals = try
        JuMP.has_duals(model)
    catch err
        _rethrow_fatal(err)
        false
    end
    has_duals || return _inapplicable_price_report(status, objective_kind,
        "the solver returned no duals")
    any(v -> JuMP.is_binary(v) || JuMP.is_integer(v), JuMP.all_variables(model)) &&
        return _inapplicable_price_report(status, objective_kind,
            "the model has discrete variables")
    nonunique = _nonunique_multiplier_reason(model)
    nonunique === nothing ||
        return _inapplicable_price_report(status, objective_kind, nonunique)

    # Every dual is read through the shared physical-dual conversion
    # (`_physical_dual_factor`, see `opf_physical_dual`): ∂objective/∂rhs in SI.
    factor(family, index) = _physical_dual_factor(ctx,
        BMOPFTools.OpfModelKey(:constraint, family, index))
    voltage_scale(bus) = BMOPFTools.opf_physical_scale(ctx, :V; bus=bus)
    current_scale(bus) = BMOPFTools.opf_physical_scale(ctx, :A; bus=bus)

    # ── Node duals and voltages in physical units ───────────────────────────
    node_duals = Dict{Tuple{String,String},ComplexF64}()
    for key in keys(ctx.kcl_r)
        row_r = ctx.objects[BMOPFTools.OpfModelKey(:constraint, :kcl_r, key)]
        row_i = ctx.objects[BMOPFTools.OpfModelKey(:constraint, :kcl_i, key)]
        node_duals[(String(key[1]), String(key[2]))] = complex(
            factor(:kcl_r, key) * JuMP.dual(row_r),
            factor(:kcl_i, key) * JuMP.dual(row_i))
    end
    voltage = _terminal_voltage(ctx)
    # Zones whose KCL duals carry an undetermined common constant.
    floating = _floating_zones(ctx, voltage)
    indeterminate_node_duals = Dict{Tuple{String,String},String}(
        node => floating.reasons[k] for (node, k) in floating.index
        if haskey(node_duals, node))
    # The voltage every port at a bus is judged against: the largest that is
    # defined there. That is a voltage to earth for a terminal outside every
    # floating zone, and a voltage between two terminals of one zone.
    bus_reference = Dict{String,Float64}()
    for (bus, terminals) in ctx.bus_terminals
        largest = 0.0
        for zone in unique(_zone_of(floating, bus, t) for t in terminals)
            u = [voltage(bus, t) for t in terminals
                 if _zone_of(floating, bus, t) === zone]
            largest = max(largest, zone === nothing ? maximum(abs, u) :
                maximum(abs(a - b) for a in u, b in u))
        end
        bus_reference[bus] = largest
    end
    ledger = get(ctx.extension_state, _PORT_LEDGER_KEY, nothing)
    foreach(port -> _check_probe(ctx, port...), probes)
    weak_zones = _weak_zones(ctx, floating, node_duals, voltage, factor,
        Float64(earth_price_tolerance),
        something(optimality, _SharedOptimalitySystem([ctx])))
    earth_errors = _judge_weak_zones(weak_zones, floating, node_duals, voltage,
        bus_reference, _ac_port_ends(ledger, probes); price_tolerance=earth_price_tolerance,
        min_port_voltage)
    for (node, k) in weak_zones.ties.index
        earth_errors.weak[k] && haskey(node_duals, node) &&
            !(node in earth_errors.established) &&
            !haskey(indeterminate_node_duals, node) &&
            (indeterminate_node_duals[node] = _weak_zone_reason(weak_zones, earth_errors, k))
    end

    # DC network: one real KCL dual and one signed voltage per (dc_bus, terminal).
    v_dc = get(ctx.vars, :v_dc, Dict())
    dc_bases(bus) = BMOPFTools.opf_dc_coordinate_bases(ctx, bus)
    dc_node_duals = Dict{Tuple{String,String},Float64}()
    for key in keys(get(ctx.vars, :kcl_dc, Dict()))
        row = get(ctx.objects,
            BMOPFTools.OpfModelKey(:constraint, :kcl_dc, key), nothing)
        row === nothing && continue
        dc_node_duals[(String(key[1]), String(key[2]))] =
            factor(:kcl_dc, key) * JuMP.dual(row)
    end
    dc_voltage(bus, terminal) = haskey(v_dc, (bus, terminal)) ?
        JuMP.value(v_dc[(bus, terminal)]) * dc_bases(bus).voltage : 0.0
    dc_bus_reference = Dict{String,Float64}()
    for (bus, terminal) in keys(v_dc)
        dc_bus_reference[bus] = max(get(dc_bus_reference, bus, 0.0),
                                    abs(dc_voltage(bus, terminal)))
    end

    findings = BMOPFTools.Finding[]
    port_prices = BMOPFTools.OpfPortPrice[]

    # ── Optional decomposition of the duals ─────────────────────────────────
    energy_price = decompose ? _reference_energy_price(ctx, objective_kind) : nothing
    parts = decompose ? _price_decomposition(ctx;
        tolerance=Float64(decomposition_tolerance), energy_price) : nothing
    decomposed = parts !== nothing && parts.status == :assessed
    # No tariff is used when the inventory of losses and consumption does not
    # account for the objective part: the objective part is then left whole.
    (decomposed && get(parts.diagnostics, "energy_split", false)) ||
        (energy_price = nothing)
    decomposition = copy(_NO_DECOMPOSITION)
    if parts !== nothing
        decomposition = Dict{String,Any}("status" => string(parts.status),
            "reason" => parts.reason, "held" => "generator and IBR coil powers, " *
                "DC source powers, free taps",
            "reference_energy_price" => energy_price)
        merge!(decomposition, parts.diagnostics)
        decomposed || push!(findings, _price_finding(BMOPFTools.WARNING,
            "W.PRICE.DECOMPOSITION_INDETERMINATE",
            "The prices were not decomposed: $(parts.reason).";
            detail=Dict{String,Any}(parts.diagnostics)))
    end
    # Parts of one port price, from the parts of the duals at its terminals.
    function components(table, zero_value, to_price, bus, t_from, t_to)
        result = Dict{Symbol,ComplexF64}()
        decomposed || return result
        part(nodes) = complex(to_price(get(nodes, (bus, t_from), zero_value) -
            (t_to === nothing ? zero_value : get(nodes, (bus, t_to), zero_value))))
        share(group) = haskey(table, group) ? part(table[group]) : zero(ComplexF64)
        for (group, nodes) in table
            group in (:loss, :demand) && continue
            if group == :objective && energy_price !== nothing
                # The sources supply the withdrawal itself, the change in
                # losses, and the change in what loads and shunts draw. The
                # inventory was checked to close, so the energy share is the
                # tariff to within the decomposition tolerance.
                result[:loss] = share(:loss)
                result[:demand] = share(:demand)
                result[:energy] = part(nodes) - result[:loss] - result[:demand]
            else
                result[group] = part(nodes)
            end
        end
        for group in _DECOMPOSITION_GROUPS
            get!(result, group, zero(ComplexF64))
        end
        return result
    end
    max_row_mismatch = 0.0
    row_checks = 0
    row_mismatches = Tuple{String,Float64}[]
    payments = 0.0
    revenues = 0.0
    converter_net = 0.0
    # A converter on the DC network appears twice, as AC coils that inject and
    # as a DC port that withdraws. Both are inside the network being priced.
    converters = Set{String}()
    # Device ports left out of the settlement because they carry no price.
    # Whether their power matters is decided once every port is read.
    omitted = Dict{String,Any}[]
    unpriced_in_zone = zeros(Int, length(floating.zones))
    unpriced_in_weak_zone = zeros(Int, length(weak_zones.ties.zones))

    function unpriced_port!(kind, id, coil, bus, t_from, t_to, u, p, q, device,
                            reason)
        push!(port_prices, BMOPFTools.OpfPortPrice(kind, id, coil, bus,
            t_from, t_to, :indeterminate, nothing, nothing, nothing, nothing,
            abs(u), p, q, nothing, Dict{Symbol,ComplexF64}(), reason))
        device === nothing || push!(omitted, Dict{String,Any}(
            "component_type" => string(kind), "component_id" => id,
            "coil" => coil, "bus" => bus, "terminal_from" => t_from,
            "terminal_to" => t_to, "active_power" => p, "reactive_power" => q))
        return
    end

    function small_port!(kind, id, coil, bus, t_from, t_to, u, reference, p, q,
                         device)
        push!(findings, _price_finding(BMOPFTools.WARNING,
            "W.PRICE.PORT_VOLTAGE_TOO_SMALL",
            "Port $(t_from)-$(something(t_to, "earth")) at bus '$bus' has " *
            "a voltage too small to carry a price.";
            component_type=kind, component_id=id,
            detail=Dict{String,Any}("bus" => bus, "terminal_from" => t_from,
                "terminal_to" => t_to, "coil" => coil,
                "port_voltage" => abs(u), "bus_reference_voltage" => reference,
                "min_port_voltage" => Float64(min_port_voltage))))
        return unpriced_port!(kind, id, coil, bus, t_from, t_to, u, p, q, device,
            "the port voltage is too small to carry a price")
    end

    function settle!(device, value)
        device === nothing && return
        if device.kind == :dc_converter ||
           (device.kind == :ibr && device.id in converters)
            converter_net += value
        elseif device.withdrawal_sign > 0
            payments += value
        else
            revenues -= value
        end
        return
    end

    function check_row!(label, price, row_price)
        mismatch = abs(price - row_price)
        row_checks += 1
        max_row_mismatch = max(max_row_mismatch, mismatch)
        push!(row_mismatches, (label, mismatch))
        return mismatch
    end

    function price_port(kind, id, coil, bus, t_from, t_to, device)
        u = voltage(bus, t_from) - (t_to === nothing ? 0.0 : voltage(bus, t_to))
        mu = get(node_duals, (bus, t_from), zero(ComplexF64)) -
             (t_to === nothing ? zero(ComplexF64) :
              get(node_duals, (bus, t_to), zero(ComplexF64)))
        p = 0.0; q = 0.0
        if device !== nothing
            current = complex(JuMP.value(device.cr), JuMP.value(device.ci)) *
                      current_scale(bus)
            s = device.withdrawal_sign * u * conj(current)
            p = real(s); q = imag(s)
        end
        zone = _zone_of(floating, bus, t_from)
        zone_to = _zone_of(floating, bus, t_to)
        reference = get(bus_reference, bus, 0.0)
        if zone !== zone_to
            # The two ends do not share the undetermined constant.
            foreach(k -> k === nothing || (unpriced_in_zone[k] += 1), (zone, zone_to))
            return unpriced_port!(kind, id, coil, bus, t_from, t_to, u, p, q,
                device, floating.reasons[something(zone, zone_to)])
        end
        (abs(u) > min_port_voltage * reference && reference > 0.0) ||
            return small_port!(kind, id, coil, bus, t_from, t_to, u, reference,
                               p, q, device)
        doubtful = get(earth_errors.ports,
            ((bus, t_from), t_to === nothing ? nothing : (bus, t_to)), nothing)
        if doubtful !== nothing
            unpriced_in_weak_zone[doubtful] += 1
            return unpriced_port!(kind, id, coil, bus, t_from, t_to, u, p, q,
                device, _weak_zone_reason(weak_zones, earth_errors, doubtful))
        end
        # Objective units per hour per W, then per kWh.
        price = 1000.0 * conj(mu / u)
        mismatch = nothing
        rows = get(_PORT_POWER_ROWS, kind, nothing)
        if rows !== nothing
            key_p = BMOPFTools.OpfModelKey(:constraint, rows[1], (id, coil))
            key_q = BMOPFTools.OpfModelKey(:constraint, rows[2], (id, coil))
            if haskey(ctx.objects, key_p) && haskey(ctx.objects, key_q)
                mismatch = check_row!("$kind/$id/$coil", price, 1000.0 * complex(
                    factor(rows[1], (id, coil)) * JuMP.dual(ctx.objects[key_p]),
                    factor(rows[2], (id, coil)) * JuMP.dual(ctx.objects[key_q])))
            end
        end
        # A load's nominal demand is worth its delivered-power price times the
        # share of the nominal power that the load draws at this voltage.
        nominal_p = nothing; nominal_q = nothing
        if kind == :load
            ratio = _load_nominal_ratio(ctx, id, coil, abs(u) / voltage_scale(bus))
            nominal_p = real(price) * ratio[1]
            nominal_q = imag(price) * ratio[2]
        end
        settle!(device, (real(price) * p + imag(price) * q) / 1000.0)
        push!(port_prices, BMOPFTools.OpfPortPrice(kind, id, coil, bus, t_from,
            t_to, :assessed, real(price), imag(price), nominal_p, nominal_q,
            abs(u), p, q, mismatch,
            components(decomposed ? parts.ac : nothing, zero(ComplexF64),
                mu_part -> 1000.0 * conj(mu_part / current_scale(bus) / u),
                bus, t_from, t_to), ""))
        return
    end

    # A DC port carries real power only: π = (μ_a − μ_b)/(U_a − U_b).
    function price_dc_port(kind, id, coil, bus, t_from, t_to, device)
        u = dc_voltage(bus, t_from) - (t_to === nothing ? 0.0 : dc_voltage(bus, t_to))
        mu = get(dc_node_duals, (bus, t_from), 0.0) -
             (t_to === nothing ? 0.0 : get(dc_node_duals, (bus, t_to), 0.0))
        p = device === nothing ? 0.0 : device.withdrawal_sign * u *
            JuMP.value(device.cr) * dc_bases(bus).current
        reference = get(dc_bus_reference, bus, 0.0)
        (abs(u) > min_port_voltage * reference && reference > 0.0) ||
            return small_port!(kind, id, coil, bus, t_from, t_to, u, reference,
                               p, 0.0, device)
        price = 1000.0 * mu / u
        mismatch = nothing
        key = BMOPFTools.OpfModelKey(:constraint, :dc_load_power, id)
        if kind == :dc_load && haskey(ctx.objects, key)
            mismatch = check_row!("$kind/$id/$coil", price,
                1000.0 * factor(:dc_load_power, id) * JuMP.dual(ctx.objects[key]))
        end
        settle!(device, price * p / 1000.0)
        push!(port_prices, BMOPFTools.OpfPortPrice(kind, id, coil, bus, t_from,
            t_to, :assessed, price, nothing, kind == :dc_load ? price : nothing,
            nothing, abs(u), p, 0.0, mismatch,
            components(decomposed ? parts.dc : nothing, 0.0,
                mu_part -> 1000.0 * mu_part / dc_bases(bus).current / u,
                bus, t_from, t_to), ""))
        return
    end

    if ledger !== nothing
        union!(converters, (port.id for port in values(ledger)
                            if port.kind == :dc_converter))
        for key in sort!(collect(keys(ledger)); by=k -> (string(k[1]), k[2], k[3]))
            port = ledger[key]
            (port.domain == :dc ? price_dc_port : price_port)(
                port.kind, port.id, port.coil, port.bus,
                port.terminal_from, port.terminal_to, port)
        end
    end
    for (bus, t_from, t_to) in probes
        price_port(:probe, "$bus:$t_from-$(something(t_to, "earth"))", 1, bus,
                   t_from, t_to, nothing)
    end

    for (k, zone) in enumerate(floating.zones)
        # A lone terminal that nothing touches is worth a Finding only when a
        # price was asked for there.
        length(zone) > 1 || unpriced_in_zone[k] > 0 || continue
        push!(findings, _price_finding(BMOPFTools.INFO,
            "I.PRICE.UNREFERENCED_ZONE",
            "Some prices are not established: $(floating.reasons[k]). For prices " *
            "to earth, model the zone's earthing or its capacitance to earth.";
            component_type=:bus, component_id=first(zone)[1],
            detail=Dict{String,Any}(
                "terminals" => ["$bus.$t" for (bus, t) in first(zone, 20)],
                "n_terminals" => length(zone),
                "n_unpriced_ports" => unpriced_in_zone[k])))
    end

    append!(findings, _weak_zone_findings(weak_zones, earth_errors,
        unpriced_in_weak_zone, Float64(earth_price_tolerance)))

    # A mismatch is judged against the largest price in the report: a port
    # whose own price is near zero would otherwise fail on roundoff.
    price_scale = maximum((hypot(p.active_price, something(p.reactive_price, 0.0))
        for p in port_prices if p.status == :assessed); init=0.0)
    row_failures = [label for (label, mismatch) in row_mismatches
                    if mismatch > self_check_tolerance * max(price_scale, 1e-12)]

    # ── Reliability gates ───────────────────────────────────────────────────
    reasons = String[]
    almost = status in (MOI.ALMOST_OPTIMAL, MOI.ALMOST_LOCALLY_SOLVED)
    almost && push!(reasons, "the solver stopped at an almost-optimal point")
    # The KCL duals of a floating zone share an open constant, so its KCL rows are
    # redundant and the solver's own convergence test is not reliable there.
    stationarity = isempty(floating.zones) ? nothing : _relative_stationarity(model)
    nonstationary = stationarity !== nothing && !(stationarity <= self_check_tolerance)
    nonstationary && push!(reasons, "the duals do not satisfy the optimality conditions")
    if almost || nonstationary
        detail = Dict{String,Any}("termination_status" => string(status))
        message = "The solver reported $(status); the duals are not converged multipliers."
        if nonstationary
            detail["stationarity_residual"] = stationarity
            detail["self_check_tolerance"] = Float64(self_check_tolerance)
            message *= " They do not satisfy the optimality conditions. The network " *
                "has a zone without a voltage reference, which makes the solver's " *
                "equations singular."
        end
        push!(findings, _price_finding(BMOPFTools.WARNING,
            "W.PRICE.SOLUTION_NOT_CONVERGED", message; detail))
    end
    any(>(0), unpriced_in_weak_zone) && push!(reasons,
        "a price to earth is not established in a zone that is only weakly earthed")
    weak = weak_activity !== nothing ? weak_activity :
        _price_weak_activity(model; active_tolerance, dual_tolerance)
    blocking = [name for (name, record) in ctx.differentiability_annotations
                if record.blocking]
    if !isempty(weak) || !isempty(blocking)
        push!(reasons, isempty(blocking) ?
            "an active limit has a vanishing multiplier" :
            "a blocking differentiability annotation is declared")
        push!(findings, _price_finding(BMOPFTools.WARNING,
            "W.PRICE.SENSITIVITY_UNCERTAIN",
            "$(length(weak)) active inequality constraint(s) have a vanishing " *
            "multiplier and $(length(blocking)) blocking differentiability " *
            "annotation(s) are declared. The solution may sit where a limit " *
            "starts or stops binding, where a price can change with the " *
            "direction of the change in demand; this is a warning, not a " *
            "finding that the multipliers are nonunique.";
            detail=Dict{String,Any}(
                "weakly_active_constraints" => first(weak, 20),
                "n_weakly_active" => length(weak),
                "blocking_annotations" => sort!(string.(blocking)))))
    end
    if !isempty(row_failures)
        push!(reasons, "a device-row self-check failed")
        push!(findings, _price_finding(BMOPFTools.WARNING,
            "W.PRICE.SELF_CHECK_FAILED",
            "$(length(row_failures)) port price(s) disagree with the dual of " *
            "the device's own power row.";
            detail=Dict{String,Any}("ports" => first(row_failures, 20),
                "n_failed" => length(row_failures),
                "max_row_mismatch" => max_row_mismatch,
                "self_check_tolerance" => Float64(self_check_tolerance))))
    end
    if objective_kind != :generation_cost || !isempty(ctx.regularizations)
        push!(findings, _price_finding(BMOPFTools.INFO,
            "I.PRICE.OBJECTIVE_NOT_PURE_COST",
            "The objective is not the plain generation cost; prices are " *
            "marginal changes of the objective that was solved.";
            detail=Dict{String,Any}("objective_kind" => string(objective_kind),
                "regularizations" => sort!(string.(collect(keys(ctx.regularizations)))))))
    end

    max_grounded_dual = maximum(
        (abs(get(node_duals, (String(b), String(t)), zero(ComplexF64)))
         for (b, t) in ctx.grounded); init=0.0)
    self_checks = Dict{String,Any}(
        "n_row_checks" => row_checks,
        "max_row_mismatch" => max_row_mismatch,
        "max_grounded_terminal_dual" => max_grounded_dual,
        "stationarity_residual" => stationarity,
        "n_weakly_active" => length(weak),
        "n_indeterminate_ports" => count(p -> p.status != :assessed, port_prices),
    )
    # ── Settlement completeness ─────────────────────────────────────────────
    # A device port without a price is not in the totals. The settlement is
    # complete only if every such port carries negligible power, judged against
    # the largest device power in the report; a probe carries none.
    power_scale = maximum((hypot(p.active_power, p.reactive_power)
        for p in port_prices if p.component_type != :probe); init=0.0)
    power_floor = Float64(settlement_tolerance) * power_scale
    omitted_ports = [port for port in omitted
        if hypot(port["active_power"], port["reactive_power"]) > power_floor]
    settlement_status = isempty(omitted_ports) ? "complete" : "incomplete"
    if !isempty(omitted_ports)
        push!(findings, _price_finding(BMOPFTools.WARNING,
            "W.PRICE.SETTLEMENT_INCOMPLETE",
            "$(length(omitted_ports)) device port(s) carry power but have no " *
            "price, so they are not in the settlement totals; the surplus is " *
            "not the surplus of the network.";
            detail=Dict{String,Any}("omitted_ports" => first(omitted_ports, 20),
                "n_omitted" => length(omitted_ports),
                "settlement_tolerance" => Float64(settlement_tolerance),
                "power_floor" => power_floor)))
    end
    settlement = Dict{String,Any}("status" => settlement_status,
        "payments" => payments, "revenues" => revenues,
        "surplus" => payments - revenues, "converter_net" => converter_net,
        "omitted_ports" => omitted_ports,
        "settlement_tolerance" => Float64(settlement_tolerance))
    # A split that closes algebraically is still a split of this price.
    decompose && (decomposition["price_status"] =
        isempty(reasons) ? "assessed" : "indeterminate")
    return BMOPFTools.OpfMarginalPriceReport(
        isempty(reasons) ? :assessed : :indeterminate, join(reasons, "; "),
        string(status), objective_kind, node_duals, dc_node_duals, port_prices,
        settlement, self_checks, decomposition, findings,
        indeterminate_node_duals)
end

# Result-dict form used by `solve_opf(...; marginal_prices=true)`. Everything is
# already in physical units, so per-unit unwrapping must leave it alone.
function _marginal_prices_dict(report::BMOPFTools.OpfMarginalPriceReport)
    node = Dict{String,Any}()
    for ((bus, terminal), mu) in report.node_duals
        reason = get(report.indeterminate_node_duals, (bus, terminal), "")
        get!(() -> Dict{String,Any}(), node, bus)[terminal] =
            Dict{String,Any}("re" => real(mu), "im" => imag(mu),
                "status" => isempty(reason) ? "assessed" : "indeterminate",
                "reason" => reason)
    end
    dc_node = Dict{String,Any}()
    for ((bus, terminal), mu) in report.dc_node_duals
        get!(() -> Dict{String,Any}(), dc_node, bus)[terminal] = mu
    end
    ports = Any[
        Dict{String,Any}(
            "component_type" => string(p.component_type),
            "component_id" => p.component_id, "coil" => p.coil, "bus" => p.bus,
            "terminal_from" => p.terminal_from, "terminal_to" => p.terminal_to,
            "status" => string(p.status), "reason" => p.reason,
            "active_price" => p.active_price,
            "reactive_price" => p.reactive_price,
            "nominal_active_price" => p.nominal_active_price,
            "nominal_reactive_price" => p.nominal_reactive_price,
            "voltage" => p.voltage,
            "active_power" => p.active_power,
            "reactive_power" => p.reactive_power,
            "row_mismatch" => p.row_mismatch,
            "components" => Dict{String,Any}(string(name) => Dict{String,Any}(
                "active" => real(part), "reactive" => imag(part))
                for (name, part) in p.components))
        for p in report.port_prices]
    findings = Any[
        Dict{String,Any}("severity" => string(f.severity), "code" => f.code,
            "component_type" => string(f.component_type),
            "component_id" => f.component_id, "message" => f.message,
            "detail" => f.detail)
        for f in report.findings]
    return Dict{String,Any}(
        "status" => string(report.status), "reason" => report.reason,
        "termination_status" => report.termination_status,
        "objective_kind" => string(report.objective_kind),
        "price_unit" => "objective_unit_per_kWh",
        "node_dual_unit" => "objective_unit_per_hour_per_A",
        "node_dual" => node, "dc_node_dual" => dc_node, "port" => ports,
        "settlement" => Dict{String,Any}(report.settlement),
        "self_checks" => report.self_checks,
        "decomposition" => report.decomposition, "findings" => findings)
end
