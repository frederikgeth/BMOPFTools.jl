# Open-delta regulator (`open_delta_regulator`)

A three-phase regulator bank built from two single-phase step-voltage
regulators connected **line-to-line**. The phase common to both regulators
passes straight through; the third line-to-line voltage follows. Each regulator
is the regulating pair of [`single_phase_autotransformer`](single_phase_autotransformer.md)
on a phase-to-phase coil. A **closed-delta** bank (three regulators) is not
covered by this subtype. A wye-connected bank is built from three
`single_phase_autotransformer` units; see
[the bank construction](single_phase_autotransformer.md#Wye-connected-bank).

!!! note "Staging note"
    The published specification does not cover regulators. This page records
    the BMOPFTools model.

![Open-delta bank, ABBC connection: regulator 1 in phase A referenced to B, regulator 2 in phase C referenced to B, phase B straight through, no neutral connection.](assets/open_delta.svg)

## 1. Data model

An entry under `transformer.open_delta_regulator`.

| Field | Type | Unit | Req. | Description |
|---|---|:--:|:--:|---|
| `bus_from`, `bus_to` | string | – | ✔ | source bus $i$, regulated bus $j$ |
| `terminal_map_from`, `terminal_map_to` | string[] | – | ✔ | `[1, 2, 3, n]` on both sides |
| `connection` | string | – | ✔ | `ABBC`, `BCAC` or `CABA` |
| `tap_ratio` | number[] | – | | $[a_1,a_2]$; one entry applies to both |
| `tap_ratio_min`, `tap_ratio_max` | number[] | – | | element-wise; regulator $m$ is free when its min < max |
| `regulator_type` | string | – | | `"B"` (default) or `"A"`, shared |
| `r/x_series_from`, `r/x_series_to` | number | Ω | | per-regulator equivalent leakage |
| `g_no_load`, `b_no_load` | number | S | | per-regulator no-load admittance across its from pair |
| `no_load_shunt` | object | – | | alternative `{winding, g, b}`; one shunt on each regulating pair on side 1 (from) or 2 (to) |
| `s_rating` | number | VA | | through rating of **each** regulator |
| `i_max_from`, `i_max_to` | number[] | A | | $[m=1, m=2]$, the two regulator currents |

| `connection` | regulator 1 spans | regulator 2 spans | straight-through |
|---|---|---|---|
| `ABBC` | (1, 2) | (2, 3) | 2 |
| `BCAC` | (2, 3) | (1, 3) | 3 |
| `CABA` | (3, 1) | (2, 1) | 1 |

## 2. Input symbols

As for the single-phase regulator, per regulator $m\in\{1,2\}$:
$\textcolor{red}{n^{\text{eff}}_{x,m}}=1/\textcolor{red}{a_{x,m}}$ (type B) or
$\textcolor{red}{a_{x,m}}$ (type A), and the shared
$\textcolor{brown}{Z^{\text{fr}}_x}$, $\textcolor{brown}{Z^{\text{to}}_x}$,
$\textcolor{brown}{Y_{0,x}}$.

## 3. Variables

For regulator $m$ spanning the phase pair $(p_m,q_m)$ on both buses: coil
currents $\textcolor{blue}{J^{\text{fr}}_{x,m}}$, $\textcolor{blue}{J^{\text{to}}_{x,m}}$
and phase-to-phase coil voltages
$\textcolor{blue}{V^{\text{fr}}_{x,m}}=\textcolor{blue}{U_{i,p_m}}-\textcolor{blue}{U_{i,q_m}}$,
$\textcolor{blue}{V^{\text{to}}_{x,m}}=\textcolor{blue}{U_{j,p_m}}-\textcolor{blue}{U_{j,q_m}}$.
The straight-through phase $s$ carries its own current $\textcolor{blue}{J^{\text{bond}}_x}$.

## 4. Equality constraints

### Regulating pairs

Each of the two regulators $m$ couples its pair of phases as a single-phase
regulator does:

```math
\textcolor{blue}{V^{\text{fr}}_{x,m}}-\textcolor{red}{n^{\text{eff}}_{x,m}}\textcolor{blue}{V^{\text{to}}_{x,m}}
=\bigl(\textcolor{brown}{Z^{\text{fr}}_x}+\textcolor{brown}{Z^{\text{to}}_x}\bigr)\textcolor{blue}{J^{\text{fr}}_{x,m}},
\qquad
\textcolor{red}{n^{\text{eff}}_{x,m}}\textcolor{blue}{J^{\text{fr}}_{x,m}}+\textcolor{blue}{J^{\text{to}}_{x,m}}=0 .
```

As for the single-phase regulator, the per-unit leakage is constant on the
tapped (regulated) winding's voltage base, OpenDSS's convention, so the
source-referred series impedance does not depend on either tap. This is a
convention adopted for parity with OpenDSS; a physical regulator's impedance
varies slightly with the tap.

### Straight-through phase

The third phase passes through the bank without a winding:

```math
\textcolor{blue}{U_{i,s}}=\textcolor{blue}{U_{j,s}} .
```

### Terminal currents

Each regulator's coil current enters at $p_m$ and leaves at $q_m$ on its side
(with the excitation $\textcolor{brown}{Y_{0,x}}\textcolor{blue}{V^{\text{fr}}_{x,m}}$
added on the from side); the straight-through phase adds
$+\textcolor{blue}{J^{\text{bond}}_x}$ at $(i,s)$ and $-\textcolor{blue}{J^{\text{bond}}_x}$
at $(j,s)$. The neutral terminals carry no current from the bank.

**The neutral is not part of the bank.** No winding touches the neutral and the
model does not connect the two buses' neutral terminals. Neutral continuity is
a separate element of the case: a neutral-only line (zero or real impedance) or
a closed switch. Without one the downstream neutral is a separate island.

### Lossless limit

With zero leakage and no shunt,
$\textcolor{blue}{V^{\text{fr}}_{x,m}}=\textcolor{red}{n^{\text{eff}}_{x,m}}\textcolor{blue}{V^{\text{to}}_{x,m}}$
for both regulators and $\textcolor{blue}{U_{i,s}}=\textcolor{blue}{U_{j,s}}$. The
two regulated line-to-line voltages and the shared phase fix all three regulated
phase voltages relative to the source, so the per-phase reference does not float.

## 5. Inequality constraints

### Engineering bounds

Per regulator $m$: current circles on its two coil currents (excitation
excluded) and the nameplate on its from-side through power. The
straight-through current has no rating.

```math
\textcolor{blue}{J^{\sigma}_{x,m}}\,\textcolor{blue}{J^{\sigma}_{x,m}}^{*}\le(\textcolor{red}{I^{\max}_{x,\sigma,m}})^2\ (\sigma\in\{\text{fr},\text{to}\}),
\qquad
\bigl|\textcolor{blue}{V^{\text{fr}}_{x,m}}\,\textcolor{blue}{J^{\text{fr}}_{x,m}}^{*}\bigr|\le\textcolor{red}{S^{\max}_x}.
```

### Cartesian variable bounds

Optional boxes on the real and imaginary parts of the coil currents, implied by
their circles.

## Implementation in BMOPFTools

`_add_open_delta_regulator!`, using the same regulating-winding helper as the
single-phase regulator. The straight-through phase is the "common neutral"
model of Yan et al. (2018) ([ref. 29](../../references.md#refs)); without it the
line-to-line voltages would still be right but the per-phase reference would
float. The OPF, the admittance builders and the provenance analysis all treat
the bank's neutral terminals as unconnected, so a neutral path is built only
where the case declares one; a bond built into the regulator would silently
short out a finite-impedance neutral path the case does model. Without an
explicit path the downstream neutral is a separate island, which provenance
reports as `E.PROV.FLOATING_NEUTRAL`; a phase-to-neutral load there has no
return path unless that neutral is earthed. Two OpenDSS cases pin the neutral
behavior, with an ideal and with a 0.5 Ω neutral jumper
(`pf_open_delta_neutral`, `pf_open_delta_neutral_jumper`).
