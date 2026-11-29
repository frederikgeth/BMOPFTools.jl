# mcp/server.jl — the read-only MCP stdio adapter over the JSON execution
# interface. It is a transport adapter only: every tool maps to one reviewed
# `execute_*` operation and returns its execution envelope unchanged.

"""
    BMOPFTools.MCPServer

Read-only [Model Context Protocol](https://modelcontextprotocol.io) stdio server
over the curated JSON execution interface. Start it with `bin/bmopf-mcp` from a
checkout, with the `bmopf-mcp` app installed through `Pkg.Apps` (Julia 1.12+),
or with `julia -m BMOPFTools.MCPServer`. [`MCPServer.main`](@ref
BMOPFTools.MCPServer.main) runs the newline-delimited JSON-RPC loop.

Input files must lie inside the directories listed in
`BMOPFTOOLS_MCP_ALLOWED_ROOTS` (OS path separator), defaulting to the package
directory. The server never runs a solver, evaluates arbitrary Julia, or infers
source-to-target mappings.
"""
module MCPServer

using ..BMOPFTools: BMOPFTools, read_result, execute_case_parse,
    execute_analysis, execute_solution_verification, execute_finding_explanation,
    execute_contract, execution_error_response
using JSON3
using SHA: sha256

const MCP_PROTOCOL_VERSION = "2025-11-25"
const MCP_SUPPORTED_PROTOCOL_VERSIONS = Set([MCP_PROTOCOL_VERSION, "2025-06-18"])
const MCP_SERVER_NAME = "bmopftools"
const MCP_MANIFEST_URI = "bmopf://execution/manifest"
const MCP_RESPONSE_SCHEMA_URI = "bmopf://execution/response-schema"
const MCP_EXAMPLES_URI = "bmopf://examples"

# Bundled cases a first-time user can run, with ready tool arguments. Paths are
# relative to the package directory; entries whose files are missing (for
# example in a trimmed installation) are left out.
const MCP_EXAMPLES = [
    (id="analyze_small_network", tool="bmopf_analyze",
     description="Validate a small synthetic BMOPF network; the analysis completes with WARNING and INFO Findings to triage.",
     paths=Dict("path" => "recipes/analyze_case/input.json"), extra=Dict{String,Any}()),
    (id="analyze_opendss_swer", tool="bmopf_analyze",
     description="Import and validate an OpenDSS deck: an isolated single-wire earth-return feeder whose Master.dss redirects to five files.",
     paths=Dict("path" => "test/data/SWER/Master.dss"), extra=Dict{String,Any}()),
    (id="parse_incomplete_document", tool="bmopf_parse",
     description="Inventory a deliberately incomplete document: parsing completes although the document is not schema-valid.",
     paths=Dict("path" => "recipes/parse_case/input.json"), extra=Dict{String,Any}()),
    (id="verify_claimed_solution", tool="bmopf_verify_solution",
     description="Profile a result labeled LOCALLY_SOLVED that violates its case's voltage bounds.",
     paths=Dict("case_path" => "test/fixtures/negative/claimed-feasible-invalid-solution/network.json",
                "result_path" => "test/fixtures/negative/claimed-feasible-invalid-solution/claimed-solved-result.json"),
     extra=Dict{String,Any}()),
    (id="check_parallel_member_limits", tool="bmopf_check_parallel_member_limits",
     description="Merging two parallel lines into one aggregate loses their individual limits; the contract fails (PSK-000001).",
     paths=Dict("source_path" => "test/fixtures/negative/parallel-rating-outer-relaxation/source.json",
                "target_path" => "test/fixtures/negative/parallel-rating-outer-relaxation/transformed.json"),
     extra=Dict{String,Any}("member_ids" => ["l1", "l2"], "aggregate_id" => "leq")),
    (id="check_neutral_ground_reference", tool="bmopf_check_neutral_ground_reference",
     description="A transformation conflates neutral, ground and reference; the contract fails (PSK-000002).",
     paths=Dict("source_path" => "test/fixtures/negative/neutral-ground-reference-conflation/source.json",
                "target_path" => "test/fixtures/negative/neutral-ground-reference-conflation/transformed.json"),
     extra=Dict{String,Any}("bus_mapping" => Dict("source" => "source", "load" => "load"))),
    (id="explain_voltage_violation", tool="bmopf_explain_finding",
     description="Look up what the E.SOL.VOLT_VIOLATION code means.",
     paths=Dict{String,String}(), extra=Dict{String,Any}("code" => "E.SOL.VOLT_VIOLATION")),
]

