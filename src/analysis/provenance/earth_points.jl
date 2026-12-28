# analysis/provenance/earth_points.jl
#
# One record per terminal that the case ties to the ground reference, with the
# size of the tie expressed in quantities that do not depend on the voltage
# level: nominal tie current against a transformer rating, electrode impedance
# against the conductor that parallels it, and electrode current against the
# capacitive charging current of the island.
#
# These are observations of the represented network. A finite impedance is
# reported as finite and no protective-earthing system (TT, TN, IT) is
# inferred from it.
#
# Approximations, stated once:
#   * a conductor is represented by the self term of its series impedance
#     (mutual coupling to the other conductors of the line is not used);
#   * the earth is the zero-impedance reference of the model, as in the
#     network equations;
#   * the nominal voltage of an earth point is the nominal voltage to the
#     reference of its bus (`voltage_levels["bus_voltage_map"]`).

# Minimal binary heap on (distance, node, source) tuples, ordered by distance.
function _heap_push!(h::Vector{Tuple{Float64,Int,Int}}, x)
    push!(h, x); i = length(h)
    while i > 1
        p = i >> 1
        h[p][1] <= h[i][1] && break
        h[p], h[i] = h[i], h[p]; i = p
    end
    h
end
function _heap_pop!(h::Vector{Tuple{Float64,Int,Int}})
    top = h[1]; last = pop!(h)
    if !isempty(h)
        h[1] = last; i = 1; n = length(h)
        while true
            l = 2i; r = l + 1; m = i
            l <= n && h[l][1] < h[m][1] && (m = l)
            r <= n && h[r][1] < h[m][1] && (m = r)
            m == i && break
            h[m], h[i] = h[i], h[m]; i = m
        end
    end
    top
end

# For every source node, the length of the shortest path to another source
# (`Inf` when it reaches none). One multi-source search that keeps the two
# nearest distinct sources of every node.
function _nearest_other_source(adj::Vector{Vector{Tuple{Int,Float64}}}, sources::Vector{Int})
    best = [Tuple{Float64,Int}[] for _ in adj]
    heap = Tuple{Float64,Int,Int}[]
    for s in sources
        _heap_push!(heap, (0.0, s, s))
    end
    while !isempty(heap)
        d, v, s = _heap_pop!(heap)
        labels = best[v]
        (length(labels) >= 2 || any(l -> l[2] == s, labels)) && continue
        push!(labels, (d, s))
        for (w, len) in adj[v]
            lw = best[w]
            (length(lw) >= 2 || any(l -> l[2] == s, lw)) && continue
            _heap_push!(heap, (d + len, w, s))
        end
    end
    return Float64[minimum((l[1] for l in best[s] if l[2] != s); init=Inf) for s in sources]
end

# What the earthing measures read of the devices: rated apparent power at each node, and
# what is connected there. A node is a number; `at(list, n)` reads past the end as zero.
struct _DeviceNodes
    injected::Vector{Float64}
    kinds::Vector{UInt8}
end
const _AT_CUSTOMER, _AT_SOURCE, _AT_TRANSFORMER, _AT_INFEED, _AT_INJECTION = (0x01 << k for k in 0:4)
_at(list::Vector{T}, n) where {T} = n <= length(list) ? list[n] : zero(T)
function _mark!(d::_DeviceNodes, n, kind)
    for list in (d.injected, d.kinds)
        n > length(list) && append!(list, zeros(eltype(list), n - length(list)))
    end
    d.kinds[n] |= kind
    return nothing
end
_inject!(d::_DeviceNodes, n, va) = (_mark!(d, n, _AT_INJECTION); d.injected[n] += va; nothing)

# Rated apparent power of a device, as far as its record states one.
function _device_weight(kind, c::AbstractDict)
    num(v) = v isa Real ? abs(Float64(v)) :
             v isa AbstractVector && all(x -> x isa Real, v) ? sum(abs ∘ Float64, v; init=0.0) : 0.0
    w = kind === :load ? hypot(num(get(c, "p_nom", 0.0)), num(get(c, "q_nom", 0.0))) :
        max(num(get(c, "s_max", 0.0)), num(get(c, "p_max", 0.0)))
    isfinite(w) ? w : 0.0
end
function _device_weight(tp::_Topology, kind, table, i)
    tp.case !== nothing && haskey(tp.t.extras, (kind, Int32(i))) &&
        return _device_weight(kind, tp.case[String(kind)][table.id[i]])
    total(list) = sum(abs, list[i]; init=0.0)
    w = kind === :load ? hypot(total(table.p_nom), total(table.q_nom)) : max(total(table.s_max), total(table.p_max))
    isfinite(w) ? w : 0.0
end

# The transformer that feeds an island: the one with the largest rating.
const _InfeedRating = @NamedTuple{va::Float64, amps::Float64, id::String}

