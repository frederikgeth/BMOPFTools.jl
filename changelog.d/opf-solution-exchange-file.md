- OPF solution exchange file: `write_solution` and `read_solution` write and
  read one solution as strict JSON (format `BMOPFTools.opf_solution/1`, schema
  `schemas/opf-solution.schema.json`), with a minimal `primal` block (terminal
  voltages, device, switch, earth, line and transformer currents, free taps,
  DC voltages and currents), optional `derived` quantities, `duals` and a
  `global_bound`, and the case fingerprint. Floats round-trip exactly; `NaN`
  and `Infinity` are written as `null`, and a claimed-feasible point with a
  non-finite primal value is refused. `profile_solution`,
  `execute_solution_verification`, `bmopf verify-solution` and
  `bmopf_verify_solution` accept the file (`read_solution_or_result`).
- `profile_solution` computes device coil powers from the reported voltages
  and currents when a result does not supply them, and reports the
  `device_power` check for those coils as not assessed. A result without loss
  totals or capacitor records no longer counts them as missing evidence: the
  aggregate power balance is reported as not assessed instead of
  indeterminate. A bus `vm` is derived from `vr`/`vi` and no longer required.
