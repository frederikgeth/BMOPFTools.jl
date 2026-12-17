# execution/interface.jl

const _EXECUTION_RESPONSE_SCHEMA_VERSION = "0.7.0"

# Default cap on any array or object in an analysis response. The largest
# structural object in an analysis result has about 30 keys, so 100 caps only
# per-component collections (bus lists, id-keyed maps).
const _DEFAULT_MAX_LIST_ITEMS = 100

# Escape a JSON Pointer reference token (RFC 6901).
_pointer_token(k) = replace(replace(string(k), "~" => "~0"), "/" => "~1")

"""
    _bound_collections(x, limit, path, ledger)

Copy of `x` (already JSON-ready) in which every array keeps its first `limit`
items and every object with more than `limit` keys keeps its first `limit`
keys in sorted order. Each shortened collection is recorded in `ledger` with
its JSON Pointer (relative to the response `result`), its kind, its full
length and the number kept. Nested collections inside kept items are bounded
in the same way.
"""
function _bound_collections(x::AbstractVector, limit, path, ledger)
    n = length(x)
    n > limit && push!(ledger, Dict{String,Any}("path" => path, "kind" => "array",
        "n_total" => n, "n_kept" => limit))
    Any[_bound_collections(x[i], limit, "$path/$(i - 1)", ledger) for i in 1:min(n, limit)]
end
function _bound_collections(x::AbstractDict, limit, path, ledger)
    ks = sort!(collect(keys(x)); by=string)
    n = length(ks)
    n > limit && push!(ledger, Dict{String,Any}("path" => path, "kind" => "object",
        "n_total" => n, "n_kept" => limit))
    Dict{String,Any}(string(k) => _bound_collections(x[k], limit, "$path/$(_pointer_token(k))", ledger)
        for k in ks[1:min(n, limit)])
end
_bound_collections(x, limit, path, ledger) = x

"""
    _bound_analysis_result(result, limit) -> result

Apply `_bound_collections` to an analysis result for transport. The
top-level `findings` array is never shortened (no Finding is hidden); each
Finding's `detail` and every section under `results` are bounded. The result
gains `truncations`, the ledger of shortened collections. `limit == 0`
returns the result unchanged, without a ledger.
"""
function _bound_analysis_result(result::AbstractDict, limit::Integer)
    limit == 0 && return result
    ledger = Dict{String,Any}[]
    out = Dict{String,Any}(k => v for (k, v) in result)
    out["results"] = _bound_collections(result["results"], limit, "/results", ledger)
    findings = Any[]
    for (i, f) in enumerate(result["findings"])
        g = Dict{String,Any}(k => v for (k, v) in f)
        g["detail"] = _bound_collections(get(f, "detail", nothing), limit,
            "/findings/$(i - 1)/detail", ledger)
        push!(findings, g)
    end
    out["findings"] = findings
    out["truncations"] = ledger
    out
end

_check_max_list_items(n) = (n isa Bool && throw(ArgumentError("max_list_items must be an integer"));
    n >= 0 || throw(ArgumentError("max_list_items must be at least 0")); nothing)

"""
    _select_result_sections!(result, sections, label; keep=()) -> result

Keep only the named sections of `result["results"]` (all when `sections` is
`nothing`). Names in `keep` are always returned. An unknown name throws an
`ArgumentError` listing every available section.
"""
function _select_result_sections!(result::AbstractDict, sections, label::AbstractString; keep=())
    sections === nothing && return result
    available = result["results"]
    unknown = sort!(setdiff(sections, collect(keys(available))))
    isempty(unknown) || throw(ArgumentError(
        "unknown $label result section(s): " * join(unknown, ", ") *
        "; available sections: " * join(sort!(collect(keys(available))), ", ")))
    wanted = union(sections, [k for k in keep if haskey(available, k)])
    result["results"] = Dict{String,Any}(name => available[name] for name in wanted)
    result
end

