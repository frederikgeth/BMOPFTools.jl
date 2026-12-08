# Upper bound from a witness point and the optimality bracket (issue #590).
#
# The witness is the solver's candidate or a point the caller supplies. Every
# stored row and the objective are evaluated at it in exact rational
# arithmetic (a Float64 point and Float64 coefficients are exact rationals).
# A Float64 point rarely satisfies the equalities exactly. Each violation is
# also reported normalized: divided by the norm of the row's gradient at the
# point over the variables not pinned by a fixing row, a first-order estimate
# of the distance to the row's surface in the coordinates that can move (a
# large coefficient on a pinned variable, such as a grounding admittance on a
# neutral fixed at zero, cannot hide a violation). Normalization makes the
# measure scale-invariant: the row ε·x ≥ ε violated at x = 0 has normalized
# violation 1 whatever ε is, so a tiny residual cannot pass for feasibility.
# Where that gradient vanishes, no first-order measure exists: the row is
# counted separately and its normalized violation is infinite.
#
# Normalized violations are diagnostics. The upper bound needs an exactly
# feasible witness (every row satisfied in exact arithmetic): small row-by-row
# distances do not prove that a feasible point is near, since rows can
# conflict jointly (issue #590 review: x + 2⁻⁶⁰y ≥ 2⁻⁶⁰ with x ≤ 0, y ≤ 1 is
# violated by ~1e-18 at x = y = 0, yet the only feasible point has y = 1).
# With a lower-bound estimate the bracket closes only as `:closed_estimate`;
# `:closed` is reserved for a verified lower bound.

function _gb_witness_point(snap::_QcqpSnapshot, witness)
    witness === nothing && return snap.primal, :candidate
    n = length(snap.variables)
    if witness isa AbstractVector
        length(witness) == n || throw(ArgumentError(
            "witness vector must have one entry per model variable ($n)"))
        # Materialized: a sparse or lazy vector is checked as the dense point.
        return collect(Float64, witness), :supplied
    elseif witness isa AbstractDict
        # A name shared by several variables is ambiguous: 0 marks it.
        byname = Dict{String,Int}()
        for i in 1:n
            byname[snap.names[i]] = haskey(byname, snap.names[i]) ? 0 : i
        end
        # Keys are resolved to variable indices first, so that coverage is
        # counted over distinct variables and a variable named twice (by name
        # and by reference, say) cannot stand in for one that is missing.
        given = Dict{Int,Float64}()
        for (k, v) in witness
            if !(k isa JuMP.VariableRef) && get(byname, String(k), -1) == 0
                throw(ArgumentError("witness names $(repr(k)), which several variables " *
                    "share: key those entries by the variables themselves"))
            end
            i = k isa JuMP.VariableRef ? get(snap.index, k, 0) : get(byname, String(k), 0)
            i == 0 && throw(ArgumentError("witness names an unknown variable: $(repr(k))"))
            haskey(given, i) && throw(ArgumentError(
                "witness gives the variable $(repr(snap.names[i])) more than once"))
            given[i] = Float64(v)
        end
        snap.primal === nothing && length(given) < n && throw(ArgumentError(
            "the model has no solution to fill unnamed variables from: a witness " *
            "dictionary must then give every variable ($n; $(length(given)) given), " *
            "or pass a vector"))
        x = snap.primal === nothing ? Vector{Float64}(undef, n) : copy(snap.primal)
        for (i, v) in given
            x[i] = v
        end
        return x, :supplied
    end
    throw(ArgumentError("witness must be nothing, a vector or a dictionary"))
end

