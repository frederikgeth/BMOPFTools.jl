# io/unlimited_ratings.jl
#
# "No limit" for one entry of a limit array. An `s_max` entry of `Inf` leaves its
# coil or conductor without an apparent-power limit; a bus voltage entry of `-Inf`
# (a lower limit) or `Inf` (an upper one) leaves its conductor or pair without that
# limit. JSON has no infinity, so a file stores such an entry as `null`:
#
#     "s_max": [3000.0, 3000.0, null]
#     "v_min": [207.0, null, null]
#
# The array keeps one entry per coil, conductor or pair, so an unlimited entry stays
# distinct from a forgotten one. In memory `nothing` is accepted too: `parse_bmopf`, the
# private copy a solve is built from, and every public function that computes with the
# entries convert it to the infinity first (`_null_to_no_limit`), and `write_bmopf`
# writes the infinity as null. `case_sha256` hashes the case as parsed, so a case and its file have one
# fingerprint.
# A null for the whole field is not a spelling of "unlimited" and is refused: by
# `_s_max_shape_issue` for `s_max`; for a voltage limit by `parse_bmopf`, the functions that
# solve, change or convert a case and `bus_voltage_table` (`_reject_null_limit_arrays`), and
# reported by `schema_check`, `analyze` and, as a limit that was not assessed, `profile_solution`.
const _BUS_VOLTAGE_LIMIT_ARRAYS = (("v_min", -Inf), ("v_max", Inf), ("vpn_min", -Inf),
    ("vpn_max", Inf), ("vpp_min", -Inf), ("vpp_max", Inf))
const _NO_LIMIT_ENTRIES = (("bus", _BUS_VOLTAGE_LIMIT_ARRAYS),
    (coll => (("s_max", Inf),) for coll in ("line", "linecode", "switch", "generator", "ibr"))...)
const _NO_LIMIT_VALUE = Dict{String,Float64}((("s_max", Inf), _BUS_VOLTAGE_LIMIT_ARRAYS...))

# Whether `x` is the entry of a limit `field` that means "no limit".
_is_unlimited_entry(field, x) = x === nothing || x isa Real && x == get(_NO_LIMIT_VALUE, field, NaN)

# Whether a limit field, an array or a number, has an entry that limits something.
_limits_something(record, field) = (v = get(record, field, nothing);
    v isa AbstractVector ? any(x -> !_is_unlimited_entry(field, x), v) : !_is_unlimited_entry(field, v))

_null_limit_array_message(bid, field) = "Bus '$bid' field `$field` is null as a whole. Leave the field out for no " *
    "limit on any conductor or pair; null (`nothing` in memory) stands for no limit only as an entry of the array."

# The `(bus, field)` whose whole voltage limit array is null.
_null_limit_arrays(net::AbstractDict) = (buses = get(net, "bus", nothing);
    buses isa AbstractDict ? [(string(bid), field) for (bid, bus) in buses if bus isa AbstractDict
        for (field, _) in _BUS_VOLTAGE_LIMIT_ARRAYS if haskey(bus, field) && bus[field] === nothing] : Tuple{String,String}[])

function _reject_null_limit_arrays(net::AbstractDict)
    found = _null_limit_arrays(net)
    isempty(found) || throw(ArgumentError(_null_limit_array_message(minimum(found)...)))
    return
end

_has_entry(pred, c, (field, none)) = c isa AbstractDict &&
    get(c, field, nothing) isa AbstractVector && any(x -> pred(x, none), c[field])

# `net` itself when no such entry satisfies `pred`; otherwise a copy that shares
# every record it does not change.
function _replace_limit_entries(net::AbstractDict, pred, value)
    out = net
    for (coll, fields) in _NO_LIMIT_ENTRIES
        records = get(net, coll, nothing)
        records isa AbstractDict || continue
        any(c -> any(f -> _has_entry(pred, c, f), fields), values(records)) || continue
        out === net && (out = Dict{String,Any}(string(k) => v for (k, v) in net))
        out[coll] = Dict{String,Any}(string(id) => begin
            changed = Dict{String,Any}(field => [pred(x, none) ? value(none) : x for x in c[field]]
                for (field, none) in fields if _has_entry(pred, c, (field, none)))
            isempty(changed) ? c : merge(Dict{String,Any}(string(k) => v for (k, v) in c), changed)
        end for (id, c) in records)
    end
    return out
end

_null_to_no_limit(net::AbstractDict) = _replace_limit_entries(net, (x, _) -> x === nothing, identity)
# The same for a function that has no other way to report a null array.
_checked_limits(net::AbstractDict) = (_reject_null_limit_arrays(net); _null_to_no_limit(net))
_no_limit_to_null(net::AbstractDict) =
    _replace_limit_entries(net, (x, none) -> x isa Real && x == none, _ -> nothing)

# In place, for the ingest boundary, which owns its dict.
function _null_to_no_limit!(net::AbstractDict)
    view = _null_to_no_limit(net)
    view === net || foreach(((coll, _),) -> haskey(view, coll) && (net[coll] = view[coll]),
                            _NO_LIMIT_ENTRIES)
    return net
end
