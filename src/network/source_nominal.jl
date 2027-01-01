# The nominal voltage of a voltage source, which is not its set-point.
#
# `v_magnitude` is the voltage a source is operated at. A substation busbar is
# commonly held a few percent above nominal, so a level, a per-unit base or a
# statutory band taken from it moves with the operating point. Every reader of a
# source's nominal goes through `_source_nominals`, which takes the first of
#
#   v_declared            the nominal declared on the source's bus (V, per
#                         conductor); `from_dss` writes it from `basekv`
#   transformer_winding   v_nom/k of the isolating windings on the service
#                         (k as in `winding_voltage.jl`)
#   load_v_nom            v_nom of the loads on the service, per conductor
#   standard_level        the only standard level the set-point can belong to
#   setpoint              the set-point itself, with W.VOLT.SOURCE_NOMINAL_UNDECIDED
#
# The service is the set of buses that lines, closed switches and regulators join
# by more than a neutral. Windings and loads count only within
# `_NOMINAL_SETPOINT_WINDOW` of the set-point: beyond it they are rated for
# another voltage. The order never asks how close the evidence is to the
# set-point otherwise, so moving the set-point does not move the nominal.
#
# The set-point of a source is the median of its nonzero phase magnitudes. The
# maximum would let one high phase stand for the source.

# A set-point outside this fraction of a nominal is not an operating point of it:
# the ±10 % supply band of EN 50160.
const _NOMINAL_SETPOINT_WINDOW = 0.10
# Reach of the standard-level snap: the usual ±5 % set-point range, and the rounding
# of level names. Every other level within `_NOMINAL_SETPOINT_WINDOW` competes.
const _NOMINAL_SNAP_TOL = 0.06
# A set-point this close to a standard level is at it, although another is within
# `_NOMINAL_SNAP_TOL`.
const _NOMINAL_AT_LEVEL_RTOL = 1e-3
# Ratings this close name one level (230 V and 230.94 V).
const _NOMINAL_SAME_LEVEL_RTOL = 5e-3
# An inferred nominal this far from the set-point is worth a Finding.
const _NOMINAL_NOTICE_RTOL = 0.01

const _SourceNominal = @NamedTuple{source::String, bus::String, nominal::Float64,
                                   setpoint::Float64, basis::String, n_evidence::Int}

_source_nominal_record(s::_SourceNominal) = Dict{String,Any}(
    "source" => s.source, "bus" => s.bus, "nominal_v" => s.nominal,
    "setpoint_v" => s.setpoint, "basis" => s.basis, "n_evidence" => s.n_evidence)

# The operating magnitude of a source, `nothing` when it states none. A source at
# zero volts only earths a terminal.
function _source_setpoint(vs)
    magnitudes = get(vs, "v_magnitude", nothing)
    magnitudes === nothing && return nothing
    values = [x for x in abs.(Float64.(magnitudes)) if isfinite(x)]
    isempty(values) && return nothing
    filter!(!iszero, values)
    isempty(values) ? 0.0 : median(values)
end

# The declared nominal of a bus, or `nothing`. The schema check reports a value
# that is not a positive number.
function _declared_nominal(net, bus)
    record = get(_table(net, "bus"), bus, nothing)
    record isa AbstractDict || return nothing
    v = get(record, "v_declared", nothing)
    v isa Real && !(v isa Bool) && isfinite(v) && v > 0 ? Float64(v) : nothing
end

# Whether `setpoint` can be an operating point of `nominal`. The rounding of
# 1.1·v/v must not decide.
_operates_at(setpoint, nominal; tol=_NOMINAL_SETPOINT_WINDOW) =
    abs(setpoint / nominal - 1) <= tol + sqrt(eps())

