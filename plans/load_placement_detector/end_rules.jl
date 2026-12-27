# Compare service-end rules. For each data set: share of customers on an accepted end, accepted ends, empty share among them.
# Length rule: a leaf branch is at least the q-quantile of the loaded leaf branches of the same case (relative) or a fixed length.
include("prototype.jl"); using .LPD, Serialization, Statistics, Printf
groups = [("ENWL (GB)", r"^ENWL"), ("CSIRO LV (AU)", r"^CSIRO__LV"), ("D-Suite (GB)", r"^DSUITE"), ("French", r"^FR"), ("Texas (NA)", r"^TX__p1uhs0_1247\.jls"),
    ("Harrow", r"^SAPN__harrow"), ("Campbelltown", r"^SAPN__campbelltown"), ("Golden Grove", r"^SAPN__golden"), ("Norwood", r"^SAPN__norwood"), ("other proxy", r"^PROXY")]
rules = ["leaf", "leaf+1m", "leaf+3m", "leaf+q05", "leaf+q10", "leaf+code", "leaf+phase", "leaf+q05+code"]
println("group,rule,ends,loaded_ends_kept_pct,empty_ends,empty_pct")
for (g, rx) in groups
    T = Dict(r => zeros(Int, 3) for r in rules); base = 0
    for f in readdir(ARGS[1]; join=true)
        occursin(rx, basename(f)) || continue
        c = deserialize(f); A = [a for a in areas(c) if any(!isempty, a.loads) && sum(length, a.loads) >= 0.25 * count(i -> isend(a, i), eachindex(a.nodes))]
        L = [(leaflen(a, i), a.codes[i], a.nph[i], !isempty(a.loads[i])) for a in A for i in eachindex(a.nodes) if isend(a, i)]
        ld = [x for x in L if x[4]]; isempty(ld) && continue
        qq(p) = quantile(first.(ld), p); codes = Dict{String,Int}(); phs = Dict{Int,Int}()
        for x in ld; codes[x[2]] = get(codes, x[2], 0) + 1; phs[x[3]] = get(phs, x[3], 0) + 1; end
        okc(x) = get(codes, x[2], 0) >= 0.02 * length(ld); okp(x) = get(phs, x[3], 0) >= 0.02 * length(ld)
        q5, q10 = qq(.05), qq(.10)
        F = Dict("leaf" => x -> true, "leaf+1m" => x -> x[1] >= 1, "leaf+3m" => x -> x[1] >= 3, "leaf+q05" => x -> x[1] >= q5, "leaf+q10" => x -> x[1] >= q10,
            "leaf+code" => okc, "leaf+phase" => okp, "leaf+q05+code" => x -> x[1] >= q5 && okc(x))
        base += length(ld)
        for r in rules, x in L; F[r](x) || continue; T[r][1] += 1; T[r][x[4] ? 2 : 3] += 1; end
    end
    for r in rules; t = T[r]; @printf("%s,%s,%d,%.1f,%d,%.1f\n", g, r, t[1], 100t[2] / max(base, 1), t[3], 100t[3] / max(t[1], 1)); end
end
