# network_tables/from_dict.jl
#
# `Dict -> NetworkTables`, the only place where a case is normalized, checked for
# shape and numbered. `_read_column` has one method per column type.

# What the readers need besides the records: the row of each named element, the
# nodes of each bus, and the side table for what no column holds.
struct _TableContext
    rows::Dict{Symbol,Dict{String,Int32}}
    nodes::Dict{Symbol,Tuple{Vector{Int32},Coded{String}}}
    extras::Dict{Tuple{Symbol,Int32},Dict{String,Any}}
    # Fields to treat as absent, whatever they hold: a name for every kind of element,
    # or `(kind, name)` for one.
    unread::Set{Union{String,Tuple{Symbol,String}}}
end
_TableContext(unread=()) =
    _TableContext(Dict(), Dict(), Dict(), Set{Union{String,Tuple{Symbol,String}}}(unread))
_is_unread(ctx::_TableContext, kind, key) = key in ctx.unread || (kind, key) in ctx.unread

struct _Absent end
const _ABSENT = _Absent()

_refuse(kind, id, problem) = throw(ArgumentError(
    "NetworkTables: $kind $(repr(id)): $problem."))
_refuse(kind, id, key, expected, value) =
    _refuse(kind, id, "`$key` must be $expected, got $(repr(value))")

_extra!(ctx::_TableContext, kind, i, key, value) =
    (get!(() -> Dict{String,Any}(), ctx.extras, (kind, _row(i)))[key] = value; nothing)

# A JSON object as the one type that the readers compile for. A case built in
# memory may use narrower dictionaries. `nothing` when `x` is not an object.
_as_object(x::Dict{String,Any}) = x
_as_object(x::AbstractDict) =
    all(k -> k isa AbstractString, keys(x)) ? Dict{String,Any}(x) : nothing
_as_object(x) = nothing

_is_given_number(x) = x isa Real && !(x isa Bool) && !isnan(x)

# References that may be absent. An element without its bus has no place in the
# network and is refused.
_optional_reference(kind, key) =
    key in ("linecode", "control_profile") || (kind === :ibr && key == "dc_bus")

# ── One method per column type ─────────────────────────────────────────────

function _read_column(::Type{Vector{Float64}}, kind, ids, records, key, ctx)
    out = fill(NaN, length(records))
    for (i, record) in enumerate(records)
        value = get(record, key, _ABSENT)
        value === _ABSENT && continue
        _is_given_number(value) || _refuse(kind, ids[i], key, "a number", value)
        out[i] = value
    end
    return out
end

function _read_column(::Type{Vector{Int8}}, kind, ids, records, key, ctx)
    out = zeros(Int8, length(records))
    for (i, record) in enumerate(records)
        value = get(record, key, _ABSENT)
        value === _ABSENT && continue
        value isa Integer && !(value isa Bool) && abs(value) <= typemax(Int8) ||
            _refuse(kind, ids[i], key, "a small integer", value)
        out[i] = value
        value == 0 && _extra!(ctx, kind, i, key, value)     # given, unlike an absent one
    end
    return out
end

function _read_column(::Type{Ragged{Float64}}, kind, ids, records, key, ctx)
    out = Ragged{Float64}()
    for (i, record) in enumerate(records)
        value = get(record, key, _ABSENT)
        if value isa AbstractVector
            for x in value
                _is_given_number(x) || _refuse(kind, ids[i], key, "a list of numbers", value)
                push!(out.val, x)
            end
            isempty(value) && _extra!(ctx, kind, i, key, Any[])
        elseif value !== _ABSENT
            # The package reads one number as a list of one entry. The side table
            # remembers that the case has a number.
            _is_given_number(value) || _refuse(kind, ids[i], key, "a list of numbers", value)
            push!(out.val, value)
            _extra!(ctx, kind, i, key, value)
        end
        _close_row!(out)
    end
    return out
end

_convert_code(::Type{String}, x) = x isa AbstractString ? String(x) : nothing
_convert_code(::Type{Bool}, x) = x isa Bool ? x : nothing

function _read_column(::Type{Coded{T}}, kind, ids, records, key, ctx) where {T}
    out = _Coder{T}()
    for (i, record) in enumerate(records)
        value = get(record, key, _ABSENT)
        code = value === _ABSENT ? nothing : _convert_code(T, value)
        value === _ABSENT || code !== nothing ||
            _refuse(kind, ids[i], key, T === Bool ? "true or false" : "a string", value)
        push!(out, code)
    end
    return out.column
