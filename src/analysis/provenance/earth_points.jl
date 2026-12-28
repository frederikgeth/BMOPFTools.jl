# analysis/provenance/earth_points.jl
#
# One record per terminal that the case ties to the ground reference, with the
# size of the tie expressed in quantities that do not depend on the voltage
# level: nominal tie current against a transformer rating, electrode impedance
# against the conductor that parallels it, and electrode current against the
# capacitive charging current of the island.
#
# These are observations of the represented network. A finite impedance is
# reported as finite and no protective-earthing system (TT, TN, IT) is
# inferred from it.
#
# Approximations, stated once:
#   * a conductor is represented by the self term of its series impedance
#     (mutual coupling to the other conductors of the line is not used);
#   * the earth is the zero-impedance reference of the model, as in the
#     network equations;
#   * the nominal voltage of an earth point is the nominal voltage to the
#     reference of its bus (`voltage_levels["bus_voltage_map"]`).

const _EarthNode = Tuple{String,String}

# Every one-terminal tie to the reference, merged per (bus, terminal). A
# terminal that has a perfect tie is perfect, whatever else is connected.
# Finite ties on one terminal are in parallel: their admittances add.
function _earth_ties(net)
    ties = Dict{_EarthNode,Dict{String,Any}}()
    entry(key) = get!(ties, key) do
        Dict{String,Any}("perfect" => false, "y" => 0.0 + 0.0im,
                         "sources" => Dict{String,Any}[])
    end
    source(kind, id; extra...) = Dict{String,Any}("kind" => kind, "id" => id,
        (string(k) => v for (k, v) in extra)...)
    buses = get(net, "bus", Dict())
    roles = _index_roles(net)
    for id in sort!(collect(keys(buses)))
        b = buses[id]
        b isa AbstractDict || continue
        pg = get(b, "perfectly_grounded_terminals", String[])
        _index_strings(pg) || continue
        for t in pg
            e = entry((id, t)); e["perfect"] = true
            push!(e["sources"], source("bus", id))
        end
    end
    sources = get(net, "voltage_source", Dict())
    for id in sort!(collect(keys(sources)))
        vs = sources[id]
        vs isa AbstractDict || continue
        b = get(vs, "bus", nothing); b isa AbstractString || continue
        tm = get(vs, "terminal_map", String[]); vm = get(vs, "v_magnitude", [])
        _index_strings(tm) && vm isa AbstractVector || continue
        for (t, v) in zip(tm, vm)
            v isa Real && iszero(v) || continue
            e = entry((String(b), t)); e["perfect"] = true
            push!(e["sources"], source("voltage_source", id))
        end
        # The solver holds the neutral of a source bus at the reference, also
        # when the source lists only its phase terminals.
        bus = get(buses, b, nothing)
        nt = bus isa Dict{String,Any} && roles !== nothing ? _declared_bus_neutral(roles, bus) : nothing
        if nt !== nothing && !any(s -> s["kind"] == "voltage_source" && s["id"] == id,
                                  get(get(ties, (String(b), String(nt)), Dict()), "sources", ()))
            e = entry((String(b), String(nt))); e["perfect"] = true
            push!(e["sources"], source("voltage_source", id; pinned_neutral=true))
        end
    end
    shunts = get(net, "shunt", Dict())
    for id in sort!(collect(keys(shunts)))
        s = shunts[id]
        s isa AbstractDict || continue
        b = get(s, "bus", nothing); tm = get(s, "terminal_map", String[])
        b isa AbstractString && _index_strings(tm) && length(tm) == 1 || continue
        g = get(s, "G_1_1", 0.0); bb = get(s, "B_1_1", 0.0)
        g isa Real && bb isa Real || continue
        y = complex(Float64(g), Float64(bb))
        isfinite(abs(y)) && abs(y) > 0 || continue
        e = entry((String(b), only(tm))); e["y"] += y
        push!(e["sources"], source("shunt", id))
    end
    for tie in _transformer_neutral_ties(net)
        e = entry((tie.bus, tie.terminal))
        if tie.solid
            e["perfect"] = true
        else
            e["y"] += inv(tie.z)
        end
        push!(e["sources"], source("transformer", tie.id; subtype=tie.subtype, side=tie.side))
    end
    # A terminal whose finite admittances cancel exactly carries no tie.
    filter!(p -> p.second["perfect"] || abs(p.second["y"]) > 0, ties)
    ties
end

# Conductors as a graph on (bus, terminal) nodes. An edge is one conductor of
# a line (the self term of its series impedance), one pole of a closed switch
# (zero), or the shared neutral bushing of a line-to-neutral autotransformer
# (zero). `known` is false where the line has no usable impedance.
# Collected once per analysis run; read-only for callers.
_conductor_edges(net) = _memoized(() -> _collect_conductor_edges(net), :conductor_edges, net)

