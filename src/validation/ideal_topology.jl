# Ideal-coupling topology shared by validation and the OPF builders.
#
# An ideal element (a zero-impedance conductor, a closed switch, a perfect
# ground, a fixed voltage) states an exact relation between node voltages and
# carries a current that no impedance determines. Two things can go wrong when
# such relations are combined, and both are properties of the CASE, visible
# before any model is built:
#
#   * a LOOP of ideal conductors: one voltage relation is implied by the
#     others, and a current can circulate around the loop at no cost;
#   * CONTRADICTORY voltage references: two exact statements about the same
#     voltage difference that disagree.
#
# The functions here find both from case data alone. The OPF builders call the
# same functions and raise on what they return, so a case that validation
# passes cannot be rejected for these reasons at build time, and vice versa.

const _DC_EARTH = ("", "")   # the common node of all perfectly grounded DC terminals

# A terminal map as strings, or an empty list when the field is not a list of
# strings. These detectors run on unvalidated input: a malformed record is some
# other check's finding, and here it simply contributes no edge.
_terminal_list(x) = (x isa AbstractVector && all(t -> t isa AbstractString, x)) ?
    String[String(t) for t in x] : String[]
_bus_id(x) = x isa AbstractString ? String(x) : ""

# Whether a switch record is open. An absent state reads as closed, as in the OPF.
_open_ac_switch(sw) = get(sw, "open_switch", false) === true

# Terminal roles, or `nothing` when the case is too malformed to resolve them
# (a bad `terminal_conventions` block, a `terminal_names` that is not a list).
# Those defects are reported by the schema and conventions checks.
function _terminal_roles_or_nothing(net)
    try
        return _terminal_roles(net)
    catch err
        err isa InterruptException && rethrow()
        return nothing
    end
end

# Set of perfectly-grounded (dc_bus, terminal): declared on the dc_bus, or a
# dc_grounding with no/zero resistance.
function _dc_grounded_terminals(net::Dict{String,Any})
    g = Set{Tuple{String,String}}()
    for (b, dcbus) in get(net, "dc_bus", Dict())
        dcbus isa Dict || continue
        for t in _terminal_list(get(dcbus, "perfectly_grounded_terminals", String[]))
            push!(g, (String(b), t))
        end
    end
    for (_, gr) in get(net, "dc_grounding", Dict())
        gr isa Dict || continue
        b = get(gr, "dc_bus", nothing); t = get(gr, "terminal", nothing)
        (b isa AbstractString && t isa AbstractString) || continue
        r = get(gr, "r", nothing)
        (r === nothing || (r isa Real && iszero(r))) && push!(g, (String(b), String(t)))
    end
    g
end

# Whether a magnitude cap is a constraint the OPF builder stamps: a finite,
# nonnegative real. `nothing` and +Inf mean no cap. The builder's
# `_magnitude_limit` (OPF extension) calls this after rejecting negative and
# NaN values, so validation and the model agree on which caps exist.
_magnitude_cap_is_finite(value) =
    value isa Real && !isnan(value) && value >= 0 && !isinf(value)

const _DCEarthConnection = NamedTuple{(:kind, :owner, :node),
    Tuple{Symbol,String,Tuple{String,String}}}

"""
    _dc_earth_connections(net) -> Vector{NamedTuple}

Every connection of a DC terminal to earth that the OPF builder stamps, each as
`(kind, owner, node)` with `node = (dc_bus, terminal)`:

- `:perfect_grounding`: a terminal in `dc_bus.perfectly_grounded_terminals`,
  or a `dc_grounding` with `r` absent or zero
  (`_dc_grounded_terminals`, which also decides what the builder fixes at 0 V);
- `:resistive_grounding`: a `dc_grounding` with a nonzero `r`, whose earth
  current `U/r` the builder adds to the terminal's balance;
- `:earth_return_port`: the terminal of a one-terminal port of a converter
  (`ibr.dc_terminal_map`), `dc_load` or `dc_source` (`terminal_map`), whose
  second side the builder takes as earth.

Any kind is a path to earth, and one per group of tied terminals is what makes
its voltages to earth determined (`_dc_reference_groups`, which counts only
the groundings among them as unconditional anchors). The list is in
a fixed order: by kind, then by owner.
"""
function _dc_earth_connections(net::Dict{String,Any})
    out = _DCEarthConnection[]
    for key in sort!(collect(_dc_grounded_terminals(net)))
        push!(out, (kind=:perfect_grounding, owner="$(key[1]).$(key[2])", node=key))
    end
    groundings = get(net, "dc_grounding", Dict())
    for id in sort!(collect(String.(keys(groundings))))
        gr = groundings[id]; gr isa AbstractDict || continue
        b = get(gr, "dc_bus", nothing); t = get(gr, "terminal", nothing)
        r = get(gr, "r", nothing)
        (b isa AbstractString && t isa AbstractString && r isa Real && !iszero(r)) || continue
        push!(out, (kind=:resistive_grounding, owner=id, node=(String(b), String(t))))
    end
    for (family, field) in (("ibr", "dc_terminal_map"), ("dc_load", "terminal_map"),
                            ("dc_source", "terminal_map"))
        objects = get(net, family, Dict())
        for id in sort!(collect(String.(keys(objects))))
            obj = objects[id]; obj isa AbstractDict || continue
            b = get(obj, "dc_bus", nothing); b isa AbstractString || continue
            tm = _terminal_list(get(obj, field, String[]))
            length(tm) == 1 || continue
            push!(out, (kind=:earth_return_port, owner="$family '$id'",
                        node=(String(b), tm[1])))
        end
    end
    out
end

"""
    _dc_networks(net) -> Vector{Vector{String}}

The connected DC networks: `dc_bus` ids joined by `dc_branch`es, each sorted,
and the list sorted by first member. A branch end that names no `dc_bus` joins
nothing.
"""
function _dc_networks(net::Dict{String,Any})
    buses = Set(String.(keys(get(net, "dc_bus", Dict()))))
    ds = _DisjointSets(collect(buses))
    for (_, br) in get(net, "dc_branch", Dict())
        br isa AbstractDict || continue
        a = _bus_id(get(br, "dc_bus_from", "")); c = _bus_id(get(br, "dc_bus_to", ""))
        (a in buses && c in buses) && _ds_union!(ds, a, c)
    end
    groups = Dict{String,Vector{String}}()
    for b in buses
        push!(get!(groups, _ds_find!(ds, b), String[]), b)
    end
    sort!([sort!(g) for g in values(groups)]; by=first)
end

# Every DC device port as (owner, family, object, dc_bus, terminals).
function _dc_device_ports(net)
    out = Tuple{String,String,Any,String,Vector{String}}[]
    for (family, field) in (("ibr", "dc_terminal_map"), ("dc_load", "terminal_map"),
                            ("dc_source", "terminal_map"))
        objects = get(net, family, Dict())
        for id in sort!(collect(String.(keys(objects))))
            obj = objects[id]; obj isa AbstractDict || continue
            b = _bus_id(get(obj, "dc_bus", "")); isempty(b) && continue
            tm = _terminal_list(get(obj, field, String[]))
            isempty(tm) || push!(out, ("$family '$id'", family, obj, b, tm))
        end
    end
    out
end

_dc_all_zero(x) = x isa AbstractVector && !isempty(x) &&
    all(v -> v isa Real && v == 0, x)

# How a device port relates its voltage to the rest of the network, for the
# reference check: `:fixes` (a V converter: it states its port voltage whatever
# its current), `:zero` (a constant-power port at zero power by data: U·I = 0,
# which relates its voltage only if a current is forced through it), or
# `:depends` (everything else: a constant-power port, or a droop converter,
# whose law has flat sections in its dead band and at its power limits).
function _dc_port_voltage_role(family, obj)
    if family == "ibr"
        mode = get(obj, "dc_control", "P")
        mode == "V" && return :fixes
        mode == "droop" && return :depends
        return _dc_all_zero(get(obj, "p_min", nothing)) &&
               _dc_all_zero(get(obj, "p_max", nothing)) ? :zero : :depends
    elseif family == "dc_load"
        p = get(obj, "p", nothing)
        return p isa Real && p == 0 ? :zero : :depends
    else   # dc_source: bounded by p_min/p_max, else fixed at p
        lo = get(obj, "p_min", nothing); hi = get(obj, "p_max", nothing)
        if lo !== nothing || hi !== nothing
            return lo isa Real && hi isa Real && lo == 0 && hi == 0 ? :zero : :depends
        end
        p = get(obj, "p", nothing)
        return p isa Real && p == 0 ? :zero : :depends
    end
end

# The two ends of a device port as a current-path edge: its terminals, or its
# terminal and earth for a one-terminal port.
_dc_port_edge(nodes) = length(nodes) == 1 ? (nodes[1], _DC_EARTH) : (nodes[1], nodes[2])

"""
    _dc_bridges(n, edges) -> BitVector

Which of `edges` (pairs of node indices in `1:n`, parallel edges and self-loops
allowed) are bridges: removing one disconnects its two ends. Tarjan's
low-link method, iterative, one pass over the graph.
"""
function _dc_bridges(n::Int, edges::Vector{Tuple{Int,Int}})
    adj = [Tuple{Int,Int}[] for _ in 1:n]          # (neighbor, edge id)
    for (id, (u, v)) in enumerate(edges)
        push!(adj[u], (v, id)); u == v || push!(adj[v], (u, id))
    end
    disc = zeros(Int, n); low = zeros(Int, n); clock = 0
    bridge = falses(length(edges))
    stack = Tuple{Int,Int,Int}[]                    # (node, parent edge, next index)
    for root in 1:n
        disc[root] == 0 || continue
        clock += 1; disc[root] = low[root] = clock
        push!(stack, (root, 0, 1))
        while !isempty(stack)
            u, parent, i = stack[end]
            if i <= length(adj[u])
                stack[end] = (u, parent, i + 1)
                v, id = adj[u][i]
                id == parent && continue            # the tree edge itself, not a parallel one
                if disc[v] == 0
                    clock += 1; disc[v] = low[v] = clock
                    push!(stack, (v, id, 1))
                else
                    low[u] = min(low[u], disc[v])
                end
            else
                pop!(stack)
                isempty(stack) && continue
                p = stack[end][1]
                low[p] = min(low[p], low[u])
                low[u] > disc[p] && (bridge[parent] = true)
            end
        end
    end
    bridge
end

