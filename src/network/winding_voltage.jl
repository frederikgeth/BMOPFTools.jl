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
#   earthed_phase     a phase conductor of the service is held at earth, so the
#                     others are not at v_nom/√3 to the reference: a
#                     corner-grounded delta, or a coil with one end earthed
#                     (`_earthed_phase_services`)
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
# roles, the services in which a phase conductor is earthed, and the conductors
# that are split-phase legs. `service` maps a bus to a representative of the buses
# joined to it by more than a neutral or earth, whose bond shares no phase
# voltage; `conductor` maps a `(bus, terminal)` to a representative of the
# conductor that lines, closed switches and regulators make of it. Labels are not
# compared between buses: a line may join `a` to `5`.
struct _WindingContext{S,C,R}
    net::Dict{String,Any}
    roles::Union{Nothing,TerminalRoles}
    service::S
    conductor::C
    is_return::R      # whether a terminal has the role of a neutral or earth
    earthed_services::Set{String}
    legs::Set{Tuple{String,String}}
end

# Resolved once per analysis run; read-only for callers.
_winding_context(net::Dict{String,Any}) =
    _memoized(() -> _WindingContext(net), :winding_context, net)

function _WindingContext(net::Dict{String,Any})
    roles = _index_roles(net)
    buses = _table(net, "bus")
    is_return(bus, t) = roles !== nothing && (t in roles.neutral || t in roles.earth ||
        roles.inferred && (b = get(buses, bus, nothing); b isa AbstractDict && t == get(b, "neutral_terminal", nothing)))
    conductor, service = _copper_conductors(net, is_return)
    units = _isolating_units(net)
    _WindingContext(net, roles, service, conductor, is_return,
                    _earthed_phase_services(net, roles, units, service, conductor, is_return),
                    _split_phase_legs(net, roles, units, conductor, service, is_return))
end

_table(net, key) = (t = get(net, key, nothing); t isa AbstractDict ? t : Dict{String,Any}())
_records(table) = (r for r in values(table) if r isa AbstractDict)
_labels(x) = x isa AbstractVector ? String[string(t) for t in x] : String[]

# Without declared roles, only the conventional labels are surely phases.
_surely_phase(roles, is_return, bus, t) = !is_return(bus, t) &&
    (!roles.inferred || lowercase(t) in _CONVENTION_PHASES)

# Two functions: from `(bus, terminal)` to a representative of its conductor, and
# from a bus to a representative of the buses that some conductor other than a
# neutral or earth joins to it.
function _copper_conductors(net, is_return)
    sets = _DisjointSets{Tuple{String,String}}()
    joined = _DisjointSets{String}()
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
            is_return(String(from), t) || is_return(String(to), u) || _ds_union!(joined, String(from), String(to))
        end
    end
    (bus, t) -> _ds_find!(sets, (String(bus), String(t))), bus -> _ds_find!(joined, String(bus))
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
# the weakest one on the other phases of a service that floats otherwise. The weaker
# end of a two-wire winding is then within 10 % of its v_nom from earth.
const _EARTHED_END_RATIO = 10.0

# Services in which a phase conductor is held at earth:
#
# - a winding or source uses it, and it is joined to a perfectly grounded terminal,
#   to a neutral or earth, or to a source terminal at zero volts; or
# - a shunt earths it, unequally to the other phases, and nothing else refers the
#   phases to earth: no source, and windings to a return on at most one of them
#   (an earth-return service).
#
# In any other service a shunt is a load, a magnetizing branch or an earthing
# transformer beside phases that something else holds, and does not count.
function _earthed_phase_services(net, roles, units, service, conductor, is_return)
    out = Set{String}()
    roles === nothing && return out
    Conductor = Tuple{String,String}
    buses = _table(net, "bus")
    is_phase(bus, t) = _surely_phase(roles, is_return, bus, t)
    held, fed, used = Set{Conductor}(), Set{String}(), Set{Conductor}()
    for (_, windings) in units, (bus, labels) in windings
        foreach(t -> push!(used, conductor(bus, t)), labels)
    end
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
            push!(used, conductor(bus, t))
            iszero(v) ? push!(held, conductor(bus, t)) : push!(fed, service(bus))
        end
    end
    for (id, bus) in buses
        bus isa AbstractDict || continue
        id = string(id)
        any(t -> is_phase(id, t) && conductor(id, t) in held && conductor(id, t) in used,
            _labels(get(bus, "terminal_names", nothing))) &&
            push!(out, service(id))
    end

    # Per phase conductor of a service without a source, the admittance (S) of its
    # shunts to a return.
    admittance = Dict{Conductor,ComplexF64}()
    shunted = Set{String}()
    for shunt in _records(_table(net, "shunt"))
        bus = string(get(shunt, "bus", ""))
        service(bus) in fed && continue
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
            push!(shunted, service(bus))
        end
    end
    isempty(shunted) && return out
    phases, referred = Dict{String,Set{Conductor}}(), Dict{String,Set{Conductor}}()
    for (_, windings) in units, (bus, labels) in windings
        s = service(bus)
        s in shunted || continue
        own = [conductor(bus, t) for t in labels if is_phase(bus, t)]
        union!(get!(() -> Set{Conductor}(), phases, s), own)
        length(own) < length(labels) && union!(get!(() -> Set{Conductor}(), referred, s), own)
    end
    for (s, conductors) in phases
        length(conductors) > 1 && length(get(referred, s, ())) <= 1 || continue
        weak, strong = extrema(abs(get(admittance, c, 0.0im)) for c in conductors)
        strong > _EARTHED_END_RATIO * weak && push!(out, s)
    end
    out
