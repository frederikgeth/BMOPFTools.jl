"""
    voltage_level_analysis(net, findings) -> Dict{String,Any}

Propagate nominal voltage through the network graph via BFS from each
voltage source, assigning a voltage level to every bus. It starts from the
nominal voltage of the source, not from the set-point `v_magnitude`; each entry
of `source_nominals` states it and where it came from. Transformers
are level-change edges; all other edges (lines, switches) must connect
buses at the same level.

Lines and closed switches that map only neutral- or earth-role terminals at
both ends (see `_neutral_only_branch`), such as a primary-to-secondary neutral
bond beside a service transformer, carry no phase conductor. They neither
propagate a nominal voltage nor count as level crossings. A bus whose terminals
are all neutral/earth-role and which is reached only through such branches has
no phase voltage level; it is listed in `neutral_only_buses` instead of
`unassigned_buses`.

Returns identified voltage levels, bus assignments, and any consistency
violations.
"""
function voltage_level_analysis(net::Dict{String,Any},
                                 findings::Vector{Finding}; phase_order=Dict())::Dict{String,Any}
    # A direct call builds whole-network indices once, as inside `analyze`.
    _analysis_memo_active() || return _with_analysis_memo(() -> voltage_level_analysis(net, findings; phase_order=phase_order))
    net = _with_readable_numbers(net)
    isempty(get(net, "bus", Dict())) && return Dict{String,Any}()
    source_nominals = _source_nominals(net)
    _check_source_nominals!(findings, net, source_nominals)
    _voltage_level_results(_topology(net), net, source_nominals, findings; phase_order)
end

# The same on tables, for a network too large for dictionaries. Internal, like the
# tables. The rules for transformers, sources and the loads next to a source read
# records, which are written for those elements alone.
function voltage_level_analysis(t::NetworkTables, findings::Vector{Finding}; phase_order=Dict())::Dict{String,Any}
    _analysis_memo_active() || return _with_analysis_memo(() -> voltage_level_analysis(t, findings; phase_order=phase_order))
    isempty(t.bus.id) && return Dict{String,Any}()
    tp = _topology(t)
    copper = _Copper(t, tp.roles, (_, _) -> false)
    net = _voltage_records(t, copper)
    is_return(bus, x) = _is_return(copper, _node_number(copper.numbers, bus, x))
    context = _WindingContext(net, tp.roles, is_return, copper)
    source_nominals = _source_nominals(net; context)
    _check_source_nominals!(findings, net, source_nominals; tables=() -> t, tp.roles)
    _voltage_level_results(tp, net, source_nominals, findings; phase_order, context)
end

# The records that the pass reads: transformers, sources, the loads on the service of a
# source, and the buses of all of these. Following a conductor from a source to a
# high-leg bank needs the whole case.
function _voltage_records(t::NetworkTables, copper)
    "center_tap" in t.transformer.subtype && "single_phase" in t.transformer.subtype && return to_dict(t)
    net = _TransformerRecords(t).net
    for (key, value) in t.document; net[key] = value; end
    supplied = Set{Int32}(_copper_root(copper.service, b) for b in t.voltage_source.bus)
    sources = net["voltage_source"] = Dict{String,Any}(zip(t.voltage_source.id, _write_records(t, :voltage_source, t.voltage_source)))
    loads = net["load"] = Dict{String,Any}(t.load.id[i] => _write_row(t, :load, t.load, i)
        for i in eachindex(t.load.id) if _copper_root(copper.service, t.load.bus[i]) in supplied)
    for record in Iterators.flatten((values(sources), values(loads)))
        bus = record["bus"]
        haskey(net["bus"], bus) || (net["bus"][bus] =
            _write_terminals!(Dict{String,Any}(), t.node, bus_nodes(t, copper.numbers.bus_of[bus])))
    end
    for b in t.voltage_source.bus
        isdeclared(t.bus.v_declared[b]) && (net["bus"][t.bus.id[b]]["v_declared"] = t.bus.v_declared[b])
    end
    return net
end

