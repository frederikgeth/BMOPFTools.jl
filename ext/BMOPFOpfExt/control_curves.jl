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
                      :cubic, :cubic_builtin, :complementarity)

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
`:quadratic_spline`, `:cubic_spline`), the hull relaxation (`:convex_hull`) or
the exact law (`:complementarity`); `softplus` selects how a registered
surrogate is emitted (`:user_defined` operator or `:builtin` native
expression). `softplus = :swish` is accepted as the legacy spelling of
`droop_encoding = :swish`.
"""
function _resolve_droop_encoding(softplus::Symbol, droop_encoding::Symbol)
    softplus in (:user_defined, :builtin, :swish) || throw(ArgumentError(
        "softplus must be :user_defined, :builtin, or :swish, got :$softplus"))
    droop_encoding in (:softplus, :swish, :quadratic_spline, :cubic_spline,
                       :convex_hull, :complementarity) ||
        throw(ArgumentError(
            "droop_encoding must be :softplus, :swish, :quadratic_spline, " *
            ":cubic_spline, :convex_hull or :complementarity, got :$droop_encoding"))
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

# `droop_encoding = :swish` emits the native `logistic` operator. A backend that
# lists its supported nonlinear operators and leaves `:logistic` out (Ipopt,
# POUNCE, MadNLP: MOI's own nonlinear parser has none) would fail later with a
# raw parser error; refuse at build instead. A model with no optimizer, or a
# backend that does not list its operators, cannot tell and is let through.
function _check_native_logistic(model)
    ops = try
        MOI.get(model, MOI.ListOfSupportedNonlinearOperators())
    catch err
        err isa InterruptException && rethrow()
        nothing
    end
    ops isa AbstractVector || return nothing
    :logistic in ops && return nothing
    solver = try JuMP.solver_name(model) catch; "this solver" end
    throw(ArgumentError(
        "droop_encoding=:swish emits the native `logistic` operator, which " *
        "$solver does not support (it is not in the solver's " *
        "MOI.ListOfSupportedNonlinearOperators). Use droop_encoding=:softplus " *
        "or :quadratic_spline, or a solver with a native `logistic`, such as Gurobi"))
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
    op = if mode == :complementarity
        # One exact-hinge emitter serves every smoothing width: ε is unused.
        exact = filter(x -> x isa ComplementarityHinge, collect(values(cache)))
        isempty(exact) ? ComplementarityHinge(model) : only(unique(exact))
    elseif mode == :builtin
        BuiltinSoftplus(ε)
    elseif mode == :swish
        _check_native_logistic(model)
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
function curve_expr(op, U, baseline, triples; cap::Bool=false, register=nothing)
    acc = baseline
    isempty(triples) && return acc
    op isa ComplementarityHinge &&
        return acc + sum(a * exact_hinge!(op, U, x̄;
                                          epigraph=cap && a isa Real && a < 0,
                                          register=register === nothing ? nothing :
                                              (t, c, epi) -> register(k, t, c, epi))
                         for (k, (a, x̄)) in enumerate(triples))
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

The backend must accept `VectorAffineFunction`-in-`Complements`: natively
(POUNCE), or through the bridges a registered provider adds when the solver
accepts a reformulated pair natively (CCOpt, with MathOptComplements loaded).
Ipopt and MadNLP do not. This is checked when the first hinge is emitted, and
an unsupported backend is refused with an `ArgumentError`.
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
    # A solver that accepts only a reformulated pair (CCOpt: two variables in
    # `ComplementsWithSetType{Nonnegatives}`) gets the bridges that produce it,
    # from a registered provider. No provider bridges to a smoothed or SOS1
    # form, so a solver without native pairs is still refused.
    if !_supports_complementarity(op.model)
        for provider in BMOPFTools._COMPLEMENTARITY_BRIDGE_PROVIDERS
            provider(op.model) && break
        end
    end
    _supports_complementarity(op.model) || throw(ArgumentError(
        "droop_encoding=:complementarity needs a solver that accepts " *
        "complementarity pairs natively (POUNCE does; CCOpt does once " *
        "MathOptComplements is loaded; $(_backend_solver_name(op.model)) does " *
        "not). Use droop_encoding=:softplus or :quadratic_spline for a smooth " *
        "surrogate of the law, or :convex_hull for its relaxation"))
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
    exact_hinge!(op::ComplementarityHinge, U, x̄; epigraph=false, register=nothing) -> expression

Emit `max(0, U − x̄)` exactly and return it as an expression. With
`epigraph = true` the hinge is written as `t ≥ z`, `t ≥ 0` with no pair: exact
only where the law is a cap and the hinge's coefficient is negative (a concave
kink), because the cap then loosens as `t` shrinks and every optimal `t` can be
taken at `max(0, z)`. The caller decides that from static coefficients.
`register(t, cref, epigraph)`, when given, receives the hinge variable and its
pair (or epigraph row) so the caller can register them under model keys.
"""
function exact_hinge!(op::ComplementarityHinge, U, x̄; epigraph::Bool=false,
                      register=nothing)
    model = op.model
    knot = _current_value(x̄)
    s = isfinite(knot) ? max(1.0, abs(knot)) : 1.0
    z = (U - x̄) / s
    if epigraph
        op.n_epigraph += 1
        t = @variable(model, lower_bound = 0.0, base_name = "droop_hinge_epi")
        cref = @constraint(model, t >= z, base_name = "droop_hinge_epi")
    else
        _check_complementarity_backend!(op)
        op.n_pairs += 1
        t = @variable(model, lower_bound = 0.0, base_name = "droop_hinge")
        cref = @constraint(model, [t - z, t] in MOI.Complements(2),
                           base_name = "droop_hinge")
    end
    JuMP.set_start_value(t, max(0.0, _start_of(z)))
    register === nothing || register(t, cref, epigraph)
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

