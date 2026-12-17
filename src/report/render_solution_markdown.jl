# report/render_solution_markdown.jl

"""
    render_solution_markdown(report, io; verbose)

Write a Markdown-formatted OPF solution profile to `io`.
"""
function render_solution_markdown(report::SolutionReport, io::IO; verbose::Bool=true)
    name = something(report.network_name, "Unnamed Network")
    println(io, "# BMOPF Solution Profile: $name\n")
    println(io, "**Generated:** $(Dates.format(report.generated_at, "yyyy-mm-dd HH:MM:SS"))  ")

    meta = report.result_meta
    status = get(meta, "termination_status", "UNKNOWN")
    obj    = get(meta, "objective",          NaN)
    tsolve = get(meta, "solve_time",         NaN)
    println(io, "**Status:** `$status`  ")
    isfinite(obj)    && println(io, "**Objective:** $(round(obj; digits=4))  ")
    isfinite(tsolve) && println(io, "**Solve time:** $(round(tsolve; digits=3)) s  ")

    errs  = errors(report)
    warns = warnings(report)
    infs  = infos(report)
    println(io, "**Findings:** $(length(errs)) errors · $(length(warns)) warnings · $(length(infs)) info  ")
    println(io)
    println(io, "---\n")

    _sol_md_verdict(report, io)
    _sol_md_summary(report, io)
    _sol_md_voltage_zones(report, io; verbose)
    _sol_md_voltage(report, io)
    _sol_md_thermal(report, io)
    _sol_md_transformer_loading(report, io)
    _sol_md_generator(report, io)
    _sol_md_residuals(report, io)
    _sol_md_optimization(report, io)
    _sol_md_findings(report, io; verbose)
end

# ── Verdict ───────────────────────────────────────────────────────────────────

# The first section: what was established, by which evidence, at which
# tolerances, and what was not assessed.
function _sol_md_verdict(r::SolutionReport, io::IO)
    v = get(r.results, :verdict, nothing)
    v isa Dict || return
    sig(x) = x isa Real ? string(round(x; sigdigits=3)) : "n/a"
    println(io, "## Verdict\n")
    println(io, "**", replace(v["status"], "_" => " "), ".** ", v["summary"], "\n")
    for line in v["headline"]
        println(io, "- ", line)
    end
    isempty(v["headline"]) || println(io)
    claim = v["solver_claim"]
    println(io, "Solver's claim: `", claim["termination_status"], "`, primal status `",
            something(claim["primal_status"], "not reported"), "`.\n")
    # One row per check; the worst row's residual and tolerance belong to the
    # same location, so the comparison can be reproduced.
    println(io, "| Check | Outcome | Rows assessed | Worst location | Residual | Tolerance |")
    println(io, "|-------|---------|---------------|----------------|---------:|----------:|")
    for c in v["checks"]
        outcome = c["applicability"] == "applicable" ? c["outcome"] : c["applicability"]
        rows = c["rows_expected"] isa Integer ? "$(c["rows_assessed"]) of $(c["rows_expected"])" : ""
        w = c["worst"]
        println(io, "| ", replace(c["id"], "_" => " "), " | ", replace(outcome, "_" => " "),
                isempty(c["finding_codes"]) ? "" : " (" * join(("`$x`" for x in c["finding_codes"]), ", ") * ")",
                " | ", rows, " | ", w === nothing ? "" : w["location"],
                " | ", w === nothing ? "" : sig(w["residual"]) * " " * w["unit"],
                " | ", w === nothing ? "" : sig(w["tolerance"]) * " " * w["unit"], " |")
    end
    println(io)
    reasons = [(c["id"], c["reason"]) for c in v["checks"] if c["reason"] !== nothing]
    if !isempty(reasons)
        for (id, reason) in reasons
            println(io, "- *", replace(id, "_" => " "), "*: ", reason)
        end
        println(io)
    end
    opt = v["optimality"]; gb = opt["global_bound"]
    println(io, "Optimality evidence: ", replace(opt["tier"], "_" => " "),
            gb === nothing ? "." :
            "; global bound $(gb["outcome"]), lower bound $(sig(gb["lower_bound"])) " *
            "(rigor reported by its producer: $(gb["producer_rigor"])), gap $(sig(gb["candidate_gap"])).")
    op = get(v, "operability", nothing)
    if op isa AbstractDict
        sm = get(op, "summary", nothing)
        jac = op["jacobian"]
        println(io, "Operability: ", sm isa AbstractDict ? sm["headline"] :
                    replace(op["status"], "_" => " "),
                jac isa AbstractDict ? " Smallest Jacobian singular value $(sig(jac["sigma_min"])) " *
                    "per unit, $(sig(jac["sigma_min_ratio"])) of the linear part's" *
                    (isempty(op["critical_buses"]) ? "" :
                        "; critical buses " * join((c["bus"] for c in op["critical_buses"]), ", ")) * "." : "",
                " Regularity and local uniqueness do not identify the high-voltage solution; " *
                "limit margins are first-order estimates.")
    end
    b = v["case_binding"]
    println(io, "Case binding: ", b["status"],
            haskey(b, "reason") ? " ($(b["reason"]))." : ".", "\n")
    cov = v["coverage"]
    for (key, label) in (("partial", "Partly assessed"), ("unassessed", "Not assessed"),
                         ("disabled", "Disabled"), ("not_applicable", "Not applicable"))
        isempty(cov[key]) || println(io, "**", label, ":** ", join(cov[key], ", "), "  ")
    end
    println(io)
    println(io, "No entry here proves the candidate feasible: each check holds at the tolerances of ",
            "`results[:verdict][\"tolerances\"]`. The operability certificate, where it holds, ",
            "is a Float64 sufficient condition for the frozen-dispatch model only.\n")
