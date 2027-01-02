# The shared region of the checks that compare a case with regional reference data
# (`analyze(net; region)`, `provenance.region`), and the block of the report that
# says which of them ran. What a region covers is read from the `region` fields of
# the data files, not from the lookups under test.

using Test
using BMOPFTools
import JSON3
import TOML

module RegionalChecksTests
using BMOPFTools
import TOML
case(name) = parse_bmopf(joinpath(@__DIR__, "data", "profiler_systems", name * ".json"))
block(report) = report.results[:regional_checks]
row(report, check) = only(c for c in block(report)["checks"] if c["check"] == check)
codes(report) = sort([f.code for f in report.findings])
terminal(report) = sprint(io -> BMOPFTools.render_terminal(report, io))
markdown(report) = sprint(io -> BMOPFTools.render_markdown(report, io))
function config(; shared="", kw...)
    cfg = load_config(); cfg["provenance"]["region"] = shared
    for (check, region) in kw
        cfg["provenance"][String(check)]["region"] = region
    end
    cfg
end
# The regions a data file declares for its series (and its conductors).
function declared(file, tables)
    data = TOML.parsefile(joinpath(pkgdir(BMOPFTools), "data", file))
    Set(String(e["region"]) for t in tables for e in values(data[t]))
end
# The transformer of the case with its leakage reactance tripled.
function tripled(net)
    out = deepcopy(net); t = out["transformer"]["delta_wye"]["sub"]
    for k in ("x_series_from", "x_series_to"); t[k] *= 3; end
    out
end
end
const _RC = RegionalChecksTests

