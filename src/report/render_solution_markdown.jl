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

    # Verdict and Operability are an unnumbered preamble. The sections after
    # them are numbered 1..n in the order they are written; a section with
    # nothing to show is skipped and takes no number.
    _sol_md_verdict(report, io)
    _sol_md_operability(report, io)
    sec = Ref(0)
    _sol_md_summary(report, io, sec)
    _sol_md_voltage_zones(report, io, sec; verbose)
    _sol_md_voltage(report, io, sec)
    _sol_md_thermal(report, io, sec)
    _sol_md_transformer_loading(report, io, sec)
    _sol_md_generator(report, io, sec)
    _sol_md_residuals(report, io, sec)
    _sol_md_optimization(report, io, sec)
    _sol_md_findings(report, io, sec; verbose)
end

# Write the heading of the next numbered section.
function _sol_md_heading(io::IO, sec::Base.RefValue{Int}, title::AbstractString)
    sec[] += 1
    println(io, "## ", sec[], ". ", title, "\n")
end

# Severity column of the finding tables: E (bold), W or I.
_sol_md_sev(f::Finding) = f.severity == ERROR ? "**E**" : f.severity == WARNING ? "W" : "I"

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
        println(io, "Operability: ", sm isa AbstractDict ? sm["headline"] :
                    replace(op["status"], "_" => " ") * ".",
                " The Operability section below gives the evidence.")
    end
    inapplicable = get(get(r.results, :solution, Dict()), "inapplicable_limits", [])
    isempty(inapplicable) || println(io, "Limits not applicable: $(length(inapplicable)) declared bus limit(s) on a " *
        "voltage or angle that the grounding fixes; the OPF does not enforce them and they are not part of the verdict.")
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

# ── Operability ───────────────────────────────────────────────────────────────