end

# ── 1. Solution summary ───────────────────────────────────────────────────────

function _sol_md_summary(r::SolutionReport, io::IO)
    d = get(r.results, :solution, nothing)
    d isa Dict || return
    println(io, "## 1. Solution Summary\n")

    status = get(d, "termination_status", "UNKNOWN")
    has_checks = haskey(d, "n_nan_fields")
    println(io, "| Field | Value |")
    println(io, "|-------|-------|")
    println(io, "| Status | `$status` |")

    p_gen  = get(d, "p_gen",  NaN)
    p_load = get(d, "p_load", NaN)
    p_loss = get(d, "p_loss", NaN)
    q_loss = get(d, "q_loss", NaN)
    lf     = get(d, "loss_fraction", NaN)
    bal    = get(d, "power_balance_err", NaN)
    q_bal  = get(d, "q_power_balance_err", NaN)

    isfinite(p_gen)  && println(io, "| Total generation | $(_fmt_mw(p_gen)) |")
    isfinite(p_load) && println(io, "| Total load | $(_fmt_mw(p_load)) |")
    isfinite(p_loss) && println(io, "| Total network losses (P) | $(_fmt_mw(p_loss)) |")
    isfinite(q_loss) && println(io, "| Total network losses (Q) | $(_fmt_mw(q_loss)) var |")
    isfinite(lf)     && println(io, "| Loss fraction | $(_fmt_pct(lf * 100)) |")
    if get(d, "power_balance_assessed", true) === false
        println(io, "| Active power balance error | not assessed (evidence missing) |")
    elseif isfinite(bal)
        println(io, "| Active power balance error | $(_fmt_mw(bal)) |")
    end
    isfinite(q_bal)  && println(io, "| Reactive power balance error | $(_fmt_mw(q_bal)) var |")

    vn_v = get(d, "max_neutral_shift_v",   NaN)
    vn_b = get(d, "max_neutral_shift_bus", "")
    if isfinite(vn_v) && vn_v > 0
        println(io, "| Max neutral shift | $(round(vn_v; digits=3)) V (bus `$vn_b`) |")
    end

    println(io)

    if has_checks
        n_vv = get(d, "n_volt_violations",    0)
        n_va = get(d, "n_volt_active",        0)
        n_tv = get(d, "n_thermal_violations", 0)
        n_ta = get(d, "n_thermal_active",     0)
        n_gv = get(d, "n_gen_violations",     0)
        n_ga = get(d, "n_gen_active",         0)
        println(io, "### Bound status\n")
        println(io, "| Category | Violated | Active (≤1 %) |")
        println(io, "|----------|:--------:|:-------------:|")
        println(io, "| Voltage  | $n_vv | $n_va |")
        println(io, "| Thermal  | $n_tv | $n_ta |")
        println(io, "| Generator| $n_gv | $n_ga |")
        println(io)
    end
