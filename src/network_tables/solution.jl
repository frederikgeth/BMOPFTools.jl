# network_tables/solution.jl
#
# A solution of a network as flat arrays: what an engine returns for
# `NetworkTables`. The arrays hold the primal point of the OPF solution exchange
# format (docs/src/solution_file_reference.md) and nothing derived from it. The
# contract is docs/src/dev/engine_contract.md.

"""
The coils of every device of one kind. Device `i` owns the coils
`ptr[i]:ptr[i+1]-1`. Coil `c` lies between the nodes `positive[c]` and
`negative[c]`; `negative[c]` is 0 when the coil returns through earth.
"""
struct DeviceCoils
    ptr::Vector{Int32}
    positive::Vector{Int32}
    negative::Vector{Int32}
end

"""
    SolutionLayout(tables::NetworkTables)

Where each value of a [`NetworkSolution`](@ref BMOPFTools.NetworkSolution) belongs:
the coils of the loads, generators, IBRs and voltage sources, the number of winding
currents of each transformer, and the nodes that exchange current with earth.
Solutions of one network share a layout.

Throws an `ArgumentError` for a device whose coils are not defined, for a load with
setpoints that no coil reads, and for two transformers with one id, which the result
dictionary cannot tell apart.
"""
struct SolutionLayout
    load::DeviceCoils
    generator::DeviceCoils
    ibr::DeviceCoils
    voltage_source::DeviceCoils
    transformer_from_ptr::Vector{Int32}
    transformer_to_ptr::Vector{Int32}
    winding_ptr::Vector{Int32}
    tap_ptr::Vector{Int32}
    earthed::Vector{Bool}       # per node
end

"""
    NetworkSolution(layout::SolutionLayout, tables::NetworkTables)

A solution with every value `NaN`, which means not reported. An engine fills the
arrays; the residual check does not count a missing value as passed.

Voltages are to earth, in V; currents are in A. Every value is complex except on the
DC side and for taps.

- `v`, `i_earth`: per node. `i_earth` is the current from earth into the node, read
  only where `layout.earthed`.
- `i_line_from`, `i_line_to`: per line and conductor, the total current that leaves
  the bus into that end of the line, shunt part included.
- `i_switch`: per switch and conductor, the current that leaves the from-bus.
- `i_load`: per load and coil, the current drawn at the positive terminal.
- `i_generator`, `i_ibr`, `i_voltage_source`: per device and coil, the current
  injected at the positive terminal.
- `i_transformer_from`, `i_transformer_to`: per two-bus transformer; `i_winding`: per
  row of the winding table. The current into each winding, as the result dictionary
  defines it.
- `tap`: per two-bus transformer, two entries for `open_delta_regulator` and else one.
  `NaN` where the case fixes the tap.
- `v_dc`: per DC node. `i_dc_branch`: per DC branch and conductor.
- `document`: what is not an array, such as `termination_status` and `objective`.
"""
struct NetworkSolution
    layout::SolutionLayout
    v::Vector{ComplexF64}
    i_earth::Vector{ComplexF64}
    i_line_from::Ragged{ComplexF64}
    i_line_to::Ragged{ComplexF64}
    i_switch::Ragged{ComplexF64}
    i_load::Ragged{ComplexF64}
    i_generator::Ragged{ComplexF64}
    i_ibr::Ragged{ComplexF64}
    i_voltage_source::Ragged{ComplexF64}
    i_transformer_from::Ragged{ComplexF64}
    i_transformer_to::Ragged{ComplexF64}
    i_winding::Ragged{ComplexF64}
    tap::Ragged{Float64}
    v_dc::Vector{Float64}
    i_dc_branch::Ragged{Float64}
    document::Dict{String,Any}
end

const _NAN_PHASOR = complex(NaN, NaN)

