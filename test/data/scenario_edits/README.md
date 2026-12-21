# Scenario-edit oracle fixtures

Small synthetic OpenDSS decks authored for BMOPFTools to cross-check scenario
edits (`apply_scenario`, issue #135) against OpenDSS. Each deck is derived from
a deck in `../pf_comparison/` (same license and provenance) with the scenario
change applied on the OpenDSS side, so that the BMOPF side can apply the edit
to the matching hand-built network and compare the solved voltages.

| File | Derived from | Scenario change |
|---|---|---|
| `pf_3ph_line_men.dss` | `pf_3ph_line.dss` | load-bus neutral earthed through 5 + j1 Ω (`GroundingEdit`, #417) |
| `pf_3ph_line_thevenin.dss` | `pf_3ph_line.dss` | source impedance Z1 = 0.01 + j0.05 Ω, Z0 = 0.03 + j0.12 Ω (`SourceImpedanceEdit` with `z1`/`z0`) |
| `pf_3ph_line_mvasc.dss` | `pf_3ph_line.dss` | source fault level MVAsc3 = MVAsc1 = 5 MVA, X/R = 4 (`SourceImpedanceEdit` with `s_sc`) |
| `pf_3ph_line_upstream.dss` | `pf_3ph_line.dss` | source moved to 11 kV and supplying through a 500 kVA Dyn transformer, calibrated tap 1.02 (`UpstreamSupplyEdit`) |

These decks are kept out of `../pf_comparison/`, which the DSS round-trip
harness sweeps.