end

function _read_column(::Type{Rows{K}}, kind, ids, records, key, ctx) where {K}
    row_of = ctx.rows[K]
    out = zeros(Int32, length(records))
    for (i, record) in enumerate(records)
        value = get(record, key, _ABSENT)
        value === _ABSENT && _optional_reference(kind, key) && continue
        value === _ABSENT && _refuse(kind, ids[i], "`$key` is missing")
        row = value isa AbstractString ? get(row_of, value, Int32(0)) : Int32(0)
        row == 0 && _refuse(kind, ids[i], "`$key` names an unknown element, $(repr(value))")
        out[i] = row
    end
    return Rows{K}(out)
end

# The bus that a terminal map refers to: `terminal_map_from` belongs to
# `bus_from`, or to `dc_bus_from` when the nodes are DC nodes.
_bus_field(::Val{:node}, key) = replace(key, "terminal_map" => "bus")
_bus_field(::Val{:dc_node}, key) = "dc_" * replace(key, "dc_" => "", "terminal_map" => "bus")

function _node_row(ctx, K, kind, id, bus_row, terminal, key)
    ptr, labels = ctx.nodes[K]
    label = terminal isa Integer ? string(terminal) : terminal
    n = _find_node(labels, _range(ptr, bus_row), label)
    n == 0 && _refuse(kind, id, "`$key` names terminal $(repr(terminal)), which its bus does not have")
    return n
end

# The node with this label among the nodes of a bus, or 0.
function _find_node(labels, nodes, terminal)
    for n in nodes
        labels[n] == terminal && return n
    end
    return Int32(0)
end

function _read_column(::Type{NodeLists{K}}, kind, ids, records, key, ctx) where {K}
    bus_key = _bus_field(Val(K), key)
    row_of = ctx.rows[K === :node ? :bus : :dc_bus]
    out = Ragged{Int32}()
    for (i, record) in enumerate(records)
        terminals = get(record, key, _ABSENT)
        if terminals isa AbstractVector
            # A wrong or missing bus is reported when its own column is read.
            bus_row = isempty(terminals) ? Int32(0) : get(row_of, get(record, bus_key, ""), Int32(0))
            isempty(terminals) || bus_row != 0 ||
                _refuse(kind, ids[i], "`$key` needs a valid `$bus_key`")
            for terminal in terminals
                push!(out.val, _node_row(ctx, K, kind, ids[i], bus_row, terminal, key))
            end
            isempty(terminals) && _extra!(ctx, kind, i, key, Any[])
        elseif terminals !== _ABSENT
            _refuse(kind, ids[i], key, "a list of terminals", terminals)
        end
        _close_row!(out)
    end
    return NodeLists{K}(out)
end

function _read_column(::Type{Matrices}, kind, ids, records, key, ctx)
    out = Ragged{Float64}()
    prefix = key * "_"
    for (i, record) in enumerate(records)
        for (k, value) in record
            row, column, canonical = _matrix_key_indices(k, prefix)
            row == column == 0 && continue
            canonical && row > 0 && column > 0 || _refuse(kind, ids[i], "`$k` is not a matrix entry")
            _is_given_number(value) || _refuse(kind, ids[i], k, "a number", value)
        end
        matrix = _pattern_keys_to_matrix(record, prefix)
        matrix === nothing || append!(out.val, matrix)
        _close_row!(out)
    end
    return Matrices(out)
end

# A nested object, such as `volt_var` of a control profile.
function _read_column(::Type{T}, kind, ids, records, key, ctx) where {T<:ElementTable}
    declared = Bool[haskey(record, key) for record in records]
    nested = Dict{String,Any}[]
    for (i, record) in enumerate(records)
        value = get(() -> Dict{String,Any}(), record, key)
        object = _as_object(value)
        object === nothing && _refuse(kind, ids[i], key, "an object", value)
        push!(nested, object)
    end
    # Its unknown fields belong to the enclosing element, under `key`.
    inner = _TableContext(ctx.rows, ctx.nodes, Dict(), ctx.unread)
    table = _read_table(T, kind, ids, nested, inner; declared)
    for ((_, i), fields) in inner.extras
        _extra!(ctx, kind, i, key, fields)
    end
    return table
end

# ── One table ──────────────────────────────────────────────────────────────

