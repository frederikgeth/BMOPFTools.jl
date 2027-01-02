# analysis/topology.jl
#
# What the connectivity pass and the switch scenarios read of a network, on
# `NetworkTables`: the branches of the bus graph, the DC links and the galvanic
# zones. Buses, nodes and branches are numbers; names are looked up for output.
#
# A case must be readable here even when it is faulty, so `_topology(net)` uses the
# tolerant reading of `_read_network`: a reference that names nothing is row 0, a
# terminal that its bus does not have is node 0, and `_given` returns the original.

@enum _BranchKind::UInt8 _LINE_BRANCH _SWITCH_BRANCH _TRANSFORMER_BRANCH _WINDING_BRANCH _DC_LINK_BRANCH

# One branch between two declared buses. `row` is a row of the table of its kind: for
# `_WINDING_BRANCH` the winding that is joined to winding 1 of its unit, and for
# `_DC_LINK_BRANCH` an index into `dc_links`.
struct _Branch
    kind::_BranchKind
    row::Int32
    from::Int32
    to::Int32
    neutral_only::Bool      # a line or switch without a phase conductor
end

struct _Topology
    t::NetworkTables
    # The records behind the tables, for what has not moved to them: transformer
    # banks and the comparison of parallel lines. `nothing` for tables on their own.
    case::Union{Nothing,Dict{String,Any}}
    roles::Union{Nothing,TerminalRoles}
    returns::Vector{Bool}               # nodes whose label is only a neutral or earth label
    banks::NamedTuple                   # of `_transformer_bank_groups`
    branches::Vector{_Branch}           # in service: lines, closed switches, transformers, DC links
    skipped_ids::Vector{String}         # "kind:id" of branches without two declared buses
    dc_links::Vector{@NamedTuple{island::String, buses::Vector{Int32}}}
end

# The fields that the analyses on tables read: those of the topology, then those of the
# earthing, of the voltage reference and of the size checks. The others are not read, so a large case takes less time.
const _TOPOLOGY_FIELDS = ("bus", "bus_from", "bus_to", "terminal_map", "terminal_map_from",
    "terminal_map_to", "open_switch", "G", "B", "v_angle", "dc_bus", "dc_bus_from", "dc_bus_to",
    "linecode", "inline", "length", "R_series", "X_series", "G_from", "B_from", "G_to", "B_to",
    "p_nom", "q_nom", "p_max", "s_max", "configuration",
    "v_min", "v_max", "vpn_min", "vpn_max", "vpp_min", "vpp_max")
const _TOPOLOGY_COLLECTIONS = ("bus", "linecode", "line", "switch", "transformer", "shunt", "capacitor", "load",
    "generator", "voltage_source", "ibr", "dc_bus", "dc_branch", "terminal_conventions")
const _NOT_TOPOLOGY_FIELDS = setdiff(
    Set(String(f) for T in fieldtypes(NetworkTables) if T <: ElementTable for f in fieldnames(T)),
    _TOPOLOGY_FIELDS)

# Computed once per analysis run.
_topology(net::Dict{String,Any})::_Topology =
    _memoized(() -> _Topology(_topology_tables(net), net, _index_roles(net)), :topology, net)
_topology_tables(net::Dict{String,Any})::NetworkTables = _memoized(:topology_tables, net) do
    part = Dict{String,Any}(k => net[k] for k in _TOPOLOGY_COLLECTIONS if haskey(net, k))
    _read_network(part; unread=_NOT_TOPOLOGY_FIELDS, tolerant=true)
end
_topology(t::NetworkTables) = _Topology(t, nothing, _table_roles(t))

# The roles as `_terminal_roles` resolves them from the dictionary.
function _table_roles(t::NetworkTables)
    haskey(t.document, "terminal_conventions") && return _terminal_roles(t.document)
    labels = Set(t.node.terminal)
    neutral = Set{String}(filter(_is_convention_neutral, labels))
    TerminalRoles(setdiff(labels, neutral), neutral, Set{String}(), true)
end

