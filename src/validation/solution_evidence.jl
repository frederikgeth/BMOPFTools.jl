# validation/solution_evidence.jl
#
# What `profile_solution` reports besides the feasibility checks of
# `solution_check`: whether the result belongs to the case, whether the
# reported objective is the objective of the reported point, what evidence of
# optimality the result carries, and the verdict block that states all of it
# in one place.
#
# Feasibility and optimality are kept apart on purpose. The feasibility checks
# are recomputed here from the case. The optimality evidence is supplied by
# the solve (multiplier screens, an optional global lower bound) and is
# labeled by how far it goes; none of it is a certificate, because the
# candidate is not proved feasible.

# ── case binding ─────────────────────────────────────────────────────────────

"""
    _check_result_binding(net, result, t_index, findings) -> Dict

Compare the case fingerprint recorded in `result["provenance"]` with the case
`profile_solution` was given. `status` is `matched`, `mismatch` (raises
`W.SOL.CASE_MISMATCH`) or `unbound` (the result carries no fingerprint).
"""
function _check_result_binding(net::Dict{String,Any}, result::AbstractDict,
                               t_index::Int, findings::Vector{Finding})
    prov = get(result, "provenance", nothing)
    recorded = prov isa AbstractDict ? get(prov, "case_sha256", nothing) : nothing
    out = Dict{String,Any}("status" => "unbound", "recorded_case_sha256" => nothing,
        "case_sha256" => nothing, "hash_method" => _CASE_FINGERPRINT_METHOD)
    if !(recorded isa AbstractString)
        out["reason"] = "the result carries no case fingerprint (provenance.case_sha256)"
        return out
    end
    out["recorded_case_sha256"] = String(recorded)
    method = get(prov, "case_hash_method", nothing)
    if method != _CASE_FINGERPRINT_METHOD
        out["reason"] = "the fingerprint was made with an unknown method ($(repr(method)))"
        return out
    end
    series = is_timeseries(net)
    computed = case_sha256(series ? get_snapshot(net, t_index) : net)
    out["case_sha256"] = computed
    reason = nothing
    if recorded != computed
        solved_t = get(prov, "t_index", nothing)
        reason = series && solved_t isa Integer && solved_t != t_index ?
            "the result was solved for snapshot $solved_t and is profiled against snapshot $t_index" :
            "the case differs from the case the result was solved on"
    end
    if reason === nothing
        out["status"] = "matched"
    else
        out["status"] = "mismatch"
        out["reason"] = reason
        push!(findings, Finding(WARNING, "W.SOL.CASE_MISMATCH", :solution, :network, nothing,
            "This result is not bound to this case: $reason. Bounds, ratings and " *
            "equations are checked against the case supplied here.",
            Dict{String,Any}("recorded_case_sha256" => String(recorded),
                "case_sha256" => computed, "reason" => reason,
                "t_index" => t_index)))
    end
    return out
end

# ── reported objective ───────────────────────────────────────────────────────

const _OBJECTIVE_COST_FIELDS = (
    (:generator, "generator", "pg"),
    (:voltage_source, "voltage_source", "ps"),
    (:ibr, "ibr", "pg"),
)