# `given` supplies columns that are not a field of the record. `consumed` names
# record fields that the caller has stored elsewhere. `labels` name the elements in
# error messages where the ids do not.
function _read_table(::Type{T}, kind::Symbol, ids, records, ctx;
                     labels=ids, consumed=(), given...) where {T<:ElementTable}
    no_fields = isempty(ctx.unread) ? records : fill(Dict{String,Any}(), length(records))
    columns = map(fieldnames(T)) do name
        name === :id ? ids : haskey(given, name) ? given[name] :
            _read_column(fieldtype(T, name), kind, labels,
                         _is_unread(ctx, kind, String(name)) ? no_fields : records, String(name), ctx)
    end
    known = Set{String}(consumed)
    prefixes = String[]
    for name in fieldnames(T)
        (name === :id || haskey(given, name)) && continue
        fieldtype(T, name) === Matrices ? push!(prefixes, "$(name)_") : push!(known, String(name))
    end
    _keep_unknown!(ctx, kind, records, known, prefixes)
    return T(columns...)
end

_is_matrix_key(key, prefixes) =
    any(prefix -> _matrix_key_indices(key, prefix)[1] > 0, prefixes)

function _keep_unknown!(ctx, kind, records, known::Set{String}, prefixes::Vector{String})
    for (i, record) in enumerate(records), (key, value) in record
        key in known || _is_matrix_key(key, prefixes) || _extra!(ctx, kind, i, key, value)
    end
end

# Ids in sorted order with their records.
function _sorted_records(elements, name)
    collection = _as_object(elements)
    collection === nothing && throw(ArgumentError(
        "NetworkTables: `$name` must be an object of elements by id."))
    ids = sort!(collect(String, keys(collection)))
    records = Vector{Dict{String,Any}}(undef, length(ids))
    for (i, id) in enumerate(ids)
        record = _as_object(collection[id])
        record === nothing && _refuse(name, id, "is not an object")
        records[i] = record
    end
    return ids, records
end

_row_numbers(ids) = Dict{String,Int32}(id => _row(i) for (i, id) in enumerate(ids))

# ── Tables with rows of their own shape ────────────────────────────────────

# Terminal names as strings, or `nothing` for anything but a list of names. Only a
# case that was not normalized has integers here.
_terminal_labels(x) = nothing
_terminal_labels(x::AbstractVector{String}) = x
_terminal_labels(x::AbstractVector) =
    all(t -> t isa Union{AbstractString,Integer}, x) ? String[string(t) for t in x] : nothing

# Number the terminals of AC or DC buses. `describe!(record, id, names)` is called
# once per bus for the columns that differ between the two.
function _read_nodes!(describe!, ctx, kind, node_kind, ids, records)
    ptr = Int32[1]
    bus = Int32[]
    terminal = _Coder{String}()
    grounded = Bool[]
    for (i, record) in enumerate(records)
        names = _terminal_labels(get(record, "terminal_names", nothing))
        names !== nothing && allunique(names) || _refuse(kind, ids[i],
            "terminal_names", "a list of different names", get(record, "terminal_names", nothing))
        grounds = _terminal_labels(get(() -> String[], record, "perfectly_grounded_terminals"))
        grounds !== nothing && issubset(grounds, names) || _refuse(kind, ids[i],
            "perfectly_grounded_terminals", "a list of terminals of the bus",
            record["perfectly_grounded_terminals"])
        for name in names
            push!(bus, i)
            push!(terminal, name)
            push!(grounded, name in grounds)
        end
        push!(ptr, _row(length(bus) + 1))
        describe!(record, ids[i], names)
    end
    ctx.rows[kind] = _row_numbers(ids)
    ctx.nodes[node_kind] = (ptr, terminal.column)
    return ptr, Rows{kind}(bus), terminal.column, grounded
end

const _NODE_FIELDS = ("terminal_names", "perfectly_grounded_terminals")

function _read_buses(ctx, ids, records, roles::TerminalRoles)
    role = NodeRole[]
    ptr, bus, terminal, grounded = _read_nodes!(ctx, :bus, :node, ids, records) do record, id, names
        neutral = _neutral_terminal(record)
        neutral === nothing || neutral in names || _is_unread(ctx, :bus, "neutral_terminal") ||
            _refuse(:bus, id, "`neutral_terminal` names $(repr(neutral)), which the bus does not have")
        append!(role, (t == neutral ? NEUTRAL : t in roles.earth ? EARTH : PHASE for t in names))
    end
    table = _read_table(BusTable, :bus, ids, records, ctx; node_ptr=ptr,
                        consumed=(_NODE_FIELDS..., "neutral_terminal"))
    return table, NodeTable(bus, terminal, role, grounded)
