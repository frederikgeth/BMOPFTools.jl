- **Breaking:** `UpstreamSupplyEdit` now skips a source whose phase magnitudes
  are far from balanced, with the new reason code `source_magnitudes_unbalanced`;
  a source named in `source_ids` raises an `ArgumentError`. The edit replaces the
  magnitudes by their mean, and the limit of 0.05 was tested on the angles only:
  magnitudes of 1.0, 1.0 and 0.8 pu were accepted, although one phase ended up
  17 % above its old voltage. The limit now also applies to the full phasors. With
  balanced angles and one phase at `m` pu, sources with `m` below about 0.927 or
  above about 1.077 are newly refused. No source that was refused is now
  accepted, and balanced sources give the same case.
- For an accepted unbalanced source, `I.SCENARIO.SUPPLY_TAP_CALIBRATED` now also
  states the old voltage of each phase (`v_source`, `unbalance`), and the new
  `I.SCENARIO.SUPPLY_SOURCE_UNBALANCED` gives the same evidence when the tap is
  nominal, fixed or free. The `ArgumentError` for a refused source states the
  sequence values and the limit. Checked against the closed-form delta-coil
  voltages and no-load power flows (1e-6 V).
- The unbalance is reported only above 1e-5, the resolution of the volts in the
  message.
