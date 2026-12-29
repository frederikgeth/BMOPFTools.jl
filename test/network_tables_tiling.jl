# Large networks for `NetworkTables`, built from copies of a smaller one.
#
# `tile(tables, copies; ties)` joins the copies to one connected network. Copy k is
# tied to copy k ÷ 2 by `ties` lines without shunt admittance, each between the
# two copies of one bus. Every copy has the same sources and devices, so a solution
# of the original, repeated in every copy, solves the tiled network: the tie lines
# then carry no current. That gives a known solution at any size.
#
# The tables are tiled directly: the dictionary of a million buses would need
# several gigabytes. Used by network_tables_tests.jl and
# scripts/bench/network_tables.jl.

using Random: AbstractRNG, randperm

const _NT = BMOPFTools

# Tables that every copy refers to and that are not repeated.
const _TILE_SHARED = (:impedance, :control_profile)

# ── Rows picked from a column, with references renumbered by `new_row` ──────
#
# `new_row[K][r]` is the new number of row r of table K; a table that is not in
# it keeps its numbers.

_renumber(new_row, K, r) = r == 0 || !haskey(new_row, K) ? r : new_row[K][r]
_pick(c::Vector, rows, _) = c[rows]
_pick(c::_NT.Coded{T}, rows, _) where {T} = _NT.Coded{T}(c.code[rows], copy(c.pool))
_pick(c::_NT.Rows{K}, rows, new_row) where {K} =
    _NT.Rows{K}(Int32[_renumber(new_row, K, c[r]) for r in rows])
_pick(c::_NT.NodeLists{K}, rows, new_row) where {K} =
    _NT.NodeLists{K}(_pick_lists(c.lists, rows, n -> _renumber(new_row, K, n)))
_pick(c::_NT.Matrices, rows, _) = _NT.Matrices(_pick_lists(c.entries, rows, identity))
_pick(c::_NT.Ragged, rows, _) = _pick_lists(c, rows, identity)
_pick(t::T, rows, new_row) where {T<:Union{_NT.ElementTable,_NT.NodeTable,_NT.DCNodeTable}} =
    T((_pick(getfield(t, f), rows, new_row) for f in fieldnames(T))...)

function _pick_lists(c::_NT.Ragged{T}, rows, f::F) where {T,F}
    out = _NT.Ragged{T}()
    sizehint!(out.ptr, length(rows) + 1)
    sizehint!(out.val, sum(r -> length(c[r]), rows; init=0))
    for r in rows
        for x in c[r]
            push!(out.val, f(x))
        end
        _NT._close_row!(out)
    end
    return out
end

# ── Columns end to end ─────────────────────────────────────────────────────

# `offset(K, k)` is what copy k adds to a row number of table K.
_repeat(c::Vector, copies, _) = repeat(c, copies)
_repeat(c::_NT.Coded{T}, copies, _) where {T} = _NT.Coded{T}(repeat(c.code, copies), copy(c.pool))
_repeat(c::_NT.Rows{K}, copies, offset) where {K} = _NT.Rows{K}(_repeat_rows(c.row, copies, k -> offset(K, k)))
_repeat(c::_NT.NodeLists{K}, copies, offset) where {K} = _NT.NodeLists{K}(_NT.Ragged{Int32}(
    _repeat_ptr(c.lists.ptr, copies), _repeat_rows(c.lists.val, copies, k -> offset(K, k))))
_repeat(c::_NT.Matrices, copies, offset) = _NT.Matrices(_repeat(c.entries, copies, offset))
_repeat(c::_NT.Ragged{T}, copies, _) where {T} =
    _NT.Ragged{T}(_repeat_ptr(c.ptr, copies), repeat(c.val, copies))

_repeat_rows(rows, copies, offset) =
    Int32[r == 0 ? r : _NT._row(Int(r) + offset(k)) for k in 1:copies for r in rows]

function _repeat_ptr(ptr, copies)
    step = Int(ptr[end]) - 1
    return Int32[1; [_NT._row(Int(p) + (k - 1) * step) for k in 1:copies for p in @view ptr[2:end]]]
end

