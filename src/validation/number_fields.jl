# validation/number_fields.jl
#
# The fields that hold numbers, and which values in them cannot be read: `null`, a
# string, a Boolean (also where 0 or 1 would be meant) or an object. The fields are
# those of the bundled schema, with the package's own in `_EXTENSION_NUMBERS`.
# `schema_check` reports each record that has such a value (`E.SCHEMA.TYPE`); the
# analysis passes read a view of the case in which the value is unknown
# (`_with_readable_numbers`), never 0 or a default; and every OPF and power-flow build
# throws an `ArgumentError` that carries the code.
#
# A number of a line or linecode must be finite too, except that an infinite limit is
# "no limit". Elsewhere NaN and infinities are left to the checks of each field.

const _UNREADABLE_NUMBER_CODE = "E.SCHEMA.TYPE"
const _UNREADABLE_MAX_ENTRIES = 10       # fields listed in the evidence of one record
const _LINE_MATRIX_KEY = r"^(R_series|X_series|G_from|G_to|B_from|B_to)_\d+_\d+$"

# ── Which fields ─────────────────────────────────────────────────────────────

# The kind of a field: `:number`, `:numbers` (an array), `:limits` (an array in which
# null means no limit), `:either` (a number or an array), `:factors` (an array of numbers
# or Booleans: a profile), or an object or list of objects that holds such fields. The
# one kind without numbers is `:names`, for the terminals of a bus, which every pass reads.
struct _NumberFields
    named::Dict{String,Union{Symbol,_NumberFields}}
    patterns::Vector{Pair{Regex,Symbol}}
    every::Union{Symbol,_NumberFields,Nothing}    # any other key, or each item of a list
end

# The fields of two alternatives together.
_merged_kind(a, b) = b === nothing ? a : b
_merged_kind(a::_NumberFields, b::_NumberFields) = _NumberFields(mergewith(_merged_kind, a.named, b.named),
    unique(first, [a.patterns; b.patterns]), _merged_kind(a.every, b.every))

# The alternatives of a schema node, with references resolved.
function _schema_alternatives!(out, node, root)
    while haskey(node, "\$ref")
        node = foldl(getindex, split(chopprefix(node["\$ref"], "#/"), '/'); init=root)
    end
    push!(out, node)
    for key in ("allOf", "anyOf", "oneOf"), other in get(node, key, ())
        _schema_alternatives!(out, other, root)
    end
    return out
end

_schema_types(node) = (t = get(node, "type", ()); t isa AbstractString ? (t,) : t)

# The numeric kind of a schema node, or `nothing` when it holds no numbers.
function _number_kind(node, root)
    nodes = _schema_alternatives!([], node, root)
    has(ns, types) = any(n -> any(in(types), _schema_types(n)), ns)
    scalar = has(nodes, ("number", "integer"))
    named = Dict{String,Union{Symbol,_NumberFields}}()
    patterns = Pair{Regex,Symbol}[]
    every = nothing
    array = nothing
    for n in nodes
        for (key, child) in get(n, "properties", ())
            kind = _number_kind(child, root)
            kind === nothing || (named[key] = _merged_kind(get(named, key, nothing), kind))
        end
        for (key, child) in get(n, "patternProperties", ())
            kind = _number_kind(child, root)
            kind isa Symbol && push!(patterns, Regex(key) => kind)
        end
        other = get(n, "additionalProperties", nothing)
        other isa AbstractDict && (every = _merged_kind(every, _number_kind(other, root)))
        items = get(n, "items", nothing)
        items isa AbstractDict || continue
        kind = _number_kind(items, root)
        if kind === :number
            array = has(_schema_alternatives!([], items, root), ("null",)) ? :limits : :numbers
        elseif kind isa _NumberFields
            every = _merged_kind(every, kind)
        end
    end
    isempty(named) && isempty(patterns) && every === nothing || return _NumberFields(named, patterns, every)
    return array === nothing ? (scalar ? :number : nothing) : scalar ? :either : array
