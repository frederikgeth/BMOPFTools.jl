"""
    voltage_level_analysis(net, findings) -> Dict{String,Any}

Propagate nominal voltage through the network graph via BFS from each
voltage source, assigning a voltage level to every bus. It starts from the
nominal voltage of the source, not from the set-point `v_magnitude`; each entry
of `source_nominals` states it and where it came from. Transformers
are level-change edges; all other edges (lines, switches) must connect
buses at the same level.

Lines and closed switches that map only neutral- or earth-role terminals at
both ends (see `_neutral_only_branch`), such as a primary-to-secondary neutral
bond beside a service transformer, carry no phase conductor. They neither
propagate a nominal voltage nor count as level crossings. A bus whose terminals
are all neutral/earth-role and which is reached only through such branches has
no phase voltage level; it is listed in `neutral_only_buses` instead of
`unassigned_buses`.

Returns identified voltage levels, bus assignments, and any consistency
violations.
"""
function voltage_level_analysis(net::Dict{String,Any},
                                 findings::Vector{Finding}; phase_order=Dict())::Dict{String,Any}
    # A direct call builds whole-network indices once, as inside `analyze`.
    _analysis_memo_active() || return _with_analysis_memo(() -> voltage_level_analysis(net, findings; phase_order=phase_order))
    result = Dict{String,Any}()
    buses  = get(net, "bus", Dict())
    isempty(buses) && return result

    # --- Seed from voltage sources ---
    # From each source's nominal, not its set-point (`source_nominal.jl`).
    # assigned_level: bus_id => nominal voltage in V (Float64)
    source_nominals = _source_nominals(net)
    assigned_level = _source_bus_nominals(source_nominals)
    _check_source_nominals!(findings, net, source_nominals)

    # --- BFS propagation ---
    # Build adjacency: bus => Vector of (neighbor_bus, edge_type, edge_id, ratio)
    # ratio = 1.0 for same-level edges; v_nom_to/v_nom_from for transformers
    # High-leg banks are resolved once and shared by every step below.
    high_leg_banks = _high_leg_banks(net)
    high_leg = _high_leg_power_units(high_leg_banks)
    adjacency = _build_voltage_adjacency(net; high_leg=high_leg)

    queue = _level_seeds(assigned_level)
    while !isempty(queue)
        bus = popfirst!(queue)
        current_v = assigned_level[bus]
        for (neighbor, edge_type, edge_id, ratio) in get(adjacency, bus, [])
            expected_v = current_v * ratio
            if haskey(assigned_level, neighbor)
                existing_v = assigned_level[neighbor]
                # Check consistency: allow 5% tolerance for floating point
                if abs(existing_v - expected_v) / max(expected_v, 1.0) > 0.05
                    push!(findings, Finding(ERROR, "E.VOLT.LEVEL_MISMATCH",
                        :voltage_levels, :bus, neighbor,
                        "Bus '$neighbor' assigned conflicting voltage levels " *
                        "$(round(existing_v/1000, digits=2)) kV and " *
                        "$(round(expected_v/1000, digits=2)) kV.",
                        Dict{String,Any}("bus" => neighbor,
                                         "existing_v" => existing_v,
                                         "expected_v" => expected_v,
                                         "via_edge"   => edge_id)))
                end
            else
                assigned_level[neighbor] = expected_v
                push!(queue, neighbor)
            end
        end
    end

    # Return-only buses reached through neutral-only branches carry no phase
    # level; they are not islanded from a source.
    neutral_only = _neutral_only_buses(net, assigned_level)

    # Buses with no assigned level (islanded from all sources)
    unassigned = [id for id in keys(buses)
                  if !haskey(assigned_level, id) && !(id in neutral_only)]
    if !isempty(unassigned)
        push!(findings, Finding(WARNING, "W.VOLT.UNASSIGNED", :voltage_levels, :bus, nothing,
            "$(length(unassigned)) bus(es) have no reachable voltage source — may be islanded.",
            Dict{String,Any}("buses" => unassigned)))
    end

    # --- Group buses into voltage levels ---
    # Cluster buses with the same nominal voltage (within 5%)
    level_groups = _cluster_voltage_levels(assigned_level)

    # For each level, collect connected component membership
    levels_out = Dict{String,Any}()
    for (level_v, bus_list) in sort(collect(level_groups), by=x->x[1])
        label = _voltage_level_label(level_v)
        levels_out[label] = Dict{String,Any}(
            "nominal_v"  => level_v,
            "nominal_kv" => level_v / 1000.0,
            "buses"      => sort(bus_list),
            "n_buses"    => length(bus_list)
        )
        # lines within this level
        level_bus_set = Set(bus_list)
        level_lines = [id for (id, l) in get(net, "line", Dict())
                       if get(l, "bus_from", "") in level_bus_set &&
                          get(l, "bus_to",   "") in level_bus_set]
        levels_out[label]["lines"]   = level_lines
        levels_out[label]["n_lines"] = length(level_lines)

        # loads at this level
        level_loads = [id for (id, l) in get(net, "load", Dict())
                       if get(l, "bus", "") in level_bus_set]
        levels_out[label]["loads"]   = level_loads
        levels_out[label]["n_loads"] = length(level_loads)

        # generators at this level
        level_gens = [id for (id, g) in get(net, "generator", Dict())
                      if get(g, "bus", "") in level_bus_set]
        levels_out[label]["generators"]   = level_gens
        levels_out[label]["n_generators"] = length(level_gens)
    end

    result["levels"]              = levels_out
    result["source_nominals"]     = _source_nominal_record.(source_nominals)
    result["voltage_basis"]       = "phase_to_reference"
    result["voltage_basis_note"]  = "Nominal phase-to-reference magnitudes; balanced three-phase line-to-line values are √3 times these values."
    result["n_levels"]            = length(levels_out)
    result["bus_voltage_map"]     = Dict(k => v for (k, v) in assigned_level)
    result["unassigned_buses"]    = unassigned
    result["neutral_only_buses"]  = sort!(collect(neutral_only))

    # Transformer transition summary
    transitions = _transformer_transitions(net, assigned_level; phase_order)
    result["transformer_transitions"] = transitions
    # Buses whose phase-to-neutral voltage is not uniform across conductors
    # (high-leg delta); the reported level is the center-tapped leg voltage.
    result["high_leg_units"] = sort!([b.id for b in high_leg_banks if b.status != "undetermined"])
    result["high_leg_banks"] = [Dict{String,Any}("power_unit" => b.id, "lighting_unit" => b.lighting,
        "bus_from" => b.bus_from, "bus_to" => b.bus_to, "high_leg" => b.high, "status" => b.status,
        "secondary_amplitude_ratio" => b.amplitude_ratio,
        "secondary_amplitude_range" => b.amplitude_range === nothing ? nothing : collect(b.amplitude_range))
        for b in high_leg_banks]
    result["mixed_phase_to_neutral_buses"] = sort!(unique!(String[b.bus_to for b in high_leg_banks
                                                                  if b.status == "verified"]))

    # Check: non-transformer edges crossing voltage levels
    _check_level_crossing_lines(net, assigned_level, findings)
    _check_transformer_ratio_consistency(net, assigned_level, findings; banks=high_leg_banks)

    result
