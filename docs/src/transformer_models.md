# Transformer models

This page is the reference for how BMOPFTools models transformers: the
supported subtypes, the conventions every subtype follows, the tap fields, the
nameplate loading cap, the exported primitive admittance (`Yprim`), and the
explicit list of limitations. The
overriding design goal is **consistency with OpenDSS**: at a given setpoint the
OPF constraints and the exported `Yprim` describe the same device, and both are
built to match OpenDSS's own `Yprim` term-by-term wherever OpenDSS is unambiguous.

Each transformer page has one job:

| You want | Read |
|---|---|
| Which subtype to use, what each field means, what is and is not modeled | this page |
| To turn a short-circuit/open-circuit test report into those fields | [From test report to transformer model](tutorial_transformer_tests.md) |
| To let the OPF choose a tap, worked on a regulator case | [Transformer tap optimization](tutorial_tap.md) |
| The fields BMOPFTools adds, the Findings, and what the OPF does for every subtype (taps, ratings, zero impedance) | [Transformers](spec/transformer.md) and [Regulators](spec/regulator.md) |
| The building blocks every subtype uses: coils, ideal core, loss elements, tap, ratings | [Transformer models: foundations](spec/transformers/index.md) |
| One subtype's equations, ratings, and OPF realization | [Single-phase](spec/transformers/single_phase.md), [Center-tap](spec/transformers/center_tap.md), [Wye–delta](spec/transformers/wye_delta.md), [Delta–wye](spec/transformers/delta_wye.md), [n-winding](spec/transformers/n_winding.md), [Step-voltage regulator](spec/transformers/single_phase_autotransformer.md), [Open-delta regulator](spec/transformers/open_delta_regulator.md) |
| Banks built from the subtypes, and lossless or degenerate units | [Banks and composed connections](spec/transformers/compositions.md), [Lossless and degenerate cases](spec/transformers/edge_cases.md) |
| What the staged pages propose for the Task Force specification | [Staging notes](spec/transformers/staging.md) |
| The subtype pages listed by the OPF rows they hold | [Transformer equations in the OPF](opf_transformers.md) |
| The symbolic `Yprim` matrices | [Transformer primitive admittance](spec/transformer-admittance.md) |
| Each modeling choice, its status and its evidence | [Transformer modeling choices](transformer_modeling_reference.md) |
| Phase shifts and how terminal maps set them | [Transformer connections and effective phase relations](transformer_phase.md) |

!!! tip "Choosing a subtype"
    A three-phase MV/LV distribution transformer is `delta_wye` (Dyn) or
    `wye_delta`. A single-phase pole-top unit is `single_phase`, or
    `center_tap` for a 120/240 V split-phase service. A step voltage regulator
    is `single_phase_autotransformer` (one phase) or `open_delta_regulator`.
    A three-phase wye-wye unit is three `single_phase` units, one per phase
    (the form `from_dss` produces), or a two-winding `n_winding`. One
    `single_phase` entry with three-phase terminal maps also solves, but
    raises the conformance warning `W.SPEC.XFMR_TMAP_ARITY`. Use `n_winding`
    for three or more windings.

## Supported subtypes

Each transformer belongs to one subtype, which fixes its connection and the number of
windings.

| Subtype | Shape | Windings | Notes |
|---|---|---|---|
| `single_phase` | two-bus | 2 (per-phase YY) | 1/2/3-phase; line-to-neutral, line-to-line, or phase-to-ground winding pairs |
| `center_tap` | two-bus | 3 (split-phase) | North-American 120/240; strict arity (2 HV, 3 LV) |
| `wye_delta` (Yd) | two-bus | 2, 3-phase | wye is winding 1 (from) |
| `delta_wye` (Dy) | two-bus | 2, 3-phase | delta is winding 1 (from); backward-delta convention |
| `single_phase_autotransformer` | two-bus | 2, galvanically tied | step voltage regulator; ANSI type A/B |
| `open_delta_regulator` | two-bus | two L-L cores | 3-phase only; ABBC/BCAC/CABA |
| `n_winding` | winding-list | any n, WYE and/or DELTA | exact ZB leakage for any n; no tap optimization |

