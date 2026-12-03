# Regression tests for three defects in Finding checks.

using Test, BMOPFTools

@testset "Finding checks: defect regressions" begin
    @testset "schema Findings name the component without path brackets" begin
        fixture = joinpath(@__DIR__, "data", "schema_alias", "powerio_archive.json")
        net = parse_bmopf(fixture)
        net["load"]["l"]["p_nom"] = "100"
        findings = Finding[]
        result = schema_check(net, findings)
        @test result["jsonschema_ran"] && !result["jsonschema_valid"]
        h = only(f for f in findings if f.code == "E.SCHEMA.TYPE")
        @test h.component_type === :load
        @test h.component_id == "l"
        # The full path keeps its bracketed form.
        @test h.detail["path"] == "[load][l][p_nom]"
    end

    @testset "load imbalance is assessed on a single-load case" begin
        net(p) = Dict{String,Any}("load" => Dict{String,Any}("only" => Dict{String,Any}(
            "bus" => "b", "terminal_map" => ["a", "b", "c", "n"], "configuration" => "WYE",
            "p_nom" => p, "q_nom" => [0.0, 0.0, 0.0])))
        run(p) = (f = Finding[]; r = diversity_analysis(net(p), f); (f, r))
        f, r = run([3000.0, 1000.0, 1000.0])
        h = only(x for x in f if x.code == "I.DIV.LOAD_IMBALANCE")
        @test h.component_id == "only"
        @test h.detail["imbalance_pct"] == 120.0
        # One load is still too few to compare loads with one another.
        @test r["load"]["analysed"] == false
        @test haskey(r["load"], "phase_imbalance")
        # A balanced single load raises nothing.
        f, _ = run([1000.0, 1000.0, 1000.0])
        @test !any(x -> x.code == "I.DIV.LOAD_IMBALANCE", f)
        # Exactly 20 % is not flagged (mean 1000 W, spread 200 W).
        f, _ = run([1100.0, 1000.0, 900.0])
        @test !any(x -> x.code == "I.DIV.LOAD_IMBALANCE", f)
    end

    @testset "DC line-to-line band is compared with the reachable pole-to-pole voltage" begin
        # Bipole: each pole 700-900 V in magnitude, so pole-to-pole is 1400-1800 V.
        net(lo, hi) = Dict{String,Any}(
            "dc_bus" => Dict{String,Any}("d" => Dict{String,Any}(
                "terminal_names" => ["p", "m", "q"],
                "pole" => Dict{String,Any}("p" => "POSITIVE", "m" => "METALLIC_RETURN",
                    "q" => "NEGATIVE"),
                "v_dc_min" => [700.0, 0.0, -900.0], "v_dc_max" => [900.0, 0.0, -700.0],
                "vdc_ll_min" => lo, "vdc_ll_max" => hi)),
            "dc_branch" => Dict{String,Any}(), "dc_grounding" => Dict{String,Any}())
        hits(lo, hi) = (f = Finding[]; domain_rules_check(net(lo, hi), f);
            [x for x in f if x.code == "W.DOM.DC_VBOUND_INCONSISTENT"])
        # Feasible at +/-750 V; this was reported before the fix.
        @test isempty(hits(1400.0, 1500.0))
        # Band entirely below the reachable interval.
        h = only(hits(1200.0, 1300.0))
        @test h.detail["ll_reachable_min"] == 1400.0 && h.detail["ll_reachable_max"] == 1800.0
        @test h.detail["vdc_ll_max"] == 1300.0
        # Band entirely above it.
        @test length(hits(1900.0, 2000.0)) == 1
        # Touching either end is consistent.
        @test isempty(hits(1300.0, 1400.0))
        @test isempty(hits(1800.0, 1900.0))
    end
end