# The check_operability block, stage by stage: what each stage concluded, the
# number that carries the conclusion, and what it does not establish. Written
# only when the verdict carries the block.
function _sol_md_operability(r::SolutionReport, io::IO)
    v = get(r.results, :verdict, nothing)
    v isa Dict || return
    op = get(v, "operability", nothing)
    op isa AbstractDict || return
    sig(x) = x isa Real ? string(round(x; sigdigits=3)) : "n/a"
    pct(x) = x isa Real ? string(round(100x; sigdigits=3)) * " %" : "n/a"
    words(x) = replace(replace(string(x), "_" => " "), r"\bibrs?\b" => uppercase)
    cell(x) = replace(string(x), "|" => "\\|")      # a table cell: a pipe would end it
    not_run(b) = b isa AbstractDict ?
        words(get(b, "status", "not assessed")) *
            (get(b, "reason", nothing) === nothing ? "" : " ($(words(b["reason"])))") :
        "not run"
    println(io, "## Operability\n")
    sm = get(op, "summary", nothing)
    sm isa AbstractDict && !isempty(sm["headline"]) && println(io, sm["headline"], "\n")
    if op["status"] != "evaluated"
        println(io, "The check did not evaluate the solved point: ", words(op["status"]),
                op["reason"] === nothing ? "" : " ($(words(op["reason"])))", ".\n")
        reasons = get(op, "reasons", nothing)
        if reasons isa AbstractVector && !isempty(reasons)
            for x in first(reasons, 20)
                println(io, "- ", x isa AbstractDict ?
                        "$(words(get(x, "reason", ""))) ($(get(x, "component", "")) " *
                        "$(get(x, "id", ""))): $(get(x, "message", ""))" : string(x))
            end
            length(reasons) > 20 && println(io, "- … $(length(reasons) - 20) more in `reasons`")
            println(io)
        end
    end
    println(io, "Tier: **", get(_TIER_TEXT, op["tier"], words(op["tier"])), "** (`", op["tier"], "`)",
            op["status"] == "evaluated" && op["closure"] !== nothing ? ". Closure: $(words(op["closure"]))." : ".",
            "\n")

    println(io, "| Stage | Outcome | Evidence |")
    println(io, "|-------|---------|----------|")
    res = op["residual"]
    println(io, "| Residual at the solved point | ",
            res isa AbstractDict ? (res["passed"] ? "passed" : "failed") : "not run", " | ",
            res isa AbstractDict ? "$(res["n_failed"]) of $(res["n_rows"]) rows fail; worst " *
                "$(sig(res["worst_residual_A"])) A at $(cell(res["worst_node"])), " *
                "$(sig(res["worst_tolerance_ratio"])) of its tolerance" : "", " |")
    jac = op["jacobian"]
    println(io, "| Jacobian | ",
            op["regular"] === true ? "regular" : op["regular"] === false ? "singular" : not_run(jac),
            op["near_singular"] === true ? ", near singular" : "", " | ",
            jac isa AbstractDict && jac["sigma_min"] isa Real ?
                "smallest singular value $(sig(jac["sigma_min"])) per unit, " *
                "$(sig(jac["sigma_min_ratio"])) of the linear part's" : "", " |")
    kz = op["kantorovich"]
    println(io, "| Kantorovich | ",
            kz isa AbstractDict && get(kz, "outcome", nothing) !== nothing ? words(kz["outcome"]) : not_run(kz),
            " | ", kz isa AbstractDict && kz["existence_radius"] isa Real ?
                "a solution within $(sig(kz["existence_radius"])) per unit, no other within " *
                "$(sig(kz["uniqueness_radius"]))" : "", " |")
    cert = op["certificate"]
    println(io, "| No-load certificate | ",
            cert isa AbstractDict && get(cert, "outcome", nothing) !== nothing ? words(cert["outcome"]) : not_run(cert),
            " | ", cert isa AbstractDict && get(cert, "region", nothing) !== nothing ?
                (cert["region"] == "no_load_uniform" ?
                    "within $(pct(cert["radius"])) of the no-load coil voltages; the solved point " *
                    "is $(pct(cert["candidate_radius"])) from them" :
                    "shifted region around the $(words(cert["region"])) voltages, radius " *
                    "$(sig(cert["radius"])) in units of its shape") *
                (cert["load_scale_lower_bound"] isa Real ?
                    "; every voltage-dependent injection can scale by up to " *
                    "$(sig(cert["load_scale_lower_bound"])) with the certificate holding" : "") : "",
            " |")
    println(io)
    crit = op["critical_buses"]
    isempty(crit) || println(io, "Critical buses (share of the singular vector): ",
        join(("$(c["bus"]) ($(sig(c["share"])))" for c in crit), ", "), ".\n")
    kz isa AbstractDict && kz["existence_radius"] isa Real &&
        println(io, "Kantorovich radii are in per unit of the voltage bases.\n")

    lm = op["limit_margins"]
    println(io, "### First limits\n")
    if sm isa AbstractDict && !isempty(sm["first_limits"])
        println(io, "First-order estimates along the tangent at the solved point, not certified margins.\n")
        println(io, "| Direction | Sense | Limit | Location | Change |")
        println(io, "|-----------|-------|-------|----------|-------:|")
        for f in sm["first_limits"]
            change = f["violated"] ? "already violated" : f["at_limit"] ? "at its limit" :
                "$(sig(100 * f["delta"])) %" * (f["beyond_horizon"] ? " (far)" : "")
            println(io, "| ", f["direction"] == "load" ? "load" : "IBR export", " | ", f["sense"],
                    " | `", f["limit_kind"], "` | ", cell(f["location"]), " | ", change, " |")
        end
        println(io)
        any(f -> f["beyond_horizon"], sm["first_limits"]) && println(io,
            "*Far*: the change exceeds `limit_margin_horizon`, where the first-order value only ",
            "says that the limit is far.\n")
    elseif lm isa AbstractDict && lm["status"] == "assessed"
        println(io, "Limit margins: $(lm["n_limits"]) limit(s) monitored; none is reached in ",
                "either direction to first order.\n")
    else
        println(io, "Limit margins: ", not_run(lm), ".\n")
    end

    gs = op["grid_strength"]
    println(io, "### Grid strength\n")
    if gs isa AbstractDict && gs["status"] == "assessed"
        rated = sort([x for x in gs["ibrs"] if x["scr"] isa Real]; by=x -> x["scr"])
        n_weak = count(x -> x["scr"] < gs["scr_min"], rated)
        println(io, "$(length(rated)) of $(length(gs["ibrs"])) IBR(s) have a short-circuit ratio; ",
                "$n_weak below `scr_min` = $(sig(gs["scr_min"])). Only the impedance modeled in ",
                "the case counts: voltage sources are ideal.\n")
        if !isempty(rated)
            shown = rated[1:min(end, 10)]
            println(io, "| IBR | Bus | SCR | X/R |")
            println(io, "|-----|-----|----:|----:|")
            for x in shown
                println(io, "| ", cell(x["ibr"]), " | ", cell(x["bus"]), " | ", sig(x["scr"]), " | ",
                        sig(x["x_over_r"]), " |")
            end
            length(rated) > length(shown) &&
                println(io, "\nThe $(length(shown)) weakest are shown; the result lists all.")
            println(io)
        end
    else
        println(io, "Grid strength: ", not_run(gs), ".\n")
    end

    rr = op["regulation_reserve"]
    println(io, "### Regulation reserve\n")
    if rr isa AbstractDict && rr["status"] == "assessed"
        g = rr["summary"]
        println(io, "| Quantity | Value |")
        println(io, "|----------|------:|")
        println(io, "| Free taps at a bound | $(g["n_taps_at_limit"]) of $(g["n_free_taps"]) |")
        println(io, "| Coils that cannot inject more Q | $(g["n_coils_q_exhausted_inject"]) of $(g["n_coils"]) |")
        println(io, "| Coils that cannot absorb more Q | $(g["n_coils_q_exhausted_absorb"]) of $(g["n_coils"]) |")
        for (key, label, unit) in (("q_inject_reserve_var", "Reactive injection reserve", "var"),
                                   ("q_absorb_reserve_var", "Reactive absorption reserve", "var"),
                                   ("p_shed_reserve_W", "Active curtailment reserve", "W"))
            g[key] isa Real && println(io, "| $label | $(sig(g[key])) $unit |")
        end
        println(io)
    else
        println(io, "Regulation reserve: ", not_run(rr), ".\n")
    end

    dne = get(op, "does_not_establish", String[])
    if !isempty(dne)
        println(io, "The check does not establish:\n")
        for x in dne
            println(io, "- ", x)
        end
        println(io)
    end
