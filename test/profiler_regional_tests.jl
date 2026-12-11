# Regional system fixtures (test/data/profiler_systems) through analyze.

using Test
using BMOPFTools
isdefined(@__MODULE__, :_PG_PF) || include("profiler_test_helpers.jl")

@testset "Profiler: regional systems" begin
    @testset "regional fixtures are current with their generator" begin
        dir = joinpath(@__DIR__, "data", "profiler_systems")
        names = sort!([f for f in readdir(dir) if endswith(f, ".json")])
        @test names == ["au_men_four_wire.json", "eu_tn_four_wire.json",
            "it_delta_island_capacitive.json", "it_delta_island_unreferenced.json",
            "jp_three_wire_v_connection.json", "na_high_leg_open_delta.json",
            "na_mgn_split_phase.json"]
        for f in names
            net = parse_bmopf(joinpath(dir, f))
            @test haskey(net, "terminal_conventions")
            @test net["meta"]["license"] == "CC-BY-4.0"
        end
    end

    @testset "well-formed regional systems raise no error and no warning" begin
        for name in ("na_mgn_split_phase", "na_high_leg_open_delta", "eu_tn_four_wire",
                     "it_delta_island_capacitive", "jp_three_wire_v_connection",
                     "au_men_four_wire")
            report = _pg_analyze(_pg_sys(name))
            @testset "$name" begin
                @test isempty(errors(report))
                @test isempty(warnings(report))
                @test report.results[:connectivity]["is_radial"]
                @test report.results[:integrity]["n_without_reference"] == 0
            end
        end
    end

    @testset "North American MGN primary with a split-phase service" begin
        report = _pg_analyze(_pg_sys("na_mgn_split_phase"))
        conn = report.results[:connectivity]
        @test conn["n_split_phase_zones"] == 1 && conn["n_swer_zones"] == 0
        @test _pg_zone(report, "svc")["topology"] == "split_phase"
        # The single-phase lateral shares the three-phase feeder's zone.
        @test _pg_zone(report, "sub")["topology"] == "three_phase"
        vmap = report.results[:voltage_levels]["bus_voltage_map"]
        @test vmap["svc"] ≈ 120.0 && vmap["lat"] ≈ 7200.0
        split = only(f for f in report.findings if f.code == "I.PROV.SPLIT_PHASE_ZONE")
        @test split.detail["legs"] == ["a", "b"] && isempty(split.detail["high_leg"])
        g = report.results[:provenance]["grounding"]
        @test g["n_floating"] == 0 && g["n_grounding_points"] >= 4
    end

    # Practices that are standard somewhere must not be reported as defects
    # merely because they are unusual elsewhere.
    @testset "a real system voltage alone is not an OpenDSS default fingerprint" begin
        _codes(r) = [f.code for f in r.findings]
        for name in ("na_mgn_split_phase", "na_high_leg_open_delta")
            report = _pg_analyze(_pg_sys(name))
            # 12.47 kV is the design primary voltage of these hand-authored cases.
            @test !("I.PROV.DSS_DEFAULT_KV" in _codes(report))
            d = report.results[:provenance]["opendss_defaults"]
            @test !isempty(d["default_voltage_matches"]) && !d["default_voltage_reported"]
        end
        # Another OpenDSS default in the same case corroborates the suspicion.
        net = _pg_sys("na_mgn_split_phase")
        l = first(values(net["load"]))
        l["q_nom"] = l["p_nom"] .* tan(acos(0.88))
        kv = only(f for f in _pg_analyze(net).findings if f.code == "I.PROV.DSS_DEFAULT_KV")
        @test kv.detail["corroboration"] == "other_default_fingerprint"
        # So does a recorded OpenDSS import. Each lineage record `from_dss`
        # keeps is sufficient on its own.
        imported = _pg_dss("pf_combined_3ph_split.dss")
        format = imported["_meta"]["powerio_source_metadata"]["source_format"]
        @test imported["_meta"]["powerio_source"] isa AbstractString
        for lineage in (Dict{String,Any}("powerio_source_metadata" => Dict{String,Any}("source_format" => format)),
                        Dict{String,Any}("powerio_source" => "/cases/feeder/Master.DSS"),
                        Dict{String,Any}("opendss_ground_references" => Any[]))
            net = _pg_sys("na_mgn_split_phase")
            net["_meta"] = lineage
            kv = only(f for f in _pg_analyze(net).findings if f.code == "I.PROV.DSS_DEFAULT_KV")
            @test kv.detail["corroboration"] == "opendss_lineage"
            @test kv.detail["matched_voltage_v"] == [12470.0]
            @test !isempty(kv.detail["components"])
        end
        # Metadata of another origin is not lineage.
        net = _pg_sys("na_mgn_split_phase")
        net["_meta"] = Dict{String,Any}("powerio_source" => "/cases/feeder.json",
            "powerio_source_metadata" => Dict{String,Any}("source_format" => "matpower"))
        @test !any(f -> f.code == "I.PROV.DSS_DEFAULT_KV", _pg_analyze(net).findings)
        # A real import keeps the fingerprint with no hand-set marker, also
        # when the ground-reference record is absent.
        delete!(imported["_meta"], "opendss_ground_references")
        kv = only(f for f in _pg_analyze(imported).findings if f.code == "I.PROV.DSS_DEFAULT_KV")
        @test kv.detail["corroboration"] == "opendss_lineage"
        # A regional fingerprint setting reports the voltage it matched.
        net = _pg_sys("au_men_four_wire")
        net["_meta"] = Dict{String,Any}("powerio_source" => "/cases/au/Master.dss")
        @test !any(f -> f.code == "I.PROV.DSS_DEFAULT_KV", _pg_analyze(net).findings)
        config = deepcopy(BMOPFTools._DEFAULT_CONFIG)
        config["provenance"]["dss_defaults"]["kv_v"] = 11000.0
        report = redirect_stderr(devnull) do
            analyze(net; config=config)
        end
        kv = only(f for f in report.findings if f.code == "I.PROV.DSS_DEFAULT_KV")
        @test kv.detail["matched_voltage_v"] == [11000.0]
        @test 11000.0 in kv.detail["fingerprint_voltage_v"]
        @test !(12470.0 in kv.detail["fingerprint_voltage_v"])
    end

    @testset "a delta-fed LV section is three-wire by construction" begin
        it() = _pg_sys("it_delta_island_capacitive")
        context(net) = BMOPFTools._linecode_use_context(net, voltage_level_analysis(net, Finding[]))["cable"]
        codes(net) = [f.code for f in _pg_analyze(net).findings]

        report = _pg_analyze(it())
        kr = only(f for f in report.findings if f.code == "I.PROV.IMPEDANCE_TRANSFORM_KR")
        guide = kr.detail["interpretation"]
        @test [h["id"] for h in guide["implications"]] == ["delta_fed_three_wire_context"]
        c = guide["supporting_context"]["cable"]
        @test c["n_lv_delta_fed_lines"] == 1 && c["lv_delta_fed_line_ids"] == ["run"]
        @test c["n_lv_without_neutral_lines"] == 0
        @test !("I.PROV.KRON_LIKELY" in [f.code for f in report.findings])
        supply = BMOPFTools._section_supply(it())
        @test supply["mv"] == :other && supply["it0"] == supply["it1"] == :delta_fed

        # The same feeder behind a wye secondary keeps the neutral-rise reading.
        net = it()
        net["transformer"]["delta_wye"] = pop!(net["transformer"], "wye_delta")
        @test context(net)["n_lv_delta_fed_lines"] == 0
        @test context(net)["n_lv_without_neutral_lines"] == 1
        @test BMOPFTools._kron_context_kind(context(net)) == "lv_without_neutral"
        @test "I.PROV.KRON_LIKELY" in codes(net)

        # The supply is read from the winding that lands in the section, so an
        # n_winding unit with a DELTA secondary is delta-fed too ...
        nwinding(secondary) = begin
            net = it()
            unit = pop!(net["transformer"], "wye_delta")["iso"]
            net["transformer"]["n_winding"] = Dict{String,Any}("iso" => Dict{String,Any}(
                "s_rating" => unit["s_rating"],
                "windings" => Any[
                    Dict{String,Any}("bus" => "mv", "terminal_map" => ["a", "b", "c", "n"],
                        "v_nom" => 10000.0 / sqrt(3), "configuration" => "WYE"),
                    Dict{String,Any}("bus" => "it0", "terminal_map" => ["a", "b", "c"],
                        "v_nom" => 400.0, "configuration" => secondary)]))
            net
        end
        @test BMOPFTools._section_supply(nwinding("DELTA"))["it1"] == :delta_fed
        @test context(nwinding("DELTA"))["n_lv_delta_fed_lines"] == 1
        @test context(nwinding("DELTA"))["n_lv_without_neutral_lines"] == 0
        # ... and one with a WYE secondary is not.
        @test BMOPFTools._section_supply(nwinding("WYE"))["it1"] == :other

        # A separately sourced feeder at the same nominal voltage does not
        # inherit the delta supply of the island next to it.
        net = it()
        for b in ("s0", "s1")
            net["bus"][b] = Dict{String,Any}("terminal_names" => ["a", "b", "c"])
        end
        net["voltage_source"]["local"] = merge(deepcopy(net["voltage_source"]["grid"]),
            Dict{String,Any}("bus" => "s0", "v_magnitude" => fill(400.0 / sqrt(3), 3)))
        net["line"]["feeder"] = merge(deepcopy(net["line"]["run"]),
            Dict{String,Any}("bus_from" => "s0", "bus_to" => "s1"))
        supply = BMOPFTools._section_supply(net)
        @test supply["it1"] == :delta_fed && supply["s1"] == :other
        c = context(net)
        @test c["lv_delta_fed_line_ids"] == ["run"]
        @test c["lv_without_neutral_line_ids"] == ["feeder"]
        @test BMOPFTools._kron_context_kind(c) == "lv_without_neutral"
        found = _pg_analyze(net)
        @test any(f -> f.code == "I.PROV.KRON_LIKELY", found.findings)
        level = found.results[:provenance]["wires_by_level"]["LV_231V"]
        @test !level["delta_fed"] && level["n_delta_fed_buses"] == 2

        # The supply side is the side nearer a source, not the first winding
        # or `bus_from`: entering the same unit in the other order changes
        # neither the classification nor the Findings.
        reversed = nwinding("DELTA")
        reverse!(reversed["transformer"]["n_winding"]["iso"]["windings"])
        @test BMOPFTools._section_supply(reversed)["it1"] == :delta_fed
        @test context(reversed)["n_lv_delta_fed_lines"] == 1
        @test !("I.PROV.KRON_LIKELY" in codes(reversed))
        reversed = nwinding("WYE")
        reverse!(reversed["transformer"]["n_winding"]["iso"]["windings"])
        @test BMOPFTools._section_supply(reversed)["it1"] == :other
        # A wye_delta unit fed from its delta side supplies through its wye
        # winding, so the far section is not delta-fed.
        net = it()
        unit = net["transformer"]["wye_delta"]["iso"]
        net["voltage_source"]["grid"]["bus"] = "it0"
        supply = BMOPFTools._section_supply(net)
        @test supply["it0"] == :other && supply["mv"] == :other
        net["transformer"]["delta_wye"] = Dict{String,Any}("iso" => merge(unit,
            Dict{String,Any}("bus_from" => unit["bus_to"], "bus_to" => unit["bus_from"])))
        delete!(net["transformer"], "wye_delta")
        @test BMOPFTools._section_supply(net)["mv"] == :other

        # With no path to a source, nothing is concluded, and both hints say so
        # instead of one going quiet while the other asserts a reduction.
        net = it()
        empty!(net["transformer"])
        @test BMOPFTools._section_supply(net)["it0"] == :unresolved
        net = it()
        delete!(net["voltage_source"], "grid")
        net["bus"]["it0"]["v_declared"] = 230.0; net["bus"]["it1"]["v_declared"] = 230.0
        @test all(==(:unresolved), values(BMOPFTools._section_supply(net)))
        f = Finding[]
        wires = BMOPFTools._wires_by_level(net, f,
            Dict{String,Any}("levels" => Dict{String,Any}("LV" => Dict{String,Any}(
                "buses" => ["it0", "it1"], "nominal_v" => 230.0))))
        likely = only(x for x in f if x.code == "I.PROV.KRON_LIKELY")
        @test likely.detail["supply_status"] == "unresolved"
        @test [h["id"] for h in likely.detail["interpretation"]["implications"]] == ["supply_unresolved"]
        @test wires["LV"]["n_supply_unresolved_buses"] == 2 && !wires["LV"]["delta_fed"]
        # An established non-delta supply keeps the usual reading.
        net = it()
        net["transformer"]["delta_wye"] = pop!(net["transformer"], "wye_delta")
        likely = only(x for x in _pg_analyze(net).findings if x.code == "I.PROV.KRON_LIKELY")
        @test likely.detail["supply_status"] == "not_delta_fed"
        @test "neutral_assumed_grounded" in [h["id"] for h in likely.detail["interpretation"]["implications"]]
        # Two sections tied by a transformer at the same distance from the
        # source have no established direction between them.
        net = it()
        net["bus"]["it2"] = deepcopy(net["bus"]["it0"])
        net["transformer"]["wye_delta"]["second"] = merge(deepcopy(net["transformer"]["wye_delta"]["iso"]),
            Dict{String,Any}("bus_to" => "it2"))
        net["transformer"]["delta_wye"] = Dict{String,Any}("tie" => merge(
            deepcopy(net["transformer"]["wye_delta"]["iso"]),
            Dict{String,Any}("bus_from" => "it1", "bus_to" => "it2")))
        supply = BMOPFTools._section_supply(net)
        @test supply["it0"] == :unresolved && supply["it2"] == :unresolved
    end

    @testset "a SWER isolating transformer may step up" begin
        swer() = redirect_stderr(devnull) do
            from_dss(joinpath(@__DIR__, "data", "SWER", "Master.dss"))
        end
        step_up(net) = [f.component_id for f in _pg_analyze(net).findings if f.code == "W.DOM.XFMR_STEP_UP"]
        # 11 kV line-to-line onto the 12.7 kV earth-return line.
        net = swer()
        net["transformer"]["single_phase"]["iso"]["v_nom_from"] = 11000.0
        for vs in values(net["voltage_source"])
            vs["v_magnitude"] = vs["v_magnitude"] .* 0.5
        end
        report = _pg_analyze(net)
        zone = only(f for f in report.findings if f.code == "I.PROV.SWER_ZONE")
        # The evidence is the modeled topology, not an established return path.
        @test zone.detail["evidence"] == "modeled_single_wire_topology"
        @test isempty(step_up(net))
        # A swapped nameplate on a transformer feeding an ordinary LV service
        # is still reported.
        net = swer()
        dx1 = net["transformer"]["single_phase"]["dx1"]
        dx1["v_nom_from"], dx1["v_nom_to"] = dx1["v_nom_to"], dx1["v_nom_from"]
        @test step_up(net) == ["dx1"]
    end
end
