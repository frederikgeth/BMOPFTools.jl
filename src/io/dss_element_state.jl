# io/dss_element_state.jl
#
# Leave disabled OpenDSS equipment out of an import.
#
# OpenDSS solves a circuit as if a disabled element were not in the deck.
# PowerIO resolves the state of lines, voltage sources and storage itself. What it
# does for the classes below depends on its release:
#
# - From 0.12.8 it resolves their state too, in deck order. It writes no record
#   for a disabled element and keeps its source text among the untyped objects.
#   This file reads the excluded elements from there.
# - Before 0.12.8 it emits a disabled element like an active one and only keeps
#   the evidence: the `enabled` property among the element's source-only fields,
#   and `enable`/`disable` commands in the command list. This file works out the
#   state from that evidence and removes the records of disabled elements. The
#   evidence does not hold the order of a property edit and a command, so the
#   state is sometimes an assumption; those cases are recorded and warned about.

# OpenDSS reads a yes/no value by its first letter: `y` and `t` mean yes, and
# anything else, `1` and `on` included, means no.
_dss_yes(value) = startswith(lowercase(strip(string(value))), r"[yt]")

const _DSS_QUOTES = Dict('"' => '"', '\'' => '\'', '(' => ')', '[' => ']', '{' => '}')

"""
    _dss_command_target(argument) -> Union{Nothing,Tuple{String,String}}

The lower-case `(class, name)` an OpenDSS `enable` or `disable` command names,
or `nothing` when it does not name one. OpenDSS reads the first parameter only,
with or without `object=` and quotes. The name `"*"` stands for every element
of the class; OpenDSS has no other wildcard, so `load.a*` names nothing.
"""
function _dss_command_target(argument)
    text = lowercase(strip(string(argument)))
    text = strip(replace(text, r"^object\s*=" => ""))
    isempty(text) && return nothing
    if haskey(_DSS_QUOTES, first(text))
        close = findnext(_DSS_QUOTES[first(text)], text, nextind(text, 1))
        close === nothing && return nothing
        text = strip(text[nextind(text, 1):prevind(text, close)])
    else
        text = first(split(text, r"[\s,!]"; limit=2))
    end
    parts = split(text, "."; limit=2)
    length(parts) == 2 && !any(isempty, parts) || return nothing
    return (String(parts[1]), String(parts[2]))
end

# `(class, name, enabled)` of every enable/disable command, in deck order.
function _dss_state_commands(dn)
    out = Tuple{String,String,Bool}[]
    for command in get(dn.data, :commands, [])
        length(command) == 2 || continue
        verb = lowercase(strip(string(command[1])))
        verb in ("enable", "disable") || continue
        target = _dss_command_target(command[2])
        target === nothing || push!(out, (target..., verb == "enable"))
    end
    return out
end

"""
    _dss_element_state(class, name, property, commands) -> NamedTuple

`(enabled, evidence, assumption)` of one element. `property` is its raw
`enabled` value or `nothing`. `assumption` is `nothing` when the evidence
determines the state, and otherwise says what was assumed:

- a property and a later or earlier command disagree: the command is taken to
  be the later one, because a property is usually part of the definition;
- a `class.*` command decides the state: OpenDSS applies it to the elements
  defined so far, and it is taken to follow every definition of the class.
"""
function _dss_element_state(class, name, property, commands)
    state = nothing; wildcard = false
    for (command_class, target, enabled) in commands
        command_class == class && target in (name, "*") || continue
        # A wildcard after a command by name found the element already defined.
        wildcard = target == "*" && (state === nothing || wildcard)
        state = enabled
    end
    stated = property === nothing || _dss_yes(property)
    state === nothing && return (enabled=stated, evidence="enabled property", assumption=nothing)
    word = state ? "enable" : "disable"
    assumption = if state == stated
        nothing
    elseif wildcard
        "the command `$word $class.*` comes after the definition"
    elseif property !== nothing
        "the command `$word $class.$name` comes after `enabled=$(strip(string(property)))`"
    end
    return (enabled=state, evidence="$word command", assumption=assumption)
end

# PowerIO writes capacitors and shunt reactors to one list of shunts without
# naming the class. A capacitor's susceptance is positive.
_dss_shunt_class(item) = item.b[1][1] > 0 ? "capacitor" : "reactor"

const _DSS_STATE_COLLECTIONS = (loads="load", generators="generator", ibrs="ibr",
                                shunts="shunt", transformers="transformer")

