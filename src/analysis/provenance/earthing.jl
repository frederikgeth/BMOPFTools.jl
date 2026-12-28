# analysis/provenance/earthing.jl
#
# What the earthing analyses read of a network, on `NetworkTables`: the ties of
# terminals to the ground reference, the neutral of each bus and the conductors
# between terminals. Buses and nodes are the numbers of `_Numbers`, so names that the
# case does not declare take part too.
#
# The rules for transformers and voltage sources read records, which are written for
# those elements alone when there is no dictionary.
#
# PSK-000002: exact reference constraints, finite electrode impedances and conductor
# incidence are separate observations. No protective-earth assets are present in this
# model, so these observations do not classify TT/TN/IT systems.

# An element that ties a node to the reference, as `earth_points` lists it.
const _TieSource = @NamedTuple{kind::String, id::String, extra::NamedTuple}

# The ties of one node, in parallel: a perfect one decides, finite admittances add.
mutable struct _EarthTie
    perfect::Bool
    y::ComplexF64
    const sources::Vector{_TieSource}
end

# One conductor between two nodes: a conductor of a line (the self term of its series
# impedance), a pole of a closed switch (zero) or the shared neutral bushing of a
# line-to-neutral autotransformer (zero). `known` is false where the line has no usable
# impedance.
struct _ConductorEdge
    a::Int32
    b::Int32
    z::ComplexF64
    known::Bool
end

struct _Earthing
    tp::_Topology
    x::_Numbers
    records::Dict{String,Any}           # with at least the transformers and sources
    transformers::Vector{NamedTuple}    # their connection records
    neutral::Vector{Int32}              # the neutral of each bus, 0 without one
    bus_grounded::Set{Int32}            # nodes in `perfectly_grounded_terminals`
    ties::Dict{Int32,_EarthTie}
    # Magnitude of the impedance to earth: the smallest of a perfect tie, the shunts in
    # parallel and each transformer neutral. Unlike `ties`, it leaves out the neutral of
    # a source bus that the source does not name.
    ohm::Dict{Int32,Float64}
    unassessed::Set{Int32}              # see `_unassessed_nodes!`
    conductors::Vector{_ConductorEdge}
end

# Computed once per analysis run.
_earthing(net::Dict{String,Any})::_Earthing =
    _memoized(() -> _Earthing(_topology(net), net), :earthing, net)
_earthing(t::NetworkTables) = _Earthing(_topology(t), _earthing_records(t))

function _earthing_records(t::NetworkTables)
    net = _TransformerRecords(t).net
    sources = _write_records(t, :voltage_source, t.voltage_source)
    net["voltage_source"] = Dict{String,Any}(zip(t.voltage_source.id, sources))
    return net
end

function _Earthing(tp::_Topology, records)
    x = _Numbers(tp.t)
    transformers = NamedTuple[r for r in _connection_records(records) if r.kind == "transformer"]
    e = _Earthing(tp, x, records, transformers, _neutral_nodes(x, tp), Set{Int32}(),
                  Dict{Int32,_EarthTie}(), Dict{Int32,Float64}(), Set{Int32}(), _ConductorEdge[])
    _collect_ties!(e)
    _unassessed_nodes!(e)
    _collect_conductors!(e)
    return e
end

# The voltage sources that are objects on a named bus: `(id, bus name, record)`.
function _source_records(e::_Earthing)
    sources = get(e.records, "voltage_source", Dict())
    [(id, String(vs["bus"]), vs) for (id, vs) in sort!(collect(sources); by=first)
     if vs isa AbstractDict && get(vs, "bus", nothing) isa AbstractString]
end

# ── Neutrals and maps ────────────────────────────────────────────────────────

function _neutral_nodes(x::_Numbers, tp::_Topology)
    t = tp.t
    neutral = zeros(Int32, length(t.bus.id))
    if tp.case === nothing
        for b in eachindex(neutral), n in bus_nodes(t, b)
            neutral[b] == 0 && t.node.role[n] == NEUTRAL && (neutral[b] = n)
        end
    else
        # A case built in memory may name its neutrals in ways that only parsing
        # turns into the roles of the tables.
        labels = tp.roles === nothing ? nothing : tp.roles.neutral
        neutral_of = _bus_neutral_map(get(tp.case, "bus", Dict()), labels)
        for (b, id) in enumerate(t.bus.id)
            label = neutral_of[id]
            label === nothing || (neutral[b] = _node_number!(x, id, label))
        end
    end
    return neutral
