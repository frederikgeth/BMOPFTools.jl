# analysis/transformer_downstream.jl
#
# Which side of a transformer is downstream, and what is connected there.
#
# The data model does not say which side supplies the other: `bus_from`, or
# winding 1, is only the first side listed. The supply side is therefore read
# from the network: with the transformer removed, a side whose connected
# component holds no source is downstream. A source is a voltage source; in a
# component without one, the generators and IBRs that can supply it stand in,
# unless the caller asks for voltage sources only.
#
# Asking that of every transformer by traversal costs transformers × network.
# Here one depth-first search per connected component answers it for all of
# them. Each transformer is a node of its own, joined to the bus of each of its
# windings, so "remove the transformer" means "remove one node". The search
# starts at a source bus where the component has one, so a part that a
# transformer cuts off is always a whole subtree, whose totals are accumulated
# once.

"""
    _transformer_downstream_index(net; stand_in_sources=true, banks=Dict(), bus_neutrals=false) -> NamedTuple

Depth-first search tree over buses and transformers, built once per analysis
run and queried by [`_transformer_downstream`](@ref). Buses are joined by lines
and closed switches; a neutral-only branch (see `_neutral_only_branch`), such
as a neutral bond beside a transformer, delivers no load and does not join. With
`bus_neutrals=true` the neutral that a bus names itself counts as well
(`_bus_neutral_only_branch`), as in the service areas.

Sources are the voltage sources. A connected component without one, such as an
islanded microgrid, takes its supplying units instead (see
`_supplies_island`); beside a voltage source those units are not sources. With
`stand_in_sources=false` only voltage sources count, in every component.

Units that `banks` (see `_transformer_bank_units`) places in one bank are one
node, joined to the supply bus and the secondary bus of the bank. By default each
unit is a node of its own, and the units of a bank are parallel paths.

Per node, `pre` is the visiting order, `last` the largest `pre` in its subtree
and `low` the smallest `pre` adjacent to its subtree. `load_va`, `gen_w` and
`n_sources` are subtree totals, and `n_customers` counts the loads, generators
and IBRs. `node_of` maps a bus to its node and `order`
lists the nodes as visited. `source_kinds` maps the root of each component to
the kinds of its sources. Time and memory are linear in the number of
buses, branches, windings and connected devices.
"""
function _transformer_downstream_index(net::Dict{String,Any}; stand_in_sources::Bool=true,
                                        banks=Dict{Tuple{String,String},Tuple{String,String,String}}(),
                                        bus_neutrals::Bool=false)
    node_of = Dict{String,Int}()
    adj = Vector{Int}[]
    new_node!() = (push!(adj, Int[]); length(adj))
    bus!(b) = get!(new_node!, node_of, String(b))
    join!(a, b) = (push!(adj[a], b); push!(adj[b], a))

    roles = _index_roles(net); buses = get(net, "bus", Dict())
    neutral_only(br) = bus_neutrals ? _bus_neutral_only_branch(br, roles, buses) : _neutral_only_branch(br, roles)
    for kind in ("line", "switch"), (_, br) in get(net, kind, Dict())
        kind == "switch" && get(br, "open_switch", false) && continue
        neutral_only(br) && continue
        f = get(br, "bus_from", nothing); t = get(br, "bus_to", nothing)
        (f isa AbstractString && t isa AbstractString) && join!(bus!(f), bus!(t))
    end

    # (subtype, id) => (node, [(side name, bus name, bus node)])
    Side = Tuple{String,String,Int}
    units = Dict{Tuple{String,String},Tuple{Int,Vector{Side}}}()
    bank_units = Dict{Tuple{String,String,String},Tuple{Int,Vector{Side}}}()
    xfmr = get(net, "transformer", Dict())
    for subtype in TRANSFORMER_SUBTYPES
        sub = get(xfmr, subtype, nothing)
        sub isa AbstractDict || continue
        for (id, t) in sub
            t isa AbstractDict || continue
            bank = get(banks, (subtype, string(id)), nothing)
            if bank !== nothing
                units[(subtype, string(id))] = get!(bank_units, bank) do
                    node = new_node!()
                    sides = Side[(name, b, bus!(b)) for (name, b) in zip(("from", "to"), bank[1:2])]
                    foreach(((_, _, b),) -> join!(node, b), sides)
                    (node, sides)
                end
                continue
            end
            node = new_node!()
            sides = Side[(name, bus, bus!(bus)) for (name, bus) in _transformer_sides(subtype, t)]
            for (_, _, b) in sides
                join!(node, b)
            end
            units[(subtype, string(id))] = (node, sides)
        end
    end

    # Bus totals. A record whose powers cannot be summed counts as NaN, so it
    # shows only in the estimate of a transformer that has it downstream.
    source_nodes = Int[]; supplying = Tuple{Int,String}[]
    placed(family) = ((bus!(d["bus"]), d) for (_, d) in get(net, family, Dict())
                      if d isa AbstractDict && get(d, "bus", nothing) isa AbstractString)
    for (b, _) in placed("voltage_source")
        push!(source_nodes, b)
    end
    profiles = get(net, "control_profile", Dict())
    for family in (stand_in_sources ? ("generator", "ibr") : ()), (b, d) in placed(family)
        _supplies_island(d, profiles) && push!(supplying, (b, family))
    end
    loads = [(b, _or_nan(() -> _load_apparent_power(d))) for (b, d) in placed("load")]
    gens = vcat([(b, _or_nan(() -> sum(Float64.(get(d, "p_max", Float64[]))))) for (b, d) in placed("generator")],
                [(b, _or_nan(() -> _ibr_unit_active_capacity(d))) for (b, d) in placed("ibr")])
    n = length(adj)
    load_va = zeros(n); gen_w = zeros(n); n_sources = zeros(Int, n)
    for (b, s) in loads; load_va[b] += s; end
    for (b, p) in gens; gen_w[b] += p; end
    n_customers = zeros(Int, n)
    for list in (loads, gens), (b, _) in list; n_customers[b] += 1; end

    pre = zeros(Int, n); parent = zeros(Int, n); root = zeros(Int, n)
    order = Int[]; next = ones(Int, n)
    work = Ref(0)   # edges examined plus sides queried, for the scaling test
    for start in Iterators.flatten((source_nodes, first.(supplying), values(node_of)))
        pre[start] == 0 || continue
        push!(order, start); pre[start] = length(order); root[start] = start
        stack = [start]
        while !isempty(stack)
            v = stack[end]
            if next[v] > length(adj[v])
                pop!(stack)
                continue
            end
            w = adj[v][next[v]]; next[v] += 1; work[] += 1
            pre[w] == 0 || continue
            push!(order, w); pre[w] = length(order)
            parent[w] = v; root[w] = start
            push!(stack, w)
        end
    end

    source_kinds = Dict{Int,Vector{String}}()
    for b in source_nodes
        n_sources[b] += 1; source_kinds[root[b]] = ["voltage_source"]
    end
    for (b, family) in supplying
        kinds = get!(() -> String[], source_kinds, root[b])
        "voltage_source" in kinds && continue
        n_sources[b] += 1; family in kinds || push!(kinds, family)
    end

    # A child comes after its parent in `order`, so one reverse sweep finishes
    # every subtree before its parent reads it.
    last = copy(pre); low = copy(pre)
    for v in Iterators.reverse(order)
        for w in adj[v]
            work[] += 1
            low[v] = min(low[v], pre[w])
        end
        p = parent[v]
        p == 0 && continue
        last[p] = max(last[p], last[v]); low[p] = min(low[p], low[v])
        load_va[p] += load_va[v]; gen_w[p] += gen_w[v]; n_sources[p] += n_sources[v]
        n_customers[p] += n_customers[v]
    end
    (; units, node_of, order, pre, last, low, parent, root, load_va, gen_w, n_sources, n_customers, source_kinds, work)
