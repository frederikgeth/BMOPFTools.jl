# What changes when one switch changes state, on the bus graph and on the graph of
# conductors. Both work on numbered vertices and edges `(from, to)`.

# Terminals joined by mapped line and switch conductors. Vertices are the places of the
# nodes in name order (`_name_order`), so their numbers do not depend on the order in
# which a bus lists its terminals. A switch maps a group of terminal edges; the whole
# group changes state together.
struct _Conductors
    place::Vector{Int32}                    # of each node
    lines::Vector{Tuple{Int32,Int32}}
    switches::Vector{Vector{Tuple{Int32,Int32}}}    # by switch row; empty when not mapped
    boundary::BitVector                     # places at a source or a transformer
    load_at::Vector{Int}                    # valid load terminals at each place
    invalid_bus_ids::Vector{String}
    invalid_map_ids::Vector{String}
    invalid_load_ids::Vector{String}
    invalid_boundary_ids::Vector{String}
    n_skipped::Int                          # lines and closed switches without a valid map
end

# The mapped conductors in service, lines first, and the switch row of each (0 for a line).
function _declared_conductors(t::NetworkTables, c::_Conductors)
    edges = copy(c.lines); switch = zeros(Int32, length(edges))
    for i in eachindex(c.switches)
        t.switch.open_switch[i] === true && continue
        append!(edges, c.switches[i]); append!(switch, fill(Int32(i), length(c.switches[i])))
    end
    return edges, switch
end

function _Conductors(t::NetworkTables)
    place = Vector{Int32}(invperm(_name_order(t)))
    invalid_bus_ids = [t.bus.id[b] for b in eachindex(t.bus.id) if isempty(bus_nodes(t, b))]
    invalid_map_ids = String[]; invalid_load_ids = String[]; invalid_boundary_ids = String[]
    n_skipped = 0
    # `nothing` unless the two maps pair declared terminals one to one.
    function mapped(table, i)
        from, to = table.terminal_map_from[i], table.terminal_map_to[i]
        isempty(from) || length(from) != length(to) || any(iszero, from) || any(iszero, to) ? nothing :
            [(place[a], place[b]) for (a, b) in zip(from, to)]
    end
    lines = Tuple{Int32,Int32}[]
    for (i, id) in enumerate(t.line.id)
        edges = mapped(t.line, i)
        edges === nothing ? (n_skipped += 1; push!(invalid_map_ids, "line:$id")) : append!(lines, edges)
    end
    switches = map(enumerate(t.switch.id)) do (i, id)
        edges = mapped(t.switch, i)
        edges === nothing || return edges
        push!(invalid_map_ids, "switch:$id")
        t.switch.open_switch[i] === true || (n_skipped += 1)
        Tuple{Int32,Int32}[]
    end

    boundary = falses(length(place))
    function mark_port!(name, nodes)
        isempty(nodes) || any(iszero, nodes) ? push!(invalid_boundary_ids, name()) : nothing
        for n in nodes; n == 0 || (boundary[place[n]] = true); end
    end
    for (i, id) in enumerate(t.voltage_source.id)
        mark_port!(() -> "voltage_source:$id", t.voltage_source.terminal_map[i])
    end
    for (i, id) in enumerate(t.transformer.id)
        name(side) = () -> "transformer:$(t.transformer.subtype[i]):$id:$side"
        mark_port!(name("from"), t.transformer.terminal_map_from[i])
        mark_port!(name("to"), t.transformer.terminal_map_to[i])
    end
    for (i, id) in enumerate(t.n_winding.id)
        rows = _range(t.n_winding.winding_ptr, i)
        isempty(rows) && push!(invalid_boundary_ids, "transformer:n_winding:$id")
        for (j, k) in enumerate(rows)
            mark_port!(() -> "transformer:n_winding:$id:$j", t.winding.terminal_map[k])
        end
    end

    load_at = zeros(Int, length(place))
    for (i, id) in enumerate(t.load.id)
        nodes = t.load.terminal_map[i]
        if isempty(nodes) || any(iszero, nodes)
            push!(invalid_load_ids, id)
        else
            for n in nodes; load_at[place[n]] += 1; end
        end
    end
    foreach(sort!, (invalid_map_ids, invalid_boundary_ids))
    _Conductors(place, lines, switches, boundary, load_at, invalid_bus_ids, invalid_map_ids,
                invalid_load_ids, invalid_boundary_ids, n_skipped)
