# io/dss_dropped_elements.jl
#
# OpenDSS elements of the deck that do not reach the network.
#
# PowerIO keeps the source text of every object it has no model for among its
# untyped objects, and leaves the object out of the BMOPF output with a warning
# string. For a wire or a monitor nothing is lost. For a series capacitor or a
# current source the network is a different circuit from the one in the deck, so
# those elements are recorded here and reported by `E.PROV.DSS_ELEMENT_DROPPED`.
#
# One of them has an exact BMOPF record: a reactor given by `R` and `X` without
# `bus2` is an impedance to earth in OpenDSS, and is imported as a shunt.

# Classes whose objects carry no current. Any class that is not listed counts as
# an element, so a class this table does not know is reported.
const _DSS_CLASSES_WITHOUT_CURRENT = Set([
    # Data that other objects refer to. The import resolves the reference.
    "linecode", "linegeometry", "linespacing", "wiredata", "cndata", "tsdata",
    "xfmrcode", "loadshape", "growthshape", "priceshape", "tshape", "spectrum",
    "xycurve", "tcc_curve", "dynamicexp",
    # Meters.
    "energymeter", "monitor", "fmonitor", "sensor",
    # Controls and protection act on other elements. The network is the circuit
    # before they act.
    "regcontrol", "capcontrol", "swtcontrol", "invcontrol", "expcontrol",
    "storagecontroller", "gendispatcher", "espvlcontrol", "upfccontrol",
    "relay", "recloser", "fuse",
])

# The properties of an untyped object, with the lower-case name OpenDSS gives
# each. PowerIO leaves the name of a value it cannot place empty.
_dss_object_properties(object) =
    [(p[1] === nothing ? "" : lowercase(string(p[1])), string(p[2])) for p in object.props]

function _dss_last_property(properties, name)
    at = findlast(p -> p[1] == name, properties)
    return at === nothing ? nothing : strip(properties[at][2])
end

# Whether the deck disables an untyped object beyond doubt. If it is disabled
# only under an assumption, it is reported: a loss must not go unnoticed.
function _dss_object_is_disabled(class, name, properties, commands)
    state = _dss_element_state(class, name, _dss_last_property(properties, "enabled"), commands)
    return !state.enabled && state.assumption === nothing
end

"""
    _dss_earth_reactor(properties) -> (reactor, reason)

Read an OpenDSS reactor given by `R` and `X` whose `bus2` is not stated. OpenDSS
connects its second end to node 0 of `bus1`, so each phase is the impedance
`R + jX` from its node to earth. `reactor` has the `bus`, the `nodes` in phase
order, and `g` and `b` in siemens. It is `nothing` where the text does not
describe such a reactor, and `reason` then says why.

Only `bus1`, `phases`, `conn`, `R`, `X` and `enabled` are read. Any other
property can change the impedance (`Rp`, `kvar`, `basefreq`, a curve) or state
something a shunt does not hold, so the reactor is not imported.
"""
function _dss_earth_reactor(properties)
    get_last(name) = _dss_last_property(properties, name)
    no(reason) = (nothing, reason)
    isempty(something(get_last("bus2"), "")) ||
        return no("its second end is not at earth by default")
    other = sort!(unique(name for (name, _) in properties
        if !(name in ("bus1", "bus2", "phases", "conn", "r", "x", "enabled"))))
    isempty(other) || return no("the import does not read `$(join(other, "`, `"))` on this reactor")
    conn = lowercase(something(get_last("conn"), "wye"))
    conn in ("wye", "y", "ln") || return no("it is not connected to earth (`conn=$conn`)")
    phases = tryparse(Int, something(get_last("phases"), "3"))
    phases !== nothing && phases > 0 || return no("its number of phases is not a positive integer")
    # OpenDSS derives an unstated X from the default kvar: 1555 ohm on one phase.
    get_last("x") === nothing && return no("the deck does not state its `X`")
    r, x = _powerio_float(something(get_last("r"), "0")), _powerio_float(get_last("x"))
    (r === nothing || x === nothing) && return no("its `R` or `X` is not a number")
    magnitude = r^2 + x^2
    magnitude > 0 || return no("its impedance is zero")
    bus, stated... = split(lowercase(something(get_last("bus1"), "")), ".")
    isempty(bus) && return no("the deck does not state its `bus1`")
    nodes = [something(tryparse(Int, node), -1) for node in stated]
    # OpenDSS connects phase k to node k where the deck names no node.
    append!(nodes, length(nodes)+1:phases)
    nodes = nodes[1:phases]
    all(>(0), nodes) && allunique(nodes) || return no("its phases are not on different nodes")
    return ((bus=String(bus), nodes=string.(nodes), g=r / magnitude, b=-x / magnitude), nothing)
end

# Add the shunt of `reactor` to the BMOPF output of PowerIO, which still has
# node numbers for terminals. Returns why it cannot be added, or `nothing`.
function _add_dss_earth_reactor!(raw, name, reactor)
    buses = get(raw, "bus", Dict{String,Any}())
    id = findfirst(==(reactor.bus), Dict(k => lowercase(k) for k in keys(buses)))
    id === nothing && return "no imported element reaches its bus"
    # PowerIO numbers the terminal for node 0 after the highest node it knows.
    reached = setdiff(string.(get(buses[id], "terminal_names", [])),
                      string.(get(buses[id], "perfectly_grounded_terminals", [])))
    issubset(reactor.nodes, reached) ||
        return "no imported element reaches its node $(join(setdiff(reactor.nodes, reached), ", "))"
    shunts = get!(raw, "shunt", Dict{String,Any}())
    any(==(name) ∘ lowercase, keys(shunts)) &&
        return "another element has the record name `shunt.$name`"
    record = Dict{String,Any}("bus" => id, "terminal_map" => copy(reactor.nodes))
    n = length(reactor.nodes)
    for i in 1:n, j in 1:n
        record["G_$(i)_$j"] = i == j ? reactor.g : 0.0
        record["B_$(i)_$j"] = i == j ? reactor.b : 0.0
    end
    shunts[name] = record
    return nothing
