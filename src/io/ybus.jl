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
# Nodes.  A node is a `(bus_id, terminal_name)` pair. There are no integer node
# numbers in the data model, so `_ybus_nodes` assigns a deterministic integer
# ordering. Two classes of terminal do NOT get their own row:
#   • grounded terminals (bus `perfectly_grounded_terminals` and transformer
#     neutrals with an explicit zero grounding impedance; NOT source-bus
#     neutrals, see `_ybus_grounded_terminals`) collapse onto the earth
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
# package, not the OPF extension): it reads the same network Dict and reuses the
# core impedance/susceptance helpers (`_pattern_keys_to_matrix`, `_cap_bmatrix`,
# `transformer_yprim`).


# ── negligible-impedance cutoffs: `YbusCutoffs` (io/transformer_leakage.jl) ──
# ── union-find over terminals (node aliasing) ────────────────────────────────

const _Node = Tuple{String,String}

mutable struct _UF
    parent::Dict{_Node,_Node}
end
_UF() = _UF(Dict{_Node,_Node}())

function _uf_find(uf::_UF, x::_Node)
    haskey(uf.parent, x) || (uf.parent[x] = x)
    root = x
    while uf.parent[root] != root
        root = uf.parent[root]
    end
    # path compression
    while uf.parent[x] != root
        uf.parent[x], x = root, uf.parent[x]
    end
    root
end

function _uf_union!(uf::_UF, a::_Node, b::_Node)
    ra, rb = _uf_find(uf, a), _uf_find(uf, b)
    ra == rb && return
    # Deterministic representative: smaller (bus, terminal) wins, so the choice
    # of node label is independent of insertion order.
    ra < rb ? (uf.parent[rb] = ra) : (uf.parent[ra] = rb)
end

# Earth-reference terminals for the passive Ybus: the terminals a bus
# declares `perfectly_grounded_terminals`, and transformer neutrals grounded
# through an explicit zero neutral impedance. These are exact `V = 0` ties to earth
# and collapse onto the reference (they get no matrix row).
#
# Unlike the OPF extension's `_grounded_terminals`, this deliberately does NOT
# auto-ground voltage-source-bus neutrals: whether such a neutral is earthed
# depends on the actual grounding element (a grounding reactor is imported as a
# finite shunt, not a perfect ground), and the "explicit neutral" convention
# keeps every non-perfectly-grounded neutral as its own node. A voltage source
# is a boundary injection, not part of the passive admittance, so it neither
# grounds a node nor stamps into `Y`.
function _ybus_grounded_terminals(net::Dict{String,Any})
    grounded = Set{_Node}()
    for (bid, bus) in get(net, "bus", Dict())
        for t in get(bus, "perfectly_grounded_terminals", String[])
            push!(grounded, (bid, string(t)))
        end
    end
    # A transformer neutral grounded through an explicit zero impedance
    # (`r/x_neutral_* = 0`) is the same exact V = 0 tie, made inside the unit.
    union!(grounded, _transformer_solid_neutral_terminals(net))
    grounded
end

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
    R = _pattern_keys_to_matrix(lc, "R_series_")
    X = _pattern_keys_to_matrix(lc, "X_series_")
    R === nothing && X === nothing && return (nothing, 0)
    R === nothing && (R = zeros(size(X)...))
    X === nothing && (X = zeros(size(R)...))
    _check_line_rx(R, X)
    len = _line_length_m(line)
    isfinite(len) && len >= 0 || throw(ArgumentError(
        "Line length must be finite and nonnegative (got $len)."))
    (complex.(R .* len, X .* len), size(R, 1))
end

function _check_line_rx(R, X)
    size(R) == size(X) && size(R, 1) == size(R, 2) || throw(ArgumentError(
        "Line resistance and reactance matrices must be square and have " *
        "identical dimensions (got $(size(R)) and $(size(X)))."))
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
    Yfr = _cx(scale(_pattern_keys_to_matrix(lc, "G_from_")), scale(_pattern_keys_to_matrix(lc, "B_from_")))
    Yto = _cx(scale(_pattern_keys_to_matrix(lc, "G_to_")),   scale(_pattern_keys_to_matrix(lc, "B_to_")))
    (Yfr, Yto)
