# Read-only AC role bookkeeping (#410), within the represented-terminal domain
# associated with PSK-000002. Connection physics remains owned by device/map checks.
const _CONVENTION_ROLES = ("phase", "neutral", "earth")

# RFC 6901 pointers: array positions in paths are zero-based; map_position and
# winding in semantic evidence retain the package's one-based convention.
_terminal_pointer(parts...) = "/" * join((replace(string(p), "~"=>"~0", "/"=>"~1") for p in parts), "/")

# One authored terminal reference. A large case has several per element, so the
# path and the record of a reference (`_usage_path`, `_usage_record`) are built
# only for the few that are reported.
struct _TerminalUse
    label::String
    kind::String
    subtype::Union{Nothing,String}
    id::String
    bus::Any
    field::String
    position::Union{Nothing,Int}    # one-based; `nothing` for a scalar field
    winding::Union{Nothing,Int}
    status::String
end

function _usage_path(u::_TerminalUse)
    element = u.subtype === nothing ? (u.kind,u.id) : (u.kind,u.subtype,u.id)
    winding = u.winding === nothing ? () : ("windings",u.winding-1)
    position = u.position === nothing ? () : (u.position-1,)
    _terminal_pointer(element..., winding..., u.field, position...)
end

_usage_record(u::_TerminalUse, path=_usage_path(u)) = Dict{String,Any}("label"=>u.label,
    "path"=>path, "bus"=>u.bus, "component_type"=>u.kind, "component_id"=>u.id,
    "field"=>u.field, "map_position"=>u.position, "winding"=>u.winding,
    "reference_status"=>u.status)

# The records of `uses` in path order.
_usage_records(uses) = sort!([_usage_record(u) for u in uses]; by=row->row["path"])

# The first `limit` records of `uses` in path order. The path of a reference is
# built only when it can come before the last one kept: `kind` opens the path,
# and no kind is the beginning of another.
function _first_usage_records(uses, limit::Int)
    kept = Tuple{String,_TerminalUse}[]
    limit == 0 && return Dict{String,Any}[]
    for u in uses
        if length(kept) == limit
            last_path, last_use = kept[end]
            u.kind > last_use.kind && continue
            path = _usage_path(u)
            path < last_path || continue
            pop!(kept)
        else
            path = _usage_path(u)
        end
        insert!(kept, searchsortedlast(kept, path; lt=(a,b) -> _path_of(a) < _path_of(b)) + 1, (path,u))
    end
    Dict{String,Any}[_usage_record(u, path) for (path,u) in kept]
end
_path_of(path::String) = path
_path_of(kept::Tuple) = first(kept)