"""
    _dc_zero_current_ports(net) -> Set{String}

Device ports whose current Kirchhoff's current law forces to zero: no other
current path joins their two ends, earth counting as one node joined to
grounded terminals and to one-terminal ports. These are the ports that are
bridges in the network of current paths (conductors, groundings, device
ports; parallel ports are parallel edges). One pass (`_dc_bridges`). A port on
an unknown terminal is in the set.
"""
function _dc_zero_current_ports(net::Dict{String,Any})
    index = Dict{Tuple{String,String},Int}(_DC_EARTH => 1)
    for x in _dc_known_terminals(net)
        index[x] = length(index) + 1
    end
    edges = Tuple{Int,Int}[]
    add!(x, y) = (haskey(index, x) && haskey(index, y)) ?
        (push!(edges, (index[x], index[y])); length(edges)) : 0
    for (_, br) in get(net, "dc_branch", Dict())
        br isa AbstractDict || continue
        for (_, x, y, _) in _dc_branch_conductors(br)
            add!(x, y)
        end
    end
    for c in _dc_earth_connections(net)
        c.kind in (:perfect_grounding, :resistive_grounding) && add!(c.node, _DC_EARTH)
    end
    port_edge = Dict{String,Int}()
    for (owner, _, _, b, tm) in _dc_device_ports(net)
        port_edge[owner] = add!(_dc_port_edge([(b, t) for t in tm])...)
    end
    bridge = _dc_bridges(length(index), edges)
    Set(o for (o, e) in port_edge if e == 0 || bridge[e])
end

"""
    _dc_current_forced_zero(net, owner) -> Bool

Whether KCL forces the current of device port `owner` to zero
(`_dc_zero_current_ports`).
"""
_dc_current_forced_zero(net::Dict{String,Any}, owner::String) =
    owner in _dc_zero_current_ports(net)


"""
    _dc_current_groups(net) -> Vector{Vector{(dc_bus, terminal)}}

DC terminals grouped by current paths: `dc_branch` conductors and device
ports across their terminals. Earth is not a member, so two groups that both
touch earth stay two groups. Used to count the earth connections of one
group (`I.DOM.DC_MULTIPOINT_GROUNDING`): earth is a current path between two
earth connections only if the network joins them. Groups with no conductor
or port are omitted; groups and the list are sorted.
"""
function _dc_current_groups(net::Dict{String,Any})
    known = _dc_known_terminals(net)
    ds = _DisjointSets{Tuple{String,String}}()
    link!(x, y) = (x in known && y in known) && _ds_union!(ds, x, y)
    for (_, br) in get(net, "dc_branch", Dict())
        br isa AbstractDict || continue
        for (_, x, y, _) in _dc_branch_conductors(br)
            link!(x, y)
        end
    end
    for (_, _, _, b, tm) in _dc_device_ports(net)
        nodes = [(b, t) for t in tm if (b, t) in known]
        foreach(x -> _ds_find!(ds, x), nodes)
        for k in 2:length(nodes)
            link!(nodes[1], nodes[k])
        end
    end
    groups = Dict{Tuple{String,String},Vector{Tuple{String,String}}}()
    for x in collect(_ds_nodes(ds))
        push!(get!(groups, _ds_find!(ds, x), Tuple{String,String}[]), x)
    end
    sort!([sort!(g) for g in values(groups)]; by=first)
end

const _DCReferenceGroup = NamedTuple{(:terminals, :status, :depends_on),
    Tuple{Vector{Tuple{String,String}},Symbol,Vector{String}}}

"""
    _dc_reference_groups(net) -> Vector{NamedTuple}

Whether each group of DC terminals has its voltages to earth determined, as
`(terminals, status, depends_on)`. The rule is strict: a group floats only
where topology alone proves it, and every case that depends on the operating
point is indeterminate.

Terminals are grouped by the relations that tie their voltages whatever the
currents: `dc_branch` conductors (Ohm's law), exact voltage-pair bounds, and
two-terminal ports of `V` converters. `status` is

- `:anchored`: the group holds an unconditional anchor, a voltage to earth that
  holds at any current: a grounding (perfect or resistive,
  `_dc_grounded_terminals` and `dc_grounding` with `r` nonzero), a terminal fixed by
  equal `v_dc_min` and `v_dc_max` (`_dc_fixed_terminals`), or a one-terminal
  port of a `V` converter;
- `:indeterminate`: no unconditional anchor, but a device whose voltage
  relation could constrain the group at some operating point, on a one-terminal
  port (to earth) or on a two-terminal port to a group that may be anchored.
  These are constant-power ports (U·I = P fixes U only while a current flows;
  at P = 0 it also allows U = 0 with a current) and droop converters (whose law
  is flat in its dead band and at its power limits). A terminal with a finite
  `v_dc_min` or `v_dc_max` also counts: the bounds confine the common mode and,
  with a fixed difference, can fix it (790 ≤ V_p ≤ 800, 0 ≤ V_m ≤ 10 and
  V_p − V_m = 800 force V_p = 800 and V_m = 0), which only an interval
  computation would decide. So does a `dc_branch.p_max`, stamped on the first
  conductor's from-end voltage to earth. `depends_on` names them;
- `:floating`: neither. Every equation of the group contains only differences
  of its own voltages, so adding a constant to all of them changes nothing.

A port at zero power by data whose current Kirchhoff's current law forces to
zero (`_dc_current_forced_zero`: no other current path joins its ends) relates
nothing. Groups without an anchor that a conditional relation joins are
returned as one entry. Only groups touched by a conductor or a device port are
returned; groups and the list are sorted.
"""
function _dc_reference_groups(net::Dict{String,Any})
    known = _dc_known_terminals(net)
    sure = _DisjointSets{Tuple{String,String}}()       # relations that always hold
    link!(ds, x, y) = (x in known && y in known) && _ds_union!(ds, x, y)
    touched = Set{Tuple{String,String}}()
    for (_, br) in get(net, "dc_branch", Dict())
        br isa AbstractDict || continue
        for (_, x, y, _) in _dc_branch_conductors(br)
            link!(sure, x, y)
            (x in known && y in known) && push!(touched, x, y)
        end
    end
    for ref in _dc_exact_pair_references(net)
        link!(sure, ref.from, ref.to)
    end
    anchors = Set{Tuple{String,String}}(keys(_dc_fixed_terminals(net)))
    for c in _dc_earth_connections(net)
        c.kind in (:perfect_grounding, :resistive_grounding) && push!(anchors, c.node)
    end
    maybe_anchor = Dict{Tuple{String,String},Vector{String}}()   # node => owners
    # Finite voltage bounds confine the common mode without fixing it: a group
    # with a bounded terminal is not proved floating.
    for (b, dcbus) in get(net, "dc_bus", Dict())
        dcbus isa AbstractDict || continue
        lo = get(dcbus, "v_dc_min", nothing); hi = get(dcbus, "v_dc_max", nothing)
        finite(v, k) = v isa AbstractVector && k <= length(v) && v[k] isa Real && isfinite(v[k])
        for (k, t) in enumerate(_terminal_list(get(dcbus, "terminal_names", String[])))
            (finite(lo, k) || finite(hi, k)) &&
                push!(get!(maybe_anchor, (String(b), t), String[]), "dc_bus '$b' voltage bounds")
        end
    end
    # A dc_branch power limit is stamped on the first conductor's from-end
    # voltage to earth times its current (|v_from,1 · i_1| <= p_max, issue
    # #522), so a binding limit can fix the common mode, in a model that
    # enforces it: the OPF, not solve_pf, which strips branch limits. An
    # infinite limit is not stamped and relates nothing.
    for (id, br) in get(net, "dc_branch", Dict())
        br isa AbstractDict || continue
        _magnitude_cap_is_finite(get(br, "p_max", nothing)) || continue
        conductors = _dc_branch_conductors(br)
        isempty(conductors) && continue
        push!(get!(maybe_anchor, conductors[1][2], String[]), "dc_branch '$id' p_max")
    end
    zero_current = _dc_zero_current_ports(net)
    maybe_links = Tuple{Tuple{String,String},Tuple{String,String},String}[]
    for (owner, family, obj, b, tm) in _dc_device_ports(net)
        nodes = [(b, t) for t in tm]
        all(in(known), nodes) || continue
        union!(touched, nodes)
        role = _dc_port_voltage_role(family, obj)
        # U·I = 0 relates nothing when KCL forces I = 0; otherwise it allows
        # U = 0 with a current, which depends on the operating point.
        role == :zero && (owner in zero_current ? continue : (role = :depends))
        if length(nodes) == 1
            role == :fixes ? push!(anchors, nodes[1]) :
                push!(get!(maybe_anchor, nodes[1], String[]), owner)
        else
            for k in 2:length(nodes)
                role == :fixes ? link!(sure, nodes[1], nodes[k]) :
                    push!(maybe_links, (nodes[1], nodes[k], owner))
            end
        end
    end
    foreach(x -> _ds_find!(sure, x), touched)
    groups = Dict{Tuple{String,String},Vector{Tuple{String,String}}}()
    for x in touched
        push!(get!(groups, _ds_find!(sure, x), Tuple{String,String}[]), x)
    end
    # Groups that could be anchored once the operating-point-dependent relations
    # are allowed: join over the conditional links, and mark a joined group
    # reachable when it holds an anchor or a conditional anchor.
    maybe = _DisjointSets{Tuple{String,String}}()
    for x in touched
        _ds_union!(maybe, x, _ds_find!(sure, x))
    end
    for (x, y, _) in maybe_links
        _ds_union!(maybe, x, y)
    end
    reach = Set(_ds_find!(maybe, x) for x in touched
                if x in anchors || haskey(maybe_anchor, x))
    out = _DCReferenceGroup[]
    # Non-anchored groups that share a conditional link are reported together.
    pending = Dict{Tuple{String,String},Vector{Tuple{String,String}}}()
    for g in values(groups)
        if any(in(anchors), g)
            push!(out, (terminals=sort!(g), status=:anchored, depends_on=String[]))
        else
            append!(get!(pending, _ds_find!(maybe, g[1]), Tuple{String,String}[]), g)
        end
    end
    owners_of = Dict{Tuple{String,String},Vector{String}}()
    for (x, owns) in maybe_anchor
        x in touched || continue
        append!(get!(owners_of, _ds_find!(maybe, x), String[]), owns)
    end
    # Only links between groups of tied terminals can carry a reference.
    for (x, y, owner) in maybe_links
        _ds_find!(sure, x) != _ds_find!(sure, y) &&
            push!(get!(owners_of, _ds_find!(maybe, x), String[]), owner)
    end
    for (root, g) in pending
        sort!(g)
        if root in reach
            push!(out, (terminals=g, status=:indeterminate,
                        depends_on=sort!(unique(get(owners_of, root, String[])))))
        else
            push!(out, (terminals=g, status=:floating, depends_on=String[]))
        end
    end
    sort!(out; by=g -> first(g.terminals))
end

