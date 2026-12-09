# Smooth piecewise-linear control-curve encoding for Volt-var / Volt-watt droop.
#
# A piecewise-linear characteristic f(U) defined by non-decreasing breakpoints
# (x₁,y₁) … (xₙ,yₙ), clamped flat outside [x₁, xₙ], is encoded as a sum of
# shifted/scaled ReLU functions (Geth, "ReLU-sum encoding"):
#
#     f(U) = y₁ + Σ_i  aᵢ · ReLU(U − x̄ᵢ)
#
# Each interior segment i (between xᵢ and xᵢ₊₁) with slope sᵢ contributes two
# terms — (+sᵢ, xᵢ) turns the slope on at the segment start, (−sᵢ, xᵢ₊₁) turns it
# off again at the segment end — so the slope telescopes correctly and the curve
# is flat (= y₁) below x₁ and flat (= yₙ) above xₙ. This is exactly the two-triple
# form used for the canonical Volt-Watt example. Where two sloped segments meet,
# their two terms share a knot and are merged into one carrying the slope change.
#
# For a gradient-based solver (Ipopt) the kinked ReLU is replaced by the smooth
# softplus surrogate
#
#     reluε(x) = ε · log1pexp(x/ε),     reluε'(x) = logistic(x/ε)
#
# evaluated with the numerically stable `log1pexp` / `logistic` from StatsFuns and
# registered as a JuMP nonlinear operator (analytic 1st/2nd derivatives) so that
# JuMP/Ipopt differentiate it exactly. ε → 0 recovers the exact ReLU. The
# native `softplus=:swish` mode uses `x * logistic(x / ε)` instead, preserving
# the `:logistic` operator head for backends such as Gurobi.

"""
    breakpoints_to_triples(xs, ys) -> (baseline, triples)

Convert a piecewise-linear characteristic through points `(xs[i], ys[i])` into the
ReLU-sum encoding. Returns `baseline = ys[1]` and `triples`, a vector of
`(a, x̄)` pairs such that

    f(U) = baseline + Σ a · ReLU(U − x̄)

reproduces the characteristic and clamps flat outside `[xs[1], xs[end]]`.

`xs` must be strictly increasing; `xs`/`ys` equal length ≥ 2. Zero-slope segments
contribute no triples. Each knot appears at most once: where two sloped segments
meet, their terms are merged into one triple carrying the slope change, and a
triple whose slope change is exactly zero (collinear neighbors) is dropped.
"""
function breakpoints_to_triples(xs::AbstractVector{<:Real}, ys::AbstractVector{<:Real})
    curve = BMOPFTools._piecewise_linear_hinges(xs, ys)
    return (baseline=curve.baseline, triples=curve.hinges)
end

"Exact (kinked) evaluation of a ReLU-sum curve — used for testing the encoding."
function curve_value_exact(baseline::Real, triples, u::Real)
    acc = Float64(baseline)
    for (a, x̄) in triples
        acc += a * max(0.0, Float64(u) - x̄)
    end
    return acc
end

"""Smooth evaluation of a ReLU-sum curve — mirrors the JuMP expression."""
function curve_value_smooth(baseline::Real, triples, u::Real, ε::Real;
                            encoding::Symbol=:softplus)
    encoding in BMOPFTools._SMOOTH_RELU_ENCODINGS || throw(ArgumentError(
        "encoding must be one of " *
        "$(join(repr.(BMOPFTools._SMOOTH_RELU_ENCODINGS), ", ")), got :$encoding"))
    acc = Float64(baseline)
    for (a, x̄) in triples
        acc += a * BMOPFTools._smooth_relu(
            Float64(u) - Float64(x̄), Float64(ε), encoding)
    end
    return acc
end

function _swish_value(z::Float64, ε::Float64)
    t = z / ε
    isfinite(t) && return z * logistic(t)
    return t > 0 ? z : -0.0
end

"""
    relu_operator(model, ε; name) -> op

Register the smooth-ReLU `reluε(x) = ε·log1pexp(x/ε)` as a JuMP nonlinear
operator on `model`, with analytic first and second derivatives, and return the
operator handle. `ε` is in the same units as the operator's argument (model
voltage units). `name` must be unique on `model`.
"""
function relu_operator(model, ε::Float64; name::Symbol)
    ε > 0 || throw(ArgumentError("smoothing ε must be > 0, got $ε"))
    f(x)   = ε * log1pexp(x / ε)
    df(x)  = logistic(x / ε)
    d2f(x) = (s = logistic(x / ε); s * (1 - s) / ε)
    return JuMP.add_nonlinear_operator(model, 1, f, df, d2f; name = name)
