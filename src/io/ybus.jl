# io/ybus.jl
#
# System nodal admittance matrix (Ybus) assembly.
#
# Assembles the per-element primitive admittance blocks (lines, shunts,
# capacitors, transformers) into a single system matrix `Y` such that
# `I = Y · V`, where `V` is the vector of node-to-EARTH voltages and `I` the
# vector of currents injected INTO the network at each node. SI units (siemens),
# full multiphase, **un-reduced**: floating neutrals keep their own rows; nothing
# is Kron-reduced to the phase domain.
#
# Convention matches the per-transformer `transformer_yprim` export and OpenDSS
# `DumpYprim` / `getYsparse`: earth is the reference (not a matrix row), current
# positive into the element, `Y = Yᵀ` for a reciprocal network (NOT Hermitian —
# the network is lossy, so `Y ≠ Yᴴ`; symmetry checks and constructions use
# `transpose`, never the adjoint `'`).
#
# The assembly reads `NetworkTables` (network_tables/): lines and shunts from
# their columns, by row number. Transformers and capacitors, of which a network
# has few, go through the record-based primitives of `to_ybus.jl` and
# `capacitor.jl`. The methods for a case dictionary build the tables of its
# passive elements and give the rows their names.
#
# Nodes.  A node is a `(bus_id, terminal_name)` pair, one row of the node table.
# `_ybus_rows` assigns each a row of `Y`, in the order of bus id and terminal
# name. Two classes of terminal do NOT get their own row:
#   • grounded terminals (bus `perfectly_grounded_terminals` and transformer
#     neutrals with an explicit zero grounding impedance; NOT source-bus
#     neutrals, see `_ybus_earthed`) collapse onto the earth
#     reference — their admittance contributions become diagonal self-terms;
#   • terminals joined by a zero-impedance UNITY coupling (a closed switch, a
#     line whose series impedance norm is below `line_z_ohm`, or one conductor
#     of a line whose series-impedance row is exactly zero) are fused into
#     a single node by union-find. Transformer windings are never fused.
#     A switch is closed unless its `open_switch` field is `true`; an open
#     switch couples nothing, so the nodes on its two sides stay separate.
# Like the OPF and `simplify_network`, this invents no small penalty impedance
# for a short; they impose `V_from == V_to` / merge the nodes. The OPF fuses only
# exactly-zero rows, conductor by conductor; the whole-line `line_z_ohm` cutoff
# is specific to admittance assembly. Assembling a large finite `1/z` admittance
# instead would disagree with that model and inject a conditioning error, so we
# alias instead.
#
# This module is intentionally free of any JuMP dependency (it lives in the core
# package, not the OPF extension).


# ── negligible-impedance cutoffs: `YbusCutoffs` (io/transformer_leakage.jl) ──
const _Node = Tuple{String,String}

# Switch state from the BMOPF field `open_switch`, the field the OPF,
# `simplify_network` and `connectivity_analysis` read. An absent field means
# closed (their default too). A value other than `true`/`false` is rejected
# rather than read as closed, so a malformed state cannot silently fuse nodes.
function _ybus_switch_is_open(sid, sw)
    v = get(sw, "open_switch", false)
    v isa Bool || throw(ArgumentError(
        "switch $(repr(sid)): open_switch must be true or false, got $(repr(v))"))
    return v
end

# ── node index ───────────────────────────────────────────────────────────────

"""
    _YbusIndex

Deterministic integer ordering over the network's electrical nodes.

Fields:
- `nodes`  — `Vector{_Node}`, one canonical `(bus, terminal)` per system node,
             in row/column order of `Y`.
- `of`     — `Dict{_Node,Int}` mapping EVERY `(bus, terminal)` (including aliased
             and grounded ones) to its system node index, or `0` for the earth
             reference. Aliased terminals share one index.
"""
struct _YbusIndex
    nodes::Vector{_Node}
    of::Dict{_Node,Int}
end

