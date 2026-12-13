- `bound_opf_global_optimum` now reports the basic columns that its affine
  elimination accepted on a small pivot (`diagnostics["small_pivot_columns"]`:
  variable names and pivots, relative to the largest coefficient of the row).
  When the basis is refused as numerically dependent, the detail of
  `W.GLOBAL.BASIS_UNVERIFIED` adds the size and rank of the basic block and
  the equality rows left unselected. Such a column makes the basic block
  close to singular; on two 3,410-bus MV/LV models it was the cause of the
  refusal. Checked on a two-row model whose second column differs from the
  first by 2⁻³⁰.
