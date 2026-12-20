- `transformer_unit` and `transformer_units` read a library of 60 reference
  distribution-transformer units (`data/transformer_types.toml`): Queensland
  (Energex, Ergon Energy Network) and regional Western Australian (Horizon
  Power) units, Electricity North West ground-mounted units, and units at the
  EU 548/2014 Tier 1 and Tier 2 loss limits. Each value names its source or a
  labeled working assumption. The new page "Reference transformer units" is
  generated from the data file by
  `scripts/generate_transformer_unit_reference.py`, with charts from
  `scripts/diagrams/generate_transformer_unit_diagrams.py`. Nothing writes
  these units into a case yet.
