- `analyze` reports networks whose loads sit on too few buses, as a conversion that
  places customers by address can leave them. `I.PROV.LOAD_PLACEMENT` counts the
  low-voltage load buses that hold several customers and can each be paired with an
  empty service end nearby, and is raised when they are above 6 % of the load buses (9 %
  when loads on mains buses count too) at the 1 % level of a binomial test. Two
  customers at a service end count only when an empty end leaves the same point;
  otherwise they are taken as a looped service. It is informational, because correct
  placements exceed the fixed limit where flats, vacant ends or services per junction
  are above ordinary. Two more notes go with it:
  `I.PROV.LOAD_SHARED_BUSES` for many shared buses without a free end
  nearby, and `I.PROV.LOAD_RESOLUTION_MIXED` for areas with one aggregate load next to
  areas with individual customers. `W.PROV.LOAD_PLACEMENT_UNASSESSED` says when missing or
  implausible line lengths, missing voltages or terminal roles prevent an answer. The counts are in
  `results[:service_areas]["load_placement"]`, the reports have a line "Load
  placement", and the limits are the configuration keys `provenance.load_placement.*`,
  where `region = "GB"` allows two customers per connection. `service_area_analysis`
  takes `config` for them. The check needs 100 load buses. Its limits were set in a
  study of networks that are not in this repository; checked here on synthetic
  networks with known counts, against exact binomial sums and against an exhaustive
  pairing. No other network in the repository is large enough for the check.
