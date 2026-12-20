# Opt-in design-practice profiles (`provenance.earthing.profile`). Band limits
# are the published figures recorded with their sources in config/default.toml;
# each test places a value on both sides of a limit. Electrode values and
# nominal tie currents follow from Ohm's law on the fixture data.
using Test, BMOPFTools, JSON3

_pr_case(name) = parse_bmopf(joinpath(@__DIR__, "data", "profiler_systems", name * ".json"))
function _pr_cfg(profile; extra=nothing)
    cfg = load_config()
    cfg["provenance"]["earthing"]["profile"] = profile
    extra === nothing || (cfg["provenance"]["earthing"]["profiles"][profile] = extra)
    cfg
end
function _pr_values(net, cfg)
    f = Finding[]
    provenance_analysis(net, f; config=cfg)
    hits = [x for x in f if x.code == "I.PROV.EARTH_OUTSIDE_PROFILE"]
    isempty(hits) ? Dict{String,Any}[] : only(hits).detail["values"]
end

@testset "Earthing design-practice profiles" begin
    @testset "no profile by default" begin
        @test load_config()["provenance"]["earthing"]["profile"] == ""
        f = Finding[]
        net = _pr_case("au_men_four_wire")
        net["shunt"]["men_1"]["G_1_1"] = 1e-3     # 1 kΩ: outside every shipped band
        provenance_analysis(net, f)
        @test !any(x -> x.code == "I.PROV.EARTH_OUTSIDE_PROFILE", f)
    end

    @testset "nec_nesc_made_electrode: 25 Ω up to 1 kV to ground" begin
        # The fixture's electrodes are 25 Ω (G = 0.04 S): on the limit.
        net = _pr_case("na_mgn_split_phase")
        @test isempty(_pr_values(net, _pr_cfg("nec_nesc_made_electrode")))
        net["shunt"]["gnd_svc"]["G_1_1"] = 1 / 26.0
        v = only(_pr_values(net, _pr_cfg("nec_nesc_made_electrode")))
        @test (v["bus"], v["quantity"], v["role"]) == ("svc", "impedance_ohm", "transformer")
        @test v["value"] ≈ 26.0 rtol=RTOL_IDENTITY
        @test v["nominal_v"] ≈ 120.0 rtol=RTOL_IDENTITY
        # The pole grounds of the multigrounded 7.2 kV neutral are not compared:
        # the NESC sets a number of grounds per mile there, not an ohm value.
        net = _pr_case("na_mgn_split_phase")
        net["shunt"]["gnd_p1"]["G_1_1"] = 1 / 40.0
        @test isempty(_pr_values(net, _pr_cfg("nec_nesc_made_electrode")))
        # Nor is a medium-voltage neutral grounding resistor.
        mv = _pr_case("au_men_four_wire")
        empty!(mv["shunt"])
        xf = mv["transformer"]["delta_wye"]["sub"]
        xf["v_nom_from"] = 33e3; xf["v_nom_to"] = 11e3
        mv["voltage_source"]["grid"]["v_magnitude"] = fill(33e3 / sqrt(3), 3)
        xf["r_neutral_to"] = 127.0
        @test isempty(_pr_values(mv, _pr_cfg("nec_nesc_made_electrode")))
        @test v["allowed"] == [[0.0, 25.0]] && occursin("250.53", v["source"])
        # The Australian fixture's 30 Ω customer electrodes exceed 25 Ω.
        vals = _pr_values(_pr_case("au_men_four_wire"), _pr_cfg("nec_nesc_made_electrode"))
        @test sort([x["bus"] for x in vals]) == ["lv1", "lv2"]
    end

    @testset "ena_g12_pme: 20 Ω at the transformer and for the section" begin
        # MEN fixture: 10 Ω at the transformer; 10 ∥ 30 ∥ 30 Ω = 6 Ω in parallel.
        net = _pr_case("au_men_four_wire")
        @test isempty(_pr_values(net, _pr_cfg("ena_g12_pme")))
        sec = only(provenance_analysis(net, Finding[])["earth_points"]["sections"])
        @test sec["parallel_earth_ohm"] ≈ 1 / (0.1 + 2 * 0.033333) rtol=RTOL_IDENTITY
        # 25 Ω at the transformer breaks the point band only: 25 ∥ 30 ∥ 30 = 9.4 Ω.
        net["shunt"]["men_tx"]["G_1_1"] = 1 / 25.0
        v = only(_pr_values(net, _pr_cfg("ena_g12_pme")))
        @test (v["scope"], v["bus"]) == ("point", "lv0")
        # A lone 25 Ω earth breaks both.
        delete!(net["shunt"], "men_1"); delete!(net["shunt"], "men_2")
        vals = _pr_values(net, _pr_cfg("ena_g12_pme"))
        @test sort([x["scope"] for x in vals]) == ["point", "section"]
        @test only(x for x in vals if x["scope"] == "section")["value"] ≈ 25.0 rtol=RTOL_IDENTITY
    end

    @testset "stromnetz_berlin_vn37: 2 Ω total" begin
        net = _pr_case("au_men_four_wire")     # 6 Ω in parallel
        v = only(_pr_values(net, _pr_cfg("stromnetz_berlin_vn37")))
        @test v["quantity"] == "parallel_earth_ohm" && v["allowed"] == [[0.0, 2.0]]
        net["shunt"]["men_tx"]["G_1_1"] = 0.5  # 2 Ω at the transformer: 1/(0.5 + 0.0667) Ω
        @test isempty(_pr_values(net, _pr_cfg("stromnetz_berlin_vn37")))
        # A perfect earth is zero total impedance.
        @test isempty(_pr_values(_pr_case("eu_tn_four_wire"), _pr_cfg("stromnetz_berlin_vn37")))
    end

    @testset "western_power_2018: 1 Ω combined at a transformer site" begin
        # 10 Ω ∥ 2 × 30 Ω (G = 0.033333 S in the fixture) = 6 Ω: above the
        # 1 Ω for combined HV and LV earths.
        net = _pr_case("au_men_four_wire")
        g_cust = 2 * 0.033333
        v = only(_pr_values(net, _pr_cfg("western_power_2018")))
        @test (v["scope"], v["quantity"]) == ("section", "parallel_earth_ohm")
        @test v["value"] ≈ 1 / (0.1 + g_cust) rtol=RTOL_IDENTITY
        @test v["allowed"] == [[0.0, 1.0]]
        # A 1 Ω site earth with the two customers: 1 / (1 + 0.0667) = 0.94 Ω, inside.
        net["shunt"]["men_tx"]["G_1_1"] = 1.0
        @test isempty(_pr_values(net, _pr_cfg("western_power_2018")))
        # 1.2 Ω gives 1 / (1/1.2 + 0.0667) = 1.11 Ω, outside.
        net["shunt"]["men_tx"]["G_1_1"] = 1 / 1.2
        @test only(_pr_values(net, _pr_cfg("western_power_2018")))["value"] ≈ 1 / (1 / 1.2 + g_cust) rtol=RTOL_IDENTITY
        # The 30 Ω HV-electrode limit is not a band: a 25 Ω transformer earth
        # alone is reported only through the combined value.
        net = _pr_case("au_men_four_wire")
        delete!(net["shunt"], "men_1"); delete!(net["shunt"], "men_2")
        net["shunt"]["men_tx"]["G_1_1"] = 1 / 25.0
        @test only(_pr_values(net, _pr_cfg("western_power_2018")))["scope"] == "section"
    end

    @testset "ieee_142_resistance: 10 A up to the 5 kV class, 100 A to 1000 A" begin
        # A wye secondary of line-to-line voltage `vll` (U0 = vll / √3) earthed
        # through a resistor: I = U0 / R.
        function ner(r; x=0.0, vll=11e3)
            net = _pr_case("au_men_four_wire")
            empty!(net["shunt"])
            xf = net["transformer"]["delta_wye"]["sub"]
            xf["v_nom_from"] = 33e3; xf["v_nom_to"] = vll
            net["voltage_source"]["grid"]["v_magnitude"] = fill(33e3 / sqrt(3), 3)
            xf["r_neutral_to"] = r; xf["x_neutral_to"] = x
            net
        end
        cfg = _pr_cfg("ieee_142_resistance")
        # 11 kV: only low-resistance grounding is a typical range.
        u0 = 11e3 / sqrt(3)
        @test isempty(_pr_values(ner(u0 / 400), cfg))        # 400 A
        v = only(_pr_values(ner(u0 / 5), cfg))               # 5 A: HRG above the 5 kV class
        @test v["value"] ≈ 5.0 rtol=RTOL_IDENTITY
        @test v["allowed"] == [[100.0, 1000.0]]
        @test only(_pr_values(ner(u0 / 2000), cfg))["value"] ≈ 2000.0 rtol=RTOL_IDENTITY
        # 4.16 kV (5 kV class): high-resistance grounding is typical as well.
        u4 = 4.16e3 / sqrt(3)
        @test isempty(_pr_values(ner(u4 / 5; vll=4.16e3), cfg))     # 5 A
        @test isempty(_pr_values(ner(u4 / 400; vll=4.16e3), cfg))   # 400 A
        v = only(_pr_values(ner(u4 / 50; vll=4.16e3), cfg))         # 50 A: between the ranges
        @test v["value"] ≈ 50.0 rtol=RTOL_IDENTITY
        @test v["allowed"] == [[0.0, 10.0], [100.0, 1000.0]]
        # A reactor is not resistance grounding: the band does not apply.
        @test isempty(_pr_values(ner(0.1; x=u0 / 50), cfg))
        # Low-voltage electrodes are outside the bands' voltage range.
        @test isempty(_pr_values(_pr_case("au_men_four_wire"), cfg))
    end

    @testset "the result says whether the profile was applied" begin
        ep(net, cfg) = provenance_analysis(net, Finding[]; config=cfg)["earth_points"]
        net = _pr_case("na_mgn_split_phase")
        @test ep(net, load_config())["profile"] === nothing
        @test ep(net, _pr_cfg("nec_nesc_made_electrode"))["profile"] ==
              Dict{String,Any}("name" => "nec_nesc_made_electrode", "status" => "applied", "n_outside" => 0)
        net["shunt"]["gnd_svc"]["G_1_1"] = 1 / 26.0
        @test ep(net, _pr_cfg("nec_nesc_made_electrode"))["profile"]["n_outside"] == 1
        # Without readable terminal roles nothing can be compared: the result
        # says so instead of looking like a clean comparison.
        net["terminal_conventions"]["phase"] = Any[1, 2, 3]
        prof = ep(net, _pr_cfg("nec_nesc_made_electrode"))["profile"]
        @test prof["status"] == "not_assessed" && prof["n_outside"] == 0
        @test isempty(_pr_values(net, _pr_cfg("nec_nesc_made_electrode")))
    end

    @testset "a user profile can state a lower limit" begin
        # Conductances entered as ohms (30 S for 30 Ω) pass every shipped
        # band, which hold upper limits only. A band with a floor reports them.
        net = _pr_case("au_men_four_wire")
        net["shunt"]["men_1"]["G_1_1"] = 30.0; net["shunt"]["men_2"]["G_1_1"] = 30.0
        for name in ("nec_nesc_made_electrode", "ena_g12_pme", "western_power_2018")
            @test isempty(_pr_values(net, _pr_cfg(name)))
        end
        mine = Dict{String,Any}("bands" => Any[Dict{String,Any}("role" => "customer",
            "quantity" => "impedance_ohm", "allowed" => Any[Any[1.0, 100.0]],
            "source" => "utility earthing manual, section 4")])
        vals = _pr_values(net, _pr_cfg("mine"; extra=mine))
        @test sort([x["bus"] for x in vals]) == ["lv1", "lv2"]
        @test all(x -> x["source"] == "utility earthing manual, section 4", vals)
        @test JSON3.read(JSON3.write(vals), Vector{Dict{String,Any}})[1]["quantity"] == "impedance_ohm"
    end

    @testset "a profile from a TOML file" begin
        path = tempname() * ".toml"
        write(path, """
            [provenance.earthing]
            profile = "site"
            [provenance.earthing.profiles.site]
            bands = [ { role = "transformer", quantity = "impedance_ohm", allowed = [[0.0, 5.0]], source = "site rule" } ]
            """)
        cfg = load_config(path)
        @test haskey(cfg["provenance"]["earthing"]["profiles"], "nec_nesc_made_electrode")   # defaults kept
        @test only(_pr_values(_pr_case("au_men_four_wire"), cfg))["bus"] == "lv0"     # 10 Ω > 5 Ω
    end

    @testset "malformed selections are errors" begin
        net = _pr_case("au_men_four_wire")
        @test_throws ArgumentError _pr_values(net, _pr_cfg("no_such_profile"))
        bad(band) = _pr_cfg("bad"; extra=Dict{String,Any}("bands" => Any[band]))
        ok = Dict{String,Any}("quantity" => "impedance_ohm", "allowed" => Any[Any[0.0, 1.0]])
        @test isempty(_pr_values(_pr_case("eu_tn_four_wire"), bad(ok)))
        @test_throws ArgumentError _pr_values(net, bad(merge(ok, Dict{String,Any}("quantity" => "ohms"))))
        @test_throws ArgumentError _pr_values(net, bad(merge(ok, Dict{String,Any}("allowed" => Any[Any[2.0, 1.0]]))))
        @test_throws ArgumentError _pr_values(net, bad(merge(ok, Dict{String,Any}("role" => "house"))))
        @test_throws ArgumentError _pr_values(net, bad(merge(ok, Dict{String,Any}("limit" => 3))))
        @test_throws ArgumentError _pr_values(net, bad(merge(ok, Dict{String,Any}("scope" => "section"))))
        @test_throws ArgumentError _pr_values(net, _pr_cfg("empty"; extra=Dict{String,Any}("bands" => Any[])))
    end
end
