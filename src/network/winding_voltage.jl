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
# conductors are 120° apart: it reads a coil across the two legs of a
# split-phase service as a three-phase pair. Where the case shows that the
# rule does not apply (`reason` below), k is undecided and the caller keeps the
# raw `v_nom` ratio:
#
#   earthed_phase     a phase conductor of the zone is held at earth, or may be
#                     through an impedance, so the others are not at v_nom/√3 to
#                     the reference (corner-grounded delta, or a coil with one
#                     end earthed)
#   series_midpoint   the coil ends where two coils join in series, as inside a
#                     zig-zag winding, so it carries part of a phase voltage
#   high_leg          a power unit of a high-leg delta bank
#                     (`_high_leg_power_units`): its bus is referred to the
#                     center tap of the lighting unit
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
# roles, the zones in which a phase conductor is earthed, and the high-leg power
# units as `(subtype, id)`. `zone` maps a bus to its copper zone (`_copper_zones`).
struct _WindingContext{Z}
    net::Dict{String,Any}
    roles::Union{Nothing,TerminalRoles}
    zone::Z
    earthed_zones::Set{String}
    midpoints::Set{Tuple{String,String}}
    high_leg::Set{Tuple{String,String}}
end

function _WindingContext(net::Dict{String,Any}, zone=_copper_zones(net);
                         high_leg=_high_leg_power_units(net))
    roles = _index_roles(net)
    _WindingContext(net, roles, zone, _earthed_phase_zones(net, roles, zone),
                    _series_midpoints(net, roles), high_leg)
end

_table(net, key) = (t = get(net, key, nothing); t isa AbstractDict ? t : Dict{String,Any}())
_records(table) = (r for r in values(table) if r isa AbstractDict)
_labels(x) = x isa AbstractVector ? String[string(t) for t in x] : String[]

