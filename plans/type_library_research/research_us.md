# US distribution conductor and cable reference data (≤ 35 kV, 60 Hz)

Research date: 2026-12-21. Every number below was read from a page or file fetched on
that date. The source key is given per table or per value. **[C]** marks a value I
computed rather than read, with the formula shown.

## 1. Sources

| Key | Citation | URL | Kind | Accessed | What it provided |
|---|---|---|---|---|---|
| **K01** | W. H. Kersting (for IEEE PES Distribution System Analysis Subcommittee), "Radial Distribution Test Feeders", approved at the 2000 PES Summer Meeting (PDF dated Oct 2000). Its Table 3 cites Glover & Sarma (2nd ed., 1994) and the Southwire *Overhead Conductor Manual* (1994). Its Tables 5 and 6 cite Okonite *Product Data*, Sec. 2. | https://ewh.ieee.org/soc/pes/dsacom/testfeeders/testfeeders.pdf | IEEE committee report (by the textbook's author) | 2026-12-21 | Table 3: overhead conductor data (R at 50 °C and 60 Hz, OD, GMR, ampacity) for every IEEE 4/13/34/37/123 test feeder. Table 5: 15 kV AA concentric-neutral cables. Table 6: 1/0 AA tape-shield cable. 13-node configurations 601–607. This is the same data set as Kersting's book, Appendix A. |
| **K02** | Iowa State Univ. EE455 lecture "Modeling Series Impedance" (Z. Wang). Quotes Kersting, *Distribution System Modeling and Analysis*, 4th ed., CRC 2017, Appendix A/B. | https://wzy.ece.iastate.edu/Courses/EE455/05%20EE455%20Modeling%20Series%20Impedance.pdf | University course notes (secondary to the textbook) | 2026-12-21 | Appendix A values used in the book's worked examples: 250 kcmil AA, #14 Cu neutral strand, 1/0 AA tape-shield cable, 1/0 Cu 7-strand neutral, 336,400 26/7 and 4/0 6/1 ACSR. |
| **O01** | OpenDSS test file `Test/IEEELineGeometry.dss` (dss-extensions/electricdss-tst mirror of the EPRI OpenDSS repository) | https://raw.githubusercontent.com/dss-extensions/electricdss-tst/master/Test/IEEELineGeometry.dss | Software data file (OpenDSS ships it) | 2026-12-21 | WireData, CNData and TSData for the IEEE feeder conductors. The `Rdc` field holds K01's R(50 °C, 60 Hz) divided by 5.28, in Ω/kft. GMR is in inches. |
| **O02** | OpenDSS `Test/IEEE13_Assets.dss` (same repository) | https://raw.githubusercontent.com/dss-extensions/electricdss-tst/master/Test/IEEE13_Assets.dss | Software data file | 2026-12-21 | Kersting values in Ω/mi for the CN_250 and TS_1/0 cables and the 1/0 Cu neutral. |
| **O03** | OpenDSS `Version8/Distrib/Examples/Scripts/WireData.txt` | https://raw.githubusercontent.com/dss-extensions/electricdss-tst/master/Version8/Distrib/Examples/Scripts/WireData.txt | Software example data. **The file states no provenance.** | 2026-12-21 | Large ACSR/Cu/AAC ("SAC") table: GMR (ft), DIAM (in), RAC (Ω/mi), NormAmps. Its values match K01 where the two overlap, so it is probably the same 50 °C reference-book table. Use only as a cross-check. |
| **P01** | General Cable/Prysmian, *TransPowr® ACSR Bare Overhead Conductor (US)*, catalog section, rev. 2020 | https://na.prysmian.com/sites/na.prysmian.com/files/media/documents/TransPowr%C2%AE%20ACSR%20Bare%20Overhead%20Conductor%20%28US%29.pdf | Vendor (ASTM B232 constructions) | 2026-12-21 | Stranding, areas, OD, R_dc at 20 °C, R_ac at 25 °C and 75 °C, GMR (ft), X_L and X_C at 1 ft, ampacity at 75 °C (IEEE 738-type conditions, footnote 4). |
| **P02** | General Cable/Prysmian, *TransPowr® AAC Bare Overhead Conductor (US)*, (6/2018), PDF modified 2020 | https://na.prysmian.com/sites/na.prysmian.com/files/media/documents/TransPowr%C2%AE%20AAC%20Bare%20Overhead%20Conductor%20%28US%29.pdf | Vendor (ASTM B231 constructions) | 2026-12-21 | Same fields for AAC flower code words. |
| **P03** | General Cable/Prysmian, *TransPowr® AAAC Bare Overhead Conductor (US)*, PDF modified 2020 | https://na.prysmian.com/sites/na.prysmian.com/files/media/documents/TransPowr%C2%AE%20AAAC%20Bare%20Overhead%20Conductor%20%28US%29.pdf | Vendor (6201-T81/6101-T81, ASTM B399) | 2026-12-21 | AAAC sized to equal ACSR diameter: city code words, same fields. |
| **S01** | Southwire SPEC 80100 *ACSR – Aluminum Conductor, Steel Reinforced* (web spec page plus PDF download), revision 1.000.026 (page updated Dec 2, 2026) | https://cabletechsupport.southwire.com/tile/23/spec/80100/?country=US | Vendor | 2026-12-21 | ASTM B232 stranding, strand diameters, OD, R_dc at 20 °C in **Ω/mile**. The current page and PDF give **no** AC resistance, GMR or ampacity. Continuous rating 75 °C, emergency 100 °C. |
| **R01** | USDA Rural Utilities Service, *Bulletin 1724E-200, Design Manual for High Voltage Transmission Lines* (RD-GD-2015-78), Appendix B (mechanical loading tables) and Appendix D, Table D-1 "Ampacity of ACSR Conductors". Fetched from the Wayback Machine copy because rd.usda.gov returned 403. | https://web.archive.org/web/2023/https://www.rd.usda.gov/sites/default/files/UEP_Bulletin_1724E-200.pdf | US government | 2026-12-21 | Summer and winter ACSR ampacity at 120/167/212 °F conductor temperature (bird code words). OD from Appendix B. The bulletin covers transmission, but its sizes include the distribution ones. |
| **U01** | Ameren, *Distribution Construction Standards*, §07 Primary Conductor and Fastenings: DCS 07 00 01 01 "Standard Conductor Data" (rev. 9, 01/01/25) and DCS 07 00 01 03 "Non-Standard Conductor Data" (rev. 5, 01/01/25). Fetched from the Wayback Machine snapshot of 2025-06-20 because ameren.com returned 403. | http://web.archive.org/web/20250620023925/https://www.ameren.com/-/media/corporate-site/files/safetypartners/dist-construction-standards/07-primary-conductor.ashx | US utility standard | 2026-12-21 | Seasonal normal and emergency ampacities (summer, spring/fall, winter, cold-load pickup) for distribution ACSR, AAC and AAAC, with temperature and weather assumptions. Also OD and area. |

