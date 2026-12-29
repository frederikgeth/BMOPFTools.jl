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
# `units` lists, per isolating unit, the zones its windings land in.
function _zone_source_distance(net, zone_of, nz, units)
    dist = fill(-1, nz)
    queue = Int[]
    for (_, vs) in get(net, "voltage_source", Dict())
        vs isa AbstractDict || continue
        k = get(zone_of, string(get(vs, "bus", "")), 0)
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

    dist = _zone_source_distance(net, zone_of, nz, [first.(w) for w in units])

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

function _wires_by_level(net::Dict{String,Any},
                          findings::Vector{Finding},
                          vl::Dict{String,Any})::Dict{String,Any}
    buses = get(net, "bus", Dict())
    out = Dict{String,Any}()
    isempty(buses) && return out

    levels = get(vl, "levels", Dict())

    neutral_of = _bus_neutral_map(buses, _case_neutral_labels(net))
    carried = _neutral_branch_buses(net)
    supply = _section_supply(net)

    for (label, info) in levels
        ids = get(info, "buses", String[])
        isempty(ids) && continue
        n_with_n = count(in(carried), ids)
        # Buses whose terminals include a neutral (bus `neutral_terminal` or a
        # case neutral label), whether or not a branch carries it.
        n_with_terminal = count(b -> get(neutral_of, b, nothing) !== nothing, ids)
        nominal_v = Float64(get(info, "nominal_v", 0.0))
        is_lv = _voltage_band(nominal_v) == "LV"

        # Single-terminal loads without a neutral: implicit ground return
        level_set = Set(ids)
        implicit_loads = String[]
        for (lid, l) in get(net, "load", Dict())
            b = get(l, "bus", "")
            b in level_set || continue
            tm = get(l, "terminal_map", String[])
            nn = get(neutral_of, b, nothing)
            (nn !== nothing && nn in tm) && continue
            length(tm) == 1 && push!(implicit_loads, lid)
        end

        wires = _branch_wire_description(net,ids;carried)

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
        branched(set) = length(set) > 1 &&
            _branch_wire_description(net, set; carried) != "no branch conductors represented"
        # A section whose supply is established as not delta-fed supports the
        # usual reading. One whose supply is not established supports only a
        # conditional one: the missing neutral may be eliminated or absent by
        # construction, and the data do not say which.
        supply_status = branched(not_delta) ? "not_delta_fed" :
            branched(unresolved) ? "unresolved" : nothing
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