# Zones in which a phase conductor is held at earth, or may be.
#
# A perfectly grounded phase, one a source fixes at zero volts, and one that a
# line, closed switch or regulator joins to a neutral or earth always count. An
# impedance to earth or to a neutral (a shunt) is a load on a conductor that a
# source feeds. On any other conductor it may be what holds the phase, so paths
# that differ between the phases leave the zone undecided; they are not weighed
# against the rest of the network.
function _earthed_phase_zones(net, roles, zone)
    out = Set{String}()
    roles === nothing && return out
    buses = _table(net, "bus")
    record(id) = (bus = get(buses, id, nothing); bus isa AbstractDict ? bus : Dict{String,Any}())
    grounded = Dict{String,Set{String}}(string(id) =>
        Set(_labels(get(record(id), "perfectly_grounded_terminals", nothing))) for id in keys(buses))
    nowhere = Set{String}()
    # Without declared roles, only the conventional labels are surely phases.
    is_phase(bus, t) = !(t in roles.neutral || t in roles.earth) &&
        t != get(record(bus), "neutral_terminal", nothing) &&
        (!roles.inferred || lowercase(t) in _CONVENTION_PHASES)
    is_return(bus, t) = t in get(grounded, bus, nowhere) || !is_phase(bus, t)

    # Per zone and phase label, the strength (S) of its impedances to earth, zero
    # where there is none.
    impedant = Dict{String,Dict{String,Float64}}()
    phase!(bus, t, strength=0.0) = if is_phase(bus, t)
        strengths = get!(() -> Dict{String,Float64}(), impedant, zone(bus))
        strengths[t] = get(strengths, t, 0.0) + strength
    end
    hold!(bus, t) = is_phase(bus, t) && push!(out, zone(bus))
    for id in keys(buses)
        foreach(t -> phase!(string(id), t), _labels(get(record(id), "terminal_names", nothing)))
        foreach(t -> hold!(string(id), t), grounded[string(id)])
    end
    transformers = _table(net, "transformer")
    for subtype in keys(transformers), unit in _records(_table(transformers, subtype))
        windings = get(unit, "windings", nothing)
        for w in (windings isa AbstractVector ? windings : ())
            w isa AbstractDict || continue
            foreach(t -> phase!(string(get(w, "bus", "")), t), _labels(get(w, "terminal_map", nothing)))
        end
        for side in ("from", "to")
            foreach(t -> phase!(string(get(unit, "bus_$side", "")), t),
                    _labels(get(unit, "terminal_map_$side", nothing)))
        end
    end
    # Conductors joined by lines, closed switches and regulators.
    joined = Dict{Tuple{String,String},Vector{Tuple{String,String}}}()
    for table in (_table(net, "line"), _table(net, "switch"),
                  (_table(transformers, subtype) for subtype in GALVANIC_CONTINUOUS_SUBTYPES)...),
        branch in _records(table)

        get(branch, "open_switch", false) === true && continue
        from, to = string(get(branch, "bus_from", "")), string(get(branch, "bus_to", ""))
        for (t, u) in zip(_labels(get(branch, "terminal_map_from", nothing)),
                          _labels(get(branch, "terminal_map_to", nothing)))
            is_return(to, u) && hold!(from, t)
            is_return(from, t) && hold!(to, u)
            push!(get!(() -> Tuple{String,String}[], joined, (from, t)), (to, u))
            push!(get!(() -> Tuple{String,String}[], joined, (to, u)), (from, t))
        end
    end
    # Phase conductors on which a source fixes a nonzero voltage.
    fed = Set{Tuple{String,String}}()
    for source in _records(_table(net, "voltage_source"))
        bus = string(get(source, "bus", ""))
        magnitudes = get(source, "v_magnitude", nothing)
        magnitudes isa AbstractVector || continue
        for (t, v) in zip(_labels(get(source, "terminal_map", nothing)), magnitudes)
            v isa Real && is_phase(bus, t) || continue
            iszero(v) ? hold!(bus, t) : push!(fed, (bus, t))
        end
    end
    queue = collect(fed)
    while !isempty(queue)
        for conductor in get(joined, pop!(queue), ())
            is_phase(conductor...) && !(conductor in fed) || continue
            push!(fed, conductor)
            push!(queue, conductor)
        end
    end
    for shunt in _records(_table(net, "shunt"))
        bus = string(get(shunt, "bus", ""))
        terminals = _labels(get(shunt, "terminal_map", nothing))
        for (i, t) in enumerate(terminals)
            (bus, t) in fed && continue
            # What does not flow to another phase conductor flows to earth or a
            # neutral. Capacitive susceptance is line charging or a capacitor.
            to_return(part) = sum((x = get(shunt, "$(part)_$(i)_$j", 0.0); x isa Real ? Float64(x) : 0.0)
                                  for (j, u) in enumerate(terminals) if !is_return(bus, u); init=0.0)
            own(part) = (x = get(shunt, "$(part)_$(i)_$i", 0.0); x isa Real ? abs(Float64(x)) : 0.0)
            g, b = max(to_return("G"), 0.0), max(-to_return("B"), 0.0)
            # Below this, rounding of a row that sums to zero.
            max(g, b) > sqrt(eps()) * max(own("G"), own("B")) && phase!(bus, t, hypot(g, b))
        end
    end
    for (z, strengths) in impedant
        weakest, strongest = extrema(values(strengths))
        weakest < strongest * (1 - sqrt(eps())) && push!(out, z)
    end
    out
end

