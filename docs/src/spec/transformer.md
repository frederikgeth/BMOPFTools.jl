# Transformers

A **transformer** couples two or more buses through **galvanically isolated**
windings, which share no conductor, only magnetic flux. (Step-voltage
**regulators**, whose windings *do* share a node, are described on
[Regulators](regulator.md).) Each winding configuration is a distinct
data-model object: `single_phase`, `center_tap`, `wye_delta`, `delta_wye` and
`n_winding`.

The model of every subtype is stated in current–voltage form on the
[transformer specification pages](transformers/index.md), a draft staged for
the Task Force specification. [Foundations](transformers/index.md) defines the
coils, the ideal core, the three loss elements, the tap and the ratings that
every subtype page uses. This page is the BMOPFTools reference for the
transformer group: where the subtypes are stated, the fields BMOPFTools adds,
how absent and degenerate values are treated, the Findings that check
transformer data, and how the OPF realizes the model, including the parts that
are common to all subtypes (tap optimization, current ratings, the nameplate
cap and zero-impedance units). Symbols are defined in [Notation](notation.md).

The published specification has a [Transformers page](https://distribution-system-opt.github.io/math-and-data-model-specifications/stable/spec/transformer/)
with the idealized winding pair and the series leakage only.

!!! note "What a “winding” counts — ports, not physical coils"
    In the literature and in tools, a **winding** (and an *n-winding* transformer)
    usually counts the number of **buses / voltage levels the transformer connects** —
    its *ports* — not the number of physical coils. For a *single-phase* transformer the
    two coincide: a two-winding single-phase unit has two coils and two ports. For a
    *three-phase* transformer they do **not**: a three-phase two-winding transformer has
    **six** physical coils (three per side) yet is still called "two-winding". Throughout
    this page "winding" means a **port** — one bus connection at one voltage
    level — and each winding comprises `n_phase` physical coils. The `n_winding` object's
    `windings` array lists these ports (each with its own `bus`), so `n` is the number of
    buses, and per phase there are `n` coils on the shared core.

## Subtypes

Each subtype page has the full field table (its §1), the equations (§4), the
ratings (§5) and a final *Implementation in BMOPFTools* section with what the
OPF builder adds.

| Subtype | Page | Coils |
|---|---|---|
| all | [Foundations](transformers/index.md) | coils, ideal core, loss elements, tap, ratings |
| `single_phase` | [Single-phase](transformers/single_phase.md) | one pair per phase |
| `center_tap` | [Center-tap](transformers/center_tap.md) | one HV coil, two LV half-windings |
| `wye_delta` | [Wye–delta](transformers/wye_delta.md) | three legs, wye from, delta to |
| `delta_wye` | [Delta–wye](transformers/delta_wye.md) | three legs, delta from, wye to |
| `n_winding` | [n-winding](transformers/n_winding.md) | $n$ coils per leg, wye or delta |
| `single_phase_autotransformer`, `open_delta_regulator` | [Regulators](regulator.md) | regulating pairs with a galvanic bond |
| banks built from the subtypes | [Banks and composed connections](transformers/compositions.md) | delta–delta, open wye–open delta, three-winding, zig-zag |
| all | [Lossless and degenerate cases](transformers/edge_cases.md) | zero loss elements, absent versus zero, well-posedness |

The [staging notes](transformers/staging.md) say what the draft proposes for
the specification and which points need a Task Force decision.

### Loss components

Three loss elements dress the ideal core of every subtype: a **series
leakage** on each coil, a **no-load (magnetizing) shunt** across the coils of
one winding, and an optional **neutral grounding** branch from a wye neutral
to earth. They are defined in
[Foundations §4](transformers/index.md#4.-Loss-elements), which also gives the
power balance, and placed per subtype in §4 of each subtype page. The
specification models the series leakage only; the other two are BMOPFTools
extensions (see [below](#BMOPFTools-extensions-to-the-specification)).

### The loss equivalent circuit

The picture below is the two-winding (single-phase) unit. The other subtypes
re-arrange the same three elements:

![Loss equivalent circuit of a winding pair: series leakage Z^fr and Z^to on the two coils of an ideal N:1 pair, the no-load shunt Y_0 across the to-side terminals, and optional neutral grounding y_n on either side (dashed). A bracket spans the two leakages, whose referred sum is the short-circuit impedance Z_sc = Z^fr + N^2 Z^to at the nominal tap.](transformers/assets/loss_pair.svg)

- `center_tap` has an HV arm and one arm per LV half-winding, with the no-load
  shunt on leg 1 ([Center-tap](transformers/center_tap.md)):

  ![Center-tap equivalent circuit: one HV coil with leakage Z_1 and two LV half-windings with leakages Z_2 and Z_3, the second dotted at the center tap, and the no-load shunt Y_0 across leg 1's terminals.](transformers/assets/center_tap.svg)

- `wye_delta` and `delta_wye` wrap the pair in a wye–delta connection with the
  $\sqrt3$ in the effective ratio ([Wye–delta](transformers/wye_delta.md)); one
  leg of a wye–delta unit:

  ![Per-leg equivalent circuit of a wye–delta unit: the wye coil with leakage Z^w, the delta coil with leakage 3Z^d at ratio 1:n^eff, and the no-load shunt Y_0/3 across the delta coil's terminals k and k⁺, the next phase.](transformers/assets/yd_leg.svg)

- `n_winding` places $n$ windings on one core
  ([n-winding](transformers/n_winding.md)):

  ![Three-winding transformer: three windings on one shared magnetic core, each on its own bus, coupled by the common flux Φ; winding k has N_k turns, voltage V_k and current I_k into the winding.](transformers/assets/nwinding_core.svg)

  Its leakage is the short-circuit matrix
  $\textcolor{brown}{\mathbf{Z}_B}$ referred to winding 1, built from the
  pairwise reactances `x_sc`. A star of per-winding arms exists only when every
  pair satisfies $x_{\text{sc}}[i,j]=X_i+X_j$, which three windings always do
  and four or more generally do not:

  ![Leakage star referred to winding 1: one arm Z_k per winding meeting at the common node e, with the referred coil voltages V^r_k at the arm ends; a pair's short-circuit reactance is the sum of its two arms, x_ab = x_a + x_b, for star-realizable sets only.](transformers/assets/nwinding_star.svg)

!!! note "The per-winding leakage split is under-determined by a short-circuit test"
    A standard short-circuit test yields only the *sum* of the two winding
    leakages referred to one side. Splitting it into `r/x_series_from` and
    `r/x_series_to` requires an extra convention (OpenDSS splits per its
    winding definitions; a common default is to put it all on one winding,
    the Γ model). The data model exposes both fields so the convention is
    explicit rather than assumed.

## BMOPFTools extensions to the specification

The specification builds every transformer from an idealized winding pair plus a
series leakage impedance only. BMOPFTools adds:

- a **no-load (magnetizing) shunt** and **internal neutral grounding**, which with the
  series leakage form the three [loss components](#Loss-components);
- a **tap**, fixed or free (a continuous OPF variable);
- **per-winding leakage on both windings of `wye_delta`/`delta_wye`**, where the
  specification lumps a single `r_series`/`x_series` on the wye winding;
- the general **`n_winding`** subtype.

### Extension fields

| Field | Type | Unit | Description |
|-------|------|:----:|-------------|
| `r_series_from`, `x_series_from`, `r_series_to`, `x_series_to` | number | Ω | Per-winding series leakage, accepted for `wye_delta`/`delta_wye` as well. The specification's lumped `r_series`/`x_series` is migrated onto the wye winding (`r/x_series_from` for `wye_delta`, `r/x_series_to` for `delta_wye`) with the delta winding set to zero; supplying both forms for the same component is an error. |
| `g_no_load`, `b_no_load` | number | S | Legacy excitation on winding 2: bank total for single-phase/Yd/Dy, per coil for n-winding, entire first secondary half-winding for center-tap |
| `no_load_shunt` | object | S | Explicit `{winding, g, b}`, per coil of the selected winding; exclusive with the legacy fields |
| `r_neutral_from`/`_to`, `x_neutral_from`/`_to` | number | Ω | Winding-neutral grounding impedance (OpenDSS `rneut`/`xneut`); absent is no branch, an explicit zero is a solid ground |
| `tap`, `tap_min`, `tap_max` | number | – | From-side tap multiplier $\textcolor{red}{\tau_x}$, with $\textcolor{red}{N}=\textcolor{red}{N_0}\textcolor{red}{\tau_x}$; free when `0 < tap_min < tap_max` (see [Continuous tap optimization](@ref transformer-tap-optimization)) |

The `n_winding` object carries a `windings` array (each with `bus`, `terminal_map`,
`v_nom`, `configuration`, `r_winding`, optional `delta_roll`, `i_max`, `s_max`) and
pairwise short-circuit reactances `x_sc` keyed `"i_j"`.

`r_winding` is an ohmic resistance at the winding's own coil voltage;
`x_sc` is in ohms referred to winding 1's coil voltage. A wye coil voltage is
line-to-neutral and a delta coil voltage is line-to-line. The engine consumes
these ohmic values directly, without using per-winding `s_rating` to rebase
them. That rating is retained metadata; explicit `s_max`/`i_max` fields declare
supported winding limits.

!!! note "Unequal winding kVAs in DSS intake"
    `from_dss` reconstructs multi-winding resistance from the source IR's `%R`,
    coil voltage, phase count, and winding-1 power base. PowerIO alone uses each
    winding's own rating, which disagrees with the independent OpenDSS primitive
    for the unequal-rating fixture. The package records changed values and source
    bases in `_meta.powerio_intake_repairs`. Smaller, equal, and larger
    winding-rating cases are regression-tested; ordinary BMOPF JSON resistances
    remain physical ohms and are not rebased.

## Absent, zero and degenerate values

[Lossless and degenerate cases](transformers/edge_cases.md) states the rules;
the table summarizes what the engine does.

| Case | Engine behavior | Finding |
|---|---|---|
| No leakage reactance field on a two-bus isolating subtype | Read as zero: ideal coupling, as for explicit zero leakage | `W.DOM.XFMR_LEAKAGE_ABSENT` |
| No series resistance field on a `single_phase`, `wye_delta` or `delta_wye` unit; an unstated arm resistance on a `center_tap` unit; no `r_winding` on an `n_winding` winding | Read as zero: no copper loss, as for an explicit zero | `W.DOM.XFMR_RESISTANCE_ABSENT` |
| Resistance (or reactance) on one side only of a `single_phase`, `wye_delta` or `delta_wye` unit | The other side is zero: all of it sits on the stated side | – |
| Resistance on some arms only of a `center_tap` unit | The other arms are zero, except that leg 2 takes the leg-1 value (see [Center-tap](transformers/center_tap.md)) | `W.DOM.XFMR_RESISTANCE_ABSENT` |
| Series resistance explicitly zero | Lossless winding, built as given | – |
| All leakage zero | Ideal coupling: the voltage rows become exact ratios; no admittance is inverted (see [Zero-impedance transformers](#Zero-impedance-(ideal)-transformers)) | `I.DOM.XFMR_IDEAL` |
| An ideal row implied by other ideal elements or fixed voltages | The OPF build refuses the case | `E.INT.IDEAL_LOOP` |
| Very small nonzero leakage | Built as given | `W.DOM.XFMR_LOW_IMPEDANCE` |
| `r/x_neutral_*` absent | No grounding branch | – |
| `r/x_neutral_*` explicitly zero | The return terminal is perfectly grounded | – |
| `r/x_neutral_*` present on a regulator or an `n_winding` unit (also `windings[k].r/x_neutral`), zero included | Refused by validation, the OPF build and the passive Ybus | `E.DOM.XFMR_NEUTRAL_UNSUPPORTED` |
| `r/x_neutral_*` nonzero on the delta side of `wye_delta`/`delta_wye`, or on a `single_phase`, `wye_delta` or `delta_wye` side whose terminal map has no shared neutral | Refused by validation, the OPF build and the passive Ybus | `E.DOM.XFMR_NEUTRAL_UNSUPPORTED` |
| `r/x_neutral_*` explicitly zero on such a side | Accepted: its coils already return to ground | – |
| `g/b_no_load` and `no_load_shunt` both present | Invalid | – |
| Stored `tap` zero, negative or not finite | Refused by the OPF, the power flow and the passive Ybus, also when tap bounds make the tap free | `E.DOM.XFMR_TAP_INVALID` |
| Tap bounds absent, equal or invalid | See [Continuous tap optimization](@ref transformer-tap-optimization) | `I.DOM.XFMR_TAP_FIXED_AT_BOUND`, `E.DOM.XFMR_TAP_BOUNDS_INVALID` |
| A tap field on an `n_winding` unit | Refused at build | – |
| `s_rating` absent on a two-bus subtype | No nameplate cap | `E.COMP.MISSING_REQUIRED` |
| `s_rating` zero or negative | Refused by the OPF and power-flow build | – |
| No finite `i_max` or `s_max` on an `n_winding` winding | That winding is not limited | `W.OPS.XFMR_UNCONSTRAINED` |
| Leakage reactance matrix with a negative eigenvalue (`center_tap`, `n_winding`) | Built as given | `W.DOM.XFMR_X_NOT_PSD` |
| `v_nom_from` or `v_nom_to` not positive | The ratio is undefined; the OPF cannot be built | `E.DOM.XFMR_VREF_INVALID` |
| `v_nom_from` or `v_nom_to` absent (except on a regulator, whose ratio is its `tap_ratio`), or `v_nom` absent on an `n_winding` winding | Refused by the OPF build and the passive Ybus: the ratio has no default | `E.COMP.MISSING_REQUIRED` |
| `x_sc` absent, or without exactly one finite entry per winding pair, on an `n_winding` unit | Refused by the OPF build and the passive Ybus: an ideal coupling is an explicit 0 | `E.COMP.MISSING_REQUIRED` for a missing pair |
| `delta_roll` other than the integer +1 or -1 on a three-phase `DELTA` winding | Refused by the OPF build and the passive Ybus | – |

## Findings

The [Finding-code reference](../findings.md) has the full text. The codes that
check transformer data and the transformer model are:

| Code | Severity | Condition |
|---|---|---|
| `E.DOM.XFMR_VREF_INVALID` | E | Nonpositive nominal voltage |
| `E.DOM.XFMR_NEUTRAL_UNSUPPORTED` | E | Neutral grounding impedance where no neutral can be grounded |
| `E.DOM.XFMR_TAP_BOUNDS_INVALID`, `I.DOM.XFMR_TAP_FIXED_AT_BOUND` | E, I | Tap bounds that are not a valid range, or equal bounds |
| `I.DOM.XFMR_FREE_TAP_NO_CUSTOMERS` | I | A free tap on a unit that feeds no load, generator or IBR |
| `I.DOM.XFMR_IDEAL`, `W.DOM.XFMR_LOW_IMPEDANCE`, `W.DOM.XFMR_LEAKAGE_ABSENT` | I, W, W | Zero, very small or absent leakage |
| `W.DOM.XFMR_RESISTANCE_ABSENT` | W | Series or winding resistance not stated |
| `W.DOM.XFMR_X_NONINDUCTIVE`, `W.DOM.XFMR_X_NOT_PSD` | W | Negative reactance, or a leakage reactance matrix that is not positive semidefinite |
| `W.DOM.XFMR_RATIO_OOB`, `W.DOM.XFMR_REVERSED`, `W.DOM.XFMR_STEP_UP`, `W.VOLT.XFMR_RATIO` | W | Ratio or orientation inconsistent with the network |
| `W.SPEC.XFMR_TMAP_ARITY` | W | Terminal-map length differs from the subtype's arity |
| `W.MIGRATE.XFMR_SERIES_FIELDS` | W | Lumped Yd/Dy leakage moved onto the wye winding |
| `E.INT.IDEAL_LOOP` | E | Ideal transformer rows in a loop with other ideal elements |
| `W.INT.UNDETERMINED_WINDING_NODE` | W | Terminals that only windings and shunts reach |
| `E.PROV.FLOATING_NEUTRAL` | E | Downstream neutral of an open-delta bank with no path to ground |
| `W.OPS.XFMR_UNCONSTRAINED`, `W.OPS.XFMR_OVERLOADED` | W | `n_winding` winding without a cap; estimated load above the rating |
| `E.SOL.THERMAL_VIOLATION` | E | Solved coil current or apparent power above its limit |

## Implementation in BMOPFTools

### [Realization](@id Realisation)

The OPF realizes the eliminated equations of each subtype page in rectangular
coordinates, one real and one imaginary row per complex equality, with
explicit current variables $\textcolor{blue}{J^{\sigma}_{x,k}}$ (`cr_xf`,
`ci_xf`) and, for `n_winding`, $\textcolor{blue}{J_{x,c}}$ (`cr_nw`, `ci_nw`);
see [Symbols and the OPF's variables](@ref notation-code-map). Each subtype
page's *Implementation in BMOPFTools* section says which form its builder
stamps and what it adds. The parts common to all subtypes:

- **Builders.** [`transformer.jl`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/ext/BMOPFOpfExt/transformer.jl)
  dispatches by subtype in `_add_transformer_constraints!`; `n_winding` is the
  independent builder in `nwinding.jl`. The constraints are linear in the
  voltage and current variables at a fixed tap, and bilinear when the tap is
  free.
- **Neutral grounding** (`r/x_neutral_*`) is a KCL current at the winding's
  return terminal for the `single_phase`, `center_tap`, `wye_delta` and
  `delta_wye` builders. A finite value is a branch to earth; an explicit zero
  is a solid ground, built as a perfectly grounded terminal rather than an
  infinite admittance; an absent value is no branch. A nonzero value on a side
  that has no neutral (the delta side, or a map without a shared neutral
  terminal) is refused, and a zero there is accepted. The `n_winding` and
  regulator subtypes have no such branch, and any `r/x_neutral` field there,
  zero included, is refused. Validation
  (`E.DOM.XFMR_NEUTRAL_UNSUPPORTED`), the OPF build and the admittance builders
  apply the same rule.
- **No-load shunt.** `g/b_no_load` is an extra KCL current at the excited
  winding's terminals in every builder. An explicit `no_load_shunt` record is
  converted at parse time into a winding-connected [`shunt`](shunt.md); its
  source values are kept in `_meta["explicit_transformer_core_shunts"]`. It is
  then outside every transformer current variable and rating.
- **Primitive admittance.** Each subtype also has a nodal admittance block
  (`Yprim`), given in closed form on
  [Transformer primitive admittance](transformer-admittance.md); a regression
  test compares it with the OPF's current variables at solved points.
- **Per-unit scaling.** With winding-local power bases
  (`OpfScaling(...; power_bases=...)`), the current rows of a subtype whose
  sides sit in zones with different power bases carry the ratio of the two
  bases; each subtype page's implementation section gives the factor, and
  [Zone current bases](@ref scaling-zone-bases) derives it. A
  regulator's two buses share copper and so one power base: its factor is one.
  The ratings are converted into each side's working current units before they are
  stamped.

### [Continuous tap optimization](@id transformer-tap-optimization)

A tap can be a **continuous decision variable** instead of a constant, so the
OPF chooses OLTC and regulator settings to reduce losses and hold voltages in
band. The bounds make it a decision:

| Subtype | Tap field | Free when |
|---|---|---|
| `single_phase`, `center_tap`, `delta_wye`, `wye_delta` | `tap`, the multiplier $\tau_x$ on $\textcolor{red}{N_0}$ | `0 < tap_min < tap_max` |
| `single_phase_autotransformer` | `tap_ratio`, the regulation ratio $a_x$ | `0 < tap_ratio_min < tap_ratio_max` |
| `open_delta_regulator` | `tap_ratio`, one $a_{x,m}$ per regulator | `0 < tap_ratio_min < tap_ratio_max` per regulator |

The bound rule:

- **No bounds:** the tap is fixed at `tap` (`tap_ratio`).
- **Both bounds, positive and ordered:** the tap is free. An out-of-range `tap`
  is clamped into the bounds as the start point.
- **Equal bounds:** the tap is fixed at that value, even when the stored `tap`
  differs; validation notes this as `I.DOM.XFMR_TAP_FIXED_AT_BOUND`.
- **Anything else** (one bound only, inverted bounds, a bound ≤ 0, a
  non-finite bound): the OPF build refuses the case, and validation reports
  `E.DOM.XFMR_TAP_BOUNDS_INVALID` first.
- **Open-delta:** `tap_ratio`, `tap_ratio_min` and `tap_ratio_max` each take
  `[a1, a2]`, one entry per regulator; a single entry or a scalar applies to
  both.

A free tap adds **one variable per tap**, `tap` in the variable dictionary,
equal to the effective from→to ratio coefficient: $N = \textcolor{red}{N_0}\tau_x$
for `single_phase` and `center_tap`, $n^{\text{eff}}$ for `wye_delta`,
`delta_wye` and the regulators. A free `wye_delta`/`delta_wye` tap adds a
second variable, the reciprocal $1/n^{\text{eff}}$ (`inv_neff`), pinned by
$n^{\text{eff}}\cdot(1/n^{\text{eff}})=1$. Each subtype writes its leakage drop
so that every product stays quadratic in the tap, voltage and current variables
([Foundations §5](transformers/index.md#5.-Tap)), and the rows remain in the
same smooth NLP class:

- `single_phase`: on the untapped (to-side) current, with the to-referred,
  tap-independent leakage;
- `center_tap`: on the tapped HV current, with $N I_s$ replaced by the
  ampere-turn balance $I_2 - J_1$ in the HV-arm term;
- `wye_delta`: on the tapped wye coil current, with an effective impedance
  linear in $1/n^{\text{eff}}$, the `inv_neff` variable;
- `delta_wye`: on the untapped wye coil current, with an effective impedance
  linear in $n^{\text{eff}}$ (`inv_neff` is created but not needed);
- the regulators: on the from-side current, with the tap-independent
  source-referred leakage, so $n^{\text{eff}}$ multiplies only the to-side
  voltage and the from-side current.

At the nominal tap the rows are identical to the fixed-tap rows. The
tap-scaled referrals are compared with OpenDSS's turns-scaled `Yprim` across
the schema's tap band (see
[Circuit equations & external comparisons](../verification/circuit_equations.md)).
`n_winding` units have no tap.

The solved tap is reported in the [result dictionary](../results.md) as
`tap`/`tap_ratio` with a `tap_binding` flag. The
[tap-optimization tutorial](@ref tap-optimisation) works a regulator case.

### [Current ratings per subtype](@id transformer-current-ratings)

Each subtype page's §5 states its engineering bounds. The table below says what
each `i_max` entry caps in the OPF and whether a Cartesian box is added. A box
is added only for a finite positive cap on the represented variable; the
magnitude row stays in place. Existing tighter component bounds are kept.
Absent or `+Inf` caps add neither row nor box; zero caps use component
equalities without fixed-variable bounds; negative, `NaN` or `-Inf` caps are
rejected. Ratings are converted into the side's working current units before
either constraint is stamped. An `i_max_from` or `i_max_to` vector with fewer
entries than the side's rated quantities caps only the leading ones and leaves
the rest unrated; validation reports a vector shorter than its terminal map as
`W.PROV.I_MAX_INCOMPLETE_XFMR`.

| Subtype / side | Rated quantity and index | Cartesian box |
|:--|:--|:--|
| `single_phase`, from | `i_max_from[k]`: the from coil current $\textcolor{blue}{J^{\text{fr}}_{x,k}}$ of coil pair $k$ | Yes |
| `single_phase`, to | `i_max_to[k]`: the to-side terminal current of pair $k$, coil current plus `g/b_no_load` excitation | Only without that excitation; otherwise the cap is on an expression |
| `center_tap`, from | `i_max_from[1:2]`: HV phase and its mirrored return, the same physical current | Yes, for each supplied entry |
| `center_tap`, to | `i_max_to[1:3]`: LV leg 1, center tap, LV leg 2; terminal currents including `g/b_no_load` excitation | Yes, in both stamps |
| `wye_delta` / `delta_wye`, wye side | Indexed by terminal-map position: the wye coil current and, when present, the summed neutral return | Yes |
| `wye_delta` / `delta_wye`, delta side | Indexed by terminal-map position: the delta **line** current, not a delta coil current | Yes |
| `single_phase_autotransformer`, from | `i_max_from[1]`: from phase terminal current, excitation included | Only without `g/b_no_load` excitation |
| `single_phase_autotransformer`, to | `i_max_to[1]`: the to coil current | Yes |
| `open_delta_regulator`, both | `i_max_from[m]`, `i_max_to[m]`, $m=1,2$: the coil currents of the two regulators selected by `connection` | Yes |
| `n_winding`, each winding | scalar `windings[k].i_max`: each coil current $\textcolor{blue}{J_{x,c}}$, a wye phase coil or a delta phase-pair coil | Yes |

For `single_phase`, the index enumerates coil pairs rather than map terminals:
a return terminal does not acquire a separate rating from a trailing array
entry. Regulator bonds and the open-delta straight-through current have no
rating, so trailing entries do not cap them. An `n_winding` neutral return is
a sum, without an independently rated neutral variable. The center-tap HV
return is constrained to minus the phase current: either supplied cap
restricts that physical current, and a missing entry does not create a second
row or box.

The Yd/Dy and open-delta `g/b_no_load` excitation is added separately in KCL
and is outside their coil-current ratings. Neutral-to-earth branches are
outside every winding-current rating. An explicit `no_load_shunt` becomes a
`shunt` object, also outside these variables and caps, even when its reporting
ledger associates it with a transformer. Equivalent bus voltages and source
powers therefore do not imply identical rated currents for legacy and explicit
shunts.

**Center-tap:** the eliminated-form stamp (free tap, a zero arm, or a singular
star) uses the same terminal-current variables as the fixed primitive stamp
(see [Center-tap: implementation](transformers/center_tap.md#Implementation-in-BMOPFTools)),
so both HV ratings and the half-winding caps are enforced identically in both
stamps. No other rating is inferred from nameplates, voltages or turns ratios.

### Nameplate cap

For the two-bus subtypes the OPF enforces `s_rating` as an apparent-power cap
on the coils of one winding, $|\textcolor{blue}{V_{x,c}}\textcolor{blue}{J_{x,c}}^{*}|\le\textcolor{red}{S^{\max}_x}/\textcolor{red}{n_x}$
([Foundations §6](transformers/index.md#6.-Ratings)). Which winding is capped,
the per-coil share, how [`solve_pf`](@ref) reports loading instead of capping
it, and the `n_winding` per-winding `s_max` are on
[Nameplate rating as a loading cap](@ref transformer-nameplate-cap).

### Zero-impedance (ideal) transformers

Every subtype is stamped as voltage and current **equalities** in impedance
form, never as a nodal admittance $\textcolor{brown}{\mathbf{Y}}=\textcolor{brown}{\mathbf{Z}}^{-1}$,
so zero winding resistance and zero leakage reactance are admissible for all
subtypes. The voltage rows then become the ideal ratios of each subtype page's
lossless limit, with no inversion and no singularity. Whether the network that
contains an ideal unit is well posed is a separate question, answered on
[Lossless and degenerate cases](transformers/edge_cases.md).

The admittance exports (`transformer_yprim`, `nwinding_yprim`) and the network
assemblies `ybus_passive` and `ybus_linearized` invert the leakage, so they
refuse a leakage at or below their cutoff. Use `ybus_augmented` for the
bordered representation, or `shunt_only=true` to inspect the no-load part
alone.

### Source map

| Subtype | Code location |
|---------|---------------|
| Dispatch, native-record checks | `transformer.jl:_add_transformer_constraints!`, `_validate_native_transformers` |
| Tap variables | `variables.jl:_add_tap_variables!` |
| `single_phase` | `transformer.jl:_add_yy_transformer!` |
| `center_tap` (primitive / eliminated form) | `transformer.jl:_add_center_tap_transformer!` |
| `wye_delta` / `delta_wye` | `transformer.jl:_add_yd_transformer!` |
| Regulators | `transformer.jl:_add_autotransformer!`, `_add_open_delta_regulator!`, `_add_regulating_winding!` |
| `n_winding` | `nwinding.jl:_add_nwinding_constraints!` |
| Neutral-grounding rule | `src/BMOPFTools.jl:_check_xfmr_neutral_grounding`, `_xfmr_neutral_grounding` |

## Evidence

Rows `transformer_two_winding`, `transformer_center_tap`,
`transformer_n_winding`, `regulator` and `regulator-tap-referral` of the
[evidence matrix](@ref validation-matrix) record the checks:

- **Equations.** Every equation on the subtype pages, evaluated on solved
  power-flow points with leakage, excitation and tap varied and at the lossless
  limits, within 1e-8 relative to the winding voltage and 1e-7 relative to the
  load current for current balance (`transformer_spec_equations_tests.jl`).
- **OpenDSS primitive.** The primitive admittance of `single_phase`,
  `center_tap`, `wye_delta` and `delta_wye` units at three taps, with and
  without excitation, within 1e-11 relative (`transformer_opendss_tests.jl`);
  the regulators at taps 0.95 to 1.10, within 1e-6 relative
  (`powerflow_comparison_tests.jl`).
- **OpenDSS power flow.** Complex node voltages of transformer and regulator
  decks within 0.01 V or 2e-4 relative, whichever is larger
  (`powerflow_comparison_tests.jl`), and of imported decks with off-nominal
  taps and unequal center-tap legs within 2e-5 V or 1e-7 relative
  (`transformer_opendss_tests.jl`).

## Reconciliation notes

!!! warning "n-winding and loss detail beyond the specification"
    The general `n_winding` transformer, the no-load magnetizing shunt
    (`g/b_no_load`, `no_load_shunt`), internal neutral grounding (`r/x_neutral_*`),
    taps, and split Yd/Dy leakage are BMOPFTools extensions; the specification lists
    the shunt, neutral grounding, and tap-changing as not yet modeled.

!!! note "Center-tap neutral grounding"
    `single_phase` and `center_tap` share the `single_phase_or_center_tap_transformer`
    schema, which exposes `r/x_neutral_from`/`_to`. **Both builders honor them**: an
    internal $\textcolor{brown}{y^{\text{n}}_{x}}=1/(\textcolor{red}{R^{\text{n}}_x}+\textcolor{brown}{j}\textcolor{red}{X^{\text{n}}_x})$
    grounding branch — `*_from` grounds the HV neutral, `*_to` grounds the center-tap
    neutral. This is accepted for OpenDSS compatibility. The same grounding can be
    expressed as an explicit external [`shunt`](shunt.md) object, which an OPF test
    verifies gives identical bus voltages; the specification treats neutral grounding
    as external to the transformer.

## See also

- [Transformer models](../transformer_models.md): which subtype to use, field
  meanings, conventions and approximations.
- [From test report to transformer model](../tutorial_transformer_tests.md):
  turning test reports into the fields.
- [Transformer primitive admittance](transformer-admittance.md): the `Yprim`
  matrices.
- [Regulators](regulator.md): the galvanically tied subtypes.
- [Current vs. apparent-power limits](../opf.md#Current-vs-apparent-power-limits).
