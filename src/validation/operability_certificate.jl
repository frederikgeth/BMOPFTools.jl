# Post-OPF operability: a fixed-point certificate around the no-load voltages.
#
# Write the frozen-dispatch equations in the voltages of the loaded coils.
# With Y_ff the admittance among the free nodes (network plus the
# constant-impedance share of the loads) and w the free voltages with every
# other load removed (the no-load solution), a solution satisfies
#
#     u = W − K · i(u),     K = C Y_ff⁻¹ Cᵀ,
#
# where u and W are the loaded coils' voltages and no-load voltages, C their
# incidence on the free nodes, and i_c(u) = conj(S_c(|u_c|)) / conj(u_c) the
# current of the voltage-dependent share of coil c.
#
# On the product of discs D(ρ) = {u : |u_c − W_c| ≤ ρ|W_c| for every c},
# 0 < ρ < 1, the map is a self-map and a contraction when, for every coil c,
#
#     Σ_d |K_cd| Ī_d(ρ)        ≤ ρ |W_c|        (self-map)
#     Σ_d |K_cd| L_d(ρ) |W_d|  < |W_c|          (contraction, weighted ∞-norm)
#
# where Ī_d and L_d bound |i_d| and its Lipschitz constant over the annulus
# (1 − ρ)|W_d| ≤ |u_d| ≤ (1 + ρ)|W_d|. Banach's theorem then gives exactly one
# solution in D(ρ), which contains the no-load voltages. The bounds are taken
# term by term of the load laws, so they hold for ZIP and exponential laws of
# any exponent. Both conditions scale with a uniform factor λ on every
# voltage-dependent injection, which gives a lower bound on the scale up to
# which a solution in D(ρ) persists. Single-phase forms of this certificate:
# Bolognani and Zampieri (2016); multiphase wye and delta: Bernstein et al.
# (2018). Scientific scope: PSK-000021 (multi-graph-book): a failed sufficient
# condition is inconclusive, and a passed one holds only in its region and
# model.

const _CERTIFICATE_KNOWLEDGE_IDS = ["PSK-000021"]

# Bound of max(a^p) over a ∈ [(1 − ρ)·m, (1 + ρ)·m], as m^p times this factor.
_cert_power_factor(p::Float64, ρ::Float64) =
    p >= 0 ? (1 + ρ)^p : (1 - ρ)^p

# The loaded coils of `eq` and the magnitudes of the terms of their
# voltage-dependent share S̄(a) = Σ_e γ_e a^e, grouped by exponent: one entry
# per distinct (positive row, negative row) pair whose current reaches a free
# node.
#
# A droop closure replaces the frozen law it covers; its laws are returned
# per coil, third, for the stages to bound with `_law_value_bound` and
# friends.
function _cert_coils(eq::FrozenDispatchEquilibrium)
    coils = Dict{Tuple{Int,Int},Dict{Float64,ComplexF64}}()
    droop = Dict{Tuple{Int,Int},Vector{_ModeledLaw}}()
    for (k, (c, rows)) in enumerate(zip(eq.components, eq._component_rows))
        p, q = rows
        (p != 0 && eq._free_position[p] != 0) || (q != 0 && eq._free_position[q] != 0) || continue
        terms = get!(coils, rows, Dict{Float64,ComplexF64}())
        cl = eq._closures[k]
        for (law, unit, over) in ((c.p, 1.0 + 0.0im, cl === nothing ? nothing : cl.p),
                                  (c.q, -1.0im, cl === nothing ? nothing : cl.q))
            if over !== nothing
                push!(get!(droop, rows, _ModeledLaw[]), over)
                continue
            end
            for t in load_law_terms(law; constant_impedance=false)
                terms[t.exponent] = get(terms, t.exponent, 0.0im) + unit * t.coefficient
            end
        end
    end
    keys_sorted = sort!([k for (k, v) in coils if any(!iszero, values(v)) || haskey(droop, k)])
    keys_sorted, [Dict(e => abs(g) for (e, g) in coils[k] if !iszero(g)) for k in keys_sorted],
        [get(droop, k, _ModeledLaw[]) for k in keys_sorted]
end


