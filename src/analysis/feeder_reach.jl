# Bus-graph distances over declared lengths. Ports do not establish energization.
const _REACH_VOLTAGE_RTOL = 0.05
const _REACH_CYCLE_RTOL = 1e-9
_reach_close(a, b) = abs(a - b) <= _REACH_VOLTAGE_RTOL * max(abs(a), abs(b))

function _reach_graph(net, zones)
    zi = Dict(b => i for (i, z) in enumerate(zones) for b in z)
    adj = Dict(b => Tuple{String,Float64,String}[] for b in keys(zi))
    issues = [String[] for _ in zones]; regularized = [String[] for _ in zones]
    impedance_basis = [Dict(k => 0 for k in ("length_scaled", "absolute_section", "unresolved", "inline_overrides_linecode"))
        for _ in zones]
    linecodes = get(net, "linecode", Dict())
    function edge(a, b, w, id)
        if !haskey(zi, a) || !haskey(zi, b)
            for x in (a, b)
                haskey(zi, x) && push!(issues[zi[x]], "$id:invalid_endpoints")
            end
            return
        end
        push!(adj[a], (b, w, id)); push!(adj[b], (a, w, id))
    end
    for (id, l) in get(net, "line", Dict())
        l isa AbstractDict || continue
        a = get(l, "bus_from", nothing); b = get(l, "bus_to", nothing)
        touched = unique([zi[x] for x in (a, b) if haskey(zi, x)])
        w = get(l, "length", nothing)
        if !_profile_nonnegative(w) || !haskey(zi, a) || !haskey(zi, b)
            for i in touched; push!(issues[i], "line:$id"); end
            continue
        end
        # Declaration source only; this does not validate the electrical matrix.
        # Same precedence as the model: inline absolute matrices win over a linecode.
        inline = _line_has_inline_z(l)
        lc = get(l, "linecode", nothing)
        basis = inline ? "absolute_section" :
            lc isa AbstractString && linecodes isa AbstractDict &&
                get(linecodes, lc, nothing) isa AbstractDict ? "length_scaled" : "unresolved"
        for i in touched
            impedance_basis[i][basis] += 1
            inline && haskey(l, "linecode") && (impedance_basis[i]["inline_overrides_linecode"] += 1)
        end
        meta = get(l, "meta", Dict()); meta isa AbstractDict || (meta = Dict())
        flag = get(meta, "electrical_length_regularized", false)
        for i in touched
            flag === true && push!(regularized[i], string(id))
            flag isa Bool || push!(issues[i], "line:$id:invalid_regularization_flag")
        end
        edge(a, b, Float64(w), "line:$id")
    end
    for (id, sw) in get(net, "switch", Dict())
        sw isa AbstractDict || continue
        a = get(sw, "bus_from", nothing); b = get(sw, "bus_to", nothing)
        state = get(sw, "open_switch", false)
        if !(state isa Bool)
            for x in (a, b); haskey(zi, x) && push!(issues[zi[x]], "switch:$id:invalid_state"); end
        elseif !state
            edge(a, b, 0.0, "switch:$id")
        end
    end
    for subtype in GALVANIC_CONTINUOUS_SUBTYPES
        for (id, xf) in get(get(net, "transformer", Dict()), subtype, Dict())
            edge(get(xf, "bus_from", nothing), get(xf, "bus_to", nothing), 0.0, "transformer:$subtype:$id")
        end
    end
    for es in values(adj); sort!(es); end
    (zi=zi, adj=adj, issues=sort!.(unique!.(issues)), regularized=sort!.(regularized), impedance_basis=impedance_basis)
end

# A binary heap retains the physical edge inventory without a SimpleGraph collapse.
function _reach_push!(heap, item)
    push!(heap, item); i = length(heap)
    while i > 1
        p = i ÷ 2
        heap[p] <= item && break
        heap[i] = heap[p]; i = p
    end
    heap[i] = item
end
function _reach_pop!(heap)
    item = first(heap); last = pop!(heap)
    if !isempty(heap)
        i = 1
        while 2i <= length(heap)
            j = 2i
            j < length(heap) && heap[j+1] < heap[j] && (j += 1)
            last <= heap[j] && break
            heap[i] = heap[j]; i = j
        end
        heap[i] = last
    end
    item