end

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

# A 1-phase winding is connected phase-to-phase when its terminal map spans two
# phase conductors with no neutral — so its v_nom is a line-to-line voltage.
function _winding_phase_to_phase(net, t::AbstractDict, key::String;
                                 roles=_index_roles(net))::Bool
    tm = get(t, key, nothing)
    tm isa AbstractVector || return false
    bid=get(t,key=="terminal_map_from" ? "bus_from" : "bus_to",nothing)
    c=Dict{String,Any}("bus"=>bid,"terminal_map"=>tm)
    ctx=_device_index_context(net,"transformer","",c; roles)
    ctx.reason===nothing && ctx.roles==["phase","phase"]
end

# Buses propagation starts from, highest voltage first, so that the result does
# not depend on dictionary order.
_level_seeds(assigned) = sort!(collect(keys(assigned)); by=bus -> (-assigned[bus], bus))

function _build_voltage_adjacency(net::Dict{String,Any};
                                  high_leg=_high_leg_power_units(net))
    # adjacency: bus => [(neighbor, edge_type, edge_id, ratio)]
    adj = Dict{String,Vector{Tuple{String,Symbol,String,Float64}}}()
    roles = _index_roles(net)

    function add_adj!(a, b, etype, eid, ratio)
        # A unit whose windings share one bus (a zig-zag leg) relates no two
        # buses' levels; its coils span internal terminals, not bus voltages.
        a == b && return
        push!(get!(adj, a, []), (b, etype, eid, ratio))
        push!(get!(adj, b, []), (a, etype, eid, 1.0/ratio))
    end

    # A bus's transformer edges are ordered by subtype and winding, rated and
    # decided before the others, and by ratio, as the per-unit bases order theirs
    # (`_compute_classic_bases`), so renaming a unit does not change which of two
    # unequal units between the same two buses sets a level. The id breaks exact
    # ties.
    ranked = Dict{String,Vector{Tuple{Tuple{Int,Int,Bool,Float64,String},Tuple{String,Symbol,String,Float64}}}}()
    function add_xfmr!(a, b, order, winding, eid, ratio; decided=true)
        a == b && return      # as in add_adj!
        for (from, to, r) in ((a, b, ratio), (b, a, 1.0 / ratio))
            push!(get!(() -> valtype(ranked)(), ranked, from),
                  ((order, winding, !decided, -r, string(eid)), (to, :transformer, eid, r)))
        end
    end

    # Transformers first so transformer-defined level boundaries take BFS priority
    # over line edges. When both a transformer and a line connect the same two
    # buses, the transformer must win to detect line-crossing violations correctly.
    xfmr = get(net, "transformer", Dict())
    for (order, subtype) in enumerate(TRANSFORMER_SUBTYPES)
        subtype in WINDING_LIST_SUBTYPES && continue   # n_winding below
        sub = get(xfmr, subtype, nothing)
        sub isa Dict || continue
        for (id, t) in sub
            (subtype, string(id)) in high_leg && continue
            f = get(t, "bus_from", nothing); b = get(t, "bus_to", nothing)
            (f isa AbstractString && b isa AbstractString) || continue
            vf = get(t, "v_nom_from", nothing)
            vt = get(t, "v_nom_to",   nothing)
            rated = vf !== nothing && vt !== nothing && Float64(vf) > 0
            ratio = rated ? Float64(vt) / Float64(vf) : 1.0
            # Bus nominals are phase-to-ground, but a 1-phase winding connected
            # PHASE-TO-PHASE (terminal_map = two phases, no neutral, e.g. a SWER
            # isolating transformer tapped across two MV phases) has its v_nom on a
            # line-to-line basis (√3 × phase-to-ground). Correct the ratio per side
            # so the phase-to-ground nominal propagates consistently. Scoped to
            # single_phase/center_tap — wye/delta subtypes carry their own √3.
            if subtype in ("single_phase", "center_tap")
                bf = _winding_phase_to_phase(net, t, "terminal_map_from"; roles) ? sqrt(3.0) : 1.0
                bt = _winding_phase_to_phase(net, t, "terminal_map_to"; roles) ? sqrt(3.0) : 1.0
                ratio *= bf / bt
            end
            add_xfmr!(f, b, order, 2, id, ratio; decided=rated)
        end
    end

    # n-winding: edge from winding 1 to every other winding (ratio v_nom_j/v_nom_1).
    # Bus nominals are per conductor (phase-to-reference). A WYE winding's v_nom
    # is already its line-to-neutral coil voltage, but a three-phase DELTA
    # winding's v_nom is the line-to-line coil voltage, √3 above it, and so is
    # that of a two-terminal coil between two phases. When the case does not
    # decide where the coils of a pair stand (`winding_voltage.jl`), a
    # two-terminal coil counts with its v_nom.
    n_winding = get(xfmr, "n_winding", Dict())
    context = isempty(n_winding) ? nothing : _winding_context(net)
    order = findfirst(==("n_winding"), TRANSFORMER_SUBTYPES)
    for (id, t) in n_winding
        ws = _nw_windings(t)
        isempty(ws) && continue
        factors = _winding_factors(context, "n_winding", t; ws)
        isempty(ws[1].bus) && continue
        for j in 2:length(ws)
            (isempty(ws[j].bus) || ws[j].bus == ws[1].bus) && continue
            decided = factors[1].reason === nothing && factors[j].reason === nothing
            per_conductor(k) = length(ws[k].terminal_map) == 2 ?
                (decided ? ws[k].v_nom / factors[k].k : ws[k].v_nom) :
                ws[k].connection == "DELTA" && length(ws[k].terminal_map) == 3 ?
                ws[k].v_nom / sqrt(3.0) : ws[k].v_nom
            v1, vj = per_conductor(1), per_conductor(j)
            add_xfmr!(ws[1].bus, ws[j].bus, order, j, id, v1 > 0 ? vj / v1 : 1.0; decided=decided && v1 > 0)
        end
    end
    for (bus, edges) in ranked
        adj[bus] = last.(sort!(edges; by=first))
    end

    # A neutral-only branch carries no phase conductor and therefore no
    # nominal phase voltage between its buses.
    lines = get(net, "line", Dict())
    for id in sort!(collect(keys(lines)))
        l = lines[id]
        _neutral_only_branch(l, roles) && continue
        f = get(l, "bus_from", nothing); t = get(l, "bus_to", nothing)
        (f isa AbstractString && t isa AbstractString) || continue
        add_adj!(f, t, :line, id, 1.0)
    end

    switches = get(net, "switch", Dict())
    for id in sort!(collect(keys(switches)))
        sw = switches[id]
        get(sw, "open_switch", false) && continue
        _neutral_only_branch(sw, roles) && continue
        f = get(sw, "bus_from", nothing); t = get(sw, "bus_to", nothing)
        (f isa AbstractString && t isa AbstractString) || continue
        add_adj!(f, t, :switch, id, 1.0)
    end

    adj
