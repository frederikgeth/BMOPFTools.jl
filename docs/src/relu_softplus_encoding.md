# Tech note: droop curve encodings

!!! note "Technical explanation: reading route"
    This note explains the numerical encoding and its derivatives. For practical
    use, start with the [PV volt-var / volt-watt study](tutorial_vvwo.md) or
    [Power-flow inverter controls](opf.md#Power-flow-inverter-controls). The
    tutorial [One curve, six encodings](tutorial_droop_encodings.md) compares
    the encodings on one curve and one feeder, with live code.
    Familiarity with piecewise-linear curves and nonlinear optimization helps;
    running the external-data study is not a prerequisite for reading this note.


The Volt-var (VVC) and Volt-watt (VWC) characteristics of AS/NZS 4777.2 / IEEE
1547 are piecewise-linear (PWL) functions of voltage magnitude. PWL functions
are not differentiable at their breakpoints, and primal–dual interior-point
solvers such as Ipopt inherit Newton's requirement that the constraint functions
be twice continuously differentiable: a kink makes the Jacobian jump and the
Hessian a Dirac spike, which degrades the line search near a breakpoint. This
note shows how BMOPFTools smooths each kink, and which encodings keep the
constraints twice continuously differentiable: softplus and the cubic spline
do, the quadratic spline is once continuously differentiable. Every smooth
encoding is calibrated so that a hinge differs from its kink by at most
``\varepsilon \log 2``, where ``\varepsilon`` is the smoothing parameter
(§2). The note also writes out the derivatives and the stable evaluation that
the source only summarizes.

The approach follows Mhanna, Geth, Quiertant & Mancarella [1], §II-C.1. The
default smoothing is the softplus of Chen & Mangasarian [9], with the error
bound of Chen & Harker [2]. Two splines with the same peak error are the
alternatives: a quadratic and a cubic, each exact outside a band around the
breakpoint (§2.2–2.4). Numbered citations
refer to the [references](@ref relu-refs) below. The implementation lives in
[`control_curves.jl`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/ext/BMOPFOpfExt/control_curves.jl).

## 1. The ReLU-sum encoding

Any continuous PWL function ``f`` defined by strictly increasing breakpoints
``(\bar x_1,\bar y_1),\dots,(\bar x_n,\bar y_n)`` and clamped flat outside
``[\bar x_1,\bar x_n]`` can be written as a single baseline plus a sum of
shifted/scaled **rectified linear units** ``\operatorname{ReLU}(z)=\max(0,z)``:

```math
f(U) \;=\; \bar y_1 \;+\; \sum_{i} a_i \,\operatorname{ReLU}(U-\bar x_i).
```

Each interior segment ``i`` (between ``\bar x_i`` and ``\bar x_{i+1}``) with slope
``s_i`` contributes **two** terms — ``(+s_i,\bar x_i)`` turns the slope on at the
segment start and ``(-s_i,\bar x_{i+1})`` turns it off at the end — so the slopes
*telescope*: the running slope below ``\bar x_1`` is ``0``, equals ``s_i`` on segment
``i``, and returns to ``0`` above ``\bar x_n``. Where two sloped segments meet at
``\bar x_{i+1}``, their terms ``(-s_i,\bar x_{i+1})`` and ``(+s_{i+1},\bar x_{i+1})``
share a knot, and `breakpoints_to_triples` merges them into the single triple
``(s_{i+1}-s_i,\bar x_{i+1})``, dropping it when the slopes are equal. Each knot
then carries one triple. The merge does not change the curve or its smooth
surrogate, since ``a\,h(z)+b\,h(z)=(a+b)\,h(z)`` for any surrogate ``h``, and it
saves one surrogate term per interior knot.

For the canonical Volt-watt curve (100 % below 253 V dropping to 20 % at 260 V)
the encoding is the two triples ``(-\tfrac{0.8}{7},253)`` and ``(+\tfrac{0.8}{7},260)``
on a baseline of ``1.0``. Zero-slope (deadband) segments contribute no triples.

The encoding is exact for the kinked curve and is used as the reference
(`curve_value_exact`) against which the smooth surrogate is tested.

## 2. The softplus surrogate

The non-smoothness is confined to the ReLU kink at ``z=0``. Replace each ReLU by
its **softplus** surrogate with smoothing parameter ``\varepsilon>0``,

```math
\operatorname{ReLU}^{\varepsilon}(z) \;=\; \varepsilon\,\log\!\bigl(1+e^{z/\varepsilon}\bigr),
```

giving the smooth droop

```math
f^{\varepsilon}(U) \;=\; \bar y_1 \;+\; \sum_i a_i\,\varepsilon\,\log\!\bigl(1+e^{(U-\bar x_i)/\varepsilon}\bigr).
```

This function ``f^{\varepsilon}`` is infinitely differentiable, ``C^\infty``, and its slopes match the original droop exactly
in the limit. Two properties make it a principled choice:

- **Monotone, bounded error.** The softplus brackets the ReLU from above with a
  uniform bound [1, 2]:
  ```math
  0 \;\le\; \operatorname{ReLU}^{\varepsilon}(z) - \operatorname{ReLU}(z) \;\le\; \varepsilon\log 2 .
  ```
  The worst-case error is ``\varepsilon\log 2``, attained at the kink, and it
  shrinks **linearly** in ``\varepsilon``. Summing over triples, the curve error is
  bounded by ``\bigl(\sum_i |a_i|\bigr)\varepsilon\log 2``.
- **Exact limit.** ``\operatorname{ReLU}^{\varepsilon}(z)\to\operatorname{ReLU}(z)``
  pointwise as ``\varepsilon\to 0^+``, so the smoothing is a controllable
  approximation.

## 2.1. The native logistic / Swish alternative

For solver backends that expose `logistic` as a native nonlinear primitive,
BMOPFTools also supports `droop_encoding=:swish` (`softplus=:swish` is accepted
as the legacy spelling). It replaces each hinge with

```math
\operatorname{ReLU}^{\varepsilon}_{\mathrm{swish}}(z)
  = z\,\sigma\!\left(\frac{z}{\varepsilon}\right).
```

This is the same expression obtained by blending the two adjacent affine
pieces with a logistic partition of unity. The breakpoint-to-triple encoding,
relative ε scaling, and per-context operator cache are unchanged; only the
smooth hinge operator changes. `piecewise_linear_value` selects the matching
numeric oracle with `encoding=:swish`.

Swish is not a conservative replacement for softplus, and the two err in
opposite directions. Softplus **over**estimates the hinge everywhere, with a
one-sided error peaking at ``\varepsilon\log 2 \approx 0.6931\varepsilon`` at
``z = 0``. Swish **under**estimates it everywhere — ``z\,\sigma(z/\varepsilon)
\le \max(z, 0)`` for every ``z`` — with a signed error that reaches
``-0.2785\varepsilon`` on *both* sides of the hinge, at
``z \approx \pm 1.2785\varepsilon``:

| Encoding | Error sign | Extremum | Attained at |
|:--|:--|:--|:--|
| Softplus | ``\ge 0`` everywhere | ``+0.6931\varepsilon`` | ``z = 0`` |
| Swish | ``\le 0`` everywhere | ``-0.2785\varepsilon`` | ``z \approx \pm 1.2785\varepsilon`` |

So Swish is the *tighter* pointwise approximation of the two; what it gives up
is structure, not accuracy. Its derivative dips below zero and its second
derivative changes sign, so it is neither monotone nor convex near a hinge.

A uniform underestimate of each hinge does not make the assembled curve a
uniform underestimate: where a hinge slope ``a_i`` is negative, the term
``a_i \cdot (\text{negative error})`` is positive. A signed hinge sum can
therefore **overshoot** a nominal clamp just below a breakpoint, or leak a
small nonzero value into a deadband. The standard softplus remains the default.

!!! note "Overshoot interacts with the apparent-power circle"
    Under a `volt_var` profile the engine pins reactive power with the droop
    equality ``Q_k = q_{\text{base}} \cdot f^{VV}(|U_k|)``. The apparent-power
    constraint ``\lVert (P_k, Q_k) \rVert \le s_{\max}`` and any declared
    ``q_{\min}/q_{\max}`` bounds still apply. A curve overshoot large enough to
    push the pinned ``Q_k`` past the circle or a bound renders the case
    infeasible where the softplus encoding solved. The overshoot scales with
    ``\varepsilon``, so if a Swish solve reports infeasibility on a case that
    solves under softplus, reduce `volt_var_watt_eps` before looking elsewhere.

The native mode emits a JuMP nonlinear expression whose operator head is
`:logistic`. That is not one of MathOptInterface's default univariate
operators, so the mode is strictly backend-specific: selecting
`droop_encoding=:swish` does not imply compatibility with Ipopt, DiffOpt, or any
solver that does not advertise the logistic primitive — those reject the model
with `MOI.UnsupportedNonlinearOperator` at `optimize!` rather than solving
something else. Gurobi (12.0 or newer) is the motivating backend, where
`:logistic` maps to `GRB_OPCODE_LOGISTIC`. Of the smooth encodings, Swish is
the only one Gurobi accepts; the convex-hull relaxation of §2.5 also runs
there because its rows are linear. See
[the solver guide](@ref solvers-gurobi)
before running a control-curve case there.

## 2.2. Smoothing as averaging

Softplus and the two splines below share one construction. Each replaces the
hinge by its average over a small neighborhood of the breakpoint, weighted by
a symmetric probability density ``p``:

```math
\operatorname{ReLU}_p(z) = \int \max(0, z - t)\, p(t)\, \mathrm{d}t .
```

This is the class of smoothing functions of Chen & Mangasarian [9]. Three
properties hold for every such ``p``, and they are why the encodings behave
alike:

- **Convex and above the hinge.** An average of convex functions is convex, and
  by Jensen's inequality it lies above ``\max(0, z)``.
- **Largest error at the knot.** The error peaks at ``z = 0``, where it equals
  ``\mathbb E[\max(0, -T)] = \tfrac12\mathbb E|T|`` for ``T \sim p``.
- **The curvature is the kernel.** Since ``\max(0, \cdot)'' = \delta``, the second
  derivative of ``\operatorname{ReLU}_p`` is ``p`` itself. The encoding is two
  derivatives smoother than its kernel, and a kernel of bounded support gives an
  encoding that is exactly the hinge outside that support.

| Kernel ``p`` | Encoding | Kernel smoothness | Encoding smoothness | Exact outside |
|:--|:--|:--|:--|:--|
| logistic density, scale ``\varepsilon`` | softplus | ``C^\infty`` | ``C^\infty`` | nowhere |
| box on ``[-\Delta, \Delta]`` | quadratic spline (§2.3) | discontinuous | ``C^1`` | ``\lvert z\rvert \ge \Delta`` |
| triangle on ``[-\Delta, \Delta]`` | cubic spline (§2.4) | continuous | ``C^2`` | ``\lvert z\rvert \ge \Delta`` |

**One ``\varepsilon`` for all three.** BMOPFTools sizes each kernel so that the
peak error ``\tfrac12\mathbb E|T|`` equals softplus' ``\varepsilon\ln 2``. The
logistic density of scale ``\varepsilon`` has ``\mathbb E|T| = 2\varepsilon\ln 2``.
The box on ``[-\Delta, \Delta]`` has ``\mathbb E|T| = \Delta/2``, so
``\Delta = 4\varepsilon\ln 2``. The triangle has ``\mathbb E|T| = \Delta/3``, so
``\Delta = 6\varepsilon\ln 2``. The same `volt_var_watt_eps` therefore gives the
same worst-case accuracy, at the same point and on the same side, whichever of
the three is selected.

The triangle on ``[-\Delta, \Delta]`` is the box on ``[-\Delta/2, \Delta/2]``
convolved with itself. Each further convolution with a box adds one derivative:
the kernels are the cardinal B-splines, and the encodings are their integrals,
written in the truncated-power basis of spline theory [13]. Swish (§2.1) is not
of this form. Its second derivative changes sign, so no density produces it,
which is why it is neither convex nor one-sided.

## 2.3. The quadratic spline

`droop_encoding=:quadratic_spline` replaces each hinge by a quadratic
transition of half-width ``\Delta`` and leaves it exact outside:

```math
\operatorname{ReLU}^{\Delta}_{\mathrm{spline}}(z) =
\begin{cases}
0 & z \le -\Delta,\\
\dfrac{(z+\Delta)^2}{4\Delta} & |z| < \Delta,\\
z & z \ge \Delta.
\end{cases}
```

This is the quadratic Bézier corner of Mhanna et al. [1, §II-C.2], with control
points at ``\bar x \pm \Delta``, and the box-kernel member of §2.2. It is also
the Moreau envelope of the shifted hinge ``\max(0, z+\Delta)``,
``\min_s \bigl(\max(0,s) + (z+\Delta-s)^2/(4\Delta)\bigr)``. It is convex, lies
below that shifted hinge, and lies above the hinge itself (§2.2). Its derivatives are
``\operatorname{clamp}\bigl((z+\Delta)/(2\Delta), 0, 1\bigr)`` and
``1/(2\Delta)`` inside the band, zero outside: the curve is ``C^1``, and its
second derivative is a step of height ``1/(2\Delta)`` instead of a smooth bump.

**The same ``\varepsilon`` as softplus.** BMOPFTools sets
``\Delta = 4\varepsilon\ln 2 \approx 2.77\,\varepsilon``, so the spline's peak
error ``\Delta/4`` equals softplus' ``\varepsilon\ln 2`` (§2.2). Switching
encodings at the same `volt_var_watt_eps` keeps the worst-case accuracy. The
table at the end of §2.4 compares all the smooth encodings.

What the spline buys:

- **Flats are flat.** A deadband, a saturation limit and the region past the
  last breakpoint follow the kinked curve exactly; softplus leaks an
  exponentially small tail into them, swish a signed one.
- **Gentler curvature** at the same accuracy: ``1/(8\varepsilon\ln 2)``, about
  72 % of softplus' peak ``1/(4\varepsilon)``.
- **Exactness in a voltage window.** In a region of monitored voltages that
  stays clear of every band, the spline *is* the piecewise-linear curve. A
  model restricted to such a window (for instance a node of a branch and bound
  on voltages) has exactly affine droop.

What it costs: the second derivative jumps at ``\pm\Delta``, so Newton steps
that cross a band edge see a discontinuous Hessian. In practice Ipopt handles
this well [1]. The bands of neighboring breakpoints must not overlap,
``2\Delta`` at most the closest spacing; the build refuses a smoothing that
violates this. With the default `volt_var_watt_eps = 2e-3` the AS/NZS curves
have ``\Delta \approx 1.3``–``1.4`` V against knot spacings of 7–20 V.

`softplus=:user_defined` registers the spline as an operator with the
derivatives above; `softplus=:builtin` writes it with native `ifelse`
expressions for DiffOpt workflows. [`piecewise_linear_value`](@ref) evaluates
it with `encoding=:quadratic_spline`. Like the other smooth encodings, it is
a nonlinear row, which the [global lower bound](global_bounds.md) does not
accept.

## 2.4. The cubic spline

`droop_encoding=:cubic_spline` keeps what the quadratic spline offers, exact
flats and an exact curve away from each breakpoint, and restores the
continuous second derivative that Ipopt's Newton steps assume. It is the
triangle-kernel member of §2.2:

```math
\operatorname{ReLU}^{\Delta}_{\mathrm{cubic}}(z) =
\begin{cases}
0 & z \le -\Delta,\\
\dfrac{(z+\Delta)^3}{6\Delta^2} & -\Delta < z \le 0,\\
z + \dfrac{(\Delta-z)^3}{6\Delta^2} & 0 < z < \Delta,\\
z & z \ge \Delta,
\end{cases}
\qquad
\Delta = 6\varepsilon\ln 2 \approx 4.16\,\varepsilon .
```

In the truncated-power basis it is one line, the cubic B-spline combination
``\bigl[(z+\Delta)^3_+ - 2z^3_+ + (z-\Delta)^3_+\bigr]/(6\Delta^2)``. Its
derivatives are

```math
\frac{\mathrm d}{\mathrm dz}\operatorname{ReLU}^{\Delta}_{\mathrm{cubic}} =
\begin{cases}
0 & z \le -\Delta,\\
\dfrac{(z+\Delta)^2}{2\Delta^2} & -\Delta < z \le 0,\\
1 - \dfrac{(\Delta-z)^2}{2\Delta^2} & 0 < z < \Delta,\\
1 & z \ge \Delta,
\end{cases}
\qquad
\frac{\mathrm d^2}{\mathrm dz^2}\operatorname{ReLU}^{\Delta}_{\mathrm{cubic}} =
\frac{\max(0, \Delta - \lvert z\rvert)}{\Delta^2}.
```

The second derivative is the triangle itself: zero at the band edges, rising
linearly to ``1/\Delta`` at the breakpoint. It is continuous, so the hinge is
``C^2``. Only the third derivative jumps, at ``-\Delta``, ``0`` and ``\Delta``,
which makes the Hessian Lipschitz continuous. The peak error is
``\Delta/6 = \varepsilon\ln 2`` at the knot, the same as softplus and the
quadratic spline at the same ``\varepsilon``.

What the cubic spline buys:

- **``C^2`` and exact flats together.** Softplus is ``C^2`` but never exact;
  the quadratic spline is exact outside its band but only ``C^1``. The cubic
  spline is both. A Newton step that crosses a band edge sees a continuous
  Hessian.
- **Exactness in a voltage window**, as for the quadratic spline, outside
  ``\pm 6\varepsilon\ln 2`` of every breakpoint.
- **Cheap evaluation.** The operator is a branch and a few multiplications, with
  no exponential or logarithm.

What it costs:

- **A wider band.** At the same ``\varepsilon`` the band is 1.5 times the quadratic
  spline's, so a unit must sit farther from a breakpoint to see the exact
  curve, and the bands of neighboring breakpoints need
  ``2\Delta = 12\varepsilon\ln 2`` at most the closest spacing. With the
  default `volt_var_watt_eps = 2e-3` the AS/NZS curves have
  ``\Delta \approx 1.9``–``2.1`` V against knot spacings of 7–20 V. The build
  refuses a smoothing that violates the spacing.
- **Curvature close to softplus.** The peak ``1/(6\varepsilon\ln 2) \approx
  0.24/\varepsilon`` is 96 % of softplus' ``0.25/\varepsilon``, against 72 %
  for the quadratic spline. Smoothness of the second derivative is bought with
  the quadratic spline's gentler curvature.

`softplus=:user_defined` registers the cubic spline as an operator with the
derivatives above; `softplus=:builtin` writes it with native `ifelse`
expressions for DiffOpt workflows. [`piecewise_linear_value`](@ref) evaluates
it with `encoding=:cubic_spline`. It is a nonlinear row, so the
[global lower bound](global_bounds.md) does not accept it.

All smooth encodings at one ``\varepsilon``:

| Encoding | Peak error | Error elsewhere | Peak curvature | Smoothness |
|:--|:--|:--|:--|:--|
| softplus | ``+\varepsilon\ln 2`` at the knot | ``\approx \varepsilon e^{-\lvert z\rvert/\varepsilon}``, never zero | ``1/(4\varepsilon)`` | ``C^\infty`` |
| quadratic spline | ``+\varepsilon\ln 2`` at the knot | **zero** for ``\lvert z\rvert \ge 4\varepsilon\ln 2`` | ``1/(8\varepsilon\ln 2) \approx 1/(5.5\varepsilon)`` | ``C^1`` |
| cubic spline | ``+\varepsilon\ln 2`` at the knot | **zero** for ``\lvert z\rvert \ge 6\varepsilon\ln 2`` | ``1/(6\varepsilon\ln 2) \approx 1/(4.2\varepsilon)`` | ``C^2`` |
| swish | ``-0.2785\varepsilon`` at ``z \approx \pm 1.28\varepsilon`` | ``\approx -\lvert z\rvert e^{-\lvert z\rvert/\varepsilon}`` | sign-changing | ``C^\infty`` |

## 2.5. Relaxing instead of smoothing: the convex hull

The four encodings above *approximate* the curve: every solution follows the
law to a known error. `droop_encoding=:convex_hull` instead *relaxes* it. Over
a voltage window ``[U_\ell, U_h]`` the graph of a piecewise-linear ``f`` is
replaced by its convex hull,

```math
\operatorname{conv}\{(U, f(U)) : U \in [U_\ell, U_h]\}
  = \{(U, y) : \check f(U) \le y \le \hat f(U)\},
```

with ``\hat f`` the concave and ``\check f`` the convex envelope of ``f`` on the
window. Both envelopes are piecewise linear, so the relaxed law is a handful of
**linear** rows in ``(U, y)``:

- **Volt-var**, an equality ``Q = q_{\text{base}}\,f(U)``, keeps both envelopes:
  ``Q \le q_{\text{base}}(a_k U + b_k)`` for each concave piece and
  ``Q \ge q_{\text{base}}(a_k U + b_k)`` for each convex piece.
- **Volt-watt**, a cap ``P \le p_{\text{base}}\,f(U)``, needs only the concave
  envelope. It is **exact** whenever ``f`` is concave on the window. With the
  AS/NZS curve and a 258 V limit that is the case, because the 260 V corner
  lies outside.

For the AS/NZS 4777.2 volt-var curve over ``[207, 258]`` V the upper envelope
runs ``(207, .44)``–``(240, 0)``–``(258, -.6)`` and the lower one
``(207, .44)``–``(220, 0)``–``(258, -.6)``. At 230 V the law says ``Q = 0``, while the
hull allows anything from ``-0.158`` to ``+0.133`` of rating.

**The window is the whole story.** The hull of a wide window is a loose
polygon; shrink the window and it collapses onto the curve, and inside one
linear segment it *is* the segment. The window must hold at every feasible
point, so BMOPFTools reads it only from limit rows the OPF itself stamps on the
monitored quantity: `vpn_min`/`vpn_max` for a phase-to-neutral input,
`v_min`/`v_max` for a phase-to-ground input, and `vpp_min`/`vpp_max` for a
phase-to-phase input, read at the monitored pair's index in the bus's
``i < j`` pair order (an averaged input uses the mean window). A source-fixed
or grounded terminal carries no limit row. Without a row the hull
falls back to the curve's range (a warning says so), which is valid but weak.
[`piecewise_linear_hull`](@ref) computes the envelopes, exactly and rounded
outward.

**Containment is exact.** The relaxation is only useful for bounds if the
stored rows contain the declared law, not an approximation of it. The rows are
therefore built in exact rational arithmetic from the declared data: the SI
breakpoints divided by the voltage base, and the ordinates as written in the
profile (never the floating-point hinge sum, which turns a deadband zero into
``5.6\times 10^{-17}``). The rating base is covered by a two-ulp interval, the
window is widened by one ulp (the stored limit row is ``U^2 \le
\mathrm{fl}(U_h^2)``), and each row is written as ``y - \alpha U \le \beta`` with
``\alpha`` and ``\beta`` rounded outward against every vertex. A test reads the
stored rows back and checks every declared vertex in exact rationals, in SI and
per unit.

**What a relaxation is for.**

- Every exactly compliant point is in the relaxed set, so the **global**
  optimum of the hull model, and any valid lower bound on it, bounds the
  optimum with the exact laws from below (for minimization). A *local* solve
  of the hull model gives neither.
- The result reports, under `droop_relaxation`, how far each unit's operating
  point is from its law: the reactive deviation for volt-var and the excess
  over the cap for volt-watt. Where every deviation is zero, the point
  satisfies the exact laws, so (with the rest of the model satisfied) its
  objective is attained under them. It is optimal for them only if it is a
  global optimum of the hull model, for instance when a valid lower bound
  matches its objective. The solution check reports off-curve volt-watt
  output as `E.SOL.IBR_VIOLATION`.
- The relaxed model is a QCQP, so the
  [global lower bound](global_bounds.md) accepts it. Its bound is then also a
  lower bound for the exact piecewise-linear laws, which no smooth encoding
  offers. Whether it is tight is a separate question: the voltage magnitudes
  that feed the laws keep the AC model nonconvex.

**DC converter droop.** A converter with `dc_control = "droop"` follows the
saturated V–P law ``P_{ac} = f(\tilde U)`` on its oriented DC port voltage
``\tilde U``. Under the hull encoding it becomes the same two families of rows,
``P_{ac} - \alpha \tilde U \le \beta`` and ``\ge \beta``. The breakpoints are
computed in exact arithmetic from the converter's data as declared, in SI (set
point, droop gain, deadband, power limits), and mapped into the working
coordinates by the exact quotients by the voltage and power bases, so the law
is the same in every scaling. Only exactly coincident breakpoints merge: a
saturation knot a fraction of a millivolt from the set point is still a knot.
The window comes from the DC terminal voltages' bounds (`v_dc_min`/`v_dc_max`,
or fixings) by exact interval arithmetic. When the window lies inside one
segment of the law and the two stored lines coincide, the encoding stamps one
equality instead of two inequalities whose gradients would be dependent.
`droop_relaxation[id]["dc"]` reports the port voltage, the law's power there
and the deviation; after a solver exit without a candidate these are `NaN` and
the solver status is kept.