end
function _reach_distances(adj, zone, starts)
    dist = Dict{String,Float64}(); parent = Dict{String,Tuple{String,String}}()
    heap = Tuple{Float64,String}[]
    for b in sort!(unique(starts))
        dist[b] = 0.0; _reach_push!(heap, (0.0, b))
    end
    while !isempty(heap)
        d, b = _reach_pop!(heap)
        d == dist[b] || continue
        for (next, w, id) in adj[b]
            next in zone || continue
            nd = d + w
            if isfinite(nd) && nd < get(dist, next, Inf)
                dist[next] = nd; parent[next] = (b, id)
                _reach_push!(heap, (nd, next))
            end
        end
    end
    (dist=dist, parent=parent)
end
function _reach_path(tree, bus; limit=20)
    edges = String[]; at = bus; n = 0
    while haskey(tree.parent, at)
        at, id = tree.parent[at]; n += 1
        length(edges) < limit && push!(edges, id)
    end
    Dict{String,Any}("boundary_bus" => at, "farthest_bus" => bus,
        "branch_ids_from_farthest" => edges, "n_path_edges" => n, "path_truncated" => n > limit)
end

# Per-conductor (phase-to-reference) base of a single-phase or center-tap
# winding, the basis of bus nominals; `nothing` for any other terminal pattern.
# A phase-to-neutral winding's v_nom is that base. A phase-to-phase winding (two
# phases, no neutral, e.g. a SWER isolating unit across two MV phases) is
# line-to-line, √3 above it, the convention of the nominal-voltage propagation
# in voltage_levels.jl. A center-tap secondary [leg 1, center tap, leg 2]
# declares the per-leg voltage, which is the leg-to-center-tap base.
function _reach_single_phase_base(tm, v, roles, split)
    tm isa AbstractVector || return nothing
    isphase(t) = t in roles.phase; isneutral(t) = t in roles.neutral
    if split
        length(tm) == 3 && isphase(tm[1]) && isphase(tm[3]) && tm[1] != tm[3] && isneutral(tm[2]) || return nothing
        return v
    end
    length(tm) == 2 || return nothing
    count(isphase, tm) == 1 && count(isneutral, tm) == 1 && return v
    all(isphase, tm) && tm[1] != tm[2] && return v / sqrt(3.0)
    nothing
end

