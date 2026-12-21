# Reference distribution-transformer types: review and integration plan

Status: planning note (temporary; delete when the series merges).
Date: 2026-12-21. Baseline: `main` at 57d03d2c6.
Scope: a library of representative distribution-transformer types that
BMOPFTools can match a case's transformers against, check them with, and (on
request) snap them to.

Evidence grades used throughout this note. Vendor names below are research
notes; per §5.1 they do not reach entries, ids or docs:

- **A**: read in the text of a standard or regulation. The IEC 60076 parts and
  IEEE C57.12.00-2021 were read from the licensed copies in
  `transformer-testing-tutorial/standards/`. The EU and DOE tables were read
  from EUR-Lex and the eCFR, and agree with IEC TS 60076-20:2017 Tables 4–5.
- **B**: a published utility specification, read.
- **C**: a vendor catalogue, a software default, or a value derived from A/B
  numbers by a stated formula.
- **U**: unverified (secondhand, paywalled, or recalled). Nothing graded U is
  encoded.

---

## 1. Findings in brief

1. **Region decides impedance, and the gap is large.** IEC 60076-5:2006
   Table 1 gives recognized *minimum* short-circuit impedances of 4.0 % up to
   630 kVA, 5.0 % to 1250 kVA, and 6.0 % to 2500 kVA (A). European practice
   sits on or just above those minimums: 4 % up to 630 kVA and 6 % from
   800 kVA (C, Siemens planning data). UK ENWL ES322 specifies 4.75 % for
   every rating from 25 to 1000 kVA (B). North American single-phase
   pole-top units are 1.3–2.5 % (B, Snohomish PUD). OpenDSS's silent default
   is 7 % with X/R = 17.5 (C). No single default is right everywhere.
2. **Losses are regulated; impedance is mostly not.**
   - EU Reg. 548/2014 as amended by 2019/1783 and US 10 CFR 431.196 set loss
     limits by rating (A).
   - For two-winding units, impedance is regulated only through a minimum
     (IEC) and a tolerance: ±7.5 % above 2.5 % impedance and ±10 % at or
     below it (IEEE C57.12.00-2021 §9.2). IEC 60076-1:2011 Table 1 gives
     ±7.5 % at or above 10 % impedance and ±10 % below it (A).
   - So a library can anchor losses to law, but impedance only to minimums
     and to practice.
3. **The EU regulation already contains a rating law.** It tabulates Pk and P0
   for each standard rating and prescribes linear interpolation between rows
   (A). That gives the series resistance (%R = Pk/S) and the core
   conductance as functions of `s_rating` with no fitting. Combined with
   %Z, it also gives X/R: on Tier 2, X/R rises from 3.0 at 100 kVA to 4.8 at
   400 kVA (4 %), and is about 8 at 630–1000 kVA (6 %) (C, derived).
4. **The US regulation does not separate core from copper loss.** DOE fixes
   only the efficiency at 50 % load, that is P0 + 0.25·Pk (A). Splitting it
   needs an assumption, and the library must label that assumption.
5. **Small North American units have X/R below 1.** ABB's typical 25 kVA,
   7200–120/240 V unit, from its 2002 guide, has 104 W no-load loss, 419 W
   total loss and 1.6 % impedance. That gives %R 1.26 %, %X 0.99 % and
   X/R = 0.78 (C, derived). A rule of thumb that X/R rises from about 2 is
   wrong for this class.
6. **Split-phase units need half-winding impedances.** The 120 V
   fault-current impedance in the Snohomish table is about 1.37–1.46 times
   the 240 V value (B). ABB gives a half-winding rule of 1.5 R + j2.0 X
   (C). The testing atlas shows that applying 2.7 % on the 120 V base gives a
   4× ohmic error, and that equal generic reactances give +46 % (C).
7. **Topology coverage is good; three gaps matter for a library** (§4).
   Wye–wye, delta–delta, Yzn/Dzn, ZN earthing and open banks all exist as
   documented compositions. The three gaps:
   - three-limb core zero-sequence magnetizing (TM-3P-07, "Not modeled");
   - four-wire high-leg delta (240/120 V), which is not documented;
   - library types that expand to several objects (Yzn), which need a
     compiler step.
8. **Usefulness: check against a declared region, snap deliberately, record
   every unit** (§3). The precedents for curated reference data are
   PGLib-OPF, pandapower standard
   types, SimBench and CIM catalogues. The documented harms all come from
   silent or implausible defaults (OpenDSS 7 %, GridLAB-D taxonomy, the
   LVNS 800 kVA assumption). The best-supported first deliverable is a
   plausibility check against a declared region.
9. **Snapping assigns a reference unit close to a real one, and endorses no
   manufacturer.** Every entry is a whole unit with a complete, mutually
   consistent parameter set. A utility purchase specification or a
   regulation or standard class defines it. Vendor catalogues and nameplates
   only corroborate: they never define an entry, appear in its id, or get
   named in the docs prose (§5.1). Snapping is a deliberate augmentation
   step. Afterwards the case contains a plausible real transformer that may
   not be the one installed. The regulation limits and IEC minimums also
   act as gates that every entry must pass, and they back the plausibility
   check. Two pages describe what the default
   pipeline does, `tutorial_nameplate.md` §3 and
   `tutorial_transformer_tests.md` §8. They need one added sentence each,
   pointing at the opt-in snap.

---

## 2. State of the art: distribution transformers by supply system

The organizing axis is the LV supply system, not the region. The LV system
decides the topology. The region then decides the parameter values.

