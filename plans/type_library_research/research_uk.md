# GB distribution conductor and cable reference data (LV, 11 kV, 33 kV; 50 Hz)

Compiled 2026-12-21. Every number below was transcribed from a document fetched and read
during this session (PDFs downloaded and converted with `pdftotext -layout`). Values that I
computed rather than read are marked **[computed]** with the formula. Where a source has an
internal inconsistency or apparent typo, it is transcribed as printed and flagged in the
Discrepancies section.

Source keys used in the tables: `ENWL-CP203`, `ENWL-CP204`, `NPG-011`, `NPG-013`, etc. (see §1).

---

## 1. Sources

| Key | Citation | URL | Kind | Accessed | What it provided |
|---|---|---|---|---|---|
| ENWL-CP203 | Electricity North West Ltd, *Code of Practice 203, Current Ratings – Underground Cables*, Issue 7, May 2023 (88 pp.) | https://www.enwl.co.uk/api/SecureDownload/Download?id=112381 (listed on the G81 "Planning and design" page as "CP203 I7 - Cable Ratings") | DNO | 2026-12-21 | Continuous, cyclic, distribution and grouped ratings for LV Waveform CNE, CONSAC, PILC, LV services, 11 kV triplex/PICAS/polymeric, 33 kV paper/XLPE; stated ground temperature, g, depth, air temperature, cyclic load cycle; P17 distribution-rating definition |
| ENWL-CP204 | Electricity North West Ltd, *Code of Practice 204, Network Component Impedance Data*, Issue 4, May 2023 (76 pp.) | https://www.enwl.co.uk/api/SecureDownload/Download?id=108813 | DNO | 2026-12-21 | Per-km R1, X1, R0, X0, susceptance at 20 °C for LV/11 kV/33 kV cables, and bare/covered/ABC overhead lines at ENA national standard spacings (TS 43-10, 43-20, 43-30, 43-13, 43-121/122) |
| ENWL-EPD283 | Electricity North West Ltd, *EPD 283 Low Voltage Network Design Manual*, Issue 6, June 2026 (379 pp.) | https://www.enwl.co.uk/api/SecureDownload/Download?id=111787 | DNO | 2026-12-21 | Earth-fault loop impedance per km for LV mains; preferred fuse per cable size; standard LV sizes; confirms OHL ratings live in ENWL CP206 (not published) |
| ENWL-EPD282 | Electricity North West Ltd, *EPD 282 Distribution System Design – HV Network*, Issue 11, Feb 2026 | https://www.enwl.co.uk/globalassets/get-connected/cic/icpsidnos/g81-policy/policy-library-documents/design-and-planning/epd282-i11.pdf | DNO | 2026-12-21 | HV standard cable sizes (300 mm² Al triplex default; 95 mm² Al exceptions; 400 mm² Al tails) |
| ENWL-ES281-1 | Electricity North West Ltd, *ES281 Part 1 – Design and Planning Specification for New LV Installations for Housing Developments*, Issue 5 (Dec 2025) | https://www.enwl.co.uk/api/SecureDownload/Download?id=103485 | DNO | 2026-12-21 | Max continuous ratings for 95/300 mm² 11 kV Al triplex and 95/185/300 mm² Waveform CNE (identical to CP203); 300 mm² SAC minimum for new LV distributors |
| ENWL-ES400C3 | Electricity North West Ltd, *Electricity Specification 400C3, Wood Pole Overhead Line Conductors (up to and including 132 kV)*, Issue 9, Sept 2021 | https://www.enwl.co.uk/globalassets/get-connected/cic/icpsidnos/g81-policy/policy-library-documents/overhead-lines/es400-c3-woodpole-overhead-line-conductors-i9.pdf | DNO | 2026-12-21 | Approved conductor list with code names and stranding (HDCu, AAAC, ACSR, HDAl, ABC, CCC) |
| ENWL-ES400C4 | Electricity North West Ltd, *ES400C4 Steel Tower Overhead Line Conductors (33 kV and 132 kV)*, Issue 7, April 2025 | https://www.enwl.co.uk/api/SecureDownload/Download?id=96817 | DNO | 2026-12-21 | 33/132 kV tower conductor list with stranding |
| ENWL-ES400O3 | Electricity North West Ltd, *ES400O3 Bare-Wire Overhead Lines on Wood Poles for 11/6.6 and 33 kV: Design and Construction*, Issue 3, Jan 2022 | https://www.enwl.co.uk/globalassets/get-connected/cic/icpsidnos/g81-policy/policy-library-documents/overhead-lines/es400-o3---bare-wire-overhead-lines-on-wood-poles-for-11--6.6-and-33kv-design-and-construction.pdf | DNO | 2026-12-21 | Permitted conductors per voltage; conductor area, overall diameter, mass, modulus, expansion coefficient, breaking strength (sag-tension tables) |
| ENWL-ES400C11 | Electricity North West Ltd, *ES400 C11 Low Voltage Mains Cables*, Issue 10, May 2026 | https://enwl.co.uk/globalassets/get-connected/cic/icpsidnos/g81-policy/policy-library-documents/cables/es400-c11-lv-mains-cables.pdf | DNO | 2026-12-21 | Approved LV mains: 3c/4c Waveform 95/185/300 mm² to BS 7870-3.40; data-sheet rating conditions (no numbers) |
| NPG-011 | Northern Powergrid, *IMP/001/011 Code of Practice for Overhead Line Ratings and Parameters*, Version 5.0, Jan 2024 (60 pp.) | https://www.northernpowergrid.com/sites/default/files/assets/IMP001011.pdf | DNO | 2026-12-21 | P27-based seasonal Generic Static Ratings (0 % and 3 % excursion) at 50/65/75 °C for LV open wire, ABC, 11 kV and 33 kV Cu/ACSR/AAAC/CC; weather assumptions; R_dc, R_ac, X, B; GMR/r ratios; resistivity and α |
| NPG-011v4 | Northern Powergrid, *IMP/001/011*, Version 4.0, Dec 2017 | https://www.northernpowergrid.com/sites/default/files/assets/1995.pdf | DNO | 2026-12-21 | Superseded version (downloaded; not used for values) |
| NPG-013 | Northern Powergrid, *IMP/001/013 Code of Practice for Underground Cable Ratings and Parameters*, Version 4.1, June 2021 (62 pp.) | https://www.northernpowergrid.com/sites/default/files/assets/IMP001013.pdf | DNO | 2026-12-21 | Continuous/cyclic/emergency ratings laid direct and ducted (LV, 11, 20, 33 kV); standard rating conditions; R_dc, R_ac, X, C, B, R0, X0 per km |
| NPG-911 | Northern Powergrid, *IMP/001/911 Code of Practice for the Economic Development of the LV System*, Version 7.0, May 2024 | https://www.northernpowergrid.com/sites/default/files/assets/IMP001911.pdf | DNO | 2026-12-21 | Standard LV mains/ABC/service sizes |
| NPG-912 | Northern Powergrid, *IMP/001/912 Code of Practice for the Economic Development of the HV System*, Version 5.0, May 2024 | https://www.northernpowergrid.com/sites/default/files/assets/IMP001912.pdf | DNO | 2026-12-21 | Standard HV conductor/cable sizes with ratings |
| EATL-ISR | EA Technology for UK Power Networks (NIA), *Statistical Ratings for Overhead Lines – Dissemination* (slides) and *Improved Statistical Ratings for Distribution Overhead Lines (Phase 2) Final Report*, T7919 Issue 1 | https://d1oyzg0jo3ox9g.cloudfront.net/app/uploads/2023/10/Statistical-Ratings-for-Overhead-Lines-Dissemination.pdf ; https://d1oyzg0jo3ox9g.cloudfront.net/app/uploads/2023/10/Final-Report-Issue-1-1.pdf | ENA-related project report | 2026-12-21 | ER P27 reference weather parameters and season months; context that P27 exceedance is understated |
| CAL | Caledonian Cables, *Aluminium Conductor Cables* catalogue (AAC/AAAC/ACSR to BS 215, BS 3242, BS EN 50182) | https://www.caledonian-cables.com/files/download/al/Aluminium%20Conductor%20Cables.pdf | vendor | 2026-12-21 | Stranding, area, diameter, mass, breaking load, R_dc@20 °C for AAAC tree names and ACSR animal names (ratings NOT UK-applicable, see notes) |
| ELAND | Eland Cables, *Power Networks Cables: Technical specifications, medium voltage cables for power networks and contestable connections*, 2nd ed. (brochure, 2017) | https://elandcables.com/media/1460377/power_network_brochure_update_2017.pdf | vendor | 2026-12-21 | DNO-specific 11 kV triplex data sheets (R, X, C, ratings without stated conditions) |