"""
    _qcqp_witness_check(snap, x) -> NamedTuple

Exact objective and normalized row violations at the point `x`. `objective` is
the exact value rounded up, for reporting; `objective_exact` is the rational
itself, for decisions.
"""
function _qcqp_witness_check(snap::_QcqpSnapshot, x::Vector{Float64})
    # `checked` is the only acceptance signal: a point that could not be
    # checked (non-finite coordinates) is never "zero violations".
    nonfinite = count(!isfinite, x)
    nonfinite == 0 || return (objective=nothing, max_violation=Inf, row="",
                              violations=nothing, checked=false,
                              nonfinite_coordinates=nonfinite, objective_exact=nothing,
                              unnormalized=nothing)
    Rq = Rational{BigInt}
    pinned = _pinned(snap)
    worst = 0.0
    wid = ""
    nviol = 0
    nonorm = 0
    for r in snap.rows
        v = _exact_poly_value(r.poly, x)
        viol = zero(Rq)
        # A side is absent only as −Inf (lower) or +Inf (upper); any other
        # infinite side cannot be met (intake classifies such rows anyway).
        if r.lo == Inf || r.hi == -Inf
            nviol += 1
            worst = Inf; wid = r.id
            continue
        end
        r.lo > -Inf && v < Rq(r.lo) && (viol = Rq(r.lo) - v)
        r.hi < Inf && v > Rq(r.hi) && (viol = v - Rq(r.hi))
        viol == 0 && continue
        nviol += 1
        sc = _violation_scale(r.poly, x, pinned)
        if sc.available
            # The quotient is formed exactly and in two steps (largest gradient
            # entry, then the norm of the scaled gradient), so nothing
            # overflows or vanishes before dividing.
            nv = nextfloat(_float_up(viol / Rq(sc.m) / Rq(sc.f)))
        else
            # No first-order measure: never a small number.
            nv = Inf
            nonorm += 1
        end
        nv > worst && (worst = nv; wid = r.id)
    end
    objq = snap.objective === nothing ? nothing : _exact_poly_value(snap.objective, x)
    obj = objq === nothing ? nothing : _float_up(objq)
    return (objective=obj, max_violation=worst, row=wid, violations=nviol,
            checked=true, nonfinite_coordinates=0, objective_exact=objq,
            unnormalized=nonorm)
end

"""
    _gb_bracket_close(lb, ub, rigor, bound_status, gap_atol, gap_rtol;
                      ub_exact=nothing) -> (status, gap, tolerance, findings)

Bracket status from a lower bound and an upper bound from an exactly feasible
witness (either may be `nothing`). `:closed` needs a verified lower bound;
with an estimate the bracket closes as `:closed_estimate`. An upper bound
below the lower bound is an inconsistency, however small the crossing: the
gap tolerance applies only to ordered endpoints. The crossing is decided on
`ub_exact`, the witness's exact objective, where it is given: `ub` is that
value rounded up, and the rounding could lift a crossed objective onto the
lower bound. So is an exactly feasible
witness of a model the lower bound reported infeasible.
"""
function _gb_check_gap_tolerances(gap_atol::Float64, gap_rtol::Float64)
    (isfinite(gap_atol) && gap_atol >= 0 && isfinite(gap_rtol) && gap_rtol >= 0) ||
        throw(ArgumentError("gap_atol and gap_rtol must be finite and nonnegative"))
    return nothing
end

