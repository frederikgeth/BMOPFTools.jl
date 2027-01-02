# Single-phase transformer (`single_phase`)

The archetypal two-winding transformer: one coil pair per phase, each pair on
its own core leg, the two sides galvanically isolated. A multi-phase
`single_phase` object is a bank of independent pairs that share only the
terminal maps (a wye–wye bank when both maps carry a neutral). Read
[Foundations](index.md) first for the coil, core and loss conventions.

![Single-phase transformer: leakage on both coils, the no-load shunt across the to-side terminals, and optional neutral grounding.](assets/single_phase.svg)

## 1. Data model

An entry under `transformer.single_phase`, keyed by its ID $x$.

| Field | Type | Unit | Req. | Description |
|---|---|:--:|:--:|---|
| `bus_from`, `bus_to` | string | – | ✔ | Endpoint buses $i$, $j$ |
| `terminal_map_from`, `terminal_map_to` | string[] | – | ✔ | Terminal maps; they fix the coil pairs (below) |
| `v_nom_from`, `v_nom_to` | number | V | ✔ | Nominal coil voltages; ratio $\textcolor{red}{N_0}$ |
| `s_rating` | number | VA | ✔ | Nameplate of the whole unit |
| `r_series_from`, `x_series_from` | number | Ω | | From-coil leakage, from-side ohms |
| `r_series_to`, `x_series_to` | number | Ω | | To-coil leakage, to-side ohms |
| `g_no_load`, `b_no_load` | number | S | | No-load admittance: the sum over the to coils, each coil carrying an equal share |
| `no_load_shunt` | object | – | | Alternative: `{winding, g, b}`, per coil of winding 1 (from) or 2 (to); see [Foundations §4](index.md#4.-Loss-elements) |
| `r_neutral_from`/`_to`, `x_neutral_from`/`_to` | number | Ω | | Internal neutral grounding of that side |
| `tap`, `tap_min`, `tap_max` | number | – | | From-side tap multiplier; free when `tap_min < tap_max` |
| `i_max_from`, `i_max_to` | number[] | A | | Current limits, indexed by coil pair |

**Coil pairs from the terminal map.** On each side, a map with exactly two
terminals is one coil from the first terminal to the second: `["a","n"]`,
`["a","b"]`, and the polarity-reversed `["n","a"]`, dotted at the neutral. A
longer map that contains a neutral terminal $n$ has a coil $(p_k,n)$ for every
phase terminal $p_k$, oriented phase minus neutral. Otherwise each phase
terminal $p_k$ has a coil to ground. Both sides must give the same number of
coils; a case where they differ is invalid. Pair $k$ joins the $k$-th coil of
each side. `r/x_neutral` grounds the side's return terminal: the second
terminal of a two-terminal map, the neutral otherwise. For a reversed coil that
is the phase terminal, which is where OpenDSS's `rneut` sits for `bus.4.1`.
An explicit zero impedance grounds that terminal solidly, $V=0$ with a free
earth current; absent fields leave it to the network
([edge cases](edge_cases.md)).

## 2. Input symbols

| Field | Symbol | Notes |
|---|:--:|---|
| `v_nom_from`, `v_nom_to` | $\textcolor{red}{N_0}=\textcolor{red}{U^{\text{nom}}_i}/\textcolor{red}{U^{\text{nom}}_j}$ | nominal ratio |
| `tap` | $\textcolor{red}{\tau_x}$ (or $\tau_x$) | $\textcolor{red}{N}=\textcolor{red}{N_0}\,\textcolor{red}{\tau_x}$ |
| `r/x_series_from` | $\textcolor{brown}{Z^{\text{fr}}_x}$ | at nominal turns |
| `r/x_series_to` | $\textcolor{brown}{Z^{\text{to}}_x}$ | |
| `g/b_no_load` | $\textcolor{brown}{Y_{0,x}}$ | sum over the $\textcolor{red}{n_c}$ to coils; each carries $\textcolor{brown}{Y_{0,x}}/\textcolor{red}{n_c}$ |
| `r/x_neutral_σ` | $\textcolor{brown}{y^{\text{n}}_{x,\sigma}}$ | $1/(R+\textcolor{brown}{j}X)$; zero when absent; $R=X=0$ is a solid ground |
| `s_rating` | $\textcolor{red}{S^{\max}_x}$ | |

## 3. Variables

For each coil pair $k=1,\dots,\textcolor{red}{n_c}$: the coil currents
$\textcolor{blue}{J^{\text{fr}}_{x,k}}$ and $\textcolor{blue}{J^{\text{to}}_{x,k}}$
(into the dotted terminal $p_k$ of each coil), and the coil voltages

```math
\textcolor{blue}{V^{\text{fr}}_{x,k}}=\textcolor{blue}{U_{i,p^{\text{fr}}_k}}-\textcolor{blue}{U_{i,q^{\text{fr}}_k}},
\qquad
\textcolor{blue}{V^{\text{to}}_{x,k}}=\textcolor{blue}{U_{j,p^{\text{to}}_k}}-\textcolor{blue}{U_{j,q^{\text{to}}_k}} .
```

## 4. Equality constraints

### Coils and core

Each pair is one leg with the ideal core of [Foundations §3](index.md#3.-The-ideal-core)
and a leakage on each coil, the from coil carrying the tap:

```math
\textcolor{blue}{V^{\text{fr}}_{x,k}}-\textcolor{red}{\tau_x}^{2}\textcolor{brown}{Z^{\text{fr}}_x}\textcolor{blue}{J^{\text{fr}}_{x,k}}
=\textcolor{red}{N}\bigl(\textcolor{blue}{V^{\text{to}}_{x,k}}-\textcolor{brown}{Z^{\text{to}}_x}\textcolor{blue}{J^{\text{to}}_{x,k}}\bigr),
\qquad
\textcolor{red}{N}\,\textcolor{blue}{J^{\text{fr}}_{x,k}}+\textcolor{blue}{J^{\text{to}}_{x,k}}=0 .
```

### Eliminated form

Substituting the ampere-turn balance gives one voltage equation per pair. On the
from-side current,

```math
\textcolor{blue}{V^{\text{fr}}_{x,k}}-\textcolor{red}{N}\,\textcolor{blue}{V^{\text{to}}_{x,k}}
=\bigl(\textcolor{red}{\tau_x}^{2}\textcolor{brown}{Z^{\text{fr}}_x}+\textcolor{red}{N}^{2}\textcolor{brown}{Z^{\text{to}}_x}\bigr)\,\textcolor{blue}{J^{\text{fr}}_{x,k}},
```

and, equivalently, on the to-side current with the leakage referred to the
untapped side,

```math
\textcolor{blue}{V^{\text{fr}}_{x,k}}-\textcolor{red}{N}\,\textcolor{blue}{V^{\text{to}}_{x,k}}
=-\textcolor{red}{N}\,\textcolor{brown}{Z'_x}\,\textcolor{blue}{J^{\text{to}}_{x,k}},
\qquad
\textcolor{brown}{Z'_x}=\textcolor{brown}{Z^{\text{to}}_x}+\textcolor{brown}{Z^{\text{fr}}_x}/\textcolor{red}{N_0}^{2}.
```

The impedance $\textcolor{brown}{Z'_x}$ does not depend on the tap, so the second form is
quadratic when $\tau_x$ (hence $N$) is a variable. At $\tau_x=1$ both reduce
to the familiar short-circuit form
$\textcolor{blue}{V^{\text{fr}}}-\textcolor{red}{N}\textcolor{blue}{V^{\text{to}}}=\textcolor{brown}{Z_x}\textcolor{blue}{I_{x,\text{fr}}}$
with $\textcolor{brown}{Z_x}=\textcolor{brown}{Z^{\text{fr}}_x}+\textcolor{red}{N}^2\textcolor{brown}{Z^{\text{to}}_x}$.

### Terminal currents

The no-load shunt sits across the **to-side terminals** of each pair, outside
$\textcolor{brown}{Z^{\text{to}}_x}$. Each pair contributes, following the
incidence of [Foundations §2](index.md#2.-Coils,-terminals-and-incidence),

```math
\textcolor{blue}{I^{\text{fr}}_{x,k}}=\textcolor{blue}{J^{\text{fr}}_{x,k}},
\qquad
\textcolor{blue}{I^{\text{to}}_{x,k}}=\textcolor{blue}{J^{\text{to}}_{x,k}}+\frac{\textcolor{brown}{Y_{0,x}}}{\textcolor{red}{n_c}}\,\textcolor{blue}{V^{\text{to}}_{x,k}},
```

entering at the coil's terminal $p_k$ and leaving at $q_k$. A neutral shared by
several pairs therefore carries minus the sum of their pair currents; a ground
return contributes no terminal current. A neutral grounding branch adds
$\textcolor{brown}{y^{\text{n}}_{x,\sigma}}\textcolor{blue}{U_{b,r}}$ at that
side's return terminal $r$: the second terminal of a two-terminal map (the
phase terminal of a reversed `[n, a]`), the neutral otherwise. It requires the
side to have a neutral.

### Lossless limit

The equations hold unchanged when any loss element is zero.

![The same equations with leakage on both coils, all on the from coil (Γ), all on the to coil (reverse Γ), and the ideal pair.](assets/single_phase_variants.svg)

| Data | Result |
|---|---|
| $\textcolor{brown}{Z^{\text{to}}_x}=0$ | Γ model: all leakage on the from coil |
| $\textcolor{brown}{Z^{\text{fr}}_x}=0$ | reverse Γ: all leakage on the to coil, tap-independent |
| $\textcolor{brown}{Z^{\text{fr}}_x}=\textcolor{brown}{Z^{\text{to}}_x}=0$ | ideal ratio $\textcolor{blue}{V^{\text{fr}}_{x,k}}=\textcolor{red}{N}\textcolor{blue}{V^{\text{to}}_{x,k}}$; no admittance form exists |
| $\textcolor{brown}{Y_{0,x}}=0$ | no excitation current; $\textcolor{blue}{I}$ at the to terminals equals $\textcolor{blue}{J^{\text{to}}}$ |
| all zero | $\textcolor{blue}{V^{\text{fr}}}=\textcolor{red}{N}\textcolor{blue}{V^{\text{to}}}$, $\textcolor{red}{N}\textcolor{blue}{J^{\text{fr}}}+\textcolor{blue}{J^{\text{to}}}=0$: the ideal pair |

An ideal pair still determines both currents from the rest of the network. It
fails only in network configurations that leave a current or a voltage
undetermined; see [Lossless and degenerate cases](edge_cases.md).

**Polarity.** Both coils are dotted at their terminal $p_k$, which gives the
in-phase unit. Any two-terminal coil is reversed by swapping its two terminals
in the map (`[a, b]` to `[b, a]`, or `[a, n]` to `[n, a]`), which gives the
180° unit; the ratio stays positive. `[n, a]` is the coil
$\textcolor{blue}{U_n}-\textcolor{blue}{U_a}$, dotted at the neutral.

**Wye–wye and other banks.** A three-phase wye–wye bank is this subtype with
three pairs. Open wye–open delta banks are built from two single-pair units;
see [Banks and composed connections](compositions.md).

## 5. Inequality constraints

### Engineering bounds

Per coil pair $k$: a current circle on the from coil current, a current circle
on the to-side terminal current of the pair (which includes the excitation
current when $\textcolor{brown}{Y_{0,x}}\neq0$), and the nameplate share on the
from coil:

```math
\textcolor{blue}{J^{\text{fr}}_{x,k}}\,\textcolor{blue}{J^{\text{fr}}_{x,k}}^{*}\le(\textcolor{red}{I^{\max}_{x,\text{fr},k}})^2,
\qquad
\textcolor{blue}{I^{\text{to}}_{x,k}}\,\textcolor{blue}{I^{\text{to}}_{x,k}}^{*}\le(\textcolor{red}{I^{\max}_{x,\text{to},k}})^2,
```

and, with the rating split equally over the $n_c$ pairs,

```math
\bigl|\textcolor{blue}{V^{\text{fr}}_{x,k}}\,\textcolor{blue}{J^{\text{fr}}_{x,k}}^{*}\bigr|\le\textcolor{red}{S^{\max}_x}/\textcolor{red}{n_c}.
```

The index enumerates coil pairs, not terminals: a shared neutral does not get its
own rating from a trailing array entry.

### Cartesian variable bounds

Optional boxes on the real and imaginary parts of
$\textcolor{blue}{J^{\text{fr}}_{x,k}}$, implied by its circle.

## Implementation in BMOPFTools

`_add_yy_transformer!` stamps the to-side referred form for every tap, fixed or
free; at a fixed tap it is algebraically identical to the from-side form. An
all-zero leakage stamps $\textcolor{blue}{V^{\text{fr}}}=\textcolor{red}{N}\textcolor{blue}{V^{\text{to}}}$
directly and registers the row with the ideal-loop check (`E.INT.IDEAL_LOOP`).
The excitation enters the to-side KCL as part of the terminal current, which is
also what `i_max_to` limits.

With winding-local power bases (`OpfScaling(...; power_bases=...)`), the
current row reads
$\textcolor{red}{N}\,(\textcolor{red}{S_{\text{fr}}}/\textcolor{red}{S_{\text{to}}})\,\textcolor{blue}{J^{\text{fr}}_{x,k}}+\textcolor{blue}{J^{\text{to}}_{x,k}}=0$
in model coordinates, with $\textcolor{red}{S_{\text{fr}}}$ and
$\textcolor{red}{S_{\text{to}}}$ the two zones' power bases, and the
from-side leakage in $\textcolor{brown}{Z'_x}$ carries the reciprocal factor
$\textcolor{red}{S_{\text{to}}}/\textcolor{red}{S_{\text{fr}}}$. Both factors
are one in SI and in system-base per unit.
