"""
    voltage_level_analysis(net, findings) -> Dict{String,Any}

Propagate nominal voltage through the network graph via BFS from each
voltage source, assigning a voltage level to every bus. Transformers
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

A level is the nominal voltage of one conductor to the reference, so a
transformer edge takes the ratio of the per-conductor voltages its windings
imply: a coil between two phases of a three-phase system counts with `v_nom/√3`,
one between two split-phase legs with `v_nom/2` (`_winding_factors`). Where the
case does not determine a winding's factor, a determined transformer between the
same buses goes first, and `W.VOLT.WINDING_BASIS` reports the winding. A
consistency Finding that compares against such an edge says so
(`detail["winding_basis_assumed"]`).
"""
function voltage_level_analysis(net::Dict{String,Any},
                                 findings::Vector{Finding}; phase_order=Dict())::Dict{String,Any}
    # A direct call builds whole-network indices once, as inside `analyze`.
    _analysis_memo_active() || return _with_analysis_memo(() -> voltage_level_analysis(net, findings; phase_order=phase_order))
    result = Dict{String,Any}()
    buses  = get(net, "bus", Dict())
    isempty(buses) && return result

    # assigned_level: bus_id => nominal voltage in V (Float64)
    assigned_level = Dict{String,Float64}()

    # --- Seed from voltage sources ---
    for (id, vs) in get(net, "voltage_source", Dict())
        bus = get(vs, "bus", nothing)
        bus isa AbstractString || continue
        vm  = get(vs, "v_magnitude", nothing)
        vm === nothing && continue
        vals = Float64.(vm)
        isempty(vals) && continue
        vnom = maximum(vals)   # take peak phase voltage as nominal
        assigned_level[bus] = vnom
    end

    # --- BFS propagation ---
    # Build adjacency: bus => Vector of (neighbor_bus, edge_type, edge_id, ratio, assumed)
    # ratio = 1.0 for same-level edges; per-conductor nominal ratio for transformers
    # High-leg banks are resolved once and shared by every step below.
    high_leg_banks = _high_leg_banks(net)
    high_leg = _high_leg_power_units(high_leg_banks)
    units = _level_transformer_edges(net; high_leg=high_leg)
    adjacency = _build_voltage_adjacency(net, units)

    resting = _propagate_levels!(assigned_level, adjacency) do neighbor, existing_v, expected_v, edge_id, assumed
        detail = Dict{String,Any}("bus" => neighbor,
                                  "existing_v" => existing_v,
                                  "expected_v" => expected_v,
                                  "via_edge"   => edge_id)
        assumed && (detail["winding_basis_assumed"] = true)
        push!(findings, Finding(ERROR, "E.VOLT.LEVEL_MISMATCH",
            :voltage_levels, :bus, neighbor,
            "Bus '$neighbor' assigned conflicting voltage levels " *
            "$(round(existing_v/1000, digits=2)) kV and " *
            "$(round(expected_v/1000, digits=2)) kV." * (assumed ? _ASSUMED_BASIS_NOTE : ""), detail))
    end
    assumed_windings = _winding_basis_findings!(findings, units, resting, assigned_level)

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
    result["voltage_basis"]       = "phase_to_reference"
    result["voltage_basis_note"]  = "Nominal phase-to-reference magnitudes; balanced three-phase line-to-line values are √3 times these values."
    result["n_levels"]            = length(levels_out)
    result["bus_voltage_map"]     = Dict(k => v for (k, v) in assigned_level)
    result["unassigned_buses"]    = unassigned
    result["neutral_only_buses"]  = sort!(collect(neutral_only))
    result["assumed_windings"]    = assumed_windings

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
    _check_transformer_ratio_consistency(net, assigned_level, findings; banks=high_leg_banks, units=units)

    result
end

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

