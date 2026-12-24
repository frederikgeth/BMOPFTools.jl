# Scale-only current inference for zonal scaling (#733).
#
# Fixture: the bundled 10 kV / 400 V feeder with its 250 A cable rating
# removed. Its linecode has R₁₁ = 0.3 mΩ/m and mutual resistances of 0.05 mΩ/m
# (the earth return at 50 Hz), which leaves 0.25 mΩ/m; the heuristic table
# matches that to the 70 mm² row (0.268 mΩ/m, 220 A underground). The adjacent-bound pass
# sees the 400 kVA transformer, whose rated LV current is
# 400 kVA / (√3 × 400 V) = 577.35 A.

using JSON3: JSON3

@testset "Current-scale hints (scale-only inference)" begin
    fixture = joinpath(@__DIR__, "data", "profiler_systems", "eu_tn_four_wire.json")
    clean = parse_bmopf(fixture)
    unrated = deepcopy(clean)
    delete!(unrated["linecode"]["cable"], "i_max")
    v_lv = 10000.0 / sqrt(3.0) * 400.0 / 10000.0   # propagated LV voltage base
    hints_of(net) = get(get(get(net, "meta", Dict()), "provenance", Dict()),
                        "current_scale_hints", Dict())
    thermal_recipe(mode) = AugmentationRecipe(apply_thermal=true, thermal_mode=mode,
        thermal_min_confidence=:low)
    without_meta(net) = (n = deepcopy(net); delete!(n, "meta"); n)

    @testset "thermal pass: scale hint instead of i_max" begin
        enforced, _ = augment_case(unrated; recipe=thermal_recipe(:enforce))
        scaled, mf = augment_case(unrated; recipe=thermal_recipe(:scale_only))
        @test enforced["linecode"]["cable"]["i_max"] == fill(220.0, 4)
        @test !haskey(scaled["linecode"]["cable"], "i_max")
        hint = hints_of(scaled)["linecode"]["cable"]
        @test hint["i_scale_A"] == enforced["linecode"]["cable"]["i_max"]
        @test hint["enforced"] === false
        @test hint["rule"] == "heuristic_ampacity_estimate"
        est = scaled["meta"]["provenance"]["thermal_estimates"]["cable"]
        @test est["enforced"] === false
        @test est["i_scale_A"] == fill(220.0, 4)
        @test !haskey(est, "i_max_A")
        @test any(e -> e.component_id == "cable" && e.field == "current_scale_hint",
                  mf.entries)
        @test !any(e -> e.field == "i_max", mf.entries)
        # No thermal limit is added: apart from meta, the scale-only result
        # equals the same augmentation with the thermal pass off.
        reference, _ = augment_case(unrated;
            recipe=AugmentationRecipe(apply_thermal=false))
        @test without_meta(scaled) == without_meta(reference)
        @test without_meta(enforced) != without_meta(reference)
    end

    @testset "zonal bases read the hint; no fallback Finding" begin
        scaled, _ = augment_case(unrated; recipe=thermal_recipe(:scale_only))
        lv = only(z for z in BMOPFTools.zonal_ampacity_bases(scaled)["zones"]
                  if z["zone"] == "lv0")
        @test lv["base_source"] == "inferred_scale"
        @test lv["s_base"] ≈ v_lv * 220.0 rtol=RTOL_IDENTITY
        @test (lv["n_rated_branches"], lv["n_unrated_branches"],
               lv["n_hinted_branches"]) == (0, 2, 2)
        report = analyze(scaled)
        @test !any(f -> f.code == "W.SCALE.ZONE_CURRENT_BASE_FALLBACK", report.findings)
        @test report.results[:provenance]["zone_current_bases"][
            "base_source_counts"]["inferred_scale"] == 1
        # The thermal limit is still missing, and still reported.
        @test any(f -> f.code == "W.PROV.I_MAX_ABSENT", report.findings)

        # Sparse ratings: the R₁₁ estimate is within this factor of the true
        # 250 A rating. The scale only has to keep currents of order one; a
        # factor of 1.25 is a neighboring row of the heuristic table.
        sparse_scale_factor = 1.25
        true_base = only(z for z in BMOPFTools.zonal_ampacity_bases(clean)["zones"]
                         if z["zone"] == "lv0")["s_base"]
        @test 1 / sparse_scale_factor <= lv["s_base"] / true_base <= sparse_scale_factor

        # A real rating always wins over a hint.
        scaled["linecode"]["cable"]["i_max"] = fill(250.0, 4)
        lv = only(z for z in BMOPFTools.zonal_ampacity_bases(scaled)["zones"]
                  if z["zone"] == "lv0")
        @test lv["base_source"] == "ampacity"
        @test lv["s_base"] ≈ true_base rtol=RTOL_IDENTITY
    end

    @testset "hints survive a write/parse round trip" begin
        scaled, _ = augment_case(unrated; recipe=thermal_recipe(:scale_only))
        path = tempname() * ".json"
        write_bmopf(scaled, path)
        back = parse_bmopf(path)
        @test hints_of(back)["linecode"]["cable"]["i_scale_A"] == fill(220.0, 4)
        @test BMOPFTools.zonal_ampacity_bases(back)["power_bases"] ==
              BMOPFTools.zonal_ampacity_bases(scaled)["power_bases"]
        rm(path; force=true)
    end

    @testset "adjacent-bound pass: scale hint instead of i_max" begin
        enforced, _ = fix_case(unrated; recipe=FixRecipe(
            apply_adjacent_current_bounds=true))
        scaled, mf = fix_case(unrated; recipe=FixRecipe(
            apply_adjacent_current_bounds=true,
            adjacent_current_bound_mode=:scale_only))
        i_xfmr = 400.0e3 / (sqrt(3.0) * 400.0)
        @test enforced["line"]["f1"]["i_max"] ≈ fill(i_xfmr, 4) rtol=RTOL_IDENTITY
        @test !haskey(scaled["line"]["f1"], "i_max")
        @test hints_of(scaled)["line"]["f1"]["i_scale_A"] ≈ fill(i_xfmr, 4) rtol=RTOL_IDENTITY
        # f2 has no rated neighbor: nothing to infer, in either mode.
        @test !haskey(hints_of(scaled)["line"], "f2")
        @test any(e -> e.component_id == "f1" && e.field == "current_scale_hint",
                  mf.entries)
        lv = only(z for z in BMOPFTools.zonal_ampacity_bases(scaled)["zones"]
                  if z["zone"] == "lv0")
        @test lv["base_source"] == "inferred_scale"
        @test lv["i_base"] ≈ i_xfmr rtol=RTOL_IDENTITY
        @test lv["n_hinted_branches"] == 1

        # A line rated through its linecode needs no hint.
        rated, _ = fix_case(clean; recipe=FixRecipe(
            apply_adjacent_current_bounds=true,
            adjacent_current_bound_mode=:scale_only))
        @test isempty(get(hints_of(rated), "line", Dict()))
    end

    @testset "a line's own hint takes precedence over its linecode's" begin
        net = deepcopy(unrated)
        BMOPFTools._write_current_scale_hint!(net, "linecode", "cable",
            fill(100.0, 4), "test", "")
        BMOPFTools._write_current_scale_hint!(net, "line", "f1",
            fill(300.0, 4), "test", "")
        lv = only(z for z in BMOPFTools.zonal_ampacity_bases(net)["zones"]
                  if z["zone"] == "lv0")
        # f1 uses its own 300 A hint, f2 the linecode's 100 A: the max is 300 A.
        @test lv["i_base"] ≈ 300.0 rtol=RTOL_IDENTITY
    end

    @testset "invalid modes are rejected" begin
        @test_throws ArgumentError augment_case(unrated;
            recipe=AugmentationRecipe(apply_thermal=true, thermal_mode=:hint))
        @test_throws ArgumentError fix_case(unrated; recipe=FixRecipe(
            apply_adjacent_current_bounds=true, adjacent_current_bound_mode=:hint))
        # A typo is caught even when the pass is off.
        @test_throws ArgumentError augment_case(unrated; recipe=AugmentationRecipe(
            apply_thermal=false, thermal_mode=:hint))
        @test_throws ArgumentError fix_case(unrated; recipe=FixRecipe(
            adjacent_current_bound_mode=:scale))
    end
end
