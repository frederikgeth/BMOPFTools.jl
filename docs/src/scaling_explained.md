# [Solver coordinates: SI, per-unit and zone bases](@id scaling-explained)

This page explains what the scaling modes of [`solve_opf`](@ref) change and
what they leave alone. Its argument is that the bases worth choosing are the
voltage and current bases, because voltages and currents are the variables of
the IVR formulation, and that a power base follows from them. It derives the
classic per-unit system from the circuit equations, shows that classic
per-unit sets the current base of every zone from one system power base, and
works out the one coefficient that a current base chosen per zone costs. It is
written for readers who want to know why classic per-unit uses one power base
and what zone bases buy on distribution networks. To choose a mode, build a
policy or audit one, use [Choosing a scaling mode](@ref scaling-modes). To derive the classic
bases by hand on one feeder, use the [units tutorial](tutorial_units.md).

!!! note "Prerequisites"
    The [terminals primer](terminals_primer.md) and the IVR equations of the
    [OPF model](opf.md). The examples need `BMOPFTools`, `JuMP` and `Ipopt`
    and use a feeder bundled with the package.

## The equations are written in SI

The data model and the OPF equations are in SI: volts, amperes, ohms and
watts. The equations that couple quantities at different terminals belong to
four families, each relating complex phasors at device terminals:

| Family | Equation | Where it appears |
|:--|:--|:--|
| Power | ``S = V I^*`` | loads, generators, IBRs, sources, power limits |
| Ohm's law | ``V_f - V_t = Z I`` | lines and transformer leakage |
| Current balance | ``\sum_k I_k = 0`` | Kirchhoff's current law at every terminal; the series current through a line or closed switch |
| Ideal transformer | ``V_1 = t\,n\,V_2``, ``\; t\,n\,I_1 + I_2 = 0`` | the ideal core of every transformer subtype |

Here ``S`` is complex power in VA, ``V`` a voltage in V, ``I`` a current in A
and ``Z`` an impedance in Ω. In the transformer row, ``n`` is the nominal
turns ratio ``v^\text{nom}_1/v^\text{nom}_2``, ``t`` the off-nominal tap
(``t=1`` at nominal tap), and ``I_1``, ``I_2`` are the winding currents in the
engine's convention. Line shunts and transformer core shunts are admittances,
``I = Y V``, which is Ohm's law written the other way round. The other subtypes
add delta connections and further windings to the same ideal core; see the
[transformer foundations](spec/transformers/index.md). Voltage and current
bounds, control laws and the other rows that involve one bus only are scaled
with that bus's bases and gain no coefficient in any mode.

## A scaling mode is a change of variables

