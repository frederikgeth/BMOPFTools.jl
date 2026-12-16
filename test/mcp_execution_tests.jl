using JSON3
using JSONSchema
using TOML
using SHA: SHA

@testset "MCP execution adapter" begin
    root = normpath(joinpath(@__DIR__, ".."))
    mcp = BMOPFTools.MCPServer

    schema = JSONSchema.Schema(JSON3.read(
        read(joinpath(root, "schemas", "execution-response.schema.json"), String)))
    request(id, method, params=Dict{String,Any}()) = Dict{String,Any}(
        "jsonrpc" => "2.0", "id" => id, "method" => method, "params" => params)
    tool_call(id, name, arguments) = request(id, "tools/call", Dict{String,Any}(
        "name" => name, "arguments" => arguments))

    withenv("BMOPFTOOLS_MCP_ALLOWED_ROOTS" => root) do
        initialized = mcp.mcp_handle_request(request(
            1, "initialize", Dict("protocolVersion" => "2025-11-25")))
        @test initialized["result"]["protocolVersion"] == "2025-11-25"
        @test initialized["result"]["serverInfo"]["name"] == "bmopftools"
        @test initialized["result"]["capabilities"]["tools"]["listChanged"] === false

        tools = mcp.mcp_handle_request(request(2, "tools/list"))
        @test Set(tool["name"] for tool in tools["result"]["tools"]) == Set([
            "bmopf_parse",
            "bmopf_analyze",
            "bmopf_verify_solution",
            "bmopf_explain_finding",
            "bmopf_check_parallel_member_limits",
            "bmopf_check_neutral_ground_reference",
        ])
        # Each tool advertises the execution envelope it returns.
        @test all(tool -> get(get(tool, "outputSchema", Dict()), "title", nothing) ==
                          "BMOPFTools execution response", tools["result"]["tools"])
        @test all(tool -> tool["inputSchema"]["additionalProperties"] === false,
                  tools["result"]["tools"])
        for tool in tools["result"]["tools"]
            @test !isempty(tool["title"])
            @test tool["annotations"]["readOnlyHint"] === true
            @test tool["annotations"]["destructiveHint"] === false
            @test tool["annotations"]["openWorldHint"] === false
            @test occursin("bmopf://execution/response-schema", tool["description"])
            for (property, definition) in tool["inputSchema"]["properties"]
                @test !isempty(get(definition, "description", ""))
            end
        end

        resources = mcp.mcp_handle_request(request(3, "resources/list"))
        @test Set(resource["uri"] for resource in resources["result"]["resources"]) == Set([
            "bmopf://execution/manifest",
            "bmopf://execution/response-schema",
            "bmopf://examples",
            "bmopf://schemas/opf-solution",
            "bmopf://schemas/config",
            "bmopf://config/default",
        ])
        # The schema and configuration resources serve the packaged files verbatim.
        for (uri, file) in ("bmopf://schemas/opf-solution" => "schemas/opf-solution.schema.json",
                            "bmopf://schemas/config" => "schemas/config.schema.json",
                            "bmopf://config/default" => "config/default.toml")
            contents = only(mcp.mcp_handle_request(request(
                40, "resources/read", Dict("uri" => uri)))["result"]["contents"])
            @test contents["uri"] == uri
            @test contents["text"] == read(joinpath(root, file), String)
        end
        default_config = only(mcp.mcp_handle_request(request(
            41, "resources/read", Dict("uri" => "bmopf://config/default")))["result"]["contents"])
        @test default_config["mimeType"] == "application/toml"
        @test mcp.mcp_handle_request(request(42, "resources/read",
            Dict("uri" => "bmopf://schemas/none")))["error"]["code"] == -32002
        manifest = mcp.mcp_handle_request(request(
            4, "resources/read", Dict("uri" => "bmopf://execution/manifest")))
        manifest_payload = JSON3.read(only(manifest["result"]["contents"])["text"])
        @test manifest_payload.schema_version == "0.7.0"
        @test "recipes/parse_case/metadata.toml" in manifest_payload.source_paths

        parse_path = joinpath(root, "recipes", "parse_case", "input.json")
        parsed = mcp.mcp_handle_request(tool_call(
            5, "bmopf_parse", Dict("path" => parse_path)))
        parse_payload = parsed["result"]["structuredContent"]
        @test parse_payload["operation"] == "parse_case"
        @test parse_payload["status"] == "completed"
        @test parse_payload["result"]["component_counts"]["load"] == 1
        @test JSONSchema.validate(schema, JSON3.read(JSON3.write(parse_payload))) === nothing

        analysis_path = joinpath(root, "recipes", "analyze_case", "input.json")
        analyzed = mcp.mcp_handle_request(tool_call(
            6, "bmopf_analyze", Dict("path" => analysis_path)))
        analysis_payload = analyzed["result"]["structuredContent"]
        @test analysis_payload["operation"] == "analyze_case"
        @test analysis_payload["status"] == "completed"
        @test !isempty(analysis_payload["result"]["findings"])
        @test JSONSchema.validate(schema, JSON3.read(JSON3.write(analysis_payload))) === nothing

        @test analysis_payload["request"]["parameters"]["spatial_enabled"] === true
        # MCP defaults to the compact form: summary and every Finding, no sections.
        @test analysis_payload["request"]["parameters"]["result_sections"] == String[]
        @test isempty(analysis_payload["result"]["results"])
        analysis_tool = only(filter(t -> t["name"] == "bmopf_analyze", tools["result"]["tools"]))
        @test analysis_tool["inputSchema"]["properties"]["spatial_enabled"]["type"] == "boolean"
        @test analysis_tool["inputSchema"]["properties"]["detail"]["enum"] == ["summary", "full"]
        spatial_path = joinpath(root, "test", "data", "spatial_shared_infrastructure.json")
        full = mcp.mcp_handle_request(tool_call(61, "bmopf_analyze",
            Dict("path" => spatial_path, "detail" => "full")))["result"]["structuredContent"]
        compact = mcp.mcp_handle_request(tool_call(62, "bmopf_analyze",
            Dict("path" => spatial_path)))["result"]["structuredContent"]
        @test full["request"]["parameters"]["result_sections"] === nothing
        @test haskey(full["result"]["results"], "connectivity")
        @test compact["result"]["summary"] == full["result"]["summary"]
        @test length(compact["result"]["findings"]) == length(full["result"]["findings"])
        @test length(JSON3.write(compact)) < length(JSON3.write(full)) / 2
        @test JSONSchema.validate(schema, JSON3.read(JSON3.write(full))) === nothing
        bad_section = mcp.mcp_handle_request(tool_call(63, "bmopf_analyze",
            Dict("path" => spatial_path, "result_sections" => ["nope"])))["result"]
        @test bad_section["isError"] === true
        @test occursin("available sections:", bad_section["structuredContent"]["error"]["message"])
        for invalid in (Dict("detail" => "brief"),
                        Dict("detail" => "full", "result_sections" => ["connectivity"]),
                        Dict("result_sections" => "connectivity"),
                        Dict("result_sections" => ["connectivity", "connectivity"]))
            @test_throws ArgumentError mcp.mcp_execute_tool("bmopf_analyze",
                merge(Dict{String,Any}("path" => spatial_path), invalid))
        end
        disabled = mcp.mcp_handle_request(tool_call(60, "bmopf_analyze",
            Dict("path" => spatial_path, "spatial_enabled" => false,
                 "result_sections" => ["connectivity"])))["result"]["structuredContent"]
        @test collect(keys(disabled["result"]["results"])) == ["connectivity"]
        @test disabled["request"]["parameters"]["spatial_enabled"] === false
        @test disabled["result"]["results"]["connectivity"]["spatial"]["reason"] == "disabled"
        @test JSONSchema.validate(schema, JSON3.read(JSON3.write(disabled))) === nothing
        for invalid in ("false", 0, nothing)
            @test_throws ArgumentError mcp.mcp_execute_tool("bmopf_analyze",
                Dict("path" => spatial_path, "spatial_enabled" => invalid))
        end

        @test analysis_payload["request"]["parameters"]["terminal_usage_ledger"] === false
        domain_rules = mcp.mcp_handle_request(tool_call(64, "bmopf_analyze",
            Dict("path" => analysis_path, "result_sections" => ["domain_rules"])))["result"]["structuredContent"]
        @test !haskey(domain_rules["result"]["results"]["domain_rules"]["terminal_conventions"], "usage")
        @test analysis_tool["inputSchema"]["properties"]["terminal_usage_ledger"]["type"] == "boolean"
        @test analysis_tool["inputSchema"]["properties"]["terminal_usage_ledger"]["default"] === false
        ledger = mcp.mcp_handle_request(tool_call(61, "bmopf_analyze",
            Dict("path" => analysis_path, "terminal_usage_ledger" => true,
                 "result_sections" => ["domain_rules"])))["result"]["structuredContent"]
        @test ledger["request"]["parameters"]["terminal_usage_ledger"] === true
        usage = ledger["result"]["results"]["domain_rules"]["terminal_conventions"]
        @test length(usage["usage"]) == usage["usage_summary"]["n_references"]
        @test JSONSchema.validate(schema, JSON3.read(JSON3.write(ledger))) === nothing
        for invalid in ("true", 1, nothing)
            @test_throws ArgumentError mcp.mcp_execute_tool("bmopf_analyze",
                Dict("path" => analysis_path, "terminal_usage_ledger" => invalid))
        end

        @test analysis_payload["request"]["parameters"]["max_list_items"] == 100
        @test analysis_tool["inputSchema"]["properties"]["max_list_items"]["default"] == 100
        capped = mcp.mcp_handle_request(tool_call(62, "bmopf_analyze",
            Dict("path" => spatial_path, "detail" => "full", "max_list_items" => 2)))["result"]["structuredContent"]
        @test capped["request"]["parameters"]["max_list_items"] == 2
        @test !isempty(capped["result"]["truncations"])
        @test JSONSchema.validate(schema, JSON3.read(JSON3.write(capped))) === nothing
        unbounded = mcp.mcp_handle_request(tool_call(63, "bmopf_analyze",
            Dict("path" => spatial_path, "detail" => "full", "max_list_items" => 0)))["result"]["structuredContent"]
        @test !haskey(unbounded["result"], "truncations")
        for invalid in (-1, true, 2.5, "10", nothing)
            @test_throws ArgumentError mcp.mcp_execute_tool("bmopf_analyze",
                Dict("path" => spatial_path, "max_list_items" => invalid))
        end

        solution_root = joinpath(root, "test", "fixtures", "negative",
                                 "claimed-feasible-invalid-solution")
        verified = mcp.mcp_handle_request(tool_call(
            7,
            "bmopf_verify_solution",
            Dict(
                "case_path" => joinpath(solution_root, "network.json"),
                "result_path" => joinpath(solution_root, "claimed-solved-result.json"),
            ),
        ))
        verification_payload = verified["result"]["structuredContent"]
        @test verification_payload["operation"] == "verify_solution"
        @test Set(["E.SOL.VOLT_VIOLATION", "E.SOL.REFERENCE_VIOLATION"]) ⊆
              Set(f["code"] for f in verification_payload["result"]["findings"])
        @test JSONSchema.validate(schema,
            JSON3.read(JSON3.write(verification_payload))) === nothing
        # Compact by default: the verdict, summary and Findings, no other section.
        @test collect(keys(verification_payload["result"]["results"])) == ["verdict"]
        @test verification_payload["result"]["results"]["verdict"]["status"] == "failed"
        @test verification_payload["request"]["parameters"]["result_sections"] == String[]
        sections = mcp.mcp_handle_request(tool_call(70, "bmopf_verify_solution",
            Dict("case_path" => joinpath(solution_root, "network.json"),
                 "result_path" => joinpath(solution_root, "claimed-solved-result.json"),
                 "result_sections" => ["solution"])))["result"]["structuredContent"]
        @test Set(keys(sections["result"]["results"])) == Set(["verdict", "solution"])
        full_verification = mcp.mcp_handle_request(tool_call(71, "bmopf_verify_solution",
            Dict("case_path" => joinpath(solution_root, "network.json"),
                 "result_path" => joinpath(solution_root, "claimed-solved-result.json"),
                 "detail" => "full")))["result"]["structuredContent"]
        @test length(full_verification["result"]["results"]) > 2
        @test full_verification["request"]["parameters"]["result_sections"] === nothing
        unknown = mcp.mcp_handle_request(tool_call(72, "bmopf_verify_solution",
            Dict("case_path" => joinpath(solution_root, "network.json"),
                 "result_path" => joinpath(solution_root, "claimed-solved-result.json"),
                 "result_sections" => ["no_such_section"])))["result"]
        @test unknown["isError"] === true
        @test occursin("available sections", unknown["structuredContent"]["error"]["message"])

        # The operability flag adds verdict.operability and never changes the
        # verdict's status. This claimed result violates its voltage bounds and
        # is not a circuit solution of its case, so the check must not pass.
        with_operability = mcp.mcp_handle_request(tool_call(74, "bmopf_verify_solution",
            Dict("case_path" => joinpath(solution_root, "network.json"),
                 "result_path" => joinpath(solution_root, "claimed-solved-result.json"),
                 "operability" => true)))["result"]["structuredContent"]
        op_verdict = with_operability["result"]["results"]["verdict"]
        @test haskey(op_verdict, "operability")
        @test op_verdict["operability"]["tier"] == "none"
        @test op_verdict["status"] == verification_payload["result"]["results"]["verdict"]["status"]
        @test with_operability["request"]["parameters"]["operability"] === true
        @test !haskey(verification_payload["result"]["results"]["verdict"], "operability")
        @test JSONSchema.validate(schema,
            JSON3.read(JSON3.write(with_operability))) === nothing

        # An OPF solution exchange file reaches the same verdict, bound to its case.
        exchange_path = joinpath(root, "recipes", "verify_solution", "claimed-solved.sol.json")
        exchange = mcp.mcp_handle_request(tool_call(73, "bmopf_verify_solution",
            Dict("case_path" => joinpath(solution_root, "network.json"),
                 "result_path" => exchange_path)))["result"]["structuredContent"]
        @test exchange["status"] == "completed"
        @test exchange["result"]["results"]["verdict"]["status"] == "failed"
        @test exchange["result"]["results"]["verdict"]["case_binding"]["status"] == "matched"
        @test "E.SOL.VOLT_VIOLATION" in Set(f["code"] for f in exchange["result"]["findings"])
        @test exchange["inputs"][end]["role"] == "result"

        # config_path: allowlisted, hashed as role config, strictly checked, and
        # reaches the solution tolerances.
        config_dir = mktempdir()
        loose = joinpath(config_dir, "loose.toml")
        write(loose, "[solution]\nbound_violation_rtol = 0.5\n")
        withenv("BMOPFTOOLS_MCP_ALLOWED_ROOTS" => join([root, config_dir], Sys.iswindows() ? ';' : ':')) do
            configured = mcp.mcp_handle_request(tool_call(74, "bmopf_verify_solution",
                Dict("case_path" => joinpath(solution_root, "network.json"),
                     "result_path" => exchange_path, "config_path" => loose)))["result"]["structuredContent"]
            @test configured["status"] == "completed"
            @test configured["inputs"][end]["role"] == "config"
            @test configured["inputs"][end]["sha256"] == bytes2hex(SHA.sha256(read(loose)))
            @test configured["result"]["results"]["verdict"]["tolerances"] !=
                  exchange["result"]["results"]["verdict"]["tolerances"]
            @test !("E.SOL.VOLT_VIOLATION" in Set(f["code"] for f in configured["result"]["findings"]))
            bad = joinpath(config_dir, "bad.toml")
            write(bad, "[solution]\nno_such_key = 1\n")
            refused = mcp.mcp_handle_request(tool_call(75, "bmopf_analyze",
                Dict("path" => analysis_path, "config_path" => bad)))["result"]
            @test refused["isError"] === true
        end
        outside = mcp.mcp_handle_request(tool_call(76, "bmopf_analyze",
            Dict("path" => analysis_path, "config_path" => loose)))["result"]
        @test outside["isError"] === true
        @test occursin("outside BMOPFTOOLS_MCP_ALLOWED_ROOTS", outside["structuredContent"]["error"]["message"])

        parallel_root = joinpath(root, "test", "fixtures", "negative",
                                 "parallel-rating-outer-relaxation")
        parallel = mcp.mcp_handle_request(tool_call(
            8,
            "bmopf_check_parallel_member_limits",
            Dict(
                "source_path" => joinpath(parallel_root, "source.json"),
                "target_path" => joinpath(parallel_root, "transformed.json"),
                "member_ids" => ["l1", "l2"],
                "aggregate_id" => "leq",
            ),
        ))
        parallel_payload = parallel["result"]["structuredContent"]
        @test parallel_payload["operation"] == "check_contract"
        @test parallel_payload["status"] == "failed"
        @test parallel_payload["request"]["contract_id"] ==
              "parallel_member_limit_preservation"
        @test JSONSchema.validate(schema, JSON3.read(JSON3.write(parallel_payload))) === nothing

        neutral_root = joinpath(root, "test", "fixtures", "negative",
                                "neutral-ground-reference-conflation")
        neutral = mcp.mcp_handle_request(tool_call(
            9,
            "bmopf_check_neutral_ground_reference",
            Dict(
                "source_path" => joinpath(neutral_root, "source.json"),
                "target_path" => joinpath(neutral_root, "transformed.json"),
                "bus_mapping" => Dict("source" => "source", "load" => "load"),
            ),
        ))
        neutral_payload = neutral["result"]["structuredContent"]
        @test neutral_payload["operation"] == "check_contract"
        @test neutral_payload["status"] == "failed"
        @test neutral_payload["request"]["contract_id"] ==
              "neutral_ground_reference_preservation"
        @test JSONSchema.validate(schema, JSON3.read(JSON3.write(neutral_payload))) === nothing

        explained = mcp.mcp_handle_request(tool_call(
            10, "bmopf_explain_finding", Dict("code" => "E.SOL.VOLT_VIOLATION")))
        explanation_payload = explained["result"]["structuredContent"]
        @test explanation_payload["operation"] == "explain_finding"
        @test explanation_payload["result"]["code"] == "E.SOL.VOLT_VIOLATION"
        @test JSONSchema.validate(schema,
            JSON3.read(JSON3.write(explanation_payload))) === nothing

        unknown = mcp.mcp_handle_request(tool_call(
            11, "bmopf_explain_finding", Dict("code" => "EMIT.BMOPF.FIELD_DROPPED")))
        @test unknown["result"]["isError"] === true
        unknown_payload = unknown["result"]["structuredContent"]
        @test unknown_payload["status"] == "error"
        @test unknown_payload["error"]["code"] == "unknown_finding_code"
        @test JSONSchema.validate(schema, JSON3.read(JSON3.write(unknown_payload))) === nothing

        outside_path, outside_io = mktemp()
        try
            write(outside_io, "{}")
            close(outside_io)
            outside = mcp.mcp_handle_request(tool_call(
                12, "bmopf_parse", Dict("path" => outside_path)))
            @test outside["result"]["isError"] === true
            @test outside["result"]["structuredContent"]["status"] == "error"
            @test occursin("outside BMOPFTOOLS_MCP_ALLOWED_ROOTS",
                outside["result"]["structuredContent"]["error"]["message"])
        finally
            isopen(outside_io) && close(outside_io)
            rm(outside_path; force=true)
        end

        # Relative paths resolve against the first allowed root, not the
        # process working directory chosen by the MCP client.
        relative = cd(tempdir()) do
            mcp.mcp_handle_request(tool_call(
                17, "bmopf_parse", Dict("path" => "recipes/parse_case/input.json")))
        end
        @test get(relative["result"], "isError", false) === false
        @test relative["result"]["structuredContent"]["inputs"][1]["path"] == realpath(parse_path)
        missing_relative = mcp.mcp_handle_request(tool_call(
            18, "bmopf_parse", Dict("path" => "no/such/case.json")))["result"]
        @test missing_relative["isError"] === true
        @test occursin("relative paths resolve against the first allowed root",
            missing_relative["structuredContent"]["error"]["message"])

        # Parser errors keep only the first line instead of echoing file contents.
        not_json = mcp.mcp_handle_request(tool_call(
            19, "bmopf_parse", Dict("path" => joinpath(root, "README.md"))))["result"]
        @test not_json["isError"] === true
        @test !occursin('\n', not_json["structuredContent"]["error"]["message"])
        @test !occursin("<p align", not_json["structuredContent"]["error"]["message"])

        unknown_tool = mcp.mcp_handle_request(tool_call(13, "bmopf_solve", Dict()))
        @test unknown_tool["error"]["code"] == -32602

        @test mcp.mcp_handle_request(Dict{String,Any}(
            "jsonrpc" => "2.0", "method" => "ping")) === nothing
        @test mcp.mcp_handle_request(Dict{String,Any}(
            "jsonrpc" => "2.0", "method" => "notifications/progress",
            "params" => Dict{String,Any}("progress" => 1))) === nothing
        @test mcp.mcp_handle_request(Dict{String,Any}(
            "jsonrpc" => "2.0", "method" => "unknown/notification")) === nothing

        messages = [
            Dict{String,Any}("jsonrpc" => "2.0", "method" => "ping"),
            request(14, "initialize", Dict("protocolVersion" => "2025-11-25")),
            request(15, "tools/list"),
            tool_call(16, "bmopf_parse", Dict("path" => parse_path)),
        ]
        input = IOBuffer(join(vcat(JSON3.write.(messages),
            ["{not json", "[" * JSON3.write(request(20, "ping")) * "]"]), "\n") * "\n")
        output = IOBuffer()
        log = IOBuffer()
        @test mcp.main(; input=input, output=output, log=log) == 0
        @test occursin("allowed roots: " * realpath(root), String(take!(log)))
        responses = JSON3.read.(filter(!isempty, split(String(take!(output)), '\n')))
        @test length(responses) == 5
        @test responses[3].result.structuredContent.operation == "parse_case"
        @test responses[4].error.code == -32700
        @test responses[5].error.code == -32600
    end

    # OpenDSS decks: every referenced file must be inside an allowed root
    # before from_dss reads it, and each one is hashed into the inputs.
    swer_dir = joinpath(root, "test", "data", "SWER")
    withenv("BMOPFTOOLS_MCP_ALLOWED_ROOTS" => root) do
        swer = mcp.mcp_handle_request(tool_call(30, "bmopf_analyze",
            Dict("path" => joinpath(swer_dir, "Master.dss"))))["result"]
        @test get(swer, "isError", false) === false
        payload = swer["structuredContent"]
        @test payload["status"] == "completed"
        @test payload["result"]["network_name"] == joinpath("test", "data", "SWER", "Master")
        @test [input["role"] for input in payload["inputs"]] == ["case"; fill("case_include", 5)]
        @test any(f -> startswith(f["code"], "EMIT."), payload["result"]["findings"])
        @test JSONSchema.validate(schema, JSON3.read(JSON3.write(payload))) === nothing
        parsed_dss = mcp.mcp_handle_request(tool_call(31, "bmopf_parse",
            Dict("path" => "test/data/SWER/Master.dss")))["result"]["structuredContent"]
        @test parsed_dss["status"] == "completed"
        @test parsed_dss["result"]["component_counts"]["load"] >= 1
    end
    mktempdir() do scratch
        inside = mkpath(joinpath(scratch, "inside"))
        outside = mkpath(joinpath(scratch, "outside"))
        for file in readdir(swer_dir)
            endswith(file, ".dss") && cp(joinpath(swer_dir, file), joinpath(inside, file))
        end
        # A symlink inside the deck folder that resolves outside the allowed
        # roots is refused before from_dss opens anything.
        mv(joinpath(inside, "Loads.dss"), joinpath(outside, "Loads.dss"))
        symlink(joinpath(outside, "Loads.dss"), joinpath(inside, "Loads.dss"))
        arguments = Dict("path" => joinpath(inside, "Master.dss"))
        withenv("BMOPFTOOLS_MCP_ALLOWED_ROOTS" => inside) do
            rejected = mcp.mcp_handle_request(tool_call(32, "bmopf_analyze", arguments))["result"]
            @test rejected["isError"] === true
            message = rejected["structuredContent"]["error"]["message"]
            @test occursin("outside BMOPFTOOLS_MCP_ALLOWED_ROOTS", message)
            @test occursin(realpath(joinpath(outside, "Loads.dss")), message)
        end
        # The refused script is not opened: a file only it names stays unmentioned.
        write(joinpath(outside, "secret.dss"), "! not for the client\n")
        open(joinpath(outside, "Loads.dss"), "a") do io
            println(io, "Redirect secret.dss")
        end
        withenv("BMOPFTOOLS_MCP_ALLOWED_ROOTS" => inside) do
            rejected = mcp.mcp_handle_request(tool_call(34, "bmopf_analyze", arguments))["result"]
            @test rejected["isError"] === true
            @test !occursin("secret.dss", rejected["structuredContent"]["error"]["message"])
        end
        @test any(endswith("secret.dss"),
                  BMOPFTools._dss_referenced_files(joinpath(inside, "Master.dss")))
        # With both roots allowed, PowerIO itself still refuses an include that
        # escapes the deck's directory; the error carries its diagnostic code.
        separator = Sys.iswindows() ? ";" : ":"
        withenv("BMOPFTOOLS_MCP_ALLOWED_ROOTS" => inside * separator * outside) do
            refused = mcp.mcp_handle_request(tool_call(33, "bmopf_analyze", arguments))["result"]
            @test refused["isError"] === true
            @test refused["structuredContent"]["error"]["code"] == "dss_conversion_error"
            @test occursin("READ.DSS.INCLUDE_REFUSED", refused["structuredContent"]["error"]["message"])
            @test JSONSchema.validate(schema,
                JSON3.read(JSON3.write(refused["structuredContent"]))) === nothing
        end
    end

    # Every bundled example runs as advertised from the examples resource.
    withenv("BMOPFTOOLS_MCP_ALLOWED_ROOTS" => nothing) do
        listing = mcp.mcp_handle_request(request(40, "resources/read",
            Dict("uri" => "bmopf://examples")))
        examples = JSON3.read(only(listing["result"]["contents"])["text"], Dict{String,Any})
        @test examples["package_directory"] == pkgdir(BMOPFTools)
        @test length(examples["examples"]) == length(mcp.MCP_EXAMPLES)
        tool_names = Set(tool["name"] for tool in mcp.mcp_tool_definitions())
        for (index, example) in enumerate(examples["examples"])
            @test example["tool"] in tool_names
            response = mcp.mcp_handle_request(tool_call(40 + index, example["tool"],
                example["arguments"]))["result"]
            @test get(response, "isError", false) === false
            status = response["structuredContent"]["status"]
            @test status == (startswith(example["tool"], "bmopf_check_") ? "failed" : "completed")
        end
    end

    instructions = mcp.mcp_handle_request(request(50, "initialize"))["result"]["instructions"]
    @test occursin("never run a power-flow or OPF solver", instructions)
    @test occursin("OpenDSS", instructions)

    # A real child process: stdout carries only JSON-RPC lines, startup goes to
    # stderr, and relative paths do not depend on the launch directory.
    function run_server(cmd, messages)
        stderr_buffer = IOBuffer()
        input = join(JSON3.write.(messages), "\n") * "\n"
        stdout_text = cd(tempdir()) do
            read(pipeline(cmd; stdin=IOBuffer(input), stderr=stderr_buffer), String)
        end
        lines = filter(!isempty, split(stdout_text, '\n'))
        JSON3.read.(lines), String(take!(stderr_buffer))
    end
    smoke_messages = [
        request(1, "initialize", Dict("protocolVersion" => "2025-11-25")),
        Dict{String,Any}("jsonrpc" => "2.0", "method" => "notifications/initialized"),
        request(2, "tools/list"),
        tool_call(3, "bmopf_analyze", Dict("path" => "recipes/analyze_case/input.json")),
    ]
    function check_smoke(responses, log)
        @test length(responses) == 3
        @test responses[1].result.serverInfo.name == "bmopftools"
        @test length(responses[2].result.tools) == 6
        @test responses[3].result.structuredContent.status == "completed"
        @test occursin("allowed roots:", log)
    end
    julia = joinpath(Sys.BINDIR, Base.julia_exename())
    project = something(Base.active_project(), joinpath(root, "Project.toml"))
    module_cmd = addenv(
        `$julia --startup-file=no --project=$project -e "using BMOPFTools; exit(BMOPFTools.MCPServer.main())"`,
        "BMOPFTOOLS_MCP_ALLOWED_ROOTS" => root)
    check_smoke(run_server(module_cmd, smoke_messages)...)
    # The shell launcher needs an instantiated checkout environment.
    if !Sys.iswindows() && isfile(joinpath(root, "Manifest.toml"))
        launcher_cmd = addenv(`$(joinpath(root, "bin", "bmopf-mcp"))`,
            "JULIA" => julia, "BMOPFTOOLS_MCP_ALLOWED_ROOTS" => root)
        check_smoke(run_server(launcher_cmd, smoke_messages)...)
    end

    # A misconfigured allowlist fails at startup instead of on every call.
    withenv("BMOPFTOOLS_MCP_ALLOWED_ROOTS" => joinpath(root, "no-such-directory")) do
        log = IOBuffer()
        @test mcp.main(; input=IOBuffer(""), output=IOBuffer(), log=log) == 1
        @test occursin("not a directory", String(take!(log)))
    end

    @test isfile(joinpath(root, "bin", "bmopf-mcp"))
    @test (uperm(joinpath(root, "bin", "bmopf-mcp")) & 0o1) == 0o1

    # Launch surfaces: the thin script, the Pkg app entry, `julia -m`, and the
    # project-scoped Claude Code registration all reach the same server.
    @test occursin("BMOPFTools.MCPServer.main()",
        read(joinpath(root, "scripts", "bmopf_mcp.jl"), String))
    project = TOML.parsefile(joinpath(root, "Project.toml"))
    @test project["apps"]["bmopf-mcp"]["submodule"] == "MCPServer"
    @test isdefined(BMOPFTools, :MCPServer)
    if isdefined(Base, Symbol("@main"))
        @test hasmethod(mcp.main, Tuple{Vector{String}})
    end
    mcp_json = JSON3.read(read(joinpath(root, ".mcp.json"), String))
    server = mcp_json.mcpServers.bmopftools
    @test server.type == "stdio"
    @test server.command == "\${CLAUDE_PROJECT_DIR:-.}/bin/bmopf-mcp"
    @test isempty(server.args)

    # Resources and the default root come from the package directory at run
    # time, not from the precompile-time location of this file.
    @test mcp._mcp_root() == pkgdir(BMOPFTools)
    withenv("BMOPFTOOLS_MCP_ALLOWED_ROOTS" => nothing) do
        @test mcp._mcp_allowed_roots() == [realpath(pkgdir(BMOPFTools))]
    end
end