# Series impedance (Ω) matrix of a line as complex, in core (no OPF-ext dep).
# Returns (Z::Matrix{ComplexF64}, n) or (nothing, 0) when the line has no
# impedance source (no inline matrices and a missing or unknown linecode).
#
# R and X must have identical square dimensions and the length must be finite
# and nonnegative, as the OPF requires (`_line_z_matrix`/`_validate_line_z`):
# `complex.(R, X)` would otherwise broadcast a 1×1 X across a wider R and
# return a wrong but invertible impedance.
function _line_z_complex(line::Dict{String,Any}, linecodes::AbstractDict)
    if _line_has_inline_z(line)
        R = _pattern_keys_to_matrix(line, "R_series_")
        X = _pattern_keys_to_matrix(line, "X_series_")
        R === nothing && X === nothing && return (nothing, 0)
        R === nothing && (R = zeros(size(X)...))
        X === nothing && (X = zeros(size(R)...))
        _check_line_rx(R, X)
        return (complex.(R, X), size(R, 1))
    end
    lcid = get(line, "linecode", nothing)
    lcid === nothing && return (nothing, 0)
    lc = get(linecodes, lcid, nothing)
    lc === nothing && return (nothing, 0)
    R = _linecode_matrix(lc, :R_series_)
    X = _linecode_matrix(lc, :X_series_)
    R === nothing && X === nothing && return (nothing, 0)
    R === nothing && (R = zeros(size(X)...))
    X === nothing && (X = zeros(size(R)...))
    _check_line_rx(R, X)
    len = _line_length_m(line)
    isfinite(len) && len >= 0 || throw(ArgumentError(
        "Line length must be finite and nonnegative (got $len)."))
    (complex.(R .* len, X .* len), size(R, 1))
end

# A matrix of a line code, read once per analysis run although many lines share
# the code. Read-only for callers.
_linecode_matrix(lc, prefix::Symbol) =
    _memoized(() -> _pattern_keys_to_matrix(lc, String(prefix)), prefix, lc)

function _check_line_rx(R, X)
    size(R) == size(X) && size(R, 1) == size(R, 2) || throw(ArgumentError(
        "Line resistance and reactance matrices must be square and have " *
        "identical dimensions (got $(size(R)) and $(size(X)))."))
    all(isfinite, R) && all(isfinite, X) || throw(ArgumentError(
        "Line resistance and reactance matrices must be finite."))
    nothing
end

# Conductors of a line whose series-impedance row is exactly zero: ideal
# conductors, which the OPF turns into voltage equalities (`branch.jl`, checked
# by `E.INT.IDEAL_LOOP`) rather than KVL rows. Ybus assembly aliases their two
# end terminals, as it does for a closed switch, and inverts only the remaining
# block. The column must be zero too: otherwise the ideal conductor's current
# still drives a voltage drop on another conductor, and no admittance block
# exists for the line.
function _line_ideal_conductors(Z::AbstractMatrix, line_id="<line>")
    n = size(Z, 1)
    ideal = [k for k in 1:n if all(iszero, @view Z[k, :])]
    for k in ideal
        all(iszero, @view Z[:, k]) || throw(ArgumentError(
            "Line $(repr(line_id)): conductor $k has a zero series-impedance row " *
            "but a nonzero column, so its current still couples into other " *
            "conductors; the line has no admittance form."))
    end
    ideal
end

# Leading n×n block of a sparse-keyed matrix, zero-padded: an omitted entry is
# zero, exactly as the OPF stamp reads it (`_stamp_shunt!`).
function _zero_padded_block(M, n::Int)
    out = zeros(eltype(M), n, n)
    r = min(n, size(M, 1)); c = min(n, size(M, 2))
    out[1:r, 1:c] .= M[1:r, 1:c]
    out
end

# π-shunt admittance (S) of a line, from- and to-side, as complex or nothing.
# G and B may be declared with different extents (sparse keys); both are
# zero-padded to the larger one.
function _line_shunt_complex(line::Dict{String,Any}, linecodes::AbstractDict)
    function _cx(G, B)
        G === nothing && B === nothing && return nothing
        n = max(G === nothing ? 0 : size(G, 1), B === nothing ? 0 : size(B, 1))
        _all_finite(G) && _all_finite(B) || throw(ArgumentError(
            "Line shunt conductance and susceptance matrices must be finite."))
        complex.(G === nothing ? zeros(n, n) : _zero_padded_block(G, n),
                 B === nothing ? zeros(n, n) : _zero_padded_block(B, n))
    end
    if _line_has_inline_z(line)
        Yfr = _cx(_pattern_keys_to_matrix(line, "G_from_"), _pattern_keys_to_matrix(line, "B_from_"))
        Yto = _cx(_pattern_keys_to_matrix(line, "G_to_"),   _pattern_keys_to_matrix(line, "B_to_"))
        return (Yfr, Yto)
    end
    lcid = get(line, "linecode", nothing)
    lcid === nothing && return (nothing, nothing)
    lc = get(linecodes, lcid, nothing)
    lc === nothing && return (nothing, nothing)
    len = _line_length_m(line)
    scale(M) = M === nothing ? nothing : M .* len
    Yfr = _cx(scale(_linecode_matrix(lc, :G_from_)), scale(_linecode_matrix(lc, :B_from_)))
    Yto = _cx(scale(_linecode_matrix(lc, :G_to_)),   scale(_linecode_matrix(lc, :B_to_)))
    (Yfr, Yto)