function _mcp_examples()
    root = _mcp_root()
    examples = Dict{String,Any}[]
    for example in MCP_EXAMPLES
        files = Dict(key => joinpath(root, value) for (key, value) in example.paths)
        all(isfile, values(files)) || continue
        push!(examples, Dict{String,Any}(
            "id" => example.id,
            "tool" => example.tool,
            "description" => example.description,
            "arguments" => merge(Dict{String,Any}(files), example.extra),
        ))
    end
    Dict{String,Any}(
        "package_directory" => root,
        "note" => "Example paths lie in the package directory, which tools may read only " *
            "when BMOPFTOOLS_MCP_ALLOWED_ROOTS is unset or includes it.",
        "examples" => examples,
    )
end

# Resolved at run time, not precompile time, so an installed package that is
# moved or relocated still finds its own files.
_mcp_root() = pkgdir(BMOPFTools)
_mcp_server_version() = string(pkgversion(BMOPFTools))

function mcp_response(request_id, result::AbstractDict)
    Dict{String,Any}("jsonrpc" => "2.0", "id" => request_id, "result" => result)
end

function mcp_error_response(request_id, code::Int, message::AbstractString)
    Dict{String,Any}(
        "jsonrpc" => "2.0",
        "id" => request_id,
        "error" => Dict{String,Any}("code" => code, "message" => String(message)),
    )
end

const MCP_READ_ONLY_ANNOTATIONS = Dict{String,Any}(
    "readOnlyHint" => true,
    "destructiveHint" => false,
    "idempotentHint" => true,
    "openWorldHint" => false,
)

const MCP_ENVELOPE_NOTE = (
    " Returns the versioned BMOPFTools execution envelope (JSON Schema: resource " *
    "bmopf://execution/response-schema); status `error` means nothing was evaluated."
)

function _mcp_tool(name, title, description, properties, required)
    Dict{String,Any}(
        "name" => name,
        "title" => title,
        "description" => description * MCP_ENVELOPE_NOTE,
        "annotations" => merge(Dict{String,Any}("title" => title), MCP_READ_ONLY_ANNOTATIONS),
        "inputSchema" => Dict{String,Any}(
            "type" => "object", "additionalProperties" => false,
            "required" => collect(required),
            "properties" => properties,
        ),
    )
end

