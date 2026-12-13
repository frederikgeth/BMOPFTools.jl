# ext/BMOPFOpfExt/profile.jl
#
# Optimization profile of the best-known solution — the "fingerprint" that
# describes solver-side counts and numerical activity:
# a dimension count proxy, binding inequalities, and a complementarity screen. Computed while the JuMP model is
# still live (inside _build_and_solve), since the model is discarded afterwards.
#
# Everything is best-effort and guarded: a solver that does not expose duals or
# barrier iterations, or an infeasible solve, yields `nothing` for the affected
# fields — it must never break solve_opf.

# Classify a MOI set as :eq, :ineq, or :other for DOF / active-set accounting.
_set_kind(::MOI.EqualTo) = :eq
_set_kind(::MOI.Zeros)   = :eq
_set_kind(::MOI.LessThan)    = :ineq
_set_kind(::MOI.GreaterThan) = :ineq
_set_kind(::MOI.Interval)    = :ineq
_set_kind(::Any) = :other

# Signed slack (≥ 0 means feasible interior; ≈ 0 means binding) for an inequality,
# given the constraint's primal function value and its set. `nothing` if not a
# one-sided bound we can score.
_slack(v, s::MOI.LessThan)    = s.upper - v
_slack(v, s::MOI.GreaterThan) = v - s.lower
_slack(v, s::MOI.Interval)    = min(v - s.lower, s.upper - v)
_slack(v, ::Any) = nothing

# Slack on the side of the row that the multiplier's sign selects (JuMP: a
# nonnegative dual belongs to a `≥` side, a nonpositive one to a `≤` side, in
# either objective sense). The nearest endpoint of an interval is wrong here:
# a multiplier that points at the far bound would read as complementary.
_dual_side_slack(v, s::MOI.LessThan, d)    = s.upper - v
_dual_side_slack(v, s::MOI.GreaterThan, d) = v - s.lower
_dual_side_slack(v, s::MOI.Interval, d)    = d > 0 ? v - s.lower : d < 0 ? s.upper - v : 0.0
_dual_side_slack(v, ::Any, d) = nothing

# ── Scale-invariant multiplier size ─────────────────────────────────────────
#
# A raw dual is in the units of its row and of the objective, so an absolute
# threshold on it classifies the same binding row differently in SI and in
# per unit (a voltage-squared bound at 11 kV has a dual of ~1e-6 per V² in SI
# and ~35 in per unit). The multiplier elasticity
#
#     e = |λ| · s_row / s_obj
#
# is dimensionless and unchanged by scaling a row (λ and s_row scale
# inversely), the variables (term values are invariant), or the objective
# (λ and s_obj scale together). s_row is the row's magnitude at the solution:
# the larger of the summed absolute term values and its bound; s_obj is the
# same for the objective, or |f*|. e is the relative change of the objective
# for a relative change of the row's right-hand side of order one.

function _function_magnitude(f::JuMP.VariableRef)
    return abs(JuMP.value(f))
end

function _function_magnitude(f::JuMP.GenericAffExpr)
    total = abs(f.constant)
    for (x, c) in f.terms
        total += abs(c * JuMP.value(x))
    end
    return total
end

function _function_magnitude(f::JuMP.GenericQuadExpr)
    total = _function_magnitude(f.aff)
    for (pair, c) in f.terms
        total += abs(c * JuMP.value(pair.a) * JuMP.value(pair.b))
    end
    return total
end

_function_magnitude(::Any) = nothing

_bound_magnitude(s::MOI.LessThan) = abs(s.upper)
_bound_magnitude(s::MOI.GreaterThan) = abs(s.lower)
_bound_magnitude(s::MOI.Interval) = max(abs(s.lower), abs(s.upper))
_bound_magnitude(s::MOI.EqualTo) = abs(s.value)
_bound_magnitude(::Any) = 0.0

