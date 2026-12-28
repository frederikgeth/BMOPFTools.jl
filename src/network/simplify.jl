# network/simplify.jl
#
# Topology simplification transforms on BMOPF network dicts.
#
# All public functions return a deep-copied modified network. Outcomes are
# recorded in `net["_simplification_log"]` as plain Dicts so callers can
# inspect, filter, or serialize them without additional types.
#
# Log entry schema:
#   "operation"    — which function produced this entry
#   "code"         — machine-readable event type (see catalog below)
#   "severity"     — "info" | "warning"
#   "element_type" — "line" | "bus" | "switch"
#   "element_id"   — the specific element id (or nothing)
#   "message"      — human-readable description
#   "detail"       — optional Dict with structured extras
#
# Event code catalog:
#   SERIES_MERGE_APPROXIMATE  warning merge_series_lines     inexact merge with structured risk evidence
#   LINES_MERGED              info    merge_series_lines     two lines fused
#   LINECODE_MISMATCH         info    merge_series_lines     adjacent linecodes differ — not merged
#   TERMINAL_MISMATCH         warning merge_series_lines     terminal maps at shared bus differ — not merged
#   SWITCH_IN_CHAIN           warning merge_series_lines     switch blocks a same-linecode chain (likely user error)
#   NON_LINE_ON_BUS           info    merge_series_lines     load/shunt/etc. blocks merge at intermediate bus
#   GROUNDED_BUS              warning merge_series_lines /    bus has grounded terminals — merge/prune would drop the ground
#                                     remove_dangling_lines
#   PARALLEL_LINES            info    merge_series_lines     two lines form a parallel pair (A—B—A), not a series chain
#   LINE_REMOVED              info    remove_dangling_lines  stub line and leaf bus removed
#   SHUNT_DROPPED             warning remove_dangling_lines  pruned stub carried shunt-to-earth — feasible set may change
#   SWITCH_REMOVED            info    remove_open_switches   open switch element deleted
#   ISOLATED_BUS              warning remove_open_switches   bus has no connections after switch removal
#   SWITCH_COLLAPSED          info    collapse_closed_switches bus pair merged via closed switch
#   SWITCH_LIMIT_DROPPED      warning collapse_closed_switches collapsed switch carried an i_max/s_max — cut vanishes, limit lost
#   BOUND_DROPPED             warning collapse_closed_switches a merged bound could not be carried across the collapse
#   MERGE_CONFLICT_TERMINALS  warning collapse_closed_switches terminal-map cross-phase/partial mismatch — not collapsed
#   MERGE_CONFLICT_SOURCE     warning collapse_closed_switches both buses have voltage sources — not collapsed
#   MERGE_CONFLICT_PARALLEL   warning collapse_closed_switches a transformer, or a branch the switch does not short
#                                     conductor by conductor, spans the same two buses — not collapsed
#   PARALLEL_BRANCH_REMOVED   info /  collapse_closed_switches line or switch shorted by the collapsed switch removed;
#                             warning any π-shunt re-stamped as a bus shunt. Warning when a lost limit could bind

# ── Internal helpers ───────────────────────────────────────────────────────────

function _simlog!(net, operation, code, severity, element_type, element_id, message;
                  detail=nothing)
    entry = Dict{String,Any}(
        "operation"    => operation,
        "code"         => code,
        "severity"     => severity,
        "element_type" => element_type,
        "element_id"   => element_id,
        "message"      => message,
    )
    # The log is saved with the case, so an unlimited rating is recorded as null.
    detail !== nothing && (entry["detail"] = _jsonable(detail))
    push!(get!(net, "_simplification_log", Any[]), entry)
end

# Non-line, non-switch, non-transformer element categories that attach to a
# single bus via a `"bus"` field. `ibr` and `capacitor` are first-class
# categories and must be included alongside loads/generators/shunts/sources.
const _BUS_ATTACHED_COMPONENTS =
    ("load", "generator", "shunt", "voltage_source", "ibr", "capacitor")

# Every bus a transformer references, across both the two-bus subtypes
# (`bus_from`/`bus_to`) and the winding-list subtypes (`windings[].bus`). Read
# only — see `_redirect_bus!` for the mutating winding path.
function _xfmr_bus_refs(subtype, t)
    if subtype in WINDING_LIST_SUBTYPES
        return String[w.bus for w in _nw_windings(t) if !isempty(w.bus)]
    end
    bs = String[]
    for b in (get(t, "bus_from", nothing), get(t, "bus_to", nothing))
        b isa AbstractString && push!(bs, b)
    end
    bs
end

# Returns (line_count, nonline_count, lines_at) for all buses.
# line_count[b]    = number of lines referencing bus b
# nonline_count[b] = number of non-line elements at bus b
#                    (loads, generators, shunts, voltage_sources, ibrs,
#                     capacitors, switches, transformers)
# lines_at[b]      = vector of line ids referencing bus b
function _bus_connectivity(net)
    buses        = get(net, "bus",  Dict())
    line_count   = Dict{String,Int}(id => 0 for id in keys(buses))
    nonline_count = Dict{String,Int}(id => 0 for id in keys(buses))
    lines_at     = Dict{String,Vector{String}}()

    for (lid, l) in get(net, "line", Dict())
        for b in (get(l, "bus_from", nothing), get(l, "bus_to", nothing))
            b isa AbstractString && haskey(line_count, b) || continue
            line_count[b] += 1
            push!(get!(lines_at, b, String[]), lid)
        end
    end

    for comp in _BUS_ATTACHED_COMPONENTS
        for (_, c) in get(net, comp, Dict())
            b = get(c, "bus", nothing)
            b isa AbstractString && haskey(nonline_count, b) && (nonline_count[b] += 1)
        end
    end
    for (_, sw) in get(net, "switch", Dict())
        for b in (get(sw, "bus_from", nothing), get(sw, "bus_to", nothing))
            b isa AbstractString && haskey(nonline_count, b) && (nonline_count[b] += 1)
        end
    end
    xfmr = get(net, "transformer", Dict())
    for subtype in TRANSFORMER_SUBTYPES
        sub = get(xfmr, subtype, nothing)
        sub isa Dict || continue
        for (_, t) in sub
            for b in _xfmr_bus_refs(subtype, t)
                haskey(nonline_count, b) && (nonline_count[b] += 1)
            end
        end
    end

    line_count, nonline_count, lines_at
end

# True if any element in the network references bus_id.
function _bus_has_connections(net, bus_id)
    for (_, l) in get(net, "line", Dict())
        (get(l, "bus_from", nothing) == bus_id ||
         get(l, "bus_to",   nothing) == bus_id) && return true
    end
    for comp in _BUS_ATTACHED_COMPONENTS
        for (_, c) in get(net, comp, Dict())
            get(c, "bus", nothing) == bus_id && return true
        end
    end
    for (_, sw) in get(net, "switch", Dict())
        (get(sw, "bus_from", nothing) == bus_id ||
         get(sw, "bus_to",   nothing) == bus_id) && return true
    end
    xfmr = get(net, "transformer", Dict())
    for subtype in TRANSFORMER_SUBTYPES
        sub = get(xfmr, subtype, nothing)
        sub isa Dict || continue
        for (_, t) in sub
            bus_id in _xfmr_bus_refs(subtype, t) && return true
        end
    end
    false
end

# Rewrite every reference to old_bus as new_bus across all element types.
function _redirect_bus!(net, old_bus, new_bus)
    for (_, l) in get(net, "line", Dict())
        get(l, "bus_from", nothing) == old_bus && (l["bus_from"] = new_bus)
        get(l, "bus_to",   nothing) == old_bus && (l["bus_to"]   = new_bus)
    end
    for comp in _BUS_ATTACHED_COMPONENTS
        for (_, c) in get(net, comp, Dict())
            get(c, "bus", nothing) == old_bus && (c["bus"] = new_bus)
        end
    end
    for (_, sw) in get(net, "switch", Dict())
        get(sw, "bus_from", nothing) == old_bus && (sw["bus_from"] = new_bus)
        get(sw, "bus_to",   nothing) == old_bus && (sw["bus_to"]   = new_bus)
    end
    xfmr = get(net, "transformer", Dict())
    for subtype in TRANSFORMER_SUBTYPES
        sub = get(xfmr, subtype, nothing)
        sub isa Dict || continue
        for (_, t) in sub
            if subtype in WINDING_LIST_SUBTYPES
                # Winding-list subtypes carry buses inside `windings[].bus`;
                # mutate the raw dicts (the `_nw_windings` view is a copy).
                for w in get(t, "windings", Any[])
                    w isa AbstractDict && get(w, "bus", nothing) == old_bus &&
                        (w["bus"] = new_bus)
                end
            else
                get(t, "bus_from", nothing) == old_bus && (t["bus_from"] = new_bus)
                get(t, "bus_to",   nothing) == old_bus && (t["bus_to"]   = new_bus)
            end
        end
    end
end