function _gb_bracket_close(lb, ub, rigor::Symbol, bound_status::Symbol,
                           gap_atol::Float64, gap_rtol::Float64;
                           ub_exact::Union{Rational{BigInt},Nothing}=nothing)
    _gb_check_gap_tolerances(gap_atol, gap_rtol)
    findings = BMOPFTools.Finding[]
    status = bound_status == :bounded ? :open : bound_status
    if bound_status == :infeasible && ub !== nothing
        # A point that satisfies every stored row exactly refutes the
        # infeasibility report, whatever its rigor.
        push!(findings, _gb_finding(BMOPFTools.ERROR, "E.GLOBAL.INFEASIBILITY_CONTRADICTED",
            "The lower bound reported the stored model infeasible, yet the witness " *
            "satisfies every stored row exactly. " * (rigor == :verified ?
                "The infeasibility report is verified, so this is an internal inconsistency: please report it." :
                "The infeasibility report is an estimate, which is then wrong for this model " *
                "(or the model changed between them).");
            detail=Dict{String,Any}("upper_bound" => ub, "rigor" => string(rigor))))
        return :indeterminate, nothing, nothing, findings
    end
    (lb === nothing || ub === nothing) && return status, nothing, nothing, findings
    (isfinite(lb) && isfinite(ub)) || return status, nothing, nothing, findings
    # Decide on the exact binary-rational values; round only what is reported
    # (the gap up, the tolerance down). The gap uses the rounded-up endpoint,
    # which can only widen it; the crossing test below uses the exact objective.
    Rq = Rational{BigInt}
    gapq = Rq(ub) - Rq(lb)
    tolq = max(Rq(gap_atol), Rq(gap_rtol) * abs(Rq(ub)))
    gap = _float_up(gapq)
    tol = _float_down(tolq)
    if something(ub_exact, Rq(ub)) < Rq(lb)
        # Crossed endpoints are never a closure. A verified lower bound and the
        # objective of an exactly feasible point are both outward-rounded, so
        # they cannot cross; an estimate that crosses is wrong.
        status = :indeterminate
        push!(findings, _gb_finding(BMOPFTools.ERROR, "E.GLOBAL.CROSSED_BOUNDS",
            "The objective of an exactly feasible witness lies below the lower bound " *
            "(any crossing counts; the gap tolerance applies only to ordered bounds). " * (rigor == :verified ?
                "The lower bound is verified, so this is an internal inconsistency: please report it." :
                "The lower bound is an estimate, which is then wrong for this model " *
                "(or the model changed between them).");
            detail=Dict{String,Any}("lower_bound" => lb, "upper_bound" => ub,
                                    "rigor" => string(rigor))))
    elseif gapq <= tolq
        status = rigor == :verified ? :closed : :closed_estimate
    else
        push!(findings, _gb_finding(BMOPFTools.INFO, "I.GLOBAL.BRACKET_OPEN",
            "The bracket between the lower bound and the witness's objective is wider " *
            "than the tolerance; global optimality of the witness is not established.";
            detail=Dict{String,Any}("gap" => gap, "tolerance" => tol)))
    end
    return status, gap, tol, findings
end