# Only explicit, mapped two-port nominal relations qualify the initial screen.
# Other ports remain visible, without interpreting winding 1 as a supply side.
function _reach_boundaries(net, zones, zi)
    ports = [Dict{String,Any}[] for _ in zones]
    links = [Tuple{Int,Float64}[] for _ in zones]
    roots = [Float64[] for _ in zones]
    uncertain = falses(length(zones))
    roles = try
        _terminal_roles(net)
    catch err
        err isa ArgumentError || rethrow()
        nothing
    end
    roles_valid = roles !== nothing && isempty(intersect(roles.phase, roles.neutral)) &&
        isempty(intersect(union(roles.phase, roles.neutral), roles.earth))
    for (id, source) in sort!(collect(get(net, "voltage_source", Dict())), by=first)
        b = get(source, "bus", nothing); haskey(zi, b) || continue
        vals = get(source, "v_magnitude", nothing)
        good = roles_valid && _profile_port_map(net, source) && vals isa AbstractVector && !isempty(vals) &&
            length(vals) == length(source["terminal_map"]) && all(t -> t in roles.phase, source["terminal_map"]) &&
            all(v -> _profile_finite(v) && v > 0, vals) &&
            _reach_close(minimum(vals), maximum(vals))
        # The nominal, as the winding ratings it is compared with.
        v = good ? _source_nominal(net, id) : nothing
        good && push!(roots[zi[b]], v)
        uncertain[zi[b]] |= !good
        push!(ports[zi[b]], Dict{String,Any}("kind" => "voltage_source", "id" => id,
            "bus" => b, "winding" => nothing, "subtype" => nothing, "v_nom" => v,
            "qualification" => good ? "qualified_source_boundary" : "unresolved",
            "reason" => good ? nothing : "invalid_source_reference"))
    end
    for (subtype, sub) in sort!(collect(get(net, "transformer", Dict())), by=first)
        subtype in GALVANIC_CONTINUOUS_SUBTYPES && continue
        sub isa AbstractDict || continue
        for (id, xf) in sort!(collect(sub), by=first)
            xf isa AbstractDict || continue
            raw = if subtype == "n_winding"
                get(xf, "windings", [])
            else
                [Dict{String,Any}("bus" => get(xf, "bus_$s", nothing),
                    "terminal_map" => get(xf, "terminal_map_$s", nothing),
                    "v_nom" => get(xf, "v_nom_$s", nothing)) for s in ("from", "to")]
            end
            raw isa AbstractVector || continue
            supported = roles_valid && length(raw) == 2 && subtype in ("n_winding", "single_phase", "center_tap", "wye_delta", "delta_wye") &&
                !any(haskey(xf, f) for f in ("tap_min", "tap_max", "control", "control_mode", "control_profile"))
            subtype == "n_winding" && any(haskey(xf, f) || any(w isa AbstractDict && haskey(w,f) for w in raw) for f in _PROFILE_NW_TAP_KEYS) && (supported = false)
            if supported && subtype in ("wye_delta", "delta_wye")
                wy = subtype == "wye_delta" ? 1 : 2; de = 3-wy
                wt = get(raw[wy], "terminal_map", []); dt = get(raw[de], "terminal_map", [])
                supported = wt isa AbstractVector && dt isa AbstractVector &&
                    count(t -> t in roles.neutral, wt) == 1 && length(dt) >= 2 &&
                    count(t -> t in roles.phase, wt) == length(dt) &&
                    all(t -> t in roles.phase, dt) && all(t -> t in union(roles.phase,roles.neutral), wt)
            end
            vnom = Float64[]; phase_counts = Int[]
            for (k, w) in enumerate(raw)
                if !_profile_port_map(net, w) || !_profile_finite(get(w, "v_nom", nothing)) || w["v_nom"] <= 0
                    supported = false; push!(vnom, NaN); continue
                end
                v = Float64(w["v_nom"])
                if subtype == "n_winding"
                    cfg = uppercase(string(get(w, "configuration", "WYE")))
                    tm = w["terminal_map"]; neutral = roles_valid ? roles.neutral : Set{String}()
                    phases = roles_valid ? count(t -> t in roles.phase, tm) : 0
                    push!(phase_counts, phases)
                    roles_valid && phases > 0 && all(t -> t in union(roles.phase, neutral), tm) || (supported = false)
                    if cfg == "DELTA" && phases == 3 && length(tm) == 3
                        v /= sqrt(3.0)
                    elseif cfg != "WYE" || count(t -> t in neutral, tm) != 1
                        supported = false
                    end
                elseif subtype in ("single_phase", "center_tap")
                    base = roles_valid ? _reach_single_phase_base(w["terminal_map"], v, roles,
                        subtype == "center_tap" && k == 2) : nothing
                    base === nothing ? (supported = false) : (v = base)
                end
                push!(vnom, v)
            end
            subtype == "n_winding" && length(unique(phase_counts)) != 1 && (supported = false)
            tap = get(xf, "tap", 1.0)
            # Non-unity tap semantics vary by subtype; do not guess a voltage base.
            supported &= _profile_finite(tap) && tap == 1.0
            ids = [w isa AbstractDict ? get(zi, get(w, "bus", nothing), 0) : 0 for w in raw]
            supported &= length(ids) == 2 && all(>(0), ids) && ids[1] != ids[2]
            if supported
                ratio = vnom[2] / vnom[1]
                supported = isfinite(ratio) && ratio > 0 && isfinite(1/ratio)
            end
            if supported
                ratio = vnom[2] / vnom[1]
                push!(links[ids[1]], (ids[2], ratio)); push!(links[ids[2]], (ids[1], 1/ratio))
            end
            for (k, w) in enumerate(raw)
                ids[k] == 0 && continue
                !supported && (uncertain[ids[k]] = true)
                push!(ports[ids[k]], Dict{String,Any}("kind" => "transformer", "id" => id,
                    "subtype" => subtype, "winding" => k, "bus" => w["bus"],
                    "terminal_map" => get(w, "terminal_map", nothing),
                    "v_nom" => isfinite(vnom[k]) ? vnom[k] : nothing,
                    "other_zone" => supported ? ids[3-k] : nothing,
                    "other_v_nom" => supported ? vnom[3-k] : nothing,
                    "qualification" => supported ? "boundary_port" : "unresolved",
                    "reason" => supported ? "source_path_unassessed" : "unsupported_port_relation"))
            end
        end
    end
    verdict = _reach_source_verdicts(zones, links, roots, uncertain, ports)
    for i in eachindex(zones)
        kind_range = Dict{Int,Any}()
        for p in ports[i]
            p["kind"] == "transformer" && p["qualification"] != "unresolved" || continue
            j = p["other_zone"]
            kind, range = get!(() -> verdict(i, j), kind_range, j)
            if kind === :bad
                p["qualification"] = "unresolved"; p["reason"] = "conflicting_or_incomplete_source_side"
            elseif kind === :assigned
                if all(v -> _reach_close(v, p["other_v_nom"]), range)
                    p["qualification"] = "qualified_source_connected_boundary"
                    p["reason"] = nothing
                    p["source_side_voltage_range"] = collect(range)
                else
                    p["qualification"] = "unresolved"; p["reason"] = "source_side_voltage_mismatch"
                end
            else
                p["reason"] = "no_independent_voltage_source_path"
            end
        end
    end
    for ps in ports, p in ps
        j = get(p, "other_zone", nothing)
        j isa Int && (p["other_zone"] = minimum(zones[j]))
        p["energization"] = "unassessed"
        p["supply_direction"] = "unassessed"
        # Which side of this zone the port sits on, from the source search only:
        # a source beyond the port makes it a possible supply entry; none makes it
        # a downstream (load-side) port. Not an energization or flow claim.
        if p["kind"] == "transformer"
            p["port_role"] = p["qualification"] == "qualified_source_connected_boundary" ? "source_beyond_port" :
                get(p, "reason", nothing) == "no_independent_voltage_source_path" ? "no_source_beyond_port" : "unresolved"
        end
    end
    ports
