# Wires-per-voltage-level classification and neutral grounding analysis.
#
# _wires_by_level   — 3-wire vs 4-wire per voltage level; flags likely Kron-reduced LV.
# _grounding_analysis — neutral continuity graph; identifies floating neutral sections.
# _earthing_zones   — TT/TN/IT/MV earthing classification per galvanic island.

# ---------------------------------------------------------------------------
# 2. Wires per voltage level — Kron-reduction likelihood
# ---------------------------------------------------------------------------

# How each electrically connected section is supplied, by bus.
#
# A section is a galvanic zone: buses joined by phase-carrying lines, closed
# switches and regulators. Isolating transformers join sections, and the supply
# side of a unit is the side nearer a voltage source, counted in transformers
# crossed. It is not read from the record: `bus_from` and winding 1 are
# parameter references, and a unit can be entered in either order.
#
# - A section holding a voltage source is `:other`.
# - A section reached from a nearer one is `:delta_fed` when every winding
#   that lands in it from the supply side is delta-connected: the supply brings
#   out no neutral that could have been removed, so the section is three-wire
#   by construction. Any other landing winding makes it `:other`.
# - A section with no path to a source, or tied by a transformer to another
#   section at the same distance (so the direction is not established), is
#   `:unresolved`; nothing is concluded about it.
#
# The test is per section, not per nominal voltage: two feeders at the same
# voltage do not vouch for each other.
# Distance of each zone from a voltage source, in isolating transformers
# crossed: 0 for a zone holding a source, -1 for a zone with no path to one.
# `source_zones` holds the zone of each source, 0 for none; `units` lists, per
# isolating unit, the zones its windings land in.
function _zone_source_distance(source_zones, nz, units)
    dist = fill(-1, nz)
    queue = Int[]
    for k in source_zones
        (k == 0 || dist[k] == 0) && continue
        dist[k] = 0; push!(queue, k)
    end
    neighbors = [Int[] for _ in 1:nz]
    for zs in units, k in zs, j in zs
        j == k || push!(neighbors[k], j)
    end
    while !isempty(queue)
        k = popfirst!(queue)
        for j in neighbors[k]
            dist[j] == -1 || continue
            dist[j] = dist[k] + 1; push!(queue, j)
        end
    end
    dist
end

function _section_supply(net)::Dict{String,Symbol}
    zones = _galvanic_zones(net)
    nz = length(zones)
    zone_of = Dict{String,Int}()
    for (k, zone) in enumerate(zones), b in zone
        zone_of[b] = k
    end

    # Each isolating unit as its windings: (section, is_delta).
    units = Vector{Vector{Tuple{Int,Bool}}}()
    all_xfmr = get(net, "transformer", Dict())
    for subtype in TRANSFORMER_SUBTYPES
        subtype in GALVANIC_CONTINUOUS_SUBTYPES && continue
        group = all_xfmr isa AbstractDict ? get(all_xfmr, subtype, nothing) : nothing
        group isa AbstractDict || continue
        for (_, t) in group
            t isa AbstractDict || continue
            windings = Tuple{Int,Bool}[]
            if subtype in WINDING_LIST_SUBTYPES
                for w in _nw_windings(t)
                    k = get(zone_of, w.bus, 0)
                    k == 0 || push!(windings, (k, w.connection == "DELTA"))
                end
            else
                for (field, delta) in (("bus_from", subtype == "delta_wye"),
                                       ("bus_to", subtype == "wye_delta"))
                    bus = get(t, field, nothing)
                    k = bus isa AbstractString ? get(zone_of, string(bus), 0) : 0
                    k == 0 || push!(windings, (k, delta))
                end
            end
            length(unique(first.(windings))) > 1 && push!(units, windings)
        end
    end

    source_zones = [get(zone_of, string(get(vs, "bus", "")), 0)
                    for vs in values(get(net, "voltage_source", Dict())) if vs isa AbstractDict]
    dist = _zone_source_distance(source_zones, nz, [first.(w) for w in units])

    n_delta = zeros(Int, nz); n_other = zeros(Int, nz); tied = falses(nz)
    for windings in units, (k, delta) in windings
        dist[k] > 0 || continue
        nearest = minimum(dist[j] for (j, _) in windings if j != k)
        if nearest < dist[k]
            delta ? (n_delta[k] += 1) : (n_other[k] += 1)
        elseif nearest == dist[k]
            tied[k] = true
        end
    end

    out = Dict{String,Symbol}()
    for (k, zone) in enumerate(zones)
        status = dist[k] == 0 ? :other :
            (dist[k] < 0 || tied[k]) ? :unresolved :
            n_other[k] > 0 ? :other : n_delta[k] > 0 ? :delta_fed : :unresolved
        for b in zone
            out[b] = status
        end
    end
    out
end

# Loads with one terminal that is not a neutral, per level: an implicit ground return.
function _implicit_ground_loads(net, neutral_of, level_of, n_levels)
    out = [String[] for _ in 1:n_levels]
    for (lid, l) in get(net, "load", Dict())
        b = get(l, "bus", "")
        k = get(level_of, b, 0)
        k == 0 && continue
        tm = get(l, "terminal_map", String[])
        nn = get(neutral_of, b, nothing)
        (nn !== nothing && nn in tm) && continue
        length(tm) == 1 && push!(out[k], lid)
    end
    return out
end