end

# Is this line a unity zero-impedance coupling (should be aliased, not stamped)?
function _line_is_negligible(Z, cutoffs::YbusCutoffs)
    Z === nothing && return false
    norm(Z) < cutoffs.line_z_ohm
end

"""
    _ybus_nodes(net; cutoffs=YbusCutoffs(), alias_switches=true) -> _YbusIndex

Assign the deterministic integer node ordering for `net`'s Ybus. Grounded
terminals map to the earth reference (index `0`); closed switches, negligible-Z
lines alias their terminal pairs onto
a shared node. A switch is closed unless its `open_switch` field is `true`; open
switches alias nothing.

`alias_switches=false` keeps closed-switch terminals as distinct nodes — used by
`ybus_augmented(...; switches=:constrain)`, which ties them with explicit
constraint rows instead (yielding the switch currents as solution unknowns).
"""
function _ybus_nodes(net::Dict{String,Any}; cutoffs::YbusCutoffs=YbusCutoffs(),
                     alias_switches::Bool=true)
    _validate_nw_ybus_references(net)
    linecodes = get(net, "linecode", Dict())

    # 1. every declared (bus, terminal)
    all_nodes = _Node[]
    for (bid, bus) in get(net, "bus", Dict())
        for t in get(bus, "terminal_names", String[])
            push!(all_nodes, (bid, string(t)))
        end
    end

    uf = _UF()
    for n in all_nodes
        _uf_find(uf, n)   # register
    end

    # 2. alias closed switches (skipped when they become constraint rows)
    if alias_switches
        for (sid, sw) in get(net, "switch", Dict())
            _ybus_switch_is_open(sid, sw) && continue
            bfr = get(sw, "bus_from", ""); bto = get(sw, "bus_to", "")
            tmf = string.(get(sw, "terminal_map_from", String[]))
            tmt = string.(get(sw, "terminal_map_to", String[]))
            for k in 1:min(length(tmf), length(tmt))
                _uf_union!(uf, (bfr, tmf[k]), (bto, tmt[k]))
            end
        end
    end

    # 3. alias negligible-impedance lines (unity coupling), and the ideal
    #    (zero-row) conductors of the other lines
    for (lid, ln) in get(net, "line", Dict())
        Z, _ = _line_z_complex(ln, linecodes)
        Z === nothing && continue
        bfr = get(ln, "bus_from", ""); bto = get(ln, "bus_to", "")
        tmf = string.(get(ln, "terminal_map_from", String[]))
        tmt = string.(get(ln, "terminal_map_to", String[]))
        ks = _line_is_negligible(Z, cutoffs) ?
            (1:min(length(tmf), length(tmt))) : _line_ideal_conductors(Z, lid)
        for k in ks
            k <= min(length(tmf), length(tmt)) || continue
            _uf_union!(uf, (bfr, tmf[k]), (bto, tmt[k]))
        end
    end

    # Autotransformers have a shared reference bushing, unlike isolated YY.
    for (tid,x) in get(get(net,"transformer",Dict()),"single_phase_autotransformer",Dict())
        _check_regulator_earth_reference(net,tid,x,_neutral_labels(net))
        bond = _autotransformer_bond(x; neutral_labels=_xfmr_neutral_labels(net))
        bond === nothing || _uf_union!(uf,bond...)
    end

    # The common phase of a finite open-delta bank is a copper through-wire,
    # independently of its taps/leakage. The native OPF imposes this same bond.
    for x in values(get(get(net,"transformer",Dict()),"open_delta_regulator",Dict()))
        a,b=_open_delta_bond(x;neutral_labels=_neutral_labels(net))
        _uf_union!(uf,a,b)
    end

    # 5. collapse grounded terminals onto the earth reference. Grounding is a
    #    property of the whole aliased GROUP: a terminal fused (via a closed
    #    switch / negligible-Z line / 1:1 ideal transformer) with a perfectly
    #    grounded terminal is itself at earth — so membership is checked on the
    #    group representative, not just the terminal itself.
    grounded = _ybus_grounded_terminals(net)
    grounded_reps = Set{_Node}(_uf_find(uf, g) for g in grounded)

    # 6. assign integer indices to the surviving representative nodes
    reps = Dict{_Node,Int}()   # representative -> index
    ordered = _Node[]
    of = Dict{_Node,Int}()
    # Deterministic node order: sort terminals, index by representative.
    for n in sort(all_nodes)
        r = _uf_find(uf, n)
        if r in grounded_reps
            of[n] = 0
            continue
        end
        idx = get(reps, r, 0)
        if idx == 0
            push!(ordered, r)
            idx = length(ordered)
            reps[r] = idx
        end
        of[n] = idx
    end
    _YbusIndex(ordered, of)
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
# An ideal conductor (zero series-impedance row, see `_line_ideal_conductors`)
# has no series admittance. With `allow_ideal=true` (network assembly, which
# aliases the conductor's end terminals in the node index) its series rows are
# left empty and only its shunt terms are stamped; otherwise it is refused,
# since the returned block alone would describe an open conductor.
function _line_yprim(line::Dict{String,Any}, linecodes::AbstractDict;
                     allow_ideal::Bool=false, line_id=get(line, "id", "<line>"))
    Z, nz = _line_z_complex(line, linecodes)
    (Z === nothing || nz == 0) && return (_Node[], zeros(ComplexF64, 0, 0))
    bfr = get(line, "bus_from", ""); bto = get(line, "bus_to", "")
    tmf = string.(get(line, "terminal_map_from", String[]))
    tmt = string.(get(line, "terminal_map_to", String[]))
    length(tmf) == nz && length(tmt) == nz || throw(ArgumentError(
        "Line $(repr(line_id)): impedance matrix is $(nz)×$(nz) but the terminal " *
        "maps have lengths ($(length(tmf)), $(length(tmt))); there is no " *
        "meaningful truncation (validation reports E.INT.LINE_DIM_MISMATCH)."))
    n = nz
    ideal = _line_ideal_conductors(Z, line_id)
    isempty(ideal) || allow_ideal || throw(ArgumentError(
        "Line $(repr(line_id)): conductor(s) $(ideal) have zero series impedance " *
        "(ideal conductors), which have no admittance form; `ybus_passive` " *
        "aliases their end terminals instead."))
    keep = setdiff(1:n, ideal)
    ys = zeros(ComplexF64, n, n)
    ys[keep, keep] .= inv(Z[keep, keep])           # series admittance (S)
    Yfr, Yto = _line_shunt_complex(line, linecodes)
    # Sparse shunt declarations are zero-padded to the conductor count.
    trunc(M) = M === nothing ? zeros(ComplexF64, n, n) : ComplexF64.(_zero_padded_block(M, n))
    y_fr = trunc(Yfr); y_to = trunc(Yto)
    Y = zeros(ComplexF64, 2n, 2n)
    Y[1:n, 1:n]         .= ys .+ y_fr
    Y[n+1:2n, n+1:2n]   .= ys .+ y_to
    Y[1:n, n+1:2n]      .= .-ys
    Y[n+1:2n, 1:n]      .= .-ys
    nodes = vcat([(bfr, tmf[k]) for k in 1:n], [(bto, tmt[k]) for k in 1:n])
    (nodes, Y)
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

