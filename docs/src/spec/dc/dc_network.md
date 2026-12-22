# DC networks

A **DC network** is a set of DC buses joined by resistive conductors, with
loads, sources and earthing points, that exchanges power with the AC network
through [AC/DC converters](converter.md). It describes a low- or medium-voltage
DC feeder, the DC side of a back-to-back converter station, or a DC tie between
two AC feeders.

A DC quantity has a sign and no angle. Every DC terminal has one real voltage,
measured to earth, and every conductor one real current. The model is written
in **current–voltage form**, like the AC elements: one current per conductor or
device port, Ohm's law per conductor, and a current balance at every terminal.
Symbols are defined in [Notation](../notation.md).

![Three DC bus arrangements: a single pole with earth return, a pole with a metallic return, and a bipole with two poles and a metallic return.](assets/dc_bus_arrangements.svg)

## 1. Data model

Five top-level objects describe the network. Each is keyed by a string ID.

### `dc_bus`

A DC bus $d$ is a set of one, two or three named terminals.

| Field | Type | Unit | Req. | Description |
|-------|------|:----:|:----:|-------------|
| `terminal_names` | string[] | – | ✔ | Ordered terminal names, one to three |
| `pole` | object | – | | Role of each terminal: `POSITIVE`, `NEGATIVE` or `METALLIC_RETURN` |
| `perfectly_grounded_terminals` | string[] | – | | Terminals held at earth potential |
| `v_dc_nom` | number[] | V | | Signed nominal voltage to earth, one entry per terminal |
| `v_dc_min`, `v_dc_max` | number[] | V | | Signed bounds on the voltage to earth, one entry per terminal |
| `vdc_ln_min`, `vdc_ln_max` | number | V | | Bounds on the pole-to-return voltage magnitude |
| `vdc_ll_min`, `vdc_ll_max` | number | V | | Bounds on the pole-to-pole voltage magnitude |

| Terminals | Arrangement | Typical roles |
|:--:|---|---|
| 1 | single pole, earth return | `POSITIVE` or `NEGATIVE` |
| 2 | pole and metallic return, or two poles | `POSITIVE` and `METALLIC_RETURN`; or `POSITIVE` and `NEGATIVE` |
| 3 | bipole | `POSITIVE`, `NEGATIVE` and `METALLIC_RETURN` |

### `dc_branch`

A DC branch $\ell$ joins two DC buses with one to three conductors.

