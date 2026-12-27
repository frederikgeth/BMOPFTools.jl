# Archetypes and pooled statistics of every case. Usage: julia corpus_statistics.jl <cache> <out> <regex>
include("statistics.jl")
open(ARGS[2], "w") do io
    println(io, "case,areas,no_load,aggregate,every_bus,no_service_ends,customer,assessed_n,assessed_m,assessed_e,surplus,load_buses,B,BJ,r3s_m,", join(NAMES, ","))
    for f in sort(readdir(ARGS[1]; join=true))
        occursin(Regex(ARGS[3]), basename(f)) || continue
        c = deserialize(f); st = state(c); isempty(st.A) && continue
        h = Dict{Symbol,Int}(); for k in eachindex(st.A); x = archetype(st.A[k], st.cnt[k], st.ends[k]); h[x] = get(h, x, 0) + 1; end
        s = netstats(st)
        println(io, join(Any[c.name, length(st.A), (get(h, k, 0) for k in (:no_load, :aggregate, :every_bus, :no_service_ends, :customer))..., s.n, s.m, s.e, s.X, s.K, s.B, s.BJ, round(s.r3; digits=1), (round(s.vals[k]; digits=3) for k in NAMES)...], ","))
    end
end