function _collect_conductor_edges(net)
    edges = NamedTuple{(:a, :b, :z, :known),Tuple{_EarthNode,_EarthNode,ComplexF64,Bool}}[]
    linecodes = get(net, "linecode", Dict())
    linecodes isa AbstractDict || (linecodes = Dict{String,Any}())
    function maps(c)
        f = get(c, "bus_from", nothing); t = get(c, "bus_to", nothing)
        tf = get(c, "terminal_map_from", nothing); tt = get(c, "terminal_map_to", nothing)
        f isa AbstractString && t isa AbstractString && _index_strings(tf) &&
            _index_strings(tt) && length(tf) == length(tt) || return nothing
        (String(f), String(t), tf, tt)
    end
    lines = get(net, "line", Dict())
    for id in sort!(collect(keys(lines)))
        c = lines[id]
        c isa Dict{String,Any} || continue
        m = maps(c); m === nothing && continue
        f, t, tf, tt = m
        Z, n = try
            _line_z_complex(c, linecodes)
        catch err
            err isa ArgumentError || err isa MethodError || err isa BoundsError || rethrow()
            (nothing, 0)
        end
        for k in eachindex(tf)
            ok = Z !== nothing && k <= n && isfinite(abs(Z[k, k]))
            push!(edges, (a=(f, tf[k]), b=(t, tt[k]), z=ok ? ComplexF64(Z[k, k]) : 0.0im, known=ok))
        end
    end
    switches = get(net, "switch", Dict())
    for id in sort!(collect(keys(switches)))
        c = switches[id]
        c isa AbstractDict || continue
        get(c, "open_switch", false) === true && continue
        m = maps(c); m === nothing && continue
        f, t, tf, tt = m
        for k in eachindex(tf)
            push!(edges, (a=(f, tf[k]), b=(t, tt[k]), z=0.0im, known=true))
        end
    end
    roles = _index_roles(net)
    if roles !== nothing
        autos = get(get(net, "transformer", Dict()), "single_phase_autotransformer", Dict())
        if autos isa AbstractDict
            for id in sort!(collect(keys(autos)))
                c = autos[id]
                c isa AbstractDict || continue
                m = _endpoint_maps_any(c); m === nothing && continue
                f, t, tf, tt = m
                nf = findfirst(in(roles.neutral), tf); nt = findfirst(in(roles.neutral), tt)
                nf === nothing || nt === nothing ||
                    push!(edges, (a=(f, tf[nf]), b=(t, tt[nt]), z=0.0im, known=true))
            end
        end
    end
    edges
end

# As `maps` above without the equal-length requirement: the two sides of an
# autotransformer may list different terminals.
function _endpoint_maps_any(c)
    f = get(c, "bus_from", nothing); t = get(c, "bus_to", nothing)
    tf = get(c, "terminal_map_from", nothing); tt = get(c, "terminal_map_to", nothing)
    f isa AbstractString && t isa AbstractString && _index_strings(tf) && _index_strings(tt) ||
        return nothing
    (String(f), String(t), tf, tt)
end

# Minimal binary heap on (distance, node, source) tuples, ordered by distance.
function _heap_push!(h::Vector{Tuple{Float64,Int,Int}}, x)
    push!(h, x); i = length(h)
    while i > 1
        p = i >> 1
        h[p][1] <= h[i][1] && break
        h[p], h[i] = h[i], h[p]; i = p
    end
    h
end
function _heap_pop!(h::Vector{Tuple{Float64,Int,Int}})
    top = h[1]; last = pop!(h)
    if !isempty(h)
        h[1] = last; i = 1; n = length(h)
        while true
            l = 2i; r = l + 1; m = i
            l <= n && h[l][1] < h[m][1] && (m = l)
            r <= n && h[r][1] < h[m][1] && (m = r)
            m == i && break
            h[m], h[i] = h[i], h[m]; i = m
        end
    end
    top
end

# For every source node, the length of the shortest path to another source
# (`Inf` when it reaches none). One multi-source search that keeps the two
# nearest distinct sources of every node.
function _nearest_other_source(n::Int, adj::Vector{Vector{Tuple{Int,Float64}}}, sources::Vector{Int})
    best = [Tuple{Float64,Int}[] for _ in 1:n]
    heap = Tuple{Float64,Int,Int}[]
    for s in sources
        _heap_push!(heap, (0.0, s, s))
    end
    while !isempty(heap)
        d, v, s = _heap_pop!(heap)
        labels = best[v]
        (length(labels) >= 2 || any(l -> l[2] == s, labels)) && continue
        push!(labels, (d, s))
        for (w, len) in adj[v]
            lw = best[w]
            (length(lw) >= 2 || any(l -> l[2] == s, lw)) && continue
            _heap_push!(heap, (d + len, w, s))
        end
    end
    out = Dict{Int,Float64}()
    for s in sources
        other = [l[1] for l in best[s] if l[2] != s]
        out[s] = isempty(other) ? Inf : minimum(other)
    end
    out
end

# Rated apparent power of a device, as far as its record states one.
function _device_weight(kind, c)
    num(v) = v isa Real ? abs(Float64(v)) :
             v isa AbstractVector && all(x -> x isa Real, v) ? sum(abs ∘ Float64, v; init=0.0) : 0.0
    w = kind == "load" ? hypot(num(get(c, "p_nom", 0.0)), num(get(c, "q_nom", 0.0))) :
        max(num(get(c, "s_max", 0.0)), num(get(c, "p_max", 0.0)))
    isfinite(w) ? w : 0.0
end

