# validation/solution_residuals.jl
#
# Circuit-equation residuals of a supplied result, recomputed from the case.
#
# Checks, all independent of the optimization model that produced the
# result (no JuMP, no solver data):
#
#   nodal balance       Kirchhoff's current law at every reported bus terminal.
#                       The passive network (lines, shunts, capacitors,
#                       transformers) is assembled into the nodal admittance
#                       matrix `Y` of `io/ybus.jl`; `Y·V` at the reported
#                       voltages is the current the passive network draws from
#                       each terminal. The reported device currents (loads,
#                       generators, IBRs, voltage sources), switch currents,
#                       earth currents and feasibility slacks are what is
#                       injected there. Their difference is the residual.
#                       Switches are not merged into nodes: each side of a
#                       closed switch keeps its own row and the reported switch
#                       current enters both. Perfectly grounded terminals keep
#                       a row too, closed by the reported earth current. Only
#                       connections whose current the result does not report
#                       (an autotransformer's or open-delta bank's internal
#                       bond, a line of exactly zero impedance) merge terminals
#                       into one row, which is then counted as a reduced node.
#   ideal connections   The voltages on the two sides of every closed switch,
#                       internal bond and zero-impedance line are equal.
#   line currents       The reported end currents of every line against
#                       `Y_line·[V_from; V_to]` at the reported voltages.
#   transformer currents  The reported winding currents of every transformer
#                       against its winding equations at the reported voltages
#                       and taps (`transformer_windings.jl`).
#   device power        The reported power of every device coil against
#                       V · conj(I) of its reported voltage and current, and a
#                       transformer's reported coil powers and power caps
#                       against its reported currents and the case ratings.
#
# Tolerances. A row's residual is compared with `abs + rtol · scale`. For the
# current checks, `scale` is the sum of the magnitudes of the terms that the
# row adds up: |Y_ij|·|V_j| over the row and the magnitudes of the injected
# currents. It measures the cancellation in evaluating the sum, not a physical
# current: on an unloaded line of 1 mΩ at 1 kV the two admittance terms are
# 1 MA each while no current flows, and the default rtol of 1e-6 then accepts
# a 2 A residual. `current_residual_max_A`, when positive, caps the tolerance
# with an engineering threshold. Every row reports its residual, scale and
# tolerance, so a reader can reproduce the comparison.
#
# What stays unassessed is counted by reason and located, never assumed to
# pass. A row that applies and was not assessed makes the verdict
# indeterminate, whatever the reason: evidence missing from the result (a
# voltage, a device, switch or earth current), a row the checker cannot
# evaluate (a transformer whose windings need an ideal-coupling row, a line
# without an admittance form, a device geometry it does not know, the nodal
# balance when a custom formulation recorded devices whose currents the result
# does not carry), or a check that raised an exception. The one exception is
# `_RESID_INAPPLICABLE_REASONS`: rows with nothing to compare by construction.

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
    cyclic() = [(tm[a], tm[a], tm[b]) for (a, b) in _three_leg_coil_pairs(n)]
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

# The coils the engine builds, read from the case: every coil of a device,
# except a load coil without a setpoint entry. A coil counted here whose
# record is missing from the result is missing evidence.
function _resid_expected_coils(family::Symbol, dev, coils)
    coils === nothing && return nothing
    family === :load || return coils
    n = length(get(dev, "p_nom", Any[]))
    return coils[1:min(end, n)]
end

const _RESID_DEVICE_FIELDS = (
    (:load, "load", "crd", "cid", -1.0),
    (:generator, "generator", "crg", "cig", 1.0),
    (:ibr, "ibr", "cri", "cii", 1.0),
    (:voltage_source, "voltage_source", "cr", "ci", 1.0),
)

