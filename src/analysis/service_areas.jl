# analysis/service_areas.jl
#
# What network lies beyond a point, and whether anything is connected there.
#
# One index (`_service_area_index`) answers this for the whole case in time
# linear in its size. It has three layers:
#
#   * buses, joined by lines and closed switches, each with the equipment
#     attached to it;
#   * nodes, the buses that closed switches and zero-impedance lines hold at
#     one point. Whether an end or a junction is one depends on nodes, so a
#     switch in series does not turn a line end into a pass-through point;
#   * areas, the nodes that lines and closed switches join without crossing a
#     transformer. The network on one side of a transformer is an area.
#
# What is not a connection: an open switch; a branch that maps only neutral or
# earth terminals at both ends (`_neutral_only_branch`); a transformer; the DC
# network. A converter counts as equipment at its AC bus. The data model has no
# in-service flag: `from_dss` leaves disabled elements out, so a case holds
# none.

# Kinds of equipment, in the order of the columns of the count matrix.
const _SERVICE_EQUIPMENT = ("load", "generator", "ibr", "voltage_source",
                            "capacitor", "shunt", "transformer", "neutral_branch")
# The kinds that use or supply power for somebody. Storage is an `ibr`.
const _CUSTOMER_EQUIPMENT = ("load", "generator", "ibr")
_service_kind(kind) = findfirst(==(kind), _SERVICE_EQUIPMENT)::Int

"""
    _shunt_kind(sh, roles, bus=nothing) -> Symbol

What shunt `sh` on the bus record `bus` is:

- `:neutral_earth` when it does no more than connect a neutral to earth, as the
  neutral earth of a service does. Every terminal it acts on has the neutral or
  earth role and not the phase role, and it is not mainly reactive: the entries
  of `B` sum to no more than those of `G`, in magnitude. A neutral reactor or an
  arc-suppression coil is therefore equipment, but a resistive neutral earth of
  any size counts as an earth, a neutral earthing resistor included;
- `:undetermined` when it would be one if its single terminal were a neutral,
  and nothing says whether it is: the case declares no `terminal_conventions`
  and the bus names no neutral, the conventions are malformed, or they leave the
  label out;
- `:equipment` otherwise, also when its matrix cannot be read.

It acts on the terminals with a nonzero row or column in `G + jB`; a shunt whose
matrix is all zero is judged by its whole terminal map.

The roles are the declared `terminal_conventions`. Without them they are the
naming convention (`n`, `N` or `n_ref`) and the `neutral_terminal` of the bus, in
the way of `_index_bus_neutral`. A three-wire or Kron-reduced case has no neutral
terminal, so none of its shunts is a neutral earth.
"""
function _shunt_kind(sh, roles, bus=nothing)::Symbol
    sh isa AbstractDict || return :equipment
    tm = _terminal_list(get(sh, "terminal_map", nothing))
    isempty(tm) && return :equipment
    G, B = if length(tm) == 1             # the common record; no matrix to build
        g = get(sh, "G_1_1", 0.0); b = get(sh, "B_1_1", 0.0)
        g isa Real && b isa Real || return :equipment
        (g, b)
    else
        try
            (_pattern_keys_to_matrix(sh, "G_"), _pattern_keys_to_matrix(sh, "B_"))
        catch err
            err isa InterruptException && rethrow()
            return :equipment
        end
    end
    known_phase(x) = !(roles isa TerminalRoles) ? false :
        roles.inferred ? bus isa Dict && _neutral_terminal(bus) !== nothing : x in roles.phase
    _shunt_kind(tm, G, B, roles isa TerminalRoles, x -> _is_bus_return(x, roles, bus), known_phase)
end

# Shunt `i` of the tables.
function _shunt_kind(tp::_Topology, i::Integer)::Symbol
    (; t, roles) = tp
    nodes, bus = t.shunt.terminal_map[i], t.shunt.bus[i]
    # A matrix with an entry that is not a number is absent from its column.
    fields = get(t.extras, (:shunt, Int32(i)), nothing)
    if fields !== nothing && any(k -> _is_matrix_key(k, ("G_", "B_")), keys(fields))
        tp.case === nothing && return :equipment
        return _shunt_kind(tp.case["shunt"][t.shunt.id[i]], roles, bus == 0 ? nothing : tp.case["bus"][t.bus.id[bus]])
    end
    # Of a shunt with one terminal only the first entry counts, as in its record.
    matrix(M) = isempty(M) ? nothing : length(nodes) == 1 ? view(M, 1:1, 1:1) : M
    G, B = matrix(t.shunt.G[i]), matrix(t.shunt.B[i])
    given = _given(t, :shunt, i, "terminal_map")
    given === nothing || return _shunt_kind(_terminal_list(given), G, B, roles isa TerminalRoles,
        x -> _return_only_label(x, roles) || (roles.inferred && bus != 0 && x == _bus_neutral(t, bus)),
        x -> roles isa TerminalRoles && (roles.inferred ? bus != 0 && _bus_neutral(t, bus) !== nothing : x in roles.phase))
    _shunt_kind(nodes, G, B, roles isa TerminalRoles,
        n -> tp.returns[n] || (roles.inferred && t.node.role[n] == NEUTRAL),
        n -> roles.inferred ? _bus_neutral(t, bus) !== nothing : t.node.terminal[n] in roles.phase)
