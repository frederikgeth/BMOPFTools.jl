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

_null_entries_to_infinity(net::AbstractDict) = _replace_limit_entries(net, (x, _) -> x === nothing, identity)
# The limits as every function that computes with the entries reads them: without nulls
# and with one entry per phase or pair.
_null_to_no_limit(net::AbstractDict) = _without_return_entries(_null_entries_to_infinity(net))
# The same for a function that has no other way to report a null array.
_checked_limits(net::AbstractDict) = (_reject_null_limit_arrays(net); _null_to_no_limit(net))
_no_limit_to_null(net::AbstractDict) =
    _replace_limit_entries(net, (x, none) -> x isa Real && x == none, _ -> nothing)

# In place, for the ingest boundary, which owns its dict.
function _null_to_no_limit!(net::AbstractDict)
    view = _null_entries_to_infinity(net)
    view === net || foreach(((coll, _),) -> haskey(view, coll) && (net[coll] = view[coll]),
                            _NO_LIMIT_ENTRIES)
    return net
end

# ── Entries of the grounded return ───────────────────────────────────────────
#
# Before January 2027 the OPF took the terminal `n_ref` of a bus that also has a conductor
# neutral for a phase, so a case that it could solve has an entry for it in each
# per-phase array and for its pairs in `vpp_*`. Such an array is still accepted where
# those entries limit nothing: they are left out, and the array has one entry per phase.
# An array with a limit there is returned as it is. The solves refuse its length and
# `analyze` reports it. `parse_bmopf` leaves the entries in, so the fingerprint of a
# case does not change.

# The terminals with an entry in the old form, and the position of the one that is not a
# phase: all but the first neutral, which is `n_ref` itself where the bus lists it first.
# `nothing` for a bus without both returns.
function _old_entry_terminals(roles::TerminalRoles, bus)
    bus isa AbstractDict || return nothing
    names = get(bus, "terminal_names", nothing)
    names isa AbstractVector && _GROUNDED_REFERENCE_LABEL in names &&
        all(t -> t isa AbstractString, names) || return nothing
    _is_grounded_reference(bus, _GROUNDED_REFERENCE_LABEL) || return nothing
    _GROUNDED_REFERENCE_LABEL in roles.phase && return nothing
    neutral = _declared_bus_neutral(roles, bus)
    neutral == _GROUNDED_REFERENCE_LABEL && return nothing
    first_listed = findfirst(t -> t == neutral || t == _GROUNDED_REFERENCE_LABEL && t in roles.neutral, names)
    terminals = String[t for (k, t) in enumerate(names) if k != first_listed && !(t in roles.earth)]
    extra = findfirst(in((neutral, _GROUNDED_REFERENCE_LABEL)), terminals)
    return extra === nothing ? nothing : (terminals, extra)
end

# A lower limit of zero on a magnitude holds always.
_limits_nothing(field, x) = _is_unlimited_entry(field, x) ||
    endswith(field, "_min") && x isa Real && iszero(x)

# What the entry of each old-form array is for, and whether it is one of the return.
function _old_entries(field, terminals, extra)
    startswith(field, "vpp_") || return [(t, k == extra) for (k, t) in enumerate(terminals)]
    n = length(terminals)
    return [("$(terminals[i])-$(terminals[j])", i == extra || j == extra) for i in 1:n for j in i+1:n]
end

const _PER_PHASE_BUS_ARRAYS = (first.(_BUS_VOLTAGE_LIMIT_ARRAYS)..., "va_nom")

# The arrays of `bus` in the old form that can be read with one entry per phase, so read.
function _entries_per_phase(roles, bus)
    found = _old_entry_terminals(roles, bus)
    found === nothing && return nothing
    changed = Dict{String,Any}()
    for field in _PER_PHASE_BUS_ARRAYS
        v = get(bus, field, nothing)
        v isa AbstractVector || continue
        entries = _old_entries(field, found...)
        length(v) == length(entries) || continue
        # An angle limits nothing: the OPF applies no angle window to a grounded terminal.
        field == "va_nom" || all(x -> !x[1][2] || _limits_nothing(field, x[2]), zip(entries, v)) || continue
        changed[field] = [x for ((_, is_return), x) in zip(entries, v) if !is_return]
    end
    return isempty(changed) ? nothing : changed
end

# `net` itself without such an array; otherwise a copy that shares every record it does
# not change.
function _without_return_entries(net::AbstractDict)
    buses = get(net, "bus", nothing)
    buses isa AbstractDict || return net
    roles = nothing
    changed = Dict{String,Any}()
    for (id, bus) in buses
        bus isa AbstractDict && any(f -> haskey(bus, f), _PER_PHASE_BUS_ARRAYS) &&
            _is_grounded_reference(bus, _GROUNDED_REFERENCE_LABEL) || continue
        roles === nothing && (roles = _terminal_roles_or_nothing(net))
        roles === nothing && return net
        fields = _entries_per_phase(roles, bus)
        fields === nothing || (changed[string(id)] = merge(Dict{String,Any}(string(k) => v for (k, v) in bus), fields))
    end
    isempty(changed) && return net
    out = Dict{String,Any}(string(k) => v for (k, v) in net)
    out["bus"] = merge(Dict{String,Any}(string(k) => v for (k, v) in buses), changed)
    return out
end

"""
    _return_entry_problem(roles, bus, field) -> Union{Nothing,String}

Why an array of `bus` with an entry for the grounded return `n_ref` beside a
conductor neutral cannot be used: the entries that set a limit there, and what to
write instead. `nothing` where `field` is not such an array.
"""
function _return_entry_problem(roles, bus, field)
    found = _old_entry_terminals(roles, bus)
    v = get(bus, field, nothing)
    (found === nothing || !(v isa AbstractVector)) && return nothing
    entries = _old_entries(field, found...)
    length(v) == length(entries) || return nothing
    set = [t for (k, (t, is_return)) in enumerate(entries)
           if is_return && !_limits_nothing(field, v[k])]
    isempty(set) && return nothing
    return "The perfectly grounded terminal '$_GROUNDED_REFERENCE_LABEL' is a return, and like the neutral " *
        "it is not a phase, so $field takes no limit for $(join(set, ", ")). Give one entry per phase" *
        (startswith(field, "vpp_") ? " pair" : "") * " ($(length(entries) - count(last, entries)))" *
        (startswith(field, "vpp_") ? "." : ", and limit the neutral with vn_max.")
end
