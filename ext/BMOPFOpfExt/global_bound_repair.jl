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
# The norm is never formed as one number: rows are divided by their largest
# gradient entry and then by the norm of the scaled gradient, so a row with
# coefficients near the end of the Float64 range is projected like any other.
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
            # The gradient norm is kept factored, gmax·f with f = ‖g/gmax‖, and
            # every quantity is divided by gmax and then by f: the norm itself
            # can overflow where the normalized row is representable.
            gmax = maximum(abs, values(g); init=0.0)
            (gmax > 0 && isfinite(gmax)) || continue   # nothing to move at first order
            f = sqrt(sum((a / gmax)^2 for a in values(g)))
            # Normalized distance from the row's value to a side.
            dist(side) = (side / gmax - v / gmax) / f
            t = if r.lo == r.hi
                dist(r.lo)
            else
                # Only violated inequalities are targeted (moved inside by the
                # margin, a normalized distance). Satisfied ones, active or
                # not, are left alone, so rows that already hold exactly stay
                # exact.
                below = isfinite(r.lo) && v < r.lo
                above = isfinite(r.hi) && v > r.hi
                (below || above) || continue
                if isfinite(r.lo) && isfinite(r.hi) && dist(r.hi) - dist(r.lo) < 2 * m_eff
                    # Too thin for the margin on both sides: aim at the middle.
                    (dist(r.lo) + dist(r.hi)) / 2
                elseif below
                    dist(r.lo) + m_eff
                else
                    dist(r.hi) - m_eff
                end
            end
            m += 1
            for (j, a) in g
                push!(I, m); push!(J, j); push!(V, a / gmax / f)
            end
            push!(rhs, t)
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
