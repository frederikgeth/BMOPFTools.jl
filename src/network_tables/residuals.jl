# network_tables/residuals.jl
#
# The equations that make a `NetworkSolution` a solution of its `NetworkTables`,
# evaluated at the reported values. `validation/solution_residuals.jl` does the same
# for a result dictionary and keeps working on malformed cases; the two share the coil
# rules, the tolerances, the transformer equations, the line blocks and the stamps, and
# `network_solution_tests.jl` compares them. The contract is
# docs/src/dev/engine_contract.md.

"""
One equation evaluated on every row it applies to. Row `r` belongs to row
`element[r]` of the table named `table` (0 for a nodal balance, which belongs to no
element) and to node `node[r]` (a DC node for `dc_ohm`). It holds when
`residual[r] <= tolerance[r]`, both in `unit`. A residual or tolerance of `NaN` was not
assessed: a value is missing, or the voltages do not resolve the current.
"""
struct EquationCheck
    table::Symbol
    unit::String
    element::Vector{Int32}
    node::Vector{Int32}
    residual::Vector{Float64}
    tolerance::Vector{Float64}
end
EquationCheck(table, unit) = EquationCheck(table, unit, Int32[], Int32[], Float64[], Float64[])

function _add_row!(c::EquationCheck, element, node, residual, tolerance)
    push!(c.element, element); push!(c.node, node)
    push!(c.residual, residual); push!(c.tolerance, tolerance)
    return
end
_add_unassessed!(c::EquationCheck, element, node) = _add_row!(c, element, node, NaN, NaN)

# An infinite residual fails whatever its tolerance, which is then infinite too.
n_failed(c::EquationCheck) = count(((r, tol),) -> r > tol || r == Inf, zip(c.residual, c.tolerance))
n_unassessed(c::EquationCheck) =
    count(((r, tol),) -> isnan(r) || isnan(tol), zip(c.residual, c.tolerance))

"""
    check_status(check) -> Symbol
    check_status(checks::NamedTuple) -> Symbol

`:failed` when a row exceeds its tolerance, else `:indeterminate` when a row was not
assessed, else `:passed`; `:not_applicable` without rows. For the result of
[`equation_residuals`](@ref BMOPFTools.equation_residuals), the worst status of its
checks.
"""
check_status(c::EquationCheck) = n_failed(c) > 0 ? :failed :
    n_unassessed(c) > 0 ? :indeterminate : isempty(c.residual) ? :not_applicable : :passed
function check_status(checks::NamedTuple)
    found = map(check_status, values(checks))
    return something(findfirst(in(found), (:failed, :indeterminate, :passed)), 4) |>
        k -> (:failed, :indeterminate, :passed, :not_applicable)[k]
end

"""
    worst_rows(tables, check; n=10) -> Vector{NamedTuple}

The `n` rows with the largest residual relative to their tolerance, unassessed rows
first, with the ids of the element, bus and terminal.
"""
function worst_rows(t::NetworkTables, c::EquationCheck; n::Integer=10)
    ratio(r) = (x = c.residual[r] / c.tolerance[r]; isnan(x) ? Inf : x)
    rows = partialsort!(collect(eachindex(c.residual)), 1:min(n, length(c.residual)); by=ratio, rev=true)
    dc = c.table === :dc_branch
    nodes, node_bus, buses = dc ? (t.dc_node, t.dc_node.dc_bus, t.dc_bus) : (t.node, t.node.bus, t.bus)
    return [(; table=c.table, id=_element_id(t, c.table, c.element[r]),
               bus=buses.id[node_bus[c.node[r]]], terminal=nodes.terminal[c.node[r]]::String,
               residual=c.residual[r], tolerance=c.tolerance[r], unit=c.unit) for r in rows]
end

_element_id(t::NetworkTables, table, i) = i == 0 ? nothing :
    table === :winding ? t.n_winding.id[searchsortedlast(t.n_winding.winding_ptr, i)] : getfield(t, table).id[i]

