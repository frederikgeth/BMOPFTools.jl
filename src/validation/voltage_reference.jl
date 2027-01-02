# validation/voltage_reference.jl
#
# Which conductors the model ties to the voltage reference. The integrity
# check's island test and its conductor-group test both read
# `_conductor_reference`, so they cannot disagree about what a reference is.
#
# Each element type has its own `_reference_<kind>!` function. Each one adds
# two kinds of evidence to a `_ReferenceTies`: ties, which fix the voltage
# difference between two (bus, terminal) nodes, and earths, which fix a node to
# the reference. Every rule reads the element the way the solver's builder
# does; the comments on each function name that builder.
#
# The rules run on `NetworkTables`, where nodes are the numbers of `_Numbers`. Lines,
# switches, shunts and loads are read from the columns. The other kinds, and elements
# with faulty data, are read from records.

"""
    _unreferenced_conductor_groups(net) -> Vector{Vector{Tuple{String,String}}}

Conductor groups that no element ties to the voltage reference.

A bus-level island test is not enough: an earth shunt on a separately carried
neutral says nothing about delta-connected phases that no element connects to
that neutral. The phases can then shift together without changing any equation.

A *conductor group* is a set of `(bus, terminal)` nodes joined by elements that
fix voltage differences between them: a line or closed switch conductor, a
mutual line-shunt entry, the two ends of an active load, generator or IBR coil
(nonzero demand; bounds and ratings that do not force zero current), the
terminal pairs a capacitor stamps, two shunt terminals with a nonzero
admittance entry between them,
the terminals of one transformer winding side (both sides for the galvanically
continuous subtypes). A group is referenced when one of its nodes is tied to
earth: a perfectly grounded terminal, a voltage-source terminal or the neutral
of a source bus, a shunt or stamped line-shunt row with a nonzero sum, a WYE
capacitor with no neutral in its map, a
transformer neutral impedance, or a coil written against earth (WYE or
one-terminal SINGLE_PHASE with no neutral in its map) whose power is given: a
load coil with nonzero demand, a generator coil with fixed, nonzero output. Declared terminals that no element
touches are not groups (they are `W.INT.UNUSED_BUS_TERMINAL`).
"""
_unreferenced_conductor_groups(net) = _conductor_reference(net).groups

# ── Evidence accumulator ─────────────────────────────────────────────────────

const _RefNode = Tuple{String,String}

# A coil whose power is given as a function of its voltage, by a law other than a
# constant impedance. `to` is `nothing` for a return to earth.
const _PowerCoil = @NamedTuple{kind::Symbol, id::String, k::Int, from::_RefNode,
                               to::Union{_RefNode,Nothing}}

struct _ReferenceTies
    tp::_Topology
    x::_Numbers
    records::Dict{String,Any}           # with at least the kinds in `_REFERENCE_RECORDS`
    neutral_labels::Union{Nothing,Set{String}}  # as the solver resolves them
    # Per node. `parent` is the union-find of `_join!`; `touched` says whether any
    # element is evidence about the node at all.
    parent::Vector{Int32}
    touched::Vector{Bool}
    earthed::Vector{Bool}
    # Filled only for multipliers (see `_reference_ties`). `to` is 0 for earth.
    power_coils::Vector{@NamedTuple{kind::Symbol, id::String, k::Int, from::Int32, to::Int32}}
end

function _ReferenceTies(tp::_Topology)
    n = length(tp.t.node.terminal)
    # The roles are absent where one bus is malformed; the labels may still be known.
    labels = tp.roles !== nothing ? tp.roles.neutral : tp.case === nothing ? nothing :
        try _neutral_labels(tp.case) catch; nothing end
    _ReferenceTies(tp, _Numbers(tp.t), @something(tp.case, _reference_records(tp.t)), labels,
                   collect(Int32, 1:n), fill(false, n), fill(false, n), [])
end

# The kinds whose rules read records, written for those elements alone.
const _REFERENCE_RECORDS = (:capacitor, :ibr, :generator, :control_profile)
function _reference_records(t::NetworkTables)
    net = merge!(_TransformerRecords(t).net, t.document)
    for kind in _REFERENCE_RECORDS
        table = getfield(t, kind)
        net[String(kind)] = Dict{String,Any}(zip(table.id, _write_records(t, kind, table)))
    end
    for b in t.ibr.bus
        get!(() -> _write_terminals!(Dict{String,Any}(), t.node, bus_nodes(t, b)), net["bus"], t.bus.id[b])
    end
    return net
end

function _touch!(ev::_ReferenceTies, n)
    while length(ev.parent) < n                 # a node that the case does not declare
        push!(ev.parent, length(ev.parent) + 1); push!(ev.touched, false); push!(ev.earthed, false)
    end
    ev.touched[n] = true
    return nothing
end
_tie!(ev::_ReferenceTies, a, b) = (_touch!(ev, a); _touch!(ev, b); _join!(ev.parent, a, b); nothing)
_earth!(ev::_ReferenceTies, n) = (_touch!(ev, n); ev.earthed[n] = true; nothing)
# Every terminal of one map, tied together.
_tie_all!(ev::_ReferenceTies, nodes) = foreach(n -> _tie!(ev, nodes[1], n), nodes)
function _power_coil!(ev::_ReferenceTies, kind, id, k, from, to)
    _touch!(ev, from)
    to == 0 || _touch!(ev, to)
    push!(ev.power_coils, (; kind, id, k, from, to))
    return nothing