# The closed branches with both ends in one level, in one pass over the case: per level
# the conductor counts (`sizes`), whether a terminal map cannot be read (`malformed`),
# and the supply status of the sections that have a branch (`supplies`). A line or
# switch that is not an object could be anywhere: it makes every level `malformed`.
function _level_branches(net, level_of, n_levels, supply)
    sizes = [Set{Int}() for _ in 1:n_levels]
    malformed = falses(n_levels)
    supplies = [Set{Symbol}() for _ in 1:n_levels]
    unreadable = false
    for kind in ("line", "switch"), (_, c) in get(net, kind, Dict())
        if !(c isa AbstractDict)
            unreadable = true; continue
        end
        kind == "switch" && get(c, "open_switch", false) && continue
        from = get(c, "bus_from", nothing); to = get(c, "bus_to", nothing)
        k = get(level_of, from, 0)
        k != 0 && k == get(level_of, to, 0) || continue
        status = get(supply, from, :unresolved)
        status == get(supply, to, :unresolved) && push!(supplies[k], status)
        f = get(c, "terminal_map_from", nothing); t = get(c, "terminal_map_to", nothing)
        if !_index_strings(f) || !_index_strings(t) || isempty(f) || length(f) != length(t)
            malformed[k] = true
        else
            push!(sizes[k], length(f))
        end
    end
    unreadable && fill!(malformed, true)
    return (; sizes, malformed, supplies, unreadable)
end

function _wires_by_level(net::Dict{String,Any},
                          findings::Vector{Finding},
                          vl::Dict{String,Any})::Dict{String,Any}
    buses = get(net, "bus", Dict())
    out = Dict{String,Any}()
    isempty(buses) && return out

    levels = [(label, info) for (label, info) in get(vl, "levels", Dict())
              if !isempty(get(info, "buses", String[]))]
    isempty(levels) && return out

    neutral_of = _bus_neutral_map(buses, _case_neutral_labels(net))
    carried = _neutral_branch_buses(net)
    supply = _section_supply(net)

    level_of = Dict{String,Int}()
    for (k, (_, info)) in enumerate(levels), b in info["buses"]
        level_of[b] = k
    end
    implicit = _implicit_ground_loads(net, neutral_of, level_of, length(levels))
    branches = _level_branches(net, level_of, length(levels), supply)

    for (k, (label, info)) in enumerate(levels)
        ids = info["buses"]
        n_with_n = count(in(carried), ids)
        # Buses whose terminals include a neutral (bus `neutral_terminal` or a
        # case neutral label), whether or not a branch carries it.
        n_with_terminal = count(b -> get(neutral_of, b, nothing) !== nothing, ids)
        nominal_v = Float64(get(info, "nominal_v", 0.0))
        is_lv = _voltage_band(nominal_v) == "LV"

        implicit_loads = implicit[k]
        wires = _wire_text(branches.sizes[k], branches.malformed[k], () -> all(in(carried), ids))

        out[label] = Dict{String,Any}(
            "nominal_v"               => nominal_v,
            "n_buses"                 => length(ids),
            "n_with_neutral"          => n_with_n,
            "n_with_neutral_terminal" => n_with_terminal,
            "wires"                   => wires,
            "is_lv"                   => is_lv,
            "n_implicit_ground_loads" => length(implicit_loads)
        )

        # The suspicion needs a branch to be about: service buses that merely
        # share a nominal voltage carry no conductors between them. And a
        # section supplied only by delta secondary windings is three-wire by
        # construction, so only the other sections of the level are candidates.
        not_delta = [b for b in ids if get(supply, b, :unresolved) == :other]
        unresolved = [b for b in ids if get(supply, b, :unresolved) == :unresolved]
        delta_fed = isempty(not_delta) && isempty(unresolved)
        out[label]["delta_fed"] = delta_fed
        out[label]["n_delta_fed_buses"] = length(ids) - length(not_delta) - length(unresolved)
        out[label]["n_supply_unresolved_buses"] = length(unresolved)
        # With a line or switch that is not an object, no section is known to have none.
        branched(set, status) = length(set) > 1 &&
            (branches.unreadable || status in branches.supplies[k])
        # A section whose supply is established as not delta-fed supports the
        # usual reading. One whose supply is not established supports only a
        # conditional one: the missing neutral may be eliminated or absent by
        # construction, and the data do not say which.
        supply_status = branched(not_delta, :other) ? "not_delta_fed" :
            branched(unresolved, :unresolved) ? "unresolved" : nothing
        if is_lv && n_with_n == 0 && supply_status !== nothing
            extra = isempty(implicit_loads) ? "" :
                " $(length(implicit_loads)) load(s) connect phase-to-ground, " *
                "corroborating an implicit neutral."
            message = supply_status == "not_delta_fed" ?
                "Voltage level $label has no neutral conductor on any branch. LV is usually four-wire, so the " *
                "neutral was probably eliminated (e.g. Kron reduction), which assumes 0 V neutral at every bus and " *
                "cannot show neutral voltage rise. Check the source data; some LV systems are genuinely three-wire.$extra" :
                "Voltage level $label has no neutral conductor on any branch, and how it is supplied could not be " *
                "established. If a wye winding supplies it, the neutral was probably eliminated (e.g. Kron reduction); " *
                "if only delta windings do, it is three-wire by construction. Establish the supplying winding first.$extra"
            push!(findings, Finding(INFO, "I.PROV.KRON_LIKELY", :provenance,
                :network, nothing, message,
                Dict{String,Any}("level" => label,
                    "implicit_ground_loads" => sort(implicit_loads),
                    "supply_status" => supply_status,
                    "evidence_kind" => "heuristic_candidate", "history_verified" => false,
                    "knowledge_ids" => ["PSK-000008"],
                    "interpretation" => _finding_interpretation("I.PROV.KRON_LIKELY",
                        Dict{String,Any}("level" => label, "nominal_v" => nominal_v,
                             "n_buses" => length(ids), "n_with_neutral" => n_with_n,
                             "supply_status" => supply_status),
                        supporting_context=isempty(implicit_loads) ? Dict{String,Any}() :
                            Dict{String,Any}("implicit_ground_loads" => sort(implicit_loads))))))
        end
    end

    out
end

# ---------------------------------------------------------------------------
# 3. Neutral grounding — continuity and floating sections
# ---------------------------------------------------------------------------

