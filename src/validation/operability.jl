# Post-OPF operability: local regularity of the frozen-dispatch equilibrium.
#
# The OPF voltages are the candidate. No power flow is solved: the circuit
# equations of the case with the dispatch pinned (`frozen_dispatch_equilibrium`)
# are evaluated at the candidate, and their Jacobian is factorized once.
#
# Scientific scope: PSK-000020 (multi-graph-book). A nonsingular Jacobian
# shows that the candidate is a locally isolated solution of these equations;
# it does not show that it is the high-voltage solution, nor bound the distance
# to the nose. The smallest singular value depends on the coordinates: it is
# reported in the per-unit coordinates stated in the block.

const _OPERABILITY_KNOWLEDGE_IDS = ["PSK-000020"]
const _OPERABILITY_ALL_KNOWLEDGE_IDS = ["PSK-000020", "PSK-000021"]

const _OPERABILITY_DOES_NOT_ESTABLISH = [
    "that the candidate is the high-voltage solution of the frozen-dispatch equations",
    "a distance to the nose or a load margin along any stress direction",
    "dynamic or small-signal stability",
    "behavior of controllers whose setpoints change with voltage (they are frozen at the solved point)",
]

# The `[solution.operability]` section, merged over the packaged defaults.
function _operability_config(cfg::AbstractDict=_DEFAULT_CONFIG)
    section = _config_section(cfg, "solution", "operability")
    out = Dict{String,Any}()
    for (k, v) in section
        if k in ("enabled", "certificate", "kantorovich", "limit_margins", "grid_strength",
                 "regulation_reserve")
            v isa Bool || throw(ArgumentError("invalid BMOPFTools configuration:\n  - " *
                "`solution.operability.$k` must be true or false, got $(repr(v))"))
        elseif k in ("certificate_max_coils", "kantorovich_max_size", "grid_strength_max_ibrs",
                     "grid_strength_interaction_max_ibrs")
            v isa Integer && !(v isa Bool) && v >= 0 || throw(ArgumentError("invalid BMOPFTools configuration:\n  - " *
                "`solution.operability.$k` must be an integer of at least 0, got $(repr(v))"))
        elseif k == "certificate_grid"
            v isa Integer && !(v isa Bool) && v >= 2 || throw(ArgumentError("invalid BMOPFTools configuration:\n  - " *
                "`solution.operability.$k` must be an integer of at least 2, got $(repr(v))"))
        elseif k in ("max_iterations", "n_critical_buses")
            v isa Integer && !(v isa Bool) && v >= 1 || throw(ArgumentError("invalid BMOPFTools configuration:\n  - " *
                "`solution.operability.$k` must be an integer of at least 1, got $(repr(v))"))
        elseif k == "controllers"
            v in ("droop", "frozen") || throw(ArgumentError("invalid BMOPFTools configuration:\n  - " *
                "`solution.operability.controllers` must be \"droop\" or \"frozen\", got $(repr(v))"))
        elseif k == "singular_rtol" && !(v isa Real && !(v isa Bool) && 0 < v < 1)
            throw(ArgumentError("invalid BMOPFTools configuration:\n  - " *
                "`solution.operability.singular_rtol` must lie strictly between 0 and 1, got $(repr(v))"))
        else
            v isa Real && !(v isa Bool) && isfinite(v) && v > 0 || throw(ArgumentError(
                "invalid BMOPFTools configuration:\n  - `solution.operability.$k` must be a " *
                "finite number above 0, got $(repr(v))"))
        end
        out[k] = v
    end
    out
end

_operability_enabled(cfg::AbstractDict=_DEFAULT_CONFIG) = _operability_config(cfg)["enabled"]

const _OPERABILITY_CUTOFFS = YbusCutoffs(line_z_ohm=floatmin(Float64))

# The closure the equations were built with, and what it leaves frozen.
function _operability_closure!(block, eq::FrozenDispatchEquilibrium)
    closure = get(eq.provenance, "closure", "frozen_dispatch")
    block["closure"] = closure
    if closure == "droop"
        block["does_not_establish"][end] =
            "behavior of controllers whose setpoints change with voltage, other than the " *
            "Volt-var and binding Volt-watt laws closed on the law the OPF modeled " *
            "(equilibrium.provenance.droop_laws); the others are frozen at the solved point"
    end
    block
end

# Droop laws that a droop closure had to leave frozen, by reason.
function _droop_frozen_finding!(findings, eq::FrozenDispatchEquilibrium)
    frozen = get(eq.provenance, "droop_laws_frozen", Dict{String,Any}[])
    isempty(frozen) && return
    counts = Dict{String,Int}()
    for f in frozen
        counts[f["reason"]] = get(counts, f["reason"], 0) + 1
    end
    summary = join(("$(n) × $(r)" for (r, n) in sort!(collect(counts))), ", ")
    push!(findings, Finding(INFO, "I.SOL.OPERABILITY_CONTROLLERS_FROZEN", :operability,
        :network, nothing,
        "The operability check holds $(length(frozen)) droop law(s) at their solved " *
        "setpoints instead of closing the equations on them ($summary). Its conclusions " *
        "then assume those devices do not respond to voltage.",
        Dict{String,Any}("frozen" => frozen[1:min(end, 50)], "n_frozen" => length(frozen),
                         "by_reason" => counts)))
end

# The first limit reached in each sense along each stress direction.
function _limit_margin_finding!(findings, margins)
    margins["status"] == "assessed" || return
    parts = String[]
    for d in margins["directions"], sense in ("increase", "decrease")
        r = d[sense]; r === nothing && continue
        where_ = _summary_place(r)
        push!(parts, "$(d["direction"]) $(sense): $(r["limit_kind"]) at $where_ after " *
                     "$(round(100 * r["delta"]; sigdigits=3)) %" *
                     (r["beyond_horizon"] ? " (beyond the first-order horizon: far, value unreliable)" : ""))
    end
    isempty(parts) && return
    push!(findings, Finding(INFO, "I.SOL.OPERABILITY_LIMIT_MARGIN", :operability, :network, nothing,
        "First limits reached along each stress direction, extrapolated to first order from " *
        "the solved point (not a certified margin): " * join(parts, "; ") * ".",
        Dict{String,Any}("directions" => margins["directions"])))
