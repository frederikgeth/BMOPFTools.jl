- **Breaking:** `opf_marginal_prices` marks a price to earth `:indeterminate`, and
  the report with it, in a zone that is tied to earth so weakly that the residual
  left by the solver can move the price by more than the new keyword
  `earth_price_tolerance` (default `1e-3`, relative). An island whose only path to
  earth is a small cable capacitance is the main case, and one earthed through
  lines or a winding of very high series impedance is another: at Ipopt's default
  tolerance such a price could be wrong by 3 % and more and still be `:assessed`. It was
  `:assessed` before, also in runs where it happened to be accurate. The new
  Finding `W.PRICE.WEAK_EARTH_REFERENCE` names the zone and gives the estimated
  error, `indeterminate_node_duals` lists the zone's duals, and the settlement is
  `"incomplete"` when a device port to earth carries power there. Solve in per unit
  with `tol = 1e-10` to obtain the price. Prices between terminals of the zone
  that no high impedance separates are unchanged, and so are the reports of networks without such a zone.