function _execution_package_identity()
    Dict{String,Any}(
        "name" => "BMOPFTools",
        "version" => _BMOPFTOOLS_VERSION,
    )
end

function _execution_inputs(inputs::AbstractVector)
    normalized = Dict{String,Any}[]
    for input in inputs
        input isa AbstractDict || throw(ArgumentError(
            "each execution input must be a dictionary"))
        role = get(input, "role", get(input, :role, nothing))
        path = get(input, "path", get(input, :path, nothing))
        sha256 = get(input, "sha256", get(input, :sha256, nothing))
        role isa AbstractString && !isempty(role) || throw(ArgumentError(
            "each execution input must have a nonempty role"))
        path isa AbstractString && !isempty(path) || throw(ArgumentError(
            "each execution input must have a nonempty path"))
        sha256 isa AbstractString && occursin(r"^[0-9a-f]{64}$", sha256) ||
            throw(ArgumentError("each execution input must have a lowercase SHA-256 digest"))
        push!(normalized, Dict{String,Any}(
            "role" => String(role),
            "path" => String(path),
            "sha256" => String(sha256),
        ))
    end
    normalized
end

function _execution_parameters(parameters::AbstractDict)
    Dict{String,Any}(string(key) => _jsonable(value) for (key, value) in parameters)
end

function _execution_component_counts(net::Dict{String,Any})
    counts = Dict{String,Any}()
    for collection in COMPONENT_COLLECTIONS
        value = get(net, collection, nothing)
        counts[collection] = value isa AbstractDict ? length(value) : 0
    end
    transformers = get(net, "transformer", nothing)
    counts["transformer"] = transformers isa AbstractDict ?
        sum(length(value) for value in values(transformers) if value isa AbstractDict; init=0) : 0
    counts
end

"""
    execute_case_parse(net; inputs=[])

Summarize a BMOPF dict that has already passed through [`parse_bmopf`](@ref)
using the stable, JSON-ready execution envelope. The result reports document
identity, component counts, time-series detection, and parse-time migration or
terminal-normalization evidence.

This operation does **not** run JSON Schema validation, domain checks,
[`analyze`](@ref), or a solver. A `completed` response establishes only that
JSON decoding and BMOPFTools' supported ingest migrations/normalizations ran.
Use [`execute_analysis`](@ref) when structured validation Findings are needed.
"""
function execute_case_parse(
        net::Dict{String,Any};
        inputs::AbstractVector=Dict{String,Any}[])::Dict{String,Any}
    meta = get(net, "meta", nothing)
    internal_meta = get(net, "_meta", nothing)
    network_name = get(net, "name", nothing)
    schema_uri = meta isa AbstractDict ? get(meta, "\$schema", nothing) : nothing
    migration_notes = internal_meta isa AbstractDict ?
        get(internal_meta, "migration_notes", Any[]) : Any[]
    terminal_coercions = internal_meta isa AbstractDict ?
        get(internal_meta, "terminal_coercions", nothing) : nothing

    Dict{String,Any}(
        "schema_version" => _EXECUTION_RESPONSE_SCHEMA_VERSION,
        "operation" => "parse_case",
        "status" => "completed",
        "package" => _execution_package_identity(),
        "request" => Dict{String,Any}(
            "contract_id" => nothing,
            "parameters" => Dict{String,Any}(),
        ),
        "inputs" => _execution_inputs(inputs),
        "result" => Dict{String,Any}(
            "network_name" => network_name isa AbstractString ? String(network_name) : nothing,
            "declared_schema_uri" => schema_uri isa AbstractString ? String(schema_uri) : nothing,
            "is_timeseries" => is_timeseries(net),
            "component_counts" => _execution_component_counts(net),
            "migration_notes" => migration_notes isa AbstractVector ?
                _jsonable(migration_notes) : Any[],
            "terminal_coercions" => terminal_coercions isa AbstractDict ?
                _jsonable(terminal_coercions) : nothing,
        ),
    )
