- `analyze` has a new result section, `results[:service_areas]`, from the new
  pass `service_area_analysis`. It lists the buses without equipment, split into
  dead ends, pass-through points and junctions; whole dead-end branches with their
  line length; the areas that lines and closed switches join; and, for each
  transformer, what each side reaches and how many loads, generators and IBRs it
  separates from the supply. A shunt that only earths a neutral does not count as
  equipment. Where a transformer has no downstream side, as with a closed tie
  between two secondaries, the result says so and gives the reason. The pass raises
  no Finding. A bank of single-phase units or regulators counts as one transformer. Where a case
  does not say which terminal is the neutral, a shunt that may be an earth counts
  as equipment; `undetermined_shunt_buses` in the result lists the buses.
  `results[:assessment]` gets the generic row of a pass without a coverage
  statement, `service_areas_remaining_coverage` with status `unknown`. Checked on
  hand-drawn networks, on random trees against an independent characterization, and
  in local runs, which are not committed, against a separate script on six utility
  networks of up to 28,116 buses.