# `nominal[b]` is the nominal voltage of bus number `b`, `island(b)` its island.
function _device_nodes!(e::_Earthing, nominal, island)
    (; tp, x) = e
    t = tp.t
    d = _DeviceNodes(Float64[], UInt8[])
    for (kind, table) in ((:load, t.load), (:generator, t.generator), (:ibr, t.ibr)), i in eachindex(table.id)
        bus = _bus_number!(x, kind, i, "bus", table.bus[i])
        bus == 0 && continue
        nodes = _named_map!(x, kind, i, "terminal_map", table.terminal_map[i], bus)
        nodes === nothing && continue
        w = _device_weight(tp, kind, table, i)
        for n in nodes
            _mark!(d, n, _AT_CUSTOMER); _inject!(d, n, w)
        end
    end
    # A source pins its bus: every terminal of that bus is at the infeed.
    for (_, bus, _) in _source_records(e)
        b = _bus_number(x, bus)
        0 < b <= length(t.bus.id) && foreach(n -> _mark!(d, n, _AT_SOURCE), bus_nodes(t, b))
    end
    # Transformer endpoints: the lower-voltage side of a unit feeds its island;
    # the higher-voltage side draws from it like a load of the unit's rating.
    ratings = Dict{Int,_InfeedRating}()
    for record in e.transformers
        ends = [(_bus_number!(x, String(s.bus)), s.map) for s in _connection_endpoints(record)
                if s.bus isa AbstractString && _index_strings(s.map)]
        isempty(ends) && continue
        s = get(record.component, "s_rating", nothing)
        s = s isa Real && isfinite(s) && s > 0 ? Float64(s) : NaN
        vs = [get(nominal, first(end_), NaN) for end_ in ends]
        vmax = maximum(v -> isnan(v) ? -Inf : v, vs)
        lower(v) = !isnan(v) && isfinite(vmax) && v < vmax * (1 - 1e-6)
        # A regulator or 1:1 unit joins two parts of one level: it neither
        # feeds the section nor loads it.
        steps = any(lower, vs)
        for ((bus, map), v) in zip(ends, vs)
            infeed = lower(v)
            for n in _named_map!(x, x.bus_names[bus], map)
                _mark!(d, n, infeed ? _AT_TRANSFORMER | _AT_INFEED : _AT_TRANSFORMER)
                steps && !infeed && !isnan(s) && _inject!(d, n, s)
            end
            infeed && !isnan(s) || continue
            n_phases = count(in(tp.roles.phase), map)
            k = island(bus)
            n_phases > 0 && k > 0 || continue
            (!haskey(ratings, k) || s > ratings[k].va) &&
                (ratings[k] = (va=s, amps=s / (n_phases * v), id=String(record.id)))
        end
    end
    return d, ratings
end

# Susceptance to earth of the phase conductors of the lines of each island.
function _charging_susceptances(e::_Earthing, island_of, n_islands)
    (; tp, x) = e
    line = tp.t.line
    out = zeros(n_islands)
    pool = tp.t.node.terminal.pool
    phase_label = Bool[label in tp.roles.phase for label in pool]
    code = tp.t.node.terminal.code
    is_phase(n) = n <= length(code) ? phase_label[code[n]] : last(_node_name(x, n)) in tp.roles.phase
    for i in eachindex(line.id)
        bus = line.bus_from[i]
        bus == 0 && continue
        nodes = _named_map!(x, :line, i, "terminal_map_from", line.terminal_map_from[i], bus)
        nodes === nothing && continue
        for b in _phase_susceptances(tp, i, map(is_phase, nodes))
            out[island_of[bus]] += b
        end
    end
    return out
end

# A conductor section: what one earth point reaches through conductors. Its nodes are
# numbered from 1 in the order of their names.
struct _EarthSection
    nodes::Vector{Int32}
    edges::Vector{_ConductorEdge}       # between positions in `nodes`
    earthed::Vector{Int}                # positions of the earth points
end

# The sections of the earth points `points`, in their order, and the section of each.
# `rank[n]` is the place of node `n` in the order of the names.
function _earth_sections(e::_Earthing, points, rank)
    parent = collect(Int32, 1:length(rank))
    foreach(edge -> _join!(parent, edge.a, edge.b), e.conductors)
    section_of_root = zeros(Int32, length(rank)); n_sections = 0
    section_of = map(points) do n
        root = _place_root(parent, n)
        section_of_root[root] == 0 && (section_of_root[root] = (n_sections += 1))
        section_of_root[root]
    end
    sections = [_EarthSection(Int32[], _ConductorEdge[], Int[]) for _ in 1:n_sections]
    for n in eachindex(parent)
        k = section_of_root[_place_root(parent, n)]
        k == 0 || push!(sections[k].nodes, n)
    end
    position = zeros(Int32, length(rank))
    for section in sections
        sort!(section.nodes; by=n -> rank[n])
        for (i, n) in enumerate(section.nodes); position[n] = i; end
    end
    for edge in e.conductors
        k = section_of_root[_place_root(parent, edge.a)]
        k == 0 || push!(sections[k].edges,
                        _ConductorEdge(position[edge.a], position[edge.b], edge.z, edge.known))
    end
    for (n, k) in zip(points, section_of)
        push!(sections[k].earthed, position[n])
    end
    return sections, section_of
end

function _distances_to_other_earth(section::_EarthSection)
    adj = [Tuple{Int,Float64}[] for _ in section.nodes]
    for edge in section.edges
        len = abs(edge.z)
        push!(adj[edge.a], (Int(edge.b), len)); push!(adj[edge.b], (Int(edge.a), len))
    end
    return _nearest_other_source(adj, section.earthed)
end

