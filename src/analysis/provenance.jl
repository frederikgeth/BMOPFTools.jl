"""
    provenance_analysis(net, findings) -> Dict{String,Any}

Detect signatures of how the dataset was produced, and make implicit
modeling assumptions explicit:

1. **Linecode impedance classification** — per linecode, classify the phase
   block of the series impedance matrix:
   - `decoupled`        — negligible series coupling: review whether a
                          simplified model or sequence-coordinate data was supplied.
   - `exactly_balanced` — equal self and equal mutual entries: suggests sequence
                          parameterization or a transposition/symmetry assumption;
                          physical symmetry is an alternative. Implied Z1/Z0
                          are recovered and reported.
   - `near_balanced`    — balanced within 1%: possibly physical (twisted /
                          bundled symmetric cable construction).
   - `distinct`         — consistent with first-principles geometry (Carson).
   Also checks reciprocity (Z symmetric) and passivity (R block PSD).

   The **π-model topology** of every line/linecode is classified separately
   (`series` / `symmetric_pi` / `asymmetric_pi` / `gamma`) and the case study
   is audited for model consistency: a network-wide model is reported as
   uniform, a mix of topologies is flagged for review, and asymmetric-π,
   Γ-sections and modeled shunt conductance are called out individually.

2. **Wires per voltage level** — represented branch-conductor counts and
   neutral incidence. Missing LV neutral conductors prompt review for prior
   neutral elimination, including Kron reduction; genuine three-wire networks
   and other equivalents are alternatives. A network whose neutrals are all perfectly
   grounded is exactly Kron-reducible (redundant variables).

3. **Neutral grounding** — builds the neutral-conductor continuity graph and
   verifies every neutral section reaches a grounding (perfect grounding,
   grounding shunt, or a source that references the neutral). Floating
   neutral sections leave the zero-sequence path undefined.

With a region set (`provenance.region`, or the `region` key of the check),
transformers and named conductors are also compared with the reference data of that
region; without one these two comparisons are `"skipped"`.

The summary string under `"convention"` states the inferred modeling
convention explicitly; renderers print it in the report.
"""
function provenance_analysis(net::Dict{String,Any},
                              findings::Vector{Finding};
                              config::AbstractDict=_DEFAULT_CONFIG)::Dict{String,Any}
    # A direct call builds whole-network indices once, as inside `analyze`.
    _analysis_memo_active() || return _with_analysis_memo(() -> provenance_analysis(net, findings; config=config))
    net = _null_to_no_limit(_with_readable_numbers(net))
    prov_cfg = get(config, "provenance", Dict{String,Any}())
    prov_cfg isa AbstractDict || (prov_cfg = Dict{String,Any}())
    _section(key, fallback) = let v = get(prov_cfg, key, nothing)
        v isa AbstractDict ? v : fallback
    end
    result = Dict{String,Any}()
    vl = _voltage_levels(net)
    result["linecodes"]           = _classify_linecodes(net, findings)
    result["inline_line_matrices"] = _check_inline_line_matrices(net, findings)
    result["line_models"]         = _classify_line_models(net, findings)
    result["geometry_crosscheck"] = _crosscheck_geometry_linecodes(net, findings)
    result["wires_by_level"]      = _wires_by_level(net, findings, vl)
    earthing = _earthing(net)
    earthing_cfg = _section("earthing", _earthing_cfg())
    result["grounding"]           = _grounding_analysis(earthing, findings;
        near_solid_ratio=Float64(get(earthing_cfg, "near_solid_conductor_ratio",
                                     _earthing_cfg()["near_solid_conductor_ratio"])))
    _check_ungrounded_wye_neutrals(earthing, findings)
    result["opendss_defaults"]    = _check_opendss_defaults(net, findings,
                                        result["linecodes"];
                                        cfg=_section("dss_defaults", _dss_defaults_cfg()))
    result["impedance_transform"] = _classify_impedance_transformation(
                                        net, findings, result["linecodes"]; voltage_levels=vl)
    neutral_systems = Dict{String,Any}[]
    result["earthing_zones"]      = _earthing_zones(earthing, vl; neutral_systems)
    result["neutral_systems"]     = neutral_systems
    result["earth_points"]        = _earth_points(earthing, vl)
    _check_earth_magnitudes!(findings, earthing, result["earth_points"]; cfg=earthing_cfg)
    _check_earth_profile!(findings, result["earth_points"]; cfg=earthing_cfg)
    _check_regulator_patterns(net, findings, vl)
    _check_bus_shunts(net, findings)
    result["capacitor_like_shunts"]       = _check_capacitor_like_shunts(net, findings)
    result["reactor_like_shunts"]         = _check_reactor_like_shunts(net, findings)
    result["line_voltage_level_bridges"]  = _check_line_voltage_level_bridges(
                                                net, findings,
                                                get(vl, "bus_voltage_map", Dict{String,Float64}()))
    result["redundant_voltage_bounds"]    = _check_bus_voltage_bound_redundancy(net, findings)
    result["inconsistent_bounds"]         = _check_bus_voltage_bound_consistency(net, findings)
    result["inapplicable_voltage_bounds"] = _check_bus_voltage_bound_applicability(net, findings)
    result["overlapping_voltage_bounds"]  = _check_bus_voltage_bound_overlap(net, findings)
    result["voltage_source_sequence"]     = _check_voltage_source_sequence(net, findings)
    result["source_at_lv_busbar"]         = _check_source_at_lv_busbar(net, findings, vl)
    result["i_max_incomplete"]            = _check_i_max_completeness(net, findings)
    result["zone_current_bases"]          = _check_zone_current_bases(net, findings)
    result["switch_like_lines"]           = _check_switch_like_lines(net, findings;
                                                cfg=_section("switch_like", _switch_like_cfg()))
    result["powerio_conversion"]          = _report_powerio_conversion(net, findings)
    result["transformer_reference"]       = _check_transformer_reference(net, findings;
                                                region=_effective_region(config, "transformer_reference"),
                                                cfg=_section("transformer_reference",
                                                             _transformer_reference_cfg()))
    result["conductor_reference"]         = _check_conductor_reference(net, findings;
                                                region=_effective_region(config, "conductor_reference"),
                                                cfg=_section("conductor_reference",
                                                             _conductor_reference_cfg()))
    result["convention"]          = _convention_statement(result)
    result