end

# Fields that the package reads and the schema does not declare.
const _EXTENSION_NUMBERS = (
    "bus" => ("terminal_names" => :names, "va_diff_min" => :either, "va_diff_max" => :either, "va_nom" => :numbers,
              "lvur_max" => :number, "pvur_max" => :number),
    "line" => ("va_diff_min" => :number, "va_diff_max" => :number),
    "switch" => ("s_max" => :limits,),
    "voltage_source" => ("cost" => :numbers, "p_min" => :numbers, "p_max" => :numbers,
                         "q_min" => :numbers, "q_max" => :numbers),
)

function _declared_numbers()
    path = joinpath(@__DIR__, "schemas", "draft_bmopf_schema.json")
    root = JSON3.read(read(path, String), Dict{String,Any})
    tables = Dict{String,_NumberFields}()
    for (table, node) in root["properties"]
        # A profile has its own rule, which depends on the fields that use it.
        table == "time_series" && continue
        kind = _number_kind(node, root)
        kind isa _NumberFields && (tables[table] = kind)
    end
    for (table, fields) in _EXTENSION_NUMBERS, (field, kind) in fields
        get!(tables[table].every.named, field, kind)
    end
    return tables
end
include_dependency(joinpath("schemas", "draft_bmopf_schema.json"))
const _NUMBER_FIELDS = _declared_numbers()

function _field_kind(fields::_NumberFields, key)
    kind = get(fields.named, key, nothing)
    kind === nothing || return kind
    for (pattern, k) in fields.patterns
        occursin(pattern, key) && return k
    end
    return fields.every
end

# ── Which values ─────────────────────────────────────────────────────────────

# Infinite and NaN values are numbers here; `_is_number` takes finite ones only.
_is_json_number(x) = x isa Real && !(x isa Bool)
_must_be_finite(table) = table == "line" || table == "linecode"

_is_readable_entry(kind, x, strict) = _is_json_number(x) ? !(strict && isnan(x)) :
    kind === :limits && x === nothing || kind === :factors && x isa Bool
# One number for a whole array is left to the readers, some of which take it.
function _is_readable_value(kind::Symbol, v, strict)
    kind === :names && return v isa AbstractVector && all(x -> x isa Union{AbstractString,Symbol,Integer}, v)
    kind === :number && return strict ? _is_number(v) : _is_json_number(v)
    return v isa AbstractVector ? all(x -> _is_readable_entry(kind, x, strict), v) :
        _is_json_number(v) && !(strict && isnan(v))
end
_is_readable_rating(field, v) = _is_readable_value(field == "s_max" ? :limits : :numbers, v, true)

# The place of a field in its record: keys, and the positions of a list. It is named
# with dots: `derivation.frequency`, `windings.2.v_nom`.
const _FieldPlace = Vector{Union{String,Int}}
_field_name(place) = join(place, ".")
_at(record, place) = foldl(getindex, place; init=record)

const _UnreadableField = @NamedTuple{name::String, place::_FieldPlace, kind::Symbol}

function _collect_unreadable!(found, fields::_NumberFields, record::AbstractDict, strict, place)
    for (k, v) in record
        v isa Float64 && (!strict || isfinite(v)) && continue
        key = string(k)
        startswith(key, "_") && continue
        kind = _field_kind(fields, key)
        kind === nothing && continue
        _collect_unreadable_value!(found, kind, v, strict, place, key)
    end
    return found
end
function _collect_unreadable_value!(found, kind::Symbol, v, strict, place, key)
    _is_readable_value(kind, v, strict) && return
    full = push!(copy(place), key)
    push!(found, (; name=_field_name(full), place=full, kind))
    return
end
function _collect_unreadable_value!(found, fields::_NumberFields, v, strict, place, key)
    if v isa AbstractDict
        _collect_unreadable!(found, fields, v, strict, push!(copy(place), key))
    elseif v isa AbstractVector && fields.every isa _NumberFields
        for (i, item) in enumerate(v)
            item isa AbstractDict || continue
            _collect_unreadable!(found, fields.every, item, strict, push!(copy(place), key, i))
        end
    end
    return
