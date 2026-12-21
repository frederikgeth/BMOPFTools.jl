# W.PROV.NEUTRAL_EARTH_RETURN_ONLY (#830): a four-wire neutral that is earthed
# but has no zero-impedance tie to its supply reference, so its return current
# reaches the source only through earth electrodes. The witness is a minimized
# version of the unbonded multigrounded primary from the issue: a phase-only
# source, a three-wire Thevenin line, and a four-wire feeder whose neutral is
# earthed through electrodes only. It is built inline so the test owns every
# value; the expected counts are read off the data written here.
using Test, BMOPFTools, JSON3
isdefined(@__MODULE__, :RTOL_IDENTITY) || include("tolerances.jl")

const _NER_CODE = "W.PROV.NEUTRAL_EARTH_RETURN_ONLY"

_ner_shunt(bus, ohm) = Dict{String,Any}("bus" => bus, "terminal_map" => ["4"],
    "G_1_1" => 1 / ohm, "B_1_1" => 0.0)

# src ["1","2","3"] --3-wire-- f0 --4-wire-- f1 --4-wire-- f2.
# Electrodes: 1 Ω at f0 (substation), 25 Ω at f1 and f2. `bonded` adds the
# substation bond: f0's neutral perfectly grounded instead of the 1 Ω shunt.
function _ner_witness(; bonded=false)
    four = ["1", "2", "3", "4"]
    net = Dict{String,Any}(
        "name" => "unbonded four-wire neutral",
        "terminal_conventions" => Dict{String,Any}("phase" => ["1", "2", "3"], "neutral" => ["4"]),
        "bus" => Dict{String,Any}(
            "src" => Dict{String,Any}("terminal_names" => ["1", "2", "3"]),
            "f0" => Dict{String,Any}("terminal_names" => four),
            "f1" => Dict{String,Any}("terminal_names" => four),
            "f2" => Dict{String,Any}("terminal_names" => four)),
        "voltage_source" => Dict{String,Any}("grid" => Dict{String,Any}(
            "bus" => "src", "terminal_map" => ["1", "2", "3"],
            "v_magnitude" => fill(7200.0, 3), "v_angle" => [0.0, -2pi / 3, 2pi / 3])),
        "linecode" => Dict{String,Any}(
            "thev" => Dict{String,Any}("R_series_1_1" => 0.1, "R_series_2_2" => 0.1,
                "R_series_3_3" => 0.1, "X_series_1_1" => 1.0, "X_series_2_2" => 1.0,
                "X_series_3_3" => 1.0),
            "mv" => Dict{String,Any}(
                "R_series_1_1" => 2e-4, "R_series_2_2" => 2e-4, "R_series_3_3" => 2e-4,
                "R_series_4_4" => 4e-4, "X_series_1_1" => 4e-4, "X_series_2_2" => 4e-4,
                "X_series_3_3" => 4e-4, "X_series_4_4" => 4e-4)),
        "line" => Dict{String,Any}(
            "thev" => Dict{String,Any}("bus_from" => "src", "bus_to" => "f0",
                "terminal_map_from" => ["1", "2", "3"], "terminal_map_to" => ["1", "2", "3"],
                "linecode" => "thev", "length" => 1.0),
            "a" => Dict{String,Any}("bus_from" => "f0", "bus_to" => "f1",
                "terminal_map_from" => four, "terminal_map_to" => four,
                "linecode" => "mv", "length" => 500.0),
            "b" => Dict{String,Any}("bus_from" => "f1", "bus_to" => "f2",
                "terminal_map_from" => four, "terminal_map_to" => four,
                "linecode" => "mv", "length" => 500.0)),
        "shunt" => Dict{String,Any}("e1" => _ner_shunt("f1", 25.0), "e2" => _ner_shunt("f2", 25.0)),
        "load" => Dict{String,Any}("l" => Dict{String,Any}("bus" => "f2",
            "terminal_map" => ["1", "4"], "configuration" => "WYE",
            "p_nom" => [5000.0], "q_nom" => [0.0])))
    if bonded
        net["bus"]["f0"]["perfectly_grounded_terminals"] = ["4"]
    else
        net["shunt"]["sub"] = _ner_shunt("f0", 1.0)
    end
    BMOPFTools.parse_bmopf(JSON3.write(net); from_string=true)
