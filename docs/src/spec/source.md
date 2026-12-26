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

### [Set-point and nominal voltage](@id source-nominal-voltage)

`v_magnitude` is the set-point: the voltage the source holds. The nominal voltage
is a property of the system, and a substation busbar is commonly held a few
percent above it. Voltage levels, per-unit bases and augmented voltage bounds
refer to the nominal.

To state the nominal, set `v_declared` (V, per conductor) on the source's bus.
`from_dss` does so from `basekv`. Without it, BMOPFTools takes the first of the
following that the case supplies:

| Order | `basis` | Nominal |
|---|---|---|
| 1 | `v_declared` | The declared value |
| 2 | `transformer_winding` | The rating, per conductor, of the isolating transformer windings that lines, closed switches or regulators join to the source |
| 3 | `load_v_nom` | The `v_nom`, per conductor, of the loads joined to the source in the same way |
| 4 | `standard_level` | The set-point, if it is at a common nominal voltage (within 0.1 %), or else the one such voltage within 6 % of it if no other is within 10 %. `meta.frequency` selects the 50 Hz or the 60 Hz list |
| 5 | `setpoint` | The set-point, with `W.VOLT.SOURCE_NOMINAL_UNDECIDED` |

Ratings more than 10 % from the set-point are ignored, and where ratings differ,
the most common one counts. The set-point of a source with unequal phases is
the median of its nonzero magnitudes.

In cases 2 and 3 the set-point only decides which ratings are near enough to count.
A winding can be rated above the nominal of its network (433 V on a 400 V
network), and it is then taken at its rating. In case 4 the set-point decides
more: 240 V is taken as a 240 V system, although it is also 230 V at 1.043 pu.
A two-phase source at 230 V and 250 V has the median 240 V and is taken as a
240 V system too. The common voltages are the rounded ones where a system has
one, so a 690 V system off its nominal gets 400 V, not 398.4 V. A set-point at √3
times a common voltage (11000 V) is probably a line-to-line value and stays
undecided. Declare `v_declared` where any of this matters.

[`to_dss`](@ref) writes the nominal found this way as `basekv`. After a re-import
it is therefore a declared value, and no Finding reports that it was inferred or
undecided.

## Absent, zero and degenerate values

| Case | Engine behavior | Finding | Test |
|---|---|---|---|
| `v_magnitude` and `v_angle` of different lengths, or shorter than the map | Refused, unless every terminal beyond them is already grounded | `W.INT.DIM_MISMATCH` | `device_indexing_tests.jl` |
| `v_magnitude` zero | The terminal is fixed to 0 V | – | – |
| `v_declared` absent on the source's bus | The nominal is inferred ([Set-point and nominal voltage](@ref source-nominal-voltage)) | `I.VOLT.SOURCE_NOMINAL_INFERRED`, `W.VOLT.SOURCE_NOMINAL_UNDECIDED` | `source_nominal_tests.jl` |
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
| `I.VOLT.SOURCE_NOMINAL_INFERRED` | I | Inferred nominal more than 1 % from the set-point |
| `W.VOLT.SOURCE_NOMINAL_UNDECIDED` | W | Nothing states the nominal; the set-point was used |
| `W.VOLT.SOURCE_NOMINAL_CONFLICT` | W | Declared nominal more than 10 % from the set-point, or joined sources with different nominals |
| `W.PRE.SOURCE_SETPOINT_UNASSESSED` | W | Source magnitude or bus band that could not be compared |
| `W.DOM.ANGLE_UNITS` | W | An angle above 2π, likely given in degrees |
| `W.PROV.SOURCE_ZERO_SEQUENCE`, `W.PROV.SOURCE_NEGATIVE_SEQUENCE`, `W.PROV.SOURCE_INCOHERENT_ROTATION` | W | Source angles that are not a positive-sequence set |
| `W.PROV.DSS_DEFAULT_SOURCE_Z` | W | OpenDSS default source impedance on import |
| `W.INT.DIM_MISMATCH` | W | Reference or bound array of the wrong length |
| `E.SOL.REFERENCE_VIOLATION` | E | Solved voltage differs from the source reference |

## Implementation in BMOPFTools

### [Realization](@id Realisation)

- **Voltage fixing.** Each phase terminal is fixed to
  `v_mag·cos(v_ang)`, `v_mag·sin(v_ang)`
  ([`source.jl:_add_source_constraints!`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/ext/BMOPFOpfExt/source.jl));
  the source-bus neutral is grounded as described below.
- **Slack current.** `cr_src`/`ci_src` are injected into KCL at the phase terminals,
  with the summed return at the neutral (`_kcl_add!`). Because the terminal voltages
  are fixed constants, the per-phase power is **linear** in the slack current.
  The source therefore closes power balance at its bus without an auxiliary
  generator. This
  mirrors the OpenDSS `Vsource`, which is both a voltage reference and an
  implicit unbounded injection.
