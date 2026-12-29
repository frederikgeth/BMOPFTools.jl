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

# The authored terminal references of a case. A large case has several per element and
# nearly all are sound, so only their number is kept, by element kind and status, with the
# ids of the elements. Their `_TerminalUse`s are read from the records on request.
struct _TerminalUsage
    net::Dict{String,Any}
    judged::Vector{_TerminalUse}    # every reference of the elements that are not sound
    sound::Vector{@NamedTuple{kind::String, status::String, ids::Vector{String}, n::Int}}
    labels::Set{String}             # of all references
    unassessed_paths::Vector{String}
end

_n_references(usage::_TerminalUsage) =
    length(usage.judged) + sum(s -> s.n, usage.sound; init=0)

# All references with one of these statuses, in no particular order.
function _uses_with_status(usage::_TerminalUsage, statuses)
    uses = filter(u -> u.status in statuses, usage.judged)
    for s in usage.sound
        s.status in statuses && _append_uses!(uses, usage, s, s.ids)
    end
    uses
end

function _append_uses!(uses, usage::_TerminalUsage, s, ids)
    found = _TerminalUse[]
    foreach(id -> _element_uses!(found, String[], usage.net, s.kind, id), ids)
    append!(uses, Iterators.filter(u -> u.status == s.status, found))
end

# The records of the first `limit` references with this status, in path order. An
# element has at least one, so the first `limit` elements of a kind are enough.
function _first_records_with_status(usage::_TerminalUsage, status, limit::Int)
    uses = filter(u -> u.status == status, usage.judged)
    n_sound = 0
    for s in sort(usage.sound; by=s -> s.kind)
        s.status == status && n_sound < limit || continue
        # The slash that follows the id takes part in the order of the paths.
        paths = [_terminal_pointer(id, "") for id in s.ids]
        first_ids = s.ids[partialsortperm(paths, 1:min(limit, length(paths)))]
        _append_uses!(uses, usage, s, first_ids)
        n_sound += s.n
    end
    _first_usage_records(uses, limit)
end

const _DEVICE_KINDS = (:load, :generator, :ibr, :shunt, :voltage_source, :capacitor)

function _terminal_usage_inventory(net)
    t = _topology_tables(net)
    usage = _TerminalUsage(net, _TerminalUse[], [], Set{String}(), String[])
    (; unassessed_paths) = usage
    get(net, "bus", Dict()) isa AbstractDict || push!(unassessed_paths, "/bus")
    for kind in (_DEVICE_KINDS..., :line, :switch, :transformer)
        get(net, String(kind), Dict()) isa AbstractDict ||
            push!(unassessed_paths, _terminal_pointer(kind))
    end

    readable = _collect_bus_uses!(usage, t)
    for kind in _DEVICE_KINDS
        table = getfield(t, kind)
        _collect_element_uses!(usage, t, readable, kind, table.id, (("terminal_map", table.bus, table.terminal_map),))
    end
    for (kind, table) in ((:line, t.line), (:switch, t.switch))
        _collect_element_uses!(usage, t, readable, kind, table.id,
            (("terminal_map_from", table.bus_from, table.terminal_map_from),
             ("terminal_map_to", table.bus_to, table.terminal_map_to)))
    end
    transformers = get(net, "transformer", Dict())
    if transformers isa AbstractDict
        for (subtype, group) in transformers
            subtype in TRANSFORMER_SUBTYPES && group isa AbstractDict ||
                push!(unassessed_paths, _terminal_pointer("transformer", subtype))
        end
    end
    for record in _transformer_records(net)
        _connection_uses!(usage.judged, unassessed_paths, net, record)
    end
    foreach(u -> push!(usage.labels, u.label), usage.judged)
    sort!(unique!(unassessed_paths))
    usage
end

