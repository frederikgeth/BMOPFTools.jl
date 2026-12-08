using JSON3
using JSONSchema
using SHA

@testset "JSON execution interface" begin
    root = normpath(joinpath(@__DIR__, ".."))
    fixture = joinpath(root, "test", "fixtures", "negative",
                       "parallel-rating-outer-relaxation")
    source_path = joinpath(fixture, "source.json")
    target_path = joinpath(fixture, "transformed.json")
    source = parse_bmopf(source_path)
    target = parse_bmopf(target_path)
    inputs = [
        Dict("role" => "source", "path" => "source.json",
             "sha256" => bytes2hex(sha256(read(source_path)))),
        Dict("role" => "target", "path" => "transformed.json",
             "sha256" => bytes2hex(sha256(read(target_path)))),
    ]
    parameters = Dict{String,Any}(
        "member_ids" => ["l1", "l2"],
        "aggregate_id" => "leq",
    )

    response = execute_contract(
        "parallel_member_limit_preservation", source, target;
        parameters=parameters, inputs=inputs)
    @test response["schema_version"] == "0.6.0"
    @test response["operation"] == "check_contract"
    @test response["status"] == "failed"
    @test response["request"]["parameters"]["member_ids"] == ["l1", "l2"]
    @test response["result"]["knowledge_ids"] == ["PSK-000001"]
    @test response["result"]["status"] == response["status"]
    @test any(finding -> finding["code"] ==
        "W.CONTRACT.PARALLEL_MEMBER_LIMIT_LOSS",
        response["result"]["findings"])

    schema_path = joinpath(root, "schemas", "execution-response.schema.json")
    schema = JSONSchema.Schema(JSON3.read(read(schema_path, String)))
    @test JSONSchema.validate(schema, JSON3.read(JSON3.write(response))) === nothing

    parse_path = joinpath(root, "recipes", "parse_case", "input.json")
    parse_input = Dict(
        "role" => "case",
        "path" => "recipes/parse_case/input.json",
        "sha256" => bytes2hex(sha256(read(parse_path))),
    )
    parsed = execute_case_parse(parse_bmopf(parse_path); inputs=[parse_input])
    @test parsed["operation"] == "parse_case"
    @test parsed["status"] == "completed"
    @test parsed["request"]["contract_id"] === nothing
    @test isempty(parsed["request"]["parameters"])
    @test parsed["result"]["network_name"] == "parse-only-boundary"
    @test parsed["result"]["component_counts"]["load"] == 1
    @test parsed["result"]["component_counts"]["transformer"] == 0
    @test !parsed["result"]["is_timeseries"]
    @test "W.MIGRATE.LOAD_MODEL_CASE" in Set(
        note["code"] for note in parsed["result"]["migration_notes"])
    @test JSONSchema.validate(schema, JSON3.read(JSON3.write(parsed))) === nothing

    numeric_terminals = parse_bmopf(
        """{"name":"terminals","bus":{"b":{"terminal_names":[1,2,3,4]}}}""";
        from_string=true)
    normalized = execute_case_parse(numeric_terminals)
    @test normalized["result"]["terminal_coercions"] == Dict(
        "n" => 4, "mode" => "aliases")
    @test JSONSchema.validate(schema, JSON3.read(JSON3.write(normalized))) === nothing

    analysis_path = joinpath(root, "recipes", "analyze_case", "input.json")
    analysis_input = Dict(
        "role" => "case",
        "path" => "recipes/analyze_case/input.json",
        "sha256" => bytes2hex(sha256(read(analysis_path))),
    )
    analysis = execute_analysis(
        parse_bmopf(analysis_path); inputs=[analysis_input])
    @test analysis["operation"] == "analyze_case"
    @test analysis["status"] == "completed"
    @test analysis["request"]["contract_id"] === nothing
    @test analysis["request"]["parameters"] ==
        Dict("t_index" => 1, "spatial_enabled" => true, "terminal_usage_ledger" => false,
             "max_list_items" => 100)
    @test analysis["result"]["summary"]["errors"] == 0
    @test Set(finding["code"] for finding in analysis["result"]["findings"]) >= Set([
        "W.CONN.DANGLING",
        "I.PRE.NO_VOLT_BOUNDS",
        "W.CONV.TERMINAL_ROLES_INFERRED",
    ])
    @test JSONSchema.validate(schema, JSON3.read(JSON3.write(analysis))) === nothing
    @test_throws ArgumentError execute_analysis(parse_bmopf(analysis_path); t_index=0)

    spatial_path = joinpath(@__DIR__, "data", "spatial_shared_infrastructure.json")
    spatial_net = parse_bmopf(spatial_path)
    default_spatial = execute_analysis(spatial_net)
    @test haskey(default_spatial["result"]["results"]["connectivity"]["spatial"], "cleanup_review")
    suppressed = execute_analysis(spatial_net; spatial_enabled=false)
    @test suppressed["request"]["parameters"]["spatial_enabled"] === false
    @test suppressed["result"]["results"]["connectivity"]["spatial"]["reason"] == "disabled"
    @test suppressed["result"]["results"]["connectivity"]["spatial"]["analysis_performed"] === false
    @test JSONSchema.validate(schema, JSON3.read(JSON3.write(suppressed))) === nothing
    @test_throws TypeError execute_analysis(spatial_net; spatial_enabled="false")
    @test_throws TypeError execute_analysis(spatial_net; spatial_enabled=0)

    # The terminal-usage ledger is counts plus witnesses unless requested.
    default_usage = analysis["result"]["results"]["domain_rules"]["terminal_conventions"]
    @test !haskey(default_usage, "usage")
    with_ledger = execute_analysis(parse_bmopf(analysis_path); terminal_usage_ledger=true)
    @test with_ledger["request"]["parameters"]["terminal_usage_ledger"] === true
    ledger_usage = with_ledger["result"]["results"]["domain_rules"]["terminal_conventions"]
    @test length(ledger_usage["usage"]) == default_usage["usage_summary"]["n_references"]
    @test JSONSchema.validate(schema, JSON3.read(JSON3.write(with_ledger))) === nothing
    @test_throws TypeError execute_analysis(spatial_net; terminal_usage_ledger="true")

    # Response bounding: every shortened collection is in the ledger, with its
    # full and kept sizes, and is a prefix of the unbounded one; Findings are
    # never dropped.
    resolve(doc, pointer) = foldl(split(pointer, '/')[2:end]; init=doc) do node, token
        key = replace(replace(token, "~1" => "/"), "~0" => "~")
        node isa AbstractVector ? node[parse(Int, key) + 1] : node[key]
    end
    full = execute_analysis(spatial_net; max_list_items=0)
    @test full["request"]["parameters"]["max_list_items"] == 0
    @test !haskey(full["result"], "truncations")
    bounded = execute_analysis(spatial_net; max_list_items=2)
    @test bounded["request"]["parameters"]["max_list_items"] == 2
    ledger = bounded["result"]["truncations"]
    @test !isempty(ledger)
    @test length(bounded["result"]["findings"]) == length(full["result"]["findings"])
    for entry in ledger
        whole = resolve(full["result"], entry["path"]); kept = resolve(bounded["result"], entry["path"])
        @test entry["n_kept"] == 2 && length(whole) == entry["n_total"] > 2 && length(kept) == 2
        if entry["kind"] == "object"
            @test collect(keys(kept)) ⊆ sort!(string.(collect(keys(whole))))[1:2] && length(keys(kept)) == 2
        else
            @test all(kept[i] == whole[i] for i in 1:2 if !(whole[i] isa Union{AbstractVector,AbstractDict}))
        end
    end
    @test JSONSchema.validate(schema, JSON3.read(JSON3.write(bounded))) === nothing
    default_bounded = execute_analysis(spatial_net)
    @test default_bounded["request"]["parameters"]["max_list_items"] == 100
    @test haskey(default_bounded["result"], "truncations")
    @test_throws ArgumentError execute_analysis(spatial_net; max_list_items=-1)
    @test_throws ArgumentError execute_analysis(spatial_net; max_list_items=true)
    @test_throws TypeError execute_analysis(spatial_net; max_list_items=1.5)

    solution_fixture = joinpath(root, "test", "fixtures", "negative",
                                "claimed-feasible-invalid-solution")
    solution_case_path = joinpath(solution_fixture, "network.json")
    solution_result_path = joinpath(solution_fixture, "claimed-solved-result.json")
    solution_inputs = [
        Dict("role" => "case", "path" => "network.json",
             "sha256" => bytes2hex(sha256(read(solution_case_path)))),
        Dict("role" => "result", "path" => "claimed-solved-result.json",
             "sha256" => bytes2hex(sha256(read(solution_result_path)))),
    ]
    verification = execute_solution_verification(
        parse_bmopf(solution_case_path), read_result(solution_result_path);
        inputs=solution_inputs)
    @test verification["operation"] == "verify_solution"
    @test verification["status"] == "completed"
    @test verification["result"]["result_meta"]["termination_status"] ==
          "LOCALLY_SOLVED"
    @test "E.SOL.REFERENCE_VIOLATION" in Set(f["code"] for f in verification["result"]["findings"])
    @test "E.SOL.VOLT_VIOLATION" in
          Set(finding["code"] for finding in verification["result"]["findings"])
    @test JSONSchema.validate(schema,
        JSON3.read(JSON3.write(verification))) === nothing
    @test_throws ArgumentError execute_solution_verification(
        parse_bmopf(solution_case_path), read_result(solution_result_path); t_index=0)

    finding = explain_finding("E.SOL.VOLT_VIOLATION")
    @test finding["severity"] == "ERROR"
    @test finding["namespace"] == "SOL"
    @test finding["catalogue_section"] == "SOL"
    @test finding["contract_id"] === nothing
    @test isempty(finding["knowledge_ids"])
    @test finding["documentation"]["path"] == "docs/src/findings.md"
    @test occursin("voltage", lowercase(finding["meaning"]))

    contract_finding = explain_finding("W.CONTRACT.PARALLEL_MEMBER_LIMIT_LOSS")
    @test contract_finding["contract_id"] == "parallel_member_limit_preservation"
    @test contract_finding["knowledge_ids"] == ["PSK-000001"]
    @test_throws BMOPFTools.UnknownFindingCode explain_finding("EMIT.BMOPF.FIELD_DROPPED")

    explanation = execute_finding_explanation("E.SOL.VOLT_VIOLATION")
    @test explanation["operation"] == "explain_finding"
    @test explanation["status"] == "completed"
    @test explanation["request"]["parameters"]["code"] == "E.SOL.VOLT_VIOLATION"
    @test isempty(explanation["inputs"])
    @test explanation["result"] == finding
    @test JSONSchema.validate(schema, JSON3.read(JSON3.write(explanation))) === nothing

    refusal = execute_contract(
        "parallel_member_limit_preservation", source, target;
        parameters=Dict("member_ids" => ["l1"], "aggregate_id" => "leq"))
    @test refusal["status"] == "inapplicable"
    @test JSONSchema.validate(schema, JSON3.read(JSON3.write(refusal))) === nothing

    neutral_fixture = joinpath(root, "test", "fixtures", "negative",
                               "neutral-ground-reference-conflation")
    neutral_source_path = joinpath(neutral_fixture, "source.json")
    neutral_failed_path = joinpath(neutral_fixture, "transformed.json")
    neutral_passed_path = joinpath(neutral_fixture, "exact-target.json")
    neutral_source = parse_bmopf(neutral_source_path)
    neutral_failed_target = parse_bmopf(neutral_failed_path)
    neutral_passed_target = parse_bmopf(neutral_passed_path)
    neutral_parameters = Dict{String,Any}(
        "bus_mapping" => Dict("source" => "source", "load" => "load"),
    )

    neutral_failed = execute_contract(
        "neutral_ground_reference_preservation",
        neutral_source,
        neutral_failed_target;
        parameters=neutral_parameters,
    )
    @test neutral_failed["status"] == "failed"
    @test neutral_failed["result"]["knowledge_ids"] == ["PSK-000002"]
    @test Set(finding["code"] for finding in neutral_failed["result"]["findings"]) == Set([
        "E.CONTRACT.NEUTRAL_CONTINUITY_MISMATCH",
        "E.CONTRACT.GROUND_REFERENCE_RELATION_MISMATCH",
    ])
    @test JSONSchema.validate(schema,
        JSON3.read(JSON3.write(neutral_failed))) === nothing

    neutral_passed = execute_contract(
        "neutral_ground_reference_preservation",
        neutral_source,
        neutral_passed_target;
        parameters=neutral_parameters,
    )
    @test neutral_passed["status"] == "passed"
    @test isempty(neutral_passed["result"]["findings"])
    @test JSONSchema.validate(schema,
        JSON3.read(JSON3.write(neutral_passed))) === nothing

    neutral_indeterminate = execute_contract(
        "neutral_ground_reference_preservation",
        neutral_source,
        neutral_passed_target;
        parameters=Dict("bus_mapping" =>
            Dict("source" => "missing", "load" => "load")),
    )
    @test neutral_indeterminate["status"] == "indeterminate"
    @test only(neutral_indeterminate["result"]["findings"])["code"] ==
          "W.CONTRACT.NEUTRAL_GROUND_INDETERMINATE"
    @test JSONSchema.validate(schema,
        JSON3.read(JSON3.write(neutral_indeterminate))) === nothing

    error_response = execution_error_response(
        "missing mapping"; contract_id="parallel_member_limit_preservation")
    @test error_response["status"] == "error"
    @test !haskey(error_response, "result")
    @test JSONSchema.validate(schema,
        JSON3.read(JSON3.write(error_response))) === nothing

    @test_throws ArgumentError execute_contract(
        "unknown_contract", source, target; parameters=parameters)
    @test_throws ArgumentError execute_contract(
        "parallel_member_limit_preservation", source, target;
        parameters=Dict("aggregate_id" => "leq"))
    @test_throws ArgumentError execute_contract(
        "parallel_member_limit_preservation", source, target;
        parameters=merge(parameters, Dict("invented" => true)))
    @test_throws ArgumentError execute_contract(
        "parallel_member_limit_preservation", source, target;
        parameters=merge(parameters, Dict("atol" => true)))
    @test_throws ArgumentError execute_contract(
        "neutral_ground_reference_preservation", neutral_source, neutral_passed_target;
        parameters=Dict("bus_mapping" => ["source=source"]))
    @test_throws ArgumentError execute_contract(
        "neutral_ground_reference_preservation", neutral_source, neutral_passed_target;
        parameters=merge(neutral_parameters, Dict("aggregate_id" => "line")))

    cli_module = Module(:BMOPFCLIExecutionTest)
    Base.include(cli_module, joinpath(root, "scripts", "bmopf_cli.jl"))
    out = IOBuffer()
    err = IOBuffer()
    exit_code = cli_module.main([
        "check-contract", "parallel_member_limit_preservation",
        "--source", source_path,
        "--target", target_path,
        "--member-id", "l1",
        "--member-id", "l2",
        "--aggregate-id", "leq",
    ]; out=out, err=err)
    @test exit_code == 0
    @test isempty(String(take!(err)))
    cli_response = JSON3.read(String(take!(out)))
    @test cli_response.status == "failed"
    @test cli_response.inputs[1].sha256 == bytes2hex(sha256(read(source_path)))
    @test JSONSchema.validate(schema, cli_response) === nothing

    analysis_cli_out = IOBuffer()
    analysis_cli_err = IOBuffer()
    analysis_cli_code = cli_module.main([
        "analyze-case", "--input", analysis_path,
    ]; out=analysis_cli_out, err=analysis_cli_err)
    @test analysis_cli_code == 0
    @test isempty(String(take!(analysis_cli_err)))
    analysis_cli_response = JSON3.read(String(take!(analysis_cli_out)))
    @test analysis_cli_response.operation == "analyze_case"
    @test analysis_cli_response.status == "completed"
    @test analysis_cli_response.inputs[1].role == "case"
    @test analysis_cli_response.inputs[1].sha256 == bytes2hex(sha256(read(analysis_path)))
    @test JSONSchema.validate(schema, analysis_cli_response) === nothing

    @test analysis_cli_response.request.parameters.spatial_enabled === true
    disabled_out = IOBuffer(); disabled_err = IOBuffer()
    @test cli_module.main(["analyze-case", "--input", spatial_path, "--no-spatial"];
        out=disabled_out, err=disabled_err) == 0
    disabled_cli = JSON3.read(String(take!(disabled_out)))
    @test disabled_cli.request.parameters.spatial_enabled === false
    @test disabled_cli.result.results.connectivity.spatial.reason == "disabled"
    @test JSONSchema.validate(schema, disabled_cli) === nothing
    @test isempty(String(take!(disabled_err)))
    @test_throws ArgumentError cli_module._cli_parse_analysis(
        ["analyze-case", "--input", spatial_path, "--no-spatial", "--no-spatial"])
    @test_throws ArgumentError cli_module._cli_parse_analysis(
        ["analyze-case", "--input", spatial_path, "--no-spatial", "false"])
    @test analysis_cli_response.request.parameters.terminal_usage_ledger === false
    @test !haskey(analysis_cli_response.result.results.domain_rules.terminal_conventions, :usage)
    ledger_out = IOBuffer(); ledger_err = IOBuffer()
    @test cli_module.main(["analyze-case", "--input", analysis_path, "--terminal-usage-ledger"];
        out=ledger_out, err=ledger_err) == 0
    ledger_cli = JSON3.read(String(take!(ledger_out)))
    @test ledger_cli.request.parameters.terminal_usage_ledger === true
    @test length(ledger_cli.result.results.domain_rules.terminal_conventions.usage) ==
        ledger_cli.result.results.domain_rules.terminal_conventions.usage_summary.n_references
    @test JSONSchema.validate(schema, ledger_cli) === nothing
    @test_throws ArgumentError cli_module._cli_parse_analysis(
        ["analyze-case", "--input", analysis_path, "--terminal-usage-ledger", "--terminal-usage-ledger"])
    @test analysis_cli_response.request.parameters.max_list_items == 100
    @test cli_module._cli_parse_analysis(["analyze-case", "--input", analysis_path, "--max-list-items", "0"]).max_list_items == 0
    capped_out = IOBuffer(); capped_err = IOBuffer()
    @test cli_module.main(["analyze-case", "--input", spatial_path, "--max-list-items", "2"];
        out=capped_out, err=capped_err) == 0
    capped_cli = JSON3.read(String(take!(capped_out)))
    @test capped_cli.request.parameters.max_list_items == 2 && !isempty(capped_cli.result.truncations)
    @test JSONSchema.validate(schema, capped_cli) === nothing
    for bad in (["--max-list-items", "-1"], ["--max-list-items", "x"], ["--max-list-items", "1", "--max-list-items", "2"])
        @test_throws ArgumentError cli_module._cli_parse_analysis(vcat(["analyze-case", "--input", analysis_path], bad))
    end

    parse_cli_out = IOBuffer()
    parse_cli_err = IOBuffer()
    parse_cli_code = cli_module.main([
        "parse-case", "--input", parse_path,
    ]; out=parse_cli_out, err=parse_cli_err)
    @test parse_cli_code == 0
    @test isempty(String(take!(parse_cli_err)))
    parse_cli_response = JSON3.read(String(take!(parse_cli_out)))
    @test parse_cli_response.operation == "parse_case"
    @test parse_cli_response.status == "completed"
    @test parse_cli_response.inputs[1].role == "case"
    @test parse_cli_response.inputs[1].sha256 == bytes2hex(sha256(read(parse_path)))
    @test parse_cli_response.result.component_counts.load == 1
    @test JSONSchema.validate(schema, parse_cli_response) === nothing

    verification_cli_out = IOBuffer()
    verification_cli_err = IOBuffer()
    verification_cli_code = cli_module.main([
        "verify-solution",
        "--case", solution_case_path,
        "--result", solution_result_path,
    ]; out=verification_cli_out, err=verification_cli_err)
    @test verification_cli_code == 0
    @test isempty(String(take!(verification_cli_err)))
    verification_cli_response = JSON3.read(String(take!(verification_cli_out)))
    @test verification_cli_response.operation == "verify_solution"
    @test verification_cli_response.status == "completed"
    @test verification_cli_response.inputs[1].role == "case"
    @test verification_cli_response.inputs[2].role == "result"
    @test Set(["E.SOL.VOLT_VIOLATION", "E.SOL.REFERENCE_VIOLATION"]) ⊆
          Set(String(f.code) for f in verification_cli_response.result.findings)
    @test JSONSchema.validate(schema, verification_cli_response) === nothing

    explanation_cli_out = IOBuffer()
    explanation_cli_err = IOBuffer()
    explanation_cli_code = cli_module.main([
        "explain-finding", "E.SOL.VOLT_VIOLATION",
    ]; out=explanation_cli_out, err=explanation_cli_err)
    @test explanation_cli_code == 0
    @test isempty(String(take!(explanation_cli_err)))
    explanation_cli_response = JSON3.read(String(take!(explanation_cli_out)))
    @test explanation_cli_response.operation == "explain_finding"
    @test explanation_cli_response.status == "completed"
    @test explanation_cli_response.result.code == "E.SOL.VOLT_VIOLATION"
    @test isempty(explanation_cli_response.inputs)
    @test JSONSchema.validate(schema, explanation_cli_response) === nothing

    unknown_finding_out = IOBuffer()
    unknown_finding_err = IOBuffer()
    unknown_finding_code = cli_module.main([
        "explain-finding", "EMIT.BMOPF.FIELD_DROPPED",
    ]; out=unknown_finding_out, err=unknown_finding_err)
    @test unknown_finding_code == 1
    unknown_finding_response = JSON3.read(String(take!(unknown_finding_out)))
    @test unknown_finding_response.operation == "explain_finding"
    @test unknown_finding_response.status == "error"
    @test unknown_finding_response.error.code == "unknown_finding_code"
    @test JSONSchema.validate(schema, unknown_finding_response) === nothing

    bad_analysis_out = IOBuffer()
    bad_analysis_err = IOBuffer()
    bad_analysis_code = cli_module.main([
        "analyze-case", "--input", analysis_path, "--time-index", "0",
    ]; out=bad_analysis_out, err=bad_analysis_err)
    @test bad_analysis_code == 2
    bad_analysis_response = JSON3.read(String(take!(bad_analysis_out)))
    @test bad_analysis_response.operation == "analyze_case"
    @test bad_analysis_response.status == "error"
    @test JSONSchema.validate(schema, bad_analysis_response) === nothing

    neutral_cli_out = IOBuffer()
    neutral_cli_err = IOBuffer()
    neutral_cli_code = cli_module.main([
        "check-contract", "neutral_ground_reference_preservation",
        "--source", neutral_source_path,
        "--target", neutral_passed_path,
        "--bus-map", "source=source",
        "--bus-map", "load=load",
    ]; out=neutral_cli_out, err=neutral_cli_err)
    @test neutral_cli_code == 0
    @test isempty(String(take!(neutral_cli_err)))
    neutral_cli_response = JSON3.read(String(take!(neutral_cli_out)))
    @test neutral_cli_response.status == "passed"
    @test neutral_cli_response.request.parameters.bus_mapping.source == "source"
    @test JSONSchema.validate(schema, neutral_cli_response) === nothing

    indeterminate_cli_out = IOBuffer()
    indeterminate_cli_err = IOBuffer()
    indeterminate_cli_code = cli_module.main([
        "check-contract", "neutral_ground_reference_preservation",
        "--source", neutral_source_path,
        "--target", neutral_passed_path,
        "--bus-map", "source=missing",
        "--bus-map", "load=load",
    ]; out=indeterminate_cli_out, err=indeterminate_cli_err)
    @test indeterminate_cli_code == 0
    @test isempty(String(take!(indeterminate_cli_err)))
    indeterminate_cli_response = JSON3.read(String(take!(indeterminate_cli_out)))
    @test indeterminate_cli_response.status == "indeterminate"
    @test JSONSchema.validate(schema, indeterminate_cli_response) === nothing

    malformed_out = IOBuffer()
    malformed_err = IOBuffer()
    malformed_code = cli_module.main(["check-contract"];
        out=malformed_out, err=malformed_err)
    @test malformed_code == 2
    malformed_response = JSON3.read(String(take!(malformed_out)))
    @test malformed_response.status == "error"
    @test JSONSchema.validate(schema, malformed_response) === nothing
    @test occursin("Usage:", String(take!(malformed_err)))

    unknown_operation_out = IOBuffer()
    unknown_operation_err = IOBuffer()
    unknown_operation_code = cli_module.main([
        "solve-case", "--input", analysis_path,
    ]; out=unknown_operation_out, err=unknown_operation_err)
    @test unknown_operation_code == 2
    unknown_operation_response = JSON3.read(String(take!(unknown_operation_out)))
    @test unknown_operation_response.status == "error"
    @test unknown_operation_response.operation === nothing
    @test unknown_operation_response.request.contract_id === nothing
    @test JSONSchema.validate(schema, unknown_operation_response) === nothing
    @test occursin("unsupported operation", String(take!(unknown_operation_err)))

    unsupported_out = IOBuffer()
    unsupported_err = IOBuffer()
    unsupported_code = cli_module.main([
        "check-contract", "unknown_contract",
    ]; out=unsupported_out, err=unsupported_err)
    @test unsupported_code == 2
    unsupported_response = JSON3.read(String(take!(unsupported_out)))
    @test unsupported_response.status == "error"
    @test unsupported_response.error.code == "invalid_request"
    @test occursin("unsupported contract", String(take!(unsupported_err)))

    recipe = joinpath(root, "recipes", "parallel_member_limits", "recipe.jl")
    recipe_output = read(`$(Base.julia_cmd()) --startup-file=no --project=$root $recipe`, String)
    recipe_response = JSON3.read(recipe_output)
    @test recipe_response.status == "failed"
    @test JSONSchema.validate(schema, recipe_response) === nothing

    neutral_recipe = joinpath(root, "recipes", "neutral_ground_reference", "recipe.jl")
    neutral_recipe_output = read(
        `$(Base.julia_cmd()) --startup-file=no --project=$root $neutral_recipe`, String)
    neutral_recipe_response = JSON3.read(neutral_recipe_output)
    @test neutral_recipe_response.status == "failed"
    @test Set(String(finding.code) for finding in neutral_recipe_response.result.findings) == Set([
        "E.CONTRACT.NEUTRAL_CONTINUITY_MISMATCH",
        "E.CONTRACT.GROUND_REFERENCE_RELATION_MISMATCH",
    ])
    @test JSONSchema.validate(schema, neutral_recipe_response) === nothing

    analysis_recipe = joinpath(root, "recipes", "analyze_case", "recipe.jl")
    analysis_recipe_output = read(
        `$(Base.julia_cmd()) --startup-file=no --project=$root $analysis_recipe`, String)
    analysis_recipe_response = JSON3.read(analysis_recipe_output)
    @test analysis_recipe_response.status == "completed"
    @test analysis_recipe_response.result.summary.errors == 0
    @test JSONSchema.validate(schema, analysis_recipe_response) === nothing

    verification_recipe = joinpath(root, "recipes", "verify_solution", "recipe.jl")
    verification_recipe_output = read(
        `$(Base.julia_cmd()) --startup-file=no --project=$root $verification_recipe`, String)
    verification_recipe_response = JSON3.read(verification_recipe_output)
    @test verification_recipe_response.status == "completed"
    @test verification_recipe_response.result.result_meta.termination_status ==
          "LOCALLY_SOLVED"
    @test Set(["E.SOL.VOLT_VIOLATION", "E.SOL.REFERENCE_VIOLATION"]) ⊆
          Set(String(f.code) for f in verification_recipe_response.result.findings)
    @test JSONSchema.validate(schema, verification_recipe_response) === nothing

    explanation_recipe = joinpath(root, "recipes", "explain_finding", "recipe.jl")
    explanation_recipe_output = read(
        `$(Base.julia_cmd()) --startup-file=no --project=$root $explanation_recipe`, String)
    explanation_recipe_response = JSON3.read(explanation_recipe_output)
    @test explanation_recipe_response.status == "completed"
    @test explanation_recipe_response.result.code == "E.SOL.VOLT_VIOLATION"
    @test isempty(explanation_recipe_response.result.knowledge_ids)
    @test JSONSchema.validate(schema, explanation_recipe_response) === nothing

    parse_recipe = joinpath(root, "recipes", "parse_case", "recipe.jl")
    parse_recipe_output = read(
        `$(Base.julia_cmd()) --startup-file=no --project=$root $parse_recipe`, String)
    parse_recipe_response = JSON3.read(parse_recipe_output)
    @test parse_recipe_response.status == "completed"
    @test parse_recipe_response.result.component_counts.load == 1
    @test JSONSchema.validate(schema, parse_recipe_response) === nothing
end