end

# ── 2. Voltage zone band ──────────────────────────────────────────────────────

function _sol_md_voltage_zones(r::SolutionReport, io::IO; verbose::Bool=true)
    vz = get(r.results, :voltage_zones, nothing)
    vz isa Dict || return
    zones = get(vz, "zones", nothing)
    (zones isa AbstractVector && !isempty(zones)) || return

    println(io, "## 2. Voltage by Galvanic Zone\n")
    println(io, "Per-unit magnitudes are relative to each zone's own voltage base; ",
                "volts are not comparable across transformer boundaries.\n")
    println(io, "| St | Zone | V base | Buses | Vm min (pu) | Vm max (pu) | Max imbalance | Max neutral shift |")
    println(io, "|:--:|------|-------:|------:|------------:|------------:|--------------:|------------------:|")
    for z in zones
        st     = get(z, "status", "ok")
        flag   = st == "violation" ? "❌" : st == "active" ? "⚠" : "✅"
        label  = get(z, "label", "?")
        vbase  = get(z, "v_base", NaN)
        nbus   = get(z, "n_buses", 0)
        vmin   = get(z, "vm_min_pu", NaN)
        vmax   = get(z, "vm_max_pu", NaN)
        vminb  = get(z, "vm_min_bus", "")
        vmaxb  = get(z, "vm_max_bus", "")
        imb    = get(z, "max_imbalance_pct", NaN)
        imbb   = get(z, "max_imbalance_bus", "")
        nsh    = get(z, "max_neutral_shift_v", 0.0)
        nshb   = get(z, "max_neutral_shift_bus", "")

        vb_s  = (vbase isa Real && isfinite(vbase) && vbase > 0) ? _fmt_kv(vbase) : "?"
        vmn_s = _fmt_pu_bus(vmin, vminb)
        vmx_s = _fmt_pu_bus(vmax, vmaxb)
        imb_s = (imb isa Real && isfinite(imb)) ?
                "$(round(imb; digits=1)) %$(_bus_tag(imbb))" : "—"
        nsh_s = (nsh isa Real && isfinite(nsh) && nsh > 0) ?
                "$(round(nsh; digits=2)) V$(_bus_tag(nshb))" : "—"

        println(io, "| $flag | `$label` | $vb_s | $nbus | $vmn_s | $vmx_s | $imb_s | $nsh_s |")
    end
    println(io)

    verbose && _sol_md_voltage_zone_buses(zones, io)
end

