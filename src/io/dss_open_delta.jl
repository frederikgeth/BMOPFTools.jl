# A two-phase delta OpenDSS load is an open delta: three conductors, one coil
# between the first and second and one between the second and third. A BMOPF
# DELTA load on three terminals has three coils, the last from the third
# terminal back to the first, so it cannot hold the pair. `from_dss` writes
# two SINGLE_PHASE loads instead: `x`, and `x__coil2` for the second coil.
#
# PowerIO 0.12.8 and later write that form (powerio#778). Up to 0.12.7 it
# writes a DELTA record with three terminals and two powers, which is not a
# BMOPF load; `_split_dss_open_delta_loads!` replaces it with what 0.12.8
# writes, and can go once the compat entry excludes 0.12.7.

const _LOAD_COIL_FIELDS = ("p_nom", "q_nom", "v_nom", "gamma_p", "gamma_q",
    "alpha_z", "alpha_i", "alpha_p", "beta_z", "beta_i", "beta_p")

_is_dss_open_delta(item) =
    lowercase(string(get(item, :configuration, ""))) == "delta" &&
    length(get(item, :terminal_map, ())) == 3 && length(get(item, :p_nom, ())) == 2

# PowerIO's choice of name: `x__coil2`, or the first free one of `x__coil2_2`,
# `x__coil2_3`, … if the deck uses that name for another enabled load.
function _second_coil_name(name, accept)
    base = "$(name)__coil2"
    accept(base) && return base
    for k in Iterators.countfrom(2)
        accept("$(base)_$k") && return "$(base)_$k"
    end
end

function _invalid_open_delta(message)
    code = "EMIT.BMOPF.OPEN_DELTA_INVALID"
    return PowerIO.PowerIOError(code, message, [PowerIO.Diagnostic(code, :error, message,
        nothing, nothing, nothing, PowerIO.SourceSpan[], String[], nothing)])
end

_dss_load_names(dn) = Set(lowercase(string(item.name)) for item in dn.data.loads)

"""
    _dss_second_coils(net, dn) -> Dict(load => second coil)

The open-delta loads of the OpenDSS source `dn` that PowerIO itself wrote as two
single-phase loads: the name of the load that holds the second coil, by the name
of the source load, both in lower case. `net` and `dn` are as PowerIO returned
them, since its choice of name depends on every load in `dn`.
"""
function _dss_second_coils(net, dn)
    second = Dict{String,String}()
    source_names = _dss_load_names(dn)
    records = Dict(lowercase(k) => v for (k, v) in get(net, "load", Dict{String,Any}()))
    for item in dn.data.loads
        _is_dss_open_delta(item) || continue
        name = lowercase(string(item.name))
        haskey(records, name) && length(records[name]["terminal_map"]) == 2 || continue
        # The source names are taken, so the first candidate that is not one of
        # them is the record PowerIO made for this load.
        coil = _second_coil_name(name, !in(source_names))
        haskey(records, coil) && (second[name] = coil)
    end
    return second
end

"""
    _split_dss_open_delta_loads!(net, dn, second) -> second

Make sure that every open-delta load of the OpenDSS source `dn` is a pair of
single-phase loads in `net`. Both hold enabled elements only. `second` is the
result of [`_dss_second_coils`](@ref) and gains the pairs made here. A load that
repeats a terminal or lacks a value for a coil fails with the error code with
which PowerIO 0.12.8 refuses it.
"""
function _split_dss_open_delta_loads!(net, dn, second)
    loads = get(net, "load", Dict{String,Any}())
    keys_by_name = Dict(lowercase(k) => k for k in keys(loads))
    source_names = _dss_load_names(dn)
    for item in dn.data.loads
        _is_dss_open_delta(item) || continue
        name = lowercase(string(item.name))
        key = get(keys_by_name, name, nothing)
        key === nothing && continue
        load = loads[key]
        if length(load["terminal_map"]) == 2
            haskey(second, name) || throw(ArgumentError(
                "DSS open-delta load $name has no record for its second coil"))
            continue
        end
        terminals = load["terminal_map"]
        allunique(terminals) || throw(_invalid_open_delta(
            "load $name repeats a terminal in $(join(terminals, "."))"))
        for field in _LOAD_COIL_FIELDS
            values = get(load, field, nothing)
            values isa AbstractVector && length(values) != 2 && throw(_invalid_open_delta(
                "load $name has $(length(values)) values of $field for its two coils"))
        end
        records = map(1:2) do k
            record = deepcopy(load)
            record["configuration"] = "SINGLE_PHASE"
            record["terminal_map"] = terminals[k:k+1]
            for field in _LOAD_COIL_FIELDS
                get(record, field, nothing) isa AbstractVector &&
                    (record[field] = record[field][k:k])
            end
            record
        end
        coil = _second_coil_name(name, n -> !(n in source_names) && !haskey(keys_by_name, n))
        loads[key], loads[coil] = records
        keys_by_name[coil] = coil
        second[name] = coil
    end
    return second