# One record per winding pair of an isolating or regulating unit:
#   ratio    per-conductor nominal of `to` over that of `from`
#   windings the two winding numbers
#   rated    both nameplate voltages are given and nonzero
#   assumed  windings whose factor the case does not determine, as the records
#            `W.VOLT.WINDING_BASIS` reports
# High-leg power units are left out: the center-tapped unit of the bank fixes the
# scalar nominal of their bus, and `_check_high_leg_ratio` checks their ratio.
const _LevelUnit = @NamedTuple{subtype::String, id::String, windings::NTuple{2,Int}, from::String,
                               to::String, ratio::Float64, rated::Bool, assumed::Vector{Dict{String,Any}}}

function _level_transformer_edges(net::Dict{String,Any}; high_leg=_high_leg_power_units(net))
    units = _LevelUnit[]
    xfmr = get(net, "transformer", Dict())
    ctx = _WindingContext(net)
    assumed(windings...) = Dict{String,Any}[
        Dict{String,Any}("winding" => k, "bus" => bus, "v_nom" => v, "reason" => String(f.basis),
                         "assumed_factor" => f.k)
        for (k, bus, v, f) in windings if f.assumed]
    for subtype in TRANSFORMER_SUBTYPES
        subtype in WINDING_LIST_SUBTYPES && continue   # n_winding below
        sub = get(xfmr, subtype, nothing)
        sub isa Dict || continue
        for (id, t) in sub
            (subtype, string(id)) in high_leg && continue
            f = get(t, "bus_from", nothing); b = get(t, "bus_to", nothing)
            (f isa AbstractString && b isa AbstractString) || continue
            vf = get(t, "v_nom_from", nothing)
            vt = get(t, "v_nom_to",   nothing)
            rated = vf !== nothing && vt !== nothing && Float64(vf) != 0
            f_from, f_to = _winding_factors(ctx, subtype, t)
            # The raw ratio first: equal factors leave it exactly as it is.
            ratio = rated ? Float64(vt) / Float64(vf) * (f_from.k / f_to.k) : 1.0
            push!(units, (subtype=subtype, id=string(id), windings=(1, 2), from=String(f), to=String(b),
                          ratio=ratio, rated=rated, assumed=assumed((1, f, vf, f_from), (2, b, vt, f_to))))
        end
    end
    # n-winding: a reference winding to every other winding.
    for (id, t) in get(xfmr, "n_winding", Dict())
        ws = _nw_windings(t)
        isempty(ws) && continue
        fs = _winding_factors(ctx, "n_winding", t)
        r = _reference_winding(fs)
        w1, v1 = ws[r], ws[r].v_nom / fs[r].k
        isempty(w1.bus) && continue
        for j in eachindex(ws)
            j == r && continue
            w, v = ws[j], ws[j].v_nom / fs[j].k
            (isempty(w.bus) || w.bus == w1.bus) && continue
            push!(units, (subtype="n_winding", id=string(id), windings=(r, j), from=w1.bus, to=w.bus,
                          ratio=v1 > 0 ? v / v1 : 1.0, rated=v1 > 0,
                          assumed=assumed((r, w1.bus, w1.v_nom, fs[r]), (j, w.bus, w.v_nom, fs[j]))))
        end
    end
    units
end

