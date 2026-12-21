# UK and EU overhead conductors: verified source record

Checked 2026-12-21 against the primary documents. Tabular extracts are in
`test/data/conductor_types/sources/`; full-text copies of the documents are not kept in the
repository (re-extract them from the URLs below). Under the separation rule in `../type_library_plan.md` §3, only
primitive data and ratings with their stated conditions go into the
catalogue. Published impedances (NPG Appendix 3, ENWL CP204, catalog Xa)
serve only as oracles for the calculation layer.

## What each source supplies

| Source | Kind | Grade | Construction | R_dc 20 °C | Ratings | Conditions stated |
|---|---|---|---|---|---|---|
| NPG IMP/001/011 v5 (Jan 2024) | DNO policy | A | stranding per conductor | Table 48 resistivities; LV Ω/km tables 22–23 | 175 rows, Tables 4, 6–21 | yes |
| NGED (WPD) ST:SD8A/3 (Feb 2020) | DNO policy | A | stranding per conductor | no | 65 bare conductors × 3 temperatures × 8 columns, App. C | yes |
| SPEN ESDD-02-007 Issue 7 | DNO policy | A | stranding per conductor | no | Table 25 winter MVA (P27 1986) | yes |
| ENWL ES400C3 Issue 9 (2021) | DNO spec | A | approved sizes and stranding, wire standards | no | no | — |
| ENWL ES400O3 | DNO spec | A | overall diameters | no | no | — |
| Caledonian catalog | vendor | B | BS 3242 / BS 215 / EN 50182 tables | yes, per conductor | not GB conditions | 50 °C ambient |
| BDK Freileitungsseile (2015) | vendor | B | EN 50182 AL1, AL1/ST1A, EN 48201 Cu | yes | yes | **no** |
| 4S ACSR DIN EN 50182 | vendor | B | AL1/ST1A | yes | yes | **no** |
| Klaus Faber AAC AL1 sheet (2025) | vendor | B | 2 sizes | yes | 2 values | yes |

## UK

**NGED ST:SD8A/3.** Ratings follow ENA ER P27 Issue 2 using the CIGRE TB601
heat balance. Table A1 gives the weather by season:

| Season | Months | Ambient |
|---|---|---|
| Summer | Jun–Aug | 14 °C |
| Intermediate warm | May, Sep, Oct | 11 °C |
| Intermediate cool | Mar, Apr, Nov | 6 °C |
| Winter | Dec–Feb | 4 °C |

All seasons use wind 0.5 m/s at an attack angle of 12° and no solar
radiation. The probabilistic rating is I_prob = I_det·√Ct, with Ct from
Table A2 (3 % → 1.0824, 9 % is not tabulated, 0.001 % → 0.9097). Two duties:

- Pre-fault ("variable load") at 3 % exceedance.
- Post-fault at 9 % exceedance.

A "sustained load" pre-fault rating is 0.92 × the pre-fault rating, which is
0.001 % exceedance. Covered conductors have no post-fault rating. Profile
temperatures are 50, 65 and 75 °C; an unknown profile defaults to 50 °C.

Tables: C.1 (HDC metric, BS 7884), C.2 (HDC imperial, BS 125), C.3 (AAC
AL1), C.4 (AAAC AL3), C.5 (AAAC AL5), C.6 (ACSR), C.8 (CdCu, BS 672).

Checks run:

- Every row increases with temperature, and every season is in order.
- Post/pre ratio: median 1.094, range 1.087–1.098.
- Recomputing Oak AL3, Dog and Upas from the Table A1 weather with
  ε = 0.5–0.8 brackets the printed values within 4 %.

Defects:

- C.1 16 mm² HDC at 65 °C, winter post-fault, prints 169. That is out of
  sequence; neighbors imply about 151. Transcribe it as printed and flag it.
- C.3/C.4 25 mm² AAC and AAAC are nearly identical to each other. Plausible.
- AL5 is given only for Oak and larger, plus Sorbus 61/3.71 and Araucaria
  61/4.14.

