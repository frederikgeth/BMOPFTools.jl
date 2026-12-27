# Design study: detecting loads placed on too few buses

Design study for item 3 of issue 972. Nothing here is package code, and the
folder is temporary: delete it when the decision is made. All measurements use
BMOPFTools commit `a82e8a212`, `BMOPFDraftData` commit `b5532c00` (read only)
and the source-ledger repository at `439d7538`, December 2026.

Each number is marked **[M: script]** when measured, with the script in this
folder that produced it, or **[A]** when assumed. "Customer" means one load
record, after the corrections in section 2.

## Recommendation

**Rule.** Work on the low-voltage (LV) areas of the case, after a fixed
normalization of the graph. Leave out areas that have one aggregate load at the
transformer. In the other areas, take each load bus with more than one customer
and match it to an empty service end of its own, no further along the network
than three times the usual spacing between ends. Let

- **B** = matched stacked buses / all load buses, and
- **BJ** = the same, but also counting loads on mains buses that are not ends.

Emit `W.PROV.LOAD_PLACEMENT` for the network when the count of B exceeds a
reference share of 6 %, or that of BJ exceeds 9 %, at the 1 % level of a
binomial test, with at least 5 matched buses and 100 load buses. List the areas
with most matches as evidence. Do not give a verdict per area.

The rule asks a narrower question than the issue does: is there an unused end
next to the stack? The issue's rule (many empty ends and many shared loads)
misses most of the errors we inserted (section 5).

**Measured performance** at a 6 % / 9 % reference, on seeds not used to choose
it **[M: `threshold_sweep.jl`, `final_rule.jl`]**:

| Share of customers moved | 5 % | 10 % | 15 % | 20 % | 30 % | 50 % |
|---|---:|---:|---:|---:|---:|---:|
| Clean background, mean of 4 error types | 0.00 | 0.10 | 0.34 | 0.59 | 0.86 | 0.94 |
| Ordinary mix of confounders, same mean | 0.29 | 0.71 | 0.87 | 0.89 | 0.91 | 0.96 |

- False alarms: 0 of 100 correct placements with an ordinary mix of flats,
  vacant ends, street lights and looped services; 68 of 100 with twice that mix.
- On the corpus it warns on 9 of the 10 address-proxy networks, Norwood and
  Golden Grove among them, and on none of the other 180 networks with 100 or
  more load buses. The tenth has 123 load buses.
- One of the ten test graphs, a dense British urban network, limits these
  averages: errors there are found only from 50 % up, or not at all.

**Not applicable to:** aggregate loads at the transformer, networks with a load
on every bus, networks without service ends, medium-voltage (MV) loads, and
cases with fewer than 100 load buses. A clean result means "no sign found". It
does not show that placement is right.

**Two informational findings go with it**, because the warning does not cover
what they describe: `I.PROV.LOAD_SHARED_BUSES` (many customers on shared buses,
whether or not an end is free nearby) and `I.PROV.LOAD_RESOLUTION_MIXED` (areas
with one aggregate load next to areas with individual customers). In Norwood
these two explain more than the warning does.

### Decisions for the maintainer

1. **Reference share: decided, 6 %** (9 % for BJ), on 27 December 2026. The
   alternative was 8 %. 6 % warns on Norwood (B = 8.6 %) and gives
   higher detection. 8 % leaves Norwood out and tolerates more real flats: with
   20 % multi-dwelling sites, false alarms are 0 % against 8 to 11 %.
   We proposed 6 % after seeing the corpus, so treat Norwood
   as a calibration case, not as a test that the rule passed.
2. **Findings: decided, three**, as above, on 27 December 2026. One combined
   finding would have to give a cause that differs between networks.
3. **Unknown jurisdiction: decided, run with the general limits** and say so in
   the message, on 27 December 2026. A declared `region = "GB"`
   counts only stacks above two customers, because looped services are common
   there. Do not infer the region from the network.
4. **Customer count on a load (open).** The schema has no field for it.
   *Recommendation: propose an optional `n_customers` upstream*, and build the
   detector without it.

