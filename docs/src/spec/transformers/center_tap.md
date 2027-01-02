# Center-tap transformer (`center_tap`)

A split-phase distribution transformer: one HV coil and two LV half-windings
on a single core leg. The half-windings are in series aiding and share the
center-tap terminal, which gives a 120/240 V (or similar) three-wire service.
The unit is a **three-coil** transformer on one leg. The two legs of the service
cannot be modeled as two independent two-winding transformers, because the HV
leakage carries the current of both legs; see [Why the legs are coupled](#Why-the-legs-are-coupled).

![Center-tap transformer: one HV coil with leakage Z₁, two LV half-windings with leakage Z₂ each, winding 3 dotted at the center tap.](assets/center_tap.svg)

## 1. Data model

An entry under `transformer.center_tap`. It shares the field set of
[`single_phase`](single_phase.md), with fixed terminal-map lengths and
center-tap meanings:

| Field | Type | Unit | Req. | Description |
|---|---|:--:|:--:|---|
| `bus_from`, `bus_to` | string | – | ✔ | HV bus $i$, LV bus $j$ |
| `terminal_map_from` | string[] | – | ✔ | `[t_ph, t_n]`: HV phase and HV return terminal |
| `terminal_map_to` | string[] | – | ✔ | `[t_1, t_n, t_2]`: leg 1, center tap, leg 2 (in this order) |
| `v_nom_from` | number | V | ✔ | HV coil voltage |
| `v_nom_to` | number | V | ✔ | **per-leg** (half-winding) voltage, for example 120 V for a 120/240 V unit |
| `s_rating` | number | VA | ✔ | nameplate of the whole unit |
| `r_series_from`, `x_series_from` | number | Ω | | HV star arm $\textcolor{brown}{Z_{1,x}}$, HV ohms |
| `r_series_to`, `x_series_to` | number | Ω | | star arm of LV leg 1 (winding 2) $\textcolor{brown}{Z_{2,x}}$, LV ohms |
| `r_series_to_2`, `x_series_to_2` | number | Ω | | star arm of LV leg 2 (winding 3) $\textcolor{brown}{Z_{3,x}}$, LV ohms; each defaults to its leg-1 value |
| `g_no_load`, `b_no_load` | number | S | | no-load admittance, entirely across leg 1 $(t_1,t_n)$ |
| `no_load_shunt` | object | – | | alternative: `{winding, g, b}` with winding 1 (HV coil), 2 (leg 1) or 3 (leg 2); see [Foundations §4](index.md#4.-Loss-elements) |
| `r_neutral_from`, `x_neutral_from` | number | Ω | | internal grounding of the HV return terminal |
| `r_neutral_to`, `x_neutral_to` | number | Ω | | internal grounding of the center tap |
| `tap`, `tap_min`, `tap_max` | number | – | | HV tap multiplier; free when `tap_min < tap_max` |
| `i_max_from` | number[] | A | | `[HV phase, HV return]` |
| `i_max_to` | number[] | A | | `[t_1, t_n, t_2]` terminal currents |

The leakages are **star arms**, not pairwise short-circuit values. A
three-coil unit has three pairwise short-circuit reactances (HV–leg 1,
HV–leg 2, leg 1–leg 2, written $X_{HL}$, $X_{HT}$, $X_{LT}$ on a common base)
and its general star has three arms:

```math
\textcolor{red}{X_{1}}=\tfrac12(X_{HL}+X_{HT}-X_{LT}),
\qquad
\textcolor{red}{X_{2}}=\tfrac12(X_{HL}+X_{LT}-X_{HT}),
\qquad
\textcolor{red}{X_{3}}=\tfrac12(X_{HT}+X_{LT}-X_{HL}).
```

Each arm is converted to ohms on its own side's base. When the two
half-windings sit symmetrically about the HV coil, $X_{HL}=X_{HT}$ and the two
LV arms are equal; the leg-2 fields can then be omitted. Then

```math
\textcolor{red}{X_{2}}=\textcolor{red}{X_{3}}=\tfrac12 X_{LT},
\qquad
\textcolor{red}{X_{1}}=X_{HL}-\tfrac12 X_{LT},
```

The HV arm can be zero ($X_{LT}=2X_{HL}$ with equal legs) or negative
($X_{LT}>2X_{HL}$), as with loosely coupled, non-interleaved half-windings;
interleaved half-windings are tightly coupled, which makes the LV arms small
and the HV arm large and positive. On the LV coil base the two ports have
the reactance matrix

```math
\begin{bmatrix} X_1/N_0^2+X_2 & X_1/N_0^2\\ X_1/N_0^2 & X_1/N_0^2+X_3 \end{bmatrix},
```

whose eigenvalues are $X_2$ and $X_2+2X_1/N_0^2$ for equal legs. Both must be
nonnegative for a passive inductive leakage model. The matrix becomes singular
when the negative HV arm cancels the two LV arms in parallel. An LV arm is zero
only when the half-windings have no leakage between them. A unit with unequal
legs keeps its own subtype rather than becoming an [`n_winding`](n_winding.md)
unit, so that its ratings, taps and the OPF center-tap equations still apply.
Storing the full
$X_{HL}$ on the HV side with no LV leakage drops the leg-to-leg leakage.

The resistances are the arms' own values. An absent `r_series_to_2` takes the
value of `r_series_to`. The convention of a two-winding pair, where the whole
short-circuit resistance may sit on one side
([Transformers](../transformer.md#Loss-components)), does not carry over: one
value cannot give three arms. HV resistance alone says nothing about the legs,
and `r_series_to_2` alone says nothing about leg 1 or the HV coil. State an
explicit 0 for an arm that is meant to be lossless.

## 2. Input symbols

| Field | Symbol | Notes |
|---|:--:|---|
| `v_nom_from`/`v_nom_to` | $\textcolor{red}{N_0}=\textcolor{red}{U^{\text{nom}}_i}/\textcolor{red}{U^{\text{nom}}_j}$ | HV volts per leg volt |
| `tap` | $\textcolor{red}{\tau_x}$ | $\textcolor{red}{N}=\textcolor{red}{N_0}\textcolor{red}{\tau_x}$ |
| `r/x_series_from` | $\textcolor{brown}{Z_{1,x}}$ | HV star arm |
| `r/x_series_to` | $\textcolor{brown}{Z_{2,x}}$ | leg-1 LV star arm |
| `r/x_series_to_2` | $\textcolor{brown}{Z_{3,x}}$ | leg-2 LV star arm, $\textcolor{brown}{Z_{2,x}}$ when absent |
| `g/b_no_load` | $\textcolor{brown}{Y_{0,x}}$ | across leg 1 |
| `r/x_neutral_from` | $\textcolor{brown}{y^{\text{n}}_{x,\text{fr}}}$ | $1/(R+\textcolor{brown}{j}X)$; zero when absent; $R=X=0$ is a solid ground |
| `r/x_neutral_to` | $\textcolor{brown}{y^{\text{n}}_{x,\text{to}}}$ | $1/(R+\textcolor{brown}{j}X)$; zero when absent; $R=X=0$ is a solid ground |
| `s_rating` | $\textcolor{red}{S^{\max}_x}$ | |

## 3. Variables

Three coils on one leg, with the voltages

```math
\textcolor{blue}{U^{\text{hv}}_x}=\textcolor{blue}{U_{i,t_{ph}}}-\textcolor{blue}{U_{i,t_n}},
\qquad
\textcolor{blue}{u_{1,x}}=\textcolor{blue}{U_{j,t_1}}-\textcolor{blue}{U_{j,t_n}},
\qquad
\textcolor{blue}{u_{2,x}}=\textcolor{blue}{U_{j,t_n}}-\textcolor{blue}{U_{j,t_2}} .
```

Winding 3 is **dotted at the center tap**, so its coil voltage runs from $t_n$
to $t_2$. With this orientation the two leg voltages add:
$\textcolor{blue}{U_{j,t_1}}-\textcolor{blue}{U_{j,t_2}}=\textcolor{blue}{u_{1,x}}+\textcolor{blue}{u_{2,x}}$.
Reversing it makes the two legs equal and opposite, which is the classic
sign error in split-phase models.

Currents (all into the element): the HV coil current $\textcolor{blue}{I_{s,x}}$
at $t_{ph}$; the leg-1 series current $\textcolor{blue}{J_{1,x}}$; and the LV
terminal currents $\textcolor{blue}{I_{1,x}}$, $\textcolor{blue}{I_{n,x}}$,
$\textcolor{blue}{I_{2,x}}$ at $t_1$, $t_n$, $t_2$.

## 4. Equality constraints

### Coils and core

All three coils share one leg variable. With the HV coil tapped,

```math
\textcolor{blue}{U^{\text{hv}}_x}-\textcolor{red}{\tau_x}^2\textcolor{brown}{Z_{1,x}}\textcolor{blue}{I_{s,x}}
=\textcolor{red}{N}\bigl(\textcolor{blue}{u_{1,x}}-\textcolor{brown}{Z_{2,x}}\textcolor{blue}{J_{1,x}}\bigr)
=\textcolor{red}{N}\bigl(\textcolor{blue}{u_{2,x}}+\textcolor{brown}{Z_{3,x}}\textcolor{blue}{I_{2,x}}\bigr),
```

and the ampere-turns on the core balance:

```math
\textcolor{red}{N}\,\textcolor{blue}{I_{s,x}}+\textcolor{blue}{J_{1,x}}-\textcolor{blue}{I_{2,x}}=0 .
```

The winding-3 coil current into its dotted end is $-\textcolor{blue}{I_{2,x}}$,
which is where the signs on the leg-2 terms come from.

### Eliminated form

Eliminating the leg variable leaves one voltage equation per LV leg:

```math
\textcolor{blue}{U^{\text{hv}}_x}-\textcolor{red}{N}\,\textcolor{blue}{u_{1,x}}
=\textcolor{red}{\tau_x}^2\textcolor{brown}{Z_{1,x}}\,\textcolor{blue}{I_{s,x}}-\textcolor{red}{N}\,\textcolor{brown}{Z_{2,x}}\,\textcolor{blue}{J_{1,x}},
\qquad
\textcolor{blue}{U^{\text{hv}}_x}-\textcolor{red}{N}\,\textcolor{blue}{u_{2,x}}
=\textcolor{red}{\tau_x}^2\textcolor{brown}{Z_{1,x}}\,\textcolor{blue}{I_{s,x}}+\textcolor{red}{N}\,\textcolor{brown}{Z_{3,x}}\,\textcolor{blue}{I_{2,x}} .
```

For a variable tap, substitute
$\textcolor{red}{N}\textcolor{blue}{I_{s,x}}=\textcolor{blue}{I_{2,x}}-\textcolor{blue}{J_{1,x}}$
in the $\textcolor{brown}{Z_{1,x}}$ term, which keeps every product quadratic.

### Terminal currents

On the HV side the coil current enters at $t_{ph}$ and returns at $t_n$, where
the optional grounding branch adds its current:

```math
\textcolor{blue}{I_{x,i,t_{ph}}}=\textcolor{blue}{I_{s,x}},\qquad
\textcolor{blue}{I_{x,i,t_n}}=-\textcolor{blue}{I_{s,x}}+\textcolor{brown}{y^{\text{n}}_{x,\text{fr}}}\,\textcolor{blue}{U_{i,t_n}} .
```

On the LV side, $\textcolor{blue}{I_{1,x}}$, $\textcolor{blue}{I_{n,x}}$ and
$\textcolor{blue}{I_{2,x}}$ are the currents of the **coils and the excitation**
at the three terminals:

```math
\textcolor{blue}{I_{1,x}}=\textcolor{blue}{J_{1,x}}+\textcolor{brown}{Y_{0,x}}\textcolor{blue}{u_{1,x}},
\qquad
\textcolor{blue}{I_{n,x}}+\textcolor{blue}{I_{1,x}}+\textcolor{blue}{I_{2,x}}=0 ,
```

and the terminal currents that enter Kirchhoff's current law are

```math
\textcolor{blue}{I_{x,j,t_1}}=\textcolor{blue}{I_{1,x}},\qquad
\textcolor{blue}{I_{x,j,t_2}}=\textcolor{blue}{I_{2,x}},\qquad
\textcolor{blue}{I_{x,j,t_n}}=\textcolor{blue}{I_{n,x}}+\textcolor{brown}{y^{\text{n}}_{x,\text{to}}}\,\textcolor{blue}{U_{j,t_n}} .
```

The excitation current enters at $t_1$ and returns through the center tap.
The current $\textcolor{blue}{I_{n,x}}$ is the leg imbalance. The grounding current is kept
out of $\textcolor{blue}{I_{n,x}}$, so with an internal grounding branch the
three LV terminal currents no longer sum to zero: the difference flows to
earth. Without `r/x_neutral_to`, whether the center tap is earthed is a
property of the bus.

### Why the legs are coupled

The leg voltages differ only through the LV arms:
$\textcolor{red}{N}(\textcolor{blue}{u_{1,x}}-\textcolor{blue}{u_{2,x}})=\textcolor{red}{N}(\textcolor{brown}{Z_{2,x}}\textcolor{blue}{J_{1,x}}+\textcolor{brown}{Z_{3,x}}\textcolor{blue}{I_{2,x}})$.
Both legs share the HV drop $\textcolor{red}{\tau_x}^2\textcolor{brown}{Z_{1,x}}\textcolor{blue}{I_{s,x}}$,
and $\textcolor{blue}{I_{s,x}}$ carries the load of **both** legs. A model that
gives each leg its own two-winding transformer charges each leg only for its own
current and spreads the leg voltages apart under unbalanced load.

### Lossless limit

The table assumes equal legs, $\textcolor{brown}{Z_{3,x}}=\textcolor{brown}{Z_{2,x}}$.
With unequal legs, a rigid voltage relation needs two zero arms: the HV arm
and one leg fix that leg's voltage to $\textcolor{blue}{U^{\text{hv}}_x}/\textcolor{red}{N}$,
and two zero legs give $\textcolor{blue}{u_{1,x}}=\textcolor{blue}{u_{2,x}}$.
The star is singular when
$\textcolor{red}{\tau_x}^2\textcolor{brown}{Z_{1,x}}(\textcolor{brown}{Z_{2,x}}+\textcolor{brown}{Z_{3,x}})/\textcolor{red}{N}^2+\textcolor{brown}{Z_{2,x}}\textcolor{brown}{Z_{3,x}}=0$.
Its rigid relation then has complex coefficients, and the OPF builder refuses
an exactly cancelling unit with unequal legs.

| Data | Result |
|---|---|
| $\textcolor{brown}{Z_{1,x}}=0$ | no shared HV drop: each leg voltage depends only on its own arm current, $\textcolor{red}{N}\textcolor{blue}{u_{1,x}}=\textcolor{blue}{U^{\text{hv}}_x}+\textcolor{red}{N}\textcolor{brown}{Z_{2,x}}\textcolor{blue}{J_{1,x}}$ |
| $\textcolor{brown}{Z_{2,x}}=0$ | the half-windings are ideally coupled to each other: $\textcolor{blue}{u_{1,x}}=\textcolor{blue}{u_{2,x}}$ under any load, although the HV arm still drops voltage. There is no admittance form even with $\textcolor{brown}{Z_{1,x}}\neq0$ |
| both zero | ideal: $\textcolor{blue}{U^{\text{hv}}_x}=\textcolor{red}{N}\textcolor{blue}{u_{1,x}}=\textcolor{red}{N}\textcolor{blue}{u_{2,x}}$ |
| $\textcolor{red}{\tau_x}^2\textcolor{brown}{Z_{1,x}}/\textcolor{red}{N}^2+\textcolor{brown}{Z_{2,x}}/2=0$ | the full secondary is rigidly coupled to the HV coil: $\textcolor{blue}{u_{1,x}}+\textcolor{blue}{u_{2,x}}=2\textcolor{blue}{U^{\text{hv}}_x}/\textcolor{red}{N}$. No admittance form, although both arms are nonzero |
| $\textcolor{brown}{Y_{0,x}}=0$ | $\textcolor{blue}{I_{1,x}}=\textcolor{blue}{J_{1,x}}$ |

The singular-star row describes a **negative** HV arm that cancels the two LV arms in
parallel, so the short-circuit impedance from the HV coil to the two legs in
parallel is zero. Adding the two leg equations and using the ampere-turn
balance gives
$\textcolor{red}{N}(\textcolor{blue}{u_{1,x}}+\textcolor{blue}{u_{2,x}})-2\textcolor{blue}{U^{\text{hv}}_x}
=-2\bigl(\textcolor{red}{\tau_x}^2\textcolor{brown}{Z_{1,x}}+\textcolor{red}{N}^2\textcolor{brown}{Z_{2,x}}/2\bigr)\textcolor{blue}{I_{s,x}}$,
which is zero at this boundary whatever the load. It is passive data: with
$\textcolor{red}{N_0}=2$, $\textcolor{brown}{Z_{1,x}}=-2\textcolor{brown}{j}\ \Omega$
and $\textcolor{brown}{Z_{2,x}}=\textcolor{brown}{j}\ \Omega$, the pairwise
reactances on the LV base are $(0.5,\,0.5,\,2)\ \Omega$, exactly on the
realizability boundary of [`n_winding`](n_winding.md#4.-Equality-constraints).
The current–voltage equations above stay finite there; an admittance built by
inverting the star does not exist.

An exactly zero arm is legitimate data. The value $X_{LT}=2X_{HL}$ gives
$\textcolor{red}{X_{1}}=0$ with nonzero LV arms. An arm $\textcolor{red}{X_{2}}=0$
needs $X_{LT}=0$, half-windings with no leakage between them; it also arises
when a data set records only $X_{HL}$ and places it on the HV side.

## 5. Inequality constraints

### Engineering bounds

Current-magnitude circles on the HV coil current (both entries of `i_max_from`
cap the same physical current, at $t_{ph}$ and at its return) and on the three
LV currents, excitation included and internal grounding current excluded:

```math
\textcolor{blue}{I_{s,x}}\,\textcolor{blue}{I_{s,x}}^{*}\le(\textcolor{red}{I^{\max}_{x,\text{fr},m}})^2\ (m=1,2),
\qquad
\textcolor{blue}{I_{k,x}}\,\textcolor{blue}{I_{k,x}}^{*}\le(\textcolor{red}{I^{\max}_{x,\text{to},k}})^2\ (k\in\{1,n,2\}).
```

Nameplate on the HV coil:

```math
\bigl|\textcolor{blue}{U^{\text{hv}}_x}\,\textcolor{blue}{I_{s,x}}^{*}\bigr|\le\textcolor{red}{S^{\max}_x}.
```

Each half winding carries half the nameplate (IEEE C57.12.00-2021 Table 7):

```math
\bigl|\textcolor{blue}{u_{1,x}}\,\textcolor{blue}{I_{1,x}}^{*}\bigr|\le\tfrac12\textcolor{red}{S^{\max}_x},
\qquad
\bigl|\textcolor{blue}{u_{2,x}}\,\textcolor{blue}{I_{2,x}}^{*}\bigr|\le\tfrac12\textcolor{red}{S^{\max}_x}.
```

### Cartesian variable bounds

Optional boxes on the real and imaginary parts of the rated current variables,
implied by the circles above.

## Implementation in BMOPFTools

`_add_center_tap_transformer!` has two equivalent stamps. With a fixed tap,
both arms nonzero and a star whose arm admittances do not sum to (nearly) zero,
it stamps the 5×5 primitive admittance built from the same star, which matches
OpenDSS's `Yprim` to machine precision. A free tap, either arm equal to zero,
or a singular or numerically ill-conditioned star switches to the
eliminated form above, which needs no inversion. Both stamps expose the same
terminal-current variables, so ratings and results do not depend on the path
taken. At a fixed tap the exact voltage relations of the lossless table (both
arms zero, the LV arm zero, the singular star) are registered with the
ideal-loop check, so such units in parallel raise `E.INT.IDEAL_LOOP`. The
singular star is registered only when the input values cancel exactly as
written in decimal; a star that is merely close to singular takes the
eliminated form and is not reported (see
[Lossless and degenerate cases](edge_cases.md#Implementation-in-BMOPFTools)).

The primitive folds the `g/b_no_load` admittance, undivided, across leg 1
$(t_1,t_n)$. In the eliminated form the leg-1 variable is the terminal current
$\textcolor{blue}{I_{1,x}}$, and the rows subtract
$\textcolor{brown}{Y_{0,x}}\textcolor{blue}{u_{1,x}}$ to recover
$\textcolor{blue}{J_{1,x}}$; a `model_hook!` that needs the coil current must
do the same. The HV return variable is pinned to minus the phase current. For
a variable tap the rows replace $\textcolor{red}{N}\textcolor{blue}{I_{s,x}}$
by $\textcolor{blue}{I_{2,x}}-\textcolor{blue}{J_{1,x}}$, as above.

With winding-local power bases (`OpfScaling(...; power_bases=...)`), the
ampere-turn balance in model coordinates reads
$\textcolor{red}{N}\,(\textcolor{red}{S_{\text{hv}}}/\textcolor{red}{S_{\text{lv}}})\,\textcolor{blue}{I_{s,x}}+\textcolor{blue}{J_{1,x}}-\textcolor{blue}{I_{2,x}}=0$,
with $\textcolor{red}{S_{\text{hv}}}$ and $\textcolor{red}{S_{\text{lv}}}$ the
two zones' power bases. For the fixed primitive the builder assembles a
reciprocal primitive on the HV power base, then transforms the three LV current
rows to the LV base. The normalized matrix is therefore generally
nonsymmetric; transforming it back to SI recovers the reciprocal physical
primitive.

An absent `r_series_from` or `r_series_to` is read as 0 Ω. `analyze` checks
each arm and reports an unstated one as `W.DOM.XFMR_RESISTANCE_ABSENT`, with
the arm's winding number (1 HV, 2 leg 1, 3 leg 2). Leg 2 is unstated only when
`r_series_to` and `r_series_to_2` are both absent.

[`from_dss`](@ref) writes the star arms from OpenDSS's `XHL`, `XHT` and `XLT`
with the conversion of §1, each arm in ohms on its own side's base, and
normalizes the no-load shunt to the placement above.