| Family | Where | Topology (BMOPF) | Typical ratings | Key sources |
|---|---|---|---|---|
| F1 Three-phase four-wire 230/400 V, ground/kiosk | EU, UK (433-250 V), AU/NZ (433 V), India (433 V), China | `delta_wye` Dyn11 (DE: Dyn5) | 100–1000 kVA (R10 series: 100, 160, 250, 315, 400, 500, 630, 800, 1000) | IEC 60076-1 §5.1.2 (R10), -5 T1; EU 548/2014 T I.1; ENWL ES322; IS 1180 |
| F2 Three-phase pole-mount, rural | EU (Yzn5/Yzn11 in some countries), AU/NZ (25–315 kVA) | `delta_wye`, or Yzn as a composition | 25–315 kVA | EU 548/2014 T I.6 (relaxed pole-mount losses); Western Power catalogue |
| F3 Split-phase 120/240 V (single-phase three-wire) | North America; also Japan 105/210 V, rural Ireland/UK (U) | `center_tap` | 10–167 kVA | IEEE C57.12.00 §5.7.1 (additive polarity ≤ 200 kVA, ≤ 8660 V), Table 7 (half-winding loading); 10 CFR 431.196; Snohomish PUD; ABB 2002 |
| F4 Single-phase 230/250 V | UK single-phase ground units, AU/NZ two-bushing units | `single_phase` | 25–100 kVA | ENWL ES322; EU T I.1 does not cover these (IEC TS 60076-20 Table 1 gives PEI only) |
| F5 SWER | AU/NZ, rural Africa, Brazil (MRT) | `single_phase` to earth (distribution); `single_phase` phase-to-phase primary (isolating) | 10, 25 kVA (12.7/19.1 kV to 250 or 2×250 V); isolating 63/200 kVA | Western Power catalogue; existing SWER tutorial and fixture |
| F6 NA three-phase pad-mount | North America | `single_phase` wye–wye bank (grounded wye–wye), or `delta_wye` | 45–2500 kVA, 208Y/120 or 480Y/277 V | C57.12.34 (paywalled; impedance bands disagree between secondary sources, U); DOE |
| F7 NA banks and legacy connections | North America, Japan | open wye–open delta (composition); high-leg 4-wire delta (gap) | — | textbook practice (U) |
| F8 Step voltage regulators | NA MV feeders | `single_phase_autotransformer`, `open_delta_regulator` | ±10 % in 32 steps (C, OpenDSS default; C57.15 text U) | IEEE 13/34/123 decks |
| F9 OLTC distribution transformers | UK option, DE rONT | F1 + `tap_min`/`tap_max` | as F1 | ENWL ES322: +7.5/−12.5 % in 2.5 % steps, 9 positions (B) |

Construction variants change the loss table or the rating range, not the
circuit model. Liquid-immersed vs dry-type (IEC 60076-11; EU Table I.2),
amorphous cores (lower P0) and CSP units (IEC 60076-13; a protection variant)
are recorded as attributes of a type, not as types.

**Rare, excluded from v1:** Scott-T, Yyn0 with a tertiary, Dzn0, and
three-winding distribution units.

### Parameter laws per family, with grades

- **F1 impedance.** 4 % up to 630 kVA and 6 % from 800 kVA in DE practice
  (C). The IEC minimum is a floor (A). UK practice is a flat 4.75 % (B).
  India uses 4.5 % ±10 % for 315 kVA (B, WBSEDCL).
- **F1 losses.** EU Tier 1 for the in-service fleet and Tier 2 for new
  purchases, by linear interpolation (A).
  - Spot values (W): 100 kVA Pk 1250 / P0 130; 400 kVA 3250 / 387;
    630 kVA 4600 / 540; 1000 kVA 7600 / 693 (Tier 2).
  - Pre-2015 stock is worse than Tier 1. The library has no source for how
    much worse, so it encodes Tier 1 as the fleet value and marks it as an
    upper bound on efficiency, not a typical value.
- **F3 impedance.** 1.30–1.50 % full winding (240 V) for pad-mounts and
  1.40–1.70 % for overhead units; 1.78–2.49 % half winding (120 V) (B, one
  utility).
  - X/R ≈ 0.8 at 25 kVA (C, ABB, one unit).
  - The split of the half-winding impedance needs a rule. Two candidates
    exist: ABB 1.5R + j2.0X, and Kersting's interlaced split
    X_H = 0.8X, X_L = 0.4X. The plan encodes both as named conventions,
    with the testing atlas's evidence.
- **F3 losses.** DOE efficiency at 50 % load (A). The P0 : Pk split is an
  assumption, set from ABB's typical unit (104 W : 315 W at 25 kVA) and
  labelled C.
- **No-load current I0.** 0.2–0.35 % for 250–630 kVA pandapower types (C),
  and ≤ 2 % in an Indian specification (B). The IEC tolerance is +30 % of the
  design value (A). This is the weakest parameter, so the library encodes a
  band, not a value.
- **Taps.**
  - IEC/EU: ±2 × 2.5 % off-load (C).
  - UK: ±2.5/±5 % off-load (B).
  - India: +5/−7.5 % (B).
  - NA pole-top: U. C57.12.20 is not yet read, so not encoded.

### What other tools ship (prior art)

| Tool or dataset | What it ships | Lesson |
|---|---|---|
| OpenDSS | 1000 kVA, XHL 7 %, %R 0.2 % per winding, lossless core | A substation-like default applied to any omitted field; `I.PROV.DSS_DEFAULT_XFMR` already flags it |
| pandapower std_types | 10 and 20/0.4 kV Dyn5/Yzn5 types with vk, vkr, pfe, i0; no source given | Typical types are expected by users; unsourced values cannot be audited |
| SimBench | 6 % for 250–630 kVA, 4 % at 160 kVA | Disagrees with 4 % practice at ≤ 630 kVA; libraries diverge |
| GridLAB-D taxonomy feeders | Single-phase %Z falls with kVA (25 kVA: R 0.6 %, X 0.4 %; 50 kVA: R 0.3 %, X 0.2 %) | The falling trend and the 0.36 % magnitude at 50 kVA are implausible; the low X/R alone is not |
| IEEE EU LV feeder (LVNS-derived) | Every LV transformer 800 kVA | A size assumption carried into many studies (arXiv:2009.14240) |
| CIM (IEC 61968-11) | `TransformerTankInfo` catalogue + `TransformerTest` objects | The standard data model separates catalogue type, test, and asset; we should mirror that split in provenance |

---

## 3. Is this useful, or annoying to power engineers?

**Where the literature supports usefulness**

- **Benchmark curation.** PGLib-OPF filled missing limits with documented
  reasonable values. `augmentation.md` already cites it as the precedent for
  `augment_case`.
- **Synthetic and GIS-derived models need defaults.** A GIS-to-LV pipeline
  replaces unknown cable types with the most common type (arXiv:2310.00382).
  The SMART-DS and RNM-US generators assign equipment from catalogues.
- **Model error is real and nameable.** Sandia studies list transformer
  rating, connection and ratio errors among utility-model errors (OSTI
  1344143, 1640746). A plausibility band is a cheap detector for these.
- **The parameters matter for the results.** The closed-form voltage drop
  across a transformer at full load and 0.95 pf, Δv ≈ r cos φ + x sin φ,
  shows this (computed for this note):
  - A Tier 2 400 kVA, 4 % unit drops 1.99 %.
  - The OpenDSS default drops 2.57 %.
  - For a 25 kVA split-phase unit, the realistic value is about 1.5 %, but
    the OpenDSS default still gives 2.57 %.

  LV fault current scales as 1/z: 71 × rated current at 1.4 %, 25× at 4 %,
  14× at 7 %. Hosting-capacity results are sensitive to R/X (Bletterie,
  TU Graz; Kadam, Bletterie and Gawlik, Energies 2017).