# Every source element whose state is left to this package, as
# `(class, name, collection, position, item)`. Elements PowerIO made up
# (`_pio_*`) or translated from another class have no state of their own.
function _dss_stateful_elements(dn)
    class_of = (loads=_ -> "load", generators=_ -> "generator", ibrs=_ -> "pvsystem",
                shunts=_dss_shunt_class, transformers=_ -> "transformer")
    out = NamedTuple[]
    for collection in keys(_DSS_STATE_COLLECTIONS)
        for (position, item) in enumerate(get(dn.data, collection, []))
            startswith(string(item.name), "_pio_") && continue
            _powerio_extra(item, "dss_original_element") === nothing || continue
            push!(out, (class=class_of[collection](item), name=lowercase(string(item.name)),
                        collection=collection, position=position, item=item))
        end
    end
    return out
end

# `(bus, terminal map)` of every end of a record or source element, lower case.
function _dss_ports(x)
    ends = if haskey(x, "windings") || haskey(x, :windings)
        [(w["bus"], w["terminal_map"]) for w in (x isa Dict ? x["windings"] : x.windings)]
    elseif haskey(x, "bus") || haskey(x, :bus)
        [(x["bus"], x["terminal_map"])]
    elseif haskey(x, "bus_from")
        [(x["bus_from"], x["terminal_map_from"]), (x["bus_to"], x["terminal_map_to"])]
    else
        []
    end
    # Not `collect(t)`: on an array of the source document its alias check reads
    # the whole document.
    return Tuple{String,Vector{String}}[
        (lowercase(string(b)), String[string(n) for n in t]) for (b, t) in ends]
end

# Records of the families in `_DSS_STATE_COLLECTIONS` by family and lower-case
# name, as `(path, parent, key)`. A transformer name can occur in several subtypes.
function _dss_record_index(net)
    index = Dict{Tuple{String,String},Vector{Tuple{String,Dict{String,Any},String}}}()
    for family in values(_DSS_STATE_COLLECTIONS)
        records = get(net, family, Dict{String,Any}())
        parents = family == "transformer" ?
            [("transformer.$subtype", r) for (subtype, r) in records] : [(family, records)]
        for (path, parent) in parents, key in keys(parent)
            name = lowercase(key)
            push!(get!(index, (family, name), []), ("$path.$name", parent, key))
        end
    end
    return index
end

# The records that carry the name of a source element, as `path => (parent,
# key)`. PowerIO splits a three-phase wye–wye transformer `x` into `x_1`,
# `x_2` and `x_3`.
function _dss_named_records(index, e)
    family = _DSS_STATE_COLLECTIONS[e.collection]
    found = get(index, (family, e.name), [])
    if isempty(found) && family == "transformer"
        found = reduce(vcat, [get(index, (family, "$(e.name)_$k"), []) for k in 1:3])
    end
    return Dict(path => (parent, key) for (path, parent, key) in found)
end

# Whether a record can be the translation of a source element, for two elements
# that share a record name.
function _dss_describes(item, record)
    haskey(item, :windings) &&
        return Set(first.(_dss_ports(item))) == Set(first.(_dss_ports(record)))
    return _dss_ports(item) == _dss_ports(record) &&
        (!haskey(item, :b) || (item.b[1][1] == get(record, "B_1_1", 0.0) &&
                               item.g[1][1] == get(record, "G_1_1", 0.0)))
end

# First PowerIO release that leaves out disabled elements of every class in
# `_DSS_CLASS_FAMILY` itself (eigenergy/powerio#1066).
const _DSS_STATE_RESOLVED_RELEASE = v"0.12.8"
_dss_state_resolved(dn) = dn.release >= _DSS_STATE_RESOLVED_RELEASE

const _DSS_CLASS_FAMILY = Dict("load" => "load", "generator" => "generator", "pvsystem" => "ibr",
    "capacitor" => "shunt", "reactor" => "shunt", "transformer" => "transformer")

# The disabled elements PowerIO left out, as `(class, name, props)`. PowerIO ends
# the properties of each with an `enabled=no` of its own, whatever the deck states.
function _dss_retained_disabled(dn)
    out = NamedTuple[]
    for object in get(dn.data, :untyped, [])
        class = lowercase(string(object.class))
        haskey(_DSS_CLASS_FAMILY, class) && !isempty(object.props) || continue
        # A positional value PowerIO could not name has the name `nothing`.
        props = [(name === nothing ? "" : lowercase(string(name)), string(value))
                 for (name, value) in object.props]
        last(props) == ("enabled", "no") || continue
        push!(out, (class=class, name=lowercase(string(object.name)), props=props))
    end
    return out