# Buses are read from their records, because the tables do not hold what a case says
# about `neutral_terminal`. Returns for each bus whether its terminals are a list of names.
function _collect_bus_uses!(usage::_TerminalUsage, t::NetworkTables)
    readable = zeros(Bool, length(t.bus.id))
    is_used = zeros(Bool, length(t.node.terminal.pool))     # label is declared by a sound bus
    declared = String[]; resolved = String[]
    n_declared = n_resolved = 0
    for (b, id) in enumerate(t.bus.id)
        record = usage.net["bus"][id]
        names = record isa AbstractDict ? get(record, "terminal_names", nothing) : nothing
        readable[b] = _index_strings(names)
        n = readable[b] ? _n_sound_references(record, names) : nothing
        if n === nothing
            _bus_uses!(usage.judged, usage.unassessed_paths, usage.net, id)
            continue
        end
        foreach(k -> is_used[t.node.terminal.code[k]] = true, bus_nodes(t, b))
        isempty(names) || push!(declared, id)
        n == 0 || push!(resolved, id)
        n_declared += length(names); n_resolved += n
    end
    push!(usage.sound, (kind="bus", status="declared", ids=declared, n=n_declared),
                       (kind="bus", status="resolved", ids=resolved, n=n_resolved))
    union!(usage.labels, t.node.terminal.pool[is_used])
    readable
end

# The number of references that a bus makes to its own terminals, or `nothing` when one
# of them is not sound.
function _n_sound_references(record, names)
    grounds = get(record, "perfectly_grounded_terminals", String[])
    _index_strings(grounds) && all(in(names), grounds) || return nothing
    haskey(record, "neutral_terminal") || return length(grounds)
    neutral = record["neutral_terminal"]
    neutral isa AbstractString && neutral in names ? length(grounds) + 1 : nothing
end

# `ends` holds `(field, buses, maps)` for each terminal map of a kind.
function _collect_element_uses!(usage::_TerminalUsage, t, readable, kind::Symbol, ids, ends)
    sound = String[]; n = 0
    for (i, id) in enumerate(ids)
        if all(((key, buses, maps),) -> _is_resolved(t, kind, key, buses, maps, i) && readable[buses[i]], ends)
            push!(sound, id)
            n += sum(((_, _, maps),) -> length(maps[i]), ends)
        else
            _element_uses!(usage.judged, usage.unassessed_paths, usage.net, String(kind), id)
        end
    end
    push!(usage.sound, (kind=String(kind), status="resolved", ids=sound, n=n))
end

# ── References of one element, from its record ──

function _element_uses!(uses, unassessed, net, kind::String, id)
    kind == "bus" && return _bus_uses!(uses, unassessed, net, id)
    record = net[kind][id]
    if kind in ("line", "switch")
        _connection_uses!(uses, unassessed, net, (; kind, id, subtype=nothing, component=record))
    elseif record isa AbstractDict
        _map_uses!(uses, unassessed, net, get(record, "terminal_map", nothing),
                   kind, id, get(record, "bus", nothing), "terminal_map")
    else
        push!(unassessed, _terminal_pointer(kind, id))
    end
end

function _map_uses!(uses, unassessed, net, labels, kind, id, bus, field;
                    declaration=false, subtype=nothing, winding=nothing, scalar=false)
    use(label, position, status) =
        _TerminalUse(label, kind, subtype, id, bus, field, position, winding, status)
    _index_strings(labels) || push!(unassessed, _usage_path(use("", nothing, "")))
    labels isa AbstractVector || return
    buses = get(net, "bus", nothing)
    b = bus isa AbstractString && buses isa AbstractDict ? get(buses, bus, nothing) : nothing
    names = b isa AbstractDict ? get(b, "terminal_names", nothing) : nothing
    for (position, label) in enumerate(labels)
        label isa AbstractString || continue
        status = declaration ? "declared" : !(b isa AbstractDict) ? "unknown_bus" :
            !_index_strings(names) ? "unassessed" : label in names ? "resolved" : "unknown_terminal"
        push!(uses, use(label, scalar ? nothing : position, status))
    end
end

function _bus_uses!(uses, unassessed, net, id)
    bus = net["bus"][id]
    bus isa AbstractDict || return push!(unassessed, _terminal_pointer("bus", id))
    record(labels, field; kw...) = _map_uses!(uses, unassessed, net, labels, "bus", id, id, field; kw...)
    record(get(bus, "terminal_names", nothing), "terminal_names"; declaration=true)
    haskey(bus, "perfectly_grounded_terminals") &&
        record(bus["perfectly_grounded_terminals"], "perfectly_grounded_terminals")
    if haskey(bus, "neutral_terminal")
        nt = bus["neutral_terminal"]
        # A scalar metadata reference has no array index in its path.
        nt isa AbstractString ? record([nt], "neutral_terminal"; scalar=true) :
            push!(unassessed, _terminal_pointer("bus", id, "neutral_terminal"))
    end
