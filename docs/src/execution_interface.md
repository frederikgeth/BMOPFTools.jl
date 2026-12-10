# JSON execution interface and recipes

This page is for people who connect BMOPFTools to scripts, CI jobs, other
applications or AI agents. It shows how to run case analysis, solution
checks, Finding lookups and two scientific contracts from a command line, an
MCP client or Julia, and how to read the JSON response that each one returns.

The interface is narrower than the public Julia API. Each operation maps to
one reviewed package function and returns a versioned JSON object, so a caller
never has to build Julia calls or parse diagnostic prose.

| Operation | CLI (`bin/bmopf …`) | Julia | MCP tool |
|---|---|---|---|
| Parse and inventory a case | `parse-case` | `execute_case_parse` | `bmopf_parse` |
| Analyze a case | `analyze-case` | `execute_analysis` | `bmopf_analyze` |
| Verify a solution | `verify-solution` | `execute_solution_verification` | `bmopf_verify_solution` |
| Explain a Finding code | `explain-finding` | `execute_finding_explanation` | `bmopf_explain_finding` |
| Check parallel-member limit preservation | `check-contract parallel_member_limit_preservation` | `execute_contract` | `bmopf_check_parallel_member_limits` |
| Check neutral/ground/reference preservation | `check-contract neutral_ground_reference_preservation` | `execute_contract` | `bmopf_check_neutral_ground_reference` |

