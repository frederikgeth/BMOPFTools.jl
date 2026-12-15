# From buses to terminals: a primer for transmission modelers

This page is for readers who know transmission optimization (MATPOWER,
PowerModels.jl, PGLib-OPF [ref. 13](references.md#refs)) and are new to
four-wire distribution models. It explains how a bus, a terminal and the
neutral differ here, so that the rest of the documentation reads naturally.

In a transmission model a **bus** is the electrical node: it carries a single
complex voltage, KCL is one complex equation per bus, ground is the implicit
reference, and there is no neutral. Even three-phase studies usually collapse
to a single-phase (positive-sequence) equivalent. That is sound because
transmission lines are transposed and loading is roughly balanced. Neither
assumption holds on a distribution feeder, so the collapse is not available
here [ref. 17](references.md#refs).

This package models distribution networks at conductor level, where that
identity breaks. A bus is a physical location (a pole, a pillar, a cabinet)
that hosts several **terminals**, one per conductor (`a`, `b`, `c`, `n`). Each
terminal is its own node with its own voltage variable, KCL holds per
terminal, and ground and the neutral are explicit, distinct references rather
than an assumed zero [ref. 1, 6](references.md#refs). In one sentence: a bus
is a bundle of nodes, not a node.

## Translation table

| Concept | Transmission OPF | Four-wire distribution (here) |
|---|---|---|
| Bus | the electrical node | a *location*; a bundle of terminals |
| Voltage variable | one phasor per bus | one per terminal (`a`/`b`/`c`/`n`) |
| KCL | one equation per bus | one per terminal |
| Ohm's law (series) | scalar: ``\Delta V = z\,I`` per branch | matrix: ``\Delta \mathbf{V} = \mathbf{Z}\,\mathbf{I}``, full mutual coupling across conductors [ref. 4, 5](references.md#refs) |
| Ground / neutral | implicit reference | explicit, separate references |
| Device connection | "at the bus" | to named terminals via terminal maps (e.g. a delta load on `a`–`b`) |
| Unbalance | symmetrical components / per-phase | native; no decomposition |

The Ohm's-law row is the one most likely to surprise. A distribution line is
not a scalar reactance but an ``n_c \times n_c`` series-impedance matrix
(Carson's equations [ref. 4](references.md#refs), with the neutral as an
explicit row and column), so the voltage drop on one conductor depends on the
currents in all of them. The off-diagonal (mutual) terms are generally unequal,
because phase spacings differ, so the matrix cannot be collapsed to a
transposed average without error. On the IEEE 13-node feeder, modeling one
real line as transposed mis-estimates the downstream voltage unbalance by
about 31 % (1.50 % against 2.17 %) [ref. 17](references.md#refs). See the
[line realization](spec/line.md#Realisation) for the exact form of Ohm's law.

## Eliminating the neutral: Kron reduction

The instinct from transmission is to fold the neutral into the phases and
recover a per-phase model. That operation is **Kron reduction**
[ref. 10](references.md#refs), and it is exact only when the neutral is
perfectly grounded everywhere. Real LV feeders are multi-grounded through
finite impedances, or grounded only at the source. Under those conditions a
Kron-reduced model leaves neutral and ground voltages and currents unknown and
under-estimates voltage deviations [ref. 6, 7](references.md#refs). Neutral
voltage rise, neutral and ground currents, and touch safety are what
distribution studies care about, so this model keeps the neutral as an
explicit conductor and does not reduce by default. Where a reduction is sound,
you apply it deliberately with [`kron_reduce_neutrals`](@ref), which classifies
the result as exact or as a grounded-neutral projection and records its
provenance. The
[grounding tutorial](tutorial_grounding.md) works through all of this on a small
feeder, including the case where Kron reduction is exact.

## Phase and neutral roles

A label such as `n` or `4` does not by itself say whether a terminal is a phase
or a neutral. A case states this once, in a top-level `terminal_conventions`
block:

```json
"terminal_conventions": { "phase": ["a", "b", "c"], "neutral": ["n"], "earth": [] }
```

Validation, import and the OPF resolve roles from this block. Without it, roles
are inferred from the names and a finding asks you to declare them. One label
you will meet in imported OpenDSS cases is `n_ref`: OpenDSS node 0, kept as a
separate, perfectly grounded return, distinct from the neutral conductor `n`.
[Data model conventions](conventions.md#Terminal-role-conventions) has the
details.

## The same idea in OpenDSS and PowerModelsDistribution

The terminal view is the distribution-standard one, not an invention of this
package:

- **OpenDSS** addresses conductors with `Bus.node` notation: `Bus1.1.2.3.4`
  names phases 1–3 and the neutral conductor 4 at `Bus1` (node 0 is reserved for
  ground) [ref. 9](references.md#refs).
- **PowerModelsDistribution.jl** models the same structure as terminals and
  connections, with buses carrying one node per conductor, and supports
  four-wire (explicit-neutral) models as well as Kron-reduced ones
  [ref. 15](references.md#refs).

## Other differences from transmission models

The terminal model is the central shift, but a few further conventions will look
unfamiliar to a MATPOWER/PowerModels user:

- **The data model is in SI units (volts, amperes, ohms), not per-unit.** There
  is no system MVA base in the data model. An impedance is a fixed property of
  a piece of equipment, independent of where it sits, which avoids the base
  bookkeeping per-unit needs across voltage levels (Dommel, via Dugan
  [ref. 16](references.md#refs); OpenDSS also stores and simulates in volts,
  amperes and ohms [ref. 9](references.md#refs)). This is a choice about
  representation and is independent of the units the solver computes in. The
  OPF can solve directly in SI or in an internally scaled per-unit copy
  (`per_unit`). Which one better conditions the nonlinear program is an open,
  instance-dependent question; see [Choosing a scaling mode](@ref scaling-modes).
- **Sequence coordinates are derived, not the network state.** The
  symmetrical-component transform is an invertible change of coordinates for
  any three-phase phasor vector. The stronger step, treating the positive-,
  negative- and zero-sequence networks as decoupled, requires a cyclically
  symmetric network, commonly obtained from balanced or transposed parameters
  [ref. 17](references.md#refs). This formulation therefore solves in
  conductor coordinates and uses Fortescue components only as derived
  quantities for sequence-voltage limits. A stray ``\sqrt{3}`` or phase-shift
  multiplier is not by itself evidence of a balanced model; the tell is whether
  mutual coupling and unequal conductor states have been discarded.
- **The formulation is rectangular current–voltage (IVR), not polar power
  balance.** The decision variables are currents (``c^r, c^i``) and
  rectangular voltages (``v^r, v^i``). KCL is written in currents, and power is
  a bilinear product of the two, not ``|V|\angle\theta`` with ``P``/``Q`` bus
  injections [ref. 1, 6](references.md#refs). This is why the
  [OPF model](opf.md) is written in ``c^r`` rather than ``P_g``. See
  [Variables](opf.md#Variables).
- **There is no slack/PV/PQ bus typing.** The voltage and angle reference is a
  voltage source's fixed rectangular value, and that source absorbs imbalance
  as a current slack. Generators are plain current injections, not
  voltage-controlled ``P, |V|`` buses. See
  [Voltage sources: realization](spec/source.md#Realisation).

## Next steps

- [Anatomy of a case](case_anatomy.md): one small four-wire feeder, block by
  block.
- [Ground, neutral, and earth return](tutorial_grounding.md): what the explicit
  neutral buys you, on a worked example.
- [Data model conventions](conventions.md): terminal naming, voltage bounds,
  grounding, and how devices reference terminals.
- [Optimal power flow](opf.md): the variables, per-terminal KCL, and the
  matrix Ohm's-law constraints in full.
