# Throwaway prototype for the load-placement study. Not package code.
# Uses BMOPFTools only to read cases and to assign voltage levels.
module LPD
using BMOPFTools, Statistics, Random

export extract, areas, stats, isend, isleaf, leaflen, customers, relocate

const LV_MAX_LN = 1000 / sqrt(3)      # phase-to-reference limit of low voltage, V

struct Edge
    a::Int; b::Int
    len::Float64          # m, NaN when absent
    kind::Symbol          # :line, :closed, :open, :neutral
    nph::Int
    code::String
end
struct Load
    bus::Int; phases::Vector{String}; p::Float64; q::Float64; id::String
end
"Compact, integer-indexed copy of a case."
mutable struct Case
    name::String
    buses::Vector{String}
    volt::Vector{Float64}             # NaN = undetermined
    lon::Vector{Float64}; lat::Vector{Float64}
    edges::Vector{Edge}
    xfmr::Vector{NamedTuple{(:hv, :lv, :s, :kind),Tuple{Int,Int,Float64,String}}}
    loads::Vector{Load}
    inj::Vector{Int}                  # generator and ibr buses
    src::Vector{Int}
    earth::Vector{Int}                # buses with a neutral-to-earth shunt
    othershunt::Vector{Int}
    nterm::Vector{Int}
end

num(x) = x isa Number ? Float64(x) : x isa AbstractVector ? sum(Float64.(x); init=0.0) : 0.0

function extract(net::Dict{String,Any}, name)
    vl = voltage_level_analysis(net, BMOPFTools.Finding[])
    vmap = get(vl, "bus_voltage_map", Dict{String,Float64}())
    roles = BMOPFTools._index_roles(net)
    ids = sort!(collect(keys(net["bus"])))
    ix = Dict(b => i for (i, b) in enumerate(ids))
    neutral = Set(string.(get(get(net, "terminal_conventions", Dict()), "neutral", ["n", "4", "N"])))
    push!(neutral, "n")
    coord(b, ks) = (d = net["bus"][b]; for k in ks; haskey(d, k) && d[k] isa Number && return Float64(d[k]); end; NaN)
    lon = [coord(b, ("longitude", "x")) for b in ids]; lat = [coord(b, ("latitude", "y")) for b in ids]
    E = Edge[]
    ph(l) = count(t -> !(string(t) in neutral), get(l, "terminal_map_from", Any[]))
    for (id, l) in get(net, "line", Dict())
        a = get(ix, get(l, "bus_from", ""), 0); b = get(ix, get(l, "bus_to", ""), 0)
        (a == 0 || b == 0 || a == b) && continue
        kind = BMOPFTools._neutral_only_branch(l, roles) ? :neutral : :line
        push!(E, Edge(a, b, Float64(get(l, "length", NaN)), kind, ph(l), string(get(l, "linecode", ""))))
    end
    for (id, l) in get(net, "switch", Dict())
        a = get(ix, get(l, "bus_from", ""), 0); b = get(ix, get(l, "bus_to", ""), 0)
        (a == 0 || b == 0 || a == b) && continue
        kind = BMOPFTools._neutral_only_branch(l, roles) ? :neutral : get(l, "open_switch", false) ? :open : :closed
        push!(E, Edge(a, b, 0.0, kind, ph(l), "switch"))
    end
    X = NamedTuple{(:hv, :lv, :s, :kind),Tuple{Int,Int,Float64,String}}[]
    for (sub, d) in get(net, "transformer", Dict()), (id, t) in d
        if sub == "n_winding"
            ws = get(t, "windings", Any[]); bs = [get(ix, get(w, "bus", ""), 0) for w in ws]
            s = isempty(ws) ? NaN : num(get(ws[1], "s_rating", get(t, "s_rating", NaN)))
            for j in 2:length(bs); push!(X, (hv=bs[1], lv=bs[j], s=s, kind=sub)); end
        else
            a = get(ix, get(t, "bus_from", ""), 0); b = get(ix, get(t, "bus_to", ""), 0)
            (a == 0 || b == 0) && continue
            va = get(vmap, ids[a], NaN); vb = get(vmap, ids[b], NaN)
            va < vb && ((a, b) = (b, a))
            push!(X, (hv=a, lv=b, s=num(get(t, "s_rating", NaN)), kind=sub))
        end
    end
    L = Load[]
    for (id, l) in get(net, "load", Dict())
        b = get(ix, get(l, "bus", ""), 0); b == 0 && continue
        phs = sort!([string(t) for t in get(l, "terminal_map", Any[]) if !(string(t) in neutral)])
        push!(L, Load(b, phs, num(get(l, "p_nom", 0.0)), num(get(l, "q_nom", 0.0)), id))
    end
    sort!(L; by=l -> l.id)
    busof(c) = [ix[v["bus"]] for v in values(get(net, c, Dict())) if haskey(ix, get(v, "bus", ""))]
    earth = Int[]; other = Int[]
    for s in values(get(net, "shunt", Dict()))
        b = get(ix, get(s, "bus", ""), 0); b == 0 && continue
        push!(all(t -> string(t) in neutral, get(s, "terminal_map", Any[])) ? earth : other, b)
    end
    Case(name, ids, [get(vmap, b, NaN) for b in ids], lon, lat, E, X, L,
         vcat(busof("generator"), busof("ibr")), busof("voltage_source"), earth, other,
         [length(get(net["bus"][b], "terminal_names", Any[])) for b in ids])
