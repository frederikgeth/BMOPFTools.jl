"""
    connectivity_analysis(net, findings) -> Dict{String,Any}

Build an undirected graph of the network and compute:
- Number of connected components
- Radial vs meshed topology (cycle detection over phase-carrying branches;
  cycles closed only by neutral-only branches, such as a neutral bond beside a
  service transformer, are counted separately as `neutral_only_cycle_rank`)
- Degree statistics
- Tree depth and longest path from voltage source
- Open-switch isolated sections
"""
function connectivity_analysis(net::Dict{String,Any},
                                findings::Vector{Finding}; voltage_levels=nothing,
                                config::Dict=_DEFAULT_CONFIG)::Dict{String,Any}
    # A direct call builds whole-network indices once, as inside `analyze`.
    _analysis_memo_active() || return _with_analysis_memo(() -> connectivity_analysis(net, findings; voltage_levels=voltage_levels, config=config))
    net = _with_readable_numbers(net)
    levels = voltage_levels === nothing ? _voltage_levels(net) : voltage_levels
    result = _connectivity(_topology(net), findings, levels)
    spatial = _spatial_analysis(net, isempty(get(net, "bus", Dict())) ? Dict{String,Any}() : levels,
                                findings; config=config)
    spatial === nothing || (result["spatial"] = spatial)
    return result
end

# The same on tables, for a network too large for dictionaries. Internal, like the
# tables. Two parts have not moved to them: the voltage levels must be given, or every
# bus counts as "unassigned", and the geographic checks do not run. Where buses have
# coordinates, `result["spatial"]` says so.
function connectivity_analysis(t::NetworkTables, findings::Vector{Finding};
                               voltage_levels=Dict{String,Any}())::Dict{String,Any}
    result = _connectivity(_topology(t), findings, voltage_levels)
    any(isdeclared, t.bus.longitude) && (result["spatial"] = Dict{String,Any}(
        "status" => "indeterminate", "reason" => "not_available_on_tables", "analysis_performed" => false,
        "caution" => "The geographic checks need the case as a dictionary; none were run."))
    return result
end

