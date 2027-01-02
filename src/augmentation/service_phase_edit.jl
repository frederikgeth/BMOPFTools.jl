# ServicePhaseEdit (#414): single-phase service scenarios on radial end
# services. Scenario-edit contract in scenario_edits.jl. Changing a service's
# phase allocation changes currents, losses, unbalance and feasibility; it is
# a study choice, not an equivalence.
#
# Removing a conductor from a service line keeps the principal submatrix of the
# retained conductors. That is exact for the conductors that remain, because a
# removed conductor carries no current. It is NOT a Kron reduction, which would
# assume the removed conductors are grounded (PSK-000008).

const _SERVICE_RULES = (:round_robin, :balance_greedy, :seeded_uniform, :loaded_phase)
const _LINE_MATRIX_PREFIXES = ("R_series_", "X_series_", "G_from_", "G_to_", "B_from_", "B_to_")
const _SEQUENCE_BOUND_FIELDS = ("vpos_min", "vpos_max", "vuf_max", "vneg_max", "vzero_max",
                                "lvur_max", "pvur_max")

"""
    ServicePhaseEdit(; line_ids, operation, phase_by_line=nothing, assign=nothing, seed=nothing)

Single-phase service scenarios on radial end services. A [`ScenarioEdit`](@ref)
for [`apply_scenario`](@ref).

A **service** is a line whose leaf end is a bus with no other branch (line,
closed switch or transformer) and no voltage source. `line_ids` is required: a
line id, a vector of ids, or `:all` for every such line that the operation
supports (changing phase allocation is never a default). With
`phase_by_line = Dict(...)`, `line_ids` may be omitted: the Dict's keys are the
selection, and an unknown or unsupported key is an error. Eligibility is decided
before phases are assigned, and a collapse is offered only the parent phases it
can keep.

Operations
----------
- `:rephase` — move a single-phase service (one phase conductor and a neutral)
  to another phase of its parent bus. Only the parent-side terminal of the
  phase conductor changes; the line, its impedance and everything at the leaf
  bus keep their labels.
- `:collapse` — turn a multi-phase service with a neutral into a single-phase
  one on a chosen parent phase. The line keeps the chosen phase conductor and
  the neutral, with the principal 2 × 2 submatrix of its impedance, shunt
  admittance and ratings, in a cloned linecode (the original is never
  changed, whoever else uses it). The leaf bus keeps the two remaining terminals; per-phase
  voltage bounds and nominal angle (`va_nom`) keep the retained phase's entry;
  phase-pair bounds (`vpp_*`), angle-difference bounds (`va_diff_*`) and
  sequence bounds are removed. A WYE load becomes one sub-load carrying the sum of its
  phase powers (its law and `v_nom` must be the same on every phase), and
  single-phase loads on removed phases move to the retained phase. All
  changes are recorded.

Phase choice
------------
- `phase_by_line` — a `Dict` from line id to the parent-bus phase terminal; or
- `assign`, a rule applied to the services in breadth-first order from the
  sources:
  `:round_robin` (cycle through the parent bus's phase terminals),
  `:balance_greedy` (largest leaf demand first, each to the phase with the
  least assigned demand so far in its galvanic island: the longest-processing-
  time heuristic, a baseline to phase-balancing optimization; it balances only
  the demand of the selected services, not the existing loading),
  `:loaded_phase` (only for `:collapse`: keep the one phase that the loads,
  generators and IBRs at the leaf bus use, so that the line matches them and no
  equipment changes phase; see below), or
  `:seeded_uniform` (a uniform draw per service from SHA-256 of
  `seed`, the edit and the line id: identical on every Julia version and
  platform). Every choice, including a service left on its phase, is recorded
  in the selection's `"choices"` (line, phase, rule, and the order, draw or
  running totals), in the preview and in the manifest.

With `:loaded_phase`, `line_ids = :all` selects the services with three phase
conductors and equipment on one phase that [`analyze`](@ref) reports as
`I.PROV.SERVICE_PHASE_MISMATCH`, and no others. A service whose equipment uses
no phase or several is not eligible (`no_single_loaded_phase`). Neither is one drawn
as several lines of one linecode (`service_in_segments`), because only the
last line would change: merge them with [`simplify_network`](@ref) first.

Supported domain
----------------
Not eligible (reported as `I.SCENARIO.EXCLUDED` under `:all`, an error when
named): `not_leaf_service`, `no_neutral_conductor`, `not_single_phase` /
`not_multi_phase` (wrong service shape for the operation),
`multi_phase_equipment` (a DELTA or phase-to-phase load, or any generator,
IBR, capacitor or multi-terminal shunt on a removed terminal),
`leaf_has_other_phases`, `terminal_referenced` (an open switch or other
component still refers to a removed terminal), `unsupported_load_terminal`,
`malformed_load`,
`unequal_load_law`, `missing_linecode`, `geometry_linecode` (a linecode compiled
from a line geometry), `time_varying` (a time series on the line, leaf bus or a
changed load), and `unresolved_terminal_roles`.
"""
struct ServicePhaseEdit <: ScenarioEdit
    line_ids      :: Union{Vector{String},Symbol}
    operation     :: Symbol
    phase_by_line :: Union{Dict{String,String},Nothing}
    assign        :: Union{Symbol,Nothing}
    seed          :: Union{Int,Nothing}
