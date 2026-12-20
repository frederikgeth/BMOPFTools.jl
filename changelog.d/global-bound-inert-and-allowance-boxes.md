### Changed

- `bound_opf_global_optimum` (`:estimate`): a coordinate that occurs in no
  retained affine row and in no term of the Lagrangian (an inactive slack, a
  variable a hook adds and leaves unused) no longer needs a box. Before, one
  such coordinate with a missing or very wide box made the estimate drop its
  Lagrangian bound for the whole model. The new diagnostic
  `inert_coordinates` counts them.
- The bound's box builder now uses quadratic `<=` rows with a linear part,
  such as a limit relaxed by an allowance (`x² + y² ≤ 1 + t`), once the linear
  part has a box, and voltage floors with a linear part in the coil-power
  implication. Before, such rows were skipped and their variables lost their
  box.
