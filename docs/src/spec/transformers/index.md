# Transformer models: foundations

!!! warning "Staged specification draft"
    These pages are a **draft staged in BMOPFTools** for the
    [Task Force specification](https://distribution-system-opt.github.io/math-and-data-model-specifications/stable/spec/transformer/).
    They state every transformer subtype as **current–voltage equations**, the
    form an optimization model stamps, rather than as a nodal admittance. Where
    a page and the engine disagree, the engine and its tests are authoritative
    until the draft is reviewed. Sections headed *Implementation in BMOPFTools*
    are local notes and are not proposed for the specification.

This page defines the building blocks every subtype page uses: the coil, the
ideal core, the three loss elements, the tap, and the incidence that connects
coils to bus terminals. Each subtype page then only states *which* coils exist,
*how* they connect, and *where* the losses sit. Symbols follow the
specification's [Notation](../notation.md): blue for complex variables, black for
real variables, red for real parameters, and brown for complex parameters.

| Page | Subtype | Coils per unit |
|---|---|---|
| [Single-phase](single_phase.md) | `single_phase` | one pair per phase |
| [Center-tap](center_tap.md) | `center_tap` | one HV coil, two LV half-windings |
| [Wye–delta](wye_delta.md) | `wye_delta` | three legs, wye from / delta to |
| [Delta–wye](delta_wye.md) | `delta_wye` | three legs, delta from / wye to |
| [n-winding](n_winding.md) | `n_winding` | $n$ coils per leg, wye or delta |
| [Step-voltage regulator](single_phase_autotransformer.md) | `single_phase_autotransformer` | one regulating pair, galvanic bond |
| [Open-delta regulator](open_delta_regulator.md) | `open_delta_regulator` | two line-to-line pairs, shared phase |
| [Lossless and degenerate cases](edge_cases.md) | all | — |

## 1. Why current–voltage form

A nodal admittance writes the device as
$\textcolor{blue}{\mathbf{I}}=\textcolor{brown}{\mathbf{Y}}\textcolor{blue}{\mathbf{U}}$
with $\textcolor{brown}{\mathbf{Y}}$ built from inverted impedances. An ideal
coupling has no such form: at zero leakage $\textcolor{brown}{\mathbf{Y}}$ does
not exist. The current–voltage form keeps **one current variable per coil** and
writes Ohm's law across each leakage impedance, so every equation stays finite
when an impedance is zero. All lossless cases on these pages are therefore
ordinary members of each model, not special cases that need another formulation.
At a fixed tap every equation is linear in the voltages and currents.

## 2. Coils, terminals and incidence

A transformer $x$ is a set of **coils** $c\in\mathcal{C}_x$. A coil is one
physical winding segment on one core leg. It belongs to one **winding**
(a port: one bus connection at one voltage level) and spans an ordered terminal
pair $(p_c,q_c)$ on that winding's bus $b_c$. The first terminal $p_c$ is the
coil's **dotted end**.

| Symbol | Meaning |
|:--:|---|
| $\textcolor{blue}{V_{x,c}}=\textcolor{blue}{U_{b_c,p_c}}-\textcolor{blue}{U_{b_c,q_c}}$ | coil voltage (with $\textcolor{blue}{U_{b_c,q_c}}=0$ when $q_c$ is ground) |
| $\textcolor{blue}{J_{x,c}}$ | coil (series) current, into the element at $p_c$ and out at $q_c$ |
| $\textcolor{blue}{E_{x,c}}$ | coil EMF, the voltage across the ideal part of the coil |
| $\textcolor{blue}{I_{x,b,t}}$ | terminal current into the element at terminal $t$ of bus $b$ |
| $\textcolor{red}{U^{\text{nom}}_{x,c}}$ | nominal coil voltage; turns are proportional to it |

Coil currents and terminal currents are **different quantities**. A terminal
current is what Kirchhoff's current law at the bus sees (it enters with a $+$
sign, see [Buses](../bus.md)). It is the sum of the coil currents incident on
that terminal plus any shunt or grounding current. For a delta winding this
difference matters: a delta terminal current is the difference of two coil
currents.

![Coil incidence for a wye coil and a delta coil.](assets/coil_incidence.svg)

Collecting coil voltages and terminal voltages into vectors, the coil–terminal
incidence matrix $\textcolor{red}{\mathbf{A}_x}$ (entries $+1$ at $p_c$, $-1$ at
$q_c$) gives

