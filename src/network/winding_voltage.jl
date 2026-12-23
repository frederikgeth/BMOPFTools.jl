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
#   earthed_phase     a phase conductor of the zone is held at earth, so the
#                     others are not at v_nom/√3 to the reference (corner-
#                     grounded delta, or a coil with one end earthed)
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
    high_leg::Set{Tuple{String,String}}
end

function _WindingContext(net::Dict{String,Any}, zone=_copper_zones(net))
    roles = _index_roles(net)
    _WindingContext(net, roles, zone, _earthed_phase_zones(net, roles, zone),
                    _high_leg_power_units(net))
end

_table(net, key) = (t = get(net, key, nothing); t isa AbstractDict ? t : Dict{String,Any}())
_labels(x) = x isa AbstractVector ? String[string(t) for t in x] : String[]

# Zones in which some but not all phase conductors of a bus are held at earth:
# perfectly grounded, fixed at zero volts by a source, or connected to earth
# through a conductance (a shunt whose row does not sum to zero). A bank that
# earths every phase alike leaves the zone balanced and does not count.
function _earthed_phase_zones(net, roles, zone)
    out = Set{String}()
    roles === nothing && return out
    earthed = Dict{String,Set{String}}()
    mark!(bus, t) = push!(get!(() -> Set{String}(), earthed, string(bus)), t)
    for (id, bus) in _table(net, "bus")
        bus isa AbstractDict || continue
        foreach(t -> mark!(id, t), _labels(get(bus, "perfectly_grounded_terminals", nothing)))
    end
    for (_, source) in _table(net, "voltage_source")
        source isa AbstractDict || continue
        magnitudes = get(source, "v_magnitude", nothing)
        magnitudes isa AbstractVector || continue
        for (t, v) in zip(_labels(get(source, "terminal_map", nothing)), magnitudes)
            v isa Real && iszero(v) && mark!(get(source, "bus", ""), t)
        end
    end
    for (_, shunt) in _table(net, "shunt")
        shunt isa AbstractDict || continue
        terminals = _labels(get(shunt, "terminal_map", nothing))
        for (i, t) in enumerate(terminals)
            row = [get(shunt, "G_$(i)_$j", 0.0) for j in eachindex(terminals)]
            all(g -> g isa Real, row) || continue
            abs(sum(row)) > sqrt(eps()) * maximum(abs, row) && mark!(get(shunt, "bus", ""), t)
        end
    end
    buses = _table(net, "bus")
    for (id, terminals) in earthed
        bus = get(buses, id, nothing)
        bus isa AbstractDict || continue
        phases = [t for t in _labels(get(bus, "terminal_names", nothing))
                  if t in roles.phase && t != get(bus, "neutral_terminal", nothing)]
        any(in(terminals), phases) && !all(in(terminals), phases) && push!(out, zone(id))
    end
    out
end

# Factor of a winding rated phase to phase whatever its labels.
_phase_to_phase_factor(ctx::_WindingContext, bus)::_WindingFactor =
    ctx.zone(bus) in ctx.earthed_zones ? (k=1.0, reason="earthed_phase") : (k=sqrt(3.0), reason=nothing)

# Factor of one two-terminal coil.
function _coil_factor(ctx::_WindingContext, bus, terminals; high_leg=false)::_WindingFactor
    evidence = _device_index_context(ctx.net, "transformer", "",
        Dict{String,Any}("bus" => bus, "terminal_map" => terminals); roles=ctx.roles).evidence
    # An earth terminal is a return here, not an unsupported conductor.
    evidence["reason"] in (nothing, "unsupported_earth_conductor") ||
        return (k=1.0, reason="unresolved_roles")
    evidence["resolved_roles"] == ["phase", "phase"] || return (k=1.0, reason=nothing)
    ctx.roles.inferred && !all(t -> lowercase(t) in _CONVENTION_PHASES, terminals) &&
        return (k=1.0, reason="inferred_roles")
    high_leg && return (k=1.0, reason="high_leg")
    _phase_to_phase_factor(ctx, bus)
end

# The factors of the windings of one isolating unit, in winding order.
function _winding_factors(ctx::_WindingContext, subtype, id, xfmr)::Vector{_WindingFactor}
    line_to_neutral = (k=1.0, reason=nothing)
    if subtype == "n_winding"
        return _WindingFactor[length(w.terminal_map) == 2 ? _coil_factor(ctx, w.bus, w.terminal_map) :
            w.connection == "DELTA" ? _phase_to_phase_factor(ctx, w.bus) : line_to_neutral
            for w in _nw_windings(xfmr)]
    end
    sides = (("bus_from", "terminal_map_from"), ("bus_to", "terminal_map_to"))
    subtype in ("wye_delta", "delta_wye") &&
        return _WindingFactor[_phase_to_phase_factor(ctx, string(get(xfmr, b, ""))) for (b, _) in sides]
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