### Sources attempted but not readable

| Source | Result |
|---|---|
| NGED (ex-WPD) ST:SD8A/3 overhead line ratings, ST:SD8B LV cable ratings, EE SPEC 74 (nationalgrid.co.uk/downloads/3770, 3785, 3788, 3793, 3799, 3841, 89596; commercial.nationalgrid.co.uk/downloads-view-reciteme/98716, 47593) | Cloudflare bot challenge on every URL (curl and WebFetch). Not bypassed. Scribd copy of SD8A/3 returned no table text. |
| SP Energy Networks ESDD-02-007 (Equipment Ratings), ESDD-02-012, OHL-03-099 | HTTP 403 (Akamai "Access Denied"). |
| ENWL CP206 *Current Ratings for Overhead Line Conductors* | Cited by EPD283 but not listed on the ENWL G81 pages; not found. |
| ENWL superseded issues (EPD283 I5, ES281 Pt 1 I4, Pt 4 I3, CP410 I8, EPD279 I12) at `globalassets/...` paths | HTTP 404 (superseded). Current issues obtained via `api/SecureDownload` instead. |
| UKPN EDS/ECS standards | No public copy found. |
| ENA ER P27, ACE 104, TS 43-8/30/40, ER P17 | Paywalled; not fetched. Values from P27 appear only as reproduced in NPG-011. |
| core.ac.uk WPD reports; Newcastle thesis (Davison 2017); Eland AAAC data sheet (media/38187) | 403 / redirect to catalogue / 404. |
| ENWL LVNS OpenDSS network models | Not located as a direct download in the time available. |

---

## 2. Rating conditions (read these before using any ampacity)

### 2.1 Overhead lines – NPG-011 §3.3 (P27 basis)

- Ratings based on ENA ER P27 and ACE Report 104; probabilistic, "equivalent to about 6 minutes per year" exceedance.
- Weather (NPG-011 Table 1): wind 0.5 m/s; solar radiation nil; ambient winter (Nov, Dec, Jan, Feb) 2 °C, spring (Mar, Apr) 9 °C, summer (May, Jun, Jul, Aug) 20 °C, autumn (Sep, Oct) 9 °C.
- 0 % excursion time: single-circuit radial and HV open-ring circuits. 3 % excursion: multi-circuit EHV/132 kV (with 0.96 derating for intensive urban networks).
- Design temperature 50, 65 or 75 °C depends on construction specification and era (NPG-011 Table 2). New build: 75 °C except 50 mm² bare or covered at 11/20 kV, which is 50 °C (NPG-011 §3.3.4.3).
- ABC "do not have seasonal ratings" (NPG-011 footnote 48).
- EATL-ISR gives the same P27 reference weather: wind 0.5 m/s, wind angle 12.0°, solar 0, ambient winter 2 °C, "normal" 9 °C, summer 20 °C; old seasons Winter Dec/Jan/Feb, "Normal" Mar/Apr/Sep/Oct/Nov, Summer May/Jun/Jul/Aug. Note the month split differs from NPG-011 (see §6).

### 2.2 Cables – ENWL-CP203

- Modern cables: ratings from standards / manufacturer data, generally at g = 1.2 K·m/W, Tg = 15 °C, air 25 °C (CP203 §4, App. B1). ENWL also gives g = 0.9 K·m/W where available, "more representative" of its area.
- LV 3-phase mains (CP203 §4.2): CRATER ratings at winter ground temperature 10 °C and g = 0.9 K·m/W; continuous and cyclic, laid direct and single-way duct, thermally independent; cyclic load cycle 8 h at 1.0 pu and 16 h at 0.75 pu; grouped cyclic for 2, 3, 4 cables (laid direct at 150 mm spacing; touching ducts). A second set at Tg = 15 °C, g = 1.2 from manufacturers' data.
- 11/33 kV cyclic: type A loading (8 h ON, 16 h OFF); laid-direct cyclic factors 1.09 (≤ 0.06 in² / 35 mm²) and 1.13 (0.10 in²/70 mm² to 1.00 in²/630 mm²) (CP203 §5.1).
- Distribution rating (ER P17, 1976) as quoted in CP203 §5.2: max conductor 65 °C; depth 0.6–3.0 m; ground 10 °C; air 10 °C; g = 0.9; no grouping; up to 5-day limited cyclic; winter peak; two-feeder open ring (50 % loading).
- Single-core ratings for solidly bonded installations; "duct" means one cable per duct.
- 33 kV paper cable tables: "directly buried cables (0.8 m depth)" (CP203 Tables 26–28 source notes).

### 2.3 Cables – NPG-013 Table 3 and Table 2

- Ambient air 25 °C; ambient soil 15 °C; soil g = 1.2 °C·m/W; depth to centre of cable or trefoil group 0.5 m (LV) and 0.8 m (HV, EHV, 132 kV). Max conductor temperature: XLPE 90 °C; concentric/split-concentric service cable 70 °C; PILC/PICAS belted/solid 65 °C (layout garbled in text extraction; assignment as read).
- Multipliers: continuous 1.0; cyclic 1.14 (8 h at 1.14 after 16 h at ≤ 0.6); emergency 1.21 (3 h at 1.21 after 21 h at ≤ 0.8).

---

## 3. Overhead line conductors

### 3.1 Construction and physical data

