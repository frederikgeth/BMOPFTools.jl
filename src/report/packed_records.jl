# report/packed_records.jl
#
# Long lists of similar records, stored compactly in a report.
#
# Some analysis results hold a nested dictionary per earth tie, transformer or
# review item. The dictionaries repeat the same keys, labels and sub-records
# thousands of times and dominate the size of a report. `analyze` packs these
# lists when the pass that made them is done. A packed list reads like the list
# it replaces, but each record is created when it is read: changing a record
# does not change the report.
#
# The form is general: nothing here knows the fields of a result. A record is a
# run of 32-bit words. The first word of a value holds its kind in the low four
# bits and a number in the rest:
#
#   nothing, false, true, small integer    complete in one word
#   integer, float                         two more words with the 64 bits
#   text                                   position in `texts`
#   other                                  position in `others` (any other value)
#   dictionary                             position in `shapes`, then the values
#   vector                                 position in `types`, length, the values
#   repeat                                 position of an equal container stored before

@enum _PackKind::UInt32 _PACK_NOTHING _PACK_FALSE _PACK_TRUE _PACK_SMALL _PACK_INT _PACK_FLOAT _PACK_TEXT _PACK_OTHER _PACK_DICT _PACK_VECTOR _PACK_REPEAT

const _PACK_KIND_BITS = 4
const _PACK_MAX = typemax(UInt32) >> _PACK_KIND_BITS    # largest number one word holds

# The keys of a dictionary, in its own order, and its type.
struct _PackShape
    type::DataType
    keys::Vector{Any}
end

struct _PackStore
    words::Vector{UInt32}
    texts::Vector{String}
    others::Vector{Any}
    shapes::Vector{_PackShape}
    types::Vector{DataType}
end

# A store being filled, with the lookups that find what it already holds.
struct _PackWriter
    store::_PackStore
    text_at::Dict{String,Int}
    other_at::Dict{Any,Int}
    shape_at::Dict{Any,Int}
    type_at::Dict{DataType,Int}
    container_at::Dict{UInt64,Int}    # hash of the words => position
end
_PackWriter() = _PackWriter(_PackStore(UInt32[], String[], Any[], _PackShape[], DataType[]),
    Dict{String,Int}(), Dict{Any,Int}(), Dict{Any,Int}(), Dict{DataType,Int}(), Dict{UInt64,Int}())

function _pack_word(kind::_PackKind, number::Integer=0)
    0 <= number <= _PACK_MAX || throw(ArgumentError("a packed list of records is too large: $number"))
    UInt32(kind) | UInt32(number) << _PACK_KIND_BITS
end

# Position of `x` in `list`, added when new.
_pack_position!(at, list, key, x) = get!(() -> (push!(list, x); length(list)), at, key)

function _pack_bits!(words, kind, bits::UInt64)
    push!(words, _pack_word(kind), bits % UInt32, (bits >> 32) % UInt32)
    nothing
end

_pack!(w::_PackWriter, ::Nothing) = (push!(w.store.words, _pack_word(_PACK_NOTHING)); nothing)
_pack!(w::_PackWriter, x::Bool) =
    (push!(w.store.words, _pack_word(x ? _PACK_TRUE : _PACK_FALSE)); nothing)
_pack!(w::_PackWriter, x::Float64) = _pack_bits!(w.store.words, _PACK_FLOAT, reinterpret(UInt64, x))
_pack!(w::_PackWriter, x::Int) = 0 <= x <= _PACK_MAX ?
    (push!(w.store.words, _pack_word(_PACK_SMALL, x)); nothing) :
    _pack_bits!(w.store.words, _PACK_INT, reinterpret(UInt64, Int64(x)))
_pack!(w::_PackWriter, x::String) = (push!(w.store.words,
    _pack_word(_PACK_TEXT, _pack_position!(w.text_at, w.store.texts, x, x))); nothing)
_pack!(w::_PackWriter, x) = (push!(w.store.words,
    _pack_word(_PACK_OTHER, _pack_position!(w.other_at, w.store.others, (typeof(x), x), x))); nothing)

function _pack!(w::_PackWriter, d::Dict)
    _pack_container!(w) do
        names = collect(Any, keys(d)); type = typeof(d)
        shape = _pack_position!(w.shape_at, w.store.shapes, (type, names), _PackShape(type, names))
        push!(w.store.words, _pack_word(_PACK_DICT, shape))
        for value in values(d); _pack!(w, value); end
    end
end

function _pack!(w::_PackWriter, v::Vector)
    _pack_container!(w) do
        type = typeof(v)
        push!(w.store.words, _pack_word(_PACK_VECTOR, _pack_position!(w.type_at, w.store.types, type, type)),
              UInt32(length(v)))
        for value in v; _pack!(w, value); end
    end
end

# Write a container, then replace its words by a reference when an equal one is
# stored already. A value's words say where they end, so an earlier container
# that starts with the same words is the same container.
function _pack_container!(write!, w::_PackWriter)
    words = w.store.words
    start = length(words) + 1
    write!()
    n = length(words) - start + 1
    n > 1 || return nothing
    found = get!(w.container_at, hash(view(words, start:start+n-1)), start)
    if found != start && found <= _PACK_MAX && view(words, found:found+n-1) == view(words, start:start+n-1)
        resize!(words, start - 1)
        push!(words, _pack_word(_PACK_REPEAT, found))
    end
    nothing