For every operation, a `completed` status means that the operation ran. It
does not mean that the case is clean, valid, solver-ready or feasible. The
Findings and contract statuses in the response carry that information (see
the [response contract](#Response-contract)).

!!! note "Prerequisites"
    The CLI and the MCP server run from a clone of the BMOPFTools repository.
    `bin/bmopf` and `bin/bmopf-mcp` are POSIX shell scripts that run
    `julia --project=<repository>` on `scripts/bmopf_cli.jl` and
    `scripts/bmopf_mcp.jl`. Install the repository environment once, from the
    repository root:

    ```sh
    julia --project=. -e 'using Pkg; Pkg.instantiate()'
    ```

    Applications that already manage a Julia environment with BMOPFTools,
    JSON3 and SHA can run the two scripts directly; on Windows, call
    `julia --startup-file=no --project=<repository> <repository>/scripts/bmopf_cli.jl`
    in place of `bin/bmopf`. Each CLI call starts a new Julia process and
    loads the package, and for the small examples on this page that start-up
    takes most of the run time. For many calls, use the Julia functions or the
    MCP server, which loads the package once.

All commands on this page run from the repository root, and every input path
they name is in the repository.

## Parse and inventory one case

The parse-only route decodes a BMOPF JSON document, applies the same supported
forward migrations and terminal normalization as [`parse_bmopf`](@ref), and
returns a small intake inventory:

```sh
bin/bmopf parse-case --input recipes/parse_case/input.json --pretty
```

Julia callers use `execute_case_parse(net)` after `parse_bmopf`. The result
has `network_name`, `declared_schema_uri`, `is_timeseries`,
`component_counts`, `migration_notes` and `terminal_coercions`. It runs no
validation: use `analyze-case` for schema, domain and readiness checks.

## Analyze one case

This route parses one BMOPF JSON file and runs the same [`analyze`](@ref)
battery used throughout the tutorials:

```sh
bin/bmopf analyze-case --input recipes/analyze_case/input.json --pretty
```

For a time-series case, add `--time-index N` to select the snapshot. The
equivalent Julia entry point is `execute_analysis(net; t_index=1)`.

An analysis response has operation `analyze_case`, status `completed`, and the
structured `SummaryReport` under `result`: severity counts in `summary`, the
result sections in `results`, and full Finding records in `findings`. ERROR and
WARNING Findings describe the case; they do not turn the operation status into
`error`. The example case above completes with WARNING Findings, including
`W.CONN.DANGLING`, which the analysis recipe asserts.

### Suppressing geospatial analysis

Spatial analysis runs by default when bus coordinate fields are present. Use
`execute_analysis(net; spatial_enabled=false)`, CLI `analyze-case --no-spatial`,
or the MCP `bmopf_analyze` argument `"spatial_enabled": false` to skip it.
The Boolean defaults to `true` and is recorded in the request parameters.
Suppression leaves the other analyses active. The spatial record at
`result.results.connectivity.spatial` then has `status` `inapplicable`,
`reason` `disabled` and `analysis_performed` `false`. The analysis recipe
checks this on a synthetic case with coordinates.

### Bounded analysis responses

An analysis response keeps at most `max_list_items` entries (default 100) of
every array, and of every object with more than that many keys (objects keep
their first keys in sorted order). This caps per-component collections, such
as bus and line lists and id-keyed maps, which grow with the size of the
feeder. The top-level Finding list is never shortened. `result.truncations`
records each shortened collection's JSON Pointer (relative to `result`),
`kind` (`array` or `object`), `n_total` and `n_kept`.

Use `execute_analysis(net; max_list_items=0)`, CLI
`analyze-case --max-list-items 0`, or the MCP `bmopf_analyze` argument
`"max_list_items": 0` to receive everything; the result then has no
`truncations` field. The value is recorded in the request parameters. The
Julia `analyze` result and `render_json` are not affected.

### Full terminal-usage ledger

The terminal-usage inventory in `results.domain_rules.terminal_conventions`
reports counts and up to 20 example rows by default
(`usage_witness_limit`). The `W.CONV.TERMINAL_UNCLASSIFIED` Finding caps its
usage and bus evidence the same way, with counts and truncation flags. The full
ledger has one row per authored terminal reference, so it grows with the
number of components. Use `execute_analysis(net; terminal_usage_ledger=true)`,
CLI `analyze-case --terminal-usage-ledger`, or the MCP `bmopf_analyze`
argument `"terminal_usage_ledger": true` to include it as `usage`. The Boolean
defaults to `false` and is recorded in the request parameters. The ledger is
also subject to `max_list_items`, so request `max_list_items=0` as well to get
every row. The analysis recipe checks both modes.

## Verify one solution

The solution route reads a BMOPF case and a compatible result JSON, then runs
the [`profile_solution`](@ref) checks without invoking a solver:

```sh
bin/bmopf verify-solution \
  --case test/fixtures/negative/claimed-feasible-invalid-solution/network.json \
  --result test/fixtures/negative/claimed-feasible-invalid-solution/claimed-solved-result.json \
  --pretty
```

`--result` may also be an [OPF solution exchange file](solution_file_reference.md)
(format `BMOPFTools.opf_solution/1`), including one with only its primal
block. Julia callers use `execute_solution_verification(net, result; t_index=1)`,
where `result` is a result dictionary or the path of either kind of file.
The result keeps the solver metadata in `result_meta`, severity counts in
`summary`, the solution and optimization summaries in `results`, and complete
Finding records in `findings`. Read `results.verdict` first: it gives the
status of the assessed feasibility checks with the codes that fail it, the
tier of optimality evidence, whether the result is bound to the case, the
coverage and the tolerances in force
([Verification report fields](@ref results-verification)). The response is
bounded like an analysis response (`max_list_items`, default 100, CLI
`--max-list-items`); the Finding list and `results.verdict` are never
shortened. Solver termination, operation status and
Finding severity stay separate. In this example, `result_meta.termination_status`
is `LOCALLY_SOLVED` and the operation status is `completed`, while the
Findings include the ERROR `E.SOL.VOLT_VIOLATION`.

## Explain one Finding code

The package catalog is also available as a deterministic offline lookup:

```sh
bin/bmopf explain-finding E.SOL.VOLT_VIOLATION --pretty
```

Julia callers use `explain_finding(code)` for the catalog entry alone or
`execute_finding_explanation(code)` for the versioned execution envelope. The
result has the canonical `severity`, `namespace`, `catalogue_section`,
`section_title` and `meaning`, the `documentation` path, and any
`contract_id` and `knowledge_ids` links to executable contracts and scientific
references. It does not inspect a case, infer a root cause, or recommend a
repair.

For a `Finding` returned by Julia analysis, `explain_finding(finding)` also
returns its serialized `instance` and recorded `interpretation`, or `nothing`
when none was recorded. This Julia method does not change the code-only
CLI/MCP request or response; an `analyze_case` response already carries the
same `interpretation` in each Finding's `detail`. The
[AI-assistant guide](ai_assistants.md#Explain-a-Finding-code) shows how to read
it.

The registry is generated from the complete
[Finding-code reference](findings.md) and checked against
`schemas/finding-registry.schema.json`. Codes from external conversion
pipelines, such as PowerIO's `EMIT.*` and `READ.*`, are refused with error code
`unknown_finding_code` because their meanings belong to PowerIO's catalog.

## Scientific contracts

A scientific contract checks that a model transformation (a source case and a
transformed target) preserves a stated property. Each contract links to a
stable `PSK-*` statement in the companion book *What Power-Network Models
Preserve*, which owns the scientific claim and its evidence; BMOPFTools owns
the executable check. Evaluate the scalar parallel-member contract with:

```sh
bin/bmopf check-contract parallel_member_limit_preservation \
  --source test/fixtures/negative/parallel-rating-outer-relaxation/source.json \
  --target test/fixtures/negative/parallel-rating-outer-relaxation/transformed.json \
  --member-id l1 --member-id l2 --aggregate-id leq --pretty
```

The second curated route checks explicit neutral, ground and reference
relations with a declared bus mapping:

```sh
bin/bmopf check-contract neutral_ground_reference_preservation \
  --source test/fixtures/negative/neutral-ground-reference-conflation/source.json \
  --target test/fixtures/negative/neutral-ground-reference-conflation/transformed.json \
  --bus-map source=source --bus-map load=load --pretty
```

`--bus-map` is repeatable and uses `SOURCE_BUS=TARGET_BUS`. BMOPFTools does not
infer this mapping from matching names: explicit mapping is part of the
scientific request whenever the target alone cannot establish source identity.
Both routes accept `--atol` and `--rtol`, which default to `1e-9` and `1e-8`.

The CLI exposes only these two contracts, through adapters with explicit
parameter allowlists. The other contracts in the
[scientific-contract reference](scientific_contracts.md) are available from
Julia.

## Response contract

Every invocation writes one JSON object to standard output. The schema is
`schemas/execution-response.schema.json`. Julia callers get the same envelope
from `execute_contract` without starting a subprocess. The block below runs
the parallel-member contract on the fixture used above and prints the
response, with the long `evidence` values elided:

```@example execution
using BMOPFTools, JSON3

fixture = joinpath(pkgdir(BMOPFTools), "test", "fixtures", "negative",
    "parallel-rating-outer-relaxation")
source = parse_bmopf(joinpath(fixture, "source.json"))
target = parse_bmopf(joinpath(fixture, "transformed.json"))

response = execute_contract(
    "parallel_member_limit_preservation",
    source,
    target;
    parameters=Dict(
        "member_ids" => ["l1", "l2"],
        "aggregate_id" => "leq",
    ),
)

@assert response["status"] == "failed" # hide
@assert response["result"]["knowledge_ids"] == ["PSK-000001"] # hide
@assert [f["code"] for f in response["result"]["findings"]] == ["W.CONTRACT.PARALLEL_MEMBER_LIMIT_LOSS"] # hide
shown = deepcopy(response)
shown["result"]["evidence"] = Dict(k => "…" for k in keys(response["result"]["evidence"]))
JSON3.pretty(shown, JSON3.AlignmentContext(; indent=UInt16(2)))
```

The CLI adds one `inputs` record per file, with its `role`, `path` and
`sha256`, so that the response is bound to the files that were evaluated.
Julia callers can pass the same records with the `inputs` keyword.

The same check on `exact-target.json`, the fixture's target that keeps the
member limits, passes with no Findings:

```@example execution
exact = parse_bmopf(joinpath(fixture, "exact-target.json"))
passed = execute_contract(
    "parallel_member_limit_preservation", source, exact;
    parameters=Dict("member_ids" => ["l1", "l2"], "aggregate_id" => "leq"),
)
@assert passed["status"] == "passed" && isempty(passed["result"]["findings"]) # hide
(passed["status"], length(passed["result"]["findings"]))
```

For the neutral/ground/reference route, replace the parameters with:

```julia
parameters = Dict(
    "bus_mapping" => Dict("source" => "source", "load" => "load"),
)
```

### Statuses

The `status` field takes one of these values:

| Status | Operations | Meaning |
|---|---|---|
| `passed` | `check_contract` | Every implemented obligation held in the applicable domain |
| `failed` | `check_contract` | At least one implemented obligation was violated |
| `inapplicable` | `check_contract` | A domain precondition did not hold |
| `indeterminate` | `check_contract` | Required evidence was absent |
| `completed` | `parse_case`, `analyze_case`, `verify_solution`, `explain_finding` | The operation ran; read the Findings for the case |
| `error` | all | No result was produced; the response has an `error` object instead of `result` |

A contract that evaluates to `failed`, `inapplicable` or `indeterminate` is
still a completed CLI operation, so the CLI exits with code zero.

### Exit codes and error responses

An `error` response has `error.code` and `error.message`, and its
`request.parameters` is empty: the request is not echoed back.

| `error.code` | Raised by | CLI exit code | Cause |
|---|---|---|---|
| `invalid_request` | CLI | 2 | Unknown operation or option, or a missing or malformed argument |
| `input_error` | CLI | 1 | An input file does not exist |
| `execution_error` | CLI | 1 | The file could not be parsed, or the operation threw |
| `unknown_finding_code` | CLI, MCP | 1 | The code is not in the BMOPFTools registry |
| `mcp_tool_error` | MCP | not applicable | Any other failure inside an MCP tool call, including a path outside the allowed roots |

A completed operation exits with code 0. Diagnostics and usage text go to
standard error.

## Executable recipes

The `recipes/` directory holds small, CI-tested companions to the longer
tutorials. Each recipe has a `metadata.toml`, a runnable `recipe.jl` and a
`README.md` that explains its scope and the inferences it does not support.
Run one from the repository root with, for example:

```sh
julia --startup-file=no --project=. recipes/analyze_case/recipe.jl
```

Each recipe asserts its expected outcome and exits with an error if the
outcome changes.

| Recipe | What it runs | What it asserts | Lesson |
|---|---|---|---|
| `analyze_case` | `analyze-case` on a synthetic three-bus network, plus the spatial opt-out, terminal-ledger and bounded-response options | `W.CONN.DANGLING`, `I.PRE.NO_VOLT_BOUNDS` and `W.CONV.TERMINAL_ROLES_INFERRED` in a `completed` response | A completed report can still contain warnings and readiness disclosures |
| `parse_case` | `parse-case` on a deliberately incomplete document with a legacy load model | Parsing completes, while a separate `schema_check` raises `E.SCHEMA.REQUIRED` | Successful parsing is not successful validation |
| `verify_solution` | `verify-solution` on a result that reports `LOCALLY_SOLVED` | `E.SOL.VOLT_VIOLATION` in a `completed` response | Solver status does not replace independent checks ([Trust but verify](tutorial_trust_but_verify.md)) |
| `explain_finding` | `explain-finding E.SOL.VOLT_VIOLATION` | The catalog entry, without reading the result | A catalog meaning is not case-specific evidence, a cause or a repair |
| `parallel_member_limits` | The `PSK-000001` contract on its minimized fixture | Status `failed` and `W.CONTRACT.PARALLEL_MEMBER_LIMIT_LOSS` | Summing parallel ratings can relax the member limits |
| `neutral_ground_reference` | The `PSK-000002` contract on its minimized fixture | Status `failed`, `E.CONTRACT.NEUTRAL_CONTINUITY_MISMATCH` and `E.CONTRACT.GROUND_REFERENCE_RELATION_MISMATCH` | The compact companion to the [grounding tutorial](tutorial_grounding.md) |

Recipe records are generated into `generated/executable_knowledge.jsonl`, with
their source paths, a digest of the record, expected status, fixture IDs and the statements of what each
recipe does not establish. Tutorials explain modeling choices and
misconceptions in context; recipes give agents and CI a short operation they
can repeat.

## MCP stdio adapter

`bin/bmopf-mcp` exposes the same operations to local MCP clients. It is a
transport adapter, not another execution layer. Every successful tool call
returns the `0.6.0` execution envelope as `structuredContent`, with the same
JSON as text in `content`. A failed tool call returns a schema-valid execution
error with MCP `isError = true`. An unknown tool name or malformed request gets
a JSON-RPC error instead. The server accepts MCP protocol versions
`2025-11-25` and `2025-06-18`.

The server also exposes `bmopf://execution/manifest` and
`bmopf://execution/response-schema` as read-only resources.

| Tool | Required arguments | Optional arguments |
|---|---|---|
| `bmopf_parse` | `path` | |
| `bmopf_analyze` | `path` | `time_index`, `spatial_enabled`, `terminal_usage_ledger`, `max_list_items` |
| `bmopf_verify_solution` | `case_path`, `result_path` | `time_index`, `max_list_items` |
| `bmopf_explain_finding` | `code` | |
| `bmopf_check_parallel_member_limits` | `source_path`, `target_path`, `member_ids`, `aggregate_id` | `atol`, `rtol` |
| `bmopf_check_neutral_ground_reference` | `source_path`, `target_path`, `bus_mapping` (object, source bus to target bus) | `atol`, `rtol` |

The server rejects unknown arguments. Pass absolute paths: a relative path is
resolved against the working directory the client started the server in, not
against the repository. The `inputs` records hold the resolved absolute path.

Run the newline-delimited MCP stdio server from any directory with:

```sh
/absolute/path/to/BMOPFTools.jl/bin/bmopf-mcp
```

Input paths are read-only and restricted to the repository checkout by
default. To allow case and result files elsewhere, set
`BMOPFTOOLS_MCP_ALLOWED_ROOTS` to a list of directories separated by the OS
path separator (`:` on macOS and Linux, `;` on Windows). Setting it replaces
the default, so include the checkout if you still need its files. Existing
files are resolved through symlinks before containment is checked.

Register it in any MCP client as a stdio server with that command and, if
needed, the `BMOPFTOOLS_MCP_ALLOWED_ROOTS` environment variable. For example,
with Claude Code or Codex:

```sh
claude mcp add --transport stdio \
  --env BMOPFTOOLS_MCP_ALLOWED_ROOTS=/absolute/path/to/BMOPFTools.jl:/absolute/path/to/cases \
  bmopftools -- /absolute/path/to/BMOPFTools.jl/bin/bmopf-mcp
```

```sh
codex mcp add bmopftools \
  --env BMOPFTOOLS_MCP_ALLOWED_ROOTS=/absolute/path/to/BMOPFTools.jl:/absolute/path/to/cases \
  -- /absolute/path/to/BMOPFTools.jl/bin/bmopf-mcp
```

Desktop clients (Claude Desktop, ChatGPT desktop) take the same command and
environment variable in their MCP server settings; see each client's
documentation.

The adapter follows standard MCP tool and resource conventions and can run
alongside the power-system servers collected by
[PowerMCP](https://github.com/Power-Agent/PowerMCP). It is not bundled with,
or a runtime dependency of, the `powermcp` package.

## Interface boundary

Neither the CLI nor the MCP adapter exposes arbitrary Julia evaluation,
invokes a solver, infers source-to-target mappings, or retrieves scientific
prose. They report what BMOPFTools checked on the supplied models; the
companion book remains the authority for the scope and evidence behind its
scientific statements. For guidance on using these outputs with an AI
assistant, see [Use BMOPFTools with AI coding assistants](ai_assistants.md).