end

# The rule itself. `terminals` may be labels or nodes; `is_return` and `known_phase`
# say of one of them whether it is a neutral or earth, and whether the case calls it a
# phase. An absent matrix is `nothing`.
function _shunt_kind(terminals::AbstractVector, G, B, has_roles::Bool, is_return, known_phase)::Symbol
    isempty(terminals) && return :equipment
    touched = falses(length(terminals)); total = [0.0, 0.0]
    for (k, M) in enumerate((G, B))
        M === nothing && continue
        size(M, 1) == size(M, 2) <= length(terminals) && all(isfinite, M) || return :equipment
        total[k] = sum(abs, M)
        for i in axes(M, 1), j in axes(M, 2)
            iszero(M[i, j]) || (touched[i] = touched[j] = true)
        end
    end
    total[2] <= total[1] || return :equipment
    acts_on = any(touched) ? terminals[touched] : terminals
    alone = length(acts_on) == 1
    has_roles || return alone ? :undetermined : :equipment
    all(is_return, acts_on) && return :neutral_earth
    # One terminal without a neutral role: a phase where the case says so.
    alone && !known_phase(only(acts_on)) ? :undetermined : :equipment
end

# Whether terminal `t` of the bus record `bus` is a neutral or an earth: by its
# role, or without declared conventions by the `neutral_terminal` of the bus.
_is_bus_return(t, roles, bus) = _return_only_label(t, roles) ||
    (roles.inferred && bus isa AbstractDict && t == get(bus, "neutral_terminal", nothing))

# `_neutral_only_branch` with the neutral of each end bus (`_is_bus_return`).
function _bus_neutral_only_branch(br, roles, buses)::Bool
    roles isa TerminalRoles || return false
    all((("terminal_map_from", "bus_from"), ("terminal_map_to", "bus_to"))) do (map_key, bus_key)
        tm = get(br, map_key, nothing); bus = get(buses, get(br, bus_key, nothing), nothing)
        tm isa AbstractVector && !isempty(tm) && all(t -> _is_bus_return(t, roles, bus), tm)
    end
end

"""
    _earth_rods(net, roles) -> (earthed, rods)

Buses that only earth another one: a bus without a phase terminal, joined to one
other bus by branches that map neutral or earth terminals alone
(`_bus_neutral_only_branch`), with nothing else than an earth on a terminal that such
a branch lands on: a neutral earth (`_shunt_kind`) or a perfectly grounded terminal.
`rods` is the set of them, and `earthed` counts them per bus that they earth.
"""
function _earth_rods(net, roles)
    tp = _topology(net)
    earthed, rods = _earth_rods(tp)
    names = tp.t.bus.id
    (earthed=Dict{String,Int}(names[b] => n for (b, n) in earthed), rods=Set{String}(names[b] for b in rods))
end

