# The nominal voltages that the voltage bounds of a bus are fractions of: from each
# phase conductor to earth or the neutral, and between each pair of phase conductors.
#
# The bus level L is one number per bus, per conductor (`voltage_level_analysis`).
# It is the voltage of a conductor to the return only on a service that something
# refers to earth, and √3 L is the voltage of a pair only if the two conductors are
# 120° apart. This file says where that holds, on top of the connection roles in
# `network/winding_voltage.jl` and `validation/connection_voltage.jl`, and gives no
# value anywhere else. A bound is enforced, so unlike those files it does not assume
# that two phases nothing is known about are 120° apart, and it does not use a level
# that rests on an undecided winding.
#
# A conductor to the return stands at
#
#   √3 L   on the high leg of a verified high-leg delta bank;
#   L      on any other service that a source or a winding refers to a return.
#
# A pair stands at, in this order,
#
#   |e^jα - e^jβ| L  for the angles the bus declares in `va_nom`;
#   v_nom   of the supply-side winding across the two conductors;
#   |U - V| of the phasors that voltage sources declare for the two conductors;
#   2 L     between a leg and the high leg of a verified high-leg bank;
#   √3 L or 2 L where the windings that supply the two conductors are shown to be
#           120° or 180° apart by the conductors their other sides end at
#           (`_supply_relation`).
#
# The reasons for giving no value:
#
#   undecided_level     L comes through a winding whose far side the case does not
#                       settle, for example a unit across the legs of a split-phase
#                       service (`_level_unsettled`)
#   earthed_phase       a phase of the service is held at earth (corner-grounded delta)
#   floating_service    nothing refers the service to earth
#   split_phase         a further conductor on a split-phase service that is not a
#                       verified high leg
#   no_supply           no source or winding feeds the conductor
#   inferred_roles      the winding that feeds the conductor also ends at a terminal
#                       whose role the case neither declares nor shows
#                       (`_shown_returns`)
#   return_conductor    the conductor is a second neutral or earth (`vuf_max` only)
#   unequal_pairs       the voltages between the three phases differ (`vuf_max` only)
#   isolated_neutral    the neutral of the bus is a star point of loads or capacitors,
#                       tied to no source, winding or earth
#   pair_in_phase       the case declares no voltage between the two conductors
#   ratings_disagree    windings across the same two conductors have unequal ratings
#   pair_undetermined   nothing shows the angle between the two conductors

const _LabelPair = Tuple{String,String}

# One supply-side coil of a conductor: the two terminals of the coil on the side
# nearer the source, first the one in phase with this conductor's end, as conductors
# (`nothing` for a return), and the terminal roll of the unit.
const _SupplyCoil = @NamedTuple{head::Union{Nothing,_Conductor}, tail::Union{Nothing,_Conductor}, roll::Int}

struct _ConductorNominals{C}
    cv::C
    unsettled::Set{String}                                  # buses whose level is undecided
    referenced::Set{String}                                 # services referred to a return
    neutral::Set{_Conductor}                                # returns tied to the supply
    supplied::Set{_Conductor}                               # phases a source or winding feeds
    unproven::Set{_Conductor}                               # fed if an undeclared label is a return
    rated::Dict{Tuple{_Conductor,_Conductor},Vector{Float64}} # supply-side windings across a pair
    to_return::Dict{_Conductor,Vector{_SupplyCoil}}         # supply-side coils to a return
    across::Dict{_Conductor,Vector{Tuple{_Conductor,_SupplyCoil}}}  # coils to another phase
    three_phase::Dict{_Conductor,Set{Int}}                  # three-phase supply windings
    primaries::Vector{Vector{_Conductor}}                   # phases on the other side of each
    relation::Dict{Tuple{_Conductor,_Conductor},Union{Nothing,Float64}}
end

