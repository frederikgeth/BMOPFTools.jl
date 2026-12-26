using Test
using BMOPFTools

# ---------------------------------------------------------------------------
# Shared minimal fixtures
# ---------------------------------------------------------------------------

# Three-phase 4-wire LV feeder (230/400 V) with one load — no bounds, no limits.
function _lv_net()
    parse_bmopf("""
    {"bus":{
        "src":{"terminal_names":["1","2","3","n"],
               "perfectly_grounded_terminals":["n"]},
        "b1": {"terminal_names":["1","2","3","n"],
               "perfectly_grounded_terminals":["n"]}},
     "voltage_source":{"vs":{"bus":"src",
         "terminal_map":["1","2","3"],
         "v_magnitude":[230.0,230.0,230.0],
         "v_angle":[0.0,-2.0944,2.0944]}},
     "linecode":{"lc":{"R_series_1_1":0.000396,"R_series_2_2":0.000396,
                       "R_series_3_3":0.000396,"R_series_4_4":0.000396}},
     "line":{"l1":{"bus_from":"src","bus_to":"b1",
         "terminal_map_from":["1","2","3","n"],"terminal_map_to":["1","2","3","n"],
         "linecode":"lc","length":100.0}},
     "load":{"ld":{"bus":"b1","terminal_map":["1","2","3","n"],
         "configuration":"WYE",
         "p_nom":[1000.0,1000.0,1000.0],"q_nom":[0.0,0.0,0.0]}}}
    """; from_string=true)
end

# Two-level MV→LV feeder (no bounds anywhere)
function _mv_lv_net()
    parse_bmopf("""
    {"bus":{
        "mv_src":{"terminal_names":["a","b","c","n"],
                  "perfectly_grounded_terminals":["n"]},
        "lv_bus":{"terminal_names":["1","2","3","n"],
                  "perfectly_grounded_terminals":["n"]}},
     "voltage_source":{"vs":{"bus":"mv_src",
         "terminal_map":["a","b","c"],
         "v_magnitude":[6350.0,6350.0,6350.0],
         "v_angle":[0.0,-2.0944,2.0944]}},
     "transformer":{"single_phase":{"tx":{"bus_from":"mv_src","bus_to":"lv_bus",
         "terminal_map_from":["a","b","c"],
         "terminal_map_to":["1","2","3"],
         "s_rating":100000.0,
         "v_nom_from":11000.0,"v_nom_to":400.0,
         "r_series_from":1.0,"r_series_to":0.01,
         "x_series_from":5.0,"x_series_to":0.05}}},
     "load":{"ld":{"bus":"lv_bus","terminal_map":["1","2","3","n"],
         "configuration":"WYE",
         "p_nom":[2000.0,2000.0,2000.0],"q_nom":[0.0,0.0,0.0]}}}
    """; from_string=true)
end

# LV net with a dispatchable generator (has p_max, no q bounds)
function _lv_net_with_gen()
    net = _lv_net()
    get!(net, "generator", Dict{String,Any}())["g1"] = Dict{String,Any}(
        "bus"           => "b1",
        "terminal_map"  => ["1","2","3","n"],
        "configuration" => "WYE",
        "p_min"         => [0.0, 0.0, 0.0],
        "p_max"         => [500.0, 500.0, 500.0],
        "cost"          => [10.0, 10.0, 10.0],
    )
    net
end

# ── T1: Voltage bounds ───────────────────────────────────────────────────────

@testset "T1: Voltage bounds — LV" begin
    net  = _lv_net()
    net′, mf = augment_case(net)

    b1 = net′["bus"]["b1"]

    # v_min / v_max: per-phase arrays, 230 V nominal × 0.85 / 1.15
    @test all(≈(230.0 * 0.85; atol=1e-6), b1["v_min"])
    @test all(≈(230.0 * 1.15; atol=1e-6), b1["v_max"])
    @test length(b1["v_min"]) == 3 && length(b1["v_max"]) == 3

    # vpn: per-phase array (length = n_phase = 3); v_declared is per-conductor
    # (phase-to-neutral), so vpn_nom = 230 × pu — no √3 division.
    v_pn = 230.0
    @test b1["vpn_min"] isa Vector && length(b1["vpn_min"]) == 3
    @test b1["vpn_max"] isa Vector && length(b1["vpn_max"]) == 3
    @test all(b1["vpn_min"] .≈ v_pn * 0.90)
    @test all(b1["vpn_max"] .≈ v_pn * 1.10)

    # vpp: per-pair array (length = n_pairs = 3 for 3 phases); line-to-line
    # nominal = 230 × √3 ≈ 398 V, so vpp_nom = 230√3 × pu.
    v_pp = 230.0 * sqrt(3.0)
    @test b1["vpp_min"] isa Vector && length(b1["vpp_min"]) == 3
    @test b1["vpp_max"] isa Vector && length(b1["vpp_max"]) == 3
    @test all(b1["vpp_min"] .≈ v_pp * 0.90)
    @test all(b1["vpp_max"] .≈ v_pp * 1.10)

    # vneg_max: 2% of v_pn
    @test b1["vuf_max"] ≈ 0.02  atol=1e-6

    # Source bus gets v_min/v_max but NOT vpn/vpp/vneg
    src = net′["bus"]["src"]
    @test haskey(src, "v_min")
    @test !haskey(src, "vpn_min")
    @test !haskey(src, "vpp_min")
    @test !haskey(src, "vneg_max")

    # Manifest records the entries
    @test length(mf.entries) > 0
    fields_written = [e.field for e in mf.entries if e.component_id == "b1"]
    @test "v_min"    in fields_written
    @test "vpn_min"  in fields_written
    @test "vpp_min"  in fields_written
    @test "vuf_max" in fields_written
    # EN 50160:2010 states the LV supply voltage variations in clause 4.2.2
    # (4.2.2.1 and 4.2.2.2 in the references of EN 50160:2010/A1:2015, Annex ZA).
    @test all(e -> e.rule == "EN50160:2010§4.2.2",
              [e for e in mf.entries if e.component_id == "b1" &&
                                        e.field in ("vpn_min", "vpn_max", "vpp_min", "vpp_max")])
end

