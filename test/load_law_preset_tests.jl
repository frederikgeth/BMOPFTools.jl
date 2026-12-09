# Literature ZIP presets (load_law_preset). The values were transcribed from
# Bokhari et al. (2014). Two checks use the paper's own redundancy, not the code
# under test: every printed triple sums to 1 within print rounding, and the
# residential class coefficients of Table VI are reproduced from the device
# coefficients of Table VII (second half) weighted by the summer equipment
# shares of Table V, as the paper's eqs. (5)-(6) describe. A third: the
# 100 V-cut-off LCD television row of Table VII equals the worked example the
# paper prints in eqs. (9)-(10) (p. 1378).
using Test, BMOPFTools, JSON3

# Three coefficients printed to two decimals: each sum is off by at most 0.015.
const PRESET_PRINT_ROUNDING = 0.015
# Table V weights (two decimals, in %) times Table VII coefficients (two
# decimals), summed over up to 12 devices: observed residuals are at most 0.012.
const PRESET_CROSSCHECK_ATOL = 0.02

# Table V (p. 1375), summer equipment weights [%] for residential strata A-F,
# keyed by the device preset each Table V row corresponds to.
const _TABLE_V = Dict(
    "a" => Dict("air_conditioner" => 53.06, "minibar" => 14.68, "fan" => 7.4, "cfl_bulb" => 2.25,
                "incandescent_light" => 5.37, "laptop_charger" => 2.79, "pc" => 7.7, "lcd_television" => 6.75),
    "b" => Dict("air_conditioner" => 57.24, "refrigerator" => 11.89, "cfl_bulb" => 5.2,
                "incandescent_light" => 9.53, "laptop_charger" => 1.93, "pc" => 4.73,
                "lcd_television" => 8.27, "game_console" => 1.21),
    "c" => Dict("air_conditioner" => 68.19, "refrigerator" => 8.83, "cfl_bulb" => 5.85,
                "incandescent_light" => 7.1, "laptop_charger" => 1.59, "pc" => 4.04,
                "lcd_television" => 3.68, "game_console" => 0.72),
    "d" => Dict("air_conditioner" => 58.42, "refrigerator" => 6.28, "fan" => 4.29, "vacuum" => 2.25,
                "cfl_bulb" => 4.77, "incandescent_light" => 8.88, "electronic_ballast" => 1.55,
                "laptop_charger" => 2.27, "pc" => 2.5, "lcd_television" => 4.37, "game_console" => 0.83,
                "microwave" => 3.59),
    "e" => Dict("air_conditioner" => 32.1, "refrigerator" => 6.9, "fan" => 11.88, "vacuum" => 2.47,
                "cfl_bulb" => 8.24, "incandescent_light" => 12.59, "electronic_ballast" => 2.04,
                "laptop_charger" => 2.49, "pc" => 3.43, "lcd_television" => 12.01, "game_console" => 1.12,
                "microwave" => 4.73),
    "f" => Dict("air_conditioner" => 53.07, "refrigerator" => 5.01, "fan" => 8.19, "vacuum" => 1.08,
                "cfl_bulb" => 5.33, "incandescent_light" => 10.96, "electronic_ballast" => 1.48,
                "laptop_charger" => 2.27, "pc" => 2.49, "lcd_television" => 6.02, "game_console" => 0.66,
                "microwave" => 3.44))

