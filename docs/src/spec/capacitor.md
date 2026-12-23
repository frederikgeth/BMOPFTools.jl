# Capacitors

A **capacitor** is a fixed, nameplate-rated shunt capacitor bank. Electrically it is a
constant susceptance derived from its rating, delivering voltage-dependent reactive
power.

The foundational model (data model, symbols, variables, constraints) is in the
[Capacitor page of the BMOPF specification](https://distribution-system-opt.github.io/math-and-data-model-specifications/stable/spec/capacitor/).
This page records where BMOPFTools extends it and how BMOPFTools implements it.
Symbols are defined in [Notation](notation.md).

![Capacitor configurations: WYE, one element from each phase to the neutral; DELTA, one element per phase pair, element k spanning terminals k and k+1; SINGLE_PHASE, one element from the first terminal to the second. Element k has susceptance b_k = Q_k^rated / (V^nom)^2.](assets/components/capacitor.svg)

## BMOPFTools extensions to the specification

### Per-element ratings

The specification rates a balanced bank with one scalar `q_rated` for the whole bank
and a line-to-line `v_nom` (for `WYE` and `DELTA`). BMOPFTools instead rates each
element separately, which also admits unbalanced banks:

| Field | Type | Unit | Description |
|-------|------|:----:|-------------|
| `q_rated` | number[] | var | Rated reactive power per element: one per phase (`WYE`), one per phase pair (`DELTA`), one entry (`SINGLE_PHASE`) |
| `v_nom` | number | V | Rated element voltage: phase-to-neutral for `WYE`/`SINGLE_PHASE`, line-to-line for `DELTA` |

Element $k$ has susceptance
$\textcolor{red}{b_{\kappa,k}}=\textcolor{red}{Q^{\text{rated}}_{\kappa,k}}/(\textcolor{red}{V^{\text{nom}}_\kappa})^2$,
so the configuration constant $\beta_\kappa$ of the specification's
[Susceptance from nameplate data](https://distribution-system-opt.github.io/math-and-data-model-specifications/stable/spec/capacitor/#Susceptance-from-nameplate-data)
is not needed. Each element is then placed with the specification's
reciprocal two-node stamp (see its
[Terminal-space assembly](https://distribution-system-opt.github.io/math-and-data-model-specifications/stable/spec/capacitor/#Terminal-space-assembly)),
using its own $b_{\kappa,k}$; `DELTA` element $k$ spans terminals $(k, k+1)$
cyclically. A balanced specification bank maps to equal entries
$Q^{\text{rated}}_{\kappa,k}=Q^{\text{rated}}_\kappa/3$, with
$V^{\text{nom}}_{\text{LL}}/\sqrt3$ as `v_nom` for `WYE`; both give the same
susceptance matrix.

A `WYE` bank is stamped phase-to-neutral. The neutral is found from the case's
terminal roles (a declared `terminal_conventions` neutral label, or the name `n`
when the roles are inferred). A map without one is a solidly grounded star: each
element lies between its terminal and earth, as for `WYE` loads and generators
([grounding rule 3](../opf.md)), and validation reports
`W.SPEC.CAP_WYE_NO_NEUTRAL`. For a floating star, give the bus an ungrounded
neutral terminal and include it in the map. A
two-terminal `DELTA` bank is one capacitor across the pair, as for `DELTA` loads
and generators. An unrecognized `configuration` is refused rather than read as
`WYE`. A missing or non-positive `v_nom` is refused, and a
negative `q_rated` entry is reported as `E.SPEC.CAP_NEGATIVE_Q` (model a reactor as
a [shunt](shunt.md) instead).

## Absent, zero and degenerate values

| Case | Engine behavior | Finding | Test |
|---|---|---|---|
| `configuration` absent | Read as `WYE` by the OPF; the schema and validation require the field | `E.COMP.MISSING_REQUIRED`, `E.SCHEMA.REQUIRED` | – |
| `configuration` not `WYE`, `DELTA` or `SINGLE_PHASE` | Refused | `W.SPEC.BAD_CONFIG` | `capacitor_tests.jl` |
| `v_nom` absent | Refused | `E.COMP.MISSING_REQUIRED` | `capacitor_tests.jl` |
| `v_nom` zero or negative | Refused | `E.SPEC.CAP_VRATED` | `capacitor_tests.jl` |
| `q_rated` zero on every element the configuration uses | No current: the bank is inert | `I.RED.ZERO_CAPACITORS` | `component_data_findings_tests.jl` |
| `q_rated` entry negative | Stamped as given, as an inductive element | `E.SPEC.CAP_NEGATIVE_Q` | `capacitor_tests.jl` |
| `q_rated` shorter or longer than the elements, `WYE` with a neutral or `DELTA` | Missing entries are zero; extra entries are ignored | `W.SPEC.CAP_QRATED_LENGTH` | `capacitor_tests.jl` |
| `WYE` map without a resolvable neutral | Star point at earth: one element from each terminal to earth | `W.SPEC.CAP_WYE_NO_NEUTRAL` | `capacitor_tests.jl`, `powerflow_comparison_tests.jl` |
| The same, with a `q_rated` length other than the number of terminals | Refused: one terminal was probably meant as the star point | `W.SPEC.CAP_QRATED_LENGTH` | `capacitor_tests.jl` |
| `DELTA` map with other than three terminals | Two terminals: one element across the pair | `W.SPEC.CONFIG_ARITY` | `capacitor_tests.jl` |

A capacitor has no current or power rating; `i_max` and `s_max` are not
capacitor fields.

## Findings

The [Finding-code reference](../findings.md) has the full text. The codes
that check capacitor data are:

| Code | Severity | Condition |
|---|---|---|
| `E.SPEC.CAP_VRATED` | E | `v_nom` zero or negative |
| `E.SPEC.CAP_NEGATIVE_Q` | E | Negative `q_rated` entry |
| `W.SPEC.CAP_QRATED_LENGTH` | W | `q_rated` length does not match the configuration |
| `W.SPEC.CAP_WYE_NO_NEUTRAL` | W | `WYE` bank without a resolvable neutral |
| `W.SPEC.BAD_CONFIG`, `W.SPEC.CONFIG_ARITY` | W | Unknown configuration, or a terminal count that does not match it |
| `I.RED.ZERO_CAPACITORS` | I | Zero susceptance on every stamped element |

## Implementation in BMOPFTools

### [Realization](@id Realisation)

A capacitor is treated as a **connection-aware shunt**. The nameplate and connection
are assembled into a terminal-space susceptance matrix ($\textcolor{red}{\mathbf{B}}$,
via `_cap_bmatrix`), and the current is injected with the **same** in-place machinery
as a standalone [shunt](shunt.md) (`_shunt_current!` with $G=$ `nothing`), subtracting
the affine expression $\textcolor{red}{\mathbf{B}}\textcolor{blue}{\mathbf{U}}$ from
the KCL accumulator. No decision variable or defining equality is created
([`capacitor.jl:_add_capacitor_constraints!`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/ext/BMOPFOpfExt/capacitor.jl)).
Each element delivers
$Q_{\kappa,k}=\textcolor{red}{b_{\kappa,k}}\lvert\textcolor{blue}{V_{\kappa,k}}\rvert^2$,
with $\textcolor{blue}{V_{\kappa,k}}$ its element voltage.

`v_nom` is required because it is the voltage the rating refers to; no default
could mean the same capacitor in SI and in per unit. The susceptance is fixed
input data: a continuously controlled capacitor, with the susceptance as a
bounded decision variable, is not supported.

### Source map

| Constraint | Code location |
|------------|---------------|
| Susceptance matrix from nameplate | `_cap_bmatrix` (`src/io/capacitor.jl`) |
| Current expression + KCL | `capacitor.jl:_add_capacitor_constraints!` (via `shunt.jl:_shunt_current!`) |

## Evidence

Row `capacitor` of the [evidence matrix](@ref validation-matrix) records the
check: `WYE` and `DELTA` banks against the OpenDSS Capacitor element, in SI
and per unit, with complex node voltages within 0.01 V or 2e-4 relative,
whichever is larger (`powerflow_comparison_tests.jl`). The same comparison
covers a bank on a three-wire bus with its star point at earth and floating. The susceptance
matrix from nameplate data is checked against hand-written stamps in
`capacitor_tests.jl`.

## See also

- [Shunts](shunt.md): the general fixed admittance a capacitor is built on.
