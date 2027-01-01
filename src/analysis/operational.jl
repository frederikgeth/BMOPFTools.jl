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
    net = _with_readable_numbers(net)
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

            # Nominal demand on the side(s) the transformer separates from the
            # source; no number when the network defines no such side.
            length(_transformer_sides(subtype, t)) >= 2 || continue
            down = _transformer_downstream(net, subtype, string(id))
            determinate = down.reason === nothing
            util_pct = determinate ? round(100.0 * down.load_va / s_rating, digits=1) : nothing

            entry = Dict{String,Any}(
                "id"           => id,
                "subtype"      => subtype,
                "s_rating_va"  => s_rating,
                "s_load_va"    => down.load_va,
                "utilisation_pct" => util_pct,
                "estimate_status" => determinate ? "radial_component" : "indeterminate",
                "indeterminate_reason" => down.reason,
                "source_kinds" => down.source_kinds,
                "downstream_sides" => down.sides,
                "downstream_buses" => down.buses,
                "downstream_generation_capacity_w" => down.gen_w,
                "comparison_basis" => "nominal_demand_to_nameplate",
                "modeled_limit_compliance" => "unassessed"
            )
            push!(xfmr_util, entry)

            if determinate && util_pct > 90.0
                push!(findings, Finding(WARNING, "W.OPS.XFMR_OVERLOADED", :operational,
                    :transformer, id,
                    "Transformer '$id' has estimated nominal downstream demand at $(util_pct)% of its nameplate. " *
                    "Inspect load/rating bases and modeled winding limits; this is not solved thermal loading.",
                    Dict{String,Any}("id" => id, "utilisation_pct" => util_pct,
                        "source_kinds" => down.source_kinds,
                        "downstream_sides" => down.sides,
                        "downstream_buses" => down.buses,
                        "downstream_generation_capacity_w" => down.gen_w,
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
        total += _ibr_unit_active_capacity(inv)
    end
    total
end

# The contribution of one `ibr` record to `_ibr_active_capacity`.
function _ibr_unit_active_capacity(inv)::Float64
    get(inv, "prime_mover", nothing) in ("STATCOM", "DSTATCOM") && return 0.0
    for key in ("p_max", "p_avail", "s_max")
        v = get(inv, key, nothing)
        v === nothing && continue
        return sum(Float64.(v isa AbstractVector ? v : [v]))
    end
    0.0
end
