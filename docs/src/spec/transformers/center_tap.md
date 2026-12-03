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

| Field | Description |
|---|---|
| `terminal_map_from` | `[t_ph, t_n]`: HV phase and HV return terminal |
| `terminal_map_to` | `[t_1, t_n, t_2]`: leg 1, center tap, leg 2 (in this order) |
| `v_nom_from` | HV coil voltage |
| `v_nom_to` | **per-leg** (half-winding) voltage, for example 120 V for a 120/240 V unit |
| `r/x_series_from` | HV coil leakage $\textcolor{brown}{Z_{1,x}}$, HV ohms |
| `r/x_series_to` | leakage of **each** LV half-winding $\textcolor{brown}{Z_{2,x}}$, LV ohms |
| `g/b_no_load` | no-load admittance, entirely across leg 1 $(t_1,t_n)$ |
| `r/x_neutral_from`, `r/x_neutral_to` | grounding of the HV return / of the center tap |
| `tap`, `tap_min`, `tap_max` | HV tap multiplier |
| `i_max_from` | `[HV phase, HV return]` |
| `i_max_to` | `[t_1, t_n, t_2]` terminal currents |

The leakages are **star arms**, not pairwise short-circuit values. From the
three pairwise reactances of a three-winding test (HV–leg 1, HV–leg 2,
leg 1–leg 2, written $X_{HL}$, $X_{HT}$, $X_{LT}$ on a common base), the
symmetric star is

```math
\textcolor{red}{X_{1}}=\tfrac12(X_{HL}+X_{HT}-X_{LT}),
\qquad
\textcolor{red}{X_{2}}=\tfrac12(X_{HL}+X_{LT}-X_{HT}),
```

each then converted to ohms on its own side's base. Storing the full $X_{HL}$ on
the HV side with no LV leakage drops the leg-to-leg leakage.

## 2. Input symbols

