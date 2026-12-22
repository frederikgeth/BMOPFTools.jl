- The voltage start of `solve_pf`, `solve_opf` and the feasibility OPF no longer
  assumes that a line between two terminals of one bus has equal voltages at its
  ends. PowerIO's DSS writer turns a transformer core shunt or a capacitor into
  such lines, so a network that went through `to_dss` and `from_dss` started near
  zero volts, and `solve_pf` could return `LOCALLY_SOLVED` at a low-voltage
  solution. The initialization evidence reports these relations under the new
  kind `within_bus_line`.
