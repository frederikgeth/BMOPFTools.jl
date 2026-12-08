# Repair of a witness point by projection onto the stored rows (issue #590, PR 5).
#
# A local solver's point satisfies the rows only to its tolerance, and a
# supplied point (a power flow mapped onto the model, a rounded dispatch) may
# be further off. The repair moves the point by Gauss-Newton steps that solve
#
#     g_i(x) = t_i   for every equality row and every inequality row that is
#                    violated or within `margin` of its bound,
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

function _poly_gradient(p::_QcqpPoly, x::AbstractVector)
    g = Dict{Int,Float64}()
    for (j, a) in zip(SparseArrays.nonzeroinds(p.a), SparseArrays.nonzeros(p.a))
        g[j] = get(g, j, 0.0) + a
    end
    Q = p.Q
    for k in eachindex(Q.V)
        i, j, c = Q.I[k], Q.J[k], Q.V[k]
        if i == j
            g[i] = get(g, i, 0.0) + 2c * x[i]
        else
            g[i] = get(g, i, 0.0) + c * x[j]
            g[j] = get(g, j, 0.0) + c * x[i]
        end
    end
    return g
end

# Largest normalized violation of the original bounds (Float64 evaluation).
function _gb_float_violation(snap::_QcqpSnapshot, x)
    worst = 0.0
    for r in snap.rows
        v = _poly_value(r.poly, x)
        viol = max(isfinite(r.lo) ? r.lo - v : 0.0, isfinite(r.hi) ? v - r.hi : 0.0, 0.0)
        viol == 0 && continue
        s = _poly_gradient_norm(r.poly, x)
        worst = max(worst, s > 0 ? viol / s : Inf)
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
    viol = _gb_float_violation(snap, x)
    iters = 0
    while viol > target && iters < maxiter
        iters += 1
        I, J, V = Int[], Int[], Float64[]
        rhs = Float64[]
        m = 0
        for r in snap.rows
            v = _poly_value(r.poly, x)
            g = _poly_gradient(r.poly, x)
            s = sqrt(sum(abs2, values(g); init=0.0))
            s > 0 || continue
            t = if r.lo == r.hi
                r.lo
            else
                lo_t = isfinite(r.lo) ? r.lo + margin * s : -Inf
                hi_t = isfinite(r.hi) ? r.hi - margin * s : Inf
                if lo_t > hi_t
                    (r.lo + r.hi) / 2
                elseif v < lo_t
                    lo_t
                elseif v > hi_t
                    hi_t
                else
                    continue            # comfortably inside: not targeted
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
        viol = _gb_float_violation(snap, x)
    end
    return (x=x, success=viol <= target, iterations=iters, float_violation=viol,
            max_change=maximum(abs, x .- x0; init=0.0))
end