end

# The records of a source load in the imported network, as `(id, load, first)`
# where `first` is the source coil that the first coil of the record holds.
function _dss_load_records(net, item, second_coils)
    name = lowercase(string(item.name))
    ids = haskey(second_coils, name) ? [name, second_coils[name]] : [name]
    loads = get(net, "load", Dict{String,Any}())
    return [(id, loads[id], k) for (k, id) in enumerate(ids)
            if get(loads, id, nothing) isa AbstractDict]
end

# OpenDSS defaults, for a load whose deck does not state the property.
const _DSS_LOAD_VOLTAGE_DEFAULTS = (vminpu=0.95, vmaxpu=1.05, vlowpu=0.5)

# The voltage band, in per unit of the load's kV, in which OpenDSS keeps a load
# on the law of its model.
function _dss_load_voltage_band(item)
    law = hasproperty(item, :voltage_model) ? item.voltage_model : nothing
    law isa AbstractDict || (law = Dict{String,Any}())
    value(typed, field) = something(_powerio_float(get(law, typed, nothing)),
        _powerio_float(_powerio_extra(item, string(field))), _DSS_LOAD_VOLTAGE_DEFAULTS[field])
    return max(value("v_min_pu", :vminpu), value("v_low_pu", :vlowpu)), value("v_max_pu", :vmaxpu)
end

# Nominal voltage across a single-phase coil of an imported load, or `nothing`.
# The phase terminals are OpenDSS nodes 1 to 3, a third of a turn apart except
# behind a center-tapped winding, where the two legs are opposite.
function _dss_coil_connection_voltage(net, load, cache)
    base = get(_lle_bases!(net, cache), load["bus"], nothing)
    base === nothing && return nothing
    others = union(_neutral_labels(net), _earth_labels(net))
    phases = count(!in(others), load["terminal_map"])
    phases == 0 && return nothing
    phases == 1 && return base
    return base * (load["bus"] in _lle_split!(net, cache) ? 2.0 : sqrt(3))
end

"""
    _record_dss_open_deltas!(net, dn, second_coils) -> net

Record what the import made of the two-phase delta elements of the OpenDSS
source `dn` in `net["_meta"]["opendss_open_delta"]`:

- `split_loads`: each source `load` with the `coils` that replace it;
- `outside_voltage_band`: each of these coils whose connection voltage lies
  outside the band in which OpenDSS keeps the load on its law. The imported coil
  has that law at every voltage. A model-2 load is a constant impedance at every
  voltage in OpenDSS too, and is left out;
- `unassessed_voltage_band`: coils whose connection voltage is not known;
- `unsupported`: generators and PVSystems, which are not split and have no valid
  record.

The entry is absent when the deck has no such element. Every PowerIO version
gives the same entry.
"""
function _record_dss_open_deltas!(net, dn, second_coils)
    split = Dict{String,Any}[]; outside = Dict{String,Any}[]
    unassessed = Dict{String,Any}[]; unsupported = Dict{String,Any}[]
    cache = _LLECache()
    for item in dn.data.loads
        records = _dss_load_records(net, item, second_coils)
        length(records) == 2 || continue
        name = lowercase(string(item.name))
        push!(split, Dict{String,Any}("load" => name, "coils" => [id for (id, _, _) in records]))
        _powerio_float(_powerio_extra(item, "model")) == 2 && continue
        vmin, vmax = _dss_load_voltage_band(item)
        for (id, load, _) in records
            voltage = _dss_coil_connection_voltage(net, load, cache)
            if voltage === nothing
                push!(unassessed, Dict{String,Any}("load" => id,
                    "reason" => "no nominal voltage for its terminals"))
                continue
            end
            ratio = voltage / only(load["v_nom"])
            vmin <= ratio <= vmax || push!(outside, Dict{String,Any}("load" => id,
                "connection_voltage" => voltage, "v_nom" => only(load["v_nom"]),
                "ratio" => ratio, "band" => [vmin, vmax]))
        end
    end
    for (family, class, field, value) in (("generator", "generator", "configuration", "DELTA"),
                                          ("ibr", "pvsystem", "topology", "THREE_LEG"))
        records = get(net, family, Dict{String,Any}())
        for id in sort!(collect(keys(records)))
            record = records[id]
            get(record, field, "") == value && length(record["terminal_map"]) == 3 &&
                length(get(record, "p_max", ())) == 2 || continue
            push!(unsupported, Dict{String,Any}("family" => family, "class" => class,
                "name" => id, "terminal_map" => copy(record["terminal_map"])))
        end
    end
    all(isempty, (split, unsupported)) && return net
    net["_meta"]["opendss_open_delta"] = Dict{String,Any}("split_loads" => split,
        "outside_voltage_band" => outside, "unassessed_voltage_band" => unassessed,
        "unsupported" => unsupported)
    return net