end

_ner_findings(net) = [f for f in analyze(net).findings if f.code == _NER_CODE]

@testset "W.PROV.NEUTRAL_EARTH_RETURN_ONLY" begin
    @testset "Unbonded four-wire neutral is flagged" begin
        f = only(_ner_findings(_ner_witness()))
        @test f.severity == BMOPFTools.WARNING
        @test f.detail["buses"] == ["f0", "f1", "f2"]
        @test f.detail["zone_anchors"] == ["f0"]
        @test f.detail["untied_zone_anchors"] == ["f0"]
        @test f.detail["n_electrodes"] == 3
        @test f.detail["min_electrode_ohm"] ≈ 1.0 rtol = RTOL_IDENTITY
        @test f.detail["used"] === true
        @test f.detail["knowledge_ids"] == ["PSK-000002"]
        # The earthing table alone cannot tell: the source is still a
        # ground-referenced star point.
        z = only(z for z in BMOPFTools.provenance_analysis(_ner_witness(), BMOPFTools.Finding[])["earthing_zones"]
                 if "f0" in z["buses"])
        @test z["star_earthing"] == "perfect"
    end

    @testset "Bonded neutral is not flagged" begin
        @test isempty(_ner_findings(_ner_witness(bonded=true)))
        # An earth tie acts as a perfect ground when it is below
        # `near_solid_conductor_ratio` of the neutral path it serves. The
        # path from f0 to f2 is two 500 m spans of the "mv" linecode's
        # neutral self-impedance, 4e-4 + 4e-4im Ω/m, read off the fixture.
        path = 2 * 500.0 * abs(4e-4 + 4e-4im)
        ratio = load_config()["provenance"]["earthing"]["near_solid_conductor_ratio"]
        with_tie(ohm) = (n = _ner_witness(); n["shunt"]["sub"]["G_1_1"] = 1 / ohm; n)
        @test isempty(_ner_findings(with_tie(1e-7)))      # the OpenDSS solid-ground reactor
        @test isempty(_ner_findings(with_tie(0.5 * ratio * path)))
        @test length(_ner_findings(with_tie(2.0 * ratio * path))) == 1
        # The ratio is the configured one.
        cfg = load_config()
        cfg["provenance"]["earthing"]["near_solid_conductor_ratio"] = 4.0 * ratio
        @test !any(f -> f.code == _NER_CODE, analyze(with_tie(2.0 * ratio * path); config=cfg).findings)
        # A conductor with no usable impedance leaves the path unknown, so the
        # tie counts as an electrode.
        unknown = with_tie(1e-7)
        delete!(unknown["line"]["b"], "linecode")
        @test length(_ner_findings(unknown)) == 1
    end

    @testset "Other zero-impedance ties" begin
        # A source that maps the neutral ties it.
        net = _ner_witness()
        net["voltage_source"]["grid"]["bus"] = "f0"
        net["voltage_source"]["grid"]["terminal_map"] = ["1", "2", "3", "4"]
        net["voltage_source"]["grid"]["v_magnitude"] = [7200.0, 7200.0, 7200.0, 0.0]
        net["voltage_source"]["grid"]["v_angle"] = [0.0, -2pi / 3, 2pi / 3, 0.0]
        @test isempty(_ner_findings(net))

        # A voltage source pins the neutral of its own bus to zero volts, even
        # when its map holds only phases.
        at_bus = _ner_witness()
        delete!(at_bus["line"], "thev"); delete!(at_bus["bus"], "src")
        at_bus["voltage_source"]["grid"]["bus"] = "f0"
        @test isempty(_ner_findings(at_bus))

        # A supplying wye winding's neutral ties it, even impedance-earthed
        # (the TT case): the neutral returns to the winding star point.
        tt = _ner_witness()
        delete!(tt["line"], "thev")
        tt["bus"]["src"]["terminal_names"] = ["1", "2", "3"]
        tt["transformer"] = Dict{String,Any}("delta_wye" => Dict{String,Any}("sub" => Dict{String,Any}(
            "bus_from" => "src", "bus_to" => "f0",
            "terminal_map_from" => ["1", "2", "3"], "terminal_map_to" => ["1", "2", "3", "4"],
            "v_nom_from" => 12470.0, "v_nom_to" => 7200.0, "s_rating" => 1e6,
            "r_series_from" => 1.0, "r_series_to" => 0.1,
            "x_series_from" => 5.0, "x_series_to" => 0.5)))
        @test isempty(_ner_findings(tt))
    end

    @testset "Boundaries" begin
        # A load-side winding's neutral does not tie the section: a single-phase
        # distribution transformer at f2 leaves the warning in place.
        net = _ner_witness()
        net["bus"]["c"] = Dict{String,Any}("terminal_names" => ["1", "4"],
                                           "perfectly_grounded_terminals" => ["4"])
        net["transformer"] = Dict{String,Any}("single_phase" => Dict{String,Any}("dt" => Dict{String,Any}(
            "bus_from" => "f2", "bus_to" => "c",
            "terminal_map_from" => ["1", "4"], "terminal_map_to" => ["1", "4"],
            "v_nom_from" => 7200.0, "v_nom_to" => 240.0, "s_rating" => 25e3,
            "r_series_from" => 20.0, "r_series_to" => 0.01,
            "x_series_from" => 40.0, "x_series_to" => 0.01)))
        @test only(_ner_findings(net)).detail["buses"] == ["f0", "f1", "f2"]

        # A multi-terminal shunt on the neutral (a grounding bank) is not
        # assessed by the scalar earthing observation and may carry the
        # return conductively, so the section is not judged.
        bank = _ner_witness()
        bank["shunt"]["zz"] = Dict{String,Any}("bus" => "f0", "terminal_map" => ["1", "2", "3", "4"],
            "G_1_1" => 1.0, "G_2_2" => 1.0, "G_3_3" => 1.0, "G_4_4" => 3.0,
            "G_1_4" => -1.0, "G_4_1" => -1.0, "G_2_4" => -1.0, "G_4_2" => -1.0,
            "G_3_4" => -1.0, "G_4_3" => -1.0)
        @test isempty(_ner_findings(bank))

        # A section with no earth is a floating neutral, not this finding.
        floating = _ner_witness()
        delete!(floating, "shunt")
        codes = [f.code for f in analyze(floating).findings]
        @test !(_NER_CODE in codes)
        @test "E.PROV.FLOATING_NEUTRAL" in codes

        # A single bus with an earthed neutral carries no neutral conductor.
        single = _ner_witness()
        delete!(single["line"], "a"); delete!(single["line"], "b")
        @test isempty(_ner_findings(single))
    end

    @testset "Serialization" begin
        report = analyze(_ner_witness())
        js = joinpath(mktempdir(), "report.json")
        render(report, js)
        doc = JSON3.read(read(js, String), Dict{String,Any})
        f = only(f for f in doc["findings"] if f["code"] == _NER_CODE)
        @test f["detail"]["n_electrodes"] == 3
        @test [e["bus"] for e in f["detail"]["electrodes"]] == ["f0", "f1", "f2"]
        sections = doc["results"]["provenance"]["grounding"]["earth_return_only_sections"]
        @test only(sections)["buses"] == ["f0", "f1", "f2"]
        # The key is present, and empty, when nothing is flagged.
        quiet = analyze(_ner_witness(bonded=true)).results[:provenance]["grounding"]
        @test quiet["earth_return_only_sections"] == []
    end
end
