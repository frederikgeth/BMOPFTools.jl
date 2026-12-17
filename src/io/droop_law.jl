# io/droop_law.jl
#
# A droop law as the OPF wrote it: one row of the result's `modeled_volt_watt`
# or `modeled_volt_var` record (ext/BMOPFOpfExt/results.jl), read for
# evaluation. The law in SI is
#
#     f(U) = baseline + Σ_i s_i · h_i(U − x_i),
#
# with U the monitored voltage magnitude [V], s_i [W/V or var/V] the slope
# change at knot x_i [V], and h_i the encoding's hinge: a smoothed ReLU, or
# the exact one, max(z, 0), for a hinge marked "exact" (written as its exact
# value on the voltage window) and under the complementarity encoding.
#
# Besides the value and slope, this file gives sup bounds of |f|, |f'| and
# |f''| that the post-OPF operability check needs for its certificate and its
# Kantorovich stage. They are closed-form, from the hinge shapes:
#
#   encoding          |h − ReLU| ≤          |h'| ≤   |h''| ≤
#   softplus          ε ln 2                 1        σ'(d/ε)/ε  (≤ 1/(4ε))
#   swish             0.279 ε                1.1      0.5/ε
#   quadratic spline  w/4,  w = 4 ln2 ε      1        1/(2w) for d < w, else 0
#   cubic spline      w/6,  w = 6 ln2 ε      1        (w − d)/w² for d < w, else 0
#   exact             0                      1        0 off the knot, ∞ at it
#
# with d the distance from the knot to the interval of U considered and σ the
# logistic function. The swish constants are the suprema over t of
# |tσ(t) − max(t, 0)| (0.2785, at t ≈ −1.28), of σ(t)(1 + t(1 − σ(t))) (1.0998),
# and of |2σ'(t) + tσ''(t)| (0.5, at t = 0), rounded up; a test samples them.

struct _ModeledLaw
    baseline::Float64
    slopes::Vector{Float64}
    knots::Vector{Float64}
    exact::Vector{Bool}
    mode::Symbol            # :softplus, :swish, :quadratic_spline, :cubic_spline, :exact
    eps::Float64            # smoothing width [V]; 0 when every hinge is exact
end

# The public modes of the record and the hinge each one evaluates.
const _MODELED_LAW_MODES = Dict(
    "user_defined" => :softplus, "builtin" => :softplus, "swish" => :swish,
    "quadratic_spline" => :quadratic_spline, "cubic_spline" => :cubic_spline,
    "complementarity" => :exact)

"""
    _modeled_law(row, baseline_key, slope_key) -> _ModeledLaw | nothing

Read one coil's row of a `modeled_volt_watt` (`"baseline_W"`,
`"slope_W_per_V"`) or `modeled_volt_var` (`"baseline_var"`,
`"slope_var_per_V"`) record. `nothing` when the row is not a well-formed SI
record of a supported encoding.
"""
function _modeled_law(row, baseline_key::AbstractString, slope_key::AbstractString)
    row isa AbstractDict && get(row, "units", nothing) == "SI" || return nothing
    mode = get(_MODELED_LAW_MODES, get(row, "mode", nothing), nothing)
    mode === nothing && return nothing
    eps = get(row, "epsilon_V", nothing)
    if mode === :exact
        eps = 0.0
    else
        eps isa Real && isfinite(eps) && eps > 0 || return nothing
    end
    baseline = get(row, baseline_key, nothing)
    baseline isa Real && isfinite(baseline) || return nothing
    hinges = get(row, "hinges", nothing)
    hinges isa AbstractVector || return nothing
    slopes = Float64[]; knots = Float64[]; exact = Bool[]
    for h in hinges
        h isa AbstractDict || return nothing
        a = get(h, slope_key, nothing); x = get(h, "breakpoint_V", nothing)
        a isa Real && x isa Real && isfinite(a) && isfinite(x) || return nothing
        push!(slopes, a); push!(knots, x)
        push!(exact, mode === :exact || get(h, "exact", false) === true)
    end
    _ModeledLaw(Float64(baseline), slopes, knots, exact, mode, Float64(eps))
end

_law_halfwidth(law::_ModeledLaw) =
    law.mode === :quadratic_spline ? _spline_halfwidth(law.eps, :quadratic_spline) :
    law.mode === :cubic_spline ? _spline_halfwidth(law.eps, :cubic_spline) : law.eps

# Hinge value and first derivative at z.
function _law_hinge(law::_ModeledLaw, exact::Bool, z::Float64)
    exact && return (max(z, 0.0), z > 0 ? 1.0 : 0.0)
    ε = law.eps
    if law.mode === :softplus
        return (max(z, 0.0) + ε * log1p(exp(-abs(z) / ε)), logistic(z / ε))
    elseif law.mode === :swish
        σ = logistic(z / ε)
        return (z * σ, σ + (z / ε) * σ * (1 - σ))
    elseif law.mode === :quadratic_spline
        w = _law_halfwidth(law)
        z <= -w && return (0.0, 0.0)
        z >= w && return (z, 1.0)
        return ((z + w)^2 / (4w), (z + w) / (2w))
    else # :cubic_spline
        w = _law_halfwidth(law)
        return (_cubic_hinge(z, w), _cubic_hinge_d1(z, w))
    end
