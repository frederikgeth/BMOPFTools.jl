"""
    operational_analysis(net, findings) -> Dict{String,Any}

Compute operational loading statistics:
- Total load and generation
- Load by voltage level and configuration
- Transformer utilization at nominal setpoints
- Line thermal headroom
- Generation/load ratio
"""
function operational_analysis(net::Dict{String,Any},
                               findings::Vector{Finding};
                               config::Dict=_DEFAULT_CONFIG)::Dict{String,Any}
    # A direct call builds whole-network indices once, as inside `analyze`.
    _analysis_memo_active() || return _with_analysis_memo(() -> operational_analysis(net, findings; config=config))
    result = Dict{String,Any}()

    # --- Total load ---
    loads = get(net, "load", Dict())
    total_p_w   = 0.0
    total_q_var = 0.0
    for (_, l) in loads
        total_p_w   += sum(Float64.(get(l, "p_nom", Float64[])))
        total_q_var += sum(Float64.(get(l, "q_nom", Float64[])))
    end
    total_s_va = hypot(total_p_w, total_q_var)
    total_pf   = total_s_va > 0 ? total_p_w / total_s_va : 1.0
    result["total_load"] = Dict{String,Any}(
        "p_w"   => total_p_w,
        "q_var" => total_q_var,
        "s_va"  => total_s_va,
        "pf"    => total_pf,
        "pf_lag_lead" => total_q_var >= 0 ? "lagging" : "leading"
    )

    # --- Total generation capacity ---
    gens = get(net, "generator", Dict())
    total_gen_p_cap = 0.0
    total_q_cap = 0.0
    for (_, g) in gens
        total_gen_p_cap += sum(Float64.(get(g, "p_max", Float64[])))
        total_q_cap += sum(Float64.(get(g, "q_max", Float64[])))
    end
    # IBRs (inverter-based resources) are local active-power capacity too.
    # STATCOM-type IBRs are reactive-only and do NOT reduce import (see
    # `_ibr_active_capacity`).
    total_ibr_p_cap = _ibr_active_capacity(net)
    total_p_cap = total_gen_p_cap + total_ibr_p_cap
    result["total_generation_capacity"] = Dict{String,Any}(
        "p_max_w"       => total_p_cap,
        "generator_p_w" => total_gen_p_cap,
        "ibr_p_w"       => total_ibr_p_cap,
        "q_max_var"     => total_q_cap
    )
    result["generation_load_ratio"] =
        total_p_w > 0 ? round(100.0 * total_p_cap / total_p_w, digits=1) : nothing

    # A feeder that declares no generator and no IBR at all is passive by
    # construction: importing everything is its definition, not a data finding.
    # The fact stays in the result; the warning is for a case that declares
    # local resources whose active capacity is nevertheless negligible.
    import_dependent = total_p_cap < total_p_w * 0.05
    has_local_resource = !isempty(gens) || !isempty(get(net, "ibr", Dict()))
    result["import_dependent"] = import_dependent
    result["passive_feeder"] = !has_local_resource
    if import_dependent && has_local_resource
        push!(findings, Finding(WARNING, "W.OPS.IMPORT_DEPENDENT", :operational, :network, nothing,
            "Network is heavily import-dependent: local generation capacity " *
            "($(round(total_p_cap/1e6, digits=2)) MW) is less than 5% of total load " *
            "($(round(total_p_w/1e6, digits=2)) MW).",
            nothing))
    end

    # --- Load by configuration ---
    cfg_p = Dict{String,Float64}()
    for (_, l) in loads
        cfg = string(get(l, "configuration", "UNKNOWN"))
        cfg_p[cfg] = get(cfg_p, cfg, 0.0) + sum(Float64.(get(l, "p_nom", Float64[])))
    end
    result["load_by_configuration"] = cfg_p

    result["winding_limit_coverage"] = _winding_limit_coverage(net, findings)

    # --- Transformer utilization ---
    xfmr = get(net, "transformer", Dict())
    xfmr_util = Dict{String,Any}[]

    for subtype in TRANSFORMER_SUBTYPES
        sub = get(xfmr, subtype, nothing)
        sub isa Dict || continue
        for (id, t) in sub
            t isa AbstractDict || continue
            rating = get(t, "s_rating", 0.0)
            _profile_finite(rating) || continue
            subtype == "n_winding" && _profile_nw_domain(net, get(t, "windings", nothing)) !== nothing && continue
            s_rating = Float64(rating)
            s_rating <= 0 && continue

            # Estimate loading: sum all loads downstream of this transformer.
            # Uses from/to buses that also cover the winding-list (n_winding)
            # shape, which has no bus_from/bus_to and was previously skipped.
            from_buses, to_buses = _xfmr_from_to_buses(subtype, t)
            (isempty(from_buses) || isempty(to_buses)) && continue
            s_load, upstream_reachable = _downstream_load(net, id, from_buses, to_buses)
            util_pct = round(100.0 * s_load / s_rating, digits=1)

            entry = Dict{String,Any}(
                "id"           => id,
                "subtype"      => subtype,
                "s_rating_va"  => s_rating,
                "s_load_va"    => s_load,
                "utilisation_pct" => util_pct,
                "estimate_status" => upstream_reachable ? "upper_bound" : "radial_component",
                "comparison_basis" => "nominal_demand_to_nameplate",
                "modeled_limit_compliance" => "unassessed"
            )
            push!(xfmr_util, entry)

            if util_pct > 90.0 && !upstream_reachable
                push!(findings, Finding(WARNING, "W.OPS.XFMR_OVERLOADED", :operational,
                    :transformer, id,
                    "Transformer '$id' has estimated nominal downstream demand at $(util_pct)% of its nameplate. " *
                    "Inspect load/rating bases and modeled winding limits; this is not solved thermal loading.",
                    Dict{String,Any}("id" => id, "utilisation_pct" => util_pct,
                        "comparison_basis" => "nominal_demand_to_nameplate",
                        "modeled_limit_compliance" => "unassessed")))
            end
        end
    end
    sort!(xfmr_util; by=u -> (u["subtype"], u["id"]))
    result["transformer_utilisation"] = xfmr_util

    # --- Line thermal coverage ---
    lines = get(net, "line", Dict())
    n_lines = length(lines)
    linecodes = get(net, "linecode", Dict())

    n_with_thermal = count(lines) do (_, l)
        lc_id = get(l, "linecode", nothing)
        lc = lc_id !== nothing ? get(linecodes, string(lc_id), Dict()) : Dict()
        haskey(l, "i_max") || haskey(l, "s_max") ||
        haskey(lc, "i_max") || haskey(lc, "s_max")
    end

    result["line_thermal_coverage"] = Dict{String,Any}(
        "n_lines"             => n_lines,
        "n_with_thermal_limit" => n_with_thermal,
        "n_unconstrained"     => n_lines - n_with_thermal,
        "pct_constrained"     => n_lines > 0 ?
            round(100.0 * n_with_thermal / n_lines, digits=1) : 0.0
    )
    if n_lines > 0 && n_with_thermal < n_lines
        push!(findings, Finding(WARNING, "W.OPS.LINE_UNCONSTRAINED", :operational, :line, nothing,
            "$(n_lines - n_with_thermal) of $n_lines lines have no thermal limit (i_max or s_max) — OPF thermal constraints will be missing.",
            Dict{String,Any}("n_unconstrained" => n_lines - n_with_thermal)))
    end

    # --- Unloaded phases per galvanic zone ---
    buses = get(net, "bus", Dict())
    zones = _galvanic_zones(net)
    unloaded_findings = Tuple{String,String,String}[]   # (zone_label, terminal, bus_list_hint)
    vsrc_buses = Set(string(get(vs, "bus", ""))
                     for (_, vs) in get(net, "voltage_source", Dict()))
    # Bucket loads by zone once instead of rescanning every load per zone.
    zones_of_bus = Dict{String,Vector{Int}}()
    for (k, zone) in enumerate(zones), b in zone
        push!(get!(() -> Int[], zones_of_bus, b), k)
    end
    loads_in = [Any[] for _ in zones]
    for (_, l) in loads, k in get(zones_of_bus, get(l, "bus", ""), Int[])
        push!(loads_in[k], l)
    end

    for (k, zone) in enumerate(zones)
        # Phase terminals present anywhere in this zone (exclude neutral)
        phase_present = Set{String}()
        for bid in zone
            b = get(buses, bid, Dict())
            nt = _neutral_terminal(b)
            for t in get(b, "terminal_names", String[])
                string(t) != nt && push!(phase_present, string(t))
            end
        end
        isempty(phase_present) && continue

        # Phase terminals actually connected to a load in this zone
        phase_loaded = Set{String}()
        for l in loads_in[k]
            nt_bus = _neutral_terminal(get(buses, get(l, "bus", ""), Dict()))
            for t in get(l, "terminal_map", [])
                string(t) != nt_bus && push!(phase_loaded, string(t))
            end
        end

        # Identify a label for this zone (source bus if present, else smallest bus name)
        zone_label = let src = intersect(zone, vsrc_buses)
            isempty(src) ? minimum(zone) : first(src)
        end

        # A zone that carries no load at all (an MV backbone whose customers
        # sit behind distribution transformers, a source stub) has nothing to
        # be unbalanced: every phase is trivially "unloaded" there.
        isempty(phase_loaded) && continue

        for t in sort(collect(setdiff(phase_present, phase_loaded)))
            push!(unloaded_findings, (zone_label, t, zone_label))
        end
    end

    if !isempty(unloaded_findings)
        for (zone_label, terminal, _) in unloaded_findings
            push!(findings, Finding(INFO, "I.OPS.UNLOADED_PHASE", :operational,
                :network, nothing,
                "Galvanic zone anchored at bus '$zone_label' has no load connected " *
                "to phase terminal '$terminal'.",
                Dict{String,Any}("zone_anchor" => zone_label, "terminal" => terminal)))
        end
    end
    result["unloaded_phase_findings"] = length(unloaded_findings)

    # --- Electrical-length plausibility per galvanic zone ---
    result["feeder_length"] = _feeder_length_check(net, zones, findings, config)

    result
