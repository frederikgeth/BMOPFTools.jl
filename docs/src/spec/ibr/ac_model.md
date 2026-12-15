# Inverter-based resources

An **inverter-based resource (IBR)** is a source or sink connected to the AC
network through a power-electronic converter: a photovoltaic array, a battery, a
STATCOM, or a generic converter. It exchanges controllable active and reactive
power with the network within the converter's ratings, and it may follow a
control law that ties its reactive power, or caps its active power, as a
function of what it measures at its terminals.

The model is written in **current–voltage form**: one complex current per
converter coil, the voltage that coil spans, and their product as the coil
power. The control laws themselves are reusable objects, defined on the
[Control profiles](control_profile.md) page. Symbols are defined in
[Notation](../notation.md).

![The three converter topologies: one coil across a terminal pair, one coil per cyclic terminal pair, and one coil per phase returning to the neutral.](assets/ibr_topologies.svg)

## 1. Data model

An IBR is an entry of the top-level `ibr` object, keyed by its string ID $r$.

| Field | Type | Unit | Req. | Description |
|-------|------|:----:|:----:|-------------|
| `bus` | string | – | ✔ | Host bus ID $i$ |
| `terminal_map` | string[] | – | ✔ | Conductor→terminal map; its meaning depends on `topology` |
| `topology` | string | – | ✔ | `SINGLE_PHASE`, `THREE_LEG` or `FOUR_LEG` |
| `prime_mover` | string | – | ✔ | `PV`, `BATTERY`, `STATCOM`, `DSTATCOM` or `GENERIC`; descriptive, no equation depends on it |
| `s_max` | number[] | VA | ✔ | Apparent-power rating, one entry per coil |
| `p_min`, `p_max` | number[] | W | | Active-power bounds, one entry per coil; negative values are absorption |
| `q_min`, `q_max` | number[] | var | | Reactive-power bounds, one entry per coil |
| `i_max` | number[] | A | | Current-magnitude limits; see [Current limits](#Current-limits) |
| `p_avail` | number | W | | Available active power of the whole device; a base for the Volt-Watt law |
| `cost` | number[] | currency/kWh | | Linear price of injected energy, one entry per coil; for `THREE_LEG` see [§6](#6.-Properties-and-boundary-cases) |
| `control_profile` | string | – | | ID of a [control profile](control_profile.md) |
| `dc_link_coupled` | boolean | – | | The coils share one DC link; see [DC-link balance](#DC-link-balance) |
| `p_dc_min`, `p_dc_max` | number | W | | Bounds on the net active power when `dc_link_coupled`; each defaults to 0 |

!!! note "Staging note"
    `cost` is the field the published generator page calls `energy_cost_rate`.
    The fields that couple a converter to a DC network, the filter and
    grid-forming fields and the legacy `voltage_aggregation` field are not
    part of this draft; see the staging notes.

### Topology and coils

A **coil** is one independently controlled converter current path between two
points. Each coil $k$ has a **positive terminal** $p_k$ and a **reference**
$q_k$, both on bus $i$. The topology fixes the coils from the terminal map:

| `topology` | `terminal_map` | Coils | Coil $k$ spans |
|---|---|:--:|---|
| `SINGLE_PHASE` | two terminals $[p,q]$ | 1 | $p\to q$ |
| `THREE_LEG` | $n$ phase terminals $[t_1,\dots,t_n]$, normally $n=3$ | $n$ | $t_k\to t_{k+1}$, cyclically ($t_n\to t_1$) |
| `FOUR_LEG` | phase terminals and, optionally, one neutral terminal | one per phase | phase $k\to$ neutral; phase $k\to$ earth when the map has no neutral |

The second terminal of a `SINGLE_PHASE` unit may be a neutral (a
phase-to-neutral unit) or another phase (a phase-to-phase unit); the equations
do not distinguish them. Every per-coil array (`s_max`, `p_min`, `p_max`,
`q_min`, `q_max`, `cost`) has exactly one entry per coil, in coil order.

## 2. Input symbols

| Field | Symbol | Notes |
|-------|:------:|-------|
| `s_max` | $\textcolor{red}{S^{\max}_{r,k}}$ | per coil |
| `p_min`, `p_max` | $\textcolor{red}{P^{\min}_{r,k}},\ \textcolor{red}{P^{\max}_{r,k}}$ | per coil |
| `q_min`, `q_max` | $\textcolor{red}{Q^{\min}_{r,k}},\ \textcolor{red}{Q^{\max}_{r,k}}$ | per coil |
| `i_max` | $\textcolor{red}{I^{\max}_{r,k}}$, $\textcolor{red}{I^{\max}_{r,\text{n}}}$ | per coil, with an optional neutral entry for `FOUR_LEG` |
| `p_avail` | $\textcolor{red}{P^{\text{avail}}_{r}}$ | whole device |
| `p_dc_min`, `p_dc_max` | $\textcolor{red}{P^{\text{dc},\min}_{r}},\ \textcolor{red}{P^{\text{dc},\max}_{r}}$ | net of all coils |
| control profile | $\textcolor{red}{\mathrm{pf}_r}$, $f^{\text{VV}}_r$, $f^{\text{VW}}_r$ | see [Control profiles](control_profile.md) |

## 3. Variables

Each coil carries one complex current $\textcolor{blue}{J_{r,k}}$, positive when
it leaves the device at the coil's positive terminal and returns at its
reference. The coil voltage $\textcolor{blue}{V_{r,k}}$, the coil power
$\textcolor{blue}{S_{r,k}}=P_{r,k}+\textcolor{brown}{j}Q_{r,k}$ and the terminal
currents $\textcolor{blue}{I_{r,t}}$ follow from the equalities below. Powers are
positive when **injected** into the network, as for a generator.

## 4. Equality constraints

### Coil voltage

The coil voltage is the voltage of its positive terminal relative to its
reference:

```math
\textcolor{blue}{V_{r,k}}=\textcolor{blue}{U_{i,p_k}}-\textcolor{blue}{U_{i,q_k}},
```

with $\textcolor{blue}{U_{i,q_k}}=0$ when the reference is earth.

### Coil power

```math
\textcolor{blue}{S_{r,k}}=\textcolor{blue}{V_{r,k}}\,\textcolor{blue}{J_{r,k}}^{*}
=P_{r,k}+\textcolor{brown}{j}\,Q_{r,k}.
```

### Terminal currents

The current the device injects at terminal $t$ of the bus is the sum of the
coil currents that leave there, less those that return there:

```math
\textcolor{blue}{I_{r,t}}=\sum_{k:\,p_k=t}\textcolor{blue}{J_{r,k}}-\sum_{k:\,q_k=t}\textcolor{blue}{J_{r,k}} .
```

| `topology` | Terminal currents |
|---|---|
| `SINGLE_PHASE` | $\textcolor{blue}{I_{r,p}}=\textcolor{blue}{J_{r,1}}$, $\ \textcolor{blue}{I_{r,q}}=-\textcolor{blue}{J_{r,1}}$ |
| `THREE_LEG` | $\textcolor{blue}{I_{r,t_k}}=\textcolor{blue}{J_{r,k}}-\textcolor{blue}{J_{r,k-1}}$, indices cyclic |
| `FOUR_LEG` with a neutral | $\textcolor{blue}{I_{r,k}}=\textcolor{blue}{J_{r,k}}$ at phase $k$, $\ \textcolor{blue}{I_{r,\text{n}}}=-\sum_k\textcolor{blue}{J_{r,k}}$ at the neutral |
| `FOUR_LEG` without a neutral | $\textcolor{blue}{I_{r,k}}=\textcolor{blue}{J_{r,k}}$ at phase $k$; the sum returns through earth |

These are injections. Because the bus convention counts currents leaving the bus
as positive (see [Notation](../notation.md#Currents)), they enter the bus current
balance with a **minus** sign, like a generator's (see
[Buses](../bus.md#Kirchhoff's-current-law)).

The terminal currents of every topology but the earth-referenced `FOUR_LEG` sum
to zero, and the power delivered at the terminals equals the sum of the coil
powers:

```math
\sum_t\textcolor{blue}{U_{i,t}}\,\textcolor{blue}{I_{r,t}}^{*}=\sum_k\textcolor{blue}{S_{r,k}} .
```

### Reactive-power control law

At most one of the following equalities applies to each coil. It is selected by
the device's [control profile](control_profile.md), which carries at most one
reactive law.

- **Dispatchable** (no profile, or a profile with no reactive law): no equality.
  Reactive power is free within the inequalities of §5.
- **Constant power factor** $\textcolor{red}{\mathrm{pf}_r}$, with
  $0<|\textcolor{red}{\mathrm{pf}_r}|\le1$:

```math
\textcolor{red}{\mathrm{pf}_r}\;Q_{r,k}+\sqrt{1-\textcolor{red}{\mathrm{pf}_r}^{2}}\;P_{r,k}=0 .
```

  This is the line $Q_{r,k}=-\operatorname{sign}(\textcolor{red}{\mathrm{pf}_r})\tan(\arccos|\textcolor{red}{\mathrm{pf}_r}|)\,P_{r,k}$
  through the origin. While the coil generates ($P_{r,k}>0$), a positive
  $\textcolor{red}{\mathrm{pf}_r}$ absorbs reactive power and a negative one
  injects it.

- **Volt-VAr**: reactive power follows the monitored voltage magnitude
  $\textcolor{blue}{U^{\text{mon}}_{r,k}}$ through the piecewise-linear function
  $f^{\text{VV}}_r$:

```math
Q_{r,k}=\textcolor{red}{S^{\max}_{r,k}}\;f^{\text{VV}}_r\bigl(\textcolor{blue}{U^{\text{mon}}_{r,k}}\bigr).
```

  The function and the monitored voltage are defined on the
  [Control profiles](control_profile.md) page.

A control law **adds** an equality. It does not replace the reactive-power
bounds of §5, and the bounds do not clip it: a law that asks for more than the
bounds allow leaves no feasible point.

## 5. Inequality constraints

### Cartesian variable bounds

The current circle below implies
$|\mathfrak{R}(\textcolor{blue}{J_{r,k}})|,\,|\mathfrak{I}(\textcolor{blue}{J_{r,k}})|\le\textcolor{red}{I^{\max}_{r,k}}$.
The model states no separate box on an IBR coil current, unlike on a generator
current, so these bounds hold only through the circle.

### Engineering bounds

**Active and reactive power**, for each declared bound:

```math
\textcolor{red}{P^{\min}_{r,k}}\le P_{r,k}\le\textcolor{red}{P^{\max}_{r,k}},
\qquad
\textcolor{red}{Q^{\min}_{r,k}}\le Q_{r,k}\le\textcolor{red}{Q^{\max}_{r,k}} .
```

**Apparent power**, the converter rating:

```math
P_{r,k}^{2}+Q_{r,k}^{2}\le\bigl(\textcolor{red}{S^{\max}_{r,k}}\bigr)^{2}.
```

**Volt-Watt**: a voltage-dependent cap on active power, in addition to
$\textcolor{red}{P^{\max}_{r,k}}$, so that the tighter of the two applies:

```math
P_{r,k}\le\textcolor{red}{P^{\text{base}}_{r,k}}\;f^{\text{VW}}_r\bigl(\textcolor{blue}{U^{\text{mon}}_{r,k}}\bigr).
```

The base $\textcolor{red}{P^{\text{base}}_{r,k}}$ is
$\textcolor{red}{S^{\max}_{r,k}}$, $\textcolor{red}{P^{\max}_{r,k}}$ or
the coil's share of $\textcolor{red}{P^{\text{avail}}_{r}}$, as the
profile selects. The share is in proportion to the coils' $\textcolor{red}{S^{\max}_{r,k}}$,
and equal when the ratings are missing or sum to zero (the weights $w_{r,k}$ of
[Control profiles](control_profile.md)); the device must declare the input its profile selects. It is a
cap, not a setpoint: the coil may produce less. The cap is an inequality on
$P_{r,k}$ and composes with either reactive law.

#### Current limits

A current limit bounds a current magnitude,

```math
\textcolor{blue}{J_{r,k}}\,\textcolor{blue}{J_{r,k}}^{*}\le\bigl(\textcolor{red}{I^{\max}_{r,k}}\bigr)^{2}.
```

Because $|\textcolor{blue}{S_{r,k}}|=|\textcolor{blue}{V_{r,k}}|\,|\textcolor{blue}{J_{r,k}}|$,
a current limit makes the available apparent power fall in proportion to the
voltage, where the apparent-power rating alone would hold it constant. The
entries of `i_max` depend on the topology:

| `topology` | `i_max` entries | Bounded current |
|---|---|---|
| `SINGLE_PHASE` | one or two | the single coil current, at the smaller entry (the two terminals carry the same current) |
| `THREE_LEG` | one per coil | the coil current $\textcolor{blue}{J_{r,k}}$, **not** the conductor current $\textcolor{blue}{I_{r,t_k}}$ |
| `FOUR_LEG` | one per phase, then optionally one for the neutral | each phase current; the neutral entry bounds $\bigl\lvert\sum_k\textcolor{blue}{J_{r,k}}\bigr\rvert\le\textcolor{red}{I^{\max}_{r,\text{n}}}$ |

Under unbalanced operation the neutral of a `FOUR_LEG` converter can carry more
current than any phase (up to the sum of the phase magnitudes), so a
phases-only `i_max` leaves the neutral conductor unrated; validation reports
it as `W.INT.IMAX_NO_NEUTRAL`.

#### DC-link balance

When `dc_link_coupled` is true, the coils draw from one DC link and their
active powers are tied by its net balance:

```math
\textcolor{red}{P^{\text{dc},\min}_{r}}\le\sum_kP_{r,k}\le\textcolor{red}{P^{\text{dc},\max}_{r}} .
```

The individual $P_{r,k}$ then need not have one sign: the converter can take
active power from one phase and return it on another. With both bounds zero,
which is the default and the case of a STATCOM, the sum is an equality and the
device exchanges no net active power with the network. That is a **lossless**
model of steady-state transfer between phases: a physical converter draws a
small net active power to cover its losses, which a negative
$\textcolor{red}{P^{\text{dc},\min}_{r}}$ admits.

## 6. Properties and boundary cases

**Zero active power and unity power factor.** At $P_{r,k}=0$ the constant-power-factor
law gives $Q_{r,k}=0$; it never fixes a reactive setpoint on its own. At
$|\textcolor{red}{\mathrm{pf}_r}|=1$ it reduces to $Q_{r,k}=0$. For a coil that
absorbs ($P_{r,k}<0$, a charging battery) the same line reverses the reactive
direction: a positive $\textcolor{red}{\mathrm{pf}_r}$ then injects reactive
power.

**A `THREE_LEG` converter has one more coil than independent terminal
current.** Its three terminal currents sum to zero, so two are independent,
while it has three coil currents. Adding the same current
$\textcolor{blue}{J_0}$ to every coil changes no terminal current. It also
leaves the total power unchanged, because the coil voltages sum to zero around
the cycle:

```math
\sum_k\textcolor{blue}{V_{r,k}}\bigl(\textcolor{blue}{J_{r,k}}+\textcolor{blue}{J_0}\bigr)^{*}
=\sum_k\textcolor{blue}{S_{r,k}}+\Bigl(\sum_k\textcolor{blue}{V_{r,k}}\Bigr)\textcolor{blue}{J_0}^{*}
=\sum_k\textcolor{blue}{S_{r,k}} .
```

Only the split of that total over the coils changes: coil $k$ gains
$\mathfrak{R}\{\textcolor{blue}{V_{r,k}}\textcolor{blue}{J_0}^{*}\}$. With a
price $c_k$ per coil, the cost of the same terminal operating point therefore
changes by

```math
\sum_k c_k\,\mathfrak{R}\bigl\{\textcolor{blue}{V_{r,k}}\,\textcolor{blue}{J_0}^{*}\bigr\}
=\mathfrak{R}\Bigl\{\textcolor{blue}{J_0}^{*}\sum_k c_k\,\textcolor{blue}{V_{r,k}}\Bigr\},
```

which is zero for every $\textcolor{blue}{J_0}$ only when the prices are equal.
Unequal `cost` entries on a `THREE_LEG` converter let an optimization lower
its objective without changing any terminal voltage, terminal current or net
injection; a price on delivered energy needs equal entries. The coil quantities of a
`THREE_LEG` converter are therefore a parametrization, not three physical
branches: per-coil power bounds and per-coil current limits constrain the
parametrization, and the network determines the coil currents only when the
coil powers are otherwise fixed. A conductor current is the difference of two
coil currents and can reach $\sqrt3$ times a balanced coil current.

**A `THREE_LEG` converter injects no zero-sequence current**, since its
terminal currents sum to zero. A `FOUR_LEG` converter with a neutral can: its
neutral returns $-\sum_k\textcolor{blue}{J_{r,k}}$.

**An earth-referenced `FOUR_LEG` converter** (no neutral in the terminal map)
returns the sum of its coil currents through earth, not through any conductor
of the bus.

**A coil across zero voltage** exchanges no power whatever its current:
$P_{r,k}=Q_{r,k}=0$ for every $\textcolor{blue}{J_{r,k}}$. Bounds and laws that
admit the origin stay feasible, for example $0\le P_{r,k}\le
\textcolor{red}{P^{\max}_{r,k}}$; there is no feasible point only when a bound
or a control law excludes it. The power equation then leaves the coil current
free, and the current is determined, if at all, by the current balance of the
bus or by a current limit.

**Volt-Watt does not dispatch.** The law lowers the ceiling on active power as
the voltage rises. Whether the coil operates at the ceiling is decided by the
rest of the problem: the objective in an optimal power flow, or a fixed
active-power setpoint in a power flow.

**A zero rating.** $\textcolor{red}{S^{\max}_{r,k}}=0$ forces
$\textcolor{blue}{S_{r,k}}=0$ and makes the Volt-VAr law read $Q_{r,k}=0$.
A zero current rating likewise forces the coil current to zero. Both are
single feasible points, not empty sets; only a negative rating leaves no
operating point.

## Implementation in BMOPFTools

`_add_ibr_variables!` and `_add_ibr_constraints!` in
`ext/BMOPFOpfExt/ibr.jl` build the model; the rules that read an `ibr` record
(coils, active laws, bases) are shared with validation in
`src/validation/ibr_rules.jl`.

- **Rectangular form.** With `cri`, `cii` the real and imaginary coil current,
  the coil power is stamped as $P=V^{r}\,\text{cri}+V^{i}\,\text{cii}$ and
  $Q=V^{i}\,\text{cri}-V^{r}\,\text{cii}$. Results report `cri`, `cii`, `pg`
  and `qg` per coil, keyed by the coil's positive terminal.
- **Smoothed curves.** The piecewise-linear laws are stamped with a smooth
  hinge (softplus by default) of width
  $\varepsilon=\texttt{volt\_var\_watt\_eps}\times$ the mean breakpoint, so the
  corners are differentiable. With the default `volt_var_watt_eps = 2e-3` the
  result differs from the exact function by up to about
  $\varepsilon\ln2$ times the segment slope at a breakpoint and by a negligible
  amount a few $\varepsilon$ away from it. The monitored magnitude is an
  auxiliary variable $u\ge0$ with $u^2=|V|^2$.
- **Power flow.** `solve_pf` omits the apparent-power circle and the current
  limits; the power and control equalities remain.
- **Laws not applied.** A `THREE_LEG` converter carries no Volt-VAr or
  Volt-Watt law, and a profile with both a power factor and a curve uses the
  power factor and drops the curve, a Volt-Watt cap included. Curve variants the builder does not support (see
  [Control profiles](control_profile.md#Implementation-in-BMOPFTools)) leave
  the coil with its bounds only. Each case warns.
- **Redundant equalities.** When static bounds already imply a law (a coil
  pinned at $Q=0$ under a unity power factor; a DC-link balance implied by
  pinned coil powers), the builder does not stamp the law a second time.
- **Entries.** A per-coil bound vector of the wrong length, a `SINGLE_PHASE`
  map with fewer than two terminals and an unknown topology are rejected with
  an `ArgumentError`. A `THREE_LEG` map of two terminals is reported
  (`W.SPEC.INV_TMAP_ARITY`) and built as **one** line-to-line coil, as a
  two-terminal `DELTA` generator or load is: one P/Q/cost entry, and the tighter
  of the two current ratings bounds the one current. Walking the two terminals
  cyclically would give two antiparallel coils whose difference circulates
  unseen by any terminal.
- **Fields outside these pages.** `dc_bus` and the other `dc_*` fields couple
  the converter to a DC network ([DC networks](../dc.md)) and then replace the
  DC-link balance. A minimum-power-factor policy is configured in `extras`
  ([Minimum power factor for generation](@ref)). `voltage_aggregation` is a
  legacy override of the profile's aggregation. `r_filter`, `x_filter`,
  `b_filter_shunt`, `grid_forming` and `v_ref_internal` are accepted by the
  schema and not used by the builder. `time_series` is on the
  [Time series](../timeseries.md) page.
- **Objective.** `cost` is priced per coil for every topology, so unequal
  entries on a `THREE_LEG` converter are subject to the redundant-mode effect
  of §6; nothing warns.
- **Solution check.** `solution_check` reads the same coils, monitored voltage
  and current limits as the builder, including the smaller `i_max` entry of a
  `SINGLE_PHASE` unit and the neutral entry of a `FOUR_LEG` unit.
- **Defaults.** Augmentation derives a missing `p_max` from `p_avail`, split
  over the coils by the rule of the Volt-Watt `P_AVAILABLE` base
  ([Control profile](control_profile.md)). It fills
  missing DC-link bounds with $0/0$ for a STATCOM; for any other device the
  upper bound is `p_avail`, else the sum of `p_max` when that is declared,
  else zero. The builder itself reads a missing DC-link bound as zero.