function _build_voltage_adjacency(net::Dict{String,Any}, units=_level_transformer_edges(net))
    # adjacency: bus => [(neighbor, edge_type, edge_id, ratio, assumed)]
    adj = Dict{String,Vector{Tuple{String,Symbol,String,Float64,Bool}}}()
    roles = _index_roles(net)

    function add_adj!(a, b, etype, eid, ratio, assumed=false)
        # A unit whose windings share one bus (a zig-zag leg) relates no two
        # buses' levels; its coils span internal terminals, not bus voltages.
        a == b && return
        push!(get!(adj, a, []), (b, etype, eid, ratio, assumed))
        push!(get!(adj, b, []), (a, etype, eid, 1.0/ratio, assumed))
    end

    # Transformers first so transformer-defined level boundaries take BFS priority
    # over line edges. When both a transformer and a line connect the same two
    # buses, the transformer must win to detect line-crossing violations correctly.
    # That holds for a transformer whose winding factor is an assumption, too: the
    # assumption is wrong by 2 at most, a line across a unit by its whole ratio.
    # Among transformers, the determined ones come first, then those with one
    # undetermined winding, in an order that does not depend on the dictionary.
    rank(u) = isempty(u.assumed) ? (0, "", "") : (length(u.assumed), u.subtype, u.id)
    for u in sort(units; by=rank)
        # A negative rating (E.DOM.XFMR_VREF_INVALID) defines no level.
        add_adj!(u.from, u.to, :transformer, u.id, u.ratio > 0 ? u.ratio : 1.0, !isempty(u.assumed))
    end

    # A neutral-only branch carries no phase conductor and therefore no
    # nominal phase voltage between its buses.
    for (id, l) in get(net, "line", Dict())
        _neutral_only_branch(l, roles) && continue
        f = get(l, "bus_from", nothing); t = get(l, "bus_to", nothing)
        (f isa AbstractString && t isa AbstractString) || continue
        add_adj!(f, t, :line, id, 1.0)
    end

    for (id, sw) in get(net, "switch", Dict())
        get(sw, "open_switch", false) && continue
        _neutral_only_branch(sw, roles) && continue
        f = get(sw, "bus_from", nothing); t = get(sw, "bus_to", nothing)
        (f isa AbstractString && t isa AbstractString) || continue
        add_adj!(f, t, :switch, id, 1.0)
    end

    adj
end

# Breadth-first propagation from the buses already in `assigned`. Calls
# `on_conflict(bus, existing_v, expected_v, edge_id, assumed)` when an edge
# disagrees with a level by more than 5 %; `assumed` marks an edge whose ratio
# rests on an undetermined winding. Returns the ratio of every such edge that
# assigned a level, by (from, to) bus.
function _propagate_levels!(on_conflict, assigned::Dict{String,Float64}, adjacency)
    queue = collect(keys(assigned))
    resting = Dict{Tuple{String,String},Float64}()
    while !isempty(queue)
        bus = popfirst!(queue)
        current_v = assigned[bus]
        for (neighbor, _, edge_id, ratio, assumed) in get(adjacency, bus, [])
            expected_v = current_v * ratio
            if haskey(assigned, neighbor)
                existing_v = assigned[neighbor]
                # Check consistency: allow 5% tolerance for floating point
                abs(existing_v - expected_v) / max(expected_v, 1.0) > 0.05 &&
                    on_conflict(neighbor, existing_v, expected_v, edge_id, assumed)
            else
                assigned[neighbor] = expected_v
                push!(queue, neighbor)
                assumed && (resting[(bus, neighbor)] = ratio)
            end
        end
    end
    resting
end

const _ASSUMED_BASIS_NOTE = " The transformer's ratio is itself an assumption (W.VOLT.WINDING_BASIS)."

const _WINDING_BASIS_REASONS = Dict(
    "phase_pair_unknown_angle" =>
        "between two phases, and neither the sources nor the wiring show the angle between them " *
        "(read as a three-phase pair: v_nom/√3; a split-phase pair would be v_nom/2)",
    "series_midpoint" =>
        "in series with another coil through an internal terminal, as in a zig-zag leg, so its " *
        "rating alone does not give the phase voltage (read as v_nom)",
    "unresolved_roles" =>
        "at a terminal without a single phase, neutral or earth role (read as v_nom)")

