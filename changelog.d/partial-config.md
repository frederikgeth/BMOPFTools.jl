- `analyze` accepts a configuration dictionary that holds only some of the tables, as
  `augment_case` and `profile_solution` do. Before, a dictionary without `domain_rules`, such as
  `Dict("report" => Dict("rollup_threshold" => 5))`, stopped with `KeyError: key "domain_rules" not
  found`. A table or key that is left out now takes its packaged default in every pass.
  For a dictionary built by hand this changes what some calls do: a dictionary without the feeder length
  thresholds no longer skips that check, an earthing profile is found by its name alone, and
  `augment.smart_ibr.enabled` alone applies the packaged presets. The configuration hash and the overrides in
  `results[:config]` describe the configuration with those defaults. A table given as a number or text is an
  error that names its key, also when a pass is called directly. `load_config` is unchanged. Checked by leaving out
  each packaged table in turn; the Findings of the repository cases are unchanged with the default configuration.
