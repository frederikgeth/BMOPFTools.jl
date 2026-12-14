# W.SCALE.ZONE_CURRENT_BASE_FALLBACK and the s_max current scale (#733).
#
# Fixture: the bundled 10 kV / 400 V feeder. Its LV zone (lv0, lv1, lv2) sits
# behind a 400 kVA delta-wye transformer and its cable is rated 250 A, so the
# expected bases are 230.9 V × 250 A, or 400 kVA / 3 phases when the cable
# rating is removed.

using JSON3: JSON3

@testset "Zone current-base fallback Finding" begin
    fixture = joinpath(@__DIR__, "data", "profiler_systems", "eu_tn_four_wire.json")
    clean = parse_bmopf(fixture)
    fallback_codes(r) = [f for f in r.findings
                         if f.code == "W.SCALE.ZONE_CURRENT_BASE_FALLBACK"]
    v_lv = 10000.0 / sqrt(3.0) * 400.0 / 10000.0   # propagated LV voltage base

    @testset "rated zone: no Finding" begin
        report = analyze(clean)
        @test isempty(fallback_codes(report))
        summary = report.results[:provenance]["zone_current_bases"]
        @test summary["status"] == "complete"
        @test summary["n_fallback_zones"] == 0
        @test summary["base_source_counts"]["ampacity"] == 1
        @test summary["base_source_counts"]["fixed"] == 1
    end

    @testset "unrated zone falls back to the transformer rating" begin
        net = deepcopy(clean)
        delete!(net["linecode"]["cable"], "i_max")
        report = analyze(net)
        f = only(fallback_codes(report))
        @test f.severity == WARNING
        @test f.section == :provenance
        @test f.detail["status"] == "fallback"
        @test f.detail["n_fallback_zones"] == 1
        @test f.detail["n_single_bus_fallback_zones"] == 0
        @test f.detail["fallback_bus_share"] ≈ 0.75 rtol=RTOL_IDENTITY
        z = only(f.detail["zones"])
        @test z["zone"] == "lv0"
        @test z["n_buses"] == 3
        @test z["base_source"] == "transformer_rating"
        @test z["n_unrated_branches"] == 2
        # 400 kVA three-phase: S/(3·V_pn) per conductor, so S_base = S/3.
        @test z["s_base"] ≈ 400.0e3 / 3 rtol=RTOL_IDENTITY
        @test z["i_base"] ≈ 400.0e3 / (3 * v_lv) rtol=RTOL_IDENTITY
        # The thermal-limit Finding still names the lines.
        @test any(x.code == "W.PROV.I_MAX_ABSENT" for x in report.findings)

        delete!(net["transformer"]["delta_wye"]["sub"], "s_rating")
        z = only(only(fallback_codes(analyze(net))).detail["zones"])
        @test z["base_source"] == "default"
        @test z["s_base"] == 1.0e6
    end

    @testset "an s_max-only zone is not a fallback" begin
        net = deepcopy(clean)
        delete!(net["linecode"]["cable"], "i_max")
        net["linecode"]["cable"]["s_max"] = fill(50.0e3, 4)
        @test isempty(fallback_codes(analyze(net)))
        b = BMOPFTools.zonal_ampacity_bases(net)
        lv = only(z for z in b["zones"] if z["zone"] == "lv0")
        @test lv["base_source"] == "ampacity"
        # s_max / V_base per conductor, times V_base: the s_max itself.
        @test lv["s_base"] ≈ 50.0e3 rtol=RTOL_IDENTITY
        @test lv["i_base"] ≈ 50.0e3 / v_lv rtol=RTOL_IDENTITY
        # i_max takes precedence over s_max, as in the OPF.
        net["linecode"]["cable"]["i_max"] = fill(100.0, 4)
        b = BMOPFTools.zonal_ampacity_bases(net)
        @test only(z for z in b["zones"] if z["zone"] == "lv0")["i_base"] ≈
              100.0 rtol=RTOL_IDENTITY
    end

    @testset "single-bus zones are counted, not raised" begin
        net = deepcopy(clean)
        # A second transformer feeding a bus with no branch.
        net["bus"]["lone"] = deepcopy(net["bus"]["lv0"])
        tx = deepcopy(net["transformer"]["delta_wye"]["sub"])
        tx["bus_to"] = "lone"
        net["transformer"]["delta_wye"]["sub2"] = tx
        report = analyze(net)
        @test isempty(fallback_codes(report))
        summary = report.results[:provenance]["zone_current_bases"]
        @test summary["n_single_bus_fallback_zones"] == 1
        @test summary["n_fallback_zones"] == 0
        @test summary["base_source_counts"]["transformer_rating"] == 1
    end

    @testset "indeterminate on data the bases cannot use" begin
        net = deepcopy(clean)
        net["voltage_source"]["grid"]["v_magnitude"] = ["bad", "bad", "bad"]
        findings = Finding[]
        summary = BMOPFTools._check_zone_current_bases(net, findings)
        @test summary["status"] == "indeterminate"
        @test isempty(findings)
        # A non-Boolean switch state reaches `&&` in the zone partition.
        net = deepcopy(clean)
        net["bus"]["lv3"] = deepcopy(net["bus"]["lv2"])
        net["switch"] = Dict{String,Any}("s" => Dict{String,Any}(
            "bus_from" => "lv2", "bus_to" => "lv3",
            "terminal_map_from" => ["a", "b", "c", "n"],
            "terminal_map_to" => ["a", "b", "c", "n"], "open_switch" => "false"))
        @test BMOPFTools._check_zone_current_bases(net, Finding[])["status"] ==
              "indeterminate"
    end

    @testset "Finding detail serializes" begin
        net = deepcopy(clean)
        delete!(net["linecode"]["cable"], "i_max")
        f = only(fallback_codes(analyze(net)))
        back = JSON3.read(JSON3.write(f.detail), Dict{String,Any})
        @test back == f.detail
        @test haskey(explain_finding(
            "W.SCALE.ZONE_CURRENT_BASE_FALLBACK"), "meaning")
    end
end