`solve_pf` refuses the hull, since a set does not determine a power flow.
Custom [`opf_piecewise_linear_expression`](@ref) curves have no hull encoding
and are refused under it rather than silently smoothed.

## [2.6. The exact law: complementarity pairs](@id droop-complementarity)

`droop_encoding = :complementarity` keeps every kink. Each distinct knot
``\bar x`` of a curve becomes a hinge variable ``t \ge 0`` tied to its scaled
argument ``z = (U - \bar x)/s`` by a complementarity pair,

```math
t - z \;\ge\; 0, \qquad t \;\ge\; 0, \qquad t\,(t - z) \;=\; 0,
```

which holds exactly when ``t = \max(0, z)``. The hinge term is ``s\,t``. The scale
``s = \max(1, |\bar x|)``, fixed when the model is built, makes the pair
dimensionless, so a solver's absolute complementarity tolerance means the same
in SI and per-unit models. Hinges that share a knot are merged first (§1), so a
curve with ``k`` knots needs at most ``k`` pairs.

A Volt-watt law is a cap, ``P \le f(U)``, and needs fewer pairs. A knot where the
slope falls (a concave kink, negative coefficient) is exact without a pair:
``t \ge z``, ``t \ge 0``. The cap only loosens as ``t`` shrinks, so the projection of
the feasible set onto ``(P, U)`` is exactly ``\{P \le f(U)\}``. Only knots where
the slope rises (convex kinks) are paired. The AS/NZS Volt-watt curve, which
falls at 253 V and flattens at 260 V, needs one pair and one epigraph row. A
Volt-var law is an equality and pairs every knot.