end

# --- union-find -----------------------------------------------------------
find!(p, i) = (while p[i] != i; p[i] = p[p[i]]; i = p[i]; end; i)
unite!(p, a, b) = (a = find!(p, a); b = find!(p, b); a == b || (p[max(a, b)] = min(a, b)); nothing)

"""
One low-voltage area on the normalized graph. Nodes are clusters of buses
joined by closed switches and by lines no longer than `tie_len`.
`w[i]`: neighbor => shortest length. Pass-through nodes without equipment are
contracted. Lengths are in m.
"""
struct Area
    id::Int
    nodes::Vector{Int}                      # union-find roots of kept nodes
    adj::Vector{Dict{Int,Float64}}          # local indices
    codes::Vector{String}                   # line code at a leaf
    nph::Vector{Int}                        # phases of the branch at a leaf
    feed::Vector{Int}                       # local nodes with a transformer or source
    keep::Vector{Bool}                      # non-load equipment (injection, other shunt, open switch, further winding)
    loads::Vector{Vector{Int}}              # load indices per local node
    ntx::Int; kva::Float64
    nbus::Int; length::Float64
    volt::Float64
end

"""
Number of customers at one node: the number of load records, except that
single-phase records on three phases with the same sizes on each phase are
three-phase customers. Loads of different customers often sit on different
phases, so counting only loads that share a phase misses them.
"""
function customers(c::Case, ls)
    length(ls) < 3 && return length(ls)
    d = Dict{String,Vector{Float64}}()
    for l in ls; length(c.loads[l].phases) == 1 || return length(ls); push!(get!(d, c.loads[l].phases[1], Float64[]), c.loads[l].p); end
    v = [sort(x) for x in values(d)]
    length(v) == 3 && all(x -> length(x) == length(v[1]) && isapprox(x, v[1]; rtol=1e-3), v) ? length(v[1]) : length(ls)
end

