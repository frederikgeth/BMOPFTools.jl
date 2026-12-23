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
# roles, the zones in which a phase conductor is earthed, and the split-phase leg
# labels of each zone. `zone` maps a bus to its copper zone (`_copper_zones`).
struct _WindingContext{Z}
    net::Dict{String,Any}
    roles::Union{Nothing,TerminalRoles}
    zone::Z
    earthed_zones::Set{String}
    legs::Dict{String,Set{String}}
end

function _WindingContext(net::Dict{String,Any}, zone=_copper_zones(net))
    roles = _index_roles(net)
    _WindingContext(net, roles, zone, _earthed_phase_zones(net, roles, zone),
                    _split_phase_legs(net, roles, zone))
end

_table(net, key) = (t = get(net, key, nothing); t isa AbstractDict ? t : Dict{String,Any}())
_records(table) = (r for r in values(table) if r isa AbstractDict)
_labels(x) = x isa AbstractVector ? String[string(t) for t in x] : String[]

# In a two-wire zone, an end is held at earth when its admittance to earth is this
# many times that of the other end: the ends then divide the coil voltage at
# least 10 to 1, and v_nom is within 10 % of the voltage of the other end.
const _EARTHED_END_RATIO = 10.0

# Zones in which a phase conductor is held at earth: by a perfectly grounded
# terminal, by a source at zero volts, by a line, closed switch or regulator that
# joins it to a neutral, earth or grounded terminal, or by a shunt at one end of a
# zone that has only two phase conductors and no source of its own. In any other
# zone a shunt is a load, a magnetizing branch or an earthing transformer beside
# phases that something else holds, and does not count.
function _earthed_phase_zones(net, roles, zone)
    out = Set{String}()
    roles === nothing && return out
    buses = _table(net, "bus")
    record(id) = (bus = get(buses, id, nothing); bus isa AbstractDict ? bus : Dict{String,Any}())
    grounded(id) = _labels(get(record(id), "perfectly_grounded_terminals", nothing))
    has_return_role(bus, t) = t in roles.neutral || t in roles.earth ||
        t == get(record(bus), "neutral_terminal", nothing)
    # Without declared roles, only the conventional labels are surely phases.
    is_phase(bus, t) = !has_return_role(bus, t) &&
        (!roles.inferred || lowercase(t) in _CONVENTION_PHASES)
    is_return(bus, t) = has_return_role(bus, t) || t in grounded(bus)
    hold!(bus, t) = is_phase(bus, t) && push!(out, zone(bus))

    for id in keys(buses)
        foreach(t -> hold!(string(id), t), grounded(id))
    end
    transformers = _table(net, "transformer")
    for table in (_table(net, "line"), _table(net, "switch"),
                  (_table(transformers, subtype) for subtype in GALVANIC_CONTINUOUS_SUBTYPES)...),
        branch in _records(table)

        get(branch, "open_switch", false) === true && continue
        from, to = string(get(branch, "bus_from", "")), string(get(branch, "bus_to", ""))
        for (t, u) in zip(_labels(get(branch, "terminal_map_from", nothing)),
                          _labels(get(branch, "terminal_map_to", nothing)))
            is_return(to, u) && hold!(from, t)
            is_return(from, t) && hold!(to, u)
        end
    end
    fed = Set{String}()      # zones in which a source fixes a nonzero phase voltage
    for source in _records(_table(net, "voltage_source"))
        bus = string(get(source, "bus", ""))
        magnitudes = get(source, "v_magnitude", nothing)
        magnitudes isa AbstractVector || continue
        for (t, v) in zip(_labels(get(source, "terminal_map", nothing)), magnitudes)
            v isa Real && is_phase(bus, t) || continue
            iszero(v) ? hold!(bus, t) : push!(fed, zone(bus))
        end
    end

    # Per zone and phase label, the admittance (S) of the shunts to a return.
    admittance = Dict{String,Dict{String,ComplexF64}}()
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
                    if is_phase(bus, u) && !(u in grounded(bus)); init=0.0im)
            abs(y) > sqrt(eps()) * abs(entry(i, i)) || continue   # rounding of a zero row sum
            strengths = get!(() -> Dict{String,ComplexF64}(), admittance, zone(bus))
            strengths[t] = get(strengths, t, 0.0im) + y
        end
    end
    isempty(admittance) && return out
    phases = Dict{String,Set{String}}()
    for id in keys(buses)
        haskey(admittance, zone(id)) || continue
        labels = get!(() -> Set{String}(), phases, zone(id))
        foreach(t -> is_phase(string(id), t) && push!(labels, t), _labels(get(record(id), "terminal_names", nothing)))
    end
    for (z, strengths) in admittance
        length(phases[z]) == 2 || continue
        weak, strong = extrema(abs(get(strengths, t, 0.0im)) for t in phases[z])
        strong > _EARTHED_END_RATIO * weak && push!(out, z)
    end
    out
