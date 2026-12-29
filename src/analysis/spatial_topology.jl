# Package-local review candidates, not electrical-equivalence or repair claims.
_spatial_pair(a, b) = isless(b, a) ? (b, a) : (a, b)
_spatial_candidate_check(scope) = Dict{String,Any}(
    "status" => "assessed", "reason" => "completed", "scope" => scope,
    "counts_complete" => true, "n_candidates" => 0, "n_candidates_observed" => 0,
    "witnesses" => Dict{String,Any}[])
function _spatial_candidate!(check, code, evidence, limit)
    check["n_candidates_observed"] += 1
    check["counts_complete"] && (check["n_candidates"] = check["n_candidates_observed"])
    if length(check["witnesses"]) < limit || _spatial_review_room(check)
        row = merge(Dict{String,Any}("code" => code), evidence)
        length(check["witnesses"]) < limit && push!(check["witnesses"], row)
        _spatial_review_room(check) && push!(check["_review_candidates"], row)
    end
end
function _spatial_incomplete!(check, reason; status="indeterminate")
    merge!(check, Dict("status" => status, "reason" => reason,
        "counts_complete" => false, "n_candidates" => nothing))
end

# The bus graph that the candidate checks walk. Buses are rows of the bus table and
# branches are numbered in the order lines, switches, transformers, each sorted by id.
# What a candidate says about a branch or a bus is built from the records on request
# (`_branch_evidence`, `_bus_context`), because few of them are ever reported.
struct _SpatialGraph
    net::Dict{String,Any}
    t::NetworkTables
    levels::Dict
    limit::Int                          # of the incident branches that a bus lists
    bus_of::Dict{String,Int32}
    branches::Vector{@NamedTuple{kind::Symbol, row::Int32}}
    transformers::Vector{Dict{String,Any}}      # their evidence; `row` counts them
    ends::Ragged{Int32}                 # the different buses of each branch, in port order
    incidence::Ragged{Int32}            # the branches at each bus, in order
    certain::Vector{Int32}              # first bus of the component over closed switches
    possible::Vector{Int32}             # the same with switches of unknown state closed
    attachments::Vector{Pair{String,Vector{Int32}}}     # devices of each kind per bus
    n_invalid::Int                      # branches without two declared buses
end

function _SpatialGraph(net, levels, limit)
    t = _topology_tables(net)
    bus_of = _row_numbers(t.bus.id)
    branches = @NamedTuple{kind::Symbol, row::Int32}[]
    ends = Ragged{Int32}()
    certain = collect(Int32, eachindex(t.bus.id)); possible = copy(certain)
    n_invalid = 0
    function add!(kind, row, buses, state)
        if length(buses) < 2 || 0 in buses
            n_invalid += 1
            return false
        end
        push!(branches, (; kind, row=Int32(row)))
        append!(ends.val, buses); _close_row!(ends)
        for b in Iterators.drop(buses, 1)
            state === false && _join!(certain, buses[1], b)
            state !== true && _join!(possible, buses[1], b)
        end
        return true
    end
    # `state` is that of `open_switch`; an unknown one is `nothing`.
    for (kind, table) in ((:line, t.line), (:switch, t.switch)), i in eachindex(table.id)
        from, to = table.bus_from[i], table.bus_to[i]
        add!(kind, i, from == to ? (from,) : (from, to), kind === :line ? false : t.switch.open_switch[i])
    end
    transformers = Dict{String,Any}[]
    for record in _transformer_records(net)
        ports = _transformer_ports(record.component, record.subtype)
        number(bus) = bus isa AbstractString ? get(bus_of, bus, Int32(0)) : Int32(0)
        buses = Int32[number(b) for b in unique([p["bus"] for p in ports])]
        add!(:transformer, length(transformers) + 1, buses, false) || continue
        push!(transformers, _branch_record("transformer:$(record.subtype)", record.id, record.component, ports))
    end
    attachments = [String(kind) => zeros(Int32, length(t.bus.id)) for kind in _DEVICE_KINDS]
    for (kind, counts) in attachments, b in getfield(t, Symbol(kind)).bus
        b == 0 || (counts[b] += 1)
    end
    roots(parent) = Int32[_place_root(parent, b) for b in eachindex(parent)]
    return _SpatialGraph(net, t, levels, limit, bus_of, branches, transformers, ends,
        _incidence(ends, length(t.bus.id)), roots(certain), roots(possible), attachments, n_invalid)
