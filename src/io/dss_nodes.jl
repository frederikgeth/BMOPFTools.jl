# The OpenDSS node number of every terminal of a case, for `to_dss`.
#
# An OpenDSS node is a number, and PowerIO writes a terminal that is a number as it is.
# It numbers any other terminal by its position on the bus, which puts phase c of a
# lateral `[c, n]` on node 1. So `to_dss` numbers the terminals first, on a copy:
#
#   1, 2, 3   phases a, b and c: by the label (`_phase_rank`); by the order in which a
#             three-phase source lists phases with other names; or, for a label that
#             neither covers, by the phase that lines, closed switches and regulators
#             join it to
#   4         the neutral of the bus
#   0         a perfectly grounded terminal. PowerIO writes this node for every
#             terminal in `perfectly_grounded_terminals`, whatever its number here
#   its own   a label that is a number already, such as the "5" of a winding midpoint
#
# A terminal that none of these gives a number of its own gets a free one. The circuit
# is then still right, as no two conductors of a bus share a node, but the number does
# not say which phase it is: `W.EXPORT.DSS_NODE_ASSIGNED` lists these terminals.

const _DSS_NEUTRAL_NODE = 4

# A terminal whose node number states no phase or neutral, and why.
const _DSSAssignedNode = @NamedTuple{bus::String, terminal::String, node::Int, reason::String}

struct _DSSNodeMap
    nodes::Dict{String,Dict{String,Int}}    # bus => terminal => node, never 0
    grounded::Dict{String,Set{String}}      # terminals that PowerIO writes as node 0
    neutrals::Dict{String,Set{String}}      # terminals with the role of a neutral
    assigned::Vector{_DSSAssignedNode}
end

# Calls `f(bus, map, record, side)` for each terminal map of the case. `side` is "",
# "_from" or "_to", the suffix of the fields of that end.
function _each_ac_terminal_map(f, net)
    visit(record, side) = record isa AbstractDict &&
        get(record, "terminal_map$side", nothing) isa AbstractVector &&
        f(string(get(record, "bus$side", "")), record["terminal_map$side"], record, side)
    for kind in ("load", "generator", "voltage_source", "shunt", "ibr", "capacitor")
        foreach(r -> visit(r, ""), values(_table(net, kind)))
    end
    for kind in ("line", "switch"), record in values(_table(net, kind)), side in ("_from", "_to")
        visit(record, side)
    end
    for units in values(_table(net, "transformer")), unit in _records(units)
        visit(unit, "_from")
        visit(unit, "_to")
        windings = get(unit, "windings", nothing)
        windings isa AbstractVector && foreach(w -> visit(w, ""), windings)
    end
end

# The phases of the sources that name them otherwise than `_phase_rank` knows.
function _source_label_ranks(net, is_return)
    ranks = Dict{String,Int}()
    for (_, source) in _ordered(_table(net, "voltage_source"))
        source isa AbstractDict || continue
        bus, labels = string(get(source, "bus", "")), _labels(get(source, "terminal_map", nothing))
        phases = filter(t -> !is_return(bus, t), labels)
        all(t -> _phase_rank(t) !== nothing, phases) && continue
        found = _source_phase_ranks(phases)
        found === nothing || foreach((t, k) -> get!(ranks, t, k), phases, found)
    end
    ranks
end

