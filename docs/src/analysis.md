# Analysis & reports

This page is for anyone who has run [`analyze`](@ref) and wants to know what it
did with the network, in which order, and how to read what it returned. It covers
the steps of a run, the sixteen passes, the report, and how Findings are worded
and merged. To find a tutorial or a how-to for a task, start at
[Inspect and prepare cases](@ref inspect-prepare).

[`analyze`](@ref) takes a network dictionary or the path of a BMOPF JSON file and
returns a [`SummaryReport`](@ref):

```julia
report = analyze(net)                                     # a dictionary from parse_bmopf or from_dss
report = analyze("case.json")                             # a file
report = analyze(net; region = "AU-QLD")                  # also compare with regional reference data
report = analyze(net; config = load_config("rules.toml")) # your thresholds
```

`report.results` holds one result dictionary per pass, and `report.findings` the
Findings of all passes in one list.

## What happens in a run

![Flow of analyze: the network is prepared as a copy, eight passes describe it, eight passes judge it, the findings are gathered, and the report is returned. Thresholds and options enter the passes that use them, and regional reference data enters the service-area and provenance passes only when a region or an earthing profile is set.](assets/analysis/analysis_flow.svg)

1. **Prepare.** The passes work on a prepared copy. For a time-series network it is
   the snapshot at `t_index`. Terminal roles that the case leaves implicit are
   worked out once, and a `null` limit is read as no limit.
2. **Describe.** Eight passes establish what the network is: its components, its
   voltage levels, what is connected to what, and where its data seems to come from.
3. **Judge.** Eight passes hold it against requirements: the schema, plausible
   values, consistent references, and what an optimal power flow needs.
