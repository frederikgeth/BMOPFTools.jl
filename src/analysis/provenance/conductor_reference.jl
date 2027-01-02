# analysis/provenance/conductor_reference.jl
#
# Compare each linecode and wire_data entry whose name identifies a standard
# conductor (data/conductor_types.toml) with that conductor's resistance.
# Opt-in: without a region (`provenance.region`, or the check's own
# `provenance.conductor_reference.region`) nothing is checked and no Finding is raised.

function _check_conductor_reference(net::Dict{String,Any}, findings::Vector{Finding};
                                    cfg::AbstractDict=_DEFAULT_CONFIG["provenance"]["conductor_reference"],
                                    region=_effective_region(
                                        Dict("provenance" => Dict("conductor_reference" => cfg)),
                                        "conductor_reference"))
    region, source = region.region, region.source
    isempty(region) && return Dict{String,Any}("status" => "skipped",
        "reason" => source == "off" ? "turned off (provenance.conductor_reference.region)" :
            "no region declared (provenance.region)")
    catalog_region = _canonical_region(region)
    # A region asked for by this check is a mistake when no conductor applies in it;
    # the shared one is not.
    if isempty(conductor_types(; region=catalog_region))
        source == "shared" || _no_region_data("conductor_reference", region, _conductor_regions(nothing))
        return Dict{String,Any}("status" => "not_covered", "region" => region,
            "reason" => "no standard conductors for this region",
            "available_regions" => _conductor_regions(nothing))
    end
    series = String.(collect(get(cfg, "series", String[])))
    rtol = Float64(get(cfg, "resistance_rtol", 0.05))
    trange = (Float64(get(cfg, "temperature_min_C", 20.0)), Float64(get(cfg, "temperature_max_C", 90.0)))
    0 <= rtol < 1 || throw(ArgumentError(
        "provenance.conductor_reference.resistance_rtol must be in [0, 1), got $rtol"))
    trange[1] <= trange[2] || throw(ArgumentError(
        "provenance.conductor_reference.temperature_min_C must not exceed temperature_max_C"))
    pool = _conductor_pool(; region = catalog_region, series = isempty(series) ? nothing : series)
    by = Dict{String,Any}()
    ambiguous = String[]; n_matched = 0
    for kind in _CONDUCTOR_MATCH_KINDS
        coll = get(net, kind, nothing)
        coll isa AbstractDict || continue
        for id in sort!(collect(keys(coll)))
            el = coll[id]
            el isa AbstractDict || continue
            key = "$kind/$id"
            m = _match_conductor(net, kind, id, el, pool; temperature_range_C = trange,
                                 resistance_rtol = rtol)
            by[key] = Dict{String,Any}("status" => String(m.status), "conductor" => m.conductor,
                                       "reason" => m.reason, "named" => m.named)
            m.status === :matched && (n_matched += 1)
            m.status === :ambiguous && push!(ambiguous, key)
            m.status === :inconsistent || continue
            push!(findings, Finding(WARNING, "W.PROV.CONDUCTOR_NAME_MISMATCH", :provenance,
                Symbol(kind), id,
                "$(kind == "linecode" ? "Linecode" : "Wire") '$id': $(m.reason). " *
                "Check the resistance and its unit (Ω/km against Ω/m, Ω/mile), or whether " *
                "the name describes this conductor.",
                Dict{String,Any}("region" => region, "kind" => kind, "named" => m.named,
                                 "resistance_rtol" => rtol,
                                 "temperature_range_C" => collect(trange))))
        end
    end
    isempty(ambiguous) || push!(findings, Finding(INFO, "I.PROV.CONDUCTOR_NAME_AMBIGUOUS",
        :provenance, :linecode, nothing,
        "$(length(ambiguous)) linecode(s) or wire(s) have a name that identifies several " *
        "standard conductors of $region which the resistance does not separate: " *
        join(ambiguous, ", ") * ". Restrict provenance.conductor_reference.series to " *
        "decide between them.",
        Dict{String,Any}("region" => region, "elements" => ambiguous,
                         "named" => Dict(k => by[k]["named"] for k in ambiguous))))
    Dict{String,Any}("status" => "checked", "region" => region, "n_matched" => n_matched,
                     "by_element" => by)
end