function mcp_tool_definitions()
    path_property(what; dss::Bool=true) = Dict{String,Any}(
        "type" => "string",
        "minLength" => 1,
        "description" => "Path to the $what: " *
            (dss ? "a BMOPF JSON file, or an OpenDSS deck (`.dss`, e.g. Master.dss; files it " *
                "redirects to or reads must also lie inside an allowed root). " : "a JSON file. ") *
            "Prefer an absolute path; a relative " *
            "path is resolved against the first allowed root (the BMOPFTools checkout " *
            "unless BMOPFTOOLS_MCP_ALLOWED_ROOTS is set). The file must lie inside an allowed root.",
    )
    time_index = Dict{String,Any}(
        "type" => "integer", "minimum" => 1, "default" => 1,
        "description" => "1-based snapshot index for time-series cases; ignored for snapshot cases.",
    )
    tolerance_properties = Dict{String,Any}(
        "atol" => Dict{String,Any}("type" => "number", "minimum" => 0, "default" => 1e-9,
            "description" => "Absolute comparison tolerance."),
        "rtol" => Dict{String,Any}("type" => "number", "minimum" => 0, "default" => 1e-8,
            "description" => "Relative comparison tolerance."),
    )
    contract_note = " The contract status is passed, failed, inapplicable, or indeterminate; " *
        "report it with the checked and unassessed dimensions and never convert " *
        "inapplicable or indeterminate into a pass or failure. Mappings are never inferred."
    [
        _mcp_tool(
            "bmopf_parse",
            "Parse and inventory a BMOPF case",
            "Decode one case (BMOPF JSON, or an OpenDSS deck converted with from_dss), apply supported migrations and terminal " *
            "normalization, and return component counts, time-series detection, and " *
            "migration notes. Runs no schema, domain, or readiness checks: a completed " *
            "parse does not mean the case is valid. Use bmopf_analyze for validation.",
            Dict{String,Any}("path" => path_property("case")),
            ("path",),
        ),
        _mcp_tool(
            "bmopf_analyze",
            "Validate and analyze a BMOPF case",
            "Run the full BMOPFTools validation and analysis battery on one case (BMOPF " *
            "JSON, or an OpenDSS deck, whose conversion diagnostics become Findings) and return the severity summary plus every Finding (stable code, " *
            "severity, component, message, detail). Status `completed` means the " *
            "analysis ran; ERROR and WARNING Findings still describe problems in the case. " *
            "By default (detail=summary) the bulky per-section analysis data is omitted; " *
            "request specific sections with result_sections, or detail=full for all of them. " *
            "Never runs a power-flow or OPF solver and cannot solve a case.",
            Dict{String,Any}(
                "path" => path_property("case"),
                "time_index" => time_index,
                "spatial_enabled" => Dict{String,Any}("type" => "boolean", "default" => true,
                    "description" => "Set false to skip all geospatial analysis; other diagnostics still run."),
                "detail" => Dict{String,Any}(
                    "type" => "string", "enum" => ["summary", "full"], "default" => "summary",
                    "description" => "summary: severity counts, all Findings, and only the " *
                        "result sections named in result_sections. full: every result section " *
                        "(can be hundreds of kilobytes for real feeders).",
                ),
                "result_sections" => Dict{String,Any}(
                    "type" => "array", "uniqueItems" => true,
                    "items" => Dict{String,Any}("type" => "string", "minLength" => 1),
                    "description" => "With detail=summary, analysis result sections to include, " *
                        "for example connectivity, voltage_levels, domain_rules, or assessment. " *
                        "An unknown name returns an error listing every available section.",
                ),
            ),
            ("path",),
        ),
        _mcp_tool(
            "bmopf_verify_solution",
            "Verify a solver result against its case",
            "Independently profile an existing OPF or power-flow result JSON against its " *
            "BMOPF case (bounds, residuals, references) without running a solver. Report " *
            "the solver termination status separately from the recomputed E.SOL/W.SOL/I.SOL " *
            "Findings: an `optimal` label is not proof of validity. This server cannot " *
            "produce a result file; it must come from a prior solve.",
            Dict{String,Any}(
                "case_path" => path_property("case"),
                "result_path" => path_property("solver result"; dss=false),
                "time_index" => time_index,
            ),
            ("case_path", "result_path"),
        ),
        _mcp_tool(
            "bmopf_explain_finding",
            "Explain a BMOPFTools Finding code",
            "Look up the canonical meaning and provenance of one stable BMOPFTools Finding " *
            "code in the offline registry. This explains the code class only; it does not " *
            "diagnose a particular case or prescribe a repair. Codes from other packages " *
            "(for example PowerIO EMIT.*) return an unknown_finding_code error.",
            Dict{String,Any}(
                "code" => Dict{String,Any}("type" => "string", "minLength" => 1,
                    "description" => "Stable Finding code, for example E.SOL.VOLT_VIOLATION."),
            ),
            ("code",),
        ),
        _mcp_tool(
            "bmopf_check_parallel_member_limits",
            "Check parallel-member limit preservation",
            "Evaluate the reviewed scalar parallel_member_limit_preservation contract " *
            "(PSK-000001): whether merging the declared source member lines into one target " *
            "aggregate line preserves their individual limits." * contract_note,
            merge(Dict{String,Any}(
                "source_path" => path_property("source case"),
                "target_path" => path_property("transformed target case"),
                "member_ids" => Dict{String,Any}(
                    "type" => "array", "minItems" => 1, "uniqueItems" => true,
                    "items" => Dict{String,Any}("type" => "string", "minLength" => 1),
                    "description" => "Line IDs of the parallel members in the source case.",
                ),
                "aggregate_id" => Dict{String,Any}("type" => "string", "minLength" => 1,
                    "description" => "Line ID of the aggregate in the target case."),
            ), tolerance_properties),
            ("source_path", "target_path", "member_ids", "aggregate_id"),
        ),
        _mcp_tool(
            "bmopf_check_neutral_ground_reference",
            "Check neutral, ground, and reference preservation",
            "Evaluate the reviewed neutral_ground_reference_preservation contract " *
            "(PSK-000002): whether a transformation preserves neutral identity and " *
            "continuity, perfect and finite grounding, and source-reference relations " *
            "under an explicit bus mapping." * contract_note,
            merge(Dict{String,Any}(
                "source_path" => path_property("source case"),
                "target_path" => path_property("transformed target case"),
                "bus_mapping" => Dict{String,Any}(
                    "type" => "object", "minProperties" => 1,
                    "additionalProperties" => Dict{String,Any}("type" => "string", "minLength" => 1),
                    "description" => "Object mapping each source bus ID to its target bus ID.",
                ),
            ), tolerance_properties),
            ("source_path", "target_path", "bus_mapping"),
        ),
    ]