# ── Exact-encoding results: biactive pairs and the solver's certificate ─────

"""
Tolerance on both sides of a hinge pair, in its dimensionless knot scale, below
which the pair counts as biactive (the monitored voltage at the knot): 1e-6 is
0.24 mV at a 240 V knot. A strictly complementary pair has one side near zero
and the other O(|z|); POUNCE re-solves any pair whose smaller side exceeds
10·tol, so a pair counted here really sits on its knot.
"""
const _BIACTIVE_TOL = 1e-6

# Droop hinge pairs of a solved model whose two sides are both within
# `_BIACTIVE_TOL`: their multipliers are not unique. Returns constraint names.
function _biactive_hinge_pairs(model; tol::Float64=_BIACTIVE_TOL)
    out = String[]
    JuMP.has_values(model) || return out
    for c in JuMP.all_constraints(model, Vector{JuMP.AffExpr}, MOI.Complements)
        f = JuMP.constraint_object(c).func
        g = JuMP.value(f[1]); h = JuMP.value(f[2])
        max(g, h) <= tol && push!(out, JuMP.name(c))
    end
    return out
end

_n_hinge_pairs(model) =
    JuMP.num_constraints(model, Vector{JuMP.AffExpr}, MOI.Complements)

# Solvers that report a complementarity certificate, by exact `MOI.SolverName`:
# the name of the model attribute in the solver's package.
const _COMPLEMENTARITY_CERTIFICATE_ATTRIBUTES =
    Dict{String,Symbol}("POUNCE" => :ComplementarityStatistics)

const _CERTIFICATE_CLASSES = Dict(0 => "S", 1 => "W", 2 => "none",
                                  3 => "not_searched", -1 => "absent")

# The solver's certificate for the declared pairs, as a Dict, or `nothing` when
# the solver reports none (or no solve has completed).
function _complementarity_certificate(model)
    name = something(_get_or_nothing(() -> JuMP.solver_name(model)), "")
    sym = get(_COMPLEMENTARITY_CERTIFICATE_ATTRIBUTES, name, nothing)
    sym === nothing && return nothing
    mod = _solver_package_module(name)
    (mod === nothing || !isdefined(mod, sym)) && return nothing
    stats = _get_or_nothing(() -> MOI.get(model, getfield(mod, sym)()))
    stats === nothing && return nothing
    get_field(f, default=nothing) = hasproperty(stats, f) ? getproperty(stats, f) : default
    class = get_field(:certificate_class, -1)
    clean(x) = x isa AbstractString ? (isempty(x) ? nothing : String(x)) :
               x isa AbstractFloat ? (isfinite(x) ? Float64(x) : nothing) : x
    return Dict{String,Any}(
        "solver" => name,
        "certificate" => get(_CERTIFICATE_CLASSES, Int(class), "absent"),
        "accepted_by" => clean(get_field(:accepted_by, "")),
        "fallback" => clean(get_field(:fallback, "")),
        "n_pairs" => clean(get_field(:n_pairs)),
        "n_biactive" => clean(get_field(:n_biactive)),
        "n_neither" => clean(get_field(:n_neither)),
        "multipliers_unique" => clean(get_field(:multipliers_unique)) == 1,
        "max_abs_product" => clean(get_field(:max_abs_product)),
        "n_solves" => clean(get_field(:n_solves)),
        "total_iterations" => clean(get_field(:total_iterations)),
    )
end

# `result["complementarity"]` for a model with droop hinge pairs: the pair
# count, the biactive pairs judged from the returned point, and the solver's
# certificate (`nothing` when the solver gives none). Empty without pairs.
function _complementarity_result(model, has_values::Bool)
    n = _n_hinge_pairs(model)
    n == 0 && return Dict{String,Any}()
    biactive = has_values ? _biactive_hinge_pairs(model) : String[]
    return Dict{String,Any}(
        "n_pairs" => n,
        "biactive_tolerance" => _BIACTIVE_TOL,
        "n_biactive" => has_values ? length(biactive) : nothing,
        "biactive_pairs" => first(biactive, 50),
        "solver_certificate" => _complementarity_certificate(model),
    )
end

# Why multipliers of `model` are not usable as unique sensitivities, or
# `nothing`. Duals and marginal prices are refused at a biactive hinge pair.
function _nonunique_multiplier_reason(model)
    _n_hinge_pairs(model) == 0 && return nothing
    biactive = _biactive_hinge_pairs(model)
    isempty(biactive) && return nothing
    return "$(length(biactive)) droop complementarity pair(s) are biactive (a " *
           "monitored voltage at a curve knot), so the multipliers are not unique"
end
