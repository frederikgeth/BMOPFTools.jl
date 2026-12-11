- Augmentation thresholds: `add_generators` and `add_ibrs` take
  `config=_DEFAULT_CONFIG`, and the `W.DER.OVERSUPPLY` / `W.IBR.OVERSUPPLY`
  threshold is the new key `augment.placement.oversupply_ratio` (default 1.5,
  unchanged). `FixRecipe`'s `low_impedance_threshold_ohm` and
  `snap_transformer_z_min_pu` now default to the packaged
  `domain_rules.z_line_min_ohm` and `domain_rules.xfmr_z_min_pu` (same values),
  and stay overridable per recipe. The `fix_case` low-impedance conversion now
  cites the absolute rule `W.DOM.LINE_LOW_IMPEDANCE` in its manifest entry
  instead of the relative `W.INT.LOW_IMPEDANCE_LINE`.