# Magnitude of a solved objective in its own units, for `_multiplier_elasticity`.
function _objective_magnitude(model::JuMP.Model)
    value = try
        abs(JuMP.objective_value(model))
    catch
        0.0
    end
    terms = try
        _function_magnitude(JuMP.objective_function(model))
    catch
        nothing
    end
    return max(value, something(terms, 0.0))
end

# Dimensionless size of the multiplier `dual` of `constraint` (see above).
# `value` is the row's solved function value; `objective_scale` comes from
# `_objective_magnitude`; `zero_row_tolerance` is the caller's primal activity
# tolerance. `NaN` for a non-finite dual.
#
# An objective that is numerically zero at the solution (an optimum at f* = 0
# whose terms all vanish, magnitude at most `_VANISHING_OBJECTIVE`) has no
# relative scale: every ratio is then 0/0 noise. The raw multiplier is
# returned instead, so the caller's threshold applies to it as an absolute one.
#
# A binding row whose magnitude is itself within the primal activity tolerance
# `zero_row_tolerance` of zero (a limit at zero on a row whose terms all
# vanish, such as `p_min = 0` on a source that carries no current) has no
# relative right-hand-side change either: `s_row` is then only the barrier
# slack, of order μ/λ, so a large multiplier would read as a vanishing one.
# Its right-hand side is perturbed by one working unit instead, the same floor
# the activity test uses when it calls the row binding
# (`|slack| ≤ tol · (1 + |value| + ...)`).
#
# These two are the only cases in which the classification can depend on the
# scaling mode.
const _VANISHING_OBJECTIVE = sqrt(eps(Float64))

function _multiplier_elasticity(constraint, dual::Real, value::Real, set,
                                objective_scale::Real; zero_row_tolerance::Real)
    isfinite(dual) || return NaN
    objective_scale <= _VANISHING_OBJECTIVE && return abs(dual)
    row = try
        _function_magnitude(JuMP.constraint_object(constraint).func)
    catch
        nothing
    end
    row_scale = max(something(row, abs(value)), abs(value), _bound_magnitude(set))
    row_scale <= zero_row_tolerance && (row_scale = 1.0)
    size = abs(dual) * row_scale
    objective_scale > 0 && return size / objective_scale
    return iszero(size) ? 0.0 : Inf
end

