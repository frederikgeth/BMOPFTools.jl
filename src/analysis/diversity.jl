"""
    diversity_analysis(net, findings; config=_DEFAULT_CONFIG) -> Dict{String,Any}

Assess parameter diversity across component categories. Flags datasets
with high symmetry (low coefficient of variation, duplicate tuples) which
may indicate copy-paste or templated parameterization. Thresholds come from
`config["diversity"]` (see the [configuration reference](@ref config-reference)).
"""
function diversity_analysis(net::Dict{String,Any},
                             findings::Vector{Finding};
                             config::AbstractDict=_DEFAULT_CONFIG)::Dict{String,Any}
    # A direct call builds whole-network indices once, as inside `analyze`.
    _analysis_memo_active() || return _with_analysis_memo(() -> diversity_analysis(net, findings; config=config))
    net = _null_to_no_limit(_with_readable_line_numbers(net))
    result = Dict{String,Any}()
    cfg = _config_check_numbers(_config_section(config, "diversity"), "diversity";
        counts=("min_components",),
        nonnegative=("load_imbalance_frac", "load_cv_min", "load_pf_default_window",
                     "load_pf_cv_max", "phase_balance_frac", "line_length_rel_tol"),
        fractions=("line_symmetric_share",))
    cfg["_dss_pf"] = Float64(_config_section(config, "provenance", "dss_defaults")["pf"])

    result["load"]      = _load_diversity(net, findings, cfg)
    result["generator"] = _generator_diversity(net, findings)
    result["line"]      = _line_diversity(net, findings, cfg)
    result["linecode"]  = _linecode_diversity(net, findings)
    result["transformer"] = _transformer_diversity(net, findings)
    result["bus"]       = _bus_diversity(net, findings)

    # Roll-up: count how many categories are flagged
    flagged = count(v -> get(v, "symmetry_flag", false), values(result))
    total   = count(v -> get(v, "analysed", false), values(result))
    result["symmetry_score"] = flagged == 0        ? "LOW" :
                               flagged <= total ÷ 2 ? "MODERATE" : "HIGH"
    result["n_flagged_categories"] = flagged
    result
end

# ---------------------------------------------------------------------------
# Per-category analyses
# ---------------------------------------------------------------------------

# Spread of the active-power setpoints across the phases of each multi-phase
# load: (max - min) relative to the mean setpoint magnitude. This is a statement
# about the declared setpoints, not about voltage or current unbalance.
#
# The reference is the mean of |p|, not |mean(p)|: with import on one phase and
# export on another the signed mean cancels toward zero and the ratio would
# diverge. For setpoints of one sign the two references are equal.
function _load_phase_imbalance!(r::Dict{String,Any}, loads, findings::Vector{Finding},
                                cfg::AbstractDict=_config_section(_DEFAULT_CONFIG, "diversity"))
    imbalances = Float64[]
    for (id, l) in loads
        _profile_valid_pq(l) || continue
        p = Float64.(get(l, "p_nom", Float64[]))
        length(p) < 2 && continue
        reference = mean(abs.(p))
        reference > 0 || continue            # every setpoint is zero: no spread to report
        spread = maximum(p) - minimum(p)
        imb = spread / reference
        push!(imbalances, imb)
        if imb > cfg["load_imbalance_frac"]
            mixed = minimum(p) < 0 < maximum(p)
            push!(findings, Finding(INFO, "I.DIV.LOAD_IMBALANCE", :diversity, :load, id,
                "Load '$id' has an active-power setpoint spread of $(round(spread, digits=1)) W " *
                "across its phases, $(round(imb*100, digits=1))% of the mean setpoint magnitude" *
                (mixed ? "; its phases mix import and export." : "."),
                Dict{String,Any}("imbalance_pct" => round(imb*100, digits=1),
                    "spread_w" => spread, "mean_abs_setpoint_w" => reference,
                    "p_nom" => p, "mixed_sign" => mixed)))
        end
    end
    isempty(imbalances) || (r["phase_imbalance"] = _scalar_stats(imbalances))
    r
