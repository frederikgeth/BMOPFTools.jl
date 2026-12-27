# Counts of issue 972 with its own definitions: raw bus graph, open switches ignored, no normalization.
include("prototype.jl"); using .LPD, Serialization, Statistics
for f in ARGS
    c = deserialize(f); n = length(c.buses)
    nb = [Set{Int}() for _ in 1:n]; deg = zeros(Int, n)
    link(a, b) = (push!(nb[a], b); push!(nb[b], a); deg[a] += 1; deg[b] += 1)
    for e in c.edges; e.kind == :open || link(e.a, e.b); end
    for t in c.xfmr; link(t.hv, t.lv); end
    has = falses(n); for l in c.loads; has[l.bus] = true; end
    for i in vcat(c.inj, c.src); has[i] = true; end; for t in c.xfmr; has[t.hv] = has[t.lv] = true; end
    earthed = falses(n); earthed[c.earth] .= true; earthed[c.othershunt] .= true
    lv = [!isnan(v) && v <= LPD.LV_MAX_LN for v in c.volt]
    leaf = deg .== 1                                  # parallel lines count twice, as in the issue
    dl = zeros(Int, n); for e in c.edges; e.kind == :open || (dl[e.a] += 1; dl[e.b] += 1); end
    lineleaf = dl .== 1                              # transformers not counted as connections
    cnt = zeros(Int, n); for l in c.loads; cnt[l.bus] += 1; end
    d = Dict(string(k) => v for (k, v) in pairs((buses=n, bare=count(.!has), bare_leaf=count(leaf .& .!has), bare_leaf_shunt=count(leaf .& .!has .& earthed),
        lv_leaf=count(leaf .& lv), lv_leaf_noload=count(leaf .& lv .& (cnt .== 0)), lv_lineleaf=count(lineleaf .& lv), lv_lineleaf_noload=count(lineleaf .& lv .& (cnt .== 0)), loads=length(c.loads), load_buses=count(>(0), cnt),
        loads_on_shared=sum(x for x in cnt if x > 1; init=0), groups=count(>(1), cnt), top3=sort(cnt; rev=true)[1:3])))
    println(c.name, " ", join(["$k=$(d[k])" for k in sort(collect(keys(d)))], " "))
end