# The same with the rows of the buses.
function _earth_rods(tp::_Topology)
    t = tp.t
    earthed = Dict{Int32,Int}(); rods = Set{Int32}()
    neutral_ends = Set{Tuple{Int32,Int32}}(); phase_branch = Set{Int32}()
    joined = Dict{Int32,Set{Int32}}()       # distinct neighbors by neutral-only branches
    landed = Dict{Int32,Set{Int32}}()       # nodes on which those branches end
    for (kind, table) in ((:line, t.line), (:switch, t.switch)), i in eachindex(table.id)
        kind === :switch && t.switch.open_switch[i] === true && continue
        a, b = table.bus_from[i], table.bus_to[i]
        a == b && continue
        if a != 0 && b != 0 && _neutral_only_row(tp, kind, table, i; of_bus=true)
            push!(neutral_ends, minmax(a, b))
            for (x, y, nodes) in ((a, b, table.terminal_map_from[i]), (b, a, table.terminal_map_to[i]))
                push!(get!(() -> Set{Int32}(), joined, x), y)
                union!(get!(() -> Set{Int32}(), landed, x), nodes)
            end
        else
            push!(phase_branch, a, b)
        end
    end
    isempty(neutral_ends) && return (; earthed, rods)
    occupied = falses(length(t.bus.id)); grounded = copy(t.node.grounded)
    occupy!(b) = (b == 0 || (occupied[b] = true); nothing)
    for table in (t.load, t.generator, t.ibr, t.voltage_source, t.capacitor); foreach(occupy!, table.bus); end
    foreach(b -> foreach(occupy!, b), (t.transformer.bus_from, t.transformer.bus_to, t.winding.bus))
    for (i, b) in enumerate(t.shunt.bus)
        b == 0 && continue
        _shunt_kind(tp, i) === :neutral_earth || (occupy!(b); continue)
        for n in t.shunt.terminal_map[i]; n == 0 || (grounded[n] = true); end
    end
    function is_rod(b)
        length(joined[b]) == 1 && !(b in phase_branch) && !occupied[b] || return false
        all(n -> tp.returns[n] || (tp.roles.inferred && t.node.role[n] == NEUTRAL), bus_nodes(t, b)) &&
            any(n -> n != 0 && grounded[n], landed[b])
    end
    for (a, b) in neutral_ends, (near, far) in ((a, b), (b, a))
        is_rod(far) && !is_rod(near) || continue
        push!(rods, far); earthed[near] = get(earthed, near, 0) + 1
    end
    (; earthed, rods)
end

# Whether a line holds its two buses at one point: every conductor has zero
# series impedance. `code_is_zero` caches the answer per linecode. A line
# whose impedance is missing or cannot be read is not a tie.
function _zero_impedance_line(l, linecodes, code_is_zero)::Bool
    zero_z(rec) = begin
        R = _pattern_keys_to_matrix(rec, "R_series_"); X = _pattern_keys_to_matrix(rec, "X_series_")
        !(R === nothing && X === nothing) &&
            (R === nothing || all(iszero, R)) && (X === nothing || all(iszero, X))
    end
    try
        _line_has_inline_z(l) && return zero_z(l)
        code = get(l, "linecode", nothing)
        rec = code isa AbstractString ? get(linecodes, code, nothing) : nothing
        rec isa AbstractDict || return false
        len = get(l, "length", nothing)
        len isa Real && iszero(len) && return true
        return get!(() -> zero_z(rec), code_is_zero, String(code))
    catch err
        err isa InterruptException && rethrow()
        return false
    end
end

# Remove every vertex that has at most one remaining neighbor and is not held,
# until none is left. `neighbors` lists distinct neighbors, so parallel branches
# count as one. Updates `alive`; visits each edge at most twice. `work` counts the
# neighbors looked at, for the scaling test.
function _prune_ends!(alive::AbstractVector{Bool}, neighbors, held, work=Ref(0))
    work[] += sum(length, neighbors; init=0)
    remaining = [alive[v] ? count(w -> alive[w], neighbors[v]) : 0 for v in eachindex(neighbors)]
    queue = [v for v in eachindex(neighbors) if alive[v] && !held[v] && remaining[v] <= 1]
    while !isempty(queue)
        v = pop!(queue)
        alive[v] || continue
        alive[v] = false
        for w in neighbors[v]
            work[] += 1
            alive[w] || continue
            remaining[w] -= 1
            !held[w] && remaining[w] <= 1 && push!(queue, w)
        end
    end
    remaining
end

# Connected components of the vertices for which `keep` holds: the component
# of each vertex (0 when left out) and the number of components.
function _components_of(neighbors, keep, work=Ref(0))
    component = zeros(Int, length(neighbors)); n = 0
    for start in eachindex(neighbors)
        keep[start] && component[start] == 0 || continue
        n += 1; component[start] = n; stack = [start]
        while !isempty(stack)
            for w in neighbors[pop!(stack)]
                work[] += 1
                keep[w] && component[w] == 0 || continue
                component[w] = n; push!(stack, w)
            end
        end
    end
    component, n
end

# Nominal voltage of a set of buses, or `nothing` and the reason. The levels
# come from `voltage_level_analysis`; two values within 5 % are one level there.
# The middle of the range stands for such an area: unlike a median or a mean, it
# does not move when a line is split at a new bus.
function _area_nominal(buses, level_of)
    level_of === nothing && return (nothing, "voltage_levels_not_supplied")
    known = Float64[level_of[b] for b in buses if haskey(level_of, b)]
    isempty(known) && return (nothing, "no_voltage_level")
    lo, hi = extrema(known)
    hi - lo > 0.05 * max(lo, 1.0) && return (nothing, "conflicting_voltage_levels")
    (lo == hi ? lo : (lo + hi) / 2, nothing)
