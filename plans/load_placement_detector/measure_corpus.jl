# Per-network measurements. Usage: julia measure_corpus.jl <cache dir> <out.csv> [filter regex]
include("prototype.jl"); using .LPD, Serialization, Statistics, Printf
cache, out = ARGS[1], ARGS[2]; rx = Regex(length(ARGS) > 2 ? ARGS[3] : ".")
q(v, p) = isempty(v) ? NaN : quantile(v, p)
open(out, "w") do io
    println(io, "case,buses,undetermined,lvbuses,lvareas,areas_with_load,tx,loads,lvloads,customers,ends,empty_ends,load_nodes,shared,max_node,surplus,D,R50,RJ50,pos_end,pos_pass,pos_junction,pos_busbar,end_len_loaded_med,end_len_empty_med,near_med,near_le50_share")
    for f in sort(readdir(cache; join=true))
        occursin(rx, basename(f)) || continue
        c = deserialize(f); A = areas(c); isempty(A) && continue
        S = [stats(c, a) for a in A]; act = [s.n > 0 for s in S]
        el = Float64[]; ee = Float64[]
        for a in A[act], i in eachindex(a.nodes); isend(a, i) && push!(isempty(a.loads[i]) ? ee : el, leaflen(a, i)); end
        near = reduce(vcat, [s.dist for s in S]; init=Float64[])
        t(g) = sum(g, S; init=0)
        @printf(io, "%s,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%.1f,%.1f,%.1f,%.2f\n", c.name, length(c.buses), count(isnan, c.volt),
            sum(a.nbus for a in A), length(A), count(act), length(c.xfmr), length(c.loads), sum(length(l) for a in A for l in a.loads), t(s -> s.n), t(s -> s.m), t(s -> s.e), t(s -> s.k),
            t(s -> s.shared), maximum(s.mxl for s in S), t(s -> s.X), t(s -> s.D), t(s -> s.R), t(s -> s.RJ),
            t(s -> s.pos[:end]), t(s -> s.pos[:pass]), t(s -> s.pos[:junction]), t(s -> s.pos[:busbar]), q(el, .5), q(ee, .5), q(filter(isfinite, near), .5), isempty(near) ? NaN : mean(near .<= 50))
    end
end
