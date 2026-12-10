- Spatial and wire-geometry thresholds are configuration keys, with the same
  defaults. `[spatial]` gains the line-length tolerance
  (`length_tolerance_floor_m`, `length_tolerance_fraction`), the far-longer
  rule (`chord_excess_factor`, `chord_excess_margin_m`), the route-gap rule
  (`route_gap_floor_m`, `route_gap_chord_fraction`), the length-unit check
  (`length_scale_*`) and the coordinate-outlier rule (`outlier_*`) of the
  `W.GEO.*` Findings; `route_endpoint_tolerance_m` now also sets the gap
  counted in `routes.n_endpoint_gaps_over_5m`. The new
  `[domain_rules.wire_geometry]` table holds the plausibility windows of the
  `wire_data`, `line_geometry` and inline-impedance checks. An invalid spatial
  threshold makes the spatial pass `indeterminate` with reason
  `invalid_configuration`.
