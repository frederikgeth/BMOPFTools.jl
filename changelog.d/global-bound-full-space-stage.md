- `bound_opf_global_optimum(...; method = :estimate)` has a full-space first
  stage for models with more affine equalities than `dense_limit` (new keyword
  `full_space = :auto | :always | :never`). It needs no basis of the
  equalities: it adds a penalty that is zero on them, factorizes the penalized
  Lagrangian Hessian by a sparse Cholesky on all coordinates except a kept set
  of boxed ones, and applies the eigenvalue penalty to the kept block. Where
  the penalized Hessian has negative eigenvalues the stage refuses and the
  basis elimination runs as before; it also runs when the stage's bound is
  more than 10⁻⁴ (relative) below the candidate, and the larger bound is
  returned. One rounding term of the kept block is estimated with a safety
  factor instead of bounded; the bound is reported next to it.
  `diagnostics["elimination"]` is `"full_space"` when the stage gave the
  result; `diagnostics["full_space"]` describes the attempt. Results on large
  models can change: where the stage is accepted, `rank`, `nullity` and the
  basis diagnostics are absent.