end

# The rows of `lists` that hold each of the numbers `1:n`, in order.
function _incidence(lists::Ragged{Int32}, n)
    ptr = zeros(Int32, n + 1); ptr[1] = 1
    foreach(b -> ptr[b+1] += 1, lists.val)
    cumsum!(ptr, ptr)
    rows = zeros(Int32, length(lists.val)); next = copy(ptr)
    for i in eachindex(lists), b in lists[i]
        rows[next[b]] = i
        next[b] += 1
    end
    return Ragged{Int32}(ptr, rows)
end

function _transformer_ports(object, subtype)
    object isa AbstractDict || return Dict{String,Any}[]
    buses = _spatial_transformer_buses(object, subtype)
    if subtype in WINDING_LIST_SUBTYPES
        windings = get(object, "windings", [])
        return [Dict{String,Any}("bus" => buses[i], "winding" => i,
                "terminal_map" => w isa AbstractDict ? get(w, "terminal_map", nothing) : nothing)
            for (i, w) in enumerate(windings isa AbstractVector ? windings : [])]
    end
    return [Dict{String,Any}("bus" => bus, "terminal_map" => get(object, "terminal_map_$s", nothing))
        for (bus, s) in zip(buses, ("from", "to"))]
end

function _branch_record(kind, id, object, ports)
    state = kind == "switch" ? get(object, "open_switch", nothing) : nothing
    Dict{String,Any}("kind" => kind, "component_id" => id, "ports" => ports,
        "open_switch" => state isa Bool ? state : nothing, "linecode" => get(object, "linecode", nothing))
end

function _branch_evidence(graph::_SpatialGraph, k)
    (; kind, row) = graph.branches[k]
    kind === :transformer && return graph.transformers[row]
    id = getfield(graph.t, kind).id[row]
    object = graph.net[String(kind)][id]
    ports = [Dict{String,Any}("bus" => object["bus_$s"], "terminal_map" => get(object, "terminal_map_$s", nothing))
             for s in ("from", "to")]
    return _branch_record(String(kind), id, object, ports)
end

_bus_context(graph::_SpatialGraph, id::AbstractString) = _bus_context(graph, graph.bus_of[id])
function _bus_context(graph::_SpatialGraph, b::Integer)
    ids = graph.t.bus.id
    record = graph.net["bus"][ids[b]]
    incident = graph.incidence[b]
    Dict{String,Any}("bus_id" => ids[b], "voltage_tier" => get(graph.levels, ids[b], "unassigned"),
        "terminal_names" => record isa AbstractDict ? get(record, "terminal_names", nothing) : nothing,
        "certain_component" => ids[graph.certain[b]], "possible_component" => ids[graph.possible[b]],
        "n_incident_branches" => length(incident),
        "attachments" => Dict{String,Int}(kind => counts[b] for (kind, counts) in graph.attachments if counts[b] > 0),
        "incident_branches" => [_branch_evidence(graph, k) for k in Iterators.take(incident, graph.limit)],
        "incident_branches_truncated" => length(incident) > graph.limit)
end