# Only the LV default is taken from EN 50160, which allows ±10 % at MV. The ±6 % (MV)
# and ±5 % (HV) defaults are planning practice and must not cite the standard.
@testset "T1: Voltage bounds — rule and confidence per level" begin
    # Source and load bus at one level; `v` is the phase-to-neutral voltage.
    function bound_sources(v; recipe = BMOPFTools.default_recipe())
        terminals = ["a", "b", "c", "n"]
        bus() = Dict{String,Any}("terminal_names" => terminals,
                                 "perfectly_grounded_terminals" => ["n"])
        net = Dict{String,Any}("bus" => Dict{String,Any}("src" => bus(), "b" => bus()),
            "voltage_source" => Dict{String,Any}("s" => Dict{String,Any}("bus" => "src",
                "terminal_map" => terminals, "v_magnitude" => [v, v, v, 0.0],
                "v_angle" => [0.0, -2π / 3, 2π / 3, 0.0])),
            "line" => Dict{String,Any}("l" => Dict{String,Any}("bus_from" => "src", "bus_to" => "b",
                "terminal_map_from" => terminals, "terminal_map_to" => terminals,
                "linecode" => "lc", "length" => 1.0)),
            "linecode" => Dict{String,Any}("lc" => Dict{String,Any}(
                "R_series_$(i)_$(j)" => i == j ? 1e-4 : 0.0 for i in 1:4, j in 1:4)))
        _, mf = augment_case(net; recipe)
        Dict(e.field => (e.rule, e.confidence) for e in mf.entries if e.component_id == "b")
    end
    limits = ("vpn_min", "vpn_max", "vpp_min", "vpp_max")
    standard = ("EN50160:2010§4.2.2", :standard)
    planning = ("planning_practice", :heuristic)
    for (v, expected) in ((230.0, standard), (6350.0, planning), (38_105.0, planning))
        found = bound_sources(v)
        @test all(field -> found[field] == expected, limits)
    end

    # A preset is the source of the bounds it states, and of no others: the
    # EN 50160 preset has no HV band, so the ±5 % on an HV bus stays planning practice.
    preset = voltage_limit_recipe("EN50160")
    mv = bound_sources(6350.0; recipe = preset)
    @test all(field -> mv[field] == ("grid_code:EN50160", :standard), limits)
    hv = bound_sources(38_105.0; recipe = preset)
    @test hv["vpp_min"] == hv["vpp_max"] == planning
end

@testset "T1: Voltage bounds — physically bracket actual voltages" begin
    # Regression for the 4-wire bounds bug: the injected vpn/vpp bounds must
    # bracket the real operating voltages. For a 230 V (L-N) source with a
    # grounded neutral the actual voltages at b1 are ≈230 V phase-to-neutral
    # and ≈230√3 ≈ 398 V phase-to-phase. The previous (buggy) bounds required
    # vpn ≈ 120-146 V and vpp ≈ 207-253 V — physically impossible.
    net  = _lv_net()
    net′, _ = augment_case(net)
    b1 = net′["bus"]["b1"]

    v_pn_actual = 230.0              # phase-to-neutral (neutral grounded)
    v_pp_actual = 230.0 * sqrt(3.0)  # line-to-line ≈ 398 V

    @test all(b1["vpn_min"] .< v_pn_actual .< b1["vpn_max"])
    @test all(b1["vpp_min"] .< v_pp_actual .< b1["vpp_max"])
end

@testset "T1: Voltage bounds — MV tighter than LV" begin
    net  = _mv_lv_net()
    net′, _ = augment_case(net)

    mv = net′["bus"]["mv_src"]
    lv = net′["bus"]["lv_bus"]

    # v_min/v_max are solver regularization — same pu band at all levels (per-phase arrays)
    @test all(≈(6350.0 * 0.85; atol=1.0), mv["v_min"])
    @test all(≈(6350.0 * 1.15; atol=1.0), mv["v_max"])

    # MV source bus gets v_min/v_max but NOT vpn/vpp/vneg (source bus)
    @test !haskey(mv, "vpn_min")
    @test !haskey(mv, "vpp_min")

    # LV bus: v_min/v_max use same 0.85/1.15 band
    lv_vnom = get(voltage_level_analysis(net, Finding[])["bus_voltage_map"], "lv_bus", NaN)
    @test all(≈(lv_vnom * 0.85; atol=1.0), lv["v_min"])
    @test all(≈(lv_vnom * 1.15; atol=1.0), lv["v_max"])

    # MV vpn band (±6%) is tighter than LV vpn band (±10%) in per-unit terms
    # lv_bus is a four-wire LV bus so it gets vpn bounds (per-phase array, length 3)
    lv_vpn_nom = lv_vnom
    @test lv["vpn_min"] isa Vector && length(lv["vpn_min"]) == 3
    lv_vpn_range = first(lv["vpn_max"]) - first(lv["vpn_min"])
    @test lv_vpn_range / lv_vpn_nom ≈ 0.20  atol=0.01   # ±10 % → 20 % window
end

@testset "T1: Voltage bounds — never overwrite existing" begin
    net = _lv_net()
    net["bus"]["b1"]["vpn_min"] = 199.0   # deliberately set

    net′, mf = augment_case(net)

    # Pre-existing value unchanged
    @test net′["bus"]["b1"]["vpn_min"] == 199.0

    # vpn_min not in manifest entries for b1
    @test !any(e -> e.component_id == "b1" && e.field == "vpn_min", mf.entries)
end

@testset "T1: Voltage bounds — single-phase bus (no vpp)" begin
    net = parse_bmopf("""
    {"bus":{
        "src":{"terminal_names":["1","n"],
               "perfectly_grounded_terminals":["n"]},
        "b1": {"terminal_names":["1","n"],
               "perfectly_grounded_terminals":["n"]}},
     "voltage_source":{"vs":{"bus":"src","terminal_map":["1"],
         "v_magnitude":[230.0],"v_angle":[0.0]}},
     "linecode":{"lc":{"R_series_1_1":0.001}},
     "line":{"l1":{"bus_from":"src","bus_to":"b1",
         "terminal_map_from":["1","n"],"terminal_map_to":["1","n"],
         "linecode":"lc","length":50.0}},
     "load":{"ld":{"bus":"b1","terminal_map":["1","n"],
         "configuration":"SINGLE_PHASE",
         "p_nom":[500.0],"q_nom":[0.0]}}}
    """; from_string=true)

    net′, _ = augment_case(net)
    b1 = net′["bus"]["b1"]

    @test haskey(b1, "v_min")
    @test haskey(b1, "vpn_min")   # single-phase: vpn still applies
    @test !haskey(b1, "vpp_min")  # only 1 phase terminal → no vpp
    @test !haskey(b1, "vneg_max") # only 1 phase terminal → no vneg
