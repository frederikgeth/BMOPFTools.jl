# Regulators

A **step-voltage regulator** is an **autotransformer**: a *series* winding and a *common*
(shunt) winding share a node, so the source (`from`) and regulated (`to`) sides are
**galvanically tied**, not isolated like a two-winding [transformer](transformer.md). It
adjusts the voltage by a tap ratio close to 1. Two objects are provided:
`single_phase_autotransformer` and the monolithic three-phase `open_delta_regulator`.
Parts 1–5 state the foundational model; [part 6](#6.-Implementation-in-BMOPFTools) records
the realization. Symbols are defined in [Notation](notation.md).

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
    through-branch current, [§4](#4.-Equality-constraints)), so the from and to sides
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
| `tap_ratio` | number / number[] | – | | Regulation ratio $a$, typically in $[0.9,1.1]$; default 1.0. Open-delta takes `[a1, a2]`, one per regulator (a single entry applies to both) |
| `tap_ratio_min`, `tap_ratio_max` | number / number[] | – | | Give both or neither. The tap is a free OPF variable when `0 < min < max`, and fixed at the bound when `min == max`; other pairs are refused (`E.DOM.XFMR_TAP_BOUNDS_INVALID`). Open-delta takes one entry per regulator, and a single entry or a scalar applies to both. Without bounds the tap is fixed at `tap_ratio` |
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
multiplies its ratio, $\textcolor{red}{N}_{\text{eff}}=\textcolor{red}{N}\,\tau$,
whereas a type B regulator's ratio is $1/\textcolor{red}{a}$.

## 3. Variables

Each regulating winding carries a coil current $\textcolor{blue}{J^{\text{fr}}_{x,k}}$
(from side) and $\textcolor{blue}{J^{\text{to}}_{x,k}}$ (to side). Because the sides are
galvanically tied, the shared bushing also carries a **bond current** (a through-branch
current variable) — one per shared node. When the tap is free, $\textcolor{red}{N_{\text{eff}}}$
becomes a decision variable.

## 4. Equality constraints

### Regulating winding

Across one winding spanning terminal pair $(p,q)$ on each side, the voltage and
ampere-turn relations have the **same form** as the isolated single-phase transformer,
with the combined leakage $\textcolor{brown}{Z_x}=\textcolor{brown}{Z^{\text{fr}}_x}+\textcolor{brown}{Z^{\text{to}}_x}$, independent of the tap:

```math
\textcolor{blue}{V^{\text{fr}}_{x,k}} - \textcolor{red}{N_{\text{eff}}}\,\textcolor{blue}{V^{\text{to}}_{x,k}} = \textcolor{brown}{Z_x}\,\textcolor{blue}{J^{\text{fr}}_{x,k}},
\qquad
\textcolor{red}{N_{\text{eff}}}\,\textcolor{blue}{J^{\text{fr}}_{x,k}} + \textcolor{blue}{J^{\text{to}}_{x,k}} = 0,
```

where $\textcolor{blue}{V^{\sigma}_{x,k}}$ is phase-to-neutral (single-phase L-N) or
line-to-line (open-delta, and single-phase L-L). A lossless ideal regulator collapses to
$\textcolor{blue}{V^{\text{to}}}=\textcolor{red}{N_{\text{eff}}}^{-1}\textcolor{blue}{V^{\text{fr}}}$.

The referral follows OpenDSS's convention: each winding's per-unit leakage is constant on that winding's tapped voltage base. A regulator's two-winding equivalent carries its tap on the regulated winding, tap $a$ for Type B ($N_\text{eff}=1/a$) and tap $1/a$ for Type A ($N_\text{eff}=a$). Either way the regulated winding's base voltage is its nominal voltage divided by $N_\text{eff}$, so its leakage is $Z^\text{to}/N_\text{eff}^2$ in ohms and $Z^\text{to}$ referred to the source side, where $Z^\text{fr}$ and $Z^\text{to}$ are the ohms at the nominal ratio. The source-referred series impedance $Z^\text{fr}+Z^\text{to}$ is therefore the same at every tap. This is a convention, adopted for parity with OpenDSS because per-tap impedance data are rarely available. A physical regulator's impedance is smallest at the neutral position and varies with tap position, usually by unpublished amounts; this model holds the source-referred leakage at its stated value. OpenDSS's physical series/common-winding (autotransformer) representation models that variation; this model does not claim to match it. The primitive agrees with OpenDSS's two-winding equivalent, Type B and Type A, at taps 0.95 to 1.10.

The loss elements are two of the three in the transformer
[loss equivalent circuit](transformer.md#The-loss-equivalent-circuit): the **series
leakage** $\textcolor{brown}{Z_x}=\textcolor{brown}{Z^{\text{fr}}_x}+\textcolor{brown}{Z^{\text{to}}_x}$
(from `r/x_series_from`, `r/x_series_to`) and the **no-load shunt**
$\textcolor{brown}{Y_0}=\textcolor{red}{G_0}+\textcolor{brown}{j}\textcolor{red}{B_0}$
(from `g_no_load`, `b_no_load`). Unlike a transformer's, a regulator's
`g/b_no_load` shunt sits on the **from** side, where OpenDSS's two-winding
equivalent places it on winding 2; an explicit `no_load_shunt` with
`winding = 2` gives the OpenDSS placement. The regulator also exposes no internal winding
neutral, so there is no `r/x_neutral` grounding branch.

![Regulator as modeled: a regulating pair at ratio n^eff:1 with leakage Z^fr and Z^to, the no-load shunt Y_0 across the from-side terminals, and a bond between the two q terminals, which are one bushing, carrying the current J^bond.](transformers/assets/regulator.svg)

Two differences from the [transformer circuit](transformer.md#The-loss-equivalent-circuit)
are visible. The **bond** between the two $q$ terminals: a transformer's two sides are
isolated, whereas a regulator's share one bushing, the signature of an autotransformer.
And the no-load shunt on the from side, with no $\textcolor{brown}{y_n}$ grounding
branch.

### The galvanic tie (what makes it a regulator)

The departure from the isolated model is at the **shared node**. The series and common
windings share a bushing — the neutral for an L-N regulator, or the common phase for an
open-delta bank — so both sides' return currents close there. When the shared reference
$q$ is a single node, its KCL combines both returns:

```math
\textcolor{blue}{I_{x,q}} + \textcolor{blue}{J^{\text{fr}}_{x,k}} + \textcolor{blue}{J^{\text{to}}_{x,k}} = 0
\ \Longleftrightarrow\
\textcolor{blue}{I_{x,q}} + (1-\textcolor{red}{N_{\text{eff}}})\,\textcolor{blue}{J^{\text{fr}}_{x,k}} = 0.
```

When the reference is exposed as two data terminals (`t_fr_q`, `t_to_q`) on two buses,
they are bonded by a zero-impedance through-branch — equal voltage plus a bond current —
so the primary return closes at `t_fr_q` and the secondary at `t_to_q` while remaining
electrically one node. The four terminal injections sum to zero, keeping the loss
identity exact. The no-load shunt $\textcolor{brown}{Y_0}$ is placed across the from-side
winding voltage.

### Open-delta specifics

An `open_delta_regulator` is **two** line-to-line regulating windings across the phase
pairs implied by `connection` (`ABBC` ⇒ regulators across $(a,b)$ and $(b,c)$; etc.),
each obeying the regulating-winding relation above with its own $\textcolor{red}{N_{\text{eff}}}$.
The phase common to both windings ($b$ in `ABBC`) is a **copper straight-through**: its
from and to voltages are tied, $\textcolor{blue}{U_{i,b}}=\textcolor{blue}{U_{j,b}}$, with
a wire current carrying the balance (the "common neutral" model of Yan et al. (2018),
see [References](references.md), which matches OpenDSS and field measurement). The third phase and neutral follow from KCL.

## 5. Inequality constraints

### Cartesian variable bounds

Optional boxes on the series-current components from `i_max_from`/`i_max_to`, one
per regulating winding and side (on the from side only when there is no no-load
shunt; with a shunt the from-side limit applies to the terminal current, series
plus shunt, through the circle below).

### Engineering bounds

Per-winding current-magnitude circles, per side:

```math
\textcolor{blue}{I_{x,\sigma,k}}\,(\textcolor{blue}{I_{x,\sigma,k}})^{*} \le (\textcolor{red}{I^{\max}_{x,\sigma,k}})^2.
```

When `s_rating` is positive, each winding's from-side through power
$(\textcolor{blue}{V^{\text{fr}}_{x,k}})(\textcolor{blue}{J^{\text{fr}}_{x,k}})^{*}$ is
additionally bounded in magnitude by `s_rating`.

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