"""
    _solution_equation_residuals(net, result, findings; tolerances) -> Dict

Recompute Kirchhoff's current law at every reported bus terminal, the voltage
equality of every ideal connection, the end currents of every line, the
winding currents of every transformer, and the power of every device coil from the case and the reported voltages and
currents. Raises `E.SOL.KCL_RESIDUAL`, `E.SOL.CONNECTION_VOLTAGE_RESIDUAL`,
`E.SOL.BRANCH_CURRENT_RESIDUAL` and `E.SOL.DEVICE_POWER_RESIDUAL`, one
Finding each, listing the worst rows. Returns the summaries under
`"nodal_balance"`, `"ideal_connections"`, `"open_switches"`,
`"line_currents"`, `"transformer_currents"` and `"device_power"`. Each has a `status` (`passed`, `failed`, `not_assessed`,
`not_applicable`) of the rows it assessed, counts its rows, counts the
unassessed rows by reason (`n_unassessed` of them applicable,
`n_missing_evidence` for evidence missing from the result) and locates them in
`unassessed_rows`, and lists its worst rows, each with location, residual, unit,
scale and tolerance.
"""
function _solution_equation_residuals(net::Dict{String,Any}, result::AbstractDict,
                                      findings::Vector{Finding};
                                      tolerances=_solution_tolerances(),
                                      xfmr_units=_transformer_winding_states(net, result))
    out = Dict{String,Any}()
    # A case can be loosely typed or malformed in ways other checks report.
    # A check that cannot run on it is not assessed; it never stops the profile,
    # and it never reads as a pass: how many rows it has is unknown, so the
    # whole check counts as one unassessed row.
    guarded(check, what) = try
        check()
    catch err
        err isa InterruptException && rethrow()
        message = first(sprint(showerror, err), 200)
        Dict{String,Any}("status" => "not_assessed",
            "unassessed_by_reason" => Dict("evaluation_error" => 1),
            "unassessed_rows" => Dict("evaluation_error" => ["every row of this check"]),
            "n_unassessed" => 1, "n_missing_evidence" => 0, "error" => message,
            "reason" => "$what could not be evaluated on this case: $message")
    end
    out["line_currents"] = guarded("the line end currents") do
        _line_current_residuals(net, result, findings, tolerances)
    end
    out["transformer_currents"] = guarded("the transformer winding currents") do
        _transformer_current_residuals(xfmr_units, findings, tolerances)
    end
    out["device_power"] = guarded("the device powers") do
        _device_power_residuals(net, result, findings, tolerances, xfmr_units)
    end
    out["nodal_balance"] = guarded("the nodal admittance matrix") do
        _nodal_balance_residuals(net, result, findings, tolerances, xfmr_units)
    end
    out["ideal_connections"] = guarded("the ideal connections") do
        _connection_voltage_residuals(net, result, findings, tolerances)
    end
    out["open_switches"] = guarded("the open switches") do
        _open_switch_current_residuals(net, result, findings, tolerances)
    end
    return out
end

# Reasons for an unassessed row that mean evidence is missing from the
# result, as opposed to a row outside what the checker models.
const _RESID_MISSING_REASONS = ("missing_voltage", "missing_device_current",
    "missing_line_current", "missing_device_current_or_power",
    "missing_switch_current", "missing_earth_current",
    "missing_winding_current", "missing_transformer_tap", "invalid_transformer_tap")

# Rows with nothing to compare by construction. A coil power the result does
# not supply is computed from its voltage and current (`_derive_device_powers!`),
# so comparing it with V · conj(I) would compare a number with itself. These
# rows reduce the coverage and leave the verdict alone.
const _RESID_INAPPLICABLE_REASONS = ("power_not_supplied",)

# Unassessed rows of one check: reason => locations.
const _SkippedRows = Dict{String,Vector{String}}
_skip!(skipped, reason, location) = (push!(get!(Vector{String}, skipped, reason), location); nothing)
_capped_rows(locations) = sort(locations)[1:min(end, _RESIDUAL_WORST_ROWS)]

# The tolerance of one row: `abs + rtol · scale`, capped by `cap` when positive.
_resid_tolerance(abs_, rtol, scale, cap) = (t = abs_ + rtol * scale; cap > 0 ? min(t, cap) : t)

function _resid_row(location, ids, residual, unit, scale, tolerance)
    row = Dict{String,Any}("location" => location, "residual" => residual, "unit" => unit,
        "scale" => scale, "tolerance" => tolerance,
        # Negated, so that a row whose comparison is undefined (NaN) fails.
        "tolerance_ratio" => residual / tolerance, "failed" => !(residual <= tolerance))
    merge!(row, ids)
    return row
end

