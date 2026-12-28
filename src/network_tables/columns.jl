# network_tables/columns.jl
#
# Column types of `NetworkTables`. The type of a column says how its field is
# read, written and copied, so `from_dict.jl` and `to_dict.jl` handle every
# element kind with one method per column type.
#
#   Vector{Float64}   a number per row; NaN when the field is absent
#   Vector{Int8}      a small integer per row; 0 when the field is absent
#   Ragged{Float64}   a list of numbers per row; an empty row when absent
#   Coded{T}          a value from a small set per row (labels, flags)
#   Rows{K}           a row number of table K per row; 0 when absent
#   NodeLists{K}      a list of row numbers of node table K per row
#   Matrices          a square matrix per row; 0×0 when absent

"""
    _row(n) -> Int32

A row number or offset as `Int32`, or an `ArgumentError` when it does not fit.
"""
_row(n::Integer) = n <= typemax(Int32) ? Int32(n) : throw(ArgumentError(
    "NetworkTables numbers rows with Int32; $n rows or values do not fit."))

"""
    isdeclared(x::Float64) -> Bool

Whether a number read from a `NetworkTables` column was given in the case. An
absent number is `NaN`; it is not zero. An explicit zero neutral impedance, for
example, is a solid ground, and an absent one is no connection.
"""
isdeclared(x::Float64) = !isnan(x)

"Lists of different lengths, one per row, stored end to end."
struct Ragged{T}
    ptr::Vector{Int32}      # row i is val[ptr[i]:ptr[i+1]-1]
    val::Vector{T}
end
Ragged{T}() where {T} = Ragged{T}(Int32[1], T[])
Base.length(r::Ragged) = length(r.ptr) - 1
Base.eachindex(r::Ragged) = Base.OneTo(length(r))
_range(ptr::Vector{Int32}, i::Integer) = ptr[i]:(ptr[i + 1] - Int32(1))
Base.@propagate_inbounds Base.getindex(r::Ragged, i::Integer) = view(r.val, _range(r.ptr, i))
_close_row!(r::Ragged) = (push!(r.ptr, _row(length(r.val) + 1)); r)

"Row numbers of table `K`, one per row; 0 when the reference is absent."
struct Rows{K} <: AbstractVector{Int32}
    row::Vector{Int32}
end
Base.size(r::Rows) = size(r.row)
Base.@propagate_inbounds Base.getindex(r::Rows, i::Int) = r.row[i]

"Lists of row numbers of node table `K`: the terminal map of each element."
struct NodeLists{K}
    lists::Ragged{Int32}
end
Base.length(n::NodeLists) = length(n.lists)
Base.eachindex(n::NodeLists) = eachindex(n.lists)
Base.@propagate_inbounds Base.getindex(n::NodeLists, i::Integer) = n.lists[i]

"Values from a small set, stored as codes into `pool`; `nothing` when absent."
struct Coded{T} <: AbstractVector{Union{T,Nothing}}
    code::Vector{UInt16}    # 0 when absent
    pool::Vector{T}
end
Coded{T}() where {T} = Coded{T}(UInt16[], T[])
Base.size(c::Coded) = size(c.code)
Base.@propagate_inbounds function Base.getindex(c::Coded, i::Int)
    k = c.code[i]
    return k == 0 ? nothing : c.pool[k]
end

"Square matrices, one per row, each stored column by column."
struct Matrices
    entries::Ragged{Float64}
end
Base.length(m::Matrices) = length(m.entries)
Base.eachindex(m::Matrices) = eachindex(m.entries)
Base.@propagate_inbounds function Base.getindex(m::Matrices, i::Integer)
    entries = m.entries[i]
    n = isqrt(length(entries))
    return reshape(entries, n, n)
end

# Appends values to a `Coded` column. The dictionary is only needed while the
# column is being filled.
struct _Coder{T}
    column::Coded{T}
    code_of::Dict{T,UInt16}
end
_Coder{T}() where {T} = _Coder{T}(Coded{T}(), Dict{T,UInt16}())
function Base.push!(c::_Coder{T}, value::T) where {T}
    code = get!(c.code_of, value) do
        length(c.column.pool) < typemax(UInt16) || throw(ArgumentError(
            "NetworkTables holds at most $(typemax(UInt16)) different values in one " *
            "coded column; $(repr(value)) is one more."))
        push!(c.column.pool, value)
        UInt16(length(c.column.pool))
    end
    push!(c.column.code, code)
    return c
end
Base.push!(c::_Coder, ::Nothing) = (push!(c.column.code, 0x0000); c)