| Code | Type / standard | Stranding | Area (mm²) | Diameter (mm) | Mass (kg/m) | Other | Source |
|---|---|---|---|---|---|---|---|
| HDCu 38 mm² ("0.06 in²") | HDCu, BS 7884 | 7/2.65 | 38 | 7.92 | 0.344 | E = 12660 kg/mm², α_lin 0.000017/°C, RBS 1605 kgf | ENWL-ES400C3 (stranding); ENWL-ES400O3 Table 4 |
| HDCu 70 mm² ("0.1 in²") | HDCu, BS 7884 | 7/3.55 | 70 | 10.65 | 0.621 | RBS 2741 kgf | ES400C3; ES400O3 |
| HDCu 100 mm² ("0.15 in²") | HDCu, BS 7884 | 7/4.3 | 101.5 | 12.9 | 0.9112 | RBS 3838 kgf | ES400C3; ES400O3 |
| HDCu 16 / 32 mm² | HDCu, BS 7884 (repair only) | 3/2.65 ; 3/3.75 | 16 ; 32 | — | — | — | ES400C3 App. B1 |
| Almond | AAAC, BS EN 50182 | 7/2.34 | 30.1 (CAL) | 7.02 (CAL) | — | R_dc 1.0926 Ω/km (CAL) | ES400C3 (stranding); CAL |
| Hazel | AAAC, BS EN 50182 | 7/3.3 | 59.87 | 9.9 | 0.1666 | E 6016.3 kg/mm², α_lin 0.000023, RBS 1713 kgf; CAL: R_dc 0.5494 Ω/km, 163.4 kg/km, 17.66 kN | ES400C3; ES400O3 Table 4a; CAL |
| Oak | AAAC, BS EN 50182 | 7/4.65 | 118.8 | 13.95 | 0.33 | RBS 3395.7 kgf; CAL: R_dc 0.2767 Ω/km, 35.07 kN | ES400C3; ES400O3; CAL |
| Ash | AAAC, BS EN 50182 | 19/3.48 | 180.7 | 17.4 | 0.508 | RBS 5164 kgf; CAL: R_dc 0.183 Ω/km, 53.31 kN | ES400C3; ES400O3; CAL |
| Elm | AAAC, BS EN 50182 | 19/3.76 | 211 (CAL) | 18.8 (CAL) | — | CAL: R_dc 0.1568 Ω/km | ES400C3; CAL |
| Poplar | AAAC, BS EN 50182 | 37/2.87 | 239.4 | 20.09 | 0.681 | RBS 6841 kgf; CAL: R_dc 0.1387 Ω/km | ES400C3; ES400O3; CAL |
| Upas | AAAC, BS EN 50182 | 37/3.53 | 362.1 (CAL) | 24.71 (CAL) | — | CAL: R_dc 0.0917 Ω/km | ES400C3; ES400C4; CAL |
| Rubus | AAAC, BS EN 50182 | 61/3.50 | — | — | — | 33/132 kV tower | ES400C4 |
| Gopher | ACSR, BS 215-2 | 6/2.36 + 1/2.36 | 26.24 Al / 30.62 total | 7.08 | 0.106 | R_dc 1.093 Ω/km | CAL (BS 215-2 table) |
| Ferret | ACSR, BS 215-2 | 6/3.00 + 1/3.00 | 42.41 / 49.48 | 9.0 | 0.172 | R_dc 0.6766 Ω/km | CAL |
| Rabbit | ACSR, BS 215-2 | 6/3.35 + 1/3.35 | 52.88 / 61.7 | 10.05 | 0.214 | R_dc 0.5426 Ω/km | CAL |
| Mink | ACSR, BS 215-2 | 6/3.66 + 1/3.66 | 63.18 / 73.71 | 10.98 | 0.255 | R_dc 0.4545 Ω/km | CAL |
| Racoon | ACSR, BS EN 50182 | 6/4.10 + 1/4.10 | — | — | — | refurbishment only | ES400C3 App. B3 |
| Dog | ACSR, BS EN 50182 | 6/4.72 + 7/1.57 | 105 / 118.5 (CAL) | 14.15 (CAL) | 0.394 (CAL) | R_dc 0.2733 Ω/km (CAL) | ES400C3; CAL |
| Wolf | ACSR | 30/2.59 + 7/2.59 | 158.1 / 194.9 (CAL) | 18.13 (CAL) | — | R_dc 0.1828 Ω/km (CAL) | ES400C3; CAL |
| Dingo | ACSR | 18/3.35 + 1/3.35 | — | — | — | — | ES400C3 |
| Caracal | ACSR | 18/3.61 + 1/3.61 | — | — | — | — | ES400C3 |
| Lynx | ACSR | 30/2.79 + 7/2.79 | — | — | — | — | ES400C3, ES400C4 |
| Horse | ACSR | 12/2.79 + 7/2.79 | — | — | — | earth wire only at ENWL | ES400C4 |
| Ant / Wasp | HDAl, BS EN 50182 | 7/3.10 ; 7/4.39 | 50 ; 100 | — | — | refurbishment only | ES400C3 App. B4 |
| ABC 2×35 … 5×95 | ENA TS 43-13 | — | 35, 95 | — | — | — | ES400C3 App. A3 |
| CCC 50/120/185 | Compacted covered AAAC, SS4241463 ed. 4 | — | 50, 120, 185 | — | — | — | ES400C3 App. A4 |

GMR: no source gave GMR directly. NPG-011 Table 49 gives GMR as a fraction of conductor radius r: all-Al or all-Cu 7 strands 0.726r, 19 strands 0.758r, 37 strands 0.768r, 61 strands 0.772r, 91 0.774r, 127 and 169 0.776r, solid 0.779r; ACSR 6 Al strands 0.768r, 12 0.859r, 18 0.776r, 26 0.809r, 30 0.826r, 54 0.810r. Example **[computed]**: Hazel GMR = 0.726 × 9.9/2 = 3.59 mm.

Material constants (NPG-011 Table 48): resistivity Ω·mm²/km and α20 per °C: HD copper 17.71, 0.00381; cadmium copper 21.769, 0.00310; HD aluminium 32.5, 0.00403; aluminium alloy 32.5, 0.00360; galvanized steel 192, 0.00540; aluminium-clad steel 84.8, 0.00510. NPG-011 states skin effect was neglected; its R_ac at design temperature = R_dc20·[1 + α20(t − 20)].

### 3.2 Sequence impedance per km at 20 °C (ENWL-CP204)

R1 is DC at 20 °C from the conductor standard; X1 is calculated. Earth resistivity 100 Ω·m for R0/X0. Susceptance in µS/km.

**11 kV / 6.6 kV bare 3-phase lines, ENA TS 43-10 spacing (d_ab 1.05 m, d_bc 0.95 m, d_ac 2.00 m; values calculated at 1.0 m mean) – CP204 §5.5**

| Conductor | R1 | X1 | R0 | X0 | B (µS/km) |
|---|---|---|---|---|---|
| HDCu 16 mm² | 1.082 | 0.405 | 1.231 | 1.650 | 2.86 |
| HDCu 32 mm² | 0.541 | 0.383 | 0.689 | 1.628 | 3.04 |
| HDCu 38 mm² (via 0.06 in²) | 0.466 | 0.382 | 0.614 | 1.627 | 3.07 |
| HDCu 70 mm² | 0.259 | 0.364 | 0.407 | 1.608 | 3.19 |
| HDCu 100 mm² | 0.176 | 0.352 | 0.324 | 1.596 | 3.31 |
| HDCu 0.025 in² (stranded) | 1.087 | 0.405 | 1.235 | 1.650 | 2.86 |
| HDCu 0.04 in² | 0.705 | 0.395 | 0.853 | 1.640 | 2.92 |
| HDCu 0.05 in² | 0.543 | 0.383 | 0.691 | 1.628 | 3.04 |
| HDCu 0.058 in² ("0.06") | 0.466 | 0.382 | 0.614 | 1.627 | 3.03 |
| HDCu 0.10 in² | 0.273 | 0.365 | 0.421 | 1.610 | 3.18 |
| Almond 25 | 1.093 | 0.390 | 1.241 | 1.635 | 2.97 |
| Hazel 50 | 0.550 | 0.368 | 0.698 | 1.613 | 3.15 |
| Oak 100 | 0.277 | 0.347 | 0.425 | 1.591 | 3.36 |
| Ash 150 | 0.183 | 0.330 | 0.331 | 1.575 | 3.51 |
| Poplar 200 | 0.139 | 0.321 | 0.287 | 1.566 | 3.61 |
| Ant 50 (HDAl) | 0.542 | 0.372 | 0.690 | 1.617 | 3.11 |
| Wasp 100 (HDAl) | 0.270 | 0.350 | 0.418 | 1.595 | 3.32 |
| Gopher 25 | 1.093 | 0.386 | 1.241 | 1.630 | 2.97 |
| Rabbit 50 | 0.543 | 0.364 | 0.691 | 1.608 | 3.16 |
| Horse 70 | 0.393 | 0.343 | 0.541 | 1.588 | 3.36 |
| Dog 100 | 0.273 | 0.342 | 0.421 | 1.587 | 3.37 |
| Dingo 150 | 0.182 | 0.327 | 0.330 | 1.571 | 3.48 |
| Caracal 175 | 0.156 | 0.322 | 0.304 | 1.567 | 3.53 |
| Lynx 175 | 0.158 | 0.317 | 0.306 | 1.562 | 3.59 |