## 1. The corpus and what it can show

A check of the issue's figures came first. All of them reproduce exactly
**[M: `reproduce_issue.jl`]**: Norwood has 11,582 line ends, 6,992 without a load, and
8,095 loads on shared buses in 2,115 groups; Golden Grove has 12,665, 6,635 and
7,503 in 3,266 groups. In both, the largest stacks match too.

| Data | Jurisdiction | Cases | How loads were placed | Label |
|---|---|---:|---|---|
| Norwood, Golden Grove and 8 more | South Australia | 10 | address to nearest public line, then to the nearer end of that line | suspicious |
| Harrow, Hackham, Campbelltown | South Australia | 3 | one load on every LV bus by construction | correct by construction, no information |
| Other SAPN models | South Australia | 15 | one load per transformer | not applicable |
| CSIRO LV and MV/LV | Australia | 34 | as published | clean |
| ENWL | Great Britain | 128 | as published | clean |
| D-Suite | Great Britain | 6 | as published | clean |
| French MV/LV | France | 148 | load on nearly every bus | clean, mostly `every_bus` |
| Texas synthetic | North America | 7 | synthetic, by design | clean |
| Package test cases | various | 76 | hand-made | too small |

The three `evening_peak_ev30` copies of clean SAPN networks and two of the
suspicious ones repeat rows above and are not counted.

**Limits.**

- The ten positives come from one utility and essentially one conversion
  script. They count as one or two independent examples.
- "Suspicious" is supported by the source ledgers: 25 to 39 % of distinct
  address sites are beyond the first site on their bus **[M: `ledger_truth.jl`, 8
  networks]**. It is not proof of error. One pole or pillar can serve several houses, and
  286 of Norwood's 2,113 stacks are one site with several dwellings.
- "Clean" means published without a placement step that we know of. We did not
  trace how the publishers placed loads, and no case was checked in the field.
- Continental Europe rests on the French set, and North America on synthetic
  data. No SWER network here has individual customers on services.
- Two DSS files in the repository did not import as standalone cases and were
  left out. We did not look into why.

### What is different about Norwood

The issue reads Norwood as "as many ends as loads, but 60 % of the ends empty".
That comes from pooling two kinds of area **[M: `random_expectation.jl`]**, here
after normalization and with the end rule of section 4:

| Areas | Count | Ends | Empty ends | Customers | Empty if spread at random |
|---|---:|---:|---:|---:|---:|
| Norwood, `aggregate` | 64 | 5,660 | 5,660 | 73 | |
| Norwood, assessed | 207 | 5,068 | 572 (11 %) | 11,302 | 1,036 |
| Golden Grove, `aggregate` | 134 | 440 | 439 | 145 | |
| Golden Grove, assessed | 487 | 9,646 | 3,740 (39 %) | 13,009 | 3,850 |

"Spread at random" takes the loads that sit on ends and spreads them at random over
the ends of their own area. In Norwood, 91 % of the empty ends belong to
territories where demand was never split into customers, and moving loads to
free ends cannot fix those. Its other areas have about half the empty ends that
random placement would give.

Golden Grove differs: its assessed areas have about as many empty ends as
random placement would give, with stacks nearby.

### Stacks

**[M: `stack_profile.jl`, `measure_corpus.jl`]**

- Loads in a stack are as large as single loads (median 1.53 kW and 1.53 kW in Golden
  Grove, 1.16 and 1.16 in Norwood). In 78 to 100 % of stacks all loads are
  equal, because demand was shared out evenly. Size carries no signal here.
- Phase carries none either. The source models use three-phase loads; the
  `ev30` copies assign phases afterwards.
- Median transformer rating per customer is 7.9 kVA (Norwood) to 26 kVA
  (Elizabeth Downs), and 56 kVA in the very small Ascot Park; CSIRO gives 50 and
  D-Suite 4.4. The ranges overlap, so it is not used in the rule.

## 2. Normalization

