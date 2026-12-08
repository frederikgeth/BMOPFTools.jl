# Upper bound from a witness point and the optimality bracket (issue #590, PR 4).
#
# The witness is the solver's candidate or a point the caller supplies. Every
# stored row and the objective are evaluated at it in exact rational
# arithmetic (a Float64 point and Float64 coefficients are exact rationals).
# A Float64 point never satisfies the equalities exactly, so feasibility is
# judged to a tolerance on the normalized violation: violation divided by the
# norm of the row's gradient at the point over the variables not pinned by a
# fixing row, a first-order estimate of the distance to the row's surface in
# the coordinates that can move (a large coefficient on a pinned variable,
# such as a grounding admittance on a neutral fixed at zero, cannot hide a
# violation). Normalization makes the
# test scale-invariant: the row ε·x ≥ ε violated at x = 0 has normalized
# violation 1 whatever ε is, so a tiny residual cannot pass for feasibility.
#
# The bracket [lower_bound, upper_bound] closes when the witness passes that
# test and the gap is within tolerance. The witness is feasible to a
# tolerance, not exactly, so `:closed` is evidence of global optimality, not
# a certificate.

function _gb_witness_point(snap::_QcqpSnapshot, witness)
    witness === nothing && return snap.primal, :candidate
    n = length(snap.variables)
    if witness isa AbstractVector
        length(witness) == n || throw(ArgumentError(
            "witness vector must have one entry per model variable ($n)"))
        return Float64.(witness), :supplied
    elseif witness isa AbstractDict
        snap.primal === nothing && length(witness) < n && throw(ArgumentError(
            "the model has no solution to fill unnamed variables from: a witness " *
            "dictionary must then name every variable ($n), or pass a vector"))
        x = copy(something(snap.primal, zeros(n)))
        byname = Dict(snap.names[i] => i for i in 1:n)
        for (k, v) in witness
            i = k isa JuMP.VariableRef ? get(snap.index, k, 0) : get(byname, String(k), 0)
            i == 0 && throw(ArgumentError("witness names an unknown variable: $(repr(k))"))
            x[i] = Float64(v)
        end
        return x, :supplied
    end
    throw(ArgumentError("witness must be nothing, a vector or a dictionary"))
end

function _exact_value(p::_QcqpPoly, xq::Vector{Rational{BigInt}})
    Rq = Rational{BigInt}
    v = Rq(p.constant)
    for (j, a) in zip(SparseArrays.nonzeroinds(p.a), SparseArrays.nonzeros(p.a))
        v += Rq(a) * xq[j]
    end
    Q = p.Q
    for k in eachindex(Q.V)
        v += Rq(Q.V[k]) * xq[Q.I[k]] * xq[Q.J[k]]
    end
    return v
end

"""
    _qcqp_witness_check(snap, x) -> NamedTuple

Exact objective and normalized row violations at the point `x`.
"""
function _qcqp_witness_check(snap::_QcqpSnapshot, x::Vector{Float64})
    all(isfinite, x) || return (objective=nothing, max_violation=Inf, row="",
                                 violations=0)
    Rq = Rational{BigInt}
    xq = Rq.(x)
    pinned = _pinned(snap)
    worst = 0.0
    wid = ""
    nviol = 0
    for r in snap.rows
        v = _exact_value(r.poly, xq)
        viol = zero(Rq)
        isfinite(r.lo) && v < Rq(r.lo) && (viol = Rq(r.lo) - v)
        isfinite(r.hi) && v > Rq(r.hi) && (viol = v - Rq(r.hi))
        viol == 0 && continue
        nviol += 1
        scale = _violation_scale(r.poly, x, pinned)
        nv = Float64(viol, RoundUp)
        nv = scale > 0 ? nextfloat(nv / scale) : nv
        nv > worst && (worst = nv; wid = r.id)
    end
    obj = snap.objective === nothing ? nothing :
          Float64(_exact_value(snap.objective, xq), RoundUp)
    return (objective=obj, max_violation=worst, row=wid, violations=nviol)
end