**Where it becomes harmful or annoying**

- **Silent defaults that look like data.** OpenDSS's 7 % on a 25 kVA unit,
  and GridLAB-D's implausible trends, propagate into published results
  unnoticed.
- **One region's practice applied to another**, for example IEC 4 % applied
  to an NA pole-top unit (about 3× too high).
- **Snapping measured or nameplate data to a catalogue value.** It destroys
  information, and engineers will reasonably distrust a tool that does it.
- **Noise.** A finding on every transformer of a case that is fine buries the
  real ones.
- **No literature quantifies the harm of transformer defaults specifically.**
  The agent found no CIGRE or CIRED study on this. The argument is by analogy
  to the documented cases above, and the docs must say so.

**Design consequences** (each maps to a rule in §5):

1. Checking is the lighter use and needs no snap. It reports only
   outliers.
2. The snap is deliberate and whole-unit. The user turns it on and chooses
   the mode (§5.4). The default mode keeps supplied values and fills the
   rest from the matched unit. Topology (subtype, connection, terminal maps)
   is never changed.
3. No region, no snap. The region is declared in config. It may be
   suggested from frequency plus LV voltage, but that is reported, never
   applied.
4. Every snapped value names its unit: the entry id, the document it comes
   from (specification clause or regulation table), and the
   entry's evidence grade. The regional band, built from the gates and the
   spread of entries, is recorded beside it.
5. Offer bracketing, not just a point value, through a scenario edit
   (low/high band) so that a study can show whether the conclusion depends on
   the assumption.

---

## 4. Gaps in BMOPFTools' transformer coverage

| Gap | Common? | Status today | Action |
|---|---|---|---|
| Three-limb core zero-sequence magnetizing (YNyn core-type units: NA three-phase pad-mounts, China Yyn0) | Very | TM-3P-07 "Not modeled" | Out of scope for the library. Record `core_form` in types so the field is ready; add a "model cannot represent" note to matched YNyn types. Propose separately. |
| Four-wire high-leg delta 240/120 V (one center-tapped leg) | Common in older NA | Not documented as a composition | Check expressibility (closed: one `center_tap` + two `single_phase`; open: one `center_tap` + one `single_phase`); add a compositions section and an OpenDSS cross-check fixture |
| Missing leakage silently means an ideal winding | — | `get(...,0.0)` in `ext/BMOPFOpfExt/transformer.jl`; `_check_transformer_ideal` skips absent x, and completeness has no check | Add a finding; independent of the library, so a separate small PR |
| Yzn / Dzn as one library type | Common in some EU rural networks | Three `n_winding` objects | v1 matches only single-object types; a type-to-objects compiler comes later |
| Upper-bound %Z and X/R plausibility | — | Only a lower bound (`xfmr_z_min_pu`) | Library-driven bands (PR 2) |
| `center_tap` wording | — | Docs say "North-American 120/240" | Generalize: Japan 105/210 and 2×250 V SWER use the same subtype |
| Regulator rating convention | — | `s_rating` required for regulators | A C57.15 regulator's kVA is throughput × regulation range; document before typing regulators |
| Discrete tap steps | — | Continuous only | Library records step size; use stays deferred |

---

## 5. Integration design

### 5.1 Data: `data/transformer_types.toml`

This follows the `data/load_law_presets.toml` precedent: a `[sources.*]`
block and `[[unit]]` entries, each citing its document, table and page, with
values exactly as printed.

**Each entry is one reference unit, close to a real one, endorsing no
manufacturer.** A unit is one rating at one voltage ratio. Its parameters
are fixed by a defining source that a utility or a standards body
publishes. Parameters are never interpolated between units. A *series*
groups the units of one defining source.

Allowed defining sources:

- **Utility purchase specification (grade B).** The unit is what the utility
  buys: ENWL ES322 (UK), WBSEDCL under IS 1180 (India), and, once sourced,
  Australian DNO specifications. A utility is not a manufacturer, and
  naming its specification endorses nothing.
- **Regulation or standard class (grade A).** For example, an EU 548/2014
  Tier 1 (Ck-A0) or Tier 2 (Ak, A0 − 10 %) unit at a rating and an
  impedance from the IEC 60076-1 R10 series. Its losses are the class limits
  and its uk is the impedance customary for the rating. Manufacturers build
  to these class limits, so such a unit is close to real.
- **Utility-published fleet data (grade B for the quantities it gives).** For
  example, the Snohomish PUD split-phase impedances.

Vendor documents corroborate; they never define. Vendor catalogues,
typical-performance examples and nameplates are corroborating evidence only.
They are recorded in a unit's `corroboration` list and used when the band
is computed and in the review of each entry. They are never the defining
source, never part of an id, and never named in the docs prose. The Siemens
planning sheet, for example, lists the same P0/Pk as the EU Tier 1 class at
every rating with uk 4 %/6 %. It corroborates the A-grade EU units; it does
not define them.

**Ids describe the unit.** The pattern is
`<region>-<phases>-<vector group>-<V1>-<V2>-<rating>-<distinguisher>`, for
example `EU-3P-Dyn5-20kV-400V-400kVA-uk4-tier1` or
`UK-3P-Dyn11-11kV-433V-500kVA`.

```toml
[sources.eu_548_2014]
citation = "Commission Regulation (EU) No 548/2014, consolidated 2019-11-14, Annex I, Table I.1"
url = "https://eur-lex.europa.eu/eli/reg/2014/548/2019-11-14/eng"
kind = "regulation"; grade = "A"

[[unit]]
id = "EU-3P-Dyn5-20kV-400V-400kVA-uk4-tier1"
series = "eu_548_2014_tier1"; family = "F1"; region = ["EU"]; frequency_Hz = 50
subtype = "delta_wye"; vector_group = "Dyn5"
s_rating_kVA = 400; v_primary_V = 20000; v_secondary_V = 400
uk_percent = 4.0   ; uk_source  = "IEC 60076-5:2006 Table 1 minimum; customary at <= 630 kVA"
pk_W = 4600; p0_W = 430   ; loss_source = "Table I.1, Tier 1, Ck and A0"
i0_percent = "not defined"                      # absent stays absent
taps = { range = [-0.05, 0.05], step = 0.025, kind = "off_load" }
corroboration = ["vendor_catalogue_de_2016"]   # catalogue rows equal; not named in docs
```

Rules for entries:

- **Grade U never enters the file.** C is for a composite or derived
  quantity, such as a loss split set by assumption, and is always labeled.
- **Each quantity names its defining source.** A quantity no defining source
  gives, such as no-load current, stays absent. A labeled assumption may
  fill it only in a separate composite entry (`composite = true`).