end

# The phase conductors that are not 120° from another phase of their service, as
# far as the units and sources state it themselves:
#
# - the two outer terminals of a center-tap secondary;
# - phases of one service (`service`: buses joined by more than a neutral) whose
#   coils to a return share one primary coil, so that they are in phase or 180°
#   apart: two units, or one `n_winding` unit. A three-phase wye winding on the
#   conductor shows that it belongs to a three-phase system instead;
# - two phases that voltage sources on one bus declare at angles not 120° apart.
function _split_phase_legs(net, roles, units, conductor, service, is_return)
    Conductor = Tuple{String,String}
    legs = Set{Conductor}()
    roles === nothing && return legs
    # An undeclared label that may name a return counts as one here.
    maybe_return(bus, t) = !_surely_phase(roles, is_return, bus, t)
    # (conductors of a coil, service of the other winding) -> the phases there
    shared = Dict{Tuple{Vector{Conductor},String},Set{Conductor}}()
    three_phase = Set{Conductor}()
    for (subtype, windings) in units
        if subtype == "center_tap" && length(windings[2][2]) == 3
            bus, labels = windings[2]
            push!(legs, conductor(bus, labels[1]), conductor(bus, labels[3]))
        end
        for (bus, labels) in windings
            phases = [conductor(bus, t) for t in labels if !maybe_return(bus, t)]
            2 < length(phases) < length(labels) && union!(three_phase, phases)
        end
        for (i, (bus, labels)) in enumerate(windings), (j, (other, map)) in enumerate(windings)
            i != j && bus != other && length(labels) == length(map) == 2 || continue
            count(t -> maybe_return(other, t), map) == 1 || continue
            # Returns count as one conductor, wherever they are earthed.
            coil = sort!([is_return(bus, t) ? ("", "") : conductor(bus, t) for t in labels])
            push!(get!(() -> Set{Conductor}(), shared, (coil, service(other))),
                  conductor(other, map[findfirst(t -> !maybe_return(other, t), map)]))
        end
    end
    for phases in values(shared)
        setdiff!(phases, three_phase)
        length(phases) > 1 && union!(legs, phases)
    end
    declared = Dict{String,Vector{Tuple{Conductor,Float64}}}()
    for source in _records(_table(net, "voltage_source"))
        bus = string(get(source, "bus", ""))
        magnitudes, angles = get(source, "v_magnitude", nothing), get(source, "v_angle", nothing)
        magnitudes isa AbstractVector && angles isa AbstractVector || continue
        entries = collect(zip(_labels(get(source, "terminal_map", nothing)), magnitudes, angles))
        # A phase at zero volts is earthed (`_earthed_phase_services`).
        any(v isa Real && iszero(v) && !maybe_return(bus, t) for (t, v, _) in entries) && continue
        for (t, v, angle) in entries
            !is_return(bus, t) && v isa Real && !iszero(v) && angle isa Real && isfinite(angle) || continue
            push!(get!(() -> Tuple{Conductor,Float64}[], declared, bus), (conductor(bus, t), Float64(angle)))
        end
    end
    for phases in values(declared), (i, (p, α)) in enumerate(phases), (q, β) in phases[i+1:end]
        apart = abs(rem2pi(α - β, RoundNearest))
        # Halfway to the 90° of a two-phase supply; an unbalanced source is nearer.
        p != q && abs(apart - 2π / 3) > π / 12 && push!(legs, p, q)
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
    ctx.service(bus) in ctx.earthed_services ? (k=1.0, reason="earthed_phase") : (k=sqrt(3.0), reason=nothing)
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