end

function _execution_validate_parameter_keys(
        contract_id::String,
        parameters::Dict{String,Any};
        required::Tuple,
        optional::Tuple=())
    allowed = Set(vcat(collect(required), collect(optional)))
    unknown = sort!(collect(setdiff(Set(keys(parameters)), allowed)))
    isempty(unknown) || throw(ArgumentError(
        "unsupported parameters for $contract_id: " * join(unknown, ", ")))
    missing = [key for key in required if !haskey(parameters, key)]
    isempty(missing) || throw(ArgumentError(
        "$contract_id requires parameter(s): " * join(missing, ", ")))
end

function _execution_tolerances(parameters::Dict{String,Any})
    atol = get(parameters, "atol", 1e-9)
    rtol = get(parameters, "rtol", 1e-8)
    atol isa Real && !(atol isa Bool) || throw(ArgumentError(
        "parameter 'atol' must be numeric"))
    rtol isa Real && !(rtol isa Bool) || throw(ArgumentError(
        "parameter 'rtol' must be numeric"))
    (atol=atol, rtol=rtol)
end

function _execute_parallel_member_limit(
        source::Dict{String,Any}, target::Dict{String,Any},
        parameters::Dict{String,Any})
    contract_id = "parallel_member_limit_preservation"
    _execution_validate_parameter_keys(
        contract_id, parameters;
        required=("member_ids", "aggregate_id"),
        optional=("atol", "rtol"),
    )
    member_ids = parameters["member_ids"]
    aggregate_id = parameters["aggregate_id"]
    member_ids isa AbstractVector && all(item -> item isa AbstractString, member_ids) ||
        throw(ArgumentError("$contract_id requires string-array parameter 'member_ids'"))
    aggregate_id isa AbstractString && !isempty(aggregate_id) || throw(ArgumentError(
        "$contract_id requires nonempty string parameter 'aggregate_id'"))
    tolerances = _execution_tolerances(parameters)
    check_parallel_member_limit_preservation(
        source,
        target;
        member_ids=String.(member_ids),
        aggregate_id=String(aggregate_id),
        atol=tolerances.atol,
        rtol=tolerances.rtol,
    )
end

function _execute_neutral_ground_reference(
        source::Dict{String,Any}, target::Dict{String,Any},
        parameters::Dict{String,Any})
    contract_id = "neutral_ground_reference_preservation"
    _execution_validate_parameter_keys(
        contract_id, parameters;
        required=("bus_mapping",),
        optional=("atol", "rtol"),
    )
    raw_mapping = parameters["bus_mapping"]
    raw_mapping isa AbstractDict || throw(ArgumentError(
        "$contract_id requires object parameter 'bus_mapping'"))
    mapping = Dict{String,String}()
    for (source_id, target_id) in raw_mapping
        source_id isa AbstractString && !isempty(source_id) || throw(ArgumentError(
            "$contract_id requires nonempty string bus_mapping keys"))
        target_id isa AbstractString && !isempty(target_id) || throw(ArgumentError(
            "$contract_id requires nonempty string bus_mapping values"))
        mapping[String(source_id)] = String(target_id)
    end
    tolerances = _execution_tolerances(parameters)
    check_neutral_ground_reference_preservation(
        source,
        target;
        bus_mapping=mapping,
        atol=tolerances.atol,
        rtol=tolerances.rtol,
    )
end

const _EXECUTION_CONTRACT_ADAPTERS = Dict{String,Function}(
    "neutral_ground_reference_preservation" => _execute_neutral_ground_reference,
    "parallel_member_limit_preservation" => _execute_parallel_member_limit,
)
const _EXECUTION_CONTRACT_IDS = Tuple(sort!(collect(keys(_EXECUTION_CONTRACT_ADAPTERS))))

