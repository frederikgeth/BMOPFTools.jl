# Equipment type libraries: plan

Status: planning note (temporary; delete when the series merges).
Date: 2026-12-21. Baseline: `main` at 6adc4c0ae.

## 1. Goal

Make "fill missing equipment data from standard types" one capability with
one provenance discipline, instead of a separate pass per component. Engineers
call this *standard types*, *type data* or an *equipment catalogue*
(PowerFactory types, PSS SINCAL standard types, pandapower `std_types`);
"snap" stays the name of our operation only.

The value over pandapower `std_types`, SimBench and ding0 defaults:

1. per-parameter provenance with a grade (source vs labeled assumption);
2. declared regional applicability, with an explicit inapplicable/ambiguous
   result instead of a guess;
3. sweeps over plausible types, so a result carries the spread caused by the
   data that had to be guessed (`TransformerSnapEdit` already does this for
   transformers);
4. users can load their own utility catalogue in the same format.

## 2. Where things stand

| Mechanism | Where | State |
|---|---|---|
| Reference transformer units | `data/transformer_types.toml`, `src/augmentation/transformer_{types,match,snap,snap_edit}.jl` | Strong: sources/assumptions with grades A/B/C, per-field provenance, region required, manifest. |
| Line ampacity | `src/augmentation/thermal.jl` | Weak: R₁₁ fingerprint against a 13-row table; overhead column illustrative. To be replaced. |
| Voltage levels / grid-code presets | `src/augmentation/voltage_bounds.jl`, `ibr.jl`, `recipe.jl` | Works as recipe fallbacks, not as a cited library. |
| Line geometry engine | `src/lineconstants/` (`wire_data`, `line_geometry`, `compile_linecode`) | Ready to consume catalogue conductors: a catalogue entry should emit a `wire_data` entry. |

Background material outside this repo:

- `~/Documents/GitHub/BackgroundData/OverheadLines/AU_Conductor_Library.xlsx`:
  every AS/NZS 1531/3607/1222/1746 family with R_dc, R_ac@75 °C, GMR, Xa,
  dimensions (Prysmian AU 2022 + API Power chart), 8 ampacity columns per
  conductor (Prysmian / ESAA D(b)5 conditions), UG cable construction, AS 3599
  HV ABC, verified reference list.
- `.../OverheadLines/Energex_Ergon_OpenDSS.dss` + `_test.dss`: WireData +
  LineGeometry for EQL constructions, with expected Z1/Z0. An OpenDSS oracle.
- `.../OverheadLines/AU_Distribution_Pole_Construction_Carson_Companion.md`:
  DNSP × voltage construction geometry, tagged attributable vs indicative.
- `.../PipelineContext/pipeline_full.tex`: the resolution ladder (recover →
  deterministic → catalogue → conditional → elicited → default → lump →
  quarantine) and PARAM-00x codes; good framing for the explanation page.
- `~/Documents/GitHub/transformer-testing-tutorial`: transformer-focused; little
  for conductors.

## 3. Decisions

- **Vendor data for conductors.** Transformer units may not be defined by a
  vendor document (designs differ by maker). A conductor with a standard
  designation (AS/NZS 1531 "Moon", ASTM B232 "Linnet", EN 50182
  "AL1/ST1A 50/8") is a commodity: every maker builds the same construction.
  So a manufacturer catalogue *may* be the source of a conductor's electrical
  values, graded B, and the standard (when read) or a recomputation from
  the construction is the corroboration. Recorded in the TOML header.
- **Ampacity is not a conductor property.** A conductor carries a set of
  ratings, each tied to named conditions (ambient, wind speed/angle, solar,
  emissivity/absorptivity, max conductor temperature, season/time). Snapping
  picks a rating set explicitly; there is no default "the" ampacity.
- **Units SI in code; catalogue keeps the source's units** (Ω/km, mm) with the
  unit in the field name, converted on load (as `s_rating_kVA` does).
- **Snapping never changes topology** (same rule as transformers).
- **Rating tables.** `[rating_table.<id>]` has `source`, `region`, `method`,
  `description` and `columns.<key> = {conditions}`; a `[[rating]]` row gives
  one conductor's `amps = {column = A}` in one table, with its own
  `max_conductor_C` where the source sets it per conductor (Ergon). A table
  applies where its region applies (Energex `AU-QLD-SEQ`, Ergon `AU-QLD`,
  Prysmian `AU`). Conditions a source does not state are absent; Kersting's
  "Ampacity at 50 degrees C" has an empty column. Conditions are descriptive
  today; a later IEEE 738 / CIGRE TB 601 recomputation could check them.
- **Unit alternatives.** A quantity may be given in the unit its source prints
  (`r_ac_ohm_per_km` | `_per_kft` | `_per_mile`, `gmr_mm` | `gmr_ft`,
  `diameter_mm` | `_in`, `area_mm2` | `_in2`), one per conductor; the loader
  converts to SI. Values computed from printed ones are not stored.
