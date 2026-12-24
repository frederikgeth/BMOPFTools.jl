- `opf_marginal_prices` no longer reports a price between a terminal and earth
  as `:assessed` in a zone whose KCL duals no equation fixes relative to earth,
  such as an unearthed delta island. The KCL duals and the voltages of such a zone carry a
  common constant that the solution does not determine, and the price to earth
  changed with the solver's start point. Such a port, and a port to another
  zone, is now `:indeterminate`. This includes the port of a generator or IBR
  coil with free power, a load of given power that is the zone's only connection
  to earth, and equal constant-power loads on balanced phases with a neutral that
  is not earthed; the settlement is then `"incomplete"`. `I.PRICE.UNREFERENCED_ZONE` names the zone, the new last field
  `indeterminate_node_duals` of `OpfMarginalPriceReport` lists its duals, and
  `OpfPortPrice` has a new last field `reason` (code that constructs either type
  by position must add it). In the result dictionary each port has a `reason`
  and each `node_dual` entry a `status` and a `reason`. Prices between two
  terminals of the zone are unchanged, except that `min_port_voltage` no longer
  counts a voltage to earth that the zone leaves open: a large common offset used
  to refuse them. Checked against a closed form for the pair price.
  `opf_physical_duals` does not mark these duals.
- In a network with such a zone, `opf_marginal_prices` checks that the duals
  satisfy the optimality conditions. The zone makes the solver's equations
  singular, and Ipopt could report a converged solution whose prices were wrong
  by up to 100 % and `:assessed`. The report is now `:indeterminate` with
  `W.PRICE.SOLUTION_NOT_CONVERGED`, and `self_checks` has a new entry
  `"stationarity_residual"`.
- The documentation states how accurate prices are in a zone that is fixed only
  weakly, such as by a small capacitance to earth. At Ipopt's default tolerance a
  price to earth there can be off by percent and still be `:assessed`. The tests
  of that case solve at a tolerance of 1e-10 and accept 1e-5 in per unit
  (measured 4.8e-6) and 1e-3 in SI (measured 3.5e-4).
