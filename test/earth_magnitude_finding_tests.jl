# Findings on the size of a finite earth tie. Each threshold case is placed
# from a closed form on the fixture data (impedance times length, nameplate
# rated current, line susceptance times length), on both sides of the
# configured ratio. Codes are matched, never message text.
using Test, BMOPFTools, JSON3

_em_case(name) = parse_bmopf(joinpath(@__DIR__, "data", "profiler_systems", name * ".json"))
function _em_findings(net; config=load_config())
    f = Finding[]
    provenance_analysis(net, f; config=config)
    filter(x -> occursin(".PROV.EARTH_", x.code), f)
end
_em_codes(net; kw...) = sort!([f.code for f in _em_findings(net; kw...)])
_em_one(net, code; kw...) = only(f for f in _em_findings(net; kw...) if f.code == code)

# Source, single-phase transformer and one two-wire lateral to a customer, with
# an electrode at the transformer and at the customer. `v` is the secondary
# phase-to-neutral voltage: 120 V and 230 V systems differ in nothing else.
function _em_two_wire(v; r_tx=10.0, r_cust=25.0)
    z = Dict{String,Any}("R_series_1_1" => 0.0004, "X_series_1_1" => 0.0003,
        "R_series_2_2" => 0.0004, "X_series_2_2" => 0.0003,
        "R_series_1_2" => 0.0, "X_series_1_2" => 0.0, "R_series_2_1" => 0.0, "X_series_2_1" => 0.0)
    Dict{String,Any}(
        "terminal_conventions" => Dict{String,Any}("phase" => ["a"], "neutral" => ["n"], "earth" => String[]),
        "bus" => Dict{String,Any}(
            "mv" => Dict{String,Any}("terminal_names" => ["a", "n"], "perfectly_grounded_terminals" => ["n"]),
            "tx" => Dict{String,Any}("terminal_names" => ["a", "n"]),
            "home" => Dict{String,Any}("terminal_names" => ["a", "n"])),
        "voltage_source" => Dict{String,Any}("grid" => Dict{String,Any}("bus" => "mv",
            "terminal_map" => ["a"], "v_magnitude" => [7200.0], "v_angle" => [0.0])),
        "transformer" => Dict{String,Any}("single_phase" => Dict{String,Any}("t" => Dict{String,Any}(
            "bus_from" => "mv", "bus_to" => "tx", "terminal_map_from" => ["a", "n"],
            "terminal_map_to" => ["a", "n"], "v_nom_from" => 7200.0, "v_nom_to" => Float64(v),
            "s_rating" => 25000.0, "r_series_from" => 10.0, "x_series_from" => 30.0,
            "r_series_to" => 0.003, "x_series_to" => 0.009))),
        "linecode" => Dict{String,Any}("two" => z),
        "line" => Dict{String,Any}("svc" => Dict{String,Any}("bus_from" => "tx", "bus_to" => "home",
            "terminal_map_from" => ["a", "n"], "terminal_map_to" => ["a", "n"],
            "linecode" => "two", "length" => 60.0)),
        "load" => Dict{String,Any}("h" => Dict{String,Any}("bus" => "home", "terminal_map" => ["a", "n"],
            "configuration" => "SINGLE_PHASE", "p_nom" => [2000.0], "q_nom" => [500.0], "v_nom" => [Float64(v)])),
        "shunt" => Dict{String,Any}(
            "e_tx" => Dict{String,Any}("bus" => "tx", "terminal_map" => ["n"], "G_1_1" => 1 / r_tx, "B_1_1" => 0.0),
            "e_home" => Dict{String,Any}("bus" => "home", "terminal_map" => ["n"], "G_1_1" => 1 / r_cust, "B_1_1" => 0.0)))
end