function NetworkSolution(layout::SolutionLayout, t::NetworkTables)
    unknown(ptr) = Ragged{ComplexF64}(ptr, fill(_NAN_PHASOR, ptr[end] - 1))
    real_unknown(ptr) = Ragged{Float64}(ptr, fill(NaN, ptr[end] - 1))
    nodes() = fill(_NAN_PHASOR, length(t.node.bus))
    return NetworkSolution(layout, nodes(), nodes(),
        unknown(t.line.terminal_map_from.lists.ptr), unknown(t.line.terminal_map_to.lists.ptr),
        unknown(t.switch.terminal_map_from.lists.ptr),
        unknown(layout.load.ptr), unknown(layout.generator.ptr), unknown(layout.ibr.ptr),
        unknown(layout.voltage_source.ptr),
        unknown(layout.transformer_from_ptr), unknown(layout.transformer_to_ptr),
        unknown(layout.winding_ptr), real_unknown(layout.tap_ptr),
        fill(NaN, length(t.dc_node.dc_bus)), real_unknown(t.dc_branch.terminal_map_from.lists.ptr),
        Dict{String,Any}())
end

# ── Layout ─────────────────────────────────────────────────────────────────

# The neutral labels, as `_neutral_labels` resolves them for a case dictionary.
_device_neutral_labels(t::NetworkTables) =
    haskey(t.document, "terminal_conventions") ? _terminal_roles(t.document).neutral :
    Set{String}(filter(_is_convention_neutral, t.node.terminal.pool))

# The neutral node of a bus, or 0.
function _bus_neutral_node(t::NetworkTables, bus)
    for n in bus_nodes(t, bus)
        t.node.role[n] == NEUTRAL && return n
    end
    return Int32(0)
end

function _device_coils(t::NetworkTables, family::Symbol, labels)
    table = getfield(t, family)
    config = family === :ibr ? table.topology : table.configuration
    ptr, positive, negative = Int32[1], Int32[], Int32[]
    for i in eachindex(table.id)
        nodes = table.terminal_map[i]
        map = String[t.node.terminal[n] for n in nodes]
        shape = _coil_shape(family, something(config[i], _default_configuration(family)), length(nodes))
        shape === nothing && _refuse(family, table.id[i],
            "its coils are not defined for $(repr(config[i])) with $(length(nodes)) terminals")
        coils = isempty(nodes) ? Tuple{Int,Int}[] : _coil_positions(shape, map, labels)
        family === :load && (coils = _coils_with_setpoint(table, i, coils))
        for (p, n) in coils
            push!(positive, nodes[p])
            push!(negative, n != 0 ? nodes[n] :
                family === :voltage_source ? _bus_neutral_node(t, table.bus[i]) : 0)
        end
        push!(ptr, _row(length(positive) + 1))
    end
    return DeviceCoils(ptr, positive, negative)
end

# A load has a coil for each entry of `p_nom`.
function _coils_with_setpoint(load::LoadTable, i, coils)
    n = length(load.p_nom[i])
    max(n, length(load.q_nom[i])) <= length(coils) || _refuse(:load, load.id[i],
        "`p_nom` or `q_nom` has more entries than the load has coils ($(length(coils)))")
    length(load.q_nom[i]) <= n || _refuse(:load, load.id[i], "`q_nom` has more entries than `p_nom`")
    return coils[1:n]
end

_running_ptr(counts) = Int32[1; (_row(x + 1) for x in cumsum(counts))...]

