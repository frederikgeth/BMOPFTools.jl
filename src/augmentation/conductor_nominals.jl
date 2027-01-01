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
#   neutral_is_phase    the terminal the bus calls its neutral is a phase; for another
#                       terminal, a winding feeds it only if that neutral were one
#   inferred_roles      the winding that feeds the conductor also ends at a terminal
#                       whose role the case neither declares nor shows
#                       (`_conductor_roles`), or is such a terminal itself
#   conflicting_roles   the circuit shows the conductor to be both a phase and a
#                       return, or its labels disagree and nothing else decides
#   return_conductor    the conductor is a second neutral or earth (`vuf_max` only)
#   unequal_pairs       the voltages between the three phases differ (`vuf_max` only)
#   negative_sequence   the voltages of the supply are of negative sequence in the
#                       phase order that the source states (`vuf_max` only)
#   sequence_unknown    nothing shows the sequence of the voltages (`vuf_max` and the
#                       angle window)
#   va_nom_reversed     `va_nom` has the other sequence than the supply (the angle
#                       window only)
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

# A terminal whose label states another role than the circuit shows, and what shows it.
const _RoleOverride = @NamedTuple{bus::String, terminal::String, labeled::Symbol, role::Symbol, why::String}

struct _ConductorNominals{C,L}
    cv::C
    label::L                                                # name of a terminal in `cv` (`_with_circuit_roles`)
    undecided::Dict{_Conductor,String}                      # conductors without a role, and why
    unsettled::Set{String}                                  # buses whose level is undecided
    referenced::Set{String}                                 # services referred to a return
    neutral::Set{_Conductor}                                # returns tied to the supply
    supplied::Set{_Conductor}                               # phases a source or winding feeds
    unproven::Set{_Conductor}                               # fed if an undeclared label is a return
    misnamed::Set{_Conductor}                               # fed if a neutral by label were one
    overrides::Vector{_RoleOverride}                        # labels that the circuit contradicts
    rated::Dict{Tuple{_Conductor,_Conductor},Vector{Float64}} # supply-side windings across a pair
    to_return::Dict{_Conductor,Vector{_SupplyCoil}}         # supply-side coils to a return
    across::Dict{_Conductor,Vector{Tuple{_Conductor,_SupplyCoil}}}  # coils to another phase
    three_phase::Dict{_Conductor,Set{Int}}                  # three-phase supply windings
    primaries::Vector{Vector{_Conductor}}                   # phases on the other side of each
    secondaries::Vector{Vector{_Conductor}}                 # and its own, in the same order
    legs::Dict{_Conductor,Vector{Tuple{_Conductor,_SupplyCoil}}}    # as `across`, for center-tap windings
    relation::Dict{Tuple{_Conductor,_Conductor},Union{Nothing,Float64}}
    lag::Dict{Tuple{_Conductor,_Conductor},Union{Nothing,Int}}      # `_supply_lag`
end

# Without `levels` only the relations between conductors are found, not the voltages.
function _ConductorNominals(net::Dict{String,Any}, levels::Union{Nothing,AbstractDict})
    leveled = levels !== nothing
    leveled || (levels = Dict{String,Float64}())
    labeled = net
    net, label, undecided, overrides = _with_circuit_roles(net)
    # Where the labels hide a role, the levels taken from them can be off by √3.
    net === labeled || !leveled || (levels = _assign_nominal_voltages(net))
    cv = _ConnectionVoltages(net, Dict{String,Float64}(levels))
    ctx = cv.context
    conductor, service, is_return = ctx.conductor, ctx.service, ctx.is_return
    nominals = _ConductorNominals(cv, label, undecided, Set{String}(), Set{String}(service(first(c)) for c in cv.referred),
        Set{_Conductor}(), Set{_Conductor}(), Set{_Conductor}(), Set{_Conductor}(), overrides, Dict{Tuple{_Conductor,_Conductor},Vector{Float64}}(),
        Dict{_Conductor,Vector{_SupplyCoil}}(), Dict{_Conductor,Vector{Tuple{_Conductor,_SupplyCoil}}}(),
        Dict{_Conductor,Set{Int}}(), Vector{_Conductor}[], Vector{_Conductor}[],
        Dict{_Conductor,Vector{Tuple{_Conductor,_SupplyCoil}}}(),
        Dict{Tuple{_Conductor,_Conductor},Union{Nothing,Float64}}(), Dict{Tuple{_Conductor,_Conductor},Union{Nothing,Int}}())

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
    # What would be fed too if the winding ends at `doubtful` conductors were returns.
    function fed_without!(out, doubtful)
        isempty(doubtful) && return
        sure = [[filter(c -> !(c in doubtful), w) for w in windings] for windings in phases_of]
        reachable = _conductor_depths(sure, nominals.supplied, earthed)
        for windings in phases_of, w in windings
            any(c -> haskey(reachable, c) && !haskey(depth, c), w) && union!(out, w)
        end
    end
    fed_without!(nominals.unproven, keys(undecided))
    fed_without!(nominals.misnamed, Set{_Conductor}(conductor(o.bus, label(o.bus, o.terminal)) for o in overrides if o.role === :phase))
    union!(nominals.supplied, keys(depth))
    leveled && _level_unsettled!(nominals, net, units, phases_of, depth, earthed)
    nominals