end

"""
    _service_area_index(net; bus_voltage_map=nothing) -> NamedTuple

Index of buses, nodes and areas (see the head of this file). Buses, nodes and
areas are numbered from 1 in the order of their smallest bus id, so the
numbering does not depend on dictionary order.

- `buses`, `bus_index`: bus ids in order, and the inverse;
- `equipment`: count per kind (row, `_SERVICE_EQUIPMENT`) and bus (column);
- `neutral_earths`: number of neutral earths per bus, which are not equipment:
  shunts (`_shunt_kind`) and separate earth rods (`_earth_rods`);
- `undetermined_shunts`: number of shunts per bus whose role is undetermined;
  they count as equipment;
- `load_ids`: the loads of each bus;
- `branches`: lines and closed switches that join two declared buses, each as
  `(a, b, kind, id, length)`, with `length` in m or `NaN` when undeclared;
- `bus_neighbors`, `node_neighbors`: distinct neighbors;
- `node_of`, `node_buses`, `area_of` (per node), `area_nodes`;
- `role`: per bus, `:equipped`, or for a bus without equipment `:dead_end`,
  `:pass_through` or `:junction`;
- `branch_of`: per bus, the number of its dead-end branch, or 0;
- `area_voltage`: per area, `(nominal V or nothing, reason or nothing)`;
- `units`: per transformer `(subtype, id, sides, group)`. Units with the same
  `group` are one bank of single-phase units (`_transformer_bank_units`);
- `work`: neighbors looked at by the traversals, for the scaling test.

A bus is a dead end when repeated removal of buses without equipment that have
at most one neighbor left removes it. The other buses without equipment have
two or more remaining neighbors: `:pass_through` for two, `:junction` for more.
A ring without equipment is not a dead end by this rule, except where it is
made of parallel lines or closed switches.
"""
function _service_area_index(net::Dict{String,Any}; bus_voltage_map=nothing)
    buses = sort!(String[string(b) for b in keys(get(net, "bus", Dict()))])
    n = length(buses)
    bus_index = Dict(b => i for (i, b) in enumerate(buses))
    at(b) = b isa AbstractString ? get(bus_index, b, 0) : 0
    records(kind) = (t = get(net, kind, nothing); t isa AbstractDict ? t : Dict{String,Any}())
    roles = _index_roles(net)

    equipment = zeros(Int, length(_SERVICE_EQUIPMENT), n)
    neutral_earths = zeros(Int, n); undetermined_shunts = zeros(Int, n)
    load_ids = [String[] for _ in 1:n]
    bus_records = records("bus")
    for kind in ("load", "generator", "ibr", "voltage_source", "capacitor", "shunt")
        k = _service_kind(kind)
        for (id, d) in records(kind)
            i = d isa AbstractDict ? at(get(d, "bus", nothing)) : 0
            i == 0 && continue
            kind == "load" && push!(load_ids[i], string(id))
            what = kind == "shunt" ? _shunt_kind(d, roles, bus_records[buses[i]]) : :equipment
            if what === :neutral_earth
                neutral_earths[i] += 1
            else
                equipment[k, i] += 1
                undetermined_shunts[i] += what === :undetermined
            end
        end
    end
    foreach(sort!, load_ids)
    earthed, rods = _earth_rods(net, roles)
    for (b, k) in earthed
        at(b) == 0 || (neutral_earths[at(b)] += k)
    end

    Branch = @NamedTuple{a::Int, b::Int, kind::String, id::String, length::Float64}
    branches = Branch[]
    ds = _DisjointSets(1:n)
    linecodes = records("linecode"); code_is_zero = Dict{String,Bool}()
    for kind in ("line", "switch"), (id, br) in records(kind)
        br isa AbstractDict || continue
        kind == "switch" && _ybus_switch_is_open(id, br) && continue
        a = at(get(br, "bus_from", nothing)); b = at(get(br, "bus_to", nothing))
        (a == 0 || b == 0 || a == b) && continue
        if _bus_neutral_only_branch(br, roles, bus_records)
            k = _service_kind("neutral_branch")
            # An earth rod of its own is an earth of the other end.
            buses[b] in rods || (equipment[k, a] += 1)
            buses[a] in rods || (equipment[k, b] += 1)
            continue
        end
        len = kind == "line" ? get(br, "length", nothing) : 0.0
        push!(branches, (; a, b, kind, id=string(id),
            length = len isa Real && isfinite(len) && len >= 0 ? Float64(len) : NaN))
        (kind == "switch" || _zero_impedance_line(br, linecodes, code_is_zero)) && _ds_union!(ds, a, b)
    end
    sort!(branches; by = br -> (br.kind, br.id))

    units = @NamedTuple{subtype::String, id::String, sides::Vector{Tuple{String,Int}}, group::Int}[]
    bank_of = _transformer_bank_units(net); group_number = Dict{Any,Int}()
    xfmr = records("transformer")
    for subtype in TRANSFORMER_SUBTYPES
        sub = get(xfmr, subtype, nothing)
        sub isa AbstractDict || continue
        for id in sort!(collect(keys(sub)))
            t = sub[id]
            t isa AbstractDict || continue
            sides = [(name, at(b)) for (name, b) in _transformer_sides(subtype, t)]
            for i in unique!([i for (_, i) in sides if i != 0])
                equipment[_service_kind("transformer"), i] += 1
            end
            unit = (String(subtype), string(id))
            group = get!(() -> length(group_number) + 1, group_number, get(bank_of, unit, unit))
            push!(units, (; subtype, id=string(id), sides, group))
        end
    end

    neighbor_lists(m, pairs) = begin
        lists = [Int[] for _ in 1:m]
        for (a, b) in pairs
            a == b && continue
            push!(lists[a], b); push!(lists[b], a)
        end
        foreach(l -> unique!(sort!(l)), lists)
        lists
    end
    bus_neighbors = neighbor_lists(n, ((br.a, br.b) for br in branches))

    work = Ref(0)
    node_of = zeros(Int, n); node_buses = Vector{Int}[]
    number = Dict{Int,Int}()
    for i in 1:n
        k = get!(number, _ds_find!(ds, i)) do
            push!(node_buses, Int[]); length(node_buses)
        end
        node_of[i] = k; push!(node_buses[k], i)
    end
    node_neighbors = neighbor_lists(length(node_buses), ((node_of[br.a], node_of[br.b]) for br in branches))
    area_of, n_areas = _components_of(node_neighbors, trues(length(node_buses)), work)
    area_nodes = [Int[] for _ in 1:n_areas]
    for (k, a) in enumerate(area_of)
        push!(area_nodes[a], k)
    end

    # Ends are removed node by node, then bus by bus inside the nodes that
    # stay: the far side of a closed switch may be empty although the near
    # side is not.
    equipped = Bool[any(>(0), view(equipment, :, i)) for i in 1:n]
    node_alive = trues(length(node_buses))
    _prune_ends!(node_alive, node_neighbors, [any(i -> equipped[i], m) for m in node_buses], work)
    alive = Bool[node_alive[node_of[i]] for i in 1:n]
    remaining = _prune_ends!(alive, bus_neighbors, equipped, work)
    role = [equipped[i] ? :equipped : !alive[i] ? :dead_end :
            remaining[i] >= 3 ? :junction : :pass_through for i in 1:n]
    branch_of, n_dead = _components_of(bus_neighbors, .!alive, work)

    area_buses(a) = (buses[i] for k in area_nodes[a] for i in node_buses[k])
    area_voltage = [_area_nominal(area_buses(a), bus_voltage_map) for a in 1:n_areas]
    (; buses, bus_index, equipment, neutral_earths, undetermined_shunts, load_ids, branches, bus_neighbors, node_of, node_buses,
       node_neighbors, area_of, area_nodes, area_voltage, role, branch_of, n_dead_end_branches=n_dead, units, work)
