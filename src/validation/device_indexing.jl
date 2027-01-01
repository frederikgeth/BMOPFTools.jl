# Package-owned device indexing evidence (PSK-000002). This is not a new
# connection model. Keep counts aligned with the native consumers documented in
# docs/src/device_indexing.md; do not infer a neutral from an arbitrary last slot.
_index_strings(x) = x isa AbstractVector && all(t -> t isa AbstractString, x)
_index_number(x) = x isa Real && !(x isa Bool)
_index_numbers(x) = x isa AbstractVector && all(_index_number, x)
_index_shape(x) = x isa AbstractVector ? Dict{String,Any}("kind"=>"vector", "length"=>length(x)) :
    Dict{String,Any}("kind"=>x === nothing ? "missing" : x isa Number ? "scalar" : "invalid")

# Scans every bus, so callers that run per component rely on the analysis memo.
_index_roles(net) = _memoized(() -> _index_roles_uncached(net), :index_roles, net)

function _index_roles_uncached(net)
    tc = get(net, "terminal_conventions", nothing)
    if tc isa AbstractDict
        all(k -> _index_strings(get(tc,k,String[])), ("phase","neutral","earth")) || return nothing
    elseif haskey(net,"terminal_conventions")
        return nothing
    end
    buses = get(net,"bus",Dict())
    buses isa AbstractDict || return nothing
    all(b -> b isa Dict && _index_strings(get(b,"terminal_names",String[])), values(buses)) || return nothing
    _terminal_roles(net)
end

function _index_bus_neutral(net, bid, roles=_index_roles(net))
    roles === nothing && return nothing
    b = get(get(net,"bus",Dict()),bid,nothing)
    b isa Dict || return nothing
    # A materialized field may help legacy callers; explicit conventions win.
    roles.inferred && get(b,"neutral_terminal",nothing) isa String &&
        return b["neutral_terminal"]
    names = get(b,"terminal_names",String[])
    _index_strings(names) || return nothing
    ns = [t for t in names if t in roles.neutral]
    # A distinct, perfectly grounded node-0 return is not the conductor neutral.
    cn = _conductor_neutrals(b, roles.neutral)
    length(cn)==1 && return only(cn)
    length(ns)==1 ? only(ns) : nothing
end

# The neutral label and the number of conductor neutrals of each bus looked up so
# far, for the `roles` of this case. Kept for one analysis run, like `_index_roles`.
struct _NeutralTable
    roles::TerminalRoles
    label::Dict{String,Union{Nothing,String}}
    count::Dict{String,Int}
end
_NeutralTable(roles) = _NeutralTable(roles, Dict{String,Union{Nothing,String}}(), Dict{String,Int}())

function _index_neutral_table(net, roles)
    table = _memoized(() -> _NeutralTable(roles), :index_neutrals, net)
    table.roles === roles ? table : _NeutralTable(roles)
end

# `_index_bus_neutral` for a declared bus, looked up once per bus.
_table_bus_neutral(neutrals::_NeutralTable, net, bid) =
    get!(() -> _index_bus_neutral(net,bid,neutrals.roles), neutrals.label, bid)

# The role of each terminal of `tm` on bus `bid`, and the reason why they cannot be
# used for indexing, or `nothing`: `(reason, roles)`.
function _index_terminal_roles(net, bid, tm, roles)
    _index_strings(tm) || return ("terminal_map_shape", String[])
    buses = get(net,"bus",nothing)
    b = buses isa AbstractDict ? get(buses,bid,nothing) : nothing
    b isa Dict || return ("unknown_bus", String[])
    roles===nothing && return ("role_declaration_shape", String[])
    neutrals = _index_neutral_table(net, roles)
    nn = _table_bus_neutral(neutrals, net, bid)
    role(t) = begin
        roles.inferred && t==nn && return "neutral"
        n = (t in roles.phase) + (t in roles.neutral) + (t in roles.earth)
        n==0 ? "unclassified" : n>1 ? "ambiguous" :
            t in roles.phase ? "phase" : t in roles.neutral ? "neutral" : "earth"
    end
    rs = String[role(t) for t in tm]
    names = get(b,"terminal_names",String[])
    reason = any(t -> !(t in names),tm) ? "unknown_terminal" :
        any(r -> r in ("ambiguous","unclassified"),rs) ? "unresolved_roles" :
        get!(() -> length(_conductor_neutrals(b, roles.neutral)), neutrals.count, bid) > 1 ? "multiple_bus_neutrals" :
        "earth" in rs ? "unsupported_earth_conductor" : nothing
    (reason, rs)
