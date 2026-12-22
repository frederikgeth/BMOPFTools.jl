# Continental European LV/MV conductors and cables: transcribed reference data

Accessed 2026-12-21. Every number below was read from a document fetched in this session, unless it is marked **[computed]**.
Downloaded copies are in `/private/tmp/claude-1302971797/s/289301965393/scratchpad/dl/`.

Conventions: R in Ω/km, X in Ω/km at 50 Hz, C in µF/km (or nF/km where stated), ampacity in A.
**[computed]** values are X = 2π·50·L or C = b/(2π·50). They are mine, not the source's.

---

## 1. Sources

| Key | Citation | URL | Kind | What it provided |
|---|---|---|---|---|
| SK | Südkabel GmbH, *Einadrige VPE-isolierte Kabel für Mittelspannungsnetze, U0/U 6/10 kV – 18/30 kV*, brochure, © 2013 (PDF created 2013-08-13). Mirror on messe.de (Hannover Messe 2019 exhibitor download) | https://www.messe.de/apollo/hannover_messe_2019/obs/Binary/A938193/938193_01935118.pdf | vendor | Full MV data for N(A)2XS(F)2Y per DIN VDE 0276-620. Mechanical: conductor diameter min/max, insulation thickness, diameter over insulation, screen area, sheath, OD. Electrical: R20 max, operating C, operating L (trefoil, and flat per phase), ampacity in ground and in air for trefoil and flat. Explicit rating conditions (p. 10). |
| FB-MV | Klaus Faber AG, data sheets *NA2XS2Y* (`dbl_na2xs2y.pdf`) and *NA2XS(F)2Y* (`dbl_na2xsf2y.pdf`), issue 02/25/2025. Fetched from the mirror icsgroup.ru because shop.faberkabel.de blocks bots | https://icsgroup.ru/faber/files/dbl_na2xs2y.pdf ; https://icsgroup.ru/faber/files/dbl_na2xsf2y.pdf | vendor | Conductor diameter, R, insulation thickness, ampacity in air (30 °C) and in ground (20 °C), OD, screen Cu, for 6/10, 12/20 and 18/30 kV |
| FB-LV | Klaus Faber AG, *Power cable NAYY-J/-O* (`dbl_nayy.pdf`), issue 08/14/2023. Mirror: Moldovan public-procurement attachment | https://storage.mtender.gov.md/get/e7702114-1af7-41ed-8cf6-c337d55b78d6-1692102562846 | vendor | NAYY R, insulation and sheath thickness, ampacity in air (30 °C) and in ground (20 °C), short-circuit current, **specific inductance mH/km**, OD |
| FB-NAY2Y | Klaus Faber AG, *NAY2Y* data sheet (`dbl_nay2y.pdf`) | https://icsgroup.ru/faber/files/dbl_nay2y.pdf | vendor | Cross-check: same R and ampacity as NAYY |
| BAY | Bayerische Kabelwerke AG (Bayka), *TD04DE – Strombelastbarkeit PVC-isolierte Niederspannungskabel*, 07/2022 | https://www.bayka.de/wp-content/uploads/2022/07/TD04DE-Strombelastbarkeit-PVC-isolierte-Niederspannungskabel.pdf | vendor (reproduces standard) | **HD 603 S1 Part 3G Tables 14 and 15**: recommended ampacity of NAYY/NAY2Y etc. in ground (20 °C) and in air (30 °C), 70 °C conductor. States that HD 603 is identical to DIN VDE 0276-603. |
| HELU-S | HELUKABEL, *survey ampacity* questionnaire | https://www.helu.com/helukabel/publikationen/allgemeine-dokumente/survey-ampacity-en.pdf | vendor | Default load factor 0.7 ("EVU-Last") when none is given; refers to DIN VDE 0276-1000 grouping spacing. The search snippet also gave a 1.0 K·m/W default; I did not see that line in my own grep of the text. |
| HELU-NAYY | HELUKABEL NAYY catalogue page (zajadacz.de mirror) | https://www.zajadacz.de/documents/assets_126e2cc0-bc25-41e6-b48b-0a2c2c5d0296_90620189-7535-4599-ac18-9f8f5520e908.pdf | vendor | NAYY OD (4×50 SE 30.0 mm, 4×95 SE 39.5, 4×150 SE 46.0, 4×240 SE 56.0) and Al mass. No electrical data. |
| WK | Waskönig + Walter, data sheets NA2XS2Y 20 kV (dl 0077), NA2XS(F)2Y (3x) 20 kV (dl 0242), NA2XS2Y-V (dl 0465), dated 21.12.2026 | https://www.waskoenig.de/download/0077?locale=de (and 0242, 0465) | vendor | MV OD only (NA2XS2Y 12/20: 95 → 34 mm, 150 → 36 mm, 185 → 38 mm). No electrical data. |
| BDK | BDK GmbH (Wilms Gruppe), *Freileitungsseile* catalogue, PDF created 2018-10 | https://bdk-gmbh.de/wp-content/uploads/2018/10/download-katalog-freileitungsseile.pdf | vendor (reproduces EN 50182) | Full AL1 and AL1/ST1A tables per DIN EN 50182: areas, stranding, diameters, mass, RTS, R_dc 20 °C, modulus, expansion coefficient, "Dauerstrombelastbarkeit". Also Cu conductors per DIN 48201. |
| 4S | 4S Products, *ACSR Steel Reinforced Aluminum Conductors, German Sizes DIN EN 50182*, catalogue pp. 10–11 (2012) | https://4sproducts.com/wp-content/uploads/2018/07/AAC_aluminum_conductors.10-11.pdf | vendor | Independent AL1/ST1A table: stranding, OD, areas, mass, RTS, DC resistance, current rating |
| WH | Witthinrich GmbH, web tables *Aldrey-Seile (AAAC)* and *Aluminium/Stahlseil (ACSR)* | https://witthinrich.com/de/AldreySeileAAAC ; https://witthinrich.com/de/Aluminium/StahlseilACSR | vendor | AL3 table (cites EN 50182:2001 Table F.18): stranding, OD, R20, current rating. ACSR table (Table F.19): R20 to 3 decimals. **Read through the WebFetch summariser, not raw HTML, so check before use.** |
| FB-AAC | Klaus Faber AG, *Aluminium rope AAC (AL1)* (`dbl_alu_seil_acc_al1.pdf`), issue 02/25/2025 | https://icsgroup.ru/faber/files/dbl_alu_seil_acc_al1.pdf | vendor | **States the EN 50182 rating conditions**: 80 °C conductor, 35 °C ambient, 900 W/m² sun, 0.6 m/s wind. AAC 95 → 340 A, AAC 240 → 625 A. |
| EFO | Ahlsell/EFObasen (Norway) product specifications EPA05371 (80-AL1/13-ST1A, "FA 50") and EPA05721 (56-AL1/9-ST1A, "FA 35"), 2018-04-17 | https://efobasen.efo.no/API/Produktfiler/LastNed?id=116043 ; ...?id=116045 | vendor/distributor (Nordic) | Nordic FeAl sizes: stranding, areas, OD, mass, RTS, R_dc 20 °C. No rating. |
| PRY-FR | Prysmian Group France, *Catalogue câbles basse et moyenne tension – Distribution d'énergie* (PDF 2019-10), 174 pp. Also the single data sheet *FT H1 XDV-A Resonet réseau souterrain* | https://www.prysmian.com/staticres/fr/catalogue-distribution-d-energie/common/data/catalogue.pdf ; https://fr.prysmian.com/sites/fr.prysmian.com/files/media/documents/FT%20H1%20XDV-A%20RESONET%20RESEAU%20SOUTERRAIN.pdf | vendor (cites NF C 33-210 / NF C 33-226) | French LV H1 XDV-AR/AS (Enedis codes): R20, ampacity with conditions. French MV MTS 226 12/20 kV: R_dc 20, R_ac 90, X, C, ampacity summer/winter, with conditions. LV aerial bundle (torsade) R20. |
| PP | pandapower `pandapower/std_types.py`, develop branch, commit 9860f086 (2026-12-07) | https://github.com/e2nIEE/pandapower/blob/develop/pandapower/std_types.py | dataset/software | Line std_types. Code comment: cables "all from S.744, Heuck: Elektrische Energieversorgung – Vieweg+Teubner 2013", plus "additional MV cables from Werth: Netzberechnung mit Erzeugungsprofilen (Dreiecksverlegung)"; overhead lines "all from S.742f, Heuck". The rendered docs page (https://pandapower.readthedocs.io/en/latest/std_types/basic.html) cites **no** source and gives **no** rating conditions for max_i_ka. |
| PP-K | pandapower `networks/kerber_networks.py` (same commit) | https://github.com/e2nIEE/pandapower/blob/develop/pandapower/networks/kerber_networks.py | dataset | Line types used by the Kerber reference networks (NAYY 4x50/150/185, NYY 4x35, NFA2X 4x70) |
| PP-D | pandapower `networks/dickert_lv_networks.py` | https://github.com/e2nIEE/pandapower/blob/develop/pandapower/networks/dickert_lv_networks.py | dataset | Dickert/Domagk/Schegner feeders use "NAYY 4x150 SE" (std type), and "NFA2X 4x70" defined as c 12.8 nF/km, r 0.443, x 0.07, max_i 0.205 kA |
| PP-C | pandapower `networks/cigre_networks.py` | https://github.com/e2nIEE/pandapower/blob/develop/pandapower/networks/cigre_networks.py | dataset (transcribes CIGRE TF C6.04.02 / TB 575, 2014) | CIGRE MV/LV benchmark line parameters |
| SB | SimBench `simbench/networks/1-complete_data-mixed-all-{0,1,2}-sw/LineType.csv`, master commit 54cc5bad | https://github.com/e2nIEE/simbench/tree/master/simbench/networks | dataset | All SimBench line types: r, x (Ω/km), b (µS/km), iMax (A) |

