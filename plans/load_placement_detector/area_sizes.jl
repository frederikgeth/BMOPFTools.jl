# Customers per area and per load bus by data family. Usage: julia area_sizes.jl <cache>
include("statistics.jl")
for (n,rx) in ("ENWL"=>r"^ENWL","FR"=>r"^FR","CSIRO"=>r"^CSIRO","DSUITE"=>r"^DSUITE","SAPN svc"=>r"^SAPN__(harrow|hackham|campb)","proxy"=>r"^PROXY|^SAPN__(nor|gold)")
 v=Int[]; sv=Int[]; nx=Int[]
 for f in filter(f->occursin(rx,f),readdir(ARGS[1])); s=state(deserialize(joinpath(ARGS[1],f))); for k in eachindex(s.A); archetype(s.A[k],s.cnt[k],s.ends[k]) in (:customer,:every_bus) || continue; push!(v,sum(s.cnt[k])); push!(nx,s.A[k].ntx); append!(sv,filter(>(0),s.cnt[k])); end; end
 println(n," areas ",length(v)," customers q10/50/90/max ",quantile(v,[.1,.5,.9])," ",maximum(v)," load buses with 1/2/3-4/5+ ",(count(==(1),sv),count(==(2),sv),count(x->3<=x<=4,sv),count(>(4),sv)), " areas with >1 transformer ",count(>(1),nx)); end
