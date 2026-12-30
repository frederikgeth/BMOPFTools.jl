# Lagrangian lower bound on the global optimum of a solved OPF (issue #590).
#
# For a minimization QCQP and any sign-valid multipliers y, every feasible x
# satisfies f(x) ≥ L(x) = f(x) − Σ yᵢ(gᵢ(x) − bᵢ) (weak duality), with
# JuMP's convention: yᵢ ≥ 0 on a lower side, yᵢ ≤ 0 on an upper side, free on
# an equality, bᵢ the side the sign selects. Affine equalities are not dualized:
# they are kept as A x = b and parametrize the feasible set as
#
#     x = x₀ + Z w + ẽ,   Z_J = −T, Z_K = I,  w = x_K − x₀_K,  ẽ_K = 0,
#
# with B = A[I, J] a square block of retained rows (verified invertible), T the
# stored Float64 approximation of B⁻¹A[I, K], and B ẽ_J = b_I − A_I x₀ + (BT − N)w
# exactly (N = A[I, K]). Omitted dependent rows are relaxed. Then, with
# g = ∇L(x₀), H = ∇²L, M = ZᵀHZ, ‖w‖ ≤ R_w (box on the nonbasic coordinates)
# and ‖ẽ‖ ≤ E:
#
#     L(x) ≥ L(x₀) + min_{0≤t≤R_w} (−‖Zᵀg‖ t + ½ λ t²)
#            − ‖g_J‖E − ‖HZ‖R_w E − ½‖H‖E²,     λ ≤ λ_min(M).
#
# Every quantity is computed in Float64 with a rounding allowance (γₙ-style
# bounds plus an underflow term per product, an approximate-inverse test for
# ‖B⁻¹‖ on the dense path; on the sparse path a comparison-matrix bound or,
# where that refuses, an estimate of ‖|B⁻¹| s‖∞ from solves). This is not an outward-rounded enclosure, and the eigensolver
# allowance is heuristic, so results carry `rigor = :estimate`: a numerical
# estimate of a lower bound, not a guarantee (issue #590 review). The exact
# reference path is `method = :verified` (global_bound_verified.jl).
#
# A block of M whose free coordinates include one without a finite box
# (R_b = ∞) is accepted when it is positive definite after its allowance and
# those coordinates occur in no retained affine row; its term is then
# −‖g_b‖²/(2λ). The result is the larger of this bound and a lower bound on
# the objective over the box alone (`_objective_box_bound`, evaluated exactly).

const _GB_SECTION = :global_bound

# Most names listed in one finding detail (rows, columns).
const _GB_DETAIL_LIMIT = 50

_gb_finding(severity, code, message; detail=nothing) =
    BMOPFTools.Finding(severity, code, _GB_SECTION, :network, nothing, message, detail)

"""
One decoupled block of the matrix whose curvature the bound pays for, kept
when it may be negative.

- `eigenvalue`, `radius`: the computed smallest eigenvalue λ_b and the box
  radius R_b.
- `rounding`: the part of `eigenvalue` that rounding can explain, from the
  block's own entries.
- `payment`: what the block's curvature takes off the Lagrangian bound, in
  objective units, its rounding included.
- `charged`: whether the bound was lowered by that amount, so that a part which
  is rounding is a loss to report. False on the verified path, which is exact
  and charges a proved shift instead; the margin in that shift is reported
  separately (`_prove_diagonal_shift`).
- `scaled`: returns the same `(eigenvalue, rounding, radius)` in coordinates
  divided by their box radius (`_gb_scaled_block`). Called only where the
  first test does not decide, because it costs a second eigendecomposition.
"""
struct _GbNegativeBlock
    eigenvalue::Float64
    rounding::Float64
    radius::Float64
    payment::Float64
    charged::Bool
    scaled::Function
end

# Smallest eigenvalue of D M D with D = diag(ρ), its rounding and the radius
# √k of the scaled box. In these coordinates every variable moves by at most
# one, so a block that mixes large and small coordinates does not hide the
# curvature of one behind the entries of the other. `E` bounds the rounding of
# the entries of `M`. A coordinate without a finite radius gives no answer.
# One copy of the block is allocated, no more than the first decomposition.
function _gb_scaled_block(M::AbstractMatrix, E::AbstractMatrix, ρ::AbstractVector)
    all(isfinite, ρ) || return (0.0, 0.0, 0.0)
    S = ρ .* M .* ρ'
    all(isfinite, S) || return (0.0, 0.0, 0.0)
    k = length(ρ)
    ε = sqrt(sum(abs2(ρ[i] * E[i, j] * ρ[j]) for i in 1:k, j in 1:k)) +
        10 * k * eps() * LinearAlgebra.opnorm(S, 1)
    λ = LinearAlgebra.eigvals!(LinearAlgebra.Symmetric(S), 1:1)[1]
    return (λ, ε, sqrt(k))
end

_gamma(k) = k * eps() / (1 - k * eps())

# Rows classified at intake as having impossible bounds (lower side +Inf, upper
# side −Inf, or lower > upper): each proves the model infeasible.
_gb_impossible_rows(snap) = [r.id for r in snap.refusals if r.reason == :impossible_bounds]

# Product of two Float64 interval endpoints: an exact Rational{BigInt} when
# both are finite or either is zero (0·(±∞) = 0), else the Float64 ±Inf with
# the product's sign. These are the corner values of an interval product,
# whose minimum and maximum are its infimum and supremum.
function _gb_xmul(a::Float64, b::Float64)
    (a == 0 || b == 0) && return zero(Rational{BigInt})
    (isfinite(a) && isfinite(b)) && return Rational{BigInt}(a) * Rational{BigInt}(b)
    return signbit(a) == signbit(b) ? Inf : -Inf
end

"""
    _objective_box_bound(p, lo, hi) -> Rational{BigInt} or nothing

A lower bound on the polynomial `p` over the box `lo ≤ x ≤ hi`, from the box
alone, in exact arithmetic on the stored Float64 data. Each variable's own
terms `q x² + a x` are minimized exactly over its interval (a univariate
quadratic, convex or not); each cross term `c xᵢxⱼ` is bounded below by the
extreme of its four corner products (infinite sides allowed, with 0·∞ = 0). The sum is a valid lower bound for any
quadratic `p` (exact for an affine or separable one). Returns `nothing` when a
needed side of the box is infinite. The cost is linear in the terms of `p`.

The box contains every feasible point, so the value is a lower bound on the
optimum independent of any multipliers: both paths return the larger of it and
the Lagrangian bound (the tech note's first open problem).
"""
function _objective_box_bound(p::_QcqpPoly, lo::AbstractVector{Float64},
                              hi::AbstractVector{Float64})
    Rq = Rational{BigInt}
    lin = Dict{Int,Rq}()
    sq = Dict{Int,Rq}()
    for (j, a) in zip(SparseArrays.nonzeroinds(p.a), SparseArrays.nonzeros(p.a))
        lin[j] = get(lin, j, zero(Rq)) + Rq(a)
    end
    total = Rq(p.constant)
    Q = p.Q
    for t in eachindex(Q.V)
        i, j, c = Q.I[t], Q.J[t], Rq(Q.V[t])
        if i == j
            sq[i] = get(sq, i, zero(Rq)) + c
        else
            c == 0 && continue
            # inf of c·uv over the two intervals: c·min or c·max of the
            # corner products, with 0·(±∞) = 0 (the extended corner rule of
            # interval multiplication). An infinite infimum gives no bound.
            # Infinite corners are kept apart from the exact comparison: a
            # minimum over Rational{BigInt} and Float64 promotes to BigFloat,
            # whose rounding depends on the ambient precision.
            corners = [_gb_xmul(u, v) for u in (lo[i], hi[i]), v in (lo[j], hi[j])]
            bad = c > 0 ? -Inf : Inf          # the infinite corner that unbounds c·uv
            any(z -> z isa Float64 && z == bad, corners) && return nothing
            fin = Rq[z for z in corners if z isa Rq]
            isempty(fin) && return nothing
            total += c * (c > 0 ? minimum(fin) : maximum(fin))
        end
    end
    for j in union(keys(lin), keys(sq))
        q = get(sq, j, zero(Rq))
        a = get(lin, j, zero(Rq))
        l, h = lo[j], hi[j]
        if q > 0
            # Vertex −a/(2q), clamped into the interval (finite: lo ≤ hi).
            t = -a / (2q)
            isfinite(l) && t < Rq(l) && (t = Rq(l))
            isfinite(h) && t > Rq(h) && (t = Rq(h))
            total += q * t^2 + a * t
        elseif q < 0
            (isfinite(l) && isfinite(h)) || return nothing
            total += min(q * Rq(l)^2 + a * Rq(l), q * Rq(h)^2 + a * Rq(h))
        elseif a > 0
            isfinite(l) || return nothing
            total += a * Rq(l)
        elseif a < 0
            isfinite(h) || return nothing
            total += a * Rq(h)
        end
    end
    return total
end

# An upper bound on `p` over the box, rounded up; Inf where the box gives none.
function _objective_box_upper(p::_QcqpPoly, box)
    Q = p.Q
    low = _objective_box_bound(_QcqpPoly(-p.constant, -p.a, _QTriplets(Q.I, Q.J, -Q.V, Q.n)),
                               box.lo, box.hi)
    return low === nothing ? Inf : _float_up(-low)
end

# The larger of the Lagrangian bound `lag` and the objective's box bound `ebox`
# (exact, or `nothing`), rounded down. Records both in `terms` (the other
# terms keep describing the Lagrangian bound) and the winner in
# `diag["bound_source"]`.
function _gb_with_box_bound!(terms, diag, lag::Float64, ebox)
    terms["lagrangian_bound"] = lag
    box = ebox === nothing ? -Inf : _float_down(ebox)
    isfinite(box) && (terms["objective_box_bound"] = box)
    diag["bound_source"] = box > lag ? "objective_box" : "lagrangian"
    return max(lag, box)
end

