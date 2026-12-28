# GroundingEdit (#417): add or change neutral-to-earth grounding at selected
# buses. Scenario-edit contract in scenario_edits.jl. This changes network
# physics (neutral voltages, currents, losses, feasibility); it is a study
# assumption, not an earthing-system certification.

const _GROUNDING_RULES = (:load_buses, :leaf_buses, :transformer_secondaries)

"""
    GroundingEdit(; bus_ids=nothing, template=nothing, impedance, policy=:add,
                    every=1, id_prefix="gnd_", assumptions=String[])

Ground the neutral of selected buses through a finite impedance, or ideally.
A [`ScenarioEdit`](@ref) for [`apply_scenario`](@ref).

Where
-----
- `bus_ids` — explicit bus ids; or
- `template` — a placement template:
  `:load_buses` (every bus that hosts a load: a multiple-earthed-neutral
  study template), `:leaf_buses` (feeder ends: buses with one
  incident branch, so two parallel feeds are not a leaf), or
  `:transformer_secondaries` (the non-source side of every two-bus
  transformer: a neutral earth at the supply; earths that exist elsewhere
  stay). A template places neutral earths; it does not set the
  protective-earthing system (TN, TT, IT), which the data model does not
  represent.
- `every = n` keeps every n-th **eligible** template candidate, in
  breadth-first order from the voltage sources (ties broken by bus id); the
  others are reported as `thinned`. A bus this edit already grounded still
  counts, so re-applying an edit keeps the same buses. Explicit `bus_ids`
  take every bus. Source buses are never leaf buses.
- The grounded terminal is the bus's **neutral by declared role** (the case's
  terminal conventions), never a label guess. A bus without a resolved
  neutral, or not connected to a voltage source, is not eligible.

What
----
- `impedance` — a finite complex impedance Z [Ω] with Re Z ≥ 0 and Z ≠ 0,
  added as a scalar shunt `G_1_1 + jB_1_1 = 1/Z` on the neutral; or `:ideal`,
  which adds the neutral to the bus's `perfectly_grounded_terminals`. A small
  impedance is never turned into an ideal ground, nor `:ideal` into a large
  admittance.

Existing earth paths (`policy`)
-------------------------------
- `:add` — keep every existing path. An added shunt in parallel with an
  existing one is reported (`I.SCENARIO.GROUNDING_PARALLEL_PATH`); equal
  impedances do not make them duplicates.
- `:replace` — remove the single-terminal neutral-to-earth shunts at the point
  (each removal is recorded) and add the new one. A bus whose neutral is
  grounded inside a transformer (`r/x_neutral_*`) or by a multi-terminal shunt
  is not eligible; the transformer-internal case needs an explicit extraction
  first.
- `:skip_if_grounded` — leave a point that already has an earth path alone.

An existing earth path is a shunt through which the neutral's voltage drives
current to earth (the neutral's column of the shunt's assembled G or B matrix
does not sum to zero), or transformer-internal neutral grounding. A shunt that
only connects the neutral to another terminal, such as a phase-to-neutral
load, is not one, nor is a phase-to-earth shunt with no neutral entries.

A perfectly grounded neutral is never edited. Shunts this edit created are
recorded in `extras.scenario_provenance`, so applying the edit again updates
them in place instead of adding parallel copies, under every policy.

`assumptions` are free-text study assumptions (for example the MEN practice
being modeled); they are recorded with the edit. Soil, electrode, touch-voltage
and protection behavior are outside this model.

Under a rule, an ineligible bus is reported as `I.SCENARIO.EXCLUDED` with
`reason` one of `no_neutral`, `no_source_connection`, `perfectly_grounded`,
`already_grounded`, `internal_transformer_grounding`, `multi_terminal_shunt`
or `thinned`.
"""
struct GroundingEdit <: ScenarioEdit
    bus_ids     :: Union{Vector{String},Nothing}
    template    :: Union{Symbol,Nothing}
    impedance   :: Union{ComplexF64,Symbol}
    policy      :: Symbol
    every       :: Int
    id_prefix   :: String
    assumptions :: Vector{String}
