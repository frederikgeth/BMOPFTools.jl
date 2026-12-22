- **Breaking:** `W.PRE.SOURCE_VOLTAGE_OOB` and `W.DOM.SOURCE_V_NEAR_BOUND` now
  compare each voltage-source setpoint with the `v_min`/`v_max` entry of the bus
  terminal it fixes, found by terminal label. They used the position in the
  source's `terminal_map`, so a neutral setpoint of 0 V was reported against a
  scalar bound, and a source map in another order than the bus was checked
  against other phases' bounds. The bus neutral and earth terminals are no
  longer compared. For a neighbor bus, `W.DOM.SOURCE_V_NEAR_BOUND` follows the
  terminal maps of the connecting line or switch, and a branch without usable
  maps is skipped; that check also applies a scalar bound to every phase, not
  only the first.
  In both Findings, `detail["phase"]` is now the position of the terminal's
  entry in `v_min`/`v_max` (before: the position in the source map), and
  `detail["terminal"]` is new. A bound vector whose length is not the phase
  count no longer raises either Finding. Preflight lists it, and any other
  setpoint or bound it cannot read, with a reason in the new
  `source_setpoints["unassessed"]`; the integrity checks report most such cases
  as `W.INT.DIM_MISMATCH` or `W.INT.DEVICE_INDEXING_UNASSESSED`. The messages no
  longer call the case infeasible at the source bus: the OPF does not enforce a
  bus bound at a terminal the source fixes. Checked with permuted source maps,
  which give the same Findings as the bus order.