_grounding_analysis(net::Dict{String,Any}, findings::Vector{Finding}; kw...) =
    _grounding_analysis(_earthing(net), findings; kw...)

function _grounding_analysis(e::_Earthing, findings::Vector{Finding};
                             near_solid_ratio::Float64=0.05)::Dict{String,Any}
    t = e.tp.t
    nbuses = findall(!iszero, e.neutral)
    res = Dict{String,Any}("n_buses_with_neutral" => length(nbuses))
    if isempty(nbuses)
        res["n_grounding_points"]  = 0
        res["n_neutral_components"] = 0
        res["n_floating"]          = 0
        res["earth_return_only_sections"] = Dict{String,Any}[]
        return res
    end

    # Does this terminal list reference the bus's neutral?
    uses_neutral(bus, nodes) =
        nodes !== nothing && (n = _neutral(e, bus); n != 0 && n in nodes)

    # Grounding points: perfect grounding, grounding shunt on the neutral,
    # a transformer neutral impedance, or a voltage source on the bus (pins its neutral).
    grounded = Bool[n != 0 && haskey(e.ohm, n) for n in e.neutral]
    n_perfect = count(b -> e.neutral[b] in e.bus_grounded, nbuses)

    # Neutral continuity: branches that carry a neutral conductor on both
    # ends — lines and closed switches, plus the line-to-neutral
    # single_phase_autotransformer (see below). Most transformer windings are
    # galvanically isolated circuits, so the neutral does not continue through them.
    parent = collect(Int32, eachindex(t.bus.id))
    n_neutral_branches = 0
    _each_branch(e.x) do _, _, from, to, map_from, map_to
        uses_neutral(from, map_from) && uses_neutral(to, map_to) || return
        n_neutral_branches += 1
        _join!(parent, from, to)
    end
    # The single_phase_autotransformer shares one physical neutral bushing across
    # its two sides — the OPF bonds V_fr_n == V_to_n — so the neutral continues
    # through it, but only for a line-to-neutral SVR (both maps reference "n").
    # The open_delta_regulator is line-to-line: its neutral terminal is unused by
    # the device (no from↔to tie in the model), so it is NOT a neutral branch —
    # even though it IS galvanically continuous (see GALVANIC_CONTINUOUS_SUBTYPES).
    # All other subtypes have galvanically isolated windings.
    for i in eachindex(t.transformer.id)
        t.transformer.subtype[i] == "single_phase_autotransformer" || continue
        from, to = t.transformer.bus_from[i], t.transformer.bus_to[i]
        uses_neutral(from, _named_map!(e.x, :transformer, i, "terminal_map_from",
                                       t.transformer.terminal_map_from[i], from)) &&
            uses_neutral(to, _named_map!(e.x, :transformer, i, "terminal_map_to",
                                         t.transformer.terminal_map_to[i], to)) || continue
        n_neutral_branches += 1
        _join!(parent, from, to)
    end
    res["n_neutral_branches"] = n_neutral_branches
    res["n_grounding_points"] = count(grounded)
    res["all_perfectly_grounded"] = n_perfect >= length(nbuses)

    # Buses whose neutral terminal is actually used by a load or generator
    neutral_users = falses(length(t.bus.id))
    for (kind, table) in ((:load, t.load), (:generator, t.generator)), i in eachindex(table.id)
        bus = table.bus[i]
        uses_neutral(bus, _named_map!(e.x, kind, i, "terminal_map", table.terminal_map[i], bus)) &&
            (neutral_users[bus] = true)
    end

    if n_neutral_branches == 0
        # Missing branch incidence does not establish a ground constraint or
        # the provenance of a reduction.
        res["n_neutral_components"] = length(nbuses)
        res["n_floating"] = 0
        res["earth_return_only_sections"] = Dict{String,Any}[]
        res["convention"] = "no_neutral_branches"
        ungrounded_users = t.bus.id[neutral_users .& .!grounded]
        if !isempty(ungrounded_users)
            push!(findings, Finding(WARNING, "W.PROV.IMPLICIT_GROUNDING",
                :provenance, :network, nothing,
                "No branch carries a neutral conductor, but " *
                "$(length(ungrounded_users)) bus(es) have components " *
                "referencing terminal 'n' without an explicit grounding — " *
                "the grounding/reduction convention is indeterminate. " *
                "Declare the intended return and grounding connections.",
                Dict{String,Any}("buses" => ungrounded_users,
                    "status"=>"indeterminate","knowledge_ids"=>["PSK-000002"])))
        end
        return res
    end
    res["convention"] = "explicit"

    # Connected components of the neutral graph; each must reach a grounding
    group, n_groups = _number_groups(parent)
    components = filter!(c -> e.neutral[c[1]] != 0, _group_members(group, n_groups))
    sections = filter(c -> any(b -> grounded[b], c), components)
    floating = filter(c -> !any(b -> grounded[b], c), components)
    res["n_neutral_components"] = length(components)
    res["n_floating"]           = length(floating)
    res["floating_components"]  = [t.bus.id[c] for c in floating]

    for comp in floating
        used = any(b -> neutral_users[b], comp)
        buses = t.bus.id[comp]
        sev  = used ? ERROR : WARNING
        code = used ? "E.PROV.FLOATING_NEUTRAL" : "W.PROV.FLOATING_NEUTRAL"
        push!(findings, Finding(sev, code, :provenance, :bus, nothing,
            "Neutral section spanning $(length(comp)) bus(es) has no path to " *
            "ground$(used ? " and is used by loads/generators — the " *
            "zero-sequence path is undefined (ill-posed for 4-wire analysis)" :
            "") : $(join(buses, ", ")).",
            Dict{String,Any}("buses" => buses, "used" => used)))
    end

    res["earth_return_only_sections"] = _neutral_earth_return_only!(findings, e,
        sections, neutral_users; near_solid_ratio)

    if res["all_perfectly_grounded"] && n_neutral_branches > 0
        push!(findings, Finding(INFO, "I.PROV.KRON_REDUCIBLE", :provenance,
            :network, nothing,
            "Every bus neutral is perfectly grounded (rg = 0): Kron reduction " *
            "is exact, so the explicit neutral conductors are numerically " *
            "redundant — either reduce the model or revisit the perfect-" *
            "grounding assumption.",
            nothing))
    end

    res