# `net` holds at least the records of `_voltage_records`.
function _voltage_level_results(tp::_Topology, net, source_nominals, findings; phase_order=Dict(), context=nothing)
    t = tp.t
    result = Dict{String,Any}()

    # --- Propagation ---
    # From each source's nominal, not its set-point (`source_nominal.jl`).
    # High-leg banks are resolved once and shared by every step below.
    high_leg_banks = _high_leg_banks(net)
    graph = _VoltageGraph(tp, net; high_leg=_high_leg_power_units(high_leg_banks), context)
    levels = _propagate(graph, _source_bus_nominals(source_nominals)) do bus, existing_v, expected_v, edge_id
        # Check consistency: allow 5% tolerance for floating point
        abs(existing_v - expected_v) / max(expected_v, 1.0) > 0.05 || return
        push!(findings, Finding(ERROR, "E.VOLT.LEVEL_MISMATCH",
            :voltage_levels, :bus, bus,
            "Bus '$bus' assigned conflicting voltage levels " *
            "$(round(existing_v/1000, digits=2)) kV and " *
            "$(round(expected_v/1000, digits=2)) kV.",
            Dict{String,Any}("bus" => bus,
                             "existing_v" => existing_v,
                             "expected_v" => expected_v,
                             "via_edge"   => edge_id)))
    end
    assigned_level = _named_levels(graph, levels)

    # Return-only buses reached through neutral-only branches carry no phase
    # level; they are not islanded from a source.
    neutral_only = _neutral_only_buses(tp, graph.numbers, levels)

    # Buses with no assigned level (islanded from all sources)
    unassigned = sort!([t.bus.id[b] for b in eachindex(t.bus.id) if isnan(levels[b]) && !(b in neutral_only)])
    if !isempty(unassigned)
        push!(findings, Finding(WARNING, "W.VOLT.UNASSIGNED", :voltage_levels, :bus, nothing,
            "$(length(unassigned)) bus(es) have no reachable voltage source — may be islanded.",
            Dict{String,Any}("buses" => unassigned)))
    end

    # --- Group buses into voltage levels ---
    # Cluster buses with the same nominal voltage (within 5%)
    centroids, level_of = _cluster_voltage_levels(levels)

    numbers = graph.numbers
    names = [String[] for _ in centroids]
    for (b, k) in enumerate(level_of); k == 0 || push!(names[k], numbers.bus_names[b]); end
    # The elements within each level. An undeclared bus without a number has no level.
    at(kind, i, key, row) = (b = row != 0 ? row : _bus_number(numbers, something(_bus_name(t, kind, i, key, row), ""));
        b == 0 ? 0 : level_of[b])
    lines, loads, generators = ([String[] for _ in centroids] for _ in 1:3)
    for (i, id) in enumerate(t.line.id)
        k = at(:line, i, "bus_from", t.line.bus_from[i])
        k != 0 && k == at(:line, i, "bus_to", t.line.bus_to[i]) && push!(lines[k], id)
    end
    for (kind, table, members) in ((:load, t.load, loads), (:generator, t.generator, generators))
        for (i, id) in enumerate(table.id)
            k = at(kind, i, "bus", table.bus[i])
            k == 0 || push!(members[k], id)
        end
    end
    levels_out = Dict{String,Any}()
    for (k, level_v) in enumerate(centroids)
        levels_out[_voltage_level_label(level_v)] = Dict{String,Any}(
            "nominal_v"  => level_v, "nominal_kv" => level_v / 1000.0,
            "buses"      => sort!(names[k]), "n_buses" => length(names[k]),
            "lines"      => lines[k], "n_lines" => length(lines[k]),
            "loads"      => loads[k], "n_loads" => length(loads[k]),
            "generators" => generators[k], "n_generators" => length(generators[k]))
    end

    result["levels"]              = levels_out
    result["source_nominals"]     = _source_nominal_record.(source_nominals)
    result["voltage_basis"]       = "phase_to_reference"
    result["voltage_basis_note"]  = "Nominal phase-to-reference magnitudes; balanced three-phase line-to-line values are √3 times these values."
    result["n_levels"]            = length(levels_out)
    result["bus_voltage_map"]     = assigned_level
    result["unassigned_buses"]    = unassigned
    result["neutral_only_buses"]  = sort!(String[numbers.bus_names[b] for b in neutral_only])

    # Transformer transition summary
    transitions = _transformer_transitions(net, assigned_level; phase_order)
    result["transformer_transitions"] = transitions
    # Buses whose phase-to-neutral voltage is not uniform across conductors
    # (high-leg delta); the reported level is the center-tapped leg voltage.
    result["high_leg_units"] = sort!([b.id for b in high_leg_banks if b.status != "undetermined"])
    result["high_leg_banks"] = [Dict{String,Any}("power_unit" => b.id, "lighting_unit" => b.lighting,
        "bus_from" => b.bus_from, "bus_to" => b.bus_to, "high_leg" => b.high, "status" => b.status,
        "secondary_amplitude_ratio" => b.amplitude_ratio,
        "secondary_amplitude_range" => b.amplitude_range === nothing ? nothing : collect(b.amplitude_range))
        for b in high_leg_banks]
    result["mixed_phase_to_neutral_buses"] = sort!(unique!(String[b.bus_to for b in high_leg_banks
                                                                  if b.status == "verified"]))

    # Check: non-transformer edges crossing voltage levels
    _check_level_crossing_lines(tp, numbers, levels, findings)
    _check_transformer_ratio_consistency(net, assigned_level, findings; banks=high_leg_banks)

    result