The pairs are written as `MOI.Complements` constraints, so the solver must
accept them natively. POUNCE does: it picks the formulation itself (a Scholtes
continuation, the exact product, or an ℓ₁ penalty) and certifies the answer as
strongly or weakly stationary. CCOpt accepts a pair only as two nonnegative
variables. With MathOptComplements loaded, the engine adds the exact bridges
that rewrite each hinge into that form, and CCOpt solves it by a Scholtes
relaxation driven to its tolerance (see
[CCOpt: the exact droop law on MadNLP](@ref)). Ipopt and MadNLP do not accept
pairs. The engine never bridges a pair to a smoothed form for them, so it
refuses the encoding with an `ArgumentError` rather than smoothing silently. The smoothing width
`volt_var_watt_eps` is ignored.

The point a solver returns satisfies each law to the solver's complementarity
tolerance, not to a smoothing error. Near a knot that is looser than it sounds:
a solver that accepts a pair when ``t\,(t - z) \le`` `tol` leaves each side
of the pair accurate to about ``\sqrt{\texttt{tol}}`` (see
[POUNCE: an Ipopt-compatible interior-point solver](@ref) for the measured effect and cost). `result["droop_law_residual"]` recomputes
each law at the returned point, from the curve as declared, whatever status
the solver reported: rows have the same fields as `droop_relaxation`
(`deviation_var` for Volt-var, `excess_W` for a Volt-watt cap, `deviation_W`
for DC droop). `result["complementarity"]` gives the number of pairs, the
pairs that are biactive at the returned point, and the solver's certificate
when it reports one (POUNCE: strongly or weakly stationary, which formulation
answered, how many lowered solves). [`profile_solution`](@ref) reports a weak
certificate as `W.SOL.COMPLEMENTARITY_WEAK` and a missing or undecided one as
`W.SOL.COMPLEMENTARITY_UNCERTIFIED`. Where a monitored voltage sits exactly on
a knot (both sides of the pair within 1e-6 of the knot scale), the pair is
biactive and its multipliers are not unique: [`opf_physical_duals`](@ref) and
[`opf_marginal_prices`](@ref) are then `inapplicable`, and
[`opf_physical_dual`](@ref) throws, rather than report one arbitrary choice.

