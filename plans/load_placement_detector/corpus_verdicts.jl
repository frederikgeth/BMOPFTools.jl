# Applies the proposed rule to the pooled counts of every case. Usage: julia corpus_verdicts.jl <corpus_all.csv>
fires(x, K, t) = x >= 5 && x > K * t + 2.33 * sqrt(K * t * (1 - t))
h = Dict{Tuple{String,String},Int}()
println("case,load_buses,B,BJ,SS,verdict")
for l in Iterators.drop(eachline(ARGS[1]), 1)
    f = split(l, ","); K, b, j = parse.(Int, f[12:14]); e = parse(Int, f[10]); ss = parse(Float64, f[29])
    v = K < 100 ? "indeterminate" : fires(b, K, .06) || fires(j, K, .09) ? "warning" : b >= 5 && (b / K > .06 || j / K > .09) ? "above reference, below 1% level" : ss >= .25 ? "shared-bus finding only" : "none"
    k = (String(first(split(f[1], "__"))), v); h[k] = get(h, k, 0) + 1
    (v == "none" || v == "indeterminate") || println(join((f[1], K, round(b / max(K, 1); digits=3), round(j / max(K, 1); digits=3), ss, v), ","))
end
println("\nfamily,verdict,cases"); for (k, n) in sort(collect(h)); println(k[1], ",", k[2], ",", n); end