end

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

# A 1-phase winding is connected phase-to-phase when its terminal map spans two
# phase conductors with no neutral — so its v_nom is a line-to-line voltage.
function _winding_phase_to_phase(net, t::AbstractDict, key::String;
                                 roles=_index_roles(net))::Bool
    tm = get(t, key, nothing)
    tm isa AbstractVector || return false
    bid=get(t,key=="terminal_map_from" ? "bus_from" : "bus_to",nothing)
    c=Dict{String,Any}("bus"=>bid,"terminal_map"=>tm)
    ctx=_device_index_context(net,"transformer","",c; roles)
    ctx.reason===nothing && ctx.roles==["phase","phase"]
end

# Which buses share a level or a ratio of levels. The edges that leave bus number `b` are
# `edges[ptr[b]:ptr[b+1]-1]`, in the order in which they are followed; `ratio` is the
# level of `to` over that of `b`. Buses that only an element names have numbers too.
struct _LevelEdge
    to::Int32
    ratio::Float64
    id::String
end
struct _VoltageGraph
    numbers::_Numbers
    ptr::Vector{Int32}
    edges::Vector{_LevelEdge}
end

function _VoltageGraph(tp::_Topology, net::Dict{String,Any};
                       high_leg=_high_leg_power_units(net), context=nothing)
    t = tp.t
    numbers = _Numbers(t)
    roles = _index_roles(net)
    from = Int32[]; edges = _LevelEdge[]
    function add!(a, b, id, ratio)
        # A unit whose windings share one bus (a zig-zag leg) relates no two
        # buses' levels; its coils span internal terminals, not bus voltages.
        (a == b || a == 0 || b == 0) && return
        push!(from, a, b); push!(edges, _LevelEdge(b, ratio, id), _LevelEdge(a, 1.0 / ratio, id))
    end

    # A bus's transformer edges are ordered by subtype and winding, rated and
    # decided before the others, and by ratio, as the per-unit bases order theirs
    # (`_compute_classic_bases`), so renaming a unit does not change which of two
    # unequal units between the same two buses sets a level. The id breaks exact
    # ties.
    ranked = Tuple{Tuple{Int,Int,Bool,Float64,String},Int32,_LevelEdge}[]
    function add_xfmr!(a, b, order, winding, eid, ratio; decided=true)
        a == b && return      # as in add!
        a, b = _bus_number!(numbers, String(a)), _bus_number!(numbers, String(b))
        for (from, to, r) in ((a, b, ratio), (b, a, 1.0 / ratio))
            push!(ranked, ((order, winding, !decided, -r, eid), from, _LevelEdge(to, r, eid)))
        end
    end

    # Transformers first so transformer-defined level boundaries take BFS priority
    # over line edges. When both a transformer and a line connect the same two
    # buses, the transformer must win to detect line-crossing violations correctly.
    xfmr = get(net, "transformer", Dict())
    for (order, subtype) in enumerate(TRANSFORMER_SUBTYPES)
        subtype in WINDING_LIST_SUBTYPES && continue   # n_winding below
        sub = get(xfmr, subtype, nothing)
        sub isa Dict || continue
        for (id, t) in sub
            (subtype, string(id)) in high_leg && continue
            f = get(t, "bus_from", nothing); b = get(t, "bus_to", nothing)
            (f isa AbstractString && b isa AbstractString) || continue
            vf = get(t, "v_nom_from", nothing)
            vt = get(t, "v_nom_to",   nothing)
            rated = vf !== nothing && vt !== nothing && Float64(vf) > 0
            ratio = rated ? Float64(vt) / Float64(vf) : 1.0
            # Bus nominals are phase-to-ground, but a 1-phase winding connected
            # PHASE-TO-PHASE (terminal_map = two phases, no neutral, e.g. a SWER
            # isolating transformer tapped across two MV phases) has its v_nom on a
            # line-to-line basis (√3 × phase-to-ground). Correct the ratio per side
            # so the phase-to-ground nominal propagates consistently. Scoped to
            # single_phase/center_tap — wye/delta subtypes carry their own √3.
            if subtype in ("single_phase", "center_tap")
                bf = _winding_phase_to_phase(net, t, "terminal_map_from"; roles) ? sqrt(3.0) : 1.0
                bt = _winding_phase_to_phase(net, t, "terminal_map_to"; roles) ? sqrt(3.0) : 1.0
                ratio *= bf / bt
            end
            add_xfmr!(f, b, order, 2, id, ratio; decided=rated)
        end
    end

    # n-winding: edge from winding 1 to every other winding (ratio v_nom_j/v_nom_1).
    # Bus nominals are per conductor (phase-to-reference). A WYE winding's v_nom
    # is already its line-to-neutral coil voltage, but a three-phase DELTA
    # winding's v_nom is the line-to-line coil voltage, √3 above it, and so is
    # that of a two-terminal coil between two phases. When the case does not
    # decide where the coils of a pair stand (`winding_voltage.jl`), a
    # two-terminal coil counts with its v_nom.
    n_winding = get(xfmr, "n_winding", Dict())
    isempty(n_winding) || context !== nothing || (context = _winding_context(net))
    order = findfirst(==("n_winding"), TRANSFORMER_SUBTYPES)
    for (id, t) in n_winding
        ws = _nw_windings(t)
        isempty(ws) && continue
        factors = _winding_factors(context, "n_winding", t; ws)
        isempty(ws[1].bus) && continue
        for j in 2:length(ws)
            (isempty(ws[j].bus) || ws[j].bus == ws[1].bus) && continue
            decided = factors[1].reason === nothing && factors[j].reason === nothing
            per_conductor(k) = length(ws[k].terminal_map) == 2 ?
                (decided ? ws[k].v_nom / factors[k].k : ws[k].v_nom) :
                ws[k].connection == "DELTA" && length(ws[k].terminal_map) == 3 ?
                ws[k].v_nom / sqrt(3.0) : ws[k].v_nom
            v1, vj = per_conductor(1), per_conductor(j)
            add_xfmr!(ws[1].bus, ws[j].bus, order, j, id, v1 > 0 ? vj / v1 : 1.0; decided=decided && v1 > 0)
        end
    end
    for (_, a, edge) in sort!(ranked; by=first)
        push!(from, a); push!(edges, edge)
    end

    # A neutral-only branch carries no phase conductor and therefore no
    # nominal phase voltage between its buses.
    _require_switch_states(t)
    for (kind, table) in ((:line, t.line), (:switch, t.switch)), i in eachindex(table.id)
        kind === :switch && t.switch.open_switch[i] === true && continue
        _neutral_only_row(tp, kind, table, i) && continue
        add!(_bus_number!(numbers, kind, i, "bus_from", table.bus_from[i]),
             _bus_number!(numbers, kind, i, "bus_to", table.bus_to[i]), table.id[i], 1.0)
    end

    # Group by bus and keep the order.
    ptr = zeros(Int32, length(numbers.bus_names) + 1)
    foreach(b -> ptr[b+1] += 1, from)
    ptr[1] = 1; cumsum!(ptr, ptr)
    next = copy(ptr); sorted = similar(edges)
    for (b, edge) in zip(from, edges)
        sorted[next[b]] = edge; next[b] += 1
    end
    return _VoltageGraph(numbers, ptr, sorted)