# The share of a unit return current that leaves a conductor section through
# earth. Devices on the section inject in proportion to their rating (`inject`, pairs
# of position and rating), the infeed terminals `withdraw` take the same total, and
# the section is solved as a network of conductor self-impedances and earth ties.
# Returns the share, the earth current of each tie per unit of injected current, and a
# status. The share is half the sum of the tie-current magnitudes: the current that
# enters earth equals the current that leaves it.
function _earth_return_share(section::_EarthSection, ties::Vector{_EarthTie},
                             inject::Vector{Tuple{Int,Float64}}, withdraw::Vector{Int})
    # Zero-impedance conductors join their end nodes into one electrical node.
    parent = collect(Int32, eachindex(section.nodes))
    for edge in section.edges
        iszero(edge.z) && _join!(parent, edge.a, edge.b)
    end
    at, n = _number_groups(parent)
    perfect = falses(n); yearth = zeros(ComplexF64, n)
    for (v, tie) in zip(section.earthed, ties)
        tie.perfect ? (perfect[at[v]] = true) : (yearth[at[v]] += tie.y)
    end
    cur = zeros(ComplexF64, n)
    total = foldl(+, (w for (_, w) in inject); init=0.0)
    total > 0 && !isempty(withdraw) || return (nothing, Float64[], "no_return_path")
    for (v, w) in inject
        cur[at[v]] += w / total
    end
    for v in withdraw
        cur[at[v]] -= 1 / length(withdraw)
    end
    I = Int[]; J = Int[]; V = ComplexF64[]
    for edge in section.edges
        iszero(edge.z) && continue
        a = at[edge.a]; b = at[edge.b]; a == b && continue
        y = inv(edge.z)
        append!(I, (a, b, a, b)); append!(J, (a, b, b, a)); append!(V, (y, y, -y, -y))
    end
    Y = sparse(I, J, V, n, n)
    free = findall(!, perfect)
    volt = zeros(ComplexF64, n)
    if !isempty(free)
        nf = length(free)
        A = Y[free, free] + sparse(1:nf, 1:nf, yearth[free], nf, nf)
        sol = try
            A \ cur[free]
        catch err
            err isa LinearAlgebra.SingularException || rethrow()
            return (nothing, Float64[], "singular")
        end
        all(isfinite, sol) || return (nothing, Float64[], "singular")
        volt[free] = sol
    end
    # Current into earth at each electrical node: through the finite tie, or,
    # at a perfectly earthed node, whatever the conductors and devices deliver.
    into_earth = yearth .* volt
    delivered = cur .- Y * volt
    for k in 1:n
        perfect[k] && (into_earth[k] = delivered[k])
    end
    share = sum(abs, into_earth) / 2
    n_perfect_at = zeros(Int, n)
    for (v, tie) in zip(section.earthed, ties)
        tie.perfect && (n_perfect_at[at[v]] += 1)
    end
    per_tie = map(section.earthed, ties) do v, tie
        k = at[v]
        # Ties that share an electrical node share its current by admittance.
        tie.perfect ? abs(into_earth[k]) / n_perfect_at[k] : perfect[k] ? 0.0 : abs(tie.y * volt[k])
    end
    (share, per_tie, "assessed")
end

_finite_or_nothing(x) = x isa Real && isfinite(x) ? Float64(x) : nothing

"""
    _earth_points(net_or_earthing, voltage_levels) -> Dict

Describe every terminal the case ties to the ground reference. `points` holds
one record per (bus, terminal); `sections` one per conductor section that
reaches an earth; `by_role` the spread of finite impedances per role.

A point's `role` is read from what is connected at its terminal: `source`,
`transformer`, `customer` (a load, generator or IBR), otherwise `network`.
Its `regime` is `multi` when its conductor section reaches another earth
point, `earth_return` when it does not but another section of the same
galvanic island is earthed (devices then drive current through earth, as in a
single-wire earth-return system), and `single` otherwise. Metrics that cannot
be computed are `nothing`.
"""
_earth_points(net::Dict{String,Any}, vl::AbstractDict) = _earth_points(_earthing(net), vl)