"""
    execute_contract(contract_id, source, target; parameters, inputs=[])

Run a contract through the stable, JSON-ready BMOPFTools execution interface.
The response preserves the scientific-contract status (`passed`, `failed`,
`inapplicable`, or `indeterminate`), package identity, explicit request
parameters, optional input hashes, and the complete structured contract result.

The curated interface supports `parallel_member_limit_preservation`, with
`member_ids` and `aggregate_id`, and `neutral_ground_reference_preservation`,
with an explicit `bus_mapping`. Optional `atol` and `rtol` entries are passed to
the underlying domain API. Unsupported contracts raise `ArgumentError` instead
of dynamically invoking arbitrary Julia functions.
"""
function execute_contract(
        contract_id::AbstractString,
        source::Dict{String,Any},
        target::Dict{String,Any};
        parameters::AbstractDict,
        inputs::AbstractVector=Dict{String,Any}[])::Dict{String,Any}
    id = String(contract_id)
    adapter = get(_EXECUTION_CONTRACT_ADAPTERS, id, nothing)
    adapter === nothing && throw(ArgumentError(
        "unsupported executable contract '$id'; supported contracts: " *
        join(_EXECUTION_CONTRACT_IDS, ", ")))

    normalized_parameters = _execution_parameters(parameters)
    result = adapter(source, target, normalized_parameters)
    result_payload = contract_result_to_dict(result)
    Dict{String,Any}(
        "schema_version" => _EXECUTION_RESPONSE_SCHEMA_VERSION,
        "operation" => "check_contract",
        "status" => string(result.status),
        "package" => _execution_package_identity(),
        "request" => Dict{String,Any}(
            "contract_id" => id,
            "parameters" => normalized_parameters,
        ),
        "inputs" => _execution_inputs(inputs),
        "result" => _jsonable(result_payload),
    )
end

"""
    execute_analysis(net; t_index=1, spatial_enabled=true, terminal_usage_ledger=false,
                     result_sections=nothing, max_list_items=100, config_path=nothing,
                     inputs=[])

Run BMOPFTools' standard case analysis through the stable, JSON-ready execution
interface. A completed operation has status `completed` even when the report
contains ERROR or WARNING Findings: Finding severity describes the case, while
the envelope status describes whether the requested operation ran.

`t_index` selects a snapshot for time-series inputs and is ignored for snapshot
networks. `spatial_enabled=false` skips all geospatial analysis with an explicit
disabled status; other diagnostics still run. `terminal_usage_ledger=true`
includes the full per-reference terminal-usage ledger and the unclassified-terminal
Finding's complete usage list; by default both are counts plus a bounded set of
example rows, which keeps the response small on large networks. Both options
are recorded in the request parameters.

`max_list_items` bounds the response size: every array, and every object with
more than that many keys, keeps its first `max_list_items` entries (objects in
sorted key order). The top-level Finding list is never shortened. Each
shortened collection is listed in `result.truncations` with its JSON Pointer
(relative to `result`), kind, full length and the number kept. `0` returns
everything. The Julia `analyze` result is unaffected; this applies only to the
response. A full terminal-usage ledger needs both `terminal_usage_ledger=true`
and `max_list_items=0`. Optional input records bind the response to caller-supplied file
hashes in the same way as [`execute_contract`](@ref).

`result_sections` chooses which sections of `result.results` are returned. The
default `nothing` returns every analysis section. A vector of section names
(for example `["connectivity"]`) returns only those sections, and an empty
vector returns none. The analysis itself, the severity summary, and the
complete `findings` array are unaffected. An unknown section name throws an
`ArgumentError` that lists the available names. The request parameters record
the selection, with `null` meaning all sections. Section selection is applied
first and `max_list_items` then bounds what remains.

`config_path` names a TOML file deep-merged over the packaged defaults with
[`load_config`](@ref) (strictly checked: an unknown key or a value of the wrong
kind throws). `spatial_enabled` and `terminal_usage_ledger` take precedence
over the same keys in the file. The overrides in force are recorded in
`result.results.config`;
pass the file as an input record (role `config`) to bind its hash to the
response.
"""
function execute_analysis(
        net::Dict{String,Any};
        t_index::Int=1,
        spatial_enabled::Bool=true,
        terminal_usage_ledger::Bool=false,
        result_sections::Union{Nothing,AbstractVector{<:AbstractString}}=nothing,
        max_list_items::Integer=_DEFAULT_MAX_LIST_ITEMS,
        config_path::Union{Nothing,AbstractString}=nothing,
        inputs::AbstractVector=Dict{String,Any}[])::Dict{String,Any}
    t_index >= 1 || throw(ArgumentError("t_index must be at least 1"))
    _check_max_list_items(max_list_items)
    sections = result_sections === nothing ? nothing : unique(String.(result_sections))
    config = load_config(config_path)
    config["spatial"]["enabled"] = spatial_enabled
    config["domain_rules"]["terminal_usage_ledger"] = terminal_usage_ledger
    report = analyze(net; t_index=t_index, config=config)
    result = _report_to_json(report)
    _select_result_sections!(result, sections, "analysis")
    Dict{String,Any}(
        "schema_version" => _EXECUTION_RESPONSE_SCHEMA_VERSION,
        "operation" => "analyze_case",
        "status" => "completed",
        "package" => _execution_package_identity(),
        "request" => Dict{String,Any}(
            "contract_id" => nothing,
            "parameters" => Dict{String,Any}(
                "t_index" => t_index,
                "spatial_enabled" => spatial_enabled,
                "terminal_usage_ledger" => terminal_usage_ledger,
                "result_sections" => sections,
                "max_list_items" => Int(max_list_items),
            ),
        ),
        "inputs" => _execution_inputs(inputs),
        "result" => _bound_analysis_result(result, max_list_items),
    )