"""
    _optimization_profile(model; per_unit, tol_active, tol_primal) -> Dict

Return a machine-readable optimization fingerprint of `model` after `optimize!`.
See docs/TAGGING.md (BMOPFDraftData) for how these feed benchmark classification.
"""
function _optimization_profile(model::JuMP.Model;
                               per_unit::Bool=true,
                               tol_active::Float64=1e-6,
                               tol_primal::Float64=1e-6)
    prof = Dict{String,Any}(
        "units" => per_unit ? "per_unit" : "SI",
        "n_variables" => nothing, "n_eq_constraints" => nothing,
        "n_ineq_constraints" => nothing, "degrees_of_freedom" => nothing,
        "barrier_iterations" => nothing, "solve_time_s" => nothing,
        "has_duals" => false, "n_active" => nothing, "n_weakly_active" => nothing,
        "strict_complementarity" => nothing,
        "min_active_elasticity" => nothing, "max_active_elasticity" => nothing,
        "median_active_elasticity" => nothing,
        "weak_activity_measure" => "multiplier_elasticity",
        "dimension_method" => "variable_minus_equality_count",
        "n_unassessed_inequalities" => 0, "n_missing_active_duals" => 0,
        "tol_active" => tol_active, "tol_primal" => tol_primal,
        "objective_scale" => nothing, "objective_scale_mode" => nothing,
        "objective_gradient_start" => nothing, "objective_scale_reason" => nothing,
    )

    # --- objective scaling (see objective_scaling.jl) ---
    rec = _objective_scaling_record(model)
    if rec !== nothing
        prof["objective_scale"] = rec.scale
        prof["objective_scale_mode"] = rec.mode
        prof["objective_gradient_start"] = rec.gradient_max
        prof["objective_scale_reason"] = rec.reason
    end

    # --- counts / DOF (always available) ---
    try
        nvar = JuMP.num_variables(model)
        neq = 0; nineq = 0
        for (F, S) in JuMP.list_of_constraint_types(model)
            k = _set_kind(_proto(S))
            n = JuMP.num_constraints(model, F, S)
            if k === :eq
                # Vector zero-component limits contain one scalar equality per
                # component, despite having one semantic constraint handle.
                neq += S <: MOI.Zeros ? sum(
                    MOI.dimension(MOI.get(model, MOI.ConstraintSet(), c))
                    for c in JuMP.all_constraints(model, F, S)) : n
            end
            k === :ineq && (nineq += n)
        end
        prof["n_variables"] = nvar
        prof["n_eq_constraints"] = neq
        prof["n_ineq_constraints"] = nineq
        prof["degrees_of_freedom"] = nvar - neq
    catch
    end

    # --- solver-reported iterations & time ---
    try
        prof["barrier_iterations"] = Int(MOI.get(model, MOI.BarrierIterations()))
    catch
    end
    try
        prof["solve_time_s"] = JuMP.solve_time(model)
    catch
    end

    # --- primal active set + dual-based strict complementarity ---
    # "Active" is judged from the PRIMAL slack (the constraint binds), not by
    # dual-thresholding — an interior-point solver returns tiny-but-nonzero duals
    # for inactive bounds too, which would grossly overcount. The dual is then used
    # to screen for weak activity: a binding constraint whose multiplier is small
    # relative to the row and the objective (the dimensionless multiplier
    # elasticity, `tol_active` is its threshold), so the screen gives the same
    # answer in every scaling mode. It does not establish uniqueness or solver
    # difficulty.
    hd = false
    try
        hd = JuMP.has_duals(model)
    catch
    end
    prof["has_duals"] = hd

    active_mults = Float64[]   # elasticities of primal-binding constraints
    objective_scale = hd ? _objective_magnitude(model) : 0.0
    n_active = 0
    n_weak = 0
    n_unassessed = 0
    n_missing_duals = 0
    # Multiplier screens over EVERY inequality row, binding or not: the sum of
    # |dual · slack| (what the multipliers leave between the objective and the
    # Lagrangian at this point, in objective units) and the duals whose sign
    # contradicts their row (JuMP: a `≤` row has a nonpositive dual, a `≥` row
    # a nonnegative one, in either objective sense).
    comp_sum = 0.0
    comp_max = 0.0
    n_wrong_sign = 0
    n_screened = 0
    try
        backend = JuMP.backend(model)
        for (F, S) in JuMP.list_of_constraint_types(model)
            _set_kind(_proto(S)) === :ineq || continue
            cons = JuMP.all_constraints(model, F, S)
            # One batched solver query per constraint type. Building each
            # constraint's JuMP function object just to read its set, and
            # querying values one row at a time, dominated this pass.
            batch = _batched_rows(backend, cons, hd)
            for (r, con) in enumerate(cons)
                sl = nothing; v = 0.0
                try
                    if batch === nothing
                        v = JuMP.value(con)
                        sl = _slack(v, JuMP.constraint_object(con).set)
                    else
                        v = batch.values[r]
                        sl = _slack(v, batch.sets[r])
                    end
                catch
                    n_unassessed += 1
                    continue
                end
                if sl === nothing || !isfinite(sl)
                    n_unassessed += 1
                    continue
                end
                if hd && batch !== nothing && batch.duals !== nothing
                    ds = batch.duals[r]
                    side = ds isa Real && isfinite(ds) ? _dual_side_slack(v, batch.sets[r], ds) : nothing
                    if side !== nothing
                        n_screened += 1
                        product = abs(ds * side)
                        comp_sum += product
                        comp_max = max(comp_max, product)
                        set_r = batch.sets[r]
                        wrong = (set_r isa MOI.LessThan && ds > 0) ||
                                (set_r isa MOI.GreaterThan && ds < 0)
                        wrong && abs(ds) * (1.0 + abs(v)) >
                            tol_active * max(objective_scale, _VANISHING_OBJECTIVE) &&
                            (n_wrong_sign += 1)
                    end
                end
                # binding ⟺ slack within tol of the bound (relative to the
                # constraint's own magnitude, so it scales across units)
                binding = abs(sl) <= tol_primal * (1.0 + abs(v))
                binding || continue
                n_active += 1
                if hd
                    d = NaN
                    try
                        d = abs(batch === nothing || batch.duals === nothing ?
                                JuMP.dual(con) : batch.duals[r])
                    catch
                    end
                    set = batch === nothing ? JuMP.constraint_object(con).set :
                          batch.sets[r]
                    e = _multiplier_elasticity(con, d, v, set, objective_scale;
                                               zero_row_tolerance=tol_primal)
                    !isfinite(d) || isnan(e) ? (n_missing_duals += 1) :
                        (e > tol_active ? push!(active_mults, e) : (n_weak += 1))
                end
            end
        end
        prof["n_active"] = n_active
        prof["n_unassessed_inequalities"] = n_unassessed
        prof["n_missing_active_duals"] = n_missing_duals
        if hd && n_screened > 0
            relative(x) = objective_scale > _VANISHING_OBJECTIVE ? x / objective_scale : nothing
            prof["n_multiplier_rows_screened"] = n_screened
            prof["complementarity_gap"] = comp_sum
            prof["complementarity_gap_relative"] = relative(comp_sum)
            prof["max_row_complementarity_relative"] = relative(comp_max)
            prof["n_dual_sign_violations"] = n_wrong_sign
        end
        if hd
            prof["n_weakly_active"] = n_weak
            prof["strict_complementarity"] =
                n_unassessed == 0 && n_missing_duals == 0 ? (n_weak == 0) : nothing
            if !isempty(active_mults)
                prof["min_active_elasticity"] = minimum(active_mults)
                prof["max_active_elasticity"] = maximum(active_mults)
                sorted = sort(active_mults)
                m = length(sorted)
                prof["median_active_elasticity"] = isodd(m) ? sorted[(m + 1) ÷ 2] :
                    (sorted[m ÷ 2] + sorted[m ÷ 2 + 1]) / 2
            end
        end
    catch
    end

    prof