"""
    equation_residuals(tables::NetworkTables, solution::NetworkSolution;
                       tolerances=_solution_tolerances()) -> NamedTuple

Evaluate the equations of a network at a solution, one [`EquationCheck`](@ref
BMOPFTools.EquationCheck) per equation:

- `nodal_balance`: the current of the passive network at each node against the
  reported device, switch and earth currents;
- `closed_switches`, `ideal_lines`, `regulator_bonds`: equal voltages at both ends;
- `open_switches`: no current;
- `line_currents`, `transformer_currents`, `winding_currents`: the reported currents
  against the element equations;
- `load_power`: the power of each load coil against its load model;
- `earthed_voltages`, `source_voltages`: the reference voltages;
- `dc_ohm`: the voltage drop of each DC branch conductor.

Limits, control laws and the objective are not equations of the network and are left
to [`profile_solution`](@ref). `tolerances` are the `[solution]` settings of the
configuration, the same that `profile_solution` uses.
"""
function equation_residuals(t::NetworkTables, s::NetworkSolution; tolerances=_solution_tolerances())
    _check_solution_shape(t, s)
    # Only exactly zero impedances join terminals. Switches do not, since their
    # currents are reported, and earthed nodes keep a balance with the earth current.
    system = _PassiveSystem(t; cutoffs=YbusCutoffs(line_z_ohm=floatmin(Float64)),
                            alias_switches=false, drop_earth=false)
    units = _transformer_units(t, s, system.xfmrs)
    transformer, winding = _transformer_checks(t, s, units, tolerances)
    closed, open = _switch_checks(t, s, tolerances)
    ideal_lines, bonds = _ideal_checks(t, s, system, tolerances)
    earthed, sources = _reference_checks(t, s, tolerances)
    return (; nodal_balance=_balance_check(t, s, system, units, tolerances),
            closed_switches=closed, open_switches=open, ideal_lines, regulator_bonds=bonds,
            line_currents=_line_check(t, s, system, tolerances),
            transformer_currents=transformer, winding_currents=winding,
            load_power=_load_check(t, s, tolerances),
            earthed_voltages=earthed, source_voltages=sources,
            dc_ohm=_dc_ohm_check(t, s))
end

# An engine that builds its own arrays must keep their shape.
function _check_solution_shape(t::NetworkTables, s::NetworkSolution)
    expected = NetworkSolution(s.layout, t)
    for f in fieldnames(NetworkSolution)
        f in (:layout, :document) && continue
        a, b = getfield(s, f), getfield(expected, f)
        same = a isa Ragged ? a.ptr == b.ptr && length(a.val) == length(b.val) : length(a) == length(b)
        same || throw(DimensionMismatch("NetworkSolution: `$f` does not have the shape of its layout and tables."))
    end
end

# A current row; one between its tolerance and its limit keeps its residual and is not assessed.
function _add_current_row!(c::EquationCheck, element, node, residual, current, scale, tol, name)
    tolerance, limit = _current_limits(tol, name, current, scale)
    _add_row!(c, element, node, residual, tolerance < residual <= limit ? NaN : tolerance)
end