function _Topology(t::NetworkTables, case, roles)
    # A label is classified once, not once per node.
    pool = t.node.terminal.pool
    returns = roles === nothing ? falses(length(pool)) : Bool[_return_only_label(x, roles) for x in pool]
    of_node = Bool[returns[c] for c in t.node.terminal.code]
    banks = _transformer_bank_groups(@something case _bank_records(t))
    tp = _Topology(t, case, roles, of_node, banks, _Branch[], String[], _dc_links(t))
    _collect_branches!(tp)
    return tp
end

# The records that the grouping of transformers into banks reads. Following a
# conductor from a source to a high-leg bank needs the whole case.
function _bank_records(t::NetworkTables)
    "center_tap" in t.transformer.subtype && "single_phase" in t.transformer.subtype && return to_dict(t)
    net = _TransformerRecords(t).net
    net["switch"] = Dict{String,Any}(zip(t.switch.id, _write_records(t, :switch, t.switch)))
    return net
end

# The original of a field that its column does not show, or `nothing`.
function _given(t::NetworkTables, kind::Symbol, i, key)
    fields = get(t.extras, (kind, Int32(i)), nothing)
    fields === nothing ? nothing : get(fields, key, nothing)
end

# The bus that a field names, also when the case does not declare it.
function _bus_name(t::NetworkTables, kind::Symbol, i, key, row)
    row == 0 || return t.bus.id[row]
    name = _given(t, kind, i, key)
    name isa AbstractString ? String(name) : nothing
end

# The labels of a terminal map as the case gives them, or `nothing` without a map.
function _map_labels(t::NetworkTables, kind::Symbol, i, key, nodes)
    given = _given(t, kind, i, key)
    given === nothing || return given isa AbstractVector ? String[string(x) for x in given] : nothing
    isempty(nodes) ? nothing : String[t.node.terminal[n] for n in nodes]
end

# Whether a terminal map names neutral and earth terminals alone. `of_bus` also counts
# the neutral that the bus itself names when the case declares no conventions.
function _maps_returns(tp::_Topology, kind::Symbol, i, key, nodes, bus; of_bus::Bool=false)
    (; t, roles) = tp
    roles === nothing && return false
    of_bus &= roles.inferred
    given = _given(t, kind, i, key)
    given === nothing && return !isempty(nodes) &&
        all(n -> tp.returns[n] || (of_bus && t.node.role[n] == NEUTRAL), nodes)
    given isa AbstractVector && !isempty(given) || return false
    neutral = of_bus && bus != 0 ? _bus_neutral(t, bus) : nothing
    all(x -> _return_only_label(x, roles) || (neutral !== nothing && x == neutral), given)
end

function _bus_neutral(t::NetworkTables, bus)
    for n in bus_nodes(t, bus)
        t.node.role[n] == NEUTRAL && return t.node.terminal[n]
    end
    return nothing
end

_neutral_only_row(tp::_Topology, kind::Symbol, table, i; of_bus::Bool=false) =
    _maps_returns(tp, kind, i, "terminal_map_from", table.terminal_map_from[i], table.bus_from[i]; of_bus) &&
    _maps_returns(tp, kind, i, "terminal_map_to", table.terminal_map_to[i], table.bus_to[i]; of_bus)

