# ext/BMOPFOpfExt/unsupplied_islands.jl
#
# Refuse a case in which a load or a fixed injection sits on a part of the
# network that nothing supplies, or whose current has no way back, such as a
# single-phase load on a neutral that nothing ties to earth. Its power balance then has no solution at any
# finite voltage: the current v → ∞ lets go to zero, so the solver walks the
# voltage up to 1e7 V or more and can still report LOCALLY_SOLVED, because the
# remaining power mismatch is below its absolute tolerance.

"""
    _unsupplied_islands(net; without=()) -> Vector{NamedTuple}

The parts of the network that hold a demand and no supply, as
`(buses, devices)` with both lists sorted and a device as `(family, id)`. Buses are joined by lines, closed
switches and transformers; a branch that carries only a neutral does not
supply a bus and does not join.

- A supply is a voltage source, or a generator or IBR whose power is not fixed
  by its data (see `BMOPFTools._can_supply`).
- A demand is a load that is not a constant impedance, or a fixed generator or
  IBR, with a nonzero power. A constant impedance is excluded because it has a
  solution without a supply, namely 0 V.

The test is per bus, not per conductor, and "supply" means only that the
device's power can move: whether its limits suffice is left to the solver.
`without` lists transformer windings `(subtype, id, bus)` that transfer no power
(`BMOPFTools._stranded_coils`); they do not join their bus to the others.
Expects a normalized snapshot, in SI or per unit.
"""
function _unsupplied_islands(net::Dict{String,Any}; without=())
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
        for (id, t) in sub
            t isa AbstractDict || continue
            from, to = BMOPFTools._xfmr_from_to_buses(subtype, t)
            ends = filter(vcat(from, to)) do b
                haskey(buses, b) && !((; subtype=String(subtype), id=String(id), bus=b) in without)
            end
            for b in Iterators.drop(ends, 1)
                BMOPFTools._ds_union!(islands, b, ends[1])
            end
        end
    end

    supplied = Set{String}()
    demand = Dict{String,Vector{Tuple{String,String}}}()
    profiles = get(net, "control_profile", Dict())
    for family in ("voltage_source", "generator", "ibr", "load")
        for (id, d) in get(net, family, Dict())
            d isa AbstractDict || continue
            bus = get(d, "bus", nothing)
            bus isa AbstractString && haskey(buses, bus) || continue
            root = BMOPFTools._ds_find!(islands, bus)
            if family == "voltage_source" ||
                    (family in ("generator", "ibr") && BMOPFTools._can_supply(d, profiles))
                push!(supplied, root)
            elseif family == "load" ? _needs_supply(d) :
                    _any_nonzero(d, ("p_min", "q_min"))
                push!(get!(() -> Tuple{String,String}[], demand, root), (family, String(id)))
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

function _needs_supply(load)
    _any_nonzero(load, ("p_nom", "q_nom")) || return false
    return !all(k -> _pure_impedance_load(load, k), 1:BMOPFTools._n_subloads(load))
end

"""
    _refuse_unsupplied(net, caller; unlimited_only=false)

Throw an `ArgumentError` naming the buses and devices of [`_unsupplied_islands`](@ref),
or the devices of `BMOPFTools._stranded_coils`, if there are any.

`unlimited_only` is for the feasibility OPF, whose slack currents can supply any bus. Its
answer locates the shortfall where a voltage limit holds the voltage down. Without one the
slack of a constant power vanishes as the voltage grows, so only such devices are refused.
"""
function _refuse_unsupplied(net::Dict{String,Any}, caller::AbstractString; unlimited_only::Bool=false)
    stranded = BMOPFTools._stranded_coils(net)
    grows(family, id) = !unlimited_only || family != "load" ||
        BMOPFTools._is_constant_power_load(net["load"][id])
    islands = filter(_unsupplied_islands(net)) do i
        !unlimited_only || !_voltage_limited(net, i.buses) && any(d -> grows(d...), i.devices)
    end
    isempty(islands) || _throw_unsupplied(islands, caller, "")
    coils = filter(stranded.coils) do c
        !unlimited_only || !_voltage_limited(net, c.buses; neutral=c.neutral) &&
            any(d -> grows(String(d.kind), d.id), c.coils)
    end
    isempty(coils) || _throw_stranded(coils, caller)
    isempty(stranded.windings) && return nothing
    islands = filter(_unsupplied_islands(net; without=stranded.windings)) do i
        !unlimited_only || !_voltage_limited(net, i.buses) && any(d -> grows(d...), i.devices)
    end
    isempty(islands) || _throw_unsupplied(islands, caller, " Transformer winding(s) " *
        _shown(["'$(w.id)' at bus '$(w.bus)'" for w in stranded.windings]) *
        " carry no current, because nothing ties one of their terminals to earth or to another " *
        "phase, so they supply nothing.")
    return nothing
end

# Whether a finite limit keeps the voltages of `buses` from growing: of any kind, or one
# that bounds the neutral.
_voltage_limited(net, buses; neutral::Bool=false) = any(buses) do b
    any(neutral ? ("vn_max", "vpn_max") : ("v_max", "vpn_max", "vpp_max", "vn_max")) do field
        v = get(net["bus"][b], field, nothing)
        v isa Real ? isfinite(v) : v isa AbstractVector && any(x -> x isa Real && isfinite(x), v)
    end
end

_shown(names) = join(first(names, 8), ", ") *
    (length(names) > 8 ? ", … ($(length(names)) in total)" : "")

function _throw_unsupplied(islands, caller, why)
    parts = ["bus(es) $(_shown(i.buses)) with $(_shown(["$f '$id'" for (f, id) in i.devices]))"
             for i in first(islands, 5)]
    length(islands) > 5 && push!(parts, "and $(length(islands) - 5) more part(s)")
    throw(ArgumentError(
        "$caller: $(length(islands)) part(s) of the network hold a load or a fixed " *
        "injection but no supply: $(join(parts, "; ")). No line, closed switch or " *
        "transformer connects them to a voltage source or to a generator or IBR with " *
        "adjustable power, so their voltages have no meaningful solution." * why *
        " Restore the connection, add a " *
        "supply, or remove these buses and their devices from the case."))
end

function _throw_stranded(groups, caller)
    parts = map(first(groups, 5)) do g
        names = unique(["$(c.kind) '$(c.id)'" for c in g.coils])
        at = unique(["$(c.from[1]).$(c.from[2])" * (c.to === nothing ? " to earth" : "–$(c.to[2])") for c in g.coils])
        "$(_shown(names)) ($(_shown(at))), with $(g.neutral ? "the neutral" : "a conductor") of " *
            "bus(es) $(_shown(g.buses)) tied to nothing else"
    end
    length(groups) > 5 && push!(parts, "and $(length(groups) - 5) more")
    throw(ArgumentError(
        "$caller: the current of $(length(groups)) load(s), fixed injection(s) or group(s) of " *
        "them has no way back: $(join(parts, "; ")). Kirchhoff's current law then sets that " *
        "current to zero and their power is not zero, so the case has no solution, and a " *
        "solver can report one at a voltage that grows without limit. Restore the earth or the " *
        "conductor that ties this part to the rest of the network, or remove these devices. " *
        "`analyze` reports a neutral in this state as E.PROV.FLOATING_NEUTRAL if a line or " *
        "switch carries it."))
end

# A hook or a custom builder can supply an island in a way the data does not
# show, so only a case built entirely from its data is judged.
_built_from_data(model_hook!, spec) = model_hook! === nothing &&
    isempty(spec.coefficient_providers) && isempty(spec.family_builders) &&
    isempty(spec.component_builders)