Each hinge is registered under a model key, indexed by unit, coil and its
position `k` in ascending knot order: the variable under
`:ibr_volt_var_hinge` / `:ibr_volt_watt_hinge` and its pair under
`:ibr_q_volt_var_hinge` / `:ibr_p_volt_watt_hinge` (a Volt-watt epigraph row
under `:ibr_p_volt_watt_hinge_epigraph`); DC droop hinges under
`:dc_converter_droop_hinge`, indexed by converter and `k`. Curves with live
(parameterized) knots keep working, since each knot stays inside its pair's
function, where a parameter is allowed.

## 3. Closed-form first and second derivatives

Because the operator is a single-argument function, BMOPFTools registers it with
JuMP's `add_nonlinear_operator` together with **explicit** first and second
derivatives, avoiding automatic-differentiation overhead and giving the NLP
solver an exact Hessian. With ``z=U-\bar x`` and the logistic (sigmoid)
``\sigma(t)=\tfrac{1}{1+e^{-t}}``,

```math
\frac{d}{dU}\operatorname{ReLU}^{\varepsilon}(z) = \sigma\!\Bigl(\tfrac{z}{\varepsilon}\Bigr),
\qquad
\frac{d^2}{dU^2}\operatorname{ReLU}^{\varepsilon}(z) = \frac{1}{\varepsilon}\,\sigma\!\Bigl(\tfrac{z}{\varepsilon}\Bigr)\Bigl(1-\sigma\!\Bigl(\tfrac{z}{\varepsilon}\Bigr)\Bigr).
```