end

# ── rows of Y from the tables ────────────────────────────────────────────────

# The transformers of a network as records, with the buses they connect to. The
# transformer equations and their checks read these. A caller that has the `case` passes
# it: its own records say more than the columns, which hold no faulty field.
struct _TransformerRecords
    net::Dict{String,Any}
    bus_row::Dict{String,Int32}
end

function _TransformerRecords(t::NetworkTables, case=nothing)
    net = Dict{String,Any}("transformer" => case === nothing ? _write_transformers(t) :
                               get(() -> Dict{String,Any}(), case, "transformer"))
    haskey(t.document, "terminal_conventions") &&
        (net["terminal_conventions"] = t.document["terminal_conventions"])
    bus_row = Dict{String,Int32}()
    buses = net["bus"] = Dict{String,Any}()
    for b in Iterators.flatten((t.transformer.bus_from, t.transformer.bus_to, t.winding.bus))
        bus_row[t.bus.id[b]] = b
        buses[t.bus.id[b]] = case === nothing ?
            _write_terminals!(Dict{String,Any}(), t.node, bus_nodes(t, b)) : case["bus"][t.bus.id[b]]
    end
    _TransformerRecords(net, bus_row)
end

# The node-table row of a `(bus, terminal)` pair of a transformer.
_node_number(t::NetworkTables, x::_TransformerRecords, (bus, terminal)) =
    _find_node(t.node.terminal, bus_nodes(t, x.bus_row[bus]), terminal)

# Which row of the impedance table a line uses, and the length that scales it.
# An inline matrix is the total of the section. Row 0: no impedance source.
function _line_impedance(t::NetworkTables, i)
    t.line.inline[i] == 0 || return t.line.inline[i], 1.0
    len = isdeclared(t.line.length[i]) ? t.line.length[i] : 1.0
    isfinite(len) && len >= 0 || throw(ArgumentError(
        "Line $(repr(t.line.id[i])): length must be finite and nonnegative (got $len)."))
    return t.line.linecode[i], len
end

# What lines need of one row of the impedance table, worked out once however many
# lines share it. Series values are for a length of one.
struct _LineBlock
    z_norm::Float64
    ideal::Vector{Int}
    ys::Matrix{ComplexF64}
    y_from::Matrix{ComplexF64}
    y_to::Matrix{ComplexF64}
end

function _LineBlock(z::ImpedanceTable, row, line_id)
    R, X = z.R_series[row], z.X_series[row]
    isempty(R) && isempty(X) && throw(ArgumentError(_no_impedance_message(line_id)))
    n = max(size(R, 1), size(X, 1))
    isempty(R) || isempty(X) || _check_line_rx(R, X)
    Z = _complex_block(R, X, n)
    ideal = _line_ideal_conductors(Z, line_id)
    _LineBlock(norm(Z), ideal, _series_admittance(Z, ideal),
               _complex_block(z.G_from[row], z.B_from[row], n),
               _complex_block(z.G_to[row], z.B_to[row], n))
end

# Leading n×n block of `re + im·j`; an absent matrix or entry is zero.
_complex_block(re, im, n) = complex.(_zero_padded_block(re, n), _zero_padded_block(im, n))

_no_impedance_message(line_id) =
    "Line $(repr(line_id)): no impedance source (missing or unknown linecode, " *
    "or no series matrices). Declare an exact zero impedance explicitly " *
    "for an ideal line (validation reports E.INT.UNKNOWN_LINECODE)."

# The block of each impedance row that a line uses.
function _line_blocks(t::NetworkTables)
    blocks = Vector{Union{Nothing,_LineBlock}}(nothing, _nrows(t.impedance))
    for i in eachindex(t.line.id)
        row, _ = _line_impedance(t, i)
        row == 0 && throw(ArgumentError(_no_impedance_message(t.line.id[i])))
        blocks[row] === nothing && (blocks[row] = _LineBlock(t.impedance, row, t.line.id[i]))
    end
    return blocks
end

# Conductors of a line that join their two terminals instead of having an
# admittance: all of them on a line below the cutoff or of zero length.
_joined_conductors(b::_LineBlock, len, cutoffs::YbusCutoffs) =
    len == 0 || b.z_norm * len < cutoffs.line_z_ohm ? axes(b.ys, 1) : b.ideal

"""
    _YbusRows

The row of `Y` of every node: `of_node[n]` is the row of node `n` of the node
table, or 0 for a node at earth potential, and `node[r]` is the node that names
row `r`, the first of those that share it.
"""
struct _YbusRows
    of_node::Vector{Int32}
    node::Vector{Int32}
