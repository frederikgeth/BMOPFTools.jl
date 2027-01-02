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
`W.SOL.CASE_MISMATCH`) or `unbound`: the result carries no fingerprint, or one
that cannot be confirmed against this case because of the method that made it
(raises `W.SOL.CASE_UNCONFIRMED`). `reason` says why.
"""
function _check_result_binding(net::Dict{String,Any}, result::AbstractDict,
                               t_index::Int, findings::Vector{Finding})
    prov = get(result, "provenance", nothing)
    recorded = prov isa AbstractDict ? get(prov, "case_sha256", nothing) : nothing
    series = is_timeseries(net)
    snapshot = series ? get_snapshot(net, t_index) : net
    computed = case_sha256(snapshot)
    out = Dict{String,Any}("status" => "unbound", "recorded_case_sha256" => nothing,
        "case_sha256" => computed, "hash_method" => _CASE_FINGERPRINT_METHOD)
    if !(recorded isa AbstractString)
        out["reason"] = "the result carries no case fingerprint (provenance.case_sha256)"
        return out
    end
    out["recorded_case_sha256"] = String(recorded)
    method = get(prov, "case_hash_method", nothing)
    method === nothing || (out["recorded_hash_method"] = string(method))
    outcome, note = _compare_fingerprint(snapshot, recorded, method, computed)
    if outcome === :matched
        out["status"] = "matched"
        note === nothing || (out["reason"] = note)
        return out
    end
    solved_t = get(prov, "t_index", nothing)
    other_snapshot = series && solved_t isa Integer && solved_t != t_index ?
        "the result was solved for snapshot $solved_t and is profiled against snapshot $t_index" :
        nothing
    if outcome === :unconfirmed
        out["reason"] = other_snapshot === nothing ? note : "$other_snapshot; $note"
        push!(findings, Finding(WARNING, "W.SOL.CASE_UNCONFIRMED", :solution, :network, nothing,
            "This result could not be confirmed to belong to this case: $(out["reason"]). " *
            "Check that the case is the one that was solved, or solve it again.",
            Dict{String,Any}("recorded_case_sha256" => String(recorded),
                "recorded_hash_method" => method, "case_sha256" => computed,
                "hash_method" => _CASE_FINGERPRINT_METHOD, "reason" => out["reason"],
                "t_index" => t_index)))
        return out
    end
    reason = something(other_snapshot, "the case differs from the case the result was solved on")
    out["status"] = "mismatch"
    out["reason"] = reason
    push!(findings, Finding(WARNING, "W.SOL.CASE_MISMATCH", :solution, :network, nothing,
        "This result is not bound to this case: $reason. Bounds, ratings and " *
        "equations are checked against the case supplied here.",
        Dict{String,Any}("recorded_case_sha256" => String(recorded),
            "case_sha256" => computed, "reason" => reason,
            "t_index" => t_index)))
    return out
end

# The fingerprint of the profiled case that other hashes of the same result can
# be compared with: made with the method the result records. A matching record
# is that fingerprint. An unbound result has none.
_bound_case_fingerprint(binding::AbstractDict) =
    binding["status"] == "matched" ? binding["recorded_case_sha256"] :
    binding["status"] == "mismatch" ? binding["case_sha256"] : nothing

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
A generation-cost objective that is reported and cannot be recomputed is passed
to `skip` as an unassessed row.
"""
function _check_reported_objective(net::Dict{String,Any}, result::AbstractDict,
                                   findings::Vector{Finding};
                                   tolerances=_solution_tolerances(), skip=Returns(nothing))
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
        # A result that reports no value makes no claim to compare.
        get(result, "objective", nothing) === nothing ||
            skip("objective_value", "unreadable_objective", "objective")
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
                skip("objective_value", "unmatched_cost", "$key '$id'")
                return out
            end
            for (idx, (rkey, _, _)) in enumerate(coils)
                p = _evidence(get(_record(_record(res, string(id)), rkey), pfield, nothing))
                c = _evidence(cost[idx])
                if !isfinite(p) || !isfinite(c)
                    out["reason"] = "$key '$id' coil '$rkey' reports no finite $pfield or cost"
                    skip("objective_value", isfinite(c) ? "missing_device_current_or_power" : "unmatched_cost",
                         "$key '$id' coil '$rkey'")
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

# ── check records ────────────────────────────────────────────────────────────

