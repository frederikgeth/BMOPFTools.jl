# Use BMOPFTools with AI coding assistants

This guide is for engineers and researchers who use an AI coding assistant to inspect BMOPF cases, explain diagnostics, write Julia workflows, or contribute package changes. It shows how to connect an assistant to the package, what to ask it for, and how to check what it reports. The working rule throughout: run the assistant against a pinned BMOPFTools checkout, and require it to show the package outputs and checks behind each answer.

The guide applies equally to ChatGPT, Codex, Claude, and other assistants. BMOPFTools does not include an LLM retrieval service.

For machine discovery, start with the concise published
[`llms.txt`](https://frederikgeth.github.io/BMOPFTools.jl/dev/llms.txt) index.
It links the canonical documentation, executable manifests, response schema,
MCP adapter, and recipes; this page remains the fuller operating guide.

!!! important "Package behavior and scientific authority are different"
    BMOPFTools owns executable behavior: APIs, applicability checks, structured results, Finding codes, fixtures, and package tests. The companion *What Power-Network Models Preserve* resource owns the scientific statements, evidence status, misconceptions, and stable `PSK-*` identities.

    Use the book's grounded [ChatGPT guide](https://frederikgeth.github.io/multi-graph-book/dev/start/chatgpt-access/) or [Claude guide](https://frederikgeth.github.io/multi-graph-book/dev/start/claude-access/) when asking what the scientific evidence establishes. Use BMOPFTools when asking what a particular case, result, or executable contract does.

## Choose the working arrangement

What the assistant can verify depends on what it can run.

| Need | Recommended arrangement | Main limitation |
|---|---|---|
| Change or test the package | A coding assistant with a local repository checkout | It still needs explicit scope and verification requirements |
| Analyze a shareable case | A local coding assistant with the case and pinned environment | Results apply to that case and package revision |
| Discuss a small public example | A chat or Project with the relevant files and documentation | Uploaded files are a snapshot, not a live package installation |
| Analyze confidential network data | A locally controlled environment approved for that data | Do not upload protected models to an unapproved external service |
| Establish a general scientific conclusion | The book's grounded access route, followed by the relevant executable check | A package result alone is not a literature or evidence review |

An assistant with repository and terminal access can call the Julia API
directly or use the curated [JSON execution interface](execution_interface.md),
from the CLI or through the MCP adapter. Application integrations should consume
these structured outputs rather than scrape documentation or diagnostic prose.

## Connect an MCP client

BMOPFTools ships a read-only local MCP stdio server. Start it with
`bin/bmopf-mcp` from a checkout, or install it as the `bmopf-mcp` Pkg app
(Julia 1.12+) without one. Claude Code opened in the checkout offers it
automatically through the committed `.mcp.json`. Other stdio clients (Claude
Desktop, Codex, and others) register the command themselves; ChatGPT's
connectors need a remote HTTP server and cannot launch it. The
[MCP adapter section](execution_interface.md#MCP-stdio-adapter) gives the
launch routes, ready-to-paste client configurations, startup timeouts, and the
`BMOPFTOOLS_MCP_ALLOWED_ROOTS` allowlist for case files outside the package.

Use MCP when the assistant has no shell, or when you want its tool calls
restricted to these reviewed, read-only operations on declared folders. An
assistant with a terminal can run the same operations through `bin/bmopf`.
The case tools accept BMOPF JSON or an OpenDSS deck (`Master.dss`), and the
`bmopf://examples` resource lists bundled cases to try first. The server never
runs a solver; `bmopf_verify_solution` checks a result or OPF solution exchange
file produced elsewhere and opens with a verdict. The analysis and
verification tools return the Findings without the bulky per-section data by
default, and relative paths resolve against the first allowed root, so pass
absolute paths for case files elsewhere.

The server exposes package execution, not scientific retrieval. Keep the
book's `multi-graph-book` MCP server connected when the task also requires
evidence status, misconceptions, qualifications, or source-grounded scientific
interpretation.

## Give the assistant an operating contract

State the revision, task, inputs, permitted changes, and evidence expected in the response. A useful starting prompt is:

> Work against BMOPFTools revision `<commit or version>`. The task is `<analysis or change>`. Inputs are `<paths and their meaning>`. Do not invent BMOPF fields or infer semantics from names alone. Use documented APIs and match diagnostics by Finding code, not message text. Do not modify files outside `<scope>`. Run `<checks>`, report their exact outcome, and distinguish verified results from assumptions, unassessed dimensions, and unsupported conclusions.

For a repository contribution, also ask the assistant to read the root `AGENTS.md` and `ARCHITECTURE.md`, preserve unrelated working-tree changes, and show the final diff and test commands.

Record the package identity in reproducible work:

```julia
using BMOPFTools

Base.pkgversion(BMOPFTools)
```

For a development checkout, record the Git commit as well. The version number does not change with every commit, so two checkouts that report the same version can behave differently.

## Prompt templates

Each template below is a starting prompt for one task, followed by the package
entry points the assistant should use. The CLI equivalents and their response
format are in the [JSON execution interface](execution_interface.md); an `error`
response there means no evaluation occurred and must not be reported as `failed`
or `inapplicable`.

### Parse and inventory without validating

Use the narrow intake route when the user wants to know whether a JSON file can
be decoded and migrated, or wants a component inventory before full analysis:

```sh
bin/bmopf parse-case --input case.json --pretty
```

Report migration notes and terminal coercions as intake evidence. Do not say
the case is schema-valid, domain-valid, clean, or solver-ready: `parse-case`
does not run those checks. The CI-tested `recipes/parse_case` example makes the
distinction concrete by parsing a deliberately incomplete document whose
separate schema check emits `E.SCHEMA.REQUIRED`. Escalate to `analyze-case` when
the user asks whether the case is valid or usable.

### [Analyze and triage a case](@id Analyse-and-triage-a-case)

> Parse `<case.json>` with `parse_bmopf`, run `analyze`, and summarize errors, warnings, and informational Findings by stable code. For each material Finding, name the affected component, explain what the package established, and link to the relevant BMOPFTools documentation. Do not claim the case is OPF-ready merely because parsing succeeds. Do not edit the input. Return the commands used and any limitations of the analysis.

For a stable JSON response with an input hash, use:

```sh
bin/bmopf analyze-case --input case.json --pretty
```

Its `completed` status means the analyzer ran; it does not override the ERROR
or WARNING severities in `result.findings`. The CI-tested `recipes/analyze_case`
example demonstrates that distinction using the small tutorial network.

A minimal verifiable workflow is:

```julia
using BMOPFTools

net = parse_bmopf("case.json")
report = analyze(net)

errors(report)
warnings(report)
infos(report)
```

See [Analysis and reports](analysis.md), the [Finding-code reference](findings.md), and [Trust but verify](tutorial_trust_but_verify.md) for the interpretation expected from the assistant.

### Diagnose an OPF result

> Load `<case.json>` and `<result.json>` using the documented BMOPFTools interfaces. Profile the result, report bound violations, residuals, termination information, and any missing evidence by Finding code. Separate solver termination from independent solution validation. Do not treat a solver's “optimal” label as proof that every physical or data-model requirement was checked.

The relevant entry points are documented under [OPF result dictionaries](results.md) and [validating the OPF](validation.md).

For a hash-bound JSON report without rerunning the solver, use:

```sh
bin/bmopf verify-solution --case case.json --result result.json --pretty
```

The `recipes/verify_solution` example deliberately profiles a
`LOCALLY_SOLVED` result that emits `E.SOL.VOLT_VIOLATION`. Report three facts
separately: the solver termination in `result.result_meta.termination_status`,
the `completed` operation status, and the ERROR Findings.

### Explain a Finding code

Use the offline registry when the user asks what a stable BMOPFTools code means:

```sh
bin/bmopf explain-finding E.SOL.VOLT_VIOLATION --pretty
```

Report the canonical meaning and provenance separately from the observed
Finding instance. The catalog entry does not diagnose why the violation
occurred, identify an automatic repair, or prove that other checks passed.
Preserve empty `knowledge_ids` when no scientific-contract link is declared;
do not infer a PSK link from topical similarity. If the code belongs to an
external PowerIO namespace such as `EMIT.*`, use PowerIO's catalog rather
than inventing a BMOPFTools explanation.

Some Findings carry a recorded `interpretation`: `observations`,
`possible_explanations`, `implications`, `alternatives`, `suggested_checks`,
`supporting_context`, `learn_more` documentation links to cite when explaining
the hint, and `automation_guidance`. The codes that carry one are the
line-impedance provenance hints (`I.PROV.SEQ_DERIVED`,
`I.PROV.DECOUPLED_PHASES`, `I.PROV.KRON_LIKELY` and the three
`I.PROV.IMPEDANCE_TRANSFORM_*` codes), the feeder-length hints
`I.OPS.FEEDER_LONG` and `I.OPS.FEEDER_SHORT`, and the uncapped n-winding
transformer warning `W.OPS.XFMR_UNCONSTRAINED`. The
[profiler guide](analysis.md#Evidence-qualified-profiler-results) documents the
fields.

An INFO or WARNING can be useful without a verified cause; its severity is not
permission to change the model. Follow `automation_guidance`, whose
`disposition` is `review`: investigate the hypothesis, tell the user what it
would mean for their study, and obtain evidence before proposing an edit.

For a Julia `Finding` from `report.findings`, `explain_finding(finding)`
returns the catalog entry plus the recorded `interpretation`. An
`analyze_case` response already has the interpretation in each Finding's
`detail`, so read it there and use the code-only lookup for the catalog entry.
The analysis recipe's small network raises two such hints:

```@example assistants
using BMOPFTools

case = joinpath(pkgdir(BMOPFTools), "recipes", "analyze_case", "input.json")
response = execute_analysis(parse_bmopf(case))
findings = response["result"]["findings"]

# `detail` can be `nothing`, and most Findings carry no interpretation.
hinted = [f for f in findings
          if f["detail"] isa AbstractDict && haskey(f["detail"], "interpretation")]
json_finding = only(filter(f -> f["code"] == "I.OPS.FEEDER_SHORT", hinted))
guide = json_finding["detail"]["interpretation"]
catalog = explain_finding(json_finding["code"])
@assert Set(f["code"] for f in hinted) == Set(["I.OPS.FEEDER_SHORT", "I.PROV.KRON_LIKELY"]) # hide
@assert guide["automation_guidance"]["disposition"] == "review" # hide
@assert catalog["severity"] == "INFO" # hide
guide["automation_guidance"]
```

A Julia `Finding` method does not accept these JSON dictionaries. Code-only
CLI and MCP lookups stay catalog operations.

### Evaluate a scientific contract

Only `parallel_member_limit_preservation` and
`neutral_ground_reference_preservation` are available through the CLI and MCP.
The transformer tap-domain, winding-convention, decision-manifest and Kron
contracts below are Julia API calls; an assistant without a Julia session
cannot run them.

The same reporting rule applies to every contract below: report the status,
checked and unassessed dimensions, Findings, tolerances and witness; never convert
`inapplicable` or `indeterminate` into a pass or failure; and never promote a pass
beyond the property the contract checks.

> Evaluate `parallel_member_limit_preservation` for the declared source members `<IDs>` and target aggregate `<ID>`. Report the `ScientificContractResult` status, checked dimensions, unassessed dimensions, Findings, tolerances, and witness. If the result is `inapplicable` or `indeterminate`, do not convert it to a pass or failure. Treat `PSK-000001` as a link to the book's scoped scientific statement, not as a claim that the scalar implementation covers multiconductor or state-dependent branches.

Use [`check_parallel_member_limit_preservation`](@ref) and serialize results with [`contract_result_to_dict`](@ref). The [scientific-contract guide](scientific_contracts.md) defines the current applicability boundary.

For a grounding transformation, follow the pedagogical grounding tutorial and
declare the bus correspondence explicitly:

> Evaluate `neutral_ground_reference_preservation` for the declared source-to-target bus mapping. Report neutral identity, pairwise neutral continuity, and perfect-ground, finite-grounding, and source-reference relations separately. Do not infer preservation from matching `n` labels, and do not promote a representation-level pass to terminal-equation, earth-return, fault, touch-voltage, protection, or grounding-asset equivalence.

Use [`check_neutral_ground_reference_preservation`](@ref), the
[grounding tutorial](tutorial_grounding.md), and the runnable
`recipes/neutral_ground_reference` example.

For an adjustable transformer, use the same reporting discipline with an
explicit subtype and source/target transformer mapping:

> Evaluate `transformer_tap_domain_preservation` for source transformer `<subtype>/<ID>` and mapped target `<subtype>/<ID>`. Distinguish its tap decision interval from its start value. Report the interval classification and witness, then list every unassessed dimension. Do not describe a matching interval as transformer-equation, control, network-feasible-set, objective, or optimal-tap equivalence.

Use [`check_transformer_tap_domain_preservation`](@ref). The negative fixture
`transformer-tap-domain-loss-001` shows why retaining only the source start tap
is an inner restriction rather than preservation of the adjustable domain.

For a converter that changes transformer endpoint or terminal ordering:

> Evaluate `transformer_winding_convention_preservation` with explicit source/target transformer IDs and a one-to-one bus mapping. If terminal labels changed, provide the terminal-label mapping. Report winding incidence and winding-reference/ratio Findings separately. Do not treat a bare endpoint swap as an ordinary edge reorientation, and do not promote a pass to leakage, grounding, limit, complete-factor, or decision equivalence.

Use [`check_transformer_winding_convention_preservation`](@ref). Adjustable taps
must be checked separately rather than forced into this fixed-convention route.

For a transformation that is being promoted from terminal exactness to a
decision-equivalence claim:

> Evaluate the versioned transformation manifest with `check_decision_preservation_manifest`. Report missing, unsupported, and explicitly unresolved dimensions. Do not fill absent evidence from prose or infer that a passing completeness result authenticates evidence, validates mappings, compares feasible sets or objectives, or proves optimization equivalence. Use the relevant case-specific contracts to support individual manifest dimensions.

Use [`check_decision_preservation_manifest`](@ref). A correctly scoped
terminal-only manifest is `inapplicable` to this gate, not failed; the failure
arises only when a manifest claims exact decision equivalence without closing
the admissible-domain, observation, constraint, decision-variable, objective,
and recovery obligations.

For a proposed Kron reduction, start with the tutorial's grounding premise:

> Evaluate `check_kron_boundary_recovery` for the mapped four-wire source line and three-wire target. Report whether the eliminated neutral is perfectly grounded at every source endpoint, the Schur-complement boundary error and tolerance, and the declared recovery map. Do not call a floating or finite-grounded neutral exact merely because the reduced impedance has the Schur-complement numbers; do not promote a boundary pass to internal-limit, protection, decision, or solver equivalence.

Use [`check_kron_boundary_recovery`](@ref). The [grounding tutorial](tutorial_grounding.md)
shows the same distinction experimentally: perfect endpoint grounding gives an
exact three-wire boundary, while floating or finite grounding changes the
network behavior that the reduced model cannot represent.

### Contribute a package change

> Implement `<change>` on the current branch. First inspect the relevant public API, tests, documentation, and repository instructions. Preserve unrelated changes. Add focused positive, negative, boundary, and serialization tests in proportion to the change. Update Finding documentation and executable metadata when their stable identities or sources change. Run the focused tests, the stale-output check, and the relevant documentation build. Commit only after the diff and checks are clean.

An assistant should not hand-edit `generated/executable_knowledge.jsonl`. Changes begin in package code, fixtures, documentation, or `knowledge/executable.toml`, followed by the deterministic generator.

When the export contains a `property_suite` record, treat its generator domain,
seed algorithm, seed value, case count, oracle, minimization strategy, and
failure classification as part of the reproducibility contract. Replay the
committed suite before discussing a generated witness. An
`expected_contract_rejection` is a negative test of package behavior, not a new
scientific counterexample and not evidence beyond the linked contract's
declared scope.

## How to judge an assistant's result

Accept a package-level conclusion only when the response makes its evidence inspectable:

- the BMOPFTools version or commit is named;
- input paths and component mappings are explicit;
- public APIs, not invented helper behavior, produced the result;
- diagnostics are identified by stable Finding code;
- `passed`, `failed`, `inapplicable`, and `indeterminate` remain distinct;
- checked and unassessed dimensions are both reported;
- generated manifests or serialized results retain source and package identity where available; and
- the stated tests or reproduction commands actually ran successfully.

Treat these as warning signs:

- matching or suppressing a diagnostic by its prose message;
- inventing a BMOPF schema field because it exists in another tool;
- claiming a transformation is exact without naming the preserved object and domain;
- treating missing data or out-of-domain inputs as success;
- presenting an executable fixture as proof of a broader scientific statement;
- relying on the assistant's memory of package behavior instead of the pinned checkout; or
- modifying generated exports without updating their canonical inputs and hashes.

## Where each question belongs

Ask the source that owns the answer.

| Question | Primary authority |
|---|---|
| What does this BMOPF case contain? | BMOPFTools parser, analysis, and Findings |
| Does this result satisfy the package's validation checks? | BMOPFTools solution profiling and validation APIs |
| Does this source-to-target mapping pass an implemented contract? | BMOPFTools scientific-contract API |
| Why is the shortcut scientifically dangerous, and under what scope? | The book's PSK record, claims, misconception registry, and evidence artifacts |
| Does the current scalar witness generalize to another model class? | Unsupported until the book records the broader result and BMOPFTools implements an applicable contract |

For the commands, statuses and error codes behind these questions, see the
[JSON execution interface](execution_interface.md).
