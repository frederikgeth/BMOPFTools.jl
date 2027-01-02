# analysis/load_placement.jl
#
# Whether the loads of a case sit on too few buses while service ends nearby are
# empty, as a conversion that places each customer at the nearest known point
# leaves them.
#
# The check works on the low-voltage areas of `_service_area_index`
# (service_areas.jl). That index collapses closed switches and zero-impedance
# lines, drops neutral-only branches and keeps neutral earths apart from
# equipment. This file adds what a count of empty ends needs beyond it:
#
#   1. pass-through nodes without equipment are contracted, so that the pieces a
#      line is drawn in do not matter;
#   2. chains of at most `_PLACEMENT_TIE_M` are collapsed, and step 1 repeated.
#      The order matters: step 2 sees the length of the whole chain;
#   3. both buses of an open switch count as equipped.
#
# The verdict is one per network. Areas are too small to be judged one by one.

# Rules of the graph and of the service ends. They define what is counted, so
# they are not settings; the settings are in [provenance.load_placement].
const _PLACEMENT_TIE_M = 0.5                # a chain up to this length holds one point
const _PLACEMENT_LENGTH_RTOL = 1e-9         # rounding of a sum of lengths, which depends on its order
const _PLACEMENT_END_MIN_LOADED = 20        # loaded ends needed to learn what a service line looks like
const _PLACEMENT_END_QUANTILE = 0.05        # an empty end is at least as long as this quantile of loaded ones
const _PLACEMENT_END_CODE_SHARE = 0.02      # and has a line code that this share of loaded ends uses
const _PLACEMENT_NEXT_END_MAX_M = 2000.0    # a farther next end does not count toward the usual spacing
const _PLACEMENT_AGGREGATE_RATIO = 0.25     # fewer customers per service end: one load stands for the area
const _PLACEMENT_EVERY_BUS_SHARE = 0.9      # share of inner nodes with a load in an area loaded at every bus ...
const _PLACEMENT_EVERY_BUS_LOADS = 0.2      # ... which hold at least this share of its load buses
const _PLACEMENT_EQUAL_POWER_RTOL = 1e-3    # single-phase records of one three-phase customer have equal power
const _PLACEMENT_SEARCH_NODES = 500         # nodes looked at around one bus; keeps the work linear
const _PLACEMENT_AREA_WITNESSES = 20        # areas listed in a Finding ...
const _PLACEMENT_BUS_WITNESSES = 10         # ... and buses listed per area
# Regions in which one connection commonly serves two customers (looped services).
const _PLACEMENT_LOOPED_REGIONS = ("GB",)

# One low-voltage area after normalization. `adj[i][j]` is the length to neighbor
# `j` and the line code of the segment at `i`.
struct _PlacementArea
    area::Int                                          # number in the service-area index
    buses::Vector{Vector{Int}}                         # bus numbers per node
    adj::Vector{Dict{Int,Tuple{Float64,String}}}
    busbar::BitVector                                  # a transformer winding or a source is connected
    equipped::BitVector                                # equipment other than loads
    undetermined::BitVector                            # only a shunt that may be a neutral earth
    customers::Vector{Int}
end

function _placement_config(config)
    cfg = _config_check_numbers(_config_section(config, "provenance", "load_placement"),
        "provenance.load_placement";
        counts = ("min_load_buses", "min_paired_buses", "aggregate_areas_min"),
        nonnegative = ("spacing_factor", "radius_min_m", "radius_max_m", "end_length_min_m"),
        fractions = ("reference_share", "reference_share_mains", "reference_share_looped",
                     "significance_level", "shared_share_min", "aggregate_end_share_min",
                     "undetermined_load_share_max"))
    cfg["radius_min_m"] <= cfg["radius_max_m"] || throw(ArgumentError(
        "`provenance.load_placement.radius_min_m` must not exceed `radius_max_m`"))
    _config_check_country(cfg["region"], "provenance.load_placement.region")
    cfg["region"] = _effective_region(config, "load_placement").region
    cfg
end

# Buses of the open switches of the case. A switch end is a point of the network
# even where nothing else is connected.
function _open_switch_buses(net, bus_index)
    out = Set{Int}()
    switches = get(net, "switch", nothing)
    switches isa AbstractDict || return out
    for (id, sw) in switches
        sw isa AbstractDict && _ybus_switch_is_open(id, sw) || continue
        for key in ("bus_from", "bus_to")
            b = get(sw, key, nothing)
            i = b isa AbstractString ? get(bus_index, b, 0) : 0
            i == 0 || push!(out, i)
        end
    end
    out
end

# Total nominal power of a load record, or NaN when it cannot be read.
function _placement_power(load)
    p = load isa AbstractDict ? get(load, "p_nom", nothing) : nothing
    p isa Real && return Float64(p)
    p isa AbstractVector && all(x -> x isa Real, p) ? Float64(sum(p; init=0.0)) : NaN
end