end

# IBRs whose short-circuit ratio is below scr_min.
# The ratio a weak-grid test reads: the interaction ratio where assessed (it
# counts the neighbors, so it is never above scr), else scr.
_effective_scr(r) = get(r, "scr_interaction", nothing) isa Real ? r["scr_interaction"] : r["scr"]

function _grid_strength_findings!(findings, strength)
    strength["status"] == "assessed" || return
    smin = strength["scr_min"]
    # One Finding per feeder section with weak units: they share its impedance,
    # so one weak connection is a property of the section, not of each unit.
    weak = Dict{String,Vector{Dict{String,Any}}}()
    for r in strength["ibrs"]
        e = _effective_scr(r)
        e === nothing || e >= smin || push!(get!(weak, something(r["section"], r["bus"]), Dict{String,Any}[]), r)
    end
    for sid in sort!(collect(keys(weak)))
        units = sort(weak[sid]; by=_effective_scr)
        w = first(units); e = _effective_scr(w)
        interaction = e !== w["scr"]
        n_section = count(r -> something(r["section"], r["bus"]) == sid, strength["ibrs"])
        xf = w["section_transformers"]
        where_ = "the feeder section of bus '$sid'" *
                 (isempty(xf) ? "" : " (transformer$(length(xf) > 1 ? "s" : "") " *
                                     join(("'$t'" for t in first(xf, 3)), ", ") *
                                     (length(xf) > 3 ? ", …" : "") * ")")
        push!(findings, Finding(WARNING, "W.SOL.OPERABILITY_WEAK_GRID", :operability, :ibr, w["ibr"],
            "$(length(units)) of $(n_section) IBR$(n_section == 1 ? "" : "s") on $where_ " *
            (length(units) == 1 ? "sees" : "see") * " a " * (interaction ? "multi-infeed " : "") *
            "short-circuit ratio below $(smin) (solution.operability.scr_min): " *
            "$(round(e; sigdigits=3)) at IBR '$(w["ibr"])'" * (length(units) == 1 ? "" : ", the lowest") *
            (interaction ? " (single-unit ratio $(round(w["scr"]; sigdigits=3)); neighbors' ratings count " *
                           "by their interaction factors)" : "") *
            ", a common screen for a weak connection; the check does not model the controls. " *
            "The ratio counts only the impedance modeled in the case.",
            Dict{String,Any}("section" => sid, "section_transformers" => xf,
                "n_weak_ibrs" => length(units), "n_section_ibrs" => n_section,
                "weak_ibrs" => [r["ibr"] for r in first(units, 20)],
                "weakest_ibr" => w["ibr"], "scr" => w["scr"],
                "scr_interaction" => get(w, "scr_interaction", nothing), "scr_min" => smin,
                "s_short_circuit_VA" => w["s_short_circuit_VA"], "s_rated_VA" => w["s_rated_VA"],
                "z_thevenin_ohm" => w["z_thevenin_ohm"], "x_over_r" => w["x_over_r"])))
    end
end

"""
    check_operability(net, result; t_index=1, config=BMOPFTools._DEFAULT_CONFIG) -> Dict{String,Any}

Check whether the solved point of `result` is a locally isolated solution of
the circuit equations of `net` with the dispatch held at its solved values.
The OPF voltages are the candidate; no power flow is solved.

The equations are those of [`BMOPFTools.frozen_dispatch_equilibrium`](@ref):
generators and IBRs become constant-power injections at their solved
setpoints, free taps are held at their solved values, loads keep their
voltage laws and the source terminals are fixed. Under
`solution.operability.controllers = "droop"` (the default), Volt-var laws, and
Volt-watt caps that bind, act on the smoothed law the OPF modeled instead of
holding their setpoints, where the law monitors the coil's own voltage
(`closure` is `droop`; laws held otherwise raise
`I.SOL.OPERABILITY_CONTROLLERS_FROZEN`). The check

1. evaluates the residual of these equations at the reported voltages, row by
   row against the nodal-balance tolerances of the `[solution]` section
   (`kcl_abs`, `kcl_rtol`, `current_residual_max_A`). A row above its
   tolerance means the result does not solve these equations, and the check
   stops as `indeterminate`;
2. factorizes the real Jacobian once (sparse LU) in per-unit coordinates
   (the classic voltage bases of the case and `s_base_VA`) and estimates its
   largest and smallest singular values by power and inverse iteration;
3. compares the smallest singular value with that of the Jacobian of the
   linear part alone (the network and the constant-impedance share of the
   loads): the ratio is 0 at a singular point such as the nose and can exceed 1
   (a low-voltage solution may show a larger ratio than the high-voltage one).
   It measures how close the Jacobian is to a singular matrix, not a distance
   in voltage or loading. In a case with a single voltage base the ratio does
   not depend on the bases;
4. names the buses that carry the singular vector of the smallest singular
   value (`critical_buses`, each with its share of the squared vector).

Returns a dict:

- `status`: `evaluated`, `not_applicable` (outside the scope; `reasons` lists
  why, as [`BMOPFTools.frozen_dispatch_scope`](@ref) does) or `indeterminate`
  (`reason` says why: missing voltages, the equations not satisfied, or a
  singular-value iteration that did not converge). Free nodes that nothing
  connects to (spare terminals) carry no equation; they are left out and
  listed in `equilibrium.isolated_nodes`. Equations that cannot be built
  give `not_applicable` with reason `equations_not_constructed`.
- `tier`: the strongest statement established at a regular point, in
  increasing order: `local_regularity` (the Jacobian is nonsingular),
  `local_uniqueness` (Kantorovich's conditions hold: a solution within
  `kantorovich.existence_radius` and no other within
  `kantorovich.uniqueness_radius`, in per unit), `no_load_connected` (the
  fixed-point certificate holds on a region around the no-load voltages that
  contains the point). Otherwise `none`. The first two are local and do not
  identify the high-voltage solution (PSK-000020); a certificate that fails is
  inconclusive (PSK-000021).
- `certificate`, `kantorovich`, `tangent`: the blocks of those stages, or
  `nothing` when they did not run (see the results reference).
- `regular`: `true`, `false` or `nothing` (not evaluated).
- `near_singular`: whether the ratio of step 3 is below
  `near_singular_ratio`.
- `residual`, `jacobian`, `critical_buses`, `equilibrium`, `thresholds`.
- `findings`: the Findings raised (`I.SOL.OPERABILITY_LOCAL_REGULARITY`,
  `W.SOL.JACOBIAN_SINGULAR`, `W.SOL.JACOBIAN_NEAR_SINGULAR`,
  `W.SOL.OPERABILITY_INDETERMINATE`, `I.SOL.OPERABILITY_NOT_APPLICABLE`).
- `knowledge_ids` and `does_not_establish`.

`regular = true` does not identify the high-voltage solution and gives no
margin to collapse: both solutions of a two-bus constant-power case are regular
below the nose (PSK-000020). The singular values are estimates in Float64: the
smallest is the norm of the Jacobian applied to a unit vector, an upper bound
on the true value, and the largest a lower bound. The thresholds come from the
`[solution.operability]` section of `config`.

[`profile_solution`](@ref) runs this check when
`solution.operability.enabled` is `true` or the result carries an
`operability` block (`solve_opf(...; operability=true)`), and reports it as
`verdict["operability"]`. It never changes the feasibility status.
"""
function check_operability(net::Dict{String,Any}, result::AbstractDict;
                           t_index::Int=1, config::AbstractDict=_DEFAULT_CONFIG)
    config === _DEFAULT_CONFIG || _check_config(config)
    findings = Finding[]
    out = _operability_evidence(net, result, findings; t_index, config)
    out["findings"] = [_finding_to_json(f) for f in findings]
    out
