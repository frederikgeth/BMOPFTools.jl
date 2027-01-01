# io/nwinding.jl
#
# General n-winding transformer support — shared (non-OPF) helpers.
#
# This is a deliberately INDEPENDENT code path from the two-bus transformer
# subtypes (single_phase, center_tap, wye_delta, …). It reads only the
# winding-indexed `n_winding` data shape (`xfmr["windings"]` + `xfmr["x_sc"]`)
# and shares nothing with the `_xfmr_*` / `transformer_yprim` helpers. The OPF
# variable allocation and constraint builder live separately in
# `ext/BMOPFOpfExt/nwinding.jl`.
#
# Data shape (subtype "n_winding"):
#   windings   :: Vector of {bus, terminal_map, v_nom, connection, r_winding,
#                 delta_roll}
#   x_sc       :: Dict "i_j" => pairwise short-circuit reactance (Ω), i<j,
#                 ALL referred to winding-1's COIL base (see below).
#   s_rating, g_no_load, b_no_load (optional)
#
# Winding 1 is the reference. `connection` is "WYE" or "DELTA"; a WYE winding's
# `v_nom` is its line-to-neutral coil voltage and its terminal_map carries a
# neutral, while a DELTA winding's `v_nom` is its line-to-line coil voltage and
# it carries no neutral. `delta_roll` (±1, DELTA only) selects the coil rotation
# (vector group). OpenDSS has no single delta rotation: under its default
# `LeadLag=ANSI` winding 2 lags winding 1 by 30°, which is the forward rotation
# (+1) for a delta winding 2 (Yd1) and the backward one (−1) for a delta
# winding 1 (Dy1), as in the two-winding Yprim builders. Check the resulting
# clock with `transformer_phase_relation`.
#
# Impedance referral base. r_winding[k] and x_sc are in Ω on the per-winding COIL
# base `z_coil = n_ph · v_nom² / S_rating` — line-to-neutral for WYE (= V_LL²/S)
# and line-to-line for DELTA (= n_ph · V_LL²/S, i.e. n_ph× the naive V_LL²/S). The
# √3/coil-base factor lives entirely in `v_nom`, so the model formulas below are
# connection-agnostic: r_winding[k] is at winding k's own coil base (referred to
# winding 1 via /N_k²), and x_sc is at winding 1's coil base.

"""
    _nw_windings(xfmr) -> Vector{NamedTuple}

Return the ordered winding list of an `n_winding` transformer as
`(bus, terminal_map, v_nom, connection, r_winding)` named tuples. Reads only the
`windings` field — never `bus_from`/`bus_to`.
"""
function _nw_windings(xfmr::AbstractDict)
    raw = get(xfmr, "windings", nothing)
    raw isa AbstractVector || return NamedTuple[]
    out = NamedTuple[]
    for w in raw
        w isa AbstractDict || continue
        imx = get(w, "i_max", nothing)
        smx = get(w, "s_max", nothing)
        push!(out, (
            bus          = string(get(w, "bus", "")),
            terminal_map = Vector{String}(string.(get(w, "terminal_map", String[]))),
            v_nom        = Float64(get(w, "v_nom", 1.0)),        # JSON key: v_nom
            # A two-terminal winding is one coil whatever its configuration
            # (OpenDSS reads a one-phase delta winding as the coil between its
            # two nodes), so it is handled as a WYE coil.
            connection   = length(get(w, "terminal_map", String[])) == 2 ? "WYE" :
                           uppercase(string(get(w, "configuration", "WYE"))),  # JSON key: configuration
            r_winding    = Float64(get(w, "r_winding", 0.0)),
            delta_roll   = Int(get(w, "delta_roll", 1)),
            i_max        = imx isa Real ? Float64(imx) : nothing,  # optional per-winding current limit (A)
            s_max        = smx isa Real ? Float64(smx) : nothing,  # optional per-winding apparent-power rating (VA)
        ))
    end
    out
end

