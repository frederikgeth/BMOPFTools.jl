# BMOPF Network Summary: case_development_example

**Generated:** 2027-01-02 10:17:33  
**Findings:** 0 errors · 1 warnings · 11 info  
**Convention:** LV_230V: 4-wire; 1 grounding point(s); series-only line model

---


**Assessment coverage:** 2 assessed, 0 indeterminate, 1 skipped, 7 not applicable (of 10 tracked checks; not a validation score).
- structural schema: skipped for 1 of 1 document(s) — unsupported schema structural validation skipped (1)

**Regional checks:** no region set, so transformer and conductor data were not compared with regional references.
Set one with `analyze(net; region="AU-QLD")`, or `provenance.region` in a configuration file.

## 1. Component Inventory

| Component | Count | Notes |
|-----------|------:|-------|
| bus | 4 |  |
| line | 3 |  |
| linecode | 1 |  |
| voltage_source | 1 |  |
| load | 2 | 7.8 kW, 1.6 kvar |
| generator | 0 | capacity: 0.0 W |
| shunt | 0 |  |
| switch | 0 |  |
| transformer | 0 |  |
| ibr | 0 | capacity: 0.0 MVA |
| control_profile | 0 |  |

## 2. Voltage Levels

**Voltage levels identified:** 1

Nominal phase-to-reference magnitudes; balanced three-phase line-to-line values are √3 times these values.

| Level | Nominal | Buses | Lines | Loads | Generators |
|-------|---------|------:|------:|------:|-----------:|
| LV_230V | 230.0 V | 4 | 3 | 2 | 0 |

## 3. Connectivity & Topology

| Property | Value |
|----------|-------|
| Connected components | 1 |
| Fully connected | true |
| Topology | Radial |
| Mean degree | 1.5 |
| Max degree | 2 |
| Degree-1 buses | 2 |
| Buses without equipment | 1 (25.0 %): 0 dead ends, 1 pass-through bus, 0 junctions |
| Tree depth (max hops) | 3 |

### Physical branch structure

| Scope | Buses | Components | Branches | Simple cycles | Parallel excess | Total cycle rank |
|---|---:|---:|---:|---:|---:|---:|
| Whole network | 4 | 1 | 3 | 0 | 0 | 0 |
| Tier LV_230V | 4 | 1 | 3 | 0 | 0 | 0 |

Transformer-mediated cycle rank: 0; cross-tier branches: 0; skipped invalid branches: 0.

Galvanic zones: 1; zones with simple cycles: 0; zones incident to multiple isolating transformers: 0.

### Mapped conductor paths

16 declared bus terminals; 12 mapped line/closed-switch conductor edges; 4 terminal-path components; 0 incomplete branch maps. Transformer winding ports bound these paths; winding conversion is unassessed.

Load terminals in paths without a source or transformer port: 2.

- `far` at far:n (path 4)
- `near` at near:n (path 4)

### Switch-state bus graph

inapplicable: No switch records.

### Switch-state mapped conductor paths

inapplicable: No switch records.

## 4. Diversity & Variance

**Overall symmetry score:** LOW

### load

| Parameter | Min | Max | CV | n |
|-----------|-----|-----|----|---|
| p_nom | 900.0 | 1800.0 | 0.315 | 6 |
| q_nom | 180.0 | 360.0 | 0.315 | 6 |

### line

| Parameter | Min | Max | CV | n |
|-----------|-----|-----|----|---|
| length | 60.0 | 80.0 | 0.173 | 3 |

> 🔵 **[I.DIV.LOAD_IMBALANCE]** Load 'near' has an active-power setpoint spread of 900.0 W across its phases, 69.2% of the mean setpoint magnitude.
> 🔵 **[I.DIV.LOAD_IMBALANCE]** Load 'far' has an active-power setpoint spread of 900.0 W across its phases, 69.2% of the mean setpoint magnitude.

## 5. Loading & Operational Summary

| | Value |
|--|-------|
| Total load P | 7.8 kW |
| Total load Q | 1.6 kvar |
| Total gen capacity | 0.0 W |
| Generation/load ratio | 0.0% |


Farthest bus from the nearest supply boundary (declared line lengths; up to 10 zones):
- source: 200.0 m (from the zone anchor: 200.0 m)

## 6. Infeasibility Pre-flight

