# validation/solution_residuals.jl
#
# Circuit-equation residuals of a supplied result, recomputed from the case.
#
# Two checks, both independent of the optimization model that produced the
# result (no JuMP, no solver data):
#
#   nodal balance    Kirchhoff's current law at every bus terminal. The passive
#                    network (lines, shunts, capacitors, transformers) is
#                    assembled into the nodal admittance matrix `Y` of
#                    `io/ybus.jl`; `Y·V` at the reported voltages is the current
#                    the passive network draws from each node, and the reported
#                    device currents (loads, generators, IBRs, voltage sources,
#                    earth currents, feasibility slacks) are what is injected
#                    there. Their difference is the residual.
#   line currents    The reported end currents of every line against
#                    `Y_line·[V_from; V_to]` at the reported voltages.
#
# A residual is judged against the sum of the magnitudes of the currents that
# meet at the node (or enter the line end), not against the net current: at a
# junction the net current is zero by definition, and a stiff branch turns a
# small voltage error into a large current error in proportion to its own
# admittance.
#
# A third check reads no admittance: the reported power of every device coil
# against V · conj(I) of its reported terminal voltages and current.
#
# What stays unassessed is reported, never assumed to pass: a node touching a
# transformer whose tap was a decision variable or whose primitive needs an
# ideal-coupling row, a node whose voltage or device current is missing, and
# the whole nodal balance when a custom formulation added devices whose
# currents the result does not carry.

const _RESIDUAL_WORST_ROWS = 10

_resid_complex(rec, rkey, ikey) = complex(_evidence(get(rec, rkey, nothing)),
                                          _evidence(get(rec, ikey, nothing)))

# Reported voltage of one bus terminal to earth, NaN when absent.
function _resid_voltage(bus_res, node::_Node)
    rec = _record(_record(bus_res, node[1]), node[2])
    _resid_complex(rec, "vr", "vi")
end

# Coils of a device as (result key, positive terminal, negative terminal or
# nothing). They mirror the engine's stamping (ext/BMOPFOpfExt load.jl,
# generator.jl, ibr.jl, source.jl): the reported coil current flows through
# the device from the negative to the positive terminal for an injecting
# device, and from the positive to the negative terminal for a load.
function _resid_coils(family::Symbol, dev, net, labels, roles)
    tm = string.(get(dev, "terminal_map", String[]))
    isempty(tm) && return Tuple{String,String,Union{String,Nothing}}[]
    n = length(tm)
    cyclic() = [(tm[k], tm[k], tm[mod1(k + 1, n)]) for k in 1:n]
    star() = begin
        np = _neutral_pos(tm, labels)
        tn = np === nothing ? nothing : tm[np]
        [(tm[p], tm[p], tn) for p in _phase_positions(tm, labels)]
    end
    if family === :ibr
        topo = get(dev, "topology", "FOUR_LEG")
        topo == "SINGLE_PHASE" && return n >= 2 ? [(tm[1], tm[1], tm[2])] : nothing
        topo == "THREE_LEG" && return cyclic()
        topo == "FOUR_LEG" && return star()
        return nothing
    elseif family === :voltage_source
        coils = star()
        if !isempty(coils) && coils[1][3] === nothing
            # No neutral in the map: the return path is the bus neutral.
            tn = _declared_bus_neutral(roles, get(get(net, "bus", Dict()), get(dev, "bus", ""), nothing))
            tn === nothing || (coils = [(k, p, string(tn)) for (k, p, _) in coils])
        end
        return coils
    end
    cfg = get(dev, "configuration", "WYE")
    if n == 2 && cfg in ("DELTA", "SINGLE_PHASE")
        return [(tm[1], tm[1], tm[2])]
    elseif cfg == "DELTA"
        return cyclic()
    elseif cfg in ("WYE", "SINGLE_PHASE")
        return star()
    end
    return nothing
end

const _RESID_DEVICE_FIELDS = (
    (:load, "load", "crd", "cid", -1.0),
    (:generator, "generator", "crg", "cig", 1.0),
    (:ibr, "ibr", "cri", "cii", 1.0),
    (:voltage_source, "voltage_source", "cr", "ci", 1.0),
)

