- `analyze` reports customer-free parts of a network. `W.CONN.DANGLING_EARTHED`
  lists line ends that hold nothing but a neutral earth, which `W.CONN.DANGLING`
  passes over because it takes any shunt as equipment; `W.CONN.DANGLING` itself is
  unchanged. `I.CONN.DEAD_END_BRANCHES` counts whole branches without equipment,
  with their share of the buses and of the line length and the ten largest. The
  terminal and Markdown reports have a line "Buses without equipment", split into
  dead ends, pass-through buses and junctions. On the Norwood case of issue #972 the
  first lists 6,904 line ends and the second 12,543 buses (45.0 % of the line
  length); on Harrow, 0 and 287 (5.0 %).
