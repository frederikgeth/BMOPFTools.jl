- `analyze` reports customer-free parts of a network. `W.CONN.DANGLING_EARTHED`
  lists line ends that hold nothing but a neutral earth, which `W.CONN.DANGLING`
  passes over because it takes any shunt as equipment; `W.CONN.DANGLING` no
  longer lists an earth rod that `perfectly_grounded_terminals` earths, joined by its
  own neutral branch, and is otherwise unchanged.
  `W.CONN.EARTHED_END_UNDETERMINED` counts line ends that were not assessed because
  the case does not say whether the terminal of their shunt is a neutral or a phase.
  `I.CONN.DEAD_END_BRANCHES` counts whole branches without equipment,
  with their share of the buses and of the line length and the ten largest. The
  terminal and Markdown reports have a line "Buses without equipment", split into
  dead ends, pass-through buses and junctions. Neighbors are
  counted, not lines, so an end fed by two parallel lines is an end. In local runs,
  which are not committed, the first lists 6,904 line ends on the Norwood case of
  issue #972 and the second 12,543 buses with 45.0 % of the line length; counting
  each parallel line as a connection gives the 6,886 ends and 11,987 buses (42.7 %)
  of the issue. On Harrow the numbers are 0 and 287 (5.0 %).