function _terminal_usage_inventory(net)
    usage = _TerminalUse[]
    unassessed = String[]
    raw_buses = get(net, "bus", Dict())
    buses = raw_buses isa AbstractDict ? raw_buses : Dict()
    raw_buses isa AbstractDict || push!(unassessed, "/bus")

    function record(labels, kind, id, bus, field;
                    declaration=false, subtype=nothing, winding=nothing, scalar=false)
        use(label, position, status) =
            _TerminalUse(label, kind, subtype, id, bus, field, position, winding, status)
        _index_strings(labels) || push!(unassessed, _usage_path(use("", nothing, "")))
        labels isa AbstractVector || return
        b = bus isa AbstractString ? get(buses, bus, nothing) : nothing
        names = b isa AbstractDict ? get(b, "terminal_names", nothing) : nothing
        for (position, label) in enumerate(labels)
            label isa AbstractString || continue
            status = declaration ? "declared" : !(b isa AbstractDict) ? "unknown_bus" :
                !_index_strings(names) ? "unassessed" : label in names ? "resolved" : "unknown_terminal"
            push!(usage, use(label, scalar ? nothing : position, status))
        end
    end

    for id in sort!(collect(keys(buses)))
        bus = buses[id]
        if !(bus isa AbstractDict)
            push!(unassessed, _terminal_pointer("bus", id)); continue
        end
        record(get(bus,"terminal_names",nothing), "bus",id,id,"terminal_names"; declaration=true)
        if haskey(bus,"perfectly_grounded_terminals")
            record(bus["perfectly_grounded_terminals"], "bus",id,id,"perfectly_grounded_terminals")
        end
        if haskey(bus,"neutral_terminal")
            nt = bus["neutral_terminal"]
            # A scalar metadata reference has no array index in its path.
            if nt isa AbstractString
                record([nt], "bus",id,id,"neutral_terminal"; scalar=true)
            else
                push!(unassessed, _terminal_pointer("bus",id,"neutral_terminal"))
            end
        end
    end

    for kind in ("load", "generator", "ibr", "shunt", "voltage_source", "capacitor")
        collection = get(net,kind,Dict())
        if !(collection isa AbstractDict)
            push!(unassessed,_terminal_pointer(kind)); continue
        end
        for id in sort!(collect(keys(collection)))
            c = collection[id]
            if !(c isa AbstractDict)
                push!(unassessed,_terminal_pointer(kind,id)); continue
            end
            record(get(c,"terminal_map",nothing), kind,id,get(c,"bus",nothing),"terminal_map")
        end
    end

    # Reuse #409's curated endpoint traversal; never infer winding mappings.
    for kind in ("line", "switch", "transformer")
        collection = get(net,kind,Dict())
        if !(collection isa AbstractDict)
            push!(unassessed,_terminal_pointer(kind)); continue
        end
        if kind == "transformer"
            for (subtype, group) in collection
                if !(subtype in TRANSFORMER_SUBTYPES) || !(group isa AbstractDict)
                    push!(unassessed,_terminal_pointer(kind,subtype))
                end
            end
        end
    end
    for r in _connection_records(net)
        parts = r.subtype === nothing ? (r.kind,r.id) : (r.kind,r.subtype,r.id)
        if !(r.component isa AbstractDict)
            push!(unassessed,_terminal_pointer(parts...)); continue
        end
        if r.subtype in WINDING_LIST_SUBTYPES && !(get(r.component,"windings",nothing) isa AbstractVector)
            push!(unassessed,_terminal_pointer(parts...,"windings")); continue
        end
        for e in _connection_endpoints(r)
            field = e.winding !== nothing ? "terminal_map" :
                e.side == "from" ? "terminal_map_from" : "terminal_map_to"
            record(e.map, r.kind,r.id,e.bus,field; subtype=r.subtype, winding=e.winding)
        end
    end
    (;usage, unassessed_paths=sort!(unique(unassessed)))
end

# Reference statuses that point at a problem come first among the witnesses.
const _USAGE_WITNESS_PRIORITY = ("unknown_bus", "unknown_terminal", "unassessed", "resolved", "declared")

"""
    _terminal_usage_report(usage; ledger=false, witness_limit=20) -> Dict

Bounded view of the terminal usage inventory. The full ledger has one row per
authored terminal reference (hundreds of thousands on a large feeder), so the
result carries counts by reference status and component type plus up to
`witness_limit` example rows, problem statuses first and then by path. Pass
`ledger=true` to include every row under `usage` as well.

The witnesses are the first `witness_limit` rows taken rank by rank, in path
order within a rank. The records of all other references are never built.
"""
function _terminal_usage_report(usage; ledger::Bool=false, witness_limit::Int=20)
    by_status = Dict{String,Int}(); by_type = Dict{String,Int}()
    for u in usage
        by_status[u.status] = get(by_status, u.status, 0) + 1
        by_type[u.kind] = get(by_type, u.kind, 0) + 1
    end
    witnesses = Dict{String,Any}[]
    for status in _USAGE_WITNESS_PRIORITY
        room = witness_limit - length(witnesses)
        room > 0 && haskey(by_status, status) || continue
        append!(witnesses, _first_usage_records((u for u in usage if u.status == status), room))
    end
    out = Dict{String,Any}(
        "usage_summary" => Dict{String,Any}("n_references" => length(usage),
            "by_reference_status" => by_status, "by_component_type" => by_type),
        "usage_witnesses" => witnesses,
        "usage_witness_limit" => witness_limit,
        "usage_witnesses_truncated" => length(usage) > witness_limit,
        "usage_ledger_included" => ledger)
    ledger && (out["usage"] = _usage_records(usage))
    out
end