function _spatial_nearby_callback(check, graph::_SpatialGraph, coordinates, levels, budget, limit)
    checked = Ref(0); exhausted = Ref(false)
    check["component_relation_counts_observed"] = Dict{String,Int}()
    check["voltage_tier_relation_counts_observed"] = Dict{String,Int}()
    check["n_endpoint_like_pairs_observed"] = 0
    function observe(as, bs, distance)
        exhausted[] && return
        for (i, a) in enumerate(as), (j, b) in enumerate(bs)
            as === bs && j <= i && continue
            if checked[] >= budget
                exhausted[] = true
                return
            end
            checked[] += 1
            # Direct declarations explain co-location (including open switches).
            bus_a, bus_b = graph.bus_of[a], graph.bus_of[b]
            isdisjoint(graph.incidence[bus_a], graph.incidence[bus_b]) || continue
            connection = graph.certain[bus_a] == graph.certain[bus_b] ? "same_bus_component" :
                graph.possible[bus_a] == graph.possible[bus_b] ? "unknown_switch_state" :
                graph.n_invalid > 0 ? "indeterminate_graph" : "separate_bus_components"
            ta, tb = get(levels, a, "unassigned"), get(levels, b, "unassigned")
            tiers = "unassigned" in (ta, tb) ? "unknown" : ta == tb ? "same" : "different"
            endpoint_like = min(length(graph.incidence[bus_a]), length(graph.incidence[bus_b])) <= 1
            check["n_endpoint_like_pairs_observed"] += endpoint_like
            for (key, label) in (("component_relation_counts_observed", connection), ("voltage_tier_relation_counts_observed", tiers))
                counts = check[key]
                counts[label] = get(counts, label, 0) + 1
            end
            if length(check["witnesses"]) >= limit && !_spatial_review_room(check)
                check["n_candidates_observed"] += 1
                check["counts_complete"] && (check["n_candidates"] = check["n_candidates_observed"])
                continue
            end
            evidence = Dict{String,Any}("buses" => [_bus_context(graph, bus_a), _bus_context(graph, bus_b)],
                "distance_m" => distance, "component_relation" => connection,
                "voltage_tier_relation" => tiers,
                "endpoint_like" => endpoint_like,
                "coordinate_evidence" => [coordinates.evidence[a], coordinates.evidence[b]])
            _spatial_candidate!(check, "S.NEARBY_WITHOUT_DIRECT_BRANCH", evidence, limit)
        end
    end
    (observe=observe, checked=checked, exhausted=exhausted)
end

function _spatial_series_candidates!(check, graph::_SpatialGraph, coordinates, frame, budget, hops, tolerance, limit;
                                     fraction::Float64=_SPATIAL_DEFAULT_THRESHOLDS.length_tolerance_fraction)
    checked = 0; eligible = 0; missing = 0
    ids = graph.t.bus.id
    is_line(k) = graph.branches[k].kind === :line
    other_end(k, bus) = (ends = graph.ends[k]; ends[1] == bus ? ends[2] : ends[1])
    check["n_eligible_direct_lines"] = 0
    check["n_lines_with_unavailable_distance"] = 0
    for direct in eachindex(graph.branches)
        is_line(direct) || continue
        a, b = graph.ends[direct]
        if !all(bus -> haskey(coordinates.points, ids[bus]), (a, b))
            missing += 1
            check["n_lines_with_unavailable_distance"] = missing
            continue
        end
        chord = _coordinate_distance(coordinates.points[ids[a]], coordinates.points[ids[b]], frame.kind)
        if chord === nothing
            missing += 1
            check["n_lines_with_unavailable_distance"] = missing
            continue
        end
        chord == 0 && continue
        eligible += 1
        check["n_eligible_direct_lines"] = eligible
        for edge in graph.incidence[a]
            is_line(edge) && edge != direct || continue
            current = other_end(edge, a)
            path = [a, current]; edges = [edge]
            while true
                if checked >= budget
                    check["path_steps_checked"] = checked
                    _spatial_incomplete!(check, "path_budget_exhausted")
                    return
                end
                checked += 1
                current == b && break
                length(edges) >= hops && break
                incident = graph.incidence[current]
                length(incident) == 2 || break
                next_edge = incident[1] == last(edges) ? incident[2] : incident[1]
                is_line(next_edge) || break
                following = other_end(next_edge, current)
                (next_edge == direct || following in path) && break
                push!(edges, next_edge); push!(path, following)
                current = following
            end
            (current == b && length(edges) >= 2) || continue
            all(bus -> haskey(coordinates.points, ids[bus]), path) || continue
            distances = [_coordinate_distance(coordinates.points[ids[path[i-1]]], coordinates.points[ids[path[i]]], frame.kind)
                         for i in 2:length(path)]
            any(isnothing, distances) && continue
            path_length = sum(distances)
            isfinite(path_length) && path_length <= chord + max(tolerance, fraction * chord) || continue
            _spatial_candidate!(check, "S.DIRECT_ALONGSIDE_SERIES_PATH", Dict{String,Any}(
                "direct_branch" => _branch_evidence(graph, direct),
                "series_branches" => [_branch_evidence(graph, k) for k in edges],
                "path_buses" => [_bus_context(graph, bus) for bus in path],
                "endpoint_distance_m" => chord, "path_chord_sum_m" => path_length,
                "detour_ratio" => path_length / chord,
                "geometry_basis" => "bus_endpoint_chords_only"), limit)
        end
    end
    check["path_steps_checked"] = checked
    eligible == 0 && missing > 0 && _spatial_incomplete!(check, "no_comparable_line_endpoints")