end
function GroundingEdit(; bus_ids=nothing, template=nothing, impedance, policy::Symbol=:add,
                       every::Integer=1, id_prefix::AbstractString="gnd_", assumptions=String[])
    impedance isa Union{Number,Symbol} ||
        throw(ArgumentError("impedance must be a number [Ω] or :ideal"))
    (bus_ids === nothing) == (template === nothing) && throw(ArgumentError(
        "give exactly one of bus_ids (explicit buses) and template (one of $(_GROUNDING_RULES))"))
    template === nothing || template isa Symbol ||
        throw(ArgumentError("template must be one of $(_GROUNDING_RULES)"))
    ids = bus_ids === nothing ? nothing : _edit_ids(bus_ids, "bus_ids")
    ids isa Symbol && throw(ArgumentError("bus_ids takes ids; use template = :$ids for a placement template"))
    GroundingEdit(ids, template, impedance isa Symbol ? impedance : ComplexF64(impedance),
                  policy, Int(every), String(id_prefix), String.(assumptions))
end

_reason_hint(::GroundingEdit, r::AbstractString) =
    r == "no_neutral" ? "the bus has no neutral-role terminal; check terminal_conventions" :
    r == "no_source_connection" ? "the bus is not connected to a voltage source" :
    r == "perfectly_grounded" ? "the neutral is already ideally grounded and is never edited" :
    r == "already_grounded" ? "use policy = :add to keep the existing path, or :replace" :
    r == "internal_transformer_grounding" ? "use policy = :add, or extract the transformer grounding first" :
    r == "multi_terminal_shunt" ? "use policy = :add; a multi-terminal shunt cannot be partly removed" : ""

function _validate_edit(e::GroundingEdit)
    if e.template !== nothing
        e.template in _GROUNDING_RULES || throw(ArgumentError(
            "GroundingEdit template must be one of $(_GROUNDING_RULES), got :$(e.template)"))
    else
        isempty(e.bus_ids) && throw(ArgumentError("bus_ids must not be empty"))
        length(unique(e.bus_ids)) == length(e.bus_ids) ||
            throw(ArgumentError("bus_ids contains duplicates"))
        e.every == 1 || throw(ArgumentError("every applies only to a placement template"))
    end
    e.every >= 1 || throw(ArgumentError("every must be a positive integer"))
    e.policy in (:add, :replace, :skip_if_grounded) || throw(ArgumentError(
        "GroundingEdit policy must be :add, :replace or :skip_if_grounded"))
    if e.impedance isa Symbol
        e.impedance === :ideal ||
            throw(ArgumentError("impedance must be a finite complex number or :ideal"))
    else
        z = e.impedance
        isfinite(real(z)) && isfinite(imag(z)) && real(z) >= 0 && !iszero(z) ||
            throw(ArgumentError("grounding impedance must be finite and nonzero with " *
                                "nonnegative resistance, got $z Ω; use :ideal for a solid ground"))
    end
    isempty(strip(e.id_prefix)) && throw(ArgumentError("id_prefix must not be empty"))
    nothing
end

# Bus adjacency over lines, closed switches and transformers.
function _grounding_adjacency(net)
    adj = Dict{String,Vector{String}}()
    link(a, b) = a isa AbstractString && b isa AbstractString && a != b &&
        (push!(get!(adj, a, String[]), b); push!(get!(adj, b, String[]), a))
    for kind in ("line", "switch"), (_, c) in get(net, kind, Dict())
        c isa AbstractDict || continue
        kind == "switch" && get(c, "open_switch", false) === true && continue
        link(get(c, "bus_from", nothing), get(c, "bus_to", nothing))
    end
    for (subtype, sub) in get(net, "transformer", Dict()), (_, c) in (sub isa AbstractDict ? sub : Dict())
        c isa AbstractDict || continue
        if subtype in WINDING_LIST_SUBTYPES
            bs = [get(w, "bus", nothing) for w in get(c, "windings", []) if w isa AbstractDict]
            for k in 2:length(bs); link(bs[1], bs[k]); end
        else
            link(get(c, "bus_from", nothing), get(c, "bus_to", nothing))
        end
    end
    adj
