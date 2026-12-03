# Step-voltage regulator (`single_phase_autotransformer`)

A single-phase step-voltage regulator. Physically it is an autotransformer: a
series and a common winding share a bushing, so the source and regulated sides
are **galvanically connected**, unlike the isolating subtypes. The draft models
it at its terminals as a regulating winding pair with an effective ratio, plus
an explicit zero-impedance **bond** between the two sides' reference terminals.
The separate series and common windings are not represented; their effect is in
the ratio and the equivalent leakage.

!!! note "Not in the specification"
    The specification does not yet cover regulators; this page records the
    BMOPFTools model in the staged format.

![Regulator as modeled: a regulating pair with ratio n_eff, the no-load shunt across the from terminals, and the bond between the two reference terminals.](assets/regulator.svg)

## 1. Data model

An entry under `transformer.single_phase_autotransformer`.

| Field | Type | Unit | Req. | Description |
|---|---|:--:|:--:|---|
| `bus_from`, `bus_to` | string | – | ✔ | source bus $i$, regulated bus $j$ |
| `terminal_map_from`, `terminal_map_to` | string[] | – | ✔ | `[phase, neutral]` (line-to-neutral) or `[phase, phase]` (line-to-line) |
| `tap_ratio` | number | – | | regulation ratio $a$, regulated volts per source volt (default 1) |
| `tap_ratio_min`, `tap_ratio_max` | number | – | | free tap when `tap_ratio_min < tap_ratio_max` |
| `regulator_type` | string | – | | `"B"` (default, standard) or `"A"` |
| `r/x_series_from`, `r/x_series_to` | number | Ω | | equivalent leakage, from- and to-side ohms |
| `g_no_load`, `b_no_load` | number | S | | no-load admittance across the from coil |
| `s_rating` | number | VA | | through rating |
| `i_max_from`, `i_max_to` | number[] | A | | first entry used |

`v_nom_*` fields play no part: the two sides share copper, so the regulator does
not change the voltage base.

## 2. Input symbols

| Field | Symbol | Notes |
|---|:--:|---|
| `tap_ratio` | $\textcolor{red}{a_x}$ (or $a_x$) | |
| `regulator_type` | $\textcolor{purple}{t_x}$ | |
| | $\textcolor{red}{n^{\text{eff}}_x}=1/\textcolor{red}{a_x}$ (type B), $\textcolor{red}{a_x}$ (type A) | effective from→to ratio |
| `r/x_series_from`, `r/x_series_to` | $\textcolor{brown}{Z^{\text{fr}}_x}$, $\textcolor{brown}{Z^{\text{to}}_x}$ | not rescaled with the tap |
| `g/b_no_load` | $\textcolor{brown}{Y_{0,x}}$ | |

## 3. Variables

One coil on each side, spanning $(p,q)$ where $q$ is the neutral (line-to-neutral)
or the second phase (line-to-line): coil currents $\textcolor{blue}{J^{\text{fr}}_x}$,
$\textcolor{blue}{J^{\text{to}}_x}$, coil voltages $\textcolor{blue}{V^{\text{fr}}_x}$,
$\textcolor{blue}{V^{\text{to}}_x}$, and, when both maps list a reference terminal,
the bond current $\textcolor{blue}{J^{\text{bond}}_x}$.

## 4. Equality constraints

### Regulating pair

```math
\textcolor{blue}{V^{\text{fr}}_x}-\textcolor{brown}{Z^{\text{fr}}_x}\textcolor{blue}{J^{\text{fr}}_x}
=\textcolor{red}{n^{\text{eff}}_x}\bigl(\textcolor{blue}{V^{\text{to}}_x}-\textcolor{brown}{Z^{\text{to}}_x}\textcolor{blue}{J^{\text{to}}_x}\bigr),
\qquad
\textcolor{red}{n^{\text{eff}}_x}\,\textcolor{blue}{J^{\text{fr}}_x}+\textcolor{blue}{J^{\text{to}}_x}=0,
```

equivalently
$\textcolor{blue}{V^{\text{fr}}_x}-\textcolor{red}{n^{\text{eff}}_x}\textcolor{blue}{V^{\text{to}}_x}
=(\textcolor{brown}{Z^{\text{fr}}_x}+\textcolor{red}{(n^{\text{eff}}_x)}^2\textcolor{brown}{Z^{\text{to}}_x})\textcolor{blue}{J^{\text{fr}}_x}$.
Unlike the isolating subtypes the leakage is **not** rescaled with the tap. The
stamped form keeps the to-side term on $\textcolor{blue}{J^{\text{to}}_x}$, which is
quadratic for a variable ratio.

### Bond and terminal currents

When both maps list a reference terminal $q$, the shared bushing is the bond

```math
\textcolor{blue}{U_{i,q}}=\textcolor{blue}{U_{j,q}},
```

and the terminal currents are

```math
\textcolor{blue}{I_{x,i,p}}=\textcolor{blue}{J^{\text{fr}}_x}+\textcolor{brown}{Y_{0,x}}\textcolor{blue}{V^{\text{fr}}_x},
\quad
\textcolor{blue}{I_{x,i,q}}=-\bigl(\textcolor{blue}{J^{\text{fr}}_x}+\textcolor{brown}{Y_{0,x}}\textcolor{blue}{V^{\text{fr}}_x}\bigr)+\textcolor{blue}{J^{\text{bond}}_x},
\quad
\textcolor{blue}{I_{x,j,p}}=\textcolor{blue}{J^{\text{to}}_x},
\quad
\textcolor{blue}{I_{x,j,q}}=-\textcolor{blue}{J^{\text{to}}_x}-\textcolor{blue}{J^{\text{bond}}_x} .
```

Each coil returns at its own reference terminal and the bond carries what passes
between the buses on the shared conductor. If only one side lists a reference
terminal, both returns close there and there is no bond variable. The four
terminal currents sum to zero.

### Lossless limit

With $\textcolor{brown}{Z^{\text{fr}}_x}=\textcolor{brown}{Z^{\text{to}}_x}=\textcolor{brown}{Y_{0,x}}=0$:
$\textcolor{blue}{V^{\text{fr}}_x}=\textcolor{red}{n^{\text{eff}}_x}\textcolor{blue}{V^{\text{to}}_x}$,
that is $\textcolor{blue}{V^{\text{to}}_x}=\textcolor{red}{a_x}\textcolor{blue}{V^{\text{fr}}_x}$
for type B. A lossless regulator in parallel with another ideal path is subject
to the [ideal-loop rule](edge_cases.md#Ideal-elements-in-a-loop).

## 5. Inequality constraints

- `i_max_from[1]` caps the from phase terminal current (excitation included);
  `i_max_to[1]` caps $|\textcolor{blue}{J^{\text{to}}_x}|$. The bond has no rating.
- Nameplate on the through power:
  $|\textcolor{blue}{V^{\text{fr}}_x}\textcolor{blue}{J^{\text{fr}}_x}^{*}|\le\textcolor{red}{S^{\max}_x}$.

## Implementation in BMOPFTools

`_add_autotransformer!` with the shared `_add_regulating_winding!`. The bond
current is the extra from-side current index 2. The tap variable, when free, is
$n^{\text{eff}}$ itself.