# The checks of `solution_check`, each with the Finding codes that fail it and
# those that leave it indeterminate. The equation checks are summarized from
# their residual tables instead. A failing Finding that no record names is
# collected under `other`, so that none is lost.
const _SOL_FINDING_CHECKS = (
    ("declared_bounds_and_ratings",
        ("E.SOL.VOLT_VIOLATION", "E.SOL.ANGLE_VIOLATION", "E.SOL.THERMAL_VIOLATION",
         "E.SOL.GEN_VIOLATION", "E.SOL.IBR_VIOLATION", "E.SOL.IBR_Q_VIOLATION",
         "E.SOL.IBR_MINIMUM_PF", "E.SOL.DC_VOLT_VIOLATION", "E.SOL.DC_THERMAL_VIOLATION",
         "E.SOL.VOLTAGE_FLOOR_VIOLATION"),
        ("W.SOL.LIMIT_UNASSESSED", "W.SOL.VUF_UNDEFINED", "W.SOL.IBR_MINIMUM_PF_UNASSESSED")),
    ("source_and_ground_references", ("E.SOL.REFERENCE_VIOLATION",), ()),
    ("result_consistency",
        ("E.SOL.PHASOR_INCONSISTENT", "E.SOL.CURRENT_MAGNITUDE_INCONSISTENT", "E.SOL.NAN_IN_RESULT"),
        ("W.SOL.INCOMPLETE_RESULT", "W.SOL.RECORD_NOT_IN_CASE")),
    ("load_setpoints_and_models",
        ("E.SOL.LOAD_RESIDUAL", "E.SOL.LOAD_MODEL_RESIDUAL", "E.SOL.IBR_PF_DEVIATION",
         "E.SOL.IBR_VOLT_VAR_DEVIATION"), ()),
    ("aggregate_power_balance", ("E.SOL.POWER_BALANCE", "E.SOL.NEG_LOSS"), ()),
    ("dc_network",
        ("E.SOL.DC_OHM_RESIDUAL", "E.SOL.DC_LOSS_SHARE_MISMATCH", "E.SOL.DC_VSET_RESIDUAL",
         "E.SOL.DC_CONVERTER_BALANCE"), ()),
)

const _SOL_EQUATION_CHECKS = (
    ("terminal_kcl", "nodal_balance", "terminal balances"),
    ("ideal_connections", "ideal_connections", "ideal connections"),
    ("open_switches", "open_switches", "open switch conductors"),
    ("line_end_currents", "line_currents", "line end currents"),
    ("transformer_winding_currents", "transformer_currents", "transformer winding currents"),
    ("derived_currents", "derived_currents", "derived currents"),
    ("device_power", "device_power", "reported powers"),
)

const _SOL_OBJECTIVE_CODES = ("E.SOL.OBJECTIVE_MISMATCH",)

# What each reason for an unassessed row means, for the Finding's message.
const _UNASSESSED_ROW_TEXT = Dict(
    "evaluation_error" => "evaluating the check raised an error",
    "voltages_do_not_resolve_current" =>
        "the residual is not small against the current there, but an error in the last digits of the " *
        "reported voltages could explain it, because an impedance there is very low",
    "power_not_resolved" =>
        "the power of the coil is off by less than solution.load_residual_abs, which would fail it, but by " *
        "more than a solved result leaves (solution.power_resolution_W)",
    "custom_injection_current_not_reported" =>
        "the result records devices of a custom formulation (custom_injection) without the " *
        "terminals they connect to or their currents",
    "undeclared_terminal" => "an element connects to a terminal its bus does not declare",
    "unpaired_switch_conductor" => "the switch names a conductor on one side only",
    "unmatched_load_setpoint" => "the load has more setpoint entries than coils",
    "line_primitive_unavailable" =>
        "the case gives the line no admittance (no usable impedance, or an ideal conductor), so " *
        "the voltages do not determine its current",
    "transformer_needs_ideal_coupling" =>
        "the transformer's leakage impedance is zero or too small for the voltages to determine a " *
        "winding current",
    "transformer_record_unreadable" => "the transformer's equations cannot be read from the case",
    "unsupported_device_geometry" => "the checker does not know the device's connection",
    "unsupported_source_configuration" => "the checker does not know the source's connection",
    "incomplete_source_setpoint" => "the source declares no magnitude or angle for the terminal",
    "missing_voltage" => "the result has no voltage for a terminal",
    "missing_device_current" => "the result has no current for a device coil",
    "missing_device_current_or_power" => "the result has no current or power for a device coil",
    "missing_line_current" => "the result has no current for a line end",
    "missing_switch_current" => "the result has no current for a switch conductor",
    "missing_earth_current" => "the result has no earth current for an earthed terminal",
    "missing_winding_current" => "the result has no current for a transformer winding",
    "missing_dc_port_current" => "the result has no DC port current for a converter",
    "missing_dc_setpoint" => "the case gives the DC voltage master no usable setpoint",
    "missing_transformer_tap" =>
        "the result reports no tap, and the case's is outside its range or cannot be tested",
    "invalid_transformer_tap" => "the result reports a tap that is not a positive number",
    "missing_load_nominal_voltage" => "the voltage-dependent load has no v_nom",
    "load_model_not_evaluated" => "the load model is unknown, its setpoint is not a number, or it is undefined at the reported voltage",
    "invalid_power_factor" => "the control profile's constant power factor is invalid",
    "invalid_minimum_power_factor" => "the minimum power-factor request is invalid",
    "unresolved_control_profile" => "the IBR names a control profile the case does not have",
    "volt_watt_cap_unavailable" => "the cap of the declared Volt-watt law cannot be evaluated",
    "control_law_not_modeled" => "the control profile declares a law that no solver models",
    "volt_var_law_unavailable" => "the declared Volt-var law cannot be evaluated",
    "undefined_power_balance" => "a term of the power balance is not a number",
    "unreadable_objective" => "the reported objective is not a finite number",
    "unmatched_cost" => "a cost in the case cannot be matched to a coil",
    "unusable_limit" =>
        "a declared limit is not a number, is NaN, or is infinite in the direction no value satisfies",
    "unreadable_case_record" => "a record of the case is not a dictionary, or its bus or terminals are not names",
    "malformed_result_value" => "the result has something other than a number or a record there",
    "unreadable_derived_value" => "the reported value is not a finite number",
    "voltage_floor_unreadable" => "the recorded study floor has no finite value or no voltage to compare",
    "undefined_nominal_angle" => "the bus gives no finite nominal angle for the phase pair",
    "unusable_dc_resistance" => "the resistance of a DC conductor is not a finite number")

