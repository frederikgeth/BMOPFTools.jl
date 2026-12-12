- A `SINGLE_PHASE` IBR now builds a monitored voltage magnitude only when one of
  its Volt-var or Volt-watt curves reads it, as `FOUR_LEG` IBRs already did.
  Before, every single-phase IBR carried two magnitude variables and two
  quadratic equality rows, used or not. `opf_object` on
  `opf_ibr_voltage_magnitude_key(...; reference = :single_pg)` or
  `:single_diff` now exists only for an IBR whose curve monitors that
  quantity. Checked by the variable and definition-row counts of a PV unit
  with and without a control profile.
