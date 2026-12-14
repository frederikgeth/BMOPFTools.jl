# Generators

A **generator** injects a *dispatchable* power at a bus: active and reactive power
lie within bounds rather than being fixed (a fixed injection is modeled as a negative
load). It shares the load's bilinear power form.

The foundational model (data model, symbols, variables, constraints) is in the
[Generator page of the BMOPF specification](https://distribution-system-opt.github.io/math-and-data-model-specifications/stable/spec/generator/).
This page records where BMOPFTools extends it and how BMOPFTools implements it.
Symbols are defined in [Notation](notation.md).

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
  `["a","b"]` is phase-to-phase. It has one P/Q/cost entry, and the tighter of the
  two terminal current ratings applies. Any other map length is handled like
  `WYE`.
- **`DELTA`**, with one coil per phase pair (three for a closed delta, one for a
  two-terminal line-to-line unit). The sub-generator voltage
  $\Delta\textcolor{blue}{U_{g,k}}$ is line-to-line; the coil current enters at the
  first terminal of the pair and returns at the second. The power box, apparent-power
  circle, and current circle of the specification apply per coil.

For a two-terminal unit (a single-phase `WYE`/`SINGLE_PHASE` unit, or a one-coil
`DELTA` unit), the phase and return conductors carry the same current, so the
`i_max` entries collapse to one circle at the tighter limit. Any other configuration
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

## Implementation in BMOPFTools

### [Realization](@id Realisation)

- **Rectangular bilinear power.** The code stamps
  $P = \Delta v^r\,\text{crg} + \Delta v^i\,\text{cig}$,
  $Q = \Delta v^i\,\text{crg} - \Delta v^r\,\text{cig}$ and applies the P/Q box bounds
  directly ([`generator.jl:_add_generator_constraints!`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/ext/BMOPFOpfExt/generator.jl)).
- **Apparent-power circle via auxiliaries.** To keep the constraint quadratic, real
  variables `pg`,`qg` are pinned to the bilinear $P,Q$ and bounded by
  $\text{pg}^2+\text{qg}^2\le\textcolor{red}{S^{\max}}^2$.
- **Current circle + box.** `crg^2+cig^2 ≤ i_max^2` plus `_limit_current_box!`.
- **A zero rating.** An `s_max` or `i_max` entry of exactly zero is a point
  circle: the builder writes the components as equalities (`_soc_norm!`), so
  that coil's power or current is pinned to zero. This is a valid "off"
  rating; validation reports it as `W.DOM.ZERO_LIMIT`, in case the zero was
  meant as "no limit". A negative entry leaves no operating point and raises
  `E.DOM.GEN_SMAX_NONPOSITIVE` or `E.DOM.GEN_IMAX_NONPOSITIVE`.
- **Neutral-conductor limit.** With a trailing `i_max` entry (≥2 phases and a
  neutral in the terminal map, so `i_max` has one entry more than the phases), the return
  current $-\sum_k\textcolor{blue}{I_{g,k}}$ is bounded via `_neutral_current_limit!`.
  For a single-phase device (phase and return are the same current) the entries
  collapse to one circle at the tighter limit.
- **KCL**: `+crg` at the phase terminal, `-crg` at the neutral (`_kcl_add!`); for
  `DELTA`, `+crg`/`-crg` at the coil's two terminals.

### Source map

| Constraint | Code location |
|------------|---------------|
| Currents, KCL, P/Q box, s/i limits | `generator.jl:_add_generator_constraints!` |
| Neutral-return current limit | `data_utils.jl:_neutral_current_limit!` |
| Objective (per-phase `cost`) | `objective.jl:_generation_cost_expr` |
