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
#    exactly decoupled blocks. For each block, any diagonal S ⪰ 0 with
#    M_b + S ≻ 0 gives, for every w_b in the box (|w_i| ≤ ρ_i),
#        gᵀw + ½wᵀMw ≥ −½ gᵀ(M_b + S)⁻¹g − ½ Σ_i S_i ρ_i².
#    S is proposed numerically (a trust-region shift σ on a power-of-two
#    scaled copy, S = σ·d⁻²; an exact Gershgorin shift as the fallback) and
#    then PROVED by an exact rational LDLᵀ of M_b + S with positive pivots;
#    the right-hand side is then evaluated exactly. Independently, when an
#    exact LDLᵀ with zero pivots proves M_b ⪰ 0 and g_b ∈ range(M_b), the
#    unconstrained minimum −½ g_bᵀM_b⁺g_b (`_exact_psd_min`) also bounds the
#    block over its box; the larger of the two is kept, so a singular
#    convex block pays no ½ Σ S_i ρ_i². A block that contains a
#    free coordinate without a finite box has no radius: it is accepted when
#    an exact LDLᵀ (zero pivots allowed only with a zero column) proves
#    M_b ⪰ 0 and g_b ∈ range(M_b), and contributes −½ g_bᵀM_b⁺g_b
#    (`_exact_psd_min`); otherwise the result is indeterminate.
# 5. A lower bound on the objective over the box alone (`_objective_box_bound`, exact) is
#    an independent lower bound; the larger of the two is kept.
# 6. The rational result is rounded down to Float64 once. A sum below the Float64
#    range has no finite representation and is not reported as a bound.
#
# Floating point only proposes (the shift); it never enters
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

"""
    _exact_psd_min(A, g) -> Rational{BigInt} or nothing

Exact minimum of gᵀw + ½wᵀAw over all w (no box), or `nothing` when it is
not finite or not proved. An LDLᵀ of the symmetric rational A without
pivoting that allows zero pivots: when the current pivot is zero, every
entry below it in the current Schur complement must be zero too (a PSD
matrix has no nonzero off-diagonal entry in a zero row), and that step
eliminates nothing. A negative pivot, or a zero pivot with a nonzero
column, refuses. Success gives A = LDLᵀ with D ≥ 0 and L unit lower
triangular, so A ⪰ 0. With z = L⁻¹g and v = Lᵀw (a bijection),
gᵀw + ½wᵀAw = Σᵢ (zᵢvᵢ + ½Dᵢvᵢ²): bounded below exactly when zᵢ = 0
wherever Dᵢ = 0 (g in the range of A), with minimum −½ Σ_{Dᵢ>0} zᵢ²/Dᵢ
= −½ gᵀA⁺g.
"""
function _exact_psd_min(A::Matrix{_QQ}, g::Vector{_QQ})
    k = size(A, 1)
    S = copy(A)                      # Schur complement, updated in place
    L = Matrix{_QQ}(LinearAlgebra.I, k, k)
    D = zeros(_QQ, k)
    for j in 1:k
        d = S[j, j]
        d < 0 && return nothing
        if d == 0
            any(i -> S[i, j] != 0, j+1:k) && return nothing
            continue
        end
        D[j] = d
        for i in j+1:k
            L[i, j] = S[i, j] / d
        end
        for jj in j+1:k, i in jj:k
            v = S[i, jj] - L[i, j] * S[jj, j]
            S[i, jj] = v
            S[jj, i] = v
        end
    end
    z = copy(g)
    for i in 1:k, p in 1:i-1          # forward: L z = g
        L[i, p] == 0 || (z[i] -= L[i, p] * z[p])
    end
    total = zero(_QQ)
    for i in 1:k
        if D[i] == 0
            z[i] == 0 || return nothing
        else
            total += z[i]^2 / D[i]
        end
    end
    return -total / 2
end