end

# The unreadable fields of one record of `table`, sorted by name.
function _unreadable_numbers(table, record::AbstractDict, fields=_NUMBER_FIELDS[table].every)
    found = _UnreadableField[]
    _collect_unreadable!(found, fields, record, _must_be_finite(table), _FieldPlace())
    # A null for a whole voltage limit array has a report of its own (`_null_limit_arrays`).
    table == "bus" && filter!(f -> !(record[f.place[1]] === nothing && haskey(_NO_LIMIT_VALUE, f.name)), found)
    return isempty(found) ? found : sort!(found; by=f -> f.name)
end

# A record with unreadable numbers. `where_` is its place in the case: `[table, id]`,
# `["transformer", subtype, id]` or, for the one record of `meta`, `["meta"]`.
const _UnreadableRecord = @NamedTuple{table::String, where_::Vector{String}, fields::Vector{_UnreadableField}}

_record_id(b) = length(b.where_) == 1 ? nothing : last(b.where_)
_records(net, table) = (r = get(net, table, nothing); r isa AbstractDict ? r : Dict{String,Any}())

"""
    _unreadable_numbers_of(net) -> Vector

Every record of `net` with numbers that cannot be read, sorted by place.
"""
function _unreadable_numbers_of(net::AbstractDict)
    found = _UnreadableRecord[]
    add!(table, where_, record, fields) = record isa AbstractDict &&
        (bad = _unreadable_numbers(table, record, fields); isempty(bad) || push!(found, (; table, where_, fields=bad)))
    for (table, fields) in _NUMBER_FIELDS
        if table == "transformer"
            for (subtype, records) in _records(net, table)
                kinds = get(fields.named, subtype, nothing)
                kinds isa _NumberFields && records isa AbstractDict || continue
                foreach(((id, r),) -> add!(table, [table, string(subtype), string(id)], r, kinds.every), records)
            end
        elseif fields.every isa _NumberFields
            foreach(((id, r),) -> add!(table, [table, string(id)], r, fields.every), _records(net, table))
        else
            add!(table, [table], get(net, table, nothing), fields)
        end
    end
    _add_unreadable_profiles!(found, net)
    return sort!(found; by=b -> b.where_)
end

# For each profile that a component uses, whether it scales a number, a Boolean or both.
function _profile_uses(net)
    uses = Dict{String,NamedTuple{(:number, :boolean),Tuple{Bool,Bool}}}()
    note!(record, switches) = record isa AbstractDict && for (field, id) in _records(record, "time_series")
        old = get(uses, string(id), (number=false, boolean=false))
        boolean = string(field) in switches
        uses[string(id)] = (number=old.number || !boolean, boolean=old.boolean || boolean)
    end
    booleans = Dict(_BOOLEAN_FIELDS)
    for table in TS_COMPONENT_COLLECTIONS, (_, record) in _records(net, table)
        note!(record, get(booleans, table, ()))
    end
    for (_, records) in _records(net, "transformer")
        records isa AbstractDict && foreach(r -> note!(r, ()), values(records))
    end
    return uses
end

# The profiles with entries that are not numbers. The entries of a profile that only
# Boolean fields use are checked by `_non_boolean_values`. A Boolean is taken in a
# profile that a Boolean field uses too, or that nothing uses.
function _add_unreadable_profiles!(found, net)
    profiles = _records(net, "time_series")
    isempty(profiles) && return found
    uses = _profile_uses(net)
    for (id, profile) in profiles
        profile isa AbstractDict || continue
        use = get(uses, string(id), (number=false, boolean=false))
        bad = _UnreadableField[]
        for field in ("time", "values")
            haskey(profile, field) || continue
            field == "values" && use.boolean && !use.number && continue
            v = profile[field]
            kind = field == "values" && (use.boolean || !use.number) ? :factors : :numbers
            v isa AbstractVector && all(x -> _is_readable_entry(kind, x, false), v) ||
                push!(bad, (; name=field, place=_FieldPlace([field]), kind))
        end
        isempty(bad) || push!(found, (; table="time_series", where_=["time_series", string(id)], fields=bad))
    end
    return found