# Customers behind the load records `ids` of one node: one per record, except
# that (1) a record with negative power next to one with positive power on the
# same terminals is the production of a customer already counted, and (2) records
# on three different sets of terminals with the same powers on each are
# three-phase customers stored phase by phase.
function _placement_customers(loads, ids)
    if length(ids) > 1
        terminals(id) = sort!(string.(_terminal_list(get(loads[id], "terminal_map", nothing))))
        consuming = Set(terminals(id) for id in ids if _placement_power(loads[id]) > 0)
        ids = [id for id in ids if !(_placement_power(loads[id]) < 0 && terminals(id) in consuming)]
    end
    n = length(ids)
    n >= 3 && n % 3 == 0 || return n
    by_terminals = Dict{Vector{String},Vector{Float64}}()
    for id in ids
        map_ = _terminal_list(get(loads[id], "terminal_map", nothing))
        isempty(map_) && return n
        push!(get!(() -> Float64[], by_terminals, sort!(string.(map_))), _placement_power(loads[id]))
    end
    length(by_terminals) == 3 || return n
    a, b, c = sort!.(collect(values(by_terminals)))
    same(x, y) = length(x) == length(y) &&
        all(((p, q),) -> isapprox(p, q; rtol=_PLACEMENT_EQUAL_POWER_RTOL), zip(x, y))
    same(a, b) && same(a, c) ? n ÷ 3 : n
end

# Remove nodes that are not `fixed` and have exactly two neighbors, joining the
# neighbors by the sum of the lengths. A node whose neighbors are already joined
# stays: removing it could turn a ring into an end.
function _contract_pass_through!(adj, fixed, alive, work)
    queue = [i for i in reverse(eachindex(adj)) if alive[i] && !fixed[i] && length(adj[i]) == 2]
    while !isempty(queue)
        x = pop!(queue)
        work[] += 1
        alive[x] && length(adj[x]) == 2 || continue
        (a, (la, _)), (b, (lb, _)) = adj[x]
        haskey(adj[a], b) && continue
        adj[a][b] = (la + lb, adj[a][x][2]); adj[b][a] = (la + lb, adj[b][x][2])
        delete!(adj[a], x); delete!(adj[b], x); empty!(adj[x]); alive[x] = false
    end
end

# Join the nodes that chains of at most `_PLACEMENT_TIE_M` hold together. Returns
# the group of each remaining node and the adjacency of the groups.
function _collapse_short_chains(adj, alive, work)
    ds = _DisjointSets(findall(alive))
    for a in findall(alive), (b, (len, _)) in adj[a]
        work[] += 1
        len <= _PLACEMENT_TIE_M * (1 + _PLACEMENT_LENGTH_RTOL) && _ds_union!(ds, max(a, b), min(a, b))
    end
    number = Dict{Int,Int}(); group = zeros(Int, length(adj))
    for i in findall(alive)
        group[i] = get!(() -> length(number) + 1, number, _ds_find!(ds, i))
    end
    joined = [Dict{Int,Tuple{Float64,String}}() for _ in 1:length(number)]
    for a in findall(alive), (b, edge) in adj[a]
        g, h = group[a], group[b]
        g == h || (joined[g][h] = min(edge, get(joined[g], h, edge)))
    end
    group, joined
end

# Normalized area `a`, or `nothing` when a line in it has no length. `lines` are
# the branches of the area.
function _placement_area(ix, loads, linecodes, a, lines, open_ends, work)
    nodes = ix.area_nodes[a]
    local_of = Dict(k => i for (i, k) in enumerate(nodes))
    adj = [Dict{Int,Tuple{Float64,String}}() for _ in nodes]
    for br in lines
        work[] += 1
        i, j = local_of[ix.node_of[br.a]], local_of[ix.node_of[br.b]]
        i == j && continue
        isnan(br.length) && return nothing
        edge = (br.length, get(linecodes, br.id, ""))
        for (x, y) in ((i, j), (j, i))
            adj[x][y] = min(edge, get(adj[x], y, edge))
        end
    end
    supply = [_service_kind("transformer"), _service_kind("voltage_source")]
    load = _service_kind("load"); shunt = _service_kind("shunt")
    count_of(kinds, members) = sum(ix.equipment[k, i] for k in kinds, i in members)
    others = setdiff(eachindex(_SERVICE_EQUIPMENT), load)
    members = ix.node_buses[nodes]
    busbar = [count_of(supply, m) > 0 for m in members]
    open_shunts = [sum(ix.undetermined_shunts[i] for i in m) for m in members]
    held = [count_of(others, m) - s > 0 || any(in(open_ends), m) for (m, s) in zip(members, open_shunts)]
    loaded = [count_of(load, m) > 0 for m in members]

    alive = trues(length(nodes))
    _contract_pass_through!(adj, held .| loaded .| (open_shunts .> 0), alive, work)
    group, adj = _collapse_short_chains(adj, alive, work)
    n = length(adj)
    any_in(flags) = (out = falses(n); foreach(i -> group[i] > 0 && flags[i] && (out[group[i]] = true), eachindex(group)); out)
    busbar, held, open_, loaded = any_in(busbar), any_in(held), any_in(open_shunts .> 0), any_in(loaded)
    buses = [Int[] for _ in 1:n]
    for (i, g) in enumerate(group)
        g == 0 || append!(buses[g], members[i])
    end
    alive = trues(n)
    _contract_pass_through!(adj, held .| loaded .| open_, alive, work)
    keep = findall(alive); number = zeros(Int, n); number[keep] = eachindex(keep)
    records(m) = String[id for i in m for id in ix.load_ids[i]]
    _PlacementArea(a, sort!.(buses[keep]),
        [Dict(number[j] => edge for (j, edge) in adj[i]) for i in keep],
        busbar[keep], held[keep], open_[keep] .& .!held[keep],
        [_placement_customers(loads, records(buses[i])) for i in keep])