end

# The level of every bus number reached from the buses in `seeds`, `NaN` for the others.
# `visit(bus, level, expected, edge_id)` is called for each edge to a bus that has a level.
function _propagate(visit, graph::_VoltageGraph, seeds::AbstractDict)
    # Highest voltage first, so that the result does not depend on dictionary order.
    first_buses = sort!(collect(keys(seeds)); by=bus -> (-seeds[bus], bus))
    queue = Int32[_bus_number!(graph.numbers, bus) for bus in first_buses]
    levels = fill(NaN, length(graph.numbers.bus_names)); reached = falses(length(levels))
    for (b, bus) in zip(queue, first_buses); levels[b] = seeds[bus]; reached[b] = true; end
    for b in queue                      # grows while it is read
        b < length(graph.ptr) || continue
        for edge in view(graph.edges, graph.ptr[b]:graph.ptr[b+1]-1)
            expected = levels[b] * edge.ratio
            if reached[edge.to]
                visit(graph.numbers.bus_names[edge.to], levels[edge.to], expected, edge.id)
            else
                levels[edge.to] = expected; reached[edge.to] = true
                push!(queue, edge.to)
            end
        end
    end
    return levels
end

_named_levels(graph::_VoltageGraph, levels) =
    Dict{String,Float64}(graph.numbers.bus_names[b] => v for (b, v) in enumerate(levels) if !isnan(v))