"""
    _gb_box_fallback(res, snap, box) -> NamedTuple

When the Lagrangian path refuses (`:indeterminate`), the objective's box
bound is still an independent lower bound: return it as `:bounded` with
`diagnostics["bound_source"] = "objective_box"`, keeping the refusal's
reason in `diagnostics["lagrangian_refusal"]` and its other diagnostics.
Any other status (`:bounded`, `:infeasible`, `:inapplicable`) is returned
unchanged, so a proved infeasibility keeps precedence. A box that does not
cover the snapshot (the verified path's size refusal builds none) gives no
fallback.
"""
function _gb_box_fallback(res, snap::_QcqpSnapshot, box::_QcqpBox)
    res.status == :indeterminate || return res
    snap.objective === nothing && return res
    length(box.lo) == length(snap.variables) || return res
    ebox = _objective_box_bound(snap.objective, box.lo, box.hi)
    ebox === nothing && return res
    lb = _float_down(ebox)
    isfinite(lb) || return res
    diag = res.diagnostics
    diag["lagrangian_refusal"] = res.reason
    diag["bound_source"] = "objective_box"
    terms = copy(res.terms)
    terms["objective_box_bound"] = lb
    x = snap.primal
    fstar = res.candidate_objective !== nothing ? res.candidate_objective :
            (x !== nothing && all(isfinite, x)) ? _candidate_objective_up(snap.objective, x) :
            nothing
    return merge(res, (status=:bounded, reason="", lower_bound=lb, terms=terms,
                       diagnostics=diag, candidate_objective=fstar))
end

# Sign-projected multiplier and the selected side of one dualized row.
function _gb_side(r::_QcqpRow, y::Float64)
    if y > 0
        return isfinite(r.lo) ? (y, r.lo) : (0.0, 0.0)
    elseif y < 0
        return isfinite(r.hi) ? (y, r.hi) : (0.0, 0.0)
    end
    return (0.0, 0.0)
end

"""
    _qcqp_lower_bound(snap; box, multipliers=:solver, dense_limit=4000) -> NamedTuple

Estimate of a lower bound on the global optimum of the QCQP in `snap` (the
Float64 path; see the file header). `multipliers` is
`:solver` (the JuMP duals), `:zero`, or a vector with one value per row of
`snap.rows` (used by tests to supply adverse multipliers). Rows whose sign is
wrong for their side are projected to zero. When the Lagrangian bound refuses,
the objective's box bound is returned if it is finite (`_gb_box_fallback`).
"""
function _qcqp_lower_bound(snap::_QcqpSnapshot; box::_QcqpBox=_qcqp_box(snap), kwargs...)
    return _gb_box_fallback(_qcqp_lagrangian_lower_bound(snap; box=box, kwargs...), snap, box)
end

"""
Relative part of the gap tolerance (`BMOPFTools._global_gap_tolerance`) within
which a bound of the full-space stage is returned without running the basis
elimination; the absolute part is the caller's `gap_atol`. Both bounds are valid, so
above it the basis elimination also runs and the larger bound is returned.
The value is a cost trade-off, not an accuracy claim: on the ENWL reduced
feeders with stressed DER the stage is accepted with a gap far above it while
the basis elimination is tighter, and on the load-only 3,410-bus models the
stage is below it at a tenth of the basis elimination's time.
"""
const _GB_FS_ACCEPT_GAP_RTOL = 1e-4

# Largest normalized row violation of the candidate at which a large model
# skips the basis elimination after the optimized shifts. A candidate that
# meets every row this closely leaves no contradiction to find.
const _GB_FS_SKIP_VIOLATION = 1e-6

# The full-space stage first where it applies (`full_space = :always`, or
# `:auto` on a model with more affine equalities than `dense_limit`). Its
# bound is returned when its gap to the candidate is small; otherwise the
# basis path runs and the larger of the two bounds is returned. The attempt is
# kept in `diagnostics["full_space"]`.
function _qcqp_lagrangian_lower_bound(snap::_QcqpSnapshot; box::_QcqpBox=_qcqp_box(snap),
                           multipliers=:solver, dense_limit::Int=4000,
                           max_basic_size::Int=typemax(Int),
                           max_workspace_bytes::Real=8 * 2.0^30,
                           full_space::Symbol=:auto, threads::Int=1,
                           gap_atol::Float64=_GB_OPEN_GAP_ATOL,
                           gap_rtol::Float64=_GB_FS_ACCEPT_GAP_RTOL,
                           shift_factorizations::Int=_GB_FS_OPT_FACTORIZATIONS)
    full_space in (:auto, :always, :never) || throw(ArgumentError(
        "full_space must be :auto, :always or :never, got $(repr(full_space))"))
    fs = _gb_fs_wanted(snap, full_space, dense_limit) ?
        _gb_full_space_bound(snap, box; multipliers=multipliers,
                             max_workspace_bytes=max_workspace_bytes,
                             threads=threads, gap_atol=gap_atol, gap_rtol=gap_rtol,
                             shift_factorizations=shift_factorizations) : nothing
    fs_ok = fs !== nothing && fs.status == :bounded
    if fs_ok
        gap = fs.candidate_objective - fs.lower_bound
        gap <= BMOPFTools._global_gap_tolerance(fs.candidate_objective, fs.lower_bound;
            atol=gap_atol, rtol=_GB_FS_ACCEPT_GAP_RTOL) && return fs
        # Not needed after the optimized shifts either, on a large model: the
        # basis elimination charges one shift for a whole curvature block over
        # the ball around the box, where the optimization chooses one for each
        # coordinate over the box itself. It also proves contradictory
        # equalities, so it still runs where the candidate violates a row.
        d = fs.diagnostics
        if d["full_space"]["route"] == "optimized_shift" && d["equality_rows"] > dense_limit &&
           d["bound_source"] == "lagrangian" &&
           d["max_candidate_violation"]["normalized"] <= _GB_FS_SKIP_VIOLATION
            d["full_space"]["basis_path"] = "skipped"
            return fs
        end
    end
    res = _qcqp_basis_lower_bound(snap; box=box, multipliers=multipliers,
                                  dense_limit=dense_limit, max_basic_size=max_basic_size,
                                  max_workspace_bytes=max_workspace_bytes)
    fs === nothing && return res
    if fs_ok && res.status != :infeasible &&
       !(res.status == :bounded && res.lower_bound >= fs.lower_bound)
        fs.diagnostics["full_space"]["basis_path"] =
            res.status == :bounded ? "looser" : "refused: " * string(res.reason)
        return fs
    end
    res.diagnostics["full_space"] = fs.diagnostics["full_space"]
    fs_ok && (res.diagnostics["full_space"]["basis_path"] = "tighter";
              res.diagnostics["full_space"]["lower_bound"] = fs.lower_bound)
    return res
end

