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
    encoding in (:softplus, :swish, :quadratic_spline) || throw(ArgumentError(
        "encoding must be :softplus, :swish or :quadratic_spline, got :$encoding"))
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
    Δ = BMOPFTools._spline_halfwidth(ε)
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
    Δ = BMOPFTools._spline_halfwidth(op.eps)
    # Build the comparison and `ifelse` nodes explicitly: Base comparisons are
    # not defined on affine JuMP expressions.
    node(head, args...) = JuMP.GenericNonlinearExpr(head, args...)
    inner = node(:ifelse, node(:>=, x, Δ), x, node(:^, x + Δ, 2) / (4Δ))
    return node(:ifelse, node(:<=, x, -Δ), 0.0, inner)
end

# The internal hinge modes, from the public (droop_encoding, softplus) pair.
const _HINGE_MODES = (:user_defined, :builtin, :swish, :spline, :spline_builtin,
                      :complementarity)

"""
    _resolve_droop_encoding(softplus, droop_encoding) -> (hinge_mode, encoding)

`droop_encoding` selects the surrogate (`:softplus`, `:swish`,
`:quadratic_spline`), the hull relaxation (`:convex_hull`) or the exact law
(`:complementarity`); `softplus` selects how a registered surrogate is emitted
(`:user_defined` operator or `:builtin` native expression). `softplus = :swish`
is accepted as the legacy spelling of `droop_encoding = :swish`.
"""
function _resolve_droop_encoding(softplus::Symbol, droop_encoding::Symbol)
    softplus in (:user_defined, :builtin, :swish) || throw(ArgumentError(
        "softplus must be :user_defined, :builtin, or :swish, got :$softplus"))
    droop_encoding in (:softplus, :swish, :quadratic_spline, :convex_hull,
                       :complementarity) ||
        throw(ArgumentError(
            "droop_encoding must be :softplus, :swish, :quadratic_spline, " *
            ":convex_hull or :complementarity, got :$droop_encoding"))
    if softplus === :swish
        droop_encoding in (:softplus, :swish) || throw(ArgumentError(
            "softplus=:swish is the legacy spelling of droop_encoding=:swish " *
            "and cannot be combined with droop_encoding=:$droop_encoding"))
        return (:swish, :swish)
    end
    droop_encoding === :swish && return (:swish, :swish)
    droop_encoding === :convex_hull && return (:hull, :convex_hull)
    droop_encoding === :complementarity && return (:complementarity, :complementarity)
    droop_encoding === :quadratic_spline &&
        return (softplus === :builtin ? :spline_builtin : :spline, :quadratic_spline)
    return (softplus, :softplus)
end

# The quadratic spline is exact outside its bands only when neighboring bands
# do not overlap; refuse a curve whose hinges are closer than 2Δ. A live
# (parameterized) knot is checked at its current parameter value; the live
# ordering rows (`_enforce_curve_order!`) keep later updates at 2Δ spacing.
_current_value(x::Real) = Float64(x)
_current_value(x) = JuMP.value(
    v -> JuMP.is_parameter(v) ? JuMP.parameter_value(v) : NaN, 1.0 * x)

function _check_hinge_width(mode::Symbol, triples, ε::Float64)
    mode in (:spline, :spline_builtin) || return nothing
    knots = [_current_value(x) for (_, x) in triples]
    all(isfinite, knots) || return nothing
    BMOPFTools._check_spline_width([(0.0, x) for x in knots], ε)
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
        ":softplus or :quadratic_spline"))
    mode in _HINGE_MODES || throw(ArgumentError(
        "hinge mode must be one of $(join(repr.(_HINGE_MODES), ", ")), got :$mode"))
    haskey(cache, ε) && return cache[ε]
    op = if mode == :complementarity
        # One exact-hinge emitter serves every smoothing width: ε is unused.
        exact = filter(x -> x isa ComplementarityHinge, collect(values(cache)))
        isempty(exact) ? ComplementarityHinge(model) : only(unique(exact))
    elseif mode == :builtin
        BuiltinSoftplus(ε)
    elseif mode == :swish
        BuiltinSwish(ε)
    elseif mode == :spline_builtin
        BuiltinSpline(ε)
    elseif mode == :spline
        spline_operator(model, ε; name=Symbol("op_splineε_$(length(cache) + 1)"))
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
function curve_expr(op, U, baseline, triples; cap::Bool=false)
    acc = baseline
    isempty(triples) && return acc
    op isa ComplementarityHinge &&
        return acc + sum(a * exact_hinge!(op, U, x̄; epigraph=cap && a isa Real && a < 0)
                         for (a, x̄) in triples)
    expr = acc + sum(a * op(U - x̄) for (a, x̄) in triples)
    return expr