end

const MCP_TOOL_OPERATIONS = Dict{String,String}(
    "bmopf_parse" => "parse_case",
    "bmopf_analyze" => "analyze_case",
    "bmopf_verify_solution" => "verify_solution",
    "bmopf_explain_finding" => "explain_finding",
    "bmopf_check_parallel_member_limits" => "check_contract",
    "bmopf_check_neutral_ground_reference" => "check_contract",
)

function _mcp_resource(uri::String, name::String, description::String)
    Dict{String,Any}(
        "uri" => uri,
        "name" => name,
        "description" => description,
        "mimeType" => "application/json",
    )
end

function mcp_resources()
    [
        _mcp_resource(
            MCP_MANIFEST_URI,
            "BMOPFTools executable-knowledge manifest",
            "Package identity, record counts, and source hashes for the executable surface.",
        ),
        _mcp_resource(
            MCP_RESPONSE_SCHEMA_URI,
            "BMOPFTools execution-response schema",
            "JSON Schema for every structured MCP tool result.",
        ),
        _mcp_resource(
            MCP_EXAMPLES_URI,
            "BMOPFTools example cases",
            "Bundled BMOPF and OpenDSS cases with ready-to-use tool arguments, for trying each tool.",
        ),
    ]
end

function _mcp_allowed_roots()
    raw = get(ENV, "BMOPFTOOLS_MCP_ALLOWED_ROOTS", "")
    candidates = if isempty(raw)
        [_mcp_root()]
    else
        split(raw, Sys.iswindows() ? ';' : ':'; keepempty=false)
    end
    roots = String[]
    for candidate in candidates
        path = abspath(candidate)
        isdir(path) || throw(ArgumentError("MCP allowed root is not a directory: $candidate"))
        push!(roots, realpath(path))
    end
    isempty(roots) && throw(ArgumentError("BMOPFTOOLS_MCP_ALLOWED_ROOTS names no directories"))
    unique(roots)
end

function _mcp_path_is_within(path::String, root::String)
    relative = try
        relpath(path, root)
    catch
        return false
    end
    relative != ".." && !startswith(relative, "..$(Base.Filesystem.path_separator)")
end

