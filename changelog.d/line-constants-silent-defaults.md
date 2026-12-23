- **Breaking:** the `derivation` of a compiled linecode no longer claims a conductor temperature that was
  not applied. In a `line_geometry` with a `temperature`, a wire without `alpha_20` (or with a zero one)
  keeps the resistance it states, and the screen of a cable is never corrected, both as before. Now
  `compile_linecode` warns, `analyze` reports `W.DOM.GEOM_TEMPERATURE_NOT_APPLIED`, `defaults_applied`
  lists `alpha_20:<wire>` or `screen_temperature:<wire>`, and `derivation.temperature` is replaced by
  `temperature_requested`. A new `resistance_temperatures` gives, per wire, the temperature its resistance
  is at, the reference temperature, the coefficient used, and the temperature of a cable's screen.
  A `temperature_ref` taken as 20 °C is listed in `defaults_applied` when a temperature is requested.
  No compiled matrix changes. `case_sha256` covers `derivation`, so recompiling a geometry that has a
  `temperature` gives the case a different fingerprint, and a result saved before the recompile no longer
  matches it.
- **Breaking:** a concentric-neutral or tape-shield cable without `d_insulation` or `t_insulation`, or with
  `eps_r = 0`, still compiles with zero capacitance, but no longer silently: `compile_linecode` warns,
  `defaults_applied` lists `c_insulation:<wire>`, and `analyze` reports `W.DOM.WIRE_INSULATION_MISSING` for
  the missing dimensions (`W.DOM.WIRE_EPS_R_RANGE` already covered the permittivity). A recompiled case of
  this kind gets a different `case_sha256` too.
  These warnings also appear when `analyze` re-derives a linecode from its geometry.
- `compile_linecode` refuses a `temperature`, `temperature_ref` or `alpha_20` that is not a finite number,
  naming the field; `true` was read as 1 °C. A null `alpha_20` is read as absent instead of throwing.
- The bundled schema describes and type-checks `temperature_requested` and `resistance_temperatures` in a
  linecode's `derivation`. Other fields are still allowed there.
