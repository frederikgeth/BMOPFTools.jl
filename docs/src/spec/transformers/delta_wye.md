# Delta–wye transformer (`delta_wye`)

A three-phase two-winding transformer with the **delta winding on the from
side** and the **wye winding on the to side**: the usual distribution
substation or service transformer (Dyn). It mirrors [`wye_delta`](wye_delta.md);
this page states the full model and marks where it differs.

![Delta–wye connection on three core legs: delta coil k spans delta terminals (k, k−1). The wye winding is drawn on the left as in the wye–delta figure.](assets/delta_wye.svg)

## 1. Data model

An entry under `transformer.delta_wye`. The fields are those of `wye_delta`
with the sides swapped:

| Field | Type | Unit | Req. | Description |
|---|---|:--:|:--:|---|
| `bus_from`, `bus_to` | string | – | ✔ | delta bus $i$, wye bus $j$ |
| `terminal_map_from` | string[] | – | ✔ | delta: three phases |
| `terminal_map_to` | string[] | – | ✔ | wye: three phases, then optionally the neutral |
| `v_nom_from`, `v_nom_to` | number | V | ✔ | nominal **phase-to-phase** voltages |
| `s_rating` | number | VA | ✔ | nameplate of the three-phase unit |
| `r_series_from`, `x_series_from` | number | Ω | | delta leakage, delta-side **per-phase equivalent** ohms |
| `r_series_to`, `x_series_to` | number | Ω | | wye-coil leakage, wye-side ohms |
| `r_series`, `x_series` | number | Ω | | legacy lumped leakage, read as the wye coil's (`r/x_series_to`) with zero delta leakage |
| `g_no_load`, `b_no_load` | number | S | | no-load admittance: the sum over the three wye coils, each carrying one third, at phase-to-neutral voltage |
| `no_load_shunt` | object | – | | alternative: `{winding, g, b}`, per coil of winding 1 (delta) or 2 (wye); see [Foundations §4](index.md#4.-Loss-elements) |
| `r_neutral_to`, `x_neutral_to` | number | Ω | | internal grounding of the wye neutral (not permitted on the delta side); an explicit zero is a solid ground |
| `tap`, `tap_min`, `tap_max` | number | – | | tap multiplier on the **delta** (from) winding; free when `tap_min < tap_max` |
| `i_max_from`, `i_max_to` | number[] | A | | limits indexed by terminal-map position |

Phase $k$ of the delta map pairs with phase $k$ of the wye map on the same leg.

## 2. Input symbols

| Field | Symbol | Notes |
|---|:--:|---|
| `v_nom_from`/`v_nom_to` | $\textcolor{red}{N_0}=\textcolor{red}{U^{\text{nom}}_i}/\textcolor{red}{U^{\text{nom}}_j}$ | phase-to-phase ratio |
| | $\textcolor{red}{n^{\text{eff}}_0}=\sqrt3\,\textcolor{red}{N_0}$ | delta coil volts per wye coil volt |
| `tap` | $\textcolor{red}{\tau_x}$ | $\textcolor{red}{n^{\text{eff}}}=\textcolor{red}{n^{\text{eff}}_0}\,\textcolor{red}{\tau_x}$ |
| `r/x_series_from` | $\textcolor{brown}{Z^{\text{d}}_x}$ | per-phase equivalent; a delta coil carries $3\textcolor{brown}{Z^{\text{d}}_x}$ |
| `r/x_series_to` | $\textcolor{brown}{Z^{\text{w}}_x}$ | per wye coil |
| `g/b_no_load` | $\textcolor{brown}{Y_{0,x}}$ | sum over the wye coils; each carries $\textcolor{brown}{Y_{0,x}}/3$ |
| `r/x_neutral_to` | $\textcolor{brown}{y^{\text{n}}_x}$ | |
| `s_rating` | $\textcolor{red}{S^{\max}_x}$ | |

## 3. Variables

For each leg $k$: $\textcolor{blue}{J^{\text{d}}_{x,k}}$ and
$\textcolor{blue}{J^{\text{w}}_{x,k}}$ into the dotted ends, and

```math
\textcolor{blue}{V^{\text{d}}_{x,k}}=\textcolor{blue}{U_{i,k}}-\textcolor{blue}{U_{i,k^-}},
\qquad
\textcolor{blue}{V^{\text{w}}_{x,k}}=\textcolor{blue}{U_{j,k}}-\textcolor{blue}{U_{j,n}} .
```

**Difference from `wye_delta`:** the delta coil of leg $k$ spans $(k,k^-)$, the
backward delta (OpenDSS's convention for this connection).

## 4. Equality constraints

### Coils and core

With the delta winding tapped,

```math
\textcolor{blue}{V^{\text{d}}_{x,k}}-3\textcolor{red}{\tau_x}^2\textcolor{brown}{Z^{\text{d}}_x}\textcolor{blue}{J^{\text{d}}_{x,k}}
=\textcolor{red}{n^{\text{eff}}}\bigl(\textcolor{blue}{V^{\text{w}}_{x,k}}-\textcolor{brown}{Z^{\text{w}}_x}\textcolor{blue}{J^{\text{w}}_{x,k}}\bigr),
\qquad
\textcolor{blue}{J^{\text{w}}_{x,k}}+\textcolor{red}{n^{\text{eff}}}\,\textcolor{blue}{J^{\text{d}}_{x,k}}=0 .
```

### Eliminated form

Eliminating the delta coil current leaves one voltage equation per leg, written
on the **wye** coil current:

```math
\textcolor{blue}{U_{i,k}}-\textcolor{blue}{U_{i,k^-}}
=\textcolor{red}{n^{\text{eff}}}\bigl(\textcolor{blue}{U_{j,k}}-\textcolor{blue}{U_{j,n}}\bigr)
-\textcolor{brown}{Z^{\text{eff}}_x}\,\textcolor{blue}{J^{\text{w}}_{x,k}},
\qquad
\textcolor{brown}{Z^{\text{eff}}_x}
=\textcolor{red}{n^{\text{eff}}}\textcolor{brown}{Z^{\text{w}}_x}+\frac{3\textcolor{red}{\tau_x}^2\textcolor{brown}{Z^{\text{d}}_x}}{\textcolor{red}{n^{\text{eff}}}}
=\textcolor{red}{n^{\text{eff}}}\Bigl(\textcolor{brown}{Z^{\text{w}}_x}+\frac{3\textcolor{brown}{Z^{\text{d}}_x}}{(\textcolor{red}{n^{\text{eff}}_0})^2}\Bigr).
```

**Difference from `wye_delta`:** the tapped winding is the delta, so the
effective impedance is linear in $n^{\text{eff}}$ itself; the short-circuit
impedance referred to the untapped wye side is constant.

### Terminal currents

On the delta side each terminal joins two coils:

```math
\textcolor{blue}{I_{x,i,k}}
=\textcolor{blue}{J^{\text{d}}_{x,k}}-\textcolor{blue}{J^{\text{d}}_{x,k^+}}
=-\frac{\textcolor{blue}{J^{\text{w}}_{x,k}}-\textcolor{blue}{J^{\text{w}}_{x,k^+}}}{\textcolor{red}{n^{\text{eff}}}}.
```

On the wye side the no-load shunt and the optional grounding branch add their
currents:

```math
\textcolor{blue}{I_{x,j,k}}=\textcolor{blue}{J^{\text{w}}_{x,k}}+\frac{\textcolor{brown}{Y_{0,x}}}{3}\textcolor{blue}{V^{\text{w}}_{x,k}},
\qquad
\textcolor{blue}{I_{x,j,n}}=-\sum_k\Bigl(\textcolor{blue}{J^{\text{w}}_{x,k}}+\frac{\textcolor{brown}{Y_{0,x}}}{3}\textcolor{blue}{V^{\text{w}}_{x,k}}\Bigr)+\textcolor{brown}{y^{\text{n}}_x}\textcolor{blue}{U_{j,n}} .
```

**Differences from `wye_delta`:** delta terminal $k$ pairs coil $k$ with coil
$k^+$; the no-load shunt is three phase-to-neutral branches on the wye
(phase-to-ground when the wye map has no neutral).

### Consequences

- **Zero sequence.** The delta (from) terminal currents sum to zero; a
  zero-sequence load current on the grounded wye circulates in the delta and
  does not reach the from bus.
- **Phase shift.** The **ideal transformation** displaces a positive-sequence
  set by 30°, the wye-side phase voltages lagging the delta-side ones, because
  $\textcolor{blue}{U_{i,k}}-\textcolor{blue}{U_{i,k^-}}=\sqrt3\,\textcolor{blue}{U_{i,k}}\angle{-30°}$.
  Both `wye_delta` and `delta_wye` therefore make the to side lag by 30° for
  positive sequence (lead for negative sequence). Under load the leakage drop
  adds its own angle to the terminal voltages.

### Lossless limit

| Data | Result |
|---|---|
| $\textcolor{brown}{Z^{\text{d}}_x}=0$ | all leakage on the wye coils |
| both leakages zero | ideal: $\textcolor{blue}{U_{i,k}}-\textcolor{blue}{U_{i,k^-}}=\textcolor{red}{n^{\text{eff}}}\textcolor{blue}{V^{\text{w}}_{x,k}}$ |
| $\textcolor{brown}{Y_{0,x}}=0$ | wye terminal current equals the wye coil current |

As for `wye_delta`, the delta voltages fix only phase-to-phase differences; the
from bus needs a ground reference elsewhere (normally the source).

## 5. Inequality constraints

### Engineering bounds

`i_max_from` and `i_max_to` are indexed by terminal-map position. On the delta
side they cap the **line** currents; on the wye side the coil currents, without
excitation, and, when the map lists a neutral, the coil return
$\textcolor{blue}{I^{\text{ret}}_{x,n}}=-\sum_k\textcolor{blue}{J^{\text{w}}_{x,k}}$
(without excitation or internal grounding current):

```math
\textcolor{blue}{I_{x,i,k}}\,\textcolor{blue}{I_{x,i,k}}^{*}\le(\textcolor{red}{I^{\max}_{x,\text{fr},k}})^2,
\qquad
\textcolor{blue}{J^{\text{w}}_{x,k}}\,\textcolor{blue}{J^{\text{w}}_{x,k}}^{*}\le(\textcolor{red}{I^{\max}_{x,\text{to},k}})^2,
\qquad
\textcolor{blue}{I^{\text{ret}}_{x,n}}\,\textcolor{blue}{I^{\text{ret}}_{x,n}}^{*}\le(\textcolor{red}{I^{\max}_{x,\text{to},n}})^2 .
```

Nameplate share on each wye coil:

```math
\bigl|\textcolor{blue}{V^{\text{w}}_{x,k}}\,\textcolor{blue}{J^{\text{w}}_{x,k}}^{*}\bigr|\le\textcolor{red}{S^{\max}_x}/3 .
```

### Cartesian variable bounds

Optional boxes on the real and imaginary parts of the rated current variables,
implied by the circles above.

## Implementation in BMOPFTools

`_add_yd_transformer!` with `wye_is_from = false`. The wye-side excitation is
added to KCL outside the wye current variables, so the wye `i_max` entries cap
the bare coil currents. The free-tap variables, the migration of a lumped
`r_series`/`x_series` and the power-base factors are as for
[`wye_delta`](wye_delta.md#Implementation-in-BMOPFTools), with the delta current
row pairing coil $k$ with coil $k^+$.
