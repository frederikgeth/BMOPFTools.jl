# Switches

A **switch** is an ideal, lossless branch connecting two buses conductor-for-conductor.
When *closed* it short-circuits its terminals; when *open* it carries no current.

The foundational model (data model, symbols, variables, constraints) is in the
[Switch page of the BMOPF specification](https://distribution-system-opt.github.io/math-and-data-model-specifications/stable/spec/switch/).
This page records where BMOPFTools extends it and how BMOPFTools implements it.
Symbols are defined in [Notation](notation.md).

![Switch states: closed, each from terminal is tied to its to terminal, U^fr_k = U^to_k, with a free current within its limits; open, no current flows, I_k = 0, and the voltages are not coupled.](assets/components/switch.svg)

## BMOPFTools extensions to the specification

### Apparent-power limit

The OPF also enforces an optional per-conductor `s_max` (VA) on a closed switch:
the ground-referenced apparent-power cone
$\textcolor{blue}{\mathbf{S}_{w ij}}\circ(\textcolor{blue}{\mathbf{S}_{w ij}})^{*} \le \textcolor{red}{\mathbf{S}^{\max}_{w ij}}\circ\textcolor{red}{\mathbf{S}^{\max}_{w ij}}$
with $\textcolor{blue}{\mathbf{S}_{w ij}}$ the product of the from-end terminal
voltages and the conjugate switch currents, conductor by conductor.
A switch has no shunt, so one cone at the from end suffices. `s_max` is not in the
bundled schema's switch properties, so data that uses it does not validate against
the schema.

## Absent, zero and degenerate values

| Case | Engine behavior | Finding | Test |
|---|---|---|---|
| `open_switch` absent | Read as closed; the schema requires the field | `E.SCHEMA.REQUIRED` | – |
| `open_switch` not `true` or `false`, as a static value or in a period of its time series; 0 and 1 included | Refused | `E.INT.NON_BOOLEAN_VALUE` | `boolean_field_opf_tests.jl` |
| Open switch | Current fixed to zero; no voltage coupling and no limit rows | `E.SOL.OPEN_SWITCH_CURRENT` if a solution carries current | `solution_residual_tests.jl` |
| Closed switches forming a loop | The OPF build refuses the case, since the loop's voltage equalities are dependent | `E.INT.IDEAL_LOOP` | `opf_review_regression_tests.jl` |
| Closed switch in a loop with a regulator's neutral or common-phase bond | The same; [`fix_case`](@ref) removes the redundant pole where that changes nothing else in any switch state, and [`collapse_closed_switches`](@ref) resolves the loop unless a transformer joins the same two buses | `E.INT.IDEAL_LOOP` | `regulator_bond_tests.jl` |
| `i_max` absent | No current limit | `W.PROV.I_MAX_ABSENT_SWITCH` (closed switches) | – |
| `i_max` with fewer entries than conductors | Only the leading conductors are limited; the trailing ones, typically the neutral, are not | `W.PROV.I_MAX_INCOMPLETE_SWITCH` | – |
| `s_max` with any other length than the number of conductors, including empty or a scalar, or a `null` for the whole field | The OPF build refuses the switch, open or closed | `W.INT.DIM_MISMATCH` | `s_max_length_tests.jl` |
| `s_max` entry `null` in a file (`Inf` in memory) | No apparent-power limit on that conductor | – | `s_max_unlimited_tests.jl` |
| `i_max` or `s_max` entry zero | That conductor's current or power is pinned to zero; the voltages stay tied | `W.DOM.ZERO_LIMIT` | – |
| `i_max` or `s_max` entry negative | The OPF build refuses the switch, open or closed | `E.SCHEMA.RANGE` (`i_max` only; the switch schema has no `s_max`) | `opf_final_hardening_tests.jl` (`i_max`) |
| Terminal maps of unequal length | Refused | `E.INT.SWITCH_DIM_MISMATCH` | `connection_map_tests.jl` |

## Findings

The [Finding-code reference](../findings.md) has the full text. The codes
that check switch data are:

| Code | Severity | Condition |
|---|---|---|
| `E.INT.NON_BOOLEAN_VALUE` | E | `open_switch` is not `true` or `false` |
| `E.INT.SWITCH_DIM_MISMATCH` | E | Terminal maps of unequal length |
| `E.INT.IDEAL_LOOP` | E | Closed switches (or zero-impedance lines) in a loop |
| `W.DOM.ZERO_LIMIT` | W | Zero `i_max` or `s_max` entry |
| `W.PROV.I_MAX_ABSENT_SWITCH`, `W.PROV.I_MAX_INCOMPLETE_SWITCH` | W | Closed switch without a full current rating |
| `W.RED.DUAL_THERMAL_LIMIT` | W | Both `i_max` and `s_max` declared |
| `E.SOL.OPEN_SWITCH_CURRENT` | E | Solved current through an open switch |

## Implementation in BMOPFTools

### [Realization](@id Realisation)

- **Rectangular variables.** The switch current is `cr_sw`/`ci_sw`
  ([`variables.jl:_add_switch_variables!`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/ext/BMOPFOpfExt/variables.jl)). For an **open** switch these are
  fixed to zero at declaration (`fix`), so no voltage coupling is stamped.
- **Closed-switch coupling** is stamped as the two real parts
  `vr[from]==vr[to]`, `vi[from]==vi[to]` per conductor
  ([`branch.jl:_add_switch_constraints!`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/ext/BMOPFOpfExt/branch.jl)),
  that is $\textcolor{blue}{U_{i,p}}=\textcolor{blue}{U_{j,q}}$ for each mapped pair.
  The current is left free and is set by KCL. The two terminals are held at
  equal voltage but are not merged into one bus; [`collapse_closed_switches`](@ref)
  does that merge as a separate network simplification, outside the OPF. A
  switch has no Π shunt.
- **KCL contribution** is added as `-cr_sw` at `bus_from` and `+cr_sw` at `bus_to`
  (same function), realizing $\textcolor{blue}{\mathbf{I}_{w ji}}=-\textcolor{blue}{\mathbf{I}_{w ij}}$
  without a separate variable.
- **Limits.** The thermal quadratic, the Cartesian box (`_limit_current_box!`), and
  the optional `s_max` cone are stamped from the from-side current in the same
  function, and only for closed switches (an open switch's current is already
  fixed to zero).
- **Terminal maps** must have equal, nonzero length; otherwise the switch is
  refused with an `ArgumentError`.

!!! warning "KCL must be able to determine the current"
    Because no impedance sets a switch current, the closed switch poles (and
    any other ideal conductors) must form a tree. Two closed switches in
    parallel can pass any circulating current, and so can one pole between two
    terminals that can each supply any current: two perfect grounds, or a
    source terminal and a ground. The common case is a four-wire switch
    between two buses whose neutrals are both perfectly grounded. Its neutral
    pole joins two points at earth potential, with the earth as a second ideal
    path between them, and nothing decides how the return current divides.
    The engine rejects such a case (`E.INT.IDEAL_LOOP`) rather than report an
    arbitrary current. The neutral pole is redundant there, so map only the
    phase poles (a three-pole switch), or let [`fix_case`](@ref) remove it; the
    rest of the solution is unchanged. A pole that only repeats the
    [bond of a regulator](transformers/single_phase_autotransformer.md#Implementation-in-BMOPFTools)
    is redundant in the same way if that holds in every switch state; the earth
    currents are then a [convention](@ref ideal-neutral-paths). The same rule applies to line conductors
    whose impedance is exactly zero, and to ideal transformers (zero
    leakage): one is fine, but two in parallel, or one bridged by a closed
    switch, can share the load in any proportion and are rejected. Give
    paralleled transformers their leakage impedance. An ideal
    grounded-wye/delta transformer directly on a voltage source is rejected for
    the same reason (its zero-sequence current is undetermined); a feeder
    impedance or the transformer's leakage resolves it.

!!! note "A switch is its own object"
    A closed switch could be eliminated by merging its two buses. Keeping it
    as its own object preserves the semantics of a controllable tie, which the
    connectivity, provenance, and thermal-protection passes reason about
    directly. Switch state is fixed input data (`open_switch`); it is not a
    decision variable of the OPF.

### Source map

| Constraint | Code location |
|------------|---------------|
| Switch current variables (open → fixed 0) | `variables.jl:_add_switch_variables!` |
| Closed coupling, KCL, current and power limits | `branch.jl:_add_switch_constraints!` |

## Evidence

The evidence matrix has no row of its own for the switch. Its limits are
checked in row `limits` of the [evidence matrix](@ref validation-matrix):
`limit_boundary_tests.jl` places an `s_max` inside, on and outside the
operating point and recomputes the apparent power from the solution, and
`pmd_opf_bounds_tests.jl` drives a switch onto its `i_max` against a stored
PowerModelsDistribution result. That the closed switch ties the voltages and
the open one carries no current is checked in `solution_residual_tests.jl`.

## See also

- [Lines](line.md): the branch with an impedance.
