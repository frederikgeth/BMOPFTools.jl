# Classic per-unit bases: voltage bases propagated from the source through
# isolating transformers, one system power base. Pure data processing (no
# JuMP), so the OPF extension and the zonal scaling helpers share one copy.
#
# Convention: V_base at the source bus is the first voltage source's nominal
# voltage (phase-to-neutral; `source_nominal.jl`), not its set-point. Buses joined
# by copper (lines, closed switches, regulators, autotransformers) share one
# V_base; it changes only across an isolating transformer, by the ratio of the per-conductor nominal
# voltages of its windings (`winding_voltage.jl`). Zones not reachable from the
# source receive the source V_base as a fallback.

# A voltage base is a coordinate scale for a *conductor*, so every bus
# joined by copper must share one. Lines and switches are copper; so are
# regulators and autotransformers (`GALVANIC_CONTINUOUS_SUBTYPES`), whose
# two bus records are bonded through a common bushing and whose builders
# use `tap_ratio`, never `v_nom_*`. Collapse those into zones first
# (union-find), then let only *isolating* transformers change the base.
#
# Assigning a base bus-by-bus at first visit instead is wrong twice over:
# a regulator's nameplate ratio would rescale the downstream coordinates
# on top of the tap the model already applies, and a line that closes a
# loop between two transformers of unequal ratio would join buses with
# different bases, silently dropping the circulating current.
#
# Returns the function from a bus name to the name of its zone. A record without
# usable bus names joins nothing; other passes report it.
function _copper_zones(net)
    parent = Dict{String,String}(String(b) => String(b) for b in keys(get(net, "bus", Dict())))
    function zone(b)
        b = String(b)
        haskey(parent, b) || (parent[b] = b)
        while parent[b] != b
            parent[b] = parent[parent[b]]
            b = parent[b]
        end
        return b
    end
    function bond!(a, b)
        (a isa AbstractString && b isa AbstractString) || return
        (isempty(a) || isempty(b)) && return
        ra, rb = zone(a), zone(b)
        ra == rb || (parent[ra] = rb)
        return
    end
    for family in ("line", "switch")
        for branch in _records(_table(net, family))
            # An OPEN switch joins nothing: its current is fixed to zero and no
            # voltage row couples its two sides. Counting it as copper would,
            # for example, pull the low-voltage side of an isolating
            # transformer onto the high-voltage base when a normally-open
            # bypass switch spans the unit.
            family == "switch" && get(branch, "open_switch", false) === true && continue
            bond!(get(branch, "bus_from", ""), get(branch, "bus_to", ""))
        end
    end
    xfmr_dict = _table(net, "transformer")
    for subtype in GALVANIC_CONTINUOUS_SUBTYPES
        for xfmr in _records(_table(xfmr_dict, subtype))
            bond!(get(xfmr, "bus_from", ""), get(xfmr, "bus_to", ""))
        end
    end
    return zone
end

