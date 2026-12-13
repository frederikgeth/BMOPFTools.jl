# Descriptive connection evidence linked to PSK-000006. This is an ideal
# winding-incidence relation, not a loaded voltage, nameplate or loop certificate.
function _source_phase_preservation(net,subtype,xf)
    # Without a run memo the index would be rebuilt per call; scan directly.
    _analysis_memo_active() || return _source_phase_preservation_scan(net,subtype,xf)
    index=_memoized(()->_source_phase_index(net),:source_phase_index,net)
    # Exact target identity, never infer a source map. Ids are tried in the
    # collection's iteration order; the first scope with a relation wins.
    for id in get(get(index.ids,subtype,IdDict{Any,Vector{String}}()),xf,String[])
        source=get(index.by_scope,"transformer:$id",nothing)
        source===nothing || return deepcopy(source)
    end
    nothing
end

function _source_phase_preservation_scan(net,subtype,xf)
    sources=_source_phase_records(net)
    for (id,target) in get(get(net,"transformer",Dict()),subtype,Dict())
        target === xf || continue
        for source in sources
            get(source,"scope",nothing)=="transformer:$id" && return deepcopy(source)
        end
    end
    nothing
end

# Source phase-relation records that can be matched: objects in the
# `_meta.powerio_source_semantics.transformer_phase_relations` array. Anything
# else (a malformed record, a non-array list, missing metadata) matches no
# transformer. The indexed lookup inside `analyze` and the direct scan share
# this, so a malformed record has the same effect on both paths.
function _source_phase_records(net)
    meta=get(net,"_meta",nothing)
    semantics=meta isa AbstractDict ? get(meta,"powerio_source_semantics",nothing) : nothing
    sources=semantics isa AbstractDict ? get(semantics,"transformer_phase_relations",nothing) : nothing
    sources isa AbstractVector || return AbstractDict[]
    AbstractDict[source for source in sources if source isa AbstractDict]
end

# Transformer object => ids per subtype, and the first relation for each scope.
function _source_phase_index(net)
    by_scope=Dict{Any,Any}()
    for source in _source_phase_records(net)
        get!(by_scope,get(source,"scope",nothing),source)
    end
    ids=Dict{String,IdDict{Any,Vector{String}}}()
    for (subtype,group) in get(net,"transformer",Dict())
        group isa AbstractDict || continue
        objects=get!(()->IdDict{Any,Vector{String}}(),ids,subtype)
        for (id,target) in group
            push!(get!(()->String[],objects,target),string(id))
        end
    end
    (;ids,by_scope)
end

function _phase_source_note(ev)
    sp=get(ev,"source_preservation",nothing)
    sp isa AbstractDict || return ""
    ll=get(sp,"leadlag","?"); status=get(sp,"status","indeterminate")
    status=="verified" && return "; source leadlag=$ll verified"
    status=="not_applicable" && return ""
    status=="known_mismatch" &&
        return "; SOURCE MISMATCH: leadlag=$ll implies clock $(sp["source_clock"]), converted clock $(sp["target_clock"])"
    "; converted-model relation only; source leadlag=$ll unverified"
end

function _phase_windings(net, subtype, xf)
    r=(;kind="transformer",id="",subtype,component=xf)
    roles=_index_roles(net)
    out=Dict{String,Any}[]
    for (k,e) in enumerate(_connection_endpoints(r))
        cfg = subtype=="n_winding" && e.raw isa AbstractDict ? get(e.raw,"configuration","WYE") :
            subtype=="delta_wye" ? (k==1 ? "DELTA" : "WYE") :
            subtype=="wye_delta" ? (k==1 ? "WYE" : "DELTA") : "WYE"
        roll = subtype=="n_winding" && e.raw isa AbstractDict ? get(e.raw,"delta_roll",1) :
            subtype=="delta_wye" ? -1 : 1
        d=_connection_evidence(net,r,e;roles)
        d["configuration"]=deepcopy(cfg)
        d["delta_roll"]=deepcopy(roll)
        d["v_nom"]=deepcopy(subtype=="n_winding" && e.raw isa AbstractDict ? get(e.raw,"v_nom",nothing) :
            get(xf,k==1 ? "v_nom_from" : "v_nom_to",nothing))
        d["winding"]=k
        push!(out,deepcopy(d))
    end
    out
