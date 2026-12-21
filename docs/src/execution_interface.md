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

## OpenDSS input

Every case argument (`--input`, `--case`, `--source`, `--target`, and the MCP
`path`, `case_path`, `source_path` and `target_path`) accepts either a BMOPF
JSON file or an OpenDSS deck. A file ending in `.dss` is read with
[`from_dss`](@ref); anything else with [`parse_bmopf`](@ref). Both give the same
network, so every operation runs unchanged, and `analyze-case` reports the
conversion diagnostics (`EMIT.*`, `READ.*`) alongside the other Findings:

```sh
bin/bmopf analyze-case --input test/data/SWER/Master.dss --detail summary --pretty
```

Files the deck refers to (`redirect` and `compile` scripts, coordinate files,
and `file=` data such as load shapes) are hashed into the response `inputs`
with role `case_include` (`source_include`, `target_include`). The scan that
finds them is lexical. It does not follow `cd` or `set datapath`, and neither
does PowerIO's reader, which resolves each include against the file that names
it; a test keeps the two in agreement. PowerIO itself refuses an include that leaves the deck's directory
(`READ.DSS.INCLUDE_REFUSED`). A failed conversion is an `error` response with
code `dss_conversion_error` whose message carries PowerIO's code and failure
diagnostics. Solver results (`--result`, `result_path`) remain JSON: a result
written by `write_result` or an OPF solution exchange file.

## Parse and inventory one case

The parse-only route decodes a BMOPF JSON document, applies the same supported
forward migrations and terminal normalization as [`parse_bmopf`](@ref), and
returns a small intake inventory:

```sh
bin/bmopf parse-case --input recipes/parse_case/input.json --pretty
```

Julia callers use `execute_case_parse(net)` after `parse_bmopf`. The result
has `network_name` (the top-level `name`, else `meta.title`), `declared_schema_uri`, `is_timeseries`,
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

### Limiting the result sections

The per-section analysis data under `result.results` (connectivity, voltage
levels, domain rules and so on) is usually much larger than the Findings: tens
of kilobytes for a toy case, far more for a real feeder. To return only the
sections you need, use `execute_analysis(net; result_sections=["connectivity"])`,
CLI `analyze-case --section connectivity` (repeatable), or the MCP
`result_sections` argument. An empty selection (Julia `String[]`, CLI
`--detail summary`) returns no sections. The severity summary and the complete
`findings` array are always returned, and the analysis itself is unchanged.
An unknown section name is an error that lists the available names. The
selection is recorded in request parameters as `result_sections`, where `null`
means all sections.

The Julia API and CLI return every section by default. The MCP tools default
to `"detail": "summary"` (no sections) because their output enters a model's
context; pass `"detail": "full"` for every section. Section selection is
applied first, and `max_list_items` then bounds what remains. Solution
verification accepts the same options and always returns `results.verdict`.

### Overriding the configuration

`execute_analysis(net; config_path="override.toml")`, CLI `--config
override.toml`, or the MCP argument `config_path` deep-merges a TOML file over
the packaged `config/default.toml` with [`load_config`](@ref). The file needs
only the keys it changes; an unknown key or a value of the wrong kind is an
error. Solution verification accepts the same option, which is how a caller
changes the `[solution]` acceptance tolerances. `spatial_enabled` and
`terminal_usage_ledger` take precedence over the same keys in the file. An
analysis records the settings that differ from the defaults in
`results.config`; a verification echoes the tolerances in force in
`results.verdict.tolerances`. The CLI and MCP adapters hash the file into
`inputs` with role `config`.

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
shortened. `result_sections` (CLI `--section`, `--detail summary`) and
`config_path` (CLI `--config`) work as for analysis. `operability=true` (CLI
`--operability`, MCP `"operability": true`) also runs [`check_operability`](@ref)
on the solved point and returns its block as `results.verdict.operability`; it
never changes the feasibility status. The request echo records the flag
only; the configuration or a block carried by the result can run the check
too, so the presence of `verdict.operability` says whether it ran. Solver termination, operation status and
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
| `input_error` | CLI | 1 | An input file (case, result or `--config` file) does not exist |
| `dss_conversion_error` | CLI, MCP | 1 | An OpenDSS deck could not be converted; the message carries PowerIO's code and diagnostics |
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
| `verify_operability` | `verify-solution --operability` on the high- and low-voltage roots of one load | Neither fails a feasibility check; `I.SOL.OPERABILITY_NO_LOAD_CONNECTED` for the high root and `W.SOL.OPERABILITY_OUTSIDE_CERTIFIED_REGION` for the low one | Feasibility does not identify the intended operating point ([Check the operability of a solution](@ref howto-operability)) |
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
returns the `0.7.0` execution envelope as `structuredContent`, with the same
JSON as text in `content`. A failed tool call returns a schema-valid execution
error with MCP `isError = true`. An unknown tool name or malformed request gets
a JSON-RPC error instead. The server accepts MCP protocol versions
`2025-11-25` and `2025-06-18`.