function _residual_summary(rows, n_total, unassessed, unit, rtol, atol, definition; cap=0.0)
    sort!(rows; by=r -> -r["tolerance_ratio"])
    n_failed = count(r -> r["failed"], rows)
    n_assessed = length(rows)
    status = n_failed > 0 ? "failed" : n_total == 0 ? "not_applicable" :
             n_assessed == 0 ? "not_assessed" : "passed"
    Dict{String,Any}(
        "status" => status,
        "n_rows" => n_total,
        "n_assessed" => n_assessed,
        "n_failed" => n_failed,
        "unassessed_by_reason" => Dict{String,Int}(k => length(v) for (k, v) in unassessed),
        "unassessed_rows" => Dict{String,Vector{String}}(k => _capped_rows(v) for (k, v) in unassessed),
        "n_unassessed" => sum((length(v) for (k, v) in unassessed if !(k in _RESID_INAPPLICABLE_REASONS)); init=0),
        "n_missing_evidence" => sum((length(v) for (k, v) in unassessed if k in _RESID_MISSING_REASONS); init=0),
        "unit" => unit,
        "max_residual" => isempty(rows) ? nothing : maximum(r["residual"] for r in rows),
        "max_tolerance_ratio" => isempty(rows) ? nothing : rows[1]["tolerance_ratio"],
        "worst" => rows[1:min(end, _RESIDUAL_WORST_ROWS)],
        "rtol" => rtol, "abs" => atol, "engineering_cap" => cap > 0 ? cap : nothing,
        "tolerance_definition" => definition,
    )
end

function _residual_finding!(findings, code, summary, noun, explanation)
    summary["n_failed"] > 0 || return
    w = summary["worst"][1]
    push!(findings, Finding(ERROR, code, :solution, :network, nothing,
        "$(summary["n_failed"]) of $(summary["n_assessed"]) $noun fail: $explanation " *
        "Worst: $(w["location"]), residual " *
        "$(_resid_fmt(w["residual"], w["unit"])) against a tolerance of " *
        "$(_resid_fmt(w["tolerance"], w["unit"])).",
        Dict{String,Any}("n_failed" => summary["n_failed"], "worst" => summary["worst"],
            "rtol" => summary["rtol"], "abs" => summary["abs"], "unit" => summary["unit"])))
end

_resid_fmt(x, unit) = unit == "A" ? _fmt_a(x) : unit == "VA" ? _fmt_va(x) :
                      unit == "V" ? _fmt_v(x) : string(round(x; sigdigits=4), " ", unit)

const _CURRENT_TOLERANCE_DEFINITION =
    "tolerance = abs + rtol * scale, capped by engineering_cap when set; scale is the " *
    "sum of the magnitudes of the terms the row adds up (|Y_ij| |V_j| and injected " *
    "current magnitudes), a measure of cancellation, not a physical current"

function _line_current_residuals(net, result, findings, tol)
    rtol = tol["branch_current_rtol"]; atol = tol["branch_current_abs"]
    cap = tol["current_residual_max_A"]
    linecodes = get(net, "linecode", Dict())
    bus_res = _record(result, "bus")
    line_res = _record(result, "line")
    rows = Dict{String,Any}[]
    unassessed = _SkippedRows()
    n_total = 0
    for (lid, line) in get(net, "line", Dict())
        line isa AbstractDict || continue
        nodes, Y = try
            _line_yprim(line isa Dict{String,Any} ? line : Dict{String,Any}(line), linecodes)
        catch err
            err isa InterruptException && rethrow()
            n_total += 1; _skip!(unassessed, "line_primitive_unavailable", "line '$lid'"); continue
        end
        n = length(nodes) ÷ 2
        if n == 0        # no usable impedance in the case
            n_total += 1; _skip!(unassessed, "line_primitive_unavailable", "line '$lid'"); continue
        end
        V = [_resid_voltage(bus_res, node) for node in nodes]
        rec = _record(line_res, string(lid))
        for k in 1:n, (side, off) in (("fr", 0), ("to", n))
            n_total += 1
            where = "line '$lid' conductor '$(nodes[k][2])' ($side end)"
            reported = _resid_complex(_record(rec, nodes[k][2]), "cr_" * side, "ci_" * side)
            a = k + off
            computed = sum(Y[a, b] * V[b] for b in 1:2n)
            if !isfinite(computed)
                _skip!(unassessed, "missing_voltage", where); continue
            elseif !isfinite(reported)
                _skip!(unassessed, "missing_line_current", where); continue
            end
            scale = sum(abs(Y[a, b] * V[b]) for b in 1:2n) + abs(reported)
            push!(rows, _resid_row(where,
                Dict{String,Any}("line" => string(lid), "terminal" => nodes[k][2], "side" => side),
                abs(reported - computed), "A", scale, _resid_tolerance(atol, rtol, scale, cap)))
        end
    end
    summary = _residual_summary(rows, n_total, unassessed, "A", rtol, atol,
                                _CURRENT_TOLERANCE_DEFINITION; cap)
    _residual_finding!(findings, "E.SOL.BRANCH_CURRENT_RESIDUAL", summary, "line end currents",
        "the reported current differs from the current recomputed from the case " *
        "impedances and the reported voltages.")
    return summary
