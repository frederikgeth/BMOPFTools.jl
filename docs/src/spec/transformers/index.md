# Transformer models: foundations

!!! note "Staging note"
    These pages are a draft staged in BMOPFTools for the Task Force
    specification. [Staging notes](staging.md) explains what is and is not
    proposed for the specification, how to carve the pages out, and which
    points need a Task Force decision.

These pages state every transformer subtype as **current–voltage equations**,
the form an optimization model stamps, not as a nodal admittance. The
equations on a page are meant to be sufficient on their own: an independent
implementer should be able to reproduce the terminal currents, the rated
currents and the exact voltage relations from them, including at the singular
boundaries.

This page defines the building blocks every subtype page uses: the coil, the
ideal core, the three loss elements, the tap, and the incidence that connects
coils to bus terminals. Each subtype page then only states *which* coils exist,
*how* they connect, and *where* the losses sit. Symbols follow the
[Notation](../notation.md) page: blue for complex variables, black for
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
| [Banks and composed connections](compositions.md) | built from the subtypes above | delta–delta, open wye–open delta, three-winding |
| [Lossless and degenerate cases](edge_cases.md) | all subtypes | not applicable |

## 1. Why current–voltage form

A nodal admittance writes the device as
$\textcolor{blue}{\mathbf{I}}=\textcolor{brown}{\mathbf{Y}}\textcolor{blue}{\mathbf{U}}$
with $\textcolor{brown}{\mathbf{Y}}$ built from inverted impedances. An ideal
coupling has no such form: at zero leakage $\textcolor{brown}{\mathbf{Y}}$ does
not exist. The current–voltage form keeps **one current variable per coil** and
writes Ohm's law across each leakage impedance, so every equation stays finite
when an impedance is zero. All lossless cases on these pages are therefore
ordinary members of each model, not special cases that need another formulation.
At a fixed tap the constitutive equalities are linear in the voltages and
currents. Power balances and thermal limits can still be nonlinear.