end

# The terminal roles of one device and what its arrays index. The evidence
# dictionary that goes into a Finding is built on request
# (`_index_evidence`), because most devices raise none.
struct _DeviceIndexContext
    kind::String
    bus::Any
    terminal_map::Any
    topology::Any
    role_source::String
    reason::Union{Nothing,String}
    roles::Vector{String}
    n::Union{Nothing,Int}
    neutral::Bool
    domain::String
end

function _device_index_context(net, kind, id, c; roles=_index_roles(net))
    bid = kind=="bus" ? id : get(c,"bus",nothing)
    tm = get(c,kind=="bus" ? "terminal_names" : "terminal_map",nothing)
    topology = kind=="ibr" ? get(c,"topology","FOUR_LEG") :
        kind=="bus" ? "BUS" : get(c,"configuration","WYE")
    role_source = roles===nothing ? "invalid" : roles.inferred ? "inferred" : "declared"
    reason, rs = _index_terminal_roles(net,bid,tm,roles)
    context(n, neutral, domain) = _DeviceIndexContext(kind, bid, tm, topology,
        role_source, reason, rs, n, neutral, domain)
    reason===nothing || return context(nothing, false, "unassessed")
    np=count(==("phase"),rs); nn=count(==("neutral"),rs)
    n, domain = _index_domain(kind,topology,length(tm),np)
    context(n, nn>0, domain)
end

# The entries of a per-phase array of a device with `nt` terminals, `np` of them phases,
# and what the entries index.
function _index_domain(kind, topology, nt, np)::Tuple{Union{Nothing,Int},String}
    if kind=="bus"
        (np,"phase")
    elseif kind=="voltage_source"
        (topology in ("WYE","SINGLE_PHASE") ? np : nothing,"phase")
    elseif topology=="SINGLE_PHASE" && nt==2
        (1,"terminal_pair")
    elseif (kind=="generator" && topology=="DELTA" ||
            kind=="ibr" && topology=="THREE_LEG") && nt==2
        # One coil across the pair, like a two-terminal SINGLE_PHASE unit: one
        # P/Q entry, and one or two per-conductor current ratings that act as a
        # single limit on the one coil current.
        (1,"terminal_pair")
    elseif topology in ("DELTA","THREE_LEG")
        (kind=="load" && nt==2 ? 1 : nt, "cyclic_coil")
    elseif topology in ("WYE","FOUR_LEG")
        (np,"phase_to_reference")
    else
        (nothing,"unassessed")
    end
end

"The machine-readable evidence of a [`_DeviceIndexContext`](@ref), a new Dict per call."
function _index_evidence(ctx::_DeviceIndexContext)
    tm = ctx.terminal_map
    evidence = Dict{String,Any}("bus"=>ctx.bus,"topology"=>ctx.topology,
        "field"=>ctx.kind=="bus" ? "terminal_names" : "terminal_map",
        "indexing_domain"=>"connection_terminals","observed_shape"=>_index_shape(tm),
        "terminal_map"=>tm,"map_positions"=>_index_strings(tm) ? collect(eachindex(tm)) : Int[],
        "resolved_roles"=>ctx.roles, "role_source"=>ctx.role_source,
        "knowledge_ids"=>["PSK-000002"],
        "status"=>ctx.reason===nothing ? "assessed" : "indeterminate", "reason"=>ctx.reason)
    ctx.reason===nothing && (evidence["n_phase"] = ctx.n)
    evidence
end