end

# Loads on low-voltage areas and on those that could not be judged, and the
# normalized areas.
function _placement_areas(net, ix)
    records(kind) = (t = get(net, kind, nothing); t isa AbstractDict ? t : Dict{String,Any}())
    loads = records("load"); work = Ref(0)
    code(l) = (c = l isa AbstractDict ? get(l, "linecode", nothing) : nothing; c isa AbstractString ? String(c) : "")
    linecodes = Dict{String,String}(string(id) => code(l) for (id, l) in records("line"))
    lines = [eltype(ix.branches)[] for _ in ix.area_nodes]
    for br in ix.branches
        br.kind == "line" && push!(lines[_bus_area(ix, br.a)], br)
    end
    open_ends = _open_switch_buses(net, ix.bus_index)
    areas = _PlacementArea[]
    left_out = Dict(why => (loads=0, buses=0) for why in ("no_nominal_voltage", "line_without_length"))
    n_higher = 0; line_length = 0.0; n_gaps = 0        # gaps between the load points of an area
    for a in eachindex(ix.area_nodes)
        buses = [i for k in ix.area_nodes[a] for i in ix.node_buses[k]]
        n_loads = sum(length(ix.load_ids[i]) for i in buses)
        volts = ix.area_voltage[a][1]
        area = nothing
        if volts !== nothing
            _voltage_band(volts) == "LV" || (n_higher += n_loads; continue)
            area = _placement_area(ix, loads, linecodes, a, lines[a], open_ends, work)
        end
        if area !== nothing
            push!(areas, area)
            points = count(k -> any(i -> !isempty(ix.load_ids[i]), ix.node_buses[k]), ix.area_nodes[a])
            points > 1 && (n_gaps += points - 1; line_length += sum(br -> br.length, lines[a]; init=0.0))
        elseif n_loads > 0
            why = volts === nothing ? "no_nominal_voltage" : "line_without_length"
            old = left_out[why]
            left_out[why] = (loads = old.loads + n_loads,
                buses = old.buses + count(i -> !isempty(ix.load_ids[i]), buses))
        end
    end
    records_per_customer = _placement_records_per_customer!(areas)
    (; areas, left_out, n_higher, records_per_customer, line_length, n_gaps, work)
end

# When at least half of the load buses hold the same number of records, that
# many records stand for one customer: consumption and production kept apart, or
# the two legs of a split-phase service.
function _placement_records_per_customer!(areas)
    held = Dict{Int,Int}()
    for a in areas, c in a.customers
        c > 0 && (held[c] = get(held, c, 0) + 1)
    end
    isempty(held) && return 1
    n, records = maximum((n, c) for (c, n) in held)
    2n >= sum(values(held)) && records > 1 || return 1
    foreach(a -> a.customers .= cld.(a.customers, records), areas)
    records
end

# Service ends per area. An end is a node with one neighbor that is not a busbar.
# One with a load is a service end. One without is, when nothing else is
# connected and its line looks like a service: not a drawing stub, and not of a
# code that the loaded ends hardly use.
function _placement_ends(areas, cfg; undetermined_is_empty)
    is_end(a, i) = length(a.adj[i]) == 1 && !a.busbar[i]
    last_line(a, i) = only(values(a.adj[i]))
    lengths = Float64[]; codes = Dict{String,Int}()
    for a in areas, i in eachindex(a.customers)
        is_end(a, i) && a.customers[i] > 0 || continue
        len, code = last_line(a, i)
        push!(lengths, len); codes[code] = get(codes, code, 0) + 1
    end
    n = length(lengths); shortest = Float64(cfg["end_length_min_m"])
    by_code = n >= _PLACEMENT_END_MIN_LOADED
    by_code && (shortest = max(shortest, Statistics.quantile(lengths, _PLACEMENT_END_QUANTILE)))
    looks_like_service((len, code)) = len >= shortest * (1 - _PLACEMENT_LENGTH_RTOL) &&
        (!by_code || get(codes, code, 0) >= _PLACEMENT_END_CODE_SHARE * n)
    free(a, i) = !a.equipped[i] && (undetermined_is_empty || !a.undetermined[i])
    [BitVector(is_end(a, i) && (a.customers[i] > 0 || (free(a, i) && looks_like_service(last_line(a, i))))
               for i in eachindex(a.customers)) for a in areas]