function _earth_points(e::_Earthing, vl::AbstractDict)::Dict{String,Any}
    out = Dict{String,Any}("status" => "assessed", "points" => Dict{String,Any}[],
        "sections" => Dict{String,Any}[], "by_role" => Dict{String,Any}(),
        "n_unassessed_terminals" => 0, "profile" => nothing)
    (; tp, x) = e
    if tp.roles === nothing
        out["status"] = "indeterminate"
        return out
    end
    out["n_unassessed_terminals"] = length(e.unassessed)
    isempty(e.ties) && return out

    island_of, n_islands = _zone_numbers(tp; include_neutral_only=true)
    island(b) = 0 < b <= length(island_of) ? Int(island_of[b]) : 0
    nominal = Dict{Int32,Float64}()
    for (id, v) in get(vl, "bus_voltage_map", Dict())
        v isa Real && isfinite(v) && v > 0 && (nominal[_bus_number!(x, id)] = Float64(v))
    end
    devices, ratings = _device_nodes!(e, nominal, island)
    charging = _charging_susceptances(e, island_of, n_islands)

    rank = _name_ranks(x)
    points = sort!(collect(keys(e.ties)); by=n -> rank[n])
    ties = _EarthTie[e.ties[n] for n in points]
    bus_of = Int32[_bus_number(x, first(_node_name(x, n))) for n in points]
    sections, section_of = _earth_sections(e, points, rank)

    # --- per section: nearest other earth, and the earth-return share ---
    members = _group_members(section_of, length(sections))      # positions in `points`
    path_to_other = fill(NaN, length(points)); unit_share = fill(NaN, length(points))
    for (id, (section, own)) in enumerate(zip(sections, members))
        local_ties = ties[own]
        complete = all(edge -> edge.known, section.edges)
        complete && (path_to_other[own] = _distances_to_other_earth(section))
        share = nothing
        status = length(own) < 2 ? "single_earth" : complete ? "assessed" : "impedance_unknown"
        if status == "assessed"
            kinds = UInt8[_at(devices.kinds, n) for n in section.nodes]
            is_infeed(k) = k & (_AT_SOURCE | _AT_INFEED) != 0
            inject = Tuple{Int,Float64}[(v, devices.injected[section.nodes[v]]) for v in eachindex(kinds)
                                        if kinds[v] & _AT_INJECTION != 0 && !is_infeed(kinds[v])]
            # With no rating on any device, every connected device counts once.
            all(p -> iszero(p[2]), inject) && (inject = [(v, 1.0) for (v, _) in inject])
            share, per_tie, status = _earth_return_share(section, local_ties, inject, findall(is_infeed, kinds))
            isempty(per_tie) || (unit_share[own] = per_tie)
        end
        # The nodes are in the order of the bus names.
        buses = unique!([first(_node_name(x, n)) for n in section.nodes])
        levels = sort!(unique!([round(nominal[b]; sigdigits=6)
                                for b in (_bus_number(x, id) for id in buses) if haskey(nominal, b)]))
        n_perfect = count(tie -> tie.perfect, local_ties)
        # Every earth of the section in parallel, as seen from the conductor
        # when its own impedance is neglected.
        parallel = n_perfect > 0 ? 0.0 :
            _finite_or_nothing(inv(abs(foldl(+, (tie.y for tie in local_ties)))))
        push!(out["sections"], Dict{String,Any}(
            "id" => id,
            "buses" => buses, "n_buses" => length(buses), "n_nodes" => length(section.nodes),
            "n_earth_points" => length(own), "n_perfect" => n_perfect,
            "regime" => length(own) >= 2 ? "multi" : "single",
            "nominal_v_levels" => levels, "bonded_across_levels" => length(levels) > 1,
            "impedance_complete" => complete,
            "parallel_earth_ohm" => parallel,
            "earth_return_share" => share, "earth_return_status" => status))
    end

    # --- per point ---
    term_role(t) = t in tp.roles.neutral ? "neutral" : t in tp.roles.phase ? "phase" :
                   t in tp.roles.earth ? "earth" : "unknown"
    # Earth points of other conductor sections in the same galvanic island are
    # joined to this one through devices: the earth then carries their current.
    island_points = Dict{Int,Int}()
    for b in bus_of
        island_points[island(b)] = get(island_points, island(b), 0) + 1
    end
    for (i, n) in enumerate(points)
        tie = ties[i]; bus, term = _node_name(x, n)
        sec = out["sections"][section_of[i]]
        kinds = _at(devices.kinds, n)
        is(kind, source) = kinds & kind != 0 || any(s -> s.kind == source, tie.sources)
        role = is(_AT_SOURCE, "voltage_source") ? "source" : is(_AT_TRANSFORMER, "transformer") ? "transformer" :
               kinds & _AT_CUSTOMER != 0 ? "customer" : "network"
        u0 = get(nominal, bus_of[i], NaN)
        isnan(u0) && !isempty(sec["nominal_v_levels"]) && (u0 = maximum(sec["nominal_v_levels"]))
        k = island(bus_of[i])
        n_island = island_points[k]
        regime = sec["regime"] == "multi" ? "multi" : n_island > 1 ? "earth_return" : "single"
        p = Dict{String,Any}("bus" => bus, "terminal" => term, "terminal_role" => term_role(term),
            "kind" => tie.perfect ? "perfect" : "finite", "role" => role,
            "sources" => Dict{String,Any}[_tie_source_record(s) for s in tie.sources],
            "section" => sec["id"], "regime" => regime,
            "n_section_earth_points" => sec["n_earth_points"],
            "n_island_earth_points" => n_island,
            "nominal_v" => _finite_or_nothing(u0))
        for key in ("r_ohm", "x_ohm", "impedance_ohm", "nominal_tie_current_a", "nominal_tie_current_ratio",
                    "reference_rating_va", "reference_transformer", "nearest_earth_path_ohm",
                    "conductor_ratio", "charging_current_a", "charging_ratio",
                    "unit_return_current_share")
            p[key] = nothing
        end
        p["unit_return_current_share"] = _finite_or_nothing(unit_share[i])
        path = path_to_other[i]
        p["nearest_earth_path_ohm"] = _finite_or_nothing(path)
        bsum = k == 0 ? 0.0 : charging[k]
        isnan(u0) || (p["charging_current_a"] = _finite_or_nothing(u0 * bsum))
        if tie.perfect
            p["r_ohm"] = 0.0; p["x_ohm"] = 0.0; p["impedance_ohm"] = 0.0
        else
            z = inv(tie.y); zabs = abs(z)
            p["r_ohm"] = real(z); p["x_ohm"] = imag(z); p["impedance_ohm"] = zabs
            isfinite(path) && path > 0 && (p["conductor_ratio"] = zabs / path)
            p["charging_ratio"] = _finite_or_nothing(bsum * zabs)
            if !isnan(u0)
                p["nominal_tie_current_a"] = u0 / zabs
                rating = get(ratings, k, nothing)
                if rating !== nothing
                    p["reference_rating_va"] = rating.va; p["reference_transformer"] = rating.id
                    p["nominal_tie_current_ratio"] = _finite_or_nothing(u0 / zabs / rating.amps)
                end
            end
        end
        push!(out["points"], p)
    end

    # --- spread of the finite impedances per role ---
    # A one-terminal shunt on a phase conductor (a single-phase capacitor) is a
    # point, but not an earthing electrode: it is left out of the spread.
    for role in ("source", "transformer", "customer", "network")
        zs = sort!([p["impedance_ohm"] for p in out["points"]
                    if p["role"] == role && p["kind"] == "finite" && p["terminal_role"] != "phase"])
        isempty(zs) && continue
        out["by_role"][role] = Dict{String,Any}("n" => length(zs),
            "n_distinct" => length(unique(round.(zs; sigdigits=6))),
            "min_ohm" => first(zs), "max_ohm" => last(zs))
    end
    out
