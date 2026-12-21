# Earthing table: which transformer windings feed a galvanic zone (#828), the
# earth-return (SWER) row, neutral counts per voltage level, and the voltage
# source's ground reference when a source terminal has no declared role (#829).
# Every network is built inline, so each expected count is read off the data
# written here.
using Test, BMOPFTools, JSON3
isdefined(@__MODULE__, :RTOL_IDENTITY) || include("tolerances.jl")

_ez_parse(net) = BMOPFTools.parse_bmopf(JSON3.write(net); from_string=true)
_ez_rows(net) = BMOPFTools.provenance_analysis(net, BMOPFTools.Finding[])["earthing_zones"]
_ez_row(net, bus) = only(z for z in _ez_rows(net) if bus in z["buses"])

_ez_xfmr(f, t, tmf, tmt, vf, vt) = Dict{String,Any}("bus_from" => f, "bus_to" => t,
    "terminal_map_from" => tmf, "terminal_map_to" => tmt,
    "v_nom_from" => vf, "v_nom_to" => vt, "s_rating" => 25e3,
    "r_series_from" => 20.0, "r_series_to" => 0.01,
    "x_series_from" => 40.0, "x_series_to" => 0.01)
_ez_shunt(bus, ohm) = Dict{String,Any}("bus" => bus, "terminal_map" => ["4"],
    "G_1_1" => 1 / ohm, "B_1_1" => 0.0)

# Source zone → line-to-line isolating transformer → single-wire earth-return
# line w0–w1 → distribution transformer → branchless customer bus c.
# Electrodes on the earth-return terminal: 2 Ω at w0 (isolator), 10 Ω at w1.
function _swer_chain()
    Dict{String,Any}(
        "name" => "SWER chain",
        "terminal_conventions" => Dict{String,Any}("phase" => ["1", "2", "3"], "neutral" => ["4"]),
        "bus" => Dict{String,Any}(
            "s"  => Dict{String,Any}("terminal_names" => ["1", "2", "3"]),
            "w0" => Dict{String,Any}("terminal_names" => ["1", "4"]),
            "w1" => Dict{String,Any}("terminal_names" => ["1", "4"]),
            "c"  => Dict{String,Any}("terminal_names" => ["1", "4"],
                                     "perfectly_grounded_terminals" => ["4"])),
        "voltage_source" => Dict{String,Any}("grid" => Dict{String,Any}(
            "bus" => "s", "terminal_map" => ["1", "2", "3"],
            "v_magnitude" => fill(6351.0, 3), "v_angle" => [0.0, -2pi / 3, 2pi / 3])),
        "linecode" => Dict{String,Any}("swer" => Dict{String,Any}(
            "R_series_1_1" => 1e-3, "X_series_1_1" => 1e-3)),
        "line" => Dict{String,Any}("l" => Dict{String,Any}("bus_from" => "w0", "bus_to" => "w1",
            "terminal_map_from" => ["1"], "terminal_map_to" => ["1"],
            "linecode" => "swer", "length" => 1000.0)),
        "transformer" => Dict{String,Any}("single_phase" => Dict{String,Any}(
            "iso" => _ez_xfmr("s", "w0", ["1", "2"], ["1", "4"], 11000.0, 19050.0),
            "dt"  => _ez_xfmr("w1", "c", ["1", "4"], ["1", "4"], 19050.0, 230.0))),
        "shunt" => Dict{String,Any}("e_iso" => _ez_shunt("w0", 2.0), "e_dt" => _ez_shunt("w1", 10.0)),
        "load" => Dict{String,Any}("house" => Dict{String,Any}("bus" => "c",
            "terminal_map" => ["1", "4"], "configuration" => "WYE",
            "p_nom" => [2000.0], "q_nom" => [0.0])))
end