end

# The role of each conductor, `:phase`, `:return`, or a reason for having none, from what
# the circuit connects it to. A terminal label is a name: the neutral of a case may be
# called `4` or `x`, and the earthed corner of a delta `n`. In this order:
#
# 1. The connection. The first three ends of a four-terminal winding, an end of a
#    three-terminal delta winding or delta load, generator or capacitor, an outer end of
#    a center-tap secondary, and a source terminal that is not at 0 V are phases. So is a
#    source terminal at 0 V that is as far from two others as they are from each other.
#    The fourth end of a winding, the end that a transformer earths through its neutral
#    impedance, the middle end of a center-tap secondary, the last end of a source
#    with one voltage fewer than terminals, and the perfectly grounded wire of a two-wire
#    service that one winding feeds are returns. A conductor that is shown to be both has
#    no role (`conflicting_roles`).
# 2. The label, if `terminal_conventions` declares it, or without them if it is n, or
#    a, b, c or 1, 2, 3. Labels that disagree along one conductor say nothing, and so do
#    those on a bus where a phase by label is earthed and the return is not.
# 3. Two-terminal windings, from the roles found so far, until nothing changes: the
#    other end of a winding from a return is a phase, the common end of windings to three
#    phases is a return, and the common end of two windings is a phase where they meet as
#    sides of a delta (`_two_coil_links`).
# 4. Earth: a conductor that is perfectly grounded or that a source holds at 0 V, and the
#    one terminal of a four-terminal load or source that is not a, b, c or 1, 2, 3, are
#    returns, those on a source bus first, and step 3 again. Elsewhere this waits for the
#    windings that meet at the conductor (`settled` below), because both the neutral of a
#    star and the corner of a delta can be earthed. Last, a conductor that is earthed
#    through a shunt.
#
# Anything else has no role (`inferred_roles`). An earthed conductor that its label makes
# a phase stays one: then the service has an earthed phase, and gets no bound to earth.
# Only the voltage bounds use this, with the bus levels they are multiples of. The
# reported levels and the terminal order of the bound arrays follow the labels.
_conductor_roles(net, roles, conductor) = _roles_from(_role_evidence(net, roles, conductor))

# What a connection can show, strongest first. The manifest gives the first of these that
# holds for a conductor, so it does not depend on the names or the order of the records.
const _ROLE_EVIDENCE = (
    "one of the first three ends of a four-terminal winding", "the fourth end of a winding",
    "an outer end of a center-tap winding", "the middle end of a center-tap winding",
    "a corner of a delta winding", "a corner of a delta-connected load",
    "a corner of a delta-connected generator", "a corner of a delta-connected capacitor",
    "a source holds it at a voltage", "the last terminal of a source with one voltage fewer",
    "a transformer earths it through its neutral impedance", "the grounded wire of a two-wire service")