end

# Distance from every service end to the next one along the network, in one
# search from all ends at once: each node keeps the two nearest different ends.
function _placement_spacings(a, ends, work)
    nearest = [Tuple{Float64,Int}[] for _ in ends]
    heap = Tuple{Float64,Int,Int}[]
    foreach(i -> _reach_push!(heap, (0.0, i, i)), findall(ends))
    while !isempty(heap)
        d, i, from = _reach_pop!(heap)
        work[] += 1
        length(nearest[i]) < 2 && all(((_, f),) -> f != from, nearest[i]) || continue
        push!(nearest[i], (d, from))
        for (j, (len, _)) in a.adj[i]
            d + len <= _PLACEMENT_NEXT_END_MAX_M && _reach_push!(heap, (d + len, j, from))
        end
    end
    Float64[nearest[i][2][1] for i in findall(ends) if length(nearest[i]) == 2]
end

# What an area says about the placement of its loads, from counts alone.
function _placement_archetype(a, ends)
    n = sum(a.customers); m = count(ends)
    n == 0 && return "no_load"
    (sum(a.customers[a.busbar]; init=0) == n || n < _PLACEMENT_AGGREGATE_RATIO * m) && return "aggregate"
    inner = [i for i in eachindex(ends) if !ends[i] && !a.busbar[i] && length(a.adj[i]) > 1]
    loaded = count(i -> a.customers[i] > 0, inner)
    !isempty(inner) && loaded >= _PLACEMENT_EVERY_BUS_SHARE * length(inner) &&
        loaded >= _PLACEMENT_EVERY_BUS_LOADS * count(>(0), a.customers) && return "every_bus"
    m == 0 ? "no_service_ends" : "customer"
end

# Free ends within `radius` along the network, for each node of `from`, the
# nearest first. `near` holds the neighbors of each node by distance, so that a
# search takes them one at a time and a busbar with thousands of services costs
# no more than what is looked at.
function _free_ends_near(near, from, free, radius, work)
    truncated = 0
    limit = radius * (1 + _PLACEMENT_LENGTH_RTOL)
    found = map(from) do start
        out = Tuple{Int,Float64}[]; done = Set{Int}()
        heap = Tuple{Float64,Int,Int,Int}[]          # distance, node, and the neighbor entry it came by
        base = Dict{Int,Float64}()
        function push_next!(i, k)
            k <= length(near[i]) || return
            len, j = near[i][k]
            base[i] + len <= limit && _reach_push!(heap, (base[i] + len, j, i, k))
        end
        settle!(i, d) = (push!(done, i); base[i] = d; push_next!(i, 1))
        settle!(start, 0.0)
        while !isempty(heap)
            d, j, i, k = _reach_pop!(heap)
            work[] += 1
            push_next!(i, k + 1)
            j in done && continue
            if length(done) >= _PLACEMENT_SEARCH_NODES
                truncated += 1
                break
            end
            free[j] && push!(out, (j, d))
            settle!(j, d)
        end
        out
    end
    found, truncated
end

# Largest number of buses that each get a free end of its own. `candidates[s]`
# lists the ends bus `s` can take. Returns the end of each bus, or 0. Nodes of a
# failed search are left out of later ones: they cannot lead to a free end.
function _largest_pairing(candidates, n_ends, work)
    end_of = zeros(Int, length(candidates)); taken_by = zeros(Int, n_ends)
    for (s, ends) in enumerate(candidates)
        k = findfirst(e -> taken_by[e] == 0, ends)
        k === nothing || (end_of[s] = ends[k]; taken_by[ends[k]] = s)
    end
    dead = falses(n_ends)
    for s in eachindex(candidates)
        end_of[s] == 0 || continue
        reached = Dict{Int,Int}(); queue = [s]; free_end = 0; at = 1      # end => bus it was reached from
        while at <= length(queue) && free_end == 0
            bus = queue[at]; at += 1
            for e in candidates[bus]
                work[] += 1
                (dead[e] || haskey(reached, e)) && continue
                reached[e] = bus
                taken_by[e] == 0 && (free_end = e; break)
                push!(queue, taken_by[e])
            end
        end
        if free_end == 0
            foreach(e -> dead[e] = true, keys(reached))
            continue
        end
        while free_end != 0
            bus = reached[free_end]
            given_up = end_of[bus]
            end_of[bus] = free_end; taken_by[free_end] = bus
            free_end = given_up
        end
    end
    end_of
end

