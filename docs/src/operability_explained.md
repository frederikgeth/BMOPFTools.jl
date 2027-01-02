# [Operability of a solved point](@id operability-explained)

An optimal power flow returns voltages, currents and setpoints that satisfy
the model's equations and limits at one point. With the setpoints held, the
same circuit equations can have more than one solution, and the OPF does not
say which one it returned. An engineer who dispatches those setpoints wants
to know three things. Is this point the solution that connects continuously
to the no-load solution as the load grows from zero? How much more load or
export reaches the next limit? How much regulation is left? All three are
questions about steady-state solutions: the check does not simulate how the
network moves from one operating point to another.

This page is for readers who want the formulation behind
[`check_operability`](@ref), what each of its results establishes and what it
does not. For the steps on a case of your own, see
[Check the operability of a solution](@ref howto-operability); for the fields
of the result, see [Operability report reference](@ref operability-reference).

## The equations being checked

The OPF chooses setpoints. Once they are fixed, the network has fewer
unknowns than the OPF had: the voltages at the nodes that no source fixes.
The check freezes the dispatch:

- each generator and inverter-based resource (`ibr`) becomes a constant-power
  injection at its solved setpoint, on each of its coils;
- each free tap is held at its solved value;
- loads keep their voltage laws (constant power, current or impedance, ZIP,
  exponential);
- the voltage-source terminals and the declared neutral of the source bus are
  fixed at the source reference.

The result is a set of steady-state circuit equations, the
[frozen-dispatch equilibrium](@ref BMOPFTools.frozen_dispatch_equilibrium).
In the free node voltages ``V`` (V), with ``Y`` the nodal admittance matrix
of the network and the constant-impedance share of the loads (S), the current
balance at each free node is

```math
F(V) = (Y V)_\text{free} + \sum_c C_c^\top \,\frac{\overline{S_c(|u_c|)}}{\overline{u_c}} = 0,
```

where ``u_c = C_c V`` is the voltage across coil ``c`` of a voltage-dependent
injection and ``S_c(|u_c|)`` its complex power (VA) at that voltage, without
the constant-impedance share. The OPF voltages are a candidate solution of
these equations; no power flow is solved. Volt-var and binding Volt-watt
laws stay on their curves (see [Droop laws](@ref operability-droop)); every
other setpoint is held at its solved value.

The check first evaluates ``F`` at the reported voltages, row by row, against
the nodal-balance tolerance of the profiler. When a row fails, the reported
voltages do not solve these equations and the check stops as
`indeterminate`: a Jacobian there would describe another operating point.

## Three kinds of evidence

The check reports a tier: the strongest of three statements that it could
establish in Float64 arithmetic.

| Tier | What holds | What it does not establish |
|---|---|---|
| `local_regularity` | The Jacobian of ``F`` is nonsingular at the solved point, so the point is a locally isolated solution | Which solution the point is; any margin to collapse |
| `local_uniqueness` | Kantorovich's conditions hold around the solved point: a solution exists within a stated distance of it, and no other solution lies within a larger stated distance | Which solution it is; a margin along any stress direction |
| `no_load_connected` | A fixed-point map is a self-map and a contraction on a region around the no-load voltages that contains the solved point: the point is the only solution in a region that also contains the no-load solution | Behavior outside the region or under another load or control model |

A failed sufficient condition never lowers the evidence below what another
test established, and it never shows that the network has no operating point.

### Local regularity

The Jacobian ``J`` of ``F`` in the real and imaginary parts of ``V`` is
assembled analytically. Each coil contributes a 2×2 real block from the
Wirtinger derivatives of its current ``\overline{S(a)}/\overline{u}``,
``a = |u|``:

```math
\frac{\partial i}{\partial u} = \frac{\overline{S}'(a)}{2a}, \qquad
\frac{\partial i}{\partial \overline{u}} =
  \frac{\overline{S}'(a)\,u}{2a\,\overline{u}} - \frac{\overline{S}(a)}{\overline{u}^2}.
```

One sparse LU factorization gives regularity. Inverse iteration with that
factorization estimates the smallest singular value ``\sigma_\min``, as Löf
et al. (1992) proposed for voltage-stability indices. Because ``\sigma_\min``
changes with the coordinates, the check reports it in per unit of the case's
classic voltage bases and a stated power base, and compares it with the
smallest singular value of the linear part alone (the network and the
constant-impedance loads). The ratio is 0 at a singular point such as the
nose; in a case with one voltage base it does not depend on the bases.