end
function ServicePhaseEdit(; line_ids=nothing, operation::Symbol, phase_by_line=nothing,
                          assign=nothing, seed=nothing)
    ph = phase_by_line === nothing ? nothing : phase_by_line isa AbstractDict ?
         Dict{String,String}(string(k) => string(v) for (k, v) in phase_by_line) :
         throw(ArgumentError("phase_by_line must be a Dict from line id to parent phase terminal"))
    ids = line_ids === nothing ? (ph === nothing ? throw(ArgumentError(
            "line_ids is required: line ids, or :all (or give phase_by_line = Dict(line => phase), " *
            "whose keys are then the selection)")) : sort!(collect(keys(ph)))) :
         _edit_ids(line_ids, "line_ids")
    seed isa Union{Nothing,Integer} || throw(ArgumentError("seed must be an integer"))
    ServicePhaseEdit(ids, operation, ph, assign, seed === nothing ? nothing : Int(seed))
end

_reason_hint(::ServicePhaseEdit, r::AbstractString) =
    r == "not_leaf_service" ? "only radial end services (a leaf bus with no other branch or source) are supported" :
    r == "not_single_phase" ? "use operation = :collapse for a multi-phase service" :
    r == "not_multi_phase" ? "use operation = :rephase for a single-phase service" :
    r == "multi_phase_equipment" ? "remove or reconnect the multi-phase equipment at the leaf bus first" :
    r == "unequal_load_law" ? "make the leaf load's law identical on every phase first (LoadLawEdit)" :
    r == "geometry_linecode" ? "compile the geometry to a plain linecode first" :
    r == "no_single_loaded_phase" ? "the equipment at the leaf bus must use exactly one phase; choose the phase with phase_by_line" :
    r == "service_in_segments" ? "merge the lines of the service with simplify_network first" :
    r == "no_neutral_conductor" ? "the service needs a neutral conductor joining both buses' neutrals" : ""

function _validate_edit(e::ServicePhaseEdit)
    e.operation in (:rephase, :collapse) ||
        throw(ArgumentError("ServicePhaseEdit operation must be :rephase or :collapse"))
    if e.line_ids isa Symbol
        e.line_ids === :all || throw(ArgumentError("line_ids must be :all or line ids"))
    else
        isempty(e.line_ids) && throw(ArgumentError("line_ids must not be empty"))
        length(unique(e.line_ids)) == length(e.line_ids) ||
            throw(ArgumentError("line_ids contains duplicates"))
    end
    (e.phase_by_line === nothing) == (e.assign === nothing) && throw(ArgumentError(
        "give exactly one of phase_by_line (a Dict from line id to phase) and assign (a rule)"))
    if e.assign !== nothing
        e.assign in _SERVICE_RULES ||
            throw(ArgumentError("assign must be one of $(_SERVICE_RULES), got :$(e.assign)"))
        (e.assign === :seeded_uniform) == (e.seed !== nothing) || throw(ArgumentError(
            "seed is required by, and only used with, assign = :seeded_uniform"))
        e.assign === :loaded_phase && e.operation !== :collapse && throw(ArgumentError(
            "assign = :loaded_phase is used only with operation = :collapse"))
    else
        e.seed === nothing || throw(ArgumentError("seed is used only with assign = :seeded_uniform"))
        e.line_ids isa Vector && Set(keys(e.phase_by_line)) == Set(e.line_ids) || throw(ArgumentError(
            "with phase_by_line, the selection is its keys: pass no line_ids, or exactly those lines"))
    end
    nothing