end

# Area of a bus number, or 0 for an unknown bus.
_bus_area(ix, i) = i == 0 ? 0 : ix.area_of[ix.node_of[i]]

"""
    _service_area_nodes(ix, area) -> Vector{NamedTuple}

The nodes of one area, for checks that look at how equipment is spread over it.
Each has `node`, `buses` (ids), `neighbors` (node numbers), `equipment` (count
per kind), `load_ids`, `neutral_earths`, `position` and `service_end`.

`position` is where the node stands in the whole area, before any end is
removed: `:busbar` when a transformer winding or a voltage source is connected
there, otherwise `:end`, `:pass_through` or `:junction` for one, two or more
neighbors, and `:isolated` for none.

`service_end` marks an end that looks like a service connection: the area is a
low-voltage one (below 1 kV per conductor) that a transformer or a voltage source
is connected to, the node is an `:end`, and nothing but loads, generators, IBRs and neutral
earths is attached. It is a rule on the graph alone; line length and line code
are not used, and an area without a voltage level has no service end.
"""
function _service_area_nodes(ix, area::Int)
    kinds = _SERVICE_EQUIPMENT
    totals(members) = Dict{String,Int}(kinds[k] => sum(ix.equipment[k, i] for i in members)
                                       for k in eachindex(kinds))
    counts = [totals(ix.node_buses[k]) for k in ix.area_nodes[area]]
    volts = ix.area_voltage[area][1]
    low_voltage = volts !== nothing && _voltage_band(volts) == "LV" &&
                  any(c -> c["transformer"] > 0 || c["voltage_source"] > 0, counts)
    map(zip(ix.area_nodes[area], counts)) do (k, c)
        degree = length(ix.node_neighbors[k])
        position = c["transformer"] > 0 || c["voltage_source"] > 0 ? :busbar :
                   degree == 0 ? :isolated : degree == 1 ? :end :
                   degree == 2 ? :pass_through : :junction
        (node = k, buses = ix.buses[ix.node_buses[k]], neighbors = ix.node_neighbors[k],
         equipment = c, load_ids = sort!(String[l for i in ix.node_buses[k] for l in ix.load_ids[i]]),
         neutral_earths = sum(ix.neutral_earths[i] for i in ix.node_buses[k]),
         position = position,
         service_end = low_voltage && position === :end &&
                       all(kind -> kind in _CUSTOMER_EQUIPMENT || c[kind] == 0, kinds))
    end
