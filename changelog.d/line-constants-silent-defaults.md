- **Breaking:** the `derivation` of a compiled linecode no longer claims a conductor temperature that was
  not applied. In a `line_geometry` with a `temperature`, a wire without `alpha_20` keeps the resistance it
  states, as before, but `compile_linecode` now warns, `analyze` reports
  `W.DOM.GEOM_TEMPERATURE_NOT_APPLIED`, `defaults_applied` lists `alpha_20:<wire>`, and
  `derivation.temperature` is replaced by `temperature_requested`. A new `resistance_temperatures` gives,
  per wire, the temperature its resistance is at, the reference temperature, and the coefficient used; for
  a cable these describe the core, and `screen_corrected = false` says that the screen resistance did not
  follow, as before.
  A `temperature_ref` taken as 20 °C is listed in `defaults_applied` when a temperature is requested.
  No compiled matrix changes.
- **Breaking:** a concentric-neutral or tape-shield cable without `d_insulation` or `t_insulation` still
  compiles with zero capacitance, but no longer silently: `compile_linecode` warns, `analyze` reports
  `W.DOM.WIRE_INSULATION_MISSING`, and `defaults_applied` lists `c_insulation:<wire>`.
  Both warnings also appear when `analyze` re-derives a linecode from its geometry.