end

function _load_diversity(net::Dict{String,Any},
                          findings::Vector{Finding},
                          cfg::AbstractDict=_config_section(_DEFAULT_CONFIG, "diversity"))::Dict{String,Any}
    n_min = cfg["min_components"]
    loads = get(net, "load", Dict())
    r = Dict{String,Any}("analysed" => false)
    # Imbalance is a property of each load, so it is assessed even when there
    # are too few loads to compare with one another.
    if length(loads) < 2
        _load_phase_imbalance!(r, loads, findings, cfg)
        return r
    end
    r["analysed"] = true

    p_vals = Float64[]
    q_vals = Float64[]
    pf_vals = Float64[]
    configs = String[]
    models  = String[]

    for (id, l) in sort!(collect(loads), by=first)
        _profile_valid_pq(l) || continue
        p = Float64.(get(l, "p_nom", Float64[]))
        q = Float64.(get(l, "q_nom", Float64[]))
        isempty(p) && continue
        append!(p_vals, p)
        append!(q_vals, q)

        # per-element power factor
        for (pi, qi) in zip(p, q)
            s = hypot(pi, qi)
            s > 0 && push!(pf_vals, pi / s)
        end

        push!(configs, string(get(l, "configuration", "UNKNOWN")))
        push!(models,  string(get(l, "model", "constant_power")))
    end

    r["p_nom"] = _scalar_stats(p_vals)
    r["q_nom"] = _scalar_stats(q_vals)
    isempty(pf_vals) || (r["power_factor"] = _scalar_stats(pf_vals))

    repeat = _load_repeat_evidence(loads)
    merge!(r, repeat)

    # Duplicate (p_nom, q_nom) tuple check
    n_distinct = repeat["n_distinct_pq_tuples"]
    n_total = repeat["n_total_loads"]

    flag = false
    if n_total >= n_min && n_distinct < n_total ÷ 2
        flag = true
        push!(findings, Finding(WARNING, "W.DIV.LOAD_SYMMETRIC", :diversity, :load, nothing,
            "$n_total assessed loads have $n_distinct distinct ordered P/Q tuples and " *
            "$(n_total - n_distinct) excess repetitions. Review the allocation method if unexpected; " *
            "repetition does not establish duplicate customers.",
            merge(copy(repeat), Dict{String,Any}("n_duplicates" => n_total - n_distinct, "n_total" => n_total))))
    end
    if haskey(r, "p_nom") && get(r["p_nom"], "cv", 1.0) < cfg["load_cv_min"] && n_total >= n_min
        flag = true
        push!(findings, Finding(INFO, "I.DIV.LOAD_CV_LOW", :diversity, :load, nothing,
            "Load p_nom has very low coefficient of variation ($(round(r["p_nom"]["cv"], digits=3))) — all loads nearly identical.",
            nothing))
    end
    if haskey(r, "power_factor") && n_total >= n_min
        dss_pf  = get(cfg, "_dss_pf", Float64(_PACKAGED_DEFAULTS["provenance"]["dss_defaults"]["pf"]))
        pf_mean = get(r["power_factor"], "mean", NaN)
        pf_cv   = get(r["power_factor"], "cv",   NaN)
        if isfinite(pf_mean) && isfinite(pf_cv) &&
           abs(pf_mean - dss_pf) < cfg["load_pf_default_window"] && pf_cv < cfg["load_pf_cv_max"]
            push!(findings, Finding(INFO, "I.DIV.LOAD_PF_DSS_DEFAULT", :diversity,
                :load, nothing,
                "Load power factor mean $(round(pf_mean, digits=3)) is within " *
                "$(cfg["load_pf_default_window"]) of the OpenDSS default PF=$(dss_pf) " *
                "(CV=$(round(pf_cv, digits=3))) — " *
                "reactive power may not have been explicitly set.",
                Dict{String,Any}("pf_mean" => pf_mean, "pf_cv" => pf_cv)))
        end
    end

    _load_phase_imbalance!(r, loads, findings, cfg)

    # config + model breakdown
    cfg_counts = Dict{String,Int}()
    for c in configs
        cfg_counts[c] = get(cfg_counts, c, 0) + 1
    end
    model_counts = Dict{String,Int}()
    for m in models
        model_counts[m] = get(model_counts, m, 0) + 1
    end
    r["configurations"]            = cfg_counts
    r["models"]                    = model_counts
    r["n_distinct_configurations"] = length(cfg_counts)
    r["n_distinct_models"]         = length(model_counts)

    # Uniformity (coverage signal, not a defect): all loads share one model /
    # configuration. Strictly uniform only, on ≥3 loads.
    if n_total >= n_min && length(model_counts) == 1
        only_model = first(keys(model_counts))
        msg = only_model == "constant_power" ?
            "All $n_total loads use the constant_power model — no load exercises " *
            "voltage dependence (ZIP/exponential); the case does not test " *
            "voltage-dependent load behavior." :
            "All $n_total loads use the '$only_model' load model — no model diversity."
        push!(findings, Finding(INFO, "I.DIV.LOAD_UNIFORM_MODEL", :diversity, :load, nothing,
            msg, Dict{String,Any}("model" => only_model, "n_total" => n_total)))
    end
    if n_total >= n_min && length(cfg_counts) == 1
        only_cfg = first(keys(cfg_counts))
        push!(findings, Finding(INFO, "I.DIV.LOAD_UNIFORM_CONFIG", :diversity, :load, nothing,
            "All $n_total loads share the '$only_cfg' configuration — no connection diversity.",
            Dict{String,Any}("configuration" => only_cfg, "n_total" => n_total)))
    end

    # Per-galvanic-zone phase balance: sum p_nom by phase terminal label.
    # Flag zones where the phase totals are within 2% of each other — the
    # aggregate load is balanced; this does not establish electrical symmetry.
    # Skip split-phase and SWER zones: their legs are intrinsically anti-phase /
    # single-wire, so "balanced ⇒ single-phase equivalent" does not apply.
    buses = get(net, "bus", Dict())
    vsrc_buses = Set(string(get(vs, "bus", ""))
                     for (_, vs) in get(net, "voltage_source", Dict()))
    skip_buses = Set{String}()
    for z in _classify_zones(net)
        z.topology in (:split_phase, :swer) && union!(skip_buses, z.buses)
    end
    n_balanced_zones = 0
    zones = _galvanic_zones(net)
    # Validate each load once and bucket it by zone, in the loads' iteration
    # order, rather than rescanning every load for every zone.
    zones_of_bus = Dict{String,Vector{Int}}()
    for (k, zone) in enumerate(zones), b in zone
        push!(get!(() -> Int[], zones_of_bus, b), k)
    end
    loads_in = [Any[] for _ in zones]
    for (_, l) in loads
        _profile_valid_pq(l) || continue
        for k in get(zones_of_bus, get(l, "bus", ""), Int[])
            push!(loads_in[k], l)
        end
    end
    for (k, zone) in enumerate(zones)
        any(bid -> bid in skip_buses, zone) && continue
        phase_power = Dict{String,Float64}()
        for l in loads_in[k]
            tm = get(l, "terminal_map", String[])
            p  = Float64.(get(l, "p_nom", Float64[]))
            bus_id = get(l, "bus", "")
            nt = _neutral_terminal(get(buses, bus_id, Dict()))
            for (i, t) in enumerate(tm)
                t = string(t)
                (t == nt || i > length(p)) && continue
                phase_power[t] = get(phase_power, t, 0.0) + p[i]
            end
        end
        length(phase_power) < 2 && continue
        totals = collect(values(phase_power))
        total_max = maximum(totals)
        total_max <= 0 && continue
        spread = (total_max - minimum(totals)) / total_max
        spread > cfg["phase_balance_frac"] && continue

        n_balanced_zones += 1
        zone_label = let src = intersect(zone, vsrc_buses)
            isempty(src) ? minimum(zone) : first(src)
        end
        push!(findings, Finding(INFO, "I.DIV.LOAD_PHASE_BALANCED", :diversity, :load, nothing,
            "Galvanic zone anchored at '$zone_label' has balanced aggregate load across " *
            "$(length(phase_power)) phase(s) (max spread $(round(spread*100, digits=2))%) — " *
            "aggregate balance alone does not establish single-phase model applicability.",
            Dict{String,Any}(
                "zone_anchor"    => zone_label,
                "phase_totals_W" => phase_power,
                "spread_pct"     => round(spread * 100, digits=2),
                "knowledge_ids" => ["PSK-000009"],
                "single_phase_applicability" => "unassessed")))
        flag = true
    end
    r["n_balanced_zones"] = n_balanced_zones

    r["symmetry_flag"] = flag
    r