end

# ── The report ───────────────────────────────────────────────────────────────

_expected_number(f, v) = f.kind === :number && v isa AbstractVector ? "one number (a list is not accepted)" : get(Dict(:number => "a finite number", :either => "a number or an array of numbers",
    :names => "an array of names"), f.kind, "an array of numbers")

const _BUILDER_CHECKED_NUMBERS = ("s_max", "va_diff_min", "va_diff_max")
# Fields of other tables whose builder refuses an unreadable value itself, with a message
# of its own. A power flow does not read `s_max`, so there it is no reason to refuse.
const _BUILDER_CHECKED_FIELDS = ("s_max", "x_sc", "tap", "tap_ratio", "v_nom_from", "v_nom_to")
_is_builder_checked(table, f) = first(f.place) in _BUILDER_CHECKED_FIELDS ||
    table == "transformer" && first(f.place) == "windings" && last(f.place) == "v_nom"
# The tables whose numbers no model is built from.
const _DESCRIPTIVE_TABLES = ("meta", "wire_data", "line_geometry", "time_series")

# The fields that the power flow and the OPF refuse. They do not read `derivation`, nor
# the descriptive `length` of a line with matrices of its own. The builders check
# `s_max` of a line (`_s_max_shape_issue`), its angle window (`_angle_window`) and a
# limit that is NaN themselves. The entry of a profile is refused by the snapshot.
function _refused_numbers(table, record, fields)
    table in _DESCRIPTIVE_TABLES && return _UnreadableField[]
    _must_be_finite(table) || return filter(f -> !_is_builder_checked(table, f), fields)
    return filter(fields) do f
        first(f.place) == "derivation" || f.name in _BUILDER_CHECKED_NUMBERS ? false :
        f.name == "length" ? !_line_has_inline_z(record) :
        f.name == "i_max" ? !_is_nan_limit(record[f.name]) : true
    end
end
_is_nan_limit(v) = v isa AbstractVector ? all(_is_json_number, v) : _is_json_number(v)

function _record_name(b)
    id = _record_id(b)
    b.table == "time_series" && return "Profile '$id'"
    id === nothing && return "The `$(b.table)` of the case"
    name = b.table == "ibr" ? "IBR" : replace(uppercasefirst(b.table), "_" => " ")
    return "$name '$id'"
end

# One `E.SCHEMA.TYPE` per record, without a schema too.
function _check_numbers!(findings::Vector{Finding}, net, unreadable)
    for b in unreadable
        record = _at(net, b.where_)
        f = first(b.fields); value = _at(record, f.place)
        others = length(b.fields) - 1
        refused = _refused_numbers(b.table, record, b.fields)
        path = join("[$k]" for k in Iterators.flatten((b.where_, f.place)))
        optional = f.name in ("i_max", "va_diff_min", "va_diff_max")
        message = "$(_record_name(b)) has `$(f.name)` = $(repr(value)), which is not " *
            "$(_expected_number(f, value))" *
            (others == 0 ? "" : ", and $others more such field(s)") * ". " *
            (b.table == "time_series" ? "The power flow and OPF refuse a period without a number. " :
             isempty(refused) ? "" : "The power flow and OPF refuse the case. ") *
            "The checks that need the value skip it. Supply " *
            (f.kind === :names ? "the names" : "the number") * (optional ? ", or leave the field out for no limit." : ".")
        detail = Dict{String,Any}("reason" => "type", "path" => path,
            "schema_value" => f.kind === :number ? "number" : "array",
            "field" => f.name, "value" => value, "n_entries" => length(b.fields),
            "entries" => [Dict{String,Any}("field" => g.name, "value" => _at(record, g.place))
                          for g in first(b.fields, _UNREADABLE_MAX_ENTRIES)])
        b.table == "transformer" && (detail["subtype"] = b.where_[2])
        push!(findings, Finding(ERROR, _UNREADABLE_NUMBER_CODE, :schema, Symbol(b.table), _record_id(b),
                                message, detail))
    end
    return findings
