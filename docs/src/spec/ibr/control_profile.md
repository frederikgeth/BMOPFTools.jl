# Control profiles

A **control profile** is a named, reusable control law for
[inverter-based resources](ac_model.md). Several devices can refer to one profile,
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

A profile carries **at most one reactive law**: `power_factor` or `volt_var`,
not both. `volt_watt` is a cap on active power and may be combined with either
one, or stand alone.

### Input symbols

| Field | Symbol | Notes |
|-------|:------:|-------|
| `power_factor.pf` | $\textcolor{red}{\mathrm{pf}}$ | $0<\lvert\mathrm{pf}\rvert\le1$; positive absorbs reactive power while generating, negative injects it |
| `volt_var.breakpoints` | $\textcolor{red}{U_1},\dots,\textcolor{red}{U_4}$ | strictly increasing, V |
| `volt_var.q_limits` | $[\textcolor{red}{q^{\text{abs}}},\,\textcolor{red}{q^{\text{inj}}}]$ | $q^{\text{abs}}\le0\le q^{\text{inj}}$, fractions of the coil's `s_max` |
| `volt_watt.breakpoints` | $\textcolor{red}{U_5},\textcolor{red}{U_6}$ | strictly increasing, V |
| `volt_watt.p_limits` | $[\textcolor{red}{p^{\text{low}}},\,\textcolor{red}{p^{\text{high}}}]$ | $0\le p^{\text{low}}\le p^{\text{high}}$, fractions of the base |
| `volt_watt.p_ref` | selects $\textcolor{red}{P^{\text{base}}_{r,k}}$ | `S_MAX` (default), `P_MAX` or `P_AVAILABLE`; a device that uses the profile must declare `p_max` for `P_MAX` and `p_avail` for `P_AVAILABLE` |
| `voltage_reference` (each curve) | selects $\textcolor{blue}{U^{\text{mon}}_{r,k}}$ | see [§3](#3.-Monitored-voltage); default `PN_PER_PHASE` |

Breakpoints are absolute voltages in volts, on the scale of the monitored
quantity: phase-to-neutral values for a phase-to-neutral reference,
phase-to-phase values for a phase-to-phase one.

!!! note "Staging note"
    The field tables of the `control_profile` object (types, required fields
    and every enumerated value) are kept in one place, the BMOPFTools
    reference [Control profiles](../control-profile.md#Fields), and a test
    checks them against the schema. When this page moves, copy the rows of
    `pf`, `breakpoints`, `q_limits`, `p_limits`, `p_ref` and
    `voltage_reference` into this section.

## 2. The laws

### Constant power factor

For each coil $k$ of device $r$,

```math
\textcolor{red}{\mathrm{pf}}\;Q_{r,k}+\sqrt{1-\textcolor{red}{\mathrm{pf}}^{2}}\;P_{r,k}=0 .
```

The sign of $\textcolor{red}{\mathrm{pf}}$ carries the direction: with
$P_{r,k}>0$, $\textcolor{red}{\mathrm{pf}}>0$ gives $Q_{r,k}<0$ (the coil
absorbs reactive power) and $\textcolor{red}{\mathrm{pf}}<0$ gives
$Q_{r,k}>0$ (it injects). The page states directions as injected or absorbed
power and does not use "leading" and "lagging", which depend on whether the
current is counted as injected or drawn: at
$\textcolor{blue}{V}=1\angle0$, $P=1$ and $\textcolor{red}{\mathrm{pf}}=0.8$
the law gives $Q=-0.75$ and an injected current
$\textcolor{blue}{J}=1+\textcolor{brown}{j}\,0.75$ that leads the voltage by
$36.87^\circ$, while the same current counted as drawn lags. The form above has bounded coefficients for every admissible value,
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

#### [Base of `VAR_MAX`](@id ibr-var-max-base)

With `q_ref = "VAR_MAX"` the base is the coil's apparent-power rating
$\textcolor{red}{S^{\max}_{r,k}}$, as the equation above shows, and not its
reactive-power limit, although the name suggests one. `q_min` and `q_max` do not
scale the curve; they stay separate bounds on $Q_{r,k}$. At a voltage where the
curve asks for more than they allow, the model has no solution, so the OPF must
keep the monitored voltage away from there and is infeasible only when it cannot.

OpenDSS uses a different base under a similar name. In `InvControl`,
`RefReactivePower=VARMAX` scales the injecting side of the curve by the `kvarMax`
of the `PVSystem` and the absorbing side by its `kvarMaxAbs`. For a 10 kVA unit
with `kvarMax=4.4` and `kvarMaxAbs=6`, OpenDSS gives 2.2 kvar at a curve value of
0.5 and −6 kvar at −1; the same curve values in `q_limits` give 5 kvar and
−10 kvar here. The two bases agree when
`kvarMax` and `kvarMaxAbs` equal the kVA rating. To carry an OpenDSS `VARMAX`
curve over, multiply its injecting values by `kvarMax`/kVA and its absorbing
values by `kvarMaxAbs`/kVA. `RefReactivePower=VARAVAL`, which scales with the
remaining apparent power, corresponds to `q_ref = "VAR_AVAILABLE"`, which the
OPF does not support.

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
\textcolor{red}{P^{\text{avail}}_{r}}\,w_{r,k} & \texttt{P\_AVAILABLE},
\end{cases}
\qquad
w_{r,k}=
\begin{cases}
\dfrac{\textcolor{red}{S^{\max}_{r,k}}}{\sum_{j=1}^{n_r}\textcolor{red}{S^{\max}_{r,j}}} & \textcolor{red}{S^{\max}_{r,j}}\ge0\ \forall j,\ \sum_j\textcolor{red}{S^{\max}_{r,j}}>0,\\[8pt]
1/n_r & \text{otherwise},
\end{cases}
```

with $n_r$ the number of coils of the device. The base is a generation base
and must be nonnegative: with a negative base the ceiling would rise with the
voltage, so a charging-only device (for example a battery with
$P^{\max}_{r,k}<0$) has no meaningful Volt-Watt curtailment under this
convention. The device total
$\textcolor{red}{P^{\text{avail}}_{r}}$ is shared in proportion to the coil
ratings when every coil has a finite, nonnegative rating and the ratings sum
to a positive value, so every coil gets the same fraction of its rating;
otherwise it is shared equally. In both cases the weights sum to one. With
$0\le\textcolor{red}{p^{\text{low}}}\le\textcolor{red}{p^{\text{high}}}$ the
ceiling is nonincreasing in the voltage.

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

Phase-to-earth and phase-to-neutral magnitudes differ only when the neutral is
displaced from earth, $\textcolor{blue}{U_{i,\text{n}}}\neq0$.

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
  `volt_var` is not supported. The two equalities are not contradictory
  everywhere (a unity power factor agrees with Volt-VAr inside its zero band),
  but together they fix the operating point of the coil instead of a
  characteristic, which is not a control law.
- **A cap composes with a reactive law.** `volt_watt` with `power_factor`, or
  with `volt_var`, is one equality and one inequality on different quantities
  and has a feasible point whenever zero active power is admissible.

## Implementation in BMOPFTools

Which forms of these laws BMOPFTools applies, what it reports and how it
stamps the curves are on the reference pages:
[Control profiles](../control-profile.md#Implementation-in-BMOPFTools) and
[Inverter-based resources: control laws](@ref ibr-control-laws).

A Volt-var curve that asks for more reactive power than the coil can deliver is
reported as `W.DOM.VOLT_VAR_EXCEEDS_CAPABILITY`. The profiler looks inside the
declared window of the monitored voltage, or at every voltage when none is
declared. The conversion of an OpenDSS `VARMAX` curve
([Base of `VAR_MAX`](@ref ibr-var-max-base)) is checked against OpenDSS on both
sides of the curve.