# The level most of `ratings` name, as `(volts, count)`; the lower of two equally
# common ones. Ratings of one level can differ in rounding: its commonest value
# stands for it.
function _commonest_level(ratings)
    commonest(values) = (tally = Dict{Float64,Int}();
        foreach(v -> tally[v] = get(tally, v, 0) + 1, values);
        first(sort!(collect(tally); by=((v, n),) -> (-n, v)))[1])
    groups = Vector{Float64}[]
    for v in sort(ratings)
        isempty(groups) || v > first(last(groups)) * (1 + _NOMINAL_SAME_LEVEL_RTOL) ?
            push!(groups, [v]) : push!(last(groups), v)
    end
    group = first(sort!(groups; by=g -> (-length(g), first(g))))
    (commonest(group), length(group))
end

# Nominal voltages in common use, phase to neutral (V): the rounded ones, then the
# line-to-line ones over √3. They are more than `_VOLTAGE_PRESETS`, because a level
# missing here is a level that would be snapped to its neighbor: 13.8 kV to 13.2 kV,
# 240 V to 230 V. Sources: IEC 60038, ANSI C84.1 and national practice.
const _STANDARD_LEVELS = Dict{Int,Vector{Float64}}(
    50 => vcat([230.0, 220.0, 240.0, 400.0],
        [400, 415, 690, 3000, 3300, 6000, 6600, 10e3, 11e3, 15e3, 20e3, 22e3, 30e3, 33e3, 35e3,
         45e3, 66e3, 110e3, 132e3, 150e3, 220e3, 275e3, 330e3, 400e3, 500e3] ./ sqrt(3)),
    60 => vcat([120.0, 127.0, 220.0, 240.0, 277.0, 347.0, 2400.0, 7200.0, 7620.0, 14400.0, 19920.0],
        [208, 480, 600, 4160, 4800, 6900, 8320, 12e3, 12.47e3, 13.2e3, 13.8e3, 20.78e3, 22.86e3,
         23e3, 24.94e3, 34.5e3, 46e3, 69e3, 115e3, 138e3, 161e3, 230e3, 345e3, 500e3, 765e3] ./ sqrt(3)))

# The standard levels for the frequency of the case; those of both systems when it
# states none.
function _standard_levels(net)
    f = get(_table(net, "meta"), "frequency", nothing)
    f in (50, 60) ? _STANDARD_LEVELS[Int(f)] : vcat(_STANDARD_LEVELS[50], _STANDARD_LEVELS[60])
end

# The standard level `setpoint` operates at, or `nothing` when none is near or it
# may be an operating point of another: 250 V is 240 V at 1.04 as well as 230 V at
# 1.087. Two spellings of one level (230 V and 400/√3 V) count once, as the first
# listed. A set-point at a level is returned as it is: it may be another spelling,
# as 12.7 kV of 22/√3 kV. One at √3 times a level (11000 V) is likely a
# line-to-line value, which states no per-conductor nominal.
function _standard_level(setpoint, levels)
    at_level(v) = any(level -> _operates_at(v, level; tol=_NOMINAL_AT_LEVEL_RTOL), levels)
    at_level(setpoint) && return setpoint
    at_level(setpoint / sqrt(3)) && return nothing
    near = [v for v in levels if _operates_at(setpoint, v)]
    isempty(near) && return nothing
    maximum(near) <= minimum(near) * (1 + _NOMINAL_SAME_LEVEL_RTOL) || return nothing
    _operates_at(setpoint, first(near); tol=_NOMINAL_SNAP_TOL) ? first(near) : nothing
end

