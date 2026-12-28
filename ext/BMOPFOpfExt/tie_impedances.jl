# ext/BMOPFOpfExt/tie_impedances.jl
#
# How firmly the series elements of a network tie its conductors to earth and to
# each other, as an impedance in Ω that adds up along the path.
#
# An impedance Z between a conductor and earth lets a residual r of the stationarity
# equations move the KCL dual by about Z r, and a residual of the KCL rows move the
# voltage in the same way. What counts is the whole path: a hundred lines in series
# tie no better than one line with their total impedance. The values are in physical
# units, so they do not depend on the per-unit bases.

const _TieNode = Tuple{String,String}

# The voltage equation of one transformer coil pair, Σ c·U = z·i, with the voltages in
# V, `z` in Ω, and `i` the current in the coil whose coefficients are ±1.
struct _CoilRow
    nodes::Vector{_TieNode}
    coefficients::Vector{Float64}
    impedance::Float64
end

# The series elements of a network. `lines` holds conductors of lines and switches as
# (from, to, Ω), `sides` the terminals of each winding side.
struct _SeriesTies
    lines::Vector{Tuple{_TieNode,_TieNode,Float64}}
    rows::Vector{_CoilRow}
    sides::Vector{Vector{_TieNode}}
end

function _series_ties(ctx::OpfContext)
    net = ctx.net
    ties = _SeriesTies(Tuple{_TieNode,_TieNode,Float64}[], _CoilRow[], Vector{_TieNode}[])
    volts(bus) = BMOPFTools.opf_physical_scale(ctx, :V; bus)
    ohms(bus) = volts(bus) / BMOPFTools.opf_physical_scale(ctx, :A; bus)
    linecodes = get(net, "linecode", Dict{String,Any}())
    function conductors!(element, impedance)
        from, to = string(element["bus_from"]), string(element["bus_to"])
        for (k, (a, b)) in enumerate(zip(element["terminal_map_from"],
                                         element["terminal_map_to"]))
            z = impedance(k)
            z === nothing || push!(ties.lines, ((from, string(a)), (to, string(b)), z))
        end
    end
    for line in values(get(net, "line", Dict()))
        Z, n = BMOPFTools._line_z_complex(line, linecodes)
        scale = ohms(string(line["bus_from"]))
        conductors!(line, k -> Z === nothing ? 0.0 : k > n ? nothing : scale * abs(Z[k, k]))
    end
    for switch in values(get(net, "switch", Dict()))
        get(switch, "open_switch", false) === true || conductors!(switch, k -> 0.0)
    end
    neutral_labels = BMOPFTools._xfmr_neutral_labels(net)
    for record in BMOPFTools._connection_records(net)
        record.kind == "transformer" || continue
        x, subtype = record.component, record.subtype
        for side in BMOPFTools._connection_endpoints(record)
            push!(ties.sides, [(string(side.bus), string(t)) for t in side.map])
        end
        bond = subtype == "single_phase_autotransformer" ?
            BMOPFTools._autotransformer_bond(x; neutral_labels) :
            subtype == "open_delta_regulator" ?
            BMOPFTools._open_delta_bond(x; neutral_labels) : nothing
        bond === nothing || push!(ties.lines, (bond[1], bond[2], 0.0))
        for (coils, Z) in BMOPFTools._xfmr_port_blocks(x, subtype; neutral_labels)
            # The per-unit pass keeps the scaled leakage of a winding list apart.
            subtype == "n_winding" && (Z = BMOPFTools._nw_zb_for_opf(x))
            # The impedance is stated on the first coil, for a center tap on the leg.
            own(coil) = first(subtype == "center_tap" ? coil.w2_nodes : coil.w1_nodes)[1]
            for (k, coil) in enumerate(coils)
                bus = own(coil)
                nodes = [coil.w1_nodes; coil.w2_nodes]
                coefficients = [coil.w1_coeffs; -coil.ratio .* coil.w2_coeffs]
                push!(ties.rows, _CoilRow(nodes,
                    [c * volts(bus) / volts(node[1]) for (c, node) in zip(coefficients, nodes)],
                    ohms(bus) * abs(Z[k, k])))
            end
        end
    end
    return ties
end

# Impedance (Ω) of the best path from each node to the reference of its frame, an upper
# bound on its Thévenin impedance. `frame` gives the frame of each node: 0 is earth,
# and the voltages in another frame are relative to its root. `roots` are the nodes
# of zero impedance. A node that no path reaches is not in the result.
function _path_impedances(ties::_SeriesTies, frame, roots)
    impedance = Dict{_TieNode,Float64}(node => 0.0 for node in roots)
    lines = Dict{_TieNode,Vector{Tuple{_TieNode,Float64}}}()
    for (a, b, z) in ties.lines
        frame[a] == frame[b] || continue
        push!(get!(() -> Tuple{_TieNode,Float64}[], lines, a), (b, z))
        push!(get!(() -> Tuple{_TieNode,Float64}[], lines, b), (a, z))
    end
    # A coil defines nothing in a frame other than earth unless both its ends are in it.
    rows = filter(ties.rows) do row
        all(unique(frame[node] for node in row.nodes)) do f
            f == 0 && return true
            inside = [c for (c, node) in zip(row.coefficients, row.nodes) if frame[node] == f]
            return abs(sum(inside)) <= sqrt(eps()) * maximum(abs, inside)
        end
    end
    coils = Dict{_TieNode,Vector{Int}}()
    for (k, row) in enumerate(rows), node in row.nodes
        push!(get!(() -> Int[], coils, node), k)
    end
    queue = collect(keys(impedance))
    function improve!(node, z)
        # The margin ends the search on paths that differ by rounding only.
        z < get(impedance, node, Inf) * (1 - sqrt(eps())) || return
        impedance[node] = z
        push!(queue, node)
    end
    head = 1
    while head <= length(queue)
        node = queue[head]
        head += 1
        for (other, z) in get(lines, node, ())
            improve!(other, impedance[node] + z)
        end
        for k in get(coils, node, ())
            row = rows[k]
            roots_of = [sqrt(get(impedance, m, Inf)) for m in row.nodes]
            for (j, c) in enumerate(row.coefficients)
                iszero(c) && continue
                others = sum(abs(row.coefficients[m]) * roots_of[m]
                    for m in eachindex(roots_of) if m != j; init=0.0)
                improve!(row.nodes[j], (others^2 + row.impedance) / c^2)
            end
        end
    end
    return impedance