### Sources I tried and could not fetch (none of their numbers are reported here)

- cmte.ieee.org/pes-testfeeders/resources and the site.ieee.org feeder zips: Cloudflare returned 403. I used K01 instead; it is the original paper that those zips accompany.
- rd.usda.gov direct: 403 (used the Wayback copy, R01). I did not locate RUS 1724E-200's resistance and GMR table. Its Appendix B is mechanical only.
- Southwire legacy catalog (assets.southwire.com) with AC resistance and ampacity: the URL returned HTML, not the PDF.
- Kersting's textbook Appendix A itself (paywalled). K01 and K02 reproduce its values.

---

## 2. Kersting / IEEE test-feeder conductor data (K01 Table 3)

As printed in K01. Column 3 is "60 Hz resistance at 50 degrees C (ohms/mile)". Column 5
is GMR in ft. Column 6 is "Ampacity at 50 degrees C (amps)"; K01 states no wind, sun
or ambient. OpenDSS (O01) encodes these values as WireData. The O01 column below shows
the O01 GMR converted back to ft **[C]** (inches ÷ 12) so it can be compared.

| Size | Type | R @50 °C, 60 Hz (Ω/mi) | OD (in) | GMR (ft) | Ampacity (A) | O01 NormAmps / GMR [C, ft] / DIAM |
|---|---|---|---|---|---|---|
| 1,000 kcmil | AA | 0.105 | 1.15 | 0.0368 | 698 | 698 / 0.0368 / 1.150 |
| 556.5 kcmil (26/7, per 13-node config 601) | ACSR | 0.1859 | 0.927 | 0.0313 | 730 | 730 / **0.0311** / 0.927 |
| 500 kcmil | AA | 0.206 | 0.813 | 0.026 | 483 | 483 / 0.0260 / 0.813 |
| 336.4 kcmil (26/7) | ACSR | 0.306 | 0.721 | 0.0244 | 530 | 530 / 0.0244 / 0.721 |
| 250 kcmil | AA | 0.410 | 0.567 | 0.0171 | 329 | 329 / **0.0181** / **0.573** |
| 4/0 (6/1) | ACSR | 0.592 | 0.563 | 0.00814 | 340 | 340 / 0.00814 / 0.563 |
| 2/0 | AA | 0.769 | 0.414 | 0.0125 | 230 | 230 / 0.0125 / 0.414 |
| 1/0 | ACSR | 1.12 | 0.398 | 0.00446 | 230 | 230 / 0.00446 / 0.398 |
| 1/0 | AA | 0.970 | 0.368 | 0.0111 | 310 | 310 / 0.0111 / 0.368 |
| #2 | AA | 1.54 | 0.292 | 0.00883 | 156 | 156 / 0.00883 / 0.292 |
| #2 | ACSR | 1.69 | 0.316 | 0.00418 | 180 | 180 / 0.00418 / 0.316 |
| #4 | ACSR | 2.55 | 0.257 | 0.00452 | 140 | 140 / 0.00452 / 0.257 |
| #10 | CU | 5.903 | 0.102 | 0.00331 | 80 | 80 / 0.00331 / 0.102 |
| #12 | CU | 9.375 | 0.081 | 0.00262 | 75 | 75 / 0.00262 / 0.081 |
| #14 | CU | 14.872 | 0.064 | 0.00208 | 20 | 20 / 0.00208 / 0.064 |