| Field | Symbol | Notes |
|---|:--:|---|
| `v_nom_from`/`v_nom_to` | $\textcolor{red}{N_0}=\textcolor{red}{U^{\text{nom}}_i}/\textcolor{red}{U^{\text{nom}}_j}$ | HV volts per leg volt |
| `tap` | $\textcolor{red}{\tau_x}$ | $\textcolor{red}{N}=\textcolor{red}{N_0}\textcolor{red}{\tau_x}$ |
| `r/x_series_from` | $\textcolor{brown}{Z_{1,x}}$ | HV star arm |
| `r/x_series_to` | $\textcolor{brown}{Z_{2,x}}$ | each LV star arm |
| `g/b_no_load` | $\textcolor{brown}{Y_{0,x}}$ | across leg 1 |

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
=\textcolor{red}{N}\bigl(\textcolor{blue}{u_{2,x}}+\textcolor{brown}{Z_{2,x}}\textcolor{blue}{I_{2,x}}\bigr),
```

```math
\textcolor{red}{N}\,\textcolor{blue}{I_{s,x}}+\textcolor{blue}{J_{1,x}}-\textcolor{blue}{I_{2,x}}=0 .
```

The winding-3 coil current into its dotted end is $-\textcolor{blue}{I_{2,x}}$,
which is where the signs on the leg-2 terms come from.

### Eliminated form

```math
\textcolor{blue}{U^{\text{hv}}_x}-\textcolor{red}{N}\,\textcolor{blue}{u_{1,x}}
=\textcolor{red}{\tau_x}^2\textcolor{brown}{Z_{1,x}}\,\textcolor{blue}{I_{s,x}}-\textcolor{red}{N}\,\textcolor{brown}{Z_{2,x}}\,\textcolor{blue}{J_{1,x}},
\qquad
\textcolor{blue}{U^{\text{hv}}_x}-\textcolor{red}{N}\,\textcolor{blue}{u_{2,x}}
=\textcolor{red}{\tau_x}^2\textcolor{brown}{Z_{1,x}}\,\textcolor{blue}{I_{s,x}}+\textcolor{red}{N}\,\textcolor{brown}{Z_{2,x}}\,\textcolor{blue}{I_{2,x}} .
```

For a variable tap, substitute
$\textcolor{red}{N}\textcolor{blue}{I_{s,x}}=\textcolor{blue}{I_{2,x}}-\textcolor{blue}{J_{1,x}}$
in the $\textcolor{brown}{Z_{1,x}}$ term, which keeps every product quadratic.

### Terminal currents

```math
\textcolor{blue}{I_{x,i,t_{ph}}}=\textcolor{blue}{I_{s,x}},\qquad
\textcolor{blue}{I_{x,i,t_n}}=-\textcolor{blue}{I_{s,x}},
\qquad
\textcolor{blue}{I_{1,x}}=\textcolor{blue}{J_{1,x}}+\textcolor{brown}{Y_{0,x}}\textcolor{blue}{u_{1,x}},
\qquad
\textcolor{blue}{I_{n,x}}+\textcolor{blue}{I_{1,x}}+\textcolor{blue}{I_{2,x}}=0 .
```

The excitation current enters at $t_1$ and returns through the center tap. The
center-tap current is the leg imbalance; whether the center tap is earthed is a
property of the bus or of `r/x_neutral_to`, not of the coils.

### Why the legs are coupled

The leg voltages differ only through the LV arms:
$\textcolor{red}{N}(\textcolor{blue}{u_{1,x}}-\textcolor{blue}{u_{2,x}})=\textcolor{red}{N}\textcolor{brown}{Z_{2,x}}(\textcolor{blue}{J_{1,x}}+\textcolor{blue}{I_{2,x}})$.
Both legs share the HV drop $\textcolor{red}{\tau_x}^2\textcolor{brown}{Z_{1,x}}\textcolor{blue}{I_{s,x}}$,
and $\textcolor{blue}{I_{s,x}}$ carries the load of **both** legs. A model that
gives each leg its own two-winding transformer charges each leg only for its own
current and spreads the leg voltages apart under unbalanced load.

### Lossless limit

| Data | Result |
|---|---|
| $\textcolor{brown}{Z_{1,x}}=0$ | no shared HV drop: each leg voltage depends only on its own arm current, $\textcolor{red}{N}\textcolor{blue}{u_{1,x}}=\textcolor{blue}{U^{\text{hv}}_x}+\textcolor{red}{N}\textcolor{brown}{Z_{2,x}}\textcolor{blue}{J_{1,x}}$ |
| $\textcolor{brown}{Z_{2,x}}=0$ | the half-windings are ideally coupled to each other: $\textcolor{blue}{u_{1,x}}=\textcolor{blue}{u_{2,x}}$ under any load, although the HV arm still drops voltage. There is no admittance form even with $\textcolor{brown}{Z_{1,x}}\neq0$ |
| both zero | ideal: $\textcolor{blue}{U^{\text{hv}}_x}=\textcolor{red}{N}\textcolor{blue}{u_{1,x}}=\textcolor{red}{N}\textcolor{blue}{u_{2,x}}$ |
| $\textcolor{brown}{Y_{0,x}}=0$ | $\textcolor{blue}{I_{1,x}}=\textcolor{blue}{J_{1,x}}$ |

An exactly zero LV arm is legitimate data: a test set with
$X_{HT}=X_{HL}+X_{LT}$ gives $\textcolor{red}{X_{2}}=0$.

## 5. Inequality constraints

- `i_max_from[1]` caps $|\textcolor{blue}{I_{s,x}}|$; `i_max_from[2]` caps the HV
  return, which is the same physical current.
- `i_max_to[1:3]` cap the terminal currents $\textcolor{blue}{I_{1,x}}$,
  $\textcolor{blue}{I_{n,x}}$, $\textcolor{blue}{I_{2,x}}$, excitation included.
- Nameplate on the HV coil: $|\textcolor{blue}{U^{\text{hv}}_x}\textcolor{blue}{I_{s,x}}^{*}|\le\textcolor{red}{S^{\max}_x}$.

## Implementation in BMOPFTools

`_add_center_tap_transformer!` has two equivalent stamps. With a fixed tap and
both arms nonzero it stamps the 5×5 primitive admittance built from the same
star, which matches OpenDSS's `Yprim` to machine precision. A free tap, or
either arm equal to zero, switches to the eliminated form above, which needs no
inversion. Both stamps expose the same terminal-current variables, so ratings
and results do not depend on the path taken.