# Buses without a phase level whose terminals are all neutral/earth-role and
# that are reached from a leveled bus through neutral-only lines or closed
# switches (for example, a grounding-electrode bus).
function _neutral_only_buses(tp::_Topology, numbers::_Numbers, levels)::Set{Int32}
    t = tp.t
    reached = Set{Int32}()
    joined = Dict{Int32,Vector{Int32}}()
    for (kind, table) in ((:line, t.line), (:switch, t.switch)), i in eachindex(table.id)
        kind === :switch && t.switch.open_switch[i] === true && continue
        # An undeclared bus has no terminals to tell it is a return.
        a, b = table.bus_from[i], table.bus_to[i]
        a != 0 && b != 0 && _neutral_only_row(tp, kind, table, i) || continue
        push!(get!(() -> Int32[], joined, a), b)
        push!(get!(() -> Int32[], joined, b), a)
    end
    return_only(b) = _maps_returns(tp, :bus, b, "terminal_names", bus_nodes(t, b), b)
    queue = Int32[b for b in keys(joined) if !isnan(levels[b])]
    for a in queue, b in joined[a]      # grows while it is read
        (b in reached || !isnan(levels[b]) || !return_only(b)) && continue
        push!(reached, b); push!(queue, b)
    end
    reached
end

# The levels within `tol` of each other: `(centroids, group of each bus or 0)`.
function _cluster_voltage_levels(levels::Vector{Float64}; tol::Float64=0.05)
    # Sort buses by voltage so clustering is deterministic, then group
    # sequentially using a running-mean centroid per cluster.
    group = zeros(Int32, length(levels)); centroids = Float64[]; members = 0
    for b in sort!(findall(!isnan, levels); by=b -> levels[b])
        v = levels[b]
        if !isempty(centroids) && abs(v - centroids[end]) / max(centroids[end], 1.0) <= tol
            members += 1
            centroids[end] += (v - centroids[end]) / members
        else
            push!(centroids, v); members = 1
        end
        group[b] = length(centroids)
    end
    return centroids, group
end

# Voltage bands, applied to the per-conductor (phase-to-neutral) nominal voltage.
# Each band includes its lower edge: LV < 1 kV ≤ MV < 35 kV ≤ HV < 100 kV ≤ EHV.
# Every pass that sorts a voltage into LV/MV/HV/EHV goes through this helper, so
# a bus at exactly an edge lands in the same band everywhere.
const _VOLTAGE_BAND_EDGES_V = (MV = 1_000.0, HV = 35_000.0, EHV = 100_000.0)