Additional Kersting Appendix A values from K02 (book worked examples) and O02:

| Conductor | R (Ω/mi, 50 °C) | GMR (ft) | OD (in) | Source |
|---|---|---|---|---|
| 1/0 Cu, 7-strand (neutral) | 0.607 | 0.01113 | 0.368 (O01/O02) | K02 p. 77; O02 `CU_1/0 Rac=0.607 Runits=mi`, GMRac 0.13356 in |
| #14 Cu neutral strand | 14.87 | 0.00208 | 0.0641 | K02 p. 66 |
| 250 kcmil AA (CN cable phase) | 0.4100 | 0.0171 | 0.567 | K02 p. 66; O02 `CNData.CN_250 Rac=0.41 GMRac=0.20520 in DIAM=0.567` |

13-node overhead configurations (K01): 601 = 556,500 26/7 ACSR phase with 4/0 6/1 ACSR
neutral on spacing 500. 602 = 4/0 6/1 phase with 4/0 6/1 neutral. The pairing of
336,400 26/7 ACSR phase with a 4/0 6/1 ACSR neutral appears in K02's worked example and,
for the 123-node feeder's configuration 1, in comments of the GridLAB-D and OpenDSS
IEEE-123 models (seen in GitHub code search; secondary).

### 2.1 IEEE test-feeder underground cables (K01 Tables 5 and 6)

**Table 5, concentric-neutral 15 kV AA cable (Okonite data).** Columns: diameter over
insulation, diameter over screen, outside diameter (in), Cu 1/3 neutral (No. × AWG),
ampacity in 4-inch duct.

| Phase conductor | Dia. over insulation (in) | Dia. over screen (in) | OD (in) | Neutral | Ampacity in 4" duct (A) |
|---|---|---|---|---|---|
| #2 AA (7x) | 0.78 | 0.85 | 0.98 | 6 × #14 | 135 |
| 1/0 AA (19x) | 0.85 | 0.93 | 1.06 | 6 × #14 | 175 |
| 2/0 AA (19x) | 0.90 | 0.97 | 1.10 | 7 × #14 | 200 |
| 250 kcmil AA (37x) | 1.06 | 1.16 | 1.29 | 13 × #14 | 260 |
| 500 kcmil AA (37x) | 1.29 | 1.39 | 1.56 | 16 × #12 | 385 |
| 1000 kcmil AA (61x) | 1.64 | 1.77 | 1.98 | 20 × #10 | 550 |

**Table 6, tape-shielded 15 kV AA cable** (tape thickness 5 mils): 1/0 AA, diameter over
insulation 0.82 in, diameter over shield 0.88 in, jacket 80 mils, OD 1.06 in, ampacity in
4" duct 165 A.

13-node underground configurations (K01): **606** = 250,000 AA CN, phases A B C N, no
separate neutral, spacing 515 (three cables, 6 in apart). **607** = 1/0 AA TS, phase A
with a separate 1/0 Cu neutral, spacing 520 (1 in apart).

To model a cable, combine Table 5 or 6 with the Table 3 phase-conductor data. OpenDSS
forms (O01): `CNDATA.250_1/3 k=13 DiaStrand=0.064 Rstrand=2.816666667 (Ω/kft) epsR=2.3`
with phase WireData AA_250. `TSData.1/0TS diashield=0.85 tapelayer=0.005 epsR=2.3`, plus
`WireData.TS_5-mil NormAmps=165 DIAM=0.880`. K02 states that Kersting's tape-shield
resistance formula assumes a resistivity of 100 Ω·m at 50 °C. Note that O01's TSData uses
a shield diameter of 0.85 in, while K02 Example 4 uses ds = 0.88 in.

---

## 3. ACSR (ASTM B232, bird code words)

### 3.1 Construction and resistance/GMR (vendor P01; DC cross-check S01)

Units as printed: P01 resistance in Ω/kft, GMR in ft, OD in inches. S01 R_dc is printed
in Ω/mile; I converted it **[C]** (÷ 5.28) to compare with P01. The area columns are
computed **[C]** from P01's printed Al and total in² (kcmil = in² × 1273.24,
mm² = in² × 645.16).