function _index_field!(findings, kind, id, c, ctx, field, lengths;
                       scalar=false, code="W.INT.DIM_MISMATCH", section=:integrity,
                       severity=WARNING, domain=ctx.domain, required=false, problem=nothing)
    v=get(c,field,nothing)
    # An explicit null is not an absent s_max (`_s_max_shape_issue`); a null entry
    # is an unlimited one, also in a case that did not pass through `parse_bmopf`.
    s_max_given=field=="s_max" && haskey(c,field)
    v===nothing && !required && !s_max_given && return 0
    s_max_given && v isa AbstractVector && (v=replace(v,nothing=>Inf))
    allowed=sort!(unique(collect(lengths)))
    valid=(_index_numbers(v) && length(v) in allowed) || (scalar && _index_number(v))
    valid && return 0
    d=merge(_index_evidence(ctx),Dict{String,Any}("field"=>field,"indexing_domain"=>domain,
        "expected_lengths"=>allowed,"scalar_allowed"=>scalar,"observed_shape"=>_index_shape(v)))
    problem===nothing || (d["reason"]="limit_on_grounded_return")
    observed = v isa AbstractVector ? "$(length(v)) entries" :
        v === nothing ? "no value" : v isa Number ? "a scalar" : "a value that is not a vector"
    push!(findings,Finding(severity,code,section,Symbol(kind),id,
        "$kind '$id': $field has $observed" *
        (v isa AbstractVector && length(v) in allowed ? ", not all numeric" : "") *
        "; the $domain indexing contract allows $(join(allowed, " or "))." * (problem===nothing ? "" : " "*problem),d))
    1
end

"""
    _s_max_shape_issue(value, n; empty_is_absent) -> Union{Nothing,String}

What is wrong with the shape of an `s_max` field on an element with `n` coils
(generator, IBR) or `n` conductors (line, linecode, switch), or `nothing` when it
is absent (`value === missing`) or has `n` entries. `s_max` is never padded,
truncated or broadcast, so a plain number is refused, also for `n == 1`: an entry
without a limit is `Inf`, stored as `null` in a file. An explicit null for the
whole field is refused, because on a line it could mean "unlimited" or "take the
linecode's rating". `empty_is_absent` is true for generators and IBRs, whose empty
limit arrays mean "no authored limits" (docs/src/device_indexing.md); on a line an
empty array would cancel the linecode's rating.

The OPF builders refuse a record with an issue, and the integrity check reports
it as `W.INT.DIM_MISMATCH`.
"""
function _s_max_shape_issue(value, n::Integer; empty_is_absent::Bool)
    value === missing && return nothing
    value === nothing && return "an explicit null, not a vector,"
    if value isa AbstractVector
        all(x -> x === nothing || _index_number(x), value) ||
            return "an entry that is not a number"
        length(value) == n && return nothing
        empty_is_absent && isempty(value) && return nothing
        return "$(length(value)) $(length(value) == 1 ? "entry" : "entries")"
    end
    return "a single value, not a vector,"
end

# Shared by the OPF builders and the integrity check. `owner` starts the sentence
# ("Line 'l1'") and `unit` says what one entry belongs to.
_s_max_shape_message(owner, issue, n, unit) =
    "$owner: s_max has $issue but the element has $n $unit$(n == 1 ? "" : "s"). " *
    "Supply one entry per $unit; for one without a limit write Inf (null in a JSON file)."

_branch_s_max_finding(kind, id, owner, value, issue, n, refused) =
    Finding(WARNING, "W.INT.DIM_MISMATCH", :integrity, kind, id,
        _s_max_shape_message(owner, issue, n, "conductor") * " The OPF refuses $refused.",
        Dict{String,Any}("field" => "s_max", "expected_lengths" => [n],
            "observed_shape" => _index_shape(value), "indexing_domain" => "conductor"))

# The devices and buses whose array sizes the columns do not clear are judged on their
# records, and so are the generators, IBRs and voltage sources, which are few.
function _check_device_dimensions!(net, findings)
    t=_topology_tables(net); roles=_index_roles(net)
    check(kind, id) = _check_device_dimension!(findings,net,kind,id,net[kind][id],roles)
    plain=_plain_nodes(t,roles)
    count_issues=0
    for i in eachindex(t.load.id)
        _has_sized_load(t,plain,i) || (count_issues+=check("load",t.load.id[i]))
    end
    for i in eachindex(t.bus.id)
        _has_sized_bounds(t,plain,i) || (count_issues+=check("bus",t.bus.id[i]))
    end
    for (kind,table) in (("generator",t.generator),("ibr",t.ibr),("voltage_source",t.voltage_source))
        count_issues+=sum(id -> check(kind,id),table.id;init=0)
    end
    count_issues