function _role_evidence(net, roles, conductor)
    phases, returns = Dict{_Conductor,String}(), Dict{_Conductor,String}()  # by the connection, and which
    rank(why) = something(findfirst(==(why), _ROLE_EVIDENCE))
    shown!(to, cs, why) = foreach(c -> haskey(to, c) && rank(to[c]) <= rank(why) || (to[c] = why), cs)
    solid, earthed = Set{_Conductor}(), Set{_Conductor}()
    named = Dict{_Conductor,Union{Nothing,Symbol}}()
    for (id, bus) in _table(net, "bus")
        bus isa AbstractDict || continue
        own = roles.inferred ? get(bus, "neutral_terminal", nothing) : nothing
        for t in _labels(get(bus, "terminal_names", nothing))
            c, role = conductor(id, t), t == own ? :return : _label_role(roles, t)
            named[c] = role === nothing ? get(named, c, nothing) :
                something(get(named, c, nothing), role) === role ? role : :disagree
        end
        foreach(t -> push!(solid, conductor(id, t)), _labels(get(bus, "perfectly_grounded_terminals", nothing)))
    end
    # The conductors on each bus.
    neighbors = [unique(conductor(id, t) for t in _labels(get(bus, "terminal_names", nothing)))
                 for (id, bus) in _table(net, "bus") if bus isa AbstractDict]
    coils = @NamedTuple{ends::Tuple{_Conductor,_Conductor}, other::Tuple{_Conductor,_Conductor}}[]
    pairs = Tuple{_Conductor,_Conductor}[]
    ends(bus, labels) = [conductor(bus, t) for t in labels]
    for unit in _supply_units(net), (j, (bus, labels, _, delta)) in enumerate(unit.windings)
        e = ends(bus, labels)
        if length(e) == 4
            shown!(phases, e[1:3], "one of the first three ends of a four-terminal winding")
            shown!(returns, e[4:4], "the fourth end of a winding")
        elseif length(e) == 3 && unit.subtype == "center_tap"
            shown!(phases, e[[1, 3]], "an outer end of a center-tap winding")
            shown!(returns, e[2:2], "the middle end of a center-tap winding")
        elseif length(e) == 3 && delta
            shown!(phases, e, "a corner of a delta winding")
        elseif length(e) == 2
            push!(pairs, (e[1], e[2]))
            for (i, (other, map, _, _)) in enumerate(unit.windings)
                i != j && length(map) == 2 || continue
                p, q = conductor(other, map[1]), conductor(other, map[2])
                push!(coils, (ends=(e[1], e[2]), other=prod(unit.roll) < 0 ? (q, p) : (p, q)))
            end
        end
    end
    function fourth!(bus, map)
        length(map) == 4 || return
        rest = [t for t in map if _label_role(roles, t) !== :phase]
        length(rest) == 1 && push!(solid, conductor(bus, only(rest)))
    end
    for family in ("load", "generator", "capacitor"), device in _records(_table(net, family))
        bus, map = get(device, "bus", nothing), _labels(get(device, "terminal_map", nothing))
        bus isa AbstractString || continue
        length(map) == 3 && uppercase(string(get(device, "configuration", ""))) == "DELTA" &&
            shown!(phases, ends(bus, map), "a corner of a delta-connected $family")
        family == "load" && fourth!(bus, map)
    end
    for source in _records(_table(net, "voltage_source"))
        bus, map = get(source, "bus", nothing), _labels(get(source, "terminal_map", nothing))
        volts, angles = get(source, "v_magnitude", nothing), get(source, "v_angle", nothing)
        bus isa AbstractString && volts isa AbstractVector && all(v -> v isa Real, volts) || continue
        fourth!(bus, map)
        corner = length(map) == length(volts) == 3 && angles isa AbstractVector && length(angles) == 3 &&
            all(a -> a isa Real, angles) && _equally_far(volts .* cis.(angles))
        # One voltage short: the last terminal is the return.
        length(map) == length(volts) + 1 && length(map) > 2 &&
            shown!(returns, (conductor(bus, map[end]),), "the last terminal of a source with one voltage fewer")
        for (t, v) in zip(map, volts)
            c = conductor(bus, t)
            iszero(v) && !corner ? push!(solid, c) : shown!(phases, (c,), "a source holds it at a voltage")
        end
    end
    shown!(returns, (conductor(bus, t) for (bus, t) in keys(_transformer_neutral_earthing(net))),
        "a transformer earths it through its neutral impedance")
    # The grounded wire of a two-wire service: every bus of the conductor has the same two,
    # and all windings that end at it are across them. The other one stands at the voltage
    # of the winding to earth, whatever the two are called.
    for c in setdiff(solid, keys(phases))
        others = unique(d for group in neighbors if c in group for d in group if d != c)
        length(others) == 1 && !(only(others) in solid) && get(named, only(others), nothing) !== :return || continue
        at = [minmax(p...) for p in pairs if c in p]
        !isempty(at) && all(==(minmax(c, only(others))), at) &&
            shown!(returns, (c,), "the grounded wire of a two-wire service")
    end
    _shunt_earthed!(earthed, net, conductor)
    at_source = Set{_Conductor}(conductor(string(get(source, "bus", "")), t) for source in _records(_table(net, "voltage_source"))
        for t in _labels(get(get(_table(net, "bus"), get(source, "bus", ""), Dict()), "terminal_names", nothing)))
    (; phases, returns, solid, earthed, at_source, named, links=_two_coil_links(coils), pairs, neighbors)