end

# Version-stable uniform draw in [0, 1) for (seed, line id).
function _service_draw(seed, id)
    h = SHA.sha256(Vector{UInt8}("$seed|ServicePhaseEdit|$id"))
    x = foldl((a, b) -> (a << 8) | UInt64(b), h[1:8]; init=UInt64(0))
    (x >> 11) / 2.0^53
end

# Shape of one candidate service: `nothing` plus a reason, or a named tuple.
function _service_shape(net, lid, line, roles, adj, source_buses)
    line isa AbstractDict || return (nothing, "not_leaf_service")
    f = get(line, "bus_from", nothing); t = get(line, "bus_to", nothing)
    (f isa AbstractString && t isa AbstractString) || return (nothing, "not_leaf_service")
    deg(b) = length(get(adj, b, String[]))     # incident branches, parallel ones included
    leaf, parent, side_l, side_p = if deg(t) == 1 && !(t in source_buses)
        (t, f, "terminal_map_to", "terminal_map_from")
    elseif deg(f) == 1 && !(f in source_buses)
        (f, t, "terminal_map_from", "terminal_map_to")
    else
        return (nothing, "not_leaf_service")
    end
    tml = String.(get(line, side_l, String[])); tmp = String.(get(line, side_p, String[]))
    length(tml) == length(tmp) >= 2 || return (nothing, "unresolved_terminal_roles")
    nl = _index_bus_neutral(net, leaf, roles); np = _index_bus_neutral(net, parent, roles)
    (nl === nothing || np === nothing) && return (nothing, "no_neutral_conductor")
    kn = findfirst(k -> tml[k] == nl && tmp[k] == np, eachindex(tml))
    kn === nothing && return (nothing, "no_neutral_conductor")
    isphase(x) = roles !== nothing && x in roles.phase
    kph = [k for k in eachindex(tml) if k != kn]
    all(k -> isphase(tml[k]) && isphase(tmp[k]), kph) || return (nothing, "unresolved_terminal_roles")
    (leaf=leaf, parent=parent, side_l=side_l, side_p=side_p, tml=tml, tmp=tmp, kn=kn, kph=kph), nothing
end

_service_parent_phases(net, parent, roles) =
    [x for x in String.(net["bus"][parent]["terminal_names"]) if x in roles.phase]

# What the case connects to each bus, collected in one pass per edit so that a
# service looks only at the records of its leaf bus. It holds references to the
# records of `net`, which planning does not change.
struct _ServiceBusIndex
    branch_ends :: Dict{String,Vector{Tuple{String,Any}}}   # (line id or "", terminal map) per end
    devices     :: Dict{String,Vector{Any}}                 # generator, ibr, capacitor, shunt
    sources     :: Dict{String,Vector{Any}}                 # (terminal map) per voltage source
    customers   :: Dict{String,Vector{Tuple{String,Any}}}   # (kind, record) of _CUSTOMER_EQUIPMENT
    loads       :: Dict{String,Vector{Pair{String,Any}}}    # in the order of the load table
end