**Not obtained** (fetch blocked or paywalled):
- shop.faberkabel.de: bot wall (Anubis). Used mirrors instead.
- Kerber 2011 TUM dissertation (mediatum.ub.tum.de/download/998003/998003.pdf): bot challenge page.
- Bayka *BayEnergy* catalogue: HTML instead of PDF.
- EN 50182, IEC 61089, DIN VDE 0276-603/-620/-1000, HD 603/620, NF C 33-210/-226 and CIGRE TB 575 originals: all paywalled.
- Heuck textbook: not online.
- No Dutch, Spanish, Italian or Nordic-cable DSO document was fetched (see gaps).

---

## 2. Overhead bare conductors (EN 50182)

### 2.1 AL1/ST1A (German "Al/St"), DIN EN 50182 (BDK table; 4S and PP cross-check)

The "AL / ST strands" column gives n/d (mm). OD is the overall diameter. Rating is "Dauerstrombelastbarkeit".

| EN designation | old DIN | Al mm² | St mm² | Al strands | St strands | core/OD mm | R_dc20 BDK | R_dc20 4S | R PP | Rating BDK | Rating 4S | max_i PP |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| 15-AL1/3-ST1A | 16/2,5 | 15.3 | 2.54 | 6/1.80 | 1/1.80 | 1.80/5.40 | 1.8769 | 1.8793 | 1.8769 | 105 | 105 | 105 |
| 24-AL1/4-ST1A | 25/4 | 23.9 | 3.98 | 6/2.25 | 1/2.25 | 2.25/6.75 | 1.2012 | 1.2028 | 1.2012 | 140 | 140 | 140 |
| 34-AL1/6-ST1A | 35/6 | 34.4 | 5.73 | 6/2.70 | 1/2.70 | 2.70/8.10 | 0.8342 | 0.8353 | 0.8342 | 170 | 170 | 170 |
| **48-AL1/8-ST1A** | **50/8** | 48.3 | 8.04 | 6/3.20 | 1/3.20 | 3.20/9.60 | **0.5939** | **0.5946** | 0.5939 | **210** | 210 | 210 |
| 70-AL1/11-ST1A | 70/12 | 69.9 | 11.4 | 26/1.85 | 7/1.44 | 4.32/11.7 | 0.4132 | 0.4130 | 0.4132 | 290 | 290 | 290 |
| **94-AL1/15-ST1A** | **95/15** | 94.4 | 15.3 | 26/2.15 | 7/1.67 | 5.01/13.6 | **0.3060** | **0.3058** | 0.3060 | **350** | 350 | 350 |
| 122-AL1/20-ST1A | 120/20 | 121.6 | 19.8 | 26/2.44 | 7/1.90 | 5.70/15.5 | 0.2376 | 0.2374 | 0.2376 | 410 | 410 | 410 |
| **149-AL1/24-ST1A** | **150/25** | 148.9 | 24.2 | 26/2.70 | 7/2.10 | 6.30/17.10 | **0.1940** | 0.1939 | 0.1940 | **470** | 470 | 470 |
| 184-AL1/30-ST1A | 185/30 | 183.8 | 29.8 | 26/3.00 | 7/2.33 | 6.99/19.0 | 0.1571 | 0.1571 | 0.1571 | 535 | 535 | 535 |
| 231-AL1/30-ST1A | 230/30 | 230.9 | 29.8 | 24/3.50 | 7/2.33 | 6.99/21.0 | 0.1250 | 0.1249 | – | 630 | 630 | – |
| **243-AL1/39-ST1A** | **240/40** | 243.1 | 39.5 | 26/3.45 | 7/2.68 | 8.04/21.8 | **0.1188** | 0.1188 | 0.1188 | **645** | 645 | 645 |
| 264-AL1/34-ST1A | 265/35 | 263.7 | 34.1 | 24/3.74 | 7/2.49 | 7.47/22.4 | 0.1095 | 0.1094 | SB 0.1095 | 680 | 680 | SB 680 |

