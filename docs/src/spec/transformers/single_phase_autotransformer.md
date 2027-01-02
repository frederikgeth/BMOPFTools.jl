# Step-voltage regulator (`single_phase_autotransformer`)

A single-phase step-voltage regulator. Physically it is an autotransformer: a
series and a common winding share a bushing, so the source and regulated sides
are **galvanically connected**, unlike the isolating subtypes. The draft models
it at its terminals as a regulating winding pair with an effective ratio, plus
an explicit zero-impedance **bond** between the two sides' reference terminals.
The data model does not carry the series and common windings separately; their
effect is in the ratio and the equivalent leakage.
[From the two coils](#From-the-two-coils) derives the terminal model from them.
The subtype name is historical: it describes a regulator, not a general
autotransformer with a fixed large ratio or a tertiary winding.

!!! note "Staging note"
    The published specification does not cover regulators. This page records
    the BMOPFTools model. The ratio convention follows the 0.2.0 proposal and
    is listed among the [open points](staging.md#Open-points-for-Task-Force-review).

![Regulator as modeled: a regulating pair with ratio n_eff, the no-load shunt across the from terminals, and the bond between the two reference terminals.](assets/regulator.svg)

## 1. Data model

An entry under `transformer.single_phase_autotransformer`.

| Field | Type | Unit | Req. | Description |
|---|---|:--:|:--:|---|
| `bus_from`, `bus_to` | string | – | ✔ | source bus $i$, regulated bus $j$ |
| `terminal_map_from`, `terminal_map_to` | string[] | – | ✔ | `[phase, neutral]` (line-to-neutral) or `[phase, phase]` (line-to-line); a polarity-reversed `[neutral, phase]` is refused, because the series and common windings share the coil's return |
| `tap_ratio` | number | – | | regulation ratio $a$ (default 1): regulated volts per source volt for type B, source volts per regulated volt for type A |
| `tap_ratio_min`, `tap_ratio_max` | number | – | | free tap when `tap_ratio_min < tap_ratio_max` |
| `regulator_type` | string | – | | `"B"` (default, standard) or `"A"` |
| `r/x_series_from`, `r/x_series_to` | number | Ω | | equivalent leakage, from- and to-side ohms |
| `g_no_load`, `b_no_load` | number | S | | no-load admittance across the from (source-side) terminals |
| `no_load_shunt` | object | – | | alternative: `{winding, g, b}` on winding 1 (from) or 2 (to); see [Foundations §4](index.md#4.-Loss-elements) |
| `s_rating` | number | VA | | through rating |
| `i_max_from`, `i_max_to` | number[] | A | | first entry used |

`v_nom_*` fields play no part: the two sides share copper, so the regulator does
not change the voltage base.

## 2. Input symbols

| Field | Symbol | Notes |
|---|:--:|---|
| `tap_ratio` | $\textcolor{red}{a_x}$ (or $a_x$) | |
| `regulator_type` | $\textcolor{purple}{t_x}$ | |
| | $\textcolor{red}{n^{\text{eff}}_x}=1/\textcolor{red}{a_x}$ (type B), $\textcolor{red}{a_x}$ (type A) | effective from→to ratio |
| `r/x_series_from`, `r/x_series_to` | $\textcolor{brown}{Z^{\text{fr}}_x}$, $\textcolor{brown}{Z^{\text{to}}_x}$ | ohms at the nominal ratio; per-unit leakage constant on the tapped (regulated) winding's base, so their source-referred sum does not change with the tap |
| `g/b_no_load` | $\textcolor{brown}{Y_{0,x}}$ | |

## 3. Variables

One coil on each side, spanning $(p,q)$ where $q$ is the neutral (line-to-neutral)
or the second phase (line-to-line): coil currents $\textcolor{blue}{J^{\text{fr}}_x}$,
$\textcolor{blue}{J^{\text{to}}_x}$, coil voltages $\textcolor{blue}{V^{\text{fr}}_x}$,
$\textcolor{blue}{V^{\text{to}}_x}$, and, when both maps list a reference terminal,
the bond current $\textcolor{blue}{J^{\text{bond}}_x}$.

## 4. Equality constraints

### Regulating pair

The effective ratio couples the two coil voltages, less the drop over the
series impedance, and the two coil currents:

```math
\textcolor{blue}{V^{\text{fr}}_x}-\textcolor{red}{n^{\text{eff}}_x}\textcolor{blue}{V^{\text{to}}_x}
=\bigl(\textcolor{brown}{Z^{\text{fr}}_x}+\textcolor{brown}{Z^{\text{to}}_x}\bigr)\textcolor{blue}{J^{\text{fr}}_x},
\qquad
\textcolor{red}{n^{\text{eff}}_x}\,\textcolor{blue}{J^{\text{fr}}_x}+\textcolor{blue}{J^{\text{to}}_x}=0 .
```

The referral follows OpenDSS's convention: each winding's per-unit leakage is constant on that winding's tapped voltage base. A regulator's two-winding equivalent carries its tap on the regulated winding, tap $a$ for Type B ($n_\text{eff}=1/a$) and tap $1/a$ for Type A ($n_\text{eff}=a$). Either way the regulated winding's base voltage is its nominal voltage divided by $n_\text{eff}$, so its leakage is $Z^\text{to}/n_\text{eff}^2$ in ohms and $Z^\text{to}$ referred to the source side, where $Z^\text{fr}$ and $Z^\text{to}$ are the ohms at the nominal ratio. The source-referred series impedance $Z^\text{fr}+Z^\text{to}$ is therefore the same at every tap. This is a convention, adopted for parity with OpenDSS because per-tap impedance data are rarely available. A physical regulator's impedance is smallest at the neutral position and varies with tap position, usually by unpublished amounts; this model holds the source-referred leakage at its stated value. OpenDSS's physical series/common-winding (autotransformer) representation models that variation; this model does not claim to match it.
For a variable ratio the constraint stays quadratic, since
$\textcolor{red}{n^{\text{eff}}_x}$ multiplies only
$\textcolor{blue}{V^{\text{to}}_x}$.

### From the two coils

A step-voltage regulator has two coils on one core leg: a **common** (shunt)
coil of $N_c$ turns and a tapped **series** coil in the line between the source
terminal $S$ and the regulated terminal $L$. Let $\varepsilon$ be the series
turns in use divided by $N_c$, positive in the raise direction (a 32-step,
±10 % regulator has $\varepsilon=0.00625\times\text{step}$). Write
$\textcolor{blue}{J_c}$ for the common-coil current from its line end to the
reference terminal $q$, and $\textcolor{blue}{J_s}$ for the series-coil current
from $S$ to $L$. The ideal core of [Foundations §3](index.md#3.-The-ideal-core)
gives, for both types,

```math
\textcolor{blue}{U_S}-\textcolor{blue}{U_L}=-\varepsilon\,\textcolor{blue}{V_c},
\qquad
\textcolor{blue}{J_c}-\varepsilon\,\textcolor{blue}{J_s}=0 ,
```

with $\textcolor{blue}{V_c}$ the common-coil voltage. The two types differ in
where the common coil is connected.

| | Type B | Type A |
|---|---|---|
| common coil spans | $(L,q)$, the regulated side | $(S,q)$, the source side |
| coil voltage | $\textcolor{blue}{V_c}=\textcolor{blue}{V^{\text{to}}}$ | $\textcolor{blue}{V_c}=\textcolor{blue}{V^{\text{fr}}}$ |
| voltage relation | $\textcolor{blue}{V^{\text{fr}}}=(1-\varepsilon)\textcolor{blue}{V^{\text{to}}}$ | $\textcolor{blue}{V^{\text{to}}}=(1+\varepsilon)\textcolor{blue}{V^{\text{fr}}}$ |
| Kirchhoff at the shared node | $\textcolor{blue}{I_L}=\textcolor{blue}{J_c}-\textcolor{blue}{J_s}$, $\textcolor{blue}{I_S}=\textcolor{blue}{J_s}$ | $\textcolor{blue}{I_S}=\textcolor{blue}{J_c}+\textcolor{blue}{J_s}$, $\textcolor{blue}{I_L}=-\textcolor{blue}{J_s}$ |
| current relation | $(1-\varepsilon)\textcolor{blue}{I_S}+\textcolor{blue}{I_L}=0$ | $\textcolor{blue}{I_S}+(1+\varepsilon)\textcolor{blue}{I_L}=0$ |
| $\textcolor{red}{n^{\text{eff}}_x}$ | $1-\varepsilon$ | $1/(1+\varepsilon)$ |
| `tap_ratio` $\textcolor{red}{a_x}$ | $1/(1-\varepsilon)$ | $1/(1+\varepsilon)$ |
| core excitation | across the regulated side | across the source side |

In both columns the terminal relations are
$\textcolor{blue}{V^{\text{fr}}}=\textcolor{red}{n^{\text{eff}}_x}\textcolor{blue}{V^{\text{to}}}$
and $\textcolor{red}{n^{\text{eff}}_x}\textcolor{blue}{I_S}+\textcolor{blue}{I_L}=0$:
a regulating pair with a positive effective ratio. That is the model stated
above, with the two coils eliminated. Three consequences follow.

- **Ratio convention.** $\textcolor{red}{n^{\text{eff}}_x}=1/\textcolor{red}{a_x}$
  for type B and $\textcolor{red}{a_x}$ for type A, so `tap_ratio` is the
  regulated-to-source voltage ratio only for type B. For type A a `tap_ratio`
  above one **lowers** the regulated voltage.
- **Excitation.** The model places the no-load shunt across the from (source)
  terminals for both types. That is where the common coil sits for type A. For
  type B the common coil is on the regulated side, so the from-side placement
  moves the shunt across the ratio and the leakage: exact for an ideal unit at
  $\textcolor{red}{a_x}=1$, an approximation otherwise. `no_load_shunt` with
  `winding = 2` places it on the regulated side.
- **Leakage.** The series-coil leakage physically grows with the turns in use.
  The model keeps the source-referred leakage
  $\textcolor{brown}{Z^{\text{fr}}_x}+\textcolor{brown}{Z^{\text{to}}_x}$
  constant over the tap range.

The common-coil current $\textcolor{blue}{J_c}=\varepsilon\textcolor{blue}{J_s}$
is a small fraction of the through current, which is why the windings are rated
far below the through power. It returns at the reference terminal and is the
reason the model needs the bond below.

### Bond and terminal currents

When both maps list a reference terminal $q$, the shared bushing is the bond

```math
\textcolor{blue}{U_{i,q}}=\textcolor{blue}{U_{j,q}},
```

and the terminal currents are

```math
\textcolor{blue}{I_{x,i,p}}=\textcolor{blue}{J^{\text{fr}}_x}+\textcolor{brown}{Y_{0,x}}\textcolor{blue}{V^{\text{fr}}_x},
\quad
\textcolor{blue}{I_{x,i,q}}=-\bigl(\textcolor{blue}{J^{\text{fr}}_x}+\textcolor{brown}{Y_{0,x}}\textcolor{blue}{V^{\text{fr}}_x}\bigr)+\textcolor{blue}{J^{\text{bond}}_x},
\quad
\textcolor{blue}{I_{x,j,p}}=\textcolor{blue}{J^{\text{to}}_x},
\quad
\textcolor{blue}{I_{x,j,q}}=-\textcolor{blue}{J^{\text{to}}_x}-\textcolor{blue}{J^{\text{bond}}_x} .
```

Each coil returns at its own reference terminal and the bond carries what passes
between the buses on the shared conductor. If only one side lists a reference
terminal, both returns close there and there is no bond variable. The four
terminal currents sum to zero.

### Wye-connected bank

Three line-to-neutral regulators on a four-wire feeder share **one** neutral
conductor. Writing all three units with `[phase, neutral]` on both sides
states the bond $\textcolor{blue}{U_{i,n}}=\textcolor{blue}{U_{j,n}}$ three
times: three ideal conductors in parallel between the same two terminals. The
terminal voltages and the total neutral through-current are still unique, but
the three bond currents are determined only in total; how the total divides
between them is arbitrary (see the
[ideal-loop rule](edge_cases.md#Ideal-elements-in-a-loop)).

A bank needs **one** neutral bond. The construction below applies where the
source-side neutral is solidly earthed, as at a substation:

| Unit | `terminal_map_from` | `terminal_map_to` |
|---|---|---|
| phase 1 | `[1, n]` | `[1, n]` (carries the bond) |
| phase 2 | `[2, n]` | `[2]` |
| phase 3 | `[3, n]` | `[3]` |

A to map without a neutral is a coil to ground. Because the one bond holds the
regulated neutral at the earthed source neutral, that coil sees the same
voltage as a phase-to-neutral coil, and its return closes at the from-side
neutral, which the bond joins to the regulated neutral. The regulated-side
neutral terminal must not be perfectly grounded as well, since the bond would
then lie between two earthed terminals. If the shared neutral is **not** at
earth potential, a to coil referenced to ground is a different circuit, and
the three-unit bank has no encoding with this subtype.

### Lossless limit

With $\textcolor{brown}{Z^{\text{fr}}_x}=\textcolor{brown}{Z^{\text{to}}_x}=\textcolor{brown}{Y_{0,x}}=0$:
$\textcolor{blue}{V^{\text{fr}}_x}=\textcolor{red}{n^{\text{eff}}_x}\textcolor{blue}{V^{\text{to}}_x}$,
that is $\textcolor{blue}{V^{\text{to}}_x}=\textcolor{red}{a_x}\textcolor{blue}{V^{\text{fr}}_x}$
for type B. At $\textcolor{red}{a_x}=1$ the ideal regulator is a zero-impedance
connection of the two phase terminals. An ideal regulator in parallel with
another ideal path is subject to the
[ideal-loop rule](edge_cases.md#Ideal-elements-in-a-loop), at a fixed or a free tap.

## 5. Inequality constraints

### Engineering bounds

`i_max_from[1]` caps the from phase terminal current, excitation included;
`i_max_to[1]` caps the to coil current. The nameplate applies to the through
power. The bond has no rating.

```math
\textcolor{blue}{I_{x,i,p}}\,\textcolor{blue}{I_{x,i,p}}^{*}\le(\textcolor{red}{I^{\max}_{x,\text{fr}}})^2,
\qquad
\textcolor{blue}{J^{\text{to}}_x}\,\textcolor{blue}{J^{\text{to}}_x}^{*}\le(\textcolor{red}{I^{\max}_{x,\text{to}}})^2,
\qquad
\bigl|\textcolor{blue}{V^{\text{fr}}_x}\,\textcolor{blue}{J^{\text{fr}}_x}^{*}\bigr|\le\textcolor{red}{S^{\max}_x}.
```

When the tap is free, `tap_ratio_min` $\le a_x\le$ `tap_ratio_max`.

### Cartesian variable bounds

Optional boxes on the real and imaginary parts of
$\textcolor{blue}{J^{\text{to}}_x}$ and, without a no-load shunt, of
$\textcolor{blue}{J^{\text{fr}}_x}$, implied by their circles.

## Implementation in BMOPFTools

`_add_autotransformer!` with the shared `_add_regulating_winding!`. Because the
two buses share copper, the regulator does not change the per-unit voltage
base (see [Units and scaling](../../opf.md#Units-and-scaling)). The bond
current is the extra from-side current index 2. The tap variable, when free, is
$n^{\text{eff}}$ itself. The primitive admittance agrees with OpenDSS's
`YPrim` for a two-winding transformer tapped on winding 2 (tap $a$ for type B,
$1/a$ for type A) at taps 0.95 to 1.10.

A **redundant bond** has no voltage equation, and its current is fixed at zero.
A bond is redundant if perfect grounds and the bonds of other regulators already
hold its two terminals at one voltage: a bond between two perfectly grounded
terminals (as when an OpenDSS deck writes `bus=src.1.0` and `bus=reg.1.0`), and
all but one of the parallel bonds of a bank, where the first unit in name order
keeps the bond. Its voltage equation adds nothing and its current is
undetermined, which makes the optimality system singular. Between two perfectly
grounded terminals, zero is also the current of a bond with any small resistance,
and each coil then returns to the earth of its own side, as the isolated windings
of the OpenDSS equivalent do. The voltages, winding currents and losses do not
depend on the choice. The rule covers the straight-through phase of an
[open-delta regulator](open_delta_regulator.md) too.

A **loop that a bond closes with another ideal element** is refused with
`E.INT.IDEAL_LOOP`, by validation and by the model build. The other element is a
closed switch, a zero-impedance line or an ideal transformer. The usual case is a
regulator whose supply-side neutral is perfectly grounded, and whose load-side
neutral is not but is joined by a closed four-wire switch to a bus whose neutral
is: the neutral current can circulate through the bond, the switch and the earth.
A closed bypass switch that includes the neutral is another. Other loops of ideal
elements are refused as well (see
[Switches](../switch.md#Realisation)), because the case holds an element that can
be changed, and because the current reported for that element, and checked against
its rating, would be arbitrary. The Finding names the switch, line or transformer
and lists the regulators in `regulator_bonds`. Leave the neutral out of the
switch's or line's terminal maps, since the bond already ties it, or give the
element its impedance. Both give the voltages and winding currents of the same
circuit in OpenDSS (`test/regulator_bond_tests.jl`).
[`fix_case`](@ref) leaves the neutral out where that changes nothing else (see
[pass 8](@ref fix)).
[`collapse_closed_switches`](@ref) and [`simplify_network`](@ref) resolve a loop
through a switch by merging the two buses, which gives the same voltages but drops
the switch's current and rating, and can give other earth currents (see below).
They do not change a zero-impedance line, or a bypass switch across the regulator.

A **winding without leakage** is an ideal element too. Behind a closed bypass
switch on its phase, validation and the model build refuse it with
`E.INT.IDEAL_LOOP` at a fixed tap of one, and with a free tap whose range contains
one. The bypass holds the ratio at one, where the winding repeats the bypass and
the current around the two is undetermined. `free_taps` in the Finding gives the ratio,
and the other regulators with a free tap if the loop runs through several. Give the regulator its
leakage impedance, or open the bypass. `fix_case` reports the case and does not
change it. A regulator with leakage can be bypassed: the leakage then sets the
current.

A unit whose coil on one side has no reference terminal, as in the one-bond
wye bank, carries no bond. Its other side's reference terminal must be a
perfectly grounded terminal of its own bus; `solve_opf`, `solve_pf` and
[`ybus_passive`](@ref) refuse the unit otherwise. The check does not follow
closed switches or other units' bonds: a reference terminal earthed only through
them is refused, although both models would hold it at earth potential. For the one-bond bank with
leakage, the power-flow voltages satisfy KCL through the `ybus_passive` matrix
at the regulated phase terminals within 1e-7 of the load current
(`test/transformer_spec_equations_tests.jl`).

### [Ideal neutral paths](@id ideal-neutral-paths)

The bond and the perfect earths are exactly ideal in this model. When they form
parallel paths, no impedance says how the return current divides between them, so
the division is a **modeling convention**. Voltages, losses, and phase and winding
currents do not depend on it. The currents in the neutral poles, the bonds and the
earths do.

For one regulator with its supply neutral earthed, a closed four-wire switch behind
it, and an earthed neutral at the far side of the switch
(`test/data/regulator_bonds/regulator_switch.dss`):

| Model | Switch neutral (A) | Current at each of the two earths (A) |
|---|---|---|
| [`fix_case`](@ref): pole left out, the return passes through the earths and the bond | no pole (0) | 172.935 |
| [`collapse_closed_switches`](@ref) or [`simplify_network`](@ref): buses merged, bond redundant | no switch | 0.00 |
| OpenDSS: isolated windings, no bond | 172.935 | not compared |

Compare voltages, losses, and phase and winding currents with OpenDSS. Do not
compare, or check against a rating, the current of a neutral pole, a bond or an
earth on such a parallel path.
