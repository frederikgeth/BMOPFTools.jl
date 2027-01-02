# Inverter-based resources

An **inverter-based resource (IBR)** is a source or sink connected to the AC
network through a power-electronic converter: a photovoltaic array, a battery,
a STATCOM, or a generic converter. It exchanges controllable active and
reactive power within the converter's ratings, and it can follow a
smart-inverter control law (constant power factor, Volt-VAr, Volt-Watt).

The model itself (coils, coil voltage and power, terminal currents, control
laws, ratings and the DC-link balance) is stated in current–voltage form on
[Inverter-based resources: AC model](ibr/ac_model.md), a draft staged for the
Task Force specification. The control laws are on
[Control profiles: control laws](ibr/control_profile.md). This page is the
BMOPFTools reference for the `ibr` element: its fields, how BMOPFTools treats
absent and degenerate values, the Findings that check it, and how the OPF
realizes the model. A converter that also connects to a DC network is covered
in [DC networks](dc.md). Symbols are defined in [Notation](notation.md).

![The three converter topologies: SINGLE_PHASE, one coil across a terminal pair; THREE_LEG, one coil per cyclic terminal pair; FOUR_LEG, one coil per phase returning to the neutral.](ibr/assets/ibr_topologies.svg)

## Fields

An IBR is an entry of the top-level `ibr` object, keyed by its string ID $r$.
This is the one field table for the element; the schema
(`src/validation/schemas/draft_bmopf_schema.json`) accepts exactly these
fields, and a test checks the table against it.

