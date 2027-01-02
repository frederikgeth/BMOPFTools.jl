# Augmentation reference

This page lists the passes, flags, defaults and recipe fields of the
case-preparation operations, the manifest they return, and the keywords of
every scenario edit, followed by their docstrings. It is organized for
lookup. For the order of the operations, a worked example and how to read
the manifest, see the [Case augmentation](augmentation.md) guide; for when to
use each scenario edit and the physics behind it, see
[Scenario edits](scenario_edits.md).

## [Fields written by each operation](@id fields-by-operation)

Use this table to find which operation can have written a field of a prepared
case; the manifest then gives the rule and the confidence. Numbers are pass
numbers. `augment_case` fills missing fields only, except pass 7 with
`mode = "replace"`. Placement and
`augment_case` never write the same field: placement writes the nameplate and
the active-power side, and `augment_case` writes the bounds derived from
them.

| Component | `fix_case` | `add_generators`, `add_ibrs`, `add_statcom!` | `augment_case` | Scenario edits |
|---|---|---|---|---|
| `bus` | removes buses with no path to a source, and their elements (1); removes satisfied source-bus bounds (5); `perfectly_grounded_terminals` (7) | — | `v_declared` (0); `v_min`/`v_max`, `vpn_*`, `vpp_*`, `vuf_max` (1); `va_nom`, `va_diff_*` (1, opt-in) | `perfectly_grounded_terminals` (`GroundingEdit`, `:ideal`; `SourceImpedanceEdit`, at the source's former bus); `terminal_names`, `vpn_*` at a collapsed leaf (`ServicePhaseEdit`); adds the source's internal bus (`SourceImpedanceEdit`) or upstream bus (`UpstreamSupplyEdit`) |
| `line`, `switch`, `linecode` | merges series lines and removes stubs (2); removes earthed ideal conductors (8); lines to switches (4); `i_max` from neighbors (6) | — | linecode `i_max` from a named standard conductor (2, opt-in), else estimated from R₁₁ (2, opt-in); `i_max` from `s_max` (2, opt-in) | `terminal_map_from`/`_to`, cloned `linecode` (`ServicePhaseEdit`); adds a Thevenin `line` and `linecode` (`SourceImpedanceEdit`); linecode `i_max`, replaced with a standard conductor's rating (`ConductorSnapEdit`) |
| `wire_data` | — | — | `i_max`; `r_dc`, `alpha_20`, `r_ac`, `temperature_ref`, `gmr`, `radius` if asked (2, opt-in) | the same fields, replaced with a standard conductor's (`ConductorSnapEdit`) |
| `transformer` | zeroes placeholder leakage (10) | — | leakage `r/x_series_from`, `r/x_series_to`, `g_no_load`, `b_no_load`; `tap_min`/`tap_max` if asked (7, opt-in) | the same fields, replaced with a chosen unit's; removes `r/x_series`, `r/x_series_to_2`, `no_load_shunt` (`TransformerSnapEdit`); adds a `delta_wye` supply transformer (`UpstreamSupplyEdit`) |
| `shunt`, `capacitor` | removes grounding shunts (7); capacitive shunt to `capacitor` (9) | — | — | adds or replaces neutral-to-earth `shunt`s (`GroundingEdit`) |
| `load` | removes zero loads (3) | — | — | `model`, ZIP coefficients or exponents, `v_nom` (`LoadLawEdit`); `configuration`, `terminal_map`, `p_nom`, `q_nom`, `v_nom` (`DeltaLoadEdit`, `ServicePhaseEdit`) |
| `generator` | `s_max` (11, opt-in) | `bus`, `terminal_map`, `configuration`, `p_min`, `p_max`, `cost` | `q_min`, `q_max` (3); per-conductor `i_max` shape | — |
| `ibr` | — | `bus`, `terminal_map`, `topology`, `prime_mover`, `s_max`, `p_avail`, `cost`; `dc_link_coupled` (`add_statcom!`) | `p_min`, `p_max`, `q_min`, `q_max`, `p_dc_min`, `p_dc_max` (4); per-conductor `i_max` shape | — |
| `control_profile` | — | — | Volt-var and Volt-watt fields (5, opt-in) | — |
| `voltage_source` | — | — | `cost` (3) | `v_magnitude` (`SourceVoltageEdit`); `bus`, `terminal_map`, `v_magnitude`, `v_angle` (`SourceImpedanceEdit`, `UpstreamSupplyEdit`) |
| `dc_bus`, `dc_source` | — | — | `v_dc_min`/`v_dc_max`, `p_min`/`p_max` (6) | — |

Scenario edits also record their baselines in `extras.scenario_provenance`.

## [`fix_case` — structural repairs](@id fix)

Twelve passes run in order. Each is independently controlled by the
corresponding `apply_*` flag in [`FixRecipe`](@ref). Review the manifest against
your study: removing disconnected assets changes its scope. Finite-impedance
idealization and grounding changes are opt-in approximations.

| # | Pass | Flag | Default | Effect |
|---|---|---|---|---|
| 1 | Largest connected component | `apply_largest_component` | `true` | Drops buses, lines, loads, generators, and shunts that have no path to a voltage source. |
| 2 | Simplify network | `apply_simplify_network` | `true` | Merges consecutive same-linecode series lines; removes dangling stub lines (wraps [`simplify_network`](@ref)). |
| 3 | Remove zero loads | `apply_remove_zero_loads` | `true` | Deletes loads with `p_nom = q_nom = 0` on all phases, which are electrically inert. |
| 4 | Low-impedance lines → switches | `apply_low_impedance_to_switch` | `false` | Idealizes lines below `low_impedance_threshold_ohm` (default `domain_rules.z_line_min_ohm` = 10⁻⁴ Ω, the threshold of `W.DOM.LINE_LOW_IMPEDANCE`) as switches. Retains current ratings; skips shunted lines and unsupported extra branch limits. Small finite impedance is still an approximation to zero. |
| 5 | Source bus bounds | `apply_source_bus_bounds` | `true` | Removes satisfied `v_*`, `vpn_*`, and `vpp_*` magnitude bounds only when the required terminal voltages are explicitly fixed. Retains inconsistent, unknown, sequence and angle bounds; preserves `va_nom`. |
| 6 | Adjacent current bounds | `apply_adjacent_current_bounds` | `false` | Infers `i_max` for lines/switches that lack it from directly adjacent elements (one hop). Transformers contribute `s_rating / (√3 × V_ref)`; lines and switches propagate their own `i_max`. Takes the minimum over all adjacent bounds. With `adjacent_current_bound_mode = :scale_only` the bound is recorded as a [current-scale hint](#Current-scale-hints) instead, and no limit is added. |
| 7 | Perfect grounding | `apply_perfect_grounding` | `false` | Promotes grounding shunts whose `1/\|Y₁₁\| < threshold` (default 0.1 Ω) to `perfectly_grounded_terminals` and removes the shunt. **Changes OPF physics** (forces `V_n = 0`). |
| 8 | Remove earthed ideal conductors | `apply_remove_earthed_ideal_conductors` | `true` | Drops ideal conductors whose two ends are both perfectly grounded, or that only repeat a regulator's built-in bond. Exact. |
| 9 | Capacitive shunts → capacitors | `apply_shunt_to_capacitor` | `false` | Re-represents a purely capacitive shunt as a first-class `capacitor`, only when the round trip is exact. |
| 10 | Snap placeholder transformer leakage | `apply_snap_transformer_impedance` | `false` | Zeroes a two-winding transformer's tiny non-zero series impedance (`\|Z\| < snap_transformer_z_min_pu`, default `domain_rules.xfmr_z_min_pu` = 0.1 % on the rating base). |
| 11 | Generator apparent-power rating | `apply_generator_s_max` | `false` | Writes `s_max` for generators with a phase that has no reactive-power bound; see below. Can remove dispatches that were feasible. Also available alone as [`bound_generator_reactive_power`](@ref). |
| 12 | Taps that feed nothing | `apply_fix_unloaded_taps` | `false` | Fixes the free tap of a transformer with no load, generator or IBR downstream at its declared value. Skips a unit whose tap decides more than 1 % of its rating in no-load power, or behind which a voltage limit, a rating or a current limit may not hold there; see below. |

**Pass 8 — earthed ideal conductors.** An ideal conductor is a closed switch
pole, or a line conductor with zero self and mutual impedance. If both its ends
are perfectly grounded, it closes a loop through the earth: nothing determines
its current and the OPF rejects the case (`E.INT.IDEAL_LOOP`). Both ends are at
zero volts, so the removal is exact and no other quantity changes. The pass
runs after passes 4 and 7 because together they create the pattern. The
surviving conductors keep their impedance and shunt entries (a shunt matrix
written smaller than the conductor count is read with its omitted entries as
zero). A line that uses a shared linecode gets a reduced copy; an element left
without conductors is removed.

The pass also drops an ideal conductor that closes a loop through the built-in
neutral or common-phase bond of a regulator, such as the neutral pole of a closed
four-wire switch from the regulator to a bus with a grounded neutral. The manifest
entry names the element, the conductor and the regulators. The pass acts only where
the conductor would carry no current for any positive impedances of the loop's
switches and lines, so that zero is also the limit of a small impedance. That holds
where the two terminals are already at one voltage through bonds and perfect
grounds, and through switches and lines that meet at buses with nothing else on
that terminal. It leaves the case unchanged, and still refused, where:

- a load, winding or line within the loop feeds current into it: the impedances
  decide how that current divides, and the choice of conductor would decide which
  earth it returns to;
- the conductor has mutual impedance or a shunt admittance;
- another switch decides whether the conductor is redundant, as explained next.

`removable_by_fix_case` in the Finding says which case applies.

**The repair holds in every switch state.** The pass judges the conductor twice, with
every other switch open and with every other switch closed:

- *Open*: the conductor must still repeat what bonds, zero-impedance lines, perfect
  grounds and source terminals state. Otherwise it is the only neutral path once a certain
  switch opens, and removing it would leave a neutral floating in that state.
- *Closed*: no load, winding or line may come into the loop. Otherwise closing a
  switch would make the division of a return current matter, and the repaired case
  would hide that.

These two states are enough. Opening switches can only remove ties, and closing them
can only add connections, so any other state lies between the two. The conductor's
own switch is not counted, because an open switch has no poles in either case.

If either test fails, the conductor stays, the case is still refused, and
`deciding_switches` in the Finding lists the switches. For example, two closed
four-wire switches in series between a regulator and a bus with a grounded neutral are
not repaired: opening the first would leave the neutral between them on nothing.
A single switch there is repaired. To go on with a case that is left, take the conductor
out of the terminal maps yourself and repeat that for each switch state you study, or
replace the switch by a line with its impedance. A line that pass 4 converted to a
switch counts as a switch here.

The same rule covers several periods. A conductor that `fix_case` removes is redundant
in every period, whether [`solve_multiperiod_opf`](@ref) gets one network per period or
one network with a time series for `open_switch`. The pass itself reads only the static state,
which a time series multiplies: a switch that changes between periods is statically open.
The pass does not see a loop that only a period closes, and the build refuses that period.

The removal does assume the earths in the case. To change them, edit the case as it was
before the repair and run `fix_case` on it, because the pass does not put a conductor back.

**Limits.** A finite `i_max` or `s_max` of a removed conductor goes with it. The
entry's note states the value, and its old and new values hold the vectors before
and after, including limits a line inherits from its linecode. The limit could not
bind, since the conductor carries no current in this model. The return current then
flows in the regulator's bond, which has no limit. If the neutral of the real switch
or line carries that current and its rating matters, model the regulator with isolated windings
(`single_phase`), as OpenDSS does.

Which earth currents the repair gives is a convention, explained under
[Ideal neutral paths](@ref ideal-neutral-paths).

**Pass 9 — capacitive shunts.** The pass targets shunts with G ≈ 0, as flagged
by `I.PROV.SHUNT_LIKELY_CAPACITOR`. The susceptance matrix `B` is
fingerprinted by sign pattern, sparsity and row sums into `SINGLE_PHASE`,
`WYE`, or `DELTA` (or a phase-to-ground bank → `WYE`/`SINGLE_PHASE` on a grounded
neutral), and the nameplate `q_rated = B·v_nom²` is recovered (`v_nom` = bus
P-N nominal, or √3·P-N = L-L for DELTA). The conversion is committed only when
the emitted capacitor's susceptance reproduces `B` exactly (round-trip guard),
so it is faithful by construction. Anything ambiguous or unsupported is left untouched: mixed
return paths, `n>3` cyclic banks, a star with no name-resolvable neutral, no
grounded return for a phase-to-ground bank, or no resolvable nominal.

**Pass 10 — placeholder transformer leakage.** The tiny impedance this pass
targets (flagged by `W.DOM.XFMR_LOW_IMPEDANCE`) is typically a placeholder for
zero written by an admittance-based tool. It is the transformer analogue of
pass 4. Genuine leakage (1–15 %) is never touched; n_winding units are skipped
because their rating base differs.

**Pass 11 — generator apparent-power rating.** A generator phase with no
`q_min`, `q_max` or `s_max` has no reactive-power limit at all; a missing
bound adds no constraint, it does not mean zero. Preflight reports the gap as
`W.PRE.GENERATOR_Q_BOUND_MISSING`. The pass sets

```math
s_{\max,k} = \sqrt{\max(|p_{\min,k}|, |p_{\max,k}|)^2 + \max(|q_{\min,k}|, |q_{\max,k}|)^2}
```

over the declared entries, so that the apparent-power circle caps
``|Q_k|``. The circle contains the declared corners of the P/Q box used to size
it, but it cuts into the open side of a missing Q bound. It can therefore
remove dispatches that were feasible and make a case that solved before
infeasible, which is why the pass is opt-in and tagged `:heuristic`. It never
overwrites a declared bound. An earlier phase that already has both Q bounds
gets a non-binding filler entry, and a generator with no safe value is
skipped.

**Pass 12 — taps that feed nothing.** The pass looks at every free tap without a
load, generator or IBR downstream. It sets `tap_min = tap_max`
(`tap_ratio_*` on regulators) to the declared tap, or to the nearest value in the
range when the declared tap is outside it, and logs the old and new bounds. The
stored tap is not changed. A unit that it leaves alone gets a manifest entry that
starts with `skipped:` and gives the reason. A unit that serves a customer gets no
entry, also when it does so together with another path beside it. Entries are in the
order of subtype and id.

- **Size rule.** The voltage behind the unit sets what shunts, capacitors, line
  charging and transformer cores draw. The pass estimates that power, and how much
  the range of the tap changes it:

  ```math
  \Delta S = V^2\,\sum |G + \mathrm{j}B| \left(\frac{1}{\tau_{\min}^2} - \frac{1}{\tau_{\max}^2}\right),
  ```

  with ``V`` the voltage of each element at tap 1. The voltage behind a type B
  regulator rises with its ratio, so there the bracket is
  ``\tau_{\max}^2 - \tau_{\min}^2``: 0.400 instead of 0.408 for a range of 0.9 to 1.1.
  The tap is held only when
  ``\Delta S`` is at most 1 % of the rating of the unit. For a range of 0.9 to 1.1
  that is a no-load power of 2.5 % of the rating, which a transformer core with 1 %
  magnetizing current stays below and a capacitor bank or a long medium-voltage
  cable behind the same unit does not. Every manifest entry has the estimate. The
  units that remain are those `I.DOM.XFMR_FREE_TAP_NO_CUSTOMERS` names. On the
  secondary of a four-wire delta the high leg counts at √3 times the leg voltage.
- **Missing rating.** Without a valid `s_rating` (missing, zero, negative or not a
  number) there is nothing to compare ``\Delta S`` with. The unit is then skipped if
  anything behind it draws power, and held if nothing does.
- **Cost of holding a tap.** The free tap would choose the voltage that costs
  least, so holding it can raise the optimum. The size rule limits power, not cost. A
  susceptance costs only its share of the losses upstream, but a conductance costs
  active power: a tap held at the end of its range with the highest voltage costs all
  of ``\Delta S``. The worst case is therefore about 1 % of the rating of the unit in
  watts, reached when what sits behind it is conductive. Measured with `solve_opf` for
  a range of 0.9 to 1.1:

  | Behind the unit | Held at | Added power |
  |---|---|---|
  | 50 kVA unit, 5 km of low-voltage cable | 1 | 0.001 W |
  | 50 kVA unit, 1 % magnetizing current | 1 | 0.02 W |
  | 50 kVA unit, 100 W core | 1 | 17 W |
  | 50 kVA unit, 1.225 kW conductance, just below the threshold | 1 | 212 W |
  | the same | 0.9 | 499 W |
  | 5 MVA type B regulator, 120 kW conductance (0.96 % of the rating) | 1 | 22.7 kW |
  | the same | 1.1 | 47.8 kW |

  Above the threshold, a 0.5 S conductance behind the 50 kVA unit would add 4.9 kW and
  a 0.5 S capacitance 79 W; the pass leaves those taps free.
- **Limits.** The voltage behind the unit is taken as its nominal level, times the
  set-point of the voltage sources over their nominal voltage, over the taps
  between the source and the bus. A fixed tap counts at its value, a unit that the
  pass treats at its held tap, and any other free tap at nominal, because the solve
  chooses it. The unit keeps its range where a magnitude limit downstream, up to
  the next free tap, does not hold at that voltage or cannot be compared. It also
  keeps its range where the no-load power may exceed the rating of the unit or of a
  transformer behind it, or the `i_max` or `s_max` of a line, a switch or a
  transformer winding there. The Finding gives the limit as `limit_at_held_tap`.
- **One conductor carries it all.** The estimate does not know how the phases share
  the power. The comparison with ratings and current limits therefore takes one
  conductor, and one coil of each unit, to carry everything behind it. That is exact
  when a single phase draws it. Otherwise the pass can skip a unit that would hold: a
  balanced three-phase load, star or delta, is overstated by a factor of 3, a
  two-phase one by up to 2, and a single capacitor between two lines by √3. A coil
  between two phases adds a
  factor of up to √3. With a range of 0.9 to 1.1 the size rule already limits the
  no-load power to 2.5 % of the rating, so for ratings this matters only in a narrow
  range.
- **Margin for series impedances.** The no-load current changes the voltage in the
  impedances that it passes, and a capacitive current raises it. The comparison with
  limits therefore has a margin that follows from the case, not a fixed percentage.
  With

  ```math
  \varepsilon = \sum \frac{Z_\text{loop}\,S}{V^2}
  ```

  over the lines and transformers from the source to a bus, where ``S`` is the no-load
  power behind each of them (upstream of the unit: that of the unit alone), voltages
  change by a factor of at most ``m = 1/(1-\varepsilon)``. The impedance
  ``Z_\text{loop}`` is for the way out and the way back. For a line it is the largest
  ``|Z_{ii}| + |Z_{jj}| + 2|Z_{ij}|`` over its conductors, or more where other couplings
  are larger, so it holds for mutual impedances of either sign: a line code with
  ``X_0 < X_1`` has negative ones. For a transformer it is twice the sum of the magnitudes
  of its leakage and of its impedances from neutral to earth. The bound assumes that the
  phase conductors together, and the neutral, each carry no more than the current of
  ``S``, and it leaves out the impedance of earth electrodes at buses. Currents are
  compared at ``m`` times their estimate, powers at
  ``m^2`` times, and voltages at ``2-m`` and ``m`` times. A leakage that drops 1 % at the
  no-load current gives a margin of 4 % on a rating, and one of 5 % gives 23 %; the
  excess found in a solve was between 0.6 % and 1.2 %, and between 5 % and 9 %. With an
  impedance that cannot be read, any limit counts as missed. The size rule and the
  reported power are without this margin.
- **What the estimate cannot see.** It is a no-load estimate, not a power flow, and
  the loads upstream are not in it. No limit upstream of
  the unit is checked. The voltage change that other equipment causes in an impedance
  upstream is not in the margin either. With a capacitor of 2·S beside a bank with S
  behind it, both behind a line that drops 1 % at the current of S, a rating of 1.056·S
  is accepted, but the held case is infeasible. A 4 % voltage drop on a loaded feeder
  upstream, or a current,
  power or rating limit there that is nearly reached, can make a held case
  infeasible that solves with the tap free.
- **Order.** The pass sees only the limits that are in the case. `augment_case`
  adds voltage limits, and it normally runs after `fix_case`; a tap held before
  that can violate them, which makes the case infeasible. Where the limits come
  from `augment_case`, leave the pass out of the first `fix_case` and run
  `fix_case` with it again after `augment_case`. Nothing reports a held tap that
  later limits rule out.
- **Banks.** The units of a bank of single-phase units or regulators are held together, and only
  at equal taps: different taps can drive a current around a closed bank. The size
  rule uses the sum of their ratings, the check of limits the rating of each unit.
  Each unit has a Finding and a manifest entry of its own.
- **A missing tap** is held at 1, as the OPF reads it, or at the nearest value in
  the range; the manifest entry says that none was declared.
- **Loads of zero power.** `analyze` counts them as loads. Pass 3 removes them
  first by default, so the pass can treat a unit that the Finding does not name on
  the original case.
- **Records that cannot be read.** When a shunt behind a unit cannot be read, the unit is
  skipped, without a Finding from this rule. When a component anywhere has a bus that
  is missing or not declared, or the case has a record of the wrong type, no unit is judged: a
  customer that has lost its connection could belong behind any of them. The integrity
  and schema checks report the record, and `results[:domain_rules]["free_taps_not_named"]`
  has the reason for each unit.
- **Undeclared neutral.** A shunt whose terminal may be the neutral counts at the
  phase voltage when the case does not say which terminal the neutral is.

!!! note "Why exact zero, not a small ε (passes 4 and 10)"
    Both passes replace a near-zero impedance with an *exact* zero handled
    semantically (a switch, or the ideal-transformer constraint) rather than a
    small numerical placeholder. This is deliberate: a small `ε` impedance is the
    single most ill-conditioned point on the whole axis, whereas an exact zero is
    well-conditioned in the IVR formulation. See
    [Zero impedance: represent it honestly](@ref zero-impedance) in the developer
    guide for the conditioning argument and the figure.

```@docs
fix_case
FixRecipe
bound_generator_reactive_power
```

## `augment_case` — audited study assumptions

The passes run in order:

| Pass | Writes | Control | Default |
|---|---|---|---|
| 0 | `v_declared` (voltage-level snapping) | TOML `[augment.voltage_snap]` | off |
| 1 | voltage bounds; opt-in angle-difference bounds | `apply_v_bounds`, `apply_vpn_bounds`, `apply_vpp_bounds`, `apply_vneg_bounds`, `apply_va_diff_bounds` | on (angle bounds off) |
| 2 | linecode `i_max`; opt-in `s_max` → `i_max` conversion | `apply_thermal`, `apply_power_to_current` | off |
| 3 | slack cost, generator `q_min`/`q_max` | `apply_slack_generator`, `apply_q_bounds` | on |
| 4 | IBR dispatch box | `apply_ibr` | on |
| 5 | smart-IBR Volt-var/Volt-watt fields | TOML `[augment.smart_ibr]` | off |
| 6 | DC bus bounds, DC source limits | `apply_dc` | on |

The `apply_*` flags are fields of [`AugmentationRecipe`](@ref); passes 0 and 5
are enabled through the TOML `config`
(`augment_case(net; config = load_config("my.toml"))`). No pass overwrites an
existing value; augmentation only fills gaps. The one rewrite is a shape
change: after pass 3, a single-phase generator or IBR whose `i_max` has length 1
gets that value duplicated to the per-conductor `[phase, neutral]` form (rule
`per_conductor_imax_single_phase`), which leaves the limit unchanged.

### Pass 0 — Voltage-level snapping (optional)

Imported cases frequently carry LV transformers rated 240 or 250 V, so the
derived `v_nom` is non-standard and the bounds would be referenced to it. When
enabled, `augment_case` first snaps each bus's `v_nom` to the nearest
standard level of the chosen preset and writes the result as
`v_declared`, so the pass 1 bounds reference the standard voltage (e.g. 230 V).

Configured in the TOML `config` (off by default, so behavior is unchanged unless
you opt in):

```toml
[augment.voltage_snap]
enabled   = true        # opt-in
preset    = "IEC_50Hz"  # "IEC_50Hz" | "ANSI_60Hz" | "none"
tolerance = 0.10        # snap only if |v_nom / std − 1| ≤ tolerance
levels    = []          # extra phase-to-neutral volts, merged with the preset
```

| Preset | Levels |
|---|---|
| `IEC_50Hz` | 230 and 400 V phase-to-neutral; 3, 3.3, 6, 6.6, 10, 11, 20, 22, 30, 33, 35, 66, 132, 220, 275 and 400 kV line-to-line |
| `ANSI_60Hz` | 120 and 277 V phase-to-neutral; 12.47, 13.2, 24.9 and 34.5 kV line-to-line |

The lists are common practice; they have not been checked against the tables of
IEC 60038 or ANSI C84.1, and they are not complete. In particular, `ANSI_60Hz`
lacks 12, 13.8 and 22.9 kV, which snap to 12.47, 13.2 and 24.9 kV, and 127 and
254 V, which snap to 120 and 277 V: add the missing level through `levels`.

A value outside every tolerance band is left unchanged, so genuinely
non-standard buses (e.g. a real 277 V LV with `IEC_50Hz`) are preserved. A value inside the
band of a single level snaps to it, also when the network really is at an
unlisted voltage: 19.05 kV line-to-line (an 11 kV phase-to-neutral source)
becomes 20 kV. Check the `v_declared` entries of the manifest.

A value that two levels could explain is not snapped. The derived nominal can
come from a source setpoint a few percent off the nominal voltage, so a level is
taken only when every other level is

- more than 7 % away, and
- at least twice as far as the nearest one, or outside the tolerance.

A value at a level (within 0.02 %) is always that level. Levels less than 1 %
apart, such as 230 V and a custom 230.94 V, count as one, and the nearest value
is used. For example:

| Line-to-line voltage | Result with `IEC_50Hz` |
|---|---|
| 10.2 kV | 10 kV |
| 10.5 kV | not snapped: 10 or 11 kV |
| 33 kV | 33 kV |
| 34.65 kV (33 kV at 1.05 pu) | not snapped: 33 or 35 kV |

!!! warning "33 and 35 kV"
    The two levels are 5.7 % apart. Almost every value between 32.6 and 35.3 kV
    is therefore left alone and reported. A larger setpoint offset still
    misleads the snap without a Finding: a 33 kV source at 1.08 pu becomes
    35 kV, and a 10 kV source at 1.08 pu becomes 11 kV. Declare the voltage in
    such cases.

`I.PROV.VOLTAGE_SNAP_AMBIGUOUS` in the manifest's `edit_findings` lists the
buses left alone for this reason; set `v_declared` on them. Levels are
phase-to-neutral (per-conductor) volts, the same basis as `v_nom`; custom
`levels` follow the same convention (line-to-line ÷ √3). A bus that already
carries an explicit `v_declared` is never re-snapped. Each snap is recorded in
the manifest as a `v_declared` entry with rule `IEC60038_snap`; the
rule has this name for every preset.

### Pass 1 — Voltage bounds

Sets `v_min`/`v_max`, `vpn_min`/`vpn_max`, `vpp_min`/`vpp_max`, and
`vuf_max` on supported buses that lack them. `vpn_*` are written as per-phase
arrays and `vpp_*` as per-pair arrays (see [Conventions](conventions.md)); the
OPF consumes them in those shapes.

Bounds are expressed as fractions of a **declared supply voltage**: the
nominal voltage defined by the relevant power-quality standard, which may
differ from the transformer rated voltage in the network model (e.g. a 240 V
transformer in a grid declared at 230 V per EN 50160). The declared voltage
is resolved per bus in priority order:

1. `bus["v_declared"]`: an explicit field, authored in the BMOPF JSON or written
   by `from_dss` on the bus of a voltage source
2. the optional voltage-snap pass (pass 0), which writes `v_declared` by snapping
   `v_nom` to a standard level; never overrides an explicit value
3. `AugmentationRecipe` fields `v_declared_lv` / `v_declared_mv` /
   `v_declared_hv`: a regional fallback (e.g. `v_declared_lv = 230.0` for
   Europe/Australia); `v_declared_lv_tol` limits the low-voltage one to buses
   whose nominal is within that fraction of it
4. `v_nom` from `voltage_level_analysis`: the last resort when none of
   the above is set. It starts from the
   [nominal voltage of the source](@ref source-nominal-voltage), so the bounds do
   not move with the set-point

#### [Solver regularization bounds (`v_min` / `v_max`)](@id Solver-regularisation-bounds-(v_min-/-v_max))

`v_min` and `v_max` are hyperparameters, not power-quality guarantees.
They are loose guard bounds, deliberately wider than the power-quality window,
that keep the solver away from non-physical voltage solutions without binding
at realistic operating points. The same values are applied to all buses
regardless of voltage level.

| Field | Default (pu of `v_declared`) | Purpose |
|---|---|---|
| `v_min` | 0.85 | Lower regularization bound; disable with `v_min_pu = nothing` |
| `v_max` | 1.15 | Upper regularization bound; disable with `v_max_pu = nothing` |

#### Power-quality bounds

Applied to all non-source buses. The low-voltage windows follow EN 50160:2010;
the medium- and high-voltage ones are planning practice, not limits of that
standard, which allows ±10 % at medium voltage. The manifest records the
difference in the rule and confidence of each bound. A recipe from
[`voltage_limit_recipe`](@ref) replaces the windows that its preset states and
names the preset as their rule, tagged `:standard`.

| Bound | Level | Default (pu of `v_declared`) | Source | Manifest rule, confidence |
|---|---|---|---|---|
| `vpn_min`/`vpn_max` | LV (< 1 kV) | 0.90 / 1.10 | EN 50160:2010, 95 %-of-week ±10 % | `EN50160:2010§4.2.2`, `:standard` |
| `vpn_min`/`vpn_max` | MV (1–35 kV) | 0.94 / 1.06 | DSO planning practice ±6 %, budgets for LV voltage drop | `planning_practice`, `:heuristic` |
| `vpp_min`/`vpp_max` | LV | 0.90 / 1.10 | EN 50160:2010, same ±10 % band | `EN50160:2010§4.2.2`, `:standard` |
| `vpp_min`/`vpp_max` | MV | 0.94 / 1.06 | Same ±6 % band as `vpn` | `planning_practice`, `:heuristic` |
| `vpp_min`/`vpp_max` | HV (≥ 35 kV) | 0.95 / 1.05 | Transmission planning practice ±5 % | `planning_practice`, `:heuristic` |
| `vuf_max` | Three-phase | 0.02 (dimensionless) | Instantaneous study limit on negative/positive sequence magnitude, not time-aggregated standards compliance | `instantaneous_voltage_unbalance_ratio`, `:heuristic` |

A high-voltage bus with a neutral takes the medium-voltage `vpn` window and rule.

Which bounds a bus receives depends on its terminals. A phase terminal is one
that is neither the neutral nor earth by the case's terminal conventions.

| Bus | `v_min`/`v_max` | `vpn_*` | `vpp_*` | `vuf_max` | `va_nom`, `va_diff_*` (opt-in) |
|---|---|---|---|---|---|
| Source bus | yes | — | — | — | — |
| Three phases plus neutral | yes | yes | yes | yes | yes |
| Two phases plus neutral | yes | yes | yes | — | split-phase only |
| Single phase plus neutral | yes | yes | — | — | — |
| High-leg delta service | yes | yes | yes | yes | — |
| Corner-grounded delta | — | — | yes | yes | — |
| Three-wire, nothing refers it to earth | — | — | yes | yes | yes |
| Three-wire, supply refers it to earth | yes | — | yes | yes | yes |
| Not connected to a voltage source | — | — | — | — | split-phase only |

Every "yes" is subject to the nominal voltage being determined, as described next.
The voltage source pins the terminal voltages of a source bus, so
power-quality bounds there would constrain nothing. Customers experience the
phase-to-neutral voltage, so `vpn` needs a neutral; phase-to-ground limits on
a three-wire bus remain a separate study policy. A bus that no voltage source
reaches is skipped without a manifest entry.

#### Nominal voltage of each conductor

Each entry of a bound array is a fraction of the nominal voltage of its own
conductor or pair, which follows from how the windings that supply the bus are
connected. With $L$ the declared supply voltage, per conductor:

| Conductor or pair | Nominal voltage |
|---|---|
| Phase to neutral or earth, on a service that a source or winding refers to a return | $L$ |
| High leg of a verified high-leg delta bank, to neutral or earth | $\sqrt{3}\,L$ |
| Two phases with angles declared in `va_nom` | from those angles |
| Two phases with a supply winding across them (delta, open delta, two-wire) | the winding's `v_nom` |
| Two legs of a split-phase service; a leg and the high leg | $2L$ |
| Two phases that the supply shows to be 120° apart | $\sqrt{3}\,L$ |

A 120/240 V high-leg service therefore gets 108–132 V on its two legs, 187–229 V
on the high leg, and 216–264 V between every two phases. A winding rating
within 5 % of $\sqrt{3}\,L$ or $2L$ is taken as that multiple, so that it follows
a declared voltage.

A bound has no nominal limit where the case does not determine the nominal voltage. The
manifest has an entry for the bus, and the Finding
[`W.PROV.VOLTAGE_BOUND_UNDETERMINED`](findings.md) in its `edit_findings` gives
the reason:

| Reason | Meaning |
|---|---|
| `earthed_phase` | One phase of the service is held at earth (corner-grounded delta), so the others are not at $L$ to earth |
| `floating_service` | No source or winding refers the service to earth, so the voltage to earth is free |
| `split_phase` | A further conductor on a split-phase service that is not a verified high leg |
| `no_supply` | No source or winding feeds the terminal |
| `inferred_roles` | The winding that feeds the terminal also ends at one whose role the case neither declares nor shows; `terminal_conventions` settles it |
| `conflicting_roles` | The connections of the conductor, or its labels and earthing, show both a phase and a neutral; `terminal_conventions` settles labels that disagree |
| `neutral_is_phase` | The terminal that the case names as the neutral is a phase, such as an earthed delta corner called `n`, so there is no voltage to a neutral. For another terminal: a winding would feed it only if that terminal were a neutral |
| `isolated_neutral` | The neutral of the bus reaches no source, winding or earth; it is the star point of loads or capacitors |
| `undecided_level` | The bus is behind a winding whose far voltage the case does not settle, such as a control transformer across the legs of a split-phase service; `v_declared` settles it |
| `pair_undetermined` | Nothing shows the angle between the two phases, for example behind an open-wye bank with one unit reversed or a Scott connection; `va_nom` settles it |
| `pair_in_phase` | The case declares no voltage between the two phases |
| `ratings_disagree` | Supply windings across the same two phases have ratings more than 5 % apart |
| `unequal_pairs` | The voltages between the three phases are determined but differ, so there is no `vuf_max` |
| `negative_sequence` | The voltages of the supply are of negative sequence in the [phase order](@ref phase-sequence-order) that `vuf_max` uses, so a balanced service could not meet it. The source rotates a-c-b; correct its angles or its phase labels |
| `sequence_unknown` | The three voltages are equal, but nothing shows their sequence, so there is no `vuf_max` and no angle window; `va_nom` settles it |
| `va_nom_reversed` | The bus states a `va_nom` whose sequence is the opposite of the one the supply shows, so there is no angle window; correct `va_nom`, or state the window too |
| `return_conductor` | The terminal is a second neutral or earth, so there is no `vuf_max` |

For the nominal voltages, each conductor is a phase or a return (a neutral) by the
first of these that applies. A conductor is the terminals that lines and closed
switches join.

1. **What it connects to.** The first three ends of a four-terminal winding, the ends of
   a delta winding, load, generator or capacitor, the outer ends of a center-tapped winding, and a
   source terminal with a voltage are phases. The fourth end of a winding, the center
   tap, a transformer end that is earthed through a neutral impedance, the last
   end of a source that states one voltage fewer than it has terminals, and the perfectly
   grounded wire of a two-wire service that single-phase windings feed are returns.
2. **Its label.** `terminal_conventions`, or without it a neutral name such as `n`, or
   a, b, c or 1, 2, 3.
3. **The single-phase windings that end at it.** Opposite a return it is a phase. The
   common end of windings to three phases is a return. Where two windings meet, their
   other sides show whether it is the neutral of a star or the corner of a delta, which
   is a phase: wound the same way round, it is what the conductor that they share on
   their other side is; head to tail, it is the opposite.
4. **Its earthing.** A conductor that is perfectly grounded, held at zero volts by a
   source, or earthed through a shunt that is not capacitive is a return. Both a neutral
   and a delta corner can be earthed, so this applies only once step 3 cannot make the
   conductor a corner. Two earthed conductors that share windings wound the same way
   round are neutrals together.

Steps 3 and 4 repeat until nothing changes.

An earthed corner of a delta is therefore a phase at 0 V, whatever its label, and the
neutral `4` of a case numbered 1 to 4 is a return where the case shows it. Where the
evidence disagrees, or there is none, the conductor gets no bound, and the Finding
gives `conflicting_roles` or `inferred_roles`. Where the circuit overrides a label,
declared or not, the manifest has an entry with the rule `terminal_role_from_circuit`
that says what shows the role. The fourth end of a generator, IBR,
capacitor or shunt is not used as evidence of a return.

If a conductor that is fed has an undetermined voltage, the whole array is left
out. A terminal that nothing feeds, and a second neutral on the same bus, keep their
place in the arrays, because the arrays are positional. Their entries mean
["no limit"](spec/data-format.md#BMOPFTools-notes): `null` in a file, `-Inf` or `Inf`
in memory. The OPF adds no row for them and the solution check compares nothing with
them. The Finding lists the unfed terminals with the reason `no_supply`. A pair of two
unfed terminals gets the first that applies of `conflicting_roles`, `inferred_roles`,
`neutral_is_phase` and `no_supply`.

`vuf_max` is written only where the three voltages between the phases are determined and
equal, and the bus lists the phases in positive sequence. The sequence is traced from the
angles of the voltage source through the windings that supply the bus, and taken from
`va_nom` only where that shows nothing. The absence of `vuf_max` is reported under `vuf`. The pass does not reorder
terminals.

On a two-wire service the labels still decide which bounds there are. With a neutral name,
as in `a`, `n`, the live conductor gets `v` and `vpn`; at 240 V the tighter one is `vpn`,
216–264 V. With `1`, `2` or `a`, `b` the earthed wire is recognized as the return for the
nominal voltage, but `vpn` needs a terminal that the case names as the neutral, so only `v`,
204–276 V, is written. Declare the neutral in `terminal_conventions` to get both.

These bounds are limits on voltage quality, so a case that solves can still become
infeasible with them if its voltages are outside the limits, for example at the
end of an overloaded feeder.

#### Intra-bus angle-difference bounds (opt-in)

Disabled by default (`apply_va_diff_bounds = false`). When enabled, the pass
injects the centering reference `va_nom` and a symmetric window
`va_diff_min`/`va_diff_max = ∓va_diff_window_rad` (default ±30°) on multiphase,
non-source buses whose nominal phasor arrangement is unambiguous:

| Bus | `va_nom` (rad) | Meaning |
|---|---|---|
| three-phase (3 phase terminals, balanced about the return), listed in positive sequence | `[0, −2π/3, 2π/3]` | each phase lags the one before it |
| the same, listed in negative sequence | `[0, 2π/3, −2π/3]` | each phase leads the one before it |
| split-phase (`center_tap`-fed, 2 legs) | `[0, π]` | anti-phase legs |

The OPF bounds the *centered* difference `θⱼ − θₖ − (va_nom[j] − va_nom[k])`, so
the window pins the correct rotation while staying inside the tangent-valid
(−90°, 90°) regime (see [Bus limits](opf.md)). The sequence in which a bus lists its
phases is traced from the angles of the voltage source through the windings that
supply the bus. Where the case does not show it, or a `va_nom` on the bus
contradicts it, the pass writes neither `va_nom` nor the window, and the manifest and
`W.PROV.VOLTAGE_BOUND_UNDETERMINED` give the reason under `va_diff`. Single-phase and ambiguous buses
are skipped; the offset is never guessed.

### Pass 2 — Thermal limits

Off by default (`apply_thermal = false`). When enabled, the pass infers a
heuristic `i_max` for linecodes that lack it. It recovers the resistance of each
conductor from the series-resistance matrix, matches it to a conductor size, and
reads an ampacity from the table below. A resistance does not identify
a conductor's material, construction or installation method, so the result is an
estimate, not a rating from a standard.

**Recovering the conductor resistance.** The self resistance R₁₁ is not the
conductor's resistance. An earth return adds the same resistance to every entry
of the matrix (Carson's leading term, ``\omega\mu_0/8``: 0.0493 mΩ/m at 50 Hz
and 0.0592 mΩ/m at 60 Hz), about 40 % of the resistance of a 240 mm² aluminum
conductor. The pass therefore subtracts the common part, which the mutual
resistances show. What it can recover depends on where the matrix came from:

| `resistance_basis` | Recognized by | Matched resistance | Highest confidence |
|---|---|---|---|
| `recorded_earth_return` | `derivation` names an earth model and frequency of [`compile_linecode`](@ref), and no reduction | R₁₁ less the mean mutual resistance to conductor 1; for one conductor, less ``\omega\mu_0/8`` | `:high` |
| `earth_return` | every mutual resistance is within 10 % of ``\omega\mu_0/8`` at the frequency of the linecode or the case, or at 50 or 60 Hz if neither is stated | R₁₁ less the mean mutual resistance to conductor 1 | `:high` |
| `no_mutual_resistance` | all mutual resistances are zero | R₁₁ as given | `:high` |
| `recorded_neutral_reduction` | [`kron_reduce_neutrals`](@ref) recorded the reduction | mean self less mean mutual resistance (upper bound) | `:high` |
| `uniform_mutual` | one mutual resistance (within 1 % of the self resistance) that is not the earth term, as in a sequence-derived matrix | mean self less mean mutual resistance (upper bound), which is the positive-sequence resistance; R₁₁ less the mutual resistance if the self resistances differ by more than 10 % | `:low` |
| `nonuniform_mutual`, `recorded_screen_reduction` | anything else with positive mutual resistances, typically an unrecorded reduction of a neutral or of cable screens | mean self less mean mutual resistance (upper bound) | `:low` |

The confidence used against `thermal_min_confidence` is the lower of this column
and the impedance classification described below. The upper bound holds because
eliminating passive conductors from an earth-return matrix, whose mutual
impedances differ only in reactance, can only add to the mean self less mean
mutual resistance. A resistance that is too high gives a size that is too small
and a rating that is too low. The addition is small for a neutral at overhead
spacing and can be large for cable screens, whose losses it includes; the matrix
alone does not tell the two apart. A matrix whose mutual resistances were
dropped but whose self resistances still include the earth return looks like
`no_mutual_resistance`; its resistance is then too high as well.

The pass declines, and writes no rating, for a one-conductor linecode with no
recorded derivation (its resistance may or may not include the earth), for
mutual resistances of which some are zero or negative, for a reduced matrix
whose self resistances differ by more than 10 %, and where the mutual resistance
is not below the self resistance. These linecodes, and those whose confidence the
table lowers below the threshold, are listed by
`I.PROV.CONDUCTOR_RESISTANCE_UNRESOLVED` in the manifest's `edit_findings`.

| Copper (mm²) | Copper R (mΩ/m at 20 °C) | Aluminum R, same section (mΩ/m at 20 °C) | `:underground` (A) | `:overhead` (A) |
|---|---|---|---|---|
| 4   | 4.61   | —     | 34  | —   |
| 6   | 3.08   | —     | 41  | —   |
| 10  | 1.83   | 3.08  | 57  | 70  |
| 16  | 1.15   | 1.91  | 76  | 95  |
| 25  | 0.727  | 1.20  | 104 | 130 |
| 35  | 0.524  | 0.868 | 134 | 160 |
| 50  | 0.387  | 0.641 | 170 | 200 |
| 70  | 0.268  | 0.443 | 220 | 260 |
| 95  | 0.193  | 0.320 | 277 | 320 |
| 120 | 0.153  | 0.253 | 326 | 375 |
| 150 | 0.124  | 0.206 | 386 | 430 |
| 185 | 0.0991 | 0.164 | 451 | 490 |
| 240 | 0.0754 | 0.125 | 541 | 600 |

**The resistance columns.** These are the maximum DC resistances at 20 °C of
class 2 (stranded) conductors, plain copper and aluminum, of IEC 60228:2004. They
were read from two manufacturers' catalogs that reproduce the standard, not from
the standard: ref. 99(a) gives both materials and ref. 99(b) gives the same
copper values. IEC 60228 covers the conductors of insulated cables. It does not cover
bare overhead conductors, for which the column is only a size scale; use
[standard conductors](howto_conductor_types.md) for those.

**The ampacity columns.** These are working values without a traceable source,
and the conditions they hold under (conductor and ambient temperature, soil,
depth, grouping, wind and sun) are not known. They are not values of
IEC 60364-5-52. As a rough comparison, the `:underground` values at 185 and
240 mm² are 1 % and 5 % above the highest rating with three loaded conductors in a
[manufacturer's table](https://bayka.de/?p=8164) for copper XLPE cables in earth
at 20 °C (which it attributes to HD 603 S1 part 5G; soil resistivity and depth
are not stated), and those at 150 mm² and below are under it. Do not rely on them where the limit binds.

**Matching.** The match uses a 15 % relative tolerance (`thermal.tolerance`) on
the copper column, and the row gives the ampacity. An aluminum conductor has the
resistance of a copper one one or two sizes smaller, so a 240 mm² aluminum
conductor matches the 150 mm² copper row; the manifest note and the provenance
record name both sections (`copper_section_mm2`, `aluminum_section_mm2`). If no
row falls within tolerance the linecode is skipped and the manifest records
`"outside lookup range"`. That happens to aluminum conductors of 35 and 95 mm²
at their maximum resistance, which lies between two copper rows.

**Temperature and skin effect.** The table is at 20 °C. When the linecode's
`derivation.temperature` records the temperature of every resistance, the pass
corrects the resistance to 20 °C with the copper coefficient 0.00393 per °C
(aluminum's 0.00403 would differ by 0.5 % at 90 °C). Otherwise it applies no
correction, and a resistance stated at 90 °C is 28 % high, which can select the
next smaller size. The AC/DC resistance ratio is never corrected. By
[`stranded_conductor_parameters`](@ref) it is 1.014 at 50 Hz and 1.020 at 60 Hz
for a 240 mm² copper conductor at 20 °C, and closer to 1 for smaller ones. Both
omissions lower the rating.

**Eligibility and tagging.** Existing ratings are never overwritten. The
`thermal_min_confidence` keyword (default `:medium`) gates linecodes by their
impedance classification (`distinct`: `:high`, `near_balanced`: `:medium`,
others: `:low`); it does not measure ampacity confidence. Even a distinct
matrix does not establish material, conductor size, or installation. Every
written rating is tagged `:heuristic` (rule `heuristic_ampacity_estimate`); the
`:high`/`:medium`/`:low` tags appear only on manifest entries that record a
skipped linecode, where they report its impedance classification.
`meta.provenance.thermal_estimates[linecode_id]` records the impedance
classification, the resistance basis and the resistance matched, the table
sources, assumed construction category, whether equal conductor ratings were
assumed, the section matched for each conductor, lack of material/installation verification, and whether the value
was enforced; it survives `write_bmopf`/`parse_bmopf`.

#### Current-scale hints

A rating read off a resistance is good enough to set the current scale of a zone, and
too uncertain to bind as a thermal limit. With
`AugmentationRecipe(apply_thermal = true, thermal_mode = :scale_only)` the pass
writes no `i_max`: it records the estimate as a current-scale hint, and the
OPF's feasible set is unchanged. [`fix_case`](@ref) offers the same choice for
adjacent current bounds (`adjacent_current_bound_mode = :scale_only`). The
default for both is `:enforce`, which writes `i_max` as before; any other value
raises an `ArgumentError`, even when the pass is off.

Linecodes, lines and switches have closed schemas, so hints live in the
free-form provenance block, keyed by component kind and id:
`meta.provenance.current_scale_hints[kind][id]` holds `"i_scale_A"` (amperes
per conductor), the `"rule"` that produced it, a `"note"`, and
`"enforced" => false`. Each hint has a manifest entry with field
`"current_scale_hint"`. Hints survive `write_bmopf`/`parse_bmopf`.
[`zonal_ampacity_bases`](@ref BMOPFTools.zonal_ampacity_bases) uses them for a zone whose branches carry no
`i_max` or `s_max`, and reports that zone's `"base_source"` as
`"inferred_scale"` (see
[ampacity-based zone bases](numerical_workflows.md#Ampacity-based-zone-bases)).
The missing thermal limit is still reported by `W.PROV.I_MAX_ABSENT`.

**Neutral conductor rating.** A conductor of higher resistance than the first,
usually a reduced neutral, is rated from its own resistance where the matrix
shows it. That is the case for the bases `recorded_earth_return`, `earth_return`
and `no_mutual_resistance`, and for `uniform_mutual` with self resistances more
than 10 % apart: the pass subtracts from each self resistance the mean mutual
resistance of that conductor and matches the result in the same table. A line
with 240 mm² copper phases and a 50 mm² copper neutral gets 541 A per phase and
170 A on the neutral (`:underground`). Three rules apply:

- No conductor is rated above the first one. If the neutral is listed first, all
  conductors get its rating, which is too low for the phases. The record
  `meta.provenance.thermal_estimates` then lists the phases in
  `conductors_limited_to_first_rating`, and `copper_sections_mm2` still gives the
  section matched to each conductor.
- A resistance that matches no row takes the next smaller section, or the
  smallest one if it lies above the table. The rating of a conductor thinner than
  the smallest section is then too high, though never above the first one's.
- A recovered resistance that differs from the first by at most 10 % of the mean
  mutual resistance to conductor 1 is read as the same conductor. With an earth
  return that mean is the earth term, which varies with height. The same limit
  applies to `uniform_mutual`, where the mean is not the earth term, but the self
  resistances then differ by more than 10 %, which normally exceeds it. For
  `no_mutual_resistance` any difference counts as a different conductor.

In a reduced matrix, and in one with equal self resistances such as a
sequence-derived matrix, the conductors cannot be told apart. All of them get
the first one's rating. The manifest note then says so, and the record has
`equal_conductor_ratings_assumed = true` and `conductor_rating_confidence = "low"`.
A four-conductor matrix of this kind can still belong to a line with a smaller
neutral: set the neutral entry of `i_max` in the linecode, which the pass does not
overwrite.

**Power → current conversion (opt-in).** With
`AugmentationRecipe(apply_power_to_current = true)`, any line or switch that
carries an apparent-power limit `s_max` but no `i_max` gets an equivalent
per-conductor current limit `i_max = s_max / v_ref`, where `v_ref` is the
resolved phase-to-ground reference voltage at the from-bus. Current is the
preferred thermal representation for conductors because it has no voltage-reference ambiguity and no neutral degeneracy (see
[current vs. apparent-power limits](opf.md#Current-vs-apparent-power-limits)).
The conversion is exact only at `v_ref`. Transformers are never converted; their
kVA nameplate stays canonical. Each write is recorded in the manifest.

### Pass 3 — Generation

**Slack cost.** The voltage source is itself the network's current slack, so no
slack *generator* is created. If a source has no `cost`, a per-phase cost is
written onto the `voltage_source` (default 1.0 \$/kWh, rule
`TFspec_Eq135_slack_generation`, tagged `:standard`) so imported power is
priced in the objective. No flow bounds are added, so the source can absorb the
network's net active/reactive imbalance. This removes one common cause of
infeasibility, but does not override voltage, thermal, device, or other hard
constraints. Controlled by the recipe's `apply_slack_generator` /
`slack_cost` fields (names kept for backwards compatibility).

**Reactive bounds.** For each generator that has `p_max` defined but lacks
`q_min`/`q_max`, symmetric reactive bounds are derived from the recipe
power-factor setting:

```
Q_max = P_max × tan(arccos(pf))
```

Default `pf = 0.90` (EN 50549-1:2019, LV grid-connected DERs):
``Q_\mathrm{max} \approx 0.484 \, P_\mathrm{max}``. The bound scales with `P_max`, not with an apparent-power
nameplate, and is symmetric. Only `pf = 0.90` is recorded as a standard (rule
`EN50549-1:2019_cos_phi_0.90`, `:standard`). Any other value is a study choice,
recorded as `cos_phi_<pf>_P_based` with confidence `:heuristic`:
`q_capability_pf = 0.95`, for example, gives ``Q_\mathrm{max} \approx 0.329 \, P_\mathrm{max}``, which is not
the IEEE 1547-2018 requirement. IEEE 1547-2018 specifies reactive capability as a fraction of nameplate
apparent power: 44 % injecting and 44 % absorbing for Category B (Q/S = 0.44,
about cos φ = 0.90 at rated kVA), 44 % injecting and 25 % absorbing for
Category A. To model either category, write `q_min`/`q_max` from the kVA
rating directly.

### [Pass 4 — IBR dispatch bounds](@id pass-4-IBR-dispatch-bounds)

`ibr` (inverter-based resource) elements carry a richer model than generators
(an apparent-power nameplate `s_max`, a `topology`, a `prime_mover`, and an
optional smart-IBR `control_profile`). This pass fills their active and
reactive dispatch box from the nameplate, leaving the nameplate itself
untouched. Controlled by the recipe's `apply_ibr` flag.

**Active power.** If `p_max` is absent it is derived per phase — from `p_avail`
(split in proportion to the per-phase `s_max` when those ratings are present,
equally across phases otherwise) or, without `p_avail`, from the per-phase
`s_max` ratings. When `p_min` is absent, it depends on the `prime_mover`:

| `prime_mover` | `p_min` written | Rule, confidence |
|---|---|---|
| `PV` | 0 (PV cannot absorb active power) | `PV_prime_mover_unidirectional`, `:standard` |
| `BATTERY` | `-p_max` (charge limit assumed equal to the discharge limit) | `BATTERY_symmetric_charge`, `:heuristic` |
| `GENERIC` | none; active power is bounded only by the apparent-power circle | — |
| `STATCOM`, `DSTATCOM` | see [STATCOMs](@ref "STATCOMs and active power circulation") | — |

Set `p_min` explicitly for an asymmetric converter or a state-of-charge
window.

**Reactive power.** If the IBR references a `control_profile` carrying a
`power_factor` sub-object, `q_min`/`q_max` are *left absent* — the OPF enforces
the exact PF coupling `Q = f(P)` as an equality constraint instead.

They are also left absent under a `volt_var` law, whether the case declares the
curve or [Pass 5](@ref "Pass 5 — Smart-IBR Volt-var/Volt-watt defaults (optional)")
fills it. The curve sets `Q` as a fraction of `s_max`, up to its saturation
levels `q_limits`, and the OPF enforces `P² + Q² ≤ s_max²` for every IBR. A box
from a power factor scales with `p_max`, so it would cut the curve when little
active power is available. For example, at `p_max = 0.4 s_max` the default box
is ±19 % of `s_max`, while the Australia A curve injects up to 44 % and absorbs
up to 60 %. The manifest records the choice for `q_min` and `q_max` with rule
`ibr_volt_var_curve_on_s_max_no_q_box` and no new value. A box the case
declares is kept, and the OPF enforces it together with the curve; where it is narrower
than the curve within the bus's voltage window, validation reports
`W.DOM.VOLT_VAR_EXCEEDS_CAPABILITY`. A case saved after augmentation can still
hold a box from a power factor: it reads as declared, so remove `q_min` and
`q_max` if they are not device limits.

Otherwise, for IBRs lacking explicit `q_min`/`q_max`, symmetric bounds are
derived from `p_max` with the [Pass 3](@ref "Pass 3 — Generation") rule, using
the recipe's `ibr_default_pf` (default 0.90). A value other than 0.90 is recorded
as `cos_phi_<pf>_P_based_ibr_default` with confidence `:heuristic`.

STATCOMs and `dc_link_coupled` IBRs are bounded differently; see
[STATCOMs and active power circulation](@ref "STATCOMs and active power circulation").
This pass only *bounds* IBRs that already exist in the case; to place them, see
[Adding IBRs](@ref adding-IBRs-der-placement).

### Pass 5 — Smart-IBR Volt-var/Volt-watt defaults (optional)

Off by default; enabled in the TOML `config` under `[augment.smart_ibr]`
(`enabled = true`, `region = "Aus_A" | "Aus_B" | "Aus_C" | "NZ"`). For every
`control_profile` that declares a `volt_var` or `volt_watt` sub-object, missing
fields (breakpoints, limits, units, references) are filled from the selected
AS/NZS 4777.2:2020 regional preset (the values and their basis are in
[Grid-code presets](@ref grid-code-reference)). A profile without the sub-object gets none,
and fields already present are kept, so a study can pin individual breakpoints.
Each fill is recorded with rule `AS_NZS_4777.2:2020_<region>_<law>_default`.

The breakpoints are volts, so a preset holds only on the supply it was written
for. Each region states that supply's nominal voltage, `v_nominal`: 230 V phase
to neutral for the four regions here. Before it installs a curve, the pass
compares `v_nominal` with the nominal voltage that every IBR under the profile
reads, given its terminals, topology and `voltage_reference`; an averaged law
reads the mean over its phases. The voltage comes from the sources and
transformer ratings, or from the bus's `v_declared` where there is one.

| The units read | The pass |
|---|---|
| Within 9 % of `v_nominal`, phase to neutral or earth | Installs the curve in volts, as published |
| Another voltage: an 11 kV bus, a 120 V or 277 V service, or any voltage between two phases | Leaves the law blank and reports `W.IBR.PRESET_VOLTAGE_MISMATCH` |
| A voltage the case does not decide, such as a bus no source reaches | Leaves the law blank and reports `W.IBR.PRESET_VOLTAGE_UNKNOWN` |

The 9 % admits the 220 V to 250 V transformer secondaries of a 230 V network and
excludes the 208 V high leg of a 120/240 V delta. A unit across two phases is
refused even at 240 V, because the preset's settings are for a phase-to-neutral
voltage. The Findings are in the manifest's
`edit_findings`. The OPF refuses a blank law, so a refused curve cannot be missed.
IBRs that share a profile share the outcome: one unit on another voltage is enough
to refuse it. The Finding names the units that do not fit: give them their own
profile.

A law that states its own `breakpoints` is the case's data: it is kept, never
compared, and its other fields are filled as before.

If the source magnitude is an operating voltage rather than the nominal one,
such as 1.1 per unit, set `v_declared` on the bus. To study a curve of the same
shape on another voltage, ask for it:

```toml
[augment.smart_ibr]
enabled = true
other_voltage = "scale"          # default "refuse"
```

The breakpoints are then multiplied by the ratio of the voltage the units read to
`v_nominal`: Australia A on a 120 V leg gets 108, 114.8, 125.2 and 134.6 V. This
is a study assumption and not a setting of the standard. The manifest records
rule `AS_NZS_4777.2:2020_<region>_<law>_default_scaled` with confidence
`:heuristic`, and `I.IBR.PRESET_SCALED` in `edit_findings` gives the voltage the
curve was scaled to, the factor and the breakpoints. All units under the profile must read
one voltage, and an undecided voltage is still refused.

### Pass 6 — DC network defaults

Controlled by `apply_dc`. A `dc_bus` with `v_dc_nom` and neither `v_dc_min` nor
`v_dc_max` gets signed line-to-ground bounds `v_dc_nom ∓ dc_v_band_frac·|v_dc_nom|`
(default ±10 %). A `dc_source` with a rated injection `p` gets `p_min = 0` and
`p_max = p` (curtailable) where absent.

### Pass 7 — Reference transformer units (optional)

Off by default; enabled in the TOML `config` under `[augment.transformer_snap]`
with a `region`. Each `single_phase`, `center_tap`, `wye_delta` or `delta_wye`
transformer that matches exactly one [reference unit](transformer_unit_reference.md)
of the region (see [`match_transformer_unit`](@ref)) receives that unit's
values, converted to the transformer's own bases by
[`transformer_unit_parameters`](@ref):

```toml
[augment.transformer_snap]
enabled = true
region = "EU"                    # required: "AU-QLD", "AU-WA", "UK", "EU", "US"
series = []                      # restrict to these series, in order of preference
mounting = ""                    # e.g. "pole" or "pad"
mode = "fill_missing"            # or "replace"
rating_mismatch = "skip"         # or "per_unit"
fields = ["leakage", "no_load"]  # add "taps" for the off-circuit tap range
half_winding_rule = "unit"       # center_tap: or "kersting_interlaced", "rh15_xh20"
treat_zero_as_missing = false
voltage_rtol = 0.03
```

Each value written is a manifest entry for component `"<subtype>/<id>"`
with rule `transformer_snap:<unit id>` and confidence `:heuristic`; its note names the unit, the half-winding rule, a
per-unit transfer to another rating, and the sources. A transformer that is
not snapped gets one `(transformer_snap_skipped)` entry with the match status
and the reason. The case records every transformer considered under
`meta.provenance.transformer_snap["<subtype>/<id>"]`: the status, the unit,
the fields written and those left alone with the reason, and the basis of
each unit value. A later run that writes nothing keeps an earlier record of
a snapped unit. In `fill_missing` mode, with `treat_zero_as_missing`, zero
placeholders the new values supersede (a lumped `r/x_series`, a second leg)
are removed. `replace` keeps an explicit `no_load_shunt` unless the unit
states both its no-load loss and its magnetizing current. A tap range that
would exclude the stored `tap` is not written. The [how-to guide](@ref howto-transformer-units) walks through
the options.

```@docs
augment_case
AugmentationRecipe
default_recipe
```

## `TransformationManifest`

Every operation on this page returns a [`TransformationManifest`](@ref): one
[`TransformEntry`](@ref) per value written or deliberately skipped, each with
the rule that produced it and a confidence tag, plus the Findings before and
after. The guide explains how to read the tags in
[Reading the manifest](@ref starting-point).

```@docs
TransformationManifest
TransformEntry
manifest_to_dict
render_manifest
```

### [Serializing the manifest](@id Serialising-the-manifest)

Authors may optionally release the manifest alongside a case. It includes the
resolved recipe and structured Findings; no Task Force submission requires it.
For settings, assumptions, source hashes and experiment summaries together, see
[the case-development log](tutorial_case_development.md). A minimal export is:

```julia
using JSON3

net′, manifest = augment_case(net)
write_bmopf(net′, "feeder_aug.json")
open("feeder_aug_manifest.json", "w") do io
    JSON3.write(io, manifest_to_dict(manifest))
end
```

## Adding generators (DER placement)

`augment_case` does not create generation; without dispatchable generators
the OPF is trivial, because the source imports everything.
[`add_generators`](@ref) places dispatchable `generator` elements at buses
chosen from the voltage-level and connectivity analyses, never at random. It
writes only `bus`, `terminal_map`, `configuration`, `p_min`, `p_max` and
`cost`; reactive bounds are left to `augment_case`'s generation pass
([Order of the operations](@ref why-this-sequence)).

Placement is controlled by a [`GeneratorRecipe`](@ref):

- **`strategy`**: `:load_following` (one DER per load bus), `:hosting_capacity` (one DER per load bus, sized by default
  to a fraction of the feeding transformer's `s_rating`), or `:topology_targeted` (`topology_mode = :leaves`
  for embedded generation at feeder ends, or `:near_source` for bulk
  injection). The guide's
  [Choosing a placement strategy](@ref "Choosing a placement strategy") maps
  strategies to research questions.
- **Filters**: `voltage_levels` (for example `[:LV]`), `min_local_load_va` and
  `skip_source_buses` apply to any strategy.
- **Sizing**: `size_basis` (`:fraction_of_local_load`,
  `:fraction_of_transformer_rating`, `:fraction_of_downstream_load`) multiplies
  a network quantity by `der_p_fraction`; `:fixed_tiers` reads absolute sizes
  in W from `fixed_tier_w`. The default, `size_basis = nothing`, resolves per
  strategy: `:fraction_of_transformer_rating` for `:hosting_capacity` and
  `:fraction_of_local_load` for the others. Each unit's transformer-rating
  basis is the `s_rating` of the nearest rated transformer upstream times the
  bus's share of the active load below that transformer. When that load is
  positive, and every load bus below the transformer has it as nearest and
  receives a unit, the units share `der_p_fraction × s_rating`. When it is zero,
  each unit takes the full amount. `:fraction_of_downstream_load` gives each unit
  that transformer's whole downstream load, not a share of it. The load of a bus
  is the sum over all its loads. A bus with no such transformer falls back to
  its local load; see [Feeding transformer of a bus](@ref).
- **Connection**: `configuration = nothing` connects the unit to the phases that
  carry load; see [Phases of the placed unit](@ref).
- **Cost**: `cost_basis` (`:cheaper_than_slack`, `:tiered_by_level`,
  `:uniform`). Pricing DERs below the slack makes the dispatch non-trivial:
  the solver uses local generation until a voltage or thermal constraint
  binds.

Every generator field written is recorded as a `TransformEntry` with rule
`DER_PLACEMENT/<strategy>` and confidence `:synthetic` (a design choice, not a
standard), and the run emits `I.DER.PLACED` / `I.DER.MIXED_LOADS` /
`W.DER.NO_CANDIDATES` / `W.DER.LOAD_CONNECTION` / `W.DER.OVERSUPPLY` findings into the manifest's `findings_after`. The
oversupply warning threshold is `augment.placement.oversupply_ratio` in the
`config` keyword (see the [configuration reference](@ref config-reference)).

```@docs
add_generators
GeneratorRecipe
default_generator_recipe
```

### Phases of the placed unit

`add_generators` and `add_ibrs` size and connect a unit from every load at the
bus. The unit follows the service and not one of the loads, so load IDs and the
way demand is divided among load records do not matter.

Each load entry is first placed on the phase terminals of the bus. The
terminal roles are those of [`terminal_conventions`](conventions.md). Without a
declaration, `n` and `n_ref` are read as neutral, and
[other labels](#Undeclared-neutral-labels) by their earthing. An entry between a phase
and the neutral or earth goes to that phase. An entry between two phases, such
as one side of a delta load, is split equally between them. The bus total is the
sum of all entries. It sets the local load, the share of the transformer rating,
the downstream load and the value compared with `min_local_load_va`.

A phase carries load when its apparent power exceeds 0.1 % of that of the bus.
The apparent power of each entry counts, so demand and a negative load on one
phase do not cancel here. At a bus where every load is zero, each phase that a
load connects to counts.

| Phases that carry load | Unit |
|---|---|
| Three | One three-phase unit with equal phases. It includes the neutral if a load uses it (`WYE`, `FOUR_LEG`), and is otherwise three-wire (`DELTA`, `THREE_LEG`) |
| Three, behind a center-tapped transformer | Three-wire. In a high-leg delta service the voltages to neutral are neither equal nor 120° apart |
| Two, all loads phase-to-phase | One single-phase unit across the two phases |
| Two, the legs of a center-tapped (split-phase) service | One single-phase unit across the two legs |
| Two, otherwise | One single-phase unit on the phase with more load; the first in `terminal_names` if they are equal |
| One | One single-phase unit on that phase |

A single-phase unit from a phase returns where the loads do: on the neutral, or
on an earth terminal in a single-wire earth-return (SWER) network. Where loads
return to earth without naming a terminal, a solidly earthed neutral of the bus
is used if there is one. Otherwise a generator also returns to earth without a
terminal, as a `WYE` unit when it is three-phase. An IBR has no such connection: a three-phase
IBR is then `THREE_LEG`, and a single-phase IBR is not placed.

A `configuration` or `inverter_topology` set in the recipe is kept, and the
terminals are chosen to fit it. `phase_by_bus` overrides the phase.

The manifest entry of `terminal_map` lists the loads, the load per phase and the
reason for the choice. `I.DER.MIXED_LOADS` and `I.IBR.MIXED_LOADS` list the buses
whose loads differ in configuration or terminals. A bus gets no unit when a load
cannot be read, for example because it names a terminal that the bus does not
have, when more than three phases carry load, or when the recipe's configuration
does not fit. `W.DER.LOAD_CONNECTION` and `W.IBR.LOAD_CONNECTION` give the
reason, and an explicit `bus_ids` request for such a bus is an `ArgumentError`.
The load of that bus still counts in the downstream load of its transformer.

#### Undeclared neutral labels

A label such as `4` has no role unless the case declares it. Placement does not
count such a terminal as a loaded phase when it is solidly earthed, at this bus
or under the same label at another one:

- It is the return if the bus has more than three terminals besides a named
  neutral or earth, or if every load connects to it.
- Otherwise the bus gets no unit. On three terminals, an earthed one can be the
  neutral of two phases or the earthed corner of a delta.

At a bus with more than three such terminals, none of them earthed, the return is
the terminal that every load names last. If there is none, and the loads are
neither on one pair of terminals nor a three-phase delta, the bus gets no unit.

No `WYE` or `FOUR_LEG` unit connects to an undeclared neutral, because the solver
reads the label as a fourth phase. A bus that needs one is left out. Each of these
cases is listed in the `LOAD_CONNECTION` Findings and is resolved by adding
`terminal_conventions`.

### Feeding transformer of a bus

`add_generators` and `add_ibrs` find the transformer behind the
`:fraction_of_transformer_rating` and `:fraction_of_downstream_load` sizes in
the same way. The order of `bus_from` and `bus_to`, or of the windings of an
`n_winding` unit, does not matter. The downstream side is read from the
network: with the transformer removed, only the sides at one bus still reach a
voltage source, and the other sides are downstream. Lines, closed switches and
other transformers connect buses; open switches and neutral-only branches do
not. Load on the source side is never counted.

Generators and IBRs do not count as sources, even in a part of the network that
has no voltage source. Units that an earlier placement call added therefore do
not change the basis that a later call uses. The transformer overload estimate
is different: it lets generators and IBRs that can supply such a part stand in
for the missing source.

A transformer has no downstream side in these cases, and is then never a sizing
basis. The manifest gives the first reason that applies, in the order
`missing_bus`, `no_source`, `same_bus`, `multiple_sources`, `parallel_path`:

| Reason in the manifest note | Case |
|---|---|
| `parallel_path` | Another path joins the source side to another side: a closed tie, a mesh, or a second transformer between the same two buses. The units of an open-delta bank or of a bank of single-phase units are such transformers |
| `multiple_sources` | Without the transformer, separate parts of the network each hold a voltage source |
| `no_source` | No side reaches a voltage source, whether or not generators or IBRs are connected |
| `same_bus` | All sides are at one bus |
| `missing_bus` | Fewer than two sides name a bus, for example when `bus_to` is absent |

A bus below such a transformer uses the next rated transformer upstream that
does have a downstream side. When there is none, it uses its local load. The
`note` of the unit's `p_max` or `s_max` manifest entry names the basis used and
lists up to three of the transformers passed over, with the reason. They are
those with the same feeding transformer as the bus, or in the same connected
part of the network when the bus has none.

!!! warning "Parallel transformers and banks"
    Each transformer record is examined by itself, so the units of a bank
    between the same two buses are parallel paths of each other and none of them
    is a basis. Their ratings are not added together. In
    `test/data/profiler_systems/na_high_leg_open_delta.json`, for example,
    `lighting` and `power` are both passed over. A bus below a bank falls back
    to its local load or, where a transformer further upstream does have a
    downstream side, to that transformer, whose rating can be much larger than
    that of the bank.
    Check the manifest note, or set `size_basis = :fraction_of_local_load` or
    a `capacity_budget`.

## [Adding IBRs (DER placement)](@id adding-IBRs-der-placement)

[`add_ibrs`](@ref) is the inverter-interfaced counterpart to
[`add_generators`](@ref). Where a `generator` is a thin active-power object, an
`ibr` carries an apparent-power nameplate `s_max`, a `topology`
(`FOUR_LEG` / `THREE_LEG` / `SINGLE_PHASE`) and a `prime_mover`, and the OPF
limits it by the apparent-power circle `P² + Q² ≤ s_max²`. Use it when the benchmark
should model PV/storage converters with explicit VA headroom rather than plain
dispatchable generation.

The division of labor mirrors generators: placement writes the nameplate,
and augmentation writes the bounds. `add_ibrs` writes only `bus`,
`terminal_map`, `topology`, `prime_mover`, `s_max`, `p_avail` and `cost`.
[Pass 4](@ref pass-4-IBR-dispatch-bounds) of `augment_case` then derives the
`p_max`/`p_min`/`q_min`/`q_max` dispatch box from that nameplate.

Placement is controlled by an [`IBRRecipe`](@ref). The strategy, filter and
cost fields mean the same as in [`GeneratorRecipe`](@ref), with these
IBR-specific additions:

- **`prime_mover`**: the converter technology, default `:PV`; one of `:PV`,
  `:BATTERY`, `:GENERIC`, `:STATCOM`, `:DSTATCOM`. Other values are an
  `ArgumentError`. Sizing does not depend on it; the dispatch box that
  [Pass 4](@ref pass-4-IBR-dispatch-bounds) derives does.
- **`inverter_topology`**: `:infer`, from the phases that carry load (see
  [Phases of the placed unit](@ref)), or a forced `:FOUR_LEG`, `:THREE_LEG` or
  `:SINGLE_PHASE`.
- **Sizing targets `s_max`**, not `p_max`. The `:fraction_of_*` bases multiply
  a network quantity by `s_fraction`; `:fixed_tiers` reads an absolute
  nameplate in VA from `fixed_tier_va`, per voltage-level family (default
  `Dict(:LV => 30_000.0, :MV => 1_000_000.0)`). `s_to_p_ratio` then sets
  `p_avail = s_to_p_ratio × s_max`: 1.0 is unity-rated PV, and a value below
  1.0 leaves reactive headroom at full irradiance.

Every field written is recorded as a `:synthetic` `TransformEntry` with rule
`IBR_PLACEMENT/<strategy>`, and the run emits
`I.IBR.PLACED` / `I.IBR.MIXED_LOADS` / `W.IBR.NO_CANDIDATES` /
`W.IBR.LOAD_CONNECTION` / `W.IBR.OVERSUPPLY` findings into the
manifest's `findings_after`; the oversupply threshold is
`augment.placement.oversupply_ratio`, as for DERs.

!!! tip "Sizing in absolute kVA, and placing at zero-load buses"
    A `:fraction_of_local_load` size is zero at a bus without load, and
    `min_local_load_va` skips a low-load bus entirely. To place a fixed
    nameplate regardless of load, use `size_basis = :fixed_tiers`; for
    example `IBRRecipe(size_basis = :fixed_tiers, fixed_tier_va = Dict(:LV => 50_000.0))`
    places 50 kVA at every candidate LV bus. To choose candidates from the
    graph rather than from where demand sits, combine it with
    `strategy = :topology_targeted`.

!!! note "Which object for which DER technology"
    A PV system, a battery or any other converter-interfaced DER is an `ibr`
    with the matching `prime_mover`; a synchronous or simple dispatchable
    unit is a `generator`. An EV charger is demand, so it is a `load`,
    optionally time-varying through a charging profile (see the
    [time-series tutorial](tutorial_timeseries.md)). Model it as an `ibr`
    with `prime_mover = "BATTERY"` only in a vehicle-to-grid study where it
    injects; `EV` is not a `prime_mover` value.

!!! note "Export of placed IBRs"
    `solve_opf` dispatches placed IBRs once `augment_case` has filled their
    P/Q box; the OPF models the apparent-power circle, the topology-dependent
    voltage reference and constant-power-factor coupling. PowerIO can import
    IBR and control data where the source carries it. `to_pmd` and `to_dss`
    do not export IBRs.

```@docs
add_ibrs
IBRRecipe
default_ibr_recipe
```

### STATCOMs and active power circulation

[`add_statcom!`](@ref) places a single shunt converter (a STATCOM / *D-STATCOM*)
at a named bus as an IBR with `prime_mover = "STATCOM"`. Its dispatch box is left
to `augment_case`, which fills it according to the `dc_link_coupled` flag:

- **Reactive only** (default): per-phase active power is clamped to zero
  (`p_min = p_max = 0`); the full per-phase rating becomes symmetric reactive
  capability (`q_max = s_max`, `q_min = -s_max`).
- **Active power circulation** (`dc_link_coupled = true`): per-phase active power
  is opened to `±s_max` and the net DC-side power is bounded by
  `p_dc_min … p_dc_max`, defaulted to `0 … 0` for a STATCOM. The OPF then enforces
  `∑ₖ Pₖ ∈ [p_dc_min, p_dc_max]`, letting the converter move active power between
  phases (see [Shared DC link](@ref ibr-dc-link) and the
  [D-STATCOM unbalance study](@ref statcom-unbalance)).

The same `dc_link_coupled` augmentation applies to any IBR without a `dc_bus`.
For a device other than a STATCOM, an absent `p_dc_max` becomes `p_avail`, else
the sum of `p_max`, else zero (rule `ibr_dc_link_balance`). Its confidence is
`:standard`, except `:heuristic` for a `BATTERY` with `p_avail`, a field that
the data model defines for `PV`. An absent `p_dc_min` depends on `prime_mover`:

| `prime_mover` | `p_dc_min` written | Rule, confidence |
|---|---|---|
| `STATCOM`, `DSTATCOM` | 0 | `STATCOM_dc_link_balance`, `:standard` |
| `PV`, `GENERIC` and any other value except `BATTERY` | 0 | `ibr_dc_link_balance`, `:standard` |
| `BATTERY`, `p_min` with a negative sum | the sum of `p_min` | `ibr_dc_link_sum_p_min`, `:standard` when `p_min` was in the case and `:heuristic` when this call filled it |
| `BATTERY`, `p_min` with a sum of zero or more | 0 | `ibr_dc_link_balance`, confidence as in the row above |
| `BATTERY` whose `p_min` is still absent or empty, `p_max` with a positive sum (a scalar `p_max` counts on one coil only) | minus the sum of `p_max` | `BATTERY_symmetric_charge`, `:heuristic` |
| `BATTERY`, otherwise | 0 | `ibr_dc_link_balance`, `:heuristic` |

A battery can then charge as well as move power between phases: three 5 kVA
legs give `-15000 … 15000` W. A PV inverter can redistribute its available
power across phases. A `GENERIC` device keeps a zero floor even when it declares
a negative `p_min`, because a coil must absorb just to pass power to another
phase; declare `p_dc_min` if the device can take net power. A bound that the
case declares is kept, so `p_dc_min = 0` makes a battery balance phases without
charging. The STATCOM bounds in the list above are recorded with confidence
`:standard`.

The default DC range uses the base values of a time-series case. If a
`time_series` profile scales `p_min`, `p_max` or `p_avail`, the range does not
follow it; declare `p_dc_min` and `p_dc_max` wide enough for every step, or
attach the same profile to them.

```@docs
add_statcom!
```

## Explicit placement and comparable scenarios

Both placement recipes accept `bus_ids`, `phase_by_bus` and `capacity_budget`.
The budget is W for new generators and VA for new IBRs, apportioned using the
existing sizing weights. Explicit selections that fail filters raise errors.
Phase overrides support a single declared phase with an explicit neutral only.
See [Developing OPF case families](tutorial_case_development.md) for worked
placement, availability, control and reduction comparisons.

## [Scenario edits](@id scenario-edits-reference)

[`apply_scenario`](@ref) and [`preview_scenario`](@ref) take one edit or a
vector of edits; [`CaseScenario`](@ref) takes them as `edits`.
[Scenario edits](@ref scenario-edits) explains when to use each one.
The edits name components the way the placement recipes do (`bus_ids`,
`line_ids`, and `phase_by_line` like `phase_by_bus`).

| Edit | Selects with | Default selection | Main keywords |
|---|---|---|---|
| [`SourceVoltageEdit`](@ref) | `source_ids`, or the keys of a `v_magnitude` Dict | `:all` | `mode` (`:scale`/`:target`), `factor`, `v_magnitude`, `compound` |
| [`LoadLawEdit`](@ref) | `load_ids` | `:all` | `law` or `preset`, `alpha`, `beta`, `gamma_p`, `gamma_q`, `reference`, `v_ref`, `reanchor` |
| [`DeltaLoadEdit`](@ref) | `load_ids` | required | `allocation` (`:sequence_match`/`:equal`/`:weights`), `sequence`, `law_policy` |
| [`GroundingEdit`](@ref) | `bus_ids`, or `template` (`:load_buses`, `:leaf_buses`, `:transformer_secondaries`) with `every` | required | `impedance` (Ω or `:ideal`), `policy` (`:add`/`:replace`/`:skip_if_grounded`) |
| [`ServicePhaseEdit`](@ref) | `line_ids`, or the keys of `phase_by_line` | required | `operation` (`:rephase`/`:collapse`), `phase_by_line` or `assign` (`:round_robin`/`:balance_greedy`/`:seeded_uniform`/`:loaded_phase`), `seed` |
| [`TransformerSnapEdit`](@ref) | `transformer_ids` (`id` or `"<subtype>/<id>"`), or the keys of a `unit` Dict | `:all` | `region`, `pick` (`:match`/`:lowest_uk`/`:highest_uk`) or `unit`, `series`, `mounting`, `fields`, `half_winding_rule`, `rating_mismatch` |
| [`SourceImpedanceEdit`](@ref) | `source_ids` | `:all` | `s_sc` with `x_over_r`, `z0_over_z1`, `x0_over_r0`, `v_base`, `c_factor`; or `z1`, `z0`; `id_prefix` |
| [`UpstreamSupplyEdit`](@ref) | `source_ids` | `:all` | `v_upstream`, `v_setpoint_pu`; `unit`, or `region` with `series`, `s_rating`, or `parameters`; `tap` (`:calibrate`/`:nominal`/`:free`/value), `snap_tap`, `preserve_angles`, `lv_neutral_grounding`; `s_sc`, `x_over_r`, `z0_over_z1`; `id_prefix` |
| [`ConductorSnapEdit`](@ref) | `kind` (`"linecode"`/`"wire_data"`) and `ids`, or the keys of a `conductor` Dict | `:all` | `region` or `conductor`, `series`, `rating` (`(table, column)`), `fields`, `temperature_C` |

Every edit treats an ineligible component the same way. A component named
explicitly is an error, and the message lists every such id. A component
reached through a rule is skipped and reported as `I.SCENARIO.EXCLUDED`; a
`GroundingEdit` reports a bus that `every` leaves out as `thinned`. Edits that
reconnect equipment or add earth paths have no default selection, so changing
every component must be asked for (`:all` or a template). A rule that selects
nothing raises `W.SCENARIO.EMPTY_SELECTION`. The reason codes, with remedies,
are in the [Finding reference](@ref "SCENARIO — scenario edits").

The manifest of a scenario records each edit's parameters, its
`edit_selections` (selected ids, the range of its rows in `entries`, how many
components it skipped, and per-component `choices`), every changed field, and
hashes of the input and output cases. [`render_scenario`](@ref) prints a
summary; [`render_manifest`](@ref) adds the field-by-field diff.

```@docs
ScenarioEdit
SourceVoltageEdit
LoadLawEdit
mix_zip
load_law_presets
load_law_preset
DeltaLoadEdit
GroundingEdit
ServicePhaseEdit
TransformerSnapEdit
SourceImpedanceEdit
UpstreamSupplyEdit
ConductorSnapEdit
apply_scenario
preview_scenario
ScenarioPreview
render_scenario
clear_scenario_provenance
```