# The share of a unit return current that leaves a conductor section through
# earth. Devices on the section inject in proportion to their rating, the
# infeed terminals withdraw the same total, and the section is solved as a
# network of conductor self-impedances and earth ties. Returns the share, the
# earth current of each tie per unit of injected current, and a status. The
# share is half the sum of the tie-current magnitudes: the current that enters
# earth equals the current that leaves it.
function _earth_return_share(nodes::Vector{_EarthNode}, edges, ties, inject::Dict{_EarthNode,Float64},
                             withdraw::Set{_EarthNode})
    # Zero-impedance conductors join their end nodes into one electrical node.
    ds = _DisjointSets(nodes)
    for e in edges
        iszero(e.z) && _ds_union!(ds, e.a, e.b)
    end
    idx = Dict{_EarthNode,Int}()
    for v in nodes
        r = _ds_find!(ds, v)
        haskey(idx, r) || (idx[r] = length(idx) + 1)
    end
    at(v) = idx[_ds_find!(ds, v)]
    n = length(idx)
    perfect = falses(n); yearth = zeros(ComplexF64, n)
    for (v, t) in ties
        t["perfect"] ? (perfect[at(v)] = true) : (yearth[at(v)] += t["y"])
    end
    cur = zeros(ComplexF64, n)
    total = sum(values(inject); init=0.0)
    total > 0 && !isempty(withdraw) || return (nothing, Dict{_EarthNode,Float64}(), "no_return_path")
    for (v, w) in inject
        cur[at(v)] += w / total
    end
    for v in withdraw
        cur[at(v)] -= 1 / length(withdraw)
    end
    I = Int[]; J = Int[]; V = ComplexF64[]
    for e in edges
        iszero(e.z) && continue
        a = at(e.a); b = at(e.b); a == b && continue
        y = inv(e.z)
        append!(I, (a, b, a, b)); append!(J, (a, b, b, a)); append!(V, (y, y, -y, -y))
    end
    Y = sparse(I, J, V, n, n)
    free = findall(!, perfect)
    volt = zeros(ComplexF64, n)
    if !isempty(free)
        nf = length(free)
        A = Y[free, free] + sparse(1:nf, 1:nf, yearth[free], nf, nf)
        sol = try
            A \ cur[free]
        catch err
            err isa LinearAlgebra.SingularException || rethrow()
            return (nothing, Dict{_EarthNode,Float64}(), "singular")
        end
        all(isfinite, sol) || return (nothing, Dict{_EarthNode,Float64}(), "singular")
        volt[free] = sol
    end
    # Current into earth at each electrical node: through the finite tie, or,
    # at a perfectly earthed node, whatever the conductors and devices deliver.
    into_earth = yearth .* volt
    delivered = cur .- Y * volt
    for k in 1:n
        perfect[k] && (into_earth[k] = delivered[k])
    end
    share = sum(abs, into_earth) / 2
    n_perfect_at = zeros(Int, n)
    for (v, t) in ties
        t["perfect"] && (n_perfect_at[at(v)] += 1)
    end
    per_tie = Dict{_EarthNode,Float64}()
    for (v, t) in ties
        k = at(v)
        # Ties that share an electrical node share its current by admittance.
        if t["perfect"]
            per_tie[v] = abs(into_earth[k]) / n_perfect_at[k]
        elseif !perfect[k]
            per_tie[v] = abs(t["y"] * volt[k])
        else
            per_tie[v] = 0.0
        end
    end
    (share, per_tie, "assessed")
end

_finite_or_nothing(x) = x isa Real && isfinite(x) ? Float64(x) : nothing