end

"""
    _law_value(law, U) -> (f, f′)

The law and its derivative at the monitored voltage `U` [V]. At the knot of an
exact hinge the derivative is the one from the left.
"""
function _law_value(law::_ModeledLaw, U::Real)
    f = law.baseline; d = 0.0
    for (s, x, ex) in zip(law.slopes, law.knots, law.exact)
        h, h1 = _law_hinge(law, ex, Float64(U) - x)
        f += s * h; d += s * h1
    end
    f, d
end

# sup |h − ReLU| of one smoothed hinge over z with |z| ≥ d: softplus decays
# as ε·log(1 + e^(−d/ε)), the splines vanish outside their band, swish takes
# its global bound.
function _law_smoothing_gap(law::_ModeledLaw, d::Float64)
    law.mode === :softplus && return law.eps * log1p(exp(-d / law.eps))
    law.mode === :swish && return 0.279 * law.eps
    w = _law_halfwidth(law)
    law.mode === :quadratic_spline && return d < w ? w / 4 : 0.0
    law.mode === :cubic_spline && return d < w ? w / 6 : 0.0
    return 0.0
end

# sup over U ∈ [lo, hi] (U ≥ 0) of |f(U)|: the exact piecewise-linear curve
# peaks at an end of the interval or at a knot inside it, and each smoothed
# hinge departs from its ReLU by at most its gap at the knot's distance from
# the interval. With hi = Inf the curve must be flat past its last knot (the
# slopes sum to zero), else the bound is Inf.
function _law_value_bound(law::_ModeledLaw, lo::Float64=0.0, hi::Float64=Inf)
    lo = max(lo, 0.0)
    if !isfinite(hi)
        scale = sum(abs, law.slopes; init=0.0)
        abs(sum(law.slopes; init=0.0)) <= 1e-9 * max(scale, 1.0) || return Inf
    end
    exact_at(U) = law.baseline +
        sum((s * max(U - x, 0.0) for (s, x) in zip(law.slopes, law.knots)); init=0.0)
    points = vcat(lo, filter(x -> lo <= x <= hi, law.knots), isfinite(hi) ? [hi] : Float64[])
    peak = maximum(abs(exact_at(U)) for U in points)
    gap = 0.0
    for (s, x, ex) in zip(law.slopes, law.knots, law.exact)
        ex && continue
        d = x < lo ? lo - x : x > hi ? x - hi : 0.0
        gap += abs(s) * _law_smoothing_gap(law, d)
    end
    peak + gap
end

# sup of |f'|. With hinges of one monotone shape (all smoothed by softplus or
# a spline, or all exact), h' is nondecreasing in z with values in [0, 1], so
# at any U the weights w_i = h'(U − x_i) are nonincreasing in the knot order:
# Abel summation writes f'(U) = Σ_k (w_k − w_{k+1}) C_k with nonnegative
# coefficients summing to w_1 ≤ 1 and C_k the cumulative slope up to knot k,
# hence |f'| ≤ max_k |C_k|, the steepest segment of the curve. Otherwise
# (swish, or exact and smoothed hinges mixed) the triangle inequality.
function _law_slope_bound(law::_ModeledLaw)
    if law.mode !== :swish && (all(law.exact) || !any(law.exact))
        order = sortperm(law.knots)
        C = 0.0; peak = 0.0
        for i in order
            C += law.slopes[i]; peak = max(peak, abs(C))
        end
        return peak
    end
    sum((abs(s) * (!ex && law.mode === :swish ? 1.1 : 1.0)
         for (s, ex) in zip(law.slopes, law.exact)); init=0.0)
end

# sup of |f''| over U ∈ [lo, hi]; Inf when an exact knot lies in the interval.
function _law_curvature_bound(law::_ModeledLaw, lo::Float64, hi::Float64)
    total = 0.0
    for (s, x, ex) in zip(law.slopes, law.knots, law.exact)
        iszero(s) && continue
        d = x < lo ? lo - x : x > hi ? x - hi : 0.0        # distance knot → interval
        c = if ex
            d > 0 ? 0.0 : Inf
        elseif law.mode === :softplus
            σ = logistic(d / law.eps)
            σ * (1 - σ) / law.eps
        elseif law.mode === :swish
            0.5 / law.eps
        elseif law.mode === :quadratic_spline
            w = _law_halfwidth(law)
            d < w ? 1 / (2w) : 0.0
        else
            w = _law_halfwidth(law)
            max(w - d, 0.0) / w^2
        end
        total += abs(s) * c
    end
    total
end

# The droop laws that replace the frozen setpoint of one IBR coil in the
# frozen-dispatch equations: `q` the injected reactive power Q(U) [var] under
# Volt-var, `p` the injected active power P(U) [W] when the Volt-watt cap
# binds. `nothing` keeps that setpoint frozen. U is the coil's own voltage
# magnitude (closures are built only where the law monitors it).
struct _DroopClosure
    ibr::String
    coil::Int
    p::Union{Nothing,_ModeledLaw}
    q::Union{Nothing,_ModeledLaw}
end