function BMOPFTools.assess_opf_global_optimality(ctx::OpfContext;
        witness=nothing, feasibility_tolerance::Float64=1e-8,
        gap_atol::Float64=1e-6, gap_rtol::Float64=1e-6,
        repair::Bool=true, repair_margin::Float64=1e-9, kwargs...)
    _gb_require_finalized(ctx, "assess_opf_global_optimality")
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
    # Repair a witness that misses the tolerance: project it onto the rows and
    # check the projection exactly. The original objective is kept for the
    # report of what changed.
    repair_info = nothing
    if repair && wc !== nothing && isempty(unchecked) &&
       wc.max_violation > feasibility_tolerance
        t_r = time()
        rep = _gb_repair(snap, x; margin=repair_margin,
                         target=min(feasibility_tolerance / 10, 1e-10))
        wr = _qcqp_witness_check(snap, rep.x)
        repair_info = Dict{String,Any}(
            "attempted" => true,
            "iterations" => rep.iterations,
            "max_coordinate_change" => rep.max_change,
            "original_objective" => wc.objective,
            "original_max_normalized_violation" => wc.max_violation,
            "repaired_max_normalized_violation" => wr.max_violation,
            "margin" => repair_margin,
            "seconds" => time() - t_r,
        )
        if wr.max_violation <= feasibility_tolerance
            repair_info["objective_change"] = wr.objective === nothing || wc.objective === nothing ?
                nothing : wr.objective - wc.objective
            x, wc = rep.x, wr
            kind = Symbol("repaired_", kind)
            repair_info["accepted"] = true
            push!(findings, _gb_finding(BMOPFTools.INFO, "I.GLOBAL.WITNESS_REPAIRED",
                "The witness missed the feasibility tolerance and was projected onto the " *
                "rows; the upper bound is the objective of the repaired point, not of the " *
                "original one.";
                detail=copy(repair_info)))
        else
            repair_info["accepted"] = false
        end
    end
    t_witness = time() - t1

    ub = nothing
    witness_feasible = false
    if wc !== nothing
        witness_feasible = isempty(unchecked) && wc.max_violation <= feasibility_tolerance
        witness_feasible && (ub = wc.objective)
        if !isempty(unchecked)
            push!(findings, _gb_finding(BMOPFTools.WARNING, "W.GLOBAL.WITNESS_UNCHECKED",
                "The model has content the witness check cannot evaluate exactly, so the " *
                "witness is not checked against every row and gives no upper bound.";
                detail=Dict{String,Any}("unchecked" => unchecked)))
        elseif !witness_feasible
            push!(findings, _gb_finding(BMOPFTools.WARNING, "W.GLOBAL.WITNESS_INFEASIBLE",
                "The $(kind) witness violates a row beyond the feasibility tolerance " *
                "(normalized violation $(wc.max_violation) > $(feasibility_tolerance)); " *
                "it gives no upper bound.";
                detail=Dict{String,Any}("row" => wc.row,
                                        "normalized_violation" => wc.max_violation,
                                        "rows_violated" => wc.violations,
                                        "repair_attempted" => repair_info !== nothing)))
        end
    end

    lb = bound.lower_bound
    gap = nothing
    tol = nothing
    status = bound.status == :bounded ? :open : bound.status
    if lb !== nothing && ub !== nothing
        gap = nextfloat(ub - lb)
        tol = prevfloat(max(gap_atol, gap_rtol * abs(ub)))
        if gap < -tol
            status = :indeterminate
            push!(findings, _gb_finding(BMOPFTools.ERROR, "E.GLOBAL.CROSSED_BOUNDS",
                "The upper bound from the witness lies below the lower bound by more " *
                "than the tolerance. Both cannot hold for one model: the model changed " *
                "between them, or a step is inconsistent.";
                detail=Dict{String,Any}("lower_bound" => lb, "upper_bound" => ub)))
        elseif gap <= tol
            status = :closed
        end
    end
    if status == :open && lb !== nothing && ub !== nothing
        push!(findings, _gb_finding(BMOPFTools.INFO, "I.GLOBAL.BRACKET_OPEN",
            "The bracket between the lower bound and the witness's objective is wider " *
            "than the tolerance; global optimality of the witness is not established.";
            detail=Dict{String,Any}("gap" => gap, "tolerance" => tol)))
    end
    append!(findings, bound.findings)
    witness_info = Dict{String,Any}(
        "kind" => string(kind),
        "objective" => wc === nothing ? nothing : wc.objective,
        "max_normalized_violation" => wc === nothing ? nothing : wc.max_violation,
        "worst_row" => wc === nothing ? nothing : wc.row,
        "rows_violated" => wc === nothing ? nothing : wc.violations,
        "feasibility_tolerance" => feasibility_tolerance,
        "feasible_to_tolerance" => witness_feasible,
        "repair" => repair_info,
    )
    return BMOPFTools.OpfOptimalityBracket(status, :rounding_aware, lb, ub, gap, tol,
        witness_info, bound, findings,
        Dict{String,Float64}("bound" => t1 - t0, "witness" => t_witness,
                             "total" => time() - t0))
end
