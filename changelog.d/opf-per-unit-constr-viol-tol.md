- `solve_opf` and `solve_feasibility_opf` now set Ipopt's `constr_viol_tol` to
  `1e-8` in per unit, as `solve_pf` already did (issue #561). Ipopt's default,
  `1e-4`, is absolute in model coordinates, and an OPF whose limits pin every
  decision can take Ipopt's square-problem exit at that violation: a center-tap
  transformer with its high-voltage current limit 1 % below the current its
  fixed loads draw was reported `LOCALLY_SOLVED` in classic, consistent and
  zone-local per unit at a point that violates KCL by 1.55 A, while the SI
  solve reports it `LOCALLY_INFEASIBLE`; the issue's two-bus case with a
  line limit 1 % below the load current delivered 7,915.7 W of an 8 kW
  setpoint. Both are now rejected in per unit
  (`test/opf_per_unit_tolerance_tests.jl`, checked against the SI status, the
  closed-form line current, the recomputed delivered power and the solution
  profiler's nodal balance). A `"constr_viol_tol"` in
  `solver_options` still overrides the default; SI solves keep Ipopt's
  default; optimizers without Ipopt's option names get a warning instead.
