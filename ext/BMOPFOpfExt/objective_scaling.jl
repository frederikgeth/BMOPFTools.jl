# Objective scaling: a MathOptInterface layer between JuMP and the solver.
#
# An NLP solver's convergence tolerances are absolute. An objective whose
# gradient is close to them cannot be told apart from zero: the solver either
# stalls at its iteration limit or stops at a feasible point that is not
# optimal, and reports success. A cost of 4e-4 currency/kWh gives a gradient of
# about 1e-6 per ampere in SI working units, the size of Ipopt's tolerances.
#
# The layer below divides the objective by a positive scale `s` before the
# solver sees it, and multiplies every objective-denominated result by `s` on
# the way back: the objective value, the dual objective value, the objective
# bound, and every constraint dual. Dual starts are divided by `s` on the way
# in. A positive rescale changes neither the minimizer nor the sign of any
# multiplier, so every reader above the layer (JuMP's `objective_value`,
# `dual`, the result extraction, the marginal prices, the physical duals, the
# profiler and the global bound) sees the values of the unscaled problem. The
# JuMP model itself keeps the unscaled objective.
#
# With `mode = :auto`, `s` is the largest entry of the objective's gradient at
# the variables' start values, computed when `optimize!` is called, when that
# entry is below 1: the solver then sees a largest start gradient of 1. A
# larger objective is left as written. Dividing it would shrink the
# multipliers, and Ipopt's absolute complementarity tolerance would stop the
# solve earlier: on the per-unit units-tutorial feeder (start gradient 250)
# that moved the voltages 6.9 mV from the SI solve instead of 0.14 mV. Ipopt
# scales a gradient above 100 down itself. The scale is computed for affine
# and quadratic objectives; a nonlinear objective, a zero gradient or a
# feasibility sense keep `s = 1` and record why. A positive number fixes `s`.

"""
    _ObjectiveScalingOptimizer(inner; mode=:auto)

MOI layer that divides the objective by a scale before `inner` solves it and
multiplies objective values, bounds and duals by the same scale on return. See
the header of `objective_scaling.jl`.
"""
mutable struct _ObjectiveScalingOptimizer{O<:MOI.ModelLike} <: MOI.AbstractOptimizer
    inner::O
    mode::Union{Symbol,Float64}
    objective::Union{Nothing,MOI.AbstractScalarFunction}
    primal_start::Dict{MOI.VariableIndex,Float64}
    dual_start::Dict{MOI.ConstraintIndex,Any}
    nlp_dual_start::Any
    scale::Float64
    gradient_max::Union{Nothing,Float64}
    reason::Union{Nothing,String}
end

function _ObjectiveScalingOptimizer(inner::MOI.ModelLike; mode=:auto)
    _check_objective_scale_mode(mode)
    m = mode isa Symbol ? mode : Float64(mode)
    return _ObjectiveScalingOptimizer{typeof(inner)}(
        inner, m, nothing, Dict{MOI.VariableIndex,Float64}(),
        Dict{MOI.ConstraintIndex,Any}(), nothing, 1.0, nothing, nothing)
end

function _check_objective_scale_mode(mode)
    mode === :auto || mode === :off ||
        (mode isa Real && isfinite(mode) && mode > 0) ||
        throw(ArgumentError(
            "objective_scale must be :auto, :off or a positive finite number, " *
            "got $(repr(mode))"))
    return nothing
end

"""
    _ObjectiveScaling()

Model attribute read after `optimize!`: an `_ObjectiveScalingRecord` with the
`scale` the objective was divided by, the `mode` (`"auto"` or `"fixed"`), the
largest gradient entry at the start (`gradient_max`, unscaled; `nothing` when
not computed) and the `reason` the scale stayed 1 (`nothing` otherwise).
"""
struct _ObjectiveScaling <: MOI.AbstractModelAttribute end
MOI.is_set_by_optimize(::_ObjectiveScaling) = true

struct _ObjectiveScalingRecord
    scale::Float64
    mode::String
    gradient_max::Union{Nothing,Float64}
    reason::Union{Nothing,String}