function _connectivity(tp::_Topology, findings::Vector{Finding}, levels)::Dict{String,Any}
    result = Dict{String,Any}()
    t = tp.t; roles = tp.roles; banks = tp.banks
    n = length(t.bus.id)
    if n == 0
        result["n_components"] = 0
        result["structure"] = _topology_structure(tp, Dict{String,Any}())
        result["switch_scenarios"] = _switch_scenarios(tp)
        return result
    end

    # Check for branch self-loops (bus_from == bus_to) before adding edges.
    # A transformer whose windings share one bus on disjoint terminals (each
    # leg of a zig-zag or earthing unit) is a coupling between conductors of
    # that bus, not a zero-length branch. Any shared terminal keeps it a
    # self-loop: a same-bus wye_delta on ["a","b","c","n"] and ["a","b","c"]
    # couples a winding to itself.
    function check_self_loop!(comp_type, id, bus_a, bus_b, maps=nothing)
        (bus_a === nothing || bus_a != bus_b) && return
        maps !== nothing && !any(isnothing, maps) && isdisjoint(maps...) && return
        push!(findings, Finding(ERROR, "E.CONN.SELF_LOOP", :connectivity,
            Symbol(comp_type), id,
            "$comp_type '$id' connects bus '$bus_a' to itself — zero-length branch.",
            Dict{String,Any}("bus" => bus_a)))
    end
    for (kind, table) in ((:line, t.line), (:switch, t.switch), (:transformer, t.transformer)), i in eachindex(table.id)
        from, to = table.bus_from[i], table.bus_to[i]
        from == to || continue      # both 0 when neither names a declared bus
        if kind === :transformer
            maps = (_map_labels(t, kind, i, "terminal_map_from", table.terminal_map_from[i]),
                    _map_labels(t, kind, i, "terminal_map_to", table.terminal_map_to[i]))
            name = "transformer ($(table.subtype[i]))"
        else
            maps = nothing; name = String(kind)
        end
        check_self_loop!(name, table.id[i], _bus_name(t, kind, i, "bus_from", from),
                         _bus_name(t, kind, i, "bus_to", to), maps)
    end
    for (i, id) in enumerate(t.n_winding.id)
        rows = _range(t.n_winding.winding_ptr, i)
        side(k) = (_bus_name(t, :winding, k, "bus", t.winding.bus[k]),
                   something(_map_labels(t, :winding, k, "terminal_map", t.winding.terminal_map[k]), String[]))
        for k in rows[2:end]
            (a, map_a), (b, map_b) = side(first(rows)), side(k)
            check_self_loop!("transformer (n_winding)", id, a, b, (map_a, map_b))
        end
    end

    # The bus graph. A bank of single-phase units that joins the same two buses on
    # DIFFERENT secondary conductors (three L-N units, an open-wye/open-delta pair, a
    # high-leg lighting + power pair) is a single branch, not a cycle, and an
    # n-winding transformer joins winding 1's bus to every other winding's.
    # Self-loops are not branches: counting them would flag a radial network as meshed.
    #
    # SimpleGraph deduplicates parallel edges, so branches are counted separately:
    # radiality must see every physical branch. Neutral-only lines/switches keep
    # buses connected but carry no phase conductor, so radiality is assessed on the
    # phase-carrying graph.
    #
    # DC links: AC buses whose converters (IBRs with a `dc_bus`) sit on one DC
    # island are joined through it. An AC section fed only over DC is part of
    # the network, not a disconnected component, and a DC link between two
    # buses of one AC network closes a loop like any other branch.
    # Each DC island is its own vertex, joined to every AC bus it couples: a
    # star, not a chain through the AC buses in name order. Degree and path
    # metrics then do not depend on bus ids, and the cycle count is the same
    # (k links and one more vertex, against k - 1 links in a chain).
    n_vertices = n + length(tp.dc_links)
    g = SimpleGraph(n_vertices); g_phase = SimpleGraph(n_vertices)
    n_branches = 0; n_neutral_only = 0
    function add_branch!(a, b, neutral_only)
        n_branches += 1; n_neutral_only += neutral_only
        add_edge!(g, a, b)
        neutral_only || add_edge!(g_phase, a, b)
    end
    for b in tp.branches
        b.kind == _DC_LINK_BRANCH || add_branch!(b.from, b.to, b.neutral_only)
    end
    for (k, link) in enumerate(tp.dc_links), b in link.buses
        add_branch!(b, n + k, false)
    end
    bus_name(v) = v <= n ? t.bus.id[v] : "dc_island:$(tp.dc_links[v-n].island)"

    result["transformer_banks"] = [b for b in banks.groups if length(b["units"]) > 1]
    result["undetermined_transformer_banks"] = banks.undetermined
    result["transformer_bank_groups"] = banks.groups

    result["dc_links"] = [t.bus.id[link.buses] for link in tp.dc_links]
    result["dc_link_islands"] = [Dict{String,Any}("dc_island" => link.island, "buses" => t.bus.id[link.buses])
                                 for link in tp.dc_links]

    source = falses(n)
    for b in t.voltage_source.bus; b == 0 || (source[b] = true); end
    # A bus that a source names is listed also when the case does not declare it.
    vsrc_buses = String[name for (i, b) in enumerate(t.voltage_source.bus)
                        for name in (_bus_name(t, :voltage_source, i, "bus", b),) if name !== nothing]

    # Connected components
    comps = connected_components(g)
    n_comps = length(comps)
    result["n_components"] = n_comps
    result["is_connected"]  = (n_comps == 1)

    if n_comps > 1
        # label each component's buses
        comp_bus_lists = Vector{Vector{String}}()
        for comp in comps
            push!(comp_bus_lists, t.bus.id[filter(<=(n), comp)])
        end
        result["components"] = comp_bus_lists
        push!(findings, Finding(ERROR, "E.CONN.DISCONNECTED", :connectivity, :network, nothing,
            "Network has $n_comps disconnected components.",
            Dict{String,Any}("n_components" => n_comps)))
    end

    # Degree statistics
    degrees = degree(g)[1:n]            # AC buses; DC-island vertices are not buses
    result["degree_min"]    = minimum(degrees)
    result["degree_max"]    = maximum(degrees)
    result["degree_mean"]   = mean(degrees)
    result["degree_median"] = median(degrees)

    degree_1_buses = t.bus.id[degrees .== 1]
    degree_2_buses = t.bus.id[degrees .== 2]
    result["degree_1_buses"] = degree_1_buses   # end-nodes / laterals
    result["degree_2_buses"] = degree_2_buses   # pass-through nodes
    result["n_degree_1"]     = length(degree_1_buses)
    result["n_degree_2"]     = length(degree_2_buses)

    # Radial vs meshed: a forest on n vertices has exactly n - n_components
    # edges. Use the physical branch count, not ne(g), so parallel branches
    # between the same bus pair are detected as cycles. Radiality concerns the
    # phase-carrying branches; neutral-only branches close cycles only through
    # transformers or parallel phase paths, which is counted separately.
    n_edges         = n_branches - n_neutral_only
    tree_edge_count = n_vertices - length(connected_components(g_phase))
    is_radial       = (n_edges == tree_edge_count)
    neutral_cycles  = (n_branches - (n_vertices - n_comps)) - (n_edges - tree_edge_count)
    result["is_radial"]       = is_radial
    result["n_extra_edges"]   = n_edges - tree_edge_count  # 0 for radial
    result["n_neutral_only_branches"] = n_neutral_only
    result["neutral_only_cycle_rank"] = neutral_cycles

    # Tree depth from each voltage source bus
    if !isempty(vsrc_buses)
        result["source_buses"] = vsrc_buses
        max_depth   = 0
        max_path    = String[]
        max_path_buses = String[]
        for src_idx in t.voltage_source.bus
            src_idx == 0 && continue
            dists = gdistances(g, src_idx)
            # Depth is measured to AC buses. A hop over a DC island counts as
            # two (bus, island, bus), whatever the buses are called.
            finite_dists = filter(d -> d < typemax(Int), dists[1:n])
            isempty(finite_dists) && continue
            d = maximum(finite_dists)
            if d > max_depth
                max_depth = d
                # trace back the farthest bus
                farthest_idx = findfirst(i -> dists[i] == d, 1:n)
                if farthest_idx !== nothing
                    walk = _trace_path_vertices(g, src_idx, farthest_idx)
                    max_path = [bus_name(v) for v in walk]
                    # AC buses are the vertices 1:n; a bus whose id happens to
                    # look like a DC-island label is still a bus.
                    max_path_buses = [bus_name(v) for v in walk if v <= n]
                end
            end
        end
        result["tree_depth_max"]   = max_depth
        # `longest_path_buses` lists AC buses only, as its consumers (DER and
        # IBR placement among them) expect; the full walk, DC-island vertices
        # included, is `longest_path_vertices`.
        result["longest_path_buses"] = max_path_buses
        result["longest_path_vertices"] = max_path
    end

    # Open switch isolated sections: an open switch's endpoint is only genuinely
    # isolated if it has NO closed path to a voltage source. The previous version
    # listed every open switch's bus_to unconditionally, so a bus still fed by a
    # closed line elsewhere was falsely reported as isolated. Filter by the true
    # source-connectivity from the closed-edge components.
    powered = falses(n)
    for comp in comps
        any(i -> i <= n && source[i], comp) || continue
        for i in comp; i <= n && (powered[i] = true); end
    end
    open_sw_buses = String[]
    for i in eachindex(t.switch.id)
        t.switch.open_switch[i] === true || continue
        for (key, b) in (("bus_from", t.switch.bus_from[i]), ("bus_to", t.switch.bus_to[i]))
            name = _bus_name(t, :switch, i, key, b)
            name === nothing || (b != 0 && powered[b]) || push!(open_sw_buses, name)
        end
    end
    result["open_switch_isolated_buses"] = unique(open_sw_buses)

    # Dangling buses: degree 1 with no bus-attached element. `ibr` is a
    # first-class category (a PV/STATCOM on a lateral) — omitting it made such a
    # bus a false dangling report, which the placement passes then skipped.
    occupied = copy(source)
    for table in (t.load, t.generator, t.capacitor, t.ibr), b in table.bus
        b == 0 || (occupied[b] = true)
    end
    has_shunt = falses(n)
    for b in t.shunt.bus; b == 0 || (has_shunt[b] = true); end
    # A further leg of a transformer bank is not a separate edge of the bus
    # graph, but its buses are not spare: the unit is connected there.
    bank_leg = falses(n)
    isempty(banks.merged) || for i in eachindex(t.transformer.id)
        (t.transformer.subtype[i], t.transformer.id[i]) in banks.merged || continue
        for b in (t.transformer.bus_from[i], t.transformer.bus_to[i]); b == 0 || (bank_leg[b] = true); end
    end
    # An earth rod on a neutral of its own is what earths the bus it hangs from.
    earthed_by_rod, rods = _earth_rods(tp)
    dangling = [t.bus.id[b] for b in 1:n if degrees[b] == 1 &&
                !(bank_leg[b] || b in rods || occupied[b] || has_shunt[b])]
    result["dangling_buses"] = dangling
    if !isempty(dangling)
        push!(findings, Finding(WARNING, "W.CONN.DANGLING", :connectivity, :bus, nothing,
            "$(length(dangling)) bus(es) are degree-1 with no attached load, generator, " *
            "shunt, capacitor, ibr, or source.",
            Dict{String,Any}("buses" => dangling)))
    end

    # Ends that hold nothing but a neutral earth. The shunt keeps them out of
    # the list above, although it serves nobody. One neighbor must be joined by
    # a branch that carries a phase: an earth electrode at the end of a neutral
    # conductor is where it belongs, and it earths the bus it hangs from. A
    # transformer winding is equipment, so the earthed star point of an unloaded
    # transformer is not listed either.
    # What the shunts of a bus are, and what else keeps its end from being spare.
    neutral_earth = falses(n); unclear = falses(n)
    for (i, b) in enumerate(t.shunt.bus)
        b == 0 && continue
        what = _shunt_kind(tp, i)
        (what === :neutral_earth ? neutral_earth : what === :undetermined ? unclear : occupied)[b] = true
    end
    for buses in (t.transformer.bus_from, t.transformer.bus_to, t.winding.bus), b in buses
        b == 0 || (occupied[b] = true)
    end
    # One neighbor, rods aside, by a branch that carries a phase.
    line_end(i) = (near = [j for j in neighbors(g, i) if !(j in rods)];
                   length(near) == 1 && only(near) in neighbors(g_phase, i))
    spare_ends(held) = [t.bus.id[b] for b in 1:n
                        if held(b) && !occupied[b] && !(b in rods) && line_end(b)]
    undetermined = spare_ends(b -> unclear[b])
    earthed = spare_ends(b -> (neutral_earth[b] || haskey(earthed_by_rod, b)) && !unclear[b])
    if !isempty(undetermined)
        # What settles it depends on what the case declares: a block overrides the
        # `neutral_terminal` of the buses.
        trigger, advice = roles === nothing ?
            ("conventions_malformed", "Correct the `terminal_conventions` block, which cannot be read.") :
            roles.inferred ?
            ("neutral_not_declared", "Declare `terminal_conventions`, with its phases and its neutral if there " *
                "is one. Where the terminal is a neutral, the `neutral_terminal` of each bus settles it as " *
                "well; do not name a phase there.") :
            ("label_not_in_conventions", "Add the label of the terminal to the `terminal_conventions` block; " *
                "it overrides the `neutral_terminal` of a bus.")
        push!(findings, Finding(WARNING, "W.CONN.EARTHED_END_UNDETERMINED", :connectivity, :network, nothing,
            "$(length(undetermined)) line end(s) have a shunt on one terminal and nothing else, and the " *
            "case does not say whether that terminal is a neutral or a phase, such as the earthed corner " *
            "of a delta. Whether these ends are empty was not assessed. " * advice,
            Dict{String,Any}("trigger" => trigger, "n_buses" => length(undetermined),
                "buses" => undetermined[1:min(end, _DEAD_END_WITNESSES)],
                "buses_truncated" => length(undetermined) > _DEAD_END_WITNESSES)))
    end
    result["dangling_earthed_buses"] = earthed
    if !isempty(earthed)
        push!(findings, Finding(WARNING, "W.CONN.DANGLING_EARTHED", :connectivity, :bus, nothing,
            "$(length(earthed)) line end(s) have a neutral earth and nothing else: no load, " *
            "generator, IBR, capacitor or other shunt. Check whether a customer is missing " *
            "there; if not, the earth adds a path that may not exist.",
            Dict{String,Any}("n_buses" => length(earthed),
                "buses" => earthed[1:min(end, _DEAD_END_WITNESSES)],
                "buses_truncated" => length(earthed) > _DEAD_END_WITNESSES)))
    end

    # Galvanic-zone phase topology: tag split-phase (center-tap-fed) and SWER
    # (single-wire, transformer-isolated) zones.
    zone_class = _zone_records(tp)
    result["zones"] = [Dict{String,Any}(
            "label"    => z.label,
            "topology" => string(z.topology),
            "phases"   => sort(collect(z.phases)),
            "n_buses"  => length(z.buses)) for z in zone_class]
    result["n_split_phase_zones"] = count(z -> z.topology == :split_phase, zone_class)
    result["n_swer_zones"]        = count(z -> z.topology == :swer, zone_class)

    # High-leg banks, resolved once for the network and indexed by secondary bus.
    high_leg_by_bus = Dict{Int32,Vector{Any}}()
    center_tap_row = Dict{String,Int}()
    if any(z -> z.topology == :split_phase, zone_class)
        bus_row = _row_numbers(t.bus.id)
        for bank in _high_leg_banks(@something tp.case _bank_records(t))
            b = get(bus_row, bank.bus_to, Int32(0))
            b == 0 || push!(get!(high_leg_by_bus, b, Any[]), bank)      # 0: not a declared bus
        end
        for (i, id) in enumerate(t.transformer.id)
            t.transformer.subtype[i] == "center_tap" && (center_tap_row[id] = i)
        end
    end
    for z in zone_class
        if z.topology == :split_phase
            ct = something(findfirst(f -> f[1] == "center_tap", z.feed), nothing)
            ct_id = ct === nothing ? "?" : z.feed[ct][2]
            # The anti-phase legs are the center-tapped winding's two outer
            # terminals. Any further phase conductor in the zone comes from a
            # banked power unit: the high leg of a four-wire delta.
            tm_to = ct === nothing ? nothing : _secondary_labels(t, center_tap_row[ct_id])
            legs = tm_to !== nothing && length(tm_to) == 3 ?
                sort!([tm_to[1], tm_to[3]]) : sort(collect(z.phases))
            # The high leg comes from the identified bank: the conductors a
            # high-leg power unit (the same units the voltage-level pass
            # reports) lands beyond the two legs. Another phase conductor in
            # the zone is listed separately, without a claim about its voltage.
            high_set = Set{String}()
            for bid in z.buses, bank in get(high_leg_by_bus, bid, ())
                bank.status == "verified" && union!(high_set, bank.high)
            end
            high = sort!(collect(high_set))
            other = sort!(collect(setdiff(z.phases, legs, high)))
            push!(findings, Finding(INFO, "I.PROV.SPLIT_PHASE_ZONE", :connectivity,
                :network, nothing,
                "Galvanic zone anchored at bus '$(z.label)' is split-phase " *
                "(fed by center_tap transformer '$(ct_id)'): legs $(legs) " *
                "are anti-phase about the center-tap neutral." *
                (isempty(high) ? "" : " Phase conductor(s) $(high) are supplied by a " *
                    "banked power unit — a high-leg (four-wire) delta, whose " *
                    "phase-to-neutral voltage differs from the legs'."),
                Dict{String,Any}("zone_anchor" => z.label, "center_tap" => ct_id,
                                 "phases" => sort(collect(z.phases)),
                                 "legs" => legs, "high_leg" => high,
                                 "other_phases" => other)))
        elseif z.topology == :swer
            push!(findings, Finding(INFO, "I.PROV.SWER_ZONE", :connectivity,
                :network, nothing,
                "Galvanic zone anchored at bus '$(z.label)' is modeled as single-wire " *
                "and transformer-isolated, which is consistent with a SWER " *
                "(single-wire earth-return) section. A metallic neutral left out " *
                "of the data gives the same picture; confirm the return path.",
                Dict{String,Any}("zone_anchor" => z.label,
                                 "phases" => sort(collect(z.phases)),
                                 "evidence" => "modeled_single_wire_topology")))
        end
    end

    result["supply_phase_consistency"] = _check_supply_phase_consistency(tp, findings, zone_class)
    result["structure"] = _topology_structure(tp, levels)
    result["switch_scenarios"] = _switch_scenarios(tp)
    structure = result["structure"]
    if !is_radial
        whole = structure["whole_network"]
        push!(findings, Finding(WARNING, "W.CONN.MESHED", :connectivity, :network, nothing,
            "Network contains $(n_edges - tree_edge_count) extra edge(s) forming cycles — not purely radial.",
            Dict{String,Any}(
                "extra_edges" => n_edges - tree_edge_count,
                "neutral_only_cycle_rank" => neutral_cycles,
                "simple_cycle_rank" => whole["simple_cycle_rank"],
                "parallel_excess" => whole["parallel_excess"],
                "transformer_mediated_cycle_rank" => whole["transformer_mediated_cycle_rank"],
                "dc_mediated_cycle_rank" => whole["dc_mediated_cycle_rank"],
                "cycle_closing_branches" => structure["cycle_closing_branches"])))
    end
    result