- **Cost.** `cost` holds one linear price per phase on the imported active power
  $P_k$; it is added to the objective, and it is exact because the source voltage
  is fixed. One object thus plays three roles: a power-flow slack, a bounded
  grid connection, and a priced import or export. The augmentation pass sets `cost` by default (see
  [Augmentation](../augmentation.md)).
- **The source-bus neutral is solidly grounded.** The neutral is the bus's
  `neutral_terminal` field, then the case's declared `terminal_conventions`, and
  only for a case that declares no roles the name (`n`, `N`); a conductor declared
  as a phase is never grounded because of its name. The neutral of every bus that
  hosts a voltage source is fixed to 0 V, so it is not a free null-space
  variable, and added to the grounded set
  $\mathcal{M}^{\emptyset}$, whether or not the source's own `terminal_map` lists
  it. Source magnitudes `v_magnitude` are therefore phase-to-earth and
  phase-to-neutral at once. The neutral receives the summed slack return
  $-\sum_k\textcolor{blue}{I_{s,k}}$ and, being grounded, a free earth current,
  so an earth-return circuit closes at the source.

!!! note "Modeling a source that is not solidly grounded"
    The grounding rule means an impedance-grounded or ungrounded supply cannot
    be written on the source bus itself. Keep the grounding off that bus
    instead:

    1. give the source bus phase terminals only (no neutral), so there is no
       source-bus neutral for the engine to earth;
    2. join it to the first network bus with a three-wire link (a line with
       exact zero impedance is admissible);
    3. connect that bus's neutral to earth through a `shunt` holding the
       grounding admittance, or leave it unconnected for an ungrounded supply.

    The source then fixes the phase-to-earth voltages, and all neutral current
    returns through the grounding impedance. A 230 V source with a 0.5 Ω
    grounding resistor feeding a 3 kW phase-to-neutral load over 0.1 Ω
    conductors reproduces the series-circuit answer
    $I\,(230 - 0.7\,I) = 3000$, i.e. 13.61 A and 6.8 V neutral-to-earth at the
    grounding point. A transformer whose wye neutral is grounded through
    `r/x_neutral_*` serves the same purpose.

    The passive admittance export ([`ybus_passive`](@ref)) does not apply this
    rule: it grounds only the terminals declared in
    `perfectly_grounded_terminals`, because a voltage source is a boundary
    injection there rather than part of the passive network. Declare the source
    neutral in `perfectly_grounded_terminals` when the two views must agree.

!!! note "Independent generators at the source bus"
    The voltage source is already the slack, so an unbounded generator at the
    source bus creates a second free current injection at a fixed-voltage bus,
    and the split of dispatch between the two is degenerate. The pre-flight
    check flags this (`W.PRE.SOURCE_BUS_GENERATOR` for an unbounded generator,
    `I.PRE.SOURCE_BUS_GENERATOR` for a bounded one); model such limits and
    costs on the voltage source instead.

### [Optional grid-connection bounds (implementation extension)](@id source-grid-connection-bounds)

When `p_min`/`p_max`/`q_min`/`q_max` are supplied, the per-phase power is
box-bounded:

```math
\textcolor{blue}{S_{s,k}} = \Delta\textcolor{blue}{U_{s,k}}\,(\textcolor{blue}{I_{s,k}})^{*} = P_k + \textcolor{brown}{j}\,Q_k,
\qquad
\textcolor{red}{P^{\min}_k}\le P_k\le\textcolor{red}{P^{\max}_k},
\qquad
\textcolor{red}{Q^{\min}_k}\le Q_k\le\textcolor{red}{Q^{\max}_k}.
```

where $\Delta\textcolor{blue}{U_{s,k}}$ is the phase-to-neutral voltage of phase
$k$ at the source bus.

The OPF and the feasibility OPF impose these bounds. [`solve_pf`](@ref) does
not: the source is the swing there, and its P and Q are results. With two
sources on the same terminals only their total power is determined, and the split
that `solve_pf` returns is arbitrary (`W.SPEC.N_SOURCES` reports the second
source).
[`solution_check`](@ref) does not assess them, so compare `ps` and `qs` in the
result with the bounds.

### Source map

| Constraint | Code location |
|------------|---------------|
| Voltage fixing, neutral fixing | `source.jl:_add_source_constraints!` |
| Slack current + KCL, optional P/Q bounds | `source.jl:_add_source_constraints!` |

## Evidence

Every test network is fed by a voltage source, so the reference and slack
are exercised throughout. The evidence matrix has no component row for the source.
Source and generator share the cost convention, which test set "T4b: uniform
cost convention (source ≡ generator)" of `opf_tests.jl` checks; the
[evidence matrix](@ref validation-matrix) does not record that test set. The
grid-connection bounds are in its limit inventory: `pf_operational_bounds_tests.jl`
checks that the OPF rejects a case that cannot meet them, and that a power flow
gives the same state with and without them.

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
