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
        @test !haskey(h.detail, "subtype")

        # Transformers nest one level deeper, by subtype: the id is the unit,
        # not the subtype every unit of that kind shares.
        net = parse_bmopf(fixture)
        net["bus"]["b2"] = deepcopy(net["bus"]["b"])
        net["transformer"] = Dict{String,Any}("single_phase" => Dict{String,Any}(
            "T1" => Dict{String,Any}("bus_from" => "b", "bus_to" => "b2",
                "terminal_map_from" => ["a", "n"], "terminal_map_to" => ["a", "n"],
                "v_nom_from" => 230.0, "v_nom_to" => 230.0, "s_rating" => "large")))
        findings = Finding[]
        schema_check(net, findings)
        h = only(f for f in findings if f.section == :schema && f.component_type === :transformer)
        @test h.component_id == "T1"
        @test h.detail["subtype"] == "single_phase"
        @test startswith(h.detail["path"], "[transformer][single_phase][T1]")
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
        # Import on one phase and export on another: the signed mean is zero,
        # so the spread is referred to the mean magnitude and stays finite.
        f, r = run([1000.0, -1000.0, 0.0])
        h = only(x for x in f if x.code == "I.DIV.LOAD_IMBALANCE")
        @test h.detail["spread_w"] == 2000.0
        @test h.detail["mean_abs_setpoint_w"] ≈ 2000 / 3
        @test h.detail["imbalance_pct"] == 300.0
        @test h.detail["mixed_sign"] && h.detail["p_nom"] == [1000.0, -1000.0, 0.0]
        @test r["load"]["phase_imbalance"]["max"] ≈ 3.0
        # Setpoints of one sign give the value the signed mean gave, export included.
        f, _ = run([-3000.0, -1000.0, -1000.0])
        h = only(x for x in f if x.code == "I.DIV.LOAD_IMBALANCE")
        @test h.detail["imbalance_pct"] == 120.0 && !h.detail["mixed_sign"]
        # All-zero setpoints have no spread to report.
        f, r = run([0.0, 0.0, 0.0])
        @test isempty(f) && !haskey(r["load"], "phase_imbalance")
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

    @testset "terminal permutation contract returns indeterminate on unresolved maps" begin
        net(; from=["a", "b"], to=["a", "b"]) = begin
            line = Dict{String,Any}("bus_from" => "x", "bus_to" => "y",
                "linecode" => "lc", "length" => 1.0)
            from === nothing || (line["terminal_map_from"] = from)
            to === nothing || (line["terminal_map_to"] = to)
            Dict{String,Any}(
                "bus" => Dict{String,Any}("x" => Dict{String,Any}("terminal_names" => ["a", "b"]),
                    "y" => Dict{String,Any}("terminal_names" => ["a", "b"])),
                "linecode" => Dict{String,Any}("lc" => Dict{String,Any}(
                    "R_series_1_1" => 1.0, "R_series_2_2" => 1.0,
                    "R_series_1_2" => 0.1, "R_series_2_1" => 0.1,
                    "X_series_1_1" => 1.0, "X_series_2_2" => 1.0,
                    "X_series_1_2" => 0.1, "X_series_2_1" => 0.1)),
                "line" => Dict{String,Any}("l" => line))
        end
        check(s, t) = check_terminal_permutation_invariance(s, t;
            source_line_id="l", target_line_id="l", permutation=[2, 1])
        swapped = net(from=["b", "a"], to=["b", "a"])
        @test check(net(), swapped).status == :passed
        # These threw a BoundsError before the fix.
        for source in (net(from=nothing), net(to=["a"]), net(from=nothing, to=nothing),
                       net(from=["a", 2]))
            r = check(source, swapped)
            @test r.status == :indeterminate
            @test only(r.findings).code == "W.CONTRACT.PERMUTATION_INDETERMINATE"
        end
        # A missing target map is unresolved too, not a declared-order mismatch.
        r = check(net(), net(from=nothing, to=nothing))
        @test r.status == :indeterminate
        @test only(r.findings).code == "W.CONTRACT.PERMUTATION_INDETERMINATE"
        # Complete maps in the wrong order remain a mismatch.
        r = check(net(), net())
        @test only(r.findings).code == "E.CONTRACT.TERMINAL_ORDER_MISMATCH"

        # Maps malformed in the same way on both sides must not certify an
        # alignment: each is resolved against its own bus first.
        identity(s, t) = check_terminal_permutation_invariance(s, t;
            source_line_id="l", target_line_id="l", permutation=[1, 2])
        @test identity(net(), net()).status == :passed
        for bad in (net(from=["a", "a"]), net(to=["b", "b"]),            # repeated label
                    net(from=["a", "missing"]), net(to=["a", "missing"]))  # undeclared label
            r = identity(bad, deepcopy(bad))
            @test r.status == :indeterminate
            @test only(r.findings).code == "W.CONTRACT.PERMUTATION_INDETERMINATE"
            # One malformed side is enough.
            @test identity(net(), bad).status == :indeterminate
            @test identity(bad, net()).status == :indeterminate
        end
        # So does an endpoint whose bus is missing or declares no terminals.
        for break! in (n -> delete!(n["bus"], "y"), n -> delete!(n["bus"]["x"], "terminal_names"),
                       n -> delete!(n["line"]["l"], "bus_to"))
            bad = net(); break!(bad)
            @test identity(bad, net()).status == :indeterminate
            @test identity(net(), bad).status == :indeterminate
        end
    end
end