Regularity does not identify the branch. In a two-bus case with a
constant-power load, both solutions of the quadratic in ``|V|^2`` are regular
below the nose, and the low-voltage one can show the larger ratio. The book
records this as PSK-000020.

### Local uniqueness

Kantorovich's theorem turns a regular Jacobian into a statement about a ball.
With ``\eta`` the size of the Newton correction at the solved point,
``\beta`` a bound on the norm of ``J^{-1}`` there, and ``\gamma`` a Lipschitz
constant of ``J`` on a ball of radius ``R``, all in the Euclidean norm, the condition ``h = \beta\gamma\eta \le 1/2``
gives a solution within ``r_0 = (1 - \sqrt{1-2h})/(\beta\gamma)`` of the solved
point and no other within ``\min(r_1, R)``,
``r_1 = (1 + \sqrt{1-2h})/(\beta\gamma)``. The distances are in per unit of the
voltage bases. Only the voltage-dependent injections make ``J`` vary, so
``\gamma`` is bounded term by term of their load laws. In the Euclidean norm
``\|J^{-1}\| = 1/\sigma_{\min}``, and ``\beta = 1/s`` once
``\sigma_{\min} \ge s`` is shown: ``J^\top J - s^2 I`` has a Cholesky
factorization exactly when ``\sigma_{\min} > s`` in exact arithmetic. The check
factorizes in Float64 and does not bound the rounding, so ``s`` is a numerical
lower bound, not a certified one. It tries ``s`` at half
the inverse-iteration estimate of ``\sigma_{\min}``, then smaller, so it costs
one sparse factorization (the exact ∞-norm of ``J^{-1}`` would cost one solve per
real coordinate).

The statement is local. On the two-bus case both solutions satisfy the
conditions, each with a uniqueness ball that leaves the other out.

The existence radius ``r_0`` answers a second question: how far the reported
voltages are from an exact solution of the frozen-dispatch equations.

### Connected to no load

The certificate works in the voltages of the loaded coils. With ``W`` their
voltages when only the network and the constant-impedance loads are present,
and ``K = C Y_{ff}^{-1} C^\top`` the coil-space impedance, a solution
satisfies ``u = W - K\, i(u)``. On the region where every coil voltage lies
within a fraction ``\rho`` of its no-load value, the map is a self-map and a
contraction when, for every coil ``c``,

```math
\sum_d |K_{cd}|\, \bar I_d(\rho) \le \rho\,|W_c|, \qquad
\sum_d |K_{cd}|\, L_d(\rho)\, |W_d| < |W_c|,
```

where ``\bar I_d`` and ``L_d`` bound the current of coil ``d`` and its Lipschitz
constant over the annulus the region allows. Banach's fixed-point theorem
then gives exactly one solution in the region. These are the conditions of
Bolognani and Zampieri (2016) and, for multiphase wye and delta loads,
Bernstein et al. (2018), with the bounds taken term by term so that they hold
for ZIP and exponential laws of any exponent.

Both conditions scale with a uniform factor ``\lambda`` on every
voltage-dependent injection, so the check also reports the largest
``\lambda`` for which they hold on one region: for every scale up to it, a
unique solution persists in that region. This is a lower bound on the
loadability in that direction, not an estimate of it. When the conditions
hold and the solved point lies beyond every region where they hold, by more
than `certificate_exclusion_margin`, a fraction of each no-load coil voltage
([configuration reference](@ref config-reference)), the regions hold another solution, and the solved point is not the
one connected to no load. Closer than that, the solved point may approximate
the certified solution within the residual tolerance, and the outcome is
inconclusive.

The check also tries shifted regions. Bounding the whole current through
``|K_{cd}|`` loses the cancellation between phases, and between loads and
generation. For a region ``|u_c - z_c| \le \rho s_c`` with any center ``z``
and shape ``s``,

```math
T_\lambda(u) - z = \bigl(W - z - \lambda K i(z)\bigr) - \lambda K \bigl(i(u) - i(z)\bigr),
```

and the first term is computed exactly, with one solve. The region is a
self-map and a contraction when

```math
|W_c - z_c - \lambda (K i(z))_c| + \lambda \sum_d |K_{cd}|\, \Delta_d \le \rho s_c, \qquad
\lambda \sum_d |K_{cd}|\, L_d\, s_d < s_c,
```