end

function _generator_diversity(net::Dict{String,Any},
                               findings::Vector{Finding})::Dict{String,Any}
    gens = get(net, "generator", Dict())
    r = Dict{String,Any}("analysed" => false)
    length(gens) < 2 && return r
    r["analysed"] = true

    p_max_vals = Float64[]
    cost_vals  = Float64[]
    for (_, g) in gens
        pm = Float64.(get(g, "p_max", Float64[]))
        append!(p_max_vals, pm)
        if haskey(g, "cost")
            c = g["cost"]
            c isa AbstractVector ? append!(cost_vals, Float64.(c)) :
                                   push!(cost_vals, Float64(c))
        end
    end

    isempty(p_max_vals) || (r["p_max"] = _scalar_stats(p_max_vals))
    isempty(cost_vals)  || (r["cost"]  = _scalar_stats(cost_vals))
    r["symmetry_flag"] = false
    r
end

function _line_diversity(net::Dict{String,Any},
                          findings::Vector{Finding},
                          cfg::AbstractDict=_config_section(_DEFAULT_CONFIG, "diversity"))::Dict{String,Any}
    lines = get(net, "line", Dict())
    r = Dict{String,Any}("analysed" => false)
    length(lines) < 2 && return r
    r["analysed"] = true

    lengths = Float64[]
    for (_, l) in lines
        _is_finite_number(get(l, "length", nothing)) && push!(lengths, Float64(l["length"]))
    end
    isempty(lengths) || (r["length"] = _scalar_stats(lengths))

    # Count (linecode, similar_length) near-duplicates
    flag = false
    lc_groups = Dict{String,Vector{Float64}}()
    for (_, l) in lines
        lc  = get(l, "linecode", nothing)
        lc === nothing && continue
        len = Float64(get(l, "length", 0.0))
        isfinite(len) || continue
        push!(get!(lc_groups, string(lc), Float64[]), len)
    end
    for (lc, lens) in lc_groups
        if length(lens) >= cfg["min_components"]
            m = median(lens)  # once per group, not once per line
            tol = cfg["line_length_rel_tol"]
            similar = count(l -> abs(l - m) / max(m, 1.0) <= tol, lens)
            if similar >= length(lens) * cfg["line_symmetric_share"]
                flag = true
                push!(findings, Finding(INFO, "I.DIV.LINE_SYMMETRIC", :diversity, :line, nothing,
                    "$(similar) lines share linecode '$lc' with similar length (±$(round(100tol; sigdigits=3))%) — electrically near-identical.",
                    Dict{String,Any}("linecode" => lc, "n_similar" => similar)))
            end
        end
    end

    r["symmetry_flag"] = flag
    r