| Code | AWG/kcmil | Strand Al/St (P01) | Al area [C] kcmil / mm² | Total area [C] mm² | OD in (P01) | OD in (S01) | R_dc 20 °C Ω/kft (P01) | R_dc 20 °C Ω/mi (S01) → Ω/kft [C] | R_ac 25 °C Ω/kft (P01) | R_ac 75 °C Ω/kft (P01) | GMR ft (P01) |
|---|---|---|---|---|---|---|---|---|---|---|---|
| Swan | #4 | 6/1 | 41.8 / 21.16 | 24.65 | 0.250 | 0.250 | 0.402 | 2.1273 → 0.4029 | 0.411 | 0.524 | 0.0026 |
| Swanate | #4 | 7/1 | 41.8 / 21.16 | 26.52 | 0.257 | 0.257 | 0.397 | 2.1040 → 0.3985 | 0.407 | 0.529 | 0.0022 |
| Sparrow | #2 | 6/1 | 66.5 / 33.68 | 39.23 | 0.316 | 0.316 | 0.253 | 1.3369 → 0.2532 | 0.259 | 0.337 | 0.0039 |
| Raven | 1/0 | 6/1 | 105.7 / 53.55 | 62.45 | 0.398 | 0.398 | 0.159 | 0.8408 → 0.1592 | 0.163 | 0.218 | 0.0059 |
| Quail | 2/0 | 6/1 | 133.1 / 67.42 | 78.65 | 0.447 | 0.447 | 0.126 | 0.6678 → 0.1265 | 0.129 | 0.177 | 0.0072 |
| Pigeon | 3/0 | 6/1 | 167.7 / 84.97 | 99.16 | 0.502 | 0.502 | 0.100 | 0.5299 → 0.1004 | 0.102 | 0.143 | 0.0086 |
| Penguin | 4/0 | 6/1 | 211.6 / 107.23 | 125.10 | 0.563 | 0.563 | 0.0793 | 0.4199 → 0.0795 | 0.0812 | 0.116 | 0.0101 |
| Waxwing | 266.8 | 18/1 | 266.6 / 135.10 | 142.58 | 0.608 | 0.609 | 0.0642 | 0.3398 → 0.0644 | 0.0656 | 0.0785 | 0.0196 |
| Partridge | 266.8 | 26/7 | 266.7 / 135.16 | 157.23 | 0.642 | 0.642 | 0.0634 | 0.3365 → 0.0637 | 0.0647 | 0.0774 | 0.0215 |
| Merlin | 336.4 | 18/1 | 336.4 / 170.45 | 179.94 | 0.684 | 0.684 | 0.0509 | 0.2693 → 0.0510 | 0.0521 | 0.0623 | 0.0220 |
| Linnet | 336.4 | 26/7 | 336.1 / 170.32 | 198.06 | 0.720 | 0.720 | 0.0503 | 0.2670 → 0.0506 | 0.0514 | 0.0615 | 0.0242 |
| Oriole | 336.4 | 30/7 | 336.4 / 170.45 | 210.26 | 0.741 | 0.741 | 0.0498 | 0.2650 → 0.0502 | 0.0509 | 0.0609 | 0.0253 |
| Chickadee | 397.5 | 18/1 | 397.5 / 201.42 | 212.58 | 0.743 | 0.743 | 0.0431 | 0.2279 → 0.0432 | 0.0441 | 0.0528 | 0.0240 |
| Ibis | 397.5 | 26/7 | 397.3 / 201.29 | 234.00 | 0.783 | 0.783 | 0.0426 | 0.2260 → 0.0428 | 0.0435 | 0.0521 | 0.0263 |
| Pelican | 477 | 18/1 | 477.1 / 241.74 | 255.16 | 0.814 | 0.814 | 0.0359 | 0.1899 → 0.0360 | 0.0368 | 0.0440 | 0.0262 |
| Hawk | 477 | 26/7 | 476.7 / 241.55 | 280.84 | 0.858 | 0.858 | 0.0355 | 0.1883 → 0.0357 | 0.0363 | 0.0434 | 0.0288 |
| Osprey | 556.5 | 18/1 | 556.3 / 281.87 | 297.55 | 0.879 | 0.879 | 0.0308 | 0.1629 → 0.0309 | 0.0317 | 0.0378 | 0.0283 |
| Dove | 556.5 | 26/7 | 556.5 / 282.00 | 327.93 | 0.927 | 0.927 | 0.0304 | 0.1613 → 0.0306 | 0.0312 | 0.0372 | 0.0311 |
| Eagle | 556.5 | 30/7 | – | – | 0.953 | 0.953 | 0.0301 | 0.1602 → 0.0303 | 0.0309 | 0.0369 | 0.0325 |
| Tern | 795 | 45/7 | 794.8 / 402.71 | 430.58 | 1.063 | 1.063 | 0.0216 | 0.1143 → 0.0216 | 0.0226 | 0.0278 | 0.0350 |
| Drake | 795 | 26/7 | 795.4 / 403.03 | 468.58 | 1.108 | 1.108 | 0.0213 | 0.1129 → 0.0214 | 0.0219 | 0.0262 | 0.0372 |

