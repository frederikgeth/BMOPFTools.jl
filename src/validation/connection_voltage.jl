# The nominal voltage across each coil of a load, from what the coil is connected
# to. `v_nom` is a coil voltage (docs/src/spec/load.md), so this is what
# `W.LOAD.VNOM_MISMATCH` and `check_load_voltage_base_consistency` compare it with.
#
# The propagated bus level L is per conductor, phase to the reference
# (`_assign_nominal_voltages`), and the roles of the terminals come from
# `terminal_conventions`. A coil from a phase to a neutral or to earth stands at
#
#   L      in general;
#   √3 L   on the high leg of a verified high-leg delta bank.
#
# A coil between two phases stands at, in this order,
#
#   v_nom  of the winding across the two conductors where nothing holds them to a
#          return, or where `_phase_to_phase_factor` is undecided: a two-wire
#          secondary that floats, both legs of a split-phase secondary, a
#          corner-grounded delta. L need not be v_nom/√3 there: the propagation
#          does not use the voltage between split-phase legs, so the level beyond
#          a unit across them is not that of its secondary winding;
#   √3 L   where a winding is across them and a source or a winding to a return
#          holds one of them, or where the ratings of such windings disagree: a
#          load-side unit may be rated for another voltage than the bus has;
#   |e^jα - e^jβ| L   where the bus declares the angles in `va_nom`;
#   √3 L   on any other two phases of a service that nothing shows not to be
#          three-phase;
#   2 L    between a leg and the high leg of a verified high-leg bank;
#   |U - V| of the phasors that voltage sources declare for the two conductors,
#          scaled from the set-point to the nominal of the source.
#
# Everything else has no answer (`reason` below) and is not compared:
#
#   unresolved_roles, inferred_roles, split_phase, earthed_phase
#                      as in `winding_voltage.jl`
#   floating_two_wire  a coil to a neutral or earth, on a service that only
#                      windings between the same two phases feed: nothing sets the
#                      voltage to earth
#   pair_in_phase      the case declares no voltage between the two phases
#   unsupported_connection  the configuration and terminal map give no coils
#   no_bus_level       no source reaches the bus, or only one at zero volts

const _Conductor = Tuple{String,String}
_conductor_pair(a, b) = minmax(a, b)

# Ratings of two windings across the same conductors may differ by this much, as
# the levels of one bus may (`E.VOLT.LEVEL_MISMATCH`), and still give one voltage.
const _SPANNING_RATING_TOL = 0.05
# Below this fraction of the bus level a declared pair is in phase.
const _IN_PHASE_PAIR = 1e-6

# What the coil voltages need to know about the case, resolved once.
struct _ConnectionVoltages{C,P}
    levels::Dict{String,Float64}
    context::C
    spanning::Dict{Tuple{_Conductor,_Conductor},Vector{Float64}}  # windings across two conductors
    referred::Set{_Conductor}      # phases a winding or source holds to a return
    floating::Set{String}          # floating two-wire services
    split::Set{String}             # services with a split-phase leg
    high::Set{_Conductor}          # verified high legs
    phasor::P
end

