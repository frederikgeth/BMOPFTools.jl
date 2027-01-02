# Full-space first stage of the Lagrangian lower bound (issues #590, #731).
#
# The basis path (global_bound_lagrangian.jl) eliminates the affine equalities
# A x = b through a basis of A, which costs a sparse QR and a dense block
# B⁻¹N. This stage needs neither. It dualizes every row, the affine
# equalities included (with the solver's multipliers), and adds the penalty
#
#     P(x) = σ/2 ‖Â x − b̂‖²,        Â = S A, b̂ = S b, S a power-of-two row scaling,
#
# which is zero at every feasible point. So for feasible x
#
#     f(x) ≥ L(x) = L(x) + P(x) =: q(x),   ∇²q = K = ∇²L + σ ÂᵀÂ.
#
# The coordinates are split into U (factored) and C (kept, all boxed). With
# d = x − x̂ at the candidate x̂ and any vector z and matrix W, the
# substitution d_U = z + W d_C + e is an identity:
#
#     q(x̂ + d) = q(x̂) + c₀ + ĝᵀd_C + ½ d_CᵀM d_C
#                + eᵀ(r_z + R_W d_C) + ½ eᵀK_UU e,
#     c₀ = g_Uᵀz + ½ zᵀK_UU z,       r_z = g_U + K_UU z,   R_W = K_UU W + K_UC,
#     ĝ  = g_C + Wᵀ r_z + K_CU z,     M   = K_CC + WᵀK_UU W + WᵀK_UC + K_CU W.
#
# If K_UU ⪰ θ D_U² with θ > 0 (D the square roots of the diagonal of K), the
# terms in e are at least −‖D_U⁻¹(r_z + R_W d_C)‖² / (2θ) for every e, and the
# kept block is bounded over its box by the eigenvalue penalty of the basis
# path. z ≈ −K_UU⁻¹g_U and W ≈ −K_UU⁻¹K_UC make the residuals small, but the
# inequality holds for any z and W: the accuracy of the solves affects the
# tightness of the result, not its validity. What the result does rest on is
# the test K_UU ⪰ θ D_U² (a sparse Cholesky of the scaled, shifted block, with
# allowances for its rounding and for the assembly of K) and the allowances
# on the computed quantities. Like the basis path this is a Float64
# computation with allowances, not an outward-rounded enclosure:
# `rigor = :estimate`.
#
# M is formed without storing W, as K_CC + K_CU W + WᵀR_W (the same matrix,
# since K_UU W = R_W − K_UC). The rounding of K_CC + K_CU W is bounded
# entrywise (γₙ-style) and charged with the box radius of each kept
# coordinate, ½ ρᵀ|E|ρ. The last term, WᵀR_W, is a product with a residual
# that is itself at rounding level; it is estimated from its computed parts
# with a safety factor, not bounded (see `_gb_fs_attempt`).
#
# The minimum over e ignores the box on the factored coordinates. That costs
# nothing where K_UU is safely positive definite, which is the case this
# stage is for: a Lagrangian that is convex on the affine set apart from a few
# flat boxed coordinates. Where the penalized Hessian has negative
# eigenvalues the kept block would have negative curvature, charged without
# those boxes: the stage abandons that weight, and when no weight gives a
# bound the basis path, which keeps every free coordinate in its dense block
# with its box, takes over.
#
# Forming W costs one solve per kept coordinate. Where that is expensive the
# stage first tries a route without it (`_gb_fs_shift`). For s ≥ 0 on boxed
# coordinates and S = diag(s), every x in the box satisfies
#
#     q(x) ≥ q(x) − ½ Σⱼ sⱼ (xⱼ − loⱼ)(hiⱼ − xⱼ),
#
# whose Hessian is K + S. If K + S ⪰ θ D² with θ > 0, the identity above with
# no kept coordinate bounds the right-hand side over all x. The shift costs at
# most ⅛ Σ sⱼ (hiⱼ − loⱼ)², so it is used only when the smallest one that makes
# the matrix positive definite leaves the bound within the acceptance gap.
#
# Where both routes leave the gap open, which negative curvature usually
# causes, the shifts of all boxed coordinates and the multipliers of the
# affine equalities are optimized (`_gb_fs_optimize`). Any s ≥ 0 and any
# multipliers give a valid bound, so the optimization needs no allowances: the
# bound is computed from its result by the same steps as for the plain shift.

"""
Scaled pivot threshold of the full-space stage: the factored block must
satisfy `D⁻¹ K_UU D⁻¹ − θ I ≻ 0` with `D² = diag(K)`. On unit-diagonal scale
1e-9 is seven orders above the rounding of the factorization (about 1e-16
times a few hundred nonzeros per row) and below the curvature the penalty
leaves on a coordinate that an equality determines (order 1). On the
3,410-bus and 9,373-bus models where it was measured, the coordinates below
it are boxed variables with a zero column in `K`.
"""
const _GB_FS_PIVOT = 1e-9

"""
Penalty weights tried by the full-space stage, in this order, as multiples of
the largest entry of `|∇²L|` (1 if the Lagrangian is affine). The bound is
valid for any positive weight. A larger weight makes the factored block
positive definite more easily (Finsler's lemma needs it large enough), but
the kept block is a difference of terms of the size of the weight, so each
decade costs a digit of its curvature. The weights are tried in ascending
order, the largest bound is kept, and the loop stops at the first bound
within the acceptance tolerance of the candidate (`_GB_FS_ACCEPT_GAP_RTOL` and
`gap_atol`).
"""
const _GB_FS_WEIGHTS = (1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8)

# Rounds of the kept-set proposal (each costs two sparse factorizations).
const _GB_FS_ROUNDS = 40

# Columns of W formed together, and the dense arrays of (component size ×
# that many columns) one worker holds while it forms them: five buffers
# (`_GbFsBuffers`) and four of a CHOLMOD solve (copy of the right-hand side,
# solution, workspace, returned array).
const _GB_FS_BLOCK = 64
const _GB_FS_BLOCK_ARRAYS = 9

"""
Size of the kept block's formation (sum over the components of the factored
block of their size times the kept coordinates coupled to them) from which the
diagonal-shift route is tried first. Below it the kept block takes about a
second or less and its bound is tighter. A cost rule only.
"""
const _GB_FS_SHIFT_WORK = 2e7

# Largest weight the shift route tries: the shift it needs grows in proportion
# to the weight, because it must exceed the pivot threshold on the scale of K.
const _GB_FS_SHIFT_MAX_WEIGHT = 1e5

"""
Smallest scaled pivot threshold of the shift route. The shift, and so its cost,
is proportional to the threshold; the kept-block route's 1e-9 would cost a
hundred times more. The threshold is raised to three times the rounding
allowances of the definiteness test where those need it (they were 1e-12 to
3e-12 on models of 9,374 to 171,846 variables), up to `_GB_FS_PIVOT`.
"""
const _GB_FS_SHIFT_PIVOT = 1e-11

# Shifts tried, as fractions of the acceptance gap: 10^(-i/4) for i = 0, …, 16.
const _GB_FS_SHIFT_GRID = 16

# Penalty weights of the optimized shifts: the first at which some shift makes
# the penalized Hessian positive definite is used.
const _GB_FS_OPT_WEIGHTS = (1e4, 1e5)

"""
Default limit on the factorizations of the optimized shifts. A count and not a
time, so that the result does not depend on the speed of the machine. A
trade-off measured on ten models with negative curvature: 300 took up to
1.6 times as long to optimize for a gap at most 1.9 times smaller, and 100
left gaps up to 10 times larger.
"""
const _GB_FS_OPT_FACTORIZATIONS = 200

# Settings of the optimization. None affects the validity of the bound.
const _GB_FS_OPT_SHRINK = 0.4       # barrier parameter from one level to the next
const _GB_FS_OPT_STEPS = 25         # most steps on one level
const _GB_FS_OPT_MEMORY = 20        # L-BFGS pairs
const _GB_FS_OPT_DECREMENT = 0.1    # a level ends at this predicted gain per μn
const _GB_FS_OPT_BARRIER = 1e-6     # last μn, relative to the objective
const _GB_FS_OPT_STALL = 0.02       # least relative gain in the gap over two levels
const _GB_FS_OPT_TRIAL = 60         # factorizations before a hopeless run is given up

# Solver multipliers per snapshot row, and whether zeros replaced missing ones.
function _gb_multipliers(snap::_QcqpSnapshot, multipliers)
    if multipliers === :solver
        return snap.has_duals ? ([r.dual === nothing ? 0.0 : r.dual for r in snap.rows], false) :
                                (zeros(length(snap.rows)), true)
    elseif multipliers === :zero
        return (zeros(length(snap.rows)), true)
    end
    length(multipliers) == length(snap.rows) || throw(ArgumentError(
        "multipliers must have one entry per snapshot row"))
    all(isfinite, multipliers) || throw(ArgumentError(
        "supplied multipliers must be finite"))
    return (Float64.(multipliers), false)
end

_gb_fs_wanted(snap, full_space::Symbol, dense_limit::Int) =
    full_space === :always ||
    (full_space === :auto &&
     count(r -> _is_equality(r) && _is_affine(r.poly), snap.rows) > dense_limit)

# Row counts of a sparse matrix.
function _gb_row_counts(M::SparseArrays.SparseMatrixCSC)
    c = zeros(Int, size(M, 1))
    for i in SparseArrays.rowvals(M); c[i] += 1; end
    return c
end

"""
Eigenvalue of the unit-diagonal penalized Hessian below which the stage reads
negative curvature rather than a flat direction. The number of eigenvalues
below `-δ` is the number of negative pivots of an LDLᵀ of the matrix shifted
by `+δ` (Sylvester's law of inertia); with the shift, flat directions have
pivots near `δ` and not near zero, so the count is not spoiled by the growth
that follows a tiny pivot. A cost heuristic only: such an eigenvalue means
the kept block would have negative curvature, which the stage charges without
the boxes of the factored coordinates, so the weight is abandoned after one
factorization instead of after the kept block is formed.
"""
const _GB_FS_NEGATIVE_PIVOT = 1e-6