end

function _operability_block(; status, tier="none", regular=nothing, reason=nothing,
                            reasons=Dict{String,Any}[], thresholds=Dict{String,Any}())
    Dict{String,Any}(
        "status" => status, "tier" => tier, "closure" => "frozen_dispatch",
        "regular" => regular, "near_singular" => nothing,
        "reason" => reason, "reasons" => reasons,
        "equilibrium" => nothing, "residual" => nothing, "jacobian" => nothing,
        "critical_buses" => Dict{String,Any}[],
        "certificate" => nothing, "kantorovich" => nothing, "tangent" => nothing,
        "limit_margins" => nothing, "grid_strength" => nothing, "regulation_reserve" => nothing,
        "summary" => nothing,
        "thresholds" => thresholds,
        "knowledge_ids" => copy(_OPERABILITY_ALL_KNOWLEDGE_IDS),
        "does_not_establish" => copy(_OPERABILITY_DOES_NOT_ESTABLISH))
end

# The regulation reserve reads only the case and the result: it is reported
# whenever the result applies to the case, also when the equations are not
# satisfied.
function _operability_evidence(net::Dict{String,Any}, result::AbstractDict,
                               findings::Vector{Finding}; t_index::Int=1,
                               config::AbstractDict=_DEFAULT_CONFIG)
    block = _operability_equations_evidence(net, result, findings; t_index, config)
    opts = _operability_config(config)
    if opts["regulation_reserve"] && block["status"] != "not_applicable"
        working = is_timeseries(net) ? get_snapshot(net, t_index) : net
        block["regulation_reserve"] = _operability_regulation_reserve(working, result, opts)
        _regulation_reserve_finding!(findings, block["regulation_reserve"])
    end
    block["summary"] = _operability_summary(block)
    block
end

# The same block for a profile, where a case or result it cannot read leaves it
# indeterminate instead of ending the profile.
function _guarded_operability(net, result, findings; t_index, config)
    n = length(findings)
    try
        return _operability_evidence(net, result, findings; t_index, config)
    catch err
        err isa InterruptException && rethrow()
        resize!(findings, n)
        push!(findings, Finding(WARNING, "W.SOL.OPERABILITY_INDETERMINATE", :operability, :network, nothing,
            "The operability check raised an error, so it has no result: " *
            "$(first(sprint(showerror, err), 200)).", Dict{String,Any}("reason" => "evaluation_error")))
        block = _operability_block(; status="indeterminate", reason="evaluation_error")
        block["summary"] = _operability_summary(block)
        return block
    end
end

const _TIER_TEXT = Dict("none" => "no tier", "local_regularity" => "locally regular",
    "local_uniqueness" => "locally unique (Kantorovich)",
    "no_load_connected" => "connected to the no-load solution (certificate)")

# Where a margin record's limit sits, for messages.
function _summary_place(r)
    haskey(r, "line") && return "line $(r["line"]) $(r["terminal"]) ($(r["side"]) end)"
    haskey(r, "transformer") &&
        return "transformer $(r["transformer"]) $(r["side"]) winding $(r["winding"]) ($(r["terminal"]))"
    for family in ("generator", "ibr")
        haskey(r, family) && return r["coil"] == "neutral" ? "$family $(r[family]) neutral ($(r["terminal"]))" :
            "$family $(r[family]) coil $(r["coil"]) ($(r["terminal"]))"
    end
    "bus $(r["bus"]) $(get(r, "terminal", get(r, "pair", "")))"
end

