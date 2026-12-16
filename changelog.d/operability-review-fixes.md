### Changed

- `check_operability` adds a `summary` to its block: the tier and closure,
  the first limits, the certified injection scale, the weakest IBR
  connection and the exhausted regulation, with a one-paragraph `headline`.
  The Markdown solution report prints the headline instead of a fixed line.
- The limit margins report `scale` (the multiple of the solved quantity at
  the limit) and `beyond_horizon` (a margin above the new
  `solution.operability.limit_margin_horizon`, default 0.5, where the
  first-order estimate only says the limit is far). A shrinkage larger than
  the whole quantity is no longer reported as a limit.
- The regulation reserve covers generators as well as IBRs (`coils`, which
  replaces `ibr_coils`), and the active power an IBR can add stops at a
  binding Volt-watt cap (`volt_watt_cap_W`, binding `volt_watt`).
- The limit margins and the profiler read bus voltage limits and line
  current ratings through one definition; the `tangent` block is now the
  load direction of the limit margins.
- The operability field reference moves from the OPF result dictionary page
  to its own page, and the three operability pages move under "Verify &
  diagnose results".
- A limit met within the profiler's `bound_violation_rtol`, as a binding OPF
  bound is, is reported as `at_limit` rather than `violated`.