end

# Per zone, the labels of phase conductors that are not 120° apart, as far as the
# units and sources on the zone state it themselves:
#
# - the two outer terminals of a center-tap secondary;
# - phases whose coils to a return share one primary coil, so that they are in
#   phase or 180° apart: a split-phase service made of two units, or of one
#   `n_winding` unit;
# - two phases of a voltage source whose declared angles are not 120° apart.
function _split_phase_legs(net, roles, zone)
    legs = Dict{String,Set{String}}()
    roles === nothing && return legs
    legs!(z, labels) = union!(get!(() -> Set{String}(), legs, z), labels)
    is_return(t) = t in roles.neutral || t in roles.earth
    transformers = _table(net, "transformer")
    # (zone and terminals of a coil, zone of the other winding) -> its phases
    shared = Dict{Tuple{String,Vector{String},String},Set{String}}()
    for subtype in keys(transformers), unit in _records(_table(transformers, subtype))
        subtype in GALVANIC_CONTINUOUS_SUBTYPES && continue
        windings = subtype in WINDING_LIST_SUBTYPES ?
            [(w.bus, _labels(w.terminal_map)) for w in _nw_windings(unit)] :
            [(string(get(unit, "bus_$side", "")), _labels(get(unit, "terminal_map_$side", nothing)))
             for side in ("from", "to")]
        if subtype == "center_tap" && length(windings[2][2]) == 3
            legs!(zone(windings[2][1]), windings[2][2][[1, 3]])
        end
        for (i, (bus, terminals)) in enumerate(windings), (j, (other, map)) in enumerate(windings)
            i != j && length(terminals) == length(map) == 2 || continue
            zone(bus) == zone(other) && continue
            count(is_return, map) == 1 || continue
            push!(get!(() -> Set{String}(), shared, (zone(bus), sort(terminals), zone(other))),
                  map[findfirst(!is_return, map)])
        end
    end
    for ((_, _, z), labels) in shared
        length(labels) > 1 && legs!(z, labels)
    end
    for source in _records(_table(net, "voltage_source"))
        magnitudes, angles = get(source, "v_magnitude", nothing), get(source, "v_angle", nothing)
        magnitudes isa AbstractVector && angles isa AbstractVector || continue
        phases = [(t, Float64(angle)) for (t, v, angle) in
                  zip(_labels(get(source, "terminal_map", nothing)), magnitudes, angles)
                  if !is_return(t) && v isa Real && angle isa Real && isfinite(angle)]
        # Zero volts earths a phase (`_earthed_phase_zones`).
        any(iszero, magnitudes) && continue
        for (i, (t, α)) in enumerate(phases), (u, β) in phases[i+1:end]
            apart = abs(rem2pi(α - β, RoundNearest))
            # Halfway to the 90° of a two-phase supply; an unbalanced source is nearer.
            abs(apart - 2π / 3) > π / 12 && legs!(zone(string(get(source, "bus", ""))), (t, u))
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
    z = ctx.zone(bus)
    haskey(ctx.legs, z) && any(in(ctx.legs[z]), terminals) && return (k=1.0, reason="split_phase")
    z in ctx.earthed_zones ? (k=1.0, reason="earthed_phase") : (k=sqrt(3.0), reason=nothing)
end

# Buses on which windings of one `n_winding` unit are in series: it has more than
# one two-terminal winding there, and one of them does not end at a return. Two
# windings that do are the halves of a split-phase secondary.
function _series_buses(ctx::_WindingContext, windings)
    coils = [w for w in windings if length(w.terminal_map) == 2]
    is_return(t) = ctx.roles !== nothing && (string(t) in ctx.roles.neutral || string(t) in ctx.roles.earth)
    Set(w.bus for w in coils if !any(is_return, w.terminal_map) && count(v -> v.bus == w.bus, coils) > 1)
end

# Factor of one two-terminal coil.
function _coil_factor(ctx::_WindingContext, bus, terminals; in_series=false)::_WindingFactor
    evidence = _device_index_context(ctx.net, "transformer", "",
        Dict{String,Any}("bus" => bus, "terminal_map" => terminals); roles=ctx.roles).evidence
    # An earth terminal is a return here, not an unsupported conductor.
    evidence["reason"] in (nothing, "unsupported_earth_conductor") ||
        return (k=1.0, reason="unresolved_roles")
    in_series && return (k=1.0, reason="series_winding")
    evidence["resolved_roles"] == ["phase", "phase"] || return (k=1.0, reason=nothing)
    _phase_to_phase_factor(ctx, bus, _labels(terminals))
end

# The factors of the windings of one isolating unit, in winding order.
function _winding_factors(ctx::_WindingContext, subtype, xfmr)::Vector{_WindingFactor}
    line_to_neutral = (k=1.0, reason=nothing)
    if subtype == "n_winding"
        ws = _nw_windings(xfmr)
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
