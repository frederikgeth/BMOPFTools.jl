# Regression tests and positive witnesses added after the second review of the
# Finding checks.

using Test, BMOPFTools

@testset "Finding checks: review follow-up" begin
    has(findings, code) = any(f -> f.code == code, findings)

    @testset "W.INT.WYE_WITHOUT_NEUTRAL follows the device map" begin
        wye(names, tm; roles=nothing) = begin
            net = Dict{String,Any}(
                "bus" => Dict{String,Any}("b" => Dict{String,Any}("terminal_names" => names)),
                "load" => Dict{String,Any}("l" => Dict{String,Any}("bus" => "b",
                    "terminal_map" => tm, "configuration" => "WYE",
                    "p_nom" => [1.0, 1.0, 1.0], "q_nom" => [0.0, 0.0, 0.0])))
            roles === nothing || (net["terminal_conventions"] = roles)
            net
        end
        run(net) = (f = Finding[]; integrity_check(net, f); spec_conformance_check(net, f); f)
        warning(f) = only(x for x in f if x.code == "W.INT.WYE_WITHOUT_NEUTRAL")

        # Three-wire bus: no neutral to use.
        f = run(wye(["a", "b", "c"], ["a", "b", "c"]))
        @test warning(f).detail["bus_neutral_terminals"] == String[]
        @test warning(f).detail["modeled_reference"] == "phase_to_reference"
        @test has(f, "W.SPEC.CONFIG_ARITY")

        # Four-wire bus, usual three-entry map: the same solved model, and the
        # Finding names the neutral the device leaves out.
        f = run(wye(["a", "b", "c", "n"], ["a", "b", "c"]))
        @test warning(f).detail["bus_neutral_terminals"] == ["n"]
        @test warning(f).detail["terminal_map"] == ["a", "b", "c"]
        @test has(f, "W.SPEC.CONFIG_ARITY") && !has(f, "E.SPEC.WYE_MISSING_NEUTRAL")

        # Four entries, none of them the bus neutral.
        f = run(wye(["a", "b", "c", "x", "n"], ["a", "b", "c", "x"]))
        @test warning(f).detail["bus_neutral_terminals"] == ["n"]
        @test has(f, "E.SPEC.WYE_MISSING_NEUTRAL") && !has(f, "W.SPEC.CONFIG_ARITY")

        # A map with its neutral is not flagged ...
        @test !has(run(wye(["a", "b", "c", "n"], ["a", "b", "c", "n"])), "W.INT.WYE_WITHOUT_NEUTRAL")
        # ... including one that names one of two neutral terminals on its bus:
        # the solver uses the terminal the map names.
        roles = Dict{String,Any}("phase" => ["a", "b", "c"], "neutral" => ["n1", "n2"], "earth" => String[])
        net = wye(["a", "b", "c", "n1", "n2"], ["a", "b", "c", "n2"]; roles)
        @test BMOPFTools._neutral_pos(net["load"]["l"]["terminal_map"], BMOPFTools._neutral_labels(net)) == 4
        @test !has(run(net), "W.INT.WYE_WITHOUT_NEUTRAL")
        g = Finding[]; domain_rules_check(net, g)
        @test has(g, "W.CONV.MULTIPLE_NEUTRALS")

        # A malformed role declaration leaves the roles indeterminate: the
        # check concludes nothing and does not throw, whatever the map.
        for bad in (7, "phase", ["a"], Dict("phase" => nothing), Dict("neutral" => "return"))
            net = wye(["a", "b", "c", "n"], ["a", "b", "c"]; roles=bad)
            f = Finding[]
            integrity_check(net, f)
            @test !has(f, "W.INT.WYE_WITHOUT_NEUTRAL")
            @test has(analyze(net).findings, "E.CONV.DECLARATION_INVALID")
        end
    end

    @testset "contracts refuse a primitive whose R and X blocks differ in size" begin
        labels = ["a", "b", "c"]
        net(x_size) = begin
            line = Dict{String,Any}("bus_from" => "x", "bus_to" => "y", "length" => 1.0,
                "terminal_map_from" => labels, "terminal_map_to" => labels)
            for i in 1:3, j in 1:3
                line["R_series_$(i)_$(j)"] = i == j ? 1.0 : 0.1
            end
            for i in 1:x_size, j in 1:x_size
                line["X_series_$(i)_$(j)"] = i == j ? 2.0 : 0.2
            end
            Dict{String,Any}(
                "bus" => Dict{String,Any}(b => Dict{String,Any}("terminal_names" => labels) for b in ("x", "y")),
                "line" => Dict{String,Any}("l" => line))
        end
        permute(n) = check_terminal_permutation_invariance(n, deepcopy(n);
            source_line_id="l", target_line_id="l", permutation=[1, 2, 3])
        # Matching blocks, and a block that is absent altogether, are supported.
        @test permute(net(3)).status == :passed
        @test permute(net(0)).status == :passed
        @test BMOPFTools._kron_boundary_matrix(net(0), "l")[3] == :applicable
        # A 1x1 reactance used to broadcast across the 3x3 resistance and pass;
        # a 2x2 one used to throw a DimensionMismatch.
        for x_size in (1, 2)
            r = permute(net(x_size))
            @test r.status == :indeterminate
            @test only(r.findings).code == "W.CONTRACT.PERMUTATION_INDETERMINATE"
            Z, _, status, reason = BMOPFTools._kron_boundary_matrix(net(x_size), "l")
            @test Z === nothing && status == :indeterminate
            # The other contracts read the primitive the same way.
            s = check_positive_sequence_collapse(net(x_size), net(x_size);
                source_line_id="l", target_line_id="l", phase_terminals=labels,
                declarations=Dict{String,Any}())
            @test s.status == :indeterminate
            @test only(s.findings).code == "W.CONTRACT.SEQUENCE_INDETERMINATE"
            @test s.evidence["reason"] == reason
        end
        # One malformed side is enough.
        mixed = check_terminal_permutation_invariance(net(3), net(1);
            source_line_id="l", target_line_id="l", permutation=[1, 2, 3])
        @test mixed.status == :indeterminate
        # The same holds for a linecode.
        coded = net(1)
        line = coded["line"]["l"]
        coded["linecode"] = Dict{String,Any}("lc" => Dict{String,Any}(
            k => pop!(line, k) for k in collect(keys(line)) if occursin("_series_", k)))
        line["linecode"] = "lc"
        @test BMOPFTools._kron_boundary_matrix(coded, "l")[3] == :indeterminate
    end

    # Each code below was named in the tests only in an assertion that it is
    # absent, so deleting its emitter would have left the suite green.
    @testset "positive witnesses for codes only asserted absent" begin
        @testset "I.DIV.LOAD_CV_LOW and I.DIV.BUS_UNIFORM_VMAX" begin
            net(p) = Dict{String,Any}(
                "bus" => Dict{String,Any}("b$k" => Dict{String,Any}(
                    "terminal_names" => ["a", "n"], "v_min" => [200.0], "v_max" => [vmax])
                    for (k, vmax) in enumerate((253.0, 253.0, 253.0))),
                "load" => Dict{String,Any}("l$k" => Dict{String,Any}("bus" => "b$k",
                    "terminal_map" => ["a", "n"], "configuration" => "SINGLE_PHASE",
                    "p_nom" => [p[k]], "q_nom" => [100.0 * k]) for k in 1:3))
            f = Finding[]; diversity_analysis(net([1000.0, 1010.0, 990.0]), f)
            @test has(f, "I.DIV.LOAD_CV_LOW") && has(f, "I.DIV.BUS_UNIFORM_VMAX")
            varied = net([1000.0, 2000.0, 500.0])
            varied["bus"]["b2"]["v_max"] = [250.0]
            f = Finding[]; diversity_analysis(varied, f)
            @test !has(f, "I.DIV.LOAD_CV_LOW") && !has(f, "I.DIV.BUS_UNIFORM_VMAX")
        end

        @testset "I.RED.MERGEABLE_LINES" begin
            net(; tap=false) = begin
                n = Dict{String,Any}(
                    "bus" => Dict{String,Any}(b => Dict{String,Any}("terminal_names" => ["a", "n"])
                        for b in ("b1", "b2", "b3")),
                    "linecode" => Dict{String,Any}("lc" => Dict{String,Any}(
                        "R_series_1_1" => 0.1, "R_series_2_2" => 0.1,
                        "X_series_1_1" => 0.1, "X_series_2_2" => 0.1)),
                    "line" => Dict{String,Any}(
                        "l1" => Dict{String,Any}("bus_from" => "b1", "bus_to" => "b2",
                            "terminal_map_from" => ["a", "n"], "terminal_map_to" => ["a", "n"],
                            "linecode" => "lc", "length" => 10.0),
                        "l2" => Dict{String,Any}("bus_from" => "b2", "bus_to" => "b3",
                            "terminal_map_from" => ["a", "n"], "terminal_map_to" => ["a", "n"],
                            "linecode" => "lc", "length" => 10.0)))
                # A load at the interior bus blocks the merge.
                tap && (n["load"] = Dict{String,Any}("l" => Dict{String,Any}("bus" => "b2",
                    "terminal_map" => ["a", "n"], "configuration" => "SINGLE_PHASE",
                    "p_nom" => [100.0], "q_nom" => [0.0])))
                n
            end
            f = Finding[]; redundancy_check(net(), f)
            @test has(f, "I.RED.MERGEABLE_LINES")
            f = Finding[]; redundancy_check(net(tap=true), f)
            @test !has(f, "I.RED.MERGEABLE_LINES")
        end

        @testset "E.INT.UNKNOWN_LINE_GEOMETRY" begin
            net(geometry) = Dict{String,Any}(
                "bus" => Dict{String,Any}("b" => Dict{String,Any}("terminal_names" => ["a", "n"])),
                "line_geometry" => Dict{String,Any}("known" => Dict{String,Any}()),
                "linecode" => Dict{String,Any}("lc" => Dict{String,Any}(
                    "R_series_1_1" => 0.1, "X_series_1_1" => 0.1, "line_geometry" => geometry)))
            f = Finding[]; integrity_check(net("missing"), f)
            h = only(x for x in f if x.code == "E.INT.UNKNOWN_LINE_GEOMETRY")
            @test h.component_id == "lc"
            f = Finding[]; integrity_check(net("known"), f)
            @test !has(f, "E.INT.UNKNOWN_LINE_GEOMETRY")
        end

        @testset "I.SCHEMA.VERSION_UNKNOWN" begin
            net = Dict{String,Any}("bus" => Dict{String,Any}("b" => Dict{String,Any}(
                "terminal_names" => ["a", "n"])))
            f = Finding[]; r = schema_check(net, f)
            @test has(f, "I.SCHEMA.VERSION_UNKNOWN") && r["jsonschema_ran"] == false
            versioned = parse_bmopf(joinpath(@__DIR__, "data", "schema_alias", "powerio_archive.json"))
            f = Finding[]; r = schema_check(versioned, f)
            @test !has(f, "I.SCHEMA.VERSION_UNKNOWN") && r["jsonschema_ran"]
        end

        @testset "W.SOL.INIT_LEVEL_MISMATCH" begin
            net = Dict{String,Any}("bus" => Dict{String,Any}("b" => Dict{String,Any}(
                "terminal_names" => ["a", "n"], "perfectly_grounded_terminals" => ["n"])))
            result(vm_init) = Dict{String,Any}("termination_status" => "LOCALLY_SOLVED",
                "bus" => Dict{String,Any}("b" => Dict{String,Any}(
                    "a" => Dict{String,Any}("vr" => 230.0, "vi" => 0.0, "vm" => 230.0, "va" => 0.0),
                    "n" => Dict{String,Any}("vr" => 0.0, "vi" => 0.0, "vm" => 0.0, "va" => 0.0))),
                "initialisation" => Dict{String,Any}("b" => Dict{String,Any}(
                    "a" => Dict{String,Any}("vm_init" => vm_init),
                    "n" => Dict{String,Any}("vm_init" => 0.0))))
            check(vm_init) = (f = Finding[]; r = BMOPFTools.solution_check(net, result(vm_init), f); (f, r))
            # Started at the MV level for a 230 V terminal: more than 10x off.
            f, r = check(6350.0)
            @test has(f, "W.SOL.INIT_LEVEL_MISMATCH") && r["n_init_level_mismatches"] == 1
            # Exactly 10x is not a level mismatch; it is a large error instead.
            f, r = check(2300.0)
            @test !has(f, "W.SOL.INIT_LEVEL_MISMATCH") && has(f, "W.SOL.INIT_LARGE_ERROR")
            f, r = check(230.0)
            @test !has(f, "W.SOL.INIT_LEVEL_MISMATCH") && r["n_init_level_mismatches"] == 0
        end
    end
end