Two words are kept apart on these pages. A transformer is **lossless** when it
dissipates no active power: all resistances, the core-loss conductance and the
conductance of any internal neutral grounding are zero, while leakage reactance
and magnetizing susceptance may remain (the
[power balance](#Power-balance) makes this precise). It is **ideal**
in its **series coupling** when all leakage impedances vanish, giving exact
coil-voltage ratios. Excitation and neutral grounding are separate branches and
may still dissipate power. A partially ideal unit can also lack a terminal
admittance. A single zero-leakage mode suffices when it imposes an exact
relation on the terminal voltages.

### Assumptions

The models on these pages share the following assumptions. Anything outside
them is out of scope, not approximated.

- **Linear core.** No saturation, hysteresis or inrush; the no-load branch is a
  constant admittance.
- **Magnetically independent legs.** Each core leg has its own flux and its own
  ampere-turn balance. This is exact for a bank of physically separate
  single-phase units. For a three-phase unit on one core it is an
  approximation, the one OpenDSS makes and one suited to typical studies: it is
  closest for shell and five-limb cores, and least accurate for a three-limb
  core, which forces the three leg fluxes to sum to nearly zero and so has a low
  zero-sequence magnetizing impedance. Inter-leg coupling is not modeled.
- **No capacitance.** Winding and bushing capacitances are neglected.
- **Positive real ratios.** Nominal voltages and taps are positive; there is
  no negative ratio. A coil's orientation is fixed by its ordered terminal
  pair. A coil given by a **two-terminal** map is oriented first terminal
  minus second, so it is reversed by swapping the two terminals: `["n","a"]`
  is dotted at the neutral, as OpenDSS reads `bus.4.1`. A coil of a map with
  more than two terminals is oriented phase minus neutral, so a polyphase wye
  winding cannot be reversed as a whole (for example Yy6).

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
currents, as the figure shows for one coil of each kind.

![Left, a wye coil between a phase terminal and the neutral: its coil current is the terminal current. Right, a delta coil between two phase terminals: each terminal joins two coils, so its current is the difference of two coil currents.](assets/coil_incidence.svg)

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
  the terminal map lists no neutral (an implicit solid ground);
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
this is the familiar idealized winding pair:
$\textcolor{blue}{E^{\text{fr}}}=\textcolor{red}{N}\textcolor{blue}{E^{\text{to}}}$ and
$\textcolor{red}{N}\textcolor{blue}{J^{\text{fr}}}+\textcolor{blue}{J^{\text{to}}}=0$.

![Ideal winding pair: EMFs and coil currents referenced to the dotted ends.](assets/ideal_pair.svg)

The leg variable $\textcolor{blue}{e_{x,\ell}}$ is a modeling device. It can be
eliminated, and the subtype pages show the eliminated form, which is what an
implementation stamps.

**Which form is the reference.** The coil-and-core form (one EMF relation per
coil, one ampere-turn balance per leg) is the reference statement of each
model. The eliminated forms on the subtype pages are algebraically equivalent
rewrites of it, given because they have fewer variables; where a page shows two
eliminated forms, either may be implemented.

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

**No-load (magnetizing) shunt.** Each coil $c$ of one winding, the **excited
winding**, carries a core-loss conductance and a magnetizing susceptance
$\textcolor{brown}{Y_{0,x,c}}=\textcolor{red}{G_{0,x,c}}+\textcolor{brown}{j}\textcolor{red}{B_{0,x,c}}$
across its **terminals**. It adds a terminal current, not a coil current:

```math
\textcolor{blue}{I^{\text{sh}}}\ \text{at}\ (p_c,q_c):\quad
\pm\,\textcolor{brown}{Y_{0,x,c}}\,\textcolor{blue}{V_{x,c}},
```

$+$ at $p_c$ and $-$ at $q_c$. Because it sits outside the coil leakage, it is
driven by the terminal coil voltage $\textcolor{blue}{V_{x,c}}$, not by the EMF.
These are different circuits whenever $\textcolor{brown}{Z_{x,c}}\neq0$. A
negative $\textcolor{red}{B_{0}}$ is a lagging (inductive) magnetizing current.
The no-load power drawn by the unit is

```math
\textcolor{blue}{S_{0,x}}=\sum_{c}\textcolor{brown}{Y_{0,x,c}}^{*}\,\bigl|\textcolor{blue}{V_{x,c}}\bigr|^{2}.
```

The fields `g_no_load`, `b_no_load` map to the per-coil admittance differently
per subtype, and the excited winding differs too:

| Subtype | Excited winding | Per-coil admittance $\textcolor{brown}{Y_{0,x,c}}$ |
|---|---|---|
| `single_phase` | to coils | field value divided by the number of coil pairs |
| `center_tap` | leg 1 only | field value |
| `wye_delta` | delta (to) coils, phase-to-phase | field value divided by 3 |
| `delta_wye` | wye (to) coils, phase-to-neutral | field value divided by 3 |
| `n_winding` | coils of winding 2 | field value (already per coil) |
| regulators | from coil of each regulator | field value |

For the two-winding subtypes the field is therefore the **sum of the coil
admittances** of the excited winding, on that winding's coil-voltage base. It
is not a per-phase equivalent: the same field value draws three times the power
on a delta winding as on a wye winding of equal phase-to-phase voltage, because
a delta coil sees $\sqrt3$ times the voltage. That factor is physical and no
choice of field convention removes it. The isolating subtypes follow OpenDSS,
which places the exciting branch on winding 2.

**Explicit excited winding.** The object `no_load_shunt` selects the winding
directly. It is an alternative to `g_no_load`/`b_no_load`; a transformer that
carries both is invalid.

| Field | Type | Unit | Req. | Description |
|---|---|:--:|:--:|---|
| `no_load_shunt.winding` | integer | – | ✔ | one-based index of the excited winding |
| `no_load_shunt.g` | number | S | ✔ | conductance **per coil** of that winding, $\ge 0$ |
| `no_load_shunt.b` | number | S | ✔ | susceptance **per coil** of that winding |

Windings are numbered 1 (from) and 2 (to) for the two-winding subtypes, in
list order for `n_winding`, and 1 (HV coil), 2 (first half-winding, $t_1$ to
$t_n$), 3 (second half-winding, $t_n$ to $t_2$) for `center_tap`. Every coil
$c$ of the selected winding receives
$\textcolor{brown}{Y_{0,x,c}}=\texttt{g}+\textcolor{brown}{j}\,\texttt{b}$
across its terminal pair, with the incidence and the power formula above; for
an `open_delta_regulator` the coils are the two regulated phase pairs. The
value is per coil for every subtype, unlike the plain fields.

The two forms also differ in what the **rated current** contains. With the
plain fields, each subtype page states whether its rated terminal current
includes the excitation. With `no_load_shunt`, the excitation is an ordinary
shunt at the bus: it is outside every transformer current variable, so no
transformer current limit includes it.

**Neutral grounding.** A wye winding whose shared neutral terminal $n$ is
earthed inside the transformer draws
$\textcolor{blue}{I^{\text{gr}}_{x,b,n}}=\textcolor{brown}{y^{\text{n}}_{x}}\,\textcolor{blue}{U_{b,n}}$
with $\textcolor{brown}{y^{\text{n}}_{x}}=1/(\textcolor{red}{R^{\text{n}}_x}+\textcolor{brown}{j}\textcolor{red}{X^{\text{n}}_x})$.

### Power balance

With all currents into the device, the complex power the transformer takes
from its terminals is the sum of what its three loss elements absorb. For a
unit whose leakage is a set of coil impedances,

```math
\sum_t \textcolor{blue}{U_t}\,\textcolor{blue}{I_{x,t}}^{*}
=\sum_c \textcolor{brown}{Z_{x,c}}\,\bigl|\textcolor{blue}{J_{x,c}}\bigr|^{2}
+\sum_c \textcolor{brown}{Y_{0,x,c}}^{*}\,\bigl|\textcolor{blue}{V_{x,c}}\bigr|^{2}
+\sum_n \textcolor{brown}{y^{\text{n}}_{x,n}}^{*}\,\bigl|\textcolor{blue}{U_{n}}\bigr|^{2},
```

with $\textcolor{brown}{Z_{x,c}}$ each coil's leakage in its own ohms at its
actual turns. It follows in three steps from the equations above: the incidence
turns the terminal sum into $\sum_c\textcolor{blue}{V_{x,c}}\textcolor{blue}{J_{x,c}}^{*}$
plus the shunt and grounding terms; Ohm's law replaces
$\textcolor{blue}{V_{x,c}}$ by
$\textcolor{blue}{E_{x,c}}+\textcolor{brown}{Z_{x,c}}\textcolor{blue}{J_{x,c}}$;
and the ideal core removes $\sum_c\textcolor{blue}{E_{x,c}}\textcolor{blue}{J_{x,c}}^{*}$.
For an [n-winding](n_winding.md) unit, whose leakage is the matrix
$\textcolor{brown}{\mathbf{Z}_B}$ and not a set of coil impedances, the first
term is the quadratic form
$\sum_\ell \textcolor{blue}{\mathbf{i}_\ell}^{\text{H}}\,\textcolor{brown}{\mathbf{Z}_B}\,\textcolor{blue}{\mathbf{i}_\ell}$
in the referred currents of the non-reference windings on each leg.

The identity separates three properties that are easy to confuse.

- **Lossless device.** The real part of the right side vanishes for every
  operating point exactly when all $R=0$, $G_0=0$ and the grounding
  conductance is zero. Inductive leakage and magnetizing susceptance then
  still absorb reactive power; a resistive neutral earth is a loss.
- **Ideal coupling.** All $\textcolor{brown}{Z}=0$: the first term vanishes
  identically. The second and third terms remain, so an ideal coupling can
  still have core loss.
- **Well-posed network.** Not a property of this identity at all: it holds
  for every solution, including the non-unique ones of
  [Lossless and degenerate cases](edge_cases.md).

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
not rescaled with the tap (see their pages). When $\tau_x$ is a variable, the
leakage drop can be written so that every product stays quadratic in
$(\tau_x,\textcolor{blue}{\mathbf{U}},\textcolor{blue}{\mathbf{J}})$. The
simplest choice writes it on the **untapped-side** current, where the referred
leakage is constant. Where the drop is written on a tapped-side current, a
substitution keeps it quadratic: the ampere-turn balance in place of the
tap-scaled current ([split-phase](center_tap.md)), or the reciprocal of the
effective ratio as a second variable ([wye–delta](wye_delta.md)). Each subtype
page states its form.

## 6. Ratings

Each subtype page states its limits under two headings.
**Engineering bounds** are the physical limits below. **Cartesian variable
bounds** are boxes on the real and imaginary parts of a current variable,
$|\mathfrak{R}(\cdot)|,|\mathfrak{I}(\cdot)|\le\textcolor{red}{I^{\max}}$; they
are implied by the current circle and exist only to help a solver, so they are
placed only on a bare current variable that the circle already bounds.

Two kinds of engineering bounds apply, with indices fixed per subtype on each
page:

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
`_add_nwinding_constraints!` in `ext/BMOPFOpfExt/nwinding.jl`. What the
OPF does for every subtype (tap variables, the current-rating table, the
nameplate cap, neutral grounding, per-unit scaling and zero-impedance units)
is on [Transformers: implementation](../transformer.md#Implementation-in-BMOPFTools);
the nodal admittance view is on [Transformer primitive admittance](../transformer-admittance.md).
`test/transformer_spec_equations_tests.jl` checks the equations on these pages
against solved OPF points.