end

_secondary_labels(t::NetworkTables, i) =
    _map_labels(t, :transformer, i, "terminal_map_to", t.transformer.terminal_map_to[i])

# The voltage level of each bus as a number, and the labels; 1 is "unassigned".
function _bus_levels(t::NetworkTables, voltage_levels)
    names = ["unassigned"]; number = Dict("unassigned" => 1)
    row_of = _row_numbers(t.bus.id)
    level_of = ones(Int32, length(t.bus.id))
    for (label, level) in get(voltage_levels, "levels", Dict())
        k = get!(() -> (push!(names, string(label)); length(names)), number, string(label))
        for bus in get(level, "buses", String[])
            row = get(row_of, bus, 0)
            row == 0 || (level_of[row] = k)
        end
    end
    return level_of, names
end

# Line/switch conductor paths are independent of bus-level graph paths. This
# deliberately treats every transformer winding as a boundary port: winding
# coupling and phase conversion cannot be inferred from matching terminal names.
function _conductor_paths(t::NetworkTables, level_of, level_names)::Dict{String,Any}
    isempty(t.node.terminal) && return Dict{String,Any}("status" => "inapplicable",
        "reason" => "No bus terminal_names are declared.", "n_bus_terminals" => 0)
    c = _Conductors(t)
    edges, _ = _declared_conductors(t, c)
    parent = collect(Int32, eachindex(c.place))
    for (a, b) in edges; _join!(parent, a, b); end
    component_of, n_components = _number_groups(parent)
    boundary = falses(n_components)
    boundary[component_of[c.boundary]] .= true
    of_node(n) = component_of[c.place[n]]
    per_tier = Set((level_of[t.node.bus[n]], of_node(n)) for n in eachindex(c.place))
    n_per_tier = Dict{String,Int}()
    for (level, _) in per_tier
        n_per_tier[level_names[level]] = get(n_per_tier, level_names[level], 0) + 1
    end
    load_candidates = Dict{String,Any}[]
    n_load_terminals_without_boundary = 0
    for (i, id) in enumerate(t.load.id), n in t.load.terminal_map[i]
        (n == 0 || boundary[of_node(n)]) && continue
        n_load_terminals_without_boundary += 1
        length(load_candidates) < 10 && push!(load_candidates, Dict{String,Any}(
            "load_id" => id, "bus" => t.bus.id[t.load.bus[i]], "terminal" => t.node.terminal[n],
            "path_component" => Int(of_node(n))))
    end
    assessed = any(boundary)
    Dict{String,Any}(
        "status" => assessed ? "assessed" : "indeterminate",
        "scope" => "mapped_line_and_closed_switch_conductors_with_transformer_ports_as_boundaries",
        "n_bus_terminals" => length(c.place),
        "n_mapped_conductor_edges" => length(edges),
        "n_skipped_branches" => c.n_skipped,
        "n_path_components" => n_components,
        "n_boundary_components" => count(boundary),
        "path_components_by_voltage_tier" => n_per_tier,
        "n_load_terminals_without_boundary" => assessed ? n_load_terminals_without_boundary : nothing,
        "load_terminal_witnesses" => assessed ? load_candidates : Dict{String,Any}[])