# Relative paths resolve against the first allowed root, never against the
# server process's working directory, which the MCP client chooses.
function _mcp_existing_file(value, label::String)
    value isa AbstractString && !isempty(value) || throw(ArgumentError(
        "$label must be a nonempty local path"))
    roots = _mcp_allowed_roots()
    raw = expanduser(String(value))
    candidate = isabspath(raw) ? raw : abspath(joinpath(first(roots), raw))
    isfile(candidate) || throw(ArgumentError(
        "$label does not exist: $value (resolved to $candidate; relative paths " *
        "resolve against the first allowed root, $(first(roots)))"))
    path = realpath(candidate)
    any(root -> _mcp_path_is_within(path, root), roots) ||
        throw(ArgumentError(
            "$label is outside BMOPFTOOLS_MCP_ALLOWED_ROOTS: $value " *
            "(allowed roots: $(join(roots, ", ")))"))
    path
end

# Read a case file (BMOPF JSON or OpenDSS deck). For a deck, every file it
# refers to must lie inside an allowed root *before* `from_dss` opens them; the
# referenced files are hashed into the response inputs as `<role>_include`.
function _mcp_case(path::String, role::String)
    roots = _mcp_allowed_roots()
    references = BMOPFTools._execution_case_references(path)
    outside = filter(ref -> !any(root -> _mcp_path_is_within(ref, root), roots), references)
    isempty(outside) || throw(ArgumentError(
        "$role deck refers to file(s) outside BMOPFTOOLS_MCP_ALLOWED_ROOTS: " *
        join(outside, ", ")))
    containing = first(filter(root -> _mcp_path_is_within(path, root), roots))
    name = splitext(relpath(path, containing))[1]
    net = BMOPFTools._execution_load_case(path; name=name)
    inputs = [_mcp_input(role, path); [_mcp_input("$(role)_include", ref) for ref in references]]
    net, inputs
end

function _mcp_input(role::String, path::String)
    Dict{String,Any}(
        "role" => role,
        "path" => path,
        "sha256" => bytes2hex(sha256(read(path))),
    )
end

function _mcp_require_keys(arguments::AbstractDict, required::Tuple, optional::Tuple=())
    allowed = Set(vcat(collect(required), collect(optional)))
    unknown = sort!(String.(collect(setdiff(Set(string.(keys(arguments))), allowed))))
    isempty(unknown) || throw(ArgumentError("unsupported tool argument(s): " * join(unknown, ", ")))
    missing = [key for key in required if !haskey(arguments, key)]
    isempty(missing) || throw(ArgumentError("missing tool argument(s): " * join(missing, ", ")))
end

function _mcp_string(arguments::AbstractDict, key::String)
    value = get(arguments, key, nothing)
    value isa AbstractString && !isempty(value) || throw(ArgumentError(
        "$key must be a nonempty string"))
    String(value)
end

function _mcp_time_index(arguments::AbstractDict)
    value = get(arguments, "time_index", 1)
    value isa Integer && !(value isa Bool) && value >= 1 || throw(ArgumentError(
        "time_index must be an integer of at least 1"))
    Int(value)
end

function _mcp_tolerance(arguments::AbstractDict, key::String, default::Float64)
    value = get(arguments, key, default)
    value isa Real && !(value isa Bool) && value >= 0 || throw(ArgumentError(
        "$key must be a nonnegative number"))
    Float64(value)
end

function _mcp_string_vector(arguments::AbstractDict, key::String)
    value = get(arguments, key, nothing)
    value isa AbstractVector && !isempty(value) &&
        all(item -> item isa AbstractString && !isempty(item), value) ||
        throw(ArgumentError("$key must be a nonempty string array"))
    values = String.(value)
    length(unique(values)) == length(values) || throw(ArgumentError(
        "$key entries must be unique"))
    values
end

function _mcp_string_mapping(arguments::AbstractDict, key::String)
    value = get(arguments, key, nothing)
    value isa AbstractDict && !isempty(value) || throw(ArgumentError(
        "$key must be a nonempty object"))
    result = Dict{String,String}()
    for (source, target) in value
        source isa AbstractString && !isempty(source) || throw(ArgumentError(
            "$key keys must be nonempty strings"))
        target isa AbstractString && !isempty(target) || throw(ArgumentError(
            "$key values must be nonempty strings"))
        result[String(source)] = String(target)
    end
    result
