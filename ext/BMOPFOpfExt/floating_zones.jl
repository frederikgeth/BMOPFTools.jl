# ext/BMOPFOpfExt/floating_zones.jl
#
# Zones of AC conductors whose voltage to earth the model leaves undetermined.
#
# In such a zone every current that enters also leaves within the zone, so its
# KCL rows sum to an identity. Adding one constant to every KCL dual of the
# zone changes nothing, and neither does shifting all its voltages together:
# only differences inside the zone are defined. A price between a zone terminal
# and earth, or a terminal of another zone, reads both undetermined constants.

struct _FloatingZones
    # Terminals of each zone, sorted.
    zones::Vector{Vector{Tuple{String,String}}}
    # Zone number of every terminal in one. A terminal that is absent has a
    # determined voltage to earth.
    index::Dict{Tuple{String,String},Int}
end

# Relative size, against the terms summed, below which a coefficient of a
# zone's summed KCL rows is rounding.
const _ZONE_SUM_RTOL = 1e-9

# Whether the summed KCL rows of a zone keep a term that the network data does
# not explain: a voltage, or a variable that is no native current. Something
# added to the model, by a hook for example, then connects the zone to earth.
# The native currents that remain are those of a winding, whose own equations
# make them sum to zero, and of coils between the zone and earth, which the
# reference evidence has already judged.
function _zone_has_added_earth_path(ctx::OpfContext, zone, native_currents)
    return all((ctx.kcl_r, ctx.kcl_i)) do rows
        total = Dict{JuMP.VariableRef,Float64}()
        size = Dict{JuMP.VariableRef,Float64}()
        for node in zone
            haskey(rows, node) || continue
            # Rows are in the current base of their own bus.
            amperes = BMOPFTools.opf_physical_scale(ctx, :A; bus=node[1])
            for (coefficient, variable) in JuMP.linear_terms(rows[node])
                term = amperes * coefficient
                total[variable] = get(total, variable, 0.0) + term
                size[variable] = get(size, variable, 0.0) + abs(term)
            end
        end
        any(abs(total[v]) > _ZONE_SUM_RTOL * size[v] && !(v in native_currents)
            for v in keys(total))
    end
end

"""
    _floating_zones(ctx) -> _FloatingZones

Zones of `ctx` with no voltage reference: the unreferenced conductor groups of
the network data (see `_unreferenced_conductor_groups` in
`src/validation/voltage_reference.jl`), and each terminal that no element
touches as a zone of its own. A zone that the built model connects to earth
through a current the data does not show is left out.

The search is a union-find over the network elements. The KCL rows are read
only for a zone the data leaves unreferenced.
"""
function _floating_zones(ctx::OpfContext)
    evidence = BMOPFTools._reference_evidence(ctx.net)
    for (bus, terminal) in ctx.grounded
        BMOPFTools._ref_earth!(evidence, bus, terminal)
    end
    for (bus, terminals) in ctx.bus_terminals, terminal in terminals
        BMOPFTools._ds_find!(evidence.conductors, (bus, terminal))
    end
    zones = BMOPFTools._unreferenced_groups(evidence)
    if !isempty(zones)
        native_currents = Set{JuMP.VariableRef}()
        for (family, collection) in ctx.vars
            (family in (:vr, :vi) || !(collection isa AbstractDict)) && continue
            union!(native_currents, (v for v in values(collection)
                                     if v isa JuMP.VariableRef))
        end
        filter!(zone -> !_zone_has_added_earth_path(ctx, zone, native_currents), zones)
    end
    index = Dict(node => k for (k, zone) in enumerate(zones) for node in zone)
    return _FloatingZones(zones, index)
end

# `nothing` for a terminal with a determined voltage to earth, and for earth.
_zone_of(zones::_FloatingZones, bus, terminal) =
    terminal === nothing ? nothing : get(zones.index, (bus, terminal), nothing)

# Names a zone by its first terminals.
function _zone_label(zone)
    shown = join(("$bus.$terminal" for (bus, terminal) in first(zone, 3)), ", ")
    return length(zone) > 3 ? "$shown, … ($(length(zone)) terminals)" : shown
end

_floating_zone_reason(zone) =
    "no element of the model fixes the voltage to earth of the zone holding " *
    "$(_zone_label(zone)), so only differences between its terminals are defined"