P01 footnote (3): conductivity 61.2 % IACS (minimum lot average) for Al and 8 % IACS for
steel. "AC resistance for single-layer and three-layer designs approximates the effects of
core magnetization." P01 also prints X_L (Ω/kft at 1 ft) and X_C (MΩ·kft at 1 ft). For
example, Linnet 0.0855 / 0.5493, Raven 0.1178 / 0.6421, Drake 0.0756 / 0.4818.

### 3.2 ACSR ampacities, each with its stated conditions

- **P01 (vendor)**: 75 °C conductor, 60 Hz, 25 °C ambient, 2 ft/s crosswind (90°),
  emissivity 0.5, absorptivity 0.5 (standard finish), 30° N, sea level, E-W line, clear
  atmosphere, noon July 1 ("96.0 W/ft² of solar and radiated heat"). Two columns:
  standard finish and E3X coating (ε 0.9 / α 0.2).
- **R01 (RUS 1724E-200 Table D-1)**: 2 ft/s wind. Summer ambient 104 °F (40 °C), winter
  ambient 32 °F (0 °C). Conductor at 120 °F (48.9 °C) **[C]**, 167 °F (75 °C) **[C]**, or
  212 °F (100 °C) **[C]**. Sun and emissivity are not stated in the table.
- **U01 (Ameren DCS 07 00 01 01/03)**: 2 ft/s crosswind, emissivity 0.5 and absorptivity
  0.5 (bare). ACSR conductor at 90 °C normal and 120 °C emergency. Ambient: summer 40 °C,
  spring/fall 10 °C, winter −13 °C, CLPU 0 °C. Solar conditions are not stated. Columns:
  SN, SE, S/F N, S/F E, WN, WE, CLPU.
- **K01**: "Ampacity at 50 °C", conditions otherwise unstated (see §2).

| Code | P01 75 °C std / E3X | R01 summer 120/167/212 °F | R01 winter 120/167/212 °F | U01 SN / SE / S/F N / S/F E / WN / WE / CLPU | K01 |
|---|---|---|---|---|---|
| Swan #4 6/1 | 140 / 150 | – | – | – | – |
| Swanate #4 7/1 | 140 / 150 | – | – | 135/165/173/194/197/214/203 | (#4 ACSR 140) |
| Sparrow #2 | 185 / 200 | – | – | 178/219/229/257/261/282/269 | 180 |
| Raven 1/0 | 240 / 265 | 70 / 195 / 257 | 240 / 292 / 330 | 235/288/302/338/345/372/354 | 230 |
| Quail 2/0 | 275 / 305 | 77 / 223 / 294 | 275 / 335 / 379 | 269/329/346/387/395/426/405 | – |
| Pigeon 3/0 | 315 / 350 | 85 / 255 / 338 | 315 / 384 / 435 | 308/377/396/443/453/488/464 | – |
| Penguin 4/0 | 365 / 400 | 92 / 291 / 386 | 357 / 439 / 497 | 353/432/454/507/520/558/532 | 340 |
| Waxwing 266.8 18/1 | 450 / 500 | 110 / 359 / 478 | 442 / 543 / 616 | 441/556/569/654/651/720/685 | – |
| Partridge 266.8 26/7 | 460 / 510 | 108 / 364 / 484 | 447 / 550 / 624 | 450/568/580/667/664/734/699 | – |
| Merlin 336.4 18/1 | 520 / 580 | 119 / 416 / 554 | 511 / 630 / 715 | 511/645/659/759/754/835/795 (standard conductor table) | – |
| Linnet 336.4 26/7 | 530 / 595 | 117 / 420 / 561 | 517 / 637 / 724 | 520/658/672/774/769/852/811 | 530 |
| Oriole 336.4 30/7 | 535 / 600 | 115 / 423 / 565 | 520 / 642 / 729 | 526/666/680/784/778/862/821 | – |
| Chickadee 397.5 18/1 | 575 / 645 | 120 / 461 / 616 | 544 / 700 / 795 | – | – |
| Ibis 397.5 26/7 | 590 / 660 | 122 / 466 / 624 | 574 / 708 / 806 | 578/733/747/862/856/949/903 | – |
| Pelican 477 18/1 | 645 / 730 | 131 / 516 / 692 | 636 / 786 / 894 | 636/807/822/949/942/1045/995 | – |
| Hawk 477 26/7 | 660 / 745 | 127 / 522 / 701 | 644 / 796 / 906 | 649/824/839/969/961/1067/1016 | – |
| Osprey 556.5 18/1 | 710 / 805 | 135 / 568 / 763 | 700 / 866 / 986 | 701/891/907/1048/1039/1153/1098 | – |
| Dove 556.5 26/7 | 725 / 825 | 129 / 575 / 774 | 709 / 878 / 1000 | 715/910/926/1069/1061/1178/1122 | 730 (556.5 ACSR) |
| Tern 795 45/7 | 870 / 995 | 131 / 709 / 959 | 874 / 1086 / 1240 | 875/1116/1134/1313/1301/1446/1377 | – |
| Drake 795 26/7 | 910 / 1040 | 123 / 718 / 972 | 886 / 1101 / 1257 | 896/1145/1161/1347/1332/1483/1412 | – |