@testset "Regional checks" begin
    au = _RC.case("au_men_four_wire")
    Z, XR = "W.PROV.XFMR_Z_ATYPICAL", "W.PROV.XFMR_XR_ATYPICAL"

    @testset "every region code runs through the shared setting" begin
        # `UK` in the transformer file and `GB` in the conductor file are one country.
        iso(codes) = Set(replace(c, r"^UK" => "GB") for c in codes)
        units = iso(_RC.declared("transformer_types.toml", ["series"]))
        conductors = iso(_RC.declared("conductor_types.toml", ["series"]))
        @test units == Set(["AU-QLD", "AU-WA", "EU", "GB", "US"])
        above(code, regions) = any(r -> code == r || startswith(code, r * "-"), regions)
        below(code, regions) = any(r -> startswith(r, code * "-"), regions)
        for region in ("AU", "AU-QLD", "AU-WA", "AU-VIC", "GB", "UK", "GB-NGED", "US", "EU", "DE", "NZ", "JP")
            code = replace(region, r"^UK" => "GB")
            report = analyze(au; region)
            @testset "$region" begin
                covered = above(code, units) || below(code, units)
                @test _RC.row(report, "transformer_reference")["status"] == (covered ? "checked" : "not_covered")
                @test _RC.row(report, "conductor_reference")["status"] ==
                      (above(code, conductors) ? "checked" : "not_covered")
                @test _RC.block(report)["region"] == region
                @test all(c -> c["check"] == "earthing_profile" || c["source"] == "shared", _RC.block(report)["checks"])
            end
        end
    end

    @testset "a case that fits its region, and one that does not" begin
        # The fixture carries the data of one Western Australian unit, which
        # Queensland does not have.
        fits = analyze(au; region="AU-WA")
        @test fits.results[:provenance]["transformer_reference"]["by_transformer"]["delta_wye/sub"]["unit"] ==
              "AU-WA-HP-3P-Dyn1-415V-200kVA"
        @test _RC.row(fits, "transformer_reference")["n_checked"] == 1
        @test _RC.codes(fits) == _RC.codes(analyze(au))
        for region in ("AU-WA", "AU")       # pooling the two states does not hide the error
            off = analyze(_RC.tripled(au); region)
            @test Set(c for c in _RC.codes(off) if startswith(c, "W.PROV.XFMR")) == Set([Z, XR])
        end
        other = analyze(au; region="AU-QLD")
        @test _RC.row(other, "transformer_reference")["n_checked"] == 0
        @test "I.PROV.XFMR_REFERENCE_UNMATCHED" in _RC.codes(other)
        @test occursin("0 of 1 transformer comparable", _RC.terminal(other))
    end

    @testset "AU stands for its states, a state not for another" begin
        reference(region) = analyze(au; region).results[:provenance]["transformer_reference"]
        @test reference("AU")["by_transformer"] == reference("AU-WA")["by_transformer"]
        # At 433 V only the Queensland units fit, and `AU` finds them as well.
        qld = deepcopy(au)
        qld["transformer"]["delta_wye"]["sub"]["v_nom_to"] *= 433 / 415
        units(region) = get(analyze(qld; region).results[:provenance]["transformer_reference"]["by_transformer"]["delta_wye/sub"],
                            "band_units", String[])
        @test !isempty(units("AU")) && all(startswith("AU-QLD-"), units("AU"))
        @test units("AU") == units("AU-QLD") && isempty(units("AU-WA"))
        vic = reference("AU-VIC")
        @test vic["status"] == "not_covered" && vic["available_regions"] == ["AU-QLD", "AU-WA", "EU", "UK", "US"]
        # A suffix of a covered region uses the data of that region.
        @test reference("AU-WA-SWIS")["by_transformer"] == reference("AU-WA")["by_transformer"]
        # Passes that write values and the public lookups still need the region of one unit.
        @test_throws ArgumentError match_transformer_unit(au, "delta_wye", "sub"; region="AU")
    end

    @testset "GB and UK, in any case" begin
        eu = _RC.case("eu_tn_four_wire")
        reference(region) = analyze(eu; region).results[:provenance]["transformer_reference"]["by_transformer"]
        for region in ("UK", "gb", " uk ", "GB-NGED")
            @test isequal([(k, v["status"], get(v, "band_units", nothing)) for (k, v) in reference(region)],
                          [(k, v["status"], get(v, "band_units", nothing)) for (k, v) in reference("GB")])
        end
        # The checks' own keys accept both spellings too.
        for region in ("UK", "GB"), check in (:transformer_reference, :conductor_reference)
            report = analyze(eu; config=_RC.config(; check => region))
            @test _RC.row(report, String(check))["status"] == "checked"
        end
    end

    @testset "precedence" begin
        report = analyze(au; config=_RC.config(shared="US", transformer_reference="AU-WA",
                                               conductor_reference="none"))
        @test _RC.block(report)["region"] == "US"
        r = _RC.row(report, "transformer_reference")
        @test (r["region"], r["source"], r["n_checked"]) == ("AU-WA", "check", 1)
        r = _RC.row(report, "conductor_reference")
        @test (r["status"], r["region"], r["source"]) == ("skipped", nothing, "off")
        for text in (_RC.terminal(report), _RC.markdown(report))
            @test occursin("comparable for AU-WA", text) && occursin("standard conductors: turned off", text)
        end
        # The keyword is the shared setting. It may repeat the configuration, not contradict it.
        given = _RC.config(shared="GB")
        @test _RC.block(analyze(au; region="uk", config=given))["region"] == "UK"
        @test_throws ArgumentError analyze(au; region="AU", config=given)
        @test_throws ArgumentError analyze(au; region="", config=given)
        # Partial configurations built by hand work as well.
        for partial in (Dict{String,Any}("domain_rules" => load_config()["domain_rules"]),
                        Dict{String,Any}("domain_rules" => load_config()["domain_rules"],
                                         "provenance" => Dict{String,Any}("region" => "AU-WA")))
            before = deepcopy(partial)
            report = analyze(au; region="AU-WA", config=partial)
            @test _RC.row(report, "transformer_reference")["n_checked"] == 1
            @test partial == before
        end
    end

    @testset "errors" begin
        @test_throws ArgumentError analyze(au; region="Britain")
        @test_throws ArgumentError analyze(au; region="none")
        # A region no data covers is an error only for the check that asked for it.
        for check in (:transformer_reference, :conductor_reference)
            err = try analyze(au; config=_RC.config(; check => "NZ")); nothing catch e; e end
            @test err isa ArgumentError && occursin("provenance.$check.region", err.msg) && occursin("none", err.msg)
            bad = Dict{String,Any}("provenance" => Dict{String,Any}(String(check) => Dict{String,Any}("region" => nothing)))
            @test_throws ArgumentError provenance_analysis(au, Finding[]; config=bad)
        end
        @test_throws ArgumentError provenance_analysis(au, Finding[];
            config=Dict{String,Any}("provenance" => Dict{String,Any}("region" => nothing)))
    end

    @testset "a call without a region is unchanged, and the caller's configuration too" begin
        cfg = load_config()
        report = analyze(au; region="AU-WA", config=cfg)
        @test cfg == load_config()
        @test report.results[:config]["overrides"] == Dict{String,Any}("provenance.region" => "AU-WA")
        @test isempty(analyze(au).results[:config]["overrides"])
        for name in ("au_men_four_wire", "eu_tn_four_wire", "na_mgn_split_phase", "jp_three_wire_v_connection")
            report = analyze(_RC.case(name))
            @test !any(f -> startswith(f.code, r"[WI]\.PROV\.(XFMR|CONDUCTOR)_"), report.findings)
            @test all(c -> c["source"] == "unset", _RC.block(report)["checks"])
            @test !any(c -> occursin("regional", c["check"]), report.results[:assessment]["checks"])
            for text in (_RC.terminal(report), _RC.markdown(report))
                @test count("Regional checks:", text) == 1 && occursin("no region set", text)
            end
        end
    end

    @testset "passes called directly read the shared region" begin
        findings = Finding[]
        result = provenance_analysis(_RC.tripled(au), findings; config=_RC.config(shared="AU-WA"))
        @test result["transformer_reference"]["status"] == "checked"
        @test Z in [f.code for f in findings]
        levels = voltage_level_analysis(au, Finding[])
        areas = service_area_analysis(au, Finding[]; voltage_levels=levels, config=_RC.config(shared="UK"))
        @test (areas["load_placement"]["region"], areas["load_placement"]["customers_per_connection"]) == ("UK", 2)
        areas = service_area_analysis(au, Finding[]; voltage_levels=levels,
                                      config=_RC.config(shared="UK", load_placement="AU"))
        @test (areas["load_placement"]["region"], areas["load_placement"]["customers_per_connection"]) == ("AU", 1)
    end

    @testset "a transformer without reference units is counted, not hidden" begin
        net = parse_bmopf(joinpath(@__DIR__, "data", "ideal_nwinding.json"))
        @test collect(keys(net["transformer"])) == ["n_winding"]
        report = analyze(net; region="US")
        r = _RC.row(report, "transformer_reference")
        @test (r["n_checked"], r["n_entities"]) == (0, length(net["transformer"]["n_winding"]))
        @test occursin("0 of 1 transformer comparable", _RC.terminal(report))
    end

    @testset "load placement and earthing practice in the block" begin
        # 100 load buses, enough for the placement check to decide.
        street = parse_bmopf(joinpath(@__DIR__, "data", "load_placement", "piled_100_load_buses.json"))
        r = _RC.row(analyze(street), "load_placement")
        @test (r["status"], r["source"], r["n_checked"]) == ("general_limits", "unset", 100)
        report = analyze(street; region="GB")
        @test _RC.row(report, "load_placement")["status"] == "checked"
        @test occursin("judged on 100 load buses", _RC.terminal(report))
        @test _RC.row(analyze(au), "load_placement")["status"] == "inapplicable"
        cfg = load_config(); cfg["provenance"]["earthing"]["profile"] = "western_power_2018"
        report = analyze(au; config=cfg)
        r = _RC.row(report, "earthing_profile")
        @test (r["status"], r["profile"]) == ("checked", "western_power_2018")
        # A region never selects a profile.
        @test _RC.row(analyze(au; region="AU-WA"), "earthing_profile")["status"] == "skipped"
        text = _RC.terminal(report)
        @test occursin("no shared region", text) && occursin("compared with profile western_power_2018", text)
        @test occursin("standard conductors: no region set", text)
    end

    @testset "serialization" begin
        mktempdir() do dir
            path = joinpath(dir, "region.toml")
            write(path, "[provenance]\nregion = \"NZ\"\n")
            report = analyze(au; config=load_config(path))
            for text in (_RC.terminal(report), _RC.markdown(report))
                @test occursin("not covered (available: AU-QLD, AU-WA, EU, UK, US)", text)
                lines = split(text, '\n'); at = findfirst(l -> occursin("Regional checks:", l), lines)
                @test !any(l -> occursin("nothing", l), lines[at:at+6])
            end
            json = JSON3.read(sprint(io -> BMOPFTools.render_json(report, io)))
            sent = JSON3.read(JSON3.write(execute_analysis(au; config_path=path, result_sections=["regional_checks"])))
            for checks in (json.results.regional_checks, sent.result.results.regional_checks)
                @test checks.region == "NZ" && length(checks.checks) == 4
                @test checks.checks[1].status == "not_covered" && "US" in checks.checks[1].available_regions
            end
        end
    end
end