end

# Buses without a phase level whose terminals are all neutral/earth-role and
# that are reached from a leveled bus through neutral-only lines or closed
# switches (for example, a grounding-electrode bus).
function _neutral_only_buses(net::Dict{String,Any}, assigned::AbstractDict)::Set{String}
    roles = _index_roles(net)
    reached = Set{String}()
    roles isa TerminalRoles || return reached
    buses = get(net, "bus", Dict())
    adj = Dict{String,Vector{String}}()
    for kind in ("line", "switch"), (_, br) in get(net, kind, Dict())
        kind == "switch" && get(br, "open_switch", false) && continue
        _neutral_only_branch(br, roles) || continue
        f = get(br, "bus_from", nothing); t = get(br, "bus_to", nothing)
        (f isa AbstractString && t isa AbstractString) || continue
        push!(get!(adj, f, String[]), t)
        push!(get!(adj, t, String[]), f)
    end
    function return_only(id)
        b = get(buses, id, nothing)
        names = b isa AbstractDict ? get(b, "terminal_names", nothing) : nothing
        names isa AbstractVector && !isempty(names) &&
            all(t -> _return_only_label(t, roles), names)
    end
    queue = [id for id in keys(assigned) if haskey(adj, id)]
    seen = Set{String}(queue)
    while !isempty(queue)
        bus = popfirst!(queue)
        for nb in get(adj, bus, String[])
            (nb in seen || haskey(assigned, nb) || !return_only(nb)) && continue
            push!(seen, nb); push!(reached, nb); push!(queue, nb)
        end
    end
    reached