end

# Nodes by bus row and terminal name.
function _name_order(t::NetworkTables)
    order = collect(Int32, eachindex(t.node.terminal))
    for b in eachindex(t.bus.id)
        sort!(view(order, bus_nodes(t, b)); by=n -> t.node.terminal[n]::String)
    end
    return order
end

# Union-find over places in the name order; the first place represents a group,
# so the labels do not depend on the order of the elements.
function _place_root(parent, i)
    while parent[i] != i
        parent[i] = parent[parent[i]]
        i = parent[i]
    end
    return i
end

# Whether the two were in different groups.
function _join!(parent, a, b)
    ra, rb = _place_root(parent, a), _place_root(parent, b)
    ra < rb ? (parent[rb] = ra) : (parent[ra] = rb)
    return ra != rb
end

"""
    _ybus_rows(t, xfmrs, blocks; cutoffs, alias_switches=true) -> _YbusRows

Assign the rows of the passive Ybus. Grounded terminals get row 0; closed
switches, negligible lines and ideal conductors give their two terminals one row.

`alias_switches=false` keeps the terminals of closed switches apart, for
`ybus_augmented(...; switches=:constrain)`, which ties them with constraint rows
and so has the switch currents as unknowns. `drop_earth=false` gives grounded
terminals rows as well, for a balance that includes the current from earth.
"""
function _ybus_rows(t::NetworkTables, xfmrs::_TransformerRecords, blocks;
                    cutoffs::YbusCutoffs, alias_switches::Bool=true, drop_earth::Bool=true)
    order = _name_order(t)
    place = invperm(order)
    parent = collect(Int32, eachindex(order))
    join!(a, b) = _join!(parent, place[a], place[b])

    if alias_switches
        for i in eachindex(t.switch.id)
            t.switch.open_switch[i] === true && continue
            foreach(join!, t.switch.terminal_map_from[i], t.switch.terminal_map_to[i])
        end
    end
    for i in eachindex(t.line.id)
        row, len = _line_impedance(t, i)
        block = blocks[row]::_LineBlock
        from, to = t.line.terminal_map_from[i], t.line.terminal_map_to[i]
        for k in _joined_conductors(block, len, cutoffs)
            k <= min(length(from), length(to)) && join!(from[k], to[k])
        end
    end
    for (a, b) in _transformer_bonds(xfmrs.net)
        join!(_node_number(t, xfmrs, a), _node_number(t, xfmrs, b))
    end

    # Grounding is a property of the whole joined group: a terminal joined to a
    # grounded one is itself at earth.
    earthed = falses(length(order))
    drop_earth && for n in _ybus_earthed(t, xfmrs)
        earthed[_place_root(parent, place[n])] = true
    end
    of_node = zeros(Int32, length(order))
    node = Int32[]
    for i in eachindex(order)
        root = _place_root(parent, i)
        earthed[root] && continue
        root == i && push!(node, order[i])      # a root comes first in its group
        of_node[order[i]] = root == i ? length(node) : of_node[order[root]]
    end
    return _YbusRows(of_node, node)
end

# Nodes at earth potential in the passive Ybus: the perfectly grounded terminals,
# and transformer neutrals grounded through an explicit zero impedance, which is
# the same exact V = 0 tie made inside the unit.
#
# Unlike the OPF extension's `_grounded_terminals`, this deliberately does NOT
# auto-ground voltage-source-bus neutrals: whether such a neutral is earthed
# depends on the actual grounding element (a grounding reactor is imported as a
# finite shunt, not a perfect ground), and the "explicit neutral" convention
# keeps every non-perfectly-grounded neutral as its own node. A voltage source
# is a boundary injection, not part of the passive admittance, so it neither
# grounds a node nor stamps into `Y`.
_ybus_earthed(t::NetworkTables, xfmrs::_TransformerRecords) = Iterators.flatten((
    findall(t.node.grounded),
    (_node_number(t, xfmrs, node) for node in _transformer_solid_neutral_terminals(xfmrs.net))))

# Pairs of terminals that a regulator joins with a conductor. Autotransformers
# have a shared reference bushing, unlike an isolated YY unit. The common phase of
# a finite open-delta bank is a copper through-wire, independently of its taps and
# leakage. The native OPF imposes the same bonds.
function _transformer_bonds(net)
    bonds = Tuple{_Node,_Node}[]
    labels = _neutral_labels(net)
    for (tid, x) in get(net["transformer"], "single_phase_autotransformer", Dict())
        _check_regulator_earth_reference(net, tid, x, labels)
        bond = _autotransformer_bond(x; neutral_labels=_xfmr_neutral_labels(net))
        bond === nothing || push!(bonds, bond)
    end
    for x in values(get(net["transformer"], "open_delta_regulator", Dict()))
        push!(bonds, _open_delta_bond(x; neutral_labels=labels))
    end
    return bonds