end
# JuMP's cache maps the indices inside a result value; the record holds none.
MOI.Utilities.map_indices(::F, r::_ObjectiveScalingRecord) where {F<:Function} = r
MOI.Utilities.map_indices(::AbstractDict{T,T}, r::_ObjectiveScalingRecord) where {
    T<:Union{MOI.VariableIndex,MOI.ConstraintIndex}} = r

# Wrap `optimizer` (anything `JuMP.Model` accepts) in the layer. `:off`, and
# `nothing` (no optimizer), return it unchanged.
function _with_objective_scaling(optimizer, mode)
    _check_objective_scale_mode(mode)
    (mode === :off || optimizer === nothing) && return optimizer
    return () -> begin
        inner = MOI.instantiate(optimizer)
        # The layer copies incrementally; a solver that cannot take that is
        # passed through unscaled rather than refused.
        MOI.supports_incremental_interface(inner) ?
            _ObjectiveScalingOptimizer(inner; mode=mode) : inner
    end
end

BMOPFTools.with_objective_scaling(optimizer; objective_scale=:auto) =
    _with_objective_scaling(optimizer, objective_scale)

# `JuMP.unsafe_backend` reaches the solver itself, as it does without the
# layer. What a caller does with it bypasses the scaling.
JuMP.unsafe_backend(o::_ObjectiveScalingOptimizer) = JuMP.unsafe_backend(o.inner)

# Scaling record of a solved model, or `nothing` when it has no layer.
function _objective_scaling_record(model::JuMP.Model)
    try
        return MOI.get(JuMP.backend(model), _ObjectiveScaling())
    catch err
        _rethrow_fatal(err)
        return nothing
    end
end

# ── Scale computation ────────────────────────────────────────────────────────

_start(o::_ObjectiveScalingOptimizer, v::MOI.VariableIndex) = get(o.primal_start, v, 0.0)

# Each gradient entry is a sum of term contributions. An entry smaller than
# `_GRADIENT_CANCELLATION_RTOL` times the sum of the contributions' magnitudes
# is round-off from terms that cancel, not a measure of the objective's size,
# and is counted as zero: at a flat start the loss objective's gradient is
# 4e-16 from contributions of order 1, and dividing by it handed the solver an
# objective 2e15 times larger, which Ipopt then failed to converge on.
const _GRADIENT_CANCELLATION_RTOL = sqrt(eps(Float64))

_objective_gradient(o, f::MOI.VariableIndex) = Dict(f => 1.0)

function _add_contribution!(g, m, v, c)
    g[v] = get(g, v, 0.0) + c
    m[v] = get(m, v, 0.0) + abs(c)
    return
end

function _drop_cancelled!(g, m)
    for (v, gv) in g
        abs(gv) <= _GRADIENT_CANCELLATION_RTOL * m[v] && (g[v] = 0.0)
    end
    return g
end

function _objective_gradient(o, f::MOI.ScalarAffineFunction)
    g = Dict{MOI.VariableIndex,Float64}()
    m = Dict{MOI.VariableIndex,Float64}()
    for t in f.terms
        _add_contribution!(g, m, t.variable, t.coefficient)
    end
    return _drop_cancelled!(g, m)
end

# MOI stores a diagonal term as ½·c·x², an off-diagonal one as c·x·y.
function _objective_gradient(o, f::MOI.ScalarQuadraticFunction)
    g = Dict{MOI.VariableIndex,Float64}()
    m = Dict{MOI.VariableIndex,Float64}()
    for t in f.affine_terms
        _add_contribution!(g, m, t.variable, t.coefficient)
    end
    for t in f.quadratic_terms
        a, b = t.variable_1, t.variable_2
        if a == b
            _add_contribution!(g, m, a, t.coefficient * _start(o, a))
        else
            _add_contribution!(g, m, a, t.coefficient * _start(o, b))
            _add_contribution!(g, m, b, t.coefficient * _start(o, a))
        end
    end
    return _drop_cancelled!(g, m)
end

_objective_gradient(o, f) = nothing