end

@enum _PlainRole::UInt8 _NOT_PLAIN _PLAIN_PHASE _PLAIN_NEUTRAL

# The role of each node as `_index_terminal_roles` resolves it, where the label alone
# decides: it has one role, not that of earth, and its bus has no second conductor
# neutral, no neutral that only the bus itself names and no faulty terminal list.
function _plain_nodes(t::NetworkTables, roles)
    plain=fill(_NOT_PLAIN,length(t.node.terminal))
    roles===nothing && return plain
    pool=t.node.terminal.pool
    of_label=map(pool) do label
        (label in roles.phase)+(label in roles.neutral)+(label in roles.earth)==1 || return _NOT_PLAIN
        label in roles.phase ? _PLAIN_PHASE : label in roles.neutral ? _PLAIN_NEUTRAL : _NOT_PLAIN
    end
    is_neutral=Bool[label in roles.neutral for label in pool]
    is_reference=Bool[label==_GROUNDED_REFERENCE_LABEL for label in pool]
    code=t.node.terminal.code
    for b in eachindex(t.bus.id)
        _is_shown_in_full(t,:bus,b,_NODE_FIELDS) || continue
        nodes=bus_nodes(t,b)
        count(n -> is_neutral[code[n]] && !(is_reference[code[n]] && t.node.grounded[n]),nodes)<=1 || continue
        roles.inferred && any(n -> t.node.role[n]==NEUTRAL && !is_neutral[code[n]],nodes) && continue
        foreach(n -> plain[n]=of_label[code[n]],nodes)
    end
    plain
end

# Whether the columns show these fields of an element as the case has them, so that
# `extras` holds none, not even a null.
function _is_shown_in_full(t::NetworkTables, kind::Symbol, i, keys)
    fields=get(t.extras,(kind,Int32(i)),nothing)
    fields===nothing || !any(key -> haskey(fields,key),keys)
end

_all_plain(plain, nodes) = !isempty(nodes) && all(n -> plain[n]!=_NOT_PLAIN,nodes)
_n_phases(plain, nodes) = count(n -> plain[n]==_PLAIN_PHASE,nodes)

function _has_sized_load(t::NetworkTables, plain, i)
    (;load)=t
    _is_resolved(t,:load,"terminal_map",load.bus,load.terminal_map,i) || return false
    _is_shown_in_full(t,:load,i,("configuration","p_nom","q_nom")) || return false
    nodes=load.terminal_map[i]
    _all_plain(plain,nodes) || return false
    n,_=_index_domain("load",something(load.configuration[i],"WYE"),length(nodes),_n_phases(plain,nodes))
    n===nothing || n>0 && length(load.p_nom[i])==length(load.q_nom[i])==n
end

function _has_sized_bounds(t::NetworkTables, plain, b)
    (;bus)=t
    nodes=bus_nodes(t,b)
    _all_plain(plain,nodes) || return false
    n=_n_phases(plain,nodes)
    sized(key, column, n) = _is_shown_in_full(t,:bus,b,(key,)) && length(column[b]) in (0,n)
    sized("v_min",bus.v_min,n) && sized("v_max",bus.v_max,n) &&
        sized("vpn_min",bus.vpn_min,n) && sized("vpn_max",bus.vpn_max,n) &&
        sized("vpp_min",bus.vpp_min,n*(n-1)÷2) && sized("vpp_max",bus.vpp_max,n*(n-1)÷2) &&
        # A phase-to-neutral bound needs a neutral.
        (n<length(nodes) || isempty(bus.vpn_min[b]) && isempty(bus.vpn_max[b]))
end