end

function _cluster_voltage_levels(assigned::Dict{String,Float64};
                                  tol::Float64=0.05)
    # Sort buses by voltage so clustering is deterministic, then group
    # sequentially using a running-mean centroid per cluster.
    sorted_pairs = sort(collect(assigned), by=last)
    clusters = Vector{Tuple{Float64,Vector{String}}}()  # (centroid, members)

    for (bus, v) in sorted_pairs
        if !isempty(clusters)
            centroid, members = clusters[end]
            if abs(v - centroid) / max(centroid, 1.0) <= tol
                push!(members, bus)
                # update running mean
                new_centroid = centroid + (v - centroid) / length(members)
                clusters[end] = (new_centroid, members)
                continue
            end
        end
        push!(clusters, (v, String[bus]))
    end

    Dict{Float64,Vector{String}}(c => m for (c, m) in clusters)
end

# Voltage bands, applied to the per-conductor (phase-to-neutral) nominal voltage.
# Each band includes its lower edge: LV < 1 kV ≤ MV < 35 kV ≤ HV < 100 kV ≤ EHV.
# Every pass that sorts a voltage into LV/MV/HV/EHV goes through this helper, so
# a bus at exactly an edge lands in the same band everywhere.
const _VOLTAGE_BAND_EDGES_V = (MV = 1_000.0, HV = 35_000.0, EHV = 100_000.0)

