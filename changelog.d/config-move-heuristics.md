- Threshold configuration: Finding heuristics that were hardcoded are now keys
  of `config/default.toml` with unchanged defaults: `[diversity]` (load
  imbalance, coefficient of variation, default-power-factor window, phase
  balance, symmetric lines, minimum group size), `[integrity]` (relative
  low-impedance line rule), `[solution]` (loss fraction, initial-point
  mismatch; `profile_solution` takes `config=`), `domain_rules.load_vnom_ratio_*`,
  and the OpenDSS line, source and length fingerprints in
  `[provenance.dss_defaults]`. `diversity_analysis` and `integrity_check` take
  `config=`. `I.DIV.LOAD_PF_DSS_DEFAULT` now compares against
  `provenance.dss_defaults.pf` instead of its own copy of 0.88.