"""
    _unassessed_rows!(out, skipped, findings)

Collect every applicable row that no check assessed: those of the equation
residuals and those in `skipped`, as `(check id, reason, location)`. Writes
`out["unassessed_rows"]`, one entry per reason with its row count and, for each
check, the count and the first locations in sorted order; and raises one
`W.SOL.CHECK_UNASSESSED` per reason with the same entry as its detail.
"""
function _unassessed_rows!(out, skipped, findings)
    by_reason = Dict{String,Dict{String,Any}}()      # reason => check id => its rows
    add!(check, reason, n, rows, err=nothing) = get!(Dict{String,Any}, by_reason, reason)[check] =
        (e = Dict{String,Any}("n_rows" => n, "rows" => _capped_rows(rows));
         err === nothing || (e["error"] = err); e)
    for (check, key, _) in _SOL_EQUATION_CHECKS
        summary = get(get(out, "equation_residuals", Dict()), key, Dict{String,Any}())
        for (reason, n) in get(summary, "unassessed_by_reason", Dict{String,Int}())
            reason in _RESID_INAPPLICABLE_REASONS ||
                add!(check, reason, n, summary["unassessed_rows"][reason], get(summary, "error", nothing))
        end
    end
    for key in unique((check, reason) for (check, reason, _) in skipped)
        rows = unique(loc for (check, reason, loc) in skipped if (check, reason) == key)
        add!(key..., length(rows), rows)
    end
    entries = [Dict{String,Any}("reason" => reason, "checks" => checks,
                                "n_rows" => sum(c["n_rows"] for c in values(checks)))
               for (reason, checks) in sort!(collect(by_reason); by=first)]
    out["unassessed_rows"] = entries
    for entry in entries
        checks = sort!(collect(entry["checks"]); by=first)
        first_check = last(first(checks))
        err = get(first_check, "error", nothing)
        push!(findings, Finding(WARNING, "W.SOL.CHECK_UNASSESSED", :solution, :network, nothing,
            "$(entry["n_rows"]) row(s) of $(join(first.(checks), ", ")) were not assessed: " *
            get(_UNASSESSED_ROW_TEXT, entry["reason"], replace(entry["reason"], '_' => ' ')) *
            (err === nothing ? "" : " ($err)") *
            ". First: $(first(first_check["rows"])). The result is not shown to satisfy them.",
            deepcopy(entry)))
    end
    return entries
end

# Dimensions no check of this report covers.
const _SOL_NOT_COVERED = ["independent_loss_reconstruction", "complete_limit_coverage",
    "stationarity", "global_optimality"]

function _check_record(id, category; applicability="applicable", outcome, reason=nothing,
                       rows_assessed=nothing, rows_expected=nothing, worst=nothing,
                       finding_codes=String[])
    Dict{String,Any}("id" => id, "category" => category, "applicability" => applicability,
        "outcome" => outcome, "reason" => reason, "rows_assessed" => rows_assessed,
        "rows_expected" => rows_expected, "worst" => worst,
        "finding_codes" => sort!(unique!(collect(String, finding_codes))))
end

function _worst_of(summary)
    rows = get(summary, "worst", Any[])
    isempty(rows) && return nothing
    w = rows[1]
    Dict{String,Any}("location" => w["location"], "residual" => w["residual"],
        "unit" => w["unit"], "tolerance" => w["tolerance"],
        "tolerance_ratio" => w["tolerance_ratio"])
end

function _equation_record(id, summary, noun)
    status = get(summary, "status", "not_assessed")
    expected = get(summary, "n_rows", nothing); assessed = get(summary, "n_assessed", nothing)
    reason = get(summary, "reason", nothing)
    unassessed = get(summary, "unassessed_by_reason", Dict{String,Int}())
    if reason === nothing && !isempty(unassessed)
        reason = join(("$v not assessed: $(replace(k, '_' => ' '))" for (k, v) in sort!(collect(unassessed))), "; ")
    end
    common = (; reason, rows_assessed=assessed, rows_expected=expected, worst=_worst_of(summary))
    status == "disabled" && return _check_record(id, "feasibility"; applicability="disabled",
        outcome="not_assessed", reason)
    status == "not_applicable" && return _check_record(id, "feasibility";
        applicability="not_applicable", outcome="not_assessed",
        reason=something(reason, "the case has no $noun"))
    codes = status == "failed" ? [_EQUATION_CODES[id]] : String[]
    get(summary, "n_unassessed", 0) > 0 && push!(codes, "W.SOL.CHECK_UNASSESSED")
    outcome = status == "failed" ? "failed" :
              get(summary, "n_unassessed", 0) > 0 ? "indeterminate" :
              status == "passed" ? "passed" : "not_assessed"
    _check_record(id, "feasibility"; outcome, common..., finding_codes=codes)
end

