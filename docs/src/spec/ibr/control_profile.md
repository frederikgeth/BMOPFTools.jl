# Control profiles

A **control profile** is a named, reusable control law for
[inverter-based resources](index.md). Several devices can refer to one profile,
the way lines refer to a linecode. A profile holds data only: it has no
variables of its own, and each law becomes a constraint on the coils of every
device that refers to it. Symbols are defined in [Notation](../notation.md).

![Left: the Volt-VAr function through its four breakpoints. Right: the Volt-Watt function through its two.](assets/control_curves.svg)

## 1. Data model

A profile is an entry of the top-level `control_profile` object, keyed by its
string ID. Each of its three sub-objects is optional, and the presence of a
sub-object activates that law.

| Sub-object | Law | Kind of constraint |
|---|---|---|
| `power_factor` | constant power factor | equality between $Q$ and $P$ of each coil |
| `volt_var` | Volt-VAr | equality: $Q$ as a function of a voltage magnitude |
| `volt_watt` | Volt-Watt | inequality: a cap on $P$ as a function of a voltage magnitude |

`volt_var` and `volt_watt` may be combined. `power_factor` and `volt_var` both
determine the reactive power of a coil and cannot both apply.

### `power_factor`

| Field | Type | Unit | Req. | Description |
|-------|------|:----:|:----:|-------------|
| `pf` | number | – | ✔ | Power factor, $0<\lvert\mathrm{pf}\rvert\le1$; positive absorbs reactive power while generating, negative injects it |

### `volt_var`