end

# Path impedance (Ω) up to which a tie counts as rigid and is not examined. At Ipopt's
# default tolerance, over 96 settings of its linear solver, the error of a price to
# earth behind 10 Ω was at most 6e-9, in one line or ten, and 4e-5 behind 1 kΩ. The
# margin to the default `earth_price_tolerance` is five decades, for zones much larger
# than the tested one of six terminals. The value only decides what is examined.
const _RIGID_PATH_IMPEDANCE = 10.0

# The conductors by how rigidly series elements hold them.
struct _TieStructure
    # Zones of conductors that no path of low impedance ties to earth, sorted.
    zones::Vector{Vector{_TieNode}}
    index::Dict{_TieNode,Int}
    # Path impedance (Ω) to earth, or inside a zone to its first member.
    impedance::Dict{_TieNode,Float64}
end

# Whether the ties between two terminals (`nothing` for earth) are rigid.
function _rigidly_tied(ties::_TieStructure, a, b)
    zone(node) = node === nothing ? 0 : get(ties.index, node, 0)
    impedance(node) = node === nothing ? 0.0 : get(ties.impedance, node, Inf)
    zone(a) == zone(b) || return false
    # Both terminals of a zone are measured from its first member.
    return zone(a) == 0 ?
        max(impedance(a), impedance(b)) <= _RIGID_PATH_IMPEDANCE :
        impedance(a) + impedance(b) <= _RIGID_PATH_IMPEDANCE
end

function _tie_structure(ctx::OpfContext, voltage)
    evidence = BMOPFTools._rigid_reference_evidence(ctx.net)
    for (bus, terminal) in ctx.grounded
        BMOPFTools._ref_earth!(evidence, bus, terminal)
    end
    for (bus, terminals) in ctx.bus_terminals, terminal in terminals
        BMOPFTools._ds_find!(evidence.conductors, (bus, terminal))
    end
    ties = _series_ties(ctx)
    groups = BMOPFTools._unreferenced_groups(evidence)
    priced(node) = haskey(ctx.kcl_r, node)
    nodes = [(bus, t) for (bus, terminals) in ctx.bus_terminals for t in terminals]
    for (a, b, _) in ties.lines
        push!(nodes, a, b)
    end
    foreach(row -> append!(nodes, row.nodes), ties.rows)
    # The evidence also calls a winding that returns to earth earthed. Its leakage is on
    # the path here, so only earthed terminals and sources have zero impedance.
    solid = BMOPFTools._ReferenceEvidence()
    BMOPFTools._reference_buses!(solid, ctx.net)
    BMOPFTools._reference_voltage_sources!(solid, ctx.net)
    earthed_nodes = union!(Set{_TieNode}(solid.earthed), ctx.grounded)
    union!(nodes, earthed_nodes)

    # First with every conductor group as one frame, which gives the paths to earth.
    frame = Dict{_TieNode,Int}(node => 0 for node in nodes)
    for (k, group) in enumerate(groups), node in group
        frame[node] = k
    end
    to_earth = _path_impedances(ties, frame, [collect(earthed_nodes); first.(groups)])
    loose(node) = get(frame, node, 0) != 0 ||
        get(to_earth, node, Inf) > _RIGID_PATH_IMPEDANCE

    # Then with the loose conductors that series elements join as frames of their own.
    joined = BMOPFTools._DisjointSets{_TieNode}()
    foreach(node -> loose(node) && BMOPFTools._ds_find!(joined, node), nodes)
    for group in groups, node in group
        BMOPFTools._ds_union!(joined, first(group), node)
    end
    for (a, b, _) in ties.lines
        loose(a) && loose(b) && BMOPFTools._ds_union!(joined, a, b)
    end
    for side in ties.sides
        members = filter(loose, side)
        foreach(node -> BMOPFTools._ds_union!(joined, first(members), node), members)
    end
    zones = [sort!(collect(zone)) for (_, zone) in BMOPFTools._ds_groups(joined)]
    # The terminal of largest voltage comes first and is the root: the zone's price to
    # earth is judged there.
    for zone in zones
        root = argmax(node -> priced(node) ? abs(voltage(node...)) : -1.0, zone)
        deleteat!(zone, findfirst(==(root), zone))
        pushfirst!(zone, root)
    end
    sort!(zones; by=minimum)
    index = Dict{_TieNode,Int}(node => k for (k, zone) in enumerate(zones) for node in zone)
    frame = Dict{_TieNode,Int}(node => get(index, node, 0) for node in nodes)
    impedance = _path_impedances(ties, frame, [collect(earthed_nodes); first.(zones)])
    return _TieStructure(zones, index, impedance)
end
