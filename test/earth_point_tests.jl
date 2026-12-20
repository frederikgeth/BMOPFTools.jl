# Earth-point descriptors (`provenance["earth_points"]`). Expected values are
# closed forms worked from the fixture data: Ohm's law for the nominal tie
# current, the transformer nameplate for its rated current, impedance times
# length for a conductor path, and series/parallel current division for the
# earth-return share. None is taken from the code under test.
using Test, BMOPFTools, JSON3

_ep_case(name) = parse_bmopf(joinpath(@__DIR__, "data", "profiler_systems", name * ".json"))
_ep(net) = provenance_analysis(net, Finding[])["earth_points"]
_ep_point(ep, bus, t="n") = only(p for p in ep["points"] if p["bus"] == bus && p["terminal"] == t)
_ep_section(ep, bus) = only(s for s in ep["sections"] if bus in s["buses"])

# The share comes from a sparse solve of a ladder whose conductor admittances
# exceed its electrode admittances by about 1e6, so rounding is amplified by
# that ratio: 1e6 · eps ≈ 2e-10. The bound leaves a margin of 50.
const EARTH_SHARE_RTOL = 1e-8

@testset "Earth points" begin
    # Australian MEN fixture: 415 V wye secondary, 200 kVA, electrodes of 10 Ω
    # (G = 0.1 S) at the transformer and 1/0.033333 Ω at two customers, joined
    # by 90 m and 110 m of a neutral with self-impedance 0.3 + 0.3j mΩ/m.
    u0 = 415 / sqrt(3)
    r_tx = 1 / 0.1; r_cust = 1 / 0.033333
    z_m = 0.0003 + 0.0003im
    z1 = 90 * z_m; z2 = 110 * z_m

    @testset "nominal tie current and rating ratio" begin
        ep = _ep(_ep_case("au_men_four_wire"))
        @test ep["status"] == "assessed"
        tx = _ep_point(ep, "lv0"); c1 = _ep_point(ep, "lv1"); c2 = _ep_point(ep, "lv2")
        @test (tx["kind"], tx["role"], tx["regime"], tx["terminal_role"]) ==
              ("finite", "transformer", "multi", "neutral")
        @test c1["role"] == "customer" && c2["role"] == "customer"
        @test tx["nominal_v"] ≈ u0 rtol=RTOL_IDENTITY
        @test tx["impedance_ohm"] ≈ r_tx rtol=RTOL_IDENTITY
        @test tx["nominal_tie_current_a"] ≈ u0 / r_tx rtol=RTOL_IDENTITY
        # Rated current per phase of the 200 kVA secondary: S / (3 · U0).
        i_rated = 200e3 / (3 * u0)
        @test tx["reference_rating_va"] == 200e3 && tx["reference_transformer"] == "sub"
        @test tx["nominal_tie_current_ratio"] ≈ (u0 / r_tx) / i_rated rtol=RTOL_IDENTITY
        @test c1["nominal_tie_current_ratio"] ≈ (u0 / r_cust) / i_rated rtol=RTOL_IDENTITY
        # No line in the fixture carries shunt capacitance.
        @test tx["charging_ratio"] == 0.0 && tx["charging_current_a"] == 0.0
        @test ep["by_role"]["customer"]["n"] == 2 && ep["by_role"]["customer"]["n_distinct"] == 1
        @test ep["by_role"]["transformer"]["n"] == 1
    end

    @testset "conductor path to the nearest other earth" begin
        ep = _ep(_ep_case("au_men_four_wire"))
        c1 = _ep_point(ep, "lv1"); c2 = _ep_point(ep, "lv2"); tx = _ep_point(ep, "lv0")
        @test tx["nearest_earth_path_ohm"] ≈ abs(z1) rtol=RTOL_IDENTITY
        @test c1["nearest_earth_path_ohm"] ≈ abs(z1) rtol=RTOL_IDENTITY   # 90 m < 110 m
        @test c2["nearest_earth_path_ohm"] ≈ abs(z2) rtol=RTOL_IDENTITY
        @test c2["conductor_ratio"] ≈ r_cust / abs(z2) rtol=RTOL_IDENTITY
        @test tx["conductor_ratio"] ≈ r_tx / abs(z1) rtol=RTOL_IDENTITY
    end

    @testset "earth-return share: current division" begin
        # All return current enters at lv1. The neutral back to the star point
        # (z1) is in parallel with the earth path: the customer electrode at
        # lv1 beside the stub (z2 + electrode at lv2), in series with the
        # transformer electrode.
        net = _ep_case("au_men_four_wire")
        delete!(net["load"], "h3")
        ep = _ep(net)
        y_down = inv(r_cust) + inv(z2 + r_cust)
        i_earth = z1 / (z1 + inv(y_down) + r_tx)
        # It enters earth through the two customer electrodes in proportion to
        # their branch admittances and returns through the transformer's.
        i_1 = i_earth * inv(r_cust) / y_down
        i_2 = i_earth * inv(z2 + r_cust) / y_down
        sec = _ep_section(ep, "lv1")
        @test sec["earth_return_status"] == "assessed"
        @test _ep_point(ep, "lv0")["unit_return_current_share"] ≈ abs(i_earth) rtol=EARTH_SHARE_RTOL
        @test _ep_point(ep, "lv1")["unit_return_current_share"] ≈ abs(i_1) rtol=EARTH_SHARE_RTOL
        @test _ep_point(ep, "lv2")["unit_return_current_share"] ≈ abs(i_2) rtol=EARTH_SHARE_RTOL
        # The section share is half the sum of the tie-current magnitudes: what
        # enters earth equals what leaves it, and the two customer currents
        # differ slightly in phase.
        @test sec["earth_return_share"] ≈ (abs(i_earth) + abs(i_1) + abs(i_2)) / 2 rtol=EARTH_SHARE_RTOL

        # Two earths only, return current entering at the far end: the whole
        # neutral (z1 + z2) in parallel with the two electrodes in series.
        net = _ep_case("au_men_four_wire")
        delete!(net["load"], "h1"); delete!(net["load"], "h2"); delete!(net["shunt"], "men_1")
        ep = _ep(net)
        expected = abs((z1 + z2) / (z1 + z2 + r_tx + r_cust))
        @test _ep_section(ep, "lv2")["earth_return_share"] ≈ expected rtol=EARTH_SHARE_RTOL
        @test _ep_point(ep, "lv2")["unit_return_current_share"] ≈ expected rtol=EARTH_SHARE_RTOL
        # A share is a fraction of the return current.
        full = _ep_section(_ep(_ep_case("au_men_four_wire")), "lv1")["earth_return_share"]
        @test 0 < full < 1
    end

    @testset "near-solid electrodes take most of the return" begin
        # 1 mΩ electrodes at both ends of 200 m of neutral: the earth path is
        # 2 mΩ against |z1 + z2|, so nearly all of the current leaves.
        net = _ep_case("au_men_four_wire")
        delete!(net["load"], "h1"); delete!(net["load"], "h2"); delete!(net["shunt"], "men_1")
        net["shunt"]["men_tx"]["G_1_1"] = 1000.0; net["shunt"]["men_2"]["G_1_1"] = 1000.0
        ep = _ep(net)
        @test _ep_section(ep, "lv2")["earth_return_share"] ≈
              abs((z1 + z2) / (z1 + z2 + 0.002)) rtol=EARTH_SHARE_RTOL
        @test _ep_point(ep, "lv2")["conductor_ratio"] ≈ 0.001 / abs(z1 + z2) rtol=RTOL_IDENTITY
    end

    @testset "single earth: no path, no share" begin
        ep = _ep(_ep_case("eu_tn_four_wire"))
        p = _ep_point(ep, "lv0")
        @test (p["kind"], p["regime"], p["impedance_ohm"]) == ("perfect", "single", 0.0)
        @test p["nearest_earth_path_ohm"] === nothing && p["conductor_ratio"] === nothing
        @test p["nominal_tie_current_a"] === nothing
        sec = _ep_section(ep, "lv0")
        @test sec["earth_return_status"] == "single_earth" && sec["earth_return_share"] === nothing
    end

    @testset "roles on a multi-grounded split-phase system" begin
        ep = _ep(_ep_case("na_mgn_split_phase"))
        @test _ep_point(ep, "sub")["role"] == "source" && _ep_point(ep, "sub")["kind"] == "perfect"
        @test _ep_point(ep, "lat")["role"] == "transformer"
        @test _ep_point(ep, "p1")["role"] == "network"
        @test _ep_point(ep, "p2")["role"] == "customer"
        @test _ep_section(ep, "p1")["n_earth_points"] == 4 && _ep_section(ep, "p1")["n_perfect"] == 1
        # The service neutral is a separate section: 120 V and one earth.
        svc = _ep_point(ep, "svc")
        @test svc["regime"] == "single" && svc["nominal_v"] == 120.0
        @test svc["nominal_tie_current_a"] ≈ 120 / 25 rtol=RTOL_IDENTITY
        # 25 kVA center-tapped secondary, two 120 V legs: S / (2 · 120 V).
        @test svc["nominal_tie_current_ratio"] ≈ (120 / 25) / (25e3 / 240) rtol=RTOL_IDENTITY
        # The 7.2 kV section is fed by a source, which states no rating.
        @test _ep_point(ep, "lat")["nominal_tie_current_ratio"] === nothing
        @test _ep_point(ep, "lat")["nominal_tie_current_a"] ≈ 7200 / 25 rtol=RTOL_IDENTITY
    end

    @testset "the neutral of a source bus is an earth point" begin
        # The solver fixes the neutral of a voltage-source bus to the reference
        # (ext/BMOPFOpfExt/source.jl), also when the bus does not declare it
        # grounded and the source lists only its phase terminals.
        net = _ep_case("na_mgn_split_phase")
        @test net["voltage_source"]["grid"]["terminal_map"] == ["a", "b", "c"]
        delete!(net["bus"]["sub"], "perfectly_grounded_terminals")
        ep = _ep(net)
        sub = _ep_point(ep, "sub")
        @test (sub["kind"], sub["role"], sub["regime"]) == ("perfect", "source", "multi")
        @test only(sub["sources"])["kind"] == "voltage_source"
        @test _ep_section(ep, "p1")["n_earth_points"] == 4 && _ep_section(ep, "p1")["n_perfect"] == 1
        # From the source bus, the nearest other earth is `p1`: 400 m of the
        # primary neutral at 0.3 + 0.3j mΩ/m.
        @test sub["nearest_earth_path_ohm"] ≈ 400 * abs(0.0003 + 0.0003im) rtol=RTOL_IDENTITY
    end

    @testset "a unit between equal voltages carries no return current of its own" begin
        # A 1:1 single-phase unit with no load behind it draws nothing, so it
        # must not change where the return current enters the neutral.
        base = _ep_case("au_men_four_wire")
        share = _ep_section(_ep(base), "lv2")["earth_return_share"]
        net = deepcopy(base)
        net["bus"]["reg"] = Dict{String,Any}("terminal_names" => ["a", "n"])
        net["transformer"]["single_phase"] = Dict{String,Any}("iso" => Dict{String,Any}(
            "bus_from" => "lv2", "bus_to" => "reg", "terminal_map_from" => ["a", "n"],
            "terminal_map_to" => ["a", "n"], "v_nom_from" => 240.0, "v_nom_to" => 240.0,
            "s_rating" => 5e6, "r_series_from" => 0.01, "x_series_from" => 0.02,
            "r_series_to" => 0.01, "x_series_to" => 0.02))
        @test _ep_section(_ep(net), "lv2")["earth_return_share"] ≈ share rtol=EARTH_SHARE_RTOL
    end

    @testset "a shunt on a phase conductor is a point, not an electrode" begin
        net = _ep_case("au_men_four_wire")
        for (k, bus) in enumerate(("lv0", "lv1", "lv2"))
            net["shunt"]["cap$k"] = Dict{String,Any}("bus" => bus, "terminal_map" => ["a"],
                "G_1_1" => 0.0, "B_1_1" => 1e-3)
        end
        ep = _ep(net)
        @test _ep_point(ep, "lv1", "a")["terminal_role"] == "phase"
        @test _ep_point(ep, "lv1", "a")["impedance_ohm"] ≈ 1000.0 rtol=RTOL_IDENTITY
        # The spread per role counts the neutral electrodes only.
        @test ep["by_role"]["customer"]["n"] == 2 && ep["by_role"]["transformer"]["n"] == 1
    end

    @testset "earth return: earths joined by devices, not by a conductor" begin
        # Single-wire earth return: one phase conductor, and at each bus a
        # winding from it to a separately earthed terminal. The sections hold
        # one earth each; the island holds several.
        swer = from_dss(joinpath(@__DIR__, "data", "SWER", "Master.dss"))
        ep = _ep(swer)
        for bus in ("swer_0", "swer_1", "swer_2")
            p = _ep_point(ep, bus)
            @test p["regime"] == "earth_return" && p["n_section_earth_points"] == 1
            @test p["n_island_earth_points"] >= 3
            @test p["conductor_ratio"] === nothing
        end
        # A service neutral with its own island and one earth stays single.
        @test _ep_point(ep, "lv_1")["regime"] == "single"
        @test _ep_point(_ep(_ep_case("na_mgn_split_phase")), "svc")["regime"] == "single"
    end

    @testset "charging current of an unearthed island" begin
        # 80 m of cable with 50 nS/m per phase at each end: 6 · 50e-9 · 80 S.
        net = _ep_case("it_delta_island_capacitive")
        net["shunt"] = Dict{String,Any}("monitor" => Dict{String,Any}(
            "bus" => "it0", "terminal_map" => ["a"], "G_1_1" => 1 / 2000.0, "B_1_1" => 0.0))
        p = _ep_point(_ep(net), "it0", "a")
        b_total = 6 * 5e-8 * 80
        @test p["terminal_role"] == "phase" && p["role"] == "transformer"
        @test p["charging_ratio"] ≈ 2000 * b_total rtol=RTOL_IDENTITY
        @test p["charging_current_a"] ≈ (400 / sqrt(3)) * b_total rtol=RTOL_IDENTITY
    end

    @testset "parallel and reactive ties" begin
        net = _ep_case("au_men_four_wire")
        net["transformer"]["delta_wye"]["sub"]["r_neutral_to"] = 5.0
        p = _ep_point(_ep(net), "lv0")
        @test p["impedance_ohm"] ≈ 1 / (1 / 5 + 1 / 10) rtol=RTOL_IDENTITY
        @test sort([s["kind"] for s in p["sources"]]) == ["shunt", "transformer"]

        net = _ep_case("au_men_four_wire")
        delete!(net["shunt"], "men_tx")
        net["transformer"]["delta_wye"]["sub"]["r_neutral_to"] = 3.0
        net["transformer"]["delta_wye"]["sub"]["x_neutral_to"] = 4.0
        p = _ep_point(_ep(net), "lv0")
        @test p["r_ohm"] ≈ 3.0 rtol=RTOL_IDENTITY
        @test p["x_ohm"] ≈ 4.0 rtol=RTOL_IDENTITY
        @test p["impedance_ohm"] ≈ 5.0 rtol=RTOL_IDENTITY

        # An explicit zero is a solid ground: perfect, with no finite metrics.
        net["transformer"]["delta_wye"]["sub"]["r_neutral_to"] = 0.0
        net["transformer"]["delta_wye"]["sub"]["x_neutral_to"] = 0.0
        p = _ep_point(_ep(net), "lv0")
        @test p["kind"] == "perfect" && p["nominal_tie_current_a"] === nothing
    end

    @testset "boundaries" begin
        # A closed switch between two earths: zero path, so no ratio.
        net = _ep_case("au_men_four_wire")
        net["bus"]["lv3"] = deepcopy(net["bus"]["lv2"])
        net["switch"] = Dict{String,Any}("tie" => Dict{String,Any}(
            "bus_from" => "lv2", "bus_to" => "lv3",
            "terminal_map_from" => ["a", "b", "c", "n"], "terminal_map_to" => ["a", "b", "c", "n"]))
        net["shunt"]["men_3"] = Dict{String,Any}("bus" => "lv3", "terminal_map" => ["n"],
            "G_1_1" => 0.05, "B_1_1" => 0.0)
        ep = _ep(net)
        p = _ep_point(ep, "lv3")
        @test p["nearest_earth_path_ohm"] == 0.0 && p["conductor_ratio"] === nothing
        @test _ep_section(ep, "lv3")["earth_return_status"] == "assessed"

        # A line with no impedance source: the section is reported, unmeasured.
        net = _ep_case("au_men_four_wire")
        net["line"]["f2"]["linecode"] = "missing"
        ep = _ep(net)
        sec = _ep_section(ep, "lv2")
        @test !sec["impedance_complete"] && sec["earth_return_status"] == "impedance_unknown"
        @test sec["earth_return_share"] === nothing
        @test _ep_point(ep, "lv2")["conductor_ratio"] === nothing
        @test _ep_point(ep, "lv2")["nominal_tie_current_a"] ≈ u0 / r_cust rtol=RTOL_IDENTITY

        # A multi-terminal shunt is not a one-terminal earth tie.
        net = _ep_case("au_men_four_wire")
        net["shunt"]["bank"] = Dict{String,Any}("bus" => "lv1", "terminal_map" => ["a", "b"],
            "G_1_1" => 0.0, "B_1_1" => 1e-3, "B_2_2" => 1e-3, "B_1_2" => -1e-3, "B_2_1" => -1e-3)
        ep = _ep(net)
        @test ep["n_unassessed_terminals"] == 2
        @test isempty([p for p in ep["points"] if p["terminal"] in ("a", "b")])

        # Undeclared terminal roles: nothing is assessed.
        net = _ep_case("au_men_four_wire")
        net["terminal_conventions"]["phase"] = Any[1, 2, 3]
        ep = _ep(net)
        @test ep["status"] == "indeterminate" && isempty(ep["points"])

        # No earth tie at all.
        net = _ep_case("it_delta_island_unreferenced")
        ep = _ep(net)
        @test all(p -> p["kind"] == "perfect", ep["points"])
        @test isempty(ep["by_role"])
    end

    @testset "serialization" begin
        for name in ("au_men_four_wire", "na_mgn_split_phase", "eu_tn_four_wire",
                     "jp_three_wire_v_connection", "na_high_leg_open_delta")
            ep = analyze(_ep_case(name)).results[:provenance]["earth_points"]
            back = JSON3.read(JSON3.write(ep), Dict{String,Any})
            @test length(back["points"]) == length(ep["points"])
            @test Set(keys(back)) == Set(["status", "points", "sections", "by_role", "n_unassessed_terminals", "profile"])
        end
    end
end