Apply these steps in this order.

1. **Assign voltage.** Keep buses at or below 1000/√3 V to the reference. Areas
   are the connected components without transformers.
2. **Drop neutral-only branches and ignore neutral-to-earth shunts.** Other
   shunts count as equipment.
3. **Merge buses joined by closed switches.** An open switch marks both its
   buses as equipped.
4. **Contract pass-through buses** without equipment, and merge parallel lines.
5. **Collapse chains no longer than 0.5 m in total**, then contract again.
6. **Count customers per bus**: the number of load records. Three-phase
   customers stored as three equal single-phase records count once. If most load
   buses hold the same number of records (consumption plus production in the
   French data, two split-phase legs in Texas), divide by it.

Step 5 must follow step 4. Otherwise the result depends on how many pieces a
line is drawn in. Step 6 replaced an earlier version that counted only loads on
the same phase; that version lowered Golden Grove's B from 22.9 % to 10.5 % when
its loads were given phases.

| Change of representation **[M: `invariance.jl`]** | Golden Grove B | Norwood B |
|---|---:|---:|
| As given | 0.2292 | 0.0864 |
| Buses renamed, lines reversed | 0.2292 | 0.0864 |
| 30 % of buses split by a closed switch | 0.2292 | 0.0864 |
| Earth added at every bus | 0.2292 | 0.0864 |
| `kron_reduce_neutrals` | 0.2292 | 0.0864 |
| Every line cut in three | 0.2290 | 0.0865 |
| 30 % of buses split by a 0.3 m line | 0.2314 | 0.0868 |
| 30 % of buses split by a 1.5 m line | 0.2488 | 0.0966 |
| Every line cut in three, without step 4 | 0.1724 | 0.0789 |

**Where information is lost.** A split by lines longer than 0.5 m looks like
real construction and changes the result. The default `simplify_network`
deletes empty ends that no earth protects: the 269 empty ends of a CSIRO
network become 0. The detector must run on the case before simplification.

## 3. Archetypes

One rule per area, from counts alone. *n* is customers and *m* is service ends.

| Archetype | Rule | Assessed |
|---|---|---|
| `no_load` | n = 0 | no |
| `aggregate` | all customers at the transformer bus, or n < m/4 | no |
| `every_bus` | at least 90 % of inner buses loaded, and these are at least 20 % of load buses | B only |
| `no_service_ends` | m = 0 | no |
| `customer` | otherwise | B and BJ |

**[M: `stack_profile.jl`]**

| Data | Areas | no_load | aggregate | every_bus | no_service_ends | customer |
|---|---:|---:|---:|---:|---:|---:|
| ENWL | 128 | 0 | 1 | 0 | 0 | 127 |
| CSIRO | 98 | 8 | 4 | 0 | 0 | 86 |
| D-Suite | 8 | 0 | 0 | 0 | 0 | 8 |
| French | 5,500 | 0 | 0 | 4,891 | 0 | 609 |
| Texas | 10,488 | 4,964 | 0 | 0 | 0 | 5,524 |
| 20 SAPN models | 3,815 | 16 | 1,955 | 1,108 | 1 | 735 |
| 8 more proxy networks | 2,857 | 194 | 623 | 219 | 6 | 1,815 |

**Misclassified or doubtful.**

- 609 French areas are `customer` although their placement method is the same as
  that of the other 4,891. They are small. No false alarm followed.
- One area each in CSIRO `LV27`, CSIRO `LV4`, the two CSIRO combined models and ENWL
  `network_17_Feeder_2` is `aggregate`. These are areas with one or a few
  customers. They lose coverage but cannot cause a false alarm.
- 219 areas in the 8 other proxy networks, 38 in Norwood and 22 in Golden Grove are `every_bus` by
  chance, because small areas have few inner buses.
- Small hand-made test cases are nearly all `aggregate` or `every_bus`.
- 47 % of the Texas LV areas have no load. We did not look into why.

## 4. Service ends