function _voltage_band(v::Real)::String
    v >= _VOLTAGE_BAND_EDGES_V.EHV && return "EHV"
    v >= _VOLTAGE_BAND_EDGES_V.HV && return "HV"
    v >= _VOLTAGE_BAND_EDGES_V.MV && return "MV"
    "LV"
end

function _voltage_level_label(v_volts::Float64)::String
    kv = v_volts / 1000.0
    band = _voltage_band(v_volts)
    band == "LV" ? "LV_$(round(Int, v_volts))V" :
    band == "MV" ? "MV_$(round(kv, digits=1))kV" :
                   "$(band)_$(round(Int, kv))kV"
end

function _transformer_transitions(net::Dict{String,Any},
                                   assigned::Dict{String,Float64}; phase_order=Dict())
    transitions = Dict{String,Any}[]
    xfmr = get(net, "transformer", Dict())
    for subtype in TRANSFORMER_SUBTYPES
        subtype in WINDING_LIST_SUBTYPES && continue   # n_winding below
        sub = get(xfmr, subtype, nothing)
        sub isa Dict || continue
        for (id, t) in sort!(collect(sub); by=first)
            f = get(t, "bus_from", nothing)
            b = get(t, "bus_to",   nothing)
            vf = get(assigned, f, nothing)
            vt = get(assigned, b, nothing)
            relation = transformer_phase_relation(net,subtype,t;phase_order)
            push!(transitions, Dict{String,Any}(
                "id"           => id,
                "subtype"      => subtype,
                "vector_group" => relation["display_label"],
                "phase_relation" => relation,
                "bus_from"     => f,
                "bus_to"       => b,
                "v_from"       => vf,
                "v_to"         => vt,
                "level_from"   => vf !== nothing ? _voltage_level_label(vf) : "unknown",
                "level_to"     => vt !== nothing ? _voltage_level_label(vt) : "unknown"
            ))
        end
    end

    # n-winding: one transition row per winding 1 → winding j boundary.
    for (id, t) in sort!(collect(get(xfmr, "n_winding", Dict())); by=first)
        ws = _nw_windings(t)
        isempty(ws) && continue
        f  = ws[1].bus
        vf = get(assigned, f, nothing)
        for j in 2:length(ws)
            b  = ws[j].bus
            vt = get(assigned, b, nothing)
            relation = transformer_phase_relation(net,"n_winding",t;phase_order,to_winding=j)
            push!(transitions, Dict{String,Any}(
                "id"           => "$(id) (w1→w$j)",
                "subtype"      => "n_winding",
                "vector_group" => relation["display_label"],
                "phase_relation" => relation,
                "bus_from"     => f,
                "bus_to"       => b,
                "v_from"       => vf,
                "v_to"         => vt,
                "level_from"   => vf !== nothing ? _voltage_level_label(vf) : "unknown",
                "level_to"     => vt !== nothing ? _voltage_level_label(vt) : "unknown"
            ))
        end
    end
    transitions
end

function _check_level_crossing_lines(tp::_Topology, numbers::_Numbers, levels, findings::Vector{Finding})
    line = tp.t.line
    for (i, id) in enumerate(line.id)
        a = _bus_number!(numbers, :line, i, "bus_from", line.bus_from[i])
        b = _bus_number!(numbers, :line, i, "bus_to", line.bus_to[i])
        a != 0 && b != 0 && max(a, b) <= length(levels) || continue
        vf, vt = levels[a], levels[b]
        (isnan(vf) || isnan(vt)) && continue
        # A neutral bond between buses of different levels is not a crossing.
        if abs(vf - vt) / max(vf, 1.0) > 0.05 && !_neutral_only_row(tp, :line, line, i)
            push!(findings, Finding(ERROR, "E.VOLT.LINE_CROSSING",
                :voltage_levels, :line, id,
                "Line '$id' connects buses at different voltage levels " *
                "($(round(vf/1000,digits=2)) kV ↔ $(round(vt/1000,digits=2)) kV). " *
                "Only transformers should cross voltage levels.",
                Dict{String,Any}("line" => id, "v_from" => vf, "v_to" => vt)))
        end
    end
end