"""
Low-voltage areas of a case. Order of normalization: closed switches, pass-through
buses, then chains no longer than `tie_len`, then pass-through buses again.
The short-chain step uses the length of the whole chain, so cutting a line into
pieces does not change the result.
"""
function areas(c::Case; tie_len=0.5, contract=true, lv_max=LV_MAX_LN)
    n = length(c.buses)
    lv = [!isnan(v) && v <= lv_max for v in c.volt]
    p = collect(1:n)
    for e in c.edges
        (lv[e.a] && lv[e.b]) || continue
        e.kind == :closed && unite!(p, e.a, e.b)
    end
    root = [find!(p, i) for i in 1:n]
    adj = Dict{Int,Dict{Int,Float64}}()
    info = Dict{Tuple{Int,Int},Tuple{String,Int}}()
    len = Dict{Int,Float64}()
    for i in 1:n; lv[i] && get!(adj, root[i], Dict{Int,Float64}()); end
    for e in c.edges
        (e.kind == :line && lv[e.a] && lv[e.b]) || continue
        a, b = root[e.a], root[e.b]; a == b && continue
        l = isnan(e.len) ? 0.0 : e.len
        adj[a][b] = min(l, get(adj[a], b, Inf)); adj[b][a] = adj[a][b]
        info[(a, b)] = info[(b, a)] = (e.code, e.nph)
        len[a] = get(len, a, 0.0) + l
    end
    ld = Dict{Int,Vector{Int}}()
    for (k, l) in enumerate(c.loads); lv[l.bus] && push!(get!(ld, root[l.bus], Int[]), k); end
    feed = Dict{Int,Vector{Float64}}(); keep = Set{Int}()
    for t in c.xfmr
        t.lv > 0 && lv[t.lv] && !(t.hv > 0 && lv[t.hv] && t.hv != t.lv) && push!(get!(feed, root[t.lv], Float64[]), t.s)
        t.hv > 0 && lv[t.hv] && push!(keep, root[t.hv])
        t.hv > 0 && t.lv > 0 && lv[t.hv] && lv[t.lv] && push!(keep, root[t.lv])
    end
    for s in c.src; lv[s] && get!(feed, root[s], Float64[]); end
    for b in vcat(c.inj, c.othershunt); lv[b] && push!(keep, root[b]); end
    for e in c.edges; e.kind == :open && for b in (e.a, e.b); lv[b] && push!(keep, root[b]); end; end
    size = Dict{Int,Int}(); for i in 1:n; lv[i] && (size[root[i]] = get(size, root[i], 0) + 1); end
    seen = Set{Int}(); out = Area[]
    for r in sort!(collect(keys(adj)))
        r in seen && continue
        comp = [r]; push!(seen, r); k = 1
        while k <= length(comp)
            for b in keys(adj[comp[k]]); b in seen || (push!(seen, b); push!(comp, b)); end
            k += 1
        end
        nb = sum(size[x] for x in comp); L = sum(get(len, x, 0.0) for x in comp)
        gone = Set{Int}()
        free(x) = !(haskey(ld, x) || haskey(feed, x) || x in keep)
        function passthrough!()
            again = true
            while again                       # a skipped parallel path can become contractible later
                again = false
                for x in comp
                    (x in gone || !free(x) || length(adj[x]) != 2) && continue
                    (a, la), (b, lb) = collect(adj[x])
                    haskey(adj[a], b) && continue
                    delete!(adj[a], x); delete!(adj[b], x); adj[a][b] = adj[b][a] = la + lb
                    ia, ib = info[(a, x)], info[(b, x)]                 # the branch at a leaf keeps the code at the leaf
                    info[(a, b)] = ia; info[(b, a)] = ib
                    push!(gone, x); again = true
                end
            end
        end
        contract && passthrough!()
        for x in sort(comp)                   # short chains: move everything at x to its neighbor
            x in gone && continue
            while true
                near = [b for (b, l) in adj[x] if l <= tie_len]; isempty(near) && break
                y = minimum(near)
                for (z, l) in adj[y]
                    delete!(adj[z], y); z == x && continue
                    if l < get(adj[x], z, Inf); adj[x][z] = adj[z][x] = l; info[(x, z)] = info[(y, z)]; info[(z, x)] = info[(z, y)]; end
                end
                haskey(ld, y) && append!(get!(ld, x, Int[]), ld[y]); haskey(feed, y) && append!(get!(feed, x, Float64[]), feed[y]); y in keep && push!(keep, x)
                push!(gone, y)
            end
        end
        contract && passthrough!()
        nodes = [x for x in comp if !(x in gone)]
        loc = Dict(x => i for (i, x) in enumerate(nodes))
        A = [Dict(loc[b] => l for (b, l) in adj[x]) for x in nodes]
        leafinfo = [length(adj[x]) == 1 ? info[(x, first(keys(adj[x])))] : ("", 0) for x in nodes]
        f = [loc[x] for x in nodes if haskey(feed, x)]
        push!(out, Area(length(out) + 1, nodes, A, first.(leafinfo), last.(leafinfo), f,
            [x in keep for x in nodes], [get(ld, x, Int[]) for x in nodes],
            sum(length(feed[x]) for x in nodes if haskey(feed, x); init=0),
            sum(sum(feed[x]) for x in nodes if haskey(feed, x); init=0.0) / 1000, nb, L,
            c.volt[first(comp)]))
    end
    out