| Check | Result |
|-------|--------|
| Import dependent | true |
| Constraint conflicts | 0 |
| Buses without voltage bounds | 1 |
| Modeled voltage sources | 1 |
| Source setpoints | assessed, 0 outside the bus bounds, 0 not compared |
| TPIA status | not_run |

> 🔵 **[I.PRE.NO_VOLT_BOUNDS]** 1 bus(es) have no voltage magnitude bounds — voltage will be unconstrained at these buses.

## 7. Provenance & Model Conventions

**Inferred convention:** LV_230V: 4-wire; 1 grounding point(s); series-only line model

| Voltage level | Wires | Buses with a neutral terminal | Buses on a neutral conductor |
|---------------|-------|------------------------------:|-----------------------------:|
| LV_230V | 4-wire | 4 / 4 | 4 / 4 |

| Neutral grounding | Value |
|-------------------|------:|
| Buses with a neutral terminal | 4 |
| Neutral branches | 3 |
| Grounding points | 1 |
| Neutral sections | 1 |
| Floating sections | 0 |

**Linecode impedance classification:**

| Verdict | Count |
|---------|------:|
| exactly_balanced | 1 |

**Line model topology:**

| Topology | Count |
|----------|------:|
| pure series | 1 |

**OpenDSS default fingerprints:** none detected ✓

**Earthing system per galvanic zone:**

| Zone | Buses | Wires | Star point | Downstream earths | Neutral system | Likely system |
|------|------:|-------|------------|------------------:|----------------|---------------|
| 230.0 V | 4 | 4-wire | perfect (0 Ω) | 0 | — | grounded infeed reference; protective-earthing system indeterminate |

> 🔵 **[I.PROV.SEQ_DERIVED]** 1 linecode(s) have a balanced phase block and an explicit extra conductor. Sequence input materialized by a converter, separately supplied neutral parameters, transposition or physical symmetry can explain this. Inspect that conductor's coupling and grounding: cable.
> 🔵 **[I.PROV.LINE_MODEL_UNIFORM]** All 1 line-model definition(s) use a single, consistent model: pure series impedance. Shunt charging is neglected network-wide — expected for LV / short-cable networks, but worth confirming for feeders with long MV/HV overhead or underground-cable sections.
> 🔵 **[I.PROV.SOURCE_AT_LV_BUSBAR]** Voltage source 'grid' pins LV bus 'source', which supplies 2 load(s) through lines and switches: the busbar has no transformer drop, rating or unbalance of its own. If the busbar voltage is not a measured boundary, UpstreamSupplyEdit adds the supply transformer and SourceImpedanceEdit the grid strength.

## 8. Spec Conformance & Benchmark Readiness

| Spec conformance | Value |
|------------------|------:|
| Conformance issues | 0 |
| Voltage sources (spec requires 1) | 1 |

| Structural integrity | Value |
|----------------------|------:|
| Reference issues | 0 |
| Dimension issues | 0 |
| Galvanic islands | 1 |
| Islands without voltage reference | 0 |
| Line impedance spread | 1.33× |

| Benchmark readiness | Value |
|---------------------|------:|
| Objective well-posed | true |
| Only slack generation | true |
| Buses with any \|V\| bound | 75.0% |
| Buses with v\_min/v\_max (phase-to-ground) | 0.0% |
| Buses with vpn / vpp / vpos bounds | 3 / 0 / 0 |
| Lines with thermal limits | 100.0% |
| Generators with no DOF (p\_min≈p\_max) | 0 |
| Generators with zero cost (dispatchable) | 0 |
| Same-cost generator pairs (≤1 hop) | 0 |
| Loads with zero p\_nom | 0 |

**Augmentation needed:**

- only slack generation — dispatch is trivial (loss minimization); add dispatchable DERs with diverse costs and p/q bounds

> 🔵 **[I.SPEC.MATRIX_TRIANGULAR]** 1 linecode(s) store impedance matrices upper-triangular; spec §4.1.1 defines full row-first storage: cable.

> 🔵 **[I.BENCH.AUGMENTATION]** Case needs augmentation to be a non-trivial OPF benchmark: only slack generation — dispatch is trivial (loss minimization); add dispatchable DERs with diverse costs and p/q bounds.

## 9. Data Quality Summary