function _qcqp_basis_lower_bound(snap::_QcqpSnapshot; box::_QcqpBox=_qcqp_box(snap),
                           multipliers=:solver, dense_limit::Int=4000,
                           max_basic_size::Int=typemax(Int),
                           max_workspace_bytes::Real=8 * 2.0^30)
    t0 = time()
    out(status, reason; kw...) = (; status, reason, lower_bound=nothing,
        candidate_objective=nothing, min_reduced_eigenvalue=nothing,
        terms=Dict{String,Float64}(), diagnostics=Dict{String,Any}(),
        dual_fallback=false, seconds=time() - t0, kw...)

    imp = _gb_impossible_rows(snap)
    isempty(imp) || return out(:infeasible, "a stored row has impossible bounds: no feasible point";
        diagnostics=Dict{String,Any}("infeasibility" => Dict{String,Any}(
            "kind" => "impossible_bounds", "rows" => imp)))
    isempty(snap.refusals) || return out(:inapplicable, "unsupported model content";
        diagnostics=Dict{String,Any}("refusals" =>
            [Dict("id" => r.id, "reason" => string(r.reason)) for r in snap.refusals]))
    snap.objective === nothing && return out(:inapplicable, "no supported objective")
    snap.primal === nothing && return out(:indeterminate,
        "no candidate point: the model has no primal values (not solved, or modified after the solve)")
    x = snap.primal
    nonfin = count(!isfinite, x)
    nonfin == 0 || return out(:indeterminate,
        "the candidate has $nonfin non-finite coordinates";
        diagnostics=Dict{String,Any}("nonfinite_candidate" => nonfin))
    n = length(x)
    fobj = snap.objective
    fstar = _candidate_objective_up(fobj, x)

    part = _qcqp_partition(snap, box)
    diag = Dict{String,Any}(
        "n_variables" => n, "equality_rows" => size(part.A, 1),
        "rank" => part.rank, "nullity" => part.nullity,
        "eliminated_slacks" => length(part.eliminated),
        "relaxed_rows" => copy(part.eliminated_rows))
    part.pivot_tolerance === nothing || (diag["basis_pivot_tolerance"] = part.pivot_tolerance)
    diag["partition_factorizations"] = part.factorizations
    # Basic columns that entered on a small pivot: the basic block is then
    # close to singular, which costs the bound its accuracy or the basis its
    # verification below.
    isempty(part.small_pivots) || (diag["small_pivot_columns"] = Dict{String,Any}(
        "threshold" => _GB_SMALL_PIVOT, "count" => length(part.small_pivots),
        "columns" => [Dict{String,Any}("variable" => snap.names[t.column], "pivot" => t.pivot)
                      for t in first(part.small_pivots, _GB_DETAIL_LIMIT)]))
    # Unboxed nonbasic coordinates are not refused here: a decoupled block of
    # the reduced Hessian that contains them is accepted below when it is
    # positive definite after its rounding allowance and the coordinates
    # occur in no retained affine row (so the elimination error does not
    # grow with them). Anything else is refused there.
    unboxed_out(js, why) = (diag["unboxed_nonbasic"] = [snap.names[j] for j in js];
        out(:indeterminate,
            "a nonbasic coordinate has no finite bound valid for every feasible point, " * why;
            candidate_objective=fstar, diagnostics=diag))

    # ── Multipliers and the Lagrangian ─────────────────────────────────────
    ys, fallback = if multipliers === :solver
        snap.has_duals ? ([r.dual === nothing ? 0.0 : r.dual for r in snap.rows], false) :
                         (zeros(length(snap.rows)), true)
    elseif multipliers === :zero
        (zeros(length(snap.rows)), true)
    else
        length(multipliers) == length(snap.rows) || throw(ArgumentError(
            "multipliers must have one entry per snapshot row"))
        all(isfinite, multipliers) || throw(ArgumentError(
            "supplied multipliers must be finite"))
        (Float64.(multipliers), false)
    end
    # A solver can return non-finite duals for some rows: those rows get a
    # zero multiplier (any sign-valid multiplier is admissible), counted apart from wrong-signed
    # ones and reported.
    nonfinite = count(!isfinite, ys)
    nonfinite > 0 && (ys = [isfinite(y) ? y : 0.0 for y in ys])
    diag["nonfinite_duals"] = nonfinite
    kept = Set(part.rows)
    eliminated = Set(part.eliminated_rows)
    HI, HJ, HV, HA = Int[], Int[], Float64[], Float64[]
    qL = zeros(n); qA = zeros(n); qC = zeros(Int, n)
    cL = 0.0; cA = 0.0; cC = 0
    function add_poly!(p::_QcqpPoly, w::Float64, shift::Float64)
        I, J, V = SparseArrays.findnz(p.Q)
        for (i, j, v) in zip(I, J, V)
            hv = w * v
            if i == j
                push!(HI, i); push!(HJ, i); push!(HV, 2hv); push!(HA, abs(2hv))
            else
                push!(HI, i, j); push!(HJ, j, i); push!(HV, hv, hv)
                push!(HA, abs(hv), abs(hv))
            end
        end
        for (j, v) in zip(SparseArrays.nonzeroinds(p.a), SparseArrays.nonzeros(p.a))
            qL[j] += w * v; qA[j] += abs(w * v); qC[j] += 1
        end
        c = w * (p.constant - shift)
        cL += c; cA += abs(w) * (abs(p.constant) + abs(shift)); cC += 2
    end
    add_poly!(fobj, 1.0, 0.0)
    nd = 0; nneg = 0
    # Σ yᵢ(gᵢ(x) − bᵢ) at the candidate, accumulated directly: it equals
    # f(x) − L(x), without the rounding of a large objective value.
    # `residue` sums the magnitudes (`_gb_objective_scale`).
    comp = 0.0; residue = 0.0
    for (k, r) in enumerate(snap.rows)
        (r.id in kept) && continue           # affine equality kept in A x = b
        r.id in eliminated && continue
        y, side = _gb_side(r, ys[k])
        ys[k] != y && (nneg += 1)
        y == 0 && continue
        nd += 1
        add_poly!(r.poly, -y, side)
        cr = y * ((r.value === nothing ? _poly_value(r.poly, x) : r.value) - side)
        comp += cr; residue += abs(cr)
    end
    H = SparseArrays.sparse(HI, HJ, HV, n, n)
    Habs = SparseArrays.sparse(HI, HJ, HA, n, n)
    Hcnt = SparseArrays.sparse(HI, HJ, ones(length(HI)), n, n)
    # Entrywise assembly error: each entry is a sum of `cnt` rounded products.
    Herr = copy(Habs)
    SparseArrays.nonzeros(Herr) .*= _gamma.(SparseArrays.nonzeros(Hcnt) .+ 1)
    SparseArrays.nonzeros(Herr) .+= (SparseArrays.nonzeros(Hcnt) .+ 1) .* _ETA
    qerr = _gamma.(qC .+ 1) .* qA .+ (qC .+ 1) .* _ETA
    cerr = _gamma(cC + 1) * cA + (cC + 1) * _ETA
    nonfinite_out() = (diag["nonfinite_bound"] = true;
        out(:indeterminate,
            "a term of the bound is not finite (overflowing multipliers, radius or curvature)";
            candidate_objective=fstar, diagnostics=diag))
    (all(isfinite, SparseArrays.nonzeros(Herr)) && all(isfinite, qerr) && isfinite(cerr)) ||
        return nonfinite_out()

    # ── Affine elimination ─────────────────────────────────────────────────
    J = part.basic
    K = part.nonbasic
    r = length(J)
    k = length(K)
    A = part.A
    if r > max_basic_size
        diag["basic_size"] = r
        return out(:indeterminate,
            "the basic block ($r) exceeds max_basic_size=$max_basic_size";
            candidate_objective=fstar, diagnostics=diag)
    end
    # Dense workspace before anything large is allocated: T and |T| (r×k),
    # M and Merr (k×k), the dense-path inverse (r×r, several copies) and the
    # n×64 column-block temporaries.
    blk = min(k, 64)
    workspace = 8.0 * (2.0 * r * k + 2.0 * k^2 + 6.0 * n * blk +
                       (r <= dense_limit ? 4.0 * r^2 : 0.0))
    diag["workspace_bytes"] = workspace
    if workspace > max_workspace_bytes
        return out(:indeterminate,
            "the estimated dense workspace ($(round(workspace / 2^30; digits=2)) GiB) exceeds " *
            "max_workspace_bytes ($(round(max_workspace_bytes / 2^30; digits=2)) GiB)";
            candidate_objective=fstar, diagnostics=diag)
    end
    # Independent rows of A[:, J]: the leading columns of a QR of its transpose.
    rowsel = if r == 0
        Int[]
    else
        # The selection is a proposal (the inverse test below verifies the
        # block on the original rows).
        t_rows = time()
        rr, rows = _gb_independent_rows(A, J)
        diag["row_selection_seconds"] = time() - t_rows
        if rr != r
            # Fewer independent rows than basic columns: the proposed columns
            # are dependent. Name the rows left over, and the columns that
            # entered the basis on a small pivot (the usual cause).
            diag["dependent_basis"] = Dict{String,Any}(
                "basic_size" => r, "basic_rank" => rr,
                "unselected_rows" => first([part.rows[i] for i in setdiff(1:size(A, 1), rows)],
                                           _GB_DETAIL_LIMIT),
                "small_pivot_columns" => get(diag, "small_pivot_columns", nothing))
            return out(:indeterminate,
                "the proposed basic columns are numerically dependent";
                candidate_objective=fstar, diagnostics=diag)
        end
        rows
    end
    diag["omitted_equality_rows"] = size(A, 1) - length(rowsel)
    Bs = A[rowsel, J]
    Ns = A[rowsel, K]
    # Columns of N with no stored entry: T's column is exactly zero (an LU
    # solve of a zero right-hand side), so Z's column is the unit vector and
    # the elimination error does not depend on that coordinate.
    zeroN = diff(Ns.colptr) .== 0
    # Inert coordinates: in no retained affine row, and with no stored term of
    # the Lagrangian (no linear term, no curvature entry). Their entries of
    # the reduced gradient and of M are exactly zero, so they contribute
    # nothing whatever their range: they need no radius, and a missing or
    # overflowing box on them costs nothing. Decided structurally, so an
    # exact cancellation never counts as inert.
    inert = [zeroN[c] && qC[K[c]] == 0 && isempty(SparseArrays.nzrange(Hcnt, K[c]))
             for c in 1:k]
    unboxed = [!inert[c] && !(isfinite(box.lo[K[c]]) && isfinite(box.hi[K[c]])) for c in 1:k]
    coupled_unboxed = [K[c] for c in 1:k if unboxed[c] && !zeroN[c]]
    isempty(coupled_unboxed) || return unboxed_out(coupled_unboxed,
        "and it occurs in a retained affine equality: the estimate accepts unboxed " *
        "coordinates only outside the eliminated rows (method = :verified proves the general case)")
    bI = part.b[rowsel]
    AI = A[rowsel, :]
    dense = r <= dense_limit
    diag["elimination"] = dense ? "dense" : "sparse"

    x0 = copy(x)
    T = zeros(r, k)
    # Per-coordinate radius of w over the box (the anchor keeps the
    # candidate's nonbasic part). Infinite on accepted unboxed coordinates.
    ρw = [inert[c] ? 0.0 : max(abs(box.lo[K[c]] - x0[K[c]]), abs(box.hi[K[c]] - x0[K[c]]))
          for c in 1:k] .* (1 + _gamma(2))
    Rw = LinearAlgebra.norm(ρw) * (1 + _gamma(k + 2))
    # The radius over the boxed coordinates alone (diagnostic), and ρw with
    # the unboxed entries zeroed for the products whose other factor is
    # exactly zero there (the zero columns of N).
    ρfin = [unboxed[c] ? 0.0 : ρw[c] for c in 1:k]
    Rboxed = LinearAlgebra.norm(ρfin) * (1 + _gamma(k + 2))
    # A boxed coordinate whose distance to the far side of its box overflows
    # is not unboxed: the bound term is not finite (both sides exist).
    overflow = [K[c] for c in 1:k if !unboxed[c] && !isfinite(ρw[c])]
    if !isempty(overflow)
        diag["radius_overflow"] = [snap.names[j] for j in overflow]
        return nonfinite_out()
    end
    # An accepted unboxed coordinate (Z column = unit vector) meets the
    # elimination error ẽ_J only through the stored entries H[K_c, J]. Decide
    # that structurally: the computed product |H||ẽ| can underflow to zero
    # while the exact coupling is nonzero, and the coordinate is unbounded.
    if r > 0
        HJrows = Hcnt[:, J]
        coupledH = [K[c] for c in 1:k if unboxed[c] &&
                    any(!iszero, HJrows[K[c], :])]
        isempty(coupledH) || return unboxed_out(coupledH,
            "and the curvature couples it to the elimination error")
    end
    u = zeros(r)          # componentwise bound on |ẽ_J|
    if r > 0
        Bf = dense ? LinearAlgebra.lu(Matrix(Bs); check=false) :
                     LinearAlgebra.lu(Bs; check=false)
        LinearAlgebra.issuccess(Bf) || return out(:indeterminate,
            "the basic block is singular"; candidate_objective=fstar, diagnostics=diag)
        # T = B⁻¹N is the one dense r×k matrix kept; it and the residual
        # BT − N are formed in column blocks.
        nzrow(M) = (c = zeros(Int, size(M, 1)); for i in SparseArrays.rowvals(M); c[i] += 1; end; c)
        nzB = nzrow(Bs)
        γB = _gamma.(nzB .+ 1)
        absBs = abs.(Bs)
        Dρ = zeros(r)
        for cb in _gb_column_blocks(k)
            Nb = Matrix(Ns[:, cb])
            Tb = Bf \ Nb
            T[:, cb] .= Tb
            # |rhs| of B ẽ_J = r₀ + (BT − N)w: the (BT − N)w part, componentwise.
            Dab = abs.(Bs * Tb - Nb) .+ γB .* (absBs * abs.(Tb) .+ abs.(Nb)) .+
                  (nzB .+ 1) .* _ETA
            # A zero column of N gives an exactly zero column of BT − N.
            Dab[:, zeroN[cb]] .= 0.0
            Dρ .+= Dab * ρfin[cb]
        end
        # Anchor on the retained rows (two correction steps).
        for _ in 1:2
            x0[J] .+= Bf \ (bI - AI * x0)
        end
        r0 = bI - AI * x0
        r0b = abs.(r0) + _gamma.(nzrow(AI) .+ 2) .* (abs.(bI) + abs.(AI) * abs.(x0)) .+
              (nzrow(AI) .+ 2) .* _ETA
        sb = (r0b + Dρ) .* (1 + _gamma(k + 2))
        if dense
            # Approximate inverse C, R = I − CB, ‖R‖∞ < 1: ẽ = C rhs + R ẽ, so
            # |ẽ| ≤ |C||rhs| + |R|𝟙 · ‖|C||rhs|‖∞ / (1 − ‖R‖∞).
            B = Matrix(Bs)
            C = inv(Bf)
            g = _gamma(r + 1)
            absR = abs.(LinearAlgebra.I - C * B) .+ g .* (abs.(C) * abs.(B)) .+ (r + 1) * _ETA
            ρ∞ = maximum(sum(absR; dims=2))
            diag["inverse_residual"] = ρ∞
            ρ∞ < 1 || return out(:indeterminate,
                "the basic block failed the approximate-inverse test (‖I − CB‖ ≥ 1)";
                candidate_objective=fstar, diagnostics=diag)
            Cs = (abs.(C) * sb) .* (1 + g) .+ (r + 1) * _ETA
            u = Cs + vec(sum(absR; dims=2)) .* (maximum(Cs) / (1 - ρ∞))
        else
            # Two bounds on |ẽ_J|: the comparison-matrix bound (componentwise,
            # no cancellation, so it refuses long elimination chains) and a
            # norm estimate from solves with the factors (one value for all
            # components). Each is used where it passes; where both do, the
            # smaller value per component.
            eb = _gb_sparse_error_bound(Bs, Bf, sb)
            ee = _gb_sparse_error_estimate(Bs, Bf, sb)
            diag["inverse_residual"] = eb.residual
            diag["solve_error_ratio"] = ee.ratio
            ee.u === nothing || (diag["elimination_error_estimate"] = ee.estimate)
            if eb.u === nothing && ee.u === nothing
                return out(:indeterminate,
                    "the sparse basic block failed its error tests " *
                    "($(eb.reason); $(ee.reason))";
                    candidate_objective=fstar, diagnostics=diag)
            end
            diag["error_test"] = eb.u === nothing ? "norm_estimate" :
                                 ee.u === nothing ? "comparison" : "comparison_and_norm_estimate"
            u = eb.u === nothing ? fill(ee.u, r) :
                ee.u === nothing ? eb.u : min.(eb.u, ee.u)
        end
    end
    E = LinearAlgebra.norm(u) * (1 + _gamma(r + 1))

    # ── Lagrangian at the anchor ───────────────────────────────────────────
    ax0 = abs.(x0)
    Hx0 = H * x0
    g = qL + Hx0
    nnzrow = maximum(diff(H.colptr); init=0)
    gerr = qerr + Herr * ax0 + _gamma(nnzrow + 2) * (abs.(H) * ax0 + abs.(qL)) .+
           (nnzrow + 2) * _ETA
    L0 = cL + LinearAlgebra.dot(qL, x0) + 0.5 * LinearAlgebra.dot(x0, Hx0)
    # The same Lagrangian at the candidate itself (diagnostic).
    Lx = cL + LinearAlgebra.dot(qL, x) + 0.5 * LinearAlgebra.dot(x, H * x)
    L0err = cerr + LinearAlgebra.dot(qerr, ax0) + 0.5 * LinearAlgebra.dot(ax0, Herr * ax0) +
            _gamma(n + nnzrow + 3) * (abs(cL) + LinearAlgebra.dot(abs.(qL), ax0) +
                                      0.5 * LinearAlgebra.dot(ax0, abs.(H) * ax0)) +
            (n * (nnzrow + 2) + 3) * _ETA

    # Z = [−T; I] (rows J, K) is never formed: products with Z, |Z| and their
    # transposes go through T, in column blocks for the n×k ones.
    absT = abs.(T)
    Zg = _gb_Zt(T, J, K, g)
    # Componentwise bound on |Zᵀg| (exact) from the computed value.
    zgb = (abs.(Zg) + _gb_absZt(absT, J, K, gerr) +
           _gamma(n + 1) * _gb_absZt(absT, J, K, abs.(g)) .+ (r + 2) * _ETA) .* (1 + _gamma(k + 1))
    nZg = LinearAlgebra.norm(zgb) * (1 + _gamma(k + 1))
    absH = abs.(H)
    # λ_min(exact ZᵀHZ) ≥ λ_min(computed) − ‖rounding of M‖ − eigensolver error.
    Ĥ = Herr + _gamma(nnzrow + n + 2) * absH
    Ĥz = Herr + _gamma(nnzrow + 1) * absH
    M = zeros(k, k)
    Merr = zeros(k, k)
    nHZ2 = 0.0
    for cb in _gb_column_blocks(k)
        Zb = _gb_Zcols(T, J, K, cb, n)
        HZb = H * Zb
        M[:, cb] .= _gb_Zt(T, J, K, HZb)
        absZb = abs.(Zb)
        Merr[:, cb] .= _gb_absZt(absT, J, K, Ĥ * absZb)
        nHZ2 += sum(abs2, abs.(HZb) .+ Ĥz * absZb)
    end
    M = (M + M') / 2
    (all(isfinite, M) && all(isfinite, Merr) && all(isfinite, zgb)) || return nonfinite_out()
    # Structurally decoupled blocks of M: wᵀMw is the sum of the blocks'
    # forms, so each block gets its own curvature and radius. Two coordinates
    # are coupled if the computed entry or its rounding bound is nonzero
    # (Merr carries the structural pattern of |Z|ᵀ|H||Z|), so a coupling
    # cannot hide behind an exact cancellation.
    blocks = _gb_blocks(M, Merr)
    λc = 0.0
    reduced = 0.0
    worst = (Inf, Int[], Float64[])
    curvature = _GbNegativeBlock[]
    nblocks = 0
    for c in blocks
        all(q -> inert[q], c) && continue          # exactly zero form, see `inert`
        nblocks += 1
        Mc = LinearAlgebra.Symmetric(M[c, c])
        ev = LinearAlgebra.eigen(Mc, 1:1)
        λb = ev.values[1]
        # The last term is a heuristic allowance for the eigensolver's
        # backward error, not a proven bound: one reason results are labeled
        # estimates (rigor = :estimate) until a verified curvature test exists.
        εb = LinearAlgebra.norm(Merr[c, c]) + (n + nnzrow + 2) * _ETA * length(c) +
             10 * length(c) * eps() * LinearAlgebra.opnorm(M[c, c], 1)
        λlo = λb - εb
        Gb = LinearAlgebra.norm(zgb[c]) * (1 + _gamma(length(c) + 1))
        Rb = LinearAlgebra.norm(ρw[c]) * (1 + _gamma(length(c) + 2))
        # A block with an unboxed coordinate (R_b = ∞) has a finite minimum
        # only when it is positive definite; the estimate accepts it when that
        # holds after the allowance, and refuses a semidefinite or indefinite
        # one (method = :verified proves the semidefinite case exactly).
        if !isfinite(Rb) && !(λlo > 0) && !any(unboxed[c])
            # Every coordinate is boxed, but the block's radius overflows.
            diag["radius_overflow"] = [snap.names[K[q]] for q in c]
            return nonfinite_out()
        end
        if !isfinite(Rb) && !(λlo > 0)
            return unboxed_out([K[q] for q in c if unboxed[q]],
                "and its block of the reduced Hessian is not positive definite after the " *
                "rounding allowance (λ_min ≈ $(λb))")
        end
        # min over 0 ≤ t ≤ R_b of (−G t + ½ λ t²).
        reduced += λlo > 0 && Gb / λlo <= Rb ? -Gb^2 / (2λlo) : -Gb * Rb + 0.5 * λlo * Rb^2
        λb < worst[1] && (worst = (λb, c, ev.vectors[:, 1]))
        if λlo < 0
            let M = M, Merr = Merr, c = c
                push!(curvature, _GbNegativeBlock(λb, εb, Rb, -0.5 * λlo * Rb^2, true,
                    () -> _gb_scaled_block(view(M, c, c), view(Merr, c, c), ρw[c])))
            end
        end
    end
    reduced = reduced * (1 + _gamma(nblocks + 1)) - (nblocks + 1) * _ETA
    nblocks > 0 && (λc = worst[1])
    if nblocks > 0 && λc < 0
        # Where the negative curvature lives: largest entries of Z v.
        # Z v from T directly, without forming the block's basis columns.
        cw, vw = worst[2], worst[3]
        dirv = zeros(n)
        isempty(J) || (dirv[J] .= .-(T[:, cw] * vw))
        for (q, c) in enumerate(cw)
            dirv[K[c]] += vw[q]
        end
        top = partialsortperm(abs.(dirv), 1:min(8, n); rev=true)
        diag["negative_curvature_direction"] =
            [Dict{String,Any}("variable" => snap.names[j], "weight" => dirv[j]) for j in top]
        # Which rows carry it: dᵀ∇²L d along d = Z v splits into the objective's
        # share and −yᵢ dᵀ∇²gᵢ d per dualized row, summed by row name (the id
        # up to its index). With ‖v‖ = 1 the shares add up to λ_min.
        qf(p) = sum((i == j ? 2v * dirv[i]^2 : 2v * dirv[i] * dirv[j]
                     for (i, j, v) in zip(SparseArrays.findnz(p.Q)...)); init=0.0)
        src = Dict{String,Float64}()
        co = qf(fobj)
        co == 0 || (src["objective"] = co)
        for (q, rw) in enumerate(snap.rows)
            (rw.id in kept || rw.id in eliminated) && continue
            y, _ = _gb_side(rw, ys[q])
            y == 0 && continue
            cq = -y * qf(rw.poly)
            cq == 0 && continue
            key = String(first(split(rw.id, '(')))
            src[key] = get(src, key, 0.0) + cq
        end
        diag["negative_curvature_sources"] = src
    end
    diag["curvature_blocks"] = length(blocks)
    diag["min_reduced_eigenvalue_matrix"] = nblocks > 0 ? "reduced_hessian" : "none"
    nHZ = sqrt(nHZ2) * (1 + _gamma(n * k + 1))
    nH = LinearAlgebra.norm(absH + Herr) * (1 + _gamma(SparseArrays.nnz(H) + 1))

    # Loss from ẽ: |g_Jᵀẽ| + |wᵀZᵀHẽ| + ½|ẽᵀHẽ|, componentwise where cheaper.
    HJ = (absH + Herr)[:, J]
    t1 = LinearAlgebra.dot(abs.(g[J]) + gerr[J], u)
    # Σ_c ρw_c (|Z|ᵀ|H||ẽ|)_c over the boxed coordinates; an accepted unboxed
    # coordinate has no stored entry H[K_c, J] (checked structurally above),
    # so its term is exactly zero.
    hzu = _gb_absZt(absT, J, K, HJ * u)
    t2dot = sum((unboxed[c] ? 0.0 : ρw[c] * hzu[c] for c in 1:k); init=0.0)
    t2 = isfinite(Rw) ? min(nHZ * Rw * E, t2dot) : t2dot
    t3 = 0.5 * min(nH * E^2, LinearAlgebra.dot(u, HJ[J, :] * u))
    affine_err = (t1 + t2 + t3) * (1 + _gamma(n + 4)) + 3 * (n + 4) * _ETA
    terms = Dict{String,Float64}(
        "lagrangian_at_anchor" => L0,
        "anchor_rounding" => L0err,
        "reduced_gradient_and_curvature" => -reduced,
        "affine_elimination" => affine_err,
        # f(x) − L(x) at the solver's candidate x: the multipliers times the
        # row residuals there (complementarity, and infeasibility of dualized
        # rows). L(x) − L(x₀) is what moving the anchor onto the affine
        # equalities changed; it is not a property of the multipliers.
        "complementarity" => comp,
        "anchor_projection" => Lx - L0,
    )
    parts = (L0, -L0err, reduced, -affine_err)
    if !all(isfinite, parts) || !isfinite(λc)
        diag["terms"] = terms
        diag["nonfinite_bound"] = true
        return out(:indeterminate,
            "a term of the bound is not finite (overflowing multipliers, radius or curvature)";
            candidate_objective=fstar, diagnostics=diag)
    end
    lb = sum(parts)
    lb -= _gamma(8) * sum(abs, parts) + 8 * _ETA
    lb = prevfloat(lb)
    if !isfinite(lb)
        diag["nonfinite_bound"] = true
        return out(:indeterminate, "the bound is not finite";
                   candidate_objective=fstar, diagnostics=diag)
    end

    lb = _gb_with_box_bound!(terms, diag, lb, _objective_box_bound(fobj, box.lo, box.hi))

    diag["radius"] = Rboxed
    any(unboxed) && (diag["unboxed_nonbasic_accepted"] = [snap.names[K[c]] for c in 1:k if unboxed[c]])
    diag["inert_coordinates"] = count(inert)
    diag["affine_error_radius"] = E
    diag["reduced_gradient_norm"] = nZg
    diag["dualized_rows"] = nd
    diag["projected_multipliers"] = nneg
    diag["max_candidate_violation"] = _gb_max_violation(snap)
    return (; status=:bounded, reason="", lower_bound=lb, candidate_objective=fstar,
            min_reduced_eigenvalue=λc, terms, diagnostics=diag,
            dual_fallback=fallback, seconds=time() - t0, curvature, curvature_allowance=0.0,
            residue=residue + abs(Lx - L0), objective_upper=() -> _objective_box_upper(fobj, box))
end

# Largest violation of any stored row at the candidate, normalized by the
# row's coefficient magnitude at that point (scale-invariant: a row scaled by
# ε has the same normalized violation). Diagnostic only.
function _gb_max_violation(snap::_QcqpSnapshot)
    x = snap.primal
    pinned = _pinned(snap)
    worst = 0.0
    wid = ""
    for r in snap.rows
        v = r.value === nothing ? _poly_value(r.poly, x) : r.value
        viol = max(r.lo - v, v - r.hi, 0.0)
        viol == 0 && continue
        scale = _violation_scale(r.poly, x, pinned)
        nv = scale > 0 ? viol / scale : viol
        nv > worst && (worst = nv; wid = r.id)
    end
    return Dict{String,Any}("normalized" => worst, "row" => wid)
end

# ── API (experimental, not exported) ──────────────────────────────────────────────────────────────

function BMOPFTools.bound_opf_global_optimum(ctx::OpfContext; kwargs...)
    _gb_require_finalized(ctx, "bound_opf_global_optimum")
    haskey(kwargs, :negative_curvature_tolerance) && throw(ArgumentError(
        "the keyword `negative_curvature_tolerance` was removed: the finding " *
        "`I.GLOBAL.NEGATIVE_CURVATURE` now compares what the curvature costs the bound with " *
        "`gap_rtol`, the relative gap that counts as closed; pass that instead"))
    t0 = time()
    snap = _qcqp_snapshot(ctx)
    return _gb_bound(ctx, snap, time() - t0; kwargs...)
end

function _gb_require_finalized(ctx::OpfContext, caller::AbstractString)
    BMOPFTools.opf_stage_completed(ctx, :kcl) || throw(ArgumentError(
        "$caller needs a finalized context: call enforce_kcl!(ctx) " *
        "(or optimize_opf!) and solve first"))
    return nothing
end

# Tolerances of an open gap (`BMOPFTools._global_gap_tolerance`). The values are
# the defaults of `solution.global_gap_rtol` and `solution.global_gap_abs`, with
# which `profile_solution` counts a supplied bound as closing the gap, and of
# the keywords `gap_rtol` and `gap_atol` of `bound_opf_global_optimum`, through
# which a caller who configured others passes them. They decide both findings
# that explain an open gap.
const _GB_OPEN_GAP_RTOL = BMOPFTools.GLOBAL_GAP_RTOL
const _GB_OPEN_GAP_ATOL = BMOPFTools.GLOBAL_GAP_ATOL

# Complementarity must make up at least this share of an open Lagrangian gap
# for `I.GLOBAL.GAP_FROM_COMPLEMENTARITY`: then tightening the solver alone
# would close more than half of the gap, which makes it the first thing to do.
const _GB_COMPLEMENTARITY_SHARE = 0.5

# `I.GLOBAL.GAP_FROM_COMPLEMENTARITY`, or `nothing`. The Lagrangian gap
# f(x̂) − LB splits into complementarity f(x̂) − L(x̂), the anchor correction
# and the price of the box (tech note, Section 4); the finding says that the
# first part dominates an open gap. It needs the Lagrangian bound to be the
# returned bound, because the decomposition does not describe the objective's
# box bound. The complementarity term is Σ yᵢ(gᵢ(x̂) − bᵢ) over the dualized
# rows: multipliers on limits that are not active, and residuals of rows
# that carry a multiplier (the quadratic equalities among them), so the
# message names both and both tolerances.
function _gb_complementarity_finding(terms, fstar, diagnostics;
                                     gap_rtol::Float64=_GB_OPEN_GAP_RTOL,
                                     gap_atol::Float64=_GB_OPEN_GAP_ATOL)
    get(diagnostics, "bound_source", nothing) == "lagrangian" || return nothing
    comp = get(terms, "complementarity", nothing)
    lag = get(terms, "lagrangian_bound", nothing)
    (comp === nothing || lag === nothing || fstar === nothing) && return nothing
    (isfinite(comp) && isfinite(lag) && isfinite(fstar)) || return nothing
    gap = fstar - lag
    tolerance = BMOPFTools._global_gap_tolerance(fstar, lag; atol=gap_atol, rtol=gap_rtol)
    gap > tolerance || return nothing
    comp >= _GB_COMPLEMENTARITY_SHARE * gap || return nothing
    rel = BMOPFTools._global_gap_relative(gap, fstar, lag; atol=gap_atol)
    amount = rel === nothing ? "$(gap)" : "$(gap), relative $(rel)"
    return _gb_finding(BMOPFTools.INFO, "I.GLOBAL.GAP_FROM_COMPLEMENTARITY",
        "The gap to the candidate ($amount) is mostly " *
        "complementarity ($(comp)): the solver left multipliers on limits that are " *
        "not active, or residuals on rows that carry a multiplier, so the gap reflects " *
        "the solver tolerances rather than the candidate. Solve again with tighter " *
        "tolerances (for Ipopt, `BMOPFTools.GLOBAL_BOUND_IPOPT_OPTIONS`: `tol = 1e-10`, " *
        "`constr_viol_tol = 1e-10`, `bound_relax_factor = 0`) before reading the gap.";
        detail=Dict{String,Any}("lagrangian_gap" => gap, "complementarity" => comp,
                                "share" => comp / gap, "gap_rtol" => gap_rtol,
                                "gap_atol" => gap_atol, "gap_tolerance" => tolerance))
end

# An eigenvalue counts as negative when it exceeds the rounding allowance of its
# own block this many times. The allowance has estimated parts (the eigensolver
# error, and the residual term of the penalty route) and was exceeded by up to
# a third on flat directions of the test cases; an order of magnitude leaves
# room for that.
const _GB_CURVATURE_ROUNDING_FACTOR = 10.0

# The candidate's objective is not resolved when it is at most this many times
# its residue, Σ|yᵢ(gᵢ(x̂) − bᵢ)| over the dualized rows plus the anchor's move onto
# the affine equalities. Near a KKT point of value f*, f(x̂) − f* is to first order
# a signed sum of those products, so with f* = 0 the ratio is at most one; the
# factor leaves room for the second-order terms.
const _GB_UNRESOLVED_OBJECTIVE_FACTOR = 2.0

# What the cost of curvature is relative to, in objective units: |f(x̂)|, or, where the
# candidate's convergence does not tell f(x̂) from zero, the largest distance from
# f(x̂) to a finite bound of the objective over the box, on either side: the lower
# one alone can equal the optimum. With f(x̂) = 0 up to the solver
# tolerance, every amount in the gap is solver residue as well, and compared
# with |f(x̂)| any residue would look like an open gap. The residue sums
# magnitudes: the complementarity term itself can cancel when the solver relaxes
# the limits. A residue of exactly zero leaves nothing to explain, and |f(x̂)|
# stays the scale.
function _gb_objective_scale(res)
    f = res.candidate_objective
    (res.residue > 0 && abs(f) <= _GB_UNRESOLVED_OBJECTIVE_FACTOR * res.residue) || return abs(f)
    ends = (get(res.terms, "objective_box_bound", -Inf), res.objective_upper())
    return maximum(abs(f - e) for e in ends if isfinite(e); init=abs(f))
end

# What the charge of block `b` pays for: negative curvature (`payment`) and
# rounding (`allowance`, what is left of the charge). The eigenvalue shows
# curvature when it is negative beyond rounding. The scaled test decides where
# the plain one does not: the plain eigenvalue can be lost in the rounding of a
# block that mixes coordinate scales. The charge is then partly rounding, so it
# counts as curvature only up to the cost of the curvature found. Returned with
# the eigenvalue and radius of the test that decided, and its coordinates.
function _gb_curvature_payment(b::_GbNegativeBlock)
    -b.eigenvalue > _GB_CURVATURE_ROUNDING_FACTOR * b.rounding &&
        return (; b.payment, allowance=0.0, b.eigenvalue, b.radius, coordinates="model")
    λ, ε, R = b.scaled()
    if -λ > _GB_CURVATURE_ROUNDING_FACTOR * ε
        payment = min(b.payment, -0.5 * λ * R^2)
        return (; payment, allowance=b.charged ? b.payment - payment : 0.0,
                eigenvalue=λ, radius=R, coordinates="divided_by_box_radius")
    end
    return (; payment=0.0, allowance=b.charged ? b.payment : 0.0,
            b.eigenvalue, b.radius, coordinates="model")
end

# What the curvature charge of an open Lagrangian gap consists of: negative
# curvature (`payment`) and the method's own allowance (`allowance`), or `nothing`
# where the gap is closed or the whole charge is below the threshold (no second
# eigendecomposition is then needed). The gap = f(x̂) − LB to
# the Lagrangian bound LB is open when it exceeds the tolerance τ shared with
# every other decision (`BMOPFTools._global_gap_tolerance`) and gap_rtol·s, with s
# of `_gb_objective_scale`: a gap that is residue of the solve is not explained by
# curvature. The threshold is max(τ, gap_rtol·max(s, gap)): an amount below τ
# does not keep the gap open, and one below gap_rtol·gap is negligible in it.
# With gap_atol = 0 and an objective that is identically zero nothing sets a
# scale, and every gap is open except one below the normal Float64 range, which
# is the bound's allowance for underflow. The
# allowance is the rounding charged per block plus `res.curvature_allowance`: the
# rounding of the entries of the kept block (penalty route), or what the proof's
# margin costs (verified path).
function _gb_curvature_account(res; gap_rtol::Float64=_GB_OPEN_GAP_RTOL,
                               gap_atol::Float64=_GB_OPEN_GAP_ATOL)
    fstar = res.candidate_objective
    lag = get(res.terms, "lagrangian_bound", nothing)
    (lag === nothing || fstar === nothing || !haskey(res, :curvature)) && return nothing
    gap = fstar - lag
    scale = _gb_objective_scale(res)
    tolerance = BMOPFTools._global_gap_tolerance(fstar, lag; atol=gap_atol, rtol=gap_rtol)
    (isfinite(gap) && gap > max(tolerance, gap_rtol * scale, floatmin(Float64))) || return nothing
    threshold = max(tolerance, gap_rtol * max(scale, gap))
    sum(b -> b.payment, res.curvature; init=res.curvature_allowance) > threshold || return nothing
    blocks = [_gb_curvature_payment(b) for b in res.curvature]
    payment = sum(b -> b.payment, blocks; init=0.0)
    allowance = sum(b -> b.allowance, blocks; init=res.curvature_allowance)
    (isfinite(payment) && isfinite(allowance)) || return nothing
    return (; gap, scale, threshold, blocks, payment, allowance)
end

# `I.GLOBAL.NEGATIVE_CURVATURE`, or `nothing`: the Lagrangian gap is open and
# the charge for negative curvature by itself keeps it open. The minimum of the
# Lagrangian over a block of its Hessian is charged −G_b R_b − ½(ε_b − λ_b)R_b²
# where λ_b − ε_b < 0. The second part is what the curvature costs: a flat block
# (λ_b = 0) without rounding would be charged only the first. The charge is
# split into curvature (P) and allowance (`_gb_curvature_account`), and either one
# alone above the threshold is reported, with its own message: a gap that is the
# method's allowance says nothing about the problem. P is not required
# to be the largest part of the gap: wrong multipliers add a gradient charge of
# first order in their error, which can exceed P while P alone still rules out
# closing the gap.
#
# Every term is in objective units. Scaling the coordinates by s divides λ_b by
# s² and multiplies R_b² by it, and scaling the objective scales all terms
# alike, so the decision depends on neither. (Where voltages and currents are
# scaled by different factors the bound itself can change, and the decision
# describes the bound that was computed.) The rounding allowance is formed from
# the entries of the block, so it scales with λ_b.
#
# The gap is that of the Lagrangian bound also when the objective's box bound
# is larger and is returned: the curvature is then a reason why the Lagrangian
# bound was not, and the message says which bound was returned. A gap that is
# closed or negative although P is large means a candidate outside its limits
# (a negative complementarity term); it is not what curvature explains.
function _gb_negative_curvature_finding(res; gap_rtol::Float64=_GB_OPEN_GAP_RTOL,
                                        gap_atol::Float64=_GB_OPEN_GAP_ATOL,
                                        account=_gb_curvature_account(res; gap_rtol, gap_atol))
    account === nothing && return nothing
    (; gap, scale, threshold, blocks, payment, allowance) = account
    curved = payment > threshold
    loose = allowance > threshold
    (curved || loose) || return nothing
    amount = curved ? (b -> b.payment) : (b -> b.allowance)
    costly = filter(b -> amount(b) > 0, blocks)     # none if the allowance is not per block
    big = isempty(costly) ? nothing : argmax(amount, costly)
    matrix = get(res.diagnostics, "min_reduced_eigenvalue_matrix", nothing)
    kept = matrix == "kept_block"
    returned = get(res.diagnostics, "bound_source", nothing) == "objective_box" ?
        " The bound returned is the objective's bound over the box, which is larger." : ""
    message = if curved
        (kept ? "The Lagrangian of the multipliers, with the penalty weight used, has negative " *
                "curvature on the coordinates the penalty route keeps," :
                "The Lagrangian of the multipliers has negative curvature on the affine " *
                "feasible directions,") *
        " which lowers the Lagrangian bound by $(payment); the gap from the " *
        "candidate's objective down to that bound is $(gap). The bound is still a lower " *
        "bound, but " *
        (kept ? "the penalty route cannot close its gap with these multipliers at this weight" :
                "this method cannot close its gap with these multipliers") *
        ". This is expected where the problem is genuinely nonconvex, and does not mean " *
        "that the candidate is poor." *
        (loose ? " The method's own allowance lowers the bound by a further $(allowance)." : "")
    else
        "The method's own allowance (for rounding, or on the verified path for the margin of " *
        "its proof) lowers the Lagrangian bound by $(allowance); the gap from the " *
        "candidate's objective down to that bound is $(gap). This amount alone keeps the gap " *
        "open, so the gap is not evidence of negative curvature. The bound is still a lower " *
        "bound. Another setting of `full_space` or `method` may give a tighter one."
    end
    return _gb_finding(BMOPFTools.INFO, "I.GLOBAL.NEGATIVE_CURVATURE", message * returned;
        detail=Dict{String,Any}("cause" => curved ? "curvature" : "allowance",
            "min_reduced_eigenvalue" => res.min_reduced_eigenvalue,
            "matrix" => matrix, "curvature_payment" => payment, "allowance_payment" => allowance,
            "lagrangian_gap" => gap, "share" => payment / gap, "objective_scale" => scale,
            "gap_rtol" => gap_rtol, "gap_atol" => gap_atol, "threshold" => threshold,
            "negative_blocks" => count(b -> b.payment > 0, blocks),
            "largest_block" => big === nothing ? nothing : Dict{String,Any}("eigenvalue" => big.eigenvalue,
                "radius" => big.radius, "payment" => amount(big),
                "coordinates" => big.coordinates)))
end

# `I.GLOBAL.NEGATIVE_CURVATURE` for a bound from optimized shifts, or `nothing`.
# That route forms no matrix whose eigenvalues would show the curvature: the
# shift is what makes the Hessian positive definite, and its cost at the
# candidate is the payment. Same gap and threshold as `_gb_curvature_account`.
function _gb_shift_cost_finding(res; gap_rtol::Float64, gap_atol::Float64)
    fs = get(res.diagnostics, "full_space", nothing)
    (fs !== nothing && get(fs, "route", nothing) == "optimized_shift" &&
     res.diagnostics["elimination"] == "full_space") || return nothing
    fstar = res.candidate_objective
    lag = res.terms["lagrangian_bound"]
    payment = fs["shift_cost"]
    gap = fstar - lag
    scale = _gb_objective_scale(res)
    tolerance = BMOPFTools._global_gap_tolerance(fstar, lag; atol=gap_atol, rtol=gap_rtol)
    (isfinite(gap) && gap > max(tolerance, gap_rtol * scale)) || return nothing
    threshold = max(tolerance, gap_rtol * max(scale, gap))
    payment > threshold || return nothing
    returned = get(res.diagnostics, "bound_source", nothing) == "objective_box" ?
        " The bound returned is the objective's bound over the box, which is larger." : ""
    return _gb_finding(BMOPFTools.INFO, "I.GLOBAL.NEGATIVE_CURVATURE",
        "The Lagrangian of the multipliers, with the penalty weight used, is not convex " *
        "enough on its own: the curvature added to $(fs["shifted_coordinates"]) boxed " *
        "coordinates lowers the Lagrangian bound by $(payment) at the candidate; the gap from " *
        "the candidate's objective down to that bound is $(gap). The bound is still a lower " *
        "bound, but this method cannot close its gap with these multipliers. This is expected " *
        "where the problem is genuinely nonconvex, and does not mean that the candidate is " *
        "poor." * returned;
        detail=Dict{String,Any}("cause" => "shift",
            "min_reduced_eigenvalue" => res.min_reduced_eigenvalue,
            "matrix" => "none", "curvature_payment" => payment, "allowance_payment" => 0.0,
            "lagrangian_gap" => gap, "share" => payment / gap, "objective_scale" => scale,
            "gap_rtol" => gap_rtol, "gap_atol" => gap_atol, "threshold" => threshold,
            "negative_blocks" => 0, "largest_block" => nothing))
end

# The bound on a snapshot the caller has taken; `t_snap` is the time the
# snapshot took, reported in the result's runtime.
function _gb_bound(ctx::OpfContext, snap::_QcqpSnapshot, t_snap::Float64;
        method::Symbol=:estimate,
        multipliers=:solver, dense_limit::Int=4000,
        max_basic_size::Int=typemax(Int), max_workspace_bytes::Real=8 * 2.0^30,
        max_variables::Int=200, shift_attempts::Int=20,
        full_space::Symbol=:auto, threads::Integer=1,
        shift_factorizations::Integer=_GB_FS_OPT_FACTORIZATIONS,
        gap_rtol::Real=_GB_OPEN_GAP_RTOL, gap_atol::Real=_GB_OPEN_GAP_ATOL)
    method in (:estimate, :verified) || throw(ArgumentError(
        "method must be :estimate or :verified, got $(repr(method))"))
    threads >= 1 || throw(ArgumentError("threads must be at least 1, got $(threads)"))
    shift_factorizations >= 0 || throw(ArgumentError(
        "shift_factorizations must be nonnegative, got $(shift_factorizations)"))
    (isfinite(gap_rtol) && gap_rtol >= 0) || throw(ArgumentError(
        "gap_rtol must be finite and nonnegative, got $(gap_rtol)"))
    (isfinite(gap_atol) && gap_atol >= 0) || throw(ArgumentError(
        "gap_atol must be finite and nonnegative, got $(gap_atol)"))
    gap_rtol, gap_atol = Float64(gap_rtol), Float64(gap_atol)
    t0 = time() - t_snap
    t1 = time()
    # The verified path refuses oversized models before the exact box is built.
    oversized = method === :verified && length(snap.variables) > max_variables
    box = oversized ? nothing : _qcqp_box(snap; exact=method === :verified)
    t_box = time() - t1
    t2 = time()
    res = oversized ? _qcqp_verified_lower_bound(snap; box=_QcqpBox(Float64[], Float64[],
                          String[], String[], BitVector(), NamedTuple[], Dict{Symbol,Int}(), 0),
                          multipliers=multipliers, max_variables=max_variables) :
          method === :verified ?
        _qcqp_verified_lower_bound(snap; box=box, multipliers=multipliers,
                                   max_variables=max_variables,
                                   shift_attempts=shift_attempts) :
        _qcqp_lower_bound(snap; box=box, multipliers=multipliers,
                          dense_limit=dense_limit, max_basic_size=max_basic_size,
                          max_workspace_bytes=max_workspace_bytes, full_space=full_space,
                          threads=Int(threads),
                          gap_atol=gap_atol, gap_rtol=gap_rtol,
                          shift_factorizations=Int(shift_factorizations))
    # Timed here and not taken from `res.seconds`, which covers only the stage
    # that produced `res`: the basis stage and the full-space stage may both run.
    t_bound = time() - t2
    rigor = method === :verified ? :verified : :estimate
    model = ctx.model
    findings = BMOPFTools.Finding[]
    if res.status == :infeasible
        push!(findings, _gb_finding(BMOPFTools.ERROR, "E.GLOBAL.PROVEN_INFEASIBLE",
            "The stored model has no feasible point: $(res.reason).";
            detail=get(res.diagnostics, "infeasibility", nothing)))
    elseif res.status == :inapplicable
        push!(findings, _gb_finding(BMOPFTools.INFO, "I.GLOBAL.NOT_APPLICABLE",
            "No lower bound: $(res.reason).";
            detail=get(res.diagnostics, "refusals", nothing) === nothing ? nothing :
                Dict{String,Any}("refusals" => res.diagnostics["refusals"])))
    elseif res.status == :indeterminate || haskey(res.diagnostics, "lagrangian_refusal")
        # A Lagrangian refusal keeps its warning when the objective's box
        # bound still gave a result: that bound is usually loose.
        code = haskey(res.diagnostics, "unboxed_nonbasic") ? "W.GLOBAL.UNBOXED_COORDINATE" :
               (snap.primal === nothing || haskey(res.diagnostics, "nonfinite_candidate")) ?
                   "W.GLOBAL.NO_CANDIDATE" :
               get(res.diagnostics, "nonfinite_bound", false) ? "W.GLOBAL.BOUND_NOT_FINITE" :
               get(res.diagnostics, "verified_too_large", false) ? "W.GLOBAL.VERIFIED_TOO_LARGE" :
               get(res.diagnostics, "curvature_unverified", false) ? "W.GLOBAL.CURVATURE_UNVERIFIED" :
               "W.GLOBAL.BASIS_UNVERIFIED"
        detail = haskey(res.diagnostics, "unboxed_nonbasic") ?
            Dict{String,Any}("variables" => res.diagnostics["unboxed_nonbasic"]) :
            haskey(res.diagnostics, "dependent_basis") ? res.diagnostics["dependent_basis"] :
            haskey(res.diagnostics, "nonfinite_candidate") ?
            Dict{String,Any}("nonfinite_coordinates" => res.diagnostics["nonfinite_candidate"]) :
            haskey(res.diagnostics, "terms") ?
            Dict{String,Any}("terms" => res.diagnostics["terms"]) : nothing
        msg = res.status == :indeterminate ? "No lower bound: $(res.reason)." :
            "No Lagrangian bound: $(res.diagnostics["lagrangian_refusal"]). The returned " *
            "bound is a lower bound on the objective over the box alone, which is usually loose."
        push!(findings, _gb_finding(BMOPFTools.WARNING, code, msg; detail=detail))
    end
    if res.status != :inapplicable
        st = string(JuMP.termination_status(model))
        if !(st in ("LOCALLY_SOLVED", "OPTIMAL"))
            push!(findings, _gb_finding(BMOPFTools.INFO, "I.GLOBAL.CANDIDATE_NOT_CONVERGED",
                "The solver status is $st. The method does not need a converged candidate " *
                "(weak duality holds for any sign-valid multipliers), but the multipliers " *
                "of an unconverged point usually give a loose result.";
                detail=Dict{String,Any}("termination_status" => st)))
        end
    end
    if res.dual_fallback && res.status == :bounded
        push!(findings, _gb_finding(BMOPFTools.WARNING, "W.GLOBAL.DUALS_UNAVAILABLE",
            "No solver duals were used; the bound uses zero multipliers and is usually loose."))
    elseif get(res.diagnostics, "nonfinite_duals", 0) > 0
        nf = res.diagnostics["nonfinite_duals"]
        push!(findings, _gb_finding(BMOPFTools.WARNING, "W.GLOBAL.DUALS_UNAVAILABLE",
            "The solver returned non-finite duals for $nf rows; they were replaced by zero, " *
            "which the method allows but which may loosen the result.";
            detail=Dict{String,Any}("nonfinite_duals" => nf)))
    end
    lb = res.lower_bound
    fstar = res.candidate_objective
    if res.status == :bounded
        account = _gb_curvature_account(res; gap_rtol, gap_atol)
        account === nothing || (res.diagnostics["curvature_allowance"] = account.allowance)
        nc = _gb_negative_curvature_finding(res; gap_rtol, gap_atol, account)
        nc === nothing || push!(findings, nc)
        nc === nothing && (nc = _gb_shift_cost_finding(res; gap_rtol, gap_atol);
                           nc === nothing || push!(findings, nc))
        cf = _gb_complementarity_finding(res.terms, fstar, res.diagnostics; gap_rtol, gap_atol)
        cf === nothing || push!(findings, cf)
    end
    # Exact difference, rounded up: with a verified lower bound and the
    # candidate's exactly evaluated objective (rounded up), gap < 0 proves the
    # candidate infeasible.
    gap = (lb === nothing || fstar === nothing || !isfinite(lb) || !isfinite(fstar)) ? nothing :
          _float_up(Rational{BigInt}(fstar) - Rational{BigInt}(lb))
    rel = gap === nothing ? nothing :
          BMOPFTools._global_gap_relative(gap, fstar, lb; atol=gap_atol)
    # The gap as a fraction of what the box alone leaves open. Unlike the
    # relative gap it does not depend on a constant in the objective, so it
    # compares cases; it decides nothing, because a wider box lowers it. The
    # bound is at least the box bound, so only rounding (the gap is rounded up)
    # can take it past 1; a candidate below the bound leaves nothing open.
    if gap !== nothing
        range = fstar - get(res.terms, "objective_box_bound", -Inf)
        isfinite(range) && range > gap_atol && (res.diagnostics["gap_box_fraction"] = clamp(gap / range, 0.0, 1.0))
    end
    provenance = merge(copy(snap.provenance), Dict{String,Any}(
        "per_unit" => ctx.bases !== nothing,
        "objective_units" => "objective units as stamped (currency/h for the default generation cost)",
        "multipliers" => multipliers isa Symbol ? string(multipliers) : "supplied",
        "method" => string(method),
    ))
    diagnostics = res.diagnostics
    box === nothing || (diagnostics["box_coverage"] = Dict{String,Any}(
        "boxed" => count(_boxed(box)), "explicitly_boxed" => count(box.explicit),
        "quadratic_box_rows" => Dict(string(k) => v for (k, v) in box.sos)))
    return BMOPFTools.OpfGlobalBound(res.status, rigor, res.reason, lb, fstar,
        provenance["objective_value"], gap, rel, res.min_reduced_eigenvalue,
        res.terms, diagnostics, findings, provenance,
        Dict{String,Float64}("snapshot" => t_snap, "box" => t_box,
                             "bound" => t_bound, "total" => time() - t0))
end

# Componentwise bound on |e| for B e = rhs with |rhs| ≤ s, from a sparse LU
# (UMFPACK: (Rs .* B)[p, q] = L U up to the factor residual Δ). For a
# triangular F, |F⁻¹| ≤ M(F)⁻¹ entrywise with M the comparison matrix (Higham,
# Thm 8.12), so |(LU)⁻¹ v| ≤ M(U)⁻¹ M(L)⁻¹ |v|, computed by substitution on
# nonnegative data (no cancellation). With e' = e[q] and v = (Rs .* rhs)[p]:
# LU e' = v + Δ e', so |e'| ≤ w + ρ‖e'‖∞𝟙 with w = M(U)⁻¹M(L)⁻¹|v| and
# ρ = ‖M(U)⁻¹M(L)⁻¹|Δ|𝟙‖∞ < 1, hence |e'| ≤ w + ρ‖w‖∞/(1 − ρ)·𝟙.
function _gb_sparse_error_bound(Bs, F, s::Vector{Float64})
    L = SparseArrays.sparse(F.L)
    U = SparseArrays.sparse(F.U)
    ML = _comparison(L)
    MU = _comparison(U)
    (ML === nothing || MU === nothing) && return (u=nothing, residual=Inf,
        reason="zero pivot in a factor")
    solve(v) = (LinearAlgebra.UpperTriangular(MU) \ (LinearAlgebra.LowerTriangular(ML) \ v)) .*
               (1 + _gamma(2 * size(L, 1) + 4)) .+ (2 * size(L, 1) + 4) * _ETA
    # Row scaling as a diagonal product: broadcasting a vector against a
    # sparse matrix allocates dense-sized buffers (≈ 200 GiB at 112k rows).
    Bp = (SparseArrays.spdiagm(0 => F.Rs) * Bs)[F.p, F.q]
    nzr = zeros(Int, size(L, 1))
    for i in SparseArrays.rowvals(L); nzr[i] += 1; end
    Δb = vec(sum(abs.(Bp - L * U); dims=2)) .+
         _gamma(maximum(nzr; init=0) + 2) .* vec(sum(abs.(L) * abs.(U) + abs.(Bp); dims=2)) .+
         (maximum(nzr; init=0) + 2) * size(L, 1) * _ETA
    ρ = maximum(solve(Δb); init=0.0)
    (isfinite(ρ) && ρ < 1) || return (u=nothing, residual=ρ,
        reason="factor residual bound ≥ 1")
    w = solve((abs.(F.Rs) .* s)[F.p])
    all(isfinite, w) || return (u=nothing, residual=ρ, reason="comparison bound overflowed")
    up = w .+ (ρ * maximum(w; init=0.0) / (1 - ρ))
    u = similar(up)
    u[F.q] = up
    return (u=u, residual=ρ, reason="")
end

"""
Solves with the sparse factors must carry at least this many correct digits
(as a relative size of the first refinement correction) for the norm estimate
of `_gb_sparse_error_estimate` to be used. The estimate's solves are refined
once, so their own relative error is about the square of the ratio: below
1e-4 that is 1e-8, far inside the factor `_GB_NORM_ESTIMATE_FACTOR`. On the
3,410-bus blocks of issue #731 the ratio is of order 1e-12.
"""
const _GB_SOLVE_ERROR_LIMIT = 1e-4

"""
The 1-norm estimator returns a lower bound on the norm. Higham (Accuracy and
Stability of Numerical Algorithms, 2nd ed., Section 15.3) reports the
single-column estimator within a factor 3 of the norm in almost all tests,
and the block estimator used here (Higham and Tisseur, "A Block Algorithm
for Matrix 1-Norm Estimation", SIAM J. Matrix Anal. Appl., 2000) is at least
as sharp on the matrices tried in the tests; matrices on which it is further
off exist. The estimate is multiplied by this factor.
"""
const _GB_NORM_ESTIMATE_FACTOR = 3.0

"""
Columns of the block 1-norm estimator. One column is Hager's method, whose
result on a matrix with many zero entries in `B⁻ᵀ𝟙` depends on the sign that
rounding gives those zeros (on `I + N + N²` of order 200 it returns 1 or 134
depending on the platform). The further columns start from ±1 vectors without
that symmetry; four cost four solves per step and were enough on every
variant of that matrix tried in the tests.
"""
const _GB_NORM_ESTIMATE_COLUMNS = 4

# Deterministic ±1 entries for the estimator's start and replacement columns
# (a 64-bit linear congruential generator, Knuth's MMIX constants): the same
# on every platform, and no dependency on a random number library.
mutable struct _GbSigns
    state::UInt64
end
function _gb_sign!(g::_GbSigns)
    g.state = g.state * 0x5851f42d4c957f2d + 0x14057b7ef767814f
    return (g.state >> 63) == 0 ? 1.0 : -1.0
end

# Estimate of ‖|B⁻¹| s‖∞, a bound on every component of |e| for B e = rhs
# with |rhs| ≤ s, from solves with the sparse LU `F` of `Bs`. This is the
# forward-error estimate of LAPACK's xGERFS: ‖|B⁻¹| s‖∞ = ‖B⁻¹ D_s‖∞ =
# ‖D_s B⁻ᵀ‖₁, estimated with the block 1-norm estimator of Higham and Tisseur
# (2000, Algorithm 2.4), which needs a few solves with B and Bᵀ per step. Not
# a proof: the estimator can underestimate (see `_GB_NORM_ESTIMATE_FACTOR`),
# and the solves are trusted when one step of iterative refinement changes
# them by less than `_GB_SOLVE_ERROR_LIMIT` relative (the refused case is a
# block too ill conditioned for its factors). Returns `u` (one value for all
# components, `nothing` when refused), the unscaled `estimate` and the
# largest refinement `ratio` seen.
function _gb_sparse_error_estimate(Bs, F, s::Vector{Float64};
                                   columns::Int=_GB_NORM_ESTIMATE_COLUMNS)
    n = length(s)
    ratio = 0.0
    Bt = SparseArrays.sparse(Bs')
    Ft = F'
    # One solve with one refinement step; records the relative correction.
    function refined(Fx, Mx, v)
        x = Fx \ v
        d = Fx \ (v - Mx * x)
        nx = LinearAlgebra.norm(x, Inf)
        nd = LinearAlgebra.norm(d, Inf)
        ratio = max(ratio, nx == 0 ? (nd == 0 ? 0.0 : Inf) : nd / nx)
        return x + d
    end
    Y(v) = s .* refined(Ft, Bt, v)            # D_s B⁻ᵀ v
    Yt(v) = refined(F, Bs, s .* v)            # B⁻¹ D_s v
    refuse(why) = (u=nothing, estimate=NaN, ratio=ratio, reason=why)
    notfinite = "a solve with the factors is not finite"
    t = clamp(columns, 1, n)
    signs = _GbSigns(0x9e3779b97f4a7c15)
    parallel(a, b) = abs(LinearAlgebra.dot(a, b)) == n          # ±1 vectors
    X = [j == 1 ? fill(1 / n, n) : [_gb_sign!(signs) / n for _ in 1:n] for j in 1:t]
    S = [zeros(n) for _ in 1:t]
    tried = falses(n)
    ind = zeros(Int, t)
    best = 0
    est = 0.0
    for it in 1:5
        Ys = [Y(x) for x in X]
        all(y -> all(isfinite, y), Ys) || return refuse(notfinite)
        norms = [sum(abs, y) for y in Ys]
        jb = argmax(norms)
        (it > 1 && norms[jb] <= est) && break
        (norms[jb] > est || it == 2) && (best = ind[jb])
        est = norms[jb]
        Sold = S
        S = [[v < 0 ? -1.0 : 1.0 for v in y] for y in Ys]
        # Every sign vector parallel to an earlier one: nothing new to learn.
        all(sv -> any(o -> parallel(sv, o), Sold), S) && break
        # A column parallel to another, or to an earlier one, is replaced.
        for j in 1:t, _ in 1:8
            (any(o -> parallel(S[j], o), Sold) ||
             any(i -> parallel(S[j], S[i]), 1:j-1)) || break
            S[j] = [_gb_sign!(signs) for _ in 1:n]
        end
        Zs = [Yt(sv) for sv in S]
        all(z -> all(isfinite, z), Zs) || return refuse(notfinite)
        h = [maximum(abs(z[i]) for z in Zs) for i in 1:n]
        (it > 1 && best > 0 && maximum(h) == h[best]) && break
        order = sortperm(h; rev=true)
        all(i -> tried[i], view(order, 1:t)) && break
        fresh = [i for i in order if !tried[i]]
        ind = fresh[1:min(t, length(fresh))]
        length(ind) < t && (ind = vcat(ind, order[1:t-length(ind)]))
        X = [(e = zeros(n); e[i] = 1.0; e) for i in ind]
        tried[ind] .= true
    end
    # Higham's alternating vector guards against the starting vectors' blind
    # spots.
    if n > 1
        alt = [(isodd(i) ? 1.0 : -1.0) * (1 + (i - 1) / (n - 1)) for i in 1:n]
        ya = Y(alt)
        all(isfinite, ya) || return refuse(notfinite)
        est = max(est, 2 * sum(abs, ya) / (3n))
    end
    (isfinite(ratio) && ratio < _GB_SOLVE_ERROR_LIMIT) || return refuse(
        "a refinement step changed a solve by $(ratio) relative, limit $(_GB_SOLVE_ERROR_LIMIT)")
    u = _GB_NORM_ESTIMATE_FACTOR * est * (1 + ratio)
    isfinite(u) || return refuse("the norm estimate is not finite")
    return (u=u, estimate=est, ratio=ratio, reason="")
end

function _comparison(Tm)
    Mc = -abs.(Tm)
    for i in 1:size(Tm, 1)
        d = abs(Tm[i, i])
        d == 0 && return nothing
        Mc[i, i] = d
    end
    return Mc
end

# Connected components of the coupling graph of M (k × k): i and j are
# coupled when M[i, j] or Merr[i, j] is nonzero.
function _gb_blocks(M, Merr)
    k = size(M, 1)
    parent = collect(1:k)
    find(i) = (while parent[i] != i; parent[i] = parent[parent[i]]; i = parent[i]; end; i)
    for j in 1:k, i in 1:j-1
        (M[i, j] != 0 || Merr[i, j] != 0) || continue
        a, b = find(i), find(j)
        a != b && (parent[a] = b)
    end
    groups = Dict{Int,Vector{Int}}()
    for i in 1:k
        push!(get!(groups, find(i), Int[]), i)
    end
    return sort!(collect(values(groups)); by=first)
end

# Column blocks of 1:k, bounding the size of n×(block) temporaries.
_gb_column_blocks(k; size=64) = (c:min(c + size - 1, k) for c in 1:size:k)

# Zᵀ X for Z with Z[J, :] = −T, Z[K, :] = I (X a vector or a matrix).
function _gb_Zt(T, J, K, X)
    out = X[K, :]
    isempty(J) || (out .-= T' * X[J, :])
    return X isa AbstractVector ? vec(out) : out
end

# |Z|ᵀ X, given absT = |T| (formed once: rebuilding it per call and block
# allocated hundreds of GiB on a 100k-variable model).
function _gb_absZt(absT, J, K, X)
    out = Matrix{Float64}(X[K, :])
    isempty(J) || (out .+= absT' * X[J, :])
    return X isa AbstractVector ? vec(out) : out
end

# The columns `cols` of Z as a dense n × length(cols) matrix.
function _gb_Zcols(T, J, K, cols, n)
    Zb = zeros(n, length(cols))
    isempty(J) || (Zb[J, :] .= .-T[:, cols])
    for (q, c) in enumerate(cols)
        Zb[K[c], q] = 1.0
    end
    return Zb
end