Other BDK columns, for 50/8, 95/15, 150/25 and 240/40 in that order:
- mass (kg/km): 194.8, 380.6, 600.8, 980.1
- RTS (kN): 16.81, 34.93, 53.67, 85.12
- practical modulus (N/mm²): 81000, 77000, 77000, 77000
- expansion coefficient (1/K): 1.92e-5, 1.89e-5, 1.89e-5, 1.89e-5

Witthinrich (WH, via the summariser) gives R20 to 3 decimals: 35/6 0.835, 50/8 0.595, 70/12 0.413, 95/15 0.306, 150/25 0.194, 185/30 0.157, 240/40 0.119. For 120/20 it gives **0.243**, which disagrees with BDK and 4S (0.2376/0.2374). It may be a transcription error by the summariser or on the source page.

**Rating conditions.** BDK and 4S give no conditions for the AL1/ST1A column. The same BDK catalogue lists AL1 (AAC) ratings of 93-AL1 = 340 A and 243-AL1 = 625 A. FB-AAC gives the identical values (340 A, 625 A) and states the conditions: 80 °C conductor, 35 °C ambient, 900 W/m² solar, 0.6 m/s wind, up to 60 Hz. This is strong but indirect evidence that the AL1/ST1A column uses the same EN 50182-annex conditions. Treat that attribution as **inferred**.