A leaf is a bus with one remaining neighbor that is not the transformer bus. A
loaded leaf always counts as an end. The question is which empty leaves do.

**[M: `end_rules.jl`]** Share of ends that are empty, by rule:

| Rule for a leaf | ENWL | CSIRO | D-Suite | Golden Grove |
|---|---:|---:|---:|---:|
| Any leaf | 47 % | 30 % | 17 % | 47 % |
| At least as long as the shortest 5 % of loaded leaves | 25 % | 22 % | 15 % | |
| Line code used by at least 2 % of loaded leaves | 24 % | 25 % | 12 % | |
| Same number of phases | 47 % | 30 % | 17 % | |
| Both length and line code | 11 % | 20 % | 10 % | |

A clean British network has as many bare leaves as Golden Grove, so the raw
share of empty ends cannot be a signal. Most ENWL leaves without a load are drawing stubs
of 1 to 2 m. **Use both length and line code, with a floor of 2 m**; phase count
adds nothing. With fewer than 20 loaded ends, use the floor alone.

- **Ends of mains.** The line-code test removes them when mains and services use
  different codes. Where they share a code they remain as false empty ends.
- **Spur with several customers.** Its inner buses are not ends, so its loads
  count in BJ and not in B, and only when a free end is near.
- **Long rural services.** There is no upper limit on length. The search radius
  scales with the spacing between ends, limited to 10 to 1000 m **[A]**.

## 5. Choice of statistic

**The test.** We took ten placements that are correct by construction or
clean, added confounders, moved a share of the customers, and measured fifteen statistics
**[M: `mutation_study.jl`]**. Ten seeds chose the first thresholds, ten others
tested them, and ten more tested the final reference share.

Four error types: to a neighboring junction, to a random end in the area, to
the next end along the network, and to the nearest bus after a 20 m position
error **[A]**. The last cannot move many customers in some networks: at a
nominal 30 % it moves 19 % on average.

"Ordinary mix": 5 % multi-dwelling sites (mean 6 customers), 10 % vacant ends,
10 % street-light stubs, 10 % looped pairs. "Heavy mix": double. All **[A]**.

| Statistic | Level under the ordinary mix (95th percentile, worst graph) | Verdict |
|---|---:|---|
| Share of empty ends | 0.34 | rejected: vacancy alone gives 0.42 |
| Excess of empty ends over random placement | | rejected: sign differs between good networks |
| Variance / mean of customers per end | 3.2 | rejected: a few flats dominate it |
| min(empty share, shared-load share), as in the issue | 0.33 | rejected, see below |
| Likelihood ratio, random against one per end | | rejected: vacancy and looped services set it off |
| Surplus loads near empty ends / loads | 0.11 | usable; one large block of flats weighs too much |
| **B** | 0.080 | chosen |
| **BJ** | 0.099 | chosen; adds junction errors |
| Share of load buses with more than one customer | 0.13 | used for the informational finding |

A stacked bus counts once in B however many loads it has. That stops one large
building from dominating.

**Pool over the network.** Areas are small: the median has 9 to 46 customers in
most data sets **[M: `area_sizes.jl`]**. In single areas with 20 or more load
buses, detection is 57 to 88 % when 30 % of customers are moved, with 2 to 7 %
false alarms per area. A network has hundreds of areas, so per-area verdicts
would produce false alarms on every large network.

**Minimum evidence** **[M: `minimum_evidence.jl`]**: with 30 % moved in the ordinary
mix, detection is 0.19 to 0.83 at 20 load buses, 0.86 to 1.00 at 100, and 0.98
or more at 200. Hence the limit of 100. False alarms stay at or below 1 % at 100 or more
on three graphs, but are 5 to 10 % on resampled CSIRO areas.

### Detection, by error type

Fresh seeds, final rule, mean of ten graphs **[M: `final_rule.jl`]**. Clean
background first, ordinary mix second.