- **Gates.** The test suite checks every entry against the applicable law
  and minimums, with a recorded reason for any exception:
  - EU 548/2014 Tier 1/Tier 2;
  - 10 CFR 431.196;
  - IEC 60076-5 Table 1 (North American units are exempt by region).

  A utility-specification unit that fails its region's gate is a data error
  and fails the test.
- **Vintage is a property of the unit.** The Tier 1 and Tier 2 versions of a
  rating are separate entries. The `vintage` option (§5.4) selects between
  them.

Units definable from documents read so far (v1 candidates):

| Series (defining source) | Units | Grade | Corroboration | Lacks |
|---|---|---|---|---|
| EU 548/2014 Tier 1 and Tier 2, with customary uk | 100–3150 kVA, 10 and 20 kV / 400 V, Dyn5 and Dyn11 variants; uk 4 % (≤ 630) / 6 % (≥ 800) | A (losses), A/C (uk: IEC minimum, customary) | vendor catalogue, rows identical to Tier 1 | I0 |
| ENWL ES322 Issue 12 | 25–1000 kVA, 6.6 and 11 kV / 433-250 V, Dyn11, 4.75 %, Tier 2 losses; 1-ph 25/50/100 kVA 11 kV / 250 V | B | — | I0 |
| WBSEDCL 315 kVA, IS 1180 level 2 | 315 kVA, 11 kV / 433 V, Dyn11, 4.5 %; loss limits at 50 % and 100 % load | B | — | I0 (limit only) |
| Snohomish PUD + DOE 10 CFR 431.196 (composite) | 15–167 kVA split-phase: %Z at 240 V and 120 V (B); losses at the DOE 50 %-load efficiency, split P0 : Pk by a labeled assumption (C) | B / A / C | vendor typical 25 kVA unit and a 50 kVA nameplate, for the loss split and X/R | I0 |

### 5.2 Code: `src/augmentation/transformer_types.jl`

| Function | Does |
|---|---|
| `transformer_unit(id)`, `transformer_units(; region, family, subtype, series)` | Lazy-cached loader, as `load_law_preset` |
| `unit_parameters(unit, t)` | The unit's BMOPF fields on the voltage base of transformer `t`: r/x per winding by the documented split convention, `g_no_load` from P0, `b_no_load` from I0 when stated, taps. Uses `_xfmr_pu` for the base logic. |
| `match_transformer_unit(net, id; region)` | Ranks units by subtype, vector group, voltage ratio, frequency and rating. Returns the evidence for each criterion and the ranked list. Reads the case; writes nothing. |

### 5.3 Diagnostics (in `analyze`, opt-in by declared region)

The regional band is the envelope of the gates and of the units in the
library for that region, family and rating. It is a property of the library,
recomputed from it, never stored by hand. New Finding codes, with names to be
aligned with the registry conventions:

- `W.PROV.XFMR_Z_ATYPICAL`: %Z outside the band for the region and rating.
  The message gives the value, the band and the nearest unit.
- `W.PROV.XFMR_XR_ATYPICAL`.
- `W.PROV.XFMR_LOSS_ATYPICAL`: %R implies Pk above every unit of the
  rating's gate class.
- `I.PROV.XFMR_RATING_OFF_SERIES`: `s_rating` is not a rating of any unit for
  the region; informational only.
- `W.COMP.XFMR_LEAKAGE_ABSENT`: belongs to the separate PR (§4), not the
  library.

With no region declared, the pass emits one `I.` finding saying it was
skipped, and nothing else.

### 5.4 Snap (augmentation pass 7, opt-in)

```toml
[augment.transformer_snap]
enabled  = false
region   = ""                 # required; empty = pass refuses with a finding
mode     = "fill_missing"     # "fill_missing" | "replace"
vintage  = "any"              # "any" | "tier1" | "tier2"   (gate class of the unit)
series   = []                 # restrict to named series; empty = all for region
rating_mismatch = "skip"      # "skip" | "per_unit"   (see below)
min_grade = "C"
half_winding_rule = "rh15_xh20" # center_tap only: rh15_xh20 (half winding = 1.5R + j2.0X) | kersting_interlaced
fields   = ["leakage", "no_load"] # "taps" opt-in: a tap range makes the tap an OPF decision
treat_zero_as_missing = false   # true for imports that write 0 placeholders
```

- **Matching.** Subtype and connection must agree. Voltage ratio and
  frequency must agree within tolerance. A tie is broken by `series` order,
  then grade; a remaining tie is listed and nothing is snapped.
- **`fill_missing`.** The unit's parameters fill only absent fields. Supplied
  fields stay, and a supplied field outside the band also raises the §5.3
  warning.
- **`replace`.** The matched unit's parameter set replaces leakage, no-load
  shunt and tap range as a whole. This gives one consistent reference unit instead
  of a mix. The manifest records every old value. `s_rating` is replaced only
  when the match was exact.
- **Rating mismatch.** With the default `skip`, a transformer whose
  `s_rating` matches no unit is reported and left alone. `per_unit`
  transfers the per-unit parameters of the nearest-rated unit to the case's
  rating and base. That is common planning practice, but the result is no
  longer exactly the reference unit, so the manifest note says so.
- **Records.** Each manifest entry has rule `transformer_snap:<unit id>`, and
  the note gives the defining source, table or row, and grade. Confidence is `:heuristic` for
  every snapped value, whatever the unit's grade (decided 2026-12-21); the
  grade is in the note.
  `meta.provenance.transformer_snap[<id>]` stores the unit id, mode, band and
  any per-unit transfer. It survives `write_bmopf`/`parse_bmopf`, as thermal
  hints do.

### 5.4a Prior prototype: AU-QLD library (closed PR #234, branch `data-library`)

A June 2026 prototype exists. It consists of
`src/augmentation/transformer_library.jl` and
`src/io/data/transformer_library.json`, wired as `fix_case` pass 10 under
`apply_snap_transformer_library!`. Background notes are in
`BackgroundData/Transformers/transformer_library.md`. It has 11 AU-QLD
entries from 10 to 1500 kVA, stored as `z_pct`, `xr_ratio`,
`g_no_load_pct`, `mag_current_pct` and taps.

**What carries over:**

- the region tag and region-agnostic matcher;
- the HV-envelope gate, which rejects transmission units;
- the per-subtype field table and base conversion;
- skipping the magnetizing branch on line-to-line single-phase units, for
  example SWER isolating units;
- `TransformEntry` provenance;
- its 127-line test file, as a starting point.

**What must change to meet this plan:**

