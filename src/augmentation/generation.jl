# Generation pass: slack cost assignment and reactive capability bounds.
#
# Slack cost
# ──────────
# The voltage source IS the network's current slack (see ext/BMOPFOpfExt/source.jl).
# If a source has no cost yet, a non-zero per-phase cost is written onto the
# voltage_source so imported slack power is priced in the OPF objective. No phantom
# slack generator is created. This mirrors the from_pmd convention.
#
# Reactive bounds
# ───────────────
# For each existing generator that has p_max defined but lacks q_min/q_max,
# symmetric reactive bounds are derived from the recipe power-factor setting:
#   Q_max = P_max × tan(arccos(pf))
# Default: pf = 0.90 (EN 50549-1:2019, LV grid-connected DERs).

# Rule label and confidence of the P-based reactive capability
# |Q| ≤ P_max·tan(arccos pf). Only pf = 0.90 is a published requirement
# (EN 50549-1:2019, cos φ 0.90 for LV DERs). Any other pf, 0.95 included, is a
# study choice: IEEE 1547-2018 sets reactive capability as a fraction of
# nameplate kVA (Category B 44 % both ways), which this rule does not encode.
function _q_rule(pf::Float64)
    pf ≈ 0.90 && return ("EN50549-1:2019_cos_phi_0.90", :standard)
    return ("cos_phi_$(round(pf, digits=3))_P_based", :heuristic)
end

function _apply_generation!(net′::Dict{String,Any},
                              entries::Vector{TransformEntry},
                              r::AugmentationRecipe)
    gens = get!(net′, "generator", Dict{String,Any}())

    # ── Slack cost on the voltage source ────────────────────────────────────────
    if r.apply_slack_generator
        for (vsid, vs) in get(net′, "voltage_source", Dict())
            vs isa Dict || continue
            src_bus = get(vs, "bus", nothing)
            src_bus isa String || continue

            # Don't overwrite an existing cost
            haskey(vs, "cost") && continue

            tm = string.(get(vs, "terminal_map", String[]))
            isempty(tm) && continue
            n_phases = length(tm)

            vs["cost"] = fill(r.slack_cost, n_phases)
            push!(entries, TransformEntry(
                :voltage_source, vsid, "cost", nothing, vs["cost"],
                "TFspec_Eq135_slack_generation", :standard,
                "priced slack at source bus '$(src_bus)'; " *
                "cost=$(r.slack_cost) \$/kWh on $(n_phases) phase(s)"))
        end
    end

    # ── Reactive capability bounds ────────────────────────────────────────────
    if r.apply_q_bounds
        pf   = r.q_capability_pf
        rule, conf = _q_rule(pf)
        tan_phi = tan(acos(pf))

        for (gid, g) in gens
            g isa Dict || continue
            (haskey(g, "q_min") || haskey(g, "q_max")) && continue
            p_max = get(g, "p_max", nothing)
            p_max isa AbstractVector || continue
            isempty(p_max) && continue

            q_max_vec = Float64.(p_max) .* tan_phi
            q_min_vec = -q_max_vec

            g["q_min"] = q_min_vec
            g["q_max"] = q_max_vec

            push!(entries, TransformEntry(
                :generator, gid, "q_min", nothing, q_min_vec,
                rule, conf,
                "Q_min = -P_max × tan(arccos($(pf)))"))
            push!(entries, TransformEntry(
                :generator, gid, "q_max", nothing, q_max_vec,
                rule, conf,
                "Q_max = P_max × tan(arccos($(pf))) ≈ $(round(tan_phi, digits=3)) × P_max"))
        end
    end
end