# The rows of Y with the shunts and lines, and each transformer at its reported tap.
function _balance_check(t, s, system, units, tol)
    of_node = system.rows.of_node
    n = length(system.rows.node)
    I = Int[]; J = Int[]; Y = ComplexF64[]
    _stamp_lines!(I, J, Y, t, system.blocks, system.cutoffs, of_node)
    _stamp_shunts!(I, J, Y, t, of_node)
    unknown = falses(n)
    V = [s.v[k] for k in system.rows.node]
    passing = zeros(n)
    _add_line_currents!(passing, t, system.blocks, system.cutoffs, of_node, s.v)
    labels = _xfmr_neutral_labels(system.xfmrs.net)
    for (; unit, buses, record) in units
        primitive, tap_reason, _ = _resid_transformer_primitive(unit.x, unit.subtype, record, labels, system.cutoffs)
        if primitive === nothing          # its current is not a function of the voltages
            for bus in buses, k in bus_nodes(t, bus)
                unknown[of_node[k]] = true
            end
            continue
        end
        rows = [of_node[_node_number(t, system.xfmrs, node)] for node in primitive[1]]
        tap_reason === nothing || (unknown[rows] .= true; continue)
        _scatter!(I, J, Y, rows, primitive[2])
        _add_element_currents!(passing, rows, primitive[2], V)
    end
    matrix = sparse(I, J, Y, n, n)
    residual = matrix * V
    scale = abs.(matrix) * abs.(V)

    function inject!(node, current)
        node == 0 && return
        residual[of_node[node]] -= current
        scale[of_node[node]] += abs(current)
        passing[of_node[node]] += abs(current)
    end
    for (kind, array, sign) in ((:load, s.i_load, -1), (:generator, s.i_generator, 1),
                                (:ibr, s.i_ibr, 1), (:voltage_source, s.i_voltage_source, 1))
        coils = getfield(s.layout, kind)
        for (c, current) in enumerate(array.val)
            inject!(coils.positive[c], sign * current)
            inject!(coils.negative[c], -sign * current)
        end
    end
    from, to = t.switch.terminal_map_from, t.switch.terminal_map_to
    for i in eachindex(t.switch.id)
        for (a, b, current) in zip(from[i], to[i], s.i_switch[i])
            inject!(a, -current); inject!(b, current)
        end
        # A conductor named on one side only has no equation.
        for k in Iterators.flatten((Iterators.drop(from[i], length(to[i])), Iterators.drop(to[i], length(from[i]))))
            unknown[of_node[k]] = true
        end
    end
    for k in eachindex(s.i_earth)
        s.layout.earthed[k] && inject!(k, s.i_earth[k])
    end
    check = EquationCheck(:node, "A")
    for r in 1:n
        node = system.rows.node[r]
        unknown[r] ? _add_unassessed!(check, 0, node) :
            _add_current_row!(check, 0, node, abs(residual[r]), passing[r], scale[r], tol, "kcl")
    end
    return check
end

function _add_equal_voltage!(check, s, element, a, b, tol)
    scale = max(abs(s.v[a]), abs(s.v[b]))
    _add_row!(check, element, a, abs(s.v[a] - s.v[b]),
              tol["connection_voltage_abs"] + tol["connection_voltage_rtol"] * scale)
end

function _switch_checks(t, s, tol)
    closed, open = EquationCheck(:switch, "V"), EquationCheck(:switch, "A")
    for i in eachindex(t.switch.id)
        for (a, b, current) in zip(t.switch.terminal_map_from[i], t.switch.terminal_map_to[i], s.i_switch[i])
            t.switch.open_switch[i] === true ? _add_row!(open, i, a, abs(current), tol["branch_current_abs"]) :
                _add_equal_voltage!(closed, s, i, a, b, tol)
        end
    end
    return closed, open
end

function _ideal_checks(t, s, system, tol)
    lines, bonds = EquationCheck(:line, "V"), EquationCheck(:transformer, "V")
    for i in eachindex(t.line.id)
        row, len = _line_impedance(t, i)
        from, to = t.line.terminal_map_from[i], t.line.terminal_map_to[i]
        block = system.blocks[row]::_LineBlock
        _check_line_maps(t.line.id[i], size(block.ys, 1), length(from), length(to))
        for k in _joined_conductors(block, len, system.cutoffs)
            _add_equal_voltage!(lines, s, i, from[k], to[k], tol)
        end
    end
    for (i, id) in enumerate(t.transformer.id)
        subtype = t.transformer.subtype[i]
        subtype in ("single_phase_autotransformer", "open_delta_regulator") || continue
        unit = Dict{String,Any}(system.xfmrs.net)
        unit["transformer"] = Dict{String,Any}(subtype => Dict{String,Any}(
            id => system.xfmrs.net["transformer"][subtype][id]))
        for (a, b) in _transformer_bonds(unit)
            _add_equal_voltage!(bonds, s, i, _node_number(t, system.xfmrs, a),
                                _node_number(t, system.xfmrs, b), tol)
        end
    end
    return lines, bonds
end