**R_ac / GMR / X:** none of the fetched sources publish them. GMR must be computed from the stranding.

pandapower (PP) per-km X and C for the same conductors, by voltage-level variant (its own assumed geometry; spacing not stated except "4 m conductor distance … Donaumast" for 110 kV):

| PP type | x Ω/km | c nF/km |
|---|---|---|
| 48-AL1/8-ST1A 0.4 | 0.30 | 12.2 |
| 48-AL1/8-ST1A 10.0 | 0.35 | 10.1 |
| 48-AL1/8-ST1A 20.0 | 0.372 | 9.5 |
| 94-AL1/15-ST1A 0.4 | 0.29 | 13.2 |
| 94-AL1/15-ST1A 10.0 | 0.33 | 10.75 |
| 94-AL1/15-ST1A 20.0 | 0.35 | 10.0 |
| 149-AL1/24-ST1A 10.0 | 0.315 | 11.25 |
| 149-AL1/24-ST1A 20.0 | 0.337 | 10.5 |
| 243-AL1/39-ST1A 20.0 | 0.32 | 11 |

SimBench "Al/St_265/35" (r 0.1095, x 0.296, b 2.8274 µS/km, iMax 680) matches BDK's 264-AL1/34-ST1A R and rating.

### 2.2 Nordic ACSR (FeAl), EN 50182:2001 (EFO)

| EN designation | Nordic old code | Al strands | St strands | Al mm² | St mm² | total mm² | OD mm | mass kg/km | RTS kN | R_dc20 Ω/km |
|---|---|---|---|---|---|---|---|---|---|---|
| 56-AL1/9-ST1A | FA 35 6-1 | 6×3.44 | 1×3.44 | 55.8 | 9.29 | 65.1 | 10.3 | 225 | 19.42 | 0.5139 |
| 80-AL1/13-ST1A | FA 50 6-1 | 6×4.11 | 1×4.11 | 79.6 | 13.3 | 92.9 | 12.3 | 321.5 | 27.33 | 0.3600 |

No ampacity given.

### 2.3 AL1 (AAC) and AL3 (Aldrey/AAAC)

AL1, from BDK, with FB-AAC agreeing where both list the size:

| Designation | n×d mm | OD mm | R_dc20 | Rating A |
|---|---|---|---|---|
| 49-AL1 | 7×3.00 | 9.00 | 0.5776 | 225 |
| 48-AL1 | 19×1.80 | 9.00 | 0.5944 | 225 |
| 93-AL1 | 19×2.50 | 12.50 | 0.3081 (FB-AAC 0.3081) | 340 (FB-AAC 340) |
| 147-AL1 | 37×2.25 | 15.80 | 0.1960 | 455 |
| 243-AL1 | 61×2.25 | 20.30 | 0.1193 (FB-AAC 0.1193) | 625 (FB-AAC 625) |

FB-AAC states the rating conditions as 80 °C, 35 °C, 900 W/m², 0.6 m/s.

AL3, from WH (summariser; the source cites EN 50182:2001 Table F.18; no rating conditions stated):

| Designation | n×d mm | OD mm | R_dc20 | Rating A |
|---|---|---|---|---|
| 34-AL3 | 7×2.50 | 7.5 | 0.9572 | 170 |
| **49-AL3 ("AL3 50")** | 7×3.00 | 9.0 | **0.6647** | **210** |
| 66-AL3 | 19×2.10 | 10.5 | 0.5026 | 255 |
| 93-AL3 | 19×2.50 | 12.5 | 0.3546 | 320 |
| 117-AL3 | 19×2.80 | 14.0 | 0.2827 | 365 |
| 147-AL3 | 37×2.25 | 15.8 | 0.2256 | 425 |
| 182-AL3 | 37×2.50 | 17.5 | 0.1827 | 490 |
| 243-AL3 | 61×2.25 | 20.3 | 0.1373 | 585 |

### 2.4 French LV aerial bundled conductor (torsade, PRY-FR p. 29)

| Core | conductor Ø mm | Ø over insulation mm | mass kg/km | R_dc20 max |
|---|---|---|---|---|
| Al phase 35 | 6.9 | 10.3 | 145 | 0.868 |
| Al phase 70 | 9.8 | 13.6 | 260 | 0.443 |
| Al phase 150 | 14.0 | 17.6 | 475 | 0.206 |
| Almelec neutral messenger 54.6 | 9.3 | 12.8 | 225 | – |
| Almelec neutral messenger 70 | 10.1 | 13.3 | 250 | – |

German counterpart NFA2X 4x70 appears only in datasets (PP-K: r 0.443, x 0.069, max_i 0.270 kA; PP-D: x 0.07, c 12.8 nF/km, max_i 0.205 kA). The two pandapower files disagree on the ampacity (270 A vs 205 A).

---

## 3. LV underground cables: NAYY (DIN VDE 0276-603 / HD 603 S1 Part 3G), 0.6/1 kV, Al, PVC, 70 °C

