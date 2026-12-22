# ext/BMOPFOpfExt/unsupplied_islands.jl
#
# Refuse a case in which a load or a fixed injection sits on a part of the
# network that nothing supplies. Its power balance then has no solution at any
# finite voltage: the current v → ∞ lets go to zero, so the solver walks the
# voltage up to 1e7 V or more and can still report LOCALLY_SOLVED, because the
# remaining power mismatch is below its absolute tolerance.

"""
    _unsupplied_islands(net) -> Vector{NamedTuple}

The parts of the network that hold a demand and no supply, as
`(buses, devices)` with both lists sorted. Buses are joined by lines, closed
switches and transformers; a branch that carries only a neutral does not
supply a bus and does not join.

- A supply is a voltage source, or a generator or IBR whose power is not fixed
  by its data (see [`_can_supply`](@ref)).
- A demand is a load that is not a constant impedance, or a fixed generator or
  IBR, with a nonzero power. A constant impedance is excluded because it has a
  solution without a supply, namely 0 V.

The test is per bus, not per conductor, and "supply" means only that the
device's power can move: whether its limits suffice is left to the solver.
Expects a normalized snapshot, in SI or per unit.
"""
function _unsupplied_islands(net::Dict{String,Any})
    islands = BMOPFTools._DisjointSets{String}()
    for zone in BMOPFTools._galvanic_zones(net)
        first_bus = first(zone)
        for b in zone
            BMOPFTools._ds_union!(islands, b, first_bus)
        end
    end
    buses = get(net, "bus", Dict())
    for (subtype, sub) in get(net, "transformer", Dict())
        sub isa AbstractDict || continue
        for (_, t) in sub
            t isa AbstractDict || continue
            from, to = BMOPFTools._xfmr_from_to_buses(subtype, t)
            ends = filter(b -> haskey(buses, b), vcat(from, to))
            for b in Iterators.drop(ends, 1)
                BMOPFTools._ds_union!(islands, b, ends[1])
            end
        end
    end

    supplied = Set{String}()
    demand = Dict{String,Vector{String}}()
    profiles = get(net, "control_profile", Dict())
    for family in ("voltage_source", "generator", "ibr", "load")
        for (id, d) in get(net, family, Dict())
            d isa AbstractDict || continue
            bus = get(d, "bus", nothing)
            bus isa AbstractString && haskey(buses, bus) || continue
            root = BMOPFTools._ds_find!(islands, bus)
            if family == "voltage_source" ||
                    (family in ("generator", "ibr") && _can_supply(d, profiles))
                push!(supplied, root)
            elseif family == "load" ? _needs_supply(d) :
                    _any_nonzero(d, ("p_min", "q_min"))
                push!(get!(demand, root, String[]), "$family '$id'")
            end
        end
    end
    groups = BMOPFTools._ds_groups(islands)
    out = [(buses=sort(groups[root]), devices=sort(devices))
           for (root, devices) in demand if !(root in supplied)]
    return sort!(out; by=island -> first(island.buses))
end

_any_nonzero(d, fields) = any(fields) do field
    v = get(d, field, nothing)
    v isa Real ? !iszero(v) : v isa AbstractVector && any(x -> x isa Real && !iszero(x), v)
end

"""
    _can_supply(device, profiles) -> Bool

Whether a generator or IBR can follow a demand. It cannot when both ends of its
active and reactive power ranges are given and equal, or when a constant power
factor fixes the reactive power instead. A Volt-var law and a DC-side
connection both let the power move. `grid_forming` is not read, because the
model does not use it.
"""
function _can_supply(d, profiles)
    haskey(d, "dc_bus") && return true
    laws = BMOPFTools._ibr_active_laws(d, profiles)
    laws.volt_var === nothing || return true
    function fixed(q)
        lo = get(d, "$(q)_min", Float64[]); hi = get(d, "$(q)_max", Float64[])
        # Equal as solve_pf's setpoint check reads it.
        return !isempty(lo) && length(lo) == length(hi) &&
            all(isapprox(a, b; rtol=1e-9) for (a, b) in zip(lo, hi))
    end
    return !(fixed("p") && (fixed("q") || laws.constant_pf !== nothing))
end

function _needs_supply(load)
    _any_nonzero(load, ("p_nom", "q_nom")) || return false
    return !all(k -> _pure_impedance_load(load, k), 1:BMOPFTools._n_subloads(load))
end

"""
    _refuse_unsupplied_islands(net, caller)

Throw an `ArgumentError` naming the buses and devices of
[`_unsupplied_islands`](@ref), if there are any.
"""
function _refuse_unsupplied_islands(net::Dict{String,Any}, caller::AbstractString)
    islands = _unsupplied_islands(net)
    isempty(islands) && return nothing
    shown(names) = join(first(names, 8), ", ") *
        (length(names) > 8 ? ", … ($(length(names)) in total)" : "")
    parts = ["bus(es) $(shown(i.buses)) with $(shown(i.devices))" for i in first(islands, 5)]
    length(islands) > 5 && push!(parts, "and $(length(islands) - 5) more part(s)")
    throw(ArgumentError(
        "$caller: $(length(islands)) part(s) of the network hold a load or a fixed " *
        "injection but no supply: $(join(parts, "; ")). No line, closed switch or " *
        "transformer connects them to a voltage source or to a generator or IBR with " *
        "adjustable power, so their voltages have no meaningful solution. Restore the connection, add a " *
        "supply, or remove these buses and their devices from the case."))
end

# A hook or a custom builder can supply an island in a way the data does not
# show, so only a case built entirely from its data is judged.
_built_from_data(model_hook!, spec) = model_hook! === nothing &&
    isempty(spec.coefficient_providers) && isempty(spec.family_builders) &&
    isempty(spec.component_builders)