"""
    _dc_voltage_master_loops(net; free = (id, inv) -> true) -> Vector{NamedTuple}

`dc_control = "V"` converters whose port current the DC network does not
determine, each as `(ibr, from, to, parallel)` with the two DC nodes of its
port. `parallel` is true when an earlier master spans the same two nodes.

A voltage master fixes a voltage difference and takes whatever current the
network asks of it, like a perfect grounding. Its current, and with it its
active power, is fixed by Kirchhoff's current law as long as the masters form
a forest over the DC nodes, where terminals joined by an ideal conductor are
one node and every perfectly grounded terminal is earth (`_dc_node_classes`).
A master that closes a cycle leaves a current open. Masters in parallel on
one pair of nodes (a second master on the same port, a master at the far end
of an ideal tie, or a one-terminal master beside a master across a perfectly
grounded return) have a determined net current and an open split between
them. A ring of masters through different nodes carries an undetermined
circulating current. Masters whose active power is fixed by other means can be
excluded with `free`.

Converters are visited in sorted order; the master named is the one that
closes the cycle in that order. Whether the references agree is a separate
question (`_dc_reference_conflicts`).
"""
function _dc_voltage_master_loops(net::Dict{String,Any}; free = (id, inv) -> true)
    loops = NamedTuple{(:ibr, :from, :to, :parallel),
        Tuple{String,Tuple{String,String},Tuple{String,String},Bool}}[]
    haskey(net, "dc_bus") || return loops
    spans = Set{Set{Tuple{String,String}}}()
    classes = _dc_node_classes(net)
    known = _dc_known_terminals(net)
    forest = _DisjointSets{Tuple{String,String}}()
    ibrs = get(net, "ibr", Dict())
    for id in sort!(collect(String.(keys(ibrs))))
        inv = ibrs[id]
        (inv isa AbstractDict && haskey(inv, "dc_bus") &&
         get(inv, "dc_control", "P") == "V" && free(id, inv)) || continue
        b = _bus_id(inv["dc_bus"]); tm = _terminal_list(get(inv, "dc_terminal_map", String[]))
        (isempty(tm) || !all(t -> (b, t) in known, tm)) && continue
        a = (b, tm[1]); c = length(tm) >= 2 ? (b, tm[2]) : _DC_EARTH
        ka = classes(a...); kc = c == _DC_EARTH ? _DC_EARTH : classes(c...)
        span = Set([ka, kc])
        _ds_union!(forest, ka, kc) ||
            push!(loops, (ibr=id, from=a, to=c, parallel=span in spans))
        push!(spans, span)
    end
    loops
end

"""
    _dc_fixed_terminals(net) -> Dict{(dc_bus, terminal), Float64}

Every DC terminal whose voltage the case fixes exactly, with that voltage: a
perfectly grounded terminal (0), or a terminal whose `v_dc_min` equals its
`v_dc_max`. These are the terminals the OPF fixes rather than bounds.
"""
function _dc_fixed_terminals(net::Dict{String,Any})
    fixed = Dict{Tuple{String,String},Float64}()
    grounded = _dc_grounded_terminals(net)
    for (b, dcbus) in get(net, "dc_bus", Dict())
        dcbus isa Dict || continue
        terms = _terminal_list(get(dcbus, "terminal_names", String[]))
        vmin = get(dcbus, "v_dc_min", Float64[]); vmax = get(dcbus, "v_dc_max", Float64[])
        (vmin isa AbstractVector && vmax isa AbstractVector) || (vmin = Float64[]; vmax = Float64[])
        for (k, t) in enumerate(terms)
            key = (String(b), t)
            if key in grounded
                fixed[key] = 0.0
            elseif k <= length(vmin) && k <= length(vmax) && vmin[k] isa Real &&
                   vmax[k] isa Real && vmin[k] == vmax[k]
                fixed[key] = Float64(vmin[k])
            end
        end
    end
    fixed
end

# Conductors of a dc_branch as (k, from-node, to-node, ideal::Bool); `ideal`
# means conductor k is given a resistance of exactly zero. A missing entry is not
# ideal: the builder refuses it.
function _dc_branch_conductors(br)
    bf = _bus_id(get(br, "dc_bus_from", "")); bt = _bus_id(get(br, "dc_bus_to", ""))
    tmf = _terminal_list(get(br, "terminal_map_from", String[]))
    tmt = _terminal_list(get(br, "terminal_map_to", String[]))
    rv = get(br, "r", Float64[])
    rv isa Real && (rv = [rv])
    rv isa AbstractVector || (rv = Float64[])
    [(k, (bf, tmf[k]), (bt, tmt[k]),
      k <= length(rv) && rv[k] isa Real && iszero(rv[k]))
     for k in 1:min(length(tmf), length(tmt))]
end

function _dc_known_terminals(net)
    Set((String(b), t) for (b, dcbus) in get(net, "dc_bus", Dict())
        if dcbus isa Dict for t in _terminal_list(get(dcbus, "terminal_names", String[])))
end

"""
    _dc_node_classes(net) -> (bus, terminal) -> representative

Electrical equivalence of DC terminals under IDEAL connections: terminals
joined by a zero-resistance `dc_branch` conductor are one node, and every
perfectly grounded terminal is the earth node `_DC_EARTH`. Used wherever "the
same DC port" must mean the same pair of nodes rather than the same record.
"""
function _dc_node_classes(net)
    classes = _DisjointSets{Tuple{String,String}}()
    find(x) = _ds_find!(classes, x)
    # Earth, when present in a class, is always its representative.
    unite!(a, b) = (find(b) == _DC_EARTH ? _ds_union!(classes, a, b) : _ds_union!(classes, b, a); nothing)
    net isa Dict{String,Any} || return (bus, terminal) -> (String(bus), String(terminal))
    for key in _dc_grounded_terminals(net)
        unite!(_DC_EARTH, (String(key[1]), String(key[2])))
    end
    for (_, br) in get(net, "dc_branch", Dict())
        br isa AbstractDict || continue
        for (_, a, b, ideal) in _dc_branch_conductors(br)
            ideal && unite!(a, b)
        end
    end
    return (bus, terminal) -> find((String(bus), String(terminal)))
end

"""
    _dc_ideal_loops(net) -> Vector{NamedTuple}

Ideal (zero-resistance) `dc_branch` conductors whose CURRENT the network does
not determine, each as `(branch, conductor, from, to)`.

An ideal conductor carries a current that no resistance sets; only Kirchhoff's
current law can fix it. KCL fixes the currents of a set of ideal conductors
exactly when they form a forest over the DC nodes, where every **perfectly
grounded** terminal is one and the same node (earth): a ground supplies
whatever current is asked of it, so KCL says nothing there. A cycle — three
ideal conductors in a triangle, two in parallel, or a single ideal conductor
between two perfect grounds, which closes its loop through the earth — leaves a
circulating current free.

This is a statement about currents only. Whether a conductor's *voltage*
relation is new information, implied, or contradictory is a separate question,
answered by the reference graph (`_dc_reference_conflicts`): a terminal fixed
by equal voltage bounds, for instance, has a known voltage but no free
injection, so it is an ordinary node here.

Branches are visited in sorted order; the conductor named is the one that
closes the loop in that order.
"""
function _dc_ideal_loops(net::Dict{String,Any})
    loops = NamedTuple{(:branch, :conductor, :from, :to),
                       Tuple{String,Int,Tuple{String,String},Tuple{String,String}}}[]
    grounded = _dc_grounded_terminals(net)
    known = _dc_known_terminals(net)
    nodes = _DisjointSets{Tuple{String,String}}()
    branches = get(net, "dc_branch", Dict())
    for id in sort!(collect(String.(keys(branches))))
        br = branches[id]; br isa AbstractDict || continue
        for (k, a, b, ideal) in _dc_branch_conductors(br)
            (ideal && a in known && b in known) || continue
            _ds_union!(nodes, a in grounded ? _DC_EARTH : a, b in grounded ? _DC_EARTH : b) ||
                push!(loops, (branch=id, conductor=k, from=a, to=b))
        end
    end
    loops
end

"""
    _DCReferenceGraph

Voltage references between DC nodes as a union-find with potentials: every
node carries its voltage relative to the representative of its component.
Adding V(a) − V(b) = U either joins two components (an independent reference)
or closes a cycle, in which case it must agree with what the component already
implies.
"""
struct _DCReferenceGraph
    parent::Dict{Tuple{String,String},Tuple{String,String}}
    offset::Dict{Tuple{String,String},Float64}   # V(node) − V(parent)
    _DCReferenceGraph() = new(Dict{Tuple{String,String},Tuple{String,String}}(),
                              Dict{Tuple{String,String},Float64}())
end

# Representative of `x` and V(x) − V(representative), with path compression.
function _dc_reference_find!(g::_DCReferenceGraph, x)
    haskey(g.parent, x) || (g.parent[x] = x; g.offset[x] = 0.0)
    g.parent[x] == x && return (x, 0.0)
    root, above = _dc_reference_find!(g, g.parent[x])
    g.offset[x] += above
    g.parent[x] = root
    return (root, g.offset[x])
end

"""
    _dc_reference_record!(graph, a, b, U) -> (status, implied)

Record the reference V(a) − V(b) = U. `status` is `:independent` when the
reference adds information (its row belongs in the model), `:implied` when the
references already recorded give the same difference, and `:conflict` when
they give a different one. `implied` is that existing difference, or `nothing`.
A conflicting reference is not recorded.
"""
function _dc_reference_record!(g::_DCReferenceGraph, a, b, U::Real)
    ra, va = _dc_reference_find!(g, a)      # V(a) − V(ra)
    rb, vb = _dc_reference_find!(g, b)      # V(b) − V(rb)
    if ra == rb
        implied = va - vb
        consistent = isapprox(implied, U; atol=1e-9 * max(1.0, abs(implied), abs(U)))
        return (consistent ? :implied : :conflict, implied)
    end
    # V(ra) − V(rb) = U − va + vb
    g.parent[ra] = rb
    g.offset[ra] = U - va + vb
    return (:independent, nothing)
end

# Default pole-to-return nominal DC voltage of a port from the dc_bus `v_dc_nom`.
function _dc_v_nom_port(net, b, tm)
    dcb = get(get(net, "dc_bus", Dict()), b, nothing)
    dcb isa Dict || return nothing
    raw = get(dcb, "v_dc_nom", Float64[])
    (raw isa AbstractVector && all(x -> x isa Real, raw)) || return nothing
    nom = Float64.(raw)
    terms = _terminal_list(get(dcb, "terminal_names", String[]))
    idx(t) = findfirst(==(t), terms)
    if length(tm) >= 2
        i, j = idx(tm[1]), idx(tm[2])
        (i !== nothing && j !== nothing && i <= length(nom) && j <= length(nom)) || return nothing
        return nom[i] - nom[j]
    elseif length(tm) == 1
        i = idx(tm[1])
        return (i !== nothing && i <= length(nom)) ? nom[i] : nothing
    end
    nothing
end

# The return terminal of a dc_bus: its METALLIC_RETURN pole, else a terminal
# named "m" or "n".
function _dc_return_terminal(dcbus::AbstractDict)
    pole = get(dcbus, "pole", nothing)
    if pole isa AbstractDict
        for (t, role) in pole
            role == "METALLIC_RETURN" && return String(t)
        end
    end
    for t in _terminal_list(get(dcbus, "terminal_names", String[]))
        lowercase(t) in ("m", "n") && return t
    end
    nothing
end

