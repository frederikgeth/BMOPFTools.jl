- Global lower bound: closure study on the 128 reduced ENWL feeders
  (`scripts/global_bound/closure_enwl.jl`; Section 10 of the method note).
  With Ipopt at `tol = 1e-10` the estimate's relative gap is at most 2.2e-5
  in 230 of 256 solves; the other 26 report negative curvature and have gaps
  of 6 % or more, 23 of them with doubled DER capacity. The estimate now
  records which rows carry the negative curvature in
  `diagnostics["negative_curvature_sources"]` (on these feeders, mostly the
  constant-power load equations).
  `scripts/global_optimality/engine_model_bound.jl` hands the engine's model
  to Gurobi to check a candidate the bound cannot support. The documentation
  no longer reports timings on unreduced ENWL feeders.