# Standardize a single-phase device's `i_max` to the per-conductor [phase, neutral]
# form. A single-phase generator/IBR has ONE current (the phase and its return
# carry the same magnitude), so a length-1 `i_max` is duplicated to length 2 — the
# canonical per-conductor shape — without changing the physics (the engine still
# stamps a single current circle). Star devices with ≥2 phases are left untouched
# (their neutral rating, if any, is a genuinely independent value).
function _normalize_single_phase_imax!(net′::Dict{String,Any},
                                       entries::Vector{TransformEntry})
    pad!(ctype, id, dev, is_single) = begin
        is_single || return
        v = get(dev, "i_max", nothing)
        (v isa AbstractVector && length(v) == 1) || return
        old = copy(v)
        dev["i_max"] = [Float64(v[1]), Float64(v[1])]
        push!(entries, TransformEntry(ctype, id, "i_max", old, dev["i_max"],
            "per_conductor_imax_single_phase", :standard,
            "single-phase i_max standardized to per-conductor [phase, neutral]"))
    end
    for (gid, g) in get(net′, "generator", Dict())
        g isa Dict || continue
        is_single = get(g, "configuration", "WYE") != "DELTA" &&
                    length(Vector{String}(get(g, "terminal_map", String[]))) == 2
        pad!(:generator, gid, g, is_single)
    end
    for (iid, inv) in get(net′, "ibr", Dict())
        inv isa Dict || continue
        pad!(:ibr, iid, inv, get(inv, "topology", "") == "SINGLE_PHASE")
    end
end

# ── Reactive-power boundedness of generators (issue #560) ────────────────────
#
# A generator's reactive power Q_k has an explicit bound in the OPF only where
# it declares one: `q_min[k]` from below, `q_max[k]` from above, and `s_max[k]`
# on both sides through the apparent-power circle P_k² + Q_k² ≤ s_max[k]²
# (ext/BMOPFOpfExt/generator.jl). A missing `q_min` or `q_max` adds no row: no
# explicit bound on that side, not zero. `i_max` is not counted as an explicit
# Q bound: with voltage limits it can limit Q implicitly, without them not.

# Number of coils of a generator, which is also the number of P/Q/s_max bound
# entries. Mirrors `_generator_positions` in ext/BMOPFOpfExt/data_utils.jl:
# a two-terminal SINGLE_PHASE or DELTA unit is one coil, a three-terminal
# DELTA unit three coils, and a WYE unit one coil per phase terminal.
function _generator_coil_count(g::AbstractDict, nlabels)::Int
    tm  = string.(get(g, "terminal_map", String[]))
    cfg = get(g, "configuration", "WYE")
    cfg == "SINGLE_PHASE" && length(tm) == 2 && return 1
    cfg == "DELTA" && return length(tm) == 2 ? 1 : length(tm)
    return length(_phase_positions(tm, nlabels))
end

# Finite numeric bound vector of a generator field, or an empty vector when the
# field is absent or not numeric (JSON has no infinity, so a declared entry is
# finite in practice; a non-finite entry is treated as absent).
function _generator_bound_vector(g::AbstractDict, field::AbstractString)::Vector{Float64}
    v = get(g, field, nothing)
    v isa AbstractVector || return Float64[]
    all(x -> x isa Real, v) || return Float64[]
    return Float64.(v)
end

_has_bound_entry(v::Vector{Float64}, k::Int) = k <= length(v) && isfinite(v[k])

"""
    _generator_q_gaps(g, nlabels) -> NamedTuple

Coils of generator `g` without an explicit reactive-power bound on at least one side.
Fields: `coils` (sorted coil indices), `missing_q_min` and `missing_q_max`
(coils with that side free), and `n_coils`. A coil with an `s_max` entry is
bounded on both sides by the apparent-power circle.
"""
function _generator_q_gaps(g::AbstractDict, nlabels)
    q_min = _generator_bound_vector(g, "q_min")
    q_max = _generator_bound_vector(g, "q_max")
    s_max = _generator_bound_vector(g, "s_max")
    n = max(_generator_coil_count(g, nlabels),
            (length(_generator_bound_vector(g, f))
             for f in ("p_min", "p_max", "q_min", "q_max", "s_max"))...)
    lo = [k for k in 1:n if !_has_bound_entry(s_max, k) && !_has_bound_entry(q_min, k)]
    hi = [k for k in 1:n if !_has_bound_entry(s_max, k) && !_has_bound_entry(q_max, k)]
    return (coils = sort!(union(lo, hi)), missing_q_min = lo, missing_q_max = hi,
            n_coils = n)
end