end

# 0 also for a bus that the case does not declare.
_neutral(e::_Earthing, bus) = 0 < bus <= length(e.neutral) ? e.neutral[bus] : Int32(0)

# The nodes of a terminal map on bus number `bus`, or `nothing` when it is not a list of names.
function _named_map!(x::_Numbers, kind::Symbol, i, key, nodes, bus)
    given = _given(x.t, kind, i, key)
    given === nothing || _index_strings(given) || return nothing
    return _map_numbers!(x, kind, i, key, nodes, bus)
end
_named_map!(x::_Numbers, bus::AbstractString, map) =
    Int32[_node_number!(x, String(bus), String(label)) for label in map]

# The two ends of the lines and closed switches, `f(kind, row, from, to, map_from, map_to)`
# with bus numbers and nodes, for each branch between two named buses. A map that is not
# a list of names is `nothing`.
function _each_branch(f::F, x::_Numbers) where {F}
    t = x.t
    _require_switch_states(t)
    for (kind, table) in ((:line, t.line), (:switch, t.switch)), i in eachindex(table.id)
        kind === :switch && t.switch.open_switch[i] === true && continue
        from = _bus_number!(x, kind, i, "bus_from", table.bus_from[i])
        to = _bus_number!(x, kind, i, "bus_to", table.bus_to[i])
        from == 0 || to == 0 || f(kind, i, from, to,
            _named_map!(x, kind, i, "terminal_map_from", table.terminal_map_from[i], from),
            _named_map!(x, kind, i, "terminal_map_to", table.terminal_map_to[i], to))
    end
end

# The buses, by number, at the ends of a line or closed switch that joins two terminals
# with a neutral label. A label on the bus alone does not establish a conductor.
function _neutral_branch_ends(x::_Numbers, roles)
    out = Set{Int32}()
    roles === nothing && return out
    pool = x.t.node.terminal.pool
    in_pool = Bool[label in roles.neutral for label in pool]
    code = x.t.node.terminal.code
    neutral(n) = n <= length(code) ? in_pool[code[n]] : last(_node_name(x, n)) in roles.neutral
    _each_branch(x) do _, _, from, to, map_from, map_to
        map_from !== nothing && map_to !== nothing && length(map_from) == length(map_to) || return
        any(k -> neutral(map_from[k]) && neutral(map_to[k]), eachindex(map_from)) && push!(out, from, to)
    end
    return out
end
_neutral_branch_buses(net) = (x = _Numbers(_topology_tables(net));
    Set{String}(x.bus_names[b] for b in _neutral_branch_ends(x, _index_roles(net))))

# ── Ties to the reference ────────────────────────────────────────────────────

function _tie!(e::_Earthing, node, kind, id, extra=(;); perfect::Bool=false, y=0.0im)
    tie = get!(() -> _EarthTie(false, 0.0im, _TieSource[]), e.ties, node)
    tie.perfect |= perfect
    tie.y += y
    push!(tie.sources, (; kind, id, extra))
    return nothing
end
_lower_ohm!(e::_Earthing, node, ohm) = (e.ohm[node] = min(get(e.ohm, node, Inf), ohm); nothing)

# Every one-terminal tie. The order of the element kinds is the order in which a point
# lists its sources.
function _collect_ties!(e::_Earthing)
    (; tp, x) = e
    t = tp.t
    for (b, id) in enumerate(t.bus.id)
        for n in _grounded_nodes!(x, b)
            _tie!(e, n, "bus", id; perfect=true)
            push!(e.bus_grounded, n)
            _lower_ohm!(e, n, 0.0)
        end
    end
    for (id, bus, vs) in _source_records(e)
        map = get(vs, "terminal_map", String[]); magnitude = get(vs, "v_magnitude", [])
        _index_strings(map) && magnitude isa AbstractVector || continue
        named = _named_map!(x, bus, map)
        held = Int32[n for (n, v) in zip(named, magnitude) if v isa Real && iszero(v)]
        for n in held
            _tie!(e, n, "voltage_source", id; perfect=true)
            _lower_ohm!(e, n, 0.0)
        end
        # The solver holds the neutral of a source bus at the reference, also when the
        # source lists only its phase terminals.
        neutral = _source_bus_neutral(tp, x, _bus_number!(x, bus))
        neutral == 0 || neutral in held ||
            _tie!(e, neutral, "voltage_source", id, (; pinned_neutral=true); perfect=true)
    end
    _collect_shunt_ties!(e)
    for tie in _transformer_neutral_ties(e.records)
        n = _node_number!(x, tie.bus, tie.terminal)
        _tie!(e, n, "transformer", tie.id, (; tie.subtype, tie.side);
              perfect=tie.solid, y=tie.solid ? 0.0im : inv(tie.z))
        _lower_ohm!(e, n, tie.solid ? 0.0 : abs(tie.z))
    end
    # A node whose finite admittances cancel exactly carries no tie.
    filter!(p -> p.second.perfect || abs(p.second.y) > 0, e.ties)
    return e