# Proposal of the kept set: boxed coordinates whose pivot in an LDLᵀ of the
# scaled block `Ks[U, U] − θ I` is not positive. An unboxed coordinate cannot
# be kept (it has no radius): its boxed neighbors in `Ks` are kept instead.
# Returns the kept mask and the Cholesky factor of the final `Ks[U, U] − θ I`,
# or `nothing` for the factor when no positive definite block was found, with
# `negative` the number of eigenvalues below `-_GB_FS_NEGATIVE_PIVOT` counted
# in the first round (the proposal stops there when it is not zero). A proposal only: the
# caller's allowances decide whether the block is accepted.
function _gb_fs_kept_set(Ks::SparseArrays.SparseMatrixCSC, boxed::AbstractVector{Bool},
                         C0::AbstractVector{Bool}, θ::Float64)
    C = collect(Bool, C0)
    rows = SparseArrays.rowvals(Ks)
    flagged_unboxed = 0
    nfact = 0
    done(factor, round; negative=0) = (C=C, U=findall(!, C), factor=factor, rounds=round,
        flagged_unboxed=flagged_unboxed, factorizations=nfact, negative=negative)
    for round in 1:_GB_FS_ROUNDS
        U = findall(!, C)
        isempty(U) && return done(nothing, round)
        KU = LinearAlgebra.Symmetric(Ks[U, U])
        nfact += 1
        Fc = LinearAlgebra.cholesky(KU; shift=-θ, check=false)
        LinearAlgebra.issuccess(Fc) && return done(Fc, round)
        # The LDLᵀ factorizations below have the same pattern: they refactor
        # Fc in place, reusing its symbolic analysis (fill-reducing ordering
        # and elimination tree), which gives the same permutation and pivots
        # as a fresh analysis.
        F = Fc
        if round == 1
            nfact += 1
            LinearAlgebra.ldlt!(F, KU; shift=_GB_FS_NEGATIVE_PIVOT, check=false)
            if LinearAlgebra.issuccess(F)
                negative = count(<(0), LinearAlgebra.diag(SparseArrays.sparse(F.LD)))
                negative > 0 && return done(nothing, round; negative)
            end
        end
        nfact += 1
        LinearAlgebra.ldlt!(F, KU; shift=-θ, check=false)
        if !LinearAlgebra.issuccess(F)      # an exactly zero pivot: move the shift
            nfact += 1
            LinearAlgebra.ldlt!(F, KU; shift=-θ * (1 + 2.0^-10), check=false)
        end
        LinearAlgebra.issuccess(F) || break
        D = Vector(LinearAlgebra.diag(SparseArrays.sparse(F.LD)))
        bad = U[F.p[findall(<=(0), D)]]
        isempty(bad) && (bad = U[F.p[[argmin(D)]]])
        added = 0
        for j in bad
            if boxed[j]
                C[j] || (C[j] = true; added += 1)
            else
                flagged_unboxed += 1
                for i in rows[SparseArrays.nzrange(Ks, j)]
                    (boxed[i] && !C[i]) && (C[i] = true; added += 1)
                end
            end
        end
        added == 0 && break
    end
    return done(nothing, _GB_FS_ROUNDS)
end

