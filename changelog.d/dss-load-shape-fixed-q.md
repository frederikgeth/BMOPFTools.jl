- `from_dss` no longer lets a load shape scale the reactive power of an OpenDSS
  load with `model=6` or `model=7`. OpenDSS keeps that reactive power fixed, so
  the imported load drew half of it at a shape value of 0.5 while the source field
  ledger listed the model as mapped. The repair is recorded in
  `_meta.powerio_intake_repairs`. A `ZIPV` array on a load that is not `model=8`,
  which OpenDSS ignores, no longer blocks in the ledger. The P and Q of models 1,
  3, 6 and 7 are compared with OpenDSS over a daily shape, with and without a
  separate `qmult`.