# True if the line carries any non-zero π-shunt admittance to earth, either
# inline (`G_from_*`/`B_from_*`/`G_to_*`/`B_to_*` on the line, in siemens) or via
# its linecode (per-meter `G_*`/`B_*` that the model scales by `length`). A stub
# with shunt is a shunt capacitor/conductance to earth: dropping it removes an
# injection from the surviving bus's balance and can move the feasible set.
function _line_has_shunt(net, line)::Bool
    _shunt_prefix(k) = startswith(k, "G_from_") || startswith(k, "B_from_") ||
                       startswith(k, "G_to_")   || startswith(k, "B_to_")
    for (k, v) in line
        _shunt_prefix(k) && v isa Number && !iszero(v) && return true
    end
    lcid = get(line, "linecode", nothing)
    lcid isa AbstractString || return false
    lc = get(get(net, "linecode", Dict()), lcid, nothing)
    lc isa Dict || return false
    for (k, v) in lc
        _shunt_prefix(k) && v isa Number && !iszero(v) && return true
    end
    false
end

# ── Mutating implementation functions ─────────────────────────────────────────

# ── Bus-elimination passes ─────────────────────────────────────────────────────
#
# `_remove_dangling_lines!` and `_merge_series_lines!` are specified as a
# repeated scan: walk the buses in the bus collection's iteration order, log
# each blocked bus the walk passes, act on the first eligible bus, then start
# the walk again from the first bus with fresh connectivity. Rebuilding the
# connectivity and rescanning after every edit made the passes quadratic in
# network size.
#
# `_bus_elimination_pass!` reproduces that specification exactly, including
# the order and multiplicity of log entries, without rescanning:
#
#   * connectivity (`_EliminationState`) is updated in place by each edit;
#   * each bus has a cached decision (skip / log once / log on every walk /
#     act), recomputed only for the buses an edit touches, which are the only
#     buses whose inputs change;
#   * the bus a walk would act on is the smallest position whose decision is
#     "act" (a min-heap); the walk would have logged, in position order, every
#     bus before it whose decision is "log once" (not yet logged) or "log on
#     every walk";
#   * the final walk, which finds nothing to act on, logs the remaining ones;
#   * a decision that throws is kept as an error and raised only when the walk
#     would reach that bus (before any bus it would act on), after the logs
#     the walk writes before it, as the rescanning implementation did. If an
#     edit touches the bus first, its decision is recomputed.
#
# The bus collection keeps its iteration order under deletion (nothing is
# inserted), so positions are fixed for the whole pass.

# Incident lines are held as line id => multiplicity (a self-loop counts
# twice), so adding or removing a line at a high-degree bus is O(1). The
# ordered list `_bus_connectivity` would build (line-collection order, a
# self-loop twice in a row) is produced only for the degree-1 and degree-2
# candidates that read it.
mutable struct _EliminationState
    line_count::Dict{String,Int}
    nonline_count::Dict{String,Int}
    incident::Dict{String,Dict{String,Int}}
    line_pos::Dict{String,Int}              # line id => position in the line collection's order
end

function _elimination_state(net)
    line_count, nonline_count, lines_at = _bus_connectivity(net)
    line_pos = Dict{String,Int}(lid => k for (k, lid) in enumerate(keys(get(net, "line", Dict()))))
    incident = Dict{String,Dict{String,Int}}()
    for (b, lids) in lines_at, lid in lids
        counts = get!(() -> Dict{String,Int}(), incident, b)
        counts[lid] = get(counts, lid, 0) + 1
    end
    _EliminationState(line_count, nonline_count, incident, line_pos)
end

# The incident lines of `bus` in line-collection order, as `_bus_connectivity`
# lists them. Call only for low-degree buses.
function _incident_lines(s::_EliminationState, bus)
    counts = get(s.incident, bus, nothing)
    counts === nothing && return String[]
    out = String[]
    for lid in sort!(collect(keys(counts)); by=lid -> s.line_pos[lid]), _ in 1:counts[lid]
        push!(out, lid)
    end
    out
end

function _attach_line!(s::_EliminationState, bus, lid)
    counts = get!(() -> Dict{String,Int}(), s.incident, bus)
    counts[lid] = get(counts, lid, 0) + 1
end

function _detach_line_once!(s::_EliminationState, bus, lid)
    counts = s.incident[bus]
    counts[lid] -= 1
    counts[lid] == 0 && delete!(counts, lid)
    isempty(counts) && delete!(s.incident, bus)
end

# Minimal binary min-heap of positions.
function _heap_push!(h::Vector{Int}, x::Int)
    push!(h, x); i = length(h)
    while i > 1 && h[i >> 1] > h[i]
        h[i >> 1], h[i] = h[i], h[i >> 1]; i >>= 1
    end
    h
end
function _heap_pop!(h::Vector{Int})
    top = h[1]; last = pop!(h)
    if !isempty(h)
        h[1] = last; i = 1; n = length(h)
        while true
            l = 2i; r = l + 1; m = i
            l <= n && h[l] < h[m] && (m = l)
            r <= n && h[r] < h[m] && (m = r)
            m == i && break
            h[i], h[m] = h[m], h[i]; i = m
        end
    end
    top
end

# A decision is (kind, payload): kind ∈ (:skip, :once, :always, :act). For
# :once/:always the payload is a zero-argument function that writes the log
# entry; for :act it is the data the action needs.
const _SKIP = (:skip, nothing)

function _bus_elimination_pass!(net, decide, act!)
    _ordered_walk!(collect(keys(get(net, "bus", Dict()))), _elimination_state(net), decide, act!)
    net
end

# The walk over a fixed key order (buses, or switches for the closed-switch
# collapse): `decide(key, state)` and `act!(key, data, state)`, which returns
# the keys whose decisions the edit may have changed.
function _ordered_walk!(order::AbstractVector, state, decide, act!)
    pos = Dict{String,Int}(b => k for (k, b) in enumerate(order))
    live = trues(length(order))
    decision = Vector{Any}(undef, length(order))
    act_heap = Int[]; once_heap = Int[]; error_heap = Int[]; always = Set{Int}()
    function refresh!(p)
        d = try
            decide(order[p], state)
        catch err
            err isa InterruptException && rethrow()
            (:error, err)
        end
        decision[p] = d
        d[1] === :act && _heap_push!(act_heap, p)
        d[1] === :once && _heap_push!(once_heap, p)
        d[1] === :error && _heap_push!(error_heap, p)
        d[1] === :always ? push!(always, p) : delete!(always, p)
    end
    foreach(refresh!, eachindex(order))
    is(p, kind) = live[p] && decision[p][1] === kind
    while true
        while !isempty(act_heap) && !is(act_heap[1], :act)
            _heap_pop!(act_heap)
        end
        while !isempty(error_heap) && !is(error_heap[1], :error)
            _heap_pop!(error_heap)
        end
        limit = isempty(act_heap) ? length(order) + 1 : act_heap[1]
        # The walk reaches a bus whose decision threw before anything to act on.
        failing = !isempty(error_heap) && error_heap[1] < limit ? error_heap[1] : 0
        failing > 0 && (limit = failing)
        # Logs the walk passes before reaching `limit`, in position order.
        logs = Int[]
        while !isempty(once_heap) && once_heap[1] < limit
            p = _heap_pop!(once_heap)
            is(p, :once) && push!(logs, p)
        end
        for p in always
            p < limit && is(p, :always) && push!(logs, p)
        end
        for p in sort!(unique!(logs))
            decision[p][2]()
            decision[p][1] === :once && (decision[p] = _SKIP)   # logged once; skipped thereafter
        end
        failing > 0 && throw(decision[failing][2])
        limit > length(order) && break
        p = _heap_pop!(act_heap)
        touched = act!(order[p], decision[p][2], state)
        live[p] = false; delete!(always, p)
        for b in touched
            q = get(pos, b, 0)
            q > 0 && live[q] && refresh!(q)
        end
    end
    nothing
end

# ── remove_dangling_lines ──────────────────────────────────────────────────────

function _dangling_decision(net, bus_id, s, warned_grounded)
    get(s.line_count, bus_id, 0) == 1 || return _SKIP
    get(s.nonline_count, bus_id, 0) == 0 || return _SKIP
    # A grounded leaf bus is tied to earth; pruning it silently drops a
    # ground (a return path / neutral reference), changing the electrics.
    # Keep it, matching merge_series_lines' treatment of grounded buses.
    bus_obj = get(get(net, "bus", Dict()), bus_id, Dict())
    if !isempty(get(bus_obj, "perfectly_grounded_terminals", String[]))
        bus_id in warned_grounded && return _SKIP
        return (:once, () -> begin
            push!(warned_grounded, bus_id)
            _simlog!(net, "remove_dangling_lines", "GROUNDED_BUS", "warning",
                "bus", bus_id,
                "Dangling leaf bus $bus_id has grounded terminals — not pruned; " *
                "removing it would drop a ground (return path / neutral reference).",
                detail=Dict("bus" => bus_id))
        end)
    end
    (:act, nothing)
end

