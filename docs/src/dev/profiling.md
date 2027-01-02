# Profiling pipeline: structure and priorities

This page is for contributors who add a check to the analysis side of
BMOPFTools. [`analyze`](@ref) turns a network into a [`SummaryReport`](@ref)
of Findings, and [`profile_solution`](@ref) turns a solved case into a
[`SolutionReport`](@ref). The page says which pass owns which subject, the
rules a new check follows, what makes a good new Finding, and what is out of
scope.

## What runs, in order

`analyze` calls the passes below in this order. Each appends to one Finding
log and returns one result dict, stored under its `results` key. A new check
belongs in the pass that owns its subject; a new pass is rarely the right
answer.

| Order | `results` key | Source | Hosts |
|---|---|---|---|
| 1 | `:inventory` | `analysis/inventory.jl` | component counts, transformer phase labels |
| 2 | `:voltage_levels` | `analysis/voltage_levels.jl` | level propagation, ratio consistency; high-leg units come from `analysis/transformer_banks.jl` |
| 3 | `:connectivity` | `analysis/connectivity.jl` | graph, banks (`analysis/transformer_banks.jl`), DC links, zone classification, supply-phase consistency, switch scenarios, and the whole spatial pass (`analysis/spatial*.jl`) |
| 4 | `:service_areas` | `analysis/service_areas.jl` | equipment-free buses, dead-end branches, the network on each side of a transformer (downstream sides from `analysis/transformer_downstream.jl`), loads on too few buses (`analysis/load_placement.jl`), phases of the service lines (`analysis/service_lines.jl`) |
| 5 | `:diversity` | `analysis/diversity.jl` | load and line parameter spread |
| 6 | `:operational` | `analysis/operational.jl` | loading (downstream sides from `analysis/transformer_downstream.jl`), limit coverage, feeder reach (`analysis/feeder_reach.jl`) |
| 7 | `:load_models` | `analysis/load_models.jl` | load-law inventory |
| 8 | `:provenance` | `analysis/provenance/*.jl` | linecodes, wires, grounding, earthing zones, tool-default fingerprints |
| 9 | `:preflight` | `infeasibility/preflight.jl` | adequacy, bound conflicts, coil headroom |
| 10–16 | `:schema` … `:benchmark` | `validation/*.jl` | schema, completeness, domain rules, redundancy, integrity (voltage-reference evidence in `validation/voltage_reference.jl`, references and terminal use in `validation/node_use.jl`, lines and limits in `validation/line_checks.jl`), spec conformance (terminal roles from `_plain_nodes` in `validation/device_indexing.jl`), benchmark readiness |
| — | `:assessment` | `report/assessment_coverage.jl` | which tracked checks were assessed |
| last | `:consolidation` | `report/finding_consolidation.jl` | roll-up and subsumption of the finding log |

Rules that follow from this structure:

- **A pass emits one Finding per affected component.** Do not aggregate inside
  a check to reduce noise; the consolidation step does that for every code, and
  `expand_findings` restores the per-component records.
- **Batch a code that is raised on most components.** `_push_batch!`
  (`report/finding_batch.jl`) takes the component ids, a small evidence record
  each, and a function that writes the message and detail when they are read.
- **Pack a long list of records.** `analyze` stores the lists that grow with the
  network as `_PackedRecords` or `_PackedTable` (`report/packed_records.jl`)
  when their pass is done. The pass itself builds ordinary dictionaries. Add a
  list to the functions at the end of that file.
- **Read the topology from the tables.** `_topology(net)`
  (`analysis/topology.jl`) gives the branches, DC links and galvanic zones of a
  case as numbers, on the internal `NetworkTables`. It is built once per run and
  accepts faulty cases: a reference that names nothing is row 0, and `_given`
  returns the original value. The voltage levels, the connectivity pass, the
  switch scenarios, the galvanic zones, the earthing analyses and the search
  for a voltage reference use it.
- **Read earthing from one place.** `_earthing(net)`
  (`analysis/provenance/earthing.jl`) gives the ties of terminals to the ground
  reference, the neutral of each bus and the self impedance of each conductor,
  built once per run on the same tables.
- **Screen, then explain.** Decide first, from ids and roles, whether an
  element can raise anything, and build its evidence dictionary only then.
  Whole-network lookups go through `_memoized`, once per run.
- **One root cause, one Finding.** If a new check restates what another already
  says about the same component, add the pair to `_SUBSUMED_BY` rather than
  emitting both.