end

_tie_source_record(s::_TieSource) = Dict{String,Any}("kind" => s.kind, "id" => s.id,
    (String(k) => v for (k, v) in pairs(s.extra))...)

# ---------------------------------------------------------------------------
# Findings on the size of an earth tie
# ---------------------------------------------------------------------------

# At most this many example points are listed in a Finding; `n` gives the total.
const _EARTH_FINDING_EXAMPLES = 20

_earth_point_label(p) = "$(p["bus"]).$(p["terminal"])"
function _earth_point_evidence(p, keys...)
    d = Dict{String,Any}("bus" => p["bus"], "terminal" => p["terminal"], "role" => p["role"],
        "impedance_ohm" => p["impedance_ohm"])
    for k in keys
        d[k] = p[k]
    end
    d
end
function _earth_examples(points)
    shown = first(points, _EARTH_FINDING_EXAMPLES)
    labels = join((_earth_point_label(p) for p in first(points, 5)), ", ")
    length(points) > 5 && (labels *= ", …")
    (shown, labels)
end

"""
    _check_earth_magnitudes!(findings, earthing, ep; cfg) -> Dict

Raise the Findings that judge the size of a finite earth tie, from the
`earth_points` record `ep`. Every test is on a dimensionless measure, so one
threshold serves every voltage level and wiring system. Returns the points
each Finding names, keyed by code.
"""
function _check_earth_magnitudes!(findings::Vector{Finding}, e::_Earthing,
                                  ep::AbstractDict; cfg::AbstractDict=_earthing_cfg())
    hits = Dict{String,Any}()
    ep["status"] == "assessed" || return hits
    finite = [p for p in ep["points"] if p["kind"] == "finite"]
    isempty(finite) && return hits
    num(key) = Float64(cfg[key])
    island_numbers, _ = _zone_numbers(e.tp; include_neutral_only=true)
    island(id) = (b = _bus_number(e.x, id); 0 < b <= length(island_numbers) ? Int(island_numbers[b]) : 0)
    by_island = Dict{Int,Vector{Any}}()
    for p in ep["points"]
        push!(get!(by_island, island(p["bus"]), Any[]), p)
    end
    # The nodes of an island that any element ties to the reference, as the integrity
    # check reads it: line capacitance and coils written against earth included. Few
    # cases need them.
    earthed_nodes = nothing
    function earthed_in(k)
        if earthed_nodes === nothing
            earthed_nodes = Dict{Int,Set{_RefNode}}()
            evidence = _shared_reference_ties(e.tp)
            for n in findall(evidence.earthed)
                node = _node_name(evidence.x, n)
                push!(get!(() -> Set{_RefNode}(), earthed_nodes, island(node[1])), node)
            end
        end
        return get(() -> Set{_RefNode}(), earthed_nodes, k)
    end
    # An ideal voltage source fixes the voltages of its island to earth: no
    # earth tie there is weak, and none can resonate with the capacitance.
    source_islands = Set{Int}(island(bus) for (_, bus, _) in _source_records(e))
    firm_islands = Set(k for (k, pts) in by_island if any(p -> p["kind"] == "perfect", pts))
    # A capacitor from a conductor to earth is part of the island's capacitance
    # to earth, not one of the ties that hold the island against it.
    capacitive(p) = p["kind"] == "finite" && p["x_ohm"] < 0 && -p["x_ohm"] >= abs(p["r_ohm"])

    # --- near-solid: a finite tie that acts as a perfect one ---
    # Judged against the conductor it parallels. No test against a rating or
    # the nominal voltage is used: electrode impedances do not scale with the
    # voltage level, so an ordinary 10 Ω electrode at medium voltage has a
    # nominal tie current far above the rating of a small transformer.
    cr_min = num("near_solid_conductor_ratio")
    near = [p for p in finite if p["conductor_ratio"] !== nothing && p["conductor_ratio"] < cr_min]
    if !isempty(near)
        shown, labels = _earth_examples(near)
        push!(findings, Finding(WARNING, "W.PROV.EARTH_NEAR_SOLID", :provenance, :network, nothing,
            "$(length(near)) finite earth tie(s) are so small that they act as perfect grounds " *
            "($labels): the impedance is below $(cr_min) of the conductor path to the nearest " *
            "other earth, so return current leaves the conductor for earth. Check the unit " *
            "(siemens or ohm, per-unit or ohm); where zero voltage is intended, declare " *
            "`perfectly_grounded_terminals` instead.",
            Dict{String,Any}("n" => length(near),
                "points" => [_earth_point_evidence(p, "conductor_ratio", "nearest_earth_path_ohm")
                             for p in shown],
                "thresholds" => Dict("near_solid_conductor_ratio" => cr_min))))
        hits["W.PROV.EARTH_NEAR_SOLID"] = near
    end

    # --- weak reference: the island's earth ties carry less than its capacitance ---
    chg_max = num("weak_reference_charging_ratio"); fr_min = num("weak_reference_rating_fraction")
    weak = Dict{String,Any}[]
    for k in sort!(collect(keys(by_island)))
        k > 0 && !(k in source_islands) && !(k in firm_islands) || continue
        pts = [p for p in by_island[k] if !capacitive(p)]
        isempty(pts) && continue
        # Parallel ties: their nominal tie currents add.
        y_total = sum(1 / p["impedance_ohm"] for p in pts)
        b_line = maximum(p -> something(p["charging_ratio"], 0.0) / p["impedance_ohm"], pts)
        b_total = b_line + sum((1 / p["impedance_ohm"] for p in by_island[k] if capacitive(p)); init=0.0)
        charging = b_total / y_total
        ratios = [p["nominal_tie_current_ratio"] for p in pts]
        only_ties() = issubset(earthed_in(k), Set((p["bus"], p["terminal"]) for p in by_island[k]))
        basis = if b_total > 0 && charging > chg_max
            "charging_current"
        elseif b_total == 0 && all(!isnothing, ratios) && sum(ratios) < fr_min && only_ties()
            "rated_current"
        else
            nothing
        end
        basis === nothing && continue
        push!(weak, Dict{String,Any}("basis" => basis, "charging_ratio" => charging,
            "rating_fraction" => all(!isnothing, ratios) ? sum(ratios) : nothing,
            "points" => [_earth_point_evidence(p, "nominal_tie_current_a") for p in pts]))
    end
    if !isempty(weak)
        labels = join((_earth_point_label(first(w["points"])) for w in first(weak, 5)), ", ")
        push!(findings, Finding(WARNING, "W.PROV.EARTH_WEAK_REFERENCE", :provenance, :network, nothing,
            "$(length(weak)) island(s) are referenced only through earth ties too large to " *
            "set their voltage to earth (at $labels): the ties carry less current than the " *
            "island's line capacitance, or less than $(fr_min) of the infeed transformer's " *
            "rated current. The island is close to unearthed and its voltages to earth are " *
            "sensitive to small changes. Check the unit; if the system is meant to be " *
            "unearthed, this is expected.",
            Dict{String,Any}("n" => length(weak), "islands" => first(weak, _EARTH_FINDING_EXAMPLES),
                "thresholds" => Dict("weak_reference_charging_ratio" => chg_max,
                                     "weak_reference_rating_fraction" => fr_min))))
        hits["W.PROV.EARTH_WEAK_REFERENCE"] = weak
    end

    # --- earth carries a large share of the return current ---
    share_max = num("dominant_return_share")
    # A section whose earths are all perfect has no electrode value to check.
    dominant = [s for s in ep["sections"]
                if s["earth_return_share"] !== nothing && s["earth_return_share"] > share_max &&
                   s["n_perfect"] < s["n_earth_points"]]
    if !isempty(dominant)
        worst = maximum(s -> s["earth_return_share"], dominant)
        push!(findings, Finding(INFO, "I.PROV.EARTH_RETURN_DOMINANT", :provenance, :network, nothing,
            "In $(length(dominant)) multi-earthed conductor section(s), more than " *
            "$(round(100 * share_max; digits=1)) % of a unit return current leaves the " *
            "conductor through earth (largest share $(round(100 * worst; digits=1)) %). The " *
            "earth ties, not the conductor, then set the return path. That is intended for a " *
            "model with an earthed neutral at every bus and can be genuine on a long " *
            "multi-grounded overhead feeder; in a short cable section with customer " *
            "electrodes, check the electrode values. The measure leaves out mutual coupling " *
            "and so overstates the share on coupled lines.",
            Dict{String,Any}("n" => length(dominant),
                "sections" => [Dict{String,Any}("id" => s["id"], "n_buses" => s["n_buses"],
                    "n_earth_points" => s["n_earth_points"],
                    "earth_return_share" => s["earth_return_share"],
                    "buses" => first(s["buses"], _EARTH_FINDING_EXAMPLES))
                    for s in first(dominant, _EARTH_FINDING_EXAMPLES)],
                "method" => "unit return current weighted by device rating; conductor self-impedance only",
                "thresholds" => Dict("dominant_return_share" => share_max))))
        hits["I.PROV.EARTH_RETURN_DOMINANT"] = dominant
    end

    # --- reactance of a neutral tie: capacitive, or tuned to the capacitance ---
    capacitive = [p for p in finite if p["terminal_role"] == "neutral" &&
                  p["x_ohm"] < -0.01 * p["impedance_ohm"]]
    if !isempty(capacitive)
        shown, labels = _earth_examples(capacitive)
        push!(findings, Finding(INFO, "I.PROV.EARTH_NEUTRAL_CAPACITIVE", :provenance, :network, nothing,
            "$(length(capacitive)) neutral earth tie(s) have a capacitive reactance ($labels). " *
            "An earthing reactor or arc-suppression coil is inductive; a negative " *
            "`x_neutral_*` or a positive shunt `B` on a neutral is usually a sign error.",
            Dict{String,Any}("n" => length(capacitive),
                "points" => [_earth_point_evidence(p, "r_ohm", "x_ohm") for p in shown])))
        hits["I.PROV.EARTH_NEUTRAL_CAPACITIVE"] = capacitive
    end
    band = num("resonance_band")
    resonant = Any[]
    for p in finite
        k = island(p["bus"])
        (k in source_islands || k in firm_islands) && continue
        p["charging_ratio"] === nothing && continue
        x = p["x_ohm"]; b = p["charging_ratio"] / p["impedance_ohm"]
        x > 0 && x >= abs(p["r_ohm"]) && b > 0 || continue
        1 / band <= x * b <= band && push!(resonant, p)
    end
    if !isempty(resonant)
        shown, labels = _earth_examples(resonant)
        push!(findings, Finding(INFO, "I.PROV.EARTH_NEAR_RESONANT", :provenance, :network, nothing,
            "$(length(resonant)) inductive earth tie(s) are tuned to within a factor $(band) of " *
            "the island's line capacitance ($labels), as an arc-suppression coil is. Voltages " *
            "to earth in such an island are sensitive to the line capacitance data and to " *
            "unbalance.",
            Dict{String,Any}("n" => length(resonant),
                "points" => [merge(_earth_point_evidence(p, "r_ohm", "x_ohm", "charging_ratio"),
                    Dict{String,Any}("tuning" => p["x_ohm"] * p["charging_ratio"] / p["impedance_ohm"]))
                    for p in shown],
                "thresholds" => Dict("resonance_band" => band))))
        hits["I.PROV.EARTH_NEAR_RESONANT"] = resonant
    end

    # --- the value has no effect: the island's only tie to the reference ---
    no_effect = [p for p in finite if p["regime"] == "single" &&
             earthed_in(island(p["bus"])) == Set([(p["bus"], p["terminal"])])]
    if !isempty(no_effect)
        shown, labels = _earth_examples(no_effect)
        push!(findings, Finding(INFO, "I.PROV.EARTH_VALUE_NO_EFFECT", :provenance, :network, nothing,
            "$(length(no_effect)) finite earth tie(s) are the only tie to the reference in their " *
            "island ($labels). No current can return through a single earth, so the " *
            "impedance value does not change a power-flow or OPF solution; it matters once " *
            "a second earth path is added.",
            Dict{String,Any}("n" => length(no_effect),
                "points" => [_earth_point_evidence(p, "nominal_v") for p in shown])))
        hits["I.PROV.EARTH_VALUE_NO_EFFECT"] = no_effect
    end
    hits