end

_topology_structure(net::Dict{String,Any}, voltage_levels::Dict{String,Any}) =
    _topology_structure(_topology(net), voltage_levels)

function _topology_structure(tp::_Topology, voltage_levels)::Dict{String,Any}
    t = tp.t; n = length(t.bus.id)
    ends(branches) = [(b.from, b.to) for b in branches]
    ac = [b for b in tp.branches if b.kind != _DC_LINK_BRANCH]

    level_of, level_names = _bus_levels(t, voltage_levels)
    in_tier = _cycle_counts(level_of, length(level_names), ends(tp.branches))
    cross_level = count(b -> level_of[b.from] != level_of[b.to], tp.branches)
    tiers = [merge!(in_tier[k], Dict{String,Any}("level" => level_names[k]))
             for k in sortperm(level_names) if in_tier[k]["n_buses"] > 0]

    # A DC link is not a galvanic branch of a zone, wherever its ends are.
    zone_of, n_zones = _zone_numbers(tp)
    zones = _cycle_counts(zone_of, n_zones, ends(ac))
    # A continuous branch between zones can only be a neutral-only line or switch. It is
    # skipped on purpose: a neutral bond is not a zone interface.
    incident = unique!(sort!([(zone_of[b], branch.kind, branch.kind == _WINDING_BRANCH ?
                                Int32(_unit_of_winding(t, branch.row)) : branch.row)
                              for branch in ac if zone_of[branch.from] != zone_of[branch.to] &&
                                                  !_is_continuous(tp, branch)
                              for b in (branch.from, branch.to)]))
    n_incident = zeros(Int, n_zones)
    for (z, _, _) in incident; n_incident[z] += 1; end
    for (z, buses) in enumerate(_group_members(zone_of, n_zones))
        merge!(zones[z], Dict{String,Any}("anchor" => t.bus.id[first(buses)],
            "voltage_levels" => sort!(level_names[unique(level_of[buses])]),
            "n_incident_isolating_transformers" => n_incident[z]))
    end

    all_buses = ones(Int32, n)
    whole = only(_cycle_counts(all_buses, 1, ends(tp.branches)))
    # Attribute each cycle to what closes it. Galvanic-zone ranks count lines
    # and switches inside a zone; what remains without DC links is closed
    # through transformers; what DC links add is closed through a DC island.
    ac_rank = only(_cycle_counts(all_buses, 1, ends(ac)))["cycle_rank"]
    # What one "physical branch" is in these counts and in the cycle witnesses.
    whole["branch_scope"] = "lines; closed switches; two-bus transformers, with a bank of " *
        "single-phase units counted once; n_winding winding pairs; DC links between " *
        "converters on one DC island. Neutral-only lines and switches are included here " *
        "and reported separately as neutral_only_cycle_rank by the mesh verdict."
    whole["n_merged_bank_legs"] = length(tp.banks.merged)
    whole["n_dc_links"] = length(tp.branches) - length(ac)
    zone_rank = sum(z["cycle_rank"] for z in zones; init=0)
    whole["transformer_mediated_cycle_rank"] = ac_rank - zone_rank
    whole["dc_mediated_cycle_rank"] = whole["cycle_rank"] - ac_rank

    # A deterministic spanning forest localizes each excess physical branch.
    # A closing branch is only a graph witness; its record is not necessarily
    # defective and may be an intentional parallel circuit or tie.
    closing = Dict{String,Any}[]
    parent = collect(Int32, 1:n)
    # AC branches build the forest first, so a cycle that exists only through a
    # DC link names that link (and its DC island) as the closing branch.
    for b in _named_order(tp)
        _join!(parent, b.from, b.to) && continue
        length(closing) < 10 || break
        push!(closing, Dict{String,Any}(
            "kind" => _branch_kind(tp, b), "component_id" => _branch_id(tp, b),
            "bus_from" => t.bus.id[b.from], "bus_to" => t.bus.id[b.to]))
    end

    parallel = _parallel_line_evidence(_parallel_lines(tp); name_of=b -> t.bus.id[b],
                                       level_of=b -> level_names[level_of[b]])
    delete!(parallel, "groups") # full groups remain only in the legacy redundancy result
    Dict{String,Any}(
        "whole_network" => whole, "voltage_tiers" => tiers, "galvanic_zones" => zones,
        "cycle_closing_branches" => closing,
        "conductor_paths" => _conductor_paths(t, level_of, level_names),
        "n_cross_tier_edges" => cross_level, "n_skipped_branches" => length(tp.skipped_ids),
        "parallel_lines" => parallel)
