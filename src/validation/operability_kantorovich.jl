# Post-OPF operability: Newton–Kantorovich local uniqueness around the candidate.
#
# In the per-unit real coordinates x of the free nodes, with F the residual
# and J its Jacobian, let
#
#     η = ‖J(x*)⁻¹ F(x*)‖∞   (the Newton correction at the candidate),
#     β = ‖J(x*)⁻¹‖∞,
#     γ(R) a Lipschitz constant of J on the ball ‖x − x*‖∞ ≤ R.
#
# If h = β γ η ≤ 1/2 and r₀ = (1 − √(1 − 2h)) / (βγ) ≤ R, the equations have a
# solution within r₀ of the candidate and no other within min(r₁, R),
# r₁ = (1 + √(1 − 2h)) / (βγ) (Kantorovich's theorem). The check tries a
# geometric grid of R and keeps the largest uniqueness radius.
#
# Only the voltage-dependent injections make J vary. For a coil current
# i(u) = g(|u|)/conj(u), g = conj(S), the Wirtinger derivatives (a, b) of i
# change by at most M(|u|)·|Δu|, with M(r) ≤ |g''|/r + 3|g'|/r² + 2|g|/r³,
# bounded term by term of the load law over the annulus the ball allows. A
# 2×2 real block of (a, b) has ∞-norm at most 2(|a| + |b|), and a change of the
# free coordinates by δ in ∞-norm changes a coil voltage by at most
# √2·δ per free terminal. Scientific scope: PSK-000020 (local statements do
# not identify the branch).

# Σ_e γ_e (|e(e−1)| + 3|e| + 2) r^(e−3), maximized term by term over
# r ∈ [lo, hi].
function _nk_second_derivative_bound(terms::Dict{Float64,Float64}, lo::Float64, hi::Float64)
    lo > 0 || return Inf
    total = 0.0
    for (e, g) in terms
        p = e - 3
        total += g * (abs(e * (e - 1)) + 3abs(e) + 2) * max(lo^p, hi^p)
    end
    total
end

# The same bound for the droop laws of a coil, M ≤ |g''|/r + 3|g'|/r² + 2|g|/r³
# over r ∈ [lo, hi], from their sup bounds (Inf when an exact knot lies in the
# interval).
function _nk_droop_bound(laws::Vector{_ModeledLaw}, lo::Float64, hi::Float64)
    isempty(laws) && return 0.0
    lo > 0 || return Inf
    total = 0.0
    for law in laws
        total += _law_curvature_bound(law, lo, hi) / lo + 3 * _law_slope_bound(law) / lo^2 +
                 2 * _law_value_bound(law, lo, hi) / lo^3
    end
    total
end