end

# Exact galvanic bond shared by native equations and passive node assembly.
function _open_delta_bond(x; neutral_labels=nothing)
    pairs=get(Dict("ABBC"=>((1,2),(2,3)),"BCAC"=>((2,3),(1,3)),
                   "CABA"=>((3,1),(2,1))),uppercase(strip(string(get(x,"connection","")))),nothing)
    pairs===nothing && throw(ArgumentError("invalid open-delta connection"))
    shared=only(intersect(pairs[1],pairs[2]))
    a=string.(x["terminal_map_from"]);b=string.(x["terminal_map_to"])
    pa=neutral_labels===nothing ? _phase_positions(a) : _phase_positions(a,neutral_labels)
    pb=neutral_labels===nothing ? _phase_positions(b) : _phase_positions(b,neutral_labels)
    length(pa)==3 && length(pb)==3 || throw(ArgumentError("open-delta requires three phases on both sides"))
    ((string(x["bus_from"]),a[pa[shared]]),(string(x["bus_to"]),b[pb[shared]]))
end

# ── primitive blocks ─────────────────────────────────────────────────────────

# Each primitive returns (nodes::Vector{_Node}, Y::Matrix{ComplexF64}) in the
# shared convention: I_into = Y · V_to_ground.

# Line: nominal Π model over [from terminals; to terminals].
#
# The impedance matrix and both terminal maps must have the same conductor
# count, as the OPF requires (`E.INT.LINE_DIM_MISMATCH`): truncating to the
# shorter one would drop conductors and mutual coupling and give a
# plausible-but-wrong block.
#
# An ideal conductor (zero series-impedance row, see `_line_ideal_conductors`) has
# no series admittance, so the block alone cannot describe it and it is refused.
function _line_yprim(line::Dict{String,Any}, linecodes::AbstractDict;
                     line_id=get(line, "id", "<line>"))
    Z, n = _line_z_complex(line, linecodes)
    (Z === nothing || n == 0) && return (_Node[], zeros(ComplexF64, 0, 0))
    bfr = get(line, "bus_from", ""); bto = get(line, "bus_to", "")
    tmf = string.(get(line, "terminal_map_from", String[]))
    tmt = string.(get(line, "terminal_map_to", String[]))
    _check_line_maps(line_id, n, length(tmf), length(tmt))
    ideal = _line_ideal_conductors(Z, line_id)
    isempty(ideal) || throw(ArgumentError(
        "Line $(repr(line_id)): conductor(s) $(ideal) have zero series impedance " *
        "(ideal conductors), which have no admittance form; `ybus_passive` " *
        "aliases their end terminals instead."))
    ys = _series_admittance(Z, ideal)
    # Sparse shunt declarations are zero-padded to the conductor count.
    y_fr, y_to = map(_line_shunt_complex(line, linecodes)) do M
        M === nothing ? zeros(ComplexF64, n, n) : _zero_padded_block(M, n)
    end
    nodes = vcat([(bfr, t) for t in tmf], [(bto, t) for t in tmt])
    (nodes, [ys .+ y_fr  -ys; -ys  ys .+ y_to])
end

function _check_line_maps(line_id, n, n_from, n_to)
    n_from == n && n_to == n || throw(ArgumentError(
        "Line $(repr(line_id)): impedance matrix is $(n)×$(n) but the terminal " *
        "maps have lengths ($n_from, $n_to); there is no " *
        "meaningful truncation (validation reports E.INT.LINE_DIM_MISMATCH)."))
end

# Inverse of the block of `Z` without the ideal conductors, whose rows stay zero.
function _series_admittance(Z::AbstractMatrix, ideal)
    keep = setdiff(axes(Z, 1), ideal)
    ys = zeros(ComplexF64, size(Z))
    ys[keep, keep] = inv(Z[keep, keep])
    ys
end

"""
    line_yprim(line, linecodes) -> (nodes, Y)

Return one line's nominal-Π primitive admittance block in the same convention as
[`ybus_passive`](@ref): `I_into = Y * V_to_ground`, with positive terminal
currents flowing from the bus into the line. `nodes` lists the from-side
terminals followed by the to-side terminals; `Y` is SI siemens and symmetric
under `transpose` (not conjugate transpose).

This public element-level seam is useful for branch-current and branch-power
measurements without reconstructing a branch model from a network Ybus.  It
uses the same linecode, dimension, and shunt-stamping rules as `ybus_passive`
and the OPF branch formulation: a line whose impedance matrix and terminal maps
differ in size raises an `ArgumentError`, as does a line with an ideal
(zero-row) conductor, which has no admittance form on its own.
"""
line_yprim(line::Dict{String,Any}, linecodes::AbstractDict) = _line_yprim(line, linecodes)

