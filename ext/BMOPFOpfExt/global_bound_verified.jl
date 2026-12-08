# Verified lower bound on the global optimum, reference path for small models
# (issue #590 review: "a small, independently verified lower-bound
# implementation, with the sparse path checked against it").
#
# Every step of the proof is exact rational arithmetic on the stored Float64
# coefficients, multipliers and candidate, or rounded outward:
#
# 1. Box: `_qcqp_box(snap; exact=true)`. Explicit bounds; exact LDLᵀ proofs
#    of quadratic `<=` rows (square roots rounded up); the coil-power
#    implication with exact intervals; interval propagation in rational
#    arithmetic, each new side rounded outward.
# 2. Lagrangian L = f − Σ yᵢ(gᵢ − bᵢ) with sign-projected multipliers, as
#    exact rationals (weak duality: f ≥ L on the feasible set).
# 3. Affine equalities (all of them, except free single-row slacks, whose
#    elimination is an exact projection): exact reduced row echelon form.
#    Inconsistent rows prove the model infeasible. Feasible points are exactly
#    x = x₀ + Z w with w the free (nonbasic) coordinates, so there is no
#    elimination error term.
# 4. Reduced problem L(x₀ + Zw) = c + gᵀw + ½wᵀMw, exact. Split M into its
#    exactly decoupled blocks. For each block, any σ ≥ 0 with M_b + σI ≻ 0
#    gives, for every w_b in the box (‖w_b‖² ≤ R_b²),
#        gᵀw + ½wᵀMw ≥ −½ gᵀ(M_b + σI)⁻¹g − ½σR_b².
#    σ is chosen numerically (to maximize the bound) and then PROVED by an
#    exact rational LDLᵀ of M_b + σI with positive pivots; the right-hand
#    side is then evaluated exactly.
# 5. The rational sum is rounded down to Float64 once.
#
# Floating point only proposes (the shift σ, the pivot order); it never enters
# the bound. The cost grows quickly with size, so the path is limited to small
# models (`max_variables`).

const _QQ = Rational{BigInt}

function _qq_add!(d::Dict, k, v)
    v == 0 && return d
    nv = get(d, k, zero(_QQ)) + v
    nv == 0 ? delete!(d, k) : (d[k] = nv)
    return d
end

# Exact LDLᵀ of a dense symmetric rational matrix, no pivoting. Returns
# (L, D) when every pivot is positive (the matrix is positive definite), or
# `nothing`.
function _exact_ldlt_pd(A::Matrix{_QQ})
    k = size(A, 1)
    L = Matrix{_QQ}(LinearAlgebra.I, k, k)
    D = zeros(_QQ, k)
    for j in 1:k
        d = A[j, j]
        for p in 1:j-1
            d -= L[j, p]^2 * D[p]
        end
        d > 0 || return nothing
        D[j] = d
        for i in j+1:k
            v = A[i, j]
            for p in 1:j-1
                v -= L[i, p] * L[j, p] * D[p]
            end
            L[i, j] = v / d
        end
    end
    return L, D
end

# gᵀ(LDLᵀ)⁻¹g, exactly.
function _exact_ldlt_quadform(L::Matrix{_QQ}, D::Vector{_QQ}, g::Vector{_QQ})
    k = length(g)
    z = copy(g)
    for i in 1:k, p in 1:i-1          # forward: L z = g
        z[i] -= L[i, p] * z[p]
    end
    return sum((z[i]^2 / D[i] for i in 1:k); init=zero(_QQ))
end