# Returns the number of fields of the wrong size.
function _check_device_dimension!(findings, net, kind, id, c, roles)
    c isa Dict || return 0
    count_issues=0
    ctx=_device_index_context(net,kind,id,c;roles)
    if ctx.reason!==nothing
        # Reference/declaration errors retain their existing owners. This
        # records the consequence for indexing, rather than guessing.
        push!(findings,Finding(WARNING,"W.INT.DEVICE_INDEXING_UNASSESSED",:integrity,
            Symbol(kind),id,"$kind '$id': device indexing cannot be assessed.",_index_evidence(ctx)))
        return 0
    end
    n=ctx.n; n===nothing && return 0
    if kind=="load"
        for field in ("p_nom","q_nom")
            count_issues+=_index_field!(findings,kind,id,c,ctx,field,[n];required=true)
        end
    elseif kind=="bus"
        for field in ("v_min","v_max","vpn_min","vpn_max","vpp_min","vpp_max")
            pair=startswith(field,"vpp_")
            count_issues+=_index_field!(findings,kind,id,c,ctx,field,[pair ? n*(n-1)÷2 : n];
                domain=pair ? "unordered_phase_pair" : "phase",problem=_return_entry_problem(roles,c,field))
        end
        if !ctx.neutral && any(f -> haskey(c,f),("vpn_min","vpn_max"))
            push!(findings,Finding(WARNING,"W.INT.DEVICE_INDEXING_UNASSESSED",:integrity,:bus,id,
                "Bus '$id': phase-to-neutral bounds lack an identified neutral reference.",
                merge(_index_evidence(ctx),Dict{String,Any}("status"=>"indeterminate",
                    "reason"=>"vpn_reference_missing","fields"=>[f for f in ("vpn_min","vpn_max") if haskey(c,f)]))))
        end
    else
        for field in ("p_min","p_max","q_min","q_max","s_max","cost")
            kind=="voltage_source" && field=="s_max" && continue
            count_issues+=_index_field!(findings,kind,id,c,ctx,field,field=="cost" ? [n] : [0,n])
        end
        if kind=="ibr"
            for field in ("r_filter","x_filter")
                count_issues+=_index_field!(findings,kind,id,c,ctx,field,[n])
            end
            if haskey(c,"p_avail") && !_index_number(c["p_avail"])
                count_issues+=_index_field!(findings,kind,id,c,ctx,"p_avail",Int[];
                    scalar=true,domain="device_total")
            end
        end
        if kind in ("generator","ibr")
            pair=ctx.domain=="terminal_pair"
            sizes=pair ? [0,1,2] : ctx.neutral ? [0,n,n+1] : [0,n]
            count_issues+=_index_field!(findings,kind,id,c,ctx,"i_max",sizes;
                domain=pair ? "pair_conductors_same_current" : ctx.neutral ? "phases_then_neutral" : ctx.domain)
            v=get(c,"i_max",nothing)
            if !pair && ctx.neutral && n>1 && _index_numbers(v) && length(v)==n
                push!(findings,Finding(WARNING,"W.INT.IMAX_NO_NEUTRAL",:integrity,Symbol(kind),id,
                    "$kind '$id': i_max omits the neutral return rating.",
                    merge(_index_evidence(ctx),Dict{String,Any}("field"=>"i_max","indexing_domain"=>"phases_then_neutral",
                        "observed_shape"=>_index_shape(v),"expected_lengths"=>[n,n+1]))))
            end
        else
            tm=c["terminal_map"]; b=net["bus"][c["bus"]]
            grounded=get(b,"perfectly_grounded_terminals",String[])
            grounded isa AbstractVector || (grounded=String[])
            sizes=[k for k in 0:length(tm) if all(t -> t in grounded,tm[k+1:end])]
            for field in ("v_magnitude","v_angle")
                count_issues+=_index_field!(findings,kind,id,c,ctx,field,sizes;
                    domain="terminal_reference_prefix",required=true)
            end
            vm=get(c,"v_magnitude",nothing); va=get(c,"v_angle",nothing)
            if _index_numbers(vm) && _index_numbers(va) && length(vm) in sizes &&
                length(va) in sizes && length(vm)!=length(va)
                # Each individually admissible prefix still needs its mate.
                count_issues+=_index_field!(findings,kind,id,c,ctx,"v_angle",[length(vm)];
                    domain="matching_reference_prefix")
            end
        end
    end
    count_issues