end

"""
    _dss_stated_ports(props) -> Vector{Tuple{String,Vector{String}}}

The `(bus, nodes)` of every end an element's `bus`, `bus1`, `bus2` and `buses`
properties state, lower case and without node 0. The last assignment to an end
counts, and an empty one states no bus. OpenDSS connects phase `k` to node `k`
where no node is written.
"""
function _dss_stated_ports(props)
    ends = Dict{Int,String}(); winding = 1; phases = 3
    for (name, value) in props
        if name == "phases"
            phases = something(tryparse(Int, strip(value)), phases)
        elseif name == "wdg"
            winding = something(tryparse(Int, strip(value)), winding)
        elseif name == "bus"
            ends[winding] = value
        elseif name in ("bus1", "bus2")
            ends[name == "bus1" ? 1 : 2] = value
        elseif name == "buses"
            for (k, bus) in enumerate(split(value, r"[\s,\[\](){}\"']+"; keepempty=false))
                ends[k] = bus
            end
        end
    end
    return map(sort!([k for (k, bus) in ends if !isempty(strip(bus))])) do k
        bus, stated... = split(lowercase(strip(ends[k])), ".")
        nodes = String[string(something(tryparse(Int, node), node)) for node in stated]
        append!(nodes, string.(length(nodes)+1:phases))
        (String(bus), unique!(filter!(!=("0"), nodes)))
    end
end

# Record the elements PowerIO left out in the form
# `_exclude_disabled_dss_equipment!` documents. The network has none of their
# records, so `records` names where an enabled element would be: the family and
# the name, without the subtype of a transformer. A capacitor or reactor whose
# second end is not node 0 of its own bus is no shunt and has none.
function _record_retained_disabled!(net, dn)
    elements = _dss_retained_disabled(dn)
    isempty(elements) && return nothing
    buses = Dict(lowercase(k) => bus for (k, bus) in get(net, "bus", Dict{String,Any}()))
    removed_buses = Set{String}(); removed_terminals = Set{String}()
    excluded = map(elements) do e
        ports = _dss_stated_ports(e.props)
        for (name, nodes) in ports
            if haskey(buses, name)
                union!(removed_terminals, ("$name.$t" for t in nodes
                    if !(t in string.(get(buses[name], "terminal_names", [])))))
            else
                push!(removed_buses, name)
            end
        end
        family = _DSS_CLASS_FAMILY[e.class]
        series = family == "shunt" && length(ports) > 1 &&
            (ports[1][1] != ports[2][1] || !isempty(ports[2][2]))
        Dict{String,Any}("class" => e.class, "name" => e.name,
            "evidence" => "state resolved by PowerIO",
            "records" => series ? String[] : ["$family.$(e.name)"])
    end
    get!(net, "_meta", Dict{String,Any}())["opendss_equipment_state"] = Dict{String,Any}(
        "excluded" => excluded, "uncertain" => Dict{String,Any}[],
        "removed_buses" => sort!(collect(removed_buses)),
        "removed_terminals" => sort!(collect(removed_terminals)))
    return nothing
end

