# [Error-bounded bus reduction (Opti-KRON)](@id opti-kron)

!!! warning "Status"
    Not linked to a scientific-knowledge (`PSK-*`) claim or exposed
    through the JSON execution interface. Its behavior is tested and compared
    against the paper's published results
    ([validation against the paper](@ref opti-kron-replication)).

Robust Opti-KRON [1] chooses which buses of a distribution network to keep so
that the reduced network has as few buses as possible, while every original
bus voltage stays within a threshold ``\bar E`` of its estimate, for every loading in
an uncertainty set. BMOPFTools implements the method and turns the result
into a solvable BMOPF case. This page is for readers who want the
formulation behind that guarantee, its limits, and how the implementation
compares with the paper.

For a hands-on introduction, start with the [tutorial](@ref tutorial-opti-kron);
for how it compares with the other reductions, see
[Network reduction](@ref network-reduction).

## The idea in one paragraph

Every bus ``j`` is assigned to a *super-node* ``i`` within ``H`` tree hops (``A_{ij} = 1``);
super-nodes are kept, all other buses are eliminated. The devices of ``j``
move to ``i``, phase by phase, and the voltage of ``i`` stands in for that of ``j``. Moving a load changes
voltages, so this has an error. Under a linear voltage model the error is
linear in the injections, which makes "the error stays within ``\bar E`` for every
loading in a set" an exact, solvable constraint. With no injection left on
them, the eliminated buses can then be removed *exactly* by Kron reduction
[4].

## Linear voltage model

Let ``u = (p, q)`` stack the active and reactive power injections per node-phase
(generation positive, in kW and kvar), and let ``v`` be the voltage magnitudes in
p.u. of each node-phase's no-load magnitude ``|U_0|``. BMOPFTools linearizes the full
multiconductor network at its no-load operating point:

```math
\Delta V = Y_{ff}^{-1}\,\Delta I, \qquad
\Delta I_k = \frac{\overline{\Delta S_k}}{\overline{U_{0,k}}}, \qquad
\Delta v_r = \frac{\operatorname{Re}\!\big(\overline{U_{0,r}}\,\Delta U_r\big)}{|U_{0,r}|^2},
```

where ``Y_{ff}`` is the passive admittance matrix ([`ybus_passive`](@ref)) of all
nodes not fixed by the source, and ``U`` is the phase-to-neutral voltage (or
phase-to-earth where there is no ungrounded neutral). This gives ``v = \mathbf 1 + K u``
with ``K = [K_P \; K_Q]`` ([`opti_kron_model`](@ref)). For a single-phase radial
feeder with a flat no-load profile this is exactly LinDistFlow [2]: ``K_P`` is the
resistance shared by the two buses' paths to the source divided by ``|U_0|^2``, ``K_Q``
the shared reactance divided by ``|U_0|^2`` (each scaled by 1000 for injections in kW
and kvar). The general form also includes neutrals, MEN earthing, mutual
coupling, transformers and meshes.

## The error and the robust problem

When all devices of a cluster sit at its super-node ``i``, the reduced
voltages are ``\tilde v = \mathbf 1 + K A u``. The error of bus ``j`` represented by
super-node ``i`` is

```math
e_{ij}(A, u) = \tilde v_i - v_j = c_{ij}(A)^\top u,
\qquad c_{ij}(A)_k = K_{i,\,b(k)} - K_{j,k},
```

where ``b(k)`` is the super-node of node ``k``. The coefficient ``c_{ij}(A)`` is affine
in ``A``. The robust reduction problem is

```math
\begin{aligned}
\min_A\ & \textstyle\sum_i A_{ii} \\
\text{s.t. }\ & \max_{u \in \mathcal U}\ c_{ij}(A)^\top u \le \bar E + M_{ij}(1 - A_{ij}) && \forall (i,j) \in \mathcal C \\
& \min_{u \in \mathcal U}\ c_{ij}(A)^\top u \ge -\bar E - M_{ij}(1 - A_{ij}) && \forall (i,j) \in \mathcal C \\
& \textstyle\sum_i A_{ij} = 1,\quad A_{ij} \le A_{ii},\quad A_{ss} = 1 && \text{(every bus has one super-node; slack kept)} \\
& A_{ij} \le A_{ik} \quad \forall k \in \mathcal P_{ij} && \text{(clusters are connected subtrees).}
\end{aligned}
```

The set ``\mathcal C`` holds the candidate pairs within ``H`` hops, and
``\mathcal P_{ij}`` is the path between ``i`` and ``j``.
With the convex hull, the inner maxima are over finitely many samples and the
problem is a mixed-integer linear program; with the ellipsoid and Wasserstein
sets, its direct robust counterpart is not. BMOPFTools solves every set by
constraint generation with MILP masters (below).