end

"""
    _transformer_downstream(net, subtype, id) -> NamedTuple

What transformer `id` separates from the source, found by removing it
from the bus graph:

- `separated` — the sides are at different buses and no two of those buses stay
  connected without it.
- `reason` — `nothing` when a downstream part exists, otherwise why not:
  - `"no_source"`: no side reaches a source;
  - `"same_bus"`: every side is on one bus, so there is nothing to separate;
  - `"multiple_sources"`: the parts left without it hold a source in more than
    one place;
  - `"parallel_path"`: another path joins the source side to a further side.

  The first that applies is given, so the answer does not depend on which
  source the search started from.
- `sides`, `buses` — the downstream sides (`"from"`, `"to"`, or `"winding_k"`
  of an `n_winding` unit) and their buses.
- `source_kinds` — the kinds of source that oriented the answer:
  `["voltage_source"]`, or `"generator"` and `"ibr"` where the connected
  component has no voltage source; empty for `"no_source"`.
- `load_va`, `gen_w` — the sum of the nominal apparent powers of the loads, and
  the declared active capacity of the generators and IBRs, in the downstream
  parts. Sides that share a part count it once.
- `n_customers` — the number of loads, generators and IBRs in those parts, also
  beyond further transformers.
- `parts` — the index node at the top of each downstream part.

A caller passes an index instead of `net` to ask about many transformers without
an active analysis memo, to read `parts`, or to count voltage sources only
(`stand_in_sources=false`); generators and IBRs then never stand in, and
`source_kinds` never names them.

Beside a voltage source, generators and IBRs are not sources: a part that holds
only those is downstream.
"""
_transformer_downstream(net::Dict{String,Any}, subtype::AbstractString, id::AbstractString) =
    _transformer_downstream(_memoized(() -> _transformer_downstream_index(net),
                                      :transformer_downstream, net), subtype, id)

