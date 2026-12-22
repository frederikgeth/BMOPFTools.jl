# Shunts

A **shunt** is a fixed admittance connected between a set of bus terminals (and,
implicitly, ground). It models capacitor banks, grounding impedances, and similar
passive elements.

The foundational model (data model, symbols, variables, constraints) is in the
[Shunt page of the BMOPF specification](https://distribution-system-opt.github.io/math-and-data-model-specifications/stable/spec/shunt/).
This page records where BMOPFTools extends it and how BMOPFTools implements it.
Symbols are defined in [Notation](notation.md). BMOPFTools implements the
specification's shunt model without extensions.

![A shunt connecting terminals a, b, c and n to earth through an admittance matrix Y_s = G_s + jB_s, with one row and column per terminal; its terminal currents are I_s = Y_s U, with U the terminal voltages to earth.](assets/components/shunt.svg)

## Absent, zero and degenerate values

| Case | Engine behavior | Finding | Test |
|---|---|---|---|
| No `G_` keys and no `B_` keys | The shunt is skipped; `G_1_1` and `B_1_1` are required | `E.COMP.MISSING_REQUIRED`, `I.RED.ZERO_SHUNTS` | – |
| One entry `G_i_j` absent | Read from `G_j_i` (matrices may be stored upper-triangular), else zero | – | `ybus_tests.jl` |
| Every entry zero | No current: the shunt is inert | `I.RED.ZERO_SHUNTS` | `finding_coverage_structure_tests.jl` |
| Shunt on a perfectly grounded terminal | That terminal is held at 0 V, so its entries contribute nothing | `W.DOM.SHUNT_ON_GROUNDED` | `runtests.jl` |
| Matrix larger or smaller than the terminal map | Entries outside the map are ignored; missing entries are zero | `W.SPEC.SHUNT_ENTRY_OUTSIDE_MAP` for a nonzero entry outside the map or under a non-canonical key | `ybus_tests.jl`, `component_data_findings_tests.jl` |
| `G` or `B` not symmetric | Used as given | `E.PROV.NONRECIPROCAL` | `runtests.jl` |
| `G` not positive semidefinite | Used as given (the shunt can generate power) | `W.PROV.NEGATIVE_G` | `opf_tests.jl` |

The [nodal admittance builders](nodal-admittance.md) read the same data the
same way.

## Findings

The [Finding-code reference](../findings.md) has the full text. The codes
that check shunt data are:

| Code | Severity | Condition |
|---|---|---|
| `W.DOM.SHUNT_ON_GROUNDED` | W | Shunt on a terminal held at 0 V |
| `E.PROV.NONRECIPROCAL` | E | `G` or `B` not symmetric |
| `W.PROV.NEGATIVE_G` | W | `G` not positive semidefinite, or a negative diagonal |
| `W.SPEC.SHUNT_ENTRY_OUTSIDE_MAP` | W | Nonzero matrix entry the model never reads (beyond the map, index 0, non-canonical key) |
| `I.RED.ZERO_SHUNTS` | I | Every entry zero |
| `I.PROV.SHUNT_LIKELY_CAPACITOR`, `I.PROV.SHUNT_LIKELY_REACTOR` | I | A pure positive or negative susceptance, which a [capacitor](capacitor.md) could describe from its nameplate |

## Implementation in BMOPFTools

### [Realization](@id Realisation)

- **No variables: in-place substitution.** Exactly as for the line
  $\Pi$-shunt, the code builds the affine expression
  $\textcolor{brown}{\mathbf{Y}_{h}}\textcolor{blue}{\mathbf{U}_i}$ as JuMP `AffExpr`
  terms ([`shunt.jl:_shunt_current!`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/ext/BMOPFOpfExt/shunt.jl)) and subtracts them directly from
  the KCL accumulator ([`shunt.jl:_add_shunt_constraints!`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/ext/BMOPFOpfExt/shunt.jl)); no
  shunt-current variable or defining equality is created.
- **Grounded terminals** have their voltage variables fixed to zero
  (`variables.jl:_add_voltage_variables!`), so admittance entries that multiply them
  contribute nothing and grounding admittances collapse naturally. A terminal with
  no declared voltage variable is skipped.
- **Transformer core shunts.** A shunt recorded as an explicit transformer core
  shunt is booked to its transformer in the per-device loss ledger; its KCL
  contribution is unchanged.
- Per row $k$, summing over the mapped terminals $q$:
  $\mathfrak{R}(\textcolor{blue}{I_{h,k}}) = \sum_q(\textcolor{red}{G_{kq}}\,\mathfrak{R}(\textcolor{blue}{U_{i,q}}) - \textcolor{red}{B_{kq}}\,\mathfrak{I}(\textcolor{blue}{U_{i,q}}))$,
  $\mathfrak{I}(\textcolor{blue}{I_{h,k}}) = \sum_q(\textcolor{red}{G_{kq}}\,\mathfrak{I}(\textcolor{blue}{U_{i,q}}) + \textcolor{red}{B_{kq}}\,\mathfrak{R}(\textcolor{blue}{U_{i,q}}))$,
  with $\textcolor{brown}{\mathbf{Y}_{h}}=\textcolor{red}{\mathbf{G}}+\textcolor{brown}{j}\textcolor{red}{\mathbf{B}}$ in S.
  The current leaves the bus to ground, so it enters KCL with a minus sign.

### Source map

| Constraint | Code location |
|------------|---------------|
| Shunt current expression | `shunt.jl:_shunt_current!` |
| KCL contribution | `shunt.jl:_add_shunt_constraints!` |

## Evidence

The evidence matrix has no row of its own for the shunt. The shunt current
is checked in closed form by test set "T7: standalone shunt — exact to-end
voltage" in `opf_tests.jl`, and its admittance against the OpenDSS system
matrix on the passive decks of `ybus_tests.jl`. The rows `line` and
`capacitor` of the [evidence matrix](@ref validation-matrix) exercise the
same code path through the line Π shunt and the capacitor.

## See also

- [Capacitors](capacitor.md): a shunt built from nameplate data.
- [Grounding](grounding.md): a shunt as a grounding impedance.