### 3.1 Manufacturer data (FB-LV, NAYY-J, issue 08/14/2023; FB-NAY2Y identical R and ratings)

Column notes:
- Lb is the "specific inductivity" in mH/km.
- Ibl is the ampacity in air at 30 °C; Ibe is the ampacity in ground at 20 °C.
- Ins and Sheath are wall thicknesses (mm).
- X is **[computed]** from Lb.

| Type | Shape | R Ω/km (FB) | Ins mm | Sheath mm | OD mm (FB / HELU) | Lb mH/km | X **[computed]** | Ibl A | Ibe A | Ik 1 s kA |
|---|---|---|---|---|---|---|---|---|---|---|
| 4×50 SE | sector solid | 0.641 | 1.4 | 1.9 | 29.5 / 30.0 | 0.27 | 0.0848 | 119 | 144 | 3.8 |
| 4×70 SE | | 0.443 | 1.4 | 2.1 | 35 | 0.262 | 0.0823 | 152 | 179 | 5.32 |
| 4×95 SE | | 0.32 | 1.6 | 2.2 | 39 / 39.5 | 0.261 | 0.0820 | 186 | 215 | 7.22 |
| 4×120 SE | | 0.253 | 1.6 | 2.4 | 43 | 0.256 | 0.0804 | 216 | 245 | 9.12 |
| 4×150 SE | | 0.206 | 1.8 | 2.5 | 46 / 46.0 | 0.256 | 0.0804 | 246 | 275 | 11.4 |
| 4×185 SE | | 0.164 | 2.0 | 2.7 | 51 | 0.256 | 0.0804 | 285 | 313 | 14.1 |
| 4×240 SE | | 0.125 | 2.2 | 2.9 | 56 / 56.0 | 0.254 | 0.0798 | 338 | 364 | 18.2 |
| 4×300 SE | | 0.1 | 2.4 | 3.0 | 65.5 | 0.279 | 0.0876 | 400 | 419 | 22.8 |

- The FB R column is the standard maximum DC resistance at 20 °C. The values equal the IEC 60228 class-1/2 Al maxima, and the sheet labels the column only "conductor resistance".
- No capacitance is published by FB, BAY or HELU.

### 3.2 Standard ampacity table (BAY, reproducing HD 603 S1 Part 3G Tables 14 and 15; 70 °C conductor; three loaded cores; NAYY/NAY2Y column, "without concentric conductor")

| Area mm² | In ground 20 °C (Table 14), A | In air 30 °C (Table 15), A |
|---|---|---|
| 50 | 144 | 119 |
| 95 | 215 | 186 |
| 150 | 275 | 246 |
| 185 | 313 | 285 |
| 240 | 364 | 338 |
| 300 | 419 | 400 |

- These are identical to FB-LV.
- BAY gives only the 20 °C / 30 °C temperatures. The rest of the HD 603 reference installation (depth, soil resistivity, load factor) is not printed in BAY.
- HELU-S states that the DSO default load factor is 0.7 ("EVU-Last") and refers to DIN VDE 0276-1000.
- The usual VDE 0276-1000 conditions (0.7 m depth, 1 K·m/W, m = 0.7) are therefore **not directly confirmed for the LV table by a fetched page**. They are confirmed for MV by SK (section 4.2).

### 3.3 Dataset values for NAYY (secondary)

| Source | Type | r Ω/km | x Ω/km | C | max I A |
|---|---|---|---|---|---|
| PP (Heuck p. 744) | NAYY 4x50 SE | 0.642 | 0.083 | 210 nF/km | 142 |
| PP | NAYY 4x120 SE | 0.225 | 0.080 | 264 nF/km | 242 |
| PP | NAYY 4x150 SE | 0.208 | 0.080 | 261 nF/km | 270 |
| PP-K (Kerber nets) | NAYY 4x50 | 0.6417 | 0.084823 | 670 nF/km | 141 |
| PP-K | NAYY 4x150 | 0.2067 | 0.08042478 | 830 nF/km | 275 |
| PP-K | NAYY 4x185 | 0.165 | 0.08042478 | 830 nF/km | 313 |
| PP-K | NYY 4x35 (Cu) | 0.5240284 | 0.08513716 | 0 | 156 |
| SB | NAYY 4x150SE 0.6/1kV | 0.2067 | 0.0804248 | b 260.752 µS/km → C 0.830 µF/km **[computed]** | 270 |
| SB | NAYY 4x240SE 0.6/1kV | 0.1267 | 0.0797965 | b 273.319 µS/km → C 0.870 µF/km **[computed]** | 357 |

---

## 4. MV cables: N(A)2XS(F)2Y, DIN VDE 0276-620, single-core, XLPE, Cu screen, 90 °C

### 4.1 Construction (SK, 12/20 kV; FB-MV agrees on R and conductor Ø max)