function _repeat(t::T, copies, offset) where {T<:Union{_NT.ElementTable,_NT.NodeTable,_NT.DCNodeTable}}
    columns = map(fieldnames(T)) do f
        column = getfield(t, f)
        # Zero-padded, so that the ids stay sorted.
        f === :id ? [string(lpad(k, 7, '0'), '~', id) for k in 1:copies for id in column] :
        f in (:node_ptr, :winding_ptr) ? _repeat_ptr(column, copies) : _repeat(column, copies, offset)
    end
    return T(columns...)
end

_append(a::Vector, b::Vector) = vcat(a, b)
_append(a::_NT.Rows{K}, b::_NT.Rows{K}) where {K} = _NT.Rows{K}(vcat(a.row, b.row))
_append(a::_NT.Ragged{T}, b::_NT.Ragged{T}) where {T} =
    _NT.Ragged{T}(vcat(a.ptr, b.ptr[2:end] .+ (a.ptr[end] - Int32(1))), vcat(a.val, b.val))
_append(a::_NT.NodeLists{K}, b::_NT.NodeLists{K}) where {K} = _NT.NodeLists{K}(_append(a.lists, b.lists))

_table_rows(t) = t isa _NT.NodeTable ? length(t.bus) : t isa _NT.DCNodeTable ? length(t.dc_bus) : _NT._nrows(t)
_tables(t) = (f for f in fieldnames(typeof(t)) if !(f in (:extras, :document)))

"One connected network of `copies` copies of `t`; `ties = 0` leaves them apart."
function tile(t::_NT.NetworkTables, copies::Integer; ties::Integer=1)
    n_rows = Dict(f => _table_rows(getfield(t, f)) for f in _tables(t))
    offset(K, k) = K in _TILE_SHARED ? 0 : (k - 1) * n_rows[K]
    tables = Dict{Symbol,Any}(f => f in _TILE_SHARED ? getfield(t, f) :
        _repeat(getfield(t, f), copies, offset) for f in _tables(t))
    # Transformer rows are sorted by subtype first, so the copies interleave.
    xfmr = tables[:transformer]
    order = sortperm(collect(zip(xfmr.subtype, xfmr.id)))
    tables[:transformer] = _pick(xfmr, order, Dict())
    new_xfmr_row = _inverse(order)
    ties > 0 && copies > 1 && (tables[:line] = _append_ties(tables[:line], t, copies, ties, offset))
    extras = empty(t.extras)
    for ((kind, row), fields) in t.extras, k in 1:(kind in _TILE_SHARED ? 1 : copies)
        new_row = _NT._row(row + offset(kind, k))
        extras[(kind, kind === :transformer ? new_xfmr_row[new_row] : new_row)] = fields
    end
    document = Dict{String,Any}(p for p in t.document if p.first != "_meta")
    return _NT.NetworkTables((tables[f] for f in _tables(t))..., extras, document)
end

"""
The solution `s` of `t` in every copy of `joined = tile(t, copies; ties)`, with no
current in the tie lines.
"""
function tile_solution(s::_NT.NetworkSolution, t, joined, copies)
    tiled = _NT.NetworkSolution(_NT.SolutionLayout(joined), joined)
    # Rows of a transformer array follow the order that `tile` gives the units.
    ids = _repeat(t.transformer, copies, (K, k) -> 0).id
    source = Dict(id => i for (i, id) in enumerate(ids))
    order = [source[id] for id in joined.transformer.id]
    for f in fieldnames(_NT.NetworkSolution)
        f in (:layout, :document) && continue
        from, to = getfield(s, f), getfield(tiled, f)
        repeated = _repeat(from, copies, nothing)
        f in (:i_transformer_from, :i_transformer_to, :tap) && (repeated = _pick(repeated, order, nothing))
        from isa Vector ? copyto!(to, repeated) : copyto!(to.val, repeated.val)
        f in (:i_line_from, :i_line_to) && fill!(view(to.val, length(repeated.val)+1:length(to.val)), 0)
    end
    return tiled
end