end

function _phase_order_for(w, phase_order)
    tm=w["terminal_map"]; rs=w["resolved_roles"]
    phases=[t for (t,r) in zip(tm,rs) if r=="phase"]
    supplied=phase_order isa AbstractDict && haskey(phase_order,w["bus"])
    order = supplied ? phase_order[w["bus"]] :
        Set(phases)==Set(["1","2","3"]) ? ["1","2","3"] :
        Set(phases)==Set(["a","b","c"]) ? ["a","b","c"] :
        Set(phases)==Set(["A","B","C"]) ? ["A","B","C"] : nothing
    order===nothing && return (nothing,"unavailable","phase_correspondence_missing")
    (_index_strings(order) && length(order)==3 && length(unique(order))==3 && Set(order)==Set(phases)) ||
        return (nothing,"explicit","invalid_phase_correspondence")
    (collect(order),supplied ? "explicit" : "conventional_labels",nothing)
end

function _phase_connection_letter(w; reference=false)
    cfg=uppercase(string(w["configuration"]))
    base=cfg=="WYE" ? "y" : cfg=="DELTA" ? "d" : "?"
    reference && (base=uppercase(base))
    # Accessibility is evidence about a represented terminal, not a ground bond.
    if cfg=="WYE" && "neutral" in w["resolved_roles"]
        base*=reference ? "N" : "n"
    end
    base
end

function _phase_coils!(w, order)
    tm=w["terminal_map"]; rs=w["resolved_roles"]
    pos=findall(==("phase"),rs); neutral=findfirst(==("neutral"),rs)
    cfg=uppercase(string(w["configuration"]))
    roll=w["delta_roll"]
    v=Dict(order[k]=>cis(-2π*(k-1)/3) for k in 1:3)
    coils=ComplexF64[]; incidence=Dict{String,Any}[]
    for (j,p) in enumerate(pos)
        q=cfg=="WYE" ? neutral : pos[mod1(j+roll,3)]
        push!(coils,v[tm[p]]-(q===nothing || rs[q]=="neutral" ? 0 : v[tm[q]]))
        push!(incidence,Dict{String,Any}("positive_position"=>p,"negative_position"=>q,
            "positive_terminal"=>tm[p],"negative_terminal"=>q===nothing ? nothing : tm[q],
            "reference"=>q===nothing ? "implicit_zero_reference" : "terminal_difference"))
    end
    w["coil_incidence"]=incidence
    coils
end

# Phase angles for the phase terminals of a single coil, from an explicit
# `phase_order` that contains them or from the conventional label set they
# belong to. Returns (order, source, reason) as `_phase_order_for` does.
function _phase_order_for_subset(w, phase_order)
    phases=[t for (t,r) in zip(w["terminal_map"],w["resolved_roles"]) if r=="phase"]
    supplied=phase_order isa AbstractDict && haskey(phase_order,w["bus"])
    if supplied
        order=phase_order[w["bus"]]
        (_index_strings(order) && length(order)==3 && length(unique(order))==3 && issubset(phases,order)) ||
            return (nothing,"explicit","invalid_phase_correspondence")
        return (collect(order),"explicit",nothing)
    end
    for order in (["1","2","3"],["a","b","c"],["A","B","C"])
        issubset(phases,order) && return (order,"conventional_labels",nothing)
    end
    (nothing,"unavailable","phase_correspondence_missing")
end

