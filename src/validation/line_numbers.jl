# validation/line_numbers.jl
#
# The numbers of lines and linecodes: `length`, the entries of the impedance and
# admittance matrices, `i_max`, `s_max`, a line's angle window `va_diff_min` and
# `va_diff_max`, and the numbers in a linecode's `derivation`.
# This file is the one place that says which values cannot be read. `schema_check`
# reports each record that has one (`E.SCHEMA.TYPE`); the analysis passes read a view
# of the case in which the value is unknown (`_with_readable_line_numbers`), never 0 or a
# default; and every OPF and power-flow build throws an `ArgumentError` that
# carries the code.

const _LINE_MATRIX_KEYS = ("R_series_", "X_series_", "G_from_", "G_to_", "B_from_", "B_to_")
const _DERIVATION_NUMBERS = ("earth_resistivity", "frequency", "temperature", "temperature_requested")
const _UNREADABLE_NUMBER_CODE = "E.SCHEMA.TYPE"
const _UNREADABLE_MAX_ENTRIES = 10       # fields listed in the evidence of one record

_is_finite_number(x) = x isa Real && !(x isa Bool) && isfinite(x)
# An infinite limit is "no limit", and a null entry is that for `s_max` only.
_is_limit_entry(x) = x isa Real && !(x isa Bool) && !isnan(x)
_is_readable_limit(field, v) = _is_limit_entry(v) ||
    v isa AbstractVector && all(x -> _is_limit_entry(x) || field == "s_max" && x === nothing, v)

_is_line_matrix_key(key) =
    any(prefix -> startswith(key, prefix) && first(_matrix_key_indices(key, prefix)) > 0, _LINE_MATRIX_KEYS)

# The fields of a line or linecode record that hold no readable number, sorted. A
# number of `derivation` is named `derivation.<field>`.
function _unreadable_numbers(record::AbstractDict)
    fields = String[]
    for (k, v) in record
        v isa Float64 && isfinite(v) && continue
        key = string(k)
        if key in ("length", "va_diff_min", "va_diff_max")
            _is_finite_number(v) || push!(fields, key)
        elseif key == "i_max" || key == "s_max"
            _is_readable_limit(key, v) || push!(fields, key)
        elseif key == "derivation"
            v isa AbstractDict || continue
            for name in _DERIVATION_NUMBERS
                haskey(v, name) && !_is_finite_number(v[name]) && push!(fields, "derivation.$name")
            end
        elseif !_is_finite_number(v) && _is_line_matrix_key(key)
            push!(fields, key)
        end
    end
    return sort!(fields)
end

_line_number_value(record, field) = startswith(field, "derivation.") ?
    record["derivation"][chopprefix(field, "derivation.")] : record[field]

# `(kind, id, fields)` of every line and linecode with an unreadable number.
function _unreadable_line_numbers(net::AbstractDict)
    found = @NamedTuple{kind::String, id::String, fields::Vector{String}}[]
    for kind in ("line", "linecode")
        records = get(net, kind, nothing)
        records isa AbstractDict || continue
        for (id, record) in records
            record isa AbstractDict || continue
            fields = _unreadable_numbers(record)
            isempty(fields) || push!(found, (; kind, id=string(id), fields))
        end
    end
    return sort!(found; by=b -> (b.kind, b.id))
end

_expected_line_number(field) = field in ("i_max", "s_max") ? "an array of numbers" : "a finite number"

const _BUILDER_CHECKED_NUMBERS = ("s_max", "va_diff_min", "va_diff_max")

# The fields that the power flow and the OPF refuse. They do not read `derivation`, nor
# the descriptive `length` of a line with matrices of its own. The builders check
# `s_max` (`_s_max_shape_issue`), the angle window (`_angle_window`) and a limit that
# is NaN themselves.
_refused_line_numbers(record, fields) = filter(fields) do field
    startswith(field, "derivation.") || field in _BUILDER_CHECKED_NUMBERS ? false :
    field == "length" ? !_line_has_inline_z(record) :
    field == "i_max" ? !_is_nan_limit(record[field]) : true
end
_is_nan_limit(v) = v isa Real ? !(v isa Bool) :
    v isa AbstractVector && all(x -> x isa Real && !(x isa Bool), v)