The first derivative is a smooth switch rising from ``0`` to ``1`` across a band of
width ``\mathcal O(\varepsilon)`` around the breakpoint; the second derivative is a
bump of height ``\mathcal O(1/\varepsilon)`` and width ``\mathcal O(\varepsilon)`` —
a smooth, integrable stand-in for the Dirac curvature of the exact kink. For the
full curve the derivatives are the corresponding ``a_i``-weighted sums:

```math
f^{\varepsilon\prime}(U) = \sum_i a_i\,\sigma\!\Bigl(\tfrac{U-\bar x_i}{\varepsilon}\Bigr),
\qquad
f^{\varepsilon\prime\prime}(U) = \frac{1}{\varepsilon}\sum_i a_i\,\sigma_i(1-\sigma_i),\quad \sigma_i=\sigma\!\Bigl(\tfrac{U-\bar x_i}{\varepsilon}\Bigr).
```

These are exactly the `f`, `df`, `d2f` closures passed to the operator in
`relu_operator`.

## 4. Numerically stable evaluation (StatsFuns)

A literal evaluation of ``\log(1+e^{t})`` and ``\tfrac{1}{1+e^{-t}}`` with ``t=z/\varepsilon``
overflows or underflows well inside the operating range — and the problem gets
*worse* as ``\varepsilon\to 0``, because ``t=z/\varepsilon`` grows like ``1/\varepsilon``:

