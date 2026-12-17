#!/usr/bin/env julia

using BMOPFTools
using JSON3
using SHA

const _CLI_USAGE = """
Usage:
  bmopf check-contract parallel_member_limit_preservation \\
    --source SOURCE.json --target TARGET.json \\
    --member-id LINE_ID --member-id LINE_ID --aggregate-id LINE_ID \\
    [--atol VALUE] [--rtol VALUE] [--pretty]

  bmopf check-contract neutral_ground_reference_preservation \\
    --source SOURCE.json --target TARGET.json \\
    --bus-map SOURCE_BUS=TARGET_BUS --bus-map SOURCE_BUS=TARGET_BUS \\
    [--atol VALUE] [--rtol VALUE] [--pretty]

  bmopf analyze-case --input CASE.json [--time-index INTEGER] [--no-spatial] \\
    [--terminal-usage-ledger] [--detail full|summary] [--section NAME ...] \\
    [--max-list-items INTEGER] [--config CONFIG.toml] [--pretty]

  bmopf parse-case --input CASE.json [--pretty]

  bmopf verify-solution --case CASE.json --result RESULT.json \\
    [--time-index INTEGER] [--detail full|summary] [--section NAME ...] \\
    [--max-list-items INTEGER] [--config CONFIG.toml] [--operability] [--pretty]
    (RESULT.json is an OPF solution exchange file, format
    BMOPFTools.opf_solution/1, or a result written by write_result)

  bmopf explain-finding FINDING_CODE [--pretty]

CASE, SOURCE and TARGET may be BMOPF JSON or an OpenDSS deck (`.dss`); a deck's
redirected and data files are hashed into the response inputs. --detail summary
returns the severity summary and every Finding without the per-section data;
--section NAME adds one section back (verify-solution always keeps the verdict).
--config CONFIG.toml overrides config/default.toml keys (strictly checked) and is
hashed into the inputs. --operability also runs check_operability on the solved
point (result.results.verdict.operability); it never changes the feasibility
status.

The command writes one execution-response JSON object to stdout. Diagnostics
and usage errors are written to stderr. Exit codes are 0 for a completed
operation, 2 for an invalid request, and 1 for an input or execution failure. A
completed contract may itself report passed, failed, inapplicable, or
indeterminate status. A completed analysis or verification may contain ERROR
Findings without turning the operation status into an error. Finding
explanation is a deterministic offline catalog lookup, not diagnosis. A
completed parse means only that supported ingest and normalization ran; it is
not schema validation or analysis.
"""
const _CLI_CONTRACT_IDS = (
    "neutral_ground_reference_preservation",
    "parallel_member_limit_preservation",
)

function _cli_bus_mapping(value::String)
    pair = split(value, "="; limit=2, keepempty=true)
    length(pair) == 2 && all(!isempty, pair) || throw(ArgumentError(
        "--bus-map must have the form SOURCE_BUS=TARGET_BUS"))
    String(pair[1]) => String(pair[2])
end

function _cli_parse_contract(args::Vector{String})
    length(args) >= 2 || throw(ArgumentError("missing contract ID"))
    contract_id = args[2]
    contract_id in _CLI_CONTRACT_IDS || throw(ArgumentError(
        "unsupported contract '$contract_id'; supported contracts: " *
        join(_CLI_CONTRACT_IDS, ", ")))
    source = nothing
    target = nothing
    member_ids = String[]
    aggregate_id = nothing
    bus_mapping = Dict{String,String}()
    atol = 1e-9
    rtol = 1e-8
    pretty = false
    index = 3
    while index <= length(args)
        flag = args[index]
        if flag == "--pretty"
            pretty = true
            index += 1
            continue
        end
        index < length(args) || throw(ArgumentError("missing value for $flag"))
        value = args[index + 1]
        if flag == "--source"
            source === nothing || throw(ArgumentError("--source may be supplied only once"))
            source = value
        elseif flag == "--target"
            target === nothing || throw(ArgumentError("--target may be supplied only once"))
            target = value
        elseif flag == "--member-id"
            push!(member_ids, value)
        elseif flag == "--aggregate-id"
            aggregate_id === nothing || throw(ArgumentError(
                "--aggregate-id may be supplied only once"))
            aggregate_id = value
        elseif flag == "--bus-map"
            source_id, target_id = _cli_bus_mapping(value)
            haskey(bus_mapping, source_id) && throw(ArgumentError(
                "--bus-map source '$source_id' may be supplied only once"))
            bus_mapping[source_id] = target_id
        elseif flag == "--atol"
            atol = tryparse(Float64, value)
            atol === nothing && throw(ArgumentError("--atol must be numeric"))
        elseif flag == "--rtol"
            rtol = tryparse(Float64, value)
            rtol === nothing && throw(ArgumentError("--rtol must be numeric"))
        else
            throw(ArgumentError("unknown option '$flag'"))
        end
        index += 2
    end
    source === nothing && throw(ArgumentError("--source is required"))
    target === nothing && throw(ArgumentError("--target is required"))
    if contract_id == "parallel_member_limit_preservation"
        isempty(member_ids) && throw(ArgumentError(
            "at least one --member-id is required"))
        aggregate_id === nothing && throw(ArgumentError("--aggregate-id is required"))
        isempty(bus_mapping) || throw(ArgumentError(
            "--bus-map is not valid for $contract_id"))
    else
        isempty(bus_mapping) && throw(ArgumentError(
            "at least one --bus-map is required"))
        isempty(member_ids) || throw(ArgumentError(
            "--member-id is not valid for $contract_id"))
        aggregate_id === nothing || throw(ArgumentError(
            "--aggregate-id is not valid for $contract_id"))
    end
    (
        operation="check_contract",
        contract_id=contract_id,
        source=String(source),
        target=String(target),
        member_ids=member_ids,
        aggregate_id=aggregate_id === nothing ? nothing : String(aggregate_id),
        bus_mapping=bus_mapping,
        atol=Float64(atol),
        rtol=Float64(rtol),
        pretty=pretty,
    )
