- `bound_opf_global_optimum`: when the first sparse QR of the basis
  partition leaves an unboxed column nonbasic, the retry now orders the
  unboxed columns first and each group to reduce fill (constrained COLAMD)
  instead of using the columns' own order, whose fill could make that
  factorization run for hours on a large model. Where the first QR already
  succeeds, the basis is unchanged.
- The full-space stage refactors its LDLᵀ tests in place on the symbolic
  analysis of the failed Cholesky in the same round, instead of analyzing
  the same pattern up to four times. Pivots and results are unchanged.
- New diagnostics `partition_factorizations` (ordering, tolerance, rank and
  time of each partition QR) and `row_selection_seconds`.