| Al area / screen | Cond. Ø min–max mm | Inner semicon min mm | Insulation nom mm | Ø over ins. min–max mm | Outer semicon mm | Screen mm² | Sheath nom mm | OD SK / FB / WK mm |
|---|---|---|---|---|---|---|---|---|
| 1×50/16 | 7.7–8.6 | 0.3 | 5.5 | 20.2–21.7 | 0.3–0.6 | 16 | 2.5 | 32 / 29 / – |
| 1×70/16 | 9.3–10.2 | 0.3 | 5.5 | 21.9–23.4 | 0.3–0.6 | 16 | 2.5 | 33 / 31 / – |
| **1×95/16** | 11.0–12.0 | 0.3 | 5.5 | 23.5–25.0 | 0.3–0.6 | 16 | 2.5 | 35 / 32 / 34 |
| 1×120/16 | 12.3–13.5 | 0.3 | 5.5 | 24.3–27.0 | 0.3–0.6 | 16 | 2.5 | 36 / 34 / – |
| **1×150/25** | 13.7–15.0 | 0.3 | 5.5 | 25.8–28.5 | 0.3–0.6 | 25 | 2.5 | 38 / 35 / 36 |
| 1×185/25 | 15.3–16.8 | 0.3 | 5.5 | 27.4–30.1 | 0.3–0.6 | 25 | 2.5 | 39 / 37 / 38 |
| **1×240/25** | 17.6–19.2 | 0.3 | 5.5 | 29.9–32.6 | 0.3–0.6 | 25 | 2.5 | 42 / 40 / – |
| 1×300/25 | 19.7–21.6 | 0.3 | 5.5 | 31.9–34.6 | 0.3–0.6 | 25 | 2.5 | 44 / 42 / 42 |

- For 6/10 kV, SK gives insulation nominal 3.4 mm and the same conductor and screen. OD: 95 → 31, 150 → 34, 240 → 38 mm.
- In both SK and FB the screen is 16 mm² Cu up to 120 mm² and 25 mm² Cu from 150 to 300 mm². FB also lists a /16 screen variant for 150 to 240 mm².

### 4.2 Electrical data and ratings, 12/20 kV, Al (SK pp. 7 and 10)

**Rating conditions, SK p. 10, "nach DIN VDE 0276-620":**
- In ground:
  - load factor m = 0.7
  - laying depth 0.7 m
  - clear spacing 7 cm for flat formation
  - soil thermal resistivity "1/2,5 K·m/W" (i.e. 1.0 K·m/W moist and 2.5 K·m/W in the dried-out zone, VDE convention)
  - ground temperature 20 °C
- In air: m = 1.0, ambient 30 °C, flat spacing = D_A.
- Conductor 90 °C, short circuit 250 °C. No mutual heating from other systems.
- In pipes, derate by 0.85 if no calculation is made.

Row identity was confirmed from the rendered page image (trefoil pictogram for row 1, flat "ooo" for row 2).

| Al size | R_dc20 max | C_b µF/km | L_b trefoil mH/km | X trefoil **[computed]** | L flat R,T / S mH/km | I ground trefoil | I ground flat | I air trefoil | I air flat |
|---|---|---|---|---|---|---|---|---|---|
| 50 | 0.641 | 0.18 | 0.46 | 0.1445 | 0.76 / 0.68 | 172 | 195 | 185 | 219 |
| 70 | 0.443 | 0.20 | 0.43 | 0.135 | 0.73 / 0.65 | 210 | 237 | 231 | 273 |
| **95** | 0.320 | 0.22 | 0.41 | 0.1288 | 0.70 / 0.63 | **251** | 282 | 280 | 332 |
| 120 | 0.253 | 0.24 | 0.40 | 0.126 | 0.68 / 0.60 | 285 | 319 | 323 | 384 |
| **150** | 0.206 | 0.26 | **0.69 (as printed; see note)** | – | 0.66 / 0.58 | **319** | 352 | 366 | 432 |
| 185 | 0.164 | 0.27 | 0.38 | 0.1194 | 0.65 / 0.57 | 361 | 396 | 420 | 494 |
| **240** | 0.125 | 0.31 | 0.36 | 0.1131 | 0.62 / 0.54 | **417** | 455 | 496 | 581 |
| 300 | 0.100 | 0.33 | 0.35 | 0.110 | 0.61 / 0.53 | 471 | 510 | 569 | 663 |

SK also gives, for 95/150/240 mm²:
- charging current 0.8 / 1.0 / 1.2 A/km
- earth-fault current 2.4 / 2.8 / 3.4 A/km
- screen short-time current (1 s) 3.3 / 5.1 / 5.1 kA
- conductor short-time current (1 s) 8.9 / 14.1 / 22.6 kA

6/10 kV, Al (SK p. 5; same conditions):

| Size | R20 | C_b µF/km | L_b trefoil mH/km | I ground trefoil / flat | I air trefoil / flat |
|---|---|---|---|---|---|
| 95 | 0.320 | 0.33 | 0.37 | 248 / 281 | 278 / 333 |
| 150 | 0.206 | 0.39 | 0.34 | 315 / 350 | 364 / 432 |
| 240 | 0.125 | 0.47 | 0.32 | 413 / 452 | 494 / 583 |

