# The per-conductor nominal voltage a transformer winding implies for its bus.
#
# Bus nominals and per-unit voltage bases are per conductor (phase to the
# reference). A winding's `v_nom` is the voltage of its coil. The factor k in
#
#     per-conductor nominal = v_nom / k
#
# follows from the winding's own connection and the roles of its terminals:
#
#   k = 1    a coil between a phase and a neutral or earth terminal; a wye
#            winding of an `n_winding` unit; a leg of a center-tap secondary
#   k = √3   a coil between two phase terminals; a three-terminal delta winding.
#            `wye_delta` and `delta_wye` rate both sides phase to phase, so the
#            factors cancel
#
# Nothing is traced through the network, so the rule assumes that two phase
# conductors are 120° apart. Where the case shows that this does not hold, or
# does not settle the roles (`reason` below), k is undecided and the caller keeps
# the raw `v_nom` ratio:
#
#   split_phase       the coil ends at a leg of a split-phase service, whose legs
#                     are 180° apart; on a high-leg delta bus every coil between
#                     two phases does (`_split_phase_legs`)
#   earthed_phase     a phase conductor of the zone is held at earth, so the
#                     others are not at v_nom/√3 to the reference: a
#                     corner-grounded delta, or a coil with one end earthed
#                     (`_earthed_phase_zones`)
#   series_winding    the unit has two two-terminal windings on the bus, not both
#                     to a return, as in a zig-zag leg: each carries part of a
#                     phase voltage (`_series_buses`)
#   unresolved_roles  a terminal has no single role, or the bus is malformed
#   inferred_roles    the case declares no `terminal_conventions`, and a label
#                     that is not a, b, c or 1, 2, 3 would count as a phase: it
#                     may be a return conductor called "4"
#
# Regulators and autotransformers are copper, not a change of nominal, and never
# reach this file.

const _WindingFactor = @NamedTuple{k::Float64, reason::Union{Nothing,String}}

const _CONVENTION_PHASES = ("a", "b", "c", "1", "2", "3")

# What the factors need to know about the case, resolved once: the terminal
# roles, the zones in which a phase conductor is earthed, and the conductors that
# are split-phase legs. `zone` maps a bus to its copper zone (`_copper_zones`);
# `conductor` maps a `(bus, terminal)` to a representative of the conductor that
# lines, closed switches and regulators make of it. Labels are not compared
# between buses: a line may join `a` to `5`.
struct _WindingContext{Z,C,R}
    net::Dict{String,Any}
    roles::Union{Nothing,TerminalRoles}
    zone::Z
    conductor::C
    is_return::R      # whether a terminal has the role of a neutral or earth
    earthed_zones::Set{String}
    legs::Set{Tuple{String,String}}
end

function _WindingContext(net::Dict{String,Any}, zone=_copper_zones(net))
    roles = _index_roles(net)
    conductor = _copper_conductors(net)
    buses = _table(net, "bus")
    is_return(bus, t) = roles !== nothing && (t in roles.neutral || t in roles.earth ||
        roles.inferred && (b = get(buses, bus, nothing); b isa AbstractDict && t == get(b, "neutral_terminal", nothing)))
    _WindingContext(net, roles, zone, conductor, is_return,
                    _earthed_phase_zones(net, roles, zone, conductor, is_return),
                    _split_phase_legs(net, roles, conductor, is_return))
end

_table(net, key) = (t = get(net, key, nothing); t isa AbstractDict ? t : Dict{String,Any}())
_records(table) = (r for r in values(table) if r isa AbstractDict)
_labels(x) = x isa AbstractVector ? String[string(t) for t in x] : String[]

# Without declared roles, only the conventional labels are surely phases.
_surely_phase(roles, is_return, bus, t) = !is_return(bus, t) &&
    (!roles.inferred || lowercase(t) in _CONVENTION_PHASES)

