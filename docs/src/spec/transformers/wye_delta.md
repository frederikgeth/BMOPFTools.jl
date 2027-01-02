# Wye–delta transformer (`wye_delta`)

A three-phase two-winding transformer with the **wye winding on the from side**
and the **delta winding on the to side**. Each of the three core legs carries
one wye coil and one delta coil. The mirror-image unit, delta on the from side,
is [`delta_wye`](delta_wye.md); the two pages share their structure and differ
in which delta neighbor a coil spans, which winding is tapped and where the
no-load shunt sits.

![Wye–delta connection on three core legs: delta coil k spans delta terminals (k, k+1).](assets/wye_delta.svg)

## 1. Data model

An entry under `transformer.wye_delta`.

| Field | Type | Unit | Req. | Description |
|---|---|:--:|:--:|---|
| `bus_from`, `bus_to` | string | – | ✔ | wye bus $i$, delta bus $j$ |
| `terminal_map_from` | string[] | – | ✔ | wye: three phases, then optionally the neutral |
| `terminal_map_to` | string[] | – | ✔ | delta: three phases |
| `v_nom_from`, `v_nom_to` | number | V | ✔ | nominal **phase-to-phase** voltages |
| `s_rating` | number | VA | ✔ | nameplate of the three-phase unit |
| `r/x_series_from` | number | Ω | | wye-coil leakage, wye-side ohms |
| `r/x_series_to` | number | Ω | | delta leakage, delta-side **per-phase equivalent** ohms |
| `r_series`, `x_series` | number | Ω | | legacy lumped leakage, read as the wye coil's (`r/x_series_from`) with zero delta leakage |
| `g_no_load`, `b_no_load` | number | S | | no-load admittance: the sum over the three delta coils, each carrying one third, at phase-to-phase voltage |
| `no_load_shunt` | object | – | | alternative: `{winding, g, b}`, per coil of winding 1 (wye) or 2 (delta); see [Foundations §4](index.md#4.-Loss-elements) |
| `r_neutral_from`, `x_neutral_from` | number | Ω | | internal grounding of the wye neutral (not permitted on the delta side) |
| `tap`, `tap_min`, `tap_max` | number | – | | tap multiplier on the wye (from) winding |
| `i_max_from`, `i_max_to` | number[] | A | | limits indexed by terminal-map position |

Phase $k$ of the wye map pairs with phase $k$ of the delta map on the same leg.

## 2. Input symbols

| Field | Symbol | Notes |
|---|:--:|---|
| `v_nom_from`/`v_nom_to` | $\textcolor{red}{N_0}=\textcolor{red}{U^{\text{nom}}_i}/\textcolor{red}{U^{\text{nom}}_j}$ | phase-to-phase ratio |
| | $\textcolor{red}{n^{\text{eff}}_0}=\sqrt3/\textcolor{red}{N_0}$ | delta coil volts per wye coil volt |
| `tap` | $\textcolor{red}{\tau_x}$ | $\textcolor{red}{n^{\text{eff}}}=\textcolor{red}{n^{\text{eff}}_0}/\textcolor{red}{\tau_x}$ |
| `r/x_series_from` | $\textcolor{brown}{Z^{\text{w}}_x}$ | per wye coil |
| `r/x_series_to` | $\textcolor{brown}{Z^{\text{d}}_x}$ | per-phase equivalent; a delta **coil** carries $3\textcolor{brown}{Z^{\text{d}}_x}$ |
| `g/b_no_load` | $\textcolor{brown}{Y_{0,x}}$ | sum over the delta coils; each carries $\textcolor{brown}{Y_{0,x}}/3$ |
| `s_rating` | $\textcolor{red}{S^{\max}_x}$ | |
| `r/x_neutral_from` | $\textcolor{brown}{y^{\text{n}}_x}$ | |

The factor $\sqrt3$ is the ratio of a delta coil's voltage (phase-to-phase) to a
wye coil's (phase-to-neutral) at equal phase-to-phase ratings. The factor 3 on
the delta leakage converts the stored per-phase equivalent ohms to the delta
coil's own, phase-to-phase, base.

## 3. Variables

For each leg $k\in\{1,2,3\}$, with $k^+$ and $k^-$ the next and previous phase
(cyclically): the wye coil current $\textcolor{blue}{J^{\text{w}}_{x,k}}$ and the
delta coil current $\textcolor{blue}{J^{\text{d}}_{x,k}}$, both into their dotted
ends, and the coil voltages

```math
\textcolor{blue}{V^{\text{w}}_{x,k}}=\textcolor{blue}{U_{i,k}}-\textcolor{blue}{U_{i,n}},
\qquad
\textcolor{blue}{V^{\text{d}}_{x,k}}=\textcolor{blue}{U_{j,k}}-\textcolor{blue}{U_{j,k^+}} .
```

If the wye map lists no neutral, $\textcolor{blue}{U_{i,n}}=0$: each wye coil
returns to ground, so the star point is solidly grounded.

## 4. Equality constraints

### Coils and core

Each leg has two coils on one ideal core. With the wye winding tapped,

![Per-leg equivalent circuit: wye coil with leakage Z^w, delta coil with coil-base leakage, no-load shunt across the delta coil terminals.](assets/yd_leg.svg)

```math
\textcolor{blue}{V^{\text{d}}_{x,k}}-3\textcolor{brown}{Z^{\text{d}}_x}\textcolor{blue}{J^{\text{d}}_{x,k}}
=\textcolor{red}{n^{\text{eff}}}\bigl(\textcolor{blue}{V^{\text{w}}_{x,k}}-\textcolor{red}{\tau_x}^2\textcolor{brown}{Z^{\text{w}}_x}\textcolor{blue}{J^{\text{w}}_{x,k}}\bigr),
\qquad
\textcolor{blue}{J^{\text{w}}_{x,k}}+\textcolor{red}{n^{\text{eff}}}\,\textcolor{blue}{J^{\text{d}}_{x,k}}=0 .
```

### Eliminated form

Using $\textcolor{blue}{J^{\text{d}}_{x,k}}=-\textcolor{blue}{J^{\text{w}}_{x,k}}/\textcolor{red}{n^{\text{eff}}}$,
one voltage equation per leg, written on the **wye** coil current:

```math
\textcolor{blue}{U_{j,k}}-\textcolor{blue}{U_{j,k^+}}
=\textcolor{red}{n^{\text{eff}}}\bigl(\textcolor{blue}{U_{i,k}}-\textcolor{blue}{U_{i,n}}\bigr)
-\textcolor{brown}{Z^{\text{eff}}_x}\,\textcolor{blue}{J^{\text{w}}_{x,k}},
\qquad
\textcolor{brown}{Z^{\text{eff}}_x}
=\textcolor{red}{n^{\text{eff}}}\textcolor{red}{\tau_x}^2\textcolor{brown}{Z^{\text{w}}_x}+\frac{3\textcolor{brown}{Z^{\text{d}}_x}}{\textcolor{red}{n^{\text{eff}}}}
=\frac{(\textcolor{red}{n^{\text{eff}}_0})^2\textcolor{brown}{Z^{\text{w}}_x}+3\textcolor{brown}{Z^{\text{d}}_x}}{\textcolor{red}{n^{\text{eff}}}} .
```

The last form is linear in $1/n^{\text{eff}}$, so a variable tap needs only the
reciprocal $1/n^{\text{eff}}$ as an extra variable, pinned by
$n^{\text{eff}}\cdot(1/n^{\text{eff}})=1$, to keep every product quadratic.

The drop is driven by the wye **coil** current. The delta terminal current is
the difference of two coil currents and must not be used here.

### Terminal currents

On the wye side each terminal carries one coil current, and the neutral carries
their return and the optional grounding current:

```math
\textcolor{blue}{I_{x,i,k}}=\textcolor{blue}{J^{\text{w}}_{x,k}},
\qquad
\textcolor{blue}{I_{x,i,n}}=-\sum_{k}\textcolor{blue}{J^{\text{w}}_{x,k}}+\textcolor{brown}{y^{\text{n}}_x}\textcolor{blue}{U_{i,n}}.
```

On the delta side each terminal joins two coils and their no-load shunts:

```math
\textcolor{blue}{I_{x,j,k}}
=\textcolor{blue}{J^{\text{d}}_{x,k}}-\textcolor{blue}{J^{\text{d}}_{x,k^-}}
+\frac{\textcolor{brown}{Y_{0,x}}}{3}\bigl(\textcolor{blue}{V^{\text{d}}_{x,k}}-\textcolor{blue}{V^{\text{d}}_{x,k^-}}\bigr)
=-\frac{\textcolor{blue}{J^{\text{w}}_{x,k}}-\textcolor{blue}{J^{\text{w}}_{x,k^-}}}{\textcolor{red}{n^{\text{eff}}}}
+\frac{\textcolor{brown}{Y_{0,x}}}{3}\bigl(\textcolor{blue}{V^{\text{d}}_{x,k}}-\textcolor{blue}{V^{\text{d}}_{x,k^-}}\bigr).
```

Delta terminal $k$ is the dotted end of coil $k$ and the undotted end of coil
$k^-$, so the current row pairs leg $k$ with the **other** neighbor than the
voltage row does. The no-load shunt is a delta of three branches
$\textcolor{brown}{Y_{0,x}}/3$ across the delta coils.

### Consequences

- **Zero sequence.** The three delta terminal currents sum to zero identically,
  so the delta side passes no zero-sequence current. A zero-sequence wye current
  (possible only with a wye neutral or a grounded star point) circulates inside
  the delta.
- **Phase shift.** The **ideal transformation** displaces a positive-sequence
  set by 30°, the delta-side phase voltages lagging the wye-side ones, because
  $\textcolor{blue}{U_{j,k}}-\textcolor{blue}{U_{j,k^+}}=\sqrt3\,\textcolor{blue}{U_{j,k}}\angle 30°$.
  For a negative-sequence set the displacement is 30° leading. Under load the
  leakage drop adds its own angle to the terminal voltages, so the measured
  displacement of a loaded unit is not exactly 30°.

### Lossless limit

| Data | Result |
|---|---|
| $\textcolor{brown}{Z^{\text{d}}_x}=0$ | the lumped model: all leakage on the wye coils |
| $\textcolor{brown}{Z^{\text{w}}_x}=\textcolor{brown}{Z^{\text{d}}_x}=0$ | ideal: $\textcolor{blue}{U_{j,k}}-\textcolor{blue}{U_{j,k^+}}=\textcolor{red}{n^{\text{eff}}}\textcolor{blue}{V^{\text{w}}_{x,k}}$ |
| $\textcolor{brown}{Y_{0,x}}=0$ | no excitation current at the delta terminals |

In the ideal limit the three delta voltage rows fix only phase-to-phase
differences. The delta side's common-mode voltage is set by the rest of the
network, and a delta side with no other ground reference leaves it
undetermined (see [Lossless and degenerate cases](edge_cases.md)). This holds
with leakage too: no delta winding ever references ground.

**Ungrounded wye.** Suppose the wye neutral terminal is not earthed **and
nothing else injects current into it**: no load, line or other winding is
connected to that terminal. Then $\sum_k\textcolor{blue}{J^{\text{w}}_{x,k}}=0$.
(An unearthed neutral that another device shares can carry current, and the
result below does not hold for it.) Summing the
three voltage rows, whose left sides add to zero around the delta, then gives
$\textcolor{red}{n^{\text{eff}}}\sum_k\textcolor{blue}{V^{\text{w}}_{x,k}}=\textcolor{brown}{Z^{\text{eff}}_x}\sum_k\textcolor{blue}{J^{\text{w}}_{x,k}}=0$:
the delta holds the wye neutral at the centroid of the three phase voltages,
$\textcolor{blue}{U_{i,n}}=\tfrac13\sum_k\textcolor{blue}{U_{i,k}}$, with or
without leakage. With a grounded star point instead, the same sum determines
the zero-sequence current, $\sum_k\textcolor{blue}{J^{\text{w}}_{x,k}}=\textcolor{red}{n^{\text{eff}}}\sum_k\textcolor{blue}{V^{\text{w}}_{x,k}}/\textcolor{brown}{Z^{\text{eff}}_x}$,
which is undefined in the ideal limit (see
[the ideal grounded-wye/delta case](edge_cases.md#An-ideal-grounded-wye/delta-unit-on-a-voltage-source)).

## 5. Inequality constraints

### Engineering bounds

`i_max_from` and `i_max_to` are indexed by terminal-map position. On the wye
side they cap the phase coil currents and, when the map lists a neutral, the
neutral return $\textcolor{blue}{I^{\text{ret}}_{x,n}}=-\sum_k\textcolor{blue}{J^{\text{w}}_{x,k}}$
(without the internal grounding current). On the delta side they cap the
**line** currents of the coils, without excitation, not the coil currents:

```math
\textcolor{blue}{J^{\text{w}}_{x,k}}\,\textcolor{blue}{J^{\text{w}}_{x,k}}^{*}\le(\textcolor{red}{I^{\max}_{x,\text{fr},k}})^2,
\qquad
\textcolor{blue}{I^{\text{ret}}_{x,n}}\,\textcolor{blue}{I^{\text{ret}}_{x,n}}^{*}\le(\textcolor{red}{I^{\max}_{x,\text{fr},n}})^2,
```

and on the delta side

```math
\textcolor{blue}{I^{\text{line}}_{x,k}}=\textcolor{blue}{J^{\text{d}}_{x,k}}-\textcolor{blue}{J^{\text{d}}_{x,k^-}},
\qquad
\textcolor{blue}{I^{\text{line}}_{x,k}}\,\textcolor{blue}{I^{\text{line}}_{x,k}}^{*}\le(\textcolor{red}{I^{\max}_{x,\text{to},k}})^2 .
```

Nameplate share on each wye coil:

```math
\bigl|\textcolor{blue}{V^{\text{w}}_{x,k}}\,\textcolor{blue}{J^{\text{w}}_{x,k}}^{*}\bigr|\le\textcolor{red}{S^{\max}_x}/3 .
```

### Cartesian variable bounds

Optional boxes on the real and imaginary parts of the rated current variables,
implied by the circles above.

## Implementation in BMOPFTools

`_add_yd_transformer!` (with `wye_is_from = true`) stamps the eliminated
voltage rows on the wye coil currents and the current rows on the delta line
currents. The delta-side excitation is added to KCL outside the delta current
variables, so `i_max_to` does not include it. The engine writes the delta
conductor count $n_\varphi$ where this page writes 3; any valid delta has three.
The current variables are the wye coil currents $\textcolor{blue}{J^{\text{w}}_{x,k}}$
and the delta line currents $\textcolor{blue}{I_{x,j,k}}$ without excitation,
injected into KCL as they are.

A free tap makes $n^{\text{eff}}$ itself the tap variable, with the reciprocal
$1/n^{\text{eff}}$ as a second variable (`inv_neff`). A record that gives the
lumped `r_series`/`x_series` is migrated onto the wye coil at ingest
(`W.MIGRATE.XFMR_SERIES_FIELDS`); the builder reads only the split fields.

With winding-local power bases (`OpfScaling(...; power_bases=...)`), the
delta current row reads
$\textcolor{red}{n^{\text{eff}}}\,(\textcolor{red}{S_{\text{d}}}/\textcolor{red}{S_{\text{w}}})\,\textcolor{blue}{I_{x,j,k}}=-(\textcolor{blue}{J^{\text{w}}_{x,k}}-\textcolor{blue}{J^{\text{w}}_{x,k^-}})$
in model coordinates (excitation aside), with $\textcolor{red}{S_{\text{w}}}$
and $\textcolor{red}{S_{\text{d}}}$ the wye and delta zones' power bases, and
the delta-coil leakage in $\textcolor{brown}{Z^{\text{eff}}_x}$ carries the
reciprocal factor $\textcolor{red}{S_{\text{w}}}/\textcolor{red}{S_{\text{d}}}$.
The wye-coil nameplate and the initialization use the wye-side base. The pair
preserves both the connection incidence and
$V_{\text{base}}I_{\text{base}}=S_{\text{base}}$; omitting either changes the
physical transformer rather than merely scaling it.