## Uncertainty sets

The worst case of a linear error ``c^\top u`` has a closed form for each set.

| Set | Built from ``N`` training samples | Worst case of ``c^\top u`` | Constructor |
|---|---|---|---|
| Box | per-coordinate range ``[\ell, h]``, with center ``\bar u`` and half-width ``\delta`` | ``c^\top \bar u + \delta^\top \lvert c \rvert`` | [`OptiKronBox`](@ref) |
| Convex hull | the samples themselves | ``\max_k c^\top u^k`` | [`OptiKronHull`](@ref) |
| Ellipsoid | mean ``\mu``, covariance ``\Sigma = L L^\top`` (POET [5]), radius ``\Omega`` | ``c^\top \mu + \Omega \lVert L^\top c \rVert_2`` | [`OptiKronEllipsoid`](@ref) |
| Wasserstein | empirical distribution, radius ``\rho/\varepsilon``, ``\ell_p`` transport cost | ``\mathrm{CVaR}_{1-\varepsilon}`` of ``c^\top u`` (eq. 7 of [1]) | [`OptiKronWasserstein`](@ref) |

The box and the hull stay within the sampled range of each coordinate; the
ellipsoid and the Wasserstein ball extrapolate beyond it. Passing only a few
chosen samples to [`OptiKronHull`](@ref) gives the classical scenario-based
Opti-KRON [3].

## Solving: screening and adversarial constraint generation

[`opti_kron_screen`](@ref) removes candidate pairs that no feasible reduction
can use and error constraints that always hold. Two tests are used: a
worst-case voltage difference above ``2\bar E`` along a path (test 1), and interval
bounds on the coefficients over the remaining candidates (test 2; box and hull
only).

[`opti_kron_reduction`](@ref) then runs Algorithm 1 of [1]. A master MILP
enforces the error bound only at a finite set of loadings ``\mathcal U^t``. A closed-form
adversary finds, for the master's assignment, the worst loading in ``\mathcal U`` for each
bus, and adds those of the most-violated buses to ``\mathcal U^t`` (at most `K` per
iteration, keyword `K`, default 3; not the sensitivity matrix ``K``). Let ``\Delta`` be the
largest worst-case error over the set minus ``\bar E`` (`result.max_violation`). The
loop ends when ``\Delta \le`` `tol` (default ``10^{-3}\,\bar E``), or, when every proposed worst case
is already enforced in the master, when ``\Delta \le 10`` `tol` (the residual is then
solver feasibility tolerance). User-supplied `initial` loadings must lie in ``\mathcal U``,
or the master would over-constrain the problem and its optimum would no longer
be a lower bound; membership is checked exactly (an LP for the hull and the
Wasserstein ``\ell_1`` and ``\ell_\infty`` balls, a convex QP for the Wasserstein ``\ell_2`` ball). The
result is then **certified** for the whole set with error at most ``\bar E + \Delta``. If
the final master was solved to optimality (`:optimal`), it is also minimal
among the assignments the master admits: candidate pairs within ``H`` hops that
survive screening, connected clusters, the `keep` buses, and
`preserve_radial`. The master's optimum (or its proven bound, after a time
limit) is always a valid lower bound (`result.lower_bound`). The MILP solver
matters: in the development runs on the European LV feeder behind the
validation below, HiGHS often stalled on masters that Gurobi solved in
seconds to minutes. These timings are not recorded in a test.

## From an assignment to a solvable case

[`kron_reduce_buses`](@ref) builds the reduced BMOPF case:

1. **Relocate devices.** Every load, generator and IBR of an eliminated bus is
   re-attached to its super-node with the same terminal labels. Devices stay
   separate objects, so their limits and costs survive.
2. **Eliminate exactly.** The passive elements touching eliminated buses are
   Kron-reduced (Schur complement of their multiconductor admittance matrix)
   and written back as lines with inline series impedance and matrix shunts.
   Transformers and elements between kept buses are copied unchanged. For the
   AC model this step introduces no error beyond solver tolerance: the test
   set `"AC exactness and lift_solution"` in `test/opti_kron_tests.jl` checks
   that the reduced six-bus case reproduces the full network with relocated
   devices to within ``10^{-6}`` p.u.
3. **Certify voltage limits (optional).** If bus ``j`` is within ``\pm\bar E``
   of its super-node ``i``, then tightening the band of ``i`` to
   ``(U_j^{\min} + \bar E\,U_{0,j})\,U_{0,i}/U_{0,j}`` (and likewise for the
   maximum) keeps ``j`` within its own limits, within the certificate.