end

"""
    execute_solution_verification(net, result; t_index=1, result_sections=nothing,
                                  max_list_items=100, config_path=nothing,
                                  operability=false, inputs=[])

Profile a solver result against its BMOPF case through the stable, JSON-ready
execution interface. The operation recomputes the package's solution checks and
returns the structured `SolutionReport`. Read `result.results.verdict` first:
it states the assessed feasibility, the optimality evidence, the case binding,
the coverage and the tolerances in force.

`result_sections`, `max_list_items` and `config_path` act as for
[`execute_analysis`](@ref): the Finding list is never shortened,
`result.truncations` lists what was, and `0` returns everything. The verdict is
always returned whole, whichever sections are selected. `config_path` is the
place to change the acceptance tolerances of the `[solution]` section; the
tolerances in force are echoed in `result.results.verdict.tolerances`.

`operability=true` also runs [`check_operability`](@ref), as
`solution.operability.enabled = true` in the configuration does; the block is
returned as `result.results.verdict.operability`. It never changes the
feasibility status. `request.parameters.operability` echoes this argument
only: the configuration, or an `operability` block carried by the result,
runs the check too, so read the presence of `verdict.operability` to know
whether it ran.

A response has status `completed` whenever profiling ran, even if the solver
reported an infeasible status or the report contains ERROR Findings. Solver
termination, Finding severity, and execution status are deliberately separate.

`result` may also be the path of an OPF solution exchange file
([`write_solution`](@ref)) or of a result written by [`write_result`](@ref);
it is read with [`read_solution_or_result`](@ref).
"""
function execute_solution_verification(
        net::Dict{String,Any},
        result::Dict{String,Any};
        t_index::Int=1,
        result_sections::Union{Nothing,AbstractVector{<:AbstractString}}=nothing,
        max_list_items::Integer=_DEFAULT_MAX_LIST_ITEMS,
        config_path::Union{Nothing,AbstractString}=nothing,
        operability::Bool=false,
        inputs::AbstractVector=Dict{String,Any}[])::Dict{String,Any}
    t_index >= 1 || throw(ArgumentError("t_index must be at least 1"))
    _check_max_list_items(max_list_items)
    sections = result_sections === nothing ? nothing : unique(String.(result_sections))
    config = load_config(config_path)
    operability && (config["solution"]["operability"]["enabled"] = true)
    report = profile_solution(net, result; t_index=t_index, config=config)
    full = _select_result_sections!(_solution_report_to_json(report), sections, "solution";
        keep=("verdict",))
    bounded = _bound_analysis_result(full, max_list_items)
    if max_list_items != 0
        # The verdict is the summary of the report; it is returned whole.
        bounded["results"]["verdict"] = full["results"]["verdict"]
        filter!(t -> !startswith(t["path"], "/results/verdict"), bounded["truncations"])
    end
    Dict{String,Any}(
        "schema_version" => _EXECUTION_RESPONSE_SCHEMA_VERSION,
        "operation" => "verify_solution",
        "status" => "completed",
        "package" => _execution_package_identity(),
        "request" => Dict{String,Any}(
            "contract_id" => nothing,
            "parameters" => Dict{String,Any}("t_index" => t_index,
                "result_sections" => sections,
                "max_list_items" => Int(max_list_items),
                "operability" => operability),
        ),
        "inputs" => _execution_inputs(inputs),
        "result" => bounded,
    )