end

"""
    service_area_analysis(net, findings; voltage_levels=nothing, config=_DEFAULT_CONFIG) -> Dict{String,Any}

Describe what is connected where: the buses without equipment, the dead-end
branches that serve nobody, the areas that lines and closed switches join, and
what each side of each transformer reaches.

Equipment is a load, generator, IBR, voltage source, capacitor, transformer
winding, shunt, or a branch that carries only neutral or earth conductors. A
shunt that only connects a neutral to earth is not equipment: its terminals have
the neutral or earth role (declared in `terminal_conventions`, or else named `n`
or given by the `neutral_terminal` of the bus), and it is not mainly reactive.
Where nothing says whether a terminal is the neutral, the shunt counts as
equipment and `undetermined_shunt_buses` lists the bus. Open switches do not connect. The DC network is
not traversed; a converter is equipment at its AC bus.

Pass the result of [`voltage_level_analysis`](@ref) as `voltage_levels` to give
areas and branches their nominal voltage; without it, or where that analysis
gives no single level, `nominal_v` is `nothing` and `nominal_v_reason` says why.

The result keys are listed in the reference of analysis result keys. The
pass works on radial and meshed networks with any number of sources. It raises
`I.CONN.DEAD_END_BRANCHES` when a dead-end branch has two or more buses; a
single empty end is reported by [`connectivity_analysis`](@ref).

The block `"load_placement"` says whether loads share buses while service ends
nearby have none. Its limits come from `config["provenance"]["load_placement"]`
and depend on the region there or in `provenance.region`
(see the [configuration reference](@ref config-reference)). It is `"skipped"`
without `voltage_levels`. It can raise `I.PROV.LOAD_PLACEMENT`,
`I.PROV.LOAD_SHARED_BUSES`, `I.PROV.LOAD_RESOLUTION_MIXED` and
`W.PROV.LOAD_PLACEMENT_UNASSESSED`.

The block `"service_lines"` lists the lines that look like services and compares
their phase conductors with the phases of the equipment behind them. It is also
`"skipped"` without `voltage_levels`, and can raise `I.PROV.SERVICE_PHASE_MISMATCH`.
"""
function service_area_analysis(net::Dict{String,Any}, findings::Vector{Finding};
                               voltage_levels=nothing,
                               config::AbstractDict=_DEFAULT_CONFIG)::Dict{String,Any}
    _analysis_memo_active() ||
        return _with_analysis_memo(() -> service_area_analysis(net, findings; voltage_levels, config))
    net = _with_readable_numbers(net)
    level_of = voltage_levels === nothing ? nothing : get(voltage_levels, "bus_voltage_map", nothing)
    ix = _service_area_index(net; bus_voltage_map=level_of)
    n = length(ix.buses)
    share(part, whole) = whole > 0 ? part / whole : nothing
    n_role(r) = count(==(r), ix.role)
    n_empty = n - n_role(:equipped)
    lines = [br for br in ix.branches if br.kind == "line"]
    total_length = sum(br.length for br in lines if !isnan(br.length); init=0.0)
    dead = _dead_end_branches(ix, level_of)
    dead_length = sum(b["line_length_m"] for b in dead; init=0.0)
    ids(r) = ix.buses[ix.role .== r]
    area_nodes = [_service_area_nodes(ix, a) for a in eachindex(ix.area_nodes)]
    _report_dead_end_branches!(findings, dead, n, share(dead_length, total_length),
        count(br -> isnan(br.length), lines))
    Dict{String,Any}(
        "n_buses" => n,
        "equipment_free_buses" => Dict{String,Any}(
            "n" => n_empty, "share_of_buses" => share(n_empty, n),
            "n_dead_end" => n_role(:dead_end), "n_pass_through" => n_role(:pass_through),
            "n_junction" => n_role(:junction),
            "pass_through" => ids(:pass_through), "junction" => ids(:junction)),
        "dead_end_branches" => Dict{String,Any}(
            "n_branches" => length(dead), "n_buses" => n_role(:dead_end),
            "share_of_buses" => share(n_role(:dead_end), n),
            "line_length_m" => dead_length,
            "share_of_line_length" => share(dead_length, total_length),
            "n_lines_without_length" => sum(b["n_lines_without_length"] for b in dead; init=0),
            "branches" => dead),
        "undetermined_shunt_buses" => ix.buses[ix.undetermined_shunts .> 0],
        "line_length_m" => total_length,
        "n_lines_without_length" => count(br -> isnan(br.length), lines),
        "areas" => _area_records(ix, area_nodes),
        "transformers" => _transformer_service(net, ix),
        "load_placement" => voltage_levels === nothing ?
            Dict{String,Any}("status" => "skipped", "reason" => "voltage_levels_not_supplied") :
            _load_placement(net, ix, findings; config),
        "service_lines" => voltage_levels === nothing ?
            Dict{String,Any}("status" => "skipped", "reason" => "voltage_levels_not_supplied") :
            _service_line_summary(net, ix, area_nodes, findings))
