# network_tables/to_dict.jl
#
# `NetworkTables -> Dict`. `_write_column!` has one method per column type and
# mirrors `_read_column`.

"""
    to_dict(tables::NetworkTables) -> Dict{String,Any}

The network as a nested dictionary, for code that has not moved to
[`NetworkTables`](@ref BMOPFTools.NetworkTables). It has the content of the
normalized case the tables were built from, with these differences: numbers are
`Float64`, matrices list every entry, every bus has `perfectly_grounded_terminals`,
and empty collections are left out. The dictionary shares no data with the tables.
"""
function to_dict(t::NetworkTables)
    net = deepcopy(t.document)
    for (kind, name) in _TABLE_COLLECTIONS
        table = getfield(t, kind)
        records = _write_records(t, kind, table)
        kind === :bus && _write_buses!(records, t)
        kind === :dc_bus && _write_dc_buses!(records, t)
        kind === :dc_grounding && _write_dc_grounding_terminals!(records, t)
        kind === :line && _write_inline!(records, t)
        # Inline matrices follow the line codes and are written on their lines.
        n = kind === :impedance ? length(records) - count(!iszero, t.line.inline) : length(records)
        elements = Dict{String,Any}(table.id[i] => records[i] for i in 1:n)
        isempty(elements) && kind !== :bus || (net[name] = elements)
    end
    transformers = _write_transformers(t)
    isempty(transformers) || (net["transformer"] = transformers)
    return net
end

_nrows(table::BusTable) = length(table.id)
_nrows(table::T) where {T<:ElementTable} = length(getfield(table, 1))

function _write_records(t::NetworkTables, kind::Symbol, table::ElementTable)
    records = [Dict{String,Any}() for _ in 1:_nrows(table)]
    _write_table!(records, table, t)
    for (i, record) in enumerate(records)
        fields = get(t.extras, (kind, Int32(i)), nothing)
        fields === nothing || _merge_fields!(record, fields)
    end
    return records
end

# Row `i` as `_write_records` gives it, without the others.
function _write_row(t::NetworkTables, kind::Symbol, table::T, i::Integer) where {T<:ElementTable}
    row = T((_one_row(getfield(table, f), i) for f in fieldnames(T))...)
    record = _write_table!([Dict{String,Any}()], row, t)[1]
    fields = get(t.extras, (kind, Int32(i)), nothing)
    return fields === nothing ? record : _merge_fields!(record, fields)
end

# A line with its inline matrices.
function _write_line(t::NetworkTables, i::Integer)
    record = _write_row(t, :line, t.line, i)
    inline = t.line.inline[i]
    return inline == 0 ? record : merge!(record, _write_row(t, :impedance, t.impedance, inline))
end

_one_row(column::Vector, i) = [column[i]]
_one_row(column::Ragged{T}, i) where {T} = Ragged{T}(Int32[1, length(column[i]) + 1], collect(column[i]))
_one_row(column::Rows{K}, i) where {K} = Rows{K}([column[i]])
_one_row(column::NodeLists{K}, i) where {K} = NodeLists{K}(_one_row(column.lists, i))
_one_row(column::Coded{T}, i) where {T} = Coded{T}([column.code[i]], column.pool)
_one_row(column::Matrices, i) = Matrices(_one_row(column.entries, i))

# Columns that are not a field of the record with the same meaning.
const _DERIVED_COLUMNS = (:id, :node_ptr, :winding_ptr, :x_sc, :inline, :subtype, :declared)

function _write_table!(records, table::T, t) where {T<:ElementTable}
    for name in fieldnames(T)
        name in _DERIVED_COLUMNS || _write_column!(records, String(name), getfield(table, name), t)
    end
    return records
end

function _merge_fields!(record, fields)
    for (key, value) in fields
        existing = get(record, key, nothing)
        if existing isa Dict{String,Any} && value isa Dict{String,Any}
            _merge_fields!(existing, value)
        else
            record[key] = deepcopy(value)
        end
    end
    return record
end

# ── One method per column type ─────────────────────────────────────────────

function _write_column!(records, key, column::Vector{Float64}, t)
    for (i, value) in enumerate(column)
        isdeclared(value) && (records[i][key] = value)
    end
end

function _write_column!(records, key, column::Vector{Int8}, t)
    for (i, value) in enumerate(column)
        iszero(value) || (records[i][key] = Int(value))
    end
