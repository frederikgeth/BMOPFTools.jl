# Optimal power flow

This page describes the optimal power flow (OPF) model that BMOPFTools builds:
the formulation choices, the variables, and the constraints each network
element contributes. Read it to interpret a result or a dual, to compare the
model with another tool, or before extending the formulation. To run a solve,
set solver options or add your own constraints, see
[Run, control and extend an OPF solve](howto_opf.md); for the transformer rows,
see [Transformers](spec/transformer.md) and the subtype pages it lists.

The IEEE PES Task Force on Benchmarking Multiconductor OPF for Distribution
Systems (BMOPF), whose data model this package implements, organizes its
benchmarks around representing distribution network physics accurately rather
than around one objective. Generation cost minimization with explicit
operational bounds is a convenient starting point, because its objective and
feasibility conditions are easy to compare across solvers. With fixed demand
and one uniform non-negative price on every real-power injection, minimizing
total injection is equivalent to minimizing real losses. That special case
does not imply uniqueness or global optimality in this nonconvex formulation.
The same network physics underpins other distribution problems: maximum load
delivery, conservation voltage reduction (CVR), dynamic operating envelopes
(DOEs) for distributed energy resources, and distribution system state
estimation (DSSE).

These problems share a conductor-level representation of an unbalanced
network, subject to a selectable set of bounds, rather than an objective. So
voltage bounds, current limits and power constraints are optional in the data
model: different formulations activate different subsets of the feasible
region.

The engine is a four-wire rectangular current–voltage formulation, shipped as
a Julia package extension that loads with JuMP. [`solve_opf`](@ref),
[`solve_pf`](@ref), [`initialize_opf_model`](@ref) and
[`build_opf_model`](@ref) work on a copy of their input, normalized with the
same ingest steps as [`parse_bmopf`](@ref): legacy-field migration, terminal
roles, Yd/Dy leakage assignment, and explicit `no_load_shunt` records. Passing
an already-parsed case is therefore safe, and the caller's dictionary is never
modified. A transformer that declares both a combined Yd/Dy impedance and split
winding impedances raises `ArgumentError`. Normalization is not validation:
use the validation APIs and independent solution checks for that.

A full mathematical derivation is in `docs/math-model.tex` in the repository.

## Formulation principles

The formulation follows seventeen design choices:

1. **Explicit current and voltage variables, as needed.** Both terminal
   voltages and branch currents are variables. This lets the model represent
   parallel lines, meshed networks and zero-impedance sections without a
   small-ε impedance: each parallel branch carries its own current, loops close
   through KCL, and a jumper collapses to `V_fr = V_to`.
2. **Prefer impedance form for series voltage drops.** Lines use `ΔV = Z·I`,
   so exact zero series impedance needs no inverse. Transformer builders also
   retain explicit equations at their supported ideal limits. One deliberate
   exception is a fixed-tap center-tap transformer with nonzero leakage arms:
   its coupled primitive-admittance stamp preserves winding coupling; free taps
   or zero arms use its quadratic T-model branch. Shunts and line π-halves
   use `I = Y·V`. A DC conductor has a scalar resistance, so it uses `i = ΔV/r`
   for nonzero `r` and `V_fr = V_to` for `r = 0`. A lossless line (`R = 0`, nonzero `X`) has finite
   impedance and admittance; losslessness alone does not make admittance singular.
3. **Prefer expressions for derived quantities; lift deliberately.** Powers,
   voltage differences, and averages normally remain expressions. An auxiliary
   variable and its defining equality add model size, but do not by themselves
   imply linear dependence. *Deliberate exception:* the
   two-port transformer builders (YY, Yd/Dy, `center_tap`) and the DC resistive
   branch keep explicit per-winding current **variables** pinned by linear
   equalities, so that current limits (`i_max`) and the result writer have a
   first-class handle on each physical winding current. Apparent-power and
   magnitude lifts are further deliberate exceptions, discussed below.