function _remove_dangling_line!(net, bus_id, _, s)
    lines = get(net, "line", Dict())
    lid  = only(_incident_lines(s, bus_id))
    line = lines[lid]
    near = get(line, "bus_from", nothing) == bus_id ?
           get(line, "bus_to", nothing) : get(line, "bus_from", nothing)

    # A stub with shunt admittance is a shunt-to-earth, not "nothing":
    # removing it drops an injection from the surviving bus's balance, so
    # the feasible set can shift. Negligible on LV overhead, material for
    # cable charging. Still pruned (this is a topology pass), but flagged.
    if _line_has_shunt(net, line)
        _simlog!(net, "remove_dangling_lines", "SHUNT_DROPPED", "warning",
            "line", lid,
            "Removed dangling line $lid carried non-zero shunt admittance to " *
            "earth; dropping it perturbs the nodal balance at surviving bus " *
            "$near — the feasible set may change (negligible for LV overhead, " *
            "material for cable charging).",
            detail=Dict("removed_bus" => bus_id, "surviving_bus" => near))
    end

    delete!(lines, lid)
    delete!(get(net, "bus", Dict()), bus_id)
    if near isa AbstractString && haskey(s.line_count, near)
        s.line_count[near] -= 1
        _detach_line_once!(s, near, lid)
    end
    delete!(s.line_count, bus_id); delete!(s.incident, bus_id)

    _simlog!(net, "remove_dangling_lines", "LINE_REMOVED", "info",
        "line", lid,
        "Removed dangling line $lid and its leaf bus $bus_id " *
        "(leaf has no active elements).",
        detail=Dict("removed_bus" => bus_id))
    near isa AbstractString ? (near,) : ()
end

function _remove_dangling_lines!(net)
    warned_grounded = Set{String}()
    _bus_elimination_pass!(net,
        (bus_id, s) -> _dangling_decision(net, bus_id, s, warned_grounded),
        (bus_id, data, s) -> _remove_dangling_line!(net, bus_id, data, s))
end

# ── merge_series_lines ─────────────────────────────────────────────────────────

_has_inline_shunt(l) = any(k -> startswith(k, "G_from_") || startswith(k, "B_from_") ||
    startswith(k, "G_to_") || startswith(k, "B_to_"), keys(l))

function _series_decision(net, bus_id, s, warned_buses, series_merge_policy,
                          allow_drop_bus_constraints)
    get(s.line_count, bus_id, 0) == 2 || return _SKIP
    lids = _incident_lines(s, bus_id)
    length(lids) == 2 || return _SKIP
    lines = get(net, "line", Dict())
    once(f) = bus_id in warned_buses ? _SKIP :
        (:once, () -> (push!(warned_buses, bus_id); f()))

    # Strict block: any non-line element on this bus prevents merging.
    if get(s.nonline_count, bus_id, 0) > 0
        has_switch = any(
            get(sw, "bus_from", nothing) == bus_id ||
            get(sw, "bus_to",   nothing) == bus_id
            for (_, sw) in get(net, "switch", Dict())
        )
        lids_logged = copy(lids)
        return once(() -> has_switch ?
            _simlog!(net, "merge_series_lines", "SWITCH_IN_CHAIN", "warning",
                "bus", bus_id,
                "Merge of same-linecode lines $(lids_logged[1]) and $(lids_logged[2]) at bus $bus_id " *
                "blocked by a switch — possible user error (switch in the middle of a cable run).",
                detail=Dict("lines" => lids_logged)) :
            _simlog!(net, "merge_series_lines", "NON_LINE_ON_BUS", "info",
                "bus", bus_id,
                "Merge blocked: intermediate bus $bus_id has non-line elements attached.",
                detail=Dict("lines" => lids_logged)))
    end

    # Grounded pass-through buses are electrically meaningful: a modeled
    # ground (e.g. a multi-grounded neutral point) fixes terminal voltages
    # and would be silently lost if the bus were deleted. Block the merge.
    bus_obj = get(get(net, "bus", Dict()), bus_id, nothing)
    grounded = bus_obj isa Dict ?
        String.(get(bus_obj, "perfectly_grounded_terminals", String[])) : String[]
    if !isempty(grounded)
        lids_logged = copy(lids)
        return once(() -> _simlog!(net, "merge_series_lines", "GROUNDED_BUS", "warning",
            "bus", bus_id,
            "Merge of lines $(lids_logged[1]) and $(lids_logged[2]) blocked: intermediate bus " *
            "$bus_id has grounded terminals $(grounded) — a modeled ground is " *
            "electrically meaningful and would be lost by the merge.",
            detail=Dict("lines" => lids_logged, "grounded_terminals" => grounded)))
    end

    l1_id, l2_id = lids[1], lids[2]
    # A self-loop line registers twice at its bus and would satisfy the
    # two-line gate with l1 ≡ l2; "merging" it would delete the element
    # and its bus outright. Skip — self-loops are a data error reported
    # by connectivity_analysis.
    (l1_id == l2_id) && return _SKIP
    l1 = lines[l1_id]
    l2 = lines[l2_id]
    (get(l1, "bus_from", nothing) == get(l1, "bus_to", nothing) ||
     get(l2, "bus_from", nothing) == get(l2, "bus_to", nothing)) && return _SKIP

    # Eliminating this bus must not relocate π shunts or discard study
    # constraints. A minimum current rating is valid only for a series-
    # only chain; apparent-power limits depend on the local voltage.
    constrained_fields = [k for k in ("v_min", "v_max", "vpn_min", "vpn_max",
        "vpp_min", "vpp_max", "vn_max", "vpos_min", "vpos_max", "vneg_max",
        "vzero_max", "vuf_max", "lvur_max", "pvur_max", "va_diff_min", "va_diff_max")
        if haskey(bus_obj, k)]
    lcs = get(net, "linecode", Dict())
    has_power_or_angle_limit(l) = any(k -> haskey(l, k), ("s_max", "va_diff_min", "va_diff_max")) ||
        haskey(get(lcs, get(l, "linecode", ""), Dict()), "s_max")
    has_pi = _line_has_shunt(net, l1) || _line_has_shunt(net, l2)
    drop_bounds = !isempty(constrained_fields)
    reason = if has_pi && series_merge_policy == :exact
        "PI_SHUNT_PRESENT"
    elseif (drop_bounds && (!allow_drop_bus_constraints || series_merge_policy == :exact)) ||
           has_power_or_angle_limit(l1) || has_power_or_angle_limit(l2)
        "INTERMEDIATE_CONSTRAINT"
    else
        nothing
    end
    if reason !== nothing
        return once(() -> _simlog!(net, "merge_series_lines", reason, "warning", "bus", bus_id,
            "Series merge skipped: exact circuit and constraint preservation is not supported for this chain.",
            detail=Dict("lines"=>[l1_id,l2_id], "bus_fields"=>constrained_fields)))
    end

    lc1 = get(l1, "linecode", nothing)
    lc2 = get(l2, "linecode", nothing)
    inline1 = _line_has_inline_z(l1)
    inline2 = _line_has_inline_z(l2)
    if !inline1 && !inline2 && lc1 != lc2
        return once(() -> _simlog!(net, "merge_series_lines", "LINECODE_MISMATCH", "info",
            "bus", bus_id,
            "Lines $l1_id (linecode $lc1) and $l2_id (linecode $lc2) at bus $bus_id " *
            "have different linecodes — not merged.",
            detail=Dict("line_1" => l1_id, "line_2" => l2_id,
                        "linecode_1" => lc1, "linecode_2" => lc2)))
    end

    # Resolve the non-shared endpoint and terminal maps for each line.
    if get(l1, "bus_to", nothing) == bus_id
        A          = get(l1, "bus_from", nothing)
        tmap_A     = get(l1, "terminal_map_from", String[])
        tmap_B_l1  = get(l1, "terminal_map_to",   String[])
    else
        A          = get(l1, "bus_to",   nothing)
        tmap_A     = get(l1, "terminal_map_to",   String[])
        tmap_B_l1  = get(l1, "terminal_map_from", String[])
    end

    if get(l2, "bus_from", nothing) == bus_id
        C          = get(l2, "bus_to",   nothing)
        tmap_C     = get(l2, "terminal_map_to",   String[])
        tmap_B_l2  = get(l2, "terminal_map_from", String[])
    else
        C          = get(l2, "bus_from", nothing)
        tmap_C     = get(l2, "terminal_map_from", String[])
        tmap_B_l2  = get(l2, "terminal_map_to",   String[])
    end

    # Two lines forming a 2-cycle A—B—A (both connect the same pair of
    # buses) share BOTH endpoints, so the non-shared ends resolve to the
    # same bus. Merging them would fabricate a self-loop line
    # (bus_from == bus_to) — exactly the E.CONN.SELF_LOOP data error.
    # Skip; parallel lines are not a series pair.
    if A == C
        return once(() -> _simlog!(net, "merge_series_lines", "PARALLEL_LINES", "info",
            "bus", bus_id,
            "Lines $l1_id and $l2_id both connect buses $A and $bus_id " *
            "(a parallel pair, not a series chain) — not merged.",
            detail=Dict("line_1" => l1_id, "line_2" => l2_id, "bus" => A)))
    end

    # The two segments are in series per conductor only when their maps
    # at the shared bus agree in ORDER, not merely as sets: terminal maps
    # are positional (conductor k ↔ entry k), so ["1","n"] vs ["n","1"] is
    # a phase transposition the merged single line cannot represent. Require
    # exact equality (the inline-impedance path below does the same).
    if tmap_B_l1 != tmap_B_l2
        return once(() -> _simlog!(net, "merge_series_lines", "TERMINAL_MISMATCH", "warning",
            "bus", bus_id,
            "Lines $l1_id and $l2_id share bus $bus_id but have incompatible terminal " *
            "maps there ($(tmap_B_l1) vs $(tmap_B_l2)) — not merged.",
            detail=Dict("line_1" => l1_id, "tmap_1" => tmap_B_l1,
                        "line_2" => l2_id, "tmap_2" => tmap_B_l2)))
    end

    # Inline ABSOLUTE matrices: series impedances add directly when
    # both lines are inline, series-only (no π-shunt fields), and the
    # conductor order at the shared bus matches exactly. Anything
    # else (mixed inline/linecode, shunts, permuted maps) is skipped —
    # summing would silently mis-model the corridor.
    inline_sum = nothing
    if inline1 || inline2
        R1 = _pattern_keys_to_matrix(l1, "R_series_")
        X1 = _pattern_keys_to_matrix(l1, "X_series_")
        R2 = _pattern_keys_to_matrix(l2, "R_series_")
        X2 = _pattern_keys_to_matrix(l2, "X_series_")
        mergeable = inline1 && inline2 &&
            !_has_inline_shunt(l1) && !_has_inline_shunt(l2) &&
            tmap_B_l1 == tmap_B_l2 &&
            R1 isa AbstractMatrix && R2 isa AbstractMatrix &&
            size(R1) == size(R2) &&
            X1 isa AbstractMatrix && X2 isa AbstractMatrix &&
            size(X1) == size(X2)
        if !mergeable
            return once(() -> _simlog!(net, "merge_series_lines", "INLINE_IMPEDANCE", "info",
                "bus", bus_id,
                "Lines $l1_id and $l2_id at bus $bus_id carry inline " *
                "absolute impedances that cannot be merged safely " *
                "(mixed source, π-shunt present, or mismatched " *
                "conductor order) — not merged.",
                detail=Dict("line_1" => l1_id, "line_2" => l2_id)))
        end
        inline_sum = (R1, X1, R2, X2)
    end

    # Approximation support is limited to a shared linecode model.
    # Inline shunt overrides do not scale with the combined length. This
    # block has no once-only guard: the original walk logged it every time
    # it passed the bus, which is reproduced here.
    if has_pi && any(_has_inline_shunt, (l1, l2))
        return (:always, () -> _simlog!(net, "merge_series_lines", "PI_SHUNT_PRESENT", "warning",
            "bus", bus_id, "Series merge skipped: inline shunt overrides are unsupported."))
    end
    (:act, (; l1_id, l2_id, A, C, tmap_A, tmap_C, lc1, lc2, inline_sum, has_pi,
              drop_bounds, constrained_fields, bus_obj))