function _collect_branches!(tp::_Topology)
    t = tp.t
    function add!(kind, row, from, to, neutral_only=false)
        branch = _Branch(kind, row, from, to, neutral_only)
        from != 0 && to != 0 && from != to ? push!(tp.branches, branch) :
            push!(tp.skipped_ids, "$(_branch_kind(tp, branch)):$(_branch_id(tp, branch))")
    end
    for i in eachindex(t.line.id)
        add!(_LINE_BRANCH, i, t.line.bus_from[i], t.line.bus_to[i], _neutral_only_row(tp, :line, t.line, i))
    end
    # A switch without a readable state counts as closed; the scenarios report it.
    for i in eachindex(t.switch.id)
        t.switch.open_switch[i] === true && continue
        add!(_SWITCH_BRANCH, i, t.switch.bus_from[i], t.switch.bus_to[i], _neutral_only_row(tp, :switch, t.switch, i))
    end
    # A bank of single-phase units is one branch, not a cycle.
    for i in eachindex(t.transformer.id)
        (t.transformer.subtype[i], t.transformer.id[i]) in tp.banks.merged && continue
        add!(_TRANSFORMER_BRANCH, i, t.transformer.bus_from[i], t.transformer.bus_to[i])
    end
    # Winding 1 is joined to every other winding.
    for i in eachindex(t.n_winding.id)
        rows = _range(t.n_winding.winding_ptr, i)
        for k in rows[2:end]
            add!(_WINDING_BRANCH, k, t.winding.bus[first(rows)], t.winding.bus[k])
        end
    end
    # The AC buses of a DC link are chained in the order of their names.
    for (i, link) in enumerate(tp.dc_links), k in 2:length(link.buses)
        add!(_DC_LINK_BRANCH, i, link.buses[k-1], link.buses[k])
    end
    sort!(tp.skipped_ids)
    return tp
end

_unit_of_winding(t::NetworkTables, k) = searchsortedlast(t.n_winding.winding_ptr, k)

function _branch_kind(tp::_Topology, b::_Branch)::String
    b.kind == _LINE_BRANCH && return "line"
    b.kind == _SWITCH_BRANCH && return "switch"
    b.kind == _TRANSFORMER_BRANCH && return "transformer:$(tp.t.transformer.subtype[b.row])"
    b.kind == _WINDING_BRANCH ? "transformer:n_winding" : "dc_link"
end

function _branch_id(tp::_Topology, b::_Branch)::String
    t = tp.t
    b.kind == _LINE_BRANCH && return t.line.id[b.row]
    b.kind == _SWITCH_BRANCH && return t.switch.id[b.row]
    b.kind == _TRANSFORMER_BRANCH && return t.transformer.id[b.row]
    if b.kind == _WINDING_BRANCH
        unit = _unit_of_winding(t, b.row)
        return "$(t.n_winding.id[unit]):$(b.row - t.n_winding.winding_ptr[unit] + 1)"
    end
    # The id names the DC island, so two islands that link the same AC buses
    # stay distinguishable in a cycle witness.
    "$(tp.dc_links[b.row].island):$(t.bus.id[b.from])|$(t.bus.id[b.to])"
end

# Whether both ends of a branch are at one voltage level: not across an isolating
# transformer or a DC link.
_is_continuous(tp::_Topology, b::_Branch) = b.kind in (_LINE_BRANCH, _SWITCH_BRANCH) ||
    (b.kind == _TRANSFORMER_BRANCH && tp.t.transformer.subtype[b.row] in GALVANIC_CONTINUOUS_SUBTYPES)

# A switch whose state is not a Boolean is an error where the result decides voltage or
# current bases: its state is not guessed. An absent state means closed.
function _require_switch_states(t::NetworkTables)
    for (i, state) in enumerate(t.switch.open_switch)
        state === nothing || continue
        given = _given(t, :switch, i, "open_switch")
        given === nothing || throw(ArgumentError(
            "switch '$(t.switch.id[i])': `open_switch` must be true or false, not $(repr(given))"))
    end
end

# ── Numbers for undeclared names ─────────────────────────────────────────────

# Buses and nodes that a branch names although the case does not declare them still
# join what they touch. They get the numbers after those of the tables.
struct _Numbers
    t::NetworkTables
    bus_of::Dict{String,Int32}
    bus_names::Vector{String}                           # declared buses first
    node_of::Dict{Tuple{String,String},Int32}           # undeclared nodes only
    node_names::Vector{Tuple{String,String}}
end
_Numbers(t::NetworkTables) = _Numbers(t, _row_numbers(t.bus.id), copy(t.bus.id),
                                      Dict{Tuple{String,String},Int32}(), Tuple{String,String}[])

# `_bus_number` and `_node_number` give 0 for a name without a number; the forms with `!`
# give it one.
_bus_number(x::_Numbers, bus) = get(x.bus_of, bus, Int32(0))
_bus_number!(x::_Numbers, bus) = get!(() -> (push!(x.bus_names, bus); _row(length(x.bus_names))), x.bus_of, bus)