const _EQUATION_CODES = Dict("terminal_kcl" => "E.SOL.KCL_RESIDUAL",
    "ideal_connections" => "E.SOL.CONNECTION_VOLTAGE_RESIDUAL",
    "open_switches" => "E.SOL.OPEN_SWITCH_CURRENT",
    "line_end_currents" => "E.SOL.BRANCH_CURRENT_RESIDUAL",
    "transformer_winding_currents" => "E.SOL.BRANCH_CURRENT_RESIDUAL",
    "derived_currents" => "E.SOL.BRANCH_CURRENT_RESIDUAL",
    "device_power" => "E.SOL.DEVICE_POWER_RESIDUAL")

"""
    _finalize_solution_checks!(out, findings, solver_feasible; candidate=true)

Build one record per check of `solution_check` (`out["checks"]`) and derive
from them the feasibility status, the failing codes and the coverage. A
record has an `id`, a `category` (`feasibility` or `objective`), an
`applicability` (`applicable`, `not_applicable`, `disabled`), an `outcome`
(`passed`, `failed`, `indeterminate`, `not_assessed`), a `reason`, the rows
assessed and expected, the worst row and the failing Finding codes.

The feasibility status is `failed` when a feasibility check failed, else
`indeterminate` when one is indeterminate (a row or limit that applies was not
assessed, for whatever reason), else `checks_passed`. A row with nothing to
compare by construction (`_RESID_INAPPLICABLE_REASONS`, a derived total the
result does not supply) and a check disabled by configuration leave it alone.
The objective check does not enter it.
"""
# For each Finding-based check: whether the case gives it anything to check,
# and the result fields it reads (a missing one leaves it indeterminate).
function _finding_check_scope(id, net)
    has(key) = (block = get(net, key, nothing); block isa AbstractDict && !isempty(block))
    grounded = any(b -> b isa AbstractDict && !isempty(get(b, "perfectly_grounded_terminals", Any[])),
                   values(get(net, "bus", Dict())))
    id == "declared_bounds_and_ratings" && return (true, ("bus.", "line.", "switch.", "generator.",
        "ibr.", "transformer.", "dc_bus.", "dc_branch."))
    id == "source_and_ground_references" && return (has("voltage_source") || grounded, ("bus.",))
    id == "result_consistency" && return (true, ())
    id == "load_setpoints_and_models" && return (has("load") || has("ibr"), ("load.", "ibr."))
    id == "aggregate_power_balance" && return (any(has, ("load", "generator", "ibr", "voltage_source")), ())
    id == "dc_network" && return (has("dc_bus") || has("dc_branch"), ("dc_bus.", "dc_branch."))
    return (true, ())
end

