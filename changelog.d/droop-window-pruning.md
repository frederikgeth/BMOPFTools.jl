- `droop_pruning=true` (in `solve_opf`, `build_opf_model`,
  `initialize_opf_model` and `solve_feasibility_opf`; off by default)
  restricts every IBR Volt-var and Volt-watt curve to the voltage window that
  the bus's limit rows allow for its monitored quantity. Knots at or outside
  the window are written as their exact value there instead of an encoded
  hinge, under every encoding. A Volt-watt cap that is concave on the window
  becomes the exact linear rows of its hull. The law on the window is
  unchanged, and the dropped knots' smoothing error goes away. For the AS/NZS
  4777.2 Australia A curves on the statutory 216.2–253 V window,
  `:complementarity` stamps 2 pairs per coil instead of 5. A curve without a
  window or with live coefficients is not pruned, and a power flow never
  prunes. `opf_research_provenance(ctx)["smoothing"]` records
  `droop_pruning` and a `droop_compilation` count of laws, knots kept and
  pruned, and caps written as rows. `result["modeled_volt_watt"]` marks the
  hinges written exactly (`"exact" => true`), and the solution check
  evaluates them unsmoothed. Tests compare pruned and unpruned optima where
  the models coincide on the window, and check the solved powers against the
  exact laws in closed form.
