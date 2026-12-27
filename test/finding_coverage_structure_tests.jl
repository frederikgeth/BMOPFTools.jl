using Test, BMOPFTools

# Positive, negative, and boundary coverage for Finding codes emitted by the
# integrity, redundancy, spec-conformance, benchmark-readiness, and schema
# passes. Assertions match Finding codes and structured detail, never messages.

@testset "Finding coverage: integrity, redundancy, spec conformance, schema" begin

    # Three-bus AC feeder with two dispatchable generators two hops apart, one
    # shunt, Volt-var and Volt-watt profiles, and an MVDC tie between two
    # converter stations.
    base_net() = parse_bmopf("""
    {"bus":{
        "f1":{"terminal_names":["a","n"],"perfectly_grounded_terminals":["n"],
              "v_min":[220.0],"v_max":[245.0]},
        "f2":{"terminal_names":["a","n"],"perfectly_grounded_terminals":["n"],
              "v_min":[220.0],"v_max":[245.0]},
        "f3":{"terminal_names":["a","n"],"perfectly_grounded_terminals":["n"],
              "v_min":[220.0],"v_max":[245.0]}},
     "voltage_source":{
        "s1":{"bus":"f1","terminal_map":["a","n"],"v_magnitude":[230.0,0.0],
              "v_angle":[0.0,0.0],"cost":[1.0]}},
     "linecode":{"lc":{"R_series_1_1":0.01,"X_series_1_1":0.02}},
     "line":{
        "l1":{"bus_from":"f1","bus_to":"f2","terminal_map_from":["a"],
              "terminal_map_to":["a"],"linecode":"lc","length":1.0},
        "l2":{"bus_from":"f2","bus_to":"f3","terminal_map_from":["a"],
              "terminal_map_to":["a"],"linecode":"lc","length":1.0}},
     "shunt":{"sh":{"bus":"f2","terminal_map":["a"],"G_1_1":0.001,"B_1_1":0.0}},
     "load":{
        "L2":{"bus":"f2","terminal_map":["a","n"],"configuration":"SINGLE_PHASE",
              "p_nom":[5000.0],"q_nom":[100.0]}},
     "generator":{
        "g1":{"bus":"f1","terminal_map":["a","n"],"configuration":"SINGLE_PHASE",
              "p_min":[0.0],"p_max":[1000.0],"q_min":[-500.0],"q_max":[500.0],
              "cost":[2.0]},
        "g3":{"bus":"f3","terminal_map":["a","n"],"configuration":"SINGLE_PHASE",
              "p_min":[0.0],"p_max":[1000.0],"q_min":[-500.0],"q_max":[500.0],
              "cost":[3.0]}},
     "control_profile":{
        "vv":{"volt_var":{
            "voltage_reference":"PN_PER_PHASE",
            "breakpoints":[207.0,220.0,240.0,258.0],"q_limits":[-0.60,0.44],
            "q_unit":"VA_FRACTION","q_ref":"VAR_MAX"}},
        "vw":{"volt_watt":{
            "voltage_reference":"PN_PER_PHASE",
            "breakpoints":[253.0,260.0],"p_limits":[0.20,1.00],
            "p_unit":"VA_FRACTION","p_ref":"S_MAX"}}},
     "ibr":{
        "vsc1":{"bus":"f1","terminal_map":["a","n"],"topology":"SINGLE_PHASE",
                "prime_mover":"GENERIC","s_max":[8000.0],
                "dc_bus":"dcA","dc_terminal_map":["p","m"],
                "dc_control":"V","dc_v_set":850.0},
        "vsc2":{"bus":"f3","terminal_map":["a","n"],"topology":"SINGLE_PHASE",
                "prime_mover":"GENERIC","s_max":[8000.0],
                "dc_bus":"dcB","dc_terminal_map":["p","m"]}},
     "dc_bus":{
        "dcA":{"terminal_names":["p","m"],
               "pole":{"p":"POSITIVE","m":"METALLIC_RETURN"},
               "v_dc_min":[700.0,0.0],"v_dc_max":[900.0,0.0]},
        "dcB":{"terminal_names":["p","m"],
               "pole":{"p":"POSITIVE","m":"METALLIC_RETURN"},
               "v_dc_min":[700.0,0.0],"v_dc_max":[900.0,0.0]}},
     "dc_branch":{
        "tie":{"dc_bus_from":"dcA","dc_bus_to":"dcB",
               "terminal_map_from":["p","m"],"terminal_map_to":["p","m"],
               "r":[0.5,0.0]}},
     "dc_grounding":{"gA":{"dc_bus":"dcA","terminal":"m","r":0.0}}}
    """; from_string=true)

    # Run one pass on a mutated copy of the base network.
    function run_pass(pass, mutate! = identity; net = base_net())
        mutate!(net)
        findings = Finding[]
        pass(net, findings)
        findings
    end
    emitted(findings, code) = any(f -> f.code == code, findings)
    hits(findings, code) = filter(f -> f.code == code, findings)

    @testset "base network emits none of the covered codes" begin
        covered = Dict(
            integrity_check => ["E.INT.UNKNOWN_DC_TERMINAL", "E.INT.DC_DROOP_COEFFICIENT",
                "E.INT.VOLT_VAR_BREAKPOINTS", "W.INT.VOLT_VAR_QLIMITS",
                "E.INT.VOLT_WATT_SHAPE", "E.INT.VOLT_WATT_BREAKPOINTS"],
            redundancy_check => ["W.RED.DC_BRANCH_SELF_LOOP",
                "I.RED.DC_PARALLEL_BRANCHES", "W.RED.DC_REDUNDANT_GROUNDING",
                "W.RED.ZERO_LOADS", "I.RED.ZERO_SHUNTS", "I.RED.UNUSED_LINECODES",
                "I.RED.DUPLICATE_LINECODES"],
            spec_conformance_check => ["W.SPEC.INV_PRIME_MOVER",
                "E.SPEC.DUPLICATE_DC_TERMINAL", "E.SPEC.DC_BRANCH_ARITY",
                "E.SPEC.DC_BRANCH_R_DIM", "E.SPEC.DC_PORT_MISSING_MAP",
                "E.SPEC.DC_PORT_ARITY"],
            benchmark_readiness_check => ["W.BENCH.GEN_NO_DOF",
                "W.BENCH.GEN_ZERO_COST", "W.BENCH.GEN_DEGENERATE_COST",
                "I.BENCH.LOAD_ZERO_PNOM"],
        )
        for (pass, codes) in covered
            findings = run_pass(pass)
            for code in codes
                @test !emitted(findings, code)
            end
        end
    end

    @testset "E.INT.UNKNOWN_DC_TERMINAL" begin
        f = run_pass(integrity_check,
            n -> n["ibr"]["vsc1"]["dc_terminal_map"] = ["p", "x"])
        h = only(hits(f, "E.INT.UNKNOWN_DC_TERMINAL"))
        @test h.component_type == :ibr
        @test h.component_id == "vsc1"
        @test h.detail["dc_bus"] == "dcA"
        @test h.detail["terminals"] == ["x"]

        # Branch ends and groundings resolve against their own dc_bus.
        f = run_pass(integrity_check,
            n -> n["dc_branch"]["tie"]["terminal_map_to"] = ["p", "x"])
        h = only(hits(f, "E.INT.UNKNOWN_DC_TERMINAL"))
        @test h.component_type == :dc_branch
        @test h.detail["dc_bus"] == "dcB"

        f = run_pass(integrity_check,
            n -> n["dc_grounding"]["gA"]["terminal"] = "x")
        @test only(hits(f, "E.INT.UNKNOWN_DC_TERMINAL")).component_type == :dc_grounding
    end

    @testset "Volt-var droop profile" begin
        vv!(key, val) = n -> n["control_profile"]["vv"]["volt_var"][key] = val

        f = run_pass(integrity_check, vv!("breakpoints", [207.0, 240.0, 220.0, 258.0]))
        h = only(hits(f, "E.INT.VOLT_VAR_BREAKPOINTS"))
        @test h.component_type == :control_profile
        @test h.component_id == "vv"
        # Boundary: equal neighbors are not strictly increasing.
        f = run_pass(integrity_check, vv!("breakpoints", [207.0, 220.0, 220.0, 258.0]))
        @test emitted(f, "E.INT.VOLT_VAR_BREAKPOINTS")

        f = run_pass(integrity_check, vv!("q_limits", [0.10, 0.44]))
        h = only(hits(f, "W.INT.VOLT_VAR_QLIMITS"))
        @test h.severity == BMOPFTools.WARNING
        @test h.component_id == "vv"
        @test h.detail["q_absorb"] == 0.10
        @test h.detail["q_inject"] == 0.44
        @test h.detail["rising_segments"] == ["high_voltage"]
        f = run_pass(integrity_check, vv!("q_limits", [-0.60, -0.10]))
        h = only(hits(f, "W.INT.VOLT_VAR_QLIMITS"))
        @test h.detail["rising_segments"] == ["low_voltage"]
        # Reversed entries: both sloped segments rise with the voltage.
        f = run_pass(integrity_check, vv!("q_limits", [0.44, -0.60]))
        h = only(hits(f, "W.INT.VOLT_VAR_QLIMITS"))
        @test h.detail["rising_segments"] == ["low_voltage", "high_voltage"]
        @test BMOPFTools.JSON3.read(BMOPFTools.JSON3.write(h.detail)).rising_segments ==
              ["low_voltage", "high_voltage"]
        # Boundary: zero satisfies both the absorb and the inject bound.
        f = run_pass(integrity_check, vv!("q_limits", [0.0, 0.0]))
        @test !emitted(f, "W.INT.VOLT_VAR_QLIMITS")

        # A malformed shape suppresses the per-entry checks.
        f = run_pass(integrity_check, vv!("breakpoints", [240.0, 220.0, 207.0]))
        @test !emitted(f, "E.INT.VOLT_VAR_BREAKPOINTS")
    end

    @testset "Volt-watt droop profile" begin
        vw!(key, val) = n -> n["control_profile"]["vw"]["volt_watt"][key] = val

        f = run_pass(integrity_check, vw!("breakpoints", [253.0, 256.0, 260.0]))
        h = only(hits(f, "E.INT.VOLT_WATT_SHAPE"))
        @test h.component_type == :control_profile
        @test h.component_id == "vw"
        f = run_pass(integrity_check, vw!("p_limits", [1.00]))
        @test emitted(f, "E.INT.VOLT_WATT_SHAPE")
        f = run_pass(integrity_check,
            n -> delete!(n["control_profile"]["vw"]["volt_watt"], "p_limits"))
        @test emitted(f, "E.INT.VOLT_WATT_SHAPE")

        f = run_pass(integrity_check, vw!("breakpoints", [260.0, 253.0]))
        h = only(hits(f, "E.INT.VOLT_WATT_BREAKPOINTS"))
        @test h.component_id == "vw"
        @test !emitted(f, "E.INT.VOLT_WATT_SHAPE")
        # Boundary: equal breakpoints are not strictly increasing.
        f = run_pass(integrity_check, vw!("breakpoints", [253.0, 253.0]))
        @test emitted(f, "E.INT.VOLT_WATT_BREAKPOINTS")
        # A malformed shape suppresses the monotonicity check.
        f = run_pass(integrity_check, vw!("breakpoints", [260.0, 256.0, 253.0]))
        @test !emitted(f, "E.INT.VOLT_WATT_BREAKPOINTS")
    end

    @testset "DC droop coefficient" begin
        code = "E.INT.DC_DROOP_COEFFICIENT"
        droop!(k...) = n -> begin
            n["ibr"]["vsc2"]["dc_control"] = "droop"
            isempty(k) || (n["ibr"]["vsc2"]["dc_droop"] = only(k))
        end

        h = only(hits(run_pass(integrity_check, droop!()), code))
        @test h.severity == BMOPFTools.ERROR
        @test h.component_type == :ibr
        @test h.component_id == "vsc2"
        @test h.detail["dc_droop"] === nothing
        @test BMOPFTools.JSON3.read(BMOPFTools.JSON3.write(h.detail)).dc_droop === nothing
        # Boundary: the schema accepts zero, the droop law does not.
        for k in (0, 0.0, -0.001, Inf, NaN)
            h = only(hits(run_pass(integrity_check, droop!(k)), code))
            @test h.detail["dc_droop"] === k
        end
        for k in (1.0e-6, 0.001, 1)
            @test !emitted(run_pass(integrity_check, droop!(k)), code)
        end
        # The coefficient is read only by a droop converter with a DC port.
        @test !emitted(run_pass(integrity_check,
            n -> n["ibr"]["vsc2"]["dc_droop"] = 0.0), code)
        @test !emitted(run_pass(integrity_check,
            n -> (droop!()(n); delete!(n["ibr"]["vsc2"], "dc_bus"))), code)
    end

    @testset "DC redundancies" begin
        f = run_pass(redundancy_check,
            n -> n["dc_branch"]["tie"]["dc_bus_to"] = "dcA")
        h = only(hits(f, "W.RED.DC_BRANCH_SELF_LOOP"))
        @test h.component_type == :dc_branch
        @test h.component_id == "tie"
        # A self-loop is not also reported as a parallel branch.
        @test !emitted(f, "I.RED.DC_PARALLEL_BRANCHES")

        # The endpoint pair is unordered, so a reversed twin is parallel.
        f = run_pass(redundancy_check, n -> begin
            twin = deepcopy(n["dc_branch"]["tie"])
            twin["dc_bus_from"] = "dcB"
            twin["dc_bus_to"] = "dcA"
            n["dc_branch"]["tie2"] = twin
        end)
        h = only(hits(f, "I.RED.DC_PARALLEL_BRANCHES"))
        @test Set([h.component_id, h.detail["other"]]) == Set(["tie", "tie2"])

        f = run_pass(redundancy_check,
            n -> n["dc_bus"]["dcA"]["perfectly_grounded_terminals"] = ["m"])
        h = only(hits(f, "W.RED.DC_REDUNDANT_GROUNDING"))
        @test h.component_type == :dc_grounding
        @test h.component_id == "gA"
        # Boundary: perfect grounding of the other terminal is not redundant.
        f = run_pass(redundancy_check,
            n -> n["dc_bus"]["dcA"]["perfectly_grounded_terminals"] = ["p"])
        @test !emitted(f, "W.RED.DC_REDUNDANT_GROUNDING")
    end

    @testset "W.RED.ZERO_LOADS and I.BENCH.LOAD_ZERO_PNOM" begin
        zero_pq!(n) = (n["load"]["L2"]["p_nom"] = [0.0]; n["load"]["L2"]["q_nom"] = [0.0])
        zero_p!(n) = (n["load"]["L2"]["p_nom"] = [0.0])

        h = only(hits(run_pass(redundancy_check, zero_pq!), "W.RED.ZERO_LOADS"))
        @test h.detail["loads"] == ["L2"]
        h = only(hits(run_pass(benchmark_readiness_check, zero_pq!),
                      "I.BENCH.LOAD_ZERO_PNOM"))
        @test h.detail["loads"] == ["L2"]

        # Boundary: a purely reactive load is not inert, but has zero p_nom.
        @test !emitted(run_pass(redundancy_check, zero_p!), "W.RED.ZERO_LOADS")
        @test emitted(run_pass(benchmark_readiness_check, zero_p!),
                      "I.BENCH.LOAD_ZERO_PNOM")
    end

    @testset "I.RED.ZERO_SHUNTS" begin
        f = run_pass(redundancy_check, n -> n["shunt"]["sh"]["G_1_1"] = 0.0)
        h = only(hits(f, "I.RED.ZERO_SHUNTS"))
        @test h.detail["shunts"] == ["sh"]
        # Boundary: one nonzero susceptance entry keeps the shunt active.
        f = run_pass(redundancy_check, n -> begin
            n["shunt"]["sh"]["G_1_1"] = 0.0
            n["shunt"]["sh"]["B_1_1"] = 1e-6
        end)
        @test !emitted(f, "I.RED.ZERO_SHUNTS")
    end

    @testset "Linecode redundancies" begin
        add_lc!(r, x) = n -> n["linecode"]["spare"] =
            Dict{String,Any}("R_series_1_1" => r, "X_series_1_1" => x)

        f = run_pass(redundancy_check, add_lc!(0.05, 0.06))
        h = only(hits(f, "I.RED.UNUSED_LINECODES"))
        @test h.detail["linecodes"] == ["spare"]
        @test !emitted(f, "I.RED.DUPLICATE_LINECODES")

        f = run_pass(redundancy_check, add_lc!(0.01, 0.02))
        h = only(hits(f, "I.RED.DUPLICATE_LINECODES"))
        @test h.detail["n_groups"] == 1
        @test sort(only(h.detail["groups"])) == ["lc", "spare"]
        # Boundary: a differing reactance breaks the fingerprint match.
        f = run_pass(redundancy_check, add_lc!(0.01, 0.021))
        @test !emitted(f, "I.RED.DUPLICATE_LINECODES")
        # A linecode without the fingerprint fields is never a duplicate.
        f = run_pass(redundancy_check,
            n -> n["linecode"]["spare"] = Dict{String,Any}())
        @test !emitted(f, "I.RED.DUPLICATE_LINECODES")
        @test emitted(f, "I.RED.UNUSED_LINECODES")
    end

    @testset "W.SPEC.INV_PRIME_MOVER" begin
        f = run_pass(spec_conformance_check,
            n -> n["ibr"]["vsc1"]["prime_mover"] = "WIND")
        h = only(hits(f, "W.SPEC.INV_PRIME_MOVER"))
        @test h.component_type == :ibr
        @test h.component_id == "vsc1"
        for pm in ("PV", "BATTERY", "STATCOM", "DSTATCOM")
            f = run_pass(spec_conformance_check,
                n -> n["ibr"]["vsc1"]["prime_mover"] = pm)
            @test !emitted(f, "W.SPEC.INV_PRIME_MOVER")
        end
    end

    @testset "Benchmark generator degeneracy screens" begin
        f = run_pass(benchmark_readiness_check,
            n -> n["generator"]["g1"]["p_min"] = [1000.0])
        h = only(hits(f, "W.BENCH.GEN_NO_DOF"))
        @test h.detail["generators"] == ["g1"]

        f = run_pass(benchmark_readiness_check,
            n -> n["generator"]["g1"]["cost"] = [0.0])
        h = only(hits(f, "W.BENCH.GEN_ZERO_COST"))
        @test h.detail["generators"] == ["g1"]
        # Boundary: a fixed-output generator is excluded from the cost screen.
        f = run_pass(benchmark_readiness_check, n -> begin
            n["generator"]["g1"]["cost"] = [0.0]
            n["generator"]["g1"]["p_min"] = [1000.0]
        end)
        @test !emitted(f, "W.BENCH.GEN_ZERO_COST")
        @test emitted(f, "W.BENCH.GEN_NO_DOF")

        # Boundary: equal costs two hops apart are not flagged.
        f = run_pass(benchmark_readiness_check,
            n -> n["generator"]["g3"]["cost"] = [2.0])
        @test !emitted(f, "W.BENCH.GEN_DEGENERATE_COST")
        # One hop apart.
        f = run_pass(benchmark_readiness_check, n -> begin
            n["generator"]["g3"]["cost"] = [2.0]
            n["generator"]["g3"]["bus"] = "f2"
        end)
        h = only(hits(f, "W.BENCH.GEN_DEGENERATE_COST"))
        @test Set(only(h.detail["pairs"])) == Set(["g1", "g3"])
        # Same bus.
        f = run_pass(benchmark_readiness_check, n -> begin
            n["generator"]["g3"]["cost"] = [2.0]
            n["generator"]["g3"]["bus"] = "f1"
        end)
        @test emitted(f, "W.BENCH.GEN_DEGENERATE_COST")
        # Different costs on the same bus are distinguishable.
        f = run_pass(benchmark_readiness_check,
            n -> n["generator"]["g3"]["bus"] = "f1")
        @test !emitted(f, "W.BENCH.GEN_DEGENERATE_COST")
    end

    @testset "DC structural conformance" begin
        f = run_pass(spec_conformance_check,
            n -> n["ibr"]["vsc1"]["dc_terminal_map"] = ["p", "p"])
        h = only(hits(f, "E.SPEC.DUPLICATE_DC_TERMINAL"))
        @test h.component_type == :ibr
        @test h.component_id == "vsc1"
        @test h.detail["duplicates"] == ["p"]
        f = run_pass(spec_conformance_check,
            n -> n["dc_branch"]["tie"]["terminal_map_from"] = ["m", "m"])
        h = only(hits(f, "E.SPEC.DUPLICATE_DC_TERMINAL"))
        @test h.component_type == :dc_branch
        @test h.detail["terminal_map"] == ["m", "m"]

        f = run_pass(spec_conformance_check,
            n -> n["dc_branch"]["tie"]["terminal_map_to"] = ["p"])
        h = only(hits(f, "E.SPEC.DC_BRANCH_ARITY"))
        @test h.component_id == "tie"
        @test h.detail["from"] == 2
        @test h.detail["to"] == 1
        # The resistance dimension is only checked once the maps agree.
        @test !emitted(f, "E.SPEC.DC_BRANCH_R_DIM")

        f = run_pass(spec_conformance_check,
            n -> n["dc_branch"]["tie"]["r"] = [0.5])
        h = only(hits(f, "E.SPEC.DC_BRANCH_R_DIM"))
        @test h.component_id == "tie"
        @test h.detail["r_len"] == 1
        @test h.detail["conductors"] == 2
        # A scalar r counts as one entry; an absent r is not a dimension error.
        f = run_pass(spec_conformance_check,
            n -> n["dc_branch"]["tie"]["r"] = 0.5)
        @test emitted(f, "E.SPEC.DC_BRANCH_R_DIM")
        f = run_pass(spec_conformance_check,
            n -> delete!(n["dc_branch"]["tie"], "r"))
        @test !emitted(f, "E.SPEC.DC_BRANCH_R_DIM")

        f = run_pass(spec_conformance_check,
            n -> delete!(n["ibr"]["vsc1"], "dc_terminal_map"))
        h = only(hits(f, "E.SPEC.DC_PORT_MISSING_MAP"))
        @test h.component_id == "vsc1"
        @test h.detail["dc_bus"] == "dcA"
        # An IBR without a DC port needs no DC terminal map.
        f = run_pass(spec_conformance_check, n -> begin
            delete!(n["ibr"]["vsc1"], "dc_terminal_map")
            delete!(n["ibr"]["vsc1"], "dc_bus")
        end)
        @test !emitted(f, "E.SPEC.DC_PORT_MISSING_MAP")

        # Boundary: the base port spans exactly the two wires of dcA.
        f = run_pass(spec_conformance_check,
            n -> n["ibr"]["vsc1"]["dc_terminal_map"] = ["p", "m", "x"])
        h = only(hits(f, "E.SPEC.DC_PORT_ARITY"))
        @test h.component_id == "vsc1"
        @test h.detail["port"] == 3
        @test h.detail["wires"] == 2
        f = run_pass(spec_conformance_check,
            n -> n["ibr"]["vsc1"]["dc_terminal_map"] = ["p"])
        @test !emitted(f, "E.SPEC.DC_PORT_ARITY")
    end

    @testset "JSON Schema issue classification" begin
        # Structural validation needs a meta.\$schema URI with a bundled schema.
        fixture = joinpath(@__DIR__, "data", "schema_alias", "powerio_archive.json")
        schema_net() = parse_bmopf(fixture)
        function run_schema(mutate! = identity)
            net = schema_net()
            mutate!(net)
            findings = Finding[]
            result = schema_check(net, findings)
            @test result["jsonschema_ran"]
            findings, result
        end

        f, r = run_schema()
        @test r["jsonschema_valid"]
        for code in ("E.SCHEMA.TYPE", "E.SCHEMA.ENUM", "E.SCHEMA.RANGE",
                     "E.SCHEMA.OTHER", "I.SCHEMA.META_LICENSE_URI",
                     "W.SCHEMA.META_SOURCE_URL")
            @test !emitted(f, code)
        end

        f, r = run_schema(n -> n["load"]["l"]["p_nom"] = "100")
        h = only(hits(f, "E.SCHEMA.TYPE"))
        @test !r["jsonschema_valid"]
        @test h.detail["reason"] == "type"
        @test h.detail["path"] == "[load][l][p_nom]"

        f, r = run_schema(n -> n["load"]["l"]["configuration"] = "STAR")
        h = only(hits(f, "E.SCHEMA.ENUM"))
        @test !r["jsonschema_valid"]
        @test h.detail["reason"] == "enum"
        @test h.detail["path"] == "[load][l][configuration]"

        f, r = run_schema(n -> n["meta"]["frequency"] = 0)
        h = only(hits(f, "E.SCHEMA.RANGE"))
        @test !r["jsonschema_valid"]
        @test h.detail["reason"] == "exclusiveMinimum"
        @test h.detail["path"] == "[meta][frequency]"
        # Boundary: any strictly positive frequency is in range.
        f, r = run_schema(n -> n["meta"]["frequency"] = 50)
        @test r["jsonschema_valid"]
        @test !emitted(f, "E.SCHEMA.RANGE")

        # A line with neither a linecode nor inline impedance fails a oneOf,
        # which has no dedicated code.
        f, r = run_schema(n -> n["line"] = Dict{String,Any}("x" => Dict{String,Any}(
            "bus_from" => "b", "bus_to" => "b",
            "terminal_map_from" => ["a"], "terminal_map_to" => ["a"])))
        h = only(hits(f, "E.SCHEMA.OTHER"))
        @test !r["jsonschema_valid"]
        @test h.detail["reason"] == "oneOf"
        @test h.detail["path"] == "[line][x]"
    end

    @testset "meta block hints" begin
        fixture = joinpath(@__DIR__, "data", "schema_alias", "powerio_archive.json")
        function run_meta(mutate!)
            net = parse_bmopf(fixture)
            mutate!(net)
            findings = Finding[]
            schema_check(net, findings)
            findings
        end

        # Boundary: 30 characters still reads as an identifier; 31 does not.
        f = run_meta(n -> n["meta"]["license"] = "x"^31)
        @test only(hits(f, "I.SCHEMA.META_LICENSE_URI")).severity == BMOPFTools.INFO
        f = run_meta(n -> n["meta"]["license"] = "x"^30)
        @test !emitted(f, "I.SCHEMA.META_LICENSE_URI")
        # A long URI is exempt.
        f = run_meta(n -> n["meta"]["license"] = "https://example.org/" * "x"^31)
        @test !emitted(f, "I.SCHEMA.META_LICENSE_URI")

        source(url) = n -> n["meta"]["data_sources"] =
            Any[Dict{String,Any}("name" => "feeder survey", "url" => url)]
        f = run_meta(source("ftp://example.org/feeder.zip"))
        @test only(hits(f, "W.SCHEMA.META_SOURCE_URL")).severity == BMOPFTools.WARNING
        f = run_meta(source("https://example.org/feeder.zip"))
        @test !emitted(f, "W.SCHEMA.META_SOURCE_URL")
        f = run_meta(source("http://example.org/feeder.zip"))
        @test !emitted(f, "W.SCHEMA.META_SOURCE_URL")
    end
end