# A high-leg power unit is left out of level propagation (the center-tapped
# unit fixes the scalar bus nominal), but its own ratio is still checked: its
# secondary closes the delta across the bank's line-to-line voltage, which is
# twice the leg level the lighting unit establishes.
function _check_high_leg_ratio(roles, id, t, assigned, findings, bank)
    # Whether this is a bank at all is not established: nothing to check it against.
    bank.status == "undetermined" && return
    leg = get(assigned, get(t, "bus_to", nothing), nothing)
    vt_ref = get(t, "v_nom_to", nothing)
    if bank.amplitude_ratio !== nothing
        # Traced primary phasors and declared turns ratios give the secondary
        # amplitude this unit actually produces, against the bank's
        # line-to-line voltage (twice the leg voltage of the lighting unit).
        # A free tap that can both close and miss the delta is not a
        # contradiction in the data: nothing to report.
        bank.status == "unverified" && return
        abs(bank.amplitude_ratio - 1) > 0.1 || return
        push!(findings, Finding(WARNING, "W.VOLT.XFMR_RATIO",
            :voltage_levels, :transformer, id,
            "Transformer '$id' is connected as the power unit of a high-leg delta bank, but its " *
            "secondary voltage is $(round(100 * bank.amplitude_ratio, digits=1)) % of the bank's " *
            "line-to-line voltage (twice the leg voltage set by center-tapped unit " *
            "'$(bank.lighting)'): the delta does not close. " *
            (iszero(bank.amplitude_ratio) ?
                "Both primary terminals are fed from the same source conductor, so there is no " *
                "voltage across the winding. Check its primary terminal map." :
                "Check its voltage ratings and the magnitude of the phase it is fed from."),
            Dict{String,Any}("id" => id, "basis" => "high_leg_line_to_line",
                "secondary_amplitude_ratio" => bank.amplitude_ratio,
                "secondary_amplitude_range" => bank.amplitude_range === nothing ? nothing : collect(bank.amplitude_range),
                "lighting_unit" => bank.lighting,
                "leg_level_v" => leg, "bank_line_to_line_v" => leg isa Real ? 2 * leg : nothing,
                "v_nom_to" => vt_ref isa Real ? Float64(vt_ref) : nothing, "status" => bank.status)))
        return
    end
    # Phasors not established: fall back to the nominal levels of the two buses.
    f = get(t, "bus_from", nothing)
    vf_bus = get(assigned, f, nothing)
    vf_ref = get(t, "v_nom_from", nothing)
    all(v -> v isa Real && isfinite(v) && v > 0, (vf_bus, leg, vf_ref, vt_ref)) || return
    # Phase-to-phase primary: both terminals are phases under the resolved roles.
    tf = get(t, "terminal_map_from", nothing)
    is_return(x) = _is_return_label(roles, x)
    primary_ll = tf isa AbstractVector && length(tf) == 2 && all(x -> x isa AbstractString, tf) &&
        !any(is_return, tf) ? sqrt(3.0) : 1.0
    expected = Float64(vt_ref) / (Float64(vf_ref) / primary_ll)   # secondary L-L per primary per-conductor volt
    actual = 2 * leg / vf_bus
    abs(expected - actual) / max(expected, 1e-6) > 0.1 || return
    push!(findings, Finding(WARNING, "W.VOLT.XFMR_RATIO",
        :voltage_levels, :transformer, id,
        "Transformer '$id' is the power unit of a high-leg delta bank, but its turns ratio " *
        "$(round(expected, digits=4)) is inconsistent with the bank's line-to-line voltage " *
        "(twice the $(round(leg, digits=1)) V leg level set by the center-tapped unit: " *
        "ratio $(round(actual, digits=4))).",
        Dict{String,Any}("id" => id, "turns_ratio" => expected, "bus_ratio" => actual,
            "basis" => "high_leg_line_to_line", "leg_level_v" => leg,
            "bank_line_to_line_v" => 2 * leg, "v_nom_to" => Float64(vt_ref), "status" => bank.status)))
end

