- **Breaking:** `UpstreamSupplyEdit` now skips a source whose phase angles are
  far from a balanced positive- or negative-sequence set, with the new reason
  code `source_angles_unbalanced`; a source named in `source_ids` raises an
  `ArgumentError`. Before, a source with three equal angles was accepted and
  `I.SCENARIO.SUPPLY_TAP_CALIBRATED` stated the nominal voltage, although the
  delta winding blocks zero sequence and the bus was at 0 V. The limit is an
  angle unbalance of 0.05, as defined in the docstring. For slightly unbalanced
  angles the Finding now gives the no-load voltage of each phase (`v_no_load`),
  which can differ from the target by up to 5 %. Balanced sources are unchanged.
  Checked against the closed-form delta-coil voltages and no-load power flows
  (1e-6 V).