function _copper_conductors(net)
    sets = _DisjointSets{Tuple{String,String}}()
    transformers = _table(net, "transformer")
    for table in (_table(net, "line"), _table(net, "switch"),
                  (_table(transformers, subtype) for subtype in GALVANIC_CONTINUOUS_SUBTYPES)...),
        branch in _records(table)

        get(branch, "open_switch", false) === true && continue
        from, to = get(branch, "bus_from", nothing), get(branch, "bus_to", nothing)
        from isa AbstractString && to isa AbstractString || continue
        for (t, u) in zip(_labels(get(branch, "terminal_map_from", nothing)),
                          _labels(get(branch, "terminal_map_to", nothing)))
            _ds_union!(sets, (String(from), t), (String(to), u))
        end
    end
    (bus, t) -> _ds_find!(sets, (String(bus), String(t)))
end

# The windings of the isolating units of the case, one `(subtype, windings)` per
# unit, each winding as `(bus, labels)`.
function _isolating_units(net)
    units = Tuple{String,Vector{Tuple{String,Vector{String}}}}[]
    transformers = _table(net, "transformer")
    for subtype in keys(transformers)
        subtype in GALVANIC_CONTINUOUS_SUBTYPES && continue
        for unit in _records(_table(transformers, subtype))
            push!(units, (subtype, subtype in WINDING_LIST_SUBTYPES ?
                [(w.bus, _labels(w.terminal_map)) for w in _nw_windings(unit)] :
                [(string(get(unit, "bus_$side", "")), _labels(get(unit, "terminal_map_$side", nothing)))
                 for side in ("from", "to")]))
        end
    end
    units
end

# A shunt holds a phase conductor at earth when it is this many times as strong as
# the weakest one on the other phases of a zone that floats otherwise. The weaker
# end of a two-wire winding is then within 10 % of its v_nom from earth.
const _EARTHED_END_RATIO = 10.0

# Zones in which a phase conductor is held at earth:
#
# - it is joined to a perfectly grounded terminal, to a neutral or earth, or to a
#   source terminal at zero volts; or
# - a shunt earths it, unequally to the other phases, and nothing else refers the
#   phases to earth: no source, and no winding between a phase and a return. With
#   two phase conductors, a winding at one of them (an earth-return service) does
#   not rule it out.
#
# In any other zone a shunt is a load, a magnetizing branch or an earthing
# transformer beside phases that something else holds, and does not count.
function _earthed_phase_zones(net, roles, zone, conductor, is_return)
    out = Set{String}()
    roles === nothing && return out
    Conductor = Tuple{String,String}
    buses = _table(net, "bus")
    is_phase(bus, t) = _surely_phase(roles, is_return, bus, t)
    held, fed = Set{Conductor}(), Set{String}()
    grounded = Dict{String,Vector{String}}(string(id) =>
        (bus isa AbstractDict ? _labels(get(bus, "perfectly_grounded_terminals", nothing)) : String[])
        for (id, bus) in buses)
    for (id, bus) in buses
        id = string(id)
        foreach(t -> push!(held, conductor(id, t)), grounded[id])
        bus isa AbstractDict || continue
        foreach(t -> is_return(id, t) && push!(held, conductor(id, t)), _labels(get(bus, "terminal_names", nothing)))
    end
    for source in _records(_table(net, "voltage_source"))
        bus = string(get(source, "bus", ""))
        magnitudes = get(source, "v_magnitude", nothing)
        magnitudes isa AbstractVector || continue
        for (t, v) in zip(_labels(get(source, "terminal_map", nothing)), magnitudes)
            v isa Real && is_phase(bus, t) || continue
            iszero(v) ? push!(held, conductor(bus, t)) : push!(fed, zone(bus))
        end
    end
    for (id, bus) in buses
        bus isa AbstractDict || continue
        id = string(id)
        any(t -> is_phase(id, t) && conductor(id, t) in held, _labels(get(bus, "terminal_names", nothing))) &&
            push!(out, zone(id))
    end

    # Per phase conductor of a zone without a source, the admittance (S) of its
    # shunts to a return.
    admittance = Dict{Conductor,ComplexF64}()
    shunted = Set{String}()
    for shunt in _records(_table(net, "shunt"))
        bus = string(get(shunt, "bus", ""))
        zone(bus) in fed && continue
        terminals = _labels(get(shunt, "terminal_map", nothing))
        number(key) = (x = get(shunt, key, 0.0); x isa Real ? Float64(x) : 0.0)
        entry(i, j) = complex(number("G_$(i)_$j"), number("B_$(i)_$j"))
        for (i, t) in enumerate(terminals)
            is_phase(bus, t) || continue
            # What does not flow to another phase conductor flows to a return.
            y = sum(entry(i, j) for (j, u) in enumerate(terminals)
                    if is_phase(bus, u) && !(conductor(bus, u) in held); init=0.0im)
            abs(y) > sqrt(eps()) * abs(entry(i, i)) || continue   # rounding of a zero row sum
            admittance[conductor(bus, t)] = get(admittance, conductor(bus, t), 0.0im) + y
            push!(shunted, zone(bus))
        end
    end
    isempty(shunted) && return out
    phases, referred = Dict{String,Set{Conductor}}(), Dict{String,Set{Conductor}}()
    for (_, windings) in _isolating_units(net), (bus, labels) in windings
        z = zone(bus)
        z in shunted || continue
        own = [conductor(bus, t) for t in labels if is_phase(bus, t)]
        union!(get!(() -> Set{Conductor}(), phases, z), own)
        length(own) < length(labels) && union!(get!(() -> Set{Conductor}(), referred, z), own)
    end
    for (z, conductors) in phases
        n_referred = length(get(referred, z, ()))
        length(conductors) > 1 && (n_referred == 0 || (length(conductors) == 2 && n_referred == 1)) || continue
        weak, strong = extrema(abs(get(admittance, c, 0.0im)) for c in conductors)
        strong > _EARTHED_END_RATIO * weak && push!(out, z)
    end
    out