function _finalize_solution_checks!(out, findings, solver_feasible; candidate::Bool=true,
                                    net::AbstractDict=Dict{String,Any}())
    sol = [f for f in findings if f.section == :solution]
    records = Dict{String,Any}[]
    if !candidate
        for (id, _, _) in _SOL_FINDING_CHECKS
            push!(records, _check_record(id, "feasibility"; outcome="not_assessed",
                reason="no primal candidate is available"))
        end
        for (id, _, _) in _SOL_EQUATION_CHECKS
            push!(records, _check_record(id, "feasibility"; outcome="not_assessed",
                reason="no primal candidate is available"))
        end
    else
        named = Set{String}(_SOL_OBJECTIVE_CODES)
        missing = get(out, "missing_result_fields", String[])
        unassessed(id) = [(e["reason"], e["checks"][id]["n_rows"])
                          for e in get(out, "unassessed_rows", Any[]) if haskey(e["checks"], id)]
        for (id, fail_codes, open_codes) in _SOL_FINDING_CHECKS
            union!(named, fail_codes); union!(named, open_codes)
            applies, reads = _finding_check_scope(id, net)
            failing = [f.code for f in sol if f.code in fail_codes && _fails_verification(f)]
            open = String[f.code for f in sol if f.code in open_codes]
            absent = [m for m in missing if any(p -> startswith(m, p), reads)]
            rows = unassessed(id)
            if !applies && isempty(failing) && isempty(rows)
                push!(records, _check_record(id, "feasibility"; applicability="not_applicable",
                    outcome="not_assessed", reason="the case has nothing for this check"))
                continue
            end
            reasons = String[]
            isempty(open) || push!(reasons, "raised: " * join(sort!(unique!(open)), ", "))
            for (reason, n) in rows
                push!(reasons, "$n not assessed: $(replace(reason, '_' => ' '))")
                push!(open, "W.SOL.CHECK_UNASSESSED")
            end
            isempty(absent) || push!(reasons, "$(length(absent)) result field(s) it reads are missing")
            not_assessed = nothing
            if id == "aggregate_power_balance" && get(out, "power_balance_assessed", true) === false
                unsupplied = get(out, "derived_not_supplied", String[])
                if isempty(reasons) && !isempty(unsupplied) &&
                        !any(m -> any(startswith(m, f * ".") for f in
                            ("load", "generator", "ibr", "voltage_source", "dc_bus", "dc_branch")), missing)
                    # Only derived totals are absent: nothing about the
                    # operating point is missing, the comparison just has
                    # nothing to compare. Kirchhoff's law is checked per terminal.
                    not_assessed = "the result does not supply the derived totals it compares " *
                                   "(" * join(unsupplied, ", ") * ")"
                else
                    push!(reasons, "the active-power balance was not assessed: a device, " *
                                   "capacitor, loss or DC term, or the voltage at a " *
                                   "shunt, is missing from the result")
                end
            end
            outcome = !isempty(failing) ? "failed" : !isempty(reasons) ? "indeterminate" :
                      not_assessed !== nothing ? "not_assessed" : "passed"
            not_assessed !== nothing && isempty(reasons) && push!(reasons, not_assessed)
            push!(records, _check_record(id, "feasibility"; outcome,
                reason=isempty(reasons) ? nothing : join(reasons, "; "),
                finding_codes=vcat(failing, open)))
        end
        residuals = get(out, "equation_residuals", Dict{String,Any}())
        for (id, key, noun) in _SOL_EQUATION_CHECKS
            union!(named, (_EQUATION_CODES[id],))
            push!(records, _equation_record(id, get(residuals, key, Dict{String,Any}()), noun))
        end
        # The solver's own status enters only when it disclaims the point.
        disclaimer = [f for f in sol if f.code == "W.SOL.STATUS_NOT_A_SOLUTION"]
        isempty(disclaimer) || push!(records, _check_record("solver_status", "feasibility";
            outcome="indeterminate", finding_codes=[f.code for f in disclaimer],
            reason="the result says that its point is not a solution: " *
                   join((f.detail["statement"] for f in disclaimer), ", ")))
        other = [f.code for f in sol if !(f.code in named) && _fails_verification(f)]
        isempty(other) || push!(records, _check_record("other", "feasibility";
            outcome="failed", reason="failing Findings outside the named checks",
            finding_codes=other))
        objective = get(out, "objective_check", Dict{String,Any}("status" => "not_assessed"))
        open_objective = !isempty(unassessed("objective_value"))
        push!(records, _check_record("objective_value", "objective";
            outcome=open_objective ? "indeterminate" : get(objective, "status", "not_assessed"),
            reason=get(objective, "reason", nothing),
            worst=haskey(objective, "difference") ? Dict{String,Any}(
                "location" => "objective", "residual" => objective["difference"],
                "unit" => "objective units", "tolerance" => objective["tolerance"],
                "tolerance_ratio" => objective["difference"] / objective["tolerance"]) : nothing,
            finding_codes=vcat([f.code for f in sol if f.code in _SOL_OBJECTIVE_CODES],
                               open_objective ? ["W.SOL.CHECK_UNASSESSED"] : String[])))
    end
    out["checks"] = records

    feas = [r for r in records if r["category"] == "feasibility"]
    failed = any(r -> r["outcome"] == "failed", feas)
    indeterminate = !candidate || any(r -> r["outcome"] == "indeterminate", feas)
    out["verification_status"] = failed ? "failed" : indeterminate ? "indeterminate" : "checks_passed"
    failing = [f for f in sol if _fails_verification(f) && !(f.code in _SOL_OBJECTIVE_CODES)]
    out["failing_codes"] = sort!(unique!([f.code for f in failing]))
    out["n_failing_findings"] = length(failing)
    # Compatibility flag: only the assessed checks, never a full physics certificate.
    out["feasible"] = solver_feasible && out["verification_status"] == "checks_passed"

    coverage = Dict{String,Any}("assessed" => String[], "partial" => String[],
        "unassessed" => String[], "disabled" => String[], "not_applicable" => String[])
    for r in records
        partly = r["outcome"] == "indeterminate" ||
            (r["rows_expected"] isa Integer && r["rows_assessed"] isa Integer &&
             r["rows_assessed"] < r["rows_expected"])
        key = r["applicability"] == "disabled" ? "disabled" :
              r["applicability"] == "not_applicable" ? "not_applicable" :
              r["outcome"] == "not_assessed" ? "unassessed" :
              partly ? "partial" : "assessed"
        push!(coverage[key], r["id"])
    end
    append!(coverage["unassessed"], _SOL_NOT_COVERED)
    out["coverage"] = coverage
    out["unassessed_dimensions"] = vcat(coverage["partial"], coverage["unassessed"],
                                        coverage["disabled"])
    return out
end

# ── optimality evidence ──────────────────────────────────────────────────────

_json_number(x) = x isa Real && !(x isa Bool) && isfinite(x) ? Float64(x) : nothing

