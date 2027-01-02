# test/finding_coverage_analysis_tests.jl
#
# Names every stable code from the analysis, augmentation, preflight, and
# ingest passes that no other test file references. Each code has a positive
# case (mutated network), a negative case (unmutated base), and a boundary
# case where the rule has a cheap threshold. Assertions match codes and
# structured detail, never message text.

using Test, BMOPFTools

const _FC_TM4 = ["1", "2", "3", "n"]

# Two-bus four-wire LV feeder; every neutral is perfectly grounded.
_fc_base_net() = parse_bmopf("""
{"bus":{
    "src":{"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"]},
    "b1": {"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"]}},
 "voltage_source":{"vs":{"bus":"src","terminal_map":["1","2","3"],
     "v_magnitude":[230.0,230.0,230.0],"v_angle":[0.0,-2.0944,2.0944]}},
 "linecode":{"lc":{"R_series_1_1":0.000396}},
 "line":{"l1":{"bus_from":"src","bus_to":"b1",
     "terminal_map_from":["1","2","3","n"],"terminal_map_to":["1","2","3","n"],
     "linecode":"lc","length":100.0}},
 "load":{"ld":{"bus":"b1","terminal_map":["1","2","3","n"],"configuration":"WYE",
     "p_nom":[1000.0,1000.0,1000.0],"q_nom":[0.0,0.0,0.0]}}}
""", from_string=true)

_fc_codes(findings) = [f.code for f in findings]

# Run one pass on `net` and return the findings it pushed.
function _fc_run(pass, net)
    findings = Finding[]
    pass(net, findings)
    findings
end

_fc_only(findings, code) = only(filter(f -> f.code == code, findings))

