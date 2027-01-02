- `analyze` takes a `region`, such as `"AU-QLD"`, `"GB"` or `"US"`, also as the
  configuration key `provenance.region`. It is the one setting for the checks that
  compare a case with regional reference data: transformer units, standard conductors,
  and the customers one connection serves. Their own `region` keys still work and take
  precedence, and `"none"` turns the transformer or conductor comparison off. Before, the
  three keys accepted different codes, so no single code worked for the United Kingdom,
  Europe or Australia as a whole: `UK` and `GB` now mean the same to all three,
  and `AU` compares transformers with the units of both Australian regions. A shared region
  without reference data is reported as not covered instead of stopping the analysis.
  Both text reports state which regional checks ran, and `results[:regional_checks]`
  holds the same. Without a region the codes and severities of the Findings are unchanged; the message of
  `I.PROV.LOAD_PLACEMENT` and `I.PROV.LOAD_SHARED_BUSES` names the new key. The
  configuration hash in `results[:config]` changes, because there is a new key. Checked with a bundled
  case that fits one Western Australian unit, and with the same case after its leakage reactance is tripled.