end

# Terminals merged into one row: connections whose current the result does
# not report. Returns the pairs, for the voltage check, with their kind. A bond
# that cannot be read from its record is passed to `unreadable`.
function _resid_ideal_bonds(net, labels; unreadable=Returns(nothing))
    pairs = Tuple{_Node,_Node,String}[]
    linecodes = get(net, "linecode", Dict())
    for (lid, ln) in get(net, "line", Dict())
        ln isa AbstractDict || continue
        Z, _ = _line_z_complex(ln, linecodes)
        (Z !== nothing && iszero(norm(Z))) || continue
        tmf = string.(get(ln, "terminal_map_from", String[])); tmt = string.(get(ln, "terminal_map_to", String[]))
        for k in 1:min(length(tmf), length(tmt))
            push!(pairs, ((string(ln["bus_from"]), tmf[k]), (string(ln["bus_to"]), tmt[k]), "line '$lid'"))
        end
    end
    xfmrs = get(net, "transformer", Dict())
    read_bond(bond, what) = try
        bond()
    catch err
        err isa InterruptException && rethrow()
        unreadable(what); nothing
    end
    for (xid, x) in get(xfmrs isa AbstractDict ? xfmrs : Dict(), "single_phase_autotransformer", Dict())
        bond = read_bond(() -> _autotransformer_bond(x; neutral_labels=labels), "autotransformer '$xid' reference bond")
        bond === nothing || push!(pairs, (bond[1], bond[2], "autotransformer '$xid' reference bond"))
    end
    for (xid, x) in get(xfmrs isa AbstractDict ? xfmrs : Dict(), "open_delta_regulator", Dict())
        bond = read_bond(() -> _open_delta_bond(x; neutral_labels=labels), "open-delta '$xid' common phase")
        bond === nothing || push!(pairs, (bond[1], bond[2], "open-delta '$xid' common phase"))
    end
    return pairs
end

# Whether the result records devices of a custom formulation. `custom_injection`
# gives their total power and not where they connect or what current each
# terminal carries, so any terminal balance could be missing a term.
function _has_custom_injection(result)
    custom = get(result, "custom_injection", nothing)
    custom !== nothing && !(custom isa Union{AbstractDict,AbstractArray} && isempty(custom))
end