# The answers of every stage in one place, for a reader who starts here: the
# tier, the closure, the first limits, the weakest IBR connection and the
# exhausted regulation, with a one-paragraph headline.
function _operability_summary(block)
    s = Dict{String,Any}("status" => block["status"], "tier" => block["tier"],
        "closure" => block["closure"], "first_limits" => Dict{String,Any}[],
        "certified_injection_scale" => nothing, "weakest_ibr" => nothing, "n_weak_ibrs" => 0, "n_weak_sections" => 0,
        "regulation" => nothing, "n_droop_laws_closed" => 0, "n_droop_laws_frozen" => 0,
        "headline" => "")
    eq = block["equilibrium"]
    if eq isa AbstractDict
        prov = get(eq, "provenance", Dict())
        s["n_droop_laws_frozen"] = length(get(prov, "droop_laws_frozen", []))
        s["n_droop_laws_closed"] = count(l -> get(l, "reason", nothing) == "closed",
                                         get(prov, "droop_laws", []))
    end
    lm = block["limit_margins"]
    if lm isa AbstractDict && lm["status"] == "assessed"
        for d in lm["directions"], sense in ("increase", "decrease")
            r = d[sense]; r === nothing && continue
            push!(s["first_limits"], Dict{String,Any}("direction" => d["direction"], "sense" => sense,
                "limit_kind" => r["limit_kind"], "location" => _summary_place(r),
                "delta" => r["delta"], "scale" => r["scale"], "beyond_horizon" => r["beyond_horizon"],
                "violated" => r["violated"], "at_limit" => r["at_limit"]))
        end
    end
    cert = block["certificate"]
    cert isa AbstractDict && (s["certified_injection_scale"] = cert["load_scale_lower_bound"])
    gs = block["grid_strength"]
    if gs isa AbstractDict && gs["status"] == "assessed"
        rated = [r for r in gs["ibrs"] if _effective_scr(r) isa Real]
        if !isempty(rated)
            w = rated[argmin([_effective_scr(r) for r in rated])]
            s["weakest_ibr"] = Dict{String,Any}("ibr" => w["ibr"], "scr" => _effective_scr(w),
                                                "scr_single" => w["scr"])
            weak = [r for r in rated if _effective_scr(r) < gs["scr_min"]]
            s["n_weak_ibrs"] = length(weak)
            s["n_weak_sections"] = length(unique(something(r["section"], r["bus"]) for r in weak))
        end
    end
    rr = block["regulation_reserve"]
    if rr isa AbstractDict && rr["status"] == "assessed"
        sm = rr["summary"]
        s["regulation"] = Dict{String,Any}("n_free_taps" => sm["n_free_taps"],
            "n_taps_at_limit" => sm["n_taps_at_limit"],
            "n_coils_q_exhausted_inject" => sm["n_coils_q_exhausted_inject"],
            "n_coils_q_exhausted_absorb" => sm["n_coils_q_exhausted_absorb"],
            "n_volt_var_saturated" => get(sm["volt_var_regions"], "saturated_low_voltage", 0) +
                                      get(sm["volt_var_regions"], "saturated_high_voltage", 0))
    end
    parts = String[]
    if block["status"] == "evaluated"
        nc, nf = s["n_droop_laws_closed"], s["n_droop_laws_frozen"]
        droop = String[]
        nc > 0 && push!(droop, "$nc droop law(s) on their modeled curves")
        nf > 0 && push!(droop, "$nf held at their solved setpoints")
        closure_text = isempty(droop) ? "" : " (" * join(droop, ", ") * ")"
        push!(parts, block["regular"] === false ?
            "The Jacobian of the frozen-dispatch equations$closure_text is singular at the " *
            "solved point (Float64): no tier is established." :
            "The solved point is " * _TIER_TEXT[block["tier"]] *
            " under the frozen-dispatch equations$closure_text.")
        cert = block["certificate"]
        cert isa AbstractDict && cert["outcome"] == "excludes_candidate" && push!(parts,
            "It lies outside the region that holds the solution connected to no load: if it " *
            "solves the equations, it is another solution.")
    else
        push!(parts, "The operability check is $(replace(block["status"], "_" => " "))" *
            (block["reason"] === nothing ? "" : " ($(block["reason"]))") * ".")
    end
    for f in s["first_limits"]
        f["sense"] == "increase" || continue
        what = f["direction"] == "load" ? "the load" : "IBR export"
        push!(parts, f["violated"] ?
            "As $what grows, $(f["limit_kind"]) at $(f["location"]) is already violated." :
            f["at_limit"] ?
            "As $what grows, $(f["limit_kind"]) at $(f["location"]) binds already (at its limit)." :
            "First limit as $what grows: $(f["limit_kind"]) at $(f["location"]) after " *
            "$(round(100 * f["delta"]; sigdigits=3)) %" *
            (f["beyond_horizon"] ? " (far; first-order value unreliable)" : "") * ".")
    end
    w = s["weakest_ibr"]
    w === nothing || push!(parts, "Weakest IBR connection: $(w["ibr"]), short-circuit ratio " *
        "$(round(w["scr"]; sigdigits=3))" * (s["n_weak_ibrs"] > 0 ? " ($(s["n_weak_ibrs"]) below scr_min, on $(s["n_weak_sections"]) feeder section$(s["n_weak_sections"] == 1 ? "" : "s"))" : "") * ".")
    g = s["regulation"]
    if g !== nothing
        bits = String[]
        g["n_taps_at_limit"] > 0 && push!(bits, "$(g["n_taps_at_limit"]) of $(g["n_free_taps"]) free tap(s) at a bound")
        g["n_coils_q_exhausted_inject"] > 0 && push!(bits, "$(g["n_coils_q_exhausted_inject"]) coil(s) cannot inject more reactive power")
        g["n_coils_q_exhausted_absorb"] > 0 && push!(bits, "$(g["n_coils_q_exhausted_absorb"]) coil(s) cannot absorb more")
        g["n_volt_var_saturated"] > 0 && push!(bits, "$(g["n_volt_var_saturated"]) Volt-var law(s) saturated")
        push!(parts, isempty(bits) ? "Regulation reserve remains on every device." :
                     "Regulation: " * join(bits, "; ") * ".")
    end
    s["headline"] = join(parts, " ")
    s
end