R01 prints Appendix B diameters that agree with P01/S01, except Linnet, which R01 prints
as 0.721 in (P01 and S01: 0.720). R01 B-3 prints Raven 0.398, Penguin 0.563, Hawk 0.858
and Drake 1.108.

---

## 4. AAC (ASTM B231, flower code words), vendor P02 plus K01 and U01

P02 units: Ω/kft, GMR in ft. P02 resistance basis is 61.2 % IACS. Ampacity is at 75 °C
under the same conditions as P01 (25 °C ambient, 2 ft/s, ε = α = 0.5, sun at noon July 1,
30° N). Areas are computed **[C]** from P02's printed in².

| Code | Size | Strand | Class | Area [C] kcmil / mm² | OD in | R_dc 20 °C | R_ac 25 °C | R_ac 75 °C | Amp 75 °C std / E3X | GMR ft | K01 (R50 Ω/mi, OD, GMR ft, A) | U01 SN/SE/S/F N/S/F E/WN/WE/CLPU (AAC at 90 °C N / 100 °C E) |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| Iris | #2 | 7 | A, AA | 66.5 / 33.68 | 0.292 | 0.259 | 0.264 | 0.316 | 185 / 200 | 0.0088 | #2 AA: 1.54, 0.292, 0.00883, 156 | – |
| Poppy | 1/0 | 7 | A, AA | 105.6 / 53.48 | 0.368 | 0.163 | 0.166 | 0.199 | 250 / 270 | 0.0111 | 1/0 AA: 0.970, 0.368, 0.0111, 310 | – |
| Aster | 2/0 | 7 | A, AA | 133.1 / 67.42 | 0.414 | 0.129 | 0.132 | 0.158 | 285 / 315 | 0.0125 | 2/0 AA: 0.769, 0.414, 0.0125, 230 | – |
| Phlox | 3/0 | 7 | A, AA | 167.7 / 84.97 | 0.464 | 0.102 | 0.104 | 0.125 | 330 / 365 | 0.0140 | – | – |
| Oxlip | 4/0 | 7 | A, AA | 211.7 / 107.29 | 0.522 | 0.0811 | 0.0828 | 0.0992 | 385 / 425 | 0.0158 | – | – |
| (250 AA) | 250 | 37 (K01 Table 5) | – | – | – | – | – | – | – | – | 250 AA: 0.410, 0.567, 0.0171, 329 | – |
| Tulip | 336.4 | 19 | A | 336.6 / 170.58 | 0.666 | 0.0512 | 0.0525 | 0.0628 | 515 / 575 | 0.0210 | – | – |
| Canna | 397.5 | 19 | A, AA | 397.3 / 201.29 | 0.723 | 0.0434 | 0.0444 | 0.0532 | 570 / 640 | 0.0228 | – | – |
| Cosmos | 477 | 19 | AA | 476.7 / 241.55 | 0.792 | 0.0361 | 0.0371 | 0.0444 | 640 / 720 | 0.0250 | – | 629/692/813/859/931/967/911 |
| Syringa | 477 | 37 | A | 476.7 / 241.55 | 0.794 | 0.0363 | 0.0373 | 0.0445 | 640 / 720 | 0.0254 | – | – |
| Hyacinth | 500 | 37 | A | 499.6 / 253.16 | 0.813 | 0.0346 | 0.0356 | 0.0425 | 660 / 740 | 0.0260 | 500 AA: 0.206, 0.813, 0.026, 483 | – |
| Dahlia | 556.5 | 19 | AA | 556.3 / 281.87 | 0.856 | 0.0310 | 0.0319 | 0.0381 | 705 / 795 | 0.0270 | – | 693/763/896/947/1026/1067/1004 (standard conductor) |
| Arbutus | 795 | 37 | AA | 795.1 / 402.90 | 1.026 | 0.0218 | 0.0226 | 0.0270 | 880 / 1000 | 0.0328 | – | 867/956/1122/1188/1287/1338/1260 |
| Camellia | 1000 | 61 | A | 999.4 / 506.39 | 1.152 | 0.0174 | 0.0183 | 0.0217 | 1010 / 1160 | 0.0371 | 1000 AA: 0.105, 1.15, 0.0368, 698 | – |

## 5. AAAC 6201 (ASTM B399, city code words), vendor P03 plus U01

P03 sizes AAAC to the ACSR diameter. Basis 52.5 % IACS. Ampacity at 75 °C under the
P01 conditions.