"""
    _earth_points(net, voltage_levels) -> Dict

Describe every terminal the case ties to the ground reference. `points` holds
one record per (bus, terminal); `sections` one per conductor section that
reaches an earth; `by_role` the spread of finite impedances per role.

A point's `role` is read from what is connected at its terminal: `source`,
`transformer`, `customer` (a load, generator or IBR), otherwise `network`.
Its `regime` is `multi` when its conductor section reaches another earth
point, `earth_return` when it does not but another section of the same
galvanic island is earthed (devices then drive current through earth, as in a
single-wire earth-return system), and `single` otherwise. Metrics that cannot
be computed are `nothing`.
"""
function _earth_points(net::Dict{String,Any}, vl::AbstractDict)::Dict{String,Any}
    out = Dict{String,Any}("status" => "assessed", "points" => Dict{String,Any}[],
        "sections" => Dict{String,Any}[], "by_role" => Dict{String,Any}(),
        "n_unassessed_terminals" => 0, "profile" => nothing)
    roles = _index_roles(net)
    if roles === nothing
        out["status"] = "indeterminate"
        return out
    end
    ties = _earth_ties(net)
    out["n_unassessed_terminals"] = length(_unassessed_earthing_terminals(net))
    isempty(ties) && return out
    vmap = get(vl, "bus_voltage_map", Dict())
    nominal(b) = (v = get(vmap, b, nothing); v isa Real && isfinite(v) && v > 0 ? Float64(v) : NaN)

    # --- conductor sections ---
    edges = _conductor_edges(net)
    ds = _DisjointSets{_EarthNode}()
    for e in edges
        _ds_union!(ds, e.a, e.b)
    end
    tie_keys = sort!(collect(keys(ties)))
    section_of = Dict{_EarthNode,_EarthNode}(k => _ds_find!(ds, k) for k in tie_keys)
    roots = unique!([section_of[k] for k in tie_keys])
    wanted = Set(roots)
    sec_nodes = Dict{_EarthNode,Vector{_EarthNode}}(r => _EarthNode[] for r in roots)
    for v in keys(ds.parent)
        r = _ds_find!(ds, v)
        r in wanted && push!(sec_nodes[r], v)
    end
    sec_edges = Dict{_EarthNode,Vector{eltype(edges)}}(r => eltype(edges)[] for r in roots)
    for e in edges
        r = _ds_find!(ds, e.a)
        r in wanted && push!(sec_edges[r], e)
    end
    sec_ties = Dict{_EarthNode,Vector{_EarthNode}}(r => _EarthNode[] for r in roots)
    for k in tie_keys
        push!(sec_ties[section_of[k]], k)
    end

    # --- what is connected at each terminal ---
    kinds_at = Dict{_EarthNode,Set{String}}()
    mark(b, t, kind) = push!(get!(kinds_at, (String(b), String(t)), Set{String}()), kind)
    inject = Dict{_EarthNode,Float64}()
    for kind in ("load", "generator", "ibr")
        coll = get(net, kind, Dict())
        coll isa AbstractDict || continue
        for (_, c) in coll
            c isa AbstractDict || continue
            b = get(c, "bus", nothing); tm = get(c, "terminal_map", nothing)
            b isa AbstractString && _index_strings(tm) || continue
            w = _device_weight(kind, c)
            for t in tm
                mark(b, t, "customer")
                key = (String(b), t)
                inject[key] = get(inject, key, 0.0) + w
            end
        end
    end
    for (_, vs) in get(net, "voltage_source", Dict())
        vs isa AbstractDict || continue
        b = get(vs, "bus", nothing); b isa AbstractString || continue
        # A source pins its bus: every terminal of that bus is at the infeed.
        bus = get(get(net, "bus", Dict()), b, nothing)
        names = bus isa AbstractDict ? get(bus, "terminal_names", String[]) : String[]
        _index_strings(names) || continue
        for t in names
            mark(b, t, "source")
        end
    end
    # Transformer endpoints: the lower-voltage side of a unit feeds its island;
    # the higher-voltage side draws from it like a load of the unit's rating.
    island_of = Dict{String,Int}()
    for (k, isl) in enumerate(_galvanic_islands(net)), b in isl
        island_of[b] = k
    end
    rating = Dict{Int,Tuple{Float64,Float64,String}}()   # island => (VA, A, transformer id)
    for record in _connection_records(net)
        record.kind == "transformer" || continue
        c = record.component
        c isa AbstractDict || continue
        eps = [e for e in _connection_endpoints(record)
               if e.bus isa AbstractString && _index_strings(e.map)]
        isempty(eps) && continue
        s = get(c, "s_rating", nothing)
        s = s isa Real && isfinite(s) && s > 0 ? Float64(s) : NaN
        vs = [nominal(e.bus) for e in eps]
        vmax = maximum(v -> isnan(v) ? -Inf : v, vs)
        lower(v) = !isnan(v) && isfinite(vmax) && v < vmax * (1 - 1e-6)
        # A regulator or 1:1 unit joins two parts of one level: it neither
        # feeds the section nor loads it.
        steps = any(lower, vs)
        for (e, v) in zip(eps, vs)
            infeed = lower(v)
            for t in e.map
                mark(e.bus, t, "transformer")
                infeed && mark(e.bus, t, "infeed")
                if steps && !infeed && !isnan(s)
                    key = (String(e.bus), t)
                    inject[key] = get(inject, key, 0.0) + s
                end
            end
            infeed && !isnan(s) || continue
            nph = count(in(roles.phase), e.map)
            nph > 0 || continue
            k = get(island_of, e.bus, 0); k > 0 || continue
            s > get(rating, k, (0.0, 0.0, ""))[1] &&
                (rating[k] = (s, s / (nph * v), String(record.id)))
        end
    end

    # --- line capacitance to earth, per galvanic island ---
    charging_b = Dict{Int,Float64}()
    linecodes = get(net, "linecode", Dict())
    linecodes isa AbstractDict || (linecodes = Dict{String,Any}())
    for (_, c) in get(net, "line", Dict())
        c isa Dict{String,Any} || continue
        f = get(c, "bus_from", nothing); tf = get(c, "terminal_map_from", nothing)
        f isa AbstractString && _index_strings(tf) || continue
        k = get(island_of, f, 0); k > 0 || continue
        Yfr, Yto = try
            _line_shunt_complex(c, linecodes)
        catch err
            err isa ArgumentError || err isa MethodError || err isa BoundsError || rethrow()
            (nothing, nothing)
        end
        for Y in (Yfr, Yto)
            Y === nothing && continue
            # Phase conductors only: their row sums are the admittance to
            # earth that a common shift of the phase voltages sees (3ωC0).
            m = min(length(tf), size(Y, 1))
            b = sum((imag(Y[i, j]) for i in 1:m if tf[i] in roles.phase for j in 1:m); init=0.0)
            isfinite(b) && (charging_b[k] = get(charging_b, k, 0.0) + b)
        end
    end

    # --- per section: nearest other earth, and the earth-return share ---
    path_to_other = Dict{_EarthNode,Float64}()
    unit_share = Dict{_EarthNode,Float64}()
    sections = Dict{String,Any}[]
    sec_index = Dict{_EarthNode,Int}()
    for r in roots
        nodes = sort!(sec_nodes[r]); es = sec_edges[r]
        isempty(nodes) && (nodes = [r])
        local_ties = Dict(k => ties[k] for k in sec_ties[r])
        complete = all(e -> e.known, es)
        idx = Dict(v => i for (i, v) in enumerate(nodes))
        if complete
            adj = [Tuple{Int,Float64}[] for _ in nodes]
            for e in es
                a = idx[e.a]; b = idx[e.b]; len = abs(e.z)
                push!(adj[a], (b, len)); push!(adj[b], (a, len))
            end
            near = _nearest_other_source(length(nodes), adj, [idx[k] for k in keys(local_ties)])
            for k in keys(local_ties)
                path_to_other[k] = near[idx[k]]
            end
        end
        share = nothing; share_status = length(local_ties) < 2 ? "single_earth" :
            complete ? "assessed" : "impedance_unknown"
        if share_status == "assessed"
            inj = Dict(v => inject[v] for v in nodes if haskey(inject, v) &&
                       !("source" in get(kinds_at, v, Set{String}()) ||
                         "infeed" in get(kinds_at, v, Set{String}())))
            # With no rating on any device, every connected device counts once.
            all(iszero, values(inj)) && (inj = Dict(k => 1.0 for k in keys(inj)))
            wd = Set(v for v in nodes if "source" in get(kinds_at, v, Set{String}()) ||
                     "infeed" in get(kinds_at, v, Set{String}()))
            share, per_tie, share_status = _earth_return_share(nodes, es, local_ties, inj, wd)
            for (k, v) in per_tie
                unit_share[k] = v
            end
        end
        sbuses = sort!(unique!([v[1] for v in nodes]))
        levels = sort!(unique!([round(v; sigdigits=6) for v in nominal.(sbuses) if !isnan(v)]))
        n_perfect = count(t -> t["perfect"], values(local_ties))
        # Every earth of the section in parallel, as seen from the conductor
        # when its own impedance is neglected.
        parallel = n_perfect > 0 ? 0.0 :
            _finite_or_nothing(inv(abs(sum(t["y"] for t in values(local_ties)))))
        push!(sections, Dict{String,Any}(
            "id" => length(sections) + 1,
            "buses" => sbuses, "n_buses" => length(sbuses), "n_nodes" => length(nodes),
            "n_earth_points" => length(local_ties), "n_perfect" => n_perfect,
            "regime" => length(local_ties) >= 2 ? "multi" : "single",
            "nominal_v_levels" => levels, "bonded_across_levels" => length(levels) > 1,
            "impedance_complete" => complete,
            "parallel_earth_ohm" => parallel,
            "earth_return_share" => share, "earth_return_status" => share_status))
        sec_index[r] = length(sections)
    end
    out["sections"] = sections

    # --- per point ---
    term_role(t) = t in roles.neutral ? "neutral" : t in roles.phase ? "phase" :
                   t in roles.earth ? "earth" : "unknown"
    # Earth points of other conductor sections in the same galvanic island are
    # joined to this one through devices: the earth then carries their current.
    island_points = Dict{Int,Int}()
    for key in tie_keys
        k = get(island_of, key[1], 0)
        island_points[k] = get(island_points, k, 0) + 1
    end
    for key in tie_keys
        t = ties[key]; bus, term = key
        sec = sections[sec_index[section_of[key]]]
        kinds = get(kinds_at, key, Set{String}())
        any(s -> s["kind"] == "transformer", t["sources"]) && (kinds = union(kinds, ["transformer"]))
        any(s -> s["kind"] == "voltage_source", t["sources"]) && (kinds = union(kinds, ["source"]))
        role = "source" in kinds ? "source" : "transformer" in kinds ? "transformer" :
               "customer" in kinds ? "customer" : "network"
        u0 = nominal(bus)
        isnan(u0) && !isempty(sec["nominal_v_levels"]) && (u0 = maximum(sec["nominal_v_levels"]))
        n_island = get(island_points, get(island_of, bus, 0), 1)
        regime = sec["regime"] == "multi" ? "multi" : n_island > 1 ? "earth_return" : "single"
        p = Dict{String,Any}("bus" => bus, "terminal" => term, "terminal_role" => term_role(term),
            "kind" => t["perfect"] ? "perfect" : "finite", "role" => role,
            "sources" => t["sources"], "section" => sec["id"], "regime" => regime,
            "n_section_earth_points" => sec["n_earth_points"],
            "n_island_earth_points" => n_island,
            "nominal_v" => _finite_or_nothing(u0))
        for k in ("r_ohm", "x_ohm", "impedance_ohm", "nominal_tie_current_a", "nominal_tie_current_ratio",
                  "reference_rating_va", "reference_transformer", "nearest_earth_path_ohm",
                  "conductor_ratio", "charging_current_a", "charging_ratio",
                  "unit_return_current_share")
            p[k] = nothing
        end
        p["unit_return_current_share"] = _finite_or_nothing(get(unit_share, key, nothing))
        path = get(path_to_other, key, nothing)
        p["nearest_earth_path_ohm"] = _finite_or_nothing(path)
        k = get(island_of, bus, 0)
        bsum = get(charging_b, k, 0.0)
        isnan(u0) || (p["charging_current_a"] = _finite_or_nothing(u0 * bsum))
        if t["perfect"]
            p["r_ohm"] = 0.0; p["x_ohm"] = 0.0; p["impedance_ohm"] = 0.0
        else
            z = inv(t["y"]); zabs = abs(z)
            p["r_ohm"] = real(z); p["x_ohm"] = imag(z); p["impedance_ohm"] = zabs
            path isa Real && isfinite(path) && path > 0 && (p["conductor_ratio"] = zabs / path)
            p["charging_ratio"] = _finite_or_nothing(bsum * zabs)
            if !isnan(u0)
                p["nominal_tie_current_a"] = u0 / zabs
                ref = get(rating, k, nothing)
                if ref !== nothing
                    p["reference_rating_va"] = ref[1]; p["reference_transformer"] = ref[3]
                    p["nominal_tie_current_ratio"] = _finite_or_nothing(u0 / zabs / ref[2])
                end
            end
        end
        push!(out["points"], p)
    end

    # --- spread of the finite impedances per role ---
    # A one-terminal shunt on a phase conductor (a single-phase capacitor) is a
    # point, but not an earthing electrode: it is left out of the spread.
    for role in ("source", "transformer", "customer", "network")
        zs = sort!([p["impedance_ohm"] for p in out["points"]
                    if p["role"] == role && p["kind"] == "finite" && p["terminal_role"] != "phase"])
        isempty(zs) && continue
        out["by_role"][role] = Dict{String,Any}("n" => length(zs),
            "n_distinct" => length(unique(round.(zs; sigdigits=6))),
            "min_ohm" => first(zs), "max_ohm" => last(zs))
    end
    out
