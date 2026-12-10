# Augmentation warning thresholds that come from config/default.toml.
#
# Expected values are computed by hand from the test network (generation/load
# ratios) or read from the TOML file directly with TOML.parsefile, not through
# the package's own config loader.

using Test, BMOPFTools, TOML

const _AT_DEFAULT_TOML = TOML.parsefile(
    joinpath(pkgdir(BMOPFTools), "config", "default.toml"))

# One balanced three-phase wye load of 3 × 1000 W, q = 0, behind a short line.
_at_net() = parse_bmopf("""
{"bus":{
    "src":{"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"]},
    "b1": {"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"]}},
 "voltage_source":{"vs":{"bus":"src","terminal_map":["1","2","3"],
     "v_magnitude":[230.0,230.0,230.0],"v_angle":[0.0,-2.0944,2.0944]}},
 "linecode":{"lc":{"R_series_1_1":0.000396}},
 "line":{"l1":{"bus_from":"src","bus_to":"b1",
     "terminal_map_from":["1","2","3","n"],"terminal_map_to":["1","2","3","n"],
     "linecode":"lc","length":100.0}},
 "load":{"ld":{"bus":"b1","terminal_map":["1","2","3","n"],"configuration":"WYE",
     "p_nom":[1000.0,1000.0,1000.0],"q_nom":[0.0,0.0,0.0]}}}
""", from_string=true)

_at_codes(mf) = [f.code for f in mf.findings_after]
_at_only(mf, code) = only(filter(f -> f.code == code, mf.findings_after))
_at_placement(ratio) =
    Dict{String,Any}("augment" => Dict{String,Any}(
        "placement" => Dict{String,Any}("oversupply_ratio" => ratio)))

@testset "Augmentation thresholds from the configuration" begin

    @testset "oversupply_ratio default is 1.5 in the TOML" begin
        @test _AT_DEFAULT_TOML["augment"]["placement"]["oversupply_ratio"] == 1.5
    end

    # Sizing 1.2 × local load: Σ p_max = 1.2 × 3000 W = 3600 W against a total
    # load of 3000 W, so the generation/load ratio is 3600 / 3000 = 1.2.
    hand_ratio = 3600.0 / 3000.0

    @testset "W.DER.OVERSUPPLY follows augment.placement.oversupply_ratio" begin
        net = _at_net()
        recipe = GeneratorRecipe(der_p_fraction=1.2)

        # Default threshold 1.5: 1.2 is below it.
        _, mf = add_generators(net; recipe)
        placed = _at_only(mf, "I.DER.PLACED")
        @test isapprox(placed.detail["generation_load_ratio"], hand_ratio; rtol=RTOL_IDENTITY)
        @test "W.DER.OVERSUPPLY" ∉ _at_codes(mf)

        # Threshold 1.0 (below 1.2): the warning appears and records the threshold.
        _, mf = add_generators(net; recipe, config=_at_placement(1.0))
        f = _at_only(mf, "W.DER.OVERSUPPLY")
        @test f.severity == WARNING
        @test f.detail["threshold"] == 1.0
        @test isapprox(f.detail["generation_load_ratio"], hand_ratio; rtol=RTOL_IDENTITY)

        # Threshold 1.3 (above 1.2): no warning again.
        _, mf = add_generators(net; recipe, config=_at_placement(1.3))
        @test "W.DER.OVERSUPPLY" ∉ _at_codes(mf)

        # A full configuration loaded from a user file works the same way.
        mktempdir() do dir
            path = joinpath(dir, "placement.toml")
            write(path, "[augment.placement]\noversupply_ratio = 1\n")
            _, mf = add_generators(net; recipe, config=load_config(path))
            @test "W.DER.OVERSUPPLY" in _at_codes(mf)
        end

        # The configuration is schema-checked.
        bad = Dict{String,Any}("augment" => Dict{String,Any}(
            "placement" => Dict{String,Any}("oversuply_ratio" => 1.0)))
        @test_throws ArgumentError add_generators(net; recipe, config=bad)
    end

    @testset "W.IBR.OVERSUPPLY follows augment.placement.oversupply_ratio" begin
        net = _at_net()
        # q = 0, so the local apparent load equals the 3000 W active load and
        # Σ s_max = 1.2 × 3000 VA = 3600 VA: rating/load = 1.2.
        recipe = IBRRecipe(s_fraction=1.2)

        _, mf = add_ibrs(net; recipe)
        placed = _at_only(mf, "I.IBR.PLACED")
        @test isapprox(placed.detail["rating_load_ratio"], hand_ratio; rtol=RTOL_IDENTITY)
        @test "W.IBR.OVERSUPPLY" ∉ _at_codes(mf)

        _, mf = add_ibrs(net; recipe, config=_at_placement(1.0))
        f = _at_only(mf, "W.IBR.OVERSUPPLY")
        @test f.severity == WARNING
        @test f.detail["threshold"] == 1.0

        _, mf = add_ibrs(net; recipe, config=_at_placement(1.3))
        @test "W.IBR.OVERSUPPLY" ∉ _at_codes(mf)
    end

    @testset "FixRecipe thresholds equal their TOML twins" begin
        dr = _AT_DEFAULT_TOML["domain_rules"]
        r = FixRecipe()
        @test r.low_impedance_threshold_ohm == dr["z_line_min_ohm"]
        @test r.snap_transformer_z_min_pu == dr["xfmr_z_min_pu"]
        # Still overridable per recipe.
        @test FixRecipe(low_impedance_threshold_ohm=2.0).low_impedance_threshold_ohm == 2.0
        @test FixRecipe(snap_transformer_z_min_pu=0.5).snap_transformer_z_min_pu == 0.5
    end

    @testset "Low-impedance fix cites the absolute domain rule" begin
        # |Z| = 1e-10 Ω/m × 100 m = 1e-8 Ω, four orders below the 1e-4 Ω default.
        net = _at_net()
        net["linecode"]["lc"]["R_series_1_1"] = 1e-10
        recipe = FixRecipe(apply_largest_component=false,
                           apply_simplify_network=false,
                           apply_remove_zero_loads=false,
                           apply_source_bus_bounds=false,
                           apply_remove_earthed_ideal_conductors=false,
                           apply_low_impedance_to_switch=true)
        net′, mf = fix_case(net; recipe)
        @test !haskey(net′["line"], "l1")
        e = only(filter(e -> e.component_type == :line && e.component_id == "l1" &&
                             e.field == "(converted_to_switch)", mf.entries))
        @test e.rule == "W.DOM.LINE_LOW_IMPEDANCE"
        @test e.old_value["threshold_ohm"] == _AT_DEFAULT_TOML["domain_rules"]["z_line_min_ohm"]
        @test !any(e -> e.rule == "W.INT.LOW_IMPEDANCE_LINE", mf.entries)
    end
end