function _nodal_balance_residuals(net, result, findings, tol, xfmr_units)
    rtol = tol["kcl_rtol"]; atol = tol["kcl_abs"]; cap = tol["current_residual_max_A"]

    # Switches stay unmerged and lines are stamped with their own impedance;
    # only a line of exactly zero impedance and the internal bonds merge.
    cutoffs = YbusCutoffs(line_z_ohm=floatmin(Float64))
    base = _ybus_nodes(net; cutoffs, alias_switches=false)
    # Terminals at earth potential get rows of their own, closed by the
    # reported earth currents. Terminals bonded to each other through a
    # connection whose current is not reported (a regulator's shared neutral)
    # share one row: their group has one balance, whichever member carries
    # the earth current.
    nodes = copy(base.nodes); of = copy(base.of)
    at_earth = sort!([k for (k, v) in base.of if v == 0])
    uf = _UF()
    foreach(t -> _uf_find(uf, t), at_earth)
    on_earth = Set(at_earth)
    for (a, b, _) in _resid_ideal_bonds(net, _neutral_labels(net))
        a in on_earth && b in on_earth && _uf_union!(uf, a, b)
    end
    group_row = Dict{_Node,Int}()
    for node in at_earth
        rep_node = _uf_find(uf, node)
        row = get(group_row, rep_node, 0)
        if row == 0
            push!(nodes, rep_node); row = length(nodes); group_row[rep_node] = row
        end
        of[node] = row
    end
    idx = _YbusIndex(nodes, of)
    n = length(nodes)
    n == 0 && return Dict{String,Any}("status" => "not_applicable", "reason" => "the case has no bus terminals",
                                      "n_rows" => 0)
    members = zeros(Int, n)
    for i in values(of); members[i] += 1; end

    blocked = Dict{Int,String}()      # row => why it cannot be assessed
    # A device or switch terminal its bus does not declare has no row to put
    # its current in; the balance there is unassessed rather than dropped.
    undeclared = Set{_Node}()
    row_of(node) = (i = get(of, node, 0); i == 0 && push!(undeclared, node); i)
    block!(node, reason) = (i = row_of(node); i == 0 || get!(blocked, i, reason); nothing)

    # Passive network without transformers, then each transformer on its own
    # so that one unsupported unit blocks its own rows only.
    I = Int[]; J = Int[]; S = ComplexF64[]
    passive = copy(net); delete!(passive, "transformer")
    _stamp_passive!(I, J, S, passive, idx, cutoffs)
    xfmr_res = _record(result, "transformer")
    xfmrs = get(net, "transformer", Dict())
    xlabels = _xfmr_neutral_labels(net)
    unreadable = Set((u.subtype, u.id) for u in xfmr_units if u.states === nothing)
    for (subtype, sub) in (xfmrs isa AbstractDict ? xfmrs : Dict())
        sub isa AbstractDict || continue
        for (xid, x) in sub
            x isa AbstractDict || continue
            # A tap that was a decision enters at its reported value, or at the
            # case's when none is reported, so the balance tests that value
            # along with the currents.
            rec = _record(xfmr_res, string(xid))
            tap_reason, assumed = nothing, false
            prim = try
                x, tap_reason, assumed = _xfmr_at_solved_tap(x isa Dict{String,Any} ? x : Dict{String,Any}(x), subtype, rec)
                subtype == "n_winding" ? nwinding_yprim(x; cutoffs) :
                    transformer_yprim(x, subtype; cutoffs, neutral_labels=xlabels)
            catch err
                err isa ArgumentError || rethrow()
                nothing
            end
            if prim === nothing
                buses = String[string(get(x, k, "")) for k in ("bus_from", "bus_to") if haskey(x, k)]
                for w in get(x, "windings", Any[])
                    w isa AbstractDict && push!(buses, string(get(w, "bus", "")))
                end
                for b in buses, t in get(get(get(net, "bus", Dict()), b, Dict()), "terminal_names", String[])
                    block!((b, string(t)), (subtype, string(xid)) in unreadable ? "transformer_record_unreadable" :
                        assumed ? "missing_transformer_tap" : "transformer_needs_ideal_coupling")
                end
                continue
            end
            xnodes, Y = prim
            isempty(xnodes) && continue
            if tap_reason !== nothing
                foreach(node -> block!(node, tap_reason), xnodes)
                continue
            end
            _scatter!(I, J, S, xnodes, Y, idx)
        end
    end
    Ymat = sparse(I, J, S, n, n)

    bus_res = _record(result, "bus")
    V = [_resid_voltage(bus_res, node) for node in nodes]
    drawn = Ymat * V
    scale = abs.(Ymat) * abs.(V)

    inj = zeros(ComplexF64, n)
    function add!(node, current)
        i = row_of(node)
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
            coils = _resid_expected_coils(family, dev, _resid_coils(family, dev, net, labels, roles))
            rec = get(res, string(id), nothing)
            if coils === nothing || !(rec isa AbstractDict)
                reason = coils === nothing ? "unsupported_device_geometry" : "missing_device_current"
                foreach(t -> block!((bus, t), reason), string.(get(dev, "terminal_map", String[])))
                continue
            end
            for (rkey_coil, t_pos, t_neg) in coils
                coil = get(rec, rkey_coil, nothing)
                current = coil isa AbstractDict ? _resid_complex(coil, rkey, ikey) : complex(NaN, NaN)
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

    # The assembly leaves out a terminal without a row, and its current with it.
    for key in ("shunt", "capacitor"), dev in values(get(net, key, Dict()))
        dev isa AbstractDict || continue
        foreach(t -> row_of((string(get(dev, "bus", "")), string(t))), get(dev, "terminal_map", String[]))
    end

    # Switch currents, positive leaving the from-bus into the switch.
    switch_res = _record(result, "switch")
    for (sid, sw) in get(net, "switch", Dict())
        sw isa AbstractDict || continue
        bfr = string(get(sw, "bus_from", "")); bto = string(get(sw, "bus_to", ""))
        tmf = string.(get(sw, "terminal_map_from", String[])); tmt = string.(get(sw, "terminal_map_to", String[]))
        rec = _record(switch_res, string(sid))
        # A conductor named on one side only has no equation here or in the
        # other switch checks.
        paired = min(length(tmf), length(tmt))
        foreach(t -> block!((bfr, t), "unpaired_switch_conductor"), tmf[paired+1:end])
        foreach(t -> block!((bto, t), "unpaired_switch_conductor"), tmt[paired+1:end])
        for k in 1:paired
            current = _resid_complex(_record(rec, tmf[k]), "cr", "ci")
            if isfinite(current)
                add!((bfr, tmf[k]), -current); add!((bto, tmt[k]), current)
            else
                block!((bfr, tmf[k]), "missing_switch_current"); block!((bto, tmt[k]), "missing_switch_current")
            end
        end
    end

    # Earth currents. The engine earths every perfectly grounded terminal and
    # the neutral of every voltage-source bus, and reports the current from
    # earth into each.
    earthed = Set{_Node}(_ybus_grounded_terminals(net))
    for (_, vs) in get(net, "voltage_source", Dict())
        vs isa AbstractDict || continue
        bus = string(get(vs, "bus", ""))
        tn = _declared_bus_neutral(roles, get(get(net, "bus", Dict()), bus, nothing))
        tn === nothing || push!(earthed, (bus, string(tn)))
    end
    ground_res = _record(result, "ground")
    for node in earthed
        current = _resid_complex(_record(_record(ground_res, node[1]), node[2]), "cg_r", "cg_i")
        isfinite(current) ? add!(node, current) : block!(node, "missing_earth_current")
    end
    # Elastic slack currents of a feasibility OPF are not part of the case.
    # The balance above is that of the physical network; the balance of the
    # relaxed model, with the slacks added, is reported beside it.
    slack = zeros(ComplexF64, n)
    n_slack = 0
    for (bid, terms) in _record(result, "slack_injections")
        terms isa AbstractDict || continue
        for (t, rec) in terms
            rec isa AbstractDict || continue
            current = _resid_complex(rec, "cs_r", "cs_i")
            i = get(of, (string(bid), string(t)), 0)
            (i == 0 || !isfinite(current)) && continue
            slack[i] += current; n_slack += 1
        end
    end

    rows = Dict{String,Any}[]
    unassessed = _SkippedRows()
    terminal(node) = "bus '$(node[1])' terminal '$(node[2])'"
    foreach(node -> _skip!(unassessed, "undeclared_terminal", terminal(node)), undeclared)
    custom = _has_custom_injection(result)
    for i in 1:n
        reduced = members[i] > 1
        where = terminal(nodes[i]) * (reduced ? " (reduced node of $(members[i]) terminals)" : "")
        reason = get(blocked, i, nothing)
        reason === nothing && !isfinite(drawn[i]) && (reason = "missing_voltage")
        reason === nothing && custom && (reason = "custom_injection_current_not_reported")
        if reason !== nothing
            _skip!(unassessed, reason, where); continue
        end
        push!(rows, _resid_row(where,
            Dict{String,Any}("bus" => nodes[i][1], "terminal" => nodes[i][2], "reduced" => reduced),
            abs(drawn[i] - inj[i]), "A", scale[i], _resid_tolerance(atol, rtol, scale[i], cap)))
    end
    summary = _residual_summary(rows, n + length(undeclared), unassessed, "A", rtol, atol,
                                _CURRENT_TOLERANCE_DEFINITION; cap)
    summary["n_reduced_nodes"] = count(>(1), members)
    if n_slack > 0
        assessed = custom ? Int[] : [i for i in 1:n if !haskey(blocked, i) && isfinite(drawn[i])]
        relaxed = isempty(assessed) ? nothing :
            maximum(abs(drawn[i] - inj[i] - slack[i]) / _resid_tolerance(atol, rtol, scale[i] + abs(slack[i]), cap)
                    for i in assessed)
        summary["relaxed_model"] = Dict{String,Any}(
            "note" => "balance with the elastic slack currents of the result added; " *
                      "the status above is that of the physical network, without them",
            "n_slack_terminals" => n_slack,
            "total_slack_magnitude_A" => sqrt(sum(abs2, slack)),
            "max_slack_A" => maximum(abs, slack),
            "max_tolerance_ratio" => relaxed,
            "status" => relaxed === nothing ? "not_assessed" : relaxed <= 1 ? "passed" : "failed")
    end
    _residual_finding!(findings, "E.SOL.KCL_RESIDUAL", summary, "terminal current balances",
        "the reported device, switch and earth currents do not balance the currents the " *
        "passive network draws at the reported voltages (Kirchhoff's current law).")
    return summary