# Shift that maximizes φ(σ) = −½ gᵀ(M + σI)⁻¹g − ½σR² for the Float64 copy of
# a block (a proposal; the exact check decides). σ > max(0, −λ_min). Returned with
# a function that gives what a shift σ ≥ σ* costs beyond the maximizer σ*,
# φ(σ*) − φ(σ): the proposal carries a margin for the proof, and a rejected one
# is enlarged.
function _propose_shift(M::Matrix{Float64}, g::Vector{Float64}, R2::Float64)
    ev = LinearAlgebra.eigen(LinearAlgebra.Symmetric(M))
    λ = ev.values
    gv2 = (ev.vectors' * g) .^ 2
    scale = max(1.0, maximum(abs, λ; init=0.0))
    lower = max(0.0, -λ[1])
    dφ(σ) = 0.5 * sum(gv2 ./ (λ .+ σ) .^ 2) - 0.5 * R2
    # φ(σ*) − φ(σ) in a form without cancellation; a direction without gradient
    # does not contribute, also where λ + σ* = 0.
    over(f) = sum(gv2[i] == 0 ? 0.0 : gv2[i] / f(λ[i]) for i in eachindex(λ))
    # Not computable (squared gradient beyond the Float64 range): nothing billed.
    function beyond(σopt)
        return function (σ)
            cost = 0.5 * (σ - σopt) * (R2 - over(l -> (l + σopt) * (l + σ)))
            return isfinite(cost) ? max(cost, 0.0) : 0.0
        end
    end
    # Positive definite already and no gain from shifting: propose σ = 0 (the
    # exact check decides; a failure doubles the shift from a small seed).
    λ[1] > 0 && dφ(0.0) <= 0 && return 0.0, beyond(0.0)
    a = lower + 1e-12 * scale
    if dφ(a) <= 0                       # the maximizer lies in [lower, a]
        lo, hi = lower, a
        if over(l -> (l + lower)^2) <= R2
            hi = lower
        else
            for _ in 1:60
                m = (lo + hi) / 2
                dφ(m) > 0 ? (lo = m) : (hi = m)
            end
        end
        return a, beyond(hi)
    end
    b = a + scale
    while dφ(b) > 0 && b < 1e300
        b = 2b
    end
    for _ in 1:200                      # bisection on the decreasing derivative
        m = (a + b) / 2
        dφ(m) > 0 ? (a = m) : (b = m)
    end
    return b, beyond(b)
end

# Smallest eigenvalue of the Float64 copy, or `nothing` when that copy does not
# exist (entries overflow) or the eigensolver fails. Diagnostic only.
function _float_eigmin(Mb::Matrix{_QQ})
    Mf = _float_down.(Mb)
    all(isfinite, Mf) || return nothing
    try
        return LinearAlgebra.eigmin(LinearAlgebra.Symmetric(Mf))
    catch
        return nothing
    end
end

# Exact power-of-two exponent of a positive rational: 2^e ≤ q < 2^(e+1).
function _exp2_floor(q::_QQ)
    q > 0 || return 0
    e = ndigits(numerator(q); base=2) - ndigits(denominator(q); base=2)
    while _QQ(2)^e > q
        e -= 1
    end
    while _QQ(2)^(e + 1) <= q
        e += 1
    end
    return e
end

"""
    _prove_diagonal_shift(M, g, ρ2, attempts) -> ((L, D), S, used_fallback, allowance) or nothing

A diagonal S ⪰ 0 with M + diag(S) proved positive definite by an exact LDLᵀ.
Any such S gives gᵀw + ½wᵀMw ≥ −½gᵀ(M+S)⁻¹g − ½Σ Sᵢρᵢ² on the box |wᵢ| ≤ ρᵢ.

Proposal: scale exactly by powers of two (dᵢ ≈ the box radius ρᵢ, so the scaled
coordinates lie in about [−1, 1]), take the Float64 copy of the scaled block, and choose the
trust-region shift σ there (`_propose_shift`); then S = σ·d⁻². When that copy
overflows or the eigensolver fails, or no proposal is proved within
`attempts`, fall back to an exact Gershgorin shift
Sᵢ = max(0, Σ_{j≠i}|Mᵢⱼ| − Mᵢᵢ) + εᵢ, which makes M + diag(S) strictly
diagonally dominant with a positive diagonal, hence positive definite, with no
floating point at all.

`allowance` is what the shift costs beyond the best one of its scaling
(`_propose_shift`), for the margin that makes it provable; for the Gershgorin
shift it is the whole ½Σ Sᵢρᵢ².
"""
function _prove_diagonal_shift(M::Matrix{_QQ}, g::Vector{_QQ}, ρ2::Vector{_QQ},
                               attempts::Int; propose::Bool=true)
    kb = size(M, 1)
    rowmax = [maximum((abs(M[i, j]) for j in 1:kb); init=zero(_QQ)) for i in 1:kb]
    tryshift(S) = _exact_ldlt_pd(M + LinearAlgebra.Diagonal(S))
    # Exact value of the bound's curvature part for a proved shift.
    value(F, S) = -_exact_ldlt_quadform(F..., g) / 2 -
                  sum((S[t] * ρ2[t] for t in 1:kb); init=zero(_QQ)) / 2
    # Two scalings, both exact powers of two: none (a uniform shift over the
    # ball), and each coordinate's box radius (scaled coordinates in about
    # [−1, 1], robust when entries span many orders of magnitude). Each
    # proposal that is proved is evaluated exactly; the larger bound wins.
    radius_d = [ρ2[i] > 0 ? _QQ(2)^fld(_exp2_floor(ρ2[i]), 2) :
                rowmax[i] > 0 ? _QQ(2)^(-fld(_exp2_floor(rowmax[i]), 2)) : one(_QQ)
                for i in 1:kb]
    best = nothing
    if attempts > 0 && propose
        for d in (ones(_QQ, kb), radius_d)
            Ms = [d[i] * M[i, j] * d[j] for i in 1:kb, j in 1:kb]
            # Proposals only; converted independently of the BigFloat precision
            # so that the result does not depend on it either.
            Mf = _float_down.(Ms)
            gf = _float_down.(d .* g)
            R2f = _float_up(sum((ρ2[i] / d[i]^2 for i in 1:kb); init=zero(_QQ)))
            (all(isfinite, Mf) && all(isfinite, gf) && isfinite(R2f)) || continue
            σ, beyond = try
                _propose_shift(Mf, gf, R2f)
            catch
                nothing, nothing
            end
            (σ === nothing || !isfinite(σ)) && continue
            for _ in 1:attempts
                S = [_QQ(σ) / d[i]^2 for i in 1:kb]
                F = tryshift(S)
                if F !== nothing
                    v = value(F, S)
                    (best === nothing || v > best[4]) && (best = (F, S, false, v, beyond(σ)))
                    break
                end
                σ = 2σ + 1e-12 * max(1.0, maximum(abs, Mf; init=0.0))
                isfinite(σ) || break
            end
        end
    end
    best === nothing || return best[1], best[2], best[3], best[5]
    attempts > 0 || return nothing
    # Exact Gershgorin fallback.
    S = Vector{_QQ}(undef, kb)
    for i in 1:kb
        off = sum((abs(M[i, j]) for j in 1:kb if j != i); init=zero(_QQ))
        ε = (one(_QQ) + off + abs(M[i, i])) / _QQ(2)^52
        S[i] = max(zero(_QQ), off - M[i, i]) + ε
    end
    F = tryshift(S)
    F === nothing && return nothing
    return F, S, true, _float_up(sum((S[t] * ρ2[t] for t in 1:kb); init=zero(_QQ)) / 2)
end

# What negative curvature costs on a boxed block of the verified path, or
# `nothing` where the block has none beyond the eigensolver's rounding. The
# proved shift is not billed: it is chosen to balance the reduced gradient as
# well, and it carries a margin for its proof, so its cost can be large on a
# flat block. The cost is that of the smallest shifts that remove the negative
# curvature in the two scalings the path tries: uniform, ½|λ|R², and in
# coordinates divided by (a power of two near) their radius. The entries are
# exact, so the scaling is exact and the only rounding is that of the
# eigensolver on the Float64 copy. One of the two eigenvalues must be negative
# beyond it. Both costs include their rounding, so that an eigenvalue lost in
# rounding does not pass for a small cost. The result is an upper estimate: where
# only the uniform eigenvalue is decisive (scaled entries about 10¹⁵ apart), it
# can be mostly the rounding of the scaled one.
function _gb_verified_curvature(M::Matrix{_QQ}, ρ2::Vector{_QQ}, λ::Union{Float64,Nothing})
    kb = size(M, 1)
    d = [r > 0 ? _QQ(2)^fld(_exp2_floor(r), 2) : zero(_QQ) for r in ρ2]
    Ms = [d[i] * M[i, j] * d[j] for i in 1:kb, j in 1:kb]
    rounding(A) = 10 * kb * eps() * LinearAlgebra.opnorm(_float_down.(A), 1)
    R2 = _float_up(sum(ρ2))
    Rs2 = _float_up(sum((ρ2[i] / d[i]^2 for i in 1:kb if d[i] > 0); init=zero(_QQ)))
    # A matrix without a Float64 copy has no eigenvalue here and does not count.
    λu, εu = λ === nothing ? (NaN, 0.0) : (λ, rounding(M))
    λt = _float_eigmin(Ms)
    λs, εs = λt === nothing ? (NaN, 0.0) : (λt, rounding(Ms))
    (-λu > _GB_CURVATURE_ROUNDING_FACTOR * εu || -λs > _GB_CURVATURE_ROUNDING_FACTOR * εs) ||
        return nothing
    cost = Inf
    λu - εu < 0 && (cost = min(cost, -0.5 * (λu - εu) * R2))
    λs - εs < 0 && (cost = min(cost, -0.5 * (λs - εs) * Rs2))
    return _GbNegativeBlock(λu, εu, sqrt(R2), cost, false, () -> (λs, εs, sqrt(Rs2)))
end

# Exact reduced row echelon form of [A | b] in place. With `track`, also the
# row operations as sparse rows: row i of the result equals Σ_k E[i][k]·(row k
# of the original). Tracking is requested only to build a certificate.
function _exact_rref!(A::Matrix{_QQ}, b::Vector{_QQ}; track::Bool=false)
    m, na = size(A)
    E = track ? [Dict{Int,_QQ}(i => one(_QQ)) for i in 1:m] : Dict{Int,_QQ}[]
    pivots = Int[]
    row = 1
    for col in 1:na
        row > m && break
        p = findfirst(i -> A[i, col] != 0, row:m)
        p === nothing && continue
        p += row - 1
        if p != row
            A[[row, p], :] = A[[p, row], :]
            b[[row, p]] = b[[p, row]]
            track && ((E[row], E[p]) = (E[p], E[row]))
        end
        piv = A[row, col]
        A[row, :] ./= piv
        b[row] /= piv
        track && (E[row] = Dict(k => v / piv for (k, v) in E[row]))
        for i in 1:m
            (i == row || A[i, col] == 0) && continue
            f = A[i, col]
            A[i, :] .-= f .* A[row, :]
            b[i] -= f * b[row]
            if track
                for (k, v) in E[row]
                    _qq_add!(E[i], k, -f * v)
                end
            end
        end
        push!(pivots, col)
        row += 1
    end
    return pivots, E
end

"""
    _qcqp_verified_lower_bound(snap; box, multipliers=:solver, max_variables=200)

Verified lower bound (see the file header). Returns the same shape as
`_qcqp_lower_bound`, with `rigor = :verified` on success. When the Lagrangian
proof refuses, the objective's exact box bound is returned if it is finite
(`_gb_box_fallback`).
"""
function _qcqp_verified_lower_bound(snap::_QcqpSnapshot;
                                    box::_QcqpBox=_qcqp_box(snap; exact=true), kwargs...)
    return _gb_box_fallback(_qcqp_verified_lagrangian_bound(snap; box=box, kwargs...), snap, box)
end

function _qcqp_verified_lagrangian_bound(snap::_QcqpSnapshot;
                                    box::_QcqpBox=_qcqp_box(snap; exact=true),
                                    multipliers=:solver, max_variables::Int=200,
                                    shift_attempts::Int=20)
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
    fstar = _candidate_objective_up(snap.objective, x)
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
    dualized = Tuple{_QcqpRow,Float64,Float64}[]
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
        push!(dualized, (r, y, side))
    end
    diag["dualized_rows"] = nd
    # Magnitudes of the parts of f(x̂) − L(x̂) (`_gb_objective_scale`).
    residue = sum((abs(_QQ(y) * (_exact_poly_value(r.poly, x) - _QQ(side))) for (r, y, side) in dualized);
                  init=zero(_QQ))

    # ── Exact elimination: RREF of the affine equalities ───────────────────
    boxed = _boxed(box)
    cols = vcat(filter(j -> !boxed[j], active), filter(j -> boxed[j], active))
    pos = Dict(j => t for (t, j) in enumerate(cols))
    na = length(cols)
    m = length(eqrows)
    if m > 4 * max_variables
        diag["verified_too_large"] = true
        diag["equality_rows"] = m
        return out(:indeterminate,
            "the verified path is limited to $(4 * max_variables) affine equality rows ($m here)";
            candidate_objective=fstar, diagnostics=diag)
    end
    function system()
        A = zeros(_QQ, m, na)
        b = zeros(_QQ, m)
        for (i, r) in enumerate(eqrows)
            for (j, a) in zip(SparseArrays.nonzeroinds(r.poly.a), SparseArrays.nonzeros(r.poly.a))
                A[i, pos[j]] += _QQ(a)
            end
            b[i] = _QQ(r.lo) - _QQ(r.poly.constant)
        end
        return A, b
    end
    A, b = system()
    pivots, _ = _exact_rref!(A, b; track=false)
    rk = length(pivots)
    diag["rank"] = rk
    diag["omitted_equality_rows"] = m - rk
    if any(i -> b[i] != 0, rk+1:m)
        # 0 = b' ≠ 0 for some reduced row. Only now are the row operations
        # tracked (sparse rows, second pass), to express that row as an
        # explicit combination of the original rows: Σ_k c_k a_k = 0 while
        # Σ_k c_k b_k = b' ≠ 0, so no point satisfies the stored equalities.
        A2, b2 = system()
        _, Erows = _exact_rref!(A2, b2; track=true)
        i = rk + findfirst(t -> b2[t] != 0, rk+1:m)
        qstr(q) = string(numerator(q), "/", denominator(q))
        comb = Dict{String,Any}(eqrows[kk].id => Dict{String,Any}(
                   "exact" => qstr(c), "approx" => _float_down(c))
               for (kk, c) in Erows[i])
        diag["infeasibility"] = Dict{String,Any}(
            "kind" => "inconsistent_equalities",
            "combination" => comb,
            "contradiction" => Dict{String,Any}("exact" => qstr(b2[i]), "approx" => _float_down(b2[i])),
            "convention" => "each row k reads a_kᵀx = b_k, with b_k its stored bound minus its " *
                            "stored constant; with the exact coefficients c_k, Σ_k c_k a_k = 0 and " *
                            "Σ_k c_k b_k equals `contradiction`, which is nonzero")
        return out(:infeasible, "the affine equalities are inconsistent: no feasible point";
                   candidate_objective=fstar, diagnostics=diag)
    end
    free = setdiff(1:na, pivots)
    J = cols[pivots]
    K = cols[free]
    k = length(K)
    diag["nullity"] = k
    # Unboxed free coordinates are handled per block below: a block that
    # contains one must be proved positive semidefinite with the reduced
    # gradient in its range.
    unboxed = [!boxed[j] for j in K]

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
    # The Lagrangian at the candidate itself (diagnostic, exact).
    xc = Dict{Int,_QQ}(j => _QQ(x[j]) for j in 1:n)
    cx = c
    for (j, v) in q
        cx += v * xc[j]
    end
    for ((i, j), v) in H
        cx += v * xc[i] * xc[j] / 2
    end
    # Squared box radius of each free coordinate (unused, zero, when unboxed).
    r2 = [unboxed[t] ? zero(_QQ) :
          max((_QQ(box.lo[K[t]]) - x0[K[t]])^2, (_QQ(box.hi[K[t]]) - x0[K[t]])^2)
          for t in 1:k]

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
    λmin = k == 0 ? 0.0 : Inf
    fallbacks = 0
    psd_blocks = 0
    treatment = String[]            # per boxed block, in block order
    curvature = _GbNegativeBlock[]
    allowance = 0.0                 # what the proved shifts cost beyond need
    for blk in blocks
        Mb = M[blk, blk]
        gb = gq[blk]
        ρ2 = r2[blk]
        if any(unboxed[blk])
            # No box on some coordinate: the exact unconstrained minimum,
            # −½ g_bᵀM_b⁺g_b, which exists iff M_b ⪰ 0 and g_b ∈ range(M_b).
            # It also relaxes the box of any boxed coordinate in the block.
            v = _exact_psd_min(Mb, gb)
            if v === nothing
                diag["unboxed_nonbasic"] = [snap.names[K[t]] for t in blk if unboxed[t]]
                return out(:indeterminate,
                    "a nonbasic coordinate has no finite bound valid for every feasible point, " *
                    "and its block of the reduced Hessian was not proved positive semidefinite " *
                    "with the reduced gradient in its range";
                    candidate_objective=fstar, diagnostics=diag)
            end
            total += v
            psd_blocks += 1
            λb = _float_eigmin(Mb)
            λmin = λmin === nothing || λb === nothing ? nothing : min(λmin, λb)
            continue
        end
        # Two valid bounds on a boxed block; the larger is kept.
        # (a) A proved diagonal shift S with M_b + S ≻ 0:
        #     gᵀw + ½wᵀMw ≥ −½gᵀ(M + S)⁻¹g − ½Σ S_i w_i² ≥ −½gᵀ(M + S)⁻¹g − ½Σ S_i ρ_i².
        # (b) When M_b ⪰ 0 and g_b ∈ range(M_b), the unconstrained minimum
        #     −½ g_bᵀM_b⁺g_b (zero pivots allowed), which bounds the minimum
        #     over the box. It pays no ½Σ S_i ρ_i² on a singular block.
        res = _prove_diagonal_shift(Mb, gb, ρ2, shift_attempts)
        vshift = nothing
        if res !== nothing
            (L, D), S, used_fallback, beyond = res
            vshift = -(_exact_ldlt_quadform(L, D, gb) / 2 +
                       sum((S[t] * ρ2[t] for t in eachindex(S)); init=zero(_QQ)) / 2)
        end
        vpsd = _exact_psd_min(Mb, gb)
        if vshift === nothing && vpsd === nothing
            diag["curvature_unverified"] = true
            return out(:indeterminate,
                "no positive-definite shift of the reduced Hessian could be proved, " *
                "and it was not proved positive semidefinite with the reduced gradient in its range";
                candidate_objective=fstar, diagnostics=diag)
        end
        if vshift !== nothing && (vpsd === nothing || vshift >= vpsd)
            total += vshift
            fallbacks += used_fallback
            σmax = max(σmax, _float_up(maximum(S; init=zero(_QQ))))
            push!(treatment, "diagonal_shift")
        else
            total += vpsd
            push!(treatment, "semidefinite_minimum")
        end
        # Diagnostic only; a Float64 copy may not exist (overflow).
        λb = _float_eigmin(Mb)
        # A block proved semidefinite has no negative curvature, whatever the
        # sign of the Float64 eigenvalue.
        if last(treatment) == "diagonal_shift"
            nb = _gb_verified_curvature(Mb, ρ2, λb)
            nb === nothing || push!(curvature, nb)
            # The Gershgorin shift is billed whole; the curvature it covers is not
            # an allowance.
            allowance += used_fallback && nb !== nothing ? max(beyond - nb.payment, 0.0) : beyond
        end
        λmin = λmin === nothing || λb === nothing ? nothing : min(λmin, λb)
    end
    diag["shift_fallbacks"] = fallbacks
    diag["unboxed_blocks"] = psd_blocks
    diag["boxed_block_treatment"] = treatment
    diag["semidefinite_boxed_blocks"] = count(==("semidefinite_minimum"), treatment)
    any(unboxed) && (diag["unboxed_nonbasic_accepted"] = [snap.names[K[t]] for t in 1:k if unboxed[t]])
    # The objective's box bound, exact: the larger of it and the Lagrangian
    # bound is rounded down once.
    ebox = _objective_box_bound(snap.objective, box.lo, box.hi)
    lag = total
    best = ebox === nothing ? total : max(total, ebox)
    lb = _float_down(best)
    if !isfinite(lb)
        # The proof succeeded, but its value lies below the Float64 range, so
        # there is no finite number to report: not `:bounded`.
        diag["nonfinite_bound"] = true
        return out(:indeterminate,
            "the proved lower bound lies below the Float64 range and has no finite representation";
            candidate_objective=fstar, diagnostics=diag)
    end
    diag["curvature_blocks"] = length(blocks)
    diag["min_reduced_eigenvalue_matrix"] = k > 0 ? "reduced_hessian" : "none"
    diag["max_shift"] = σmax
    diag["radius"] = sqrt(_float_up(sum(r2; init=zero(_QQ))))
    terms = Dict{String,Float64}(
        "lagrangian_at_anchor" => _float_down(c0),
        "reduced_gradient_and_curvature" => _float_up(c0 - total),
        # As in the estimate: f(x) − L(x) at the candidate, and what moving
        # the anchor onto the affine equalities changed (both exact, rounded).
        # The exact objective, not its rounded-up report, so that a large
        # objective leaves no rounding in the term.
        "complementarity" => _float_up(_exact_poly_value(snap.objective, x) - cx),
        "anchor_projection" => _float_up(cx - c0),
        "lagrangian_bound" => _float_down(lag),
    )
    ebox === nothing || (terms["objective_box_bound"] = _float_down(ebox))
    diag["bound_source"] = ebox !== nothing && ebox > lag ? "objective_box" : "lagrangian"
    return (; status=:bounded, reason="", lower_bound=lb, candidate_objective=fstar,
            min_reduced_eigenvalue=λmin, terms, diagnostics=diag,
            dual_fallback=fallback, seconds=time() - t0, curvature, curvature_allowance=allowance,
            residue=_float_up(residue + abs(cx - c0)),
            objective_upper=() -> _objective_box_upper(snap.objective, box))
end
