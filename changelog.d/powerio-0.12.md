- PowerIO compatibility moves to 0.12 (minimum 0.12.5). PowerIO 0.12 writes
  only the dsopt-schema BMOPF 0.2.0 proposal and refuses the
  `bmopf-json@0.1.0` token `from_dss` used. `from_dss` now emits `bmopf-json`
  and renames the fields whose 0.2.0 name differs from this package's draft
  dialect: `tap_ratio[_min|_max]` becomes `tap[_min|_max]` on two-winding
  transformers, `voltage_ratio[_min|_max]` becomes `tap_ratio[_min|_max]` on
  autotransformers and open-delta regulators (n-winding units keep
  `tap_ratio`), and `energy_cost_rate` becomes `cost` on generators, voltage
  sources and IBRs. The renamed fields and the source `meta.schema_version`
  are recorded in `_meta.powerio_bmopf_dialect`. Transformer taps, no-load
  shunts, neutral impedances, n-winding units, IBRs and control profiles now
  arrive as top-level fields instead of `extras`. The source metadata audit
  accepts the 0.12 IR version string.