end

# ---------------------------------------------------------------------------
# Opt-in design-practice profiles
# ---------------------------------------------------------------------------

const _EARTH_BAND_POINT_QUANTITIES = ("impedance_ohm", "r_ohm", "nominal_tie_current_a",
    "nominal_tie_current_ratio", "conductor_ratio")
const _EARTH_BAND_SECTION_QUANTITIES = ("parallel_earth_ohm", "earth_return_share")
const _EARTH_BAND_ROLES = ("any", "source", "transformer", "customer", "network")

# The bands of the selected profile, checked, or `nothing` when none is
# selected. Throws an `ArgumentError` that names the offending key.
function _earthing_profile(cfg::AbstractDict)
    name = get(cfg, "profile", "")
    name isa AbstractString || throw(ArgumentError(
        "invalid BMOPFTools configuration:\n  - `provenance.earthing.profile` must be a string, got $(repr(name))"))
    isempty(name) && return nothing
    profiles = get(cfg, "profiles", Dict{String,Any}())
    profile = profiles isa AbstractDict ? get(profiles, name, nothing) : nothing
    profile isa AbstractDict || throw(ArgumentError(
        "invalid BMOPFTools configuration:\n  - `provenance.earthing.profile` names " *
        "$(repr(name)), which is not a table of `provenance.earthing.profiles` " *
        "(available: $(join(sort!(collect(string.(keys(profiles)))), ", ")))"))
    raw = get(profile, "bands", nothing)
    path = "provenance.earthing.profiles.$name.bands"
    bad(k, why) = throw(ArgumentError("invalid BMOPFTools configuration:\n  - `$path[$k]` $why"))
    raw isa AbstractVector && !isempty(raw) || throw(ArgumentError(
        "invalid BMOPFTools configuration:\n  - `$path` must be a non-empty array of tables"))
    bands = NamedTuple[]
    for (k, b) in enumerate(raw)
        b isa AbstractDict || bad(k, "must be a table")
        extra = setdiff(string.(keys(b)), ("scope", "role", "terminal_role", "quantity", "allowed",
            "v_min", "v_max", "resistive_only", "source"))
        isempty(extra) || bad(k, "has unknown key(s) $(join(sort!(extra), ", "))")
        scope = get(b, "scope", "point")
        scope in ("point", "section") || bad(k, "`scope` must be \"point\" or \"section\"")
        quantity = get(b, "quantity", nothing)
        quantity in (scope == "point" ? _EARTH_BAND_POINT_QUANTITIES : _EARTH_BAND_SECTION_QUANTITIES) ||
            bad(k, "`quantity` $(repr(quantity)) is not a $scope quantity")
        role = get(b, "role", "any")
        role in _EARTH_BAND_ROLES || bad(k, "`role` must be one of $(join(_EARTH_BAND_ROLES, ", "))")
        scope == "section" && role != "any" && bad(k, "a section band has no `role`")
        tr = get(b, "terminal_role", "neutral")
        tr in ("any", "neutral", "phase") || bad(k, "`terminal_role` must be any, neutral or phase")
        allowed = get(b, "allowed", nothing)
        allowed isa AbstractVector && !isempty(allowed) &&
            all(r -> r isa AbstractVector && length(r) == 2 && all(x -> x isa Real && !isnan(x), r) &&
                     r[1] <= r[2], allowed) ||
            bad(k, "`allowed` must be a non-empty array of [min, max] pairs")
        vmin = get(b, "v_min", 0.0); vmax = get(b, "v_max", Inf)
        vmin isa Real && vmax isa Real && 0 <= vmin <= vmax || bad(k, "needs 0 <= `v_min` <= `v_max`")
        resistive = get(b, "resistive_only", false)
        resistive isa Bool || bad(k, "`resistive_only` must be true or false")
        src = get(b, "source", "")
        src isa AbstractString || bad(k, "`source` must be a string")
        push!(bands, (scope=String(scope), role=String(role), terminal_role=String(tr),
            quantity=String(quantity), allowed=[(Float64(r[1]), Float64(r[2])) for r in allowed],
            v_min=Float64(vmin), v_max=Float64(vmax), resistive_only=resistive, source=String(src)))
    end
    (name=String(name), bands=bands)