@testset "Finding coverage: analysis, augmentation, preflight, ingest" begin

    @testset "I.DIV.LOAD_IMBALANCE" begin
        code = "I.DIV.LOAD_IMBALANCE"
        # Load diversity is only assessed with at least two loads.
        net = _fc_base_net()
        net["load"]["ld2"] = deepcopy(net["load"]["ld"])
        @test code ∉ _fc_codes(_fc_run(diversity_analysis, net))

        # Spread / mean = 300 / 1000 = 0.30 > 0.20.
        net["load"]["ld"]["p_nom"] = [1150.0, 1000.0, 850.0]
        f = _fc_only(_fc_run(diversity_analysis, net), code)
        @test f.severity == INFO
        @test f.component_type == :load
        @test f.component_id == "ld"
        @test f.detail["imbalance_pct"] == 30.0

        # Boundary: spread / mean = 200 / 1000 = 0.20 is not strictly above.
        net["load"]["ld"]["p_nom"] = [1100.0, 1000.0, 900.0]
        @test code ∉ _fc_codes(_fc_run(diversity_analysis, net))
    end

    @testset "I.DIV.LINE_SYMMETRIC" begin
        code = "I.DIV.LINE_SYMMETRIC"
        net = _fc_base_net()
        line(len) = Dict{String,Any}("bus_from" => "src", "bus_to" => "b1",
            "terminal_map_from" => _FC_TM4, "terminal_map_to" => _FC_TM4,
            "linecode" => "lc", "length" => len)

        # Boundary: two lines on one linecode are below the three-line minimum.
        net["line"] = Dict{String,Any}("l1" => line(100.0), "l2" => line(100.0))
        @test code ∉ _fc_codes(_fc_run(diversity_analysis, net))

        net["line"]["l3"] = line(105.0)
        f = _fc_only(_fc_run(diversity_analysis, net), code)
        @test f.severity == INFO
        @test f.detail["linecode"] == "lc"
        @test f.detail["n_similar"] == 3

        # Three lines on one linecode with dissimilar lengths are not flagged.
        net["line"]["l2"]["length"] = 10.0
        net["line"]["l3"]["length"] = 1000.0
        @test code ∉ _fc_codes(_fc_run(diversity_analysis, net))
    end

    @testset "W.PROV.REDUNDANT_VOLTAGE_BOUNDS" begin
        code = "W.PROV.REDUNDANT_VOLTAGE_BOUNDS"
        pass = BMOPFTools._check_bus_voltage_bound_redundancy
        net = _fc_base_net()
        @test code ∉ _fc_codes(_fc_run(pass, net))

        # Phase-to-ground bounds alone are not redundant.
        net["bus"]["b1"]["v_min"] = [207.0, 207.0, 207.0]
        @test code ∉ _fc_codes(_fc_run(pass, net))

        net["bus"]["b1"]["vpn_min"] = [207.0, 207.0, 207.0]
        f = _fc_only(_fc_run(pass, net), code)
        @test f.severity == WARNING
        @test f.component_id == "b1"
        @test f.detail["neutral_terminal"] == "n"

        # With an ungrounded neutral the two bound families differ.
        net["bus"]["b1"]["perfectly_grounded_terminals"] = String[]
        @test code ∉ _fc_codes(_fc_run(pass, net))
    end

    @testset "W.PROV.I_MAX_INCOMPLETE family" begin
        pass = BMOPFTools._check_i_max_completeness
        line_code = "W.PROV.I_MAX_INCOMPLETE"
        switch_code = "W.PROV.I_MAX_INCOMPLETE_SWITCH"
        xfmr_code = "W.PROV.I_MAX_INCOMPLETE_XFMR"

        net = _fc_base_net()
        net["switch"] = Dict{String,Any}("sw" => Dict{String,Any}(
            "bus_from" => "src", "bus_to" => "b1",
            "terminal_map_from" => _FC_TM4, "terminal_map_to" => _FC_TM4,
            "i_max" => [100.0, 100.0, 100.0, 100.0]))
        net["transformer"] = Dict{String,Any}("single_phase" => Dict{String,Any}(
            "tx" => Dict{String,Any}("bus_from" => "src", "bus_to" => "b1",
                "terminal_map_from" => ["1", "2", "3"],
                "terminal_map_to" => ["1", "2", "3"],
                "i_max_from" => [10.0, 10.0, 10.0],
                "i_max_to" => [10.0, 10.0, 10.0])))

        # Boundary: one entry per conductor is complete.
        net["linecode"]["lc"]["i_max"] = [100.0, 100.0, 100.0, 100.0]
        base = _fc_codes(_fc_run(pass, net))
        @test line_code ∉ base
        @test switch_code ∉ base
        @test xfmr_code ∉ base

        # A scalar rating applies to every conductor.
        scalar = deepcopy(net)
        scalar["linecode"]["lc"]["i_max"] = 100.0
        scalar["switch"]["sw"]["i_max"] = 100.0
        @test line_code ∉ _fc_codes(_fc_run(pass, scalar))
        @test switch_code ∉ _fc_codes(_fc_run(pass, scalar))

        # One entry short: the neutral conductor is left without a limit.
        net["linecode"]["lc"]["i_max"] = [100.0, 100.0, 100.0]
        net["switch"]["sw"]["i_max"] = [100.0, 100.0, 100.0]
        net["transformer"]["single_phase"]["tx"]["i_max_to"] = [10.0, 10.0]
        findings = Finding[]
        res = pass(net, findings)
        f_line = _fc_only(findings, line_code)
        f_switch = _fc_only(findings, switch_code)
        f_xfmr = _fc_only(findings, xfmr_code)
        @test f_line.severity == WARNING
        @test f_line.detail["lines"] == ["l1"]
        @test f_switch.severity == WARNING
        @test f_switch.detail["switches"] == ["sw"]
        @test f_xfmr.severity == WARNING
        @test f_xfmr.detail["transformers"] == ["single_phase/tx"]
        @test res["n"] == 3
    end

    @testset "E.PROV.INCONSISTENT_BOUNDS" begin
        code = "E.PROV.INCONSISTENT_BOUNDS"
        pass = BMOPFTools._check_bus_voltage_bound_consistency
        net = _fc_base_net()
        @test code ∉ _fc_codes(_fc_run(pass, net))

        # Boundary: min == max is consistent.
        net["bus"]["b1"]["v_min"] = [230.0, 230.0, 230.0]
        net["bus"]["b1"]["v_max"] = [230.0, 230.0, 230.0]
        @test code ∉ _fc_codes(_fc_run(pass, net))

        net["bus"]["b1"]["v_min"] = [230.0, 231.0, 230.0]
        f = _fc_only(_fc_run(pass, net), code)
        @test f.severity == ERROR
        @test f.component_type == :bus
        @test f.component_id == "b1"
        @test length(f.detail["issues"]) == 1
    end

    @testset "I.PROV.OVERLAPPING_VOLTAGE_BOUNDS" begin
        code = "I.PROV.OVERLAPPING_VOLTAGE_BOUNDS"
        pass = BMOPFTools._check_bus_voltage_bound_overlap
        net = _fc_base_net()
        @test code ∉ _fc_codes(_fc_run(pass, net))

        # Boundary: one bound family, even with both sides set, does not overlap.
        net["bus"]["b1"]["v_min"] = [207.0, 207.0, 207.0]
        net["bus"]["b1"]["v_max"] = [253.0, 253.0, 253.0]
        @test code ∉ _fc_codes(_fc_run(pass, net))

        net["bus"]["b1"]["vneg_max"] = 5.0
        f = _fc_only(_fc_run(pass, net), code)
        @test f.severity == INFO
        @test f.component_id == "b1"
        @test f.detail["bound_types"] == ["phase-to-ground", "negative-sequence"]
    end

    @testset "W.PROV.GEOMETRY_UNCOMPILABLE" begin
        code = "W.PROV.GEOMETRY_UNCOMPILABLE"
        pass = BMOPFTools._crosscheck_geometry_linecodes
        wire(r_ac, gmr, radius) = Dict{String,Any}("kind" => "overhead",
            "r_ac" => r_ac, "gmr" => gmr, "radius" => radius)
        net = Dict{String,Any}(
            "wire_data" => Dict{String,Any}(
                "phase" => wire(0.00021, 0.006, 0.008),
                "neutral" => wire(0.00065, 0.003, 0.004)),
            "line_geometry" => Dict{String,Any}("g" => Dict{String,Any}(
                "frequency" => 50.0, "earth_resistivity" => 100.0,
                "earth_model" => "modified_carson",
                "conductors" => Any[
                    Dict{String,Any}("wire_data" => w, "x" => x, "y" => y, "terminal" => t)
                    for (w, x, y, t) in (("phase", -0.9, 10.5, "a"), ("phase", 0.2, 11.1, "b"),
                                         ("phase", 1.1, 10.0, "c"), ("neutral", 0.45, 8.8, "n"))])))
        compile_linecode(net, "g")
        @test net["linecode"]["g"]["line_geometry"] == "g"

        findings = Finding[]
        res = pass(net, findings)
        @test code ∉ _fc_codes(findings)
        @test res["n_checked"] == 1

        # The geometry now names a conductor that has no wire_data record.
        delete!(net["wire_data"], "neutral")
        findings = Finding[]
        res = pass(net, findings)
        f = _fc_only(findings, code)
        @test f.severity == WARNING
        @test f.component_type == :linecode
        @test f.component_id == "g"
        @test res["n_checked"] == 0
    end

    @testset "W.PROV.FLOATING_NEUTRAL and I.PROV.KRON_REDUCIBLE" begin
        warn_code = "W.PROV.FLOATING_NEUTRAL"
        err_code = "E.PROV.FLOATING_NEUTRAL"
        kron_code = "I.PROV.KRON_REDUCIBLE"
        pass = BMOPFTools._grounding_analysis

        # Base: every neutral is perfectly grounded and a line carries it.
        net = _fc_base_net()
        base = _fc_run(pass, net)
        f = _fc_only(base, kron_code)
        @test f.severity == INFO
        @test f.component_type == :network
        @test warn_code ∉ _fc_codes(base)
        @test err_code ∉ _fc_codes(base)

        # One bus without perfect grounding: still referenced through the
        # line, but Kron reduction is no longer exact.
        partial = _fc_base_net()
        partial["bus"]["b1"]["perfectly_grounded_terminals"] = String[]
        codes = _fc_codes(_fc_run(pass, partial))
        @test kron_code ∉ codes
        @test warn_code ∉ codes

        # All perfectly grounded but no branch carries the neutral.
        no_branch = _fc_base_net()
        no_branch["line"]["l1"]["terminal_map_from"] = ["1", "2", "3"]
        no_branch["line"]["l1"]["terminal_map_to"] = ["1", "2", "3"]
        @test kron_code ∉ _fc_codes(_fc_run(pass, no_branch))

        # No grounding anywhere, no shunt component on the neutral and no source to
        # hold it: the floating section is the WARNING variant.
        unused = _fc_base_net()
        delete!(unused, "voltage_source")
        for b in values(unused["bus"])
            b["perfectly_grounded_terminals"] = String[]
        end
        unused["load"]["ld"]["terminal_map"] = ["1", "2", "3"]
        unused["load"]["ld"]["configuration"] = "DELTA"
        findings = Finding[]
        res = pass(unused, findings)
        f = _fc_only(findings, warn_code)
        @test f.severity == WARNING
        @test f.detail["used"] == false
        @test f.detail["buses"] == ["b1", "src"]
        @test err_code ∉ _fc_codes(findings)
        @test kron_code ∉ _fc_codes(findings)
        @test res["n_floating"] == 1

        # The same section with a load on the neutral is the ERROR variant.
        used = deepcopy(unused)
        used["load"]["ld"]["terminal_map"] = _FC_TM4
        used["load"]["ld"]["configuration"] = "WYE"
        codes = _fc_codes(_fc_run(pass, used))
        @test err_code in codes
        @test warn_code ∉ codes
    end

    @testset "W.DER.NO_CANDIDATES and W.DER.OVERSUPPLY" begin
        none_code = "W.DER.NO_CANDIDATES"
        over_code = "W.DER.OVERSUPPLY"
        net = _fc_base_net()

        _, mf = add_generators(net)
        codes = _fc_codes(mf.findings_after)
        @test "I.DER.PLACED" in codes
        @test none_code ∉ codes
        @test over_code ∉ codes

        # No load bus passes the filter.
        _, mf = add_generators(net; recipe=GeneratorRecipe(min_local_load_va=1e9))
        f = _fc_only(mf.findings_after, none_code)
        @test f.severity == WARNING
        @test f.detail["strategy"] == "load_following"
        @test over_code ∉ _fc_codes(mf.findings_after)

        # Generation at 200% of load.
        _, mf = add_generators(net; recipe=GeneratorRecipe(der_p_fraction=2.0))
        f = _fc_only(mf.findings_after, over_code)
        @test f.severity == WARNING
        @test f.detail["generation_load_ratio"] ≈ 2.0

        # Boundary: a ratio of exactly 1.5 is not strictly above the threshold.
        _, mf = add_generators(net; recipe=GeneratorRecipe(der_p_fraction=1.5))
        placed = _fc_only(mf.findings_after, "I.DER.PLACED")
        @test placed.detail["generation_load_ratio"] == 1.5
        @test over_code ∉ _fc_codes(mf.findings_after)
    end

    @testset "W.IBR.OVERSUPPLY" begin
        code = "W.IBR.OVERSUPPLY"
        net = _fc_base_net()

        _, mf = add_ibrs(net)
        @test "I.IBR.PLACED" in _fc_codes(mf.findings_after)
        @test code ∉ _fc_codes(mf.findings_after)

        _, mf = add_ibrs(net; recipe=IBRRecipe(s_fraction=2.0))
        f = _fc_only(mf.findings_after, code)
        @test f.severity == WARNING
        @test f.component_type == :ibr
        @test f.detail["rating_load_ratio"] ≈ 2.0

        # Boundary: a ratio of exactly 1.5 is not strictly above the threshold.
        _, mf = add_ibrs(net; recipe=IBRRecipe(s_fraction=1.5))
        placed = _fc_only(mf.findings_after, "I.IBR.PLACED")
        @test placed.detail["rating_load_ratio"] == 1.5
        @test code ∉ _fc_codes(mf.findings_after)
    end

    @testset "W.REDUND.ZERO_LOAD (fix_case manifest rule)" begin
        rule = "W.REDUND.ZERO_LOAD"
        recipe = FixRecipe(apply_largest_component=false, apply_simplify_network=false,
                           apply_source_bus_bounds=false,
                           apply_remove_earthed_ideal_conductors=false)
        net = _fc_base_net()
        fixed, mf = fix_case(net; recipe=recipe)
        @test rule ∉ [e.rule for e in mf.entries]
        @test haskey(fixed["load"], "ld")

        # Zero active power with nonzero reactive power is not inert.
        net["load"]["ld"]["p_nom"] = [0.0, 0.0, 0.0]
        net["load"]["ld"]["q_nom"] = [0.0, 10.0, 0.0]
        fixed, mf = fix_case(net; recipe=recipe)
        @test rule ∉ [e.rule for e in mf.entries]
        @test haskey(fixed["load"], "ld")

        net["load"]["ld"]["q_nom"] = [0.0, 0.0, 0.0]
        fixed, mf = fix_case(net; recipe=recipe)
        entry = only(filter(e -> e.rule == rule, mf.entries))
        @test entry.component_type == :load
        @test entry.component_id == "ld"
        @test entry.new_value === nothing
        @test !haskey(fixed["load"], "ld")
        @test haskey(net["load"], "ld")     # input is not mutated

        # The pass is switchable.
        off = FixRecipe(apply_largest_component=false, apply_simplify_network=false,
                        apply_source_bus_bounds=false,
                        apply_remove_earthed_ideal_conductors=false,
                        apply_remove_zero_loads=false)
        fixed, mf = fix_case(net; recipe=off)
        @test rule ∉ [e.rule for e in mf.entries]
        @test haskey(fixed["load"], "ld")
    end

    @testset "E.PRE.PBOUND_CONFLICT" begin
        code = "E.PRE.PBOUND_CONFLICT"
        net = _fc_base_net()
        net["generator"] = Dict{String,Any}("g" => Dict{String,Any}(
            "bus" => "b1", "terminal_map" => _FC_TM4, "configuration" => "WYE",
            "p_min" => [0.0, 0.0, 0.0], "p_max" => [500.0, 500.0, 500.0],
            "q_min" => [-100.0, -100.0, -100.0], "q_max" => [100.0, 100.0, 100.0]))
        @test code ∉ _fc_codes(_fc_run(infeasibility_preflight, net))

        # Boundary: p_min == p_max is a fixed dispatch, not a conflict.
        net["generator"]["g"]["p_min"] = [500.0, 500.0, 500.0]
        @test code ∉ _fc_codes(_fc_run(infeasibility_preflight, net))

        net["generator"]["g"]["p_min"] = [500.0, 501.0, 500.0]
        findings = _fc_run(infeasibility_preflight, net)
        f = _fc_only(findings, code)
        @test f.severity == ERROR
        @test f.component_type == :generator
        @test f.component_id == "g"
        @test f.detail["p_min"] == [500.0, 501.0, 500.0]
        @test "E.PRE.QBOUND_CONFLICT" ∉ _fc_codes(findings)
    end

    @testset "W.PRE.SOURCE_VOLTAGE_OOB" begin
        code = "W.PRE.SOURCE_VOLTAGE_OOB"
        net = _fc_base_net()
        @test code ∉ _fc_codes(_fc_run(infeasibility_preflight, net))

        # Boundary: a setpoint equal to the bound is inside it.
        net["bus"]["src"]["v_min"] = [207.0, 207.0, 207.0]
        net["bus"]["src"]["v_max"] = [230.0, 230.0, 230.0]
        @test code ∉ _fc_codes(_fc_run(infeasibility_preflight, net))

        # Phase 2 is pinned above v_max.
        net["bus"]["src"]["v_max"] = [230.0, 229.0, 230.0]
        f = _fc_only(_fc_run(infeasibility_preflight, net), code)
        @test f.severity == WARNING
        @test f.component_type == :voltage_source
        @test f.component_id == "vs"
        @test f.detail["phase"] == 2
        @test f.detail["bus"] == "src"

        # Phase 1 is pinned below v_min.
        net["bus"]["src"]["v_max"] = [230.0, 230.0, 230.0]
        net["bus"]["src"]["v_min"] = [231.0, 207.0, 207.0]
        f = _fc_only(_fc_run(infeasibility_preflight, net), code)
        @test f.detail["phase"] == 1
    end

    @testset "W.MIGRATE.FIELD_RENAMES (migration note)" begin
        code = "W.MIGRATE.FIELD_RENAMES"
        note_codes(net) = [n["code"] for n in
            get(get(net, "_meta", Dict{String,Any}()), "migration_notes", Any[])]
        xfmr(v_from_key, v_to_key) = """
        {"bus":{
            "mv":{"terminal_names":["a","b","c","n"],"perfectly_grounded_terminals":["n"]},
            "lv":{"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"]}},
         "voltage_source":{"vs":{"bus":"mv","terminal_map":["a","b","c"],
             "v_magnitude":[6350.0,6350.0,6350.0],"v_angle":[0.0,-2.0944,2.0944]}},
         "transformer":{"single_phase":{"tx":{"bus_from":"mv","bus_to":"lv",
             "terminal_map_from":["a","b","c"],"terminal_map_to":["1","2","3"],
             "s_rating":100000.0,"$v_from_key":11000.0,"$v_to_key":400.0,
             "r_series_from":1.0,"r_series_to":0.01,
             "x_series_from":5.0,"x_series_to":0.05}}}}
        """

        current = parse_bmopf(xfmr("v_nom_from", "v_nom_to"), from_string=true)
        @test code ∉ note_codes(current)

        legacy = parse_bmopf(xfmr("v_ref_from", "v_ref_to"), from_string=true)
        @test count(==(code), note_codes(legacy)) == 1
        tx = legacy["transformer"]["single_phase"]["tx"]
        @test tx["v_nom_from"] == 11000.0
        @test tx["v_nom_to"] == 400.0
        @test !haskey(tx, "v_ref_from")
        @test !haskey(tx, "v_ref_to")

        # A legacy key next to its current spelling is left alone.
        both = Dict{String,Any}("capacitor" => Dict{String,Any}(
            "c" => Dict{String,Any}("v_rated" => 400.0, "v_nom" => 415.0)))
        BMOPFTools._migrate_field_renames!(both)
        @test code ∉ note_codes(both)
        @test both["capacitor"]["c"]["v_nom"] == 415.0

        only_old = Dict{String,Any}("capacitor" => Dict{String,Any}(
            "c" => Dict{String,Any}("v_rated" => 400.0)))
        BMOPFTools._migrate_field_renames!(only_old)
        @test note_codes(only_old) == [code]
        @test only_old["capacitor"]["c"]["v_nom"] == 400.0
    end

    @testset "W.PROV.POWERIO_UNCODED" begin
        code = "W.PROV.POWERIO_UNCODED"

        # A coded line keeps powerio's own code.
        coded = BMOPFTools._powerio_diagnostic_records(
            ["EMIT.BMOPF.FIELD_DROPPED: load ld1: `kv` dropped"])
        @test code ∉ [r["code"] for r in coded]
        @test code ∉ _fc_codes(powerio_findings(coded))

        # A line with no code prefix, and one whose prefix is not a code.
        for line in ("bare text", "no code here: text")
            recs = BMOPFTools._powerio_diagnostic_records([line])
            @test only(recs)["code"] == code
            f = only(powerio_findings(recs))
            @test f.code == code
            @test f.severity == WARNING
            @test f.section == :provenance
            @test f.detail["count"] == 1
        end

        # A stored record that lost its code reads back under the same code.
        f = only(powerio_findings([Dict{String,Any}("message" => "m")]))
        @test f.code == code
        @test f.severity == WARNING

        # The network entry point reads the records under `_meta`.
        net = _fc_base_net()
        @test isempty(powerio_findings(net))
        get!(net, "_meta", Dict{String,Any}())["powerio_diagnostics"] =
            BMOPFTools._powerio_diagnostic_records(["bare text"])
        @test _fc_codes(powerio_findings(net)) == [code]
    end
end
