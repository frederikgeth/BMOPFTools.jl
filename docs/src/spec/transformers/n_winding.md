# n-winding transformer (`n_winding`)

The general multi-winding transformer: $n\ge2$ windings on a shared core, each
on its own bus, each wye or delta. Every core leg carries one coil of every
winding, so a three-phase $n$-winding unit has $3n$ coils. Its leakage is the
short-circuit matrix $\textcolor{brown}{\mathbf{Z}_B}$ referred to winding 1,
which covers leakage sets that no per-coil star can represent.

!!! note "Staging note"
    `n_winding` is not on the published specification page. It is proposed in
    the 0.2.0 proposal, whose windings also carry a tap and a neutral
    impedance; this page states the model BMOPFTools implements, which has
    neither.

![Leakage star referred to winding 1: one arm per winding meeting at the core node. A star exists only for star-realizable short-circuit sets; the general model uses Z_B.](assets/nwinding_star.svg)

## 1. Data model

An entry under `transformer.n_winding`.

| Field | Type | Unit | Req. | Description |
|---|---|:--:|:--:|---|
| `windings` | object[] | – | ✔ | ordered windings, $n\ge2$; winding 1 is the reference |
| `x_sc` | object | Ω | ✔ | pairwise short-circuit reactances keyed `"i_j"` ($i<j$), referred to winding 1; exactly one entry per pair, with 0 for an ideal coupling |
| `s_rating` | number | VA | ✔ | transformer nameplate rating; neither an impedance base (impedances are in ohms) nor a limit |
| `g_no_load`, `b_no_load` | number | S | | no-load admittance **per coil of winding 2**, at its coil voltage |
| `no_load_shunt` | object | – | | alternative: `{winding, g, b}`, per coil of any winding; see [Foundations §4](index.md#4.-Loss-elements) |

Each winding:

| Field | Type | Unit | Req. | Description |
|---|---|:--:|:--:|---|
| `bus`, `terminal_map` | string, string[] | – | ✔ | bus and terminals (phases, then optionally the neutral); a two-terminal map is one coil from the first terminal to the second, so `["n","a"]` is a reversed coil |
| `v_nom` | number | V | ✔ | nominal **coil** voltage: phase-to-neutral for `WYE`, phase-to-phase for `DELTA` |
| `configuration` | string | – | ✔ | `WYE` or `DELTA` |
| `r_winding` | number | Ω | | coil resistance on the winding's own coil base |
| `delta_roll` | integer | – | | `DELTA` only, $+1$ (default) or $-1$: $+1$, coil $k$ spans $(k,k^+)$; $-1$, it spans $(k,k^-)$ |
| `i_max` | number | A | | limit on each coil current of this winding |
| `s_max` | number | VA | | apparent-power rating of this winding (all its coils together) |

This subtype has no tap: a tap field on the transformer or on a winding is
invalid. It has no internal neutral-impedance field either; a winding neutral
is earthed through the bus or an explicit shunt.

The leakage has no default. A record with an absent `x_sc`, a missing pair, a
key that names no pair (such as `"2_1"`) or a `delta_roll` other than $\pm1$ on
a three-phase `DELTA` winding is invalid.

The no-load field is **per coil** here, unlike the two-winding subtypes, where
it is the sum over the coils (see
[Foundations §4](index.md#4.-Loss-elements)).

## 2. Input symbols

| Field | Symbol | Notes |
|---|:--:|---|
| `windings[k].v_nom` | $\textcolor{red}{U^{\text{nom}}_{x,k}}$ | $\textcolor{red}{N_k}=\textcolor{red}{U^{\text{nom}}_{x,k}}/\textcolor{red}{U^{\text{nom}}_{x,1}}$, $\textcolor{red}{N_1}=1$ |
| `windings[k].r_winding` | $\textcolor{red}{r_k}$ | referred to winding 1 as $\textcolor{red}{r_k}/\textcolor{red}{N_k}^2$ |
| `x_sc["a_b"]` | $\textcolor{red}{x_{ab}}$ | already referred to winding 1 |
| `g/b_no_load` | $\textcolor{brown}{Y_{0,x}}$ | per coil of winding 2 |

**Short-circuit matrix.** With the referred pairwise impedance
$\textcolor{brown}{Z_{ab}}=\textcolor{red}{r_a}/\textcolor{red}{N_a}^2+\textcolor{red}{r_b}/\textcolor{red}{N_b}^2+\textcolor{brown}{j}\textcolor{red}{x_{ab}}$,

```math
\textcolor{brown}{Z_{B,ii}}=\textcolor{brown}{Z_{1,i+1}},
\qquad
\textcolor{brown}{Z_{B,ij}}=\tfrac12\bigl(\textcolor{brown}{Z_{1,i+1}}+\textcolor{brown}{Z_{1,j+1}}-\textcolor{brown}{Z_{i+1,j+1}}\bigr),
\qquad i,j=1,\dots,n-1 .
```

$\textcolor{brown}{\mathbf{Z}_B}$ is an $(n-1)\times(n-1)$ matrix that maps the
$n-1$ independent referred currents of the non-reference windings to the $n-1$
referred voltage differences from winding 1 (the leakage equation of §4). It is
not one driving-point impedance. Its diagonal entry $\textcolor{brown}{Z_{B,ii}}$
is the short-circuit impedance between winding 1 and winding $i+1$ with every
other winding open; an off-diagonal entry is the part of that drop caused by
current in a third winding.

## 3. Variables

For each winding $k$ and leg $\ell$: a coil current
$\textcolor{blue}{J_{x,k,\ell}}$ into the coil's dotted end, the coil voltage
$\textcolor{blue}{V_{x,k,\ell}}$ (phase $\ell$ to neutral or ground for `WYE`;
phase $\ell$ to its delta partner for `DELTA`), and the referred quantities

```math
\textcolor{blue}{V^{\text{r}}_{x,k,\ell}}=\textcolor{blue}{V_{x,k,\ell}}/\textcolor{red}{N_k},
\qquad
\textcolor{blue}{I^{\text{r}}_{x,k,\ell}}=\textcolor{red}{N_k}\,\textcolor{blue}{J_{x,k,\ell}} .
```

## 4. Equality constraints

### Core and leakage

Per leg $\ell$:

```math
\sum_{k=1}^{n}\textcolor{blue}{I^{\text{r}}_{x,k,\ell}}=0,
\qquad
\textcolor{blue}{V^{\text{r}}_{x,1,\ell}}-\textcolor{blue}{V^{\text{r}}_{x,i+1,\ell}}
=-\sum_{j=1}^{n-1}\textcolor{brown}{Z_{B,ij}}\,\textcolor{blue}{I^{\text{r}}_{x,j+1,\ell}},
\quad i=1,\dots,n-1 .
```

The first is the ampere-turn balance of [Foundations §3](index.md#3.-The-ideal-core).
The second is the leakage, with the minus sign of the into-the-element current
convention. There is no core-node variable: referencing winding 1 eliminates it.

**Relation to the star.** If every winding has a referred star arm
$\textcolor{brown}{Z_k}$ (all $\textcolor{brown}{Z_{ab}}=\textcolor{brown}{Z_a}+\textcolor{brown}{Z_b}$),
then $\textcolor{brown}{Z_{B,ij}}=\textcolor{brown}{Z_1}+\delta_{ij}\textcolor{brown}{Z_{i+1}}$
and the equations above are exactly the per-coil form
$\textcolor{blue}{V^{\text{r}}_k}=\textcolor{blue}{e}+\textcolor{brown}{Z_k}\textcolor{blue}{I^{\text{r}}_k}$
of [Foundations §4](index.md#4.-Loss-elements). For $n=2$,
$\textcolor{blue}{V^{\text{r}}_1}-\textcolor{blue}{V^{\text{r}}_2}=\textcolor{brown}{Z_{12}}\textcolor{blue}{J_1}$,
the two-winding short-circuit form. Star arms may be negative; that does not
make the set unphysical.

**Realizability.** A passive set of coupled coils stores non-negative magnetic
energy, so $\mathfrak{I}(\textcolor{brown}{\mathbf{Z}_B})$ must be positive
semidefinite. For $n=3$ this is
$x_{12}x_{13}\ge\tfrac14(x_{12}+x_{13}-x_{23})^2$. Data that violates it is not
physically realizable.

### Terminal currents

A `WYE` coil contributes $+\textcolor{blue}{J_{x,k,\ell}}$ at phase $\ell$ and
the neutral returns $-\sum_\ell\textcolor{blue}{J_{x,k,\ell}}$ (nothing when the
map has no neutral). A `DELTA` coil contributes $+\textcolor{blue}{J_{x,k,\ell}}$
at phase $\ell$ and $-\textcolor{blue}{J_{x,k,\ell}}$ at its delta partner. The
no-load shunt adds $\pm\textcolor{brown}{Y_{0,x}}\textcolor{blue}{V_{x,2,\ell}}$
across each coil of winding 2.

The $\sqrt3$ of a delta coil lives entirely in $\textcolor{red}{N_k}$, because
`v_nom` is the coil's own voltage; the equations need no connection-dependent
factor.

### Lossless limit

| Data | Result |
|---|---|
| $\textcolor{brown}{\mathbf{Z}_B}=0$ (all `r_winding`, `x_sc` zero) | ideal: $\textcolor{blue}{V^{\text{r}}_{x,1,\ell}}=\textcolor{blue}{V^{\text{r}}_{x,k,\ell}}$ for every $k$ |
| $\textcolor{brown}{\mathbf{Z}_B}$ singular, nonzero | partly ideal: some combination of windings is rigidly coupled. The equations stay finite; whether the unit is well posed depends on the connection (below) |
| one winding with a zero star arm | that winding's referred voltage equals the core node voltage |
| $\textcolor{brown}{Y_{0,x}}=0$ | no excitation current |

None of these needs $\textcolor{brown}{\mathbf{Z}_B}^{-1}$.

**Zero-leakage current modes.** A vector $\textcolor{red}{\mathbf{w}}$ with
$\textcolor{brown}{\mathbf{Z}_B}\textcolor{red}{\mathbf{w}}=0$ is a pattern of
referred currents that causes no leakage drop, and gives the exact relation
$\sum_i \textcolor{red}{w_i}\,(\textcolor{blue}{V^{\text{r}}_{x,1,\ell}}-\textcolor{blue}{V^{\text{r}}_{x,i+1,\ell}})=0$
on every leg. $\textcolor{brown}{\mathbf{Z}_B}=0$ has every such mode; a
singular nonzero $\textcolor{brown}{\mathbf{Z}_B}$ has some. A mode is harmless
when the network determines its current. It is **not** when the current is
invisible at the terminals, and that depends on the connection, not on
$\textcolor{brown}{\mathbf{Z}_B}$ alone:

- between two `DELTA` windings, the mode can circulate equally in all three
  legs. Around a delta the coil voltages sum to zero and a delta's terminals
  see only differences of its coil currents, so that circulation changes no
  voltage and no terminal current. An ideal delta–delta unit is the simplest
  case. A wye–delta–delta unit with
  $(x_{12},x_{13},x_{23})=(1,1,0)\ \Omega$ on equal coil voltages is another:
  $\textcolor{brown}{\mathbf{Z}_B}=\textcolor{brown}{j}\bigl[\begin{smallmatrix}1&1\\1&1\end{smallmatrix}\bigr]$,
  the two deltas are rigidly coupled to each other, and current can circulate
  between them although the unit as a whole has leakage;
- between two wye windings, or a wye and a delta, the same mode is visible at
  the wye terminals and the network sets it.

A singular $\textcolor{brown}{\mathbf{Z}_B}$ therefore neither proves nor rules
out an undetermined current; see
[Lossless and degenerate cases](edge_cases.md#An-ideal-delta–delta-unit).

## 5. Inequality constraints

### Engineering bounds

Per winding $k$ and leg $\ell$, a current circle on the coil current (the phase
coil for `WYE`, the phase-pair coil for `DELTA`) from `windings[k].i_max`, and
an apparent-power cap on the coil from `windings[k].s_max`, shared equally by
the winding's $\textcolor{red}{n_\varphi}$ coils:

```math
\textcolor{blue}{J_{x,k,\ell}}\,\textcolor{blue}{J_{x,k,\ell}}^{*}\le(\textcolor{red}{I^{\max}_{x,k}})^2,
\qquad
\bigl|\textcolor{blue}{V_{x,k,\ell}}\,\textcolor{blue}{J_{x,k,\ell}}^{*}\bigr|\le\textcolor{red}{S^{\max}_{x,k}}/\textcolor{red}{n_\varphi}.
```

Both are optional per winding. The transformer-level `s_rating` is **not**
enforced as a cap. Nor is it a base for the impedance data, which are in ohms: an
importer uses the rating to convert percent impedances to ohms, and the stored
ohms are then independent of it.

### Cartesian variable bounds

Optional boxes on the real and imaginary parts of
$\textcolor{blue}{J_{x,k,\ell}}$, implied by its circle.

## Implementation in BMOPFTools

`_add_nwinding_constraints!` in `ext/BMOPFOpfExt/nwinding.jl`, independent of
the two-winding builders. Validation reports reactances that violate the
realizability condition as `W.DOM.XFMR_X_NOT_PSD`. The exact voltage relation
of every real zero-leakage mode of $\textcolor{brown}{\mathbf{Z}_B}$ is
registered with the ideal-loop check on every leg. A mode counts when the
input values, read as written in decimal, are exactly singular; near-singular
data is not reported. A relation that is already
implied (two delta windings coupled without leakage, or ideal units in
parallel) raises `E.INT.IDEAL_LOOP` at model build. It is validated against OpenDSS three- and
four-winding solves, including `Dyn` and `Dyyn` configurations. With
winding-local power bases the referred currents carry the ratio
$S_k/S_1$, which is one in SI and system-base per unit. Winding 1 defines the
referred-current and ZB coordinates, so the ZB matrix is divided once by the
winding-1 impedance base, while winding-local shunts, limits and recovered
results keep their own winding's bases. A two-terminal
winding map is one coil from its first terminal to its second, with any labels
and in either configuration. For longer maps the builder accepts only the
terminal labels `a`/`b`/`c` (phases) and one neutral, `n` or `n_ref`,
the name `from_dss` gives its [grounded return](@ref earth-terminal), and
identifies coils by them alone. The label does not ground the terminal: in a
hand-written case, list `n_ref` in the bus's `perfectly_grounded_terminals`.
Otherwise the neutral floats in the solve. `analyze` then raises
`E.INT.NO_VOLTAGE_REFERENCE` if nothing else references its conductors, and
`W.PROV.IMPLICIT_GROUNDING` if a load or generator uses it and no branch
carries a neutral. The admittance builders accept the same maps (`_nw_native_map`). `no_load_shunt` is placed across the same coils; a
case-level `terminal_conventions` declaration does not change them for this
subtype. The subtype has no internal neutral-grounding branch: a neutral is
grounded by a shunt or a perfectly grounded terminal at its bus, and
`r/x_neutral` on the unit raises `E.DOM.XFMR_NEUTRAL_UNSUPPORTED` and is refused
by the OPF build and the passive Ybus. `from_dss` writes an imported winding
`rneut` in that form.

The OPF, the power flow and the admittance builders refuse a record with an
invalid `x_sc` or `delta_roll` (`_check_nw_couplings`, an `ArgumentError`).
`analyze` reports an absent `x_sc` or a missing pair as
`E.COMP.MISSING_REQUIRED`. An absent `r_winding` is read as 0 Ω and reported as
`W.DOM.XFMR_RESISTANCE_ABSENT`.