**33 kV wood-pole single circuit, ENA TS 43-20 spacing (d_ab 1.2 m, d_bc 1.2 m, d_ac 2.4 m) – CP204 §5.4**

| Conductor | R1 | X1 | R0 | X0 | B (µS/km) |
|---|---|---|---|---|---|
| HDCu 16 | 1.082 | 0.405 | 1.231 | 1.627 | 2.78 |
| HDCu 32 | 0.541 | 0.383 | 0.689 | 1.605 | 2.94 |
| HDCu 100 | 0.176 | 0.354 | 0.324 | 1.576 | 3.20 |
| Almond 25 | 1.093 | 0.390 | 1.241 | 1.612 | 2.88 |
| Hazel 50 | 0.550 | 0.368 | 0.698 | 1.590 | 3.05 |
| Oak 100 | 0.277 | 0.347 | 0.425 | 1.568 | 3.24 |
| Ash 150 | 0.183 | 0.333 | 0.331 | 1.555 | 3.38 |
| Elm 175 | 0.157 | 0.328 | 0.305 | 1.550 | 3.43 |
| Poplar 200 | 0.139 | 0.320 | 0.287 | 1.542 | 3.48 |
| Upas 300 | 0.092 | 0.307 | 0.240 | 1.529 | 3.63 |
| Gopher 25 | 1.093 | 0.386 | 1.241 | 1.608 | 2.88 |
| Rabbit 50 | 0.543 | 0.364 | 0.691 | 1.586 | 3.06 |
| Horse 70 | 0.394 | 0.336 | 0.542 | 1.558 | 3.24 |
| Racoon 75 | 0.366 | 0.351 | 0.514 | 1.573 | 3.17 |
| Dog 100 | 0.273 | 0.342 | 0.421 | 1.564 | 3.25 |
| Dingo 150 | 0.182 | 0.327 | 0.330 | 1.549 | 3.36 |
| Caracal 175 | 0.156 | 0.322 | 0.304 | 1.544 | 3.41 |
| Lynx 175 | 0.158 | 0.317 | 0.306 | 1.539 | 3.46 |
| Jaguar 200 | 0.137 | 0.318 | 0.285 | 1.540 | 3.45 |
| Zebra 400 | 0.067 | 0.295 | 0.215 | 1.516 | 3.74 |

**11 kV covered conductor, 0.7 m mean spacing (ENA TS 43-121/122) – CP204 §5.7:** CCC 50: R1 0.720, X1 0.359, R0 0.868, X0 1.671, B 3.23; CCC 120: 0.288, 0.327, 0.436, 1.639, 3.54; CCC 185: 0.188, 0.313, 0.336, 1.625, 3.70 (R1 "corrected to 20 °C").

**LV 4-wire open wire, ENA TS 43-30 spacing (d_ab 0.3, d_bc 0.3, d_ac 0.6, d_cn 0.3 m), GMD basis; R0/X0 assume return in neutral – CP204 §5.8.1:** Ant 50: R1 0.542, X1 0.297, R0 2.17, X0 1.255; Wasp 100: 0.270, 0.275, 1.081, 1.168; HDCu stranded 0.05 in²: 0.543, 0.308, 2.17, 1.300; 0.10 in²: 0.272, 0.290, 1.089, 1.228; 0.15 in²: 0.182, 0.277, 0.728, 1.178. Worst-case phase-a-to-neutral loop (d_an 0.9 m, §5.8.2): Ant X1 0.351, Wasp 0.329, HDCu 0.05 in² 0.362, 0.10 in² 0.344, 0.15 in² 0.332 (R unchanged).

**LV ABC 4-core, tight bundle (ENA TS 43-13; d_ab 0.0101 m for 35 mm², 0.0154 m for 95 mm²) – CP204 §5.9.1:**

| Size | R1 | X1 | R0 | X0 |
|---|---|---|---|---|
| 25 | 1.200 | 0.088 | 4.82 | 0.383 |
| 35 | 0.868 | 0.086 | 3.47 | 0.372 |
| 50 | 0.641 | 0.083 | 2.56 | 0.365 |
| 70 | 0.443 | 0.080 | 1.779 | 0.350 |
| 95 | 0.320 | 0.080 | 1.280 | 0.348 |

Worst-case loop (§5.9.2) X1: 25 0.107, 35 0.104, 50 0.102, 70 0.099, 95 0.098.

### 3.3 Impedance from NPG-011 (alternative source)

LV (NPG-011 Table 22, Ω/km; R_ac at 50 °C design temperature; X at 0.3 m spacing): Cu 0.05 in² (32 mm²) R_dc 0.541, R1 0.602, X1 0.306, R0 1.081, X0 0.612; Cu 0.1 in² (70) 0.259, 0.289, 0.292, 0.518, 0.584; Cu 0.15 in² (100) 0.176, 0.196, 0.277, 0.353, 0.555; Cu 0.2 in² (125) 0.144, 0.160, 0.265, 0.287, 0.531; Ant 0.542, 0.607, 0.296, 1.084, 0.593; Wasp 0.270, 0.303, 0.275, 0.540, 0.549; Hornet (0.15 in² Cu eq.) 0.183, 0.205, 0.259, 0.365, 0.517.

ABC (NPG-011 Table 23, R1 at 75 °C): 35 mm² 4c R_dc 0.868, R1 1.040, X1 0.086, R0 4.240, X0 0.372; 50: 0.641, 0.768, 0.083, 3.130, 0.348; 70: 0.443, 0.531, 0.080, 2.170, 0.350; 95: 0.320, 0.383, 0.080, 1.570, 0.348; 120 (4 or 5 core): 0.253, 0.303, 0.076, 1.240, 0.096.

11 kV (NPG-011 Tables 25, 26, App. 3.2) is printed in % on 100 MVA base per km. Conversion **[computed]**: Ω/km = % × Z_base/100 with Z_base = 11²/100 = 1.21 Ω. Spacing not stated in the extracted table.

| Conductor | R_dc20 % | R_dc20 Ω/km [computed] | R_ac(T_design) % | R_ac Ω/km [computed] | X1 % | X1 Ω/km [computed] |
|---|---|---|---|---|---|---|
| Hazel (50 °C) | 45.44 | 0.5498 | 50.35 | 0.6092 | 30.76 | 0.3722 |
| Oak (65 °C) | 22.88 | 0.2768 | 26.59 | 0.3217 | 28.96 | 0.3504 |
| Elm (65 °C) | 12.96 | 0.1568 | 15.06 | 0.1822 | 27.21 | 0.3292 |
| Poplar (65 °C) | 11.46 | 0.1387 | 13.32 | 0.1612 | 26.82 | 0.3245 |
| Rabbit (50 °C) | 44.84 | 0.5426 | 51.70 | 0.6256 | 30.11 | 0.3643 |
| Dog (50 °C) | 22.56 | 0.2730 | 26.01 | 0.3147 | 28.03 | 0.3392 |
| Dingo (50 °C) | 15.04 | 0.1820 | 17.34 | 0.2098 | 27.68 | 0.3349 |
| Wolf (50 °C) | 15.12 | 0.1830 | 17.44 | 0.2110 | 26.94 | 0.3260 |
| Lynx (50 °C) | 13.02 | 0.1575 | 15.02 | 0.1817 | 26.55 | 0.3213 |
| Caracal (50 °C) | 12.92 | 0.1563 | 14.89 | 0.1802 | 26.89 | 0.3254 |
| Cu 0.05 in² (50 °C) | 44.71 | 0.5410 | 49.82 | 0.6028 | 31.50 | 0.3812 |
| Cu 0.1 in² (50 °C) | 21.40 | 0.2589 | 23.85 | 0.2886 | 30.40 | 0.3678 |
| Cu 0.15 in² (50 °C) | 14.64 | 0.1771 | 16.31 | 0.1974 | 29.48 | 0.3567 |
| Cu 0.2 in² (50 °C) | 11.71 | 0.1417 | 13.05 | 0.1579 | 28.52 | 0.3451 |

