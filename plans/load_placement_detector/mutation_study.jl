# Mutation study: re-snap a share of customers and add legitimate confounders, then record every statistic.
# Usage: julia mutation_study.jl <cache> <base> <out.csv> [seeds] [first seed]
include("statistics.jl")
cache, base, out = ARGS[1:3]; nseed = length(ARGS) > 3 ? parse(Int, ARGS[4]) : 10
seed0 = length(ARGS) > 4 ? parse(Int, ARGS[5]) : 1
pick(rx) = [deserialize(f) for f in sort(readdir(cache; join=true)) if occursin(rx, basename(f))]
src = Dict("harrow" => r"^SAPN__harrow", "hackham" => r"^SAPN__hackham", "campbelltown" => r"^SAPN__campbelltown", "csiro" => r"^CSIRO__MV_LV_combined",
    "enwl" => r"^ENWL", "dsuite" => r"^DSUITE", "texas" => r"^TX__p1uhs0_1247\.jls")
key, mode = (split(base, "-")..., "")[1:2]         # "harrow-svc": one customer per line end on the real graph; "harrow-asis": published loads
function build()
    sts = [state(c) for c in pick(src[key])]
    st = State(reduce(vcat, [s.A for s in sts]), reduce(vcat, [s.cnt for s in sts]), reduce(vcat, [s.ends for s in sts]), reduce(vcat, [s.leaf for s in sts]),
        reduce(vcat, [s.xy for s in sts]), median(filter(!isnan, [s.scale for s in sts])))
    if mode == "svc"; for k in eachindex(st.A); st.cnt[k] = [Int(st.leaf[k][i]) for i in eachindex(st.cnt[k])]; end; end
    # areas with at least two line ends, sampled up to 2500 ends in total
    ids = shuffle(MersenneTwister(7), [k for k in eachindex(st.A) if sum(st.cnt[k]) > 0 && count(st.leaf[k]) >= 1]); keep = Int[]; t = 0
    for k in ids; t > 2500 && break; push!(keep, k); t += count(st.leaf[k]); end
    sort!(keep); State(st.A[keep], st.cnt[keep], st.ends[keep], st.leaf[keep], st.xy[keep], st.scale)
end
copyst(s) = State(copy(s.A), deepcopy(s.cnt), s.ends, deepcopy(s.leaf), deepcopy(s.xy), s.scale)

# --- legitimate confounders ------------------------------------------------
function confound!(g, s; multi=0.0, vacant=0.0, lights=0.0, looped=0.0)
    lens = [leaflen(a, i) for (k, a) in enumerate(s.A) for i in eachindex(a.nodes) if s.leaf[k][i] && s.cnt[k][i] > 0]
    code = Dict{String,Int}(); for (k, a) in enumerate(s.A), i in eachindex(a.nodes); s.leaf[k][i] && (code[a.codes[i]] = get(code, a.codes[i], 0) + 1); end
    top = findmax(code)[2]
    for (k, a) in enumerate(s.A)
        cnt, leaf = s.cnt[k], s.leaf[k]; ls = findall(i -> leaf[i] && cnt[i] > 0, eachindex(cnt))
        if looped > 0                      # neighbors at one junction share a service: the second end does not exist
            byj = Dict{Int,Vector{Int}}(); for i in ls; push!(get!(byj, first(keys(a.adj[i])), Int[]), i); end
            for j in sort!(collect(keys(byj))); v = byj[j]
                for q in 1:2:length(v)-1; rand(g) < looped || continue; cnt[v[q]] += cnt[v[q+1]]; cnt[v[q+1]] = 0; leaf[v[q+1]] = false; end
            end
        end
        for i in ls; cnt[i] > 0 && rand(g) < multi && (cnt[i] += 1 + min(38, floor(Int, log(rand(g)) / log(1 - 1 / 5)))); end   # mean 6 customers
        for i in ls; cnt[i] > 0 && rand(g) < vacant && (cnt[i] = 0); end
        if lights > 0                      # empty stubs that look exactly like a service
            js = [i for i in eachindex(a.nodes) if length(a.adj[i]) >= 2]; isempty(js) && continue
            na = LPD.Area(a.id, copy(a.nodes), deepcopy(a.adj), copy(a.codes), copy(a.nph), a.feed, copy(a.keep), copy(a.loads), a.ntx, a.kva, a.nbus, a.length, a.volt)
            for _ in 1:count(_ -> rand(g) < lights, ls)
                j = rand(g, js); push!(na.nodes, -1); push!(na.adj, Dict(j => rand(g, lens))); x = length(na.nodes); na.adj[j][x] = na.adj[x][j]
                push!(na.codes, top); push!(na.nph, 1); push!(na.keep, false); push!(na.loads, Int[]); push!(cnt, 0); push!(leaf, true); push!(s.xy[k], s.xy[k][j])
            end
            s.A[k] = na
        end
    end
    s