end

# The branches by kind and id, DC links last. Lines and switches, the bulk, are in this
# order already, because their tables are sorted by id.
function _named_order(tp::_Topology)
    k = something(findfirst(b -> !(b.kind in (_LINE_BRANCH, _SWITCH_BRANCH)), tp.branches), length(tp.branches) + 1)
    rest = sort(tp.branches[k:end]; by=b -> (b.kind == _DC_LINK_BRANCH, _branch_kind(tp, b), _branch_id(tp, b)))
    return Iterators.flatten((view(tp.branches, 1:k-1), rest))
end

# Lines between the same two declared buses: one `(bus pair, members)` per group of two
# or more, with `(id, record, whether it runs from the first bus)` for each member.
function _parallel_lines(tp::_Topology)
    t = tp.t
    rows = [(minmax(a, b)..., Int32(i)) for (i, (a, b)) in enumerate(zip(t.line.bus_from, t.line.bus_to))
            if a != 0 && b != 0 && a != b]
    sort!(rows)
    groups = Tuple{Tuple{Int32,Int32},Vector{Tuple{String,Any,Bool}}}[]
    first_row = 1
    for k in eachindex(rows)
        k < length(rows) && rows[k+1][1:2] == rows[k][1:2] && continue
        if k > first_row
            pair = rows[k][1:2]
            push!(groups, (pair, [(t.line.id[i], _line_record(tp, i), t.line.bus_from[i] == pair[1])
                                  for (_, _, i) in view(rows, first_row:k)]))
        end
        first_row = k + 1
    end
    return groups