function _node_number(x::_Numbers, bus, label)
    row = _bus_number(x, bus)
    if 0 < row <= length(x.t.bus.id)
        n = _find_node(x.t.node.terminal, bus_nodes(x.t, row), label)
        n == 0 || return Int32(n)
    end
    return get(x.node_of, (bus, label), Int32(0))
end
function _node_number!(x::_Numbers, bus, label)
    n = _node_number(x, bus, label)
    n == 0 || return n
    push!(x.node_names, (bus, label))
    return x.node_of[(bus, label)] = _row(length(x.t.node.terminal) + length(x.node_names))
end
function _node_name(x::_Numbers, n)::Tuple{String,String}
    k = n - length(x.t.node.terminal)
    k > 0 ? x.node_names[k] : _node_name(x.t, n)
end

# The place of each node in the order of the names, bus before terminal.
function _name_ranks(x::_Numbers)
    order = _name_order(x.t)
    if !isempty(x.node_names)
        append!(order, length(order)+1:length(order)+length(x.node_names))
        sort!(order; by=n -> _node_name(x, n))
    end
    return invperm(order)
end

# The number of the bus that a field names, 0 when it names none.
function _bus_number!(x::_Numbers, kind::Symbol, i, key, row)
    row == 0 || return Int32(row)
    name = _bus_name(x.t, kind, i, key, row)
    name === nothing ? Int32(0) : _bus_number!(x, name)
end

# The nodes of a terminal map of an element on bus number `bus`.
function _map_numbers!(x::_Numbers, kind::Symbol, i, key, nodes, bus)
    _given(x.t, kind, i, key) === nothing && return nodes
    labels = _map_labels(x.t, kind, i, key, nodes)
    bus == 0 || labels === nothing ? Int32[] : Int32[_node_number!(x, x.bus_names[bus], label) for label in labels]
end

# ── Groups of numbered things ────────────────────────────────────────────────
# `parent` is the union-find of `_join!`: the smallest member represents a group.

# Number the groups in the order of their first member: `(group of each, number of groups)`.
function _number_groups(parent)
    group = zeros(Int32, length(parent)); n = 0
    for i in eachindex(parent)
        root = _place_root(parent, i)
        group[i] = root == i ? (n += 1) : group[root]
    end
    return group, n
end

# The members of each of `n` groups, in order. Group 0 is left out.
function _group_members(group, n)
    members = [Int32[] for _ in 1:n]
    for (i, g) in enumerate(group)
        g == 0 || push!(members[g], i)
    end
    return members
end

# Physical cycle rank is E - V + C. Replacing each pair of vertices with one edge
# separates the rank into simple-graph cycles and excess parallel branches. One record
# per group of vertices, which counts the edges `(a, b)` inside the group.
function _cycle_counts(group, n_groups, edges)::Vector{Dict{String,Any}}
    vertices = zeros(Int, n_groups); joined = zeros(Int, n_groups)
    physical = zeros(Int, n_groups); simple = zeros(Int, n_groups)
    foreach(g -> vertices[g] += 1, group)
    parent = collect(Int32, eachindex(group))
    pairs = Tuple{Int32,Int32}[]
    for (a, b) in edges
        g = group[a]
        a != b && g == group[b] || continue
        physical[g] += 1
        _join!(parent, a, b) && (joined[g] += 1)
        push!(pairs, minmax(Int32(a), Int32(b)))
    end
    sort!(pairs)
    for (k, pair) in enumerate(pairs)
        k > 1 && pair == pairs[k-1] || (simple[group[pair[1]]] += 1)
    end
    [Dict{String,Any}(
        "n_buses" => vertices[g], "n_components" => vertices[g] - joined[g],
        "n_physical_edges" => physical[g], "n_simple_edges" => simple[g],
        "cycle_rank" => physical[g] - joined[g],
        "simple_cycle_rank" => simple[g] - joined[g],
        "parallel_excess" => physical[g] - simple[g]) for g in 1:n_groups]
end

# ── DC links ─────────────────────────────────────────────────────────────────