```math
\textcolor{blue}{\mathbf{V}_x}=\textcolor{red}{\mathbf{A}_x}\,\textcolor{blue}{\mathbf{U}},
\qquad
\textcolor{blue}{\mathbf{I}_x}=\textcolor{red}{\mathbf{A}_x}^{\text{T}}\,\textcolor{blue}{\mathbf{J}_x}
+\textcolor{blue}{\mathbf{I}^{\text{sh}}_x}+\textcolor{blue}{\mathbf{I}^{\text{gr}}_x}.
```

Because the current map is the transpose of the voltage map, the coils and the
terminals see the same complex power,
$\sum_c \textcolor{blue}{V_{x,c}}\textcolor{blue}{J_{x,c}}^{*}
=\sum_t \textcolor{blue}{U_t}\,(\textcolor{red}{\mathbf{A}_x}^{\text{T}}\textcolor{blue}{\mathbf{J}_x})_t^{*}$.
The connection itself is lossless.

Three incidence patterns cover every subtype:

- **wye coil** $(k,n)$: phase $k$ to the winding neutral $n$, or to ground when
  the terminal map lists no neutral;
- **delta coil** $(k,k')$: phase $k$ to a neighboring phase $k'$, where the
  subtype or the `delta_roll` field fixes whether $k'$ is the next or the
  previous phase;
- **phase-to-phase single coil** $(p,q)$: a single-phase coil across two
  phases, the same incidence as a delta coil.

## 3. The ideal core

Coils on the same core leg $\ell$ share one flux. With $\mathcal{C}_\ell$ the
coils on leg $\ell$ and a complex leg variable $\textcolor{blue}{e_{x,\ell}}$
(volts per nominal volt), the ideal core imposes

```math
\textcolor{blue}{E_{x,c}}=\textcolor{red}{U^{\text{nom}}_{x,c}}\,\textcolor{blue}{e_{x,\ell}}
\quad(c\in\mathcal{C}_\ell),
\qquad
\sum_{c\in\mathcal{C}_\ell}\textcolor{red}{U^{\text{nom}}_{x,c}}\,\textcolor{blue}{J_{x,c}}=0 .
```

The first relation is flux linkage: every coil on the leg develops the same
volts per turn. The second is the ampere-turn balance: an ideal core carries no
magnetizing current. Together they conserve power,
$\sum_{c\in\mathcal{C}_\ell}\textcolor{blue}{E_{x,c}}\textcolor{blue}{J_{x,c}}^{*}
=\textcolor{blue}{e_{x,\ell}}\sum_c \textcolor{red}{U^{\text{nom}}_{x,c}}\textcolor{blue}{J_{x,c}}^{*}=0$.
For two coils with ratio
$\textcolor{red}{N}=\textcolor{red}{U^{\text{nom}}_{\text{fr}}}/\textcolor{red}{U^{\text{nom}}_{\text{to}}}$
this is the specification's
[idealized winding pair](https://distribution-system-opt.github.io/math-and-data-model-specifications/stable/spec/transformer/#The-idealised-winding-pair):
$\textcolor{blue}{E^{\text{fr}}}=\textcolor{red}{N}\textcolor{blue}{E^{\text{to}}}$ and
$\textcolor{red}{N}\textcolor{blue}{J^{\text{fr}}}+\textcolor{blue}{J^{\text{to}}}=0$.

![Ideal winding pair: EMFs and coil currents referenced to the dotted ends.](assets/ideal_pair.svg)

The leg variable $\textcolor{blue}{e_{x,\ell}}$ is a modeling device. It can be
eliminated, and the subtype pages show the eliminated form, which is what an
implementation stamps.

## 4. Loss elements

Three loss elements dress the ideal core. Each is optional, and each may be
exactly zero (see [Lossless and degenerate cases](edge_cases.md)).

**Series leakage.** Each coil carries a leakage impedance
$\textcolor{brown}{Z_{x,c}}$ between its terminals and its EMF. With the coil
current into the dotted end,

```math
\textcolor{blue}{V_{x,c}}=\textcolor{blue}{E_{x,c}}+\textcolor{brown}{Z_{x,c}}\,\textcolor{blue}{J_{x,c}} .
```

Eliminating $\textcolor{blue}{e_{x,\ell}}$ from a two-coil leg gives the
short-circuit form
$\textcolor{blue}{V^{\text{fr}}}-\textcolor{red}{N}\textcolor{blue}{V^{\text{to}}}
=(\textcolor{brown}{Z^{\text{fr}}}+\textcolor{red}{N}^2\textcolor{brown}{Z^{\text{to}}})\,\textcolor{blue}{J^{\text{fr}}}$.
A short-circuit test measures only that sum; the split between the two coils
is a modeling choice that the data model records explicitly. For three or more
coils on a leg a per-coil star is not always enough, and the
[n-winding page](n_winding.md) uses the general short-circuit matrix
$\textcolor{brown}{\mathbf{Z}_B}$.

**No-load (magnetizing) shunt.** A core-loss conductance and a magnetizing
susceptance, $\textcolor{brown}{Y_{0,x}}=\textcolor{red}{G_{0,x}}+\textcolor{brown}{j}\textcolor{red}{B_{0,x}}$.
The draft places it, as OpenDSS does, across the **terminals** of the coils of
one winding (winding 2, the to side, unless a subtype page says otherwise). It
adds a terminal current, not a coil current:

```math
\textcolor{blue}{I^{\text{sh}}}\ \text{at}\ (p_c,q_c):\quad
\pm\,\textcolor{brown}{Y_{0,x,c}}\,\textcolor{blue}{V_{x,c}},
```

$+$ at $p_c$ and $-$ at $q_c$. Because it sits outside the coil leakage, it is
driven by the terminal coil voltage $\textcolor{blue}{V_{x,c}}$, not by the EMF.
These are different circuits whenever $\textcolor{brown}{Z_{x,c}}\neq0$.

**Neutral grounding.** A wye winding whose shared neutral terminal $n$ is
earthed inside the transformer draws
$\textcolor{blue}{I^{\text{gr}}_{x,b,n}}=\textcolor{brown}{y^{\text{n}}_{x}}\,\textcolor{blue}{U_{b,n}}$
with $\textcolor{brown}{y^{\text{n}}_{x}}=1/(\textcolor{red}{R^{\text{n}}_x}+\textcolor{brown}{j}\textcolor{red}{X^{\text{n}}_x})$.

## 5. Tap

A tap changes the turns of one winding, the **tapped winding** (the from side
of the isolating subtypes). With a multiplier $\textcolor{red}{\tau_x}$
(or a variable $\tau_x$ when the tap is a decision), every coil of the tapped
winding has

```math
\textcolor{red}{U^{\text{nom}}_{x,c}}\to\textcolor{red}{\tau_x}\,\textcolor{red}{U^{\text{nom}}_{x,c}},
\qquad
\textcolor{brown}{Z_{x,c}}\to\textcolor{red}{\tau_x}^{2}\,\textcolor{brown}{Z_{x,c}} .
```

Leakage scales with the square of the turns, so the short-circuit impedance
referred to the tapped side scales with $\tau^2$, while referred to the untapped
side it is constant. The regulator subtypes are the exception: their leakage is
not rescaled with the tap (see their pages). When $\tau_x$ is a variable,
implementations write the leakage drop on the **untapped-side** current, so the
products stay quadratic in $(\tau_x,\textcolor{blue}{\mathbf{U}},\textcolor{blue}{\mathbf{J}})$.

## 6. Ratings

Two kinds of limits apply, with indices fixed per subtype on each page:

```math
\textcolor{blue}{J_{x,c}}\,\textcolor{blue}{J_{x,c}}^{*}\le(\textcolor{red}{I^{\max}_{x,c}})^2,
\qquad
|\textcolor{blue}{V_{x,c}}\,\textcolor{blue}{J_{x,c}}^{*}|\le \textcolor{red}{S^{\max}_x}/\textcolor{red}{n_x},
```

a current-magnitude circle per rated current and a nameplate cap per coil, with
$\textcolor{red}{n_x}$ the number of coils sharing the nameplate. A current
rating caps the quantity its field names (a coil current or a terminal current);
the subtype pages say which.

## 7. Recipe for a subtype

Every subtype page is the same four steps:

1. list the coils, their legs and their terminal pairs (incidence);
2. state the nominal coil voltages, hence the ratios;
3. place the leakage, the no-load shunt and any neutral grounding;
4. eliminate the leg variables and state the resulting equations, then the
   lossless limit.

## Implementation in BMOPFTools

The OPF realizes the eliminated equations of each subtype page in rectangular
coordinates, one real and one imaginary row per complex equality. Builders:
`_add_yy_transformer!`, `_add_center_tap_transformer!`,
`_add_yd_transformer!`, `_add_autotransformer!`,
`_add_open_delta_regulator!` in `ext/BMOPFOpfExt/transformer.jl`, and
`_add_nwinding_constraints!` in `ext/BMOPFOpfExt/nwinding.jl`. Per-unit
scaling, zone power bases and the ratings table are documented on
[Transformer equations in the OPF](../../opf_transformers.md); the nodal
admittance view is on [Transformer primitive admittance](../transformer-admittance.md).
`test/transformer_spec_equations_tests.jl` checks the equations on these pages
against solved OPF points.