function _ServiceBusIndex(net)
    ix = _ServiceBusIndex(Dict(), Dict(), Dict(), Dict(), Dict())
    add!(table, c, key, x) = (b = get(c, key, nothing);
        b isa AbstractString && push!(get!(() -> valtype(table)(), table, String(b)), x); nothing)
    ends!(c, lid) = for (bus, map_) in (("bus_from", "terminal_map_from"), ("bus_to", "terminal_map_to"))
        add!(ix.branch_ends, c, bus, (lid, get(c, map_, String[])))
    end
    records(kind) = (r for r in get(net, kind, Dict()) if r.second isa AbstractDict)
    for (id, c) in records("line"); ends!(c, String(id)); end
    for (_, c) in records("switch"); ends!(c, ""); end
    for (subtype, sub) in records("transformer"), c in values(sub)
        c isa AbstractDict || continue
        subtype in WINDING_LIST_SUBTYPES || (ends!(c, ""); continue)
        for w in get(c, "windings", [])
            w isa AbstractDict && add!(ix.branch_ends, w, "bus", ("", get(w, "terminal_map", String[])))
        end
    end
    for (_, c) in records("voltage_source"); add!(ix.sources, c, "bus", get(c, "terminal_map", String[])); end
    for kind in ("generator", "ibr", "capacitor", "shunt"), (_, d) in records(kind)
        add!(ix.devices, d, "bus", d)
    end
    for kind in _CUSTOMER_EQUIPMENT, (_, d) in records(kind); add!(ix.customers, d, "bus", (kind, d)); end
    for (id, l) in records("load"); add!(ix.loads, l, "bus", Pair{String,Any}(String(id), l)); end
    ix
end
_service_at(table, bus) = get(() -> valtype(table)(), table, bus)

function _service_leaf_demand(index, leaf)
    s = 0.0
    for (_, l) in _service_at(index.loads, leaf)
        s += abs(sum(complex.(Float64.(get(l, "p_nom", [0.0])), Float64.(get(l, "q_nom", [0.0])))))
    end
    s
end

# Parent phase of the one leaf phase that the customer equipment uses, or a reason.
function _service_loaded_phase(net, index, lid, sh, roles, services)
    leaf = net["bus"][sh.leaf]
    used = Set{String}()
    for (kind, d) in _service_at(index.customers, sh.leaf)
        union!(used, _used_phases(kind, d, roles, leaf))
    end
    length(used) == 1 || return nothing, "no_single_loaded_phase"
    k = findfirst(k -> sh.tml[k] in used, sh.kph)
    k === nothing && return nothing, "no_single_loaded_phase"
    lines = haskey(services, lid) ? services[lid]["lines"] : [lid]
    if length(lines) > 1
        code(id) = get(net["line"][id], "linecode", nothing)
        code(lines[2]) == code(lid) && return nothing, "service_in_segments"
    end
    sh.tmp[sh.kph[k]], nothing
end