function _ConductorNominals(net::Dict{String,Any}, levels::AbstractDict)
    net = _with_shown_returns(net)
    cv = _ConnectionVoltages(net, Dict{String,Float64}(levels))
    ctx = cv.context
    conductor, service, is_return = ctx.conductor, ctx.service, ctx.is_return
    nominals = _ConductorNominals(cv, Set{String}(), Set{String}(service(first(c)) for c in cv.referred),
        Set{_Conductor}(), Set{_Conductor}(), Set{_Conductor}(), Dict{Tuple{_Conductor,_Conductor},Vector{Float64}}(),
        Dict{_Conductor,Vector{_SupplyCoil}}(), Dict{_Conductor,Vector{Tuple{_Conductor,_SupplyCoil}}}(),
        Dict{_Conductor,Set{Int}}(), Vector{_Conductor}[],
        Dict{Tuple{_Conductor,_Conductor},Union{Nothing,Float64}}())

    # Conductors a source, an earth connection or a winding holds.
    source_buses = Set{String}()
    earthed = Set{_Conductor}()
    for source in _records(_table(net, "voltage_source"))
        bus = string(get(source, "bus", ""))
        push!(source_buses, bus)
        for t in _labels(get(source, "terminal_map", nothing))
            push!(is_return(bus, t) ? nominals.neutral : nominals.supplied, conductor(bus, t))
        end
    end
    for (id, bus) in _table(net, "bus")
        bus isa AbstractDict || continue
        id = string(id)
        for t in _labels(get(bus, "perfectly_grounded_terminals", nothing))
            push!(nominals.neutral, conductor(id, t))
            push!(earthed, conductor(id, t))
        end
        id in source_buses || continue
        for t in _labels(get(bus, "terminal_names", nothing))
            is_return(id, t) && push!(nominals.neutral, conductor(id, t))
        end
    end
    for shunt in _records(_table(net, "shunt"))
        bus, map = string(get(shunt, "bus", "")), _labels(get(shunt, "terminal_map", nothing))
        all(t -> is_return(bus, t), map) && union!(nominals.neutral, (conductor(bus, t) for t in map))
    end

    units = _supply_units(net)
    phases_of = [[[conductor(bus, t) for t in labels if !is_return(bus, t)] for (bus, labels, _, _) in unit.windings] for unit in units]
    depth = _conductor_depths(phases_of, nominals.supplied, earthed)
    for (unit, phases) in zip(units, phases_of), (j, (bus, labels, v, delta)) in enumerate(unit.windings)
        for t in labels
            is_return(bus, t) && push!(nominals.neutral, conductor(bus, t))
        end
        # A one-terminal winding has its other end at earth.
        length(labels) == length(phases[j]) == 1 && push!(nominals.referenced, service(bus))
        for (i, (other, map, _, _)) in enumerate(unit.windings)
            (i == j || isempty(phases[i])) && continue
            supply = _winding_depth(depth, phases[i], earthed)
            new = Set{_Conductor}(c for c in phases[j] if supply < get(depth, c, -1))
            isempty(new) || _add_supply!(nominals, unit, bus, labels, new, v, delta, other, map)
        end
    end
    if ctx.roles !== nothing && ctx.roles.inferred
        sure = [[[conductor(bus, t) for t in labels if _surely_phase(ctx.roles, is_return, bus, t)]
                 for (bus, labels, _, _) in unit.windings] for unit in units]
        reachable = _conductor_depths(sure, nominals.supplied, earthed)
        for windings in phases_of, w in windings
            any(c -> haskey(reachable, c) && !haskey(depth, c), w) && union!(nominals.unproven, w)
        end
    end
    union!(nominals.supplied, keys(depth))
    _level_unsettled!(nominals, net, units, phases_of, depth, earthed)
    nominals
end