"""
    _operability_kantorovich(eq, V, active, scale, F, opts) -> Dict

Newton–Kantorovich check around the candidate in per-unit coordinates. `F`
is the LU factorization of the per-unit Jacobian restricted to the free nodes
`active` (real parts, then imaginary parts) and `scale` the voltage base of
each of those coordinates. Returns `status` (`assessed` or `not_assessed`) and, when
assessed, `outcome` (`unique` or `inconclusive`), the correction `eta`, `beta`,
the existence radius `existence_radius` and the uniqueness radius
`uniqueness_radius`, all in per unit of the voltage bases, in the ∞-norm of
the real and imaginary parts.
"""
function _operability_kantorovich(eq::FrozenDispatchEquilibrium, V::AbstractVector{ComplexF64},
                                  active::AbstractVector{Int}, scale::AbstractVector{Float64},
                                  F, opts::AbstractDict)
    out = Dict{String,Any}("status" => "not_assessed", "reason" => nothing,
        "outcome" => nothing, "eta" => nothing, "beta" => nothing, "h" => nothing,
        "existence_radius" => nothing, "uniqueness_radius" => nothing,
        "ball_radius" => nothing, "norm" => "infinity norm of the per-unit real and imaginary parts",
        "arithmetic" => "Float64", "knowledge_ids" => ["PSK-000020"])
    m = length(active)
    n = 2m
    if n > Int(opts["kantorovich_max_size"])
        out["reason"] = "size_budget_exceeded"
        return out
    end
    s_base = Float64(opts["s_base_VA"])
    pos = eq._free_position

    # η: the Newton correction in per unit.
    Fres = equilibrium_residual(eq, V)
    rows = [pos[i] for i in active]
    r = vcat(real(Fres[rows]), imag(Fres[rows])) .* scale ./ s_base
    step = F \ r
    all(isfinite, step) || (out["reason"] = "factorization_not_finite"; return out)
    η = maximum(abs, step)

    # β = ‖J⁻¹‖∞: row sums of |J⁻¹|, one column per solve.
    rowsum = zeros(n)
    e = zeros(n)
    for k in 1:n
        fill!(e, 0); e[k] = 1
        x = F \ e
        rowsum .+= abs.(x)
    end
    β = maximum(rowsum)
    isfinite(β) || (out["reason"] = "factorization_not_finite"; return out)
    out["status"] = "assessed"
    out["eta"] = η; out["beta"] = β

    # Coils with a voltage-dependent share (grouped by coil as in the
    # certificate), their free terminals and the larger voltage base of the two.
    local_index = Dict(i => k for (k, i) in enumerate(active))
    keys_c, terms, droop = _cert_coils(eq)
    # p, q, terms, droop laws, |u*|, base
    coils = Tuple{Int,Int,Dict{Float64,Float64},Vector{_ModeledLaw},Float64,Float64}[]
    for ((p, q), mags, laws) in zip(keys_c, terms, droop)
        fp = p != 0 && haskey(local_index, p); fq = q != 0 && haskey(local_index, q)
        (fp || fq) || continue
        d = max(fp ? scale[local_index[p]] : 0.0, fq ? scale[local_index[q]] : 0.0)
        push!(coils, (fp ? p : 0, fq ? q : 0, mags, laws, abs(_fd_coil_voltage(V, p, q)), d))
    end

    # γ(R): for each row of J, Σ over coils at its node of
    # n_free · 2 · M_pu · n_free · √2, with M_pu = M_SI · d³ / s_base and d the
    # larger base of the coil's terminals (a real block entry changes by at
    # most |Δa| + |Δb| ≤ M |Δu|; a row of the block has two such entries per
    # free terminal; |Δu| ≤ n_free √2 δ in the ∞-norm δ of the coordinates).
    function gamma(R)
        row = zeros(m)
        for (p, q, mags, laws, a, d) in coils
            nfree = (p != 0) + (q != 0)
            δu = nfree * sqrt(2) * R * d          # SI bound on the coil-voltage change
            M = (_nk_second_derivative_bound(mags, a - δu, a + δu) +
                 _nk_droop_bound(laws, a - δu, a + δu)) * d^3 / s_base
            isfinite(M) || return Inf
            contribution = nfree * 2 * M * nfree * sqrt(2)
            p != 0 && (row[local_index[p]] += contribution)
            q != 0 && (row[local_index[q]] += contribution)
        end
        isempty(row) ? 0.0 : maximum(row)
    end

    best = nothing
    # Ball radii from the Newton correction up to 1 pu, geometrically.
    R_lo = max(η, 1e-14)
    for R in (R_lo <= 1 ? exp10.(range(log10(R_lo), 0; length=121)) : Float64[])
        γ = gamma(R)
        isfinite(γ) || break
        if γ == 0                     # J constant on the ball: a linear problem
            best = (R=R, h=0.0, r0=η, r1=R)
            continue
        end
        h = β * γ * η
        h <= 0.5 || break        # γ, hence h, grows with R
        r0 = (1 - sqrt(1 - 2h)) / (β * γ)
        r0 <= R || continue
        r1 = min((1 + sqrt(1 - 2h)) / (β * γ), R)
        (best === nothing || r1 > best.r1) && (best = (R=R, h=h, r0=r0, r1=r1))
    end
    if best === nothing
        out["outcome"] = "inconclusive"
    else
        out["outcome"] = "unique"
        out["h"] = best.h; out["ball_radius"] = best.R
        out["existence_radius"] = best.r0; out["uniqueness_radius"] = best.r1
    end
    out
end