Every tool advertises the execution-response schema as its `outputSchema`.
The server also exposes six read-only resources:

| Resource | Content |
|---|---|
| `bmopf://execution/manifest` | The executable-knowledge manifest |
| `bmopf://execution/response-schema` | The execution-response JSON Schema |
| `bmopf://examples` | Bundled BMOPF and OpenDSS cases with ready-to-use arguments for every tool |
| `bmopf://schemas/opf-solution` | The OPF solution exchange schema (`schemas/opf-solution.schema.json`) |
| `bmopf://schemas/config` | The configuration schema (`schemas/config.schema.json`) |
| `bmopf://config/default` | The packaged `config/default.toml`, as TOML |

The examples let a new user try each tool without knowing any paths. Case tools accept OpenDSS decks as described in
[OpenDSS input](#OpenDSS-input); a deck whose files resolve (through symlinks)
outside the allowed roots is refused before it is read. Every tool is
annotated `readOnlyHint: true`, `destructiveHint: false` and
`openWorldHint: false`, carries a human-readable title, and documents each
argument in its input schema.

| Tool | Required arguments | Optional arguments |
|---|---|---|
| `bmopf_parse` | `path` | |
| `bmopf_analyze` | `path` | `time_index`, `spatial_enabled`, `terminal_usage_ledger`, `detail`, `result_sections`, `max_list_items`, `config_path` |
| `bmopf_verify_solution` | `case_path`, `result_path` | `time_index`, `detail`, `result_sections`, `max_list_items`, `config_path` |
| `bmopf_explain_finding` | `code` | |
| `bmopf_check_parallel_member_limits` | `source_path`, `target_path`, `member_ids`, `aggregate_id` | `atol`, `rtol` |
| `bmopf_check_neutral_ground_reference` | `source_path`, `target_path`, `bus_mapping` (object, source bus to target bus) | `atol`, `rtol` |

The server rejects unknown arguments. The `inputs` records hold the resolved
absolute path of every file read, including an OpenDSS deck's referenced files
(`case_include`) and a configuration file (`config`).

`bmopf_analyze` and `bmopf_verify_solution` return the compact form by
default: the severity summary and every Finding, without the per-section data
(see [Limiting the result sections](#Limiting-the-result-sections)). Request
specific sections with `result_sections`, or all of them with
`"detail": "full"`; `bmopf_verify_solution` always returns
`result.results.verdict`. `max_list_items` (default 100) then caps every list
in what is returned and records each cut in `result.truncations`, as for the
CLI. `config_path` names a TOML file that overrides keys of
`config/default.toml`, for example the `[solution]` acceptance tolerances; it
is allowlisted like a case file. `result_path` may be an OPF solution exchange
file (`BMOPFTools.opf_solution/1`) or a result written by
[`write_result`](@ref).

The server never runs a power-flow or OPF solver, and its instructions and
tool descriptions tell the assistant so. `bmopf_verify_solution` therefore
needs a result file produced elsewhere, for example by [`solve_opf`](@ref) and
[`write_result`](@ref).

### Start the server

The server is the `BMOPFTools.MCPServer` module, precompiled with the package.
Three launchers start the same newline-delimited stdio loop:

| Route | Command | Requires |
|---|---|---|
| Repository checkout | `/absolute/path/to/BMOPFTools.jl/bin/bmopf-mcp` | an instantiated checkout |
| Installed Pkg app | `bmopf-mcp` (in `~/.julia/bin`) | Julia 1.12+ |
| Any environment with BMOPFTools | `julia --project=ENV -m BMOPFTools.MCPServer` | Julia 1.12+ |

To install the app without a checkout, run in the Julia package REPL:

```julia-repl
pkg> app add https://github.com/frederikgeth/BMOPFTools.jl
```

and add `~/.julia/bin` to your `PATH`. The app pins the Julia executable it
was installed with, so it does not depend on the client's `PATH`. For
`bin/bmopf-mcp`, set the `JULIA` environment variable to an absolute `julia`
path if the client cannot find `julia`; desktop apps often do not inherit the
login shell's `PATH`.

### Allowed files

Input paths are read-only and restricted to the package directory by default:
the checkout for `bin/bmopf-mcp`, or the installed package (which contains the
recipe inputs) for the app. To allow case, result and configuration files
elsewhere, set `BMOPFTOOLS_MCP_ALLOWED_ROOTS` to a list of directories
separated by the OS path separator (`:` on macOS and Linux, `;` on Windows).
Setting it replaces the default, so include the package directory if you still
need its files. Existing files are resolved through symlinks before
containment is checked. Prefer absolute paths in tool arguments. A relative
path is resolved against the first allowed root, never against the server's
working directory, which the MCP client chooses.

At startup the server writes its version and allowed roots to stderr, which
most clients show in their MCP logs. A missing or non-directory root stops the
server with exit code 1 instead of failing every later tool call.

### Startup time

With current precompile caches the server answers `initialize` in about a
second, and analyzes or verifies the bundled cases, BMOPF or OpenDSS, in well
under a second from the first call; larger networks take as long as the
analysis itself. The package's precompile workload runs these requests at
install time. It adds about 40 seconds to precompiling BMOPFTools; without it,
the first `initialize` takes about 9 seconds and the first analysis about 20
more (Apple M-series, Julia 1.12). Users who never start the server can skip it
with the PrecompileTools preference `precompile_workload = false` under
`[BMOPFTools]` in `LocalPreferences.toml`. After installing or
updating the package, the first launch precompiles it, which can take a minute
and exceed a client's connection timeout. Warm it once from a terminal; the
server exits as soon as its input closes:

```sh
/absolute/path/to/BMOPFTools.jl/bin/bmopf-mcp < /dev/null
```

Claude Code waits 30 seconds for a server to start (`MCP_TIMEOUT`, in
milliseconds) and Codex 10 seconds (`startup_timeout_sec`); raise these if
startup still times out.

### Register it with a client

**Claude Code in this repository.** The checkout ships a project-scoped
`.mcp.json` that registers `bmopftools` through `bin/bmopf-mcp`. Claude Code
asks once whether to enable project servers; run
`claude mcp reset-project-choices` to be asked again. To allow cases outside
the checkout, start Claude Code with `BMOPFTOOLS_MCP_ALLOWED_ROOTS` set; the
file forwards it, and an unset or empty value means the checkout.

**Claude Code elsewhere:**

```sh
claude mcp add --transport stdio \
  --env BMOPFTOOLS_MCP_ALLOWED_ROOTS=/absolute/path/to/cases \
  bmopftools -- /absolute/path/to/BMOPFTools.jl/bin/bmopf-mcp
```

**Codex:**

```sh
codex mcp add bmopftools \
  --env BMOPFTOOLS_MCP_ALLOWED_ROOTS=/absolute/path/to/cases \
  -- /absolute/path/to/BMOPFTools.jl/bin/bmopf-mcp
```

then raise the startup timeout in `~/.codex/config.toml`:

```toml
[mcp_servers.bmopftools]
command = "/absolute/path/to/BMOPFTools.jl/bin/bmopf-mcp"
startup_timeout_sec = 60

[mcp_servers.bmopftools.env]
BMOPFTOOLS_MCP_ALLOWED_ROOTS = "/absolute/path/to/cases"
```

**Claude Desktop.** Add the server to `claude_desktop_config.json` (Settings >
Developer > Edit Config; on macOS
`~/Library/Application Support/Claude/claude_desktop_config.json`, on Windows
`%APPDATA%\Claude\claude_desktop_config.json`) and restart the app:

```json
{
  "mcpServers": {
    "bmopftools": {
      "command": "/absolute/path/to/BMOPFTools.jl/bin/bmopf-mcp",
      "env": {
        "BMOPFTOOLS_MCP_ALLOWED_ROOTS": "/absolute/path/to/cases",
        "JULIA": "/absolute/path/to/julia"
      }
    }
  }
}
```

With the installed app, use `/Users/you/.julia/bin/bmopf-mcp` as `command`
and drop `JULIA`.

**ChatGPT.** ChatGPT's custom MCP connectors reach remote servers over HTTP or
SSE; it does not launch a user-configured local stdio command, so it cannot
start this server directly. Use Codex or another stdio-capable client.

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