"""
    _check_reported_objective(net, result, findings; tolerances) -> Dict

Recompute the default generation-cost objective (`Σ cost_k · P_k / 1000`, the
sum over generator, voltage-source and IBR coils) from the reported coil
powers and compare it with `result["objective"]`. Assessed only when
`result["provenance"]["objective"]` is `"generation_cost"`; any other
objective is `not_assessed`, never guessed. Raises `E.SOL.OBJECTIVE_MISMATCH`.
"""
function _check_reported_objective(net::Dict{String,Any}, result::AbstractDict,
                                   findings::Vector{Finding};
                                   tolerances=_solution_tolerances())
    reported = _evidence(get(result, "objective", nothing))
    out = Dict{String,Any}("status" => "not_assessed",
        "reported" => isfinite(reported) ? reported : nothing, "recomputed" => nothing)
    prov = get(result, "provenance", nothing)
    kind = prov isa AbstractDict ? get(prov, "objective", nothing) : nothing
    out["objective"] = kind
    if kind != "generation_cost"
        out["reason"] = kind === nothing ?
            "the result does not say which objective its value belongs to" :
            "only the default generation-cost objective is recomputed"
        return out
    elseif !isfinite(reported)
        out["reason"] = "the result reports no finite objective"
        return out
    end
    labels = _neutral_labels(net); roles = _terminal_roles(net)
    total = 0.0; scale = 0.0
    for (family, key, pfield) in _OBJECTIVE_COST_FIELDS
        res = _record(result, key)
        for (id, dev) in get(net, key, Dict())
            dev isa AbstractDict || continue
            cost = get(dev, "cost", nothing)
            cost === nothing && continue
            coils = _resid_coils(family, dev, net, labels, roles)
            if !(cost isa AbstractVector) || coils === nothing || length(cost) < length(coils)
                out["reason"] = "the cost of $key '$id' cannot be matched to its coils"
                return out
            end
            for (idx, (rkey, _, _)) in enumerate(coils)
                p = _evidence(get(_record(_record(res, string(id)), rkey), pfield, nothing))
                c = _evidence(cost[idx])
                if !isfinite(p) || !isfinite(c)
                    out["reason"] = "$key '$id' coil '$rkey' reports no finite $pfield or cost"
                    return out
                end
                total += c * p / 1000
                scale += abs(c * p / 1000)
            end
        end
    end
    tol = tolerances["objective_abs"] + tolerances["objective_rtol"] * max(abs(reported), scale)
    difference = abs(total - reported)
    out["recomputed"] = total
    out["difference"] = difference
    out["tolerance"] = tol
    out["status"] = difference <= tol ? "passed" : "failed"
    if difference > tol
        push!(findings, Finding(ERROR, "E.SOL.OBJECTIVE_MISMATCH", :solution, :network, nothing,
            "The reported objective ($reported) is not the generation cost of the " *
            "reported dispatch ($total): they differ by $difference.",
            Dict{String,Any}("reported" => reported, "recomputed" => total,
                "difference" => difference, "tolerance" => tol)))
    end
    return out
end

# ── optimality evidence ──────────────────────────────────────────────────────

_json_number(x) = x isa Real && !(x isa Bool) && isfinite(x) ? Float64(x) : nothing