# Shunt: admittance matrix Y = G + jB over the single bus's terminals.
# G and B are sparse-keyed and may have different extents (a shunt may declare
# only `G_1_1` and a full `B`). Each is read entry by entry over the terminal
# map, an omitted entry being zero and an entry beyond the map ignored, exactly
# as the OPF injector reads them (`_shunt_current!`).
function _shunt_yprim(shunt::Dict{String,Any})
    G = _pattern_keys_to_matrix(shunt, "G_")
    B = _pattern_keys_to_matrix(shunt, "B_")
    G === nothing && B === nothing && return (_Node[], zeros(ComplexF64, 0, 0))
    bus = get(shunt, "bus", "")
    tm  = string.(get(shunt, "terminal_map", String[]))
    n = length(tm)
    Y = complex.(G === nothing ? zeros(n, n) : _zero_padded_block(G, n),
                 B === nothing ? zeros(n, n) : _zero_padded_block(B, n))
    ([(bus, t) for t in tm], Y)
end

# Capacitor: pure susceptance block jB from _cap_bmatrix. Pass the case's
# `_cap_neutral_labels(net)` so a WYE bank finds a declared neutral.
function _capacitor_yprim(cap::Dict{String,Any}; neutral_labels=nothing, name=nothing)
    tm, B = _cap_bmatrix(cap; neutral_labels, name)
    isempty(tm) && return (_Node[], zeros(ComplexF64, 0, 0))
    bus = get(cap, "bus", "")
    ([(bus, string(t)) for t in tm], ComplexF64.(0.0, B))
end

# ── assembly ─────────────────────────────────────────────────────────────────

"""
    YbusResult

System nodal admittance matrix and its node ordering.

Fields:
- `Y`     — `SparseMatrixCSC{ComplexF64,Int}`, SI siemens, `I = Y·V` with `V`
            node-to-earth. Symmetric for a reciprocal network (`Y ≈ transpose(Y)`).
- `nodes` — `Vector{Tuple{String,String}}` of `(bus_id, terminal_name)`, in
            row/column order of `Y`.
- `index` — `Dict{Tuple{String,String},Int}` from any `(bus, terminal)` to its
            row (`0` = earth reference; aliased terminals share a row).
"""
struct YbusResult
    Y::SparseMatrixCSC{ComplexF64,Int}
    nodes::Vector{_Node}
    index::Dict{_Node,Int}
end

Base.show(io::IO, r::YbusResult) =
    print(io, "YbusResult($(length(r.nodes)) nodes, $(nnz(r.Y)) nonzeros)")

# Add the block `Y` between the given rows to the COO accumulators. Row 0 is the
# earth reference: its equation is not kept, and its zero voltage adds nothing.
function _scatter!(I, J, V, rows, Y)
    for (b, col) in enumerate(rows), (a, row) in enumerate(rows)
        _stamp!(I, J, V, row, col, Y[a, b])
    end
end

function _stamp!(I, J, V, row, col, y::ComplexF64)
    (row == 0 || col == 0 || iszero(y)) && return
    push!(I, row); push!(J, col); push!(V, y)
    return
end

"""
    ybus_passive(net; cutoffs=YbusCutoffs()) -> YbusResult

Assemble the **passive** system nodal admittance matrix from the network's
lines, shunts, capacitors, and transformers. Loads, generators, and IBRs (the
nonlinear current-injecting elements) are NOT included — this is the linear,
voltage-invariant network. Voltage sources contribute no admittance (they are
ideal in the BMOPF model) and set the boundary, not the matrix.

SI siemens, full multiphase, referenced to earth. Closed switches and lines
below `cutoffs.line_z_ohm` (see [`YbusCutoffs`](@ref)) are node-aliased (not
stamped). See the
module header for the sign/symmetry convention.

A switch is closed unless its `open_switch` field is `true` (an absent field
means closed); an `open_switch` that is not a `Bool` raises an `ArgumentError`.
An open switch is neither aliased nor stamped, so the nodes on its two sides
stay separate. A retained terminal with no remaining stamped admittance has an
all-zero row (a singular `Y`). Local shunts can give an isolated terminal a
nonzero row, so isolation alone does not imply a singular `Y`.
[`connectivity_analysis`](@ref) reports open-switch
endpoints without a closed path to a source as `open_switch_isolated_buses`.

A line, switch, shunt, capacitor or transformer that names a bus or terminal the
case does not declare raises an `ArgumentError`; it is not read as earth.

Transformers requiring a border (effective leakage at/below `cutoffs.xfmr_z_ohm`)
raise `ArgumentError`. Use `ybus_augmented` for the supported winding domains;
a shunt-only primitive is not a complete network element.
"""
function ybus_passive(net::Dict{String,Any}; cutoffs::YbusCutoffs=YbusCutoffs(),
                      config=nothing)::YbusResult
    cutoffs = _ybus_cutoffs(cutoffs, config, :ybus_passive)
    system = _PassiveSystem(net; cutoffs)
    idx = _named_rows(system.tables, system.rows)
    YbusResult(_passive_matrix(system), idx.nodes, idx.of)