end

# Components of a graph, with the sources and loads in each.
function _scenario_graph_stats(edges, source_at, load_at)
    parent = collect(Int32, eachindex(source_at))
    for (a, b) in edges; _join!(parent, a, b); end
    component_of, n = _number_groups(parent)
    sizes = zeros(Int, n); sources = zeros(Int, n); loads = zeros(Int, n)
    for (i, c) in enumerate(component_of)
        sizes[c] += 1; sources[c] += source_at[i]; loads[c] += load_at[i]
    end
    unsupplied = findall(iszero, sources)
    counts = only(_cycle_counts(ones(Int32, length(component_of)), 1, edges))
    counts["n_components_with_source"] = count(>(0), sources)
    counts["n_components_with_multiple_sources"] = count(>(1), sources)
    counts["n_buses_without_source_path"] = sum(view(sizes, unsupplied))
    counts["n_loads_without_source_path"] = sum(view(loads, unsupplied))
    (; counts, component_of, sizes, sources, loads)
end

# Iterative low-link DFS uses the numbers of the edges as parent markers. A parallel
# edge is a back edge and prevents a false bridge. `child[e]` is the far end of edge
# `e` when it is a bridge, else 0; the other vectors describe the subtree of a vertex.
function _scenario_bridges(edges, source_at, load_at)
    n = length(source_at)
    # The edges at vertex v are at[first_at[v]:first_at[v+1]-1].
    first_at = zeros(Int, n + 1); first_at[1] = 1
    for (a, b) in edges; first_at[a+1] += 1; first_at[b+1] += 1; end
    cumsum!(first_at, first_at)
    next = first_at[1:n]
    at = Vector{Tuple{Int32,Int32}}(undef, 2length(edges))
    for (e, (a, b)) in enumerate(edges)
        at[next[a]] = (b, e); next[a] += 1
        at[next[b]] = (a, e); next[b] += 1
    end
    arrival = zeros(Int, n); low = zeros(Int, n)
    parent = zeros(Int, n); parent_edge = zeros(Int, n); cursor = first_at[1:n]
    subtree_buses = ones(Int, n)
    subtree_sources = Vector{Int}(source_at); subtree_loads = Vector{Int}(load_at)
    child = zeros(Int, length(edges))
    tick = 0; stack = Int[]
    for root in 1:n
        arrival[root] == 0 || continue
        push!(stack, root)
        while !isempty(stack)
            v = stack[end]
            if arrival[v] == 0
                tick += 1; arrival[v] = tick; low[v] = tick
            end
            if cursor[v] < first_at[v+1]
                w, e = at[cursor[v]]
                cursor[v] += 1
                e == parent_edge[v] && continue
                if arrival[w] == 0
                    parent[w] = v; parent_edge[w] = e
                    push!(stack, w)
                else
                    low[v] = min(low[v], arrival[w])
                end
            else
                pop!(stack)
                p = parent[v]
                if p != 0
                    low[p] = min(low[p], low[v])
                    subtree_buses[p] += subtree_buses[v]
                    subtree_sources[p] += subtree_sources[v]
                    subtree_loads[p] += subtree_loads[v]
                    low[v] > arrival[p] && (child[parent_edge[v]] = v)
                end
            end
        end
    end
    (; child, buses=subtree_buses, sources=subtree_sources, loads=subtree_loads)
end

function _conductor_view_counts(stats, mapped_edges)
    counts = stats.counts
    Dict{String,Any}(
        "n_bus_terminals" => counts["n_buses"],
        "n_mapped_conductor_edges" => length(mapped_edges),
        "n_path_components" => counts["n_components"],
        "n_boundary_components" => counts["n_components_with_source"],
        "n_bus_terminals_without_boundary" => counts["n_buses_without_source_path"],
        "n_load_terminals_without_boundary" => counts["n_loads_without_source_path"])
end