# Pair the nodes `from` of an area with free ends: (node, end, distance).
# `allowed(node, end)` says which pairs may be formed.
function _placement_pairs(near, from, free, radius, work; allowed=(_, _) -> true)
    isempty(from) && return Tuple{Int,Int,Float64}[], 0
    found, truncated = _free_ends_near(near, from, free, radius, work)
    found = [filter(((e, _),) -> allowed(i, e), f) for (i, f) in zip(from, found)]
    end_of = _largest_pairing([first.(f) for f in found], length(free), work)
    pairs = [(from[s], e, f[findfirst(x -> x[1] == e, f)][2])
             for (s, (e, f)) in enumerate(zip(end_of, found)) if e != 0]
    pairs, truncated
end

# Chance of `n` or more buses out of `total` when each counts with probability
# `share`: the upper tail of the binomial distribution.
_binomial_tail(n, total, share) =
    n <= 0 ? 1.0 : n > total ? 0.0 : share <= 0 ? 0.0 : share >= 1 ? 1.0 : binomccdf(total, share, n - 1)

# All counts of the network for one reading of the undetermined shunts.
function _placement_evaluate(areas, cfg; undetermined_is_empty=false, work=Ref(0))
    ends = _placement_ends(areas, cfg; undetermined_is_empty)
    looped = any(r -> _type_region_applies(r, _canonical_region(cfg["region"])), _PLACEMENT_LOOPED_REGIONS)
    normal = looped ? 2 : 1
    spacings = Float64[s for (a, e) in zip(areas, ends) for s in _placement_spacings(a, e, work)]
    spacing = isempty(spacings) ? nothing : median(spacings)
    radius = clamp(spacing === nothing ? 0.0 : cfg["spacing_factor"] * spacing,
                   cfg["radius_min_m"], cfg["radius_max_m"])
    truncated = 0; none = Tuple{Int,Int,Float64}[]
    rows = map(zip(areas, ends)) do (a, e)
        kind = _placement_archetype(a, e)
        shared = [i for i in eachindex(e) if a.customers[i] > normal]
        assessed = kind in ("customer", "every_bus") && any(e)
        row = (; area=a, kind, assessed, n_ends=count(e), n_customers=sum(a.customers),
            n_empty=count(i -> e[i] && a.customers[i] == 0, eachindex(e)),
            n_load_buses=count(>(0), a.customers), shared,
            n_two_customer_ends=count(i -> e[i] && a.customers[i] == 2, eachindex(e)))
        assessed || return (; row..., any_pairs=none, pairs=none, mains_pairs=none, missed=0, mains_missed=0)
        free = BitVector(e[i] && a.customers[i] == 0 for i in eachindex(e))
        any(free) || return (; row..., any_pairs=none, pairs=none, mains_pairs=none, missed=0, mains_missed=0)
        near = [sort!([(len, j) for (j, (len, _)) in nb]) for nb in a.adj]
        # A looped service serves two customers through one end, and the second has
        # no end of its own. So two customers at an end count only with an empty end
        # that leaves the same point; without one they are taken as looped.
        leaves(i) = only(keys(a.adj[i]))
        allowed(i, end_) = !(e[i] && a.customers[i] == 2) || leaves(i) == leaves(end_)
        pairs, cut = _placement_pairs(near, shared, free, radius, work; allowed)
        any_pairs, _ = _placement_pairs(near, shared, free, radius, work)
        # A search that stopped early may have missed ends: at most this many pairs.
        unseen(from, found, cut) = cut == 0 ? 0 : min(length(from), count(free)) - length(found)
        truncated += cut
        missed = unseen(shared, pairs, cut)
        mains_pairs, mains_missed = pairs, missed
        if kind == "customer" && !looped
            # Loads on nodes that lines pass through or meet at count as well.
            mains = [i for i in eachindex(e) if a.customers[i] > normal ||
                     (a.customers[i] > 0 && length(a.adj[i]) > 1 && !a.busbar[i])]
            if length(mains) > length(shared)
                mains_pairs, cut = _placement_pairs(near, mains, free, radius, work; allowed)
                truncated += cut
                mains_missed = unseen(mains, mains_pairs, cut)
            end
        end
        (; row..., any_pairs, pairs, mains_pairs, missed, mains_missed)
    end
    judged = filter(r -> r.assessed, rows)
    total(f) = sum(f, judged; init=0)
    n_load_buses = total(r -> r.n_load_buses)
    exceeded(n, p) = n >= cfg["min_paired_buses"] && p <= cfg["significance_level"]
    function test(statistic, n, missed, reference)
        p = _binomial_tail(n, n_load_buses, reference)
        Dict{String,Any}("statistic" => statistic, "n" => n, "n_load_buses" => n_load_buses,
            "share" => n_load_buses == 0 ? nothing : n / n_load_buses, "reference_share" => reference,
            "p_value" => p, "exceeded" => exceeded(n, p),
            "n_at_most" => n + missed,
            "may_exceed" => exceeded(n + missed, _binomial_tail(n + missed, n_load_buses, reference)))
    end
    n_paired = total(r -> length(r.pairs))
    missed = total(r -> r.missed)
    tests = looped ? [test("paired_shared_buses", n_paired, missed, cfg["reference_share_looped"])] :
        [test("paired_shared_buses", n_paired, missed, cfg["reference_share"]),
         test("paired_shared_or_mains_buses", total(r -> length(r.mains_pairs)), total(r -> r.mains_missed),
              cfg["reference_share_mains"])]
    n_load_bearing = count(r -> r.n_customers > 0, rows)
    reason = n_load_bearing == 0 ? "no_low_voltage_load" :
        isempty(judged) ? "no_area_with_individual_customers" :
        n_load_buses < cfg["min_load_buses"] ? "too_few_load_buses" : nothing
    (; rows, judged, normal, looped, spacing, radius, truncated, tests, reason, n_load_buses, n_paired,
       n_shared=total(r -> length(r.shared)), n_any_paired=total(r -> length(r.any_pairs)),
       flagged=reason === nothing && any(t -> t["exceeded"], tests),
       may_flag=reason === nothing && any(t -> t["may_exceed"], tests))
