- Objective scaling: `solve_opf`, `solve_pf`, `solve_feasibility_opf` and
  `build_opf_model` now divide an objective whose largest gradient entry at
  the start is below 1 by that entry before the solver sees it
  (`objective_scale = :auto`, the default), and multiply objective values,
  bounds and duals back, so results are those of the unscaled problem. Small
  prices no longer fall below the solver's absolute tolerances: on a reduced
  ENWL feeder priced at 4e-4 currency/kWh the SI solve stopped at −0.2926
  after 2463 iterations and now reaches the per-unit optimum, −0.3493, in 49.
  An objective whose start gradient is already at least 1 is handed to the
  solver as before; a smaller one can take a different iteration path and stop
  at a slightly different point within solver tolerance. Pass a positive
  number to fix the scale, or `:off` to hand the solver the objective as
  written. The new `with_objective_scaling(optimizer)` applies the same layer
  to a model you create yourself. `result["opt_profile"]` records the scale,
  and `profile_solution` raises `W.SOL.OBJECTIVE_NEGLIGIBLE` when the
  objective the solver saw was too small. `JuMP.unsafe_backend` still returns
  the solver; anything set on it directly bypasses the scaling. Checked
  against a closed-form QP, invariance of the objective and duals under a
  rescale of every price, and SI against per-unit.