"""
    _compute_classic_bases(net, s_base) -> NamedTuple

Compute per-bus voltage bases via BFS from the voltage source, propagating
through transformers by the ratio of their windings' per-conductor nominal
voltages. Sources and transformers are taken in sorted order, so the result does
not depend on dictionary order. Returns a NamedTuple with:
  - `s_base`     :: Float64          system VA base
  - `v_base`     :: Dict{String,Float64}  per-bus voltage base (V, line-to-neutral)
  - `z_base`     :: Dict{String,Float64}  per-bus impedance base (Ω)
  - `i_base`     :: Dict{String,Float64}  per-bus current base (A)
  - `y_base`     :: Dict{String,Float64}  per-bus admittance base (S)
  - `v_base_assumptions` :: Vector{Dict{String,Any}}  windings on the path to a
    base for which the case does not decide the per-conductor factor; the raw
    `v_nom` ratio of the unit was used
  - `v_base_source` :: the source the bases start from, with its `nominal_v`,
    `setpoint_v` and the `basis` of the nominal; `nothing` without a source
"""
function _compute_classic_bases(net::Dict{String,Any}, s_base::Float64)
    buses = keys(get(net, "bus", Dict()))

    # Source bus and its V_base: the nominal of the first voltage source in id
    # order (`source_nominal.jl`). A source at zero volts only earths a terminal,
    # so it comes last.
    windings = _winding_context(net)
    nominals = _source_nominals(net; context=windings)
    first_source = isempty(nominals) ? nothing :
        nominals[something(findfirst(s -> !iszero(s.nominal), nominals), 1)]
    src_bus = first_source === nothing ? "" : first_source.bus
    src_vbase = first_source === nothing || iszero(first_source.nominal) ? 1.0 :   # degenerate fallback
        first_source.nominal

    # Buses joined by copper share one base; only isolating transformers change it.
    zone = _copper_zones(net)
    xfmr_dict = get(net, "transformer", Dict())

    # Isolating transformers: zone -> edges to the neighbor zones. `rank` orders
    # the edges of a zone by subtype and winding, decided before the others, and by
    # ratio, so renaming a unit does not change which of two unequal units between
    # the same two zones sets the base. An absent `v_nom_*` counts as 1 V.
    Edge = @NamedTuple{rank::Tuple{Int,Int,Bool,Float64,String}, to::String, ratio::Float64,
                       undecided::Vector{Dict{String,Any}}}
    xfmr_adj = Dict{String,Vector{Edge}}()
    function couple!(order, id, (ka, ba, va, fa), (kb, bb, vb, fb))
        (isempty(ba) || isempty(bb)) && return
        za, zb = zone(ba), zone(bb)
        za == zb && return          # both windings in one galvanic zone
        undecided = Dict{String,Any}[
            Dict{String,Any}("subtype" => TRANSFORMER_SUBTYPES[order], "id" => String(id),
                             "winding" => k, "bus" => b, "reason" => f.reason)
            for (k, b, f) in ((ka, ba, fa), (kb, bb, fb)) if f.reason !== nothing]
        rated = va > 0.0 && vb > 0.0
        uncertain = !rated || !isempty(undecided)
        forward = rated ? _per_conductor_ratio(va, fa, vb, fb) : 1.0
        backward = rated ? _per_conductor_ratio(vb, fb, va, fa) : 1.0
        push!(get!(xfmr_adj, za, Edge[]), (rank=(order, kb, uncertain, -forward, String(id)), to=zb, ratio=forward, undecided=undecided))
        push!(get!(xfmr_adj, zb, Edge[]), (rank=(order, kb, uncertain, -backward, String(id)), to=za, ratio=backward, undecided=undecided))
        return
    end
    for (order, subtype) in enumerate(TRANSFORMER_SUBTYPES)
        subtype in GALVANIC_CONTINUOUS_SUBTYPES && continue
        for (id, xfmr) in get(xfmr_dict, subtype, Dict())
            xfmr isa AbstractDict || continue
            ws = subtype in WINDING_LIST_SUBTYPES ? _nw_windings(xfmr) : nothing
            factors = _winding_factors(windings, subtype, xfmr; ws)
            if ws !== nothing
                # n-winding: every other winding is referred to winding 1.
                for j in 2:length(ws)
                    couple!(order, id, (1, ws[1].bus, ws[1].v_nom, factors[1]),
                            (j, ws[j].bus, ws[j].v_nom, factors[j]))
                end
            else
                couple!(order, id,
                        (1, String(get(xfmr, "bus_from", "")), Float64(get(xfmr, "v_nom_from", 1.0)), factors[1]),
                        (2, String(get(xfmr, "bus_to", "")), Float64(get(xfmr, "v_nom_to", 1.0)), factors[2]))
            end
        end
    end
    for edges in values(xfmr_adj)
        sort!(edges; by=edge -> edge.rank)
    end

    # Breadth-first over zones. A zone reached twice through transformers of
    # unequal ratio keeps its first base: each transformer's `v_nom_*` is
    # scaled by its own side's bus base, so its per-unit ratio simply differs
    # from one and the loop's circulating current is retained.
    zone_base = Dict{String,Float64}()
    v_base_assumptions = Dict{String,Any}[]
    recorded = Set{Tuple{String,String,Int}}()
    queue = String[]
    if !isempty(src_bus)
        zone_base[zone(src_bus)] = src_vbase
        push!(queue, zone(src_bus))
    end
    while !isempty(queue)
        z = popfirst!(queue)
        for edge in get(xfmr_adj, z, Edge[])
            haskey(zone_base, edge.to) && continue
            zone_base[edge.to] = zone_base[z] * edge.ratio
            for record in edge.undecided      # winding 1 can be on several edges
                key = (record["subtype"], record["id"], record["winding"])
                key in recorded || (push!(recorded, key); push!(v_base_assumptions, record))
            end
            push!(queue, edge.to)
        end
    end

    # Zones not reached from the source get the source V_base as fallback.
    v_base = Dict{String,Float64}(
        String(b) => get(zone_base, zone(b), src_vbase) for b in buses)

    z_base = Dict(b => v_base[b]^2 / s_base for b in keys(v_base))
    i_base = Dict(b => s_base / v_base[b]   for b in keys(v_base))
    y_base = Dict(b => s_base / v_base[b]^2 for b in keys(v_base))

    # ── DC voltage base ──────────────────────────────────────────────────────
    # A single global DC base is used for every dc_bus: the DC network's
    # fixed-voltage converter (dc_control="V") is its uniqueness anchor, so its
    # set voltage is the natural base; a shared base also keeps DC KCL consistent
    # across dc_branches (per-bus bases would mismatch branch vs converter
    # currents at a terminal). Fallbacks: the largest pole-to-ground nominal,
    # then the pole ceiling. The base is not user-exposed — any O(V_dc) choice
    # removes the v·I port ill-conditioning.
    dc_base = 0.0
    ibrs = get(net, "ibr", Dict())
    for id in sort!(collect(keys(ibrs)))              # 1) fixed-voltage anchor
        inv = ibrs[id]
        inv isa Dict && String(get(inv, "dc_control", "P")) == "V" || continue
        vs = get(inv, "dc_v_set", nothing)
        if vs isa Number && abs(Float64(vs)) > 0
            dc_base = abs(Float64(vs)); break
        end
    end
    if dc_base <= 0                                   # 2) nominal, then 3) ceiling
        for f in ("v_dc_nom", "v_dc_max")
            for (_, dcbus) in get(net, "dc_bus", Dict())
                dcbus isa Dict || continue
                v = Float64.(get(dcbus, f, Float64[]))
                isempty(v) || (dc_base = max(dc_base, maximum(abs, v)))
            end
            dc_base > 0 && break
        end
    end
    dc_base > 0 || (dc_base = 1.0)
    dc_ids    = collect(keys(get(net, "dc_bus", Dict())))
    v_dc_base = Dict(b => dc_base            for b in dc_ids)
    z_dc_base = Dict(b => dc_base^2 / s_base for b in dc_ids)
    i_dc_base = Dict(b => s_base / dc_base   for b in dc_ids)

    (s_base=s_base, v_base=v_base, z_base=z_base, i_base=i_base, y_base=y_base,
     v_dc_base=v_dc_base, z_dc_base=z_dc_base, i_dc_base=i_dc_base,
     v_base_assumptions=v_base_assumptions,
     v_base_source=first_source === nothing ? nothing : _source_nominal_record(first_source))
end
