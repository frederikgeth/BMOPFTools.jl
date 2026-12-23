- **Breaking:** `W.PRE.SOURCE_VOLTAGE_OOB` and `W.DOM.SOURCE_V_NEAR_BOUND` now
  compare each voltage-source setpoint with the `v_min`/`v_max` entry of the
  bus terminal it fixes, found by terminal label. They used the position in the
  source's `terminal_map`, so a neutral setpoint of 0 V was reported against a
  scalar bound, and a source map in another order than the bus was checked
  against other phases' bounds. The bus neutral, earth terminals and a 0 V
  setpoint on a perfectly grounded terminal are no longer compared. For a
  neighbor bus, `W.DOM.SOURCE_V_NEAR_BOUND` follows the terminal maps of the
  connecting line or switch, and a branch without usable maps is skipped; that
  check also applies a scalar bound to every phase, not only the first.
  In both Findings, `detail["phase"]` is now the position of the terminal's
  entry in `v_min`/`v_max` (before: the position in the source map), and
  `detail["terminal"]` is new. A bound vector whose length is not the one the
  OPF reads no longer raises either Finding. On the source's own bus, preflight
  lists it, and any other setpoint or bound it cannot read, with a reason in
  the new `source_setpoints["unassessed"]`, sets that section's `status` to
  `"indeterminate"`, and shows it in the terminal and Markdown reports and in
  the assessment coverage (`source_setpoint_bounds`). The new
  `W.PRE.SOURCE_SETPOINT_UNASSESSED` reports the causes that no integrity
  Finding does, such as a NaN bound or a bus with `n` and a grounded `n_ref`
  whose bound vectors leave out `n_ref`. The messages no longer call the case
  infeasible at the source bus: the OPF does not enforce a bus bound at a
  terminal the source fixes. Checked with permuted source maps, which give the
  same Findings as the bus order.
