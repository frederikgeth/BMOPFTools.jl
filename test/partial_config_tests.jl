# A configuration built by hand may leave out any table or key: what is missing comes
# from the packaged defaults. A value of the wrong type is an error that names its key.
module PartialConfigTests

using BMOPFTools
using BMOPFTools: provenance_analysis, domain_rules_check
using Test

const DATA = joinpath(@__DIR__, "data")
table(pairs...) = Dict{String,Any}(pairs...)

# A 35 km low-voltage line from its source, above the 1 km feeder threshold and with the
# OpenDSS default current rating, and a case with coordinates, so that removing a table
# could show.
long_feeder() = parse_bmopf("""
{"bus":{"src":{"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"]},
        "b1":{"terminal_names":["1","2","3","n"]}},
 "voltage_source":{"s":{"bus":"src","terminal_map":["1","2","3"],
     "v_magnitude":[230.0,230.0,230.0],"v_angle":[0.0,-2.0943951023932,2.0943951023932],"cost":[1.0,1.0,1.0]}},
 "linecode":{"lc":{"R_series_1_1":1e-4,"R_series_2_2":1e-4,"R_series_3_3":1e-4,"R_series_4_4":1e-4,
     "X_series_1_1":1e-4,"X_series_2_2":1e-4,"X_series_3_3":1e-4,"X_series_4_4":1e-4,
     "i_max":[400.0,400.0,400.0,400.0]}},
 "line":{"l1":{"bus_from":"src","bus_to":"b1","terminal_map_from":["1","2","3","n"],
     "terminal_map_to":["1","2","3","n"],"linecode":"lc","length":35000.0}},
 "load":{"ld":{"bus":"b1","terminal_map":["1","2","3","n"],"configuration":"WYE",
     "p_nom":[4000.0,4000.0,4000.0],"q_nom":[0.0,0.0,0.0]}}}
""", from_string=true)
const NETS = (long_feeder(), parse_bmopf(joinpath(DATA, "spatial_discrepancies.json")))

records(fs) = [(f.severity, f.code, f.component_type, f.component_id, f.message, f.detail) for f in fs]
report_error(f) = try f(); "no error" catch e; e isa ArgumentError ? e.msg : rethrow() end

# Path of every table of the packaged defaults.
function tables(t, parent=String[])
    out = Vector{String}[]
    for (k, v) in t
        v isa AbstractDict || continue
        path = [parent; k]
        append!(push!(out, path), tables(v, path))
    end
    sort!(out)
end
function without(path)
    cfg = load_config()
    delete!(foldl(getindex, path[1:end-1]; init=cfg), path[end])
    cfg
end