end

function _read_dc_buses(ctx, ids, records)
    pole = _Coder{String}()
    ptr, bus, terminal, grounded = _read_nodes!(ctx, :dc_bus, :dc_node, ids, records) do record, id, names
        poles = get(() -> Dict{String,Any}(), record, "pole")
        poles isa AbstractDict && issubset(keys(poles), names) &&
            all(p -> p isa AbstractString, values(poles)) ||
            _refuse(:dc_bus, id, "pole", "an object of terminals of the bus", poles)
        foreach(t -> push!(pole, get(poles, t, nothing)), names)
    end
    table = _read_table(DCBusTable, :dc_bus, ids, records, ctx; node_ptr=ptr,
                        consumed=(_NODE_FIELDS..., "pole"))
    return table, DCNodeTable(bus, terminal, pole.column, grounded)
end

const _IMPEDANCE_PREFIXES =
    ["$(f)_" for f in fieldnames(ImpedanceTable) if fieldtype(ImpedanceTable, f) === Matrices]

# Line codes and the matrices written on lines share one table. A line may also
# have ratings, which stay on the line. Matrix entries of a line that do not replace its
# line code (`_line_has_inline_z`) are unknown fields.
function _read_impedances(ctx, codes, code_records, line_ids, line_records)
    inline = zeros(Int32, length(line_ids))
    ids, labels, records = copy(codes), copy(codes), copy(code_records)
    for (i, record) in enumerate(line_records)
        _line_has_inline_z(record) || continue
        push!(ids, "")
        push!(labels, "of line $(line_ids[i])")
        push!(records, filter(p -> _is_matrix_key(p.first, _IMPEDANCE_PREFIXES), record))
        inline[i] = _row(length(ids))
    end
    ctx.rows[:impedance] = _row_numbers(codes)
    return _read_table(ImpedanceTable, :impedance, ids, records, ctx; labels), Rows{:impedance}(inline)
end

function _read_lines(ctx, ids, records, inline)
    without_matrices = [inline[i] == 0 ? record :
        filter(p -> !_is_matrix_key(p.first, _IMPEDANCE_PREFIXES), record)
        for (i, record) in enumerate(records)]
    return _read_table(LineTable, :line, ids, without_matrices, ctx; inline)
end

function _read_transformers(ctx, transformers)
    ids = String[]; records = Dict{String,Any}[]; subtype = _Coder{String}()
    for name in sort!(collect(keys(transformers)))
        name in TRANSFORMER_SUBTYPES || throw(ArgumentError(
            "NetworkTables: unknown transformer subtype $(repr(name))."))
        name in WINDING_LIST_SUBTYPES && continue
        subtype_ids, subtype_records = _sorted_records(transformers[name], "transformer/$name")
        append!(ids, subtype_ids); append!(records, subtype_records)
        foreach(_ -> push!(subtype, name), subtype_ids)
    end
    return _read_table(TransformerTable, :transformer, ids, records, ctx; subtype=subtype.column)
end

function _read_n_winding(ctx, ids, records)
    ptr = Int32[1]
    windings = Dict{String,Any}[]
    winding_ids = String[]
    x_sc = Ragged{Float64}()
    for (i, record) in enumerate(records)
        list = get(record, "windings", nothing)
        objects = list isa AbstractVector ? map(_as_object, list) : [nothing]
        any(isnothing, objects) &&
            _refuse(:n_winding, ids[i], "windings", "a list of objects", list)
        append!(windings, objects)
        append!(winding_ids, ("$(ids[i]) winding $k" for k in eachindex(list)))
        push!(ptr, _row(length(windings) + 1))

        if haskey(record, "x_sc") && !_is_unread(ctx, :n_winding, "x_sc")
            pairs = _as_object(record["x_sc"])
            pairs === nothing &&
                _refuse(:n_winding, ids[i], "x_sc", "an object of winding pairs", record["x_sc"])
            expected = _winding_pairs(length(list))
            for (key, value) in pairs
                key in expected || _refuse(:n_winding, ids[i], "`x_sc` has unexpected pair $(repr(key))")
                _is_given_number(value) || _refuse(:n_winding, ids[i], "x_sc[$key]", "a number", value)
            end
            append!(x_sc.val, (get(pairs, key, NaN) for key in expected))
            isempty(pairs) && _extra!(ctx, :n_winding, i, "x_sc", pairs)
        end
        _close_row!(x_sc)
    end
    units = _read_table(NWindingTable, :n_winding, ids, records, ctx;
                        winding_ptr=ptr, x_sc, consumed=("windings", "x_sc"))
    return units, _read_table(WindingTable, :winding, winding_ids, windings, ctx)