end

# Relative slack that keeps rounding in a path sum from deciding a comparison
# that `_any_below_farthest` settles from bounds.
const _PATH_BOUND_SLACK = 1e-9

# Whether any tie `(bus, z)` has `z < ratio * d`, with `d` the distance from the
# bus to the farthest bus it reaches over the weighted edges `adj`. One search per
# tie costs ties × buses, so `d` is first bounded from two far-apart buses `u`
# and `v`: `d ≥ dist(bus, u)` and `d ≤ dist(bus, u) + farthest(u)`, likewise for
# `v`. Only a tie the bounds leave open gets a search of its own.
function _any_below_farthest(adj, ties, ratio)
    distances(b) = _path_distances(adj, b)
    pending = ties
    while !isempty(pending)
        near = distances(first(first(pending)))
        from_u = distances(argmax(near)); from_v = distances(argmax(from_u))
        far_u = maximum(values(from_u)); far_v = maximum(values(from_v))
        for (b, z) in pending
            haskey(near, b) || continue
            du = from_u[b]; dv = from_v[b]
            z < ratio * max(du, dv) * (1 - _PATH_BOUND_SLACK) && return true
            z < ratio * min(du + far_u, dv + far_v) * (1 + _PATH_BOUND_SLACK) || continue
            z < ratio * maximum(values(distances(b))) && return true
        end
        pending = [tie for tie in pending if !haskey(near, first(tie))]
    end
    false
end

function _path_distances(adj, src)
    dist = Dict(src => 0.0); heap = [(0.0, src)]
    while !isempty(heap)
        d, v = _reach_pop!(heap)
        d > dist[v] && continue
        for (w, z) in get(adj, v, ())
            nd = d + z
            nd < get(dist, w, Inf) && (dist[w] = nd; _reach_push!(heap, (nd, w)))
        end
    end
    dist
end

# A grounded neutral section that carries a neutral conductor (two or more
# buses) in which some galvanic zone has no zero-impedance tie from its neutral
# to its own supply reference: that zone's return current to its source can
# close only through earth electrodes. Ties, per zone of the section:
# - a perfectly grounded neutral terminal anywhere in the section (or one
#   pinned to 0 V by a source or an explicitly solid transformer neutral), the
#   neutral of a voltage source's bus (the engine pins it to zero volts), or an
#   earth tie that acts as a perfect ground: its impedance is below
#   `near_solid_ratio` (`provenance.earthing.near_solid_conductor_ratio`, the
#   ratio of W.PROV.EARTH_NEAR_SOLID) of the neutral conductor path from it to
#   the farthest bus of the section. Such a tie, for example the tiny reactor
#   OpenDSS decks use for a solid ground, ties the neutral to ground, the
#   reference of every voltage source. When a conductor of the section has no
#   usable impedance the path is unknown and the tie counts as an electrode;
# - a voltage source in the zone that maps the neutral of a section bus;
# - the neutral terminal, on a section bus, of a winding that may feed the zone
#   (`_winding_supply_sides`; load-side windings do not count).
# A winding ties only its own zone: a neutral-only bond that joins a feeder
# neutral to a service secondary's center tap does not tie the feeder to its
# source. Zones with no identified supply are not judged, and neither is a
# section whose neutral touches a terminal the scalar earthing observation does
# not assess (`_unassessed_nodes!`: a multi-terminal shunt such as a
# grounding bank, or an authored internal winding neutral impedance), which may
# carry a conductive return path. A section with no earth at all is a floating
# neutral, reported by E/W.PROV.FLOATING_NEUTRAL.
# Returns the flagged sections.
function _neutral_earth_return_only!(findings, e::_Earthing, sections, neutral_users;
                                     near_solid_ratio=0.05)
    out = Dict{String,Any}[]
    isempty(sections) && return out
    t = e.tp.t
    zone_of, n_zones = _zone_numbers(e.tp)
    zone(b) = 0 < b <= length(zone_of) ? Int(zone_of[b]) : 0
    anchor = zeros(Int, n_zones)                    # the first bus of each zone
    for (b, k) in enumerate(zone_of); anchor[k] == 0 && (anchor[k] = b); end
    infeed, _ = _winding_supply_sides(e, n_zones, zone)
    # Neutral conductor graph with |z| weights, for the near-solid test.
    adj = [Tuple{Int32,Float64}[] for _ in t.bus.id]
    unknown = falses(length(t.bus.id))
    bus_of(n) = n <= length(t.node.bus) ? t.node.bus[n] : _bus_number(e.x, first(_node_name(e.x, n)))
    for edge in e.conductors
        a, b = bus_of(edge.a), bus_of(edge.b)
        _neutral(e, a) == edge.a && _neutral(e, b) == edge.b || continue
        edge.known || (unknown[a] = unknown[b] = true; continue)
        push!(adj[a], (b, abs(edge.z))); push!(adj[b], (a, abs(edge.z)))
    end
    # Per zone: is a voltage source there, and which buses carry a neutral tie
    # to the zone's own supply (source-mapped neutral or feeding winding).
    solid = Bool[n != 0 && iszero(get(e.ohm, n, Inf)) for n in e.neutral]
    has_source = falses(n_zones)
    own_tie = [Set{Int32}() for _ in 1:n_zones]
    function tie_neutral!(k, b, map)
        n = _neutral(e, b)
        n != 0 && _index_strings(map) && last(_node_name(e.x, n)) in map && push!(own_tie[k], b)
    end
    for (_, bus, vs) in _source_records(e)
        b = _bus_number(e.x, bus); k = zone(b)
        k > 0 || continue
        has_source[k] = true
        _neutral(e, b) == 0 || (solid[b] = true)
        tie_neutral!(k, b, get(vs, "terminal_map", String[]))
    end
    for (k, ends) in enumerate(infeed), (b, map) in ends
        tie_neutral!(k, b, map)
    end
    for comp in sections
        length(comp) >= 2 || continue
        any(b -> solid[b], comp) && continue
        any(b -> e.neutral[b] in e.unassessed, comp) && continue
        electrodes = [(b, e.ohm[e.neutral[b]]) for b in comp if haskey(e.ohm, e.neutral[b])]
        ties = filter(p -> isfinite(last(p)), electrodes)
        # No conductor path is known when one of the section has no usable impedance.
        any(b -> unknown[b], comp) || !_any_below_farthest(adj, ties, near_solid_ratio) || continue
        members = sort!(unique(zone_of[comp]))
        untied = [k for k in members if (has_source[k] || !isempty(infeed[k])) &&
                  !any(in(own_tie[k]), comp)]
        (isempty(untied) || isempty(electrodes)) && continue
        buses = t.bus.id[comp]
        rec = Dict{String,Any}("buses" => buses, "n_buses" => length(comp),
            "zone_anchors" => t.bus.id[anchor[members]],
            "untied_zone_anchors" => t.bus.id[anchor[untied]],
            "used" => any(b -> neutral_users[b], comp),
            "n_electrodes" => length(electrodes),
            "min_electrode_ohm" => minimum(last, electrodes),
            "electrodes" => [Dict{String,Any}("bus" => t.bus.id[b],
                "terminal" => last(_node_name(e.x, e.neutral[b])), "impedance_ohm" => z)
                for (b, z) in electrodes],
            "status" => "assessed", "knowledge_ids" => ["PSK-000002"])
        push!(out, rec)
        shown = join(first(rec["untied_zone_anchors"], 5), ", ") *
                (length(untied) > 5 ? ", …" : "")
        push!(findings, Finding(WARNING, "W.PROV.NEUTRAL_EARTH_RETURN_ONLY", :provenance,
            :bus, first(buses),
            "Neutral section spanning $(length(comp)) bus(es) has no zero-impedance tie to " *
            "the supply reference of $(length(untied)) galvanic zone(s) ($shown): no perfectly " *
            "grounded neutral terminal, no source that maps the neutral and no supplying " *
            "transformer neutral. Return current there can reach the source only through " *
            "$(length(electrodes)) earth electrode(s) (lowest " *
            "$(round(minimum(last, electrodes); sigdigits=3)) Ω). Bond the neutral to the " *
            "source star point if that is the intended system.",
            rec))
    end
    out