# Scatter a primitive block into the COO accumulators, dropping any row/column
# that resolves to the earth reference (index 0).
function _scatter!(I, J, V, blk_nodes, blk_Y, idx::_YbusIndex)
    m = length(blk_nodes)
    gi = [get(idx.of, blk_nodes[k], 0) for k in 1:m]
    for a in 1:m
        ga = gi[a]
        ga == 0 && continue                    # reference row — not kept
        for b in 1:m
            gb = gi[b]
            gb == 0 && continue                # V=0 column — contributes nothing
            y = blk_Y[a, b]
            iszero(y) && continue
            push!(I, ga); push!(J, gb); push!(V, y)
        end
    end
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

Transformers requiring a border (effective leakage at/below `cutoffs.xfmr_z_ohm`)
raise `ArgumentError`. Use `ybus_augmented` for the supported winding domains;
a shunt-only primitive is not a complete network element.
"""
function ybus_passive(net::Dict{String,Any}; cutoffs::YbusCutoffs=YbusCutoffs(),
                      config=nothing)::YbusResult
    cutoffs = _ybus_cutoffs(cutoffs, config, :ybus_passive)
    idx = _ybus_nodes(net; cutoffs)
    I = Int[]; J = Int[]; V = ComplexF64[]
    _stamp_passive!(I, J, V, net, idx, cutoffs)
    n = length(idx.nodes)
    YbusResult(sparse(I, J, V, n, n), idx.nodes, idx.of)
end

# Stamp every passive element (lines, shunts, capacitors, transformers) into the
# COO accumulators for node index `idx`. Shared by ybus_passive, ybus_linearized
# (which appends the load-admittance stamps on top) and ybus_augmented (which
# passes `skip_transformers` for the units promoted to ideal-coupling rows).
function _stamp_passive!(I, J, V, net::Dict{String,Any}, idx::_YbusIndex, cutoffs::YbusCutoffs;
                         skip_transformers::Set{Tuple{String,String}}=Set{Tuple{String,String}}())
    linecodes = get(net, "linecode", Dict())

    # lines (skip the negligible ones — they are aliased in the index)
    for (lid, ln) in get(net, "line", Dict())
        Z, _ = _line_z_complex(ln, linecodes)
        Z === nothing && throw(ArgumentError(
            "Line $(repr(lid)): no impedance source (missing or unknown linecode, " *
            "or no series matrices). Declare an exact zero impedance explicitly " *
            "for an ideal line (validation reports E.INT.UNKNOWN_LINECODE)."))
        _line_is_negligible(Z, cutoffs) && continue
        nodes, Y = _line_yprim(ln, linecodes; allow_ideal=true, line_id=lid)
        isempty(nodes) || _scatter!(I, J, V, nodes, Y, idx)
    end

    # shunts
    for (_, sh) in get(net, "shunt", Dict())
        nodes, Y = _shunt_yprim(sh)
        isempty(nodes) || _scatter!(I, J, V, nodes, Y, idx)
    end

    # capacitors
    nlabels = _cap_neutral_labels(net)
    for (cid, cp) in get(net, "capacitor", Dict())
        nodes, Y = _capacitor_yprim(cp; neutral_labels=nlabels, name=cid)
        isempty(nodes) || _scatter!(I, J, V, nodes, Y, idx)
    end

    # transformers (finite primitives, or shunts for explicitly bordered units)
    _scatter_transformers!(I, J, V, net, idx, cutoffs; skip=skip_transformers)
    return
end

# Stamp every transformer's finite contribution. Promoted units
# omit only the series part; their magnetizing and grounding branches remain.
function _scatter_transformers!(I, J, V, net, idx::_YbusIndex, cutoffs::YbusCutoffs;
                                skip::Set{Tuple{String,String}}=Set{Tuple{String,String}}())
    xfmrs = get(net, "transformer", Dict())
    xfmrs isa Dict || return
    nlabels = _xfmr_neutral_labels(net)
    for (subtype, sub) in xfmrs
        sub isa Dict && !isempty(sub) || continue
        for (xid, x) in sub
            promoted = (string(subtype), string(xid)) in skip
            nodes, Y = if promoted
                _transformer_shunt_yprim(x, subtype; neutral_labels=nlabels)
            elseif subtype == "n_winding"
                nwinding_yprim(x; cutoffs)
            else
                transformer_yprim(x, subtype; cutoffs, neutral_labels=nlabels)
            end
            isempty(nodes) || _scatter!(I, J, V, nodes, Y, idx)
        end
    end
end
