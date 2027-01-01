# Buses

A **bus** is a set of electrical terminals sharing a location. It owns the network's
voltage variables and is where Kirchhoff's current law is enforced.

The foundational model (data model, symbols, variables, constraints) is in the
[Bus page of the BMOPF specification](https://distribution-system-opt.github.io/math-and-data-model-specifications/stable/spec/bus/).
This page records where BMOPFTools extends it and how BMOPFTools implements it.
Symbols are defined in [Notation](notation.md).

![A bus with terminals a, b, c and n above earth. The currents from terminal a into its elements sum to zero (KCL), and four kinds of voltage bound apply: phase to ground |U_a|, phase to neutral |U_a − U_n| and phase to phase |U_a − U_b|, each with a minimum and a maximum, and neutral |U_n|, with a maximum only.](assets/components/bus.svg)

## 4. Equality constraints

See [4. Equality constraints](https://distribution-system-opt.github.io/math-and-data-model-specifications/stable/spec/bus/#4.-Equality-constraints)
in the specification.

### Perfect grounding

A perfectly grounded terminal is pinned to $0\text{ V}$; see
[Perfect grounding](https://distribution-system-opt.github.io/math-and-data-model-specifications/stable/spec/bus/#Perfect-grounding).

### Kirchhoff's current law

The signed currents of all incident elements sum to zero at each terminal; see
[Kirchhoff's current law](https://distribution-system-opt.github.io/math-and-data-model-specifications/stable/spec/bus/#Kirchhoff's-current-law)
for the equation and its sign convention.

## Engineering bounds

The phase-to-ground, neutral, phase-to-neutral, phase-to-phase, and
symmetrical-component magnitude bounds are defined in
[Engineering bounds](https://distribution-system-opt.github.io/math-and-data-model-specifications/stable/spec/bus/#Engineering-bounds).
BMOPFTools adds the bounds listed below.

## BMOPFTools extensions to the specification

### Field names and additional fields

| Field | Type | Unit | Description |
|-------|------|:----:|-------------|
| `v_min`, `v_max` | number[] | V | Phase-to-ground magnitude bounds, one per phase terminal. BMOPFTools uses these names for the specification's `vpg_min`, `vpg_max`; a scalar value is rejected. |
| `v_declared` | number | V | Declared nominal supply voltage, per conductor (400 V line to line is 230.94 V). On the bus of a voltage source it is the [nominal of the source](@ref source-nominal-voltage); on any bus it is the reference of the [augmented voltage bounds](../augmentation_reference.md). The model equations do not use it. |
| `vuf_max` | number | – | Voltage unbalance factor cap $\lvert U^{2}_i\rvert/\lvert U^{1}_i\rvert$ (three-phase buses, dimensionless) |
| `va_diff_min`, `va_diff_max` | number | rad | Intra-bus angle-difference window, applied to every phase pair |
| `va_nom` | number[] | rad | Nominal phase angles, one per phase terminal, that center the angle window |

### Voltage unbalance factor

`vneg_max` caps $|U^{2}_i|$ absolutely. `vuf_max` $=u$ instead bounds the ratio to
the positive sequence, which is itself a decision variable:

```math
\textcolor{blue}{U^{2}_i}(\textcolor{blue}{U^{2}_i})^{*} \ \le\ u^2\,
\textcolor{blue}{U^{1}_i}(\textcolor{blue}{U^{1}_i})^{*}, \qquad u \ge 0,
```

using the same sequence voltages as the specification's symmetrical-component
bounds. Because both sides scale as voltage squared, `vuf_max` needs no per-unit
conversion.

### Intra-bus angle difference

For each pair of applicable phase terminals $(p,q)$, with nominal offset
$\Delta=\textcolor{red}{\theta^{\text{nom}}_{i,q}}-\textcolor{red}{\theta^{\text{nom}}_{i,p}}$
taken from `va_nom` (offset $0$ when `va_nom` is absent) and
$\textcolor{blue}{z}=\textcolor{blue}{U_{i,p}}^{*}\textcolor{blue}{U_{i,q}}\,e^{-\textcolor{brown}{j}\Delta}=c+\textcolor{brown}{j}s$:

```math
\tan(\textcolor{red}{\theta^{\Delta,\min}_i})\, c \ \le\ s \ \le\ \tan(\textcolor{red}{\theta^{\Delta,\max}_i})\, c,
```

which bounds the angle between the two terminals, centered on its nominal offset.
Both `va_diff_min` and `va_diff_max` must be supplied (one-sided windows are
rejected), and both must lie strictly within $(-\pi/2, \pi/2)$. The rows are stamped
multiplied by $\cos$ of the bound to keep coefficients bounded; an equal-endpoint
window adds the half-plane guard $c\ge 0$ to exclude the antipodal solution.

## Absent, zero and degenerate values

| Case | Engine behavior | Finding | Test |
|---|---|---|---|
| `v_min` and `v_max` absent | No magnitude bound on the bus | `I.PRE.NO_VOLT_BOUNDS` when the bus has no magnitude bound of any kind | `voltage_bound_coverage_tests.jl` |
| Only one of `v_min`, `v_max` | Only that side is bounded | – | – |
| `v_min` zero | Accepted; the row never binds | – | `finding_coverage_domain_tests.jl` |
| `v_min` or `v_max` negative | The OPF build refuses the bus | `E.DOM.VMIN_NEGATIVE`, `E.DOM.VMAX_NONPOSITIVE` | `finding_coverage_domain_tests.jl` |
| `v_max` zero | The terminal is pinned to 0 V | `E.DOM.VMAX_NONPOSITIVE` | `finding_coverage_domain_tests.jl` |
| Entry of `v_min`, `v_max`, `vpn_min`, `vpn_max`, `vpp_min` or `vpp_max` that is `null` in a file (`-Inf` in a minimum, `Inf` in a maximum in memory) | No limit on that conductor or pair: no row in the OPF, and nothing to compare in the solution check | – | `voltage_bound_feasibility_tests.jl`, `voltage_bound_nominals_tests.jl` |
| `v_min` above `v_max` | Both rows are stamped, so the OPF is infeasible | `E.PRE.VBOUND_CONFLICT` | `runtests.jl` |
| `v_min`/`v_max` of the wrong length, or a scalar | The OPF build refuses the bus | `W.INT.DIM_MISMATCH` | `device_indexing_tests.jl` |
| Magnitude limit on a voltage that the grounding holds at 0 V | No row; the other entries keep their positions, and the solution check lists the limit as not applicable | `W.DOM.BUS_LIMIT_NOT_APPLICABLE` for a lower limit above zero | `opf_tests.jl`, `grounded_limit_tests.jl` |
| `vpn_*` or `vpp_*` entry with one grounded terminal | Enforced; the limited voltage is that of the other terminal | – | `grounded_limit_tests.jl` |
| `perfectly_grounded_terminals` lists a terminal not in `terminal_names` | Refused by validation | `E.INT.UNKNOWN_TERMINAL` | `terminal_usage_tests.jl` |
| Terminal that nothing connects to | Still has voltage variables; its KCL row is empty. Its limits are enforced like any other, and any voltage within them is a solution | `W.INT.UNUSED_BUS_TERMINAL` | `runtests.jl`, `voltage_bound_feasibility_tests.jl` |
| Sequence or `vuf_max` limit on a bus without three phases | Not stamped | `W.DOM.BUS_LIMIT_NOT_APPLICABLE` | `opf_review_regression_tests.jl` |
| `vpos_*`, `vneg_max` or `vuf_max` where the network does not show the phase order | Stamped with the phases in listed order | `W.DOM.SEQUENCE_ORDER_UNTRACED` | `sequence_order_tests.jl` |
| Phase-to-neutral limit on a bus without a neutral | Not stamped | `W.DOM.BUS_LIMIT_NOT_APPLICABLE` | `opf_review_regression_tests.jl` |
| Only one of `va_diff_min`, `va_diff_max`, or a bound outside $(-\pi/2, \pi/2)$ | The OPF build refuses the bus | `W.PROV.INAPPLICABLE_VOLTAGE_BOUNDS` for a bound outside the range | `opf_engine_review_tests.jl` |
| `va_diff_min` equal to `va_diff_max` | One equality row and the half-plane guard $c \ge 0$ | – | `opf_engine_review_tests.jl` |

## Findings

The [Finding-code reference](../findings.md) has the full text. The codes
that check bus data are:

| Code | Severity | Condition |
|---|---|---|
| `E.DOM.VMIN_NEGATIVE`, `E.DOM.VMAX_NONPOSITIVE`, `E.DOM.VNMAX_NEGATIVE` | E | Magnitude bound of the wrong sign |
| `E.PRE.VBOUND_CONFLICT`, `E.PROV.INCONSISTENT_BOUNDS` | E | Lower bound above upper bound |
| `I.PRE.NO_VOLT_BOUNDS` | I | No magnitude bound of any kind |
| `W.DOM.BUS_LIMIT_NOT_APPLICABLE`, `W.PROV.INAPPLICABLE_VOLTAGE_BOUNDS` | W | A limit the bus structure cannot carry |
| `W.INT.DIM_MISMATCH` | W | Bound array of the wrong length |
| `E.INT.UNKNOWN_TERMINAL` | E | A terminal reference that the bus does not declare |
| `W.INT.UNUSED_BUS_TERMINAL` | W | Terminal that nothing connects to |
| `E.INT.NO_VOLTAGE_REFERENCE` | E | Island with no source or ground |
| `E.SOL.VOLT_VIOLATION`, `E.SOL.ANGLE_VIOLATION` | E | Solved voltage outside its bound |
| `E.SOL.KCL_RESIDUAL` | E | Solved currents do not balance at a terminal |

## Implementation in BMOPFTools

### [Realization](@id Realisation)

- **Rectangular variables.** Each $\textcolor{blue}{U_{i,p}}$ is two real variables
  `vr[(i,p)]`, `vi[(i,p)]` (its real and imaginary parts), declared free in
  [`variables.jl:_add_voltage_variables!`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/ext/BMOPFOpfExt/variables.jl). No box is set, matching the
  specification's absence of a Cartesian voltage bound.
- **Grounding** is `fix(vr,0); fix(vi,0)` in the same function. A free
  ground-injection current `cr_gnd`/`ci_gnd` (`_add_ground_variables!`) is added at
  each grounded terminal so current can flow into earth there.
- **Source fixing** is `fix(vr, |U|·cos θ); fix(vi, |U|·sin θ)` in
  [`source.jl:_add_source_constraints!`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/ext/BMOPFOpfExt/source.jl).
- **KCL** is not stamped as a single vector equation. Instead each incident element
  adds its signed contribution into a per-terminal accumulator
  $\textcolor{blue}{I^{\Sigma}_{i,p}}$ (`bus.jl:_init_kcl`, `_kcl_add!`), and the
  real and imaginary parts are set to zero separately,
  $\mathfrak{R}(\textcolor{blue}{I^{\Sigma}_{i,p}})=0,\ \mathfrak{I}(\textcolor{blue}{I^{\Sigma}_{i,p}})=0$ (`bus.jl:_add_kcl_constraints!`). The
  accumulator counts current flowing into the bus as positive, the negation of the
  specification's convention; the equation is the same. Grounded terminals keep
  their KCL equation, balanced by the ground-injection current.
- **Engineering bounds** are stamped as quadratics in the rectangular variables in
  `bus.jl:_add_voltage_bounds!` (phase-to-ground) and `_add_bus_limit_constraints!`
  (`vn_max`, phase-to-neutral, phase-to-phase, angle, symmetrical components,
  `vuf_max`). Upper-only magnitude caps (`vn_max`, `vneg_max`, `vzero_max`) use the
  normalized form $(a/U^{\max})^2+(b/U^{\max})^2\le 1$. The `vuf_max` row is
  divided by $u^2$, so that the solver's absolute relaxation of a row stays a small
  fraction of the limit; `vuf_max = 0` is stamped as $U^{2}_i=0$. The Fortescue transform is
  applied as an explicit real expansion of $\textcolor{brown}{\mathbf{F}}$ rather
  than a matrix multiply.

#### [Voltage limits in the OPF](@id bus-opf-voltage-limits)

Each limit is an optional bus field and is stamped only when present. Write
$\textcolor{blue}{U^{\text{pn}}_{i,p}}=\textcolor{blue}{U_{i,p}}-\textcolor{blue}{U_{i,n}}$
for the phase-to-neutral voltage of phase $p$, which is
$\textcolor{blue}{U_{i,p}}$ itself when the neutral $n$ is perfectly grounded.
Every magnitude row is the [element-wise bound idiom](notation.md#The-element-wise-bound-idiom)
on one component:

| Field | Shape | Row |
|---|---|---|
| `v_min`, `v_max` | per phase | $(\textcolor{red}{U^{\min}_{i,p}})^2 \le \lvert\textcolor{blue}{U_{i,p}}\rvert^2 \le (\textcolor{red}{U^{\max}_{i,p}})^2$ |
| `vn_max` | scalar | $\lvert\textcolor{blue}{U_{i,n}}\rvert^2 \le (\textcolor{red}{U^{n,\max}_{i}})^2$ |
| `vpn_min`, `vpn_max` | per phase | $(\textcolor{red}{U^{\text{pn},\min}_{i,p}})^2 \le \lvert\textcolor{blue}{U^{\text{pn}}_{i,p}}\rvert^2 \le (\textcolor{red}{U^{\text{pn},\max}_{i,p}})^2$ |
| `vpp_min`, `vpp_max` | per unordered phase pair $(p,q)$, $p$ before $q$ | $(\textcolor{red}{U^{\text{pp},\min}_{i,pq}})^2 \le \lvert\textcolor{blue}{U_{i,p}}-\textcolor{blue}{U_{i,q}}\rvert^2 \le (\textcolor{red}{U^{\text{pp},\max}_{i,pq}})^2$ |
| `va_diff_min`, `va_diff_max`, `va_nom` | scalars (rad); `va_nom` per phase | the [intra-bus angle window](#Intra-bus-angle-difference) |
| `vpos_min`, `vpos_max` | scalar | bounds on $\lvert\textcolor{blue}{U^{1}_i}\rvert$ |
| `vneg_max`, `vzero_max` | scalar | caps on $\lvert\textcolor{blue}{U^{2}_i}\rvert$ and $\lvert\textcolor{blue}{U^{0}_i}\rvert$ |
| `vuf_max` | scalar, dimensionless | the [voltage unbalance factor](#Voltage-unbalance-factor) row |

Arrays are indexed by the bus's full phase list in `terminal_names` order. An
entry without a row does not shift the index of the entries after it, and `v_min`/`v_max` are not applied to a neutral: the
neutral voltage is set by KCL unless `vn_max` caps it.

The sequence voltages are $\textcolor{brown}{\mathbf{F}}$ applied to the
three phase-to-neutral voltages $\textcolor{blue}{U^{\text{pn}}_{i,p}}$ on a bus
with a floating neutral, and to the phase-to-ground voltages otherwise. The
transform is linear in the rectangular voltages, so every sequence bound is a
quadratic row. Positive sequence is phase a leading b leading c, [throughout the
case](@ref phase-sequence-order) and whatever the order of `terminal_names`. `vneg_max` caps $\lvert\textcolor{blue}{U^{2}_i}\rvert$ in volts,
which matches a standard's unbalance limit only while
$\lvert\textcolor{blue}{U^{1}_i}\rvert$ sits at nominal; `vuf_max` is the ratio
itself and needs no voltage base.

!!! warning "Limits that do not apply are skipped by the OPF build"
    A limit is stamped only where its definition makes sense, and the OPF
    build skips the others without a message:

    - `vpn_min`/`vpn_max` need a neutral terminal on the bus. Without one they
      are skipped; use `v_min`/`v_max` there.
    - A magnitude limit on a voltage that the grounding holds at 0 V is
      skipped; see [Limits at a grounded terminal](@ref bus-grounded-limits).
    - Sequence and unbalance limits (`vpos_*`, `vneg_max`, `vzero_max`,
      `vuf_max`) need exactly three phase terminals. On a single- or
      two-phase bus they are skipped.

    Validation reports the first and third cases, and a lower limit above zero
    in the second, as `W.DOM.BUS_LIMIT_NOT_APPLICABLE` when the case's terminal roles can be
    resolved. Run the [validation](../validation.md) pass before a study that
    relies on a limit.

#### [Limits at a grounded terminal](@id bus-grounded-limits)

A terminal is grounded, held at 0 V, when it is listed in
`perfectly_grounded_terminals`, when it is the neutral of a voltage-source bus,
or when it is a transformer neutral with an explicit zero grounding impedance.
The OPF, the feasibility OPF, the validation and `profile_solution` use this one
definition. A limit is skipped only when the grounding alone fixes the limited
quantity:

| Limit | Skipped when | Otherwise |
|---|---|---|
| `v_min`, `v_max` | the phase terminal is grounded | enforced |
| `vn_max` | the neutral is grounded | enforced |
| `vpn_min`, `vpn_max` | the phase and the neutral are both grounded | enforced, also with one of them grounded |
| `vpp_min`, `vpp_max` | both phases are grounded | enforced, also with one of them grounded |
| `va_diff_min`, `va_diff_max` | either phase is grounded: a zero voltage has no angle | enforced |
| `vpos_*`, `vneg_max`, `vzero_max`, `vuf_max`, `lvur_max`, `pvur_max` | never | enforced; they depend on all three phases |

The table does not cover source-fixed terminals. The OPF build also leaves out the
`v_*`, `vpn_*`, `vpp_*` and `va_diff_*` rows of a phase whose voltage a source sets,
but `profile_solution` still compares those limits with the solution.

`profile_solution` lists each skipped limit in
[`inapplicable_limits`](../results.md#results-inapplicable-limits). It neither
passes nor fails, and it does not change the verdict. An entry that means "no
limit" is not listed.

### Source map

| Constraint | Code location |
|------------|---------------|
| Voltage variables / grounding | `variables.jl:_add_voltage_variables!` |
| Ground-injection current | `variables.jl:_add_ground_variables!` |
| Source fixing | `source.jl:_add_source_constraints!` |
| KCL (accumulator + equality) | `bus.jl:_init_kcl`, `_kcl_add!`, `_add_kcl_constraints!` |
| Phase-to-ground bounds | `bus.jl:_add_voltage_bounds!` |
| `vn_max`, vpn, vpp, angle, sym, `vuf_max` | `bus.jl:_add_bus_limit_constraints!` (blocks a–e) |
| Angle-window validation and rows | `data_utils.jl:_angle_window`, `_angle_window_constraints!` |

## Evidence

The bus constraints are exercised by every network test. The checks that
target them are in rows `grounding` and `limits` of the
[evidence matrix](@ref validation-matrix):

- **Grounding, against OpenDSS.** A single-phase load whose neutral is
  floating, earthed through 0.2 Ω, or solidly earthed: complex node voltages,
  neutral included, within 0.01 V or 2e-4 relative, whichever is larger
  (`powerflow_comparison_tests.jl`).
- **Limits, recomputed from the solution.** The network is driven onto one
  limit and the limited quantity recomputed from the solved phasors:
  phase-to-neutral voltage within 0.01 V (`pmd_opf_bounds_tests.jl`),
  positive-sequence voltage within 5 V on about 1050 V (`opf_tests.jl`), and
  limits placed inside, on and outside the operating point within 1e-5
  relative (`limit_boundary_tests.jl`).

## Reconciliation notes

!!! warning "Angle-difference fields absent from the schema"
    The intra-bus angle bound uses `va_diff_min`, `va_diff_max`, and the
    nominal-offset vector `va_nom`, but none of these fields are in the bundled
    schema's bus properties (which disallow additional properties). Data that uses
    them is enforced by the solver but does not validate against the schema.

## See also

- [Grounding](grounding.md): perfect grounding and its alternatives.
- [Voltage sources](source.md): the bus terminals a source fixes.
- [Constraints of the OPF](../opf.md#Constraints): the cross-cutting rules and
  the index of element pages.
