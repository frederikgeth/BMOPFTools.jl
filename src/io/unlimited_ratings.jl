# io/unlimited_ratings.jl
#
# An `s_max` entry of `Inf` leaves its coil or conductor without an apparent-power
# limit. JSON has no infinity, so a file stores such an entry as `null`:
#
#     "s_max": [3000.0, 3000.0, null]
#
# The array keeps one entry per coil or conductor, so an unlimited entry stays
# distinct from a forgotten one. `parse_bmopf` and the private copy a solve is
# built from read the null as `Inf`; `write_bmopf` writes `Inf` as null.
# `case_sha256` hashes the case as parsed, so a case and its file have one
# fingerprint.
# A null for the whole field is not a spelling of "unlimited": it is refused
# (`_s_max_shape_issue`).
const _S_MAX_VECTOR_COLLECTIONS = ("line", "linecode", "switch", "generator", "ibr")

_has_s_max_entry(pred, c) = c isa AbstractDict &&
    get(c, "s_max", nothing) isa AbstractVector && any(pred, c["s_max"])

_is_unlimited_entry(x) = x isa Real && x == Inf

# `net` itself when no `s_max` entry satisfies `pred`; otherwise a copy that shares
# every record it does not change.
function _replace_s_max_entries(net::AbstractDict, pred, value)
    out = net
    for coll in _S_MAX_VECTOR_COLLECTIONS
        records = get(net, coll, nothing)
        records isa AbstractDict || continue
        any(c -> _has_s_max_entry(pred, c), values(records)) || continue
        out === net && (out = Dict{String,Any}(string(k) => v for (k, v) in net))
        out[coll] = Dict{String,Any}(string(id) => _has_s_max_entry(pred, c) ?
            merge(Dict{String,Any}(string(k) => v for (k, v) in c), Dict{String,Any}(
                "s_max" => [pred(x) ? value : x for x in c["s_max"]])) : c
            for (id, c) in records)
    end
    return out
end

_s_max_null_to_inf(net::AbstractDict) = _replace_s_max_entries(net, isnothing, Inf)
_s_max_inf_to_null(net::AbstractDict) =
    _replace_s_max_entries(net, _is_unlimited_entry, nothing)

# In place, for the ingest boundary, which owns its dict.
function _s_max_null_to_inf!(net::AbstractDict)
    view = _s_max_null_to_inf(net)
    view === net || foreach(coll -> haskey(view, coll) && (net[coll] = view[coll]),
                            _S_MAX_VECTOR_COLLECTIONS)
    return net
end
