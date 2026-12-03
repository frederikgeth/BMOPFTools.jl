# Banks and composed connections

Several common transformer connections need no subtype of their own. They are
built from the subtypes on the other pages, because every subtype is already a
set of coils with an incidence (see [Foundations §2](index.md#2.-Coils,-terminals-and-incidence)).
This page states each composition and what it implies. The equations are those
of the constituent subtype pages; nothing new is introduced.

| Connection | Built from | Notes |
|---|---|---|
| wye–wye, three-phase | one `single_phase` object with three coil pairs | both maps carry three phases and optionally a neutral |
| delta–delta | one `n_winding` object, two `DELTA` windings | not well posed in the ideal limit |
| open wye–open delta | two `single_phase` objects, one coil pair each | to coils phase-to-phase |
| open delta–open delta | two `single_phase` objects, one coil pair each | both coils phase-to-phase |
| three-winding (for example wye–wye–delta, wye–delta–delta) | one `n_winding` object, three windings | full short-circuit matrix |
| single-phase units in a wye–delta or delta–wye bank | `wye_delta` or `delta_wye` | legs are independent in every subtype |

## 1. Wye–wye

A `single_phase` object whose two terminal maps each list three phases and a
neutral has three coil pairs, each from a phase to that side's neutral. It is a
wye–wye bank. The two neutrals are separate terminals: each is earthed, left
floating or connected through an impedance on its own bus, or by
`r/x_neutral_from` and `r/x_neutral_to`. There is no phase shift. A map with
three phases and no neutral gives three coils to ground, a solidly grounded
wye.

## 2. Delta–delta

A delta–delta unit is an [`n_winding`](n_winding.md) object with two `DELTA`
windings. With `v_nom` the phase-to-phase voltage of each winding and the same
`delta_roll` on both, there is no phase shift; opposite rolls pair coils that
span different phase pairs and give a 60° shift, a different vector group.

```math
\textcolor{blue}{V_{x,1,\ell}}-\frac{\textcolor{blue}{V_{x,2,\ell}}}{\textcolor{red}{N_2}}
=\textcolor{brown}{Z_{12}}\,\textcolor{blue}{J_{x,1,\ell}},
\qquad
\textcolor{blue}{J_{x,1,\ell}}+\textcolor{red}{N_2}\,\textcolor{blue}{J_{x,2,\ell}}=0,
\qquad \ell=1,2,3,
```

with $\textcolor{blue}{V_{x,k,\ell}}$ the phase-to-phase coil voltages. Summing
the three voltage rows gives
$0=\textcolor{brown}{Z_{12}}\sum_\ell\textcolor{blue}{J_{x,1,\ell}}$: with
leakage, no current circulates in the deltas. In the ideal limit the sum is
$0=0$ and the circulating current is undetermined (see
[An ideal delta–delta unit](edge_cases.md#An-ideal-delta–delta-unit)). Neither
side has a ground reference of its own.

## 3. Open wye–open delta

Two single-phase units serve a three-phase load from two phases and the neutral
of the supply. Unit 1 has its from coil across $(a,n)$ and its to coil across
$(a,b)$; unit 2 has its from coil across $(b,n)$ and its to coil across $(b,c)$.
Each is a `single_phase` object with one coil pair:

| Field | Unit 1 | Unit 2 |
|---|---|---|
| `terminal_map_from` | `[a, n]` | `[b, n]` |
| `terminal_map_to` | `[a, b]` | `[b, c]` |
| `v_nom_from` | phase-to-neutral voltage | phase-to-neutral voltage |
| `v_nom_to` | phase-to-phase voltage | phase-to-phase voltage |

A two-terminal map without a neutral is one phase-to-phase coil (see
[`single_phase` §1](single_phase.md#1.-Data-model)), and `v_nom` is always the
voltage of the coil itself, so no $\sqrt3$ appears in the ratio. The two units
fix two of the three phase-to-phase voltages on the to side; the third follows
as their negative sum. Three points follow from the equations.

- The to side has no ground reference from the bank. One terminal, or the
  midpoint of one coil in a four-wire delta service, must be earthed elsewhere.
- The from neutral carries the sum of the two from coil currents. It does not
  vanish for a balanced load, so the supply neutral is loaded.
- With leakage, the to-side voltages are unbalanced under load even for a
  balanced load, because the third phase-to-phase voltage has no coil of its
  own and sees the drops of both units.

The open delta–open delta bank is the same construction with phase-to-phase
from coils: `terminal_map_from` `[a, b]` and `[b, c]`.

## 4. Three-winding units

A wye–wye–delta or wye–delta–delta service transformer is one
[`n_winding`](n_winding.md) object with three windings and the three pairwise
short-circuit reactances `x_sc["1_2"]`, `x_sc["1_3"]`, `x_sc["2_3"]`. Pairwise
data must be used as given; a chain of two-winding transformers does not
reproduce it. With two delta windings the pairwise data must include leakage
**between the deltas** ($x_{23}>0$ for wye–delta–delta); without it a current
can circulate between them undetermined (see
[the zero-leakage modes](n_winding.md#Lossless-limit)). A delta tertiary with
nothing connected still matters: it lets
zero-sequence current circulate and holds an unearthed wye neutral in place
(see the [ungrounded wye](wye_delta.md#Lossless-limit)). It needs a bus of its
own, with a ground reference on one terminal or through the rest of the case.

## 5. Not composable

These connections are not expressible with the current subtypes and have no
page: zig-zag and grounding transformers (two coils of different legs in
series per phase), closed-delta regulator banks, and autotransformers with a
fixed large ratio or a tertiary. They are listed as
[open points](index.md#9.-Open-points-for-Task-Force-review).

## Implementation in BMOPFTools

`test/transformer_spec_equations_tests.jl` solves a delta–delta `n_winding`
unit, a wye–delta–delta unit and an open wye–open delta pair of `single_phase`
units and checks the relations on this page.