end

# `--detail summary` with no `--section` returns no sections; `--section`
# alone implies summary; neither returns every section.
function _cli_result_sections(detail, sections::Vector{String})
    detail == "full" && !isempty(sections) && throw(ArgumentError(
        "--section applies only with --detail summary"))
    length(unique(sections)) == length(sections) ||
        throw(ArgumentError("--section names must be unique"))
    (detail == "summary" || !isempty(sections)) ? sections : nothing
end

function _cli_parse_analysis(args::Vector{String})
    input = nothing
    t_index = 1
    spatial_enabled = true
    terminal_usage_ledger = false
    detail = nothing
    sections = String[]
    max_list_items = nothing
    config_path = nothing
    pretty = false
    index = 2
    while index <= length(args)
        flag = args[index]
        if flag == "--no-spatial"
            spatial_enabled || throw(ArgumentError("--no-spatial may be supplied only once"))
            spatial_enabled = false
            index += 1
            continue
        end
        if flag == "--terminal-usage-ledger"
            terminal_usage_ledger &&
                throw(ArgumentError("--terminal-usage-ledger may be supplied only once"))
            terminal_usage_ledger = true
            index += 1
            continue
        end
        if flag == "--pretty"
            pretty = true
            index += 1
            continue
        end
        index < length(args) || throw(ArgumentError("missing value for $flag"))
        value = args[index + 1]
        if flag == "--input"
            input === nothing || throw(ArgumentError("--input may be supplied only once"))
            input = value
        elseif flag == "--max-list-items"
            max_list_items === nothing || throw(ArgumentError("--max-list-items may be supplied only once"))
            parsed_limit = tryparse(Int, value)
            parsed_limit !== nothing && parsed_limit >= 0 || throw(ArgumentError(
                "--max-list-items must be an integer of at least 0"))
            max_list_items = parsed_limit
        elseif flag == "--time-index"
            parsed_index = tryparse(Int, value)
            parsed_index !== nothing && parsed_index >= 1 || throw(ArgumentError(
                "--time-index must be an integer of at least 1"))
            t_index = parsed_index
        elseif flag == "--detail"
            detail === nothing || throw(ArgumentError("--detail may be supplied only once"))
            value in ("full", "summary") || throw(ArgumentError(
                "--detail must be full or summary"))
            detail = value
        elseif flag == "--section"
            isempty(value) && throw(ArgumentError("--section requires a nonempty name"))
            push!(sections, value)
        elseif flag == "--config"
            config_path === nothing || throw(ArgumentError("--config may be supplied only once"))
            config_path = value
        else
            throw(ArgumentError("unknown option '$flag'"))
        end
        index += 2
    end
    input === nothing && throw(ArgumentError("--input is required"))
    (operation="analyze_case", input=String(input), t_index=t_index,
     spatial_enabled=spatial_enabled, terminal_usage_ledger=terminal_usage_ledger,
     result_sections=_cli_result_sections(detail, sections),
     max_list_items=something(max_list_items, BMOPFTools._DEFAULT_MAX_LIST_ITEMS),
     config_path=config_path, pretty=pretty)
end