end

# The number of the bus of an element, and the nodes of its terminal map or `nothing`
# where it has no bus or no list of names.
function _bus_and_nodes!(ev::_ReferenceTies, kind::Symbol, table, i, side="")
    bus = _bus_number!(ev.x, kind, i, "bus$side", getfield(table, Symbol("bus", side))[i])
    return bus, bus == 0 ? nothing : _given_nodes!(ev.x, kind, i, "terminal_map$side",
        getfield(table, Symbol("terminal_map", side))[i], bus)
end
# As `_named_map!`, but `nothing` for an absent map.
_given_nodes!(x::_Numbers, kind::Symbol, i, key, nodes, bus) =
    isempty(nodes) && _given(x.t, kind, i, key) === nothing ? nothing :
        _named_map!(x, kind, i, key, nodes, bus)

# The record of an element that its columns do not show in full, or `nothing`.
_faulty_record(tp::_Topology, kind::Symbol, id, i) =
    tp.case !== nothing && haskey(tp.t.extras, (kind, Int32(i))) ? tp.case[String(kind)][id] : nothing

# The same evidence by names, which the solver extension reads and adds to.
struct _ReferenceEvidence
    conductors::_DisjointSets{_RefNode}
    earthed::Set{_RefNode}
    power_coils::Vector{_PowerCoil}
end

function _ReferenceEvidence(ev::_ReferenceTies)
    name(n) = _node_name(ev.x, n)
    out = _ReferenceEvidence(_DisjointSets{_RefNode}(), Set{_RefNode}(), _PowerCoil[])
    for n in findall(ev.touched)
        _ref_tie!(out, name(n), name(_place_root(ev.parent, n)))
        ev.earthed[n] && push!(out.earthed, name(n))
    end
    for c in ev.power_coils
        push!(out.power_coils, (; c.kind, c.id, c.k, from=name(c.from), to=c.to == 0 ? nothing : name(c.to)))
    end
    return out
end

_ref_strings(tm) = tm isa AbstractVector && all(x -> x isa AbstractString, tm)
_ref_tie!(ev::_ReferenceEvidence, a::_RefNode, b::_RefNode) = (_ds_union!(ev.conductors, a, b); nothing)
function _ref_earth!(ev::_ReferenceEvidence, bus, t)
    n = (String(bus), string(t))
    _ds_find!(ev.conductors, n)
    push!(ev.earthed, n)
    nothing
end
_ref_table(net, key) = (v = get(net, key, nothing); v isa AbstractDict ? v : Dict{String,Any}())

# ── Admittance blocks: row sums to earth and couplings between terminals ─────

# Relative tolerance, against the block's largest entry, below which a row sum
# or an off-diagonal entry is read as zero.
const _EARTH_TIE_RTOL = 1e-9

# Scale for the tests below, or `nothing` when the block ties nothing at all
# (a non-finite entry, or every entry zero).
function _admittance_scale(Y)
    all(isfinite, Y) || return nothing
    scale = maximum(abs, Y; init=0.0)
    scale > 0 ? scale : nothing
end
# Row `i` has a path to earth: its entries do not cancel.
_row_earths(Y, i, scale)::Bool = abs(sum(Y[i, :])) > _EARTH_TIE_RTOL * scale
# Entry `(i, j)` couples terminal `i` to terminal `j`.
_entry_couples(Y, i, j, scale)::Bool = abs(Y[i, j]) > _EARTH_TIE_RTOL * scale

# What the leading `n × n` admittances of a block stamp: the conductors with a path to
# earth and the coupled pairs. An absent entry is zero. `symmetric = false` reads only
# the upper triangle (line shunts, which the builders stamp symmetrically); `true`
# couples on either triangle (shunts, whose G and B keys may be written on one side only).
struct _AdmittancePattern
    earthed::Vector{Int}
    coupled::Vector{Tuple{Int,Int}}
end
_AdmittancePattern() = _AdmittancePattern(Int[], Tuple{Int,Int}[])
function _admittance_pattern(Y, n; symmetric::Bool)
    out = _AdmittancePattern()
    Y = _zero_padded_block(Y, n)
    scale = _admittance_scale(Y)
    scale === nothing && return out
    for i in 1:n
        _row_earths(Y, i, scale) && push!(out.earthed, i)
        for j in i+1:n
            (_entry_couples(Y, i, j, scale) || (symmetric && _entry_couples(Y, j, i, scale))) &&
                push!(out.coupled, (i, j))
        end
    end
    return out
end
function _stamp!(ev::_ReferenceTies, nodes, pattern::_AdmittancePattern)
    foreach(i -> _earth!(ev, nodes[i]), pattern.earthed)
    foreach(((i, j),) -> _tie!(ev, nodes[i], nodes[j]), pattern.coupled)
end

# ── Coil activity: does a coil carry current at some voltage? ────────────────

