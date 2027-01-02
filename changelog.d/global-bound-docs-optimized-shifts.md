- Docs: the global lower bound pages cover the diagonal and the optimized shifts.
  [Global lower bounds](docs/src/global_bounds.md) gains a section on reducing a
  gap caused by negative curvature, with an executed example, and the tutorial an
  example of it. The
  [reference](docs/src/global_bounds_reference.md) lists the three steps of the
  penalty route and has new timings. The
  [tech note](docs/src/global_bound_method.md) derives the shifts on its worked
  example (new Figure 8) and repeats the closure study on the 128 reduced ENWL
  feeders with the penalty route: on the 25 solves with negative curvature the
  median gap is 1.8 % instead of 78 %. `scripts/global_bound/closure_enwl.jl`
  takes `--full-space` and `--tol`.