- **Thresholds come from the `config` argument.** Read them from the call's
  configuration with a packaged fallback; a module-level constant cannot be
  overridden per study.
- **Resolve the neutral through the case's terminal roles**
  (`_case_neutral_labels`), not through the name `n`.
- **Name the domain.** A check that applies only to some system types returns
  an explicit inapplicable or indeterminate result outside them; it does not
  guess. New system types get a fixture in `test/data/profiler_systems` and a
  row in [System types and regional practice](../tutorial_system_types.md).
- **A comparison with one region's data or practice is opt-in.** It reads its region
  through `_effective_region`, returns `not_covered` where the package has no data
  for the region, adds a record to the block of `report/regional_checks.jl`, and cites the source of its
  data. A general check states in `config/default.toml` what its default assumes
  ([General and regional checks](../general_regional_checks.md)).
- **Keep the report quiet on a clean case.** The regional fixtures must stay
  free of errors and warnings; `test/profiler_regional_tests.jl` enforces
  it.
- **Do not re-derive what the solver stamps.** A check that depends on how a
  device is modeled reads the same rules the builder does. For `ibr` devices
  that is `src/validation/ibr_rules.jl`; `test/ibr_rules_tests.jl` holds the
  profiler's conclusions against an independent LP. A single solve that
  returns zero current shows zero is feasible, not that it is forced.
- **Follow conductors, not labels or bus names.** `_conductor_groups`
  (`analysis/transformer_banks.jl`) is the one place a conductor is followed
  from bus to bus, and `_DisjointSets` (`analysis/disjoint_sets.jl`) the one
  union-find. A verdict must survive
  renaming a bus, reversing a switch and relabeling a terminal; the bank tests
  in `test/profiler_transformer_banks_tests.jl` apply those rewrites to every case.

## Semantics and data quality come first

The value of this pipeline is faithful semantics and data quality, not the
number of checks. Ingestion is a semantic projection onto the canonical model
(see the [conversion philosophy](../conversion.md)). The analysis layer makes
a case's meaning, assumptions, and data-quality issues explicit: the
modeling-convention statement, the provenance checks, and the
benchmark-readiness assessment.

So the bar for a contribution is: does it improve how faithfully the pipeline
understands a case, or how clearly it reports a real problem? A check that
adds noise, or that fires on a distinction without a difference, is a regression
even if it is technically correct.

## [Prioritize high-impact, high-likelihood findings](@id Prioritise-high-impact,-high-likelihood-findings)

Triage a new Finding on two axes:

- **Impact:** how much does it change a downstream user's decision? A Finding
  that flags an unsolvable or physically wrong case has high impact; a
  cosmetic note has low impact.
- **Likelihood:** how often does the condition occur in real converted data?

Prioritize Findings that are high on both. The
[Task Force feedback document](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/docs/taskforce_feedback.md)
is ordered roughly by impact for this reason; new Findings should aim for
the top of that ordering, not the long tail. Every new code still needs a row in
the [finding-code reference](../findings.md) with its trigger and rationale, and
must respect the stable-code contract in the [style guide](style_guide.md).

## Currently out of scope (but open to it)

Some modeling capabilities are out of scope for now. Proposals are welcome,
but they go through the Task Force and the migration path (see
[Versioning](versioning.md)) rather than being added here directly:

- **Earth as a conductor.** The earth is the ideal 0 V reference. Dedicated
  earth/PE wires can be declared as terminals (see
  [terminal conventions](../conventions.md)) and grounding impedances as shunts,
  but the soil itself is not represented as a separate conductor with its own
  impedance.
- **n-wire polyphase.** Buses and lines beyond the up-to-four-wire model
  (arbitrary n-wire polyphase) are out of scope.
- **Harmonics.** The model is fundamental-frequency; harmonic representation and
  harmonic-related findings are out of scope.

!!! note "n-wire is not n-winding"
    The out-of-scope item is n-wire polyphase buses and lines. n-winding
    transformers are a different thing and are supported: see
    [`BMOPFTools.nwinding_yprim`](@ref) and the `n_winding` builder in
    `ext/BMOPFOpfExt/nwinding.jl`.

If you need one of these capabilities, open a discussion. The boundary can
move, but it moves through the spec, with a migration for existing cases.

## See also

- [Analysis & reports](../analysis.md): what each pass computes.
- [Finding-code reference](../findings.md): the complete catalog.
- [Methodology notes](../methodology.md): the physics and linear algebra behind
  the provenance checks.
