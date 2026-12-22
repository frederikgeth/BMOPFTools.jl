# The per-conductor nominal voltage a transformer winding implies for its bus.
#
# Bus nominals and per-unit voltage bases are per conductor (phase to the
# reference: neutral, or earth in a zone without a neutral). A winding's `v_nom`
# is the voltage of its coil. The two are related by where the coil is
# connected:
#
#     per-conductor nominal = v_nom / k
#
#   k = 1    the coil lies between a phase and a neutral or earth terminal; a
#            wye winding (its `v_nom` is per coil in an `n_winding` unit); each
#            half of a center-tap secondary (`v_nom_to` is per leg)
#   k = √3   the coil lies between two phases of a three-phase system; a
#            three-terminal delta winding. This does not depend on a neutral
#            being present: in a zone without one, the balanced voltage to
#            earth is still v_nom/√3. `wye_delta` and `delta_wye` units rate
#            both sides phase to phase, so √3 cancels in their ratio
#   k = 2    the coil lies between the two legs of a split-phase (180°) system
#
# Two phase labels do not say which of the last two holds. The angle between
# the two conductors is taken from what supplies them (`_PairEvidence`); when
# nothing in the case establishes it, k is an assumption and is marked as one.
#
# Consumers: `_compute_classic_bases` and the custom-base check (per-unit
# bases), and `voltage_level_analysis` (nominal levels). Regulators and
# autotransformers have the same factor on both sides.

const _WindingFactor = @NamedTuple{k::Float64, basis::Symbol, assumed::Bool}

_known_factor(k, basis)::_WindingFactor = (k=Float64(k), basis=basis, assumed=false)
_assumed_factor(k, basis)::_WindingFactor = (k=Float64(k), basis=basis, assumed=true)

# How far the angle between two conductors may be from 120° or 180° and still
# be read as that nominal geometry. It only has to separate the two (60° apart)
# while admitting the few degrees of an unbalanced source setpoint.
const _PHASE_PAIR_ANGLE_TOL_DEG = 10.0

"""
    _PairEvidence

Nominal angle evidence for pairs of phase conductors, built once per case.

Conductors joined by lines, closed switches and regulators are one node, followed
terminal by terminal through the terminal maps. Nodes that a transformer keeps
in phase (the two sides of a phase-to-reference coil pair, and the sides of an
open-delta or closed bank of phase-to-phase units that carries three conductors
across) are joined as well. Each node then collects witnesses, `(device, angle)`:

- a voltage source gives the angles it declares;
- a three-phase winding gives 120° between its phase terminals;
- a center-tap secondary, or two `n_winding` coils of opposite orientation on
  one core, gives 180° between its legs.

Two conductors with a common witness have a known angle. Labels are never
evidence of an angle.
"""
struct _PairEvidence
    nodes::_DisjointSets{Tuple{String,String}}
    witnesses::Dict{Tuple{String,String},Dict{Tuple{String,String},Float64}}
    # Conductors that only transformer coils reach, and that exactly two coil
    # ends share: the midpoint of two coils in series (a zig-zag leg). A midpoint
    # has no witness.
    midpoints::Set{Tuple{String,String}}
end

"""
    _WindingContext(net)

What [`_coil_factor`](@ref) needs from a case: the resolved terminal roles and,
built only when a two-terminal coil asks for it, the angle evidence.
"""
struct _WindingContext
    net::Dict{String,Any}
    roles::Union{TerminalRoles,Nothing}
    evidence::Base.RefValue{Union{_PairEvidence,Nothing}}
end
_WindingContext(net::Dict{String,Any}) = _WindingContext(
    net, _index_roles(net), Base.RefValue{Union{_PairEvidence,Nothing}}(nothing))

_wv_strings(tm) = tm isa AbstractVector && all(t -> t isa AbstractString, tm)

# Role of terminal `t` at `bus`: `:phase`, `:return` (neutral or earth), or
# `:unresolved`. With inferred roles, a bus's own `neutral_terminal` field wins
# over the naming convention, as in `_device_index_context`.
function _wv_role(ctx::_WindingContext, bus, t)
    roles = ctx.roles
    roles === nothing && return :unresolved
    if roles.inferred
        record = get(get(ctx.net, "bus", Dict()), bus, nothing)
        record isa AbstractDict && get(record, "neutral_terminal", nothing) == t && return :return
    end
    returns = t in roles.neutral || t in roles.earth
    phase = t in roles.phase
    return phase == returns ? :unresolved : phase ? :phase : :return