end

# Equal voltages across every connection the checker treats as ideal.
function _connection_voltage_residuals(net, result, findings, tol)
    rtol = tol["connection_voltage_rtol"]; atol = tol["connection_voltage_abs"]
    bus_res = _record(result, "bus")
    unassessed = _SkippedRows()
    pairs = _resid_ideal_bonds(net, _neutral_labels(net);
        unreadable=what -> _skip!(unassessed, "transformer_record_unreadable", what))
    for (sid, sw) in get(net, "switch", Dict())
        sw isa AbstractDict || continue
        _ybus_switch_is_open(sid, sw) && continue
        tmf = string.(get(sw, "terminal_map_from", String[])); tmt = string.(get(sw, "terminal_map_to", String[]))
        for k in 1:min(length(tmf), length(tmt))
            push!(pairs, ((string(sw["bus_from"]), tmf[k]), (string(sw["bus_to"]), tmt[k]), "closed switch '$sid'"))
        end
    end
    n_total = length(pairs) + sum(length, values(unassessed); init=0)
    rows = Dict{String,Any}[]
    for (a, b, what) in pairs
        where = "$what: bus '$(a[1])' terminal '$(a[2])' and bus '$(b[1])' terminal '$(b[2])'"
        va = _resid_voltage(bus_res, a); vb = _resid_voltage(bus_res, b)
        if !(isfinite(va) && isfinite(vb))
            _skip!(unassessed, "missing_voltage", where); continue
        end
        scale = max(abs(va), abs(vb))
        push!(rows, _resid_row(where,
            Dict{String,Any}("connection" => what, "from" => collect(a), "to" => collect(b)),
            abs(va - vb), "V", scale, atol + rtol * scale))
    end
    summary = _residual_summary(rows, n_total, unassessed, "V", rtol, atol,
        "tolerance = abs + rtol * scale, with scale the larger voltage magnitude of the two terminals")
    _residual_finding!(findings, "E.SOL.CONNECTION_VOLTAGE_RESIDUAL", summary, "ideal connections",
        "a closed switch, internal bond or zero-impedance line carries different voltages " *
        "on its two sides.")
    return summary