end

# The value at position `at`, and the position after it.
function _unpack(s::_PackStore, at::Int)
    word = s.words[at]
    kind = _PackKind(word & (UInt32(1) << _PACK_KIND_BITS - UInt32(1)))
    number = Int(word >> _PACK_KIND_BITS)
    kind == _PACK_NOTHING && return nothing, at + 1
    kind == _PACK_FALSE && return false, at + 1
    kind == _PACK_TRUE && return true, at + 1
    kind == _PACK_SMALL && return number, at + 1
    kind == _PACK_TEXT && return s.texts[number], at + 1
    kind == _PACK_OTHER && return deepcopy(s.others[number]), at + 1
    kind == _PACK_REPEAT && return first(_unpack(s, number)), at + 1
    if kind == _PACK_INT || kind == _PACK_FLOAT
        bits = UInt64(s.words[at+1]) | UInt64(s.words[at+2]) << 32
        return kind == _PACK_INT ? Int(reinterpret(Int64, bits)) : reinterpret(Float64, bits), at + 3
    end
    if kind == _PACK_DICT
        shape = s.shapes[number]
        out = shape.type()
        at += 1
        for key in shape.keys
            out[key], at = _unpack(s, at)
        end
        return out, at
    end
    n = Int(s.words[at+1])
    list = s.types[number](undef, n)
    at += 2
    for k in 1:n
        list[k], at = _unpack(s, at)
    end
    return list, at
end

"""
    _PackedRecords(records) -> AbstractVector{Dict{String,Any}}

A read-only copy of `records` in compact form. Reading an element builds a new
dictionary, equal to the original in content and in the types of its values.
"""
struct _PackedRecords <: AbstractVector{Dict{String,Any}}
    store::_PackStore
    at::Vector{UInt32}      # where each record starts
end
Base.size(p::_PackedRecords) = size(p.at)
Base.IndexStyle(::Type{_PackedRecords}) = IndexLinear()
function Base.getindex(p::_PackedRecords, i::Int)
    @boundscheck checkbounds(p, i)
    first(_unpack(p.store, Int(p.at[i])))::Dict{String,Any}
end
# `copy` gives an ordinary list to edit. `deepcopy` must keep the type, so it
# gives the packed list, which nothing can change.
Base.copy(p::_PackedRecords) = collect(p)
Base.deepcopy_internal(p::_PackedRecords, ::IdDict) = p

function _PackedRecords(records)
    w = _PackWriter()
    at = UInt32[]
    for record in records
        push!(at, UInt32(length(w.store.words) + 1))
        _pack!(w, record)
    end
    s = w.store
    # `copy` drops the spare capacity of a grown vector.
    _PackedRecords(_PackStore(copy(s.words), copy(s.texts), copy(s.others), copy(s.shapes), copy(s.types)), at)
end

"""
    _PackedTable(table) -> AbstractDict{String,Any}

[`_PackedRecords`](@ref) for a dictionary from id to record.
"""
struct _PackedTable <: AbstractDict{String,Any}
    ids::Vector{String}     # sorted
    records::_PackedRecords
end
function _PackedTable(table::AbstractDict)
    ids = sort!(collect(String, keys(table)))
    _PackedTable(ids, _PackedRecords(table[id] for id in ids))
end
Base.length(t::_PackedTable) = length(t.ids)
Base.get(t::_PackedTable, id, default) = get(() -> default, t, id)
function Base.get(default::Base.Callable, t::_PackedTable, id)
    id isa AbstractString || return default()
    k = searchsortedfirst(t.ids, id)
    k <= length(t.ids) && t.ids[k] == id ? t.records[k] : default()
end
Base.haskey(t::_PackedTable, id) = id isa AbstractString && insorted(id, t.ids)
Base.iterate(t::_PackedTable, k::Int=1) = k > length(t.ids) ? nothing :
    (Pair{String,Any}(t.ids[k], t.records[k]), k + 1)
Base.copy(t::_PackedTable) = Dict{String,Any}(t)
Base.deepcopy_internal(t::_PackedTable, ::IdDict) = t

# ── The lists of a report that are packed ────────────────────────────────────

function _pack_list!(section, key)
    records = section isa AbstractDict ? get(section, key, nothing) : nothing
    records isa Vector && all(r -> r isa Dict{String,Any}, records) &&
        (section[key] = _PackedRecords(records))
    nothing
end

# Called by `analyze` on each result once its pass is done.
function _pack_inventory!(result)
    relations = result["transformer"]["phase_relations"]
    for (subtype, table) in relations
        relations[subtype] = _PackedTable(table)
    end
    result
end
_pack_voltage_levels!(result) = (_pack_list!(result, "transformer_transitions"); result)
_pack_provenance!(result) = (_pack_list!(result["earth_points"], "points"); result)
function _pack_connectivity!(result)
    review = get(get(result, "spatial", Dict()), "cleanup_review", nothing)
    _pack_list!(review, "items"); _pack_list!(review, "locations")
    result
end