end

"""
    _check_ungrounded_wye_neutrals(earthing, findings)

Info-level note for three-phase wye windings whose neutral (star point) is
brought out at a bus that has neither a perfect ground nor a grounding impedance
on it, and no voltage source, which holds the neutral of its bus. A wye star
point is the natural earthing point of the winding; if its bus carries no local ground, the zero-sequence potential is set only by whatever the
neutral conductor reaches elsewhere (if anything) — easy to overlook and often an
omission. Single-phase transformers (connected phase-to-neutral or phase-to-phase)
are exempt: their neutral is a winding terminal, not a three-phase star point, so
the winding must have ≥3 phase conductors to qualify.
"""
function _check_ungrounded_wye_neutrals(e::_Earthing, findings::Vector{Finding})
    neutral_labels = e.tp.roles === nothing ? nothing : e.tp.roles.neutral
    for record in e.transformers, end_ in _connection_endpoints(record)
        (; id, subtype) = record
        # The windings of an n_winding unit are not read here.
        end_.winding === nothing && end_.bus isa AbstractString && _index_strings(end_.map) || continue
        b = end_.bus
        side = end_.side == "from" ? "primary" : "secondary"
        # Three-phase wye winding with the star point brought out: the
        # neutral is accessible and there are ≥3 phase conductors.
        star = _case_neutral_terminal(neutral_labels, end_.map)
        (star !== nothing && count(!=(star), end_.map) >= 3) || continue
        haskey(e.ohm, _node_number(e.x, b, star)) && continue
        push!(findings, Finding(INFO, "I.PROV.WYE_NEUTRAL_UNGROUNDED",
            :provenance, :transformer, id,
            "Transformer '$id' ($subtype) brings out a three-phase wye " *
            "neutral on its $side side at bus '$b', but that bus has no " *
            "local grounding (no perfect ground and no grounding " *
            "impedance). The star point's zero-sequence potential is set " *
            "only by what the neutral conductor reaches elsewhere — add a " *
            "grounding shunt or perfect ground at '$b' if a local earth " *
            "was intended.",
            Dict{String,Any}("bus" => b, "subtype" => subtype, "side" => side)))
    end
end

# Neutral-role labels of the case: the declared `terminal_conventions` when
# present, otherwise the naming convention. `nothing` when roles cannot be
# resolved (malformed declarations); callers then fall back to the convention.
_case_neutral_labels(net) = (r = _index_roles(net); r === nothing ? nothing : r.neutral)

# Position of the neutral in `tm` under the case's roles (see above).
_case_neutral_pos(labels, tm) = labels === nothing ? _neutral_pos(tm) : _neutral_pos(tm, labels)
_case_neutral_terminal(labels, tm) =
    labels === nothing ? _neutral_terminal(tm) : _neutral_terminal(tm, labels)

