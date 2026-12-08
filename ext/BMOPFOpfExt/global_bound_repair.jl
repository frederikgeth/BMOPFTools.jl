# Repair of a witness point by projection onto the stored rows (issue #590).
#
# A local solver's point satisfies the rows only to its tolerance, and a
# supplied point (a power flow mapped onto the model, a rounded dispatch) may
# be further off. The repair moves the point by Gauss-Newton steps that solve
#
#     g_i(x) = t_i   for every equality row and every inequality row that is
#                    violated,
#
# with t_i the equality value, or the bound moved inside by `margin` times the
# row's gradient norm (a normalized distance), taking the minimum-norm step
# Δx = −Jᵀ(JJᵀ + δI)⁻¹ r each time, on rows scaled by their gradient norms.
# Inequalities that are not targeted are free; if a step violates one, the
# next iteration targets it.
#
# The repair never re-solves or changes the user's model: it works on the
# snapshot. It does not optimize either: the repaired point is a feasible
# point near the witness, and its objective is reported with the change.
# Whether it counts is decided by the exact witness check, not here.

# Largest normalized violation of the original bounds (Float64 evaluation).
# Inf while a violated row has no first-order measure, so the repair can never
# report success on such a point.
function _gb_float_violation(snap::_QcqpSnapshot, x, pinned=_pinned(snap))
    worst = 0.0
    for r in snap.rows
        v = _poly_value(r.poly, x)
        viol = max(isfinite(r.lo) ? r.lo - v : 0.0, isfinite(r.hi) ? v - r.hi : 0.0, 0.0)
        viol == 0 && continue
        worst = max(worst, _normalized_violation(viol, _violation_scale(r.poly, x, pinned)))
    end
    return worst
end

"""
    _gb_repair(snap, x; margin=1e-9, target=1e-10, maxiter=30) -> NamedTuple

Project `x` onto the stored rows (see the file header). Returns the repaired
point, whether the Float64 normalized violation reached `target`, the
iterations used, and the largest coordinate change.
"""
function _gb_repair(snap::_QcqpSnapshot, x0::Vector{Float64};
                    margin::Float64=1e-9, target::Float64=1e-10, maxiter::Int=30)
    n = length(x0)
    x = copy(x0)
    # Pinned variables are set to their fixed values and never moved: a step
    # along a large coefficient on a pinned variable would "repair" a row by
    # violating the pin.
    pinned = _pinned(snap)
    for r in snap.rows
        r.kind == :variable && r.lo == r.hi &&
            (x[only(SparseArrays.nonzeroinds(r.poly.a))] = r.lo)
    end
    viol = _gb_float_violation(snap, x, pinned)
    iters = 0
    while viol > target && iters < maxiter
        iters += 1
        # The margin is dropped for the second half of the iterations: when the
        # feasible set is thin (a single point, say), margins pulling inside
        # from both sides make the targets alternate.
        m_eff = iters <= maxiter ÷ 2 ? margin : 0.0
        I, J, V = Int[], Int[], Float64[]
        rhs = Float64[]
        m = 0
        for r in snap.rows
            v = _poly_value(r.poly, x)
            g = filter(kv -> !pinned[kv[1]], _poly_gradient(r.poly, x))
            s = _scaled_norm(values(g))
            (s > 0 && isfinite(s)) || continue   # only pinned variables: nothing to move
            t = if r.lo == r.hi
                r.lo
            else
                lo_t = isfinite(r.lo) ? r.lo + m_eff * s : -Inf
                hi_t = isfinite(r.hi) ? r.hi - m_eff * s : Inf
                # Only violated inequalities are targeted (moved inside by the
                # margin). Satisfied ones, active or not, are left alone, so
                # rows that already hold exactly stay exact.
                if lo_t > hi_t
                    (isfinite(r.lo) && v < r.lo) || (isfinite(r.hi) && v > r.hi) ?
                        (r.lo + r.hi) / 2 : continue
                elseif isfinite(r.lo) && v < r.lo
                    lo_t
                elseif isfinite(r.hi) && v > r.hi
                    hi_t
                else
                    continue
                end
            end
            m += 1
            for (j, a) in g
                push!(I, m); push!(J, j); push!(V, a / s)
            end
            push!(rhs, (t - v) / s)
        end
        m == 0 && break
        Jm = SparseArrays.sparse(I, J, V, m, n)
        JJ = Jm * Jm'
        δ = 1e-14 * max(1.0, maximum(abs, SparseArrays.nonzeros(JJ); init=0.0))
        F = LinearAlgebra.cholesky(LinearAlgebra.Symmetric(JJ + δ * LinearAlgebra.I);
                                   check=false)
        LinearAlgebra.issuccess(F) || break
        x .+= Jm' * (F \ rhs)
        all(isfinite, x) || break
        viol = _gb_float_violation(snap, x, pinned)
    end
    return (x=x, success=viol <= target, iterations=iters, float_violation=viol,
            max_change=maximum(abs, x .- x0; init=0.0))
end
