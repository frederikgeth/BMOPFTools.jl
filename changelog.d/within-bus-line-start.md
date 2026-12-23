- The voltage start of `solve_pf`, `solve_opf` and the feasibility OPF no longer
  assumes that every line between two terminals of one bus has equal voltages at
  its ends. PowerIO's DSS writer turns a transformer core shunt into such a line,
  so a network that went through `to_dss` and `from_dss` started with collapsed
  winding voltages, and `solve_pf` could return `LOCALLY_SOLVED` at a low-voltage
  solution or `LOCALLY_INFEASIBLE`. A line to earth or between the two ends of a
  winding now counts only if it is a jumper, a line that would draw at least 1 MVA
  at the bus's nominal voltage. Other lines within a bus, such as the only supply of
  a terminal, still count, but yield to the conductors and windings of the network.
  A neutral without a neutral label that such a line earths through a larger
  impedance no longer starts at zero volts. The initialization diagnostics count
  these lines as `within_bus_line` instead of `galvanic`, and leave them out of
  `maximum_normalized_physics_residual`.
