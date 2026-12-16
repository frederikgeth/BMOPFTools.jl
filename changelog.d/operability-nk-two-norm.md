### Changed

- The Newton–Kantorovich stage of `check_operability` works in the 2-norm of
  the per-unit coordinates. It bounds the norm of the inverse Jacobian by
  1/s, with s ≤ σ_min certified by a Cholesky factorization of JᵀJ − s²I,
  instead of computing the ∞-norm of the inverse with one solve per
  coordinate. On a 9 373-bus feeder the stage drops from about 78 s to under
  a second; the default `kantorovich_max_size` rises from 4 000 to 2 000 000.
  The radii are now 2-norm distances (`norm`), and `sigma_min_lower_bound`
  reports s. A new `not_assessed` reason, `sigma_min_not_certified`, applies
  when no such factorization exists down to 1/128 of the estimate.
