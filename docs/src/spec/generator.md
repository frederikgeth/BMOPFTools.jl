# Generators

A **generator** injects a *dispatchable* power at a bus: active and reactive power
lie within bounds rather than being fixed (a fixed injection is modeled as a negative
load). It shares the load's bilinear power form.

The foundational model (data model, symbols, variables, constraints) is in the
[Generator page of the BMOPF specification](https://distribution-system-opt.github.io/math-and-data-model-specifications/stable/spec/generator/).
This page records where BMOPFTools extends it and how BMOPFTools implements it.
Symbols are defined in [Notation](notation.md).

![Generator configurations: WYE, one coil from each phase to the neutral; DELTA, one coil per phase pair; SINGLE_PHASE, one coil from the first terminal to the second. The power box, apparent-power circle and current circle apply per coil.](assets/components/generator.svg)

## BMOPFTools extensions to the specification

### Cost field name

BMOPFTools reads the per-phase linear generation cost (currency/kWh) from the field
`cost`, the specification's `energy_cost_rate`. Phase $k$ contributes
$\textcolor{red}{c_{g,k}}\,P_{g,k}/1000$ per hour, with $P_{g,k}$ in W. The same
`cost` convention applies to the voltage source and to IBRs.

### `SINGLE_PHASE` and `DELTA` configurations

The specification supports only `WYE` generators. BMOPFTools also accepts:

- **`SINGLE_PHASE`** with a two-terminal map: one coil from the first terminal to
  the second, whatever their roles, so `["a","n"]` is phase-to-neutral and
  `["a","b"]` is phase-to-phase. It has one P/Q/cost entry. Any other map
  length is handled like `WYE`.
- **`DELTA`**, with one coil per phase pair (three for a closed delta, one for a
  two-terminal line-to-line unit). The sub-generator voltage
  $\Delta\textcolor{blue}{U_{g,k}}$ is line-to-line; the coil current enters at the
  first terminal of the pair and returns at the second. The power box, apparent-power
  circle, and current circle of the specification apply per coil.

For a two-terminal unit (a single-phase `WYE`/`SINGLE_PHASE` unit, or a one-coil
`DELTA` unit), the phase and return conductors carry the same current, so the
`i_max` entries collapse to one circle at the tighter limit, whichever terminal
that limit is listed against. Any other configuration
is refused with an `ArgumentError`.

### Missing reactive-power bounds

The optional fields `p_min`, `p_max`, `q_min`, `q_max` and `s_max` each add
their constraint only when present: **a missing `q_min` or `q_max` means no
bound on that side, not zero.** A generator that declares only
`p_min`/`p_max` and no `s_max` has no explicit bound on its reactive power.
Its current limit `i_max`, together with voltage limits, can still limit Q
implicitly (a single-phase coil with `i_max = 30 A` and `|U| ≤ 250 V` has
`|Q| ≤ 7.5 kvar`); without them Q is unbounded. An unbounded reactive source
is a valid model, but rarely what a DER is meant to be, and it makes an OPF
optimistic.

- Pre-flight ([`infeasibility_preflight`](@ref)) reports every generator with
  a phase that lacks an explicit Q bound, at any bus, as
  `W.PRE.GENERATOR_Q_BOUND_MISSING`, with the affected phases, whether `i_max`
  is declared, and a suggested `s_max` in the evidence. It does not try to
  prove an implicit bound.
- [`bound_generator_reactive_power`](@ref), also pass 11 of
  [`fix_case`](@ref) (opt-in), sets
  `s_max[k] = hypot(max(|p_min[k]|, |p_max[k]|), max(|q_min[k]|, |q_max[k]|))` over the declared entries of each affected phase. The circle
  contains the finite points used to size it (the declared corners of the P/Q
  box), but it cuts into the open side of a missing Q bound, so it can remove
  dispatches that were feasible and make a case that solved before infeasible
  (a generator held at its `p_max` can no longer supply reactive power). It is
  a study assumption: never overwrites a declared bound, records each change
  in the manifest, and should be reviewed before use.
- [`augment_case`](@ref) (pass 3) instead fills `q_min`/`q_max` from a power
  factor, `|Q| ≤ P_max · tan(arccos 0.9)` by default.

## Absent, zero and degenerate values

| Case | Engine behavior | Finding | Test |
|---|---|---|---|
| `p_min`, `p_max`, `q_min` or `q_max` absent | No bound on that side (not zero) | `W.PRE.GENERATOR_Q_BOUND_MISSING` when a phase has no Q bound and no `s_max` | `generator_reactive_bounds_tests.jl` |
| Equal lower and upper bound | One equality row: a fixed dispatch | – | `opf_tests.jl` |
| Lower bound above upper bound | Infeasible | `E.PRE.PBOUND_CONFLICT`, `E.PRE.QBOUND_CONFLICT` | `finding_coverage_analysis_tests.jl` |
| `s_max` or `i_max` absent | No apparent-power or current circle | – | – |
| `s_max` with any other length than the number of coils | Refused: a missing entry is not read as no limit. A scalar is refused too, also on a one-coil device, and so is a `null` for the whole field. An empty vector is the same as an absent one | `W.INT.DIM_MISMATCH` | `s_max_length_tests.jl` |
| `s_max` entry `null` in a file (`Inf` in memory) | No apparent-power limit on that coil | – | `s_max_unlimited_tests.jl` |
| `s_max` or `i_max` entry zero | That coil's power or current is pinned to zero | `W.DOM.ZERO_LIMIT` | `zero_rating_tests.jl` |
| `s_max` or `i_max` entry zero while that phase's P or Q bounds exclude zero | Infeasible: the pinned output cannot meet the bounds | `E.DOM.ZERO_RATING_BOUNDS` | `zero_rating_tests.jl` |
| `s_max` or `i_max` entry negative | The OPF build refuses the generator | `E.DOM.GEN_SMAX_NONPOSITIVE`, `E.DOM.GEN_IMAX_NONPOSITIVE` | `zero_rating_tests.jl` |
| `i_max` without a neutral entry on a star unit with two or more phases | The neutral conductor is not rated | `W.INT.IMAX_NO_NEUTRAL` | – |
| `cost` absent | No objective term; the schema requires the field | `E.SCHEMA.REQUIRED` | – |
| `cost` zero | Contributes nothing to the objective | `W.BENCH.GEN_ZERO_COST` | `finding_coverage_structure_tests.jl` |
| `cost` negative | The objective rewards injection | `W.DOM.GEN_COST_NEGATIVE` | `opf_tests.jl` |
| Generator at the voltage-source bus | Built as given | `W.PRE.SOURCE_BUS_GENERATOR` without both upper bounds, else `I.PRE.SOURCE_BUS_GENERATOR` | `runtests.jl` |

## Findings

The [Finding-code reference](../findings.md) has the full text. The codes
that check generator data and the generator model are:

| Code | Severity | Condition |
|---|---|---|
| `E.DOM.GEN_SMAX_NONPOSITIVE`, `E.DOM.GEN_IMAX_NONPOSITIVE` | E | Negative `s_max` or `i_max` entry |
| `W.DOM.ZERO_LIMIT` | W | Zero `s_max` or `i_max` entry |
| `E.DOM.ZERO_RATING_BOUNDS` | E | Zero rating on a phase whose bounds exclude zero |
| `E.PRE.PBOUND_CONFLICT`, `E.PRE.QBOUND_CONFLICT` | E | Lower bound above upper bound |
| `W.PRE.GENERATOR_Q_BOUND_MISSING` | W | A phase without a reactive-power bound |
| `W.PRE.SOURCE_BUS_GENERATOR`, `I.PRE.SOURCE_BUS_GENERATOR` | W, I | Generator at the source bus |
| `W.DOM.GEN_COST_NEGATIVE`, `W.DOM.GEN_COST_HIGH` | W | Cost negative, or above 10 per kWh |
| `W.DOM.COST_PHASE_NONUNIFORM` | W | Cost differs between phases |
| `I.DOM.NEGATIVE_GENERATION` | I | `p_max` ≤ 0 |
| `W.INT.IMAX_NO_NEUTRAL` | W | Star unit with no neutral current rating |
| `W.RED.DUAL_THERMAL_LIMIT` | W | Both `i_max` and `s_max` declared |
| `E.SPEC.DELTA_HAS_NEUTRAL`, `E.SPEC.DELTA_DUPLICATE_PHASE` | E | Invalid `DELTA` terminal map |
| `E.SOL.GEN_VIOLATION` | E | Solved dispatch outside its bounds |

## Implementation in BMOPFTools

### [Realization](@id Realisation)

- **Rectangular bilinear power.** The code stamps
  $P = \Delta v^r\,\text{crg} + \Delta v^i\,\text{cig}$,
  $Q = \Delta v^i\,\text{crg} - \Delta v^r\,\text{cig}$ and applies the P/Q box bounds
  directly ([`generator.jl:_add_generator_constraints!`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/ext/BMOPFOpfExt/generator.jl)).
  The coil voltage $\Delta\textcolor{blue}{U_{g,k}}$ is taken against the listed
  neutral for a `WYE` coil, or against earth if the map lists none (see
  [return paths](@ref opf-earth-reference)); constraints, generation cost and
  result extraction use the same reference. Every supplied `p_min`, `p_max`,
  `q_min` or `q_max` vector must have exactly one entry per coil; a shorter
  vector is rejected, because the uncovered coils would otherwise be free,
  unbounded injections. Equal bounds are stamped as one equality row. A
  two-terminal unit's single current is reported under the first terminal name.
- **Apparent-power circle via auxiliaries.** To keep the constraint quadratic, real
  variables `pg`,`qg` are pinned to the bilinear $P,Q$ and bounded by
  $\text{pg}^2+\text{qg}^2\le\textcolor{red}{S^{\max}}^2$ (`generator_power_circle`).
- **Current circle + box.** `crg^2+cig^2 ≤ i_max^2` (`generator_current_thermal`)
  plus `_limit_current_box!`.
  The current circle represents the converter's thermal limit: since
  $\lvert\textcolor{blue}{S_{g,k}}\rvert = \lvert\Delta\textcolor{blue}{U_{g,k}}\rvert\,\lvert\textcolor{blue}{I_{g,k}}\rvert$,
  a current cap makes the deliverable power fall with voltage, while an `s_max`
  alone stays flat.
- **A zero rating.** An `s_max` or `i_max` entry of exactly zero is a point
  circle: the builder writes the components as equalities (`_soc_norm!`), so
  that coil's power or current is pinned to zero. This is a valid "off"
  rating; validation reports it as `W.DOM.ZERO_LIMIT`, in case the zero was
  meant as "no limit". A negative entry leaves no operating point and raises
  `E.DOM.GEN_SMAX_NONPOSITIVE` or `E.DOM.GEN_IMAX_NONPOSITIVE`.
- **Neutral-conductor limit.** With a trailing `i_max` entry (≥2 phases and a
  neutral in the terminal map, so `i_max` has one entry more than the phases), the return
  current $-\sum_k\textcolor{blue}{I_{g,k}}$ is bounded via `_neutral_current_limit!`:
  $\bigl(\sum_k\mathfrak{R}(\textcolor{blue}{I_{g,k}})\bigr)^2+\bigl(\sum_k\mathfrak{I}(\textcolor{blue}{I_{g,k}})\bigr)^2\le(\textcolor{red}{I^{\max}_{g,n}})^2$
  (`generator_neutral_current_thermal`).
  So a three-phase `WYE` `i_max` has four entries; a phases-only vector is
  accepted but leaves the neutral unrated (`W.INT.IMAX_NO_NEUTRAL`), which
  matters because the neutral can carry more current than the phases under
  unbalance. A two-terminal unit follows the one-circle rule above; the
  augmentation pass standardizes its one-entry vector to two.
- **`DELTA` current ratings.** A `DELTA` generator has no neutral, and its
  `i_max` entries cap the coil currents, as for a `THREE_LEG` IBR. Entry $k$ of
  a three-terminal delta caps the coil between `terminal_map[k]` and the next
  terminal; the conductor current, the difference of two coil currents, can
  exceed it. A two-terminal delta is one coil and follows the one-circle rule
  above.
- **KCL**: `+crg` at the phase terminal, `-crg` at the neutral (`_kcl_add!`); for
  `DELTA`, `+crg`/`-crg` at the coil's two terminals.

### Source map

| Constraint | Code location |
|------------|---------------|
| Currents, KCL, P/Q box, s/i limits | `generator.jl:_add_generator_constraints!` |
| Neutral-return current limit | `data_utils.jl:_neutral_current_limit!` |
| Objective (per-phase `cost`) | `objective.jl:_generation_cost_expr` |

## Evidence

Row `generator` of the [evidence matrix](@ref validation-matrix) records the
checks:

- **Closed form.** A forced dispatch, where the bus voltage follows from the
  net load, and a negative cost that drives the unit to its upper limit: bus
  voltage within 0.01 V and dispatch within 1 W (`opf_tests.jl`).
- **OpenDSS.** A two-terminal line-to-line generator against the OpenDSS
  single-phase Generator, in SI and per unit: complex node voltages within
  0.01 V or 2e-4 relative, whichever is larger
  (`opf_review_opendss_tests.jl`).
- **Other tools.** Total dispatch against stored PowerModelsDistribution
  results, within 0.01 kW (`pmd_opf_bounds_tests.jl`,
  `pmd_opf_port_tests.jl`). This is a regression between implementations,
  not a certificate of global optimality.

The current and apparent-power limits are checked in row `limits`, by
driving a unit onto its limit and recomputing the limited quantity from the
solution (`limit_boundary_tests.jl`).

## See also

- [Inverter-based resources](ibr.md): a dispatchable injection with a
  control law and a converter rating.
- [Loads](load.md): the same bilinear power form for a fixed injection.
- [Current vs. apparent-power limits](../opf.md#Current-vs-apparent-power-limits).