| Moved | Junction | Random end | Next end | Position error |
|---:|---|---|---|---|
| 10 % | 0.02 / 0.77 | 0.00 / 0.64 | 0.38 / 0.82 | 0.00 / 0.61 |
| 20 % | 0.80 / 0.90 | 0.59 / 0.90 | 0.88 / 0.90 | 0.10 / 0.86 |
| 30 % | 0.90 / 0.91 | 0.84 / 0.90 | 0.90 / 0.93 | 0.79 / 0.88 |
| 50 % | 0.99 / 1.00 | 0.90 / 0.96 | 0.98 / 1.00 | 0.88 / 0.88 |

Confounders raise detection because they add to B themselves. The clean column
is the safer guide: **the smallest share found reliably, in 9 of 10 seeds, is
10 to 50 % depending on graph and error type**. The exceptions are the dense
D-Suite graph (75 % or never, except junction errors), and position errors on CSIRO, ENWL and D-Suite, which were not
reached at any share. In D-Suite the ends are 3 m apart, so a search radius of 10 m is too
short. A floor of 30 m helped only partly; we left it at 10 m.

The issue's rule at 30 % / 30 % finds 0 to 9 % of the cases with 30 % moved on a clean
background, and gives 5 to 7 % false alarms on the ordinary mix.

### False alarms and the reference share

**[M: `threshold_sweep.jl`]**, third set of seeds; corpus columns are the same for any seed.

| Reference B | Ordinary mix | Heavy mix | 20 % flats | Half of services looped | Found: 20 % / 30 % moved, clean | Proxy networks of 10 | Others |
|---:|---:|---:|---:|---:|---|---:|---:|
| 0.04 | 0.24 | 0.95 | 0.20 | 0.10 | 0.87 / 0.91 | 9 | 0 |
| 0.05 | 0.06 | 0.80 | 0.19 | 0.10 | 0.73 / 0.89 | 9 | 0 |
| **0.06** | 0.00 | 0.68 | 0.08 | 0.10 | 0.62 / 0.86 | 9 | 0 |
| 0.08 | 0.00 | 0.60 | 0.00 | 0.10 | 0.41 / 0.69 | 8 | 0 |

The ordinary mix comes from assumed rates. In the clean
networks with 100 or more load buses, at most 6.3 % of load buses are shared at all,
so real confounders look milder there than our mix. Where they are as strong as
the heavy mix, this rule always gives a false alarm on graphs with one customer per end. That is why the
message asks for a review.

| Network **[M: `corpus_verdicts.jl`]** | Load buses | B | BJ | Shared load buses | Result |
|---|---:|---:|---:|---:|---|
| Golden Grove | 8,781 | 0.229 | 0.339 | 0.37 | warning |
| Morphett Vale East | 6,144 | 0.225 | 0.285 | 0.41 | warning |
| Elizabeth Downs | 6,889 | 0.215 | 0.303 | 0.38 | warning |
| Happy Valley | 5,908 | 0.214 | 0.281 | 0.36 | warning |
| Salisbury | 5,689 | 0.176 | 0.217 | 0.38 | warning |
| Seacombe | 3,850 | 0.140 | 0.178 | 0.36 | warning |
| Ingle Farm | 5,459 | 0.114 | 0.130 | 0.27 | warning |
| Woodforde | 3,813 | 0.106 | 0.130 | 0.41 | warning |
| Norwood | 5,334 | 0.086 | 0.098 | 0.39 | warning, close to the limit |
| Ascot Park | 123 | 0.065 | 0.081 | 0.36 | above the share, not significant |

## 6. Jurisdiction profiles

One value changes the result: how many customers one connection normally serves.
Typical area size only decides whether pooling is needed, and the empty-end
share is not used.