end

# MCP defaults to a compact analysis (summary and Findings) because the payload
# enters a model's context; `detail = "full"` restores every result section.
function _mcp_result_sections(arguments::AbstractDict)
    detail = get(arguments, "detail", "summary")
    detail in ("summary", "full") || throw(ArgumentError(
        "detail must be \"summary\" or \"full\""))
    if !haskey(arguments, "result_sections")
        return detail == "full" ? nothing : String[]
    end
    detail == "full" && throw(ArgumentError(
        "result_sections applies only with detail \"summary\""))
    value = arguments["result_sections"]
    value isa AbstractVector && all(item -> item isa AbstractString && !isempty(item), value) ||
        throw(ArgumentError("result_sections must be an array of nonempty strings"))
    sections = String.(value)
    length(unique(sections)) == length(sections) || throw(ArgumentError(
        "result_sections entries must be unique"))
    sections
end

function mcp_execute_tool(name::String, arguments::AbstractDict)
    if name == "bmopf_parse"
        _mcp_require_keys(arguments, ("path",))
        path = _mcp_existing_file(_mcp_string(arguments, "path"), "case path")
        net, inputs = _mcp_case(path, "case")
        return execute_case_parse(net; inputs=inputs)
    elseif name == "bmopf_analyze"
        _mcp_require_keys(arguments, ("path",),
            ("time_index", "spatial_enabled", "detail", "result_sections"))
        spatial_enabled = get(arguments, "spatial_enabled", true)
        spatial_enabled isa Bool || throw(ArgumentError("spatial_enabled must be a boolean"))
        result_sections = _mcp_result_sections(arguments)
        path = _mcp_existing_file(_mcp_string(arguments, "path"), "case path")
        net, inputs = _mcp_case(path, "case")
        return execute_analysis(
            net;
            t_index=_mcp_time_index(arguments),
            spatial_enabled=spatial_enabled,
            result_sections=result_sections,
            inputs=inputs,
        )
    elseif name == "bmopf_verify_solution"
        _mcp_require_keys(arguments, ("case_path", "result_path"), ("time_index",))
        case_path = _mcp_existing_file(_mcp_string(arguments, "case_path"), "case path")
        result_path = _mcp_existing_file(_mcp_string(arguments, "result_path"), "result path")
        net, inputs = _mcp_case(case_path, "case")
        return execute_solution_verification(
            net,
            read_result(result_path);
            t_index=_mcp_time_index(arguments),
            inputs=[inputs; _mcp_input("result", result_path)],
        )
    elseif name == "bmopf_explain_finding"
        _mcp_require_keys(arguments, ("code",))
        return execute_finding_explanation(_mcp_string(arguments, "code"))
    elseif name == "bmopf_check_parallel_member_limits"
        _mcp_require_keys(
            arguments,
            ("source_path", "target_path", "member_ids", "aggregate_id"),
            ("atol", "rtol"),
        )
        source_path = _mcp_existing_file(_mcp_string(arguments, "source_path"), "source path")
        target_path = _mcp_existing_file(_mcp_string(arguments, "target_path"), "target path")
        source, source_inputs = _mcp_case(source_path, "source")
        target, target_inputs = _mcp_case(target_path, "target")
        return execute_contract(
            "parallel_member_limit_preservation",
            source,
            target;
            parameters=Dict{String,Any}(
                "member_ids" => _mcp_string_vector(arguments, "member_ids"),
                "aggregate_id" => _mcp_string(arguments, "aggregate_id"),
                "atol" => _mcp_tolerance(arguments, "atol", 1e-9),
                "rtol" => _mcp_tolerance(arguments, "rtol", 1e-8),
            ),
            inputs=[source_inputs; target_inputs],
        )
    elseif name == "bmopf_check_neutral_ground_reference"
        _mcp_require_keys(
            arguments,
            ("source_path", "target_path", "bus_mapping"),
            ("atol", "rtol"),
        )
        source_path = _mcp_existing_file(_mcp_string(arguments, "source_path"), "source path")
        target_path = _mcp_existing_file(_mcp_string(arguments, "target_path"), "target path")
        source, source_inputs = _mcp_case(source_path, "source")
        target, target_inputs = _mcp_case(target_path, "target")
        return execute_contract(
            "neutral_ground_reference_preservation",
            source,
            target;
            parameters=Dict{String,Any}(
                "bus_mapping" => _mcp_string_mapping(arguments, "bus_mapping"),
                "atol" => _mcp_tolerance(arguments, "atol", 1e-9),
                "rtol" => _mcp_tolerance(arguments, "rtol", 1e-8),
            ),
            inputs=[source_inputs; target_inputs],
        )
    end
    throw(ArgumentError("unknown tool: $name"))