end

"""
    _load_placement(net, ix, findings; config) -> Dict{String,Any}

Compare where the loads of the low-voltage areas sit with the service ends that
have none, on the service-area index `ix`. Returns the `"load_placement"` block of
[`service_area_analysis`](@ref).

`status` is `"assessed"`, `"inapplicable"` or `"indeterminate"`, with a
`reason` for the last two. Raises `I.PROV.LOAD_PLACEMENT`,
`I.PROV.LOAD_SHARED_BUSES`, `I.PROV.LOAD_RESOLUTION_MIXED`, or, when the case
does not state enough to decide, `W.PROV.LOAD_PLACEMENT_UNASSESSED`.
"""
function _load_placement(net, ix, findings; config=_DEFAULT_CONFIG)
    cfg = _placement_config(config)
    prepared = _placement_areas(net, ix)
    result = _placement_evaluate(prepared.areas, cfg; work=prepared.work)
    left_out = prepared.left_out
    n_left_out = sum(x -> x.loads, values(left_out)); buses_left_out = sum(x -> x.buses, values(left_out))
    n_low_voltage = sum(a -> sum(length(ix.load_ids[i]) for m in a.buses for i in m; init=0), prepared.areas; init=0)
    share_left_out = n_left_out == 0 ? 0.0 : n_left_out / (n_left_out + n_low_voltage)

    status, reason = result.reason === nothing ? ("assessed", nothing) : ("inapplicable", result.reason)
    n_open = sum(a -> count(i -> a.undetermined[i] && length(a.adj[i]) == 1 && a.customers[i] == 0,
                            eachindex(a.customers)), prepared.areas; init=0)
    # Load points closer than this on average collapse to one point: the lengths
    # are in another unit, or the case is a meter board and not a street.
    line_per_gap = prepared.n_gaps == 0 ? nothing : prepared.line_length / prepared.n_gaps
    if prepared.n_gaps >= cfg["min_load_buses"] && line_per_gap < _PLACEMENT_TIE_M
        status, reason = "indeterminate", "implausible_line_lengths"
    elseif n_left_out > 0 && result.n_load_buses + buses_left_out >= cfg["min_load_buses"] &&
            (result.reason !== nothing || share_left_out > cfg["undetermined_load_share_max"])
        status, reason = "indeterminate", "loads_left_out"
    elseif result.may_flag != result.flagged
        status, reason = "indeterminate", "search_limit_reached"
    elseif n_open > 0
        # The shunts leave open which ends are empty: decide only when it does not matter.
        other = _placement_evaluate(prepared.areas, cfg; undetermined_is_empty=true, work=prepared.work)
        other.flagged == result.flagged || ((status, reason) = ("indeterminate", "undetermined_shunts"))
    end
    out = _placement_record(ix, prepared, result, cfg)
    merge!(out, Dict{String,Any}("status" => status, "reason" => reason,
        "exceeds_reference" => status == "assessed" ? result.flagged : nothing,
        "n_loads_left_out" => n_left_out, "share_of_loads_left_out" => share_left_out,
        "loads_left_out" => Dict{String,Any}(why => x.loads for (why, x) in left_out),
        "line_length_per_load_point_m" => line_per_gap,
        "n_ends_with_undetermined_shunt" => n_open))
    status == "indeterminate" && _report_placement_unassessed!(findings, out)
    status == "assessed" && _report_placement!(findings, out, result, ix, cfg)
    out
end

# The smallest bus id of a node, among its loaded buses when it has any.
function _placement_bus(ix, members)
    loaded = [i for i in members if !isempty(ix.load_ids[i])]
    ix.buses[minimum(isempty(loaded) ? members : loaded)]
end