# One record per DC island (`dc_bus`es joined by `dc_branch`es) that couples two or
# more AC buses through converters (IBRs with a `dc_bus`): `island` is the smallest
# DC bus id, `buses` the sorted AC buses. Two islands that link the same AC buses are
# two records.
function _dc_links(t::NetworkTables)
    parent = collect(Int32, eachindex(t.dc_bus.id))
    for (a, b) in zip(t.dc_branch.dc_bus_from, t.dc_branch.dc_bus_to)
        a == 0 || b == 0 || _join!(parent, a, b)
    end
    coupled = Dict{Int32,Set{Int32}}()
    for (d, b) in zip(t.ibr.dc_bus, t.ibr.bus)
        d == 0 || b == 0 || push!(get!(() -> Set{Int32}(), coupled, _place_root(parent, d)), b)
    end
    links = @NamedTuple{island::String, buses::Vector{Int32}}[
        (island=t.dc_bus.id[root], buses=sort!(collect(buses)))
        for (root, buses) in coupled if length(buses) >= 2]
    sort!(links, by=l -> (l.buses, l.island))
end

# The AC buses of each DC link by name.
_dc_link_ac_groups(net)::Vector{Vector{String}} =
    (tp = _topology(net); [tp.t.bus.id[link.buses] for link in tp.dc_links])

# ── Galvanic zones ───────────────────────────────────────────────────────────

# The zone of each bus and the number of zones. See `_galvanic_zones`.
function _zone_numbers(tp::_Topology; include_neutral_only::Bool=false)
    _require_switch_states(tp.t)
    parent = collect(Int32, eachindex(tp.t.bus.id))
    for b in tp.branches
        _is_continuous(tp, b) && (include_neutral_only || !b.neutral_only) && _join!(parent, b.from, b.to)
    end
    return _number_groups(parent)
end

"""
    _galvanic_zones(net) -> Vector{Set{String}}

Partition buses into galvanic zones: connected subgraphs joined by lines,
closed switches, and the galvanically-continuous transformer subtypes
(`single_phase_autotransformer`, `open_delta_regulator`, listed in
`GALVANIC_CONTINUOUS_SUBTYPES`). Isolating transformer subtypes are NOT
included as edges. Returns a list of bus-name sets, one per zone, in the order of
the smallest name in each.

By default, zones describe phase-conductor continuity. Lines and closed switches
that map only neutral- or earth-role terminals at both ends (see
`_neutral_only_branch`), such as a primary-to-secondary neutral bond across a
service transformer, carry no phase conductor and do not join zones.

Pass `include_neutral_only=true` for conductor continuity instead: every line and
closed switch joins its buses. Per-unit scaling needs this form, because a
branch current is scaled by one endpoint's current base while KCL at the other
endpoint uses that bus's base, so both ends must share one power base.
"""
function _galvanic_zones(net::Dict{String,Any};
                         include_neutral_only::Bool=false)::Vector{Set{String}}
    # Computed once per analysis run. The list is the caller's own to sort; the
    # sets in it are shared and read-only.
    tag = include_neutral_only ? :conductor_zones : :phase_zones
    copy(_memoized(tag, net) do
        tp = _topology(net)
        [Set{String}(tp.t.bus.id[buses])
         for buses in _group_members(_zone_numbers(tp; include_neutral_only)...)]
    end)
end

# The buses that lines, closed switches and transformers with a phase conductor join to a
# voltage source. A DC link does not count: no AC voltage is held through it.
_source_fed_buses(net::Dict{String,Any})::Set{String} = _memoized(:source_fed_buses, net) do
    tp = _topology(net)
    parent = collect(Int32, eachindex(tp.t.bus.id))
    for b in tp.branches
        b.neutral_only || b.kind == _DC_LINK_BRANCH || _join!(parent, b.from, b.to)
    end
    part, _ = _number_groups(parent)
    fed = Set(part[b] for b in tp.t.voltage_source.bus if b != 0)
    return Set{String}(tp.t.bus.id[i] for i in eachindex(part) if part[i] in fed)
end