end

function _linecode_diversity(net::Dict{String,Any},
                              findings::Vector{Finding})::Dict{String,Any}
    linecodes = get(net, "linecode", Dict())
    r = Dict{String,Any}("analysed" => false)
    length(linecodes) < 2 && return r
    r["analysed"] = true

    r11_vals = Float64[]
    for (_, lc) in linecodes
        _is_finite_number(get(lc, "R_series_1_1", nothing)) && push!(r11_vals, Float64(lc["R_series_1_1"]))
    end
    isempty(r11_vals) || (r["R_series_1_1"] = _scalar_stats(r11_vals))

    # Off-diagonal fill: how many linecodes have mutual coupling terms
    n_with_offdiag = count(lc -> _has_offdiagonal(lc), values(linecodes))
    r["n_with_mutual_coupling"] = n_with_offdiag
    r["pct_with_mutual_coupling"] = length(linecodes) > 0 ?
        round(100.0 * n_with_offdiag / length(linecodes), digits=1) : 0.0

    r["symmetry_flag"] = false
    r
end

function _transformer_diversity(net::Dict{String,Any},
                                 findings::Vector{Finding})::Dict{String,Any}
    xfmr = get(net, "transformer", Dict())
    r = Dict{String,Any}("analysed" => false)

    all_xfmrs = Dict{String,Any}()
    for subtype in TRANSFORMER_SUBTYPES
        sub = get(xfmr, subtype, nothing)
        sub isa Dict || continue
        merge!(all_xfmrs, sub)
    end
    length(all_xfmrs) < 2 && return r
    r["analysed"] = true

    s_ratings  = Float64[]
    turn_ratios = Float64[]
    for (_, t) in all_xfmrs
        haskey(t, "s_rating") && push!(s_ratings, Float64(t["s_rating"]))
        vf = get(t, "v_nom_from", nothing)
        vt = get(t, "v_nom_to",   nothing)
        (vf !== nothing && vt !== nothing && Float64(vf) > 0) &&
            push!(turn_ratios, Float64(vt) / Float64(vf))
    end

    isempty(s_ratings)   || (r["s_rating"]    = _scalar_stats(s_ratings))
    isempty(turn_ratios) || (r["turns_ratio"]  = _scalar_stats(turn_ratios))
    r["n_distinct_s_ratings"]   = length(unique(s_ratings))
    r["n_distinct_turns_ratios"] = length(unique(round.(turn_ratios, digits=3)))
    r["symmetry_flag"] = false
    r
