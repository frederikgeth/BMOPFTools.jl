- `bound_opf_global_optimum` (`:estimate`): a coordinate that occurs in no
  retained affine row and in no term of the Lagrangian (a variable a hook
  adds and leaves unused; not a slack with a small multiplier on its bound)
  no longer needs a box, in the basis elimination and in the penalty route. Before, one
  such coordinate with a missing or very wide box made the estimate drop its
  Lagrangian bound for the whole model. The new diagnostic
  `inert_coordinates` counts them.
- The bound's box builder now uses quadratic `<=` rows with a linear part,
  such as a limit relaxed by an allowance (`x² + y² ≤ 1 + t`), once the linear
  part has a box (rows are applied in as many rounds as a chain of
  allowances needs), and voltage floors with a linear part in the coil-power
  implication. Before, such rows were skipped and their variables lost their
  box.
