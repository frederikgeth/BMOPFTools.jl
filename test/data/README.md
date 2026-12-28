# Bundled fixture provenance

The copyright holder confirmed ownership of the non-IEEE/Kersting fixtures
and authorized CC BY 4.0 on 2026-09-26. The common grant and attribution are in
`license.md`; existing directory notices remain applicable.

| Paths | Provenance |
|---|---|
| `SWER/`, `pf_comparison/` | Synthetic package fixtures; original directory notices retained. |
| `opf_review_oracles/` | Original synthetic OpenDSS decks, each isolating one defect from the November 2026 OPF engine review and consumed by `test/opf_review_opendss_tests.jl`. See its `license.md`. |
| `regulator_bonds/` | Original synthetic OpenDSS decks: a regulator earthed on both sides, and two regulators that share a neutral bushing (issue #979), consumed by `test/regulator_bond_tests.jl`. See its README. |
| `capacitor_star/` | Original synthetic OpenDSS decks: a wye capacitor bank on a three-wire bus with its star point at earth and floating (issue #897), consumed by `test/powerflow_comparison_tests.jl`. |
| `numbered_neutral/` | Original synthetic single-phase transformer banks whose neutral or delta corner no label declares (issue #960). See its README. |
| `line_geometry/` | Original synthetic overhead, concentric-neutral, and tape-shield inputs and independently generated OpenDSS reference matrices. See its README. Replaces the former IEEE-13/Kersting configurations. |
| `powerio_v08_bmopf.json` | PowerIO 0.8.0 output from the copyright holder's three-bus regression input; conversion provenance described in `test/powerio_v08_tests.jl`. |
| `pmd_bounds/`, `ybus/`, `issue190_generator.dss` | Copyright-holder-authorized regression inputs. |
| `scientific_review/`, `transformer_interoperability/`, `powerio_duplicate_new/`, `parameter_updates/` | Minimized package-behavior witnesses; consuming tests and local READMEs describe their purpose. |
| `analysis_network/` | Original synthetic workshop feeder for analysis, serialization and diagnostic tests. See its README for intentional defects. |
| `schema_alias/` | Original one-bus URI regression. |
| `load_placement/` | Original synthetic network with 13 of 113 customers moved to the next service, the minimized witness for `I.PROV.LOAD_PLACEMENT`. See its README. |
| `droop_flat_region/` | Original synthetic two-PV feeder and DC-linked converter pair, the minimized witnesses for the spline-encoding Hessian failure at zero IBR or converter output. See its README. |
| `global_optimality/` | Original synthetic dispatch cases for the global-optimality certificate (issue #574). See its README. |
| `powerio_geolayer_bmopf.json` | Original synthetic three-bus case written by PowerIO 0.11.11 (BMOPF 0.1.0) with its `extras.geojson` GeoLayer; regenerate with `scripts/regenerate_powerio_geolayer.jl`. |
| `roundtrip_*.json`, `roundtrip_expectations.md` | Package test expectations and source-to-target mappings. References do not bundle external source cases. |

Scientific citations to Kersting and other authors are retained as references
to methods, not relabeled as original fixture data.

Restricted MV/LV and ENWL corpora remain external in BMOPFDraftData under their
existing notices; see `../RESTRICTED_DATA.md`. No Git history was rewritten.
