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
# which a solution in D(ρ) persists.
#
# Shifted regions. Bounding the whole current through |K| entrywise loses
# the cancellation between phases and between loads and generation. For a
# region D = {u : |u_c − z_c| ≤ ρ s_c} with any center z and shape s,
#
#     T_λ(u) − z = (W − z − λ K i(z)) − λ K (i(u) − i(z)),
#
# and the first term is computed exactly with one solve. The region is a
# self-map of T_λ and T_λ a contraction (weighted by s) on it when
#
#     |W_c − z_c − λ b_c| + λ Σ_d |K_cd| V_d(ρ s_d) ≤ ρ s_c,   b = K i(z),
#     λ Σ_d |K_cd| L_d(ρ) s_d < s_c,
#
# with V_d bounding |i_d(u) − i_d(z_d)| over the disc. The first condition is
# convex in λ and the second increasing, so holding at λ = 0 (W ∈ D) and at
# λ = 1 they hold on [0, 1]: the solution moves continuously from W inside D,
# and the candidate, if in D, is that solution. Three such regions are tried:
# centered at the no-load voltages (s = |W|), at the midpoint between them and
# the candidate, and at the candidate (s from the coil's voltage drop). Single-phase forms of this certificate:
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


# Radii tried for each shifted region, geometrically between the smallest
# that holds W and the largest whose discs keep away from zero.
const _CERT_SHIFTED_GRID = 24
# Floor of a shifted region's shape, as a fraction of the no-load coil
# voltage, so that a coil with no voltage drop still has room.
const _CERT_SHAPE_FLOOR = 0.02
# Coils per block of sparse solves; their |K| columns enter matrix products.
const _CERT_BLOCK = 64
# Memory for the per-chunk accumulators and solve buffers of the threaded
# certificate pass, together: more threads than fit use fewer chunks.
const _CERT_CHUNK_MEMORY = 2^31

# Lipschitz constant of coil d's current over the annulus [lo, hi]: the terms
# of its law, Σ_e γ_e (|e| + 1) r^(e−2), and its droop laws, G₀/lo² + G₁/lo.
function _cert_lipschitz(terms_d, droop_d, slope_d, lo, hi)
    lo > 0 || return Inf
    L = 0.0
    for (e, g) in terms_d
        L += g * (abs(e) + 1) * max(lo^(e - 2), hi^(e - 2))
    end
    isempty(droop_d) ||
        (L += sum(law -> _law_value_bound(law, lo, hi), droop_d; init=0.0) / lo^2 + slope_d / lo)
    L
end

# Bound on |i_d(u) − i_d(z)| over |u − z| ≤ δ, with |z| = zm. A term
# γ|u|^e/ū changes by |γ| |1/ū − 1/z̄| = |γ||u − z|/(|u||z|) when e = 0, and
# otherwise by at most |γ| (max r^(e−1) · δ/√(lo·zm) + max |r^(e−1) − zm^(e−1)|),
# since |u/|u| − z/|z|| ≤ |u − z|/√(|u||z|). Droop laws: their Lipschitz
# constant times δ.
function _cert_variation(terms_d, droop_d, slope_d, zm, δ)
    lo = zm - δ
    lo > 0 || return Inf
    hi = zm + δ
    v = 0.0
    for (e, g) in terms_d
        v += e == 0 ? g * δ / (lo * zm) :
             g * (max(lo^(e - 1), hi^(e - 1)) * δ / sqrt(lo * zm) +
                  max(abs(lo^(e - 1) - zm^(e - 1)), abs(hi^(e - 1) - zm^(e - 1))))
    end
    isempty(droop_d) ||
        (v += (sum(law -> _law_value_bound(law, lo, hi), droop_d; init=0.0) / lo^2 + slope_d / lo) * δ)
    v
end