end

# Why PowerIO kept an object untyped, by lower-case `class name`.
function _dss_untyped_reasons(diagnostics)
    reasons = Dict{String,String}()
    for d in diagnostics
        d.code == "READ.DSS.OBJECT_UNTYPED" || continue
        parts = split(d.message, ": "; limit=2)
        length(parts) == 2 || continue
        reasons[replace(lowercase(parts[1]), "." => " ")] =
            replace(parts[2], r"[;,] (kept|retained) untyped$" => "")
    end
    return reasons
end

"""
    _import_dss_untyped_elements!(raw, dn, diagnostics)

Account for the OpenDSS elements that PowerIO left out of its BMOPF output
`raw`. A reactor to earth is added as a shunt (see [`_dss_earth_reactor`](@ref))
and recorded in `_meta["powerio_intake_repairs"]`. Every other element goes to
`_meta["opendss_dropped_elements"]` with its `class`, `name`, the `buses` the
deck states and the `reason`. That entry is absent when nothing was dropped.

Objects that carry no current and elements the deck disables are not losses.
"""
function _import_dss_untyped_elements!(raw::Dict{String,Any}, dn, diagnostics)
    commands = _dss_state_commands(dn)
    reasons = _dss_untyped_reasons(diagnostics)
    dropped = Dict{String,Any}[]; repairs = Dict{String,Any}[]
    drop!(class, name, buses, reason) = push!(dropped, Dict{String,Any}(
        "class" => class, "name" => name, "buses" => buses, "reason" => reason))
    for object in get(dn.data, :untyped, [])
        class, name = lowercase(string(object.class)), lowercase(string(object.name))
        class in _DSS_CLASSES_WITHOUT_CURRENT && continue
        properties = _dss_object_properties(object)
        _dss_object_is_disabled(class, name, properties, commands) && continue
        reason = get(reasons, "$class $name", "BMOPF has no record for this class")
        # A reactor whose text has no R is not in the form handled here, and
        # PowerIO's own reason describes it better.
        if class == "reactor" && any(p -> p[1] in ("r", "x"), properties) &&
           isempty(something(_dss_last_property(properties, "bus2"), ""))
            reactor, reason = _dss_earth_reactor(properties)
            if reactor !== nothing
                reason = _add_dss_earth_reactor!(raw, name, reactor)
                if reason === nothing
                    push!(repairs, Dict{String,Any}("component" => "shunt.$name",
                        "rule" => "dss_reactor_without_bus2_is_an_impedance_to_earth",
                        "source" => "reactor.$name"))
                    continue
                end
            end
        end
        drop!(class, name, unique(first.(_dss_stated_ports(properties))), reason)
    end
    # PowerIO has a model for a transformer that BMOPF has no subtype for, so
    # only the diagnostic shows that the output lacks it.
    state = get(get(raw, "_meta", Dict()), "opendss_equipment_state", nothing)
    disabled = state === nothing ? Set{String}() :
        Set(e["name"] for e in state["excluded"] if e["class"] == "transformer")
    for d in diagnostics
        d.code == "EMIT.BMOPF.TRANSFORMER_UNSUPPORTED" || continue
        _, name = _powerio_message_element(d.message, true)
        name === nothing && (name = "unknown")
        name in disabled && continue
        item = findfirst(t -> lowercase(string(t.name)) == name, dn.data.transformers)
        buses = item === nothing ? String[] : unique(first.(_dss_ports(dn.data.transformers[item])))
        drop!("transformer", name, buses, "BMOPF has no transformer subtype for it")
    end
    isempty(dropped) && isempty(repairs) && return nothing
    meta = get!(raw, "_meta", Dict{String,Any}())
    isempty(dropped) || (meta["opendss_dropped_elements"] = dropped)
    isempty(repairs) || append!(get!(meta, "powerio_intake_repairs", Dict{String,Any}[]), repairs)
    return nothing
end

# `class.name` of every dropped element, for the import gate.
_dss_dropped_names(net) = sort!(String["$(e["class"]).$(e["name"])" for e in
    get(get(net, "_meta", Dict()), "opendss_dropped_elements", [])])

"""
    _dss_dropped_element_findings(net) -> Vector{Finding}

`E.PROV.DSS_ELEMENT_DROPPED`, read from `_meta["opendss_dropped_elements"]`.
"""
function _dss_dropped_element_findings(net::Dict{String,Any})
    dropped = get(get(net, "_meta", Dict()), "opendss_dropped_elements", nothing)
    dropped isa AbstractVector && !isempty(dropped) || return Finding[]
    return [Finding(ERROR, "E.PROV.DSS_ELEMENT_DROPPED", :provenance, :network, nothing,
        "$(length(dropped)) OpenDSS element(s) of the deck are missing from the network: " *
        _dss_listed(["$(e["class"]).$(e["name"]) ($(e["reason"]))" for e in dropped]) *
        ". The network is a different circuit from the deck, and its results do not describe " *
        "the deck. Replace each element in the deck with one the import reads, or add it to " *
        "the network.",
        Dict{String,Any}("dropped" => dropped))]
end