end

# ── T2: Thermal limits ───────────────────────────────────────────────────────

@testset "T2: Thermal — 50 mm² distinct linecode (R₁₁ = 0.396 mΩ/m)" begin
    # Use a "distinct" linecode (non-uniform off-diagonals from a geometry-derived
    # matrix) so provenance_analysis gives verdict = "distinct" → confidence :high.
    # R₁₁ = 0.396 mΩ/m less the earth return (mutuals 0.047 to 0.052 mΩ/m, 50 Hz
    # term 0.049) is 0.346 mΩ/m, which matches 50 mm² copper → 170 A.
    net = parse_bmopf("""
    {"bus":{
        "src":{"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"]},
        "b1": {"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"]}},
     "voltage_source":{"vs":{"bus":"src","terminal_map":["1","2","3"],
         "v_magnitude":[230.0,230.0,230.0],"v_angle":[0.0,-2.0944,2.0944]}},
     "linecode":{"lc_dist":{
         "R_series_1_1":0.000396,"R_series_2_2":0.000396,"R_series_3_3":0.000396,
         "R_series_1_2":0.000049,"R_series_1_3":0.000052,"R_series_2_3":0.000047,
         "R_series_2_1":0.000049,"R_series_3_1":0.000052,"R_series_3_2":0.000047,
         "X_series_1_1":0.00008,"X_series_2_2":0.00008,"X_series_3_3":0.00008,
         "X_series_1_2":0.00003,"X_series_1_3":0.00002,"X_series_2_3":0.000025,
         "X_series_2_1":0.00003,"X_series_3_1":0.00002,"X_series_3_2":0.000025}},
     "line":{"l1":{"bus_from":"src","bus_to":"b1",
         "terminal_map_from":["1","2","3"],"terminal_map_to":["1","2","3"],
         "linecode":"lc_dist","length":100.0}},
     "load":{"ld":{"bus":"b1","terminal_map":["1","2","3","n"],"configuration":"WYE",
         "p_nom":[1000.0,1000.0,1000.0],"q_nom":[0.0,0.0,0.0]}}}
    """; from_string=true)

    net′, mf = augment_case(net; recipe=AugmentationRecipe(apply_thermal=true))

    lc = net′["linecode"]["lc_dist"]
    @test haskey(lc, "i_max")
    @test length(lc["i_max"]) == 3          # 3 conductors (no neutral in this linecode)
    @test all(x -> x ≈ 170.0, lc["i_max"]) # underground XLPE, 50 mm²

    e = only(filter(x -> x.component_id == "lc_dist" && x.field == "i_max" &&
                         x.new_value !== nothing, mf.entries))
    @test e.new_value == [170.0, 170.0, 170.0]
    @test contains(e.rule, "heuristic_ampacity")
    @test e.confidence == :heuristic   # impedance structure cannot establish ampacity
end

@testset "T2: Thermal — existing i_max not overwritten" begin
    net = _lv_net()
    net["linecode"]["lc"]["i_max"] = [99.0, 99.0, 99.0, 99.0]

    net′, mf = augment_case(net; recipe=AugmentationRecipe(apply_thermal=true))

    @test net′["linecode"]["lc"]["i_max"] == [99.0, 99.0, 99.0, 99.0]
    @test !any(e -> e.component_id == "lc" && e.field == "i_max" &&
                    e.new_value !== nothing, mf.entries)
end

@testset "T2: Thermal — R₁₁ outside lookup range → skipped" begin
    net = _lv_net()
    net["linecode"]["lc"]["R_series_1_1"] = 0.00001  # 0.01 mΩ/m — below table minimum
    # Reach the lookup gate with a complete complex-matrix signature. Missing
    # X is now unassessed and conservatively skips thermal inference earlier.
    for k in 1:4
        net["linecode"]["lc"]["X_series_$(k)_$(k)"] = 0.0001
    end

    net′, mf = augment_case(net; recipe=AugmentationRecipe(apply_thermal=true))

    @test !haskey(net′["linecode"]["lc"], "i_max")
    e = only(filter(x -> x.component_id == "lc" && x.field == "i_max", mf.entries))
    @test contains(e.note, "outside lookup range")
end

@testset "T2: Thermal — incomplete matrix evidence remains unassessed" begin
    net = _lv_net()
    net["linecode"]["lc"]["R_series_1_1"] = 0.0003
    observed = provenance_analysis(net, Finding[])["linecodes"]["by_linecode"]["lc"]
    @test observed["verdict"] == "unassessed"
    @test observed["balance_reason"] == "missing_or_incompatible_X_matrix"
    target, manifest = augment_case(net; recipe=AugmentationRecipe(apply_thermal=true))
    @test !haskey(target["linecode"]["lc"], "i_max")
    entry = only(filter(e -> e.component_id == "lc" && e.field == "i_max", manifest.entries))
    @test entry.new_value === nothing
    @test entry.confidence == :low
end

@testset "i_max: single-phase length-1 standardized to per-conductor [phase, neutral]" begin
    net = parse_bmopf("""
    {"bus":{"b":{"terminal_names":["1","n"]}},
     "voltage_source":{"vs":{"bus":"b","terminal_map":["1"],"v_magnitude":[230.0],"v_angle":[0.0]}},
     "ibr":{"v":{"bus":"b","terminal_map":["1","n"],"topology":"SINGLE_PHASE","prime_mover":"PV",
         "s_max":[5000.0],"i_max":[20.0]}},
     "generator":{"g":{"bus":"b","terminal_map":["1","n"],"configuration":"SINGLE_PHASE",
         "p_max":[1000.0],"i_max":[15.0]}}}
    """; from_string=true)
    net′, mf = augment_case(net; recipe=AugmentationRecipe(apply_thermal=true))
    @test net′["ibr"]["v"]["i_max"] == [20.0, 20.0]
    @test net′["generator"]["g"]["i_max"] == [15.0, 15.0]
    @test any(e -> e.component_id == "v" && e.field == "i_max" &&
                   e.new_value == [20.0, 20.0], mf.entries)

    # A length-2 single-phase i_max is already canonical — left untouched.
    net2 = parse_bmopf("""
    {"bus":{"b":{"terminal_names":["1","n"]}},
     "voltage_source":{"vs":{"bus":"b","terminal_map":["1"],"v_magnitude":[230.0],"v_angle":[0.0]}},
     "ibr":{"v":{"bus":"b","terminal_map":["1","n"],"topology":"SINGLE_PHASE","prime_mover":"PV",
         "s_max":[5000.0],"i_max":[20.0,8.0]}}}
    """; from_string=true)
    net2′, _ = augment_case(net2)
    @test net2′["ibr"]["v"]["i_max"] == [20.0, 8.0]