"""
    _gb_full_space_bound(snap, box; multipliers, max_workspace_bytes, weights, threads) -> NamedTuple or nothing

The full-space first stage (see the file header). Returns `nothing` when the
snapshot fails a precondition that the basis path reports (unsupported rows,
no objective, no finite candidate). Otherwise a result with the fields of
`_qcqp_lagrangian_lower_bound`: `status = :bounded` when the stage gives a
bound, `:indeterminate` with a `reason` when it refuses (no positive definite
factored block, negative eigenvalues of the penalized Hessian, or a workspace
above the limit) at every weight of `weights`. `diagnostics["full_space"]` describes the attempt in both
cases. `threads` caps the tasks that form the kept block; it does not change the result.
The diagonal-shift route is tried first when forming the kept block is at least
`shift_work`, and its bound is returned only within `gap_atol` and the smaller
of `gap_rtol` and `_GB_FS_ACCEPT_GAP_RTOL`. When the gap is still open the shifts
are optimized with at most about `shift_factorizations` factorizations (0: not
at all), and the larger bound is returned.
"""
function _gb_full_space_bound(snap::_QcqpSnapshot, box::_QcqpBox;
                              multipliers=:solver, max_workspace_bytes::Real=8 * 2.0^30,
                              weights=_GB_FS_WEIGHTS, threads::Int=1,
                              gap_atol::Float64=_GB_OPEN_GAP_ATOL,
                              gap_rtol::Float64=_GB_FS_ACCEPT_GAP_RTOL,
                              shift_work::Float64=_GB_FS_SHIFT_WORK,
                              shift_factorizations::Int=_GB_FS_OPT_FACTORIZATIONS)
    t0 = time()
    (isempty(_gb_impossible_rows(snap)) && isempty(snap.refusals) &&
     snap.objective !== nothing && snap.primal !== nothing &&
     all(isfinite, snap.primal)) || return nothing
    x = snap.primal
    n = length(x)
    fobj = snap.objective
    fstar = _candidate_objective_up(fobj, x)
    ys, fallback = _gb_multipliers(snap, multipliers)
    nonfinite = count(!isfinite, ys)
    nonfinite > 0 && (ys = [isfinite(y) ? y : 0.0 for y in ys])

    # ── Lagrangian with every row dualized ─────────────────────────────────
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
    nd = 0; nneg = 0; comp = 0.0; residue = 0.0
    AI, AJ, AV = Int[], Int[], Float64[]
    Ac = Float64[]; Ab = Float64[]          # scaled constant and right-hand side
    for (q, r) in enumerate(snap.rows)
        if _is_equality(r) && _is_affine(r.poly)
            ia = SparseArrays.nonzeroinds(r.poly.a)
            va = SparseArrays.nonzeros(r.poly.a)
            big = maximum(abs, va; init=0.0)
            if big > 0 && isfinite(big)
                s = 2.0^(-exponent(big))        # exact scaling
                push!(Ac, s * r.poly.constant); push!(Ab, s * r.lo)
                i = length(Ab)
                for (j, v) in zip(ia, va)
                    push!(AI, i); push!(AJ, j); push!(AV, s * v)
                end
            end
        end
        y, side = _gb_side(r, ys[q])
        ys[q] != y && (nneg += 1)
        y == 0 && continue
        nd += 1
        add_poly!(r.poly, -y, side)
        cr = y * ((r.value === nothing ? _poly_value(r.poly, x) : r.value) - side)
        comp += cr; residue += abs(cr)
    end
    H = SparseArrays.sparse(HI, HJ, HV, n, n)
    Habs = SparseArrays.sparse(HI, HJ, HA, n, n)
    Hcnt = SparseArrays.sparse(HI, HJ, ones(length(HI)), n, n)
    Herr = copy(Habs)
    SparseArrays.nonzeros(Herr) .*= _gamma.(SparseArrays.nonzeros(Hcnt) .+ 1)
    SparseArrays.nonzeros(Herr) .+= (SparseArrays.nonzeros(Hcnt) .+ 1) .* _ETA
    qerr = _gamma.(qC .+ 1) .* qA .+ (qC .+ 1) .* _ETA
    cerr = _gamma(cC + 1) * cA + (cC + 1) * _ETA
    m = length(Ab)
    Ah = SparseArrays.sparse(AI, AJ, AV, m, n)
    absAh = abs.(Ah)
    diag = Dict{String,Any}("n_variables" => n, "equality_rows" => m,
        "elimination" => "full_space", "nonfinite_duals" => nonfinite)
    fs = Dict{String,Any}("status" => "refused")
    diag["full_space"] = fs
    refuse(why) = (fs["reason"] = why; fs["seconds"] = time() - t0;
        (; status=:indeterminate, reason="the full-space stage refused: " * why,
           lower_bound=nothing, candidate_objective=fstar, min_reduced_eigenvalue=nothing,
           terms=Dict{String,Float64}(), diagnostics=diag, dual_fallback=fallback,
           seconds=time() - t0))
    (all(isfinite, SparseArrays.nonzeros(Herr)) && all(isfinite, qerr) && isfinite(cerr)) ||
        return refuse("a term of the Lagrangian is not finite")

    # ── Value and gradient at the candidate ────────────────────────────────
    ax = abs.(x)
    absH = abs.(H)
    nnzrow = maximum(diff(H.colptr); init=0)
    Hx = H * x
    L0 = cL + LinearAlgebra.dot(qL, x) + 0.5 * LinearAlgebra.dot(x, Hx)
    L0err = cerr + LinearAlgebra.dot(qerr, ax) + 0.5 * LinearAlgebra.dot(ax, Herr * ax) +
            _gamma(n + nnzrow + 3) * (abs(cL) + LinearAlgebra.dot(abs.(qL), ax) +
                                      0.5 * LinearAlgebra.dot(ax, absH * ax)) +
            (n * (nnzrow + 2) + 3) * _ETA
    # Scaled equality residuals a·x + c − b and a bound on their rounding.
    nzA = _gb_row_counts(Ah)
    res = (Ah * x + Ac) - Ab
    reserr = _gamma.(nzA .+ 3) .* (absAh * ax + abs.(Ac) + abs.(Ab)) .+ (nzA .+ 3) .* _ETA
    pc = maximum(diff(Ah.colptr); init=0)      # most rows that share one variable
    gL = qL + Hx
    gLerr = qerr + Herr * ax + _gamma(nnzrow + 2) * (absH * ax + abs.(qL)) .+
            (nnzrow + 2) * _ETA
    AtA = Ah' * Ah
    absAtA = absAh' * absAh
    hscale = maximum(abs, SparseArrays.nonzeros(H); init=0.0)
    hscale = (hscale > 0 && isfinite(hscale)) ? hscale : 1.0
    # Inert coordinates: no stored term of the Lagrangian (no linear term, no
    # curvature entry) and no affine equality. Their rows and columns of the
    # penalized Hessian and their gradient entries are exactly zero for every
    # weight, so they are kept with a zero radius whatever their box (as in
    # the basis elimination, `_qcqp_basis_lower_bound`).
    inert = [qC[j] == 0 && isempty(SparseArrays.nzrange(Hcnt, j)) &&
             isempty(SparseArrays.nzrange(Ah, j)) for j in 1:n]
    diag["inert_coordinates"] = count(inert)
    boxed = [inert[j] || (isfinite(box.lo[j]) && isfinite(box.hi[j])) for j in 1:n]
    ρ = [inert[j] ? 0.0 :
         boxed[j] ? max(abs(box.lo[j] - x[j]), abs(box.hi[j] - x[j])) * (1 + _gamma(2)) : Inf
         for j in 1:n]

    # Every weight gives a valid bound, so the largest is kept; the loop stops
    # at the first weight whose bound is within the acceptance gap of the
    # candidate (`_GB_FS_ACCEPT_GAP_RTOL`). It also stops when two consecutive
    # weights leave the kept block with negative curvature that the larger
    # weight did not halve: the kept block's curvature is nondecreasing in the
    # weight and tends to that of the Lagrangian on the affine set, so a
    # larger weight is not expected to remove it (a cost rule only).
    prev_negative = 0.0
    last = nothing
    best = nothing
    tried = 0
    attempts = Dict{String,Any}[]
    fs["attempts"] = attempts
    prepare(σ, ks) = _gb_fs_prepare(σ, H, absH, Herr, AtA, absAtA, Ah, absAh, res, reserr,
                                    gL, gLerr, pc, boxed, ks)
    function lower(out)
        parts = (L0, -L0err, out.c0, -out.c0err, -out.eloss, out.kept_penalty)
        all(isfinite, parts) || return nothing
        lb = sum(parts)
        lb = prevfloat(lb - (_gamma(8) * sum(abs, parts) + 8 * _ETA))
        return isfinite(lb) ? lb : nothing
    end

    # The diagonal shift, over the weights in ascending order. The kept sets
    # are stored for the kept-block route below, which runs when no weight
    # gives a shifted bound within the acceptance gap.
    #
    # `defer`: where the early weights show that neither route will close the
    # gap, the optimized shifts run before the remaining weights, which then run
    # only if the shifts gain nothing. The objective's box bound is returned when
    # it is the largest, so where it closes the gap, or lies above the candidate,
    # there is nothing to gain from them. A caller who asks for less than the
    # acceptance gap gets the tighter kept block first.
    accepted(lb) = fstar - lb <= BMOPFTools._global_gap_tolerance(fstar, lb;
        atol=gap_atol, rtol=_GB_FS_ACCEPT_GAP_RTOL)
    ebox = _objective_box_bound(fobj, box.lo, box.hi)
    known = ebox === nothing ? -Inf : _float_down(ebox)
    defer = shift_factorizations > 0 && !accepted(known) && gap_rtol >= _GB_FS_ACCEPT_GAP_RTOL
    kept_sets = Dict{Float64,Any}()
    unshifted = Set{Float64}()          # weights at which no small shift was enough
    shift_rtol = min(gap_rtol, _GB_FS_ACCEPT_GAP_RTOL)
    tol = BMOPFTools._global_gap_tolerance(fstar, fstar; atol=gap_atol, rtol=shift_rtol)
    for weight in weights
        (weight <= _GB_FS_SHIFT_MAX_WEIGHT && tol > 0 && isfinite(shift_work)) || break
        σ = weight * hscale
        ta = time()
        prep = prepare(σ, nothing)
        haskey(prep, :ks) && (kept_sets[weight] = prep.ks)
        if !prep.ok
            defer && _gb_fs_no_block(prep) && break
            continue
        end
        _gb_fs_work(prep.K, prep.Ks, prep.ks) >= shift_work || break
        out = _gb_fs_shift(σ, prep, box, x, inert, ρ, tol)
        push!(attempts, Dict{String,Any}("penalty_weight" => σ, "seconds" => time() - ta,
            "route" => "diagonal_shift", "outcome" => out.ok ? "bound" : out.why,
            "kept_coordinates" => count(prep.ks.C)))
        out.ok || (push!(unshifted, weight); continue)
        lb = lower(out)
        lb === nothing && continue
        if fstar - lb <= BMOPFTools._global_gap_tolerance(fstar, lb; atol=gap_atol, rtol=shift_rtol)
            best = (; lb, out, σ)
            break
        end
        attempts[end]["outcome"] = "a bound outside the acceptance gap"
    end
    shifted = best !== nothing

    route = shifted ? "diagonal_shift" : "kept_block"

    # The kept block over the weights `ws`. Returns the weights it left out.
    # With `defer` it stops where the optimized shifts are the better use of
    # the time: before an expensive kept block at a weight where no shift within
    # the acceptance gap was enough, and after a weight without a positive
    # definite factored block, because a larger weight flags more coordinates.
    function kept_block!(ws; defer::Bool)
        for (i, weight) in enumerate(ws)
            local σ, ta, prep, out, lb, negative
            defer && weight in unshifted && return ws[i:end]
            σ = weight * hscale
            tried += 1
            ta = time()
            prep = prepare(σ, get(kept_sets, weight, nothing))
            out = prep.ok ? _gb_fs_attempt(σ, prep, ρ, max_workspace_bytes, threads) : prep
            last = out
            push!(attempts, Dict{String,Any}("penalty_weight" => σ, "seconds" => time() - ta,
                "route" => "kept_block", "outcome" => out.ok ? "bound" : out.why,
                "kept_coordinates" => get(out, :k, nothing)))
            if !prep.ok
                defer && _gb_fs_no_block(prep) && return ws[i+1:end]
                continue
            end
            out.ok || continue
            lb = lower(out)
            lb === nothing && continue
            if best === nothing || lb > best.lb
                best = (; lb, out, σ)
                route = "kept_block"
            end
            fstar - best.lb <= BMOPFTools._global_gap_tolerance(fstar, best.lb;
                atol=gap_atol, rtol=_GB_FS_ACCEPT_GAP_RTOL) && break
            negative = out.λmin < -out.εmax ? -out.λmin : 0.0
            if negative > 0 && prev_negative > 0 && negative > prev_negative / 2
                fs["stopped"] = "negative curvature of the kept block persists (λ_min = $(out.λmin))"
                break
            end
            prev_negative = negative
        end
        return ws[1:0]
    end

    left = shifted ? weights[1:0] : kept_block!(weights; defer)
    best === nothing || (known = max(known, best.lb))

    # Optimized shifts, when the gap is still open.
    if shift_factorizations > 0 && !accepted(known)
        # A candidate with a zero objective sets no scale: the open gap does.
        scale = max(abs(fstar), gap_atol, isfinite(known) ? 1e-3 * (fstar - known) : 0.0)
        scale > 0 || (scale = 1.0)
        for weight in _GB_FS_OPT_WEIGHTS
            σ = weight * hscale
            ta = time()
            asm = _gb_fs_assemble(σ, H, absH, Herr, AtA, absAtA, Ah, absAh, res, reserr,
                                  gL, gLerr, pc)
            out = asm.ok ? _gb_fs_optimize(σ, asm, box, x, inert, boxed, ρ, Ah, absAh, res,
                reserr, L0, fstar, known, accepted, scale,
                shift_factorizations) : asm
            push!(attempts, Dict{String,Any}("penalty_weight" => σ, "seconds" => time() - ta,
                "route" => "optimized_shift", "outcome" => out.ok ? "bound" : out.why,
                "kept_coordinates" => nothing,
                "factorizations" => get(out, :factorizations, nothing)))
            last === nothing && (last = out)
            out.ok || continue
            lb = lower(out)
            if lb !== nothing && (best === nothing || lb > best.lb)
                best = (; lb, out, σ)
                route = "optimized_shift"
            end
            break
        end
    end
    # The deferred weights run where the optimized shifts gained nothing.
    improved = route == "optimized_shift" && best.lb > known
    if !isempty(left)
        if improved
            fs["weights_skipped"] = length(left)
        else
            kept_block!(left; defer=false)
        end
    end
    fs["weights_tried"] = shifted ? length(attempts) : tried
    if best !== nothing
        lb, out, σ = best.lb, best.out, best.σ
        terms = Dict{String,Float64}(
            "lagrangian_at_anchor" => L0,
            "anchor_rounding" => L0err,
            "reduced_gradient_and_curvature" => -out.kept_penalty,
            "affine_elimination" => out.eloss + out.c0err - out.c0,
            "complementarity" => comp,
            "anchor_projection" => 0.0)
        lb = _gb_with_box_bound!(terms, diag, lb, ebox)
        fs["status"] = "accepted"
        fs["route"] = route
        if route != "kept_block"
            fs["shifted_coordinates"] = out.shifted
            fs["shift_cost"] = -out.kept_penalty
        end
        fs["penalty_weight"] = σ
        fs["pivot_threshold"] = out.θ
        fs["kept_coordinates"] = out.k
        fs["coupled_kept_coordinates"] = out.kc
        fs["kept_set_rounds"] = out.rounds
        fs["kept_block_rounding"] = Dict{String,Any}(
            "entrywise_bound" => out.entry_charge,
            "residual_term_estimate" => out.residual_estimate,
            "residual_term_bound" => out.residual_bound)
        fs["factorizations"] = out.factorizations
        fs["factored_components"] = out.components
        fs["kept_groups"] = out.groups
        fs["threads"] = out.workers
        fs["largest_kept_group"] = out.largest_group
        fs["seconds"] = time() - t0
        diag["curvature_blocks"] = out.blocks
        diag["min_reduced_eigenvalue_matrix"] = out.k > 0 ? "kept_block" : "none"
        diag["radius"] = out.radius
        diag["reduced_gradient_norm"] = out.gnorm
        diag["dualized_rows"] = nd
        diag["projected_multipliers"] = nneg
        diag["max_candidate_violation"] = _gb_max_violation(snap)
        return (; status=:bounded, reason="", lower_bound=lb, candidate_objective=fstar,
                min_reduced_eigenvalue=out.λmin, terms, diagnostics=diag,
                dual_fallback=fallback, seconds=time() - t0, curvature=out.curvature,
                curvature_allowance=out.errpen, residue,
                objective_upper=() -> _objective_box_upper(fobj, box))
    end
    fs["penalty_weight"] = last.σ
    haskey(last, :k) && (fs["kept_coordinates"] = last.k)
    haskey(last, :λmin) && (fs["min_kept_eigenvalue"] = last.λmin)
    return refuse(last.why)
end