The computed R_dc values agree with CAL's vendor R_dc (Oak 0.2767, Elm 0.1568, Poplar 0.1387, Rabbit 0.5426, Dog 0.2733) to 3–4 significant figures.

### 3.4 Ampacity – NPG-011 Generic Static Ratings (amps; P27 weather; 0 % excursion unless stated)

Columns: design temperature, Summer / Autumn-Spring / Winter.

**LV open wire (NPG-011 Table 4, 0.4 kV, 4 or 5 wire)**

| Conductor | T (°C) | Summer | Aut/Spr | Winter |
|---|---|---|---|---|
| Cu 0.05 in² (32 mm²) | 50 | 155 | 180 | 194 |
| Cu 0.1 in² (70) | 50 | 245 | 285 | 307 |
| Cu 0.15 in² (100) | 50 | 316 | 367 | 395 |
| Cu 0.2 in² (125) | 50 | 371 | 430 | 462 |
| Ant (Al 0.05 in² Cu eq., 50) | 50 | 163 | 189 | 204 |
| Wasp (Al 0.1 in² Cu eq., 100) | 50 | 258 | 299 | 322 |
| Hornet (Al 0.15 in² Cu eq., 150) | 50 | 336 | 390 | 419 |

**LV ABC (NPG-011 Table 5; 75 °C; no seasonal split)** – pole top / under-eaves: 0.23 kV 2c 35 mm²: 138 / 116; 0.4 kV 4c 35: 117 / 98; 50: 143 / 120; 70: 183 / 154; 95: 228 / 191; 120 (4 or 5c): 300 / 270.

**11 kV (NPG-011 Tables 6–9)**

| Conductor | T (°C) | Summer | Aut/Spr | Winter |
|---|---|---|---|---|
| CdCu 0.017 in² (13) | 50 | 78 | 90 | 97 |
| CdCu 0.025 in² (16) | 50 | 96 | 111 | 120 |
| CdCu 0.04 in² (26) | 50 | 131 | 152 | 164 |
| Cu 0.025 in² (16) | 50 | 99 | 115 | 124 |
| Cu 0.05 in² (32) | 50 | 155 | 180 | 194 |
| Cu 0.058 in² (37) | 50 | 167 | 193 | 208 |
| Cu 0.075 in² (48) | 50 | 192 | 223 | 240 |
| Cu 0.1 in² (70) | 50 / 65 / 75 | 245 / 296 / 325 | 285 / 328 / 353 | 307 / 347 / 370 |
| Cu 0.15 in² (100) | 50 / 65 / 75 | 316 / 382 / 419 | 367 / 423 / 455 | 395 / 446 / 477 |
| Cu 0.2 in² (125) | 50 / 65 / 75 | 364 / 440 / 483 | 422 / 487 / 525 | 454 / 514 / 549 |
| Rabbit | 50 | 158 | 184 | 198 |
| Dog | 50 / 65 / 75 | 252 / 301 / 329 | 289 / 331 / 359 | 310 / 349 / 375 |
| Dingo | 50 / 65 / 75 | 337 / 408 / 447 | 391 / 451 / 486 | 421 / 475 / 508 |
| Wolf | 50 / 65 / 75 | 346 / 418 / 459 | 401 / 462 / 498 | 431 / 487 / 521 |
| Lynx | 50 / 65 / 75 | 382 / 462 / 507 | 442 / 510 / 550 | 476 / 538 / 575 |
| Caracal | 50 / 65 / 75 | 373 / 450 / 494 | 432 / 498 / 536 | 464 / 525 / 561 |
| Hazel (AL3 or AL5) | 50 | 165 | 191 | 206 |
| Oak (AL3 or AL5) | 65 / 75 | 314 / 345 | 347 / 375 | 366 / 392 |
| Elm (AL3 or AL5) | 65 / 75 | 458 / 504 | 506 / 547 | 534 / 572 |
| Poplar (AL3 or AL5) | 65 / 75 | 502 / 551 | 554 / 598 | 585 / 626 |
| XLPE CC (AL2) 50 | 50 | 148 | 172 | 185 |
| XLPE CC (AL2) 120 | 75 | 350 | 381 | 398 |
| XLPE CC (AL2) 185 | 75 | 461 | 500 | 523 |

**33 kV (NPG-011 Tables 14–16): 0 % excursion S/AS/W ; 3 % excursion S/AS/W**

| Conductor | T (°C) | 0 % | 3 % |
|---|---|---|---|
| Cu 0.1 in² (70) | 50 | 245 / 285 / 307 | 278 / 323 / 347 |
| Cu 0.1 in² (70) | 75 | 325 / 353 / 370 | 368 / 400 / 419 |
| Cu 0.15 in² (100) | 50 | 316 / 367 / 395 | 358 / 415 / 447 |
| Cu 0.15 in² (100) | 75 | 419 / 455 / 477 | 475 / 516 / 540 |
| Cu 0.2 in² (125) | 50 | 364 / 422 / 454 | 412 / 478 / 515 |
| Cu 0.2 in² (125) | 75 | 483 / 525 / 549 | 547 / 594 / 622 |
| Dog | 50 | 252 / 289 / 310 | 285 / 327 / 351 |
| Dog | 75 | 329 / 359 / 375 | 372 / 406 / 425 |
| Dingo | 50 | 337 / 391 / 421 | 382 / 443 / 476 |
| Dingo | 75 | 447 / 485 / 508 | 507 / 550 / 575 |
| Wolf | 50 | 346 / 401 / 431 | 392 / 454 / 488 |
| Wolf | 75 | 459 / 498 / 521 | 520 / 564 / 590 |
| Lynx | 50 | 382 / 442 / 476 | 433 / 501 / 539 |
| Lynx | 65 | 462 / 510 / 538 | 523 / 578 / 609 |
| Lynx | 75 | 507 / 550 / 575 | 574 / 623 / 651 |
| Caracal | 50 | 373 / 432 / 464 | 422 / 489 / 526 |
| Caracal | 65 | 450 / 498 / 525 | 510 / 564 / 595 |
| Oak AL3 | 50 / 65 / 75 | 259/301/324 ; 314/347/366 ; 345/375/392 | 294/340/367 ; 356/393/415 ; 391/424/444 |
| Elm AL3 | 50 / 65 / 75 | 378/438/472 ; 459/507/535 ; 504/547/572 | 428/496/534 ; 520/574/606 ; 571/620/648 |
| Poplar AL3 | 50 / 65 / 75 | 414/479/515 ; 502/554/585 ; 551/598/626 | 468/543/584 ; 568/628/662 ; 624/678/709 |
| Oak AL5 | 50 / 65 / 75 | 265/307/330 ; 321/355/374 ; 352/382/400 | 300/348/374 ; 363/402/424 ; 399/433/453 |
| Elm AL5 | 50 / 65 / 75 | 386/447/481 ; 468/517/546 ; 514/558/583 | 436/506/545 ; 530/585/618 ; 582/632/661 |
| Poplar AL5 | 50 / 65 / 75 | 422/489/526 ; 512/566/597 ; 563/611/639 | 478/554/596 ; 580/641/676 ; 638/692/724 |

No DNO source read gave a rating for Ash, Gopher, Ferret, Mink, or HDCu 38 mm² metric. Vendor ratings in CAL are for 50 °C ambient, 0.6 m/s wind, 1200 W/m² solar, 80 °C conductor (CAL note) and must not be used for GB.

---

## 4. Underground cables

### 4.1 LV mains – Waveform (BS 7870-3.40, solid Al phase, concentric Cu wire waveform CNE)

Electrical (per km):

