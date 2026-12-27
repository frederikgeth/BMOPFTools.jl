# Independent evidence on stacked loads: the address coordinates kept in the source ledgers of the address-proxy networks.
# A stack is "one site" when all its addresses lie within `site` m of each other, "several sites" otherwise.
# Usage: julia ledger_truth.jl <ledger.jsonl> <case.jls>
include("prototype.jl"); using .LPD, Serialization, Statistics, JSON3, Printf
hav(a, b) = hypot((a[1] - b[1]) * 111320 * cosd(a[2]), (a[2] - b[2]) * 110540)
function sites(pts, tol)                       # greedy count of distinct positions
    s = eltype(pts)[]; for p in pts; any(x -> hav(x, p) <= tol, s) || push!(s, p); end; length(s)
end
ledger, casefile = ARGS[1:2]; c = deserialize(casefile)
at = Dict{String,Vector{Tuple{Float64,Float64}}}()
for l in eachline(ledger)
    r = JSON3.read(l); get(r, :materialized_downstream, false) === true || continue
    push!(get!(at, String(r.attachment_bus_id), Tuple{Float64,Float64}[]), (r.coordinate[1], r.coordinate[2]))
end
A = areas(c); n = tot = one = several = lone = lsev = 0; relS = relO = 0; rows = 0
endreach = Float64[]; closer = 0; addr = 0; sizes1 = Int[]; sizesm = Int[]; true_surplus = 0; site_total = 0; Rsite = 0; Dsite=0; nds=0
for a in A
    supply = Dict{Int,Int}(); kinds = Dict{Int,Symbol}(); 
    empt = [i for i in eachindex(a.nodes) if isend(a, i) && isempty(a.loads[i])]
    e = length(empt); area_sites = 0; area_surplus = 0
    for i in eachindex(a.nodes)
        pts = reduce(vcat, [at[b] for b in unique(c.buses[c.loads[l].bus] for l in a.loads[i]) if haskey(at, b)]; init=Tuple{Float64,Float64}[])
        isempty(pts) && continue
        k = sites(pts, 5.0); global addr += length(pts); area_sites += k
        length(pts) == 1 && continue
        global tot += 1; global n += length(pts)
        if k == 1; global one += 1; global lone += length(pts); push!(sizes1, length(pts)); else; global several += 1; global lsev += length(pts); push!(sizesm, k); supply[i] = k - 1; area_surplus += k - 1; end
    end
    global site_total += area_sites; global true_surplus += area_surplus; global Dsite += min(e, area_surplus)
    global Rsite += relocate(a, supply, empt, 50.0)[1]
end
@printf("%s: loads at address points %d, distinct sites %d; stacks %d (loads %d): one site %d (loads %d, median size %.0f, max %d), several sites %d (loads %d); surplus sites %d (%.1f%% of sites), of which D %d, within 50 m of an empty end %d (%.1f%% of sites)\n",
    c.name, addr, site_total, tot, n, one, lone, isempty(sizes1) ? NaN : median(sizes1), maximum(sizes1; init=0), several, lsev, true_surplus, 100true_surplus / site_total, Dsite, Rsite, 100Rsite / site_total)