function _voltage_band(v::Real)::String
    v >= _VOLTAGE_BAND_EDGES_V.EHV && return "EHV"
    v >= _VOLTAGE_BAND_EDGES_V.HV && return "HV"
    v >= _VOLTAGE_BAND_EDGES_V.MV && return "MV"
    "LV"
end

function _voltage_level_label(v_volts::Float64)::String
    kv = v_volts / 1000.0
    band = _voltage_band(v_volts)
    band == "LV" ? "LV_$(round(Int, v_volts))V" :
    band == "MV" ? "MV_$(round(kv, digits=1))kV" :
                   "$(band)_$(round(Int, kv))kV"
end

function _transformer_transitions(net::Dict{String,Any},
                                   assigned::Dict{String,Float64}; phase_order=Dict())
    transitions = Dict{String,Any}[]
    xfmr = get(net, "transformer", Dict())
    for subtype in TRANSFORMER_SUBTYPES
        subtype in WINDING_LIST_SUBTYPES && continue   # n_winding below
        sub = get(xfmr, subtype, nothing)
        sub isa Dict || continue
        for (id, t) in sub
            f = get(t, "bus_from", nothing)
            b = get(t, "bus_to",   nothing)
            vf = get(assigned, f, nothing)
            vt = get(assigned, b, nothing)
            push!(transitions, Dict{String,Any}(
                "id"           => id,
                "subtype"      => subtype,
                "vector_group" => _derive_vector_group(net, subtype, t;phase_order),
                "phase_relation" => transformer_phase_relation(net,subtype,t;phase_order),
                "bus_from"     => f,
                "bus_to"       => b,
                "v_from"       => vf,
                "v_to"         => vt,
                "level_from"   => vf !== nothing ? _voltage_level_label(vf) : "unknown",
                "level_to"     => vt !== nothing ? _voltage_level_label(vt) : "unknown"
            ))
        end
    end

    # n-winding: one transition row per winding 1 → winding j boundary.
    for (id, t) in get(xfmr, "n_winding", Dict())
        ws = _nw_windings(t)
        isempty(ws) && continue
        f  = ws[1].bus
        vf = get(assigned, f, nothing)
        for j in 2:length(ws)
            b  = ws[j].bus
            vt = get(assigned, b, nothing)
            push!(transitions, Dict{String,Any}(
                "id"           => "$(id) (w1→w$j)",
                "subtype"      => "n_winding",
                "vector_group" => _derive_vector_group(net,"n_winding",t;phase_order,to_winding=j),
                "phase_relation" => transformer_phase_relation(net,"n_winding",t;phase_order,to_winding=j),
                "bus_from"     => f,
                "bus_to"       => b,
                "v_from"       => vf,
                "v_to"         => vt,
                "level_from"   => vf !== nothing ? _voltage_level_label(vf) : "unknown",
                "level_to"     => vt !== nothing ? _voltage_level_label(vt) : "unknown"
            ))
        end
    end
    transitions
end

function _check_level_crossing_lines(net::Dict{String,Any},
                                      assigned::Dict{String,Float64},
                                      findings::Vector{Finding})
    roles = _index_roles(net)
    for (id, l) in get(net, "line", Dict())
        # A neutral bond between buses of different levels is not a crossing.
        _neutral_only_branch(l, roles) && continue
        f = get(l, "bus_from", nothing); t = get(l, "bus_to", nothing)
        vf = get(assigned, f, nothing); vt = get(assigned, t, nothing)
        (vf === nothing || vt === nothing) && continue
        if abs(vf - vt) / max(vf, 1.0) > 0.05
            push!(findings, Finding(ERROR, "E.VOLT.LINE_CROSSING",
                :voltage_levels, :line, id,
                "Line '$id' connects buses at different voltage levels " *
                "($(round(vf/1000,digits=2)) kV ↔ $(round(vt/1000,digits=2)) kV). " *
                "Only transformers should cross voltage levels.",
                Dict{String,Any}("line" => id, "v_from" => vf, "v_to" => vt)))
        end
    end
end

