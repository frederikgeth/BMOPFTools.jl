# Snapping linecodes and wire_data to standard conductors: augment_case's
# opt-in [augment.conductor_snap] pass and ConductorSnapEdit
# (src/augmentation/conductor_snap.jl).
#
# Expected ratings are read from the source text, not from the catalog:
# National Grid Electricity Distribution (NGED) SD8A/3, Appendix C.4, row
# "100mmAAAC/OakAL3/(7/4.65mm)" (plans/type_library_research/extracts/
# nged_sd8a3_appC.txt), prints 298 A pre-fault summer and 335 A pre-fault
# winter at a 50 °C design temperature. The linecodes are compiled here from
# catalog conductors, so their names and resistances agree by construction;
# the deliberate faults are a resistance in Ω/km stored as Ω/m and a name with
# no conductor code.

using Test
using JSON3
using BMOPFTools

const _CS = BMOPFTools
# NGED SD8A/3 Appendix C.4, Oak AL3, 50 °C: pre-fault summer and winter.
const NGED_OAK_AL3_SUMMER_50C_A = 298.0
const NGED_OAK_AL3_WINTER_50C_A = 335.0
# Ω/km stored where Ω/m belongs: a factor of 1000.
const CS_KM_AS_M = 1000.0

function _cs_linecode(wire_id; nconds = 4)
    w = conductor_wire_data(wire_id; temperature_C = 50.0)
    pos = ((-0.6, 10.0, "a"), (0.0, 10.0, "b"), (0.6, 10.0, "c"), (0.0, 9.0, "n"))[1:nconds]
    net = Dict{String,Any}("wire_data" => Dict{String,Any}("w" => w),
        "line_geometry" => Dict{String,Any}("g" => Dict{String,Any}(
            "frequency" => 50.0, "earth_resistivity" => 100.0, "temperature" => 50.0,
            "conductors" => Any[Dict{String,Any}("wire_data" => "w", "x" => x, "y" => y,
                                                 "terminal" => t) for (x, y, t) in pos])))
    compile_linecode(net, "g")
    Dict{String,Any}(k => v for (k, v) in net["linecode"]["g"]
                     if startswith(k, "R_series_") || startswith(k, "X_series_"))
end

function _cs_net()
    oak = _cs_linecode("GB-AAAC-AL3-OAK")
    Dict{String,Any}(
        "meta" => Dict{String,Any}("frequency" => 50.0),
        "linecode" => Dict{String,Any}(
            "oak" => deepcopy(oak),
            "oak_rated" => merge(deepcopy(oak), Dict{String,Any}("i_max" => fill(100.0, 4))),
            "OAK_bad_units" => Dict{String,Any}(k => (startswith(k, "R_series_") ? CS_KM_AS_M * v : v)
                                                for (k, v) in oak),
            "lc_17" => deepcopy(oak)),
        "wire_data" => Dict{String,Any}(
            # A Dog wire with a stored gmr, and an r_ac 5 % above Dog's DC
            # resistance, inside the band its name allows.
            "dog" => Dict{String,Any}("kind" => "overhead", "radius" => 0.007, "gmr" => 0.005,
                                      "r_ac" => 1.05 * conductor_type("GB-ACSR-DOG").r_dc_20C),
            "oak_bare" => Dict{String,Any}("kind" => "overhead",
                                           "radius" => conductor_type("GB-AAAC-AL3-OAK").radius_m)))
end

function _cs_cfg(; kw...)
    c = load_config()
    s = c["augment"]["conductor_snap"]
    s["enabled"] = true
    s["region"] = "GB-NGED"
    s["series"] = ["GB-AAAC-AL3", "GB-ACSR"]
    s["rating_table"] = "nged_sd8a3"
    s["rating_column"] = "pre_fault_summer_50C"
    for (k, v) in kw
        s[String(k)] = v
    end
    c
end

# A supplied temperature coefficient unlike any in the catalog, and a rating
# for a reduced neutral: inputs, chosen to be recognizable.
const CS_SUPPLIED_ALPHA = 0.0035
const CS_NEUTRAL_A = 122.0

# Linecode "oak" with a neutral of three times the phase resistance.
function _cs_mixed_net()
    net = _cs_net()
    net["linecode"]["oak"]["R_series_4_4"] *= 3
    net
end

# Two lines of linecode "oak"; l1 carries its own rating.
_cs_lines() = Dict{String,Any}(
    "l1" => Dict{String,Any}("linecode" => "oak", "i_max" => fill(100.0, 4)),
    "l2" => Dict{String,Any}("linecode" => "oak"))

