# Delta–wye transformer (`delta_wye`)

A three-phase two-winding transformer with the **delta winding on the from
side** and the **wye winding on the to side**: the usual distribution
substation or service transformer (Dyn). It mirrors [`wye_delta`](wye_delta.md);
this page states the full model and marks where it differs.

![Delta–wye connection on three core legs: delta coil k spans delta terminals (k, k−1). The wye winding is drawn on the left as in the wye–delta figure.](assets/delta_wye.svg)

## 1. Data model

An entry under `transformer.delta_wye`. The fields are those of `wye_delta`
with the sides swapped:

| Field | Description |
|---|---|
| `bus_from`, `terminal_map_from` | delta bus $i$; three phases |
| `bus_to`, `terminal_map_to` | wye bus $j$; three phases, then optionally the neutral |
| `v_nom_from`, `v_nom_to` | nominal **phase-to-phase** voltages |
| `r/x_series_from` | delta leakage, delta-side **per-phase equivalent** ohms |
| `r/x_series_to` | wye-coil leakage, wye-side ohms |
| `r_series`, `x_series` | legacy lumped leakage, read as the wye coil's (`r/x_series_to`) |
| `g_no_load`, `b_no_load` | total no-load admittance, split over the three wye coils |
| `r_neutral_to`, `x_neutral_to` | internal grounding of the wye neutral (delta side: rejected) |
| `tap`, `tap_min`, `tap_max` | tap multiplier on the **delta** (from) winding |
| `i_max_from`, `i_max_to` | limits indexed by terminal-map position |

## 2. Input symbols

| Field | Symbol | Notes |
|---|:--:|---|
| `v_nom_from`/`v_nom_to` | $\textcolor{red}{N_0}=\textcolor{red}{U^{\text{nom}}_i}/\textcolor{red}{U^{\text{nom}}_j}$ | phase-to-phase ratio |
| | $\textcolor{red}{n^{\text{eff}}_0}=\sqrt3\,\textcolor{red}{N_0}$ | delta coil volts per wye coil volt |
| `tap` | $\textcolor{red}{\tau_x}$ | $\textcolor{red}{n^{\text{eff}}}=\textcolor{red}{n^{\text{eff}}_0}\,\textcolor{red}{\tau_x}$ |
| `r/x_series_from` | $\textcolor{brown}{Z^{\text{d}}_x}$ | per-phase equivalent; a delta coil carries $3\textcolor{brown}{Z^{\text{d}}_x}$ |
| `r/x_series_to` | $\textcolor{brown}{Z^{\text{w}}_x}$ | per wye coil |
| `g/b_no_load` | $\textcolor{brown}{Y_{0,x}}$ | total |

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

```math
\textcolor{blue}{I_{x,i,k}}
=\textcolor{blue}{J^{\text{d}}_{x,k}}-\textcolor{blue}{J^{\text{d}}_{x,k^+}}
=-\frac{\textcolor{blue}{J^{\text{w}}_{x,k}}-\textcolor{blue}{J^{\text{w}}_{x,k^+}}}{\textcolor{red}{n^{\text{eff}}}},
```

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
- **Phase shift.** For a positive-sequence set the equations give wye-side phase
  voltages that lag the delta-side ones by 30°, because
  $\textcolor{blue}{U_{i,k}}-\textcolor{blue}{U_{i,k^-}}=\sqrt3\,\textcolor{blue}{U_{i,k}}\angle{-30°}$.
  Both `wye_delta` and `delta_wye` therefore make the to side lag by 30°.

### Lossless limit

| Data | Result |
|---|---|
| $\textcolor{brown}{Z^{\text{d}}_x}=0$ | all leakage on the wye coils |
| both leakages zero | ideal: $\textcolor{blue}{U_{i,k}}-\textcolor{blue}{U_{i,k^-}}=\textcolor{red}{n^{\text{eff}}}\textcolor{blue}{V^{\text{w}}_{x,k}}$ |
| $\textcolor{brown}{Y_{0,x}}=0$ | wye terminal current equals the wye coil current |

As for `wye_delta`, the delta voltages fix only phase-to-phase differences; the
from bus needs a ground reference elsewhere (normally the source).

## 5. Inequality constraints

- Delta side, by terminal-map position: the delta **line** currents
  $|\textcolor{blue}{I_{x,i,k}}|$.
- Wye side, by terminal-map position: the wye coil currents
  $|\textcolor{blue}{J^{\text{w}}_{x,k}}|$ (without excitation) and, when present,
  the neutral return.
- Nameplate on each wye coil:
  $|\textcolor{blue}{V^{\text{w}}_{x,k}}\textcolor{blue}{J^{\text{w}}_{x,k}}^{*}|\le\textcolor{red}{S^{\max}_x}/3$.

## Implementation in BMOPFTools

`_add_yd_transformer!` with `wye_is_from = false`. The wye-side excitation is
added to KCL outside the wye current variables, so the wye `i_max` entries cap
the bare coil currents.