# The coil of a one- or two-terminal map is its first terminal minus its second
# (a lone terminal is a coil to earth); neutral and earth terminals sit at zero.
function _single_coil!(w, order)
    tm=w["terminal_map"]; rs=w["resolved_roles"]
    angle_of(k)=rs[k]=="phase" ? cis(-2π*(findfirst(==(tm[k]),order)-1)/3) : 0.0im
    q=length(tm)==2 ? 2 : nothing
    w["coil_incidence"]=[Dict{String,Any}("positive_position"=>1,"negative_position"=>q,
        "positive_terminal"=>tm[1],"negative_terminal"=>q===nothing ? nothing : tm[2],
        "reference"=>q===nothing ? "implicit_zero_reference" : "terminal_difference")]
    angle_of(1)-(q===nothing ? 0.0im : angle_of(2))
end

# Rated voltage used to find the higher-voltage winding, or `nothing` when the
# winding carries none. `wye_delta` and `delta_wye` store line-to-line ratings
# and `single_phase` coil voltages on both sides, so they compare directly; an
# `n_winding` wye winding stores its line-to-neutral coil voltage, so it is
# scaled to line-to-line.
function _phase_line_voltage(w, subtype)
    vn=w["v_nom"]
    vn===nothing && return nothing
    subtype=="n_winding" && uppercase(string(w["configuration"]))=="WYE" ? sqrt(3)*vn : float(vn)
end

# Rated voltages within this relative difference count as equal. A wye coil
# voltage is stored line-to-neutral, so an equal line voltage comes back from
# √3·v_nom with the rounding of the authored value: 6350 V against 11 kV differs
# by 1.3e-4. Two windings with genuinely different ratings differ by far more
# than 0.1 %.
const _HV_EQUAL_RTOL = 1e-3

# The relation restated from the higher-voltage winding, as IEC 60076-1 §7
# names vector groups: the higher-voltage winding is the reference, the clock is
# the lag of the other winding behind it. Equal rated voltages keep the
# authored reference.
function _hv_vector_group!(result, a, b, subtype, single_coil)
    va=_phase_line_voltage(a,subtype); vb=_phase_line_voltage(b,subtype)
    (va===nothing || vb===nothing) && return result
    clock=result["clock"]
    hv,lv,c = vb > va*(1+_HV_EQUAL_RTOL) ? (b,a,mod(12-clock,12)) : (a,b,clock)
    letters = single_coil ? "Ii" :
        _phase_connection_letter(hv;reference=true)*_phase_connection_letter(lv)
    result["hv_winding"]=hv["winding"]
    result["hv_clock"]=c
    result["hv_vector_group"]=letters*string(c)
    result
end