end

function _merge_series_pair!(net, bus_id, d, s, series_merge_policy)
    lines = get(net, "line", Dict())
    l1 = lines[d.l1_id]; l2 = lines[d.l2_id]
    if d.inline_sum !== nothing
        R1, X1, R2, X2 = d.inline_sum
        n_m = size(R1, 1)
        for i in 1:n_m, j in 1:n_m
            l1["R_series_$(i)_$(j)"] = R1[i, j] + R2[i, j]
            l1["X_series_$(i)_$(j)"] = X1[i, j] + X2[i, j]
        end
    end
    if d.has_pi || d.drop_bounds
        _simlog!(net, "merge_series_lines", "SERIES_MERGE_APPROXIMATE", "warning",
            "bus", bus_id,
            "Approximate series merge: terminal equations or intermediate constraints change; error is not quantified.",
            detail=Dict("lines" => [d.l1_id, d.l2_id], "removed_bus" => bus_id,
                "surviving_line" => d.l1_id, "linecode" => d.lc1,
                "policy" => string(series_merge_policy), "exact" => false,
                "shunts_redistributed" => d.has_pi,
                "segment_current_limit_equivalence_unverified" => d.has_pi,
                "dropped_bus_constraints" => Dict(k => deepcopy(d.bus_obj[k]) for k in d.constrained_fields),
                "error_quantified" => false, "knowledge_ids" => ["PSK-000013"]))
    end

    # An inline line's `length` only describes the section, so an undeclared one
    # stays unknown. With a linecode it scales the impedance: read it as the
    # model does.
    undeclared = d.inline_sum !== nothing && !(haskey(l1, "length") && haskey(l2, "length"))
    segment_lengths = Dict{String,Any}(id => get(l, "length", nothing)
                                       for (id, l) in ((d.l1_id, l1), (d.l2_id, l2)))
    len2 = undeclared ? nothing : _line_length_m(l2)
    new_length = undeclared ? nothing : _line_length_m(l1) + len2

    l1["bus_from"]        = d.A
    l1["bus_to"]          = d.C
    l1["terminal_map_from"] = d.tmap_A
    l1["terminal_map_to"]   = d.tmap_C
    new_length === nothing ? delete!(l1, "length") : (l1["length"] = new_length)
    l1["_merged_from"]    = vcat(get(l1, "_merged_from", String[]), [d.l2_id])

    # The corridor carries one current through both segments, so its
    # rating is the tighter of the two segments' *effective* limits —
    # each segment's line-level override if present, else its linecode's
    # rating (the only source the OPF reads). Comparing raw line-level
    # overrides alone would miss the case where one segment relies on the
    # linecode and the other carries a looser override, silently relaxing
    # the constraint. The merged line keeps l1's linecode, so we only pin
    # an explicit override when at least one segment already had one;
    # otherwise the shared linecode still carries the (identical) rating.
    lcs   = get(net, "linecode", Dict())
    lc1_d = d.lc1 isa AbstractString ? get(lcs, d.lc1, nothing) : nothing
    lc2_d = d.lc2 isa AbstractString ? get(lcs, d.lc2, nothing) : nothing
    for key in ("i_max", "s_max")
        o1 = get(l1, key, nothing); o2 = get(l2, key, nothing)
        had_override = o1 !== nothing || o2 !== nothing
        e1 = o1 !== nothing ? o1 : (lc1_d isa Dict ? get(lc1_d, key, nothing) : nothing)
        e2 = o2 !== nothing ? o2 : (lc2_d isa Dict ? get(lc2_d, key, nothing) : nothing)
        if e1 isa AbstractVector && e2 isa AbstractVector
            # Per conductor: the tighter limit where both segments rate
            # it, else the one that does. Truncating to the shorter vector
            # would silently drop a trailing conductor's rating (e.g. one
            # segment rates phases+neutral, the other phases only — the
            # neutral limit must survive).
            n = max(length(e1), length(e2))
            merged_lim = [begin
                v1 = k <= length(e1) ? Float64(e1[k]) : nothing
                v2 = k <= length(e2) ? Float64(e2[k]) : nothing
                v1 === nothing ? v2 : (v2 === nothing ? v1 : min(v1, v2))
            end for k in 1:n]
            had_override ? (l1[key] = merged_lim) : delete!(l1, key)
        elseif e1 isa AbstractVector
            l1[key] = deepcopy(e1)
        elseif e2 isa AbstractVector
            l1[key] = deepcopy(e2)
        end
    end

    delete!(lines, d.l2_id)
    delete!(get(net, "bus", Dict()), bus_id)
    # Connectivity: the bus is gone; at C, l1 replaces l2 (kept in
    # line-collection order); A's incidence and every count are unchanged.
    delete!(s.line_count, bus_id); delete!(s.incident, bus_id)
    if d.C isa AbstractString && haskey(s.incident, d.C)
        _detach_line_once!(s, d.C, d.l2_id)
        _attach_line!(s, d.C, d.l1_id)
    end

    _simlog!(net, "merge_series_lines", "LINES_MERGED", "info",
        "line", d.l1_id,
        new_length === nothing ?
        "Merged line $(d.l2_id) into $(d.l1_id) at pass-through bus $bus_id; " *
        "length left undeclared, as at least one segment declares none." :
        "Merged line $(d.l2_id) ($(len2) m) into $(d.l1_id) at pass-through bus $bus_id; " *
        "new length $(new_length) m.",
        detail=Dict("absorbed_line" => d.l2_id, "removed_bus" => bus_id,
                    "segment_lengths" => segment_lengths,   # as declared; nothing if absent
                    "new_length" => new_length))
    # l1 changed (endpoints, maps, length, limits), so both its ends re-decide.
    Tuple(b for b in (d.A, d.C) if b isa AbstractString)
end