function _append_ties(line, t, copies, ties, offset)
    # A tie has the impedance, terminals and ratings of an existing line, and joins
    # the two copies of that line's from bus.
    usable = findall(l -> _without_shunt(t, l), 1:_NT._nrows(t.line))
    length(usable) >= ties || throw(ArgumentError(
        "the network has $(length(usable)) lines without shunt admittance; $ties are needed"))
    like = [usable[1 + (k - 1) * (length(usable) - 1) ÷ max(ties - 1, 1)] for k in 1:ties]
    pairs = [(k, l) for k in 2:copies for l in like]
    rows = [l for (_, l) in pairs]
    side(K, r, k) = Int32(r + offset(K, k))
    lists(copy_of) = _NT.NodeLists{:node}(_NT.Ragged{Int32}(
        _pick_lists(t.line.terminal_map_from.lists, rows, identity).ptr,
        Int32[side(:node, n, copy_of(k)) for (k, l) in pairs for n in t.line.terminal_map_from[l]]))
    columns = map(fieldnames(_NT.LineTable)) do f
        f === :id ? ["~tie~$(lpad(k, 7, '0'))~$(lpad(l, 9, '0'))" for (k, l) in pairs] :
        f === :bus_from ? _NT.Rows{:bus}([side(:bus, t.line.bus_from[l], k ÷ 2) for (k, l) in pairs]) :
        f === :bus_to ? _NT.Rows{:bus}([side(:bus, t.line.bus_from[l], k) for (k, l) in pairs]) :
        f === :terminal_map_from ? lists(k -> k ÷ 2) :
        f === :terminal_map_to ? lists(identity) : _pick(getfield(t.line, f), rows, Dict())
    end
    added = _NT.LineTable(columns...)
    return _NT.LineTable((_append(getfield(line, f), getfield(added, f)) for f in fieldnames(_NT.LineTable))...)
end

function _without_shunt(t, l)
    row = t.line.inline[l] == 0 ? t.line.linecode[l] : t.line.inline[l]
    return row != 0 && all(f -> all(iszero, getfield(t.impedance, f)[row]), (:G_from, :B_from, :G_to, :B_to))
end

"""
The same network with its buses, lines and loads in random row order, to measure
how much speed depends on the order. The ids are then no longer sorted.
"""
function shuffled(t::_NT.NetworkTables, rng::AbstractRNG)
    order = Dict(f => randperm(rng, _NT._nrows(getfield(t, f))) for f in (:bus, :line, :load))
    nodes = [n for b in order[:bus] for n in _NT.bus_nodes(t, b)]
    new_row = Dict(:bus => _inverse(order[:bus]), :node => _inverse(nodes))
    ptr = cumsum(Int32[1; [length(_NT.bus_nodes(t, b)) for b in order[:bus]]])
    picked = _pick(t.bus, order[:bus], new_row)
    bus = _NT.BusTable((f === :node_ptr ? ptr : getfield(picked, f) for f in fieldnames(_NT.BusTable))...)
    tables = map(collect(_tables(t))) do f
        table = getfield(t, f)
        f === :bus ? bus : f === :node ? _pick(table, nodes, new_row) :
        f in (:n_winding, _TILE_SHARED...) || startswith(string(f), "dc_") ? table :
            _pick(table, get(order, f, collect(1:_table_rows(table))), new_row)
    end
    extras = Dict((kind, Int32(haskey(order, kind) ? _inverse(order[kind])[row] : row)) => v
                  for ((kind, row), v) in t.extras)
    return _NT.NetworkTables(tables..., extras, t.document)
end

function _inverse(order)
    out = zeros(Int32, length(order))
    for (new, old) in enumerate(order)
        out[old] = new
    end
    return out
end

"Number of bus groups connected by lines, closed switches and transformers."
function count_components(t::_NT.NetworkTables)
    parent = collect(Int32, 1:_NT._nrows(t.bus))
    n = Ref(length(parent))
    _join_all!(parent, n, t.line.bus_from.row, t.line.bus_to.row, nothing)
    _join_all!(parent, n, t.switch.bus_from.row, t.switch.bus_to.row, t.switch.open_switch)
    _join_all!(parent, n, t.transformer.bus_from.row, t.transformer.bus_to.row, nothing)
    for i in 1:_NT._nrows(t.n_winding)
        buses = t.winding.bus.row[_NT._range(t.n_winding.winding_ptr, i)]
        _join_all!(parent, n, buses[1:end-1], buses[2:end], nothing)
    end
    return n[]
end

function _join_all!(parent, n, from, to, open)
    root(i) = (while parent[i] != i; parent[i] = parent[parent[i]]; i = parent[i]; end; i)
    for i in eachindex(from)
        open !== nothing && open[i] === true && continue
        a, b = root(from[i]), root(to[i])
        a == b || (parent[a] = b; n[] -= 1)
    end
end