# The network with the roles that it shows but does not declare. Without
# `terminal_conventions` every label that is not a neutral by convention counts as a
# phase, so in a case numbered 1 to 4 the neutral `4` does. Such a label is a return
# where every terminal with it that something connects to is on a conductor that is
#
# - perfectly grounded;
# - held at zero volts by a voltage source; or
# - the fourth end of a winding, source or load whose other ends are a, b, c or 1, 2, 3.
#
# None of these makes a return of a conductor that is a corner of a delta
# (`_delta_corners`): an earthed corner is a phase at 0 V. Otherwise the label keeps its
# role, which then counts as decided if a corner of a delta shows it.
# Only the nominals of the voltage bounds use this; the levels and the terminal order of
# the bound arrays do not.
function _with_shown_returns(net)
    returns, settled = _shown_labels(net)
    isempty(returns) && !settled && return net
    roles = _index_roles(net)
    merge(net, Dict{String,Any}("terminal_conventions" => Dict{String,Any}(
        "phase" => sort!(collect(setdiff(roles.phase, returns))),
        "neutral" => sort!(collect(union(roles.neutral, returns))),
        "earth" => sort!(collect(roles.earth)))))
end

_shown_returns(net) = first(_shown_labels(net))

# Those labels, and whether every other label that is not one of a, b, c or 1, 2, 3 is
# shown to be a phase: it names a corner of a delta and no conductor that is shown to
# be a return.
function _shown_labels(net)
    returns = Set{String}()
    out = (returns, false)
    roles = _index_roles(net)
    roles !== nothing && roles.inferred || return out
    open_labels = filter(t -> !(lowercase(t) in _CONVENTION_PHASES), roles.phase)
    isempty(open_labels) && return out
    buses = _table(net, "bus")
    # A neutral named bus by bus would be lost in a declaration for the whole case.
    all(bus -> (n = get(bus, "neutral_terminal", nothing); n === nothing || n in roles.neutral), _records(buses)) || return out
    conductor, _ = _copper_conductors(net, (_, _) -> false)
    shown = Set{_Conductor}()
    function fourth!(bus, map)
        length(map) == 4 && bus isa AbstractString || return
        rest = [t for t in map if !(lowercase(t) in _CONVENTION_PHASES)]
        length(rest) == 1 && push!(shown, conductor(bus, only(rest)))
    end
    for (id, bus) in buses
        bus isa AbstractDict || continue
        foreach(t -> push!(shown, conductor(id, t)), _labels(get(bus, "perfectly_grounded_terminals", nothing)))
    end
    for (_, windings) in _isolating_units(net), (bus, labels) in windings
        fourth!(bus, labels)
    end
    for load in _records(_table(net, "load"))
        fourth!(get(load, "bus", nothing), _labels(get(load, "terminal_map", nothing)))
    end
    for source in _records(_table(net, "voltage_source"))
        bus, map, volts = get(source, "bus", nothing), _labels(get(source, "terminal_map", nothing)), get(source, "v_magnitude", nothing)
        fourth!(bus, map)
        bus isa AbstractString && volts isa AbstractVector || continue
        foreach(((t, v),) -> v isa Real && iszero(v) && push!(shown, conductor(bus, t)), zip(map, volts))
    end
    corners = _delta_corners(net, conductor, roles)
    setdiff!(shown, corners)
    connected = _connected_terminals(net)
    settled = true
    for t in open_labels
        ends = [conductor(bus, u) for (bus, u) in connected if u == t]
        if !isempty(ends) && all(in(shown), ends)
            push!(returns, t)
        else
            settled &= any(in(corners), ends) && !any(in(shown), ends)
        end
    end
    returns, settled
end