function _operability_equations_evidence(net::Dict{String,Any}, result::AbstractDict,
                               findings::Vector{Finding};
                               t_index::Int=1, config::AbstractDict=_DEFAULT_CONFIG)
    opts = _operability_config(config)
    tol = _solution_tolerances(config)
    thresholds = Dict{String,Any}(k => v for (k, v) in opts
                                  if !(k in ("enabled", "certificate", "kantorovich", "controllers",
                                              "limit_margins", "grid_strength", "regulation_reserve")))
    function indeterminate(reason, message, detail=Dict{String,Any}())
        push!(findings, Finding(WARNING, "W.SOL.OPERABILITY_INDETERMINATE", :operability,
            :network, nothing, message, merge(Dict{String,Any}("reason" => reason), detail)))
        _operability_block(; status="indeterminate", reason, thresholds)
    end

    reasons, projected = _fd_result_scope(net, result, t_index)
    working = is_timeseries(net) ? get_snapshot(net, t_index) : net
    if !isempty(reasons)
        push!(findings, Finding(INFO, "I.SOL.OPERABILITY_NOT_APPLICABLE", :operability,
            :network, nothing,
            "The operability check does not apply to this case and result: " *
            join(unique!([r["reason"] for r in reasons]), ", ") * ". This says nothing " *
            "about whether the network has an operating point.",
            Dict{String,Any}("reasons" => reasons)))
        return _operability_block(; status="not_applicable", reasons,
            reason=join(unique!([r["reason"] for r in reasons]), ", "), thresholds)
    end
    eq = try
        # The OPF stamps every line with its own impedance; merging short lines
        # (the default cutoff) would leave their voltage drop in the residual.
        # Only lines of exactly zero impedance merge, as in the nodal balance check.
        eq0 = _frozen_dispatch_equilibrium(projected; cutoffs=_OPERABILITY_CUTOFFS, config=nothing)
        # Volt-var and binding Volt-watt laws act on the law the OPF modeled.
        opts["controllers"] == "droop" ?
            _fd_close_droop(eq0, working, result, Float64(opts["droop_binding_rtol"])) : eq0
    catch err
        err isa Union{ArgumentError,ErrorException,DomainError} || rethrow()
        message = sprint(showerror, err)
        reason = Dict{String,Any}("component" => "network", "id" => nothing,
            "reason" => "equations_not_constructed", "message" => message)
        push!(findings, Finding(INFO, "I.SOL.OPERABILITY_NOT_APPLICABLE", :operability,
            :network, nothing,
            "The operability check does not apply: the frozen-dispatch circuit equations " *
            "could not be built ($message). This says nothing about whether the network " *
            "has an operating point.", Dict{String,Any}("reasons" => [reason])))
        return _operability_block(; status="not_applicable", reasons=[reason],
            reason="equations_not_constructed", thresholds)
    end
    _droop_frozen_finding!(findings, eq)
    m = length(eq.free)
    m == 0 && return indeterminate("no_free_nodes",
        "The operability check has nothing to assess: every node is fixed by a source.")

    # A free node that nothing connects to (a spare terminal) carries no
    # equation: it would make every Jacobian singular. It is left out and listed.
    touched = falses(length(eq.nodes))
    rows, _, vals = findnz(eq.Y)
    for (i, y) in zip(rows, vals)
        iszero(y) || (touched[i] = true)
    end
    for (p, q) in eq._component_rows
        p == 0 || (touched[p] = true)
        q == 0 || (touched[q] = true)
    end
    isolated = [i for i in eq.free if !touched[i]]
    active = [i for i in eq.free if touched[i]]
    isempty(active) && return indeterminate("no_free_nodes",
        "The operability check has nothing to assess: no free node is connected.")

    V = equilibrium_voltages(eq, result)
    V[isolated] .= 0
    n_missing = count(i -> !isfinite(V[i]), eq.free)
    n_missing > 0 && return indeterminate("missing_voltages",
        "The operability check is indeterminate: the result has no voltage for " *
        "$n_missing of the $m free node(s) of the frozen-dispatch equations.",
        Dict{String,Any}("n_missing" => n_missing))

    residual = _operability_residual(eq, V, tol)
    equilibrium = Dict{String,Any}(
        "n_free_nodes" => m, "n_fixed_nodes" => length(eq.fixed),
        "n_load_coils" => length(eq.components), "provenance" => eq.provenance,
        "n_isolated_nodes" => length(isolated),
        "isolated_nodes" => ["$(eq.nodes[i][1]).$(eq.nodes[i][2])" for i in isolated[1:min(end, 20)]])
    if !residual["passed"]
        # A coil with a law that draws current at zero voltage has no finite
        # residual; `_json_number` reports it as `nothing`.
        worst_A = residual["worst_residual_A"]; worst_ratio = residual["worst_tolerance_ratio"]
        block = indeterminate("equations_not_satisfied",
            "The operability check is indeterminate: the reported voltages do not solve " *
            "the frozen-dispatch circuit equations. The worst row, $(residual["worst_node"]), " *
            (worst_A === nothing ?
                "has no finite current residual: the voltage across a loaded coil there is " *
                "zero or not finite." :
                "has a current residual of $(round(worst_A; sigdigits=3)) A" *
                (worst_ratio === nothing ? "." :
                    ", $(round(worst_ratio; sigdigits=3)) times its tolerance.")),
            Dict{String,Any}("worst_node" => residual["worst_node"],
                "worst_residual_A" => residual["worst_residual_A"],
                "worst_tolerance_ratio" => residual["worst_tolerance_ratio"]))
        block["residual"] = residual; block["equilibrium"] = equilibrium
        _operability_closure!(block, eq)
        return block
    end

    working = is_timeseries(net) ? get_snapshot(net, t_index) : net
    pos = eq._free_position
    keep = vcat([pos[i] for i in active], [pos[i] + m for i in active])
    scale = _operability_scaling(eq, working, Float64(opts["s_base_VA"]))[keep]
    # Diagonal products keep this O(nnz); a broadcast of a vector, a sparse
    # matrix and a row vector takes SparseArrays' generic path, which dominated
    # the run time on a 3 410-bus feeder.
    D = Diagonal(scale ./ sqrt(Float64(opts["s_base_VA"])))
    J = D * equilibrium_jacobian(eq, V)[keep, keep] * D
    J0 = D * _operability_linear_jacobian(eq)[keep, keep] * D
    jac = _operability_singular_values(J, opts)
    lin = _operability_singular_values(J0, opts)
    jacobian = Dict{String,Any}(
        "size" => size(J, 1), "nnz" => nnz(J), "factorization" => "sparse_lu",
        "coordinates" => "per_unit", "s_base_VA" => Float64(opts["s_base_VA"]),
        "voltage_bases" => "classic",
        "factorized" => jac.factorized,
        "sigma_min" => _json_number(jac.sigma_min), "sigma_max" => _json_number(jac.sigma_max),
        "sigma_min_relative" => _json_number(jac.sigma_min / jac.sigma_max),
        "sigma_min_linear_part" => _json_number(lin.sigma_min),
        "sigma_min_ratio" => lin.factorized && jac.factorized ?
            _json_number(jac.sigma_min / lin.sigma_min) : nothing,
        "iterations" => jac.iterations, "converged" => jac.converged,
        "estimate" => "sigma_min is the norm of J times a unit vector from inverse " *
            "iteration (an upper bound on the smallest singular value); sigma_max is a " *
            "power-iteration lower bound; Float64")

    if jac.factorized && isfinite(jac.sigma_min) && !jac.converged
        block = indeterminate("iteration_not_converged",
            "The operability check is indeterminate: the singular-value iteration did not " *
            "converge in $(jac.iterations) steps (solution.operability.max_iterations), and " *
            "an unconverged estimate leans toward reporting the Jacobian regular.",
            Dict{String,Any}("iterations" => jac.iterations))
        block["residual"] = residual; block["equilibrium"] = equilibrium
        block["jacobian"] = jacobian
        return block
    end
    lin.converged || (jacobian["sigma_min_ratio"] = nothing)
    # Stiff elements (short lines, solid couplings) set σ_max, so σ_min/σ_max is
    # small on real feeders even for the passive network: 7e-11 on a 73k-row
    # feeder against a 1e-12 cutoff. When the linear part is itself below the
    # cutoff, a small σ_min is no evidence that the loads made the Jacobian
    # singular, and the check cannot tell; it says so instead of guessing.
    floor = opts["singular_rtol"] * jac.sigma_max
    if jac.factorized && isfinite(jac.sigma_min) && jac.sigma_min <= floor &&
       lin.factorized && lin.converged && lin.sigma_min <= floor
        block = indeterminate("below_resolution",
            "The operability check is indeterminate: the smallest singular value of the " *
            "Jacobian is at most solution.operability.singular_rtol = $(opts["singular_rtol"]) " *
            "of the largest, but so is that of its linear part (network and constant-impedance " *
            "loads) alone, so stiff elements, not the voltage-dependent injections, put it " *
            "there and Float64 cannot tell a singular Jacobian from a regular one.",
            Dict{String,Any}("sigma_min" => jacobian["sigma_min"],
                "sigma_min_linear_part" => jacobian["sigma_min_linear_part"],
                "sigma_max" => jacobian["sigma_max"], "singular_rtol" => opts["singular_rtol"]))
        block["residual"] = residual; block["equilibrium"] = equilibrium
        block["jacobian"] = jacobian
        _operability_closure!(block, eq)
        return block
    end
    block = _operability_block(; status="evaluated", thresholds)
    _operability_closure!(block, eq)
    block["equilibrium"] = equilibrium; block["residual"] = residual; block["jacobian"] = jacobian
    if opts["certificate"]
        block["certificate"] = _operability_certificate(eq, V, opts; free=active)
    end
    if opts["grid_strength"]
        block["grid_strength"] = _operability_grid_strength(eq, working, V, active, opts)
        _grid_strength_findings!(findings, block["grid_strength"])
    end
    singular = !jac.factorized || !isfinite(jac.sigma_min) || jac.sigma_min <= floor
    if singular
        block["regular"] = false
        push!(findings, Finding(WARNING, "W.SOL.JACOBIAN_SINGULAR", :operability, :network, nothing,
            "The Jacobian of the frozen-dispatch circuit equations is singular at the solved " *
            "point (in Float64: " * (jac.factorized ?
                "smallest singular value $(round(jac.sigma_min / jac.sigma_max; sigdigits=3)) " *
                "of the largest)" : "the sparse LU factorization failed)") *
            ". The point may be at a nose of the load-flow equations, where the solution " *
            "stops being locally unique, or the case has an unconstrained node.",
            Dict{String,Any}("sigma_min" => jacobian["sigma_min"],
                "sigma_max" => jacobian["sigma_max"], "factorized" => jac.factorized,
                "knowledge_ids" => _OPERABILITY_KNOWLEDGE_IDS)))
        jac.factorized && (block["critical_buses"] = _operability_critical_buses(eq, active, jac.vector, opts))
        _certificate_findings!(block, findings)
        return block
    end
    block["regular"] = true
    block["tier"] = "local_regularity"
    block["critical_buses"] = _operability_critical_buses(eq, active, jac.vector, opts)
    dirs = _operability_directions(eq, working, V, active, keep, scale, jac.lu,
                                   Float64(opts["s_base_VA"]))
    block["tangent"] = _operability_tangent(eq, active, dirs)
    if opts["limit_margins"]
        block["limit_margins"] = _operability_limit_margins(eq, working, V, dirs,
                                                            Float64(opts["limit_margin_horizon"]),
                                                            _solution_tolerances(config);
                                                            xfmr_net=projected)
        _limit_margin_finding!(findings, block["limit_margins"])
    end
    opts["kantorovich"] &&
        (block["kantorovich"] = _operability_kantorovich(eq, V, active, scale, jac.lu, opts;
                                                         J, sigma_min=jac.sigma_min))
    ratio = jacobian["sigma_min_ratio"]
    block["near_singular"] = ratio === nothing ? nothing : ratio < opts["near_singular_ratio"]
    critical_text = isempty(block["critical_buses"]) ? "" :
        " The singular vector is concentrated at bus " *
        join(("$(c["bus"]) ($(round(100 * c["share"]; sigdigits=2)) %)"
              for c in block["critical_buses"][1:min(end, 3)]), ", ") * "."
    if block["near_singular"] === true
        push!(findings, Finding(WARNING, "W.SOL.JACOBIAN_NEAR_SINGULAR", :operability, :network,
            nothing,
            "The smallest singular value of the Jacobian is $(round(100 * ratio; sigdigits=3)) % " *
            "of that of its linear part (the network and the constant-impedance loads), below " *
            "the $(100 * opts["near_singular_ratio"]) % threshold: the voltage-dependent " *
            "injections (loads and the frozen dispatch) bring the Jacobian relatively close to " *
            "a singular matrix. This is a distance between matrices, not a distance in voltage " *
            "or loading." * critical_text,
            Dict{String,Any}("sigma_min_ratio" => ratio,
                "near_singular_ratio" => opts["near_singular_ratio"],
                "critical_buses" => block["critical_buses"],
                "knowledge_ids" => _OPERABILITY_KNOWLEDGE_IDS)))
    end
    push!(findings, Finding(INFO, "I.SOL.OPERABILITY_LOCAL_REGULARITY", :operability, :network,
        nothing,
        "The solved point is a locally isolated solution of the frozen-dispatch circuit " *
        "equations: their Jacobian is nonsingular there. This does not show that it is " *
        "the high-voltage solution, nor bound the margin to collapse.",
        Dict{String,Any}("sigma_min" => jacobian["sigma_min"],
            "sigma_min_ratio" => ratio, "knowledge_ids" => _OPERABILITY_KNOWLEDGE_IDS)))
    _kantorovich_findings!(block, findings)
    _certificate_findings!(block, findings)
    return block