function _conductor_switch_scenarios(t::NetworkTables, bus_classes::Vector{String})
    c = _Conductors(t)
    evidence = Dict{String,Any}(
        "scope" => "mapped_line_and_switch_terminal_paths_with_source_and_transformer_ports_as_boundaries",
        "invalid_bus_ids" => c.invalid_bus_ids,
        "invalid_branch_map_ids" => c.invalid_map_ids,
        "invalid_load_ids" => c.invalid_load_ids,
        "invalid_boundary_port_ids" => c.invalid_boundary_ids)
    result = Dict{String,Any}("assessment" => evidence)
    if isempty(c.place)
        result["status"] = "inapplicable"
        evidence["reason"] = "No bus terminal_names are declared."
        return result
    elseif !isempty(c.invalid_bus_ids) || !isempty(c.invalid_map_ids) ||
           !isempty(c.invalid_load_ids) || !isempty(c.invalid_boundary_ids)
        result["status"] = "inapplicable"
        evidence["reason"] = "Complete bus terminal names, line/switch maps, load terminal maps, and boundary port maps are required."
        return result
    elseif !any(c.boundary)
        result["status"] = "indeterminate"
        evidence["reason"] = "No declared source or transformer boundary port is available."
        return result
    end
    edges, switch_of = _declared_conductors(t, c)
    envelope = reduce(append!, c.switches; init=copy(c.lines))
    declared = _scenario_graph_stats(edges, c.boundary, c.load_at)
    result["status"] = "assessed"
    evidence["reason"] = "Boundary paths are graph incidence only; transformer conversion and energization are unassessed."
    result["declared"] = _conductor_view_counts(declared, edges)
    result["fixed_backbone"] = _conductor_view_counts(
        _scenario_graph_stats(c.lines, c.boundary, c.load_at), c.lines)
    result["all_closed_envelope"] = _conductor_view_counts(
        _scenario_graph_stats(envelope, c.boundary, c.load_at), envelope)

    bridges = _scenario_bridges(edges, c.boundary, c.load_at)
    # The first edge of each closed switch in `edges`; the rest follow it.
    first_edge = Dict{Int32,Int}()
    for (e, i) in enumerate(switch_of); i == 0 || get!(first_edge, i, e); end
    classes = Dict(k => 0 for k in ("path_merge", "path_split", "no_path_change"))
    cross_layer = Dict{String,Int}()
    n_gain = 0; n_loss = 0; n_group_fallbacks = 0
    witnesses = Dict{String,Any}[]
    witnessed = Dict{String,Int}()
    for i in eachindex(t.switch.id)
        own = c.switches[i]; is_open = t.switch.open_switch[i]::Bool
        gained = 0; lost = 0
        if is_open
            joined = [(Int(declared.component_of[a]), Int(declared.component_of[b])) for (a, b) in own]
            affected = Set{Int}(Iterators.flatten(joined))
            components = _DisjointSets(collect(affected))
            merges = count(pair -> _ds_union!(components, pair[2], pair[1]), joined)
            groups = Dict{Int,Vector{Int}}()
            for cid in affected
                push!(get!(groups, _ds_find!(components, cid), Int[]), cid)
            end
            for members in values(groups)
                any(cid -> declared.sources[cid] > 0, members) || continue
                gained += sum((declared.loads[cid] for cid in members
                               if declared.sources[cid] == 0); init=0)
            end
            delta = -merges
            class = delta < 0 ? "path_merge" : "no_path_change"
        else
            eids = first_edge[i] .+ (0:length(own)-1)
            component_ids = [declared.component_of[edges[eid][1]] for eid in eids]
            if length(unique(component_ids)) == length(eids)
                delta = 0
                for (eid, cid) in zip(eids, component_ids)
                    child = bridges.child[eid]
                    child == 0 && continue
                    delta += 1
                    side_boundary = bridges.sources[child]
                    other_boundary = declared.sources[cid] - side_boundary
                    if side_boundary == 0 && other_boundary > 0
                        lost += bridges.loads[child]
                    elseif other_boundary == 0 && side_boundary > 0
                        lost += declared.loads[cid] - bridges.loads[child]
                    end
                end
            else
                # Multiple mapped pairs in one path component can form a
                # group cut even if no individual edge is a bridge.
                n_group_fallbacks += 1
                after = _scenario_graph_stats(edges[switch_of .!= i], c.boundary, c.load_at)
                delta = after.counts["n_components"] - declared.counts["n_components"]
                lost = after.counts["n_loads_without_source_path"] -
                       declared.counts["n_loads_without_source_path"]
            end
            class = delta > 0 ? "path_split" : "no_path_change"
        end
        classes[class] += 1
        pair = "$(bus_classes[i])|$class"
        cross_layer[pair] = get(cross_layer, pair, 0) + 1
        gained > 0 && (n_gain += 1)
        lost > 0 && (n_loss += 1)
        if get(witnessed, class, 0) < 5
            push!(witnesses, Dict{String,Any}(
                "switch_id" => t.switch.id[i], "declared_state" => is_open ? "open" : "closed",
                "bus_from" => t.bus.id[t.switch.bus_from[i]], "bus_to" => t.bus.id[t.switch.bus_to[i]],
                "classification" => class,
                "bus_graph_classification" => bus_classes[i],
                "n_mapped_terminal_pairs" => length(own),
                "delta_path_components" => delta,
                "n_load_terminals_gaining_boundary_path" => gained,
                "n_load_terminals_losing_boundary_path" => lost))
            witnessed[class] = get(witnessed, class, 0) + 1
        end
    end
    result["transition_counts"] = Dict{String,Any}(
        "classifications" => classes,
        "n_switches_gaining_load_boundary_path" => n_gain,
        "n_switches_losing_load_boundary_path" => n_loss)
    result["cross_layer_counts"] = cross_layer
    result["witnesses"] = witnesses
    result["witnesses_per_class_limit"] = 5
    result["assessment"]["n_group_cut_fallbacks"] = n_group_fallbacks
    result