**NPG IMP/001/011 v5.** Already recorded (see the plan's progress notes):

- ER P27 / ACE 104 basis; wind 0.5 m/s, no solar.
- Ambients: winter 2 °C, spring 9 °C, summer 20 °C, autumn 9 °C.
- Exceedance 0 % (radial and open ring) or 3 % (multi-circuit).
- All 175 rows pass the S = √3·U·I check.

Defects to flag:

- The 11 and 20 kV tables print AL5 values equal to AL3. The 33 and 66 kV
  tables give AL5 about 2 % higher.
- Copper 125 mm² at 50 °C differs between the LV and HV tables.
- Four 1 A discrepancies between voltage levels.

Table 48 (resistivity and α per material) and Table 49 (GMR/r factors) are
primitive material data, and Table 49 doubles as an oracle for the GMR
model. NPG states that it neglects skin effect.

The two DNOs use different seasonal ambients (NPG summer 20 °C, NGED 14 °C),
so a rating set must carry its own condition block. "UK summer" is not a
single condition.

**SPEN ESDD-02-007 Issue 7.** Uses the older P27 (Nov 1986) with CERL
RD/L/N/129/79:

- Wind 0.5 m/s, no solar, maximum conductor temperature 50 °C.
- Winter ambient 2 °C (Oct–Apr); summer 20 °C (May–Sep), about 0.8 × winter.
- Single-circuit and multi-circuit columns in MVA. Implied amps agree
  between 11 and 33 kV. Multi/single = 1.134 throughout.
- Weathered conductor; new conductor is about 8 % lower.

Defects:

- The Table 26 (summer) extract lost its blank-column alignment, so it is not
  transcribed.
- The 70 mm² HDC row is ambiguous.
- 0.095 in² (2/0) HDC at 11 kV implies 370 A at 50 °C, above 70 mm² HDC
  elsewhere. Suspect; leave it out.

SPEN adds only one condition set (P27 1986) to NGED and NPG. **Recommended:
transcribe NGED and NPG; record SPEN as corroboration only.**

**ENWL ES400C3 / ES400O3.** Construction is authoritative here:

- Approved sizes and stranding.
- Aluminium-clad steel cores for ACSR.
- Wire standards BS EN 50183/50189/60889/61232.
- Overall diameters.

**Caledonian.** Gives per-conductor R_dc for BS and EN 50182 names
(Hazel 0.5494, Oak 0.2767, Dog 0.2733, …).

- Recomputed check: Hazel 7/3.30 → ρ_AL3 32.84 nΩ·m / 59.87 mm² =
  0.5485 Ω/km before stranding increment, consistent with 0.5494.
- Typos to avoid: Mink, Hare, "Shunk", "Leoperd".
- Its ratings are for 50 °C ambient and are not GB conditions. Do not
  transcribe them.

## EU

**BDK and 4S (DIN EN 50182 German sizes).** Two independent vendor tables of
the same EN 50182 national designations:

- AL1, 16–1000 mm²: BDK only.
- AL1/ST1A, 15-AL1/3-ST1A to 1046-AL1/45-ST1A: both.
- EN 48201 copper: BDK, ratings marked "Richtwerte" (guide values).

Both give wire counts and diameters, core and overall diameter, R_dc, E,
expansion coefficient and Dauerstrombelastbarkeit. They agree; R_dc differs
in the fourth digit at most (e.g. 15-AL1/3: 1.8769 vs 1.8793).

Neither states the rating conditions. Klaus Faber's AAC sheet states 80 °C
conductor, 35 °C ambient, 900 W/m², wind 0.6 m/s, up to 60 Hz, and its two
values (95-AL1 340 A, 243-AL1 625 A) equal BDK's. These are the customary
DIN 48204 / EN 50182 national-annex conditions.

Independent check: a CIGRE heat balance at those conditions (ε = α_s = 0.5–0.6)
reproduces BDK/4S within about 5 % for AL1 and AL1/ST1A from 48 to 1000 mm².
Small sizes come out higher (48-AL1/8: 231 vs 210), and the largest come out
both sides. **Recommended: record the conditions as an assumption (basis:
Faber's statement + recomputation), not as a source fact.**

## Gaps still open

- No DSO document stating the German conditions (Westnetz / Bayernwerk
  Netzbau specs need logins, as far as searched).
- French Almelec (Aster, NF C 34-125), Nordic FeAl (EFO) and Spanish / Italian
  DSO tables: not reached in this pass.
- UK LV ABC and covered conductors (NGED C.9–C.12): left for the cable
  entry kind.

## Transcription plan (next PR)

1. Split `data/conductor_types.toml` into primitive fields (per-layer wire
   count and diameter, core/outer material grade, R_dc 20 °C with its
   source, α by material, overall diameter) and remove published Xa, GMR and
   R_ac. See the plan §3.
2. Add material records: AL1, AL3, AL5, HDCu, CdCu, galvanized steel ST1A,
   aluminium-clad steel. Resistivity and α come from NPG Table 48, cross-checked
   against the EN 50183 / EN 60889 nominal values once obtained.
3. Add series GB-AAAC (EN 50182 tree names, AL3 and AL5), GB-ACSR (animal
   names), GB-AAC (insect names), GB-HDC (BS 7884 / BS 125), GB-CDCU,
   DE-AL1, DE-AL1ST1A.
4. Add rating tables:
   - `nged_sd8a3`: GB, 3 temperatures × 4 seasons × 2 duties.
   - `npg_imp001011`: GB-NPG.
   - `de_en50182_na`: DE, 80/35/900/0.6, conditions as an assumption.
5. Calculation layer: GMR from layer geometry, with NPG Table 49 as the
   oracle; R_ac from R_dc (skin effect; ACSR core magnetization for single
   aluminium layers). Tests compare the derived impedances with NPG
   Appendix 3, ENWL CP204 and Ergon Table 14-4.
