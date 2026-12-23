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
# `x__coil2_3`, … if the deck uses that name for another load.
function _second_coil_name(name, accept)
    base = "$(name)__coil2"
    accept(base) && return base
    for k in Iterators.countfrom(2)
        accept("$(base)_$k") && return "$(base)_$k"
    end
end

"""
    _split_dss_open_delta_loads!(net, dn) -> Dict(load => second coil)

Make sure that every open-delta load of the OpenDSS source `dn` is a pair of
single-phase loads in `net`, the network PowerIO emitted. Returns the name of
the load that holds the second coil, by the name of the source load, both in
lower case. Throws an `ArgumentError` if a load repeats a terminal, as PowerIO
0.12.8 does.
"""
function _split_dss_open_delta_loads!(net, dn)
    second = Dict{String,String}()
    loads = get(net, "load", Dict{String,Any}())
    keys_by_name = Dict(lowercase(k) => k for k in keys(loads))
    source_names = Set(lowercase(string(item.name)) for item in dn.data.loads)
    for item in dn.data.loads
        _is_dss_open_delta(item) || continue
        name = lowercase(string(item.name))
        key = get(keys_by_name, name, nothing)
        key === nothing && continue     # disabled, and left out by PowerIO
        load = loads[key]
        if length(load["terminal_map"]) == 2
            # The source names are taken, so the first candidate that is not
            # one of them is the record PowerIO made for this load.
            coil = _second_coil_name(name, !in(source_names))
            haskey(keys_by_name, coil) || throw(ArgumentError(
                "DSS open-delta load $name has no record for its second coil"))
            second[name] = coil
            continue
        end
        terminals = load["terminal_map"]
        allunique(terminals) || throw(ArgumentError(
            "DSS open-delta load $name repeats a terminal in $(join(terminals, "."))"))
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