# A high-leg power unit is left out of level propagation (the center-tapped
# unit fixes the scalar bus nominal), but its own ratio is still checked: its
# secondary closes the delta across the bank's line-to-line voltage, which is
# twice the leg level the lighting unit establishes.
function _check_high_leg_ratio(roles, id, t, assigned, findings, bank)
    # Whether this is a bank at all is not established: nothing to check it against.
    bank.status == "undetermined" && return
    leg = get(assigned, get(t, "bus_to", nothing), nothing)
    vt_ref = get(t, "v_nom_to", nothing)
    if bank.amplitude_ratio !== nothing
        # Traced primary phasors and declared turns ratios give the secondary
        # amplitude this unit actually produces, against the bank's
        # line-to-line voltage (twice the leg voltage of the lighting unit).
        # A free tap that can both close and miss the delta is not a
        # contradiction in the data: nothing to report.
        bank.status == "unverified" && return
        abs(bank.amplitude_ratio - 1) > 0.1 || return
        push!(findings, Finding(WARNING, "W.VOLT.XFMR_RATIO",
            :voltage_levels, :transformer, id,
            "Transformer '$id' is connected as the power unit of a high-leg delta bank, but its " *
            "secondary voltage is $(round(100 * bank.amplitude_ratio, digits=1)) % of the bank's " *
            "line-to-line voltage (twice the leg voltage set by center-tapped unit " *
            "'$(bank.lighting)'): the delta does not close. " *
            (iszero(bank.amplitude_ratio) ?
                "Both primary terminals are fed from the same source conductor, so there is no " *
                "voltage across the winding. Check its primary terminal map." :
                "Check its voltage ratings and the magnitude of the phase it is fed from."),
            Dict{String,Any}("id" => id, "basis" => "high_leg_line_to_line",
                "secondary_amplitude_ratio" => bank.amplitude_ratio,
                "secondary_amplitude_range" => bank.amplitude_range === nothing ? nothing : collect(bank.amplitude_range),
                "lighting_unit" => bank.lighting,
                "leg_level_v" => leg, "bank_line_to_line_v" => leg isa Real ? 2 * leg : nothing,
                "v_nom_to" => vt_ref isa Real ? Float64(vt_ref) : nothing, "status" => bank.status)))
        return
    end
    # Phasors not established: fall back to the nominal levels of the two buses.
    f = get(t, "bus_from", nothing)
    vf_bus = get(assigned, f, nothing)
    vf_ref = get(t, "v_nom_from", nothing)
    all(v -> v isa Real && isfinite(v) && v > 0, (vf_bus, leg, vf_ref, vt_ref)) || return
    # Phase-to-phase primary: both terminals are phases under the resolved roles.
    tf = get(t, "terminal_map_from", nothing)
    is_return(x) = _is_return_label(roles, x)
    primary_ll = tf isa AbstractVector && length(tf) == 2 && all(x -> x isa AbstractString, tf) &&
        !any(is_return, tf) ? sqrt(3.0) : 1.0
    expected = Float64(vt_ref) / (Float64(vf_ref) / primary_ll)   # secondary L-L per primary per-conductor volt
    actual = 2 * leg / vf_bus
    abs(expected - actual) / max(expected, 1e-6) > 0.1 || return
    push!(findings, Finding(WARNING, "W.VOLT.XFMR_RATIO",
        :voltage_levels, :transformer, id,
        "Transformer '$id' is the power unit of a high-leg delta bank, but its turns ratio " *
        "$(round(expected, digits=4)) is inconsistent with the bank's line-to-line voltage " *
        "(twice the $(round(leg, digits=1)) V leg level set by the center-tapped unit: " *
        "ratio $(round(actual, digits=4))).",
        Dict{String,Any}("id" => id, "turns_ratio" => expected, "bus_ratio" => actual,
            "basis" => "high_leg_line_to_line", "leg_level_v" => leg,
            "bank_line_to_line_v" => 2 * leg, "v_nom_to" => Float64(vt_ref), "status" => bank.status)))
end

