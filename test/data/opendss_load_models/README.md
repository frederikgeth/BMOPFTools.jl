# OpenDSS load models off nominal voltage

`load_models.dss` is a synthetic feeder written for this test: a stiff 0.4 kV
source, 100 m of four-wire line, and one load for each connection (three-phase
wye, three-phase delta, phase to neutral with `kw` and `pf`, phase to phase).

`test/dss_load_models_opendss_tests.jl` rewrites its load model number and its
source voltage, and gives the loads a daily shape in some cases. It is not in `pf_comparison/` because the round-trip harness
imports every deck of that folder as it stands.

`open_delta.dss` is a second synthetic feeder on the same line, with two-phase
delta loads. Two of them connect to three phase nodes, in different orders. The
third names two nodes, and OpenDSS connects its third conductor to node 0.
`test/open_delta_load_opendss_tests.jl` rewrites its load model number and its
source voltage (issue #896).
