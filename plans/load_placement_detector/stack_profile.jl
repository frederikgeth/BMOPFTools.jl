# What stacked loads look like, and how the archetype rule classifies each data family.
# Usage: julia stack_profile.jl <cache>
include("statistics.jl")
const FAM = ["EV30", "CSIRO", "DSUITE", "ENWL", "FR", "PROXY", "SAPN", "TX", "REPO"]
md(v) = isempty(v) ? NaN : median(v)
println("case,shared_buses,one_phase_set,three_or_more_loads,all_phases_used,equal_size,bus_kW_stacked,bus_kW_single,load_kW_stacked,load_kW_single,kVA_per_customer_q10,q50,q90,customers_per_area_q50,q90,largest_area")
tot = Dict{String,Dict{Symbol,Int}}(); odd = String[]
for f in sort(readdir(ARGS[1]; join=true))
    fam = first(split(basename(f), "__")); fam in FAM || continue
    c = deserialize(f); st = state(c); h = get!(tot, fam, Dict{Symbol,Int}())
    kinds = [archetype(st.A[k], st.cnt[k], st.ends[k]) for k in eachindex(st.A)]
    for x in kinds; h[x] = get(h, x, 0) + 1; end
    fam in ("ENWL", "FR", "TX", "CSIRO", "DSUITE", "REPO") && for x in (:aggregate, :every_bus, :no_service_ends); n = count(==(x), kinds); n > 0 && (fam != "FR" || x != :every_bus) && push!(odd, "$(c.name): $n $x of $(length(kinds))"); end
    (fam == "PROXY" || occursin(r"(SAPN|EV30)__(norwood|golden)", f) || occursin(r"CSIRO__MVLVm|SPM_Suburban|p1uhs0_1247\.", f)) || continue
    S = [ls for k in eachindex(st.A) if kinds[k] in (:customer, :every_bus) for ls in st.A[k].loads if !isempty(ls)]
    G = [ls for ls in S if length(ls) > 1]; U = [ls for ls in S if length(ls) == 1]; T = [ls for ls in G if length(ls) >= 3]
    p(ls) = sum(c.loads[l].p for l in ls) / 1000
    one = count(ls -> length(Set(c.loads[l].phases for l in ls)) == 1, G)
    all3 = count(ls -> length(Set(p for l in ls for p in c.loads[l].phases)) >= 3, T)
    eq = count(ls -> maximum(c.loads[l].p for l in ls) - minimum(c.loads[l].p for l in ls) <= 1e-3 * abs(c.loads[ls[1]].p), G)
    K = [k for k in eachindex(st.A) if kinds[k] in (:customer, :every_bus) && st.A[k].kva > 0 && isfinite(st.A[k].kva)]
    kv = [st.A[k].kva / sum(st.cnt[k]) for k in K]; na = [sum(st.cnt[k]) for k in K]
    r(x) = round(x; digits=2); q(v, x) = isempty(v) ? NaN : r(quantile(v, x))
    println(join(Any[c.name, length(G), r(one / max(1, length(G))), length(T), r(all3 / max(1, length(T))), r(eq / max(1, length(G))), r(md(p.(G))), r(md(p.(U))), r(md([p(l) for ls in G for l in ls])), r(md(p.(U))), q(kv, .1), q(kv, .5), q(kv, .9), q(na, .5), q(na, .9), isempty(na) ? 0 : maximum(na)], ","))
end
println("\nfamily,areas,", join((:no_load, :aggregate, :every_bus, :no_service_ends, :customer), ","))
for f in FAM; h = tot[f]; println(f, ",", sum(values(h)), ",", join((get(h, k, 0) for k in (:no_load, :aggregate, :every_bus, :no_service_ends, :customer)), ",")); end
println("\nother than customer or no_load outside the SAPN models (French every_bus areas not listed):"); foreach(println, odd)