# Per-bus drill-down, one table per zone, worst-deviation-first. Verbose only.
function _sol_md_voltage_zone_buses(zones, io::IO)
    any(z -> !isempty(get(z, "bus_rows", [])), zones) || return
    println(io, "### Per-bus detail\n")
    for z in zones
        rows = get(z, "bus_rows", nothing)
        (rows isa AbstractVector && !isempty(rows)) || continue
        label = get(z, "label", "?")
        vbase = get(z, "v_base", NaN)
        vb_s  = (vbase isa Real && isfinite(vbase) && vbase > 0) ? _fmt_kv(vbase) : "?"
        println(io, "**Zone `$label`** (base $vb_s):\n")
        println(io, "| St | Bus | Vm min (V) | Vm max (V) | Vm min (pu) | Vm max (pu) | Imbalance | Neutral |")
        println(io, "|:--:|-----|-----------:|-----------:|------------:|------------:|----------:|--------:|")
        for r in rows
            st   = get(r, "status", "ok")
            flag = st == "violation" ? "❌" : st == "active" ? "⚠" : "✅"
            bus  = get(r, "bus", "?")
            lov  = get(r, "vm_min_v", NaN);  hiv = get(r, "vm_max_v", NaN)
            lop  = get(r, "vm_min_pu", NaN); hip = get(r, "vm_max_pu", NaN)
            imb  = get(r, "imbalance_pct", NaN)
            nsh  = get(r, "neutral_shift_v", 0.0)
            lov_s = (lov isa Real && isfinite(lov)) ? "$(round(lov; digits=1))" : "?"
            hiv_s = (hiv isa Real && isfinite(hiv)) ? "$(round(hiv; digits=1))" : "?"
            lop_s = (lop isa Real && isfinite(lop)) ? "$(round(lop; digits=3))" : "?"
            hip_s = (hip isa Real && isfinite(hip)) ? "$(round(hip; digits=3))" : "?"
            imb_s = (imb isa Real && isfinite(imb)) ? "$(round(imb; digits=1)) %" : "—"
            nsh_s = (nsh isa Real && isfinite(nsh) && nsh > 0) ? "$(round(nsh; digits=2)) V" : "—"
            println(io, "| $flag | `$bus` | $lov_s | $hiv_s | $lop_s | $hip_s | $imb_s | $nsh_s |")
        end
        println(io)
    end
end

_fmt_pu_bus(pu, bus) =
    (pu isa Real && isfinite(pu)) ? "$(round(pu; digits=3))$(_bus_tag(bus))" : "?"

_bus_tag(bus) = (bus isa AbstractString && !isempty(bus)) ? " (`$bus`)" : ""

# ── 2b. Voltage bound findings ────────────────────────────────────────────────

function _sol_md_voltage(r::SolutionReport, io::IO)
    volt_findings = filter(f -> f.code in ("E.SOL.VOLT_VIOLATION", "I.SOL.VOLT_ACTIVE"),
                           r.findings)
    isempty(volt_findings) && return
    println(io, "## 2. Voltage Bounds\n")
    println(io, "| Sev | Bus | Terminal/Seq | Flavor | Value | Bound |")
    println(io, "|-----|-----|-------------|---------|-------|-------|")
    for f in volt_findings
        sev  = f.severity == ERROR ? "**E**" : "W"
        bid  = get(f.detail, "bus", "?")
        flav = get(f.detail, "flavour", "vm")
        t    = get(f.detail, "terminal", get(f.detail, "pair",
               get(f.detail, "sequence", "?")))
        val  = get(f.detail, "vm",
               get(f.detail, "vpn",
               get(f.detail, "vpp",
               get(f.detail, "value", NaN))))
        lo   = get(f.detail, "v_min",     get(f.detail, "vpn_min",
               get(f.detail, "vpp_min",   get(f.detail, "bound_min", nothing))))
        hi   = get(f.detail, "v_max",     get(f.detail, "vpn_max",
               get(f.detail, "vpp_max",   get(f.detail, "bound_max", nothing))))
        val_s = isfinite(val) ? "$(round(val; digits=2)) V" : "?"
        lo_s  = lo !== nothing ? "$(round(Float64(lo); digits=2))" : "−∞"
        hi_s  = hi !== nothing ? "$(round(Float64(hi); digits=2))" : "+∞"
        println(io, "| $sev | `$bid` | `$t` | $flav | $val_s | [$lo_s, $hi_s] V |")
    end
    println(io)
end

# ── 3. Thermal limit findings ─────────────────────────────────────────────────

