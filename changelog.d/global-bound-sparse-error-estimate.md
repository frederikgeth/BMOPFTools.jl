- `bound_opf_global_optimum(...; method = :estimate)`: on the sparse
  elimination path (basic blocks above `dense_limit`), the elimination error is
  now also bounded by a norm estimate from solves with the LU factors (the
  block 1-norm estimator of Higham and Tisseur with four columns, times 3), accepted when one refinement step changes
  the solves by less than 10⁻⁴ relative. The comparison-matrix bound alone
  refused two well-conditioned 54,000-row blocks with
  `W.GLOBAL.BASIS_UNVERIFIED` (#731); both now return a Lagrangian bound. New
  diagnostics: `error_test`, `solve_error_ratio`,
  `elimination_error_estimate`. The estimate is not a proof, like the rest of
  `method = :estimate`.