"""
    _exclude_disabled_dss_equipment!(net, dn) -> dn

Remove the records of disabled OpenDSS elements from the network PowerIO
emitted, with the buses, terminals and control profiles nothing else uses. Returns the
source document without those elements, so that later passes do not look for
them. Runs before any derived record, such as a transformer's core shunt, is
made.

`net["_meta"]["opendss_equipment_state"]` then holds:

- `excluded`: class, name, evidence, and the removed `records` of each
  disabled element (from PowerIO 0.12.8, the family and name it would have had);
- `uncertain`: elements whose state had to be assumed (see
  [`_dss_element_state`](@ref)), or whose record PowerIO overwrote with that of
  another element of the same name;
- `removed_buses` and `removed_terminals` (`bus.node`).

The entry is absent when every element is enabled beyond doubt.

From PowerIO 0.12.8 neither input holds a disabled element, and only this entry is
made.
"""
function _exclude_disabled_dss_equipment!(net::Dict{String,Any}, dn)
    commands = _dss_state_commands(dn)
    elements = _dss_stateful_elements(dn)
    if _dss_state_resolved(dn)
        _record_retained_disabled!(net, dn)
        return dn
    end
    excluded = Dict{String,Any}[]; uncertain = Dict{String,Any}[]
    label(e) = Dict{String,Any}("class" => e.class, "name" => e.name)
    doubt!(e, enabled, reason) = push!(uncertain, merge(label(e),
        Dict{String,Any}("enabled" => enabled, "reason" => reason)))

    enabled = map(elements) do e
        state = _dss_element_state(e.class, e.name, _powerio_extra(e.item, "enabled"), commands)
        state.assumption === nothing ||
            doubt!(e, state.enabled, "assumed that $(state.assumption)")
        state.enabled || push!(excluded, merge(label(e),
            Dict{String,Any}("evidence" => state.evidence, "records" => String[])))
        state.enabled
    end
    isempty(excluded) && isempty(uncertain) && return dn

    claims = Dict{String,Vector{Int}}()
    index = _dss_record_index(net)
    named = [_dss_named_records(index, e) for e in elements]
    for (i, records) in enumerate(named), path in keys(records)
        push!(get!(claims, path, Int[]), i)
    end
    ports = Tuple{String,Vector{String}}[]
    profiles = Set{String}()
    for (entry, i) in zip(excluded, findall(!, enabled))
        append!(ports, _dss_ports(elements[i].item))
        for path in sort!(collect(keys(named[i])))
            parent, key = named[i][path]
            haskey(parent, key) || continue
            record = parent[key]
            claimants = claims[path]
            owners = length(claimants) == 1 ? claimants :
                filter(j -> _dss_describes(elements[j].item, record), claimants)
            rivals = filter(j -> enabled[j], claimants)
            if i in owners && !any(j -> enabled[j], owners)
                append!(ports, _dss_ports(record))
                haskey(record, "control_profile") && push!(profiles, record["control_profile"])
                delete!(parent, key)
                push!(entry["records"], path)
                foreach(j -> doubt!(elements[j], true, "missing from the import: PowerIO " *
                    "kept only the disabled $(elements[i].class).$(elements[i].name) of the " *
                    "two that share the record name `$path`"), rivals)
            elseif i in owners || isempty(owners)
                doubt!(elements[i], false, "`$path` was kept: it can also be the enabled " *
                    join(("$(elements[j].class).$(elements[j].name)" for j in rivals), ", "))
            end
        end
    end
    for family in ("load", "generator", "ibr", "shunt")
        haskey(net, family) && isempty(net[family]) && delete!(net, family)
    end
    if haskey(net, "transformer")
        filter!(p -> !isempty(p.second), net["transformer"])
        isempty(net["transformer"]) && delete!(net, "transformer")
    end
    used = Set(get(r, "control_profile", nothing) for r in values(get(net, "ibr", Dict())))
    if haskey(net, "control_profile")
        foreach(id -> id in used || delete!(net["control_profile"], id), profiles)
        isempty(net["control_profile"]) && delete!(net, "control_profile")
    end

    buses, terminals = _drop_unreached_ports!(net, ports)
    get!(net, "_meta", Dict{String,Any}())["opendss_equipment_state"] = Dict{String,Any}(
        "excluded" => excluded, "uncertain" => uncertain,
        "removed_buses" => buses, "removed_terminals" => terminals)

    gone = Set((e.collection, e.position) for (e, on) in zip(elements, enabled) if !on)
    data = (; (collection in keys(_DSS_STATE_COLLECTIONS) ?
        collection => [x for (k, x) in enumerate(items) if !((collection, k) in gone)] :
        collection => items for (collection, items) in pairs(dn.data))...)
    return merge(dn, (data=data,))
end