end

# ---------------------------------------------------------------------------
# PowerIO conversion fidelity
# ---------------------------------------------------------------------------

"""
Report what the PowerIO conversion that produced this network could not carry.
The diagnostics were recorded at ingest by [`from_dss`](@ref) and survive a
`write_bmopf` round trip, so a case loaded from a saved BMOPF file still reports
the losses of the OpenDSS import behind it. A network that never crossed the
PowerIO boundary reports nothing.
"""
function _report_powerio_conversion(net::Dict{String,Any},
                                    findings::Vector{Finding})::Dict{String,Any}
    fs = powerio_findings(net)
    append!(findings, fs)
    append!(findings, _dss_equipment_state_findings(net))
    append!(findings, _dss_dropped_element_findings(net))
    append!(findings, _dss_open_delta_findings(net))
    append!(findings, _dss_line_rating_findings(net))
    # Count source diagnostics once even when an aggregate spans component classes.
    by_code = Dict{String,Int}()
    records = get(get(net, "_meta", Dict()), "powerio_diagnostic_details", nothing)
    if records isa AbstractVector
        for record in records
            code = String(record["code"])
            by_code[code] = get(by_code, code, 0) + 1
        end
    else
        # Older serialized imports have only the per-class records.
        for f in fs
            by_code[f.code] = get(by_code, f.code, 0) +
                get(something(f.detail, Dict()), "count", 1)
        end
    end
    Dict{String,Any}(
        "n_classes" => length(fs), "n_diagnostics" => sum(values(by_code); init=0),
        "source" => get(get(net, "_meta", Dict{String,Any}()), "powerio_source", nothing),
        "by_code" => by_code,
    )
end

# ---------------------------------------------------------------------------
# Convention statement
# ---------------------------------------------------------------------------

function _convention_statement(result::Dict{String,Any})::String
    parts = String[]
    wl = get(result, "wires_by_level", Dict())
    for (label, info) in sort(collect(wl), by = x -> -x[2]["nominal_v"])
        w = info["wires"]
        push!(parts, "$label: $w")
    end

    g = get(result, "grounding", Dict())
    if get(g, "n_buses_with_neutral", 0) > 0
        conv = get(g, "convention", "")
        ng   = get(g, "n_grounding_points", 0)
        nfl  = get(g, "n_floating", 0)
        gdesc = conv == "no_neutral_branches" ? "no neutral branches represented" :
                get(g, "all_perfectly_grounded", false) ?
                    "perfectly grounded at every bus (Kron-reducible)" :
                "$(ng) grounding point(s)" * (nfl > 0 ? ", $nfl floating neutral section(s)" : "")
        push!(parts, gdesc)
    end

    get(get(result, "opendss_defaults", Dict()), "length_normalized", false) &&
        push!(parts, "length-normalized lines")

    lm = get(get(result, "line_models", Dict()), "counts", Dict())
    if !isempty(lm) && sum(values(lm)) > 0
        present = [(m, lm[m]) for m in
                   ("series", "symmetric_pi", "asymmetric_pi", "gamma")
                   if get(lm, m, 0) > 0]
        _short = Dict("series" => "series", "symmetric_pi" => "symmetric π",
                      "asymmetric_pi" => "asymmetric π", "gamma" => "Γ")
        desc = length(present) == 1 ?
            "$(_short[present[1][1]])-only line model" :
            "mixed line models (" *
            join(["$c $(_short[m])" for (m, c) in present], " + ") * ")"
        push!(parts, desc)
    end

    isempty(parts) ? "undetermined" : join(parts, "; ")
end

# ---------------------------------------------------------------------------
# Sub-module includes
# ---------------------------------------------------------------------------

include("provenance/interpretation.jl")
include("provenance/linecodes.jl")
include("provenance/earthing.jl")
include("provenance/wires_grounding.jl")
include("provenance/earth_points.jl")
include("provenance/data_quality.jl")
include("provenance/transformer_reference.jl")
include("provenance/conductor_reference.jl")