| Size | R1 20 °C (ENWL-CP204) | X1 (CP204) | R0 / X0 3c CNE (CP204) | R_dc20 (NPG-013) | R_ac at max temp (NPG-013) | X (NPG-013) | Neutral/earth R (NPG-013, 3c) | Loop Z/km (EPD283, 3c) |
|---|---|---|---|---|---|---|---|---|
| 35 | — | — | — | 0.868 | 1.078 | 0.076 | 0.433 | — |
| 70 | — | — | — | 0.443 | 0.558 | 0.074 | 0.320 | — |
| 95 | 0.322 | 0.074 | 1.282 / 0.125 | 0.320 | 0.398 | 0.073 | 0.320 | 0.687 |
| 120 | — | — | — | 0.253 | 0.320 | 0.074 | 0.164 | — |
| 185 | 0.166 | 0.074 | 0.658 / 0.112 | 0.164 | 0.205 | 0.073 | 0.164 | 0.361 |
| 240 | 0.127 | 0.073 | 0.619 / 0.109 | — | — | — | — | 0.318 |
| 300 | 0.102 | 0.073 | 0.594 / 0.105 | 0.100 | 0.126 | 0.073 | 0.164 | 0.291 |

CP204 says capacitance for Waveform: "no data source located". CP204 4-core Waveform SNE (earth return via sheath only): 95 R0 1.282 X0 0.114; 185 0.658/0.112; 240 0.619/0.106; 300 0.594/0.102 (X1 0.074/0.073/0.072/0.072); with neutral in parallel with sheath: 95 0.804/0.093; 185 0.413/0.093; 240 0.342/0.089; 300 0.291/0.087. NPG-013 Table 38 4-core Waveform: 95 R_dc 0.320, R_ac 0.398, X 0.074; 185 0.164/0.205/0.074; 300 0.100/0.126/0.073.

Ratings (A):

| Size | ENWL-CP203 Table 6, Tg 10 °C, g 0.9: direct cont / cyclic; duct cont / cyclic | ENWL-CP203 Table 6, Tg 15 °C, g 1.2: direct / ducts / air 25 °C | NPG-013 Table 13 (laid direct, 0.5 m, Tg 15 °C, g 1.2): cont / cyclic / emergency |
|---|---|---|---|
| 35 | — | — | 125 / 143 / 151 |
| 70 | — | 195 / 160 / 185 | 185 / 211 / 224 |
| 95 | 270 / 300 ; 205 / 220 | 235 / 190 / 230 | 235 / 268 / 284 |
| 120 | — | 265 / 220 / 265 | 255 / 291 / 309 |
| 150 | — | 295 / 245 / 300 | — |
| 185 | 390 / 440 ; 305 / 325 | 335 / 275 / 350 | 335 / 382 / 405 |
| 240 | 450 / 515 ; 355 / 380 | 390 / 320 / 415 | — |
| 300 | 510 / 580 ; 400 / 430 | 435 / 360 / 475 | 435 / 496 / 526 |

CP203 Table 6 grouped cyclic (g 0.9, Tg 10 °C), direct at 150 mm for 2/3/4 cables; touching ducts 2/3/4: 95: 290/280/280; 215/210/210 — 185: 425/415/405; 320/310/310 — 240: 495/485/475; 370/365/360 — 300: 555/545/535; 420/410/410. CP203 source note: g 1.2 set from Delta Crompton per ENA TS 09-9 (1991); "ratings apply to both CNE cables and 4 core cables of this type".

ENWL-ES281-1 Table 4 repeats 95/185/300: 235/190/230, 335/275/350, 435/360/475.

### 4.2 LV mains – CONSAC (ENA TS 09-8, paper, solid Al phase, Al sheath/neutral)

CP204: 95 R1 0.322 X1 0.069 R0 1.201 X0 0.097 B 192.3 µS/km; 185: 0.166, 0.069, 0.625, 0.088, 219.5; 240: 0.127, 0.068, 0.469, 0.087, 223.1; 300: 0.102, 0.068, 0.384, 0.085, 248.5. EPD283 loop Z/km: 95 0.659, 185 0.347, 300 0.221.

CP203 Table 9 (Tg 10 °C, g 0.9): 95 direct 255/280, duct 195/205; 185 365/405, 290/305; 300 485/545, 385/410. Tg 15 °C, g 1.2 (ENA TS 09-8) direct / duct / air: 70 185/150/165; 95 220/180/205; 120 250/210/235; 150 280/235/270; 185 320/265/310; 240 370/310/370; 300 420/350/425.

### 4.3 LV mains – 4-core PILC (BS 480/6480)

CP204 4c solid Al metric, SNE (sheath+armour return): 70 R1 0.446 X1 0.071 R0 2.540 X0 0.091 B 168.7; 120 0.255, 0.068, 1.721, 0.086, 217.7; 185 0.166, 0.068, 1.179, 0.084, 219.5; 300 0.102, 0.067, 0.804, 0.082, 248.5. 4c stranded Cu imperial (SNE) R1/X1: 0.0225 in² 1.257/0.086; 0.04 0.708/0.079; 0.06 0.469/0.075; 0.10 0.274/0.073; 0.15 0.195/0.070; 0.20 0.150/0.069; 0.25 0.124/0.069; 0.30 0.106/0.068; 0.40 0.072/0.067; 0.50 0.059/0.067 (0.05, 0.075, 0.12 in² interpolated per CP204 notes).

NPG-013 Table 11 (4c PILC Al metric, laid direct cont/cyclic/emerg): 70 185/211/224; 95 225/257/272; 120 255/291/309; 185 330/376/399; 300 430/490/520. NPG-013 Table 36: R_dc20 70 0.443, 95 0.320, 120 0.253, 185 0.164, 300 0.100; X 0.071/0.070/0.068/0.068/0.067.

CP203 Table 10 (4c Cu imperial, Tg 10 °C, g 0.9, direct cont/cyclic): 0.0225 in² 115/120; 0.04 155/170; 0.05 175/190; 0.06 200/215; 0.075 220/240; 0.10 265/290; 0.12 295/325; 0.15 340/375; 0.20 395/440; 0.25 450/500; 0.30 500/565; 0.50 655/745.

### 4.4 LV services

| Cable | R (Ω/km) | X | Rating (A) | Source |
|---|---|---|---|---|
| 35 mm² Al single-phase CNE (BS 7870-3-11, XLPE) | Rp 0.868, Rn 0.910 (dc 20 °C) | 0.077 | XLPE 90 °C: direct 174, duct 132, air 160 (g 1.2, Tg 15 °C) | CP204 §4.9.2; CP203 Table 1a |
| 35 mm² Al split concentric (BS 7870-3-21) | Rp 0.868, Rn 0.760; earth 1.200 | 0.092 / 0.095 | — | CP204 |
| 25 mm² Al 3-phase CNE (BS 7870-3-11) | R1 1.200, R0 5.100 | X1 0.077, X0 0.116 | 3c Al/Cu CNE: direct 116, duct 95, air 106 | CP204 §4.9.1; CP203 Table 2 |
| 35 mm² Al 3-phase CNE | — | — | direct 139, duct 113, air 129 | CP203 Table 2 |
| 4 mm² Cu concentric (street lighting) | — | — | XLPE: 65 / 49 / 51; PVC 70 °C: 58 / 43 / 42 | CP203 Tables 1a, 1 |
| 35 mm² Al concentric PVC (NPG) | R_dc 0.87, R_ac 1.09 | 0.08 | 140 / 160 / 169 (cont/cyc/emerg, direct) | NPG-013 Tables 9, 34 |

### 4.5 11 kV cables

**Triplex: single-core Al, polymeric (XLPE), Cu wire screen, MDPE, BS 7870-4.10**