"""
    _operability_certificate(eq, V, opts; free=eq.free) -> Dict

The fixed-point certificate around the no-load voltages for the frozen-dispatch
equations `eq`, evaluated against the candidate voltages `V`. `free` lists the
free nodes that carry an equation (spare terminals left out). Returns `status` (`assessed` or `not_assessed` with a `reason`) and,
when assessed, the `outcome`:

- `contains_candidate`: the conditions hold on a region D(ρ) that contains
  the candidate, so the candidate is the only solution in D(ρ), a region that
  also contains the no-load voltages;
- `excludes_candidate`: the conditions hold on some D(ρ) but every such
  region leaves the candidate out, and the candidate lies more than
  `certificate_exclusion_margin` beyond the smallest valid region, which holds
  the certified solution. `distance_lower_bound` bounds the weighted distance
  between the candidate and that solution from below;
- `inconclusive`: the conditions hold on no region of the grid. This says
  nothing about whether a solution exists (PSK-000021).

`load_scale_lower_bound` is the largest uniform scale λ of every
voltage-dependent injection (loads and the frozen dispatch alike) for which
the conditions hold on one region of the grid: for every scale below it, a
unique solution lies in that region. It is a lower bound on the loadability in
that direction, not an estimate of it. All arithmetic is Float64.
"""
function _operability_certificate(eq::FrozenDispatchEquilibrium, V::AbstractVector{ComplexF64},
                                  opts::AbstractDict; free::AbstractVector{Int}=eq.free)
    base = Dict{String,Any}("status" => "not_assessed", "reason" => nothing,
        "outcome" => nothing, "radius" => nothing, "candidate_radius" => nothing,
        "load_scale_lower_bound" => nothing, "radius_at_bound" => nothing,
        "valid_radius_min" => nothing, "valid_radius_max" => nothing,
        "distance_lower_bound" => nothing,
        "n_coils" => 0, "norm" => "weighted infinity norm |u_c - W_c| / |W_c|",
        "arithmetic" => "Float64",
        "knowledge_ids" => copy(_CERTIFICATE_KNOWLEDGE_IDS))
    keys_c, terms, droop = _cert_coils(eq)
    nc = length(keys_c)
    base["n_coils"] = nc
    if nc == 0
        base["reason"] = "no_voltage_dependent_injection"
        return base
    end
    if nc > Int(opts["certificate_max_coils"])
        base["reason"] = "coil_budget_exceeded"
        return base
    end
    slope_bounds = [sum(_law_slope_bound, l; init=0.0) for l in droop]

    # `free` leaves out free nodes that nothing connects to (see check_operability).
    pos = zeros(Int, length(eq.nodes))
    for (k, i) in enumerate(free)
        pos[i] = k
    end
    m = length(free)
    Yff = eq.Y[free, free]
    Yfs = eq.Y[free, eq.fixed]
    F = try
        lu(Yff; check=false)
    catch err
        err isa LinearAlgebra.SingularException || rethrow()
        nothing
    end
    if F === nothing || !issuccess(F)
        base["reason"] = "no_load_equations_singular"
        return base
    end
    # The fixed nodes at the candidate's own values (the source reference
    # unless the result reports another), as in the residual check.
    w = -(F \ (Yfs * V[eq.fixed]))
    any(!isfinite, w) && (base["reason"] = "no_load_equations_singular"; return base)
    Vnl = copy(V)
    Vnl[free] .= w
    W = [_fd_coil_voltage(Vnl, p, q) for (p, q) in keys_c]
    if any(x -> !(abs(x) > 0), W)
        base["reason"] = "zero_no_load_coil_voltage"
        return base
    end
    aW = abs.(W)

    # Accumulate, per coil c and distinct exponent e of S̄, the sums
    #   A[c,e] = Σ_d |K_cd| γ_de |W_d|^(e−1)         (current bound)
    #   B[c,e] = Σ_d |K_cd| γ_de (|e|+1) |W_d|^(e−1) (Lipschitz bound × |W_d|)
    # one column of K per sparse solve, without storing K.
    exps = sort!(unique!(reduce(vcat, [collect(Float64, keys(t)) for t in terms]; init=Float64[])))
    eidx = Dict(e => k for (k, e) in enumerate(exps))
    A = zeros(nc, length(exps)); B = zeros(nc, length(exps))
    # Droop laws: |i| ≤ G₀/a and Lip(i) ≤ G₀/a² + G₁/a on the annulus
    # (1 − ρ)|W_d| ≤ a ≤ (1 + ρ)|W_d|, with G₀(ρ) the sup of |g| over it and
    # G₁ the sup of |g'| over all voltages.
    #   Ad[c, j] = Σ_d |K_cd| G₀_d(ρ_j) / |W_d|  (× (1 − ρ)⁻¹ in the self-map,
    #                                           × (1 − ρ)⁻² in the contraction)
    #   Bd[c]    = Σ_d |K_cd| G₁_d               (× (1 − ρ)⁻¹ in the contraction)
    ρ_cand = maximum(abs.([_fd_coil_voltage(V, p, q) for (p, q) in keys_c] .- W) ./ aW)
    n = Int(opts["certificate_grid"])
    grid = sort!(unique!(vcat([k / n for k in 1:n-1], ρ_cand < 1 ? [ρ_cand] : Float64[])))
    value_bounds = [isempty(l) ? Float64[] :
        [sum(law -> _law_value_bound(law, (1 - ρ) * aW[d], (1 + ρ) * aW[d]), l; init=0.0) for ρ in grid]
        for (d, l) in enumerate(droop)]
    Ad = zeros(nc, length(grid)); Bd = zeros(nc)
    rhs = zeros(ComplexF64, m)
    for (d, (p, q)) in enumerate(keys_c)
        fill!(rhs, 0)
        p != 0 && pos[p] != 0 && (rhs[pos[p]] += 1)
        q != 0 && pos[q] != 0 && (rhs[pos[q]] -= 1)
        x = F \ rhs
        for (c, (pc, qc)) in enumerate(keys_c)
            k = abs((pc != 0 && pos[pc] != 0 ? x[pos[pc]] : 0.0im) -
                    (qc != 0 && pos[qc] != 0 ? x[pos[qc]] : 0.0im))
            iszero(k) && continue
            for (e, g) in terms[d]
                t = k * g * aW[d]^(e - 1)
                A[c, eidx[e]] += t
                B[c, eidx[e]] += t * (abs(e) + 1)
            end
            if !isempty(droop[d])
                @views Ad[c, :] .+= (k / aW[d]) .* value_bounds[d]
                Bd[c] += k * slope_bounds[d]
            end
        end
    end

    # Self-map margin and contraction factor at radius ρ, for unit scale.
    function conditions(j)
        ρ = grid[j]
        fa = [_cert_power_factor(e - 1, ρ) for e in exps]
        fb = [_cert_power_factor(e - 2, ρ) for e in exps]
        ad = @view Ad[:, j]
        selfmap = A * fa .+ ad ./ (1 - ρ)                                  # must be ≤ ρ |W_c|
        contraction = (B * fb .+ ad ./ (1 - ρ)^2 .+ Bd ./ (1 - ρ)) ./ aW   # must be < 1
        # Largest scale λ for which both hold at this ρ.
        λ = min(minimum(ρ .* aW ./ max.(selfmap, floatmin())),
                1 / max(maximum(contraction), floatmin()))
        (all(selfmap .<= ρ .* aW) && maximum(contraction) < 1, λ)
    end

    valid = Float64[]; best_λ = 0.0; best_ρ = nothing
    for (j, ρ) in enumerate(grid)
        ok, λ = conditions(j)
        ok && push!(valid, ρ)
        λ > best_λ && (best_λ = λ; best_ρ = ρ)
    end
    base["status"] = "assessed"
    base["candidate_radius"] = _json_number(ρ_cand)
    base["load_scale_lower_bound"] = best_ρ === nothing ? nothing : _json_number(best_λ)
    base["radius_at_bound"] = best_ρ
    containing = filter(>=(ρ_cand), valid)
    if !isempty(valid)
        # Every valid region holds exactly one solution, so the one in the
        # largest region lies in the smallest: within ρ_min of W.
        base["valid_radius_min"] = minimum(valid); base["valid_radius_max"] = maximum(valid)
    end
    gap = isempty(valid) ? nothing : ρ_cand - minimum(valid)
    if !isempty(containing)
        base["outcome"] = "contains_candidate"
        base["radius"] = minimum(containing)
    elseif !isempty(valid) && gap > Float64(opts["certificate_exclusion_margin"])
        base["outcome"] = "excludes_candidate"
        base["radius"] = maximum(valid)
        base["distance_lower_bound"] = _json_number(gap)
    else
        # Includes a candidate just outside every valid region but within the
        # exclusion margin of the certified solution: an approximate solution
        # there could be that solution.
        base["outcome"] = "inconclusive"
    end
    base
end