function _merge_series_lines!(net; series_merge_policy=:allow_approximate,
                              allow_drop_bus_constraints=false)
    series_merge_policy in (:exact, :allow_approximate, :off) ||
        throw(ArgumentError("series_merge_policy must be :exact, :allow_approximate, or :off"))
    series_merge_policy == :off && return net
    warned_buses = Set{String}()  # suppress duplicate warnings across walks
    _bus_elimination_pass!(net,
        (bus_id, s) -> _series_decision(net, bus_id, s, warned_buses,
            series_merge_policy, allow_drop_bus_constraints),
        (bus_id, d, s) -> _merge_series_pair!(net, bus_id, d, s, series_merge_policy))
end

function _remove_open_switches!(net)
    switches  = get(net, "switch", Dict())
    to_remove = [sid for (sid, sw) in switches if get(sw, "open_switch", false)]
    # Remaining references per bus, built on first use and kept current as
    # switches go, instead of scanning the network for each endpoint. If the
    # count cannot be built (malformed elements), fall back to the per-bus
    # scan, which reports the same errors at the same points.
    counts = nothing

    for sid in to_remove
        sw    = switches[sid]
        b_fr  = get(sw, "bus_from", nothing)
        b_to  = get(sw, "bus_to",   nothing)

        delete!(switches, sid)
        if counts isa AbstractDict
            for b in (b_fr, b_to)
                haskey(counts, b) && (counts[b] -= 1)
            end
        end

        _simlog!(net, "remove_open_switches", "SWITCH_REMOVED", "info",
            "switch", sid,
            "Removed open switch $sid between buses $b_fr and $b_to.",
            detail=Dict("bus_from" => b_fr, "bus_to" => b_to))

        for b in (b_fr, b_to)
            b isa AbstractString || continue
            haskey(get(net, "bus", Dict()), b) || continue
            if counts === nothing
                counts = try
                    _bus_reference_counts(net)
                catch err
                    err isa InterruptException && rethrow()
                    :scan
                end
            end
            connected = counts === :scan ? _bus_has_connections(net, b) : get(counts, b, 0) > 0
            connected && continue
            _simlog!(net, "remove_open_switches", "ISOLATED_BUS", "warning",
                "bus", b,
                "Bus $b has no remaining connections after removing open switch $sid " *
                "— possible user error.",
                detail=Dict("switch_removed" => sid))
        end
    end
end

# Reference count per bus over the elements `_bus_has_connections` checks,
# in the same order.
function _bus_reference_counts(net)
    counts = Dict{Any,Int}()
    bump(b) = (counts[b] = get(counts, b, 0) + 1)
    for (_, l) in get(net, "line", Dict())
        bump(get(l, "bus_from", nothing)); bump(get(l, "bus_to", nothing))
    end
    for comp in _BUS_ATTACHED_COMPONENTS
        for (_, c) in get(net, comp, Dict())
            bump(get(c, "bus", nothing))
        end
    end
    for (_, sw) in get(net, "switch", Dict())
        bump(get(sw, "bus_from", nothing)); bump(get(sw, "bus_to", nothing))
    end
    xfmr = get(net, "transformer", Dict())
    for subtype in TRANSFORMER_SUBTYPES
        sub = get(xfmr, subtype, nothing)
        sub isa Dict || continue
        for (_, t) in sub
            foreach(bump, _xfmr_bus_refs(subtype, t))
        end
    end
    counts
end

# ── collapse_closed_switches ───────────────────────────────────────────────────
#
# Specified as a repeated walk over the switches in collection order: log each
# conflicting switch the walk passes (on every walk, except
# `MERGE_CONFLICT_PARALLEL`, logged once per switch), collapse the first collapsible one, redirect every reference to the
# absorbed bus, and start again. `_ordered_walk!` reproduces that exactly. A
# collapse changes only the two merged buses (their terminals and bounds, and
# which elements and sources reference them), so only the switches at those
# buses re-decide. References are redirected through a bus => (element,
# field) index instead of a scan per collapse.
#
# An element with one end on each merged bus would come out with both ends on
# the survivor. A line or switch the collapsed switch shorts conductor by
# conductor is removed instead (`_remove_shorted_branch!`); any other element
# across the two buses blocks the collapse (`_parallel_conflict`). So a
# collapse never creates a self-loop.

# (component, transformer subtype or "", element id)
const _BranchKey = Tuple{String,String,String}

mutable struct _CollapseState
    refs::Any                                   # nothing until the first collapse, then the index
    switches_at::Dict{String,Set{String}}       # bus => switches with an endpoint there
    branches_at::Dict{String,Set{_BranchKey}}   # bus => lines and transformers connected there
    warned_parallel::Set{String}                # switches already logged as MERGE_CONFLICT_PARALLEL
end

function _collapse_state(net)
    at = Dict{String,Set{String}}()
    for (sid, sw) in get(net, "switch", Dict())
        sw isa AbstractDict || continue
        for b in (get(sw, "bus_from", nothing), get(sw, "bus_to", nothing))
            b isa AbstractString && push!(get!(() -> Set{String}(), at, b), sid)
        end
    end
    branches = Dict{String,Set{_BranchKey}}()
    add(b, key) = b isa AbstractString &&
        push!(get!(() -> Set{_BranchKey}(), branches, b), key)
    for (lid, l) in get(net, "line", Dict())
        l isa AbstractDict || continue
        add(get(l, "bus_from", nothing), ("line", "", lid))
        add(get(l, "bus_to", nothing), ("line", "", lid))
    end
    xfmr = get(net, "transformer", Dict())
    for subtype in TRANSFORMER_SUBTYPES
        sub = get(xfmr, subtype, nothing)
        sub isa AbstractDict || continue
        for (tid, t) in sub
            t isa AbstractDict || continue
            key = ("transformer", subtype, tid)
            if subtype in WINDING_LIST_SUBTYPES
                for w in get(t, "windings", Any[])
                    w isa AbstractDict && add(get(w, "bus", nothing), key)
                end
            else
                add(get(t, "bus_from", nothing), key)
                add(get(t, "bus_to", nothing), key)
            end
        end
    end
    _CollapseState(nothing, at, branches, Set{String}())
end

# Elements indexed at both buses, in a fixed order. Iterates the smaller set,
# so a high-degree bus costs nothing extra.
function _spanning(index::Dict{String,Set{T}}, a, b) where {T}
    (haskey(index, a) && haskey(index, b)) || return T[]
    small, large = index[a], index[b]
    length(small) > length(large) && ((small, large) = (large, small))
    sort!(T[k for k in small if k in large])
end

# True if closed switch `sw` shorts every conductor of `branch`, which spans the
# same two buses: conductor k joins the same terminal name on both sides, and
# the switch ties that name.
function _shorted_by(sw, branch)
    tf = string.(get(branch, "terminal_map_from", String[]))
    tt = string.(get(branch, "terminal_map_to", String[]))
    !isempty(tf) && tf == tt && issubset(tf, string.(get(sw, "terminal_map_from", String[])))
end

# The elements across switch `sid`'s two buses that a collapse could neither
# keep nor remove exactly, as (component, id, reason).
#   * A transformer couples its two sides through its turns ratio. Across a
#     closed switch it can carry a circulating current (off-nominal tap,
#     phase shift), and its no-load and rating data have no home on one bus.
#   * A line or closed switch that the switch does not short conductor by
#     conductor (a cross-phase tie) would be a real coupling between two
#     terminals of the merged bus.
#   * A line whose `length` is not a finite nonnegative number has no defined
#     shunt.
function _parallel_conflict(net, sid, sw, b_fr, b_to, cs::_CollapseState)
    out = Tuple{String,String,String}[]
    for (component, _, id) in _spanning(cs.branches_at, b_fr, b_to)
        if component == "transformer"
            push!(out, (component, id, "transformer"))
            continue
        end
        l = net["line"][id]
        len = get(l, "length", nothing)
        if !_shorted_by(sw, l)
            push!(out, (component, id, "terminal_map"))
        elseif haskey(l, "length") && !(len isa Real && isfinite(len) && len >= 0)
            push!(out, (component, id, "length"))
        end
    end
    for id in _spanning(cs.switches_at, b_fr, b_to)
        id == sid && continue
        other = net["switch"][id]
        get(other, "open_switch", false) === true && continue
        _shorted_by(sw, other) || push!(out, ("switch", id, "terminal_map"))
    end
    out
end

# An entry that limits something: an infinite one limits nothing.
_is_finite_nonzero(x) = x isa Number && isfinite(x) && !iszero(x)

# Nonzero thermal limits the model applies to a line or switch: its own field,
# else its linecode's.
function _thermal_limits(net, branch)
    lc = get(get(net, "linecode", Dict()), get(branch, "linecode", nothing), nothing)
    out = Dict{String,Any}()
    for key in ("i_max", "s_max")
        lim = get(branch, key, lc isa AbstractDict ? get(lc, key, nothing) : nothing)
        lim isa AbstractVector && any(_is_finite_nonzero, lim) &&
            (out[key] = deepcopy(lim))
    end
    out
end