end

# The terminals in `perfectly_grounded_terminals` of a bus.
function _grounded_nodes!(x::_Numbers, b)
    t = x.t
    given = _given(t, :bus, b, "perfectly_grounded_terminals")
    given === nothing && return Int32[n for n in bus_nodes(t, b) if t.node.grounded[n]]
    return _index_strings(given) ? _named_map!(x, t.bus.id[b], given) : Int32[]
end

# The neutral of the bus of a voltage source, 0 without one.
function _source_bus_neutral(tp::_Topology, x::_Numbers, bus)
    (; t, case, roles) = tp
    (roles === nothing || bus > length(t.bus.id)) && return Int32(0)
    if case === nothing
        nodes = bus_nodes(t, bus)
        k = findfirst(n -> t.node.role[n] == NEUTRAL, nodes)
        return k === nothing ? Int32(0) : Int32(nodes[k])
    end
    label = _declared_bus_neutral(roles, case["bus"][t.bus.id[bus]])
    return label === nothing ? Int32(0) : _node_number!(x, t.bus.id[bus], String(label))
end

function _collect_shunt_ties!(e::_Earthing)
    t = e.tp.t
    admittance = Dict{Int32,ComplexF64}()
    for (i, id) in enumerate(t.shunt.id)
        nodes = _shunt_nodes!(e, i)
        nodes !== nothing && length(nodes) == 1 || continue
        y = _one_terminal_admittance(e.tp, i)
        isfinite(abs(y)) && abs(y) > 0 || continue
        _tie!(e, nodes[1], "shunt", id; y)
        admittance[nodes[1]] = get(admittance, nodes[1], 0.0im) + y
    end
    for (n, y) in admittance
        abs(y) > 0 && _lower_ohm!(e, n, abs(1 / y))
    end
end

function _shunt_nodes!(e::_Earthing, i)
    shunt = e.tp.t.shunt
    bus = _bus_number!(e.x, :shunt, i, "bus", shunt.bus[i])
    bus == 0 ? nothing : _named_map!(e.x, :shunt, i, "terminal_map", shunt.terminal_map[i], bus)
end

# G_1_1 + j·B_1_1 of a shunt; not finite when it cannot be read.
function _one_terminal_admittance(tp::_Topology, i)
    shunt = tp.t.shunt
    # A fault in another entry must not hide this one.
    faulty = tp.case !== nothing && haskey(tp.t.extras, (:shunt, Int32(i)))
    record = faulty ? tp.case["shunt"][shunt.id[i]] : nothing
    first_entry(M) = isempty(M) ? 0.0 : M[1, 1]
    g, b = record === nothing ? (first_entry(shunt.G[i]), first_entry(shunt.B[i])) :
        (get(record, "G_1_1", 0.0), get(record, "B_1_1", 0.0))
    return g isa Real && b isa Real ? complex(Float64(g), Float64(b)) : complex(NaN)
end

# Terminals whose connection to earth the scalar reading of `ties` does not assess: those
# of a shunt with more than one terminal, and of a winding side with an internal neutral
# impedance. They may carry a conductive path, so a missing one is not concluded there.
function _unassessed_nodes!(e::_Earthing)
    for i in eachindex(e.tp.t.shunt.id)
        nodes = _shunt_nodes!(e, i)
        nodes !== nothing && length(nodes) > 1 && union!(e.unassessed, nodes)
    end
    for record in e.transformers, end_ in _connection_endpoints(record)
        end_.raw isa AbstractDict && end_.bus isa AbstractString && _index_strings(end_.map) || continue
        keys = end_.winding === nothing ? ("r_neutral_$(end_.side)", "x_neutral_$(end_.side)") :
            ("r_neutral", "x_neutral")
        any(k -> haskey(end_.raw, k) && end_.raw[k] != 0, keys) &&
            union!(e.unassessed, _named_map!(e.x, end_.bus, end_.map))
    end
    return e
end