FB-MV (NA2XS2Y and NA2XS(F)2Y, 12/20 kV) gives:
- Ibe (ground 20 °C): 95 → 251, 150 → 319, 240 → 417
- Ibl (air 30 °C): 280 / 366 / 496

These are identical to the SK **trefoil** values. FB does not state the formation.

### 4.3 Dataset values (secondary)

| Source | Type | r | x | c nF/km (or b) | max I A |
|---|---|---|---|---|---|
| PP (Heuck; "additional MV cables from Werth … Dreiecksverlegung") | NA2XS2Y 1x95 RM/25 12/20 kV | 0.313 | 0.132 | 216 | 252 |
| PP | NA2XS2Y 1x150 RM/25 12/20 kV | 0.206 | 0.116 | 250 | 319 |
| PP | NA2XS2Y 1x185 RM/25 12/20 kV | 0.161 | 0.117 | 273 | 362 |
| PP | NA2XS2Y 1x240 RM/25 12/20 kV | 0.122 | 0.112 | 304 | 421 |
| PP | NA2XS2Y 1x150 RM/25 6/10 kV | 0.206 | 0.110 | 360 | 315 |
| PP | NA2XS2Y 1x240 RM/25 6/10 kV | 0.122 | 0.105 | 456 | 416 |
| SB | NA2XS2Y 1x50 RM/25 12/20 kV | 0.64 | 0.145 | b 59.3761 µS → 189 nF **[computed]** | 158 |
| SB | NA2XS2Y 1x95/150/185/240 RM/25 12/20 kV | same as PP | same as PP | b = ω·c_PP (e.g. 78.5398 µS ↔ 250 nF) **[computed]** | same as PP |
| SB | NA2XS2Y 1x300 / 1x400 RM/25 6/10 kV | 0.1 / 0.078 | 0.0974 / 0.0942 | b 150.796 / 169.646 µS | 471 / 535 |
| SB | 1x630_RM/50 | 0.122 | 0.122522 | b 58.7478 µS | 652 |

### 4.4 French MV (PRY-FR p. 96, MTS 226 torsade EDR, NF C 33-226, 12/20 kV, 3 single cores in trefoil, screen earthed both ends)

Conditions (summer / winter):
- In air: 30 / 20 °C, sheltered from sun, cable against tunnel wall.
- Buried: depth 800 mm, soil 20 / 10 °C, soil resistivity 1.2 / 0.85 K·m/W.
- Losses increased by 25 % because the phase spacing is unknown.

| Al size | R_dc20 | R_ac 90 °C | X 50 Hz | C µF/km | Air summer | Air winter | Buried summer | Buried winter |
|---|---|---|---|---|---|---|---|---|
| 3×1×50 | 0.641 | 0.822 | 0.15 | 0.16 | 181 | 198 | 165 | 198 |
| 3×1×95 | 0.320 | 0.411 | 0.13 | 0.20 | 272 | 297 | 240 | 290 |
| 3×1×150 | 0.206 | 0.265 | 0.12 | 0.27 | 351 | 384 | 305 | 371 |
| 3×1×240 | 0.125 | 0.161 | 0.11 | 0.32 | 476 | 521 | 401 | 489 |

### 4.5 French LV underground (PRY-FR H1 XDV-AR/AS "Resonet", NF C 33-210, Al, XLPE, 90 °C)

Rated currents are taken from NF C 33-210 ed. 8/95, for a single cable:
- buried at 800 mm in soil of 1 K·m/W at 20 °C;
- in free air at 30 °C, sheltered from sun.

| Section | Enedis code | OD mm | R20 phase / neutral | Air 30 °C A | Buried 20 °C A | ΔU V/A/km |
|---|---|---|---|---|---|---|
| 3×50+50 | 61 48 373 | 29.0 | 0.641 / 0.641 | 149 | 160 | 1.20 |
| 3×95+50 | 61 48 456 | 33.0 | 0.320 / 0.641 | 241 | 234 | 0.64 |
| 3×150+70 | 61 48 468 | 39.5 | 0.206 / 0.443 | 324 | 300 | 0.43 |
| 3×240+95 | 61 48 475 | 50.0 | 0.125 / 0.320 | 439 | 388 | 0.29 |

---

## 5. CIGRE TF C6.04.02 / TB 575 (2014) benchmarks, as transcribed by pandapower (PP-C)

The original TB was not fetched.

| Name | type | r Ω/km | x Ω/km | c nF/km | max_i kA |
|---|---|---|---|---|---|
| CABLE_CIGRE_MV | cs | 0.501 | 0.716 | 151.1749 | 0.145 |
| OHL_CIGRE_MV | ol | 0.510 | 0.366 | 10.09679 | 0.195 |
| UG1 (LV) | cs | 0.162 | 0.0832 | 0 | 1.0 (placeholder) |
| UG2 | cs | 0.2647 | 0.0823 | 0 | 1.0 |
| UG3 | cs | 0.822 | 0.0847 | 0 | 1.0 |
| OH1 | ol | 0.4917 | 0.2847 | 0 | 1.0 |
| OH2 | ol | 1.3207 | 0.321 | 0 | 1.0 |
| OH3 | ol | 2.0167 | 0.3343 | 0 | 1.0 |

