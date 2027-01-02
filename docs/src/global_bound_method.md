# [Tech note: global lower bounds from local-solver multipliers](@id global-bound-method)

This note is for a reader who knows the Lagrangian and the KKT conditions
and wants to know how far a local OPF solution can be from the global
optimum. It derives a lower bound on the global optimum from the
multipliers of one local solve; nothing else is assumed.

The idea fits in one sentence. With multipliers of the right sign, the
Lagrangian ``L`` lies below the objective at every feasible point, so the
minimum of ``L`` over any set that contains the feasible set is a lower
bound on the global optimum.

One local OPF solve that you have already run gives a number that no
feasible operating point can beat. When the solver has found the global
optimum and the curvature test below passes, that number meets the
candidate's objective up to the solver tolerance. When the test fails, it is
still a valid, looser bound. Computing it takes sparse factorizations and no
relaxation solve: one factorization of the circuit equations and an eigenvalue
problem where the test passes, and up to a few hundred factorizations where
added curvature has to be optimized. The
default result is a floating-point estimate; on small models the bound can
be proved in exact rational arithmetic.

!!! warning "A lower bound is not yet a certificate"
    The bound says that no feasible point is cheaper than ``\mathrm{LB}``.
    It does not say that the solver's candidate is feasible, and solver
    points satisfy the equalities only to a residual. Certifying global
    optimality also needs an upper bound from a point *proved* feasible,
    which the package does not provide yet (Section 7).

The method applies rigorous bounding and αBB to the
multipliers that a local OPF solve already returns, after eliminating the
circuit laws exactly, so a bound costs a factorization and not a relaxation
solve. Each ingredient is known (see [Where the ideas come
from](@ref global-bound-attribution)); the combination, and its use on the
model the solver actually received, is what this note adds. Whether the
method is new beyond this combination is a claim for the multi-graph book
(Section 8).

`testGlobalOpt`, the closest existing tool, targets balanced
single-phase-equivalent MATPOWER cases, in practice transmission test
systems. The argument holds for any quadratic program with affine
equalities. The package applies it to its own OPF models, reading the
constraints from the solved JuMP model, and refuses a model with nonlinear
rows or integer variables. That covers the explicit-neutral current-voltage
OPF of unbalanced four-wire distribution feeders. On the 128 ENWL
low-voltage feeders, solved with Ipopt at `tol = 1e-10`, it closes the gap
for most operating points that import power and leaves one under strong export.
Optimized shifts reduce the gaps left open there from a median of 78 % to
1.8 %, without closing them. At `tol = 1e-6` no gap falls below ``10^{-4}`` (Section 10).

## A two-point example

Keep one picture in mind throughout. A source at 1 pu feeds a constant-power
load through one line; the objective is the source current ``I``. Exactly
two operating points are feasible, ``I = 1`` (high voltage, the global
optimum) and ``I = 3`` (low voltage), and a local solver can stop at either.
Each stop returns its own multiplier, and so its own Lagrangian. Figure 1
plots both along Ohm's law.