end

# Throws for the first record whose numbers the model cannot be built from.
function _refuse_unreadable_numbers(net::AbstractDict)
    for b in _unreadable_numbers_of(net)
        record = _at(net, b.where_)
        refused = _refused_numbers(b.table, record, b.fields)
        isempty(refused) && continue
        f = first(refused)
        value = _at(record, f.place)
        throw(ArgumentError("$(_record_name(b)): `$(f.name)` must be $(_expected_number(f, value)), " *
            "not $(repr(value)) ($_UNREADABLE_NUMBER_CODE)"))
    end
    return nothing
end

# Throws when period `t_index` of a profile that a component uses holds no number.
function _refuse_unreadable_profiles(net::AbstractDict, t_index::Integer)
    used = _profile_uses(net)
    for b in _add_unreadable_profiles!(_UnreadableRecord[], net), f in b.fields
        f.name == "values" && haskey(used, _record_id(b)) || continue
        values = _at(net, b.where_)["values"]
        if values isa AbstractVector
            checkbounds(Bool, values, t_index) && !_is_readable_entry(f.kind, values[t_index], false) || continue
        end
        given = values isa AbstractVector ? "$(repr(values[t_index])) in period $t_index" : repr(values)
        throw(ArgumentError("$(_record_name(b)): `values` must be an array of numbers, not $given " *
            "($_UNREADABLE_NUMBER_CODE)"))
    end
    return nothing
end

# ── The view ─────────────────────────────────────────────────────────────────

"""
    _with_readable_numbers(net) -> Dict{String,Any}

Return `net` with its unreadable numbers made unknown, for the analysis passes. Each
becomes `NaN`, in an array entry by entry, so the field still counts as given and no
comparison with it holds. A number of a linecode's `derivation` is left out. A line's
angle window, and its `s_max` when that is no array, stay, since their readers take what
is given. So do the names of a bus (`_with_listed_names`).
A time series that scales such a field is dropped with it. Returns `net` itself when
all numbers can be read; otherwise it copies only what it changes. A pass that
computes with a matrix checks `_all_finite` first.
"""
function _with_readable_numbers(net::Dict{String,Any})
    _memoized(:readable_numbers, net) do
        _mask_numbers(net, _unreadable_numbers_of(net))
    end
end

# `view` with the numbers of `source` that cannot be read as they were given, for the
# checks that report such a value by its shape. `view` is `source` or a view of it. Lines
# and linecodes are left as they are in `view`.
function _with_given_numbers(view::Dict{String,Any}, source)
    found = filter!(b -> !_must_be_finite(b.table) && b.table != "time_series", _unreadable_numbers_of(source))
    isempty(found) && return view
    out = copy(view)
    owned = Set{Vector{String}}()
    for b in found
        container = out
        for depth in eachindex(b.where_)
            here = b.where_[1:depth]
            container = here in owned ? container[here[end]] : (push!(owned, here); _own!(container, here[end]))
        end
        given = _at(source, b.where_)
        foreach(key -> container[key] = given[key], unique(first(f.place) for f in b.fields))
    end
    return _null_to_no_limit(out)
end

_own_dict(d) = Dict{String,Any}(string(k) => v for (k, v) in d)
# The container at `key` of `parent`, replaced by a copy.
_own!(parent, key) = (x = parent[key]; parent[key] = x isa AbstractDict ? _own_dict(x) : collect(Any, x))