end

# (bus, terminal map) of every winding of a transformer record.
function _winding_ports(subtype, t)
    subtype in WINDING_LIST_SUBTYPES &&
        return Tuple{String,Any}[(w.bus, w.terminal_map) for w in _nw_windings(t)]
    Tuple{String,Any}[(string(get(t, "bus_$s", "")), get(t, "terminal_map_$s", nothing))
                      for s in ("from", "to")]
end

function _PairEvidence(ctx::_WindingContext)
    Node = Tuple{String,String}
    net = ctx.net
    isphase(bus, t) = _wv_role(ctx, bus, t) === :phase
    isreturn(bus, t) = _wv_role(ctx, bus, t) === :return
    nodes = _DisjointSets{Node}()
    units = Tuple{String,String,Vector{Tuple{String,Any}}}[]
    for subtype in TRANSFORMER_SUBTYPES
        group = get(get(net, "transformer", Dict()), subtype, nothing)
        group isa AbstractDict || continue
        for id in sort!(collect(keys(group)))
            group[id] isa AbstractDict &&
                push!(units, (subtype, string(id), _winding_ports(subtype, group[id])))
        end
    end
    join!(a, ta, b, tb) = _ds_union!(nodes, (a, String(ta)), (b, String(tb)))
    function join_maps!(a, tma, b, tmb)
        _wv_strings(tma) && _wv_strings(tmb) || return
        foreach((x, y) -> join!(a, x, b, y), tma, tmb)
    end

    # Copper.
    for family in ("line", "switch"), (_, c) in get(net, family, Dict())
        c isa AbstractDict || continue
        family == "switch" && get(c, "open_switch", false) === true && continue
        join_maps!(string(get(c, "bus_from", "")), get(c, "terminal_map_from", nothing),
                   string(get(c, "bus_to", "")), get(c, "terminal_map_to", nothing))
    end

    # Transformers that keep conductors in phase, and coils on one core that do not.
    opposed = Tuple{String,Node,Node}[]
    banks = Dict{Tuple{String,String},Vector{Tuple{Vector{String},Vector{String}}}}()
    for (subtype, id, ports) in units
        if subtype in GALVANIC_CONTINUOUS_SUBTYPES
            join_maps!(ports[1]..., ports[2]...)
            continue
        end
        subtype in ("single_phase", "n_winding") || continue
        ends = Dict(false => Node[], true => Node[])      # reversed? => phase ends
        for (bus, tm) in ports
            _wv_strings(tm) && length(tm) == 2 || continue
            if isphase(bus, tm[1]) && isreturn(bus, tm[2])
                push!(ends[false], (bus, String(tm[1])))
            elseif isreturn(bus, tm[1]) && isphase(bus, tm[2])
                push!(ends[true], (bus, String(tm[2])))
            end
        end
        for same in values(ends), other in same
            _ds_union!(nodes, first(same), other)
        end
        isempty(ends[false]) || isempty(ends[true]) ||
            push!(opposed, ("$subtype/$id", first(ends[false]), first(ends[true])))
        if length(ports) == 2 && all(p -> _wv_strings(p[2]) && length(p[2]) == 2 &&
                                          all(t -> isphase(p[1], t), p[2]), ports) &&
           ports[1][1] != ports[2][1]
            push!(get!(banks, (ports[1][1], ports[2][1]), valtype(banks)()),
                  (String.(ports[1][2]), String.(ports[2][2])))
        end
    end
    # Phase-to-phase units between the same two buses reproduce the primary
    # triangle on the secondary when they carry three conductors across one to
    # one: two units (open delta) or three (closed delta).
    for ((from, to), members) in banks
        forward = Dict{String,String}()
        consistent = all(members) do (tf, tt)
            all(get!(forward, a, b) == b for (a, b) in zip(tf, tt))
        end
        consistent && length(forward) == 3 && allunique(values(forward)) || continue
        foreach(((a, b),) -> join!(from, a, to, b), forward)
    end

    # Witnesses, on the joined nodes.
    witnesses = Dict{Node,Dict{Tuple{String,String},Float64}}()
    function witness!(kind, id, node, angle)
        seen = get!(witnesses, _ds_find!(nodes, node), Dict{Tuple{String,String},Float64}())
        get!(seen, (kind, id), Float64(angle))
    end
    for (id, vs) in get(net, "voltage_source", Dict())
        vs isa AbstractDict || continue
        tm = get(vs, "terminal_map", nothing); va = get(vs, "v_angle", nothing)
        vm = get(vs, "v_magnitude", nothing)
        _wv_strings(tm) && va isa AbstractVector && vm isa AbstractVector || continue
        bus = string(get(vs, "bus", ""))
        for (t, m, a) in zip(tm, vm, va)
            isphase(bus, t) && m isa Real && m > 0 && a isa Real && isfinite(a) || continue
            witness!("voltage_source", string(id), (bus, String(t)), a)
        end
    end
    for (subtype, id, ports) in units, (k, (bus, tm)) in enumerate(ports)
        subtype in GALVANIC_CONTINUOUS_SUBTYPES && continue
        _wv_strings(tm) || continue
        if subtype == "center_tap" && k == 2
            length(tm) == 3 || continue
            witness!("$subtype/$k", id, (bus, String(tm[1])), 0.0)
            witness!("$subtype/$k", id, (bus, String(tm[3])), pi)
        elseif subtype in ("wye_delta", "delta_wye", "n_winding")
            phases = [String(t) for t in tm if isphase(bus, t)]
            length(tm) >= 3 && length(phases) == 3 || continue
            foreach((t, a) -> witness!("$subtype/$k", id, (bus, t), a), phases, (0.0, -2pi/3, 2pi/3))
        end
    end
    for (id, plus, minus) in opposed
        witness!("core", id, plus, 0.0); witness!("core", id, minus, pi)
    end
    return _PairEvidence(nodes, witnesses, _coil_midpoints(net, units, nodes, witnesses))
