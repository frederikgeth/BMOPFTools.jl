# ext/BMOPFOpfExt/floating_zones.jl
#
# Zones of AC conductors whose voltage to earth no equation of the model fixes.
#
# With no path to earth at all, every current that enters such a zone also
# leaves within it, so its KCL rows sum to an identity. Adding one constant to
# every KCL dual of the zone changes nothing, and neither does shifting all its
# voltages together: only differences inside the zone are defined. A price
# between a zone terminal and earth, or a terminal of another zone, reads both
# undetermined constants. When the only paths out of the zone are generators
# whose power is free, the KCL duals follow the voltage instead, and a common
# shift of the voltages is again absorbed; costs or active limits may still fix
# it, which is not established here.

struct _FloatingZones
    # Terminals of each zone, sorted.
    zones::Vector{Vector{Tuple{String,String}}}
    # Zone number of every terminal in one. A terminal that is absent has a
    # voltage to earth that the equations fix.
    index::Dict{Tuple{String,String},Int}
end

# Relative size, against the terms summed, below which a sum of KCL
# coefficients is rounding.
const _ZONE_SUM_RTOL = 1e-9

# The voltage terms that survive when the KCL rows of a zone are summed, in
# amperes per volt, as `(node, row, column) => coefficient` with 1 for the real
# and 2 for the imaginary part. The elements of the network data leave none in
# a zone without a reference. A current added to the model that is written in
# the voltages, such as a resistance to earth, does.
function _zone_voltage_terms(ctx::OpfContext, zone, voltage_of)
    terms = Dict{Tuple{Tuple{String,String},Int,Int},Float64}()
    for (row, rows) in enumerate((ctx.kcl_r, ctx.kcl_i))
        total = Dict{JuMP.VariableRef,Float64}()
        size = Dict{JuMP.VariableRef,Float64}()
        for node in zone
            haskey(rows, node) || continue
            # Rows are in the current base of their own bus.
            amperes = BMOPFTools.opf_physical_scale(ctx, :A; bus=node[1])
            for (coefficient, variable) in JuMP.linear_terms(rows[node])
                haskey(voltage_of, variable) || continue
                term = amperes * coefficient
                total[variable] = get(total, variable, 0.0) + term
                size[variable] = get(size, variable, 0.0) + abs(term)
            end
        end
        for (variable, sum) in total
            abs(sum) > _ZONE_SUM_RTOL * size[variable] || continue
            node, column = voltage_of[variable]
            terms[(node, row, column)] =
                sum / BMOPFTools.opf_physical_scale(ctx, :V; bus=node[1])
        end
    end
    return terms
end

# Whether the summed current of `nodes` responds to every common shift of their
# voltages.
function _responds_to_shift(terms, nodes)
    response = zeros(2, 2)
    size = 0.0
    for ((node, row, column), value) in terms
        node in nodes || continue
        response[row, column] += value
        size += abs(value)
    end
    return size > 0 && abs(LinearAlgebra.det(response)) > (_ZONE_SUM_RTOL * size)^2
end

