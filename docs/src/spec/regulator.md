# Regulators

A **step-voltage regulator** is an **autotransformer**: a *series* winding and a *common*
(shunt) winding share a node, so the source (`from`) and regulated (`to`) sides are
**galvanically tied**, not isolated like a two-winding [transformer](transformer.md). It
adjusts the voltage by a tap ratio close to 1. Two objects are provided:
`single_phase_autotransformer` and the monolithic three-phase `open_delta_regulator`.
The equations are stated on the staged
[Step-voltage regulator](transformers/single_phase_autotransformer.md) and
[Open-delta regulator](transformers/open_delta_regulator.md) pages; this page
holds the fields, the ratio convention, how BMOPFTools treats absent and
degenerate values, and [the implementation](#6.-Implementation-in-BMOPFTools).
Symbols are defined in [Notation](notation.md).

![Single-phase step-voltage regulator (autotransformer): series and common windings sharing a node.](assets/autotransformer.svg)

!!! note "Two ways to conceptualize a regulator — series branch vs shunt terminal"
    A regulator admits two modeling views. **(1) As a series branch** — a two-port
    element on the feeder with a *from* (source) and a *to* (regulated) bus, power flowing
    through it exactly like a transformer. This is the natural power-systems reading for
    anyone used to galvanic (isolated) transformers, and it is what this specification
    adopts: the regulator is a branch in the network topology $\mathcal{T}^{X}$ with
    `bus_from`/`bus_to`. **(2) As a shunt element exposing an extra terminal** — because an
    autotransformer is *not* galvanically isolated, the regulated node is electrically part
    of the source bus, so one could keep a single bus, add a tapped terminal, and have the
    regulator inject a shunt current that sets that terminal's voltage.

    We use the **series** view for consistency with the [transformer](transformer.md)
    element and the galvanic-transformer intuition, while still capturing the
    non-isolation exactly: the shared bushing is tied by the galvanic bond (a
    through-branch current, see
    [Bond and terminal currents](transformers/single_phase_autotransformer.md#Bond-and-terminal-currents)), so the from and to sides
    remain one electrical node even though they sit on two buses. The shunt view is the
    same physics re-partitioned — it trades the extra bus for an extra terminal — and is
    equally valid; a reader should not mistake the two-bus series form for galvanic
    isolation.

## 1. Data model

Entries under `transformer.single_phase_autotransformer` and
`transformer.open_delta_regulator`, keyed by string ID $x$.

| Field | Type | Unit | Req. | Description |
|-------|------|:----:|:----:|-------------|
| `bus_from`, `bus_to` | string | – | ✔ | Source-side and regulated-side buses |
| `terminal_map_from`, `terminal_map_to` | string[] | – | ✔ | Arity (2,2) single-phase; (4,4) open-delta |
| `tap_ratio` | number / number[] | – | | Regulation ratio $a$, typically in $[0.9,1.1]$; default 1.0. Open-delta takes `[a1, a2]`, one per regulator (a single entry or a plain number applies to both) |
| `tap_ratio_min`, `tap_ratio_max` | number / number[] | – | | Free when `0 < min < max`; see [Continuous tap optimization](@ref transformer-tap-optimization) |
| `regulator_type` | enum | – | | ANSI `A` or `B` (default `B`; see below) |
| `connection` | enum | – | (open-delta) | Phase-pair wiring `ABBC` / `BCAC` / `CABA` |
| `r_series_from`/`_to`, `x_series_from`/`_to` | number | Ω | | Series-winding leakage |
| `g_no_load`, `b_no_load` | number | S | | No-load shunt at the `from` terminals (per regulator for open-delta) |
| `no_load_shunt` | object | – | | Explicit excitation `{winding, g, b}`; mutually exclusive with `g_no_load`/`b_no_load` |
| `s_rating` | number | VA | | Through-power rating, per regulator for open-delta |
| `i_max_from`, `i_max_to` | number[] | A | | Current limits, one entry per regulating winding |

## 2. Input symbols

| Field | Symbol | Notes |
|-------|:------:|-------|
| `tap_ratio` | $\textcolor{red}{a}$ | regulated/source ratio for Type B, source/regulated for Type A |
| `regulator_type` | — | selects $\textcolor{red}{N_{\text{eff}}}$ from $\textcolor{red}{a}$ |
| `r/x_series_*` | $\textcolor{brown}{Z^{\text{fr}}_x},\ \textcolor{brown}{Z^{\text{to}}_x}$ | series leakage |
| `g/b_no_load` | $\textcolor{brown}{Y_0}=\textcolor{red}{G_0}+\textcolor{brown}{j}\textcolor{red}{B_0}$ | no-load shunt |

The **effective from→to ratio** $\textcolor{red}{N_{\text{eff}}}$, defined by
$\textcolor{blue}{V^{\text{fr}}}=\textcolor{red}{N_{\text{eff}}}\,\textcolor{blue}{V^{\text{to}}}$
for an ideal winding, depends on the ANSI connection (which winding is the series
winding):

```math
\textcolor{red}{N_{\text{eff}}} =
\begin{cases}
1/\textcolor{red}{a} & \text{type B (standard SVR, default): } V^{\text{to}} = a\,V^{\text{fr}},\\
\textcolor{red}{a} & \text{type A (reciprocal connection): } V^{\text{to}} = V^{\text{fr}}/a.
\end{cases}
```

The regulation ratio $\textcolor{red}{a}$ is not the transformer tap
$\textcolor{red}{\tau}$ of [Transformers](transformer.md): a transformer's tap
multiplies its nominal ratio, $\textcolor{red}{N}=\textcolor{red}{N_0}\,\textcolor{red}{\tau}$,
whereas a type B regulator's ratio is $1/\textcolor{red}{a}$.

## 3. The model

The regulator model is stated in current–voltage form on two pages of the
[transformer specification draft](transformers/index.md):

- [Step-voltage regulator](transformers/single_phase_autotransformer.md):
  the regulating pair, its derivation from the series and common coils (which
  fixes $\textcolor{red}{N_{\text{eff}}}$ for types A and B), the tap-independent
  leakage referral, the galvanic bond and its terminal currents, the
  wye-connected bank, the lossless limit and the ratings;
- [Open-delta regulator](transformers/open_delta_regulator.md): the two
  line-to-line regulating pairs, the straight-through phase, why the neutral
  is not part of the bank, and the ratings.

Each regulating winding carries a coil current $\textcolor{blue}{J^{\text{fr}}_{x,k}}$
(from side) and $\textcolor{blue}{J^{\text{to}}_{x,k}}$ (to side), and the shared
bushing carries a bond current. The loss elements are two of the three in the
transformer [loss equivalent circuit](transformer.md#The-loss-equivalent-circuit):
the series leakage $\textcolor{brown}{Z^{\text{fr}}_x}+\textcolor{brown}{Z^{\text{to}}_x}$
and the no-load shunt $\textcolor{brown}{Y_0}$, which `g/b_no_load` places on the
**from** side. A regulator has no internal winding neutral, so there is no
`r/x_neutral` grounding branch.

![Regulator as modeled: a regulating pair at ratio n^eff:1 with leakage Z^fr and Z^to, the no-load shunt Y_0 across the from-side terminals, and a bond between the two q terminals, which are one bushing, carrying the current J^bond.](transformers/assets/regulator.svg)

Two differences from the [transformer circuit](transformer.md#The-loss-equivalent-circuit)
are visible. The **bond** between the two $q$ terminals: a transformer's two sides are
isolated, whereas a regulator's share one bushing, the signature of an autotransformer.
And the no-load shunt on the from side, with no $\textcolor{brown}{y_n}$ grounding
branch.

## 4. Absent, zero and degenerate values

| Case | Engine behavior | Finding |
|---|---|---|
| `tap_ratio` absent | $\textcolor{red}{a}=1$ | – |
| `tap_ratio` zero, negative or not finite | Refused by the OPF, the power flow and the passive Ybus, also when tap bounds make the tap free | `E.DOM.XFMR_TAP_INVALID` |
| Tap bounds absent, equal or invalid | See [Continuous tap optimization](@ref transformer-tap-optimization) | `I.DOM.XFMR_TAP_FIXED_AT_BOUND`, `E.DOM.XFMR_TAP_BOUNDS_INVALID` |
| `regulator_type` absent | Type B | – |
| Zero leakage and no shunt | The ideal ratio; in parallel with another ideal path validation and the OPF build refuse the case, at a fixed tap or if the range of a free tap contains the ratio the path forces | `E.INT.IDEAL_LOOP` |
| Reference terminal on one side only | No bond; the other side's reference terminal must be perfectly grounded, or the build refuses the unit | – |
| Bond between two perfectly grounded terminals, or parallel to another regulator's bond | The redundant bond carries no current; voltages and winding currents do not change | – |
| Bond in a loop with a closed switch, a zero-impedance line or an ideal transformer | Refused, since the current around the loop is undetermined; leave the neutral out of that switch or line, or give it its impedance; [`fix_case`](@ref) leaves it out where that is exact | `E.INT.IDEAL_LOOP` |
| `r/x_neutral_*` present | Refused: a regulator has no internal grounding branch | `E.DOM.XFMR_NEUTRAL_UNSUPPORTED` |
| Open-delta bank with no explicit neutral path | The downstream neutral is a separate island | `E.PROV.FLOATING_NEUTRAL` |
| `r/x_series_*` absent | Read as zero; not reported, because a regulator is modeled as a near-ideal tap changer | – |
| `s_rating` absent | No through-power cap | – |

## 5. Findings

The [Finding-code reference](../findings.md) has the full text. Besides the
transformer codes on [Transformers](transformer.md#Findings), the ones above
apply, and `W.PROV.REGULATOR_PATTERN` reports a regulator that an import
encoded as a fixed-tap transformer.

## 6. Implementation in BMOPFTools

### [Realization](@id Realisation)

Both regulator subtypes also have an exact nodal **primitive admittance**
$\textcolor{brown}{\mathbf{Y}_x}$ (`Yprim`) — the autotransformer $2\times2$ core and the
two line-to-line open-delta cores — given in closed form on the
[Transformer primitive admittance](transformer-admittance.md#6.-Regulators) page.

- The shared **regulating-winding** relation is stamped by
  [`transformer.jl:_add_regulating_winding!`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/ext/BMOPFOpfExt/transformer.jl); it stamps the
  tap-independent $\textcolor{brown}{Z_x}=\textcolor{brown}{Z^{\text{fr}}_x}+\textcolor{brown}{Z^{\text{to}}_x}$ on
  $\textcolor{blue}{J^{\text{fr}}_{x,k}}$, so a free tap stays degree-2 (the tap multiplies
  only $\textcolor{blue}{V^{\text{to}}}$).
- **`single_phase_autotransformer`** (`_add_autotransformer!`) — one winding across the
  from/to pair, the no-load shunt on the from side, and the galvanic bond (an extra
  from-side current index) tying the shared reference terminals. Getting the shared-node
  sign wrong yields negative regulator losses, so the tie is enforced explicitly.
- **`open_delta_regulator`** (`_add_open_delta_regulator!`) — two windings per the
  `connection` map, each with its own tap ratio, plus the shared-phase straight-through
  (a further through-branch current) reproducing the common-neutral model.
- **ANSI type** selects $\textcolor{red}{N_{\text{eff}}}=1/\textcolor{red}{a}$ (B, default) or
  $\textcolor{red}{a}$ (A) (`BMOPFTools._autotransformer_neff`); the tap ratio can be a
  fixed number or a free OPF variable (`tap_ratio_min`/`max`), in which case the
  variable is $\textcolor{red}{N_{\text{eff}}}$ itself.
- **Ratings and taps** follow the rules common to all transformer subtypes:
  [current ratings per subtype](@ref transformer-current-ratings) and
  [continuous tap optimization](@ref transformer-tap-optimization).

### Source map

| Element | Code location |
|---------|---------------|
| Regulating winding (shared relation) | `transformer.jl:_add_regulating_winding!` |
| `single_phase_autotransformer` | `transformer.jl:_add_autotransformer!` |
| `open_delta_regulator` | `transformer.jl:_add_open_delta_regulator!` |

!!! warning "Regulators are not in the Task Force PDF"
    Step-voltage regulators (`single_phase_autotransformer`, `open_delta_regulator`) —
    galvanically-tied autotransformers with tap optimization — are a BMOPFTools
    extension with no counterpart in the Task Force PDF, and are modeled as a distinct
    element from the isolated [transformers](transformer.md). Add them to the superseding
    spec as their own component.

## Evidence

Rows `regulator` and `regulator-tap-referral` of the
[evidence matrix](@ref validation-matrix) record the checks: the page
equations on solved points within 1e-8 relative
(`transformer_spec_equations_tests.jl`), the primitive admittance of both
types and of the open-delta bank against OpenDSS at taps 0.95 to 1.10 within
1e-6 relative, and the regulated voltage against OpenDSS
(`powerflow_comparison_tests.jl`).