end

# `witnesses` marks conductors whose angle is known: those are supply
# conductors, not midpoints, however few devices reach them.
function _coil_midpoints(net, units, nodes, witnesses)
    Node = Tuple{String,String}
    far_ends = Dict{Node,Vector{String}}(); other = Set{Node}()
    for (_, _, ports) in units, (bus, tm) in ports
        _wv_strings(tm) || continue
        if length(tm) == 2
            for (t, far) in ((tm[1], tm[2]), (tm[2], tm[1]))
                push!(get!(far_ends, (bus, String(t)), String[]), String(far))
            end
        else
            foreach(t -> push!(other, (bus, String(t))), tm)
        end
    end
    touch!(bus, tm) = _wv_strings(tm) && foreach(t -> push!(other, (string(bus), String(t))), tm)
    for family in ("load", "generator", "voltage_source", "shunt", "ibr", "capacitor"),
        (id, c) in get(net, family, Dict())
        c isa AbstractDict || continue
        # PowerIO writes a unit's core branch as a shunt across its coil.
        family == "shunt" && startswith(string(id), "powerio_core_") && continue
        touch!(get(c, "bus", ""), get(c, "terminal_map", nothing))
    end
    for family in ("line", "switch"), (_, c) in get(net, family, Dict())
        c isa AbstractDict || continue
        touch!(get(c, "bus_from", ""), get(c, "terminal_map_from", nothing))
        touch!(get(c, "bus_to", ""), get(c, "terminal_map_to", nothing))
    end
    # Two coils with the same two ends are in parallel, not in series.
    Set{Node}(node for (node, far) in far_ends
              if length(far) == 2 && far[1] != far[2] && !(node in other) &&
                 !haskey(witnesses, _ds_find!(nodes, node)))
end

function _evidence(ctx::_WindingContext)::_PairEvidence
    ctx.evidence[] === nothing && (ctx.evidence[] = _PairEvidence(ctx))
    return ctx.evidence[]
end

# Nominal angle geometry of two conductors of one bus: `:three_phase`,
# `:split_phase`, or `nothing` when no witness, or only conflicting ones,
# establishes it.
function _pair_geometry(evidence::_PairEvidence, bus, t1, t2)
    witnessed(t) = get(evidence.witnesses,
        _ds_find!(evidence.nodes, (String(bus), String(t))), nothing)
    a, b = witnessed(t1), witnessed(t2)
    (a === nothing || b === nothing) && return nothing
    found = Set{Symbol}()
    for (device, angle) in a
        haskey(b, device) || continue
        apart = abs(rem2pi(angle - b[device], RoundNearest)) * 180 / pi
        push!(found, abs(apart - 120) <= _PHASE_PAIR_ANGLE_TOL_DEG ? :three_phase :
                     abs(apart - 180) <= _PHASE_PAIR_ANGLE_TOL_DEG ? :split_phase : :other)
    end
    length(found) == 1 || return nothing
    geometry = only(found)
    return geometry === :other ? nothing : geometry
