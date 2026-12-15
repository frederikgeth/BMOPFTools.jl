# AC/DC converters

An **AC/DC converter** is an [inverter-based resource](../ibr/ac_model.md)
whose DC side is a port on a bus of a [DC network](dc_network.md). Its AC side
is unchanged: the coils, their currents and powers, the ratings and the control
profile are those of the inverter-based resource. This page adds the DC port,
the equation that couples the two sides, and the control of the DC side.

Two or more converters on one DC network form a converter station, a
back-to-back link or a DC tie. Nothing else is needed to describe them: each
converter has its own coupling equation, and the current balance of the DC
network ties them together. Symbols are defined in
[Notation](../notation.md).

![Left: a converter between its AC coils and its DC port. Right: the droop law, active power against the DC port voltage taken in the direction of its setpoint.](assets/dc_converter.svg)

## 1. Data model

The DC side is described by fields of the `ibr` entry $r$.

| Field | Type | Unit | Req. | Description |
|-------|------|:----:|:----:|-------------|
| `dc_bus` | string | – | ✔ | DC bus $d$ of the port; its presence makes the device a converter |
| `dc_terminal_map` | string[] | – | ✔ | The port: two terminals $[p,q]$, or one terminal $[p]$ with earth as the second |
| `dc_control` | string | – | | `P` (default), `V` or `droop` |
| `dc_v_set` | number | V | | Port-voltage setpoint for `V` and `droop`, signed like the port voltage and nonzero for `droop`; default the nominal port voltage of the bus |
| `dc_p_ref` | number | W | | `droop`: active power at the setpoint; default 0 |
| `dc_droop` | number | V/W | `droop` ✔ | `droop`: voltage change per unit of power, $>0$ |
| `dc_deadband` | number | V | | `droop`: half-width of the band around the setpoint with no response; default 0 |

| `dc_control` | The DC side | Kind of constraint |
|---|---|---|
| `P` | follows the active power of the AC side | none |
| `V` | holds the port voltage | equality on the port voltage |
| `droop` | sets the active power from the port voltage | equality between the active power and a function of the port voltage |

## 2. Input symbols