**Total findings:** 12 (0 errors, 1 warnings, 11 info)

### 🟡 Warnings

- **[W.CONV.TERMINAL_ROLES_INFERRED]** `network`  
  No terminal_conventions block: legacy bus-name inference is used where terminal names can be assessed.


### 🔵 Info

- **[I.DIV.LOAD_IMBALANCE]** `near`  
  Load 'near' has an active-power setpoint spread of 900.0 W across its phases, 69.2% of the mean setpoint magnitude.

- **[I.DIV.LOAD_IMBALANCE]** `far`  
  Load 'far' has an active-power setpoint spread of 900.0 W across its phases, 69.2% of the mean setpoint magnitude.

- **[I.PROV.SEQ_DERIVED]** `linecode`  
  1 linecode(s) have a balanced phase block and an explicit extra conductor. Sequence input materialized by a converter, separately supplied neutral parameters, transposition or physical symmetry can explain this. Inspect that conductor's coupling and grounding: cable.

  <details><summary>How to read this</summary>

  **Likely meaning:**

  - Sequence values can define the phase block of a larger matrix. A converter can materialize extra conductors from sequence input, or neutral parameters can be supplied separately; conductor count alone does not select the construction method.
  - A transposition or phase-symmetry assumption averaged out the geometric coupling.

  **Why it matters:**

  - The inspected three-conductor series block contains no phase-pair geometric asymmetry. Coupling to additional conductors, grounding, shunts and other equipment can still create unbalance.
  - 1 of these matrices retain conductors outside the inspected phase block. A neutral can remain explicit; inspect its coupling and grounding before drawing conclusions about phase-to-neutral unbalance or recovery.

  **Other explanations:**

  - A physically symmetric arrangement (e.g. trefoil or triplex cable) gives nearly this pattern.

  **What to check:**

  - Compare with the source sequence values, conductor geometry or transposition specification.
  - For unbalance or neutral studies, inspect retained conductors and their coupling. Use geometry-based data (`compile_linecode` from `line_geometry`) when the omitted geometric asymmetry matters.

  **Learn more:** [Sequence-derived matrices and Z₁/Z₀ recovery](https://frederikgeth.github.io/BMOPFTools.jl/dev/methodology/) · [The line-impedance fidelity ladder](https://frederikgeth.github.io/BMOPFTools.jl/dev/semantic_modeling/#impedance-ladder)

  *A hint to review, not a verified cause; gather evidence before changing the model. Full record: `explain_finding(f)` or the JSON report.*

  </details>

- **[I.PROV.LINE_MODEL_UNIFORM]** `linecode`  
  All 1 line-model definition(s) use a single, consistent model: pure series impedance. Shunt charging is neglected network-wide — expected for LV / short-cable networks, but worth confirming for feeders with long MV/HV overhead or underground-cable sections.

- **[I.PROV.SOURCE_AT_LV_BUSBAR]** `grid`  
  Voltage source 'grid' pins LV bus 'source', which supplies 2 load(s) through lines and switches: the busbar has no transformer drop, rating or unbalance of its own. If the busbar voltage is not a measured boundary, UpstreamSupplyEdit adds the supply transformer and SourceImpedanceEdit the grid strength.

- **[I.PRE.NO_VOLT_BOUNDS]** `bus`  
  1 bus(es) have no voltage magnitude bounds — voltage will be unconstrained at these buses.

- **[I.SCHEMA.VERSION_UNKNOWN]** `network`  
  Spec version 'unknown' has no bundled JSON Schema; structural validation skipped. Unknown-field catalog still runs.

- **[I.SCHEMA.UNKNOWN_FIELDS]** `network`  
  meta has field(s) not in the BMOPF schema: source.

- **[I.RED.MERGEABLE_LINES]** `line`  
  1 group(s) of series lines (2 lines total) can be merged — intermediate buses have no other connections.

- **[I.SPEC.MATRIX_TRIANGULAR]** `linecode`  
  1 linecode(s) store impedance matrices upper-triangular; spec §4.1.1 defines full row-first storage: cable.

- **[I.BENCH.AUGMENTATION]** `network`  
  Case needs augmentation to be a non-trivial OPF benchmark: only slack generation — dispatch is trivial (loss minimization); add dispatchable DERs with diverse costs and p/q bounds.