# The conductors that are shown to be a corner of a delta: an end of a three-terminal
# delta winding, load, generator or capacitor; the terminal that a source holds at 0 V
# between two others as far from each other as from it; or where two two-terminal
# windings of an open or closed delta meet.
function _delta_corners(net, conductor, roles)
    out = Set{_Conductor}()
    corners!(bus, map) = length(map) == 3 && bus isa AbstractString && union!(out, (conductor(bus, t) for t in map))
    returns = Set{_Conductor}(conductor(string(id), t) for (id, bus) in _table(net, "bus") if bus isa AbstractDict
        for t in union(_labels(get(bus, "perfectly_grounded_terminals", nothing)),
                       filter(in(union(roles.neutral, roles.earth)), _labels(get(bus, "terminal_names", nothing)))))
    # Two-terminal windings by the conductor `t` they end at: their other end, and the
    # two ends of the winding on the other side, the one that goes with `t` last.
    ends = Dict{_Conductor,Vector{NTuple{3,_Conductor}}}()
    for unit in _supply_units(net), (j, (bus, labels, _, delta)) in enumerate(unit.windings)
        delta && corners!(bus, labels)
        length(labels) == 2 || continue
        x, t = conductor(bus, labels[1]), conductor(bus, labels[2])
        for (i, (other, map, _, _)) in enumerate(unit.windings)
            i != j && length(map) == 2 || continue
            p, q = conductor(other, map[1]), conductor(other, map[2])
            prod(unit.roll) < 0 && ((p, q) = (q, p))
            push!(get!(() -> NTuple{3,_Conductor}[], ends, t), (x, p, q))
            push!(get!(() -> NTuple{3,_Conductor}[], ends, x), (t, q, p))
        end
    end
    # On a star the voltages to `t` are 120° or 180° apart, on a delta 60°. Two phases
    # to one return are 120° apart the same way round and 60° head to tail; two sides
    # of a delta are the other way.
    for (t, windings) in ends, (x, p, q) in windings, (y, r, s) in windings
        (x == y || minmax(p, q) == minmax(r, s)) && continue
        same_way, head_to_tail = p == r || q == s, p == s || q == r
        shared = same_way ? (p == r ? p : q) : head_to_tail ? (p == s ? p : q) : nothing
        shared === nothing || same_way == (shared in returns) || push!(out, t)
    end
    for device in Iterators.flatten((_records(_table(net, "load")), _records(_table(net, "generator")), _records(_table(net, "capacitor"))))
        uppercase(string(get(device, "configuration", ""))) == "DELTA" &&
            corners!(get(device, "bus", nothing), _labels(get(device, "terminal_map", nothing)))
    end
    for source in _records(_table(net, "voltage_source"))
        bus, map = get(source, "bus", nothing), _labels(get(source, "terminal_map", nothing))
        volts, angles = get(source, "v_magnitude", nothing), get(source, "v_angle", nothing)
        bus isa AbstractString && volts isa AbstractVector && angles isa AbstractVector &&
            length(map) == length(volts) == length(angles) == 3 && all(x -> x isa Real, volts) && all(x -> x isa Real, angles) || continue
        sides = [abs(volts[i] * cis(angles[i]) - volts[j] * cis(angles[j])) for (i, j) in ((1, 2), (1, 3), (2, 3))]
        lo, hi = extrema(sides)
        any(iszero, volts) && hi - lo <= _SPANNING_RATING_TOL * hi && corners!(bus, map)
    end
    out
end

# The isolating units as `(subtype, id, roll, windings)`, each winding as in
# `_rated_windings`.
function _supply_units(net)
    units = @NamedTuple{subtype::String, id::String, roll::Vector{Int},
                        windings::Vector{Tuple{String,Vector{String},Float64,Bool}}}[]
    transformers = _table(net, "transformer")
    for subtype in sort!(collect(keys(transformers)))
        subtype in GALVANIC_CONTINUOUS_SUBTYPES && continue
        table = _table(transformers, subtype)
        for id in sort!(collect(keys(table)))
            unit = table[id]
            unit isa AbstractDict || continue
            windings = Tuple{String,Vector{String},Float64,Bool}[_rated_windings(subtype, unit)...]
            roll = subtype in WINDING_LIST_SUBTYPES ? Int[w.delta_roll for w in _nw_windings(unit)] : ones(Int, length(windings))
            push!(units, (subtype=subtype, id=string(id), roll=roll, windings=windings))
        end
    end
    units
end