end

_winding_pairs(n) = ["$(i)_$(j)" for i in 1:n for j in i+1:n]

function _read_dc_groundings(ctx, ids, records)
    terminal = zeros(Int32, length(ids))
    for (i, record) in enumerate(records)
        bus_row = get(ctx.rows[:dc_bus], get(record, "dc_bus", ""), Int32(0))
        bus_row == 0 && _refuse(:dc_grounding, ids[i], "`terminal` needs a valid `dc_bus`")
        terminal[i] = _node_row(ctx, :dc_node, :dc_grounding, ids[i], bus_row,
                                get(record, "terminal", nothing), "terminal")
    end
    return _read_table(DCGroundingTable, :dc_grounding, ids, records, ctx;
                       terminal=Rows{:dc_node}(terminal), consumed=("terminal",))
end

# ── The whole network ──────────────────────────────────────────────────────

# A private, normalized copy at one time step. The time series are read, not
# copied, and are gone from the result.
function _normalized_copy(net::Dict{String,Any}, t_index::Int)
    if is_timeseries(net)
        copy = _copy_for_normalization(Dict{String,Any}(p for p in net if p.first != "time_series"))
        copy["time_series"] = net["time_series"]
        copy = _get_snapshot!(copy, t_index)
    else
        copy = _copy_for_normalization(net)
    end
    return _normalize_bmopf!(copy)
end

NetworkTables(net::Dict{String,Any}; t_index::Int=1) = _read_network(_normalized_copy(net, t_index))

# `net` is normalized and owned by the caller; the result may share its values. A
# caller that has no use for some fields names them in `unread`, so that a fault in
# one of them is not an error for it.
function _read_network(net::Dict{String,Any}; unread=())
    ctx = _TableContext(unread)
    roles = _terminal_roles(net)
    records(name) = _sorted_records(get(() -> Dict{String,Any}(), net, name), name)
    read(::Type{T}, kind) where {T} = _read_table(T, kind, records(String(kind))..., ctx)

    bus, node = _read_buses(ctx, records("bus")..., roles)
    dc_bus, dc_node = _read_dc_buses(ctx, records("dc_bus")...)
    profile_ids, profiles = records("control_profile")
    ctx.rows[:control_profile] = _row_numbers(profile_ids)
    control_profile = _read_table(ControlProfileTable, :control_profile, profile_ids, profiles, ctx)

    line_ids, line_records = records("line")
    impedance, inline = _read_impedances(ctx, records("linecode")..., line_ids, line_records)
    line = _read_lines(ctx, line_ids, line_records, inline)

    transformers = _as_object(get(() -> Dict{String,Any}(), net, "transformer"))
    transformers === nothing && throw(ArgumentError(
        "NetworkTables: `transformer` must be an object of subtypes."))
    transformer = _read_transformers(ctx, transformers)
    n_winding, winding = _read_n_winding(ctx, _sorted_records(
        get(() -> Dict{String,Any}(), transformers, "n_winding"), "transformer/n_winding")...)

    tabulated = Set{String}(last.(_TABLE_COLLECTIONS))
    document = Dict{String,Any}(p for p in net if !(p.first in tabulated || p.first == "transformer"))
    return NetworkTables(bus, node, line, impedance, read(SwitchTable, :switch),
        transformer, n_winding, winding, read(ShuntTable, :shunt),
        read(CapacitorTable, :capacitor), read(LoadTable, :load),
        read(GeneratorTable, :generator), read(VoltageSourceTable, :voltage_source),
        read(IBRTable, :ibr), control_profile, dc_bus, dc_node,
        read(DCBranchTable, :dc_branch), _read_dc_groundings(ctx, records("dc_grounding")...),
        read(DCLoadTable, :dc_load), read(DCSourceTable, :dc_source), ctx.extras, document)
end
