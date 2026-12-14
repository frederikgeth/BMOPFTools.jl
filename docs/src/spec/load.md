# Loads

A **load** draws a specified power at a bus. Its power may be constant, or vary with
voltage (ZIP / exponential), and it is connected single-phase, wye, or delta.
For *choosing* between the load models, and identifying one from measurements, see
the [load-model tutorial](../tutorial_load_models.md).

The foundational model (data model, symbols, variables, constraints) is in the
[Load page of the BMOPF specification](https://distribution-system-opt.github.io/math-and-data-model-specifications/stable/spec/load/).
This page records where BMOPFTools extends it and how BMOPFTools implements it.
Symbols are defined in [Notation](notation.md).

![Single-phase (left), wye (center), and delta (right) load connections and their current variables.](assets/load_types.svg)

## BMOPFTools extensions to the specification

### Load-model names

BMOPFTools spells the `model` values in lowercase: `constant_power` (default),
`constant_current`, `constant_impedance`, `zip`, `exponential`. The specification's
uppercase spellings (`CONSTANT_POWER`, …) are not accepted: the OPF refuses an
unrecognized `model` value with an `ArgumentError`, and the bundled schema
enumerates only the lowercase names.

### `DELTA` terminal maps

A `DELTA` load holds two or three distinct phase terminals. Three terminals give the
three cyclic coils of the specification; two give **one** line-to-line coil across
the pair, with one `p_nom`/`q_nom` entry. A neutral or earth terminal in a `DELTA`
map is rejected rather than dropped.

## Absent, zero and degenerate values

| Case | Engine behavior | Finding | Test |
|---|---|---|---|
| `configuration` absent | Read as `WYE` by the OPF; the schema and validation require the field | `E.COMP.MISSING_REQUIRED`, `E.SCHEMA.REQUIRED` | – |
| `p_nom` = `q_nom` = 0 | Stamped as given: the load draws no power | `W.RED.ZERO_LOADS` | `finding_coverage_structure_tests.jl` |
| Negative `p_nom` | Stamped as given: the load injects power | `I.DOM.NEGATIVE_LOAD` | `runtests.jl` |
| `p_nom`/`q_nom` length differs from the number of coils | The OPF build refuses the load | `W.INT.DIM_MISMATCH` | `device_indexing_tests.jl` |
| `v_nom` absent on a voltage-dependent model | The OPF build refuses the load | `E.LOAD.VNOM_MISSING` | `runtests.jl` |
| `v_nom` zero or negative | The OPF build refuses the load | `E.LOAD.VNOM_NONPOSITIVE` | `finding_coverage_domain_tests.jl` |
| `v_nom` with one entry | Applies to every coil | – | – |
| ZIP fractions that do not sum to 1 | Used as given, not normalized | `W.LOAD.ZIP_SUM` | `runtests.jl` |
| ZIP fractions absent | All three absent: constant power. Some absent: those fractions are 0 | – | – |
| Negative exponent | Used as given (a nonlinear term) | `W.LOAD.GAMMA_NEGATIVE` | `opf_domain_tests.jl` |
| Voltage-dependent load on a bus without a lower voltage bound | Written in the log-magnitude form (see Cartesian bounds below), so the law holds for every positive voltage without a floor | `W.LOAD.NL_NO_VMIN` | `opf_domain_tests.jl` |
| `DELTA` map with a neutral or a repeated phase | Refused | `E.SPEC.DELTA_HAS_NEUTRAL`, `E.SPEC.DELTA_DUPLICATE_PHASE` | `delta_load_geometry_tests.jl`, `runtests.jl` |
| Load on a terminal no branch uses | Built as given; the terminal voltage is decoupled from the network | `W.INT.FLOATING_LOAD_TERMINAL` | `runtests.jl` |

## Findings

The [Finding-code reference](../findings.md) has the full text. The codes
that check load data and the load model are:

| Code | Severity | Condition |
|---|---|---|
| `E.LOAD.VNOM_MISSING`, `E.LOAD.VNOM_ARITY`, `E.LOAD.VNOM_NONPOSITIVE` | E | `v_nom` absent, of the wrong length, or not positive on a voltage-dependent model |
| `E.LOAD.ZIP_ARITY`, `E.LOAD.EXP_ARITY` | E | ZIP fractions or exponents of the wrong length |
| `W.LOAD.ZIP_SUM` | W | ZIP fractions do not sum to 1 |
| `W.LOAD.GAMMA_NEGATIVE`, `I.LOAD.GAMMA_RANGE` | W, I | Exponent negative, or outside the usual range |
| `W.LOAD.VNOM_MISMATCH` | W | `v_nom` far from the bus voltage base |
| `W.LOAD.NL_NO_VMIN` | W | Voltage-dependent load without a lower voltage bound |
| `W.DOM.LOAD_PF_LOW` | W | Power factor below 0.70 |
| `I.DOM.NEGATIVE_LOAD` | I | Negative `p_nom` |
| `E.SPEC.DELTA_HAS_NEUTRAL`, `E.SPEC.DELTA_DUPLICATE_PHASE` | E | Invalid `DELTA` terminal map |
| `W.INT.FLOATING_LOAD_TERMINAL` | W | Load terminal not used by any branch |
| `E.SOL.LOAD_RESIDUAL`, `E.SOL.LOAD_MODEL_RESIDUAL` | E | Solved load power differs from its law |

## Implementation in BMOPFTools

### [Realization](@id Realisation)

- **Rectangular bilinear power.** With $\Delta v^r,\Delta v^i$ the drop and
  `crd`/`cid` the sub-load current, the code stamps
  $P = \Delta v^r\,\text{crd} + \Delta v^i\,\text{cid}$ and
  $Q = \Delta v^i\,\text{crd} - \Delta v^r\,\text{cid}$
  ([`load.jl:_add_load_constraints!`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/ext/BMOPFOpfExt/load.jl)), then pins them per `model`
  (`_add_subload_power!`).
- **Quadratic ZIP/exponential.** A squared-voltage-drop **variable**
  $W=\Delta v^{r2}+\Delta v^{i2}$ (and, when a constant-current term is present,
  $s=\sqrt{W}$) is introduced so ZIP terms stay quadratic, when the sub-load
  has a positive lower voltage bound (see the next section for the other cases).
  Integer exponents are routed to the constant-Z/I/P terms; only a genuinely
  non-integer exponent emits the nonlinear term $\textcolor{red}{P^{\text{nom}}}(W/\textcolor{red}{V^{\text{nom}}}^2)^{\gamma/2}$.
- **`SINGLE_PHASE` two-terminal handling.** A length-2 map is treated as one element
  between the two listed terminals — phase-to-neutral *or* phase-to-phase — not as a
  phase-to-ground load, so 240 V split-phase loads are modeled correctly.
- **KCL** contributions are added at the host terminals (`_kcl_add!`); the neutral
  return is implicit as the sum of phase currents.
- **Constant-power equivalents.** A ZIP or exponential sub-load whose terms reduce
  to constant power is pinned exactly like `constant_power`, with no auxiliary
  voltage variables.

### Cartesian bounds (conditioning only)

No fixed band around $\textcolor{red}{V^{\text{nom}}}$ is imposed. The formulation
depends on what is known about the sub-load voltage:

- a pure constant-impedance sub-load uses the linear current law
  $I = \overline{S^{\text{nom}}}/\textcolor{red}{V^{\text{nom}}}^2 \cdot \Delta V$, with no $W$
  variable and no voltage bound;
- when no positive lower voltage bound applies to the sub-load's terminal pair, the law is written
  in $\ell = \log(|\Delta V|/\textcolor{red}{V^{\text{nom}}})$, which is defined for every
  positive voltage and carries no floor;
- otherwise $W$ (and $s$) are used with a lower bound at half that lower
  voltage bound. This guard stays inactive inside the permitted voltage range; it
  conditions the auxiliary variables and does not narrow the feasible set.

The operational voltage limits live on the bus, not here.

### Source map

| Constraint | Code location |
|------------|---------------|
| Load currents, KCL, per-config voltage drop | `load.jl:_add_load_constraints!` |
| Power pinning (constant / ZIP / exponential) | `load.jl:_add_subload_power!`, `_component_terms`, `_rhs_expr` |

## Evidence

Row `load` of the [evidence matrix](@ref validation-matrix) records the
checks:

- **Closed form.** Constant power, constant impedance and constant current on
  a resistive feeder: load-bus voltage within 0.01 V and power within 1e-4
  relative (`opf_tests.jl`). The two-bus voltage against both roots of the
  power-flow quadratic, within 1e-8 relative
  (`two_bus_feasibility_tests.jl`). Each ZIP and exponential sub-load against
  its law, within 1e-8 relative (`load_law_edit_opf_tests.jl`).
- **OpenDSS.** ZIP with distinct active and reactive fractions, exponential
  and delta-connected loads: complex node voltages within 0.01 V or 2e-4
  relative, whichever is larger (`powerflow_comparison_tests.jl`).

## See also

- [Load-model tutorial](../tutorial_load_models.md): choosing a model and
  fitting one to measurements.
- [Generators](generator.md): the same bilinear power form for a
  dispatchable injection.