- **Cables are a separate entry kind** (later PR): sequence impedances and
  ratings by laying condition (in ground / duct / air, soil resistivity,
  depth, ground temperature), not wire geometry. ABC needs bundle geometry;
  skipped for now.

## 4. PR series

1. **Type-library core** (`src/typelib/` or `src/augmentation/type_library.jl`).
   Generic loader for `schema`, `[sources.*]`, `[assumptions.*]`,
   `[corroboration.*]`, `[[series]]`, entry arrays with `provenance`
   tables; provenance resolution; validation (every value field has a basis,
   every referenced key exists, grades valid, no orphan sources). Transformer
   loader moves onto it with an unchanged public API. Loader accepts a user
   path so a utility can supply its own catalogue.
2. **Conductor catalogue** `data/conductor_types.toml` + loader:
   `conductor_types(; region, family, ...)`, `conductor_type(id)`,
   `conductor_wire_data(id; rating=...)` → `wire_data` entry. Families:
   - AU/NZ: AAC 1350, AAAC 1120, ACSR/GZ, (ACSR/AC, AAAC 6201, SC/GZ, HDC) from
     the workbook; Energex/Ergon distribution standards for which are used
     and their network ratings where published.
   - US: ASTM B231/B232 AAC (flowers) and ACSR (birds) common distribution
     sizes; Kersting appendix values (used by the IEEE test feeders).
   - EU: EN 50182 AL1 / AL1/ST1A; LV/MV cables NAYY, NA2XS(F)2Y via
     published DSO or standard values.
   - UK: BS 215 ACSR (animal names), BS EN 50182; LV Waveform/Consac cables.
   Tests: transcription redundancy (R_dc ≈ ρ·lay/A, GMR ≈ Kg·D/2 for
   homogeneous stranding, Xa = k·ln(0.3048 m / GMR)); OpenDSS cross-check of
   WireData+LineGeometry against `compile_linecode` with catalogue entries.
3. **Matching + Findings.** Name/alias first (linecode and wire names often
   carry it: "MOON", "NAYY4x150SE", "556ACSR"), then a fingerprint on
   R1, X1, C1 (not R₁₁ alone); candidate sets with reasons; analysis check
   with stable Finding codes; `knowledge/executable.toml`, PSK links from the
   book.
4. **Snap pass for lines** replacing `thermal.jl` (opt-in augment pass,
   `fill_missing|replace`, rating-set choice, manifest + `meta.provenance`),
   and a `ConductorSnapEdit` for sweeps.
5. **Generalize presets**: voltage limits (EN 50160, ANSI C84.1 A/B,
   AS 61000.3.100) and grid-code inverter settings onto the same core.
6. **Docs** section "Equipment data and standard types": explanation
   (fidelity ladder, missingness ladder from the pipeline note), per-component
   explanation pages, how-tos (fill from standard types; use your own
   catalogue; sweep plausible types), generated reference tables, a tutorial
   (GIS-style feeder with only kVA + conductor names → complete → OPF →
   spread across plausible types). Positioning vs pandapower/SimBench/ding0.

Skip for now: protection/fuses, ADMD/load profiles, utility design rules (those
belong in operability checks).

## 5. Progress

- [x] 1 core (`src/augmentation/type_library.jl`; transformer loader on it)
- [x] 2 conductor catalogue, AU + US overhead (91 + 115 conductors; branch
      `claude/standardized-model-snapping-strategy-b38b1d`)
  - next series, from `plans/type_library_research/`:
    - UK: ENWL CP204 impedances (Hazel, Oak, Ash, Poplar, Gopher, Rabbit, Dog)
      and NPG IMP/001/011 ratings (P27 basis, 50/65/75 C); GMR from NPG's
      GMR/radius ratios. Cables: ENWL CP203 / NPG IMP/001/013 Waveform,
      CONSAC, triplex (cable PR).
    - EU: AL1/ST1A from BDK and 4S tables (R_dc, ratings; no GMR, use Kg rule
      as a labeled assumption); NAYY / NA2XS(F)2Y cables (Südkabel, Faber)
      for the cable PR. pandapower NAYY C values look like susceptance
      entered as capacitance (note in research_eu.md).
    - US: Kersting cables (CN 250 AA, TS 1/0 AA), RUS 1724E-200 and Ameren
      seasonal ratings (research_us.md) as extra rating tables.
    - AU: Energex/Ergon underground cables (STNW3369) for the cable PR; LV ABC.
  - source scratch generators are not in the repo; the TOML is the source.
- [ ] 3 matching + Findings
- [ ] 4 snap pass + sweep edit
- [ ] 5 presets
- [ ] 6 docs