end

# ---------------------------------------------------------------------------
# Findings on the size of an earth tie
# ---------------------------------------------------------------------------

# At most this many example points are listed in a Finding; `n` gives the total.
const _EARTH_FINDING_EXAMPLES = 20

_earth_point_label(p) = "$(p["bus"]).$(p["terminal"])"
function _earth_point_evidence(p, keys...)
    d = Dict{String,Any}("bus" => p["bus"], "terminal" => p["terminal"], "role" => p["role"],
        "impedance_ohm" => p["impedance_ohm"])
    for k in keys
        d[k] = p[k]
    end
    d
end
function _earth_examples(points)
    shown = first(points, _EARTH_FINDING_EXAMPLES)
    labels = join((_earth_point_label(p) for p in first(points, 5)), ", ")
    length(points) > 5 && (labels *= ", …")
    (shown, labels)
end

"""
    _check_earth_magnitudes!(findings, net, ep; cfg) -> Dict

Raise the Findings that judge the size of a finite earth tie, from the
`earth_points` record `ep`. Every test is on a dimensionless measure, so one
threshold serves every voltage level and wiring system. Returns the points
each Finding names, keyed by code.
"""
function _check_earth_magnitudes!(findings::Vector{Finding}, net::Dict{String,Any},
                                  ep::AbstractDict; cfg::AbstractDict=_earthing_cfg())
    hits = Dict{String,Any}()
    ep["status"] == "assessed" || return hits
    finite = [p for p in ep["points"] if p["kind"] == "finite"]
    isempty(finite) && return hits
    num(key) = Float64(cfg[key])
    island_of = Dict{String,Int}()
    for (k, isl) in enumerate(_galvanic_islands(net)), b in isl
        island_of[b] = k
    end
    by_island = Dict{Int,Vector{Any}}()
    for p in ep["points"]
        push!(get!(by_island, get(island_of, p["bus"], 0), Any[]), p)
    end
    # Every node any element ties to the reference, as the integrity check
    # reads it: line capacitance and coils written against earth included.
    earthed = _shared_reference_evidence(net).earthed
    earthed_in = Dict{Int,Set{_EarthNode}}()
    for n in earthed
        push!(get!(earthed_in, get(island_of, n[1], 0), Set{_EarthNode}()), n)
    end
    # An ideal voltage source fixes the voltages of its island to earth: no
    # earth tie there is weak, and none can resonate with the capacitance.
    source_islands = Set{Int}()
    for (_, vs) in get(net, "voltage_source", Dict())
        vs isa AbstractDict || continue
        b = get(vs, "bus", nothing)
        b isa AbstractString && push!(source_islands, get(island_of, b, 0))
    end
    firm_islands = Set(k for (k, pts) in by_island if any(p -> p["kind"] == "perfect", pts))
    # A capacitor from a conductor to earth is part of the island's capacitance
    # to earth, not one of the ties that hold the island against it.
    capacitive(p) = p["kind"] == "finite" && p["x_ohm"] < 0 && -p["x_ohm"] >= abs(p["r_ohm"])

    # --- near-solid: a finite tie that acts as a perfect one ---
    # Judged against the conductor it parallels. No test against a rating or
    # the nominal voltage is used: electrode impedances do not scale with the
    # voltage level, so an ordinary 10 Ω electrode at medium voltage has a
    # nominal tie current far above the rating of a small transformer.
    cr_min = num("near_solid_conductor_ratio")
    near = [p for p in finite if p["conductor_ratio"] !== nothing && p["conductor_ratio"] < cr_min]
    if !isempty(near)
        shown, labels = _earth_examples(near)
        push!(findings, Finding(WARNING, "W.PROV.EARTH_NEAR_SOLID", :provenance, :network, nothing,
            "$(length(near)) finite earth tie(s) are so small that they act as perfect grounds " *
            "($labels): the impedance is below $(cr_min) of the conductor path to the nearest " *
            "other earth, so return current leaves the conductor for earth. Check the unit " *
            "(siemens or ohm, per-unit or ohm); where zero voltage is intended, declare " *
            "`perfectly_grounded_terminals` instead.",
            Dict{String,Any}("n" => length(near),
                "points" => [_earth_point_evidence(p, "conductor_ratio", "nearest_earth_path_ohm")
                             for p in shown],
                "thresholds" => Dict("near_solid_conductor_ratio" => cr_min))))
        hits["W.PROV.EARTH_NEAR_SOLID"] = near
    end

    # --- weak reference: the island's earth ties carry less than its capacitance ---
    chg_max = num("weak_reference_charging_ratio"); fr_min = num("weak_reference_rating_fraction")
    weak = Dict{String,Any}[]
    for k in sort!(collect(keys(by_island)))
        k > 0 && !(k in source_islands) && !(k in firm_islands) || continue
        pts = [p for p in by_island[k] if !capacitive(p)]
        isempty(pts) && continue
        # Parallel ties: their nominal tie currents add.
        y_total = sum(1 / p["impedance_ohm"] for p in pts)
        b_line = maximum(p -> something(p["charging_ratio"], 0.0) / p["impedance_ohm"], pts)
        b_total = b_line + sum((1 / p["impedance_ohm"] for p in by_island[k] if capacitive(p)); init=0.0)
        charging = b_total / y_total
        ratios = [p["nominal_tie_current_ratio"] for p in pts]
        others = setdiff(get(earthed_in, k, Set{_EarthNode}()),
                         Set((p["bus"], p["terminal"]) for p in by_island[k]))
        basis = if b_total > 0 && charging > chg_max
            "charging_current"
        elseif b_total == 0 && isempty(others) && all(!isnothing, ratios) && sum(ratios) < fr_min
            "rated_current"
        else
            nothing
        end
        basis === nothing && continue
        push!(weak, Dict{String,Any}("basis" => basis, "charging_ratio" => charging,
            "rating_fraction" => all(!isnothing, ratios) ? sum(ratios) : nothing,
            "points" => [_earth_point_evidence(p, "nominal_tie_current_a") for p in pts]))
    end
    if !isempty(weak)
        labels = join((_earth_point_label(first(w["points"])) for w in first(weak, 5)), ", ")
        push!(findings, Finding(WARNING, "W.PROV.EARTH_WEAK_REFERENCE", :provenance, :network, nothing,
            "$(length(weak)) island(s) are referenced only through earth ties too large to " *
            "set their voltage to earth (at $labels): the ties carry less current than the " *
            "island's line capacitance, or less than $(fr_min) of the infeed transformer's " *
            "rated current. The island is close to unearthed and its voltages to earth are " *
            "sensitive to small changes. Check the unit; if the system is meant to be " *
            "unearthed, this is expected.",
            Dict{String,Any}("n" => length(weak), "islands" => first(weak, _EARTH_FINDING_EXAMPLES),
                "thresholds" => Dict("weak_reference_charging_ratio" => chg_max,
                                     "weak_reference_rating_fraction" => fr_min))))
        hits["W.PROV.EARTH_WEAK_REFERENCE"] = weak
    end

    # --- earth carries a large share of the return current ---
    share_max = num("dominant_return_share")
    # A section whose earths are all perfect has no electrode value to check.
    dominant = [s for s in ep["sections"]
                if s["earth_return_share"] !== nothing && s["earth_return_share"] > share_max &&
                   s["n_perfect"] < s["n_earth_points"]]
    if !isempty(dominant)
        worst = maximum(s -> s["earth_return_share"], dominant)
        push!(findings, Finding(INFO, "I.PROV.EARTH_RETURN_DOMINANT", :provenance, :network, nothing,
            "In $(length(dominant)) multi-earthed conductor section(s), more than " *
            "$(round(100 * share_max; digits=1)) % of a unit return current leaves the " *
            "conductor through earth (largest share $(round(100 * worst; digits=1)) %). The " *
            "earth ties, not the conductor, then set the return path. That is intended for a " *
            "model with an earthed neutral at every bus and can be genuine on a long " *
            "multi-grounded overhead feeder; in a short cable section with customer " *
            "electrodes, check the electrode values. The measure leaves out mutual coupling " *
            "and so overstates the share on coupled lines.",
            Dict{String,Any}("n" => length(dominant),
                "sections" => [Dict{String,Any}("id" => s["id"], "n_buses" => s["n_buses"],
                    "n_earth_points" => s["n_earth_points"],
                    "earth_return_share" => s["earth_return_share"],
                    "buses" => first(s["buses"], _EARTH_FINDING_EXAMPLES))
                    for s in first(dominant, _EARTH_FINDING_EXAMPLES)],
                "method" => "unit return current weighted by device rating; conductor self-impedance only",
                "thresholds" => Dict("dominant_return_share" => share_max))))
        hits["I.PROV.EARTH_RETURN_DOMINANT"] = dominant
    end

    # --- reactance of a neutral tie: capacitive, or tuned to the capacitance ---
    capacitive = [p for p in finite if p["terminal_role"] == "neutral" &&
                  p["x_ohm"] < -0.01 * p["impedance_ohm"]]
    if !isempty(capacitive)
        shown, labels = _earth_examples(capacitive)
        push!(findings, Finding(INFO, "I.PROV.EARTH_NEUTRAL_CAPACITIVE", :provenance, :network, nothing,
            "$(length(capacitive)) neutral earth tie(s) have a capacitive reactance ($labels). " *
            "An earthing reactor or arc-suppression coil is inductive; a negative " *
            "`x_neutral_*` or a positive shunt `B` on a neutral is usually a sign error.",
            Dict{String,Any}("n" => length(capacitive),
                "points" => [_earth_point_evidence(p, "r_ohm", "x_ohm") for p in shown])))
        hits["I.PROV.EARTH_NEUTRAL_CAPACITIVE"] = capacitive
    end
    band = num("resonance_band")
    resonant = Any[]
    for p in finite
        k = get(island_of, p["bus"], 0)
        (k in source_islands || k in firm_islands) && continue
        p["charging_ratio"] === nothing && continue
        x = p["x_ohm"]; b = p["charging_ratio"] / p["impedance_ohm"]
        x > 0 && x >= abs(p["r_ohm"]) && b > 0 || continue
        1 / band <= x * b <= band && push!(resonant, p)
    end
    if !isempty(resonant)
        shown, labels = _earth_examples(resonant)
        push!(findings, Finding(INFO, "I.PROV.EARTH_NEAR_RESONANT", :provenance, :network, nothing,
            "$(length(resonant)) inductive earth tie(s) are tuned to within a factor $(band) of " *
            "the island's line capacitance ($labels), as an arc-suppression coil is. Voltages " *
            "to earth in such an island are sensitive to the line capacitance data and to " *
            "unbalance.",
            Dict{String,Any}("n" => length(resonant),
                "points" => [merge(_earth_point_evidence(p, "r_ohm", "x_ohm", "charging_ratio"),
                    Dict{String,Any}("tuning" => p["x_ohm"] * p["charging_ratio"] / p["impedance_ohm"]))
                    for p in shown],
                "thresholds" => Dict("resonance_band" => band))))
        hits["I.PROV.EARTH_NEAR_RESONANT"] = resonant
    end

    # --- the value has no effect: the island's only tie to the reference ---
    no_effect = [p for p in finite if p["regime"] == "single" &&
             get(earthed_in, get(island_of, p["bus"], 0), Set{_EarthNode}()) ==
                 Set([(p["bus"], p["terminal"])])]
    if !isempty(no_effect)
        shown, labels = _earth_examples(no_effect)
        push!(findings, Finding(INFO, "I.PROV.EARTH_VALUE_NO_EFFECT", :provenance, :network, nothing,
            "$(length(no_effect)) finite earth tie(s) are the only tie to the reference in their " *
            "island ($labels). No current can return through a single earth, so the " *
            "impedance value does not change a power-flow or OPF solution; it matters once " *
            "a second earth path is added.",
            Dict{String,Any}("n" => length(no_effect),
                "points" => [_earth_point_evidence(p, "nominal_v") for p in shown])))
        hits["I.PROV.EARTH_VALUE_NO_EFFECT"] = no_effect
    end
    hits