# sup{λ ≥ 0 : |a − λb| + λv ≤ h}, for a function convex in λ that is ≤ 0 at
# λ = 0 (bisection; 0 when it is not).
function _cert_max_scale(a::ComplexF64, b::ComplexF64, v::Float64, h::Float64)
    f(λ) = abs(a - λ * b) + λ * v - h
    f(0.0) <= 0 || return 0.0
    hi = 1.0
    while f(hi) <= 0
        hi *= 2
        hi > 1e12 && return hi
    end
    lo = 0.0
    for _ in 1:60
        mid = (lo + hi) / 2
        f(mid) <= 0 ? (lo = mid) : (hi = mid)
    end
    lo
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
                                  opts::AbstractDict; free::AbstractVector{Int}=eq.free,
                                  n_chunks::Union{Nothing,Int}=nothing,
                                  block::Int=_CERT_BLOCK)
    base = Dict{String,Any}("status" => "not_assessed", "reason" => nothing,
        "outcome" => nothing, "radius" => nothing, "candidate_radius" => nothing,
        "load_scale_lower_bound" => nothing, "radius_at_bound" => nothing,
        "valid_radius_min" => nothing, "valid_radius_max" => nothing,
        "distance_lower_bound" => nothing, "region" => nothing, "region_at_bound" => nothing,
        "regions" => Dict{String,Any}[],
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

    us = [_fd_coil_voltage(V, p, q) for (p, q) in keys_c]
    ρ_cand = maximum(abs.(us .- W) ./ aW)
    n = Int(opts["certificate_grid"])
    grid = sort!(unique!(vcat([k / n for k in 1:n-1], ρ_cand < 1 ? [ρ_cand] : Float64[])))

    # The uniform region around W: per coil c and distinct exponent e of S̄,
    #   A[c,e] = Σ_d |K_cd| γ_de |W_d|^(e−1)         (current bound)
    #   B[c,e] = Σ_d |K_cd| γ_de (|e|+1) |W_d|^(e−1) (Lipschitz bound × |W_d|)
    # and for droop laws, with G₀(ρ) the sup of |g| over the annulus
    # (1 − ρ)|W_d| ≤ a ≤ (1 + ρ)|W_d| and G₁ the sup of |g'|,
    #   Ad[c, j] = Σ_d |K_cd| G₀_d(ρ_j) / |W_d|  (× (1 − ρ)⁻¹ in the self-map,
    #                                           × (1 − ρ)⁻² in the contraction)
    #   Bd[c]    = Σ_d |K_cd| G₁_d               (× (1 − ρ)⁻¹ in the contraction)
    exps = sort!(unique!(reduce(vcat, [collect(Float64, keys(t)) for t in terms]; init=Float64[])))
    eidx = Dict(e => k for (k, e) in enumerate(exps))
    Ga = zeros(nc, length(exps))
    for d in 1:nc, (e, g) in terms[d]
        Ga[d, eidx[e]] = g * aW[d]^(e - 1)
    end
    Gb = Ga .* reshape([abs(e) + 1 for e in exps], 1, :)
    droop_coils = [d for d in 1:nc if !isempty(droop[d])]
    VB = zeros(length(droop_coils), length(grid))
    for (k, d) in enumerate(droop_coils), (j, ρ) in enumerate(grid)
        VB[k, j] = sum(law -> _law_value_bound(law, (1 - ρ) * aW[d], (1 + ρ) * aW[d]), droop[d];
                       init=0.0) / aW[d]
    end
    droop_pos = zeros(Int, nc)
    for (k, d) in enumerate(droop_coils)
        droop_pos[d] = k
    end

    # The shifted regions: center z (coil voltages of a node-voltage vector
    # between the no-load and the solved one), shape s, the exact term
    # a − λb with a = W − z and b = K i(z), and their radii.
    rows, cols, vals = Int[], Int[], Float64[]
    for (c, (p, q)) in enumerate(keys_c)
        p != 0 && pos[p] != 0 && (push!(rows, c); push!(cols, pos[p]); push!(vals, 1.0))
        q != 0 && pos[q] != 0 && (push!(rows, c); push!(cols, pos[q]); push!(vals, -1.0))
    end
    C = sparse(rows, cols, vals, nc, m)
    drop = abs.(us .- W)
    regions = NamedTuple[]
    for (name, τ, shape) in (("no_load", 0.0, aW),
                             ("midpoint", 0.5, drop ./ 2 .+ _CERT_SHAPE_FLOOR .* aW),
                             ("candidate", 1.0, drop .+ _CERT_SHAPE_FLOOR .* aW))
        Vz = copy(V)
        Vz[free] .= (1 - τ) .* Vnl[free] .+ τ .* V[free]
        z = [_fd_coil_voltage(Vz, p, q) for (p, q) in keys_c]
        # Cᵀ i(z): the injection part of the residual at Vz.
        Fz = equilibrium_residual(eq, Vz)
        YV = eq.Y * Vz
        b = C * (F \ [Fz[eq._free_position[i]] - YV[i] for i in free])
        all(isfinite, b) || continue
        a = W .- z
        ρW = maximum(abs.(a) ./ shape)
        ρmax = 0.999 * minimum(abs.(z) ./ shape)
        ρW < ρmax || continue
        rg = exp.(range(log(max(ρW, 1e-6)), log(ρmax); length=_CERT_SHIFTED_GRID))
        ρc = maximum(abs.(us .- z) ./ shape)
        ρW <= ρc < ρmax && (rg = sort!(push!(collect(rg), ρc)))
        push!(regions, (name=name, z=z, s=shape, a=a, b=b, rhoW=ρW, rhoc=ρc, grid=rg))
    end
    shifted_cols = [(r, j) for r in eachindex(regions) for j in eachindex(regions[r].grid)]
    ns = length(shifted_cols)
    Vm = zeros(nc, 2ns)            # Lipschitz × shape (contraction), then variation (self-map)
    for (col, (r, j)) in enumerate(shifted_cols)
        reg = regions[r]; ρ = reg.grid[j]
        for d in 1:nc
            δ = ρ * reg.s[d]; zm = abs(reg.z[d])
            Vm[d, col] = _cert_lipschitz(terms[d], droop[d], slope_bounds[d], zm - δ, zm + δ) * reg.s[d]
            Vm[d, ns + col] = _cert_variation(terms[d], droop[d], slope_bounds[d], zm, δ)
        end
    end

    # One pass: |K| a block of columns at a time (sparse solves), entering
    # matrix products for every sum above. The blocks are independent: they
    # are split into contiguous chunks, one per task, each with its own
    # shallow copy of the factorization (its own solve workspace) and its own
    # accumulators, which are then added in chunk order. The split depends only
    # on the number of chunks, so a given thread count gives the same bits.
    block >= 1 || throw(ArgumentError("block must be at least 1, got $block"))
    Ct = sparse(transpose(C))
    starts = collect(1:block:nc)
    has_droop = any(!=(0), droop_pos)
    # Each chunk holds its own accumulators (8 bytes per coil and column), its
    # solve buffers (two complex m×block), the per-block temporaries C·X and
    # |K| (24 bytes per coil and block column), and one product as large as
    # its widest accumulator: cap the number of chunks so that they fit in
    # _CERT_CHUNK_MEMORY together. The factorization's own workspace, shared
    # numeric factors aside, is not counted.
    widest = max(length(exps), has_droop ? length(grid) : 0, 2ns, 1)
    per_chunk = 8 * nc * (2length(exps) + (has_droop ? length(grid) : 0) + 1 + 2ns + widest) +
                24 * nc * block + 32 * m * block
    nchunks = clamp(something(n_chunks, Threads.nthreads()), 1,
                    max(min(length(starts), _CERT_CHUNK_MEMORY ÷ max(per_chunk, 1)), 1))
    bounds = round.(Int, range(0, length(starts); length=nchunks + 1))
    function accumulate(chunk)
        # `local`: the enclosing function assigns these names too, and a
        # closure would otherwise share them across tasks.
        local A, B, Ad, Bd, Acc, Fc
        A = zeros(nc, length(exps)); B = zeros(nc, length(exps))
        Ad = has_droop ? zeros(nc, length(grid)) : nothing   # only droop coils enter it
        Bd = zeros(nc); Acc = zeros(nc, 2ns)
        Fc = chunk == 1 ? F : copy(F)
        buffers = Dict{Int,Tuple{Matrix{ComplexF64},Matrix{ComplexF64}}}()   # by block width
        for first_ in starts[bounds[chunk]+1:bounds[chunk+1]]
            idx = first_:min(first_ + block - 1, nc)
            Bm, X = get!(() -> (zeros(ComplexF64, m, length(idx)), zeros(ComplexF64, m, length(idx))),
                         buffers, length(idx))
            copyto!(Bm, Ct[:, idx])
            ldiv!(X, Fc, Bm)
            Kb = abs.(C * X)                                   # |K[:, idx]|
            A .+= Kb * Ga[idx, :]
            B .+= Kb * Gb[idx, :]
            Bd .+= Kb * slope_bounds[idx]
            dl = [k for (k, d) in enumerate(idx) if droop_pos[d] != 0]
            isempty(dl) || (Ad .+= Kb[:, dl] * VB[droop_pos[collect(idx)[dl]], :])
            ns > 0 && (Acc .+= Kb * Vm[idx, :])
        end
        (A, B, Ad, Bd, Acc)
    end
    parts = if nchunks == 1
        [accumulate(1)]
    else
        tasks = [Threads.@spawn accumulate(c) for c in 1:nchunks]
        map(fetch, tasks)
    end
    A, B, Ad, Bd, Acc = parts[1]
    for p in parts[2:end]
        A .+= p[1]; B .+= p[2]; has_droop && (Ad .+= p[3]); Bd .+= p[4]; Acc .+= p[5]
    end
    no_droop = zeros(nc)

    # Self-map margin and contraction factor at radius ρ, for unit scale.
    function conditions(j)
        ρ = grid[j]
        fa = [_cert_power_factor(e - 1, ρ) for e in exps]
        fb = [_cert_power_factor(e - 2, ρ) for e in exps]
        ad = Ad === nothing ? no_droop : @view Ad[:, j]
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
    summaries = Dict{String,Any}[Dict{String,Any}("name" => "no_load_uniform",
        "center" => "no-load coil voltages", "shape" => "no-load coil voltage magnitudes",
        "contains_candidate" => any(>=(ρ_cand), valid),
        "load_scale_lower_bound" => best_ρ === nothing ? nothing : _json_number(best_λ),
        "radius_at_bound" => best_ρ, "candidate_radius" => _json_number(ρ_cand),
        "valid_radius_min" => isempty(valid) ? nothing : minimum(valid),
        "valid_radius_max" => isempty(valid) ? nothing : maximum(valid))]
    shifted_best = (λ=0.0, region=nothing, ρ=nothing)
    for (r, reg) in enumerate(regions)
        rvalid = Float64[]; rλ = 0.0; rρ = nothing
        for (j, ρ) in enumerate(reg.grid)
            col = findfirst(==((r, j)), shifted_cols)
            c = @view Acc[:, col]; v = @view Acc[:, ns + col]
            ok = all(abs.(reg.a .- reg.b) .+ v .<= ρ .* reg.s) && all(c .< reg.s)
            ok && push!(rvalid, ρ)
            λ = min(minimum(_cert_max_scale(reg.a[i], reg.b[i], v[i], ρ * reg.s[i]) for i in 1:nc),
                    minimum(reg.s ./ max.(c, floatmin())))
            λ > rλ && (rλ = λ; rρ = ρ)
        end
        push!(summaries, Dict{String,Any}("name" => reg.name,
            "center" => reg.name == "no_load" ? "no-load coil voltages" :
                        reg.name == "midpoint" ? "midway between the no-load and solved coil voltages" :
                        "solved coil voltages",
            "shape" => reg.name == "no_load" ? "no-load coil voltage magnitudes" :
                       "coil voltage drop plus $(_CERT_SHAPE_FLOOR) of the no-load magnitude",
            "contains_candidate" => any(>=(reg.rhoc), rvalid),
            "load_scale_lower_bound" => rρ === nothing ? nothing : _json_number(rλ),
            "radius_at_bound" => rρ, "candidate_radius" => _json_number(reg.rhoc),
            "valid_radius_min" => isempty(rvalid) ? nothing : minimum(rvalid),
            "valid_radius_max" => isempty(rvalid) ? nothing : maximum(rvalid)))
        rλ > shifted_best.λ && (shifted_best = (λ=rλ, region=reg.name, ρ=rρ))
    end

    base["status"] = "assessed"
    base["regions"] = summaries
    base["candidate_radius"] = _json_number(ρ_cand)
    # The best bound over every region; the region that gives it.
    if best_ρ !== nothing || shifted_best.region !== nothing
        if shifted_best.λ > best_λ
            base["load_scale_lower_bound"] = _json_number(shifted_best.λ)
            base["radius_at_bound"] = shifted_best.ρ; base["region_at_bound"] = shifted_best.region
        else
            base["load_scale_lower_bound"] = _json_number(best_λ)
            base["radius_at_bound"] = best_ρ; base["region_at_bound"] = "no_load_uniform"
        end
    end
    containing = filter(>=(ρ_cand), valid)
    if !isempty(valid)
        # Every valid region holds exactly one solution, so the one in the
        # largest region lies in the smallest: within ρ_min of W.
        base["valid_radius_min"] = minimum(valid); base["valid_radius_max"] = maximum(valid)
    end
    gap = isempty(valid) ? nothing : ρ_cand - minimum(valid)
    shifted_contains = [sm["name"] for sm in summaries[2:end] if sm["contains_candidate"]]
    if !isempty(containing)
        base["outcome"] = "contains_candidate"
        base["radius"] = minimum(containing); base["region"] = "no_load_uniform"
    elseif !isempty(shifted_contains)
        base["outcome"] = "contains_candidate"
        base["region"] = first(shifted_contains)
        sm = summaries[findfirst(x -> x["name"] == base["region"], summaries)]
        base["radius"] = sm["valid_radius_max"]
    elseif !isempty(valid) && gap > Float64(opts["certificate_exclusion_margin"])
        base["outcome"] = "excludes_candidate"
        base["radius"] = maximum(valid); base["region"] = "no_load_uniform"
        base["distance_lower_bound"] = _json_number(gap)
    else
        # Includes a candidate just outside every valid region but within the
        # exclusion margin of the certified solution: an approximate solution
        # there could be that solution.
        base["outcome"] = "inconclusive"
    end
    base
end