# Per-conductor nominals that the isolating windings and the loads of each service
# in `services` are rated for.
function _service_ratings(ctx::_WindingContext, services)
    net = ctx.net
    windings = Dict{String,Vector{Float64}}()
    loads = Dict{String,Vector{Float64}}()
    add!(table, service, v) = isfinite(v) && v > 0 && push!(get!(() -> Float64[], table, service), v)
    transformers = _table(net, "transformer")
    for subtype in TRANSFORMER_SUBTYPES
        subtype in GALVANIC_CONTINUOUS_SUBTYPES && continue
        for unit in _records(_table(transformers, subtype))
            sides = _rated_windings(subtype, unit)
            here = [ctx.service(bus) for (bus, _, _, _) in sides]
            any(in(services), here) || continue
            factors = _winding_factors(ctx, subtype, unit)
            for (service, (_, _, v, _), f) in zip(here, sides, factors)
                service in services && f.reason === nothing && add!(windings, service, v / f.k)
            end
        end
    end
    for load in _records(_table(net, "load"))
        bus, rated = get(load, "bus", nothing), get(load, "v_nom", nothing)
        bus isa AbstractString && (service = ctx.service(bus)) in services || continue
        values = rated isa Real ? [rated] : rated isa AbstractVector ? rated : continue
        coils, _ = _load_coils(ctx, load)
        coils === nothing && continue
        length(values) in (1, length(coils)) || continue
        for (k, (t, u)) in enumerate(coils)
            v = length(values) == 1 ? only(values) : values[k]
            v isa Real || continue
            factor = u === nothing ? (k=1.0, reason=nothing) :
                _phase_to_phase_factor(ctx, bus, [t, u]; rated=get(load, "configuration", nothing) == "DELTA")
            factor.reason === nothing && add!(loads, service, Float64(v) / factor.k)
        end
    end
    (windings, loads)
end

"""
    _source_nominals(net; context=nothing) -> Vector{_SourceNominal}

The per-conductor nominal voltage of every voltage source that states a
magnitude, in id order, with its set-point and the evidence used (`basis`; see
the head of this file). A source at zero volts has the nominal 0 and the basis
`zero_reference`. `context` is the `_WindingContext` of `net`, if the caller has
one.
"""
_source_nominals(net::Dict{String,Any}; context=nothing)::Vector{_SourceNominal} =
    _memoized(() -> _resolve_source_nominals(net, context), :source_nominals, net)

function _resolve_source_nominals(net, context)
    out = _SourceNominal[]
    open = Tuple{Int,String}[]              # position in `out` and bus of a source to infer
    sources = _table(net, "voltage_source")
    for id in sort!(collect(keys(sources)))
        vs = sources[id]
        vs isa AbstractDict || continue
        bus, setpoint = get(vs, "bus", nothing), _source_setpoint(vs)
        bus isa AbstractString && setpoint !== nothing || continue
        declared = _declared_nominal(net, bus)
        nominal, basis = iszero(setpoint) ? (0.0, "zero_reference") :
            declared !== nothing ? (declared, "v_declared") : (setpoint, "setpoint")
        push!(out, (source=String(id), bus=String(bus), nominal=nominal, setpoint=setpoint,
                    basis=basis, n_evidence=basis == "v_declared" ? 1 : 0))
        basis == "setpoint" && push!(open, (length(out), String(bus)))
    end
    isempty(open) && return out
    ctx = context === nothing ? _winding_context(net) : context
    ratings = _service_ratings(ctx, Set{String}(ctx.service(bus) for (_, bus) in open))
    levels = _standard_levels(net)
    for (i, bus) in open
        s = out[i]
        for (basis, table) in zip(("transformer_winding", "load_v_nom"), ratings)
            near = [v for v in get(table, ctx.service(bus), Float64[]) if _operates_at(s.setpoint, v)]
            isempty(near) && continue
            nominal, n = _commonest_level(near)
            out[i] = (; s..., nominal, basis, n_evidence=n)
            break
        end
        out[i].basis == "setpoint" || continue
        level = _standard_level(s.setpoint, levels)
        level === nothing || (out[i] = (; s..., nominal=level, basis="standard_level", n_evidence=1))
    end
    out
end

# Nominal of one source, `nothing` when it states no usable magnitude.
function _source_nominal(net, id)
    nominals = _source_nominals(net)
    i = findfirst(s -> s.source == String(id), nominals)
    i === nothing ? nothing : nominals[i].nominal