4. **Gather.** The report lists which checks could be made
   (`results[:assessment]`), which comparisons with regional data were made
   (`results[:regional_checks]`), and merges repeated Findings
   ([Report consolidation](#Report-consolidation)).

The split describes the purpose of a pass, not the kind of output: describing
passes raise Findings too.

A run does not change your network, does not solve a power flow or an OPF, and does
not stop at an `ERROR` Finding. A case with errors gets a full report, but read its
errors first, because later results build on the same data.

Most of a run is independent of where the network is. Two passes can also compare
the case with the reference data or practice of one region, and do so only when you
ask. [General and regional checks](@ref general-regional-checks) explains the
difference.

## The passes

The passes run in the order of the two tables. "Also reads" names what a pass takes
from an earlier pass, and the configuration tables that change its outcome; all passes read the
prepared network. Each pass is also a function you can call on its own. It then
derives the voltage levels itself, except for `service_area_analysis`: pass it the result of
`voltage_level_analysis` as `voltage_levels`, or it skips the load-placement and
service-line checks.

### Passes that describe the network

| `results` key | Function | What it tells you | Also reads |
|---|---|---|---|
| `:inventory` | [`inventory_analysis`](@ref) | What is in the case: component counts, total load and generation capacity, breakdowns per type | |
| `:voltage_levels` | [`voltage_level_analysis`](@ref) | Which nominal voltage each bus has, followed from the sources through the transformer ratios; the levels, the transitions between them, and lines that join two levels | |
| `:connectivity` | [`connectivity_analysis`](@ref) | What is connected: components, radial or meshed, depth, dangling buses, galvanic zones and their phases, transformer banks, loops, switch states; with coordinates also `["spatial"]` ([Spatial diagnostics](spatial_diagnostics.md)) | voltage levels; `[spatial]` |
| `:service_areas` | [`service_area_analysis`](@ref) | What each transformer supplies: buses without equipment, dead-end branches, areas joined by lines and closed switches, whether loads share buses while service ends nearby are empty, and whether service lines match the phases of the equipment behind them | voltage levels; `[provenance.load_placement]`, region |
| `:diversity` | [`diversity_analysis`](@ref) | How varied the data is: parameter spread per category, duplicates, phase imbalance, symmetry | `[diversity]`, `provenance.dss_defaults.pf` |
| `:operational` | [`operational_analysis`](@ref) | How the case is loaded: total load and generation, transformer utilization at nominal load, line-limit coverage, feeder lengths | `[operational]` |
| `:load_models` | [`load_model_analysis`](@ref) | How loads respond to voltage: models by type, exponential loads that equal a ZIP load, nonlinear loads on buses without a lower voltage bound | |
| `:provenance` | [`provenance_analysis`](@ref) | Where the data seems to come from: impedance classification, wires per level, neutral earthing, OpenDSS default values, regulator patterns, the convention statement, and comparison with regional references | voltage levels; `[provenance]`, region |

### Passes that judge it

| `results` key | Function | The question it answers | Also reads |
|---|---|---|---|
| `:preflight` | [`infeasibility_preflight`](@ref) | Can an OPF be feasible? Generation adequacy, voltage-bound coverage, conflicting bounds, generators without a reactive-power bound, topological risk | |
| `:schema` | [`schema_check`](@ref) | Are there fields the data model does not know, or numbers that cannot be read? They are listed, not rejected | |
| `:completeness` | [`completeness_check`](@ref) | Is a required field missing? Coverage of the optional ones | |
| `:domain_rules` | [`domain_rules_check`](@ref) | Are the values plausible? Signs of bounds, power factors, costs, impedances, transformer ratios, zero limits and lengths, angle units, load-model coefficients | voltage levels; `[domain_rules]` |
| `:redundancy` | [`redundancy_check`](@ref) | Is anything superfluous? Zero loads and shunts, mergeable loads and lines, parallel records, unused or duplicate linecodes | |
| `:integrity` | [`integrity_check`](@ref) | Is the case consistent? References, dimensions, padded matrices, a voltage reference for every galvanic island, a way back for the current of every load, low-impedance lines | `[integrity]` |
| `:spec` | [`spec_conformance_check`](@ref) | Does it follow the specification rules that the JSON Schema cannot express? Single source, configurations, transformer maps, terminal types, matrix storage | |
| `:benchmark` | [`benchmark_readiness_check`](@ref) | Is it a meaningful OPF benchmark? A well-posed objective, more than a slack source, coverage of bounds and limits, augmentation suggestions | |

The [result-key reference](analysis_results.md) lists the contents of each result, and the
[configuration reference](config_reference.md) every setting.

## The report

[`render`](@ref) writes nine sections, as terminal text (with ANSI color on a
color terminal) or as Markdown when the path ends in `.md`
([`BMOPFTools.render_markdown`](@ref)). A `.json` path writes the structured
results instead:

1. **Component inventory**
2. **Voltage levels**: level table and transformer transitions
3. **Connectivity & topology**
4. **Diversity & variance**
5. **Loading & operational summary**
6. **Infeasibility pre-flight**
7. **Provenance & model conventions**: the convention statement, wires per
   level, neutral grounding, linecode classification, OpenDSS default
   fingerprints, earthing system per galvanic zone
8. **Spec conformance & benchmark readiness**: including structural integrity
   and augmentation suggestions
9. **Data quality summary**: every finding, grouped by severity

Above the sections, the report states which checks could be made and which regional
checks ran. The header repeats the convention statement, so a case's modeling
assumptions are visible before any numbers. For the European four-wire fixture it reads:

```@example convention
using BMOPFTools

fixture = joinpath(pkgdir(BMOPFTools), "test", "data", "profiler_systems",
                   "eu_tn_four_wire.json")
print(analyze(parse_bmopf(fixture)).results[:provenance]["convention"])
```


## Findings

Each [`Finding`](@ref) carries severity, a stable code, the producing
section, component type/id, a human message and an optional machine-readable
`detail` dict. An `ERROR` means the case or result is certainly wrong or
undefined as stated, a `WARNING` needs your judgment, and an `INFO` is context
that needs no action if the case is as you intended. The
[severity rules](@ref finding-severity) give the full definitions and how a
code is assigned its severity.

Filter with [`errors`](@ref) / [`warnings`](@ref) / [`infos`](@ref), and
match on `f.code`, because message text is not stable. The complete catalog with
triggers and rationale is in the [finding-code reference](findings.md).


## Report consolidation

Each pass emits one Finding per affected component, and two passes can describe
the same root cause from their own angle. On a feeder with a thousand sub-meter
line segments that is a thousand findings for one fact. `analyze` therefore
finishes with a consolidation step so that the report grows with the number of
distinct problems rather than the number of components:

- **Roll-up.** An `I.` or `W.` code raised on more than
  `config["report"]["rollup_threshold"]` components (default 25) of one type,
  from one pass, becomes one Finding with the same code and severity. Its
  `component_id` is `nothing`, `detail["components"]` lists the component ids,
  `detail["count"]` their number and `detail["by_component"]` each original
  message and detail; it is a read-only dictionary, and for the most frequent
  codes a record is created when it is read. Where an id alone is not unique, as for transformers of
  different subtypes, the keys are wider (`"subtype/id"`) and each record
  carries its own `component_id`, which [`expand_findings`](@ref) restores.
- **Subsumption.** A Finding is dropped when a stronger one states the same
  fact about the same component: `I.PROV.LINE_SWITCH_LIKE` on a line that also
  raises `W.DOM.LINE_LOW_IMPEDANCE`, and `W.OPS.LINE_UNCONSTRAINED` when
  `W.PROV.I_MAX_ABSENT` names the same lines.

`E.` Findings are never rolled up or dropped. Nothing is lost:
`results[:consolidation]` records every roll-up and subsumption that
consolidation made, and [`expand_findings`](@ref) returns one Finding per
component again.

The example adds 30 loads with power factor 0.55 to a small feeder. Each is
below the default `pf_min` of 0.70, so the domain-rules pass raises
`W.DOM.LOAD_PF_LOW` 30 times, and consolidation turns them into one roll-up:

```@example consolidation
using BMOPFTools

fixture = joinpath(pkgdir(BMOPFTools), "test", "data", "profiler_systems",
                   "eu_tn_four_wire.json")
net = parse_bmopf(fixture)
for k in 1:30
    load = deepcopy(net["load"]["h3"])
    load["q_nom"] = load["p_nom"] .* tan(acos(0.55))
    net["load"]["pf_low_$k"] = load
end

report = analyze(net)
low_pf = only(filter(f -> f.code == "W.DOM.LOAD_PF_LOW", report.findings))
println("rolled up: ", is_rolled_up(low_pf), ", components: ", low_pf.detail["count"])

per_component = expand_findings(report)       # one Finding per affected component
println(count(f -> f.code == "W.DOM.LOAD_PF_LOW", per_component), " after expand_findings")

cfg = load_config(); cfg["report"]["rollup_threshold"] = 0   # disable roll-up
unrolled = analyze(net; config = cfg)
println(count(f -> f.code == "W.DOM.LOAD_PF_LOW", unrolled.findings), " with roll-up disabled")
@assert is_rolled_up(low_pf) && low_pf.detail["count"] == 30                 # hide
@assert count(f -> f.code == "W.DOM.LOAD_PF_LOW", per_component) == 30       # hide
@assert count(f -> f.code == "W.DOM.LOAD_PF_LOW", unrolled.findings) == 30   # hide
nothing # hide
```

A few codes are emitted in the roll-up shape by the pass itself, whatever the
threshold: `I.PRE.XFMR_COIL_UNASSESSED` lists every transformer outside the
coil-headroom screen's domain in one Finding. [`is_rolled_up`](@ref) and
[`expand_findings`](@ref) treat it like a consolidation roll-up, but it is not
listed in `results[:consolidation]`, and `rollup_threshold = 0` does not split
it.

The individual passes (`domain_rules_check`, `provenance_analysis`, …) are not
consolidated when you call them directly.

## Evidence qualified profiler results

Many INFO and WARNING Findings flag data that *might* mislead a study. They are
hints, not verdicts: each one says what the data most likely means, why that
would matter, what else could explain it and what to check. Read them as a
colleague's margin notes on a case you are building or modifying, whether you
work alone or with an AI assistant.

### Reading a hint

Hints that carry review guidance store it in `detail["interpretation"]`. The
markdown report shows it under each Finding ("How to read this"); the terminal
report adds the main alternative and the first check; JSON and
`explain_finding(finding)` return all of it:

- `observations`: what was measured, e.g. matrix statistics compared with
  the reference patterns (`pattern_comparison`).
- `possible_explanations`: the usual reading first.
- `implications`: what goes wrong in a study if that reading is true.
- `alternatives`: other plausible readings of the same data.
- `suggested_checks`: the cheapest useful check first.
- `supporting_context`: case facts that strengthen or weaken the hint, e.g.
  which lines actually use a linecode and at what voltage.
- `learn_more`: documentation pages (`page`, `section`, `url`) that explain the
  underlying physics or modeling choice.
- `automation_guidance`: always `review`, with additional evidence required
  before changing the model. An AI assistant should investigate, not edit.

Each guidance list is ordered and holds `{"id", "text"}` records: match the
stable `id` in code, show the `text` to people.

In the Japanese three-wire fixture a three-conductor linecode raises the
Kron-reduction hint. The linecode is used only on MV lines, where three-wire
construction is common, and the implication adapts to that context:

```@example hint
using BMOPFTools

fixture = joinpath(pkgdir(BMOPFTools), "test", "data", "profiler_systems",
                   "jp_three_wire_v_connection.json")
report = analyze(parse_bmopf(fixture))
hint = first(filter(f -> f.code == "I.PROV.IMPEDANCE_TRANSFORM_KR", report.findings))
guide = explain_finding(hint)["interpretation"]
println(guide["automation_guidance"]["disposition"])
foreach(h -> println("- ", h["text"]), guide["implications"])
observed = first(values(guide["observations"]["by_linecode"]))
@assert guide["automation_guidance"]["disposition"] == "review" # hide
@assert haskey(observed, "pattern_comparison")                  # hide
sort(collect(keys(observed)))
```

The impedance provenance hints (`I.PROV.SEQ_DERIVED`, `I.PROV.DECOUPLED_PHASES`,
`I.PROV.IMPEDANCE_TRANSFORM_*`) are explained in
[How network diagnostics work](methodology.md#Impedance-provenance-hints).