end

# The same matrix from tables, as `(; Y, rows)` with a `_YbusRows`: no names, which
# would take more memory than the matrix. Internal, like the tables.
function ybus_passive(t::NetworkTables; cutoffs::YbusCutoffs=YbusCutoffs())
    system = _PassiveSystem(t; cutoffs)
    (; Y=_passive_matrix(system), rows=system.rows)
end

# The tables of the elements that make up the passive network. The case is read as
# it stands: its terminals are not renamed (normalization turns the integer 4 into
# "n"), because the caller looks rows up by name, and no time series is applied.
const _PASSIVE_COLLECTIONS =
    ("bus", "linecode", "line", "switch", "shunt", "capacitor", "transformer", "terminal_conventions")
# A fault in a field that the matrix does not depend on is no reason to refuse it. These are
# the limits, and the declared neutral of a bus. Of a transformer, only the connections are
# read: its equations take the record of the case and judge the fields that they use.
const _CONNECTION_FIELDS = (:id, :subtype, :bus_from, :bus_to, :terminal_map_from, :terminal_map_to,
                            :bus, :terminal_map, :winding_ptr)
const _NOT_PASSIVE_FIELDS = (String.(setdiff(fieldnames(BusTable), (:id, :node_ptr)))...,
    "i_max", "s_max", "va_diff_min", "va_diff_max", (:bus, "neutral_terminal"),
    ((kind, String(name)) for (kind, T) in ((:transformer, TransformerTable), (:n_winding, NWindingTable),
                                            (:winding, WindingTable))
                          for name in setdiff(fieldnames(T), _CONNECTION_FIELDS))...)
function _passive_tables(net::Dict{String,Any})
    _validate_nw_ybus_references(net)       # says more than the reader's own errors
    passive = Dict{String,Any}(k => net[k] for k in _PASSIVE_COLLECTIONS if haskey(net, k))
    _keep_used_linecodes!(passive)
    transformers = get(net, "transformer", nothing)
    transformers isa AbstractDict &&
        (passive["transformer"] = Dict{String,Any}(p for p in transformers if !(p.second isa AbstractDict && isempty(p.second))))
    _read_network(passive; unread=_NOT_PASSIVE_FIELDS)
end

# Leave out what no line reads: a line code that no line uses, and the line code and the
# length of a line that has its own matrices.
function _keep_used_linecodes!(net)
    codes, lines = get(net, "linecode", nothing), get(net, "line", nothing)
    codes isa AbstractDict && lines isa AbstractDict || return
    inline(line) = line isa AbstractDict && _line_has_inline_z(line)
    used = Set{Any}(get(line, "linecode", nothing) for line in values(lines)
                    if line isa AbstractDict && !inline(line))
    all(in(used), keys(codes)) || (net["linecode"] = filter(p -> p.first in used, codes))
    any(inline, values(lines)) || return
    net["line"] = Dict{String,Any}(id => inline(line) ? filter(p -> !(p.first in ("linecode", "length")), line) : line
                                   for (id, line) in lines)
    return
end

# A network with what its assembly needs, for the functions that add to the
# passive matrix.
struct _PassiveSystem
    tables::NetworkTables
    xfmrs::_TransformerRecords
    blocks::Vector{Union{Nothing,_LineBlock}}
    cutoffs::YbusCutoffs
    rows::_YbusRows
end

function _PassiveSystem(net::Dict{String,Any}; kw...)
    t = _passive_tables(net)
    _PassiveSystem(t, _TransformerRecords(t, net); kw...)
end
function _PassiveSystem(t::NetworkTables, xfmrs::_TransformerRecords=_TransformerRecords(t);
                        cutoffs::YbusCutoffs=YbusCutoffs(), alias_switches::Bool=true, drop_earth::Bool=true)
    _validate_nw_ybus_references(xfmrs.net)
    blocks = _line_blocks(t)
    rows = _ybus_rows(t, xfmrs, blocks; cutoffs, alias_switches, drop_earth)
    _PassiveSystem(t, xfmrs, blocks, cutoffs, rows)
