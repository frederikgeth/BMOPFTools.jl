# OpfScaling(:zonal_ampacity): network-derived zone power bases (#733).
#
# Expected bases are hand arithmetic on the fixture data (V_base × i_max, or a
# transformer rating divided by phase count), not output of the code under test.
# The invariance checks compare against the classic per-unit solve of the same
# network: a coordinate change must not move the physical optimum.

using JSON3: JSON3

# Two zones: a 2.4 kV source zone and a 240 V zone behind a 50 kVA
# single-phase transformer. The LV line is rated 100 A (phase), 80 A (neutral).
function _zonal_two_zone_net()
    parse_bmopf(raw"""
    {"bus":{
        "hv":{"terminal_names":["a","n"],"perfectly_grounded_terminals":["n"]},
        "lv":{"terminal_names":["x","n"],"perfectly_grounded_terminals":["n"]},
        "loadbus":{"terminal_names":["x","n"],"perfectly_grounded_terminals":["n"]}},
     "voltage_source":{"source":{"bus":"hv","terminal_map":["a"],
         "v_magnitude":[2400.0],"v_angle":[0.17],"cost":[0.2]}},
     "transformer":{"single_phase":{"tx":{"bus_from":"hv","bus_to":"lv",
         "terminal_map_from":["a","n"],"terminal_map_to":["x","n"],
         "v_nom_from":2400.0,"v_nom_to":240.0,"s_rating":50000.0,
         "r_series_from":1.0,"x_series_from":2.0,
         "r_series_to":0.01,"x_series_to":0.02}}},
     "linecode":{"lc":{"R_series_1_1":0.02,"X_series_1_1":0.01,
                       "R_series_2_2":0.02,"X_series_2_2":0.01,
                       "i_max":[100.0,80.0]}},
     "line":{"line":{"bus_from":"lv","bus_to":"loadbus",
         "terminal_map_from":["x","n"],"terminal_map_to":["x","n"],
         "linecode":"lc","length":1.0}},
     "load":{"load":{"bus":"loadbus","terminal_map":["x","n"],
         "configuration":"WYE","p_nom":[10000.0],"q_nom":[3000.0]}}}
    """; from_string=true)
end

# Three levels: 12 kV source, 2.4 kV intermediate zone, 240 V zone. Both lower
# zones carry rated lines, so only the voltage threshold separates them.
function _zonal_three_level_net()
    parse_bmopf(raw"""
    {"bus":{
        "src":{"terminal_names":["a","n"],"perfectly_grounded_terminals":["n"]},
        "mv":{"terminal_names":["a","n"],"perfectly_grounded_terminals":["n"]},
        "mv2":{"terminal_names":["a","n"],"perfectly_grounded_terminals":["n"]},
        "lv":{"terminal_names":["x","n"],"perfectly_grounded_terminals":["n"]},
        "lv2":{"terminal_names":["x","n"],"perfectly_grounded_terminals":["n"]}},
     "voltage_source":{"source":{"bus":"src","terminal_map":["a"],
         "v_magnitude":[12000.0],"v_angle":[0.0],"cost":[0.2]}},
     "transformer":{"single_phase":{
         "t1":{"bus_from":"src","bus_to":"mv",
             "terminal_map_from":["a","n"],"terminal_map_to":["a","n"],
             "v_nom_from":12000.0,"v_nom_to":2400.0,"s_rating":500000.0,
             "r_series_from":2.0,"x_series_from":4.0,
             "r_series_to":0.1,"x_series_to":0.2},
         "t2":{"bus_from":"mv2","bus_to":"lv",
             "terminal_map_from":["a","n"],"terminal_map_to":["x","n"],
             "v_nom_from":2400.0,"v_nom_to":240.0,"s_rating":50000.0,
             "r_series_from":1.0,"x_series_from":2.0,
             "r_series_to":0.01,"x_series_to":0.02}}},
     "linecode":{
         "mvlc":{"R_series_1_1":0.001,"X_series_1_1":0.001,
                 "R_series_2_2":0.001,"X_series_2_2":0.001,"i_max":[200.0,200.0]},
         "lvlc":{"R_series_1_1":0.02,"X_series_1_1":0.01,
                 "R_series_2_2":0.02,"X_series_2_2":0.01,"i_max":[100.0,100.0]}},
     "line":{
         "mvline":{"bus_from":"mv","bus_to":"mv2",
             "terminal_map_from":["a","n"],"terminal_map_to":["a","n"],
             "linecode":"mvlc","length":1.0},
         "lvline":{"bus_from":"lv","bus_to":"lv2",
             "terminal_map_from":["x","n"],"terminal_map_to":["x","n"],
             "linecode":"lvlc","length":1.0}},
     "load":{"load":{"bus":"lv2","terminal_map":["x","n"],
         "configuration":"WYE","p_nom":[10000.0],"q_nom":[3000.0]}}}
    """; from_string=true)