| Code | kcmil | Equiv. ACSR | Strand | OD in | R_dc 20 °C Ω/kft | R_ac 25 °C | R_ac 75 °C | Amp std / E3X | GMR ft | U01 SN/SE/S/F N/S/F E/WN/WE/CLPU (90 °C N / 100 °C E) |
|---|---|---|---|---|---|---|---|---|---|---|
| Ames | 77.5 | #2 Sparrow | 7 | 0.316 | 0.258 | 0.263 | 0.308 | 190 / 205 | 0.0095 | – |
| Azusa | 123.3 | 1/0 Raven | 7 | 0.398 | 0.162 | 0.165 | 0.193 | 255 / 280 | 0.0120 | 252/276/323/341/369/383/361 |
| Anaheim | 155.4 | 2/0 Quail | 7 | 0.447 | 0.129 | 0.131 | 0.153 | 295 / 325 | 0.0135 | – |
| Amherst | 195.7 | 3/0 Pigeon | 7 | 0.502 | 0.102 | 0.104 | 0.122 | 345 / 380 | 0.0152 | 337/370/433/458/495/515/485 |
| Alliance | 246.9 | 4/0 Penguin | 7 | 0.563 | 0.0810 | 0.0825 | 0.0966 | 395 / 440 | 0.0170 | 390/428/502/530/574/597/562 |
| Butte | 312.8 | 266.8 Partridge | 19 | 0.642 | 0.0642 | 0.0655 | 0.0766 | 460 / 515 | 0.0203 | – |
| Canton | 394.5 | 336.4 Linnet | 19 | 0.720 | 0.0509 | 0.0520 | 0.0608 | 535 / 595 | 0.0227 | 526/579/678/718/777/808/761 (U01 prints "394.9 kcmil") |
| Darien | 559.5 | 477 Hawk | 19 | 0.858 | 0.0359 | 0.0368 | 0.0430 | 665 / 750 | 0.0271 | – |
| Greeley | 927.2 | 795 Drake | 37 | 1.108 | 0.0217 | 0.0226 | 0.0263 | 905 / 1040 | 0.0354 | – |

---

## 6. Discrepancies and notes

1. **Kersting R is an AC value at 50 °C, and for single-layer ACSR it is well above the
   vendor value.** Interpolating P01/P02 linearly between R_ac at 25 °C and at 75 °C gives
   the following 50 °C values **[C]** (Ω/mi = mean × 5.28). The Kersting/K01 value and the
   difference follow in brackets.
   - AAC: Iris 1.531 (1.54, +0.6 %), Poppy 0.964 (0.970, +0.7 %), Aster 0.766 (0.769,
     +0.4 %), Hyacinth 0.206 (0.206, −0.1 %), Camellia 0.1056 (0.105, −0.6 %). The two
     sources agree.
   - Two-layer ACSR: Linnet 0.298 (0.306, +2.7 %), Dove 0.181 (0.1859, +2.9 %).
   - Single-layer 6/1 ACSR: Sparrow 1.573 (1.69, +7.4 %), Raven 1.006 (1.12, +11.3 %),
     Penguin 0.521 (0.592, +13.7 %), #4 (vs Swanate) 2.471 (2.55, +3.2 %).

   The single-layer gap fits the older reference-book practice of tabulating ACSR
   resistance at a high current (steel-core magnetization). K01 states only "60 Hz
   resistance at 50 °C". Keep the K01 numbers for IEEE-feeder and OpenDSS parity, and
   label their basis.
2. **GMR of single-layer ACSR differs sharply between K01 and P01.** Raven: 0.00446 (K01)
   vs 0.0059 ft (P01). Penguin: 0.00814 vs 0.0101. Sparrow: 0.00418 vs 0.0039. #4: 0.00452
   vs 0.0026 (Swan) or 0.0022 (Swanate). Within K01, the #4 GMR is larger than the #2
   GMR, which is implausible for the same construction; O03 shows the same anomaly
   (ACSR4 0.00452, ACSR2 0.00504, ACSR1/0 0.00446). For two-layer ACSR the sources agree:
   Linnet 0.0244 vs 0.0242, Dove 0.0313 vs 0.0311. AAC GMRs agree exactly (0.00883/0.0088,
   0.0111, 0.0125).
3. **K01's #4 ACSR has OD 0.257 in, which is Swanate (7/1), not Swan (6/1, 0.250 in)**
   per P01/S01. The code-name mapping for K01 #4 is therefore uncertain.
4. **OpenDSS IEEE files (O01) vs K01.** ACSR 556.5 GMR is 0.37320 in (0.0311 ft **[C]**)
   vs K01's 0.0313 ft. AA_250 is DIAM 0.573 in and GMR 0.2172 in (0.0181 ft **[C]**)
   vs K01's 0.567 in and 0.0171 ft. However, O02 `CNData.CN_250` and K02 use
   0.567 in and 0.0171 ft, so OpenDSS is internally inconsistent here. The O01 field is
   named `Rdc`, but it holds the 50 °C AC value from K01 (for example
   0.057954545 Ω/kft × 5.28 = 0.306 **[C]**). It is not a DC resistance at 20 °C.