function _placement_record(ix, prepared, r, cfg)
    anchor(a) = ix.buses[minimum(i for k in ix.area_nodes[a.area] for i in ix.node_buses[k])]
    all_ends = sum(row -> row.n_ends, r.rows; init=0)
    kinds = ("customer", "every_bus", "aggregate", "no_service_ends", "no_load")
    of_kind(kind) = (row for row in r.rows if row.kind == kind)
    Dict{String,Any}(
        "region" => cfg["region"], "profile" => r.looped ? "looped_services" : "general",
        "general_limits_assumed" => isempty(cfg["region"]),
        "customers_per_connection" => r.normal,
        "records_per_customer" => prepared.records_per_customer,
        "significance_level" => cfg["significance_level"],
        "min_load_buses" => cfg["min_load_buses"], "min_paired_buses" => cfg["min_paired_buses"],
        "tests" => r.tests, "search_radius_m" => r.radius, "end_spacing_m" => r.spacing,
        "n_truncated_searches" => r.truncated,
        "n_areas" => Dict{String,Any}(k => count(_ -> true, of_kind(k)) for k in kinds),
        "n_areas_assessed" => length(r.judged),
        "n_load_buses" => r.n_load_buses, "n_shared_buses" => r.n_shared,
        "share_shared_buses" => r.n_load_buses == 0 ? nothing : r.n_shared / r.n_load_buses,
        "n_paired_buses" => r.n_paired, "n_shared_buses_without_free_end" => r.n_shared - r.n_any_paired,
        "n_two_customer_ends" => sum(row -> row.n_two_customer_ends, r.judged; init=0),
        "n_buses_taken_as_looped" => r.n_any_paired - r.n_paired,
        "n_customers" => sum(row -> row.n_customers, r.judged; init=0),
        "n_service_ends" => sum(row -> row.n_ends, r.judged; init=0),
        "n_empty_service_ends" => sum(row -> row.n_empty, r.judged; init=0),
        "share_of_ends_in_aggregate_areas" => all_ends == 0 ? nothing :
            sum(row -> row.n_ends, of_kind("aggregate"); init=0) / all_ends,
        "n_loads_above_low_voltage" => prepared.n_higher,
        "areas" => [Dict{String,Any}("anchor" => anchor(row.area), "kind" => row.kind,
            "assessed" => row.assessed, "n_customers" => row.n_customers,
            "n_load_buses" => row.n_load_buses, "n_service_ends" => row.n_ends,
            "n_empty_service_ends" => row.n_empty, "n_shared_buses" => length(row.shared),
            "n_paired_buses" => length(row.pairs), "n_paired_or_mains_buses" => length(row.mains_pairs))
            for row in r.rows])
end

# The areas with most of what `weight` counts, with bounded lists.
function _placement_witnesses(ix, out, r, weight, buses)
    order = sort!([k for (k, row) in enumerate(r.rows) if weight(row) > 0]; by = k -> (-weight(r.rows[k]), k))
    transformers = Dict{Int,Vector{String}}()
    for u in ix.units, a in unique!([_bus_area(ix, i) for (_, i) in u.sides if i != 0])
        push!(get!(() -> String[], transformers, a), u.id)
    end
    listed = map(Iterators.take(order, _PLACEMENT_AREA_WITNESSES)) do k
        row = r.rows[k]; units = get(transformers, row.area.area, String[]); entries = buses(row)
        merge(out["areas"][k], Dict{String,Any}(
            "transformers" => units[1:min(end, _PLACEMENT_BUS_WITNESSES)], "n_transformers" => length(units),
            "buses" => entries[1:min(end, _PLACEMENT_BUS_WITNESSES)], "n_buses_listed_from" => length(entries)))
    end
    Dict{String,Any}("areas" => listed, "n_areas_with_buses" => length(order),
        "areas_limit" => _PLACEMENT_AREA_WITNESSES, "buses_limit" => _PLACEMENT_BUS_WITNESSES)
end

_percent(x) = "$(round(100 * x; digits=1)) %"