end

# ── Solution summary ──────────────────────────────────────────────────────────

function _sol_md_summary(r::SolutionReport, io::IO, sec::Base.RefValue{Int})
    d = get(r.results, :solution, nothing)
    d isa Dict || return
    _sol_md_heading(io, sec, "Solution Summary")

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
    # Standalone shunts are not branches, so `p_loss` excludes them (#825).
    p_shunt = get(d, "p_shunt", NaN)
    p_dc    = get(d, "p_loss_dc", NaN)
    has_shunt = isfinite(p_shunt) && !iszero(p_shunt)
    has_dc    = isfinite(p_dc) && !iszero(p_dc)
    bal    = get(d, "power_balance_err", NaN)
    q_bal  = get(d, "q_power_balance_err", NaN)

    isfinite(p_gen)  && println(io, "| Total generation | $(_fmt_mw(p_gen)) |")
    isfinite(p_load) && println(io, "| Total load | $(_fmt_mw(p_load)) |")
    # A loss total that the result does not supply is stored as zero. It is
    # unknown, so neither it nor a figure built on it is printed as a number.
    absent = get(d, "derived_not_supplied", String[])
    "losses.p_loss" in absent && (p_loss = lf = NaN;
        println(io, "| Branch losses (P) | not supplied |"))
    assessed = get(d, "power_balance_assessed", true) !== false
    isfinite(p_loss) && println(io, "| Branch losses (P) | $(_fmt_mw(p_loss)) |")
    has_dc           && println(io, "| Branch losses (P), DC share | $(_fmt_mw(p_dc)) |")
    has_shunt        && println(io, "| Shunt dissipation (P) | $(_fmt_mw(p_shunt)) |")
    haskey(d, "p_shunt") && isnan(p_shunt) &&
        println(io, "| Shunt dissipation (P) | not assessed (voltage missing) |")
    has_shunt && assessed && isfinite(p_loss) &&
        println(io, "| Total losses (P) | $(_fmt_mw(p_loss + p_shunt)) |")
    "losses.q_loss" in absent && (q_loss = NaN;
        println(io, "| Branch losses (Q) | not supplied |"))
    isfinite(q_loss) && println(io, "| Branch losses (Q) | $(_fmt_var(q_loss)) |")
    isfinite(lf)     && println(io, "| Branch losses / load | $(_fmt_pct(lf * 100)) |")
    if !assessed
        println(io, "| Active power balance error | not assessed (evidence missing) |")
    elseif isfinite(bal)
        println(io, "| Active power balance error | $(_fmt_mw(bal)) |")
    end
    isfinite(q_bal)  && println(io, "| Reactive power balance error | $(_fmt_var(q_bal)) |")

    vn_v = get(d, "max_neutral_shift_v",   NaN)
    vn_b = get(d, "max_neutral_shift_bus", "")
    if isfinite(vn_v) && vn_v > 0
        println(io, "| Max neutral shift | $(round(vn_v; digits=3)) V (bus `$vn_b`) |")
    end

    println(io)
    if assessed && isfinite(p_loss)
        println(io, "Branch losses cover lines, transformers and DC branches",
            has_shunt ? "; shunt dissipation covers the case's shunts, such as earth electrodes" : "",
            ". The active power balance error is generation − load − branch losses",
            has_shunt ? " − shunt dissipation" : "",
            has_dc ? " + DC share, because converter injections are already net of DC losses" : "",
            ".\n")
    end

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