end

function _passive_matrix(s::_PassiveSystem)
    I = Int[]; J = Int[]; V = ComplexF64[]
    _stamp_passive!(I, J, V, s)
    n = length(s.rows.node)
    sparse(I, J, V, n, n)
end

_node_name(t::NetworkTables, n)::_Node = (t.bus.id[t.node.bus[n]], t.node.terminal[n]::String)

# The rows by `(bus, terminal)` name.
_named_rows(t::NetworkTables, rows::_YbusRows) = _YbusIndex(
    [_node_name(t, n) for n in rows.node],
    Dict{_Node,Int}(_node_name(t, n) => r for (n, r) in enumerate(rows.of_node)))

# Stamp every passive element into the COO accumulators. Shared by ybus_passive,
# ybus_linearized (which adds the load admittances) and ybus_augmented (which skips
# the series part of the units it turns into ideal-coupling rows).
function _stamp_passive!(I, J, V, s::_PassiveSystem;
                         skip_transformers::Set{Tuple{String,String}}=Set{Tuple{String,String}}())
    of_node = s.rows.of_node
    _stamp_lines!(I, J, V, s.tables, s.blocks, s.cutoffs, of_node)
    _stamp_shunts!(I, J, V, s.tables, of_node)
    _stamp_transformers!(I, J, V, s, skip_transformers)
end

# Nominal Π model. The lines that join their terminals as a whole are in the rows
# already; an ideal conductor of another line has only its shunt part here.
function _stamp_lines!(I, J, V, t::NetworkTables, blocks, cutoffs::YbusCutoffs, of_node)
    for i in eachindex(t.line.id)
        row, len = _line_impedance(t, i)
        block = blocks[row]::_LineBlock
        block.z_norm * len < cutoffs.line_z_ohm && continue
        from, to = t.line.terminal_map_from[i], t.line.terminal_map_to[i]
        n = size(block.ys, 1)
        _check_line_maps(t.line.id[i], n, length(from), length(to))
        for b in 1:n, a in 1:n
            ys = len == 0 ? 0.0im : block.ys[a, b] / len
            fa, fb, ta, tb = of_node[from[a]], of_node[from[b]], of_node[to[a]], of_node[to[b]]
            _stamp!(I, J, V, fa, fb, ys + block.y_from[a, b] * len)
            _stamp!(I, J, V, ta, tb, ys + block.y_to[a, b] * len)
            _stamp!(I, J, V, fa, tb, -ys)
            _stamp!(I, J, V, ta, fb, -ys)
        end
    end
end

# G and B of a shunt are read entry by entry over the terminal map, an omitted
# entry being zero and an entry beyond the map ignored, as in the OPF injector.
function _stamp_shunts!(I, J, V, t::NetworkTables, of_node)
    entry(M, a, b) = a <= size(M, 1) && b <= size(M, 2) ? M[a, b] : 0.0
    for i in eachindex(t.shunt.id)
        nodes, G, B = t.shunt.terminal_map[i], t.shunt.G[i], t.shunt.B[i]
        for b in eachindex(nodes), a in eachindex(nodes)
            _stamp!(I, J, V, of_node[nodes[a]], of_node[nodes[b]], complex(entry(G, a, b), entry(B, a, b)))
        end
    end
    labels = _cap_neutral_labels(t.document)
    for (i, record) in enumerate(_write_records(t, :capacitor, t.capacitor))
        _, B = _cap_bmatrix(record; neutral_labels=labels, name=t.capacitor.id[i])
        _scatter!(I, J, V, view(of_node, t.capacitor.terminal_map[i]), im .* B)
    end
end

# Units in `skip` omit only the series part; their magnetizing and grounding
# branches remain.
function _stamp_transformers!(I, J, V, s::_PassiveSystem, skip)
    labels = _xfmr_neutral_labels(s.xfmrs.net)
    for (subtype, units) in s.xfmrs.net["transformer"], (id, x) in units
        nodes, Y = if (subtype, id) in skip
            _transformer_shunt_yprim(x, subtype; neutral_labels=labels)
        elseif subtype == "n_winding"
            nwinding_yprim(x; cutoffs=s.cutoffs)
        else
            transformer_yprim(x, subtype; cutoffs=s.cutoffs, neutral_labels=labels)
        end
        _scatter!(I, J, V, [s.rows.of_node[_node_number(s.tables, s.xfmrs, n)] for n in nodes], Y)
    end
end