"""
    _check_nw_couplings(owner, xfmr)

Throw an `ArgumentError`, prefixed with `owner`, unless the couplings of an
`n_winding` transformer are stated in full. Two rules:

- `x_sc` holds exactly one finite reactance per winding pair, keyed `"i_j"` with
  `i < j`. An explicit `0.0` is a statement (an ideal coupling) and is accepted.
  An absent pair has no default, and an unexpected key such as `"2_1"` is
  refused, because ignoring it would leave its pair unstated.
- `delta_roll` of a `DELTA` winding, when given, is the integer +1 or −1. A
  two-terminal winding is one coil and has no rotation, so it is not checked.

The Ybus builders and the OPF and power-flow build both call this, so they
accept and refuse the same couplings. The lenient readers in this file do not:
the analysis passes use them on incomplete cases, which
`E.COMP.MISSING_REQUIRED` reports. A `windings` field that is not a list of at
least two objects is left to the caller's own checks.
"""
function _check_nw_couplings(owner::AbstractString, xfmr::AbstractDict)
    raw = get(xfmr, "windings", nothing)
    raw isa AbstractVector && length(raw) >= 2 && all(w -> w isa AbstractDict, raw) || return nothing
    for (k, w) in enumerate(raw)
        tm = get(w, "terminal_map", nothing)
        single_coil = tm isa AbstractVector && length(tm) == 2
        uppercase(string(get(w, "configuration", "WYE"))) == "DELTA" && !single_coil || continue
        roll = get(w, "delta_roll", 1)
        roll isa Integer && !(roll isa Bool) && roll in (-1, 1) || throw(ArgumentError(
            "$owner winding $k: delta_roll must be the integer +1 or -1, got $(repr(roll))."))
    end
    pairs = get(xfmr, "x_sc", nothing)
    pairs isa AbstractDict || throw(ArgumentError(
        "$owner: x_sc must give the short-circuit reactance of every winding pair in ohms, " *
        "got $(pairs === nothing ? "none" : repr(pairs)). Enter 0.0 for an ideal coupling."))
    expected = ["$(i)_$(j)" for i in eachindex(raw) for j in i+1:length(raw)]
    missing_pairs = filter(k -> !haskey(pairs, k), expected)
    unexpected = sort!([string(k) for k in keys(pairs) if !(k in expected)])
    problems = String[]
    isempty(missing_pairs) || push!(problems, "is missing $(join(repr.(missing_pairs), ", "))")
    isempty(unexpected) || push!(problems, "has unexpected $(join(repr.(unexpected), ", "))")
    isempty(problems) || throw(ArgumentError(
        "$owner: x_sc $(join(problems, " and ")). It needs one entry per winding pair, " *
        "keyed \"i_j\" with i < j; enter 0.0 for an ideal coupling."))
    for k in expected
        x = pairs[k]
        x isa Real && !(x isa Bool) && isfinite(x) || throw(ArgumentError(
            "$owner: x_sc[$(repr(k))] must be a finite reactance in ohms, got $(repr(x))."))
    end
    nothing
end

"""
    _nw_turns_ratios(xfmr) -> Vector{Float64}

Per-winding turns ratio `N_k = v_nom[k] / v_nom[1]` (so `N_1 == 1`). Winding 1 is
the reference. Independent of `_xfmr_turns_ratio`.
"""
function _nw_turns_ratios(xfmr::Dict{String,Any})::Vector{Float64}
    ws = _nw_windings(xfmr)
    isempty(ws) && return Float64[]
    v1 = ws[1].v_nom
    iszero(v1) ? fill(1.0, length(ws)) : [w.v_nom / v1 for w in ws]
end

"""
    _nw_phase_terminals(terminal_map) -> (phases, neutral)

Split a winding terminal map into its ordered phase terminals (`a`/`b`/`c`,
case-insensitive) and its single neutral terminal, or `nothing` if absent. The
neutral is a label the naming convention gives the neutral role
(`_is_convention_neutral`): `n`, or the grounded return `n_ref` that `from_dss`
writes for OpenDSS node 0. Any other label is in neither part;
[`_nw_native_map`](@ref) tells whether the map is fully read.

A two-terminal map, of any labels and either configuration, is one coil
oriented by terminal order: the first terminal is its dotted end and the
second its return. `["n","a"]` therefore returns `(["n"], "a")`, a
polarity-reversed coil, as OpenDSS reads `bus.4.1`, and `["a","5"]` is a coil
from phase `a` to the internal terminal `5` (one half of a zig-zag leg).
"""
function _nw_phase_terminals(terminal_map::Vector{String})
    length(terminal_map) == 2 && return ([terminal_map[1]], terminal_map[2])
    phases  = String[]
    neutral = nothing
    for t in terminal_map
        lt = lowercase(t)
        if lt in ("a", "b", "c")
            push!(phases, t)
        elseif _is_convention_neutral(t)
            neutral = t
        end
    end
    (phases, neutral)