with ``\Delta_d`` a bound on ``|i_d(u) - i_d(z_d)|`` over the disc. The first
condition is convex in ``\lambda`` and the second increasing, so holding at
``\lambda = 0`` (the region holds ``W``) and at ``\lambda = 1``, they hold for
every scale in between: the solution moves continuously from ``W`` inside the
region, and a solved point inside is that solution. Three such regions are
tried, centered at ``W``, midway to the solved point and at the solved point,
with ``s`` from the coil's voltage drop; `regions` reports each and
`region_at_bound` the one that gives the best scale. Only the region within a
fraction of ``|W|`` decides an exclusion. All the regions share one pass of
sparse solves (one per coil, in blocks), and the sums enter matrix products.

On a two-bus case with line impedance ``z`` and load ``s`` the region within
a fraction of ``|W|`` works exactly when ``4\lambda|z||s| < V_0^2``. The nose lies at
``\lambda = V_0^2 / (2|z||s|(1 + \cos\varphi))``, with ``\varphi`` the angle
between ``z`` and ``s``, so the certificate reaches ``(1 + \cos\varphi)/2`` of
the nose loading. For the line and load of the how-to guide's example,
``\varphi`` is 9.2° and the fraction is 99.4 %, which the guide's executed
example checks against the certificate; it is lower when the load and line
angles differ more. The shifted regions reach somewhat further, most
under reverse flow. On the two-bus case exporting at a fifth of its nose
loading, the region within a fraction of ``|W|`` fails while a shifted region
certifies the high-voltage solution (`test/operability_certificate_tests.jl`,
"shifted regions"). Between the certified scale and the nose a solution
exists and the certificate is inconclusive (PSK-000021).

## [Droop laws](@id operability-droop)

An IBR under Volt-var injects ``Q = f(U)``, with ``U`` the voltage magnitude
its law monitors; under Volt-watt its active power is capped at ``p(U)``. By
default (`controllers = "droop"`) the check closes the equations on these
laws. An IBR coil whose law monitors the coil's own voltage draws
``f(|u_c|)`` instead of its solved reactive power and, where the Volt-watt cap
binds at the solved point, ``p(|u_c|)`` instead of its solved active power.
The law is the one the OPF wrote, as the result records it
(`modeled_volt_var`, `modeled_volt_watt`): the encoding's smoothed hinges,
not the exact piecewise-linear curve. Closed on the exact curve, the
equations would not hold at the solved voltages wherever the smoothing moves
the curve, and the check would stop as `indeterminate`.

A closed law is a voltage law of its coil, like a load's, so the residual,
the Jacobian, the certificate and the Kantorovich test treat it as one. The
certificate and the Kantorovich test need bounds on the law and on its first
two derivatives; these come in closed form from the hinge shapes. An exact
hinge has unbounded curvature at its knot, so a Kantorovich ball that reaches
the knot fails. A steep droop weakens both tests: the fixed-point map
contracts less, and the smoothed law bends sharply near each knot, so the
Kantorovich ball stops short of the nearest knot's smoothing band.

A law stays at its solved setpoint, and
`I.SOL.OPERABILITY_CONTROLLERS_FROZEN` lists it, when:

- its reference is not the coil voltage (an averaged reference, or a
  phase-to-phase or phase-to-ground reference that differs from it);
- the result does not record it, or the encoding relaxes it (`:convex_hull`);
- the Volt-watt cap binds together with `p_max` or the rating, where the
  active power is the smaller of two limits and has a kink;
- the Volt-watt cap binds on a coil with a constant power factor, whose
  reactive power would have to follow the active power.

A Volt-watt cap that does not bind leaves the active power at its setpoint,
which is what the law gives there. A constant power factor ties the reactive
power to that held active power and needs no closure. `controllers = "frozen"`
holds every setpoint at its solved value.

## [What else the report gives](@id operability-margins)

Three further stages answer questions an operator asks of a solved point.
The limit margins and the grid strength reuse factorizations the check
already has: the margins take one sparse solve per direction, and the grid
strength two triangular solves per IBR over the part of the factors its
terminals reach (Gilbert and Peierls 1988), a small fraction of a solve; the
regulation reserve reads only the case and the result.

**Limit margins.** Scale the loads, or the IBR export, by ``\lambda``, with
``\lambda = 1`` at the solved point. The tangent

```math
\frac{dV}{d\lambda} = -J^{-1}\,\frac{\partial F}{\partial \lambda}
```

