# Empty ends per archetype, and the number expected if the loads on ends were spread at random within each area.
# Usage: julia random_expectation.jl <cache>
include("statistics.jl")
for n in ("SAPN__norwood","SAPN__golden-grove"); s=state(deserialize(joinpath(ARGS[1],n*".jls"))); d=Dict{Symbol,Vector{Float64}}()
for k in eachindex(s.A); c=s.cnt[k];e=s.ends[k];a=archetype(s.A[k],c,e); m=count(e); em=count(i->e[i]&&c[i]==0,eachindex(c)); on=sum((c[i] for i in eachindex(c) if e[i]);init=0); v=get!(d,a in (:customer,:every_bus) ? :assessed : a,zeros(6)); v .+= [1,m,em,sum(c), m>0 ? m*exp(-on/m) : 0,on]; end
foreach(x->println(n," ",x," areas,ends,empty,customers,random-empty,on ends"),d); end