end

@testset "T2: Thermal — low-confidence linecode skipped at default threshold" begin
    # Make linecode look sequence-derived by making R matrix exactly balanced
    # so verdict = "exactly_balanced" → confidence = :low < threshold :medium
    r = 0.000396; r_off = (r - r/3)/2  # balanced off-diagonal
    net = parse_bmopf("""
    {"bus":{
        "src":{"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"]},
        "b1": {"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"]}},
     "voltage_source":{"vs":{"bus":"src","terminal_map":["1","2","3"],
         "v_magnitude":[230.0,230.0,230.0],"v_angle":[0.0,-2.0944,2.0944]}},
     "linecode":{"lc_seq":{
         "R_series_1_1":$(r),"R_series_2_2":$(r),"R_series_3_3":$(r),
         "R_series_1_2":$(r_off),"R_series_1_3":$(r_off),"R_series_2_3":$(r_off),
         "R_series_2_1":$(r_off),"R_series_3_1":$(r_off),"R_series_3_2":$(r_off),
         "X_series_1_1":0.0001,"X_series_2_2":0.0001,"X_series_3_3":0.0001}},
     "line":{"l1":{"bus_from":"src","bus_to":"b1",
         "terminal_map_from":["1","2","3"],"terminal_map_to":["1","2","3"],
         "linecode":"lc_seq","length":100.0}},
     "load":{"ld":{"bus":"b1","terminal_map":["1","2","3","n"],"configuration":"WYE",
         "p_nom":[1000.0,1000.0,1000.0],"q_nom":[0.0,0.0,0.0]}}}
    """; from_string=true)

    net′, mf = augment_case(net; recipe=AugmentationRecipe(apply_thermal=true))

    # i_max should NOT be written (confidence :low < threshold :medium)
    @test !haskey(net′["linecode"]["lc_seq"], "i_max")
    e = only(filter(x -> x.component_id == "lc_seq" && x.field == "i_max", mf.entries))
    @test contains(e.note, "confidence")

    # But with thermal_min_confidence = :low it should be written
    net2′, _ = augment_case(net; recipe=AugmentationRecipe(apply_thermal=true, thermal_min_confidence=:low))
    @test haskey(net2′["linecode"]["lc_seq"], "i_max")

    # Regression: a per-call config override of [thermal].tolerance must be
    # honored (the tolerance used to be baked into a module-load constant).
    # R₁₁ = 0.43 mΩ/m less the mutual 0.132 mΩ/m is 0.298 mΩ/m, 11 % from the
    # nearest table row (0.268): it matches under the default 15 % tolerance
    # but not under a 1 % override.
    net_off = deepcopy(net)
    for k in ("R_series_1_1", "R_series_2_2", "R_series_3_3")
        net_off["linecode"]["lc_seq"][k] = 0.00043
    end
    recipe_low = AugmentationRecipe(apply_thermal=true, thermal_min_confidence=:low)
    netd′, _ = augment_case(net_off; recipe=recipe_low)
    @test haskey(netd′["linecode"]["lc_seq"], "i_max")   # default 15 % matches

    tight = deepcopy(load_config())
    tight["thermal"]["tolerance"] = 0.01
    net3′, mf3 = augment_case(net_off; recipe=recipe_low, config=tight)
    @test !haskey(net3′["linecode"]["lc_seq"], "i_max")
    e3 = only(filter(x -> x.component_id == "lc_seq" && x.field == "i_max", mf3.entries))
    @test contains(e3.note, "outside lookup range")
end

# ── T3: Generation ───────────────────────────────────────────────────────────

@testset "T3: Generation — slack cost priced on the voltage source when absent" begin
    net  = _lv_net()
    net′, mf = augment_case(net)

    # No phantom slack generator is created; the cost is priced on the source.
    @test !any(get(g, "_slack", false) for g in values(get(net′, "generator", Dict())))
    vs = net′["voltage_source"]["vs"]
    @test vs["cost"] == [1.0, 1.0, 1.0]
    @test !haskey(vs, "p_min")
    @test !haskey(vs, "p_max")

    e = only(filter(x -> x.component_type == :voltage_source && x.field == "cost", mf.entries))
    @test contains(e.rule, "TFspec")
end

@testset "T3: Generation — existing source cost not overwritten" begin
    net = _lv_net()
    net["voltage_source"]["vs"]["cost"] = [2.0, 2.0, 2.0]

    net′, mf = augment_case(net)

    @test net′["voltage_source"]["vs"]["cost"] == [2.0, 2.0, 2.0]   # unchanged
    @test !any(e -> e.component_type == :voltage_source && e.field == "cost", mf.entries)
end

@testset "T3: Generation — q bounds added from p_max" begin
    net  = _lv_net_with_gen()
    net′, mf = augment_case(net)

    g = net′["generator"]["g1"]
    @test haskey(g, "q_min")
    @test haskey(g, "q_max")

    tan_phi = tan(acos(0.90))
    @test g["q_max"] ≈ [500.0 * tan_phi, 500.0 * tan_phi, 500.0 * tan_phi]  rtol=1e-6
    @test g["q_min"] ≈ -g["q_max"]

    e_min = only(filter(x -> x.component_id == "g1" && x.field == "q_min", mf.entries))
    @test contains(e_min.rule, "EN50549")
end

@testset "T3: Generation — q bounds not overwritten" begin
    net = _lv_net_with_gen()
    net["generator"]["g1"]["q_min"] = [-100.0, -100.0, -100.0]
    net["generator"]["g1"]["q_max"] = [ 100.0,  100.0,  100.0]

    net′, _ = augment_case(net)

    @test net′["generator"]["g1"]["q_min"] == [-100.0, -100.0, -100.0]
    @test net′["generator"]["g1"]["q_max"] == [ 100.0,  100.0,  100.0]
end

# ── T4: Manifest ─────────────────────────────────────────────────────────────