function _cli_parse_case(args::Vector{String})
    input = nothing
    pretty = false
    index = 2
    while index <= length(args)
        flag = args[index]
        if flag == "--pretty"
            pretty && throw(ArgumentError("--pretty may be supplied only once"))
            pretty = true
            index += 1
            continue
        end
        index < length(args) || throw(ArgumentError("missing value for $flag"))
        value = args[index + 1]
        if flag == "--input"
            input === nothing || throw(ArgumentError("--input may be supplied only once"))
            input = value
        else
            throw(ArgumentError("unknown option '$flag'"))
        end
        index += 2
    end
    input === nothing && throw(ArgumentError("--input is required"))
    (operation="parse_case", input=String(input), pretty=pretty)
end

function _cli_parse_solution(args::Vector{String})
    case_path = nothing
    result_path = nothing
    t_index = 1
    detail = nothing
    sections = String[]
    max_list_items = nothing
    config_path = nothing
    operability = false
    pretty = false
    index = 2
    while index <= length(args)
        flag = args[index]
        if flag == "--pretty"
            pretty = true
            index += 1
            continue
        elseif flag == "--operability"
            operability = true
            index += 1
            continue
        end
        index < length(args) || throw(ArgumentError("missing value for $flag"))
        value = args[index + 1]
        if flag == "--case"
            case_path === nothing || throw(ArgumentError("--case may be supplied only once"))
            case_path = value
        elseif flag == "--result"
            result_path === nothing || throw(ArgumentError("--result may be supplied only once"))
            result_path = value
        elseif flag == "--max-list-items"
            max_list_items === nothing || throw(ArgumentError("--max-list-items may be supplied only once"))
            parsed_limit = tryparse(Int, value)
            parsed_limit !== nothing && parsed_limit >= 0 || throw(ArgumentError(
                "--max-list-items must be an integer of at least 0"))
            max_list_items = parsed_limit
        elseif flag == "--time-index"
            parsed_index = tryparse(Int, value)
            parsed_index !== nothing && parsed_index >= 1 || throw(ArgumentError(
                "--time-index must be an integer of at least 1"))
            t_index = parsed_index
        elseif flag == "--detail"
            detail === nothing || throw(ArgumentError("--detail may be supplied only once"))
            value in ("full", "summary") || throw(ArgumentError(
                "--detail must be full or summary"))
            detail = value
        elseif flag == "--section"
            isempty(value) && throw(ArgumentError("--section requires a nonempty name"))
            push!(sections, value)
        elseif flag == "--config"
            config_path === nothing || throw(ArgumentError("--config may be supplied only once"))
            config_path = value
        else
            throw(ArgumentError("unknown option '$flag'"))
        end
        index += 2
    end
    case_path === nothing && throw(ArgumentError("--case is required"))
    result_path === nothing && throw(ArgumentError("--result is required"))
    (
        operation="verify_solution",
        case_path=String(case_path),
        result_path=String(result_path),
        t_index=t_index,
        result_sections=_cli_result_sections(detail, sections),
        max_list_items=something(max_list_items, BMOPFTools._DEFAULT_MAX_LIST_ITEMS),
        config_path=config_path,
        operability=operability,
        pretty=pretty,
    )
end

function _cli_parse_finding(args::Vector{String})
    length(args) >= 2 || throw(ArgumentError("missing Finding code"))
    code = args[2]
    isempty(code) && throw(ArgumentError("Finding code must be nonempty"))
    pretty = false
    index = 3
    while index <= length(args)
        flag = args[index]
        flag == "--pretty" || throw(ArgumentError("unknown option '$flag'"))
        pretty && throw(ArgumentError("--pretty may be supplied only once"))
        pretty = true
        index += 1
    end
    (operation="explain_finding", code=code, pretty=pretty)
end

function _cli_parse(args::Vector{String})
    isempty(args) && throw(ArgumentError("missing operation"))
    args[1] == "check-contract" && return _cli_parse_contract(args)
    args[1] == "parse-case" && return _cli_parse_case(args)
    args[1] == "analyze-case" && return _cli_parse_analysis(args)
    args[1] == "verify-solution" && return _cli_parse_solution(args)
    args[1] == "explain-finding" && return _cli_parse_finding(args)
    throw(ArgumentError(
        "unsupported operation '$(args[1])'; expected check-contract, parse-case, " *
        "analyze-case, verify-solution, or explain-finding"))
end

function _cli_operation(args::Vector{String})
    !isempty(args) && args[1] == "check-contract" && return "check_contract"
    !isempty(args) && args[1] == "parse-case" && return "parse_case"
    !isempty(args) && args[1] == "analyze-case" && return "analyze_case"
    !isempty(args) && args[1] == "verify-solution" && return "verify_solution"
    !isempty(args) && args[1] == "explain-finding" && return "explain_finding"
    nothing
end