_ref_number(v, k) = v isa AbstractVector && k <= length(v) && v[k] isa Real && isfinite(v[k]) ? Float64(v[k]) : nothing

# A load coil carries current when its demand is nonzero.
_load_coil_active(p_nom, q_nom) = k -> (p = _ref_number(p_nom, k); q = _ref_number(q_nom, k);
                             (p !== nothing && !iszero(p)) || (q !== nothing && !iszero(q)))

# A dispatchable coil (generator or IBR) is forced to zero current when its
# P and Q bounds are both pinned at zero, or when a rating leaves it no
# room at all: an apparent-power or current limit of zero. `whole` reads a
# rating as one number for the device (a single-coil unit, whose current
# is limited by the tightest of its entries).
function _coil_forced_to_zero(c, k; whole::Bool=false)
    pinned(lo, hi) = (a = _ref_number(get(c, lo, nothing), k); b = _ref_number(get(c, hi, nothing), k);
                      a !== nothing && b !== nothing && iszero(a) && iszero(b))
    pinned("p_min", "p_max") && pinned("q_min", "q_max") && return true
    for key in ("s_max", "i_max")
        v = get(c, key, nothing)
        if v isa Real
            isfinite(v) && iszero(v) && return true
        elseif v isa AbstractVector && !isempty(v) && all(x -> x isa Real && isfinite(x), v)
            all(iszero, v) && return true
            whole && key == "i_max" && iszero(minimum(v)) && return true
            !whole && k <= length(v) && iszero(v[k]) && return true
            length(v) == 1 && iszero(v[1]) && return true
        end
    end
    false
end
_generator_coil_active(c) = k -> !_coil_forced_to_zero(c, k)

# A coil written against EARTH is a reference only when its power is given:
# a load always is; a generator only when both P and Q are fixed (and not
# both zero). With a dispatch range, a common shift of the terminal
# voltages is absorbed by the output instead of being pinned.
function _generator_coil_pins(c)
    fixed(lo, hi, k) = (a = _ref_number(get(c, lo, nothing), k); b = _ref_number(get(c, hi, nothing), k);
                        a !== nothing && b !== nothing && a == b ? a : nothing)
    k -> (p = fixed("p_min", "p_max", k); q = fixed("q_min", "q_max", k);
          p !== nothing && q !== nothing && !(iszero(p) && iszero(q)))
end

# ── One function per element type ────────────────────────────────────────────

function _reference_buses!(ev::_ReferenceTies)
    for b in eachindex(ev.tp.t.bus.id)
        foreach(n -> _earth!(ev, n), _grounded_nodes!(ev.x, b))
    end
end

function _reference_voltage_sources!(ev::_ReferenceTies)
    sources = ev.tp.t.voltage_source
    for i in eachindex(sources.id)
        bus, nodes = _bus_and_nodes!(ev, :voltage_source, sources, i)
        nodes === nothing && continue
        foreach(n -> _earth!(ev, n), nodes)
        # The solver pins the neutral of a source bus to the reference.
        neutral = _source_bus_neutral(ev.tp, ev.x, bus)
        neutral == 0 || _earth!(ev, neutral)
    end
end

# Conductor k of `terminal_map_from` is conductor k of `terminal_map_to`.
# The Π-shunt blocks are read as `_line_yprim_block` builds them, and left out with
# `shunts=false`.
function _reference_lines!(ev::_ReferenceTies; shunts::Bool=true)
    (; line, impedance) = ev.tp.t
    # The tests of a pattern are relative, so it holds for every length.
    patterns = Dict{Tuple{Int32,Int},NTuple{2,_AdmittancePattern}}()
    for i in eachindex(line.id)
        _, from = _bus_and_nodes!(ev, :line, line, i, "_from")
        _, to = _bus_and_nodes!(ev, :line, line, i, "_to")
        (from === nothing || to === nothing) && continue
        n = min(length(from), length(to))
        row, len, record = _line_source(ev.tp, i)
        if record !== nothing
            if shunts && record isa Dict{String,Any} && _has_unknown_shunt(record, _linecode_records(ev.tp))
                # It may reach earth, so its conductors are not reported as floating.
                foreach(node -> _earth!(ev, node), Iterators.flatten((from, to)))
            end
            n, ends = _line_record_patterns(ev.tp, record, n)
        elseif row != 0
            R, X = impedance.R_series[row], impedance.X_series[row]
            if isempty(R) || isempty(X) || size(R) == size(X)
                series = max(size(R, 1), size(X, 1))
                series == 0 || (n = min(n, series))
                ends = !shunts || len == 0 ? nothing : get!(patterns, (row, n)) do
                    map(((impedance.G_from, impedance.B_from), (impedance.G_to, impedance.B_to))) do (G, B)
                        _admittance_pattern(_complex_block(G[row], B[row], n), n; symmetric=false)
                    end
                end
            else
                ends = nothing                      # malformed data ties nothing to earth
            end
        else
            ends = nothing
        end
        for k in 1:n
            _tie!(ev, from[k], to[k])
        end
        shunts && ends !== nothing || continue
        _stamp!(ev, from, ends[1]); _stamp!(ev, to, ends[2])
    end