end

function _bus_diversity(net::Dict{String,Any},
                         findings::Vector{Finding})::Dict{String,Any}
    buses = get(net, "bus", Dict())
    r = Dict{String,Any}("analysed" => false)
    length(buses) < 2 && return r
    r["analysed"] = true

    # v_min/v_max are per-phase arrays; flatten every phase entry across buses to
    # assess spatial (and per-phase) uniformity of the voltage bounds.
    _flat(x) = x === nothing ? Float64[] :
               filter(isfinite, x isa AbstractVector ? Float64.(x) : [Float64(x)])   # an infinity is no limit
    v_min_vals = Float64[]
    v_max_vals = Float64[]
    for (_, b) in buses
        append!(v_min_vals, _flat(get(b, "v_min", nothing)))
        append!(v_max_vals, _flat(get(b, "v_max", nothing)))
    end

    # Coverage counts every voltage-magnitude bound kind (v, vpn, vpp, vpos);
    # the uniformity flags below remain phase-to-ground (v_min/v_max) only.
    n_with_bounds = count(_has_voltage_magnitude_bound, values(buses))
    r["n_with_voltage_bounds"] = n_with_bounds
    r["pct_with_voltage_bounds"] = round(100.0 * n_with_bounds / length(buses), digits=1)

    flag = false
    if !isempty(v_min_vals) && length(unique(round.(v_min_vals, digits=1))) == 1
        flag = true
        push!(findings, Finding(INFO, "I.DIV.BUS_UNIFORM_VMIN", :diversity, :bus, nothing,
            "All buses with v_min have identical value $(v_min_vals[1]) V — no spatial variation in lower voltage bounds.",
            nothing))
    end
    if !isempty(v_max_vals) && length(unique(round.(v_max_vals, digits=1))) == 1
        flag = true
        push!(findings, Finding(INFO, "I.DIV.BUS_UNIFORM_VMAX", :diversity, :bus, nothing,
            "All buses with v_max have identical value $(v_max_vals[1]) V — no spatial variation in upper voltage bounds.",
            nothing))
    end

    r["symmetry_flag"] = flag
    r