# The end currents of the Π model. A line with an ideal conductor has no admittance
# form, so its currents are not a function of the voltages.
function _line_check(t, s, system, tol)
    check = EquationCheck(:line, "A")
    foreach(column -> sizehint!(column, length(s.i_line_from.val) + length(s.i_line_to.val)),
            (check.element, check.node, check.residual, check.tolerance))
    for i in eachindex(t.line.id)
        row, len = _line_impedance(t, i)
        block = system.blocks[row]::_LineBlock
        from, to = t.line.terminal_map_from[i], t.line.terminal_map_to[i]
        n = size(block.ys, 1)
        _check_line_maps(t.line.id[i], n, length(from), length(to))
        solvable = isempty(_joined_conductors(block, len, system.cutoffs))
        for (near, far, shunt, reported) in ((from, to, block.y_from, s.i_line_from[i]),
                                             (to, from, block.y_to, s.i_line_to[i])), a in 1:n
            solvable || (_add_unassessed!(check, i, near[a]); continue)
            current, scale = 0.0im, abs(reported[a])
            for b in 1:n
                ys = block.ys[a, b] / len
                own, other = (ys + shunt[a, b] * len) * s.v[near[b]], ys * s.v[far[b]]
                current += own - other
                scale += abs(own) + abs(other)
            end
            _add_current_row!(check, i, near[a], abs(reported[a] - current), abs(reported[a]) + abs(current),
                              scale, tol, "branch_current")
        end
    end
    return check
end

# Every transformer with its table and row, buses, reported record and the winding
# states of `validation/transformer_windings.jl`, which read dictionaries. Those hold
# the transformers and their buses only.
function _transformer_units(t, s, xfmrs)
    records = Dict{String,Any}()
    for (id, side, array, row) in _winding_sides(t, s)
        record = get!(() -> Dict{String,Any}(), records, id)
        record[side] = Dict{String,Any}(string(k) => Dict{String,Any}("cr" => real(i), "ci" => imag(i))
                                        for (k, i) in enumerate(array[row]))
    end
    for (i, id) in enumerate(t.transformer.id)
        all(isnan, s.tap[i]) || (records[id][_tap_key(t.transformer.subtype[i])] =
            length(s.tap[i]) == 1 ? s.tap[i][1] : collect(s.tap[i]))
    end
    voltages = Dict{String,Any}(id => Dict{String,Any}(
        t.node.terminal[n]::String => Dict{String,Any}("vr" => real(s.v[n]), "vi" => imag(s.v[n]))
        for n in bus_nodes(t, bus)) for (id, bus) in xfmrs.bus_row)
    states = _transformer_winding_states(xfmrs.net, Dict{String,Any}("bus" => voltages, "transformer" => records))

    place = Dict{String,Tuple{Symbol,Int}}()
    foreach(((i, id),) -> place[id] = (:transformer, i), enumerate(t.transformer.id))
    foreach(((i, id),) -> place[id] = (:n_winding, i), enumerate(t.n_winding.id))
    return [begin
        table, row = place[unit.id]
        buses = table === :transformer ? [t.transformer.bus_from[row], t.transformer.bus_to[row]] :
            t.winding.bus[_range(t.n_winding.winding_ptr, row)]
        (; unit, table, row, buses, record=records[unit.id])
    end for unit in sort!(states; by=u -> place[u.id])]
end

function _transformer_checks(t, s, units, tol)
    two_bus, n_winding = EquationCheck(:transformer, "A"), EquationCheck(:winding, "A")
    for (; unit, table, row, buses) in units
        unit.states === nothing && throw(ArgumentError(
            "transformer $(repr(unit.id)): its winding equations cannot be read from the case."))
        for state in unit.states
            w = state.winding
            j = table === :transformer ? (w.side == "fr" ? 1 : 2) : parse(Int, w.side[2:end])
            check, element, array = table === :n_winding ?
                (n_winding, t.n_winding.winding_ptr[row] + j - 1, s.i_winding) :
                (two_bus, row, j == 1 ? s.i_transformer_from : s.i_transformer_to)
            reported = array[element][w.k]
            _add_current_row!(check, element, _find_node(t.node.terminal, bus_nodes(t, buses[j]), w.terminal),
                              abs(reported - state.current), abs(reported) + abs(state.current),
                              state.scale + abs(reported), tol, "branch_current")
        end
    end
    return two_bus, n_winding
