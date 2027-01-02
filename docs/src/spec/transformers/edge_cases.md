# Lossless and degenerate cases

Every transformer equation on these pages stays finite when a loss element is
zero (see [Foundations §1](index.md#1.-Why-current–voltage-form)). Whether the
**network** around a lossless transformer is still well posed is a separate
question. This page catalogs both: what each zero does to the device, and which
network configurations then leave a voltage or current undetermined or make the
equations contradictory.

"Lossless" and "ideal" are used as defined in
[Foundations §1](index.md#1.-Why-current–voltage-form): lossless means no
active-power dissipation in any branch. Ideal series coupling means zero
leakage impedance. A lossless unit can have finite reactance in every leakage
mode, or it can have a mixture of finite and zero modes. The examples below
show which modes constrain terminal voltages and which leave an internal
current undetermined.

## 1. Zero loss elements

| Element set to zero | Device equations become | Admittance form? |
|---|---|---|
| one leakage of a two-coil leg | Γ or reverse-Γ model; the short-circuit impedance is the other leakage | yes |
| both leakages of a two-coil leg | ideal ratio $\textcolor{blue}{V^{\text{fr}}}=\textcolor{red}{N}\textcolor{blue}{V^{\text{to}}}$ | **no** |
| center-tap HV arm $\textcolor{brown}{Z_1}$ | no shared HV drop; legs independent | yes |
| center-tap LV arm $\textcolor{brown}{Z_2}$ | half-windings rigidly coupled, $\textcolor{blue}{u_1}=\textcolor{blue}{u_2}$ | **no**, even with $\textcolor{brown}{Z_1}\neq0$ |
| center-tap star with $\textcolor{brown}{Z_1}/\textcolor{red}{N_0}^2+\textcolor{brown}{Z_2}/2=0$ (nothing is zero) | full secondary rigidly coupled, $\textcolor{blue}{u_1}+\textcolor{blue}{u_2}=2\textcolor{blue}{U^{\text{hv}}}/\textcolor{red}{N}$ | **no**, although both arms are nonzero |
| all n-winding leakage, $\textcolor{brown}{\mathbf{Z}_B}=0$ | all referred coil voltages equal | **no** |
| $\textcolor{brown}{\mathbf{Z}_B}$ singular but nonzero | some combination of windings rigidly coupled | **no** |
| all leakage of a regulating pair | ideal ratio; at ratio one, a zero-impedance connection | **no** |
| all resistances zero, reactance full rank on the leakage ports | reactive voltage drop; active losses can still arise in shunts | yes |
| no-load shunt $\textcolor{brown}{Y_0}$ | excitation contributes zero to terminal current; the winding incidence still maps coil currents to terminals | unaffected |
| neutral grounding $\textcolor{brown}{y^{\text{n}}}$ (absent) | no internal earth path at that neutral | unaffected |

The center-tap star and the singular $\textcolor{brown}{\mathbf{Z}_B}$ show
that the admittance form can be lost with **no element equal to zero**: what
matters is whether some pattern of currents causes no leakage drop.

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
a solid internal earth. An OpenDSS negative-resistance open-neutral marker
corresponds to *absent*.

A wye winding whose terminal map lists **no neutral** is a third case: its coils
return to ground, so the star point is solidly grounded by construction. An
ungrounded wye needs a neutral terminal on a bus that is not otherwise earthed.

## 3. Network well-posedness

A network of valid transformers can still have no solution, or more than one.
The figure shows two such networks, treated under
"Ideal elements in a loop" and "Missing ground reference":

![Left: two ideal units in parallel between the same buses, which form a loop of exact voltage relations. Right: a transformer secondary with no path to ground, whose voltages to earth are not determined.](assets/ideal_networks.svg)

### Ideal elements in a loop

An ideal transformer states an exact relation between voltages. Combined with
other exact relations (another ideal transformer, a closed switch, a
zero-impedance line, a fixed voltage) around a loop it either repeats a relation
already implied or contradicts it:

- **unequal ratios in parallel**: together the two rows force
  $(\textcolor{red}{N_a}-\textcolor{red}{N_b})\textcolor{blue}{V^{\text{to}}}=0$,
  which contradicts any energized network, so the model is infeasible;
- **equal ratios in parallel**, or a unity-ratio ideal unit bridged by a switch with matching polarity:
  the equations are consistent but the current can split in any proportion
  between the paths; the solution is not unique.

A **free tap** moves between these two situations. Behind a closed bypass switch
the two coil voltages are equal, so an energized regulator can settle only at
ratio one, where its row repeats the switch. The ratio a loop forces is not always
one. An ideal transformer in the same loop contributes its own ratio, and two
regulators in series behind one bypass leave only the product of their ratios
fixed. An ideal unit with a free tap is therefore refused when its row is dependent on
the other ideal rows at some ratio within the tap range. If the range excludes every
such ratio, the case is built and is infeasible, as with a fixed tap. The
exception is a winding whose coil voltages are all fixed by sources, grounds and ideal ties to
them. Its row repeats data at every ratio, so the case is refused at every tap,
fixed or free. The ranges are searched for loops through at most 8 windings with a
free tap. A longer loop is refused without a search, and the Finding says so
(`decided` is false).

Neither situation is visible from one transformer alone; both are properties of
the case. Finite leakage around the parallel paths sets their current sharing.

### An ideal grounded-wye/delta unit on a voltage source

Consider a fixed-ratio ideal grounded-wye/delta unit with equal ratios on
the three legs. The oriented delta coil voltages telescope around the closed
loop. The ideal ratios therefore require the three phase-to-neutral voltages
on the wye to satisfy $\sum_k V^{\mathrm{w}}_k=0$. A voltage source that fixes
an incompatible triplet makes the equations infeasible. For a compatible
triplet, equal increments in all three delta coil currents cancel at every
delta terminal. The corresponding primary currents return through the grounded
neutral, and the ideal source supplies them at its prescribed voltages. The
circulating current is undetermined. A finite impedance in this zero-sequence
path supplies the missing voltage-drop equation.

### An ideal delta–delta unit

A second single-unit case needs no source. Take an ideal unit with a delta
winding on both sides (an [`n_winding`](n_winding.md) unit with two `DELTA`
windings and $\textcolor{brown}{\mathbf{Z}_B}=0$). Around each delta the coil
voltages sum to zero, so the three rows
$\textcolor{blue}{V_{1,\ell}}=\textcolor{red}{N}\textcolor{blue}{V_{2,\ell}}$ sum to
$0=0$: one row repeats the other two. Correspondingly one current is free. The
bus sees only differences of delta coil currents, so adding the same current to
all three coils of one delta, and the balancing current to the other, changes
no terminal current and no voltage. With leakage the sum of the rows reads
$0=\textcolor{brown}{Z}\sum_\ell\textcolor{blue}{J_\ell}$ and sets the
circulating current to zero. The ideal delta–delta unit is thus the one
subtype combination that is not well posed in isolation: its terminal behavior
is determined, its coil currents are not. A finite impedance in the circulating mode removes this ambiguity.

The same happens whenever two delta windings on the same legs are coupled
without leakage **between them**, even if the unit as a whole has leakage. A
wye–delta–delta unit with pairwise reactances
$(x_{12},x_{13},x_{23})=(1,1,0)\ \Omega$ on equal coil voltages has leakage from
the wye to each delta and none between the deltas: a current can circulate
through the two deltas, equal and opposite in ampere-turns, without any drop
and without appearing at any terminal. The general criterion is on the
[n-winding page](n_winding.md#Lossless-limit): a zero-leakage current mode
that is invisible at the terminals. A singular
$\textcolor{brown}{\mathbf{Z}_B}$ alone neither proves nor rules it out.

### An unloaded unit with a floating neutral

Take a wye–wye bank with **no** no-load shunt, an unearthed from-side neutral
terminal that no other device is connected to, and nothing connected to the to
side. All coil currents are zero, so
the neutral's current balance holds for **any** neutral voltage: the neutral
voltage is undetermined, with or without leakage.

A no-load shunt removes the ambiguity. The excitation current of each to coil
is supplied through its leg, so the from coil currents are
$\textcolor{blue}{J^{\text{fr}}_{k}}=\textcolor{brown}{Y_{0,k}}\textcolor{blue}{V^{\text{to}}_{k}}/\textcolor{red}{N}$,
and their sum must vanish at the unearthed neutral. For equal shunts and an
ideal unit this places the neutral at the centroid of the phase voltages. The
same holds in a physical bank, where the magnetizing branches set the neutral.
Earthing the neutral, a delta winding on the same legs (see the
[ungrounded wye](wye_delta.md#Lossless-limit) of a wye–delta unit), or a load
also fixes it.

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

## Implementation in BMOPFTools

The engine follows the reading in §2. Absent `r/x_neutral` fields stamp no
branch. An explicit `r_neutral = x_neutral = 0` grounds the side's return
terminal solidly: the OPF and the passive Ybus treat that terminal as perfectly
grounded, $V=0$ with a free current to earth, exactly as if the bus listed it
in `perfectly_grounded_terminals`. A field present with its partner absent
reads the partner as zero. A finite impedance needs a neutral to ground: on the
delta side, or on a side whose map has no shared neutral terminal, the OPF
build and the passive Ybus both refuse it, and validation reports
`E.DOM.XFMR_NEUTRAL_UNSUPPORTED`. A zero there grounds nothing and is
accepted. The neutral is found by the case's declared terminal roles in every
builder. Regulators and `n_winding` units have no internal grounding branch;
`from_dss` turns an imported winding `rneut` on an `n_winding` unit into a
grounding shunt, or for a zero into a perfectly grounded terminal. The engine also holds the
neutral terminal of a **voltage-source bus** at zero volts, so a wye winding
connected directly to a source bus is never ungrounded there.

The engine checks the following situations.

| Situation | Where it is caught | Code |
|---|---|---|
| an isolating transformer with zero leakage reactance (informational: well posed on its own) | validation | `I.DOM.XFMR_IDEAL` |
| a two-winding isolating transformer that states no series resistance, or a `center_tap` arm or `n_winding` winding without one (read as zero) | validation | `W.DOM.XFMR_RESISTANCE_ABSENT` |
| ideal `single_phase` row implied by other ideal elements or fixed voltages, at a fixed tap or at a ratio within the range of a free tap | validation and model build | `E.INT.IDEAL_LOOP` |
| the same for the regulator subtypes | validation and model build | `E.INT.IDEAL_LOOP` |
| a loop that a regulator's bond closes with a closed switch, a zero-impedance line or an ideal transformer, at a fixed or free tap | validation and model build | `E.INT.IDEAL_LOOP` |
| ideal `wye_delta` or `delta_wye` row implied by other ideal elements or fixed voltages, at a fixed tap or at a ratio within the range of a free tap | model build | `E.INT.IDEAL_LOOP` |
| `center_tap` at a fixed tap: both arms zero, the LV arm zero, or the singular star, in parallel with another ideal path | model build | `E.INT.IDEAL_LOOP` |
| `n_winding`: a real zero-leakage mode of $\textcolor{brown}{\mathbf{Z}_B}$ whose voltage relation is already implied (two delta windings coupled without leakage; ideal units in parallel) | model build | `E.INT.IDEAL_LOOP` |
| center-tap or n-winding leakage reactance matrix with a negative eigenvalue | validation | `W.DOM.XFMR_X_NOT_PSD` |
| downstream neutral of an open-delta bank with no explicit path | provenance analysis | `E.PROV.FLOATING_NEUTRAL` |
| a neutral impedance with no neutral to ground (delta side, side without a neutral, regulator or `n_winding` unit) | validation, model build and Ybus | `E.DOM.XFMR_NEUTRAL_UNSUPPORTED` |

The check is **sufficient, at model build, for the rows listed**; it is not a
general test of well-posedness. It does not cover the free tap of a
`center_tap` unit, zero-leakage modes of
$\textcolor{brown}{\mathbf{Z}_B}$ that exist only with complex coefficients,
the unloaded floating-neutral case, or a missing ground reference. Parallel regulator
bonds, and a bond between two earthed terminals, are resolved rather than refused:
the redundant bond carries no current. Where a bond closes a loop with a switch or
line, `fix_case` can remove the redundant conductor
(see [Step-voltage regulator](single_phase_autotransformer.md#Implementation-in-BMOPFTools)).

A zero-leakage relation that arises from **cancellation** (the center-tap
singular star, a singular nonzero $\textcolor{brown}{\mathbf{Z}_B}$) is
registered only when the input values cancel exactly as written. Each value is
read as the shortest decimal that reproduces the stored number, so
$-1.8\ \Omega$ and $0.4\ \Omega$ at 360/120 V cancel although their binary
representations do not. A numerical rank test only selects the formulation: a
unit whose leakage merely comes close to cancelling (a common-mode impedance of
$10^{-9}\ \Omega$, say) is built from the eliminated equations and is **not**
reported, even in parallel with an identical unit, where the sharing is then
badly conditioned. Values computed upstream, such as ohms converted from a
percentage, rarely cancel exactly and fall in this unreported class.

The admittance builders invert a leakage, so they reject ideal couplings: the
element exporters (`transformer_yprim`, `nwinding_yprim`) and the network
assemblies `ybus_passive` and `ybus_linearized`, which also reject a leakage at or
below their cutoff. `ybus_augmented` keeps ideal couplings as bordered constraint
rows.