"""
    _check_terminal_conventions(net, findings, n_checks; ledger=false, witness_limit=20) -> Dict

Inventory explicit role declarations and authored AC terminal references without
mutating or reclassifying input. Unknown map references retain their integrity
owner; resolved component references enrich the bus-unclassified Finding.
"""
function _check_terminal_conventions(net, findings, n_checks;
                                     ledger::Bool=false, witness_limit::Int=20)
    witness_limit >= 0 || throw(ArgumentError("terminal_usage_witness_limit must be at least 0"))
    inventory = _terminal_usage_inventory(net)
    declarations = Dict{String,Any}[]
    invalid = Dict{String,Any}[]
    explicit = haskey(net,"terminal_conventions")
    tc = get(net,"terminal_conventions",nothing)
    if explicit
        if !(tc isa AbstractDict)
            push!(invalid,Dict{String,Any}("path"=>"/terminal_conventions", "expected"=>"object"))
        else
            for role in _CONVENTION_ROLES
                labels = get(tc,role,String[])
                if !_index_strings(labels)
                    push!(invalid,Dict{String,Any}("path"=>_terminal_pointer("terminal_conventions",role),
                        "expected"=>"array_of_strings"))
                end
                labels isa AbstractVector || continue
                for (i,label) in enumerate(labels)
                    label isa AbstractString || continue
                    push!(declarations,Dict{String,Any}("label"=>label,"role"=>role,
                        "path"=>_terminal_pointer("terminal_conventions",role,i-1)))
                end
            end
        end
    end
    result = Dict{String,Any}("role_source"=>explicit ? "declared" : "inferred",
        "status"=>"assessed", "declarations"=>declarations,
        "unassessed_paths"=>inventory.unassessed_paths, "invalid_declarations"=>invalid,
        "resolved_roles"=>nothing,
        "unclassified_labels"=>String[], "unused_labels"=>nothing,
        "knowledge_ids"=>["PSK-000002"])
    merge!(result, _terminal_usage_report(inventory.usage; ledger, witness_limit))
    (haskey(net,"bus") || explicit) && (n_checks[] += 1)
    for detail in invalid
        push!(findings,Finding(ERROR,"E.CONV.DECLARATION_INVALID",:domain_rules,:network,nothing,
            "Terminal-role declaration does not have the supported shape.",detail))
    end
    if !isempty(invalid)
        result["role_source"] = "invalid"
        result["status"] = "indeterminate"
        return result
    end

    if !explicit && haskey(net,"bus")
        push!(findings,Finding(WARNING,"W.CONV.TERMINAL_ROLES_INFERRED",:domain_rules,:network,nothing,
            "No terminal_conventions block: legacy bus-name inference is used where terminal names can be assessed.",
            Dict{String,Any}("role_source"=>"inferred", "rule"=>"n_or_N_is_neutral")))
    end
    # Explicit declaration facts do not depend on whether every bus is valid.
    # _index_roles also checks bus shapes, so reserve it for legacy inference.
    roles = explicit ? _terminal_roles(net) :
        get(net,"bus",Dict()) isa AbstractDict ? _index_roles(net) : nothing
    if roles === nothing
        result["status"] = "indeterminate"
        return result
    end
    result["resolved_roles"] = Dict{String,Any}(role=>sort!(collect(labels)) for (role,labels) in
        zip(_CONVENTION_ROLES,(roles.phase,roles.neutral,roles.earth)))
    if !explicit
        isempty(inventory.unassessed_paths) || (result["status"]="indeterminate")
        return result
    end
    # A label the case DECLARES a phase but that the naming convention would
    # read as a neutral. The declaration is what is meant; the report exists
    # because not every consumer honors it yet (bus-level limits and the
    # solution checks still fall back to the name).
    lookalikes = sort!([label for label in roles.phase if _is_convention_neutral(label)])
    if !isempty(lookalikes)
        push!(findings,Finding(WARNING,"W.CONV.PHASE_NAMED_AS_NEUTRAL",:domain_rules,:network,nothing,
            "terminal_conventions declares $(join(repr.(lookalikes), ", ")) as phase, " *
            "but the name follows the neutral naming convention. Bus-level voltage " *
            "limits and solution checks may still treat it as the neutral.",
            Dict{String,Any}("labels"=>lookalikes, "declared_role"=>"phase",
                             "naming_convention_role"=>"neutral")))
    end

    sets = (roles.phase, roles.neutral, roles.earth)
    for (ia,ib) in ((1,2),(1,3),(2,3))
        labels = sort!(collect(intersect(sets[ia],sets[ib])))
        isempty(labels) && continue
        names = [_CONVENTION_ROLES[ia],_CONVENTION_ROLES[ib]]
        push!(findings,Finding(ERROR,"E.CONV.ROLE_OVERLAP",:domain_rules,:network,nothing,
            "Terminal labels are declared in multiple role lists.",
            Dict{String,Any}("labels"=>labels,"roles"=>names,
                "declarations"=>[d for d in declarations if d["label"] in labels && d["role"] in names])))
    end
    raw_buses = get(net,"bus",Dict())
    buses = raw_buses isa AbstractDict ? raw_buses : Dict()
    for id in sort!(collect(keys(buses)))
        b = buses[id]
        b isa AbstractDict || continue
        names = get(b,"terminal_names",nothing)
        _index_strings(names) || continue
        neuts = sort!(unique([t for t in names if t in roles.neutral]))
        if length(unique(_conductor_neutrals(b, roles.neutral)))>1
            push!(findings,Finding(WARNING,"W.CONV.MULTIPLE_NEUTRALS",:domain_rules,:bus,id,
                "Bus carries multiple terminals classified as neutral.",
                Dict{String,Any}("terminals"=>neuts,"path"=>_terminal_pointer("bus",id,"terminal_names"))))
        end
        haskey(b,"neutral_terminal") || continue
        nt = b["neutral_terminal"]
        # `nothing` is the materialized "no neutral" for a bus that carries no
        # declared neutral label (see `_materialize_terminal_roles!`).
        nt === nothing && isempty(neuts) && continue
        matched = nt isa AbstractString ? [_CONVENTION_ROLES[i] for i in 1:3 if nt in sets[i]] : String[]
        # Role-overlap Findings own ambiguity; do not duplicate that root error.
        nt isa AbstractString && nt in names && ("neutral" in matched) && continue
        detail = Dict{String,Any}("label"=>nt,"path"=>_terminal_pointer("bus",id,"neutral_terminal"),
            "declared_roles"=>matched,"expected_neutral_labels"=>neuts,
            "reason"=>!(nt isa AbstractString) ? "metadata_shape" : !(nt in names) ? "unknown_terminal" : "not_declared_neutral",
            "declarations"=>[d for d in declarations if d["label"]==nt])
        push!(findings,Finding(ERROR,"E.CONV.BUS_ROLE_CONFLICT",:domain_rules,:bus,id,
            "Bus neutral_terminal metadata conflicts with the declared terminal roles or bus terminals.",detail))
    end

    classified = union(sets...)
    missing = [u for u in inventory.usage if !(u.label in classified) &&
        u.field!="neutral_terminal" && u.status in ("declared","resolved")]
    labels = sort!(unique([u.label for u in missing]))
    result["unclassified_labels"] = labels
    if !isempty(labels)
        bus_ids = sort!(unique([u.bus for u in missing]))
        # A widely used label left out of the declaration affects most of the
        # case, so the transported evidence is capped like the result unless
        # the full ledger was requested. `usage` is in path order.
        cap(rows) = ledger ? rows : rows[1:min(end, witness_limit)]
        shown = ledger ? _usage_records(missing) : _first_usage_records(missing, witness_limit)
        push!(findings,Finding(WARNING,"W.CONV.TERMINAL_UNCLASSIFIED",:domain_rules,:bus,
            length(bus_ids)==1 ? only(bus_ids) : nothing,
            "Existing AC terminals are in none of the declared role lists; legacy consumers treat them as phases.",
            Dict{String,Any}("labels"=>labels,
                "buses"=>cap(bus_ids),"n_buses"=>length(bus_ids),
                "buses_truncated"=>length(cap(bus_ids)) < length(bus_ids),
                "usage"=>shown,"n_usage"=>length(missing),
                "usage_truncated"=>length(shown) < length(missing),
                "witness_limit"=>ledger ? nothing : witness_limit)))
    end
    if isempty(inventory.unassessed_paths)
        used = Set(u.label for u in inventory.usage)
        unused = sort!(collect(setdiff(classified,used)))
        result["unused_labels"] = unused
        if !isempty(unused)
            push!(findings,Finding(INFO,"I.CONV.UNUSED_LABEL",:domain_rules,:network,nothing,
                "Declared terminal-role labels are unused in the supported AC representation.",
                Dict{String,Any}("labels"=>unused,
                    "declarations"=>[d for d in declarations if d["label"] in unused])))
        end
    else
        result["status"] = "indeterminate"
    end
    result
end