# Number of isolating units between a phase conductor and the nearest source: a
# winding whose phase conductors are all reached reaches those of the other windings.
# An earthed conductor needs no source, so it does not keep a winding from counting.
# By conductor rather than by bus, because the two sides of an open-delta regulator
# bank share one conductor.
function _conductor_depths(phases_of, sources, earthed)
    depth = Dict{_Conductor,Int}(c => 0 for c in sources)
    round, grew = 0, true
    while grew
        round += 1
        reached = Set{_Conductor}()
        for windings in phases_of
            any(w -> any(c -> haskey(depth, c), w) && all(c -> haskey(depth, c) || c in earthed, w), windings) || continue
            for w in windings, c in w
                haskey(depth, c) || push!(reached, c)
            end
        end
        grew = !isempty(reached)
        for c in reached
            depth[c] = round
        end
    end
    depth
end

# Depth of a winding: that of its farthest conductor, where an earthed one that no
# source reaches does not count unless they all are.
function _winding_depth(depth, phases, earthed)
    live = [depth[c] for c in phases if haskey(depth, c)]
    isempty(live) || !all(c -> haskey(depth, c) || c in earthed, phases) ? typemax(Int) : maximum(live)
end

# Record what winding `labels` at `bus` supplies, from the winding `map` at `other`
# of the same unit. `new` are its phase conductors that are farther from the source
# than that winding.
function _add_supply!(nominals, unit, bus, labels, new, v, delta, other, map)
    ctx = nominals.cv.context
    own(t) = ctx.conductor(bus, t)
    primary(t) = ctx.is_return(other, t) ? nothing : ctx.conductor(other, t)
    rate!(p, q, x) = p == q || !(isfinite(x) && x > 0) ||
        push!(get!(() -> Float64[], nominals.rated, _conductor_pair(p, q)), x)
    phases = [t for t in labels if !ctx.is_return(bus, t)]
    supplies(t) = own(t) in new
    if unit.subtype == "center_tap" && length(labels) == 3
        rate!(own(labels[1]), own(labels[3]), 2v)
    elseif length(phases) >= 3
        push!(nominals.primaries, [ctx.conductor(other, t) for t in map if !ctx.is_return(other, t)])
        for t in filter(supplies, phases)
            push!(get!(() -> Set{Int}(), nominals.three_phase, own(t)), length(nominals.primaries))
        end
        delta && length(phases) == 3 || return
        for i in 1:3, j in i+1:3
            rate!(own(phases[i]), own(phases[j]), v)
        end
    elseif length(labels) == length(map) == 1
        push!(get!(() -> _SupplyCoil[], nominals.to_return, own(only(labels))), _SupplyCoil((primary(only(map)), nothing, 1)))
    elseif length(labels) == 2
        length(phases) == 2 && rate!(own(labels[1]), own(labels[2]), v)
        length(map) == 2 || return
        roll = prod(unit.roll)
        coils = ((labels[1], labels[2], _SupplyCoil((primary(map[1]), primary(map[2]), roll))),
                 (labels[2], labels[1], _SupplyCoil((primary(map[2]), primary(map[1]), roll))))
        for (t, u, coil) in coils
            supplies(t) || continue
            u in phases ? push!(get!(() -> Tuple{_Conductor,_SupplyCoil}[], nominals.across, own(t)), (own(u), coil)) :
                push!(get!(() -> _SupplyCoil[], nominals.to_return, own(t)), coil)
        end
    end
    return
end

# Voltage between two conductors over the voltage of each to a common point: √3
# (120° apart), 2 (180°), 0 (in phase), or `nothing` when nothing shows it. Only the
# conductors that windings end at are compared; no angle is propagated.
function _supply_relation(nominals::_ConductorNominals, c::_Conductor, d::_Conductor)
    c == d && return 0.0
    key = _conductor_pair(c, d)
    # `nothing` while in progress: each step goes one unit nearer the source.
    haskey(nominals.relation, key) && return nominals.relation[key]
    nominals.relation[key] = nothing
    nominals.relation[key] = _find_supply_relation(nominals, c, d)
end