_cs_snap!(net; kw...) = (e = _CS.TransformEntry[];
    _CS._apply_conductor_snap!(net, e, _cs_cfg(; kw...)["augment"]["conductor_snap"]); e)

@testset "Standard conductor snapping" begin
    @testset "off by default; option errors" begin
        net = _cs_net()
        e = _CS.TransformEntry[]
        _CS._apply_conductor_snap!(net, e, _CS._conductor_snap_cfg())
        @test isempty(e) && net == _cs_net()
        # Disabled: options are not validated.
        _CS._apply_conductor_snap!(net, e, Dict{String,Any}("enabled" => false, "region" => "XX"))
        @test isempty(e)
        @test_throws ArgumentError _cs_snap!(_cs_net(); region = "")
        @test_throws ArgumentError _cs_snap!(_cs_net(); region = "FR")
        @test_throws ArgumentError _cs_snap!(_cs_net(); mode = "overwrite")
        @test_throws ArgumentError _cs_snap!(_cs_net(); fields = ["ampacity"])
        @test_throws ArgumentError _cs_snap!(_cs_net(); fields = String[])
        @test_throws ArgumentError _cs_snap!(_cs_net(); rating_table = "")
        @test_throws ArgumentError _cs_snap!(_cs_net(); rating_column = "summer")
        # NGED's table rates conductors in GB-NGED only, not in another
        # operator's area.
        @test_throws ArgumentError _cs_snap!(_cs_net(); region = "GB-NPG")
        # Without "rating" the rating table is not needed.
        @test _cs_snap!(_cs_net(); fields = ["impedance"], rating_table = "") isa Vector
    end

    @testset "fill_missing writes the published rating" begin
        net = _cs_net()
        e = _cs_snap!(net)
        @test net["linecode"]["oak"]["i_max"] == fill(NGED_OAK_AL3_SUMMER_50C_A, 4)
        @test net["linecode"]["oak_rated"]["i_max"] == fill(100.0, 4)       # supplied: kept
        @test !haskey(net["linecode"]["OAK_bad_units"], "i_max")            # inconsistent
        @test !haskey(net["linecode"]["lc_17"], "i_max")                    # unnamed
        w = only(x for x in e if x.component_id == "oak" && x.field == "i_max")
        @test w.rule == "conductor_snap:GB-AAAC-AL3-OAK" && w.confidence === :heuristic &&
              w.old_value === nothing && occursin("not a measurement", w.note)
        skip = only(x for x in e if x.component_id == "OAK_bad_units")
        @test skip.field == "(conductor_snap_skipped)" && occursin("inconsistent", skip.note)
        @test !any(x -> x.component_id == "lc_17", e)
        rec = net["meta"]["provenance"]["conductor_snap"]
        @test rec["linecode/oak"]["status"] == "snapped"
        @test rec["linecode/oak"]["conductor"] == "GB-AAAC-AL3-OAK"
        @test rec["linecode/oak"]["rating_table"] == "nged_sd8a3"
        @test rec["linecode/oak"]["rating_column"] == "pre_fault_summer_50C"
        @test rec["linecode/oak"]["fields_written"] == ["i_max"]
        @test rec["linecode/oak_rated"]["fields_kept"]["rating"] == "i_max is supplied"
        @test rec["linecode/oak_rated"]["status"] == "unchanged"   # nothing written
        @test rec["linecode/OAK_bad_units"]["status"] == "inconsistent"
        @test !haskey(rec, "linecode/lc_17")
        # The wire named Oak gets the same rating; Dog has none in this column.
        @test net["wire_data"]["oak_bare"]["i_max"] == NGED_OAK_AL3_SUMMER_50C_A
        # The record survives a JSON round trip.
        js = JSON3.read(JSON3.write(rec))
        @test js["linecode/oak"]["rating_basis"] == rec["linecode/oak"]["rating_basis"]
    end

    @testset "replace overwrites" begin
        net = _cs_net()
        _cs_snap!(net; mode = "replace", rating_column = "pre_fault_winter_50C")
        @test net["linecode"]["oak_rated"]["i_max"] == fill(NGED_OAK_AL3_WINTER_50C_A, 4)
    end

    @testset "impedance of a wire" begin
        dog = conductor_parameters("GB-ACSR-DOG"; temperature_C = 75.0)
        @test dog.gmr === nothing && dog.r_ac === nothing   # one aluminum layer: declined
        oak = conductor_type("GB-AAAC-AL3-OAK")
        # fill_missing: a wire that states no resistance gets the conductor's.
        net = _cs_net()
        _cs_snap!(net; fields = ["impedance"])
        ob = net["wire_data"]["oak_bare"]
        @test ob["r_dc"] == oak.r_dc_20C && ob["alpha_20"] == oak.alpha_20
        @test ob["temperature_ref"] == 75.0 && haskey(ob, "gmr") && haskey(ob, "r_ac")
        # Dog states a resistance (r_ac): its resistance fields are kept together.
        d = net["wire_data"]["dog"]
        @test d["r_ac"] == 1.05 * conductor_type("GB-ACSR-DOG").r_dc_20C
        @test !haskey(d, "r_dc") && d["gmr"] == 0.005
        @test net["meta"]["provenance"]["conductor_snap"]["wire_data/dog"]["fields_kept"]["resistance"] ==
              "the wire states a resistance"
        # replace: values the calculation layer declines are removed, not kept stale.
        net = _cs_net()
        e = _cs_snap!(net; fields = ["impedance"], mode = "replace")
        d = net["wire_data"]["dog"]
        @test !haskey(d, "gmr") && !haskey(d, "r_ac") && !haskey(d, "temperature_ref")
        @test d["r_dc"] == conductor_type("GB-ACSR-DOG").r_dc_20C
        @test d["radius"] == conductor_type("GB-ACSR-DOG").radius_m
        @test any(x -> x.component_id == "dog" && x.field == "gmr" && x.old_value == 0.005 &&
                       x.new_value === nothing, e)
        rec = net["meta"]["provenance"]["conductor_snap"]["wire_data/dog"]
        @test !isempty(rec["parameter_caveats"]) && rec["parameter_temperature_C"] == 75.0
        # A linecode's impedance is never written.
        @test net["meta"]["provenance"]["conductor_snap"]["linecode/oak"]["fields_kept"]["impedance"] |>
              s -> occursin("line geometry", s)
    end

    @testset "a wire's supplied coefficient and reference temperature" begin
        oak = conductor_type("GB-AAAC-AL3-OAK")
        net = _cs_net()
        merge!(net["wire_data"]["oak_bare"], Dict{String,Any}("alpha_20" => CS_SUPPLIED_ALPHA,
                                                              "temperature_ref" => 40.0))
        e = _cs_snap!(net; fields = ["impedance"])
        ob = net["wire_data"]["oak_bare"]
        @test ob["alpha_20"] == CS_SUPPLIED_ALPHA             # supplied: kept
        @test ob["temperature_ref"] == 75.0                   # that of the r_ac written
        @test any(x -> x.component_id == "oak_bare" && x.field == "temperature_ref" &&
                       x.old_value == 40.0, e)
        # Dog's r_ac is declined, so only its 20 C r_dc is written.
        net = _cs_net()
        delete!(net["wire_data"]["dog"], "r_ac")
        net["wire_data"]["dog"]["temperature_ref"] = 75.0
        _cs_snap!(net; fields = ["impedance"])
        d = net["wire_data"]["dog"]
        @test d["r_dc"] == conductor_type("GB-ACSR-DOG").r_dc_20C && !haskey(d, "r_ac")
        @test d["temperature_ref"] == 20.0
    end

    @testset "a conductor of another size, and cables" begin
        # No rating for the neutral: the linecode is left unrated.
        net = _cs_mixed_net()
        _cs_snap!(net)
        rec = net["meta"]["provenance"]["conductor_snap"]
        @test !haskey(net["linecode"]["oak"], "i_max")
        @test occursin("conductor(s) 4", rec["linecode/oak"]["fields_kept"]["rating"])
        # replace keeps the neutral's own rating.
        net = _cs_mixed_net()
        net["linecode"]["oak"]["i_max"] = fill(CS_NEUTRAL_A, 4)
        _cs_snap!(net; mode = "replace")
        @test net["linecode"]["oak"]["i_max"] == [fill(NGED_OAK_AL3_SUMMER_50C_A, 3); CS_NEUTRAL_A]
        # A cable named like a bare conductor gets nothing.
        net = _cs_net()
        net["wire_data"]["oak_bare"]["kind"] = "cn_cable"
        before = deepcopy(net["wire_data"]["oak_bare"])
        _cs_snap!(net; fields = ["rating", "impedance"], mode = "replace")
        @test net["wire_data"]["oak_bare"] == before
        @test net["meta"]["provenance"]["conductor_snap"]["wire_data/oak_bare"]["status"] == "inapplicable"
    end

    @testset "lines with their own rating are recorded" begin
        net = _cs_net()
        net["line"] = _cs_lines()
        _cs_snap!(net)
        rec = net["meta"]["provenance"]["conductor_snap"]
        @test rec["linecode/oak"]["lines_with_own_i_max"] == ["l1"]
    end

    @testset "through augment_case, before the thermal estimate" begin
        net = _cs_net()
        net′, m = augment_case(net; config = _cs_cfg(),
                               recipe = AugmentationRecipe(apply_thermal = true,
                                                           thermal_min_confidence = :low))
        @test net′["linecode"]["oak"]["i_max"] == fill(NGED_OAK_AL3_SUMMER_50C_A, 4)
        oak_entries = filter(x -> x.component_id == "oak" && x.field == "i_max", m.entries)
        @test [x.rule for x in oak_entries] == ["conductor_snap:GB-AAAC-AL3-OAK"]
        # The thermal pass ran, and estimated the linecodes the snap left alone.
        @test any(x -> x.component_id == "lc_17" && x.field == "i_max" &&
                       x.rule == "heuristic_ampacity_estimate", m.entries)
        # A wire snapped with its impedance at 75 C still matches its name,
        # in analyze and in a second run.
        w, _ = augment_case(_cs_net(); config = _cs_cfg(fields = ["rating", "impedance"]))
        c = _cs_cfg(fields = ["rating", "impedance"])
        c["provenance"]["conductor_reference"]["region"] = "GB-NGED"
        c["provenance"]["conductor_reference"]["series"] = ["GB-AAAC-AL3", "GB-ACSR"]
        @test !any(f -> f.code == "W.PROV.CONDUCTOR_NAME_MISMATCH" && f.component_type === :wire_data,
                   analyze(w; config = c).findings)
        _, mw = augment_case(w; config = _cs_cfg(fields = ["rating", "impedance"]))
        @test !any(x -> x.component_type === :wire_data && x.field == "(conductor_snap_skipped)", mw.entries)
        # A second run writes nothing and keeps the record.
        net″, m2 = augment_case(net′; config = _cs_cfg())
        @test !any(x -> startswith(x.rule, "conductor_snap") &&
                        x.field != "(conductor_snap_skipped)", m2.entries)
        @test net″["meta"]["provenance"]["conductor_snap"]["linecode/oak"]["status"] == "snapped"
    end
