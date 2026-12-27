# False alarms, detection and corpus verdicts for a range of reference shares. BJ reference = 1.5 x B reference, 1 % level.
# Usage: julia threshold_sweep.jl <corpus_all.csv> <mutation csv files, held-out seeds>
using Statistics, Printf
H = split(readline(ARGS[2]), ","); ix = Dict(h => i for (i, h) in enumerate(H)); rows = [split(l, ",") for f in ARGS[2:end] for l in Iterators.drop(eachline(f), 1)]
v(r, k) = parse(Float64, r[ix[k]]); conf(r) = r[ix["confounder"]]
over(x, K, t) = x >= 5 && x > K * t + 2.33 * sqrt(K * t * (1 - t)); fires(K, b, j, t) = over(b, K, t) || over(j, K, 1.5t)
hit(r, t) = fires(v(r, "K"), v(r, "Bn"), v(r, "BJn"), t)
C = [split(l, ",") for l in Iterators.drop(eachline(ARGS[1]), 1)]
println("reference_B,fa_moderate,fa_heavy,fa_multi0.1,fa_multi0.2,fa_looped0.2,fa_looped0.5,det_p0.2_clean,det_p0.3_clean,det_p0.5_clean,det_p0.2_moderate,det_p0.3_moderate,proxy_warned_of_10,other_corpus_warned,norwood")
for t in (.03, .04, .05, .06, .08, .10)
    fa(c) = @sprintf("%.2f", mean(hit(r, t) for r in rows if r[2] == "none" && conf(r) == c))
    det(p, c) = @sprintf("%.2f", mean(hit(r, t) for r in rows if r[2] != "none" && conf(r) == c && v(r, "p") == p))
    w = [f[1] for f in C if (K = parse(Int, f[12]); K >= 50 && fires(K, parse(Int, f[13]), parse(Int, f[14]), t))]
    prox = count(n -> startswith(n, "PROXY") || n in ("SAPN__norwood", "SAPN__golden-grove"), w)
    println(join(Any[t, fa("moderate"), fa("heavy"), fa("multi0.1"), fa("multi0.2"), fa("looped0.2"), fa("looped0.5"), det(.2, "none"), det(.3, "none"), det(.5, "none"), det(.2, "moderate"), det(.3, "moderate"), prox, count(n -> !startswith(n, "PROXY") && !startswith(n, "EV30") && !(n in ("SAPN__norwood", "SAPN__golden-grove")), w), "SAPN__norwood" in w], ","))
end
println("\nbase,share_first_detected_in_9_of_10_seeds_junction,random,nextend,geocode (reference .06; clean background / moderate confounders; - = never)")
for b in unique(first.(rows))
    g(m, c) = (q = [p for p in (.02, .05, .1, .15, .2, .3, .5, .75, 1.0) if (s = [hit(r, .06) for r in rows if r[1] == b && r[2] == m && conf(r) == c && v(r, "p") == p]; !isempty(s) && mean(s) >= .9)]; isempty(q) ? "-" : string(first(q)))
    println(b, ",", join((g(m, "none") * " / " * g(m, "moderate") for m in ("junction", "random", "nextend", "geocode")), ","))
end