# Per-bus neutral terminal name (or nothing). The bus's explicit
# `neutral_terminal` wins; otherwise the case's neutral-role `labels` decide, so
# a hand-built case that declares `terminal_conventions.neutral = ["4"]` is read
# the same way as one that went through `parse_bmopf`. Without labels the
# naming convention applies.
function _bus_neutral_map(buses, labels=nothing)::Dict{String,Union{String,Nothing}}
    out = Dict{String,Union{String,Nothing}}()
    for (id, b) in buses
        nt = b isa AbstractDict ? get(b, "neutral_terminal", nothing) : nothing
        out[id] = nt isa String ? nt :
            b isa AbstractDict ? _bus_neutral_label(t -> labels === nothing ? _is_convention_neutral(t) : t in labels,
                                                    b, get(b, "terminal_names", String[])) : nothing
    end
    out
end

# ---------------------------------------------------------------------------
# Galvanic islands (shared with integrity checks)
# ---------------------------------------------------------------------------

"""
Conductor-continuity islands: `_galvanic_zones(net; include_neutral_only=true)`
as sorted bus-id vectors, ordered by smallest bus. Every line and closed switch
joins its buses, neutral-only bonds included, as do the galvanically-continuous
transformer subtypes (`GALVANIC_CONTINUOUS_SUBTYPES`); isolating transformer
windings are galvanic separations.

Callers that need conductive continuity use this form: integrity's island
count, earth-point grouping, service phase edits, and the shared neutral
systems of the earthing table. Report rows grouped by galvanic zone use
`_galvanic_zones(net)` (phase continuity), so a neutral-only bond does not
merge two zones in one table and split them in another.
"""
_galvanic_islands(net::Dict{String,Any})::Vector{Vector{String}} =
    sort!([sort!(collect(z)) for z in _galvanic_zones(net; include_neutral_only=true)]; by=first)

# ---------------------------------------------------------------------------
# Earthing system classification per galvanic island
# ---------------------------------------------------------------------------

# Winding neutral terminals earthed through a transformer's own internal
# neutral impedance (`r/x_neutral_from`/`to`, OpenDSS rneut/xneut). The network
# builders stamp y_n = 1/(R_n + jX_n) from that terminal to earth, so it is a
# finite voltage reference for its galvanic island exactly like a one-terminal
# grounding shunt. An explicit zero impedance is a solid ground, recorded as
# z = 0 (the builders treat that terminal as perfectly grounded). A side
# without a neutral terminal has no such branch (the builders ignore the
# fields there). Subtypes whose builders do not stamp the
# branch at all are excluded: n_winding grounding is an explicit network shunt
# by contract, and regulators and autotransformers do not read the fields.
const _NEUTRAL_IMPEDANCE_SUBTYPES = ("single_phase", "center_tap", "wye_delta", "delta_wye")

function _transformer_neutral_earthing(net)
    out = Dict{Tuple{String,String},Float64}()
    for tie in _transformer_neutral_ties(net)
        key = (tie.bus, tie.terminal)
        out[key] = min(get(out, key, Inf), tie.solid ? 0.0 : abs(tie.z))
    end
    out
end

# One record per stamped transformer neutral branch: the bus and terminal it
# earths, its complex impedance (`solid` when both fields are an explicit
# zero), and the transformer and side that carry it.
function _transformer_neutral_ties(net)
    out = NamedTuple{(:bus, :terminal, :z, :solid, :id, :subtype, :side),
                     Tuple{String,String,ComplexF64,Bool,String,String,String}}[]
    roles = _index_roles(net)
    for record in _transformer_records(net)
        # Only these builders stamp the branch; regulators, autotransformers
        # and n_winding units do not read the fields.
        record.subtype in _NEUTRAL_IMPEDANCE_SUBTYPES || continue
        c = record.component
        c isa AbstractDict || continue
        for side in ("from", "to")
            r = get(c, "r_neutral_$side", 0.0); x = get(c, "x_neutral_$side", 0.0)
            r isa Real && x isa Real || continue
            # Absent: no branch. Explicit zero: a solid ground (z = 0).
            g = _xfmr_neutral_grounding(c, side)
            g === nothing && continue
            z = g === :solid ? complex(0.0) : complex(Float64(r), Float64(x))
            isfinite(abs(z)) || continue
            b = get(c, "bus_$side", nothing); tm = get(c, "terminal_map_$side", nothing)
            b isa AbstractString && _index_strings(tm) || continue
            pos = if record.subtype == "center_tap"
                length(tm) >= 2 ? 2 : nothing
            elseif record.subtype == "single_phase"
                # The model grounds the coil's return end: the second terminal
                # of a two-terminal map, so a reversed ["n","a"] earths `a`.
                roles === nothing ? _xfmr_return_pos(tm) : _xfmr_return_pos(tm, roles.neutral)
            elseif roles === nothing
                _neutral_pos(tm)
            else
                _neutral_pos(tm, roles.neutral)
            end
            pos === nothing && continue
            push!(out, (bus=String(b), terminal=string(tm[pos]), z=z, solid=g === :solid,
                        id=String(record.id), subtype=String(record.subtype), side=side))
        end
    end
    out
end

# `sizes` holds the conductor counts of the branches; `all_carried()` says whether a
# neutral conductor reaches every bus.
function _wire_text(sizes,malformed,all_carried)
    malformed && return "indeterminate branch conductors"
    isempty(sizes) && return "no branch conductors represented"
    length(sizes)==1 || return "mixed ($(join(sort!(collect(sizes)),"/")) conductors)"
    n=only(sizes)
    n==4 && !all_carried() && return "4 conductors; neutral unassessed"
    "$n-wire"
end

# Neutral systems shared across galvanic zones. Conductor continuity (every
# line and closed switch, return-only lines included) groups the phase zones; a
# group of two or more zones is one shared neutral system, labeled N1, N2, ...
# in order of its smallest bus. Returns, per zone, the system id or `nothing`,
# and one record per system. Rows carry only the id, so the report grows
# linearly with the number of zones. `anchor` names the first bus of each zone.
function _shared_neutral_systems(tp::_Topology,zone_of,anchor)
    ids=Union{Nothing,String}[nothing for _ in anchor]
    systems=Dict{String,Any}[]
    for isl in _group_members(_zone_numbers(tp;include_neutral_only=true)...)
        members=sort!(unique(zone_of[isl]))
        length(members)>1 || continue
        id="N$(length(systems)+1)"
        push!(systems,Dict{String,Any}("id"=>id,"n_zones"=>length(members),
            "zone_anchors"=>anchor[members],"n_buses"=>length(isl)))
        for m in members; ids[m]=id; end
    end
    ids,systems