| Source | Size | R1 / R_dc | R_ac | X1 | C or B | R0 / X0 |
|---|---|---|---|---|---|---|
| ENWL-CP204 §4.6 (R1 at 20 °C; trefoil/triplex; R0 for 35 mm² screen) | 95 | 0.322 | — | 0.110 | B 91.1 µS/km | 0.844 / 0.065 |
|  | 185 | 0.168 | — | 0.086 | 116.3 | 0.692 / 0.055 |
|  | 300 | 0.104 | — | 0.071 | 141.4 | 0.628 / 0.048 |
| NPG-013 Table 43 (triplex/trefoil) | 95 | R_dc 0.320 | 0.410 | 0.119 | C 0.311 µF/km, B 98 µS/km, Ic 0.62 A/km | 0.86 / 0.06 |
|  | 185 | 0.164 | 0.211 | 0.108 | 0.400, 126, 0.80 | 0.748 / 0.052 |
|  | 300 | 0.100 | 0.130 | 0.100 | 0.489, 154, 0.98 | 0.642 / 0.043 |
|  | 400 | 0.078 | 0.102 | 0.096 | 0.555, 174, 1.11 | 0.621 / 0.042 |
|  | 300 Cu | 0.060 | 0.079 | 0.099 | 0.512, 161 | 0.603 / 0.042 |
|  | 400 Cu | 0.047 | 0.063 | 0.096 | 0.577, 181 | 0.590 / 0.039 |
| ELAND (vendor; "ENW" and "NPG" sheets identical) | 95 / 185 / 300 | R_dc 0.320 / 0.164 / 0.100 | 0.411 / 0.211 / 0.130 (labelled "at 20 °C") | 0.131 / 0.118 / 0.111 | 0.310 / 0.400 / 0.490 µF/km | — |
| ELAND "UKPN" sheet | 95 / 185 / 300 | same | same | 0.056 / 0.054 / 0.053 | 0.381 / 0.488 / 0.594 | — |
| ELAND "WPD" sheet | 95 / 185 / 300 | same | same | 0.117 / 0.107 / 0.100 | 0.318 / 0.438 / 0.537 | — |

Triplex ratings (A):

| Source / conditions | 95 Al | 185 Al | 300 Al | 400 Al |
|---|---|---|---|---|
| ENWL-CP203 Table 20A (solid Al), laid direct, g 1.2, Tg 15 °C: cont / cyclic / distribution | 245 / 284 / 316 | 353 / 412 / 461 | 461 / 542 / 610 | (Table 20B, stranded) 552 / 646 / 713 |
| CP203 Table 20A, one cable per duct: cont / cyclic / dist | 214 / 238 / 255 | 308 / 346 / 372 | 403 / 455 / 493 | 477 / 538 / 576 |
| CP203 Table 20A, air & shade 25 °C / clipped to wall | 285 / 266 | 430 / 399 | 580 / 540 | — |
| NPG-013 Table 18, laid direct (0.8 m, Tg 15, g 1.2): cont / cyclic / emerg | 245 / 279 / 296 | 355 / 405 / 430 | 460 / 524 / 557 | 537 / 612 / 650 |
| NPG-013 Table 18, ducted: cont / cyclic / emerg | 205 / 241 / 256 | 295 / 349 / 370 | 385 / 452 / 480 | 449 / 528 / 560 |
| NPG-912 Table 11, laid direct, 65 °C (jointed to paper) / 90 °C | — | 300 / 355 | 390 / 460 | — |
| ELAND, conditions not stated (vendor): direct / duct / air | ENW/NPG: 231 / 208 / 290 | 331 / 300 / 437 | 339 / 309 / 468 | — |

**11 kV 3-core PICAS (ENA TS 09-12)** – CP204: 95 R1 0.322 X1 0.087 R0 0.954 X0 0.116 B 81.6; 185 0.166, 0.081, 0.550, 0.107, 105.2; 300 0.102, 0.077, 0.361, 0.096, 128.8. CP203 Table 15 (g 1.2, Tg 15 °C): 95 direct 185 cont / 210 cyclic, duct 160, air 180; 185: 270/305, 230, 270; 300: 355/400, 305, 370. NPG-013 Table 17 (belted/screened, direct cont): 95 185/205; 185 270/295; 300 355/380.

**11 kV 3-core polymeric Al (BS 6622)** – CP204: 95 R1 0.322 X1 0.101; 185 0.165/0.092; 300 0.103/0.086 (B 106.8/132.0/166.5). CP203 Table 20: 95 direct 235/265, duct 200, air 255; 185 335/375, 290, 385; 300 435/490, 380, 510.

**11 kV historic 3-core belted PILC** – CP204 Al imperial 0.1 in² R1 0.456 X1 0.090; 0.2 in² 0.234/0.082; 0.3 in² 0.152/0.078; Cu 0.1 in² 0.276/0.090; 0.2 in² 0.142/0.082; 0.3 in² 0.092/0.078.

### 4.6 33 kV cables

**Single-core XLPE, Al conductor, Cu wire screen (BS 7870-4.10)**

| Size | NPG-013 Table 52: R_dc / R_ac / X1 / C (µF/km) | NPG-013 Table 27 laid direct cont / cyclic / emerg (trefoil) | NPG-013 ducted (trefoil ducts) cont | ENWL-CP203 Table 30A direct trefoil cont / cyclic (g 1.2, Tg 15) | CP203 30A air & shade |
|---|---|---|---|---|---|
| 95 | 0.320 / 0.411 / 0.137 / 0.175 | 245 / 279 / 296 | 235 | — | — |
| 120 | 0.253 / 0.325 / 0.132 / 0.188 | 280 / 319 / 339 | 265 | — | — |
| 150 | 0.206 / 0.265 / 0.128 / 0.201 | 315 / 359 / 381 | 295 | — | — |
| 185 | 0.164 / 0.211 / 0.123 / 0.216 | 355 / 405 / 430 | 335 | 357 / 416 | 439 |
| 240 | 0.125 / 0.161 / 0.117 / 0.239 | 415 / 473 / 502 | 385 | 412 / 482 | 515 |
| 300 | 0.100 / 0.129 / 0.114 / 0.255 | 465 / 530 / 563 | 430 | 465 / 545 | 589 |
| 400 | 0.078 / 0.101 / 0.109 / 0.285 | 535 / 610 / 647 | 485 | 531 / 627 | 687 |
| 500 | 0.061 / 0.080 / 0.105 / 0.321 | 610 / 695 / 738 | 550 | 604 / 717 | 798 |
| 630 | 0.047 / 0.063 / 0.102 / 0.352 | 690 / 787 / 835 | 620 | 685 / 818 | 925 |

CP203 Table 30A ducted columns (as printed): 185 315/356 and 345/398; 240 364/412 and 393/456; 300 409/466 and 437/509; 400 467/534 and 492/577 (see §6 for header ambiguity). CP203 Table 30 (Cu, 50 mm² screen) direct trefoil cont/cyclic: 185 448/524; 240 515/605; 300 577/682; 400 652/775; 500 732/875; 630 818/983.

CP204 33 kV single-core Cu XLPE trefoil (ENA TS 09-17 / BS 7870-4-10, 50 mm² screen): 95 R1 0.194 X1 0.135 B 53.4; 150 0.125/0.126/62.8; 185 0.100/0.122/66.0; 240 0.077/0.117/75.4; 300 0.062/0.113/81.7; 400 0.049/0.108/88.0; 500 0.039/0.104/97.4. CP204 does not list Al single-core XLPE at 33 kV.

**33 kV 3-core paper ('H', BS 6480)** – CP204 Cu 185 R1 0.100 X1 0.101 B 72.6; 240 0.077/0.097; 300 0.062/0.094; Al 185 0.166/0.101; 240 0.127/0.097; 300 0.102/0.094. CP203 Table 26 (direct g 0.9, Tg 15, 0.8 m; duct g 1.2): Cu 185 direct 400/450, duct 315, air 385; 300 Cu 515/580, 410, 510; Al 185 315/355, 245, 300; Al 300 410/460, 325, 405.

