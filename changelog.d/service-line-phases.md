- `analyze` lists the lines that look like low-voltage service lines in
  `results[:service_areas]["service_lines"]` and compares their phase conductors with the
  phases of the loads, generators and IBRs behind them. The new informational Finding
  `I.PROV.SERVICE_PHASE_MISMATCH` reports three-phase services with equipment on one
  phase, or between one pair of phases, and says whether every compared service in the case
  is three-phase, as after a conversion with one line type for all services. The
  matching edit is `ServicePhaseEdit(line_ids = :all, operation = :collapse,
  assign = :loaded_phase)`: it reduces the reported services with one phase in use to that phase and the
  neutral, and moves no load. Service lines are inferred from the graph; looped
  services and services with several customers along them are not found.