end

# --- mis-snapping ----------------------------------------------------------
function nearest_other_end(a, leaf, i)
    d = Dict(i => 0.0); q = [(0.0, i)]; done = Set{Int}()
    while !isempty(q)
        _, k = findmin(q); du, u = q[k]; q[k] = q[end]; pop!(q); u in done && continue; push!(done, u)
        u != i && leaf[u] && return u
        for (v, l) in a.adj[u]; nd = du + l; nd < get(d, v, Inf) && (d[v] = nd; push!(q, (nd, v))); end
    end
    i
end
function missnap!(g, s, mech, p)
    moved = tot = 0
    for (k, a) in enumerate(s.A)
        cnt, leaf = s.cnt[k], s.leaf[k]; ls = findall(leaf); new = copy(cnt)
        for i in eachindex(cnt), _ in 1:cnt[i]
            tot += 1; rand(g) < p || continue
            j = i
            if mech == :junction
                j = leaf[i] ? first(keys(a.adj[i])) : i
            elseif mech == :random
                j = isempty(ls) ? i : rand(g, ls)
            elseif mech == :nextend
                j = nearest_other_end(a, leaf, i)
            elseif mech == :geocode           # nearest bus by straight line to a point 20 m (one sigma per axis) off
                x, y = s.xy[k][i] .+ 20 .* (randn(g), randn(g)); isnan(x) && return NaN
                j = argmin([hypot(v[1] - x, v[2] - y) for v in s.xy[k]])
            end
            j == i || (new[i] -= 1; new[j] += 1; moved += 1)
        end
        s.cnt[k] = new
    end
    moved / max(tot, 1)
end

st0 = build(); println(stderr, base, ": areas ", length(st0.A), " ends ", sum(count, st0.leaf), " customers ", sum(sum, st0.cnt), " spacing ", st0.scale)
none = (;); moderate = (multi=0.05, vacant=0.10, lights=0.10, looped=0.10); heavy = (multi=0.10, vacant=0.20, lights=0.20, looped=0.20)
neg = Any[("none", none), ("moderate", moderate), ("heavy", heavy)]
for u in (.02, .05, .1, .2); push!(neg, ("multi$u", (multi=u,))); end
for u in (.05, .1, .2, .3); push!(neg, ("vacant$u", (vacant=u,))); end
for u in (.1, .2, .4); push!(neg, ("lights$u", (lights=u,))); end
for u in (.2, .5); push!(neg, ("looped$u", (looped=u,))); end
open(out, "w") do io
    println(io, "base,mechanism,p,confounder,seed,displaced,n,m,K,Bn,BJn,", join(NAMES, ","))
    function row(mech, p, cn, cf, seed)
        g = MersenneTwister(hash((mech, p, cn, seed)) % UInt32); s = copyst(st0); confound!(g, s; cf...)
        d = mech == :none ? 0.0 : missnap!(g, s, mech, p); isnan(d) && return
        s.ends, _ = service_ends(s.A, s.cnt, s.leaf); r = netstats(s)
        println(io, join(Any[base, mech, p, cn, seed, round(d; digits=4), r.n, r.m, r.K, r.B, r.BJ, (round(r.vals[k]; digits=4) for k in NAMES)...], ","))
    end
    for (cn, cf) in neg, seed in seed0:seed0+nseed-1; row(:none, 0.0, cn, cf, seed); end
    for mech in (:junction, :random, :nextend, :geocode), p in (.02, .05, .1, .15, .2, .3, .5, .75, 1.0), (cn, cf) in neg[1:2], seed in seed0:seed0+nseed-1; row(mech, p, cn, cf, seed); end
end