| Prototype behavior | Plan |
|---|---|
| Fills fields that are absent or zero | Absent only by default. An explicit 0 leakage is a deliberate ideal unit (`I.DOM.XFMR_IDEAL`), and an explicit 0 neutral impedance means solid ground. Add `treat_zero_as_missing = false` for PowerIO imports that write zeros. |
| Writes all leakage on the from winding (`_to` = 0); `center_tap` gets one value | Use the documented equal-per-unit split. `center_tap` needs half-winding values (§1 item 6), or the leg voltages are wrong. |
| Writes legacy `r_series`/`x_series` for Yd/Dy and reads `v_ref_from` | Use the current fields (`r/x_series_from`/`_to`, `v_nom_from`); the legacy fields now raise `W.MIGRATE.XFMR_SERIES_FIELDS`. |
| Nearest rating by log distance (120 → 100 kVA) | This is the plan's `rating_mismatch = "per_unit"` option; the default is `skip`. |
| `fix_case` pass 10 | `augment_case` pass 7. `fix_case` does structural repairs, and pass 10 is already `snap_transformer_impedance`. The ordering after `from_dss` recovery is kept by running `augment_case` after import. |
| Global sanity band [3 %, 8 %] | Region-specific bands (§5.3). A North American 1.4 % unit is correct, not an outlier. |

**Data quality**, checked for this note against the secondhand
AS 2374.1.2 MEPS minimums (25 kVA 98.28 %, 63 kVA 98.62 %, 100 kVA 98.76 %,
200 kVA 98.94 % at 50 % load):

- The entries reach 98.32 %, 98.66 %, 98.77 % and 99.06 %. The losses
  therefore sit at the MEPS limit, as a regulation-class unit should.
- The split is set by the X/R ladder and the core-loss percentages, and
  neither has a cited per-rating source. It is core-heavy: P0 is 1.5–1.7×
  EU Tier 1 P0 at 100–630 kVA, while Pk is below Tier 1. That matters for
  energy-loss studies, because no-load loss runs all year.
- The ladder is not monotonic: 1000 kVA 6.0 % but 1500 kVA 5.5 %, and the
  50 %-load efficiency drops from 99.35 % at 630 kVA to 99.25 % at
  1000 kVA. Check this against the source.
- Magnetizing current: the prototype's 1.0–2.5 % is 1.25–3× STNW3369's
  "typically 0.8%" for modern units. A Tier-2-like (modern) QLD unit should
  use 0.8 % (grade B). The higher values fit only pre-CRGO units
  ("up to 5%"), which could become a legacy entry.
- Vector group Dyn1 (from the Horizon Power WA specification) conflicts with
  Dyn11 in the AU network review. The review gives Dyn11 for Energex at
  grade B.
- **%Z ladder: settled by Energex and Ergon (read 2026-12-21).** The two
  pages list the same "transformer nominal impedance" for each
  "network rating":

  | kVA | Type | %Z |
  |---|---|---|
  | 25 | pole mount | 3.30 % |
  | 63 | pole mount | 4.00 % |
  | 100 | pole mount | 4.00 % |
  | 200 | pole mount | 4.00 % |
  | 315 | pole and padmount | 4.00 % |
  | 500 | pole and padmount | 4.00 % |
  | 750 | pole mount | 5.00 % |
  | 1000 | pole mount | 5.00 % |
  | 1500 | pole mount | 6.25 % |

  The pages give maximum LV three-phase fault currents at 90 % of nominal Z
  ("standards allow for a ±10% tolerance") with an infinite HV bus at
  1.0 p.u. Recomputed for this note, I = S / (√3 · 433 V · 0.9 · z)
  reproduces all nine printed currents to the printed 0.1 kA; 415 V does
  not. The LV rated voltage is therefore 433 V.

  Sources: https://www.energex.com.au/our-network/fault-levels and
  https://www.ergon.com.au/network/our-network/fault-levels (grade B,
  utility-published).

  Consequences:
  - The review's 4.75 % (vendor datasheets) is not the QLD nominal.
  - The prototype is right up to 500 kVA, but wrong at 1000 kVA (6.0 %
    against 5.00 %) and at 1500 kVA (5.5 % against 6.25 %).
  - The prototype's 10, 50, 63 and 630 kVA rows are not on the list. The
    63 kVA row (3.3 %) conflicts with the published 4.00 %.
  - The QLD rating series is 25, 63, 100, 200, 315, 500, 750, 1000 and
    1500 kVA, not the IEC R10 series.

- **Horizon Power specification read directly (2026-12-21).**
  *Specification – Distribution Transformers*, HPC-8DJ-07-0001-2013,
  updated 28 July 2023; Western Australia, regional; grade B. It is the
  origin of the prototype's ladder and of Dyn1. Every value below is as
  printed:

  | Unit (table) | Ratings | Voltages | Connection | %Z |
  |---|---|---|---|---|
  | Single-phase aerial (T4) | 10 kVA; 10 & 25 kVA; 25 kVA | 11-6.38 kV; 12.7, 19.1 (SWER, single MV bushing) and 22 kV; 33 kV / 480-240 V | double wound, two LV windings with series/parallel links (480/240 V three-wire or 240 V two-wire; delivered at 240 V) | 3.3 % for all types |
  | Three-phase aerial (T5) | 25, 63, 100, 200, 315 kVA | 11-6.38, 22, 33 kV / 415 V | "Group 3 – Delta Star Vector Group Dyn1" | 3.3 % (25–63), 4.0 % (100–315) |
  | SWER isolation (T6) | 63, 200, 315 kVA | 33/19.1 and 22/12.7 kV | two MV bushings to one SWER bushing | 3.5 % for all types |
  | MPS ground-mounted (T7) | 160, 315, 630 kVA | 11-6.38, 22, 33 kV / 415 V | not stated in the table | 4.0 % |
  | Non-MPS ground-mounted (T8) | 160, 315, 630, 1000 kVA | as T7 | not stated in the table | 4.0 % (160–630), 6.0 % (1000) |

  - **Taps (§4.9, Table 3).** Off-circuit, seven positions on the HV
    winding, +10 % to −5 % in 2.5 % steps. Position 1 is the full winding;
    the nominal tap is position 5.
    - Printed anomaly: the 19.1 kV rows 6–7 read 18,525 V and 18,050 V.
      They should be 18,622.5 V and 18,145 V on a 2.5 % step. Transcribe
      them as printed and record the discrepancy.
  - **Losses (§4.15.1).** "Must meet or exceed" AS 2374.1.2 Table 1 MEPS.
    Tenders are compared on capitalized loss (no-load loss at
    AUD 62,635/kW, load loss at AUD 2,029/kW, 50-year life). The note gives
    AUD 5,000–7,200/kW as the typical Australian no-load figure.
    - The schedules (Appendix C) are blank vendor forms. The specification
      gives no P0, Pk, I0, X/R or zero-sequence values.
  - **Impedance (§4.15.3)** is "generally as specified", at rated current on
    the principal tap.
  - **The single-phase regulation test** loads one LV winding to half the
    rating with the other open. That is the half-winding condition of
    §1 item 6, so `center_tap` snapping needs a half-winding rule for these
    units too.
  - **Regional difference from Queensland.** Horizon and Energex/Ergon agree
    at 25 kVA and at 100–315 kVA. Horizon gives 3.3 % at 63 kVA, where
    Energex/Ergon give 4.00 %, and 6.0 % at 1000 kVA, where they give
    5.00 %. Horizon's LV rating is 415 V; the Energex fault currents imply
    433 V.
    - The prototype mixed regions. It labeled Horizon's WA ladder "AU-QLD"
      and extended it to ratings neither utility lists. The library should
      carry `AU-WA-HP` and `AU-QLD` as separate series.
    - Dyn1 is a Horizon (WA) value. It must not be applied to Queensland
      until an Energex/Ergon source gives the vector group.

