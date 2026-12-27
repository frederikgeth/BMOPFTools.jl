# Archetypes, service-end rule and candidate statistics, shared by the corpus and mutation scripts.
include("prototype.jl")
using .LPD, Statistics, Random, Serialization, Printf

"Placement state of one case on normalized areas; the unit that mutations act on."
mutable struct State
    A::Vector{LPD.Area}
    cnt::Vector{Vector{Int}}        # customers per node
    ends::Vector{BitVector}         # service ends
    leaf::Vector{BitVector}
    xy::Vector{Vector{Tuple{Float64,Float64}}}   # node positions, m
    scale::Float64                  # median path distance from an end to the next end, m
end

function customer_counts(c, A)
    raw = [[customers(c, l) for l in a.loads] for a in A]
    h = Dict{Int,Int}(); for v in raw, x in v; x > 0 && (h[x] = get(h, x, 0) + 1); end
    isempty(h) && return raw
    top, mu = findmax(h)                      # modal number of load records per load node
    mu > 1 && top >= 0.5 * sum(values(h)) ? [[cld(x, mu) for x in v] for v in raw] : raw
end

const STUB = 2.0      # m; a shorter branch without a load is a drawing stub, not an unused service
"Leaf, at least 2 m and as long as the 5 % shortest loaded leaves, with a line code that at least 2 % of loaded leaves use. Loaded leaves always count."
function service_ends(A, cnt, leaf=[BitVector(isend(a, i) for i in eachindex(a.nodes)) for a in A])
    ld = [(leaflen(a, i), a.codes[i]) for (k, a) in enumerate(A) for i in eachindex(a.nodes) if leaf[k][i] && cnt[k][i] > 0]
    length(ld) < 20 && return [BitVector(leaf[k][i] && (cnt[k][i] > 0 || leaflen(a, i) >= STUB) for i in eachindex(a.nodes)) for (k, a) in enumerate(A)], leaf
    q = max(STUB, quantile(first.(ld), 0.05)); codes = Dict{String,Int}(); for x in ld; codes[x[2]] = get(codes, x[2], 0) + 1; end
    ok(a, i) = leaflen(a, i) >= q && get(codes, a.codes[i], 0) >= 0.02 * length(ld)
    [BitVector(leaf[k][i] && (cnt[k][i] > 0 || ok(a, i)) for i in eachindex(a.nodes)) for (k, a) in enumerate(A)], leaf
end

function next_end(a, ends, i; rmax=2000.0)
    d = Dict(i => 0.0); q = [(0.0, i)]; done = Set{Int}()
    while !isempty(q)
        _, k = findmin(q); du, u = q[k]; q[k] = q[end]; pop!(q)
        u in done && continue; push!(done, u)
        u != i && ends[u] && return du
        length(done) > 60 && return Inf
        for (v, l) in a.adj[u]; nd = du + l; nd <= rmax && nd < get(d, v, Inf) && (d[v] = nd; push!(q, (nd, v))); end
    end
    Inf
end

function state(c; kw...)
    A = areas(c; kw...); cnt = customer_counts(c, A); ends, leaf = service_ends(A, cnt)
    geo = !isempty(c.lat) && all(x -> isnan(x) || abs(x) <= 180, c.lon) && all(x -> isnan(x) || abs(x) <= 90, c.lat)
    la = isempty(filter(!isnan, c.lat)) ? 0.0 : median(filter(!isnan, c.lat))
    xy = [[geo ? (c.lon[r] * 111320 * cosd(la), c.lat[r] * 110540) : (NaN, NaN) for r in a.nodes] for a in A]
    s = Float64[]
    al = [(k, i) for k in eachindex(A) for i in eachindex(A[k].nodes) if ends[k][i]]
    for (k, i) in al; d = next_end(A[k], ends[k], i); isfinite(d) && push!(s, d); end
    State(A, cnt, ends, leaf, xy, isempty(s) ? NaN : median(s))
end

"Archetype of one area from counts alone."
function archetype(a::LPD.Area, cnt, ends)
    n = sum(cnt); m = count(ends)
    n == 0 && return :no_load
    busbar = sum((cnt[i] for i in a.feed); init=0)
    (busbar == n || n < 0.25 * m) && return :aggregate
    inner = count(i -> cnt[i] > 0 && !ends[i] && !(i in a.feed), eachindex(cnt))
    nin = count(i -> !ends[i] && !(i in a.feed) && length(a.adj[i]) > 1, eachindex(cnt))
    nin > 0 && inner >= 0.9 * nin && inner >= 0.2 * count(>(0), cnt) && return :every_bus
    m == 0 && return :no_service_ends
    :customer
end