end

# ---------------------------------------------------------------------------
# Opt-in design-practice profiles
# ---------------------------------------------------------------------------

const _EARTH_BAND_POINT_QUANTITIES = ("impedance_ohm", "r_ohm", "nominal_tie_current_a",
    "nominal_tie_current_ratio", "conductor_ratio")
const _EARTH_BAND_SECTION_QUANTITIES = ("parallel_earth_ohm", "earth_return_share")
const _EARTH_BAND_ROLES = ("any", "source", "transformer", "customer", "network")

# The bands of the selected profile, checked, or `nothing` when none is
# selected. Throws an `ArgumentError` that names the offending key.
function _earthing_profile(cfg::AbstractDict)
    name = get(cfg, "profile", "")
    name isa AbstractString || throw(ArgumentError(
        "invalid BMOPFTools configuration:\n  - `provenance.earthing.profile` must be a string, got $(repr(name))"))
    isempty(name) && return nothing
    profiles = get(cfg, "profiles", Dict{String,Any}())
    profile = profiles isa AbstractDict ? get(profiles, name, nothing) : nothing
    profile isa AbstractDict || throw(ArgumentError(
        "invalid BMOPFTools configuration:\n  - `provenance.earthing.profile` names " *
        "$(repr(name)), which is not a table of `provenance.earthing.profiles` " *
        "(available: $(join(sort!(collect(string.(keys(profiles)))), ", ")))"))
    raw = get(profile, "bands", nothing)
    path = "provenance.earthing.profiles.$name.bands"
    bad(k, why) = throw(ArgumentError("invalid BMOPFTools configuration:\n  - `$path[$k]` $why"))
    raw isa AbstractVector && !isempty(raw) || throw(ArgumentError(
        "invalid BMOPFTools configuration:\n  - `$path` must be a non-empty array of tables"))
    bands = NamedTuple[]
    for (k, b) in enumerate(raw)
        b isa AbstractDict || bad(k, "must be a table")
        extra = setdiff(string.(keys(b)), ("scope", "role", "terminal_role", "quantity", "allowed",
            "v_min", "v_max", "resistive_only", "source"))
        isempty(extra) || bad(k, "has unknown key(s) $(join(sort!(extra), ", "))")
        scope = get(b, "scope", "point")
        scope in ("point", "section") || bad(k, "`scope` must be \"point\" or \"section\"")
        quantity = get(b, "quantity", nothing)
        quantity in (scope == "point" ? _EARTH_BAND_POINT_QUANTITIES : _EARTH_BAND_SECTION_QUANTITIES) ||
            bad(k, "`quantity` $(repr(quantity)) is not a $scope quantity")
        role = get(b, "role", "any")
        role in _EARTH_BAND_ROLES || bad(k, "`role` must be one of $(join(_EARTH_BAND_ROLES, ", "))")
        scope == "section" && role != "any" && bad(k, "a section band has no `role`")
        tr = get(b, "terminal_role", "neutral")
        tr in ("any", "neutral", "phase") || bad(k, "`terminal_role` must be any, neutral or phase")
        allowed = get(b, "allowed", nothing)
        allowed isa AbstractVector && !isempty(allowed) &&
            all(r -> r isa AbstractVector && length(r) == 2 && all(x -> x isa Real && !isnan(x), r) &&
                     r[1] <= r[2], allowed) ||
            bad(k, "`allowed` must be a non-empty array of [min, max] pairs")
        vmin = get(b, "v_min", 0.0); vmax = get(b, "v_max", Inf)
        vmin isa Real && vmax isa Real && 0 <= vmin <= vmax || bad(k, "needs 0 <= `v_min` <= `v_max`")
        resistive = get(b, "resistive_only", false)
        resistive isa Bool || bad(k, "`resistive_only` must be true or false")
        src = get(b, "source", "")
        src isa AbstractString || bad(k, "`source` must be a string")
        push!(bands, (scope=String(scope), role=String(role), terminal_role=String(tr),
            quantity=String(quantity), allowed=[(Float64(r[1]), Float64(r[2])) for r in allowed],
            v_min=Float64(vmin), v_max=Float64(vmax), resistive_only=resistive, source=String(src)))
    end
    (name=String(name), bands=bands)