end

# The number of conductors, at most `n`, and the patterns of the two shunts of a line
# that is read from its record.
function _line_record_patterns(tp::_Topology, record, n)
    record isa Dict{String,Any} || return n, nothing
    linecodes = _linecode_records(tp)
    try
        Z, nz = _line_z_complex(record, linecodes)
        Z === nothing || (n = min(n, nz))
        return n, map(_line_shunt_complex(record, linecodes)) do Y
            Y === nothing ? _AdmittancePattern() : _admittance_pattern(Y, n; symmetric=false)
        end
    catch
        return n, nothing                           # malformed data ties nothing to earth
    end
end

function _reference_switches!(ev::_ReferenceTies)
    switch = ev.tp.t.switch
    for i in eachindex(switch.id)
        switch.open_switch[i] === true && continue
        _, from = _bus_and_nodes!(ev, :switch, switch, i, "_from")
        _, to = _bus_and_nodes!(ev, :switch, switch, i, "_to")
        (from === nothing || to === nothing) && continue
        for k in 1:min(length(from), length(to))
            _tie!(ev, from[k], to[k])
        end
    end
end

# A capacitor ties exactly the terminal pairs its susceptance matrix stamps
# (`_cap_bmatrix`, the builder the solver uses): each phase to the neutral
# for WYE, the phase pairs for DELTA, the two terminals for SINGLE_PHASE.
# A WYE bank without a neutral in its map is a star grounded at earth: it earths
# each phase it stamps.
function _reference_capacitors!(ev::_ReferenceTies)
    capacitor = ev.tp.t.capacitor
    neutral_labels = _cap_neutral_labels(ev.records)
    for (i, id) in enumerate(capacitor.id)
        _, nodes = _bus_and_nodes!(ev, :capacitor, capacitor, i)
        record = nodes === nothing ? nothing : ev.records["capacitor"][id]
        record isa Dict{String,Any} || continue
        B = try _cap_bmatrix(record; neutral_labels)[2] catch; continue end
        _stamp!(ev, nodes, _admittance_pattern(B, length(nodes); symmetric=true))
    end
end

# IBR coils are read through the rules the solver builds them from
# (`_ibr_control_rules`): the coil terminal pairs by topology, the active
# control law after precedence, the droop bases, the DC coupling. A coil
# is left out only when those constraints PROVE it carries no current at
# any voltage (`_ibr_coil_states`): both its powers forced to zero. Every
# other coil ties its two terminals. A FOUR_LEG coil against earth (no
# neutral in the map) references its phase only when both its powers are
# fixed at one nonzero point, as for a generator.
#
# A record the rules cannot read is not a reason to report a floating
# conductor: all its terminals are then tied together.
#
# For multipliers, a coil with fixed power is recorded and any other ties nothing
# (see `_reference_ties`), unless `free_ties=true`.
function _reference_ibrs!(ev::_ReferenceTies; for_multipliers::Bool=false, free_ties::Bool=false)
    ibr = ev.tp.t.ibr
    isempty(ibr.id) && return
    profiles = _ref_table(ev.records, "control_profile")
    minimum_pf = try
        first(_power_factor_config_check!(ev.records, Finding[]))
    catch
        Dict{String,Any}()
    end
    for (i, id) in enumerate(ibr.id)
        bus, nodes = _bus_and_nodes!(ev, :ibr, ibr, i)
        (nodes === nothing || isempty(nodes)) && continue
        rules = try
            policy = minimum_pf isa AbstractDict ? get(minimum_pf, id, nothing) : nothing
            ev.neutral_labels === nothing ? nothing :
                _ibr_control_rules(ev.records["ibr"][id], profiles, ev.neutral_labels, policy)
        catch
            nothing
        end
        if rules === nothing
            length(nodes) > 1 && _tie_all!(ev, nodes)
            continue
        end
        node(label) = _node_number!(ev.x, ev.x.bus_names[bus], string(label))
        states = _ibr_coil_states(rules)
        for (k, (positive, reference)) in enumerate(rules.coils)
            states[k] === :zero && continue
            from = node(positive)
            to = reference === nothing ? Int32(0) : node(reference)
            if for_multipliers && (states[k] === :fixed || !free_ties)
                states[k] === :fixed && _power_coil!(ev, :ibr, id, k, from, to)
            elseif for_multipliers && to == 0
                _earth!(ev, from)
            elseif to != 0
                _tie!(ev, from, to)
            elseif states[k] === :fixed
                _earth!(ev, from)
            end
        end
    end
end