end

# DiffOpt's optimizer wrapper currently rejects MOI.UserDefinedFunction even
# when the wrapped nonlinear solver supports it. This callable emits only native
# MOI nonlinear operators, which DiffOpt can transform and differentiate.
struct BuiltinSoftplus
    eps::Float64
end
(op::BuiltinSoftplus)(x::Real) = op.eps * log1pexp(x / op.eps)
(op::BuiltinSoftplus)(x) = op.eps * log1p(exp(x / op.eps))

# Gurobi exposes `logistic` as a native nonlinear primitive. Construct the
# symbolic node explicitly: calling StatsFuns.logistic on a JuMP expression
# would either dispatch to a missing method or expand to an unsupported tree.
struct BuiltinSwish
    eps::Float64
end
(op::BuiltinSwish)(x::Real) = _swish_value(Float64(x), op.eps)
function (op::BuiltinSwish)(x)
    sigmoid = JuMP.GenericNonlinearExpr(
        :logistic, x / op.eps)
    return JuMP.GenericNonlinearExpr(:*, x, sigmoid)
end

"""
    spline_operator(model, ε; name) -> op

Register the quadratic-spline hinge as a JuMP nonlinear operator with analytic
first and second derivatives. For smoothing `ε` the transition half-width is
`Δ = 4·ln2·ε` (equal peak error with softplus):

    h(x) = 0 (x ≤ −Δ),  (x + Δ)²/(4Δ) (|x| < Δ),  x (x ≥ Δ)
    h′(x) = clamp((x + Δ)/(2Δ), 0, 1),  h″(x) = 1/(2Δ) on |x| < Δ, else 0.

The hinge is C¹; its second derivative jumps at ±Δ instead of the Dirac spike
of the exact kink.
"""
function spline_operator(model, ε::Float64; name::Symbol)
    ε > 0 || throw(ArgumentError("smoothing ε must be > 0, got $ε"))
    Δ = BMOPFTools._spline_halfwidth(ε, :quadratic_spline)
    f(x)   = x <= -Δ ? zero(x) : (x >= Δ ? x : (x + Δ)^2 / (4Δ))
    df(x)  = clamp((x + Δ) / (2Δ), zero(x), one(x))
    d2f(x) = abs(x) < Δ ? one(x) / (2Δ) : zero(x)
    return JuMP.add_nonlinear_operator(model, 1, f, df, d2f; name = name)
end

# Native-operator form of the quadratic-spline hinge for wrappers that reject
# user-defined operators (DiffOpt): nested `ifelse` over MOI comparison nodes.
struct BuiltinSpline
    eps::Float64
end
(op::BuiltinSpline)(x::Real) = BMOPFTools._smooth_relu(Float64(x), op.eps, :quadratic_spline)
function (op::BuiltinSpline)(x)
    Δ = BMOPFTools._spline_halfwidth(op.eps, :quadratic_spline)
    # Build the comparison and `ifelse` nodes explicitly: Base comparisons are
    # not defined on affine JuMP expressions.
    node(head, args...) = JuMP.GenericNonlinearExpr(head, args...)
    inner = node(:ifelse, node(:>=, x, Δ), x, node(:^, x + Δ, 2) / (4Δ))
    return node(:ifelse, node(:<=, x, -Δ), 0.0, inner)
end

"""
    cubic_spline_operator(model, ε; name) -> op

Register the cubic-spline hinge as a JuMP nonlinear operator with analytic
first and second derivatives. For smoothing `ε` the transition half-width is
`Δ = 6·ln2·ε` (equal peak error with softplus and the quadratic spline):

    h(x) = 0 (x ≤ −Δ),  (x + Δ)³/(6Δ²) (−Δ < x ≤ 0),
           x + (Δ − x)³/(6Δ²) (0 < x < Δ),  x (x ≥ Δ)
    h″(x) = max(0, Δ − |x|)/Δ².

The hinge is C²: its second derivative is a continuous triangle of height
`1/Δ`, and only the third derivative jumps (at −Δ, 0 and Δ). Each evaluation
is a branch and a few multiplications.
"""
function cubic_spline_operator(model, ε::Float64; name::Symbol)
    ε > 0 || throw(ArgumentError("smoothing ε must be > 0, got $ε"))
    Δ = BMOPFTools._spline_halfwidth(ε, :cubic_spline)
    f(x)   = BMOPFTools._cubic_hinge(x, Δ)
    df(x)  = BMOPFTools._cubic_hinge_d1(x, Δ)
    d2f(x) = BMOPFTools._cubic_hinge_d2(x, Δ)
    return JuMP.add_nonlinear_operator(model, 1, f, df, d2f; name = name)
