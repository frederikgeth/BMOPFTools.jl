# validation/solution_residuals.jl
#
# Circuit-equation residuals of a supplied result, recomputed from the case.
#
# Checks. They are independent of the JuMP model that produced the result, and use
# no solver data, but not of the helpers that read the case, which the extension
# shares (`_neutral_pos`, `_phase_positions`, `_pattern_keys_to_matrix`,
# `_xfmr_neutral_grounding`): an error there is in the model and in its check.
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
#   derived currents    Currents the result may supply although the voltages and
#                       the case determine them: the terminal currents of a
#                       capacitor and the current a line or transformer passes
#                       into earth. No balance reads them, so a wrong one shows
#                       only here. One that is not supplied is not a row.
#   device power        The reported power of every device coil against
#                       V · conj(I) of its reported voltage and current, a
#                       transformer's reported coil powers and power caps
#                       against its reported currents and the case ratings, and
#                       the losses, capacitor reactive powers and DC port powers
#                       the result supplies against their recomputed values.
#
# Tolerances. A voltage row compares its residual with `abs + rtol · scale`. The
# power of a device coil has that limit and a smaller absolute part to pass
# (`_power_limits`). A current row has two limits (`_current_limits`):
#
#   limit     = abs + rtol · scale
#   tolerance = abs + min(rtol · scale, max(current_resolution_rtol · current, current_resolution_A))
#
# `scale` adds up the magnitudes of the terms the row computes its currents from,
# |Y_ij|·|V_j| and the reported currents. It measures how far a relative error `rtol`
# in the reported voltages can move the sum, and is no physical current: on an
# unloaded line of 1 mΩ at 1 kV the two admittance terms are 1 MA each. `current`
# adds up the magnitudes of the physical currents that the row compares. A row fails
# beyond its limit and passes within its tolerance. Between the two, the residual is
# more than a small part of the physical current, and a voltage error could explain
# it: the row shows neither an error nor agreement and is not assessed
# (`voltages_do_not_resolve_current`). `current_residual_max_A`, when positive, caps
# both. Every row reports its residual, current, scale, tolerance and limit, so a
# reader can reproduce the comparison.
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

_default_configuration(family) = family === :ibr ? "FOUR_LEG" : "WYE"

# How the coils of a device lie on its terminal map: `:pair` (one coil across two
# terminals), `:cyclic` (each terminal against the next) or `:star` (each phase
# against the neutral, or against earth without one). `nothing` when unknown.
function _coil_shape(family::Symbol, config, n::Integer)
    if family === :ibr
        config == "SINGLE_PHASE" && return n >= 2 ? :pair : nothing
        return config == "THREE_LEG" ? :cyclic : config == "FOUR_LEG" ? :star : nothing
    end
    family === :voltage_source && return :star
    n == 2 && config in ("DELTA", "SINGLE_PHASE") && return :pair
    return config == "DELTA" ? :cyclic : config in ("WYE", "SINGLE_PHASE") ? :star : nothing
end

# The coils as positions `(positive, negative)` in the terminal map; 0 is earth.
function _coil_positions(shape::Symbol, map, labels)
    shape === :pair && return [(1, 2)]
    shape === :cyclic && return _three_leg_coil_pairs(length(map))
    n = something(_neutral_pos(map, labels), 0)
    return [(p, n) for p in _phase_positions(map, labels)]
end