function SolutionLayout(t::NetworkTables)
    allunique(Iterators.flatten((t.transformer.id, t.n_winding.id))) || throw(ArgumentError(
        "SolutionLayout: two transformers of different subtypes have one id."))
    labels = _device_neutral_labels(t)
    coils = [_device_coils(t, family, labels) for family in (:load, :generator, :ibr, :voltage_source)]

    xfmrs = _TransformerRecords(t)
    xlabels = _xfmr_neutral_labels(xfmrs.net)
    sides = map(eachindex(t.transformer.id)) do i
        subtype = t.transformer.subtype[i]::String
        windings = _xfmr_windings(xfmrs.net["transformer"][subtype][t.transformer.id[i]], subtype;
                                  neutral_labels=xlabels)
        (count(w -> w.side == "fr", windings), count(w -> w.side == "to", windings))
    end
    winding = zeros(Int, length(t.winding.bus))
    for i in eachindex(t.n_winding.id)
        rows = _range(t.n_winding.winding_ptr, i)
        for w in _xfmr_windings(xfmrs.net["transformer"]["n_winding"][t.n_winding.id[i]], "n_winding";
                                neutral_labels=xlabels)
            winding[rows[parse(Int, w.side[2:end])]] += 1
        end
    end
    taps = [s == "open_delta_regulator" ? 2 : 1 for s in t.transformer.subtype]

    earthed = fill(false, length(t.node.bus))
    foreach(n -> earthed[n] = true, _ybus_earthed(t, xfmrs))
    for bus in t.voltage_source.bus
        n = _bus_neutral_node(t, bus)
        n == 0 || (earthed[n] = true)
    end
    return SolutionLayout(coils..., _running_ptr(first.(sides)), _running_ptr(last.(sides)),
                          _running_ptr(winding), _running_ptr(taps), earthed)
end

# ── Result dictionary <-> arrays ───────────────────────────────────────────

# The families with one record per entry of an array: result family, table, field of
# the solution, and the keys of the real and imaginary part. A record is keyed by the
# terminal label of its node.
function _solution_families(t::NetworkTables, s::NetworkSolution)
    coils(kind) = getfield(s.layout, kind)
    device(kind, array, keys) = (String(kind), getfield(t, kind).id,
        Ragged{Int32}(coils(kind).ptr, coils(kind).positive), array, keys)
    return (
        ("line", t.line.id, t.line.terminal_map_from.lists, s.i_line_from, ("cr_fr", "ci_fr")),
        # Both ends of a conductor are in the record of its from-side terminal.
        ("line", t.line.id, t.line.terminal_map_from.lists, s.i_line_to, ("cr_to", "ci_to")),
        ("switch", t.switch.id, t.switch.terminal_map_from.lists, s.i_switch, ("cr", "ci")),
        device(:load, s.i_load, ("crd", "cid")),
        device(:generator, s.i_generator, ("crg", "cig")),
        device(:ibr, s.i_ibr, ("cri", "cii")),
        device(:voltage_source, s.i_voltage_source, ("cr", "ci")),
    )
end

# The transformers as `(id, side, array, row)`.
_winding_sides(t::NetworkTables, s::NetworkSolution) = Iterators.flatten((
    ((id, "fr", s.i_transformer_from, i) for (i, id) in enumerate(t.transformer.id)),
    ((id, "to", s.i_transformer_to, i) for (i, id) in enumerate(t.transformer.id)),
    ((id, "w$j", s.i_winding, row) for (i, id) in enumerate(t.n_winding.id)
        for (j, row) in enumerate(_range(t.n_winding.winding_ptr, i)))))

_tap_key(subtype) = subtype in ("single_phase_autotransformer", "open_delta_regulator") ? "tap_ratio" : "tap"

