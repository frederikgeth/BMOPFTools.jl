- `droop_encoding = :cubic_spline` (in `solve_opf`, `solve_pf`,
  `solve_feasibility_opf`, `build_opf_model`, and
  `piecewise_linear_value(...; encoding = :cubic_spline)`): Volt-var,
  Volt-watt and DC droop kinks smoothed by a piecewise-cubic hinge, the hinge
  averaged against a triangular kernel. It is twice continuously
  differentiable, where the quadratic spline is once, and identical to the
  kinked curve outside ±`6 ln2·ε` of each breakpoint. `epsilon` keeps its
  meaning: the worst-case hinge error is `epsilon·ln 2`, the same as softplus
  and the quadratic spline. The wider band needs `12 ln2·ε` at most the
  closest breakpoint spacing, which the build checks, including for live
  breakpoints. `softplus = :builtin` emits it with native `ifelse`
  expressions. Provenance, the differentiability report and the solution
  check know the encoding. The tech note "Droop curve encodings" now derives
  softplus and both splines from one construction (the hinge averaged
  against a kernel), and the tutorial, now "One curve, six encodings", adds
  the cubic spline and a second-derivative figure.