| Field | Symbol | Notes |
|-------|:------:|-------|
| `dc_v_set` | $\textcolor{red}{U^{\text{set}}_{r}}$ | signed, like the port voltage |
| `dc_p_ref` | $\textcolor{red}{P^{\text{ref}}_{r}}$ | injected into the AC network |
| `dc_droop` | $\textcolor{red}{k_{r}}$ | V/W |
| `dc_deadband` | $\textcolor{red}{\delta_{r}}$ | V |
| `p_min`, `p_max`, `s_max` | $\textcolor{red}{P^{\text{lo}}_{r}},\ \textcolor{red}{P^{\text{hi}}_{r}}$ | limits of the droop law; see [Droop](#Droop) |

## 3. Variables

The DC port carries one real current $\textcolor{blue}{I^{\text{dc}}_{r}}$,
positive when the converter **draws** it from the DC bus at the first terminal
of its port and returns it at the second. The port voltage is

```math
\textcolor{blue}{U^{\text{dc}}_{r}}=\textcolor{blue}{U_{d,p}}-\textcolor{blue}{U_{d,q}},
```

with $\textcolor{blue}{U_{d,q}}=0$ for a one-terminal port. The active power of
the AC side is the sum of the coil powers,

```math
P_{r}=\sum_kP_{r,k},
```

positive when injected into the AC network.

## 4. Equality constraints

### Coupling

The power the converter draws from the DC network equals the active power it
injects into the AC network:

```math
\textcolor{blue}{U^{\text{dc}}_{r}}\,\textcolor{blue}{I^{\text{dc}}_{r}}=\sum_kP_{r,k} .
```

The converter is **lossless**. Its reactive power does not appear on the DC
side.

### DC current balance

The port current enters the
[current balance](dc_network.md#Current-balance) of bus $d$ with the sign of a
load: $+\textcolor{blue}{I^{\text{dc}}_{r}}$ at the first terminal of the port
and $-\textcolor{blue}{I^{\text{dc}}_{r}}$ at the second.

### DC-side control

At most one of the following applies, selected by `dc_control`.

- **`P`**: no equality. The active power is set on the AC side, by a setpoint,
  a control law or an optimization, and the DC side follows through the
  coupling.
- **`V`**: the converter holds its port voltage,

```math
\textcolor{blue}{U^{\text{dc}}_{r}}=\textcolor{red}{U^{\text{set}}_{r}} .
```

  Its active power is then whatever balances the DC network.

- **`droop`**: the active power is a function of the port voltage, taken in
  the direction of its setpoint,

```math
\sum_kP_{r,k}=f^{\text{dr}}_{r}\bigl(s_r\,\textcolor{blue}{U^{\text{dc}}_{r}}\bigr),
\qquad s_r=\operatorname{sign}\bigl(\textcolor{red}{U^{\text{set}}_{r}}\bigr).
```

#### Droop

The function $f^{\text{dr}}_r$ rises with its argument: a converter exports
more to the AC network when the DC voltage is high and less, or imports, when
it is low. Its argument $U=s_r\,\textcolor{blue}{U^{\text{dc}}_{r}}$ is the
magnitude of the port voltage as long as the port keeps the polarity of its
setpoint. With $U^{\text{s}}=\lvert\textcolor{red}{U^{\text{set}}_{r}}\rvert$,

```math
f^{\text{dr}}_{r}(U)=
\begin{cases}
\textcolor{red}{P^{\text{lo}}_{r}} & U\le U^{\text{lo}},\\[2pt]
\textcolor{red}{P^{\text{ref}}_{r}}+\dfrac{U-(U^{\text{s}}-\textcolor{red}{\delta_{r}})}{\textcolor{red}{k_{r}}} & U^{\text{lo}}\le U\le U^{\text{s}}-\textcolor{red}{\delta_{r}},\\[8pt]
\textcolor{red}{P^{\text{ref}}_{r}} & U^{\text{s}}-\textcolor{red}{\delta_{r}}\le U\le U^{\text{s}}+\textcolor{red}{\delta_{r}},\\[2pt]
\textcolor{red}{P^{\text{ref}}_{r}}+\dfrac{U-(U^{\text{s}}+\textcolor{red}{\delta_{r}})}{\textcolor{red}{k_{r}}} & U^{\text{s}}+\textcolor{red}{\delta_{r}}\le U\le U^{\text{hi}},\\[8pt]
\textcolor{red}{P^{\text{hi}}_{r}} & U\ge U^{\text{hi}},
\end{cases}
```

where the law reaches its limits at

```math
U^{\text{lo}}=U^{\text{s}}-\textcolor{red}{\delta_{r}}-\textcolor{red}{k_{r}}\bigl(\textcolor{red}{P^{\text{ref}}_{r}}-\textcolor{red}{P^{\text{lo}}_{r}}\bigr),
\qquad
U^{\text{hi}}=U^{\text{s}}+\textcolor{red}{\delta_{r}}+\textcolor{red}{k_{r}}\bigl(\textcolor{red}{P^{\text{hi}}_{r}}-\textcolor{red}{P^{\text{ref}}_{r}}\bigr).
```

The limits are those of the converter:
$\textcolor{red}{P^{\text{hi}}_{r}}=\sum_k\textcolor{red}{P^{\max}_{r,k}}$ when
`p_max` is declared and $\sum_k\textcolor{red}{S^{\max}_{r,k}}$ otherwise, and
$\textcolor{red}{P^{\text{lo}}_{r}}=\sum_k\textcolor{red}{P^{\min}_{r,k}}$ when
`p_min` is declared and $-\sum_k\textcolor{red}{S^{\max}_{r,k}}$ otherwise. The
reference power must lie between them.

The function is continuous and piecewise linear, constant outside its
breakpoints, and has the
[hinge form](../ibr/control_profile.md#Hinge-form) of the AC control laws.

## 5. Inequality constraints

The DC side adds no inequality. The ratings of the converter are those of its
AC side, and the bounds on the DC voltages and currents are those of the
[DC network](dc_network.md#5.-Inequality-constraints).

## 6. Properties and boundary cases

**Reference, operating point and regulation are three questions.**

- *Reference to earth*: whether the voltages to earth follow from the voltage
  differences. That needs a path to earth, a grounding or a one-terminal
  port, see [DC networks](dc_network.md#6.-Properties-and-boundary-cases). A
  one-terminal port in mode `V` or `droop` fixes its voltage to earth at any
  current; a constant-power one does not at zero current. On a two-terminal
  port no converter mode provides the reference or removes the need.
- *Existence of an operating point*: whether the equations have a solution. A
  network with every converter in mode `P` and every load and source at
  constant power can have one. The powers injected and drawn differ by the
  conductor loss, which fixes the currents and with them the voltages: a
  converter that injects 1100 W and a load that draws 1000 W through a loop
  of 1 Ω leave 100 W of loss, so 10 A, 110 V at the converter and 100 V at
  the load (and a mirror solution of opposite polarity). There is no solution
  when the powers leave a negative loss, and with ideal conductors and
  balanced powers every voltage is a solution.
- *Regulation*: whether the voltage is held when a power changes. Only a `V`
  converter, or a `droop` converter on a sloping segment of its law, does
  that. A `droop` converter inside its dead band or at a limit has zero slope
  and constrains the voltage no more than a `P` converter does.

A network with no regulating converter is therefore not necessarily
underdetermined, and one with a `droop` converter is not necessarily
determined.

**A `V` converter is the slack of its DC network.** Its active power is the
residual of the DC power balance, and it appears with that value on the AC
side. It must have the rating to carry it.

**Several `V` converters are references to be reconciled.** Each states a
difference between two terminal voltages. Statements that follow from one
another (two converters on one port with equal setpoints; converters at the two
ends of an ideal conductor) are one statement, and the split of power between
those converters is then not determined by the voltage control. Statements
that contradict one another have no solution.

**Droop shares.** Converters in `droop` mode on a common voltage share a
**change** of power in proportion to $1/\textcolor{red}{k_{r}}$, as long as
each stays on a sloping segment of its law: a converter in its dead band or at
a limit takes no share. The powers themselves are in that proportion only for
equal setpoints, zero reference powers and no dead band. Conductor resistance
between the converters makes their port voltages differ and shifts the shares.

**The droop law is oriented by its setpoint.** A loaded DC network sags toward
zero voltage on either pole. On a port whose voltage is negative, a negative
pole or a reversed port, the setpoint is given negative as well, and the law
then reads the magnitude. If the port voltage has the opposite sign to the
setpoint, the argument of the law is negative and the law is at its lower
limit $\textcolor{red}{P^{\text{lo}}_{r}}$: the law does not read the
magnitude of a port of reversed polarity.

**The droop law is an equality on active power.** Outside
$[U^{\text{lo}},U^{\text{hi}}]$ it holds the converter at a limit, which
coincides with the active-power bounds when those are declared. A control
profile that also fixes a relation between active and reactive power can make
the limit unreachable within the apparent-power rating.

**A lossless back-to-back link.** Two converters on one DC bus with no other
device inject $P_1+P_2=0$ into their AC networks. With a DC branch between
them, the sum is minus the branch loss.

**A multi-coil converter couples its phases through the DC side.** The coupling
bounds only the sum of the coil powers, so the converter can take active power
from one phase and return it on another. A private DC network that holds one
converter and no other device gives
$\textcolor{blue}{I^{\text{dc}}_{r}}=0$ and so $\sum_kP_{r,k}=0$: it
reproduces the zero-net-power case of the
[DC-link balance](../ibr/ac_model.md#DC-link-balance) of a device without a DC
bus. A balance with a nonzero range needs another device on the DC side to
supply or absorb that power.

**Zero port voltage.** At $\textcolor{blue}{U^{\text{dc}}_{r}}=0$ the coupling
forces zero active power and leaves the port current to the other equations.
Bounds on the individual terminals do not in general exclude the point, since
both terminals of a port can be at one nonzero voltage. A positive lower bound
on the oriented difference of the two terminals does, and so do terminal
bounds whose intervals do not overlap.

## Implementation in BMOPFTools

`_couple_converter_to_dc!` in `ext/BMOPFOpfExt/dcnetwork.jl` adds the coupling
and the control law, called from the IBR builder with the sum of the coil
powers.

- **Results.** Each converter reports `dc_port` with `v_dc`, `i_dc`, `p_dc` and
  `control`.
- **`dc_bus` replaces the DC-link balance.** With a `dc_bus`, the fields
  `dc_link_coupled`, `p_dc_min` and `p_dc_max` have no effect.
- **Voltage references.** `V` setpoints, perfect groundings, terminals fixed by
  equal bounds and ideal conductors go through one reference graph. A
  dependent reference is not stamped; a contradictory one is an error
  (`E.INT.DC_REFERENCE_CONFLICT`).
- **Missing regulation is a warning.** A connected DC network with no `V` or
  `droop` converter is reported as `W.INT.DC_NO_VOLTAGE_REGULATION`: nothing
  regulates the voltage, though a resistive network with every converter in
  mode `P` can have a determined operating point, which `solve_pf` solves.
  The check reads the modes only, so a `droop` converter in its dead band or at a limit
  silences it although it does not regulate there.
- **Several voltage masters.** `solve_pf` rejects a loop of voltage masters
  without fixed active power (a shared port, an ideal tie, a ring of ports),
  because their dispatch is undetermined, and asks for one fixed power.
  `solve_opf` accepts the same case and lets the objective choose. Validation
  reports such a loop for information (`I.INT.DC_DEPENDENT_VOLTAGE_MASTER`),
  with the same cycle test (`_dc_voltage_master_loops`) as `solve_pf`.
- **Solution check.** `solution_check` compares the DC port power, from the
  reported terminal voltages and port current, with the sum of the coil
  powers (`E.SOL.DC_CONVERTER_BALANCE`), and a voltage master with its
  setpoint (`E.SOL.DC_VSET_RESIDUAL`). It does not evaluate the droop law.
- **Droop.** The law is stamped on $s_r\,U^{\text{dc}}_r$, as on this page,
  in the hinge form with a smooth hinge of width
  $2\times10^{-3}$ times the span $U^{\text{hi}}-U^{\text{lo}}$ (the
  `volt_var_watt_eps` setting). `dc_droop` must be positive and `dc_v_set`
  nonzero. A reference power outside the limits is clamped to them and warns
  (`W.DOM.DC_DROOP_BOUNDS`), as does droop combined with a constant power
  factor.
- **Setpoint default.** A missing `dc_v_set` is the difference of the
  `v_dc_nom` entries of the port terminals; with neither, building fails.
- **Power flow.** `solve_pf` needs a fixed active power for a converter in mode
  `P`. A single-coil converter in mode `V` or `droop` needs none; a multi-coil
  one needs the powers of all coils fixed.
- **Per unit.** With separate AC and DC power bases the coupling carries their
  ratio: AC bus ``b`` uses its local ``S_\text{ac}(b)`` and the DC network
  ``S_\text{dc}``, so the lossless converter equation carries
  ``S_\text{ac}(b)/S_\text{dc}``. In mode `droop`, `dc_p_ref` and the droop
  output keep the converter's AC power base, and the voltage setpoint and
  deadband keep the DC voltage base. This covers the native lossless `P`, `V`
  and `droop` formulations, not custom converter builders. Results are in SI.