# Remove the given `(bus, terminals)` that no remaining component reaches.
# OpenDSS has no such node, because a node exists only through its elements.
function _drop_unreached_ports!(net, ports)
    buses = get(net, "bus", Dict{String,Any}())
    keys_by_name = Dict(lowercase(k) => k for k in keys(buses))
    # PowerIO leaves node 0 of a PVSystem as "0" and names the grounded
    # terminal it stands for only on the bus.
    grounded(name) = haskey(keys_by_name, name) ? string.(get(
        buses[keys_by_name[name]], "perfectly_grounded_terminals", String[])) : String[]
    nodes(name, terminals) = "0" in terminals ?
        union(filter(!=("0"), terminals), grounded(name)) : terminals
    reached = Set{Tuple{String,String}}()
    visit(record) = for (bus, terminals) in _dss_ports(record), t in nodes(bus, terminals)
        push!(reached, (bus, t))
    end
    for (family, records) in net
        records isa Dict && !(family in ("bus", "_meta", "meta", "extras")) || continue
        for record in values(records)
            record isa Dict || continue
            family == "transformer" ? foreach(visit, values(record)) : visit(record)
        end
    end
    reached_buses = Set(first.(reached))
    removed_buses = String[]; removed_terminals = String[]
    for (name, terminals) in ports
        id = get(keys_by_name, name, nothing)
        id !== nothing && haskey(buses, id) || continue
        bus = buses[id]
        unreached = filter(t -> !((name, t) in reached), nodes(name, terminals))
        for field in ("terminal_names", "perfectly_grounded_terminals")
            haskey(bus, field) || continue
            field == "terminal_names" && append!(removed_terminals,
                ["$name.$t" for t in unique(unreached) if t in bus[field]])
            filter!(t -> !(string(t) in unreached), bus[field])
            field == "perfectly_grounded_terminals" && isempty(bus[field]) && delete!(bus, field)
        end
        if !(name in reached_buses)
            delete!(buses, id)
            push!(removed_buses, name)
        end
    end
    filter!(t -> !(first(split(t, ".")) in removed_buses), removed_terminals)
    return sort!(removed_buses), sort!(removed_terminals)
end

_dss_scope(e) = _powerio_scope(_DSS_STATE_COLLECTIONS[e.collection], e.name)

# Ledger scopes of the elements whose `enabled` property decided their presence.
# From PowerIO 0.12.8 only the elements left out still show the property.
_dss_enabled_scopes(dn) = _dss_state_resolved(dn) ?
    String[_powerio_scope(_DSS_CLASS_FAMILY[e.class], e.name) for e in _dss_retained_disabled(dn)] :
    String[_dss_scope(e) for e in _dss_stateful_elements(dn)
           if _powerio_extra(e.item, "enabled") !== nothing]

# Ledger scopes that belong to excluded elements only; `dn` holds the enabled ones.
function _dss_excluded_scopes(net, dn)
    state = get(get(net, "_meta", Dict()), "opendss_equipment_state", nothing)
    state === nothing && return Set{String}()
    return setdiff(Set(_powerio_scope(_DSS_CLASS_FAMILY[e["class"]], e["name"]) for e in state["excluded"]),
                   Set(_dss_scope(e) for e in _dss_stateful_elements(dn)))
end

const _DSS_LISTED_ELEMENTS = 8

"""
    _dss_equipment_state_findings(net) -> Vector{Finding}

What the import did about disabled OpenDSS equipment, read from
`_meta["opendss_equipment_state"]`: `W.PROV.DSS_DISABLED_EXCLUDED` and
`W.PROV.DSS_STATE_UNCERTAIN`.
"""
function _dss_equipment_state_findings(net::Dict{String,Any})
    out = Finding[]
    record = get(get(net, "_meta", Dict()), "opendss_equipment_state", nothing)
    record isa AbstractDict || return out
    listed(items) = join(items[1:min(end, _DSS_LISTED_ELEMENTS)], "; ") *
        (length(items) > _DSS_LISTED_ELEMENTS ? "; … ($(length(items)) in total)" : "")
    named(e) = "$(e["class"]).$(e["name"])"
    excluded = record["excluded"]
    isempty(excluded) || push!(out, Finding(WARNING, "W.PROV.DSS_DISABLED_EXCLUDED",
        :provenance, :network, nothing,
        "$(length(excluded)) OpenDSS element(s) are disabled in the deck and were left out of " *
        "the network, as OpenDSS leaves them out of its solution: $(listed(named.(excluded))). Before " *
        "PowerIO 0.12.8, an element defined with `like=` a disabled one can be left out by " *
        "mistake; if one is listed here, state `enabled=yes` on it.",
        Dict{String,Any}("excluded" => excluded, "removed_buses" => record["removed_buses"],
                         "removed_terminals" => record["removed_terminals"])))
    uncertain = record["uncertain"]
    isempty(uncertain) || push!(out, Finding(WARNING, "W.PROV.DSS_STATE_UNCERTAIN",
        :provenance, :network, nothing,
        "Whether $(length(uncertain)) OpenDSS element(s) are enabled could not be read with " *
        "certainty: " * listed(["$(named(e)) (taken as $(e["enabled"] ? "enabled" : "disabled"); $(e["reason"]))"
                                for e in uncertain]) *
        ". Compare them with the deck. To remove the doubt, state each element once, by " *
        "`enabled=` in its definition or by one command that names it, and give elements distinct names.",
        Dict{String,Any}("uncertain" => uncertain)))
    return out
end