function _dss_node_map(net::Dict{String,Any})
    roles = _terminal_roles(net)
    buses = _table(net, "bus")
    # A terminal that only a component names is a node in the deck too.
    labels = Dict{String,Vector{String}}(string(id) =>
        bus isa AbstractDict ? unique!(_labels(get(bus, "terminal_names", nothing))) : String[] for (id, bus) in buses)
    _each_ac_terminal_map(net) do bus, map, _, _
        own = get!(() -> String[], labels, bus)
        foreach(t -> t in own || push!(own, t), _labels(map))
    end
    grounded = Dict(id => Set(_labels(get(_table(buses, id), "perfectly_grounded_terminals", nothing))) for id in keys(labels))
    neutral = Dict(id => _declared_bus_neutral(roles, get(buses, id, nothing)) for id in keys(labels))
    is_neutral(id, t) = t == neutral[id] || t in roles.neutral && !(t in roles.phase)
    is_return(id, t) = is_neutral(id, t) || t in roles.earth && !(t in roles.phase)
    neutrals = Dict(id => Set(filter(t -> is_neutral(id, t), names)) for (id, names) in labels)

    source_ranks = _source_label_ranks(net, is_return)
    rank(t) = get(() -> _phase_rank(t), source_ranks, t)
    own_number(t) = (n = tryparse(Int, t); n !== nothing && n > 0 && string(n) == t ? n : nothing)
    # The phase of a conductor, from every terminal of it with a known one.
    traced = Dict{Tuple{String,String},Union{Nothing,Int}}()
    unnamed(id, t) = !is_return(id, t) && rank(t) === nothing && own_number(t) === nothing
    conductor = any(unnamed(id, t) for (id, names) in labels for t in names) ? _conductor_lookup(net) : nothing
    if conductor !== nothing
        for (id, names) in labels, t in names
            k = is_return(id, t) ? nothing : rank(t)
            k === nothing && continue
            c = conductor(id, t)
            traced[c] = get(traced, c, k) == k ? k : nothing
        end
    end

    nodes = Dict{String,Dict{String,Int}}()
    assigned = _DSSAssignedNode[]
    pending = Dict{String,Vector{Tuple{String,String}}}()       # label => (bus, reason)
    for (id, names) in _ordered(labels)
        own = nodes[id] = Dict{String,Int}()
        # The neutral of the bus comes before a second one, and a conductor before a
        # terminal that is at node 0 whatever its number.
        for t in sort(names; by=t -> (t in grounded[id], t != neutral[id]))
            reason = "phase_not_shown"
            node = if is_neutral(id, t)
                _DSS_NEUTRAL_NODE
            elseif t in roles.earth && !(t in roles.phase)
                reason = "earth_conductor"
                nothing
            else
                something(rank(t), own_number(t), conductor === nothing ? nothing : get(traced, conductor(id, t), nothing), Some(nothing))
            end
            if node !== nothing && !(node in values(own))
                own[t] = node
            else
                node === nothing || (reason = "node_taken")
                push!(get!(() -> Tuple{String,String}[], pending, t), (id, reason))
            end
        end
    end
    # A label has the same free number on every bus: one of a, b, c if it may be a phase.
    for (t, places) in _ordered(pending)
        first_free = all(p -> p[2] == "phase_not_shown", places) ? 1 : _DSS_NEUTRAL_NODE + 1
        used = Set{Int}(n for (id, _) in places for n in values(nodes[id]))
        node = first(n for n in Iterators.countfrom(first_free) if n != _DSS_NEUTRAL_NODE && !(n in used))
        for (id, reason) in places
            nodes[id][t] = node
            t in grounded[id] || push!(assigned, (bus=id, terminal=t, node=node, reason=reason))
        end
    end
    _DSSNodeMap(nodes, grounded, neutrals, sort!(assigned))
end

# `net` with each terminal renamed to its node number. The input is not changed.
function _with_dss_nodes(net::Dict{String,Any}, map::_DSSNodeMap)
    out = Dict{String,Any}(k => k in ("_meta", "meta") ? v : deepcopy(v) for (k, v) in net)
    names = Dict(id => Dict(t => string(n) for (t, n) in own) for (id, own) in map.nodes)
    _remap_terminal_maps!(out, names)
    for (id, bus) in _table(out, "bus")
        bus isa AbstractDict || continue
        for field in ("terminal_names", "perfectly_grounded_terminals")
            get(bus, field, nothing) isa AbstractVector && (bus[field] = String[get(names[id], t, t) for t in _labels(bus[field])])
        end
        delete!(bus, "neutral_terminal")
    end
    # The roles of the numbers. A number can have another role on another bus only
    # where it was assigned.
    neutral = Set(names[id][t] for (id, own) in map.neutrals for t in own)
    phase = setdiff(Set(n for own in values(names) for n in values(own)), neutral)
    out["terminal_conventions"] = Dict{String,Any}(
        "phase" => sort!(collect(phase)), "neutral" => sort!(collect(neutral)), "earth" => String[])
    out
end

