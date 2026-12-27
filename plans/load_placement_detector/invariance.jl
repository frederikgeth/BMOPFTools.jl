# Do the statistics change when only the representation of the network changes?
# Usage: julia invariance.jl <case.jls> [<bmopf json> for the package transformations]
include("statistics.jl"); using BMOPFTools
C = LPD.Case; E = LPD.Edge
remake(c; buses=c.buses, volt=c.volt, lon=c.lon, lat=c.lat, edges=c.edges, xfmr=c.xfmr, loads=c.loads, inj=c.inj, src=c.src, earth=c.earth, othershunt=c.othershunt, nterm=c.nterm) =
    C(c.name, buses, volt, lon, lat, edges, xfmr, loads, inj, src, earth, othershunt, nterm)
function addbuses(c, k, from)          # k new buses that copy voltage and position of `from`
    (vcat(c.buses, ["new$i" for i in 1:k]), vcat(c.volt, c.volt[from]), vcat(c.lon, c.lon[from]), vcat(c.lat, c.lat[from]), vcat(c.nterm, c.nterm[from]))
end
function split_lines(g, c; share=1.0)
    ed = E[]; from = Int[]; n = length(c.buses)
    for e in c.edges
        if e.kind == :line && rand(g) < share
            push!(from, e.a, e.b); x, y = n + length(from) - 1, n + length(from); u = sort(rand(g, 2))
            push!(ed, E(e.a, x, e.len * u[1], e.kind, e.nph, e.code), E(x, y, e.len * (u[2] - u[1]), e.kind, e.nph, e.code), E(y, e.b, e.len * (1 - u[2]), e.kind, e.nph, e.code))
        else push!(ed, e) end
    end
    b, v, lo, la, nt = addbuses(c, length(from), from); remake(c; buses=b, volt=v, lon=lo, lat=la, nterm=nt, edges=ed)
end
function split_buses(g, c; share=0.3, kind=:closed, len=0.0)   # half of the branches of a bus move to a new bus behind a closed switch or a short tie
    pickb = [i for i in eachindex(c.buses) if rand(g) < share]; n = length(c.buses); new = Dict(b => n + k for (k, b) in enumerate(pickb))
    mv(i) = haskey(new, i) && rand(g, Bool) ? new[i] : i
    ed = [E(mv(e.a), mv(e.b), e.len, e.kind, e.nph, e.code) for e in c.edges]
    for (b, x) in new; push!(ed, E(b, x, len, kind, 3, "switch")); end
    ld = [LPD.Load(l.bus, l.phases, l.p, l.q, l.id) for l in c.loads]
    b, v, lo, la, nt = addbuses(c, length(pickb), pickb); remake(c; buses=b, volt=v, lon=lo, lat=la, nterm=nt, edges=ed, loads=ld)
end
function relabel(g, c)
    p = randperm(g, length(c.buses)); q = invperm(p)        # old index i -> new index p[i]
    ed = shuffle(g, [rand(g, Bool) ? E(p[e.a], p[e.b], e.len, e.kind, e.nph, e.code) : E(p[e.b], p[e.a], e.len, e.kind, e.nph, e.code) for e in c.edges])
    f(v) = p[v]
    remake(c; buses=c.buses[q], volt=c.volt[q], lon=c.lon[q], lat=c.lat[q], nterm=c.nterm[q], edges=ed, xfmr=[(hv=p[t.hv], lv=p[t.lv], s=t.s, kind=t.kind) for t in c.xfmr],
        loads=shuffle(g, [LPD.Load(p[l.bus], l.phases, l.p, l.q, l.id) for l in c.loads]), inj=f(c.inj), src=f(c.src), earth=f(c.earth), othershunt=f(c.othershunt))
end
show1(tag, c; kw...) = (s = netstats(state(c; kw...)); @printf("%-34s buses %6d  ends %5d empty %5d customers %5d load buses %5d  B %4d %.4f  BJ %4d %.4f  r3s %.1f m\n", tag, length(c.buses), s.m, s.e, s.n, s.K, s.B, s.vals.B, s.BJ, s.vals.BJ, s.r3))
c = deserialize(ARGS[1]); g = MersenneTwister(3); println(c.name)
show1("as given", c); show1("ids shuffled, lines reversed", relabel(g, c)); show1("every line cut into 3", split_lines(g, c))
show1("30% of buses split, closed switch", split_buses(g, c)); show1("30% of buses split, 0.3 m tie", split_buses(g, c; kind=:line, len=0.3)); show1("30% of buses split, 1.5 m tie", split_buses(g, c; kind=:line, len=1.5))
show1("earth added at every bus", remake(c; earth=collect(eachindex(c.buses)))); show1("half of the lines doubled", remake(c; edges=vcat(c.edges, [e for e in c.edges if e.kind == :line && rand(g, Bool)])))
show1("no contraction, as given", c; contract=false); show1("no contraction, lines cut into 3", split_lines(g, c); contract=false)
if length(ARGS) > 1
    net = parse_bmopf(ARGS[2])
    for (t, f) in ("kron_reduce_neutrals" => kron_reduce_neutrals, "simplify, dangling kept" => x -> simplify_network(x; dangling_lines=false), "simplify, defaults" => simplify_network)
        try; show1(t, LPD.extract(f(net), c.name)); catch err; println(t, ": ", first(split(sprint(showerror, err), '\n'))); end
    end
end
