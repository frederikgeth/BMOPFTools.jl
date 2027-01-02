# Analysis & reports

This page is for anyone who has run [`analyze`](@ref) and wants to know what
it checked and how to read what it returned. [`analyze`](@ref) runs sixteen
passes over a network dict and returns a [`SummaryReport`](@ref) holding
per-pass result dicts (`report.results`) and the combined finding log
(`report.findings`). For time-series networks the snapshot at `t_index` is
materialized first.

The page covers what runs, what the report contains, how to read a finding and
how the report is consolidated. The rest of the profiling material
is organized by what you are trying to do:

| You want to | Read |
|---|---|
| Learn the loop on a small case: run, read, decide, fix, recheck | [Profile your first messy case](tutorial_profile_messy_case.md) |
| See what the profiler says about your kind of network | [System types and regional practice](tutorial_system_types.md) |
| Bring an OpenDSS feeder in and clean up what the import invented | [Porting an OpenDSS feeder](tutorial_opendss_port.md) |
| Work through a large messy import end to end | [Findings triage case study](tutorial_triage.md) |
| Work through coordinates and line lengths | [Spatial cleanup tutorial](tutorial_spatial_cleanup.md) |
| Change a threshold | [Configure thresholds](howto_thresholds.md) |
| Accept a finding and keep a record | [Accept and track findings](howto_accept_findings.md) |
| Inspect a case visually, geographically or electrically | [Visualizing with Tellegen](visualization.md) |
| Understand the physics behind a provenance, integrity or readiness check | [How network diagnostics work](methodology.md) |
| Understand a grounding or neutral finding | [Grounding and neutral findings explained](grounding_findings.md) |
| Understand what the spatial checks infer from coordinates | [Spatial diagnostics explanation](spatial_diagnostics.md) |
| Look up a result key | [Analysis result keys](analysis_results.md) |
| Look up a spatial setting or result key | [Spatial analysis settings & result keys](spatial_reference.md) |
| Look up a finding code | [Finding-code reference](findings.md) |

## The passes

[`analyze`](@ref) runs these passes and stores each result under its key.

| `results` key | function | computes |
|---|---|---|
| `:inventory` | [`inventory_analysis`](@ref) | component counts, totals (load P/Q, generation capacity), per-type breakdowns |
| `:voltage_levels` | [`voltage_level_analysis`](@ref) | BFS voltage propagation from sources through transformer ratios; level clustering; transformer transitions; level-crossing violations |
| `:connectivity` | [`connectivity_analysis`](@ref) | components, radial/meshed verdict, degree and depth statistics, dangling buses, galvanic-zone phase topology (split-phase, SWER), transformer banks, cycle-rank decomposition, switch-state scenarios |
| `:service_areas` | [`service_area_analysis`](@ref) | buses without equipment (dead ends, pass-through points, junctions), dead-end branches with their line length, the areas joined by lines and closed switches, what each transformer side reaches, and whether loads share buses while service ends nearby are empty |
| `:diversity` | [`diversity_analysis`](@ref) | parameter spread per category (CV, duplicate tuples), phase imbalance, symmetry score |
| `:operational` | [`operational_analysis`](@ref) | total load/generation, transformer utilization at nominal load (downstream BFS), line thermal-limit coverage |
| `:load_models` | [`load_model_analysis`](@ref) | load model breakdown by type, voltage-dependent load count, exponential loads that are ZIP-equivalent (integer exponents), nonlinear loads on buses without a lower voltage bound |
| `:provenance` | [`provenance_analysis`](@ref) | impedance classification (balance tiers, passivity, sign structure), wires per level / Kron likelihood, neutral grounding structure, earthing-system tags, OpenDSS default fingerprints, regulator patterns, the convention statement |
| `:preflight` | [`infeasibility_preflight`](@ref) | generation adequacy, voltage-bound coverage, bound-pair conflicts (v/vpn/vpp/vpos, p, q), generators without an explicit reactive-power bound, topological risk |
| `:schema` | [`schema_check`](@ref) | fields present but not in the data model (cataloged, not rejected) |
| `:completeness` | [`completeness_check`](@ref) | required fields per component type, incl. transformer subtypes; optional-field coverage |
| `:domain_rules` | [`domain_rules_check`](@ref) | numerical plausibility: bounds signs, power factors, costs, impedance diagonals, transformer step ratios, zero limits/lengths, angle units, load model coefficient validity |
| `:redundancy` | [`redundancy_check`](@ref) | zero loads/shunts, mergeable loads and series lines (junction-aware), parallel line records, unused/duplicate linecodes |
| `:integrity` | [`integrity_check`](@ref) | referential integrity, dimension consistency, padded matrices, voltage reference per galvanic island, wye-without-neutral, low-impedance lines, generator cost symmetry |
| `:spec` | [`spec_conformance_check`](@ref) | TF-spec rules the JSON Schema cannot express: single source, configuration/arity, transformer map arities, terminal types, matrix storage |
| `:benchmark` | [`benchmark_readiness_check`](@ref) | objective well-posedness, slack-only detection, bound/limit coverage, augmentation suggestions |

When buses carry coordinate fields, the connectivity pass also produces
`results[:connectivity]["spatial"]`, the geospatial analysis
([Spatial diagnostics](spatial_diagnostics.md)).

After the passes, `analyze` builds two further result blocks:

- `results[:assessment]`: the status of each tracked check (assessed, skipped,
  inapplicable, indeterminate or unknown;
  [Assessment coverage](analysis_results.md#Assessment-coverage));
- `results[:consolidation]`: what report consolidation dropped or rolled up
  ([below](#Report-consolidation)).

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

The header repeats the convention statement, so a case's modeling assumptions
are visible before any numbers. For the European four-wire fixture it reads:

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
