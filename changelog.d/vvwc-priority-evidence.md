- `profile_solution` / `solution_check` report `reactive_priority` for each
  IBR coil under a Volt-var law: at the solved monitored voltage and reactive
  power, the active power a device under reactive power priority would deliver
  on its own (with the exact and with the modeled Volt-watt cap), the row that
  sets it, the active power given up for reactive power, the gap between the
  dispatch and the modeled autonomous value, and the part of the gap the
  smoothing of the Volt-watt corner explains. New Findings:
  `I.SOL.VOLT_VAR_ACTIVE_CURTAILMENT`, `I.SOL.IBR_BELOW_AUTONOMOUS` (the OPF's
  `P ≤ min(…)` dispatched less than the law allows) and
  `W.SOL.VOLT_VAR_PRIORITY_NOT_APPLIED` (more than a device could deliver, as a
  power flow can return). The solved monitored voltage of a droop law now
  honors the IBR-level `voltage_aggregation` override, as the OPF does, also
  for the existing Volt-watt compliance check. Tests use the AS/NZS
  4777.2:2020 combined-test points (84 % at 254.4 V, 90 % at 207 V, 43 % at
  258 V) as closed forms, and one solved case.
