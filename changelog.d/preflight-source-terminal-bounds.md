- **Breaking:** `W.PRE.SOURCE_VOLTAGE_OOB` and `W.DOM.SOURCE_V_NEAR_BOUND` now
  compare each voltage-source setpoint with the `v_min`/`v_max` entry of the bus
  terminal it fixes, found by terminal label. They used the position in the
  source's `terminal_map`, so a neutral setpoint of 0 V was reported against a
  scalar bound, and a source map in another order than the bus was checked
  against other phases' bounds. Neutral and earth terminals are no longer
  compared. For a neighbor bus, `W.DOM.SOURCE_V_NEAR_BOUND` follows the
  terminal maps of the connecting line or switch. In both Findings,
  `detail["phase"]` is now the position of the terminal's entry in
  `v_min`/`v_max` (before: the position in the source map), and
  `detail["terminal"]` is new. A bound vector whose length is not the phase
  count is no longer compared entry by entry: `W.INT.DIM_MISMATCH` reports it,
  and preflight lists it in the new `source_setpoints["unassessed"]`. The text
  of `W.PRE.SOURCE_VOLTAGE_OOB` no longer calls the case infeasible: the OPF
  leaves the bus bound out at a terminal the source fixes. Checked with
  permuted source maps, which give the same Findings as the bus order.
