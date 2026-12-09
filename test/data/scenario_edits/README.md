# Scenario-edit oracle fixtures

Small synthetic OpenDSS decks authored for BMOPFTools to cross-check scenario
edits (`apply_scenario`, issue #135) against OpenDSS. Each deck is derived from
a deck in `../pf_comparison/` (same license and provenance) with the scenario
change applied on the OpenDSS side, so that the BMOPF side can apply the edit
to the matching hand-built network and compare the solved voltages.

| File | Derived from | Scenario change |
|---|---|---|
| `pf_3ph_line_men.dss` | `pf_3ph_line.dss` | load-bus neutral earthed through 5 + j1 Ω (`GroundingEdit`, #417) |

These decks are kept out of `../pf_comparison/`, which the DSS round-trip
harness sweeps.
