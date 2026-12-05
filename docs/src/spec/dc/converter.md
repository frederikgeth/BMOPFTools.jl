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

![Left: a converter between its AC coils and its DC port. Right: the droop law, active power against DC port voltage.](assets/dc_converter.svg)

## 1. Data model

The DC side is described by fields of the `ibr` entry $r$.

| Field | Type | Unit | Req. | Description |
|-------|------|:----:|:----:|-------------|
| `dc_bus` | string | – | ✔ | DC bus $d$ of the port; its presence makes the device a converter |
| `dc_terminal_map` | string[] | – | ✔ | The port: two terminals $[p,q]$, or one terminal $[p]$ with earth as the second |
| `dc_control` | string | – | | `P` (default), `V` or `droop` |
| `dc_v_set` | number | V | | Port-voltage setpoint for `V` and `droop`; default the nominal port voltage of the bus |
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

- **`droop`**: the active power is a function of the magnitude of the port
  voltage,

```math
\sum_kP_{r,k}=f^{\text{dr}}_{r}\bigl(\lvert\textcolor{blue}{U^{\text{dc}}_{r}}\rvert\bigr).
```

#### Droop

The function $f^{\text{dr}}_r$ rises with the voltage: a converter exports more
to the AC network when the DC voltage is high and less, or imports, when it is
low. With $U^{\text{s}}=\lvert\textcolor{red}{U^{\text{set}}_{r}}\rvert$,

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

**Every connected DC network needs a converter that responds to its voltage.**
With every converter in mode `P` and every load and source at constant power,
the currents follow from the powers only once the voltage is known, and nothing
fixes the voltage. A `V` or a `droop` converter does.

**A `V` converter is the slack of its DC network.** Its active power is the
residual of the DC power balance, and it appears with that value on the AC
side. It must have the rating to carry it.

**Several `V` converters are references to be reconciled.** Each states a
difference between two terminal voltages. Statements that follow from one
another (two converters on one port with equal setpoints; converters at the two
ends of an ideal conductor) are one statement, and the split of power between
those converters is then not determined by the voltage control. Statements
that contradict one another have no solution.

**Droop shares.** Converters in `droop` mode on a common voltage share a change
of power in proportion to $1/\textcolor{red}{k_{r}}$. Conductor resistance
between them makes their port voltages differ and shifts the shares.

**The droop law reads a magnitude.** A loaded DC network sags toward zero
voltage on either pole. On a port whose voltage is negative, a negative pole or
a reversed port, the law applies to the magnitude and the setpoint is given
with the sign of the port voltage.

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
from one phase and return it on another. The
[DC-link balance](../ibr/ac_model.md#DC-link-balance) of a device without a DC
bus is the special case of a private DC network with no other device.

**Zero port voltage.** At $\textcolor{blue}{U^{\text{dc}}_{r}}=0$ the coupling
gives zero active power for every port current. A voltage bound on the DC bus
excludes the point.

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
- **Voltage control is required.** A connected DC network with no `V` or
  `droop` converter is reported as `E.INT.DC_NO_VOLTAGE_CONTROL`.
- **Droop.** The law is stamped in the hinge form with a smooth hinge of width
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
  ratio; results are in SI.