end

# The original per-zone source search (kept verbatim as the reference and as
# the fallback for zone groups whose voltage ratios are not globally
# consistent): trace source-side components with zone `i` removed.
function _reach_source_scan(i, zones, links, roots, uncertain, ports)
    # Remove this zone before tracing source-side paths: a candidate must not
    # bootstrap its own supply through another port in the assessed zone.
    # Each source-side component has a relative nominal-voltage potential.
    # Compare every source reference through its min/max envelope, never a
    # first-arriving source value. Cycle ratios must agree within roundoff.
    assigned = Dict{Int,Tuple{Float64,Float64}}(); bad = Set{Int}(); seen = Set{Int}()
    for seed in eachindex(zones)
        (seed == i || seed in seen || (isempty(roots[seed]) && !uncertain[seed])) && continue
        weights = Dict(seed => 1.0); component = [seed]; conflict = false
        for j in component
            push!(seen, j)
            for (next, ratio) in links[j]
                next == i && continue
                w = weights[j] * ratio
                if !isfinite(w) || w <= 0
                    conflict = true
                elseif haskey(weights, next)
                    abs(weights[next]-w) <= _REACH_CYCLE_RTOL*max(weights[next],w) || (conflict = true)
                else
                    weights[next] = w; push!(component, next)
                end
            end
        end
        references = [v/weights[j] for j in component for v in roots[j]]
        conflict |= any(j -> uncertain[j], component)
        if isempty(references)
            # Unrooted does not mean known to contain no source: an invalid
            # source/unsupported relation can hide an additional boundary.
            conflict && union!(bad, component)
            continue
        end
        lo, hi = extrema(references)
        conflict |= !isfinite(lo) || lo <= 0 || !isfinite(hi) || !_reach_close(lo, hi)
        for j in component
            low, high = lo*weights[j], hi*weights[j]
            if !isfinite(low) || low <= 0 || !isfinite(high)
                conflict = true
            end
            assigned[j] = (low, high)
            # Absolute port nominals are declarations too; compatible ratios
            # do not make an inconsistent absolute voltage base disappear.
            for p in ports[j]
                if p["kind"] == "transformer" && get(p, "other_zone", nothing) !== nothing
                    (_reach_close(low, p["v_nom"]) && _reach_close(high, p["v_nom"])) || (conflict = true)
                end
            end
        end
        conflict && union!(bad, component)
    end
    assigned, bad
