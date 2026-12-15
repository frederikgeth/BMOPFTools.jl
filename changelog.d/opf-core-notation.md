- The OPF model page's network, variables, objective and limits sections use
  the notation of the specification pages (U, I, J) instead of their own
  real-part symbols (v^r, c^r). A new table on the notation page lists each
  primary unknown with its symbol and the public key helper that reaches it in
  a staged model (`opf_bus_voltage_key`, `opf_generator_current_key`, …). The
  objective is written over generators, voltage sources and IBRs, which all
  carry a `cost`.