"""
    transformer_phase_relation(net, subtype, xfmr;
        phase_order=Dict(), from_winding=1, to_winding=2, declared_vector_group=nothing)

Describe the ideal effective phase relation from one authored winding to another.
Returns JSON-compatible connection/provenance evidence, a string `display_label`,
and `status` (`known`, `partial`, `unknown`, or `unsupported`). A clock is present
only for a uniform balanced three-phase displacement or for a single coil per
side (below); failed inference is never 0.

`phase_order` maps bus IDs to three explicitly corresponding phase labels in
0°, −120°, +120° order. Absent an explicit map, only the `1/2/3`, `a/b/c` or
`A/B/C` conventions supply angles: complete for three-phase windings, a subset
for a single coil. Role membership alone supplies no angle.
Indices refer to original windings (1=from, 2=to for two-bus subtypes); uppercase
connection letters denote the reference winding, not necessarily HV. The
optional declared nameplate string is preserved separately and never used to
infer a transfer. No input is modified. See the transformer phase reporting guide.

A `single_phase` unit with one coil per side (a one- or two-terminal map, the
coil running from its first terminal to its second) has a clock too: 0 when the
two coils are in phase and 6 when one is reversed against the terminal labels,
as in IEC 60076-1 §7.2.2 (`Ii0`, `Ii6`). A coil across two phases on one side
and from a phase to neutral on the other gives an odd clock. Coils on different
phases (for example `a`–`n` against `b`–`n`) give the displacement between those
phases, such as 4 or 8, which is not an IEC designation.

When both windings carry a rated voltage, a known relation also reports
`hv_winding`, `hv_clock` and `hv_vector_group`: the same relation restated from
the higher-voltage winding (by `v_nom_from`/`v_nom_to`, or by line-to-line
rating for `n_winding`), which is how IEC 60076-1 names vector groups. For a step-up unit
`hv_clock` is `(12 − clock) mod 12`. Ratings within 0.1 % of each other count as
equal and keep the authored reference.
"""
function transformer_phase_relation(net::Dict{String,Any}, subtype::String, xfmr::Dict{String,Any};
        phase_order=Dict(), from_winding::Int=1, to_winding::Int=2,
        declared_vector_group=get(xfmr,"vector_group",nothing))
    ws=_phase_windings(net,subtype,xfmr)
    result=Dict{String,Any}("schema_version"=>"1.0", "subtype"=>subtype,
        "knowledge_ids"=>["PSK-000006"],"status"=>"unknown","reason"=>nothing,
        "clock"=>nothing,"displacement_degrees"=>nothing,"display_label"=>"?",
        "declared_vector_group"=>deepcopy(declared_vector_group),
        "declared_provenance"=>declared_vector_group===nothing ? "absent" : "authored_unverified",
        "from_winding"=>from_winding,"to_winding"=>to_winding,"windings"=>ws,
        "orientation"=>"ordered_reference_to_target_not_HV_LV",
        "voltage_reference"=>"balanced_phase_to_neutral_or_delta_virtual_neutral",
        "angle_convention"=>"target minus reference; clock = -displacement/30 mod 12",
        "derivation"=>"positive_ratio_ideal_coil_equations",
        "unassessed"=>["loaded_voltage_drop","nameplate_equivalence","network_loop_compatibility",
            "grounding","solver_label_support","tap_feasibility"])
    result["source_preservation"]=_source_phase_preservation(net,subtype,xfmr)
    finish(status,reason)=begin result["status"]=status;result["reason"]=reason;result end
    (1<=from_winding<=length(ws) && 1<=to_winding<=length(ws) && from_winding!=to_winding) ||
        return finish("unknown","winding_reference_unavailable")
    a,b=ws[from_winding],ws[to_winding]
    prefix=_phase_connection_letter(a;reference=true)*_phase_connection_letter(b)
    subtype=="single_phase" && all(w -> count(==("phase"),w["resolved_roles"])<3,(a,b)) && (prefix="Ii")
    subtype=="center_tap" && (prefix="Ii")
    subtype=="single_phase_autotransformer" && (prefix="Ia")
    subtype=="open_delta_regulator" && (prefix="OD")
    result["connection_label"]=prefix
    result["display_label"]=prefix*"?"
    for w in (a,b)
        w["reason"]===nothing || return finish("unknown",w["reason"])
        tm=w["terminal_map"]; rs=w["resolved_roles"]
        length(unique(tm))==length(tm) || return finish("unknown","duplicate_terminal")
        count(==("neutral"),rs)<=1 || return finish("unknown","multiple_winding_neutrals")
    end
    subtype in ("single_phase","wye_delta","delta_wye","n_winding") ||
        return finish("unsupported","subtype_has_no_supported_three_phase_clock")
    # Positive real ratios/taps change magnitude only. Reject authored sign or
    # complex ambiguity rather than silently treating a phase reversal as zero.
    for field in ("tap","tap_ratio","v_nom_from","v_nom_to")
        v=get(xfmr,field,nothing); v===nothing && continue
        _index_number(v) && isfinite(v) && v>0 || return finish("unknown","nonpositive_or_nonscalar_ratio")
    end
    single_coil = subtype=="single_phase" && all(w -> length(w["terminal_map"]) in (1,2) &&
        count(==("phase"),w["resolved_roles"])>=1 &&
        all(in(("phase","neutral")),w["resolved_roles"]),(a,b))
    if single_coil
        for w in (a,b)
            vn=w["v_nom"]
            vn===nothing || (_index_number(vn) && isfinite(vn) && vn>0) ||
                return finish("unknown","invalid_nominal_winding_voltage")
            order,source,reason=_phase_order_for_subset(w,phase_order)
            w["phase_order"]=order;w["phase_order_source"]=source
            w["phase_angles_degrees"]=order===nothing ? nothing : [0,-120,120]
            reason===nothing || return finish(reason=="phase_correspondence_missing" ? "partial" : "unknown",reason)
        end
        ua=[_single_coil!(a,a["phase_order"])]; ub=[_single_coil!(b,b["phase_order"])]
    else
    for w in (a,b)
        cfg=uppercase(string(w["configuration"]))
        cfg in ("WYE","DELTA") || return finish("unsupported","winding_configuration")
        rs=w["resolved_roles"]
        cfg=="DELTA" && "neutral" in rs && return finish("unknown","delta_contains_neutral")
        count(==("phase"),rs)==3 || return finish("partial","not_three_phase")
        if cfg=="DELTA"
            roll=w["delta_roll"]
            roll isa Integer && !(roll isa Bool) && roll in (-1,1) ||
                return finish("unsupported","delta_roll_domain")
        end
    end
    for w in (a,b)
        vn=w["v_nom"]
        vn===nothing || (_index_number(vn) && isfinite(vn) && vn>0) ||
            return finish("unknown","invalid_nominal_winding_voltage")
        order,source,reason=_phase_order_for(w,phase_order)
        w["phase_order"]=order;w["phase_order_source"]=source
        w["phase_angles_degrees"]=order===nothing ? nothing : [0,-120,120]
        reason===nothing || return finish(reason=="phase_correspondence_missing" ? "partial" : "unknown",reason)
    end
    ua=_phase_coils!(a,a["phase_order"]); ub=_phase_coils!(b,b["phase_order"])
    end
    rot=[(ua[k]/ub[k])/abs(ua[k]/ub[k]) for k in eachindex(ua)]
    result["coil_displacements_degrees"]=[rad2deg(angle(z)) for z in rot]
    residual=maximum(abs(z-rot[1]) for z in rot)
    result["uniform_rotation_residual"]=residual
    residual<=1e-10 || return finish("unsupported","nonuniform_phase_relation")
    displacement=rad2deg(angle(rot[1]))
    clock=mod(round(Int,-displacement/30),12)
    abs(rot[1]-cis(-clock*π/6))<=1e-10 || return finish("unsupported","nonclock_displacement")
    result["clock"]=clock
    result["displacement_degrees"]=clock<=6 ? -30*clock : 360-30*clock
    result["display_label"]=prefix*string(clock)
    _hv_vector_group!(result,a,b,subtype,single_coil)
    finish("known",nothing)