# A load or generator is a set of coils, read as the solver reads them:
#   SINGLE_PHASE, two terminals  one coil between them
#   DELTA                        one coil per phase pair (cyclic for three)
#   WYE / one-terminal           one coil per phase, to the neutral in the
#                                map, or to earth when the map holds none
#                                (the phase-to-reference voltage is used)
# A coil counts only where it contributes a voltage-dependent term. A coil
# that carries no current at any voltage neither ties its two ends together
# nor references anything: a load coil whose demand is zero, a generator
# coil whose bounds force both P and Q to zero.
#
# `f(k, from, to)` is called for each coil, with `to` 0 for earth.
function _each_coil(f, ev::_ReferenceTies, configuration, nodes)
    n = length(nodes)
    if configuration == "DELTA"
        n == 2 && f(1, nodes[1], nodes[2])
        n == 3 && foreach(k -> f(k, nodes[k], nodes[mod1(k + 1, 3)]), 1:3)
    elseif configuration == "SINGLE_PHASE" && n == 2
        f(1, nodes[1], nodes[2])
    else
        npos = _neutral_position(ev, nodes)
        for (idx, k) in enumerate(k for k in 1:n if k != npos)
            f(idx, nodes[k], npos === nothing ? Int32(0) : nodes[npos])
        end
    end
end
_neutral_position(ev::_ReferenceTies, nodes) = findfirst(nodes) do n
    label = last(_node_name(ev.x, n))
    ev.neutral_labels === nothing ? _is_convention_neutral(label) : label in ev.neutral_labels
end
_coil_configuration(record) = uppercase(string(get(record, "configuration", "WYE")))

_is_constant_power_load(load)::Bool = get(load, "model", "constant_power") == "constant_power"

# Whether coil `k` of a load follows a law other than a constant impedance.
function _load_coil_power_law(load, k)
    _is_constant_power_load(load) && return true
    laws = try
        (_ybl_component(load, ("alpha_z", "alpha_i", "alpha_p"), "gamma_p", 1.0, 1.0, k),
         _ybl_component(load, ("beta_z", "beta_i", "beta_p"), "gamma_q", 1.0, 1.0, k))
    catch
        return true
    end
    return !all(law -> iszero(law.cc) && iszero(law.cs) && law.nl === nothing, laws)
end

function _reference_loads!(ev::_ReferenceTies; for_multipliers::Bool=false)
    (; t) = ev.tp
    load = t.load
    for (i, id) in enumerate(load.id)
        _, nodes = _bus_and_nodes!(ev, :load, load, i)
        nodes === nothing && continue
        faulty = _faulty_record(ev.tp, :load, id, i)
        configuration, p, q = faulty === nothing ?
            (uppercase(something(load.configuration[i], "WYE")), load.p_nom[i], load.q_nom[i]) :
            (_coil_configuration(faulty), get(faulty, "p_nom", nothing), get(faulty, "q_nom", nothing))
        active = _load_coil_active(p, q)
        record = !for_multipliers ? nothing :
            ev.tp.case === nothing ? _write_row(t, :load, load, i) : ev.tp.case["load"][id]
        _each_coil(ev, configuration, nodes) do k, from, to
            active(k) || return
            for_multipliers && _load_coil_power_law(record, k) ? _power_coil!(ev, :load, id, k, from, to) :
                to == 0 ? _earth!(ev, from) : _tie!(ev, from, to)
        end
    end
end
function _reference_generators!(ev::_ReferenceTies; for_multipliers::Bool=false, free_ties::Bool=false)
    generator = ev.tp.t.generator
    for (i, id) in enumerate(generator.id)
        _, nodes = _bus_and_nodes!(ev, :generator, generator, i)
        nodes === nothing && continue
        record = ev.records["generator"][id]
        pins = _generator_coil_pins(record)
        active = for_multipliers && !free_ties ? pins : _generator_coil_active(record)
        _each_coil(ev, _coil_configuration(record), nodes) do k, from, to
            (to == 0 && !free_ties ? pins(k) : active(k)) || return
            for_multipliers && pins(k) ? _power_coil!(ev, :generator, id, k, from, to) :
                to == 0 ? _earth!(ev, from) : _tie!(ev, from, to)
        end
    end
end

# Only what the admittance matrix couples is tied: a nonzero entry
# between two terminals, and a nonzero row sum to earth. Listing a
# terminal in the map does not connect it to anything.
function _reference_shunts!(ev::_ReferenceTies)
    shunt = ev.tp.t.shunt
    for (i, id) in enumerate(shunt.id)
        _, nodes = _bus_and_nodes!(ev, :shunt, shunt, i)
        nodes === nothing && continue
        n = length(nodes)
        record = _faulty_record(ev.tp, :shunt, id, i)
        G, B = record === nothing ? (shunt.G[i], shunt.B[i]) : try
            map(("G_", "B_")) do prefix
                M = _pattern_keys_to_matrix(record, prefix)
                M === nothing ? zeros(0, 0) : M
            end
        catch
            continue
        end
        _stamp!(ev, nodes, _admittance_pattern(_complex_block(G, B, n), n; symmetric=true))
    end
end