| Field | Type | Unit | Req. | Description |
|-------|------|:----:|:----:|-------------|
| `dc_bus_from`, `dc_bus_to` | string | – | ✔ | End buses |
| `terminal_map_from`, `terminal_map_to` | string[] | – | ✔ | Terminal of each conductor at either end; equal lengths |
| `r` | number[] | Ω | ✔ | Resistance of each conductor, $\ge0$ |
| `i_max` | number[] | A | | Current-magnitude limit of each conductor |
| `p_max` | number | W | | Power limit of the branch; see [§5](#5.-Inequality-constraints) |

### `dc_grounding`

A DC grounding connects one terminal to earth.

| Field | Type | Unit | Req. | Description |
|-------|------|:----:|:----:|-------------|
| `dc_bus` | string | – | ✔ | Bus |
| `terminal` | string | – | ✔ | Terminal that is earthed |
| `r` | number | Ω | | Resistance to earth, $\ge0$; zero or absent is a perfect grounding |

### `dc_load` and `dc_source`

A DC load draws a constant power across a **port**: an ordered pair of
terminals of one bus, or one terminal and earth. A DC source injects power
across a port.

| Field | Type | Unit | Req. | Description |
|-------|------|:----:|:----:|-------------|
| `dc_bus` | string | – | ✔ | Bus |
| `terminal_map` | string[] | – | ✔ | The port: two terminals $[p,q]$, or one terminal $[p]$ with earth as the second |
| `p` | number | W | load ✔ | Power drawn (load) or injected (source) |
| `p_min`, `p_max` | number | W | | Source only: bounds on a dispatchable injection |

## 2. Input symbols

| Field | Symbol | Notes |
|-------|:------:|-------|
| `r` (branch) | $\textcolor{red}{R_{\ell,k}}$ | per conductor $k$ |
| `i_max` | $\textcolor{red}{I^{\max}_{\ell,k}}$ | per conductor |
| `p_max` (branch) | $\textcolor{red}{P^{\max}_{\ell}}$ | per branch |
| `r` (grounding) | $\textcolor{red}{R^{\text{g}}_{g}}$ | per grounding $g$ |
| `v_dc_min`, `v_dc_max` | $\textcolor{red}{U^{\min}_{d,t}},\ \textcolor{red}{U^{\max}_{d,t}}$ | signed, per terminal |
| `vdc_ln_min`, `vdc_ln_max` | $\textcolor{red}{U^{\text{ln},\min}_{d}},\ \textcolor{red}{U^{\text{ln},\max}_{d}}$ | magnitudes |
| `vdc_ll_min`, `vdc_ll_max` | $\textcolor{red}{U^{\text{ll},\min}_{d}},\ \textcolor{red}{U^{\text{ll},\max}_{d}}$ | magnitudes |
| `p` (load) | $\textcolor{red}{P_{x}}$ | drawn |
| `p`, `p_min`, `p_max` (source) | $\textcolor{red}{P_{x}}$, $\textcolor{red}{P^{\min}_{x}}$, $\textcolor{red}{P^{\max}_{x}}$ | injected |

## 3. Variables

| Variable | Meaning |
|:--:|---|
| $\textcolor{blue}{U_{d,t}}\in\mathbb{R}$ | voltage of terminal $t$ of DC bus $d$, relative to earth |
| $\textcolor{blue}{I_{\ell,k}}\in\mathbb{R}$ | current of conductor $k$ of branch $\ell$, positive from the `from` end to the `to` end |
| $\textcolor{blue}{I_{x}}\in\mathbb{R}$ | port current of load or source $x$ |
| $\textcolor{blue}{P_{x}}\in\mathbb{R}$ | power of a dispatchable source $x$ |
| $\textcolor{blue}{I^{\text{e}}_{d,t}}\in\mathbb{R}$ | current from a perfectly grounded terminal into earth |

The **port voltage** of a device with port $[p,q]$ on bus $d$ is

```math
\textcolor{blue}{U_{x}}=\textcolor{blue}{U_{d,p}}-\textcolor{blue}{U_{d,q}},
```

with $\textcolor{blue}{U_{d,q}}=0$ when the port has one terminal and its
second side is earth.

## 4. Equality constraints

### Ohm's law

For conductor $k$ of branch $\ell$, between terminal $s_k$ of bus $i$ and
terminal $t_k$ of bus $j$:

```math
\textcolor{blue}{U_{i,s_k}}-\textcolor{blue}{U_{j,t_k}}=\textcolor{red}{R_{\ell,k}}\,\textcolor{blue}{I_{\ell,k}} .
```

The conductors of a branch are not coupled to one another. With
$\textcolor{red}{R_{\ell,k}}=0$ the conductor is ideal: its two ends are at one
voltage and its current follows from the current balance.

### Loads and sources

A load draws its power across its port, and a source injects its power:

```math
\textcolor{blue}{U_{x}}\,\textcolor{blue}{I_{x}}=\textcolor{red}{P_{x}}\quad\text{(load)},
\qquad
\textcolor{blue}{U_{x}}\,\textcolor{blue}{I_{x}}=\textcolor{blue}{P_{x}}\quad\text{(source)} .
```

The current of a load leaves the bus at the first terminal of its port and
returns at the second. The current of a source enters the bus at the first
terminal and leaves at the second. A source without bounds injects the fixed
$\textcolor{red}{P_{x}}$.

### Grounding

A perfectly grounded terminal is at earth potential,

```math
\textcolor{blue}{U_{d,t}}=0,
```

and exchanges the free current $\textcolor{blue}{I^{\text{e}}_{d,t}}$ with
earth. A terminal grounded through a resistance sends

```math
\textcolor{blue}{I^{\text{e}}_{g}}=\frac{\textcolor{blue}{U_{d,t}}}{\textcolor{red}{R^{\text{g}}_{g}}}
```

into earth.

### Current balance

At every terminal $t$ of every DC bus $d$, the currents that leave the
terminal sum to zero:

```math
\sum_{\substack{\ell,k:\\ \text{from}=(d,t)}}\textcolor{blue}{I_{\ell,k}}
-\sum_{\substack{\ell,k:\\ \text{to}=(d,t)}}\textcolor{blue}{I_{\ell,k}}
+\sum_{x}\sigma_{x,t}\,\textcolor{blue}{I_{x}}
+\sum_{g\text{ at }(d,t)}\textcolor{blue}{I^{\text{e}}_{g}}
+\textcolor{blue}{I^{\text{e}}_{d,t}}=0 .
```

The third sum runs over the loads, sources and converters with a port on the
bus. The sign $\sigma_{x,t}$ is

| Device | First terminal of the port | Second terminal |
|---|:--:|:--:|
| load | $+1$ | $-1$ |
| source | $-1$ | $+1$ |
| [converter](converter.md) | $+1$ | $-1$ |

and zero at a terminal outside the port. The last term is present only at a
perfectly grounded terminal.

Earth is one node, common to every grounding and to the second side of every
one-terminal port. Its own balance is implied by those of the terminals and is
not written.

## 5. Inequality constraints

**Terminal voltage**, signed, for each declared bound:

```math
\textcolor{red}{U^{\min}_{d,t}}\le\textcolor{blue}{U_{d,t}}\le\textcolor{red}{U^{\max}_{d,t}} .
```

A negative pole has negative bounds. The interval of a perfectly grounded
terminal must contain zero; one that excludes zero contradicts the grounding.

**Pole-to-return voltage.** With $m$ the return terminal, the terminal whose
role is `METALLIC_RETURN`, and $t$ any other terminal of the bus:

```math
\textcolor{red}{U^{\text{ln},\min}_{d}}\le\pm\bigl(\textcolor{blue}{U_{d,t}}-\textcolor{blue}{U_{d,m}}\bigr)\le\textcolor{red}{U^{\text{ln},\max}_{d}},
```

with the plus sign for a `POSITIVE` terminal and the minus sign for a
`NEGATIVE` one.

**Pole-to-pole voltage**, between the `POSITIVE` terminal $p$ and the
`NEGATIVE` terminal $q$:

```math
\textcolor{red}{U^{\text{ll},\min}_{d}}\le\textcolor{blue}{U_{d,p}}-\textcolor{blue}{U_{d,q}}\le\textcolor{red}{U^{\text{ll},\max}_{d}} .
```

The roles give each difference its sign, so both bounds are linear in the
voltages. Both therefore need the roles they refer to.

**Conductor current:**

```math
-\textcolor{red}{I^{\max}_{\ell,k}}\le\textcolor{blue}{I_{\ell,k}}\le\textcolor{red}{I^{\max}_{\ell,k}} .
```

**Branch power**, on the first conductor and its `from`-end voltage to earth:

```math
\bigl\lvert\textcolor{blue}{U_{i,s_1}}\,\textcolor{blue}{I_{\ell,1}}\bigr\rvert\le\textcolor{red}{P^{\max}_{\ell}} .
```

**Source dispatch:**

```math
\textcolor{red}{P^{\min}_{x}}\le\textcolor{blue}{P_{x}}\le\textcolor{red}{P^{\max}_{x}} .
```

## 6. Properties and boundary cases

**Every connected DC network needs a path to earth.** The equations other than
the grounding ones contain only voltage differences within the network, or,
for a one-terminal port, voltages to earth. Without a grounding and without a
one-terminal port, adding a constant to every terminal voltage changes
nothing, and the voltages to earth are undetermined. A path to earth is
necessary but not always sufficient: a one-terminal port at constant power
states $U\,I=P$, which leaves $U$ free when its current is zero, as it always
is at $P=0$ and as Kirchhoff's current law forces when it is the only path to
earth. A grounding, or a converter that holds its one-terminal port voltage,
fixes the voltage at any current.

**One grounding carries no current.** With a single grounding and no
one-terminal port, no path closes through earth and the earth current is zero:
the grounding fixes the voltages and nothing else. Earth current can flow
only when there are two or more earth connections, and then its value depends
on the operating point; it can be zero. For passive groundings at the two
ends of a metallic return, a bipole returns its unbalance partly in the
metallic conductor and partly in earth, in inverse proportion to the
resistances of the two paths.

**The metallic return is not at earth potential** away from its grounding. It
rises by its resistance times the return current. A signed bound on the return
terminal limits that rise.

**A balanced bipole has no return current.** With equal and opposite pole
currents the return conductor carries none, and the bus behaves as two
monopoles in series.

**Loss.** The power dissipated in a branch is

```math
\sum_k\bigl(\textcolor{blue}{U_{i,s_k}}-\textcolor{blue}{U_{j,t_k}}\bigr)\,\textcolor{blue}{I_{\ell,k}}
=\sum_k\textcolor{red}{R_{\ell,k}}\,\textcolor{blue}{I_{\ell,k}}^{2}\ \ge0,
```

and the power injected by the sources and the converters equals the power
drawn by the loads plus the losses in the conductors and the grounding
resistances.

**A loop of ideal conductors** leaves a circulating current undetermined:
Ohm's law gives no relation between the currents around the loop. Two
perfectly grounded terminals joined by an ideal conductor form such a loop
through earth.

**A constant-power device across zero voltage** has no solution unless its
power is zero.

**A constant-power load behind a resistance** can have two operating points.
Fed from a voltage $E>0$ through a resistance $R>0$, a load at voltage $U$
draws $P=U\,(E-U)/R$. For $0<P<E^{2}/(4R)$ there are two positive solutions,

```math
U=\tfrac12\Bigl(E\pm\sqrt{E^{2}-4RP}\Bigr),
```

one at high voltage and low current and one at low voltage and high current.
They coincide at $P=E^{2}/(4R)$, the most the supply can deliver, and there is
none beyond. A load directly across a held voltage ($R=0$) has that one
voltage. A lower bound on the load voltage selects the high solution only if
it lies between the two.

**Port orientation.** Reversing the two terminals of a port changes the sign of
both the port voltage and the port current and leaves their product unchanged.
A load on a negative pole with the port $[q,m]$ has a negative port voltage and
a negative port current.

## Implementation in BMOPFTools

`_add_dc_variables!`, `_add_dc_network_constraints!` and
`_add_dc_kcl_constraints!` in `ext/BMOPFOpfExt/dcnetwork.jl` build the model.
The topology rules (grounded and fixed terminals, ideal conductors, the graph
of voltage references) are shared with validation in
`src/validation/ideal_topology.jl`.

- **Results.** Terminal voltages are reported under `dc_bus`, conductor
  currents and the branch loss under `dc_branch`, and the DC loss share under
  `losses.p_loss_dc`. That share is the conductor loss $\sum RI^2$ only: the
  loss in grounding resistances, $U^2/R^{\text{g}}$ per grounding, is part of
  the physical balance and is not reported, so a multipoint-grounded case
  closes its power balance from the result fields only after adding it. Load,
  source and earth currents are not reported.
- **Perfect grounding has two encodings.** A terminal listed in
  `perfectly_grounded_terminals` and a `dc_grounding` with `r` zero or absent
  are treated alike by the builder.
- **Voltage reference per terminal group, with three outcomes.** The
  integrity check groups terminals by relations that tie their voltages
  whatever the currents: conductors, exact pair bounds and two-terminal `V`
  converter ports (`_dc_reference_groups`). Its rule is strict: an error only
  where topology proves floating, a warning wherever the answer depends on
  the operating point. A group is anchored by an unconditional anchor: a
  grounding (perfect or resistive, either encoding), a terminal fixed by equal
  bounds, or a one-terminal `V` converter port. A group with no unconditional
  anchor but with a device that could supply one at some operating point is
  indeterminate (`W.INT.DC_VOLTAGE_REFERENCE_INDETERMINATE`). Such devices are
  constant-power ports, droop converters (flat in the dead band and at the
  power limits), zero-power ports through which a current can be forced
  (U·I = 0 then holds U = 0), and finite voltage bounds on a terminal, which
  confine the common mode and with a fixed difference can fix it, and a
  finite `dc_branch.p_max`, which bounds a from-end voltage to earth times a
  current (open point 5) in a model that enforces it: the OPF, not
  `solve_pf`, which drops branch limits. A group with neither floats
  (`E.INT.NO_DC_VOLTAGE_REFERENCE`). A zero-power port whose current
  Kirchhoff's current law forces to zero (no other path joins its ends, found
  in one bridge-finding pass) relates nothing. A grounded return therefore does not reference a conductor
  tied to nothing but itself. Earth connections of any kind, joined by
  current paths (`_dc_current_groups`), are counted for
  `I.DOM.DC_MULTIPOINT_GROUNDING`: earth is a current path between two or
  more of them, and the earth current depends on the operating point. For a
  resistive grounding the finding adds the loss the result omits.
