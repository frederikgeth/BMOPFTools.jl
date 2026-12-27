# Rule outcome against the amount of evidence: random subsets of areas, correct placement with moderate confounders against 30 % of customers re-snapped.
# Second part: rule per area. Usage: julia minimum_evidence.jl <cache> <base>
push!(ARGS, "/dev/null", "0"); include("mutation_study.jl")
over(x, K, tau) = x > K * tau + 2.33 * sqrt(K * tau * (1 - tau))
rule(s; k=5) = (s.B >= k && over(s.B, s.K, .06)) || (s.BJ >= k && over(s.BJ, s.K, .09))
sub(per, idx) = (K = sum(per[i][1] for i in idx); b = sum(per[i][2] for i in idx); j = sum(per[i][3] for i in idx); (; K, B=b, BJ=j))
bad = []; good = []
for q in 1:6
    for (v, p) in ((good, 0.0), (bad, 0.3))
        g = MersenneTwister(900 + q); s = copyst(st0); confound!(g, s; moderate...); p > 0 && missnap!(g, s, isodd(q) ? :nextend : :random, p); s.ends, _ = service_ends(s.A, s.cnt, s.leaf); append!(v, netstats(s).per)
    end
end
g = MersenneTwister(5)
for target in (20, 50, 100, 200, 500, 1000), k in (3, 5)
    f(v) = mean(begin idx = Int[]; t = 0; while t < target; i = rand(g, eachindex(v)); push!(idx, i); t += v[i][1]; end; rule(sub(v, idx); k) end for _ in 1:400)
    @printf("%s,pooled,%d,%d,%.3f,%.3f\n", base, target, k, f(good), f(bad))
end
for k in (3, 5)
    big(v) = [x for x in v if x[1] >= 20]; h(v) = isempty(v) ? NaN : mean(rule(sub(v, [i]); k) for i in eachindex(v))
    @printf("%s,single area with 20 or more load buses,%d,%d,%.3f,%.3f\n", base, length(big(good)) ÷ 6, k, h(big(good)), h(big(bad)))
end