end

# Nominal of every source bus; the highest where sources share a bus.
function _source_bus_nominals(nominals::Vector{_SourceNominal})::Dict{String,Float64}
    levels = Dict{String,Float64}()
    for s in nominals
        levels[s.bus] = max(s.nominal, get(levels, s.bus, s.nominal))
    end
    levels
end

const _NOMINAL_BASIS_TEXT = Dict(
    "transformer_winding" => "the rating of the transformer windings connected to it",
    "load_v_nom" => "the v_nom of the loads connected to it",
    "standard_level" => "the nearest standard voltage")

# `tables()` gives the tables of the case, for which buses share a service.
function _check_source_nominals!(findings, net, nominals; tables=() -> _topology_tables(net), roles=_index_roles(net))
    volts(v) = "$(round(v; sigdigits=5)) V"
    for s in nominals
        s.basis == "zero_reference" && continue
        detail = _source_nominal_record(s)
        if s.basis == "setpoint"
            push!(findings, Finding(WARNING, "W.VOLT.SOURCE_NOMINAL_UNDECIDED", :voltage_levels,
                :voltage_source, s.source,
                "Nothing in the case states the nominal voltage of voltage source '$(s.source)', so its " *
                "set-point ($(volts(s.setpoint))) was used. Levels, per-unit bases and voltage bands move " *
                "with the set-point. Declare the nominal as v_declared on bus '$(s.bus)'.", detail))
        elseif s.basis != "v_declared" && !_operates_at(s.setpoint, s.nominal; tol=_NOMINAL_NOTICE_RTOL)
            push!(findings, Finding(INFO, "I.VOLT.SOURCE_NOMINAL_INFERRED", :voltage_levels,
                :voltage_source, s.source,
                "Voltage source '$(s.source)' is operated at $(volts(s.setpoint)), " *
                "$(round(s.setpoint / s.nominal; digits=3)) pu of the nominal $(volts(s.nominal)) taken from " *
                "$(_NOMINAL_BASIS_TEXT[s.basis]). Declare v_declared on bus '$(s.bus)' to state it.", detail))
        elseif s.basis == "v_declared" && !_operates_at(s.setpoint, s.nominal)
            detail["reason"] = "declared_far_from_setpoint"
            push!(findings, Finding(WARNING, "W.VOLT.SOURCE_NOMINAL_CONFLICT", :voltage_levels,
                :voltage_source, s.source,
                "Bus '$(s.bus)' declares a nominal of $(volts(s.nominal)), but voltage source '$(s.source)' " *
                "is operated at $(volts(s.setpoint)). v_declared is per conductor (phase to neutral), not " *
                "line to line. The declared value was used.", detail))
        end
    end
    live = [s for s in nominals if s.basis != "zero_reference"]
    length(live) > 1 || return
    # Sources on one service have one nominal, whatever each is set to.
    is_return(_, t) = roles !== nothing && (t in roles.neutral || t in roles.earth)
    copper = _Copper(tables(), roles, is_return; of_bus=false)
    groups = Dict{String,Vector{_SourceNominal}}()
    foreach(s -> push!(get!(() -> _SourceNominal[], groups, _service_name(copper, s.bus)), s), live)
    for key in sort!(collect(keys(groups)))
        group = groups[key]
        lo, hi = extrema(s.nominal for s in group)
        hi - lo > _NOMINAL_SAME_LEVEL_RTOL * hi || continue
        push!(findings, Finding(WARNING, "W.VOLT.SOURCE_NOMINAL_CONFLICT", :voltage_levels,
            :voltage_source, first(group).source,
            "Voltage sources $(join(("'$(s.source)' ($(volts(s.nominal)))" for s in group), ", ")) feed the " *
            "same conductors but have different nominal voltages. Declare the same v_declared on their buses.",
            Dict{String,Any}("reason" => "sources_disagree", "sources" => _source_nominal_record.(group))))
    end
end