function _grounding_analysis(net::Dict{String,Any},
                              findings::Vector{Finding};
                              near_solid_ratio::Float64=0.05)::Dict{String,Any}
    buses = get(net, "bus", Dict())
    neutral_of = _bus_neutral_map(buses, _case_neutral_labels(net))
    nbuses = sort([id for (id, nn) in neutral_of if nn !== nothing])
    res = Dict{String,Any}("n_buses_with_neutral" => length(nbuses))
    if isempty(nbuses)
        res["n_grounding_points"]  = 0
        res["n_neutral_components"] = 0
        res["n_floating"]          = 0
        res["earth_return_only_sections"] = Dict{String,Any}[]
        return res
    end
    nbus_set = Set(nbuses)

    # Does this terminal list reference the bus's neutral?
    uses_neutral(bus, tm) = begin
        nn = get(neutral_of, bus, nothing)
        nn !== nothing && nn in tm
    end

    # Grounding points: perfect grounding, grounding shunt on the neutral,
    # or a voltage source that references the neutral (pins its potential).
    grounded = Set{String}()
    n_perfect = 0
    for (id, b) in buses
        if uses_neutral(id, get(b, "perfectly_grounded_terminals", String[]))
            push!(grounded, id)
            n_perfect += 1
        end
    end
    earthing_paths = _terminal_earthing(net)
    for (b,n) in neutral_of
        n !== nothing && haskey(earthing_paths,(b,n)) && push!(grounded,b)
    end
    intersect!(grounded, nbus_set)

    # Neutral continuity graph: branches that carry a neutral conductor on both
    # ends — lines and closed switches, plus the line-to-neutral
    # single_phase_autotransformer (see below). Most transformer windings are
    # galvanically isolated circuits, so the neutral does not continue through them.
    adj = Dict{String,Vector{String}}()
    n_neutral_branches = 0
    for comp_type in ("line", "switch")
        for (_, c) in get(net, comp_type, Dict())
            comp_type == "switch" && get(c, "open_switch", false) && continue
            f = get(c, "bus_from", nothing); t = get(c, "bus_to", nothing)
            (f isa AbstractString && t isa AbstractString) || continue
            (uses_neutral(f, get(c, "terminal_map_from", String[])) &&
             uses_neutral(t, get(c, "terminal_map_to",   String[]))) || continue
            n_neutral_branches += 1
            push!(get!(adj, f, String[]), t)
            push!(get!(adj, t, String[]), f)
        end
    end
    # The single_phase_autotransformer shares one physical neutral bushing across
    # its two sides — the OPF bonds V_fr_n == V_to_n — so the neutral continues
    # through it, but only for a line-to-neutral SVR (both maps reference "n").
    # The open_delta_regulator is line-to-line: its neutral terminal is unused by
    # the device (no from↔to tie in the model), so it is NOT a neutral branch —
    # even though it IS galvanically continuous (see GALVANIC_CONTINUOUS_SUBTYPES).
    # All other subtypes have galvanically isolated windings.
    for (_, c) in get(get(net, "transformer", Dict()),
                      "single_phase_autotransformer", Dict())
        c isa Dict || continue
        f = get(c, "bus_from", nothing); t = get(c, "bus_to", nothing)
        (f isa AbstractString && t isa AbstractString) || continue
        (uses_neutral(f, get(c, "terminal_map_from", String[])) &&
         uses_neutral(t, get(c, "terminal_map_to",   String[]))) || continue
        n_neutral_branches += 1
        push!(get!(adj, f, String[]), t)
        push!(get!(adj, t, String[]), f)
    end
    res["n_neutral_branches"] = n_neutral_branches
    res["n_grounding_points"] = length(grounded)
    res["all_perfectly_grounded"] = n_perfect >= length(nbuses)

    # Buses whose neutral terminal is actually used by a shunt component
    neutral_users = Set{String}()
    for comp_type in ("load", "generator")
        for (_, c) in get(net, comp_type, Dict())
            b = get(c, "bus", nothing)
            b isa AbstractString || continue
            uses_neutral(b, get(c, "terminal_map", String[])) && push!(neutral_users, b)
        end
    end

    if n_neutral_branches == 0
        # Missing branch incidence does not establish a ground constraint or
        # the provenance of a reduction.
        res["n_neutral_components"] = length(nbuses)
        res["n_floating"] = 0
        res["earth_return_only_sections"] = Dict{String,Any}[]
        res["convention"] = "no_neutral_branches"
        ungrounded_users = sort(collect(setdiff(neutral_users, grounded)))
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
    visited = Set{String}()
    n_components = 0
    floating = Vector{Vector{String}}()
    sections = Vector{Vector{String}}()
    for start in sort(nbuses)
        start in visited && continue
        n_components += 1
        comp = String[]
        queue = String[start]
        push!(visited, start)
        while !isempty(queue)
            b = popfirst!(queue)
            push!(comp, b)
            for nb in get(adj, b, String[])
                (nb in visited || !(nb in nbus_set)) && continue
                push!(visited, nb)
                push!(queue, nb)
            end
        end
        any(b -> b in grounded, comp) ? push!(sections, sort(comp)) : push!(floating, sort(comp))
    end
    res["n_neutral_components"] = n_components
    res["n_floating"]           = length(floating)
    res["floating_components"]  = floating

    for comp in floating
        used = any(b -> b in neutral_users, comp)
        sev  = used ? ERROR : WARNING
        code = used ? "E.PROV.FLOATING_NEUTRAL" : "W.PROV.FLOATING_NEUTRAL"
        push!(findings, Finding(sev, code, :provenance, :bus, nothing,
            "Neutral section spanning $(length(comp)) bus(es) has no path to " *
            "ground$(used ? " and is used by loads/generators — the " *
            "zero-sequence path is undefined (ill-posed for 4-wire analysis)" :
            "") : $(join(comp, ", ")).",
            Dict{String,Any}("buses" => comp, "used" => used)))
    end

    res["earth_return_only_sections"] = _neutral_earth_return_only!(findings, net,
        neutral_of, sections, neutral_users, earthing_paths; near_solid_ratio)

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
    dist = Dict{String,Float64}(src => 0.0); heap = [(0.0, src)]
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
# not assess (`_unassessed_earthing_terminals`: a multi-terminal shunt such as a
# grounding bank, or an authored internal winding neutral impedance), which may
# carry a conductive return path. A section with no earth at all is a floating
# neutral, reported by E/W.PROV.FLOATING_NEUTRAL.
# Returns the flagged sections.
function _neutral_earth_return_only!(findings, net, neutral_of, sections,
                                     neutral_users, earthing_paths; near_solid_ratio=0.05)
    out = Dict{String,Any}[]
    isempty(sections) && return out
    zones = sort!([sort!(collect(z)) for z in _galvanic_zones(net)], by=first)
    zone_of = Dict{String,Int}(b => k for (k, z) in enumerate(zones) for b in z)
    infeed, _ = _winding_supply_sides(net, zones, zone_of)
    neutral_at(b) = get(neutral_of, b, nothing)
    unassessed = _unassessed_earthing_terminals(net)
    solid = Set(b for (b, n) in neutral_of
                if n !== nothing && iszero(get(earthing_paths, (b, n), Inf)))
    for (_, vs) in get(net, "voltage_source", Dict())
        vs isa AbstractDict || continue
        b = get(vs, "bus", nothing)
        b isa AbstractString && neutral_at(b) !== nothing && push!(solid, b)
    end
    # Neutral conductor graph with |z| weights, for the near-solid test.
    nadj = Dict{String,Vector{Tuple{String,Float64}}}(); unknown_at = Set{String}()
    for e in _conductor_edges(net)
        (a, ta), (c, tc) = e.a, e.b
        (neutral_at(a) == ta && neutral_at(c) == tc) || continue
        e.known || (push!(unknown_at, a); push!(unknown_at, c); continue)
        push!(get!(nadj, a, Tuple{String,Float64}[]), (c, abs(e.z)))
        push!(get!(nadj, c, Tuple{String,Float64}[]), (a, abs(e.z)))
    end
    # Per zone: is a voltage source there, and which buses carry a neutral tie
    # to the zone's own supply (source-mapped neutral or feeding winding).
    has_source = falses(length(zones))
    own_tie = [Set{String}() for _ in zones]
    for (_, vs) in get(net, "voltage_source", Dict())
        vs isa AbstractDict || continue
        b = get(vs, "bus", nothing); k = b isa AbstractString ? get(zone_of, b, 0) : 0
        k > 0 || continue
        has_source[k] = true
        n = neutral_at(b)
        n !== nothing && n in get(vs, "terminal_map", String[]) && push!(own_tie[k], b)
    end
    for (k, eps) in enumerate(infeed), (b, map) in eps
        n = neutral_at(b)
        n !== nothing && _index_strings(map) && n in map && push!(own_tie[k], b)
    end
    for comp in sections
        length(comp) >= 2 || continue
        any(in(solid), comp) && continue
        any(b -> (b, something(neutral_at(b), "")) in unassessed, comp) && continue
        ties = [(b, z) for b in comp
                for z in (get(earthing_paths, (b, something(neutral_at(b), "")), Inf),) if isfinite(z)]
        # No conductor path is known when one of the section has no usable impedance.
        any(in(unknown_at), comp) || !_any_below_farthest(nadj, ties, near_solid_ratio) || continue
        members = sort!(unique([zone_of[b] for b in comp if haskey(zone_of, b)]))
        untied = [k for k in members if (has_source[k] || !isempty(infeed[k])) &&
                  !any(in(own_tie[k]), comp)]
        isempty(untied) && continue
        electrodes = [(b, earthing_paths[(b, neutral_at(b))]) for b in comp
                      if haskey(earthing_paths, (b, neutral_at(b)))]
        isempty(electrodes) && continue
        used = any(in(neutral_users), comp)
        rec = Dict{String,Any}("buses" => comp, "n_buses" => length(comp),
            "zone_anchors" => [first(zones[k]) for k in members],
            "untied_zone_anchors" => [first(zones[k]) for k in untied], "used" => used,
            "n_electrodes" => length(electrodes),
            "min_electrode_ohm" => minimum(last, electrodes),
            "electrodes" => [Dict{String,Any}("bus" => b, "terminal" => neutral_at(b),
                                              "impedance_ohm" => z) for (b, z) in electrodes],
            "status" => "assessed", "knowledge_ids" => ["PSK-000002"])
        push!(out, rec)
        shown = join(first(rec["untied_zone_anchors"], 5), ", ") *
                (length(untied) > 5 ? ", …" : "")
        push!(findings, Finding(WARNING, "W.PROV.NEUTRAL_EARTH_RETURN_ONLY", :provenance,
            :bus, first(comp),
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
    _check_ungrounded_wye_neutrals(net, findings)

Info-level note for three-phase wye windings whose neutral (star point) is
brought out at a bus that has neither a perfect ground nor a grounding impedance
on it. A wye star point is the natural earthing point of the winding; if its bus
carries no local ground, the zero-sequence potential is set only by whatever the
neutral conductor reaches elsewhere (if anything) — easy to overlook and often an
omission. Single-phase transformers (connected phase-to-neutral or phase-to-phase)
are exempt: their neutral is a winding terminal, not a three-phase star point, so
the winding must have ≥3 phase conductors to qualify.
"""
function _check_ungrounded_wye_neutrals(net::Dict{String,Any},
                                         findings::Vector{Finding})
    xfmr = get(net, "transformer", Dict())
    isempty(xfmr) && return
    buses = get(net, "bus", Dict())
    neutral_of = _bus_neutral_map(buses, _case_neutral_labels(net))
    # Buses with any neutral-earthing path — perfect ground (|Z|=0), source
    # neutral bond, or a grounding shunt (finite |Z|). Membership = "grounded".
    earth = _terminal_earthing(net)
    neutral_labels = _case_neutral_labels(net)

    for subtype in TRANSFORMER_SUBTYPES
        sub = get(xfmr, subtype, nothing)
        sub isa Dict || continue
        for (id, t) in sub
            t isa Dict || continue
            for (bk, mk, side) in (("bus_from", "terminal_map_from", "primary"),
                                    ("bus_to",   "terminal_map_to",   "secondary"))
                b = get(t, bk, nothing)
                b isa AbstractString || continue
                tm = Vector{String}(get(t, mk, String[]))
                # Three-phase wye winding with the star point brought out: the
                # neutral is accessible and there are ≥3 phase conductors.
                star = _case_neutral_terminal(neutral_labels, tm)
                (star !== nothing && count(!=(star), tm) >= 3) || continue
                haskey(earth, (b, star)) && continue
                push!(findings, Finding(INFO, "I.PROV.WYE_NEUTRAL_UNGROUNDED",
                    :provenance, :transformer, id,
                    "Transformer '$id' ($subtype) brings out a three-phase wye " *
                    "neutral on its $side side at bus '$b', but that bus has no " *
                    "local grounding (no perfect ground and no grounding " *
                    "impedance). The star point's zero-sequence potential is set " *
                    "only by what the neutral conductor reaches elsewhere — add a " *
                    "grounding shunt or perfect ground at '$b' if a local earth " *
                    "was intended.",
                    Dict{String,Any}("bus" => b, "subtype" => subtype,
                                     "side" => side)))
            end
        end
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
            b isa AbstractDict ? _case_neutral_terminal(labels, get(b, "terminal_names", String[])) : nothing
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

# PSK-000002: exact reference constraints, finite electrode impedances and
# conductor incidence are separate observations. No protective-earth assets are
# present in this model, so these observations do not classify TT/TN/IT systems.
function _terminal_earthing(net)
    earth = Dict{Tuple{String,String},Float64}()
    admittance = Dict{Tuple{String,String},ComplexF64}()
    upd!(b,t,z) = (earth[(b,t)] = min(get(earth,(b,t),Inf),z))
    for (id,b) in get(net,"bus",Dict()), t in get(b,"perfectly_grounded_terminals",String[])
        upd!(id,string(t),0.0)
    end
    for (_,vs) in get(net,"voltage_source",Dict())
        b=get(vs,"bus",nothing); b isa AbstractString || continue
        tm=get(vs,"terminal_map",String[]); vm=get(vs,"v_magnitude",[])
        for (t,v) in zip(tm,vm)
            v isa Real && iszero(v) && upd!(b,string(t),0.0)
        end
    end
    for (_,s) in get(net,"shunt",Dict())
        b=get(s,"bus",nothing); tm=get(s,"terminal_map",String[])
        b isa AbstractString && length(tm)==1 || continue
        y=complex(Float64(get(s,"G_1_1",0.0)),Float64(get(s,"B_1_1",0.0)))
        isfinite(abs(y)) && abs(y)>0 || continue
        key=(b,string(only(tm)))
        admittance[key]=get(admittance,key,0im)+y
    end
    for ((b,t),y) in admittance
        abs(y)>0 && upd!(b,t,abs(1/y))
    end
    for ((b,t),z) in _transformer_neutral_earthing(net)
        upd!(b,t,z)
    end
    earth
end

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
    for record in _connection_records(net)
        record.kind == "transformer" || continue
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

function _unassessed_earthing_terminals(net)
    out=Set{Tuple{String,String}}()
    for (_,s) in get(net,"shunt",Dict())
        b=get(s,"bus",nothing);tm=get(s,"terminal_map",String[])
        b isa AbstractString && _index_strings(tm) && length(tm)>1 || continue
        for t in tm;push!(out,(b,t));end
    end
    # The scalar external-shunt observation does not assess internal winding
    # impedance branches. Refuse a missing-path inference when they are authored.
    for record in _connection_records(net)
        record.kind=="transformer" || continue
        for e in _connection_endpoints(record)
            e.raw isa AbstractDict && e.bus isa AbstractString && _index_strings(e.map) || continue
            keys=e.winding===nothing ? ("r_neutral_$(e.side)","x_neutral_$(e.side)") :
                ("r_neutral","x_neutral")
            any(k -> haskey(e.raw,k) && e.raw[k]!=0,keys) || continue
            for t in e.map;push!(out,(e.bus,t));end
        end
    end
    out
end

function _bus_neutral_earthing(net::Dict{String,Any},neutral_of)::Dict{String,Float64}
    paths=_terminal_earthing(net)
    Dict(b=>paths[(b,n)] for (b,n) in neutral_of if n!==nothing && haskey(paths,(b,n)))
end

# A bus return/reference label alone does not establish a transported conductor.
function _neutral_branch_buses(net)
    out=Set{String}()
    roles=_index_roles(net)
    roles===nothing && return out
    neutral_labels=roles.neutral
    for kind in ("line","switch"), (_,c) in get(net,kind,Dict())
        c isa AbstractDict || continue
        kind=="switch" && get(c,"open_switch",false) && continue
        f=get(c,"bus_from",nothing); t=get(c,"bus_to",nothing)
        f isa AbstractString && t isa AbstractString || continue
        tf=get(c,"terminal_map_from",String[]); tt=get(c,"terminal_map_to",String[])
        _index_strings(tf) && _index_strings(tt) && length(tf)==length(tt) || continue
        any(a in neutral_labels && b in neutral_labels for (a,b) in zip(tf,tt)) || continue
        push!(out,f); push!(out,t)
    end
    out
end

function _branch_wire_description(net,ids;carried=nothing)
    busset=Set(ids); branches=Any[]; malformed=false
    for kind in ("line","switch"),(_,c) in get(net,kind,Dict())
        if !(c isa AbstractDict)
            malformed=true; continue
        end
        kind=="switch" && get(c,"open_switch",false) && continue
        get(c,"bus_from",nothing) in busset && get(c,"bus_to",nothing) in busset || continue
        push!(branches,c)
    end
    _wire_description(net,ids,branches,malformed;carried)
end

# Describe the closed branches with both ends in `ids`. `malformed` is true when
# any line or switch in the case is not an object, which makes every
# description indeterminate.
function _wire_description(net,ids,branches,malformed;carried=nothing)
    sizes=Set{Int}()
    for c in branches
        f=get(c,"terminal_map_from",nothing); t=get(c,"terminal_map_to",nothing)
        if !_index_strings(f) || !_index_strings(t) || isempty(f) || length(f)!=length(t)
            malformed=true
        else
            push!(sizes,length(f))
        end
    end
    malformed && return "indeterminate branch conductors"
    isempty(sizes) && return "no branch conductors represented"
    length(sizes)==1 || return "mixed ($(join(sort!(collect(sizes)),"/")) conductors)"
    n=only(sizes)
    carried===nothing && (carried=_neutral_branch_buses(net))
    n==4 && !all(in(carried),ids) &&
        return "4 conductors; neutral unassessed"
    "$n-wire"
end

# Neutral systems shared across galvanic zones. Conductor continuity (every
# line and closed switch, return-only lines included) groups the phase zones in
# `zones`; a group of two or more zones is one shared neutral system, labeled
# N1, N2, ... in order of its smallest bus. Returns, per zone, the system id or
# `nothing`, and one record per system. Rows carry only the id, so the report
# grows linearly with the number of zones.
function _shared_neutral_systems(net,zones::Vector{Vector{String}})
    ids=Union{Nothing,String}[nothing for _ in zones]
    systems=Dict{String,Any}[]
    zone_of=Dict{String,Int}(b=>k for (k,z) in enumerate(zones) for b in z)
    for isl in _galvanic_islands(net)
        members=sort!(unique([zone_of[b] for b in isl if haskey(zone_of,b)]))
        length(members)>1 || continue
        id="N$(length(systems)+1)"
        push!(systems,Dict{String,Any}("id"=>id,"n_zones"=>length(members),
            "zone_anchors"=>[first(zones[m]) for m in members],"n_buses"=>length(isl)))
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
# possible infeed. Returns two vectors indexed like `zones`, each holding
# (bus, terminal_map) pairs.
function _winding_supply_sides(net,zones,zone_of)
    zone(b)=b isa AbstractString ? get(zone_of,b,0) : 0
    unit_zones=Vector{Vector{Int}}(); unit_endpoints=Vector{Vector{Tuple{Int,String,Any}}}()
    for record in _connection_records(net)
        record.kind=="transformer" || continue
        record.subtype in GALVANIC_CONTINUOUS_SUBTYPES && continue
        eps=Tuple{Int,String,Any}[]
        for e in _connection_endpoints(record)
            k=zone(e.bus); k>0 && push!(eps,(k,e.bus,e.map))
        end
        isempty(eps) && continue
        push!(unit_endpoints,eps); push!(unit_zones,unique(first.(eps)))
    end
    dist=_zone_source_distance(net,zone_of,length(zones),
        [zs for zs in unit_zones if length(zs)>1])
    infeed=[Tuple{String,Any}[] for _ in zones]
    load_side=[Tuple{String,Any}[] for _ in zones]
    for eps in unit_endpoints, (k,bus,map) in eps
        others=[dist[j] for (j,_,_) in eps if j!=k]
        down=dist[k]>=0 && !isempty(others) && all(d -> d>dist[k],others)
        push!(down ? load_side[k] : infeed[k],(bus,map))
    end
    infeed,load_side
end

"""Describe represented earthing per galvanic zone; protective-system identity is indeterminate."""
function _earthing_zones(net::Dict{String,Any},vl::Dict{String,Any};
                         neutral_systems::Union{Nothing,Vector}=nothing)::Vector{Dict{String,Any}}
    buses=get(net,"bus",Dict()); isempty(buses) && return Dict{String,Any}[]
    neutral_of=_bus_neutral_map(buses, _case_neutral_labels(net)); earth=_terminal_earthing(net)
    all_neutral_earth=_bus_neutral_earthing(net,neutral_of)
    neutral_earth=Dict(b=>z for (b,z) in all_neutral_earth
        if !_is_grounded_reference(buses[b],neutral_of[b]))
    carried=_neutral_branch_buses(net)
    vmap=get(vl,"bus_voltage_map",Dict()); zones=Dict{String,Any}[]
    roles=_index_roles(net)
    neutral_labels=roles===nothing ? Set{String}() : roles.neutral
    unassessed=_unassessed_earthing_terminals(net)
    # Rows are galvanic zones by phase-conductor continuity, the partition the
    # topology section and the solution profile use. A neutral-only line (a
    # primary-to-secondary neutral bond) does not merge zones; it ties their
    # neutrals into one shared neutral system, reported per row.
    # Bucket sources, transformer endpoints, branches and unassessed terminals
    # by zone once (zones partition the buses), keeping each collection's
    # iteration order, instead of rescanning the case for every zone.
    islands=sort!([sort!(collect(z)) for z in _galvanic_zones(net)],by=first)
    island_of=Dict{String,Int}(b=>k for (k,isl) in enumerate(islands) for b in isl)
    neutral_system,systems=_shared_neutral_systems(net,islands)
    neutral_systems===nothing || append!(neutral_systems,systems)
    island(b)=b isa AbstractString ? get(island_of,b,0) : 0
    sources_in=[Any[] for _ in islands]
    for (_,vs) in get(net,"voltage_source",Dict())
        k=island(get(vs,"bus",nothing)); k>0 && push!(sources_in[k],vs)
    end
    endpoints_in,load_side_in=_winding_supply_sides(net,islands,island_of)
    swer=Set{String}()
    for z in _classify_zones(net)
        z.topology==:swer && union!(swer,z.buses)
    end
    branches_in=[Any[] for _ in islands]; malformed_branch=false
    for kind in ("line","switch"),(_,c) in get(net,kind,Dict())
        if !(c isa AbstractDict)
            malformed_branch=true; continue
        end
        kind=="switch" && get(c,"open_switch",false) && continue
        k=island(get(c,"bus_from",nothing))
        k>0 && island(get(c,"bus_to",nothing))==k && push!(branches_in[k],c)
    end
    unassessed_in=[Tuple{String,String}[] for _ in islands]
    for (b,t) in sort!(collect(unassessed))
        k=island(b); k>0 && push!(unassessed_in[k],(b,t))
    end
    for (k,isl) in enumerate(islands)
        known=filter(isfinite,[Float64(get(vmap,b,NaN)) for b in isl])
        vnom=isempty(known) ? NaN : maximum(known)
        stars=Tuple{String,String}[]; infeed_buses=Set{String}()
        # A voltage source connects to ground (spec: voltage sources always
        # reference ground). One whose map holds no neutral or earth terminal
        # pins each terminal-to-ground voltage: an ideal source referenced to
        # ground by construction, whatever the bus neutral does. A terminal in
        # none of the declared role lists does not change that; it is reported
        # by W.CONV.TERMINAL_UNCLASSIFIED and recorded on the star point.
        ground_referenced_sources=String[]; unclassified_source_terminals=Dict{String,Vector{String}}()
        earth_labels=roles===nothing ? Set{String}() : roles.earth
        for vs in sources_in[k]
            b=get(vs,"bus",nothing)
            push!(infeed_buses,b)
            tm=get(vs,"terminal_map",String[])
            for t in tm
                t in neutral_labels && push!(stars,(b,t))
            end
            if _index_strings(tm) && !isempty(tm) && roles!==nothing &&
                    !any(t -> t in neutral_labels || t in earth_labels,tm)
                push!(ground_referenced_sources,b)
                odd=[string(t) for t in tm if !(t in roles.phase)]
                isempty(odd) || append!(get!(unclassified_source_terminals,b,String[]),odd)
            end
        end
        for (bus,map) in endpoints_in[k]
            _index_strings(map) || continue
            for t in map
                t in neutral_labels || continue
                push!(stars,(bus,t)); push!(infeed_buses,bus)
            end
        end
        unique!(stars)
        star_R=isempty(stars) ? Inf : minimum(get(earth,s,Inf) for s in stars)
        isempty(ground_referenced_sources) || (star_R=0.0)
        uncertain=any(s -> s in unassessed,stars) && !iszero(star_R)
        kind=iszero(star_R) ? "perfect" : isempty(stars) ? "indeterminate" :
             uncertain ? "indeterminate" :
             isfinite(star_R) ? "impedance" : "none"
        n_down=count(b -> haskey(neutral_earth,b) && !(b in infeed_buses),isl)
        nc=count(in(carried),isl)
        wires=_wire_description(net,isl,branches_in[k],malformed_branch;carried)
        # A SWER zone (I.PROV.SWER_ZONE) has no metallic neutral: its return
        # current closes through every electrode on the earth-return terminal,
        # the infeed earth and the load-side transformer earths alike.
        is_swer=any(in(swer),isl)
        # Perfect grounds count as electrodes on both sides of the infeed.
        n_return=is_swer ? count(s -> isfinite(get(earth,s,Inf)),stars) +
            count(b -> haskey(all_neutral_earth,b) && !(b in infeed_buses),isl) : 0
        tag=kind=="indeterminate" ? (isempty(stars) && isempty(ground_referenced_sources) ?
                "earthing indeterminate (no infeed star point identified)" :
                "earthing indeterminate (infeed grounding unassessed)") :
            is_swer ? "earth return (SWER) through $n_return electrode(s); protective-earthing system indeterminate" :
            n_down>0 ? "multi-earthed neutral; protective-earthing system indeterminate" :
            kind=="perfect" ? "grounded infeed reference; protective-earthing system indeterminate" :
            kind=="impedance" ? "impedance-earthed infeed; protective-earthing system indeterminate" :
            "no local infeed earth represented; protective-earthing system indeterminate"
        push!(zones,Dict{String,Any}("buses"=>isl,"n_buses"=>length(isl),
            "nominal_v"=>vnom,"wires"=>wires,"star_earthing"=>kind,
            "star_R_ohm"=>star_R,"n_downstream_earths"=>n_down,"tag"=>tag,
            "status"=>uncertain || roles===nothing ? "indeterminate" : "assessed","protective_system_status"=>"indeterminate",
            "unassessed_earthing_terminals"=>[Dict("bus"=>b,"terminal"=>t)
                for (b,t) in unassessed_in[k]],
            "knowledge_ids"=>["PSK-000002"],
            "n_buses_with_neutral_conductor"=>nc,
            "n_buses_with_neutral_terminal"=>count(b -> neutral_of[b]!==nothing,isl),
            "earth_return"=>is_swer,
            "n_return_electrodes"=>is_swer ? n_return : nothing,
            "load_side_windings"=>[Dict{String,Any}("bus"=>b,"terminal_map"=>m) for (b,m) in load_side_in[k]],
            "neutral_system"=>neutral_system[k],
            "star_points"=>vcat([Dict{String,Any}("bus"=>b,"terminal"=>t,
                "impedance_ohm"=>get(earth,(b,t),Inf)) for (b,t) in stars],
                [Dict{String,Any}("bus"=>b,"terminal"=>nothing,"impedance_ohm"=>0.0,
                    "basis"=>"voltage_source_pins_phase_to_reference",
                    "unclassified_terminals"=>sort!(unique(get(unclassified_source_terminals,b,String[]))))
                 for b in sort!(unique(ground_referenced_sources))]),
            "neutral_earths"=>[Dict{String,Any}("bus"=>b,"terminal"=>neutral_of[b],
                "impedance_ohm"=>neutral_earth[b]) for b in isl if haskey(neutral_earth,b)]))
    end
    sort!(zones,by=z->-(isnan(z["nominal_v"]) ? -Inf : z["nominal_v"]))
    zones
end