end

"""
    _nw_native_map(terminal_map) -> Bool

Whether [`_nw_phase_terminals`](@ref) accounts for every terminal of the map:
a two-terminal (single-coil) map with any labels, or a longer map of
`a`/`b`/`c` phases and at most one neutral. The OPF and power-flow build and
the Ybus builders both refuse any other map, since the unread terminal would
be left out of the coils.
"""
function _nw_native_map(terminal_map::Vector{String})
    length(terminal_map) == 2 && return true
    phases, neutral = _nw_phase_terminals(terminal_map)
    length(phases) + (neutral === nothing ? 0 : 1) == length(terminal_map)
end

# The refusal text both builders share. This is a rule about labels: neither name
# is checked for grounding here. An `n_ref` its bus does not ground is solved as a
# floating neutral; `analyze` reports it as `E.INT.NO_VOLTAGE_REFERENCE` when
# nothing else references its conductors, and as `W.PROV.IMPLICIT_GROUNDING` when
# a load or generator uses it and no branch carries a neutral.
const _NW_MAP_DOMAIN = "n_winding supports the phase labels a/b/c and one neutral " *
    "label (n or n_ref) per winding, except in a two-terminal (single-coil) map"

"""
    _nw_delta_other(pk, nph, roll=1) -> Int

The far-end phase position of the delta coil on leg `pk`. The coil spans phase
terminal `pk` and the returned position: forward (`roll ≥ 0`) connects `pk → pk+1`
(wrapping `nph → 1`), backward (`roll < 0`) connects `pk → pk-1`. Which one
reproduces an OpenDSS unit depends on the delta winding's position and on
`LeadLag` (see the header of this file).
"""
_nw_delta_other(pk::Int, nph::Int, roll::Int=1) =
    roll >= 0 ? (pk % nph) + 1 : ((pk - 2 + nph) % nph) + 1

"""
    _nw_zb_matrix(xfmr) -> Matrix{ComplexF64}

The OpenDSS-style **ZB short-circuit impedance matrix**, `(n-1)×(n-1)`, all
referred to **winding 1's base**, in whatever units the dict holds (SI Ω for the
Ybus path; per-unit when the per-unit pass has stored `_zb_re`/`_zb_im`).

With winding 1 as reference, rows/cols index windings `2..n`. From the pairwise
short-circuit impedances `Z_{a,b} = (r_a + r_b) + j·X_{a,b}` (referred to
winding 1):

    ZB[i,i] = Z_{1,i+1}
    ZB[i,j] = ½(Z_{1,i+1} + Z_{1,j+1} − Z_{i+1,j+1})

This captures the leakage **exactly for any n** — `ZB` has `n(n-1)/2` independent
entries, one per pairwise reactance, and reconstructs them all (no approximation;
for `n ≤ 3` it equals the star/T model). A star arm can be negative even
when the reactance matrix is positive semidefinite.

`r_winding[k]` is referred from winding k's own base to winding 1 via `/N_k²`
(`N_k = v_nom[k]/v_nom[1]`); `x_sc` is already on winding 1's base.

An absent pair reads as 0 Ω here, so that the analysis passes survive an
incomplete case. A caller that builds a model from the result must first call
[`_check_nw_couplings`](@ref).
"""
function _nw_zb_matrix(xfmr::Dict{String,Any}, ::Type{T}=Float64) where {T<:Real}
    ws = _nw_windings(xfmr)
    n  = length(ws)
    n < 2 && return zeros(Complex{T}, 0, 0)
    # Exact arithmetic reads each value as the decimal it was written as.
    num = T <: Rational ? v -> T(_decimal_rational(v)) : T
    v1 = num(ws[1].v_nom)
    N = iszero(v1) ? ones(T, n) : [num(w.v_nom) / v1 for w in ws]
    xsc = get(xfmr, "x_sc", Dict{String,Any}())

    # Per-winding resistance referred to winding 1, and pairwise impedance Z_{a,b}.
    r1(k) = num(ws[k].r_winding) / N[k]^2
    xpair(a, b) = num(get(xsc, "$(min(a,b))_$(max(a,b))", 0.0))
    Z(a, b) = (r1(a) + r1(b)) + im * xpair(a, b)

    ZB = zeros(Complex{T}, n - 1, n - 1)
    for i in 1:n-1, j in 1:n-1
        ZB[i, j] = i == j ? Z(1, i + 1) :
                   (Z(1, i + 1) + Z(1, j + 1) - Z(i + 1, j + 1)) / 2
    end
    ZB