| Profile | Customers per connection, normal limit | Customers per LV area, median / 90 % | Services in the model |
|---|---|---|---|
| Australia | 1 **[A]**; a pole or pillar serving 2 to 4 is common **[A]** | 11 / 122 (CSIRO) **[M]** | Mixed: the CSIRO study says some of its networks have no service lines [1] |
| Great Britain | 2 or more on looped services: 14 % of connections (6 to 25 % by operator) [2]; about 20 % of domestic premises in North West England [3] | 46 / 122 per feeder (ENWL), 125 / 505 (D-Suite) **[M]** | Yes in ENWL and D-Suite **[M]** |
| Continental Europe | 1 for houses, many for apartment blocks **[A]** | 9 / 30 (French) **[M]** | Not visible in the French set: loads sit on nearly every bus **[M]** |
| North America | 1 per service drop **[A]**; few customers per transformer (one web summary gives 1 to 3 houses for a suburban pole transformer; not verified) | 1 / 1 (synthetic Texas) **[M]** | Yes in the synthetic set **[M]** |
| SWER | 1 per transformer **[A]** | no data | Usually a load at the transformer **[A]**, so `aggregate` |

Legitimate share of empty ends **[M: `corpus_statistics.jl`]**, after the end rule: CSIRO 19 %, ENWL 12 %, D-Suite 3 %, French and
Texas 0 %. We found no published figure.

**British looped services.** With half of the services looped, the general rule
gives 10 % false alarms on average, all from the CSIRO graph, where it always fires. Counting only stacks above two customers (B2, reference
5 %) gives none, but it needs far larger errors: detection at 50 % moved is 0 to 30 %
on a clean background, depending on error type. The GB profile therefore trades most of the
sensitivity for that protection. Given a national share of 14 %, this looks
too cautious; the user can choose the general profile.

**Choosing the profile.** Use a declared `region`, as the package already does
in `provenance.transformer_reference` and `provenance.conductor_reference`. The voltage level can rule a
region out but cannot separate Australia from Britain. When the region is
empty, use the general limit of one customer, say so in the message, and name the
profile in `detail`.

## 7. Voltage levels

- **HV and MV loads** are left out of every count and reported as a number. A load on an MV
  bus is a customer with its own substation or an aggregate of an LV area, and
  the model cannot say which.
- **Loads at the LV busbar** count as customers, but the busbar is never a
  service end. An area with all its load there is `aggregate`.
- **Undetermined voltage.** Do not guess. Leave the bus out and report the number of loads
  affected. If more than 10 % **[A]** of loads are affected, the result is
  indeterminate.

## 8. Behavior on difficult networks

| Case | Behavior | Test |
|---|---|---|
| Meshed LV or secondary network | Works on any connected area; meshed buses have no ends. If nothing is an end: `no_service_ends`. Checked on two meshed CSIRO models only | Ring with loads and no leaf gives inapplicable |
| Several transformers or sources in one area | One area with several feed buses, none of them an end (3 D-Suite areas) | Two transformers on one area |
| Open points | Open switch separates areas; both its buses count as equipped | Empty leaf behind an open switch is not an empty end |
| Three-wire or Kron-reduced | Same result (section 2) | Compare before and after `kron_reduce_neutrals` |
| Aggregated load with a customer count | No schema field. Proposal: optional integer `n_customers` ≥ 1, default absent, meaning unknown. It would add to the area's customer count and keep one record from being read as one house | Serialization round trip once the field exists |
| Generator or IBR on the bus | Load plus generator: one customer, still an end. Generator alone: neither empty nor loaded | Leaf with PV only |
| Coordinates present or absent | Not used. Only the test's position error uses them | Same result with coordinates removed |
| Missing line length | Prototype treats it as 0 m, which hides ends. The package should make the area indeterminate | Remove lengths from one area |
| Very small network | Inapplicable below 100 load buses; counts are still returned | 99 and 100 load buses |
| Very large network | 0.04 to 0.21 s for 22,000 to 28,000 buses, once the case is read and voltages are assigned **[M: timed separately, not in a script here]** | Runtime grows linearly with copies of an area |
| Time series | Placement does not depend on time. Loads with zero nominal power still count | Zero-power load keeps its end occupied |

## 9. Findings

By the registry's convention, a heuristic that needs judgment is a warning, and a true
statement or a check that does not apply is informational.