end

# Transformer windings by galvanic zone, split into possible infeeds and
# load-side windings. A winding is an infeed of its zone only when the unit's
# other side is nearer a voltage source (in transformers crossed). A winding
# whose other side is farther from the source is load-side: the earth on its
# neutral is a downstream earth, not the zone's star point. Equal or unknown
# distances leave the direction unresolved, and such a winding is kept as a
# possible infeed. `zone(b)` is the zone of bus number `b`, 0 without one.
# Returns two vectors indexed by zone, each holding (bus number, terminal map)
# pairs with the map as the record has it.
function _winding_supply_sides(e::_Earthing,n_zones,zone)
    unit_endpoints=Vector{Vector{Tuple{Int,Int32,Any}}}()
    for record in e.transformers
        record.subtype in GALVANIC_CONTINUOUS_SUBTYPES && continue
        eps=Tuple{Int,Int32,Any}[]
        for s in _connection_endpoints(record)
            b=s.bus isa AbstractString ? _bus_number(e.x,s.bus) : Int32(0)
            k=zone(b); k>0 && push!(eps,(k,b,s.map))
        end
        isempty(eps) || push!(unit_endpoints,eps)
    end
    source_zones=[zone(_bus_number(e.x,bus)) for (_,bus,_) in _source_records(e)]
    dist=_zone_source_distance(source_zones,n_zones,
        [zs for zs in (unique(first.(eps)) for eps in unit_endpoints) if length(zs)>1])
    infeed=[Tuple{Int32,Any}[] for _ in 1:n_zones]
    load_side=[Tuple{Int32,Any}[] for _ in 1:n_zones]
    for eps in unit_endpoints, (k,b,map) in eps
        others=[dist[j] for (j,_,_) in eps if j!=k]
        down=dist[k]>=0 && !isempty(others) && all(d -> d>dist[k],others)
        push!(down ? load_side[k] : infeed[k],(b,map))
    end
    infeed,load_side
end

# The conductor counts of the branches inside each zone, and the zones with a branch
# whose maps cannot be read as conductors.
function _zone_wires(e::_Earthing,n_zones,zone)
    sizes=[Int[] for _ in 1:n_zones]
    malformed=falses(n_zones)
    _each_branch(e.x) do _,_,from,to,map_from,map_to
        k=zone(from)
        k>0 && zone(to)==k || return
        if map_from===nothing || map_to===nothing || isempty(map_from) || length(map_from)!=length(map_to)
            malformed[k]=true
        elseif !(length(map_from) in sizes[k])
            push!(sizes[k],length(map_from))
        end
    end
    # A line or switch that is not an object could be in any zone.
    if e.tp.case!==nothing && any(kind -> any(c -> !(c isa AbstractDict),values(get(e.tp.case,kind,Dict()))),("line","switch"))
        malformed.=true
    end
    sizes,malformed
end