end

# `v_min`/`v_max` bound the magnitude to earth of each PHASE terminal of a bus.
# Entry k belongs to the k-th phase terminal in `terminal_names` order; neutral
# and protective-earth terminals have no entry. A source's `v_magnitude` is also
# a magnitude to earth, but follows the source's own `terminal_map`. The helpers
# below bring both onto bus terminal labels, so they are never compared by array
# position.

"""
    _bound_vector_terminals(bus, roles) -> Vector{String}

The terminals of `bus` that have an entry in `v_min`/`v_max`, in entry order, as
the OPF builder (`_add_voltage_bounds!`) reads those vectors:
[`_bus_phase_terminals`](@ref) with the neutral found by its role label. This
is not `_sequence_phase_terminals`: the builder goes by labels only, so without
`terminal_conventions` a neutral named only by the bus's `neutral_terminal`
field still has an entry. A vector of any other length is refused by the OPF.
"""
function _bound_vector_terminals(bus, roles)
    names = get(bus, "terminal_names", nothing)
    _index_strings(names) || return String[]
    return _bus_phase_terminals(roles, bus, _neutral_terminal(bus, roles.neutral))
end

"""
    _bus_phase_limit(bus, roles, field) -> (values, reason)

The `field` (`"v_min"` or `"v_max"`) entry of each terminal in
[`_bound_vector_terminals`](@ref), as a `Dict` from terminal label to value.
`values` is empty when the field is absent. A scalar, which the OPF build
refuses, is read as applying to every phase terminal. A vector of a length the
OPF refuses cannot be assigned to terminals: `values` is then empty and `reason`
says why. `reason` also names a NaN entry, which no comparison can use.
"""
function _bus_phase_limit(bus, roles, field)
    v = get(bus, field, nothing)
    none = Dict{String,Float64}()
    v === nothing && return none, nothing
    # Without readable terminal names there is nothing to match, whatever the
    # vector; `_source_phase_setpoints` gives that reason.
    _index_strings(get(bus, "terminal_names", nothing)) || return none, nothing
    terminals = _bound_vector_terminals(bus, roles)
    has_nan = any(x -> x isa Real && isnan(x), v isa AbstractVector ? v : (v,)) ?
        "$(field)_has_nan" : nothing
    if _index_number(v)
        # A further neutral has a vector entry, but a scalar phase limit says
        # nothing about it.
        neutral = _declared_bus_neutral(roles, bus)
        return Dict{String,Float64}(t => Float64(v) for t in terminals
                                    if t != neutral && !(t in roles.neutral)), has_nan
    end
    _index_numbers(v) || return none, "$(field)_not_numeric"
    length(v) == length(terminals) || return none, "$(field)_length_mismatch"
    return Dict{String,Float64}(t => Float64(x) for (t, x) in zip(terminals, v)), has_nan
end

# A perfectly grounded terminal is held at 0 V and the OPF applies no bus bound
# there, so its 0 V setpoint is not compared with one. A nonzero setpoint on a
# grounded terminal contradicts the grounding and is still compared.
_grounded_zero(grounded, terminal, vm) = iszero(vm) && terminal in grounded