end

# The role that a label has by declaration or, without one, by convention.
function _label_role(roles, t)
    is_return, is_phase = t in roles.neutral || t in roles.earth, t in roles.phase
    is_return == is_phase ? nothing : is_return ? :return :
        !roles.inferred || lowercase(t) in _CONVENTION_PHASES ? :phase : nothing
end

function _equally_far(u)
    lo, hi = extrema(abs(u[i] - u[j]) for (i, j) in ((1, 2), (1, 3), (2, 3)))
    hi - lo <= _SPANNING_RATING_TOL * hi
end

# Conductors with a shunt to earth `_EARTHED_END_RATIO` times as strong as the weakest one
# of the other terminals of the bus. Equal shunts on all of them are a load, a filter or
# a magnetizing branch.
function _shunt_earthed!(out, net, conductor)
    admittance = Dict{_Conductor,ComplexF64}()
    buses = Set{String}()
    for shunt in _records(_table(net, "shunt"))
        bus = get(shunt, "bus", nothing)
        bus isa AbstractString || continue
        push!(buses, bus)
        map = _labels(get(shunt, "terminal_map", nothing))
        number(key) = (x = get(shunt, key, nothing); x isa Real ? Float64(x) : 0.0)
        entry(i, j) = complex(number("G_$(i)_$j"), number("B_$(i)_$j"))
        for (i, t) in enumerate(map)
            # What does not flow to another terminal flows to earth.
            y = sum(entry(i, j) for j in eachindex(map))
            abs(y) > sqrt(eps()) * abs(entry(i, i)) || continue     # rounding of a zero row sum
            imag(y) > abs(real(y)) && continue                      # a capacitor earths nothing
            c = conductor(bus, t)
            admittance[c] = get(admittance, c, 0.0im) + y
        end
    end
    for bus in buses
        own = unique(conductor(bus, t) for t in _labels(get(get(_table(net, "bus"), bus, Dict()), "terminal_names", nothing)))
        length(own) > 1 || continue
        y = [abs(get(admittance, c, 0.0im)) for c in own]
        union!(out, (c for (c, x) in zip(own, y) if x > _EARTHED_END_RATIO * minimum(y)))
    end
    out
end

