- **The oldest supported PrecompileTools version is 1.0.1.** The `[compat]`
  entry allowed 1.0.0, with which BMOPFTools fails to precompile on Julia 1.10
  (``UndefVarError: `PrecompileTools` not defined``). If your environment holds
  1.0.0, Pkg now asks for a newer version. CI now loads the package with every
  direct dependency at the oldest version that `[compat]` allows.
