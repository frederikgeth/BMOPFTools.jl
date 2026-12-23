- The voltage start of `solve_pf`, `solve_opf` and the feasibility OPF no longer
  assumes that every line between two terminals of one bus has equal voltages at
  its ends. It does so only for a jumper, a line whose impedance would draw at
  least 1 MVA at the bus's nominal voltage. PowerIO's DSS writer turns a
  transformer core shunt into such a line, so a network that went through
  `to_dss` and `from_dss` started with collapsed winding voltages, and `solve_pf`
  could return `LOCALLY_SOLVED` at a low-voltage solution or
  `LOCALLY_INFEASIBLE`.
- The voltage start now holds a terminal at zero volts when a shunt earths it
  through a small resistance (mainly resistive, at least 1 MVA at the bus's
  nominal voltage) and neither a conductor nor the rest of its bus shows that it
  is a phase. A neutral without a neutral label, as after that round trip, used
  to start at a phase voltage. The start of other networks with such an earthing shunt changes too;
  `solve_pf` in SI units now reaches the OpenDSS solution for two parallel
  transformers of unequal ratio, where it converged to a low-voltage one.