end

function _spatial_branch_spans!(check, graph::_SpatialGraph, coordinates, frame, threshold, budget, limit)
    checked = 0; missing = 0; assessed = 0
    check["n_assessed_components"] = 0
    check["n_components_with_unavailable_distance"] = 0
    for k in eachindex(graph.branches)
        bs = [graph.t.bus.id[b] for b in graph.ends[k]]
        if !all(b -> haskey(coordinates.points, b), bs)
            missing += 1
            check["n_components_with_unavailable_distance"] = missing
            continue
        end
        longest = 0.0; pair = nothing; unavailable = false
        for i in eachindex(bs), j in 1:i-1
            if checked >= budget
                check["distance_pairs_checked"] = checked
                _spatial_incomplete!(check, "span_budget_exhausted")
                return
            end
            checked += 1
            d = _coordinate_distance(coordinates.points[bs[i]], coordinates.points[bs[j]], frame.kind)
            d === nothing && (unavailable = true; continue)
            if d > longest
                longest = d; pair = [bs[j], bs[i]]
            end
        end
        if unavailable
            missing += 1
            continue
        end
        assessed += 1
        check["n_assessed_components"] = assessed
        longest > threshold || continue
        _spatial_candidate!(check, "S.LONG_BRANCH_SPAN", Dict{String,Any}(
            "branch" => _branch_evidence(graph, k), "farthest_buses" => pair, "span_m" => longest,
            "threshold_m" => threshold), limit)
    end
    check["distance_pairs_checked"] = checked
    check["n_components_with_unavailable_distance"] = missing
    assessed == 0 && missing > 0 && _spatial_incomplete!(check, "no_comparable_branch_coordinates")
end