# Remove a line or switch that the collapsed switch `sid` shorts. Every
# conductor of the branch has equal voltages at its two ends, so a line's
# series current is zero and an open switch carries none; what a closed switch
# carries is the collapsed switch's own current, shared between the two. The
# line's π-shunts are not shorted: both now sit at the merged bus, so their sum
# is kept as a bus shunt.
function _remove_shorted_branch!(net, cs::_CollapseState, sid, component, id, b_fr, b_to)
    branch = pop!(net[component], id)
    detail = Dict{String,Any}("collapsed_switch" => sid, "bus_from" => b_fr,
                              "bus_to_absorbed" => b_to)
    limits = _thermal_limits(net, branch)
    note = ""
    if component == "line"
        shunt_id = _restamp_line_shunt!(net, cs, id, branch, b_fr)
        if shunt_id !== nothing
            detail["shunt_id"] = shunt_id
            note *= " Its π-shunt admittance is kept as shunt $shunt_id at bus $b_fr."
        end
        excludes_zero(k, bad) = (v = get(branch, k, nothing);
            any(x -> x isa Number && bad(x), v isa AbstractVector ? v : (v,)))
        angle_binds = excludes_zero("va_diff_min", >(0)) || excludes_zero("va_diff_max", <(0))
        for k in ("va_diff_min", "va_diff_max")
            haskey(branch, k) && (limits[k] = deepcopy(branch[k]))
        end
        # Without a shunt the line's current is zero and its rating is inert; the
        # angle difference is zero either way.
        could_bind = angle_binds ||
            (shunt_id !== nothing && any(k -> haskey(limits, k), ("i_max", "s_max")))
    else
        open = get(branch, "open_switch", false) === true
        detail["open_switch"] = open
        could_bind = !open && !isempty(limits)
    end
    if !isempty(limits)
        detail["dropped_limits"] = limits
        note *= " Its limits ($(join(sort!(collect(keys(limits))), ", "))) are dropped with it" *
            (could_bind ? " and could have bound: the feasible set may change." :
                          "; they could not bind while the switch shorts it.")
    end
    _simlog!(net, "collapse_closed_switches", "PARALLEL_BRANCH_REMOVED",
        could_bind ? "warning" : "info", component, id,
        "Removed $component $id: it is in parallel with collapsed closed switch " *
        "$sid (buses $b_fr and $b_to), which shorts it.$note"; detail)
    nothing
end

# Add the sum of a line's from- and to-side π-shunts to `bus` as a shunt, read
# as `ybus_passive` reads them. Returns the new shunt's id, or nothing when the
# line has no nonzero shunt.
function _restamp_line_shunt!(net, cs::_CollapseState, lid, line, bus)
    tmap = string.(line["terminal_map_from"])
    n = length(tmap)
    Y = zeros(ComplexF64, n, n)
    for side in _line_shunt_complex(line, get(net, "linecode", Dict()))
        side === nothing || (Y .+= _zero_padded_block(side, n))
    end
    all(iszero, Y) && return nothing
    shunts = get!(() -> Dict{String,Any}(), net, "shunt")
    id = "$(lid)_shunt"; k = 1
    while haskey(shunts, id)
        k += 1; id = "$(lid)_shunt_$k"
    end
    shunt = Dict{String,Any}("bus" => bus, "terminal_map" => tmap)
    for i in 1:n, j in 1:n
        shunt["G_$(i)_$(j)"] = real(Y[i, j])
        shunt["B_$(i)_$(j)"] = imag(Y[i, j])
    end
    shunts[id] = shunt
    # Later collapses redirect through the index, once it exists.
    cs.refs === nothing ||
        push!(get!(() -> Tuple{Any,String}[], cs.refs, bus), (shunt, "bus"))
    id
end

# bus => (element dict, field) for every reference `_redirect_bus!` rewrites,
# traversed in the same order with the same reads.
function _bus_reference_index(net)
    refs = Dict{String,Vector{Tuple{Any,String}}}()
    add(d, k) = (b = get(d, k, nothing);
                 b isa AbstractString && push!(get!(() -> Tuple{Any,String}[], refs, b), (d, k)))
    for (_, l) in get(net, "line", Dict())
        add(l, "bus_from"); add(l, "bus_to")
    end
    for comp in _BUS_ATTACHED_COMPONENTS
        for (_, c) in get(net, comp, Dict())
            add(c, "bus")
        end
    end
    for (_, sw) in get(net, "switch", Dict())
        add(sw, "bus_from"); add(sw, "bus_to")
    end
    xfmr = get(net, "transformer", Dict())
    for subtype in TRANSFORMER_SUBTYPES
        sub = get(xfmr, subtype, nothing)
        sub isa Dict || continue
        for (_, t) in sub
            if subtype in WINDING_LIST_SUBTYPES
                for w in get(t, "windings", Any[])
                    w isa AbstractDict && add(w, "bus")
                end
            else
                add(t, "bus_from"); add(t, "bus_to")
            end
        end
    end
    refs
end

# `_redirect_bus!(net, old, new)` through the index: the same field writes.
function _redirect_bus_indexed!(net, cs::_CollapseState, old, new)
    if cs.refs === nothing
        index = try
            _bus_reference_index(net)
        catch err
            err isa InterruptException && rethrow()
            nothing
        end
        # Malformed elements: the scan raises the same error after the same
        # partial rewrites.
        index === nothing && return _redirect_bus!(net, old, new)
        cs.refs = index
    end
    moved = pop!(cs.refs, old, Tuple{Any,String}[])
    dest = get!(() -> Tuple{Any,String}[], cs.refs, new)
    for (d, k) in moved
        if get(d, k, nothing) == old
            d[k] = new
            push!(dest, (d, k))
        end
    end
    nothing
end

function _collapse_decision(net, sid, cs::_CollapseState)
    sw = get(get(net, "switch", Dict()), sid, nothing)
    sw === nothing && return _SKIP              # removed as a shorted parallel switch
    get(sw, "open_switch", false) && return _SKIP

    b_fr = get(sw, "bus_from", nothing)
    b_to = get(sw, "bus_to",   nothing)
    (b_fr isa AbstractString && b_to isa AbstractString) || return _SKIP

    if b_fr == b_to
        return (:always, () -> _simlog!(net, "collapse_closed_switches", "MERGE_CONFLICT_TERMINALS", "warning",
            "switch", sid,
            "Switch $sid is a self-loop (bus_from == bus_to == $b_fr) — skipped.",
            detail=Dict("bus" => b_fr)))
    end

    buses  = get(net, "bus", Dict())
    bus_f  = get(buses, b_fr, nothing)
    bus_t  = get(buses, b_to, nothing)
    (bus_f isa Dict && bus_t isa Dict) || return _SKIP

    # Block if both endpoints already have a voltage source.
    vs_at = b -> any(get(vs, "bus", nothing) == b
                     for (_, vs) in get(net, "voltage_source", Dict()))
    if vs_at(b_fr) && vs_at(b_to)
        return (:always, () -> _simlog!(net, "collapse_closed_switches", "MERGE_CONFLICT_SOURCE", "warning",
            "switch", sid,
            "Switch $sid joins buses $b_fr and $b_to, each with a voltage source " *
            "— collapse would create conflicting references; skipped.",
            detail=Dict("bus_from" => b_fr, "bus_to" => b_to)))
    end

    # The collapse fuses b_to into b_fr by terminal-NAME union, so a name
    # present on BOTH buses becomes one node. That is only correct when the
    # switch actually connects those terminals straight-through. Two failure
    # modes pass an arity check but corrupt the topology:
    #   • cross-phase map (tmap_from ≠ tmap_to element-wise): the switch
    #     joins e.g. b_fr's "1" to b_to's "2", yet the name-union would
    #     silently make it an identity ("1"↔"1") connection;
    #   • partial map: a terminal name shared by both buses but absent from
    #     the switch map would be fused by name though the switch never
    #     connected it.
    # Require an identity map (tmap_from == tmap_to) that covers every
    # terminal name the two buses share; skip otherwise. (A terminal on
    # only one bus is harmless — it is carried across, not fused.)
    tmap_fr = String.(get(sw, "terminal_map_from", String[]))
    tmap_to = String.(get(sw, "terminal_map_to",   String[]))
    shared  = intersect(Set(String.(get(bus_f, "terminal_names", String[]))),
                        Set(String.(get(bus_t, "terminal_names", String[]))))
    if tmap_fr != tmap_to || !issubset(shared, Set(tmap_fr))
        return (:always, () -> _simlog!(net, "collapse_closed_switches", "MERGE_CONFLICT_TERMINALS", "warning",
            "switch", sid,
            "Switch $sid is not a straight-through identity connection over the " *
            "terminals its buses share (cross-phase or partial map) — skipped.",
            detail=Dict("bus_from" => b_fr, "bus_to" => b_to,
                        "tmap_from" => tmap_fr, "tmap_to" => tmap_to,
                        "shared_terminals" => sort(collect(shared)))))
    end

    conflicts = _parallel_conflict(net, sid, sw, b_fr, b_to, cs)
    if !isempty(conflicts)
        sid in cs.warned_parallel && return _SKIP
        return (:once, () -> begin
            push!(cs.warned_parallel, sid)
            _simlog!(net, "collapse_closed_switches", "MERGE_CONFLICT_PARALLEL", "warning",
                "switch", sid,
                "Switch $sid is in parallel with " *
                join(("$c $id" for (c, id, _) in conflicts), ", ") *
                " across buses $b_fr and $b_to — not collapsed; merging the buses " *
                "would connect both ends to one bus.",
                detail=Dict("bus_from" => b_fr, "bus_to" => b_to,
                    "parallel" => [Dict("element_type" => c, "element_id" => id, "reason" => why)
                                   for (c, id, why) in conflicts]))
        end)
    end
    (:act, nothing)