end

# Finding of the Newton–Kantorovich stage, and the tier it raises on a
# regular point.
function _kantorovich_findings!(block, findings)
    nk = block["kantorovich"]
    (nk isa AbstractDict && nk["outcome"] == "unique") || return
    block["regular"] === true && block["tier"] == "local_regularity" &&
        (block["tier"] = "local_uniqueness")
    push!(findings, Finding(INFO, "I.SOL.OPERABILITY_LOCAL_UNIQUENESS", :operability,
        :network, nothing,
        "Kantorovich's conditions hold (Float64) at the solved point: the frozen-dispatch " *
        "equations have a solution within $(round(nk["existence_radius"]; sigdigits=3)) pu " *
        "of it and no other within $(round(nk["uniqueness_radius"]; sigdigits=3)) pu " *
        "(2-norm over the real and imaginary parts of every free node voltage, each in per " *
        "unit of its voltage base). This does not show that it is the high-voltage solution, nor bound " *
        "the margin to collapse.",
        Dict{String,Any}("eta" => nk["eta"], "beta" => nk["beta"], "h" => nk["h"],
            "existence_radius" => nk["existence_radius"],
            "uniqueness_radius" => nk["uniqueness_radius"], "norm" => nk["norm"],
            "knowledge_ids" => _OPERABILITY_KNOWLEDGE_IDS)))