function _sol_md_thermal(r::SolutionReport, io::IO)
    therm_findings = filter(f -> f.code in ("E.SOL.THERMAL_VIOLATION", "I.SOL.THERMAL_ACTIVE"),
                            r.findings)
    if haskey(r.results,:transformer_loading)
        # VA coil evidence has its own table; do not render it as unknown amps.
        filter!(f -> !(f.component_type == :transformer && haskey(f.detail,"s") &&
                      haskey(f.detail,"s_max")),therm_findings)
    end
    isempty(therm_findings) && return
    println(io, "## 3. Thermal Limits\n")
    println(io, "| Sev | Component | ID | Terminal | cm (A) | i\\_max (A) |")
    println(io, "|-----|-----------|----|---------:|-------:|----------:|")
    for f in therm_findings
        sev   = f.severity == ERROR ? "**E**" : "W"
        ctype = string(f.component_type)
        cid   = something(f.component_id, "?")
        t     = get(f.detail, "terminal", "?")
        cm    = get(f.detail, "cm_fr", get(f.detail, "cm", NaN))
        ilim  = get(f.detail, "i_max", NaN)
        cm_s  = isfinite(cm)   ? "$(round(cm;   digits=2))" : "?"
        il_s  = isfinite(ilim) ? "$(round(ilim; digits=2))" : "?"
        println(io, "| $sev | $ctype | `$cid` | `$t` | $cm_s | $il_s |")
    end
    println(io)
end

# ── 4. Generator dispatch findings ────────────────────────────────────────────

function _sol_md_transformer_loading(r::SolutionReport, io::IO)
    loading = get(r.results,:transformer_loading,nothing)
    loading isa Dict || return
    isempty(loading["coils"]) && isempty(loading["unassessed"]) && return
    println(io,"## Transformer Coil Loading\n")
    println(io,"Supplied result evidence: **$(loading["candidate_status"])** ",
        "(termination: `$(loading["termination_status"])`). ",
        "Diagnostic candidates are not physical operating solutions. ",
        "Values and caps are supplied, not independently reconstructed or authenticated.\n")
    fmt(x) = x === nothing ? "unassessed" : string(round(x;digits=3))
    cell(x) = replace(string(x),'|'=>"\\|",'\n'=>" ")
    println(io,"| Transformer | Subtype | Side | Coil | Terminals | S (VA) | Cap (VA) | Utilization | Headroom (VA) | Comparison |")
    println(io,"|---|---|---|---|---|---:|---:|---:|---:|---|")
    for c in loading["coils"]
        terminals = join([t === nothing ? "ground" : string(t) for t in c["terminals"]]," → ")
        println(io,"| $(cell(c["transformer"])) | $(cell(c["subtype"])) | $(cell(c["side"])) | $(cell(c["coil"])) | $(cell(terminals)) | $(fmt(c["s_VA"])) | $(fmt(c["cap_VA"])) | $(fmt(c["utilization"])) | $(fmt(c["headroom_VA"])) | $(c["comparison_status"]) |")
    end
    println(io,"\nAggregate sums of coil |S| by constrained side (not net complex power; sides are not added together):\n")
    println(io,"| Transformer | Side | S sum (VA) | Cap sum (VA) | Utilization | Worst coil utilization | Complete |")
    println(io,"|---|---|---:|---:|---:|---:|---|")
    for g in loading["groups"]
        println(io,"| $(cell(g["transformer"])) | $(cell(g["side"])) | $(fmt(g["s_sum_VA"])) | $(fmt(g["cap_sum_VA"])) | $(fmt(g["utilization"])) | $(fmt(g["max_coil_utilization"])) | $(g["complete"]) |")
    end
    for u in loading["unassessed"]
        println(io,"\n- Unassessed transformer $(cell(u["transformer"])): $(u["reason"]).")
    end
    println(io,"\nThis is separate from the 90% downstream nominal-demand screening warning `W.OPS.XFMR_OVERLOADED`.\n")
end

function _sol_md_generator(r::SolutionReport, io::IO)
    gen_findings = filter(f -> f.code in ("E.SOL.GEN_VIOLATION", "I.SOL.GEN_ACTIVE"),
                          r.findings)
    isempty(gen_findings) && return
    println(io, "## 4. Generator Dispatch\n")
    println(io, "| Sev | Generator | Terminal | Field | Value | Bound |")
    println(io, "|-----|-----------|----------|-------|-------|-------|")
    for f in gen_findings
        sev   = f.severity == ERROR ? "**E**" : "W"
        gid   = something(f.component_id, "?")
        t     = get(f.detail, "terminal", "?")
        field = get(f.detail, "field",    "?")
        v     = get(f.detail, "value",    NaN)
        lo    = get(f.detail, "lo",       nothing)
        hi    = get(f.detail, "hi",       nothing)
        v_s   = isfinite(v) ? _fmt_mw(v) : "?"
        lo_s  = lo !== nothing ? _fmt_mw(Float64(lo)) : "−∞"
        hi_s  = hi !== nothing ? _fmt_mw(Float64(hi)) : "+∞"
        println(io, "| $sev | `$gid` | `$t` | $field | $v_s | [$lo_s, $hi_s] |")
    end
    println(io)
