### Changed

- The grid-strength stage of `check_operability` computes each IBR's
  Thevenin impedance from two sparse triangular solves restricted to the
  part of the LU factors its terminals reach, instead of a full solve per
  IBR. On a 9 373-bus feeder with 4 767 IBRs the stage now adds no
  measurable time, and the default `grid_strength_max_ibrs` rises from 2 000
  to 100 000.