# ── Voltage zone band ─────────────────────────────────────────────────────────

function _sol_md_voltage_zones(r::SolutionReport, io::IO, sec::Base.RefValue{Int};
                               verbose::Bool=true)
    vz = get(r.results, :voltage_zones, nothing)
    vz isa Dict || return
    zones = get(vz, "zones", nothing)
    (zones isa AbstractVector && !isempty(zones)) || return

    _sol_md_heading(io, sec, "Voltage by Galvanic Zone")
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

# ── Voltage bound findings ────────────────────────────────────────────────────

function _sol_md_voltage(r::SolutionReport, io::IO, sec::Base.RefValue{Int})
    volt_findings = filter(f -> f.code in ("E.SOL.VOLT_VIOLATION", "I.SOL.VOLT_ACTIVE"),
                           r.findings)
    isempty(volt_findings) && return
    _sol_md_heading(io, sec, "Voltage Bounds")
    println(io, "| Sev | Bus | Terminal/Seq | Flavor | Value | Bound |")
    println(io, "|-----|-----|-------------|---------|-------|-------|")
    for f in volt_findings
        sev  = _sol_md_sev(f)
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

# ── Thermal limit findings ────────────────────────────────────────────────────

# The conductor end a thermal finding was checked at. A line records it as
# `endpoint` and a transformer as `side`; a switch has one current for both ends.
function _sol_md_thermal_end(detail)
    e = get(detail, "endpoint", get(detail, "side", nothing))
    e === nothing ? "—" : e == "fr" ? "from" : string(e)
end

# Quantity, value and limit of a thermal finding, with units. The limit field
# says which quantity was checked: `s_max` in VA, otherwise `i_max` in A.
function _sol_md_thermal_values(detail)
    fmt(x, f) = x isa Real && isfinite(x) ? f(Float64(x)) : "?"
    haskey(detail, "s_max") &&
        return "\\|S\\|", fmt(get(detail, "s", nothing), _fmt_va), fmt(detail["s_max"], _fmt_va)
    # A line finding holds the current of its own end only (`cm_fr` or `cm_to`).
    cm = get(detail, "cm_fr", get(detail, "cm_to", get(detail, "cm", nothing)))
    return "I", fmt(cm, _fmt_a), fmt(get(detail, "i_max", nothing), _fmt_a)
end

# One row per finding. The two ends of a line conductor are separate limits
# with separate findings, so both can appear; the End column tells them apart.
function _sol_md_thermal(r::SolutionReport, io::IO, sec::Base.RefValue{Int})
    therm_findings = filter(f -> f.code in ("E.SOL.THERMAL_VIOLATION", "I.SOL.THERMAL_ACTIVE"),
                            r.findings)
    n_all = length(therm_findings)
    if haskey(r.results,:transformer_loading)
        # Coil |S| evidence has its own table.
        filter!(f -> !(f.component_type == :transformer && haskey(f.detail,"s") &&
                      haskey(f.detail,"s_max")),therm_findings)
    end
    isempty(therm_findings) && return
    n_coil = n_all - length(therm_findings)
    _sol_md_heading(io, sec, "Thermal Limits")
    println(io, "| Sev | Component | ID | Terminal | End | Quantity | Value | Limit |")
    println(io, "|-----|-----------|----|----------|-----|----------|------:|------:|")
    for f in therm_findings
        sev   = _sol_md_sev(f)
        ctype = string(f.component_type)
        cid   = something(f.component_id, "?")
        t     = haskey(f.detail, "winding") ? "winding $(f.detail["winding"])" :
                "`$(get(f.detail, "terminal", "?"))`"
        qty, val, lim = _sol_md_thermal_values(f.detail)
        println(io, "| $sev | $ctype | `$cid` | $t | $(_sol_md_thermal_end(f.detail)) ",
                    "| $qty | $val | $lim |")
    end
    println(io)
    n_coil > 0 && println(io, "The thermal counts under Bound status also include ", n_coil,
        " transformer coil apparent-power finding(s), listed under Transformer Coil Loading.\n")
end

# ── Transformer coil loading ──────────────────────────────────────────────────