@testset "T4: Manifest — structure and deep-copy guarantee" begin
    net  = _lv_net()
    net′, mf = augment_case(net)

    @test mf isa TransformationManifest
    @test length(mf.entries) > 0
    @test all(e isa TransformEntry for e in mf.entries)

    # findings_after should have fewer or equal I.BENCH.AUGMENTATION items
    n_before = count(f -> f.code == "I.BENCH.AUGMENTATION", mf.findings_before)
    n_after  = count(f -> f.code == "I.BENCH.AUGMENTATION", mf.findings_after)
    @test n_after <= n_before

    # Deep copy: mutating net′ must not affect net
    net′["bus"]["b1"]["v_min"] = [-999.0, -999.0, -999.0]
    @test !haskey(get(net["bus"], "b1", Dict()), "v_min")
end

@testset "T4: Manifest — JSON round-trip" begin
    net  = _lv_net()
    _, mf = augment_case(net)

    d = manifest_to_dict(mf)
    @test d isa Dict{String,Any}
    @test haskey(d, "created_at")
    @test haskey(d, "entries")
    @test d["entries"] isa Vector
    @test all(e -> haskey(e, "component_type") && haskey(e, "field") &&
                   haskey(e, "rule") && haskey(e, "confidence"), d["entries"])
end

@testset "T4: Manifest — render_manifest produces non-empty output" begin
    net  = _lv_net()
    _, mf = augment_case(net)

    buf = IOBuffer()
    render_manifest(mf; io=buf)
    out = String(take!(buf))
    @test length(out) > 50
    @test contains(out, "Augmentation manifest")
end

@testset "T4: Manifest — render covers IBR and unknown component types" begin
    # Guards against the render loop silently dropping entries whose
    # component_type is not in the hardcoded preferred list (e.g. :ibr,
    # which once rendered only the summary header with no detail).
    entries = [
        TransformEntry(:ibr, "pv_b1", "s_max", nothing, [8000.0],
                       "IBR_PLACEMENT/load_following", :synthetic, "placed"),
        TransformEntry(:shunt, "sh1", "gs", nothing, 0.1,
                       "SOME_RULE", :synthetic, "future type"),
    ]
    mf = TransformationManifest("ts", nothing, entries, Finding[], Finding[])

    buf = IOBuffer(); render_manifest(mf; io=buf)
    out = String(take!(buf))
    @test contains(out, "IBR")
    @test contains(out, "pv_b1")
    @test contains(out, "s_max")
    @test contains(out, "SHUNT")        # unknown type still rendered, not dropped
    @test contains(out, "sh1")
end

@testset "T4: Manifest — pass flags respected" begin
    net = _lv_net()

    # Disable all passes — net′ should be identical to net (modulo deep copy)
    recipe = AugmentationRecipe(
        apply_v_bounds        = false,
        apply_vpn_bounds      = false,
        apply_vpp_bounds      = false,
        apply_vneg_bounds     = false,
        apply_thermal         = false,
        apply_q_bounds        = false,
        apply_slack_generator = false,
    )
    net′, mf = augment_case(net; recipe)

    @test !haskey(net′["bus"]["b1"], "v_min")
    @test !haskey(net′["voltage_source"]["vs"], "cost")
    @test isempty([e for e in mf.entries if e.new_value !== nothing])
end

@testset "T4: Manifest — pre-supplied analysis reused" begin
    net  = _lv_net()
    # Run analysis once and pass it in — should not error
    a    = analyze(net)
    analysis_dict = Dict{String,Any}(
        "voltage_levels" => voltage_level_analysis(net, Finding[]),
        "provenance"     => provenance_analysis(net, Finding[]),
    )
    net′, mf = augment_case(net; analysis=analysis_dict)
    @test haskey(net′["bus"]["b1"], "v_min")   # bounds still applied
end

@testset "T4: analysis keyword accepts analyze() output (#499)" begin
    net = _lv_net()
    fields(mf) = Set((e.component_id, e.field) for e in mf.entries)
    _, mf0 = augment_case(net)
    rep = analyze(net)
    _, mf_rep = augment_case(net; analysis = rep)                 # SummaryReport
    _, mf_res = augment_case(net; analysis = rep.results)         # Symbol keys
    @test fields(mf_rep) == fields(mf0)
    @test fields(mf_res) == fields(mf0)

    # the given analysis is used, not recomputed: an empty voltage map means
    # the bounds pass has no nominal voltages and writes no bus bounds
    empty_vl = Dict(:voltage_levels => Dict{String,Any}(
                        "bus_voltage_map" => Dict{String,Float64}()),
                    :provenance => rep.results[:provenance])
    net_e, _ = augment_case(net; analysis = empty_vl)
    @test !haskey(net_e["bus"]["b1"], "v_min")

    # an analysis holding none of the needed entries is an error
    @test_throws ArgumentError augment_case(net; analysis = Dict("foo" => 1))
    @test_throws ArgumentError augment_case(net; analysis = "voltage_levels")
    @test_throws ArgumentError add_generators(net; analysis = Dict(:provenance => 1))
    @test_throws ArgumentError add_ibrs(net; analysis = Dict("foo" => 1))

    # placement accepts a SummaryReport too
    _, gmf0 = add_generators(net)
    _, gmf  = add_generators(net; analysis = rep)
    @test fields(gmf) == fields(gmf0)
    _, imf0 = add_ibrs(net)
    _, imf  = add_ibrs(net; analysis = rep)
    @test fields(imf) == fields(imf0)
end

@testset "T3: reactive-capability rule labels (#500)" begin
    net = _lv_net_with_gen()
    rule_conf(mf, ct) = only(unique((e.rule, e.confidence) for e in mf.entries
                                     if e.component_type == ct && e.field == "q_max"))
    _, mf90 = augment_case(net)
    @test rule_conf(mf90, :generator) == ("EN50549-1:2019_cos_phi_0.90", :standard)
    _, mf95 = augment_case(net; recipe = AugmentationRecipe(q_capability_pf = 0.95))
    rule95, conf95 = rule_conf(mf95, :generator)
    @test !occursin("1547", rule95) && conf95 === :heuristic
    @test rule95 == "cos_phi_0.95_P_based"

    inet = parse_bmopf("""
    {"bus":{"b":{"terminal_names":["1","n"]}},
     "voltage_source":{"vs":{"bus":"b","terminal_map":["1"],"v_magnitude":[230.0],"v_angle":[0.0]}},
     "ibr":{"v":{"bus":"b","terminal_map":["1","n"],"topology":"SINGLE_PHASE",
         "prime_mover":"PV","s_max":[5000.0]}}}
    """; from_string=true)
    _, imf90 = augment_case(inet)
    @test rule_conf(imf90, :ibr) == ("EN50549-1:2019_cos_phi_0.9_ibr_default", :standard)
    _, imf95 = augment_case(inet; recipe = AugmentationRecipe(ibr_default_pf = 0.95))
    @test rule_conf(imf95, :ibr) == ("cos_phi_0.95_P_based_ibr_default", :heuristic)
