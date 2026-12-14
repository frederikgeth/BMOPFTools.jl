# Staging notes

The pages in this group are a **draft staged in BMOPFTools** for the
[Task Force specification](https://distribution-system-opt.github.io/math-and-data-model-specifications/),
which has no page for inverter-based resources or control profiles yet. The
0.2.0 proposal lists both under "Other proposed equipment and controls" as
needing definitions for review. This page holds everything about the draft that
is **not** specification text. It stays behind when the pages move.

## What is proposed and what is not

Three kinds of content are local to BMOPFTools and are not proposed for the
specification. Each is marked so it can be removed mechanically:

1. this page, `staging.md`;
2. every section headed `## Implementation in BMOPFTools`, always the last
   section of a page;
3. every admonition titled `!!! note "Staging note"`.

Everything else on the two pages is proposed specification text. It names no
BMOPFTools function, Finding code or test, and does not refer to this page. A
test in `test/ibr_spec_equations_tests.jl` checks that, and evaluates every
equation of the pages on solved cases.

The proposed text covers the AC side of the device only. Deliberately left out:

- coupling to a DC network (`dc_bus` and the other `dc_*` fields), which is on
  the staged [AC/DC converters](../dc/converter.md) page;
- the minimum-power-factor operating envelope, a package policy configured
  outside the data model;
- the filter and grid-forming fields (`r_filter`, `x_filter`,
  `b_filter_shunt`, `grid_forming`, `v_ref_internal`), which the schema accepts
  and no equation uses;
- the legacy `voltage_aggregation` field;
- the curve variants `q_unit = "VAR"`, `q_ref = "VAR_AVAILABLE"`,
  `p_unit = "W"` and the fields `p_min_for_q`, `p_min_for_q_max`, which the
  schema enumerates and the builder does not implement.

## Carving the pages out

1. Copy `docs/src/spec/ibr/` (pages and `assets/`) and
   `scripts/diagrams/generate_ibr_diagrams.py`. The script imports its drawing
   primitives from `generate_transformer_diagrams.py`, so the two travel
   together.
2. Copy the field rows the pages use from the BMOPFTools references
   [Inverter-based resources](../ibr.md#Fields) and
   [Control profiles](../control-profile.md#Fields) into the pages' data-model
   sections. Each table is kept once, on the reference page, where a test
   checks it against the schema; the staging notes in the data-model sections
   list the rows.
3. Delete the three kinds of content listed above.
4. Apply the specification's spelling (the pages use this repository's
   American spelling).
5. Merge the symbols below into the Notation page and add glossary entries for
   *coil*, *positive terminal*, *reference*, *monitored voltage* and
   *control profile*.
6. Open an issue first: the pages add an element and a top-level object, which
   is a normative change under the contribution guide.

Where a page and the BMOPFTools engine disagree, that is a defect in one of
them to be resolved, not a rule that either wins.

## Relation to the published pages

- The coil power, the power box, the apparent-power circle and the current
  circle are those of the published
  [Generator](https://distribution-system-opt.github.io/math-and-data-model-specifications/stable/spec/generator/)
  page, and so is the injection sign convention. A `FOUR_LEG` device with a
  neutral and no control profile is a `WYE` generator.
- New relative to the generator: the `SINGLE_PHASE` and `THREE_LEG` coil
  arrangements, the control laws, and the DC-link balance.
- The pages separate the coil current $J$ from the terminal current $I$, as
  the staged [transformer pages](../transformers/index.md) do. The published
  generator page uses $I$ for both, which is unambiguous only for a
  star-connected device.

## Symbols introduced by this draft

| Symbol | Type | Meaning |
|:--:|---|---|
| $\textcolor{blue}{J_{r,k}}$ | complex variable | current of coil $k$ of device $r$, positive leaving the device at the coil's positive terminal |
| $\textcolor{blue}{V_{r,k}}$ | complex expression | voltage of coil $k$, positive terminal relative to reference |
| $\textcolor{blue}{I_{r,t}}$ | complex expression | current injected by device $r$ at terminal $t$ |
| $\textcolor{blue}{U^{\text{mon}}_{r,k}}$ | real expression | voltage magnitude a control law reads for coil $k$ |
| $p_k$, $q_k$ | index | positive terminal and reference of coil $k$ |
| $\textcolor{red}{\mathrm{pf}_r}$ | real parameter | signed power factor |
| $f^{\text{VV}}_r$, $f^{\text{VW}}_r$ | function | Volt-VAr and Volt-Watt functions of the device's profile |
| $\textcolor{red}{U_1},\dots,\textcolor{red}{U_6}$ | real parameter | curve breakpoints, V |
| $\textcolor{red}{q^{\text{inj}}}$, $\textcolor{red}{q^{\text{abs}}}$, $\textcolor{red}{p^{\text{high}}}$, $\textcolor{red}{p^{\text{low}}}$ | real parameter | curve values, fractions of the base |
| $\textcolor{red}{P^{\text{base}}_{r,k}}$ | real parameter | Volt-Watt base of coil $k$ |
| $\textcolor{red}{P^{\text{avail}}_{r}}$ | real parameter | available active power of the device |
| $\textcolor{red}{P^{\text{dc},\min}_{r}}$, $\textcolor{red}{P^{\text{dc},\max}_{r}}$ | real parameter | bounds on the net active power of a DC-link-coupled device |

## Open points for Task Force review

1. **`THREE_LEG` is a parametrization with a redundant mode.** Three coil
   currents describe two independent terminal currents; a common current in
   all coils is invisible at the terminals and in the total power (see
   [Properties and boundary cases](ac_model.md#6.-Properties-and-boundary-cases)).
   Per-coil bounds (`p_max`, `s_max`, `i_max`) therefore do not bound conductor
   quantities, and in an optimal power flow the split over the coils is fixed
   only by those bounds and by the per-coil prices: with unequal `cost`
   entries the redundant current changes the objective at an unchanged
   terminal operating point, and BMOPFTools prices each coil. One device price
   on the total active power would remove that. A physical three-leg converter is rated per leg
   (conductor). An alternative is two independent currents with per-conductor
   ratings. The pages record the current model and flag the limitation.
2. **`i_max` means different things per topology**: conductor currents for
   `FOUR_LEG` (with an optional neutral entry), coil currents for `THREE_LEG`,
   and one current given as one or two entries for `SINGLE_PHASE`. The
   published generator page defines `i_max` per conductor.
3. **A `FOUR_LEG` device without a neutral in its map** is earth-referenced and
   returns current through earth. The name suggests a fourth leg; the Task
   Force may prefer to require the neutral, or a separate topology value.
4. **Number of terminals of `THREE_LEG`.** The equations are written for $n$
   terminals. Two terminals give two antiparallel coils across one pair, which
   is not a meaningful device; the pages say "normally $n=3$" and BMOPFTools
   does not reject $n=2$.
5. **Control laws on `THREE_LEG`.** The proposed text defines the laws per
   coil for every topology. BMOPFTools applies the constant power factor to
   every topology but no Volt-VAr or Volt-Watt law to `THREE_LEG`.
6. **Volt-VAr is normalized by the rating** (`s_max`), so the law can conflict
   with the apparent-power rating at high active power. Standards also define
   a variant normalized by the remaining headroom, and reactive-power
   priority; the schema's `q_ref = "VAR_AVAILABLE"` is a placeholder for it and
   is not defined on the pages.
7. **Breakpoints are absolute volts.** A profile cannot be shared across
   voltage levels. A per-unit convention with a declared base would allow it.
8. **Fixed curve shapes**: exactly four Volt-VAr breakpoints with zero at the
   two middle ones, exactly two Volt-Watt breakpoints. A general list of
   $(U, \text{value})$ points would cover both, and asymmetric dead bands.
9. **Averaged monitoring is the mean of magnitudes.** Standards also use the
   positive-sequence magnitude; it is not among the six values.
10. **Power-factor sign.** Positive is absorbing while generating; the same
    equality reverses the reactive direction while absorbing active power.
    An alternative is a sign convention fixed in the reactive direction.
11. **Dividing `P_AVAILABLE` over the coils.** `p_avail` is a device total
    and the coils may be rated unequally. The pages share it in proportion
    to the coil ratings `s_max`, with equal shares when the ratings sum to
    zero; BMOPFTools uses this one rule in augmentation, the builder and
    `solution_check`. The Task Force may prefer another weighting,
    or a per-coil `p_avail`.
12. **Combinations of laws.** The proposed text allows one reactive law per
    profile and lets `volt_watt` combine with either. BMOPFTools reports
    `power_factor` with any curve as an error, and if built uses the power
    factor and drops both curves, so `power_factor` with `volt_watt` is
    allowed by the text and not implemented.
13. **Field names.** `cost` here is `energy_cost_rate` on the published
    generator page. `prime_mover` is required and affects no equation.
14. **Missing Volt-Watt base and order of `p_limits`.** The proposed text
    requires the input the profile selects and
    $0\le p^{\text{low}}\le p^{\text{high}}$. BMOPFTools reports a missing
    input as an error (`E.INT.VOLT_WATT_BASE_MISSING`) and limits outside
    $[0,1]$ or out of order as a warning (`W.INT.VOLT_WATT_PLIMITS`), but still
    builds both: a missing input is a zero base, and reversed limits give a
    rising ceiling. The upper bound $p^{\text{high}}\le1$ is not in the
    proposed text. A negative base is an error too
    (`E.INT.VOLT_WATT_BASE_NEGATIVE`): the curve caps generation, so a
    charging-only device has no meaningful Volt-Watt curtailment under this
    convention. The proposed text does not yet say so.
15. **Lossless DC link.** The default balance $\sum_kP_k=0$ has no loss term.
    A loss model (constant, or a function of the coil currents) is not
    proposed.
16. **Smoothing.** The laws are piecewise linear. BMOPFTools solves a smoothed
    version, and its power flow has no option to change the smoothing width.
    Whether a conforming implementation may smooth, and by how much, is not
    stated on the pages beyond the note in
    [Hinge form](control_profile.md#Hinge-form).
