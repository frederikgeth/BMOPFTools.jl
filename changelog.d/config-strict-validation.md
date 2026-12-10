- Threshold configuration: `load_config` and the `config=` keyword of
  `analyze` and `augment_case` now check a configuration against the packaged
  defaults. An unknown key (with a suggestion for a near miss) or a value of
  another kind throws an `ArgumentError` naming every offending dotted key;
  previously a misspelled key was silently ignored. An integer is accepted where
  the default is a float, and an integer-valued float where it is an integer;
  each is stored in the default's kind. `analyze` records
  `results[:config]`: the settings that differ from the packaged defaults and a
  SHA-256 of the full configuration, also in the JSON report and the execution
  response. The ignored `[provenance.grounding]` keys and
  `provenance.dss_defaults.emergamps` are removed from `config/default.toml`;
  a file that still sets them loads with a warning.