| Field | Type | Unit | Req. | Description |
|-------|------|:----:|:----:|-------------|
| `bus` | string | – | ✔ | Host bus ID $i$ |
| `terminal_map` | string[] | – | ✔ | Terminals of the host bus; their meaning depends on `topology` (see [Topology and coils](@ref ibr-topology-coils)) |
| `topology` | string | – | ✔ | `SINGLE_PHASE`, `THREE_LEG` or `FOUR_LEG` |
| `prime_mover` | string | – | ✔ | `PV`, `BATTERY`, `GENERIC`, `STATCOM` or `DSTATCOM`; the OPF builder does not read it; validation checks it (`W.SPEC.INV_PRIME_MOVER`, `W.DOM.INV_PV_ABSORBS`, `W.DOM.IBR_DC_LINK_NO_CHARGE`) and augmentation fills missing bounds from it (see [STATCOMs](@ref ibr-statcom)) |
| `s_max` | number[] | VA | ✔ | Apparent-power rating, one nonnegative entry per coil |
| `p_min`, `p_max` | number[] | W | | Active-power bounds, one entry per coil; a negative value is absorption (a charging battery) |
| `q_min`, `q_max` | number[] | var | | Reactive-power bounds, one entry per coil |
| `i_max` | number[] | A | | Current-magnitude limits, nonnegative; the entries depend on `topology` (see [Current limits](@ref ibr-current-limits)) |
| `p_avail` | number | W | | Available active power of the whole device, nonnegative; augmentation derives a missing `p_max` from it, and it is the `P_AVAILABLE` Volt-Watt base |
| `cost` | number[] | currency/kWh | | Linear price of injected energy, one entry per coil (the specification's `energy_cost_rate`) |
| `control_profile` | string | – | | ID of a [control profile](control-profile.md) |
| `voltage_aggregation` | string | – | | Legacy `PER_PHASE` or `AVERAGE`; when present it overrides the aggregation of every curve's `voltage_reference` |
| `dc_link_coupled` | boolean | – | | The coils share one DC link; their net active power is bounded by `p_dc_min`, `p_dc_max` (see [Shared DC link](@ref ibr-dc-link)) |
| `p_dc_min`, `p_dc_max` | number | W | | Bounds on the net active power when `dc_link_coupled` and no `dc_bus` is given |
| `dc_bus` | string | – | | ID of a `dc_bus` the converter's DC port connects to; see [DC networks](dc.md) |
| `dc_terminal_map` | string[] | – | | DC terminals the port spans; required with `dc_bus` |
| `dc_control` | string | – | | DC-side control mode with `dc_bus`: `P` (default), `V` or `droop` |
| `dc_v_set` | number | V | | DC voltage setpoint, pole to return, for `V` and `droop` |
| `dc_p_ref` | number | W | | Reference active power of the DC droop |
| `dc_droop` | number | V/W | | DC droop coefficient, nonnegative |
| `dc_deadband` | number | V | | Half-width of the DC droop dead band, nonnegative |
| `r_filter`, `x_filter` | number[] | Ω | | Filter resistance and reactance; accepted, not modeled (`W.INT.IBR_FILTER_NOT_MODELED`) |
| `b_filter_shunt` | number | S | | Filter shunt susceptance; accepted, not modeled (`W.INT.IBR_FILTER_NOT_MODELED`) |
| `grid_forming` | boolean | – | | Grid-forming operation; accepted, not modeled by the OPF or the power flow (`W.INT.GRID_FORMING_NOT_MODELED`) |
| `v_ref_internal` | number | V | | Internal voltage setpoint of a grid-forming unit; accepted, not modeled (`W.INT.GRID_FORMING_NOT_MODELED`) |
| `time_series` | object | – | | Parameter name → `time_series` ID; see [Time series](timeseries.md) |

A **coil** is one independently controlled converter current: one per phase
conductor for `FOUR_LEG`, one per cyclic terminal pair for `THREE_LEG`, and
one for `SINGLE_PHASE`. Every per-coil array has one entry per coil, in coil
order. The coils of each topology are defined in
[Topology and coils](@ref ibr-topology-coils).

## The model in brief

Each coil $k$ of IBR $r$ carries one complex current
$\textcolor{blue}{J_{r,k}}$ across its coil voltage
$\textcolor{blue}{V_{r,k}}$, and exchanges the coil power
$\textcolor{blue}{S_{r,k}} = P_{r,k} + \textcolor{brown}{j}Q_{r,k}$, positive
when injected. The AC model page states:

- the coil voltage, coil power and terminal currents, and how they enter the
  bus current balance:
  [Equality constraints](ibr/ac_model.md#4.-Equality-constraints);
- the reactive-power control law (dispatchable, constant power factor or
  Volt-VAr): [Reactive-power control law](ibr/ac_model.md#Reactive-power-control-law);
- the active- and reactive-power bounds, the apparent-power rating, the
  Volt-Watt cap, the current limits and the DC-link balance:
  [Inequality constraints](ibr/ac_model.md#5.-Inequality-constraints);
- the redundant coil current of `THREE_LEG`, zero ratings and zero coil
  voltage: [Properties and boundary cases](ibr/ac_model.md#6.-Properties-and-boundary-cases).

The control-law functions and the monitored voltage are on
[Control profiles: control laws](ibr/control_profile.md).

## BMOPFTools extensions to the specification

The Task Force specification has no IBR element; the whole `ibr` object is a
BMOPFTools extension (see [Reconciliation notes](#Reconciliation-notes)). The
AC model page holds the part proposed for the specification. The following
fields and behaviors are BMOPFTools only:

- **DC network coupling.** `dc_bus`, `dc_terminal_map`, `dc_control`,
  `dc_v_set`, `dc_p_ref`, `dc_droop` and `dc_deadband` attach the converter's
  DC port to a DC bus, where its net active power enters DC KCL instead of the
  DC-link balance; see [DC networks](dc.md).
- **Minimum power factor.** A minimum-power-factor envelope for generation is
  configured in `extras`, not on the IBR record; see
  [Minimum power factor for generation](@ref).
- **`voltage_aggregation`** is a legacy override of the aggregation of a
  curve's `voltage_reference`.
- **Filter and grid-forming fields** (`r_filter`, `x_filter`,
  `b_filter_shunt`, `grid_forming`, `v_ref_internal`) are accepted by the
  schema and not modeled by the OPF or the power flow; validation reports them.

## Absent, zero and degenerate values

| Case | Engine behavior | Finding | Test |
|---|---|---|---|
| `p_min`, `p_max`, `q_min` or `q_max` absent | No bound on that side (not zero); augmentation may fill it | – | `ibr_reactive_limits_tests.jl` |
| Bound vector length ≠ number of coils | The OPF build refuses the IBR with an `ArgumentError` | – | – |
| Equal lower and upper bound | One equality row: a fixed dispatch | – | `ibr_reactive_limits_tests.jl` |
| Lower bound above upper bound | Infeasible | `E.DOM.INV_P_BOUNDS`, `E.DOM.INV_Q_BOUNDS` | `runtests.jl` |
| A P or Q bound larger than `s_max` | The bound can never bind | `W.DOM.INV_BOUND_EXCEEDS_SMAX` | – |
| `s_max` absent | No apparent-power circle; the schema requires the field, and an `S_MAX` or `VAR_MAX` curve base is zero | `E.SCHEMA.REQUIRED` | – |
| `s_max` with any other length than the number of coils | Refused: a missing entry is not read as no limit. A scalar is refused too, also on a one-coil device, and so is a `null` for the whole field. An empty vector is the same as an absent one | `W.INT.DIM_MISMATCH` | `s_max_length_tests.jl` |
| `s_max` entry `null` in a file (`Inf` in memory) | No apparent-power limit on that coil | – | `s_max_unlimited_tests.jl` |
| `s_max` entry infinite while a Volt-var or Volt-watt curve is a fraction of `s_max` | Refused by the OPF and the power flow: the curve has no base | `E.INT.DROOP_UNSUPPORTED` | `s_max_length_tests.jl` |
| `s_max` or `i_max` entry zero | That coil's power or current is pinned to zero | `W.DOM.ZERO_LIMIT` | `zero_rating_tests.jl` |
| `s_max` or `i_max` entry negative | No operating point | `E.DOM.INV_SMAX_NONPOSITIVE`, `E.DOM.IBR_IMAX_NONPOSITIVE` | `zero_rating_tests.jl` |
| `i_max` absent | No current circle | – | – |
| `FOUR_LEG` `i_max` without a neutral entry | The neutral conductor is not rated | `W.INT.IMAX_NO_NEUTRAL` | `finding_coverage_domain_tests.jl` |
| `p_avail` absent under a `P_AVAILABLE` Volt-Watt law | The base is zero, so $P\le0$ | `E.INT.VOLT_WATT_BASE_MISSING` | `ibr_volt_watt_inputs_tests.jl` |
| `p_dc_min` or `p_dc_max` absent with `dc_link_coupled` | The OPF reads it as zero; augmentation fills it first | `W.DOM.IBR_DC_LINK_NO_CHARGE` (a `BATTERY` without `p_dc_min` whose coils may absorb) | `ibr_dc_link_default_tests.jl` |
| `control_profile` names no profile | No control law | `E.INT.UNKNOWN_CONTROL_PROFILE` | `runtests.jl` |
| `grid_forming = true`, or `v_ref_internal` set | Solved as grid-following; the unit holds no voltage | `W.INT.GRID_FORMING_NOT_MODELED` | `ibr_control_reporting_tests.jl` |
| The same unit on a part of the network without a voltage source | The flag is no supply: `solve_pf` and `solve_opf` refuse a load or a fixed injection that no device with adjustable power supplies | `W.INT.GRID_FORMING_NOT_MODELED` with `voltage_source_connected = false`, and `W.INT.DC_FED_AC_ISLAND` for a converter on a `dc_bus` | `grid_forming_supply_tests.jl` |
| `grid_forming` absent or `false` | Grid-following, as modeled | – | `ibr_control_reporting_tests.jl` |
| `grid_forming` or `v_ref_internal` is `null` | Refused; leave the field out instead | `E.INT.NON_BOOLEAN_VALUE`, `E.SCHEMA.TYPE` | `grid_forming_supply_tests.jl` |
| A nonzero filter field | The filter is left out | `W.INT.IBR_FILTER_NOT_MODELED` | `ibr_control_reporting_tests.jl` |
| A DC setting that the configuration does not read, or a `p_avail` that no limit enforces | The field has no effect | `W.INT.IBR_SETTING_WITHOUT_EFFECT` | `ibr_control_reporting_tests.jl` |
| `cost` absent | No objective term | – | – |
| `prime_mover = "PV"` with a negative `p_min` | Built as given | `W.DOM.INV_PV_ABSORBS` | `runtests.jl` |
| Unknown `topology` | The OPF build refuses the IBR with an `ArgumentError` | `W.SPEC.INV_TOPOLOGY` | `runtests.jl` |
| `terminal_map` length does not fit the topology | `SINGLE_PHASE` with fewer than two terminals is refused; a two-terminal `THREE_LEG` map is one coil | `W.SPEC.INV_TMAP_ARITY` | `device_indexing_tests.jl` |

## Findings

The [Finding-code reference](../findings.md) has the full text. The codes that
check IBR data and the IBR model are below; the codes that check a control
profile are on [Control profiles](control-profile.md#Findings).

| Code | Severity | Condition |
|---|---|---|
| `E.DOM.INV_P_BOUNDS`, `E.DOM.INV_Q_BOUNDS` | E | Lower bound above upper bound |
| `E.DOM.INV_SMAX_NONPOSITIVE`, `E.DOM.IBR_IMAX_NONPOSITIVE` | E | Negative `s_max` or `i_max` entry |
| `W.DOM.ZERO_LIMIT` | W | Zero `s_max` or `i_max` entry |
| `W.DOM.INV_BOUND_EXCEEDS_SMAX` | W | A P or Q bound larger than `s_max` |
| `W.DOM.INV_PV_ABSORBS` | W | `PV` unit allowed to absorb active power |
| `W.DOM.IBR_DC_LINK_NO_CHARGE` | W | Coupled `BATTERY` whose coils may absorb, with no `p_dc_min` |
| `W.INT.IMAX_NO_NEUTRAL` | W | `FOUR_LEG` unit with no neutral current rating |
| `W.RED.DUAL_THERMAL_LIMIT` | W | Both `i_max` and `s_max` declared |
| `W.SPEC.INV_TOPOLOGY`, `W.SPEC.INV_PRIME_MOVER` | W | Value outside the allowed set |
| `W.SPEC.INV_TMAP_ARITY` | W | `terminal_map` length does not fit the topology |
| `E.INT.NON_BOOLEAN_VALUE` | E | `grid_forming` or `dc_link_coupled` is not `true` or `false` |
| `W.INT.GRID_FORMING_NOT_MODELED`, `W.INT.IBR_FILTER_NOT_MODELED` | W | Grid-forming or filter data, which no solver models |
| `W.INT.IBR_SETTING_WITHOUT_EFFECT` | W | A field that the configuration of the unit leaves unread |
| `E.INT.UNKNOWN_CONTROL_PROFILE` | E | `control_profile` names no profile |
| `E.INT.VOLTAGE_AGGREGATION_INVALID` | E | `voltage_aggregation` is not `PER_PHASE` or `AVERAGE` |
| `E.INT.VOLT_WATT_BASE_MISSING`, `E.INT.VOLT_WATT_BASE_NEGATIVE` | E | The Volt-Watt base the profile selects is absent or negative |
| `W.DOM.VOLT_VAR_EXCEEDS_CAPABILITY` | W | The Volt-VAr law asks for more reactive power than the coil can give in the voltage window |
| `W.DOM.DROOP_BREAKPOINT_OUTSIDE_BAND` | W | Every breakpoint lies on one side of the band of the voltage the curve reads, or of its nominal value where the bus declares no limits |
| `E.SOL.IBR_VIOLATION`, `I.SOL.IBR_ACTIVE` | E, I | Solved P, apparent power or current outside, or near, a limit |
| `E.SOL.IBR_Q_VIOLATION`, `I.SOL.IBR_Q_ACTIVE` | E, I | Solved Q outside, or near, a declared bound |
| `E.SOL.IBR_PF_DEVIATION` | E | Solved point off the constant-power-factor line |
| `E.SOL.IBR_VOLT_VAR_DEVIATION` | E | Solved point off the Volt-VAr curve |

## Implementation in BMOPFTools

`_add_ibr_variables!` and `_add_ibr_constraints!` in
[`ext/BMOPFOpfExt/ibr.jl`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/ext/BMOPFOpfExt/ibr.jl)
build the model. The rules that read an `ibr` record (its coils, the laws that
apply after precedence, the curve bases and the DC coupling mode) are in
`src/validation/ibr_rules.jl` and are shared with validation, augmentation and
`solution_check`.

### [Realization](@id Realisation)

- **Coil currents.** Each coil gets one pair of real variables, `cri` and
  `cii`, the real and imaginary parts of $\textcolor{blue}{J_{r,k}}$ (keyed
  `(IBR, coil)`). They cover the coils only; a `FOUR_LEG` neutral current is
  the expression $-\sum_k\textcolor{blue}{J_{r,k}}$ in KCL.
- **Coil voltage.** The coil voltage $\textcolor{blue}{V_{r,k}}$ follows the
  topology. For `FOUR_LEG` it is taken against the terminal of `terminal_map`
  that carries the neutral role (by label, not by position), or against earth
  when the map has no neutral. For `THREE_LEG` coil $k$ spans
  `terminal_map[k]` and the next terminal cyclically; for `SINGLE_PHASE` it
  spans `terminal_map[1]` and `terminal_map[2]`.
- **Rectangular bilinear power.** Two real auxiliaries per coil,
  $p_{r,k}$ and $q_{r,k}$ (`pi`, `qi`), are pinned to the real and imaginary
  parts of the coil power $\textcolor{blue}{S_{r,k}}$,

  ```math
  p_{r,k} = \mathfrak{R}(\textcolor{blue}{V_{r,k}})\,\mathfrak{R}(\textcolor{blue}{J_{r,k}})
          + \mathfrak{I}(\textcolor{blue}{V_{r,k}})\,\mathfrak{I}(\textcolor{blue}{J_{r,k}}),
  \qquad
  q_{r,k} = \mathfrak{I}(\textcolor{blue}{V_{r,k}})\,\mathfrak{R}(\textcolor{blue}{J_{r,k}})
          - \mathfrak{R}(\textcolor{blue}{V_{r,k}})\,\mathfrak{I}(\textcolor{blue}{J_{r,k}}),
  ```

  (`_apply_ibr_phase!`, constraint families `ibr_power_link_p`,
  `ibr_power_link_q`). The apparent-power circle and the smooth droop rows are
  written on the auxiliaries, so no nonlinear row holds a product of
  variables; the P/Q box, the power-factor row and the cost use the bilinear
  expressions.
- **KCL.** The coil current enters KCL at its positive terminal and returns at
  its reference: $+\textcolor{blue}{J_{r,k}}$ at the phase (or the first
  terminal of a pair) and $-\textcolor{blue}{J_{r,k}}$ at the neutral or the
  second terminal, as for a generator. An earth-referenced `FOUR_LEG` unit adds
  nothing at a neutral.
- **Entries.** Every supplied `p_min`, `p_max`, `q_min` or `q_max` vector must
  have exactly one entry per coil; another length is rejected with an
  `ArgumentError`, because the uncovered coils would otherwise be free,
  unbounded injections. An unknown `topology`, or a `SINGLE_PHASE` map with
  fewer than two terminals, is rejected the same way: skipping the record
  would leave its current outside KCL and remove the device silently.
- **Two-terminal `THREE_LEG`.** A `THREE_LEG` map of two terminals is reported
  (`W.SPEC.INV_TMAP_ARITY`) and built as **one** line-to-line coil, as a
  two-terminal `DELTA` generator or load is: one P/Q/cost entry, and the
  tighter of the two current ratings bounds the one current. Walking the two
  terminals cyclically would give two antiparallel coils whose difference
  circulates unseen by any terminal.
- **Power box.** The P and Q bounds are stamped on the bilinear power where
  declared (`ibr_p_lower`/`ibr_p_upper`, `ibr_q_lower`/`ibr_q_upper`); equal
  static bounds become one equality row (`ibr_p_equality`, `ibr_q_equality`).
  The reactive bounds are hard under every control law. For `THREE_LEG` the
  bounds index the coils (cyclic pairs), not the external conductors.
- **Apparent-power circle.** $p_{r,k}^2 + q_{r,k}^2 \le (\textcolor{red}{S^{\max}_{r,k}})^2$
  on the auxiliaries (`ibr_power_circle`), stamped by the OPF and the
  feasibility OPF and omitted by `solve_pf`, which keeps `s_max` as the base of
  `S_MAX` and `VAR_MAX` curves.
- **Physical-root warm start.** The bilinear power has a spurious
  low-voltage, high-current root. `_warmstart_ibr_current!` seeds each coil
  current at $\textcolor{blue}{J}\approx(\textcolor{blue}{S}/\textcolor{blue}{V})^{*}$
  from the seeded voltage and a target power (the midpoint of the P box, or
  0.9 `s_max` without one; Q from the power-factor law or the Q box), to steer
  the solver onto the physical branch. This guides the solve; it does not
  certify which root is found.
- **A zero rating.** An `s_max` or `i_max` entry of exactly zero is a point
  circle: the builder writes the components as equalities (`_soc_norm!`), so
  that coil's power or current is pinned to zero.
- **Objective.** `cost` prices the bilinear coil power, per coil, for every
  topology. Unequal entries on a `THREE_LEG` unit are subject to the
  redundant-mode effect described under
  [Properties and boundary cases](ibr/ac_model.md#6.-Properties-and-boundary-cases);
  nothing warns.
- **Results.** `result["ibr"][id][terminal]` reports `cri`, `cii`, `pg` and
  `qg` per coil, keyed by the coil's positive terminal, in A, W and var
  whichever unit mode was solved. For `THREE_LEG` these are the coil (cyclic
  pair) quantities: a conductor current is the difference of two adjacent coil
  currents, reconstructed from adjacent records, and no conductor-current rating
  is inferred from `i_max`. The first terminal identifies a coil only together
  with the cyclic order of `terminal_map`. The model is the lossless fundamental-frequency
  coil model; it does not represent inverter filters, DC-link dynamics or
  switching.

#### [Current limits](@id ibr-current-limits)

An `i_max` entry is stamped as the circle
$\mathfrak{R}(\textcolor{blue}{J_{r,k}})^2 + \mathfrak{I}(\textcolor{blue}{J_{r,k}})^2 \le (\textcolor{red}{I^{\max}_{r,k}})^2$
on the coil current (`ibr_current_thermal`). Unlike a generator's, an IBR's
current limit is the cone only, without the companion box bound of the
[current-limit box note](../opf.md#Constraints). It is optional: without
`i_max` the apparent-power circle alone limits the coil, flat in the voltage;
with it, the deliverable power falls with the voltage, as the AC model page
explains under [Current limits](ibr/ac_model.md#Current-limits). The entries
are read per topology:

- **`FOUR_LEG`:** one entry per phase, then optionally one for the neutral.
  With $n_\phi+1$ entries and a neutral in the map, the neutral return
  current is bounded by `_neutral_current_limit!`:
  $\bigl(\sum_k\mathfrak{R}(\textcolor{blue}{J_{r,k}})\bigr)^2+\bigl(\sum_k\mathfrak{I}(\textcolor{blue}{J_{r,k}})\bigr)^2\le(\textcolor{red}{I^{\max}_{r,n}})^2$
  (`ibr_neutral_current_thermal`). A phases-only vector is accepted and
  reported as `W.INT.IMAX_NO_NEUTRAL`.
- **`SINGLE_PHASE`:** one or two entries; both bound the one current, so one
  circle is stamped at the smaller entry.
- **`THREE_LEG`:** entry $k$ bounds coil $k$, the current between
  `terminal_map[k]` and the next terminal, not a conductor current. A
  two-terminal map is one coil, bounded at the smaller entry.

`solve_pf` drops `i_max` before it builds the model.

#### [Control laws](@id ibr-control-laws)

The builder reads a device's [control profile](control-profile.md) after
precedence (`_ibr_active_laws`) and stamps at most one reactive equality per
coil. All declared P, Q, S and current limits apply together with it; the
engine neither clips the law to fit the bounds nor drops a bound, so an
incompatible request makes the model infeasible. If a reactive restriction is
not intended, remove the `q_min`/`q_max` field before building the model, and
review bounds that augmentation added as well as authored ones.

- **Dispatchable Q** (no profile, or no reactive law): no equality; reactive
  power is free within its bounds and the other ratings. Augmentation can fill
  missing bounds. For a device with a constant power factor or a Volt-VAr
  curve it adds no Q box (a STATCOM still gets its `s_max` box), and it keeps
  a declared one.
- **Constant power factor:** the row
  $\textcolor{red}{\mathrm{pf}_r}\,Q_{r,k}+\sqrt{(1-|\textcolor{red}{\mathrm{pf}_r}|)(1+|\textcolor{red}{\mathrm{pf}_r}|)}\;P_{r,k}=0$
  on the bilinear power (`ibr_power_factor`). It is the law of the
  [AC model](ibr/ac_model.md#Reactive-power-control-law) with the square root
  factored for accuracy, without the unbounded $\tan(\arccos|\mathrm{pf}|)$ at
  small $|\mathrm{pf}|$. A malformed, zero, out-of-range or underflowing `pf`
  is rejected with `E.INT.CONSTANT_PF_INVALID`, stricter than the schema's
  numeric range; remove the `power_factor` sub-object to request freely
  dispatchable Q.
- **Volt-VAr:** $q_{r,k}$ equals the rating times the smoothed curve of the
  monitored voltage (`ibr_q_volt_var`). The law is static: it has no hysteresis,
  filtering or response time, so a time series does not follow an OpenDSS
  `InvControl` that uses those settings.
- **Volt-Watt:** a cap $p_{r,k}\le\textcolor{red}{P^{\text{base}}_{r,k}}\,f^{\text{VW}}$
  on top of the `p_max` bound, so the tighter of the two applies
  (`ibr_p_volt_watt`). It is stamped beside a constant power factor too: where
  the cap binds, the reactive power falls with the active power along the
  power-factor line. `P_AVAILABLE` splits `p_avail` over the coils by
  `_ibr_p_avail_per_coil`, the one rule shared with augmentation and
  `solution_check`: in proportion to `s_max`, and in equal shares when the
  ratings are missing, too few, invalid or negative, or sum to zero. A two-terminal `SINGLE_PHASE`
  unit is one coil and keeps the whole of `p_avail`, whether its terminals are
  phase–neutral or phase–phase.
- **Monitored voltage.** Each curve reads the magnitude its own
  `voltage_reference` selects, independent of the coil voltage of the power
  equation; the six values are defined under
  [Monitored voltage](ibr/control_profile.md#3.-Monitored-voltage). The
  magnitude is an auxiliary variable $u\ge0$ with $u^2=|\textcolor{blue}{V}|^2$
  (`umag_var`), built only for the quantities a curve reads and shared between
  Volt-VAr and Volt-Watt when they read the same one. The legacy
  `voltage_aggregation` field, when present, overrides the aggregation of
  every curve; on a `SINGLE_PHASE` unit `AVERAGE` has no effect and warns.
- **Redundant equalities.** When static bounds already imply a law (a coil
  pinned at $Q=0$ under a unity power factor, a coil whose pinned P and Q lie
  on the power-factor line, a flat Volt-VAr curve at the pinned Q, a DC-link
  balance implied by pinned coil powers), the builder does not stamp the law a
  second time. Values that do not satisfy the law keep the row, so the conflict
  stays visible.
- **Minimum power factor.** A configured minimum-power-factor policy adds
  $P_{r,k}\ge0$ and a wedge on $Q_{r,k}$ beside any control law; see
  [Minimum power factor for generation](@ref).

!!! warning "Control requests the engine cannot apply are refused"
    A control profile is applied as declared or not at all. The OPF and the
    power flow stop with an `ArgumentError` that names the IBR, the setting and
    the Finding code when an IBR asks for:

    - a `volt_var` without four breakpoints, two `q_limits`,
      `q_unit = "VA_FRACTION"` and `q_ref = "VAR_MAX"`, or with `p_min_for_q`
      or `p_min_for_q_max`;
    - a `volt_watt` without two breakpoints, two `p_limits`,
      `p_unit = "VA_FRACTION"` and `p_ref` in `S_MAX`/`P_MAX`/`P_AVAILABLE`;
    - a Volt-VAr or Volt-Watt law on a `THREE_LEG` unit;
    - `power_factor` together with `volt_var`;
    - a law no solver models (`watt_var`, `watt_pf`, `power_sharing`,
      `sequence_current_limits`, `droop`, `gfm_voltage`);
    - an unknown `voltage_reference` or `voltage_aggregation`, or a `PP`
      reference on a `FOUR_LEG` unit with one phase;
    - `priority = "ACTIVE"`;
    - a profile that does not exist.

    Validation reports the same cases (see
    [Control profiles](control-profile.md#Findings)). A profile that no IBR
    names does not affect the model. To solve without the control, remove the
    IBR's `control_profile`.

`solution_check` reads the same coils, monitored voltage and current limits
as the builder, including the smaller `i_max` entry of a `SINGLE_PHASE` unit
and the neutral entry of a `FOUR_LEG` unit. It checks supplied Q values
against the declared Q bounds with `E.SOL.IBR_Q_VIOLATION` and
`I.SOL.IBR_Q_ACTIVE`, using the power-bound tolerance with a 1 var absolute
floor. It checks the same control laws: the power-factor line, the Volt-VAr
curve, the Volt-Watt cap and the DC-link range; it does not authenticate the supplied result or substitute live
coefficient-provider values for case data. The aggregate `n_inv_violations`
and `n_inv_active` counts include both P- and Q-bound Findings.

#### [Smoothed droop curves](@id ibr-droop-encoding)

The piecewise-linear laws are stamped in the
[hinge form](ibr/control_profile.md#Hinge-form) with each hinge
$\max(0,\cdot)$ replaced by a smooth surrogate, so the corners are
differentiable for a gradient-based solver. The default surrogate is the
softplus $\varepsilon\log(1+e^{x/\varepsilon})$, evaluated with the
numerically stable `log1pexp`/`logistic` from
[StatsFuns.jl](https://github.com/JuliaStats/StatsFuns.jl) and registered as a
JuMP nonlinear operator with analytic derivatives. The smoothing width is
$\varepsilon = \texttt{volt\_var\_watt\_eps}\times$ the mean breakpoint
voltage, with the default `volt_var_watt_eps = 2e-3` a keyword of
[`solve_opf`](@ref), [`solve_pf`](@ref) and [`solve_feasibility_opf`](@ref); $\varepsilon\to0$ recovers the kinked curve. The smoothed
curve differs from the exact one by up to about $\varepsilon\ln2$ times the
segment slope at a breakpoint and by a negligible amount a few $\varepsilon$ away;
the [Droop curve encodings](../relu_softplus_encoding.md) note derives the
derivatives and this bound.

The `droop_encoding` keyword selects the surrogate:

- `:softplus` (default);
- `:quadratic_spline`, identical to the kinked curve outside a band of
  half-width $4\varepsilon\ln2$ around each breakpoint, with the same peak
  error $\varepsilon\ln2$, so the same `volt_var_watt_eps` gives the same
  accuracy;
- `:cubic_spline`, with the same peak error, exact outside
  $\pm6\varepsilon\ln2$, and twice continuously differentiable where the
  quadratic spline is once;
- `:swish`, the encoding $z\,\sigma(z/\varepsilon)$ for a backend with native
  logistic support (also spelled `softplus=:swish`); it is solver-specific and
  does not keep softplus's monotonicity or convexity;
- `:convex_hull`, which relaxes each law to the convex hull of its curve over
  the bus's voltage window: linear rows, a lower bound on the exact laws, OPF
  only.

The `softplus` keyword selects the implementation of the softplus:
`:user_defined` (default, the registered operator) or `:builtin` (the same
function written with JuMP's built-in nonlinear primitives, for
differentiation wrappers that cannot see a registered operator). A curve with
numeric coefficients gets one hinge per breakpoint; a curve with live
coefficients keeps one pair of hinges per segment, so a parameter update does
not change the model structure. With `droop_pruning=true`, knots that the
bus's voltage window makes inactive are pruned before stamping; see
[Pruning in the OPF](@ref droop-window-opf).

Breakpoints are SI volts of the monitored quantity and are divided by the
voltage base of the host bus at build time, so the droop is the same in SI
and per-unit mode. Curve coefficients can be registered as live parameters
for repeated solves. Regional default characteristics (for example
AS/NZS 4777.2:2020 "Australia A" for Queensland) are added by
[`augment_case`](@ref) from the `[augment.smart_ibr]` config section. The
[VVWO tutorial](../tutorial_vvwo.md) solves a Volt-VAr-Watt case end to end.

#### [STATCOMs](@id ibr-statcom)

A STATCOM (a D-STATCOM in distribution terms) is a shunt-connected
voltage-source converter with no active-power source. It is an IBR with
`prime_mover = "STATCOM"` (or `"DSTATCOM"`), not a separate element, because
it is the same converter as any other grid-tied inverter. The OPF builder does
not read the prime mover. Validation checks that it is one of the allowed
values (`W.SPEC.INV_PRIME_MOVER`) and warns when a `PV` unit has a negative
`p_min` (`W.DOM.INV_PV_ABSORBS`) or a coupled `BATTERY`
whose coils may absorb has no `p_dc_min` (`W.DOM.IBR_DC_LINK_NO_CHARGE`). Augmentation fills missing bounds from it:
an absent `p_min` becomes zero for `PV`, and $-$`p_max` for `BATTERY` when
`p_max` is given. For a STATCOM:

- absent per-coil active-power bounds become zero
  ($\textcolor{red}{P^{\min}_{r,k}}=\textcolor{red}{P^{\max}_{r,k}}=0$,
  converter losses neglected), or $\mp\textcolor{red}{S^{\max}_{r,k}}$ when
  `dc_link_coupled` is set;
- when both reactive bounds are absent they become the full rating,
  $\textcolor{red}{Q^{\max}_{r,k}}=\textcolor{red}{S^{\max}_{r,k}}$ and
  $\textcolor{red}{Q^{\min}_{r,k}}=-\textcolor{red}{S^{\max}_{r,k}}$;
- absent DC-link bounds become $0/0$.

Bounds already in the case are kept. The apparent-power circle, the optional
`i_max` and any Volt-VAr profile then apply unchanged. The
[`add_statcom!`](@ref) helper writes such an IBR directly. A battery-backed
D-STATCOM that can also dispatch active power is an IBR with another prime
mover, such as `BATTERY`.

#### [Shared DC link](@id ibr-dc-link)

With `dc_link_coupled = true` and no `dc_bus`, the builder adds the DC-link
balance of the [AC model](ibr/ac_model.md#DC-link-balance) on the sum of the
bilinear coil powers. Equal bounds give one equality row
(`ibr_dc_power_equality`); otherwise two rows, `ibr_dc_power_lower` and
`ibr_dc_power_upper`. An absent bound is read as zero. The per-coil boxes
still apply, so circulation needs boxes wide enough to allow it; augmentation
opens them to $\mp\textcolor{red}{S^{\max}_{r,k}}$ for a coupled STATCOM.

Augmentation fills absent bounds with $0/0$ for a STATCOM. For any other
device the upper bound is `p_avail`, else the sum of `p_max` when that is
declared, else zero, and the lower bound is zero except for a `BATTERY`. The
coupling then lets a curtailable inverter redistribute its available power
across the phases. For a `BATTERY`, whose absent `p_min` is filled first, the
lower bound is the sum of `p_min` when that is negative, so it can charge; the
[augmentation reference](@ref "STATCOMs and active power circulation")
tabulates the cases. Without augmentation, a battery that leaves out `p_dc_min`
can circulate power and cannot charge (`W.DOM.IBR_DC_LINK_NO_CHARGE`). With
a `dc_bus`, the net power is balanced through DC KCL instead, and augmentation
fills no DC-link bounds; see [DC networks](dc.md).

On a resistive LV feeder, circulating active power between phases moves the
phase voltages more than reactive support alone; the
[D-STATCOM unbalance study](@ref statcom-unbalance) shows it on one feeder.
The balance is the steady-state DC-link power balance of the four-wire
converter models of Heidari and Geth and of Deakin, Heidari and Deng (cited in
[that study](@ref refs-statcom)).

#### Power flow

`solve_pf` keeps the power equations, the control equalities and the declared
`q_min`/`q_max`, and drops the apparent-power circle and the current limits. It
requires each coil's power to be determined; see
[Power-flow inverter controls](../opf.md#Power-flow-inverter-controls).

### Source map

| Constraint | Code location |
|------------|---------------|
| Coil current variables | `ibr.jl:_add_ibr_variables!` |
| Coil voltage, KCL, current limits, DC-link balance | `ibr.jl:_add_ibr_constraints!` |
| P/Q box, apparent-power circle, control laws | `ibr.jl:_apply_ibr_phase!` |
| Monitored voltage | `ibr.jl:_monitor_U`, `control_curves.jl:umag_var` |
| Volt-VAr / Volt-Watt curves | `ibr.jl:_resolve_volt_var`, `_resolve_volt_watt`; `control_curves.jl` |
| Neutral-return current limit | `data_utils.jl:_neutral_current_limit!` |
| Coils, law precedence, curve bases, `p_avail` split | `src/validation/ibr_rules.jl` |
| STATCOM and DC-link defaults | `src/augmentation/ibr.jl` |
| Objective (per-coil `cost`) | `objective.jl` |
| Shared DC bus | `dcnetwork.jl:_couple_converter_to_dc!` (see [DC networks](dc.md)) |

## Evidence

Rows `ibr` and `ibr_control` of the [evidence matrix](@ref validation-matrix)
record the checks:

- **Equations.** The coil and terminal equations of the AC model page on a
  solved four-wire point, the rating equations at their limits and the
  constant-power-factor relation, within 1e-6 VA and 1e-7 A
  (`ibr_spec_equations_tests.jl`); the three-leg topology against an oracle
  built from the fixture data alone (`three_leg_physics_tests.jl`).
- **Closed form.** The intersection of the power-factor line with a reactive
  bound, within 1e-3 VA (`ibr_reactive_limits_tests.jl`); the alternative
  droop encodings against hand-derived curves, within 1e-3 var and 1e-3 W
  (`droop_encoding_tests.jl`).
- **Control laws.** The solved point on the Volt-VAr curve and under the
  Volt-Watt cap, with the curve evaluated at voltages recomputed from the
  reported phasors, within 1e-3 var and 1e-2 W of the smoothed curve
  (`ibr_spec_equations_tests.jl`).
- **OpenDSS.** Current injection at a pinned dispatch and at a fixed power
  factor, single-phase and four-leg, against the OpenDSS PVSystem: complex node
  voltages within 0.01 V or 2e-4 relative, whichever is larger
  (`powerflow_comparison_tests.jl`). The deck and the BMOPF network are
  written from one specification, so a misreading of it would reach both. The
  converted deck is compared as well, for each connection and both
  power-factor signs (`pvsystem_import_tests.jl`); see
  [PV systems](@ref pvsystem-import).

## Reconciliation notes

!!! warning "IBR is not in the Task Force PDF"
    The entire `ibr` object (topologies, smart-inverter control profiles, the
    shared-DC-link coupling and the grid-forming fields) is a BMOPFTools
    extension with no counterpart in the Task Force PDF. The
    [AC model](ibr/ac_model.md) is the draft proposed for the superseding
    specification; its [staging notes](ibr/staging.md) list the open points.

## See also

- [Inverter-based resources: AC model](ibr/ac_model.md): the physics.
- [Control profiles](control-profile.md): the `control_profile` fields.
- [Generators](generator.md): the same bilinear power form without a control
  law.
- [DC networks](dc.md): a converter with a DC port.
- [Current vs. apparent-power limits](../opf.md#Current-vs-apparent-power-limits).