function _plan_edit(net, e::ServicePhaseEdit, plan::_ScenarioPlan)
    _validate_edit(e)
    lines = get(net, "line", Dict())
    explicit = e.line_ids isa Vector
    if explicit
        for lid in e.line_ids
            haskey(lines, lid) || throw(ArgumentError("unknown line '$lid'"))
        end
    end
    roles = _index_roles(net)
    roles === nothing && throw(ArgumentError("terminal roles of the case are unresolved"))
    # One entry per incident branch (line, closed switch, transformer), so a
    # leaf has exactly one supply path: a parallel line or transformer to the
    # same parent counts as a second branch.
    tadj = _grounding_adjacency(net)
    adj = tadj
    source_buses = Set(String(vs["bus"]) for vs in values(get(net, "voltage_source", Dict()))
                       if vs isa AbstractDict && get(vs, "bus", nothing) isa AbstractString)
    index = _ServiceBusIndex(net)
    order = _grounding_bfs(net, tadj)
    rank = Dict(b => i for (i, b) in enumerate(order))
    reject(lid, reason) = _scenario_reject!(plan, e, explicit, "line", lid, reason)

    # Eligible services, in breadth-first order of their leaf bus.
    align = e.assign === :loaded_phase
    services = align ? Dict(s["lines"][1] => s for s in _service_lines(net)) : Dict{String,Any}()
    cands = explicit ? copy(e.line_ids) :
        align ? sort!([l for (l, s) in services if s["phase_match"] == "one_phase_used"]) :
        sort!(collect(keys(lines)))
    shapes = Dict{String,Any}()
    for lid in cands
        sh, reason = _service_shape(net, lid, lines[lid], roles, adj, source_buses)
        if sh === nothing
            # Under :all, only leaf services are candidates; others are not reported,
            # unless the analysis named the line as a service.
            (explicit || align || reason != "not_leaf_service") && reject(lid, reason)
            continue
        end
        nph = length(sh.kph)
        if e.operation === :rephase && nph != 1
            reject(lid, "not_single_phase"); continue
        elseif e.operation === :collapse && nph < 2
            reject(lid, "not_multi_phase"); continue
        end
        shapes[lid] = sh
    end
    # Eligibility comes before assignment: a service that cannot be changed
    # must not take a slot in a rule's order or demand in its running totals.
    # For a collapse, a service may support only some parent phases (equipment
    # on the others), so the allowed phases are found by dry runs.
    allowed = Dict{String,Vector{String}}()
    why = Dict{String,Dict{String,String}}()
    for lid in sort!(collect(keys(shapes)))
        sh = shapes[lid]; line = lines[lid]
        if get(line, "time_series", nothing) isa AbstractDict && !isempty(line["time_series"])
            reject(lid, "time_varying"); delete!(shapes, lid); continue
        end
        phs = _service_parent_phases(net, sh.parent, roles)
        if e.operation === :rephase
            allowed[lid] = phs
            continue
        end
        reasons = Dict{String,String}()
        for ph in phs
            r, _, _ = _service_collapse(net, index, lid, line, sh, ph, roles, Dict{String,Int}(), "")
            r === nothing || (reasons[ph] = r)
        end
        if align
            ph, r = _service_loaded_phase(net, index, lid, sh, roles, services)
            r = something(r, get(reasons, something(ph, ""), nothing), Some(nothing))
            r === nothing || (reject(lid, r); delete!(shapes, lid); continue)
            allowed[lid] = [ph]
            continue
        end
        ok = [ph for ph in phs if !haskey(reasons, ph)]
        if isempty(ok)
            reject(lid, reasons[first(phs)]); delete!(shapes, lid); continue
        end
        allowed[lid] = ok; why[lid] = reasons
    end
    ordered = sort!(collect(keys(shapes)); by = lid -> (get(rank, shapes[lid].leaf, typemax(Int)), lid))

    # Phase choice, among each service's allowed phases.
    islands = Dict{String,Int}()
    for (i, isl) in enumerate(_galvanic_islands(net)), b in isl
        islands[b] = i
    end
    choice = Dict{String,String}()
    record = Dict{String,Any}()
    if e.assign === :balance_greedy
        totals = Dict{Tuple{Int,String},Float64}()
        demand = Dict(lid => _service_leaf_demand(index, shapes[lid].leaf) for lid in ordered)
        greedy = sort(ordered; by = lid -> (-demand[lid], get(rank, shapes[lid].leaf, typemax(Int)), lid))
        for lid in greedy
            sh = shapes[lid]; isl = get(islands, sh.parent, 0)
            phs = _service_parent_phases(net, sh.parent, roles)
            best = argmin(ph -> (get(totals, (isl, ph), 0.0), findfirst(==(ph), phs)), allowed[lid])
            totals[(isl, best)] = get(totals, (isl, best), 0.0) + demand[lid]
            choice[lid] = best
            record[lid] = Dict{String,Any}("demand_VA" => demand[lid],
                "running_totals_VA" => Dict(ph => get(totals, (isl, ph), 0.0) for ph in phs))
        end
    else
        for (i, lid) in enumerate(ordered)
            sh = shapes[lid]
            phs = _service_parent_phases(net, sh.parent, roles)
            if e.phase_by_line !== nothing
                ph = e.phase_by_line[lid]
                ph in phs || throw(ArgumentError(
                    "phase '$ph' for line '$lid' is not a phase terminal of bus '$(sh.parent)' ($(join(phs, ", ")))"))
                if !(ph in allowed[lid])
                    reject(lid, why[lid][ph]); continue
                end
                choice[lid] = ph
            elseif align
                choice[lid] = only(allowed[lid])
                record[lid] = Dict{String,Any}("order" => i)
            elseif e.assign === :round_robin
                # The i-th phase in turn, or the next allowed one after it.
                start = mod1(i, length(phs))
                choice[lid] = first(phs[mod1(k, length(phs))] for k in start:start+length(phs)-1
                                    if phs[mod1(k, length(phs))] in allowed[lid])
                record[lid] = Dict{String,Any}("order" => i)
            else
                u = _service_draw(e.seed, lid)
                ok = allowed[lid]
                choice[lid] = ok[min(length(ok), floor(Int, u * length(ok)) + 1)]
                record[lid] = Dict{String,Any}("order" => i, "draw" => u)
            end
            !align && length(allowed[lid]) < length(phs) && haskey(record, lid) &&
                (record[lid]["allowed_phases"] = copy(allowed[lid]))
        end
    end

    writes = _FieldWrite[]
    selected = String[]
    clones = Dict{String,Int}()
    for lid in ordered
        haskey(choice, lid) || continue
        sh = shapes[lid]; line = lines[lid]; ph = choice[lid]
        how = e.assign === nothing ? "explicit" : String(e.assign)
        if e.operation === :rephase
            k = only(sh.kph)
            old = sh.tmp[k]
            old == ph && (push!(selected, lid); continue)
            new = copy(sh.tmp); new[k] = ph
            push!(selected, lid)
            push!(writes, _FieldWrite(["line", lid, sh.side_p], new))
            push!(plan.entries, TransformEntry(:line, lid, sh.side_p, copy(sh.tmp), new,
                "scenario_service_rephase", :synthetic,
                "$(plan.name): service moved from parent phase '$old' to '$ph' ($how)"))
            continue
        end
        r, W, E = _service_collapse(net, index, lid, line, sh, ph, roles, clones,
                                    "$(plan.name): collapsed to parent phase '$ph' and neutral ($how)")
        if r === nothing
            push!(selected, lid); append!(writes, W); append!(plan.entries, E)
        else
            reject(lid, r)
        end
    end
    choices = Dict{String,Any}[]
    for lid in selected
        c = Dict{String,Any}("line" => lid, "phase" => choice[lid],
                             "assign" => e.assign === nothing ? "explicit" : String(e.assign))
        haskey(record, lid) && merge!(c, record[lid])
        push!(choices, c)
    end
    push!(plan.selections, Dict{String,Any}("edit" => "ServicePhaseEdit", "selected" => selected,
                                            "explicit" => explicit, "choices" => choices))
    writes
