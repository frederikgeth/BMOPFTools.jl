# validation/return_path.jl
#
# Loads and fixed injections whose current has no way back. The rule is the one by which
# solve_pf and solve_opf refuse a case (ext/BMOPFOpfExt/unsupplied_islands.jl): both read
# `_stranded_coils` and `_unsupplied_islands`.

"""
    _unsupplied_islands(net; without=()) -> Vector{NamedTuple}

The parts of the network that hold a demand and no supply, as
`(buses, devices)` with both lists sorted and a device as `(family, id)`. Buses are joined by lines, closed
switches and transformers; a branch that carries only a neutral does not
supply a bus and does not join.

- A supply is a voltage source, or a generator or IBR whose power is not fixed
  by its data (see `_can_supply`).
- A demand is a load that is not a constant impedance, or a fixed generator or
  IBR, with a nonzero power. A constant impedance is excluded because it has a
  solution without a supply, namely 0 V.

The test is per bus, not per conductor, and "supply" means only that the
device's power can move: whether its limits suffice is left to the solver.
`without` lists transformer windings `(subtype, id, bus)` that transfer no power
(`_stranded_coils`); they do not join their bus to the others.
Expects a normalized snapshot, in SI or per unit.
"""
function _unsupplied_islands(net::Dict{String,Any}; without=())
    islands = _DisjointSets{String}()
    for zone in _galvanic_zones(net)
        first_bus = first(zone)
        for b in zone
            _ds_union!(islands, b, first_bus)
        end
    end
    buses = get(net, "bus", Dict())
    for (subtype, sub) in get(net, "transformer", Dict())
        sub isa AbstractDict || continue
        for (id, t) in sub
            t isa AbstractDict || continue
            from, to = _xfmr_from_to_buses(subtype, t)
            ends = filter(vcat(from, to)) do b
                haskey(buses, b) && !((; subtype=String(subtype), id=String(id), bus=b) in without)
            end
            for b in Iterators.drop(ends, 1)
                _ds_union!(islands, b, ends[1])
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
            root = _ds_find!(islands, bus)
            if family == "voltage_source" ||
                    (family in ("generator", "ibr") && _can_supply(d, profiles))
                push!(supplied, root)
            elseif family == "load" ? _needs_supply(d) :
                    _any_nonzero(d, ("p_min", "q_min"))
                push!(get!(() -> Tuple{String,String}[], demand, root), (family, String(id)))
            end
        end
    end
    groups = _ds_groups(islands)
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
    return any(k -> _load_coil_power_law(load, k), 1:_n_subloads(load))
end

# What ties a stranded part together, as far as the data show it. Only the message and
# `detail["likely_cause"]` read this; it changes no role.
const _NO_RETURN_CAUSES = (
    roles_not_declared="The case has no terminal_conventions, and these terminals have no name " *
        "that is read as a neutral, so the solvers do not earth them at the source either. If they are the " *
        "neutral, declare it in terminal_conventions or list it in perfectly_grounded_terminals",
    neutral_not_carried="No line or switch carries the neutral of these buses, and nothing " *
        "earths it there. Check whether the branches should carry the neutral conductor, or " *
        "whether the neutral should be earthed at these buses",
    neutral_not_earthed="Lines or switches join the neutral of these buses, but nothing ties it " *
        "to earth or to a source. Check for a missing earth or a missing neutral conductor " *
        "towards the source",
    conductor_not_connected="Nothing ties a conductor of these buses to a source or to earth. " *
        "Check for an open switch, a missing line or a wrong terminal map",
    winding="The winding of a transformer that feeds them carries no current, because nothing " *
        "ties one of its terminals to earth or to another phase. Check the connection of that " *
        "terminal")

function _no_return_cause(group, undeclared, dead)
    any(in(dead), group.buses) && return :conductor_not_connected
    any(c -> any(n -> n !== nothing && n in undeclared, (c.from, c.to)), group.coils) && return :roles_not_declared
    group.neutral || return :conductor_not_connected
    return length(group.buses) == 1 ? :neutral_not_carried : :neutral_not_earthed
end