end

"""
    _ibr_active_capacity(net) -> Float64

Total local active-power capability (W) contributed by `ibr`
(inverter-based-resource) objects. Prefers the explicit active-power ceiling
(`p_max`, else `p_avail`), falling back to the apparent-power rating (`s_max`).

STATCOM-type IBRs (`prime_mover` ∈ {"STATCOM", "DSTATCOM"}) are shunt reactive
compensators with no active-power source: even DC-link-coupled STATCOMs only
*circulate* active power between phases (net P = 0), so none of them reduce grid
import. They are excluded — regardless of any explicit/derived p_max/s_max —
so an s_max fallback never mistakes a reactive rating for real generation.
"""
function _ibr_active_capacity(net::Dict{String,Any})::Float64
    total = 0.0
    for (_, inv) in get(net, "ibr", Dict())
        inv isa Dict || continue
        get(inv, "prime_mover", nothing) in ("STATCOM", "DSTATCOM") && continue
        for key in ("p_max", "p_avail", "s_max")
            v = get(inv, key, nothing)
            v === nothing && continue
            total += sum(Float64.(v isa AbstractVector ? v : [v]))
            break
        end
    end
    total
end

"""
Sum apparent power of all loads electrically downstream of a transformer.

Method: build the bus adjacency from lines, closed switches, and all
transformers *except* the one under analysis, then BFS from the `to_buses`.
Every bus reached without crossing the excluded transformer is downstream
only if the removed transformer separates its from and to sides. If a
parallel path reaches a `from` bus, the resulting figure is an upper bound;
it cannot support `W.OPS.XFMR_OVERLOADED`. `from_buses`/`to_buses` are vectors so the
winding-list (`n_winding`) shape — winding 1 upstream, all other windings
downstream — is handled alongside the two-bus shape. Neutral-only lines and
switches (see `_neutral_only_branch`), such as a neutral bond beside the
transformer, deliver no load and are not parallel supply paths.
"""
function _downstream_load(net::Dict{String,Any}, xfmr_id::String,
                           from_buses::Vector{String}, to_buses::Vector{String})::Tuple{Float64,Bool}
    graph = _memoized(() -> _downstream_graph(net), :downstream_graph, net)

    # Shortcut for a two-bus transformer whose excluded edges all join its
    # from bus f and to bus t: once the traversal from t reaches f, removing
    # the transformer leaves t's whole component connected (a path through an
    # f–t edge can resume from f or t), so the downstream set is that
    # component minus f. This avoids flooding the network once per transformer
    # when a parallel path exists (e.g. sibling legs through a star bus).
    shortcut = length(from_buses) == 1 && length(to_buses) == 1 &&
        from_buses[1] != to_buses[1] &&
        get(graph.owner_pairs, xfmr_id, nothing) == Set([minmax(from_buses[1], to_buses[1])])

    # BFS from all to-side buses, never crossing an edge of a transformer with
    # the id under analysis (in any subtype).
    downstream = Set{String}(to_buses)
    queue = copy(to_buses)
    head = 1
    while head <= length(queue)
        b = queue[head]; head += 1
        for (nb, owner) in get(graph.adj, b, graph.no_edges)
            graph.work[] += 1
            owner == xfmr_id && continue
            nb in downstream && continue
            shortcut && nb == from_buses[1] &&
                return _component_load(graph, to_buses[1], from_buses[1]), true
            push!(downstream, nb)
            push!(queue, nb)
        end
    end
    upstream_reachable = any(b -> b in downstream, from_buses)
    # A from (upstream) bus reached via a meshed parallel path is not downstream.
    setdiff!(downstream, Set(from_buses))

    # Sum apparent power of loads at downstream buses, in the loads' iteration
    # order so the floating-point sum does not depend on the traversal.
    picked = Int[]
    for b in downstream
        append!(picked, get(graph.loads_at, b, graph.no_loads))
    end
    sort!(picked)
    graph.work[] += length(picked)
    s = 0.0
    for i in picked
        haskey(graph.load_error, i) && throw(graph.load_error[i])
        s += graph.load_s[i]
    end
    s, upstream_reachable