function BMOPFTools.assess_opf_global_optimality(ctx::OpfContext;
        witness=nothing, gap_atol::Float64=1e-6, gap_rtol::Float64=1e-6,
        repair::Bool=false, repair_margin::Float64=1e-9,
        repair_target::Float64=1e-10, kwargs...)
    _gb_require_finalized(ctx, "assess_opf_global_optimality")
    # Arguments are checked before any work is done.
    _gb_check_gap_tolerances(gap_atol, gap_rtol)
    (isfinite(repair_margin) && repair_margin >= 0) ||
        throw(ArgumentError("repair_margin must be finite and nonnegative"))
    (isfinite(repair_target) && repair_target > 0) ||
        throw(ArgumentError("repair_target must be finite and positive"))
    t0 = time()
    # One snapshot for the bound and the witness check.
    snap = _qcqp_snapshot(ctx)
    bound = _gb_bound(ctx, snap, time() - t0; kwargs...)
    t1 = time()
    findings = BMOPFTools.Finding[]
    unchecked = [Dict{String,Any}("id" => r.id, "reason" => string(r.reason))
                 for r in snap.refusals]
    x, kind = _gb_witness_point(snap, witness)
    wc = x === nothing ? nothing : _qcqp_witness_check(snap, x)
    # On request, repair a witness that violates a row: project it onto the
    # rows and check the projection exactly. The original objective is kept for the
    # report of what changed.
    repair_info = nothing
    if repair && wc !== nothing && isempty(unchecked) && wc.checked && wc.violations > 0
        t_r = time()
        rep = _gb_repair(snap, x; margin=repair_margin, target=repair_target)
        wr = _qcqp_witness_check(snap, rep.x)
        repair_info = Dict{String,Any}(
            "attempted" => true,
            "iterations" => rep.iterations,
            "max_coordinate_change" => rep.max_change,
            "original_objective" => wc.objective,
            "original_max_normalized_violation" => wc.max_violation,
            "repaired_max_normalized_violation" => wr.max_violation,
            "reached_target" => rep.success,
            "margin" => repair_margin,
            "target" => repair_target,
            "seconds" => time() - t_r,
        )
        repair_info["repaired_objective"] = wr.objective
        repair_info["repaired_rows_violated"] = wr.violations
        repair_info["objective_change"] = wr.objective === nothing || wc.objective === nothing ?
            nothing : wr.objective - wc.objective
        # Only an exactly feasible projection replaces the witness: small
        # row-by-row distances do not prove that a feasible point is near.
        if wr.checked && wr.violations == 0
            x, wc = rep.x, wr
            kind = Symbol("repaired_", kind)
            repair_info["accepted"] = true
            push!(findings, _gb_finding(BMOPFTools.INFO, "I.GLOBAL.WITNESS_REPAIRED",
                "The witness was projected onto the rows and the projection satisfies every " *
                "row exactly; the upper bound is the objective of the repaired point, not of " *
                "the original one.";
                detail=copy(repair_info)))
        else
            repair_info["accepted"] = false
        end
    end
    t_witness = time() - t1

    # The upper bound needs a feasible point, and only exact feasibility proves
    # one: a point whose rows are each violated by a tiny normalized distance
    # need not be near the feasible set (rows can conflict jointly), so the
    # normalized residuals and the witness objective are diagnostics only.
    ub = nothing
    witness_exact = false
    if wc !== nothing
        witness_exact = isempty(unchecked) && wc.checked && wc.violations == 0
        witness_exact && (ub = wc.objective)
        if !isempty(unchecked)
            push!(findings, _gb_finding(BMOPFTools.WARNING, "W.GLOBAL.WITNESS_UNCHECKED",
                "The model has content the witness check cannot evaluate exactly, so the " *
                "witness is not checked against every row and gives no upper bound.";
                detail=Dict{String,Any}("unchecked" => unchecked)))
        elseif !wc.checked
            push!(findings, _gb_finding(BMOPFTools.WARNING, "W.GLOBAL.WITNESS_INFEASIBLE",
                "The $(kind) witness has $(wc.nonfinite_coordinates) non-finite " *
                "coordinates and cannot be checked; it gives no upper bound.";
                detail=Dict{String,Any}("nonfinite_coordinates" => wc.nonfinite_coordinates)))
        elseif !witness_exact
            push!(findings, _gb_finding(BMOPFTools.WARNING, "W.GLOBAL.WITNESS_INFEASIBLE",
                "The $(kind) witness does not satisfy every row exactly ($(wc.violations) " *
                "rows violated, largest normalized violation $(wc.max_violation)); it gives " *
                "no upper bound. Its objective and residuals are reported as diagnostics.";
                detail=Dict{String,Any}("row" => wc.row,
                                        "normalized_violation" => wc.max_violation,
                                        "rows_violated" => wc.violations,
                                        "rows_without_normalization" => wc.unnormalized,
                                        "repair_attempted" => repair_info !== nothing)))
        end
    end

    lb = bound.lower_bound
    status, gap, tol, closing = _gb_bracket_close(lb, ub, bound.rigor, bound.status,
        gap_atol, gap_rtol; ub_exact=witness_exact ? wc.objective_exact : nothing)
    append!(findings, closing)
    append!(findings, bound.findings)
    witness_info = Dict{String,Any}(
        "kind" => string(kind),
        "objective" => wc === nothing ? nothing : wc.objective,
        "objective_minus_lower_bound" => (wc === nothing || wc.objective === nothing ||
                                          lb === nothing) ? nothing : wc.objective - lb,
        "max_normalized_violation" => wc === nothing ? nothing : wc.max_violation,
        "worst_row" => wc === nothing ? nothing : wc.row,
        "rows_violated" => wc === nothing ? nothing : wc.violations,
        "rows_without_normalization" => wc === nothing ? nothing : wc.unnormalized,
        "feasible_exactly" => witness_exact,
        "repair" => repair_info,
    )
    return BMOPFTools.OpfOptimalityBracket(status, bound.rigor, lb, ub, gap, tol,
        witness_info, x === nothing ? nothing : copy(x), bound, findings,
        Dict{String,Float64}("bound" => t1 - t0, "witness" => t_witness,
                             "total" => time() - t0))
end