"""
    _floating_zones(ctx) -> _FloatingZones

Zones of `ctx` whose voltage to earth no equation fixes: the conductor groups
that `BMOPFTools._reference_evidence(net; for_multipliers=true)` leaves without
a reference, and each terminal that no element touches as a zone of its own. A
current that a caller added and wrote in the voltages can reference a zone or
join two. One written in a variable of its own cannot be judged and changes
nothing.

The search is a union-find over the network elements. The KCL rows are read
only for a zone the data leaves unreferenced.
"""
function _floating_zones(ctx::OpfContext)
    evidence = BMOPFTools._reference_evidence(ctx.net; for_multipliers=true)
    for (bus, terminal) in ctx.grounded
        BMOPFTools._ref_earth!(evidence, bus, terminal)
    end
    for (bus, terminals) in ctx.bus_terminals, terminal in terminals
        BMOPFTools._ds_find!(evidence.conductors, (bus, terminal))
    end
    zones = BMOPFTools._unreferenced_groups(evidence)
    if !isempty(zones)
        voltage_of = Dict{JuMP.VariableRef,Tuple{Tuple{String,String},Int}}()
        for (column, family) in enumerate((:vr, :vi)), (node, v) in ctx.vars[family]
            v isa JuMP.VariableRef && (voltage_of[v] = (node, column))
        end
        zone_index = Dict(node => k for (k, zone) in enumerate(zones) for node in zone)
        added = [_zone_voltage_terms(ctx, zone, voltage_of) for zone in zones]
        for (k, terms) in enumerate(added), (node, _, _) in keys(terms)
            other = get(zone_index, node, nothing)
            other === nothing || BMOPFTools._ref_tie!(evidence,
                first(zones[k]), first(zones[other]))
        end
        if any(!isempty, added)
            joined = BMOPFTools._unreferenced_groups(evidence)
            zones = filter(joined) do zone
                members = Set(zone)
                parts = unique(zone_index[node] for node in zone)
                all(k -> isempty(added[k]), parts) && return true
                return !_responds_to_shift(
                    _zone_voltage_terms(ctx, zone, voltage_of), members)
            end
        end
    end
    index = Dict(node => k for (k, zone) in enumerate(zones) for node in zone)
    return _FloatingZones(zones, index)
end

# `nothing` for a terminal with a fixed voltage to earth, and for earth.
_zone_of(zones::_FloatingZones, bus, terminal) =
    terminal === nothing ? nothing : get(zones.index, (bus, terminal), nothing)

# Names a zone by its first terminals.
function _zone_label(zone)
    shown = join(("$bus.$terminal" for (bus, terminal) in first(zone, 3)), ", ")
    return length(zone) > 3 ? "$shown, … ($(length(zone)) terminals)" : shown
end

_floating_zone_reason(zone) =
    "no equation of the model fixes the voltage to earth of the zone holding " *
    "$(_zone_label(zone)), so only differences between its terminals are " *
    "established"

# A generator or IBR coil that leaves a floating zone counts as delivering power
# above this share of the largest device power in the zone. It is far above the
# power error of a solve. The zone's own devices set the scale, so a load
# elsewhere in the network does not decide it.
const _LIVE_COIL_RTOL = 1e-4
# The same against the largest device power in the network, for a zone whose
# devices all sit at the solver's noise. It equals the default
# `settlement_tolerance`, below which a port without a price is not missed.
const _LIVE_COIL_NETWORK_RTOL = 1e-6

# Generator and IBR coils that leave a floating zone and deliver power, as
# ledger keys. Stationarity of the coil's own current fixes the price at its
# port: its marginal cost, moved by its active limits. A coil forced to zero
# current by the KCL rows is left out, because a limit active at zero power
# leaves that price open.
function _live_dispatch_coils(floating::_FloatingZones, ledger, power_of)
    live = Set{Tuple{Symbol,String,Int}}()
    (isempty(floating.zones) || ledger === nothing) && return live
    ends(port) = (_zone_of(floating, port.bus, port.terminal_from),
                  _zone_of(floating, port.bus, port.terminal_to))
    powers = Dict(key => abs(power_of(port)) for (key, port) in ledger
                  if port.domain == :ac)
    network = maximum(values(powers); init=0.0)
    largest = zeros(length(floating.zones))
    for (key, power) in powers, k in ends(ledger[key])
        k === nothing || (largest[k] = max(largest[k], power))
    end
    for (key, power) in powers
        key[1] in (:generator, :ibr) || continue
        from, to = ends(ledger[key])
        from === to && continue
        scale = maximum(largest[k] for k in (from, to) if k !== nothing)
        power > max(_LIVE_COIL_RTOL * scale, _LIVE_COIL_NETWORK_RTOL * network) &&
            push!(live, key)
    end
    return live
end