end

# The phase conductors that are not 120° from another phase of their service, as
# far as the units and sources state it themselves:
#
# - the two outer terminals of a center-tap secondary;
# - phases of one bus whose coils to a return share one primary coil, so that they
#   are in phase or 180° apart: a split-phase service made of two units, or of one
#   `n_winding` unit;
# - two phases of a voltage source whose declared angles are not 120° apart.
function _split_phase_legs(net, roles, conductor, is_return)
    Conductor = Tuple{String,String}
    legs = Set{Conductor}()
    roles === nothing && return legs
    # An undeclared label that may name a return counts as one here.
    maybe_return(bus, t) = !_surely_phase(roles, is_return, bus, t)
    # (position of the coil in its unit, its conductors, bus of the other winding)
    # -> the phase conductors there
    shared = Dict{Tuple{Int,Vector{Conductor},String},Set{Conductor}}()
    for (subtype, windings) in _isolating_units(net)
        if subtype == "center_tap" && length(windings[2][2]) == 3
            bus, labels = windings[2]
            push!(legs, conductor(bus, labels[1]), conductor(bus, labels[3]))
        end
        for (i, (bus, labels)) in enumerate(windings), (j, (other, map)) in enumerate(windings)
            i != j && bus != other && length(labels) == length(map) == 2 || continue
            count(t -> maybe_return(other, t), map) == 1 || continue
            # Returns count as one conductor, wherever they are earthed.
            coil = sort!([maybe_return(bus, t) ? ("", "") : conductor(bus, t) for t in labels])
            push!(get!(() -> Set{Conductor}(), shared, (i, coil, other)),
                  conductor(other, map[findfirst(t -> !maybe_return(other, t), map)]))
        end
    end
    for phases in values(shared)
        length(phases) > 1 && union!(legs, phases)
    end
    for source in _records(_table(net, "voltage_source"))
        bus = string(get(source, "bus", ""))
        magnitudes, angles = get(source, "v_magnitude", nothing), get(source, "v_angle", nothing)
        magnitudes isa AbstractVector && angles isa AbstractVector || continue
        phases = [(t, v, Float64(angle)) for (t, v, angle) in
                  zip(_labels(get(source, "terminal_map", nothing)), magnitudes, angles)
                  if !is_return(bus, t) && v isa Real && angle isa Real && isfinite(angle)]
        # A phase at zero volts is earthed (`_earthed_phase_zones`).
        any(iszero(v) for (_, v, _) in phases) && continue
        for (i, (t, _, α)) in enumerate(phases), (u, _, β) in phases[i+1:end]
            apart = abs(rem2pi(α - β, RoundNearest))
            # Halfway to the 90° of a two-phase supply; an unbalanced source is nearer.
            abs(apart - 2π / 3) > π / 12 && push!(legs, conductor(bus, t), conductor(bus, u))
        end
    end
    legs