end

# ---------------------------------------------------------------------------
# Shared statistics helpers
# ---------------------------------------------------------------------------

function _scalar_stats(vals::Vector{Float64})::Dict{String,Any}
    isempty(vals) && return Dict{String,Any}()
    μ = mean(vals)
    σ = length(vals) > 1 ? std(vals) : 0.0
    Dict{String,Any}(
        "min"    => minimum(vals),
        "max"    => maximum(vals),
        "mean"   => μ,
        "std"    => σ,
        "median" => median(vals),
        # Coefficient of variation normalizes the spread by the mean MAGNITUDE:
        # with μ > 0 only, negative-mean data (e.g. negative-load / embedded
        # generation exports) returned cv = 0, falsely reading as "no variation".
        "cv"     => abs(μ) > 1e-30 ? σ / abs(μ) : 0.0,
        "n"      => length(vals)
    )
end

function _has_offdiagonal(lc::Dict{String,Any})::Bool
    for k in keys(lc)
        startswith(k, "R_series_") || startswith(k, "X_series_") || continue
        m = match(r"_(\d)_(\d)$", k)
        m === nothing && continue
        m[1] != m[2] && isfinite(lc[k]) && !iszero(lc[k]) && return true
    end
    false
end

# Exact ordered declarations; no customer or network-location equivalence inferred.
function _profile_valid_pq(l)
    l isa AbstractDict || return false
    p = get(l, "p_nom", nothing); q = get(l, "q_nom", nothing)
    p isa AbstractVector && q isa AbstractVector && !isempty(p) && length(p) == length(q) &&
        all(_profile_finite, p) && all(_profile_finite, q)
end
function _load_repeat_evidence(loads)
    groups = Dict{Any,Vector{String}}(); excluded = String[]
    for (id, l) in sort!(collect(loads), by=first)
        if !_profile_valid_pq(l)
            push!(excluded, id); continue
        end
        key = (Tuple(l["p_nom"]), Tuple(l["q_nom"]))
        push!(get!(groups, key, String[]), id)
    end
    repeated = sort!([(key, ids) for (key, ids) in groups if length(ids) > 1], by=x -> (-length(x[2]), first(x[2])))
    n = sum(length, values(groups); init=0)
    Dict{String,Any}("n_total_loads" => n, "n_declared_loads" => length(loads),
        "n_excluded_loads" => length(excluded), "excluded_load_witnesses" => excluded[1:min(end, 5)],
        "excluded_reason" => "missing_invalid_or_misaligned_P_Q",
        "n_distinct_pq_tuples" => length(groups), "n_excess_repetitions" => n-length(groups),
        "largest_group_count" => maximum(length.(values(groups)); init=0),
        "n_repeated_groups" => length(repeated), "n_members_of_repeated_groups" => sum(x -> length(x[2]), repeated; init=0),
        "witnesses" => [Dict{String,Any}("p_nom" => collect(key[1]), "q_nom" => collect(key[2]),
            "n_members" => length(ids), "load_ids" => ids[1:min(end, 5)], "members_truncated" => length(ids) > 5)
            for (key, ids) in repeated[1:min(end, 5)]],
        "witness_limit" => 5, "witnesses_truncated" => length(repeated) > 5)
end