function _ConnectionVoltages(net::Dict{String,Any}, levels=_assign_nominal_voltages(net))
    ctx = _winding_context(net)
    conductor, service = ctx.conductor, ctx.service
    spanning = Dict{Tuple{_Conductor,_Conductor},Vector{Float64}}()
    referred, three_phase = Set{_Conductor}(), Set{String}()
    used = Dict{String,Set{_Conductor}}()      # service -> phases that windings end at
    is_return(bus, t) = ctx.is_return(bus, t)
    function span!(p, q, v)
        p == q || !(isfinite(v) && v > 0) || push!(get!(() -> Float64[], spanning, _conductor_pair(p, q)), v)
    end
    transformers = _table(net, "transformer")
    for subtype in keys(transformers)
        subtype in GALVANIC_CONTINUOUS_SUBTYPES && continue
        for unit in _records(_table(transformers, subtype))
            # Coils between a phase and a return, by the return: (phase, ends at the return, v)
            halves = Dict{_Conductor,Vector{Tuple{_Conductor,Bool,Float64}}}()
            for (bus, labels, v, delta) in _rated_windings(subtype, unit)
                phases = [t for t in labels if !is_return(bus, t)]
                union!(get!(() -> Set{_Conductor}(), used, service(bus)), (conductor(bus, t) for t in phases))
                length(phases) < length(labels) && union!(referred, (conductor(bus, t) for t in phases))
                length(phases) > 2 && push!(three_phase, service(bus))
                if subtype == "center_tap" && length(labels) == 3
                    span!(conductor(bus, labels[1]), conductor(bus, labels[3]), 2v)
                elseif length(labels) == 2
                    span!(conductor(bus, labels[1]), conductor(bus, labels[2]), v)
                    length(phases) == 1 && push!(get!(() -> valtype(halves)(), halves,
                        conductor(bus, only(setdiff(labels, phases)))), (conductor(bus, only(phases)), is_return(bus, labels[2]), v))
                elseif delta && length(phases) == 3     # four may include an undeclared neutral
                    for i in eachindex(phases), j in i+1:length(phases)
                        span!(conductor(bus, phases[i]), conductor(bus, phases[j]), v)
                    end
                end
            end
            # Two windings of one unit in series through a shared return: the halves
            # of a split-phase secondary. Equal directions leave the phases in phase.
            subtype == "n_winding" || continue
            for coils in values(halves), (i, (p, down, v)) in enumerate(coils), (q, other_down, w) in coils[i+1:end]
                down != other_down && span!(p, q, v + w)
            end
        end
    end
    fed = Set{String}()
    for source in _records(_table(net, "voltage_source"))
        bus = string(get(source, "bus", ""))
        magnitudes = get(source, "v_magnitude", nothing)
        magnitudes isa AbstractVector || continue
        for (t, v) in zip(_labels(get(source, "terminal_map", nothing)), magnitudes)
            v isa Real && !iszero(v) && !is_return(bus, t) || continue
            push!(referred, conductor(bus, t)); push!(fed, service(bus))
        end
    end
    held = Set{String}(service(first(c)) for c in referred)
    floating = Set{String}(s for (s, phases) in used
        if length(phases) == 2 && !(s in fed || s in held || s in three_phase))
    split = Set{String}(service(first(c)) for c in ctx.legs)
    high = Set{_Conductor}(conductor(b.bus_to, t) for b in _high_leg_banks(net)
                           if b.status == "verified" for t in b.high)
    phasors = Ref{Any}(nothing)
    # The phasors sources declare, at their nominal instead of their set-point.
    function phasor(bus, t)
        if phasors[] === nothing
            declared = _conductor_phasors(net, x -> ctx.roles !== nothing && (x in ctx.roles.neutral || x in ctx.roles.earth))
            to_nominal = Dict{String,Float64}(service(s.bus) => s.nominal / s.setpoint
                for s in _source_nominals(net; context=ctx) if !iszero(s.setpoint))
            phasors[] = (b, x) -> (u = declared((b, x)); u === nothing ? nothing : u * get(to_nominal, service(b), 1.0))
        end
        phasors[](String(bus), String(t))
    end
    _ConnectionVoltages(levels, ctx, spanning, referred, floating, split, high, phasor)
end

# The windings of an isolating unit as `(bus, labels, v, delta)`, where `v` is the
# rated voltage across a two-terminal coil or, when `delta`, between any two of the
# phases of the winding.
function _rated_windings(subtype, unit)
    subtype in WINDING_LIST_SUBTYPES && return [(w.bus, _labels(w.terminal_map), Float64(w.v_nom),
        w.connection == "DELTA") for w in _nw_windings(unit)]
    rating(side) = (v = get(unit, "v_nom_$side", nothing); v isa Real ? Float64(v) : NaN)
    # Both sides of `wye_delta` and `delta_wye` are rated phase to phase.
    [(string(get(unit, "bus_$side", "")), _labels(get(unit, "terminal_map_$side", nothing)), rating(side),
      subtype in ("wye_delta", "delta_wye")) for side in ("from", "to")]