end

# ── Source paths with one zone removed, in linear time ─────────────────────────
#
# For each zone i and each neighbor j across one of i's transformer ports, the
# boundary check needs the component of the zone graph without i that holds
# j: does it contain a source (or an uncertain zone), and if so, what voltage
# range does it assign to j and is it consistent? `_reach_source_scan` answers
# this by a fresh traversal per removed zone (quadratic). Here:
#
#   * Each connected group of zones gets relative potentials from one
#     traversal; every link is checked once for cycle consistency
#     (`_REACH_CYCLE_RTOL`). Removing zones cannot create inconsistency, so a
#     consistent group stays consistent. A group that is inconsistent, or whose
#     potentials are not finite and positive, falls back to the scan.
#   * Per zone k: whether it seeds a search (a source, or uncertain), whether
#     it is uncertain, and the extremes of source voltages v/pot_k and port
#     nominals v_nom/pot_k. `_reach_close` is relative, so comparing
#     lo·pot_k with v_nom equals comparing lo with v_nom/pot_k, and only the
#     extremes can fail it.
#   * One DFS gives entry/exit times and low-links. Without i, a child subtree
#     whose low-link does not reach above i is its own component; everything
#     else (the outside of i's subtree and the other children) is one
#     component. Aggregates come from subtree merges and prefix/suffix merges
#     over DFS order, so each zone costs O(its degree).
#
# Results equal the scan's up to floating-point rounding: the scan multiplies
# ratios along its own traversal from each seed, while potentials come from
# one traversal per group.

struct _ReachAgg
    seed::Bool; uncertain::Bool; nroots::Int
    rmin::Float64; rmax::Float64       # source voltage / potential
    nq::Int; qmin::Float64; qmax::Float64   # port nominal / potential
    pmin::Float64; pmax::Float64       # potentials
end
const _REACH_EMPTY = _ReachAgg(false, false, 0, Inf, -Inf, 0, Inf, -Inf, Inf, -Inf)
_merge(a::_ReachAgg, b::_ReachAgg) = _ReachAgg(a.seed | b.seed, a.uncertain | b.uncertain,
    a.nroots + b.nroots, min(a.rmin, b.rmin), max(a.rmax, b.rmax),
    a.nq + b.nq, min(a.qmin, b.qmin), max(a.qmax, b.qmax), min(a.pmin, b.pmin), max(a.pmax, b.pmax))

# The scan's outcome for a component with aggregate `a`, for zone j at
# potential pot_j: (:none, nothing), (:bad, nothing) or (:assigned, (low, high)).
function _reach_component_verdict(a::_ReachAgg, pot_j)
    a.seed || return (:none, nothing)
    conflict = a.uncertain
    a.nroots == 0 && return (conflict ? :bad : :none, nothing)
    lo, hi = a.rmin, a.rmax
    conflict |= !isfinite(lo) || lo <= 0 || !isfinite(hi) || !_reach_close(lo, hi)
    if a.nq > 0
        conflict |= !(_reach_close(lo, a.qmin) && _reach_close(lo, a.qmax) &&
                      _reach_close(hi, a.qmin) && _reach_close(hi, a.qmax))
    end
    for pot in (a.pmin, a.pmax)
        low, high = lo * pot, hi * pot
        (!isfinite(low) || low <= 0 || !isfinite(high)) && (conflict = true)
    end
    conflict ? (:bad, nothing) : (:assigned, (lo * pot_j, hi * pot_j))
end