# The terminals of one winding side are tied; the galvanically continuous
# subtypes also tie their two sides. A neutral impedance earths its terminal,
# unless `neutral_impedances=false`. With a list `coils`, a side that is one coil between
# two terminals is added to it instead of being tied.
function _reference_transformers!(ev::_ReferenceTies; neutral_impedances::Bool=true, coils=nothing)
    for record in _transformer_records(ev.records)
        ends = _connection_endpoints(record)
        nodes = [_endpoint_nodes!(ev, e) for e in ends]
        one_coil = coils !== nothing && record.subtype in ("single_phase", "center_tap", "n_winding")
        for (side, e) in zip(nodes, ends)
            if one_coil && length(side) == 2
                foreach(n -> _touch!(ev, n), side)
                push!(coils, (; kind=:transformer, id=String(record.id), record.subtype,
                              bus=String(e.bus), from=side[1], to=side[2]))
            elseif !isempty(side)
                _tie_all!(ev, side)
            end
        end
        record.subtype in GALVANIC_CONTINUOUS_SUBTYPES && length(ends) == 2 && !any(isempty, nodes) &&
            _tie!(ev, nodes[1][1], nodes[2][1])
    end
    neutral_impedances || return
    for (bus, terminal) in keys(_transformer_neutral_earthing(ev.records))
        _earth!(ev, _node_number!(ev.x, bus, terminal))
    end
end
_endpoint_nodes!(ev::_ReferenceTies, endpoint) =
    endpoint.bus isa AbstractString && _ref_strings(endpoint.map) ?
        _named_map!(ev.x, endpoint.bus, endpoint.map) : Int32[]

# Whether the coils of one winding are built between a phase and earth: a star
# winding with no neutral in its map, read as `_xfmr_winding_pairs` and
# `_nw_phase_terminals` read it for the solver.
function _winding_returns_to_earth(record, endpoint, neutral_labels)
    map = String.(endpoint.map)
    subtype = record.subtype
    if subtype in WINDING_LIST_SUBTYPES
        uppercase(string(get(endpoint.raw, "configuration", "WYE"))) == "DELTA" && return false
        return _nw_phase_terminals(map)[2] === nothing
    end
    star = subtype in ("single_phase", "single_phase_autotransformer") ||
        (subtype == "wye_delta" && endpoint.side == "from") ||
        (subtype == "delta_wye" && endpoint.side == "to")
    star || return false
    return any(pair -> pair[2] === nothing, _xfmr_winding_pairs(map, neutral_labels))
end

# A coil between a phase and earth has the voltage of the opposite coil, up to
# the leakage drop. An opposite coil between two terminals fixes it. If every
# winding of the unit returns to earth, their zones share one voltage to earth.
function _reference_earth_return_windings!(ev::_ReferenceTies)
    ev.neutral_labels === nothing && return
    for record in _transformer_records(ev.records)
        ends = _connection_endpoints(record)
        all(e -> e.bus isa AbstractString && _ref_strings(e.map) && !isempty(e.map), ends) || continue
        returns = [_winding_returns_to_earth(record, e, ev.neutral_labels) for e in ends]
        any(returns) || continue
        nodes = [first(_endpoint_nodes!(ev, e)) for (e, r) in zip(ends, returns) if r]
        all(returns) ? _tie_all!(ev, nodes) : foreach(n -> _earth!(ev, n), nodes)
    end
end

# ── The one source of voltage-reference evidence ─────────────────────────────

# Every tie and every earth the elements stamp.
#
# `for_multipliers` answers a stricter question, which marginal prices ask: is
# the voltage to earth, and with it the KCL dual, fixed by equations rather than
# by the dispatch? A generator or IBR coil with free power then ties nothing,
# since its output absorbs a common shift. A coil with a given power ties its ends
# only if it can carry current and the coils around it do not cancel, which
# depends on the other coils and on the solution: it is recorded in `power_coils`
# for the caller to judge. The star windings that the solver builds against
# earth are read only there.
function _reference_ties(tp::_Topology; for_multipliers::Bool=false)
    ev = _ReferenceTies(tp)
    _reference_buses!(ev)
    _reference_voltage_sources!(ev)
    _reference_lines!(ev)
    _reference_switches!(ev)
    _reference_capacitors!(ev)
    _reference_ibrs!(ev; for_multipliers)
    _reference_loads!(ev; for_multipliers)
    _reference_generators!(ev; for_multipliers)
    _reference_shunts!(ev)
    _reference_transformers!(ev)
    for_multipliers && _reference_earth_return_windings!(ev)
    return ev
end

# `_reference_ties(tp)`, collected once per analysis run. Read-only for callers.
_shared_reference_ties(tp::_Topology)::_ReferenceTies = tp.case === nothing ? _reference_ties(tp) :
    _memoized(() -> _reference_ties(tp), :reference_ties, tp.case)

_reference_evidence(net; for_multipliers::Bool=false) =
    _ReferenceEvidence(_reference_ties(_topology(net); for_multipliers))

# The ties and earths through series elements only: earthed terminals, sources,
# lines, switches and windings, whatever their impedance. Shunts, capacitors, neutral
# impedances, loads and dispatched coils are left out. A group that is referenced
# in `_reference_evidence(net; for_multipliers=true)` but not here is fixed by such
# an element, which can be too weak for its voltage to earth and its KCL dual to be
# computed accurately. The caller judges that.
function _rigid_reference_evidence(net)
    ev = _ReferenceTies(_topology(net))
    _reference_buses!(ev)
    _reference_voltage_sources!(ev)
    _reference_lines!(ev; shunts=false)
    _reference_switches!(ev)
    _reference_transformers!(ev; neutral_impedances=false)
    _reference_earth_return_windings!(ev)
    return _ReferenceEvidence(ev)