"""
    _source_phase_setpoints(vs, bus, roles) -> (rows, reasons)

The setpoints of voltage source `vs` that a `v_min`/`v_max` entry of its `bus`
applies to: `(phase, terminal, vm)` rows, where `phase` is the index of the
terminal's entry in those vectors. Rows follow the bus order, so they do not
depend on the order of the source's map. The bus neutral, earth terminals and a
0 V setpoint on a perfectly grounded terminal are left out; a further ungrounded
neutral-role terminal is kept, because the bound vectors have an entry for it.
`reasons` names what kept a setpoint from being read or assigned to a bus
terminal.
"""
function _source_phase_setpoints(vs, bus, roles)
    rows = @NamedTuple{phase::Int, terminal::String, vm::Float64}[]
    vm = get(vs, "v_magnitude", nothing)
    vm === nothing && return rows, ["v_magnitude_missing"]
    vms = _index_number(vm) ? [vm] : vm
    _index_numbers(vms) || return rows, ["v_magnitude_not_numeric"]
    tm = get(vs, "terminal_map", nothing)
    _index_strings(tm) && !isempty(tm) || return rows, ["terminal_map_missing_or_malformed"]
    names = get(bus, "terminal_names", nothing)
    _index_strings(names) || return rows, ["bus_terminal_names_missing_or_malformed"]
    reasons = String[]
    length(vms) > length(tm) && push!(reasons, "v_magnitude_longer_than_terminal_map")
    all(in(names), tm) || push!(reasons, "terminal_not_on_bus")
    terminals = _bound_vector_terminals(bus, roles)
    neutral = _declared_bus_neutral(roles, bus)
    grounded = _terminal_list(get(bus, "perfectly_grounded_terminals", nothing))
    # Only a trailing neutral or grounded terminal may go without a setpoint.
    any(t -> t in terminals && t != neutral && !(t in grounded), tm[length(vms)+1:end]) &&
        push!(reasons, "v_magnitude_shorter_than_terminal_map")
    for (t, x) in zip(tm, vms)
        k = t == neutral ? nothing : findfirst(==(t), terminals)
        k === nothing && continue
        isfinite(x) || (push!(reasons, "v_magnitude_not_finite"); continue)
        _grounded_zero(grounded, t, x) && continue
        push!(rows, (phase=k, terminal=String(t), vm=Float64(x)))
    end
    return sort!(rows; by=r -> r.phase), unique!(reasons)
end

# Whether the integrity pass reports the cause named by `reason` (from the two
# helpers above) for this source and bus, found by running that pass's own shape
# check on the pair. A reason about a field's value or length (`v_...`) needs a
# Finding on that field: an unassessed device index, for example for an earth
# conductor, does not say that a bound is NaN or has the wrong length.
function _integrity_reports_setpoint_reason(net, sid, vs, bid, bus, reason)
    # That pass checks type and length only.
    (endswith(reason, "_has_nan") || endswith(reason, "_not_finite")) && return false
    pair = Dict{String,Any}("bus" => Dict{String,Any}(bid => bus),
                            "voltage_source" => Dict{String,Any}(sid => vs))
    haskey(net, "terminal_conventions") && (pair["terminal_conventions"] = net["terminal_conventions"])
    reported = Finding[]
    roles = _index_roles(pair)
    _check_device_dimension!(reported, pair, "voltage_source", sid, vs, roles)
    _check_device_dimension!(reported, pair, "bus", bid, bus, roles)
    on(kind, id) = f -> f.component_type == kind && f.component_id == id
    startswith(reason, "v_") || return any(f -> on(:voltage_source, sid)(f) &&
        f.code == "W.INT.DEVICE_INDEXING_UNASSESSED", reported)
    field = startswith(reason, "v_min") ? "v_min" : startswith(reason, "v_max") ? "v_max" : "v_magnitude"
    owner = field == "v_magnitude" ? on(:voltage_source, sid) : on(:bus, bid)
    return any(f -> owner(f) && f.code == "W.INT.DIM_MISMATCH" && f.detail["field"] == field, reported)
end

# Existing load-model Finding classes retain ownership of coefficient shapes.
function _check_load_index_fields!(net,id,load,findings; ctx=_device_index_context(net,"load",id,load))
    ctx.n===nothing && return false
    n=ctx.n; model=get(load,"model","constant_power"); issues=0
    model=="constant_power" && return true
    if get(load,"v_nom",nothing)!==nothing
        issues+=_index_field!(findings,"load",id,load,ctx,"v_nom",[1,n];scalar=true,
            code="E.LOAD.VNOM_ARITY",section=:domain_rules,severity=ERROR)
    end
    fields=model=="zip" ? ("alpha_z","alpha_i","alpha_p","beta_z","beta_i","beta_p") :
        model=="exponential" ? ("gamma_p","gamma_q") : ()
    for field in fields
        issues+=_index_field!(findings,"load",id,load,ctx,field,[1,n];scalar=true,
            code=model=="zip" ? "E.LOAD.ZIP_ARITY" : "E.LOAD.EXP_ARITY",section=:domain_rules,severity=ERROR)
    end
    issues==0
end