end

# Plan one collapse: returns (reason, writes, entries), with `reason ===
# nothing` when the service supports it. Nothing is written here, so the
# eligibility pre-pass can dry-run it, and a rejected service leaves no change.
function _service_collapse(net, index, lid, line, sh, ph, roles, clones, note)
    kφ = findfirst(k -> sh.tmp[k] == ph, sh.kph) |> i -> i === nothing ? nothing : sh.kph[i]
    kφ === nothing && return ("unresolved_terminal_roles", nothing, nothing)
    keep = [kφ, sh.kn]
    leaf = sh.leaf
    bus = net["bus"][leaf]
    get(bus, "time_series", nothing) isa AbstractDict && !isempty(bus["time_series"]) && return ("time_varying", nothing, nothing)
    lφ = sh.tml[kφ]; ln = sh.tml[sh.kn]
    removed = Set(sh.tml[k] for k in sh.kph if k != kφ)
    # Leaf terminals that are phases but not carried by this line are left as
    # they are only if nothing uses them; keep the rule simple: the leaf bus
    # must have no phase terminal outside the line.
    leaf_phases = [x for x in String.(bus["terminal_names"]) if x in roles.phase]
    all(x -> x == lφ || x in removed, leaf_phases) || return ("leaf_has_other_phases", nothing, nothing)
    # Every reference to a removed terminal must go away with it, including
    # branches that do not energize the leaf (an open tie switch).
    uses_removed(tm) = any(x -> String(x) in removed, tm)
    any(((id, tm),) -> id != lid && uses_removed(tm), _service_at(index.branch_ends, leaf)) &&
        return ("terminal_referenced", nothing, nothing)
    any(uses_removed, _service_at(index.sources, leaf)) && return ("terminal_referenced", nothing, nothing)
    # Equipment at the leaf bus.
    W = _FieldWrite[]; E = TransformEntry[]
    any(d -> uses_removed(get(d, "terminal_map", String[])), _service_at(index.devices, leaf)) &&
        return ("multi_phase_equipment", nothing, nothing)
    for (id, l) in sort(_service_at(index.loads, leaf); by=first)
        tm = String.(get(l, "terminal_map", String[]))
        any(x -> x in removed || x == lφ, tm) || continue
        get(l, "time_series", nothing) isa AbstractDict && !isempty(l["time_series"]) && return ("time_varying", nothing, nothing)
        cfg = string(get(l, "configuration", "WYE"))
        phases = [x for x in tm if x in roles.phase]
        if cfg == "DELTA" || length(phases) > 1 && cfg == "SINGLE_PHASE"
            return ("multi_phase_equipment", nothing, nothing)
        end
        any(x -> !(x in roles.phase) && x != ln, tm) && return ("unsupported_load_terminal", nothing, nothing)
        length(phases) == 1 && phases[1] == lφ && continue          # already on the kept phase
        n = length(phases)
        p = Float64.(l["p_nom"]); q = Float64.(l["q_nom"])
        length(p) == length(q) == n || return ("malformed_load", nothing, nothing)
        for k in ("model", "v_nom", _LOAD_LAW_FIELDS...)
            v = get(l, k, nothing)
            v isa AbstractVector && length(v) > 1 && !allequal(v) && return ("unequal_load_law", nothing, nothing)
        end
        new_tm = ln in tm ? [lφ, ln] : [lφ]
        changes = Any[("terminal_map", tm, new_tm)]
        n > 1 && append!(changes, [("p_nom", l["p_nom"], [sum(p)]), ("q_nom", l["q_nom"], [sum(q)])])
        for k in ("v_nom", _LOAD_LAW_FIELDS...)
            v = get(l, k, nothing)
            v isa AbstractVector && length(v) > 1 && push!(changes, (k, v, [Float64(v[1])]))
        end
        for (k, old, new) in changes
            push!(W, _FieldWrite(["load", id, k], new))
            push!(E, TransformEntry(:load, id, k, deepcopy(old), deepcopy(new),
                "scenario_service_collapse", :synthetic,
                n > 1 ? "$note; phase powers summed onto the kept phase (a change of allocation)" :
                        "$note; load moved to the kept phase"))
        end
    end
    # Line conductors and impedance.
    for (side, tm) in ((sh.side_l, sh.tml), (sh.side_p, sh.tmp))
        push!(W, _FieldWrite(["line", lid, side], tm[keep]))
        push!(E, TransformEntry(:line, lid, side, copy(tm), tm[keep], "scenario_service_collapse",
            :synthetic, note))
    end
    slice(d) = begin
        out = Dict{String,Any}()
        for (a, i) in enumerate(keep), (b, j) in enumerate(keep), pre in _LINE_MATRIX_PREFIXES
            key = "$(pre)$(i)_$(j)"
            haskey(d, key) && (out["$(pre)$(a)_$(b)"] = d[key])
        end
        for k in ("i_max", "s_max")
            v = get(d, k, nothing)
            v isa AbstractVector && length(v) >= maximum(keep) && (out[k] = v[keep])
        end
        out
    end
    matrix_key(k) = any(p -> startswith(k, p), _LINE_MATRIX_PREFIXES)
    # Inline line matrices and ratings.
    if any(matrix_key, keys(line)) || any(k -> get(line, k, nothing) isa AbstractVector, ("i_max", "s_max"))
        # Rewrite the whole reindexed matrix: delete every old entry that the
        # submatrix does not reuse under the same name, then write every new one.
        sl = slice(line)
        for k in sort!(collect(keys(line)))
            (matrix_key(k) || k in ("i_max", "s_max")) || continue
            haskey(sl, k) && continue
            push!(W, _FieldWrite(["line", lid, k], _DELETE_FIELD))
            push!(E, TransformEntry(:line, lid, k, deepcopy(line[k]), nothing,
                "scenario_service_collapse", :synthetic, "$note; reindexed or removed conductor"))
        end
        for k in sort!(collect(keys(sl)))
            get(line, k, nothing) == sl[k] && continue
            push!(W, _FieldWrite(["line", lid, k], sl[k]))
            push!(E, TransformEntry(:line, lid, k, deepcopy(get(line, k, nothing)), deepcopy(sl[k]),
                "scenario_service_collapse", :synthetic, "$note; principal submatrix, not Kron"))
        end
    end
    lc_id = get(line, "linecode", nothing)
    if lc_id isa AbstractString
        lc = get(get(net, "linecode", Dict()), lc_id, nothing)
        lc isa AbstractDict || return ("missing_linecode", nothing, nothing)
        haskey(lc, "line_geometry") && return ("geometry_linecode", nothing, nothing)
        new_lc = slice(lc)
        haskey(lc, "source") && (new_lc["source"] = lc["source"])
        base = "$(lc_id)__svc_$(keep[1])_$(keep[2])"
        # Unique among existing linecodes and among clones planned in this edit.
        n_used = get(clones, base, 0) + 1
        cid = n_used == 1 ? base : "$(base)_$n_used"
        while haskey(get(net, "linecode", Dict()), cid)
            n_used += 1; cid = "$(base)_$n_used"
        end
        clones[base] = n_used
        push!(W, _FieldWrite(["linecode", cid], new_lc))
        push!(E, TransformEntry(:linecode, cid, "*", nothing, deepcopy(new_lc),
            "scenario_service_collapse", :synthetic,
            "$note; principal submatrix of '$lc_id' over conductors $(keep), not Kron" *
            (haskey(lc, "derivation") ? "; derivation record not carried" : "")))
        push!(W, _FieldWrite(["line", lid, "linecode"], cid))
        push!(E, TransformEntry(:line, lid, "linecode", lc_id, cid, "scenario_service_collapse",
            :synthetic, note))
    end
    # Leaf bus terminals and bounds.
    names = String.(bus["terminal_names"])
    new_names = [x for x in names if !(x in removed)]
    push!(W, _FieldWrite(["bus", leaf, "terminal_names"], new_names))
    push!(E, TransformEntry(:bus, leaf, "terminal_names", copy(names), new_names,
        "scenario_service_collapse", :synthetic, note))
    kept_pos = findfirst(==(lφ), leaf_phases)
    # Per-phase fields keep the surviving phase's entry (bounds, and the
    # nominal angle va_nom written by augment_case); phase-pair and sequence
    # fields have no meaning with one phase.
    per_phase = something(_entries_per_phase(roles, bus), Dict{String,Any}())
    for k in ("v_min", "v_max", "vpn_min", "vpn_max", "va_nom")
        v = get(per_phase, k, get(bus, k, nothing))
        v isa AbstractVector && length(v) == length(leaf_phases) || continue
        push!(W, _FieldWrite(["bus", leaf, k], [v[kept_pos]]))
        push!(E, TransformEntry(:bus, leaf, k, deepcopy(v), [v[kept_pos]],
            "scenario_service_collapse", :synthetic, "$note; kept phase's entry"))
    end
    for k in ("vpp_min", "vpp_max", "va_diff_min", "va_diff_max", _SEQUENCE_BOUND_FIELDS...)
        haskey(bus, k) || continue
        push!(W, _FieldWrite(["bus", leaf, k], _DELETE_FIELD))
        push!(E, TransformEntry(:bus, leaf, k, deepcopy(bus[k]), nothing,
            "scenario_service_collapse", :synthetic, "$note; undefined with one phase"))
    end
    gt = get(bus, "perfectly_grounded_terminals", nothing)
    if gt isa AbstractVector && any(x -> x in removed, gt)
        newg = [x for x in String.(gt) if !(x in removed)]
        push!(W, _FieldWrite(["bus", leaf, "perfectly_grounded_terminals"], newg))
        push!(E, TransformEntry(:bus, leaf, "perfectly_grounded_terminals", copy(gt), newg,
            "scenario_service_collapse", :synthetic, note))
    end
    (nothing, W, E)
end
