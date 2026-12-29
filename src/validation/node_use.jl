# validation/node_use.jl
#
# Which kinds of element use each terminal, and the integrity checks that follow from
# it: references to buses and terminals, wye devices without a neutral, terminals that
# no branch wires or nothing uses, and winding terminals that nothing fixes.
#
# The columns of `NetworkTables` clear the elements without a fault. The rest are few and
# are judged on their records, which hold what the case says.

# How the elements at a node use it, as bits.
const _BY_BRANCH  = 0x01    # a line or a switch, open or closed
const _BY_WINDING = 0x02    # a transformer
const _BY_DEVICE  = 0x04    # a load, generator, voltage source or IBR
const _BY_SHUNT   = 0x08    # a shunt or capacitor
const _BY_GROUND  = 0x10    # a perfect ground

struct _NodeUse
    x::_Numbers
    use::Vector{UInt8}      # per node: the bits above
    source_buses::Set{Int32}
end

# Computed once per analysis run.
_node_use(net::Dict{String,Any})::_NodeUse =
    _memoized(() -> _NodeUse(_topology_tables(net)), :node_use, net)

# Every pair of a bus column and a terminal map: `(kind, side, buses, maps, bit)`.
_element_ends(t::NetworkTables) = (
    (:line, "_from", t.line.bus_from, t.line.terminal_map_from, _BY_BRANCH),
    (:line, "_to", t.line.bus_to, t.line.terminal_map_to, _BY_BRANCH),
    (:switch, "_from", t.switch.bus_from, t.switch.terminal_map_from, _BY_BRANCH),
    (:switch, "_to", t.switch.bus_to, t.switch.terminal_map_to, _BY_BRANCH),
    (:transformer, "_from", t.transformer.bus_from, t.transformer.terminal_map_from, _BY_WINDING),
    (:transformer, "_to", t.transformer.bus_to, t.transformer.terminal_map_to, _BY_WINDING),
    (:winding, "", t.winding.bus, t.winding.terminal_map, _BY_WINDING),
    (:load, "", t.load.bus, t.load.terminal_map, _BY_DEVICE),
    (:generator, "", t.generator.bus, t.generator.terminal_map, _BY_DEVICE),
    (:voltage_source, "", t.voltage_source.bus, t.voltage_source.terminal_map, _BY_DEVICE),
    (:ibr, "", t.ibr.bus, t.ibr.terminal_map, _BY_DEVICE),
    (:shunt, "", t.shunt.bus, t.shunt.terminal_map, _BY_SHUNT),
    (:capacitor, "", t.capacitor.bus, t.capacitor.terminal_map, _BY_SHUNT))

function _NodeUse(t::NetworkTables)
    x = _Numbers(t)
    u = _NodeUse(x, zeros(UInt8, length(t.node.terminal)), Set{Int32}())
    foreach(end_ -> _mark_ends!(u, end_...), _element_ends(t))
    for b in eachindex(t.bus.id)
        given = _given(t, :bus, b, "perfectly_grounded_terminals")
        if given === nothing
            foreach(n -> t.node.grounded[n] && _mark!(u, n, _BY_GROUND), bus_nodes(t, b))
        elseif given isa AbstractVector
            foreach(label -> _mark!(u, _node_number!(x, t.bus.id[b], string(label)), _BY_GROUND), given)
        end
    end
    for (i, b) in enumerate(t.voltage_source.bus)
        bus = _bus_number!(x, :voltage_source, i, "bus", b)
        bus == 0 || push!(u.source_buses, bus)
    end
    return u
end

function _mark_ends!(u::_NodeUse, kind, side, buses, maps, bit)
    for i in eachindex(buses)
        foreach(n -> _mark!(u, n, bit), _end_nodes!(u.x, kind, side, buses, maps, i))
    end
end
function _mark!(u::_NodeUse, n, bit)
    while length(u.use) < n                     # a node that the case does not declare
        push!(u.use, 0x00)
    end
    u.use[n] |= bit
    return nothing
end
_is_used(u::_NodeUse, n, bits=0xff) = n <= length(u.use) && u.use[n] & bits != 0

# The nodes that a terminal map names, also the undeclared ones.
function _end_nodes!(x::_Numbers, kind, side, buses, maps, i)
    key = "terminal_map" * side
    _given(x.t, kind, i, key) === nothing && return maps[i]
    return _map_numbers!(x, kind, i, key, maps[i], _bus_number!(x, kind, i, "bus" * side, buses[i]))
end