end

execute_solution_verification(net::Dict{String,Any}, path::AbstractString; kwargs...) =
    execute_solution_verification(net, read_solution_or_result(path); kwargs...)

"""
    execute_finding_explanation(code) -> Dict{String,Any}

Look up one stable BMOPFTools Finding code through the versioned JSON execution
interface. This is a deterministic catalog lookup over [`explain_finding`](@ref),
not case analysis, scientific retrieval, diagnosis, or automatic remediation.
"""
function execute_finding_explanation(code::AbstractString)::Dict{String,Any}
    explanation = explain_finding(code)
    Dict{String,Any}(
        "schema_version" => _EXECUTION_RESPONSE_SCHEMA_VERSION,
        "operation" => "explain_finding",
        "status" => "completed",
        "package" => _execution_package_identity(),
        "request" => Dict{String,Any}(
            "contract_id" => nothing,
            "parameters" => Dict{String,Any}("code" => String(code)),
        ),
        "inputs" => Dict{String,Any}[],
        "result" => explanation,
    )
end

"""
    execution_error_response(message; code="invalid_request",
                             operation="check_contract",
                             contract_id=nothing, inputs=[])

Construct the same stable response envelope for a transport or request error.
This status is distinct from the four scientific-contract statuses and does not
represent scientific evidence.
"""
function execution_error_response(
        message::AbstractString;
        code::AbstractString="invalid_request",
        operation::Union{AbstractString,Nothing}="check_contract",
        contract_id::Union{AbstractString,Nothing}=nothing,
        inputs::AbstractVector=Dict{String,Any}[])::Dict{String,Any}
    isempty(message) && throw(ArgumentError("execution error message must be nonempty"))
    isempty(code) && throw(ArgumentError("execution error code must be nonempty"))
    operation === nothing || operation in (
        "check_contract", "parse_case", "analyze_case", "verify_solution", "explain_finding") ||
        throw(ArgumentError("unsupported execution operation '$operation'"))
    operation != "check_contract" && contract_id !== nothing && throw(ArgumentError(
        "errors without a check_contract operation cannot name a scientific contract"))
    Dict{String,Any}(
        "schema_version" => _EXECUTION_RESPONSE_SCHEMA_VERSION,
        "operation" => operation === nothing ? nothing : String(operation),
        "status" => "error",
        "package" => _execution_package_identity(),
        "request" => Dict{String,Any}(
            "contract_id" => contract_id === nothing ? nothing : String(contract_id),
            "parameters" => Dict{String,Any}(),
        ),
        "inputs" => _execution_inputs(inputs),
        "error" => Dict{String,Any}(
            "code" => String(code),
            "message" => String(message),
        ),
    )
end