end

# The coils of a load in sub-load order, each as `(phase, other)` with `other`
# another phase or `nothing` for a neutral or earth: `(coils, reason)`.
function _load_coils(ctx::_WindingContext, load)
    bus, map = get(load, "bus", nothing), get(load, "terminal_map", nothing)
    unresolved, roles = _index_terminal_roles(ctx.net, bus, map, ctx.roles)
    # An earth terminal is a return here, not an unsupported conductor.
    unresolved in (nothing, "unsupported_earth_conductor") || return (nothing, "unresolved_roles")
    labels, configuration = _labels(map), get(load, "configuration", "WYE")
    Coil = Tuple{String,Union{Nothing,String}}
    phases = labels[roles .== "phase"]
    if configuration == "DELTA"
        length(phases) == length(labels) && length(labels) in (2, 3) || return (nothing, "unsupported_connection")
        return (length(labels) == 2 ? Coil[(labels[1], labels[2])] :
                Coil[(labels[k], labels[mod1(k + 1, 3)]) for k in 1:3], nothing)
    elseif configuration == "SINGLE_PHASE" && length(phases) == length(labels) == 2
        return (Coil[(labels[1], labels[2])], nothing)
    elseif configuration in ("WYE", "SINGLE_PHASE") && !isempty(phases)
        # Without a neutral in the map each coil is referred to earth.
        return (Coil[(t, nothing) for t in phases], nothing)
    end
    (nothing, "unsupported_connection")
end

# Nominal voltage across each coil of a load: `(volts, reason)`, one of them
# `nothing`.
function _load_coil_voltages(cv::_ConnectionVoltages, load)
    bus = get(load, "bus", nothing)
    level = bus isa AbstractString ? get(cv.levels, bus, nothing) : nothing
    level !== nothing && isfinite(level) && level > 0 || return (nothing, "no_bus_level")
    coils, reason = _load_coils(cv.context, load)
    coils === nothing && return (nothing, reason)
    volts = Float64[]
    for (t, u) in coils
        v, reason = u === nothing ? _phase_to_return_voltage(cv, bus, t, level) :
            _phase_to_phase_voltage(cv, bus, t, u, level; rated=get(load, "configuration", "WYE") == "DELTA")
        v === nothing && return (nothing, reason)
        push!(volts, v)
    end
    (volts, nothing)
end

function _phase_to_return_voltage(cv, bus, t, level)
    c, s = cv.context.conductor(bus, t), cv.context.service(bus)
    c in cv.referred && return (level, nothing)
    c in cv.high && return (sqrt(3.0) * level, nothing)
    s in cv.context.earthed_services && return (nothing, "earthed_phase")
    s in cv.floating && return (nothing, "floating_two_wire")
    s in cv.split && !(c in cv.context.legs) && return (nothing, "split_phase")
    (level, nothing)
end

# `rated`: a `DELTA` load says itself that its terminals are phases.
function _phase_to_phase_voltage(cv, bus, t, u, level; rated)
    ctx = cv.context
    c, d = ctx.conductor(bus, t), ctx.conductor(bus, u)
    c == d && return (nothing, "pair_in_phase")
    factor = _phase_to_phase_factor(ctx, bus, [t, u]; rated)
    windings = get(cv.spanning, _conductor_pair(c, d), nothing)
    if windings !== nothing
        held = c in cv.referred || d in cv.referred
        lo, hi = extrema(windings)
        !(held && factor.reason === nothing) && hi - lo <= _SPANNING_RATING_TOL * hi && return (hi, nothing)
        factor.reason === nothing && return (factor.k * level, nothing)
    end
    if factor.reason != "earthed_phase"
        declared = _declared_pair_factor(ctx, bus, t, u)
        declared === nothing ||
            return declared > _IN_PHASE_PAIR ? (declared * level, nothing) : (nothing, "pair_in_phase")
    end
    factor.reason === nothing && return (factor.k * level, nothing)
    factor.reason == "split_phase" || return (nothing, factor.reason)
    (c in cv.high && d in ctx.legs || d in cv.high && c in ctx.legs) && return (2 * level, nothing)
    a, b = cv.phasor(bus, t), cv.phasor(bus, u)
    (a === nothing || b === nothing || iszero(a) || iszero(b)) && return (nothing, factor.reason)
    abs(a - b) > _IN_PHASE_PAIR * abs(a) ? (abs(a - b), nothing) : (nothing, "pair_in_phase")