# The index of the service areas: a bank of single-phase units is one transformer,
# and the neutral that a bus names itself is honored.
_transformer_bank_downstream_index(net::Dict{String,Any}) =
    _memoized(() -> _transformer_downstream_index(net; banks=_transformer_bank_units(net), bus_neutrals=true),
              :transformer_bank_downstream, net)

function _transformer_downstream(ix::NamedTuple, subtype::AbstractString, id::AbstractString)
    node, sides = ix.units[(subtype, id)]
    ix.work[] += length(sides)

    # The search enters the unit from one bus and leaves it into subtrees. A
    # subtree with no edge to an earlier node than the unit is cut off by it.
    entry = ix.parent[node]
    cut = unique(b for (_, _, b) in sides if ix.parent[b] == node && ix.low[b] >= ix.pre[node])
    part(b) = findfirst(c -> ix.pre[c] <= ix.pre[b] <= ix.last[c], cut)
    part_of = [part(b) for (_, _, b) in sides]

    entry_side_joined = isempty(cut) ||
        any(k -> part_of[k] === nothing && sides[k][3] != entry, eachindex(sides))
    # Two sides in one cut-off part, at different buses, are joined beyond it.
    cut_side_joined = any(k -> part_of[k] !== nothing && sides[k][3] != cut[part_of[k]], eachindex(sides))

    reason = entry == 0 || ix.n_sources[ix.root[node]] == 0 ? "no_source" :
        allequal(b for (_, _, b) in sides) ? "same_bus" :
        any(c -> ix.n_sources[c] > 0, cut) ? "multiple_sources" :
        entry_side_joined ? "parallel_path" : nothing
    down = reason === nothing ? [k for k in eachindex(sides) if part_of[k] !== nothing] : Int[]
    (separated = !(entry_side_joined || cut_side_joined),
     reason = reason,
     sides = String[sides[k][1] for k in down],
     buses = sort!(unique!(String[sides[k][2] for k in down])),
     source_kinds = entry == 0 ? String[] : get(ix.source_kinds, ix.root[node], String[]),
     load_va = reason === nothing ? sum(ix.load_va[c] for c in cut) : nothing,
     gen_w = reason === nothing ? sum(ix.gen_w[c] for c in cut) : nothing,
     n_customers = reason === nothing ? sum(ix.n_customers[c] for c in cut) : nothing,
     parts = reason === nothing ? cut : Int[])
end

# Named sides of a transformer with a bus reference, in winding order.
function _transformer_sides(subtype, t)::Vector{Tuple{String,String}}
    subtype in WINDING_LIST_SUBTYPES && return [("winding_$k", String(w.bus))
        for (k, w) in enumerate(_nw_windings(t)) if !isempty(w.bus)]
    [(name, String(t[key])) for (name, key) in (("from", "bus_from"), ("to", "bus_to"))
     if get(t, key, nothing) isa AbstractString]
end

# Whether a generator or IBR stands in for a missing voltage source: its power
# can move (the rule by which the OPF accepts an island as supplied), or it is
# declared grid-forming. A record that cannot be read does not.
function _supplies_island(d, profiles)::Bool
    get(d, "grid_forming", false) === true && return true
    try
        unread(x) = x isa Real && isnan(x)
        any(f -> any(unread, get(d, f, ())), ("p_min", "p_max", "q_min", "q_max")) && return false
        _can_supply(d, profiles)
    catch err
        err isa InterruptException && rethrow()
        false
    end
end

_load_apparent_power(l) = hypot(sum(Float64.(get(l, "p_nom", Float64[]))),
                                sum(Float64.(get(l, "q_nom", Float64[]))))

function _or_nan(f)::Float64
    try
        f()
    catch err
        err isa InterruptException && rethrow()
        NaN
    end
end