end

# Breadth-first bus order from the voltage-source buses; unreached buses are
# not connected to a source.
function _grounding_bfs(net, adj)
    order = String[]; seen = Set{String}()
    queue = sort!(unique([String(vs["bus"]) for vs in values(get(net, "voltage_source", Dict()))
                          if vs isa AbstractDict && get(vs, "bus", nothing) isa AbstractString]))
    foreach(b -> push!(seen, b), queue)
    while !isempty(queue)
        b = popfirst!(queue); push!(order, b)
        for nb in sort!(unique(get(adj, b, String[])))
            nb in seen && continue
            push!(seen, nb); push!(queue, nb)
        end
    end
    order
end

function _grounding_candidates(net, e, order, adj)
    e.bus_ids === nothing || return copy(e.bus_ids)
    rule = e.template
    pick = if rule === :load_buses
        Set(String(l["bus"]) for l in values(get(net, "load", Dict()))
            if l isa AbstractDict && get(l, "bus", nothing) isa AbstractString)
    elseif rule === :leaf_buses
        sources = Set(String(vs["bus"]) for vs in values(get(net, "voltage_source", Dict()))
                      if vs isa AbstractDict && get(vs, "bus", nothing) isa AbstractString)
        # One incident branch (line, closed switch or transformer), not one
        # neighbor: a bus fed by two parallel branches has two supply paths.
        Set(b for b in keys(get(net, "bus", Dict()))
            if length(get(adj, b, String[])) == 1 && !(b in sources))
    else
        sources = Set(String(vs["bus"]) for vs in values(get(net, "voltage_source", Dict()))
                      if vs isa AbstractDict && get(vs, "bus", nothing) isa AbstractString)
        rank = Dict(b => i for (i, b) in enumerate(order))
        s = Set{String}()
        for (subtype, sub) in get(net, "transformer", Dict())
            subtype in WINDING_LIST_SUBTYPES && continue
            for (_, c) in (sub isa AbstractDict ? sub : Dict())
                f = get(c, "bus_from", nothing); t = get(c, "bus_to", nothing)
                (f isa AbstractString && t isa AbstractString) || continue
                # The side farther from the sources is the secondary.
                rf = get(rank, f, typemax(Int)); rt = get(rank, t, typemax(Int))
                push!(s, rt >= rf ? t : f)
            end
        end
        setdiff(s, sources)
    end
    ordered = [b for b in order if b in pick]
    append!(ordered, sort!([b for b in pick if !(b in ordered)]))   # unreached: reported later
    ordered
end

# Owned shunt ids at (bus, terminal), from the provenance records.
function _grounding_owned(net, bid, t)
    prov = _scenario_provenance(net)
    prov === nothing && return String[]
    ids = String[]
    for (k, rec) in prov
        startswith(k, "shunt/") && endswith(k, "/owner") || continue
        rec isa AbstractDict && get(rec, "bus", nothing) == bid && get(rec, "terminal", nothing) == t || continue
        id = k[length("shunt/")+1:end-length("/owner")]
        haskey(get(net, "shunt", Dict()), id) && push!(ids, id)
    end
    sort!(ids)
end

# Whether a shunt gives terminal `t` (the neutral) a path to earth. The
# matrix is assembled as the OPF assembles it (`_pattern_keys_to_matrix`,
# which also fills the upper-triangle shorthand). The shunt's net current to
# earth is 1ᵀ(G + jB)V, and the neutral's share of it is the sum of the
# neutral's column. Zero for a phase-to-neutral device g[1 -1; -1 1], and zero
# for a phase-to-earth shunt whose neutral row and column are empty: neither
# earths the neutral.
function _shunt_neutral_earth_path(sh, t)
    tm = String.(get(sh, "terminal_map", String[]))
    k = findfirst(==(t), tm)
    k === nothing && return false
    n = length(tm)
    for prefix in ("G_", "B_")
        m = try
            _pattern_keys_to_matrix(sh, prefix)
        catch
            return true                                   # malformed: assume a path
        end
        m === nothing && continue
        size(m, 1) <= n || return true
        col = [i <= size(m, 1) && k <= size(m, 2) ? m[i, k] : 0.0 for i in 1:n]
        scale = maximum(abs, col; init=0.0)
        abs(sum(col)) > 8 * eps(max(scale, 1.0)) * n && return true
    end
    false