# The terminals of `groups` that may be a neutral whose role the case leaves out: the case
# declares no roles, and no source lists a terminal of that name.
function _undeclared_returns(net, groups)
    nodes = Set{_RefNode}(n for g in groups for c in g.coils for n in (c.from, c.to) if n !== nothing)
    roles = _index_roles(net)
    (roles === nothing || !roles.inferred || isempty(nodes)) && return empty!(nodes)
    sourced = Set{String}()
    for source in values(_ref_table(net, "voltage_source"))
        map = source isa AbstractDict ? get(source, "terminal_map", nothing) : nothing
        _ref_strings(map) && union!(sourced, map)
    end
    isempty(sourced) && return empty!(nodes)
    return filter!(n -> !(last(n) in sourced) && !(last(n) in roles.neutral), nodes)
end

"""
    _check_return_paths!(net, findings) -> Int

Report the devices that `solve_pf` and `solve_opf` refuse because their current has no way
back, as one `E.INT.NO_RETURN_PATH` per likely cause. Returns the number of devices.

A load behind a winding that carries no current counts too (`_unsupplied_islands` with the
stranded windings left out). A part that no branch connects to a supply at all does not,
unless a device on it is stranded by itself.
"""
function _check_return_paths!(net, findings)
    stranded = _stranded_coils(net)
    isempty(stranded.coils) && isempty(stranded.windings) && return 0
    # Parts without any supply, whose phases are not connected either.
    dead = Set(b for i in _unsupplied_islands(net) for b in i.buses)
    parts = Dict{Symbol,Vector{Dict{String,Any}}}()
    part(cause, devices, buses, terminals) = push!(get!(() -> Dict{String,Any}[], parts, cause),
        Dict{String,Any}("devices" => [Dict{String,Any}("type" => t, "id" => i) for (t, i) in devices],
                         "buses" => buses, "terminals" => terminals))
    undeclared = _undeclared_returns(net, stranded.coils)
    for g in stranded.coils
        ends = sort!(unique!([(bus=first(c.from), from=last(c.from), to=c.to === nothing ? "earth" : last(c.to))
                              for c in g.coils]))
        part(_no_return_cause(g, undeclared, dead), sort!(unique!([(String(c.kind), c.id) for c in g.coils])), g.buses,
             [Dict{String,Any}("bus" => e.bus, "from" => e.from, "to" => e.to) for e in ends])
    end
    if !isempty(stranded.windings)
        for i in _unsupplied_islands(net; without=stranded.windings)
            first(i.buses) in dead || part(:winding, i.devices, i.buses, Dict{String,Any}[])
        end
    end
    n = 0
    for cause in keys(_NO_RETURN_CAUSES)
        haskey(parts, cause) || continue
        found = parts[cause]
        devices = sort!(unique!([(d["type"], d["id"]) for p in found for d in p["devices"]]))
        n += length(devices)
        detail = Dict{String,Any}("likely_cause" => String(cause), "parts" => found,
            "devices" => [Dict{String,Any}("type" => t, "id" => i) for (t, i) in devices],
            "buses" => sort!(unique!(String[b for p in found for b in p["buses"]])))
        names = ["$t '$i'" for (t, i) in devices]
        at = ["$(e["bus"]).$(e["from"])" * (e["to"] == "earth" ? " to earth" : "–$(e["to"])")
              for p in found for e in p["terminals"]]
        if cause === :winding
            detail["windings"] = [Dict{String,Any}("subtype" => w.subtype, "id" => w.id, "bus" => w.bus)
                                  for w in stranded.windings]
            at = ["transformer '$(w.id)' at bus '$(w.bus)'" for w in stranded.windings]
        end
        shown(x) = join(first(x, 5), ", ") * (length(x) > 5 ? ", … ($(length(x)) in total)" : "")
        push!(findings, Finding(ERROR, "E.INT.NO_RETURN_PATH", :integrity, :network, nothing,
            "The current of $(length(devices)) load(s) or fixed injection(s) has no way back: " *
            "$(shown(names)) ($(shown(at))). Their power is not zero and Kirchhoff's current law " *
            "sets their current to zero, so the case has no operating point and solve_pf and " *
            "solve_opf refuse it. $(_NO_RETURN_CAUSES[cause]).", detail))
    end
    return n
end