# One `E.SCHEMA.TYPE` per record, without a schema too.
function _check_line_numbers!(findings::Vector{Finding}, net, unreadable)
    for b in unreadable
        record = net[b.kind][b.id]
        field = first(b.fields); value = _line_number_value(record, field)
        others = length(b.fields) - 1
        refused = _refused_line_numbers(record, b.fields)
        path(f) = "[$(b.kind)][$(b.id)][$(replace(f, "." => "]["))]"
        expected = field in ("i_max", "s_max") ? "array" : "number"
        message = "$(uppercasefirst(b.kind)) '$(b.id)' has `$field` = $(repr(value)), which is not " *
            "$(_expected_line_number(field))" *
            (others == 0 ? "" : ", and $others more such field(s)") * ". " *
            (isempty(refused) ? "" : "The power flow and OPF refuse the case. ") *
            "The checks that need the value skip it. Supply the number" *
            (field in ("i_max", "va_diff_min", "va_diff_max") ? ", or leave the field out for no limit." : ".")
        push!(findings, Finding(ERROR, _UNREADABLE_NUMBER_CODE, :schema, Symbol(b.kind), b.id, message,
            Dict{String,Any}("reason" => "type", "path" => path(field), "schema_value" => expected,
                "field" => field, "value" => value, "n_entries" => length(b.fields),
                "entries" => [Dict{String,Any}("field" => f, "value" => _line_number_value(record, f))
                              for f in first(b.fields, _UNREADABLE_MAX_ENTRIES)])))
    end
    return findings
end

# Throws for the first line or linecode whose numbers the model cannot be built from.
function _refuse_unreadable_line_numbers(net::AbstractDict)
    for b in _unreadable_line_numbers(net)
        record = net[b.kind][b.id]
        refused = _refused_line_numbers(record, b.fields)
        isempty(refused) && continue
        field = first(refused)
        throw(ArgumentError("$(uppercasefirst(b.kind)) '$(b.id)': `$field` must be " *
            "$(_expected_line_number(field)), not $(repr(record[field])) ($_UNREADABLE_NUMBER_CODE)"))
    end
    return nothing
end

"""
    _with_readable_line_numbers(net) -> Dict{String,Any}

Return `net` with the unreadable numbers of lines and linecodes made unknown, for the
analysis passes. A `length`, a matrix entry and an `i_max` (its entries one by one)
become `NaN`, so the field still counts as given and no comparison with it holds; a
number of `derivation` is left out. `s_max` and the angle window stay, since their
readers take what is given.
A time series that scales such a field is dropped with it. Returns `net` itself when
all numbers can be read; otherwise it copies only what it changes. A pass that
computes with a matrix checks `_all_finite` first.
"""
function _with_readable_line_numbers(net::Dict{String,Any})
    _memoized(:readable_line_numbers, net) do
        _mask_line_numbers(net, _unreadable_line_numbers(net))
    end
end

function _mask_line_numbers(net, unreadable; value=_unknown_line_number)
    isempty(unreadable) && return net
    view = copy(net)
    for b in unreadable
        view[b.kind] === net[b.kind] &&
            (view[b.kind] = Dict{String,Any}(string(k) => v for (k, v) in net[b.kind]))
        record = view[b.kind][b.id] = Dict{String,Any}(string(k) => v for (k, v) in view[b.kind][b.id])
        for field in b.fields
            if startswith(field, "derivation.")
                name = chopprefix(field, "derivation.")
                record["derivation"] = Dict{String,Any}(string(k) => v for (k, v) in record["derivation"] if k != name)
            else
                record[field] = value(field, record[field])
                references = get(record, "time_series", nothing)
                references isa AbstractDict && haskey(references, field) || continue
                kept = Dict{String,Any}(string(k) => v for (k, v) in references if k != field)
                isempty(kept) ? delete!(record, "time_series") : (record["time_series"] = kept)
            end
        end
    end
    return view
end

_unknown_line_number(field, v) = field in _BUILDER_CHECKED_NUMBERS ? v :
    field == "i_max" && v isa AbstractVector ? Float64[_is_limit_entry(x) ? x : NaN for x in v] : NaN

# What the schema accepts in place of each unreadable number, so that the validator,
# which stops at its first issue, goes on to the rest of the case.
_schema_stand_in(field, _) = field in ("i_max", "s_max") ? Float64[] : 0.0

# Whether a line or linecode has an `i_max` or `s_max` that cannot be read, in a case or its view.
_has_unreadable_rating(net) = any(("line", "linecode")) do kind
    any(r -> r isa AbstractDict && any(f -> haskey(r, f) && !_is_readable_limit(f, r[f]), ("i_max", "s_max")),
        values(get(net, kind, Dict())))
end

# Whether the data of a line leave its shunt admittance open: an entry that cannot be
# read, or given entries with a length or series impedance that cannot be read, without
# which no builder stamps them. This is for the view: a record that still holds a value
# of another type is left to the reader, which takes it as no admittance.
function _has_unknown_shunt(line::AbstractDict, linecodes)
    inline = _line_has_inline_z(line)
    source = inline ? line : get(linecodes, get(line, "linecode", nothing), nothing)
    source isa AbstractDict || return false
    haskey(line, "length") && !(line["length"] isa Real) && return false
    all(((k, v),) -> v isa Real || !_is_line_matrix_key(string(k)), source) || return false
    shunts = filter(!isnothing, [_pattern_keys_to_matrix(source, p) for p in _PI_SHUNT_PREFIXES])
    all(_all_finite, shunts) || return true
    any(M -> any(!iszero, M), shunts) || return false
    return !inline && !isfinite(_line_length_m(line)) ||
        !all(p -> _all_finite(_pattern_keys_to_matrix(source, p)), ("R_series_", "X_series_"))
end

# Whether every entry of a matrix is known. An absent matrix has no unknown entry.
_all_finite(M) = M === nothing || all(isfinite, M)