4. **Idealized components are represented as such.** An ideal switch is
   `V_fr = V_to`, an ideal transformer is `V_fr = N·V_to`, and a lossless shunt
   is a pure susceptance, rather than an approximation with a small ε (see
   [Zero impedance](dev/opf_engine.md#zero-impedance)).
5. **A variable number of terminals per bus.** Voltage variables and a KCL
   equation are declared at every terminal a bus has. There is no fixed slot
   count, and buses of different widths connect in one model.
6. **Every phasing, mixed freely.** Single-phase, split-phase, three-wire (no
   neutral), and three-phase-plus-neutral are all first-class and coexist in a
   single case study, because state is keyed per `(bus, terminal)` with no
   global phase count. The engine's modeled scope is up to three phases and a
   neutral (four wire).
7. **Bounds are optional: use them if present, never derive one from
   another.** Voltage, current, and apparent-power limits are all optional in the
   data model, and different problem formulations activate different subsets of
   the feasible region. A constraint is stamped only from data that is actually
   present; the engine never derives a current bound from a power bound (or vice
   versa), because a case may carry one, both, or neither by design. It does
   combine declared limits into a redundant box on a line's series current,
   computed from `i_max` and the voltage caps, which removes no feasible point
   (principle 11). These limits are OPF constraints. By default a power flow does
   not enforce them, and the solution check reports a violation instead.
8. **Respect evaluation domains and distinguish smoothing from lifting.** The
   exact magnitude `√(x²+y²)` has no unique gradient at the origin. An *implicit
   square root*, `u ≥ 0` with `u² = x²+y²`, has polynomial rows, but its defining
   row has zero gradient when all three variables are zero. Lifting alone does
   not cure that degeneracy; voltage-dependent loads need the domain treatment
   below. A droop or saturation curve is never stamped as a hard `max`/`min`. By
   default its kinks are smoothed with a softplus; the other smooth encodings
   are the logistic (`:swish`) and the quadratic and cubic splines. Two encodings
   do not smooth: `:complementarity` states the exact law, and `:convex_hull`
   relaxes it to a convex set that contains the curve, so its solution can lie
   off the curve (see [Droop curve encodings](relu_softplus_encoding.md)).
9. **Use low-degree lifts where they help the formulation.** An auxiliary
   variable and its defining equation can replace quartic or rational
   expressions with quadratic rows. This changes sparsity and model size; it
   does not guarantee a faster or better-conditioned NLP. Apparent power is
   bounded through aux `p, q` with
   `p² + q² ≤ s²` (not a quartic in voltage × current); a free tap's reciprocal
   is an aux variable pinned by `n · n⁻¹ = 1` (not a rational term); the
   voltage-dependent load uses W/s lifts when positive voltage is certified,
   with a logarithmic-domain fallback otherwise.
10. **Solve what has a meaning; reject what has none.** If the equations are
    well defined for a value, the engine applies it as given, even when no
    physical component has that value, and validation reports it as a warning. A
    negative resistance or shunt conductance is Ohm's law with that value
    (`W.DOM.DC_R_NEGATIVE`, `W.PROV.NONPASSIVE`, `W.PROV.NEGATIVE_G`), and a zero resistance is an ideal conductor
    (principle 4). A value from which no model follows raises an error when the
    model is built: a missing or non-finite resistance, a missing or zero nominal
    voltage of a transformer winding, or a negative line length. Structural ideal-conductor
    cycles, including parallel edges and self-loops, are rejected as well,
    because they leave a circulating current undetermined. These checks are not a
    complete well-posedness or rank test. The cycle check follows coefficient
    resolution and native builder ownership; it is not a general Jacobian-rank
    certificate. A control setting the engine cannot apply as declared, such as a
    Volt-var curve on a `THREE_LEG` inverter, is refused too: solving without it
    would describe a different device.
11. **Prefer a hard variable bound; scale the constraint that is left.**
    Interior-point solvers enforce variable bounds more tightly than general
    nonlinear constraints: Ipopt relaxes a bound only by its
    `bound_relax_factor`, but holds a constraint only to the absolute
    `constr_viol_tol`. So where a valid, looser box bound on a current variable
    exists, it is stamped in addition to the magnitude constraint. Switch,
    generator and transformer-winding currents get this box; a line's series
    current gets it only when hard voltage bounds make a valid box available
    (see [Lines](#Lines)); IBR currents get none. Ipopt's relaxation and
    tolerances are absolute amounts in model coordinates, and a rating can be
    far below one per unit at a large power base, so limits are scaled as
    follows:
    - A cap on a current, an apparent power, or the neutral, negative-sequence or
      zero-sequence voltage is written as `(a/lim)² + (b/lim)² ≤ 1` rather than
      `a² + b² ≤ lim²`.
    - The unbalance limit `|V₂| ≤ u·|V₁|` is squared and divided by `u²`. An
      absolute relaxation δ of the undivided row would admit a ratio of about
      `√(u² + δ)` in per unit, which is at least `1e-4` for `δ = 1e-8`, however
      small `u` is.
    - A generator P/Q bound row is divided by the device's largest power rating,
      an IBR row by the largest rating of its coil, and a voltage-source row by
      the largest P/Q bound of its phase. The relaxation past an active bound is
      then `1e-8` of that rating rather than `1e-8` of the power base (0.01 W
      past a zero bound at 1 MVA).

    `test/opf_bound_relaxation_tests.jl` checks the overshoot of the caps and the
    power bounds at large bases. A zero cap in the first two groups becomes
    component equalities, because a squared row at zero has no gradient at any
    feasible point. The phase-to-ground, phase-to-neutral, phase-to-phase and
    positive-sequence voltage bounds are not divided by their limit: they are
    stamped as `|V|² ≤ lim²`, which is of order one in per unit but `lim²` in
    volts squared in an SI model. For a limit near nominal voltage, Ipopt's
    relaxation is then already about `1e-8` of the limit or less in both modes.
    This is the constraint-scaling companion to the variable scaling in
    [Units and scaling](#Units-and-scaling).
12. **The formulation is nonconvex; the start is deterministic.**
    AC power-flow equations can have multiple roots, and AC OPF can have multiple
    stationary points and locally optimal solutions. A local interior-point method
    follows a start-dependent trajectory; it is not a nearest-solution algorithm.
    Voltages, the currents of loads, generators, IBRs and Yd/Dy windings, and the
    auxiliary power variables are therefore initialized from a physically
    motivated, deterministic guess: canonical 120° phase angles, anti-phase
    split-phase legs, delta-loop voltage propagation, and `I = conj(S)/conj(V)`
    current seeding. Line, switch, source and ground currents get no start value.
    The same case and software therefore start from the same point,
    and the start avoids phase-mapping and voltage-level mistakes. It does not
    certify which basin was selected, that
    the point is locally or globally optimal, or that it lies on the operational
    voltage sheet. Those are separate validation questions (see
    [Warm-start initialization](#Warm-start-initialisation) and
    [Trusting the solver](bounds/solver_trust.md)).
13. **One sign convention, and results are recomputed with it.** A single
    convention is fixed and applied to *every* element type — current into a bus is
    positive in KCL, apparent power is `S = V · conj(I)`. The result writer derives
    every reported quantity (per-element power, losses, terminal currents) from the
    *same* expressions the constraints are built from, never from an independent
    re-derivation that could drift out of sync with the model. A quantity reported
    with the opposite sign to its own constraint would be an error that a feasible
    solve never reveals.
14. **Write each row in the physical quantities of the component.** A row uses
    the voltage across a coil and the current through it, in the form it has in
    volts and amperes. Per-unit and custom scalings then change only the
    coefficients, and where two sides use different power bases, their ratio
    enters as an explicit factor. No row contains a `√3` that comes from the
    choice of units or scaling. A `√3` belongs to reading the data: an
    `n_winding` record declares each winding's coil voltage as `v_nom`, whereas a
    Yd/Dy transformer declares phase-to-phase voltages on both sides, so its
    wye-coil voltage is `v_nom/√3`. That conversion happens once, when the ratio
    of the two coil voltages is formed; the rows, the start values and the nodal
    admittance all use that ratio. The `√3/2` in the symmetrical-component rows
    is part of that transform.
15. **Take structure from static data only.** A constraint is omitted as
    redundant only when rows already in the model imply it algebraically from
    static data (see [Dependent equality rows](@ref opf-dependent-rows)). A value
    supplied as a live parameter may change on a re-solve, so its current value
    does not decide which rows exist or how a row is scaled. Equal static lower
    and upper bounds on a generator or IBR power become one equality rather than
    two inequalities with no interior; voltage-source P/Q bounds keep both rows.
16. **Name the rows and report duals in physical units.** Rows are registered
    under a stable key, and a row stamped divided by a power rating or by `u²`
    records that scale, so that [`opf_physical_dual`](@ref) returns the dual of
    the undivided row in SI units whatever scaling the solve used. A few
    rows have no key, such as those that define a generator's auxiliary powers.
17. **The neutral and earth are part of the circuit.** A neutral conductor has its
    own voltage, KCL equation and, where the data gives one, current limit. It is
    at zero volts only where it is grounded. Earth is an explicit return path: a
    grounded terminal keeps its KCL equation, and its current into earth is a
    reported variable. The one implicit path is the ideal earth connection of a
    wye device without a neutral in its `terminal_map` (see
    [Earth, grounded terminals, and return paths](@ref opf-earth-reference)).

For the implementation choices, supported inputs, and return shapes of the
shared building blocks, see the [formulation helper guide](@ref opf-formulation-helpers).

These principles were inspired by the IVR-EN formulation in
[PowerModelsDistribution](positioning.md) and by Claeys et al.'s four-wire OPF
paper ([ref. 6](references.md#refs)), and generalize them to the terminal
counts, phasings and devices listed above.

---

## Mathematical model

### Network representation

The network is a graph of buses $i \in \mathcal{B}$, each with its own ordered
terminals $\mathcal{N}_i$; the [notation page](spec/notation.md) defines the sets,
and the terminal maps ([Terminal names and maps](spec/notation.md#Terminal-names-and-maps)).
The neutral terminal of a bus is its `neutral_terminal` field if set, else the
neutral the case declares in `terminal_conventions` (declared roles are
authoritative: a terminal declared as a phase is never a neutral because of its
name), else, for a case that declares no roles, a terminal named `n`/`N`
(case-insensitive) or the reserved import label `n_ref`; see
[Terminal-role conventions](conventions.md#Terminal-role-conventions). The
terminals that are not the neutral are the bus's phase terminals.

When the case declares terminal roles, a bus that carries no declared neutral
label has **no neutral**, whatever its terminals are called. On such a bus every
listed terminal (other than a declared earth conductor) is a phase and indexes
the per-phase bound arrays; `vn_max` and the phase-to-neutral limits `vpn_*` are
skipped; sequence and unbalance quantities use the phase-to-earth phasors; and a
voltage source on the bus has no neutral for the engine to ground. The analysis,
case-preparation and solution-checking functions resolve the neutral the same
way, including for a network that was not read through `parse_bmopf`.

#### [Earth, grounded terminals, and return paths](@id opf-earth-reference)

Every voltage in the model is measured against one common reference, **earth**
(remote ground, 0 V). Three rules decide how a conductor relates to it, and
so where return current flows.

**1. A perfectly grounded terminal is tied to earth by an ideal conductor.**
The set of grounded pairs $\mathcal{G}_\text{nd}$ contains

- every terminal a bus lists in `perfectly_grounded_terminals`,
- the **neutral terminal of every voltage-source bus** (see
  [Voltage sources](#Voltage-sources)), and
- every **transformer neutral with an explicit zero grounding impedance**
  (`r/x_neutral_* = 0`, a solid internal earth; see
  [Transformer models](transformer_models.md)).

A grounded terminal keeps its voltage variables, fixed to zero, and keeps its
KCL equation. What makes it a *ground* rather than a dead end is a free
**earth-injection current** $\textcolor{blue}{I^{\text{gnd}}_{i,p}}$ (`cr_gnd`, `ci_gnd`):
whatever the connected branches push into the node flows on into earth. That
current is reported per terminal under `result["ground"]`.

**2. A terminal that is not grounded floats.** Its voltage is a free variable
determined by KCL. A neutral conductor grounded only at the substation therefore
shows a neutral-to-earth voltage along the feeder, as it does in the field.

**3. A wye-connected device without a neutral in its `terminal_map` is
referenced to earth.** This applies alike to WYE loads, generators and
capacitors, and to
the wye windings of `single_phase`, `wye_delta`, and `delta_wye` transformers.
Its coil voltage is the phase-to-earth voltage and its return current leaves
through an *implicit ideal earth connection* that appears in no KCL equation.
In power-engineering terms, a three-terminal wye map describes a **solidly
grounded star** (Yg), not a floating star.

!!! warning "A three-terminal wye map is Yg, with the zero-sequence path that implies"
    A solidly grounded star point carries zero-sequence current. A `wye_delta`
    unit whose wye map is `["a","b","c"]` therefore behaves as a grounding
    transformer on that side. To model an **ungrounded** star, give the bus an
    ungrounded neutral terminal and include it in the terminal map: the star
    point then floats and the phase currents must sum to zero through it. To
    model an **impedance-grounded** star, do the same and connect the neutral to
    earth through a `shunt` (or the transformer's `r/x_neutral_*` fields).

---

### Variables

The primary unknowns are the real and imaginary parts of the terminal voltages
and of one current per conductor or coil of each element. The
[notation page](@ref notation-code-map) lists each quantity, its symbol, and the
key under which a staged model holds it; element pages add auxiliary power and
magnitude variables where a lift keeps the rows quadratic. By default the model is built in **per-unit**
working coordinates and results are converted back to SI (V, A, W); see
[Units and scaling](#Units-and-scaling) for the bases and the SI alternative.

Three choices shape the variable set:

- A line has one independent series current per conductor: the to-side current
  is the expression $-\textcolor{blue}{I^{\text{s}}_{\ell,k}}$, not a variable.
- Load, generator, IBR and source currents cover the **phase conductors only**;
  their neutral return current is implicit in KCL.
- A free transformer tap adds one real variable, the effective ratio, per free
  tap (two for an open-delta bank, plus a reciprocal for a Yd/Dy unit; see
  [Continuous tap optimization](@ref transformer-tap-optimization)), and a case
  with a DC side adds DC node voltages and DC branch, converter, load and source
  currents (see [DC networks](spec/dc.md)).

The [earth reference](@ref opf-earth-reference) above and the
[feasibility relaxation](#Feasibility-relaxation) write the real and imaginary
parts separately: $v^r_{b,t}, v^i_{b,t}$ for the voltage
$\textcolor{blue}{U_{i,p}}$ at bus $b=i$, terminal $t=p$, and $c^r, c^i$ with a
superscript for each current: $c^{\text{gnd}}_{b,t}$ is the earth current
$\textcolor{blue}{I^{\text{gnd}}_{i,p}}$, and $c^{r,\varepsilon}_{b,t}$ a
feasibility slack. The set $\mathcal{G}_\text{nd}$ there is the grounded set
$\mathcal{M}^{\emptyset}$, and $\kappa^r_{b,t},
\kappa^i_{b,t}$ are the real and imaginary parts of the KCL accumulator
$\textcolor{blue}{I^{\Sigma}_{i,p}}$ of [Kirchhoff's Current Law](#Kirchhoff's-Current-Law).

---

### Units and scaling

The data model is always in **SI** units, but by default the OPF is built and
solved in a **normalized per-unit copy** (`per_unit=true`). It uses a system
base `s_base` (VA, default `1e6`) with per-bus voltage bases, then converts
results back to SI. Pass `per_unit=false` to build the numerical model directly
in volts, amperes, ohms, and watts. This section states how the engine assigns
the bases. [Solver coordinates explained](@ref scaling-explained) derives why
they are related as they are, and [Choosing a scaling mode](@ref scaling-modes)
compares the modes.

**How voltage bases are assigned.** A voltage base is a coordinate scale for a
*conductor*, so every bus joined by copper must share one:

1. Buses joined by lines, closed switches, or galvanically continuous transformers
   (`single_phase_autotransformer`, `open_delta_regulator`) are grouped into
   **galvanic zones**. A regulator belongs here because its two bus records are
   bonded through a shared bushing, and its model uses the dimensionless
   `tap_ratio`, never a nameplate voltage pair.
2. The zone containing the first voltage source takes that source's
   [nominal voltage](@ref source-nominal-voltage) as its base, not its set-point
   `v_magnitude`. "First" is the first in the order of the source ids, leaving
   out sources fixed at zero volts. `opf_bases(ctx).v_base_source` records the
   source, both voltages and where the nominal came from. A custom
   [`OpfScaling`](@ref) policy fixes the bases explicitly.
3. The base changes only across an **isolating** transformer, by the ratio of
   the per-conductor nominal voltages its two windings imply:
   $V_\text{base,to} = V_\text{base,fr}\cdot
   \dfrac{V^\text{nom}_\text{to}/k_\text{to}}{V^\text{nom}_\text{fr}/k_\text{fr}}$.
   Zones the source cannot reach inherit the source base.

A base belongs to a conductor, while a winding's nominal voltage belongs to its
coil, so the factor $k$ states where the coil is connected:

| Coil | $k$ |
|:--|:--|
| Between a phase and a neutral or earth terminal; a wye winding of an `n_winding` unit; one leg of a center-tap secondary | 1 |
| Between two phase terminals, such as the 11 kV side of a rural single-phase service or of a SWER isolating unit; a three-terminal delta winding of an `n_winding` unit | √3 |

`wye_delta` and `delta_wye` units give both nominal voltages phase to phase, so
the factor cancels.

The engine reads $k$ from the winding's connection and the
[roles of its terminals](conventions.md#Terminal-role-conventions), taking two
phase conductors to be 120° apart. Some cases show that this does not hold, or do
not settle it. The engine then uses the plain ratio
$V^\text{nom}_\text{to}/V^\text{nom}_\text{fr}$ and
records the winding in `opf_bases(ctx).v_base_assumptions`, with a `reason`:

| `reason` | The case |
|:--|:--|
| `split_phase` | The coil ends at a leg of a split-phase service: an outer terminal of a center-tap secondary, or one of two phases of a service whose coils to the neutral share a primary coil. This includes every coil between two phases that ends at a leg of a high-leg delta bank. A phase that sources on its bus declare at an angle more than 15° away from 120° to another phase counts too |
| `earthed_phase` | A phase conductor of the buses that lines, closed switches or regulators join to the winding by more than a neutral is held at earth: by a perfectly grounded terminal, a source at zero volts, a line to a grounded terminal, or a shunt more than ten times as strong as the weakest on the other phases, where no source feeds these buses and windings to a neutral or earth use at most one of its phases. Examples are a corner-grounded delta and a coil with one end earthed |
| `series_winding` | The unit has two two-terminal windings on the bus, not both to a neutral or earth, as in a zig-zag leg, so each carries part of a phase voltage |
| `unresolved_roles` | A terminal has no single phase, neutral or earth role |
| `inferred_roles` | The case declares no `terminal_conventions`, and a terminal label other than `a`, `b`, `c`, `1`, `2`, `3` would count as a phase, although it may be a return conductor |

A recorded base is usable but may be off. On 120/240 V legs, a 240/24 V unit
gets a far base of 12 V, half its nominal voltage. Angles are not traced through
transformers, so a two-phase supply that two units make from a three-phase system
is not recognized: with 90° between its phases, a coil between them gives a base
that is $\sqrt{3/2}$ times the nominal voltage (29.4 V for 24 V), without a
record. Neither are split-phase legs that each pass through a further isolating
unit (20.8 V for 24 V).

In two situations the plain ratio would have been right and the $\sqrt3$ is not,
again without a record:

- Two line-to-neutral units on two phases of a three-phase system, one of them
  with reversed polarity, make an open-wye supply whose phases are 60° apart. A
  120/24 V unit between those phases gets a base of 41.6 V instead of 24 V. To the
  engine its primary looks like any coil between two phases of a three-phase
  system.
- A shunt alone earths one phase, but the condition in the table for
  `earthed_phase` is not met, because a source feeds the buses or windings to a
  neutral or earth use two or more phases.

A base chooses coordinates, so an unsuitable one does not enter the physics. It
does rescale whatever is given per unit of the base, such as the optional
[study floor](#Feasibility-relaxation).

Each transformer's nominal voltages are then divided by the base of *its own*
side. When the two zone bases stand in the ratio of step 3, the per-unit nominal
voltage of each winding is a multiple of its own $k$, by the same multiple on
both sides. That is not always possible. When two transformers of unequal
ratio feed the same low-voltage zone (a mesh closed across, say, an 11/0.240 kV
and an 11/0.252 kV unit), the zone keeps the base it received first (among
parallel two-winding units of one subtype, from one whose factors are decided, and
then from the one with the higher per-conductor ratio)
and the second transformer carries a per-unit ratio different from one. The
circulating current that the ratio mismatch drives around the loop is retained,
and the per-unit and SI models describe the same physics.

The derived bases follow from $V_\text{base}$ and $S_\text{base}$:
$I_\text{base} = S_\text{base}/V_\text{base}$,
$Z_\text{base} = V_\text{base}^2/S_\text{base}$,
$Y_\text{base} = S_\text{base}/V_\text{base}^2$.

This is the classic per-unit mode. SI, custom voltage bases, and power bases
that change across isolating transformers are selected with
[`OpfScaling`](@ref) through the `scaling_policy` keyword; see
[Choosing a scaling mode](@ref scaling-modes).

---

### Objective

Minimize total active-power generation cost **rate** (linear in active power;
bilinear in generator/IBR voltage-current variables):

```math
\min \sum_{e \in \mathcal{G}\cup\mathcal{S}\cup\mathcal{V}} \sum_{k}
  \frac{\textcolor{red}{c_{e,k}}}{1000}\,
  \mathfrak{R}\bigl(\Delta\textcolor{blue}{U_{e,k}}\,\textcolor{blue}{I_{e,k}}^{*}\bigr),
```

summed over generators, voltage sources and IBRs, where
$\textcolor{red}{c_{e,k}}$ (currency/kWh) is the **per-phase** energy price (the
`cost` field is a vector with one entry per phase term, indexed by $k$),
$\textcolor{blue}{I_{e,k}}$ is the element's current of coil $k$ (the IBR coil
current $\textcolor{blue}{J_{r,k}}$), and $\Delta\textcolor{blue}{U_{e,k}}$ is the
coil voltage: phase-to-neutral for WYE, phase-to-earth for a WYE map without a
neutral, line-to-line for DELTA (see
[Generators: realization](spec/generator.md#Realisation)). Division by 1000
converts the active-power expression from W to kW, so the snapshot objective has
units currency/h. To obtain currency over a time interval,
multiply this rate by the interval duration in hours — the
[units, bases & economics tutorial](tutorial_units.md) reconstructs this
objective by hand from a solved result and prices a full day.

Generation cost is only the default. To minimize losses, unbalance, voltage
deviation, or a weighted combination, build the model with
`add_objective = false` and compose an objective from the building blocks in
[Choosing an objective](@ref objectives).

---

### [Current vs. apparent-power limits](@id Current-vs-apparent-power-limits)

Every element that carries a thermal/loading limit supports **both** a current
limit and an apparent-power limit, and both are enforced natively when present:

| Element | Current limit | Power limit | Preferred |
|---|---|---|---|
| Line / cable | `i_max` (per conductor) | `s_max` (per conductor) | **current** |
| Switch | `i_max` (per conductor) | `s_max` (per conductor) | **current** |
| Generator / IBR | `i_max` (per conductor circle) | `s_max` (per-phase circle) | power (nameplate) |
| 2-winding transformer (+ regulators) | `i_max_from`/`i_max_to` (per winding) | `s_rating` (nameplate; enforced by the OPF whenever supplied, reported by the power flow) | **power** (nameplate); regulators prefer current |
| n-winding transformer | per-winding `i_max` | per-winding `s_max` rating | power (per winding) |

Declaring both on a line, switch, generator or IBR triggers the audit finding
[`W.RED.DUAL_THERMAL_LIMIT`](findings.md). The check reads the element's own
fields only, so a limit inherited from a linecode is not counted, and
transformers are not checked. The pair is not mathematically redundant (see
the warning below), but it is usually redundant in engineering terms: a device
has one thermal limit, and two declared rows normally mean one was derived
from the other. The physics of each element decides which representation is
the source of truth:

- **Lines and cables** are limited by conductor heating, which the manufacturer
  specifies in amperes — current is the physical driver, so `i_max` is preferred.
- **Transformers** have their nameplate stated in **kVA**; together with the
  rated voltage it sets the rated current of each winding. A cap
  `|V·I*| ≤ S` evaluated at the actual voltage admits more than rated current
  when the voltage is below rated; `i_max_from`/`i_max_to` are the
  current-based alternative. A supplied `s_rating` (see
  [transformer models](transformer_models.md)) is **always
  enforced** by the OPF as an apparent-power cap on the coils of **one**
  winding (and, for `center_tap`, on each half winding), alongside the
  `i_max_from`/`i_max_to` current cones when present; `solve_pf` reports the
  same coil powers without capping them.
  Which winding, and what share of the nameplate each coil receives, depends on
  the subtype — see the per-subtype table in
  [Nameplate rating as a loading cap](@ref transformer-nameplate-cap). For `n ≥ 3` windings the cap is a per-winding `s_max`
  rating. One consequence to keep in mind: a from-side coil carries **load +
  losses**, so at exactly-rated delivery a from-side cap binds slightly *below*
  the secondary nameplate throughput (by the loss margin). An absent `s_rating`
  leaves a two-winding unit **uncapped**; remove the field to optimize a
  transformer with no loading limit.
- **Regulators** (autotransformer / open-delta) are a subtlety: their true limit
  is the **tap-changer (series-winding) current**, and the kVA is only defined at
  a reference voltage — so, unlike bulk transformers, regulators lean toward
  current. Both are still accepted and enforced.

Two problems make power limits treacherous, and are why current is preferred for
conductors:

1. **The neutral degeneracy.** An apparent-power limit needs a voltage reference.
   For a neutral conductor referenced to a grounded node, that reference voltage
   is ≈ 0, so `S = V∘I* ≈ 0` — the power cap is *vacuous* even while the neutral
   current overheats the conductor. A per-conductor `s_max` with a neutral entry
   is flagged [`W.DOM.POWER_LIMIT_NEUTRAL`](findings.md). A current limit has no
   such failure mode: the neutral is a current-carrying conductor with its own
   ampacity, and can carry *more* current than the phases under unbalance.
2. **The reference ambiguity.** `S = U∘I*`, but relative to *what* `U`? For
   lines/switches the engine uses **ground-referenced per-conductor** power
   ($\textcolor{blue}{S_k} = \textcolor{blue}{U_k}\,\textcolor{blue}{I_k}^{*}$, $\textcolor{blue}{U_k}$ to ground) — the direct analogue of the
   per-conductor current limit. Phase-to-ground, phase-to-neutral, and
   phase-to-phase references coincide only when the neutral is grounded and
   undisplaced; they diverge otherwise. (Generator/IBR power circles use the
   device's connection reference — phase-to-neutral for WYE, line-to-line for
   DELTA — see [Generators: realization](spec/generator.md#Realisation).)

**Precedence.** For lines the rating source is, in order, the **line's own
override → its linecode → unconstrained**; the same precedence applies
independently to `i_max` and `s_max`. Augmentation can convert a power limit into
an equivalent current limit for lines/switches (`I = S/v_\text{ref}`, exact only
at the reference voltage) via the opt-in `apply_power_to_current` recipe flag;
transformers are never converted (their nameplate stays canonical).

!!! warning "Current and apparent-power limits are not interchangeable"
    Since `|S| = |V||I|`, a conversion
    `I_max = S_max / V_ref` is exact only at the declared reference voltage.
    Away from that voltage it changes the feasible set and can change the active
    set, local minima, and solver basin. Nor is one of two simultaneously
    declared limits necessarily inactive over the whole voltage range: if
    `S_max / I_max` lies between `V_min` and `V_max`, the binding
    representation can switch with voltage. One row is provably dominated only
    after using the relevant voltage bounds and voltage reference to establish
    that ordering throughout the feasible range.

    This distinction matters in computational comparisons. A current-limited
    OPF and an apparent-power-limited OPF are different optimization problems
    unless the equivalence conditions are demonstrated; different
    local-optimum behavior is then a modeling result, not automatically a
    formulation bug.

    None of this makes keeping both rows the safe default. Two rows impose a
    voltage-dependent envelope that matches no real rating. Decide which row is
    the device's source of truth and drop the derived one.

---

### Constraints

Each network element adds its own rows to the model. The rows of each element,
written in the [specification notation](@ref notation-code-map), are on its
specification page under *Implementation in BMOPFTools*:

| Element | What it adds to the model | Page |
|---|---|---|
| Bus | grounding, voltage limits, KCL | [Buses](spec/bus.md#Realisation) |
| Voltage source | fixed terminal voltages, slack current | [Voltage sources](spec/source.md#Realisation) |
| Line | Ohm's law, Π shunts, current and power limits, angle window | [Lines](spec/line.md#Realisation) |
| Switch | voltage coupling or zero current, limits | [Switches](spec/switch.md#Realisation) |
| Shunt | admittance current into KCL | [Shunts](spec/shunt.md#Realisation) |
| Capacitor | susceptance current into KCL | [Capacitors](spec/capacitor.md#Realisation) |
| Load | bilinear power, load model | [Loads](spec/load.md#Realisation) |
| Generator | bilinear power, P/Q box, current and power circles | [Generators](spec/generator.md#Realisation) |
| IBR | bilinear power, control laws, converter rating | [Inverter-based resources](spec/ibr.md#Realisation) |
| Transformer, regulator | ratio, leakage, core shunt, tap, ratings | [Transformers](spec/transformer.md#Realisation), [Regulators](spec/regulator.md#Realisation) and the [subtype pages](opf_transformers.md) |

The subsections below keep the cross-cutting rules: grounding, the input
domain of magnitude limits, the current-limit boxes, and KCL. The element
subsections link to the spec page that holds their equations.

!!! note "Current-limit box bounds"
    Where a magnitude limit $\textcolor{red}{I^{\max}}$ applies directly to a
    current **variable**, such as a switch, generator or transformer winding
    current $\textcolor{blue}{I}$, the implied box
    $-\textcolor{red}{I^{\max}} \le \mathfrak{R}(\textcolor{blue}{I}),\,\mathfrak{I}(\textcolor{blue}{I}) \le \textcolor{red}{I^{\max}}$
    is placed on the variable as well. It follows from
    $\lvert\textcolor{blue}{I}\rvert \le \textcolor{red}{I^{\max}}$ and is
    redundant with the cone, but it bounds the variable from the start, which
    helps the NLP solver. Where the cone limits an expression rather than the
    variable, the box must allow for the difference. A line's cone limits the
    series current plus the Π-shunt current, so its series-current box is
    widened by a bound on the shunt current (see
    [Lines: series-current box](@ref line-current-box)). A transformer winding
    with a no-load shunt also has its cone on an expression; it carries the
    cone only, with no box.

#### Grounding

A grounded terminal is held at earth potential, and its earth current
$\textcolor{blue}{I^{\text{gnd}}_{i,p}}$ is left free (see [Earth, grounded
terminals, and return paths](@ref opf-earth-reference)):

```math
\mathfrak{R}(\textcolor{blue}{U_{i,p}}) = 0, \quad \mathfrak{I}(\textcolor{blue}{U_{i,p}}) = 0
\qquad \forall\, ip \in \mathcal{M}^{\emptyset}.
```

Here $\mathcal{M}^{\emptyset}$ is the grounded set of the
[notation page](spec/notation.md#Grounding), extended by the source-bus neutrals
and the solidly grounded transformer neutrals as described under
[Earth, grounded terminals, and return paths](@ref opf-earth-reference).

#### Voltage sources

A voltage source fixes the phase terminals of its bus to the given phasors,
grounds the neutral of its bus, and closes KCL there with its own slack
current. The rows, the rule that makes the source-bus neutral solidly grounded,
and how to model a supply that is not solidly grounded are in
[Voltage sources: realization](spec/source.md#Realisation).

#### [Magnitude-limit input domain](@id opf-magnitude-domain)

Declared magnitude limits must be nonnegative real values. Negative values and
NaN are rejected, including on inactive native devices. An omitted upper cap or
in-memory Julia `+Inf` means unconstrained; use omission in JSON. Lower magnitude
bounds must be finite. Zero is an exact cap, including on per-winding current
and apparent-power limits. Vector entries must be real; omit the whole field
rather than inserting `nothing`. Positive magnitudes and nominal voltages whose
squares or reciprocal squares cannot be represented in Float64 require rescaling.

!!! note "Zero, absent, and unrated are different inputs"
    Zero is an exact cap; it does not mean disabled or unrated. That includes
    zero n-winding current and apparent-power caps. A supplied
    transformer `s_rating` must be finite and strictly positive because it may
    also define impedance bases; omit it for an unrated supported recipe.

Malformed native transformer maps, unknown subtypes, and unsupported neutral
connections raise errors instead of leaving the device partially unstamped.
Native n-winding transformers require matching positive phase counts and support
`a`/`b`/`c` phase labels and `n` neutral (case insensitive); DELTA has no neutral.

#### Voltage magnitude bounds

A bus bounds the phase-to-ground magnitude of each phase terminal with the
per-phase arrays `v_min`/`v_max`, and caps an ungrounded neutral with
`vn_max`. The rows and the indexing rule are in
[Buses: voltage limits in the OPF](@ref bus-opf-voltage-limits).

#### [Other bus voltage limits](@id opf-bus-limits)

Optional bus fields bound the phase-to-neutral and phase-to-phase magnitudes,
the angle between phases, and the symmetrical components. Their rows, and the
cases in which a limit is skipped, are in
[Buses: voltage limits in the OPF](@ref bus-opf-voltage-limits).

#### Lines

A line adds Ohm's law across its series impedance, its Π-shunt currents to
KCL, current and apparent-power cones at its ends, and an optional angle
window on its phase conductors. The rows, the series-current box and the
neutral exemption from the angle window are in
[Lines: realization](spec/line.md#Realisation).

#### Switches

A closed switch ties the voltages of its two ends conductor by conductor and
leaves its current to KCL; an open switch carries zero current. The rows, the
limits, and the rule that rejects loops of ideal conductors
(`E.INT.IDEAL_LOOP`) are in [Switches: realization](spec/switch.md#Realisation).

#### Standalone shunts

A `shunt` adds the current of its admittance matrix to KCL as an affine
expression in the voltages, with no new variables. See
[Shunts: realization](spec/shunt.md#Realisation).

#### Capacitor banks

A fixed `capacitor` is compiled to a terminal-space susceptance matrix and
added to KCL like a shunt, with no new variables. See
[Capacitors: realization](spec/capacitor.md#Realisation).

#### Loads

A load adds one current per coil and pins the bilinear power of that coil to
its load model. The coil voltages, the model table, and the formulation of
voltage-dependent models are in [Loads: realization](spec/load.md#Realisation).

##### [Squared-voltage-drop variable](@id squared-voltage-drop-variable)

Voltage-dependent load models use a squared-voltage-drop variable when a
positive lower voltage bound is certified, and a log-magnitude variable
otherwise. The domain rules and their warnings are in
[Loads: voltage-dependent models](@ref load-voltage-domain).

#### [Generators](@id generators-section)

A generator adds one current per coil, a P/Q box on the bilinear coil power,
and optional apparent-power and current circles, including a neutral-current
limit for star units. See [Generators: realization](spec/generator.md#Realisation).

#### [IBRs](@id IBRs)

An IBR adds one current per coil, a P/Q box and an apparent-power circle on
the bilinear coil power, optional current circles (with a neutral limit for a
`FOUR_LEG` unit), at most one reactive control law, an optional Volt-Watt cap,
and an optional DC-link balance. The model is stated on
[Inverter-based resources: AC model](spec/ibr/ac_model.md). The rows as the
OPF stamps them, the control laws and the control requests it refuses are in
[Inverter-based resources: realization](spec/ibr.md#Realisation).

##### STATCOMs (D-STATCOMs)

A STATCOM is an IBR with `prime_mover = "STATCOM"`, whose missing bounds
augmentation fills differently. See
[Inverter-based resources: STATCOMs](@ref ibr-statcom).

###### Shared DC link: active power circulation between phases

A `dc_link_coupled` IBR bounds the sum of its coil powers, so it can move
active power between phases. See
[Inverter-based resources: shared DC link](@ref ibr-dc-link).

##### Piecewise-linear droop encoding

The Volt-VAr and Volt-Watt curves are stamped with a smooth hinge, selected by
`droop_encoding`. See
[Inverter-based resources: smoothed droop curves](@ref ibr-droop-encoding).

#### Transformers

A transformer is modeled as an **ideal ratio** between coil voltages, a
**series leakage impedance** carried by the winding currents, and a **no-load
(core) admittance** across one winding. Its coupling and leakage rows are
voltage and current equalities, linear at a fixed tap; a free tap makes them
bilinear. The nameplate `s_rating` and the winding `i_max` limits add
quadratic inequalities.

Three conventions from the rest of this page apply to the equations:

- every transformer current is the current flowing **from the bus into the
  transformer**, so each terminal contributes
  $-\textcolor{blue}{I_{x,i,p}}$ to KCL;
- a wye winding whose terminal map has no neutral is a **solidly grounded
  star** (see [return paths](@ref opf-earth-reference));
- an isolating transformer is the only element across which the per-unit
  voltage base changes, while regulators and autotransformers keep one base on
  both sides (see [Units and scaling](#Units-and-scaling)).

The equations for every subtype — `single_phase`, `center_tap`, `wye_delta`,
`delta_wye`, the two regulator subtypes, and `n_winding` — are on the
subtype pages listed in [Transformer equations in the OPF](opf_transformers.md),
each with a final section on what the OPF builder stamps. Continuous tap
optimization, the current ratings and zero-impedance units are on
[Transformers: implementation](spec/transformer.md#Implementation-in-BMOPFTools).
The supported subtypes, field meanings, nameplate cap, and approximations are in
[Transformer models](transformer_models.md).

#### Kirchhoff's Current Law

KCL is enforced at **every** terminal. Each element adds its signed current,
counted positive into the bus, to a per-terminal accumulator
$\textcolor{blue}{I^{\Sigma}_{i,p}}$, and the real and imaginary parts are set
to zero separately:

```math
\mathfrak{R}(\textcolor{blue}{I^{\Sigma}_{i,p}}) = 0, \qquad
\mathfrak{I}(\textcolor{blue}{I^{\Sigma}_{i,p}}) = 0
\qquad \forall\, i \in \mathcal{B},\ p \in \mathcal{N}_i.
```

At a grounded terminal the accumulator includes the free earth current
$\textcolor{blue}{I^{\text{gnd}}_{i,p}}$, so the row is always satisfiable and
defines the current flowing to earth there. At every other terminal KCL
restricts the solution.

Sign conventions, for conductor or coil $k$ of each element:

| Component | Terminal | KCL contribution |
|---|---|---|
| Line from-side | from terminal | $-\textcolor{blue}{I^{\text{s}}_{\ell,k}}$ (leaves) |
| Line to-side | to terminal | $+\textcolor{blue}{I^{\text{s}}_{\ell,k}}$ (enters, since the to-side series current is $-\textcolor{blue}{I^{\text{s}}_{\ell,k}}$) |
| Load WYE | phase terminal | $-\textcolor{blue}{I_{d,k}}$ (consumed) |
| Load WYE | neutral terminal | $+\textcolor{blue}{I_{d,k}}$ (return; absent if the map has no neutral) |
| Load DELTA | positive / negative terminal | $-\textcolor{blue}{I_{d,k}}$ / $+\textcolor{blue}{I_{d,k}}$ |
| Generator WYE | phase / neutral terminal | $+\textcolor{blue}{I_{g,k}}$ (injects) / $-\textcolor{blue}{I_{g,k}}$ (return) |
| Generator DELTA | positive / negative terminal | $+\textcolor{blue}{I_{g,k}}$ / $-\textcolor{blue}{I_{g,k}}$ |
| IBR | phase (or pair-positive) / return terminal | $+\textcolor{blue}{J_{r,k}}$ / $-\textcolor{blue}{J_{r,k}}$ |
| Switch | from / to terminal | $-\textcolor{blue}{I_{w,k}}$ / $+\textcolor{blue}{I_{w,k}}$ |
| Shunt, capacitor, line Π half | each terminal | $-\textcolor{blue}{I^{\text{sh}}_{k}}$, the affine expression $\textcolor{brown}{\mathbf{Y}^{\text{sh}}}\textcolor{blue}{\mathbf{U}_i}$ (leaves to earth) |
| Grounded terminal | the terminal itself | $+\textcolor{blue}{I^{\text{gnd}}_{i,p}}$ (free) |
| Voltage source | phase / neutral terminal | $+\textcolor{blue}{I_{s,k}}$ (slack injects) / $-\textcolor{blue}{I_{s,k}}$ (return) |
| Transformer | each terminal | minus the terminal current formed from the coil currents $\textcolor{blue}{J^{\sigma}_{x,k}}$ (it leaves the bus into the transformer) |

---

## [Voltage source as current slack](@id source-slack)

The voltage source fixes its terminal voltages **and** closes KCL at the source
bus through its own slack current $\textcolor{blue}{I_{s,k}}$; there is no
separate slack generator. Optional per-phase P/Q bounds make it a bounded grid
connection, and an optional `cost` prices imported power. The power of the
slack, its bounds, its cost, and the check for generators placed at the source
bus are in [Voltage sources: realization](spec/source.md#Realisation).

---

## [Warm-start initialization](@id Warm-start-initialisation)

`solve_opf`, `solve_pf`, and `solve_feasibility_opf` all seed the NLP with a voltage-level- and topology-aware phasor start
without requiring a load-flow pre-solve. The engine assembles one sparse complex
least-squares system from source phasors, grounds, galvanic conductor maps, and
the same ideal zero-current winding equations used by the OPF. It solves that
system in coordinates normalized by each bus's nominal voltage. Consequently a
change among SI, classic per-unit, and a consistent custom policy changes the
numeric `vr`/`vi` coordinates but preserves the complete physical phasor start.

This is deliberately network-wide rather than a bus-by-bus angle rule. A
single-phase lateral inherits the phasor of the *actual mapped parent phase*,
even if the secondary labels it `1`. A center-tap transformer produces equal
magnitude, anti-series legs (θ and θ+180°). Yd/Dy and general WYE/DELTA
`n_winding` units propagate their connection phase shift, including
`delta_roll`, through arbitrary transformer chains. Single-phase and open-delta
regulators contribute their winding and shared-bushing relations.

A line between two terminals of one bus can be a jumper, the only supply of a
terminal, or a shunt written as a line, such as the transformer core shunt of a
network exported by [`to_dss`](@ref) and read back. The start tells them apart by
place and impedance. A line to earth, or between the two ends of a winding, cannot
supply a terminal: it adds a relation only if it is a jumper, that is if `V²/|Z|`
is at least 1 MVA at the bus's nominal voltage `V`. Every other line within a bus
adds one, whatever its impedance. These relations are weighted by the admittance of
the line and yield to the conductors and windings of the network. A weak
canonical three-phase prior only chooses coordinates left free by source and
topology equations, such as a floating delta common mode; it does not impose a
balanced-bus claim. It gives the phases of a bus 0°, −120° and +120° in the order
in which the bus lists them, whatever their names.

A terminal with a neutral label starts at zero volts unless the network relations
say otherwise. So does, with the exceptions below, a terminal that a shunt earths
through a small resistance, whether it has a neutral label or not: at the bus's
nominal voltage, the shunt draws at least 1 MVA and is mainly resistive. The
shunt rule covers a neutral without a label, as in an OpenDSS deck that numbers the
nodes of a bus by position: on a bus with fewer than three phases the neutral is then
terminal `b` or `c`. An unlabeled neutral earthed through a larger impedance, through a
reactor, or through a line within the bus that is not a jumper, still starts at a
phase voltage. `solve_opf` can then return `LOCALLY_INFEASIBLE` for a feasible
case; this was seen in per unit on a single-phase unit on phase b in such a deck,
whose neutral is earthed just above the limit.

The limit of 1 MVA is 53 mΩ on a 230 V bus, below the resistance of an ordinary
low-voltage earthing, so the shunt rule seldom applies at low voltage and an
unlabeled low-voltage neutral usually still starts at a phase voltage. The
nominal voltage of a bus with fewer than three phases and no neutral label can
be off by √3, and the limit then by a factor of three. A bus without a nominal
voltage is taken at 1 in the units of the model, and the limit means nothing
there.

A shunt that large on a phase can be a load. The rule therefore leaves out every
terminal that a line, a closed switch or a common bushing joins to a phase, which
includes the earthed corner of a delta. The second terminal of a two-terminal
winding without a neutral label is either the neutral or another phase. The rule
takes it for a phase if the bus has another such terminal, a labeled neutral or
an earth terminal, or if a phase of the same bus carries a shunt that large. An
actual neutral on such a bus then starts at a phase voltage; any element
connected to earth at the bus, such as a load from phase to earth, gives the bus
an earth terminal. Otherwise the shunt is taken for an earth. If it is in fact a
load, for example the largest of three unequal ones, the start is wrong there,
and a wrong start can lead the solver to a low-voltage solution. A neutral label
on the bus avoids both errors. The test suite compares the solved voltages of
such round trips with OpenDSS; it does not establish that every network reaches
the right solution from this start.

Device currents are seeded so that the bilinear power rows start close to
satisfied rather than at zero current. Constant-power load currents use their
nominal power; generator currents use the midpoint of each finite P/Q box;
Yd/Dy winding currents use the rated magnitude `s_rating / (3·|V|)` in phase
with the transported wye voltage. The auxiliary P/Q variables of every
apparent-power limit are started on their defining equalities, evaluated at
the voltage and current starts. Line and switch currents are not seeded.

IBR currents are seeded from their target complex power and the transported
phase-to-reference voltage using `I = conj(S / V)`. The rectangular components
are `(P*vr + Q*vi)/abs2(V)` and `(P*vi - Q*vr)/abs2(V)` in either SI or per-unit
coordinates. Thus the seed preserves the target's reactive-power sign; it is
still only an initial guess, subject to the limitations below.

!!! important "A warm start selects a trajectory, not a solution certificate"
    The transport solve constructs a deterministic **zero-current voltage
    phasor guess** (the device-current seeds above are added afterwards).
    It is not a loaded power-flow solution, and Ipopt is not guaranteed to return
    the feasible or stationary point nearest to it. Repeating the solve from the
    same start can establish computational reproducibility under a fixed software
    environment; it cannot establish uniqueness of the power-flow root,
    uniqueness of the OPF minimizer, local optimality, or global optimality.
    Multiple materially different starts are useful basin probes, but failure to
    discover another basin is not proof that none exists. Multiple local AC-OPF
    solutions from different initializations are documented by
    [Bukhsh et al. (2013)](https://doi.org/10.1109/TPWRS.2013.2274577).

!!! info "Concept: high voltage and the upper sheet"
    **High voltage** is a descriptive statement about voltage magnitudes relative
    to nominal values. The **upper sheet** is a local power-flow branch
    classification under a *declared continuation path*: it is normally the
    branch connected to the ordinary high-voltage solution before the relevant
    saddle-node (nose) point. Evidence can include a nonsingular power-flow
    Jacobian and the expected local voltage response as demand increases. The
    classification depends on which loads and controls are continued; voltage
    magnitude alone is not a certificate.

    Neither label proves OPF local optimality, OPF globality, transient
    stability, or small-signal stability. Radial and multiphase uniqueness
    results justify useful high-voltage initialization heuristics only under
    their stated assumptions
    ([Dvijotham, Mallada & Simpson-Porco,
    2017](https://arxiv.org/abs/1706.05290);
    [Bernstein et al.,
    2018](https://doi.org/10.1109/TPWRS.2018.2823277)).
    For voltage-sheet and collapse terminology, see Van Cutsem & Vournas in the
    [bounds bibliography](bounds/references.md).

If the transport solve fails or returns a non-finite value, the level-aware
nominal starts are kept; the schema below then reports `applied = false`.

Use `opf_diagnostic_schema(ctx).initialization`, with a context from
[`build_opf_model`](@ref) or the one a `model_hook!` receives, to inspect the equation counts and maximum
normalized transport residual by relation family. That evidence describes the
generated zero-current phasor transport only. It is not an initial-feasibility,
loaded-voltage, or convergence certificate. Zigzag is not a BMOPF transformer
connection, so initialization does not model a zigzag phase shift.

Transformer-local power bases are a separate equation-scaling problem. Use
`opf_diagnostic_schema(ctx; voltage_bases, power_bases).transformer_scaling` to
audit a proposed scheme. The report requires a common power base inside each
galvanically continuous zone and a common voltage base across each directly
shared regulator conductor. It exposes the exact side-current and side-power
conversion ratios at isolating transformer interfaces and explicitly reports
an inadmissible shared-conductor voltage conversion. A proposal never mutates
the model. When the context was built with qualified zone-local scaling,
the report records `applied_to_model=true`; otherwise it explicitly reports
when new transformer stamping is required.

AC/DC coordinate crossings have a separate public audit,
`opf_diagnostic_schema(ctx).acdc_scaling`. If converter `c` is attached to AC bus
`b`, with local AC power base `S_ac(b)` and DC power base `S_dc`, the native
lossless balance is stamped as

```math
U_{dc,pu} I_{dc,pu} = \frac{S_{ac}(b)}{S_{dc}} P_{ac,pu}.
```

`dc_p_ref` and the output of a droop curve remain in the converter's AC-power
coordinate, while its voltage argument, setpoint, and deadband use the DC
voltage coordinate. The audit exposes both bases and the stamped conversion
factor for every converter; it does not claim that either base choice improves
solver behavior.

## Feasibility relaxation

`solve_feasibility_opf` answers a diagnostic question: *if the network cannot
meet its limits, where would current have to be injected to make it balance,
and how much?* It adds an **elastic slack current**
$(c^{r,\varepsilon}_{b,t},\, c^{i,\varepsilon}_{b,t})$ to KCL at every
terminal that is not perfectly grounded. These variables can absorb any KCL
residual, but they do not relax contradictory source fixes, inconsistent hard
bounds, or other hard equalities:

```math
\kappa^r_{b,t} + c^{r,\varepsilon}_{b,t} = 0, \qquad
\kappa^i_{b,t} + c^{i,\varepsilon}_{b,t} = 0.
```

Source-bus phase terminals receive a slack too; the source's own free current
already balances KCL there, so the penalty drives that slack to zero.

The cost objective is replaced by the sum of squared slack currents **in
amperes**:

```math
\min \sum_{(b,t)} \Bigl[\bigl(c^{r,\varepsilon}_{b,t}\bigr)^2
                       + \bigl(c^{i,\varepsilon}_{b,t}\bigr)^2\Bigr].
```

The slack variables are physical currents in amperes in either unit mode; in a
per-unit model they enter KCL as $c^{\varepsilon}_{b,t}/I_{\text{base},b}$. This
matters on a multi-voltage network: one per-unit of current is a large current on
a low-voltage bus and a small one on a medium-voltage bus, so an objective on
per-unit slacks would price an ampere differently at each voltage level and move
the slack to a different location than the SI model does. With the slack in
amperes, both unit systems minimize the same physical quantity, localize the
infeasibility alike, and converge to the same slack.

The implementation adds a tiny linear transformer-current tie-break to select a
numerical representative when Yd/Dy delta circulation is unobservable. Therefore
the raw solver `objective` is an implementation metric; interpret the SI-valued
slack fields instead.

All device models and non-KCL hard constraints — including voltage, sequence,
thermal, and angle limits — are built identically to `solve_opf`. The deliberate
changes are the elastic KCL currents and the slack-norm objective. Thus, without
the optional study floor below, the relaxed feasible set contains the original
feasible set; it is not identical to it, and contradictory remaining hard
constraints can still make it empty. With `v_floor_pu` set, the containment no
longer holds: the floor can remove valid operating points.

**Start and voltage branch.** Past the nose of a collapse case the problem with
no lower voltage bound has no preferred voltage branch, and the solver may not
converge: on a two-bus feeder loaded 4 % past its nose it ran to
the iteration limit from the default start. The default start of
`solve_feasibility_opf` and `solve_pf` is the voltage-level- and topology-aware
phasor start described under
[Warm-start initialization](#Warm-start-initialisation). It favors the
high-voltage branch but does not guarantee it. Verify the returned point against
the original equations ([`profile_solution`](@ref), and for the feasibility OPF
[`diagnose_infeasibility`](@ref)) rather than assuming which branch it is on.
Continuation (tracing the solution from a light load) would select the branch
more reliably; it is not implemented.

**Optional study floor (`v_floor_pu`, off by default).** A caller can add, on a
bus $b$ that declares no lower voltage bound (`v_min`, `vpn_min`, `vpp_min`,
`vpos_min`),

```math
|V_{b,s} - V_{b,t}| \ge \underline{v} \, V_{\text{base},b}
\quad \text{for every pair of phase terminals } s \ne t,
\qquad \underline{v} = \texttt{v\_floor\_pu},
```

or, on a bus with a single phase terminal $t$, the same bound on
$|V_{b,t} - V_{b,n}|$ (its neutral $n$) or on $|V_{b,t}|$ when it has no neutral.
Here $V_{\text{base},b}$ is the bus's classic per-unit voltage base (the first
source's phase-to-neutral magnitude propagated through isolating transformers),
so the floor is the same number of volts in SI and per unit.

**The floor changes the feasible set.** $V_{\text{base},b}$ is a coordinate
scale chosen for numerical conditioning, not an operating limit, and a floor on
it can exclude valid operating points. Each of these is a test in
`test/two_bus_feasibility_tests.jl`:

- a resistive divider (1,000 V, 0.5 Ω, 3 S to earth) whose unique solution is
  400 V: with a 0.5 floor the power flow reports infeasibility, and the
  feasibility OPF returns 500 V with 500 A of slack;
- a second island energized at 100 V: the bases propagate from one source, so it
  can inherit a 500 V floor from the 1,000 V island;
- a single-phase lateral off a 120/240 V high-leg service: its base can be the
  240 V winding rating, so it is floored at its own 120 V nominal.

Nor does the floor reliably pick the high root: from a 60 V start on the two-bus
feeder, the floored power flow reached the high root in SI but stopped at the
low root and reported infeasibility in per unit. When it helps, as for the
feasibility OPF 4 % past the nose (it converges from the default start with a
0.5 floor, which is inactive at the 509.9 V optimum), it is a study assumption
to state with the result.

Phase-to-phase magnitudes are used on multi-phase buses because they do not
depend on the earth reference: an ungrounded delta has no defined voltage to
earth, and the legs of a high-leg or split-phase bank sit at half the per-unit
base, while their phase-to-phase magnitudes are at least $V_{\text{base},b}$.
On a three-phase wye bus the floor is therefore weaker:
$\underline{v}/\sqrt{3}$ of the line-to-line nominal, about 0.29 pu at 0.5. A
pair of grounded or source-fixed terminals is skipped, and a declared bound is
never tightened. When the solution sits on the floor, the slack measures
infeasibility within the floored window, not the distance to the nearest power
flow. The result's `"voltage_floor"` entry records the floor's `definition`, its
per-unit value and effective three-phase-wye value, the floored magnitudes (bus,
kind, terminals) with their floor in volts, and those on the floor.
[`profile_solution`](@ref) raises `W.SOL.VOLTAGE_FLOOR_ACTIVE` for a bus on the
floor and `E.SOL.VOLTAGE_FLOOR_VIOLATION` (a failed check) for one more than
0.2 % below it; [`diagnose_infeasibility`](@ref) lists floored magnitudes as
`at_voltage_floor`. `solve_opf` takes no floor: its declared bounds and cost are
the problem the caller posed.

A converged, independently residual-checked zero-slack point demonstrates
numerical feasibility. Non-zero slacks at $(b,t)$ show where that local relaxed
solution uses external current; they do not prove that no zero-slack solution
exists elsewhere.

```julia
fopf   = solve_feasibility_opf(net)
diag   = diagnose_infeasibility(fopf, net)

println(diag["is_feasible"])            # local classification from status/slack
println(diag["total_infeasibility_A"])  # L2 norm of all slacks (A)
```

The DC network's nodal balance is not elastic: a DC-side infeasibility is not
localized by this relaxation.

## Power-flow inverter controls

A power flow has no objective, so the equations alone must determine the
operating point. `solve_pf` therefore requires every dispatchable AC device to
be **determined**, coil by coil, and rejects a case that is not:

| Device | Active power | Reactive power |
|---|---|---|
| Generator | `p_min == p_max` | `q_min == q_max` |
| IBR | `p_min == p_max` | `q_min == q_max`, **or** a control equality the engine actually stamps for that device: constant power factor, or Volt-var |

Both bounds must be present, with **one entry per coil** (one for
`SINGLE_PHASE`, one per phase for `FOUR_LEG`, one per phase pair for
`THREE_LEG`). A missing, short, or one-sided bound is rejected like a
range, because the solver would otherwise return whatever point its starting
guess led to and report success.

Two refinements follow from asking what is *stamped* rather than what is
*declared*:

- **A control law counts only where it is applied.** A Volt-watt curve caps
  active power without fixing it, so it does not replace the active-power
  setpoint. A law the engine cannot apply, such as a droop on a `THREE_LEG` unit
  or a malformed Volt-var curve, is refused, as in the OPF.
- **A DC side determines one number, and only if it supplies an equation.**
  For a **single-coil** unit the active-power requirement is waived when the DC
  side fixes that power:
  - a private DC link (`dc_link_coupled`) with a zero-width balance
    (`p_dc_min == p_dc_max`); a balance *range* determines nothing;
  - a `dc_bus` converter in `"droop"` mode (its V–P law) or `"V"` mode (it
    balances the DC network at its voltage reference).

  A `"P"`-mode converter is a dispatched injection and needs a fixed setpoint
  like any other device: with two ranged `"P"`-mode units on one DC bus, DC KCL
  fixes their sum and leaves the split free. A standalone `dc_source` must
  likewise be a fixed injection (`p`, or `p_min == p_max`).

  Voltage masters need one more condition. A master without a fixed setpoint
  contributes one unknown current between its two DC nodes, and DC KCL gives
  one equation per node, so those currents are determined exactly when the
  free masters' ports form a **forest** over the DC nodes — no loops. Two free
  masters on one port, at the two ends of an ideal tie, or around a triangle of
  ports (p−m, m−n and p−n on a bipolar bus) can circulate power among
  themselves and are rejected. Nodes are electrical: terminals joined by
  zero-resistance conductors, or perfectly grounded, are one node. A multi-coil unit always needs each
  coil's active power fixed, because the DC side fixes only their sum.

These checks are made on the case first, and then once more on the rows the
builder stamped. The second pass matters when a coefficient provider is in
use: a bound that is fixed in the case can be replaced by a wider number or a
live parameter while the model is built, and a power flow must be determined in
the model that is solved, not only in the data it was read from. A setpoint
supplied as one parameter for both ends of the bound still counts as fixed.

The engine avoids stamping the same equation twice when static data already
implies it; see [Dependent equality rows](@ref opf-dependent-rows). Loops of
ideal conductors and contradictory DC voltage references are not reduced but
rejected, and static validation reports them first as `E.INT.IDEAL_LOOP`,
`E.INT.DC_IDEAL_LOOP` and `E.INT.DC_REFERENCE_CONFLICT`.

Volt-var specifies a reactive-power equality. Volt-watt specifies only an
active-power **upper bound**, which is why a Volt-watt profile does not
determine the dispatch and a fixed active setpoint is still required. A fixed
setpoint above the Volt-watt cap is incompatible with the controller; power
flow does not disable that cap.

`solve_pf` drops operational limits: AC voltage bounds, line, switch, generator,
IBR, transformer and `n_winding` winding current limits, line and DC-branch
power limits, line angle-difference windows, and the P/Q bounds of a voltage
source. The voltage source is the swing of the power flow, so its P and Q are
results. Transformer nameplates (`s_rating` on the two-winding subtypes,
the per-winding `s_max` of an `n_winding` transformer) are **reported, not
imposed**: each capped coil's apparent power `s` and its share `s_max` are in
the result, and [`solution_check`](@ref) flags a coil above its share as
`E.SOL.THERMAL_VIOLATION`. It flags a line angle outside its window as
`E.SOL.ANGLE_VIOLATION`. It does not assess voltage-source P/Q bounds: compare
`ps` and `qs` in the result with them yourself.

These limits are **kept**, so a power flow that violates one returns
`LOCALLY_INFEASIBLE`:

- declared IBR P/Q bounds, including `p_min`/`p_max` of a converter whose DC
  side sets its active power;
- the DC-link power range `p_dc_min`/`p_dc_max` of a `dc_link_coupled` IBR;
- the Volt-watt cap and the minimum power factor of an IBR;
- `dc_bus` voltage bounds, because equal bounds are a voltage reference and a
  finite band can supply the reference of an otherwise floating DC group.

The optional study floor `v_floor_pu` (off by default; see
[Feasibility relaxation](#Feasibility-relaxation)) adds a lower bound on buses
that declare none. It changes the feasible set: a valid power flow below the
floor then returns `LOCALLY_INFEASIBLE`. Buses that declare a bound get no
floor, because the power flow ignores declared bounds.

An inverter's `s_max` is retained as the normalization base for `S_MAX`
Volt-watt and `VAR_MAX` Volt-var curves, while its apparent-power constraint is
omitted.

For how tightly a determined solve satisfies its equations, see
[Zero-degree-of-freedom solves](@ref solver-square-termination).

## Minimum power factor for generation

The native JuMP OPF builder accepts a versioned **BMOPFTools policy** under the
schema's free-form `extras` field. This is a package extension,
not a Task Force schema field:

```julia
net["extras"] = Dict("bmopftools" => Dict("minimum_power_factor" => Dict(
    "schema" => "bmopftools.minimum_power_factor/v1",
    "ibr" => Dict("pv" => Dict(
        "pf_min" => 0.8, "direction" => "generation", "scope" => "per_coil")))))
result = solve_opf(net)
report = profile_solution(net, result)
```

When a case already has extras, insert this policy into its existing dictionaries
to retain other metadata. Normal JSON parsing/serialization preserves the policy.
Other engines/consumers must explicitly implement this package policy; do not
assume they enforce it merely because they accept the case JSON. The unrelated
`domain_rules.pf_min` setting is only a load-validation warning threshold.

Each request needs exactly `pf_min`, `direction="generation"` and
`scope="per_coil"`; PF must be finite and satisfy `0 < pf_min <= 1`. The request
must reference an existing IBR with explicit nonnegative `p_min` for every coil;
any declared `p_max` must also be finite, nonnegative and cover every coil.
Consumption, bidirectional operation, aggregate PF and DC-coupled converters
are outside the supported domain and rejected. There is no implicit conversion
to an absolute-P envelope. Unknown policy versions/fields, unresolved profiles,
ambiguous terminal maps and unsupported topologies are rejected too.

For `m = pf_min` the native model enforces per coil:

```math
P \ge 0, \qquad m Q \le \sqrt{1-m^2}\,P, \qquad -m Q \le \sqrt{1-m^2}\,P.
```

These bounded-coefficient rows are equivalent to `-k*P <= Q <= k*P` with
`k = tan(acos(m))`, but avoid forming a huge tangent near m=0. They use **actual
dispatched P**, including after curtailment or live availability updates. At
P=0 they force Q=0; PF itself remains undefined at zero apparent power.
At m=1 they force Q=0 while retaining the explicit generation constraint.
P and Q are positive injections. Both reactive directions are permitted;
a one-sided `q_min`/`q_max` can restrict the direction further.

For `SINGLE_PHASE` the requirement applies to its two-terminal coil; for `FOUR_LEG`
it applies to each phase-neutral coil; for `THREE_LEG` it applies to each cyclic
delta pair, not to conductor power or an aggregate ratio. An unbalanced device
can satisfy aggregate PF while violating one of these per-coil requirements.
The equations are affine in P/Q, but those powers contain V–I products in IVR,
so the complete model remains nonlinear.

P/Q boxes, apparent-power circles and conductor-current limits stay enforced.
Compatible signed constant PF may be combined with the envelope when
`abs(pf) >= pf_min`; a lower constant PF is rejected explicitly. The usual sign
convention is retained: positive constant PF absorbs Q for P>0; negative injects
Q. Constant PF plus droop is rejected, with or without this policy.

`SINGLE_PHASE` and `FOUR_LEG` may combine minimum PF with supported Volt-var and/or
Volt-watt curves: `VA_FRACTION`, Volt-var `VAR_MAX`, and Volt-watt `S_MAX`, `P_MAX`
or scalar `P_AVAILABLE`, with finite ordered breakpoints, valid limits and
complete normalization bases. Control options the engine does not support
(including Volt-var low-P thresholds) and `THREE_LEG` droop are rejected, with
or without this policy.
A control equality is never clipped to fit the envelope. Conflicting Q bounds
or droop targets can make the intersection infeasible.

Constraint keys use families `ibr_minimum_pf_generation`,
`ibr_minimum_pf_lower`, and `ibr_minimum_pf_upper`, indexed by `(ibr_id, coil)`.
A limit of exactly one is the boundary case: the wedge
$\lvert Q\rvert \le \tan\varphi\, P$ closes to the half-line $Q = 0$, $P \ge 0$.
The two wedge rows would then read $Q \le 0$ and $-Q \le 0$, a pair with no
interior and no unique multipliers, so the engine stamps the single equality
`ibr_minimum_pf_equality` in their place (`ibr_minimum_pf_generation` is kept).
That equality is omitted when another row already states $Q = 0$ for the coil —
a reactive box pinned at zero (`ibr_q_equality`) or a unity constant power
factor (`ibr_power_factor`) — since a second identical equality would leave the
coil with more equalities than unknowns.
The policy itself is fixed at model construction, not a live coefficient knob;
rebuild to change it. Live P/Q/capability coefficients stay live.

`profile_solution` and the `execute_solution_verification` operation
report `results["solution"]["minimum_power_factor"]`, containing policy provenance,
configuration errors and per-coil `passed`/`failed`/`indeterminate` evidence.
The independent check uses supplied P/Q, not solver termination as an oracle:
`max(-P, m*abs(Q)-sqrt(1-m^2)*P)` must be at most
`max(1e-6, 1e-6*max(abs(P),abs(Q)))` VA. Missing/nonfinite dispatch or no candidate
is unassessed. At exactly P=0, the checker uses `abs(Q)` directly so tiny PF
coefficients cannot hide reactive-only dispatch. Diagnostic infeasible candidates
can still expose violations.
This checks the case-authored policy, not live coefficient overrides or solver
stamping/provenance; passing it is not a complete feasibility certificate. The
curated `verify_solution` recipe exercises the JSON path.


## Running and extending a solve

The keywords of the three entry points, the `model_hook!` and
`solution_hook!` extension points, the staged API for coupling several
snapshots in one model, and the use of the same physics for problems other
than OPF are on [Run, control and extend an OPF solve](howto_opf.md), together
with the docstrings of the solve functions.
