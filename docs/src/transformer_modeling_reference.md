# [Transformer modeling choices](@id transformer_modeling_reference)

This page lists the modeling choices behind the transformer and regulator
objects, each with what BMOPFTools does, what the literature says, and how the
two compare. It is for anyone deciding whether a transformer model is fit for a
study, and for contributors who change one: each row has a stable identifier
(`TM-…`) to cite in a review, a Finding, or an issue. The derivations are in
[Transformer models](transformer_models.md), [Transformer equations in the
OPF](opf_transformers.md) and the [transformer specification](spec/transformers/index.md).

The sources are the IEC 60076 series and IEEE C57 standards, the transformer
handbook literature, and the *Transformer Modeling from Tests* atlas
([ref. 72](references.md#refs)), which records for each parameter whether a
standard test identifies it.

**Status** is one of:

- **Agrees**: the package does what the cited source prescribes.
- **Convention**: the source leaves the choice open or calls it unidentifiable
  from tests; the package fixes it, normally as OpenDSS does.
- **Deviation**: the package differs from the source; the row states the
  consequence.
- **Not modeled**: the effect is outside the model.
- **Defect**: the package gives a wrong result in the stated case.

## Two-winding series and shunt branches

| ID | Choice | BMOPFTools | Literature | Status |
|---|---|---|---|---|
| TM-2W-01 | Split of the leakage between the two windings | Per-coil `r/x_series_from`, `r/x_series_to`; `from_dss` puts all of `xhl` on the from coil. For `single_phase`, `wye_delta` and `delta_wye` the terminal behavior depends only on the referred sum, at any tap | A short-circuit test identifies only the sum; the split is not identifiable ([ref. 72](references.md#refs), two-winding passport) | Convention |
| TM-2W-02 | Placement of the magnetizing branch | Across the winding-2 coils, on winding 2's tapped coil voltage (OpenDSS); `no_load_shunt` can name winding 1 | The no-load test fixes one aggregate admittance; its side is a modeling choice ([ref. 72](references.md#refs)); excitation current is small enough for an end placement ([ref. 63](references.md#refs) §4.9) | Convention |
| TM-2W-03 | Magnetizing branch with a free from-side tap | A winding-1 `no_load_shunt` becomes a fixed bus shunt, independent of the tap | Excitation follows the flux, so it varies with the tapping voltage ([ref. 62](references.md#refs) §11.5) | Deviation |
| TM-2W-04 | Core linearity | Constant admittance at every voltage | Losses and current are measured at 90 %, 100 % and 110 % voltage and rise steeply above rated flux ([ref. 62](references.md#refs) §11.5) | Not modeled |
| TM-2W-05 | Leakage at an off-nominal tap | Constant per-unit impedance on the tapped winding's base, so referred ohms scale with tap²; a winding-2 tap is folded into the from-side tap with ohms × t₂² | Impedance is stated at the principal tapping and varies over the range with the design ([ref. 62](references.md#refs) §6.5, §11.4; [ref. 63](references.md#refs) §6.4) | Convention |
| TM-2W-06 | Reference temperature of `r_series` | Used as given; no temperature is recorded | Load loss is referred to 75 °C ([ref. 62](references.md#refs) §11.1) or to 20 °C plus rated rise ([ref. 67](references.md#refs) §5.9) | Not modeled |
| TM-2W-07 | Resistance from load loss | `%R` from the measured load loss, stray loss included | The a.c. resistance derived from the load loss includes stray loss ([ref. 62](references.md#refs) §11.4) | Agrees |
| TM-2W-08 | OpenDSS `ppm_antifloat` | Not modeled | A numerical regularization, not a device property ([ref. 72](references.md#refs)) | Agrees |
| TM-2W-09 | Zero leakage | The OPF imposes the ideal ratio; `ybus_passive` refuses the unit and `ybus_augmented` borders it | An ideal unit has no admittance form ([ref. 72](references.md#refs)) | Agrees |

## Connections, phase shift and zero sequence

| ID | Choice | BMOPFTools | Literature | Status |
|---|---|---|---|---|
| TM-3P-01 | Phase-shift sign and clock | Clock number is the lag of winding 2 behind winding 1 in units of 30°; `wye_delta` and `delta_wye` are clock 1 | Low voltage lags high voltage by 30° in a Yd or Dy unit ([ref. 67](references.md#refs) §5.7.2); clock numbers rise with lag ([ref. 62](references.md#refs) §3.10.6, §7.1) | Agrees |
| TM-3P-02 | Reference winding of the clock | `transformer_phase_relation` reports `clock` from winding 1 to winding 2 and, when both windings carry a rated voltage, `hv_winding`, `hv_clock` and `hv_vector_group` referred to the higher-voltage winding; on a step-up unit `hv_clock` is `(12 − clock) mod 12` | Windings are named from high voltage down, independent of power flow ([ref. 62](references.md#refs) §7.1.1) | Agrees |
| TM-3P-03 | OpenDSS delta direction on step-up units | `from_dss` reads `leadlag` against the higher-voltage winding, so a step-up unit with `lag` (stated or by default) imports as clock 11 from winding 1 to winding 2 and with `lead` as clock 1. A mixed wye–delta pair without rated winding voltages is recorded as indeterminate. The imported primitive admittance matches OpenDSS's within 1e-11 of its largest entry, step-up and step-down, `lag`, `lead` and default | OpenDSS sets the delta direction from the higher-voltage winding | Agrees |
| TM-3P-04 | Coil polarity | A two-terminal map is the coil from its first to its second terminal; `["n","a"]` is reversed | Dot and terminal-marking conventions ([ref. 68](references.md#refs) §5); subtractive and additive polarity differ only in bushing position | Agrees |
| TM-3P-05 | Single-phase clock | A `single_phase` unit with one coil per side is given clock 0, or 6 when one coil is reversed; a coil across two phases against a phase-to-neutral coil gives an odd clock. Coils on different phases give 4 or 8, which is reported but is not an IEC designation | A single-phase unit has clock 0 or 6 ([ref. 62](references.md#refs) §7.2.2) | Agrees |
| TM-3P-06 | Delta winding | Line-to-line coils with retained coil currents; no ground reference is added | A delta blocks zero-sequence line current and lets it circulate ([ref. 63](references.md#refs) §4.5) | Agrees |
| TM-3P-07 | Zero-sequence magnetizing (core form) | One independent core per coil, so the zero- and positive-sequence magnetizing admittances are equal | A three-limb core has a low, nonlinear zero-sequence magnetizing impedance, about 0.25 to 1.0 per unit for a typical tank; five-limb and shell cores are high until saturation ([ref. 63](references.md#refs) §2.3, §4.3) | Not modeled |
| TM-3P-08 | Zero-sequence leakage | Equal to the positive-sequence leakage | Tank and core paths change the zero-sequence short-circuit impedance; typical values differ from Z1 ([ref. 63](references.md#refs) §4.7) | Not modeled |
| TM-3P-09 | Neutral impedance (`r/x_neutral`) | An admittance from the side's return terminal to earth: the neutral, or the second terminal of a two-terminal map | OpenDSS grounds the winding's last conductor; an external earthing impedance is a separate element ([ref. 72](references.md#refs)) | Agrees |
| TM-3P-10 | Zig-zag (ZN, Dzn, Yzn) | Compositions of `single_phase` or `n_winding` legs with reversed zag coils and internal midpoint terminals | Zig and zag ampere-turns cancel on each limb ([ref. 63](references.md#refs) §4.6) | Agrees |
| TM-3P-11 | Unequal and open banks | Separate `single_phase` units; `wye_delta`, `delta_wye` and a three-pair `single_phase` take one impedance for all phases | Unequal unit impedances must not be averaged ([ref. 72](references.md#refs), incomplete banks) | Agrees |
| TM-3P-12 | Phase-shifting transformers | Only multiples of 30°; no angle tap | Symmetrical, asymmetrical and quadrature-booster units have a tap-dependent angle and impedance ([ref. 71](references.md#refs)) | Not modeled |

## Multi-winding and split-phase units

| ID | Choice | BMOPFTools | Literature | Status |
|---|---|---|---|---|
| TM-MW-01 | Three-winding equivalent | Star arms from the pairwise reactances; `n_winding` uses the pairwise short-circuit matrix, which equals the star for three windings | Star equivalent from three short-circuit tests ([ref. 63](references.md#refs) §7.6) | Agrees |
| TM-MW-02 | Negative star arms | Allowed; realizability is checked on the reactance matrix (`W.DOM.XFMR_X_NOT_PSD`) | A negative arm is normal for the winding placed between the other two ([ref. 63](references.md#refs) §7.6); passivity is a matrix condition ([ref. 72](references.md#refs)) | Agrees |
| TM-MW-03 | Base of pairwise `%X` with unequal winding ratings | `from_dss` reads every pair on winding 1's kVA, as OpenDSS does; `x_sc` is entered in ohms | A pair's impedance is referred to that pair's reference power ([ref. 62](references.md#refs) §3.7.1); report data must be rescaled by S₁/S_pair | Convention |
| TM-MW-04 | Resistance per winding in an `n_winding` unit | One resistance per winding; a pair's resistance is the referred sum | Allocating load loss to windings is conventional ([ref. 63](references.md#refs) §7.7); for four or more windings n resistances cannot fit all pairwise losses | Convention |
| TM-MW-05 | General multi-winding leakage | Pairwise short-circuit matrix from all n(n−1)/2 pairs. The OPF, the power flow and the admittance builders refuse a missing or mis-keyed pair; an explicit 0 states an ideal coupling | One-to-one with the pairwise tests ([ref. 70](references.md#refs)) | Agrees |
| TM-MW-06 | Center-tap half windings | Five terminals, three star arms, winding 3 dotted at the tap; legs may differ (`r/x_series_to_2`) | Full-winding and half-winding impedances follow from the three arms ([ref. 69](references.md#refs) §5.5) | Agrees |
| TM-MW-07 | Center-tap arms from nameplate data | The arms are input data. [`transformer_unit_parameters`](@ref) constructs them for a reference unit: from the unit's full-winding and half-winding impedances where it states both, else by a named rule (`half_winding_rule`) | Interlaced and non-interlaced secondaries give different arms from the same nameplate ([ref. 69](references.md#refs) §5.5), so the full-winding impedance alone does not determine them | Convention |
| TM-MW-08 | Center-tap core shunt | Across leg 1, as OpenDSS places it | One open-circuit test gives an aggregate shunt only ([ref. 72](references.md#refs)) | Convention |
| TM-MW-09 | Center-tap half-winding rating | `s_rating` caps the HV coil, and `s_rating / 2` each half winding | Half the rating is available from the midpoint to each outer terminal ([ref. 67](references.md#refs) Table 7) | Agrees |

## Regulators and autotransformers

| ID | Choice | BMOPFTools | Literature | Status |
|---|---|---|---|---|
| TM-RG-01 | Type A and Type B | Type B: common winding across the regulated side; Type A: across the source side | As defined in [ref. 66](references.md#refs) §3 | Agrees |
| TM-RG-02 | Meaning of `tap_ratio` | Regulated over source voltage for Type B, source over regulated for Type A | The standard defines raise and lower by the regulated voltage ([ref. 66](references.md#refs)) | Convention |
| TM-RG-03 | Leakage with tap position | Held at its stated value at every tap (OpenDSS) | Smallest at the neutral position and varying with tap position ([ref. 66](references.md#refs) §8.5.4) | Deviation |
| TM-RG-04 | No-load shunt side | From (source) side by default for both types; `no_load_shunt` with `winding = 2` puts it on the regulated side | A Type B shunt winding sits across the regulated circuit, so its excitation is constant ([ref. 66](references.md#refs) §3) | Deviation |
| TM-RG-05 | Common winding and neutral bond | Two coils referenced to the shared terminal plus a zero-impedance bond; the through current is retained | The reduction must keep the common node and its current ([ref. 72](references.md#refs)) | Agrees |
| TM-RG-06 | Wye bank with one neutral bond | The documented layout (one unit carries the bond; the other two have no to-side neutral) solves in the OPF and in the power flow, and `ybus_passive` stamps it: a unit without a reference terminal on one side carries no bond. Its other side's reference terminal must be a perfectly grounded terminal of its own bus; one earthed only through a closed switch or another unit's bond is refused | Units in a wye bank operate independently ([ref. 69](references.md#refs) §8.2) | Agrees |
| TM-RG-07 | Open-delta bank | Two line-to-line arms; the shared phase passes straight through | As constructed in [ref. 69](references.md#refs) §8.2 | Agrees |
| TM-RG-08 | Closed-delta bank | Not expressible | Three arms with a phase shift of up to about 5° at ±10 % ([ref. 66](references.md#refs)) | Not modeled |
| TM-RG-09 | Ganged three-phase regulator | Each unit or arm has its own tap | One tap changer drives all phases ([ref. 69](references.md#refs) §8.6) | Not modeled |
| TM-RG-10 | Discrete tap steps | A free tap is continuous between its bounds | 32 steps of 0.625 % over ±10 % ([ref. 66](references.md#refs) §5.4); a continuous result needs rounding and a fixed-tap re-solve ([ref. 72](references.md#refs)) | Not modeled |
| TM-RG-11 | Regulator control (bandwidth, delay, line-drop compensation, reverse power) | None; `from_dss` drops `RegControl` with a warning | Control is a separate record from the electrical model ([ref. 72](references.md#refs)) | Not modeled |
| TM-RG-12 | Regulator rating | `s_rating` caps the through power at the source terminal | Regulator kVA is the load current times the regulation range, about a tenth of the through power ([ref. 66](references.md#refs) §3) | Convention |
| TM-RG-13 | Autotransformer with fixed ratio or tertiary | No dedicated object | Terminal-exact as coils sharing the common terminal ([ref. 72](references.md#refs)) | Not modeled |

## Ratings, limits and scope

| ID | Choice | BMOPFTools | Literature | Status |
|---|---|---|---|---|
| TM-RL-01 | Rating quantity | `s_rating` caps the coil apparent power at the actual voltage, S/n per coil; `i_max_from`/`i_max_to` give a current-based limit where wanted | Rated power with rated voltage fixes the rated current, and loading limits are in per unit of rated current ([ref. 62](references.md#refs) §3.4.6–3.4.7; [ref. 65](references.md#refs)). Below rated voltage the cap admits more than rated current | Deviation |
| TM-RL-02 | Winding that carries the cap | The from coil for Yy, Yd and center-tap units; the wye coil for Dy | Rated power is the input power ([ref. 62](references.md#refs) §5.1.1) or the output that can be delivered ([ref. 67](references.md#refs) §5.4.1) | Convention |
| TM-RL-03 | Delta current limit | `wye_delta`/`delta_wye` `i_max` limits the line current; `n_winding` DELTA `i_max` limits the coil current, √3 smaller for the same ampere value | Rated current is the line-terminal current ([ref. 62](references.md#refs) §3.4.7) | Convention |
| TM-RL-04 | Overload in a power flow | `solve_pf` reports each coil's loading against its nameplate share and does not cap it; `solve_opf` enforces it | Loading beyond nameplate is a normal operating state ([ref. 62](references.md#refs) §5.1.4; [ref. 65](references.md#refs)) | Agrees |
| TM-RL-05 | Emergency, cyclic and ambient-dependent ratings | One static rating | Normal cyclic, long-time and short-time emergency limits depend on ambient temperature and thermal time constants ([ref. 65](references.md#refs)) | Not modeled |
| TM-RL-06 | Over-excitation | No volts-per-hertz limit; only bus voltage bounds | At load factor K the voltage may not exceed 110 − 5K % of rated ([ref. 62](references.md#refs) §5.4.3) | Not modeled |
| TM-RL-07 | Impedance tolerance | Data are exact | ±7.5 % or ±10 % on the principal tapping, wider on other tappings ([ref. 62](references.md#refs) Table 1) | Not modeled |
| TM-RL-08 | Implausible impedance | `W.DOM.XFMR_LOW_IMPEDANCE` below 0.1 %; no upper bound | Minimum impedances rise from 4 % at 630 kVA to above 12.5 % above 100 MVA ([ref. 64](references.md#refs) Table 1) | Agrees |
| TM-RL-09 | Saturation, inrush, harmonics, capacitance, DC bias | Outside the steady-state fundamental-frequency model | Each needs a different model class ([ref. 72](references.md#refs), nonlinear boundaries) | Not modeled |