# The penalized Hessian and gradient of one penalty weight, with their
# rounding bounds.
function _gb_fs_assemble(σ, H, absH, Herr, AtA, absAtA, Ah, absAh, res, reserr, gL, gLerr, pc)
    K = H + σ * AtA
    K = (K + K') / 2
    Kabs = absH + σ * absAtA
    # |exact K − K| entrywise: assembly of ∇²L, of σ ÂᵀÂ (at most pc products
    # per entry) and the sum.
    Kerr = Herr + _gamma(pc + 4) * Kabs
    SparseArrays.nonzeros(Kerr) .+= (pc + 4) * _ETA
    all(isfinite, SparseArrays.nonzeros(K)) ||
        return (; ok=false, why="the penalized Hessian is not finite", σ)
    g = gL + σ * (Ah' * res)
    gerr = gLerr + σ * (absAh' * reserr) + _gamma(pc + 3) * (abs.(gL) + σ * (absAh' * abs.(res))) .+
           (pc + 3) * _ETA
    return (; ok=true, why="", σ, K, Kabs, Kerr, g, gerr)
end

# One penalty weight of the kept-block and diagonal-shift routes: the matrices
# above and the kept set (`ks`, or the one already found for this weight).
# `ok = false` with `why` when the weight gives no factored block.
function _gb_fs_prepare(σ, H, absH, Herr, AtA, absAtA, Ah, absAh, res, reserr, gL, gLerr,
                        pc, boxed, ks)
    n = size(H, 1)
    fail(why; kw...) = (; ok=false, why, σ, kw...)
    negative(ks) = fail("negative curvature: $(ks.negative) negative eigenvalues of the " *
                        "penalized Hessian"; k=count(ks.C), ks)
    # A weight that was abandoned before is not assembled again.
    ks !== nothing && ks.negative > 0 && return negative(ks)
    asm = _gb_fs_assemble(σ, H, absH, Herr, AtA, absAtA, Ah, absAh, res, reserr, gL, gLerr, pc)
    asm.ok || return asm
    (; K, Kabs, Kerr, g, gerr) = asm
    dK = Vector(LinearAlgebra.diag(K))
    # A coordinate without positive curvature of its own cannot be factored.
    C0 = dK .<= 0
    any(j -> C0[j] && !boxed[j], 1:n) &&
        return fail("an unboxed coordinate has no curvature in the penalized Hessian")
    dg = [dK[j] > 0 ? sqrt(dK[j]) : 1.0 for j in 1:n]
    Dinv = SparseArrays.spdiagm(0 => 1 ./ dg)
    Ks = Dinv * K * Dinv
    ks === nothing && (ks = _gb_fs_kept_set(Ks, boxed, C0, _GB_FS_PIVOT))
    ks.negative > 0 && return negative(ks)
    ks.factor === nothing && return fail("no positive definite factored block was found";
                                         k=count(ks.C), ks)
    return (; ok=true, why="", σ, K, Kabs, Kerr, g, gerr, dg, Ks, ks)
end

# Whether a weight failed because no positive definite factored block exists,
# and not because of negative eigenvalues or a term that is not finite.
_gb_fs_no_block(prep) = !prep.ok && haskey(prep, :ks) && prep.ks.negative == 0

# Allowances on the test D⁻¹A D⁻¹ − θI ≻ 0 by a Cholesky factor `F` of the
# scaled, shifted matrix `As` (`D = diag(d)`): the factorization's backward
# error |Δ| ≤ γ(φ+1)|L||Lᵀ| (φ nonzeros per row of L), the rounding of the
# scaling, and the assembly error `Aerr` of A.
function _gb_fs_test_allowance(F, As, Aerr, d)
    n = length(d)
    Lf = abs.(SparseArrays.sparse(F.L))
    φ = maximum(_gb_row_counts(Lf); init=0)
    a_chol = _gamma(φ + 1) * maximum(Lf * (Lf' * ones(n)); init=0.0)
    a_scale = 4 * eps() * maximum(vec(sum(abs, As; dims=2)); init=0.0)
    di = 1 ./ d
    a_K = maximum(di .* (Aerr * di); init=0.0) * (1 + _gamma(n + 2))
    return (a_chol + a_scale + a_K) * (1 + _gamma(4))
end

# Work of forming the kept block: over the components of the factored block,
# their size times the kept coordinates coupled to them.
function _gb_fs_work(K, Ks, ks)
    U = ks.U
    comps = _gb_fs_components(Ks[U, U])
    label = zeros(Int, length(U))
    for (q, c) in enumerate(comps); label[c] .= q; end
    KUC = K[U, findall(ks.C)]
    rows = SparseArrays.rowvals(KUC)
    seen = zeros(Int, length(comps))
    work = 0.0
    for c in 1:size(KUC, 2), p in SparseArrays.nzrange(KUC, c)
        q = label[rows[p]]
        seen[q] == c && continue
        seen[q] = c
        work += length(comps[q])
    end
    return work
end

# The shifted Hessian A = K + diag(s) of one penalty weight, refactored in place
# for each new shift. `V` are the coordinates that are not inert (inert ones
# have zero rows and a zero gradient); all other fields are restricted to them.
# `As` is A scaled to a unit diagonal by `d`. A and As store the diagonal
# whether or not K has it, so every shift has the same pattern and the
# symbolic analysis is done once.
mutable struct _GbFsShifted
    V::Vector{Int}
    K::Vector{Float64}
    A::SparseArrays.SparseMatrixCSC{Float64,Int}
    As::SparseArrays.SparseMatrixCSC{Float64,Int}
    dpos::Vector{Int}
    d::Vector{Float64}
    Kabs::SparseArrays.SparseMatrixCSC{Float64,Int}
    Kerr::SparseArrays.SparseMatrixCSC{Float64,Int}
    g::Vector{Float64}
    gerr::Vector{Float64}
    α::Vector{Float64}          # x̂ − lo
    β::Vector{Float64}          # hi − x̂
    F::Any
    factorizations::Int
end

function _gb_fs_shifted(asm, box, x, inert)
    V = findall(!, inert)
    cut(M) = length(V) == length(inert) ? M : M[V, V]
    I, J, v = SparseArrays.findnz(cut(asm.K))
    n = length(V)
    A = SparseArrays.sparse([I; 1:n], [J; 1:n], [v; zeros(n)], n, n)
    rows = SparseArrays.rowvals(A)
    dpos = [first(r) - 1 + searchsortedfirst(view(rows, r), j)
            for (j, r) in ((j, SparseArrays.nzrange(A, j)) for j in 1:n)]
    return _GbFsShifted(V, copy(SparseArrays.nonzeros(A)), A, copy(A), dpos, zeros(n),
        cut(asm.Kabs), cut(asm.Kerr), asm.g[V], asm.gerr[V],
        x[V] .- box.lo[V], box.hi[V] .- x[V], nothing, 0)
end

# Sets the shift and factors the scaled matrix minus εI. Returns whether it is
# positive definite in floating point; the allowances are the caller's.
function _gb_fs_definite!(w::_GbFsShifted, s::Vector{Float64}, ε::Float64)
    va, vs, rows = SparseArrays.nonzeros(w.A), SparseArrays.nonzeros(w.As), SparseArrays.rowvals(w.A)
    copyto!(va, w.K)
    for j in eachindex(s)
        va[w.dpos[j]] += s[j]
        dj = va[w.dpos[j]]
        (dj > 0 && isfinite(dj)) || return false
        w.d[j] = sqrt(dj)
    end
    for j in eachindex(s), p in SparseArrays.nzrange(w.A, j)
        vs[p] = va[p] / (w.d[rows[p]] * w.d[j])
    end
    w.factorizations += 1
    S = LinearAlgebra.Symmetric(w.As)
    w.F = w.F === nothing ? LinearAlgebra.cholesky(S; shift=-ε, check=false) :
        LinearAlgebra.cholesky!(w.F, S; shift=-ε, check=false)
    return LinearAlgebra.issuccess(w.F)
end

_gb_fs_solve(w::_GbFsShifted, b) = (w.F \ (b ./ w.d)) ./ w.d

# |exact A − A|: the assembly of K and the addition of the shift.
_gb_fs_shifted_error(w::_GbFsShifted, s) = w.Kerr + 2 * eps() *
    LinearAlgebra.Diagonal(Vector(LinearAlgebra.diag(w.Kabs)) .+ s)

_gb_fs_shifted_allowance(w::_GbFsShifted, s) =
    _gb_fs_test_allowance(w.F, w.As, _gb_fs_shifted_error(w, s), w.d)

# The bound of one weight for the shift `s ≥ 0` (positive only on boxed
# coordinates) and multipliers `λ` added to the affine equalities, tested with
# the pivot threshold ε. With α = x̂ − lo and β = hi − x̂,
#
#     −½ s (x − lo)(hi − x) = −½ s αβ − ½ s (β − α) d + ½ s d²,   d = x − x̂,
#
# also when x̂ lies outside its box, and λᵀ(Â x − b̂) = λᵀr̂ + (Âᵀλ)ᵀd with r̂ the
# residual at x̂, which is zero at every feasible x. `eq = (; At, absAt, res,
# reserr)` holds the transposed scaled equalities. Returns the fields of
# `_gb_fs_attempt` with no kept coordinate.
function _gb_fs_shifted_bound(σ, w::_GbFsShifted, s, ε; λ=nothing, eq=nothing, rounds=0)
    fail(why; kw...) = (; ok=false, why, σ, factorizations=w.factorizations, kw...)
    all(v -> isfinite(v) && v >= 0, s) || return fail("a shift is not finite")
    _gb_fs_definite!(w, s, ε) || return fail("the shifted Hessian is not positive definite")
    a = _gb_fs_shifted_allowance(w, s)
    θ = ε - a
    θ > ε / 2 || return fail(
        "rounding uses more than half of the pivot threshold (allowances $a, threshold $ε)")
    A, d = w.A, w.d
    n = length(s)
    g = copy(w.g); gerr = copy(w.gerr)
    e0 = 0.0; e0err = 0.0
    if λ !== nothing
        aλ = abs.(λ)
        pc = maximum(_gb_row_counts(eq.At); init=0)
        gerr .+= _gamma(pc + 3) .* (abs.(g) .+ eq.absAt * aλ) .+ (pc + 3) * _ETA
        g .+= eq.At * λ
        e0 = LinearAlgebra.dot(λ, eq.res)
        e0err = LinearAlgebra.dot(aλ, eq.reserr) +
                _gamma(length(λ) + 3) * LinearAlgebra.dot(aλ, abs.(eq.res)) +
                (length(λ) + 3) * _ETA
    end
    # Constant and gradient of the shifted function at the candidate.
    cost = 0.0; costabs = 0.0; m = 0
    for j in eachindex(s)
        s[j] > 0 || continue
        m += 1
        α, β = w.α[j], w.β[j]
        c = 0.5 * s[j] * α * β
        cost += c; costabs += abs(c)
        h = 0.5 * s[j] * (β - α)
        gerr[j] += _gamma(6) * (abs(g[j]) + 0.5 * s[j] * (abs(α) + abs(β))) + 6 * _ETA
        g[j] -= h
    end
    cost += _gamma(m + 6) * costabs + (m + 6) * _ETA
    # The minimum over all d, as for the factored block: solves through the
    # unshifted factor with two steps of refinement, and the residual computed
    # and charged through θ.
    _gb_fs_definite!(w, s, 0.0) || return fail("the shifted Hessian could not be refactored")
    z = -_gb_fs_solve(w, g)
    for _ in 1:2; z .-= _gb_fs_solve(w, g + A * z); end
    E = _gb_fs_shifted_error(w, s)
    absA = w.Kabs + LinearAlgebra.Diagonal(s)
    pK = maximum(diff(A.colptr); init=0)
    az = abs.(z)
    r = g + A * z
    rb = abs.(r) + gerr + E * az + _gamma(pK + 3) * (abs.(g) + absA * az) .+ (pK + 3) * _ETA
    ν = LinearAlgebra.norm(rb ./ d) * (1 + _gamma(n + 3))
    eloss = ν^2 / (2θ) * (1 + _gamma(4))
    c0 = LinearAlgebra.dot(g, z) + 0.5 * LinearAlgebra.dot(z, A * z)
    c0err = LinearAlgebra.dot(gerr, az) + 0.5 * LinearAlgebra.dot(az, E * az) +
            _gamma(n + pK + 3) * (LinearAlgebra.dot(abs.(g), az) +
                                  0.5 * LinearAlgebra.dot(az, absA * az)) + (n + 3) * _ETA
    c0err += e0err + 2 * eps() * (abs(e0) + abs(c0))
    c0 += e0
    return (; ok=true, why="", σ, θ, k=0, kc=0, shifted=m, c0, c0err, eloss, kept_penalty=-cost,
            λmin=0.0, εmax=0.0, curvature=_GbNegativeBlock[], errpen=0.0, entry_charge=0.0,
            residual_estimate=0.0, residual_bound=0.0, blocks=0, radius=0.0, gnorm=0.0,
            rounds, factorizations=w.factorizations,
            components=length(_gb_fs_components(A)), groups=0, largest_group=0, workers=1)
end

# Pivot threshold for the shifted Hessian just factored at `s` with
# `_GB_FS_SHIFT_PIVOT`: raised where the rounding allowances need it.
_gb_fs_shift_threshold(w::_GbFsShifted, s) =
    max(_GB_FS_SHIFT_PIVOT, 3 * _gb_fs_shifted_allowance(w, s))

# The diagonal-shift route at one weight: shifts on the kept coordinates of
# `prep` only. They give every coordinate the same largest cost,
# sⱼ = 2 t·tol / (m ρⱼ²), and the smallest t of the grid that makes the matrix
# positive definite is used: a larger diagonal keeps it so, which permits a
# bisection. `ok = false` when t = 1 is not enough.
function _gb_fs_shift(σ, prep, box, x, inert, ρ, tol)
    w = _gb_fs_shifted(prep, box, x, inert)
    fail(why) = (; ok=false, why, σ, factorizations=w.factorizations)
    sel = findall(prep.ks.C[w.V])
    m = length(sel)
    m == 0 && return fail("no coordinate to shift")
    # The cap keeps the shift finite where the radius is tiny; any s ≥ 0 is valid.
    function shift(t)
        s = zeros(length(w.V))
        for j in sel; s[j] = min(2t * tol / (m * ρ[w.V[j]]^2), σ); end
        return s
    end
    ε = _GB_FS_SHIFT_PIVOT
    why = "no diagonal shift within the acceptance gap makes the penalized Hessian positive definite"
    _gb_fs_definite!(w, shift(1.0), ε) || return fail(why)
    ε = _gb_fs_shift_threshold(w, shift(1.0))
    ε <= _GB_FS_PIVOT || return fail("rounding exceeds the pivot threshold of the shifted Hessian")
    if ε > _GB_FS_SHIFT_PIVOT
        _gb_fs_definite!(w, shift(1.0), ε) || return fail(why)
    end
    good, bad = 0, _GB_FS_SHIFT_GRID + 1    # positions on the grid
    while bad - good > 1
        mid = (good + bad) ÷ 2
        _gb_fs_definite!(w, shift(10.0^(-mid / 4)), ε) ? (good = mid) : (bad = mid)
    end
    out = _gb_fs_shifted_bound(σ, w, shift(10.0^(-good / 4)), ε; rounds=prep.ks.rounds)
    return merge(out, (; factorizations=out.factorizations + prep.ks.factorizations))
end

# Diagonal of A⁻¹ for the factored, scaled matrix: the entries of the inverse
# on the pattern of the Cholesky factor, computed column by column from the
# last (Takahashi's equations). An entry outside the pattern counts as zero.
# Used by the optimization only, not by a bound.
_gb_fs_inverse_diagonal(w::_GbFsShifted) =
    _gb_fs_inverse_diagonal(SparseArrays.sparse(w.F.L), w.F.p) ./ w.d .^ 2

function _gb_fs_inverse_diagonal(L::SparseArrays.SparseMatrixCSC{Float64,Int}, perm::Vector{Int})
    n = size(L, 1)
    ptr, row, val = L.colptr, SparseArrays.rowvals(L), SparseArrays.nonzeros(L)
    Z = zeros(length(row)); u = zeros(n); out = zeros(n)
    @inbounds for j in n:-1:1
        p0, p1 = ptr[j], ptr[j + 1] - 1         # rows ascend: the diagonal is first
        lj = val[p0]
        for p in p0+1:p1; u[row[p]] = 0.0; end
        for p in p0+1:p1                        # u = Z[S, S] l / l_jj, S the rows below j
            k = row[p]; lk = val[p] / lj
            acc = Z[ptr[k]] * lk
            a, e = ptr[k] + 1, ptr[k + 1] - 1
            for q in p+1:p1
                i = row[q]
                while a <= e && row[a] < i; a += 1; end
                (a <= e && row[a] == i) || continue
                u[i] += Z[a] * lk
                acc += Z[a] * val[q] / lj
            end
            u[k] += acc
        end
        t = 0.0
        for p in p0+1:p1
            Z[p] = -u[row[p]]
            t += u[row[p]] * val[p] / lj
        end
        Z[p0] = 1 / lj^2 + t
        out[perm[j]] = Z[p0]
    end
    return out
end

# Optimized shifts at one weight: maximizes over s > 0 on the boxed
# coordinates and λ on the affine equalities
#
#     ψ_μ = min over d of the shifted function + (μ/2) log det(K + S),
#
# for a decreasing sequence of μ, by L-BFGS in u = log s and λ. The first part
# is concave in (s, λ) and the barrier keeps K + S positive definite. With d* the
# minimizer and Z = (K + S)⁻¹,
#
#     ∂ψ/∂sⱼ = ½[(d*ⱼ + (αⱼ − βⱼ)/2)² + μ Zⱼⱼ − ((αⱼ + βⱼ)/2)²],
#     ∂ψ/∂λ = r̂ + Â d*:
#
# at an optimum the second moment of each shifted coordinate about its box's
# center equals the squared half-width. The initial metric for uⱼ is the sum
# of the magnitudes of the two sides, which makes the first step close to the
# monotone update s ← s·√(moment / half-width²). A heuristic throughout: its
# result is tested and charged by `_gb_fs_shifted_bound`. `known` is a bound
# from another route, `scale` a positive magnitude of the objective.
function _gb_fs_optimize(σ, asm, box, x, inert, boxed, ρ, Ah, absAh, res, reserr, L0, fstar,
                         known, accepted, scale, budget)
    w = _gb_fs_shifted(asm, box, x, inert)
    fail(why) = (; ok=false, why, σ, factorizations=w.factorizations)
    V = w.V; n = length(V); ne = size(Ah, 1)
    AhV = length(V) == length(x) ? Ah : Ah[:, V]
    absAhV = length(V) == length(x) ? absAh : absAh[:, V]
    eq = (; At=SparseArrays.sparse(AhV'), absAt=SparseArrays.sparse(absAhV'), res, reserr)
    half = [boxed[V[j]] ? (w.α[j] + w.β[j]) / 2 : 0.0 for j in 1:n]
    off = [boxed[V[j]] ? (w.α[j] - w.β[j]) / 2 : 0.0 for j in 1:n]
    # A coordinate fixed by its box needs no shift.
    P = [j for j in 1:n if boxed[V[j]] && half[j] > 1e-9 * max(1.0, abs(x[V[j]]))]
    m = length(P)
    m == 0 && return fail("no boxed coordinate to shift")
    s = zeros(n)
    unpack!(s, u) = (for (k, j) in enumerate(P); s[j] = exp(u[k]); end; s)

    # Start: the same largest cost τ·scale/m on every coordinate, with the
    # smallest τ of a grid of half decades that gives a definite matrix.
    start(i) = [log(2 * 10.0^(i / 2 - 6) * scale / (m * ρ[V[j]]^2)) for j in P]
    ε = _GB_FS_SHIFT_PIVOT
    good, bad = 26, -1
    _gb_fs_definite!(w, unpack!(s, start(good)), ε) ||
        return fail("no shift makes the penalized Hessian positive definite")
    while good - bad > 1
        mid = (good + bad) ÷ 2
        _gb_fs_definite!(w, unpack!(s, start(mid)), ε) ? (good = mid) : (bad = mid)
    end
    _gb_fs_definite!(w, unpack!(s, start(good)), ε) || return fail("the start could not be refactored")
    ε = _gb_fs_shift_threshold(w, s)
    ε <= _GB_FS_PIVOT || return fail("rounding exceeds the pivot threshold of the shifted Hessian")
    if ε > _GB_FS_SHIFT_PIVOT
        good += 1       # half a decade more shift for the larger threshold
    end

    # Value, minimizer and log det at θ = (u, λ), or `nothing` if not definite.
    # The Hessian is the matrix that was factored, A − εD². At the optimum A
    # is nearly singular on that scale, and a value refined against A itself
    # is wrong by more than the gap. The minimum with the smaller Hessian is
    # below the one with A, so the optimization never overstates the bound.
    function evaluate(θ)
        unpack!(s, view(θ, 1:m))
        _gb_fs_definite!(w, s, ε) || return nothing
        g = w.g + eq.At * view(θ, m+1:m+ne)
        c = L0 + LinearAlgebra.dot(view(θ, m+1:m+ne), res)
        for j in P
            g[j] += s[j] * off[j]
            c -= 0.5 * s[j] * w.α[j] * w.β[j]
        end
        z = -_gb_fs_solve(w, g)
        z .-= _gb_fs_solve(w, g + w.A * z - ε .* w.d .^ 2 .* z)
        value = c + 0.5 * LinearAlgebra.dot(g, z)
        ld = LinearAlgebra.logdet(w.F) + 2 * sum(log, w.d)
        return isfinite(value) && isfinite(ld) ? (; value, z, ld) : nothing
    end
    # Ascent direction data at the point last evaluated: gradient and metric.
    function gradient(θ, e, μ)
        Z = _gb_fs_inverse_diagonal(w)
        grad = zeros(m + ne); metric = fill(1 / σ, m + ne)
        for (k, j) in enumerate(P)
            sj = exp(θ[k])
            a = 0.5 * sj * ((e.z[j] + off[j])^2 + μ * Z[j])
            b = 0.5 * sj * half[j]^2
            grad[k] = a - b
            metric[k] = a + b + 1e-14 * scale
        end
        grad[m+1:end] .= res .+ AhV * e.z
        return grad, metric
    end

    θ = [start(good); zeros(ne)]
    e = evaluate(θ)
    e === nothing && return fail("the start could not be refactored")
    best = (; value=e.value, θ=copy(θ))
    μ = 2 * 10.0^(good / 2 - 6) * scale / n
    history = [fstar - e.value]
    pairs = Tuple{Vector{Float64},Vector{Float64}}[]
    step = 1.0
    spent() = w.factorizations >= budget
    # Room for the allowances of the bound: stop only well inside the tolerance.
    done() = accepted(best.value - 0.5 * (fstar - best.value))
    dot = LinearAlgebra.dot
    while μ * n / scale > _GB_FS_OPT_BARRIER && !done() && !spent()
        e = evaluate(θ)
        e === nothing && break
        grad, metric = gradient(θ, e, μ)
        for _ in 1:_GB_FS_OPT_STEPS
            r = copy(grad); coef = zeros(length(pairs))
            for i in length(pairs):-1:1
                (sv, yv) = pairs[i]
                coef[i] = dot(sv, r) / dot(sv, yv)
                r .-= coef[i] .* yv
            end
            r ./= metric
            for (i, (sv, yv)) in enumerate(pairs)
                r .+= (coef[i] - dot(yv, r) / dot(sv, yv)) .* sv
            end
            for k in 1:m; r[k] = clamp(r[k], -3.0, 3.0); end
            gain = dot(grad, r)
            if !(gain > 0)
                empty!(pairs)
                r = grad ./ metric
                gain = dot(grad, r)
            end
            gain < _GB_FS_OPT_DECREMENT * μ * n && break
            t = min(1.0, 3 * step)
            merit = e.value + 0.5 * μ * e.ld
            next = nothing
            for _ in 1:12
                spent() && break
                trial = evaluate(θ .+ t .* r)
                if trial !== nothing && trial.value + 0.5 * μ * trial.ld >= merit + 1e-4 * t * gain
                    next = trial
                    break
                end
                t *= 0.4
            end
            if next === nothing
                (isempty(pairs) || spent()) && break
                empty!(pairs)
                step = 0.1
                continue
            end
            step = t
            sv = t .* r
            θ = θ .+ sv
            newgrad, metric = gradient(θ, next, μ)
            yv = grad .- newgrad
            if dot(sv, yv) > 1e-12 * LinearAlgebra.norm(sv) * LinearAlgebra.norm(yv)
                push!(pairs, (sv, yv))
                length(pairs) > _GB_FS_OPT_MEMORY && popfirst!(pairs)
            end
            grad = newgrad
            e = next
            e.value > best.value && (best = (; value=e.value, θ=copy(θ)))
            (done() || spent()) && break
        end
        gap = fstar - best.value
        push!(history, gap)
        length(history) > 3 && gap > (1 - _GB_FS_OPT_STALL) * history[end-2] && break
        w.factorizations >= _GB_FS_OPT_TRIAL && isfinite(known) && gap > 3 * (fstar - known) && break
        μ *= _GB_FS_OPT_SHRINK
    end
    # The bound proper. A factorization at the very edge can fail on a second
    # pass with another threshold, so a slightly larger shift is tried next.
    unpack!(s, view(best.θ, 1:m))
    λ = best.θ[m+1:end]
    out = fail("the optimized shift was not positive definite")
    for inflate in (1.0, 1.001, 1.03)
        out = _gb_fs_shifted_bound(σ, w, inflate .* s, ε; λ, eq)
        out.ok && break
    end
    return out
end

# The bound of one weight by the kept block: definiteness test with
# allowances, and the terms of the bound. `ok = false` with `why` when this
# weight gives no bound.
function _gb_fs_attempt(σ, prep, ρ, max_workspace_bytes, threads)
    fail(why; kw...) = (; ok=false, why, σ, kw...)
    (; K, Kabs, Kerr, g, gerr, dg, Ks, ks) = prep
    U = ks.U
    Cv = findall(ks.C)
    nU = length(U); k = length(Cv)
    KsU = Ks[U, U]
    allowance = _gb_fs_test_allowance(ks.factor, KsU, Kerr[U, U], dg[U])
    θ = _GB_FS_PIVOT - allowance
    θ > _GB_FS_PIVOT / 2 || return fail(
        "rounding uses more than half of the pivot threshold (allowances " *
        "$(allowance), threshold $(_GB_FS_PIVOT))"; k)

    KUU = K[U, U]; KUC = K[U, Cv]
    absKUU = Kabs[U, U]; absKUC = Kabs[U, Cv]
    EUU = Kerr[U, U]; EUC = Kerr[U, Cv]
    pK = maximum(diff(K.colptr); init=0)
    γs = _gamma(pK + 3)
    gU = g[U]; gUerr = gerr[U]
    # The factored block is block diagonal over the connected components of
    # its graph, so K_UU⁻¹ is too: a column of W is zero outside the
    # components its kept coordinate is coupled to, and the kept block M is
    # block diagonal over the groups of kept coordinates that share a
    # component (or an entry of K_CC). Each component is factored and solved
    # on its own and each group has its own dense block, so the work is the
    # sum over components of (size × coupled kept coordinates) and not the
    # product of the totals. With one component this is the whole block.
    comps = _gb_fs_components(KsU)
    whole = length(comps) == 1
    # With several components, order the factored coordinates component by
    # component once, so that each component's blocks are contiguous ranges:
    # a sparse slice by an index vector costs O(nU) per call, which summed
    # over the components (one or more per period of a multiperiod model)
    # grows with their product. The permuted slices hold the same entries in
    # the same order as the slices by `Uc`, so the results do not change.
    perm = whole ? Int[] : reduce(vcat, comps)
    span = Vector{UnitRange{Int}}(undef, length(comps))
    let o = 0
        for (q, Uc) in enumerate(comps)
            span[q] = o+1:o+length(Uc); o += length(Uc)
        end
    end
    # Every rounding bound below has the form E v + γₛ |K| v with v ≥ 0. The two
    # matrices are added once, here, and rounded up, instead of multiplying v
    # by each: FUU and FUC for the factored block and its coupling (|K| the
    # sum of absolute terms), NUC for the right-hand side K_UC itself.
    up = 1 + _gamma(3)
    FUU = up * (EUU + γs * absKUU)
    FUC = up * (EUC + γs * absKUC)
    NUC = up * (EUC + γs * abs.(KUC))
    KUUp, FUUp, KsUp = whole ? (KUU, FUU, KsU) :
        (KUU[perm, perm], FUU[perm, perm], KsU[perm, perm])
    KUCp, FUCp, NUCp = whole ? (KUC, FUC, NUC) :
        (KUC[perm, :], FUC[perm, :], NUC[perm, :])
    KCUp = SparseArrays.sparse(KUCp')
    colsof = Vector{Vector{Int}}(undef, length(comps))
    for q in eachindex(comps)
        colsof[q] = whole ? findall(>(0), diff(KUC.colptr)) :
            sort!(unique(SparseArrays.rowvals(KCUp[:, span[q]])))
    end
    kc = count(>(0), diff(KUC.colptr))
    ECC = Kerr[Cv, Cv]
    groups, grp, pos = _gb_fs_kept_groups(k, colsof, ECC)
    kept_bytes = 8.0 * 4.0 * sum(c -> Float64(length(c))^2, groups; init=0.0)
    # Dense arrays of one worker on component q.
    block_bytes(q) = 8.0 * _GB_FS_BLOCK_ARRAYS * length(comps[q]) *
                     min(length(colsof[q]), _GB_FS_BLOCK)
    workspace = kept_bytes + maximum(block_bytes, eachindex(comps); init=0.0)
    workspace > max_workspace_bytes && return fail(
        "the kept block needs $(round(workspace / 2^30; digits=2)) GiB ($k kept coordinates)"; k)
    Rn2 = zeros(k)                      # ‖D_U⁻¹ R_W[:, c]‖₂² per kept coordinate, bounded
    Wn2 = zeros(k)                      # ‖D_U W[:, c]‖₂² per kept coordinate, bounded
    xd = zeros(k)                       # computed W[:, c]ᵀ R_W[:, c]
    KCC = K[Cv, Cv]
    Ms = [Matrix(KCC[c, c]) for c in groups]
    Merrs = [Matrix(ECC[c, c]) .+ _gamma(4) .* abs.(Ms[q]) for (q, c) in enumerate(groups)]
    gh = zeros(k); ghb = zeros(k)
    z = zeros(nU); rz = zeros(nU); rzb = zeros(nU)
    ρC = ρ[Cv]
    DUall = 1 ./ dg[U]
    maxworkers = 1
    ν2 = 0.0                            # Σ over components of ‖D_U⁻¹(r_z + R_W d_C)‖² bounds
    for (q, Uc) in enumerate(comps)
        nc = length(Uc)
        sq = span[q]
        Dc = whole ? DUall : DUall[Uc]
        KUUc = whole ? KUU : KUUp[sq, sq]
        FUUc = whole ? FUU : FUUp[sq, sq]
        # K_UU y = b through a factor of the scaled block (unshifted: the
        # shift of the tested factor would slow the refinement on directions
        # whose curvature is close to the threshold), with two steps of
        # iterative refinement.
        Fs = _gb_fs_factor(whole ? KsU : KsUp[sq, sq])
        Fs === nothing && return fail("a component of the factored block could not be refactored"; k)
        function solve(B)
            Y = Dc .* (Fs \ (Dc .* B))
            for _ in 1:2
                Y .+= Dc .* (Fs \ (Dc .* (B - KUUc * Y)))
            end
            return Y
        end
        gc = gU[Uc]
        zc = -solve(gc)
        azc = abs.(zc)
        rzc = gc + KUUc * zc
        rzbc = abs.(rzc) + gUerr[Uc] + FUUc * azc + γs * abs.(gc) .+ (pK + 3) * _ETA
        z[Uc] .= zc; rz[Uc] .= rzc; rzb[Uc] .= rzbc
        νc = LinearAlgebra.norm(Dc .* rzbc)
        # Kept coordinates coupled to this component: only those need a
        # column of W here (the others have W = 0 and R_W = 0 exactly on it).
        # W is formed in column blocks and not stored. Since K_UU W = R_W − K_UC,
        #     M = K_CC + K_CU W + WᵀR_W,
        # where the last term is a product with the residual: it is bounded by
        # ‖D_U W_i‖ ‖D_U⁻¹ R_W,j‖ and charged to the rounding bound of M.
        cc = colsof[q]
        if !isempty(cc)
            rows = whole ? Uc : sq
            KUCc = KUCp[rows, cc]
            gq = grp[cc[1]]
            work = _GbFsColumns(Fs, Dc, KUUc, _gb_fs_pair(KUUc, FUUc),
                KUCc, NUCp[rows, cc],
                _gb_fs_pair(SparseArrays.sparse(KUCc'), SparseArrays.sparse(FUCp[rows, cc]')),
                rzc, (rzbc .+ _gamma(nc + 2) .* abs.(rzc)) .* up, (pK + 3) * _ETA)
            sums = (; Rn2, Wn2, xd, gh, ghb)
            blocks = collect(_gb_column_blocks(length(cc); size=_GB_FS_BLOCK))
            νb = zeros(length(blocks))
            # The blocks share no output: each writes its own columns of M
            # and entries of the sums, and the νb are added in block order. So
            # the result does not depend on the number of workers, which is
            # capped to stay within the workspace limit.
            workers = min(threads, Threads.nthreads(), length(blocks),
                floor(Int, min((max_workspace_bytes - kept_bytes) / block_bytes(q), 1e6)))
            workers = max(workers, 1)
            maxworkers = max(maxworkers, workers)
            next = Threads.Atomic{Int}(1)
            function drain()
                buf = _GbFsBuffers(nc, length(blocks[1]))
                while (i = Threads.atomic_add!(next, 1)) <= length(blocks)
                    cb = blocks[i]
                    size(buf.Wt, 1) == length(cb) || (buf = _GbFsBuffers(nc, length(cb)))
                    νb[i] = _gb_fs_columns!(Ms[gq], Merrs[gq], sums, work, buf, cb,
                                            view(cc, cb), pos[cc], ρC)
                end
            end
            if workers == 1
                drain()
            else
                @sync for _ in 1:workers
                    Threads.@spawn drain()
                end
            end
            νc += sum(νb)
        end
        ν2 += (νc * (1 + _gamma(nc + k + 2)))^2
    end
    az = abs.(z)
    c0 = LinearAlgebra.dot(gU, z) + 0.5 * LinearAlgebra.dot(z, KUU * z)
    c0err = LinearAlgebra.dot(gUerr, az) + 0.5 * LinearAlgebra.dot(az, EUU * az) +
            _gamma(nU + pK + 3) * (LinearAlgebra.dot(abs.(gU), az) +
                                   0.5 * LinearAlgebra.dot(az, absKUU * az)) +
            (nU + 3) * _ETA
    gh .+= g[Cv] + KUC' * z
    ghb .+= gerr[Cv] + EUC' * az + γs * (abs.(g[Cv]) + absKUC' * az) .+ (pK + 3) * _ETA
    (all(isfinite, gh) && all(isfinite, ghb)) ||
        return fail("a term of the kept block is not finite"; k)
    # A column of W that spans several components has the 2-norm of its parts.
    nfac = 1 + _gamma(length(comps) + 2)
    Rn = sqrt.(Rn2) .* nfac
    Wn = sqrt.(Wn2) .* nfac
    # Loss of the factored block: min over e of eᵀ(r_z + R_W d_C) + ½eᵀK_UU e
    # ≥ −‖D_U⁻¹(r_z + R_W d_C)‖²/(2θ), with |d_C| ≤ ρ_C componentwise. The
    # squared norm is the sum of the components' squared norms.
    eloss = ν2 * (1 + _gamma(length(comps) + 1)) / (2θ) * (1 + _gamma(4))
    entry_charge = 0.0; residual_estimate = 0.0; residual_bound = 0.0; errpen = 0.0
    pen = 0.0; λmin = k == 0 ? 0.0 : Inf; εmax = 0.0; nblocks = 0
    curvature = _GbNegativeBlock[]
    gb = abs.(gh) + ghb
    for (q, c) in enumerate(groups)
        out = _gb_fs_group(Ms[q], Merrs[q], gb[c], ρC[c], xd[c], Wn[c], Rn[c], nU)
        out === nothing && return fail("a term of the kept block is not finite"; k)
        entry_charge += out.entry_charge
        residual_estimate += out.residual_estimate
        residual_bound += out.residual_bound
        errpen += out.entry_charge + min(out.residual_estimate, out.residual_bound)
        pen += out.pen
        λmin = min(λmin, out.λmin); εmax = max(εmax, out.εmax)
        nblocks += out.blocks
        append!(curvature, out.curvature)
    end
    errpen *= (1 + _gamma(2k + 4)) * (1 + _gamma(length(groups) + 1))
    pen -= errpen
    pen = pen * (1 + _gamma(nblocks + 1)) - (nblocks + 1) * _ETA
    return (; ok=true, why="", σ, θ, k, kc, c0, c0err, eloss, kept_penalty=pen, λmin, εmax, curvature, errpen,
            entry_charge, residual_estimate, residual_bound,
            blocks=nblocks, radius=LinearAlgebra.norm(ρC),
            gnorm=LinearAlgebra.norm(gb), rounds=ks.rounds, factorizations=ks.factorizations,
            components=length(comps), groups=length(groups),
            largest_group=maximum(length, groups; init=0), workers=maxworkers)
end

# Two matrices of the same shape on the union of their patterns, so that one
# pass over the entries multiplies both: `k` the values of K, `f` those of the
# matrix that bounds rounding.
struct _GbFsPair
    colptr::Vector{Int}
    rowval::Vector{Int}
    k::Vector{Float64}
    f::Vector{Float64}
    m::Int
end

function _gb_fs_pair(K::SparseArrays.SparseMatrixCSC, F::SparseArrays.SparseMatrixCSC)
    size(K) == size(F) || throw(DimensionMismatch("the paired matrices differ in size"))
    m, n = size(K)
    rk, vk = SparseArrays.rowvals(K), SparseArrays.nonzeros(K)
    rf, vf = SparseArrays.rowvals(F), SparseArrays.nonzeros(F)
    colptr = Vector{Int}(undef, n + 1); colptr[1] = 1
    rowval = Int[]; k = Float64[]; f = Float64[]
    foreach(v -> sizehint!(v, max(length(vk), length(vf))), (rowval, k, f))
    for j in 1:n
        pk, pf = SparseArrays.nzrange(K, j), SparseArrays.nzrange(F, j)
        a, b = first(pk), first(pf)
        while a <= last(pk) || b <= last(pf)
            ia = a <= last(pk) ? rk[a] : m + 1
            ib = b <= last(pf) ? rf[b] : m + 1
            push!(rowval, min(ia, ib))
            push!(k, ia <= ib ? vk[a] : 0.0)
            push!(f, ib <= ia ? vf[b] : 0.0)
            ia <= ib && (a += 1)
            ib <= ia && (b += 1)
        end
        colptr[j + 1] = length(rowval) + 1
    end
    return _GbFsPair(colptr, rowval, k, f, m)
end

# The kernels below hold the columns of W as the rows of a dense array, so
# that the innermost loop runs over contiguous columns and vectorizes.

# Yt += (K X)ᵀ and Zt += (F |X|)ᵀ for Xt = Xᵀ, in one pass over the entries.
function _gb_fs_pair_mul!(Yt::Matrix{Float64}, Zt::Matrix{Float64}, P::_GbFsPair,
                          Xt::Matrix{Float64})
    b = size(Xt, 1)
    (size(Yt) == (b, P.m) && size(Zt) == (b, P.m) && size(Xt, 2) == length(P.colptr) - 1) ||
        throw(DimensionMismatch("the arrays do not match the paired matrix"))
    @inbounds for j in 1:size(Xt, 2), p in P.colptr[j]:P.colptr[j + 1]-1
        i = P.rowval[p]; k = P.k[p]; f = P.f[p]
        @simd ivdep for r in 1:b
            Yt[r, i] = muladd(k, Xt[r, j], Yt[r, i])
            Zt[r, i] = muladd(f, abs(Xt[r, j]), Zt[r, i])
        end
    end
    return nothing
end

# Yt += (A X)ᵀ.
function _gb_fs_mul!(Yt::Matrix{Float64}, A::SparseArrays.SparseMatrixCSC, Xt::Matrix{Float64})
    b = size(Xt, 1)
    (size(Yt) == (b, size(A, 1)) && size(Xt, 2) == size(A, 2)) ||
        throw(DimensionMismatch("the arrays do not match the sparse matrix"))
    rows = SparseArrays.rowvals(A); vals = SparseArrays.nonzeros(A)
    @inbounds for j in 1:size(A, 2), p in SparseArrays.nzrange(A, j)
        i = rows[p]; v = vals[p]
        @simd ivdep for r in 1:b
            Yt[r, i] = muladd(v, Xt[r, j], Yt[r, i])
        end
    end
    return nothing
end

# Dst .= (the columns `cols` of A)ᵀ.
function _gb_fs_columns_t!(Dst::Matrix{Float64}, A::SparseArrays.SparseMatrixCSC, cols)
    fill!(Dst, 0.0)
    rows = SparseArrays.rowvals(A); vals = SparseArrays.nonzeros(A)
    for (r, c) in enumerate(cols), p in SparseArrays.nzrange(A, c)
        Dst[r, rows[p]] = vals[p]
    end
    return Dst
end

# What the columns of W of one component are formed from: the factor `Fs` of
# the scaled block D K_UU D (`Dc` its scaling), K_UU alone and paired with its
# rounding bound, K_UC and its rounding bound, K_CU paired with its own, the
# residual r_z and its bound, and the underflow allowance of one entry.
struct _GbFsColumns{T}
    Fs::T
    Dc::Vector{Float64}
    KUU::SparseArrays.SparseMatrixCSC{Float64,Int}
    PUU::_GbFsPair
    KUC::SparseArrays.SparseMatrixCSC{Float64,Int}
    NUC::SparseArrays.SparseMatrixCSC{Float64,Int}
    PCU::_GbFsPair
    rz::Vector{Float64}
    rzb::Vector{Float64}
    η::Float64
end

# Dense arrays of one worker: Wᵀ, its residual, the bound of the residual's
# rounding and K_UCᵀ, and the right-hand side of a solve.
struct _GbFsBuffers
    Wt::Matrix{Float64}
    Rt::Matrix{Float64}
    Et::Matrix{Float64}
    Nt::Matrix{Float64}
    B::Matrix{Float64}
end
_GbFsBuffers(n::Int, b::Int) = _GbFsBuffers(zeros(b, n), zeros(b, n), zeros(b, n),
                                            zeros(b, n), zeros(n, b))

# Wt += (D (Fs \ (D R)))ᵀ for the residual Rt = Rᵀ of K_UU W = −K_UC.
function _gb_fs_correct!(buf::_GbFsBuffers, w::_GbFsColumns)
    Wt, Rt, B, Dc = buf.Wt, buf.Rt, buf.B, w.Dc
    b, n = size(Wt)
    @inbounds for j in 1:n, r in 1:b
        B[j, r] = Dc[j] * Rt[r, j]
    end
    Y = w.Fs \ B
    @inbounds for j in 1:n, r in 1:b
        Wt[r, j] += Dc[j] * Y[j, r]
    end
    return nothing
end

# One block `cb` of the columns of W ≈ −K_UU⁻¹ K_UC of a component (the kept
# coordinates `cols`, at `lp[cb]` in their group): adds K_CU W to M with its
# rounding bound to Merr, and the block's part of the sums over components.
# Returns its part of ‖D_U⁻¹ R_W d_C‖ over the box. Writes only to the block's
# own columns and entries, so that blocks can run concurrently.
function _gb_fs_columns!(M::Matrix{Float64}, Merr::Matrix{Float64}, sums, w::_GbFsColumns,
                         buf::_GbFsBuffers, cb, cols, lp::Vector{Int}, ρC::Vector{Float64})
    Wt, Rt, Et, Nt = buf.Wt, buf.Rt, buf.Et, buf.Nt
    b, n = size(Wt)
    _gb_fs_columns_t!(Nt, w.KUC, cb)
    # The solve, then two steps of iterative refinement on −(N + K_UU W).
    fill!(Wt, 0.0)
    for step in 0:2
        copyto!(Rt, Nt)
        step > 0 && _gb_fs_mul!(Rt, w.KUU, Wt)
        Rt .*= -1
        _gb_fs_correct!(buf, w)
    end
    # R_W = N + K_UU W, and the bound of its rounding, in one pass.
    copyto!(Rt, Nt)
    _gb_fs_columns_t!(Et, w.NUC, cb)
    _gb_fs_pair_mul!(Rt, Et, w.PUU, Wt)
    x = zeros(b); rn = zeros(b); wn = zeros(b); g = zeros(b); gb = zeros(b)
    @inbounds for j in 1:n
        d = w.Dc[j]; rz = w.rz[j]; rzb = w.rzb[j]; η = w.η
        @simd ivdep for r in 1:b
            wj = Wt[r, j]; rj = Rt[r, j]
            x[r] += wj * rj
            rn[r] += abs2(d * (abs(rj) + Et[r, j] + η))
            wn[r] += abs2(wj / d)
            g[r] += wj * rz
            gb[r] += abs(wj) * rzb
        end
    end
    ν = 0.0
    up = 1 + _gamma(n + 2)
    for (r, c) in enumerate(cols)
        rc = sqrt(rn[r]) * up
        sums.xd[c] += x[r]
        sums.Rn2[c] += rc^2
        sums.Wn2[c] += (sqrt(wn[r]) * up)^2
        sums.gh[c] += g[r]
        sums.ghb[c] += gb[r]
        ν += rc * ρC[c]
    end
    # K_CU W: each entry sums one sparse row of K_CU against a column of W.
    k = w.PCU.m
    Mt = zeros(b, k); Mbt = zeros(b, k)
    _gb_fs_pair_mul!(Mt, Mbt, w.PCU, Wt)
    @inbounds for (r, c) in enumerate(cb), i in 1:k
        M[lp[i], lp[c]] += Mt[r, i]
        Merr[lp[i], lp[c]] += Mbt[r, i] + w.η
    end
    return ν
end

# Connected components of the graph of a symmetric sparse matrix, each a
# sorted index vector, ordered by first index.
function _gb_fs_components(A::SparseArrays.SparseMatrixCSC)
    n = size(A, 1)
    parent = collect(1:n)
    find(i) = (while parent[i] != i; parent[i] = parent[parent[i]]; i = parent[i]; end; i)
    rows = SparseArrays.rowvals(A)
    for j in 1:n, p in SparseArrays.nzrange(A, j)
        a, b = find(rows[p]), find(j)
        a != b && (parent[a] = b)
    end
    label = zeros(Int, n)
    comps = Vector{Int}[]
    for i in 1:n
        r = find(i)
        label[r] == 0 && (push!(comps, Int[]); label[r] = length(comps))
        push!(comps[label[r]], i)
    end
    return comps
end

# Groups of kept coordinates whose entries of M can be nonzero: two kept
# coordinates are in one group when they are coupled to the same component of
# the factored block (`colsof`) or share an entry of the kept-kept block
# (`ECC`, whose pattern contains that of K_CC). Returns the groups (sorted
# index vectors), the group of each coordinate and its position in the group.
function _gb_fs_kept_groups(k::Int, colsof, ECC::SparseArrays.SparseMatrixCSC)
    parent = collect(1:k)
    find(i) = (while parent[i] != i; parent[i] = parent[parent[i]]; i = parent[i]; end; i)
    link(i, j) = (a = find(i); b = find(j); a != b && (parent[a] = b); nothing)
    for cc in colsof, j in cc
        link(cc[1], j)
    end
    rows = SparseArrays.rowvals(ECC)
    for j in 1:k, p in SparseArrays.nzrange(ECC, j)
        link(rows[p], j)
    end
    grp = zeros(Int, k); pos = zeros(Int, k)
    groups = Vector{Int}[]
    for i in 1:k
        r = find(i)
        grp[r] == 0 && (push!(groups, Int[]); grp[r] = length(groups))
        grp[i] = grp[r]
        push!(groups[grp[i]], i)
        pos[i] = length(groups[grp[i]])
    end
    return groups, grp, pos
end

# Cholesky factor of a scaled component of the factored block: unshifted, or
# with the shift of the tested factor when rounding makes that fail. Dense for
# a small component. `nothing` when neither succeeds.
function _gb_fs_factor(A::SparseArrays.SparseMatrixCSC)
    if size(A, 1) <= 16
        F = LinearAlgebra.cholesky(LinearAlgebra.Symmetric(Matrix(A)); check=false)
        LinearAlgebra.issuccess(F) && return F
        F = LinearAlgebra.cholesky(LinearAlgebra.Symmetric(Matrix(A) - _GB_FS_PIVOT * LinearAlgebra.I);
                                   check=false)
        return LinearAlgebra.issuccess(F) ? F : nothing
    end
    F = LinearAlgebra.cholesky(LinearAlgebra.Symmetric(A); check=false)
    LinearAlgebra.issuccess(F) && return F
    F = LinearAlgebra.cholesky(LinearAlgebra.Symmetric(A); shift=-_GB_FS_PIVOT, check=false)
    return LinearAlgebra.issuccess(F) ? F : nothing
end

# Rounding charges and eigenvalue penalty of one group of kept coordinates
# (a dense diagonal block of M). `nothing` when a term is not finite.
function _gb_fs_group(M, Merr, gb, ρC, xd, Wn, Rn, nU)
    k = length(ρC)
    asym = (M - M') / 2
    M = (M + M') / 2
    Merr = (Merr + Merr') / 2
    Merr .+= (nU + 4) * _ETA .* (Merr .!= 0)
    (all(isfinite, M) && all(isfinite, Merr)) || return nothing
    # Rounding of the kept block, charged with the radius of each coordinate:
    # |½ dᵀE d| ≤ ½ ρᵀ|E|ρ for |d| ≤ ρ. An entry of M that is not above its own
    # rounding bound is dropped and charged the same way (|m_ij| ρ_i ρ_j for
    # the pair), so that coordinates coupled only through rounding keep their
    # own radius in the eigenvalue penalty below.
    drop = (abs.(M) .<= Merr)
    drop[LinearAlgebra.diagind(M)] .= false
    Echarge = Merr .+ abs.(M) .* drop
    M[drop] .= 0.0
    ρb = ρC .* (1 + _gamma(2))
    entry_charge = 0.5 * LinearAlgebra.dot(ρb, Echarge * ρb)
    # The term X = WᵀR_W (R_W the residual of the solves for W) is at the
    # rounding level of the residual itself, so a bound on it is a bound on
    # rounding: ‖D_U W_i‖‖D_U⁻¹R_W,j‖ entrywise, which is orders of magnitude
    # above what is observed on large models. It is estimated instead, from
    # the two parts of it that are computed: the antisymmetric part of K_CU W
    # is exactly minus that of X, and the diagonal of X is formed with the
    # computed residual. `_GB_NORM_ESTIMATE_FACTOR` covers the symmetric
    # off-diagonal part, which is not observed. An estimate, not a bound; the
    # bound is reported next to it in the diagnostics.
    residual_estimate = _GB_NORM_ESTIMATE_FACTOR *
        (LinearAlgebra.dot(ρb, abs.(asym) * ρb) + 0.5 * LinearAlgebra.dot(abs.(xd), ρb .^ 2))
    residual_bound = 0.5 * LinearAlgebra.dot(Wn, ρb) * LinearAlgebra.dot(Rn, ρb)
    # The eigenvalue penalty of the basis path, per decoupled block.
    blocks = k == 1 ? [[1]] : _gb_blocks(M, falses(k, k))
    pen = 0.0; λmin = Inf; εmax = 0.0
    curvature = _GbNegativeBlock[]
    for c in blocks
        Mc = LinearAlgebra.Symmetric(M[c, c])
        λb = length(c) == 1 ? Mc[1, 1] : LinearAlgebra.eigen(Mc, 1:1).values[1]
        # As in the basis path, a heuristic allowance for the eigensolver's
        # backward error.
        εb = 10 * length(c) * eps() * LinearAlgebra.opnorm(M[c, c], 1)
        λlo = λb - εb
        Gb = LinearAlgebra.norm(gb[c]) * (1 + _gamma(length(c) + 1))
        Rb = LinearAlgebra.norm(ρC[c]) * (1 + _gamma(length(c) + 2))
        pen += λlo > 0 && Gb / λlo <= Rb ? -Gb^2 / (2λlo) : -Gb * Rb + 0.5 * λlo * Rb^2
        λmin = min(λmin, λb); εmax = max(εmax, εb)
        if λlo < 0
            # The block is a difference of terms of the size of the penalty
            # weight. Its rounding is charged separately above (`entry_charge`
            # and the residual term), so it is not in εb, but it can make the
            # computed eigenvalue negative: here it counts.
            Er = Merr[c, c] + _GB_NORM_ESTIMATE_FACTOR *
                (abs.(asym[c, c]) + LinearAlgebra.Diagonal(abs.(xd[c])))
            let Mb = M[c, c], Er = Er, ρb = ρC[c]
                push!(curvature, _GbNegativeBlock(λb, εb + LinearAlgebra.norm(Er), Rb,
                    -0.5 * λlo * Rb^2, true, () -> _gb_scaled_block(Mb, Er, ρb)))
            end
        end
    end
    return (; entry_charge, residual_estimate, residual_bound, pen, λmin, εmax, curvature,
            blocks=length(blocks))
end