end

# ── 5. Constraint residuals ───────────────────────────────────────────────────

function _sol_md_residuals(r::SolutionReport, io::IO)
    resid_findings = filter(f -> f.code == "E.SOL.LOAD_RESIDUAL", r.findings)
    bal_findings   = filter(f -> f.code == "E.SOL.POWER_BALANCE", r.findings)
    isempty(resid_findings) && isempty(bal_findings) && return
    println(io, "## 5. Constraint Residuals\n")
    if !isempty(bal_findings)
        for f in bal_findings
            println(io, "> ⚠ $(f.message)")
        end
        println(io)
    end
    if !isempty(resid_findings)
        println(io, "| Load | Terminal | |Δp| (W) | |Δq| (var) |")
        println(io, "|------|----------|--------:|----------:|")
        for f in resid_findings
            lid   = something(f.component_id, "?")
            t     = get(f.detail, "terminal", "?")
            p_err = get(f.detail, "p_err",    NaN)
            q_err = get(f.detail, "q_err",    NaN)
            pe_s  = isfinite(p_err) ? "$(round(p_err; digits=3))" : "?"
            qe_s  = isfinite(q_err) ? "$(round(q_err; digits=3))" : "?"
            println(io, "| `$lid` | `$t` | $pe_s | $qe_s |")
        end
        println(io)
    end
end

# ── Optimization fingerprint ──────────────────────────────────────────────────

function _sol_md_optimization(r::SolutionReport, io::IO)
    o = get(r.results, :optimization, nothing)
    (o isa Dict && get(o, "available", false) === true) || return
    println(io, "## Optimization Profile\n")
    _row(k, v) = v === nothing ? nothing : println(io, "| $k | $v |")
    println(io, "| Metric | Value |")
    println(io, "|--------|-------|")
    _row("Variables",              get(o, "n_variables", nothing))
    _row("Equality constraints",   get(o, "n_eq_constraints", nothing))
    _row("Inequality constraints", get(o, "n_ineq_constraints", nothing))
    _row("Variables minus equalities (count proxy)",     get(o, "degrees_of_freedom", nothing))
    _row("Active (binding) constraints", get(o, "n_active", nothing))
    _row("Any assessed inequality binds", get(o, "has_active_inequalities", nothing))
    _row("Strict complementarity screen", get(o, "strict_complementarity", nothing))
    _row("Weakly active inequalities", get(o, "n_weakly_active", nothing))
    _row("Barrier iterations",     get(o, "barrier_iterations", nothing))
    _row("Solve time (s)",         get(o, "solve_time_s", nothing))
    el = get(o, "max_active_elasticity", nothing)
    el === nothing || println(io, "| Max active multiplier elasticity (dimensionless) | $(round(el; sigdigits=4)) |")
    println(io)
end

# ── 6. All findings ───────────────────────────────────────────────────────────

function _sol_md_findings(r::SolutionReport, io::IO; verbose::Bool=true)
    fs = verbose ? r.findings : filter(f -> f.severity != INFO, r.findings)
    isempty(fs) && return
    println(io, "## 6. All Findings\n")
    for f in fs
        sev_label = f.severity == ERROR   ? "**ERROR**" :
                    f.severity == WARNING  ? "**WARN**"  : "INFO"
        id_str = f.component_id !== nothing ? " — $(f.component_type)/`$(f.component_id)`" : ""
        println(io, "- $sev_label `$(f.code)`$id_str  ")
        println(io, "  $(f.message)")
    end
    println(io)
end
