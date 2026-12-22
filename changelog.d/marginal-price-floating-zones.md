- `opf_marginal_prices` no longer reports a price between a terminal and earth
  as `:assessed` in a zone whose voltage to earth no equation fixes, such as an
  unearthed delta island. The KCL duals and the voltages of such a zone carry a
  common constant that the solution does not determine, and the price to earth
  changed with the solver's start point. Such a port, and a port to another
  zone, is now `:indeterminate`; a generator or IBR coil that carries current is
  still priced. `I.PRICE.UNREFERENCED_ZONE` names the zone, the new last field
  `indeterminate_node_duals` of `OpfMarginalPriceReport` lists its duals, and
  `OpfPortPrice` has a new last field `reason` (code that constructs either type
  by position must add it). In the result dictionary each port has a `reason`
  and each `node_dual` entry a `status` and a `reason`. Prices between two
  terminals of the zone are unchanged, except that `min_port_voltage` is now
  taken there against the largest voltage between terminals: a large common
  offset used to refuse them. Checked against a closed form for the pair price.
  `opf_physical_duals` does not mark these duals.