end

# Factor of a winding between phase conductors. `rated` marks one that is rated
# phase to phase whatever its labels.
function _phase_to_phase_factor(ctx::_WindingContext, bus, terminals; rated=false)::_WindingFactor
    ctx.roles === nothing && return (k=1.0, reason="unresolved_roles")
    !rated && ctx.roles.inferred && !all(t -> lowercase(t) in _CONVENTION_PHASES, terminals) &&
        return (k=1.0, reason="inferred_roles")
    any(t -> ctx.conductor(bus, t) in ctx.legs, terminals) && return (k=1.0, reason="split_phase")
    ctx.zone(bus) in ctx.earthed_zones ? (k=1.0, reason="earthed_phase") : (k=sqrt(3.0), reason=nothing)
end

# Buses on which windings of one `n_winding` unit are in series: it has more than
# one two-terminal winding there, and one of them does not end at a return. Two
# windings that do are the halves of a split-phase secondary.
function _series_buses(ctx::_WindingContext, windings)
    coils = [w for w in windings if length(w.terminal_map) == 2]
    Set(w.bus for w in coils if !any(t -> ctx.is_return(w.bus, t), _labels(w.terminal_map)) && count(v -> v.bus == w.bus, coils) > 1)
end

# Factor of one two-terminal coil.
function _coil_factor(ctx::_WindingContext, bus, terminals; in_series=false)::_WindingFactor
    unresolved, roles = _index_terminal_roles(ctx.net, bus, terminals, ctx.roles)
    # An earth terminal is a return here, not an unsupported conductor.
    unresolved in (nothing, "unsupported_earth_conductor") ||
        return (k=1.0, reason="unresolved_roles")
    in_series && return (k=1.0, reason="series_winding")
    roles == ["phase", "phase"] || return (k=1.0, reason=nothing)
    _phase_to_phase_factor(ctx, bus, _labels(terminals))
end

# The factors of the windings of one isolating unit, in winding order. `ws` are the
# parsed windings of an `n_winding` unit, when the caller has them.
function _winding_factors(ctx::_WindingContext, subtype, xfmr; ws=nothing)::Vector{_WindingFactor}
    line_to_neutral = (k=1.0, reason=nothing)
    if subtype == "n_winding"
        ws === nothing && (ws = _nw_windings(xfmr))
        series = _series_buses(ctx, ws)
        return _WindingFactor[length(w.terminal_map) == 2 ?
            _coil_factor(ctx, w.bus, w.terminal_map; in_series=w.bus in series) :
            w.connection == "DELTA" ? _phase_to_phase_factor(ctx, w.bus, _labels(w.terminal_map)) : line_to_neutral
            for w in ws]
    end
    sides = [(string(get(xfmr, "bus_$side", "")), get(xfmr, "terminal_map_$side", nothing)) for side in ("from", "to")]
    # Both sides are rated phase to phase, so the labels cannot matter.
    subtype in ("wye_delta", "delta_wye") &&
        return _WindingFactor[_phase_to_phase_factor(ctx, bus, _labels(map); rated=true) for (bus, map) in sides]
    # A unit with both coils on one bus changes no base.
    return _WindingFactor[map isa AbstractVector && length(map) == 2 ? _coil_factor(ctx, bus, map) : line_to_neutral
                          for (bus, map) in sides]
end

# Ratio of the per-conductor nominals across two windings. Equal factors leave
# the raw ratio exactly as it is, and so does an undecided one.
function _per_conductor_ratio(v_from, f_from::_WindingFactor, v_to, f_to::_WindingFactor)
    raw = v_to / v_from
    f_from.reason === nothing && f_to.reason === nothing ? raw * (f_from.k / f_to.k) : raw
end