function _choose_objective_scale!(o::_ObjectiveScalingOptimizer)
    o.gradient_max = nothing
    o.reason = nothing
    f = o.objective
    sense = MOI.get(o.inner, MOI.ObjectiveSense())
    if f === nothing || sense == MOI.FEASIBILITY_SENSE
        o.scale = 1.0
        o.reason = "no_objective"
        return o.scale
    end
    g = _objective_gradient(o, f)
    if g !== nothing
        gmax = isempty(g) ? 0.0 : maximum(abs, values(g))
        o.gradient_max = isfinite(gmax) ? gmax : nothing
    end
    if o.mode isa Float64
        o.scale = o.mode
    elseif g === nothing
        o.scale = 1.0
        o.reason = "nonlinear_objective"
    elseif o.gradient_max === nothing || o.gradient_max == 0.0
        o.scale = 1.0
        o.reason = "zero_gradient"
    elseif o.gradient_max >= 1.0
        # Scaling down would shrink the multipliers, and the solver's absolute
        # complementarity tolerance would then stop it earlier (see header).
        o.scale = 1.0
        o.reason = "gradient_at_least_one"
    else
        o.scale = o.gradient_max
    end
    return o.scale
end

_scaled_objective(f::MOI.VariableIndex, s) = (1 / s) * MOI.ScalarAffineFunction{Float64}(f)
_scaled_objective(f::Union{MOI.ScalarAffineFunction,MOI.ScalarQuadraticFunction}, s) =
    MOI.Utilities.operate(*, Float64, 1 / s, f)
_scaled_objective(f::MOI.ScalarNonlinearFunction, s) =
    MOI.ScalarNonlinearFunction(:*, Any[1 / s, f])
_scaled_objective(f, s) = s == 1.0 ? f : throw(ArgumentError(
    "objective_scale cannot scale an objective of type $(typeof(f))"))

_scaled_dual_start(::Nothing, s) = nothing
_scaled_dual_start(v, s) = v ./ s

# ── Optimization ─────────────────────────────────────────────────────────────

function MOI.optimize!(o::_ObjectiveScalingOptimizer)
    s = _choose_objective_scale!(o)
    if o.objective !== nothing
        f = s == 1.0 ? o.objective : _scaled_objective(o.objective, s)
        MOI.set(o.inner, MOI.ObjectiveFunction{typeof(f)}(), f)
    end
    for (ci, v) in o.dual_start
        MOI.set(o.inner, MOI.ConstraintDualStart(), ci, _scaled_dual_start(v, s))
    end
    o.nlp_dual_start === nothing ||
        MOI.set(o.inner, MOI.NLPBlockDualStart(), _scaled_dual_start(o.nlp_dual_start, s))
    MOI.optimize!(o.inner)
    return nothing
end

MOI.get(o::_ObjectiveScalingOptimizer, ::_ObjectiveScaling) = _ObjectiveScalingRecord(
    o.scale, o.mode isa Float64 ? "fixed" : "auto", o.gradient_max, o.reason)

# ── Objective-denominated results ────────────────────────────────────────────

const _OBJECTIVE_VALUED = Union{MOI.ObjectiveValue,MOI.DualObjectiveValue,MOI.ObjectiveBound}

MOI.get(o::_ObjectiveScalingOptimizer, attr::_OBJECTIVE_VALUED) = o.scale * MOI.get(o.inner, attr)
MOI.get(o::_ObjectiveScalingOptimizer, attr::MOI.ConstraintDual, ci::MOI.ConstraintIndex) =
    o.scale .* MOI.get(o.inner, attr, ci)
MOI.get(o::_ObjectiveScalingOptimizer, attr::MOI.ConstraintDual,
        ci::Vector{<:MOI.ConstraintIndex}) = [o.scale .* d for d in MOI.get(o.inner, attr, ci)]
MOI.get(o::_ObjectiveScalingOptimizer, attr::MOI.NLPBlockDual) = o.scale .* MOI.get(o.inner, attr)

# ── Objective and starts held unscaled ───────────────────────────────────────