end

"""
    _check_earth_profile!(findings, ep; cfg) -> Vector

Compare the earth points with the bands of the design-practice profile named
by `provenance.earthing.profile`, and raise `I.PROV.EARTH_OUTSIDE_PROFILE` for
the values outside them. With no profile selected (the default) nothing is
compared. A band is a statement of one practice, cited in its `source`; a
value outside it is not a classification of the earthing system.

`ep["profile"]` records the selected profile, whether it was `applied` or
`not_assessed` (the earth points could not be read), and how many values lie
outside it, so that a comparison that did not run is not mistaken for one
that found nothing.
"""
function _check_earth_profile!(findings::Vector{Finding}, ep::AbstractDict;
                               cfg::AbstractDict=_earthing_cfg())
    profile = _earthing_profile(cfg)
    out = Dict{String,Any}[]
    profile === nothing && return out
    applied = ep["status"] == "assessed"
    ep["profile"] = Dict{String,Any}("name" => profile.name,
        "status" => applied ? "applied" : "not_assessed", "n_outside" => 0)
    applied || return out
    inside(v, allowed) = any(r -> r[1] <= v <= r[2], allowed)
    section_levels = Dict(s["id"] => s["nominal_v_levels"] for s in ep["sections"])
    for band in profile.bands
        ranges = [[r[1], r[2]] for r in band.allowed]
        if band.scope == "point"
            for p in ep["points"]
                p["kind"] == "finite" || continue
                band.role == "any" || p["role"] == band.role || continue
                band.terminal_role == "any" || p["terminal_role"] == band.terminal_role || continue
                u0 = p["nominal_v"]
                u0 !== nothing && band.v_min <= u0 <= band.v_max || continue
                band.resistive_only && abs(p["x_ohm"]) > abs(p["r_ohm"]) && continue
                v = p[band.quantity]
                v === nothing && continue
                inside(v, band.allowed) && continue
                push!(out, Dict{String,Any}("scope" => "point", "bus" => p["bus"],
                    "terminal" => p["terminal"], "role" => p["role"], "nominal_v" => u0,
                    "quantity" => band.quantity, "value" => v, "allowed" => ranges,
                    "source" => band.source))
            end
        else
            for s in ep["sections"]
                levels = section_levels[s["id"]]
                isempty(levels) && continue
                band.v_min <= maximum(levels) <= band.v_max || continue
                v = s[band.quantity]
                v === nothing && continue
                inside(v, band.allowed) && continue
                push!(out, Dict{String,Any}("scope" => "section", "section" => s["id"],
                    "buses" => first(s["buses"], _EARTH_FINDING_EXAMPLES), "n_buses" => s["n_buses"],
                    "nominal_v" => maximum(levels), "quantity" => band.quantity, "value" => v,
                    "allowed" => ranges, "source" => band.source))
            end
        end
    end
    isempty(out) && return out
    ep["profile"]["n_outside"] = length(out)
    label(d) = d["scope"] == "point" ? "$(d["bus"]).$(d["terminal"])" : "section $(d["section"])"
    labels = join((label(d) * " ($(d["quantity"]) = $(round(d["value"]; sigdigits=4)))"
                   for d in first(out, 5)), ", ")
    length(out) > 5 && (labels *= ", …")
    push!(findings, Finding(INFO, "I.PROV.EARTH_OUTSIDE_PROFILE", :provenance, :network, nothing,
        "$(length(out)) earth value(s) are outside the bands of the configured design-practice " *
        "profile `$(profile.name)`: $labels. Each band cites its source in the detail. Check " *
        "the value, or the choice of profile if the network follows another practice.",
        Dict{String,Any}("profile" => profile.name, "n" => length(out),
            "values" => first(out, _EARTH_FINDING_EXAMPLES))))
    out
end