function _find_supply_relation(nominals, c, d)
    a, b = nominals.cv.phasor(c...), nominals.cv.phasor(d...)
    if a !== nothing && b !== nothing && !iszero(a) && !iszero(b)
        return _known_factor(abs(a - b) / max(abs(a), abs(b)))
    end
    for k in intersect(get(nominals.three_phase, c, ()), get(nominals.three_phase, d, ()))
        phases = nominals.primaries[k]
        length(phases) >= 3 && all(_supply_relation(nominals, phases[i], phases[j]) == sqrt(3.0)
            for i in eachindex(phases) for j in i+1:length(phases)) && return sqrt(3.0)
    end
    for x in get(nominals.to_return, c, ()), y in get(nominals.to_return, d, ())
        relation = _coil_relation(nominals, x, y)
        relation === nothing || return relation
    end
    # The open side of an open delta: c to m, and m to d.
    for (m, x) in get(nominals.across, c, ()), (n, y) in get(nominals.across, d, ())
        m == n && m != d && n != c || continue
        toward_d = _SupplyCoil((y.tail, y.head, y.roll))
        _coil_relation(nominals, x, toward_d) == sqrt(3.0) && return sqrt(3.0)
    end
    nothing
end

# The same between the voltages of two supply-side coils.
function _coil_relation(nominals, x::_SupplyCoil, y::_SupplyCoil)
    x.roll == y.roll || return nothing
    x.head == y.head && x.tail == y.tail && return 0.0
    x.head == y.tail && x.tail == y.head && return 2.0
    apart(p, q) = p !== nothing && q !== nothing && _supply_relation(nominals, p, q) == sqrt(3.0)
    # Both to a return, the same way round: as far apart as the two phases.
    x.tail === nothing && y.tail === nothing && return _supply_relation(nominals, x.head, y.head)
    x.head === nothing && y.head === nothing && return _supply_relation(nominals, x.tail, y.tail)
    # Two sides of a delta: 120° head to tail, 60° otherwise.
    x.tail == y.head && return apart(x.head, x.tail) && apart(y.head, y.tail) && apart(x.head, y.tail) ? sqrt(3.0) : nothing
    y.tail == x.head && return apart(x.head, x.tail) && apart(y.head, y.tail) && apart(y.head, x.tail) ? sqrt(3.0) : nothing
    nothing
end

# √3 or 2 where a ratio is one of them within the tolerance for ratings, 0 where it
# vanishes, `nothing` otherwise.
function _known_factor(ratio)
    ratio <= _IN_PHASE_PAIR && return 0.0
    for k in (sqrt(3.0), 2.0)
        abs(ratio - k) <= _SPANNING_RATING_TOL * k && return k
    end
    nothing
end

# Buses whose level is not reached, or is reached at another value, when the units
# whose far level is not settled are left out. The high-leg power units, which
# `_build_voltage_adjacency` leaves out, stay out.
function _level_unsettled!(nominals, net, units, phases_of, depth, earthed)
    levels = nominals.cv.levels
    high_leg = _high_leg_power_units(net)
    kept = Dict{String,Any}()
    for (subtype, table) in _table(net, "transformer")
        kept[subtype] = subtype in GALVANIC_CONTINUOUS_SUBTYPES || !(table isa AbstractDict) ? table : Dict{String,Any}()
    end
    for (unit, phases) in zip(units, phases_of)
        (unit.subtype, unit.id) in high_leg && continue
        _settled_unit(nominals, net, unit, phases, depth, earthed) &&
            (kept[unit.subtype][unit.id] = net["transformer"][unit.subtype][unit.id])
    end
    settled = _assign_nominal_voltages(merge(net, Dict{String,Any}("transformer" => kept)))
    for (bus, level) in levels
        reached = get(settled, bus, nothing)
        reached !== nothing && abs(reached - level) <= _SPANNING_RATING_TOL * level || push!(nominals.unsettled, bus)
    end
    nominals
end