function _report_placement!(findings, out, r, ix, cfg)
    base = Dict{String,Any}(k => v for (k, v) in out if k != "areas")
    report!(severity, code, message, detail) =
        push!(findings, Finding(severity, code, :provenance, :network, nothing, message, merge(base, detail)))
    n = r.n_load_buses
    several = r.normal == 1 ? "more than one customer" : "more than two customers"
    assumed = isempty(cfg["region"]) ? " No region is set (`provenance.region`), so the " *
        "check uses its general limits, which assume one customer per connection." : ""
    records = out["records_per_customer"] == 1 ? " Each load record counts as one customer." :
        " $(out["records_per_customer"]) load records count as one customer, because at least half of the load buses hold that many."

    if r.flagged
        t = first(t for t in r.tests if t["exceeded"])
        by_shared = t["statistic"] == "paired_shared_buses"
        who = by_shared ? "hold $several and can each" :
            "hold $several or lie on the mains, and can each"
        paired(row) = by_shared ? row.pairs : row.mains_pairs
        pairs_of(row) = [Dict{String,Any}("bus" => _placement_bus(ix, row.area.buses[s]),
                "n_customers" => row.area.customers[s], "free_end" => _placement_bus(ix, row.area.buses[e]),
                "distance_m" => d) for (s, e, d) in sort(paired(row); by = p -> (-row.area.customers[p[1]], p[1]))]
        report!(INFO, "I.PROV.LOAD_PLACEMENT",
            "$(t["n"]) of $n low-voltage load buses ($(_percent(t["share"]))) $who be paired with a service " *
            "end without a load of its own within $(round(r.radius; digits=1)) m along the network. That is " *
            "above the reference of $(_percent(t["reference_share"])) at the $(_percent(cfg["significance_level"])) " *
            "level of a binomial test. The pattern is consistent with loads assigned to the wrong connection " *
            "points, which would shift voltage drop and loading between services. Correct placements show it " *
            "too: with flats or vacant connections above ordinary rates, six or more services at one junction, " *
            "looped services, or several load records per customer, such as a controlled load or production. " *
            "The reference does not adapt to these.$assumed$records If loads were assigned by address or " *
            "position, check that step, starting with the areas in `detail[\"areas\"]`.",
            _placement_witnesses(ix, out, r, row -> length(paired(row)), pairs_of))
    end

    unpaired = r.n_shared - r.n_any_paired
    if unpaired > 0 && r.n_shared >= cfg["shared_share_min"] * n
        function shared_of(row)
            paired = Set(first.(row.any_pairs))
            [Dict{String,Any}("bus" => _placement_bus(ix, row.area.buses[i]), "n_customers" => row.area.customers[i])
             for i in sort(row.shared; by = i -> (-row.area.customers[i], i)) if !(i in paired)]
        end
        report!(INFO, "I.PROV.LOAD_SHARED_BUSES",
            "$(r.n_shared) of $n low-voltage load buses ($(_percent(r.n_shared / n))) hold $several, and " *
            "$unpaired of them cannot be paired with a free service end of their own nearby. Either the customers share " *
            "one connection, or their service lines are not in the model, which then leaves out the voltage " *
            "drop on them.$assumed$records",
            _placement_witnesses(ix, out, r, row -> row.assessed ? length(row.shared) - length(row.any_pairs) : 0, shared_of))
    end

    n_aggregate, n_customer = out["n_areas"]["aggregate"], out["n_areas"]["customer"]
    share = out["share_of_ends_in_aggregate_areas"]
    if n_customer > 0 && n_aggregate >= cfg["aggregate_areas_min"] && share !== nothing &&
            share >= cfg["aggregate_end_share_min"]
        loads_of(row) = [Dict{String,Any}("bus" => _placement_bus(ix, row.area.buses[i]),
                "n_customers" => row.area.customers[i])
            for i in sort!(findall(>(0), row.area.customers); by = i -> (-row.area.customers[i], i))]
        report!(INFO, "I.PROV.LOAD_RESOLUTION_MIXED",
            "$n_aggregate low-voltage areas have one or a few loads for the whole area, with " *
            "$(_percent(share)) of the service ends, and $n_customer have loads at individual connections. " *
            "Voltage drop and service loading are not comparable between the two groups: split the demand of " *
            "the first group over its connections, or leave it out of such a comparison.",
            _placement_witnesses(ix, out, r, row -> row.kind == "aggregate" ? row.n_ends : 0, loads_of))
    end
end

function _report_placement_unassessed!(findings, out)
    by = out["loads_left_out"]
    n_low = out["n_loads_left_out"]
    message = out["reason"] == "implausible_line_lengths" ?
        "The low-voltage lines are only $(round(out["line_length_per_load_point_m"]; sigdigits=2)) m long per " *
        "load point. Either `length`, which is in meters, was given in another unit such as kilometers, or the " *
        "case is a compact installation, such as a meter board, for which this check has no meaning." :
        out["reason"] == "search_limit_reached" ?
        "Around $(out["n_truncated_searches"]) bus(es) more than $_PLACEMENT_SEARCH_NODES points lie within " *
        "$(round(out["search_radius_m"]; digits=1)) m, and the search for a free service end stopped there. " *
        "Lower `provenance.load_placement.radius_max_m` for this network." :
        out["reason"] == "undetermined_shunts" ?
        "The answer depends on $(out["n_ends_with_undetermined_shunt"]) line end(s) with a shunt on one " *
        "terminal, where the case does not say whether that terminal is the neutral. Declare `terminal_conventions`." :
        "$n_low load(s) ($(_percent(out["share_of_loads_left_out"])) of those that may be at low voltage) had to be left out: " *
        "$(by["line_without_length"]) in areas with a line without a valid `length`, and " *
        "$(by["no_nominal_voltage"]) in areas without a single nominal voltage. Give every line a length, " *
        "and connect each area to a voltage source through transformers with rated voltages."
    push!(findings, Finding(WARNING, "W.PROV.LOAD_PLACEMENT_UNASSESSED", :provenance, :network, nothing,
        "Whether the loads sit on too few buses could not be decided. " * message,
        Dict{String,Any}(k => v for (k, v) in out if k != "areas")))
end
