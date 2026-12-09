# [Tech note: certifying global optimality from one local solve](@id global-bound-method)

!!! note "Technical explanation: reading route"
    This note derives the method behind
    [`bound_opf_global_optimum`](@ref BMOPFTools.bound_opf_global_optimum) from
    first principles, places it in the literature, and states exactly what each
    result proves. For usage, the result fields and the Finding codes, see
    [Global lower bounds](global_bounds.md). For a worked session on a feeder,
    see the tutorial [Is the local optimum global?](tutorial_global_bounds.md).
    Familiarity with Lagrange multipliers helps; everything else is built up
    here. Numbered citations refer to the [bibliography](@ref refs). The note
    documents the package's implementation; it asserts no claim tracked in
    the multi-graph book (the method is an experimental diagnostic without a
    PSK identity).

**Summary.** A local solver such as Ipopt returns a point and Lagrange
multipliers. The multipliers define a quadratic function ``L`` that lies below
the objective on the whole feasible set (weak duality). Suppose the point is
feasible and complementary, so that ``L`` equals the objective there, and
suppose ``L`` is convex on the directions the circuit laws allow, with the
point a stationary point of ``L``. Then the point minimizes ``L``, and since
``L`` lies below the objective everywhere feasible, no feasible operating
point is cheaper. This is a classical sufficient condition for global
optimality. In power systems it is known through the test of Molzahn,
Lesieutre and DeMarco ([ref. 30](references.md#refs)) and its open-source
implementation `testGlobalOpt` in MATPOWER ([ref. 49](references.md#refs)).
This note develops it for the explicit-neutral current-voltage OPF in three
directions:

1. **The circuit laws stay exact.** In the current-voltage formulation, Ohm's
   and Kirchhoff's laws are affine. The note restricts ``L`` to the subspace
   they define, which needs convexity only along feasible directions. This
   certifies points that a test of the full Hessian rejects (Section 3).
2. **Failure becomes a number.** When the condition fails, a box that
   contains every feasible point pays for the negative curvature and the
   residual gradient. The result is still a valid lower bound, often a useful
   one, instead of "indeterminate" (Section 4).
3. **The arithmetic is accounted for.** Every step is evaluated on the
   coefficients the solver actually received, either with a floating-point
   error allowance (`:estimate`) or in exact rational arithmetic (`:verified`)
   (Section 6).

A lower bound is half a certificate. The other half, a point proved feasible,
is not in the package yet; Section 8 says why a solver's point does not
qualify. Section 7 places the method in the literature, once its vocabulary
is defined.

## 1. The question

The multiconductor OPF is nonconvex. A nonconvex program can have several
local optima, and an AC OPF does: Bukhsh et al. document cases with two or
more ([ref. 36](references.md#refs)). A solver status `LOCALLY_SOLVED`
reports that approximate first-order conditions hold at a point. It says
nothing about points elsewhere.

What would settle the question is a **certificate**: two numbers that bracket
the global optimum ``\mathrm{OPT}``,

```math
\mathrm{LB} \;\le\; \mathrm{OPT} \;\le\; \mathrm{UB},
```

where ``\mathrm{UB}`` is the objective of a point proved feasible and
``\mathrm{LB}`` is a number that no feasible point beats. When
``\mathrm{UB} - \mathrm{LB}`` is small, that point is globally optimal to
within the gap. Global solvers compute such brackets by spatial branch and
bound: they split the domain and bound each piece with a convex relaxation.
That is reliable but expensive: nonconvex quadratic programs are NP-hard in
general, and even deciding AC feasibility is NP-hard on tree networks (see
the complexity section of the [bounds references](bounds/references.md)).

This note asks a narrower question: **what does one local solve already
prove?** The answer comes from information the solver returns anyway, its
multipliers. Computing it takes a sparse factorization of the circuit
equations and one small eigenvalue or factorization problem per decoupled
block; on ENWL feeders the cost is at most that of the NLP solve
([Global lower bounds](global_bounds.md), Performance).

## 2. Weak duality and the classical condition

Write the OPF as a quadratically constrained quadratic program (QCQP) over
``x \in \mathbb{R}^n``:

```math
\min_x \; f(x) \quad \text{subject to} \quad \ell_i \le g_i(x) \le u_i,
\quad i = 1, \dots, m,
```

with ``f`` and every ``g_i`` quadratic (an affine function is a quadratic with
zero Hessian; a variable bound is a row with ``g_i(x) = x_j``). Let ``y_i`` be
multipliers with the sign JuMP uses for a minimization: ``y_i \ge 0`` on a
lower side, ``y_i \le 0`` on an upper side, free on an equality. Let ``b_i``
be the side the sign selects: ``b_i = \ell_i`` when ``y_i > 0`` and
``b_i = u_i`` when ``y_i < 0``.

**Lemma 1 (weak duality).** Define the Lagrangian

```math
L(x) \;=\; f(x) \;-\; \sum_{i=1}^m y_i \bigl(g_i(x) - b_i\bigr).
```

Then ``f(x) \ge L(x)`` for every feasible ``x``.

*Proof.* Take a row with ``y_i > 0``. Feasibility gives
``g_i(x) \ge \ell_i = b_i``, so ``y_i (g_i(x) - b_i) \ge 0``. With
``y_i < 0``, ``g_i(x) \le u_i = b_i`` and the product is again nonnegative. An
equality row makes it zero. Subtracting nonnegative terms from ``f`` gives
something smaller. ∎

Three remarks carry the rest of the note.

- The lemma holds for **any** sign-valid ``y``, not only for good multipliers.
  A multiplier with the wrong sign for its side, or on a side that is
  infinite, is replaced by zero, which is sign-valid. The solver's multipliers
  only make the bound tight.
- ``L`` is a quadratic function. It is unconstrained: the rows have been
  absorbed into it.
- Therefore ``\mathrm{OPT} \ge \min_{x \in \mathcal{F}} L(x) \ge
  \min_{x \in \mathcal{S}} L(x)`` for any set ``\mathcal{S}`` that contains the
  feasible set ``\mathcal{F}``. The art is to pick ``\mathcal{S}`` large enough
  to be simple and small enough to keep the bound finite.

**Theorem 1 (the classical sufficient condition).** Let ``x^\star`` be
feasible, with sign-valid multipliers ``y`` such that

1. *stationarity:* ``\nabla L(x^\star) = 0``;
2. *complementarity:* ``y_i (g_i(x^\star) - b_i) = 0`` for every ``i``;
3. *curvature:* ``\nabla^2 L \succeq 0``.

Then ``x^\star`` is a global minimizer.

*Proof.* By 3, ``L`` is convex; by 1, ``x^\star`` minimizes it over
``\mathbb{R}^n``. By 2, ``L(x^\star) = f(x^\star)``. For any feasible ``x``,
Lemma 1 gives ``f(x) \ge L(x) \ge L(x^\star) = f(x^\star)``. ∎

Conditions 1 and 2 are the KKT conditions, which a converged local solver
satisfies approximately. Condition 3 is the global ingredient. It is a
condition on the **multipliers**: the curvature of ``L`` is
``\nabla^2 f - \sum_i y_i \nabla^2 g_i``, a combination of the constraint
curvatures weighted by their prices. Because ``L`` is quadratic, condition 3
is a statement about all of ``\mathbb{R}^n``, not about a neighborhood. It
should not be confused with the local second-order condition, which asks for
curvature only on the tangent space of the active constraints and proves only
local optimality.

**Relation to the SDP test.** In the formulation of
[ref. 30](references.md#refs), the variables are the rectangular voltages
``x``, and the power balance, flow and magnitude rows are quadratic forms
``x^\top \mathbf{Y} x``; the generator powers, which carry the cost, are
lifted as separate variables. The dual matrix ``\mathbf{A}`` collects the
quadratic forms weighted by their multipliers, so it plays the role of the
Hessian of that formulation's Lagrangian in the voltages. The test's
conditions are ``\operatorname{tr}(\mathbf{A}\mathbf{W}) = 0`` and
``\mathbf{A} \succeq 0`` with ``\mathbf{W} = x x^\top``. For
``\mathbf{A} \succeq 0``, ``x^\top \mathbf{A} x = 0`` holds exactly when
``\mathbf{A} x = 0``, the stationarity condition in the voltages. Read this
way, the test is an instance of Theorem 1, which is why a pass certifies
global optimality regardless of the relaxation's rank.

## 3. Keep the circuit laws exact

The explicit-neutral current-voltage OPF has a property the power-injection
form lacks: Kirchhoff's current law and Ohm's law are **affine** in the
rectangular voltages and currents. The nonconvexity sits in a few places:
device power definitions (``P = \mathrm{Re}(V \bar I)``, bilinear), voltage
magnitude floors (``|V|^2 \ge v_{\min}^2``), and the magnitude variables that
feed droop curves. Collect the affine equalities as ``A x = b``.

Affine rows contribute nothing to ``\nabla^2 L``: dualizing them cannot repair
negative curvature. But they need not be dualized at all. Every feasible point
lies in the affine set ``\mathcal{A} = \{x : A x = b\}``, so it suffices for
``L``, built from the other rows only, to be convex **along** ``\mathcal{A}``.

**Parametrization.** Choose a set ``J`` of basic variables such that the
square block ``B = A_{:,J}`` is invertible, and let ``K`` be the remaining,
nonbasic variables. Every point of ``\mathcal{A}`` is then determined by its
nonbasic part: with ``w = x_K - x_{0,K}`` for an anchor ``x_0 \in \mathcal{A}``,

```math
x = x_0 + Z w, \qquad Z_{K,:} = I, \qquad Z_{J,:} = -B^{-1} A_{:,K} .
```

The free coordinates ``w`` are thus displacements of original variables,
which is what lets a box on the variables bound them (Section 4). On
``\mathcal{A}``,

```math
L(x_0 + Z w) \;=\; c + g^\top w + \tfrac12\, w^\top M w,
\qquad
c = L(x_0),\quad g = Z^\top \nabla L(x_0),\quad M = Z^\top \nabla^2 L\, Z .
```

``M`` is the **reduced Hessian** and ``g`` the **reduced gradient**.

**Theorem 2 (reduced-space condition).** Let ``L`` be built from the rows
other than ``A x = b``, so that every feasible point lies in ``\mathcal{A}``.
Let ``x^\star`` be feasible, with sign-valid multipliers on those rows such
that ``Z^\top \nabla L(x^\star) = 0``, complementarity holds, and
``M \succeq 0``. Then ``x^\star`` is a global minimizer.

*Proof.* As for Theorem 1, with ``L`` restricted to ``\mathcal{A}``: it is
convex there with a stationary point at ``x^\star``, so
``f(x) \ge L(x) \ge L(x^\star) = f(x^\star)`` for every feasible ``x``, all of
which lie in ``\mathcal{A}``. ∎

Two remarks place the theorem.

- ``M \succeq 0`` is weaker than ``\nabla^2 L \succeq 0``: it asks for
  convexity on a subspace only, and the multipliers of the affine rows drop
  out. This matters on real feeders, because the bilinear power rows have
  indefinite Hessians in the full space, but the network ties voltages and
  currents together, and along those ties the curvature can be positive.
- The gain is relative to the plain full-space test. The redundant row
  ``\|Ax - b\|^2 = 0`` is valid on the feasible set, and adding it with a
  large multiplier adds a large multiple of ``A^\top A`` to the Hessian. By
  Finsler's lemma, when ``M \succ 0`` a large enough multiple makes the full
  Hessian positive definite, so Theorem 1 then applies to the augmented
  model. Eliminating the affine rows exactly reaches the same conclusion
  without choosing that multiple, and also covers ``M \succeq 0``.

### A worked example: one line, one load

A source at 1 pu feeds a constant-power load ``p`` through a line of
resistance ``r``. With the receiving voltage ``V`` and the current ``I`` as
variables (one phase, real quantities, to keep it on paper):

```math
\min_{V, I} \; I \quad\text{s.t.}\quad
V + r I = 1 \;\;\text{(Ohm's law)}, \qquad
V I = p \;\;\text{(load)}, \qquad
0 \le V \le 1.1,\;\; 0 \le I \le 10 .
```

The objective is the power drawn from the source. Substituting ``V = 1 - rI``
gives ``r I^2 - I + p = 0``. With ``r = 0.1`` and ``p = 0.9``, the two
roots are the familiar high- and low-voltage solutions,
``(I, V) = (1, 0.9)`` and ``(9, 0.1)``. The global optimum is ``I = 1``.
Both points are local minima: the feasible set consists of the two points.

Stationarity with JuMP's sign convention reads
``\nabla f = \nu \nabla(V + rI) + y \nabla(VI)``, that is
``(0, 1) = \nu (1, r) + y (I, V)``, so ``\nu = -yI`` and

```math
y \;=\; \frac{1}{V - rI} \;=\; \frac{1}{1 - 2rI}.
```

The full Hessian of ``L`` is ``-y\begin{pmatrix} 0 & 1 \\ 1 & 0
\end{pmatrix}``, with eigenvalues ``\pm y``: **indefinite** at both points.
These are the only multipliers that make either point stationary (``\nu``
does not enter the Hessian), so Theorem 1 certifies neither. Take ``V`` as
basic and ``I`` as nonbasic: ``Z = (-r, 1)^\top`` and

```math
M \;=\; Z^\top \nabla^2 L\, Z \;=\; 2 y r .
```

- At ``I = 1``: ``y = 1.25`` and ``M = 0.25 > 0``. Theorem 2 certifies the
  high-voltage solution as the global optimum. Restricted to the line, the
  Lagrangian is ``L = \tfrac18 (I - 1)^2 + 1``, whose minimum 1 equals the
  objective.
- At ``I = 9``: ``y = -1.25`` and ``M = -0.25 < 0``. The low-voltage solution
  is not certified, rightly: it is not globally optimal.

![The objective (a straight line) and the two feasible points at I = 1 and I = 9, with the Lagrangian of each local solution restricted to Ohm's law: a convex parabola touching at I = 1 with minimum 1, and a concave parabola touching at I = 9 that falls to −1.125 at the edge of the box.](assets/global_bounds/two_solutions.svg)

The computation is short enough to repeat with any QCQP solver. Here it is
with JuMP and Ipopt, from two starting points:

```@example gbnote
using JuMP, Ipopt

r, p = 0.1, 0.9
function local_solution(I0)
    m = Model(Ipopt.Optimizer)
    set_silent(m)
    set_attribute(m, "tol", 1e-12)
    @variable(m, 0 <= V <= 1.1, start = 1 - r * I0)
    @variable(m, 0 <= I <= 10, start = I0)
    @constraint(m, V + r * I == 1)
    load = @constraint(m, V * I == p)
    @objective(m, Min, I)
    optimize!(m)
    y = dual(load)
    return (I = value(I), V = value(V), y = y, reduced_curvature = 2 * y * r)
end
[local_solution(2.0), local_solution(8.0)]
```

The package's QCQP routine, applied to these two JuMP models, returns lower
bounds within ``10^{-11}`` below 1 and −1.125, by both the estimate and the
verified path. The test set "Global bound: one line, one load, two solutions
(tech note)" pins both against the closed forms derived here and in
Section 4.

## 4. When the condition fails: from a test to a bound

Theorem 2 is a yes-or-no test. On a real model it rarely passes exactly: the
solver stops with a small reduced gradient ``g \ne 0``, complementarity holds
only to a tolerance, and some directions may have ``M`` slightly or genuinely
indefinite. We would still like a number.

Lemma 1 already gives one: ``\mathrm{OPT} \ge \min_{x \in \mathcal{S}} L(x)``.
On ``\mathcal{S} = \mathcal{A}`` alone, the minimum is ``-\infty`` as soon as
``M`` has a negative eigenvalue, or ``g`` has a component outside the range of
``M``. A bounded set fixes that. Let a box ``[\underline{x}, \overline{x}]``
contain every feasible point (Section 5 says where it comes from). Because
the free coordinates are displacements of the nonbasic variables, the box
bounds them directly:

```math
|w_k| \;\le\; \rho_k \;=\; \max\bigl(x_{0,k} - \underline{x}_k,\;
\overline{x}_k - x_{0,k}\bigr), \qquad k \in K,
```

a box symmetrized about the anchor, with ``R = \|\rho\|_2``. Only the
nonbasic variables' bounds are used here; the basic variables' bounds are not
lost, since they are rows and are dualized like any other. Then

```math
\mathrm{OPT} \;\ge\; \min_{|w_k| \le \rho_k}\; c + g^\top w + \tfrac12 w^\top M w .
```

This is a box-constrained nonconvex quadratic program, NP-hard in general, so
the method bounds it from below in closed form. The estimate uses the first
of the following two treatments, the verified path the second.

**Eigenvalue penalty** (`:estimate`). With ``\lambda = \lambda_{\min}(M)`` and
``t = \|w\| \le R``, the inequalities ``g^\top w \ge -\|g\|\,t`` and
``w^\top M w \ge \lambda t^2`` give

```math
c + g^\top w + \tfrac12 w^\top M w \;\ge\; c + \min_{0 \le t \le R}
\Bigl(-\|g\|\, t + \tfrac12 \lambda\, t^2\Bigr).
```

The minimum on the right is elementary: ``-\|g\|^2 / (2\lambda)`` at
``t = \|g\|/\lambda`` when ``\lambda > 0`` and that point is inside the ball,
otherwise the value at ``t = R``. This is the mechanism of Jansson et al.
([ref. 39](references.md#refs)): a negative eigenvalue is paid for with the
squared size of the region.

**Shifted bound** (`:verified`). For any diagonal ``S \succeq 0`` with
``M + S \succ 0``, add to ``L`` the quadratic
``\tfrac12 \sum_k S_k (w_k^2 - \rho_k^2)``. It is nonpositive on the box and
vanishes at its corners, so the result lies below ``L`` on the box, and it is
convex. Its unconstrained minimum is a lower bound:

```math
c + g^\top w + \tfrac12 w^\top M w \;\ge\;
c - \tfrac12\, g^\top (M + S)^{-1} g \;-\; \tfrac12 \sum_k S_k \rho_k^2
\qquad \text{for all } |w_k| \le \rho_k .
```

*Proof.* On the box ``\tfrac12 \sum_k S_k (\rho_k^2 - w_k^2) \ge 0``, hence

```math
c + g^\top w + \tfrac12 w^\top M w \;\ge\;
c + g^\top w + \tfrac12 w^\top (M+S)\, w - \tfrac12 \sum_k S_k \rho_k^2 .
```

The convex quadratic on the right has its unconstrained minimum
``c - \tfrac12 g^\top (M+S)^{-1} g`` at ``w = -(M+S)^{-1} g``. ∎

The added quadratic is exactly the αBB underestimator of Adjiman et al.
([ref. 60](references.md#refs)) on a box centered at the anchor, with
``\alpha_k = S_k / 2``. With ``S = \sigma I`` the bound is the Lagrangian
dual function of the trust-region subproblem over the ball
``\|w\|^2 \le R^2``, with ``\sigma/2`` the multiplier of the ball constraint.
That dual has no gap ([refs. 40, 41](references.md#refs)): its supremum over
``\sigma`` equals the minimum over the ball, which the eigenvalue penalty
bounds from below. The shifted bound at its best ``\sigma`` is therefore
never weaker than the eigenvalue penalty on the same radius. (In the
so-called hard case the supremum is approached only as ``M + \sigma I``
becomes singular, so a strictly positive definite shift reaches it to within
any margin, not exactly.)

**A one-dimensional check.** Take ``\varphi(w) = \tfrac12 w - \tfrac12 w^2``
on ``|w| \le 1``, so ``c = 0``, ``g = 0.5``, ``M = -1`` and ``\rho = 1``.
The true minimum is ``\varphi(-1) = -1``. The eigenvalue penalty gives
``-0.5 - 0.5 = -1``. For the shift, maximize
``-g^2 / (2(M + S)) - \tfrac12 S \rho^2`` over ``S > -M``: the derivative
vanishes at ``M + S = |g| / \rho``, so ``S = 1.5``, and the bound is
``-\tfrac{0.25}{2 \cdot 0.5} - \tfrac12 \cdot 1.5 = -1``, also exact. A larger
shift ``S = 3`` gives ``-1.5625``, valid but looser. In one dimension both
treatments are exact at their best; in several, the eigenvalue penalty
charges the worst direction to the whole radius, and per-coordinate shifts
can do better.

![A concave function on the interval from −1 to 1 and two convex underestimators obtained by adding a multiple of w² − 1: with the optimal multiple, the free minimum is −1, the true minimum; with a larger multiple, it is −1.5625.](assets/global_bounds/curvature_payment.svg)

**The worked example, again.** At the low-voltage point, ``c = 9`` (the
objective, since the load row is exactly satisfied), ``g = 0`` and
``M = -0.25``. The box ``0 \le I \le 10`` (Ohm's law with ``V \ge 0``
implies the same upper limit) gives ``\rho = \max(9 - 0, 10 - 9) = 9``, so
the bound is ``9 - \tfrac12 \cdot 0.25 \cdot 81 = -1.125``. It is valid
(below the optimum 1) and far from a certificate. A voltage floor
``V \ge 0.85`` would shrink the box to ``I \le 1.5`` and exclude the
low-voltage point altogether: real limits both tighten the bound and remove
spurious solutions.

**Blocks.** When ``M`` splits into decoupled blocks (its coupling graph has
several connected components), both treatments are applied per block, each
with its own radius, so a negatively curved block does not charge its
curvature to the radius of the others. Whether ``M`` splits depends on the
sparsity of ``\nabla^2 L`` and of ``B^{-1} A_{:,K}``; the elimination tends
to couple coordinates, and the tutorial's feeder has a single block.

**The basis matters.** The choice of ``J`` changes which variables are free,
and so the radius. The estimate takes the basis a sparse QR proposes, with
unboxed variables ordered first so that they become basic where the rows
allow; the verified path reduces all affine rows to exact row echelon form.
On the negatively curved example of the tutorial the resulting radii differ,
2.19 against 1.71, which is part of why the two bounds differ there
(Section 6).

**The bound in full.** In outline, for either path:

1. read the stored rows (Section 6) and build the box (Section 5);
2. choose the basis and eliminate the affine equalities;
3. project the multipliers to their sign and assemble ``L`` from the other
   rows;
4. compute ``c``, ``g`` and ``M`` at the anchor and split ``M`` into blocks
   ``b``;
5. bound each block.

The estimate returns
``c + \sum_b \min_{0 \le t \le R_b} \bigl(-\|g_b\| t + \tfrac12 \lambda_b t^2\bigr)``
minus its elimination and rounding margins; the verified path returns
``c - \sum_b \bigl(\tfrac12 g_b^\top (M_b + S_b)^{-1} g_b + \tfrac12 \sum_{k \in b} S_k \rho_k^2\bigr)``,
rounded down once.

**What the gap is made of.** Write the candidate's objective as
``f(x^\star)`` and the bound as ``\mathrm{LB}``. Then

```math
f(x^\star) - \mathrm{LB} \;=\;
\underbrace{f(x^\star) - L(x^\star)}_{\text{complementarity}}
\;+\; \underbrace{L(x^\star) - c}_{\text{anchor correction}}
\;+\; \underbrace{c - \mathrm{LB}}_{\text{curvature, gradient, radius, margins}} .
```

The terms are reported under `terms` in the result: `lagrangian_at_anchor`
(``c``), `complementarity`, `anchor_projection` and
`reduced_gradient_and_curvature`, and for the estimate also the margins
`affine_elimination` and `anchor_rounding`. Each has its own cure:

- **complementarity**: multipliers left on limits that are not quite active,
  or residuals of the dualized rows. It vanishes as the solver tolerance is
  tightened.
- **anchor correction** (`anchor_projection`): the candidate violates the
  affine rows slightly. The anchor keeps the candidate's nonbasic part and
  re-solves the basic variables so that the affine rows hold.
- **curvature, gradient and radius**: when ``M`` is positive definite, a
  small reduced gradient costs ``\tfrac12 g^\top M^{-1} g``; otherwise it
  costs up to ``\|g\| R``, and genuine negative curvature costs
  ``\tfrac12 |\lambda| R^2``. The gradient is again a tolerance effect.
  Negative curvature means that these multipliers do not certify the point,
  and a relaxation or a global solver is the right next tool.

## 5. Where the box comes from

The radius is the price of nonconvexity, so the box must be both valid and
tight, and it may be derived only from rows the model actually contains. Each
rule below is an implication that holds for **every** feasible point.

1. **Variable bounds and fixings**, as stored.
2. **Quadratic caps.** A row ``x^\top Q x \le u`` with ``Q \succeq 0`` bounds
   every linear form in its factorization: if ``Q = \sum_k d_k (l_k^\top x)^2``
   with ``d_k > 0``, then ``|l_k^\top x| \le \sqrt{u / d_k}``. A voltage cap
   ``|V_a - V_n|^2 \le v_{\max}^2`` bounds the real and imaginary parts of the
   phase-to-neutral voltage. The factorization is an exact rational
   ``LDL^\top`` of the stored form; a form that is only nearly semidefinite
   is refused, because rounding can make an intended ``|x + a y| \le 1``
   indefinite. The rule applies to rows without a linear part and with few
   variables (at most 12), which covers the voltage and current caps.
3. **Device coil currents.** For a coil with current ``c = c_1 + j c_2`` and
   voltage forms ``f = f_1 + j f_2``, the stored power rows are
   ``P = f_1 c_1 + f_2 c_2`` and ``Q = \pm(f_2 c_1 - f_1 c_2)``. Then
   ``P^2 + Q^2 = (f_1^2 + f_2^2)(c_1^2 + c_2^2)``: Lagrange's identity, the
   rectangular form of ``|S| = |V|\,|I|``. Bounded ``P`` and ``Q`` and a
   voltage floor (a matching ``\ge`` row, or fixed source voltages) give
   ``|c| \le S_{\max} / |V|_{\min}``. The identity is checked on the stored
   coefficients, never assumed from device metadata.
4. **Magnitude definitions.** A droop input ``u`` defined by
   ``u^2 = (V_a - V_b)^2`` (real and imaginary parts) is bounded by the
   matching voltage cap, compared coefficient for coefficient.
5. **Interval propagation** through the affine rows, iterated to a fixed
   point: feasibility-based bounds tightening ([ref. 44](references.md#refs)).
   The estimate widens each propagated side by a rounding allowance; the
   verified path propagates in rational arithmetic and rounds each side
   outward.

A variable that appears in a single affine row and nowhere else (no bound,
no other row, not in the objective), such as an earth current, is eliminated
with that row. The row can always be satisfied by that variable, so dropping
both is an exact projection of the feasible set.

When a free coordinate still has no finite bound, the method returns
`:indeterminate` and names the coordinate rather than guess. That is usually
a property of the data, not of the method. Two generators on one bus without
reactive limits can exchange unlimited reactive current at no cost, so the
feasible set is genuinely unbounded in that direction, and no finite
quadratic bound exists. Adding the limits the equipment really has restores
the bound (tutorial, Section 4).

## 6. From mathematics to the stored model

Everything above is exact real arithmetic. A bound that is meant to be
trusted must also survive the computer.

**The stored model.** The bound is computed on the coefficients the solver
received: the finalized JuMP model's rows, read from the backend as raw
MathOptInterface functions. Nothing is rescaled, merged or substituted on the
way. Repeated terms are combined in exact rational arithmetic, and a row
whose combined coefficient is not a Float64 is refused, not rounded. The
bound is a statement about the model as solved, in the scaling it was solved
in.

**Rows are read strictly.** Only −Inf as a lower side and +Inf as an upper
side mean "absent". A row with a lower side of +Inf, an upper side of −Inf,
or a lower side above its upper side admits no point; it proves the model
infeasible (`E.GLOBAL.PROVEN_INFEASIBLE`) instead of being dropped.

**Two rigor levels.**

- `:estimate` (default) evaluates every step in Float64 and subtracts
  allowances: for rounding (``\gamma_n``-style bounds plus an underflow term
  per product ([ref. 43](references.md#refs))), for the box propagation, and
  for the elimination, whose solution error with the QR-proposed basis is
  bounded componentwise. The eigenvalue comes from an eigensolver whose own
  error is covered by a heuristic allowance. This is the scalable path:
  113,000 variables in 7.4 s on an ENWL feeder.
- `:verified` evaluates every step in exact rational arithmetic on the stored
  Float64 data. The affine rows are reduced to exact row echelon form, so
  ``x = x_0 + Z w`` holds exactly and inconsistent rows prove infeasibility,
  with a replayable certificate. The shift ``S`` is **proposed** in floating
  point and **proved** by an exact ``LDL^\top`` of ``M + S`` with positive
  pivots (a Gershgorin shift is the fallback). Two proposals are tried, a
  uniform shift and one scaled by each coordinate's radius, and the larger
  proved bound is kept. The final rational number is rounded down once.
  Floating point proposes but never enters the bound. The cost grows quickly,
  so the path is for small models.

**Why the two numbers differ.** They need not agree, and the difference can
go either way.

- The proof needs ``M + S`` strictly positive definite, so the proposal adds
  a small offset (``10^{-12}`` relative) to the shift that makes it singular.
  On ``\min -x^2`` over ``[-1, 1]`` anchored at 0, this makes the verified
  bound −1.000000000001 against the estimate's −1.0000000000000082.
- The two paths use different bases (Section 4), hence different free
  coordinates and radii, and different curvature treatments. On the
  negatively curved example of the tutorial, the verified bound is −61.7
  against −80.5 \$/h for the estimate. Both effects contribute: the verified
  path's free coordinates have radius 1.71 against 2.19; with radius 1.71,
  the eigenvalue penalty alone would give about −66.9; the shift gains the
  rest.

The estimate is checked against the verified path on the engine test cases,
where the reduced Hessian is positive semidefinite and the two agree within
the gap tolerance. Reviews of the estimate found two underflow
counterexamples, both fixed and kept as regressions; allowances are not a
proof that no such case remains, which is why the estimate keeps its name.

**A limit of the verified proof: singular curvature.** Mathematically, a
positive semidefinite ``M`` with ``g`` in its range needs no shift. The
verified path proves curvature by a factorization with strictly positive
pivots, so it adds a shift even then and pays for it on the squared radius.
For ``\min (x - y)^2`` over ``[-10^8, 10^8]^2``, anchored at the optimum with
zero multipliers, the optimum is 0 and the verified bound is about −40,000:
valid, not tight. Tight limits keep this margin small.

## 7. Related work

**Relaxations and global solvers.** Convex relaxations bound the OPF from
below: the semidefinite (SDP) relaxation of Lavaei and Low
([ref. 35](references.md#refs)), its moment hierarchy
([ref. 51](references.md#refs)), the second-order cone and quadratic convex
(QC) relaxations ([ref. 52](references.md#refs)), and the survey of Molzahn
and Hiskens ([ref. 50](references.md#refs)). A relaxation's bound is valid
whatever the local solution; its cost is a conic solve, and its tightness
varies by case. Spatial branch and bound closes the remaining gap: Phan's
Lagrangian branch and bound for OPF ([ref. 53](references.md#refs)),
Alpine's adaptive partitioning ([ref. 54](references.md#refs)), Gurobi's
nonconvex quadratic solver, and SDP-based bound tightening that proves global
optimality on PGLib cases ([ref. 55](references.md#refs)). The package uses
Gurobi only as an independent reference (Section 9).

**Certificates from a local solution.** Molzahn, Lesieutre and DeMarco
([ref. 30](references.md#refs)) observed that the multipliers of a local
solution can be substituted into the dual of the SDP relaxation. If the
resulting dual matrix ``\mathbf{A}`` is positive semidefinite and
complementary to the solution, the local solution is globally optimal,
whether or not the relaxation is exact (Section 2). The condition is
sufficient, not necessary: when it fails, global optimality is indeterminate.
On the IEEE test systems it verified the 14-, 30- and 57-bus cases, and the
118-bus case after a minimum branch resistance was imposed; the 300-bus case
was not verified ([ref. 30](references.md#refs)). The test is implemented in
`testGlobalOpt` of MATPOWER's `sdp_pf` package
([ref. 49](references.md#refs)), which builds ``\mathbf{A}`` from MATPOWER's
bus, voltage and branch-flow multipliers (converting magnitude multipliers to
squared magnitudes and apparent-power flow multipliers to active and reactive
parts), tests semidefiniteness by a Cholesky factorization of ``\mathbf{A}``
plus a small multiple of the identity, and returns a pass or fail flag with
the complementarity value.

Two lines of work extend the idea. Barzegar, Molzahn and Su
([ref. 32](references.md#refs)) keep the local multipliers where the dual
matrix is already semidefinite and re-optimize the others in a reduced SDP.
That always yields a valid bound, weaker than the full SDP relaxation and
faster to compute. Xu et al. ([ref. 33](references.md#refs)) extend the
condition to higher orders of the moment hierarchy, replacing the
semidefinite constraints by determinant-based necessary conditions, so that
certification becomes the feasibility of a linear program. Learned dual
proxies ([ref. 34](references.md#refs)) produce dual-feasible points of the
SDP relaxation directly.

**Global optimality conditions for quadratic programs.** For a QCQP, a KKT
point whose multipliers make the Hessian of the Lagrangian positive
semidefinite is a global minimizer (Theorem 1), and the condition is the
starting point of the global optimality theory for QCQPs
([refs. 56, 57](references.md#refs)). For problems with a single quadratic
constraint, such as the trust-region subproblem, the condition is also
necessary ([refs. 40, 41](references.md#refs)): the global minimizer of a
quadratic over a ball is characterized by a shift ``\sigma \ge 0`` with
``H + \sigma I \succeq 0``.

**Safe bounds from approximate duals.** A multiplier from a floating-point
solver is never exactly dual feasible. Neumaier and Shcherbina
([ref. 38](references.md#refs)) showed how to turn an approximate LP dual
into a rigorous bound by bounding the residual reduced cost over a box on the
primal variables. Jansson, Chaykin and Keil ([ref. 39](references.md#refs))
did the same for semidefinite programs: the negative eigenvalues of the dual
slack, weighted by upper bounds on the primal variable's eigenvalues, are
subtracted. The VSDP toolbox implements it ([ref. 58](references.md#refs)),
and exact rational MIP solvers use the LP version as a fast safe bounding
step ([ref. 59](references.md#refs)). Section 4 applies the same mechanism to
the reduced Lagrangian; its shifted form is the αBB convex underestimator of
Adjiman et al. ([ref. 60](references.md#refs)), minimized without
constraints. The box itself comes from feasibility-based bounds tightening
([ref. 44](references.md#refs)).

**The closest methods and their implementations.**

| Implementation | What it certifies | Multipliers | When the test fails | Arithmetic |
|---|---|---|---|---|
| `testGlobalOpt`, MATPOWER `sdp_pf` ([ref. 49](references.md#refs)) (MATLAB, BSD-3) | global optimality of a MATPOWER OPF solution via the SDP dual ([ref. 30](references.md#refs)) | from the local solution, mapped to squared magnitudes and P/Q flows | indeterminate (flag 0) | floating point; shifted Cholesky test |
| Barzegar et al. ([ref. 32](references.md#refs)) | an SDP-based lower bound | fixed where the dual is PSD, re-optimized elsewhere | still a bound (reduced SDP solve) | conic solver |
| VSDP ([ref. 58](references.md#refs)) (MATLAB/Octave with INTLAB) | rigorous bounds on an SDP's optimal value | an approximate SDP dual | bound with an eigenvalue correction | verified (interval) |
| this package, `bound_opf_global_optimum` | a lower bound on the stored current-voltage OPF | from the local solution, sign-projected | still a bound (box payment) | `:estimate` (Float64 with allowances) or `:verified` (exact rationals) |

`testGlobalOpt`, VSDP and this package are open source. Barzegar et al.
describe a method; this note does not rely on a code release for it.

The differences from `testGlobalOpt` follow from the formulation and from the
goal. In the power-injection form, the network equations are quadratic in the
voltages and enter ``\mathbf{A}``. In the current-voltage form, they are
affine and can be eliminated exactly, which weakens the curvature requirement
(Section 3). And where `testGlobalOpt` answers yes or no, this method returns
a bound in both cases (Section 4). Whether the method is new beyond this
combination, and how it ranks against relaxations, are scientific claims that
belong to the multi-graph book, not to this package's documentation.

## 8. What a lower bound proves, and what it does not

A lower bound says how much better than the candidate any feasible point
**could** be. When the gap is small, nothing feasible is much cheaper. It does
**not** say that the candidate is feasible. A certificate needs an upper
bound from a point that satisfies every row, and a solver's point satisfies
equalities only to a residual.

Small residuals are not feasibility, because rows can conflict jointly. With
``-1 \le x \le 0``, ``0 \le y \le 1`` and ``x + 2^{-60} y \ge 2^{-60}``, the
point ``(0, 0)`` violates the last row by a normalized ``10^{-18}``. Yet the
only feasible point is ``(0, 1)``, and ``\min y^2`` has optimum 1, not 0. An
upper bound therefore needs a point that satisfies every row exactly, or a
proof that a feasible point exists near the candidate, for example an
interval Newton or Krawczyk test on the equality system
([ref. 45](references.md#refs)). That is planned work.

One direction is already conclusive: the candidate's objective is evaluated
exactly and rounded up, so a **negative** gap against a verified bound proves
the candidate infeasible (tutorial, Section 7).

## 9. Evidence

The claims of Sections 2 to 6 are checked against values independent of the
code under test:

- **closed forms**: tiny QCQPs whose optimum and bound are derived by hand,
  including the worked example of Section 3, the wrong local optimum of
  ``\min x`` subject to ``x^2 = 1``, adverse multipliers, dependent equalities
  and decoupled blocks;
- **random models**: the bound is never above the exact objective of points
  feasible by construction;
- **Gurobi**: independent nonconvex branch-and-bound bounds on the engine test
  cases.

These are the records `global-bound-closed-form`, `global-bound-gurobi` and
`global-bound-verified` in [Verification methods & evidence](validation.md).

## 10. Limits and open problems

- **Domain.** The method needs a QCQP: smooth droop encodings (softplus,
  quadratic spline, swish) are nonlinear rows and are refused. The convex-hull
  encoding is linear in the droop and accepted; its rows contain the declared
  curves exactly, so its bound also bounds the exact piecewise-linear laws
  ([Droop curve encodings](relu_softplus_encoding.md)).
- **Upper bound.** A verified feasible point near the candidate (Section 8).
- **Singular curvature in the verified path.** A proof that accepts zero
  pivots when ``g`` lies in the range of ``M`` would remove the shift and its
  radius cost (Section 6).
- **Certification beyond one solve.** When the multipliers cannot certify, the
  next step is to split the box: the same bound on each piece is a node bound
  of a spatial branch and bound. Pruning the pieces that cannot contain the
  optimum, without visiting all of them, is open.
- **Tighter multipliers.** The bound uses the solver's multipliers as they
  are. Re-optimizing a few of them, as Barzegar et al. do for the SDP dual
  ([ref. 32](references.md#refs)), would trade a small solve for a tighter
  bound.