end

# Entry `k` of a per-coil list, where one entry holds for every coil and an absent
# list means `default`.
_coil_entry(list, k, default) = isempty(list) ? default : length(list) == 1 ? list[1] : get(list, k, NaN)

# The power of coil `k` of load `i` at `u`, its voltage over the nominal one.
function _load_model(load::LoadTable, i, k, u)
    p, q = load.p_nom[i][k], get(load.q_nom[i], k, 0.0)
    model = something(load.model[i], "constant_power")
    if model == "zip"
        polynomial(z, c, pw) = (default = isempty(z) && isempty(c) && isempty(pw) ? 1.0 : 0.0;
            _coil_entry(z, k, 0.0) * u^2 + _coil_entry(c, k, 0.0) * u + _coil_entry(pw, k, default))
        return complex(p * polynomial(load.alpha_z[i], load.alpha_i[i], load.alpha_p[i]),
                       q * polynomial(load.beta_z[i], load.beta_i[i], load.beta_p[i]))
    end
    power(x) = model == "constant_power" ? 1.0 : model == "constant_impedance" ? u^2 :
        model == "constant_current" ? u : model == "exponential" ? u^_coil_entry(x, k, 0.0) : NaN
    return complex(p * power(load.gamma_p[i]), q * power(load.gamma_q[i]))
end

function _load_check(t, s, tol)
    check = EquationCheck(:load, "VA")
    coils = s.layout.load
    for i in eachindex(t.load.id), (k, c) in enumerate(_range(coils.ptr, i))
        a, b = coils.positive[c], coils.negative[c]
        voltage = s.v[a] - (b == 0 ? 0.0im : s.v[b])
        v_nom = t.load.v_nom[i]
        u = isempty(v_nom) ? NaN : abs(voltage) / v_nom[min(k, end)]
        model = _load_model(t.load, i, k, u)
        gap = voltage * conj(s.i_load.val[c]) - model
        residual = max(abs(real(gap)), abs(imag(gap)))
        tolerance, limit = _power_limits(tol, tol["load_residual_rtol"], abs(model))
        _add_row!(check, i, a, residual, tolerance < residual <= limit ? NaN : tolerance)
    end
    return check
end

function _reference_checks(t, s, tol)
    limit(v) = max(tol["bound_violation_rtol"] * abs(v), tol["bound_violation_abs"])
    earthed, sources = EquationCheck(:node, "V"), EquationCheck(:voltage_source, "V")
    for n in findall(s.layout.earthed)
        _add_row!(earthed, 0, n, abs(s.v[n]), limit(0.0))
    end
    source = t.voltage_source
    for i in eachindex(source.id)
        magnitude, angle = source.v_magnitude[i], source.v_angle[i]
        isempty(magnitude) && continue          # no setpoint
        known = something(source.configuration[i], "WYE") in ("WYE", "SINGLE_PHASE")
        for (k, n) in enumerate(source.terminal_map[i])
            v = known ? get(magnitude, k, NaN) * cis(get(angle, k, NaN)) : _NAN_PHASOR
            # A neutral needs no setpoint; it is among the earthed nodes.
            isnan(v) && t.node.role[n] == NEUTRAL && continue
            _add_row!(sources, i, n, abs(s.v[n] - v), limit(v))
        end
    end
    return earthed, sources
end

function _dc_ohm_check(t, s)
    check = EquationCheck(:dc_branch, "V")
    for i in eachindex(t.dc_branch.id)
        maps = zip(t.dc_branch.terminal_map_from[i], t.dc_branch.terminal_map_to[i], s.i_dc_branch[i])
        for (k, (a, b, current)) in enumerate(maps)
            drop = get(t.dc_branch.r[i], k, 0.0) * current
            _add_row!(check, i, a, abs(s.v_dc[a] - s.v_dc[b] - drop),
                      _DC_OHM_RTOL * max(abs(s.v_dc[a]), abs(s.v_dc[b]), abs(drop), 1.0))
        end
    end
    return check
end