end

# Native-operator form of the cubic-spline hinge for wrappers that reject
# user-defined operators (DiffOpt): nested `ifelse` over MOI comparison nodes.
struct BuiltinCubicSpline
    eps::Float64
end
(op::BuiltinCubicSpline)(x::Real) =
    BMOPFTools._smooth_relu(Float64(x), op.eps, :cubic_spline)
function (op::BuiltinCubicSpline)(x)
    Δ = BMOPFTools._spline_halfwidth(op.eps, :cubic_spline)
    node(head, args...) = JuMP.GenericNonlinearExpr(head, args...)
    c = 1 / (6Δ^2)
    left = node(:^, x + Δ, 3) * c
    right = x + node(:^, Δ - x, 3) * c
    inner = node(:ifelse, node(:<=, x, 0.0), left, right)
    upper = node(:ifelse, node(:>=, x, Δ), x, inner)
    return node(:ifelse, node(:<=, x, -Δ), 0.0, upper)
end

# The internal hinge modes, from the public (droop_encoding, softplus) pair.
const _HINGE_MODES = (:user_defined, :builtin, :swish, :spline, :spline_builtin,
                      :cubic, :cubic_builtin)

# The public spline encoding behind an internal hinge mode, or `nothing` for a
# mode without a transition band.
_spline_encoding(mode::Symbol) =
    mode in (:spline, :spline_builtin) ? :quadratic_spline :
    mode in (:cubic, :cubic_builtin) ? :cubic_spline : nothing

# The public encoding name reported for an internal hinge mode.
_public_hinge_mode(mode::Symbol) = something(_spline_encoding(mode), mode)

"""
    _resolve_droop_encoding(softplus, droop_encoding) -> (hinge_mode, encoding)

`droop_encoding` selects the surrogate (`:softplus`, `:swish`,
`:quadratic_spline`, `:cubic_spline`); `softplus` selects how a registered
surrogate is emitted (`:user_defined` operator or `:builtin` native
expression). `softplus = :swish`
is accepted as the legacy spelling of `droop_encoding = :swish`.
"""
function _resolve_droop_encoding(softplus::Symbol, droop_encoding::Symbol)
    softplus in (:user_defined, :builtin, :swish) || throw(ArgumentError(
        "softplus must be :user_defined, :builtin, or :swish, got :$softplus"))
    droop_encoding in (:softplus, :swish, :quadratic_spline, :cubic_spline,
                       :convex_hull) ||
        throw(ArgumentError(
            "droop_encoding must be :softplus, :swish, :quadratic_spline, " *
            ":cubic_spline or :convex_hull, got :$droop_encoding"))
    if softplus === :swish
        droop_encoding in (:softplus, :swish) || throw(ArgumentError(
            "softplus=:swish is the legacy spelling of droop_encoding=:swish " *
            "and cannot be combined with droop_encoding=:$droop_encoding"))
        return (:swish, :swish)
    end
    droop_encoding === :swish && return (:swish, :swish)
    droop_encoding === :convex_hull && return (:hull, :convex_hull)
    droop_encoding === :quadratic_spline &&
        return (softplus === :builtin ? :spline_builtin : :spline, :quadratic_spline)
    droop_encoding === :cubic_spline &&
        return (softplus === :builtin ? :cubic_builtin : :cubic, :cubic_spline)
    return (softplus, :softplus)
end

# A spline encoding is exact outside its bands only when neighboring bands
# do not overlap; refuse a curve whose hinges are closer than 2Δ. A live
# (parameterized) knot is checked at its current parameter value; the live
# ordering rows (`_enforce_curve_order!`) keep later updates at 2Δ spacing.
_current_value(x::Real) = Float64(x)
_current_value(x) = JuMP.value(
    v -> JuMP.is_parameter(v) ? JuMP.parameter_value(v) : NaN, 1.0 * x)

function _check_hinge_width(mode::Symbol, triples, ε::Float64)
    encoding = _spline_encoding(mode)
    encoding === nothing && return nothing
    knots = [_current_value(x) for (_, x) in triples]
    all(isfinite, knots) || return nothing
    BMOPFTools._check_spline_width([(0.0, x) for x in knots], ε, encoding)
    return nothing
end