# ── Conductors ───────────────────────────────────────────────────────────────

function _collect_conductors!(e::_Earthing)
    (; tp, x) = e
    edges = e.conductors
    _each_branch(x) do kind, i, _, _, map_from, map_to
        map_from !== nothing && map_to !== nothing && length(map_from) == length(map_to) || return
        z = kind === :line ? _self_impedances(tp, i) : nothing
        for k in eachindex(map_from)
            known = kind === :switch || (k <= length(z) && isfinite(abs(z[k])))
            push!(edges, _ConductorEdge(map_from[k], map_to[k],
                                        known && kind === :line ? z[k] : 0.0im, known))
        end
    end
    tp.roles === nothing && return edges
    for record in e.transformers
        record.subtype == "single_phase_autotransformer" || continue
        ends = _connection_endpoints(record)
        length(ends) == 2 && all(s -> s.bus isa AbstractString && _index_strings(s.map), ends) || continue
        at = [findfirst(in(tp.roles.neutral), s.map) for s in ends]
        any(isnothing, at) && continue
        a, b = (_node_number!(x, String(s.bus), String(s.map[k])) for (s, k) in zip(ends, at))
        push!(edges, _ConductorEdge(a, b, 0.0im, true))
    end
    return edges
end

# The row of the impedance table that a line uses and its scale (`_line_impedance`),
# `(row, scale, nothing)`, or `(0, 0.0, record)` for a line of a case with faulty data,
# which the rules for records judge.
_line_source(tp::_Topology, i) = _line_source(tp.t, tp.case, i)
function _line_source(t::NetworkTables, case, i)
    (; line, extras) = t
    len = line.length[i]
    usable = !isdeclared(len) || (isfinite(len) && len >= 0)
    faulty = !usable || haskey(extras, (:line, Int32(i))) ||
        any(row -> row != 0 && haskey(extras, (:impedance, row)), (line.inline[i], line.linecode[i]))
    case !== nothing && faulty && return Int32(0), 0.0, case["line"][line.id[i]]
    usable || return Int32(0), 0.0, nothing
    return _line_impedance(t, i)..., nothing
end

# What a rule for one line gives, or `nothing` where its data is malformed.
function _unless_malformed(f)
    try
        f()
    catch err
        err isa ArgumentError || err isa MethodError || err isa BoundsError || rethrow()
        nothing
    end
end
function _linecode_records(tp::_Topology)
    linecodes = get(tp.case, "linecode", nothing)
    linecodes isa AbstractDict ? linecodes : Dict{String,Any}()
end

# The self terms of the series impedance of a line, none when it is not usable.
function _self_impedances(tp::_Topology, i)::Vector{ComplexF64}
    row, len, record = _line_source(tp, i)
    if record isa Dict{String,Any}
        Z = _unless_malformed(() -> first(_line_z_complex(record, _linecode_records(tp))))
        return Z === nothing ? ComplexF64[] : ComplexF64[Z[k, k] for k in axes(Z, 1)]
    end
    row == 0 && return ComplexF64[]
    R, X = tp.t.impedance.R_series[row], tp.t.impedance.X_series[row]
    isempty(R) || isempty(X) || size(R) == size(X) || return ComplexF64[]
    diagonal(M, k) = isempty(M) ? 0.0 : M[k, k] * len
    return ComplexF64[complex(diagonal(R, k), diagonal(X, k)) for k in 1:max(size(R, 1), size(X, 1))]
end

# The susceptance to earth at each end of a line that a common shift of the phase
# voltages sees (3ωC0): the row sums of its phase conductors. `is_phase[k]` says whether
# conductor `k` is one.
function _phase_susceptances(tp::_Topology, i, is_phase)::NTuple{2,Float64}
    row, len, record = _line_source(tp, i)
    function of_phases(B)
        m = min(length(is_phase), size(B, 1))
        total = 0.0
        for a in 1:m, b in 1:m
            is_phase[a] && (total += B[a, b])
        end
        return isfinite(total) ? total : 0.0
    end
    if record isa Dict{String,Any}
        blocks = _unless_malformed(() -> _line_shunt_complex(record, _linecode_records(tp)))
        return map(Y -> Y === nothing ? 0.0 : of_phases(imag(Y)), something(blocks, (nothing, nothing)))
    end
    row == 0 && return (0.0, 0.0)
    return map((tp.t.impedance.B_from[row], tp.t.impedance.B_to[row])) do B
        isempty(B) ? 0.0 : of_phases(B .* len)
    end
end
