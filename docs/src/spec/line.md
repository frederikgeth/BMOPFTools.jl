# Lines

A **line** is a multi-conductor power cable or overhead line, modeled as a nominal
$\Pi$ equivalent: a series impedance with a shunt admittance half-section at each
end.

The foundational model (data model, symbols, variables, constraints) is in the
[Line page of the BMOPF specification](https://distribution-system-opt.github.io/math-and-data-model-specifications/stable/spec/line/).
This page records where BMOPFTools extends it and how BMOPFTools implements it.
Symbols are defined in [Notation](notation.md).

![Four-wire nominal Π-model of a line: a series impedance with a shunt admittance half-section at each end, both referenced to ground.](assets/pi_model_4wire.svg)

## Linecode

A `linecode` stores per-meter matrices shared across lines of the same type; see
[Linecode](https://distribution-system-opt.github.io/math-and-data-model-specifications/stable/spec/line/#Linecode)
for its fields. BMOPFTools also accepts linecodes compiled from conductor geometry
(see [below](#Linecode-provenance-fields) and [Impedance derivation](impedance.md)).

## BMOPFTools extensions to the specification

### Linecode provenance fields

Besides the specification's fields (including the free-text `source` note),
BMOPFTools linecodes may carry:

| Field | Type | Description |
|-------|------|-------------|
| `line_geometry` | string | Back-reference to the `line_geometry` the linecode was compiled from |
| `derivation` | object | Provenance of the impedance computation (method, earth resistivity, frequency, temperature, reduced shields, defaults applied, tool and version) |

[`compile_linecode`](@ref) sets `source = "geometry"`, `line_geometry`, and
`derivation`; external tools (for example FEM) may fill `derivation` freely. Like
`source`, these fields are metadata only and do not change the electrical model.

### Per-line angle difference

Optional `va_diff_min`/`va_diff_max` (radians) bound the angle drop
$\theta_{i}-\theta_{j}$ along each **phase** conductor; neutral and
protective-earth conductors are exempt, for the reasons below. With $\textcolor{blue}{z}=\textcolor{blue}{U_{i,\cdot}}\,(\textcolor{blue}{U_{j,\cdot}})^{*}=c+\textcolor{brown}{j}s$:

```math
\tan(\textcolor{red}{\theta^{\Delta,\min}_\ell})\, c \ \le\ s \ \le\ \tan(\textcolor{red}{\theta^{\Delta,\max}_\ell})\, c.
```

Both bounds must be supplied and lie strictly within $(-\pi/2, \pi/2)$; the rows are
scaled by $\cos$ of each bound, and an equal-endpoint window adds $c\ge 0$. Zero
voltage has no defined angle, so these rows do not imply a voltage lower bound.
The OPF and the feasibility OPF impose the window. [`solve_pf`](@ref) does not;
[`solution_check`](@ref) reports a phase conductor outside it as
`E.SOL.ANGLE_VIOLATION`.

A neutral voltage is a small residual set by the return current, and on an
unbalanced feeder its angle can change far more along a section than the phase
angles do, so bounding it would reject ordinary operating points. A
protective-earth conductor sits at or near zero volts, where an angle is not
defined. Which conductor is a neutral or protective earth is taken from the
case's declared `terminal_conventions` when present: a conductor declared as a
phase is angle-bounded whatever it is called, and the naming convention (`n`,
`N`) is used only for cases that declare no roles. The post-solve validator
applies the same rule, so a solution the engine accepts is not reported as
violating, or as unassessable, on a conductor the engine never bounded.

## Absent, zero and degenerate values

| Case | Engine behavior | Finding | Test |
|---|---|---|---|
| `i_max` and `s_max` absent on the line and its linecode | No current or power limit | `W.OPS.LINE_UNCONSTRAINED`, `W.PROV.I_MAX_ABSENT` | `runtests.jl` |
| `i_max` with fewer entries than conductors | Only the leading conductors are limited; the trailing ones, typically the neutral, are not | `W.PROV.I_MAX_INCOMPLETE` | `finding_coverage_analysis_tests.jl` |
| `s_max` (own, or taken from the linecode) with any other length than the number of conductors, including empty or a scalar, or a `null` for the whole field | The OPF build refuses the line | `W.INT.DIM_MISMATCH` | `s_max_length_tests.jl` |
| `s_max` entry `null` in a file (`Inf` in memory) | No apparent-power limit on that conductor | – | `s_max_unlimited_tests.jl` |
| `i_max` or `s_max` entry zero | That conductor's current or power is pinned to zero | `W.DOM.ZERO_LIMIT` | `runtests.jl` (the Finding, on a linecode); `opf_engine_review_tests.jl` (the zero-radius rows) |
| `i_max` or `s_max` entry negative | The OPF build refuses the line | `E.SCHEMA.RANGE` | – |
| `s_max` on the neutral | Stamped, but degenerate since the neutral voltage is near zero | `W.DOM.POWER_LIMIT_NEUTRAL` | – |
| Zero series impedance (or `length` zero) | An ideal connection: the end voltages are equal | `W.DOM.ZERO_LENGTH`, `W.DOM.LC_ZERO_R` | `runtests.jl` |
| Zero-impedance lines or closed switches in a loop | The OPF build refuses the case | `E.INT.IDEAL_LOOP` | `opf_review_regression_tests.jl` |
| A conductor with zero self-impedance and a nonzero mutual impedance in its row | The OPF build refuses the line | `E.INT.ZERO_SELF_IMPEDANCE` | `zero_self_impedance_tests.jl` |
| Series resistance matrix with a negative eigenvalue | Built as given; the line can generate power | `W.PROV.NONPASSIVE` | `opf_tests.jl` |
| Shunt conductance matrix not positive semidefinite | Built as given; the shunt can generate power | `W.PROV.NEGATIVE_G` | `opf_tests.jl` |
| Very low impedance | Built as given | `W.DOM.LINE_LOW_IMPEDANCE`, `W.INT.LOW_IMPEDANCE_LINE` | `runtests.jl` |
| Shunt entries absent | No Π shunt, and no to-end current limit | – | – |
| Shunt entries zero | No shunt current; the to-end current limit is still stamped, and is redundant | – | – |
| `length`, a matrix entry or `i_max` that is not a number (`null`, a string or a Boolean), on the line or its linecode | The power flow and OPF refuse the case, except for the `length` of a line with inline matrices, which they do not read | `E.SCHEMA.TYPE` | `line_number_opf_tests.jl` |
| `length` absent | Read as 1 m | – | `simplify_tests.jl` |
| `length` negative | The OPF build refuses the line | `E.DOM.NEGATIVE_VALUE` | `finding_coverage_domain_tests.jl` |
| Both a linecode and inline matrices, or neither | Inline matrices win; ratings still fall back to the linecode | `E.INT.LINE_IMPEDANCE_SOURCE` | `inline_impedance_tests.jl` |
| Matrix dimension differs from the terminal maps | The OPF build refuses the line | `E.INT.LINE_DIM_MISMATCH` | `connection_map_tests.jl` |
| Only one of `va_diff_min`, `va_diff_max`, or a bound outside $(-\pi/2, \pi/2)$ | The OPF build refuses the line | – | `opf_engine_review_tests.jl` |

## Findings

The [Finding-code reference](../findings.md) has the full text. The codes
that check line and linecode data are:

| Code | Severity | Condition |
|---|---|---|
| `E.INT.UNKNOWN_LINECODE`, `E.INT.LINE_IMPEDANCE_SOURCE` | E | Missing linecode, or not exactly one impedance source |
| `E.INT.LINE_DIM_MISMATCH` | E | Matrix dimension differs from the terminal maps |
| `E.SCHEMA.TYPE` | E | A length, matrix entry or limit that is not a number |
| `E.INT.IDEAL_LOOP` | E | Zero-impedance lines or closed switches in a loop |
| `E.INT.ZERO_SELF_IMPEDANCE` | E | Zero self-impedance with a nonzero mutual impedance in the same row |
| `E.DOM.NEGATIVE_VALUE`, `W.DOM.LC_ZERO_R`, `W.DOM.ZERO_LENGTH` | E, W | Negative length; zero or negative self-resistance, or zero length |
| `W.DOM.LINE_LOW_IMPEDANCE`, `W.INT.LOW_IMPEDANCE_LINE` | W | Very low series impedance |
| `E.PROV.NONRECIPROCAL` | E | Impedance or shunt matrix not symmetric |
| `W.PROV.NONPASSIVE`, `W.PROV.NEGATIVE_G`, `W.PROV.X_NONINDUCTIVE` | W | Series resistance or shunt conductance matrix not positive semidefinite; series self-reactance not positive |
| `W.PROV.ASYMMETRIC_PI` | W | Unequal shunts at the two ends |
| `W.DOM.ZERO_LIMIT`, `W.DOM.POWER_LIMIT_NEUTRAL` | W | Zero rating, or a power rating on the neutral |
| `W.PROV.I_MAX_ABSENT`, `W.PROV.I_MAX_INCOMPLETE`, `W.OPS.LINE_UNCONSTRAINED` | W | No rating, or a rating that misses conductors |
| `W.RED.DUAL_THERMAL_LIMIT` | W | Both `i_max` and `s_max` declared |
| `E.SOL.THERMAL_VIOLATION`, `E.SOL.BRANCH_CURRENT_RESIDUAL` | E | Solved current outside its limit, or not matching Ohm's law |

## Implementation in BMOPFTools

### [Realization](@id Realisation)

- **Rectangular Ohm's law.** The complex series voltage drop is stamped as its two
  real parts per conductor $k$ ([`branch.jl:_add_line_constraints!`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/ext/BMOPFOpfExt/branch.jl)):
  $\mathfrak{R}(\textcolor{blue}{U_i})-\mathfrak{R}(\textcolor{blue}{U_j}) = \sum_{j'}(\mathbf{R}_{kj'}\mathfrak{R}(\textcolor{blue}{I^{\text{s}}})-\mathbf{X}_{kj'}\mathfrak{I}(\textcolor{blue}{I^{\text{s}}}))$
  and $\mathfrak{I}(\textcolor{blue}{U_i})-\mathfrak{I}(\textcolor{blue}{U_j}) = \sum_{j'}(\mathbf{R}_{kj'}\mathfrak{I}(\textcolor{blue}{I^{\text{s}}})+\mathbf{X}_{kj'}\mathfrak{R}(\textcolor{blue}{I^{\text{s}}}))$.
- **Shunt currents are not variables.** Where the specification writes
  $\textcolor{blue}{\mathbf{I}^{\text{sh}}}=\textcolor{brown}{\mathbf{Y}^{\text{sh}}}\textcolor{blue}{\mathbf{U}}$
  as a current, the code introduces **no** variable for it. It builds the affine JuMP
  expression $\textcolor{brown}{\mathbf{Y}^{\text{sh}}}\textcolor{blue}{\mathbf{U}}$
  ([`shunt.jl:_shunt_current!`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/ext/BMOPFOpfExt/shunt.jl)) and substitutes it **in place**
  wherever $\textcolor{blue}{\mathbf{I}^{\text{sh}}}$ appears: the KCL contribution
  and the terminal-current limit. The terminal current
  $\textcolor{blue}{\mathbf{I}_{\ell ij}}=\textcolor{blue}{\mathbf{I}^{\text{s}}_{\ell ij}}+\textcolor{brown}{\mathbf{Y}^{\text{sh}}_{\ell ij}}\textcolor{blue}{\mathbf{U}_i}$
  is thus an expression, not a variable. This is exact: it eliminates the
  shunt-current variables and their defining equalities analytically.
  The shunt matrix $\textcolor{brown}{\mathbf{Y}^{\text{sh}}}$ comes from the linecode fields
  `G_from_i_j`, `B_from_i_j`, `G_to_i_j`, `B_to_i_j` scaled by `length`, or
  from the same fields given inline on the line, used as-is.
- **Series-current alias.** Only the from-side series current is a variable
  (`cr_fr`/`ci_fr`, [`variables.jl:_add_line_variables!`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/ext/BMOPFOpfExt/variables.jl)); the
  conservation law $\textcolor{blue}{\mathbf{I}^{\text{s}}_{\ell ji}}=-\textcolor{blue}{\mathbf{I}^{\text{s}}_{\ell ij}}$
  is applied by making the to-side an `AffExpr` alias `-cr_fr`, so it is never a
  separate variable or equality.
- **Conductor counts** of the impedance matrix and both terminal maps must match
  exactly; a mismatch is refused (`E.INT.LINE_DIM_MISMATCH`), never truncated.
- **Ratings.** `i_max` and `s_max` each follow the precedence **line override →
  linecode → unconstrained**, independently. Both are enforced natively when
  present: the current cone on the terminal current at each end (the to-end cone is
  added whenever the line has any shunt; without one both ends carry the same
  current), and the ground-referenced per-conductor apparent-power cone on
  $\textcolor{blue}{U_{i,p}}(\textcolor{blue}{I_{\ell,k}})^{*}$ at both ends. The
  power cone is always stamped at the to end too: equal current magnitudes do not
  give equal powers, because the two end voltages differ, and under reverse flow
  the to end is the binding one. The binding one can change with voltage, so the
  pair is not mathematically redundant, but declaring both is usually an
  engineering duplication (`W.RED.DUAL_THERMAL_LIMIT`), and the neutral entry of
  `s_max` is degenerate since $U_n\approx 0$ (`W.DOM.POWER_LIMIT_NEUTRAL`). See
  [current vs. apparent-power limits](../opf.md#Current-vs-apparent-power-limits).
- **Cartesian box** is `_limit_current_box!` in `branch.jl`; see
  [Series-current box](@ref line-current-box). The **angle** limit is
  `branch.jl:_add_line_angle_constraints!`.

#### [Series-current box](@id line-current-box)

The current cone limits the terminal current
$\textcolor{blue}{I_{\ell,k}}=\textcolor{blue}{I^{\text{s}}_{\ell,k}}+\textcolor{blue}{I^{\text{sh}}_{\ell,k}}$,
not the series variable itself, so a box on the series variable must absorb
the shunt current. By the triangle inequality,

```math
\lvert\mathfrak{R}(\textcolor{blue}{I^{\text{s}}_{\ell,k}})\rvert,\ 
\lvert\mathfrak{I}(\textcolor{blue}{I^{\text{s}}_{\ell,k}})\rvert
\ \le\ \lvert\textcolor{blue}{I^{\text{s}}_{\ell,k}}\rvert
\ \le\ \textcolor{red}{I^{\max}_{\ell,k}}
+ \sum_{q} \lvert\textcolor{brown}{Y^{\text{sh}}_{kq}}\rvert\,\textcolor{red}{U^{\max}_{i,q}},
```

where $\lvert\textcolor{brown}{Y^{\text{sh}}_{kq}}\rvert$ is the magnitude of a
Π-shunt admittance entry and $\textcolor{red}{U^{\max}_{i,q}}$ is a hard
to-ground voltage bound on terminal $q$ of that end. The same series current
appears at both ends, so the bound is formed at the from end and at the to end
and the tighter one is kept. Each box is added only when such a
$\textcolor{red}{U^{\max}_{i,q}}$ exists for every terminal feeding row $k$: a
phase-to-ground bound `v_max`, a phase-to-neutral bound `vpn_max` with a
grounded neutral, or `vpn_max` together with a neutral bound `vn_max`. With only
a `vpn_max` on a floating neutral the to-ground voltage is unbounded, so the
series variable is left free rather than given an unsound box.

### Source map

| Constraint | Code location |
|------------|---------------|
| Series current variable | `variables.jl:_add_line_variables!` |
| Impedance / shunt construction | `data_utils.jl:_line_z_matrix`, `_line_pi_shunt` |
| Ohm's law (rectangular) | `branch.jl:_add_line_constraints!` |
| Shunt-current expression (substituted) | `shunt.jl:_shunt_current!` |
| KCL contributions | `branch.jl:_add_line_constraints!` (`_kcl_add!`) |
| Thermal / apparent-power limits | `branch.jl:_add_line_constraints!` |
| Series-current box | `branch.jl` (`_limit_current_box!`) |
| Per-line angle limit | `branch.jl:_add_line_angle_constraints!` |
| Geometry-compiled linecodes | `src/lineconstants/compile.jl:compile_linecode` |

## Evidence

Row `line` of the [evidence matrix](@ref validation-matrix) records the
checks:

- **Closed form.** A single resistive conductor, three uncoupled conductors
  and a line shunt at no load: load-bus voltage within 0.01 V, and source
  power of the unloaded shunted line within 1e-4 relative (`opf_tests.jl`).
  A two-conductor line with mutual coupling whose open conductor carries an
  induced voltage, within 1e-6 V (`mutual_coupling_tests.jl`).
- **OpenDSS.** Unbalanced four-wire loading with a load-scaling sweep,
  neutral phasors along a two-section line, and a 15 km, 11 kV cable with Π
  shunts: complex node voltages within 0.01 V or 2e-4 relative, whichever is
  larger (`powerflow_comparison_tests.jl`, `opf_review_opendss_tests.jl`).
- **Invariance.** The same line solved in SI and per unit, within 1e-4
  relative on voltage magnitude (`opf_tests.jl`).

The line current and power limits are checked in row `limits`.

## Reconciliation notes

!!! warning "Angle-difference fields absent from the schema"
    `va_diff_min`/`va_diff_max` on a line are enforced by the OPF but are not in
    the bundled schema's line properties (which disallow additional properties), so
    data that uses them does not validate against the schema.

## See also

- [Impedance derivation](impedance.md): linecodes from conductor geometry.
- [Switches](switch.md): the ideal branch.
- [Current vs. apparent-power limits](../opf.md#Current-vs-apparent-power-limits).