function _cli_parameters(parsed)
    parameters = Dict{String,Any}(
        "atol" => parsed.atol,
        "rtol" => parsed.rtol,
    )
    if parsed.contract_id == "parallel_member_limit_preservation"
        parameters["member_ids"] = parsed.member_ids
        parameters["aggregate_id"] = parsed.aggregate_id
    else
        parameters["bus_mapping"] = parsed.bus_mapping
    end
    parameters
end

_cli_config_inputs(::Nothing) = Dict{String,Any}[]
_cli_config_inputs(path::String) = [_cli_input("config", path)]

function _cli_input(role::String, path::String)
    isfile(path) || throw(ArgumentError("$role input does not exist: $path"))
    Dict{String,Any}(
        "role" => role,
        "path" => path,
        "sha256" => bytes2hex(sha256(read(path))),
    )
end

# A case input plus, for an OpenDSS deck, every file it refers to.
function _cli_case_inputs(role::String, path::String)
    main = _cli_input(role, path)
    [main; [_cli_input("$(role)_include", ref)
            for ref in BMOPFTools._execution_case_references(path)]]
end

function _cli_write(io::IO, payload::AbstractDict; pretty::Bool=false)
    if pretty
        JSON3.pretty(io, payload, JSON3.AlignmentContext(; indent=UInt16(2)))
    else
        JSON3.write(io, payload)
    end
    println(io)
end

function main(args::Vector{String}=ARGS; out::IO=stdout, err::IO=stderr)::Int
    parsed = try
        _cli_parse(args)
    catch exception
        message = sprint(showerror, exception)
        println(err, message)
        println(err, _CLI_USAGE)
        operation = _cli_operation(args)
        contract_id = operation == "check_contract" && length(args) >= 2 &&
            !startswith(args[2], "--") ? args[2] : nothing
        _cli_write(out, execution_error_response(
            message; code="invalid_request", operation=operation,
            contract_id=contract_id))
        return 2
    end

    inputs = try
        if parsed.operation == "check_contract"
            [_cli_case_inputs("source", parsed.source); _cli_case_inputs("target", parsed.target)]
        elseif parsed.operation == "parse_case"
            _cli_case_inputs("case", parsed.input)
        elseif parsed.operation == "analyze_case"
            [_cli_case_inputs("case", parsed.input); _cli_config_inputs(parsed.config_path)]
        elseif parsed.operation == "verify_solution"
            [_cli_case_inputs("case", parsed.case_path); _cli_input("result", parsed.result_path);
             _cli_config_inputs(parsed.config_path)]
        else
            Dict{String,Any}[]
        end
    catch exception
        message = sprint(showerror, exception)
        println(err, message)
        _cli_write(out, execution_error_response(
            message;
            code="input_error",
            operation=parsed.operation,
            contract_id=parsed.operation == "check_contract" ? parsed.contract_id : nothing,
        ); pretty=parsed.pretty)
        return 1
    end

    payload = try
        if parsed.operation == "check_contract"
            source = BMOPFTools._execution_load_case(parsed.source)
            target = BMOPFTools._execution_load_case(parsed.target)
            execute_contract(
                parsed.contract_id,
                source,
                target;
                parameters=_cli_parameters(parsed),
                inputs=inputs,
            )
        elseif parsed.operation == "parse_case"
            execute_case_parse(BMOPFTools._execution_load_case(parsed.input); inputs=inputs)
        elseif parsed.operation == "analyze_case"
            execute_analysis(
                BMOPFTools._execution_load_case(parsed.input);
                t_index=parsed.t_index,
                spatial_enabled=parsed.spatial_enabled,
                terminal_usage_ledger=parsed.terminal_usage_ledger,
                result_sections=parsed.result_sections,
                max_list_items=parsed.max_list_items,
                config_path=parsed.config_path,
                inputs=inputs,
            )
        elseif parsed.operation == "verify_solution"
            execute_solution_verification(
                BMOPFTools._execution_load_case(parsed.case_path),
                read_solution_or_result(parsed.result_path);
                t_index=parsed.t_index,
                result_sections=parsed.result_sections,
                max_list_items=parsed.max_list_items,
                config_path=parsed.config_path,
                operability=parsed.operability,
                inputs=inputs,
            )
        else
            execute_finding_explanation(parsed.code)
        end
    catch exception
        println(err, sprint(showerror, exception))
        error_code, message = BMOPFTools._execution_error_summary(exception)
        _cli_write(out, execution_error_response(
            message;
            code=error_code,
            operation=parsed.operation,
            contract_id=parsed.operation == "check_contract" ? parsed.contract_id : nothing,
            inputs=inputs,
        ); pretty=parsed.pretty)
        return 1
    end

    _cli_write(out, payload; pretty=parsed.pretty)
    return 0
end

if abspath(PROGRAM_FILE) == @__FILE__
    exit(main())
end