end

_line_record(tp::_Topology, i) = tp.case === nothing ? _write_line(tp.t, i) :
    tp.case["line"][tp.t.line.id[i]]

"""
    _check_supply_phase_consistency(tp, findings, zone_class) -> Dict

Flag galvanic zones whose buses contradict their supply. Phase count and
separation are fixed inside a galvanic zone — only a transformer (Scott-T,
center-tap, open-wye/open-delta bank) can change them — so a bus cannot carry more phases than
its feed provides, and a balanced 3-phase bus cannot sit downstream of a source
that is not a 120° rotation.

- `W.PROV.PHASE_COUNT_EXCEEDS_SUPPLY` — a bus declares more phase conductors than
  the zone's galvanic feed (voltage source or feeding-transformer secondary)
  supplies. Catches a 3φ bus fed by a single-phase (1) or split-phase 180° (2-leg)
  supply.
- `W.PROV.PHASE_ARRANGEMENT_MISMATCH` — the zone has a 3-phase bus and enough
  conductors, but its voltage source's angle arrangement is zero/quadrature/
  anti-phase/incoherent rather than a 120° rotation, so it cannot establish a
  rotating 3-phase field.

Phase conductors are counted with the case's resolved terminal roles
(`terminal_conventions`, or the naming convention when none is declared):
neutral- and earth-role labels are not phases.
"""
function _check_supply_phase_consistency(tp::_Topology, findings::Vector{Finding},
                                         zone_class)::Dict{String,Any}
    t = tp.t
    is_return = _return_label_predicate(tp.roles)
    _phases(labels) = (nt = _neutral_terminal(labels); [x for x in labels if !is_return(x, nt)])
    bus_labels(b) = something(_map_labels(t, :bus, b, "terminal_names", bus_nodes(t, b)), String[])
    n_phases = [length(_phases(bus_labels(b))) for b in eachindex(t.bus.id)]
    transformer_row = Dict((t.transformer.subtype[i], id) => i for (i, id) in enumerate(t.transformer.id))
    unit_row = _row_numbers(t.n_winding.id)
    # Phase conductors one feeding transformer lands in this zone.
    function _landed_phases(subtype, id, zone_buses)
        subtype == "n_winding" || return _phases(something(_secondary_labels(t, transformer_row[(subtype, id)]), String[]))
        # The windings that supply THIS zone are the ones whose bus falls inside it.
        out = String[]
        for k in _range(t.n_winding.winding_ptr, unit_row[id])
            insorted(t.winding.bus[k], zone_buses) || continue
            append!(out, _phases(something(
                _map_labels(t, :winding, k, "terminal_map", t.winding.terminal_map[k]), String[])))
        end
        return out
    end
    sources_at = Dict{Int32,Vector{Int}}()
    for (i, b) in enumerate(t.voltage_source.bus)
        b == 0 || push!(get!(() -> Int[], sources_at, b), i)
    end

    affected = String[]
    bank_membership = tp.banks.membership
    for z in zone_class
        # ── supplied phase count, and the source angle arrangement if source-fed ──
        supplied = 0
        src_arr  = :unknown
        src_id   = nothing
        for i in sort!([i for (b, rows) in sources_at if insorted(b, z.buses) for i in rows])
            tm = something(_map_labels(t, :voltage_source, i, "terminal_map", t.voltage_source.terminal_map[i]), String[])
            nt = _neutral_terminal(tm)
            va = t.voltage_source.v_angle[i]
            angs = [va[k] for k in 1:min(length(tm), length(va)) if !is_return(tm[k], nt)]
            np = length(_phases(tm))
            if np > supplied
                supplied = np; src_id = t.voltage_source.id[i]
                src_arr  = length(angs) >= 2 ? _phase_separation_class(angs) :
                           np == 1            ? :single_phase : :unknown
            end
        end
        # A bank of single-phase units supplies the UNION of its legs: three
        # L-N units, or two open-delta units on (a,b) and (b,c), establish all
        # three phase conductors although each unit lands only one or two.
        # The union is taken per bank, that is over units sharing one
        # (supply point, bus_to) pair, primary buses joined by closed switches
        # being one supply point; unrelated single-phase units elsewhere in
        # the zone do not add up to a three-phase supply.
        fed_by_pair = Dict{Any,Set{String}}()
        for unit in z.feed
            union!(get!(() -> Set{String}(), fed_by_pair, get(bank_membership, unit, unit)),
                   _landed_phases(unit..., z.buses))
        end
        for fed in values(fed_by_pair)
            supplied = max(supplied, length(fed))
        end
        supplied == 0 && continue   # no identifiable supply — cannot judge

        offenders = [t.bus.id[b] for b in z.buses if n_phases[b] > supplied]
        if !isempty(offenders)
            push!(affected, z.label)
            push!(findings, Finding(WARNING, "W.PROV.PHASE_COUNT_EXCEEDS_SUPPLY",
                :connectivity, :network, nothing,
                "Galvanic zone anchored at '$(z.label)' is supplied with $supplied " *
                "phase(s) but contains bus(es) declaring more ($(join(offenders, ", "))). " *
                "Phase count cannot increase without a transformer (Scott-T, " *
                "center-tap, open-wye/open-delta bank).",
                Dict{String,Any}("zone_anchor" => z.label, "supplied_phases" => supplied,
                                 "offending_buses" => offenders)))
            continue
        end

        if src_id !== nothing && any(b -> n_phases[b] >= 3, z.buses) &&
                src_arr in (:zero, :quadrature, :anti_phase, :incoherent)
            push!(affected, z.label)
            push!(findings, Finding(WARNING, "W.PROV.PHASE_ARRANGEMENT_MISMATCH",
                :connectivity, :network, nothing,
                "Galvanic zone anchored at '$(z.label)' contains a 3-phase bus but its " *
                "voltage source '$(src_id)' has a $(src_arr) angle arrangement (not a " *
                "120° positive/negative rotation) — it cannot establish a rotating " *
                "3-phase field; a true 3-phase supply or a phase-converting " *
                "transformer (e.g. Scott-T) is required.",
                Dict{String,Any}("zone_anchor" => z.label, "source" => src_id,
                                 "arrangement" => string(src_arr))))
        end
    end
    Dict{String,Any}("n" => length(affected), "ids" => affected)