# Four-wire MV feeder m0–m1 supplied by a phase-only source, neutral solidly
# grounded at m0, 25 Ω electrode at m1, where a single-phase distribution
# transformer takes load to customer bus c.
function _mv_feeder()
    Dict{String,Any}(
        "name" => "MV feeder",
        "terminal_conventions" => Dict{String,Any}("phase" => ["1", "2", "3"], "neutral" => ["4"]),
        "bus" => Dict{String,Any}(
            "m0" => Dict{String,Any}("terminal_names" => ["1", "2", "3", "4"],
                                     "perfectly_grounded_terminals" => ["4"]),
            "m1" => Dict{String,Any}("terminal_names" => ["1", "2", "3", "4"]),
            "c"  => Dict{String,Any}("terminal_names" => ["1", "4"],
                                     "perfectly_grounded_terminals" => ["4"])),
        "voltage_source" => Dict{String,Any}("grid" => Dict{String,Any}(
            "bus" => "m0", "terminal_map" => ["1", "2", "3"],
            "v_magnitude" => fill(7200.0, 3), "v_angle" => [0.0, -2pi / 3, 2pi / 3])),
        "linecode" => Dict{String,Any}("mv" => Dict{String,Any}(
            "R_series_1_1" => 2e-4, "R_series_2_2" => 2e-4, "R_series_3_3" => 2e-4,
            "R_series_4_4" => 4e-4, "X_series_1_1" => 4e-4, "X_series_2_2" => 4e-4,
            "X_series_3_3" => 4e-4, "X_series_4_4" => 4e-4)),
        "line" => Dict{String,Any}("l" => Dict{String,Any}("bus_from" => "m0", "bus_to" => "m1",
            "terminal_map_from" => ["1", "2", "3", "4"], "terminal_map_to" => ["1", "2", "3", "4"],
            "linecode" => "mv", "length" => 500.0)),
        "transformer" => Dict{String,Any}("single_phase" => Dict{String,Any}(
            "dt" => _ez_xfmr("m1", "c", ["1", "4"], ["1", "4"], 7200.0, 240.0))),
        "shunt" => Dict{String,Any}("e_m1" => _ez_shunt("m1", 25.0)),
        "load" => Dict{String,Any}("house" => Dict{String,Any}("bus" => "c",
            "terminal_map" => ["1", "4"], "configuration" => "WYE",
            "p_nom" => [2000.0], "q_nom" => [0.0])))
end