@testset "Partial configurations" begin
    defaults = [analyze(net) for net in NETS]
    @test "I.OPS.FEEDER_LONG" in [f.code for f in first(defaults).findings]
    @test "I.PROV.DSS_DEFAULT_AMPS" in [f.code for f in first(defaults).findings]

    @testset "an empty dictionary means the defaults" begin
        for (net, default) in zip(NETS, defaults)
            report = analyze(net; config=table())
            @test isequal(records(report.findings), records(default.findings))
            @test isequal(report.results, default.results)      # the recorded hash included
        end
    end

    @testset "every table may be left out: $(join(path, "."))" for path in tables(load_config())
        cfg = without(path)
        for (net, default) in zip(NETS, defaults)
            report = analyze(net; config=cfg)
            @test isequal(records(report.findings), records(default.findings))
            @test isequal(report.results, default.results)
        end
    end

    @testset "a given key acts, and the keys beside it keep their defaults" begin
        net = long_feeder()
        codes(cfg) = [f.code for f in analyze(net; config=cfg).findings]
        report = analyze(net; config=table("report" => table("rollup_threshold" => 5)))
        @test report.results[:config]["overrides"] == table("report.rollup_threshold" => 5)
        @test isequal(records(report.findings), records(first(defaults).findings))

        # A load of 4 kW and 3 kvar per phase has a power factor of 0.8: above 0.70, below 0.85.
        net["load"]["ld"]["q_nom"] = fill(3000.0, 3)
        pf = table("domain_rules" => table("pf_min" => 0.85))
        @test "W.DOM.LOAD_PF_LOW" ∉ codes(table())
        @test "W.DOM.LOAD_PF_LOW" in codes(pf)
        # The same for the thresholds of a direct call.
        fs = Finding[]
        domain_rules_check(net, fs; thresholds=pf["domain_rules"])
        @test "W.DOM.LOAD_PF_LOW" in [f.code for f in fs]

        # One key of a table three levels down; the long threshold beside it stays.
        short = table("operational" => table("feeder_length" => table("LV" => table("reach_short_m" => 1.0))))
        @test "I.OPS.FEEDER_LONG" in codes(short)
        long = table("operational" => table("feeder_length" => table("LV" => table("reach_long_m" => 1e6))))
        @test "I.OPS.FEEDER_LONG" ∉ codes(long)

        # A packaged earthing profile is found although the dictionary does not hold it.
        profile = table("provenance" => table("earthing" => table("profile" => "ena_g12_pme")))
        @test analyze(net; config=profile).results[:provenance]["earth_points"]["profile"]["name"] == "ena_g12_pme"

        before = deepcopy(profile)
        analyze(net; config=profile, region="GB")
        @test profile == before
    end

    @testset "the region setting" begin
        for cfg in (table(), table("provenance" => table()), without(["provenance"]))
            for net in NETS
                a = analyze(net; config=cfg, region="AU-QLD")
                b = analyze(net; region="AU-QLD")
                @test isequal(records(a.findings), records(b.findings))
                @test isequal(a.results, b.results)
            end
        end
    end

    @testset "augment_case" begin
        net = long_feeder()
        outcome(; kw...) = ((aug, mf) = augment_case(net; kw...); (aug, [string(e) for e in mf.entries]))
        default = outcome()
        @test isequal(outcome(config=table()), default)
        for path in tables(load_config())
            @test isequal(outcome(config=without(path)), default)
        end
        # The thermal pass is off in the default recipe. It estimates `i_max` of a
        # linecode with equal mutual resistances and 0.387 Ω/km left, a 50 mm² copper conductor.
        lc = delete!(net["linecode"]["lc"], "i_max")
        for i in 1:4, j in 1:4
            lc["R_series_$(i)_$j"] = i == j ? 4.363e-4 : 4.93e-5      # Carson's earth return at 50 Hz
            lc["X_series_$(i)_$j"] = i == j ? 3e-4 : 1e-4
        end
        recipe = AugmentationRecipe(apply_thermal=true, thermal_min_confidence=:low)
        rated = outcome(; recipe)
        @test haskey(rated[1]["linecode"]["lc"], "i_max")
        @test isequal(outcome(; recipe, config=table()), rated)
        @test isequal(outcome(; recipe, config=table("thermal" => table())), rated)
        # Snapping is off by default; switched on alone, it uses the packaged presets.
        snap = table("augment" => table("voltage_snap" => table("enabled" => true)))
        full = load_config(); full["augment"]["voltage_snap"]["enabled"] = true
        @test isequal(outcome(config=snap), outcome(config=full))
    end

    @testset "a wrong type names the key" begin
        net = long_feeder()
        for (cfg, key) in (
                (table("domain_rules" => 5), "domain_rules"),
                (table("domain_rules" => table("pf_min" => "0.85")), "domain_rules.pf_min"),
                (table("domain_rules" => table("wire_geometry" => 1)), "domain_rules.wire_geometry"),
                (table("provenance" => table("earthing" => 5)), "provenance.earthing"),
                (table("operational" => table("feeder_length" => 5)), "operational.feeder_length"),
                (table("thermal" => 0.15), "thermal"),
                (table("domain_rules" => table("pf_mn" => 0.85)), "domain_rules.pf_mn"))     # unknown key
            @test occursin("`$key`", report_error(() -> analyze(net; config=cfg)))
            @test occursin("`$key`", report_error(() -> augment_case(net; config=cfg)))
            @test occursin("`$key`", report_error(() -> profile_solution(net, table(); config=cfg)))
        end
        # A pass called directly has no schema check; a table of the wrong type is an error there too.
        for (cfg, key) in ((table("provenance" => 5), "provenance"),
                           (table("provenance" => table("switch_like" => 5)), "provenance.switch_like"))
            @test occursin("`$key`", report_error(() -> provenance_analysis(net, Finding[]; config=cfg)))
        end
    end
end

end # module