"""
    NetworkSolution(tables, result::AbstractDict; layout=SolutionLayout(tables))

Read the arrays from a result dictionary, such as one of [`solve_opf`](@ref) or
[`read_solution`](@ref). A value the result does not have, or that is not a finite
number, is `NaN`. Derived quantities are not read. The result of a custom formulation
with `custom_injection` is refused, since the arrays cannot hold those devices.
"""
function NetworkSolution(t::NetworkTables, result::AbstractDict; layout=SolutionLayout(t))
    _has_custom_injection(result) && throw(ArgumentError(
        "NetworkSolution: the result has `custom_injection`, whose currents it does not state."))
    s = NetworkSolution(layout, t)
    for n in eachindex(s.v)
        node = _node_name(t, n)
        s.v[n] = _resid_voltage(_record(result, "bus"), node)
        s.i_earth[n] = _resid_complex(_record(_record(_record(result, "ground"), node[1]), node[2]), "cg_r", "cg_i")
    end
    for (family, ids, nodes, array, (re, im)) in _solution_families(t, s)
        block = _record(result, family)
        for i in eachindex(ids)
            record = _record(block, ids[i])
            into = array[i]
            for (k, n) in enumerate(nodes[i])
                k <= length(into) || break
                into[k] = _resid_complex(_record(record, t.node.terminal[n]), re, im)
            end
        end
    end
    transformers = _record(result, "transformer")
    for (id, side, array, row) in _winding_sides(t, s)
        record = _record(_record(transformers, id), side)
        into = array[row]
        for k in eachindex(into)
            into[k] = _resid_complex(_record(record, string(k)), "cr", "ci")
        end
    end
    for (i, id) in enumerate(t.transformer.id)
        taps = _xfmr_entries(get(_record(transformers, id), _tap_key(t.transformer.subtype[i]), nothing))
        for k in 1:min(length(taps), length(s.tap[i]))
            s.tap[i][k] = _evidence(taps[k])
        end
    end
    for n in eachindex(s.v_dc)
        bus = t.dc_bus.id[t.dc_node.dc_bus[n]]
        s.v_dc[n] = _evidence(get(_record(_record(_record(result, "dc_bus"), bus), t.dc_node.terminal[n]),
                                  "v_dc", nothing))
    end
    for (i, id) in enumerate(t.dc_branch.id), k in eachindex(s.i_dc_branch[i])
        s.i_dc_branch[i][k] = _evidence(get(_record(_record(_record(result, "dc_branch"), id), string(k)),
                                            "i_dc", nothing))
    end
    for key in _SOLUTION_ENVELOPE_KEYS
        haskey(result, key) && (s.document[key] = result[key])
    end
    return s
end

"""
    to_result(tables::NetworkTables, solution::NetworkSolution) -> Dict{String,Any}

The solution as a result dictionary, for [`profile_solution`](@ref) and
[`write_solution`](@ref). It has the primal values and `solution.document`, and no
derived quantity. A value that is `NaN` is left out.
"""
function to_result(t::NetworkTables, s::NetworkSolution)
    result = copy(s.document)
    record!(path...) = foldl((d, key) -> get!(() -> Dict{String,Any}(), d, key), path; init=result)
    function put!(value, (re, im), path...)
        isnan(value) && return
        record = record!(path...)
        record[re] = real(value); record[im] = imag(value)
    end
    for n in eachindex(s.v)
        node = _node_name(t, n)
        put!(s.v[n], ("vr", "vi"), "bus", node...)
        s.layout.earthed[n] && put!(s.i_earth[n], ("cg_r", "cg_i"), "ground", node...)
    end
    for (family, ids, nodes, array, keys) in _solution_families(t, s), i in eachindex(ids)
        for (value, n) in zip(array[i], nodes[i])
            put!(value, keys, family, ids[i], t.node.terminal[n]::String)
        end
    end
    for (id, side, array, row) in _winding_sides(t, s), (k, value) in enumerate(array[row])
        put!(value, ("cr", "ci"), "transformer", id, side, string(k))
    end
    for (i, id) in enumerate(t.transformer.id)
        tap, subtype = s.tap[i], t.transformer.subtype[i]
        all(isnan, tap) && continue
        record!("transformer", id)[_tap_key(subtype)] =
            subtype == "open_delta_regulator" ? [isnan(x) ? nothing : x for x in tap] : tap[1]
    end
    for (n, value) in enumerate(s.v_dc)
        isnan(value) || (record!("dc_bus", t.dc_bus.id[t.dc_node.dc_bus[n]],
                                 t.dc_node.terminal[n]::String)["v_dc"] = value)
    end
    for (i, id) in enumerate(t.dc_branch.id), (k, value) in enumerate(s.i_dc_branch[i])
        isnan(value) || (record!("dc_branch", id, string(k))["i_dc"] = value)
    end
    return result
end