end

# A numerical rank test can select a stable formulation, but cannot establish
# an ideal voltage relation. Certify candidate modes on the original SI inputs
# as written (see `_decimal_rational`), before any per-unit scaling or
# subtraction of nearly equal pairwise values.
function _nw_ideal_modes(xfmr, ZB)
    n = size(ZB, 2)
    if all(iszero, values(get(xfmr, "x_sc", Dict()))) &&
            all(w -> iszero(w.r_winding), _nw_windings(xfmr))
        return Matrix{Float64}(I, n, n)
    end
    rank(vcat(real.(ZB), imag.(ZB)); rtol=1e-10) == n && return zeros(n, 0)

    Z = _nw_zb_matrix(xfmr, Rational{BigInt})
    A = vcat(real.(Z), imag.(Z))
    # Reduced row echelon form of the stacked real and imaginary equations.
    pivots = Int[]
    for col in axes(A, 2)
        row = length(pivots) + 1
        pivot = findfirst(i -> !iszero(A[i, col]), row:size(A, 1))
        isnothing(pivot) && continue
        i = row + pivot - 1
        A[row, :], A[i, :] = A[i, :], A[row, :]
        A[row, :] ./= A[row, col]
        for j in axes(A, 1)
            j == row && continue
            A[j, :] .-= A[j, col] .* A[row, :]
        end
        push!(pivots, col)
    end
    free = setdiff(1:n, pivots)
    modes = zeros(n, length(free))
    for (k, col) in enumerate(free)
        w = zeros(eltype(A), n)
        w[col] = 1
        w[pivots] = -A[1:length(pivots), col]
        modes[:, k] = w ./ maximum(abs, w)
    end
    modes
end

"""
    _nw_xb_eigvals(xfmr) -> Union{Vector{Float64},Nothing}

Eigenvalues of the symmetrized **reactance** part of the `n_winding` ZB
short-circuit matrix (`imag(ZB)`, SI Ω on winding-1's base). `nothing` for `n < 2`
(no leakage matrix).

Physical realizability test: the leakage network of a passive set of coupled
coils stores non-negative magnetic energy, so `imag(ZB)` must be **positive
semidefinite**. A materially negative eigenvalue means no lossless coupled-coil
model reproduces the given pairwise `x_sc` values — the short-circuit reactances
are mutually inconsistent.

This is the multi-winding generalization of "each pairwise short-circuit
reactance is inductive", and it is the CORRECT discriminator — deliberately *not*
"every ZB diagonal is positive". A negative equivalent star arm is admissible; the diagonal
of a positive semidefinite reactance matrix is always nonnegative. For `n = 3` the PSD condition reduces
exactly to the realizability triangle inequality
`X₁₂·X₁₃ ≥ ¼(X₁₂ + X₁₃ − X₂₃)²`.
"""
function _nw_xb_eigvals(xfmr::Dict{String,Any})::Union{Vector{Float64},Nothing}
    ZB = _nw_zb_matrix(xfmr)
    isempty(ZB) && return nothing
    Xb = imag(ZB)
    _all_finite(Xb) || return nothing
    eigvals(Symmetric((Xb + transpose(Xb)) / 2))
end

"""
    _nw_zb_for_opf(xfmr) -> Matrix{ComplexF64}

ZB matrix in model units for the OPF: the per-unit `_zb_re`/`_zb_im` stored by
`_pu_scale_nwinding!` when present, otherwise the SI matrix from
[`_nw_zb_matrix`](@ref).
"""
function _nw_zb_for_opf(xfmr::Dict{String,Any})::Matrix{ComplexF64}
    if haskey(xfmr, "_zb_re") && haskey(xfmr, "_zb_im")
        re = xfmr["_zb_re"]; im_ = xfmr["_zb_im"]
        m = length(re)
        return ComplexF64[Float64(re[i][j]) + im * Float64(im_[i][j])
                          for i in 1:m, j in 1:m]
    end
    _nw_zb_matrix(xfmr)
end