function _roles_from(evidence)
    (; phases, returns, solid, earthed, named, links, pairs) = evidence
    out = Dict{_Conductor,Union{Symbol,String}}()
    shown(c) = haskey(phases, c) || haskey(returns, c)
    for (c, role) in named
        a_phase, a_return = haskey(phases, c), haskey(returns, c)
        out[c] = a_phase && a_return || role === :disagree && !shown(c) ? "conflicting_roles" :
            a_phase ? :phase : a_return ? :return : something(role, "inferred_roles")
    end
    held(c) = c in solid || c in earthed
    for group in evidence.neighbors
        # Labeled a phase but earthed, beside a return by label that is not.
        earthed_phases = [c for c in group if !shown(c) && get(named, c, nothing) === :phase && held(c)]
        free_returns = [c for c in group if !haskey(returns, c) && get(named, c, nothing) === :return && !held(c)]
        (isempty(earthed_phases) || isempty(free_returns)) && continue
        foreach(c -> shown(c) || (out[c] = "conflicting_roles"), (earthed_phases..., free_returns...))
    end
    role(c) = get(out, c, nothing)
    open(c) = role(c) == "inferred_roles"
    far_ends = Dict{_Conductor,Set{_Conductor}}()
    for (c, d) in pairs
        push!(get!(() -> Set{_Conductor}(), far_ends, c), d)
        push!(get!(() -> Set{_Conductor}(), far_ends, d), c)
    end
    # What the windings at `c` show. A corner of a delta has windings to two other phases
    # only. It has the role of the shared conductor of a link or the other one.
    function from_windings(c)
        others = get(far_ends, c, ())
        any(d -> role(d) === :return, others) && return :phase
        count(d -> role(d) === :phase, others) >= 3 && return :return
        both = [(role(d), alike) for (d, alike) in get(links, c, ()) if role(d) isa Symbol]
        # A unit the other way round makes some links say neutral and others corner.
        !isempty(both) && all(((r, alike),) -> r === (alike ? :phase : :return), both) ? :phase : nothing
    end
    # Each round decides at least one conductor, from the roles of the round before, so the
    # answer does not depend on the order and the rounds end.
    function spread!()
        while true
            found = [c => r for c in keys(out) if open(c) for r in (from_windings(c),) if r !== nothing]
            isempty(found) && return
            foreach(((c, r),) -> out[c] = r, found)
        end
    end
    function earth!(cs)
        cs = filter(open, collect(cs))
        foreach(c -> out[c] = :return, cs)
        spread!()
        !isempty(cs)
    end
    # Whether nothing is left that could make an earthed conductor a corner: each conductor
    # that its windings share on their other side has a role, or is earthed as well and wound
    # the same way, so that the two are neutrals together.
    settled(c) = all(((d, alike),) -> role(d) isa Symbol || alike && held(d), get(links, c, ()))
    spread!()
    earth!(intersect(solid, evidence.at_source))
    while earth!(filter(settled, solid)) end
    earth!(filter(settled, earthed))
    out
end

# For each conductor `t` where two two-terminal windings meet, the conductor that they
# share on their other side, and whether the two are alike: both neutrals or both phases.
# On a star the voltages to the common conductor are 120° or 180° apart, on a delta 60°.
# Two phases to one return are 120° apart the same way round and 60° head to tail; two
# sides of a delta are the other way. So the two are alike the same way round, and one is
# a neutral and the other a corner head to tail. Where the two sides of the windings share
# one conductor, that says nothing.
function _two_coil_links(coils)
    # By the conductor `t` that a winding ends at: its other end, and the two ends of the
    # winding on the other side, the one that goes with `t` last.
    at = Dict{_Conductor,Vector{NTuple{3,_Conductor}}}()
    for (; ends, other) in coils
        (x, t), (p, q) = ends, other
        push!(get!(() -> NTuple{3,_Conductor}[], at, t), (x, p, q))
        push!(get!(() -> NTuple{3,_Conductor}[], at, x), (t, q, p))
    end
    out = Dict{_Conductor,Set{Tuple{_Conductor,Bool}}}()
    for (t, windings) in at, (x, p, q) in windings, (y, r, s) in windings
        (x == y || minmax(p, q) == minmax(r, s)) && continue
        same_way, head_to_tail = p == r || q == s, p == s || q == r
        shared = same_way ? (p == r ? p : q) : head_to_tail ? (p == s ? p : q) : nothing
        shared === nothing || shared == t || push!(get!(() -> Set{Tuple{_Conductor,Bool}}(), out, t), (shared, same_way))
    end
    out
end

