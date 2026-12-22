# Wire data

A **wire-data** entry describes one conductor construction: a bare overhead
conductor, or the core and metallic screen of a single-core cable. It carries
no position. A [line geometry](series_impedance.md) places wire-data entries at
coordinates and turns them into the per-meter matrices of a
[linecode](../line.md#Linecode).

This page defines the entry and the **resolved parameters** that the impedance
and capacitance formulas use: one AC resistance, one geometric mean radius and
one capacitance radius per conductor, and for a cable the equivalent conductor
that stands for its screen. Nothing on this page is a variable or a constraint
of an optimization problem. Symbols are defined in [Notation](../notation.md);
all quantities are SI, per meter of line.

![A bare overhead conductor, a concentric-neutral cable and a tape-shielded cable in cross-section, with the radii each construction is described by.](assets/wire_constructions.svg)

## 1. Data model

A wire is an entry of the top-level `wire_data` object, keyed by its string ID
$w$.

### Every construction

| Field | Type | Unit | Req. | Description |
|-------|------|:----:|:----:|-------------|
| `kind` | string | – | ✔ | `overhead`, `cn_cable` (concentric neutral) or `ts_cable` (tape shield) |
| `r_ac` | number | Ω/m | one of | AC resistance of the conductor at `temperature_ref` and at the frequency of use |
| `r_dc` | number | Ω/m | the two | DC resistance at `temperature_ref` |
| `temperature_ref` | number | °C | | Temperature the resistances are given at; default 20 |
| `alpha_20` | number | 1/K | | Temperature coefficient of resistance at 20 °C |
| `gmr` | number | m | one of | Geometric mean radius of the conductor |
| `radius` | number | m | the two | Outside radius of the conductor |
| `cap_radius` | number | m | | Radius used for capacitance; default `radius` |
| `i_max` | number | A | | Continuous current rating |
| `i_max_emergency` | number | A | | Emergency current rating |

For a cable, `r_ac`, `gmr`, `radius` and `i_max` describe the **core**.

### Cables

| Field | Type | Unit | Req. | Description |
|-------|------|:----:|:----:|-------------|
| `d_insulation` | number | m | | Diameter over the insulation |
| `t_insulation` | number | m | | Thickness of the insulation |
| `eps_r` | number | – | | Relative permittivity of the insulation; default 2.3 |
| `d_cable` | number | m | `cn_cable` ✔ | Overall diameter, over the neutral strands |
| `n_strands` | integer | – | `cn_cable` ✔ | Number of concentric-neutral strands |
| `d_strand` | number | m | `cn_cable` ✔ | Diameter of one strand |
| `r_strand` | number | Ω/m | `cn_cable` ✔ | Resistance of one strand |
| `gmr_strand` | number | m | | Geometric mean radius of one strand; default that of a solid round strand |
| `d_shield` | number | m | `ts_cable` ✔ | Outside diameter of the tape shield |
| `t_tape` | number | m | `ts_cable` ✔ | Thickness of the tape |
| `tape_lap` | number | % | | Overlap of the tape; default 20 |

## 2. Input symbols

| Field | Symbol | Notes |
|-------|:------:|-------|
| `r_ac`, `r_dc` | $\textcolor{red}{R^{\text{ac}}_{w}}$, $\textcolor{red}{R^{\text{dc}}_{w}}$ | at $\textcolor{red}{T^{\text{ref}}_{w}}$ |
| `temperature_ref`, `alpha_20` | $\textcolor{red}{T^{\text{ref}}_{w}}$, $\textcolor{red}{\alpha_{w}}$ | |
| `gmr`, `radius`, `cap_radius` | $\textcolor{red}{g_{w}}$, $\textcolor{red}{a_{w}}$, $\textcolor{red}{a^{\text{c}}_{w}}$ | |
| `d_insulation`, `t_insulation`, `eps_r` | $\textcolor{red}{d^{\text{ins}}_{w}}$, $\textcolor{red}{t^{\text{ins}}_{w}}$, $\textcolor{red}{\varepsilon_{w}}$ | |
| `d_cable`, `n_strands`, `d_strand` | $\textcolor{red}{d^{\text{cab}}_{w}}$, $\textcolor{red}{k_{w}}$, $\textcolor{red}{d^{\text{s}}_{w}}$ | |
| `r_strand`, `gmr_strand` | $\textcolor{red}{R^{\text{s}}_{w}}$, $\textcolor{red}{g^{\text{s}}_{w}}$ | |
| `d_shield`, `t_tape`, `tape_lap` | $\textcolor{red}{d^{\text{sh}}_{w}}$, $\textcolor{red}{t^{\text{tp}}_{w}}$, $\textcolor{red}{\lambda_{w}}$ | $\lambda$ in percent |

## 3. Resolved parameters

### Resistance

When only the DC resistance is given, the AC resistance is taken 2 % higher:

```math
\textcolor{red}{R^{\text{ac}}_{w}}=1.02\,\textcolor{red}{R^{\text{dc}}_{w}} .
```

At an operating temperature $\textcolor{red}{T}$, given by the line geometry,
the resistance used in the impedance is

```math
\textcolor{red}{R_{w}}=\textcolor{red}{R^{\text{ac}}_{w}}\;
\frac{1+\textcolor{red}{\alpha_{w}}\,(\textcolor{red}{T}-20)}
     {1+\textcolor{red}{\alpha_{w}}\,(\textcolor{red}{T^{\text{ref}}_{w}}-20)} .
```

Without a temperature it is $\textcolor{red}{R^{\text{ac}}_{w}}$ unchanged. A
wire without a coefficient cannot be corrected: its resistance also stays
$\textcolor{red}{R^{\text{ac}}_{w}}$, at $\textcolor{red}{T^{\text{ref}}_{w}}$ and
not at $\textcolor{red}{T}$, and the compiled linecode has to say so.

### Radii

The geometric mean radius accounts for the magnetic flux inside the conductor.
For a solid round conductor of uniform current density it is

```math
\textcolor{red}{g_{w}}=e^{-1/4}\,\textcolor{red}{a_{w}}\approx0.7788\,\textcolor{red}{a_{w}},
```

which is the relation used when only one of the two is given. It is a
fallback for a solid round conductor only. A stranded or steel-cored conductor
has its own ratio, which depends on the stranding and can lie below or above
0.7788: a 26/7 aluminum conductor with steel core has about 0.81, since its
current flows in the outer layers. The value of the construction, as its
manufacturer gives it, should be used. Always
$\textcolor{red}{g_{w}}\le\textcolor{red}{a_{w}}$.

The capacitance radius $\textcolor{red}{a^{\text{c}}_{w}}$ is the radius of the
conductor surface as an equipotential. It defaults to the outside radius
$\textcolor{red}{a_{w}}$. The geometric mean radius plays no part in
capacitance.

### Concentric neutral

The $k$ neutral strands lie on a circle of radius

```math
\textcolor{red}{R^{\text{cn}}_{w}}=\tfrac12\bigl(\textcolor{red}{d^{\text{cab}}_{w}}-\textcolor{red}{d^{\text{s}}_{w}}\bigr)
```

around the core. Connected in parallel, they act as one conductor, coaxial with
the core, with

```math
\textcolor{red}{g^{\text{cn}}_{w}}=\Bigl(\textcolor{red}{g^{\text{s}}_{w}}\;k\;\bigl(\textcolor{red}{R^{\text{cn}}_{w}}\bigr)^{k-1}\Bigr)^{1/k},
\qquad
\textcolor{red}{R^{\text{sc}}_{w}}=\frac{\textcolor{red}{R^{\text{s}}_{w}}}{k},
```

with $k=\textcolor{red}{k_{w}}$. The first expression is the same as
$\textcolor{red}{R^{\text{cn}}_{w}}\,\bigl(k\,\textcolor{red}{g^{\text{s}}_{w}}/\textcolor{red}{R^{\text{cn}}_{w}}\bigr)^{1/k}$,
which shows its limit for many strands and avoids the large power
$(\textcolor{red}{R^{\text{cn}}_{w}})^{k-1}$ in a computation. The distance
between the core and its own neutral is $\textcolor{red}{R^{\text{cn}}_{w}}$. A missing strand radius is
that of a solid round strand,
$\textcolor{red}{g^{\text{s}}_{w}}=e^{-1/4}\,\textcolor{red}{d^{\text{s}}_{w}}/2$.

### Tape shield

A tape shield is a thin tube. Its geometric mean radius is its mean radius, and
that is also the distance between the core and the shield:

```math
\textcolor{red}{g^{\text{ts}}_{w}}=\tfrac12\bigl(\textcolor{red}{d^{\text{sh}}_{w}}-\textcolor{red}{t^{\text{tp}}_{w}}\bigr).
```

Its resistance is that of the tape cross-section, corrected for the overlap:

```math
\textcolor{red}{R^{\text{sc}}_{w}}=
\frac{\textcolor{red}{\rho^{\text{tp}}}}
     {\pi\,\textcolor{red}{d^{\text{sh}}_{w}}\,\textcolor{red}{t^{\text{tp}}_{w}}\,
      \sqrt{\dfrac{50}{100-\textcolor{red}{\lambda_{w}}}}},
\qquad
\textcolor{red}{\rho^{\text{tp}}}=2.3718\times10^{-8}\ \Omega\,\text{m},
```

the resistivity of copper at 50 °C.

### Insulation capacitance

A cable with a grounded screen confines its electric field to the insulation.
With outer radius
$r^{\text{o}}=\textcolor{red}{d^{\text{ins}}_{w}}/2$ and inner radius
$r^{\text{i}}=r^{\text{o}}-\textcolor{red}{t^{\text{ins}}_{w}}$, where
$0<\textcolor{red}{t^{\text{ins}}_{w}}<\textcolor{red}{d^{\text{ins}}_{w}}/2$,
its capacitance per meter between core and screen is that of a coaxial
cylinder:

```math
\textcolor{red}{C_{w}}=\frac{2\pi\,\varepsilon_0\,\textcolor{red}{\varepsilon_{w}}}{\ln\bigl(r^{\text{o}}/r^{\text{i}}\bigr)} .
```

## 4. Properties and boundary cases

- **A wire has no frequency.** `r_ac` is the resistance at the frequency the
  line is used at; the data model does not rescale it. The 2 % rule is a
  default for small conductors at power frequency and understates the skin
  effect of large ones.
- **The geometric mean radius replaces the internal inductance.** The
  impedance formulas use it inside a logarithm, so no separate internal
  reactance is added.
- **Layers nest.** The core lies inside the insulation, the neutral strand
  circle and the tape shield outside it:
  $\textcolor{red}{a_{w}}<r^{\text{o}}\le\textcolor{red}{R^{\text{cn}}_{w}}$
  and $\textcolor{red}{d^{\text{ins}}_{w}}\le\textcolor{red}{d^{\text{sh}}_{w}}$.
- **A cable occupies its overall radius.** The space a construction takes in a
  cross-section is that of its outermost layer: the overall diameter of a
  cable, its shield or its insulation, and the conductor radius for a bare
  conductor. The core radius of a cable says nothing about how close the next
  cable can lie.
- **A full ring of strands approaches a tube.** As $k$ grows,
  $\textcolor{red}{g^{\text{cn}}_{w}}\to\textcolor{red}{R^{\text{cn}}_{w}}$,
  the value for a thin tube, which is the tape-shield case.
- **Only the core resistance follows the temperature.** The strand resistance
  is used as given, which is at `temperature_ref`, and the tape resistivity is
  fixed at its 50 °C value. A cable compiled at another temperature is hot in
  its core only, and the compiled linecode has to say so.
- **Without insulation dimensions there is no capacitance.** `d_insulation`
  and `t_insulation` are optional; a cable that lacks either contributes none,
  and the compiled linecode has to say so. A cable's charging current is then
  missing from the model.

## Implementation in BMOPFTools

`_resolve_wire` in `src/lineconstants/wire.jl` computes the resolved
parameters.

- Every default applied (`r_ac`, `gmr`, `radius`, `eps_r`, `gmr_strand`,
  `tape_lap`, and `temperature_ref` when the geometry gives a temperature) is
  recorded in the compiled linecode under `derivation.defaults_applied`. The
  default `cap_radius = radius` is not.
- A wire without `alpha_20` in a geometry whose `temperature` differs from its
  `temperature_ref` keeps its stated resistance. This is recorded as
  `alpha_20:<wire>`, warns when the linecode is compiled, and is reported by
  validation (`W.DOM.GEOM_TEMPERATURE_NOT_APPLIED`).
  `derivation.resistance_temperatures` gives, per wire, the temperature its
  resistance is at. A zero `alpha_20` counts as none.
- A cable screen that is not at the geometry's `temperature` gives the same
  warning and finding, and is recorded as `screen_temperature:<wire>`. In
  `resistance_temperatures`, the `temperature` of a cable is that of its core,
  and `screen_temperature` that of its screen.
- A cable without `d_insulation` or `t_insulation` gets zero capacitance. This
  is recorded as `c_insulation:<wire>`, warns when the linecode is compiled,
  and is reported by validation (`W.DOM.WIRE_INSULATION_MISSING`). An `eps_r`
  of zero is recorded and warned about in the same way
  (`W.DOM.WIRE_EPS_R_RANGE` in validation).
- A wire with neither resistance, with neither radius, with a geometric mean
  radius above its radius, with layers that do not nest, or with an insulation
  thickness that is not positive is rejected
  (`E.DOM.WIRE_GMR_EXCEEDS_RADIUS`, `E.DOM.WIRE_CABLE_LAYERS` in validation).
- Validation warns about an AC resistance below the DC one, an implied
  resistivity or a radius ratio outside the range of real conductors, a
  permittivity outside 1.5 to 10, and a frequency above the skin-effect limit
  of the conductor (`W.DOM.WIRE_*`).
- `i_max_emergency` is accepted and not used.