The CIGRE MV cable x = 0.716 Ω/km is far above any single-core XLPE value in section 4 (0.11–0.14). pandapower's transcription likely carries the TB's sequence or phase-domain conversion, so do not use it as a conductor reference. The LV max_i = 1 kA values are placeholders.

---

## 6. Discrepancies and notes

1. **pandapower NAYY capacitance looks like a units mix-up (unconfirmed).**
   - PP std_types give NAYY 4x50 c = 210 nF/km and 4x150 c = 261 nF/km.
   - PP-K (Kerber) gives 670 and 830 nF/km. ω·670 nF = 210.5 µS and ω·830 nF = 260.75 µS **[computed]**.
   - SimBench NAYY 4x150 b = 260.752 µS/km, i.e. C = 0.830 µF/km.
   - So the pandapower std-type "c_nf_per_km" for NAYY numerically equals the susceptance in µS/km of the Kerber capacitance. One of the two differs from the other by a factor of ω = 314. pandapower's 4x120 (264) > 4x150 (261) is also non-monotonic.
   - No fetched manufacturer page gives NAYY capacitance, so I cannot say which is right. This needs Heuck p. 744 or a manufacturer C value.
2. **SimBench LV NAYY reactances are ω × the Faber inductance.** 0.256 mH → 0.0804 Ω/km and 0.254 → 0.0798 **[computed]**. These match SB x = 0.0804248 and 0.0797965. Kerber's 4x50 x = 0.084823 = ω·0.27 mH.
3. **NAYY resistance in datasets.**
   - SB/PP-K use r = 0.2067 (4x150), 0.6417 (4x50) and 0.1267 (4x240).
   - The standard max R20 is 0.206, 0.641 and 0.125. SB 4x240 is 1.4 % above.
   - PP std types use 0.208 and 0.642, which are not R20 maxima (temperature unstated).
   - None of the datasets state a conductor temperature.
4. **NAYY ampacity.** PP 4x150 270 A / 4x50 142 A vs HD 603 in ground 275 / 144 A and in air 246 / 119 A. PP is close to the in-ground column but not equal. SB 4x240 = 357 A vs HD 603 364 A (ground) / 338 A (air).
5. **NA2XS2Y 12/20 kV.**
   - PP max_i equals the SK/FB trefoil in-ground values for 150 mm² (319). It differs for 95 (252 vs 251), 185 (362 vs 361) and 240 (421 vs 417).
   - PP r = 0.313 (95) and 0.122 (240) are below the standard max R20 (0.320, 0.125).
   - PP x and c are consistent with SK trefoil L and C_b to within about 3 %.
6. **SK misprint.** The 12/20 kV 150 mm² trefoil L_b is printed as 0.69 mH/km, which breaks the monotonic series (0.40 at 120 mm², 0.38 at 185 mm²). It is most likely a misprint. Do not use it without a second source.
7. **48-AL1/8-ST1A R_dc20:** 0.5939 (BDK, PP) vs 0.5946 (4S), a 0.1 % difference, probably from rounding of the stranding/lay factor. 24-AL1/4 and 34-AL1/6 differ similarly.
8. **AL1/ST1A ampacity.** All sources agree to the ampere (210 / 350 / 470 / 645 A for 50/8, 95/15, 150/25 and 240/40). Conditions are only inferred (section 2.1).
9. **OD varies by maker.** MV 12/20 kV 1×150/25: SK 38, FB 35, WK 36 mm. Use the maker's value or compute from the HD 620 layer thicknesses.
10. **Typical usage found.**
    - Germany: Kerber/Dickert reference LV feeders use NAYY 4x150 SE mains with NAYY 4x50 SE branch/service lines, and NFA2X 4x70 for overhead (PP-K/PP-D defaults).
    - France: Enedis LV underground uses H1 XDV-A 3×150+70 and 3×240+95 Al (Enedis codes on PRY-FR). LV overhead uses aerial bundles of 3×70 or 3×150 Al + 54.6 or 70 Almelec neutral. MV uses 3×1×150 and 3×1×240 Al 12/20 kV (NF C 33-226).
    - Norway: FeAl 35/50 (56-AL1/9 and 80-AL1/13-ST1A) distributor stock items.
    - No primary DSO planning standard stating "standard sizes" was fetched for any country.

## 7. Gaps

- No NAYY capacitance from a primary source (see note 1). No NAYY zero-sequence data.
- No conductor GMR or R_ac anywhere for overhead conductors. Must be computed from stranding (data in section 2.1).
- No primary EN 50182 annex text. Conditions are taken from Faber AAC only.
- Netherlands (e.g. Alliander/Enexis 4×150 Al, XLPE MV), Spain (RV/RH5Z1, Iberdrola/Endesa NI/MT documents), Italy (e-distribuzione DC 4385 etc.) and Nordic cables (AXMK, AXCMK, AXAL-TT): not researched for lack of time.
- Kerber thesis and CIGRE TB 575 originals: not fetched (bot challenge / paywall).