"""
    _generator_s_max_proposal(g, coils, n_coils) -> Union{Vector{Float64},Nothing}

The `s_max` vector that bounds every coil in `coils` (the coils of `g` without
an explicit reactive-power bound) while keeping any declared `s_max` entries
and never cutting into the region the declared bounds allow.

For coil `k`, let `p̂ = max(|p_min[k]|, |p_max[k]|)` and `q̂ = max(|q_min[k]|,
|q_max[k]|)` over the entries `g` declares. An entry for a coil in `coils` is
`hypot(p̂, q̂)` (just `p̂` when the coil declares no Q bound), so every corner of
the declared P/Q box stays inside the circle. `s_max` has one entry per coil of
the unit, `n_coils` in all, so a coil that already has both Q bounds also needs
an entry; it gets `hypot(p̂, q̂)` too, which does not bind on its finite box.

Returns `nothing` (no change) when no safe proposal exists: a coil in `coils`
falls inside the declared `s_max` vector; a coil in `coils` declares no power
bound, or only zeros (an `s_max` of zero would also pin P); or a coil that
needs a non-binding fill entry has no finite P box (`p_min` and `p_max` both
declared), so no finite value is guaranteed not to bind. JSON has no infinity.
"""
function _generator_s_max_proposal(g::AbstractDict, coils::Vector{Int}, n_coils::Int)
    isempty(coils) && return nothing
    s_old = _generator_bound_vector(g, "s_max")
    any(k -> k <= length(s_old), coils) && return nothing
    p_min, p_max, q_min, q_max = (_generator_bound_vector(g, f)
                                  for f in ("p_min", "p_max", "q_min", "q_max"))
    peak(vs, k) = (c = [abs(v[k]) for v in vs if _has_bound_entry(v, k)];
                   isempty(c) ? nothing : maximum(c))
    s_new = copy(s_old)
    for k in (length(s_old) + 1):n_coils
        p̂ = peak((p_min, p_max), k)
        q̂ = peak((q_min, q_max), k)
        if k in coils
            # Rating for a coil without an explicit Q bound.
            p̂ === nothing && q̂ === nothing && return nothing
            s_k = hypot(something(p̂, 0.0), something(q̂, 0.0))
            s_k > 0 || return nothing
        else
            # Fill for a coil already bounded by q_min and q_max: must not bind.
            (_has_bound_entry(p_min, k) && _has_bound_entry(p_max, k)) || return nothing
            s_k = hypot(p̂, q̂)
            s_k > 0 || return nothing
        end
        push!(s_new, s_k)
    end
    return s_new
end

# Opt-in fix_case pass: set the apparent-power rating `s_max` of every generator
# with a coil that has no explicit reactive-power bound (see `_generator_q_gaps`),
# using `_generator_s_max_proposal`. Declared q_min/q_max/s_max entries are never
# overwritten; the circle contains the finite points used to size it but can
# cut into the open Q side (see bound_generator_reactive_power). Generators for which no
# safe proposal exists are left unchanged, and `W.PRE.GENERATOR_Q_BOUND_MISSING`
# keeps reporting them.
function _fix_generator_apparent_power!(net′::Dict{String,Any},
                                        entries::Vector{TransformEntry})
    gens = get(net′, "generator", nothing)
    gens isa AbstractDict || return
    # Without resolvable terminal roles (a malformed `terminal_conventions`
    # block, reported elsewhere) the coil counts are unknown: change nothing.
    roles = _terminal_roles_or_nothing(net′)
    roles === nothing && return
    nlabels = roles.neutral
    for gid in sort!(collect(keys(gens)))
        g = gens[gid]
        g isa AbstractDict || continue
        gaps = _generator_q_gaps(g, nlabels)
        s_new = _generator_s_max_proposal(g, gaps.coils, gaps.n_coils)
        s_new === nothing && continue
        old = haskey(g, "s_max") ? deepcopy(g["s_max"]) : nothing
        g["s_max"] = s_new
        push!(entries, TransformEntry(
            :generator, String(gid), "s_max", old, s_new,
            "s_max_from_declared_power_bounds", :heuristic,
            "no explicit reactive-power bound on coil(s) $(join(gaps.coils, ", ")); " *
            "s_max[k] = hypot(max(|p_min[k]|, |p_max[k]|), max(|q_min[k]|, |q_max[k]|)) " *
            "over the declared entries; the circle contains the finite points used to size it " *
            "but can remove feasible dispatches on an open Q side or make the case infeasible"))
    end
end