function MOI.set(o::_ObjectiveScalingOptimizer, attr::MOI.ObjectiveFunction, f)
    MOI.set(o.inner, attr, f)
    o.objective = f isa MOI.VariableIndex ? f : copy(f)
    return nothing
end

function MOI.modify(o::_ObjectiveScalingOptimizer, attr::MOI.ObjectiveFunction,
                    change::MOI.AbstractFunctionModification)
    o.objective === nothing && return MOI.modify(o.inner, attr, change)
    o.objective = MOI.Utilities.modify_function(o.objective, change)
    MOI.set(o.inner, MOI.ObjectiveFunction{typeof(o.objective)}(), o.objective)
    return nothing
end

MOI.get(o::_ObjectiveScalingOptimizer, ::MOI.ObjectiveFunction{F}) where {F} =
    convert(F, o.objective)
MOI.get(o::_ObjectiveScalingOptimizer, attr::MOI.ObjectiveFunctionType) =
    o.objective === nothing ? MOI.get(o.inner, attr) : typeof(o.objective)

function MOI.set(o::_ObjectiveScalingOptimizer, attr::MOI.VariablePrimalStart,
                 vi::MOI.VariableIndex, v)
    v === nothing ? delete!(o.primal_start, vi) : (o.primal_start[vi] = Float64(v))
    MOI.set(o.inner, attr, vi, v)
    return nothing
end

function MOI.set(o::_ObjectiveScalingOptimizer, attr::MOI.ConstraintDualStart,
                 ci::MOI.ConstraintIndex, v)
    v === nothing ? delete!(o.dual_start, ci) : (o.dual_start[ci] = v isa Number ? v : copy(v))
    MOI.set(o.inner, attr, ci, v === nothing ? nothing : _scaled_dual_start(v, o.scale))
    return nothing
end
MOI.get(o::_ObjectiveScalingOptimizer, ::MOI.ConstraintDualStart, ci::MOI.ConstraintIndex) =
    get(o.dual_start, ci, nothing)

function MOI.set(o::_ObjectiveScalingOptimizer, attr::MOI.NLPBlockDualStart, v)
    o.nlp_dual_start = v === nothing ? nothing : copy(v)
    MOI.set(o.inner, attr, v === nothing ? nothing : _scaled_dual_start(v, o.scale))
    return nothing
end
MOI.get(o::_ObjectiveScalingOptimizer, ::MOI.NLPBlockDualStart) = o.nlp_dual_start

# ── Everything else passes through ───────────────────────────────────────────

function MOI.empty!(o::_ObjectiveScalingOptimizer)
    MOI.empty!(o.inner)
    o.objective = nothing
    empty!(o.primal_start); empty!(o.dual_start)
    o.nlp_dual_start = nothing
    o.scale = 1.0; o.gradient_max = nothing; o.reason = nothing
    return nothing
end
MOI.is_empty(o::_ObjectiveScalingOptimizer) = MOI.is_empty(o.inner) && o.objective === nothing
MOI.supports_incremental_interface(::_ObjectiveScalingOptimizer) = true
MOI.copy_to(dest::_ObjectiveScalingOptimizer, src::MOI.ModelLike) =
    MOI.Utilities.default_copy_to(dest, src)

MOI.supports(o::_ObjectiveScalingOptimizer, attr::MOI.AbstractOptimizerAttribute) =
    MOI.supports(o.inner, attr)
MOI.supports(o::_ObjectiveScalingOptimizer, attr::MOI.AbstractModelAttribute) =
    MOI.supports(o.inner, attr)
MOI.supports(o::_ObjectiveScalingOptimizer, attr::MOI.AbstractVariableAttribute,
             T::Type{MOI.VariableIndex}) = MOI.supports(o.inner, attr, T)
MOI.supports(o::_ObjectiveScalingOptimizer, attr::MOI.AbstractConstraintAttribute,
             T::Type{<:MOI.ConstraintIndex}) = MOI.supports(o.inner, attr, T)
MOI.supports_constraint(o::_ObjectiveScalingOptimizer, F::Type{<:MOI.AbstractFunction},
                        S::Type{<:MOI.AbstractSet}) = MOI.supports_constraint(o.inner, F, S)