end

@testset "Zonal ampacity scaling (#733)" begin
    @testset "constructor and policy data" begin
        p = OpfScaling(:zonal_ampacity)
        @test p isa BMOPFTools.ZonalAmpacityScaling
        @test !Base.isexported(BMOPFTools, :ZonalAmpacityScaling)
        @test !Base.isexported(BMOPFTools, :zonal_ampacity_bases)
        @test (p.mv_power_base, p.fallback_power_base, p.lv_threshold) ==
              (1.0e6, 1.0e6, 1000.0)
        q = OpfScaling(:zonal_ampacity; mv_power_base=2.0e6,
                       fallback_power_base=5.0e5, lv_threshold=1500.0, name=:z)
        data = BMOPFTools.opf_scaling_policy_data(q)
        @test data["kind"] == "zonal_ampacity"
        @test data["name"] == "z"
        @test data["resolved"] === false
        @test (data["mv_power_base"], data["fallback_power_base"],
               data["lv_threshold"]) == (2.0e6, 5.0e5, 1500.0)

        # Bases are derived, so explicit base data is rejected, and the zonal
        # keywords belong to :zonal_ampacity only.
        @test_throws ArgumentError OpfScaling(:zonal_ampacity; power_base=1.0e6)
        @test_throws ArgumentError OpfScaling(:zonal_ampacity;
            voltage_bases=Dict("a" => 1.0))
        @test_throws ArgumentError OpfScaling(:zonal_ampacity;
            power_bases=Dict("a" => 1.0))
        @test_throws ArgumentError OpfScaling(:zonal_ampacity; dc_power_base=1.0)
        @test_throws ArgumentError OpfScaling(:zonal_ampacity; mv_power_base=0.0)
        @test_throws ArgumentError OpfScaling(:zonal_ampacity;
            fallback_power_base=-1.0)
        @test_throws ArgumentError OpfScaling(:zonal_ampacity; lv_threshold=Inf)
        @test_throws ArgumentError OpfScaling(:classic; lv_threshold=1000.0)
        @test_throws ArgumentError OpfScaling(:si; mv_power_base=1.0e6)
        @test_throws ArgumentError OpfScaling(; voltage_bases=Dict("a" => 1.0),
            power_base=1.0e6, fallback_power_base=1.0e6)
        @test_throws ArgumentError OpfScaling(:ampacity)
    end

    @testset "two-zone bases from hand arithmetic" begin
        net = _zonal_two_zone_net()
        b = BMOPFTools.zonal_ampacity_bases(net)
        @test b["voltage_bases"] == Dict("hv" => 2400.0, "lv" => 240.0,
                                         "loadbus" => 240.0)
        # Source zone: fixed 1 MVA. LV zone: 240 V × max(100, 80) A.
        @test b["power_bases"] == Dict("hv" => 1.0e6, "lv" => 24.0e3,
                                       "loadbus" => 24.0e3)
        hv = only(z for z in b["zones"] if z["zone"] == "hv")
        lv = only(z for z in b["zones"] if z["zone"] == "loadbus")
        @test hv["base_source"] == "fixed"
        @test hv["fixed_reason"] == "source_zone"
        @test hv["single_bus"]
        @test lv["base_source"] == "ampacity"
        @test lv["fixed_reason"] === nothing
        @test lv["i_base"] == 100.0
        @test (lv["n_rated_branches"], lv["n_unrated_branches"]) == (1, 0)
        @test lv["n_buses"] == 2
        @test lv["bus_share"] ≈ 2 / 3 rtol=RTOL_IDENTITY

        # A line-level i_max overrides its linecode, as in the OPF.
        net["line"]["line"]["i_max"] = [150.0, 150.0]
        @test BMOPFTools.zonal_ampacity_bases(net)["power_bases"]["lv"] == 36.0e3
    end

    @testset "fallbacks: transformer rating, then default" begin
        net = _zonal_two_zone_net()
        delete!(net["linecode"]["lc"], "i_max")
        b = BMOPFTools.zonal_ampacity_bases(net)
        lv = only(z for z in b["zones"] if z["zone"] == "loadbus")
        # 50 kVA single-phase secondary at 240 V: 208.3 A, i.e. S_base = 50 kVA.
        @test lv["base_source"] == "transformer_rating"
        @test lv["s_base"] ≈ 50.0e3 rtol=RTOL_IDENTITY
        @test lv["i_base"] ≈ 50.0e3 / 240.0 rtol=RTOL_IDENTITY
        @test (lv["n_rated_branches"], lv["n_unrated_branches"]) == (0, 1)

        # A declared winding current takes precedence over the kVA rating.
        net["transformer"]["single_phase"]["tx"]["i_max_to"] = [150.0, 150.0]
        lv = only(z for z in BMOPFTools.zonal_ampacity_bases(net)["zones"]
                  if z["zone"] == "loadbus")
        @test lv["base_source"] == "transformer_rating"
        @test lv["i_base"] == 150.0
        delete!(net["transformer"]["single_phase"]["tx"], "i_max_to")

        delete!(net["transformer"]["single_phase"]["tx"], "s_rating")
        b = BMOPFTools.zonal_ampacity_bases(net; fallback_power_base=7.5e4)
        lv = only(z for z in b["zones"] if z["zone"] == "loadbus")
        @test lv["base_source"] == "default"
        @test lv["s_base"] == 7.5e4
    end

    @testset "closed switches count, open switches do not" begin
        net = _zonal_two_zone_net()
        net["bus"]["lv2"] = deepcopy(net["bus"]["lv"])
        net["switch"] = Dict{String,Any}(
            "closed" => Dict{String,Any}("bus_from" => "lv", "bus_to" => "lv2",
                "terminal_map_from" => ["x", "n"], "terminal_map_to" => ["x", "n"],
                "open_switch" => false, "i_max" => [400.0, 400.0]))
        b = BMOPFTools.zonal_ampacity_bases(net)
        @test b["power_bases"]["lv2"] == 240.0 * 400.0
        @test b["power_bases"]["lv"] == 240.0 * 400.0
        net["switch"]["closed"]["open_switch"] = true
        b = BMOPFTools.zonal_ampacity_bases(net)
        # lv2 is now an island with no source and no transformer. Classic
        # propagation gives an unreached bus the source voltage base (2.4 kV),
        # so the threshold is the first reason that applies.
        lv2 = only(z for z in b["zones"] if z["zone"] == "lv2")
        @test lv2["base_source"] == "fixed"
        @test lv2["fixed_reason"] == "above_lv_threshold"
        @test BMOPFTools.zonal_ampacity_bases(net; lv_threshold=1.0e5)["zones"][
            end]["fixed_reason"] == "no_isolating_transformer"
        @test lv2["single_bus"]
        @test b["power_bases"]["lv"] == 24.0e3
    end

    @testset "zones above 1 kV keep the fixed base" begin
        net = _zonal_three_level_net()
        b = BMOPFTools.zonal_ampacity_bases(net)
        @test b["voltage_bases"]["mv"] == 2400.0
        @test b["voltage_bases"]["lv"] == 240.0
        mv = only(z for z in b["zones"] if z["zone"] == "mv")
        lv = only(z for z in b["zones"] if z["zone"] == "lv")
        # √3 × 2400 V = 4157 V > 1 kV: fixed, despite its rated line.
        @test mv["base_source"] == "fixed"
        @test mv["fixed_reason"] == "above_lv_threshold"
        @test mv["s_base"] == 1.0e6
        @test mv["n_rated_branches"] == 1
        @test lv["base_source"] == "ampacity"
        @test lv["s_base"] == 240.0 * 100.0

        # Raising the threshold above 4157 V gives the 2.4 kV zone its
        # ampacity base, 2400 V × 200 A.
        b = BMOPFTools.zonal_ampacity_bases(net; lv_threshold=5000.0)
        @test b["power_bases"]["mv"] == 2400.0 * 200.0

        # Boundary: the comparison is strict, so a zone exactly at the
        # threshold keeps its ampacity base.
        at = sqrt(3.0) * 240.0
        @test BMOPFTools.zonal_ampacity_bases(net; lv_threshold=at)[
            "power_bases"]["lv"] == 240.0 * 100.0
        @test BMOPFTools.zonal_ampacity_bases(net; lv_threshold=prevfloat(at))[
            "power_bases"]["lv"] == 1.0e6
    end

    @testset "a single-zone network keeps the classic coordinates" begin
        net = _zonal_two_zone_net()
        # Replace the transformer by a line: one galvanic zone with the source.
        delete!(net, "transformer")
        net["voltage_source"]["source"]["v_magnitude"] = [240.0]
        net["bus"]["hv"] = deepcopy(net["bus"]["lv"])
        net["voltage_source"]["source"]["terminal_map"] = ["x"]
        net["line"]["feeder"] = Dict{String,Any}("bus_from" => "hv",
            "bus_to" => "lv", "terminal_map_from" => ["x", "n"],
            "terminal_map_to" => ["x", "n"], "linecode" => "lc", "length" => 1.0)
        b = BMOPFTools.zonal_ampacity_bases(net)
        @test all(==(1.0e6), values(b["power_bases"]))
        @test only(b["zones"])["fixed_reason"] == "source_zone"

        ext = Base.get_extension(BMOPFTools, :BMOPFOpfExt)
        _, zonal = ext._to_per_unit(net, OpfScaling(:zonal_ampacity))
        _, classic = ext._to_per_unit(net, OpfScaling(:classic))
        @test zonal.s_base_bus == classic.s_base_bus
        @test zonal.v_base == classic.v_base
        @test zonal.i_base == classic.i_base
    end

    @testset "same physical optimum as classic per-unit" begin
        # Two tight solves of one problem in different coordinates: only the
        # convergence residual separates them, far below this bound.
        coordinate_rtol = 1e-7
        voltage_atol_V = 1e-5
        opt = optimizer_with_attributes(Ipopt.Optimizer, SOLVER_TIGHT...)
        for net in (_zonal_two_zone_net(), _zonal_three_level_net())
            original = deepcopy(net)
            zonal = solve_opf(net; optimizer=opt,
                              scaling_policy=OpfScaling(:zonal_ampacity))
            classic = solve_opf(net; optimizer=opt,
                                scaling_policy=OpfScaling(:classic))
            @test net == original
            @test zonal["termination_status"] in SOLVED_STATUSES
            @test classic["termination_status"] in SOLVED_STATUSES
            @test zonal["objective"] ≈ classic["objective"] rtol=coordinate_rtol
            for (bus, terms) in classic["bus"], (t, v) in terms
                v isa AbstractDict && haskey(v, "vr") || continue
                @test zonal["bus"][bus][t]["vr"] ≈ v["vr"] atol=voltage_atol_V
                @test zonal["bus"][bus][t]["vi"] ≈ v["vi"] atol=voltage_atol_V
            end
        end
    end

    @testset "resolved policy, schema and provenance" begin
        net = _zonal_two_zone_net()
        ctx = build_opf_model(net; scaling_policy=OpfScaling(:zonal_ampacity))
        resolved = BMOPFTools.opf_scaling_policy(ctx)
        @test resolved isa BMOPFTools.ZonePerUnitScaling
        @test resolved.name == :zonal_ampacity
        @test resolved.power_bases == Dict("hv" => 1.0e6, "lv" => 24.0e3,
                                           "loadbus" => 24.0e3)
        @test opf_coordinate_bases(ctx, "lv").power == 24.0e3
        data = BMOPFTools.opf_scaling_policy_data(resolved)
        @test data["kind"] == "zone_per_unit"
        @test data["derivation"]["rule"] == "zonal_ampacity"
        @test length(data["derivation"]["zones"]) == 2
        @test opf_diagnostic_schema(ctx).scaling["derivation"] == data["derivation"]
        prov = opf_research_provenance(ctx)
        @test prov["formulation"]["scaling_policy"]["derivation"]["parameters"] ==
              Dict("mv_power_base" => 1.0e6, "fallback_power_base" => 1.0e6,
                   "lv_threshold" => 1000.0)

        # The policy data, resolved or not, round-trips through JSON.
        for d in (data, BMOPFTools.opf_scaling_policy_data(
                OpfScaling(:zonal_ampacity)))
            back = JSON3.read(JSON3.write(d), Dict{String,Any})
            @test back == d
        end
        # The derivation is a defensive copy.
        data["derivation"]["zones"][1]["s_base"] = -1.0
        @test BMOPFTools.opf_scaling_policy_data(resolved)["derivation"][
            "zones"][1]["s_base"] > 0

        # An explicit zone-local policy has no derivation.
        explicit = OpfScaling(voltage_bases=resolved.voltage_bases,
                              power_bases=resolved.power_bases)
        @test !haskey(BMOPFTools.opf_scaling_policy_data(explicit), "derivation")
    end

    @testset "networks whose classic bases miss a turns ratio" begin
        # Classic propagation keeps the first base for a zone reached through
        # transformers of unequal ratio, and gives an unreached zone the source
        # base. The zonal policy uses the same voltage bases and must build
        # wherever classic does.
        ext = Base.get_extension(BMOPFTools, :BMOPFOpfExt)
        coordinate_rtol = 1e-7
        opt = optimizer_with_attributes(Ipopt.Optimizer, SOLVER_TIGHT...)

        parallel = _zonal_two_zone_net()
        tx2 = deepcopy(parallel["transformer"]["single_phase"]["tx"])
        tx2["v_nom_to"] = 230.0
        parallel["transformer"]["single_phase"]["tx2"] = tx2
        _, bases = ext._to_per_unit(parallel, OpfScaling(:zonal_ampacity))
        # Whichever transformer classic reaches first sets the LV voltage base.
        @test any(v -> isapprox(bases.v_base["lv"], v; rtol=RTOL_IDENTITY),
                  (230.0, 240.0))
        @test bases.s_base_bus["lv"] ≈ bases.v_base["lv"] * 100.0 rtol=RTOL_IDENTITY
        zonal = solve_opf(parallel; optimizer=opt,
                          scaling_policy=OpfScaling(:zonal_ampacity))
        classic = solve_opf(parallel; optimizer=opt,
                            scaling_policy=OpfScaling(:classic))
        @test zonal["termination_status"] in SOLVED_STATUSES
        @test classic["termination_status"] in SOLVED_STATUSES
        @test zonal["objective"] ≈ classic["objective"] rtol=coordinate_rtol

        island = _zonal_two_zone_net()
        island["bus"]["i1"] = deepcopy(island["bus"]["hv"])
        island["bus"]["i2"] = deepcopy(island["bus"]["lv"])
        tx3 = deepcopy(island["transformer"]["single_phase"]["tx"])
        tx3["bus_from"] = "i1"; tx3["bus_to"] = "i2"
        island["transformer"]["single_phase"]["tx3"] = tx3
        _, bases = ext._to_per_unit(island, OpfScaling(:zonal_ampacity))
        # Both island buses inherit the 2.4 kV source base: above the threshold.
        @test bases.s_base_bus["i1"] == 1.0e6
        @test bases.s_base_bus["i2"] == 1.0e6

        # An explicit zone-local policy with the same bases still gets the
        # turns-ratio check.
        resolved = BMOPFTools._resolve_zonal_ampacity(parallel,
                                                      OpfScaling(:zonal_ampacity))
        @test_throws ArgumentError ext._to_per_unit(parallel,
            OpfScaling(voltage_bases=resolved.voltage_bases,
                       power_bases=resolved.power_bases))
    end

    @testset "a binding line limit scales consistently" begin
        # A generator at the load bus, cheaper than the source, exports power
        # until the 100 A line limit binds. The limit is scaled by the LV
        # zone's 24 kVA base under the zonal policy, so this checks the scaled
        # i_max and the transformer coupling, not only the voltages.
        coordinate_rtol = 1e-7
        current_atol_A = 1e-4
        net = _zonal_two_zone_net()
        net["generator"] = Dict{String,Any}("g" => Dict{String,Any}(
            "bus" => "loadbus", "terminal_map" => ["x", "n"],
            "configuration" => "SINGLE_PHASE",
            "p_min" => [0.0], "p_max" => [100.0e3],
            "q_min" => [0.0], "q_max" => [0.0], "cost" => [0.01]))
        opt = optimizer_with_attributes(Ipopt.Optimizer, SOLVER_TIGHT...)
        zonal = solve_opf(net; optimizer=opt,
                          scaling_policy=OpfScaling(:zonal_ampacity))
        classic = solve_opf(net; optimizer=opt, scaling_policy=OpfScaling(:classic))
        @test zonal["termination_status"] in SOLVED_STATUSES
        @test classic["termination_status"] in SOLVED_STATUSES
        @test zonal["objective"] ≈ classic["objective"] rtol=coordinate_rtol
        line_z = zonal["line"]["line"]["x"]
        line_c = classic["line"]["line"]["x"]
        # The limit binds: the phase current sits at the 100 A rating.
        @test max(line_c["cm_fr"], line_c["cm_to"]) ≈ 100.0 atol=current_atol_A
        @test max(line_z["cm_fr"], line_z["cm_to"]) ≈ 100.0 atol=current_atol_A
    end

    @testset "scale hints change coordinates, not the optimum" begin
        # The unrated feeder with an R₁₁ scale hint: the zonal policy uses the
        # hint, no thermal limit is added, and the optimum matches classic.
        coordinate_rtol = 1e-7
        fixture = joinpath(@__DIR__, "data", "profiler_systems",
                           "eu_tn_four_wire.json")
        net = parse_bmopf(fixture)
        delete!(net["linecode"]["cable"], "i_max")
        net, _ = augment_case(net; recipe=AugmentationRecipe(apply_thermal=true,
            thermal_mode=:scale_only, thermal_min_confidence=:low))
        ctx = build_opf_model(net; scaling_policy=OpfScaling(:zonal_ampacity))
        zones = opf_diagnostic_schema(ctx).scaling["derivation"]["zones"]
        @test only(z for z in zones if z["zone"] == "lv0")["base_source"] ==
              "inferred_scale"
        opt = optimizer_with_attributes(Ipopt.Optimizer, SOLVER_TIGHT...)
        zonal = solve_opf(net; optimizer=opt,
                          scaling_policy=OpfScaling(:zonal_ampacity))
        classic = solve_opf(net; optimizer=opt, scaling_policy=OpfScaling(:classic))
        @test zonal["termination_status"] in SOLVED_STATUSES
        @test classic["termination_status"] in SOLVED_STATUSES
        @test zonal["objective"] ≈ classic["objective"] rtol=coordinate_rtol
    end
end
