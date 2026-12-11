- Admittance cutoffs: `ybus_passive`, `ybus_augmented`, `ybus_linearized`,
  `transformer_yprim`, `nwinding_yprim`, `kron_reduce_buses`, `lift_solution`,
  `opti_kron_model`, `opti_kron_noload` and `extract_downstream_network` take
  `cutoffs=YbusCutoffs(line_z_ohm=1e-4, xfmr_z_ohm=1e-6)` for the
  negligible-line merge and the small-leakage border. They no longer read
  `[domain_rules]` `z_line_min_ohm`/`xfmr_z_min_ohm`, so tuning a Finding
  threshold no longer changes the matrix. The defaults are unchanged. Passing
  `config=` still works but is deprecated and maps those two keys to the cutoffs.