| Code | Emitted when |
|---|---|
| `W.PROV.LOAD_PLACEMENT` | The rule in the recommendation holds |
| `I.PROV.LOAD_SHARED_BUSES` | At least 25 % of load buses hold more customers than the profile allows, in assessed areas |
| `I.PROV.LOAD_RESOLUTION_MIXED` | At least 5 `aggregate` areas holding at least 10 % of all ends **[A]**, next to `customer` areas |
| `W.PROV.LOAD_PLACEMENT_UNASSESSED` | The check applies, but undetermined voltages or missing lengths prevent a conclusion |

The 25 % limit lies between the largest share elsewhere in the corpus (6.3 %)
and the smallest in the proxy networks (27 %). It gives 14 to 18 % false
alarms when half of the services are looped.

When the check does not apply, emit nothing and return `status =
"inapplicable"` with a reason. That avoids a line in the report of every
textbook feeder.

**Drafted messages** (figures from Golden Grove):

> `W.PROV.LOAD_PLACEMENT`: 2,013 of 8,781 low-voltage load buses (23 %) hold
> more than one load and can each be paired with a line end without a load
> within 69 m. Correct placement rarely gives more than 6 %. Loads may have been
> assigned to the wrong connection points. Flats, looped services and vacant
> connections give the same pattern. No region is set, so the check assumes one
> customer per connection. Check how loads were assigned in the areas in
> `detail["areas"]`.

> `I.PROV.LOAD_SHARED_BUSES`: 3,260 of 8,781 low-voltage load buses (37 %) hold
> more than one load. Service lines to these customers are not in the model, or
> the customers share one connection.

> `I.PROV.LOAD_RESOLUTION_MIXED`: 134 low-voltage areas have one or a few loads
> for the whole area, and 487 have loads at individual connections. Voltage
> drop along the feeder is not comparable between the two groups.

The sentence about the region appears only when none is set, and also belongs in
`I.PROV.LOAD_SHARED_BUSES`, which uses the same limit. The 6 % statement in the first message rests on assumed rates; the
findings page must say so.

**Structured evidence.** `status`, `profile`, reference shares, minimum
evidence, network counts (areas per archetype, ends, empty ends, customers, load
buses, stacked buses, matched buses), search radius, and up to 20 areas ordered
by matched buses. Per area: transformer ids, the same counts, and at most 10
stacked buses with customer count and distance to the nearest empty end. Give totals beside every
truncated list.

**Relation to other findings.**

- `I.RED.LOAD_MERGEABLE` reports loads on one bus that a study can merge. Both
  can be true. When `W.PROV.LOAD_PLACEMENT` fires, the merge advice should point
  to it: merging first hides the stacks.
- The dead-end findings of issue 972 count buses to remove and include ends of
  mains and stubs. This finding counts only plausible service ends. They
  share the area computation, not the counts.

## 10. Repair

First choice: **redo the placement at the source** (the data repository). The ledgers hold the
address points, so a one-to-one assignment to line ends can use real distances.
In 8 proxy networks only 5 to 16 % of the sites are both surplus and
within 50 m of an empty end **[M: `ledger_truth.jl`]**, so this repairs a
part. The rest needs missing service lines, or a statement that the bus is
a shared connection. Aggregate territories need demand data.

Second choice: an **opt-in case edit** in this package that moves surplus loads
to the nearest free end, using the matching from the detector. It would invent
data, so it needs a manifest entry per moved load, must keep phase and total
demand, and must refuse `aggregate` areas. `analyze` must never do it. We
recommend not building it until someone needs a network whose source is gone.

## 11. Scientific claim and domain

Proposed text for a `PSK-*` identity, for the book to review:

> In a radial low-voltage network that models individual service connections,
> each connection normally serves one customer or a small number set by local
> practice. When customers are assigned to connection points by proximity or
> from incomplete records, some connections receive several customers while
> connections nearby receive none. An excess of such pairs over the level
> explained by multi-dwelling buildings, shared services, vacant connections and
> unmetered supplies is evidence of an assignment error. It is not proof, and its absence
> does not show that the assignment is correct.