function _reach_source_verdicts(zones, links, roots, uncertain, ports)
    n = length(zones)
    neighbors = [unique!(Int[next for (next, _) in links[k]]) for k in 1:n]
    group = zeros(Int, n); pot = fill(NaN, n); consistent = Bool[]
    for r in 1:n
        group[r] == 0 || continue
        push!(consistent, true); g = length(consistent)
        group[r] = g; pot[r] = 1.0; queue = [r]; head = 1
        while head <= length(queue)
            k = queue[head]; head += 1
            for (next, ratio) in links[k]
                w = pot[k] * ratio
                if group[next] == 0
                    group[next] = g; pot[next] = w; push!(queue, next)
                elseif !(isfinite(w) && w > 0 &&
                         abs(pot[next] - w) <= _REACH_CYCLE_RTOL * max(pot[next], w))
                    consistent[g] = false
                end
            end
        end
        for k in queue
            (isfinite(pot[k]) && pot[k] > 0) || (consistent[g] = false)
        end
    end

    function agg(k)
        rs = [v / pot[k] for v in roots[k]]
        qs = Float64[p["v_nom"] / pot[k] for p in ports[k]
                     if p["kind"] == "transformer" && get(p, "other_zone", nothing) !== nothing]
        _ReachAgg(!isempty(roots[k]) || uncertain[k], uncertain[k], length(rs),
            isempty(rs) ? Inf : minimum(rs), isempty(rs) ? -Inf : maximum(rs),
            length(qs), isempty(qs) ? Inf : minimum(qs), isempty(qs) ? -Inf : maximum(qs),
            pot[k], pot[k])
    end
    A = [consistent[group[k]] ? agg(k) : _REACH_EMPTY for k in 1:n]

    # Iterative DFS per consistent group: entry time, exit time, low-link,
    # children, and vertex order by entry time.
    tin = zeros(Int, n); tout = zeros(Int, n); low = zeros(Int, n)
    children = [Int[] for _ in 1:n]; order = Int[]; sub = copy(A)
    for r in 1:n
        (consistent[group[r]] && tin[r] == 0) || continue
        stack = [(r, 0, 1)]
        push!(order, r); tin[r] = length(order); low[r] = tin[r]
        while !isempty(stack)
            v, parent, idx = stack[end]
            if idx <= length(neighbors[v])
                stack[end] = (v, parent, idx + 1)
                w = neighbors[v][idx]
                if tin[w] == 0
                    push!(children[v], w)
                    push!(order, w); tin[w] = length(order); low[w] = tin[w]
                    push!(stack, (w, v, 1))
                else
                    low[v] = min(low[v], tin[w])
                end
            else
                pop!(stack); tout[v] = length(order)
                for c in children[v]
                    low[v] = min(low[v], low[c]); sub[v] = _merge(sub[v], sub[c])
                end
            end
        end
    end
    # Prefix/suffix merges over DFS order, restricted to each group's range.
    m = length(order)
    prefix = Vector{_ReachAgg}(undef, m + 1); suffix = Vector{_ReachAgg}(undef, m + 2)
    prefix[1] = _REACH_EMPTY; suffix[m + 2] = _REACH_EMPTY
    for t in 1:m
        prefix[t + 1] = group[order[t]] == (t == 1 ? 0 : group[order[t - 1]]) ?
            _merge(prefix[t], A[order[t]]) : A[order[t]]
    end
    for t in m:-1:1
        suffix[t + 1] = (t < m && group[order[t + 1]] == group[order[t]]) ?
            _merge(suffix[t + 2], A[order[t]]) : A[order[t]]
    end

    # Aggregate of i's group without i and without i's separated children.
    rest_cache = Dict{Int,_ReachAgg}()
    function rest(i)
        get!(rest_cache, i) do
            a = _REACH_EMPTY
            ti, to = tin[i], tout[i]
            ti > 1 && group[order[ti - 1]] == group[i] && (a = _merge(a, prefix[ti]))
            to < m && group[order[to + 1]] == group[i] && (a = _merge(a, suffix[to + 2]))
            for c in children[i]
                low[c] < ti && (a = _merge(a, sub[c]))
            end
            a
        end
    end
    fallback = Dict{Int,Any}()
    function verdict(i, j)
        if !consistent[group[i]]
            assigned, bad = get!(() -> _reach_source_scan(i, zones, links, roots, uncertain, ports), fallback, i)
            j in bad && return (:bad, nothing)
            haskey(assigned, j) && return (:assigned, assigned[j])
            return (:none, nothing)
        end
        piece = if tin[i] < tin[j] <= tout[i]
            cs = children[i]
            c = cs[searchsortedlast(cs, j; by=k -> tin[k])]
            low[c] >= tin[i] ? sub[c] : rest(i)
        else
            rest(i)
        end
        _reach_component_verdict(piece, pot[j])
    end
    verdict
end