- **Fixed terminals.** A perfectly grounded terminal and a terminal with equal
  `v_dc_min` and `v_dc_max` are fixed, not bounded. A perfectly grounded
  terminal whose declared interval excludes zero is rejected when the model is
  built and reported by validation (`E.DOM.DC_VBOUND_INVALID`); an interval
  that contains zero is redundant. An ideal conductor between
  two terminals whose voltages are already tied is not given a second row.
- **Ideal loops** are rejected when the model is built and reported by
  validation as `E.INT.DC_IDEAL_LOOP`.
- **Exact pair bounds.** Equal `vdc_ln_min`/`vdc_ln_max` or
  `vdc_ll_min`/`vdc_ll_max` are stamped as one equality and checked against
  the other voltage references (`E.INT.DC_REFERENCE_CONFLICT`).
- **Roles.** A pole-to-return bound on a terminal without a `POSITIVE` or
  `NEGATIVE` role, and a pole-to-pole bound without both, are errors
  (`E.DOM.DC_POLE_ROLE_REQUIRED`, `E.DOM.DC_LL_BOUND_NO_POLE`). The return
  terminal is the one with the `METALLIC_RETURN` role, else a terminal named
  `m` or `n`.
- **Sources.** A `dc_source` has no cost field. Augmentation fills a missing
  `p_min` with zero and a missing `p_max` with `p`, which makes a source with
  only `p` curtailable. `solve_pf` requires a fixed source power.
- **Power flow.** `solve_pf` omits `i_max` and `p_max` of the branches.
  `solution_check` assesses both on any result (`E.SOL.DC_THERMAL_VIOLATION`),
  with `p_max` as defined in §5. `solve_pf` keeps the voltage bounds of the
  buses.
- **Start values.** Voltages start at `v_dc_nom`, else at the middle of their
  bounds, to keep the bilinear port equations away from zero voltage.
- **Per unit.** The DC network has its own voltage base; results are in SI.