"""
    _solution_equation_residuals(net, result, findings; tolerances) -> Dict

Recompute Kirchhoff's current law at every bus terminal and the end currents
of every line from the case and the reported voltages and device currents.
Also compare the reported power of every device coil with `V · conj(I)`.
Raises `E.SOL.KCL_RESIDUAL`, `E.SOL.BRANCH_CURRENT_RESIDUAL` and
`E.SOL.DEVICE_POWER_RESIDUAL`, one Finding each, listing the worst rows.
Returns the summaries under `"nodal_balance"`, `"line_currents"` and
`"device_power"`; each has a `status` of `passed`, `failed` or `not_assessed`
and counts the rows it could not assess by reason.
"""
function _solution_equation_residuals(net::Dict{String,Any}, result::AbstractDict,
                                      findings::Vector{Finding};
                                      tolerances=_solution_tolerances())
    out = Dict{String,Any}()
    # A case can be loosely typed or malformed in ways other checks report.
    # A check that cannot run on it is not assessed; it never stops the profile.
    guarded(check, what) = try
        check()
    catch err
        err isa InterruptException && rethrow()
        Dict{String,Any}("status" => "not_assessed",
            "reason" => "$what could not be evaluated on this case: " *
                        first(sprint(showerror, err), 200))
    end
    out["line_currents"] = guarded("the line end currents") do
        _line_current_residuals(net, result, findings, tolerances)
    end
    out["device_power"] = guarded("the device powers") do
        _device_power_residuals(net, result, findings, tolerances)
    end
    out["nodal_balance"] = guarded("the nodal admittance matrix") do
        _nodal_balance_residuals(net, result, findings, tolerances)
    end
    return out
end

function _residual_summary(status, rows, n_total, n_failed, unassessed, rtol, atol)
    sort!(rows; by=r -> -r["tolerance_ratio"])
    Dict{String,Any}(
        "status" => status,
        "n_rows" => n_total,
        "n_assessed" => n_total - sum(values(unassessed); init=0),
        "n_failed" => n_failed,
        "unassessed_by_reason" => unassessed,
        "max_residual_A" => isempty(rows) ? nothing : maximum(r["residual_A"] for r in rows),
        "max_tolerance_ratio" => isempty(rows) ? nothing : rows[1]["tolerance_ratio"],
        "worst" => rows[1:min(end, _RESIDUAL_WORST_ROWS)],
        "rtol" => rtol,
        "abs_A" => atol,
        "tolerance_definition" => "abs_A + rtol * scale_A, with scale_A the sum of the " *
            "magnitudes of the currents in the row; tolerance_ratio = residual_A / tolerance",
    )
end

function _line_current_residuals(net, result, findings, tol)
    rtol = tol["branch_current_rtol"]; atol = tol["branch_current_abs"]
    linecodes = get(net, "linecode", Dict())
    bus_res = _record(result, "bus")
    line_res = _record(result, "line")
    rows = Dict{String,Any}[]
    unassessed = Dict{String,Int}()
    miss(reason) = (unassessed[reason] = get(unassessed, reason, 0) + 1)
    n_total = 0; n_failed = 0
    for (lid, line) in get(net, "line", Dict())
        line isa AbstractDict || continue
        nodes, Y = try
            _line_yprim(line isa Dict{String,Any} ? line : Dict{String,Any}(line), linecodes)
        catch err
            err isa InterruptException && rethrow()
            n_total += 1; miss("line_primitive_unavailable"); continue
        end
        n = length(nodes) ÷ 2
        n == 0 && continue
        V = [_resid_voltage(bus_res, node) for node in nodes]
        rec = _record(line_res, string(lid))
        for k in 1:n, (side, off) in (("fr", 0), ("to", n))
            n_total += 1
            reported = _resid_complex(_record(rec, nodes[k][2]), "cr_" * side, "ci_" * side)
            a = k + off
            computed = sum(Y[a, b] * V[b] for b in 1:2n)
            scale = sum(abs(Y[a, b] * V[b]) for b in 1:2n) + (isfinite(reported) ? abs(reported) : 0.0)
            if !isfinite(computed)
                miss("missing_voltage"); continue
            elseif !isfinite(reported)
                miss("missing_line_current"); continue
            end
            resid = abs(reported - computed)
            ratio = resid / (atol + rtol * scale)
            failed = ratio > 1
            n_failed += failed
            push!(rows, Dict{String,Any}("line" => string(lid), "terminal" => nodes[k][2],
                "side" => side, "residual_A" => resid, "scale_A" => scale,
                "tolerance_ratio" => ratio, "failed" => failed))
        end
    end
    status = n_failed > 0 ? "failed" : isempty(rows) ? "not_assessed" : "passed"
    summary = _residual_summary(status, rows, n_total, n_failed, unassessed, rtol, atol)
    if n_failed > 0
        w = summary["worst"][1]
        push!(findings, Finding(ERROR, "E.SOL.BRANCH_CURRENT_RESIDUAL", :solution, :network, nothing,
            "$n_failed reported line end current(s) differ from the current recomputed " *
            "from the case impedances and the reported voltages. Worst: line " *
            "'$(w["line"])' terminal '$(w["terminal"])' ($(w["side"]) end), " *
            "$(_fmt_a(w["residual_A"])).",
            Dict{String,Any}("n_failed" => n_failed, "worst" => summary["worst"],
                "rtol" => rtol, "abs_A" => atol)))
    end
    return summary