"""Declared-length anchor extent and qualified nearest-boundary distance.
Legacy `reach_m` remains anchor extent; threshold comparisons name their metric.
"""
function _feeder_length_check(net::Dict{String,Any}, zones::Vector{Set{String}}, findings::Vector{Finding}, config::Dict)
    cfg = _feeder_length_cfg(config)
    zones = sort(zones; by=minimum) # stable component seeds without mutating the caller
    graph = _reach_graph(net, zones); ports = _reach_boundaries(net, zones, graph.zi)
    # Loads per zone, counted once rather than rescanning every load per zone.
    zones_of_bus = Dict{String,Vector{Int}}()
    for (k, z) in enumerate(zones), b in z
        push!(get!(() -> Int[], zones_of_bus, b), k)
    end
    n_loads_in = zeros(Int, length(zones))
    for l in values(get(net, "load", Dict())), k in get(zones_of_bus, get(l, "bus", nothing), Int[])
        n_loads_in[k] += 1
    end
    summary = Dict{String,Any}[]
    for i in sort!(collect(eachindex(zones)), by=i -> minimum(zones[i]))
        zone = zones[i]; ps = ports[i]
        sources = sort!([p["bus"] for p in ps if p["kind"] == "voltage_source"])
        anchor = isempty(sources) ? minimum(zone) : first(sources)
        qualified = filter(p -> startswith(p["qualification"], "qualified_"), ps)
        starts = sort!(unique([p["bus"] for p in qualified]))
        voltages = [p["v_nom"] for p in qualified]
        consistent = !isempty(voltages) && all(v -> _reach_close(v, minimum(voltages)), voltages)
        unresolved = any(p -> p["qualification"] == "unresolved", ps)
        lengths_valid = isempty(graph.issues[i])
        atree = _reach_distances(graph.adj, zone, [anchor])
        tree = _reach_distances(graph.adj, zone, starts)
        complete = length(tree.dist) == length(zone)
        # A single-bus zone has no line to measure: every boundary on it is at
        # distance zero, so the metric does not apply (it is not unassessed).
        status, reason = !lengths_valid ? ("indeterminate", "invalid_or_missing_length_or_switch") :
            length(zone) == 1 ? ("inapplicable", "single_bus_zone") :
            unresolved ? ("indeterminate", "unresolved_boundary") : isempty(starts) ? ("indeterminate", "no_qualified_boundary") :
            !consistent ? ("indeterminate", "conflicting_boundary_voltages") : !complete ? ("indeterminate", "unreachable_buses_or_distance_overflow") :
            ("assessed", nothing)
        extent = lengths_valid && length(atree.dist) == length(zone) ? maximum(values(atree.dist)) : nothing
        reach = status == "assessed" ? maximum(values(tree.dist)) : nothing
        v = consistent ? minimum(voltages) : nothing
        band = v === nothing ? nothing : _voltage_band(v)
        entry = Dict{String,Any}("zone_anchor" => anchor, "n_buses" => length(zone),
            "n_loads" => n_loads_in[i],
            "band" => band, "v_nom" => v, "reach_m" => extent, "anchor_extent_m" => extent,
            "metric_version" => "1", "metric" => "max_shortest_declared_length_to_qualified_boundary",
            "boundary_reach_m" => reach, "status" => status, "reason" => reason,
            "boundaries" => ps, "n_qualified_boundary_buses" => length(starts),
            "n_reachable_buses" => length(tree.dist), "n_unreachable_buses" => length(zone)-length(tree.dist),
            "invalid_branches" => graph.issues[i], "regularized_lines" => graph.regularized[i],
            "length_basis" => "declared_electrical_length_m", "supply_allocation" => "unassessed",
            "energization" => "unassessed", "voltage_rtol" => _REACH_VOLTAGE_RTOL,
            "cycle_ratio_rtol" => _REACH_CYCLE_RTOL,
            "threshold_status" => status == "inapplicable" ? "inapplicable" : "unassessed",
            "threshold_reason" => reason)
        if reach !== nothing
            far = first(sort!([b for (b, d) in tree.dist if d == reach]))
            entry["path_witness"] = _reach_path(tree, far)
        end
        xfports = filter(p -> p["kind"] == "transformer", ps)
        entry["n_incident_transformers"] = length(unique((p["subtype"], p["id"]) for p in xfports))
        entry["n_incident_windings"] = length(xfports)
        # A bounded connecting path gives context without asserting safe paralleling.
        entry["n_ports_by_role"] = Dict(r => count(p -> p["port_role"] == r, xfports)
            for r in ("source_beyond_port", "no_source_beyond_port", "unresolved"))
        if entry["n_incident_transformers"] > 1
            firstbus = first(sort!([p["bus"] for p in xfports]))
            ptree = _reach_distances(graph.adj, zone, [firstbus])
            targets = sort!(unique([p["bus"] for p in xfports if p["bus"] != firstbus]))
            entry["port_path_witnesses"] = [_reach_path(ptree, b) for b in targets[1:min(end, 5)] if haskey(ptree.dist, b)]
        end
        push!(summary, entry)
        bandcfg = get(cfg, something(band, ""), Dict())
        policy = length(starts) <= 1 || !(bandcfg isa AbstractDict) ? bandcfg : get(bandcfg, "multi_boundary", Dict())
        status == "assessed" || continue
        if !isempty(graph.regularized[i])
            entry["threshold_reason"] = "regularized_electrical_lengths"
            continue
        elseif policy isa AbstractDict && isempty(policy)
            entry["threshold_reason"] = "no_metric_specific_thresholds"
            continue
        end
        short = policy isa AbstractDict ? get(policy, "reach_short_m", 0.0) : nothing
        long = policy isa AbstractDict ? get(policy, "reach_long_m", 0.0) : nothing
        if !_profile_nonnegative(short) || !_profile_nonnegative(long) || (short > 0 && long > 0 && short > long)
            entry["threshold_status"] = "indeterminate"
            entry["threshold_reason"] = "invalid_threshold_policy"
            continue
        elseif short == long == 0
            entry["threshold_status"] = "skipped"
            entry["threshold_reason"] = "thresholds_disabled"
            continue
        end
        entry["threshold_status"] = "assessed"; entry["threshold_reason"] = nothing
        kind = long > 0 && reach > long ? "long" : short > 0 && reach < short ? "short" : nothing
        if kind !== nothing && length(zone) > 1
            detail = Dict{String,Any}("zone_anchor" => anchor, "band" => band, "v_nom" => v,
                "reach_m" => extent, "boundary_reach_m" => reach, "metric" => entry["metric"],
                "threshold_m" => kind == "long" ? long : short,
                "n_qualified_boundary_buses" => length(starts), "supply_allocation" => "unassessed")
            code = kind == "long" ? "I.OPS.FEEDER_LONG" : "I.OPS.FEEDER_SHORT"
            observations = Dict{String,Any}("boundary_reach_m" => reach, "threshold_m" => detail["threshold_m"],
                "band" => band, "anchor_extent_m" => extent, "path_witness" => get(entry, "path_witness", nothing),
                "impedance_basis_counts" => copy(graph.impedance_basis[i]))
            detail["interpretation"] = _finding_interpretation(code, observations)
            hint = kind == "long" ? " Likely a long feeder or a unit slip (m read as km, or km→m applied twice)." :
                " Likely a stub or interconnect, the OpenDSS default `length=1`, or km values stored as m."
            counts = graph.impedance_basis[i]
            n_abs = counts["absolute_section"]
            electrical = n_abs > 0 && counts["length_scaled"] == 0 && counts["unresolved"] == 0 ?
                " Its lines use absolute inline impedances, so length changes this distance but not their impedance." :
                n_abs > 0 ? " Length errors scale its linecode lines' impedance, not its $n_abs inline line(s)." :
                " Length errors scale line impedance, distorting voltages and losses."
            push!(findings, Finding(INFO, code, :operational, :network, nothing,
                "Zone '$anchor': farthest bus $(round(reach; digits=1)) m from the nearest supply boundary (declared " *
                "length), $kind for the $band screen ($(detail["threshold_m"]) m).$hint$electrical", detail))
        end
    end
    summary
end

# Kept as an internal compatibility wrapper; invalid/incomplete lengths return nothing.
function _zone_electrical_reach(net::Dict{String,Any}, zone::Set{String}, anchor::String)
    graph = _reach_graph(net, [zone])
    isempty(graph.issues[1]) || return nothing
    tree = _reach_distances(graph.adj, zone, [anchor])
    length(tree.dist) == length(zone) ? maximum(values(tree.dist)) : nothing
end
