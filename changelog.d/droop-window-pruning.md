- `droop_pruning=true` (in `solve_opf`, `build_opf_model`,
  `initialize_opf_model` and `solve_feasibility_opf`; off by default)
  restricts every IBR Volt-var and Volt-watt curve to the voltage window that
  the bus's limit rows allow for its monitored quantity. Knots at or outside
  the window are written as their exact value there instead of an encoded
  hinge, under every encoding. A Volt-watt cap that is concave on the window
  becomes the exact linear rows of its hull. Under the exact encoding and
  the hull the law on the window is unchanged; under the splines the encoded
  curve can only move toward the exact law; under softplus and swish,
  whose hinge errors overlap and can cancel, it can move either way, by at
  most the documented tail bound of each pruned knot. For the AS/NZS
  4777.2 Australia A curves on the statutory 216.2–253 V window,
  `:complementarity` stamps 2 pairs per coil instead of 5. A curve without a
  window, with live coefficients, or in a staged build whose operational
  limits were not stamped is not pruned, and a power flow never prunes.
  Numbers returned by a coefficient provider are the curve that is
  classified, written and reported, under pruning and under `:convex_hull`
  alike (the hull previously read the declared breakpoints), and the hull no
  longer reads limits a staged build did not stamp. A volt-var law constant
  on the window is recognized as such and not restated when the reactive box
  already pins it. `opf_research_provenance(ctx)["smoothing"]` records
  `droop_pruning` and a `droop_compilation` count of laws, knots kept and
  pruned, and caps written as rows. `result["modeled_volt_watt"]` marks the
  hinges written exactly (`"exact" => true`), and the solution check
  evaluates them unsmoothed. Tests compare pruned and unpruned optima where
  the models coincide on the window, and check the solved powers against the
  exact laws in closed form.