function _spatial_discrepancies(net, coordinates, frame, levels, config)
    options = get(config, "spatial", Dict())
    options_valid = options isa AbstractDict
    options = options_valid ? options : Dict()
    enabled = get(options, "discrepancy_enabled", true)
    budget = get(options, "max_topology_pairs", 100_000)
    limit = get(options, "witness_limit", 20)
    hops = get(options, "max_series_hops", 8)
    tolerance = _spatial_length(get(options, "route_endpoint_tolerance_m", 5.0))
    span = _spatial_length(get(options, "long_span_threshold_m", 10_000.0))
    validint(x) = x isa Integer && !(x isa Bool) && 1 <= x <= typemax(Int)
    valid = options_valid && enabled isa Bool && validint(budget) && validint(limit) && validint(hops) &&
        2 <= hops <= 64 && tolerance !== nothing && tolerance > 0 && span !== nothing && span > 0
    checks = Dict{String,Any}(
        "nearby_topology" => _spatial_candidate_check("Metric-eligible bus pairs within the proximity radius, including zero distance, without any direct branch declaration."),
        "series_paths" => _spatial_candidate_check("Line-only paths of 2 to max_series_hops edges with degree-two interiors and endpoint-chord detour at most max(configured route endpoint tolerance, spatial.length_tolerance_fraction of the chord)."),
        "branch_spans" => _spatial_candidate_check("All-port metric spans of lines, switches and supported transformer types above the configured absolute threshold."),
        "route_endpoints" => _spatial_candidate_check("Valid WGS84 route endpoints compared with metric-eligible WGS84 buses, orientation independent; nearby alternatives are unassigned candidates."),
        "route_overlaps" => _spatial_candidate_check("Exactly equal nonzero WGS84 vertex-to-vertex segments, allowing reversal; partial collinear overlap and crossings are unassessed."),
        "source_intervals" => _spatial_candidate_check("Exact repeated string IDs in meta.source_interval or meta.backbone_extension.source_interval, grouped separately by namespace."),
        "route_defects" => _spatial_candidate_check("Malformed route geometry, zero or retraced WGS84 segments, and segment lengths above the configured span threshold."))
    report = Dict{String,Any}("checks" => checks,
        "caution" => "Candidates describe geometry and declared bus-level topology, not conductor continuity, duplicate circuits, intended connections or safe repairs. Open switches and transformer isolation may be intentional.",
        "unassessed" => ["electrical_equivalence", "automatic_repair", "tolerant_partial_route_overlap", "arbitrary_route_crossings"])
    review_options = _spatial_review_options(config)
    for check in values(checks)
        check["_review_candidates"] = Dict{String,Any}[]
        check["_review_limit"] = review_options.valid && review_options.enabled ? review_options.limit : 0
    end
    if !valid || !enabled
        for check in values(checks)
            _spatial_incomplete!(check, valid ? "disabled" : "invalid_configuration";
                status=valid ? "inapplicable" : "indeterminate")
        end
        return (proximity=_spatial_proximity(net, coordinates, frame, levels, config), report=report)
    end
    graph = _SpatialGraph(net, levels, limit)
    report["n_invalid_branch_declarations"] = graph.n_invalid
    report["max_topology_pairs"] = budget
    report["max_series_hops"] = hops
    report["route_endpoint_tolerance_m"] = tolerance
    report["long_span_threshold_m"] = span
    callback = _spatial_nearby_callback(checks["nearby_topology"], graph, coordinates, levels, budget, limit)
    proximity = _spatial_proximity(net, coordinates, frame, levels, config; observe=callback.observe)
    nearby = checks["nearby_topology"]
    nearby["bus_pairs_checked"] = callback.checked[]
    nearby["radius_m"] = proximity["radius_m"]
    if callback.exhausted[] || !proximity["counts_complete"]
        _spatial_incomplete!(nearby, callback.exhausted[] ? "bus_pair_budget_exhausted" : proximity["reason"];
            status=proximity["status"] == "inapplicable" ? "inapplicable" : "indeterminate")
    end
    if isempty(coordinates.points)
        for key in ("series_paths", "branch_spans")
            _spatial_incomplete!(checks[key], "no_eligible_coordinates";
                status=frame.status == "declared_other" ? "inapplicable" : "indeterminate")
        end
    else
        # The detour fraction is the line-length tolerance fraction (invalid
        # spatial thresholds normally stop the pass earlier; fall back if not).
        th, bad = _spatial_thresholds(config)
        fraction = isempty(bad) ? th.length_tolerance_fraction :
            _SPATIAL_DEFAULT_THRESHOLDS.length_tolerance_fraction
        _spatial_series_candidates!(checks["series_paths"], graph, coordinates, frame, budget, hops, tolerance, limit;
            fraction=fraction)
        _spatial_branch_spans!(checks["branch_spans"], graph, coordinates, frame, span, budget, limit)
    end
    _spatial_route_candidates!(checks, net, graph, coordinates, frame, budget, tolerance, span, limit)
    (proximity=proximity, report=report)
end