# Whether an element end names a declared bus and at least one terminal, all declared.
_is_resolved(t::NetworkTables, kind, key, buses, maps, i) =
    buses[i] != 0 && !isempty(maps[i]) && _given(t, kind, i, key) === nothing

# ── References to buses and terminals ────────────────────────────────────────

# One Finding per broken reference; returns their number.
function _check_references!(net, findings)
    t = _topology_tables(net)
    before = length(findings)
    roles = _index_roles(net)
    for (kind, table) in (("line", t.line), ("switch", t.switch))
        for i in _unresolved_branches(t, Symbol(kind), table)
            id = table.id[i]
            _check_connection_reference!(findings, net, (; kind, id, subtype=nothing, component=net[kind][id]), roles)
        end
    end
    for record in _transformer_records(net)
        _check_connection_reference!(findings, net, record, roles)
    end
    # The integrity check owns the grounding references of a bus, so they are not
    # repeated as role warnings.
    for b in eachindex(t.bus.id)
        given = _given(t, :bus, b, "perfectly_grounded_terminals")
        given === nothing && continue
        _terminal_labels(given) === nothing ? _grounded_list_shape!(findings, t.bus.id[b]) :
            _check_declared_terminals!(findings, net, "bus", t.bus.id[b], t.bus.id[b], given;
                                       field="perfectly_grounded_terminals")
    end
    for (kind, table) in ((:load, t.load), (:generator, t.generator), (:shunt, t.shunt),
                          (:voltage_source, t.voltage_source), (:ibr, t.ibr))
        _check_device_references!(findings, net, t, kind, table)
    end
    return length(findings) - before
end

_unresolved_branches(t, kind, table) = [i for i in eachindex(table.id)
    if !(_is_resolved(t, kind, "terminal_map_from", table.bus_from, table.terminal_map_from, i) &&
         _is_resolved(t, kind, "terminal_map_to", table.bus_to, table.terminal_map_to, i) &&
         (kind !== :switch || length(table.terminal_map_from[i]) == length(table.terminal_map_to[i])))]

function _check_device_references!(findings, net, t, kind, table)
    for (i, id) in enumerate(table.id)
        _is_resolved(t, kind, "terminal_map", table.bus, table.terminal_map, i) && continue
        record = net[String(kind)][id]
        bus = record isa AbstractDict ? get(record, "bus", nothing) : nothing
        bus isa AbstractString || continue
        if table.bus[i] == 0
            push!(findings, Finding(ERROR, "E.INT.UNKNOWN_BUS", :integrity, kind, id,
                "$kind '$id' references unknown bus '$bus'.", Dict{String,Any}("bus" => bus)))
        else
            _check_declared_terminals!(findings, net, String(kind), id, bus,
                                       get(record, "terminal_map", String[]); field="terminal_map")
        end
    end
end

function _check_declared_terminals!(findings, net, kind, id, bus, map; field)
    _index_strings(map) || return
    # Schema/indexing evidence owns malformed terminal declarations. A
    # reference cannot be declared missing when the target set is unknown.
    record = net["bus"][bus]
    names = record isa AbstractDict ? get(record, "terminal_names", nothing) : nothing
    _index_strings(names) || return
    bad = [t for t in map if !(t in names)]
    isempty(bad) && return
    push!(findings, Finding(ERROR, "E.INT.UNKNOWN_TERMINAL", :integrity, Symbol(kind), id,
        "$kind '$id' $field references terminal(s) $(bad) not defined at bus '$bus'.",
        Dict{String,Any}("bus" => bus, "terminals" => bad, "field" => field)))
    return
end

# ── Wye devices without a neutral ────────────────────────────────────────────

