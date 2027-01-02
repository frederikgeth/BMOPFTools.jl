# report/regional_checks.jl
#
# Which comparisons with one region's reference data or practice were made, and
# which were not. The checks themselves belong to the provenance and service-area
# passes; this block only collects their status, so that a report without regional
# Findings does not read as a comparison that found nothing.

# The records of `results[:regional_checks]["checks"]`. `status` is
#
#   checked           compared; `n_checked` of `n_entities` were comparable. A
#                     transformer of a subtype without reference units counts as an entity
#   general_limits    load placement, judged without a region
#   not_covered       a region is set, and the package has no data for it
#   skipped           no region or profile is set, or the check is turned off
#   inapplicable, indeterminate   as the check itself reports
function _regional_checks(results, config)
    provenance = get(results, :provenance, Dict{String,Any}())
    checks = Dict{String,Any}[]
    add(check, status, setting, region, source; n_checked=nothing, n_entities=nothing, unit, more...) =
        push!(checks, Dict{String,Any}("check" => check, "status" => status, "setting" => setting,
            "region" => isempty(region) ? nothing : region, "source" => source, "entity_unit" => unit,
            "n_checked" => n_checked, "n_entities" => n_entities, "reason" => nothing,
            (String(k) => v for (k, v) in more)...))

    function add_reference(check, table, unit, comparable, total=length)
        r = get(provenance, check, Dict{String,Any}("status" => "skipped"))
        records = get(r, table, nothing)
        used = _effective_region(config, check)
        add(check, r["status"], "provenance.$check.region", used.region, used.source; unit,
            n_checked = records === nothing ? nothing : count(comparable, values(records)),
            n_entities = records === nothing ? nothing : total(records),
            reason = get(r, "reason", nothing), available_regions = get(r, "available_regions", nothing))
    end
    add_reference("transformer_reference", "by_transformer", "transformer", m -> haskey(m, "band_units"),
                  _ -> results[:inventory]["transformer"]["total"])
    add_reference("conductor_reference", "by_element", "conductor record",
        m -> m["status"] in ("matched", "ambiguous", "inconsistent"))

    placement = get(get(results, :service_areas, Dict{String,Any}()), "load_placement",
                    Dict{String,Any}("status" => "skipped"))
    used = _effective_region(config, "load_placement")
    assessed = placement["status"] == "assessed"
    add("load_placement", !assessed ? placement["status"] : isempty(used.region) ? "general_limits" : "checked",
        "provenance.load_placement.region", used.region, used.source; unit="load bus",
        n_checked = assessed ? placement["n_load_buses"] : nothing,
        reason = get(placement, "reason", nothing))

    profile = get(get(provenance, "earth_points", Dict{String,Any}()), "profile", nothing)
    add("earthing_profile", profile === nothing ? "skipped" :
            profile["status"] == "applied" ? "checked" : "indeterminate",
        "provenance.earthing.profile", "", profile === nothing ? "unset" : "check"; unit="earth value",
        profile = profile === nothing ? nothing : profile["name"],
        reason = profile === nothing ? "no profile selected" :
            profile["status"] == "applied" ? nothing : "the earth points could not be assessed")

    shared = _effective_region(config, "")      # no check of this name: the shared region
    Dict{String,Any}("region" => isempty(shared.region) ? nothing : shared.region, "checks" => checks)
end

const _REGIONAL_CHECK_LABELS = Dict(
    "transformer_reference" => "transformer reference units",
    "conductor_reference" => "standard conductors",
    "load_placement" => "load placement",
    "earthing_profile" => "earthing practice")

function _regional_check_text(c)
    status, reason = c["status"], c["reason"]
    of_region = c["region"] !== nothing && c["source"] == "check" ? " for $(c["region"])" : ""
    if c["check"] == "earthing_profile"
        status == "skipped" && return "no profile selected (`$(c["setting"])`)"
        return "$(status == "checked" ? "compared" : "not decided") with profile `$(c["profile"])`" *
               (reason === nothing ? "" : ": $reason")
    end
    status == "general_limits" && return "judged with general limits (no region)"
    status == "not_covered" && return "not covered$of_region (available: $(join(c["available_regions"], ", ")))"
    status == "skipped" && return c["source"] == "off" ? "turned off (`$(c["setting"])`)" : "no region set"
    status == "checked" || return (status == "inapplicable" ? "not applicable" : "not decided") *
        "$of_region" * (reason === nothing ? "" : " ($(_humanize(reason)))")
    c["check"] == "load_placement" && return "judged$of_region on $(_counted(c["n_checked"], "load bus", "load buses"))"
    # A conductor is found by its name, which alone does not make it comparable.
    found = c["check"] == "conductor_reference" ? "named as a standard conductor" : "comparable"
    "$(c["n_checked"]) of $(_counted(c["n_entities"], c["entity_unit"])) $found$of_region"
end

# Two lines when nothing regional was asked for, else one line per check.
function _render_regional_checks(report, io; markdown=false)
    block = get(report.results, :regional_checks, nothing)
    block === nothing && return
    title = markdown ? "**Regional checks:** " : "  Regional checks: "
    plain(text) = markdown ? text : replace(text, "`" => "")
    if block["region"] === nothing && all(c -> c["source"] == "unset", block["checks"])
        println(io, title, plain("no region set, so transformer and conductor data were not compared with " *
            "regional references."))
        println(io, plain("$(_pre(markdown))Set one with `analyze(net; region=\"AU-QLD\")`, or " *
            "`provenance.region` in a configuration file.\n"))
        return
    end
    println(io, title, block["region"] === nothing ? "no shared region" : "region $(block["region"])", ".",
            markdown ? "\n" : "")
    for c in block["checks"]
        println(io, plain("$(_pre(markdown))- $(_REGIONAL_CHECK_LABELS[c["check"]]): $(_regional_check_text(c))"))
    end
    println(io)
end
