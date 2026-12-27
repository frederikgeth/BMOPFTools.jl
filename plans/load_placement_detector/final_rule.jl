# Detection and false alarms of complete rules on seeds that were not used to choose the first thresholds (.08 and .12).
# Usage: julia final_rule.jl <out.csv> <mutation csv>...
using Statistics, Printf
hdr = split(readline(ARGS[2]), ","); ix = Dict(h => i for (i, h) in enumerate(hdr)); rows = [split(l, ",") for f in ARGS[2:end] for l in Iterators.drop(eachline(f), 1)]
v(r, k) = parse(Float64, r[ix[k]])
over(x, K, tau) = x >= 5 && x > K * tau + 2.33 * sqrt(K * tau * (1 - tau))      # count above the reference share at the 1 % level
rules = ["B>0.08 or BJ>0.12 (share)" => r -> v(r, "B") >= .08 || v(r, "BJ") >= .12,
    "B>0.08 or BJ>0.12 (1% level)" => r -> over(v(r, "Bn"), v(r, "K"), .08) || over(v(r, "BJn"), v(r, "K"), .12),
    "B>0.06 or BJ>0.09 (1% level)" => r -> over(v(r, "Bn"), v(r, "K"), .06) || over(v(r, "BJn"), v(r, "K"), .09),
    "B>0.08 (1% level)" => r -> over(v(r, "Bn"), v(r, "K"), .08),
    "looped profile: B2>0.05 (1% level)" => r -> over(v(r, "B2") * v(r, "K"), v(r, "K"), .05),
    "issue: empty>=0.3 and shared>=0.3" => r -> v(r, "conjunction") >= .3, "LLR>0" => r -> v(r, "LLR") > 0, "SS>=0.25" => r -> v(r, "SS") >= .25]
confs = unique(r[ix["confounder"]] for r in rows if r[2] == "none"); ps = sort(unique(v(r, "p") for r in rows if r[2] != "none")); bases = unique(first.(rows))
open(ARGS[1], "w") do io
    println(io, "rule,kind,setting,", join(["x$i" for i in 1:length(ps)], ","), ",worst_base_at_p0.3")
    for (name, f) in rules
        println(io, name, ",false alarm,", join([@sprintf("%s=%.2f", c, mean(f(r) for r in rows if r[2] == "none" && r[ix["confounder"]] == c)) for c in confs], ";"))
        for m in ("junction", "random", "nextend", "geocode"), c in ("none", "moderate")
            sel(p, b) = [f(r) for r in rows if r[2] == m && r[ix["confounder"]] == c && v(r, "p") == p && (b === nothing || r[1] == b)]
            w = [(mean(sel(.3, b)), b) for b in bases if !isempty(sel(.3, b))]
            println(io, name, ",", m, ",", c, ",", join([@sprintf("%.2f", mean(sel(p, nothing))) for p in ps], ","), ",", minimum(w))
        end
    end
    println(io, "displaced share by p (geocode),,,", join([@sprintf("%.2f", mean(v(r, "displaced") for r in rows if r[2] == "geocode" && v(r, "p") == p)) for p in ps], ","))
end