"""
    _dc_exact_pair_references(net) -> Vector{NamedTuple}

Voltage-pair bounds that are EXACT (`vdc_ln_min == vdc_ln_max`, or
`vdc_ll_min == vdc_ll_max`), as the references they amount to:
`(owner, from, to, value)` with `value = V(from) − V(to)`. An exact band is a
statement of the difference itself, on the same footing as a fixed terminal or
a voltage master. Orientation follows the pole roles, as in the OPF.
"""
function _dc_exact_pair_references(net::Dict{String,Any})
    refs = NamedTuple{(:owner, :from, :to, :value),
        Tuple{String,Tuple{String,String},Tuple{String,String},Float64}}[]
    buses = get(net, "dc_bus", Dict())
    for b in sort!(collect(String.(keys(buses))))
        dcbus = buses[b]; dcbus isa AbstractDict || continue
        pole = get(dcbus, "pole", nothing)
        role(t) = pole isa AbstractDict ? get(pole, t, "") : ""
        terms = _terminal_list(get(dcbus, "terminal_names", String[]))
        ret = _dc_return_terminal(dcbus)
        lo = get(dcbus, "vdc_ln_min", nothing); hi = get(dcbus, "vdc_ln_max", nothing)
        if lo isa Real && hi isa Real && lo == hi && ret !== nothing
            for t in terms
                t == ret && continue
                sign = role(t) == "POSITIVE" ? 1.0 : role(t) == "NEGATIVE" ? -1.0 : 0.0
                sign == 0.0 && continue
                push!(refs, (owner="dc_bus '$b' vdc_ln bound on '$t'",
                             from=(b, t), to=(b, ret), value=sign * Float64(lo)))
            end
        end
        lo = get(dcbus, "vdc_ll_min", nothing); hi = get(dcbus, "vdc_ll_max", nothing)
        if lo isa Real && hi isa Real && lo == hi
            pos = [t for t in terms if role(t) == "POSITIVE"]
            neg = [t for t in terms if role(t) == "NEGATIVE"]
            (isempty(pos) || isempty(neg)) && continue
            push!(refs, (owner="dc_bus '$b' vdc_ll bound",
                         from=(b, pos[1]), to=(b, neg[1]), value=Float64(lo)))
        end
    end
    refs
end

"""
    _dc_seed_references!(graph, net) -> Vector

Record in `graph` every exact DC voltage the case states without a converter:
each fixed terminal against earth, each ideal conductor as "its two ends are at
one voltage", and each exact voltage-pair bound. Returns the conflicts met, as `_dc_reference_conflicts`
describes them. The OPF seeds its own reference graph with the same call.
"""
function _dc_seed_references!(graph::_DCReferenceGraph, net::Dict{String,Any})
    Conflict = NamedTuple{(:kind, :owner, :from, :to, :stated, :implied),
        Tuple{Symbol,String,Tuple{String,String},Tuple{String,String},Float64,Float64}}
    conflicts = Conflict[]
    fixed = _dc_fixed_terminals(net)
    for key in sort!(collect(keys(fixed)))
        status, implied = _dc_reference_record!(graph, key, _DC_EARTH, fixed[key])
        status == :conflict && push!(conflicts, (kind=:fixed_terminals,
            owner="$(key[1]).$(key[2])", from=key, to=_DC_EARTH,
            stated=fixed[key], implied=Float64(implied)))
    end
    known = _dc_known_terminals(net)
    branches = get(net, "dc_branch", Dict())
    for id in sort!(collect(String.(keys(branches))))
        br = branches[id]; br isa AbstractDict || continue
        for (k, a, b, ideal) in _dc_branch_conductors(br)
            (ideal && a in known && b in known) || continue
            status, implied = _dc_reference_record!(graph, a, b, 0.0)
            status == :conflict && push!(conflicts, (kind=:ideal_conductor,
                owner="$id.$k", from=a, to=b, stated=0.0, implied=Float64(implied)))
        end
    end
    for ref in _dc_exact_pair_references(net)
        (ref.from in known && ref.to in known) || continue
        status, implied = _dc_reference_record!(graph, ref.from, ref.to, ref.value)
        status == :conflict && push!(conflicts, (kind=:exact_pair_bound,
            owner=ref.owner, from=ref.from, to=ref.to, stated=ref.value,
            implied=Float64(implied)))
    end
    conflicts
end

"""
    _dc_reference_conflicts(net) -> Vector{NamedTuple}

Exact DC voltage statements in the case that contradict each other, each as
`(kind, owner, from, to, stated, implied)`:

- `:fixed_terminals` — a terminal fixed at a voltage the references before it
  already put elsewhere;
- `:ideal_conductor` — a zero-resistance conductor (which states that its two
  ends are at one voltage) between terminals the other references hold at
  different voltages, for example 800 V and 700 V fixed by voltage bounds;
- `:exact_pair_bound` — a `vdc_ln` or `vdc_ll` bound with equal minimum and
  maximum states a difference the other references put elsewhere;
- `:voltage_master` — a `dc_control = "V"` converter sets a port voltage that
  the fixed terminals, the ideal conductors and the masters before it (in
  sorted order) already fix at a different value.

The references are the ones the OPF builds, in the same order: fixed
terminals, ideal conductors, voltage masters.
"""
function _dc_reference_conflicts(net::Dict{String,Any})
    haskey(net, "dc_bus") || return _dc_seed_references!(_DCReferenceGraph(), Dict{String,Any}())
    graph = _DCReferenceGraph()
    conflicts = _dc_seed_references!(graph, net)
    ibrs = get(net, "ibr", Dict())
    known = _dc_known_terminals(net)
    for id in sort!(collect(String.(keys(ibrs))))
        inv = ibrs[id]
        (inv isa Dict && haskey(inv, "dc_bus") &&
         get(inv, "dc_control", "P") == "V") || continue
        b = _bus_id(inv["dc_bus"]); tm = _terminal_list(get(inv, "dc_terminal_map", String[]))
        (isempty(tm) || !all(t -> (b, t) in known, tm)) && continue
        v_set = let s = get(inv, "dc_v_set", nothing)
            s isa Real ? Float64(s) : _dc_v_nom_port(net, b, tm)
        end
        v_set === nothing && continue
        a = (b, tm[1])
        c = length(tm) >= 2 ? (b, tm[2]) : _DC_EARTH
        status, implied = _dc_reference_record!(graph, a, c, v_set)
        status == :conflict && push!(conflicts, (kind=:voltage_master, owner=id,
            from=a, to=c, stated=Float64(v_set), implied=Float64(implied)))
    end
    conflicts
end

# An ideal conductor of a line or closed switch between two nodes.
const _IdealConductor = @NamedTuple{element::String, id::String, conductor::Int, from::Int32, to::Int32}

"""
    _IdealNetwork(net)

The ideal conductors of the AC network and the terminals held at a fixed voltage,
with nodes as the numbers of `_Numbers`:

- `conductors`: closed switch conductors, and line conductors whose whole impedance
  row is exactly zero (no self and no mutual impedance). Lines come first, then
  switches, each in sorted order.
- `earthed`: terminals held at earth potential by a perfect ground, which are the
  declared `perfectly_grounded_terminals`, the neutral of every voltage-source bus
  (which the OPF grounds), and a transformer neutral with an explicit zero grounding
  impedance.
- `references`: `earthed`, and the terminals a voltage source fixes. Each can supply
  any current: it has a free injection in the model (an earth current, or the source's
  slack current), so Kirchhoff's current law places no condition there. For the
  purpose of deciding whether ideal-conductor currents are determined they are all one
  node.
"""
struct _IdealNetwork
    x::_Numbers
    conductors::Vector{_IdealConductor}
    earthed::Set{Int32}
    references::Set{Int32}
end

function _IdealNetwork(net::Dict{String,Any})
    x = _Numbers(_topology_tables(net))
    ideal = _IdealNetwork(x, _IdealConductor[], Set{Int32}(), Set{Int32}())
    _collect_held_terminals!(ideal, net)
    _collect_ideal_lines!(ideal, net)
    _collect_ideal_switches!(ideal, net)
    return ideal
end

# Terminal roles, resolved also where a malformed `terminal_names` leaves the indexing
# checks without any.
function _ideal_roles(net)
    roles = _index_roles(net)
    return roles === nothing ? _terminal_roles_or_nothing(net) : roles
end

function _collect_held_terminals!(ideal::_IdealNetwork, net)
    (; x, earthed, references) = ideal
    roles = _ideal_roles(net)
    foreach(b -> union!(earthed, _grounded_nodes!(x, b)), eachindex(x.t.bus.id))
    if roles !== nothing
        solid = try
            _transformer_solid_neutral_terminals(net)
        catch err       # a malformed transformer is another check's finding
            err isa InterruptException && rethrow()
            ()
        end
        foreach(node -> push!(earthed, _node_number!(x, node...)), solid)
    end
    union!(references, earthed)
    buses = get(net, "bus", Dict())
    for (_, vs) in get(net, "voltage_source", Dict())
        vs isa Dict || continue
        bus = _bus_id(get(vs, "bus", ""))
        foreach(t -> push!(references, _node_number!(x, bus, t)), _terminal_list(get(vs, "terminal_map", String[])))
        neutral = roles === nothing ? nothing : _declared_bus_neutral(roles, get(buses, bus, nothing))
        neutral === nothing && continue
        n = _node_number!(x, bus, neutral)
        push!(earthed, n); push!(references, n)
    end
end

# The impedance table clears almost every line; the others are judged on their records.
function _collect_ideal_lines!(ideal::_IdealNetwork, net)
    (; x, conductors) = ideal
    t = x.t
    linecodes = get(net, "linecode", Dict())
    may_be_ideal = [_may_have_zero_row(t.impedance.R_series[r], t.impedance.X_series[r])
                    for r in eachindex(t.impedance.id)]
    for (i, id) in enumerate(t.line.id)
        row, len, faulty = _line_source(t, net, i)
        faulty === nothing && (row == 0 || !(may_be_ideal[row] || iszero(len))) && continue
        line = net["line"][id]; line isa Dict{String,Any} || continue
        Z, n = try
            _line_z_complex(line, linecodes)
        catch
            (nothing, 0)
        end
        (Z === nothing || n == 0) && continue
        from, to = _record_ends!(x, line)
        length(from) == n && length(to) == n || continue
        for k in 1:n
            all(iszero, @view Z[k, :]) &&
                push!(conductors, (; element="line", id, conductor=k, from=from[k], to=to[k]))
        end
    end
end

# Also true where the record must decide: matrices of different sizes, and a matrix that
# may lack the entry `1_1` by which a line has impedances of its own.
function _may_have_zero_row(R, X)
    isempty(R) && isempty(X) && return false
    isempty(R) || isempty(X) || size(R) == size(X) || return true
    entry(M, i, j) = isempty(M) ? 0.0 : M[i, j]
    zero_at(i, j) = iszero(entry(R, i, j)) && iszero(entry(X, i, j))
    n = max(size(R, 1), size(X, 1))
    return zero_at(1, 1) || any(i -> all(j -> zero_at(i, j), 1:n), 1:n)
end