# Whether the level propagation gives the far side of a unit its per-conductor
# voltage: the ratings are there, the roles of its terminals are decided, and each
# winding on the supply side has the voltage across it that the propagation assumes.
function _settled_unit(nominals, net, unit, conductors, depth, earthed)
    ctx = nominals.cv.context
    all(w -> isfinite(w[3]) && w[3] > 0, unit.windings) || return false
    for (factor, (_, labels, _, _)) in zip(_winding_factors(ctx, unit.subtype, net["transformer"][unit.subtype][unit.id]), unit.windings)
        # The level of a delta with an earthed corner is v_nom/√3 by convention, but
        # not that of a two-terminal `n_winding` coil.
        factor.reason === nothing ||
            factor.reason == "earthed_phase" && !(unit.subtype == "n_winding" && length(labels) == 2) || return false
    end
    reached = [_winding_depth(depth, w, earthed) for w in conductors]
    supply = minimum(reached)
    supply == typemax(Int) && return false
    for (d, (bus, labels, _, _)) in zip(reached, unit.windings)
        d == supply || continue
        level = get(nominals.cv.levels, bus, nothing)
        level === nothing && return false
        phases = [t for t in labels if !ctx.is_return(bus, t)]
        near(v, k) = v !== nothing && abs(v - k * level) <= _SPANNING_RATING_TOL * k * level
        expected = length(phases) == 1 ? near(first(_conductor_nominal(nominals, bus, only(phases), level)), 1.0) :
            all(near(first(_pair_nominal(nominals, bus, phases[i], phases[j], level)), sqrt(3.0))
                for i in eachindex(phases) for j in i+1:length(phases))
        expected || return false
    end
    true
end

# Nominal voltage of phase terminal `t` to earth or the neutral, for a bus level
# `level`: `(volts, reason)`, one of them `nothing`.
function _conductor_nominal(nominals::_ConductorNominals, bus, t, level)
    cv = nominals.cv
    c, s = cv.context.conductor(bus, t), cv.context.service(bus)
    c in cv.high && return (sqrt(3.0) * level, nothing)
    s in cv.split && !(c in cv.context.legs) && return (nothing, "split_phase")
    s in cv.context.earthed_services && !(c in cv.referred) && return (nothing, "earthed_phase")
    s in nominals.referenced || return (nothing, "floating_service")
    (level, nothing)
end

# Nominal voltage between phase terminals `t` and `u`, likewise. `level` may be
# `nothing`; a winding rating or the declared source phasors can still answer.
function _pair_nominal(nominals::_ConductorNominals, bus, t, u, level)
    cv = nominals.cv
    ctx = cv.context
    c, d = ctx.conductor(bus, t), ctx.conductor(bus, u)
    c == d && return (nothing, "pair_in_phase")
    scaled(k) = level === nothing ? (nothing, "undecided_level") :
        k > _IN_PHASE_PAIR ? (k * level, nothing) : (nothing, "pair_in_phase")
    # Volts of the case are compared with the propagated level, not with the declared
    # one, and then follow the declared one: 433 V on a 250 V level declared at 230 V
    # is √3 × 230 V. An undecided level is no basis for that.
    propagated = bus in nominals.unsettled ? level : get(cv.levels, bus, level)
    function volts(v)
        level === nothing && return (v, nothing)
        k = _known_factor(v / propagated)
        ((k === nothing || iszero(k) ? v / propagated : k) * level, nothing)
    end
    declared = _declared_pair_factor(ctx, bus, t, u)
    declared === nothing || return scaled(declared)
    ratings = get(nominals.rated, _conductor_pair(c, d), nothing)
    if ratings !== nothing
        lo, hi = extrema(ratings)
        return hi - lo <= _SPANNING_RATING_TOL * hi ? volts(hi) : (nothing, "ratings_disagree")
    end
    a, b = cv.phasor(bus, t), cv.phasor(bus, u)
    if a !== nothing && b !== nothing && !iszero(a) && !iszero(b)
        return abs(a - b) > _IN_PHASE_PAIR * abs(a) ? volts(abs(a - b)) : (nothing, "pair_in_phase")
    end
    (c in cv.high && d in ctx.legs || d in cv.high && c in ctx.legs) && return scaled(2.0)
    relation = _supply_relation(nominals, c, d)
    relation === nothing ? (nothing, "pair_undetermined") : scaled(relation)
end
