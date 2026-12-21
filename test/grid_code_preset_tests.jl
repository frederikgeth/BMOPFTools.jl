# Grid-code presets (data/grid_code_presets.toml,
# src/augmentation/grid_code_presets.jl).
#
# Expected values are the numbers the cited documents print, typed here in
# their own units: ANSI C84.1 service voltages in volts on a 120 V base (USDA
# RUS Bulletin 1724D-113, Table 1), EN 50160 ±10 %, and the Australia A
# settings of AS/NZS 4777.2:2020 as Jemena's settings summary prints them.
# The smart-IBR defaults in config/default.toml must equal the presets, so the
# two copies cannot drift apart.

using Test
using BMOPFTools

const _GC = BMOPFTools
# Per-unit limits are printed volts over the nominal: exact up to rounding.
const GRID_CODE_PU_RTOL = 1e-12
# AS 61000.3.100's −6 % of 230 V is printed as 216 V (216.2 V exactly).
const AS61000_PRINTED_VOLT_ATOL = 0.5

@testset "Grid-code presets" begin
    @testset "catalog" begin
        ids = grid_code_presets()
        @test issorted(ids) && length(ids) == 8
        @test grid_code_presets(kind = :voltage_limits) ==
              ["ANSI_C84.1_RANGE_A", "ANSI_C84.1_RANGE_B", "AS61000.3.100", "EN50160"]
        @test grid_code_presets(kind = :inverter_settings, region = "AU-QLD") ==
              ["AS4777.2_AUS_A", "AS4777.2_AUS_B", "AS4777.2_AUS_C"]
        @test grid_code_presets(region = "NZ") == ["AS4777.2_NZ"]
        @test grid_code_presets(region = "EU") == ["EN50160"]
        @test isempty(grid_code_presets(region = "FR"))
        @test_throws ArgumentError grid_code_preset("IEEE1547_CAT_B")
    end

    @testset "values against the documents" begin
        a = grid_code_preset("ANSI_C84.1_RANGE_A")
        @test isapprox(collect(a.lv_pu), [114, 126] ./ 120; rtol = GRID_CODE_PU_RTOL)
        @test a.mv_pu === nothing
        b = grid_code_preset("ANSI_C84.1_RANGE_B")
        @test isapprox(collect(b.lv_pu), [110, 127] ./ 120; rtol = GRID_CODE_PU_RTOL)
        en = grid_code_preset("EN50160")
        @test en.lv_pu == (0.90, 1.10) && en.mv_pu == (0.90, 1.10) && en.v_nominal_V == 230.0
        as = grid_code_preset("AS61000.3.100")
        @test isapprox(as.lv_pu[1] * 230, 216; atol = AS61000_PRINTED_VOLT_ATOL)
        @test isapprox(as.lv_pu[2] * 230, 253; atol = AS61000_PRINTED_VOLT_ATOL)
        aa = grid_code_preset("AS4777.2_AUS_A")
        @test aa.volt_var_breakpoints_V == [207.0, 220.0, 240.0, 258.0]
        @test aa.volt_var_q_limits == [-0.60, 0.44]      # 60 % absorbing, 44 % supplying
        @test aa.volt_watt_breakpoints_V == [253.0, 260.0]
        @test aa.volt_watt_p_limits == [0.20, 1.00]
    end

    @testset "provenance" begin
        aa = grid_code_preset("AS4777.2_AUS_A")
        # A utility's statement of the standard is grade B; EN 50160 itself is A.
        @test all(b -> b.kind === :source && b.grade == "B", values(aa.provenance))
        @test all(b -> b.grade == "A", values(grid_code_preset("EN50160").provenance))
        @test aa.corroboration == ["sapn_inverter_settings"]
        # Values no source read prints are labeled assumptions, grade C.
        for id in ("AS61000.3.100", "AS4777.2_AUS_B", "AS4777.2_AUS_C", "AS4777.2_NZ")
            @test all(b -> b.kind === :assumption && b.grade == "C",
                      values(grid_code_preset(id).provenance))
        end
        @test grid_code_preset("AS4777.2_AUS_B").corroboration == ["western_power_4777_transition"]
        @test isempty(grid_code_preset("AS4777.2_NZ").corroboration)
    end

    @testset "smart-IBR defaults equal the presets" begin
        regions = load_config()["augment"]["smart_ibr"]["regions"]
        ids = grid_code_presets(kind = :inverter_settings)
        @test Set(grid_code_preset(id).config_region for id in ids) == Set(keys(regions))
        for id in ids
            p = grid_code_preset(id)
            r = regions[p.config_region]
            @test r["volt_var"]["breakpoints"] == p.volt_var_breakpoints_V
            @test r["volt_var"]["q_limits"] == p.volt_var_q_limits
            @test r["volt_watt"]["breakpoints"] == p.volt_watt_breakpoints_V
            @test r["volt_watt"]["p_limits"] == p.volt_watt_p_limits
        end
    end

    @testset "voltage_limit_recipe" begin
        base = default_recipe()
        r = voltage_limit_recipe("AS61000.3.100")
        @test r.vpn_lv_pu == r.vpp_lv_pu == (0.94, 1.10)
        @test r.vpn_mv_pu == base.vpn_mv_pu          # the preset states no MV limits
        @test r.apply_thermal == base.apply_thermal  # everything else unchanged
        e = voltage_limit_recipe("EN50160"; recipe = AugmentationRecipe(apply_thermal = true))
        @test e.vpn_mv_pu == e.vpp_mv_pu == (0.90, 1.10) && e.apply_thermal
        @test_throws ArgumentError voltage_limit_recipe("AS4777.2_AUS_A")
        @test_throws ArgumentError voltage_limit_recipe("nope")
    end

    @testset "loader rejects" begin
        good = read(_GC._GRID_CODE_PRESETS_PATH, String)
        function rejects(f, pattern)
            path = tempname() * ".toml"
            write(path, f(good))
            err = try
                _GC._grid_code_table(path); nothing
            catch e
                e
            end
            err isa ArgumentError && occursin(pattern, err.msg)
        end
        @test rejects(s -> replace(s, "kind = \"voltage_limits\"" => "kind = \"limits\""; count = 1),
                      "has kind")
        @test rejects(s -> replace(s, "[207.0, 220.0, 240.0, 258.0]" => "[220.0, 207.0, 240.0, 258.0]"),
                      "4 increasing voltages")
        @test rejects(s -> replace(s, "volt_var_q_limits = [-0.60, 0.44]" => "volt_var_q_limits = [0.60, 0.44]"),
                      "absorbing")
        @test rejects(s -> replace(s, "lv_max_pu = 1.10\nmv_min_pu" => "lv_max_pu = 0.99\nmv_min_pu"; count = 1),
                      "0 < min < 1 < max")
        @test rejects(s -> replace(s, ", statistic = \"source:en50160_2010\" }" => " }"; count = 1),
                      "without a basis")
    end
end