function _collect_ideal_switches!(ideal::_IdealNetwork, net)
    (; x, conductors) = ideal
    (; switch) = t = x.t
    for (i, id) in enumerate(switch.id)
        switch.open_switch[i] === true && continue
        from, to = switch.terminal_map_from[i], switch.terminal_map_to[i]
        if !(_is_resolved(t, :switch, "terminal_map_from", switch.bus_from, switch.terminal_map_from, i) &&
             _is_resolved(t, :switch, "terminal_map_to", switch.bus_to, switch.terminal_map_to, i))
            record = net["switch"][id]; record isa Dict || continue
            from, to = _record_ends!(x, record)
        end
        for k in 1:min(length(from), length(to))
            push!(conductors, (; element="switch", id, conductor=k, from=from[k], to=to[k]))
        end
    end
end

# The nodes of both terminal maps of a record; none for a map that is not a list of names.
_record_ends!(x::_Numbers, record) = map(("from", "to")) do side
    bus = _bus_id(get(record, "bus_$side", ""))
    Int32[_node_number!(x, bus, t) for t in _terminal_list(get(record, "terminal_map_$side", String[]))]
end

"""
    _IdealRowBasis{K}

An incremental basis of ideal voltage rows, for deciding whether a new row is
linearly independent of the rows recorded so far. A row is a homogeneous linear
relation between terminal voltages that no impedance relaxes:

- an ideal conductor states `V_p − V_q = 0`;
- one coil pair of an ideal (zero-leakage) transformer with a fixed ratio
  states `(V_p − V_q) − N·(V_p' − V_q') = 0`.

Each row has one current that only Kirchhoff's current law can determine, and
that current is injected with exactly the row's coefficients (`+I` at `p`,
`−I` at `q`; for a transformer the ampere-turn balance supplies the factor
`N`). The injection pattern is therefore the transpose of the voltage rows, so
the two questions have one answer: the rows are independent **if and only if**
KCL determines every ideal current. Terminals held at a fixed voltage (perfect
grounds, source terminals) are left out of a row before it is tested, because
their voltage is not an unknown and their injection is free.

For ideal conductors alone this is the forest test of graph theory (the rows
are the incidence rows of a graph); the basis extends it to rows with a ratio.
Rows are reduced by sparse Gaussian elimination; `pivots[k]` is a recorded row
scaled to coefficient one at `k`, stored without that entry.

A row may carry a [`_RegulatorBond`](@ref) key as a label. A label is not an
unknown: it is never a pivot and does not make a row independent. The labels
left in a dependent row name the bonds its loop runs through
(`_ideal_row_bonds`).
"""
struct _IdealRowBasis{K}
    pivots::Dict{K,Dict{K,Float64}}
end
_IdealRowBasis{K}() where {K} = _IdealRowBasis{K}(Dict{K,Dict{K,Float64}}())

"""
    _RegulatorBond(id)

The galvanic bond of regulator `id`, as a label on its row in an
[`_IdealRowBasis`](@ref).
"""
struct _RegulatorBond
    id::String
end

# The row `Σ coefficient·V[key] = 0` reduced by the recorded rows. What is left
# has no recorded pivot. Coefficients below 1e-9 of the row's largest are zero.
function _ideal_row_reduce(basis::_IdealRowBasis{K}, terms) where {K}
    row = Dict{K,Float64}()
    for (key, a) in terms
        row[key] = get(row, key, 0.0) + Float64(a)
    end
    scale = maximum((abs(a) for (key, a) in row if !(key isa _RegulatorBond)); init=0.0)
    tol = 1e-9 * scale
    filter!(kv -> abs(kv.second) > tol, row)
    # A recorded row never contains the pivot of an earlier one, so reduction
    # only ever moves forward through the rows and terminates.
    while true
        hit = nothing
        for key in keys(row)
            haskey(basis.pivots, key) && (hit = key; break)
        end
        hit === nothing && break
        a = pop!(row, hit)
        for (key, b) in basis.pivots[hit]
            v = get(row, key, 0.0) - a * b
            abs(v) > tol ? (row[key] = v) : delete!(row, key)
        end
    end
    return row
end

"""
    _ideal_row_add!(basis, terms) -> Bool

Record the row `Σ coefficient·V[key] = 0` given as `(key, coefficient)` pairs.
Returns `true` when the row is independent of those already recorded (it is
then kept), `false` when it is dependent, which includes a row with no unknown
left. Coefficients below `1e-9` of the row's largest are treated as zero.
"""
function _ideal_row_add!(basis::_IdealRowBasis, terms)
    row = _ideal_row_reduce(basis, terms)
    pivot = nothing
    for (key, v) in row
        key isa _RegulatorBond && continue
        (pivot === nothing || abs(v) > abs(row[pivot])) && (pivot = key)
    end
    pivot === nothing && return false
    a = pop!(row, pivot)
    for key in keys(row)
        row[key] /= a
    end
    basis.pivots[pivot] = row
    return true
end

"""
    _ideal_row_bonds(basis, terms) -> Vector{String}

Ids of the regulators whose bonds the loop closed by the dependent row `terms`
runs through, sorted. The recorded rows are independent, so the combination of
them that gives `terms`, and with it this list, is unique.
"""
_ideal_row_bonds(basis::_IdealRowBasis, terms) =
    sort!(String[key.id for key in keys(_ideal_row_reduce(basis, terms))
                 if key isa _RegulatorBond])

"""
    _IdealRatioRow{K}

The voltage row `primary − ratio·secondary = 0` of an ideal winding whose ratio is a
decision variable between `lo` and `hi`, with the two coils as `(key, coefficient)`
pairs. As in an [`_IdealRowBasis`](@ref), terminals held at a fixed voltage are left out.
"""
struct _IdealRatioRow{K}
    primary::Vector{Pair{K,Float64}}
    secondary::Vector{Pair{K,Float64}}
    lo::Float64
    hi::Float64
end

# Relative margin of a tap range in the test for dependence. A limit that equals the
# dependent ratio up to the rounding of a reciprocal or of per-unit scaling counts
# as reaching it. It is the margin `_ideal_row_reduce` gives a fixed ratio.
const _IDEAL_RATIO_RTOL = 1e-9

# A range no wider than the margin states one ratio.
_is_single_ratio(lo, hi) = hi - lo <= _IDEAL_RATIO_RTOL * hi

# The most windings with a variable ratio in one loop that the search takes on. Its work
# grows exponentially with this number. The limit is on the loop and not on the work, so
# that validation and the builders agree whatever the order and scaling of the rows.
const _IDEAL_RATIO_MAX_WINDINGS = 8

const _IdealRatioLoop = @NamedTuple{row::Int, ratios::Vector{Pair{Int,Union{Nothing,Float64}}},
                                    bonds::Vector{String}, decided::Bool}

"""
    _ideal_ratio_row_loops(basis, rows; work=Ref(0)) -> Vector{_IdealRatioLoop}

The [`_IdealRatioRow`](@ref)s that are dependent on the recorded rows of `basis` and on
the other rows at **some** ratios within their ranges, each as `(row, ratios, bonds, decided)`:
the index of the row, one set of ratios that makes it dependent (`index => ratio` for
every winding with a variable ratio in the loop, the reported one first), and the
regulator bonds the loop runs through. A ratio is `nothing` where every ratio makes the
row dependent. The rows that are not reported are independent at every ratio.

A winding behind a closed bypass is the simple case: the bypass makes the two coil
voltages equal, so the row is dependent at ratio 1 and at no other. Other ideal
elements in the loop give another ratio, and a loop through several windings with
variable ratios relates their ratios without fixing any. Two in series behind one
bypass are dependent wherever the product of their ratios is 1. The test therefore
solves for the ratios. With the rows reduced by `basis`, a dependence is a set of
numbers `λ`, `μ`, not all zero, with

    Σ λ_i·primary_i − Σ μ_i·secondary_i = 0,   μ_i = ratio_i·λ_i,   lo_i ≤ ratio_i ≤ hi_i.

This is a linear system with one sign condition per winding. Its solutions are split into
parts that share no winding, so that windings in separate loops are judged
separately, and `_ideal_ratio_vertex` searches each part. A part with more than
`_IDEAL_RATIO_MAX_WINDINGS` windings is not searched. It is reported with `decided=false`
and every ratio `nothing`, because a singular model must not pass unreported. `work` counts the
vectors the search tests.

Where the loop runs through one variable ratio, an energized network has no other
operating point: away from that ratio the rows force the winding voltage to zero.
With several, other ratios can be feasible for particular voltages, and the row is
still reported. The windings of a ganged unit count as independent ratios.
"""
function _ideal_ratio_row_loops(basis::_IdealRowBasis{K}, rows::Vector{_IdealRatioRow{K}};
                                work=Ref(0)) where {K}
    sides = [(_ideal_row_reduce(basis, r.primary), _ideal_row_reduce(basis, r.secondary)) for r in rows]
    foreach(pair -> foreach(side -> filter!(kv -> !(kv.first isa _RegulatorBond), side), pair), sides)
    loops = _IdealRatioLoop[]
    function report!(windings, λ, μ)
        combined = Pair{K,Float64}[]
        for (j, i) in enumerate(windings)
            append!(combined, (key => λ[j] * a for (key, a) in rows[i].primary))
            append!(combined, (key => -μ[j] * a for (key, a) in rows[i].secondary))
        end
        ratio(j, i) = all(isempty, sides[i]) ? nothing : clamp(μ[j] / λ[j], rows[i].lo, rows[i].hi)
        ratios = Pair{Int,Union{Nothing,Float64}}[i => ratio(j, i) for (j, i) in enumerate(windings)]
        push!(loops, (; row=last(windings), ratios=reverse!(ratios),
                      bonds=_ideal_row_bonds(basis, combined), decided=true))
    end
    # A row without unknowns repeats data at every ratio.
    for i in eachindex(rows)
        all(isempty, sides[i]) && report!([i], [1.0], [rows[i].hi])
    end
    pending = _ideal_ratio_groups(sides)
    while !isempty(pending)
        group = pop!(pending)
        solutions = _ideal_ratio_solutions(rows, sides, group)
        for (part, Z) in _ideal_ratio_parts(solutions)
            windings = group[part]
            if length(part) > _IDEAL_RATIO_MAX_WINDINGS
                push!(loops, (; row=last(windings), ratios=Pair{Int,Union{Nothing,Float64}}[
                    i => nothing for i in reverse(windings)], bonds=String[], decided=false))
                continue
            end
            x = _ideal_ratio_vertex(Z, _ideal_ratio_forms(rows[windings]), 1, work)
            x === nothing && continue
            m = length(part)
            μ = x[m+1:2m] .* _middle_ratio.(rows[windings])
            used = findall(!iszero, x[1:m])
            report!(windings[used], x[used], μ[used])
            push!(pending, setdiff(windings, windings[last(used)]))      # what is left of the part
        end
    end
    return sort!(loops; by=loop -> loop.row)
end

# The system is written in ratios relative to the middle of each range, which takes
# the turns ratios out of its coefficients.
_middle_ratio(r::_IdealRatioRow) = sqrt(r.lo * r.hi)