function _sol_md_transformer_loading(r::SolutionReport, io::IO, sec::Base.RefValue{Int})
    loading = get(r.results,:transformer_loading,nothing)
    loading isa Dict || return
    isempty(loading["coils"]) && isempty(loading["unassessed"]) && return
    _sol_md_heading(io, sec, "Transformer Coil Loading")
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

# ── Generator dispatch findings ───────────────────────────────────────────────

function _sol_md_generator(r::SolutionReport, io::IO, sec::Base.RefValue{Int})
    gen_findings = filter(f -> f.code in ("E.SOL.GEN_VIOLATION", "I.SOL.GEN_ACTIVE"),
                          r.findings)
    isempty(gen_findings) && return
    _sol_md_heading(io, sec, "Generator Dispatch")
    println(io, "| Sev | Generator | Terminal | Field | Value | Bound |")
    println(io, "|-----|-----------|----------|-------|-------|-------|")
    for f in gen_findings
        gid = something(f.component_id, "?")
        t   = get(f.detail, "terminal", "?")
        field, v_s, bound_s = _sol_md_generator_row(f.detail)
        println(io, "| $(_sol_md_sev(f)) | `$gid` | `$t` | $field | $v_s | $bound_s |")
    end
    println(io)
end

# Field label, value and bound of one generator finding, each in its own unit.
# The detail shapes are those `E.SOL.GEN_VIOLATION` and `I.SOL.GEN_ACTIVE`
# write in `solution_check`: a `pg`/`qg` box bound, the apparent-power circle
# (`s`, `s_max`), and a phase or neutral current limit (`i_mag`, `i_max`).
# A field this function does not know is shown as a number without a unit.
function _sol_md_generator_row(d::AbstractDict)
    num(x) = x isa Real && isfinite(x)
    field = get(d, "field", nothing)
    if haskey(d, "i_mag") && haskey(d, "i_max")
        fmt = x -> _fmt_a(Float64(x))
        label = field === nothing ? "\\|I\\|" : string(field)
        return label, num(d["i_mag"]) ? fmt(d["i_mag"]) : "?",
               num(d["i_max"]) ? "≤ " * fmt(d["i_max"]) : "?"
    elseif field === nothing && haskey(d, "s") && haskey(d, "s_max")
        fmt = x -> _fmt_va(Float64(x))
        return "\\|S\\|", num(d["s"]) ? fmt(d["s"]) : "?",
               num(d["s_max"]) ? "≤ " * fmt(d["s_max"]) : "?"
    end
    fmt = field == "pg" ? (x -> _fmt_mw(Float64(x))) :
          field == "qg" ? _fmt_var :
                          (x -> string(round(Float64(x); sigdigits=4)))
    v  = get(d, "value", nothing)
    lo = get(d, "lo",    nothing)
    hi = get(d, "hi",    nothing)
    return something(field, "?"), num(v) ? fmt(v) : "?",
           "[" * (num(lo) ? fmt(lo) : "−∞") * ", " * (num(hi) ? fmt(hi) : "+∞") * "]"
end

# ── Constraint residuals ──────────────────────────────────────────────────────

function _sol_md_residuals(r::SolutionReport, io::IO, sec::Base.RefValue{Int})
    resid_findings = filter(f -> f.code == "E.SOL.LOAD_RESIDUAL", r.findings)
    bal_findings   = filter(f -> f.code == "E.SOL.POWER_BALANCE", r.findings)
    isempty(resid_findings) && isempty(bal_findings) && return
    _sol_md_heading(io, sec, "Constraint Residuals")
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

function _sol_md_optimization(r::SolutionReport, io::IO, sec::Base.RefValue{Int})
    o = get(r.results, :optimization, nothing)
    (o isa Dict && get(o, "available", false) === true) || return
    _sol_md_heading(io, sec, "Optimization Profile")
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

# ── All findings ──────────────────────────────────────────────────────────────

function _sol_md_findings(r::SolutionReport, io::IO, sec::Base.RefValue{Int};
                          verbose::Bool=true)
    fs = verbose ? r.findings : filter(f -> f.severity != INFO, r.findings)
    isempty(fs) && return
    _sol_md_heading(io, sec, "All Findings")
    for f in fs
        sev_label = f.severity == ERROR   ? "**ERROR**" :
                    f.severity == WARNING  ? "**WARN**"  : "INFO"
        id_str = f.component_id !== nothing ? " — $(f.component_type)/`$(f.component_id)`" : ""
        println(io, "- $sev_label `$(f.code)`$id_str  ")
        println(io, "  $(f.message)")
    end
    println(io)
end