end

isleaf(a::Area, i) = length(a.adj[i]) == 1 && !(i in a.feed)
"A line end that either has a load or has nothing: an end with only other equipment is excused."
isend(a::Area, i) = isleaf(a, i) && (!a.keep[i] || !isempty(a.loads[i]))
leaflen(a::Area, i) = first(values(a.adj[i]))

"Counts per area. `cnt[i]` is the number of customers at node i."
function stats(c::Case, a::Area; r=50.0, cnt=[customers(c, l) for l in a.loads], ends=[isend(a, i) for i in eachindex(a.nodes)])
    n = sum(cnt); m = count(ends)
    empty = [i for i in eachindex(cnt) if ends[i] && cnt[i] == 0]
    e = length(empty)
    pos = Dict(:end => 0, :busbar => 0, :pass => 0, :junction => 0)
    surplus = Dict{Int,Int}(); inner = Dict{Int,Int}()
    for i in eachindex(cnt)
        cnt[i] == 0 && continue
        where = i in a.feed ? :busbar : length(a.adj[i]) == 1 ? :end : length(a.adj[i]) == 2 ? :pass : :junction
        pos[where] += cnt[i]
        cnt[i] > 1 && (surplus[i] = cnt[i] - 1)
        where in (:pass, :junction) && (inner[i] = cnt[i])
    end
    X = sum(values(surplus); init=0)
    mx, dist = relocate(a, surplus, empty, r)
    allc = Dict(i => cnt[i] for i in keys(inner)); for (i, s) in surplus; get!(allc, i, s); end
    mj, _ = relocate(a, allc, empty, r)
    (; n, m, e, k=count(>(0), cnt), X, D=min(e, X), R=mx, RJ=mj, pos, dist,
       shared=sum((x for x in cnt if x > 1); init=0), mxl=maximum(cnt; init=0))
end

"""
Largest number of surplus loads that can each move to an empty end of its own
no further than `r` m along the network. Returns the number matched and the distances from each
stacked node to its nearest empty end (Inf when none within `r`).
"""
function relocate(a::Area, supply, empty, r)
    isempty(supply) && return 0, Float64[]
    isempty(empty) && return 0, fill(Inf, length(supply))
    isempt = falses(length(a.nodes)); isempt[empty] .= true
    pairs = Tuple{Float64,Int,Int}[]; near = Float64[]
    for s in sort!(collect(keys(supply)))
        d = Dict(s => 0.0); q = [(0.0, s)]; done = Set{Int}(); best = Inf
        while !isempty(q)
            _, k = findmin(q); (du, u) = q[k]; q[k] = q[end]; pop!(q)
            u in done && continue; push!(done, u)
            if isempt[u] && u != s; push!(pairs, (du, s, u)); best = min(best, du); end
            for (v, l) in a.adj[u]
                nd = du + l; nd <= r || continue
                nd < get(d, v, Inf) && (d[v] = nd; push!(q, (nd, v)))
            end
        end
        push!(near, best)
    end
    sort!(pairs)
    # maximum matching (augmenting paths), so the count does not depend on ids or ties
    reach = Dict{Int,Vector{Int}}(); for (_, s, t) in pairs; push!(get!(reach, s, Int[]), t); end
    owner = Dict{Int,Int}(); k = 0
    function augment!(s, seen)
        for t in reach[s]
            t in seen && continue; push!(seen, t)
            if !haskey(owner, t) || augment!(owner[t], seen); owner[t] = s; return true; end
        end
        false
    end
    for s in sort!(collect(keys(reach)))
        for _ in 1:min(supply[s], length(reach[s]))
            augment!(s, Set{Int}()) || break
            k += 1
        end
    end
    k, near
end
end