end

# What `_stranded_coils` reads: `conductors`, the nodes that one conductor of lines and
# closed switches joins, and `ties`, the nodes joined by anything through which a current
# can flow, except the coils with a given power (`ties.power_coils`) and the windings that
# are one coil between two terminals (`windings`).
function _return_path_evidence(net)
    tp = _topology(net)
    conductors = _ReferenceTies(tp)
    _reference_lines!(conductors; shunts=false)
    _reference_switches!(conductors)
    ties = _ReferenceTies(tp)
    windings = @NamedTuple{kind::Symbol, id::String, subtype::String, bus::String, from::Int32, to::Int32}[]
    _reference_buses!(ties)
    _reference_voltage_sources!(ties)
    _reference_lines!(ties)
    _reference_switches!(ties)
    _reference_capacitors!(ties)
    _reference_ibrs!(ties; for_multipliers=true, free_ties=true)
    _reference_loads!(ties; for_multipliers=true)
    _reference_generators!(ties; for_multipliers=true, free_ties=true)
    _reference_shunts!(ties)
    _reference_transformers!(ties; coils=windings)
    if ties.neutral_labels !== nothing
        for record in _transformer_records(ties.records), e in _connection_endpoints(record)
            e.bus isa AbstractString && _ref_strings(e.map) && !isempty(e.map) || continue
            _winding_returns_to_earth(record, e, ties.neutral_labels) &&
                foreach(n -> _earth!(ties, n), _endpoint_nodes!(ties, e))
        end
    end
    return (; conductors, ties, windings)
end

"""
    _stranded_coils(net) -> (coils, windings)

Coils that have no return path, because something else would have to carry their current
back and nothing can.

Nodes joined by a path for current are one vertex, earth and every terminal with a
reference are another, and the coils with a given power and the single-coil windings are
the edges. By Kirchhoff's current law a current can flow in an edge only along a cycle,
so an edge that is not on one carries none:

- a load, or a generator or IBR of fixed power, then has no solution: its power is not
  zero and its current is. At a voltage that tends to infinity the error vanishes, which a
  solver can report as solved.
- a winding then transfers no power, so the transformer does not supply its other side.

Several coils between the same two vertices form a cycle among themselves. They are
stranded too where they join the same two conductors (lines and closed switches) and
together consume active power, or reactive power only: their currents return through one
another, so their powers and the losses would have to add up to zero. Loads on two or
three phases of an unearthed neutral join different conductors. They have a solution and
are not listed.

`coils` has one entry `(coils, buses, neutral)` per pair of vertices: the devices, the
buses of the part without a reference, and whether the devices end at a neutral there.
`windings` lists `(subtype, id, bus)`.
"""
function _stranded_coils(net)
    (; conductors, ties, windings) = _return_path_evidence(net)
    Node = Int32
    found = (coils=@NamedTuple{coils::Vector{_PowerCoil}, buses::Vector{String}, neutral::Bool}[],
             windings=@NamedTuple{subtype::String, id::String, bus::String}[])
    isempty(ties.power_coils) && return found
    root(n) = n == 0 ? Int32(0) : _place_root(ties.parent, n)
    earthed = Set{Node}(root(n) for n in findall(ties.earthed))
    vertex(n) = (r = root(n); r in earthed ? Int32(0) : r)
    number = Dict{Node,Int}()
    links = Dict{Tuple{Int,Int},Vector{Any}}()
    for coil in Iterators.flatten((ties.power_coils, windings))
        a, b = (get!(() -> length(number) + 1, number, vertex(n)) for n in (coil.from, coil.to))
        a == b || push!(get!(() -> Any[], links, minmax(a, b)), coil)
    end
    isempty(links) && return found
    vertices = Dict(k => v for (v, k) in number)
    # The nodes of each vertex without a reference, collected at the first group found.
    members = Dict{Node,Vector{_RefNode}}()
    function nodes_of(v)
        isempty(members) && for n in eachindex(ties.parent)
            ties.touched[n] && (r = vertex(n)) != 0 &&
                push!(get!(() -> _RefNode[], members, r), _node_name(ties.x, n))
        end
        return members[v]
    end
    for block in _biconnected_blocks(length(number), keys(links))
        length(block) == 1 || continue
        pair = only(block)
        coils = links[pair]
        if any(c -> c.kind === :transformer, coils)
            length(coils) == 1 && (c = only(coils); push!(found.windings, (; c.subtype, c.id, c.bus)))
            continue
        end
        length(coils) == 1 || _only_consumes(net, conductors, coils) || continue
        loose = Set(v for v in (vertices[k] for k in pair) if v != 0)
        nodes = Iterators.flatten(nodes_of(v) for v in loose)
        name(n) = n == 0 ? nothing : _node_name(ties.x, n)
        ends = [name(n) for c in coils for n in (c.from, c.to) if n != 0 && vertex(n) in loose]
        labels = something(ties.neutral_labels, Set{String}())
        push!(found.coils, (; coils=_PowerCoil[(; c.kind, c.id, c.k, from=name(c.from), to=name(c.to)) for c in coils],
                            buses=sort!(unique!(String[first(n) for n in nodes])),
                            neutral=any(n -> last(n) in labels, ends)))
    end
    return (coils=sort!(found.coils; by=c -> minimum((String(d.kind), d.id) for d in c.coils)),
            windings=sort!(found.windings))