end

# Pair voltage over bus level from the angles the bus declares (`va_nom`, one per
# phase terminal), or `nothing`.
function _declared_pair_factor(ctx::_WindingContext, bus, t, u)
    record = ctx.net["bus"][bus]
    angles = get(record, "va_nom", nothing)
    angles isa AbstractVector && all(a -> a isa Real && isfinite(a), angles) || return nothing
    phases = [x for x in _labels(get(record, "terminal_names", nothing)) if !ctx.is_return(bus, x)]
    i, j = findfirst(==(t), phases), findfirst(==(u), phases)
    length(angles) == length(phases) && i !== nothing && j !== nothing || return nothing
    abs(cis(angles[i]) - cis(angles[j]))
end

# Nominal voltages that a droop law with `voltage_reference` `vref` reads on an
# IBR, one per coil: `(volts, between_phases, reason)`. The terminal pairs are
# those of the engine (`_ibr_droop_monitor_terminals`), and an averaged law reads
# the mean over its pairs. `between_phases` says whether a pair spans two phases
# rather than a phase and a return. When the voltage is not known, `volts` is
# `nothing` and `reason` one of the reasons above, `unknown_voltage_reference`,
# or `unsupported_connection`.
#
# A `v_declared` on the bus states its nominal phase-to-neutral voltage and takes
# the place of the propagated level, as in the voltage-bounds pass; it scales
# every pair alike.
function _ibr_monitored_nominals(cv::_ConnectionVoltages, inv, vref)
    undecided(reason) = (volts=nothing, between_phases=false, reason=reason)
    _known_voltage_reference(vref) || return undecided("unknown_voltage_reference")
    ctx, bus = cv.context, get(inv, "bus", nothing)
    map = get(inv, "terminal_map", nothing)
    level = bus isa AbstractString ? get(cv.levels, bus, nothing) : nothing
    usable(v) = v isa Real && !(v isa Bool) && isfinite(v) && v > 0
    record = bus isa AbstractString ? get(_table(ctx.net, "bus"), bus, nothing) : nothing
    declared = record isa AbstractDict ? get(record, "v_declared", nothing) : nothing
    usable(level) || (level = usable(declared) ? Float64(declared) : nothing)
    level === nothing && return undecided("no_bus_level")
    scale = usable(declared) ? declared / level : 1.0
    unresolved, roles = _index_terminal_roles(ctx.net, bus, map, ctx.roles)
    unresolved in (nothing, "unsupported_earth_conductor") || return undecided("unresolved_roles")
    role = Dict(zip(_labels(map), roles))
    neutrals = _neutral_labels(ctx.net)
    topology = string(get(inv, "topology", "FOUR_LEG"))
    volts, between = Float64[], false
    for (k, t) in _ibr_coil_keys(inv, neutrals)
        spec = _ibr_droop_monitor_terminals(inv, vref, topology, k, t, neutrals)
        spec === nothing && return undecided("unsupported_connection")
        total = 0.0
        for (a, b) in spec.pairs
            role[a] == "phase" || b === nothing || ((a, b) = (b, a))
            role[a] == "phase" || return undecided("unsupported_connection")
            pair = b !== nothing && role[b] == "phase"
            v, reason = pair ?
                _phase_to_phase_voltage(cv, bus, a, b, level; rated=startswith(uppercase(vref), "PP")) :
                _phase_to_return_voltage(cv, bus, a, level)
            v === nothing && return undecided(reason)
            total += v
            between |= pair
        end
        push!(volts, scale * total / length(spec.pairs))
    end
    isempty(volts) ? undecided("unsupported_connection") : (volts=volts, between_phases=between, reason=nothing)
end
