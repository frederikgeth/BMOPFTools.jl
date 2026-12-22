- `opf_marginal_prices` no longer reports a price between a terminal and earth
  where none exists. In a zone that no element ties to earth, such as an
  unearthed delta island, the KCL duals and the voltages are defined only up to
  a common constant, and the price to earth changed with the solver's start
  point while its status read `:assessed`. Such a port is now `:indeterminate`,
  and so is a port to another zone. `I.PRICE.UNREFERENCED_ZONE` names the zone,
  the new field `indeterminate_node_duals` of `OpfMarginalPriceReport` lists its
  duals, and `OpfPortPrice` has a new field `reason`. In the result dictionary
  each port has a `reason` and each `node_dual` entry a `status` and a `reason`.
  Prices between two terminals of the zone, and hence of delta coils, are
  unchanged, except that `min_port_voltage` is now taken there against the
  largest voltage between terminals: a large common offset used to refuse them.
  Checked against a closed form for the pair price. `opf_physical_duals` does
  not mark these duals yet.