"""Describe represented earthing per galvanic zone; protective-system identity is indeterminate."""
function _earthing_zones(e::_Earthing,vl::Dict{String,Any};
                         neutral_systems::Union{Nothing,Vector}=nothing)::Vector{Dict{String,Any}}
    (;tp,x,neutral,ohm)=e
    t=tp.t; roles=tp.roles; names=t.bus.id
    zones=Dict{String,Any}[]
    isempty(names) && return zones
    vmap=get(vl,"bus_voltage_map",Dict())
    neutral_labels=roles===nothing ? Set{String}() : roles.neutral
    neutral_label(b)=last(_node_name(x,neutral[b]))
    # Impedance to earth of a bus neutral, `nothing` without a tie. The perfectly
    # grounded node-0 return is the reference, not an earth of the conductor.
    neutral_ohm(b)=neutral[b]==0 ? nothing : get(ohm,neutral[b],nothing)
    is_reference(b)=neutral[b] in e.bus_grounded && neutral_label(b)==_GROUNDED_REFERENCE_LABEL
    neutral_earth(b)=neutral_ohm(b)===nothing || is_reference(b) ? nothing : ohm[neutral[b]]
    carried=falses(length(names))
    for b in _neutral_branch_ends(x,roles); b<=length(carried) && (carried[b]=true); end
    # Rows are galvanic zones by phase-conductor continuity, the partition the
    # topology section and the solution profile use. A neutral-only line (a
    # primary-to-secondary neutral bond) does not merge zones; it ties their
    # neutrals into one shared neutral system, reported per row.
    # Sources, transformer endpoints, branches and unassessed terminals are
    # sorted into the zones once, instead of rescanning the case for every zone.
    zone_of,n_zones=_zone_numbers(tp)
    islands=_group_members(zone_of,n_zones)
    zone(b)=0<b<=length(zone_of) ? Int(zone_of[b]) : 0
    neutral_system,systems=_shared_neutral_systems(tp,zone_of,[names[isl[1]] for isl in islands])
    neutral_systems===nothing || append!(neutral_systems,systems)
    sources_in=[Tuple{Int32,Any}[] for _ in islands]
    for (_,bus,vs) in _source_records(e)
        b=_bus_number(x,bus); k=zone(b); k>0 && push!(sources_in[k],(b,vs))
    end
    endpoints_in,load_side_in=_winding_supply_sides(e,n_zones,zone)
    is_swer=Bool[z.topology==:swer for z in _zone_records(tp)]
    wire_sizes,malformed=_zone_wires(e,n_zones,zone)
    unassessed_in=[Tuple{String,String}[] for _ in islands]
    for (bus,terminal) in sort!([_node_name(x,n) for n in e.unassessed])
        k=zone(_bus_number(x,bus)); k>0 && push!(unassessed_in[k],(bus,terminal))
    end
    for (k,isl) in enumerate(islands)
        known=filter(isfinite,[Float64(get(vmap,names[b],NaN)) for b in isl])
        vnom=isempty(known) ? NaN : maximum(known)
        stars=Int32[]; infeed_buses=Set{Int32}()
        # A voltage source connects to ground (spec: voltage sources always
        # reference ground). One whose map holds no neutral or earth terminal
        # pins each terminal-to-ground voltage: an ideal source referenced to
        # ground by construction, whatever the bus neutral does. A terminal in
        # none of the declared role lists does not change that; it is reported
        # by W.CONV.TERMINAL_UNCLASSIFIED and recorded on the star point.
        ground_referenced_sources=Int32[]; unclassified_source_terminals=Dict{Int32,Vector{String}}()
        earth_labels=roles===nothing ? Set{String}() : roles.earth
        for (b,vs) in sources_in[k]
            push!(infeed_buses,b)
            tm=get(vs,"terminal_map",String[])
            _index_strings(tm) || continue
            for label in tm
                label in neutral_labels && push!(stars,_node_number!(x,names[b],String(label)))
            end
            if !isempty(tm) && roles!==nothing &&
                    !any(label -> label in neutral_labels || label in earth_labels,tm)
                push!(ground_referenced_sources,b)
                odd=[string(label) for label in tm if !(label in roles.phase)]
                isempty(odd) || append!(get!(unclassified_source_terminals,b,String[]),odd)
            end
        end
        for (b,map) in endpoints_in[k]
            _index_strings(map) || continue
            for label in map
                label in neutral_labels || continue
                push!(stars,_node_number!(x,names[b],String(label))); push!(infeed_buses,b)
            end
        end
        unique!(stars)
        star_R=isempty(stars) ? Inf : minimum(get(ohm,s,Inf) for s in stars)
        isempty(ground_referenced_sources) || (star_R=0.0)
        uncertain=any(in(e.unassessed),stars) && !iszero(star_R)
        kind=iszero(star_R) ? "perfect" : isempty(stars) ? "indeterminate" :
             uncertain ? "indeterminate" :
             isfinite(star_R) ? "impedance" : "none"
        n_down=count(b -> neutral_earth(b)!==nothing && !(b in infeed_buses),isl)
        nc=count(b -> carried[b],isl)
        # A SWER zone (I.PROV.SWER_ZONE) has no metallic neutral: its return
        # current closes through every electrode on the earth-return terminal,
        # the infeed earth and the load-side transformer earths alike.
        # Perfect grounds count as electrodes on both sides of the infeed.
        n_return=is_swer[k] ? count(s -> isfinite(get(ohm,s,Inf)),stars) +
            count(b -> neutral_ohm(b)!==nothing && !(b in infeed_buses),isl) : 0
        tag=kind=="indeterminate" ? (isempty(stars) && isempty(ground_referenced_sources) ?
                "earthing indeterminate (no infeed star point identified)" :
                "earthing indeterminate (infeed grounding unassessed)") :
            is_swer[k] ? "earth return (SWER) through $n_return electrode(s); protective-earthing system indeterminate" :
            n_down>0 ? "multi-earthed neutral; protective-earthing system indeterminate" :
            kind=="perfect" ? "grounded infeed reference; protective-earthing system indeterminate" :
            kind=="impedance" ? "impedance-earthed infeed; protective-earthing system indeterminate" :
            "no local infeed earth represented; protective-earthing system indeterminate"
        star_point(s)=((bus,terminal)=_node_name(x,s);
            Dict{String,Any}("bus"=>bus,"terminal"=>terminal,"impedance_ohm"=>get(ohm,s,Inf)))
        push!(zones,Dict{String,Any}("buses"=>names[isl],"n_buses"=>length(isl),
            "nominal_v"=>vnom,"wires"=>_wire_text(wire_sizes[k],malformed[k],() -> nc==length(isl)),
            "star_earthing"=>kind,
            "star_R_ohm"=>star_R,"n_downstream_earths"=>n_down,"tag"=>tag,
            "status"=>uncertain || roles===nothing ? "indeterminate" : "assessed","protective_system_status"=>"indeterminate",
            "unassessed_earthing_terminals"=>[Dict("bus"=>bus,"terminal"=>terminal)
                for (bus,terminal) in unassessed_in[k]],
            "knowledge_ids"=>["PSK-000002"],
            "n_buses_with_neutral_conductor"=>nc,
            "n_buses_with_neutral_terminal"=>count(b -> neutral[b]!=0,isl),
            "earth_return"=>is_swer[k],
            "n_return_electrodes"=>is_swer[k] ? n_return : nothing,
            "load_side_windings"=>[Dict{String,Any}("bus"=>names[b],"terminal_map"=>m) for (b,m) in load_side_in[k]],
            "neutral_system"=>neutral_system[k],
            "star_points"=>vcat([star_point(s) for s in stars],
                [Dict{String,Any}("bus"=>names[b],"terminal"=>nothing,"impedance_ohm"=>0.0,
                    "basis"=>"voltage_source_pins_phase_to_reference",
                    "unclassified_terminals"=>sort!(unique(get(unclassified_source_terminals,b,String[]))))
                 for b in sort!(unique(ground_referenced_sources))]),
            "neutral_earths"=>[Dict{String,Any}("bus"=>names[b],"terminal"=>neutral_label(b),
                "impedance_ohm"=>neutral_earth(b)) for b in isl if neutral_earth(b)!==nothing]))
    end
    sort!(zones,by=z->-(isnan(z["nominal_v"]) ? -Inf : z["nominal_v"]))
    zones
end