# Decided from the device map with the helper the solver uses: when the map holds no
# neutral-role terminal, each coil is applied between its phase terminal and the 0 V
# reference. Whether the bus has a neutral does not change that; it only changes what
# the reader should check.
#
# With a malformed `terminal_conventions` block the roles are indeterminate and nothing
# is concluded here; `E.CONV.DECLARATION_INVALID` reports the declaration and
# `W.INT.DEVICE_INDEXING_UNASSESSED` the affected devices.
function _check_wye_without_neutral!(net, findings)
    roles = _index_roles(net)
    roles === nothing && return
    t = _topology_tables(net)
    is_neutral = Bool[label in roles.neutral for label in t.node.terminal.pool]
    for (kind, table) in ((:load, t.load), (:generator, t.generator)), i in eachindex(table.id)
        table.configuration[i] == "WYE" && table.bus[i] != 0 || continue
        _given(t, kind, i, "terminal_map") === nothing &&
            any(n -> is_neutral[t.node.terminal.code[n]], table.terminal_map[i]) && continue
        id = table.id[i]; bus = t.bus.id[table.bus[i]]
        map = get(net[String(kind)][id], "terminal_map", nothing)
        _index_strings(map) && !isempty(map) || continue
        _neutral_pos(map, roles.neutral) === nothing || continue
        bus_neutrals = sort!(String[t.node.terminal[n] for n in bus_nodes(t, table.bus[i])
                                    if is_neutral[t.node.terminal.code[n]]])
        where = isempty(bus_neutrals) ?
            "at bus '$bus', which has no neutral terminal" :
            "with no neutral in its terminal map, although bus '$bus' has " *
                "$(join(bus_neutrals, ", "))"
        push!(findings, Finding(WARNING, "W.INT.WYE_WITHOUT_NEUTRAL", :integrity, kind, id,
            "$kind '$id' is wye-configured $where. The solver then " *
            "applies each coil between its phase terminal and the 0 V " *
            "reference. Confirm which connection was intended: an " *
            "earth-referenced or neutral-reduced wye (as modeled), a wye " *
            "whose star point is a terminal (add it to the map), or a " *
            "delta device (use DELTA).",
            Dict{String,Any}("bus" => bus, "terminal_map" => string.(map),
                "bus_neutral_terminals" => bus_neutrals,
                "modeled_reference" => "phase_to_reference")))
    end
end

# ── Floating and unused terminals ────────────────────────────────────────────

# A phase terminal that only appears in the map of a load, generator or IBR but has no
# branch (line, switch or transformer) on the same bus is physically floating: KCL
# reduces to 0=0 there and the voltage variable is decoupled from the rest of the
# network. Neutrals are excluded (they are often grounded implicitly). So are the
# terminals of a voltage-source bus: the source pins the voltage regardless of branch
# wiring. Returns the number of devices.
function _check_floating_terminals!(net, findings)
    u = _node_use(net); (; x) = u; t = x.t
    roles = _index_roles(net)
    before = length(findings)
    for (kind, table) in ((:load, t.load), (:generator, t.generator), (:ibr, t.ibr)), i in eachindex(table.id)
        nodes = _end_nodes!(x, kind, "", table.bus, table.terminal_map, i)
        all(n -> _is_used(u, n, _BY_BRANCH | _BY_WINDING), nodes) && continue
        given = _given(t, kind, i, "terminal_map")
        given === nothing || _index_strings(given) || continue
        b = _bus_number!(x, kind, i, "bus", table.bus[i])
        b in u.source_buses && continue
        id = table.id[i]; bus = x.bus_names[b]
        neutral = _index_bus_neutral(net, bus, roles)
        floating = String[last(_node_name(x, n)) for n in nodes if !_is_used(u, n, _BY_BRANCH | _BY_WINDING)]
        filter!(!=(neutral), floating)
        isempty(floating) && continue
        push!(findings, Finding(WARNING, "W.INT.FLOATING_LOAD_TERMINAL", :integrity, kind, id,
            "$kind '$id' at bus '$bus' has phase terminal(s) $floating " *
            "that are not wired by any branch — the voltage at those " *
            "terminals is decoupled from the network (floating), making " *
            "KCL trivially satisfied and the load constraint degenerate.",
            Dict{String,Any}("bus" => bus, "terminals" => floating)))
    end
    return length(findings) - before
end

# A terminal in `terminal_names` that no element at the bus uses (branch end or nodal
# element) adds a free voltage variable with no KCL constraint: numeric overhead and
# almost always a conversion artifact or copy-paste error. A perfectly grounded terminal
# is a declared reference at zero volts, not a free variable, and a source pins every
# terminal of its bus. Returns the number of buses.
function _check_unused_terminals!(net, findings)
    u = _node_use(net); t = u.x.t
    before = length(findings)
    for (b, id) in enumerate(t.bus.id)
        all(n -> _is_used(u, n), bus_nodes(t, b)) && continue
        b in u.source_buses && continue
        unused = sort!(String[t.node.terminal[n] for n in bus_nodes(t, b) if !_is_used(u, n)])
        push!(findings, Finding(WARNING, "W.INT.UNUSED_BUS_TERMINAL", :integrity, :bus, id,
            "Bus '$id' declares terminal(s) $unused in terminal_names " *
            "that are not referenced by any component at that bus — these " *
            "are free voltage variables with no KCL constraint; remove them " *
            "from terminal_names or verify the connection is not missing.",
            Dict{String,Any}("bus" => id, "terminals" => unused)))
    end
    return length(findings) - before
end
