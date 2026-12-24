- **The oldest supported PowerIO version is 0.12.6.** The `[compat]` entry
  allowed 0.12.5, with which `from_dss` imports no load shapes. If your
  environment holds 0.12.5, Pkg now asks for a newer version. The full test
  suite passes with 0.12.6, 0.12.7 and 0.12.8, and CI now runs the OpenDSS
  import tests with the oldest version that the entry allows.