# One `W.VOLT.WINDING_BASIS` per unit with an undetermined winding between buses
# that have levels, saying which levels rest on the assumption. Returns the
# records for the result.
function _winding_basis_findings!(findings, units, resting, assigned)
    grouped = Dict{Tuple{String,String},Vector{_LevelUnit}}()
    for u in units
        isempty(u.assumed) || u.from == u.to || !haskey(assigned, u.from) || !haskey(assigned, u.to) ||
            push!(get!(grouped, (u.subtype, u.id), _LevelUnit[]), u)
    end
    records = Dict{String,Any}[]
    for key in sort!(collect(keys(grouped)))
        subtype, id = key
        windings = sort!(unique(w for u in grouped[key] for w in u.assumed); by=w -> w["winding"])
        # Every unit that implies the level an assumed edge between its buses set,
        # not only the one of several parallel units that happened to set it.
        set_by(from, to, ratio) = isapprox(get(resting, (from, to), NaN), ratio; rtol=0.05)
        buses = sort!(unique!(String[b for u in grouped[key] for (a, b, ratio) in
                                     ((u.from, u.to, u.ratio), (u.to, u.from, 1 / u.ratio))
                                     if set_by(a, b, ratio)]))
        record = Dict{String,Any}("id" => id, "subtype" => subtype, "windings" => windings,
                                  "levels_resting_on_assumption" => buses)
        push!(records, record)
        described = join(("winding $(w["winding"]) at bus '$(w["bus"])' is connected " *
                          _WINDING_BASIS_REASONS[w["reason"]] for w in windings), "; ")
        consequence = isempty(buses) ?
            "The levels of its buses come from other paths; its ratio is compared with them on this reading." :
            "The nominal voltage of bus $(join(("'$b'" for b in buses), ", ")), and of everything " *
            "supplied from there, rests on this reading. Check it before using limits inferred from " *
            "the level; `augment_case` takes a bus's `v_declared` instead where one is given."
        push!(findings, Finding(WARNING, "W.VOLT.WINDING_BASIS", :voltage_levels, :transformer, id,
            "Transformer '$id': $described. $consequence", deepcopy(record)))
    end
    records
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
                                               banks=_high_leg_banks(net),
                                               units=_level_transformer_edges(net; high_leg=_high_leg_power_units(banks)))
    roles = _index_roles(net)
    power_units = get(get(net, "transformer", Dict()), "single_phase", Dict())
    for bank in banks
        _check_high_leg_ratio(roles, bank.id, power_units[bank.id], assigned, findings, bank)
    end
    for u in units
        u.rated || continue
        vf_bus = get(assigned, u.from, nothing)
        vt_bus = get(assigned, u.to, nothing)
        (vf_bus === nothing || vt_bus === nothing) && continue
        actual_ratio = vt_bus / vf_bus
        abs(u.ratio - actual_ratio) / max(u.ratio, 1e-6) > 0.1 || continue
        detail = Dict{String,Any}("id" => u.id, "turns_ratio" => u.ratio, "bus_ratio" => actual_ratio)
        label = "Transformer '$(u.id)'"
        if u.subtype == "n_winding"
            detail["winding"] = u.windings[2]
            label *= " winding $(u.windings[1]) to winding $(u.windings[2])"
        end
        assumed = !isempty(u.assumed)
        assumed && (detail["winding_basis_assumed"] = true)
        push!(findings, Finding(WARNING, "W.VOLT.XFMR_RATIO",
            :voltage_levels, :transformer, u.id,
            "$label turns ratio $(round(u.ratio, digits=3)) " *
            "inconsistent with adjacent bus voltage ratio " *
            "$(round(actual_ratio, digits=3))." * (assumed ? _ASSUMED_BASIS_NOTE : ""), detail))
    end
end

"""
    _assign_nominal_voltages(net) -> Dict{String,Float64}

BFS from every voltage source to assign a phase-to-neutral nominal voltage (V)
to every reachable bus, by the propagation `voltage_level_analysis` reports.
Used by `diagnose_infeasibility` to derive per-unit voltage thresholds for buses
that have no explicit v_min/v_max.
"""
function _assign_nominal_voltages(net::Dict{String,Any})::Dict{String,Float64}
    assigned = Dict{String,Float64}()

    for (_, vs) in get(net, "voltage_source", Dict())
        bus = get(vs, "bus", nothing)
        bus isa AbstractString || continue
        vm = get(vs, "v_magnitude", nothing)
        vm === nothing && continue
        vals = Float64.(vm)
        isempty(vals) && continue
        assigned[bus] = maximum(vals)
    end

    _propagate_levels!((_...) -> nothing, assigned, _build_voltage_adjacency(net))
    assigned
end
