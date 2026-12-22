# Matching linecodes and wire_data to standard conductors
# (src/augmentation/conductor_match.jl) and the opt-in conductor reference
# check of analyze (src/analysis/provenance/conductor_reference.jl).
#
# The cases are built here: a linecode compiled by compile_linecode from a
# catalog conductor carries that conductor's resistance by construction,
# and the deliberate errors (a resistance in Ω/km stored as Ω/m, a name that
# says one conductor and a resistance three times another's) are the faults
# the check exists to catch.

using Test
using JSON3
using BMOPFTools

# Ω/km stored where Ω/m belongs: a factor of 1000.
const KM_AS_M = 1000.0

function _cm_linecode(wire_id; temperature = 20.0, nconds = 4)
    w = conductor_wire_data(wire_id; temperature_C = temperature)
    pos = ((-0.6, 10.0, "a"), (0.0, 10.0, "b"), (0.6, 10.0, "c"), (0.0, 9.0, "n"))[1:nconds]
    net = Dict{String,Any}("wire_data" => Dict{String,Any}("w" => w),
        "line_geometry" => Dict{String,Any}("g" => Dict{String,Any}(
            "frequency" => 50.0, "earth_resistivity" => 100.0, "temperature" => temperature,
            "conductors" => Any[Dict{String,Any}("wire_data" => "w", "x" => x, "y" => y,
                                                 "terminal" => t) for (x, y, t) in pos])))
    compile_linecode(net, "g")
    lc = net["linecode"]["g"]
    Dict{String,Any}(k => v for (k, v) in lc if startswith(k, "R_series_") || startswith(k, "X_series_"))
end

_cm_scale(lc, f) = Dict{String,Any}(k => (startswith(k, "R_series_") ? f * v : v) for (k, v) in lc)

function _cmatch_net()
    moon = _cm_linecode("AU-AAC1350-MOON"; temperature = 50.0)
    oak = _cm_linecode("GB-AAAC-AL3-OAK"; temperature = 50.0)
    Dict{String,Any}(
        "meta" => Dict{String,Any}("frequency" => 50.0),
        "linecode" => Dict{String,Any}(
            "moon_3ph" => moon,
            "MOON_bad_units" => _cm_scale(moon, KM_AS_M),
            "lc_17" => moon,
            "moon_swer" => Dict{String,Any}("R_series_1_1" => 3e-4, "X_series_1_1" => 7e-4),
            "oak" => oak),
        "wire_data" => Dict{String,Any}(
            "moon" => conductor_wire_data("AU-AAC1350-MOON"),
            "mars_wrong" => merge(conductor_wire_data("AU-AAC1350-MOON"),
                                  Dict{String,Any}("r_dc" => 3 * conductor_type("AU-AAC1350-MARS").r_dc_20C))))
end

