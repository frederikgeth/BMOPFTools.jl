- `match_transformer_unit` finds the reference unit a transformer corresponds
  to (same subtype, frequency, rated voltages within 3 % and rating), with the
  evidence for each criterion, or says why none does. Setting
  `provenance.transformer_reference.region` makes `analyze` compare each
  transformer's impedance, X/R and losses with the units of that region:
  `W.PROV.XFMR_Z_ATYPICAL` (an impedance far enough outside the units to
  suggest a wrong base), `I.PROV.XFMR_Z_OFF_REFERENCE` (outside the units'
  delivery tolerance only), `W.PROV.XFMR_XR_ATYPICAL`,
  `W.PROV.XFMR_LOSS_ATYPICAL`, `I.PROV.XFMR_RATING_OFF_SERIES` and
  `I.PROV.XFMR_REFERENCE_UNMATCHED`. The default (no region) checks nothing.
- The reference-unit library gains 14 North American split-phase units
  (`NA-1P-CT`, 15–167 kVA): Snohomish PUD full- and half-winding impedances
  with 10 CFR 431.196 (2016) losses.