end

# An open switch carries no current. The nodal balance cannot see a current
# reported through an open switch, because both of its ends receive the same
# current with opposite signs; this check reads it directly.
function _open_switch_current_residuals(net, result, findings, tol)
    atol = tol["branch_current_abs"]
    switch_res = _record(result, "switch")
    rows = Dict{String,Any}[]
    unassessed = _SkippedRows()
    n_total = 0
    for (sid, sw) in get(net, "switch", Dict())
        sw isa AbstractDict || continue
        _ybus_switch_is_open(sid, sw) || continue
        tmf = string.(get(sw, "terminal_map_from", String[])); tmt = string.(get(sw, "terminal_map_to", String[]))
        rec = _record(switch_res, string(sid))
        for k in 1:min(length(tmf), length(tmt))
            n_total += 1
            where = "open switch '$sid' conductor '$(tmf[k])'"
            current = _resid_complex(_record(rec, tmf[k]), "cr", "ci")
            if !isfinite(current)
                _skip!(unassessed, "missing_switch_current", where); continue
            end
            push!(rows, _resid_row(where,
                Dict{String,Any}("switch" => string(sid), "terminal" => tmf[k]),
                abs(current), "A", 0.0, atol))
        end
    end
    summary = _residual_summary(rows, n_total, unassessed, "A", 0.0, atol,
        "tolerance = abs (branch_current_abs); an open switch carries no current")
    _residual_finding!(findings, "E.SOL.OPEN_SWITCH_CURRENT", summary, "open switch conductors",
        "a current is reported through a switch the case declares open.")
    return summary