@testset "Standard conductor matching" begin
    net = _cmatch_net()
    m(kind, id; kw...) = match_conductor_type(net, kind, id; region = "AU-QLD", kw...)

    @testset "names and resistances" begin
        a = m("linecode", "moon_3ph")
        @test a.status === :matched && a.conductor == "AU-AAC1350-MOON"
        @test "AU-AAC1350-MOON" in a.fitting
        # The resistance confirms or contradicts a name; it never identifies.
        @test m("linecode", "lc_17").status === :unnamed
        @test "AU-AAC1350-MOON" in m("linecode", "lc_17").fitting
        b = m("linecode", "MOON_bad_units")
        @test b.status === :inconsistent && b.named == ["AU-AAC1350-MOON"]
        # A one-conductor linecode's resistance holds the earth return: name only.
        s = m("linecode", "moon_swer")
        @test s.status === :matched && occursin("name only", s.reason) && isempty(s.fitting)
        @test m("wire_data", "moon").status === :matched
        @test m("wire_data", "mars_wrong").status === :inconsistent
        # A wire built by conductor_wire_data at 75 C carries r_dc at 20 C and
        # r_ac at its temperature_ref; the r_ac is compared.
        hot = Dict{String,Any}("wire_data" => Dict{String,Any}(
            "moon" => conductor_wire_data("AU-AAC1350-MOON"; temperature_C = 75.0)))
        @test match_conductor_type(hot, "wire_data", "moon"; region = "AU-QLD").status === :matched
        # A wire with r_dc only is read at its temperature_ref (20 C by default).
        dc_only = Dict{String,Any}("wire_data" => Dict{String,Any}("moon" => Dict{String,Any}(
            "kind" => "overhead", "r_dc" => conductor_type("AU-AAC1350-MOON").r_dc_20C)))
        @test match_conductor_type(dc_only, "wire_data", "moon"; region = "AU-QLD").status === :matched
        # Region: Oak is a GB conductor; AL3 and AL5 Oak overlap between 20
        # and 90 C, so only the series decides.
        @test m("linecode", "oak").status === :unnamed
        g(; kw...) = match_conductor_type(net, "linecode", "oak"; region = "GB-NPG", kw...)
        @test g().status === :ambiguous
        @test Set(g().named) == Set(["GB-AAAC-AL3-OAK", "GB-AAAC-AL5-OAK"])
        @test g(series = "GB-AAAC-AL3").conductor == "GB-AAAC-AL3-OAK"
        # A short code must be the whole name; a word code may be one word.
        c = conductor_type("AU-AAC1350-MOON")
        @test BMOPFTools._conductor_name_matches(c, "moon-7/4.75 3ph")
        @test !BMOPFTools._conductor_name_matches(c, "moonlight")
        h = conductor_type("GB-HDC-0-1")
        @test BMOPFTools._conductor_name_matches(h, "0.1 hdc")
        @test !BMOPFTools._conductor_name_matches(h, "line 0.1 hdc spur")
    end

    @testset "ACSR/AC and conductors without a temperature coefficient" begin
        # Prysmian Australia prints Cricket's AC resistance at 75 C: 0.223 ohm/km.
        hot(name) = Dict{String,Any}("linecode" => Dict{String,Any}(name => Dict{String,Any}(
            "R_series_1_1" => 0.223e-3, "R_series_2_2" => 0.223e-3,
            "R_series_1_2" => 0.0, "R_series_2_1" => 0.0)))
        @test match_conductor_type(hot("cricket"), "linecode", "cricket"; region = "AU").status === :matched
        # A user's catalog without the coefficient: the same hot resistance is
        # not a contradiction, and a unit error still is.
        lib = joinpath(mktempdir(), "conductors.toml")
        write(lib, """
            schema = "bmopf-conductor-types/2"
            [sources.s]
            citation = "c"
            kind = "utility_standard"
            grade = "B"
            [materials.AL]
            description = "aluminum"
            magnetic = false
            [[series]]
            id = "X"
            region = "AU"
            frequency_Hz = 50
            conductor_material = "AL"
            [[conductor]]
            id = "X-CRICKET"
            series = "X"
            code = "CRICKET"
            stranding = "30/3.00 + 7/3.00"
            r_dc_20C_ohm_per_km = 0.182
            provenance = { stranding = "source:s", r_dc_20C_ohm_per_km = "source:s" }
            """)
        user(n) = match_conductor_type(n, "linecode", "cricket"; region = "AU", library = lib).status
        @test user(hot("cricket")) === :matched
        bad = hot("cricket")
        for k in ("R_series_1_1", "R_series_2_2")
            bad["linecode"]["cricket"][k] *= KM_AS_M
        end
        @test user(bad) === :inconsistent
    end

    @testset "cables, and conductors of another size" begin
        moon_r = conductor_type("AU-AAC1350-MOON").r_dc_20C
        cable = Dict{String,Any}("wire_data" => Dict{String,Any}(
            "moon_cn" => Dict{String,Any}("kind" => "cn_cable", "r_ac" => moon_r),
            "c1" => Dict{String,Any}("kind" => "ts_cable", "r_ac" => moon_r)))
        c = match_conductor_type(cable, "wire_data", "moon_cn"; region = "AU")
        @test c.status === :inapplicable && c.conductor === nothing && occursin("cn_cable", c.reason)
        @test match_conductor_type(cable, "wire_data", "c1"; region = "AU").status === :unnamed
        # Moon phases with a neutral of three times the resistance.
        mixed = Dict{String,Any}("linecode" => Dict{String,Any}("moon" => Dict{String,Any}(
            "R_series_$(i)_$(j)" => i == j ? (i == 4 ? 3moon_r : moon_r) : 0.0 for i in 1:4, j in 1:4)))
        x = match_conductor_type(mixed, "linecode", "moon"; region = "AU")
        @test x.status === :matched && x.conductors_fit == [true, true, true, false]
        @test m("linecode", "moon_3ph").conductors_fit == fill(true, 4)
        @test isempty(m("linecode", "moon_swer").conductors_fit)
    end

    @testset "arguments" begin
        @test_throws ArgumentError match_conductor_type(net, "linecode", "moon_3ph"; region = "")
        @test_throws ArgumentError match_conductor_type(net, "linecode", "moon_3ph"; region = "FR")
        @test_throws ArgumentError m("linecode", "nope")
        @test_throws ArgumentError m("line", "moon_3ph")
        @test_throws ArgumentError m("linecode", "moon_3ph"; series = "GB-ACSR")
        @test_throws ArgumentError m("linecode", "moon_3ph"; temperature_range_C = (90, 20))
    end

    @testset "provenance check" begin
        codes(f) = sort([x.code for x in f])
        cfg(region; kw...) = merge(deepcopy(BMOPFTools._DEFAULT_CONFIG["provenance"]["conductor_reference"]),
            Dict{String,Any}("region" => region), Dict{String,Any}(String(k) => v for (k, v) in kw))
        f = Finding[]
        r = BMOPFTools._check_conductor_reference(net, f; cfg = cfg(""))
        @test r["status"] == "skipped" && isempty(f)
        r = BMOPFTools._check_conductor_reference(net, f; cfg = cfg("AU-QLD"))
        @test codes(f) == ["W.PROV.CONDUCTOR_NAME_MISMATCH", "W.PROV.CONDUCTOR_NAME_MISMATCH"]
        @test Set(x.component_id for x in f) == Set(["MOON_bad_units", "mars_wrong"])
        @test r["by_element"]["linecode/moon_3ph"]["status"] == "matched"
        @test r["n_matched"] == 3
        f = Finding[]
        BMOPFTools._check_conductor_reference(net, f; cfg = cfg("GB-NPG"))
        @test codes(f) == ["I.PROV.CONDUCTOR_NAME_AMBIGUOUS"]
        @test only(f).detail["elements"] == ["linecode/oak"]
        f = Finding[]
        BMOPFTools._check_conductor_reference(net, f; cfg = cfg("GB-NPG"; series = ["GB-AAAC-AL5"]))
        @test isempty(f)
        # Through analyze, with the region in the configuration.
        c = load_config(); c["provenance"]["conductor_reference"]["region"] = "AU-QLD"
        rep = analyze(net; config = c)
        @test count(x -> x.code == "W.PROV.CONDUCTOR_NAME_MISMATCH", rep.findings) == 2
        # Findings and the result section survive a JSON round trip.
        for h in filter(x -> startswith(x.code, "W.PROV.CONDUCTOR"), rep.findings)
            js = JSON3.read(JSON3.write(BMOPFTools._finding_to_json(h)))
            @test js["code"] == h.code && js["component_id"] == h.component_id
            @test collect(js["detail"]["named"]) == h.detail["named"]
        end
        sec = JSON3.read(JSON3.write(rep.results[:provenance]["conductor_reference"]))
        @test sec["status"] == "checked" && sec["n_matched"] == 3
        @test_throws ArgumentError BMOPFTools._check_conductor_reference(net, Finding[];
                                                                         cfg = cfg("AU-QLD"; resistance_rtol = 1.5))
    end
end