end

# Sets, primal values and (optionally) duals of one constraint type in batched
# solver queries, or `nothing` when the backend cannot answer them in bulk (the
# caller then falls back to per-row JuMP queries).
function _batched_rows(backend, cons, want_duals::Bool)
    isempty(cons) && return nothing
    try
        idx = JuMP.index.(cons)
        sets = MOI.get(backend, MOI.ConstraintSet(), idx)
        values = MOI.get(backend, MOI.ConstraintPrimal(), idx)
        duals = nothing
        if want_duals
            duals = try
                MOI.get(backend, MOI.ConstraintDual(), idx)
            catch
                nothing
            end
        end
        return (sets=sets, values=values, duals=duals)
    catch
        return nothing
    end
end

# A zero-argument prototype instance of a MOI set type, for kind classification.
# The scalar bound sets take a Float64 bound; Zeros/others take a dimension.
_proto(::Type{<:MOI.LessThan})    = MOI.LessThan(0.0)
_proto(::Type{<:MOI.GreaterThan}) = MOI.GreaterThan(0.0)
_proto(::Type{<:MOI.EqualTo})     = MOI.EqualTo(0.0)
_proto(::Type{<:MOI.Interval})    = MOI.Interval(0.0, 0.0)
_proto(::Type{<:MOI.Zeros})       = MOI.Zeros(1)
_proto(::Type{S}) where {S}       = nothing
_set_kind(::Nothing) = :other