end

function _transformer_phase_summary(net,subtype,xf;phase_order=Dict())
    ws=_phase_windings(net,subtype,xf)
    relations=[transformer_phase_relation(net,subtype,xf;phase_order,to_winding=k) for k in 2:length(ws)]
    isempty(relations) && return Dict{String,Any}("status"=>"unknown","display_label"=>"?","relations"=>relations)
    length(relations)==1 && return merge(relations[1],Dict{String,Any}("relations"=>relations))
    letters=join(_phase_connection_letter(w;reference=k==1) for (k,w) in enumerate(ws))
    Dict{String,Any}("status"=>"partial","reason"=>"multiwinding_has_pairwise_relations",
        "display_label"=>letters*"?","clock"=>nothing,"relations"=>relations,
        "declared_vector_group"=>deepcopy(get(xf,"vector_group",nothing)))
end

# String consumers stay string-valued. Context-free legacy calls are explicitly
# incomplete; they cannot recover network roles or phase correspondence.
_derive_vector_group(net::Dict{String,Any},subtype::String,xf::Dict{String,Any};kwargs...) =
    transformer_phase_relation(net,subtype,xf;kwargs...)["display_label"]
_derive_vector_group(subtype::String,xf::Dict{String,Any}) =
    _derive_vector_group(Dict{String,Any}(),subtype,xf)
