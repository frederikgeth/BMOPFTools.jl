# Control profiles

A **control profile** is a reusable smart-inverter control law, referenced by
[IBRs](ibr.md) the way lines reference a linecode. Several IBRs can share one
profile. A profile holds data only: it has no variables of its own.

The laws themselves (constant power factor, Volt-VAr, Volt-Watt), the
monitored voltage and the hinge form of the curves are stated on
[Control profiles: control laws](ibr/control_profile.md), a draft staged for
the Task Force specification. This page is the BMOPFTools reference for the
`control_profile` object: its fields, the forms BMOPFTools applies, and the
Findings that check it. Symbols are defined in [Notation](notation.md).

## Fields

A profile is an entry of the top-level `control_profile` object, keyed by its
string ID; an IBR refers to it through its `control_profile` field. Every entry
is optional, and the presence of a law's sub-object activates that law. These
are the one set of field tables for the object; a test checks them against
the schema (`src/validation/schemas/draft_bmopf_schema.json`).

| Field | Type | Description |
|-------|------|-------------|
| `power_factor` | object | Constant power factor; see [below](#power_factor) |
| `volt_var` | object | Volt-VAr: reactive power as a function of a monitored voltage magnitude |
| `volt_watt` | object | Volt-Watt: a cap on active power as a function of a monitored voltage magnitude |
| `priority` | string | `REACTIVE` (default) or `ACTIVE`; see [below](#priority) |

A profile carries at most one reactive law. A profile with both
`power_factor` and `volt_var` is reported as an error
(`E.INT.CONTROL_PROFILE_CONFLICT`); `volt_watt` may be combined with either.
The schema tolerates further sub-objects for forward compatibility. The names
`watt_var`, `watt_pf`, `power_sharing`, `sequence_current_limits`, `droop` and
`gfm_voltage` are reserved for laws that no solver models: a profile with one of
them is reported (`E.INT.CONTROL_LAW_UNSUPPORTED`), and the OPF and power flow
refuse an IBR that uses it. Any other name has no meaning and is reported as an
unknown field.

### `priority`

Which power a unit at its rating keeps when a reactive control law asks for
more than the rating allows. Under reactive priority (`"REACTIVE"`) the law
keeps its reactive power and the active power is reduced, as AS/NZS
4777.2:2020 (clause 3.3.2.3) and IEEE 1547-2018 require; under active priority
(`"ACTIVE"`) the reactive power would be clipped. Only `"REACTIVE"` is
modeled. Validation reports `"ACTIVE"` as `E.INT.IBR_PRIORITY_UNSUPPORTED`,
with evidence of whether the two would give the same law over the declared
voltage window, and the OPF and power flow refuse it with an `ArgumentError`.
See [Droop curves on the voltage window](../droop_window.md) for the two rules
in the P-Q plane.

### `power_factor`

| Field | Type | Unit | Req. | Description |
|-------|------|:----:|:----:|-------------|
| `pf` | number | – | ✔ | Signed power factor, $0<\lvert\mathrm{pf}\rvert\le1$; positive absorbs reactive power while generating, negative injects it |

The law is the
[constant power factor](ibr/control_profile.md#Constant-power-factor). `pf`
must be a finite real number, not a Boolean; zero is rejected
(`E.INT.CONSTANT_PF_INVALID`), not read as disabling the law. Remove the
sub-object to make reactive power dispatchable. The same signed law applies to
a coil that absorbs active power; the minimum-power-factor envelope, a
separate policy configured in `extras`, applies to generation only (see
[Minimum power factor for generation](@ref)).

### `volt_var`

| Field | Type | Unit | Req. | Description |
|-------|------|:----:|:----:|-------------|
| `voltage_reference` | string | – | | Monitored voltage, one of the [six values](#Voltage-reference); default `PN_PER_PHASE` |
| `breakpoints` | number[4] | V | | Strictly increasing breakpoints $[U_1,U_2,U_3,U_4]$; needed for the law to apply |
| `q_limits` | number[2] | – | | $[q^{\text{abs}},\,q^{\text{inj}}]$, in `q_unit`; needed for the law to apply |
| `q_unit` | string | – | | `VA_FRACTION` (fraction of `s_max`; default, the only supported value) or `VAR` |
| `q_ref` | string | – | | `VAR_MAX` (limits are fixed fractions of `s_max`, not of `q_max`, see [Base of `VAR_MAX`](@ref ibr-var-max-base); default, the only supported value) or `VAR_AVAILABLE` (limits that scale with the remaining apparent power) |
| `p_min_for_q` | number | – | | Active-power threshold below which reactive output is zero (OpenDSS `%PminNoVars`, a percentage); no unit is defined because the field is not modeled, and the OPF refuses the case when it is present |
| `p_min_for_q_max` | number | – | | Active-power threshold below which reactive capability is derated (OpenDSS `%PminkvarMax`, a percentage); no unit is defined because the field is not modeled, and the OPF refuses the case when it is present |

The law is [Volt-VAr](ibr/control_profile.md#Volt-VAr). The **Req.** column
follows the schema, which requires neither `breakpoints` nor `q_limits`; the
builder refuses a law without four breakpoints and two limits
(`E.INT.VOLT_VAR_SHAPE`).

### `volt_watt`

| Field | Type | Unit | Req. | Description |
|-------|------|:----:|:----:|-------------|
| `voltage_reference` | string | – | | Monitored voltage, one of the [six values](#Voltage-reference); default `PN_PER_PHASE` |
| `breakpoints` | number[2] | V | | Strictly increasing breakpoints $[U_5,U_6]$; needed for the law to apply |
| `p_limits` | number[2] | – | | $[p^{\text{low}},\,p^{\text{high}}]$, in `p_unit`; needed for the law to apply |
| `p_unit` | string | – | | `VA_FRACTION` (fraction of the `p_ref` base; default, the only supported value) or `W` |
| `p_ref` | string | – | | Base: `S_MAX` (default), `P_MAX` or `P_AVAILABLE` |

The law is [Volt-Watt](ibr/control_profile.md#Volt-Watt), including the base
each `p_ref` selects and how `P_AVAILABLE` divides the device's `p_avail` over
its coils. As for `volt_var`, the schema does not require `breakpoints` and
`p_limits`, but the builder refuses a law without two of each
(`E.INT.VOLT_WATT_SHAPE`).

### Voltage reference

`voltage_reference` takes one of six values, a monitored quantity crossed with
an aggregation: `PN_PER_PHASE` (default), `PG_PER_PHASE`, `PP_PER_PHASE`,
`PN_AVERAGED`, `PG_AVERAGED` and `PP_AVERAGED`. `PN` is phase to neutral,
`PG` phase to earth and `PP` phase to the next phase cyclically; `PER_PHASE`
gives each coil its own magnitude and `AVERAGED` gives every coil the mean of
the magnitudes. The magnitudes, and what they mean for a `SINGLE_PHASE`
device, are defined under
[Monitored voltage](ibr/control_profile.md#3.-Monitored-voltage).

The legacy IBR-level `voltage_aggregation` field (`PER_PHASE` or `AVERAGE`,
renamed from `voltage_ref` by `migrate`), when present, overrides the
aggregation implied here.

## Absent, zero and degenerate values

| Case | Engine behavior | Finding | Test |
|---|---|---|---|
| No law sub-object | Reactive power dispatchable within its bounds | – | – |
| `pf` zero, non-finite or outside −1…1 | The OPF build refuses the profile | `E.INT.CONSTANT_PF_INVALID` | `ibr_minimum_pf_tests.jl` |
| `pf` of magnitude 1 | The law reads $Q=0$ | – | `ibr_reactive_limits_tests.jl` |
| `power_factor` with `volt_var` | The OPF and power flow refuse the case | `E.INT.CONTROL_PROFILE_CONFLICT` | `volt_var_watt_tests.jl` |
| `power_factor` with `volt_watt` | Both apply | – | `ibr_power_factor_volt_watt_tests.jl` |
| A reserved law that no solver models | The OPF and power flow refuse the case | `E.INT.CONTROL_LAW_UNSUPPORTED` | `volt_var_watt_tests.jl` |
| Wrong number of breakpoints or limits | The OPF and power flow refuse the case | `E.INT.VOLT_VAR_SHAPE`, `E.INT.VOLT_WATT_SHAPE` | `volt_var_watt_tests.jl` |
| Breakpoints not strictly increasing | The build refuses the curve | `E.INT.VOLT_VAR_BREAKPOINTS`, `E.INT.VOLT_WATT_BREAKPOINTS` | `finding_coverage_structure_tests.jl` |
| `q_limits` out of order | The curve is built as given | `W.INT.VOLT_VAR_QLIMITS` | `finding_coverage_structure_tests.jl` |
| `p_limits` outside $0\le p^{\text{low}}\le p^{\text{high}}\le1$ | The curve is built as given; reversed entries give a ceiling that rises with the voltage | `W.INT.VOLT_WATT_PLIMITS` | `ibr_volt_watt_inputs_tests.jl` |
| Unsupported `q_unit`, `q_ref`, `p_unit`, `p_ref`, or `p_min_for_q`/`p_min_for_q_max` present | The OPF and power flow refuse the case | `E.INT.DROOP_UNSUPPORTED` | `volt_var_watt_tests.jl` |
| Unknown `voltage_reference`, or a curve that is not an object | The OPF and power flow refuse the case | `E.INT.DROOP_UNSUPPORTED` | `volt_var_watt_tests.jl` |
| A curve on a `THREE_LEG` IBR, or a `PP` reference on a `FOUR_LEG` IBR with one phase | The OPF and power flow refuse the case | `E.INT.DROOP_UNSUPPORTED` | `volt_var_watt_tests.jl` |
| A `PN` reference on an IBR with no neutral terminal | The coils return to the 0 V reference, so the curve reads the phase-to-earth voltage, with a warning | – | `volt_var_watt_tests.jl` |
| The IBR names a profile that does not exist | The OPF and power flow refuse the case | `E.INT.UNKNOWN_CONTROL_PROFILE` | `volt_var_watt_tests.jl` |
| An unsupported profile that no IBR names | No effect on the model | The code of its defect | `volt_var_watt_tests.jl` |
| Volt-Watt base absent on the device | The base is zero, so $P\le0$ | `E.INT.VOLT_WATT_BASE_MISSING` | `ibr_volt_watt_inputs_tests.jl` |
| Volt-Watt base negative | Built as given | `E.INT.VOLT_WATT_BASE_NEGATIVE` | `ibr_volt_watt_inputs_tests.jl` |
| `priority = "ACTIVE"` | The OPF and power flow refuse it | `E.INT.IBR_PRIORITY_UNSUPPORTED` | `vvwc_priority_guard_tests.jl` |

## Findings

The [Finding-code reference](../findings.md) has the full text. The codes that
check a control profile and the controlled operating point are:

| Code | Severity | Condition |
|---|---|---|
| `E.INT.CONSTANT_PF_INVALID` | E | `pf` missing, not a number, zero, non-finite or outside −1…1 |
| `E.INT.CONTROL_PROFILE_CONFLICT` | E | `power_factor` together with `volt_var` |
| `E.INT.CONTROL_LAW_UNSUPPORTED` | E | A reserved law that no solver models |
| `E.INT.VOLT_VAR_SHAPE`, `E.INT.VOLT_WATT_SHAPE` | E | Wrong number of breakpoints or limits |
| `E.INT.VOLT_VAR_BREAKPOINTS`, `E.INT.VOLT_WATT_BREAKPOINTS` | E | Breakpoints not strictly increasing |
| `E.INT.DROOP_UNSUPPORTED` | E | A curve option the builder does not implement, or a curve the device cannot carry |
| `E.INT.UNKNOWN_CONTROL_PROFILE` | E | An IBR names a profile that does not exist |
| `E.INT.IBR_PRIORITY_UNSUPPORTED` | E | `priority = "ACTIVE"` |
| `E.INT.VOLT_WATT_BASE_MISSING`, `E.INT.VOLT_WATT_BASE_NEGATIVE` | E | The base `p_ref` selects is absent or negative on a device |
| `W.INT.VOLT_VAR_QLIMITS`, `W.INT.VOLT_WATT_PLIMITS` | W | Curve limits out of order or range |
| `W.DOM.VOLT_VAR_EXCEEDS_CAPABILITY` | W | The Volt-VAr law asks for more than the coil can give in the voltage window |
| `W.DOM.DROOP_BREAKPOINT_OUTSIDE_BAND` | W | Every breakpoint lies on one side of the band of the voltage the curve reads, or of its nominal value where the bus declares no limits |
| `E.SOL.IBR_PF_DEVIATION` | E | Solved point off the constant-power-factor line |
| `E.SOL.IBR_VOLT_VAR_DEVIATION` | E | Solved point off the Volt-VAr curve |
| `I.SOL.CONTROLLER_COMPLIANCE` | I | Volt-Watt cap compliance of the solved point |
| `W.SOL.VOLT_VAR_PRIORITY_NOT_APPLIED`, `I.SOL.VOLT_VAR_ACTIVE_CURTAILMENT`, `I.SOL.IBR_BELOW_AUTONOMOUS` | W, I | Active power of a Volt-VAr coil against reactive power priority |

## Implementation in BMOPFTools

How each law becomes a row of the OPF, the smoothed curves and the refused
settings are on [Inverter-based resources: control laws](@ref ibr-control-laws).
The rules specific to the profile object:

- **Supported forms.** The builder applies a law only in the forms marked as
  supported in the tables above. A profile that uses `q_unit = "VAR"`,
  `q_ref = "VAR_AVAILABLE"` or `p_unit = "W"`, or that gives
  `p_min_for_q` or `p_min_for_q_max`, is reported as
  `E.INT.DROOP_UNSUPPORTED`, and the OPF and power flow refuse the case with an
  `ArgumentError`.
- **`power_factor` with a curve.** With `volt_watt`, both apply, as the
  [control laws](ibr/control_profile.md#4.-Properties-and-boundary-cases) state.
  In a power flow the active power is a fixed setpoint, so a setpoint above the
  cap has no solution. With `volt_var`, the integrity check reports an error
  (`E.INT.CONTROL_PROFILE_CONFLICT`), and the OPF and power flow refuse the case.
- **Volt-Watt base.** A device whose active Volt-Watt law selects a base it
  does not declare (`s_max` for `S_MAX`, `p_max` for `P_MAX`, `p_avail` for
  `P_AVAILABLE`) is reported as `E.INT.VOLT_WATT_BASE_MISSING`, one per device;
  a curve the builder refuses is not checked. If the model is built anyway, the
  base is zero, that is $P\le0$, in the builder and in `solution_check` alike.
  Augmentation can supply a missing `p_max` (from `p_avail` or `s_max`); it
  does not supply `p_avail`. A negative selected base is
  `E.INT.VOLT_WATT_BASE_NEGATIVE`, with the same rule as the
  minimum-power-factor check; a zero base is accepted.
- **`p_avail` split.** Augmentation, the builder and `solution_check` share one
  rule for dividing `p_avail` over the coils, the weights of the Volt-Watt
  law: a missing `p_max` derived from `p_avail` equals the `P_AVAILABLE` base
  coil by coil.
- **Voltage reference.** The coils of a device with no neutral terminal return
  to the 0 V reference, so a `PN` reference reads the phase-to-earth voltage,
  with a warning. An unknown value, and a `PP` reference on a `FOUR_LEG` device
  with one phase, are refused (`E.INT.DROOP_UNSUPPORTED`).
- **Topology.** The builder applies the curves to `SINGLE_PHASE` and
  `FOUR_LEG` IBRs only, and refuses a curve on a `THREE_LEG` IBR; the constant power factor applies to every topology.
- **Per unit.** Breakpoints are divided by the voltage base of the host bus.
  Curve coefficients can be registered as live parameters for repeated solves.

## Reconciliation notes

!!! warning "Control profiles are not in the Task Force PDF"
    The `control_profile` object and its smart-inverter laws are a BMOPFTools
    extension with no counterpart in the Task Force PDF. They pair with the
    [IBR](ibr.md) object; the staged
    [control laws](ibr/control_profile.md) are the draft proposed for the
    superseding specification.

## See also

- [Control profiles: control laws](ibr/control_profile.md): the laws.
- [Inverter-based resources](ibr.md): the devices that refer to a profile.
- [Droop curve encodings](../relu_softplus_encoding.md) and
  [Droop curves on the voltage window](../droop_window.md).
- [Time series](timeseries.md): a time series scales a parameter; a control
  profile is a law that reacts to the solved voltage.