# The rows that can take part in a dependence, grouped by shared unknowns. An unknown
# that only one coil has forces the `λ` or `μ` of that coil to zero and, since ratios are
# positive, takes the winding out, which can leave another unknown with one coil. This
# removes every open chain. A coil held at fixed voltages has no unknown and leaves its
# number free, so it takes nothing out.
function _ideal_ratio_groups(sides)
    K = keytype(eltype(eltype(sides)))
    coils = Dict{K,Vector{Int}}()                    # one entry per coil, by winding
    for (i, pair) in enumerate(sides), side in pair, key in keys(side)
        push!(get!(coils, key, Int[]), i)
    end
    left = [!all(isempty, pair) for pair in sides]
    uses = Dict(key => length(v) for (key, v) in coils)
    out = Int[only(coils[key]) for (key, n) in uses if n == 1]
    while !isempty(out)
        i = pop!(out); left[i] || continue
        left[i] = false
        for side in sides[i], key in keys(side)
            uses[key] -= 1
            uses[key] == 1 && append!(out, (j for j in coils[key] if left[j]))
        end
    end
    joined = _DisjointSets{Int}()
    for v in values(coils)
        kept = filter(i -> left[i], v)
        foreach(i -> _ds_union!(joined, first(kept), i), kept)
    end
    groups = Dict{Int,Vector{Int}}()
    for i in eachindex(sides)
        left[i] && push!(get!(groups, _ds_find!(joined, i), Int[]), i)
    end
    return collect(values(groups))
end

# A basis of the solutions `(λ, μ)` for the rows in `group`, as columns. Each has the fewest
# nonzeros that the elimination order allows (one free variable and the pivots it needs).
function _ideal_ratio_solutions(rows, sides, group)
    m = length(group)
    column = Dict{Any,Int}()
    entries = Tuple{Int,Int,Float64}[]
    for (j, i) in enumerate(group), (side, at, scale) in
            zip(sides[i], (j, m + j), (1.0, -_middle_ratio(rows[i]))), (key, a) in side
        push!(entries, (get!(column, key, length(column) + 1), at, a * scale))
    end
    M = zeros(length(column), 2m)
    foreach(((r, c, a),) -> M[r, c] += a, entries)
    pivots = Int[]
    for r in axes(M, 1)
        largest, at = findmax(abs, @view M[r:end, :])
        largest <= _IDEAL_RATIO_RTOL && break
        from, c = at[1] + r - 1, at[2]
        from == r || (M[[r, from], :] = M[[from, r], :])
        M[r, :] ./= M[r, c]
        for other in axes(M, 1)
            other == r || iszero(M[other, c]) ||
                @views(M[other, :] .-= M[other, c] .* M[r, :])
        end
        push!(pivots, c)
    end
    free = setdiff(1:2m, pivots)
    Z = zeros(2m, length(free))
    for (k, c) in enumerate(free)
        Z[c, k] = 1.0
        foreach(((r, p),) -> Z[p, k] = -M[r, c], enumerate(pivots))
    end
    Z[abs.(Z) .<= _IDEAL_RATIO_RTOL] .= 0.0
    return Z
end

# Split the space spanned by the columns of `Z` into parts that share no winding, each
# as the windings and an orthonormal basis of their rows.
function _ideal_ratio_parts(Z)
    m = size(Z, 1) ÷ 2
    uses = [findall(i -> !iszero(Z[i, k]) || !iszero(Z[m + i, k]), 1:m) for k in axes(Z, 2)]
    joined = _DisjointSets{Int}()
    for windings in uses, i in windings
        _ds_union!(joined, first(windings), i)
    end
    members = Dict{Int,Vector{Int}}()
    for (k, windings) in enumerate(uses)
        push!(get!(members, _ds_find!(joined, first(windings)), Int[]), k)
    end
    return [begin
                part = sort!(unique!(reduce(vcat, uses[columns])))
                part, Matrix(qr(Z[[part; part .+ m], columns]).Q)
            end for columns in values(members)]
end

# The sign conditions of `_ideal_ratio_row_loops` as rows on `(λ, μ)`: `hi·λ − μ`, then `μ − lo·λ`.
# The two of a winding must not have opposite signs.
function _ideal_ratio_forms(rows)
    m = length(rows)
    forms = zeros(2m, 2m)
    for (i, r) in enumerate(rows)
        forms[i, i] = r.hi / _middle_ratio(r) * (1 + _IDEAL_RATIO_RTOL)
        forms[i, m + i] = -1.0
        forms[m + i, i] = -r.lo / _middle_ratio(r) * (1 - _IDEAL_RATIO_RTOL)
        forms[m + i, m + i] = 1.0
    end
    return forms
end

"""
    _ideal_ratio_vertex(Z, forms, first, work) -> Union{Nothing,Vector}

A vector `(λ, μ)` in the space spanned by the columns of `Z` that meets the sign conditions of
`forms`, or `nothing` when there is none.

A vector of a subspace is a sum of vectors with the fewest nonzeros among the forms, none
of which has a sign that the sum does not have. It is therefore enough to test the
vectors on which as many forms as possible are zero, and they are finite in number. The
search sets forms of the windings from `first` on to zero, and `work` counts the vectors tested.
"""
function _ideal_ratio_vertex(Z, forms, first, work)
    m = size(Z, 1) ÷ 2
    negligible(Z, i) = norm(@view Z[i, :]) <= _IDEAL_RATIO_RTOL
    zeroed(Z, i) = negligible(Z, i) && negligible(Z, m + i)
    # Ratios are positive, so `λ_i` and `μ_i` are zero together.
    while (i = findfirst(i -> negligible(Z, i) != negligible(Z, m + i), 1:m)) !== nothing
        Z = Z * nullspace(Z[[i, m + i], :]; atol=_IDEAL_RATIO_RTOL)
    end
    size(Z, 2) == 0 && return nothing
    if size(Z, 2) == 1
        work[] += 1
        x = Z[:, 1] ./ maximum(abs, Z)
        foreach(i -> zeroed(Z, i) && (x[i] = x[m + i] = 0.0), 1:m)
        values = forms * x
        tiny = _IDEAL_RATIO_RTOL / 1000              # well inside the margin of `forms`
        opposed(a, b) = min(a, b) < -tiny && max(a, b) > tiny
        return any(i -> opposed(values[i], values[m + i]), 1:m) ? nothing : x
    end
    for i in first:m
        zeroed(Z, i) && continue
        for zero_rows in (forms[[i], :] * Z, forms[[m + i], :] * Z, Z[[i, m + i], :])
            x = _ideal_ratio_vertex(Z * nullspace(zero_rows; rtol=_IDEAL_RATIO_RTOL), forms, i + 1, work)
            x === nothing || return x
        end
    end
    return nothing
end

# What a loop report says about the free taps of the loop: the windings other than the
# reported one. Shared by validation and the OPF builders.
_ideal_loop_tap_note(others, decided) = decided ?
    " The tap is free, and its range contains a ratio at which the relation is implied" *
    (isempty(others) ? "." : ", together with the free tap of " * join(others, ", ", " and ") * ".") :
    " This was not established: the tap is free, and the loop runs through " *
    "$(length(others) + 1) windings with free taps, more than the $_IDEAL_RATIO_MAX_WINDINGS for which the " *
    "check searches the tap ranges. The case is refused because its equations may be dependent."

# What a loop report says about the regulator bonds the loop runs through. Shared
# by validation and the OPF builders.
_ideal_loop_bond_note(bonds) = isempty(bonds) ? "" :
    " The loop runs through the built-in neutral or common-phase bond of regulator " *
    join(("'$id'" for id in bonds), ", ", " and ") * ", which already joins the two sides " *
    "of the unit. The bond is part of the unit, so the change has to be made to another " *
    "element of the loop."

"""
    _regulator_bonds(xfmr_dict, nlabels; skip_malformed=false) -> Vector{NamedTuple}

The galvanic bond of every regulator that has one, as `(id, subtype, from, to)`
with `(bus, terminal)` ends, sorted by subtype and id. A malformed record throws
as the OPF build does, or is left out with `skip_malformed`.
"""
function _regulator_bonds(xfmr_dict, nlabels; skip_malformed::Bool=false)
    Node = Tuple{String,String}
    bonds = NamedTuple{(:id, :subtype, :from, :to),Tuple{String,String,Node,Node}}[]
    for (subtype, bond_of) in (("single_phase_autotransformer", _autotransformer_bond),
                               ("open_delta_regulator", _open_delta_bond))
        units = get(xfmr_dict, subtype, Dict())
        units isa AbstractDict || continue
        for id in sort!(collect(String.(keys(units))))
            bond = try
                bond_of(units[id]; neutral_labels=nlabels)
            catch err
                (skip_malformed && !(err isa InterruptException)) || rethrow()
                nothing
            end
            bond === nothing && continue
            push!(bonds, (id=id, subtype=subtype, from=bond[1], to=bond[2]))
        end
    end
    bonds
end

"""
    _redundant_regulator_bonds(bonds, grounded) -> Set{String}

Ids of the regulators whose galvanic bond (`_regulator_bonds`) repeats a voltage
relation that the perfect grounds and the bonds of the other regulators already
state: a bond between two earthed terminals, and all but one of the bonds a
regulator bank has in parallel.

A bond is an ideal conductor. A redundant one adds a dependent voltage row
(`0 = 0` between two earthed terminals) and a current that nothing determines,
since it closes through the earth or through the other bonds. That makes the
KKT matrix singular, and Ipopt then solves or stops in `Restoration_Failed`
depending on rounding (issue #979). The bonds are part of the regulators, so
there is no element the case could leave out, and the OPF resolves the
redundancy: the bond gets no voltage row and carries no current.

The bonds that are left are ideal conductors like any other. A loop that one of
them closes with a closed switch, a zero-impedance line or an ideal transformer
is refused (`E.INT.IDEAL_LOOP`, issue #982), because the case can leave out that
element, and how the current divides there matters to its rating.
"""
function _redundant_regulator_bonds(bonds, grounded)
    redundant = Set{String}()
    basis = _IdealRowBasis{Tuple{String,String}}()
    # In the given (sorted) order, so that the unit that keeps a bank's bond
    # does not depend on dictionary order.
    for bond in bonds
        free = [(node, a) for (node, a) in ((bond.from, 1.0), (bond.to, -1.0))
                if !(node in grounded)]
        _ideal_row_add!(basis, free) || push!(redundant, bond.id)
    end
    return redundant
end

const _IdealWindingRow = @NamedTuple{id::String, winding::Int, from::Tuple{String,String},
    to::Tuple{String,String}, row::_IdealRatioRow{Tuple{String,String}}}