end

const _DEAD_END_WITNESSES = 10

# One Finding for the network. A branch of a single bus says no more than the
# Findings on dangling buses, so at least one longer branch is needed.
function _report_dead_end_branches!(findings, dead, n_buses, length_share, n_unmeasured)
    isempty(dead) && return
    largest = first(dead)["n_buses"]
    largest >= 2 || return
    in_branches = sum(b["n_buses"] for b in dead)
    n_earths = sum(b["n_neutral_earths"] for b in dead)
    percent(x) = "$(round(100 * x; digits=1)) %"
    push!(findings, Finding(INFO, "I.CONN.DEAD_END_BRANCHES", :connectivity, :network, nothing,
        "$in_branches of $n_buses buses ($(percent(in_branches / n_buses))" *
        (length_share === nothing ? "" : ", with $(percent(length_share)) of the line length") *
        (n_unmeasured == 0 ? "" : ", not counting $n_unmeasured line(s) of the network without a length") *
        ") lie on $(length(dead)) dead-end branch(es) without a load, generator, IBR or other " *
        "equipment. The largest has $largest buses. Check whether customers are missing there; " *
        "if not, a study can leave them out" *
        (n_earths == 0 ? "." : ", with their $n_earths neutral earth(s). `simplify_network` does not " *
            "do that where a neutral earth is connected: a shunt keeps a line end."),
        Dict{String,Any}("n_branches" => length(dead), "n_buses" => in_branches,
            "share_of_buses" => in_branches / n_buses, "share_of_line_length" => length_share,
            "line_length_m" => sum(b["line_length_m"] for b in dead),
            "n_lines_without_length" => sum(b["n_lines_without_length"] for b in dead),
            "n_lines_without_length_in_network" => n_unmeasured,
            "n_neutral_earths" => n_earths,
            "largest_branches" => [_branch_witness(b) for b in Iterators.take(dead, _DEAD_END_WITNESSES)],
            "largest_branches_limit" => _DEAD_END_WITNESSES)))
end

# A branch record with bounded bus lists; the full ones are in the result.
function _branch_witness(b)
    w = copy(b)
    for key in ("buses", "attached_to")
        w[key] = b[key][1:min(end, _DEAD_END_WITNESSES)]
    end
    w["buses_truncated"] = b["n_buses"] > _DEAD_END_WITNESSES
    w
end