end

# Reuse #409's curated endpoint traversal; never infer winding mappings.
function _connection_uses!(uses, unassessed, net, r)
    parts = r.subtype === nothing ? (r.kind, r.id) : (r.kind, r.subtype, r.id)
    r.component isa AbstractDict || return push!(unassessed, _terminal_pointer(parts...))
    if r.subtype in WINDING_LIST_SUBTYPES && !(get(r.component, "windings", nothing) isa AbstractVector)
        return push!(unassessed, _terminal_pointer(parts..., "windings"))
    end
    for e in _connection_endpoints(r)
        field = e.winding !== nothing ? "terminal_map" :
            e.side == "from" ? "terminal_map_from" : "terminal_map_to"
        _map_uses!(uses, unassessed, net, e.map, r.kind, r.id, e.bus, field; subtype=r.subtype, winding=e.winding)
    end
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
function _terminal_usage_report(usage::_TerminalUsage; ledger::Bool=false, witness_limit::Int=20)
    by_status = Dict{String,Int}(); by_type = Dict{String,Int}()
    add!(counts, key, n) = n == 0 || (counts[key] = get(counts, key, 0) + n)
    for u in usage.judged
        add!(by_status, u.status, 1); add!(by_type, u.kind, 1)
    end
    for s in usage.sound
        add!(by_status, s.status, s.n); add!(by_type, s.kind, s.n)
    end
    n_references = _n_references(usage)
    witnesses = Dict{String,Any}[]
    for status in _USAGE_WITNESS_PRIORITY
        room = witness_limit - length(witnesses)
        room > 0 && haskey(by_status, status) || continue
        append!(witnesses, _first_records_with_status(usage, status, room))
    end
    out = Dict{String,Any}(
        "usage_summary" => Dict{String,Any}("n_references" => n_references,
            "by_reference_status" => by_status, "by_component_type" => by_type),
        "usage_witnesses" => witnesses,
        "usage_witness_limit" => witness_limit,
        "usage_witnesses_truncated" => n_references > witness_limit,
        "usage_ledger_included" => ledger)
    ledger && (out["usage"] = _usage_records(_uses_with_status(usage, _USAGE_WITNESS_PRIORITY)))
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
    merge!(result, _terminal_usage_report(inventory; ledger, witness_limit))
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
    for id in _buses_to_judge(net, roles)
        b = net["bus"][id]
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
    missing = issubset(inventory.labels, classified) ? _TerminalUse[] :
        filter!(u -> !(u.label in classified) && u.field!="neutral_terminal",
                _uses_with_status(inventory, ("declared","resolved")))
    labels = sort!(unique([u.label for u in missing]))
    result["unclassified_labels"] = labels
    if !isempty(labels)
        bus_ids = sort!(unique([u.bus for u in missing]))
        # A widely used label left out of the declaration affects most of the
        # case, so the transported evidence is capped like the result unless
        # the full ledger was requested. The rows are in path order.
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
        unused = sort!(collect(setdiff(classified,inventory.labels)))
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

# The buses, in sorted order, that may have more than one conductor neutral or whose
# `neutral_terminal` may conflict with the declared roles.
function _buses_to_judge(net, roles)
    t = _topology_tables(net)
    (; terminal, grounded) = t.node
    is_neutral = Bool[label in roles.neutral for label in terminal.pool]
    is_reference = Bool[label == _GROUNDED_REFERENCE_LABEL for label in terminal.pool]
    function may_have_fault(b, id)
        record = net["bus"][id]
        record isa AbstractDict || return false
        nodes = bus_nodes(t, b)
        neutrals = Iterators.filter(n -> is_neutral[terminal.code[n]], nodes)
        count(n -> !(is_reference[terminal.code[n]] && grounded[n]), neutrals) <= 1 || return true
        haskey(record, "neutral_terminal") || return false
        nt = record["neutral_terminal"]
        !(nt === nothing ? isempty(neutrals) : any(n -> terminal[n] == nt, neutrals))
    end
    [id for (b, id) in enumerate(t.bus.id) if may_have_fault(b, id)]
end