# The network with each terminal named so that its label states the role of its
# conductor, the new label of each terminal, the conductors without a role with the
# reason, and the labels that the circuit contradicts. The helpers for windings and levels read roles from labels, so this is how they
# get a role per conductor. The labels are used in here only. A case whose labels already
# say what the circuit shows is returned as it is.
function _with_circuit_roles(net)
    same(_, t) = string(t)
    none = Dict{_Conductor,String}()
    roles = _index_roles(net)
    overrides = _RoleOverride[]
    roles === nothing && return net, same, none, overrides
    original = _conductor_lookup(net)
    evidence = _role_evidence(net, roles, original)
    found = _roles_from(evidence)
    labels = Dict{_Conductor,String}()      # terminal -> new label, where it differs
    declared = Dict("phase" => Set{String}(roles.phase), "neutral" => Set{String}(roles.neutral), "earth" => Set{String}(roles.earth))
    agreed = true
    for (id, bus) in _table(net, "bus"), t in _labels(get(bus, "terminal_names", nothing))
        role = found[original(id, t)]
        labeled = _label_role(roles, t)
        role === labeled && continue
        agreed = false
        if labeled !== nothing && role isa Symbol
            shown = get(role === :phase ? evidence.phases : evidence.returns, original(id, t), "the bus declares it as `neutral_terminal`")
            push!(overrides, (bus=string(id), terminal=t, labeled=labeled, role=role, why=shown))
        end
        suffix, list = role === :phase ? (" (phase)", "phase") : role === :return ? (" (return)", "neutral") : (" (no role)", nothing)
        labels[(string(id), t)] = t * suffix
        list === nothing || push!(declared[list], t * suffix)
    end
    agreed && return net, same, none, overrides
    label(bus, t) = get(labels, (string(bus), string(t)), string(t))
    if roles.inferred
        filter!(t -> _label_role(roles, t) !== nothing || endswith(t, " (phase)"), declared["phase"])
    end
    renamed = _relabel(net, label)
    renamed["terminal_conventions"] = Dict{String,Any}(role => sort!(collect(set)) for (role, set) in declared)
    undecided = Dict{_Conductor,String}()
    conductor = _conductor_lookup(renamed)
    for (id, bus) in _table(net, "bus"), t in _labels(get(bus, "terminal_names", nothing))
        role = found[original(id, t)]
        role isa String && (undecided[conductor(id, label(id, t))] = role)
    end
    renamed, label, undecided, sort!(overrides; by=o -> (o.bus, o.terminal))
end

# A copy of the AC records of `net` with each terminal label replaced by `label(bus, t)`.
function _relabel(net, label)
    out = copy(net)
    renamed(bus, map) = map isa AbstractVector ? Any[label(bus, t) for t in map] : map
    function record(r, ends)
        r isa AbstractDict || return r
        copied = Dict{String,Any}(r)
        for (bus, map) in ends
            haskey(r, map) && (copied[map] = renamed(get(r, bus, ""), r[map]))
        end
        copied
    end
    each(f, table) = table isa AbstractDict ? Dict{String,Any}(id => f(r) for (id, r) in table) : table
    device, branch = (("bus", "terminal_map"),), (("bus_from", "terminal_map_from"), ("bus_to", "terminal_map_to"))
    for family in ("load", "generator", "shunt", "voltage_source", "ibr", "capacitor", "line", "switch")
        haskey(net, family) && (out[family] = each(r -> record(r, family in ("line", "switch") ? branch : device), net[family]))
    end
    function unit(r)
        copied = record(r, branch)
        windings = r isa AbstractDict ? get(r, "windings", nothing) : nothing
        windings isa AbstractVector && (copied["windings"] = Any[record(w, device) for w in windings])
        copied
    end
    haskey(net, "transformer") && (out["transformer"] = each(table -> each(unit, table), net["transformer"]))
    buses = out["bus"] = Dict{String,Any}(net["bus"])
    for (id, bus) in buses
        bus isa AbstractDict || continue
        copied = buses[id] = Dict{String,Any}(bus)
        for key in ("terminal_names", "perfectly_grounded_terminals")
            haskey(bus, key) && (copied[key] = renamed(id, bus[key]))
        end
        get(bus, "neutral_terminal", nothing) isa AbstractString && (copied["neutral_terminal"] = label(id, bus["neutral_terminal"]))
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
        length(map) == 2 || return
        a, b, coil = own(labels[1]), own(labels[3]), _SupplyCoil((primary(map[1]), primary(map[2]), prod(unit.roll)))
        for (c, d, x) in ((a, b, coil), (b, a, _reversed(coil)))
            c in new && push!(get!(() -> Tuple{_Conductor,_SupplyCoil}[], nominals.legs, c), (d, x))
        end
    elseif length(phases) >= 3
        push!(nominals.primaries, [ctx.conductor(other, t) for t in map if !ctx.is_return(other, t)])
        push!(nominals.secondaries, own.(phases))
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
        _coil_relation(nominals, x, _reversed(y)) == sqrt(3.0) && return sqrt(3.0)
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