"""
    _classify_zones(net) -> Vector{NamedTuple}

Classify each galvanic zone (the components left after cutting transformer
windings) by phase topology.
Returns one entry per zone: `(buses, label, phases, topology, feed)` where
`topology` is one of:

- `:split_phase` — a `center_tap` transformer's `bus_to` lies in the zone
  (the modeled cause of split-phase service; NA 120-0-120, AU 230-0-230);
- `:swer` — the zone has one distinct phase conductor across all its buses, is
  transformer-isolated (contains no voltage-source bus), **and** a branch in it
  witnesses the earth return: at least one line or closed switch carries that
  phase alone, and none carries a neutral conductor. This is the
  Single-Wire-Earth-Return signature;
- `:single_phase` — one phase conductor otherwise. That includes a two-wire
  (phase + metallic neutral) section and a branchless service bus behind a
  single-phase transformer, where no branch establishes an earth return;
- `:three_phase` / `:other` — by phase count otherwise.

A perfectly grounded reference terminal (the `n_ref` an importer adds next to a
transported neutral) is not counted as a phase.

`feed` lists `(subtype, transformer_id)` for transformers whose `bus_to` ∈ zone.
`label` is a voltage-source bus of the zone, or else its first bus.
"""
_classify_zones(net::Dict{String,Any}) =
    (tp = _topology(net); [merge(z, (buses=Set{String}(tp.t.bus.id[z.buses]),)) for z in _zone_records(tp)])

# The same with the rows of the buses.
function _zone_records(tp::_Topology)
    t = tp.t
    zone_of, n = _zone_numbers(tp)
    source = falses(length(t.bus.id))
    for b in t.voltage_source.bus; b == 0 || (source[b] = true); end

    feed = [Tuple{String,String}[] for _ in 1:n]
    for (i, b) in enumerate(t.transformer.bus_to)
        b == 0 || push!(feed[zone_of[b]], (t.transformer.subtype[i], t.transformer.id[i]))
    end
    # Every winding but the first feeds its bus. A dual-secondary unit lands two
    # windings on one bus and is listed there once.
    for (i, id) in enumerate(t.n_winding.id)
        for b in unique(t.winding.bus[k] for k in _range(t.n_winding.winding_ptr, i)[2:end])
            b == 0 || push!(feed[zone_of[b]], ("n_winding", id))
        end
    end

    # Branch evidence for the return path: a branch that carries a neutral is a
    # metallic return; a branch that carries one phase alone leaves the earth as the
    # only return.
    single_wire = falses(n); with_neutral = falses(n)
    for (kind, table) in ((:line, t.line), (:switch, t.switch)), i in eachindex(table.id)
        kind === :switch && t.switch.open_switch[i] === true && continue
        f, b = table.bus_from[i], table.bus_to[i]
        f != 0 && b != 0 && zone_of[f] == zone_of[b] || continue
        labels = _map_labels(t, kind, i, "terminal_map_from", table.terminal_map_from[i])
        (labels === nothing || isempty(labels)) && continue
        neutral = _bus_neutral(t, f)
        if any(x -> x == neutral || _is_convention_neutral(x), labels)
            with_neutral[zone_of[f]] = true
        elseif length(labels) == 1
            single_wire[zone_of[f]] = true
        end
    end

    map(enumerate(_group_members(zone_of, n))) do (z, buses)
        phases = Set{String}()
        for b in buses, k in bus_nodes(t, b)
            label = t.node.terminal[k]
            t.node.role[k] == NEUTRAL || (t.node.grounded[k] && _is_convention_neutral(label)) ||
                push!(phases, label)
        end
        first_source = findfirst(b -> source[b], buses)
        earth_return = single_wire[z] && !with_neutral[z]
        topology =
            any(f -> f[1] == "center_tap", feed[z]) ? :split_phase :
            length(phases) == 1 && first_source === nothing && earth_return ? :swer :
            length(phases) == 1 ? :single_phase :
            length(phases) >= 3 ? :three_phase : :other
        (buses=buses, label=t.bus.id[buses[something(first_source, 1)]], phases=phases,
         topology=topology, feed=feed[z])
    end
end