end

# The region that decides a `contains_candidate` outcome, in words. The radius
# of `no_load_uniform` is a fraction of the no-load coil voltages; a shifted
# region's is in units of its own shape, around its own center.
function _certificate_region_text(cert)
    cert["region"] == "no_load_uniform" && return "within " *
        "$(round(100 * cert["radius"]; sigdigits=3)) % of the no-load coil voltages"
    center = cert["region"] == "no_load" ? "the no-load coil voltages" :
             cert["region"] == "midpoint" ? "the midpoint between the no-load and the solved coil voltages" :
             "the solved coil voltages"
    "in a region centered at $center that also holds the no-load voltages (shifted region " *
        "`$(cert["region"])`, radius $(round(cert["radius"]; sigdigits=3)) in units of its shape)"
end

# Findings of the certificate, and the tier it raises.
function _certificate_findings!(block, findings)
    cert = block["certificate"]
    (cert isa AbstractDict && cert["status"] == "assessed") || return
    outcome = cert["outcome"]
    bound = cert["load_scale_lower_bound"]
    bound_text = bound === nothing ? "" :
        " A unique solution persists in one such region for every uniform scale of the " *
        "voltage-dependent injections below $(round(bound; sigdigits=4)) times the solved one."
    detail = Dict{String,Any}("outcome" => outcome, "radius" => cert["radius"],
        "candidate_radius" => cert["candidate_radius"], "load_scale_lower_bound" => bound,
        "distance_lower_bound" => cert["distance_lower_bound"],
        "region" => cert["region"],
        "knowledge_ids" => _CERTIFICATE_KNOWLEDGE_IDS)
    if outcome == "contains_candidate"
        # A contraction around the candidate makes the Jacobian nonsingular,
        # so this pairing signals a numerical problem: raise nothing.
        block["regular"] === true || return
        block["tier"] = "no_load_connected"
        push!(findings, Finding(INFO, "I.SOL.OPERABILITY_NO_LOAD_CONNECTED", :operability,
            :network, nothing,
            "A sufficient condition holds (Float64): the frozen-dispatch equations have exactly " *
            "one solution " * _certificate_region_text(cert) * ", a region connected to the " *
            "no-load solution, and the solved point " *
            "lies in it (within the residual tolerance, it approximates that solution)." *
            bound_text * " The statement holds for this model and region only.", detail))
    elseif outcome == "excludes_candidate"
        push!(findings, Finding(WARNING, "W.SOL.OPERABILITY_OUTSIDE_CERTIFIED_REGION",
            :operability, :network, nothing,
            "A sufficient condition holds (Float64) on a region within " *
            "$(round(100 * cert["radius"]; sigdigits=3)) % of the no-load coil voltages, which " *
            "then holds exactly one solution; the solved point lies " *
            "$(round(100 * cert["candidate_radius"]; sigdigits=3)) % from them, outside it and at " *
            "least $(round(100 * cert["distance_lower_bound"]; sigdigits=3)) % from the certified " *
            "solution (weighted by the no-load coil voltage). " *
            "If the solved point solves the equations, it is a different solution from the one " *
            "connected to no load, for example a low-voltage solution.", detail))
    else
        push!(findings, Finding(INFO, "I.SOL.OPERABILITY_CERTIFICATE_INCONCLUSIVE", :operability,
            :network, nothing,
            "The sufficient condition for a unique solution near the no-load voltages does not " *
            "hold on any region tried. This is inconclusive: it does not show that the network " *
            "has no operating point, nor that the solved point is not the intended one." *
            bound_text, detail))
    end