end

"""
    _coil_factor(ctx, bus, terminal_map) -> (; k, basis, assumed)

Factor `k` between the voltage of a two-terminal coil and the per-conductor
nominal of its bus (coil = `k` × nominal; see the header of this file).

`assumed` is `true` when the case does not determine `k`. The value is then a
stated convention, and `basis` says what is missing:

- `:phase_pair_unknown_angle`: two phases with no evidence of the angle between
  them, read as a three-phase pair (√3);
- `:series_midpoint`: one end is the midpoint of two coils in series, as in a
  zig-zag leg, whose resultant depends on both coils (1);
- `:unresolved_roles`: a terminal without a single resolved role (1).

A map that does not describe a two-terminal coil gives 1 without the mark; the
terminal-map checks report it.
"""
function _coil_factor(ctx::_WindingContext, bus, tm)::_WindingFactor
    _wv_strings(tm) && length(tm) == 2 && tm[1] != tm[2] ||
        return _known_factor(1, :not_a_coil)
    roles = (_wv_role(ctx, bus, tm[1]), _wv_role(ctx, bus, tm[2]))
    :unresolved in roles && return _assumed_factor(1, :unresolved_roles)
    evidence = _evidence(ctx)
    # A midpoint carries a phase role but is no supply conductor: check it first.
    any(((t, role),) -> role === :phase && (String(bus), String(t)) in evidence.midpoints,
        zip(tm, roles)) && return _assumed_factor(1, :series_midpoint)
    :return in roles && return _known_factor(1, :phase_to_reference)
    geometry = _pair_geometry(evidence, bus, tm[1], tm[2])
    geometry === :three_phase && return _known_factor(sqrt(3.0), :three_phase_pair)
    geometry === :split_phase && return _known_factor(2, :split_phase_pair)
    # With one end held at earth, the other end's voltage to earth is the coil's.
    record = get(get(ctx.net, "bus", Dict()), bus, nothing)
    grounded = record isa AbstractDict ? get(record, "perfectly_grounded_terminals", nothing) : nothing
    grounded isa AbstractVector && count(in(grounded), tm) == 1 &&
        return _known_factor(1, :phase_to_grounded_terminal)
    return _assumed_factor(sqrt(3.0), :phase_pair_unknown_angle)
end

"""
    _winding_factors(ctx, subtype, transformer) -> Vector

One [`_coil_factor`](@ref) result per winding, in winding order (`[from, to]`
for the two-bus subtypes).
"""
function _winding_factors(ctx::_WindingContext, subtype, t)::Vector{_WindingFactor}
    if subtype == "n_winding"
        return _WindingFactor[
            length(w.terminal_map) == 2 ? _coil_factor(ctx, w.bus, w.terminal_map) :
            w.connection == "DELTA" && length(w.terminal_map) == 3 ?
                _known_factor(sqrt(3.0), :delta_winding) : _known_factor(1, :wye_winding)
            for w in _nw_windings(t)]
    end
    coil(side) = _coil_factor(ctx, string(get(t, "bus_$side", "")),
                              get(t, "terminal_map_$side", nothing))
    subtype == "single_phase" && return [coil("from"), coil("to")]
    subtype == "center_tap" && return [coil("from"), _known_factor(1, :center_tap_leg)]
    subtype in ("wye_delta", "delta_wye") &&
        return fill(_known_factor(sqrt(3.0), :phase_to_phase_rating), 2)
    return fill(_known_factor(1, :galvanic), 2)
end

# Every factor the wiring of an undetermined winding could have: a grounded
# corner (1), a three-phase pair (√3), a split-phase pair (2), and, for a coil
# in series with another, the zig-zag resultant (1/√3).
_possible_factors(f::_WindingFactor) = !f.assumed ? (f.k,) :
    f.basis === :phase_pair_unknown_angle ? (1.0, sqrt(3.0), 2.0) :
    (1 / sqrt(3.0), 1.0, sqrt(3.0), 2.0)