end

function _collapse_switch!(net, sid, _, cs::_CollapseState)
    sw    = get(net, "switch", Dict())[sid]
    b_fr  = get(sw, "bus_from", nothing)
    b_to  = get(sw, "bus_to",   nothing)
    buses = get(net, "bus", Dict())
    bus_f = buses[b_fr]
    bus_t = buses[b_to]

    # Merge: b_fr survives, b_to absorbed. Capture each bus's own
    # phase-terminal order first — the per-phase bound arrays are
    # indexed by it, and the two buses may order their phases
    # differently.
    _phases(bus) = begin
        tn = String.(get(bus, "terminal_names", String[]))
        nt = bus isa Dict{String,Any} ? _neutral_terminal(bus) : _neutral_terminal(tn)
        [t for t in tn if t != nt]
    end
    ph_f = _phases(bus_f)
    ph_t = _phases(bus_t)

    merged_terminals = copy(get(bus_f, "terminal_names", String[]))
    for t in get(bus_t, "terminal_names", String[])
        t in merged_terminals || push!(merged_terminals, t)
    end
    bus_f["terminal_names"] = merged_terminals

    pg_merged = collect(union(
        Set(String.(get(bus_f, "perfectly_grounded_terminals", String[]))),
        Set(String.(get(bus_t, "perfectly_grounded_terminals", String[])))))
    isempty(pg_merged) || (bus_f["perfectly_grounded_terminals"] = pg_merged)

    # Tighter voltage bounds, aligned by phase-terminal NAME (max of
    # the lower bounds, min of the upper bounds where both buses bound
    # the same phase). A blind element-wise combine would pair
    # different phases whenever the orderings differ. Covers the
    # per-phase and phase-to-neutral arrays; scalar and phase-pair
    # bounds are combined below.
    merged_phases = _phases(bus_f)
    _by_name(phs, vals) = Dict(phs[i] => Float64(vals[i])
                               for i in 1:min(length(phs), length(vals)))
    for (field, op) in (("v_min", max), ("v_max", min),
                        ("vpn_min", max), ("vpn_max", min))
        vf = get(bus_f, field, nothing)
        vt = get(bus_t, field, nothing)
        (vf === nothing && vt === nothing) && continue
        bf = vf isa AbstractVector ? _by_name(ph_f, vf) : Dict{String,Float64}()
        bt = vt isa AbstractVector ? _by_name(ph_t, vt) : Dict{String,Float64}()
        vals = Float64[]
        complete = true
        for t in merged_phases
            hf = haskey(bf, t); ht = haskey(bt, t)
            if hf && ht
                push!(vals, op(bf[t], bt[t]))
            elseif hf || ht
                push!(vals, hf ? bf[t] : bt[t])
            else
                complete = false
                break
            end
        end
        if complete
            bus_f[field] = vals
        else
            # A merged phase has no bound from either side; a per-phase
            # array cannot carry holes, so drop the field with a log
            # entry rather than fabricate a value.
            delete!(bus_f, field)
            _simlog!(net, "collapse_closed_switches", "BOUND_DROPPED",
                "warning", "bus", b_fr,
                "Merged bus $b_fr: `$field` dropped — phase set after " *
                "collapsing switch $sid has phases with no bound on " *
                "either side.",
                detail=Dict("field" => field, "bus_absorbed" => b_to))
        end
    end

    # Scalar feasible-set bounds (sequence magnitudes, neutral voltage,
    # angle-difference limits): the merged node keeps the tighter of the
    # two — max for lower bounds, min for upper. Previously only v_min/
    # v_max survived, so an absorbed bus's tighter scalar bound was lost.
    for (field, op) in (("vpos_min", max), ("vpos_max", min),
                        ("vneg_max", min), ("vzero_max", min), ("vuf_max", min),
                        ("lvur_max", min), ("pvur_max", min),
                        ("vn_max",   min),
                        ("va_diff_min", max), ("va_diff_max", min))
        vf = get(bus_f, field, nothing); vt = get(bus_t, field, nothing)
        if vf isa Number && vt isa Number
            bus_f[field] = op(Float64(vf), Float64(vt))
        elseif vt isa Number
            bus_f[field] = Float64(vt)
        end
        # vf-only: already on bus_f, nothing to do.
    end

    # Phase-pair bounds (vpp_*) are indexed by phase PAIR, not phase
    # name, so they can only be combined element-wise when both buses
    # enumerate the same phases in the same order. Otherwise the pairing
    # is ambiguous; keep the survivor's and record the absorbed bus's
    # loss rather than mis-pair.
    same_phase_order = ph_f == ph_t
    for (field, op) in (("vpp_min", max), ("vpp_max", min))
        vf = get(bus_f, field, nothing); vt = get(bus_t, field, nothing)
        (vt isa AbstractVector) || continue          # nothing to fold in
        if vf isa AbstractVector && same_phase_order &&
           length(vf) == length(vt)
            bus_f[field] = [op(Float64(vf[k]), Float64(vt[k])) for k in eachindex(vf)]
        elseif vf === nothing && same_phase_order
            bus_f[field] = deepcopy(vt)
        else
            _simlog!(net, "collapse_closed_switches", "BOUND_DROPPED",
                "warning", "bus", b_fr,
                "Merged bus $b_fr: absorbed bus $b_to's `$field` could not " *
                "be combined (differing phase order or length) and was dropped.",
                detail=Dict("field" => field, "bus_absorbed" => b_to))
        end
    end

    # A closed switch with an enforced current OR apparent-power limit is
    # flow-limited in the OPF just like a line. Collapsing fuses its two
    # buses into one node, so the cut the rating constrained no longer
    # exists and the limit cannot be projected onto any surviving branch —
    # it is simply lost. Flag it (the collapse still proceeds); keep
    # `closed_switches = false` to retain a rated switch as an explicit
    # branch.
    for lim_key in ("i_max", "s_max")
        lim = get(sw, lim_key, nothing)
        (lim isa AbstractVector && any(_is_finite_nonzero, lim)) || continue
        _simlog!(net, "collapse_closed_switches", "SWITCH_LIMIT_DROPPED", "warning",
            "switch", sid,
            "Collapsing switch $sid drops its $lim_key $(lim): merging " *
            "buses $b_fr and $b_to fuses them into one node, so the cut the rating " *
            "constrained no longer exists and the limit cannot be projected onto a " *
            "surviving branch — the feasible set may change. Keep " *
            "`closed_switches = false` to retain the switch as an explicit branch.",
            detail=Dict("bus_from" => b_fr, "bus_to" => b_to, lim_key => lim))
    end

    # Branches the switch shorts would become self-loops at b_fr: remove them
    # before redirecting. `_collapse_decision` admitted no other kind.
    shorted_lines = _spanning(cs.branches_at, b_fr, b_to)
    shorted_switches = filter!(!=(sid), _spanning(cs.switches_at, b_fr, b_to))
    for key in shorted_lines
        _remove_shorted_branch!(net, cs, sid, "line", key[3], b_fr, b_to)
        delete!(cs.branches_at[b_fr], key); delete!(cs.branches_at[b_to], key)
    end
    for id in shorted_switches
        _remove_shorted_branch!(net, cs, sid, "switch", id, b_fr, b_to)
    end

    _redirect_bus_indexed!(net, cs, b_to, b_fr)
    delete!(get(net, "switch", Dict()), sid)
    delete!(buses, b_to)

    _simlog!(net, "collapse_closed_switches", "SWITCH_COLLAPSED", "info",
        "switch", sid,
        "Collapsed closed switch $sid: bus $b_to merged into $b_fr.",
        detail=Dict("bus_from" => b_fr, "bus_to_absorbed" => b_to))

    # Switches at either merged bus may decide differently now.
    touched = union(get(cs.switches_at, b_fr, Set{String}()), get(cs.switches_at, b_to, Set{String}()))
    delete!(touched, sid)
    # Removed switches stay in `touched` so the walk re-decides (skips) them.
    cs.switches_at[b_fr] = setdiff(touched, shorted_switches)
    delete!(cs.switches_at, b_to)
    here = get(cs.branches_at, b_fr, Set{_BranchKey}())
    there = pop!(cs.branches_at, b_to, Set{_BranchKey}())
    cs.branches_at[b_fr] = length(here) < length(there) ? union!(there, here) : union!(here, there)
    collect(touched)
end

