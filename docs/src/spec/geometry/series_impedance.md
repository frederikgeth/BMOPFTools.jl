# Series impedance from geometry

A **line geometry** places conductors, described by
[wire data](wire_data.md), at coordinates in the cross-section of a line and
names the terminal each one carries. From it follows the per-meter series
impedance matrix $\textcolor{brown}{\mathbf{Z}^{\text{s}}}$ of a
[linecode](../line.md#Linecode), on this page, and its shunt susceptance, on the
[Capacitance](capacitance.md) page.

The matrix has **one row per conductor**, in the order the conductors are
listed. No conductor that carries a terminal is eliminated: a neutral stays a
row of the matrix, and whether it is grounded is stated at the buses. Symbols
are defined in [Notation](../notation.md).

![Left: conductors above the earth surface with their coordinates, the distance between two conductors and the distance from one to the image of the other. Right: the three ways the earth return is modeled.](assets/line_geometry.svg)

## 1. Data model

A geometry is an entry of the top-level `line_geometry` object, keyed by its
string ID $c$.

| Field | Type | Unit | Req. | Description |
|-------|------|:----:|:----:|-------------|
| `conductors` | object[] | – | ✔ | Ordered conductor placements, below |
| `frequency` | number | Hz | ✔ | Frequency the matrices are computed at |
| `earth_model` | string | – | | `modified_carson` (default), `full_carson` or `deri` |
| `earth_resistivity` | number | Ω·m | | Resistivity of a homogeneous earth; default 100 |
| `temperature` | number | °C | | Conductor temperature; see [Resistance](wire_data.md#Resistance) |
| `capacitance_model` | string | – | | See [Capacitance](capacitance.md) |

Each entry of `conductors`:

| Field | Type | Unit | Req. | Description |
|-------|------|:----:|:----:|-------------|
| `wire_data` | string | – | ✔ | ID of the wire-data entry |
| `x` | number | m | ✔ | Horizontal coordinate of the conductor center |
| `y` | number | m | ✔ | Vertical coordinate; positive above the earth surface, negative buried |
| `terminal` | string | – | ✔ | Terminal the conductor carries; unique within the geometry |

## 2. Input symbols

| Field | Symbol | Notes |
|-------|:------:|-------|
| `frequency` | $\textcolor{red}{f}$, $\omega=2\pi\textcolor{red}{f}$ | |
| `earth_resistivity` | $\textcolor{red}{\rho}$ | |
| `x`, `y` | $\textcolor{red}{x_i}$, $\textcolor{red}{y_i}$ | conductor $i$ |
| resolved wire data | $\textcolor{red}{R_i}$, $\textcolor{red}{g_i}$, $\textcolor{red}{a_i}$ | resistance, geometric mean radius, radius of conductor $i$ |

With $\mu_0=4\pi\times10^{-7}$ H/m. Two distances follow from the coordinates:

```math
\textcolor{red}{D_{ij}}=\sqrt{(\textcolor{red}{x_i}-\textcolor{red}{x_j})^2+(\textcolor{red}{y_i}-\textcolor{red}{y_j})^2},
\qquad
\textcolor{red}{S_{ij}}=\sqrt{(\textcolor{red}{x_i}-\textcolor{red}{x_j})^2+(\textcolor{red}{y_i}+\textcolor{red}{y_j})^2},
```

the distance between conductors $i$ and $j$ and the distance from conductor
$i$ to the mirror image of conductor $j$ in the earth surface.

## 3. The primitive impedance matrix

The voltage drop per meter along conductor $i$, measured against remote earth,
is $\sum_j\textcolor{brown}{z_{ij}}\,\textcolor{blue}{I_j}$. Each entry is
defined with the earth as the return path of the current it multiplies; the
conductor currents themselves are free. Whatever part of their sum is not
zero returns through the earth. The earth is not a perfect conductor, and the
three models differ in how they account for its finite resistivity.

A phase conductor $p$ that carries $\textcolor{blue}{I}$ with a neutral $n$
that carries $-\textcolor{blue}{I}$ shows how the entries combine. The voltage
drop per meter around the loop of the two is

```math
\bigl(\textcolor{brown}{z_{pp}}\textcolor{blue}{I}-\textcolor{brown}{z_{pn}}\textcolor{blue}{I}\bigr)
-\bigl(\textcolor{brown}{z_{np}}\textcolor{blue}{I}-\textcolor{brown}{z_{nn}}\textcolor{blue}{I}\bigr)
=\bigl(\textcolor{brown}{z_{pp}}+\textcolor{brown}{z_{nn}}-2\,\textcolor{brown}{z_{pn}}\bigr)\,\textcolor{blue}{I} .
```

No current returns through the earth, and the earth drops out: with the
modified Carson entries below the loop impedance is

```math
\textcolor{red}{R_p}+\textcolor{red}{R_n}+\textcolor{brown}{j}\,\frac{\omega\mu_0}{\pi}\ln\frac{\textcolor{red}{D_{pn}}}{\sqrt{\textcolor{red}{g_p}\,\textcolor{red}{g_n}}},
```

the two-wire line of elementary theory. The mutual entry is what removes the
earth terms from the two self entries.

### Modified Carson

The return current is taken to flow at an **equivalent depth**

```math
\textcolor{red}{D_{\text{e}}}=\frac{2\,e^{1/2}}{e^{\gamma}}\sqrt{\frac{\textcolor{red}{\rho}}{\omega\mu_0}}
\approx658.9\sqrt{\frac{\textcolor{red}{\rho}}{\textcolor{red}{f}}}\ \text{m},
```

with $\gamma\approx0.5772$ Euler's constant. Then

```math
\textcolor{brown}{z_{ii}}=\textcolor{red}{R_i}+\frac{\omega\mu_0}{8}
+\textcolor{brown}{j}\,\frac{\omega\mu_0}{2\pi}\,\ln\frac{\textcolor{red}{D_{\text{e}}}}{\textcolor{red}{g_i}},
\qquad
\textcolor{brown}{z_{ij}}=\frac{\omega\mu_0}{8}
+\textcolor{brown}{j}\,\frac{\omega\mu_0}{2\pi}\,\ln\frac{\textcolor{red}{D_{\text{e}}}}{\textcolor{red}{D_{ij}}} .
```

The term $\omega\mu_0/8=\pi^2\textcolor{red}{f}\times10^{-7}$ Ω/m is the
resistance of the earth return. It appears in every entry, and the heights of
the conductors do not appear at all.

### Full Carson

Carson's solution adds to the impedance over a perfect earth a correction that
depends on the dimensionless parameter

```math
k_{ij}=\textcolor{red}{S_{ij}}\sqrt{\frac{\omega\mu_0}{\textcolor{red}{\rho}}}
```

and on the angle $\theta_{ij}$ between the vertical and the line from conductor
$i$ to the image of conductor $j$,
$\cos\theta_{ij}=(\textcolor{red}{y_i}+\textcolor{red}{y_j})/\textcolor{red}{S_{ij}}$.
For a conductor against its own image $\textcolor{red}{S_{ii}}=2\textcolor{red}{y_i}$
and $\theta_{ii}=0$.

```math
\textcolor{brown}{z_{ii}}=\textcolor{red}{R_i}
+\textcolor{brown}{j}\,\frac{\omega\mu_0}{2\pi}\,\ln\frac{2\textcolor{red}{y_i}}{\textcolor{red}{g_i}}
+\frac{\omega\mu_0}{\pi}\bigl(P_{ii}+\textcolor{brown}{j}\,Q_{ii}\bigr),
\qquad
\textcolor{brown}{z_{ij}}=
\textcolor{brown}{j}\,\frac{\omega\mu_0}{2\pi}\,\ln\frac{\textcolor{red}{S_{ij}}}{\textcolor{red}{D_{ij}}}
+\frac{\omega\mu_0}{\pi}\bigl(P_{ij}+\textcolor{brown}{j}\,Q_{ij}\bigr).
```

The correction terms are Carson's series, kept to second order in $k$:

```math
\begin{aligned}
P&=\frac{\pi}{8}-\frac{k\cos\theta}{3\sqrt2}
+\frac{k^{2}}{16}\Bigl[\cos2\theta\,\Bigl(0.6728+\ln\frac{2}{k}\Bigr)+\theta\sin2\theta\Bigr],\\[4pt]
Q&=-0.0386+\frac12\ln\frac{2}{k}+\frac{k\cos\theta}{3\sqrt2}-\frac{\pi k^{2}\cos2\theta}{64} .
\end{aligned}
```

Heights enter as $\max(\textcolor{red}{y},\,0.01\ \text{m})$: the formulation
is for conductors above the surface, and a buried conductor is evaluated at
the surface.

### Deri

The earth is replaced by a perfectly conducting plane at the **complex depth**

```math
\textcolor{brown}{p}=\sqrt{\frac{\textcolor{red}{\rho}}{\textcolor{brown}{j}\,\omega\mu_0}}
```

below the surface, so that images lie $2\textcolor{brown}{p}$ deeper than in a
perfect earth:

```math
\textcolor{brown}{z_{ii}}=\textcolor{red}{R_i}
+\textcolor{brown}{j}\,\frac{\omega\mu_0}{2\pi}\,\ln\frac{2\,(\textcolor{red}{y_i}+\textcolor{brown}{p})}{\textcolor{red}{g_i}},
\qquad
\textcolor{brown}{z_{ij}}=
\textcolor{brown}{j}\,\frac{\omega\mu_0}{2\pi}\,
\ln\frac{\sqrt{(\textcolor{red}{x_i}-\textcolor{red}{x_j})^2+(\textcolor{red}{y_i}+\textcolor{red}{y_j}+2\textcolor{brown}{p})^2}}{\textcolor{red}{D_{ij}}} .
```

The logarithms are complex. Their imaginary parts give the earth resistance,
which the formula does not carry as a separate term.

### Cable screens

A concentric neutral or a tape shield is a conductor of its own. For each
cable $i$ the system gains one more conductor $s_i$ at the same center, with
the resistance $\textcolor{red}{R^{\text{sc}}}$ and the geometric mean radius
of the [equivalent screen conductor](wire_data.md#Concentric-neutral). Its
distance to its own core is the screen radius, where the center distance would
be zero:

```math
\textcolor{red}{D_{i\,s_i}}=\textcolor{red}{R^{\text{cn}}}\ \text{(concentric neutral)}
\quad\text{or}\quad
\textcolor{red}{g^{\text{ts}}}\ \text{(tape shield)} .
```

Its distance to every other conductor is taken as the center distance
$\textcolor{red}{D}$. For a tape shield and for a far conductor that is exact.
For a ring of $k$ strands of radius $\textcolor{red}{R^{\text{cn}}}$ and a
conductor outside the ring it is an approximation: the geometric mean distance
from the strands to that conductor is

```math
\bigl(\textcolor{red}{D}^{k}-(\textcolor{red}{R^{\text{cn}}})^{k}\bigr)^{1/k},
```

which tends to $\textcolor{red}{D}$ as $k$ or
$\textcolor{red}{D}/\textcolor{red}{R^{\text{cn}}}$ grows. The difference is
below $10^{-5}$ of the largest entry for twelve strands at any spacing the
cables allow. It reaches 0.5 % of a mutual impedance for touching cables with
two strands each.

The formulas above then give a matrix over the conductors $\mathcal{C}$ that
carry terminals and the screens $\mathcal{S}$.

The screens are eliminated under one **boundary condition**: the voltage drop
along each screen, from one end of the section to the other, is zero. That
holds for a screen bonded to an earth of negligible resistance at both ends of
the section, and approximately for one bonded at close intervals. The
condition leaves

```math
\textcolor{brown}{\mathbf{Z}^{\text{s}}}=
\textcolor{brown}{\mathbf{z}_{\mathcal{CC}}}
-\textcolor{brown}{\mathbf{z}_{\mathcal{CS}}}\,
\textcolor{brown}{\mathbf{z}_{\mathcal{SS}}}^{-1}\,
\textcolor{brown}{\mathbf{z}_{\mathcal{SC}}} .
```

Without cables, $\textcolor{brown}{\mathbf{Z}^{\text{s}}}$ is the primitive
matrix itself.

## 4. The linecode

The geometry yields a linecode with

- the series resistance and reactance per meter,
  $\textcolor{red}{\mathbf{R}^{\text{s}}}+\textcolor{brown}{j}\,\textcolor{red}{\mathbf{X}^{\text{s}}}=\textcolor{brown}{\mathbf{Z}^{\text{s}}}$;
- the shunt susceptance per meter of the [Capacitance](capacitance.md) page;
- the current ratings of the conductors, in conductor order, when every
  wire has one;
- a record of how it was derived: the geometry, the earth model, the
  resistivity, the frequency and the temperature.

Row $i$ of each matrix belongs to the terminal of conductor $i$. A line that
uses the linecode lists those terminals, in that order, in its terminal maps.

## 5. Properties and boundary cases

**The matrix is symmetric**, and it is not Hermitian: the mutual impedances
have a positive real part, the earth resistance shared by both circuits.

**Modified Carson is the leading part of Carson's series.** Keeping
$P=\pi/8$ and $Q=-0.0386+\tfrac12\ln(2/k)$ in the full formulas gives the
modified ones exactly: the image distance cancels, and
$-0.0386=-(\gamma-\tfrac12)/2$ becomes the factor $e^{1/2}/e^{\gamma}$ of the
equivalent depth. The three models therefore agree when $k\ll1$. At 50 Hz and
100 Ω·m, $k\approx0.002\,S$ with $S$ in meters. For a four-wire distribution
line with conductors about 10 m above the surface the three matrices agree
within 1 % of the largest entry; that is one layout, not a bound. A single
conductor of 17 mm radius at 25 m differs by 1.0 % between Deri and modified
Carson under the same conditions. The models part further at low resistivity,
at high frequency and for wide or tall structures.

**Buried conductors are outside all three derivations.** Each model was
derived for conductors above the surface. The modified form does not use the
height, the full form is evaluated at the surface, and the complex-depth form
is given a negative height; all three are approximations for a buried
conductor. The earth return of underground conductors has its own
formulation, due to Pollaczek, which is not among the models. At power
frequency and cable burial depths the equivalent depth is hundreds of meters
and the difference is small; it is not zero.

**Nothing is eliminated but cable screens.** A neutral conductor is a row of
the matrix. Eliminating a conductor is the same operation as for the screens,

```math
\textcolor{brown}{\mathbf{Z}^{\text{red}}}=
\textcolor{brown}{\mathbf{Z}_{kk}}-\textcolor{brown}{\mathbf{Z}_{ke}}\,
\textcolor{brown}{\mathbf{Z}_{ee}}^{-1}\,\textcolor{brown}{\mathbf{Z}_{ek}},
```

with $k$ the conductors kept and $e$ those eliminated. It imposes zero voltage
drop along the eliminated conductors across the section, which is a statement
about the circuit and not about the geometry. A neutral grounded at every pole
through electrodes of finite resistance does not satisfy it: its two ends can
be at different potentials, and part of its current flows in the earth. Such a
neutral is kept as a row, with its groundings at the buses, and the
elimination is a modeling decision made downstream with that assumption
stated.

**A screen carries no terminal.** A cable whose screen is bonded at one end
only, or cross-bonded, has a voltage along the screen, and the reduction above
does not describe it.

**Transposition is not assumed.** The matrix is that of the conductors in
their stated positions. Averaging over a transposition cycle, or reducing to
sequence impedances, is not part of the derivation.

**The coordinate is a height, not a span.** A conductor between supports sags.
The formulas take one height per conductor; the height that represents a span
is lower than the height at the support.

**Coincident and overlapping conductors.** Two constructions whose centers are
closer than the sum of their
[outside radii](wire_data.md#4.-Properties-and-boundary-cases) cannot be
built, and at zero distance $\ln(1/\textcolor{red}{D_{ij}})$ diverges. For a
cable the outside radius is that of the whole cable, not of its core.

**Frequency.** Reactances are proportional to $\omega$ only up to the
logarithm of the equivalent depth, which itself depends on frequency. A matrix
computed at 60 Hz is not turned into one at 50 Hz by scaling.

**Homogeneous earth.** One resistivity describes the ground. Layered soil,
seawater and nearby metallic structures are outside the model.

## Implementation in BMOPFTools

`compile_linecode(net, geometry_id)` in `src/lineconstants/compile.jl` builds
the matrices and writes `net["linecode"][id]`; `compile_linecodes!` does so for
every geometry. `overhead_line_constants` is the same computation for bare
conductors on plain vectors, without the data model.

- **Provenance.** The linecode carries `source = "geometry"`, a `line_geometry`
  back-reference and a `derivation` block with `method`, `capacitance_model`,
  `earth_resistivity`, `frequency`, `shields_reduced`, `defaults_applied` and
  the tool version. When the geometry has a `temperature`, the block also has
  `resistance_temperatures`, the temperature each wire's resistance is at (for
  a cable, its core and its screen). It has `temperature` if every resistance is
  at the geometry's temperature, and `temperature_requested` in its place if
  some wire or cable screen is not.
  The provenance analysis re-derives such linecodes and compares.
- **Rejected inputs.** A missing `frequency`, an unknown earth model, a
  conductor without a terminal, a repeated terminal, overlapping constructions
  and a bare conductor that touches the earth surface are errors
  (`E.DOM.GEOM_CONDUCTOR_OVERLAP` in validation). Matrices that are not finite
  are never written.
- **Validity warnings.** A Carson parameter $k$ above 0.25
  (`W.DOM.GEOM_CARSON_VALIDITY`), a buried conductor under `full_carson`
  (`W.DOM.GEOM_BURIED_EARTH_MODEL`), a resistivity outside 1 to 10⁴ Ω·m
  (`W.DOM.GEOM_EARTH_RESISTIVITY`) and an implausible clearance
  (`W.DOM.GEOM_CLEARANCE`) warn; the linecode is still compiled.
- **Buried conductors.** `modified_carson` ignores the coordinate, and `deri`
  uses a negative `y` as it stands.
- **OpenDSS.** Its default earth model is Deri's; its `Carson` and
  `FullCarson` correspond to `modified_carson` and `full_carson`. The tests
  compare all three, and the two cable constructions, with OpenDSS. For a
  concentric neutral OpenDSS uses $(D^k-R^k)^{1/k}$ between a neutral and the
  core of another cable and the center distance between two neutrals;
  BMOPFTools uses the center distance for both, as this page does. The two
  agree within the test tolerance on the twelve-strand fixture and differ by
  up to about 0.5 % for few strands at close spacing.
- **Provenance check.** The re-derivation compares the series and susceptance
  matrices, the `i_max` ratings and the absence of shunt conductance
  (`W.PROV.GEOMETRY_MISMATCH`, with `detail["fields"]`).
- **The elimination is internal.** The reduction used for cable screens is not
  exported; reducing a neutral is the business of the network-reduction
  functions, which record that they did.
