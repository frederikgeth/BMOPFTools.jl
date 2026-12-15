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
| Open switch | Current fixed to zero; no voltage coupling and no limit rows | `E.SOL.OPEN_SWITCH_CURRENT` if a solution carries current | `solution_residual_tests.jl` |
| Closed switches forming a loop | The OPF build refuses the case, since the loop's voltage equalities are dependent | `E.INT.IDEAL_LOOP` | `opf_review_regression_tests.jl` |
| `i_max` absent | No current limit | `W.PROV.I_MAX_ABSENT_SWITCH` (closed switches) | – |
| `i_max` with fewer entries than conductors | The remaining conductors are not limited | `W.PROV.I_MAX_INCOMPLETE_SWITCH` | – |
| `i_max` or `s_max` entry zero | That conductor's current or power is pinned to zero; the voltages stay tied | `W.DOM.ZERO_LIMIT` | – |
| `i_max` or `s_max` entry negative | The OPF build refuses the switch, open or closed | `E.SCHEMA.RANGE` (`i_max` only; the switch schema has no `s_max`) | `opf_final_hardening_tests.jl` (`i_max`) |
| Terminal maps of unequal length | Refused | `E.INT.SWITCH_DIM_MISMATCH` | `connection_map_tests.jl` |

## Findings

The [Finding-code reference](../findings.md) has the full text. The codes
that check switch data are:

| Code | Severity | Condition |
|---|---|---|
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
  ([`branch.jl:_add_switch_constraints!`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/ext/BMOPFOpfExt/branch.jl)).
- **KCL contribution** is added as `-cr_sw` at `bus_from` and `+cr_sw` at `bus_to`
  (same function), realizing $\textcolor{blue}{\mathbf{I}_{w ji}}=-\textcolor{blue}{\mathbf{I}_{w ij}}$
  without a separate variable.
- **Limits.** The thermal quadratic, the Cartesian box (`_limit_current_box!`), and
  the optional `s_max` cone are stamped from the from-side current in the same
  function, and only for closed switches (an open switch's current is already
  fixed to zero).
- **Terminal maps** must have equal, nonzero length; otherwise the switch is
  refused with an `ArgumentError`.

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
