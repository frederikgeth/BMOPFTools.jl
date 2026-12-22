# Classic per-unit bases: voltage bases propagated from the source through
# isolating transformers, one system power base. Pure data processing (no
# JuMP), so the OPF extension and the zonal scaling helpers share one copy.
#
# Convention: V_base at the source bus is the first voltage source's largest
# v_magnitude (phase-to-neutral). Buses joined by copper (lines, closed
# switches, regulators, autotransformers) share one V_base; it changes only
# across an isolating transformer, by the ratio of the per-conductor nominal
# voltages its two windings imply (`winding_voltage.jl`): a coil between two
# phases is rated √3 above the base of its three-phase zone. Zones not
# reachable from the source receive the source V_base as a fallback.

"""
    _compute_classic_bases(net, s_base) -> NamedTuple

Compute per-bus voltage bases via BFS from the voltage source, propagating
through transformers by the ratio of the per-conductor nominal voltages their
windings imply (see `_winding_factors`). Returns a NamedTuple with:
  - `s_base`     :: Float64          system VA base
  - `v_base`     :: Dict{String,Float64}  per-bus voltage base (V, line-to-neutral)
  - `z_base`     :: Dict{String,Float64}  per-bus impedance base (Ω)
  - `i_base`     :: Dict{String,Float64}  per-bus current base (A)
  - `y_base`     :: Dict{String,Float64}  per-bus admittance base (S)
  - `v_base_assumptions` :: Vector{Dict{String,Any}}  windings whose relation to
    the per-conductor base the case does not determine, and that a base rests on
"""
function _compute_classic_bases(net::Dict{String,Any}, s_base::Float64)
    buses = keys(get(net, "bus", Dict()))

    # Find source bus and its V_base from the first voltage source.
    src_bus = ""
    src_vbase = 0.0
    for (_, vs) in get(net, "voltage_source", Dict())
        vmag = Float64.(get(vs, "v_magnitude", Float64[]))
        isempty(vmag) && continue
        src_bus   = get(vs, "bus", "")
        src_vbase = maximum(abs, vmag)   # phase-to-neutral magnitude
        break
    end
    src_vbase == 0.0 && (src_vbase = 1.0)   # degenerate fallback

    # ── Galvanic zones ───────────────────────────────────────────────────────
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
    parent = Dict{String,String}(String(b) => String(b) for b in buses)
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
        (isempty(a) || isempty(b)) && return
        ra, rb = zone(a), zone(b)
        ra == rb || (parent[ra] = rb)
        return
    end
    for family in ("line", "switch")
        for (_, branch) in get(net, family, Dict())
            # An OPEN switch joins nothing: its current is fixed to zero and no
            # voltage row couples its two sides. Counting it as copper would,
            # for example, pull the low-voltage side of an isolating
            # transformer onto the high-voltage base when a normally-open
            # bypass switch spans the unit.
            family == "switch" && get(branch, "open_switch", false) === true && continue
            bond!(String(get(branch, "bus_from", "")), String(get(branch, "bus_to", "")))
        end
    end
    xfmr_dict = get(net, "transformer", Dict())
    for subtype in GALVANIC_CONTINUOUS_SUBTYPES
        for (_, xfmr) in get(xfmr_dict, subtype, Dict())
            xfmr isa AbstractDict || continue
            bond!(String(get(xfmr, "bus_from", "")), String(get(xfmr, "bus_to", "")))
        end
    end

    # Isolating transformers: zone -> [(neighbor_zone, base ratio, assumptions)].
    # The ratio is the raw `v_nom` ratio times the ratio of the windings'
    # factors, so that it is exactly the raw one when the factors are equal.
    # `assumptions` is empty when the case determines both factors.
    Edge = @NamedTuple{to::String, ratio::Float64, assumptions::Vector{Dict{String,Any}}}
    xfmr_adj = Dict{String,Vector{Edge}}()
    windings = _WindingContext(net)
    function couple!(subtype, id, (ka, ba, va, fa), (kb, bb, vb, fb))
        (isempty(ba) || isempty(bb)) && return
        za, zb = zone(ba), zone(bb)
        za == zb && return          # both windings in one galvanic zone
        assumptions = Dict{String,Any}[
            Dict{String,Any}("subtype" => subtype, "id" => String(id), "winding" => k,
                             "bus" => b, "assumed_factor" => f.k, "reason" => String(f.basis))
            for (k, b, f) in ((ka, ba, fa), (kb, bb, fb)) if f.assumed]
        rated = va > 0.0 && vb > 0.0
        push!(get!(xfmr_adj, za, Edge[]),
              (to=zb, ratio=rated ? vb / va * (fa.k / fb.k) : 1.0, assumptions=assumptions))
        push!(get!(xfmr_adj, zb, Edge[]),
              (to=za, ratio=rated ? va / vb * (fb.k / fa.k) : 1.0, assumptions=assumptions))
        return
    end
    for subtype in TRANSFORMER_SUBTYPES
        subtype in WINDING_LIST_SUBTYPES && continue
        subtype in GALVANIC_CONTINUOUS_SUBTYPES && continue
        for (id, xfmr) in get(xfmr_dict, subtype, Dict())
            xfmr isa AbstractDict || continue
            f_from, f_to = _winding_factors(windings, subtype, xfmr)
            couple!(subtype, id,
                    (1, String(get(xfmr, "bus_from", "")), Float64(get(xfmr, "v_nom_from", 1.0)), f_from),
                    (2, String(get(xfmr, "bus_to", "")), Float64(get(xfmr, "v_nom_to", 1.0)), f_to))
        end
    end
    # n-winding: every other winding is referred to one reference winding.
    for (id, xfmr) in get(xfmr_dict, "n_winding", Dict())
        ws = _nw_windings(xfmr)
        isempty(ws) && continue
        fs = _winding_factors(windings, "n_winding", xfmr)
        r = _reference_winding(fs)
        for j in eachindex(ws)
            j == r && continue
            couple!("n_winding", id, (r, ws[r].bus, ws[r].v_nom, fs[r]),
                    (j, ws[j].bus, ws[j].v_nom, fs[j]))
        end
    end

    # Breadth-first over zones. A zone reached twice through transformers of
    # unequal ratio keeps its first base: each transformer's `v_nom_*` is
    # scaled by its own side's bus base, so its per-unit ratio simply differs
    # from one and the loop's circulating current is retained.
    #
    # An edge that rests on an assumption is held back until no determined edge
    # reaches a new zone, so it never decides a base that the case establishes.
    # Among held edges, those resting on one assumption go before those on two.
    zone_base = Dict{String,Float64}()
    v_base_assumptions = Dict{String,Any}[]
    queue = String[]
    held = (Tuple{String,Edge}[], Tuple{String,Edge}[])
    if !isempty(src_bus)
        zone_base[zone(src_bus)] = src_vbase
        push!(queue, zone(src_bus))
    end
    while !isempty(queue) || !all(isempty, held)
        if isempty(queue)
            z, edge = popfirst!(isempty(held[1]) ? held[2] : held[1])
            haskey(zone_base, edge.to) && continue
            zone_base[edge.to] = zone_base[z] * edge.ratio
            union!(v_base_assumptions, edge.assumptions)   # one winding can be on several edges
            push!(queue, edge.to)
            continue
        end
        z = popfirst!(queue)
        for edge in get(xfmr_adj, z, Edge[])
            haskey(zone_base, edge.to) && continue
            if isempty(edge.assumptions)
                zone_base[edge.to] = zone_base[z] * edge.ratio
                push!(queue, edge.to)
            else
                push!(held[length(edge.assumptions)], (z, edge))
            end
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
    for (_, inv) in get(net, "ibr", Dict())          # 1) fixed-voltage anchor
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
     v_base_assumptions=v_base_assumptions)
end