end

"""
    _check_earth_profile!(findings, ep; cfg) -> Vector

Compare the earth points with the bands of the design-practice profile named
by `provenance.earthing.profile`, and raise `I.PROV.EARTH_OUTSIDE_PROFILE` for
the values outside them. With no profile selected (the default) nothing is
compared. A band is a statement of one practice, cited in its `source`; a
value outside it is not a classification of the earthing system.

`ep["profile"]` records the selected profile, whether it was `applied` or
`not_assessed` (the earth points could not be read), and how many values lie
outside it, so that a comparison that did not run is not mistaken for one
that found nothing.
"""
function _check_earth_profile!(findings::Vector{Finding}, ep::AbstractDict;
                               cfg::AbstractDict=_earthing_cfg())
    profile = _earthing_profile(cfg)
    out = Dict{String,Any}[]
    profile === nothing && return out
    applied = ep["status"] == "assessed"
    ep["profile"] = Dict{String,Any}("name" => profile.name,
        "status" => applied ? "applied" : "not_assessed", "n_outside" => 0)
    applied || return out
    inside(v, allowed) = any(r -> r[1] <= v <= r[2], allowed)
    section_levels = Dict(s["id"] => s["nominal_v_levels"] for s in ep["sections"])
    for band in profile.bands
        ranges = [[r[1], r[2]] for r in band.allowed]
        if band.scope == "point"
            for p in ep["points"]
                p["kind"] == "finite" || continue
                band.role == "any" || p["role"] == band.role || continue
                band.terminal_role == "any" || p["terminal_role"] == band.terminal_role || continue
                u0 = p["nominal_v"]
                u0 !== nothing && band.v_min <= u0 <= band.v_max || continue
                band.resistive_only && abs(p["x_ohm"]) > abs(p["r_ohm"]) && continue
                v = p[band.quantity]
                v === nothing && continue
                inside(v, band.allowed) && continue
                push!(out, Dict{String,Any}("scope" => "point", "bus" => p["bus"],
                    "terminal" => p["terminal"], "role" => p["role"], "nominal_v" => u0,
                    "quantity" => band.quantity, "value" => v, "allowed" => ranges,
                    "source" => band.source))
            end
        else
            for s in ep["sections"]
                levels = section_levels[s["id"]]
                isempty(levels) && continue
                band.v_min <= maximum(levels) <= band.v_max || continue
                v = s[band.quantity]
                v === nothing && continue
                inside(v, band.allowed) && continue
                push!(out, Dict{String,Any}("scope" => "section", "section" => s["id"],
                    "buses" => first(s["buses"], _EARTH_FINDING_EXAMPLES), "n_buses" => s["n_buses"],
                    "nominal_v" => maximum(levels), "quantity" => band.quantity, "value" => v,
                    "allowed" => ranges, "source" => band.source))
            end
        end
    end
    isempty(out) && return out
    ep["profile"]["n_outside"] = length(out)
    label(d) = d["scope"] == "point" ? "$(d["bus"]).$(d["terminal"])" : "section $(d["section"])"
    labels = join((label(d) * " ($(d["quantity"]) = $(round(d["value"]; sigdigits=4)))"
                   for d in first(out, 5)), ", ")
    length(out) > 5 && (labels *= ", …")
    push!(findings, Finding(INFO, "I.PROV.EARTH_OUTSIDE_PROFILE", :provenance, :network, nothing,
        "$(length(out)) earth value(s) are outside the bands of the configured design-practice " *
        "profile `$(profile.name)`: $labels. Each band cites its source in the detail. Check " *
        "the value, or the choice of profile if the network follows another practice.",
        Dict{String,Any}("profile" => profile.name, "n" => length(out),
            "values" => first(out, _EARTH_FINDING_EXAMPLES))))
    out
end