- for large positive ``t``, ``e^{t}`` overflows to `Inf`, so ``\log(1+e^t)`` returns
  `Inf` instead of ``\approx t``;
- for large negative ``t``, ``e^{-t}`` overflows in the logistic denominator, and
  ``1+e^{t}\to 1`` loses all the information in ``e^t``.

BMOPFTools therefore evaluates the surrogate through
[StatsFuns.jl](https://github.com/JuliaStats/StatsFuns.jl)'s `log1pexp` and
`logistic` (implemented in LogExpFunctions.jl). `log1pexp` uses the regime-split
identities of Mächler [3]:

```math
\log(1+e^{t}) =
\begin{cases}
e^{t} & t \lesssim -37 \quad(1+e^t\approx 1)\\
\operatorname{log1p}\!\bigl(e^{t}\bigr) & -37 \lesssim t \lesssim 18\\
t + e^{-t} & 18 \lesssim t \lesssim 33.3\\
t & t \gtrsim 33.3,
\end{cases}
```

so the result is accurate to full Float64 precision and never overflows: the
large-``t`` branch returns ``t`` (the ReLU asymptote) directly, and the middle
branch uses `log1p` to retain precision. `logistic` evaluates
``\tfrac{e^{t}}{1+e^{t}}`` and returns exactly 0 or 1 outside the range where that
quotient is representable, so it never produces `NaN`. The second derivative reuses ``\sigma``, so it inherits the same
stability. This is what lets the encoding use aggressively small ``\varepsilon``
without the floating-point failures the naive formulas would suffer [1, §III-C].

## 5. Public API for custom control laws

The same encoding is available to staged-OPF extensions, so a downstream
package can implement local control laws without copying BMOPFTools' nonlinear
operator machinery. The numeric oracle evaluates either the exact controller or
the same smooth approximation used in the optimization model:

```julia
xs = [0.90, 0.98, 1.02, 1.10]
ys = [0.44, 0.0, 0.0, -0.60]

q_exact  = piecewise_linear_value(1.05, xs, ys)
q_smooth = piecewise_linear_value(1.05, xs, ys; epsilon=2e-3)
q_swish  = piecewise_linear_value(1.05, xs, ys;
                                  epsilon=2e-3, encoding=:swish)
```

Inside a `model_hook!`, pass a JuMP scalar expression and an **absolute**
smoothing width in the model's working input units:

```julia
model_hook! = ctx -> begin
    model = opf_model(ctx)
    # `u` is a caller-constructed local voltage-magnitude expression in p.u.
    q_fraction = opf_piecewise_linear_expression(
        ctx, u, xs, ys; epsilon=2e-3)
    JuMP.@constraint(model, q == q_rating_pu * q_fraction)
end
```

All arguments to one curve are interpreted in working coordinates:
`input`, `breakpoints`, and `epsilon` share input units, while `values` set the
output units. Convert SI quantities with [`opf_bases`](@ref) when the staged
model uses per-unit coordinates. Curve data are fixed finite numbers with
strictly increasing breakpoints; changing their length or order requires
rebuilding the JuMP graph.

Calls on the same context and `epsilon` share one cached smooth-ReLU operator. This
keeps large populations of independently controlled devices compact and avoids
re-registering identical nonlinear functions. The context's encoding is
honored automatically, including `droop_encoding=:quadratic_spline` and `:cubic_spline`,
`softplus=:builtin` for DiffOpt workflows and `droop_encoding=:swish` for
native-logistic backends.
The function only returns an expression: callers retain control over equality,
inequality, current-limit, and topology-realizability constraints.

```@raw html
<a id="6.-Choosing-the-smoothing-\\varepsilon"></a>
```

## 6. Choosing the smoothing width

The smoothing is **relative to the voltage scale**. `breakpoints_to_triples`
works in model units (per-unit when the OPF is solved per-unit), and the operator
uses

```math
\varepsilon = \texttt{volt\_var\_watt\_eps}\times\overline{x},\qquad \overline{x}=\tfrac1n\sum_i \bar x_i,
```

i.e. the `volt_var_watt_eps` keyword of [`solve_opf`](@ref) (default `2e-3`) times
the mean breakpoint. Scaling ``\varepsilon`` with the
breakpoints makes it transform like a voltage, so the droop is identical in SI
and per-unit solves.

Note what this scale is and is not. The default ``\varepsilon`` is a fixed fraction of the
breakpoints' **mean voltage**, not of the **span** between them. For a curve
with closely spaced breakpoints the two differ widely: on the AS/NZS 4777.2
Volt-watt ramp from 253 V to 260 V, the default gives
``\varepsilon \approx 2\times10^{-3} \times 256.5 \approx 0.51`` V, about 7 % of
the 7 V ramp. Reduce `volt_var_watt_eps` when a narrow ramp must be followed
closely. (The DC voltage droop of a converter station uses a span-scaled
``\varepsilon`` instead; the two are deliberately not the same rule.)

### Effect on a Volt-watt cap

The smoothing tightens a Volt-watt cap at the start of the ramp and loosens it at
the end. The falling ramp from ``(U_5, 1)`` to ``(U_6, p_{\text{low}})`` is the
hinge sum of §1 with slope ``s = (1-p_{\text{low}})/(U_6-U_5)``, so with softplus
its error is

```math
f^{\varepsilon}(U) - f(U) = s\,\bigl[\,e(U-U_6) - e(U-U_5)\,\bigr],
\qquad e(z) = \varepsilon\,\log\!\bigl(1+e^{-\lvert z\rvert/\varepsilon}\bigr) .
```

Here ``e`` is the error of one hinge, at most ``\varepsilon\log 2`` and reached at its
own breakpoint. The error of the cap is therefore negative below the middle of the
ramp, zero at the middle, and positive above it, with extremes close to
``\mp s\,\varepsilon\log 2`` at the two breakpoints.

For the AS/NZS 4777.2 ramp (``U_5 = 253`` V, ``U_6 = 260`` V, ``p_{\text{low}} =
0.2``) at the default smoothing, ``\varepsilon = 0.513`` V, ``\varepsilon\log 2 =
0.356`` V and ``s = 0.114`` per volt:

| Voltage | Curve | Default softplus cap | Difference |
|:--|:--|:--|:--|
| 253 V | 1.000 | 0.959 | −0.041 |
| 256.5 V | 0.600 | 0.600 | 0 |
| 260 V | 0.200 | 0.241 | +0.041 |
| 261 V | 0.200 | 0.208 | +0.008 |
| 262 V | 0.200 | 0.201 | +0.001 |

At 260 V the OPF thus allows 24.1 % of the base instead of 20 %, a fifth more
power than the curve. Do not read a Volt-watt result at the high-voltage end of
the ramp as compliance with the curve to better than this. While
``\varepsilon`` is small against the 7 V ramp the difference is proportional to it:
`volt_var_watt_eps = 2e-4` reduces it to 0.004. This holds up to about `5e-3`;
beyond that the errors of the two hinges overlap and the difference grows more
slowly (0.273 at `2e-2`, where proportionality would give 0.406).
The quadratic and cubic splines have the same error at the breakpoints and none
beyond their bands (§2.3–2.4). `droop_encoding = :complementarity` applies the
curve itself (§2.6).

The tradeoff is the usual one:

- **smaller ``\varepsilon``** ⇒ tighter match to the standard's curve (error
  ``\propto\varepsilon``), but a sharper second-derivative bump
  (``\propto 1/\varepsilon``) that can slow or trip the line search if a solution
  sits exactly on a breakpoint;