@testset "Earth magnitude findings" begin
    # MEN fixture: 415 V, 200 kVA, neutral 0.3 + 0.3j mΩ/m over 90 m and 110 m.
    z1 = abs(90 * (0.0003 + 0.0003im))
    i_rated = 200e3 / (3 * 415 / sqrt(3))

    @testset "field electrode values raise nothing" begin
        @test isempty(_em_codes(_em_case("au_men_four_wire")))
        @test isempty(_em_codes(_em_case("eu_tn_four_wire")))
        @test isempty(_em_codes(_em_case("it_delta_island_capacitive")))
        @test isempty(_em_codes(_em_two_wire(120.0)))
    end

    @testset "W.PROV.EARTH_NEAR_SOLID: conductor ratio" begin
        # The transformer electrode against 90 m of neutral, on either side of
        # the default ratio of 0.05.
        for (factor, fires) in ((0.99, true), (1.01, false))
            net = _em_case("au_men_four_wire")
            net["shunt"]["men_tx"]["G_1_1"] = 1 / (0.05 * z1 * factor)
            @test ("W.PROV.EARTH_NEAR_SOLID" in _em_codes(net)) == fires
        end
        net = _em_case("au_men_four_wire")
        net["shunt"]["men_tx"]["G_1_1"] = 1000.0; net["shunt"]["men_2"]["G_1_1"] = 1000.0
        f = _em_one(net, "W.PROV.EARTH_NEAR_SOLID")
        @test f.severity == BMOPFTools.WARNING && f.detail["n"] == 2
        @test sort([p["bus"] for p in f.detail["points"]]) == ["lv0", "lv2"]
        @test only(p for p in f.detail["points"] if p["bus"] == "lv0")["conductor_ratio"] ≈
              0.001 / z1 rtol=RTOL_IDENTITY
        @test JSON3.read(JSON3.write(f.detail), Dict{String,Any})["n"] == 2
    end

    @testset "W.PROV.EARTH_NEAR_SOLID: not for a single earth" begin
        net = _em_case("eu_tn_four_wire")
        delete!(net["bus"]["lv0"], "perfectly_grounded_terminals")
        net["shunt"] = Dict{String,Any}("e" => Dict{String,Any}("bus" => "lv0",
            "terminal_map" => ["n"], "G_1_1" => 1e6, "B_1_1" => 0.0))
        @test !("W.PROV.EARTH_NEAR_SOLID" in _em_codes(net))
    end

    @testset "W.PROV.EARTH_NEAR_SOLID: not against voltage or rating" begin
        # An ordinary 10 Ω electrode at 12.7 kV has a prospective current of
        # 1270 A, far above the rating of a small single-wire transformer.
        # Electrode impedances do not scale with voltage, so no such test is
        # made: with no paralleling conductor, earth-return electrodes are not
        # judged, whether 10 Ω or the fixture's 1 mΩ stand-in.
        swer = from_dss(joinpath(@__DIR__, "data", "SWER", "Master.dss"))
        @test !("W.PROV.EARTH_NEAR_SOLID" in _em_codes(swer))
        pts = provenance_analysis(swer, Finding[])["earth_points"]["points"]
        @test all(p -> p["regime"] == "earth_return" && p["conductor_ratio"] === nothing,
                  [p for p in pts if startswith(p["bus"], "swer_")])
        # 5 mΩ beside 90 m of neutral (38 mΩ) is 13 % of the path, above the
        # default 5 %: not reported,
        # although its prospective current is 172 times the 200 kVA rating.
        net = _em_case("au_men_four_wire")
        net["shunt"]["men_tx"]["G_1_1"] = 200.0
        @test !("W.PROV.EARTH_NEAR_SOLID" in _em_codes(net))
        p = only(p for p in provenance_analysis(net, Finding[])["earth_points"]["points"] if p["bus"] == "lv0")
        @test p["prospective_current_ratio"] ≈ (415 / sqrt(3) / 0.005) / i_rated rtol=RTOL_IDENTITY
    end

    @testset "I.PROV.EARTH_RETURN_DOMINANT" begin
        net = _em_case("au_men_four_wire")
        net["shunt"]["men_tx"]["G_1_1"] = 1000.0; net["shunt"]["men_2"]["G_1_1"] = 1000.0
        f = _em_one(net, "I.PROV.EARTH_RETURN_DOMINANT")
        # Load at lv2 returns almost wholly through the two 1 mΩ electrodes;
        # load at lv1 splits between 90 m of neutral and 110 m plus electrodes.
        @test f.severity == BMOPFTools.INFO
        @test 1 / 3 < only(f.detail["sections"])["earth_return_share"] < 1
        # Perfect earths at every bus are a modeling choice with no electrode
        # value to check (I.PROV.KRON_REDUCIBLE covers it).
        net = _em_case("eu_tn_four_wire")
        for b in ("lv1", "lv2"); net["bus"][b]["perfectly_grounded_terminals"] = ["n"]; end
        @test !("I.PROV.EARTH_RETURN_DOMINANT" in _em_codes(net))
    end

    @testset "conductances entered as ohms" begin
        # Every electrode inverted: 10 Ω and 30 Ω become 0.1 Ω and 1/30 Ω. With
        # all load at lv1 the share is |z1 / (z1 + z_down + 0.1)| ≈ 0.25 by the
        # current divider of earth_point_tests.jl: large, but under the
        # default one third. The ratio tests do not report it at their
        # defaults; a lower share threshold or a design-practice band does.
        net = _em_case("au_men_four_wire")
        delete!(net["load"], "h3")
        net["shunt"]["men_tx"]["G_1_1"] = 10.0
        net["shunt"]["men_1"]["G_1_1"] = 30.0; net["shunt"]["men_2"]["G_1_1"] = 30.0
        zc = 90 * (0.0003 + 0.0003im); zs = 110 * (0.0003 + 0.0003im)
        y_down = 30.0 + inv(zs + 1 / 30)
        share = provenance_analysis(net, Finding[])["earth_points"]["sections"][1]["earth_return_share"]
        @test 0.2 < abs(zc / (zc + inv(y_down) + 0.1)) < share < 1 / 3
        @test isempty(_em_codes(net))
        cfg = load_config(); cfg["provenance"]["earthing"]["dominant_return_share"] = 0.2
        @test _em_codes(net; config=cfg) == ["I.PROV.EARTH_RETURN_DOMINANT"]
    end

    @testset "W.PROV.EARTH_WEAK_REFERENCE: charging current" begin
        # Island susceptance to earth: 6 · 50 nS/m · 80 m = 24 µS, so the tie
        # carries less than the capacitance above 1/24 µS ≈ 41.7 kΩ.
        b_total = 6 * 5e-8 * 80
        for (r, fires) in ((0.98 / b_total, false), (1.02 / b_total, true))
            net = _em_case("it_delta_island_capacitive")
            net["shunt"] = Dict{String,Any}("monitor" => Dict{String,Any}("bus" => "it0",
                "terminal_map" => ["a"], "G_1_1" => 1 / r, "B_1_1" => 0.0))
            @test ("W.PROV.EARTH_WEAK_REFERENCE" in _em_codes(net)) == fires
        end
        net = _em_case("it_delta_island_capacitive")
        net["shunt"] = Dict{String,Any}("monitor" => Dict{String,Any}("bus" => "it0",
            "terminal_map" => ["a"], "G_1_1" => 1e-5, "B_1_1" => 0.0))
        w = only(_em_one(net, "W.PROV.EARTH_WEAK_REFERENCE").detail["islands"])
        @test w["basis"] == "charging_current"
        @test w["charging_ratio"] ≈ b_total * 1e5 rtol=RTOL_IDENTITY
        # A perfect earth elsewhere in the island is a firm reference.
        net["bus"]["it1"]["perfectly_grounded_terminals"] = ["b"]
        @test !("W.PROV.EARTH_WEAK_REFERENCE" in _em_codes(net))
    end

    @testset "W.PROV.EARTH_WEAK_REFERENCE: capacitors and sources" begin
        b_line = 6 * 5e-8 * 80
        monitor(r) = Dict{String,Any}("bus" => "it0", "terminal_map" => ["a"],
            "G_1_1" => 1 / r, "B_1_1" => 0.0)
        capacitor(b) = Dict{String,Any}("bus" => "it1", "terminal_map" => ["b"],
            "G_1_1" => 0.0, "B_1_1" => b)
        # A capacitor to earth is not a tie that holds the island: alone it
        # raises nothing.
        net = _em_case("it_delta_island_capacitive")
        net["shunt"] = Dict{String,Any}("cap" => capacitor(1e-3))
        @test !("W.PROV.EARTH_WEAK_REFERENCE" in _em_codes(net))
        # It adds to the capacitance the monitor is compared with: a monitor at
        # half the line's limit is firm alone, and weak beside a capacitor of
        # twice the line susceptance (ratio (1 + 2) / 2 = 1.5).
        net["shunt"] = Dict{String,Any}("monitor" => monitor(0.5 / b_line))
        @test !("W.PROV.EARTH_WEAK_REFERENCE" in _em_codes(net))
        net["shunt"]["cap"] = capacitor(2 * b_line)
        w = only(_em_one(net, "W.PROV.EARTH_WEAK_REFERENCE").detail["islands"])
        @test w["charging_ratio"] ≈ 1.5 rtol=RTOL_IDENTITY
        @test [p["bus"] for p in w["points"]] == ["it0"]

        # An ideal source fixes the voltages of its own island to earth: a
        # megohm tie beside 20 km of cable there is not a weak reference.
        net = _em_case("au_men_four_wire")
        net["bus"]["mv2"] = Dict{String,Any}("terminal_names" => ["a", "b", "c"])
        cable = Dict{String,Any}()
        for i in 1:3, j in 1:3
            cable["R_series_$(i)_$(j)"] = i == j ? 3e-4 : 0.0
            cable["X_series_$(i)_$(j)"] = i == j ? 1e-4 : 0.0
            cable["B_from_$(i)_$(j)"] = i == j ? 5e-8 : 0.0
            cable["B_to_$(i)_$(j)"] = i == j ? 5e-8 : 0.0
        end
        net["linecode"]["cable"] = cable
        net["line"]["mvl"] = Dict{String,Any}("bus_from" => "mv", "bus_to" => "mv2",
            "terminal_map_from" => ["a", "b", "c"], "terminal_map_to" => ["a", "b", "c"],
            "linecode" => "cable", "length" => 20000.0)
        net["shunt"]["sensor"] = Dict{String,Any}("bus" => "mv2", "terminal_map" => ["a"],
            "G_1_1" => 1e-6, "B_1_1" => 0.0)
        p = only(p for p in provenance_analysis(net, Finding[])["earth_points"]["points"] if p["bus"] == "mv2")
        @test p["charging_ratio"] ≈ 6 * 5e-8 * 20000 * 1e6 rtol=RTOL_IDENTITY   # far above 1
        @test isempty(_em_codes(net))
        # Nor does a reactor there resonate with the cable: X·B = 1.
        net["shunt"]["sensor"]["G_1_1"] = 0.0
        net["shunt"]["sensor"]["B_1_1"] = -6 * 5e-8 * 20000
        @test isempty(_em_codes(net))
    end

    @testset "W.PROV.EARTH_WEAK_REFERENCE: rated current" begin
        # 100 V service on a 20 kVA center-tapped unit (100 A per leg) with no
        # line capacitance: 10 MΩ carries 1e-7 of rated current.
        net = _em_case("jp_three_wire_v_connection")
        net["shunt"]["gnd_home"]["G_1_1"] = 1e-7
        w = only(_em_one(net, "W.PROV.EARTH_WEAK_REFERENCE").detail["islands"])
        @test w["basis"] == "rated_current"
        @test w["rating_fraction"] ≈ (100 / 1e7) / (20e3 / 200) rtol=RTOL_IDENTITY
        net["shunt"]["gnd_home"]["G_1_1"] = 1e-3   # 1 kΩ: 1e-3 of rated current
        @test !("W.PROV.EARTH_WEAK_REFERENCE" in _em_codes(net))
    end

    @testset "I.PROV.EARTH_NEUTRAL_CAPACITIVE" begin
        net = _em_case("au_men_four_wire")
        delete!(net["shunt"], "men_tx")
        net["transformer"]["delta_wye"]["sub"]["r_neutral_to"] = 3.0
        net["transformer"]["delta_wye"]["sub"]["x_neutral_to"] = -4.0
        p = only(_em_one(net, "I.PROV.EARTH_NEUTRAL_CAPACITIVE").detail["points"])
        @test (p["bus"], p["x_ohm"]) == ("lv0", -4.0)
        net["transformer"]["delta_wye"]["sub"]["x_neutral_to"] = 4.0
        @test !("I.PROV.EARTH_NEUTRAL_CAPACITIVE" in _em_codes(net))
        # A one-terminal capacitor on a phase is a capacitor, not an earth fault.
        net = _em_case("au_men_four_wire")
        net["shunt"]["cap"] = Dict{String,Any}("bus" => "lv1", "terminal_map" => ["a"],
            "G_1_1" => 0.0, "B_1_1" => 1e-3)
        @test !("I.PROV.EARTH_NEUTRAL_CAPACITIVE" in _em_codes(net))
        # The same on the neutral is reported.
        net["shunt"]["cap"]["terminal_map"] = ["n"]; net["shunt"]["cap"]["bus"] = "lv2"
        delete!(net["shunt"], "men_2")
        @test "I.PROV.EARTH_NEUTRAL_CAPACITIVE" in _em_codes(net)
    end

    @testset "I.PROV.EARTH_NEAR_RESONANT" begin
        # 200 m of four-wire line with 50 nS/m to earth per phase at each end:
        # 3 phases · 2 ends · 50e-9 · 200 = 60 µS, resonant with 1/60 µS.
        b_total = 6 * 5e-8 * 200
        function coil(x)
            net = _em_case("au_men_four_wire")
            empty!(net["shunt"])
            for k in 1:3, side in ("from", "to")
                net["linecode"]["abc4"]["B_$(side)_$(k)_$(k)"] = 5e-8
            end
            net["transformer"]["delta_wye"]["sub"]["r_neutral_to"] = 10.0
            net["transformer"]["delta_wye"]["sub"]["x_neutral_to"] = x
            net
        end
        p = only(_em_one(coil(1 / b_total), "I.PROV.EARTH_NEAR_RESONANT").detail["points"])
        @test p["tuning"] ≈ 1.0 rtol=RTOL_IDENTITY
        @test "I.PROV.EARTH_NEAR_RESONANT" in _em_codes(coil(1.98 / b_total))
        @test !("I.PROV.EARTH_NEAR_RESONANT" in _em_codes(coil(2.02 / b_total)))
        @test !("I.PROV.EARTH_NEAR_RESONANT" in _em_codes(coil(0.49 / b_total)))
        # Beside a solidly earthed neutral in the same island the coil sets
        # no voltage to earth, so its tuning is not reported.
        net = coil(1 / b_total); net["bus"]["lv2"]["perfectly_grounded_terminals"] = ["n"]
        @test !("I.PROV.EARTH_NEAR_RESONANT" in _em_codes(net))
        # A resistor of the same size is not a tuned coil.
        net = coil(0.0); net["transformer"]["delta_wye"]["sub"]["r_neutral_to"] = 1 / b_total
        @test !("I.PROV.EARTH_NEAR_RESONANT" in _em_codes(net))
    end

    @testset "I.PROV.EARTH_VALUE_NO_EFFECT" begin
        f = _em_one(_em_case("jp_three_wire_v_connection"), "I.PROV.EARTH_VALUE_NO_EFFECT")
        @test sort([p["bus"] for p in f.detail["points"]]) == ["home", "shop"]
        # One finite earth where the fixture had a perfect one.
        net = _em_case("eu_tn_four_wire")
        delete!(net["bus"]["lv0"], "perfectly_grounded_terminals")
        net["shunt"] = Dict{String,Any}("e" => Dict{String,Any}("bus" => "lv0",
            "terminal_map" => ["n"], "G_1_1" => 0.1, "B_1_1" => 0.0))
        @test "I.PROV.EARTH_VALUE_NO_EFFECT" in _em_codes(net)
        # A second earth path makes the value matter.
        net["shunt"]["e2"] = Dict{String,Any}("bus" => "lv2", "terminal_map" => ["n"],
            "G_1_1" => 0.05, "B_1_1" => 0.0)
        @test !("I.PROV.EARTH_VALUE_NO_EFFECT" in _em_codes(net))
        # So does line capacitance: it is a second path to the reference.
        net = _em_case("eu_tn_four_wire")
        delete!(net["bus"]["lv0"], "perfectly_grounded_terminals")
        net["shunt"] = Dict{String,Any}("e" => Dict{String,Any}("bus" => "lv0",
            "terminal_map" => ["n"], "G_1_1" => 0.1, "B_1_1" => 0.0))
        lc = net["linecode"][first(values(net["line"]))["linecode"]]
        lc["B_from_1_1"] = 5e-8; lc["B_to_1_1"] = 5e-8
        @test !("I.PROV.EARTH_VALUE_NO_EFFECT" in _em_codes(net))
    end

    @testset "I.PROV.EARTH_UNIFORM_VALUES" begin
        function customers(values)
            net = _em_case("au_men_four_wire")
            for (k, r) in enumerate(values)
                b = "c$k"
                net["bus"][b] = deepcopy(net["bus"]["lv2"])
                net["line"]["s$k"] = merge(deepcopy(net["line"]["f2"]),
                    Dict{String,Any}("bus_from" => "lv2", "bus_to" => b, "length" => 20.0))
                net["load"]["l$k"] = merge(deepcopy(net["load"]["h3"]), Dict{String,Any}("bus" => b))
                net["shunt"]["e$k"] = Dict{String,Any}("bus" => b, "terminal_map" => ["n"],
                    "G_1_1" => 1 / r, "B_1_1" => 0.0)
            end
            delete!(net["shunt"], "men_1"); delete!(net["shunt"], "men_2")
            net
        end
        f = _em_one(customers(fill(30.0, 5)), "I.PROV.EARTH_UNIFORM_VALUES")
        @test f.detail["roles"]["customer"]["n"] == 5
        @test !("I.PROV.EARTH_UNIFORM_VALUES" in _em_codes(customers(fill(30.0, 4))))
        @test !("I.PROV.EARTH_UNIFORM_VALUES" in _em_codes(customers([30.0, 30.0, 30.0, 30.0, 18.0])))
    end

    @testset "the same case at 120 V and 230 V" begin
        # Ratios to the conductor do not depend on the voltage level.
        for (r_tx, r_cust, expected) in ((10.0, 25.0, String[]),
                (1e-4, 1e-4, ["I.PROV.EARTH_RETURN_DOMINANT", "W.PROV.EARTH_NEAR_SOLID"]))
            lo = _em_two_wire(120.0; r_tx, r_cust); hi = _em_two_wire(230.0; r_tx, r_cust)
            @test _em_codes(lo) == _em_codes(hi) == expected
            plo = provenance_analysis(lo, Finding[])["earth_points"]["points"]
            phi = provenance_analysis(hi, Finding[])["earth_points"]["points"]
            for (a, b) in zip(plo, phi)
                a["kind"] == "finite" || continue
                @test a["conductor_ratio"] == b["conductor_ratio"]
                @test a["nominal_v"] ≈ 120.0 rtol=RTOL_IDENTITY
                @test b["nominal_v"] ≈ 230.0 rtol=RTOL_IDENTITY
            end
        end
        # 60 m of 0.4 + 0.3j mΩ/m: |z| = 0.03 Ω, so 1e-4 Ω is 1/300 of the path.
        p = only(p for p in provenance_analysis(_em_two_wire(120.0; r_tx=1e-4, r_cust=1e-4),
            Finding[])["earth_points"]["points"] if p["bus"] == "home")
        @test p["conductor_ratio"] ≈ 1e-4 / (60 * 0.0005) rtol=RTOL_IDENTITY
    end

    @testset "not assessed without terminal roles" begin
        net = _em_case("au_men_four_wire")
        net["shunt"]["men_tx"]["G_1_1"] = 1000.0; net["shunt"]["men_2"]["G_1_1"] = 1000.0
        net["terminal_conventions"]["phase"] = Any[1, 2, 3]
        @test isempty(_em_codes(net))
    end

    @testset "thresholds are validated configuration" begin
        path = tempname() * ".toml"
        write(path, "[provenance.earthing]\nnear_solid_conductor_ratio = \"small\"\n")
        @test_throws ArgumentError load_config(path)
        write(path, "[provenance.earthing]\nunknown_key = 1\n")
        @test_throws ArgumentError load_config(path)
    end
end