end

# Residual of the frozen-dispatch equations, row by row against the nodal
# balance tolerance: kcl_abs + kcl_rtol·(Σ_j |Y_ij||V_j| + Σ |I_coil|), capped
# by current_residual_max_A when positive (as in the KCL recheck).
function _operability_residual(eq::FrozenDispatchEquilibrium, V::AbstractVector{ComplexF64}, tol)
    F = equilibrium_residual(eq, V)
    scale = (abs.(eq.Y) * abs.(V))
    for (k, (c, (p, q))) in enumerate(zip(eq.components, eq._component_rows))
        u = _fd_coil_voltage(V, p, q)
        a = abs(u)
        s, _ = _fd_conj_power_and_slope(c, a, eq._closures[k])
        (iszero(s) || a == 0) && continue
        I = abs(s) / a
        p == 0 || (scale[p] += I)
        q == 0 || (scale[q] += I)
    end
    cap = get(tol, "current_residual_max_A", 0.0)
    worst = 0; worst_ratio = -Inf; n_failed = 0
    for (k, i) in enumerate(eq.free)
        t = tol["kcl_abs"] + tol["kcl_rtol"] * scale[i]
        cap > 0 && (t = min(t, cap))
        r = isfinite(F[k]) ? abs(F[k]) / t : Inf
        r > 1 && (n_failed += 1)
        r > worst_ratio && (worst_ratio = r; worst = k)
    end
    node = eq.nodes[eq.free[worst]]
    Dict{String,Any}(
        "passed" => n_failed == 0, "n_rows" => length(eq.free), "n_failed" => n_failed,
        "worst_node" => "$(node[1]).$(node[2])",
        "worst_residual_A" => _json_number(abs(F[worst])),
        "worst_tolerance_ratio" => _json_number(worst_ratio),
        "tolerance" => "kcl_abs + kcl_rtol × row scale" *
            (cap > 0 ? ", at most current_residual_max_A" : ""))
end

# Per-unit scale of each real coordinate of the free nodes: the classic voltage
# base of the node's bus, for the real and the imaginary part. With F in
# amperes and V in volts, J_pu = D·J·D / s_base.
function _operability_scaling(eq::FrozenDispatchEquilibrium, net::Dict{String,Any}, s_base::Float64)
    bases = _compute_classic_bases(net, s_base)
    d = [get(bases.v_base, eq.nodes[i][1], 1.0) for i in eq.free]
    vcat(d, d)
end

# The Jacobian of the linear part: the network plus the constant-impedance
# share of the loads (already folded into Y).
function _operability_linear_jacobian(eq::FrozenDispatchEquilibrium)
    pos = eq._free_position
    m = length(eq.free)
    I = Int[]; J = Int[]; X = Float64[]
    rows, cols, vals = findnz(eq.Y)
    for (i, j, y) in zip(rows, cols, vals)
        r = pos[i]; c = pos[j]
        (r == 0 || c == 0) && continue
        append!(I, (r, r, r + m, r + m)); append!(J, (c, c + m, c, c + m))
        append!(X, (real(y), -imag(y), imag(y), real(y)))
    end
    sparse(I, J, X, 2m, 2m)
end

# Largest singular value by power iteration on JᵀJ, smallest by inverse
# iteration on (JᵀJ)⁻¹ with one sparse LU (Löf et al. 1992). The starting
# vector is deterministic, so the report is reproducible.
function _operability_singular_values(J::SparseMatrixCSC{Float64,Int}, opts)
    n = size(J, 1)
    maxit = Int(opts["max_iterations"]); rtol = Float64(opts["iteration_rtol"])
    start() = normalize!([1.0 + 0.5 * sin(1.7 * k) for k in 1:n])
    x = start(); smax = 0.0
    for _ in 1:maxit
        y = J' * (J * x)
        ny = norm(y)
        ny == 0 && break
        x = y ./ ny
        new = norm(J * x)
        done = abs(new - smax) <= rtol * new
        smax = new
        done && break
    end
    F = try
        lu(J; check=false)
    catch err
        err isa LinearAlgebra.SingularException || rethrow()
        nothing
    end
    if F === nothing || !issuccess(F)
        return (; factorized=false, sigma_min=NaN, sigma_max=smax, vector=zeros(n),
                iterations=0, converged=false)
    end
    v = start(); smin = Inf; iterations = 0; converged = false
    for k in 1:maxit
        iterations = k
        w = F \ (F' \ v)
        nw = norm(w)
        (isfinite(nw) && nw > 0) || return (; factorized=false, sigma_min=NaN,
            sigma_max=smax, vector=zeros(n), iterations=k, converged=false)
        v = w ./ nw
        new = norm(J * v)
        if abs(new - smin) <= rtol * new
            smin = new; converged = true
            break
        end
        smin = new
    end
    (; factorized=true, sigma_min=smin, sigma_max=max(smax, smin), vector=v,
     iterations, converged, lu=F)
end

# The buses carrying the singular vector: each free node's share of the squared
# vector (real and imaginary part), summed per bus, largest first.
function _operability_critical_buses(eq::FrozenDispatchEquilibrium, active::AbstractVector{Int},
                                     v::AbstractVector, opts)
    m = length(active)
    share = Dict{String,Float64}()
    for (k, i) in enumerate(active)
        bus = eq.nodes[i][1]
        share[bus] = get(share, bus, 0.0) + v[k]^2 + v[k + m]^2
    end
    total = sum(values(share); init=0.0)
    total > 0 || return Dict{String,Any}[]
    ranked = sort!(collect(share); by=p -> (-p[2], p[1]))
    [Dict{String,Any}("bus" => b, "share" => s / total)
     for (b, s) in ranked[1:min(end, Int(opts["n_critical_buses"]))]]
end