| Field | Type | Unit | Req. | Description |
|-------|------|:----:|:----:|-------------|
| `breakpoints` | number[4] | V | ✔ | Strictly increasing voltages $[U_1,U_2,U_3,U_4]$ |
| `q_limits` | number[2] | – | ✔ | $[q^{\text{abs}},\,q^{\text{inj}}]$ with $q^{\text{abs}}\le0\le q^{\text{inj}}$, as fractions of the coil's `s_max` |
| `voltage_reference` | string | – | | Monitored voltage, see [§3](#3.-Monitored-voltage); default `PN_PER_PHASE` |

### `volt_watt`

| Field | Type | Unit | Req. | Description |
|-------|------|:----:|:----:|-------------|
| `breakpoints` | number[2] | V | ✔ | Strictly increasing voltages $[U_5,U_6]$ |
| `p_limits` | number[2] | – | ✔ | $[p^{\text{low}},\,p^{\text{high}}]$, as fractions of the base |
| `p_ref` | string | – | | Base: `S_MAX` (default), `P_MAX` or `P_AVAILABLE` |
| `voltage_reference` | string | – | | Monitored voltage, see [§3](#3.-Monitored-voltage); default `PN_PER_PHASE` |

Breakpoints are absolute voltages in volts, on the scale of the monitored
quantity: phase-to-neutral values for a phase-to-neutral reference,
phase-to-phase values for a phase-to-phase one.

## 2. The laws

### Constant power factor

For each coil $k$ of device $r$,

```math
\textcolor{red}{\mathrm{pf}}\;Q_{r,k}+\sqrt{1-\textcolor{red}{\mathrm{pf}}^{2}}\;P_{r,k}=0 .
```

The sign of $\textcolor{red}{\mathrm{pf}}$ carries the direction: with
$P_{r,k}>0$, $\textcolor{red}{\mathrm{pf}}>0$ gives $Q_{r,k}<0$ (absorbing,
lagging) and $\textcolor{red}{\mathrm{pf}}<0$ gives $Q_{r,k}>0$ (injecting,
leading). The form above has bounded coefficients for every admissible value,
which the equivalent $Q=-\operatorname{sign}(\mathrm{pf})\tan(\arccos|\mathrm{pf}|)\,P$
does not as $|\mathrm{pf}|\to0$.

### Volt-VAr

The function $f^{\text{VV}}$ maps a voltage magnitude to a fraction of the
rating. It injects at low voltage, absorbs at high voltage, and is zero in
the band between the two middle breakpoints:

```math
f^{\text{VV}}(U)=
\begin{cases}
\textcolor{red}{q^{\text{inj}}} & U\le\textcolor{red}{U_1},\\[2pt]
\textcolor{red}{q^{\text{inj}}}\,\dfrac{\textcolor{red}{U_2}-U}{\textcolor{red}{U_2}-\textcolor{red}{U_1}} & \textcolor{red}{U_1}\le U\le\textcolor{red}{U_2},\\[6pt]
0 & \textcolor{red}{U_2}\le U\le\textcolor{red}{U_3},\\[2pt]
\textcolor{red}{q^{\text{abs}}}\,\dfrac{U-\textcolor{red}{U_3}}{\textcolor{red}{U_4}-\textcolor{red}{U_3}} & \textcolor{red}{U_3}\le U\le\textcolor{red}{U_4},\\[6pt]
\textcolor{red}{q^{\text{abs}}} & U\ge\textcolor{red}{U_4}.
\end{cases}
```

Each coil then satisfies

```math
Q_{r,k}=\textcolor{red}{S^{\max}_{r,k}}\;f^{\text{VV}}\bigl(\textcolor{blue}{U^{\text{mon}}_{r,k}}\bigr).
```

### Volt-Watt

The function $f^{\text{VW}}$ lowers the active-power ceiling as the voltage
rises:

```math
f^{\text{VW}}(U)=
\begin{cases}
\textcolor{red}{p^{\text{high}}} & U\le\textcolor{red}{U_5},\\[2pt]
\textcolor{red}{p^{\text{high}}}+\bigl(\textcolor{red}{p^{\text{low}}}-\textcolor{red}{p^{\text{high}}}\bigr)\dfrac{U-\textcolor{red}{U_5}}{\textcolor{red}{U_6}-\textcolor{red}{U_5}} & \textcolor{red}{U_5}\le U\le\textcolor{red}{U_6},\\[6pt]
\textcolor{red}{p^{\text{low}}} & U\ge\textcolor{red}{U_6}.
\end{cases}
```

Each coil then satisfies

```math
P_{r,k}\le\textcolor{red}{P^{\text{base}}_{r,k}}\;f^{\text{VW}}\bigl(\textcolor{blue}{U^{\text{mon}}_{r,k}}\bigr),
\qquad
\textcolor{red}{P^{\text{base}}_{r,k}}=
\begin{cases}
\textcolor{red}{S^{\max}_{r,k}} & \texttt{S\_MAX},\\
\textcolor{red}{P^{\max}_{r,k}} & \texttt{P\_MAX},\\
\textcolor{red}{P^{\text{avail}}_{r}}/n_r & \texttt{P\_AVAILABLE},
\end{cases}
```

with $n_r$ the number of coils of the device.

### Hinge form

Both functions are continuous and piecewise linear, constant outside their
breakpoints. Any such function through the points $(x_j,y_j)$, $j=1,\dots,m$,
has the equivalent form

```math
f(U)=y_1+\sum_{j=1}^{m}a_j\,\max(0,\;U-x_j),
\qquad
a_j=s_j-s_{j-1},\quad s_j=\frac{y_{j+1}-y_j}{x_{j+1}-x_j},\quad s_0=s_m=0,
```

where $s_j$ is the slope of segment $j$. The function is not differentiable at
a breakpoint where $a_j\neq0$. A solver that needs derivatives replaces
$\max(0,\cdot)$ by a smooth approximation; that changes the function near the
breakpoints and is a property of the implementation, not of the law.

## 3. Monitored voltage

`voltage_reference` names the voltage magnitude a law reads, and whether each
coil reads its own or the mean over the phases.

| Value | Magnitude monitored on phase $k$ | Aggregation |
|-------|---|---|
| `PN_PER_PHASE` | $\lvert\textcolor{blue}{U_{i,k}}-\textcolor{blue}{U_{i,\text{n}}}\rvert$, phase to neutral | each coil its own |
| `PG_PER_PHASE` | $\lvert\textcolor{blue}{U_{i,k}}\rvert$, phase to earth | each coil its own |
| `PP_PER_PHASE` | $\lvert\textcolor{blue}{U_{i,k}}-\textcolor{blue}{U_{i,k+1}}\rvert$, phase to the next phase cyclically | each coil its own |
| `PN_AVERAGED` | phase to neutral | every coil the mean |
| `PG_AVERAGED` | phase to earth | every coil the mean |
| `PP_AVERAGED` | phase to phase | every coil the mean |

The mean is the arithmetic mean of the **magnitudes**,

```math
\textcolor{blue}{U^{\text{mon}}_{r,k}}=\frac1n\sum_{\ell=1}^{n}\textcolor{blue}{U^{\text{mon},\text{own}}_{r,\ell}}
\quad\text{for every }k,
```

over the $n$ phases of the device. It is not the magnitude of a mean phasor and
not a sequence component.

For a `SINGLE_PHASE` device the phase-to-earth reference reads
$\lvert\textcolor{blue}{U_{i,p}}\rvert$ at the first terminal, the
phase-to-neutral and phase-to-phase references both read the coil voltage
$\lvert\textcolor{blue}{U_{i,p}}-\textcolor{blue}{U_{i,q}}\rvert$, and
aggregation has no effect.

## 4. Properties and boundary cases

- **Outside the breakpoints** both functions are constant, so a law never asks
  for more than $\textcolor{red}{q^{\text{inj}}}$,
  $\textcolor{red}{q^{\text{abs}}}$ or $\textcolor{red}{p^{\text{high}}}$ times
  its base.
- **Breakpoints must increase strictly.** Two equal breakpoints with different
  values would make the function discontinuous.
- **Volt-VAr is normalized by the rating, not by the headroom.** At full active
  power a coil cannot also deliver $\textcolor{red}{q^{\text{inj}}}\,\textcolor{red}{S^{\max}_{r,k}}$:
  the law and the apparent-power rating then conflict, and there is no feasible
  point unless the active power is reduced.
- **A per-phase law on unbalanced voltages gives unbalanced reactive power**,
  one value per coil. An averaged law gives every coil the same fraction.
- **A shared profile is evaluated in volts.** Devices at different nominal
  voltages need different profiles.
- **One reactive law.** A profile that carries both `power_factor` and
  `volt_var` over-determines the reactive power; the two cannot both hold.

## Implementation in BMOPFTools

- The builder supports the forms on this page. The schema also enumerates
  `q_unit = "VAR"`, `q_ref = "VAR_AVAILABLE"` and `p_unit = "W"`, and accepts
  `p_min_for_q` and `p_min_for_q_max`; a profile that uses the first three is
  skipped with a warning and the device keeps its bounds only, and the last two
  are ignored.
- A profile with both `power_factor` and a curve uses the power factor and
  drops both curves, with a warning.
- A zero or non-finite `pf` is rejected (`E.INT.CONSTANT_PF_INVALID`).
- A `PN` reference on a device with no neutral terminal, and a `PP` reference
  on a device with fewer than two phases, fall back to phase-to-earth with a
  warning. An unknown value is read as `PN_PER_PHASE`.
- Curves are stamped in the hinge form with a smoothed hinge; see
  [Inverter-based resources](index.md#Implementation-in-BMOPFTools). Curve
  coefficients can be registered as live parameters for repeated solves.
- In per unit, breakpoints are divided by the voltage base of the host bus.