end

_dss_listed(items) = join(items[1:min(end, _DSS_LISTED_ELEMENTS)], "; ") *
    (length(items) > _DSS_LISTED_ELEMENTS ? "; … ($(length(items)) in total)" : "")

"""
    _dss_open_delta_findings(net) -> Vector{Finding}

`I.PROV.DSS_OPEN_DELTA_SPLIT`, `W.PROV.DSS_COIL_OUTSIDE_VOLTAGE_BAND` and
`E.PROV.DSS_OPEN_DELTA_UNSUPPORTED`, read from `_meta["opendss_open_delta"]`.
"""
function _dss_open_delta_findings(net::Dict{String,Any})
    out = Finding[]
    record = get(get(net, "_meta", Dict()), "opendss_open_delta", nothing)
    record isa AbstractDict || return out
    split = record["split_loads"]
    isempty(split) || push!(out, Finding(INFO, "I.PROV.DSS_OPEN_DELTA_SPLIT",
        :provenance, :load, nothing,
        "$(length(split)) two-phase delta OpenDSS load(s) were imported as two single-phase " *
        "loads each, one per coil: " *
        _dss_listed(["$(s["load"]) → $(join(s["coils"], ", "))" for s in split]) * ".",
        Dict{String,Any}("split_loads" => split)))
    outside, unassessed = record["outside_voltage_band"], record["unassessed_voltage_band"]
    messages = String[]
    isempty(outside) || push!(messages,
        "$(length(outside)) coil(s) of two-phase delta loads are connected to a voltage outside " *
        "the band in which OpenDSS applies the load model: " *
        _dss_listed(["$(c["load"]) at $(round(c["ratio"]; digits=3)) of its rated voltage, band " *
                     join(c["band"], " to ") for c in outside]) *
        ". OpenDSS solves them with another law; the imported loads keep the law of their model, " *
        "so their power differs from OpenDSS.")
    isempty(unassessed) || push!(messages,
        "The voltage band of $(length(unassessed)) coil(s) could not be checked: " *
        _dss_listed(["$(c["load"]) ($(c["reason"]))" for c in unassessed]) * ".")
    isempty(messages) || push!(out, Finding(WARNING, "W.PROV.DSS_COIL_OUTSIDE_VOLTAGE_BAND",
        :provenance, :load, nothing, join(messages, " "),
        Dict{String,Any}("outside_voltage_band" => outside,
                         "unassessed_voltage_band" => unassessed)))
    for u in record["unsupported"]
        push!(out, Finding(ERROR, "E.PROV.DSS_OPEN_DELTA_UNSUPPORTED", :provenance,
            Symbol(u["family"]), u["name"],
            "OpenDSS $(u["class"]).$(u["name"]) is a two-phase delta element, with two coils on " *
            "three conductors. BMOPF has no such connection and the import does not split it: the " *
            "record has two entries on the terminals $(join(u["terminal_map"], ", ")), which " *
            "`solve_pf` refuses. Write it in the deck as two single-phase elements.",
            Dict{String,Any}("class" => u["class"], "terminal_map" => u["terminal_map"])))
    end
    return out
end