"""
    relu_operator_for!(cache, model, ε) -> op

Return a smooth-ReLU operator for smoothing `ε`, registering it on `model` the
first time a given `ε` is requested and caching it in `cache`
(`Dict{Float64,Any}`). Lets IBRs at different voltage bases share operators
while keeping each registration unique.
"""
function relu_operator_for!(cache::Dict{Float64,Any}, model, ε::Float64;
                            mode::Symbol=:user_defined)
    mode === :hull && throw(ArgumentError(
        "droop_encoding=:convex_hull relaxes IBR Volt-var/Volt-watt and DC " *
        "converter droop curves by linear rows; a custom " *
        "opf_piecewise_linear_expression has no hull encoding: use " *
        ":softplus, :quadratic_spline or :cubic_spline"))
    mode in _HINGE_MODES || throw(ArgumentError(
        "hinge mode must be one of $(join(repr.(_HINGE_MODES), ", ")), got :$mode"))
    haskey(cache, ε) && return cache[ε]
    op = if mode == :builtin
        BuiltinSoftplus(ε)
    elseif mode == :swish
        BuiltinSwish(ε)
    elseif mode == :spline_builtin
        BuiltinSpline(ε)
    elseif mode == :spline
        spline_operator(model, ε; name=Symbol("op_splineε_$(length(cache) + 1)"))
    elseif mode == :cubic_builtin
        BuiltinCubicSpline(ε)
    elseif mode == :cubic
        cubic_spline_operator(model, ε;
            name=Symbol("op_cubicε_$(length(cache) + 1)"))
    else
        try
            relu_operator(model, ε;
                name=Symbol("op_reluε_$(length(cache) + 1)"))
        catch err
            if err isa JuMP.MOI.SetAttributeNotAllowed{
                    JuMP.MOI.UserDefinedFunction}
                throw(ArgumentError(
                    "the model backend rejects user-defined nonlinear " *
                    "operators required by softplus=:user_defined; pass " *
                    "softplus=:builtin explicitly (required by current " *
                    "DiffOpt nonlinear wrappers)"))
            end
            rethrow()
        end
    end
    cache[ε] = op
    return op
end

"""
    curve_expr(op, U, baseline, triples)

Build the JuMP expression `baseline + Σ a·op(U − x̄)` for a ReLU-sum curve, where
`op` is a registered smooth-ReLU operator and `U` is a voltage-magnitude
expression. Returns `baseline` unchanged when `triples` is empty.
"""
function curve_expr(op, U, baseline, triples)
    acc = baseline
    isempty(triples) && return acc
    expr = acc + sum(a * op(U - x̄) for (a, x̄) in triples)
    return expr
end

"""
    umag_var(model, dvr, dvi; on_variable=nothing, on_definition=nothing,
             on_lower_bound=nothing) -> VariableRef

Voltage magnitude √(dvr² + dvi²) as an auxiliary variable `u ≥ 0` pinned by the
smooth equality `u² == dvr² + dvi²` — an *implicit* square root.

We never write `sqrt(dvr² + dvi²)` directly in a constraint: its gradient
`·/√(·)` is unbounded at the origin, and a monitored voltage *difference* is not
bounded away from zero (the formulation does not force voltage bounds on every
node), so the singular corner is reachable and would poison Ipopt's Jacobian.
The `u²`-equality has a bounded Jacobian everywhere. This mirrors the load
model's `W`/`s` implicit-magnitude variables.
"""
function umag_var(model, dvr, dvi;
                  on_variable::Union{Nothing,Function}=nothing,
                  on_definition::Union{Nothing,Function}=nothing,
                  on_lower_bound::Union{Nothing,Function}=nothing)
    u = @variable(model, lower_bound = 0.0, base_name = "umag")
    definition = @constraint(model, u^2 == dvr^2 + dvi^2)
    # Seed the start from the voltage warm-start, so Ipopt does not begin at the
    # degenerate u = 0 point (where the u²-equality has a zero gradient in u and
    # the solver can stall on a spurious stationary point). Unset starts (e.g. a
    # grounded terminal fixed to 0) read as 0.
    sv(v) = something(JuMP.start_value(v), 0.0)
    mag0 = sqrt(JuMP.value(sv, dvr)^2 + JuMP.value(sv, dvi)^2)
    JuMP.set_start_value(u, max(mag0, 1e-6))
    !isnothing(on_variable) && on_variable(u)
    !isnothing(on_definition) && on_definition(definition)
    !isnothing(on_lower_bound) && on_lower_bound(JuMP.LowerBoundRef(u))
    return u
end