**Domain to declare:** areas at or below 1 kV phase to phase; individual customers
modeled as separate loads; service ends present; line lengths given; at least
100 load buses; case not simplified.

## 12. Interface and pull requests

### Request to the shared-primitive work (areas, ends and taps)

```
low_voltage_areas(net; tie_length = 0.5, contract = true) -> Vector{LVArea}
```

Input is the network and its voltage levels. Each area needs: original bus ids per
node; adjacency with path lengths; line code and length of the last segment at each
leaf; feed nodes with transformer ids and ratings; load ids per node; a flag for
other equipment; counts of loads with undetermined voltage.

- Follow the order in section 2. Contract before collapsing short chains.
- Provide leaves, not service ends. The end rule needs loads and belongs to
  this detector; the dead-end findings need all leaves.
- Mark neutral-to-earth shunts apart from other shunts.
- Complexity: near linear in buses and lines. The detector adds a bounded search
  from each stacked bus and one matching per area.
- Results must not depend on dictionary order.

### Proposed split

1. **Area primitive** (or reuse the one above). Tests: the invariance cases of
   section 2, open switches, two transformers, undetermined voltage.
2. **Counts and archetypes** in the `analyze` result, without findings. Tests: one
   minimized fixture per archetype, serialization.
3. **The findings.** Tests: positive (20 areas of six ends, in each two customers moved
   to neighbors), negative (the same without moves; with 5 % flats), boundary
   (99 and 100 load buses; 4 and 5 matches; counts on either side of the limit),
   serialization, `region = "GB"` on looped pairs. Registry row, `executable.toml`, findings
   page.
4. **Later, if wanted:** `n_customers` once the schema has it.

Norwood, Golden Grove, Harrow and Hackham stay out of the test suite because the data
repository is not a dependency. Run them once per pull request by hand and
record the counts.

## 13. Not measured or not verified

- No positive example outside one utility and one conversion method.
- No field check of any placement, and no measured rates for flats, vacancy or
  street lighting. The false-alarm rates depend on the assumed ones.
- The 20 m position error, the search radius of three spacings and the 10 m
  floor are choices. Only the floor was varied, and only in part.
- The 6 % share was picked after seeing the corpus. The third seed set is
  independent; the graphs are the same.
- The test takes buses as independent. Errors in one area are correlated, so the
  1 % level is nominal.
- Position errors were simulated from bus coordinates, not from address points.
- Customers per transformer in Europe, North America and SWER: no source read that gives a figure.

## Sources

1. CSIRO, *National Low-Voltage Feeder Taxonomy Study*, version 1.1.2, October
   2021, section on lessons learned: "some LV networks don't have service lines".
   <https://arena.gov.au/assets/2022/08/national-low-voltage-feeder-taxonomy-study.pdf>
2. DESNZ and Eunomia, *Unlooping Electricity Network Connections Research*,
   2026, p. 18: 3.9 million looped connections, 14 % of the total; 6 to 25 % by
   area.
   <https://assets.publishing.service.gov.uk/media/6949772372075a1d4a508a14/unlooping-electricity-network-connections-research-summary-report.pdf>
3. Electricity North West, *Service Unlooping Programme*, LRE EJP 8, June 2021,
   section 3.1: about 20 % of domestic premises, around 500,000 households; two
   or more properties per loop.
   <https://www.enwl.co.uk/globalassets/about-us/regulatory-information/riio2/july-2021-submission/ejps/lre_ejp8__service_unlooping_programme.pdf>

## Rerunning

`extract_corpus.jl <cache> <group> <files>` builds a cache of compact cases,
outside the repository. `run_study.sh <julia project> <cache> <work dir>` then
writes the tables in `tables/` (about four minutes). `invariance.jl`,
`reproduce_issue.jl`, `ledger_truth.jl`, `area_breakdown.jl` and
`measure_corpus.jl` run separately; their usage is in the first lines of each file.