function _check_transformer_ratio_consistency(net::Dict{String,Any},
                                               assigned::Dict{String,Float64},
                                               findings::Vector{Finding};
                                               banks=_high_leg_banks(net))
    xfmr = get(net, "transformer", Dict())
    roles = _index_roles(net)
    high_leg = _high_leg_power_units(banks)
    bank_of = Dict(b.id => b for b in banks)
    for subtype in TRANSFORMER_SUBTYPES
        sub = get(xfmr, subtype, nothing)
        sub isa Dict || continue
        for (id, t) in sort!(collect(sub); by=first)
            if (subtype, string(id)) in high_leg
                _check_high_leg_ratio(roles, string(id), t, assigned, findings, bank_of[string(id)])
                continue
            end
            f = get(t, "bus_from", nothing); b = get(t, "bus_to", nothing)
            vf_bus = get(assigned, f, nothing)
            vt_bus = get(assigned, b, nothing)
            vf_ref = get(t, "v_nom_from", nothing)
            vt_ref = get(t, "v_nom_to",   nothing)
            (vf_bus === nothing || vt_bus === nothing) && continue
            (vf_ref === nothing || vt_ref === nothing) && continue
            expected_ratio = Float64(vt_ref) / Float64(vf_ref)
            # Apply the same phase-to-phase √3 correction the nominal-voltage
            # propagation uses, so a SWER (phase-to-phase-tapped 1-phase)
            # transformer's raw line-to-line v_nom is not compared against the
            # phase-to-ground bus ratio — that mismatch was a false XFMR_RATIO.
            if subtype in ("single_phase", "center_tap")
                bf = _winding_phase_to_phase(net, t, "terminal_map_from"; roles) ? sqrt(3.0) : 1.0
                bt = _winding_phase_to_phase(net, t, "terminal_map_to"; roles) ? sqrt(3.0) : 1.0
                expected_ratio *= bf / bt
            end
            actual_ratio   = vt_bus / vf_bus
            if abs(expected_ratio - actual_ratio) / max(expected_ratio, 1e-6) > 0.1
                push!(findings, Finding(WARNING, "W.VOLT.XFMR_RATIO",
                    :voltage_levels, :transformer, id,
                    "Transformer '$id' turns ratio $(round(expected_ratio, digits=3)) " *
                    "inconsistent with adjacent bus voltage ratio " *
                    "$(round(actual_ratio, digits=3)).",
                    Dict{String,Any}("id" => id,
                                     "turns_ratio"    => expected_ratio,
                                     "bus_ratio"      => actual_ratio)))
            end
        end
    end
end

"""
    _assign_nominal_voltages(net) -> Dict{String,Float64}

BFS from the nominal voltage of every source to assign a phase-to-neutral nominal
voltage (V) to every reachable bus. Transformer edges apply the v_nom_to/v_nom_from ratio.
Used by `diagnose_infeasibility` to derive per-unit voltage thresholds for buses
that have no explicit v_min/v_max.
"""
_assign_nominal_voltages(net::Dict{String,Any})::Dict{String,Float64} =
    _propagate_voltages(net, _source_bus_nominals(_source_nominals(net)))

# As `_assign_nominal_voltages`, from the largest set-point magnitude of each
# source. A solver start wants the operating point, and it must not depend on the
# units of `net`, which the evidence for a nominal does.
function _assign_setpoint_voltages(net::Dict{String,Any})::Dict{String,Float64}
    assigned = Dict{String,Float64}()
    for (_, vs) in get(net, "voltage_source", Dict())
        bus, magnitudes = get(vs, "bus", nothing), get(vs, "v_magnitude", nothing)
        bus isa AbstractString && magnitudes !== nothing && !isempty(magnitudes) || continue
        v = maximum(Float64.(magnitudes))
        assigned[bus] = max(v, get(assigned, bus, v))
    end
    _propagate_voltages(net, assigned)
end

# Voltages of all buses reached from those in `assigned`, and these.
function _propagate_voltages(net, assigned)
    graph = _VoltageGraph(_topology(net), net)
    _named_levels(graph, _propagate(Returns(nothing), graph, assigned))
end

# The voltage levels for a pass that needs them as input. Computed once per
# analysis run; read-only for callers.
_voltage_levels(net) =
    _memoized(() -> voltage_level_analysis(net, Finding[]), :voltage_levels, net)