end

const _RESID_POWER_FIELDS = Dict("load" => ("pd", "qd"), "generator" => ("pg", "qg"),
                                 "ibr" => ("pg", "qg"), "voltage_source" => ("ps", "qs"))

# Reported coil power against V · conj(I): P = Δvr·cr + Δvi·ci and
# Q = Δvi·cr − Δvr·ci, with ΔV the voltage across the coil (to earth when the
# coil has no second terminal). The same expression for every device family;
# the reported current and power share one sign convention per family.
function _device_power_residuals(net, result, findings, tol, xfmr_units)
    rtol = tol["device_power_rtol"]; atol = tol["load_residual_abs"]
    bus_res = _record(result, "bus")
    labels = _neutral_labels(net); roles = _terminal_roles(net)
    rows = Dict{String,Any}[]
    unassessed = _SkippedRows()
    n_total = 0
    # Powers the profiler derived from the primal point (the result did not
    # supply them) equal V·conj(I) by construction; such a row checks nothing.
    derived = Set{String}(get(result, "_derived_from_primal", String[]))
    for (family, key, rkey, ikey, _) in _RESID_DEVICE_FIELDS
        pkey, qkey = _RESID_POWER_FIELDS[key]
        res = _record(result, key)
        for (id, dev) in get(net, key, Dict())
            dev isa AbstractDict || continue
            bus = string(get(dev, "bus", ""))
            coils = _resid_expected_coils(family, dev, _resid_coils(family, dev, net, labels, roles))
            if coils === nothing
                n_total += 1; _skip!(unassessed, "unsupported_device_geometry", "$key '$id'"); continue
            end
            rec = _record(res, string(id))
            for (coil_key, t_pos, t_neg) in coils
                coil = _record(rec, coil_key)
                n_total += 1
                where = "$key '$id' coil '$coil_key'"
                if "$key.$id.$coil_key.$pkey" in derived
                    _skip!(unassessed, "power_not_supplied", where); continue
                end
                current = _resid_complex(coil, rkey, ikey)
                reported = _resid_complex(coil, pkey, qkey)
                dv = _resid_voltage(bus_res, (bus, t_pos)) -
                     (t_neg === nothing ? 0.0 : _resid_voltage(bus_res, (bus, t_neg)))
                if !isfinite(dv)
                    _skip!(unassessed, "missing_voltage", where); continue
                elseif !isfinite(current) || !isfinite(reported)
                    _skip!(unassessed, "missing_device_current_or_power", where); continue
                end
                scale = abs(dv) * abs(current)
                push!(rows, _resid_row(where,
                    Dict{String,Any}("component" => key, "id" => string(id), "terminal" => coil_key),
                    abs(reported - dv * conj(current)), "VA", scale, atol + rtol * scale))
            end
        end
    end
    for unit in xfmr_units
        _transformer_annotation_rows!(unit) do where, w, reported, computed
            n_total += 1
            isfinite(computed) || return _skip!(unassessed, "missing_device_current_or_power", where)
            push!(rows, _resid_row(where,
                Dict{String,Any}("component" => "transformer", "id" => unit.id,
                                 "side" => w.side, "winding" => w.k),
                abs(reported - computed), "VA", computed, atol + rtol * computed))
        end
    end
    summary = _residual_summary(rows, n_total, unassessed, "VA", rtol, atol,
        "tolerance = abs + rtol * scale, with scale = |V| |I| of the coil, or the " *
        "rating of the case for a reported transformer power cap")
    _residual_finding!(findings, "E.SOL.DEVICE_POWER_RESIDUAL", summary, "device coil powers",
        "the reported power differs from V·conj(I) of the reported voltage and current, or a " *
        "reported transformer power cap differs from the rating of the case.")
    return summary
end
