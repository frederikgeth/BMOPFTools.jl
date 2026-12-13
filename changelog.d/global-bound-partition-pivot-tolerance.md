- `bound_opf_global_optimum(...; method = :estimate)` no longer builds its
  affine elimination on a basic column whose pivot is below 10⁻⁶ of the
  largest coefficient of its row, when another column can take the row
  without losing rank. Such a column (a device current tied to the rest of
  the network only through line charging) made the basic block singular to
  working precision, and the basis was refused with
  `W.GLOBAL.BASIS_UNVERIFIED`. `diagnostics["basis_pivot_tolerance"]` records
  when the second selection was used. Checked on a two-row model with a
  closed-form optimum, where the bound is now tight instead of falling back
  to the box bound.