Under §5.1 the prototype entries become composite grade C units:
- Energex/Ergon published impedance (B) for `AU-QLD`; Horizon Power impedance and taps (B, read) for `AU-WA-HP`. The QLD taps stay open until JTS02-03-01 is read;
- the MEPS 50 %-load efficiency (A once AS 2374.1.2 is read; secondhand now);
- the X/R and the core/copper split as labeled assumptions.

Revised with the Energex/Ergon ladder, the impedance becomes grade B and
the ratings follow the published list. The remaining blocker is the
Dyn1/Dyn11 conflict (JTS02-03-01, the Horizon Power specification, or
STNW3369). The X/R and the loss split stay labeled assumptions.

### 5.4b Working assumptions for Australia (decided 2026-12-21, JTS02-03-01 unavailable)

Each assumption is labeled in the data file. Each is replaced when a better
source is read.

| Quantity | `AU-QLD` assumption | Basis | Stakes |
|---|---|---|---|
| %Z | Energex/Ergon ladder: 3.30 % (25), 4.00 % (63–500), 5.00 % (750–1000), 6.25 % (1500 kVA) | Published by both utilities (B) | High: voltage drop, fault level |
| Ratings | 25, 63, 100, 200, 315, 500, 750, 1000, 1500 kVA | Same pages; agrees with STNW3369 | Matching only |
| LV rated voltage | 433 V | The published fault currents reproduce at 433 V, not 415 V | Base and ratio matching |
| Vector group | Dyn11 | AU review (B, unread primary); Dyn1 is Horizon WA | Low. Snapping never changes topology, so the vector group is used only to match and to compare with the derived phase relation (`transformer_phase`); a mismatch is an `I.` finding, not a refusal. |
| Loss magnitude (25–200 kVA) | 50 %-load efficiency equal to the AS 2374.1.2 MEPS minimum (98.28, 98.62, 98.76, 98.94 %) | MEPS minimums, secondhand; grade A once Table 1 is read | Medium: loss studies |
| Loss magnitude (≥ 315 kVA) | EU 548/2014 Tier 1 P0 and Pk at the same rating, by linear interpolation | Public law. Tier 1 exceeds the AU MEPS minimum by 0.06–0.13 points where both are known (63–200 kVA), so this is slightly optimistic. | Medium |
| P0 : Pk split | The Tier 1 ratio Pk/P0 at the same rating | Comparable 50 Hz oil-immersed Dyn units ≤ 24 kV; labeled assumption (C) | Medium. The EU ≤ 25 kVA row cannot be used as is: its Pk gives %R 3.6 % > %Z 3.3 %, which is infeasible. |
| X/R | Follows from %Z and %R = Pk/S: about 0.73 (25), 1.6 (63), 1.9 (100), 2.3 (200), 3.1 (315), 3.5 (500), 4.7 (750–1000), 7.1 (1500 kVA) | Derived. Agrees with the North American 25 kVA example (0.78) and with the EU trend | High: voltage drop |
| No-load current I0 | 0.8 % of rated current | STNW3369 §6.1 (B); pre-CRGO units up to 5 % | Low for voltage; the reactive no-load term |
| Taps | Range +10/−5 % in seven 2.5 % steps, stored in provenance and **not written by default** | Horizon Power (B, WA) as the only Australian utility specification read | Writing `tap_min`/`tap_max` turns a fixed off-circuit tap into a continuous OPF decision. The default `fields` therefore exclude taps; `fields = [..., "taps"]` opts in. |
| SWER distribution | 10 and 25 kVA, 12.7/19.1 kV to 480-240 V split LV, 3.3 % | Horizon Power (B); ratings and voltages agree with the Western Power catalogue | Medium. Cross-check against the QLD SWER fixture in `test/data/SWER/`. |
| SWER isolating | 63, 200, 315 kVA, 22/12.7 and 33/19.1 kV, 3.5 % | Horizon Power (B); Western Power lists 63 and 200 kVA | Medium |
| Half-winding split (split LV) | `rh15_xh20` | No Australian source; the same named convention as North America | Medium for leg voltages |

Resulting `AU-QLD` units (P0/Pk in W; derived for this note):

| kVA | 25 | 63 | 100 | 200 | 315 | 500 | 750 | 1000 | 1500 |
|---|---|---|---|---|---|---|---|---|---|
| P0 | 52 | 109 | 156 | 286 | 360 | 510 | 635 | 770 | 1129 |
| Pk | 667 | 1327 | 1886 | 3143 | 3900 | 5500 | 7841 | 10500 | 13143 |
| X/R | 0.73 | 1.61 | 1.87 | 2.34 | 3.07 | 3.50 | 4.68 | 4.66 | 7.06 |

`AU-WA-HP` uses the Horizon ladder, Dyn1, 415 V and the Horizon taps, with
the same loss and I0 rules.

These units are reference units at the efficiency limit: the least efficient
unit a utility may buy since 2004. They are not typical of the installed
fleet. The single most valuable purchase is AS 2374.1.2 Table 1. It
replaces the secondhand loss magnitudes and the ≥ 315 kVA EU proxy with
grade A values.

### 5.5 Scenario bracketing (later PR)

`TransformerSnapEdit(units = [...])` builds on the scenario-edit
foundation. It snaps a transformer to each of several reference units that match
it, for example the lowest- and highest-impedance units of the region at
that rating. `run_case_sweep` then shows whether a conclusion depends on
which unit is installed. Bracketing stays a choice among reference units; it
never perturbs a parameter off a unit.

### 5.6 Scientific-contract and metadata obligations (AGENTS.md)

