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
    _gb_full_space_bound(snap, box; multipliers, max_workspace_bytes, weights) -> NamedTuple or nothing

The full-space first stage (see the file header). Returns `nothing` when the
snapshot fails a precondition that the basis path reports (unsupported rows,
no objective, no finite candidate). Otherwise a result with the fields of
`_qcqp_lagrangian_lower_bound`: `status = :bounded` when the stage gives a
bound, `:indeterminate` with a `reason` when it refuses (no positive definite
factored block, negative eigenvalues of the penalized Hessian, or a workspace
above the limit) at every weight of `weights`. `diagnostics["full_space"]` describes the attempt in both
cases.
"""
function _gb_full_space_bound(snap::_QcqpSnapshot, box::_QcqpBox;
                              multipliers=:solver, max_workspace_bytes::Real=8 * 2.0^30,
                              weights=_GB_FS_WEIGHTS,
                              gap_atol::Float64=_GB_OPEN_GAP_ATOL)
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
    for weight in weights
        σ = weight * hscale
        tried += 1
        ta = time()
        out = _gb_fs_attempt(σ, H, absH, Herr, AtA, absAtA, Ah, absAh, res, reserr, gL, gLerr,
                             pc, boxed, ρ, max_workspace_bytes)
        last = out
        push!(attempts, Dict{String,Any}("penalty_weight" => σ, "seconds" => time() - ta,
            "outcome" => out.ok ? "bound" : out.why,
            "kept_coordinates" => get(out, :k, nothing)))
        out.ok || continue
        parts = (L0, -L0err, out.c0, -out.c0err, -out.eloss, out.kept_penalty)
        all(isfinite, parts) || continue
        lb = sum(parts)
        lb -= _gamma(8) * sum(abs, parts) + 8 * _ETA
        lb = prevfloat(lb)
        isfinite(lb) || continue
        (best === nothing || lb > best.lb) && (best = (; lb, out, σ))
        fstar - best.lb <= BMOPFTools._global_gap_tolerance(fstar, best.lb;
            atol=gap_atol, rtol=_GB_FS_ACCEPT_GAP_RTOL) && break
        negative = out.λmin < -out.εmax ? -out.λmin : 0.0
        if negative > 0 && prev_negative > 0 && negative > prev_negative / 2
            fs["stopped"] = "negative curvature of the kept block persists (λ_min = $(out.λmin))"
            break
        end
        prev_negative = negative
    end
    fs["weights_tried"] = tried
    if best !== nothing
        lb, out, σ = best.lb, best.out, best.σ
        terms = Dict{String,Float64}(
            "lagrangian_at_anchor" => L0,
            "anchor_rounding" => L0err,
            "reduced_gradient_and_curvature" => -out.kept_penalty,
            "affine_elimination" => out.eloss + out.c0err - out.c0,
            "complementarity" => comp,
            "anchor_projection" => 0.0)
        lb = _gb_with_box_bound!(terms, diag, lb, _objective_box_bound(fobj, box.lo, box.hi))
        fs["status"] = "accepted"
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

# One penalty weight: kept set, definiteness test with allowances, and the
# terms of the bound. `ok = false` with `why` when this weight gives no bound.
function _gb_fs_attempt(σ, H, absH, Herr, AtA, absAtA, Ah, absAh, res, reserr, gL, gLerr,
                        pc, boxed, ρ, max_workspace_bytes)
    n = size(H, 1)
    fail(why; kw...) = (; ok=false, why, σ, kw...)
    K = H + σ * AtA
    K = (K + K') / 2
    Kabs = absH + σ * absAtA
    # |exact K − K| entrywise: assembly of ∇²L, of σ ÂᵀÂ (at most pc products
    # per entry) and the sum.
    Kerr = Herr + _gamma(pc + 4) * Kabs
    SparseArrays.nonzeros(Kerr) .+= (pc + 4) * _ETA
    all(isfinite, SparseArrays.nonzeros(K)) || return fail("the penalized Hessian is not finite")
    g = gL + σ * (Ah' * res)
    gerr = gLerr + σ * (absAh' * reserr) + _gamma(pc + 3) * (abs.(gL) + σ * (absAh' * abs.(res))) .+
           (pc + 3) * _ETA
    dK = Vector(LinearAlgebra.diag(K))
    # A coordinate without positive curvature of its own cannot be factored.
    C0 = dK .<= 0
    any(j -> C0[j] && !boxed[j], 1:n) &&
        return fail("an unboxed coordinate has no curvature in the penalized Hessian")
    dg = [dK[j] > 0 ? sqrt(dK[j]) : 1.0 for j in 1:n]
    Dinv = SparseArrays.spdiagm(0 => 1 ./ dg)
    Ks = Dinv * K * Dinv
    ks = _gb_fs_kept_set(Ks, boxed, C0, _GB_FS_PIVOT)
    ks.negative > 0 && return fail(
        "negative curvature: $(ks.negative) negative eigenvalues of the penalized Hessian"; k=count(ks.C))
    ks.factor === nothing && return fail("no positive definite factored block was found";
                                         k=count(ks.C))
    U = ks.U
    Cv = findall(ks.C)
    nU = length(U); k = length(Cv)
    # Allowances on the test D⁻¹K_UU D⁻¹ − θI ≻ 0: the factorization's backward
    # error |Δ| ≤ γ(φ+1)|L||Lᵀ| (φ nonzeros per row of L), the rounding of the
    # scaling, and the assembly error of K.
    Lf = abs.(SparseArrays.sparse(ks.factor.L))
    φ = maximum(_gb_row_counts(Lf); init=0)
    a_chol = _gamma(φ + 1) * maximum(Lf * (Lf' * ones(nU)); init=0.0)
    KsU = Ks[U, U]
    a_scale = 4 * eps() * maximum(vec(sum(abs, KsU; dims=2)); init=0.0)
    DU = 1 ./ dg[U]
    a_K = maximum(DU .* ((Kerr[U, U]) * DU); init=0.0) * (1 + _gamma(nU + 2))
    θ = _GB_FS_PIVOT - (a_chol + a_scale + a_K) * (1 + _gamma(4))
    θ > _GB_FS_PIVOT / 2 || return fail(
        "rounding uses more than half of the pivot threshold (allowances " *
        "$(a_chol + a_scale + a_K), threshold $(_GB_FS_PIVOT))"; k)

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
    KUUp, absKUUp, EUUp, KsUp = whole ? (KUU, absKUU, EUU, KsU) :
        (KUU[perm, perm], absKUU[perm, perm], EUU[perm, perm], KsU[perm, perm])
    KUCp, absKUCp, EUCp = whole ? (KUC, absKUC, EUC) :
        (KUC[perm, :], absKUC[perm, :], EUC[perm, :])
    KCUp = SparseArrays.sparse(KUCp')
    colsof = Vector{Vector{Int}}(undef, length(comps))
    for q in eachindex(comps)
        colsof[q] = whole ? findall(>(0), diff(KUC.colptr)) :
            sort!(unique(SparseArrays.rowvals(KCUp[:, span[q]])))
    end
    kc = count(>(0), diff(KUC.colptr))
    ECC = Kerr[Cv, Cv]
    groups, grp, pos = _gb_fs_kept_groups(k, colsof, ECC)
    workspace = 8.0 * (4.0 * sum(c -> Float64(length(c))^2, groups; init=0.0) +
        8.0 * maximum(q -> Float64(length(comps[q])) * min(length(colsof[q]), 64),
                      eachindex(comps); init=0.0))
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
    ν2 = 0.0                            # Σ over components of ‖D_U⁻¹(r_z + R_W d_C)‖² bounds
    for (q, Uc) in enumerate(comps)
        nc = length(Uc)
        sq = span[q]
        Dc = whole ? DUall : DUall[Uc]
        KUUc = whole ? KUU : KUUp[sq, sq]
        absKUUc = whole ? absKUU : absKUUp[sq, sq]
        EUUc = whole ? EUU : EUUp[sq, sq]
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
        rzbc = abs.(rzc) + gUerr[Uc] + EUUc * azc + γs * (abs.(gc) + absKUUc * azc) .+ (pK + 3) * _ETA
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
            KUCc = KUCp[rows, cc]; EUCc = EUCp[rows, cc]
            KCUc = SparseArrays.sparse(KUCc'); ECUc = SparseArrays.sparse(EUCc')
            absKCUc = SparseArrays.sparse(absKUCp[rows, cc]')
            M = Ms[grp[cc[1]]]; Merr = Merrs[grp[cc[1]]]
            lp = pos[cc]
            for cb in _gb_column_blocks(length(cc))
                cols = cc[cb]
                Nb = Matrix(KUCc[:, cb])
                Wb = -solve(Nb)
                aW = abs.(Wb)
                Rhat = KUUc * Wb + Nb
                xd[cols] .+= vec(sum(Wb .* Rhat; dims=1))
                Rb = abs.(Rhat) + EUUc * aW + Matrix(EUCc[:, cb]) +
                     γs * (absKUUc * aW + abs.(Nb)) .+ (pK + 3) * _ETA
                rn = vec(sqrt.(sum(abs2, Dc .* Rb; dims=1))) .* (1 + _gamma(nc + 2))
                wn = vec(sqrt.(sum(abs2, Wb ./ Dc; dims=1))) .* (1 + _gamma(nc + 2))
                Rn2[cols] .+= rn .^ 2
                Wn2[cols] .+= wn .^ 2
                νc += LinearAlgebra.dot(rn, ρC[cols])
                # K_CU W: each entry sums one sparse row of K_CU against a column of W.
                M[lp, lp[cb]] .+= KCUc * Wb
                Merr[lp, lp[cb]] .+= ECUc * aW .+ γs .* (absKCUc * aW) .+ (pK + 3) * _ETA
                gh[cols] .+= Wb' * rzc
                ghb[cols] .+= aW' * rzbc .+ _gamma(nc + 2) .* (aW' * abs.(rzc))
            end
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
            largest_group=maximum(length, groups; init=0))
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
