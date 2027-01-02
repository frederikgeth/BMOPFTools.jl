# The rated voltage of every regulator winding, for `to_dss`.
#
# An OpenDSS transformer has a rated voltage per winding (`kvs`). A
# `single_phase_autotransformer` or `open_delta_regulator` has no field for one. PowerIO
# takes the middle of the voltage band of a bus of the unit, or the magnitude of a source
# on it, and where it finds neither it writes 1 V. The impedances in percent are then
# consistent with 1 V, but OpenDSS also adds a small admittance from each winding to earth
# (`ppm_antifloat`) in proportion to kVA/kV², which at 1 V is a large load. PowerIO also
# takes the `kv` of a one-phase generator or inverter across the winding from it.
#
# So `to_dss` states the nominal voltage that the case gives each coil, from the same
# propagation as the voltage bounds (`conductor_nominals.jl`): phase to neutral or earth,
# or between two phases, whichever the coil spans. It reaches PowerIO as the voltage band
# of the two buses of the unit, on the copy that is exported. A deck has no voltage bands,
# so nothing else of it changes.
#
# Where the case does not settle the voltage there is no value to write. The reasons are
# those of `conductor_nominals.jl`, and
#
#   conflicting_levels  the sources and transformer ratings of the case, or the two sides
#                       of the unit, give different voltages
#   unsupported_connection  the terminal maps do not say what the coil spans
#   shared_bus_band     units on one bus need different voltages, and PowerIO reads one
#                       per bus

const _DSSUndecidedUnit = @NamedTuple{subtype::String, id::String, reason::String}

# The band fields of a bus: PowerIO reads the phase-to-phase one for a winding between two
# of the nodes 1, 2 and 3, and the phase-to-neutral one for any other.
const _DSS_PAIR_BAND = ("vpp_min", "vpp_max")
const _DSS_PHASE_BAND = ("vpn_min", "vpn_max")
_dss_coil_band(nodes) = length(nodes) == 2 && all(in((1, 2, 3)), nodes) ? _DSS_PAIR_BAND : _DSS_PHASE_BAND

# The coils of a regulator as the terminals at its two ends, or `nothing`. A coil to earth
# has one terminal, as in the units of a wye bank that do not carry its neutral bond.
function _regulator_coils(net, subtype, unit)
    from, to = _labels(get(unit, "terminal_map_from", nothing)), _labels(get(unit, "terminal_map_to", nothing))
    subtype == "open_delta_regulator" ||
        return length(from) in (1, 2) && length(to) in (1, 2) ? [(from, to)] : nothing
    pairs = get(_OPEN_DELTA_YPRIM_PAIRS, uppercase(strip(string(get(unit, "connection", "")))), nothing)
    neutral = _neutral_labels(net)
    from, to = (map[_phase_positions(map, neutral)] for map in (from, to))
    pairs !== nothing && length(from) == length(to) == 3 || return nothing
    return [(from[[i, j]], to[[i, j]]) for (i, j) in pairs]
end

# The services on which the sources and ratings of the case give two levels.
function _conflicting_services(net, service)
    found = Finding[]
    voltage_level_analysis(net, found)
    services = Set{String}(service(f.component_id) for f in found if f.code == "E.VOLT.LEVEL_MISMATCH")
    levels = Dict{String,Vector{Float64}}()
    for s in _source_nominals(net)
        iszero(s.nominal) || push!(get!(() -> Float64[], levels, service(s.bus)), s.nominal)
    end
    for (name, v) in levels
        maximum(v) - minimum(v) > _SPANNING_RATING_TOL * maximum(v) && push!(services, name)
    end
    return services
end

# Nominal voltage between two conductors that lines, closed switches and regulators join to
# a source, from the phasors of that source. `_bus_pair_nominals` uses these at the source
# itself, and behind it only as far as the first regulator.
function _source_pair_nominal(cn, net, bus, ends)
    conductors = [cn.cv.context.conductor(bus, cn.label(bus, t)) for t in ends]
    for source in _records(_table(net, "voltage_source"))
        at = string(get(source, "bus", ""))
        own = [cn.label(at, t) for t in _labels(get(source, "terminal_map", nothing))]
        k = [findfirst(t -> cn.cv.context.conductor(at, t) == c, own) for c in conductors]
        any(isnothing, k) && continue
        u, v = (cn.cv.phasor(at, own[i]) for i in k)
        u === nothing || v === nothing || abs(u - v) <= _IN_PHASE_PAIR * abs(u) || return abs(u - v)
    end
    return nothing
end

# Nominal voltage across a coil between the terminals `ends` of `bus`: `(volts, reason)`,
# one of them `nothing`. `cn` is a `_ConductorNominals`.
function _coil_nominal(cn, net, bus, ends)
    phases = [t for t in ends if !cn.cv.context.is_return(bus, cn.label(bus, t))]
    isempty(phases) && return (nothing, "unsupported_connection")
    level = bus in cn.unsettled ? _declared_nominal(net, bus) : get(cn.cv.levels, bus, nothing)
    nominals = length(phases) == 1 ? _bus_conductor_nominals : _bus_pair_nominals
    volts, reasons = nominals(cn, bus, phases, level)
    v = only(volts)
    v === nothing && length(phases) == 2 && (v = _source_pair_nominal(cn, net, bus, phases))
    v === nothing || return (v, nothing)
    isempty(reasons) || return (nothing, first(values(reasons)))
    unfed = _unfed(cn, bus, phases)
    return (nothing, isempty(unfed) ? "no_supply" : argmin(r -> something(findfirst(==(r), _UNFED_PRECEDENCE)), values(unfed)))