end

"""Simple BFS path reconstruction."""
function _trace_path_vertices(g::SimpleGraph, src::Integer, dst::Integer)::Vector{Int}
    prev = fill(-1, nv(g))
    visited = falses(nv(g))
    queue   = Int[src]
    visited[src] = true
    while !isempty(queue)
        v = popfirst!(queue)
        v == dst && break
        for w in neighbors(g, v)
            visited[w] && continue
            visited[w] = true
            prev[w] = v
            push!(queue, w)
        end
    end
    path = Int[]
    v = dst
    while v != -1
        push!(path, v)
        v = prev[v]
    end
    reverse!(path)
end

# Endpoint-normalized declaration comparison, shared by topology and redundancy.
# Ordered conductor coordinates are compared strictly; no inferred permutation.
# `groups` holds `(bus pair, members)` as `_parallel_lines` returns it; `level_of` gives
# the voltage level of a bus of a pair.
function _parallel_line_evidence(net::Dict{String,Any})
    # Every pair of names counts here, also of buses that the case does not declare.
    groups = Dict{Tuple{String,String},Vector{Tuple{String,Any,Bool}}}()
    for (id, line) in get(net, "line", Dict())
        line isa AbstractDict || continue
        a = get(line, "bus_from", nothing); b = get(line, "bus_to", nothing)
        a isa AbstractString && b isa AbstractString && a != b || continue
        pair = minmax(String(a), String(b))
        push!(get!(groups, pair, Tuple{String,Any,Bool}[]), (string(id), line, a == pair[1]))
    end
    _parallel_line_evidence([(pair, sort!(groups[pair], by=first)) for pair in sort!(collect(keys(groups)))
                             if length(groups[pair]) > 1])