end

# Apparent power of every load in the component of `bus`, except loads at
# `excluded`, summed in the loads' iteration order. Cached per component when
# `excluded` carries no load (the usual case: a transformer's from bus), and
# per (component, excluded) otherwise, so repeated shortcuts do not rescan the
# component. A sum that raises is not cached and raises again on every call,
# as an uncached scan would.
function _component_load(graph, bus::String, excluded::String)::Float64
    c = graph.component_of[bus]
    key = haskey(graph.loads_at, excluded) ? (c, excluded) : (c, nothing)
    cached = get(graph.component_sums, key, nothing)
    cached === nothing || return cached
    s = 0.0
    for i in graph.component_loads[c]
        graph.work[] += 1
        graph.load_bus[i] == excluded && continue
        haskey(graph.load_error, i) && throw(graph.load_error[i])
        s += graph.load_s[i]
    end
    graph.component_sums[key] = s
end

# Bus adjacency over lines, closed switches and every transformer, built once
# per analysis run. Each edge records the id of the transformer that made it
# (`nothing` for lines and switches) so a traversal can exclude one transformer
# without rebuilding the graph. `loads_at` maps a bus to the positions of its
# loads in the load collection's iteration order; `load_s` is each load's
# apparent power.
function _downstream_graph(net::Dict{String,Any})
    Edge = Tuple{String,Union{Nothing,String}}
    adj = Dict{String,Vector{Edge}}()
    add!(a, b, owner) = (push!(get!(() -> Edge[], adj, a), (b, owner));
                         push!(get!(() -> Edge[], adj, b), (a, owner)))

    roles = _index_roles(net)
    for (_, l) in get(net, "line", Dict())
        _neutral_only_branch(l, roles) && continue
        f = get(l, "bus_from", nothing); t = get(l, "bus_to", nothing)
        (f isa AbstractString && t isa AbstractString) && add!(f, t, nothing)
    end
    for (_, sw) in get(net, "switch", Dict())
        get(sw, "open_switch", false) && continue
        _neutral_only_branch(sw, roles) && continue
        f = get(sw, "bus_from", nothing); t = get(sw, "bus_to", nothing)
        (f isa AbstractString && t isa AbstractString) && add!(f, t, nothing)
    end
    xfmr = get(net, "transformer", Dict())
    owner_pairs = Dict{String,Set{Tuple{String,String}}}()   # transformer id => bus pairs
    for subtype in TRANSFORMER_SUBTYPES
        sub = get(xfmr, subtype, nothing)
        sub isa Dict || continue
        for (oid, ot) in sub
            fb, tb = _xfmr_from_to_buses(subtype, ot)
            pairs = get!(() -> Set{Tuple{String,String}}(), owner_pairs, oid)
            for f in fb, t in tb
                add!(f, t, oid)          # connect every winding pair for traversal
                push!(pairs, minmax(f, t))
            end
        end
    end

    # A load whose P/Q cannot be summed raises only if it is ever counted,
    # as it did when loads were summed per transformer.
    loads_at = Dict{String,Vector{Int}}()
    load_s = Float64[]
    load_bus = Any[]
    load_error = Dict{Int,Any}()
    for (_, l) in get(net, "load", Dict())
        value = try
            p = sum(Float64.(get(l, "p_nom", Float64[])))
            q = sum(Float64.(get(l, "q_nom", Float64[])))
            hypot(p, q)
        catch err
            err isa InterruptException && rethrow()
            load_error[length(load_s) + 1] = err
            NaN
        end
        push!(load_s, value)
        b = get(l, "bus", "")
        push!(load_bus, b)
        b isa AbstractString && push!(get!(() -> Int[], loads_at, b), length(load_s))
    end

    # Connected components over every edge; each component's loads in order.
    component_of = Dict{String,Int}()
    n_components = 0
    for start in keys(adj)
        haskey(component_of, start) && continue
        c = n_components += 1
        component_of[start] = c
        stack = [start]
        while !isempty(stack)
            b = pop!(stack)
            for (nb, _) in adj[b]
                haskey(component_of, nb) && continue
                component_of[nb] = c
                push!(stack, nb)
            end
        end
    end
    component_loads = [Int[] for _ in 1:n_components]
    for (i, b) in enumerate(load_bus)
        c = b isa AbstractString ? get(component_of, b, 0) : 0
        c > 0 && push!(component_loads[c], i)
    end
    (; adj, owner_pairs, loads_at, load_s, load_bus, load_error,
       component_of, component_loads,
       component_sums=Dict{Tuple{Int,Union{Nothing,String}},Float64}(),
       work=Ref(0),   # edges examined plus loads summed, for the scaling test
       no_edges=Edge[], no_loads=Int[])
end
