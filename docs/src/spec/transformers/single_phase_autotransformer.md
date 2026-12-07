# Step-voltage regulator (`single_phase_autotransformer`)

A single-phase step-voltage regulator. Physically it is an autotransformer: a
series and a common winding share a bushing, so the source and regulated sides
are **galvanically connected**, unlike the isolating subtypes. The draft models
it at its terminals as a regulating winding pair with an effective ratio, plus
an explicit zero-impedance **bond** between the two sides' reference terminals.
The data model does not carry the series and common windings separately; their
effect is in the ratio and the equivalent leakage.
[From the two coils](#From-the-two-coils) derives the terminal model from them.
The subtype name is historical: it describes a regulator, not a general
autotransformer with a fixed large ratio or a tertiary winding.

!!! note "Staging note"
    The published specification does not cover regulators. This page records
    the BMOPFTools model. The ratio convention follows the 0.2.0 proposal and
    is listed among the [open points](staging.md#Open-points-for-Task-Force-review).

![Regulator as modeled: a regulating pair with ratio n_eff, the no-load shunt across the from terminals, and the bond between the two reference terminals.](assets/regulator.svg)

## 1. Data model

An entry under `transformer.single_phase_autotransformer`.

| Field | Type | Unit | Req. | Description |
|---|---|:--:|:--:|---|
| `bus_from`, `bus_to` | string | – | ✔ | source bus $i$, regulated bus $j$ |
| `terminal_map_from`, `terminal_map_to` | string[] | – | ✔ | `[phase, neutral]` (line-to-neutral) or `[phase, phase]` (line-to-line) |
| `tap_ratio` | number | – | | regulation ratio $a$ (default 1): regulated volts per source volt for type B, source volts per regulated volt for type A |
| `tap_ratio_min`, `tap_ratio_max` | number | – | | free tap when `tap_ratio_min < tap_ratio_max` |
| `regulator_type` | string | – | | `"B"` (default, standard) or `"A"` |
| `r/x_series_from`, `r/x_series_to` | number | Ω | | equivalent leakage, from- and to-side ohms |
| `g_no_load`, `b_no_load` | number | S | | no-load admittance across the from (source-side) terminals |
| `no_load_shunt` | object | – | | alternative: `{winding, g, b}` on winding 1 (from) or 2 (to); see [Foundations §4](index.md#4.-Loss-elements) |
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

### From the two coils

A step-voltage regulator has two coils on one core leg: a **common** (shunt)
coil of $N_c$ turns and a tapped **series** coil in the line between the source
terminal $S$ and the regulated terminal $L$. Let $\varepsilon$ be the series
turns in use divided by $N_c$, positive in the raise direction (a 32-step,
±10 % regulator has $\varepsilon=0.00625\times\text{step}$). Write
$\textcolor{blue}{J_c}$ for the common-coil current from its line end to the
reference terminal $q$, and $\textcolor{blue}{J_s}$ for the series-coil current
from $S$ to $L$. The ideal core of [Foundations §3](index.md#3.-The-ideal-core)
gives, for both types,

```math
\textcolor{blue}{U_S}-\textcolor{blue}{U_L}=-\varepsilon\,\textcolor{blue}{V_c},
\qquad
\textcolor{blue}{J_c}-\varepsilon\,\textcolor{blue}{J_s}=0 ,
```

with $\textcolor{blue}{V_c}$ the common-coil voltage. The two types differ in
where the common coil is connected.

| | Type B | Type A |
|---|---|---|
| common coil spans | $(L,q)$, the regulated side | $(S,q)$, the source side |
| coil voltage | $\textcolor{blue}{V_c}=\textcolor{blue}{V^{\text{to}}}$ | $\textcolor{blue}{V_c}=\textcolor{blue}{V^{\text{fr}}}$ |
| voltage relation | $\textcolor{blue}{V^{\text{fr}}}=(1-\varepsilon)\textcolor{blue}{V^{\text{to}}}$ | $\textcolor{blue}{V^{\text{to}}}=(1+\varepsilon)\textcolor{blue}{V^{\text{fr}}}$ |
| Kirchhoff at the shared node | $\textcolor{blue}{I_L}=\textcolor{blue}{J_c}-\textcolor{blue}{J_s}$, $\textcolor{blue}{I_S}=\textcolor{blue}{J_s}$ | $\textcolor{blue}{I_S}=\textcolor{blue}{J_c}+\textcolor{blue}{J_s}$, $\textcolor{blue}{I_L}=-\textcolor{blue}{J_s}$ |
| current relation | $(1-\varepsilon)\textcolor{blue}{I_S}+\textcolor{blue}{I_L}=0$ | $\textcolor{blue}{I_S}+(1+\varepsilon)\textcolor{blue}{I_L}=0$ |
| $\textcolor{red}{n^{\text{eff}}_x}$ | $1-\varepsilon$ | $1/(1+\varepsilon)$ |
| `tap_ratio` $\textcolor{red}{a_x}$ | $1/(1-\varepsilon)$ | $1/(1+\varepsilon)$ |
| core excitation | across the regulated side | across the source side |

In both columns the terminal relations are
$\textcolor{blue}{V^{\text{fr}}}=\textcolor{red}{n^{\text{eff}}_x}\textcolor{blue}{V^{\text{to}}}$
and $\textcolor{red}{n^{\text{eff}}_x}\textcolor{blue}{I_S}+\textcolor{blue}{I_L}=0$:
a regulating pair with a positive effective ratio. That is the model stated
above, with the two coils eliminated. Three consequences follow.

- **Ratio convention.** $\textcolor{red}{n^{\text{eff}}_x}=1/\textcolor{red}{a_x}$
  for type B and $\textcolor{red}{a_x}$ for type A, so `tap_ratio` is the
  regulated-to-source voltage ratio only for type B. For type A a `tap_ratio`
  above one **lowers** the regulated voltage.
- **Excitation.** The model places the no-load shunt across the from (source)
  terminals for both types. That is where the common coil sits for type A. For
  type B the common coil is on the regulated side, so the from-side placement
  moves the shunt across the ratio and the leakage: exact for an ideal unit at
  $\textcolor{red}{a_x}=1$, an approximation otherwise. `no_load_shunt` with
  `winding = 2` places it on the regulated side.
- **Leakage.** The series-coil leakage physically grows with the turns in use.
  The model keeps the equivalent leakages
  $\textcolor{brown}{Z^{\text{fr}}_x}$, $\textcolor{brown}{Z^{\text{to}}_x}$
  constant over the tap range.
  OpenDSS, which writes a regulator as a two-winding transformer, does not:
  it takes the tapped winding's voltage base as kv·tap, so that winding's ohms
  scale with the square of the tap. To describe an OpenDSS regulator at a
  fixed tap, give `r_series_to` and `x_series_to` in ohms at that tap; taken
  at the nominal kv they understate the series impedance by the factor
  $\textcolor{red}{a_x}^2$ (issue #559).

The common-coil current $\textcolor{blue}{J_c}=\varepsilon\textcolor{blue}{J_s}$
is a small fraction of the through current, which is why the windings are rated
far below the through power. It returns at the reference terminal and is the
reason the model needs the bond below.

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

### Wye-connected bank

Three line-to-neutral regulators on a four-wire feeder share **one** neutral
conductor. Writing all three units with `[phase, neutral]` on both sides
states the bond $\textcolor{blue}{U_{i,n}}=\textcolor{blue}{U_{j,n}}$ three
times: three ideal conductors in parallel between the same two terminals. The
terminal voltages and the total neutral through-current are still unique, but
the three bond currents are determined only in total; how the total divides
between them is arbitrary (see the
[ideal-loop rule](edge_cases.md#Ideal-elements-in-a-loop)).

A bank needs **one** neutral bond. The construction below applies where the
source-side neutral is solidly earthed, as at a substation:

| Unit | `terminal_map_from` | `terminal_map_to` |
|---|---|---|
| phase 1 | `[1, n]` | `[1, n]` (carries the bond) |
| phase 2 | `[2, n]` | `[2]` |
| phase 3 | `[3, n]` | `[3]` |

A to map without a neutral is a coil to ground. Because the one bond holds the
regulated neutral at the earthed source neutral, that coil sees the same
voltage as a phase-to-neutral coil, and its return closes at the from-side
neutral, which the bond joins to the regulated neutral. The regulated-side
neutral terminal must not be perfectly grounded as well, since the bond would
then lie between two earthed terminals. If the shared neutral is **not** at
earth potential, a to coil referenced to ground is a different circuit, and
the three-unit bank has no encoding with this subtype.

### Lossless limit

With $\textcolor{brown}{Z^{\text{fr}}_x}=\textcolor{brown}{Z^{\text{to}}_x}=\textcolor{brown}{Y_{0,x}}=0$:
$\textcolor{blue}{V^{\text{fr}}_x}=\textcolor{red}{n^{\text{eff}}_x}\textcolor{blue}{V^{\text{to}}_x}$,
that is $\textcolor{blue}{V^{\text{to}}_x}=\textcolor{red}{a_x}\textcolor{blue}{V^{\text{fr}}_x}$
for type B. At $\textcolor{red}{a_x}=1$ the ideal regulator is a zero-impedance
connection of the two phase terminals. An ideal regulator in parallel with
another ideal path is subject to the
[ideal-loop rule](edge_cases.md#Ideal-elements-in-a-loop).

## 5. Inequality constraints

### Engineering bounds

`i_max_from[1]` caps the from phase terminal current, excitation included;
`i_max_to[1]` caps the to coil current. The nameplate applies to the through
power. The bond has no rating.

```math
\textcolor{blue}{I_{x,i,p}}\,\textcolor{blue}{I_{x,i,p}}^{*}\le(\textcolor{red}{I^{\max}_{x,\text{fr}}})^2,
\qquad
\textcolor{blue}{J^{\text{to}}_x}\,\textcolor{blue}{J^{\text{to}}_x}^{*}\le(\textcolor{red}{I^{\max}_{x,\text{to}}})^2,
\qquad
\bigl|\textcolor{blue}{V^{\text{fr}}_x}\,\textcolor{blue}{J^{\text{fr}}_x}^{*}\bigr|\le\textcolor{red}{S^{\max}_x}.
```

When the tap is free, `tap_ratio_min` $\le a_x\le$ `tap_ratio_max`.

### Cartesian variable bounds

Optional boxes on the real and imaginary parts of
$\textcolor{blue}{J^{\text{to}}_x}$ and, without a no-load shunt, of
$\textcolor{blue}{J^{\text{fr}}_x}$, implied by their circles.

## Implementation in BMOPFTools

`_add_autotransformer!` with the shared `_add_regulating_winding!`. The bond
is not registered with the ideal-loop check, so three units with three bonds
build and solve; their individual bond currents are then not meaningful. The bond
current is the extra from-side current index 2. The tap variable, when free, is
$n^{\text{eff}}$ itself.
