# Voltage sources

A **voltage source** is an ideal voltage reference with a free slack current. It fixes
the host-bus terminal voltages and is the power-flow reference (slack) bus. Symbols are
defined in [Notation](notation.md).

The foundational model is in the [Voltage sources page of the BMOPF specification](https://distribution-system-opt.github.io/math-and-data-model-specifications/stable/spec/source/). This page records where BMOPFTools extends it and how BMOPFTools implements it.

![Voltage source: a fixed line-to-ground voltage reference with a free slack current.](assets/vsource.svg)

## BMOPFTools extensions to the specification

| Field | Type | Unit | Description |
|-------|------|:----:|-------------|
| `cost` | number[] | currency/kWh | Per-phase price of imported active power. BMOPFTools reads this field in place of the specification's `energy_cost_rate`; see [Objective](objective.md). |
| `configuration` | string | – | `"WYE"` (default) or `"SINGLE_PHASE"`; other values are rejected. Both are built the same way: each phase terminal is fixed phase-to-neutral against the map's neutral, or the bus neutral when the map has none. A two-phase `["a","b"]` map is therefore two phase-to-neutral references, not one line-to-line source as for loads and generators. |
| `p_min`, `p_max` | number[] | W | Optional per-phase active-power bounds (grid-connection limits). |
| `q_min`, `q_max` | number[] | var | Optional per-phase reactive-power bounds. |

With the bound fields absent the source is the pure slack of the specification. With
them, it becomes a bounded grid connection; see
[Optional grid-connection bounds](@ref source-grid-connection-bounds).

## Absent, zero and degenerate values

| Case | Engine behavior | Finding | Test |
|---|---|---|---|
| `v_magnitude` and `v_angle` of different lengths, or shorter than the map | Refused, unless every terminal beyond them is already grounded | `W.INT.DIM_MISMATCH` | `device_indexing_tests.jl` |
| `v_magnitude` zero | The terminal is fixed to 0 V | – | – |
| Source impedance | Not a field: the source is ideal. An OpenDSS import keeps the Thévenin impedance as provenance only | `W.PROV.DSS_DEFAULT_SOURCE_Z` for the OpenDSS default | – |
| `cost` absent | No objective term | – | `augmentation_tests.jl` |
| `p_min`, `p_max`, `q_min`, `q_max` absent | A pure slack | – | – |
| Only some bound entries present | Only those entries are stamped | `W.INT.DIM_MISMATCH` unless the length is 0 or the phase count | `device_indexing_opf_tests.jl` |
| More than one source | Every source is stamped; disagreeing references on one terminal are refused | `W.SPEC.N_SOURCES` | `opf_engine_review_tests.jl` |
| Source on a perfectly grounded terminal | Refused as a conflicting reference, unless its magnitude is zero | `E.DOM.SOURCE_ON_GROUNDED` | `opf_engine_review_tests.jl`, `component_data_findings_tests.jl` |

## Findings

The [Finding-code reference](../findings.md) has the full text. The codes
that check source data are:

| Code | Severity | Condition |
|---|---|---|
| `E.DOM.SOURCE_ON_GROUNDED` | E | Nonzero reference on a terminal held at 0 V (perfectly grounded, the source-bus neutral, or a solidly grounded transformer neutral) |
| `W.SPEC.N_SOURCES` | W | Not exactly one source |
| `W.SPEC.BAD_CONFIG` | W | Configuration other than `WYE` or `SINGLE_PHASE` |
| `W.PRE.SOURCE_VOLTAGE_OOB`, `W.DOM.SOURCE_V_NEAR_BOUND` | W | Source magnitude outside, or near the edge of, the bus band |
| `W.DOM.ANGLE_UNITS` | W | An angle above 2π, likely given in degrees |
| `W.PROV.SOURCE_ZERO_SEQUENCE`, `W.PROV.SOURCE_NEGATIVE_SEQUENCE`, `W.PROV.SOURCE_INCOHERENT_ROTATION` | W | Source angles that are not a positive-sequence set |
| `W.PROV.DSS_DEFAULT_SOURCE_Z` | W | OpenDSS default source impedance on import |
| `W.INT.DIM_MISMATCH` | W | Reference or bound array of the wrong length |
| `E.SOL.REFERENCE_VIOLATION` | E | Solved voltage differs from the source reference |

## Implementation in BMOPFTools

### [Realization](@id Realisation)

- **Voltage fixing.** Each phase terminal is fixed to
  `v_mag·cos(v_ang)`, `v_mag·sin(v_ang)`; the source-bus neutral is fixed to 0 V so it
  is not a free null-space variable ([`source.jl:_add_source_constraints!`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/ext/BMOPFOpfExt/source.jl)).
- **Slack current.** `cr_src`/`ci_src` are injected into KCL at the phase terminals,
  with the summed return at the neutral (`_kcl_add!`). Because the terminal voltages
  are fixed constants, the per-phase power is **linear** in the slack current.

### [Optional grid-connection bounds (implementation extension)](@id source-grid-connection-bounds)

When `p_min`/`p_max`/`q_min`/`q_max` are supplied, the per-phase power, which is
**linear** in the slack current because the terminal voltages are fixed, is
box-bounded:

```math
\textcolor{blue}{S_{s,k}} = \Delta\textcolor{blue}{U_{s,k}}\,(\textcolor{blue}{I_{s,k}})^{*} = P_k + \textcolor{brown}{j}\,Q_k,
\qquad
\textcolor{red}{P^{\min}_k}\le P_k\le\textcolor{red}{P^{\max}_k},
\qquad
\textcolor{red}{Q^{\min}_k}\le Q_k\le\textcolor{red}{Q^{\max}_k}.
```

where $\Delta\textcolor{blue}{U_{s,k}}$ is the phase-to-neutral voltage of phase
$k$ at the source bus. Absent bounds leave a pure slack.

### Source map

| Constraint | Code location |
|------------|---------------|
| Voltage fixing, neutral fixing | `source.jl:_add_source_constraints!` |
| Slack current + KCL, optional P/Q bounds | `source.jl:_add_source_constraints!` |

## Evidence

Every test network is fed by a voltage source, so the reference and slack
are exercised throughout. The evidence matrix has no row for the source.
Source and generator share the cost convention, which test set "T4b: uniform
cost convention (source ≡ generator)" of `opf_tests.jl` checks; the
[evidence matrix](@ref validation-matrix) does not record that test set. The
grid-connection bounds have no check of their own.

## Reconciliation notes

!!! warning "Reconciliation note — source extension fields absent from schema"
    The fields `cost`, `configuration`, `p_min`, `p_max`, `q_min`, and `q_max` are
    read and enforced by the code, but the bundled draft schema's `voltage_source`
    object lists only `v_magnitude`, `v_angle`, `bus`, `terminal_map`, and
    `time_series`. Add these fields (with units currency/kWh, W, and var) to make
    priced and bounded sources expressible in conformant data.

## See also

- [Objective](objective.md): how the source `cost` enters the objective.
- [Buses](bus.md): perfect grounding and the bus neutral.