_reversed(x::_SupplyCoil) = _SupplyCoil((x.tail, x.head, x.roll))

# The sequence in which three conductors that are equally far apart are given: 1 where
# each lags the one before by 120° (positive sequence), -1 where it leads, and `nothing`
# where the supply does not show it or shows both.
function _supply_sequence(nominals::_ConductorNominals, conductors)
    u = [nominals.cv.phasor(c...) for c in conductors]
    if all(!isnothing, u)
        return _equally_far(u) ? (imag(conj(u[2] - u[1]) * (u[3] - u[1])) < 0 ? 1 : -1) : nothing
    end
    found = Set{Int}()
    for (i, j, k) in ((1, 2, 3), (2, 3, 1), (3, 1, 2))
        c, d, m = conductors[i], conductors[j], conductors[k]
        lag = _supply_lag(nominals, c, d)
        lag === nothing || push!(found, lag)
        # Two sides of the triangle: c to m, and m to d.
        for from in (nominals.across, nominals.legs), to in (nominals.across, nominals.legs),
            (p, x) in get(from, c, ()), (q, y) in get(to, d, ())
            p == q == m || continue
            lag = _coil_lag(nominals, x, _reversed(y))
            lag === nothing || push!(found, -lag)
        end
    end
    length(found) == 1 ? only(found) : nothing
end

# 1 where the voltage of `d` to a common point lags that of `c` by 120°, -1 where it leads,
# and `nothing` otherwise. The traced relation is √3 in both directions; this is its sign,
# from the same windings and sources. As there, each step goes one unit nearer the source.
function _supply_lag(nominals::_ConductorNominals, c::_Conductor, d::_Conductor)
    c == d && return nothing
    haskey(nominals.lag, (c, d)) && return nominals.lag[(c, d)]
    nominals.lag[(c, d)] = nominals.lag[(d, c)] = nothing
    lag = _supply_relation(nominals, c, d) == sqrt(3.0) ? _find_supply_lag(nominals, c, d) : nothing
    lag === nothing || (nominals.lag[(d, c)] = -lag)
    nominals.lag[(c, d)] = lag
end

function _find_supply_lag(nominals, c, d)
    a, b = nominals.cv.phasor(c...), nominals.cv.phasor(d...)
    a !== nothing && b !== nothing && !iszero(a) && !iszero(b) && return imag(a * conj(b)) > 0 ? 1 : -1
    # A star or delta winding shifts all three phases alike, so it keeps their sequence.
    for k in sort!(collect(intersect(get(nominals.three_phase, c, ()), get(nominals.three_phase, d, ()))))
        primary, secondary = nominals.primaries[k], nominals.secondaries[k]
        length(primary) == length(secondary) == 3 || continue
        sequence = _supply_sequence(nominals, primary)
        sequence === nothing && continue
        return mod(findfirst(==(d), secondary) - findfirst(==(c), secondary), 3) == 1 ? sequence : -sequence
    end
    for x in get(nominals.to_return, c, ()), y in get(nominals.to_return, d, ())
        lag = _coil_lag(nominals, x, y)
        lag === nothing || return lag
    end
    for (m, x) in get(nominals.across, c, ()), (n, y) in get(nominals.across, d, ())
        m == n && m != d && n != c || continue
        lag = _coil_lag(nominals, x, _reversed(y))
        lag === nothing || return -lag
    end
    nothing
end

# The same between the voltages of two supply-side coils.
function _coil_lag(nominals, x::_SupplyCoil, y::_SupplyCoil)
    _coil_relation(nominals, x, y) == sqrt(3.0) || return nothing
    x.tail === nothing && y.tail === nothing && return _supply_lag(nominals, x.head, y.head)
    x.head === nothing && y.head === nothing && return _supply_lag(nominals, x.tail, y.tail)
    # Head to tail around a triangle, in the order of its corners.
    x.tail == y.head && return _supply_sequence(nominals, (x.head, x.tail, y.tail))
    sequence = _supply_sequence(nominals, (y.head, y.tail, x.tail))
    sequence === nothing ? nothing : -sequence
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
    any(w -> any(c -> haskey(nominals.undecided, c), w), conductors) && return false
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