function _check_transformer_ratio_consistency(net::Dict{String,Any},
                                               assigned::Dict{String,Float64},
                                               findings::Vector{Finding};
                                               banks=_high_leg_banks(net))
    xfmr = get(net, "transformer", Dict())
    roles = _index_roles(net)
    high_leg = _high_leg_power_units(banks)
    bank_of = Dict(b.id => b for b in banks)
    for subtype in TRANSFORMER_SUBTYPES
        sub = get(xfmr, subtype, nothing)
        sub isa Dict || continue
        for (id, t) in sub
            if (subtype, string(id)) in high_leg
                _check_high_leg_ratio(roles, string(id), t, assigned, findings, bank_of[string(id)])
                continue
            end
            f = get(t, "bus_from", nothing); b = get(t, "bus_to", nothing)
            vf_bus = get(assigned, f, nothing)
            vt_bus = get(assigned, b, nothing)
            vf_ref = get(t, "v_nom_from", nothing)
            vt_ref = get(t, "v_nom_to",   nothing)
            (vf_bus === nothing || vt_bus === nothing) && continue
            (vf_ref === nothing || vt_ref === nothing) && continue
            expected_ratio = Float64(vt_ref) / Float64(vf_ref)
            # Apply the same phase-to-phase √3 correction the nominal-voltage
            # propagation uses, so a SWER (phase-to-phase-tapped 1-phase)
            # transformer's raw line-to-line v_nom is not compared against the
            # phase-to-ground bus ratio — that mismatch was a false XFMR_RATIO.
            if subtype in ("single_phase", "center_tap")
                bf = _winding_phase_to_phase(net, t, "terminal_map_from"; roles) ? sqrt(3.0) : 1.0
                bt = _winding_phase_to_phase(net, t, "terminal_map_to"; roles) ? sqrt(3.0) : 1.0
                expected_ratio *= bf / bt
            end
            actual_ratio   = vt_bus / vf_bus
            if abs(expected_ratio - actual_ratio) / max(expected_ratio, 1e-6) > 0.1
                push!(findings, Finding(WARNING, "W.VOLT.XFMR_RATIO",
                    :voltage_levels, :transformer, id,
                    "Transformer '$id' turns ratio $(round(expected_ratio, digits=3)) " *
                    "inconsistent with adjacent bus voltage ratio " *
                    "$(round(actual_ratio, digits=3)).",
                    Dict{String,Any}("id" => id,
                                     "turns_ratio"    => expected_ratio,
                                     "bus_ratio"      => actual_ratio)))
            end
        end
    end
end

"""
    _assign_nominal_voltages(net) -> Dict{String,Float64}

BFS from the nominal voltage of every source to assign a phase-to-neutral nominal
voltage (V) to every reachable bus. Transformer edges apply the v_nom_to/v_nom_from ratio.
Used by `diagnose_infeasibility` to derive per-unit voltage thresholds for buses
that have no explicit v_min/v_max.
"""
_assign_nominal_voltages(net::Dict{String,Any})::Dict{String,Float64} =
    _propagate_voltages(net, _source_bus_nominals(_source_nominals(net)))

# As `_assign_nominal_voltages`, from the largest set-point magnitude of each
# source. A solver start wants the operating point, and it must not depend on the
# units of `net`, which the evidence for a nominal does.
function _assign_setpoint_voltages(net::Dict{String,Any})::Dict{String,Float64}
    assigned = Dict{String,Float64}()
    for (_, vs) in get(net, "voltage_source", Dict())
        bus, magnitudes = get(vs, "bus", nothing), get(vs, "v_magnitude", nothing)
        bus isa AbstractString && magnitudes !== nothing && !isempty(magnitudes) || continue
        v = maximum(Float64.(magnitudes))
        assigned[bus] = max(v, get(assigned, bus, v))
    end
    _propagate_voltages(net, assigned)
end

# Voltages of all buses reached from those in `assigned`, which is filled in.
function _propagate_voltages(net, assigned)
    adjacency = _build_voltage_adjacency(net)
    queue = _level_seeds(assigned)
    while !isempty(queue)
        bus = popfirst!(queue)
        v = assigned[bus]
        for (neighbor, _, _, ratio) in get(adjacency, bus, [])
            haskey(assigned, neighbor) && continue
            assigned[neighbor] = v * ratio
            push!(queue, neighbor)
        end
    end

    assigned
end

# The voltage levels for a pass that needs them as input. Computed once per
# analysis run; read-only for callers.
_voltage_levels(net) =
    _memoized(() -> voltage_level_analysis(net, Finding[]), :voltage_levels, net)
