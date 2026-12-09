# Case augmentation

An imported distribution model needs explicit study assumptions before it can
serve as an OPF benchmark. Imports can already carry ratings, source controls,
and limits; missing voltage bounds do not guarantee that the nonlinear power-flow
equations have a solution. Conversion fidelity and operating feasibility must
be assessed separately.

Augmentation adds selected bounds, costs and capability assumptions reproducibly,
following the benchmark-curation motivation of PGLib-OPF ([ref. 1](#augrefs)).
BMOPFTools supports this in the four-wire distribution setting with three
composable, audited operations:

- **`fix_case`** — *structural repairs*. Remove inert elements, drop
  disconnected islands, optionally collapse near-zero-impedance lines to
  switches, strip redundant bounds. Make the graph sound before anything is
  written onto it.
- **`add_generators`** / **`add_ibrs`** — *deliberate DER placement*. Create
  dispatchable `generator` elements (or richer inverter-interfaced `ibr`
  elements) at semantically/topologically chosen buses so the OPF has something
  to decide. Never random; every placement is explained.
- **`augment_case`** — *audited study assumptions*. Inject voltage bounds,
  optionally estimate synthetic thermal limits, price the slack, and derive
  reactive capability. Fills only what is missing; never overwrites.

Each returns a `(net′, TransformationManifest)` pair and **never mutates its
input**. The manifest is the heart of the contract: every value written is
recorded with the rule that produced it and a confidence tag (`:standard`,
`:heuristic`, `:synthetic`, …), so the resulting case is self-documenting and
the modeler can see which numbers are defensible defaults and which are design
choices worth revisiting.

This page explains the workflow and how to read its output. The
[Augmentation reference](augmentation_reference.md) lists every pass, flag,
default and recipe field.

## Why this sequence

The three operations are a *pipeline*, not a menu. The order

```
fix_case ──► add_generators ──► augment_case ──► solve_opf
   │              │                   │
 repair       place DERs         fill gaps
 topology     (p/p_max/cost)     (bounds, limits,
                                  q_min/q_max, slack cost)
```

is deliberate, and each edge exists for a reason:

1. **`fix_case` first** — bounds and generators placed on a broken topology are
   wasted or actively wrong. A DER stranded on an islanded bus injects into
   nothing; a thermal limit on a zero-impedance loop is meaningless. Repair the
   graph — drop the islands, optionally collapse the switch-like lines, remove
   inert loads — *before* annotating it, so every later pass operates on the
   network that will actually be solved.
2. **`add_generators` before the final `augment_case`** — placement writes only
   `p_min`/`p_max`/`cost`. The reactive capability of each DER
   (`q_min`/`q_max`) is then filled by `augment_case`'s generation pass from a
   single power-factor rule. Reversing the order would leave the freshly placed
   DERs with active-power bounds but no reactive capability — silently
   restricting the very flexibility you added them to study. Keeping reactive
   logic in one place (`augment_case`) is why generators go in first. The same
   holds for `add_ibrs`, whose nameplates `augment_case` turns into a full
   dispatch box.
3. **`augment_case` last** — gap-filling is idempotent and only ever fills
   missing fields, so it should see the *final* element set: the repaired
   topology plus the new DERs. Run last, it bounds everything once and
   completely.

The placement step is optional. If you only need a feasible power-flow
benchmark (CVR, state estimation, maximum-load-delivery studies) you can run
`fix_case → augment_case` and skip placement entirely — the slack remains the
only injector. Add DERs when you want the *dispatch* itself to be the object of
study.

## Recommended workflow

```julia
using BMOPFTools

net = parse_bmopf("my_feeder.json")          # or from_dss

net1, fix_mf = fix_case(net)                 # 1. structural repairs first
net2, der_mf = add_generators(net1;          # 2. place DERs (optional)
                 recipe = GeneratorRecipe(strategy = :load_following))
net3, aug_mf = augment_case(net2)            # 3. fill bounds, limits, q, slack cost

render_manifest(fix_mf)                      # inspect what was repaired
render_manifest(der_mf)                      # inspect every placement
render_manifest(aug_mf)                      # inspect what was added

write_bmopf(net3, "my_feeder_ready.json")

result  = solve_opf(net3)
report′ = profile_solution(net3, result)
```

For converter-interfaced DERs, put [`add_ibrs`](@ref) in the generator slot;
`augment_case` then derives each placed IBR's `p_max`/`p_min`/`q_min`/`q_max`
from its nameplate ([Pass 4](@ref pass-4-IBR-dispatch-bounds)):

```julia
net2, ibr_mf = add_ibrs(net1; recipe = IBRRecipe(strategy = :load_following))
net3, aug_mf = augment_case(net2)
```

Passing the report of an earlier [`analyze`](@ref) call on the same network
avoids re-running the voltage-level and provenance analyses inside
`augment_case` (and the voltage-level and connectivity analyses inside
`add_generators` and `add_ibrs`):

```julia
report  = analyze(net2)
net3, aug_mf = augment_case(net2; analysis = report)
```

The report must come from the network being transformed: after `fix_case` or a
placement, analyze the new network before passing a report on.

The [end-to-end tutorial](tutorial_end_to_end.md) walks this pipeline on a real
feeder (external dataset; the docs build does not execute it). The
[DER placement tutorial](tutorial_ders.md) and [VVWO tutorial](tutorial_vvwo.md)
then drill into placement strategies and smart-IBR control, and
[Developing OPF case families](tutorial_case_development.md) builds comparable
scenario sets with explicit placement.

## Choosing a placement strategy

There is no single correct way to place DERs: the right placement depends on the
question the benchmark is meant to probe, because each placement makes a
different constraint the binding edge of the feasible set. Choose the strategy
from the research question:

| Research question | Strategy | What it stresses (binds first) |
|---|---|---|
| Realistic prosumer dispatch, CVR, self-consumption | `:load_following` | Where demand already is; mild, distributed counter-flow |
| Voltage-rise limits, embedded-generation hosting capacity | `:topology_targeted`, `topology_mode = :leaves` | Worst-case voltage rise at feeder ends, far from the source |
| Bulk reverse power flow, upstream thermal limits | `:topology_targeted`, `topology_mode = :near_source` *or* `:hosting_capacity` | Transformer/head-of-feeder loading and reverse flow |

Running several strategies on one base feeder yields a family of benchmark
instances — a voltage-rise case, a thermal-headroom case, a realistic-dispatch
case — each with a different active constraint. That diversity is what makes the
set useful for comparing OPF formulations and solvers. The strategies, sizing
bases and cost options are listed under
[Adding generators](@ref "Adding generators (DER placement)") and
[Adding IBRs](@ref adding-IBRs-der-placement) in the reference.

## [Reading the manifest: where to fine-tune](@id starting-point)

The three operations do **not** claim to produce the one true benchmark. They
produce a *defensible default* — every value is either copied from a published
standard or flagged as a heuristic estimate or a deliberate synthetic choice —
and the manifest is the map of which is which. That distinction tells a modeler
where to spend fine-tuning effort.

Read the manifest back by confidence tag:

- **`:standard` entries** (EN 50160 voltage windows, EN 50549-1 reactive
  capability) are safe to keep unless the case targets a jurisdiction with
  different rules — in which case override the relevant recipe field
  (`v_declared_lv`, `q_capability_pf`, …) and re-run. The slack price is also
  tagged `:standard` because the specification fixes the form of the slack cost
  term; its 1.0 \$/kWh value is a recipe default (`slack_cost`) worth revisiting.
- **`:heuristic` entries** (synthetic thermal ratings, solver guard bounds) are
  estimates to check against real data before relying on them.
- **`:synthetic` entries** (every DER placement) are design choices. These are
  the first things to revisit: the placement strategy, the `der_p_fraction`
  sizing, the `cost_basis`. Change them and you change *what the OPF decides*.

The intended loop is iterative, not one-shot:

```julia
net3, mf = add_generators(net2;
             recipe = GeneratorRecipe(strategy = :topology_targeted,
                                      topology_mode = :leaves))
render_manifest(mf)                      # see every synthetic placement & its driver
# … decide the feeder-end DERs are oversized; lower the fraction and re-run …
net3, mf = add_generators(net2;
             recipe = GeneratorRecipe(strategy = :topology_targeted,
                                      topology_mode = :leaves,
                                      der_p_fraction = 0.3))
```

Because each pass is pure and re-runnable, and the manifest records the *rule*
behind every field, a modeler can converge on a case tailored to their study
without reverse-engineering an opaque, pre-cooked benchmark file. To ship the
manifest with the case, see
[Serializing the manifest](@ref Serialising-the-manifest).

## [Scenario edits](@id scenario-edits)

`augment_case` fills absent study bounds, and `fix_case` repairs structure.
Neither changes the operating physics of the case on purpose. Scenario edits do:
each [`ScenarioEdit`](@ref) is an explicit, opt-in change to the represented
system, such as a source setpoint. [`apply_scenario`](@ref) applies a list of
edits, in order, to an independent copy and returns a manifest of every changed
field; [`preview_scenario`](@ref) returns the same plan without copying or
changing anything.

```julia
edits = [SourceVoltageEdit(factor=1.05)]           # +5 % on every source's phase terminals
preview_scenario(net, edits).entries               # what would change
high_v, manifest = apply_scenario(net, edits; name="high_v")
render_manifest(manifest)
```

The edits follow one contract (issue #135):

- **Selection.** An edit takes explicit ids or a rule such as `:all`. An
  explicitly selected component that the edit does not support is an
  `ArgumentError`. A component reached through a rule is skipped instead, and
  `I.SCENARIO.EXCLUDED` in the manifest's `edit_findings` records why.
- **Repeat semantics.** A `:target` edit is idempotent. A `:scale` edit multiplies
  the recorded **baseline**, not the current value, so applying "+5 %" twice gives
  +5 %. The baseline is kept in `net′["extras"]["scenario_provenance"]` and survives
  [`write_bmopf`](@ref)/[`parse_bmopf`](@ref); `compound=true` multiplies the
  current value deliberately.
- **No silent retuning.** An edit changes only its own fields. Bus voltage
  declarations and bounds, transformer data, load reference voltages, other
  sources and per-unit bases keep their values, even when the edited case
  becomes infeasible.
- **Sweeps.** [`CaseScenario`](@ref) takes an `edits` vector, so
  [`run_case_sweep`](@ref) can combine setpoint and demand scenarios.

### Source-voltage setpoints

[`SourceVoltageEdit`](@ref) changes `v_magnitude` of selected voltage sources:
`mode = :scale` multiplies the phase-terminal magnitudes by `factor`, and
`mode = :target` sets an explicit per-terminal vector in volts. Phase terminals are
identified by their resolved role (the case's terminal conventions), so neutral and
earth entries and every `v_angle` stay as they are. This is the substation-voltage
knob of conservation-voltage-reduction and hosting-capacity studies
([ref. 6](@ref augrefs)): for a constant-impedance load the power scales with the
square of the factor, for a constant-current load linearly, and a constant-power
load does not respond. Compare the results with your study's service-voltage
range (for example ANSI C84.1 ranges A and B, or EN 50160's ±10 %); the edit
does not check or move voltage bounds.

The factor resembles the OpenDSS `Vsource` `pu` property, but it is relative to
the case's own baseline setpoint, not to a separately declared `basekv`. Editing
one source in an AC island that has other sources raises
`W.SCENARIO.SOURCE_REFERENCE_CHANGED`; the other sources are not adjusted. A
source whose `time_series` scales `v_magnitude` is not supported yet.

### Voltage-dependent load laws

[`LoadLawEdit`](@ref) assigns one of the engine's load laws to selected loads:
constant power, current or impedance, ZIP, or exponential
([refs. 7–8](@ref augrefs)). For sub-load ``k`` with coil voltage magnitude
``V`` and reference ``V_0 =`` `v_nom[k]`,

```math
P = p_\text{nom}\left(\alpha_Z \Big(\frac{V}{V_0}\Big)^2 + \alpha_I \frac{V}{V_0} + \alpha_P\right),
\qquad
P = p_\text{nom}\Big(\frac{V}{V_0}\Big)^{\gamma_P},
```

and likewise for ``Q`` with ``\beta`` or ``\gamma_Q``. The edit keeps `p_nom`
and `q_nom` as the power **at the reference voltage**, so each ZIP triple must
sum to one; individual coefficients may be negative, as measured fits often
are ([ref. 9](@ref augrefs)).

The reference voltage is where most load-model mistakes hide (PSK-000004), so
the edit resolves it explicitly, per sub-load, and records the source:

| `reference` | ``V_0`` |
|---|---|
| `:explicit` | `v_ref`, in the coil's own coordinate (phase-to-neutral for WYE coils, line-to-line for DELTA and phase-to-phase coils) |
| `:existing` | the load's current `v_nom` |
| `:connection_nominal` | the nominal bus voltage propagated from the sources' **baseline** setpoints; ``\sqrt{3}`` times it for line-to-line coils, only on a bus with three phase terminals (balanced nominal arrangement) |

Because `:connection_nominal` uses the baseline setpoints, a CVR study can
combine a [`SourceVoltageEdit`](@ref) with a load law in either order and the
law stays anchored at the nominal voltage:

```julia
cvr, mf = apply_scenario(net, [
    SourceVoltageEdit(factor = 0.97),
    LoadLawEdit(law = :zip, alpha = (0.4, 0.3, 0.3), beta = (0.6, 0.2, 0.2),
                reference = :connection_nominal)])
```

Matching the power at one reference voltage does not make two laws
equivalent elsewhere. If a load already has a voltage-dependent law and the
reference moves, `reanchor = :preserve_reference_power` evaluates the old law
at the new reference and stores the result as `p_nom`/`q_nom`; the default
refuses. After the edit, [`check_load_voltage_base_consistency`](@ref) runs on
the edited loads, and a mismatch is an error unless `allow_base_mismatch = true`.

To combine several load classes on one connection, [`mix_zip`](@ref) weights
their ZIP triples by nominal power. ZIP is closed under this aggregation at
every voltage; the exponential law is not.

When cross-checking against OpenDSS, set `Vminpu=0` on the loads: OpenDSS load
models switch to constant impedance below `Vminpu` (0.95 by default), and
BMOPF's laws do not. BMOPF's ZIP corresponds to OpenDSS `model=8` (ZIPV) with
a zero cut-off voltage, and its exponential law to `model=4`.

### Delta-load scenarios

[`DeltaLoadEdit`](@ref) reconnects selected three-phase WYE loads across their
phase terminals as DELTA loads. This changes the load's connection, and no
allocation of its power is an equivalence: a three-wire delta draws no
zero-sequence line current, so the neutral current of an unbalanced wye load
disappears ([ref. 10](@ref augrefs)). What can be kept, at the balanced
nominal reference ``V_a``, ``V_b = a^2 V_a``, ``V_c = a V_a`` with
``a = e^{j2\pi/3}``, is the rest of the line current and the total power.
The default `allocation = :sequence_match` removes the zero-sequence current
``I_0 = (I_a + I_b + I_c)/3`` and takes the delta currents with no circulating
component,

```math
I'_k = I_k - I_0, \qquad I_{ab} = \tfrac{1}{3}\left(I'_a - I'_b\right) \;\text{(cyclic)},
\qquad S_{ab} = V_{ab}\, \overline{I_{ab}},
```

so that ``I_{ab} - I_{ca} = I'_a``: the delta draws the same positive- and
negative-sequence line currents. The total complex power is unchanged because
``\sum_k V_k \overline{I_0} = \overline{I_0} \sum_k V_k = 0`` for balanced
voltages. The pair powers do not depend on the voltage magnitude, only on the
phase rotation, which `sequence` declares (`:positive` by default, in the
order of the phase terminals). `:equal` and `:weights` keep only the total.

A constant-power load's `v_nom` becomes ``\sqrt{3}`` times its phase value, the
line-to-line coordinate of the balanced arrangement (PSK-000004). A
voltage-dependent load is refused unless `law_policy = :carry_coefficients`,
because the same coefficients then act on pair voltages, which is a different
physical response. Under strong unbalance a pair can receive negative active
power; `W.SCENARIO.DELTA_PAIR_NEGATIVE_POWER` reports it.

### Neutral-grounding scenarios

In four-wire networks the grounding arrangement shapes neutral voltages,
neutral and earth currents, losses and therefore OPF results
([refs. 11–12](@ref augrefs)). [`GroundingEdit`](@ref) adds earth connections
to bus neutrals so that arrangements can be compared:

```julia
men, mf = apply_scenario(net, [GroundingEdit(buses = :load_buses, impedance = 10.0,
    assumptions = ["MEN earthing at every customer point, 10 Ω electrode"])])
```

- **Where.** Explicit buses, or a placement template: `:load_buses` (every
  customer point, as in a multiple-earthed-neutral / TN-C-S study),
  `:leaf_buses` (feeder ends) or `:transformer_secondaries` (as in a TT study,
  where only the supply neutral is earthed; IEC 60364-1 defines these
  systems). `every = n` thins a template in breadth-first order from the
  sources. The grounded terminal is the bus's neutral by declared role
  (PSK-000002); buses without one, or not connected to a source, are skipped.
- **What.** A finite impedance ``Z`` becomes a scalar shunt ``Y = 1/Z`` on the
  neutral; `impedance = :ideal` adds the neutral to
  `perfectly_grounded_terminals`. One never stands in for the other.
- **Existing paths.** `:add` keeps them (and reports the parallel path),
  `:replace` removes single-terminal neutral-to-earth shunts first, and
  `:skip_if_grounded` leaves grounded points alone. Transformer-internal
  grounding (`r/x_neutral_*`) blocks `:replace`. Re-applying an edit updates
  its own shunts instead of adding parallel copies.

The templates are study assumptions, not a statement of what any standard or
installation requires; record the assumption with `assumptions`. Electrode,
soil, touch-voltage and protection behavior are outside the model, and adding
grounding does not by itself establish the grounding precondition of a Kron
reduction (PSK-000008).

### Single-phase service scenarios

Which phase each single-phase customer is connected to drives unbalance,
neutral current and hosting capacity in low-voltage networks, and real
allocations are often unknown. Monte Carlo phase allocation is common practice
([refs. 13–14](@ref augrefs)). [`ServicePhaseEdit`](@ref) changes the phase
allocation of radial end services: a line whose leaf bus has no other branch.

- `operation = :rephase` moves a single-phase service (one phase conductor and
  a neutral) to another phase of its parent bus. Only the parent-side terminal
  of the phase conductor changes.
- `operation = :collapse` turns a multi-phase service into a single-phase one:
  the line keeps the chosen phase conductor and the neutral, with the
  **principal** 2 × 2 submatrix of its impedance and ratings in a cloned
  linecode, and a WYE load at the leaf carries the sum of its phase powers.
  Keeping the submatrix is exact for the conductors that remain (the removed
  ones carry no current); it is not a Kron reduction, which would assume the
  removed conductors were grounded (PSK-000008).

The phase is given per line (`phase = Dict(line => phase)`) or by a rule over
the services in breadth-first order from the sources: `:round_robin`,
`:balance_greedy` (largest demand first onto the least-loaded phase of its
galvanic island, the usual greedy baseline for phase balancing
([ref. 15](@ref augrefs))), or `:seeded_uniform`. The seeded rule draws from a
SHA-256 hash of the seed and line id, so a seed gives the same allocation on
every Julia version and platform, and the draw is recorded:

```julia
specs = [CaseScenario(name = "alloc_$s",
             edits = [ServicePhaseEdit(operation = :rephase,
                                       rule = :seeded_uniform, seed = s)])
         for s in 1:20]
rows = run_case_sweep(net, specs; solve = n -> solve_pf(n; optimizer = Ipopt.Optimizer))
```

Services with equipment that cannot follow the change (a DELTA or
phase-to-phase load, a generator or IBR on a removed phase, a multi-terminal
shunt), with unequal per-phase load laws, or whose linecode is compiled from a
line geometry are skipped under a rule and refused when named.

```@docs
ScenarioEdit
SourceVoltageEdit
LoadLawEdit
DeltaLoadEdit
GroundingEdit
ServicePhaseEdit
mix_zip
apply_scenario
preview_scenario
ScenarioPreview
```

## Why augment? — rationale and literature

The approach follows established practice in two adjacent communities.

**Curated benchmarks, not raw data.** The AC transmission community learned that
raw network snapshots make poor optimization benchmarks: they lack generation
limits, costs and thermal ratings, so an OPF over them is under-constrained and
non-comparable across studies. PGLib-OPF answered this by *curating* a library
in which "all networks have reasonable values for key parameters"
([ref. 1](#augrefs)). `augment_case` does the four-wire-distribution equivalent,
with the added discipline that the source of every value (which standard, or
"synthetic") is recorded rather than baked in silently. The companion
design-goals analysis for unbalanced OPF benchmarks makes the same point for
distribution: a benchmark must make its bounds and assumptions explicit to be
reproducible ([ref. 4](#augrefs)).

**Standards as the source of defaults.** Where a value *can* be grounded in a
published standard, it should be, so the default is auditable rather than
arbitrary. Voltage windows follow EN 50160:2010 and DER reactive capability
follows EN 50549-1:2019. IEEE 1547-2018 ([ref. 5](#augrefs)) specifies
reactive capability as a fraction of nameplate kVA (Category B: 44 % injecting
and absorbing; Category A: 44 % injecting, 25 % absorbing); the P-based
`q_capability_pf` rule does not reproduce it, so ANSI-region studies write those
bounds from the kVA rating. This is why `augment_case` separates
standards-derived fills from synthetic ones in the manifest. Conductor
ampacities are the deliberate exception: the thermal pass is a **heuristic
estimate** loosely calibrated to IEC 60364-5-52:2009 / IEC 60228:2004 tables,
not a conformant derivation (a bare R₁₁ does not identify the conductor
material, class, or installation), and is tagged as such.

**DER scenarios as designed inputs.** Where a value *cannot* be
standardized — chiefly where to place generation and how large to make it — the
literature treats it as a deliberately varied scenario rather than a fixed fact.
EPRI's DRIVE hosting-capacity method contrasts *distributed* placement (many
small injections, representative of residential rooftop PV) with *centralized*
placement (a single large interconnection), because the two stress a feeder in
opposite ways ([ref. 2](#augrefs)); NREL's SMART-DS effort exposes DER siting
and sizing as configurable scenario knobs over a fixed base network
([ref. 3](#augrefs)). The placement strategies (`:load_following`,
`:topology_targeted` leaves/near-source, `:hosting_capacity`) are the BMOPF
analogues of those scenario choices, and tagging them `:synthetic` acknowledges
that they are design decisions, not measurements.

## Limitations

`augment_case` does not handle the following:

- **Zero-sequence voltage bound (`vzero_max`)** — the appropriate limit
  depends on the earthing system (TN, TT, IT have fundamentally different
  zero-sequence behavior) and cannot be standardized without knowing the
  system's neutral earthing arrangement. Use [`provenance_analysis`](@ref)
  earthing zone results to choose a value if needed.
- **Reactive load (`q_nom`)** — existing reactive demand is preserved as-is.
  If loads were imported with `pf = 0.88` OpenDSS defaults
  (flagged by `I.PROV.DSS_DEFAULT_PF`) the values should be reviewed
  before treating them as benchmark data.
- **Transformer ratings** — no transformer thermal rating is inferred. The
  nameplate `s_rating` (VA) must come from the source data; when present, the
  OPF enforces it directly.

## [References](@id augrefs)

Numbered citations on this page refer to this list. Power-quality and ampacity
standards (EN 50160:2010, EN 50549-1:2019, IEC 60228:2004, IEC 60364-5-52:2009)
are cited at their point of use in the
[Augmentation reference](augmentation_reference.md).

1. S. Babaeinejadsarookolaee et al., "The power grid library for benchmarking
   AC optimal power flow algorithms," arXiv:1908.02788, 2019. (PGLib-OPF,
   maintained by the IEEE PES Task Force on Benchmarks for Validation of
   Emerging Power System Algorithms.)
2. Electric Power Research Institute, *Distribution Resource Integration and
   Value Estimation (DRIVE)*, EPRI, Palo Alto, CA, 2016 — hosting-capacity
   methodology contrasting distributed vs centralized DER placement.
3. B. Palmintier et al., "SMART-DS: Synthetic models for advanced, realistic
   testing — distribution systems and scenarios," National Renewable Energy
   Laboratory (NREL), Golden, CO, 2017.
4. F. Geth, A. C. Chapman, R. Heidari, J. Clark, "Considerations and design
   goals for unbalanced optimal power flow benchmarks," *Electric Power Systems
   Research* 235 (2024) 110646.
5. IEEE Std 1547-2018, *IEEE Standard for Interconnection and Interoperability
   of Distributed Energy Resources with Associated Electric Power Systems
   Interfaces*, IEEE, 2018.
6. Z. Wang, J. Wang, "Review on implementation and assessment of conservation
   voltage reduction," *IEEE Transactions on Power Systems* 29(3) (2014)
   1306–1315.
7. IEEE Task Force on Load Representation for Dynamic Performance, "Standard
   load models for power flow and dynamic performance simulation," *IEEE
   Transactions on Power Systems* 10(3) (1995) 1302–1313.
8. A. Arif, Z. Wang, J. Wang, et al., "Load modeling—A review," *IEEE Transactions on Smart Grid* 9(6) (2018) 5986–5999.
9. A. Bokhari et al., "Experimental determination of
   the ZIP coefficients for modern residential, commercial, and industrial
   loads," *IEEE Transactions on Power Delivery* 29(3) (2014) 1372–1381.
10. W. H. Kersting, *Distribution System Modeling and Analysis*, 4th ed., CRC
    Press, 2017 (wye and delta load models, sequence components).
11. R. M. Ciric, A. P. Feltrin, L. F. Ochoa, "Power flow in four-wire
    distribution networks—general approach," *IEEE Transactions on Power
    Systems* 18(4) (2003) 1283–1290.
12. S. Claeys, F. Geth, G. Deconinck, "Optimal power flow in four-wire
    distribution networks: Formulation and benchmarking," *Electric Power
    Systems Research* 213 (2022) 108522.
13. A. Navarro-Espinosa, L. F. Ochoa, "Probabilistic impact assessment of low
    carbon technologies in LV distribution systems," *IEEE Transactions on
    Power Systems* 31(3) (2016) 2192–2203.
14. V. Rigoni, L. F. Ochoa, G. Chicco, A. Navarro-Espinosa, T. Gruber,
    "Representative residential LV feeders: A case study for the North West of
    England," *IEEE Transactions on Power Systems* 31(1) (2016) 348–360.
15. J. Zhu, M.-Y. Chow, F. Zhang, "Phase balancing using mixed-integer linear
    programming," *IEEE Transactions on Power Systems* 13(4) (1998) 1487–1492.