# Shift that maximizes φ(σ) = −½ gᵀ(M + σI)⁻¹g − ½σR² for the Float64 copy of
# a block (a proposal; the exact check decides). σ > max(0, −λ_min).
function _propose_shift(M::Matrix{Float64}, g::Vector{Float64}, R2::Float64)
    ev = LinearAlgebra.eigen(LinearAlgebra.Symmetric(M))
    λ = ev.values
    gv2 = (ev.vectors' * g) .^ 2
    scale = max(1.0, maximum(abs, λ; init=0.0))
    lower = max(0.0, -λ[1])
    dφ(σ) = 0.5 * sum(gv2 ./ (λ .+ σ) .^ 2) - 0.5 * R2
    # Positive definite already and no gain from shifting: propose σ = 0 (the
    # exact check decides; a failure doubles the shift from a small seed).
    λ[1] > 0 && dφ(0.0) <= 0 && return 0.0
    a = lower + 1e-12 * scale
    dφ(a) <= 0 && return a
    b = a + scale
    while dφ(b) > 0 && b < 1e300
        b = 2b
    end
    for _ in 1:200                      # bisection on the decreasing derivative
        m = (a + b) / 2
        dφ(m) > 0 ? (a = m) : (b = m)
    end
    return b
end

"""
    _qcqp_verified_lower_bound(snap; box, multipliers=:solver, max_variables=200)

Verified lower bound (see the file header). Returns the same shape as
`_qcqp_lower_bound`, with `rigor = :verified` on success.
"""
function _qcqp_verified_lower_bound(snap::_QcqpSnapshot;
                                    box::_QcqpBox=_qcqp_box(snap; exact=true),
                                    multipliers=:solver, max_variables::Int=200,
                                    shift_attempts::Int=20)
    t0 = time()
    out(status, reason; kw...) = (; status, reason, lower_bound=nothing,
        candidate_objective=nothing, min_reduced_eigenvalue=nothing,
        terms=Dict{String,Float64}(), diagnostics=Dict{String,Any}(),
        dual_fallback=false, seconds=time() - t0, curvature_margin=0.0, kw...)

    isempty(snap.refusals) || return out(:inapplicable, "unsupported model content";
        diagnostics=Dict{String,Any}("refusals" =>
            [Dict("id" => r.id, "reason" => string(r.reason)) for r in snap.refusals]))
    snap.objective === nothing && return out(:inapplicable, "no supported objective")
    snap.primal === nothing && return out(:indeterminate,
        "no candidate point: the model has no primal values (not solved, or modified after the solve)")
    x = snap.primal
    n = length(x)
    fstar = _poly_value(snap.objective, x)
    diag = Dict{String,Any}("n_variables" => n, "method" => "verified")
    if n > max_variables
        diag["verified_too_large"] = true
        return out(:indeterminate,
            "the verified path is limited to $max_variables variables ($n here)";
            candidate_objective=fstar, diagnostics=diag)
    end

    part = _qcqp_partition(snap, box)
    eliminated_rows = Set(part.eliminated_rows)
    active = part.active
    diag["eliminated_slacks"] = length(part.eliminated)

    # ── Multipliers (same sign rule as the estimate) ───────────────────────
    ys, fallback = if multipliers === :solver
        snap.has_duals ? ([r.dual === nothing ? 0.0 : r.dual for r in snap.rows], false) :
                         (zeros(length(snap.rows)), true)
    elseif multipliers === :zero
        (zeros(length(snap.rows)), true)
    else
        length(multipliers) == length(snap.rows) || throw(ArgumentError(
            "multipliers must have one entry per snapshot row"))
        all(isfinite, multipliers) || throw(ArgumentError("supplied multipliers must be finite"))
        (Float64.(multipliers), false)
    end
    diag["nonfinite_duals"] = count(!isfinite, ys)
    ys = [isfinite(y) ? y : 0.0 for y in ys]

    # ── Exact Lagrangian ───────────────────────────────────────────────────
    H = Dict{Tuple{Int,Int},_QQ}()      # Hessian, both triangles
    q = Dict{Int,_QQ}()
    c = zero(_QQ)
    function addpoly!(p::_QcqpPoly, w::_QQ, shift::_QQ)
        Q = p.Q
        for t in eachindex(Q.V)
            i, j, v = Q.I[t], Q.J[t], w * _QQ(Q.V[t])
            if i == j
                _qq_add!(H, (i, i), 2v)
            else
                _qq_add!(H, (i, j), v)
                _qq_add!(H, (j, i), v)
            end
        end
        for (j, a) in zip(SparseArrays.nonzeroinds(p.a), SparseArrays.nonzeros(p.a))
            _qq_add!(q, j, w * _QQ(a))
        end
        c += w * (_QQ(p.constant) - shift)
    end
    addpoly!(snap.objective, one(_QQ), zero(_QQ))
    eqrows = _QcqpRow[]
    nd = 0
    for (k, r) in enumerate(snap.rows)
        r.id in eliminated_rows && continue
        if _is_equality(r) && _is_affine(r.poly)
            push!(eqrows, r)              # kept exactly, not dualized
            continue
        end
        y, side = _gb_side(r, ys[k])
        y == 0 && continue
        nd += 1
        addpoly!(r.poly, -_QQ(y), _QQ(side))
    end
    diag["dualized_rows"] = nd

    # ── Exact elimination: RREF of the affine equalities ───────────────────
    boxed = _boxed(box)
    cols = vcat(filter(j -> !boxed[j], active), filter(j -> boxed[j], active))
    pos = Dict(j => t for (t, j) in enumerate(cols))
    na = length(cols)
    m = length(eqrows)
    A = zeros(_QQ, m, na)
    b = zeros(_QQ, m)
    for (i, r) in enumerate(eqrows)
        for (j, a) in zip(SparseArrays.nonzeroinds(r.poly.a), SparseArrays.nonzeros(r.poly.a))
            A[i, pos[j]] += _QQ(a)
        end
        b[i] = _QQ(r.lo) - _QQ(r.poly.constant)
    end
    pivots = Int[]                          # column positions
    row = 1
    for col in 1:na
        row > m && break
        p = findfirst(i -> A[i, col] != 0, row:m)
        p === nothing && continue
        p += row - 1
        if p != row
            A[[row, p], :] = A[[p, row], :]
            b[[row, p]] = b[[p, row]]
        end
        piv = A[row, col]
        A[row, :] ./= piv
        b[row] /= piv
        for i in 1:m
            (i == row || A[i, col] == 0) && continue
            f = A[i, col]
            A[i, :] .-= f .* A[row, :]
            b[i] -= f * b[row]
        end
        push!(pivots, col)
        row += 1
    end
    rk = length(pivots)
    diag["rank"] = rk
    diag["omitted_equality_rows"] = m - rk
    if any(i -> b[i] != 0, rk+1:m)
        # 0 = nonzero: the stored equalities admit no point at all.
        diag["equalities_inconsistent"] = true
        return (; status=:bounded, reason="the affine equalities are inconsistent: no feasible point",
                lower_bound=Inf, candidate_objective=fstar, min_reduced_eigenvalue=nothing,
                terms=Dict{String,Float64}(), diagnostics=diag, dual_fallback=fallback,
                seconds=time() - t0, curvature_margin=0.0)
    end
    free = setdiff(1:na, pivots)
    J = cols[pivots]
    K = cols[free]
    k = length(K)
    diag["nullity"] = k
    unboxedK = [j for j in K if !boxed[j]]
    if !isempty(unboxedK)
        diag["unboxed_nonbasic"] = [snap.names[j] for j in unboxedK]
        return out(:indeterminate,
            "a nonbasic coordinate has no finite bound valid for every feasible point";
            candidate_objective=fstar, diagnostics=diag)
    end

    # Anchor: candidate's free coordinates, basic ones solved exactly.
    x0 = Dict{Int,_QQ}()
    for j in K
        x0[j] = _QQ(x[j])
    end
    for (i, pc) in enumerate(pivots)
        v = b[i]
        for (f, fc) in enumerate(free)
            A[i, fc] == 0 || (v -= A[i, fc] * x0[K[f]])
        end
        x0[cols[pc]] = v
    end
    # Variables outside the elimination (eliminated slacks) do not occur in L.

    # ── Reduced problem, exact ─────────────────────────────────────────────
    Hx0 = Dict{Int,_QQ}()
    for ((i, j), v) in H
        _qq_add!(Hx0, i, v * get(x0, j, zero(_QQ)))
    end
    grad = copy(q)
    for (i, v) in Hx0
        _qq_add!(grad, i, v)
    end
    c0 = c
    for (j, v) in q
        c0 += v * get(x0, j, zero(_QQ))
    end
    for (i, v) in Hx0
        c0 += v * get(x0, i, zero(_QQ)) / 2
    end
    # Columns of Z: z_f = e_{K_f} − Σ_i A[i, free_f] e_{J_i}.
    zcol(f) = (z = Dict{Int,_QQ}(K[f] => one(_QQ));
               for (i, pc) in enumerate(pivots)
                   a = A[i, free[f]]
                   a == 0 || (z[cols[pc]] = -a)
               end; z)
    Zc = [zcol(f) for f in 1:k]
    gq = [sum((v * get(grad, j, zero(_QQ)) for (j, v) in z); init=zero(_QQ)) for z in Zc]
    Hrow = Dict{Int,Vector{Tuple{Int,_QQ}}}()
    for ((i, j), v) in H
        push!(get!(Hrow, i, Tuple{Int,_QQ}[]), (j, v))
    end
    HZ = map(Zc) do z
        hz = Dict{Int,_QQ}()
        for (j, zj) in z, (i, v) in get(Hrow, j, ())   # H symmetric: H[i,j] = H[j,i]
            _qq_add!(hz, i, v * zj)
        end
        hz
    end
    M = zeros(_QQ, k, k)
    for e in 1:k, f in e:k
        v = sum((ze * get(HZ[f], j, zero(_QQ)) for (j, ze) in Zc[e]); init=zero(_QQ))
        M[e, f] = v
        M[f, e] = v
    end
    wl = [_QQ(box.lo[j]) - x0[j] for j in K]
    wh = [_QQ(box.hi[j]) - x0[j] for j in K]
    r2 = [max(wl[t]^2, wh[t]^2) for t in 1:k]

    # Exactly decoupled blocks of M.
    parent = collect(1:k)
    findp(i) = (while parent[i] != i; parent[i] = parent[parent[i]]; i = parent[i]; end; i)
    for f in 1:k, e in 1:f-1
        M[e, f] == 0 && continue
        a, b2 = findp(e), findp(f)
        a != b2 && (parent[a] = b2)
    end
    groups = Dict{Int,Vector{Int}}()
    for i in 1:k
        push!(get!(groups, findp(i), Int[]), i)
    end
    blocks = sort!(collect(values(groups)); by=first)

    total = c0
    σmax = 0.0
    λmin = Inf
    for blk in blocks
        Mb = M[blk, blk]
        gb = gq[blk]
        R2 = sum(r2[blk]; init=zero(_QQ))
        Mf = Float64.(Mb)
        λmin = min(λmin, LinearAlgebra.eigmin(LinearAlgebra.Symmetric(Mf)))
        σ = _propose_shift(Mf, Float64.(gb), Float64(R2))
        proof = nothing
        σq = zero(_QQ)
        for _ in 1:shift_attempts
            σq = _QQ(σ)
            S = Mb + σq * Matrix{_QQ}(LinearAlgebra.I, length(blk), length(blk))
            proof = _exact_ldlt_pd(S)
            proof === nothing || break
            σ = 2σ + 1e-12 * max(1.0, maximum(abs, Mf; init=0.0))   # retry larger
        end
        if proof === nothing
            diag["curvature_unverified"] = true
            return out(:indeterminate,
                "no positive-definite shift of the reduced Hessian could be proved";
                candidate_objective=fstar, diagnostics=diag)
        end
        L, D = proof
        total -= _exact_ldlt_quadform(L, D, gb) / 2 + σq * R2 / 2
        σmax = max(σmax, Float64(σq))
    end
    lb = Float64(total, RoundDown)
    diag["curvature_blocks"] = length(blocks)
    diag["max_shift"] = σmax
    diag["radius"] = sqrt(Float64(sum(r2; init=zero(_QQ))))
    terms = Dict{String,Float64}(
        "lagrangian_at_anchor" => Float64(c0),
        "reduced_gradient_and_curvature" => Float64(c0 - total),
        "complementarity" => fstar - Float64(c0),
    )
    return (; status=:bounded, reason="", lower_bound=lb, candidate_objective=fstar,
            min_reduced_eigenvalue=k == 0 ? 0.0 : λmin, terms, diagnostics=diag,
            dual_fallback=fallback, seconds=time() - t0, curvature_margin=0.0)
end