end

function _nodal_balance_residuals(net, result, findings, tol)
    rtol = tol["kcl_rtol"]; atol = tol["kcl_abs"]
    custom = get(result, "custom_injection", nothing)
    if custom isa AbstractDict && !isempty(custom)
        return Dict{String,Any}("status" => "not_assessed",
            "reason" => "the result records devices of a custom formulation " *
                        "(custom_injection); their terminal currents are not reported")
    end

    # The engine stamps every line with its own impedance, so no line is
    # merged into a node here; only a line of exactly zero impedance is.
    config = deepcopy(_DEFAULT_CONFIG)
    config["domain_rules"]["z_line_min_ohm"] = floatmin(Float64)
    idx = _ybus_nodes(net; config)
    n = length(idx.nodes)
    n == 0 && return Dict{String,Any}("status" => "not_assessed", "reason" => "the case has no bus terminals")

    blocked = Dict{Int,String}()      # row => why it cannot be assessed
    block!(node, reason) = (i = get(idx.of, node, 0); i == 0 || get!(blocked, i, reason); nothing)

    # Passive network without transformers, then each transformer on its own
    # so that one unsupported unit blocks its own rows only.
    I = Int[]; J = Int[]; S = ComplexF64[]
    passive = copy(net); delete!(passive, "transformer")
    _stamp_passive!(I, J, S, passive, idx, config)
    xfmr_res = _record(result, "transformer")
    xfmrs = get(net, "transformer", Dict())
    for (subtype, sub) in (xfmrs isa AbstractDict ? xfmrs : Dict())
        sub isa AbstractDict || continue
        for (xid, x) in sub
            x isa AbstractDict || continue
            rec = _record(xfmr_res, string(xid))
            free_tap = haskey(rec, "tap") || haskey(rec, "tap_ratio")
            nodes, Y = try
                subtype == "n_winding" ? nwinding_yprim(x; config) : transformer_yprim(x, subtype; config)
            catch err
                err isa ArgumentError || rethrow()
                buses = String[string(get(x, k, "")) for k in ("bus_from", "bus_to") if haskey(x, k)]
                for w in get(x, "windings", Any[])
                    w isa AbstractDict && push!(buses, string(get(w, "bus", "")))
                end
                for b in buses, t in get(get(get(net, "bus", Dict()), b, Dict()), "terminal_names", String[])
                    block!((b, string(t)), "transformer_needs_ideal_coupling")
                end
                continue
            end
            isempty(nodes) && continue
            if free_tap
                foreach(node -> block!(node, "transformer_tap_is_a_decision"), nodes)
                continue
            end
            _scatter!(I, J, S, nodes, Y, idx)
        end
    end
    Ymat = sparse(I, J, S, n, n)

    bus_res = _record(result, "bus")
    V = [_resid_voltage(bus_res, node) for node in idx.nodes]
    drawn = Ymat * V
    scale = abs.(Ymat) * abs.(V)

    inj = zeros(ComplexF64, n)
    function add!(node, current)
        i = get(idx.of, node, 0)
        i == 0 && return
        inj[i] += current
        scale[i] += abs(current)
    end
    labels = _neutral_labels(net)
    roles = _terminal_roles(net)
    for (family, key, rkey, ikey, sign) in _RESID_DEVICE_FIELDS
        res = _record(result, key)
        for (id, dev) in get(net, key, Dict())
            dev isa AbstractDict || continue
            bus = string(get(dev, "bus", ""))
            coils = _resid_coils(family, dev, net, labels, roles)
            rec = get(res, string(id), nothing)
            if coils === nothing || !(rec isa AbstractDict)
                reason = coils === nothing ? "unsupported_device_geometry" : "missing_device_current"
                foreach(t -> block!((bus, t), reason), string.(get(dev, "terminal_map", String[])))
                continue
            end
            for (rkey_coil, t_pos, t_neg) in coils
                coil = get(rec, rkey_coil, nothing)
                # A coil the engine did not build (no setpoint entry) has no record.
                coil isa AbstractDict || continue
                current = _resid_complex(coil, rkey, ikey)
                if !isfinite(current)
                    block!((bus, t_pos), "missing_device_current")
                    t_neg === nothing || block!((bus, t_neg), "missing_device_current")
                    continue
                end
                add!((bus, t_pos), sign * current)
                t_neg === nothing || add!((bus, t_neg), -sign * current)
            end
        end
    end
    for (key, rkey, ikey) in (("ground", "cg_r", "cg_i"), ("slack_injections", "cs_r", "cs_i"))
        for (bid, terms) in _record(result, key)
            terms isa AbstractDict || continue
            for (t, rec) in terms
                rec isa AbstractDict || continue
                current = _resid_complex(rec, rkey, ikey)
                isfinite(current) ? add!((string(bid), string(t)), current) :
                    block!((string(bid), string(t)), "missing_device_current")
            end
        end
    end

    # The engine earths the neutral of every voltage-source bus, declared
    # perfectly grounded or not, and reports the earth current there. A result
    # without that current (from another tool, say) cannot close the balance
    # at such a terminal.
    ground_res = _record(result, "ground")
    for (_, vs) in get(net, "voltage_source", Dict())
        vs isa AbstractDict || continue
        bus = string(get(vs, "bus", ""))
        tn = _declared_bus_neutral(roles, get(get(net, "bus", Dict()), bus, nothing))
        tn === nothing && continue
        isfinite(_resid_complex(_record(_record(ground_res, bus), string(tn)), "cg_r", "cg_i")) ||
            block!((bus, string(tn)), "earth_current_not_reported")
    end

    rows = Dict{String,Any}[]
    unassessed = Dict{String,Int}()
    n_failed = 0
    for i in 1:n
        reason = get(blocked, i, nothing)
        reason === nothing && !isfinite(drawn[i]) && (reason = "missing_voltage")
        if reason !== nothing
            unassessed[reason] = get(unassessed, reason, 0) + 1
            continue
        end
        resid = abs(drawn[i] - inj[i])
        ratio = resid / (atol + rtol * scale[i])
        failed = ratio > 1
        n_failed += failed
        push!(rows, Dict{String,Any}("bus" => idx.nodes[i][1], "terminal" => idx.nodes[i][2],
            "residual_A" => resid, "scale_A" => scale[i],
            "tolerance_ratio" => ratio, "failed" => failed))
    end
    status = n_failed > 0 ? "failed" : isempty(rows) ? "not_assessed" : "passed"
    summary = _residual_summary(status, rows, n, n_failed, unassessed, rtol, atol)
    if n_failed > 0
        w = summary["worst"][1]
        push!(findings, Finding(ERROR, "E.SOL.KCL_RESIDUAL", :solution, :network, nothing,
            "Kirchhoff's current law fails at $n_failed bus terminal(s): the reported " *
            "device currents do not balance the currents the passive network draws " *
            "at the reported voltages. Worst: bus '$(w["bus"])' terminal " *
            "'$(w["terminal"])', $(_fmt_a(w["residual_A"])).",
            Dict{String,Any}("n_failed" => n_failed, "worst" => summary["worst"],
                "rtol" => rtol, "abs_A" => atol)))
    end
    return summary