function _collapse_closed_switches!(net)
    cs = _collapse_state(net)
    _ordered_walk!(collect(keys(get(net, "switch", Dict()))), cs,
        (sid, state) -> _collapse_decision(net, sid, state),
        (sid, data, state) -> _collapse_switch!(net, sid, data, state))
    net
end

# ── Public API ─────────────────────────────────────────────────────────────────

"""
    merge_series_lines(net; series_merge_policy=:allow_approximate,
                       allow_drop_bus_constraints=false) -> net′

Return a deep-copied network with consecutive same-linecode lines fused at
pass-through buses (buses with exactly two line connections and no other
elements). Iterates to convergence so chains of three or more lines are fully
collapsed in one call.

A pass-through bus is blocked — and a log entry emitted — when:
- the intermediate bus carries any non-line element (load, shunt, etc.):
  code `NON_LINE_ON_BUS` (info)
- a switch is the blocking element: code `SWITCH_IN_CHAIN` (warning; likely
  user error — a switch placeholder left in the middle of a cable run)
- the intermediate bus has grounded terminals (`perfectly_grounded_terminals`):
  code `GROUNDED_BUS` (warning) — the ground fixes terminal voltages and would
  be lost if the bus were deleted
- nonzero π shunts in `:exact` mode, or unsupported inline shunt overrides:
  `PI_SHUNT_PRESENT` (warning)
- intermediate bus bounds, segment apparent-power or angle limits:
  `INTERMEDIATE_CONSTRAINT` (warning); recovery is not implemented
- adjacent linecodes differ: code `LINECODE_MISMATCH` (info)
- terminal maps at the shared bus are incompatible: code `TERMINAL_MISMATCH`
  (warning)

The default `series_merge_policy=:allow_approximate` also combines same-linecode
π sections by summing lengths, retaining the construction parameters. Each
inexact merge emits `SERIES_MERGE_APPROXIMATE` with the original line IDs, removed
bus, redistributed-shunt flag, and dropped constraint values. It does not claim
small error or preservation of segment current limits. `:exact` refuses these
merges; `:off` disables series merging. Set `allow_drop_bus_constraints=true`
in approximate mode to permit removal of intermediate bus bounds separately.
Segment apparent-power and angle limits remain blockers in every enabled mode.

Lengths add, and a linecode line without a `length` counts as 1 m, as
in `ybus_passive` and the OPF. Inline-impedance lines add their matrices; the merged line
has a `length` only when both segments declare one. The log entry keeps both
declared lengths (`segment_lengths`).

Successful merges record `_merged_from` on the surviving line and emit
`LINES_MERGED` (info). The merged series-only corridor's `i_max` is the
element-wise minimum of the two segments' **effective** limits (each segment's
line-level override if present, else its linecode rating), and constraints requiring intermediate voltage recovery block the merge.

This is a **one-way, lossy** transformation: the intermediate bus and the
absorbed line's per-segment impedance are removed, and the reduction is recorded
only in the package-level `_simplification_log`/`_merged_from`, not in the
versioned data-model schema. Keep the original case as the exchanged artifact
and treat the simplified network as a solve-time compile target — see the
[simplification tutorial](@ref tutorial-simplify) and
[object identity](@ref object-identity).

All outcomes are appended to `net′["_simplification_log"]`.
"""
function merge_series_lines(net::Dict{String,Any}; series_merge_policy=:allow_approximate,
                            allow_drop_bus_constraints=false)::Dict{String,Any}
    net′ = deepcopy(_null_to_no_limit(net))
    get!(net′, "_simplification_log", Any[])
    _merge_series_lines!(net′; series_merge_policy, allow_drop_bus_constraints)
    net′
end

"""
    remove_dangling_lines(net) -> net′

Return a deep-copied network with all stub lines removed. A stub is a line
whose far-end bus has exactly one line connection and no active elements (loads,
generators, shunts, voltage sources, transformers, switches). The far-end bus
is removed along with the line. Iterates to convergence so dangling chains are
fully pruned.

Successful removals emit `LINE_REMOVED` (info). A stub that carries non-zero
shunt admittance to earth (inline `G_*`/`B_*`, or via its linecode) is a
shunt-to-earth, not electrically "nothing": pruning it drops an injection from
the surviving bus's balance and **can move the feasible set** (negligible for LV
overhead, material for cable charging). Such removals additionally emit
`SHUNT_DROPPED` (warning); the line is still pruned. All outcomes appended to
`net′["_simplification_log"]`.
"""
function remove_dangling_lines(net::Dict{String,Any})::Dict{String,Any}
    net′ = deepcopy(_null_to_no_limit(net))
    get!(net′, "_simplification_log", Any[])
    _remove_dangling_lines!(net′)
    net′
end

"""
    remove_open_switches(net) -> net′

Return a deep-copied network with all open switch elements (`open_switch=true`)
deleted. The buses they connected are retained. Emits `SWITCH_REMOVED` (info)
for each deleted switch and `ISOLATED_BUS` (warning) for any bus that has no
remaining connections after the removal.

All outcomes appended to `net′["_simplification_log"]`.
"""
function remove_open_switches(net::Dict{String,Any})::Dict{String,Any}
    net′ = deepcopy(_null_to_no_limit(net))
    get!(net′, "_simplification_log", Any[])
    _remove_open_switches!(net′)
    net′
end

"""
    collapse_closed_switches(net) -> net′

Return a deep-copied network with closed switches (`open_switch=false`) removed
by merging the two buses they connect. The `bus_from` bus always survives; the
`bus_to` bus is absorbed and every element that referenced it is redirected.
Terminal names and grounding sets are unioned; voltage bounds are tightened to
their intersection. Iterates to convergence.

Collapse is blocked — and a warning logged — when:
- both buses carry a voltage source: code `MERGE_CONFLICT_SOURCE`
- the switch's terminal-map arities differ: code `MERGE_CONFLICT_TERMINALS`
- the switch is a self-loop: code `MERGE_CONFLICT_TERMINALS`
- a transformer of any subtype has terminals on both buses (a regulator with a
  closed bypass switch, for example), or a line or closed switch between them
  joins different terminal names, or such a line's `length` is not a finite
  nonnegative number: code `MERGE_CONFLICT_PARALLEL`. The switch stays in the
  case as an explicit branch.

Successful collapses emit `SWITCH_COLLAPSED` (info).

A line or second closed switch in parallel with the collapsed switch, conductor
by conductor, has equal voltages at its two ends and is removed with
`PARALLEL_BRANCH_REMOVED`. So is an open switch in parallel with it, which
carries no current. A line's π-shunts are kept: their sum becomes a shunt
at the surviving bus, named in the entry's `shunt_id`. The branch's limits are
lost and listed in `dropped_limits`; the entry is a warning when one of them
could bind (a line with charging current, a closed rated switch), and info
otherwise. The result has a branch with both ends on one bus only if `net` did.

A closed switch carrying an `i_max` is flow-limited in the OPF like a line, but
collapsing fuses its two buses into a single node — the cut its rating
constrained no longer exists, so the limit **cannot be projected onto a surviving
branch** and is dropped. This emits `SWITCH_LIMIT_DROPPED` (warning) and **the
feasible set may change**; the collapse still proceeds. Keep `closed_switches =
false` to retain a rated switch as an explicit zero-impedance branch.

All outcomes appended to `net′["_simplification_log"]`.
"""
function collapse_closed_switches(net::Dict{String,Any})::Dict{String,Any}
    net′ = deepcopy(_null_to_no_limit(net))
    get!(net′, "_simplification_log", Any[])
    _collapse_closed_switches!(net′)
    net′
end

"""
    simplify_network(net;
                     open_switches   = true,
                     closed_switches = true,
                     dangling_lines  = true,
                     series_lines    = true,
                     series_merge_policy = :allow_approximate,
                     allow_drop_bus_constraints = false) -> net′

Apply selected topology simplifications in order:
1. `collapse_closed_switches` — merge bus pairs joined by zero-impedance closed switches
2. `remove_open_switches`     — delete open switch elements
3. `remove_dangling_lines`    — remove stub lines and their leaf buses
4. `merge_series_lines`       — fuse consecutive same-linecode lines at pass-through buses

Each operation can be disabled individually via keyword arguments. Returns a
deep copy of `net` with all selected operations applied; outcomes accumulate in
`net′["_simplification_log"]`.
"""
function simplify_network(net::Dict{String,Any};
                          open_switches   = true,
                          closed_switches = true,
                          dangling_lines  = true,
                          series_lines    = true,
                          series_merge_policy = :allow_approximate,
                          allow_drop_bus_constraints = false)::Dict{String,Any}
    net′ = deepcopy(_null_to_no_limit(net))
    _materialize_roles_if_valid!(net′)
    get!(net′, "_simplification_log", Any[])
    closed_switches && _collapse_closed_switches!(net′)
    open_switches   && _remove_open_switches!(net′)
    dangling_lines  && _remove_dangling_lines!(net′)
    series_lines    && _merge_series_lines!(net′; series_merge_policy, allow_drop_bus_constraints)
    net′
end
