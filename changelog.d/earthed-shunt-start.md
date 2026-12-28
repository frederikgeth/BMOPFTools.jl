- The voltage start of `solve_pf`, `solve_opf` and the feasibility OPF now holds
  a terminal at zero volts when a shunt earths it through a small resistance
  (mainly resistive, at least 1 MVA at the bus's nominal voltage) and neither a
  conductor nor the rest of its bus shows that it is a phase. A neutral without
  a neutral label, as after a `to_dss` and `from_dss` round trip, used to start
  at a phase voltage. The start of other networks with such an earthing shunt
  changes too; `solve_pf` in SI units now reaches the OpenDSS solution for two
  parallel transformers of unequal ratio, where it converged to a low-voltage
  one.