end

@testset "T5: battery p_min and prime_mover validation (#501)" begin
    bnet(extra) = parse_bmopf("""
    {"bus":{"b":{"terminal_names":["1","n"]}},
     "voltage_source":{"vs":{"bus":"b","terminal_map":["1"],"v_magnitude":[230.0],"v_angle":[0.0]}},
     "ibr":{"v":{"bus":"b","terminal_map":["1","n"],"topology":"SINGLE_PHASE",
         "prime_mover":"BATTERY","s_max":[5000.0]$extra}}}
    """; from_string=true)
    net′, mf = augment_case(bnet(""))
    v = net′["ibr"]["v"]
    @test v["p_min"] == -v["p_max"]
    e = only(filter(x -> x.component_id == "v" && x.field == "p_min", mf.entries))
    @test e.rule == "BATTERY_symmetric_charge" && e.confidence === :heuristic

    # an explicit p_min is kept
    net2′, _ = augment_case(bnet(""","p_min":[-1000.0]"""))
    @test net2′["ibr"]["v"]["p_min"] == [-1000.0]

    # GENERIC keeps no p_min (no assumption about its active-power range)
    gnet = bnet("")
    gnet["ibr"]["v"]["prime_mover"] = "GENERIC"
    gnet′, _ = augment_case(gnet)
    @test !haskey(gnet′["ibr"]["v"], "p_min")

    # add_ibrs validates prime_mover against the data-model values
    lv = _lv_net()
    @test_throws ArgumentError add_ibrs(lv; recipe = IBRRecipe(prime_mover = :pv))
    @test_throws ArgumentError add_ibrs(lv; recipe = IBRRecipe(prime_mover = :EV))
    placed, _ = add_ibrs(lv; recipe = IBRRecipe(prime_mover = :BATTERY))
    aug, _ = augment_case(placed)
    for ibr in values(aug["ibr"])
        @test ibr["prime_mover"] == "BATTERY"
        @test ibr["p_min"] == -ibr["p_max"]
    end
end

# ── T0: Voltage-level snapping ───────────────────────────────────────────────

# LV feeder declared at a non-standard 240 V (e.g. an imported 240/415 V model).
function _lv240_net()
    parse_bmopf("""
    {"bus":{
        "src":{"terminal_names":["1","2","3","n"],
               "perfectly_grounded_terminals":["n"]},
        "b1": {"terminal_names":["1","2","3","n"],
               "perfectly_grounded_terminals":["n"]}},
     "voltage_source":{"vs":{"bus":"src",
         "terminal_map":["1","2","3"],
         "v_magnitude":[240.0,240.0,240.0],
         "v_angle":[0.0,-2.0944,2.0944]}},
     "linecode":{"lc":{"R_series_1_1":0.000396,"R_series_2_2":0.000396,
                       "R_series_3_3":0.000396,"R_series_4_4":0.000396}},
     "line":{"l1":{"bus_from":"src","bus_to":"b1",
         "terminal_map_from":["1","2","3","n"],"terminal_map_to":["1","2","3","n"],
         "linecode":"lc","length":100.0}},
     "load":{"ld":{"bus":"b1","terminal_map":["1","2","3","n"],
         "configuration":"WYE",
         "p_nom":[1000.0,1000.0,1000.0],"q_nom":[0.0,0.0,0.0]}}}
    """; from_string=true)
end

@testset "T0: Voltage snap — _snap_voltage rule" begin
    lv = BMOPFTools._resolve_snap_levels(
            Dict("preset" => "IEC_50Hz", "levels" => Float64[]))
    snap(v) = BMOPFTools._snap_voltage(v, lv, 0.10)
    @test snap(240.0) ≈ 230.0          # within 10 % of 230 → snaps
    @test snap(250.0) ≈ 230.0          # 250/230 − 1 ≈ 8.7 % → snaps
    @test snap(230.0) ≈ 230.0          # already standard
    @test snap(277.0) ≈ 277.0          # >10 % from 230; not a 50 Hz level → kept
    @test snap(207.0) ≈ 230.0          # lower edge of the band
    # 11 kV L-L ↔ 6351 V L-N is in the preset; 6600 (≈11.4 kV) snaps to it.
    @test snap(6600.0) ≈ 11000.0 / sqrt(3)
    # Empty level list / "none" preset is a no-op.
    @test BMOPFTools._snap_voltage(240.0, Float64[], 0.10) == 240.0
end

@testset "T0: Voltage snap — neighboring medium-voltage levels" begin
    lv = BMOPFTools._resolve_snap_levels(Dict("preset" => "IEC_50Hz", "levels" => Float64[]))
    # Line-to-line kV in and out; a value that is not snapped comes back unchanged.
    kv(x) = BMOPFTools._snap_voltage(x * 1e3 / sqrt(3), lv, 0.10) * sqrt(3) / 1e3
    # Every level the 50 Hz preset is meant to hold stays where it is.
    for level in (3, 3.3, 6, 6.6, 10, 11, 20, 22, 30, 33, 35, 66, 132, 220, 275, 400)
        @test kv(level) ≈ level rtol=RTOL_IDENTITY
    end
    # Halfway between two neighbors nothing is clear; a fifth of the way it is,
    # because the other of two levels 10 % apart is then more than 7 % away.
    for (lo, hi) in ((3, 3.3), (6, 6.6), (10, 11), (20, 22), (30, 33))
        @test kv((lo + hi) / 2) ≈ (lo + hi) / 2 rtol=RTOL_IDENTITY
        @test kv(lo + (hi - lo) / 5) ≈ lo rtol=RTOL_IDENTITY
        @test kv(hi - (hi - lo) / 5) ≈ hi rtol=RTOL_IDENTITY
    end
    # The no-load secondary voltages of transformers, 5 % above 3 to 30 kV.
    for v in (3.15, 6.3, 10.5, 21, 31.5)
        @test kv(v) ≈ v rtol=RTOL_IDENTITY
    end
    # Only one level within 10 %: the distance to it does not matter.
    @test kv(11.55) ≈ 11 rtol=RTOL_IDENTITY
    @test kv(9.5) ≈ 10 rtol=RTOL_IDENTITY
    # No level within 10 %.
    @test kv(15) ≈ 15 rtol=RTOL_IDENTITY
    @test kv(110) ≈ 110 rtol=RTOL_IDENTITY