"""
    _optimality_evidence(result, optimization, findings; tolerances) -> Dict

Summarize the evidence of optimality that a result carries, by tier:

- `none`: the result has no optimization profile.
- `local_screens`: active-set and multiplier screens of the solve.
- `estimated_bound`: a usable global lower bound whose producer reports
  `rigor = "estimate"`.
- `producer_verified_bound`: a usable global lower bound whose producer reports
  `rigor = "verified"`. The profiler does not re-derive the bound.

The bound is read from `result["global_bound"]` (`solve_opf(...;
global_bound=true)`). Before it is used, the profiler checks what it can
from the result (`reader_checks`): that the block names the case being profiled,
that its solver objective and candidate objective are this result's
objective, and that its gap is its candidate objective minus its lower bound.
A block that fails or lacks one of these is `rejected`. A usable bound has
the outcome `closed` (gap within tolerance), `open`, or `above_candidate`: a
lower bound above the candidate's objective, which, if the bound is valid,
means the candidate is not feasible for the stored model. No tier is a
certificate: the candidate is not proved feasible.
"""
function _optimality_evidence(result::AbstractDict, optimization::AbstractDict,
                              findings::Vector{Finding};
                              tolerances=_solution_tolerances(),
                              profiled_case::Union{AbstractString,Nothing}=nothing)
    out = Dict{String,Any}("tier" => get(optimization, "available", false) === true ?
                                     "local_screens" : "none",
                           "global_bound" => nothing)

    # Multiplier screens of the solve (scalar inequality rows).
    n_wrong = get(optimization, "n_dual_sign_violations", nothing)
    gap_rel = get(optimization, "complementarity_gap_relative", nothing)
    n_rows = get(optimization, "n_multiplier_rows_screened", nothing)
    out["multipliers"] = Dict{String,Any}(
        "has_duals" => get(optimization, "has_duals", nothing),
        "n_rows_screened" => n_rows,
        "n_dual_sign_violations" => n_wrong,
        "complementarity_gap" => _json_number(get(optimization, "complementarity_gap", nothing)),
        "complementarity_gap_relative" => _json_number(gap_rel),
        "complementarity_normalization" =>
            "sum over the screened rows of |multiplier * slack|, the slack taken on the side " *
            "the multiplier's sign selects, divided by the magnitude of the objective",
        "complementarity_rtol" => tolerances["complementarity_rtol"],
        "strict_complementarity" => get(optimization, "strict_complementarity", nothing),
        "stationarity" => "not_assessed")
    if n_wrong isa Integer && n_wrong > 0
        push!(findings, Finding(WARNING, "W.SOL.MULTIPLIER_SIGN", :solution, :network, nothing,
            "$n_wrong inequality multiplier(s) have the sign that contradicts their " *
            "row: the point is not a KKT point of the model with these multipliers.",
            Dict{String,Any}("n_dual_sign_violations" => n_wrong, "n_rows_screened" => n_rows)))
    end
    if gap_rel isa Real && gap_rel > tolerances["complementarity_rtol"]
        push!(findings, Finding(INFO, "I.SOL.MULTIPLIER_COMPLEMENTARITY", :solution, :network, nothing,
            "The sum of |multiplier × slack| over the $(something(n_rows, "screened")) " *
            "inequality rows with a multiplier is $(round(100 * gap_rel; sigdigits=3)) % " *
            "of the objective's magnitude, above the $(100 * tolerances["complementarity_rtol"]) % " *
            "threshold. This measures complementarity only. Stationarity is not " *
            "checked, so it does not bound the error of the duals or of a bound read from them.",
            Dict{String,Any}("complementarity_gap_relative" => gap_rel,
                "complementarity_gap" => get(optimization, "complementarity_gap", nothing),
                "n_rows_screened" => n_rows,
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
            string(get(f, "message", "")),
            detail isa AbstractDict ? Dict{String,Any}(string(k) => v for (k, v) in detail) : nothing))
    end
    status = get(gb, "status", nothing); rigor = get(gb, "rigor", nothing)
    lower = _json_number(get(gb, "lower_bound", nothing))
    gap = _json_number(get(gb, "candidate_gap", nothing))
    gap_relative = _json_number(get(gb, "candidate_gap_relative", nothing))
    candidate = _json_number(get(gb, "candidate_objective", nothing))
    solver_objective = _json_number(get(gb, "solver_objective", nothing))
    diagnostics = get(gb, "diagnostics", Dict())
    diagnostics isa AbstractDict || (diagnostics = Dict())
    reported = _evidence(get(result, "objective", nothing))
    objective_tol(x...) = tolerances["objective_abs"] +
        tolerances["objective_rtol"] * maximum(abs, x; init=0.0)

    # What the reader can check from the result alone.
    checks = Dict{String,Any}()
    # The bound must be for the case being profiled, not merely for the case
    # the result says it was solved on: both hashes in the result could
    # describe another case. `profiled_case` is that case's fingerprint under
    # the method of the result, or `nothing` where the result is unbound.
    block_case = get(gb, "case_sha256", nothing)
    checks["case_identity"] = !(block_case isa AbstractString) || profiled_case === nothing ? "missing" :
        block_case == profiled_case ? "passed" : "failed"
    checks["objective_identity"] = solver_objective === nothing || candidate === nothing ||
            !isfinite(reported) ? "missing" :
        abs(solver_objective - reported) <= objective_tol(reported, solver_objective) &&
        abs(candidate - reported) <= objective_tol(reported, candidate) ? "passed" : "failed"
    # The ratio may be missing (an objective near zero has none). One written
    # before the scale became max(|f|, |LB|) is relative to |f|, and as good.
    ratio_ok(scale) = !iszero(scale) &&
        abs(gap_relative - gap / scale) <= tolerances["objective_rtol"] * (1 + abs(gap_relative))
    checks["gap_arithmetic"] = status != "bounded" ? "not_applicable" :
        lower === nothing || gap === nothing || candidate === nothing ? "missing" :
        abs(gap - (candidate - lower)) <= objective_tol(candidate, lower) &&
        (gap_relative === nothing || iszero(_global_gap_scale(candidate, lower)) ||
         ratio_ok(_global_gap_scale(candidate, lower)) || ratio_ok(abs(candidate))) ?
            "passed" : "failed"

    gap_atol = tolerances["global_gap_abs"]
    gap_tol = candidate === nothing || lower === nothing ? nothing :
        _global_gap_tolerance(candidate, lower; atol=gap_atol, rtol=tolerances["global_gap_rtol"])
    # Reported with this configuration's absolute tolerance, not the producer's.
    gap_relative = gap === nothing || gap_tol === nothing ? nothing :
        _global_gap_relative(gap, candidate, lower; atol=gap_atol)
    outcome = status != "bounded" || lower === nothing ? "not_bounded" :
        any(v -> v in ("failed", "missing"), values(checks)) ? "rejected" :
        gap < -gap_tol ? "above_candidate" : gap <= gap_tol ? "closed" : "open"
    summary = Dict{String,Any}(
        "status" => status, "producer_rigor" => rigor, "reason" => get(gb, "reason", nothing),
        "lower_bound" => lower, "candidate_objective" => candidate,
        "solver_objective" => solver_objective, "candidate_gap" => gap,
        "candidate_gap_relative" => gap_relative,
        "min_reduced_eigenvalue" => _json_number(get(gb, "min_reduced_eigenvalue", nothing)),
        "bound_source" => get(diagnostics, "bound_source", nothing),
        "max_candidate_violation" => _json_number(get(diagnostics, "max_candidate_violation", nothing)),
        "reader_checks" => checks, "outcome" => outcome,
        "gap_closed" => outcome in ("closed", "open") ? outcome == "closed" : nothing,
        "gap_box_fraction" => _json_number(get(diagnostics, "gap_box_fraction", nothing)),
        "gap_rtol" => tolerances["global_gap_rtol"], "gap_atol" => gap_atol, "gap_tolerance" => gap_tol)
    out["global_bound"] = summary

    if outcome == "rejected"
        bad = sort!([k for (k, v) in checks if v in ("failed", "missing")])
        push!(findings, Finding(WARNING, "W.SOL.GLOBAL_BOUND_REJECTED", :solution, :network, nothing,
            "The supplied global lower bound is not used: it does not pass the checks the " *
            "profiler can make against this result (" *
            join(("$k $(checks[k])" for k in bad), ", ") * ").",
            Dict{String,Any}("reader_checks" => checks)))
    elseif outcome == "above_candidate"
        push!(findings, Finding(WARNING, "W.SOL.GLOBAL_BOUND_ABOVE_CANDIDATE", :solution, :network, nothing,
            "The supplied lower bound $lower exceeds the candidate's objective $candidate by " *
            "$(-gap), more than the tolerance $gap_tol. If the bound is valid, no feasible " *
            "point is as cheap as the candidate, so the candidate is not feasible for the " *
            "stored model. The bound's rigor ($(rigor)) is as its producer reports it; the " *
            "profiler did not re-derive it.",
            Dict{String,Any}("lower_bound" => lower, "candidate_objective" => candidate,
                "candidate_gap" => gap, "producer_rigor" => rigor, "gap_tolerance" => gap_tol)))
    elseif outcome in ("closed", "open")
        out["tier"] = rigor == "verified" ? "producer_verified_bound" : "estimated_bound"
        relative_text = gap_relative === nothing ? "" :
            " ($(round(100 * gap_relative; sigdigits=3)) % of the larger of the two " *
            "in magnitude)"
        push!(findings, Finding(INFO, "I.SOL.GLOBAL_BOUND", :solution, :network, nothing,
            "Global lower bound $lower, rigor '$(rigor)' as reported by its producer: no " *
            "feasible point is cheaper than the candidate's objective by more than " *
            "$(max(gap, 0.0))$relative_text. " *
            (outcome == "closed" ? "The gap is within tolerance. " :
                "The gap is open: these multipliers do not show the candidate to be global. ") *
            "The candidate is not proved feasible, so this is not a certificate of optimality.",
            Dict{String,Any}("tier" => out["tier"], "producer_rigor" => rigor,
                "lower_bound" => lower, "outcome" => outcome, "reader_checks" => checks,
                "candidate_gap" => gap, "candidate_gap_relative" => gap_relative,
                "gap_tolerance" => gap_tol)))
    end
    return out
end

# ── verdict ──────────────────────────────────────────────────────────────────

"""
    _solution_verdict(solution, optimality, binding, findings) -> Dict

The first thing to read in a solution report. `checks` holds one record per
check (see `_finalize_solution_checks!`); `feasibility`, `objective` and the
coverage are derived from them. `status` is `failed` when the feasibility or
the objective check failed, `indeterminate` when either is, and
`checks_passed` otherwise. `headline` gives the messages of the first failing
Findings, the physical consequence first.
"""
function _solution_verdict(solution::AbstractDict, optimality::AbstractDict,
                           binding::AbstractDict, findings::Vector{Finding}=Finding[];
                           operability::Union{AbstractDict,Nothing}=nothing)
    feasibility_status = get(solution, "verification_status", "indeterminate")
    records = get(solution, "checks", Dict{String,Any}[])
    coverage = get(solution, "coverage", Dict{String,Any}("assessed" => String[],
        "partial" => String[], "unassessed" => copy(_SOL_NOT_COVERED),
        "disabled" => String[], "not_applicable" => String[]))
    if operability !== nothing
        # Reported beside feasibility, never part of it: copies, so the
        # solution section keeps its own records and coverage.
        record = _operability_record(operability, findings)
        records = vcat(records, [record])
        coverage = Dict{String,Any}(k => copy(v) for (k, v) in coverage)
        push!(coverage[record["applicability"] == "not_applicable" ? "not_applicable" :
                       record["outcome"] == "indeterminate" ? "partial" : "assessed"], "operability")
    end
    objective = Dict{String,Any}(get(solution, "objective_check",
                                     Dict{String,Any}("status" => "not_assessed")))
    objective_status = get(objective, "status", "not_assessed")
    status = feasibility_status == "failed" || objective_status == "failed" ? "failed" :
             feasibility_status == "indeterminate" ||
             any(r -> r["id"] == "objective_value" && r["outcome"] == "indeterminate", records) ?
             "indeterminate" : "checks_passed"

    failing = [f for f in findings if f.section == :solution && _fails_verification(f)]
    sort!(failing; by=f -> f.severity == ERROR ? 0 : 1)
    headline = String[f.message for f in failing[1:min(end, 3)]]

    rows_text = String[]
    for r in records
        expected = r["rows_expected"]; assessed = r["rows_assessed"]
        (expected isa Integer && assessed isa Integer && expected > 0) || continue
        noun = Dict(_SOL_EQUATION_CHECKS[i][1] => _SOL_EQUATION_CHECKS[i][3]
                    for i in eachindex(_SOL_EQUATION_CHECKS))[r["id"]]
        push!(rows_text, "$assessed of $expected $noun assessed")
    end
    n_disabled = count(r -> r["category"] == "feasibility" && r["applicability"] == "disabled", records)
    disabled_text = n_disabled == 0 ? "" : " ($n_disabled check$(n_disabled == 1 ? "" : "s") disabled)"
    feasibility_text = feasibility_status == "checks_passed" ? "Primal feasibility: all assessed checks pass$disabled_text" :
        feasibility_status == "failed" ? "Primal feasibility: checks fail (" *
            join(get(solution, "failing_codes", String[]), ", ") * ")" :
        "Primal feasibility: indeterminate (" * join([r["id"] for r in records
            if r["category"] == "feasibility" && r["outcome"] == "indeterminate"], ", ") * ")"
    objective_text = "objective: " * replace(objective_status, "_" => " ")
    tier = optimality["tier"]; gb = optimality["global_bound"]
    optimality_text = "optimality evidence: " * replace(tier, "_" => " ") *
        (gb === nothing ? "" : " (global bound $(gb["outcome"]))")
    binding_text = "case binding: " * binding["status"]
    operability_text = operability === nothing ? "" :
        "; operability: " * (operability["status"] == "evaluated" ?
            replace(operability["tier"], "_" => " ") *
            (operability["regular"] === false ? " (Jacobian singular)" :
             _operability_excluded(operability) ? " (outside the certified region)" :
             operability["near_singular"] === true ? " (near singular)" : "") :
            replace(operability["status"], "_" => " "))
    summary = "$feasibility_text; $objective_text; $optimality_text; $binding_text$operability_text." *
        (isempty(rows_text) ? "" : " " * join(rows_text, "; ") * ".")
    verdict = Dict{String,Any}(
        "status" => status,
        "summary" => summary,
        "headline" => headline,
        "solver_claim" => Dict{String,Any}(
            "termination_status" => get(solution, "termination_status", "UNKNOWN"),
            "primal_status" => get(solution, "primal_status", nothing),
            "claimed_feasible" => get(solution, "solver_claimed_feasible", nothing)),
        "checks" => records,
        "feasibility" => Dict{String,Any}(
            "status" => feasibility_status,
            "failing_codes" => get(solution, "failing_codes", String[]),
            "n_failing_findings" => get(solution, "n_failing_findings", 0)),
        "objective" => objective,
        "optimality" => optimality,
        "case_binding" => binding,
        "coverage" => coverage,
        "tolerances" => get(solution, "tolerances", _solution_tolerances()),
    )
    operability === nothing || (verdict["operability"] = operability)
    verdict
end

# The verdict's check record for the operability block (category
# `operability`, outside the feasibility status).
function _operability_record(op::AbstractDict, findings::Vector{Finding})
    codes = [f.code for f in findings if f.section == :operability]
    status = op["status"]
    status == "not_applicable" && return _check_record("operability", "operability";
        applicability="not_applicable", outcome="not_assessed", reason=op["reason"],
        finding_codes=codes)
    status == "indeterminate" && return _check_record("operability", "operability";
        outcome="indeterminate", reason=op["reason"], finding_codes=codes)
    op["regular"] === true || return _check_record("operability", "operability";
        outcome="failed", finding_codes=codes,
        reason="the Jacobian of the frozen-dispatch equations is singular at the solved point")
    # A regular point that the certificate places outside every region holding
    # the no-load-connected solution is another solution: not a pass.
    _operability_excluded(op) && return _check_record("operability", "operability";
        outcome="failed", finding_codes=codes,
        reason="the solved point lies outside the region that holds the solution connected " *
               "to no load (W.SOL.OPERABILITY_OUTSIDE_CERTIFIED_REGION)")
    _check_record("operability", "operability"; outcome="passed", finding_codes=codes)
end

_operability_excluded(op::AbstractDict) = (c = get(op, "certificate", nothing);
    c isa AbstractDict && get(c, "outcome", nothing) == "excludes_candidate")
