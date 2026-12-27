# Turn the raw mutation rows into false-alarm and detection tables. Usage: julia analyze_mutations.jl <out dir> <mutation csv>...
using Statistics, Printf
out = ARGS[1]; hdr = split(readline(ARGS[2]), ","); ix = Dict(h => i for (i, h) in enumerate(hdr))
rows = [split(l, ",") for f in ARGS[2:end] for l in Iterators.drop(eachline(f), 1)]
S = ["empty_share", "random_z", "dispersion", "conjunction", "D", "R50", "R3s", "RJ3s", "LLR", "enrich", "B", "BJ", "B2", "SS", "SS2"]
val(r, k) = parse(Float64, r[ix[k]]); bases = unique(r[1] for r in rows)
neg = [r for r in rows if r[2] == "none"]; 
# design set: single confounders up to 10 % multi-dwelling, 20 % vacant, 20 % stubs, 20 % looped, and the moderate mix
const OUTSIDE = ("heavy", "multi0.2", "vacant0.3", "lights0.4", "looped0.5"); design(r) = !(r[ix["confounder"]] in OUTSIDE)
# threshold: the largest, over base networks and confounder settings in the design set, of the 95 % quantile over seeds
cells = unique((r[1], r[ix["confounder"]]) for r in neg)
q(b, c, s) = quantile([val(r, s) for r in neg if r[1] == b && r[ix["confounder"]] == c], 0.95)
Q = Dict((b, c, s) => q(b, c, s) for (b, c) in cells, s in S)
thr = Dict(s => maximum(Q[(b, c, s)] for (b, c) in cells if !(c in OUTSIDE)) for s in S)
open(joinpath(out, "negatives.csv"), "w") do io
    println(io, "confounder,", join(S, ","))
    for c in unique(last.(cells)); println(io, c, ",", join([@sprintf("%.3f", maximum(Q[(b, c, s)] for (b, c2) in cells if c2 == c)) for s in S], ",")); end
end
ps = sort(unique(val(r, "p") for r in rows if r[2] != "none")); mechs = ["junction", "random", "nextend", "geocode"]
open(joinpath(out, "detection.csv"), "w") do io
    println(io, "statistic,threshold,false_alarm_design,false_alarm_heavy,mechanism,", join(["p$(p)" for p in ps], ","), ",smallest_displaced_share")
    for s in S
        fa = mean(val(r, s) > thr[s] for r in neg if design(r)); fh = mean(val(r, s) > thr[s] for r in neg if !design(r))
        for m in mechs
            v = Float64[]; best = NaN
            for p in reverse(ps)
                R = [r for r in rows if r[2] == m && val(r, "p") == p]
                worst = minimum(mean(val(r, s) > thr[s] for r in R if r[1] == b) for b in bases if any(r -> r[1] == b, R))
                pushfirst!(v, mean(val(r, s) > thr[s] for r in R))
                worst >= 0.95 && (isnan(best) || p < best) && all(>=(0.95), v) && (best = p)
            end
            println(io, @sprintf("%s,%.3f,%.3f,%.3f,%s,", s, thr[s], fa, fh, m), join([@sprintf("%.2f", x) for x in v], ","), ",", isnan(best) ? "never" : best)
        end
    end
end