"""
    _ac_ideal_transformer_rows(net) -> Vector{_IdealWindingRow}

The voltage rows of the ideal `single_phase` transformers (wye–wye and
single-phase units with zero series impedance on both sides), each
as `(id, winding, from, to, row)` where `row` is the [`_IdealRatioRow`](@ref) of
`(V_p − V_q) − N·(V_p' − V_q') = 0`, with equal limits at a fixed tap, and
`from`/`to` are the two `p` terminals. Wye–delta units are judged by the OPF builder,
which holds their winding wiring; regulators are in `_ac_ideal_regulator_rows`.
"""
function _ac_ideal_transformer_rows(net::Dict{String,Any})
    Node = Tuple{String,String}
    rows = _IdealWindingRow[]
    xfmrs = get(get(net, "transformer", Dict()), "single_phase", Dict())
    xfmrs isa AbstractDict || return rows
    roles = _terminal_roles_or_nothing(net)
    roles === nothing && return rows
    for id in sort!(collect(String.(keys(xfmrs))))
        x = xfmrs[id]; x isa Dict{String,Any} || continue
        zero_field(f) = (v = get(x, f, 0.0); v isa Real && iszero(v))
        all(zero_field, ("r_series_from", "x_series_from", "r_series_to", "x_series_to")) || continue
        bf = _bus_id(get(x, "bus_from", "")); bt = _bus_id(get(x, "bus_to", ""))
        tmf = _terminal_list(get(x, "terminal_map_from", String[]))
        tmt = _terminal_list(get(x, "terminal_map_to", String[]))
        lo, hi = try
            N = _xfmr_turns_ratio(x) * _xfmr_tap_mult(x)
            something(_xfmr_ratio_coeff_bounds("single_phase", x), (N, N))
        catch
            continue
        end
        pf = _xfmr_winding_pairs(tmf, roles.neutral); pt = _xfmr_winding_pairs(tmt, roles.neutral)
        for k in 1:min(length(pf), length(pt))
            (p, q) = pf[k]; (p2, q2) = pt[k]
            primary = Pair{Node,Float64}[(bf, tmf[p]) => 1.0]
            secondary = Pair{Node,Float64}[(bt, tmt[p2]) => 1.0]
            q === nothing || push!(primary, (bf, tmf[q]) => -1.0)
            q2 === nothing || push!(secondary, (bt, tmt[q2]) => -1.0)
            push!(rows, (; id, winding=k, from=(bf, tmf[p]), to=(bt, tmt[p2]),
                         row=_IdealRatioRow(primary, secondary, lo, hi)))
        end
    end
    rows
end

"""
    _ac_ideal_regulator_rows(net) -> Vector{_IdealWindingRow}

The voltage rows of the ideal regulating windings (zero series impedance on both
sides), in the form of `_ac_ideal_transformer_rows`.
"""
function _ac_ideal_regulator_rows(net::Dict{String,Any})
    rows = _IdealWindingRow[]
    xfmrs = get(net, "transformer", Dict())
    xfmrs isa AbstractDict || return rows
    roles = _terminal_roles_or_nothing(net)
    roles === nothing && return rows
    for subtype in ("single_phase_autotransformer", "open_delta_regulator")
        units = get(xfmrs, subtype, Dict())
        units isa AbstractDict || continue
        for id in sort!(collect(String.(keys(units))))
            x = units[id]; x isa Dict{String,Any} || continue
            zero_field(f) = (v = get(x, f, 0.0); v isa Real && iszero(v))
            all(zero_field, ("r_series_from", "x_series_from", "r_series_to", "x_series_to")) || continue
            coils, ranges = try
                coils = _winding_incidence_regulator(x, subtype; neutral_labels=roles.neutral)
                coils, [something(subtype == "open_delta_regulator" ? _odr_ratio_coeff_bounds(x, k) :
                                  _xfmr_ratio_coeff_bounds(subtype, x), (coil.ratio, coil.ratio))
                        for (k, coil) in enumerate(coils)]
            catch err       # a malformed regulator is another check's finding
                err isa InterruptException && rethrow()
                continue
            end
            for (k, coil) in enumerate(coils)
                lo, hi = ranges[k]
                push!(rows, (; id, winding=k, from=coil.w1_nodes[1], to=coil.w2_nodes[1],
                             row=_IdealRatioRow(coil.w1_nodes .=> coil.w1_coeffs,
                                                coil.w2_nodes .=> coil.w2_coeffs, lo, hi)))
            end
        end
    end
    rows
end

"""
    _ac_ideal_loops(net, ideal=_IdealNetwork(net)) -> Vector{NamedTuple}

Ideal AC elements whose voltage row is dependent, and whose current the
network therefore does not determine, each as
`(element, id, conductor, from, to, from_held, to_held, kind, bonds, ratios, decided)`, where `from_held` and
`to_held` say whether an end is held at a fixed voltage. The ideal elements are closed
switch conductors, line conductors whose whole impedance row is exactly zero (no
self and no mutual impedance), the coil pairs of ideal `single_phase`
transformers and regulators (`kind` is `:winding` and `conductor` the winding),
and the bonds of regulators (`kind` is `:bond` and `conductor` the position of
the bonded terminal in the from map). `bonds` lists the regulators whose bonds
the loop runs through. `ratios` is empty unless the winding has a free tap. It then lists
the windings with a free tap in the loop, the reported one first, as `(id, winding, ratio)`
with one set of from-to-to ratios at which the loop is dependent. `decided` is false where such a loop has too many free taps to search
(`_ideal_ratio_row_loops`).

The test is the row-independence test of [`_IdealRowBasis`](@ref), with every
terminal held at a fixed voltage (`references` of [`_IdealNetwork`](@ref): perfect
grounds and source terminals) left out of the rows. For conductors alone it reads as a
graph rule: the ideal conductors must form a forest in which all those
terminals are one node. So besides parallel ideal conductors and ideal rings,
an ideal conductor **between two reference terminals** is reported: the
neutral of a four-wire switch between two buses with grounded neutrals closes
through the earth, and how the return current divides between that conductor
and the earth is determined by nothing in the model. Two ideal transformers in
parallel, or one in parallel with a closed switch, are reported for the same
reason: their voltage rows say the same thing twice and the current divides
arbitrarily between them.

The rule is sufficient, not necessary. Between two terminals whose voltages
are both fixed the row is always dependent (both sides are data), and it is
reported even in the special case where exact power setpoints at one of the
sources happen to pin the current.

Such a conductor between two **earthed** terminals is redundant rather than
wrong, and `fix_case` removes it, as it does a conductor in a loop through a
regulator bond that can carry no current (`_ac_redundant_ideal_conductors`).

Regulator bonds are visited first, without the redundant ones the OPF resolves
(`_redundant_regulator_bonds`), so that a loop through a bond is reported on the
switch, line or transformer that closes it, which the case can change. A bond is
itself reported only where voltage sources hold both its terminals. Lines follow,
then switches, then transformers, each in sorted order, and then the windings with a
free tap.

This is the static counterpart of the check the OPF builders make while
stamping. The two agree on the case as written; a coefficient provider that
changes a line impedance at build time, and the ideal wye–delta, center-tap and
n-winding units, are seen only by the builder.
"""
function _ac_ideal_loops(net::Dict{String,Any}, ideal::_IdealNetwork=_IdealNetwork(net))
    (; x, earthed, references) = ideal
    Node = Tuple{String,String}
    loops = @NamedTuple{element::String, id::String, conductor::Int, from::Node, to::Node,
                        from_held::Bool, to_held::Bool, kind::Symbol, bonds::Vector{String},
                        ratios::Vector{@NamedTuple{id::String, winding::Int, ratio::Union{Nothing,Float64}}},
                        decided::Bool}[]
    Ratio = @NamedTuple{id::String, winding::Int, ratio::Union{Nothing,Float64}}
    Key = Union{Int32,_RegulatorBond}
    basis = _IdealRowBasis{Key}()
    unknown(terms) = Pair{Key,Float64}[t for t in terms if !(t.first in references)]
    loop!(element, id, k, a, b, kind, bonds, ratios=Ratio[], decided=true) =
        push!(loops, (; element, id, conductor=k, from=_node_name(x, a), to=_node_name(x, b),
                      from_held=a in references, to_held=b in references, kind, bonds, ratios, decided))
    function row!(element, id, k, a, b, terms, kind=:conductor)
        free = unknown(terms)
        _ideal_row_add!(basis, free) ||
            loop!(element, id, k, a, b, kind, _ideal_row_bonds(basis, free))
        return nothing
    end
    number(node) = _node_number!(x, node...)
    bonds = _ac_regulator_bonds(net)
    redundant = isempty(bonds) ? Set{String}() :
        _redundant_regulator_bonds(bonds, Set(_node_name(x, n) for n in earthed))
    for bond in bonds
        bond.id in redundant && continue
        unit = net["transformer"][bond.subtype][bond.id]
        # Never `nothing`: `_regulator_bonds` took the terminal from this list.
        k = findfirst(==(bond.from[2]), string.(unit["terminal_map_from"]))::Int
        from, to = number(bond.from), number(bond.to)
        row!("transformer", bond.id, k, from, to,
             [from => 1.0, to => -1.0, _RegulatorBond(bond.id) => 1.0], :bond)
    end
    for c in ideal.conductors
        row!(c.element, c.id, c.conductor, c.from, c.to, (c.from => 1.0, c.to => -1.0))
    end
    windings = _IdealWindingRow[_ac_ideal_transformer_rows(net); _ac_ideal_regulator_rows(net)]
    numbered(terms, a=1.0) = [number(node) => a * b for (node, b) in terms]
    for (; id, winding, from, to, row) in windings
        _is_single_ratio(row.lo, row.hi) || continue
        row!("transformer", id, winding, number(from), number(to),
             [numbered(row.primary); numbered(row.secondary, -row.hi)], :winding)
    end
    # Free taps last: whether a ratio within the range closes a loop depends on
    # every fixed relation.
    filter!(w -> !_is_single_ratio(w.row.lo, w.row.hi), windings)
    variable = _IdealRatioRow{Key}[_IdealRatioRow{Key}(unknown(numbered(w.row.primary)), unknown(numbered(w.row.secondary)),
                                    w.row.lo, w.row.hi) for w in windings]
    for loop in _ideal_ratio_row_loops(basis, variable)
        w = windings[loop.row]
        loop!("transformer", w.id, w.winding, number(w.from), number(w.to), :winding, loop.bonds,
              Ratio[(; windings[k].id, windings[k].winding, ratio) for (k, ratio) in loop.ratios],
              loop.decided)
    end
    loops
end

# The bonds of the regulators; none when the terminal roles cannot be resolved.
function _ac_regulator_bonds(net)
    transformers = get(net, "transformer", Dict())
    transformers isa AbstractDict || (transformers = Dict{String,Any}())
    roles = _ideal_roles(net)
    return _regulator_bonds(roles === nothing ? Dict{String,Any}() : transformers,
                            roles === nothing ? Set{String}() : roles.neutral; skip_malformed=true)
end