# One record per dead-end branch, the largest first. A line belongs to the
# branch when either of its ends does.
function _dead_end_branches(ix, level_of)
    out = [Dict{String,Any}("buses" => String[], "n_ends" => 0, "attached_to" => String[],
               "n_lines" => 0, "line_length_m" => 0.0, "n_lines_without_length" => 0,
               "n_neutral_earths" => 0) for _ in 1:ix.n_dead_end_branches]
    for (i, d) in enumerate(ix.branch_of)
        d == 0 && continue
        push!(out[d]["buses"], ix.buses[i])
        length(ix.bus_neighbors[i]) <= 1 && (out[d]["n_ends"] += 1)
        out[d]["n_neutral_earths"] += ix.neutral_earths[i]
        for w in ix.bus_neighbors[i]
            ix.branch_of[w] == 0 && push!(out[d]["attached_to"], ix.buses[w])
        end
    end
    for br in ix.branches
        d = max(ix.branch_of[br.a], ix.branch_of[br.b])
        (d == 0 || br.kind != "line") && continue
        out[d]["n_lines"] += 1
        isnan(br.length) ? (out[d]["n_lines_without_length"] += 1) : (out[d]["line_length_m"] += br.length)
    end
    for b in out
        b["n_buses"] = length(b["buses"])
        unique!(sort!(b["attached_to"]))
        b["nominal_v"], b["nominal_v_reason"] = _area_nominal(b["buses"], level_of)
    end
    sort!(out; by = b -> (-b["n_buses"], -b["line_length_m"], b["buses"][1]))
end

_equipment_dict(ix, members) = Dict{String,Any}(
    kind => sum(ix.equipment[k, i] for i in members; init=0) for (k, kind) in enumerate(_SERVICE_EQUIPMENT))

function _area_records(ix, area_nodes)
    sides = [Dict{String,Any}[] for _ in ix.area_nodes]
    for u in ix.units, (side, i) in u.sides
        i == 0 && continue
        push!(sides[_bus_area(ix, i)], Dict{String,Any}("subtype" => u.subtype, "id" => u.id, "side" => side))
    end
    map(eachindex(ix.area_nodes)) do a
        members = [i for k in ix.area_nodes[a] for i in ix.node_buses[k]]
        nodes = area_nodes[a]
        ends = [m for m in nodes if m.service_end]
        volts, reason = ix.area_voltage[a]
        Dict{String,Any}(
            "anchor" => ix.buses[minimum(members)], "n_buses" => length(members), "n_nodes" => length(nodes),
            "nominal_v" => volts, "nominal_v_reason" => reason,
            "equipment" => _equipment_dict(ix, members),
            "n_dead_end_buses" => count(i -> ix.role[i] === :dead_end, members),
            "n_service_ends" => length(ends),
            "n_service_ends_without_customer" =>
                count(m -> all(kind -> m.equipment[kind] == 0, _CUSTOMER_EQUIPMENT), ends),
            "transformer_sides" => sides[a])
    end
end

# What each side of each transformer reaches in its own area, and what the
# transformer, or the bank it belongs to, separates from the supply
# (`_transformer_downstream`, which crosses further transformers and gives a
# reason where no side is downstream).
function _transformer_service(net, ix)
    counts = [_equipment_dict(ix, (i for k in nodes for i in ix.node_buses[k])) for nodes in ix.area_nodes]
    groups_in = [Set{Int}() for _ in ix.area_nodes]
    members = Dict{Int,Vector{String}}()
    for u in ix.units
        push!(get!(() -> String[], members, u.group), u.id)
        for (_, i) in u.sides
            i == 0 || push!(groups_in[_bus_area(ix, i)], u.group)
        end
    end
    downstream = _transformer_bank_downstream_index(net)
    map(ix.units) do u
        areas = [_bus_area(ix, i) for (_, i) in u.sides]
        down = isempty(u.sides) ? nothing : _transformer_downstream(downstream, u.subtype, u.id)
        reason = down === nothing ? "no_side_with_a_bus" : down.reason
        sides = map(zip(u.sides, areas)) do ((side, i), a)
            reaches = a == 0 ? String[] :
                String[kind for kind in ("load", "generator", "ibr", "voltage_source") if counts[a][kind] > 0]
            a != 0 && length(groups_in[a]) > 1 && push!(reaches, "transformer")
            Dict{String,Any}("side" => side, "bus" => i == 0 ? nothing : ix.buses[i],
                "area" => a == 0 ? nothing : ix.buses[ix.node_buses[ix.area_nodes[a][1]][1]],
                "reaches" => reaches, "downstream" => reason === nothing ? side in down.sides : nothing,
                "shares_area_with_other_side" => a != 0 && count(==(a), areas) > 1)
        end
        Dict{String,Any}("subtype" => u.subtype, "id" => u.id, "sides" => sides,
            "bank" => length(members[u.group]) > 1 ? sort(members[u.group]) : String[],
            "status" => reason === nothing ? "determined" : "undetermined", "reason" => reason,
            "n_customers_downstream" => reason === nothing ? down.n_customers : nothing)
    end
end