- **larger ``\varepsilon``** ⇒ rounder corners and easier conditioning, at the cost
  of a visibly smoothed deadband.

Mhanna et al. [1, §IV-C] benchmark this sweep and recommend a softplus smoothing
small enough to stay well inside the ``\pm 7.5\,\%`` voltage-accuracy band of real
IBRs while preserving reliability; in their normalization ``\varepsilon\le
10^{-5}`` was the sweet spot. The default here is deliberately conservative and can
be tightened per study. The same paper presents a **quadratic Bézier spline** as
an alternative smoothing with an equivalent ``\Delta U`` tolerance. BMOPFTools uses
softplus by default and offers the spline as `droop_encoding=:quadratic_spline`
(§2.3) and its ``C^2`` successor as `droop_encoding=:cubic_spline` (§2.4), with
``\varepsilon`` chosen so that all three have the same peak error (§2.2), and
swish as a backend-compatibility alternative (§2.1). The splines' bands widen
with ``\varepsilon`` and must not overlap: with ``s`` the closest breakpoint
spacing, the build refuses an absolute ``\varepsilon`` above ``s/(8\ln 2)``
for the quadratic spline and above ``s/(12\ln 2)`` for the cubic.

### Parameterized curve points

When a coefficient provider supplies breakpoints or ordinates, the model keeps
the curve's nominal point count, hinge structure, and smoothing width fixed.
This is essential for repeated parameter updates: the JuMP graph cannot grow or
branch according to a parameter value. The engine retains every segment whose
ordinate may change in the symbolic hinge sum. A segment with two fixed equal
ordinates is omitted, avoiding a live zero-over-parameterized-gap expression.
It also stamps strict
ordering guards using a small gap derived from the nominal curve. Crossing two
breakpoints therefore yields an infeasible solve rather than a different curve
topology and an untrustworthy derivative.

!!! warning "Built-in softplus trades evaluation protection for compatibility"
    DiffOpt's nonlinear wrapper may reject JuMP user-defined operators. Select
    `softplus=:builtin` explicitly to use the equivalent native
    `log1p(exp(⋅))` expression and keep parameters visible to differentiation.
    BMOPFTools does not silently switch encodings after an optimizer error.

    Unlike the default StatsFuns-backed operator, the built-in expression lacks
    the same regime-split overflow protection. A finite physical voltage does
    not guarantee a representable exponential when divided by a very small
    smoothing width. Test the voltage-to-smoothing range, including solver trial
    points; mathematical equivalence does not imply floating-point equivalence.

!!! warning "Swish changes the curve semantics"
    `droop_encoding=:swish` is a native-logistic compatibility mode, not merely a
    numerically different implementation of softplus. It decreases (slightly) for
    ``z \lesssim -1.28\,\varepsilon`` below each hinge, is non-convex, and has a two-sided signed
    approximation error. Use it when backend compatibility is required and
    validate the resulting droop curve against the exact characteristic and
    physical device bounds.