logpois(k, l) = k * log(l) - l - sum(log, 1:k; init=0.0)
"Log-likelihood ratio per end: random occupancy at the area's own rate against one per service with fixed vacancy and multi-dwelling rates."
function llr(v, n, m; vac=0.10, multi=0.05, mean_multi=6.0)
    l = n / m; g = 1 / (mean_multi - 1); s = 0.0
    for k in v
        well = k == 0 ? vac : k == 1 ? (1 - vac) * (1 - multi) : (1 - vac) * multi * g * (1 - g)^(k - 2)
        s += logpois(k, l) - log(well)
    end
    s
end

const NAMES = [:empty_share, :random_z, :dispersion, :conjunction, :D, :R50, :R3s, :RJ3s, :LLR, :enrich, :B, :BJ, :B2, :SS, :SS2]
"Pooled statistics over the areas with customer-level placement. Radii: 50 m and three times the end spacing."
function netstats(st::State; minm=1)
    m = e = n = X = D = R = Rs = RJ = shared = 0; B = BJ = B2 = K = K2 = K3 = 0; z = var0 = L = 0.0; occ = Int[]; ns = es = n1 = e1 = 0
    na = 0; r3 = isnan(st.scale) ? 50.0 : clamp(3 * st.scale, 10.0, 1000.0); per = Tuple{Int,Int,Int}[]   # load buses, B, BJ per area
    who = Int[]
    for (k, a) in enumerate(st.A)
        cnt = st.cnt[k]; ends = st.ends[k]; arch = archetype(a, cnt, ends)
        arch in (:customer, :every_bus) || continue
        s = stats(c0, a; r=50.0, cnt, ends); s.m >= minm || continue
        na += 1; s3 = stats(c0, a; r=r3, cnt, ends)
        m += s.m; e += s.e; n += s.n; X += s.X; D += s.D; R += s.R; Rs += s3.R; RJ += s3.RJ; shared += s.shared
        v = [cnt[i] for i in eachindex(cnt) if ends[i]]; append!(occ, v); on = sum(v)
        p0 = exp(-on / s.m); z += s.e - s.m * p0; var0 += s.m * p0 * (1 - p0)
        on > 0 && (L += llr(v, on, s.m))
        # bus counts: a stacked bus counts once however many customers it has; BJ adds loaded buses that are not line ends
        em = [i for i in eachindex(cnt) if ends[i] && cnt[i] == 0]
        sb = Dict(i => 1 for i in eachindex(cnt) if cnt[i] > 1); b = relocate(a, sb, em, r3)[1]
        B2 += relocate(a, Dict(i => 1 for i in eachindex(cnt) if cnt[i] > 2), em, r3)[1]
        K2 += count(>(1), cnt); K3 += count(>(2), cnt)
        arch == :customer && for i in eachindex(cnt); cnt[i] > 0 && length(a.adj[i]) > 1 && !(i in a.feed) && (sb[i] = 1); end
        bj = relocate(a, sb, em, r3)[1]; kk = count(>(0), cnt); B += b; BJ += bj; K += kk
        push!(per, (kk, b, bj)); push!(who, k)
        # empty ends around stacked and around single ends, within r3 (cheap: neighbors that share a junction)
        for i in eachindex(cnt)
            ends[i] && cnt[i] > 0 || continue
            j = first(keys(a.adj[i])); sib = count(x -> x != i && ends[x], keys(a.adj[j])); emp = count(x -> x != i && ends[x] && cnt[x] == 0, keys(a.adj[j]))
            if cnt[i] > 1; ns += sib; es += emp; else; n1 += sib; e1 += emp; end
        end
    end
    nn = max(n, 1)
    vals = (empty_share=e / max(m, 1), random_z=var0 > 0 ? z / sqrt(var0) : 0.0, dispersion=length(occ) > 1 && mean(occ) > 0 ? var(occ) / mean(occ) : 0.0,
        conjunction=min(e / max(m, 1), shared / nn), D=D / nn, R50=R / nn, R3s=Rs / nn, RJ3s=RJ / nn, LLR=L / max(m, 1),
        enrich=ns > 0 && n1 > 0 && e1 > 0 ? (es / ns) / (e1 / n1) : es > 0 ? 9.9 : 0.0, B=B / max(K, 1), BJ=BJ / max(K, 1), B2=B2 / max(K, 1), SS=K2 / max(K, 1), SS2=K3 / max(K, 1))
    (; vals, m, e, n, X, R=Rs, RJ, K, B, BJ, areas=na, r3, per, who)
end
const c0 = LPD.Case("", String[], Float64[], Float64[], Float64[], LPD.Edge[], [], LPD.Load[], Int[], Int[], Int[], Int[], Int[])