end

function _grounding_internal(net, bid)
    for (subtype, sub) in get(net, "transformer", Dict()), (_, c) in (sub isa AbstractDict ? sub : Dict())
        c isa AbstractDict || continue
        if subtype in WINDING_LIST_SUBTYPES
            any(w -> w isa AbstractDict && get(w, "bus", nothing) == bid &&
                any(k -> (v = get(w, k, 0.0); v isa Real && !iszero(v)),
                    ("r_neutral", "x_neutral")), get(c, "windings", [])) && return true
        else
            # Set fields ground the neutral, an explicit zero solidly.
            get(c, "bus_from", nothing) == bid && _xfmr_neutral_grounding(c, "from") !== nothing && return true
            get(c, "bus_to", nothing) == bid && _xfmr_neutral_grounding(c, "to") !== nothing && return true
        end
    end
    false
end

function _plan_edit(net, e::GroundingEdit, plan::_ScenarioPlan)
    _validate_edit(e)
    buses = get(net, "bus", Dict())
    explicit = e.bus_ids !== nothing
    if explicit
        for b in e.bus_ids
            haskey(buses, b) || throw(ArgumentError("unknown bus '$b'"))
        end
    end
    adj = _grounding_adjacency(net)
    order = _grounding_bfs(net, adj)
    reached = Set(order)
    roles = _index_roles(net)
    shunts = get(net, "shunt", Dict())
    taken = Set(keys(shunts))
    writes = _FieldWrite[]
    selected = String[]
    reject(bid, reason) = _scenario_reject!(plan, e, explicit, "bus", bid, reason)
    eligible_seen = 0      # `every = n` thins the eligible candidates
    zdesc = e.impedance === :ideal ? "ideal ground" : "Z = $(e.impedance) Ω"
    assumptions = isempty(e.assumptions) ? "" : "; assumptions: " * join(e.assumptions, "; ")
    for bid in _grounding_candidates(net, e, order, adj)
        bus = buses[bid]
        n = _index_bus_neutral(net, bid, roles)
        if n === nothing
            reject(bid, "no_neutral"); continue
        end
        if !(bid in reached)
            reject(bid, "no_source_connection"); continue
        end
        grounded = String.(get(bus, "perfectly_grounded_terminals", String[]))
        owned = _grounding_owned(net, bid, n)
        if n in grounded
            # An ideal ground this edit made: re-applying is a no-op, but the bus
            # still counts as an eligible candidate, so that `every = n` keeps
            # the same buses on every application.
            rec = _scenario_baseline(net, "bus", bid, "perfectly_grounded_terminals")
            if e.impedance === :ideal && rec isa AbstractVector && !(n in String.(rec))
                eligible_seen += 1
                if (eligible_seen - 1) % e.every != 0
                    _scenario_exclude!(plan, e, "bus", bid, "thinned")
                else
                    push!(selected, bid)
                end
                continue
            end
            reject(bid, "perfectly_grounded"); continue
        end
        single = String[]; multi = String[]
        for (sid, sh) in shunts
            sh isa AbstractDict && get(sh, "bus", nothing) == bid || continue
            sid in owned && continue
            tm = String.(get(sh, "terminal_map", String[]))
            n in tm || continue
            _shunt_neutral_earth_path(sh, n) || continue   # touches the neutral without earthing it
            length(tm) == 1 ? push!(single, sid) : push!(multi, sid)
        end
        sort!(single); sort!(multi)
        internal = _grounding_internal(net, bid)
        existing = !isempty(single) || !isempty(multi) || internal
        if e.policy === :skip_if_grounded && existing
            reject(bid, "already_grounded"); continue
        end
        if e.policy === :replace
            if internal
                reject(bid, "internal_transformer_grounding"); continue
            end
            if !isempty(multi)
                reject(bid, "multi_terminal_shunt"); continue
            end
        end
        eligible_seen += 1
        if (eligible_seen - 1) % e.every != 0
            _scenario_exclude!(plan, e, "bus", bid, "thinned")
            continue
        end
        push!(selected, bid)
        note = "$(plan.name): neutral '$n' to earth, $zdesc ($(e.policy))$assumptions"
        if e.policy === :replace
            for sid in single
                push!(writes, _FieldWrite(["shunt", sid], _DELETE_FIELD))
                push!(plan.entries, TransformEntry(:shunt, sid, "*", deepcopy(shunts[sid]),
                    nothing, "scenario_grounding_replace", :synthetic,
                    "$(plan.name): existing neutral-to-earth shunt removed (policy :replace)"))
            end
        end
        if e.impedance === :ideal
            for sid in owned       # an ideal ground replaces this edit's own shunts
                push!(writes, _FieldWrite(["shunt", sid], _DELETE_FIELD))
                push!(plan.entries, TransformEntry(:shunt, sid, "*", deepcopy(shunts[sid]),
                    nothing, "scenario_grounding_update", :synthetic, note))
            end
            new = vcat(grounded, [n])
            push!(writes, _FieldWrite(["bus", bid, "perfectly_grounded_terminals"], new))
            push!(plan.entries, TransformEntry(:bus, bid, "perfectly_grounded_terminals",
                haskey(bus, "perfectly_grounded_terminals") ? copy(grounded) : nothing,
                copy(new), "scenario_grounding_ideal", :synthetic, note))
            _scenario_baseline(net, "bus", bid, "perfectly_grounded_terminals") === nothing &&
                push!(plan.baselines, (_scenario_baseline_key("bus", bid, "perfectly_grounded_terminals"),
                    Dict{String,Any}("baseline" => copy(grounded), "edit" => "GroundingEdit",
                                     "scenario" => plan.name)))
            continue
        end
        y = inv(e.impedance)
        record = Dict{String,Any}("bus" => bid, "terminal_map" => [n],
                                  "G_1_1" => real(y), "B_1_1" => imag(y))
        if !isempty(owned)
            sid = first(owned)
            old = shunts[sid]
            if old != record
                push!(writes, _FieldWrite(["shunt", sid], record))
                push!(plan.entries, TransformEntry(:shunt, sid, "*", deepcopy(old), deepcopy(record),
                    "scenario_grounding_update", :synthetic, note))
            end
            for extra in owned[2:end]
                push!(writes, _FieldWrite(["shunt", extra], _DELETE_FIELD))
                push!(plan.entries, TransformEntry(:shunt, extra, "*", deepcopy(shunts[extra]),
                    nothing, "scenario_grounding_update", :synthetic, note))
            end
            continue
        end
        base = "$(e.id_prefix)$(bid)_$(n)"
        sid = base; k = 1
        while sid in taken
            k += 1; sid = "$(base)_$k"
        end
        push!(taken, sid)
        push!(writes, _FieldWrite(["shunt", sid], record))
        push!(plan.entries, TransformEntry(:shunt, sid, "*", nothing, deepcopy(record),
            "scenario_grounding_add", :synthetic, note))
        push!(plan.baselines, ("shunt/$sid/owner", Dict{String,Any}("baseline" => nothing,
            "edit" => "GroundingEdit", "scenario" => plan.name, "bus" => bid, "terminal" => n)))
        parallel = e.policy === :add ? [single; multi] : String[]
        (isempty(parallel) && !internal) || e.policy !== :add || push!(plan.findings,
            Finding(INFO, "I.SCENARIO.GROUNDING_PARALLEL_PATH", :scenario, :bus, bid,
                "GroundingEdit added shunt '$sid' at bus '$bid' in parallel with an existing " *
                "earth path; both are kept.",
                Dict{String,Any}("edit" => "GroundingEdit", "shunt" => sid,
                                 "existing_shunts" => parallel,
                                 "transformer_internal_grounding" => internal)))
    end
    push!(plan.selections, Dict{String,Any}("edit" => "GroundingEdit", "selected" => selected,
                                            "explicit" => explicit))
    writes
end