A subtype string outside this set is **not silently dropped**: the OPF builder
raises an `ArgumentError` rather than build a network with the device missing,
and the `Yprim` export warns that the device is omitted.

## Conventions

These hold across every subtype unless a row below says otherwise.

| Aspect | Convention |
|---|---|
| Units | SI (volts, amperes, ohms, siemens); per-unit is an internal transform |
| Turns ratio | `N = (v_nom_from / v_nom_to) · tap`, `tap` default 1.0 |
| Current sign (`Yprim`) | into the element (out of the bus); `Y = Yᵀ`, matches OpenDSS `Yprim` |
| Series leakage | nominal winding bases for ordinary isolating transformers; see the subtype table below |
| **Magnetizing shunt** | across **winding 2** (the to-side coil), on winding 2's coil voltage base — the OpenDSS placement, verified against its `Yprim`. Inductive, so `b_no_load < 0`. See below. |
| **Neutral grounding** | `r/x_neutral_from`/`to` (OpenDSS `rneut`/`xneut`) is an internal branch `yₙ = 1/(Rₙ+jXₙ)` from the winding neutral terminal to earth. A stand-alone transformer property — external groundings stay on buses/shunts and are **never** merged in. |
| Polarity / vector group | Dy uses the backward-delta (`k_prev`) coil convention; `n_winding` DELTA windings carry `delta_roll = ±1`; `-1` is the delta OpenDSS builds for a delta-primary unit under its default lag, and OpenDSS picks the direction per unit from the HV winding and `leadlag` (a YNyn unit's delta tertiary imports with `+1`) |
| Lossless limit | `r = x = g = b = 0` is the well-posed ideal-transformer constraint, not a singularity. Only the `Yprim` export needs a finite leakage inverse: an ideal transformer has no admittance form, so the export refuses it (see [Primitive admittance export](#Primitive-admittance-export)) |

### [Magnetizing-shunt placement](@id Magnetising-shunt-placement)

For the ordinary isolating subtypes below, OpenDSS places the no-load
(core-loss + magnetizing) branch across **winding 2**,
referred to winding 2's coil voltage — not winding 1, and not phase-to-ground.
Differencing OpenDSS's `Yprim` with and without `%noloadloss`/`%imag` shows
this placement: the shunt follows winding 2 when the winding order is flipped.
BMOPFTools matches it in both the OPF and the `Yprim` export:

| Subtype | Winding-2 coil the shunt spans |
|---|---|
| `single_phase` | the to coil (`p_to − q_to`) |
| `wye_delta` (Yd) | a delta of `Y₀/nφ` branches across the LV **delta** coils |
| `delta_wye` (Dy) | `Y₀/nφ` phase-to-neutral on the LV **wye** |
| `center_tap` | the **entire** `Y₀` across LV leg 1 (`t1 − tn`), not split |
| `n_winding` | winding 2's coil (connection-aware), per-coil legacy value |
| `single_phase_autotransformer` | legacy shunt across the from winding |
| `open_delta_regulator` | legacy shunt across each from-side regulator coil, per-regulator value |

For new exchange data, use `no_load_shunt = {winding, g, b}`: `g` and `b`
are **per coil**, in siemens on the selected physical winding's coil voltage
base, including that winding's tap. Normalization creates ordinary connected
bus shunts and retains transformer ownership in
`_meta["explicit_transformer_core_shunts"]`. The transformer primitive alone
excludes these materialized bus shunts; include them when comparing the whole
terminal model. Current PowerIO imports use this explicit representation.

For compatibility, existing `g_no_load`/`b_no_load` values retain their subtype
meaning: `single_phase`, Yd and Dy store a **total divided equally over coils**;
`center_tap` stores the entire value on winding 2 (first secondary half-winding);
`n_winding` stores a **per-coil value on winding 2**. Thus copying legacy numbers
between subtypes is not a conversion. To express a legacy bank with `m` coils
explicitly, divide its total by `m`; for `n_winding`, retain the value. Both forms
on one transformer are rejected. The legacy `from_dss` recovery accounts for
multi-coil wye-bank coil voltage and winding-2 taps; PMD export uses winding
2's voltage base. For one L-N or L-L coil, the nominal voltage is the coil
voltage; two- and three-coil wye banks use `V_LL/√3`. Neutral selection respects
declared case/bus roles and the PMD numeric `"4"` convention. Zero excitation
requires no tap-dependent voltage base, so empty or unequal coil-tap arrays
do not cause the legacy zero-shunt recovery to fail.

### Fixed taps and stored ohms

Which impedance a tap scales depends on the winding the stored ohms refer to.

| Subtype | Stored impedance/base | Fixed-tap treatment |
|---|---|---|
| `single_phase` | each winding's nominal ohms; nominal coil voltages define the ratio | primary ohms scale by `tap²`; secondary-referred equivalent is constant |
| `center_tap` | nominal HV ohms and nominal ohms per secondary half-winding; `v_nom_to` is per leg | primary star arm scales by `tap²`; both secondary arms retain their nominal ohms |
| Yd / Dy | nominal bus-base ohms (`V_LL²/S`); delta coil impedance is three times its bus-base value | the wye-referred equivalent scales by `tap²` for Yd and is constant for Dy |
| Yd / Dy combined fields | already wye-referred, for both hand-authored JSON and PowerIO | normalize onto the wye winding, then apply the same rule as split fields |
| `n_winding` | `r_winding` on each nominal coil base; `x_sc` on winding 1's coil base | no tap is supported; any tap field on the unit or a winding is rejected, including a value of 1 |
| `single_phase_autotransformer` / `open_delta_regulator` | series ohms at the nominal ratio, with regulator connection and type defining `n_eff` | OpenDSS's convention: per-unit leakage constant on the tapped winding's base, the equivalent tapped on the regulated winding (`a` for Type B, `1/a` for Type A), so the from-referred `Z_from + Z_to` is constant over the tap range; matches OpenDSS's two-winding equivalent, not its physical series/common-winding representation |

The ordinary subtype conventions are tested against independent OpenDSS
primitives at taps 0.95, 1.0, and 1.06 with nonzero leakage and excitation,
using both hand-authored dictionaries and imported DSS. Center-tap data store
nominal ohms; the same primary referral is used by its zero-arm and
variable-ratio equations, with current coupling substituted to retain
quadratic constraints. Fixed-tap tests do not certify control-law behavior.

## Primitive admittance export

[`transformer_yprim`](@ref)`(xfmr, subtype; shunt_only=false)` returns the SI
`Yprim` block of one two-bus transformer over its `(bus, terminal)` nodes;
[`export_yprim`](@ref)`(net)` collects the blocks of a whole network and
[`write_yprim`](@ref) serializes them. A block includes the series leakage, the
winding-2 magnetizing shunt, and a finite `rneut`/`xneut` grounding branch. An
explicit zero grounding impedance is a solid ground with no finite admittance, so
the block leaves it out; [`ybus_passive`](@ref) collapses that neutral onto earth
instead.
`n_winding` units use the separate `nwinding_yprim` builder, which
`export_yprim` calls for you. Three caveats for consumers:

- **Unknown subtypes**: `transformer_yprim` throws; `export_yprim` warns and
  omits the device. An ideal unit is different: its error is not caught, so
  one ideal transformer aborts `export_yprim` and `write_yprim` for the whole
  network.
- **Regulators** (`single_phase_autotransformer`, `open_delta_regulator`): the
  shared-bushing / shared-phase galvanic tie is an OPF **topological** constraint,
  not part of the device primitive (the exported block is the "unspecified
  neutral" matrix of Yan et al., [ref. 29](references.md#refs)). The exported `Yprim` alone leaves the regulated
  side's return floating.
- **Ideal transformers** (`Z = 0`): no admittance form exists, so
  `transformer_yprim` throws an `ArgumentError` for leakage at or below its
  cutoff. Use [`ybus_augmented`](@ref), whose bordered rows carry the ideal
  coupling exactly, or pass `shunt_only=true` to inspect only the finite
  no-load contribution (not a complete transformer model). The OPF is
  unaffected and enforces the exact ratio. See the
  [transformer leakage policy](spec/nodal-admittance.md#Transformer-leakage-policy).

### OPF ↔ Yprim consistency

The OPF builders and the `Yprim` export are independent implementations. Their
agreement at a given setpoint is a guarded invariant: the test suite reconstructs
the element current `I = Yₚ·V` from a solved power flow and checks it node-by-node
against the solved OPF winding-current variables, for `single_phase`,
`center_tap`, `wye_delta`, and `delta_wye`, including off-nominal fixed taps. See
[Verification methods & evidence](validation.md).

## Tap fields and tap optimization

A tap is a fixed number unless its bounds make it a decision variable. The
OPF then chooses a continuous value inside the bounds.

| Subtype | Tap field | Optimized when |
|---|---|---|
| `single_phase`, `center_tap`, `wye_delta`, `delta_wye` | `tap` (multiplier on the nominal ratio, default 1.0) | `tap_min < tap_max` |
| `single_phase_autotransformer` | `tap_ratio` (regulated/source for Type B, source/regulated for Type A), with `regulator_type` `"A"` or `"B"` (default `"B"`) | `tap_ratio_min < tap_ratio_max` |
| `open_delta_regulator` | `tap_ratio = [a1, a2]`, with `connection` `ABBC`/`BCAC`/`CABA` | `tap_ratio_min < tap_ratio_max`, element-wise |
| `n_winding` | none | never |

The equations are in
[Continuous tap optimization](@ref transformer-tap-optimization),
and the [tap tutorial](tutorial_tap.md) works a regulator case.

## [Nameplate rating (`s_rating`) as a loading cap](@id transformer-nameplate-cap)

For the two-bus (two-winding) subtypes, `s_rating` plays two roles:

1. **Percent-impedance base on import.** OpenDSS states the short-circuit
   reactances on **winding 1's** kVA base (`%XHL`/`%XHT`/`%XLT` are all on the
   winding-1 base, *not* the highest-powered winding), and
   [`from_dss`](@ref) uses that base when it converts the percentages to
   ohms. The stored leakage is in ohms, so `s_rating` is not an impedance base
   after import: the per-unit OPF divides each side's ohms by that side's own
   bus impedance base and scales `s_rating` only as a rating.
2. **Apparent-power loading cap (when declared).** The nameplate is enforced as
   a coil apparent-power limit `P² + Q² ≤ S_coil²` on the coils of **one**
   winding, alongside the `i_max_from`/`i_max_to` current cones when present.
   The coil voltage is phase-to-neutral for a wye winding and line-to-line for
   a delta winding, so it is never ≈ 0 and the cap has no neutral degeneracy.
   The capped winding and the per-coil share depend on the subtype:

   | Subtype | Capped coils | Per-coil cap `S_coil` |
   |---|---|---|
   | `single_phase` | each from-side coil | `s_rating / n_coils` |
   | `center_tap` | the HV coil, and each LV half winding | `s_rating` (the whole nameplate) on the HV coil; `s_rating / 2` on each half winding (IEEE C57.12.00-2021 Table 7) |
   | `wye_delta` (Yd) | the wye coils, on the **from** side | `s_rating / n_ph` |
   | `delta_wye` (Dy) | the wye coils, on the **to** side | `s_rating / n_ph` |
   | `single_phase_autotransformer` | the from-side through power | `s_rating` |
   | `open_delta_regulator` | each regulator's from-side line-to-line pair | `s_rating` per regulator |

   The OPF enforces the cap. [`solve_pf`](@ref) does not: loading beyond
   nameplate is a normal operating state (IEC 60076-1 §5.1.4), so the power
   flow returns each capped coil's apparent power `s` and its share `s_max`, and
   [`solution_check`](@ref) recomputes the coil loading and reports a coil above
   its share as `E.SOL.THERMAL_VIOLATION`. A supplied `s_rating` must be finite and strictly
   positive; an **absent** `s_rating` leaves the unit uncapped. Keep in mind that a from-side coil
   carries load *plus* copper losses, so at exactly-rated delivery a from-side
   cap binds slightly below the secondary nameplate throughput (by the loss
   margin). See
   [current vs. apparent-power limits](opf.md#Current-vs-apparent-power-limits).

For `n_winding` transformers, the top-level nameplate does **not** automatically
create a loading cap. Declare finite per-winding `s_max` (the winding's own VA)
or `i_max` inside each winding entry to impose the corresponding supported
coil limits in the OPF. `solve_pf` drops the winding `i_max` and reports the
winding power against `s_max`, as it does for `s_rating`. A winding with neither finite cap remains without its own thermal
constraint, even if the transformer has `s_rating`; other winding or network
constraints can still bound its operating point. Explicit `Inf` means unbounded
and zero is a restriction. See `W.OPS.XFMR_UNCONSTRAINED` in the
[Finding reference](findings.md). The `x_sc`
values are stored in ohms on winding 1's coil base, so introducing per-winding
ratings never re-bases the leakage.

## Approximations

Each row is a deliberate, bounded limitation of the present model.

| Area | Status |
|---|---|
| **`n_winding` tap** | No tap optimization — the ratio is held at nominal. Tap fields on an `n_winding` transformer or its windings raise `ArgumentError` at native OPF build. Model a regulated winding with a two-bus subtype instead. |
| **4+ winding import** | `from_dss` imports the validated `n_winding` cases emitted by PowerIO. Unsupported winding sets refuse loudly, not built wrong. |
| **Discrete taps** | Optimized taps are continuous; there is no discrete-step (`numtaps`) model. |
| **To-side taps** | There is one `tap` multiplier per two-bus transformer, applied to the from winding; a separate to-side tap field does not exist. `from_dss` represents a fixed OpenDSS winding-2 tap ``t_2`` exactly: it folds the taps into `tap` ``= t_1/t_2`` and multiplies both stored series impedances by ``t_2^2``, because OpenDSS keeps each winding's per-unit leakage on its tapped base. A center tap whose two half-windings carry different taps cannot be represented and is refused. A to-side tap cannot be optimized. |
| **Per-winding ratings** | A two-bus transformer carries one `s_rating` (winding-1 base). Distinct per-winding kVA is retained only on `n_winding` (per-winding `s_max`). |

**Points that match the reference convention.** Four points are often assumed to be approximate. The **Dy/Yd leakage under tap**
follows OpenDSS's convention of a constant per-unit impedance on the tapped
base, and matches OpenDSS's `tap²` winding-1 self-impedance scaling — the
short-circuit impedance referred to the tapped side goes as `tap²`, the
non-tapped side is held at nominal; verified against OpenDSS's short-circuit
`Yprim`, applied identically in the OPF and the `Yprim` export; an imported
winding-2 tap matches too, through the rescaling under **To-side taps**. It is
a convention, not a physical law: IEC 60076-1 expects the short-circuit
impedance to vary over the tapping range in a way set by the design. The magnetizing
**susceptance** (`%imag`) is retained; zero-loss transformers are exact; the
`n_winding` ZB leakage is exact for any winding count.

## Grounding: the stand-alone contract

A transformer's model never absorbs an external grounding. Concretely:

- A grounded-wye star point earthed through OpenDSS `rneut`/`xneut` is modeled by
  the transformer's own `r/x_neutral_*` fields (an internal branch to earth) on
  the two-winding subtypes. On an `n_winding` unit `from_dss` writes it as an
  explicit grounding at the winding's neutral terminal (a shunt, or a perfectly
  grounded terminal for zero), which is the same admittance.
- An OpenDSS earth node (`.0`) on a winding is routed to the **bus** neutral, and
  the bus's grounding (perfect, or an impedance shunt) does the earthing.
- External grounding reactors import as first-class `shunt` elements.

So the exported `Yprim` for a transformer is a function of the transformer's own
data only — no bus grounding data leaks into it, and there is no Kron reduction
of external nodes inside the builder.