# Phase terminals that join a coil from a phase conductor to a coil from a
# neutral or earth, and to which nothing but transformer coils connects. A shunt
# does not count as a connection, because it may be the magnetizing branch of the
# coil; the labels a, b, c and 1, 2, 3 name the conductors of the bus.
function _series_midpoints(net, roles)
    from_phase, from_return, used = (Set{Tuple{String,String}}() for _ in 1:3)
    roles === nothing && return used
    is_return(t) = t in roles.neutral || t in roles.earth
    function visit!(bus, terminals, coil)
        bus, labels = string(bus), _labels(terminals)
        if coil && length(labels) == 2
            for (t, other) in (labels, reverse(labels))
                push!(is_return(other) ? from_return : from_phase, (bus, t))
            end
        else
            foreach(t -> push!(used, (bus, t)), labels)
        end
    end
    function visit_sides!(record, coil)
        for (bus, terminals) in (("bus", "terminal_map"), ("bus_from", "terminal_map_from"),
                                 ("bus_to", "terminal_map_to"))
            haskey(record, bus) && visit!(record[bus], get(record, terminals, nothing), coil)
        end
    end
    for (family, table) in net
        family in ("bus", "transformer", "shunt") && continue
        foreach(record -> visit_sides!(record, false), _records(_table(net, family)))
    end
    transformers = _table(net, "transformer")
    for subtype in keys(transformers), unit in _records(_table(transformers, subtype))
        coil = !(subtype in GALVANIC_CONTINUOUS_SUBTYPES)
        visit_sides!(unit, coil)
        windings = get(unit, "windings", nothing)
        foreach(w -> w isa AbstractDict && visit_sides!(w, coil), windings isa AbstractVector ? windings : ())
    end
    filter!(((_, t),) -> !is_return(t) && !(lowercase(t) in _CONVENTION_PHASES),
            setdiff!(intersect!(from_phase, from_return), used))
end

# Factor of a winding rated phase to phase whatever its labels.
function _phase_to_phase_factor(ctx::_WindingContext, bus, terminals)::_WindingFactor
    ctx.roles === nothing && return (k=1.0, reason="unresolved_roles")
    ctx.roles.inferred && !all(t -> lowercase(t) in _CONVENTION_PHASES, terminals) &&
        return (k=1.0, reason="inferred_roles")
    ctx.zone(bus) in ctx.earthed_zones ? (k=1.0, reason="earthed_phase") : (k=sqrt(3.0), reason=nothing)
end

# Factor of one two-terminal coil.
function _coil_factor(ctx::_WindingContext, bus, terminals; high_leg=false)::_WindingFactor
    evidence = _device_index_context(ctx.net, "transformer", "",
        Dict{String,Any}("bus" => bus, "terminal_map" => terminals); roles=ctx.roles).evidence
    # An earth terminal is a return here, not an unsupported conductor.
    evidence["reason"] in (nothing, "unsupported_earth_conductor") ||
        return (k=1.0, reason="unresolved_roles")
    any(t -> (string(bus), string(t)) in ctx.midpoints, terminals) &&
        return (k=1.0, reason="series_midpoint")
    evidence["resolved_roles"] == ["phase", "phase"] || return (k=1.0, reason=nothing)
    high_leg && return (k=1.0, reason="high_leg")
    _phase_to_phase_factor(ctx, bus, terminals)
end

# The factors of the windings of one isolating unit, in winding order.
function _winding_factors(ctx::_WindingContext, subtype, id, xfmr)::Vector{_WindingFactor}
    line_to_neutral = (k=1.0, reason=nothing)
    if subtype == "n_winding"
        return _WindingFactor[length(w.terminal_map) == 2 ? _coil_factor(ctx, w.bus, w.terminal_map) :
            w.connection == "DELTA" ? _phase_to_phase_factor(ctx, w.bus, w.terminal_map) : line_to_neutral
            for w in _nw_windings(xfmr)]
    end
    sides = (("bus_from", "terminal_map_from"), ("bus_to", "terminal_map_to"))
    # Both sides are rated phase to phase, so the labels cannot matter.
    subtype in ("wye_delta", "delta_wye") &&
        return _WindingFactor[_phase_to_phase_factor(ctx, string(get(xfmr, b, "")), ()) for (b, _) in sides]
    high_leg = (subtype, string(id)) in ctx.high_leg
    return _WindingFactor[
        (terminals = get(xfmr, m, nothing);
         terminals isa AbstractVector && length(terminals) == 2 ?
             _coil_factor(ctx, string(get(xfmr, b, "")), terminals; high_leg) : line_to_neutral)
        for (b, m) in sides]
end

# Ratio of the per-conductor nominals across two windings. Equal factors leave
# the raw ratio exactly as it is, and so does an undecided one.
function _per_conductor_ratio(v_from, f_from::_WindingFactor, v_to, f_to::_WindingFactor)
    raw = v_to / v_from
    f_from.reason === nothing && f_to.reason === nothing ? raw * (f_from.k / f_to.k) : raw
end