@testset "Earthing table: supply-side windings and earth return" begin
    @testset "SWER zone counts its load-side transformer earths (#828b)" begin
        net = _ez_parse(_swer_chain())
        z = _ez_row(net, "w0")
        @test Set(z["buses"]) == Set(["w0", "w1"])
        # The isolator's earth-return terminal is the zone's only star point.
        @test [(s["bus"], s["terminal"]) for s in z["star_points"]] == [("w0", "4")]
        @test z["star_earthing"] == "impedance"
        @test z["star_R_ohm"] ≈ 2.0 rtol = RTOL_IDENTITY
        # The distribution transformer's HV winding is load-side, so its
        # 10 Ω earth is a downstream earth.
        @test z["n_downstream_earths"] == 1
        @test [w["bus"] for w in z["load_side_windings"]] == ["w1"]
        @test z["earth_return"] === true
        @test z["n_return_electrodes"] == 2
        @test startswith(z["tag"], "earth return (SWER) through 2 electrode(s)")
        # Boundary: a perfectly grounded isolator earth is still one of the
        # return electrodes.
        solid = deepcopy(net)
        delete!(solid["shunt"], "e_iso")
        solid["bus"]["w0"]["perfectly_grounded_terminals"] = ["4"]
        zs = _ez_row(solid, "w0")
        @test zs["star_earthing"] == "perfect"
        @test zs["n_return_electrodes"] == 2
        # A perfectly grounded load-side earth counts the same way.
        solid2 = deepcopy(net)
        delete!(solid2["shunt"], "e_dt")
        solid2["bus"]["w1"]["perfectly_grounded_terminals"] = ["4"]
        @test _ez_row(solid2, "w0")["n_return_electrodes"] == 2
        # The customer zone is fed by that same unit's LV winding.
        zc = _ez_row(net, "c")
        @test [s["bus"] for s in zc["star_points"]] == ["c"]
        @test zc["earth_return"] === false
        @test zc["n_return_electrodes"] === nothing
    end

    @testset "Load-side winding earth on a four-wire feeder" begin
        net = _ez_parse(_mv_feeder())
        z = _ez_row(net, "m0")
        # Star point: the phase-only source; m1's transformer is load-side.
        @test only(z["star_points"])["basis"] == "voltage_source_pins_phase_to_reference"
        @test z["star_earthing"] == "perfect"
        # m1's 25 Ω electrode is downstream; m0 is the source bus.
        @test z["n_downstream_earths"] == 1
        @test [e["bus"] for e in z["neutral_earths"]] == ["m0", "m1"]
        @test z["earth_return"] === false
        @test startswith(z["tag"], "multi-earthed neutral")

        # Boundary: a second source behind the transformer puts both sides at
        # distance 0, so the direction is unresolved and m1's winding is kept
        # as a possible infeed (no downstream earth).
        tied = deepcopy(net)
        tied["voltage_source"]["lv"] = Dict{String,Any}("bus" => "c",
            "terminal_map" => ["1"], "v_magnitude" => [240.0], "v_angle" => [0.0])
        zt = _ez_row(tied, "m0")
        @test isempty(zt["load_side_windings"])
        @test "m1" in [s["bus"] for s in zt["star_points"] if s["terminal"] !== nothing]
        @test zt["n_downstream_earths"] == 0
    end

    @testset "Neutral terminals vs neutral conductors per level (#828a)" begin
        net = _ez_parse(_swer_chain())
        wl = BMOPFTools.provenance_analysis(net, BMOPFTools.Finding[])["wires_by_level"]
        lv = only(v for v in values(wl) if v["n_buses"] == 1 && v["nominal_v"] < 1000)
        # c has terminal "4" (a declared neutral) but no branch carries it.
        @test lv["n_with_neutral_terminal"] == 1
        @test lv["n_with_neutral"] == 0
        @test _ez_row(net, "c")["n_buses_with_neutral_terminal"] == 1
        report = analyze(net)
        md = joinpath(mktempdir(), "report.md")
        render(report, md)
        text = read(md, String)
        @test occursin("| Buses with a neutral terminal | Buses on a neutral conductor |", text)
        @test occursin("earth return (SWER) through 2 electrode(s)", text)
        js = joinpath(mktempdir(), "report.json")
        render(report, js)
        prov = JSON3.read(read(js, String), Dict{String,Any})["results"]["provenance"]
        swer = only(z for z in prov["earthing_zones"] if "w0" in z["buses"])
        @test swer["n_return_electrodes"] == 2
        @test swer["load_side_windings"][1]["bus"] == "w1"
        @test all(haskey(v, "n_with_neutral_terminal") for v in values(prov["wires_by_level"]))
    end

    @testset "Source with an undeclared terminal stays ground-referenced (#829)" begin
        raw = _mv_feeder()
        raw["terminal_conventions"]["phase"] = ["1", "2"] # "3" has no role
        net = _ez_parse(raw)
        z = _ez_row(net, "m0")
        @test z["star_earthing"] == "perfect"
        star = only(s for s in z["star_points"] if s["terminal"] === nothing)
        @test star["basis"] == "voltage_source_pins_phase_to_reference"
        @test star["unclassified_terminals"] == ["3"]
        @test "W.CONV.TERMINAL_UNCLASSIFIED" in [f.code for f in analyze(net).findings]
        # A source that maps a declared neutral is still judged by that
        # terminal, not by the ground-reference rule.
        withn = deepcopy(net)
        withn["voltage_source"]["grid"]["terminal_map"] = ["1", "2", "3", "4"]
        withn["voltage_source"]["grid"]["v_magnitude"] = [7200.0, 7200.0, 7200.0, 0.0]
        withn["voltage_source"]["grid"]["v_angle"] = [0.0, -2pi / 3, 2pi / 3, 0.0]
        zn = _ez_row(withn, "m0")
        @test all(s -> s["terminal"] == "4", zn["star_points"])
    end
end