end

function _mcp_tool_result(payload::AbstractDict; is_error::Bool=false)
    result = Dict{String,Any}(
        "content" => [Dict{String,Any}(
            "type" => "text",
            "text" => JSON3.write(payload),
        )],
        "structuredContent" => payload,
    )
    is_error && (result["isError"] = true)
    result
end

function _mcp_read_resource(uri)
    if uri == MCP_MANIFEST_URI
        return mcp_resources()[1], read(joinpath(_mcp_root(), "generated", "executable-knowledge-manifest.json"), String)
    elseif uri == MCP_RESPONSE_SCHEMA_URI
        return mcp_resources()[2], read(joinpath(_mcp_root(), "schemas", "execution-response.schema.json"), String)
    elseif uri == MCP_EXAMPLES_URI
        return mcp_resources()[3], JSON3.write(_mcp_examples())
    end
    nothing
end

# Keep only the first line: parser errors otherwise echo the start of the
# offending file into the response.
function _mcp_error_message(exception)
    _mcp_truncate(first(split(sprint(showerror, exception), '\n')))
end

_mcp_truncate(message) = length(message) > 2000 ? first(message, 2000) * "…" : String(message)

function _mcp_handle_request(request::AbstractDict)
    method = get(request, "method", nothing)
    request_id = get(request, "id", nothing)
    params = get(request, "params", Dict{String,Any}())
    params isa AbstractDict || return mcp_error_response(request_id, -32602, "params must be an object")

    if method == "initialize"
        requested = get(params, "protocolVersion", nothing)
        protocol = requested in MCP_SUPPORTED_PROTOCOL_VERSIONS ? requested : MCP_PROTOCOL_VERSION
        return mcp_response(request_id, Dict{String,Any}(
            "protocolVersion" => protocol,
            "capabilities" => Dict{String,Any}(
                "tools" => Dict("listChanged" => false),
                "resources" => Dict("subscribe" => false, "listChanged" => false),
            ),
            "serverInfo" => Dict("name" => MCP_SERVER_NAME, "version" => _mcp_server_version()),
            "instructions" => (
                "Use BMOPFTools tools for case-specific execution on local BMOPF JSON files or OpenDSS decks. " *
                "These tools never run a power-flow or OPF solver: they validate cases, check supplied " *
                "results and evaluate preservation contracts. Say so if asked to solve. " *
                "The bmopf://examples resource lists bundled cases with ready tool arguments. " *
                "Pass absolute paths inside the allowed roots; relative paths resolve against the first root. " *
                "Parse completion is not validation; " *
                "Finding severity, solver termination, execution status, and scientific-contract status are distinct. " *
                "Match Findings by stable code, not message text. " *
                "These tools never run a solver or infer source-to-target mappings. " *
                "Use multi-graph-book for scientific retrieval and evidence interpretation."
            ),
        ))
    elseif method in ("notifications/initialized", "notifications/cancelled")
        return nothing
    elseif method == "ping"
        return mcp_response(request_id, Dict{String,Any}())
    elseif method == "tools/list"
        return mcp_response(request_id, Dict{String,Any}("tools" => mcp_tool_definitions()))
    elseif method == "resources/list"
        return mcp_response(request_id, Dict{String,Any}("resources" => mcp_resources()))
    elseif method == "resources/read"
        resource = _mcp_read_resource(get(params, "uri", nothing))
        resource === nothing && return mcp_error_response(request_id, -32002, "unknown resource URI")
        definition, contents = resource
        return mcp_response(request_id, Dict{String,Any}(
            "contents" => [merge(definition, Dict{String,Any}("text" => contents))],
        ))
    elseif method == "tools/call"
        name = get(params, "name", nothing)
        name isa AbstractString || return mcp_error_response(request_id, -32602, "tool name must be a string")
        haskey(MCP_TOOL_OPERATIONS, String(name)) ||
            return mcp_error_response(request_id, -32602, "unknown tool: $name")
        arguments = get(params, "arguments", Dict{String,Any}())
        arguments isa AbstractDict || return mcp_error_response(request_id, -32602, "tool arguments must be an object")
        try
            payload = mcp_execute_tool(String(name), arguments)
            return mcp_response(request_id, _mcp_tool_result(payload))
        catch exception
            summary_code, summary = BMOPFTools._execution_error_summary(exception)
            message = _mcp_truncate(summary)
            operation = MCP_TOOL_OPERATIONS[String(name)]
            contract_id = if name == "bmopf_check_parallel_member_limits"
                "parallel_member_limit_preservation"
            elseif name == "bmopf_check_neutral_ground_reference"
                "neutral_ground_reference_preservation"
            else
                nothing
            end
            code = summary_code == "execution_error" ? "mcp_tool_error" : summary_code
            payload = execution_error_response(
                message;
                code=code,
                operation=operation,
                contract_id=contract_id,
            )
            return mcp_response(request_id, _mcp_tool_result(payload; is_error=true))
        end
    end
    mcp_error_response(request_id, -32601, "method not found: $method")