# `periods` is how long a profile must be at least when its whole array cannot be read.
function _mask_numbers(net, unreadable; value=_unknown_number, periods=1)
    isempty(unreadable) && return net
    view = copy(net)
    owned = Set{Vector{String}}()
    for b in unreadable
        # A snapshot has no profiles any more.
        b.table == "time_series" && !haskey(net, "time_series") && continue
        container = view
        for depth in eachindex(b.where_)
            here = b.where_[1:depth]
            container = here in owned ? container[here[end]] : (push!(owned, here); _own!(container, here[end]))
        end
        _mask_record!(container, b, value)
        if b.table == "time_series" && container["values"] isa Vector{Float64}
            resize!(container["values"], periods) .= NaN
        end
    end
    return view
end

function _mask_record!(record, b, value)
    source = copy(record)
    inner = Dict{_FieldPlace,Any}()
    for f in b.fields
        holder = record
        for depth in 1:length(f.place)-1
            holder = get!(() -> _own!(holder, f.place[depth]), inner, f.place[1:depth])
        end
        key = last(f.place)
        # A view that is masked again has lost what the first mask left out.
        holder isa AbstractDict && !haskey(holder, key) && continue
        new = value(b.table, f, _at(source, f.place))
        new === missing ? delete!(holder, key) : (holder[key] = new)
        references = get(record, "time_series", nothing)
        references isa AbstractDict && haskey(references, f.name) || continue
        kept = filter!(((k, _),) -> k != f.name, _own_dict(references))
        isempty(kept) ? delete!(record, "time_series") : (record["time_series"] = kept)
    end
    return record
end

function _unknown_number(table, f, v)
    if _must_be_finite(table)
        first(f.place) == "derivation" && return missing
        v isa AbstractVector && f.kind !== :number &&
            return Any[_is_readable_entry(f.kind, x, true) ? x : NaN for x in v]
        return f.name in _BUILDER_CHECKED_NUMBERS ? v : NaN
    end
    f.kind === :names && return v
    f.kind === :number && return NaN
    v isa AbstractVector && return Any[_is_readable_entry(f.kind, x, false) ? x : NaN for x in v]
    # A single number, which is not the size that a check of the array expects either.
    return table == "time_series" ? Float64[] : NaN
end

# `net` with an empty list for the terminal names of a bus that cannot be read. The
# integrity and convention checks read the names as given, and leave such a bus open.
function _with_listed_names(net, unreadable)
    buses = [last(b.where_) for b in unreadable if b.table == "bus" && any(f -> f.kind === :names, b.fields)]
    isempty(buses) && return net
    view = copy(net)
    view["bus"] = copy(net["bus"])
    foreach(id -> view["bus"][id] = merge(view["bus"][id], Dict{String,Any}("terminal_names" => String[])), buses)
    return view
end

# What the schema accepts in place of each unreadable number, so that the validator,
# which stops at its first issue, goes on to the rest of the case.
function _schema_stand_in(table, f, v)
    f.kind === :number && return 1
    f.kind === :names && return ["1"]
    v isa AbstractVector && return Any[_is_json_number(x) ? x : 1 for x in v]
    return fill(1.0, f.name == "tap_ratio" ? 2 : 1)     # its two regulators
end

# Whether a line or linecode has an `i_max` or `s_max` that cannot be read, in a case or its view.
_has_unreadable_rating(net) = any(("line", "linecode")) do kind
    any(r -> r isa AbstractDict && any(f -> haskey(r, f) && !_is_readable_rating(f, r[f]), ("i_max", "s_max")),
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
    all(((k, v),) -> v isa Real || !occursin(_LINE_MATRIX_KEY, string(k)), source) || return false
    shunts = filter(!isnothing, [_pattern_keys_to_matrix(source, p) for p in _PI_SHUNT_PREFIXES])
    all(_all_finite, shunts) || return true
    any(M -> any(!iszero, M), shunts) || return false
    return !inline && !isfinite(_line_length_m(line)) ||
        !all(p -> _all_finite(_pattern_keys_to_matrix(source, p)), ("R_series_", "X_series_"))
end

# Whether every entry of a matrix is known. An absent matrix has no unknown entry.
_all_finite(M) = M === nothing || all(isfinite, M)
