# Grid-code presets (data/grid_code_presets.toml,
# src/augmentation/grid_code_presets.jl).
#
# Expected values are the numbers the cited documents print, typed here in
# their own units: ANSI C84.1 service voltages in volts on a 120 V base (USDA
# RUS Bulletin 1724D-113, Table 1), EN 50160 ±10 % (ECI Cu0147, Tables 1 and
# 6), 207 V, 216 V and 253 V for Australia (Elphick et al. 2024, Section 2), and the Australia A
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
        @test issorted(ids) && length(ids) == 9
        @test grid_code_presets(kind = :voltage_limits) ==
              ["ANSI_C84.1_RANGE_A", "ANSI_C84.1_RANGE_B", "AS61000.3.100",
               "AS_IEC_60038_2022", "EN50160"]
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
        # LV 95 %, MV 99 % of the weekly 10-minute means.
        @test startswith(en.statistic, "95 %") && startswith(en.mv_statistic, "99 %")
        @test a.mv_statistic === nothing
        iec = grid_code_preset("AS_IEC_60038_2022")
        @test isapprox(collect(iec.lv_pu) .* 230, [207, 253]; rtol = GRID_CODE_PU_RTOL)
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
        # A document that restates a standard is grade B.
        @test all(b -> b.kind === :source && b.grade == "B", values(aa.provenance))
        for id in grid_code_presets(kind = :voltage_limits)
            @test all(b -> b.kind === :source && b.grade == "B", values(grid_code_preset(id).provenance))
        end
        @test grid_code_preset("AS61000.3.100").corroboration == ["powerlogic_lv_range"]
        # For the 230 V nominal and for the settings.
        @test aa.corroboration == ["powerlogic_lv_range", "sapn_inverter_settings"]
        # Values no source read prints are labeled assumptions, grade C.
        for id in ("AS4777.2_AUS_B", "AS4777.2_AUS_C", "AS4777.2_NZ")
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
            @test r["v_nominal"] == p.v_nominal_V == 230.0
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
        @test r.v_declared_lv == 230.0 && r.lv_limit_rule == "grid_code:AS61000.3.100"
        @test r.mv_limit_rule == base.mv_limit_rule && e.mv_limit_rule == "grid_code:EN50160"
        # A declared voltage the caller set is kept, for every LV bus.
        own = voltage_limit_recipe("EN50160"; recipe = AugmentationRecipe(v_declared_lv = 240.0))
        @test own.v_declared_lv == 240.0 && own.v_declared_lv_tol === nothing
        @test_throws ArgumentError voltage_limit_recipe("AS4777.2_AUS_A")
        @test_throws ArgumentError voltage_limit_recipe("nope")
    end

    @testset "bounds refer to the preset's nominal voltage" begin
        function bounds(id, v; declared = nothing, recipe = default_recipe())
            bus() = Dict{String,Any}("terminal_names" => ["a", "b", "c", "n"],
                                     "perfectly_grounded_terminals" => ["n"])
            load = bus()
            declared === nothing || (load["v_declared"] = declared)
            net = Dict{String,Any}("bus" => Dict{String,Any}("src" => bus(), "b" => load),
                "voltage_source" => Dict{String,Any}("s" => Dict{String,Any}("bus" => "src",
                    "terminal_map" => ["a", "b", "c", "n"], "v_magnitude" => [v, v, v, 0.0],
                    "v_angle" => [0.0, -2π / 3, 2π / 3, 0.0])),
                "line" => Dict{String,Any}("l" => Dict{String,Any}("bus_from" => "src", "bus_to" => "b",
                    "terminal_map_from" => ["a", "b", "c", "n"], "terminal_map_to" => ["a", "b", "c", "n"],
                    "linecode" => "lc", "length" => 1.0)),
                "linecode" => Dict{String,Any}("lc" => Dict{String,Any}(
                    "R_series_$(i)_$(j)" => i == j ? 1e-4 : 0.0 for i in 1:4, j in 1:4)))
            out, m = augment_case(net; recipe = voltage_limit_recipe(id; recipe))
            b = out["bus"]["b"]
            rules = Set(x.rule for x in m.entries if x.component_id == "b" &&
                        x.field in ("vpn_min", "vpn_max", "vpp_min", "vpp_max"))
            (vpn = [b["vpn_min"][1], b["vpn_max"][1]], vpp = [b["vpp_min"][1], b["vpp_max"][1]], rules = rules)
        end
        # A 250 V transformer secondary in a 230 V network: 216 V to 253 V,
        # not −6 %/+10 % of 250 V.
        x = bounds("AS61000.3.100", 250.0)
        @test isapprox(x.vpn, [216, 253]; atol = AS61000_PRINTED_VOLT_ATOL)
        @test isapprox(x.vpp, sqrt(3) .* x.vpn; rtol = GRID_CODE_PU_RTOL)
        @test x.rules == Set(["grid_code:AS61000.3.100"])
        @test isapprox(bounds("AS_IEC_60038_2022", 250.0).vpn, [207, 253]; rtol = GRID_CODE_PU_RTOL)
        # 480Y/277 V under the 120 V preset: Range A's ±5 % of 277 V.
        @test isapprox(bounds("ANSI_C84.1_RANGE_A", 277.0).vpn, 277 .* [114, 126] ./ 120;
                       rtol = GRID_CODE_PU_RTOL)
        # A bus's own declared voltage wins.
        @test isapprox(bounds("EN50160", 250.0; declared = 240.0).vpn, [216, 264]; rtol = GRID_CODE_PU_RTOL)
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
        @test rejects(s -> replace(s, ", mv_statistic = \"source:eci_en50160_2013\" }" => " }"; count = 1),
                      "without a basis")
    end
end