5. **Southwire vs Prysmian DC resistance.** S01 is about 0.3–0.7 % higher than P01 for
   the same construction, for example Linnet 0.0506 **[C]** vs 0.0503 Ω/kft. Neither
   source explains the difference; P01 states 61.2 % IACS and S01's spec page states
   "61.2% conductivity" too, so the cause is probably a different stranding-increment
   assumption. Diameters agree to 0.001 in, except Waxwing (0.608 in P01, 0.609 in S01).
6. **Ampacity bases are not interchangeable.** P01 uses 75 °C, 25 °C ambient, 2 ft/s
   and full sun. R01 summer uses 40 °C ambient. U01 uses 90/120 °C conductor and 40 °C
   summer ambient. K01's "50 °C" basis is undocumented. For example, Linnet reads
   530 (P01), 420 (R01 summer at 75 °C), 517 (R01 winter at 75 °C), 520 (U01 summer
   normal at 90 °C) and 530 (K01). R01's 120 °F summer column (Raven 70 A) shows how
   little margin is left when the conductor limit is near a 104 °F ambient. Store each
   rating with its own condition tuple.
7. **Catalogs reproduce standard constructions.** The ASTM B231/B232/B399 standards are
   paywalled and I did not read them. Construction data (stranding, strand diameter,
   area, OD) agree across P01, S01, R01 and U01, which supports treating them as the
   ASTM constructions. Electrical values (R_ac, GMR, ampacity) are vendor-computed.
8. **O03 (OpenDSS WireData.txt) has unknown provenance and mixed constructions.** Its
   "ACSR336" row (GMR 0.0255 ft, DIAM 0.741 in) matches Oriole 30/7, not Linnet 26/7,
   while its RAC of 0.306 Ω/mi is K01's Linnet value. "ACSR556" (DIAM 0.953, GMR 0.0328)
   matches Eagle 30/7, but its RAC of 0.1859 is K01's Dove value. "ACSR266" has GMR
   0.00684 ft and RAC 0.552 Ω/mi, which is inconsistent with a 266.8 kcmil conductor.
   Do not use it as a primary source.
9. The **EPRI ckt5/ckt24 and IEEE 8500-node WireData files** (same repository) carry
   utility-GIS-derived ratings and impedances with ad-hoc edits ("!Changed GMR") and
   inconsistent radii. I left them out of the tables.

## 7. Typical US distribution use (from the sources read)

- **IEEE test feeders (K01):** the 4.16 kV 13-node feeder uses 556.5 26/7 ACSR
  (Dove-size) for config 601 and 4/0 6/1 (Penguin) for config 602. K01 Table 3 also
  lists 1/0, #2 and #4 ACSR and AA sizes for the other feeders, but it does not say
  which feeder uses which. The 123-node feeder uses 336.4 26/7 (Linnet) with a 4/0 6/1
  neutral (secondary, see §2). The 37-node feeder (4.8 kV) is all underground. The
  13-node feeder's underground sections are 250 kcmil AA CN (three-phase) and 1/0 AA TS
  with a 1/0 Cu neutral (single-phase).
- **Ameren (U01):** its standard bare primary for overhead feeders up to 15 kV and for
  34/69 kV subtransmission is 1/0 AAAC Azusa, 336.4 18/1 ACSR Merlin, 556.5 AAC Dahlia,
  954 45/7 ACSR Rail and 1272 45/7 ACSR Bittern. Raven, Quail, Pigeon, Penguin,
  Partridge, Linnet, Hawk, Dove, Drake and the AAC Cosmos/Arbutus are listed as
  non-standard (existing plant).
- **RUS (R01 Table 9-1)** recommends minimum transmission sizes of 1/0 ACSR at 34.5 kV,
  2/0 at 46 kV and 3/0 at 69 kV.
- P01 describes ACSR as "extensively used for overhead distribution and transmission";
  S01 describes ACSR as used for overhead transmission and distribution.

## 8. Gaps

- I did not obtain Kersting's book Appendix A directly. K01 Table 3 and K02 cover only
  the IEEE-feeder subset, with no AAC 336.4/477/795 and no ACSR 2/0, 3/0, 266.8, 397.5,
  477 or 795 at the 50 °C basis.
- I found no fetched US source giving R_ac at 50 °C or a GMR for ACSR 2/0, 3/0, 266.8,
  397.5, 477 or 795 other than P01's 25/75 °C values.
- No IEEE 738 standard text was read. The conditions quoted are vendor (P01–P03) and
  utility (U01) statements.
- RUS distribution bulletins with electrical constants (for example the old REA Bulletin
  62-5 cited in R01) were not fetched.
- Southwire's current pages give DC resistance only. I could not retrieve the Southwire
  AAC/AAAC spec pages with data.