---

## 5. Typical usage by DNO (as stated in documents read)

**Electricity North West (SP Electricity North West)**
- LV underground: new distributors not tapered, minimum 300 mm² SAC (ES281-1 §2.11). Approved mains 3c/4c Waveform 95, 185, 300 mm² (ES400 C11). EPD283: LV mains "shall be 300mm², 600/1000V three core CNE or four core"; 95 and 185 mm² only in limited cases.
- LV overhead: ABC preferred; open wire only where ABC consent refused (EPD283). ABC 2×35 to 5×95 mm² (ES400C3).
- Services: 35 mm² Al single-phase concentric (XLPE) or 25 mm² Al 3-core (EPD283; ES281).
- 11 kV underground: 300 mm² Al triplex standard; 95 mm² Al only for OHL connections, transformer–switchgear links, short diversions, small-section replacements; 400 mm² Al triplex for tails to new primary CBs > 400 A (EPD282 §4.11.6). 95 mm² Al described as equivalent to 0.06 in² Cu.
- 11/6.6 kV bare OHL: HDCu 38, 70, 100 mm²; AAAC Hazel (11 kV only), Oak (11 kV only), Ash (11 and 33 kV), Poplar (33 kV only) (ES400O3 §2). ACSR (Racoon, Dog, Wolf, Dingo, Caracal, Lynx) refurbishment only (ES400C3 App. B).

**Northern Powergrid**
- LV underground: 300 mm² Al Waveform 3c CNE; 95 mm² for short tail-end spurs; 185 mm² "economically viable for only a limited range" (NPG-911 §3.4.6.1). New three-phase services ≥ 35 mm² Al Waveform; single-phase 35 mm² Al concentric.
- LV overhead: 4c 120 mm² or 185 mm² ABC; 70 mm² ABC for tail-end spurs (NPG-911 §3.4.6.2).
- 11 kV bare OHL (NPG-912 Table 9): 50 mm² AAAC at 50 °C (165/191/206 A) for spurs ≤ 700 kVA; 100 mm² AAAC at 75 °C (345/375/392 A); 175 mm² AAAC at 75 °C (504/547/572 A) for main lines; AL5 type for bare wire. Covered conductor 50/120/185 mm² (156/181/195; 360/391/409; 477/518/541 A).
- 11 kV underground: 300 mm² Al triplex standard; 185 mm² Al where impractical; 300/400 mm² Cu triplex for large customers (NPG-912 Table 11).

---

## 6. Discrepancies and caveats

1. **Waveform R at 20 °C:** ENWL-CP204 gives 0.322 / 0.166 / 0.127 / 0.102 Ω/km (95/185/240/300) "corrected to 20 °C" from BS 7870-3.40; NPG-013 gives R_dc20 0.320 / 0.164 / 0.100. The NPG values match the usual IEC 60228 class 1/2 Al maxima; CP204's are about 1–2 % higher. Same pattern for 11 kV triplex (CP204 185 mm² 0.168, 300 mm² 0.104 vs NPG 0.164, 0.100).
2. **11 kV triplex reactance and capacitance disagree across sources:** X1 for 300 mm² Al: CP204 0.071, NPG-013 0.100, Eland "ENW/NPG" 0.111, Eland "WPD" 0.100, Eland "UKPN" 0.053 Ω/km. Susceptance 300 mm²: CP204 141.4 µS/km vs NPG 154 µS/km. Cause is probably triplex vs trefoil geometry, screen size and insulation thickness assumptions. Prefer computing from geometry, or use NPG-013 with the stated triplex/trefoil basis.
3. **Eland vendor sheets:** "MAXIMUM AC RESISTANCE … AT 20 °C" (0.411/0.211/0.130) equals NPG's R_ac at 90 °C, so the label is probably wrong. Eland ratings have no stated conditions and are internally odd (UKPN 185 mm²: direct 331 A < ducts 360 A; WPD 95 mm² direct 340 A ≈ 185 mm² 345 A). Do not use Eland ratings.
4. **ENWL CP203 Table 30A header** labels the second column pair "In a duct (trefoil), three cables/duct" and the third "In ducts (triplex), one cable/duct", which is the reverse of Table 30's wording ("In a duct (triplex), three cables/duct"; "In ducts (trefoil), one cable/duct"). Transcribed in column order; assignment of the 33 kV Al ducted values to triplex vs trefoil is ambiguous.
5. **NPG-013 Table 51** prints R_dc for 33 kV 300 mm² Al XLPE/lead as "1.000" (neighbors and R_ac 0.129 imply 0.100). Table 52 (CWS) prints 0.100.
6. **NPG-011 AL3 vs AL5:** at 11 kV the AL3 and AL5 rows are identical; at 33 kV AL5 ratings are about 2 % higher and AL5 R_dc lower (e.g. Oak R_dc 2.54 % vs 2.44 % on the 33 kV base). The 11 kV AL5 rows may be copies of AL3.
7. **NPG-011 has no Ash rating** at 11 or 33 kV, although ENWL uses Ash at 11 and 33 kV. NPG lists Elm (175 mm²) instead.
8. **Season definitions differ:** NPG-011 Table 1: winter Nov–Feb, spring Mar–Apr, summer May–Aug, autumn Sep–Oct. EATL-ISR "old" P27 seasons: winter Dec–Feb; normal Mar, Apr, Sep, Oct, Nov; summer May–Aug. November is winter in NPG but "normal" in the EATL slides. The EATL summary slide for the proposed "new" seasons also lists April in both Intermediate seasons, and the table on the preceding slide places May there (slide typo).
9. **EATL-ISR context:** measured exceedances were "much higher than expected according to ENA ER P27" (Final Report §1), and the project recommends revising P27. P27-based ratings are therefore the current planning basis, not a validated thermal limit.
10. **NPG-011 ABC 120 mm²** zero-sequence X0 is printed as 0.096 Ω/km, against 0.348–0.372 for the other sizes. This looks like a typo.
11. **ES400O3 HDCu 38 mm² diameter** is printed as 7.92 mm; 7 × 2.65 mm strands give 3 × 2.65 = 7.95 mm **[computed]**. The "100 mm²" HDCu has an actual area of 101.5 mm².
12. **CAL vendor catalogue** has obvious typos (Mink rated strength "2.18 kN"; Hare diameter 17.5 mm in one table and 14.16 mm in another). Use it only for stranding and diameter cross-checks. Its current ratings assume 50 °C ambient and do not apply to GB.
13. **ENWL CP204 X1 values for overhead lines** are calculated at ENA national standard spacings (1.0 m mean at 11 kV; TS 43-20 at 33 kV). NPG-011 11 kV X1 is about 1 % higher than CP204 (Hazel 0.372 vs 0.368), probably because of a different spacing.
14. **ENWL CP206** (overhead conductor ratings) is referenced but not public. No ENWL OHL ampacity was obtained. NGED SD8A/SD8B and SPEN ESDD-02-007 (likely the best sources for summer, winter and spring/autumn tables) were unreachable (bot protection / 403).

## 7. Gaps

- No GB DNO ampacity read for Ash, Gopher, Ferret, Mink, Almond, Upas, or HDCu metric 38/70/100 mm² as named by ENWL. NPG's imperial Cu 0.05/0.1/0.15/0.2 in² ratings cover the HDCu family.
- No published GMR. Use the NPG-011 Table 49 ratios with diameters from ES400O3 or CAL.
- Waveform cable physical dimensions (overall diameter, insulation thickness, neutral wire count) not obtained. BS 7870-3.40 is paywalled and ES400 C11 lists no dimensions.
- 33 kV Al XLPE capacitance from ENWL not available (CP204 lists Cu only). NPG-013 gives it.
- ENA P27 / ACE 104 / P17 tables not read directly.