end

"""
    ComplementarityHinge(model)

Exact-hinge emitter for `droop_encoding = :complementarity`. Each hinge
`max(0, U − x̄)` becomes a variable `t ≥ 0` with the complementarity pair
`[t − z, t] ∈ MOI.Complements(2)`, i.e. `t − z ≥ 0`, `t ≥ 0`,
`t·(t − z) = 0`, so `t = max(0, z)` exactly, with `z = (U − x̄)/s`. The scale
`s = max(1, |x̄|)`, fixed at build time from the knot's current value, makes
the pair dimensionless, so a solver's absolute complementarity tolerance means
the same in SI and per-unit models. The hinge term is `s·t`.

The backend must support `VectorAffineFunction`-in-`Complements` natively
(POUNCE does; Ipopt and MadNLP do not). This is checked when the first hinge is
emitted, and an unsupported backend is refused with an `ArgumentError`.
"""
mutable struct ComplementarityHinge
    model::Any
    checked::Bool
    n_pairs::Int
    n_epigraph::Int
end
ComplementarityHinge(model) = ComplementarityHinge(model, false, 0, 0)

# The distinct exact-hinge emitters in a context's operator cache.
_exact_hinge_emitters(ctx) =
    unique(op -> objectid(op), [op for op in values(ctx.relu_ops) if op isa ComplementarityHinge])

# Whether the attached backend accepts complementarity pairs. A model with no
# optimizer attached yet cannot tell; JuMP refuses the pair at `optimize!`.
function _supports_complementarity(model)
    backend = JuMP.backend(model)
    if backend isa MOI.Utilities.CachingOptimizer
        backend.optimizer === nothing && return true
        backend = backend.optimizer
    end
    return MOI.supports_constraint(backend, MOI.VectorAffineFunction{Float64},
                                   MOI.Complements)
end

function _check_complementarity_backend!(op::ComplementarityHinge)
    op.checked && return nothing
    _supports_complementarity(op.model) || throw(ArgumentError(
        "droop_encoding=:complementarity needs a solver that accepts " *
        "MOI.Complements constraints natively (POUNCE does; " *
        "$(_backend_solver_name(op.model)) does not). Use droop_encoding=" *
        ":softplus or :quadratic_spline for a smooth surrogate of the law, or " *
        ":convex_hull for its relaxation"))
    op.checked = true
    return nothing
end

_backend_solver_name(model) =
    something(_get_or_nothing(() -> JuMP.solver_name(model)), "this solver")
_get_or_nothing(f) = try f() catch; nothing end

# Start value of an affine expression from the variables' starts (parameters at
# their current value, unset starts at zero).
function _start_of(expr)
    sv(v) = JuMP.is_parameter(v) ? JuMP.parameter_value(v) :
            something(JuMP.start_value(v), 0.0)
    return Float64(JuMP.value(sv, 1.0 * expr))
end

"""
    exact_hinge!(op::ComplementarityHinge, U, x̄; epigraph=false) -> expression

Emit `max(0, U − x̄)` exactly and return it as an expression. With
`epigraph = true` the hinge is written as `t ≥ z`, `t ≥ 0` with no pair: exact
only where the law is a cap and the hinge's coefficient is negative (a concave
kink), because the cap then loosens as `t` shrinks and every optimal `t` can be
taken at `max(0, z)`. The caller decides that from static coefficients.
"""
function exact_hinge!(op::ComplementarityHinge, U, x̄; epigraph::Bool=false)
    model = op.model
    knot = _current_value(x̄)
    s = isfinite(knot) ? max(1.0, abs(knot)) : 1.0
    z = (U - x̄) / s
    if epigraph
        op.n_epigraph += 1
        t = @variable(model, lower_bound = 0.0, base_name = "droop_hinge_epi")
        @constraint(model, t >= z, base_name = "droop_hinge_epi")
    else
        _check_complementarity_backend!(op)
        op.n_pairs += 1
        t = @variable(model, lower_bound = 0.0, base_name = "droop_hinge")
        @constraint(model, [t - z, t] in MOI.Complements(2),
                    base_name = "droop_hinge")
    end
    JuMP.set_start_value(t, max(0.0, _start_of(z)))
    return s * t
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