- **PSK.** Augmentation additions so far are logged as "no PSK claim"
  (`knowledge/executable.toml`). The snap links to PSK-000011 (import/solve
  success ≠ reference completeness) for its provenance contract: a snapped
  case is complete, but its transformer is a reference unit, not the
  installed one. Ask the book whether that deserves its own PSK; do not
  write the claim here.
- **Metadata.** Update `knowledge/executable.toml` for the new APIs and
  Findings, regenerate the export, and run the stale-output and schema
  checks.
- **Validation matrix.** Add evidence kind `published` rows for the
  transformer-type parameters.
- **Tests:**
  - *Positive.* A 400 kVA 20/0.4 kV Dyn5 with absent r/x is snapped to
    `EU-3P-Dyn5-20kV-400V-400kVA-uk4-tier1`. Expect
    %R = 4600 / 400 000 = 1.15 % and %X = √(4² − 1.15²) = 3.831 %,
    computed from the regulation's Table I.1 and the formula, not from the
    code. The `replace` mode records every old
    value.
  - *Negative.* No region: no snap, and a skip finding. An ambiguous match:
    the candidates are listed and nothing is snapped. A subtype mismatch is
    never snapped.
  - *Boundary.* A 450 kVA unit with `rating_mismatch = "skip"` is reported
    and untouched. With `"per_unit"` it receives the 400 kVA unit's per-unit
    values on its own base, checked by hand.
  - *Gates.* Every entry passes its regulation gate (Tier class, DOE
    efficiency, IEC minimum), against fixtures transcribed from the
    public-law text.
  - *Serialization.* Manifest and `meta.provenance` round-trip.
  - *OpenDSS oracle.* Write the snapped unit as `%R`/`XHL`/`%noloadloss`/
    `%imag`, and compare the Yprim with the existing transformer Yprim
    harness.
  - Tolerances come from `test/tolerances.jl`.

---

## 6. Documentation plan

The style rules: one job per page (Diátaxis); every number comes from the
TOML or an executed example; no number is repeated in prose that a table
already holds.

| Page | Type | Job | Diagrams |
|---|---|---|---|
| `transformer_types_explained.md` (new) | Explanation | Why distribution transformers differ by supply system and region. How impedance is chosen (LV fault level vs voltage regulation, both closed-form). Why losses are regulated and impedance is not. Why X/R rises with rating. What a type can and cannot tell you. | D1–D5 |
| `transformer_type_reference.md` (new, generated from TOML) | Reference | One section per type: fields, values or laws, band, grade, source clause | Small per-type schematic reused from D1 |
| `howto_transformer_types.md` (new) | How-to | "Check a case's transformers against a region, then snap them to real reference units" | D6 |
| `augmentation_reference.md` | Reference | Pass 7 entry | — |
| `tutorial_nameplate.md` §3, `tutorial_transformer_tests.md` §8 | Edits | One sentence each: the default pipeline writes no transformer physics; the opt-in snap assigns a real reference unit and records it | — |
| `transformer_models.md`, `spec/transformers/center_tap.md` | Edits | Generalize center-tap wording; link to half-winding conventions | — |
| `spec/transformers/compositions.md` | Edit | High-leg delta section (if expressible) | Reuse the existing generator |
| `findings.md`, `references.md` | Reference | New codes; new references (EU reg., 10 CFR 431, ENWL ES322, WBSEDCL, Snohomish PUD, IEC 60076-1/-5/-20, IEEE C57.12.00, Kersting). Vendor documents stay in the TOML corroboration lists and out of the docs. | — |

The how-to is a single page in `docs/make.jl` under "Prepare a case". It
demonstrates both sides, with each outcome asserted in an `@example`:

- a 25 kVA split-phase unit carrying OpenDSS defaults is flagged
  `W.PROV.XFMR_Z_ATYPICAL` (7 % against a 1.3–2.5 % band);
- an EU 400 kVA Dyn11 at 4 % passes;
- a case with no declared region is skipped.

### Diagrams

Charts are drawn by `scripts/diagrams/generate_transformer_type_diagrams.py`
from the TOML, with `--check` mode, so a figure never disagrees with the
data. Schematics use `figstyle.py`.

- **D1 Supply-system families.** Three small schematics side by side: Dyn11
  feeding 3φ4w 230/400 V; a center-tapped unit feeding 120/240 V; a SWER
  unit with its earth return. The same coil notation as the spec pages. This
  is the page's anchor figure: the reader sees that topology follows the LV
  system.
- **D2 %Z against rating, log kVA axis.** IEC minimum step (dashed), EU
  practice, UK flat 4.75 %, NA single-phase 240 V and 120 V points, NA
  large pad-mount, and the OpenDSS default as a single marker. This one
  chart carries the "region decides impedance" message, so the prose does
  not need to restate the numbers.
- **D3 X/R against rating**, derived from EU Tier 1/Tier 2 and %Z, with the
  NA 25 kVA point. It shows both the rising trend and the small-unit
  exception.
- **D4 Losses against rating**, Tier 1 and Tier 2 Pk and P0 on a log–log
  axis with the DOE equivalent at 50 % load. It shows the fleet/new vintage
  gap that the `vintage` option selects.
- **D5 Split-phase half-winding impedance.** The full-winding and
  half-winding short-circuit tests, beside the leakage star under the two
  named conventions. It shows why one %Z cannot fill a `center_tap` unit.
- **D6 Workflow** (how-to). Declare region → match → check (findings) →
  optionally snap (manifest + provenance) → optionally bracket over reference units (scenario
  sweep).

---

## 7. PR series

Each PR has one purpose, with changelog entries in `changelog.d/`. The
order follows risk. Data first, with no behavior change. Then read-only
diagnostics. Then the pass that writes. Each step can be reviewed on its
own, and each one is useful even if the next stalls.

```
main
 ├─ PR 0  W.COMP.XFMR_LEAKAGE_ABSENT                                  independent, small
 ├─ PR 1  data/transformer_types.toml + loader + gates + generated reference page + D2–D4
 │   ├─ PR 2  match_transformer_unit + plausibility findings in analyze
 │   │   └─ PR 3  augment_case pass 7: snap (fill_missing, :heuristic) + how-to
 │   │       └─ PR 5  TransformerSnapEdit: bracketing over reference units
 │   └─ PR 4  explanation page + D1, D5, D6                          parallel with PR 2/3
 └─ PR 6  high-leg delta composition doc + OpenDSS cross-check       independent
```