Two conditions apply. Transformer and source buses must be kept
([`opti_kron_required_buses`](@ref)), because a Kron equivalent across a
transformer is not a BMOPF line. And with `preserve_radial=true` (the
default), the reduced network stays radial: eliminating a bus that joins three
or more directions containing super-nodes would couple them all (mesh
fill-in). [`kron_reduce_buses`](@ref) checks fill-in on the physical graph,
so it also catches fill-in through meshed edges that the MILP's tree-based
constraint does not see. Current limits of eliminated lines have no exact
equivalent; they are dropped and listed in the log.

The builder also refuses a few cases rather than silently approximating:
time-varying impedances or limits on eliminated elements (the equivalent is
one snapshot; reduce [`get_snapshot`](@ref) instead), and, with `Ebar`, a bus
represented by the slack whose tightened band excludes the slack's fixed
voltage (keep that bus). A kept neutral that reaches earth only through an
eliminated bus keeps its ideal ground.

[`lift_solution`](@ref) maps a solution of the reduced case back to every
original bus. The default linear lift uses the certificate itself:
``v_j = \tilde{v}_i - c_{ij}(A)^\top u`` holds exactly in the linear model, and ``u`` (the solved
device powers) is known after a solve. Only the second-order AC part of the
error remains; in the Opti-KRON rows of the comparison on
[Network reduction](@ref network-reduction) this cut the error by about
10–200×.

## What is and is not guaranteed

The guarantees hold for the linear voltage model and the chosen set.

| Guaranteed | Not guaranteed |
|---|---|
| ``\lvert \tilde v_i - v_j \rvert \le \bar E + \Delta`` under the linear model for every ``u`` in the set, with ``\Delta \le`` `tol` (or 10 `tol`, see above) | the same bound under AC power flow (in the comparisons on [Network reduction](@ref network-reduction), Opti-KRON alone reached up to ``1.04\,\bar E``, and ``1.44\,\bar E`` after neutral elimination on a finitely earthed feeder) |
| exact AC equivalence of the reduced passive network, given the relocated devices | anything for loadings outside the set |
| eliminated-bus voltage limits, via tightening, within the certificate | currents and current limits of eliminated lines |
| minimality among the admitted assignments, if the final master solved to optimality (`:optimal`) | minimality when the final master hit its time limit (`:feasible`) |

## [Validation against the paper](@id opti-kron-replication)

This section compares the implementation with the
paper's results on the IEEE European LV test feeder: 907 nodes, all 1,440
one-minute load samples as training data, ``H = 5``, ``\varepsilon = 0.01``, 95% quantile
radii, and `K = 3` worst-case loadings added per iteration. The numbers come
from `scripts/opti_kron_eulv.jl` with Gurobi as the MILP solver and a 1 h time
limit per cell (`OPTI_KRON_TIME_LIMIT=3600`; the script defaults to 7200 s);
the feeder data come from the IEEE European LV test case. They were recorded
in November 2026 and are not recomputed by the documentation build or the test suite.

**Structure.** The candidate set has 11,227 pairs and the structural maximum
(no error bound) is 88.6% of buses removed (103 super-nodes), both as in the
paper. The maximum is reproduced only when the reduced network must stay
radial (`preserve_radial=true`, the default); the paper does not state this
constraint, and without it the maximum is 91.1%.

**Reduction (% of buses removed) by set and threshold.** Unmarked cells are
certified for their set and minimal. Cells marked † hit the time limit before
the adversary certified an assignment; the value shown is a proven upper bound
on the reduction, the tighter of the master's lower bound and the certified
result at the next threshold (a larger ``\bar E`` never needs more super-nodes).

| Set | ``\bar E = 0.001`` | 0.002 | 0.003 | 0.004 | 0.005 | Paper, ``\bar E = 0.001`` |
|---|---|---|---|---|---|---|
| scenario baseline | 86.7 | 88.2 | 88.3 | 88.5 | 88.6 | 86.7 |
| convex hull | 83.7 | 87.4 | 87.9 | 88.2 | 88.5 | 83.0 |
| box | 79.4 | 85.2 | 86.7 | 87.5 | 88.0 | ≈ 79.5 |
| ellipsoid | ≤ 68.8 † | 68.8 | 76.2 | 79.3 | 81.6 | ≈ 76 |
| Wasserstein ``\ell_1`` | ≤ 83.1 † | 87.1 | 87.7 | 88.4 | 88.6 | 75.0 |
| Wasserstein ``\ell_2`` | ≤ 84.9 † | 87.4 | 88.2 | 88.3 | 88.5 | ≈ 81 |
| Wasserstein ``\ell_\infty`` | 69.1 | 78.1 | 84.6 | 86.4 | 87.4 | ≈ 80 |