end

const _RESID_POWER_FIELDS = Dict("load" => ("pd", "qd"), "generator" => ("pg", "qg"),
                                 "ibr" => ("pg", "qg"), "voltage_source" => ("ps", "qs"))

# Reported coil power against V · conj(I): P = Δvr·cr + Δvi·ci and
# Q = Δvi·cr − Δvr·ci, with ΔV the voltage across the coil (to earth when the
# coil has no second terminal). The same expression for every device family;
# the reported current and power share one sign convention per family.
function _device_power_residuals(net, result, findings, tol)
    rtol = tol["device_power_rtol"]; atol = tol["load_residual_abs"]
    bus_res = _record(result, "bus")
    labels = _neutral_labels(net); roles = _terminal_roles(net)
    rows = Dict{String,Any}[]
    unassessed = Dict{String,Int}()
    miss(reason) = (unassessed[reason] = get(unassessed, reason, 0) + 1)
    n_total = 0; n_failed = 0
    for (family, key, rkey, ikey, _) in _RESID_DEVICE_FIELDS
        pkey, qkey = _RESID_POWER_FIELDS[key]
        res = _record(result, key)
        for (id, dev) in get(net, key, Dict())
            dev isa AbstractDict || continue
            bus = string(get(dev, "bus", ""))
            coils = _resid_coils(family, dev, net, labels, roles)
            rec = get(res, string(id), nothing)
            (coils === nothing || !(rec isa AbstractDict)) && continue
            for (coil_key, t_pos, t_neg) in coils
                coil = get(rec, coil_key, nothing)
                coil isa AbstractDict || continue
                n_total += 1
                current = _resid_complex(coil, rkey, ikey)
                reported = _resid_complex(coil, pkey, qkey)
                dv = _resid_voltage(bus_res, (bus, t_pos)) -
                     (t_neg === nothing ? 0.0 : _resid_voltage(bus_res, (bus, t_neg)))
                if !isfinite(dv)
                    miss("missing_voltage"); continue
                elseif !isfinite(current) || !isfinite(reported)
                    miss("missing_device_current_or_power"); continue
                end
                computed = dv * conj(current)
                resid = abs(reported - computed)
                ratio = resid / (atol + rtol * abs(dv) * abs(current))
                failed = ratio > 1
                n_failed += failed
                push!(rows, Dict{String,Any}("component" => key, "id" => string(id),
                    "terminal" => coil_key, "residual_VA" => resid,
                    "scale_VA" => abs(dv) * abs(current), "tolerance_ratio" => ratio,
                    "failed" => failed))
            end
        end
    end
    status = n_failed > 0 ? "failed" : isempty(rows) ? "not_assessed" : "passed"
    sort!(rows; by=r -> -r["tolerance_ratio"])
    summary = Dict{String,Any}(
        "status" => status, "n_rows" => n_total,
        "n_assessed" => n_total - sum(values(unassessed); init=0), "n_failed" => n_failed,
        "unassessed_by_reason" => unassessed,
        "max_residual_VA" => isempty(rows) ? nothing : maximum(r["residual_VA"] for r in rows),
        "max_tolerance_ratio" => isempty(rows) ? nothing : rows[1]["tolerance_ratio"],
        "worst" => rows[1:min(end, _RESIDUAL_WORST_ROWS)],
        "rtol" => rtol, "abs_VA" => atol,
        "tolerance_definition" => "abs_VA + rtol * scale_VA, with scale_VA = |V| * |I| of the coil")
    if n_failed > 0
        w = summary["worst"][1]
        push!(findings, Finding(ERROR, "E.SOL.DEVICE_POWER_RESIDUAL", :solution, :network, nothing,
            "$n_failed reported device coil power(s) differ from V·conj(I) of the " *
            "reported voltage and current. Worst: $(w["component"]) '$(w["id"])' " *
            "terminal '$(w["terminal"])', $(_fmt_va(w["residual_VA"])).",
            Dict{String,Any}("n_failed" => n_failed, "worst" => summary["worst"],
                "rtol" => rtol, "abs_VA" => atol)))
    end
    return summary
end