"""
    _optimality_evidence(result, optimization, findings; tolerances) -> Dict

Summarize the evidence of optimality that a result carries, by tier:

- `none`: the result has no optimization profile.
- `local_screens`: active-set and multiplier screens of the solve.
- `gap_estimate`: a global lower bound with `rigor = "estimate"`.
- `verified_bound`: a global lower bound with `rigor = "verified"`.

The bound is read from `result["global_bound"]` (`solve_opf(...;
global_bound=true)`). Its `GLOBAL` Findings are copied into the report. No
tier is a certificate: the gap is measured from a candidate that is not
proved feasible.
"""
function _optimality_evidence(result::AbstractDict, optimization::AbstractDict,
                              findings::Vector{Finding};
                              tolerances=_solution_tolerances())
    out = Dict{String,Any}("tier" => get(optimization, "available", false) === true ?
                                     "local_screens" : "none",
                           "global_bound" => nothing)

    # Multiplier screens of the solve (scalar inequality rows).
    n_wrong = get(optimization, "n_dual_sign_violations", nothing)
    gap_rel = get(optimization, "complementarity_gap_relative", nothing)
    out["multipliers"] = Dict{String,Any}(
        "has_duals" => get(optimization, "has_duals", nothing),
        "n_dual_sign_violations" => n_wrong,
        "complementarity_gap" => get(optimization, "complementarity_gap", nothing),
        "complementarity_gap_relative" => gap_rel,
        "complementarity_rtol" => tolerances["complementarity_rtol"],
        "strict_complementarity" => get(optimization, "strict_complementarity", nothing),
        "stationarity" => "not_assessed")
    if n_wrong isa Integer && n_wrong > 0
        push!(findings, Finding(WARNING, "W.SOL.MULTIPLIER_SIGN", :solution, :network, nothing,
            "$n_wrong inequality multiplier(s) have the sign that contradicts their " *
            "row: the point is not a KKT point of the model with these multipliers.",
            Dict{String,Any}("n_dual_sign_violations" => n_wrong)))
    end
    if gap_rel isa Real && gap_rel > tolerances["complementarity_rtol"]
        push!(findings, Finding(INFO, "I.SOL.MULTIPLIER_COMPLEMENTARITY", :solution, :network, nothing,
            "The multipliers are loosely converged: the sum of |multiplier × slack| " *
            "over the inequality rows is $(round(100 * gap_rel; sigdigits=3)) % of the " *
            "objective. Duals, marginal prices and a global lower bound from this " *
            "solve are accurate to about that much; a tighter solver tolerance reduces it.",
            Dict{String,Any}("complementarity_gap_relative" => gap_rel,
                "complementarity_gap" => get(optimization, "complementarity_gap", nothing),
                "complementarity_rtol" => tolerances["complementarity_rtol"])))
    end

    gb = get(result, "global_bound", nothing)
    gb isa AbstractDict || return out
    for f in get(gb, "findings", Any[])
        f isa AbstractDict || continue
        code = get(f, "code", nothing); severity = get(f, "severity", nothing)
        code isa AbstractString || continue
        sev = severity == "ERROR" ? ERROR : severity == "WARNING" ? WARNING : INFO
        detail = get(f, "detail", nothing)
        push!(findings, Finding(sev, String(code), :global_bound, :network, nothing,
            String(get(f, "message", "")),
            detail isa AbstractDict ? Dict{String,Any}(string(k) => v for (k, v) in detail) : nothing))
    end
    status = get(gb, "status", nothing); rigor = get(gb, "rigor", nothing)
    lower = _json_number(get(gb, "lower_bound", nothing))
    gap = _json_number(get(gb, "candidate_gap", nothing))
    gap_relative = _json_number(get(gb, "candidate_gap_relative", nothing))
    diagnostics = get(gb, "diagnostics", Dict())
    diagnostics isa AbstractDict || (diagnostics = Dict())
    summary = Dict{String,Any}(
        "status" => status, "rigor" => rigor, "reason" => get(gb, "reason", nothing),
        "lower_bound" => lower, "candidate_gap" => gap,
        "candidate_gap_relative" => gap_relative,
        "min_reduced_eigenvalue" => _json_number(get(gb, "min_reduced_eigenvalue", nothing)),
        "bound_source" => get(diagnostics, "bound_source", nothing),
        "max_candidate_violation" => _json_number(get(diagnostics, "max_candidate_violation", nothing)),
        "gap_closed" => nothing, "gap_rtol" => tolerances["global_gap_rtol"],
        "consistent_with_result" => nothing)
    out["global_bound"] = summary

    # The block must describe this result: its solver objective is the
    # result's objective.
    reported = _evidence(get(result, "objective", nothing))
    block_objective = _evidence(get(gb, "solver_objective", nothing))
    if isfinite(reported) && isfinite(block_objective)
        summary["consistent_with_result"] = abs(reported - block_objective) <=
            tolerances["objective_abs"] + tolerances["objective_rtol"] * abs(reported)
    end
    usable = status == "bounded" && lower !== nothing && gap !== nothing &&
        summary["consistent_with_result"] !== false
    if usable
        out["tier"] = rigor == "verified" ? "verified_bound" : "gap_estimate"
        summary["gap_closed"] = gap <= tolerances["objective_abs"] +
            tolerances["global_gap_rtol"] * (isfinite(reported) ? abs(reported) : 0.0)
        relative_text = gap_relative === nothing ? "" :
            " ($(round(100 * gap_relative; sigdigits=3)) % of the objective)"
        push!(findings, Finding(INFO, "I.SOL.GLOBAL_BOUND", :solution, :network, nothing,
            (rigor == "verified" ? "Verified global lower bound" :
                                   "Estimated global lower bound") *
            " $lower: no feasible point is cheaper than the candidate's objective " *
            "by more than $(max(gap, 0.0))$relative_text. " *
            (summary["gap_closed"] ? "The gap is within tolerance. " :
                "The gap is open: these multipliers do not show the candidate to be global. ") *
            "The candidate is not proved feasible, so this is not a certificate of optimality.",
            Dict{String,Any}("tier" => out["tier"], "rigor" => rigor, "lower_bound" => lower,
                "gap_closed" => summary["gap_closed"],
                "candidate_gap" => gap, "candidate_gap_relative" => gap_relative)))
    end
    return out