end

# Whether the coils between two vertices join the same two conductors and draw net active
# power, or no active and net reactive power, at any voltage.
function _only_consumes(net, conductors::_ReferenceTies, coils)
    place(n) = n == 0 ? Int32(0) : n <= length(conductors.parent) ? _place_root(conductors.parent, n) : n
    allequal(minmax(place(c.from), place(c.to)) for c in coils) || return false
    total, all_consume, all_constant = 0.0im, true, true
    for c in coils
        device = net[String(c.kind)][c.id]
        field(name) = (v = get(device, name, nothing); something(_ref_number(v isa Real ? [v] : v, c.k), NaN))
        s = c.kind === :load ? complex(_zero_if_absent(device, "p_nom", field), _zero_if_absent(device, "q_nom", field)) :
            -complex(field("p_min"), field("q_min"))
        isfinite(s) || return false
        total += s
        all_consume &= real(s) > 0 || (iszero(real(s)) && imag(s) >= 0)
        if c.kind === :load && !_is_constant_power_load(device)
            all_constant = false
            # A negative share can turn the sign of the power at some voltage.
            any(k -> _has_negative(get(device, k, nothing)),
                ("alpha_z", "alpha_i", "alpha_p", "beta_z", "beta_i", "beta_p")) && return false
        end
    end
    consumes = real(total) > 0 || (iszero(real(total)) && imag(total) > 0)
    return consumes && (all_consume || all_constant)
end
_zero_if_absent(device, name, field) = haskey(device, name) ? field(name) : 0.0
_has_negative(v) = v isa Real ? v < 0 : v isa AbstractVector && any(x -> x isa Real && x < 0, v)

# The nodes whose voltage is given: earthed terminals and the terminals of sources.
function _held_nodes(net)::Set{_RefNode}
    ev = _ReferenceTies(_topology(net))
    _reference_buses!(ev)
    _reference_voltage_sources!(ev)
    return _ReferenceEvidence(ev).earthed
end

# The conductor groups of `ev` that no earth evidence touches, sorted.
function _unreferenced_groups(ev::_ReferenceEvidence)
    referenced = Set(_ds_find!(ev.conductors, n) for n in ev.earthed)
    groups = [g for (root, g) in _ds_groups(ev.conductors) if !(root in referenced)]
    return sort!([sort!(g) for g in groups])
end

function _unreferenced_groups(ev::_ReferenceTies)
    group, n_groups = _number_groups(ev.parent)
    referenced = falses(n_groups)
    referenced[group[ev.earthed]] .= true
    members = [Int32[] for _ in 1:n_groups]
    for (n, g) in enumerate(group)
        referenced[g] || !ev.touched[n] || push!(members[g], n)
    end
    return sort!([sort!(_RefNode[_node_name(ev.x, n) for n in g]) for g in members if !isempty(g)])
end

# The biconnected blocks of the graph on vertices `1:n` with the edges `pairs`,
# `(i, j)` with `i < j`, each as the list of its edges.
function _biconnected_blocks(n::Int, pairs)
    # Built from the whole list: adding edges one by one to a vertex of high degree, such as
    # earth, takes quadratic time.
    graph = SimpleGraph([Graphs.SimpleEdge(pair...) for pair in pairs])
    nv(graph) < n && Graphs.add_vertices!(graph, n - nv(graph))
    return [[(src(e), dst(e)) for e in block]
            for block in Graphs.biconnected_components(graph)]
end

# Returns the unreferenced conductor `groups` and `earthed_buses`, the buses
# that carry at least one terminal tied to earth.
function _conductor_reference(net)
    ev = _shared_reference_ties(_topology(net))
    (groups=_unreferenced_groups(ev),
     earthed_buses=Set{String}(first(_node_name(ev.x, n)) for n in findall(ev.earthed)))
end

# Whether the Π-shunt block a line contributes to the nodal admittance has a
# path to earth. Mirrors `_line_yprim_block`: the same impedance-source choice,
# length scaling and conductor truncation. Malformed data is not a reference.
function _line_stamps_earth_shunt(line::Dict{String,Any}, linecodes::AbstractDict)::Bool
    try
        Z, nz = _line_z_complex(line, linecodes)
        Z === nothing && return false
        tmf = get(line, "terminal_map_from", nothing); tmt = get(line, "terminal_map_to", nothing)
        tmf isa AbstractVector && tmt isa AbstractVector || return false
        n = min(nz, length(tmf), length(tmt))
        n == 0 && return false
        for Y in _line_shunt_complex(line, linecodes)
            Y === nothing && continue
            # Sparse declarations are zero-padded to the conductor count, as
            # every builder reads them: one diagonal entry is a path to earth.
            block = _zero_padded_block(Y, n)
            scale = _admittance_scale(block)
            scale === nothing && continue
            any(_row_earths(block, i, scale) for i in 1:n) && return true
        end
        return false
    catch
        return false
    end
end