end

function _write_column!(records, key, column::Ragged{Float64}, t)
    for i in eachindex(column)
        isempty(column[i]) || (records[i][key] = collect(column[i]))
    end
end

function _write_column!(records, key, column::Coded, t)
    for (i, value) in enumerate(column)
        value === nothing || (records[i][key] = value)
    end
end

function _write_column!(records, key, column::Rows{K}, t) where {K}
    ids = getfield(t, K).id
    for (i, row) in enumerate(column)
        row == 0 || (records[i][key] = ids[row])
    end
end

function _write_column!(records, key, column::NodeLists{K}, t) where {K}
    terminal = getfield(t, K).terminal
    for i in eachindex(column)
        isempty(column[i]) || (records[i][key] = String[terminal[n] for n in column[i]])
    end
end

function _write_column!(records, key, column::Matrices, t)
    for i in eachindex(column)
        matrix = column[i]
        for c in axes(matrix, 2), r in axes(matrix, 1)
            records[i]["$(key)_$(r)_$(c)"] = matrix[r, c]
        end
    end
end

function _write_column!(records, key, table::ElementTable, t)
    nested = [Dict{String,Any}() for _ in records]
    _write_table!(nested, table, t)
    for (i, record) in enumerate(records)
        table.declared[i] && (record[key] = nested[i])
    end
end

# ── Tables with rows of their own shape ────────────────────────────────────

function _write_terminals!(record, nodes, range)
    record["terminal_names"] = String[nodes.terminal[n] for n in range]
    record["perfectly_grounded_terminals"] = String[nodes.terminal[n] for n in range if nodes.grounded[n]]
    return record
end

# `neutral_terminal` is written where the reader would otherwise find another
# neutral: always under declared terminal roles, as normalization does, and else
# where the label is not the conventional one.
function _write_buses!(records, t::NetworkTables)
    declared = haskey(t.document, "terminal_conventions")
    for (i, record) in enumerate(records)
        range = bus_nodes(t, i)
        _write_terminals!(record, t.node, range)
        n = findfirst(k -> t.node.role[k] == NEUTRAL, range)
        neutral = n === nothing ? nothing : t.node.terminal[range[n]]
        (declared || neutral != _neutral_terminal(record["terminal_names"])) &&
            (record["neutral_terminal"] = neutral)
    end
end

function _write_dc_buses!(records, t::NetworkTables)
    for (i, record) in enumerate(records)
        range = _range(t.dc_bus.node_ptr, i)
        _write_terminals!(record, t.dc_node, range)
        poles = Dict{String,Any}(t.dc_node.terminal[n] => t.dc_node.pole[n]
                                 for n in range if t.dc_node.pole[n] !== nothing)
        isempty(poles) || (record["pole"] = poles)
    end
end

# The generic writer gives a `Rows` column the id of its row, and a node has no
# id, so this column is written here.
_write_column!(records, key, column::Rows{:dc_node}, t) = nothing
function _write_dc_grounding_terminals!(records, t::NetworkTables)
    for (i, n) in enumerate(t.dc_grounding.terminal)
        records[i]["terminal"] = t.dc_node.terminal[n]
    end
end

function _write_inline!(records, t::NetworkTables)
    any(!iszero, t.line.inline) || return
    matrices = _write_records(t, :impedance, t.impedance)
    for (i, row) in enumerate(t.line.inline)
        row == 0 || merge!(records[i], matrices[row])
    end
end

function _write_transformers(t::NetworkTables)
    out = Dict{String,Any}()
    add!(subtype, id, record) = (get!(() -> Dict{String,Any}(), out, subtype)[id] = record)
    records = _write_records(t, :transformer, t.transformer)
    for (i, record) in enumerate(records)
        add!(t.transformer.subtype[i], t.transformer.id[i], record)
    end

    windings = _write_records(t, :winding, t.winding)
    units = _write_records(t, :n_winding, t.n_winding)
    for (i, record) in enumerate(units)
        range = _range(t.n_winding.winding_ptr, i)
        record["windings"] = Any[windings[k] for k in range]
        pairs = Dict{String,Any}(key => value for (key, value) in
            zip(_winding_pairs(length(range)), t.n_winding.x_sc[i]) if isdeclared(value))
        isempty(pairs) || (record["x_sc"] = pairs)
        add!("n_winding", t.n_winding.id[i], record)
    end
    return out
end