"""
    _neutral_last(net, map) -> net

OpenDSS reads the nodes of a multi-conductor wye element by position, with the neutral
last; BMOPF finds the neutral by its role, wherever the map lists it. Return a copy
in which loads, generators, inverters, capacitors and the wye windings of three-phase
transformers list it last. The per-coil fields follow the phases and keep their order; a
per-conductor `i_max` moves with the map. Windings with two terminals are left alone,
since their order is the polarity of the coil, and so are center-tap windings.
"""
function _neutral_last(net::Dict{String,Any}, map::_DSSNodeMap)
    function moved(record, side="")
        record isa AbstractDict || return record
        bus, labels = string(get(record, "bus$side", "")), _labels(get(record, "terminal_map$side", nothing))
        at = findall(in(get(map.neutrals, bus, ())), labels)
        (length(at) == 1 && only(at) < length(labels)) || return record
        order = push!(deleteat!(collect(eachindex(labels)), at), only(at))
        changed = copy(record)
        changed["terminal_map$side"] = labels[order]
        limit = get(record, "i_max$side", nothing)
        limit isa AbstractVector && length(limit) == length(labels) && (changed["i_max$side"] = limit[order])
        changed
    end
    is_delta(record) = uppercase(string(get(record, "configuration", ""))) == "DELTA"
    out = copy(net)
    for kind in ("load", "generator", "ibr", "capacitor")
        haskey(net, kind) || continue
        out[kind] = Dict{String,Any}(id => r isa AbstractDict && is_delta(r) ? r : moved(r) for (id, r) in _table(net, kind))
    end
    transformers = _table(net, "transformer")
    isempty(transformers) && return out
    out["transformer"] = Dict{String,Any}(subtype => units for (subtype, units) in transformers)
    for (subtype, side) in (("wye_delta", "_from"), ("delta_wye", "_to"))
        haskey(transformers, subtype) &&
            (out["transformer"][subtype] = Dict{String,Any}(id => moved(t, side) for (id, t) in transformers[subtype]))
    end
    for subtype in WINDING_LIST_SUBTYPES
        haskey(transformers, subtype) || continue
        out["transformer"][subtype] = Dict{String,Any}(id => begin
            windings = t isa AbstractDict ? get(t, "windings", nothing) : nothing
            windings isa AbstractVector ? merge(t, Dict{String,Any}("windings" => Any[
                w isa AbstractDict && !is_delta(w) && length(_labels(get(w, "terminal_map", nothing))) > 2 ? moved(w) : w
                for w in windings])) : t
        end for (id, t) in transformers[subtype])
    end
    out
end

# PowerIO writes a two-terminal element as `conn=delta` unless one of its terminals is
# perfectly grounded. Between a phase and a neutral the connection is wye.
function _write_dss_neutral_connections(text, map::_DSSNodeMap)
    with_neutral = Set(lowercase(id) for (id, own) in map.neutrals
        if any(t -> map.nodes[id][t] == _DSS_NEUTRAL_NODE && !(t in map.grounded[id]), own))
    pattern = r"^(New (?:Load|Generator|PVSystem|Capacitor)\..+? bus1=\"?([^\s\"]+?)\.\d+\.(\d+)\"? phases=1 conn=)delta(?=\s|$)"mi
    replace(text, pattern => function (line)
        m = match(pattern, line)
        m[3] == string(_DSS_NEUTRAL_NODE) && lowercase(m[2]) in with_neutral ? "$(m[1])wye" : String(line)
    end)
end

# Give the terminals of a re-imported deck the labels of the exported case, from the
# node numbers written. A node that several terminals of a bus share keeps its name.
function _restore_dss_labels!(target::Dict{String,Any}, map::_DSSNodeMap)
    names = Dict{String,Dict{String,String}}()
    for (id, bus) in _table(target, "bus")
        own = get(map.nodes, id, nothing)
        own === nothing && continue
        written = Dict{Int,Vector{String}}()
        for (t, n) in own
            push!(get!(() -> String[], written, t in map.grounded[id] ? 0 : n), t)
        end
        labels = _labels(get(bus, "terminal_names", nothing))
        earthed = _labels(get(bus, "perfectly_grounded_terminals", nothing))
        found = Dict{String,String}()
        for t in labels
            # A perfectly grounded terminal of an OpenDSS deck is its node 0.
            node = t in earthed ? 0 : t == "n" ? _DSS_NEUTRAL_NODE : something(_phase_rank(t), tryparse(Int, t), -1)
            at = get(written, node, String[])
            length(at) == 1 && (found[t] = only(at))
        end
        # A label that stays must not become one that another terminal now has.
        allunique(get(found, t, t) for t in labels) || continue
        names[id] = found
        for field in ("terminal_names", "perfectly_grounded_terminals")
            get(bus, field, nothing) isa AbstractVector && (bus[field] = [get(found, t, t) for t in _labels(bus[field])])
        end
        neutral = get(bus, "neutral_terminal", nothing)
        neutral isa AbstractString && (bus["neutral_terminal"] = get(found, neutral, neutral))
    end
    _remap_terminal_maps!(target, names)
    target
end

function _dss_node_finding(map::_DSSNodeMap)
    isempty(map.assigned) && return nothing
    shown = join(("$(a.bus).$(a.terminal) => node $(a.node)" for a in first(map.assigned, 5)), ", ")
    length(map.assigned) > 5 && (shown *= ", ...")
    Finding(WARNING, "W.EXPORT.DSS_NODE_ASSIGNED", :provenance, :network, nothing,
        "$(length(map.assigned)) terminal(s) have a free OpenDSS node number, which does not say " *
        "which phase or neutral they are: $shown.",
        Dict{String,Any}("assigned" => [Dict{String,Any}("bus" => a.bus, "terminal" => a.terminal,
            "node" => a.node, "reason" => a.reason) for a in map.assigned]))
end