end

_switch_scenarios(net::Dict{String,Any})::Dict{String,Any} = _switch_scenarios(_topology(net))

function _switch_scenarios(tp::_Topology)::Dict{String,Any}
    t = tp.t; switch = t.switch; n_switches = length(switch.id)
    valid(i) = switch.open_switch[i] !== nothing && switch.bus_from[i] != 0 && switch.bus_to[i] != 0 &&
        switch.bus_from[i] != switch.bus_to[i]
    invalid_switches = [switch.id[i] for i in 1:n_switches if !valid(i)]
    n_valid = n_switches - length(invalid_switches)
    counts = Dict{String,Any}(
        "n_records" => n_switches,
        "n_valid" => n_valid,
        "n_invalid" => length(invalid_switches),
        "n_assessed" => isempty(invalid_switches) ? n_valid : 0,
        "n_declared_open" => count(i -> valid(i) && switch.open_switch[i], 1:n_switches),
        "n_declared_closed" => count(i -> valid(i) && !switch.open_switch[i], 1:n_switches))
    assessment = Dict{String,Any}(
        "scope" => "physical_bus_graph_with_declared_sources_and_loads",
        "conductor_status" => "inapplicable",
        "conductor_reason" => "",
        "invalid_switch_ids" => invalid_switches,
        "skipped_branch_ids" => tp.skipped_ids)
    result = Dict{String,Any}("switch_counts" => counts, "assessment" => assessment)
    if n_switches == 0
        result["status"] = "inapplicable"
        assessment["reason"] = "No switch records."
        assessment["conductor_reason"] = "No switch records."
        result["conductor"] = Dict{String,Any}(
            "status" => "inapplicable", "reason" => "No switch records.")
        return result
    elseif !isempty(invalid_switches)
        result["status"] = "indeterminate"
        assessment["reason"] = "Every switch needs a Boolean open_switch and two distinct declared bus endpoints."
        assessment["conductor_status"] = "indeterminate"
        assessment["conductor_reason"] = "Switch state or bus endpoints are invalid."
        result["conductor"] = Dict{String,Any}(
            "status" => "indeterminate", "reason" => assessment["conductor_reason"])
        return result
    end
    source_at = zeros(Int, length(t.bus.id)); load_at = zeros(Int, length(t.bus.id))
    for b in t.voltage_source.bus; b == 0 || (source_at[b] += 1); end
    for b in t.load.bus; b == 0 || (load_at[b] += 1); end
    ends(branches) = [(b.from, b.to) for b in branches]
    edges = ends(tp.branches)
    fixed = ends(b for b in tp.branches if b.kind != _SWITCH_BRANCH)
    opened = [(switch.bus_from[i], switch.bus_to[i]) for i in 1:n_switches if switch.open_switch[i]]
    declared = _scenario_graph_stats(edges, source_at, load_at)
    result["status"] = "assessed"
    result["declared"] = declared.counts
    result["fixed_backbone"] = _scenario_graph_stats(fixed, source_at, load_at).counts
    result["all_closed_envelope"] = _scenario_graph_stats([edges; opened], source_at, load_at).counts
    assessment["reason"] = "Bus graph only; a source path does not establish energization or switching feasibility."

    bridges = _scenario_bridges(edges, source_at, load_at)
    edge_of = zeros(Int, n_switches)
    for (e, b) in enumerate(tp.branches); b.kind == _SWITCH_BRANCH && (edge_of[b.row] = e); end
    in_service = Set(minmax(a, b) for (a, b) in edges)
    classes = Dict(k => 0 for k in ("component_join", "cycle_closure",
                                    "parallel_closure", "bridge", "alternate_path"))
    n_source_path_gain = 0; n_source_path_loss = 0; n_source_component_joins = 0
    witnesses = Dict{String,Any}[]
    witnessed = Dict{String,Int}()
    bus_classes = String[]
    for i in 1:n_switches
        a = switch.bus_from[i]; b = switch.bus_to[i]; is_open = switch.open_switch[i]::Bool
        cid_a = declared.component_of[a]; cid_b = declared.component_of[b]
        gain_buses = 0; gain_loads = 0; lost_buses = 0; lost_loads = 0
        joins_sources = false
        if is_open
            if cid_a != cid_b
                class = "component_join"
                delta_components = -1; delta_cycle_rank = 0
                sa = declared.sources[cid_a]; sb = declared.sources[cid_b]
                joins_sources = sa > 0 && sb > 0
                if sa > 0 && sb == 0
                    gain_buses = declared.sizes[cid_b]; gain_loads = declared.loads[cid_b]
                elseif sb > 0 && sa == 0
                    gain_buses = declared.sizes[cid_a]; gain_loads = declared.loads[cid_a]
                end
            else
                class = minmax(a, b) in in_service ?
                    "parallel_closure" : "cycle_closure"
                delta_components = 0; delta_cycle_rank = 1
            end
        else
            child = bridges.child[edge_of[i]]
            if child != 0
                class = "bridge"
                delta_components = 1; delta_cycle_rank = 0
                side_sources = bridges.sources[child]
                other_sources = declared.sources[cid_a] - side_sources
                if side_sources == 0 && other_sources > 0
                    lost_buses = bridges.buses[child]; lost_loads = bridges.loads[child]
                elseif other_sources == 0 && side_sources > 0
                    lost_buses = declared.sizes[cid_a] - bridges.buses[child]
                    lost_loads = declared.loads[cid_a] - bridges.loads[child]
                end
            else
                class = "alternate_path"
                delta_components = 0; delta_cycle_rank = -1
            end
        end
        classes[class] += 1
        push!(bus_classes, class)
        gain_buses > 0 && (n_source_path_gain += 1)
        lost_buses > 0 && (n_source_path_loss += 1)
        joins_sources && (n_source_component_joins += 1)
        if get(witnessed, class, 0) < 5
            push!(witnesses, Dict{String,Any}(
                "switch_id" => switch.id[i], "declared_state" => is_open ? "open" : "closed",
                "bus_from" => t.bus.id[a], "bus_to" => t.bus.id[b], "classification" => class,
                "delta_components" => delta_components, "delta_cycle_rank" => delta_cycle_rank,
                "n_buses_gaining_source_path" => gain_buses,
                "n_loads_gaining_source_path" => gain_loads,
                "n_buses_losing_source_path" => lost_buses,
                "n_loads_losing_source_path" => lost_loads,
                "joins_source_components" => joins_sources))
            witnessed[class] = get(witnessed, class, 0) + 1
        end
    end
    result["transition_counts"] = Dict{String,Any}(
        "classifications" => classes,
        "n_switches_gaining_source_path" => n_source_path_gain,
        "n_switches_losing_source_path" => n_source_path_loss,
        "n_source_component_joins" => n_source_component_joins)
    result["witnesses"] = witnesses
    result["witnesses_per_class_limit"] = 5
    result["conductor"] = _conductor_switch_scenarios(t, bus_classes)
    assessment["conductor_status"] = result["conductor"]["status"]
    assessment["conductor_reason"] = result["conductor"]["assessment"]["reason"]
    result
end