end

# ── verdict ──────────────────────────────────────────────────────────────────

"""
    _solution_verdict(solution, optimality, binding) -> Dict

The first thing to read in a solution report: the assessed feasibility with
its worst residuals and the tolerances in force, the objective check, the
tier of optimality evidence, whether the result is bound to the case, and
what was not assessed.
"""
function _solution_verdict(solution::AbstractDict, optimality::AbstractDict,
                           binding::AbstractDict)
    residuals = get(solution, "equation_residuals", Dict{String,Any}())
    nodal = get(residuals, "nodal_balance", Dict{String,Any}())
    lines = get(residuals, "line_currents", Dict{String,Any}())
    device = get(residuals, "device_power", Dict{String,Any}())
    status = get(solution, "verification_status", "indeterminate")
    objective = get(solution, "objective_check", Dict{String,Any}("status" => "not_assessed"))
    count_of(key) = get(solution, key, nothing)
    feasibility = Dict{String,Any}(
        "status" => status,
        "failing_codes" => get(solution, "failing_codes", String[]),
        "n_failing_findings" => get(solution, "n_failing_findings", 0),
        "worst" => Dict{String,Any}(
            "kcl_status" => get(nodal, "status", "not_assessed"),
            "kcl_tolerance_ratio" => get(nodal, "max_tolerance_ratio", nothing),
            "kcl_residual_A" => get(nodal, "max_residual_A", nothing),
            "line_current_status" => get(lines, "status", "not_assessed"),
            "line_current_tolerance_ratio" => get(lines, "max_tolerance_ratio", nothing),
            "device_power_status" => get(device, "status", "not_assessed"),
            "device_power_tolerance_ratio" => get(device, "max_tolerance_ratio", nothing),
            "power_balance_error_W" => _json_number(count_of("power_balance_err")),
            "power_balance_tolerance_W" => _json_number(count_of("power_balance_tolerance")),
            "n_voltage_violations" => count_of("n_volt_violations"),
            "n_thermal_violations" => count_of("n_thermal_violations"),
            "n_generator_violations" => count_of("n_gen_violations"),
            "n_ibr_violations" => count_of("n_inv_violations")))
    tier = optimality["tier"]
    feasibility_text = status == "checks_passed" ? "All assessed feasibility checks pass" :
        status == "failed" ? "Assessed feasibility checks fail (" *
            join(feasibility["failing_codes"], ", ") * ")" :
        "Feasibility is indeterminate: evidence is missing or a limit could not be assessed"
    closed = tier in ("verified_bound", "gap_estimate") &&
        optimality["global_bound"]["gap_closed"] === true ? "closes the gap" : "leaves a gap"
    optimality_text = tier == "verified_bound" ? "a verified global lower bound $closed" :
        tier == "gap_estimate" ? "an estimated global lower bound $closed" :
        tier == "local_screens" ? "optimality evidence is limited to local screens" :
        "no optimality evidence is supplied"
    binding_text = binding["status"] == "matched" ? "the result is bound to this case" :
        binding["status"] == "mismatch" ? "the result is NOT bound to this case" :
        "the result is not bound to a case"
    Dict{String,Any}(
        "status" => status,
        "summary" => "$feasibility_text; $optimality_text; $binding_text.",
        "solver_claim" => Dict{String,Any}(
            "termination_status" => get(solution, "termination_status", "UNKNOWN"),
            "primal_status" => get(solution, "primal_status", nothing),
            "claimed_feasible" => get(solution, "solver_claimed_feasible", nothing)),
        "feasibility" => feasibility,
        "objective" => objective,
        "optimality" => optimality,
        "case_binding" => binding,
        "coverage" => get(solution, "coverage", _solution_coverage(nothing)),
        "tolerances" => get(solution, "tolerances", _solution_tolerances()),
    )
end