end

function mcp_handle_request(request::AbstractDict)
    response = _mcp_handle_request(request)
    haskey(request, "id") ? response : nothing
end

function _mcp_handle_line(line::AbstractString)
    parsed = try
        JSON3.read(line)
    catch
        return mcp_error_response(nothing, -32700, "parse error: line is not valid JSON")
    end
    parsed isa JSON3.Object || return mcp_error_response(
        nothing, -32600, "invalid request: expected one JSON-RPC request object (batches are not supported)")
    request = JSON3.read(line, Dict{String,Any})
    try
        mcp_handle_request(request)
    catch exception
        mcp_error_response(get(request, "id", nothing), -32603,
            "internal error: " * _mcp_error_message(exception))
    end
end

"""
    MCPServer.main(; input=stdin, output=stdout, log=stderr) -> Int

Run the MCP stdio loop: read one JSON-RPC message per line from `input` and
write each response as one line to `output`. Startup information and
configuration errors go to `log`. Returns `0` at end of input, or `1` without
reading any input when `BMOPFTOOLS_MCP_ALLOWED_ROOTS` names a missing directory.
"""
function main(; input::IO=stdin, output::IO=stdout, log::IO=stderr)::Int
    # Fail fast on a misconfigured allowlist so the client reports a startup
    # error instead of every tool call failing.
    roots = try
        _mcp_allowed_roots()
    catch exception
        println(log, "bmopf-mcp: ", _mcp_error_message(exception))
        return 1
    end
    println(log, "bmopf-mcp $(_mcp_server_version()): allowed roots: ", join(roots, ", "))
    for line in eachline(input)
        isempty(strip(line)) && continue
        result = _mcp_handle_line(line)
        result === nothing && continue
        JSON3.write(output, result)
        println(output)
        flush(output)
    end
    0
end

# Entry point for `julia -m BMOPFTools.MCPServer` and the `bmopf-mcp` Pkg app.
# `@main` exists from Julia 1.11; `@static` keeps the macro unexpanded on 1.10.
@static if isdefined(Base, Symbol("@main"))
    function (@main)(args)
        isempty(args) || println(stderr, "bmopf-mcp: ignoring arguments: ", join(args, " "))
        return main()
    end
end

end # module MCPServer