For repeated coefficient updates, also follow the
[parameter-update workflow](@ref opf-parameter-resolves). Operator compatibility,
evaluation stability, and cache freshness are separate concerns.

## 7. Provenance and related work

The encoding above is the composition of two well-established ideas; naming them
clarifies what is standard and what is specific to this implementation.

**Representing a PWL function as a sum of hinges.** Writing a continuous PWL
function as a baseline plus shifted ``\max(0,\cdot)`` terms (§1) is the degree-1
*truncated power basis* of spline theory. It is the building block of Friedman's
multivariate adaptive regression splines (MARS) [7] and of Breiman's hinging
hyperplanes, and the canonical-PWL representation theory of Chua & Kang [8] shows
that every continuous PWL function is a linear combination of maxima of affine
functions — the single-variable case being exactly the hinge sum used here.
Equivalently, a one-dimensional ReLU sum *is* a shallow ReLU network, which is
why the encoding reads like one.

**Smoothing the hinge with a softplus.** Replacing ``\max(0,z)`` by
``\varepsilon\log(1+e^{z/\varepsilon})`` (§2) is the smoothing-of-the-plus-function
idea of Chen & Mangasarian [9], who obtain the softplus by integrating a sigmoid
precisely to convert nonsmooth inequality/complementarity problems into smooth
ones solvable by Newton — the same motivation as here. The error bound and the
broader smoothing family are the Chen–Harker–Kanzow–Smale (CHKS) line [2]. A
unifying view: ``\operatorname{softplus}(x)=\varepsilon\,\operatorname{logsumexp}(0,x/\varepsilon)``,
and log-sum-exp is the canonical entropic (Nesterov) smoothing of ``\max`` [10], so
the surrogate is the simplest smooth-max. More recently, the pattern "relax to a
program, then smooth it" has been systematized under differentiable
programming [11], where softplus is a running example.

**Compactly supported smoothing.** Averaging the hinge against a box gives the
piecewise-quadratic smoothing, one of the examples of Chen & Mangasarian [9]
and the quadratic Bézier corner of [1]. Averaging against a triangle, the box
convolved with itself, gives the cubic spline of §2.4, another member of the
same class. Its closed form is the second divided difference of the truncated
cubic, the standard construction of the cubic B-spline [13]. We have not found
this particular cubic used for droop smoothing before; its properties follow
from the class (§2.2) and are checked numerically in
`test/piecewise_linear_tests.jl`.

**What is specific here.** Neither ingredient is novel in isolation; the
contribution is their *exact-slope* composition for standardized droop — the
baseline and triples are placed analytically so the surrogate reproduces the
AS/NZS 4777.2 / IEEE 1547 slopes in the ``\varepsilon\to 0`` limit — together with
the numerically stable `log1pexp`/`logistic` evaluation (§4) and deployment inside
a neutral-explicit four-wire OPF [1]. The same smooth-droop strategy is applied to
AC–DC converter droop with saturation in a companion paper [12].

## [References](@id relu-refs)

1. S. Mhanna, F. Geth, L. Quiertant, P. Mancarella, "Volt-VAr-Watt Optimization
   in Four-Wire Low-Voltage Networks: Exact Nonlinear Models and Smooth
   Approximations," *IEEE Trans. Power Systems*, 2026,
   doi:10.1109/TPWRS.2026.3677246.
2. B. Chen, P. T. Harker, "Smooth approximations to nonlinear complementarity
   problems," *SIAM J. Optim.* 7 (2) (1997) 403–420.
3. M. Mächler, "Accurately computing ``\log(1-e^{-|a|})`` — assessed by the
   `Rmpfr` package," 2012 (the `log1pexp`/`logistic` regime split used by
   [StatsFuns.jl](https://github.com/JuliaStats/StatsFuns.jl)).
4. J. Huchette, J. P. Vielma, "Nonconvex piecewise linear functions: Advanced
   formulations and simple modeling tools," *Operations Research* 71 (5) (2023)
   1835–1856 (the exact binary/logarithmic PWL alternative).
5. A. Wächter, L. T. Biegler, "On the implementation of an interior-point filter
   line-search algorithm for large-scale nonlinear programming," *Math.
   Program.* 106 (1) (2006) 25–57 (Ipopt; the ``C^2`` requirement).
6. M. Lubin, O. Dowson, J. Dias Garcia, J. Huchette, B. Legat, J. P. Vielma,
   "JuMP 1.0: Recent improvements to a modeling language for mathematical
   optimization," *Math. Program. Comput.*, 2023 (user-defined nonlinear
   operators).
7. J. H. Friedman, "Multivariate adaptive regression splines," *Ann. Statist.*
   19 (1) (1991) 1–67 (hinge-function / truncated-power basis).
8. L. O. Chua, S. M. Kang, "Section-wise piecewise-linear functions: Canonical
   representation, properties, and applications," *Proc. IEEE* 65 (6) (1977)
   915–929 (canonical PWL representation).
9. C. Chen, O. L. Mangasarian, "A class of smoothing functions for nonlinear and
   mixed complementarity problems," *Comput. Optim. Appl.* 5 (2) (1996) 97–138
   (softplus as the integral of a sigmoid, smoothing the plus function).
10. Yu. Nesterov, "Smooth minimization of non-smooth functions," *Math. Program.*
    103 (1) (2005) 127–152 (entropic smoothing of ``\max`` via log-sum-exp).
11. M. Blondel, V. Roulet, "The Elements of Differentiable Programming,"
    arXiv:2403.14606, 2024 (smoothing programs; softplus as a running example).
12. G. Mohy-ud-din, R. Heidari, F. Geth, H. Ergun, S. M. M. Uddin, "AC-DC Power
    Systems Optimization with Droop Control Smooth Approximation,"
    arXiv:2409.18376, 2024 (companion smooth-droop application).
13. C. de Boor, *A Practical Guide to Splines*, rev. ed., Springer, 2001
    (B-splines, truncated powers and divided differences).