uses the Jacobian factorized for the regularity check. A monitored magnitude
``m = |x(V)|`` (a voltage, or a line or transformer terminal current, all
linear in ``V``) changes at
``dm/d\lambda = \operatorname{Re}(\bar x\, dx/d\lambda)/|x|``. A generator
or IBR coil's apparent power ``|\bar S(|u|)|`` and current
``|\bar S(|u|)|/|u|`` move with the coil voltage ``u`` through its setpoint
or droop law, and in the export direction with the scaled active power too,
and reaches its limit after ``\Delta\lambda = (\text{limit} - m)/(dm/d\lambda)``
to first order. The smallest ``\Delta\lambda`` in each sense names the first
limit reached; a shrinkage larger than the whole quantity would reverse it,
so none is reported. The `tangent` block reports the largest per-unit
voltage change along the load direction, which grows without bound toward
the nose. The error of this estimate grows with the square of
``\Delta\lambda``, so it ranks close limits well and only sketches far
ones: a margin above `limit_margin_horizon` is marked `beyond_horizon`. It is
not a certificate. The certificate's `load_scale_lower_bound` is the rigorous
statement, but it answers another question: it scales every
voltage-dependent injection, generation included, from no load, and
concerns the existence of a solution, not limits. The margin scales the loads
alone, or the IBR export alone, from the solved point.

**Grid strength.** The Thevenin impedance seen by an IBR, from the passive
network with the loads removed, gives its short-circuit power and, divided by
its rating, its short-circuit ratio. A low ratio is a common screen for a
weak connection. The check computes the ratio only: it does not model the
controls or their response.
Units on one feeder share its impedance, so each ratio alone overstates the
strength. With ``Z_{ij}`` the coil-averaged transfer impedance from unit
``j`` to unit ``i``, the voltage at ``i`` moves by
``Z_{ii} I_i + \sum_{j \ne i} Z_{ij} I_j``. Neighbor ``j`` therefore weighs
on ``i`` with the multi-infeed interaction factor (CIGRE TB 364)
``\mathrm{MIIF}_{ij} = |Z_{ij}|/|Z_{ii}|``: the voltage change at ``i`` from
a current at ``j``, relative to the change from the same current at ``i``.
By reciprocity this is CIGRE's voltage change at ``j`` per voltage step
applied at ``i``. A unit near the transformer feels every unit downstream of
it in full; a unit at the far end feels an upstream neighbor only through the
impedance they share. The interaction ratio
``S_{sc,i} / (S_i + n_i \sum_{j \ne i} \mathrm{MIIF}_{ij} S_j / n_j)``
counts each neighbor's rating per coil by it (``n`` is the number of coils,
so a three-phase neighbor of a single-phase unit counts with the third of
its rating on each phase), and equals the single-unit ratio for a unit alone.
The stage solves a steady-state circuit problem: it does not compute fault
currents to a standard such as IEC 60909, and with ideal voltage sources it
counts only the impedance in the case.

**Regulation reserve.** A solved point can be feasible and still leave no
room to regulate: every tap at a bound, every generator or inverter at its
reactive limit or its rating, every Volt-var law past the end of its curve.
The stage lists those devices and the reserve the others still have, from
the case's bounds, a binding Volt-watt cap, and the solved setpoints.

## What the check does not do

- It does not solve a power flow or continue a solution toward the nose.
- It does not let taps, regulators, capacitor switching or any setpoint
  respond, except the [droop laws](@ref operability-droop) it closes: they
  stay at their solved values.
- It does not assess dynamic or small-signal stability or protection. Other
  loadings enter only through the certificate's load-scale lower bound
  (existence) and the first-order limit margins (limits), neither of which
  continues a solution.
- Its arithmetic is Float64. "Holds" means that the sufficient condition holds
  with Float64 evaluation of the bounds, not a rounding-verified certificate.

## References

- P. A. Löf, T. Smed, G. Andersson and D. J. Hill, "Fast calculation of a
  voltage stability index," *IEEE Trans. Power Systems*, 7(1), 1992.
- S. Bolognani and S. Zampieri, "On the existence and linear approximation of
  the power flow solution in power distribution networks," *IEEE Trans. Power
  Systems*, 31(1), 2016.
- A. Bernstein, C. Wang, E. Dall'Anese, J.-Y. Le Boudec and C. Zhao, "Load
  flow in multiphase distribution networks: existence, uniqueness,
  non-singularity and linear models," *IEEE Trans. Power Systems*, 33(6), 2018.
- J. R. Gilbert and T. Peierls, "Sparse partial pivoting in time proportional
  to arithmetic operations," *SIAM J. Sci. Stat. Comput.*, 9(5), 1988.