A scaling mode writes every quantity as a base times a dimensionless number:
``V = V_B\,v``, ``I = I_B\,i``, ``S = S_B\,s`` and ``Z = Z_B\,z``, with a base
for each bus. This is nondimensionalization, the standard first step of
scaling a physical model [ref. 73](references.md#refs): choose reference
magnitudes from what is known about the problem, so that the unknowns are of
order one. In optimization terms it is a diagonal change of variables with a
diagonal scaling of each equation [ref. 74](references.md#refs).

The change is exact. Write the problem as ``\min f(x)`` subject to
``c(x) = 0``, the variables as ``x = D\,\tilde x`` and each row as
``\tilde c_j = c_j / r_j``, with ``D`` diagonal with positive entries and
every ``r_j > 0``. Bounds and inequality rows are scaled in the same way. A point
``x`` is feasible or optimal exactly when ``\tilde x`` is, and the multipliers
are related by

```math
\tilde\lambda_j = r_j\,\lambda_j ,
```

which follows from the stationarity condition
``\nabla f = \sum_j \lambda_j \nabla c_j`` after the substitution. Three things
therefore change with the mode and nothing else does:

- **What the solver's tolerances mean.** An interior-point solver tests
  constraint violation against an absolute tolerance in the numbers it
  receives (Ipopt's `constr_viol_tol`). A tolerance of ``10^{-8}`` on a
  current-balance row is ``10^{-8}\,I_B`` amperes, so its physical size
  follows the current base of the row.
- **The path to the solution.** Initialization, barrier updates and step
  acceptance react to the magnitudes of variables and rows
  [ref. 18](references.md#refs), so iteration counts and, on a nonconvex
  problem, the local optimum reached can differ between modes.
- **Raw multipliers.** The multiplier of row ``j`` is multiplied by ``r_j``.
  [`opf_dual`](@ref) and [`opf_physical_dual`](@ref) undo this and return the
  same sensitivity in every mode.

The objective is scaled separately, by a positive constant that changes
neither the minimizer nor the sign of a multiplier; see
[Objective scaling](@ref objective-scaling).

In the IVR formulation most variables are the real and imaginary parts of
terminal voltages and currents. The power of a device enters through
``S = V I^*``, which ties it to the voltage and current at its terminals. The
magnitudes the solver works with are therefore set by ``V_B`` and ``I_B``. A
power row is in good scale when its voltage and current are, provided its
power base is their product, as the next section derives. Formulations in
power and voltage variables, common in transmission analysis, have powers as
unknowns, and a power base scales them directly; in the IVR formulation a
power base scales a variable only through the current base it implies.

## What keeps an equation in its SI form

Substituting the bases into each family shows which relations between the
bases leave the equation unchanged, with no new coefficient. Keeping the form
matters beyond tidiness: an equation that keeps its form is assembled by the
same code in every mode, and a reader can check a per-unit model against the
SI equations by eye.

**Power.** ``S_B\,s = V_B I_B\, v\,i^*`` keeps its form when

```math
S_B = V_B\,I_B .
```

**Ohm's law.** ``V_{B,f}\,v_f - V_{B,t}\,v_t = Z_B I_B\, z\,i`` keeps its form
when both ends of the element share one voltage base ``V_B`` and
``Z_B = V_B/I_B``. Together with the power condition this gives
``Z_B = V_B^2/S_B`` and ``Y_B = 1/Z_B = S_B/V_B^2``.

**Current balance.** ``\sum_k I_{B,k}\, i_k = 0`` keeps its form when every
current entering a terminal has the same current base. A line ties its two
terminal currents through its series current ``I_s`` and its end shunts,
``I_f = I_s + Y_f V_f`` and ``I_t = -I_s + Y_t V_t``; these keep their form
when both ends share ``I_B`` and ``V_B``. A closed switch carries the same
current at both ends, so the same holds.

These three conditions propagate along copper. In a **galvanic zone**, the set
of buses joined by lines, closed switches and galvanically continuous
regulators, every bus has the same ``V_B`` and ``I_B``, and therefore the same
``S_B``.

**Ideal transformer.** Substituting into the voltage relation gives
``v_1 = t\,n\,(V_{B2}/V_{B1})\,v_2``, which keeps its form, up to the tap
``t``, when

```math
\frac{V_{B1}}{V_{B2}} = n .
```

Here ``n`` relates the voltages of two conductors, each to neutral. It is the
ratio of the nominal voltages for two phase-to-neutral coils. A coil between two
phases sees ``\sqrt{3}`` times the voltage of its conductors, so its nominal
voltage enters ``n`` divided by ``\sqrt{3}``.

Substituting into the current relation gives
``t\,n\,(I_{B1}/I_{B2})\,i_1 + i_2 = 0``, which keeps its form when

```math
\frac{I_{B1}}{I_{B2}} = \frac{1}{n} :
```

the current bases change across the transformer in the inverse ratio, as the
currents of an ideal transformer do. With ``S_B = V_B I_B`` and the voltage
condition, this is the same as ``S_{B1} = S_{B2}``: an ideal transformer
conserves power, so bases that follow its currents keep one power base. When
the condition is dropped, the current relation becomes

```math
t\,\sigma\,i_1 + i_2 = 0 ,
\qquad
\sigma = n\,\frac{I_{B1}}{I_{B2}} = \frac{S_{B1}}{S_{B2}} .
```

## Classic per-unit is the solution of all four conditions

Imposing all four conditions leaves two free choices: one power base ``S_B``
for the whole network, and one voltage base at the source. Everything else is
determined. The voltage base is constant within each galvanic zone and changes
across an isolating transformer by the ratio of the per-conductor nominal
voltages of its windings; the current, impedance and admittance bases follow
from ``S_B`` and ``V_B``. This is the classic per-unit system of the textbooks,
which choose a single power base on both sides of every transformer so that
per-unit values do not change when they are referred from one side to the other
[ref. 75](references.md#refs). In these coordinates the ideal transformer
between two phase-to-neutral coils reduces to ``v_1 = t\,v_2`` and
``t\,i_1 + i_2 = 0``, and the per-unit model has the same equations as the SI
model with the turns ratios removed. A coil connected between two phases has a
nominal voltage of ``\sqrt{3}`` per unit, so where only one side is connected
that way the factor ``\sqrt{3}`` of the connection stays in the equations; it
says how the coil is wired, not which units were chosen. The rules by which the
engine assigns the voltage bases, including what happens when two transformers
of different ratio feed one zone, are in [Units and scaling](opf.md#Units-and-scaling).

Propagation cannot always meet the ratio condition: when two transformers of
different ratio feed one zone, or a zone is not reached from the source, some
transformer keeps a per-unit ratio other than one, as
[Units and scaling](opf.md#Units-and-scaling) explains. The zonal ampacity
policy reuses these voltage bases, so the same holds there.

The other modes drop a condition, and the dropped condition reappears as a
coefficient at the transformer, shown here for two phase-to-neutral coils:

| Mode | Holds | Dropped | Ideal transformer in model coordinates |
|:--|:--|:--|:--|
| SI | power, Ohm's law, current balance (every base is 1) | ``V_{B1}/V_{B2} = n`` | ``v_1 = t\,n\,v_2``, ``\; t\,n\,i_1 + i_2 = 0`` |
| Classic per-unit, custom with one power base | all four | none | ``v_1 = t\,v_2``, ``\; t\,i_1 + i_2 = 0`` |
| Zone-local, zonal ampacity | power, Ohm's law, current balance, ``V_{B1}/V_{B2} = n`` | ``I_{B1}/I_{B2} = 1/n``, equivalently ``S_{B1} = S_{B2}`` | ``v_1 = t\,v_2``, ``\; t\,\sigma\,i_1 + i_2 = 0`` |

with ``\sigma = n\,I_{B1}/I_{B2} = S_{B1}/S_{B2}``: the factor by which the
current bases depart from the inverse turns ratio, equal to the ratio of the
power bases on the two sides. (The transformer specification pages use
``\sigma`` as a side index, ``\sigma \in \{\text{fr}, \text{to}\}``, and
write this ratio out as ``S_\text{fr}/S_\text{to}``.) A custom policy with one power base is the
classic system with voltage bases chosen by hand: the engine requires them to
meet the same four conditions and rejects them otherwise.

### Current bases under one power base

Classic per-unit takes the voltage base at the source from the source's voltage
magnitude and carries it into each zone through the transformers' nominal
ratios. A per-unit voltage is therefore relative to that propagated base, which
need not equal the zone's nominal voltage. Where the two are close, voltages are
of order one. The current base differs
between zones as well, ``I_B(\text{zone}) = S_B / V_B(\text{zone})``, but it is
not chosen for the zone: it follows from the voltage base and the one system
power base. A branch current at its rating ``i^{\max}`` is, in per unit,

```math
\frac{i^{\max}}{I_B} = \frac{V_B\, i^{\max}}{S_B} ,
```

the branch's per-conductor apparent-power rating measured on the system power
base. One power base therefore puts rated currents near one only where branch
apparent-power ratings are of similar size. On an MV/LV feeder they are not.
Under a 1 MVA base the current base of a 400 V zone is
``10^6 / 230.9 \approx 4330`` A, and a 250 A line runs at most at 0.058 per
unit. Distribution feeders often have hundreds of such zones behind
distribution transformers.

What one power base buys is the transformer that drops out of the per-unit
equations, the textbook reason given above. For a solver the alternative costs
one coefficient per boundary transformer row, which the next section works
out.

## [Zone current bases: one dropped condition, one coefficient](@id scaling-zone-bases)

A zone-local policy keeps the voltage bases of classic per-unit and chooses a
current base for each galvanic zone. The zone's power base,
``S_B = V_B I_B``, follows, so a policy can be stated with either:
`OpfScaling(; voltage_bases, power_bases)` takes a power base per bus, and the
zonal ampacity policy derives its power bases from current bases. Inside a
zone nothing changes: lines, switches, loads, current balance and power limits
keep their per-unit form, each in its own zone's bases. Only equations that
relate quantities on two sides of a zone boundary gain a coefficient, and
every such coefficient is a ratio of the two power bases involved
(``\sigma`` at a transformer), or its reciprocal:

- the current coupling of the ideal core, ``t\,\sigma\,i_1 + i_2 = 0``, as
  derived above;
- an impedance on one side referred to the other: the engine refers the
  from-side leakage of a two-winding transformer into to-side coordinates. In
  SI that divides the impedance by ``n^2``. In per unit,
  ``Z_{B1}/Z_{B2} = n^2/\sigma``, so the per-unit value is divided by
  ``\sigma``; under classic per-unit, ``\sigma = 1`` and a per-unit
  impedance is the same seen from either side;
- the power balance of an AC/DC converter, ``S_\text{ac}\,p_\text{ac} =
  S_\text{dc}\,p_\text{dc}`` for a lossless converter, which carries
  ``S_\text{ac}/S_\text{dc}`` because the DC network has its own power base.

Each subtype's page gives the factor in its own rows and notation:
[`single_phase`](spec/transformers/single_phase.md#Implementation-in-BMOPFTools)
(the wye-wye core),
[`wye_delta`](spec/transformers/wye_delta.md#Implementation-in-BMOPFTools) and
[`delta_wye`](spec/transformers/delta_wye.md#Implementation-in-BMOPFTools),
[`center_tap`](spec/transformers/center_tap.md#Implementation-in-BMOPFTools),
[`n_winding`](spec/transformers/n_winding.md#Implementation-in-BMOPFTools),
and the [AC/DC converter](spec/dc/converter.md#Implementation-in-BMOPFTools).
Two consequences follow. A winding whose current and leakage are both
referred across the boundary needs the factor twice, once on the current and
once, reciprocally, on the leakage; omitting either changes the physical
transformer rather than only its coordinates. A normalized primitive whose
input and output coordinates use different power bases, as the `center_tap`
primitive does, is nonsymmetric although the physical primitive is
reciprocal.

The same derivation says where a zone boundary may not be placed. A
galvanically continuous regulator (`single_phase_autotransformer`,
`open_delta_regulator`) bonds its two bus records through a shared conductor,
so current balance and Ohm's law hold across it: both sides need the same
voltage and current base, and its tap stays a winding coefficient. The engine
rejects a policy that changes either base across one.

### The coefficient on a bundled feeder

The bundled `eu_tn_four_wire` feeder has a 10 kV source behind a 400 kVA
delta-wye transformer that feeds a 400 V four-wire network. The engine
records, for every transformer, the ratios of the voltage, current and power
bases on its two sides. Under the classic policy the power ratio is one, and
the current-base ratio is the inverse of the voltage-base ratio, so the ideal
core needs no coefficient:

```@example scaling_explained
using BMOPFTools, JuMP, Ipopt

net = parse_bmopf(joinpath(pkgdir(BMOPFTools), "test", "data",
                           "profiler_systems", "eu_tn_four_wire.json"))

function interface(policy)
    ctx = build_opf_model(net; scaling_policy = policy)
    record = only(opf_diagnostic_schema(ctx).transformer_scaling["interfaces"])
    (voltage = record["voltage_coordinate_ratio_to_from"],
     current = record["current_coordinate_ratio_to_from"],
     power   = record["power_coordinate_ratio_to_from"])
end

classic = interface(OpfScaling(:classic; power_base = 1e6))
```

```@example scaling_explained
ratio_rtol = 1e-12  # round-off in a ratio of two bases                  # hide
@assert classic.power == 1.0                                            # hide
@assert isapprox(classic.voltage, 400 / 10_000; rtol = ratio_rtol)           # hide
@assert isapprox(classic.current * classic.voltage, 1.0; rtol = ratio_rtol)  # hide
nothing # hide
```

The voltage ratio, 0.04, is the nominal ratio 400 V / 10 kV, and the current
ratio is its inverse, 25. The zonal ampacity policy gives the 400 V zone a
current base equal to its largest line rating, 250 A, and keeps 1 MVA on the
source side, so the power bases differ by
``\sigma^{-1} = 230.9\ \text{V} \times 250\ \text{A} / 1\ \text{MVA}``:

```@example scaling_explained
zonal = interface(OpfScaling(:zonal_ampacity))
```

```@example scaling_explained
@assert isapprox(zonal.power, 400 / sqrt(3) * 250 / 1e6; rtol = ratio_rtol)       # hide
@assert isapprox(zonal.current * zonal.voltage, zonal.power; rtol = ratio_rtol)   # hide
nothing # hide
```

The voltage ratio is unchanged. The current ratio is about 1.44 instead of
25: the 400 V zone's current base is 250 A, where classic per-unit gives it 25
times the 173 A current base of the 10 kV side. The current coupling carries
``\sigma = 25 / 1.44 \approx 17.3``, which is also the ratio of the power
bases, 1 MVA over 57.7 kVA. The change of variables is still
exact: a power flow solved in SI, in classic per-unit and with zone bases
gives the same bus voltages, to within the solver's convergence tolerance.
The page's build fails if any two differ by a microvolt or more.

```@example scaling_explained
optimizer = optimizer_with_attributes(Ipopt.Optimizer, "print_level" => 0)
results = Dict(name => solve_pf(net; optimizer, scaling_policy = policy)
               for (name, policy) in (:si => OpfScaling(:si),
                                      :classic => OpfScaling(:classic; power_base = 1e6),
                                      :zonal => OpfScaling(:zonal_ampacity)))

max_voltage_difference(a, b) =
    maximum(abs(a["bus"][bus][t]["vm"] - b["bus"][bus][t]["vm"])
            for bus in keys(a["bus"]) for t in keys(a["bus"][bus]))

(classic_vs_si = max_voltage_difference(results[:classic], results[:si]),
 zonal_vs_si   = max_voltage_difference(results[:zonal], results[:si]))   # V
```

```@example scaling_explained
@assert all(r["termination_status"] == "LOCALLY_SOLVED" for r in values(results))  # hide
voltage_atol = 1e-6  # V, the bound stated in the prose                           # hide
@assert max_voltage_difference(results[:classic], results[:si]) < voltage_atol      # hide
@assert max_voltage_difference(results[:zonal], results[:si]) < voltage_atol        # hide
nothing # hide
```

The differences are in volts, on bus voltages of 230 V and 5.8 kV.

### What zone bases cost

The coefficient is the visible cost, and the engine stamps it. Two costs
remain for the user, both consequences of there being no single power base: a
physical number written into a model row in a hook must be divided by that
row's own zone base, and one solver tolerance is a different number of amperes
or watts in each zone. The practical rules for both are in
[Risks of per-unit coordinates](@ref scaling-risks).

## [Choosing zone current bases from ratings](@id scaling-zone-ratings)

A zone's voltage base has a reference in the zone itself: its nominal voltage.
A current base needs one too, and the closest analogue is a bound on the
zone's currents. Dividing each variable by a known bound on its magnitude is
the classic advice for scaling variables [ref. 74](references.md#refs), and in
a low-voltage zone the line and switch ratings are such a bound.
`OpfScaling(:zonal_ampacity)` applies this rule:

```math
I_B(\text{zone}) = \max_{\ell \in \text{zone}} i^{\max}_\ell ,
\qquad
S_B(\text{zone}) = V_B(\text{zone})\, I_B(\text{zone}),
```

where the maximum runs over the per-conductor ratings of the zone's lines and
closed switches. Rated currents are then at most one per unit, and the power
base is derived: 57.7 kVA for the 400 V zone of the feeder above. A maximum
also does not grow when a tie merges two zones, which a power base from the
sum of the zone's transformer ratings does. The rule applies to low-voltage
zones fed by an isolating transformer; the zones that keep a fixed power base
instead, the fallbacks for zones without ratings and the policy's parameters
are in
[Ampacity-based zone bases](numerical_workflows.md#Ampacity-based-zone-bases).

### Benchmark evidence

The evidence for the rule is a benchmark recorded in December 2026: 74 OPF
cases on six MV/LV networks, five of them South Australian utility networks,
solved with Ipopt 1.17 and MUMPS. The cases are not distributed with
BMOPFTools, so these numbers cannot be reproduced from this repository. The
comparison was between power bases from summed transformer ratings, a rule
that chooses by power, and ampacity bases in every zone, the MV zone included.
With ampacity bases:

- all 74 cases solved, against 72;
- on the three cases where it was counted, no constraint row had a derivative
  above 100 at the optimum, against 460 to 712 rows with transformer-rating
  bases;
- the median iteration count per network fell by 3 to 7 %, and six cases took
  more than 15 % more iterations, four of them with free taps.

A median of the zone's line ratings in place of the maximum took slightly more
iterations.

The policy differs from that benchmark in its MV zone, which keeps a fixed
1 MVA, for the reason given next. On 67 of the 74 cases its bases equal those
of the rule with a fixed 1 MVA MV base; on the other seven they differ only in
single-bus zones with no lines, which the policy gives the rating of the
touching transformer. On ten cases rerun with Ipopt, iteration counts and
objectives matched wherever the bases matched; the full set has not been
rerun with Ipopt under the policy. POUNCE 0.20 solves all 74 cases under it
(see [Solvers](solvers.md)).

### Where ratings do not set the base

A rating bounds a current; it does not say how large the current is at the
optimum. In the MV zone an ampacity base did worse than a fixed one. On the
five cases where the MV base made a difference, the total iteration count was
876, 898, 762 and 1050 for MV bases of 0.3, 0.5, 1 and 2.2 MVA, the last being
the ampacity base. The response is not smooth: on one case, MV bases of 0.3,
0.5, 1, 2.2 and 4 MVA took 137, 248, 227, 132 and 127 iterations. On the slow
cases with free taps, Ipopt stalled for over 100 iterations at a barrier
parameter near ``10^{-5.7}`` with repeated inertia correction. A free tap
couples the coordinates of the zones on its two sides, so these cases depend
on the ratio of the two zones' bases.

The source zone, zones above 1 kV and zones that touch no isolating
transformer keep a fixed power base, 1 MVA by default, which gives
them the classic current base ``S_B/V_B``. No rule for the MV base has been
derived; the ampacity rule is a rule for low-voltage zones. Cases with
volt-var control reached local optima up to 4 % apart in objective under
different MV bases, so compare objectives across scalings with that in mind.

## What scaling cannot change

A change of base rescales every quantity of one kind in one zone by the same
factor, so it leaves their ratios alone. Short service drops next to long
mains differ by the same factor in per unit as in SI; that spread is a
property of the network, flagged by
[`W.DOM.LINE_IMPEDANCE_SPREAD`](findings.md), and no
choice of bases removes it. Scaling also does not change the feasible set,
the thermal limits that are enforced, or a missing rating: a line without
`i_max` stays unlimited, and only gives the ampacity rule no scale. Every
terminal of a bus shares the bus's bases, so a neutral voltage of a few volts
is a small number on a 230.9 V base in every per-unit mode.

Per unit is a scaling that is constant within a zone: one voltage base and one
current base for all of the zone's variables. Dividing each branch current by
its own rating would bring every current near one, not only the largest, at
the price of coefficients in the current-balance rows set by the spread of
ratings at each bus. The engine does not offer a scale per branch.

## Physical scaling and solver scaling

Solvers scale the problem they receive as well. Ipopt by default rescales the
objective and each constraint so that no gradient at the starting point
exceeds 100 (its `nlp_scaling_max_gradient`) [ref. 18](references.md#refs),
and the sparse linear solvers inside interior-point methods can equilibrate
the KKT matrix. First-order LP and QP solvers equilibrate rows and columns
iteratively [ref. 76](references.md#refs): OSQP uses a variant of Ruiz
equilibration [ref. 77](references.md#refs), and PDLP combines Ruiz
iterations with the Pock–Chambolle preconditioner
[ref. 78](references.md#refs).

The two layers compose. The solver's scaling sees only numbers: the
derivatives at one point, or the entries of one matrix. Physical scaling uses
what the numbers do not show: the ratings that bound the currents, the
nominal voltages, and which equations should keep their form. In the
benchmark [above](@ref scaling-zone-ratings), no constraint row had a
derivative above 100 at the optimum under ampacity bases, the threshold Ipopt
applies at its starting point, while hundreds of rows did under power bases
from transformer ratings. Whether a
physical choice of bases improves on the solver's own scaling for a given
feeder is an empirical question. Hogg and Scott found that Ipopt ran fastest
without scaling of its linear systems on most of their test problems
[ref. 19](references.md#refs), and AC-OPF performance depends strongly on the
formulation [ref. 20](references.md#refs). We made classic per-unit the
default because solves of networks with AC/DC converters were numerically
fragile in SI; that observation has not been recorded as a benchmark, and it
is not a claim that SI is wrong. The other modes exist so that the question
can be measured rather than assumed.

## Practice in other tools and in the literature

The textbook per-unit system uses one power base on both sides of a
transformer [ref. 75](references.md#refs). PowerModelsDistribution assigns a
voltage base per bus and one power base for the whole model
[ref. 15](references.md#refs). PowerSystems.jl stores device parameters on
each device's own base but converts them to one system base by default, and
recommends that base for optimization because many problems do not converge
in natural units [ref. 79](references.md#refs). OpenDSS solves in actual
units, and Dugan argues that per-unit is unnecessary for the computer solution
of unbalanced networks [ref. 16](references.md#refs).

The choice of base is also a modeling lever for relaxations: a complex power
base that rotates the power-flow equations tightens QC relaxations of AC-OPF
[ref. 80](references.md#refs). That changes a relaxation, not the nonconvex
problem, which a change of base leaves exactly as it is.

A literature search in December 2026 found no published evaluation of bases
that differ between zones for distribution OPF. The evidence for the
zonal ampacity rule is the benchmark above, which is why the mode is marked
experimental.

## See also

- [Choosing a scaling mode](@ref scaling-modes): the modes, how to select
  them, their risks in practice, and how to build and audit a custom policy.
- [Units, bases and economics](tutorial_units.md): the classic bases derived
  by hand on the feeder used here.
- [Units and scaling](opf.md#Units-and-scaling): how the engine assigns
  voltage bases.