| PR | Contents | Done when |
|---|---|---|
| 0 | A finding for a transformer whose leakage is absent (silently ideal today). Separate from the library: it fires whether or not anyone snaps. | Positive/negative tests; registry regenerated; `executable.toml` updated |
| 1 | The data file with series `AU-QLD`, `AU-WA-HP`, `UK-ENWL`, `EU-548-T1`/`T2` and `NA-1P-CT` (composite), with the §5.4b assumptions labeled. The loader (`transformer_unit(s)`, `unit_parameters`). Gate tests: EU Tier class, DOE, IEC 60076-5 minimum, AU MEPS where known. Transcription tests that use each source's own redundancy, for example that the Energex fault currents recompute from %Z at 433 V and 0.9 z. The generated reference page and the D2–D4 chart script with `--check`. No behavior change. | All gates pass; reference page and charts regenerate cleanly |
| 2 | `match_transformer_unit` (read-only, with ranked evidence). `W.PROV.XFMR_Z_ATYPICAL`, `_XR_ATYPICAL`, `_LOSS_ATYPICAL`, `I.PROV.XFMR_RATING_OFF_SERIES`, and the region-skipped `I.` finding. Region declared in config. | Each code has a passing and a failing case: a 25 kVA split-phase unit with OpenDSS defaults flagged; a Queensland 315 kVA at 4 % silent |
| 3 | The snap pass: `fill_missing` default, `replace` opt-in, `rating_mismatch`, `treat_zero_as_missing`, `fields` (taps opt-in), `center_tap` half-winding, `meta.provenance.transformer_snap`, `:heuristic` tags. OpenDSS Yprim oracle for snapped units. How-to page; the one sentence in each of the two tutorials; augmentation reference; `knowledge/` updates. Supersedes the `data-library` prototype, whose base conversion and tests are reused. | Hand-computed expected values (§5.6); manifest and provenance round-trip; OpenDSS agreement within `test/tolerances.jl` |
| 4 | The explanation page (supply-system families, why %Z and losses depend on rating and region, what a reference unit can and cannot say), with D1, D5, D6. Depends only on PR 1's data, so it runs alongside PR 2/3; PR 3 adds the link to the how-to. | Docs build; every number comes from the data file or an executed example |
| 5 | `TransformerSnapEdit(units = …)` with `run_case_sweep` bracketing | Sweep test over the lowest- and highest-impedance units |
| 6 | High-leg delta: check that it is expressible, add a compositions section and an OpenDSS cross-check | Cross-check passes, or the connection is listed as not composable |

Data-only follow-ups: each is a small PR that edits the TOML and its tests.

- AS 2374.1.2 Table 1 values replace the AU loss proxies.
- An Energex/Ergon vector-group or tap source replaces the Dyn11 and taps
  assumptions.
- Further regions as their sources are read (§8).

Later work, not in the series:

- composition-aware types (Yzn, banks);
- zero-sequence core form (TM-3P-07);
- regulator typing after the rating convention is documented.

---

## 8. Sourcing gaps to close before encoding

1. **AU/NZ.** Partly closed by the prototype (§5.4a) and the AU network
   review (`BackgroundData/Network review/au_distribution_review.pdf`).
   - Settled by the review:
     - MEPS scope 10–2500 kVA, ≤ 24 kV (grade A);
     - STNW3369 sizing rules: residential padmount 315 kVA typical, 500 kVA
       maximum; padmounts up to 1500 kVA at 11 kV and 1000 kVA at 22 kV
       (grade A);
     - three-phase ratings of 100, 160, 200, 315, 500 and 630 kVA at 11 kV
       and 100–500 kVA at 22 kV;
     - Energex fault levels computed at 90 % of nominal Z (grade A, which
       implies a ±10 % tolerance).
   - Settled by the Energex and Ergon fault-level pages (§5.4a): the
     nominal %Z ladder for 25–1500 kVA, the ±10 % tolerance, and 433 V LV.
   - Settled by STNW3369 Release 5 (Energy Queensland, 12/06/2026,
     read directly):
     - §6.1 Equation 1 takes the transformer magnetizing current as
       "typically 0.8% of rated current". It adds that transformers built
       before cold-rolled grain-oriented steel "had magnetising currents of
       typically up to 5%" (grade B).
     - Tables 5–6 list the padmount sizes considered: 100, 200, 315, 500,
       750, 1000 and 1500 kVA at 11 kV, and 200–1500 kVA at 22 kV.
     - §4.1.2–4.1.3 give the 315 kVA typical and 500 kVA maximum
       residential sizes, and the 1500 kVA (11 kV) and 1000 kVA (22 kV)
       padmount maximums.
     - STNW3369 has no vector group, impedance, loss or tap data. It is a
       cable design standard.
   - Settled for WA (Horizon Power, read directly; §5.4a):
     - impedance for single-phase, three-phase, SWER distribution and SWER
       isolation units;
     - Dyn1 for three-phase aerial units;
     - taps +10/−5 % in seven positions;
     - 480-240 V split LV on single-phase and SWER units.
   - Still open:
     - QLD vector group: Dyn11 per the review, but no utility source read;
       Dyn1 is WA;
     - QLD SWER units and their impedance;
     - per-rating X/R and the P0/Pk split (no source read gives them; the
       utility specifications leave them to vendor schedules).

     Next: read Ergon JTS02-03-01 for the QLD vector group, SWER units and
     taps. The AS 2374.1.2 Table 1 efficiency table turns the MEPS gate from
     secondhand into grade A.
2. **UK national.** ENA TS 35-1 Table 1 (paywalled). Currently only ENWL's
   implementation of it.
3. **North America.** C57.12.20 (pole-top taps, impedance practice) and
   C57.12.34 (pad-mount impedance bands, where secondary sources disagree).
   Also impedances from more than one utility for split-phase units, and
   X/R for single-phase units beyond the single ABB example.
4. **EU pole-mount.** The full Table I.6 rows. Only one value is read so far.
5. **DOE 2029 table.** Table 6 of 10 CFR 431.196, from the eCFR (one
   extracted value looked suspect).
6. **India, China, Japan, Brazil.** IS 1180 across ratings, GB/T 6451 /
   GB 20052-2024, JIS C 4304, NBR 5440. Until these are read, they stay out
   of v1.

v1 therefore covers the following, which are the families with A/B sources
today:

- F1 EU/IEC: losses at A, impedance at C, UK variant at B;
- F3 NA split-phase: impedance at B, losses at A, with a C assumption for
  the split;
- F4 UK single-phase: B.

F5 SWER and F2 enter when item 1 or item 4 is closed.

## 9. Decisions needed from the maintainer

Decided 2026-12-21: default `mode = "fill_missing"`; `replace` stays
available as an explicit option.

Decided 2026-12-21: confidence `:heuristic` for every snapped value, for now.

Decided 2026-12-21: JTS02-03-01 is not available; use the §5.4b working
assumptions for Australia.

Open:

1. Whether to buy or borrow AS 2374.1.2 (Table 1). It upgrades every
   Australian loss value.