end

function _parallel_line_evidence(groups::Vector; level_of=_ -> "unassigned", name_of=identity)
    names = ("incomplete_terminal_map", "terminal_map_disagreement", "unsupported_orientation",
             "same_declared_fields", "different_declared_fields")
    counts = Dict(k => 0 for k in names); members_by_class = copy(counts); excess_by_class = copy(counts)
    multiplicities = Dict{String,Int}(); full = Dict{String,Any}[]; witnesses = Dict{String,Any}[]
    for (ends, members) in groups
        pair = name_of.(ends); n = length(members)
        maps = Any[]; fields = Any[]; supported = true
        for (_, line, forward) in members
            fm = get(line, forward ? "terminal_map_from" : "terminal_map_to", nothing)
            tm = get(line, forward ? "terminal_map_to" : "terminal_map_from", nothing)
            push!(maps, (fm, tm))
            normalized = Dict{String,Any}()
            for (k, v) in line
                k in ("bus_from", "bus_to", "terminal_map_from", "terminal_map_to", "meta") && continue
                key = k; value = v
                if !forward
                    m = match(r"^([GB])_(from|to)_(.+)$", k)
                    if m !== nothing
                        key = "$(m[1])_$(m[2] == "from" ? "to" : "from")_$(m[3])"
                    elseif k in ("va_diff_min", "va_diff_max")
                        key = k == "va_diff_min" ? "va_diff_max" : "va_diff_min"
                        if v isa Real || (v isa AbstractVector && all(x -> x isa Real, v))
                            value = -v
                        else
                            supported = false
                        end
                    end
                end
                normalized[key] = value
            end
            push!(fields, normalized)
        end
        validmap(m) = m isa AbstractVector && !isempty(m) && all(t -> t isa AbstractString, m) && length(unique(m)) == length(m)
        class = any(m -> !validmap(m[1]) || !validmap(m[2]) || length(m[1]) != length(m[2]), maps) ? "incomplete_terminal_map" :
            !all(m -> isequal(m, maps[1]), maps) ? "terminal_map_disagreement" :
            !supported ? "unsupported_orientation" :
            all(f -> isequal(f, fields[1]), fields) ? "same_declared_fields" : "different_declared_fields"
        counts[class] += 1; members_by_class[class] += n; excess_by_class[class] += n-1
        multiplicities[string(n)] = get(multiplicities, string(n), 0)+1
        ids = [m[1] for m in members]
        push!(full, Dict{String,Any}("bus_from" => pair[1], "bus_to" => pair[2], "line_ids" => ids,
            "classification" => class, "n_members" => n, "n_excess" => n-1))
        if count(w -> w["classification"] == class, witnesses) < 5
            push!(witnesses, Dict{String,Any}("bus_pair" => collect(pair), "line_ids" => ids[1:min(end, 5)],
                "classification" => class, "n_members" => n, "n_excess" => n-1,
                "members_truncated" => n > 5, "voltage_level" => level_of(ends[1])))
        end
    end
    Dict{String,Any}("n_groups" => length(full), "groups" => full, "classification_counts" => counts,
        "member_counts_by_class" => members_by_class, "excess_counts_by_class" => excess_by_class,
        "multiplicity_counts" => multiplicities, "n_parallel_excess" => sum(values(excess_by_class)),
        "n_identical_group_excess" => excess_by_class["same_declared_fields"],
        "witnesses" => witnesses, "witnesses_per_class_limit" => 5, "member_witness_limit" => 5,
        "witnesses_truncated" => length(witnesses) < length(full),
        "comparison_basis" => "ordered_maps_and_all_declared_fields_except_meta_with_endpoint_shunts_and_signed_angle_bounds_normalized",
        "asset_identity" => "unassessed")
end