end

@testset "ConductorSnapEdit" begin
    summer = ConductorSnapEdit(region = "GB-NGED", series = "GB-AAAC-AL3",
                               rating = ("nged_sd8a3", "pre_fault_summer_50C"))
    winter = ConductorSnapEdit(region = "GB-NGED", series = "GB-AAAC-AL3",
                               rating = ("nged_sd8a3", "pre_fault_winter_50C"))

    @testset "arguments" begin
        net = _cs_net()
        bad(; kw...) = preview_scenario(net, [ConductorSnapEdit(; kw...)])
        @test_throws ArgumentError bad(region = "GB-NGED")                         # no rating
        @test_throws ArgumentError bad(region = "GB-NGED", rating = ("nged_sd8a3", "x"))
        @test_throws ArgumentError bad(rating = ("nged_sd8a3", "pre_fault_summer_50C"))  # no region
        @test_throws ArgumentError bad(kind = "line", region = "GB-NGED",
                                       rating = ("nged_sd8a3", "pre_fault_summer_50C"))
        @test_throws ArgumentError bad(region = "GB-NGED", fields = ["impedance"])   # linecode
        @test_throws ArgumentError bad(conductor = "GB-NOPE", rating = ("nged_sd8a3", "pre_fault_summer_50C"))
        @test_throws ArgumentError ConductorSnapEdit(rating = ("nged_sd8a3",))
        @test_throws ArgumentError bad(region = "GB-NPG", rating = ("nged_sd8a3", "pre_fault_summer_50C"))
        # A requested rating the chosen conductor lacks rejects an explicit
        # element, even when its impedance could be written (Wolf is not in
        # NGED's table).
        @test_throws ArgumentError preview_scenario(net, [ConductorSnapEdit(kind = "wire_data",
            ids = ["dog"], conductor = "GB-ACSR-WOLF", fields = ["rating", "impedance"],
            rating = ("nged_sd8a3", "pre_fault_summer_50C"))])
        # An explicit id the edit cannot snap is an error.
        @test_throws ArgumentError preview_scenario(net, [ConductorSnapEdit(ids = ["lc_17"],
            region = "GB-NGED", rating = ("nged_sd8a3", "pre_fault_summer_50C"))])
        @test_throws ArgumentError preview_scenario(net, [ConductorSnapEdit(ids = ["nope"],
            region = "GB-NGED", rating = ("nged_sd8a3", "pre_fault_summer_50C"))])
    end

    @testset "sweep between rating sets" begin
        net = _cs_net()
        s, ms = apply_scenario(net, [summer]; name = "summer")
        w, mw = apply_scenario(net, [winter]; name = "winter")
        @test s["linecode"]["oak"]["i_max"] == fill(NGED_OAK_AL3_SUMMER_50C_A, 4)
        @test w["linecode"]["oak"]["i_max"] == fill(NGED_OAK_AL3_WINTER_50C_A, 4)
        # The edit replaces: a supplied rating is overwritten.
        @test w["linecode"]["oak_rated"]["i_max"] == fill(NGED_OAK_AL3_WINTER_50C_A, 4)
        @test !haskey(w["linecode"]["lc_17"], "i_max")
        ex = filter(f -> f.code == "I.SCENARIO.EXCLUDED", mw.edit_findings)
        reasons = Dict(f.component_id => f.detail["reason"] for f in ex)
        @test reasons["lc_17"] == "unnamed" && reasons["OAK_bad_units"] == "inconsistent"
        sel = only(mw.edit_selections)
        @test sel["selected"] == ["linecode/oak", "linecode/oak_rated"]
        @test all(c -> c["conductor"] == "GB-AAAC-AL3-OAK" && c["how"] == "identified by name",
                  sel["choices"])
        @test any(x -> x.rule == "scenario_conductor_snap:GB-AAAC-AL3-OAK" && x.field == "i_max" &&
                       x.old_value == fill(100.0, 4), mw.entries)
        rec = w["meta"]["provenance"]["conductor_snap"]["linecode/oak"]
        @test rec["scenario"] == "winter" && rec["rating_column"] == "pre_fault_winter_50C"
        @test net == _cs_net()   # the input case is untouched
    end

    @testset "a conductor of another size, and cables" begin
        net = _cs_mixed_net()
        out, m = apply_scenario(net, [summer]; name = "mixed")
        @test !haskey(out["linecode"]["oak"], "i_max")
        reasons = Dict(f.component_id => f.detail["reason"] for f in m.edit_findings
                       if f.code == "I.SCENARIO.EXCLUDED")
        @test reasons["oak"] == "mixed_conductors"
        net["linecode"]["oak"]["i_max"] = fill(CS_NEUTRAL_A, 4)
        out, _ = apply_scenario(net, [summer]; name = "mixed")
        @test out["linecode"]["oak"]["i_max"] == [fill(NGED_OAK_AL3_SUMMER_50C_A, 3); CS_NEUTRAL_A]
        # A cable is excluded even when the caller names a conductor.
        net["wire_data"]["oak_bare"]["kind"] = "ts_cable"
        e = ConductorSnapEdit(kind = "wire_data", conductor = "GB-AAAC-AL3-OAK",
                              rating = ("nged_sd8a3", "pre_fault_summer_50C"))
        out, m = apply_scenario(net, [e]; name = "cable")
        @test !haskey(out["wire_data"]["oak_bare"], "i_max")
        @test any(f -> f.component_id == "oak_bare" && f.detail["reason"] == "inapplicable", m.edit_findings)
    end

    @testset "a line's own i_max hides the rating" begin
        net = _cs_net()
        @test !any(f -> f.code == "W.SCENARIO.LINE_RATING_OVERRIDES",
                   last(apply_scenario(net, [summer]; name = "s")).edit_findings)
        net["line"] = _cs_lines()
        f = only(f for f in last(apply_scenario(net, [summer]; name = "s")).edit_findings
                 if f.code == "W.SCENARIO.LINE_RATING_OVERRIDES")
        @test f.detail["lines"] == Dict("oak" => ["l1"])
    end

    @testset "chosen conductor, not the name" begin
        net = _cs_net()
        e = ConductorSnapEdit(conductor = Dict("lc_17" => "GB-AAAC-AL3-OAK"),
                              rating = ("nged_sd8a3", "pre_fault_summer_50C"))
        out, m = apply_scenario(net, [e]; name = "chosen")
        @test out["linecode"]["lc_17"]["i_max"] == fill(NGED_OAK_AL3_SUMMER_50C_A, 4)
        @test !haskey(out["linecode"]["oak"], "i_max")
        @test only(only(m.edit_selections)["choices"])["how"] == "chosen"
        # A wire's impedance.
        e = ConductorSnapEdit(kind = "wire_data", ids = ["dog"], conductor = "GB-ACSR-DOG",
                              fields = ["impedance"])
        out, _ = apply_scenario(net, [e]; name = "dog")
        @test !haskey(out["wire_data"]["dog"], "gmr")
        @test out["wire_data"]["dog"]["r_dc"] == conductor_type("GB-ACSR-DOG").r_dc_20C
    end
end