end

@testset "T0: Voltage snap — when a second level is plausible" begin
    # Nominal voltages of `kvs` (line-to-line) for v (line-to-line), nearest first.
    function cand(v, kvs; tol=0.10)
        BMOPFTools._snap_candidates(v / sqrt(3), collect(Float64, kvs) ./ sqrt(3), tol) .* sqrt(3)
    end
    same(a, b) = length(a) == length(b) && all(isapprox.(a, b; rtol=RTOL_IDENTITY))
    iec = BMOPFTools._resolve_snap_levels(Dict("preset" => "IEC_50Hz")) .* (sqrt(3) / 1e3)
    ansi = BMOPFTools._resolve_snap_levels(Dict("preset" => "ANSI_60Hz")) .* (sqrt(3) / 1e3)

    # A source at up to ±6 % of its nominal voltage never moves a network to the
    # neighboring level: the result is its own level, or two candidates.
    for (level, other) in ((3, 3.3), (6, 6.6), (10, 11), (20, 22), (30, 33), (33, 35)), pu in 0.94:0.005:1.06
        for (own, wrong) in ((level, other), (other, level))
            c = cand(own * pu, iec)
            @test !(length(c) == 1 && isapprox(only(c), wrong; rtol=RTOL_IDENTITY))
        end
    end
    @test same(cand(33 * 1.05, iec), [35, 33])
    @test same(cand(33.0, iec), [33]) && same(cand(35.0, iec), [35])

    # A second level 7 % away is plausible, one further is not. 107 is 7 % above
    # 100 and 2 % from 107/1.02; the third argument moves it across the limit.
    @test length(cand(106.9, (100, 106.9 / 1.02))) == 2
    @test same(cand(107.1, (100, 107.1 / 1.02)), [107.1 / 1.02])
    # Beyond 7 % both must be within the tolerance and the nearest twice as near.
    # 1.04 of the nearest: the other at 1.0799 is too near, at 1.0801 it is clear.
    @test length(cand(100.0, (100 / 1.04, 100 / 1.0799))) == 2
    @test same(cand(100.0, (100 / 1.04, 100 / 1.0801)), [100 / 1.04])
    # The 7 % does not shrink with the tolerance: 10.5 kV is 4.5 % from 11 kV and
    # 5 % from 10 kV, so a tolerance of 4.8 % holds only the first.
    @test same(cand(10.5, iec; tol=0.048), [11, 10])
    @test isempty(cand(10.5, iec; tol=0.04))

    # 12.47 and 13.2 kV are 5.8 % apart: 12.8 kV is ambiguous, the names are not,
    # although 12.47 kV/√3 = 7199.6 V and the level is 7200 V.
    @test length(cand(12.8, ansi)) == 2
    for name in (12.47, 13.2)
        @test only(cand(name, ansi)) ≈ name rtol=BMOPFTools._SNAP_AT_LEVEL
    end
    # With 13.8 kV added, 13.2 kV at 1.03 pu is not moved to it.
    @test length(cand(13.2 * 1.03, [ansi; 13.8])) == 2

    # A second value of a level does not make it ambiguous; the nearest is used.
    snap(v, preset, custom) = BMOPFTools._snap_voltage(v,
        BMOPFTools._resolve_snap_levels(Dict("preset" => preset, "levels" => custom)), 0.10)
    @test snap(11_200 / sqrt(3), "IEC_50Hz", [6350.85]) ≈ 11_000 / sqrt(3) rtol=1 / 6350   # 1 V
    @test snap(416 / sqrt(3), "IEC_50Hz", [230.94]) == 230.94
    @test snap(225.0, "IEC_50Hz", [230.94]) == 230.0
    # Custom levels alone, and a real neighbor among them.
    @test snap(240.0, "none", [231.0]) == 231.0
    @test snap(240.0, "none", [231.0, 250.0]) == 240.0
end

@testset "T0: Voltage snap — a 10 kV and a 10.5 kV network" begin
    function augmented(v_ll)
        net = _lv240_net()
        net["voltage_source"]["vs"]["v_magnitude"] = fill(v_ll / sqrt(3), 3)
        cfg = BMOPFTools.load_config()
        cfg["augment"]["voltage_snap"]["enabled"] = true
        augment_case(net; config=cfg)
    end
    ambiguous(mf) = [f for f in mf.edit_findings if f.code == "I.PROV.VOLTAGE_SNAP_AMBIGUOUS"]
    bounds(net′) = Dict(k => net′["bus"]["b1"][k] for k in ("v_min", "v_max", "vpn_min", "vpn_max", "vpp_min", "vpp_max")
                        if haskey(net′["bus"]["b1"], k))

    # 10 kV is a level, so snapping changes nothing: the bounds are those of the
    # same case without it.
    net′, mf = augmented(10_000.0)
    plain = _lv240_net(); plain["voltage_source"]["vs"]["v_magnitude"] = fill(10_000 / sqrt(3), 3)
    expected = bounds(first(augment_case(plain)))
    @test !isempty(expected) && isempty(ambiguous(mf))
    @test keys(bounds(net′)) == keys(expected)
    @test all(isapprox(bounds(net′)[k], expected[k]; rtol=RTOL_IDENTITY) for k in keys(expected))
    @test all(<(10_000 / sqrt(3)), net′["bus"]["b1"]["v_min"])

    # 10.5 kV is not snapped, and the manifest says which buses and why.
    net′, mf = augmented(10_500.0)
    @test !any(haskey(b, "v_declared") for b in values(net′["bus"]))
    f = only(ambiguous(mf))
    @test f.severity == INFO && f.detail["buses"] == ["b1", "src"]
    @test f.detail["v_nom"] ≈ fill(10_500 / sqrt(3), 2) rtol=RTOL_IDENTITY
    @test f.detail["levels"] ≈ [10_000, 11_000] ./ sqrt(3) rtol=RTOL_IDENTITY
    # It survives JSON.
    d = only(filter(x -> x["code"] == "I.PROV.VOLTAGE_SNAP_AMBIGUOUS", manifest_to_dict(mf)["edit_findings"]))
    d = BMOPFTools.JSON3.read(BMOPFTools.JSON3.write(d))
    @test collect(d.detail.buses) == ["b1", "src"] && d.severity == "INFO"
    # Two pairs of levels in one case give two Findings, each with its own bus.
    nominal = Dict("a" => 10_500 / sqrt(3), "b" => 34_650 / sqrt(3), "c" => 230.0)
    net = Dict{String,Any}("bus" => Dict{String,Any}(k => Dict{String,Any}() for k in keys(nominal)))
    found = Finding[]
    BMOPFTools._apply_voltage_snap!(net, BMOPFTools.TransformEntry[],
        Dict("enabled" => true, "preset" => "IEC_50Hz"), nominal; findings=found)
    @test [f.detail["buses"] for f in found] == [["a"], ["b"]]
    @test found[2].detail["levels"] ≈ [33_000, 35_000] ./ sqrt(3) rtol=RTOL_IDENTITY
    @test all(isempty, values(net["bus"]))
    # Off by default: no Finding.
    plain["voltage_source"]["vs"]["v_magnitude"] = fill(10_500 / sqrt(3), 3)
    @test isempty(ambiguous(last(augment_case(plain))))