Paper values marked ≈ are read from its Fig. 2(a); the others are stated in
its text. Screening keeps 64–89% of the candidate pairs at ``\bar E = 0.001`` and
90–100% at ``\bar E = 0.005`` (paper: 54–70% and 89–98%).

- **The scenario baseline, convex hull and box agree with the paper** to
  within 0.7 percentage points. These sets have no tuning parameters: the
  samples fix them.
- **The ellipsoid and Wasserstein sets depend on calibration choices the paper
  does not fully specify** (the POET covariance tuning and the Wasserstein
  radius; see [Differences from the paper](#Differences-from-the-paper)). At
  the paper's threshold ``\bar E = 0.001``, ours are more conservative for the
  ellipsoid (a proven upper bound of 68.8 % against ≈ 76 %) and for ``\ell_\infty``
  (certified 69.1 % against ≈ 80 %). For ``\ell_1`` and ``\ell_2`` the run hit its time limit
  and gives only upper bounds, 83.1 % and 84.9 %, above the paper's 75.0 % and
  ≈ 81 %, so whether ours are more or less conservative there is not
  established. All sets approach the structural maximum as ``\bar E`` grows, as in the
  paper.
- **A Wasserstein certificate bounds a CVaR, per node and sign.** For each
  eliminated bus and each sign of its linear voltage error, it bounds the
  worst-case CVaR at level ``1 - \varepsilon`` of that signed error over the Wasserstein
  ball around the training samples. With ``N = 1440`` and ``\varepsilon = 0.01`` that is an
  average over the worst 1 % of the distribution, not a bound on every
  sample, so the linear error of a single training sample can exceed ``\bar E`` (by up
  to ``1.9\,\bar E`` in this sweep). The certificate concerns the linear model; the AC
  errors are a separate, sampled check, below.

**AC check.** On the same feeder (convex hull, ``\bar E = 0.001``), the largest AC
error at the eliminated buses is ``0.96\,\bar E``, against ``0.92\,\bar E`` for the
linear model, and ``0.07\,\bar E`` after the linear lift ([`lift_solution`](@ref)). The metric
compares each eliminated bus's super-node voltage in the reduced case with its
voltage in an AC power flow of the full network, over 48 training samples
(every 30th minute, starting at minute 1), from
`scripts/opti_kron_ac_validation.jl` (Gurobi for the reduction, Ipopt for the
power flows). The comparison on [Network reduction](@ref network-reduction)
covers kept and eliminated buses on a different sample set, so its numbers
differ.

## Differences from the paper

- **Linear model.** Ybus-based sensitivities of the full multiconductor
  network instead of phase-coupled LinDistFlow; the two coincide for
  single-phase radial feeders.
- **Clusters do not cross transformers,** except that the slack may represent
  buses within ``H`` hops across one, since its voltage is fixed.
- **Radiality.** With `preserve_radial=true` (the default) the reduced network
  stays radial. The paper does not state this constraint, but its structural
  maximum is reproduced only with it.
- **Meshed networks** use the breadth-first spanning tree from the source for
  hops, paths and radiality; the sensitivities come from the meshed Ybus.
- **Set calibration.** The ellipsoid uses POET covariance [5] with an
  eigenvalue-ratio factor choice (at most five factors) and soft thresholding.
  The Wasserstein radius uses leave-one-out distances to the hull of the
  nearest other samples (`radius=:hull`): the paper's calibration, distances
  to the ``d = 0`` part of ``\mathcal U_W``, is zero for every training sample whenever
  ``1/(N\varepsilon) \ge 1``.
- **Only Algorithm 1** is implemented; passing all samples as `initial` with
  the convex hull reproduces the direct model. Screening test 2 covers the box
  and the convex hull only.

## References

1. O. Mokhtari, J. Bagrow, M. R. Almassalkhi, S. Chevalier, "Robust optimal
   network reduction for distribution systems," arXiv:2611.21313, 2026.
2. M. E. Baran, F. F. Wu, "Network reconfiguration in distribution systems for
   loss reduction and load balancing," *IEEE Trans. Power Del.* 4(2), 1989.
3. O. Mokhtari, S. Chevalier, M. Almassalkhi, "Structure-preserving optimal
   Kron-based reduction of radial distribution networks," *IEEE Trans. Power
   Syst.*, 2026.
4. F. Dörfler, F. Bullo, "Kron reduction of graphs with applications to
   electrical networks," *IEEE Trans. Circuits Syst. I* 60(1):150–163, 2013.
5. J. Fan, Y. Liao, M. Mincheva, "Large covariance estimation by thresholding
   principal orthogonal complements," *J. R. Stat. Soc. B* 75(4), 2013.