MOI.supports_add_constrained_variable(o::_ObjectiveScalingOptimizer,
                                      S::Type{<:MOI.AbstractScalarSet}) =
    MOI.supports_add_constrained_variable(o.inner, S)
MOI.supports_add_constrained_variables(o::_ObjectiveScalingOptimizer,
                                       S::Type{<:MOI.AbstractVectorSet}) =
    MOI.supports_add_constrained_variables(o.inner, S)
MOI.supports_add_constrained_variables(o::_ObjectiveScalingOptimizer, S::Type{MOI.Reals}) =
    MOI.supports_add_constrained_variables(o.inner, S)

MOI.add_variable(o::_ObjectiveScalingOptimizer) = MOI.add_variable(o.inner)
MOI.add_variables(o::_ObjectiveScalingOptimizer, n::Int) = MOI.add_variables(o.inner, n)
MOI.add_constrained_variable(o::_ObjectiveScalingOptimizer, set::MOI.AbstractScalarSet) =
    MOI.add_constrained_variable(o.inner, set)
MOI.add_constrained_variables(o::_ObjectiveScalingOptimizer, set::MOI.AbstractVectorSet) =
    MOI.add_constrained_variables(o.inner, set)
MOI.add_constraint(o::_ObjectiveScalingOptimizer, f::MOI.AbstractFunction, s::MOI.AbstractSet) =
    MOI.add_constraint(o.inner, f, s)
MOI.add_constraints(o::_ObjectiveScalingOptimizer, f::Vector{<:MOI.AbstractFunction},
                    s::Vector{<:MOI.AbstractSet}) = MOI.add_constraints(o.inner, f, s)

MOI.is_valid(o::_ObjectiveScalingOptimizer, i::MOI.Index) = MOI.is_valid(o.inner, i)
MOI.delete(o::_ObjectiveScalingOptimizer, i::MOI.Index) = MOI.delete(o.inner, i)
MOI.delete(o::_ObjectiveScalingOptimizer, i::Vector{<:MOI.Index}) = MOI.delete(o.inner, i)
MOI.modify(o::_ObjectiveScalingOptimizer, ci::MOI.ConstraintIndex,
           change::MOI.AbstractFunctionModification) = MOI.modify(o.inner, ci, change)

MOI.get(o::_ObjectiveScalingOptimizer, attr::MOI.AbstractOptimizerAttribute) = MOI.get(o.inner, attr)
MOI.get(o::_ObjectiveScalingOptimizer, attr::MOI.AbstractModelAttribute) = MOI.get(o.inner, attr)
MOI.get(o::_ObjectiveScalingOptimizer, attr::MOI.AbstractVariableAttribute,
        vi::MOI.VariableIndex) = MOI.get(o.inner, attr, vi)
MOI.get(o::_ObjectiveScalingOptimizer, attr::MOI.AbstractVariableAttribute,
        vi::Vector{MOI.VariableIndex}) = MOI.get(o.inner, attr, vi)
MOI.get(o::_ObjectiveScalingOptimizer, attr::MOI.AbstractConstraintAttribute,
        ci::MOI.ConstraintIndex) = MOI.get(o.inner, attr, ci)
MOI.get(o::_ObjectiveScalingOptimizer, T::Type{<:MOI.Index}, name::String) =
    MOI.get(o.inner, T, name)

MOI.set(o::_ObjectiveScalingOptimizer, attr::MOI.AbstractOptimizerAttribute, v) =
    MOI.set(o.inner, attr, v)
MOI.set(o::_ObjectiveScalingOptimizer, attr::MOI.AbstractModelAttribute, v) =
    MOI.set(o.inner, attr, v)
MOI.set(o::_ObjectiveScalingOptimizer, attr::MOI.AbstractVariableAttribute,
        vi::MOI.VariableIndex, v) = MOI.set(o.inner, attr, vi, v)
MOI.set(o::_ObjectiveScalingOptimizer, attr::MOI.AbstractConstraintAttribute,
        ci::MOI.ConstraintIndex, v) = MOI.set(o.inner, attr, ci, v)