end

@testset "T0: Voltage snap — writes v_declared and shifts bounds to 230" begin
    cfg = BMOPFTools.load_config()
    cfg["augment"]["voltage_snap"]["enabled"] = true
    net′, mf = augment_case(_lv240_net(); config=cfg)

    b1 = net′["bus"]["b1"]
    @test b1["v_declared"] ≈ 230.0
    # Bounds now reference 230, not 240.
    @test all(b1["vpn_max"] .≈ 230.0 * 1.10)
    @test all(b1["v_max"]   .≈ 230.0 * 1.15)
    # Manifest records the snap.
    snaps = [e for e in mf.entries
             if e.field == "v_declared" && e.rule == "IEC60038_snap"]
    @test !isempty(snaps)
    @test snaps[1].new_value ≈ 230.0
end

@testset "T0: Voltage snap — off by default (no change)" begin
    net′, mf = augment_case(_lv240_net())   # default config: snapping disabled
    b1 = net′["bus"]["b1"]
    @test !haskey(b1, "v_declared")
    @test all(b1["vpn_max"] .≈ 240.0 * 1.10)   # bounds still against 240
    @test isempty([e for e in mf.entries if e.rule == "IEC60038_snap"])
end

@testset "T0: Voltage snap — explicit v_declared is respected" begin
    net = _lv240_net()
    net["bus"]["b1"]["v_declared"] = 240.0     # user pinned it deliberately
    cfg = BMOPFTools.load_config()
    cfg["augment"]["voltage_snap"]["enabled"] = true
    net′, _ = augment_case(net; config=cfg)
    @test net′["bus"]["b1"]["v_declared"] ≈ 240.0   # not re-snapped
    @test all(net′["bus"]["b1"]["vpn_max"] .≈ 240.0 * 1.10)
end

@testset "T0: Voltage snap — custom levels only" begin
    cfg = BMOPFTools.load_config()
    cfg["augment"]["voltage_snap"]["enabled"] = true
    cfg["augment"]["voltage_snap"]["preset"]  = "none"
    cfg["augment"]["voltage_snap"]["levels"]  = [230.0]   # only 230 in the table
    net′, _ = augment_case(_lv240_net(); config=cfg)
    @test net′["bus"]["b1"]["v_declared"] ≈ 230.0
end

# ── T-VADIFF: angle-difference bounds augmentation (opt-in) ───────────────────

# Split-phase: MV→center_tap→split-phase LV (legs "1","2", neutral "n").
function _split_phase_net()
    parse_bmopf("""
    {"bus":{
        "mv":{"terminal_names":["1","n"]},
        "lv":{"terminal_names":["1","2","n"]}},
     "voltage_source":{"src":{"bus":"mv","terminal_map":["1"],
         "v_magnitude":[2400.0],"v_angle":[0.0]}},
     "transformer":{"center_tap":{"ct":{"bus_from":"mv","bus_to":"lv",
         "terminal_map_from":["1","n"],"terminal_map_to":["1","n","2"],
         "v_nom_from":2400.0,"v_nom_to":120.0}}},
     "load":{"l1":{"bus":"lv","terminal_map":["1","n"],
         "configuration":"SINGLE_PHASE","p_nom":[1000.0],"q_nom":[0.0]}}}
    """; from_string=true)
end

@testset "T-VADIFF: angle-diff bounds — off by default" begin
    net′, _ = augment_case(_lv_net())          # default recipe: flag off
    @test !haskey(net′["bus"]["b1"], "va_nom")
    @test !haskey(net′["bus"]["b1"], "va_diff_min")
    @test !haskey(net′["bus"]["b1"], "va_diff_max")
end

@testset "T-VADIFF: 3φ bus gets ±120° nominal + ±30° window" begin
    r = AugmentationRecipe(apply_va_diff_bounds = true)
    net′, mf = augment_case(_lv_net(); recipe = r)
    b1 = net′["bus"]["b1"]
    @test b1["va_nom"] ≈ [0.0, -2π/3, 2π/3]
    @test b1["va_diff_min"] ≈ -0.5236  atol=1e-4
    @test b1["va_diff_max"] ≈  0.5236  atol=1e-4
    # Source bus is skipped (its phasor is pinned).
    @test !haskey(net′["bus"]["src"], "va_nom")
    fields = [e.field for e in mf.entries if e.component_id == "b1"]
    @test "va_nom" in fields && "va_diff_min" in fields
end

@testset "T-VADIFF: split-phase legs get 180° nominal; 1φ skipped" begin
    r = AugmentationRecipe(apply_va_diff_bounds = true)
    net′, _ = augment_case(_split_phase_net(); recipe = r)
    lv = net′["bus"]["lv"]
    @test lv["va_nom"] ≈ [0.0, π]               # legs anti-phase
    @test lv["va_diff_min"] ≈ -0.5236  atol=1e-4
    # Single-phase MV bus: no angle-diff data (offset is never guessed).
    @test !haskey(net′["bus"]["mv"], "va_nom")
    @test !haskey(net′["bus"]["mv"], "va_diff_min")
end