"""
    _ac_decoupled_ideal_conductors(net, ideal=_IdealNetwork(net)) -> Vector{_IdealConductor}

Ideal AC conductors that act on nothing but their own two terminals: the poles of closed
switches, and line conductors whose impedance row AND column are zero and whose shunt rows
and columns are zero too. A nonzero mutual term would let an undetermined current
act on another conductor, and a shunt injects a current of its own, so taking
such a conductor out would change the network.
"""
function _ac_decoupled_ideal_conductors(net::Dict{String,Any}, ideal::_IdealNetwork=_IdealNetwork(net))
    linecodes = get(net, "linecode", Dict())
    filter(c -> c.element == "switch" || _is_decoupled(net["line"][c.id], linecodes, c.conductor),
           ideal.conductors)
end

# Whether conductor `k`, whose impedance row is zero, acts on no other conductor of the line.
function _is_decoupled(line, linecodes, k)
    Z, _ = _line_z_complex(line, linecodes)
    all(iszero, @view Z[:, k]) || return false
    source = _line_has_inline_z(line) ? line : linecodes[line["linecode"]]
    # A line code's matrices are shared by its lines; a line's own are not.
    shunt(prefix) = source === line ? _pattern_keys_to_matrix(source, String(prefix)) :
        _linecode_matrix(source, prefix)
    return all((:G_from_, :B_from_, :G_to_, :B_to_)) do prefix
        M = shunt(prefix)
        M === nothing || size(M, 1) < k || size(M, 2) < k ||
            (all(iszero, @view M[k, :]) && all(iszero, @view M[:, k]))
    end
end

"""
    _ac_earthed_ideal_conductors(net, ideal=_IdealNetwork(net)) -> Vector{_IdealConductor}

The decoupled ideal conductors (`_ac_decoupled_ideal_conductors`) that join two
**earthed** terminals. Both ends are at zero volts and both can sink any
current, so the conductor does nothing electrically: it carries no determinate
current and removing it changes no other quantity in the network.
"""
_ac_earthed_ideal_conductors(net::Dict{String,Any}, ideal::_IdealNetwork=_IdealNetwork(net)) =
    filter(c -> c.from in ideal.earthed && c.to in ideal.earthed, _ac_decoupled_ideal_conductors(net, ideal))

# AC terminals where something other than the ideal conductors `passive` can
# inject a current or hold a voltage. An open switch does neither.
function _ac_attached_terminals(net::Dict{String,Any}, ideal::_IdealNetwork, passive)
    x = ideal.x
    attached = copy(ideal.references)
    attach!(bus, map, k=nothing) = map isa AbstractVector &&
        for (j, t) in enumerate(map)
            (k === nothing || j == k) && push!(attached, _node_number!(x, string(bus), string(t)))
        end
    for kind in ("load", "generator", "ibr", "shunt", "capacitor", "voltage_source")
        for device in values(get(net, kind, Dict()))
            device isa AbstractDict || continue
            attach!(get(device, "bus", ""), get(device, "terminal_map", nothing))
        end
    end
    is_passive = Set((c.element, c.id, c.conductor) for c in passive)
    for record in _connection_records(net)
        record.kind == "switch" && record.component isa AbstractDict &&
            _open_ac_switch(record.component) && continue
        for e in _connection_endpoints(record)
            e.map isa AbstractVector || continue
            for k in eachindex(e.map)
                (record.kind, String(record.id), k) in is_passive || attach!(e.bus, e.map, k)
            end
        end
    end
    attached
end

"""
    _ac_bonded_ideal_conductors(net, ideal, loops) -> Vector{NamedTuple}

The reported ideal conductors that close a loop through a regulator bond and
that can carry no current in the present switch states, each as
`(element, id, conductor, bonds, switches)`. Leaving one out changes no voltage and
no other current in those states. `switches` lists the switches whose states decide
that (`_deciding_switches`); it is empty where the removal is exact in every state.

The argument is independent of the impedances. Regulator bonds and perfect
earths alone group the terminals into sets at one voltage. Take the other ideal
conductors, joined where they meet at a terminal that nothing else is attached
to, and suppose such a group touches the rest of the network at terminals of one
set only. Give its conductors any positive impedances: a passive group connected
at one voltage, with no injection inside, carries no current. So zero is the
limit for every way the impedances can go to zero, and it is the value that
removing the redundant conductor gives.

A group that touches two sets, or a terminal in the loop with a load, a winding
or a line on it, does carry current. How that divides around the loop then
depends on impedances the case does not state, and the choice of conductor to
remove would decide the current returning to each earth. Such a conductor is not
listed, and neither is one with mutual impedance or a shunt.
"""
function _ac_bonded_ideal_conductors(net::Dict{String,Any}, ideal::_IdealNetwork, loops)
    out = _RedundantConductor[]
    candidates = filter(l -> l.kind === :conductor && !isempty(l.bonds), loops)
    isempty(candidates) && return out
    (; passive, group, touched) = _ac_passive_groups(net, ideal)
    key(c) = (c.element, c.id, c.conductor)
    known = Set(key(c) for c in passive)
    for loop in candidates
        key(loop) in known || continue
        touched(key(loop)) <= 1 || continue
        push!(out, (; loop.element, loop.id, loop.conductor, loop.bonds, switches=String[]))
    end
    return _deciding_switches(net, ideal, out)
end

# A conductor that `fix_case` could remove, see `_ac_redundant_ideal_conductors`.
const _RedundantConductor = @NamedTuple{element::String, id::String, conductor::Int,
                                        bonds::Vector{String}, switches::Vector{String}}

# The decoupled ideal conductors `passive`, grouped where they meet at a terminal that
# nothing else is attached to. `group(key)` names the group of a conductor and
# `touched(key)` counts the sets of terminals at one voltage (through bonds and perfect
# earths) at which that group meets the rest of the network.
function _ac_passive_groups(net::Dict{String,Any}, ideal::_IdealNetwork)
    number(node) = _node_number!(ideal.x, node...)
    earth = Int32(0)                     # no node has this number
    level = _DisjointSets{Int32}()       # equal through bonds and perfect earths
    foreach(t -> _ds_union!(level, t, earth), ideal.earthed)
    for bond in _ac_regulator_bonds(net)
        _ds_union!(level, number(bond.from), number(bond.to))
    end
    passive = _ac_decoupled_ideal_conductors(net, ideal)
    attached = _ac_attached_terminals(net, ideal, passive)
    groups = _DisjointSets{Any}()
    key(c) = (c.element, c.id, c.conductor)
    for c in passive, t in (c.from, c.to)
        t in attached || _ds_union!(groups, key(c), t)
    end
    touches = Dict{Any,Set{Int32}}()
    for c in passive, t in (c.from, c.to)
        t in attached || continue
        push!(get!(touches, _ds_find!(groups, key(c)), Set{Int32}()), _ds_find!(level, t))
    end
    return (; passive, group = k -> _ds_find!(groups, k),
            touched = k -> length(get(touches, _ds_find!(groups, k), ())))
end

"""
    _deciding_switches(net, ideal, conductors) -> Vector{_RedundantConductor}

`conductors` with `switches` filled in: the ids of the switches, other than the
conductor's own, whose states decide whether the conductor may be left out.

The two states to look at are the extremes. Both conditions for the removal are
monotone in the set of closed switches:

- *Every other switch open.* The conductor must still repeat what bonds, zero-impedance
  lines, fixed terminals and the other poles of its own switch state. They hold in every
  state in which the conductor exists, so its voltage row is then dependent in every
  state, and leaving it out never lets a terminal float. Otherwise a closed switch of the
  conductor's group supplies the relation, and opening it changes the answer.
- *Every other switch closed.* The conductor's group must still touch one voltage level
  only. Closing a switch can only enlarge the group, so the conductor then carries no
  current in any state. Otherwise an open switch can connect something within the loop.

The conductor's own switch does not count: open, it has no pole in either case.
"""
function _deciding_switches(net, ideal, conductors)
    key(c) = (c.element, c.id, c.conductor)
    gone = Set(key(c) for c in conductors)
    fixed = _DisjointSets{Int32}()
    join!(sets, a, b) = _ds_union!(sets, _ds_find!(fixed, a), _ds_find!(fixed, b))
    foreach(t -> _ds_union!(fixed, t, Int32(0)), ideal.references)
    for bond in _ac_regulator_bonds(net)
        _ds_union!(fixed, _node_number!(ideal.x, bond.from...), _node_number!(ideal.x, bond.to...))
    end
    poles = Dict{String,Vector{_IdealConductor}}()
    for c in ideal.conductors
        key(c) in gone && continue
        c.element == "line" ? _ds_union!(fixed, c.from, c.to) :
            push!(get!(() -> _IdealConductor[], poles, c.id), c)
    end
    ends = Dict(key(c) => (c.from, c.to) for c in ideal.conductors if key(c) in gone)
    function holds_open(c)
        a, b = ends[key(c)]
        own = _DisjointSets{Int32}()
        c.element == "switch" && foreach(p -> join!(own, p.from, p.to), get(poles, c.id, ()))
        return _ds_find!(own, _ds_find!(fixed, a)) == _ds_find!(own, _ds_find!(fixed, b))
    end
    is_open(id) = _open_ac_switch(net["switch"][id])
    closed = copy(net)
    closed["switch"] = Dict{String,Any}(id => sw isa AbstractDict && _open_ac_switch(sw) ?
        merge(sw, Dict{String,Any}("open_switch" => false)) : sw for (id, sw) in get(net, "switch", Dict()))
    (; passive, group, touched) = _ac_passive_groups(closed, _IdealNetwork(closed))
    return map(conductors) do c
        open_ok, closed_ok = holds_open(c), touched(key(c)) <= 1
        open_ok && closed_ok && return c
        members = unique(p.id for p in passive if p.element == "switch" && p.id != c.id &&
                         group(key(p)) == group(key(c)))
        merge(c, (; switches=sort!(filter(id -> is_open(id) ? !closed_ok : !open_ok, members))))
    end
end

"""
    _ac_redundant_ideal_conductors(net, ideal=_IdealNetwork(net), loops=_ac_ideal_loops(net, ideal)) -> Vector{_RedundantConductor}

The conductors reported by `_ac_ideal_loops` that change nothing in the present switch
states, each as `(element, id, conductor, bonds, switches)`:
those between two earthed terminals, with `bonds` empty, and those that only
repeat a regulator bond (`_ac_bonded_ideal_conductors`). `fix_case` removes the ones
with empty `switches` (pass "remove earthed ideal conductors"); for the others the
listed switches decide (`_deciding_switches`). A reported conductor
repeats what the other ideal elements state, so removing any of them leaves
every terminal its voltage reference, and the loops that are left, and their
reports, do not change.
"""
function _ac_redundant_ideal_conductors(net::Dict{String,Any}, ideal::_IdealNetwork=_IdealNetwork(net),
                                        loops=_ac_ideal_loops(net, ideal))
    earthed = _RedundantConductor[(; c.element, c.id, c.conductor, bonds=String[], switches=String[])
               for c in _ac_earthed_ideal_conductors(net, ideal)]
    seen = Set((c.element, c.id, c.conductor) for c in earthed)
    append!(earthed, filter(c -> !((c.element, c.id, c.conductor) in seen),
                            _ac_bonded_ideal_conductors(net, ideal, loops)))
end
