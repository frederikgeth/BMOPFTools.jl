- The voltage start of `solve_pf`, `solve_opf` and the feasibility OPF no longer
  assumes that every line between two terminals of one bus has equal voltages at
  its ends. It does so only for a jumper, a line whose impedance would draw at
  least 1 MVA at the bus's nominal voltage. PowerIO's DSS writer turns a
  transformer core shunt into such a line, so a network that went through
  `to_dss` and `from_dss` started with collapsed winding voltages, and `solve_pf`
  could return `LOCALLY_SOLVED` at a low-voltage solution or
  `LOCALLY_INFEASIBLE`. A neutral without a neutral label that such a line earths
  through a larger impedance now starts at a phase voltage instead of zero.