![The objective line and the two feasible points at I = 1 and I = 3, with the Lagrangian of each local solution restricted to Ohm's law: a convex parabola with zero slope at I = 1 and minimum 1, and a concave parabola with zero slope at I = 3 that falls to −1.5 at the edge of the box.](assets/global_bounds/two_solutions.svg)

*Figure 1.* The objective ``I`` and the Lagrangian of each local solution,
restricted to Ohm's law. Both Lagrangians equal the objective at both
feasible points, because the load row holds there; each has zero slope at
its own generating point. The one from ``I = 1`` is convex with minimum 1,
which certifies that point. The one from ``I = 3`` is concave and reaches
−1.5 at the edge of the box, the Lagrangian bound of Section 4.

At ``I = 1`` the Lagrangian is ``\tfrac12 (I - 1)^2 + 1``: convex, minimum
1, equal to the objective, so the point is certified. At ``I = 3`` it is
``-\tfrac12 (I - 3)^2 + 3``: concave, so it has no minimum on the line, and
only the box ``0 \le I \le 4`` stops it, at −1.5. That is a valid bound
(the optimum is 1) but a loose one, and the method correctly refuses to
certify the low-voltage point. The package reports 0 for it, not −1.5,
because the objective's own minimum over the box, ``I \ge 0``, is the
larger of the two bounds (Section 4). Section 3 derives these numbers and runs
them through JuMP and Ipopt.

## Outline of the method

Each step uses only the ones before it.

1. **Weak duality** (Lemma 1, Section 2). For any multipliers of the right
   sign, ``f \ge L`` on the feasible set. This needs only the signs: not
   KKT, not optimality, not even a converged solve.
2. **KKT plus a positive semidefinite Hessian is global** (Theorem 1). If
   the candidate is a KKT point and ``\nabla^2 L \succeq 0``, then ``L`` is
   convex, its minimum is at the candidate and equals ``f`` there, so no
   feasible point is cheaper. This is the classical test.
3. **Reduce to the affine set** (Theorem 2, Section 3). Ohm's and
   Kirchhoff's laws are affine, so every feasible point lies on them, and
   ``L`` need only be convex along them. Exact elimination gives a constant
   ``c``, a reduced gradient ``g`` and a reduced Hessian ``M``; at a
   feasible, complementary candidate the test becomes ``g = 0`` and
   ``M \succeq 0``.
4. **Box bound when the test fails** (Section 4). A box that contains every
   feasible point makes the minimum of ``L`` finite again. Negative
   curvature and a nonzero ``g`` are paid for with the box size, by an
   eigenvalue penalty or a diagonal shift, which adds just enough curvature
   to make the function convex (the αBB construction).
5. **Box construction** (Section 5). The box is derived only from rows the
   model contains: variable bounds, quadratic caps, power rows and
   bounds propagation.
6. **Arithmetic** (Section 6). Everything is evaluated on the coefficients
   the solver received, with floating-point allowances or in exact
   rationals. On large models the estimate first replaces the elimination
   of step 3 by a penalty on the circuit laws, which needs no basis, and
   where negative curvature keeps the gap open it optimizes the diagonal
   shift of step 4, one value per variable.
7. **Limits** (Sections 7 and 11). The result is a lower bound only, and a
   ceiling set by the Shor relaxation over the box caps what better
   multipliers can achieve (Proposition 1).

What makes the bound loose is read from the gap decomposition of Section 4,
which has three parts. The first two come from the solver tolerance and shrink as it
is tightened: complementarity (multipliers left on limits that are not
quite active, and residuals of the dualized rows) and the anchor correction
(the candidate satisfies the circuit laws only approximately). On the ENWL
feeders at `tol = 1e-6` complementarity is the largest part (Section 10).
The third part is the price of the box: a nonzero reduced gradient ``g``
costs up to ``\|g\| R``, which is again a tolerance effect, and negative
curvature in ``M`` costs up to ``\tfrac12 |\lambda_{\min}| R^2``, where ``R``
is the box radius. Only negative curvature survives a tighter solve.

## Inputs and outcomes

The method starts from one local solve (Figure 2) and ends in one of two
ways (Figure 3).

![Four boxes from left to right: a local solve with Ipopt, the candidate point and multipliers, the Lagrangian, and its reduced form c, g, M after eliminating the circuit laws; constraint rows read from the solver model feed the last two.](assets/global_bounds/flow_inputs.svg)

*Figure 2.* What the method starts from. The multipliers of one local solve
define the Lagrangian; eliminating the circuit laws reduces it to ``c``,
``g`` and ``M``. The rows are read from the solver's own model, with the
coefficients as solved.

![A decision: if M is positive semidefinite and g is zero up to tolerance, the test passes and the bound meets the objective; otherwise the Lagrangian is bounded over a box, giving a looser bound and a gap, or an indeterminate result without a finite box. Both branches end in a lower bound that still needs a feasible upper bound.](assets/global_bounds/flow_logic.svg)

*Figure 3.* From the reduced Lagrangian to a bound. The test is that of
Theorem 2, which also asks that the candidate be feasible and
complementary. The implementation
always computes the box bound; when the test passes, that bound meets the
candidate's objective up to the solver tolerance. Either way the output is a
lower bound, and a certificate also needs a feasible upper bound.

## [Where the ideas come from](@id global-bound-attribution)

The curvature *test* and the *bound* when it fails come from different
lines of work, and it helps to keep them apart. Figure 4 pairs each
inherited ingredient with what this note adds to it; the table gives the
sources, and the [main sources at the end of this
page](@ref global-bound-references) list them in full.

| Idea | Source | Used here |
|---|---|---|
| Weak duality: sign-valid multipliers give ``L \le f`` on the feasible set | classical Lagrangian duality | Lemma 1 |
| KKT + ``\nabla^2 L \succeq 0`` ⇒ global optimum, for QCQPs | Moré (1993) [ref. 56](references.md#refs); Jeyakumar, Rubinov, Wu (2007) [ref. 57](references.md#refs) | Theorem 1 |
| That condition as a test of OPF solutions (`testGlobalOpt`) | Molzahn, Lesieutre, DeMarco (2014) [ref. 30](references.md#refs); shipped with MATPOWER `sdp_pf` [ref. 49](references.md#refs) | Theorem 1, Section 8 |
| Lagrangian bound of OPF at a local solver's multipliers | Phan (2012) [ref. 53](references.md#refs) | Sections 4 and 8 |
| Rigorous bound from an approximate dual, paid for with primal bounds | Neumaier, Shcherbina (2004) [ref. 38](references.md#refs); Jansson, Chaykin, Keil (2008) [ref. 39](references.md#refs) | eigenvalue penalty, Section 4 |
| Diagonal shift that convexifies over a box (αBB) | Adjiman, Dallwig, Floudas, Neumaier (1998) [ref. 60](references.md#refs) | shifted bound, Section 4; optimized shifts, Section 6 |
| Dual bound of a large sparse semidefinite program from a log-determinant barrier | Benson, Ye, Zhang (2000) [ref. 102](references.md#refs) | optimized shifts, Section 6 |
| Diagonal of the inverse from a sparse factor | Erisman, Tinney (1975) [ref. 104](references.md#refs) | optimized shifts, Section 6 |
| Box from the model's rows (feasibility-based bounds tightening) | Belotti, Cafieri, Lee, Liberti (2010) [ref. 44](references.md#refs) | Section 5 |
| Ceiling of Lagrangian bounds for AC OPF | Zhang, Kim, Zavala (2022) [ref. 61](references.md#refs) | Proposition 1 |
| Exact elimination of the circuit laws; box rules on the stored rows; exact-rational proof on the solver's coefficients; optimized shifts on the penalized Lagrangian of a local OPF solve; unbalanced four-wire scope | this note | Sections 3, 5, 6, 10 |

![Two columns joined by arrows. Inherited: Lagrangian bound at a local solver's multipliers in OPF (Phan 2012); KKT plus PSD Hessian test (Molzahn, Lesieutre, DeMarco 2014); rigorous bounds from approximate duals (Neumaier–Shcherbina 2004, Jansson et al. 2008); αBB diagonal shift (Adjiman et al. 1998); feasibility-based bounds tightening (Belotti et al. 2010). Added in this note: application to the unbalanced current-voltage OPF; the test along the circuit laws after exact elimination; the same bounding applied to the reduced Lagrangian of a local OPF solve, whether the test passes or not; a shift proved in exact rationals, or chosen per variable on a large sparse model; a box from the solver model's own rows.](assets/global_bounds/flow_contributions.svg)

*Figure 4.* Inherited ingredients (left) and what this note adds to each
(right).

### Compared with `testGlobalOpt`

| | `testGlobalOpt` (MATPOWER `sdp_pf`) | this method (`bound_opf_global_optimum`) |
|---|---|---|
| Curvature matrix | SDP dual matrix ``\mathbf{A}``: the Lagrangian Hessian in rectangular voltages | reduced Hessian ``M``: the same curvature, with the same inertia (Section 3) |
| Cost | one sparse assembly and a shifted Cholesky factorization; no SDP solve | one sparse assembly, a sparse elimination and an eigenvalue problem or factorization per block; no SDP solve |
| Output | pass or fail, with the complementarity value | a lower bound and the gap to the candidate, also when the test fails |
| Solver residuals | judged by heuristic tolerances (a small identity shift) | priced into the bound, with rounding allowances or exact rationals (Sections 4 and 6) |
| Input | MATPOWER case and multipliers, mapped to squared magnitudes and P/Q flows | the rows of the solved JuMP model, read as stored |
| Scope | balanced single-phase-equivalent cases (transmission test systems) | this package's OPF models with affine and quadratic rows; run on unbalanced four-wire distribution feeders (ENWL) |

The detailed comparison, with Phan's bound and the SDP-based methods, is in
Section 8.

## 1. The question

The multiconductor OPF is nonconvex, and nonconvex programs can have several
local optima; Bukhsh et al. document AC OPF cases with two or more
([ref. 36](references.md#refs)). A solver status `LOCALLY_SOLVED` reports
that approximate first-order conditions hold at one point and says nothing
about the others.

A **certificate** would settle the question with two numbers that bracket
the global optimum,

```math
\mathrm{LB} \;\le\; \mathrm{OPT} \;\le\; \mathrm{UB},
```

where ``\mathrm{UB}`` is the objective of a point proved feasible and
``\mathrm{LB}`` is a value no feasible point can beat. When the two are
close, that point is globally optimal to within the gap. Global solvers
compute such brackets by spatial branch and bound, splitting the domain and
bounding each piece with a convex relaxation. That is reliable but expensive,
because nonconvex quadratic programs are NP-hard in general and even deciding
AC feasibility is NP-hard on tree networks (see the complexity section of
the [bounds references](bounds/references.md)).

We ask how much of the lower half of the bracket one local solve already
provides. The computation reuses the solver's multipliers and needs sparse
factorizations and, per decoupled block, an eigenvalue problem. Measured times
for models of 92 to 186,116 variables, from hundredths of a second to
40 seconds, are under [Performance](@ref global-bounds-performance).

## 2. Weak duality and the classical condition

We write the OPF as a quadratically constrained quadratic program (QCQP) over
``x \in \mathbb{R}^n``,

```math
\min_x \; f(x) \quad \text{subject to} \quad \ell_i \le g_i(x) \le u_i,
\quad i = 1, \dots, m,
```

with ``f`` and every ``g_i`` quadratic. An affine function counts as a
quadratic with zero Hessian, and a variable bound as a row with
``g_i(x) = x_j``. The multipliers ``y_i`` carry the sign JuMP uses for a
minimization: ``y_i \ge 0`` on a lower side, ``y_i \le 0`` on an upper side,
free on an equality. We write ``b_i`` for the side the sign selects, so
``b_i = \ell_i`` when ``y_i > 0`` and ``b_i = u_i`` when ``y_i < 0``.

**Lemma 1 (weak duality).** Define the Lagrangian

```math
L(x) \;=\; f(x) \;-\; \sum_{i=1}^m y_i \bigl(g_i(x) - b_i\bigr).
```

Then ``f(x) \ge L(x)`` for every feasible ``x``.

*Proof.* For a row with ``y_i > 0``, feasibility gives
``g_i(x) \ge \ell_i = b_i``, so ``y_i (g_i(x) - b_i) \ge 0``. For ``y_i < 0``
we have ``g_i(x) \le u_i = b_i`` and the product is again nonnegative, and an
equality row makes it zero. Subtracting nonnegative terms from ``f`` can only
lower it. ∎

The lemma needs nothing from the multipliers except their signs; in
particular it needs neither the KKT conditions nor a converged solve. A
multiplier with the wrong sign for its side, or one on an infinite side, can
be replaced by zero, so any multipliers at all give a valid ``L``. Good
multipliers can make it tight, but the multipliers of a local optimum need
not, as the low-voltage point of the worked example shows (Section 4). Since ``L`` is quadratic and
carries no constraints of its own, the lemma turns into the bound

```math
\mathrm{OPT} \;\ge\; \min_{x \in \mathcal{S}} L(x)
\quad\text{for any set } \mathcal{S} \supseteq \mathcal{F},
```

where ``\mathcal{F}`` is the feasible set. Everything that follows is about
choosing ``\mathcal{S}`` large enough to make the minimum easy and small
enough to keep it finite.

**Theorem 1 (classical sufficient condition).** Let ``x^\star`` be feasible,
with sign-valid multipliers ``y`` such that

1. *stationarity:* ``\nabla L(x^\star) = 0``;
2. *complementarity:* ``y_i (g_i(x^\star) - b_i) = 0`` for every ``i``;
3. *curvature:* ``\nabla^2 L \succeq 0``, that is, ``d^\top \nabla^2 L\, d
   \ge 0`` for every ``d \in \mathbb{R}^n``.

Then ``x^\star`` is a global minimizer.

*Proof.* Condition 3 makes ``L`` convex and condition 1 makes ``x^\star`` its
minimizer over ``\mathbb{R}^n``, while condition 2 gives
``L(x^\star) = f(x^\star)``. For any feasible ``x``, Lemma 1 then gives
``f(x) \ge L(x) \ge L(x^\star) = f(x^\star)``. ∎

A converged local solver satisfies conditions 1 and 2 approximately, since
they are the KKT conditions. Condition 3 is the global ingredient, and it is
a condition on the multipliers: ``\nabla^2 L = \nabla^2 f - \sum_i y_i
\nabla^2 g_i`` weighs each constraint's curvature by its price. Because ``L``
is quadratic, the condition holds on all of ``\mathbb{R}^n`` at once.

!!! note "Not the local second-order condition"
    The local second-order sufficient condition asks for positive curvature
    only on the critical cone and proves only local optimality. The critical
    cone consists of the linearized feasible directions along which the
    objective does not change to first order at the KKT point. It can be
    larger than the tangent space obtained by treating every active
    inequality as an equality: for ``\min -x^2`` subject to ``x \ge 0``, the
    origin is stationary with a zero multiplier, the tangent space is
    ``\{0\}``, the critical cone is ``\{d \ge 0\}``, and every small positive
    step decreases the objective.

## 3. Eliminating the circuit laws

In the explicit-neutral current-voltage OPF, Kirchhoff's current law and
Ohm's law are affine in the rectangular voltages and currents. The
nonconvexity sits in the device power definitions (``P = \mathrm{Re}(V \bar
I)``, which is bilinear), the voltage magnitude floors (``|V|^2 \ge
v_{\min}^2``), and the magnitude variables that feed droop curves. We collect
the affine equalities as ``A x = b``.

Dualizing an affine row cannot repair negative curvature, because affine rows
contribute nothing to ``\nabla^2 L``. We need not dualize them at all,
however. Every feasible point lies in the affine set ``\mathcal{A} = \{x : A
x = b\}``, so it is enough for ``L``, now built from the remaining rows only,
to be convex along ``\mathcal{A}``.

We assume the rows of ``A x = b`` are consistent and linearly independent.
Mathematically, inconsistent rows mean the model is infeasible. The verified
path establishes this by exact elimination, which also removes dependent
rows; the estimate instead keeps an independent subset of rows chosen by a
sparse QR and relaxes the others, which can only enlarge ``\mathcal{A}`` and
so keeps the bound valid (Section 6). To parametrize ``\mathcal{A}``, choose a set ``J`` of
basic variables whose columns form an invertible square block
``B = A_{:,J}``, and let ``K`` hold the remaining, nonbasic variables. A point
of ``\mathcal{A}`` is then fixed by its nonbasic part. We pick an **anchor**
``x_0``, any point that satisfies the affine equalities (in practice it is
built from the solver's candidate ``\hat x``, Section 4), and with
``w = x_K - x_{0,K}`` we have

```math
x = x_0 + Z w, \qquad Z_{K,:} = I, \qquad Z_{J,:} = -B^{-1} A_{:,K} .
```

The columns of ``Z`` span the directions that preserve the affine
equalities, which we call circuit-feasible directions. They are generally not
OPF-feasible: in the example below, a step along ``Z`` from either solution
keeps Ohm's law but violates the load equation. Theorem 2 asks for curvature
over the whole affine set, not only near feasible points, which is what makes
it a global statement. The free coordinates ``w`` are displacements of
original variables, which will let bounds on the variables bound them in
Section 4. On ``\mathcal{A}`` the Lagrangian becomes

```math
L(x_0 + Z w) \;=\; c + g^\top w + \tfrac12\, w^\top M w,
\qquad
c = L(x_0),\quad g = Z^\top \nabla L(x_0),\quad M = Z^\top \nabla^2 L\, Z ,
```

with the **reduced Hessian** ``M`` and the **reduced gradient** ``g``.

**Theorem 2 (reduced-space condition).** Let ``L`` be built from the rows
other than ``A x = b``, so that every feasible point lies in ``\mathcal{A}``.
Let ``x^\star`` be feasible, with sign-valid multipliers on those rows such
that ``Z^\top \nabla L(x^\star) = 0``, complementarity holds, and
``M \succeq 0``, that is, ``w^\top M w \ge 0`` for every ``w``. Then
``x^\star`` is a global minimizer.

*Proof.* Restricted to ``\mathcal{A}``, ``L`` is convex with a stationary
point at ``x^\star``, so ``f(x) \ge L(x) \ge L(x^\star) = f(x^\star)`` for
every feasible ``x``, all of which lie in ``\mathcal{A}``. ∎

The requirement ``M \succeq 0`` is weaker than ``\nabla^2 L \succeq 0``
because it concerns a subspace only, and the multipliers of the affine rows
drop out of it. In the current-voltage model this is what makes the
difference: the bilinear power rows have indefinite Hessians in the full
space, but the network ties voltages and currents together, and along those
ties the curvature can be positive.

The gain is relative to a full-space test of the current-voltage model only.
Eliminating Ohm's and Kirchhoff's laws amounts to the substitution
``I = Y V``, which turns each bilinear power row into the quadratic form of the
power-injection model. When the free coordinates are the voltages, ``M`` is
therefore the Hessian of the power-injection Lagrangian with the same
multipliers. When the voltages determine the point of ``\mathcal{A}``, other
free coordinates differ from them by an invertible linear change of
variables, and the two matrices have the same inertia. A
power-injection test such as `testGlobalOpt` (Section 8) already works with
this curvature.

### A worked example: one line, one load

A source at 1 pu feeds a constant-power load ``p`` through a line of
resistance ``r``. To keep everything on paper we take one phase and real
quantities, with the receiving voltage ``V`` and the current ``I`` as
variables:

```math
\min_{V, I} \; I \quad\text{s.t.}\quad
V + r I = 1 \;\;\text{(Ohm's law)}, \qquad
V I = p \;\;\text{(load)}, \qquad
0 \le V \le 1.1,\;\; 0 \le I \le I_{\max} .
```

The objective is the power drawn from the source. We choose ``r = 1/4``,
``p = 3/4`` and ``I_{\max} = 4``, values that binary floating point stores
exactly, so that every number below can be checked against the very model the
code sees. Substituting ``V = 1 - rI`` gives ``I^2 - 4I + 3 = 0``, whose roots
are the familiar high- and low-voltage solutions ``(I, V) = (1, 3/4)`` and
``(3, 1/4)``. The feasible set consists of these two points, so both are
local minima, and the global optimum is ``I = 1``. Figure 5 shows the
geometry: the affine set is the line of Ohm's law, and it meets the load's
hyperbola in exactly these two points.

![The (I, V) plane with Ohm's law V = 1 − I/4 as a straight line, the load V·I = 3/4 as a hyperbola, and their two intersections at (1, 3/4) and (3, 1/4) inside the variable box.](assets/global_bounds/circuit_plane.svg)

*Figure 5.* The worked example in the ``(I, V)`` plane. Ohm's law is the
affine set (a line); the load is a hyperbola. Their two intersections are
the whole feasible set, so each is an isolated local minimum. The direction
``Z`` keeps Ohm's law and leaves the hyperbola.

With JuMP's sign convention, stationarity reads
``\nabla f = \nu \nabla(V + rI) + y \nabla(VI)``, that is
``(0, 1) = \nu (1, r) + y (I, V)``. Hence ``\nu = -yI`` and

```math
y \;=\; \frac{1}{V - rI} \;=\; \frac{1}{1 - 2rI} \;=\; \frac{1}{1 - I/2}.
```

The full Hessian of ``L`` is ``-y\begin{pmatrix} 0 & 1 \\ 1 & 0
\end{pmatrix}``, with eigenvalues ``\pm y``, so it is indefinite at both
points. These multipliers are the only ones that make either point
stationary (``\nu`` does not enter the Hessian), and Theorem 1 therefore
certifies neither point. Taking ``V`` as basic and ``I`` as nonbasic gives
``Z = (-r, 1)^\top`` and

```math
M \;=\; Z^\top \nabla^2 L\, Z \;=\; 2 y r .
```

At ``I = 1`` we get ``y = 2`` and ``M = 1 > 0``, so Theorem 2 certifies the
high-voltage solution as the global optimum. Along the line the Lagrangian is
``L = \tfrac12 (I - 1)^2 + 1``, whose minimum 1 equals the objective. At
``I = 3`` we get ``y = -2`` and ``M = -1``, and the Lagrangian along the line
is ``L = -\tfrac12 (I - 3)^2 + 3``. The low-voltage solution is not
certified, which is correct, since ``I = 3`` costs more than ``I = 1``.

The power-injection form of the same model reaches the same verdicts.
Substituting ``I = (1 - V)/r`` leaves ``V`` as the only variable, with
objective ``(1 - V)/r`` and load row ``(V - V^2)/r = p``. Stationarity of
``(1 - V)/r - y\,\bigl((V - V^2)/r - p\bigr)`` gives
``y = 1/(2V - 1)``, the same multiplier as before, and the Hessian is
``2y/r``. At ``V = 3/4`` this is ``y = 2`` and a Hessian of 16; at
``V = 1/4`` it is ``y = -2`` and −16. Since ``dV = -r\, dI``, the Hessian in
``V`` is ``M / r^2``, so the two tests agree in sign at both points. The
reduced test certifies what a power-injection test certifies; the full
current-voltage Hessian is the one that misses. Figure 1, at the top of
this note, plots the two Lagrangians along Ohm's law.

The computation is short enough to repeat with any QCQP solver. With JuMP and
Ipopt, from two starting points:

```@example gbnote
using JuMP, Ipopt

r, p = 1 / 4, 3 / 4
function local_solution(I0)
    m = Model(Ipopt.Optimizer)
    set_silent(m)
    set_attribute(m, "tol", 1e-12)
    @variable(m, 0 <= V <= 1.1, start = 1 - r * I0)
    @variable(m, 0 <= I <= 4, start = I0)
    @constraint(m, V + r * I == 1)
    load = @constraint(m, V * I == p)
    @objective(m, Min, I)
    optimize!(m)
    y = dual(load)
    return (I = value(I), V = value(V), y = y, reduced_curvature = 2 * y * r)
end
sols = [local_solution(0.5), local_solution(3.5)]
```

The power-injection form, solved on its own, returns the same multipliers,
and its Hessian ``2y/r`` has the sign of ``M`` at both points:

```@example gbnote
function injection_solution(V0)
    m = Model(Ipopt.Optimizer)
    set_silent(m)
    set_attribute(m, "tol", 1e-12)
    @variable(m, 0 <= V <= 1.1, start = V0)
    load = @constraint(m, (V - V^2) / r == p)
    @objective(m, Min, (1 - V) / r)
    optimize!(m)
    y = dual(load)
    return (V = value(V), y = y, injection_curvature = 2 * y / r)
end
inj = [injection_solution(0.8), injection_solution(0.2)]
@assert all(isapprox(a.y, b.y; rtol = 1e-6) for (a, b) in zip(sols, inj))
@assert all(sign(a.reduced_curvature) == sign(b.injection_curvature)
            for (a, b) in zip(sols, inj))
inj
```

The reduced test is a real gain over the plain full-space test, but the full
space can be repaired in another way. One could add the redundant row
``\|Ax - b\|^2 = 0``, which holds on the feasible set, with a large
multiplier; that adds a large multiple of ``A^\top A`` to the Hessian, and by
Finsler's lemma, when ``M \succ 0``, a large enough multiple makes the full
Hessian positive definite, so Theorem 1 applies to the augmented model.
The two routes trade one choice for another. Exact elimination needs a basis
of ``A`` and no multiple, and it also covers the semidefinite case
``M \succeq 0``. The penalty needs a multiple and no basis. The note develops
the elimination first, because it gives the reduced form ``c``, ``g``, ``M``
that Sections 4 and 5 bound. Section 6 returns to the penalty: on large
models a basis is the expensive part of the computation, and the estimate
tries the penalty route first there.

## 4. From a test to a bound

On a real model Theorem 2 rarely holds exactly. The solver stops with a
small reduced gradient ``g \ne 0``, complementarity holds only to a
tolerance, and ``M`` may be slightly or genuinely indefinite in some
directions. We still want a number, and Lemma 1 provides one as soon as we
bound the Lagrangian over a set ``\mathcal{S}`` smaller than ``\mathcal{A}``:
on ``\mathcal{A}`` alone the minimum is ``-\infty`` whenever ``M`` has a
negative eigenvalue or ``g`` has a component outside the range of ``M``.

Suppose a box ``[\underline{x}, \overline{x}]`` contains every feasible
point; Section 5 explains where it comes from. Because the free coordinates
are displacements of the nonbasic variables, the box bounds them directly,

```math
|w_k| \;\le\; \rho_k \;=\; \max\bigl(x_{0,k} - \underline{x}_k,\;
\overline{x}_k - x_{0,k}\bigr), \qquad k \in K,
```

symmetrized about the anchor, and we write ``R = \|\rho\|_2``. The basic
variables' bounds are not used for the radius, but they are not lost either,
since as rows they are dualized like any other. We obtain

```math
\mathrm{OPT} \;\ge\; \min_{|w_k| \le \rho_k}\; c + g^\top w + \tfrac12 w^\top M w .
```

### Two ways to bound the minimum

Minimizing a nonconvex quadratic over a box is itself NP-hard, so we bound
this minimum from below in closed form, in one of two ways.

The **eigenvalue penalty**, used by the estimate, bounds the quadratic by its
worst direction. With ``\lambda = \lambda_{\min}(M)`` and ``t = \|w\| \le
R``, the inequalities ``g^\top w \ge -\|g\|\,t`` and ``w^\top M w \ge \lambda
t^2`` give

```math
c + g^\top w + \tfrac12 w^\top M w \;\ge\; c + \min_{0 \le t \le R}
\Bigl(-\|g\|\, t + \tfrac12 \lambda\, t^2\Bigr).
```

The minimum on the right is ``-\|g\|^2 / (2\lambda)``, at
``t = \|g\|/\lambda``, when ``\lambda > 0`` and that point lies inside the
ball, and otherwise the value at ``t = R``. Jansson et al. use the same
mechanism for semidefinite programs ([ref. 39](references.md#refs)): a
negative eigenvalue is paid for with the squared size of the region.

The **shifted bound**, used by the verified path, convexifies the quadratic
instead. For any diagonal ``S \succeq 0`` with ``M + S \succ 0`` we add
``\tfrac12 \sum_k S_k (w_k^2 - \rho_k^2)``, which is nonpositive on the box
and vanishes at its corners, so the sum stays below ``L`` on the box while
being convex. Its unconstrained minimum is therefore a lower bound:

```math
c + g^\top w + \tfrac12 w^\top M w \;\ge\;
c - \tfrac12\, g^\top (M + S)^{-1} g \;-\; \tfrac12 \sum_k S_k \rho_k^2
\qquad \text{for all } |w_k| \le \rho_k .
```

*Proof.* On the box ``\tfrac12 \sum_k S_k (\rho_k^2 - w_k^2) \ge 0``, hence

```math
c + g^\top w + \tfrac12 w^\top M w \;\ge\;
c + g^\top w + \tfrac12 w^\top (M+S)\, w - \tfrac12 \sum_k S_k \rho_k^2 ,
```

and the convex quadratic on the right attains its unconstrained minimum
``c - \tfrac12 g^\top (M+S)^{-1} g - \tfrac12 \sum_k S_k \rho_k^2`` at
``w = -(M+S)^{-1} g``. ∎

The added quadratic is the αBB underestimator of Adjiman et al.
([ref. 60](references.md#refs)) on a box centered at the anchor, with
``\alpha_k = S_k / 2``. With a uniform shift ``S = \sigma I`` the bound is
the Lagrangian dual function of the trust-region subproblem over the ball
``\|w\|^2 \le R^2``, with ``\sigma/2`` as the multiplier of the ball
constraint. That dual has no gap ([refs. 40, 41](references.md#refs)), so its
supremum over ``\sigma`` equals the minimum over the ball, which the
eigenvalue penalty bounds from below; at its best ``\sigma`` the shifted
bound is never weaker than the eigenvalue penalty on the same radius. In the
so-called hard case the supremum is approached only as ``M + \sigma I``
becomes singular, so a strictly positive definite shift reaches it to within
any margin rather than exactly.

### The two treatments compared

In one dimension both treatments are exact at their best. Take
``\varphi(w) = \tfrac12 w - \tfrac12 w^2`` on ``|w| \le 1``, so that ``c =
0``, ``g = 0.5``, ``M = -1`` and ``\rho = 1``, with true minimum
``\varphi(-1) = -1``. The eigenvalue penalty gives ``-0.5 - 0.5 = -1``. For
the shift we maximize ``-g^2 / (2(M + S)) - \tfrac12 S \rho^2`` over ``S >
-M``; the derivative vanishes where ``M + S = |g| / \rho``, so ``S = 1.5``,
and the bound ``-\tfrac{0.25}{2 \cdot 0.5} - \tfrac12 \cdot 1.5 = -1`` is
exact too. A larger shift such as ``S = 3`` gives ``-1.5625``, which is valid
but looser.

![A concave function on the interval from −1 to 1 and two convex underestimators obtained by adding a multiple of w² − 1: with the optimal multiple, the free minimum is −1, the true minimum; with a larger multiple, it is −1.5625.](assets/global_bounds/curvature_payment.svg)

*Figure 6.* The one-dimensional example. Adding ``\tfrac{S}{2}(w^2 - 1)``,
which vanishes at the ends of the box and is negative inside, gives a convex
function below ``\varphi`` on the box. With the optimal shift its free
minimum is the true minimum −1; an oversized shift pushes the free minimum
down to −1.5625.

The two treatments part ways in several dimensions when the radii are
unequal, because the eigenvalue penalty charges the worst direction to the
whole radius ``R`` while a diagonal shift charges each coordinate its own
``\rho_k``. Take ``\varphi(w) = \tfrac12(-w_1^2 + 2 w_1 w_2 + w_2^2)`` on
``|w_1| \le 1`` and ``|w_2| \le 10``, with ``g = 0``. For fixed ``w_1`` the
minimum over ``w_2`` is at ``w_2 = -w_1``, with value ``-w_1^2``, so the true
minimum is −1. The matrix ``M = \begin{pmatrix} -1 & 1 \\ 1 & 1
\end{pmatrix}`` has eigenvalues ``\pm\sqrt2`` and ``R^2 = 101``, so the
eigenvalue penalty gives ``-\tfrac12 \sqrt2 \cdot 101 \approx -71.4``. A
diagonal shift needs ``(S_1 - 1)(1 + S_2) > 1`` and costs ``\tfrac12 (S_1 +
100\,S_2)``, and letting ``S_2 \to 0`` and ``S_1 \to 2`` drives the bound to
the true −1. The model has no affine rows, so both paths work in the same
coordinates: the estimate's eigenvalue penalty gives −71.4, and the verified
path, whose two shift proposals are not the optimal diagonal shift, proves
−2.52. The penalty route of Section 6, requested with `full_space = :always`,
minimizes ``w_2`` out as above and reaches −1. (The objective's own box bound, −½ + 0 − 10 = −10.5, is larger than
the first and is what the estimate returns; see below.)

Back at the low-voltage point of the worked example, ``c = 3`` because the
load row holds exactly, ``g = 0`` and ``M = -1``. The box ``0 \le I \le 4``
gives ``\rho = \max(3 - 0, 4 - 3) = 3`` (Ohm's law with ``V \ge 0`` implies
the same upper limit), so the bound is ``3 - \tfrac12 \cdot 1 \cdot 9 =
-1.5``. It is valid, since the optimum is 1, but it is weaker than what the
model states directly: the box alone gives ``I \ge 0``, and ``VI = 3/4`` with
``V \le 1`` forces ``I \ge 3/4``. Multipliers from a genuine local optimum can
thus bound the objective less well than elementary reasoning, so any
independently proved bound on the objective is worth combining with the
Lagrangian bound by taking the larger of the two. A lower bound on the
objective over the box alone is such a bound and costs almost nothing, and
both paths use it: each variable's own terms ``q x_k^2 + a x_k`` are minimized
exactly over its interval and each cross term ``c\, x_i x_j`` is bounded by
its extreme corner product (infinite sides allowed, with ``0 \cdot \infty =
0``), in exact rational arithmetic on the box. This is valid for any quadratic
objective and exact for an affine or separable one. With cross terms it can
lie below the objective's true minimum over the box, because each term is
bounded on its own: for ``(x - y)^2`` on ``[-1, 1]^2`` it gives −2, not 0.
Here it gives ``I \ge 0``, so the method returns 0 rather than −1.5, and
reports `diagnostics["bound_source"] = "objective_box"` with both values
under `terms`.

A tighter box improves this bound only when it cuts off the side where ``L``
decreases. Here ``L(I) = 3 - \tfrac12 (I - 3)^2`` reaches −1.5 at ``I = 0``,
so a box that used ``I \ge 3/4`` would give ``\rho = \max(3 - 3/4,\, 4 - 3)
= 9/4`` and the bound ``3 - \tfrac12 (9/4)^2 = 15/32``, with the same
multipliers. (The box rules of Section 5 do not derive this limit from the
bilinear load row.) A voltage floor ``V \ge 1/2`` acts differently: it caps
``I`` at 2 and so removes the low-voltage solution altogether, but a box
``0 \le I \le 2`` still contains ``I = 0``, and the Lagrangian from that
point would give −1.5 as before. One limit improves the bound, the other
excludes a solution.

### Where the gap comes from

Write ``\hat x`` for the solver's candidate, which need not be
optimal or even exactly feasible. The gap between its objective
``f(\hat x)`` and the Lagrangian bound ``\mathrm{LB}`` (`terms["lagrangian_bound"]`)
splits into parts that each have their own cause:

```math
f(\hat x) - \mathrm{LB} \;=\;
\underbrace{f(\hat x) - L(\hat x)}_{\text{complementarity}}
\;+\; \underbrace{L(\hat x) - c}_{\text{anchor correction}}
\;+\; \underbrace{c - \mathrm{LB}}_{\text{curvature, gradient, radius, margins}} .
```

The complementarity part collects multipliers left on limits that are not
quite active, together with residuals of the dualized rows, and it vanishes
as the solver tolerance is tightened. The anchor correction arises because
the candidate satisfies the affine rows only approximately: the anchor keeps
the candidate's nonbasic part and re-solves the basic variables so that the
rows hold. The last part is the price of the box. A small reduced gradient
costs ``\tfrac12 g^\top M^{-1} g`` when ``M`` is positive definite and up to
``\|g\| R`` otherwise, which is again a tolerance effect, while genuine
negative curvature costs up to ``\tfrac12 |\lambda| R^2``. In that last case
these multipliers cannot certify the point through this charge. Optimized
shifts (Section 6) reduce the charge; a relaxation or a global solver does not
depend on the multipliers. The result reports these parts under `terms`
(Section 6).

The reported `candidate_gap` is measured against the returned bound, the
larger of ``\mathrm{LB}`` and the objective's box bound. When the box bound
wins, subtract its improvement over ``\mathrm{LB}`` from the sum above to
recover the reported gap. At the low-voltage point of the worked example the
candidate's objective is 3: the gap to the Lagrangian bound is
``3 - (-1.5) = 4.5``, the box bound improves it by 1.5, and the reported gap
is ``3 - 0 = 3``. When the Lagrangian bound refuses altogether, the box bound
alone is returned (`diagnostics["lagrangian_refusal"]` keeps the reason) and
the decomposition does not apply.

### The negative-curvature finding

A gap is open for a reason the user can act on or for one they cannot, and
the size of an eigenvalue does not say which. An
eigenvalue has units of objective per squared coordinate, so it changes with
the unit of the coordinates and with the currency, while the bound does not.
The estimate therefore compares amounts of money. Each decoupled block ``b``
of ``M`` with ``\lambda_b < 0`` is charged ``\|g_b\| R_b + \tfrac12
|\lambda_b| R_b^2``; a flat block with the same gradient would be charged only
the first part, so the curvature costs

```math
P \;=\; \sum_{b:\ \lambda_b < -\varepsilon_b} \tfrac12\, |\lambda_b|\, R_b^2 .
```

The finding `I.GLOBAL.NEGATIVE_CURVATURE` is reported when the gap to
``\mathrm{LB}`` is open and ``P`` alone would keep it open. The gap is open
when it exceeds the tolerance

```math
\tau \;=\; a + r\,\max(|f(\hat x)|, |\mathrm{LB}|),
```

with ``r = 10^{-4}`` (the keyword `gap_rtol`) and ``a = 10^{-6}`` in objective
units (`gap_atol`). ``P`` must exceed ``\tau``, and also ``r`` times the larger of
``|f(\hat x)|`` and the gap ``|f(\hat x) - \mathrm{LB}|``. The second quantity
drops a ``P`` that is negligible in the gap. Every decision on a gap uses
``\tau``: this finding, `I.GLOBAL.GAP_FROM_COMPLEMENTARITY`, the acceptance of
the penalty route's bound, and the outcome that `profile_solution` reports.
The relative part alone cannot close a gap between values of opposite sign,
because the gap is then at least the larger magnitude.

An objective of zero gives no scale. At an optimum of value zero,
``f(\hat x)`` is itself solver residue: to first order it is the
complementarity of the active rows. The multipliers of the inactive rows,
their curvature and the gap are residue too, and all shrink with the solver
tolerance. The rule measures the candidate's residue as the sum of
``|y_i(g_i(\hat x) - b_i)|`` over the dualized rows, plus the size of the
anchor correction. Magnitudes are summed because the complementarity term can
cancel when the solver relaxes the limits. Where the residue is not zero and ``|f(\hat x)|`` is
at most twice the residue, the rule replaces ``|f(\hat x)|`` by the distance from ``f(\hat x)`` to
the farther end of the objective's range over the box. A gap below ``10^{-4}`` of the
objective's range then counts as closed for this finding, whatever the
reported relative gap says. That holds for every candidate this loosely
converged, also when the optimum is not zero; solve with tighter tolerances
first. The range needs both sides: where the box bounds the objective only on
the side of the optimum, or on neither,
the scale stays about ``|f(\hat x)|``, and the finding can report residue. A model
without any cost has no scale at all: its box bound 0 is returned and closes
the gap, and the finding reports a charge on the Lagrangian bound only above
``a``. That charge depends on the coordinates, so this finding can differ between
per unit and SI; the returned bound and its outcome do not.

If the coordinates are scaled by ``s``, ``\lambda_b`` is divided by
``s^2`` and ``R_b^2`` multiplied by it; if the prices are scaled, all three
amounts scale alike. The decision does not change in either case. (The
verified path adds a margin to its shift: 10⁻¹² times the larger of 1 and the
block's largest eigenvalue in magnitude (a rejected shift is enlarged further). The part from
the 1 is absolute, so it can change the decision where the block's entries, and
usually the objective with them, are far below 1.) Where
voltages and currents have different scale factors, the ball of radius
``R_b`` encloses the box differently and the bound itself can change; the
finding then describes the bound that was computed. ``\varepsilon_b`` is ten
times what rounding can do to ``\lambda_b``, estimated from the entries of the
block itself, so it scales with ``\lambda_b``. A block that mixes large and
small coordinates can hide the curvature of one behind the entries of the
other, so an eigenvalue that fails this test is tested again with each
coordinate divided by its box radius.

The bound pays for rounding as well: its charge is
``\tfrac12(\varepsilon'_b - \lambda_b) R_b^2`` for every block with
``\lambda_b < \varepsilon'_b``, where ``\varepsilon'_b`` is the allowance
itself, also where ``\lambda_b`` is only rounding. On stiff blocks with a large
radius that can be the whole gap. An example is ``10^6(x-y)^2 -
\tfrac12 10^{-8}(x^2+y^2) + 10^{-3}`` on ``[-100,100]^2``: the curvature
costs 10 % of the objective, and the estimate has a gap of about 35 %, because an
eigenvalue of ``-10^{-8}`` cannot be told from zero next to entries of
``2\cdot10^6``. The part of the charge that is not billed as curvature is
the method's own allowance, reported as `curvature_allowance` in the
diagnostics and `allowance_payment` in the finding's detail. On the penalty
route it includes the rounding of the kept block's entries (Section 6). When
it exceeds the same threshold by itself, the finding is reported with
`cause = "allowance"` and a message that blames the method and not the problem.

The verified path has no rounding to pay for, but its proof needs a shift
slightly larger than the best one. The allowance is then the cost of
that margin, computed from the block's eigenvalues (or of a whole Gershgorin shift, less the curvature it covers). In
the example the margin costs about 0.04, forty times the objective, so there
the verified bound is much looser than the estimate.

``P`` need not be the largest part of the gap, and the finding's detail gives
its `share`. ``P`` is what this route charges over a ball around the box, not
the lowest value the Lagrangian takes in the box, so it can be far larger than
the curvature could cost there. (A share above 1 means that the candidate is outside its limits:
a negative complementarity term then hides part of the gap.) Multipliers that are wrong, and not only loose, leave a gradient
``g_b`` whose charge grows with the first power of their error. That charge can
exceed ``P`` while ``P`` still rules out closing the gap. The penalty route
applies the same rule to its kept blocks (Section 6). With optimized shifts
there is no block to charge, so the amount is what the added curvature takes
off the bound at the candidate, and the finding has `cause = "shift"`. The verified path
uses the smaller cost of the two scalings it tries: the uniform one above, and
the one in coordinates divided by their radius; one of the two eigenvalues
must be negative beyond its rounding. Each cost includes its rounding, so on a
block whose scaled entries differ by about 10¹⁵ the reported cost can be mostly
rounding; it is an upper estimate there. The cost of its proved shift
is not used, because that shift also balances the gradient. At the low-voltage point of the
worked example ``P = \tfrac12 \cdot 1 \cdot 3^2 = 4.5``, which is the whole
gap to the Lagrangian bound, ``3 - (-1.5)``.

### The ceiling of the Lagrangian bound

Better multipliers and a better shift can raise the Lagrangian bound, but
only up to a limit set by a convex relaxation of the same model. Write the
reduced problem as the QCQP in ``w`` obtained by substituting
``x = x_0 + Z w`` into the dualized rows and adding the redundant constraints
``w_k^2 \le \rho_k^2``, which every feasible point satisfies. Its **Shor
relaxation** replaces ``w w^\top`` by a matrix variable ``W \succeq w
w^\top``, which turns every row into a linear constraint on ``(w, W)``; we
write ``z_{\mathrm{Shor}}(\rho)`` for its optimal value. With ``c``, ``g`` and
``M`` built from multipliers ``y``, write
``\beta(y, S) = c - \tfrac12 g^\top (M+S)^{-1} g - \tfrac12 \sum_k S_k
\rho_k^2`` for the shifted bound.

**Proposition 1 (Shor ceiling).** For every sign-valid ``y`` and every
diagonal ``S \succeq 0`` with ``M + S \succ 0``,
``\beta(y, S) \le z_{\mathrm{Shor}}(\rho)``. Hence
``\sup_{y, S} \beta(y, S) \le z_{\mathrm{Shor}}(\rho)``.

*Proof.* Dualize every row of the reduced QCQP, with ``y`` on the original
rows and ``S_k / 2 \ge 0`` on ``w_k^2 \le \rho_k^2``. The dual of the Shor
relaxation then asks for the largest ``\tau`` such that

```math
\begin{pmatrix} c' - \tau & \tfrac12 g^\top \\ \tfrac12 g & \tfrac12 (M + S)
\end{pmatrix} \succeq 0,
\qquad c' = c - \tfrac12 \sum_k S_k \rho_k^2 ,
```

because the left-hand matrix holds the coefficients of the Lagrangian plus
the box terms, minus ``\tau``, in the variables ``(1, w)``, and pairing it
with ``\begin{pmatrix} 1 & w^\top \\ w & W \end{pmatrix} \succeq 0`` gives
the Lagrangian of the relaxation. When ``M + S \succ 0``, the Schur
complement shows that the matrix is semidefinite exactly when
``c' - \tau - \tfrac12 g^\top (M+S)^{-1} g \ge 0``. The choice
``\tau = \beta(y, S)`` is therefore dual feasible, and weak conic duality
gives ``\beta(y, S) \le z_{\mathrm{Shor}}(\rho)``. ∎

The same argument covers the other forms of the bound. The zero-pivot proof
of Section 5 is the case ``S = 0`` with ``M \succeq 0`` and ``g`` in its
range, where the generalized Schur complement with the pseudoinverse applies.
A uniform shift ``S = \sigma I`` dualizes the single ball constraint
``\|w\|^2 \le R^2`` instead of the box, which is the setting of Phan's
trust-region dual (Section 8). The ball relaxation contains the box
relaxation, so its Shor value is no larger, and the eigenvalue penalty lies
below the ball's value. The ceiling applies to the Lagrangian bound only: the
objective's box bound uses the actual intervals rather than radii symmetrized
about the anchor, and it can exceed ``z_{\mathrm{Shor}}(\rho)``.

Proposition 1 has a direct consequence. Where the Shor relaxation of the
reduced model over this box is not exact, no choice of multipliers or
diagonal shift closes the gap; only a smaller box, as in branch and bound
(Section 11), or a stronger relaxation can. Zhang, Kim and Zavala
([ref. 61](references.md#refs)) order the bounds for AC OPF as
``z_{\mathrm{LD}} \ge z_{\mathrm{SDP}} \ge z_{\mathrm{SOC}}``. Their
Lagrangian dual ``z_{\mathrm{LD}}`` dualizes only the constraints that couple
buses and lines and keeps the nonconvex per-component subproblems, which are
minimized exactly, so it can exceed the SDP bound. Our bound dualizes every
nonaffine row and so sits at or below the Shor value.

The gap decomposition above splits ``f(\hat x) - \mathrm{LB}`` by its
numerical causes. Proposition 1 splits the distance from the shifted bound to
the optimum by what could close it. With
``\beta^\star = \sup_{y, S} \beta(y, S)``,

```math
\mathrm{OPT} - \beta(y, S) \;=\;
\underbrace{\mathrm{OPT} - z_{\mathrm{Shor}}(\rho)}_{\text{relaxation gap}}
\;+\; \underbrace{z_{\mathrm{Shor}}(\rho) - \beta^\star}_{\text{conic duality gap}}
\;+\; \underbrace{\beta^\star - \beta(y, S)}_{\text{multiplier and shift suboptimality}} .
```

The middle term is zero whenever the relaxation satisfies Slater's
condition. Only the last term responds to better multipliers or a better
shift; the first responds only to a smaller box or a stronger model.

## 5. Where the box comes from

The box enters the bound through the radius, which multiplies any negative
curvature, and in the verified path also singular curvature (Section 6). The
box must therefore be tight as well as valid, and we derive it only from rows
the model actually contains. Each rule
is an implication that holds at every feasible point.

The stored variable bounds and fixings come first. Quadratic caps add more: a
row ``x^\top Q x \le u`` with ``x^\top Q x = \sum_k d_k (l_k^\top x)^2`` and
all ``d_k > 0`` bounds each linear form by ``|l_k^\top x| \le \sqrt{u / d_k}``,
so a voltage cap ``|V_a - V_n|^2 \le v_{\max}^2`` bounds the real and
imaginary parts of the phase-to-neutral voltage. We obtain the factorization
from an exact rational ``LDL^\top`` of the stored form and refuse a form that
is only nearly semidefinite, because rounding can turn an intended ``|x + a
y| \le 1`` into an indefinite form. The rule covers rows with at most 12
variables in the form, which includes the voltage and current caps. A row
with a linear part, ``x^\top Q x + a^\top z \le u`` (a limit relaxed by an
allowance ``z``), is used once every variable of ``a^\top z`` has a bound, with
``u - \min_{\text{box}} a^\top z`` in place of ``u``, evaluated in exact
arithmetic. Each such row is applied once, and the rounds repeat until none
applies, so a chain of allowances in which one row bounds the allowance of
the next is followed to its end.

Device coil currents are bounded through their power rows. For a coil current
``c = c_1 + j c_2`` and voltage forms ``f = f_1 + j f_2``, the stored rows are
``P = f_1 c_1 + f_2 c_2`` and ``Q = \pm(f_2 c_1 - f_1 c_2)``, and Lagrange's
identity gives ``P^2 + Q^2 = (f_1^2 + f_2^2)(c_1^2 + c_2^2)``, the
rectangular form of ``|S| = |V|\,|I|``. Bounded ``P`` and ``Q`` together with
a voltage floor (a matching ``\ge`` row, or fixed source voltages; a linear
part in the floor row is bounded over the box the same way) then give
``|c| \le S_{\max} / |V|_{\min}``. We check the identity on the stored
coefficients rather than assume it from device metadata. Monitored voltage
magnitudes are handled the same way: a droop input ``u`` defined by
``u^2 = |V_a - V_b|^2`` (the sum of the squared real and imaginary parts) is
bounded by the matching voltage cap, compared coefficient
for coefficient.

Interval propagation through the affine rows then spreads these bounds to
other variables, repeated until no bound changes or a fixed limit of 50 sweeps
has run; this is feasibility-based bounds tightening
([ref. 44](references.md#refs)). A variable that appears in a single affine
row and nowhere else (no bound, no other row, not in the objective), such as
an earth current, is eliminated together with that row, which is an exact
projection because the row can always be satisfied by that variable.

A free coordinate without a finite bound has no radius to pay for negative
curvature with, but an unbounded direction does not force an infinite bound.
The reduced quadratic of a decoupled block ``b`` has a finite unconstrained
minimum, ``-\tfrac12 g_b^\top M_b^{+} g_b``, exactly when ``M_b \succeq 0``
and ``g_b`` lies in the range of ``M_b``; the simplest case is ``\min x^2``
over ``\mathbb{R}``, with the exact bound 0. The verified path proves this
with an exact ``LDL^\top`` of ``M_b`` without pivoting that allows a zero
pivot only when its column of the Schur complement is zero (a semidefinite
matrix has no nonzero entry in a zero row). With ``z = L^{-1} g_b``, the
minimum is finite if and only if ``z_k = 0`` at every zero pivot, and it
equals ``-\tfrac12 \sum_{D_k > 0} z_k^2 / D_k``. Boxed coordinates in the
same block are relaxed. Because the minimum over all of ``\mathbb{R}^k`` is
at most the minimum over a box, the same proof also bounds a fully boxed
block; the verified path tries it there too and keeps the larger of it and
the proved shift (Section 6). The estimate cannot check the range condition in
floating point, so it accepts a block only when it is positive definite
after its rounding allowance and its unboxed coordinates occur in no
retained affine row, whose elimination error would otherwise grow with them.
One case needs no floating-point test: a coordinate in no retained affine
row and in no term of the Lagrangian (no linear term, no curvature entry,
decided from the stored pattern) has exactly zero reduced gradient and
curvature, so it contributes nothing whatever its range. Such an inert
coordinate needs no radius in either method, and the penalty route of
Section 6 keeps it with a zero radius. A variable a hook adds and leaves
unused is one. A slack that ends inactive usually is not: an interior-point
solver leaves a small multiplier on its bound, which is a linear term of the
Lagrangian.

When a block with an unboxed coordinate is not accepted, the Lagrangian
bound refuses and names the coordinate. The method then returns the
objective's box bound if that is finite (Section 4), with the refusal kept as
a warning, and `:indeterminate` otherwise. Usually a refusal reflects the data:
two generators on one bus without reactive limits can exchange unlimited
reactive current at no cost, so the feasible set has no finite box in that
direction, and adding the limits the equipment really has restores the bound
(tutorial, Section 4).

## 6. The computation

Everything so far is exact real arithmetic. To trust the number we must also
account for how it is computed: what is read from the solver, in which
arithmetic the bound is evaluated, and how the circuit laws are handled on a
model too large for the elimination.

### From the stored model to the bound

We compute on the coefficients the solver received, reading the finalized
JuMP model's rows from the backend as raw MathOptInterface functions, with
nothing rescaled, merged or substituted on the way. Repeated terms are
combined in exact rational arithmetic, and a row whose combined coefficient
is not a Float64 is refused rather than rounded, so the bound is a statement
about the model as solved, in the scaling it was solved in. Row sides are
read strictly: only −Inf as a lower side and +Inf as an upper side mean
"absent", and a row whose sides admit no point (a lower side of +Inf, an
upper side of −Inf, or a lower side above the upper one) proves the model
infeasible (`E.GLOBAL.PROVEN_INFEASIBLE`) instead of being dropped.

From there both paths follow the same outline. We build the box (Section 5),
choose a basis and eliminate the affine equalities (Section 3), project the
multipliers to their sign and assemble ``L`` from the other rows, compute
``c``, ``g`` and ``M`` at the anchor, split ``M`` into decoupled blocks ``b``
(the connected components of its coupling graph), and bound each block with
its own radius, so that a negatively curved block does not charge its
curvature to the radius of the others. The estimate returns

```math
c + \sum_b \min_{0 \le t \le R_b} \Bigl(-\|g_b\|\, t + \tfrac12 \lambda_b t^2\Bigr)
```

minus its elimination and rounding margins, and the verified path returns

```math
c - \sum_b \Bigl(\tfrac12\, g_b^\top (M_b + S_b)^{-1} g_b
+ \tfrac12 \sum_{k \in b} S_k \rho_k^2\Bigr),
```

rounded down once. Whether ``M`` splits depends on the sparsity of
``\nabla^2 L`` and of ``B^{-1} A_{:,K}``; the elimination tends to couple
coordinates, and the tutorial's feeder has a single block.

### Estimate and verified path

The two paths differ in arithmetic and in their choice of basis. The default
`:estimate` evaluates every step in Float64 and subtracts allowances for
rounding (``\gamma_n``-style bounds plus an underflow term per product
([ref. 43](references.md#refs))), for the box propagation, and for the
elimination, whose error with the basis a sparse QR proposes is bounded
componentwise. Beyond `dense_limit` rows that bound comes from comparison
matrices of the sparse LU factors or, where they refuse, from a norm estimate
by a few solves with the factors, which is one more reason the result is an
estimate ([Accuracy of the basis elimination](@ref global-bounds-accuracy)). The QR orders unboxed variables first so that they become
basic where the rows allow. A column whose pivot is below 10⁻⁶ of the
largest coefficient of its row is left out of the basis when another column
can take its place without losing rank: such a column (a current tied to the
rest of the network only through line charging, for example) would make the
basic block close to singular. The eigenvalue comes from an eigensolver whose
own error is covered by a heuristic allowance. On
models with more than `dense_limit` affine equalities the estimate first
tries the [penalty route](#Without-a-basis:-the-penalized-Hessian), which needs
no basis.

The `:verified` path evaluates every step in exact rational arithmetic on the
stored Float64 data. It reduces the affine rows to exact row echelon form, so
``x = x_0 + Z w`` holds exactly and inconsistent rows prove infeasibility,
with a replayable certificate. It proposes the shift ``S`` in floating point,
trying a uniform shift and one scaled by each coordinate's radius, and proves
each proposal by an exact ``LDL^\top`` of ``M + S`` with positive pivots,
falling back to a Gershgorin shift; the larger proved bound is kept. On each
block it also tries the zero-pivot proof of Section 5: when ``M_b \succeq 0``
with ``g_b`` in its range, ``-\tfrac12 g_b^\top M_b^{+} g_b`` bounds the
block over its box with no radius term, and the larger of the two is kept
(`diagnostics["boxed_block_treatment"]` records which). Floating
point thus proposes but never enters the bound. The cost grows quickly with
size, so this path is meant for small models.

The two numbers therefore need not agree, and the difference can go either
way. Because the proof needs ``M + S`` strictly positive definite, the
proposal adds a small offset (``10^{-12}`` relative) to the shift that would
make it singular, which on ``\min -x^2`` over ``[-1, 1]`` anchored at 0
makes the verified bound −1.000000000001 against the estimate's
−1.0000000000000082. The choice of basis matters far more, because it changes
the free coordinates and with them both the radius and the reduced Hessian.
On the negatively curved example of the tutorial the verified bound is −61.7
against −80.5 \$/h for the estimate, and the basis accounts for all of it.
Holding the model and the multipliers fixed:

| Basis | Radius | Smallest reduced eigenvalue | Eigenvalue bound (\$/h) | Returned value (\$/h) |
|---|---|---|---|---|
| estimate | 2.19 | −14.58 | −80.52 | −80.52 |
| verified | 1.71 | −11.02 | −61.74 | −61.74 |

In the verified path's own coordinates the eigenvalue penalty agrees with its
proved shift to about ``2 \times 10^{-11}`` \$/h. The tutorial computes this
comparison live. The curvature treatment matters when the radii differ within one
coupled block, as in the two-variable example of Section 4.

!!! warning "Limits of the two paths"
    The estimate's derivation is exact, but its Float64 evaluation is not an
    outward-rounded enclosure. Reviews found two underflow counterexamples,
    both fixed and kept as regression tests; allowances are not a proof that none
    remain, which is why the estimate keeps its name. The verified shift
    proof requires strictly positive pivots, so on a singular block it pays a
    shift on the squared radius. Both proofs are therefore tried on every
    boxed block and the larger bound is kept; neither dominates. The
    zero-pivot proof ignores the box: for ``\min (x - y)^2`` over ``[-10^8,
    10^8]^2`` with zero multipliers it gives 0, the optimum, where a shift
    alone gave about −40,000. The shift uses the box and can win even when
    the zero-pivot proof succeeds: for ``\min (x - y - 3)^2`` over ``[-1,
    1]^2``, anchored at the origin, ``M`` is singular, ``g`` lies in its
    range and the unconstrained minimum is 0, but ``x - y \le 2`` on the box,
    so the box minimum is 1, which the proved shift reaches to within its
    offset. A singular block whose gradient leaves its range, or a block with
    negative curvature, has only the shift. Tight limits keep the offset
    small.

### Without a basis: the penalized Hessian

The elimination needs a basis of ``A`` and the block ``B^{-1} A_{:,K}``,
which has one row per basic variable and one column per free coordinate and
is dense. On a feeder model with 57,254 variables that is the expensive part
of the estimate (145 s, measured on 2026-12-14), and on one with 171,846
variables its workspace (58 GiB) exceeds the default limit. The penalty route
of Section 3 works on the full set of variables instead and needs only sparse
factorizations of matrices the size of the model. The estimate tries it first
on models with more than `dense_limit` affine equalities.

The route replaces the circuit laws by a penalty. What then remains is a
quadratic over the box, and there are three ways to bound it, which differ in
how they treat the directions without positive curvature:

| Step | What it does with those directions | Work | Where it is tight |
|:---|:---|:---|:---|
| kept block | keeps the coordinates responsible and charges their curvature to a ball around their box | one solve per kept coordinate | no negative curvature along the circuit laws |
| diagonal shift | adds the smallest curvature, at equal cost per kept coordinate, that makes the quadratic convex | a few factorizations | the same cases, when that cost is within the accepted gap |
| optimized shifts | chooses an added curvature for every boxed variable, and new multipliers for the circuit laws, to raise the bound | up to 200 factorizations | also reduces the gap under negative curvature |

The kept block comes first below, because the other two build on it.

#### The penalized Lagrangian

Here ``L`` dualizes every row, the circuit laws included, with the multipliers
the solver reports, so that ``\nabla L`` is close to zero at the candidate
``\hat x``. Each affine equality is scaled by a power of two, which changes no
rounding, so that its largest coefficient lies between 1 and 2; we write the
scaled rows as ``\hat A x = \hat b``. For a weight ``\sigma > 0`` the penalty
``\tfrac{\sigma}{2}\|\hat A x - \hat b\|^2`` is zero at every feasible point,
so there

```math
f(x) \;\ge\; L(x) \;=\; q(x) := L(x) + \tfrac{\sigma}{2}\,\|\hat A x - \hat b\|^2,
\qquad
\nabla^2 q = K := \nabla^2 L + \sigma\, \hat A^\top \hat A .
```

Any lower bound on ``q`` over a set that contains the feasible points is a
lower bound on the objective, for every ``\sigma > 0``. The weight decides
how good the bound is, not whether it holds.

#### The worked example without a basis

In the example of Section 3 the scaled row is
Ohm's law itself, ``V + rI = 1``, and in the order ``(V, I)``

```math
K = \begin{pmatrix} \sigma & \sigma r - y \\ \sigma r - y & \sigma r^2 \end{pmatrix}.
```

Both solutions are feasible stationary points, so ``\nabla q(\hat x) = 0``
and ``q(\hat x + d) = f(\hat x) + \tfrac12 d^\top K d``. We minimize over the
voltage displacement ``d_V`` first, which is possible because its pivot
``\sigma`` is positive. What is left on the current is the Schur complement

```math
\sigma r^2 - \frac{(\sigma r - y)^2}{\sigma} \;=\; 2yr - \frac{y^2}{\sigma}
\;=\; M - \frac{y^2}{\sigma} .
```

This is the reduced curvature ``M = 2yr`` of Section 3 minus a term that
vanishes as ``\sigma`` grows (Figure 7). At the high-voltage solution
(``y = 2``, ``M = 1``) it is ``1 - 4/\sigma``, positive exactly when
``\sigma > 4``: that is the multiple Finsler's lemma asks for. The minimum
over ``d_I`` is then 0, and the bound is 1, the objective. With a weight that
is too small the bound is loose but still valid: at ``\sigma = 2`` the
curvature is −1, the current can move by at most 3 inside its box
``[0, 4]``, and the bound is ``1 - \tfrac12 \cdot 9 = -3.5``. At the
low-voltage solution (``y = -2``, ``M = -1``) the curvature is
``-1 - 4/\sigma``, negative for every weight, and the bound is
``3 - \tfrac92 (1 + 4/\sigma) = -1.5 - 18/\sigma``.

![The curvature left on the current, 2yr − y²/σ, against the penalty weight σ on a logarithmic axis: at the high-voltage solution it crosses zero at σ = 4 and rises to 1; at the low-voltage solution it stays below −1 and rises to it.](assets/global_bounds/penalty_curvature.svg)

*Figure 7.* The worked example without a basis: the curvature left on the
current after the voltage is minimized out of the penalized Lagrangian. It
rises to the reduced curvature of Section 3 from below. At ``I = 1`` it is
positive from ``\sigma = 4`` on; at ``I = 3`` no weight makes it positive.

The low-voltage bound shows what this loses under negative curvature. The
elimination gives −1.5 there (Figure 1), and the penalty gives less for every
weight, because the minimum over ``d_V`` ignored the voltage's box: ``d_V`` is
free to leave Ohm's law at a cost proportional to ``\sigma``, and negative
curvature makes that worthwhile. Where the curvature is nonnegative nothing is
lost. The optimized shifts below recover the −1.5. The numbers above, from the
solver's multipliers:

```@example gbnote
using LinearAlgebra

# Curvature left on I after V is minimized out, and the bound over 0 ≤ I ≤ 4.
function penalty_route(sol, σ)
    K = [σ σ*r-sol.y; σ*r-sol.y σ*r^2]
    left = K[2, 2] - K[1, 2]^2 / K[1, 1]
    radius = max(sol.I - 0, 4 - sol.I)
    return (curvature = left, bound = sol.I + min(0.0, left * radius^2 / 2))
end
high, low = sols
@assert all(isapprox(penalty_route(s, σ).curvature, 2 * s.y * r - s.y^2 / σ; rtol = 1e-6)
            for s in sols, σ in (2.0, 8.0, 1e6))
@assert isapprox(penalty_route(high, 8.0).bound, 1.0; rtol = 1e-6)      # σ > 4: the objective
@assert isapprox(penalty_route(high, 2.0).bound, -3.5; rtol = 1e-6)     # σ < 4: valid, loose
@assert isapprox(penalty_route(low, 1e6).bound, -1.5 - 18 / 1e6; rtol = 1e-6)
@assert all(penalty_route(low, σ).bound < -1.5 for σ in (2.0, 8.0, 1e6)) # below the elimination's −1.5
[(σ = σ, high = penalty_route(high, σ), low = penalty_route(low, σ)) for σ in (2.0, 8.0, 1e6)]
```

#### The kept block

In a network model the coordinates are split into a factored set ``U``,
minimized out as the voltage was, and a kept set ``C`` of boxed coordinates,
bounded over their box as the current was. The identity below splits ``q``
accordingly, into a quadratic in the kept coordinates and a remainder that is
small when the linear solves are accurate. With ``d = x - \hat x`` and
``g = \nabla q(\hat x)``, substitute ``d_U = z + W d_C + e`` for a vector
``z``, a matrix ``W`` and a new free vector ``e``. This is a change of
variables, valid for any ``z`` and ``W``:

```math
\begin{aligned}
q(\hat x + d) &= q(\hat x) + c_0 + \hat g^\top d_C + \tfrac12\, d_C^\top M_C\, d_C
 + e^\top (r_z + R_W d_C) + \tfrac12\, e^\top K_{UU}\, e, \\
c_0 &= g_U^\top z + \tfrac12 z^\top K_{UU} z, \qquad
r_z = g_U + K_{UU} z, \qquad R_W = K_{UU} W + K_{UC}, \\
\hat g &= g_C + W^\top r_z + K_{CU} z, \qquad
M_C = K_{CC} + W^\top K_{UU} W + W^\top K_{UC} + K_{CU} W .
\end{aligned}
```

With ``z = -K_{UU}^{-1} g_U`` and ``W = -K_{UU}^{-1} K_{UC}`` the residuals
``r_z`` and ``R_W`` vanish and ``M_C`` is the Schur complement of the
example. The solves are done in floating point, so the residuals are small
and not zero, and the identity accounts for them: if
``K_{UU} \succeq \theta D_U^2`` for some ``\theta > 0``, where ``D^2`` is the
diagonal of ``K``, the two terms in ``e`` are together at least
``-\|D_U^{-1}(r_z + R_W d_C)\|^2 / (2\theta)`` for every ``e``. The accuracy
of the solves therefore changes how tight the bound is and not whether it
holds. What the bound does rest on is the test
``K_{UU} \succeq \theta D_U^2``: a sparse Cholesky factorization of the
scaled block shifted by ``\theta = 10^{-9}`` must succeed, with allowances
for its rounding. The kept block ``\hat g^\top d_C + \tfrac12 d_C^\top M_C
d_C`` gets the eigenvalue penalty of Section 4, block by block, with the box
radii of Section 5.

The factored block is block diagonal over the connected components of its
graph, and so is its inverse. A kept coordinate therefore needs a column of
``W`` only on the components it is coupled to, and ``M_C`` is block diagonal
over the groups of kept coordinates that share a component. Each component is
factored and solved on its own and each group has its own dense block, so the
work is the sum over components of their size times their coupled kept
coordinates. On a multiperiod model that sum grows with the number of
periods, where one dense block grew with its square.

A coordinate is kept when its pivot in that factorization is not above
``\theta``: the penalty and the Lagrangian together give it no curvature
once the others are fixed. These are flat directions of the Lagrangian
inside the circuit laws, and the bound needs their box. On the
57,254-variable model, 776 coordinates are kept. A coordinate without a
finite box cannot be kept, since it has no radius; its boxed neighbors in
``K`` are kept in its place, and when that leaves no positive definite block
the route refuses.

#### The penalty weight

The example shows the lower limit of the weight: below a threshold the
curvature left on the kept coordinates is negative. The route detects this
before it forms ``M_C``, by counting the negative eigenvalues of ``K`` from
the signs of the pivots of an ``LDL^\top`` factorization of the unit-diagonal
matrix shifted by ``10^{-6}`` (Sylvester's law of inertia; the shift keeps the
pivots of flat directions away from zero, where the count would be
unreliable). The upper limit comes from the arithmetic. A coordinate that only
the Lagrangian curves has a pivot of order ``h/\sigma`` on the unit-diagonal
scale, where ``h`` is the size of ``\nabla^2 L``; when ``\sigma`` is large
enough to push that below ``\theta``, the coordinate is taken for flat.
Between the two limits lies a window, and it can be narrow. On the
171,846-variable model, with the weight as a multiple of the largest entry of
``|\nabla^2 L|`` (measured on 2026-12-14):

| weight | outcome |
|---|---|
| 10² | refused: 24 negative eigenvalues |
| 10³ | bound, 4,897 kept coordinates |
| 10⁴ | refused: no positive definite block (9,347 coordinates flagged) |
| 10⁵ | refused: no positive definite block (28,386 flagged) |
| 10⁶ | refused: no positive definite block (65,562 flagged) |

The estimate therefore tries the weights 10² to 10⁸ in decades. Every weight
that gives a bound gives a valid one, so the largest bound is kept. The trials
stop at a bound within the accepted gap, 10⁻⁴ of the objective, and when two
consecutive weights leave the kept block with negative curvature that the
larger weight did not halve: by the monotonicity seen in Figure 7, a larger
weight is then not expected to remove it.

#### A diagonal shift instead of the kept block

Forming ``M_C`` takes one solve per kept coordinate. On the 171,846-variable
model, with its 4,897 kept coordinates, that is nearly all of the route's time.
The kept coordinates can be given curvature of their own instead. Inside the
box the product ``(x_j - \ell_j)(u_j - x_j)`` of the distances to the two
limits is nonnegative, so subtracting a multiple of it can only lower the
function: for any ``s \ge 0`` on boxed coordinates and every ``x`` in the box,

```math
q(x) \;\ge\; q_s(x) := q(x) - \tfrac12 \sum_j s_j\, (x_j - \ell_j)(u_j - x_j),
\qquad
\nabla^2 q_s = K + S, \quad S = \operatorname{diag}(s).
```

This is the shifted bound of Section 4, written on the actual limits
``\ell_j`` and ``u_j`` of each variable instead of a symmetric interval around
the anchor. If ``K + S \succeq \theta D^2`` with ``\theta > 0``, the identity
above bounds the minimum of ``q_s`` over all ``x`` with nothing kept, for one
factorization and a few solves. The price is at most
``\tfrac18 \sum_j s_j (u_j - \ell_j)^2``, reached where every variable is in the
middle of its box.

This step spreads the shift so that every kept coordinate has the same largest
cost, and a bisection on a grid of quarter decades finds the smallest one whose
Cholesky succeeds. The shift must exceed the threshold ``\theta`` on the scale
of ``K``, so its cost is proportional to ``\theta`` and to the weight. The step
therefore uses ``\theta = 10^{-11}`` in place of ``10^{-9}``, raised to three
times the rounding allowances of the test where those are larger, and weights
up to 10⁵ only.

The diagonal shift runs before the kept block, on models where forming ``M_C``
would be expensive, and its bound is used only when it is within the accepted
gap.

#### [Optimized shifts](@id global-bound-optimized-shifts)

Under negative curvature the choice of ``s`` decides how tight the bound is,
and the worked example shows what a good choice achieves. At the low-voltage
solution take ``\sigma = 20``. Minimizing out the voltage leaves the orange
curve of Figure 8, which bends down more than the Lagrangian along Ohm's law
and gives the kept block's bound of −2.4. Now subtract
``\tfrac{s}{2} I (4 - I)`` with ``s = 1.5``, and add ``\lambda = 6`` to the
multiplier of Ohm's law, which changes nothing at a feasible point because
Ohm's law holds there. The result is convex, and its free minimum is −1.5 at
``I = 0``: the minimum of the Lagrangian over the box, as in Section 4. The
two changes remove one loss each. The kept block loses 0.9 because the voltage
gains by leaving Ohm's law; the new multiplier prices that departure, and the
minimizer ``(V, I) = (1, 0)`` satisfies Ohm's law again. The shift removes the
negative curvature, and it costs nothing at ``I = 0`` because it vanishes at
the edge of the box.

![The Lagrangian of the low-voltage solution along Ohm's law, concave and equal to −1.5 at I = 0; the penalized Lagrangian with the voltage minimized out, below it and equal to −2.4 at I = 0; and the same function with a shift on the current and a changed multiplier, convex with its free minimum −1.5 at I = 0.](assets/global_bounds/shift_on_current.svg)

*Figure 8.* The low-voltage solution without a basis, at ``\sigma = 20``. The
kept block bounds the orange curve over the box, at −2.4. The shift makes the
function convex (green), and its free minimum is −1.5, the smallest value of
the Lagrangian (black) in the box.

Both numbers follow from the two-by-two matrix ``K`` above:

```@example gbnote
# Free minimum over (V, I) of the penalized Lagrangian at I = 3, with the shift
# s on 0 ≤ I ≤ 4 and the multiplier of Ohm's law changed by λ.
function shifted_bound(sol, σ, s, λ)
    K = [σ σ*r-sol.y; σ*r-sol.y σ*r^2+s]
    isposdef(K) || return -Inf
    # gradient at the candidate: λ on Ohm's law, and the slope of the shift
    g = [λ, λ * r - s / 2 * (4 - 2 * sol.I)]
    return sol.I - s / 2 * sol.I * (4 - sol.I) - g' * (K \ g) / 2
end
@assert isapprox(penalty_route(low, 20.0).bound, -2.4; rtol = 1e-6)
@assert isapprox(shifted_bound(low, 20.0, 1.5, 6.0), -1.5; rtol = 1e-6)
@assert shifted_bound(low, 20.0, 3.0, 6.0) < -1.5          # a larger shift costs more
@assert shifted_bound(low, 20.0, 1.0, 6.0) == -Inf         # too small: not convex
(kept_block = round(penalty_route(low, 20.0).bound; digits = 3),
 optimized = round(shifted_bound(low, 20.0, 1.5, 6.0); digits = 3),
 larger_shift = round(shifted_bound(low, 20.0, 3.0, 6.0); digits = 3))
```

The bound does not pass −1.5 here, and the optimum is 1. The multiplier of the
load row stays as the solver returned it, and the Lagrangian with that
multiplier takes the value −1.5 inside the box, so no shift can do better.

On a network model every boxed variable may get a shift. The inequality holds
for every ``s \ge 0`` and every change ``\lambda`` of the multipliers of the
circuit laws, so the best bound of this form is

```math
\max_{s \ge 0,\ \lambda}\ \min_x\; q(x) + \lambda^\top(\hat A x - \hat b)
 - \tfrac12 \sum_j s_j\, (x_j - \ell_j)(u_j - x_j).
```

The inner minimum is a concave function of ``(s, \lambda)``, because it is a
minimum of affine functions of them, and it is finite only where ``K + S`` is
positive semidefinite. The maximization is the Lagrangian dual in which each
box is written as the constraint ``(x_j - \ell_j)(u_j - x_j) \ge 0``. By the
argument of Proposition 1 it cannot exceed the Shor relaxation of the model
with those constraints.

A large model rules out a semidefinite solver here, so the route uses a
barrier that only needs sparse factorizations, as dual-scaling methods for
semidefinite programs do ([ref. 102](references.md#refs)). It adds
``\tfrac{\mu}{2} \log\det(K + S)``, which keeps ``K + S`` positive definite,
and raises the sum for a decreasing sequence of ``\mu`` with a limited-memory
quasi-Newton method ([ref. 103](references.md#refs)) in ``\log s`` and
``\lambda``. With ``x^*`` the inner minimizer, ``Z = (K+S)^{-1}`` and ``c_j`` the
center of the box, the derivative with respect to ``s_j`` is

```math
\tfrac12 \Bigl[ (x^*_j - c_j)^2 + \mu Z_{jj} - \tfrac14 (u_j - \ell_j)^2 \Bigr].
```

Without the barrier term it says when a shift should grow: when the minimizer
lies outside that variable's box. Only the diagonal of ``Z`` is needed. It
follows from the entries of ``Z`` on the pattern of the sparse Cholesky factor
([ref. 104](references.md#refs)), at a cost comparable to the factorization, so
no dense matrix is formed.

At the optimum ``K + S`` is singular in the directions that limit the bound. A
minimum computed with the plain solves is then wrong by more than the gap, so
the iteration uses the matrix it has factored, ``K + S - \theta D^2``,
throughout. What it returns is only a proposal: the bound is computed
afterwards from ``s`` and ``\lambda``, with the definiteness test and the
allowances of the diagonal shift. The iteration stops after
`shift_factorizations` factorizations (200 by default), when the gap is
closed, or when it no longer makes progress. It works at the weight 10⁴, and
at 10⁵ when that gives no bound.

A gap that remains has one of three causes: the multipliers of the other
constraints, which are not changed; the relaxation itself; and an iteration
that stopped early.

#### Bounded and estimated quantities

As in the rest of the estimate, computed quantities carry allowances, and not
every allowance is a bound:

| quantity | treatment |
|---|---|
| assembly of ``K``, ``g`` and ``q(\hat x)`` | ``\gamma_n``-style rounding bounds, as in the basis elimination |
| ``K_{UU} \succeq \theta D_U^2`` | Cholesky of the shifted block, with bounds on its backward error, the scaling and the assembly |
| residuals ``r_z``, ``R_W`` of the solves | computed and bounded; charged through ``\theta`` as above |
| rounding of ``K_{CC} + K_{CU} W`` | bounded entrywise and charged with each coordinate's box radius, ``\tfrac12 \rho^\top \lvert E \rvert \rho``; an entry of ``M_C`` not above its own rounding bound is dropped and charged the same way, so that coordinates coupled only through rounding keep their own radius |
| the term ``W^\top R_W`` of ``M_C`` | estimated, not bounded |
| eigenvalue of each kept block | eigensolver with a heuristic allowance, as in the basis elimination |

The two kinds of shift form no kept block, so only the first three rows apply
to them, and the estimated term does not occur.

The kept block is a difference of terms of the size of ``\sigma``, so the
eigenvalue of a flat kept coordinate is often negative by rounding alone. For
the finding of Section 4, ``\varepsilon_b`` therefore includes the rounding of
the block's entries (rows four and five of the table), which the bound itself
charges separately. Curvature of the kept block that is negative beyond
rounding is a property of the multipliers and of the finite weight together:
as the example shows, a larger weight can remove it. The finding's detail
names the matrix (`matrix`, `"kept_block"` here).

The fifth row of the table needs a word. ``M_C`` is formed without storing ``W``, as
``K_{CC} + K_{CU} W + W^\top R_W``, which is the same matrix. The last term
multiplies ``W`` by the residual of its own solves, which is itself at
rounding level, so a bound on it is a bound on rounding with ``W`` as the
amplifier: on the 171,846-variable model that bound is 2.5 in objective
units, where the estimate is 0.005 and the candidate's objective is 1,495.
The term is estimated from the two parts of it that are computed. The
antisymmetric part of ``K_{CU} W`` is exactly minus that of ``W^\top R_W``,
and the diagonal of ``W^\top R_W`` is formed with the computed residual. The
symmetric off-diagonal part is not observed; the factor 3 on the estimate is
meant to cover it, and nothing proves that it does. Both figures are
reported, in `diagnostics["full_space"]["kept_block_rounding"]`.

#### [Order of the steps](@id global-bound-route-order)

Every step gives a valid bound, so the estimate may take the largest, and the
order only decides the time (Figure 9). A bound counts as closed when it is
within `gap_atol` plus 10⁻⁴ of the larger magnitude of objective and bound.

1. **Diagonal shift**, at weights up to 10⁵, where the kept block would be
   expensive.
2. **Kept block**, over the weights in ascending order.
3. **Optimized shifts**, when the gap is still open.

Two signs during the first two steps show that the kept block will not close
the gap: no small shift was enough at a weight where the kept block is
expensive, or a weight had no positive definite factored block. The route then
goes to the optimized shifts at once, and returns to the remaining weights
only if the optimized shifts gained nothing. It does not take this shortcut
when `gap_rtol` is below 10⁻⁴.

The basis elimination follows unless the penalty route closed the gap or its
bound comes from the optimized shifts. When the penalty route refused, the
basis elimination's result is the answer; when both gave a bound, the larger is
returned. After optimized shifts it is left out on models above `dense_limit`,
because its charge is coarser: one eigenvalue for a whole curvature block over
the ball around the box, against one shift per variable over the box itself.
That is a cost rule from measurements and not a theorem. On the 25 reduced ENWL
feeder solves with negative curvature the optimized shifts always gave the
larger bound (Section 10). The basis elimination still runs when the
objective's box bound is the larger one, or when the candidate violates a row
by more than a normalized 10⁻⁶.

![A flow from the Lagrangian through a decision on the number of affine equalities. Larger models enter the penalty route, whose three steps are tried while the gap is open: a diagonal shift where the kept block would be expensive, the kept block, and the optimized shifts. Its bound is returned when the gap is closed or the optimized shifts gave it; otherwise the basis elimination runs as well and the larger bound is returned. Smaller models go to the basis elimination directly.](assets/global_bounds/flow_two_routes.svg)

*Figure 9.* The two routes of the estimate with the default
`full_space = :auto`. With `:always`, smaller models enter the penalty route
too, and the basis elimination also runs whenever a gap remains.

On models whose Lagrangian is convex along the circuit laws the two routes
agree: on the twelve reduced ENWL feeders of
`scripts/global_bound/benchmark_enwl.jl`, in both of its scenarios, the
kept block gave a bound on 22 of the 24 runs, and its relative gap
differed from the basis elimination's by less than 3·10⁻⁶ (measured on
2026-12-14 with `full_space = :always`). The other two have negative curvature.

## 7. What a lower bound proves

This is the main limitation, stated in brief at the top of this note.
A lower bound says how much better than the candidate ``\hat x`` any
feasible point could be, so a small gap means nothing feasible is much cheaper. It cannot
say that the candidate itself is feasible. A certificate needs an upper bound
from a point that satisfies every row, and a solver's point satisfies
equalities only to a residual.

Small residuals do not imply feasibility, because rows can conflict jointly.
With ``-1 \le x \le 0``, ``0 \le y \le 1`` and ``x + 2^{-60} y \ge 2^{-60}``,
the point ``(0, 0)`` violates the last row by a normalized ``10^{-18}``, yet
the only feasible point is ``(0, 1)`` and ``\min y^2`` has optimum 1, not 0.
An upper bound therefore needs a point that satisfies every row exactly, or a
proof that a feasible point exists near the candidate, for example an
interval Newton or Krawczyk test on the equality system
([ref. 45](references.md#refs)). The package does not implement such a test.

One conclusion is available already. The candidate's objective is evaluated
exactly and rounded up, so a negative gap against a verified bound proves the
candidate infeasible (tutorial, Section 7).

## 8. Related work

Convex relaxations bound the OPF from below whatever the local solution: the
semidefinite (SDP) relaxation of Lavaei and Low
([ref. 35](references.md#refs)), its moment hierarchy
([ref. 51](references.md#refs)), and the second-order cone and quadratic
convex (QC) relaxations ([ref. 52](references.md#refs)), surveyed by Molzahn
and Hiskens ([ref. 50](references.md#refs)). Their cost is a conic solve, and
their tightness varies by case. Spatial branch and bound closes the remaining
gap, as in Phan's Lagrangian branch and bound for OPF
([ref. 53](references.md#refs)), Alpine's adaptive partitioning
([ref. 54](references.md#refs)), Gurobi's nonconvex quadratic solver, and
SDP-based bound tightening that proves global optimality on PGLib cases
([ref. 55](references.md#refs)). Oustry, D'Ambrosio, Liberti and Ruiz
([ref. 91](references.md#refs)) compute certified bounds from the SDP
relaxation of the AC OPF, the concern the verified method here has for the
Lagrangian bound; we have not compared with it.
The package uses Gurobi only as an independent reference (Section 9).

Phan ([ref. 53](references.md#refs), Section 3.2 and Table 1) evaluated the
Lagrangian dual function of the power-injection OPF at the multipliers Ipopt
returns, and then ascended the dual from there. The inner problem keeps the
boxes on active and reactive generation and replaces the voltage limits by
one sphere, ``\sum (e^2 + f^2) \le \sum V_{\max}^2`` over the rectangular
voltage components, optionally with the annulus
``\sum (e^2 + f^2) \ge \sum V_{\min}^2``. That inner problem is a
trust-region subproblem, solved exactly through the smallest eigenvalue
(Theorem 1 of ref. 53). This is the closest precedent to Lemma 1 combined
with the ball and eigenvalue bound of Section 4. In Table 1 of ref. 53 the dual
function at Ipopt's multipliers equals the dual optimum on the IEEE 14-, 30-
and 57-bus cases and the New England 39-bus case (NE39), falls about 6 %
short on the IEEE 118-bus case and about 0.5 % short on the IEEE 300-bus
case, and projected subgradient ascent closes the 118-bus gap.

Molzahn, Lesieutre and DeMarco ([ref. 30](references.md#refs)) turned the
multipliers of a local solution into a pass or fail test, substituting them
into the dual of the SDP relaxation. Their test is an instance of Theorem 1. The variables
are the rectangular voltages ``x``, the power balance, flow and magnitude
rows are quadratic forms ``x^\top \mathbf{Y} x``, and the generator powers
that carry the cost are lifted as separate variables. The dual matrix
``\mathbf{A}`` collects the forms weighted by their multipliers, so it plays
the role of the Lagrangian's Hessian in the voltages. The test asks for
``\mathbf{A} \succeq 0`` and ``\operatorname{tr}(\mathbf{A}\mathbf{W}) = 0``
with ``\mathbf{W} = x x^\top``, and for a semidefinite ``\mathbf{A}`` the
equation ``x^\top \mathbf{A} x = 0`` holds exactly when ``\mathbf{A} x = 0``,
which is stationarity in the voltages. A pass therefore certifies global
optimality without the condition on the nullity of ``\mathbf{A}`` that
earlier exactness results prescribed. It does establish exactness of the
relaxation's value: a feasible candidate ``x`` and a dual-feasible value
``d = f(x)`` give ``d \le p_{\mathrm{SDP}} \le f(x) = d``. A failed test
leaves global optimality open. On the IEEE test
systems the condition verified the 14-, 30- and 57-bus cases, and the
118-bus case once a minimum branch resistance was imposed, but not the
300-bus case. The test is implemented in `testGlobalOpt` of MATPOWER's
`sdp_pf` package ([ref. 49](references.md#refs)), which builds ``\mathbf{A}``
from MATPOWER's bus, voltage and branch-flow multipliers (converting
magnitude multipliers to squared magnitudes and apparent-power flow
multipliers to active and reactive parts), tests semidefiniteness by a
Cholesky factorization of ``\mathbf{A}`` plus a small multiple of the
identity, and returns a pass or fail flag with the complementarity value.

Barzegar, Molzahn and Su ([ref. 32](references.md#refs)) keep the local
multipliers where the dual matrix is already semidefinite and re-optimize the
others in a reduced SDP, which yields a bound that is always valid, weaker
than the full relaxation and faster to compute. Xu et al.
([ref. 33](references.md#refs)) carry the condition to higher orders of the
moment hierarchy, replacing the semidefinite constraints by determinant-based
necessary conditions so that certification becomes the feasibility of a
linear program. Learned dual proxies ([ref. 34](references.md#refs)) produce
dual-feasible points of the SDP relaxation directly.

Theorem 1 is the starting point of the global optimality theory for QCQPs
([refs. 56, 57](references.md#refs)). For the trust-region subproblem, a
quadratic over a ball of positive radius, the condition is also necessary
([refs. 40, 41](references.md#refs)), and its global minimizer is
characterized by a shift ``\sigma \ge 0`` with ``H + \sigma I \succeq 0``.
Necessity in general needs a constraint qualification: ``\min x`` subject to
``x^2 \le 0`` has a global minimizer and no multiplier at all.

A floating-point solver does not guarantee exact dual feasibility, and
rigorous bounds have long paid for that with bounds on the primal variables.
Neumaier and Shcherbina ([ref. 38](references.md#refs)) turn an approximate
LP dual into a rigorous bound by bounding the residual reduced cost over a
box, and exact rational MIP solvers use this as a fast safe bounding step
([ref. 59](references.md#refs)). Jansson, Chaykin and Keil
([ref. 39](references.md#refs)) do the same for semidefinite programs,
subtracting the negative eigenvalues of the dual slack weighted by upper
bounds on the primal variable's eigenvalues, as implemented in the VSDP
toolbox ([ref. 58](references.md#refs)). Our eigenvalue penalty applies this
mechanism to the reduced Lagrangian, our shifted bound is the αBB
underestimator of Adjiman et al. ([ref. 60](references.md#refs)) minimized
without constraints, and our box comes from feasibility-based bounds
tightening ([ref. 44](references.md#refs)).

| Implementation | What it certifies | Multipliers | When the test fails | Arithmetic |
|---|---|---|---|---|
| Phan ([ref. 53](references.md#refs)) | a lower bound on the power-injection OPF, closed by branch and bound | from Ipopt, then projected subgradient ascent | still a bound (P/Q boxes and a voltage sphere or annulus, solved as a trust-region subproblem) | floating point |
| `testGlobalOpt`, MATPOWER `sdp_pf` ([ref. 49](references.md#refs)) (MATLAB, BSD-3) | global optimality of a MATPOWER OPF solution via the SDP dual ([ref. 30](references.md#refs)) | from the local solution, mapped to squared magnitudes and P/Q flows | indeterminate (flag 0) | floating point; shifted Cholesky test |
| Barzegar et al. ([ref. 32](references.md#refs)) | an SDP-based lower bound | fixed where the dual is PSD, re-optimized elsewhere | still a bound (reduced SDP solve) | conic solver |
| VSDP ([ref. 58](references.md#refs)) (MATLAB/Octave with INTLAB) | rigorous bounds on an SDP's optimal value | an approximate SDP dual | bound with an eigenvalue correction | verified (interval) |
| this package, `bound_opf_global_optimum` | a lower bound on the stored current-voltage OPF | from the local solution, sign-projected | still a bound when every free coordinate is boxed or its block needs no radius and, for `:verified`, a shift is proved; otherwise indeterminate (the larger of it and the objective's box bound) | `:estimate` (Float64 with allowances) or `:verified` (exact rationals) |

`testGlobalOpt`, VSDP and this package are open source; for Phan and for
Barzegar et al. we rely on the published methods. Eliminating the affine
current-voltage rows does not weaken the curvature requirement relative to
`testGlobalOpt`: the substitution ``I = Y V`` gives back the power-injection
quadratic forms, so ``M`` has the curvature of the power-injection
Lagrangian (Section 3). The differences lie elsewhere. Where `testGlobalOpt`
returns pass or fail, our method returns a bound over the box whenever every
free coordinate is boxed or its block needs no radius and, for `:verified`, a
shift is proved, and `:indeterminate` otherwise (Sections 4 and 5). It works
on explicit-neutral current-voltage models as stored, it can prove the bound
in exact arithmetic (Section 6), and it falls back to the objective's box
bound when the multipliers are weak (Section 4). Against Phan's bound, the
diagonal shift charges each coordinate its own radius instead of one sphere,
and Proposition 1 with a uniform shift covers the ball setting of ref. 53. Whether
the method is new beyond this combination, and how it ranks against
relaxations, are scientific claims for the multi-graph book.

## 9. How the claims are checked

The tests compare the bounds with values that do not come from the code under
test. Closed forms cover tiny QCQPs whose optimum and bound are derived by
hand: the worked example of Section 3 (the test sets "Global bound: one line,
one load, two solutions (tech note)" and "Global bound: the objective's box
bound beats weak multipliers"), the objective's box bound and the unboxed
blocks of Section 5 and its zero-pivot proof on boxed blocks (with the cases
where it refuses and the shift decides), the two-variable example with unequal
radii of Section 4, the wrong local optimum of ``\min x`` subject to
``x^2 = 1``, adverse multipliers, dependent equalities and decoupled blocks. On
random nonconvex models the bound must never exceed the exact objective of
points feasible by construction, and on the engine test cases it is compared
with independent nonconvex branch-and-bound bounds from Gurobi. These checks
form the records `global-bound-closed-form`, `global-bound-box-and-unboxed`,
`global-bound-verified-unboxed`, `global-bound-verified-boxed-semidefinite`,
`global-bound-gurobi`, `global-bound-verified`,
`global-bound-full-space-stage`, `global-bound-diagonal-shift` and
`global-bound-optimized-shifts` in
[Verification methods & evidence](validation.md).

## 10. Closure on ENWL feeders

The bound is useful only where its gap is small, and that depends on the
operating point. We measured how often it is small on the 128 reduced ENWL
low-voltage feeders of the BMOPF draft benchmark, whose models have 92 to 9,374
variables. Each feeder is solved in two scenarios. In `base`, the DER keep
their active-power capacity and get a reactive capability of power factor 0.9.
In `der2`, the DER active-power capacity is doubled, which pushes many feeders
into export. The objective is the active power imported at the source bus, so
the solver uses all the DER power the limits allow. Each case is solved by
Ipopt at `tol = 1e-6` and at `tol = 1e-10`, and bounded by the estimate twice:
by the basis elimination alone (`full_space = :never`), and with the penalty
route in front of it (`:always`). The default `:auto` uses the penalty route on
the largest of these feeders only, those with more than 4,000 affine
equalities. The relative gap in this section is the candidate's objective minus
the bound, divided by the objective's magnitude. The field
`candidate_gap_relative` divides by the larger magnitude of the two instead,
which gives the same value to within the gap itself where the gap is small, and
a smaller one where the bound is far below a negative objective: 18 % for the
22 % below. The net import is close to zero or negative on many `der2` cases,
so ratios of different cases are not comparable.

| Ipopt `tol` | scenario | `full_space` | median gap | gap ≤ 1e-6 | gap ≤ 1e-4 | gap ≤ 1e-2 | negative curvature |
|---|---|---|---|---|---|---|---|
| 1e-6 | `base` | `:never` | 2.1e-2 | 0 | 0 | 13 | 3 |
| 1e-6 | `base` | `:always` | 2.1e-2 | 0 | 0 | 13 | 2 |
| 1e-6 | `der2` | `:never` | 2.6e-3 | 0 | 0 | 106 | 23 |
| 1e-6 | `der2` | `:always` | 2.6e-3 | 0 | 0 | 110 | 23 |
| 1e-10 | `base` | `:never` | 2.2e-6 | 13 | 125 | 125 | 3 |
| 1e-10 | `base` | `:always` | 2.1e-6 | 13 | 125 | 125 | 2 |
| 1e-10 | `der2` | `:never` | 2.6e-7 | 104 | 105 | 105 | 23 |
| 1e-10 | `der2` | `:always` | 2.6e-7 | 101 | 105 | 114 | 23 |

Each row covers 128 solves. All are locally solved except one `base` case, which
Ipopt reports as locally infeasible. With `:always` its bound lies above the
objective of the infeasible point, and the table leaves that negative gap out
of the counts. The last column counts the solves with the finding
`I.GLOBAL.NEGATIVE_CURVATURE`. Every call returned `:bounded`.

The numbers come from `scripts/global_bound/closure_enwl.jl`, run on
2027-01-02; the feeder data is not part of this repository. They describe
these feeders, scenarios and this objective, and no others.

Three observations follow.

The solver tolerance decides whether a gap is small. At `tol = 1e-6` no case
has a gap below ``10^{-4}``. The complementarity term of Section 4 dominates
there: an interior-point solver leaves a multiplier on every inactive limit,
and their sum scales with the tolerance. At `tol = 1e-10` the median gap
falls by about four orders of magnitude. The tighter solve took
1.13 times as long in the median (recorded on 2026-12-10 while several solves
shared the machine, so indicative only). Setting the small multipliers to zero
instead is not a substitute. In a trial on six feeders at `tol = 1e-6`, which
no committed script reproduces, it loosened the bound on four: the reduced
Hessian of these models is positive semidefinite but singular, so the reduced
gradient that the change introduces is charged at first order, ``\|g\| R``,
and that exceeded the complementarity it removed.

Negative curvature decides whether the gap closes. At `tol = 1e-10`, the 230
solves without the finding have gaps between ``1.1 \times 10^{-7}`` and
``2.2 \times 10^{-5}``. The 25 locally solved cases with it stay open by either
route, 23 of them `der2` cases, but by very different amounts:

| 25 solves with negative curvature | smallest gap | median gap | largest gap | gap ≤ 1 % | gap ≤ 5 % |
|---|---|---|---|---|---|
| basis elimination (`:never`) | 1.2e-2 | 0.78 | 8.4 | 0 | 0 |
| penalty route (`:always`) | 3.0e-4 | 0.018 | 0.11 | 9 | 22 |

The penalty route makes every one of the 25 gaps smaller, by a factor between
9 and 240, and in all of them its bound comes from the optimized shifts. They
charge each variable over its own limits. The basis elimination charges one
eigenvalue over a ball, and that ball depends on which basis the
factorization happens to select.

The negative curvature comes from the constant-power load equations.
`diagnostics["negative_curvature_sources"]` splits the curvature along the
most negative direction by row name. Over the same 25 cases, bounded by the
basis elimination, the share of its negative
part carried by each kind of row is:

| rows | median share | minimum share |
|---|---|---|
| `load_power` (real and imaginary) | 0.914 | 0.791 |
| `generator_p_upper` | 0.083 | 0.000 |
| each other kind of row, and the objective | 0.000 | 0.000 |

The load rows are equalities ``\mathrm{Re}(V \bar I) = p``, so their
multipliers are free in sign, and here they are close to the marginal cost of
imported power. Voltage and thermal limits, whose multipliers have the sign
that adds positive curvature, are nearly inactive in these cases. Fixed loads
under reverse power flow are also where sufficient conditions for exact convex
relaxations of radial networks stop applying (see the exactness entries of
the [bounds references](bounds/references.md)); we have not solved a
relaxation on these feeders, so we report the pattern and do not claim the
link. By Proposition 1, where the Shor relaxation over the box is not exact,
no choice of multipliers or shift closes the remaining gaps.

An open gap does not mean a poor candidate. For the two smallest `der2`
cases with negative curvature, we handed the engine's own model to Gurobi's
spatial branch and bound, with the package's implied box as variable bounds
(`scripts/global_optimality/engine_model_bound.jl`, Gurobi 13.0.3,
`MIPGap = 1e-6`, `FeasibilityTol = 1e-9`):

| feeder (`der2`) | variables | Ipopt objective | basis elimination | penalty route | Gurobi best objective | Gurobi bound | Gurobi status |
|---|---|---|---|---|---|---|---|
| `network_5_Feeder_4` | 1,106 | −0.0302569 | −0.0368315 | −0.0309766 | −0.0302650 | −0.0302650 | optimal, 63 s |
| `network_13_Feeder_2` | 1,316 | −0.0459656 | −0.0465172 | −0.0459792 | −0.0459656 | −0.0462407 | time limit, 600 s |

On the first feeder Gurobi's optimum is 0.027 % below Ipopt's objective; we did
not check whether that difference is a better feasible point or an effect of
Gurobi's feasibility tolerance. The estimate leaves a gap of 22 % by the basis
elimination and 2.4 % by the penalty route. On the second, Gurobi found no
better point and its bound, not yet converged, places Ipopt's point within
0.6 % of the optimum. The penalty route places it within 0.03 %, in under a
second and as an estimate; the basis elimination within 1.2 %. So on both
feeders the local solver's point is within a fraction of a percent of the
global optimum, and the estimate shows that on one of them. The Gurobi model is
the engine's model, so this comparison checks the candidate and not the model.
Gurobi needed one minute on the first feeder and did not finish in ten on the
second, on models that Ipopt solves in a fraction of a second, and these are
the smallest affected feeders, so a global solver is not a routine fallback
there.

### Larger models

Beyond the ENWL feeders we measured larger models from the same draft
benchmark, solved at `tol = 1e-10`, with the default settings (2027-01-02; times
are under [Performance](@ref global-bounds-performance)):

| model | variables | step that gave the bound | gap |
|---|---|---|---|
| 3,410-bus MV/LV feeder, loads and generators | 57,254 | diagonal shift | 2.7·10⁻⁷ |
| LV network, loads only | 171,846 | diagonal shift | 1.7·10⁻⁵ |
| 3,410-bus feeder, 30 % PV | 58,030 | optimized shifts | 6.5·10⁻⁵ |
| 3,410-bus feeder, 60 % PV | 59,550 | optimized shifts | 2.8·10⁻² |
| 3,410-bus feeder, 100 % PV | 61,498 | optimized shifts | 6.0·10⁻³ |
| LV network, 60 % PV | 186,116 | optimized shifts | 4.2·10⁻² |
| 3,410-bus feeder, 60 % PV and free transformer taps | 59,616 | none; objective's box bound | 3.7 |
| 3,410-bus feeder, scenario `evening_stack_ev70` | 58,344 | none; objective's box bound | 114 |

The pattern of the ENWL feeders carries over to these sizes. Without negative
curvature the gap closes. With PV it stays open at a few percent or less, and
closes in one case. In the last two rows the optimized shifts gain nothing and
the basis elimination refuses, because the basic columns it selects are
numerically dependent, so these models have no useful bound.

For practice this gives a simple rule. Solve at a tight tolerance, and
without relaxed variable bounds, before calling the bound (the Ipopt options
are `BMOPFTools.GLOBAL_BOUND_IPOPT_OPTIONS`,
[Solver tolerances](@ref global-bounds-tolerances)). A small gap then
supports the candidate. When the finding `I.GLOBAL.NEGATIVE_CURVATURE` comes
with a large gap, ask for the penalty route (`full_space = :always`) if it has
not run. A gap that stays open says that these multipliers cannot certify the
point; it does not say that the point is poor.

## 11. Open problems

The method needs a QCQP, so the smooth droop encodings (softplus, quadratic
spline, cubic spline, swish) are refused as nonlinear rows. The convex-hull encoding is
linear in the droop and accepted, and since its rows contain the declared
curves exactly, its bound also bounds the exact piecewise-linear laws
([Droop curve encodings](relu_softplus_encoding.md)).

The first open step is to re-optimize the multipliers. The local solver's
multipliers need not maximize the bound: in Phan's experiments
([ref. 53](references.md#refs), Table 1) they were dual-optimal on the IEEE
14-, 30- and 57-bus cases and on NE39 but about 6 % short on the IEEE 118-bus
case, and projected subgradient ascent closed that gap. Both of our bounds are concave
in ``y``, because ``c``, ``g`` and ``M`` are affine in ``y``. For the
eigenvalue penalty, each term ``-\|g\|\, t + \tfrac12 \lambda_{\min}(M)\,
t^2`` with ``t \ge 0`` is concave in ``y``, since ``\lambda_{\min}`` is
concave and a norm is convex, and a pointwise minimum over ``t`` of concave
functions is concave; the interior value ``-\|g\|^2 / (2\lambda)`` is the
negative of a perspective of ``\|g\|^2``. For the shifted bound,
``g^\top (M+S)^{-1} g`` is the matrix-fractional function, which is jointly
convex in ``(g, M + S)``, so ``\beta(y, S)`` is jointly concave in
``(y, S)``. Supergradient or bundle ascent therefore applies. The bound is
not differentiable where the smallest eigenvalue is repeated, which Phan's
Remark 2 addresses, and Zhang, Kim and Zavala ([ref. 61](references.md#refs))
use a proximal bundle method for their dual. The division of labor stays as
in Section 6: floating point proposes ``y``, and the exact path proves the
bound at the final ``y``. Proposition 1 caps what this step can gain at the
Shor value for the current box. Barzegar et al. ([ref. 32](references.md#refs))
re-optimize only some multipliers of the SDP dual, which suggests a cheaper
partial version.

Smaller improvements are within reach:

- propagate bounds through quadratic rows, which would give ``I \ge 3/4``
  in the worked example, so a box bound of 3/4 (Section 4);
- shift only the boxed coordinates of a block that mixes boxed and unboxed
  ones, instead of relaxing their box (Section 5);
- optimize the diagonal shift of the verified path, which now proposes two
  fixed patterns; that would close gaps like −2.52 against −1 in Section 4.

On large models the optimized shifts of Section 6 leave three parts open. They
change the multipliers of the circuit laws only, so re-optimizing those of the
other constraints, above all the load power rows, is the natural extension.
On the 3,410-bus feeder with PV and free transformer taps they gain nothing
over the objective's box bound (Section 10), and we do not know whether the
relaxation or the iteration is the limit there. The estimated rounding term of
the kept block is the third: computing the residual of its solves in extended
precision would turn the estimate into a bound.

Three larger steps remain open. A verified feasible point near the candidate
would supply the upper bound (Section 7).

When the multipliers cannot certify, splitting the box makes the same bound a
node bound of a spatial branch and bound. Phan's ellipsoidal and rectangular
branch and bound ([ref. 53](references.md#refs)) is the template, including
its convergence theorems, which require node bounds whose gap vanishes as the
node's width tends to zero. Phan's method closed every reported case at the
root node, so subdivision was not exercised there. The bound of Section 4 does
not meet that requirement, because it symmetrizes each interval about the
anchor: a narrow child box far from the original candidate keeps a large
radius even as its width tends to zero. The shifts of Section 6 do: they use
the actual limits of each variable, and their cost of at most
``\tfrac18 \sum_j s_j (u_j - \ell_j)^2`` vanishes with the width. Proposition 1 then applies node by node, so
subdivision is what moves the Shor ceiling. Given verified node bounds and a
verified feasible incumbent, the pruning rule itself is standard.

Finally, a block small enough to minimize exactly need not be dualized at
all. Keeping its nonconvexity and minimizing it to global optimality, as
Zhang, Kim and Zavala do with their per-component subproblems
([ref. 61](references.md#refs)), gives a partial Lagrangian dual that can
exceed the Shor ceiling of Proposition 1.

## [Main sources](@id global-bound-references)

These are the sources of the attribution table, copied from the
[bibliography](@ref refs) and numbered as there. The bibliography is the
full list and also holds the other sources cited on this page.

- [30] D. K. Molzahn, B. C. Lesieutre, C. L. DeMarco, "A Sufficient Condition
  for Global Optimality of Solutions to the Optimal Power Flow Problem,"
  *IEEE Transactions on Power Systems* 29 (2) (2014) 978–979,
  doi:10.1109/TPWRS.2013.2288009.
- [38] A. Neumaier, O. Shcherbina, "Safe bounds in linear and mixed-integer
  linear programming," *Mathematical Programming* 99 (2) (2004) 283–296,
  doi:10.1007/s10107-003-0433-3.
- [39] C. Jansson, D. Chaykin, C. Keil, "Rigorous Error Bounds for the Optimal
  Value in Semidefinite Programming," *SIAM Journal on Numerical Analysis*
  46 (1) (2008) 180–200, doi:10.1137/050622870.
- [44] P. Belotti, S. Cafieri, J. Lee, L. Liberti, "Feasibility-Based Bounds
  Tightening via Fixed Points," in *Combinatorial Optimization and
  Applications (COCOA 2010)*, Lecture Notes in Computer Science, Springer,
  2010, 65–76, doi:10.1007/978-3-642-17458-2_7.
- [49] R. D. Zimmerman, C. E. Murillo-Sánchez, R. J. Thomas, "MATPOWER:
  Steady-State Operations, Planning, and Analysis Tools for Power Systems
  Research and Education," *IEEE Transactions on Power Systems* 26 (1) (2011)
  12–19, doi:10.1109/TPWRS.2010.2051168; `testGlobalOpt` is in the `sdp_pf`
  Extras package by D. K. Molzahn, <https://github.com/MATPOWER/mx-sdp_pf>.
- [53] D. T. Phan, "Lagrangian Duality and Branch-and-Bound Algorithms for
  Optimal Power Flow," *Operations Research* 60 (2) (2012) 275–285,
  doi:10.1287/opre.1110.1036.
- [56] J. J. Moré, "Generalizations of the trust region problem,"
  *Optimization Methods and Software* 2 (3–4) (1993) 189–209,
  doi:10.1080/10556789308805542.
- [57] V. Jeyakumar, A. M. Rubinov, Z. Y. Wu, "Non-convex quadratic
  minimization problems with quadratic constraints: global optimality
  conditions," *Mathematical Programming* 110 (3) (2007) 521–541,
  doi:10.1007/s10107-006-0012-5.
- [60] C. S. Adjiman, S. Dallwig, C. A. Floudas, A. Neumaier, "A global
  optimization method, αBB, for general twice-differentiable constrained
  NLPs — I. Theoretical advances," *Computers & Chemical Engineering*
  22 (9) (1998) 1137–1158.
- [61] W. Zhang, K. Kim, V. M. Zavala, "On the Tightness of the Lagrangian
  Dual Bound for Alternating Current Optimal Power Flow," *2022 IEEE Power &
  Energy Society General Meeting (PESGM)*, 2022, pp. 1–5,
  doi:10.1109/PESGM48719.2022.9917169.
- [102] S. J. Benson, Y. Ye, X. Zhang, "Solving Large-Scale Sparse Semidefinite
  Programs for Combinatorial Optimization," *SIAM Journal on Optimization*
  10 (2) (2000) 443–461, doi:10.1137/S1052623497328008.
- [104] A. M. Erisman, W. F. Tinney, "On computing certain elements of the
  inverse of a sparse matrix," *Communications of the ACM* 18 (3) (1975)
  177–179, doi:10.1145/360680.360704.

!!! note "Reading route and scope"
    For usage, the result fields and the Finding codes, see
    [Global lower bounds](global_bounds.md); for a worked session on a
    feeder, see the tutorial
    [Is the local optimum global?](tutorial_global_bounds.md). Numbered
    citations refer to the [bibliography](@ref refs). The method is an
    experimental diagnostic without a PSK identity, so this page asserts no
    claim tracked in the multi-graph book.
