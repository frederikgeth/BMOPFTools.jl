# Where do the empty ends and the stacked loads sit? Splits areas by the kind of placement found in them.
# Usage: julia area_breakdown.jl <cache files>
include("prototype.jl"); using .LPD, Serialization, Statistics, Printf
println("case,class,areas,ends,empty,customers,surplus,D,R50,RJ50")
for f in ARGS
    c = deserialize(f); A = areas(c); G = Dict{String,Vector{Any}}()
    for a in A
        s = stats(c, a)
        k = s.n == 0 ? "no load" : s.pos[:busbar] == s.n && s.k == 1 && s.n == 1 ? "one load at busbar" : s.n < 0.25 * s.m ? "n<m/4" : s.n > 4 * s.m ? "n>4m" : "comparable"
        push!(get!(G, k, []), s)
    end
    for k in sort(collect(keys(G))); v = G[k]; t(g) = sum(g, v)
        println(join([c.name, k, length(v), t(s -> s.m), t(s -> s.e), t(s -> s.n), t(s -> s.X), t(s -> s.D), t(s -> s.R), t(s -> s.RJ)], ","))
    end
end