# Coils of a device as (result key, positive terminal, negative terminal or
# nothing). They mirror the engine's stamping (ext/BMOPFOpfExt load.jl,
# generator.jl, ibr.jl, source.jl): the reported coil current flows through
# the device from the negative to the positive terminal for an injecting
# device, and from the positive to the negative terminal for a load.
function _resid_coils(family::Symbol, dev, net, labels, roles)
    tm = string.(get(dev, "terminal_map", String[]))
    isempty(tm) && return Tuple{String,String,Union{String,Nothing}}[]
    shape = _coil_shape(family, get(dev, family === :ibr ? "topology" : "configuration",
                                    _default_configuration(family)), length(tm))
    shape === nothing && return nothing
    coils = Tuple{String,String,Union{String,Nothing}}[(tm[p], tm[p], n == 0 ? nothing : tm[n])
                                                       for (p, n) in _coil_positions(shape, tm, labels)]
    if family === :voltage_source && !isempty(coils) && coils[1][3] === nothing
        # No neutral in the map: the return path is the bus neutral.
        tn = _declared_bus_neutral(roles, get(get(net, "bus", Dict()), get(dev, "bus", ""), nothing))
        tn === nothing || (coils = [(k, p, string(tn)) for (k, p, _) in coils])
    end
    return coils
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
winding currents of every transformer, the derived currents the result supplies
(capacitors, currents into earth), and the power of every device coil from the
case and the reported voltages and currents. Raises `E.SOL.KCL_RESIDUAL`, `E.SOL.CONNECTION_VOLTAGE_RESIDUAL`,
`E.SOL.BRANCH_CURRENT_RESIDUAL` and `E.SOL.DEVICE_POWER_RESIDUAL`, one
Finding each, listing the worst rows. Returns the summaries under
`"nodal_balance"`, `"ideal_connections"`, `"open_switches"`,
`"line_currents"`, `"transformer_currents"`, `"derived_currents"` and
`"device_power"`. Each has a `status` (`passed`, `failed`, `not_assessed`,
`not_applicable`) of the rows it assessed, counts its rows, counts the
unassessed rows by reason (`n_unassessed` of them applicable,
`n_missing_evidence` for evidence missing from the result) and locates them in
`unassessed_rows`, and lists its worst rows, each with location, residual, unit,
scale and tolerance.
"""
function _solution_equation_residuals(net::Dict{String,Any}, result::AbstractDict,
                                      findings::Vector{Finding};
                                      tolerances=_solution_tolerances(),
                                      xfmr_units=_transformer_winding_states(net, result),
                                      incomplete_case::Bool=false)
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
    derived = _DerivedRows()
    # A case that cannot be read leaves the balance unassessed, with this exception.
    network = try
        _SolvedNetwork(net, result, xfmr_units)
    catch err
        err isa InterruptException && rethrow()
        err
    end
    out["line_currents"] = guarded("the line end currents") do
        _line_current_residuals(net, result, findings, tolerances, network; derived)
    end
    out["transformer_currents"] = guarded("the transformer winding currents") do
        _transformer_current_residuals(xfmr_units, findings, tolerances)
    end
    out["derived_currents"] = guarded("the derived currents") do
        _derived_current_residuals(net, result, findings, tolerances, xfmr_units, derived)
    end
    out["device_power"] = guarded("the device powers") do
        _device_power_residuals(net, result, findings, tolerances, xfmr_units; derived)
    end
    out["nodal_balance"] = guarded("the nodal admittance matrix") do
        network isa Exception && throw(network)
        _nodal_balance_residuals(net, result, findings, tolerances, xfmr_units, network; incomplete_case)
    end
    out["ideal_connections"] = guarded("the ideal connections") do
        _connection_voltage_residuals(net, result, findings, tolerances, network)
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

# `abs + rtol · scale`, capped by `cap` when positive.
_resid_tolerance(abs_, rtol, scale, cap) = (t = abs_ + rtol * scale; cap > 0 ? min(t, cap) : t)

# The `(tolerance, limit)` of a current row; `name` is "kcl" or "branch_current".
# See the head of this file.
function _current_limits(tol, name, current, scale)
    abs_, rtol, cap = tol[name * "_abs"], tol[name * "_rtol"], tol["current_residual_max_A"]
    resolved = max(tol["current_resolution_rtol"] * current, tol["current_resolution_A"])
    return _resid_tolerance(abs_, 1.0, min(rtol * scale, resolved), cap), _resid_tolerance(abs_, rtol, scale, cap)
end

# The `(tolerance, limit)` of the power of a device coil, in both of its checks: against
# the setpoint and against V · conj(I). Between them the row is not assessed. The
# limit's 1 W is far more than a solver leaves, and most of the power of a small load.
# The relative part of the tolerance is that of the setpoint in both checks, so that
# V · conj(I) is judged more strictly than its limit only for a small coil.
function _power_limits(tol, rtol, scale)
    limit = tol["load_residual_abs"] + rtol * scale
    return min(limit, tol["power_resolution_W"] + max(rtol, tol["load_residual_rtol"]) * scale), limit
end

# Add to `current[of_node[k]]` the magnitude of each line current at node `k`, from the
# node voltages `v`. The lines are those that `_stamp_lines!` stamps.
function _add_line_currents!(current, t::NetworkTables, blocks, cutoffs, of_node, v)
    term(y, x) = iszero(y) ? 0.0im : y * x      # as in the assembly, which drops zeros
    for i in eachindex(t.line.id)
        row, len = _line_impedance(t, i)
        block = blocks[row]::_LineBlock
        (len == 0 || block.z_norm * len < cutoffs.line_z_ohm) && continue
        from, to = t.line.terminal_map_from[i], t.line.terminal_map_to[i]
        for (near, far, shunt) in ((from, to, block.y_from), (to, from, block.y_to)), a in axes(block.ys, 1)
            of_node[near[a]] == 0 && continue
            total = 0.0im
            for b in axes(block.ys, 2)
                ys = block.ys[a, b] / len
                total += term(ys + shunt[a, b] * len, v[near[b]]) - term(ys, v[far[b]])
            end
            current[of_node[near[a]]] += abs(total)
        end
    end
end

# The same for an element with the primitive `Y` over `rows`, 0 being a node at earth.
function _add_element_currents!(current, rows, Y, v)
    for a in eachindex(rows)
        rows[a] == 0 && continue
        total = 0.0im
        for b in eachindex(rows)
            rows[b] == 0 || iszero(Y[a, b]) || (total += Y[a, b] * v[rows[b]])
        end
        current[rows[a]] += abs(total)
    end
end

# One assessed row. A large network has millions, and only the worst are reported, so a
# row keeps numbers and `describe() -> (location, ids)`, which names it when it is.
struct _ResidRow
    describe::Function
    residual::Float64
    scale::Float64
    tolerance::Float64
    current::Float64      # the physical current of a current row, else NaN
    limit::Float64        # the residual fails beyond it; between the two it is not assessed
end
_ResidRow(describe, residual, scale, tolerance) = _ResidRow(describe, residual, scale, tolerance, NaN, tolerance)
function _current_row(describe, residual, current, scale, tol, name)
    tolerance, limit = _current_limits(tol, name, current, scale)
    return _ResidRow(describe, residual, scale, tolerance, current, limit)
end
_tolerance_ratio(r::_ResidRow) = r.residual / r.tolerance
# Negated, so that a row whose comparison is undefined (NaN) fails.
_row_failed(r::_ResidRow) = !(r.residual <= r.limit)
_row_unresolved(r::_ResidRow) = r.tolerance < r.residual <= r.limit

function _row_record(r::_ResidRow, unit)
    location, ids = r.describe()
    isnan(r.current) || (ids["current"] = r.current)
    isnan(r.current) && r.limit == r.tolerance || (ids["failure_limit"] = r.limit)
    return merge!(Dict{String,Any}("location" => location, "residual" => r.residual, "unit" => unit,
        "scale" => r.scale, "tolerance" => r.tolerance, "tolerance_ratio" => _tolerance_ratio(r),
        "failed" => _row_failed(r)), ids)
end

# The rows with the largest ratios, in that order; equal ones stay in the order given.
function _worst_rows(rows, unit)
    order = collect(eachindex(rows))
    worst = partialsort!(order, 1:min(length(rows), _RESIDUAL_WORST_ROWS);
                         by=i -> (-_tolerance_ratio(rows[i]), i))
    return Dict{String,Any}[_row_record(rows[i], unit) for i in worst]
end

function _residual_summary(rows, n_total, unassessed, unit, rtol, atol, definition; cap=0.0,
                           unresolved_reason="voltages_do_not_resolve_current")
    unresolved = filter(_row_unresolved, rows)
    if !isempty(unresolved)
        foreach(r -> _skip!(unassessed, unresolved_reason, r.describe()[1]), unresolved)
        rows = filter(!_row_unresolved, rows)
    end
    worst = _worst_rows(rows, unit)
    n_failed = count(_row_failed, rows)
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
        "max_residual" => isempty(rows) ? nothing : maximum(r.residual for r in rows),
        "max_tolerance_ratio" => isempty(rows) ? nothing : worst[1]["tolerance_ratio"],
        "worst" => worst,
        "worst_unresolved" => _worst_rows(unresolved, unit),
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
    "a row fails beyond failure_limit = abs + rtol * scale, and passes within tolerance = abs + " *
    "min(rtol * scale, max(current_resolution_rtol * current, current_resolution_A)), both capped " *
    "by engineering_cap when set; between the two it is not assessed. scale is the sum of the " *
    "magnitudes of the terms the row adds up (|Y_ij| |V_j| and current magnitudes), a measure of " *
    "cancellation; current is that of the physical currents it compares"

# The passive network that the balance is evaluated on, as tables, with the reported
# voltage of every node. `added` marks the nodes that `_with_declared_terminals` added.
struct _SolvedNetwork
    system::_PassiveSystem
    added::Vector{Bool}
    bus_row::Dict{String,Int32}
    v::Vector{ComplexF64}
end

function _SolvedNetwork(net, result, xfmr_units)
    # Switches stay unmerged and lines are stamped with their own impedance;
    # only a line of exactly zero impedance and the internal bonds merge.
    cutoffs = YbusCutoffs(line_z_ohm=floatmin(Float64))
    _validate_nw_ybus_references(net)
    # A transformer that cannot be read blocks its own rows of the balance, not every row.
    complete, added = _with_declared_terminals(_without_transformers(net, _unreadable_transformers(xfmr_units)))
    system = _PassiveSystem(complete; cutoffs, alias_switches=false)
    t = system.tables
    bus_res = _record(result, "bus")
    v = Vector{ComplexF64}(undef, length(t.node.bus))
    for (b, id) in enumerate(t.bus.id)
        rec = _record(bus_res, id)
        for n in bus_nodes(t, b)
            v[n] = _resid_complex(_record(rec, t.node.terminal[n]), "vr", "vi")
        end
    end
    of_added = isempty(added) ? fill(false, length(v)) : Bool[_node_name(t, n) in added for n in eachindex(v)]
    return _SolvedNetwork(system, of_added, Dict{String,Int32}(id => b for (b, id) in enumerate(t.bus.id)), v)
end

_unreadable_transformers(units) = Set((u.subtype, u.id) for u in units if u.states === nothing)

# The node of a bus terminal, or 0.
function _node_number(s::_SolvedNetwork, bus, terminal)
    b = get(s.bus_row, bus, Int32(0))
    return b == 0 ? Int32(0) : _find_node(s.system.tables.node.terminal, bus_nodes(s.system.tables, b), terminal)
end

# `network` is a `_SolvedNetwork`, or anything else when the case has a fault that keeps
# it from being read as one. Each line is then read from its record, so that a fault
# costs only its own rows.
function _line_current_residuals(net, result, findings, tol, network; derived=_DerivedRows())
    line_res = _record(result, "line")
    rows = _ResidRow[]
    unassessed = _SkippedRows()
    n_total = 0
    _each_line(net, result, network) do id, line
        rec = _record(line_res, id)
        n_total += line === nothing ? (_skip!(unassessed, "line_primitive_unavailable", "line '$id'"); 1) :
            _add_line_rows!(rows, unassessed, derived, id, line.terminals, line.Y, line.V, rec, tol)
    end
    summary = _residual_summary(rows, n_total, unassessed, "A", tol["branch_current_rtol"], tol["branch_current_abs"],
                                _CURRENT_TOLERANCE_DEFINITION; cap=tol["current_residual_max_A"])
    _residual_finding!(findings, "E.SOL.BRANCH_CURRENT_RESIDUAL", summary, "line end currents",
        "the reported current differs from the current recomputed from the case " *
        "impedances and the reported voltages.")
    return summary
end

# Call `f(id, (; terminals, Y, V))` for every line: its from-side terminals, its
# admittance block over [from; to] and the reported voltages there. `f(id, nothing)`
# for a line without an admittance form.
function _each_line(f, net, result, network::_SolvedNetwork)
    (; tables, blocks, cutoffs) = network.system
    v, line = network.v, tables.line
    for i in eachindex(line.id)
        row, len = _line_impedance(tables, i)
        block = blocks[row]::_LineBlock
        from, to = line.terminal_map_from[i], line.terminal_map_to[i]
        n = size(block.ys, 1)
        if length(from) == length(to) == n && isempty(_joined_conductors(block, len, cutoffs))
            ys = block.ys ./ len
            f(line.id[i], (; terminals=String[tables.node.terminal[k] for k in from],
                Y=[ys .+ block.y_from .* len  -ys; -ys  ys .+ block.y_to .* len],
                V=ComplexF64[v[k] for side in (from, to) for k in side]))
        else
            f(line.id[i], nothing)
        end
    end
end
function _each_line(f, net, result, _)
    lines, linecodes = get(net, "line", Dict()), get(net, "linecode", Dict())
    bus_res = _record(result, "bus")
    for id in sort!(collect(keys(lines)))
        record = lines[id]
        record isa AbstractDict || continue
        nodes, Y = try
            _line_yprim(record isa Dict{String,Any} ? record : Dict{String,Any}(record), linecodes)
        catch err
            err isa InterruptException && rethrow()
            (_Node[], zeros(ComplexF64, 0, 0))
        end
        # Without a block there is no usable impedance in the case.
        f(string(id), isempty(nodes) ? nothing : (; terminals=String[t for (_, t) in nodes[1:end÷2]], Y,
            V=ComplexF64[_resid_voltage(bus_res, node) for node in nodes]))
    end
end

# Compare the end currents of one line, and what else its record states. Returns the
# number of end currents.
function _add_line_rows!(rows, unassessed, derived, id::String, terminals::Vector{String},
                         Y::Matrix{ComplexF64}, V::Vector{ComplexF64}, rec, tol)
    n = length(terminals)
    records = [_record(rec, t) for t in terminals]
    reported = ComplexF64[_resid_complex(records[k], "cr_" * side, "ci_" * side) for side in ("fr", "to") for k in 1:n]
    if haskey(rec, "ground") || haskey(rec, "loss")
        _derived_element_rows!(derived, "line", id, rec, _element_flow(Y, V, tol), nothing, tol)
        _derived_throughput_row!(derived, id, rec, V, reported, tol)
    end
    for a in 1:2n
        terminal, side = terminals[mod1(a, n)], a <= n ? "fr" : "to"
        describe() = ("line '$id' conductor '$terminal' ($side end)",
                      Dict{String,Any}("line" => id, "terminal" => terminal, "side" => side))
        computed, scale = 0.0im, abs(reported[a])
        for b in 1:2n
            term = Y[a, b] * V[b]
            computed += term; scale += abs(term)
        end
        if !isfinite(computed)
            _skip!(unassessed, "missing_voltage", describe()[1])
        elseif !isfinite(reported[a])
            _skip!(unassessed, "missing_line_current", describe()[1])
        else
            push!(rows, _current_row(describe, abs(reported[a] - computed), abs(reported[a]) + abs(computed), scale,
                                     tol, "branch_current"))
        end
    end
    return 2n
end

# The lines of exactly zero impedance, as `(id, record)`.
function _zero_impedance_lines(net, network::_SolvedNetwork)
    t, blocks = network.system.tables, network.system.blocks
    return ((t.line.id[i], net["line"][t.line.id[i]]) for i in eachindex(t.line.id)
            if ((row, len) = _line_impedance(t, i); iszero(blocks[row].z_norm * len)))
end
function _zero_impedance_lines(net, _)
    linecodes = get(net, "linecode", Dict())
    return ((id, line) for (id, line) in get(net, "line", Dict())
            if line isa AbstractDict && (Z = _line_z_complex(line, linecodes)[1]; Z !== nothing && iszero(norm(Z))))
end

# Terminals merged into one row: connections whose current the result does
# not report. Returns the pairs, for the voltage check, with their kind. A bond
# that cannot be read from its record is passed to `unreadable`.
function _resid_ideal_bonds(net, labels, network; unreadable=Returns(nothing))
    pairs = Tuple{_Node,_Node,String}[]
    for (lid, ln) in _zero_impedance_lines(net, network)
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

# Union-find over terminals.
mutable struct _UF
    parent::Dict{_Node,_Node}
end
_UF() = _UF(Dict{_Node,_Node}())

function _uf_find(uf::_UF, x::_Node)
    haskey(uf.parent, x) || (uf.parent[x] = x)
    root = x
    while uf.parent[root] != root
        root = uf.parent[root]
    end
    # path compression
    while uf.parent[x] != root
        uf.parent[x], x = root, uf.parent[x]
    end
    root
end

function _uf_union!(uf::_UF, a::_Node, b::_Node)
    ra, rb = _uf_find(uf, a), _uf_find(uf, b)
    ra == rb && return
    # Deterministic representative: smaller (bus, terminal) wins, so the choice
    # of node label is independent of insertion order.
    ra < rb ? (uf.parent[rb] = ra) : (uf.parent[ra] = rb)
end

function _without_transformers(net, units)
    isempty(units) && return net
    out = copy(net)
    out["transformer"] = Dict{String,Any}(subtype => Dict{String,Any}(
        id => x for (id, x) in sub if !((subtype, id) in units)) for (subtype, sub) in net["transformer"])
    return out
end

# The case with every terminal that a passive element names declared at its bus, and
# the terminals that this added. The added ones are at earth, so they have no row.
# The tables refuse an undeclared terminal; the balance reports it as unassessed.
# A bus keeps its terminals only: the balance needs nothing else of it.
function _with_declared_terminals(net)
    declared = Dict{String,Vector{String}}(id => string.(get(bus, "terminal_names", String[]))
                                           for (id, bus) in get(net, "bus", Dict()))
    added = Set{_Node}()
    function declare!(bus, terminals)
        names = get!(() -> String[], declared, string(bus))
        for t in string.(terminals)
            t in names || (push!(names, t); push!(added, (string(bus), t)))
        end
    end
    elements(c) = (x for x in values(c) if x isa AbstractDict)
    for (id, bus) in get(net, "bus", Dict())
        declare!(id, get(bus, "perfectly_grounded_terminals", String[]))
    end
    two_sided = Any[get(net, "line", Dict()), get(net, "switch", Dict()),
                    elements(get(net, "transformer", Dict()))...]
    for c in two_sided, x in elements(c), side in ("from", "to")
        haskey(x, "bus_$side") && declare!(x["bus_$side"], get(x, "terminal_map_$side", String[]))
    end
    for c in ("shunt", "capacitor"), x in elements(get(net, c, Dict()))
        haskey(x, "bus") && declare!(x["bus"], get(x, "terminal_map", String[]))
    end
    earthed = Dict{String,Vector{String}}(id => string.(get(bus, "perfectly_grounded_terminals", String[]))
                                          for (id, bus) in get(net, "bus", Dict()))
    foreach(((id, t),) -> push!(get!(() -> String[], earthed, id), t), added)
    out = copy(net)
    out["bus"] = Dict{String,Any}(id => Dict{String,Any}("terminal_names" => unique(names),
        "perfectly_grounded_terminals" => get(() -> String[], earthed, id)) for (id, names) in declared)
    return out, added
end

function _nodal_balance_residuals(net, result, findings, tol, xfmr_units, network::_SolvedNetwork;
                                  incomplete_case::Bool=false)
    rtol = tol["kcl_rtol"]; atol = tol["kcl_abs"]; cap = tol["current_residual_max_A"]
    unreadable = _unreadable_transformers(xfmr_units)
    (; system, added) = network
    tables = system.tables
    # Terminals at earth potential get rows of their own, closed by the
    # reported earth currents. Terminals bonded to each other through a
    # connection whose current is not reported (a regulator's shared neutral)
    # share one row: their group has one balance, whichever member carries
    # the earth current.
    row_of_node = copy(system.rows.of_node)      # 0 for a node without a row
    node_of_row = copy(system.rows.node)
    on_earth = [row_of_node[k] == 0 && !added[k] for k in eachindex(row_of_node)]
    at_earth(node) = (k = _node_number(network, node...); k != 0 && on_earth[k])
    uf = _UF()
    for (a, b, _) in _resid_ideal_bonds(net, _neutral_labels(net), network)
        at_earth(a) && at_earth(b) && _uf_union!(uf, a, b)
    end
    group_row = Dict{_Node,Int32}()
    for k in _name_order(tables)
        on_earth[k] || continue
        node = _node_name(tables, k)
        # The first terminal of a group by name represents it, so it comes first here.
        bonded = haskey(uf.parent, node)
        row = bonded ? get(group_row, _uf_find(uf, node), Int32(0)) : Int32(0)
        if row == 0
            push!(node_of_row, k); row = Int32(length(node_of_row))
            bonded && (group_row[node] = row)
        end
        row_of_node[k] = row
    end
    n = length(node_of_row)
    n == 0 && return Dict{String,Any}("status" => "not_applicable", "reason" => "the case has no bus terminals",
                                      "n_rows" => 0)
    members = zeros(Int, n)
    for i in row_of_node; i == 0 || (members[i] += 1); end

    blocked = Dict{Int,String}()      # row => why it cannot be assessed
    # A device or switch terminal its bus does not declare has no row to put
    # its current in; the balance there is unassessed rather than dropped.
    undeclared = Set{_Node}()
    known_row((bus, terminal)) = (k = _node_number(network, bus, terminal); k == 0 ? 0 : Int(row_of_node[k]))
    row_of(node) = (i = known_row(node); i == 0 && push!(undeclared, node); i)
    block!(node, reason) = (i = row_of(node); i == 0 || get!(blocked, i, reason); nothing)

    # Passive network without transformers, then each transformer on its own
    # so that one unsupported unit blocks its own rows only.
    I = Int[]; J = Int[]; S = ComplexF64[]
    V = network.v[node_of_row]
    passing = zeros(n)                # the magnitudes of the physical currents at each row
    _add_line_currents!(passing, tables, system.blocks, system.cutoffs, row_of_node, network.v)
    _stamp_lines!(I, J, S, tables, system.blocks, system.cutoffs, row_of_node)
    _stamp_shunts!(I, J, S, tables, row_of_node)
    xfmr_res = _record(result, "transformer")
    xfmrs = get(net, "transformer", Dict())
    xlabels = _xfmr_neutral_labels(net)
    for (subtype, sub) in (xfmrs isa AbstractDict ? xfmrs : Dict())
        sub isa AbstractDict || continue
        for (xid, x) in sub
            x isa AbstractDict || continue
            # A tap that was a decision enters at its reported value, or at the
            # case's when none is reported, so the balance tests that value
            # along with the currents.
            prim, tap_reason, assumed = _resid_transformer_primitive(x, subtype,
                _record(xfmr_res, string(xid)), xlabels, system.cutoffs)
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
            xrows = [known_row(node) for node in xnodes]
            _scatter!(I, J, S, xrows, Y)
            _add_element_currents!(passing, xrows, Y, V)
        end
    end
    Ymat = sparse(I, J, S, n, n)

    drawn = Ymat * V
    scale = abs.(Ymat) * abs.(V)

    inj = zeros(ComplexF64, n)
    function add!(node, current)
        i = row_of(node)
        i == 0 && return
        inj[i] += current
        scale[i] += abs(current); passing[i] += abs(current)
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
    earthed = _grounded_terminals(net, roles)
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
            i = known_row((string(bid), string(t)))
            (i == 0 || !isfinite(current)) && continue
            slack[i] += current; n_slack += 1
        end
    end

    rows = _ResidRow[]
    unassessed = _SkippedRows()
    terminal(node) = "bus '$(node[1])' terminal '$(node[2])'"
    foreach(node -> _skip!(unassessed, "undeclared_terminal", terminal(node)), undeclared)
    custom = _has_custom_injection(result)
    for i in 1:n
        reduced = members[i] > 1
        k = node_of_row[i]
        where() = terminal(_node_name(tables, k)) * (reduced ? " (reduced node of $(members[i]) terminals)" : "")
        ids() = ((bus, name) = _node_name(tables, k);
                 Dict{String,Any}("bus" => bus, "terminal" => name, "reduced" => reduced))
        reason = get(blocked, i, nothing)
        reason === nothing && !isfinite(drawn[i]) && (reason = "missing_voltage")
        reason === nothing && custom && (reason = "custom_injection_current_not_reported")
        incomplete_case && (reason = "unreadable_case_record")
        if reason !== nothing
            _skip!(unassessed, reason, where()); continue
        end
        row = _current_row(() -> (where(), ids()), abs(drawn[i] - inj[i]), passing[i], scale[i], tol, "kcl")
        # A terminal that balances without its reported slack current has none:
        # the reported value contradicts the balance.
        if !iszero(slack[i]) && row.residual <= row.tolerance
            slack_row = _current_row(() -> (where() * " with its reported slack current", ids()),
                abs(drawn[i] - inj[i] - slack[i]), passing[i] + abs(slack[i]), scale[i] + abs(slack[i]), tol, "kcl")
            slack_row.residual <= slack_row.tolerance || (row = slack_row)
        end
        push!(rows, row)
    end
    summary = _residual_summary(rows, n + length(undeclared), unassessed, "A", rtol, atol,
                                _CURRENT_TOLERANCE_DEFINITION; cap)
    summary["n_reduced_nodes"] = count(>(1), members)
    if n_slack > 0
        assessed = custom || incomplete_case ? Int[] : [i for i in 1:n if !haskey(blocked, i) && isfinite(drawn[i])]
        relaxed_rows = [_current_row(() -> ("", Dict{String,Any}()), abs(drawn[i] - inj[i] - slack[i]),
            passing[i] + abs(slack[i]), scale[i] + abs(slack[i]), tol, "kcl") for i in assessed]
        relaxed = isempty(assessed) ? nothing : maximum(_tolerance_ratio, relaxed_rows)
        summary["relaxed_model"] = Dict{String,Any}(
            "note" => "balance with the elastic slack currents of the result added; " *
                      "the status above is that of the physical network, without them",
            "n_slack_terminals" => n_slack,
            "total_slack_magnitude_A" => sqrt(sum(abs2, slack)),
            "max_slack_A" => maximum(abs, slack),
            "max_tolerance_ratio" => relaxed,
            "status" => relaxed === nothing ? "not_assessed" : any(_row_failed, relaxed_rows) ? "failed" :
                any(_row_unresolved, relaxed_rows) ? "indeterminate" : "passed")
    end
    _residual_finding!(findings, "E.SOL.KCL_RESIDUAL", summary, "terminal current balances",
        "the reported device, switch and earth currents do not balance the currents the " *
        "passive network draws at the reported voltages (Kirchhoff's current law).")
    return summary
end

# Equal voltages across every connection the checker treats as ideal.
function _connection_voltage_residuals(net, result, findings, tol, network)
    rtol = tol["connection_voltage_rtol"]; atol = tol["connection_voltage_abs"]
    bus_res = _record(result, "bus")
    unassessed = _SkippedRows()
    pairs = _resid_ideal_bonds(net, _neutral_labels(net), network;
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
    rows = _ResidRow[]
    for (a, b, what) in pairs
        where = "$what: bus '$(a[1])' terminal '$(a[2])' and bus '$(b[1])' terminal '$(b[2])'"
        va = _resid_voltage(bus_res, a); vb = _resid_voltage(bus_res, b)
        if !(isfinite(va) && isfinite(vb))
            _skip!(unassessed, "missing_voltage", where); continue
        end
        scale = max(abs(va), abs(vb))
        push!(rows, _ResidRow(() -> (where, Dict{String,Any}("connection" => what, "from" => collect(a), "to" => collect(b))),
                              abs(va - vb), scale, atol + rtol * scale))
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
    rows = _ResidRow[]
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
            push!(rows, _ResidRow(() -> (where, Dict{String,Any}("switch" => string(sid), "terminal" => tmf[k])),
                                  abs(current), 0.0, atol))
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
function _device_power_residuals(net, result, findings, tol, xfmr_units; derived=_DerivedRows())
    rtol = tol["device_power_rtol"]; atol = tol["load_residual_abs"]
    bus_res = _record(result, "bus")
    labels = _neutral_labels(net); roles = _terminal_roles(net)
    rows = _ResidRow[]
    unassessed = _SkippedRows()
    n_total = 0
    # Powers the profiler derived from the primal point (the result did not
    # supply them) equal V·conj(I) by construction; such a row checks nothing.
    from_primal = Set{String}(get(result, "_derived_from_primal", String[]))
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
                where() = "$key '$id' coil '$coil_key'"
                if !isempty(from_primal) && "$key.$id.$coil_key.$pkey" in from_primal
                    _skip!(unassessed, "power_not_supplied", where()); continue
                end
                current = _resid_complex(coil, rkey, ikey)
                reported = _resid_complex(coil, pkey, qkey)
                dv = _resid_voltage(bus_res, (bus, t_pos)) -
                     (t_neg === nothing ? 0.0 : _resid_voltage(bus_res, (bus, t_neg)))
                if !isfinite(dv)
                    _skip!(unassessed, "missing_voltage", where()); continue
                elseif !isfinite(current) || !isfinite(reported)
                    _skip!(unassessed, "missing_device_current_or_power", where()); continue
                end
                scale = abs(dv) * abs(current)
                tolerance, limit = _power_limits(tol, rtol, scale)
                push!(rows, _ResidRow(
                    () -> (where(), Dict{String,Any}("component" => key, "id" => string(id), "terminal" => coil_key)),
                    abs(reported - dv * conj(current)), scale, tolerance, NaN, limit))
            end
        end
    end
    for unit in xfmr_units
        _transformer_annotation_rows!(unit) do where, w, reported, computed
            n_total += 1
            isfinite(computed) || return _skip!(unassessed, "missing_device_current_or_power", where)
            push!(rows, _ResidRow(() -> (where, Dict{String,Any}("component" => "transformer", "id" => unit.id,
                                                                 "side" => w.side, "winding" => w.k)),
                abs(reported - computed), computed, atol + rtol * computed))
        end
    end
    n_total += _add_derived_rows!(rows, unassessed, derived.powers)
    summary = _residual_summary(rows, n_total, unassessed, "VA", rtol, atol,
        "a row fails beyond abs + rtol * scale, and a device coil passes only within " *
        "power_resolution_W + load_residual_rtol * scale if that is less; scale = |V| |I| of the coil, or the " *
        "rating of the case for a reported transformer power cap; for the loss or throughput of an " *
        "element and a capacitor's reactive power, abs is $(_DERIVED_POWER_ABS_VA) VA and scale bounds " *
        "the effect of relative voltage errors"; unresolved_reason="power_not_resolved")
    _residual_finding!(findings, "E.SOL.DEVICE_POWER_RESIDUAL", summary, "reported powers",
        "the reported power differs from V·conj(I) of the reported voltage and current, or a " *
        "reported transformer power cap differs from the rating of the case.")
    return summary
end

# ── derived quantities ───────────────────────────────────────────────────────
#
# Values a result may supply although the case and the reported voltages
# determine them: capacitor currents and reactive powers, the current a line or
# transformer passes into earth, element losses, the DC port of a converter. No
# circuit equation reads them, so each supplied one is compared with its
# recomputed value. The current rows form the check `derived_currents`; the
# power rows join `device_power`. An absent value is not a row.

# A row, or the reason why there is none and what it would have been about.
const _DerivedRow = Union{_ResidRow,Tuple{String,String}}
struct _DerivedRows
    currents::Vector{_DerivedRow}
    powers::Vector{_DerivedRow}
end
_DerivedRows() = _DerivedRows(_DerivedRow[], _DerivedRow[])

function _add_derived_rows!(rows, unassessed, derived)
    for d in derived
        d isa _ResidRow ? push!(rows, d) : _skip!(unassessed, d...)
    end
    return length(derived)
end

# What a record states about one complex quantity, as `(part, value)` pairs: its
# real part, imaginary part and magnitude. Empty when it states nothing. One
# part of a current states no current, so the other is NaN; an active power
# without its reactive power is a statement of its own.
function _stated(rec, rkey, ikey, mkey=nothing)
    given(part, key) = (part, _evidence(get(rec, key, nothing)))
    out = [given(part, key) for (part, key) in ((:real, rkey), (:imag, ikey)) if haskey(rec, key)]
    mkey === nothing && return out
    length(out) == 1 && return [(:real, NaN)]
    haskey(rec, mkey) && push!(out, given(:magnitude, mkey))
    return out
end
function _stated_difference(stated, computed)
    part(p) = (k = findfirst(x -> first(x) === p, stated); k === nothing ? nothing : last(stated[k]))
    along(p, value) = (x = part(p); x === nothing ? 0.0 : x - value)
    return max(hypot(along(:real, real(computed)), along(:imag, imag(computed))),
               abs(along(:magnitude, abs(computed))))
end

# Compare one stated quantity with its recomputed value. `describe` is that of a
# `_ResidRow`; `reason` says why there is no recomputed value, when that is known.
function _push_derived!(describe, into, stated, computed, scale, tolerance; reason=nothing,
                        current=NaN, limit=tolerance)
    isempty(stated) && return
    open = reason !== nothing ? reason : !isfinite(computed) ? "missing_voltage" :
           !all(isfinite ∘ last, stated) ? "unreadable_derived_value" : nothing
    push!(into, open !== nothing ? (open, describe()[1]) :
        _ResidRow(describe, _stated_difference(stated, computed), scale, tolerance, current, limit))
    return
end

# The flows of an element whose terminals `nodes` have the voltages `V` and the
# primitive admittance `Y`: the current into earth (what enters and does not
# leave) and the complex loss, each with its scale and tolerance. `extra_loss` is
# dissipated in a shunt that the result counts with the element.
#
# A terminal current is a small difference of large admittance-voltage products,
# so the voltages may fix it poorly. The loss and the earth current do not suffer
# from that. With voltage errors dV, S = Vᵀ conj(Y V) changes by
#     dVᵀ conj(I) + (conj(Y)ᵀ V)ᵀ conj(dV) + dVᵀ conj(Y dV),
# in which conj(Y)ᵀ V is as small as I = Y V. The tolerance is this bound at
# |dV| = rtol |V|, plus a floor. The earth current changes by the column sums of
# `Y`, which contain only shunt admittance, times dV. The default rtol, 1e-6, is
# twice the largest error of a value rounded to seven significant digits.
const _DERIVED_POWER_ABS_VA = 1e-3   # floor for an element that carries no power
function _element_flow(Y, V, tol; extra_loss=0.0im)
    current = Y * V
    rtol = tol["device_power_rtol"]
    products = abs.(Y) * abs.(V)
    scale = sum(abs.(V) .* (abs.(current) .+ abs.(transpose(conj.(Y)) * V))) + 2abs(extra_loss)
    power_tol = _DERIVED_POWER_ABS_VA + rtol * scale + rtol^2 * sum(abs.(V) .* products)
    earth_scale = sum(abs, current) + sum(abs.(vec(sum(Y; dims=1))) .* abs.(V))
    earth_tol = _resid_tolerance(tol["branch_current_abs"] + 4eps() * sum(products), tol["branch_current_rtol"],
                                 earth_scale, tol["current_residual_max_A"])
    return (; earth=sum(current), earth_scale, earth_tol,
            loss=sum(V .* conj.(current)) + extra_loss, loss_scale=scale, power_tol)
end

function _derived_element_rows!(derived, kind, id, rec, flow, reason, tol)
    about(what) = () -> ("$kind '$id' $what", Dict{String,Any}("component" => kind, "id" => id))
    nan = complex(NaN, NaN)
    earth, loss, loss_scale, earth_scale, earth_tol, power_tol = flow === nothing ? (nan, nan, NaN, NaN, NaN, NaN) :
        (flow.earth, flow.loss, flow.loss_scale, flow.earth_scale, flow.earth_tol, flow.power_tol)
    _push_derived!(about("current into earth"), derived.currents,
        _stated(_record(rec, "ground"), "cg_r", "cg_i", "cgm"), earth, earth_scale, earth_tol; reason)
    _push_derived!(about("loss"), derived.powers, _stated(_record(rec, "loss"), "p_loss", "q_loss"),
        loss, loss_scale, power_tol; reason)
    return
end

# The throughput of a line, |V||I| summed over its conductor ends, from the
# reported end currents: the voltages alone may not resolve the current. That of
# a transformer is not compared: the producer sums it per stamped current, which
# the reported winding currents do not give.
function _derived_throughput_row!(derived, id, rec, V, currents, tol)
    through = sum(abs.(V) .* abs.(currents))
    _push_derived!(() -> ("line '$id' throughput", Dict{String,Any}("component" => "line", "id" => id)), derived.powers,
        _stated(_record(rec, "loss"), "s_through", "_"), complex(through), through,
        _DERIVED_POWER_ABS_VA + 2tol["device_power_rtol"] * through;     # |V| and |I| each to rtol
        reason=isfinite(through) ? nothing : all(isfinite, V) ? "missing_line_current" : "missing_voltage")
    return
end

# The primitive of one transformer at its reported tap, as
# `(primitive or nothing, why the tap is unusable or nothing, tap assumed)`.
function _resid_transformer_primitive(x, subtype, rec, labels, cutoffs)
    tap_reason, assumed = nothing, false
    prim = try
        x, tap_reason, assumed = _xfmr_at_solved_tap(x isa Dict{String,Any} ? x : Dict{String,Any}(x), subtype, rec)
        subtype == "n_winding" ? nwinding_yprim(x; cutoffs) :
            transformer_yprim(x, subtype; cutoffs, neutral_labels=labels)
    catch err
        err isa ArgumentError || rethrow()
        nothing
    end
    return prim, tap_reason, assumed
end

# `derived` already holds the rows of the lines.
function _derived_current_residuals(net, result, findings, tol, xfmr_units, derived)
    bus_res = _record(result, "bus")
    cutoffs = YbusCutoffs(line_z_ohm=floatmin(Float64))
    labels = _xfmr_neutral_labels(net)
    # An imported unit's core shunt is a shunt record of the case, but its loss
    # is part of the transformer's (`_core_shunt_owners`).
    core_loss = Dict{String,ComplexF64}()
    shunts = get(net, "shunt", Dict())
    for (sid, owner) in _core_shunt_owners(net)
        haskey(shunts, sid) || continue
        bid = string(get(shunts[sid], "bus", ""))
        P, Q, _ = _shunt_power_into(shunts[sid], _record(bus_res, bid), string.(
            get(_record(_record(net, "bus"), bid), "perfectly_grounded_terminals", String[])))
        core_loss[owner] = get(core_loss, owner, 0.0im) + complex(P, Q)
    end
    for unit in xfmr_units
        rec = _record(_record(result, "transformer"), unit.id)
        haskey(rec, "ground") || haskey(rec, "loss") || continue
        prim, tap_reason, _ = _resid_transformer_primitive(unit.x, unit.subtype, rec, labels, cutoffs)
        usable = prim !== nothing && tap_reason === nothing
        flow = usable ? _element_flow(prim[2], [_resid_voltage(bus_res, node) for node in prim[1]], tol;
            extra_loss=get(core_loss, unit.id, 0.0im)) : nothing
        _derived_element_rows!(derived, "transformer", unit.id, rec, flow,
            usable ? nothing : something(tap_reason, unit.reason, "transformer_needs_ideal_coupling"), tol)
    end
    cap_labels = _cap_neutral_labels(net)
    for (id, cap) in get(net, "capacitor", Dict())
        rec = _record(_record(result, "capacitor"), string(id))
        isempty(rec) && continue
        terminals, B = _cap_bmatrix(cap; neutral_labels=cap_labels, name=id)
        V = [_resid_voltage(bus_res, (string(get(cap, "bus", "")), t)) for t in terminals]
        flow = _element_flow(im .* B, V, tol)
        ids = Dict{String,Any}("component" => "capacitor", "id" => string(id))
        for (k, t) in enumerate(terminals)
            computed = sum(im * B[k, j] * V[j] for j in eachindex(V))
            scale = sum(abs(B[k, j] * V[j]) for j in eachindex(V))
            tolerance, limit = _current_limits(tol, "branch_current", abs(computed), scale)
            _push_derived!(() -> ("capacitor '$id' terminal '$t'", merge(ids, Dict{String,Any}("terminal" => t))),
                derived.currents, _stated(_record(_record(rec, "terminals"), t), "cr", "ci", "cm"), computed, scale,
                tolerance; current=abs(computed), limit)
        end
        # `q` is what the bank delivers, the loss is what it absorbs.
        _push_derived!(() -> ("capacitor '$id' reactive power", ids), derived.powers, _stated(rec, "p", "q"),
            -flow.loss, flow.loss_scale, flow.power_tol)
    end
    _derived_dc_rows!(derived, net, result, tol)

    rtol = tol["branch_current_rtol"]; atol = tol["branch_current_abs"]
    rows = _ResidRow[]
    unassessed = _SkippedRows()
    n_total = _add_derived_rows!(rows, unassessed, derived.currents)
    summary = _residual_summary(rows, n_total, unassessed, "A", rtol, atol,
        _CURRENT_TOLERANCE_DEFINITION * "; for a current into earth, scale is the sum " *
        "of the terminal currents and of the earth admittances times the voltages";
        cap=tol["current_residual_max_A"])
    n_total == 0 && (summary["reason"] = "the result supplies no capacitor or element earth currents")
    _residual_finding!(findings, "E.SOL.BRANCH_CURRENT_RESIDUAL", summary, "derived currents",
        "the reported capacitor current, or current of a line or transformer into earth, differs " *
        "from the current recomputed from the case and the reported voltages.")
    return summary
end

# The loss of a DC branch and the power of a converter's DC port, from the
# reported DC voltages and currents.
function _derived_dc_rows!(derived, net, result, tol)
    v(bus, t) = _evidence(get(_record(_record(_record(result, "dc_bus"), bus), t), "v_dc", nothing))
    tolerance(scale) = tol["load_residual_abs"] + tol["device_power_rtol"] * scale
    for (id, br) in get(net, "dc_branch", Dict())
        rec = _record(_record(result, "dc_branch"), string(id))
        stated = _stated(_record(rec, "loss"), "p_loss", "q_loss")
        isempty(stated) && continue
        from = string.(_case_list(br, "terminal_map_from")); to = string.(_case_list(br, "terminal_map_to"))
        loss = 0.0; scale = 0.0
        for k in 1:min(length(from), length(to))
            a = v(_bus_id(get(br, "dc_bus_from", "")), from[k]); b = v(_bus_id(get(br, "dc_bus_to", "")), to[k])
            i = _evidence(get(_record(rec, string(k)), "i_dc", nothing))
            loss += (a - b) * i; scale += (abs(a) + abs(b)) * abs(i)
        end
        _push_derived!(() -> ("dc_branch '$id' loss", Dict{String,Any}("component" => "dc_branch", "id" => string(id))),
            derived.powers, stated, complex(loss), scale, tolerance(scale))
    end
    for (id, inv) in get(net, "ibr", Dict())
        haskey(inv, "dc_bus") || continue
        port = _record(_record(_record(result, "ibr"), string(id)), "dc_port")
        stated = _stated(port, "p_dc", "q_dc")
        isempty(stated) && continue
        v_port = _dc_port_voltage(v, inv)
        i_dc = _evidence(get(port, "i_dc", nothing))
        scale = abs(v_port * i_dc)
        _push_derived!(() -> ("ibr '$id' DC port power", Dict{String,Any}("component" => "ibr", "id" => string(id))),
            derived.powers, stated, complex(v_port * i_dc), scale, tolerance(scale))
    end
    return
end

# The voltage across a converter's DC port, from the voltages of the DC bus.
function _dc_port_voltage(v, inv)
    bus = _bus_id(inv["dc_bus"]); terminals = _terminal_list(get(inv, "dc_terminal_map", String[]))
    isempty(terminals) && return NaN
    return v(bus, terminals[1]) - (length(terminals) >= 2 ? v(bus, terminals[2]) : 0.0)
end