end

"""
    _dss_regulator_voltages(net, nodes) -> (bands, undecided)

The nominal coil voltage of every regulator of `net`, as the band that states it to PowerIO:
`bands[bus][field]` in volts, for the node numbers `nodes`. `undecided` lists the units
without one. `net` is not changed.
"""
function _dss_regulator_voltages(net::Dict{String,Any}, nodes)
    bands = Dict{String,Dict{String,Float64}}()
    undecided = _DSSUndecidedUnit[]
    units = [(subtype, string(id), unit) for subtype in GALVANIC_CONTINUOUS_SUBTYPES
             for (id, unit) in _ordered(_table(_table(net, "transformer"), subtype)) if unit isa AbstractDict]
    isempty(units) && return (; bands, undecided)
    known(bus) = get(_table(net, "bus"), bus, nothing) isa AbstractDict
    cn = _ConductorNominals(net, _assign_nominal_voltages(net))
    service = cn.cv.context.service
    conflicting = _conflicting_services(net, service)

    stated = Dict{Tuple{String,String},Vector{Tuple{Int,Float64}}}()    # by bus and band field
    for (k, (subtype, id, unit)) in enumerate(units)
        coils = _regulator_coils(net, subtype, unit)
        buses = (string(get(unit, "bus_from", "")), string(get(unit, "bus_to", "")))
        found = Tuple{String,String,Float64}[]
        reason = coils === nothing || !all(known, buses) ? "unsupported_connection" :
            any(bus -> service(bus) in conflicting, buses) ? "conflicting_levels" : nothing
        for ends in (reason === nothing ? coils : ())
            sides = [_coil_nominal(cn, net, bus, e) for (bus, e) in zip(buses, ends)]
            # The two sides are one conductor, so either answers for both.
            volts = [v for (v, _) in sides if v !== nothing]
            if isempty(volts)
                reason = last(first(sides)); break
            elseif maximum(volts) - minimum(volts) > _SPANNING_RATING_TOL * maximum(volts)
                reason = "conflicting_levels"; break
            end
            for (bus, e) in zip(buses, ends), field in _dss_coil_band([nodes.nodes[bus][t] for t in e])
                push!(found, (bus, field, first(volts)))
            end
        end
        if reason === nothing
            foreach(((bus, field, v),) -> push!(get!(() -> Tuple{Int,Float64}[], stated, (bus, field)), (k, v)), found)
        else
            push!(undecided, (subtype=subtype, id=id, reason=reason))
        end
    end
    shared = Set{Int}()
    for ((bus, field), values) in stated
        lo, hi = extrema(last, values)
        hi - lo > _SPANNING_RATING_TOL * hi ? union!(shared, first.(values)) :
            (get!(() -> Dict{String,Float64}(), bands, bus)[field] = hi)
    end
    for k in sort!(collect(shared))
        push!(undecided, (subtype=units[k][1], id=units[k][2], reason="shared_bus_band"))
    end
    return (; bands, undecided)
end

# State `bands` on the buses of `net`, which is changed. `net` has the roles that
# `_with_dss_nodes` declares, and PowerIO wants one entry per phase or pair.
function _state_dss_bands!(net, bands)
    for (bus, fields) in bands, (field, v) in fields
        record = net["bus"][bus]
        n = count(!in(net["terminal_conventions"]["neutral"]), _labels(get(record, "terminal_names", nothing)))
        record[field] = fill(v, field in _DSS_PAIR_BAND ? div(n * (n - 1), 2) : n)
    end
    return net
end

# Whether a diagnostic is about a band that only `_state_dss_bands!` stated: that the deck
# does not hold it, or that the bus has no neutral for it.
function _is_stated_band(d, bands, net)
    about = d.code == "EMIT.DSS.FIELD_DROPPED" ? (bus, field) -> "bus $bus: `$field`" :
        d.code == "READ.BMOPF.SEMANTIC_INVALID" ? (bus, field) -> "bus.$bus: $field needs a neutral" : return false
    return any(startswith(d.message, about(bus, field)) && !haskey(net["bus"][bus], field)
        for (bus, fields) in bands for field in keys(fields))
end

# A unit that nothing feeds is at 0 V at any rating, so its rating does not matter.
_dss_rating_matters(unit::_DSSUndecidedUnit) = unit.reason != "no_supply"

function _dss_regulator_voltage_finding(undecided)
    isempty(undecided) && return nothing
    shown = join(("'$(u.id)' ($(u.reason))" for u in first(undecided, 5)), ", ")
    length(undecided) > 5 && (shown *= ", ...")
    Finding(WARNING, "W.EXPORT.DSS_VOLTAGE_UNDETERMINED", :provenance, :network, nothing,
        "The case does not determine the rated voltage of $(length(undecided)) regulator(s), which " *
        "OpenDSS needs: $shown.",
        Dict{String,Any}("units" => [Dict{String,Any}("subtype" => u.subtype, "id" => u.id,
            "reason" => u.reason) for u in undecided]))
end
