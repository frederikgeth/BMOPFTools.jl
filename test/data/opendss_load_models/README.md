# OpenDSS load models off nominal voltage

`load_models.dss` is a synthetic feeder written for this test: a stiff 0.4 kV
source, 100 m of four-wire line, and one load for each connection (three-phase
wye, three-phase delta, phase to neutral with `kw` and `pf`, phase to phase).

`test/dss_load_models_opendss_tests.jl` rewrites its load model number and its
source voltage, and gives the loads a daily shape in some cases. It is not in `pf_comparison/` because the round-trip harness
imports every deck of that folder as it stands.
