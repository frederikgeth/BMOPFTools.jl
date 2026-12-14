- A zero `s_max` or `i_max` entry on a generator or IBR is now a valid "off"
  rating everywhere (#751). The OPF already pinned that coil's power or
  current to zero; validation used to reject the case with
  `E.DOM.GEN_SMAX_NONPOSITIVE`, `E.DOM.GEN_IMAX_NONPOSITIVE`,
  `E.DOM.INV_SMAX_NONPOSITIVE` or `E.DOM.IBR_IMAX_NONPOSITIVE`. It now reports
  `W.DOM.ZERO_LIMIT`, as for lines and switches, in case the zero was meant as
  "no limit". The four errors now fire only for negative entries, which leave
  no operating point.
