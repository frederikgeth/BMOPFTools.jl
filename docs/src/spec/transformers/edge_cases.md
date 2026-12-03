# Lossless and degenerate cases

Every transformer equation on these pages stays finite when a loss element is
zero (see [Foundations §1](index.md#1.-Why-current–voltage-form)). Whether the
**network** around a lossless transformer is still well posed is a separate
question. This page catalogs both: what each zero does to the device, and which
network configurations then leave a voltage or current undetermined or make the
equations contradictory.

## 1. Zero loss elements

| Element set to zero | Device equations become | Admittance form? |
|---|---|---|
| one leakage of a two-coil leg | Γ or reverse-Γ model; the short-circuit impedance is the other leakage | yes |
| both leakages of a two-coil leg | ideal ratio $\textcolor{blue}{V^{\text{fr}}}=\textcolor{red}{N}\textcolor{blue}{V^{\text{to}}}$ | **no** |
| center-tap HV arm $\textcolor{brown}{Z_1}$ | no shared HV drop; legs independent | yes |
| center-tap LV arm $\textcolor{brown}{Z_2}$ | half-windings rigidly coupled, $\textcolor{blue}{u_1}=\textcolor{blue}{u_2}$ | **no**, even with $\textcolor{brown}{Z_1}\neq0$ |
| all n-winding leakage, $\textcolor{brown}{\mathbf{Z}_B}=0$ | all referred coil voltages equal | **no** |
| $\textcolor{brown}{\mathbf{Z}_B}$ singular but nonzero | some windings rigidly coupled | **no** |
| no-load shunt $\textcolor{brown}{Y_0}$ | terminal current equals coil current | unaffected |
| neutral grounding $\textcolor{brown}{y^{\text{n}}}$ (absent) | no internal earth path at that neutral | unaffected |

"No admittance form" means the device has no $\textcolor{brown}{\mathbf{Y}}$
with $\textcolor{blue}{\mathbf{I}}=\textcolor{brown}{\mathbf{Y}}\textcolor{blue}{\mathbf{U}}$:
some terminal voltage relation is exact and its current is set by the rest of
the network. The current–voltage equations are unaffected; only methods that
need $\textcolor{brown}{\mathbf{Y}}$ (a nodal admittance matrix, a Kron
reduction) must use a bordered or augmented system instead.

A zero no-load shunt does **not** follow from zero leakage, and zero leakage
does not remove a stated shunt: ideal coupling and core loss are separate parts
of the equivalent circuit.

## 2. Absent versus zero

Data distinguishes an element that is not there from one whose value is zero.

| Field | Absent | Zero |
|---|---|---|
| `r/x_series_*` | zero leakage on that coil | zero leakage on that coil |
| `g/b_no_load` | no excitation | no excitation |
| `r/x_neutral_*` | no internal grounding branch | see below |

For neutral grounding the two readings differ physically: an absent branch
leaves the neutral to the bus and terminal grounding, while a zero impedance is
a solid internal earth. The 0.2.0 proposal adopts that distinction, and maps
OpenDSS's negative-resistance open-neutral marker to *absent*.

!!! warning "Implementation in BMOPFTools"
    The engine currently treats `r_neutral = x_neutral = 0` as **absent** (no
    branch). Express a solid neutral earth as bus or terminal grounding, not as a
    zero neutral impedance, until the engine adopts the proposal.

A wye winding whose terminal map lists **no neutral** is a third case: its coils
return to ground, so the star point is solidly grounded by construction. An
ungrounded wye needs a neutral terminal on a bus that is not otherwise earthed.

## 3. Network well-posedness

![Left: ideal units in parallel. Right: a secondary with no ground reference.](assets/ideal_networks.svg)

### Ideal elements in a loop

An ideal transformer states an exact relation between voltages. Combined with
other exact relations (another ideal transformer, a closed switch, a
zero-impedance line, a fixed voltage) around a loop it either repeats a relation
already implied or contradicts it:

- **unequal ratios in parallel**: together the two rows force
  $(\textcolor{red}{N_a}-\textcolor{red}{N_b})\textcolor{blue}{V^{\text{to}}}=0$,
  which contradicts any energized network, so the model is infeasible;
- **equal ratios in parallel**, or one ideal unit bridged by a closed switch:
  the equations are consistent but the current can split in any proportion
  between the paths; the solution is not unique.

Neither situation is visible from one transformer alone; both are properties of
the case. Supplying the leakage of each unit restores a unique solution (in a
real substation the leakages set the sharing).

### An ideal grounded-wye/delta unit on a voltage source

One ideal unit can be undetermined on its own. Connect an ideal grounded-wye /
delta transformer directly to a voltage source: the delta lets a zero-sequence
current circulate, it returns through the grounded wye neutral, and with the wye
voltages fixed by the source nothing opposes it (zero volts across zero ohms).
Any impedance between the source and the transformer, or the transformer's own
leakage, removes the ambiguity.

### Missing ground reference

The voltage equations of a transformer fix only voltage **differences** on each
side. A side with no ground reference anywhere in its galvanic island (no earthed
neutral, no grounded wye, no source) has an undetermined common-mode voltage:
adding the same constant to every terminal voltage of that island satisfies all
equations. A delta winding never references ground, so a delta side relies on
the rest of its island. This holds with or without leakage.

### Zero sequence across a delta

A delta winding's terminal currents sum to zero, so no zero-sequence current
passes through it. A zero-sequence load on a grounded wye fed through a delta is
supplied by current circulating in the delta; with the wye ungrounded, a
zero-sequence load current has no path at all.

## 4. Checks in BMOPFTools

| Situation | Where it is caught | Code |
|---|---|---|
| an isolating transformer with zero leakage reactance (informational: well posed on its own) | validation | `I.DOM.XFMR_IDEAL` |
| ideal transformer row implied by other ideal elements or fixed voltages | validation for `single_phase`; model build for every subtype | `E.INT.IDEAL_LOOP` |
| n-winding reactances not physically realizable | validation | `W.DOM.XFMR_X_NOT_PSD` |
| downstream neutral of an open-delta bank with no explicit path | provenance analysis | `E.PROV.FLOATING_NEUTRAL` |

The admittance exporters (`transformer_yprim`, `nwinding_yprim`) are the one
place that inverts a leakage, so they reject ideal couplings; `ybus_augmented`
keeps them as bordered constraint rows.