@testset "Load-law presets" begin
    @testset "inventory and provenance" begin
        names = load_law_presets()
        @test length(names) == 71 && issorted(names) && allunique(names)
        fam(n) = load_law_preset(n).fit_family
        @test count(n -> fam(n) == "class_aggregation", names) == 13
        @test count(n -> fam(n) == "actual_cutoff", names) == 29
        @test count(n -> fam(n) == "cutoff_100V", names) == 29
        for n in names
            p = load_law_preset(n)
            @test p.doi == "10.1109/TPWRD.2013.2285096" && occursin("Bokhari", p.source)
            @test p.page in (1375, 1376) && !isempty(p.table) && !isempty(p.printed_name)
            @test p.v0_V in (120.0, 208.0) && !isempty(p.fit_basis)
            prefix = Dict("class_aggregation" => "bokhari2014_class_",
                          "actual_cutoff" => "bokhari2014_device_",
                          "cutoff_100V" => "bokhari2014_cvr_")[p.fit_family]
            @test startswith(n, prefix)
            if p.fit_family == "class_aggregation"
                # The paper states no fitted range for the class aggregates.
                @test p.fit_min_V === nothing && p.fit_max_V === nothing && p.season == "summer"
            elseif p.fit_family == "actual_cutoff"
                # Lower end: the actual cut-off. Upper end 130 V only for the
                # 120 V devices of Fig. 3 (p. 1377); otherwise not stated.
                fig3 = n in ("bokhari2014_device_lcd_television", "bokhari2014_device_projector",
                             "bokhari2014_device_refrigerator")
                @test p.fit_min_V == p.v_cut_V && p.fit_max_V === (fig3 ? 130.0 : nothing)
            else
                # 100 V cut-off on 120 V equipment, data to 130 V (Section V);
                # 174 V on 208 V equipment, upper end not stated.
                @test p.v0_V == 120.0 ? (p.fit_min_V, p.fit_max_V) == (100.0, 130.0) :
                                        (p.fit_min_V, p.fit_max_V) == (174.0, nothing)
            end
        end
        # The two device families share the tested units.
        for n in filter(n -> startswith(n, "bokhari2014_cvr_"), names)
            d = load_law_preset(replace(n, "_cvr_" => "_device_"))
            c = load_law_preset(n)
            @test (c.p0_W, c.q0_var, c.v0_V, c.printed_name) == (d.p0_W, d.q0_var, d.v0_V, d.printed_name)
        end
    end

    @testset "the CVR fit of the LCD television equals eqs. (9)-(10)" begin
        p = load_law_preset("bokhari2014_cvr_lcd_television")
        @test p.alpha_published == (0.11, -0.17, 1.06)     # eq. (9), p. 1378
        @test p.beta_published == (1.58, -1.72, 1.14)      # eq. (10)
    end

    @testset "printed triples sum to 1 within rounding; normalized exactly" begin
        for n in load_law_presets()
            p = load_law_preset(n)
            @test abs(sum(p.alpha_published) - 1) <= PRESET_PRINT_ROUNDING
            @test abs(sum(p.beta_published) - 1) <= PRESET_PRINT_ROUNDING
            @test sum(p.alpha) ≈ 1 rtol=RTOL_IDENTITY
            @test sum(p.beta) ≈ 1 rtol=RTOL_IDENTITY
            @test collect(p.alpha) ≈ collect(p.alpha_published ./ sum(p.alpha_published)) rtol=RTOL_IDENTITY
        end
    end

    @testset "Table VI residential classes from Table VII devices and Table V weights" begin
        for (stratum, weights) in _TABLE_V
            @test sum(values(weights)) ≈ 100 rtol=RTOL_IDENTITY
            # Active power only: Table V weights are active-power shares.
            classes = [(alpha = load_law_preset("bokhari2014_device_" * dev).alpha_published,
                        beta = (0.0, 0.0, 1.0), p = w, q = 1.0) for (dev, w) in weights]
            mixed = mix_zip(classes)
            published = load_law_preset("bokhari2014_class_residential_" * stratum).alpha_published
            @test all(abs.(mixed.alpha .- published) .<= PRESET_CROSSCHECK_ATOL)
        end
    end

    @testset "LoadLawEdit(preset = ...)" begin
        net = parse_bmopf(joinpath(@__DIR__, "data", "case_development", "feeder.json"))
        p = load_law_preset("bokhari2014_device_refrigerator")
        out, mf = apply_scenario(net, LoadLawEdit(load_ids="far", preset=:bokhari2014_device_refrigerator))
        l = out["load"]["far"]
        @test l["model"] == "zip"
        @test (l["alpha_z"][1], l["alpha_i"][1], l["alpha_p"][1]) == p.alpha
        @test (l["beta_z"][1], l["beta_i"][1], l["beta_p"][1]) == p.beta
        e = first(e for e in mf.entries if e.field == "model")
        @test occursin("bokhari2014_device_refrigerator", e.note) && occursin("p. 1376", e.note) &&
              occursin("actual_cutoff", e.note) && occursin("fitted over 60.0–130.0 V", e.note)
        d = JSON3.read(JSON3.write(manifest_to_dict(mf)))
        @test only(d["recipe"]["parameters"]["edits"])["parameters"]["preset"] == "bokhari2014_device_refrigerator"
        # Same result as passing the normalized coefficients by hand.
        by_hand, _ = apply_scenario(net, LoadLawEdit(load_ids="far", law=:zip, alpha=p.alpha, beta=p.beta))
        @test by_hand["load"]["far"]["alpha_z"] == l["alpha_z"]
        @test_throws ArgumentError LoadLawEdit(preset="bokhari2014_device_fridge")
        @test_throws ArgumentError LoadLawEdit(preset="bokhari2014_device_refrigerator", alpha=(1, 0, 0))
        @test_throws ArgumentError LoadLawEdit(preset="bokhari2014_device_refrigerator", law=:exponential)
        @test_throws ArgumentError LoadLawEdit(preset="bokhari2014_device_refrigerator", normalize=true)
        @test_throws ArgumentError LoadLawEdit()
        err = try load_law_preset("residential stratum c"); nothing catch ex; ex end
        @test err isa ArgumentError && occursin("bokhari2014_class_residential_c", err.msg)
        # A class aggregate states no fitted range, and the note says so.
        _, mfc = apply_scenario(net, LoadLawEdit(load_ids="far", preset="bokhari2014_class_residential_c"))
        @test occursin("fitted range not stated", first(e for e in mfc.entries if e.field == "model").note)
    end
end
