# Case augmentation

An imported distribution model needs explicit study assumptions before it can
serve as an OPF benchmark. Imports can already carry ratings, source controls,
and limits; missing voltage bounds do not guarantee that the nonlinear power-flow
equations have a solution. Conversion fidelity and operating feasibility must
be assessed separately.

Augmentation adds selected bounds, costs and capability assumptions reproducibly,
following the benchmark-curation motivation of PGLib-OPF ([ref. 1](#augrefs)).
BMOPFTools supports this in the four-wire distribution setting with three
composable, audited preparation operations, and with scenario edits for
studies that change the physics on purpose:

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
- **`apply_scenario`** — *scenario edits*. Change a physical assumption on
  purpose, such as a source setpoint, a load law, a connection, an earth path
  or a phase allocation, and record the change. See
  [Scenario edits](@ref scenario-edits).

Each returns a `(net′, TransformationManifest)` pair and **never mutates its
input**. The manifest is the heart of the contract: every value written is
recorded with the rule that produced it and a confidence tag (`:standard`,
`:heuristic`, `:synthetic`, …), so the resulting case is self-documenting and
the modeler can see which numbers are defensible defaults and which are design
choices worth revisiting.

This page explains the workflow and how to read its output. The
[Augmentation reference](augmentation_reference.md) lists every pass, flag,
default and recipe field, and every scenario edit's keywords and
eligibility rules.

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

A benchmark case describes one network in one operating state. Many studies
ask what happens when a physical assumption changes. Each [`ScenarioEdit`](@ref)
makes one such change, explicitly and with a record. The other operations on
this page differ in purpose. `augment_case` fills in study assumptions that
are missing. `fix_case` repairs structure; a few of its opt-in passes, such as
promoting low-resistance grounding to ideal grounding or turning near-zero
impedances into switches, also change the represented physics as
simplifications. Scenario edits are for changes that are the point of the
study.

### Which edit answers which question

| Study question | Edit(s) |
|---|---|
| How much demand does a lower substation voltage save (CVR)? How much PV fits before voltages rise too far? | [`SourceVoltageEdit`](@ref), with [`LoadLawEdit`](@ref) for the load response |
| How sensitive is my result to the load model? | [`LoadLawEdit`](@ref) |
| How much depends on loads being phase-to-neutral rather than phase-to-phase? | [`DeltaLoadEdit`](@ref) |
| How do TT and multiple-earthed-neutral earthing compare? | [`GroundingEdit`](@ref) |
| What spread of unbalance and neutral current do unknown customer phases cause? | [`ServicePhaseEdit`](@ref), swept over seeds |

The keywords, defaults and eligibility rules of every edit are listed together
in the [Augmentation reference](@ref scenario-edits-reference).

### The workflow: preview, inspect, apply, verify

Take the case-development feeder that ships with the package and ask a CVR
question: how much does the demand drop when the substation voltage is
lowered, and what happens to the lowest customer voltage? CVR only pays off if
loads draw less power at lower voltage, so the study needs a voltage-dependent
load law as well as the source change. The ZIP coefficients here are
illustrative; [literature presets](@ref "Voltage-dependent load laws") are
listed below.

**Preview** the edits. This changes nothing; it shows what each edit will
select, change and skip:

```@example scenario_cvr
using BMOPFTools, JuMP, Ipopt
base = parse_bmopf(joinpath(pkgdir(BMOPFTools), "test", "data", "case_development", "feeder.json"))
law  = LoadLawEdit(law = :zip, alpha = (0.4, 0.3, 0.3), beta = (0.6, 0.2, 0.2),
                   reference = :connection_nominal)
preview_scenario(base, [SourceVoltageEdit(factor = 0.95), law]; name = "cvr_0.95")
```

**Inspect** anything that was skipped or chosen. The same records are in the
manifest of the applied case:

```@example scenario_cvr
low, manifest = apply_scenario(base, [SourceVoltageEdit(factor = 0.95), law]; name = "cvr_0.95")
[(s["edit"], s["selected"], s["excluded"]) for s in manifest.edit_selections]
```

**Apply and verify** across a range of setpoints. Check the solver's
termination and primal status before reading any number: an unsolved case is
not a data point, and the loop reports it instead of reading from it.

```@example scenario_cvr
function cvr_point(net)
    res = solve_pf(net; optimizer = optimizer_with_attributes(Ipopt.Optimizer, "print_level" => 0, "sb" => "yes"))
    status = "$(res["termination_status"]) / $(res["primal_status"])"
    ok = res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL") &&
         res["primal_status"] == "FEASIBLE_POINT"
    ok || return (ok, status, NaN, NaN)          # no usable point: read nothing from it
    p = sum(r["pd"] for l in values(res["load"]) for r in values(l))
    v(b, t) = complex(res["bus"][b][t]["vr"], res["bus"][b][t]["vi"])
    vmin = minimum(abs(v(b, t) - v(b, "n")) for b in keys(net["bus"]) for t in ("1", "2", "3"))
    ok, status, p, vmin
end
println(rpad("factor", 8), rpad("load [kW]", 11), "lowest V_pn [V]")
for f in (0.94, 0.97, 1.00, 1.03)
    net, _ = apply_scenario(base, [SourceVoltageEdit(factor = f), law]; name = "cvr_$f")
    ok, status, p, vmin = cvr_point(net)
    ok || (println(rpad(f, 8), "no usable solution: ", status); continue)
    println(rpad(f, 8), rpad(round(p / 1e3; digits = 3), 11), round(vmin; digits = 1))
end
```

The demand falls as the voltage falls, and the table shows how far the lowest
phase-to-neutral voltage falls with it. Compare that voltage against your
study's service limits; the edit does not move or check them. This is a
snapshot of power, not energy. A kWh saving needs a time series or durations
for each operating point. For larger families, put the edits into
[`CaseScenario`](@ref)s and use [`run_case_sweep`](@ref); each row keeps its
manifest, including `edit_selections`.

### What every edit guarantees

These rules hold for every edit, so that scenarios stay reproducible and
auditable:

- **Selection is explicit, and skips are visible.** An edit takes explicit ids
  or a rule such as `:all`. A component that is named explicitly but not
  supported is an error, and the message lists every such id with a remedy. A
  component reached through a rule is skipped instead. The skip is reported as
  `I.SCENARIO.EXCLUDED` with a [reason code](@ref "SCENARIO — scenario edits"),
  and a rule that selects nothing raises `W.SCENARIO.EMPTY_SELECTION`.
- **Re-running a script does not compound.** A `:target` edit sets a value, so
  applying it twice changes nothing. A `:scale` edit multiplies the recorded
  **baseline**, not the current value. Suppose a script applies
  `SourceVoltageEdit(factor = 0.95)` to a case it loaded from disk, and that
  case was itself saved after a −5 % edit. The source still ends at 0.95 times
  the original setpoint, not 0.9025. The baselines live in
  `net′["extras"]["scenario_provenance"]` and survive
  [`write_bmopf`](@ref)/[`parse_bmopf`](@ref). Pass `compound = true` to
  multiply the current value on purpose. To adopt an edited case as a new
  base, call [`clear_scenario_provenance`](@ref).
- **Nothing else is retuned.** An edit changes only its own fields. Raise a
  source by 5 % and the bus voltage bounds stay where they were, even if the
  OPF becomes infeasible. That outcome is a finding of the study, not
  something to repair silently.
- **The manifest is the audit trail.** It records each edit's parameters, its
  selections and per-component choices (`edit_selections`, for example a seeded
  draw), every changed field with old and new values, and hashes of the input
  and output cases with the package version. This holds for
  `apply_scenario` and for sweeps through `materialize_scenario`.

A few terms recur below:

- **Terminal role.** Whether a bus terminal is a phase, the neutral or earth.
  Roles come from the case's terminal conventions, never from guessing at
  labels (see the [terminals primer](terminals_primer.md)).
- **AC island.** Buses joined by lines, closed switches or transformers.
- **PSK-0000NN.** A stable identifier of a scientific claim that the package's
  checks are tied to (see [Scientific contracts](scientific_contracts.md)).

### Combining edits

Edits apply in order, each to the result of the one before, and the order
sometimes matters:

- **Connection first, then the law.** [`DeltaLoadEdit`](@ref) refuses
  voltage-dependent loads by default, and [`ServicePhaseEdit`](@ref) cannot
  merge a load whose law differs between phases. Reconnect first, then apply
  [`LoadLawEdit`](@ref).
- **Source voltage and load law in either order.** With
  `reference = :connection_nominal` the law is anchored at the nominal
  voltage, not at the edited setpoint, as the workflow example above relies on.
- **Grounding and services in either order.** A grounding shunt at a leaf bus
  stays on the neutral when the service is collapsed.

### Source-voltage setpoints

[`SourceVoltageEdit`](@ref) changes `v_magnitude` of selected voltage sources:
`mode = :scale` multiplies the phase-terminal magnitudes by `factor`, and
`mode = :target` sets an explicit per-terminal vector in volts. Phase terminals are
identified by their resolved role (the case's terminal conventions), so neutral and
earth entries and every `v_angle` stay as they are. This is the substation-voltage
knob of conservation-voltage-reduction (CVR) and hosting-capacity studies
([ref. 6](@ref augrefs)). For a load on the source bus, a constant-impedance load's
power scales with the square of the factor, a constant-current load's linearly,
and a constant-power load does not respond; further down a feeder the load
terminal voltage, not the factor, is what counts. Compare the results with your study's service-voltage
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
| `:connection_nominal` | the nominal bus voltage propagated from the sources' **baseline** setpoints; for a phase-to-phase coil, the pair voltage of the bus's nominal arrangement, computed as for voltage bounds: from a declared `va_nom`, else 2× on a recognized split-phase bus or ``\sqrt{3}``× on a three-phase bus (two undeclared terminals are ambiguous and the load is skipped) |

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
equivalent elsewhere. This matters when a load already has a
voltage-dependent law and the reference moves, because its `p_nom` was stated
at the old reference. Take a ZIP load with ``\alpha = (0.4, 0.3, 0.3)`` drawing
1000 W at 230 V, re-anchored at 240 V. With ``r = 240/230 = 1.0435`` the old law
gives ``1000 \cdot (0.4 r^2 + 0.3 r + 0.3) = 1048.6`` W at 240 V, and
`reanchor = :preserve_reference_power` stores exactly that as the new `p_nom`.
The default refuses instead, so that a moved anchor is never silent.

After the edit, each edited load's reference is checked against its
connection voltage (PSK-000004), with the same geometry the
`:connection_nominal` reference uses, so a derived reference is never rejected
by a different assumption. A ratio outside 0.8–1.25 is an error unless
`allow_base_mismatch = true`; a load whose connection voltage cannot be
determined is reported as unchecked. Per-sub-load vectors (one triple, exponent or `v_ref` per phase)
require explicit `load_ids`.

To combine several load classes on one connection, [`mix_zip`](@ref) weights
their ZIP triples by nominal power. ZIP is closed under this aggregation at
every voltage; the exponential law is not.

#### Literature presets

[`load_law_presets`](@ref) lists ZIP laws transcribed from Bokhari et al.
(2014) ([ref. 9](@ref augrefs)), in three fit families:

| Names | What they are | Fitted data |
|---|---|---|
| `bokhari2014_cvr_*` | 29 devices fitted with a 100 V cut-off (Table VII, first half), the fits the paper uses for CVR | 100–130 V on 120 V equipment; from 174 V on 208 V equipment, upper end not stated |
| `bokhari2014_device_*` | the same 29 devices fitted with their actual cut-off voltage (Table VII, second half) | from the cut-off voltage to 130 V for the 120 V devices shown in Fig. 3 (television, projector, refrigerator); upper end not stated for the others |
| `bokhari2014_class_*` | 13 customer classes (Table VI, summer), aggregated from the `device` fits with the paper's equipment weights | no fitted range stated |

[`load_law_preset`](@ref) returns the coefficients with their provenance:
table, page, printed values, fit family and the fitted endpoints the paper
establishes (`nothing` for the rest). `LoadLawEdit(preset = …)` applies one:

```julia
p = load_law_preset("bokhari2014_class_residential_c")
p.alpha_published, p.table, p.fit_family    # ((1.56, -2.49, 1.93), "VI", "class_aggregation")
apply_scenario(net, LoadLawEdit(preset = "bokhari2014_class_residential_c",
                                reference = :connection_nominal))
```

The coefficients are stored as printed, with two decimals, so a triple sums
to 1 only within rounding. The preset divides each triple by its sum, and the
manifest records the printed values. The transcription is checked against
the paper itself:

- **Class aggregation.** [`mix_zip`](@ref) applied to the `device` presets with
  the Table V equipment shares reproduces each residential class's active
  coefficients in Table VI within 0.012. The industrial class cannot be
  reproduced this way, so it was evidently built from more than the tested
  devices.
- **Worked example.** The `cvr` row of the LCD television equals the worked
  example the paper prints in its eqs. (9)–(10).

For a CVR study, prefer the `cvr` device fits, which were made over the
voltage range CVR uses. To build your own customer class from devices, weight
each device by its share of the class's nominal active and reactive power:

```julia
fridge = load_law_preset("bokhari2014_cvr_refrigerator")
tv     = load_law_preset("bokhari2014_cvr_lcd_television")
mix = mix_zip([(alpha = fridge.alpha, beta = fridge.beta, p = 120.0, q = 52.0),
               (alpha = tv.alpha,     beta = tv.beta,     p = 210.0, q = -21.0)])
LoadLawEdit(load_ids = ["house_17"], law = :zip, alpha = mix.alpha, beta = mix.beta)
```

Three cautions come with every preset:

- **Fitted range, not dropout.** A ZIP fit only holds over the data it was
  fitted to. The fitted interval is not a model of the equipment: below its
  cut-off voltage a real device stops or misbehaves, while the ZIP law keeps
  drawing power at any voltage. The
  reactive coefficients are large and of opposite sign, for example
  ``\beta = (10.1, -16.75, 7.65)`` for residential stratum C, so the
  polynomial can go far astray outside that range.
- **Different equipment.** They describe US 120 V / 60 Hz appliances measured
  in 2012. Using them for another supply system or another appliance stock
  assumes the per-unit response carries over.
- **Static model.** It is a static model for steady-state studies; the IEEE
  Task Force cautions against static models for motor loads in dynamic
  simulation ([ref. 7](@ref augrefs)).

The review by Arif et al. ([ref. 8](@ref augrefs)) collects appliance ZIP
coefficients from several studies in its Table I. Its first block repeats
Bokhari et al.'s actual-cut-off fits with further rounding, and some of its
other rows do not sum to one, which is why the presets come from the primary
source.

When cross-checking against OpenDSS, set `Vminpu=0` on the loads: OpenDSS load
models switch to constant impedance below `Vminpu` (0.95 by default), and
BMOPF's laws do not. BMOPF's ZIP corresponds to OpenDSS `model=8` (ZIPV) with
a zero cut-off voltage, and its exponential law to `model=4`.

### Delta-load scenarios

Use [`DeltaLoadEdit`](@ref) to ask how much a result depends on loads being
connected phase-to-neutral. Typical cases are MV or industrial loads whose
connection is uncertain, or a check of how much of a solution's neutral current
and unbalance comes from the load connection. The edit reconnects selected
three-phase WYE loads across their three phase terminals:

```julia
dl, mf = apply_scenario(net, DeltaLoadEdit(load_ids = :all))   # every eligible load
dl, mf = apply_scenario(net, DeltaLoadEdit(load_ids = ["mill"], allocation = :equal))
```

`load_ids` is required, because reconnecting loads is never a sensible default.

**No allocation is an equivalence.** A three-wire delta cannot draw
zero-sequence line current, so the neutral current of an unbalanced wye load
always disappears ([ref. 10](@ref augrefs)). The allocation decides what is
kept instead:

| `allocation` | Keeps, at the balanced nominal voltages | Use when |
|---|---|---|
| `:sequence_match` (default) | the total complex power and the positive- and negative-sequence line currents | the wye load's unbalance should carry over as far as physics allows |
| `:equal` | the total complex power, split in thirds | a balanced delta load is the intended scenario |
| `:weights` | the total, split by three given weights | the pair split is known from elsewhere |

How `:sequence_match` works: compute the wye load's currents ``I_k`` at the
balanced nominal voltages ``V_a``, ``V_b = a^2 V_a``, ``V_c = a V_a``
(``a = e^{j2\pi/3}``). Remove their common zero-sequence part
``I_0 = (I_a + I_b + I_c)/3``. Then take the delta currents with no
circulating component:

```math
I'_k = I_k - I_0, \qquad I_{ab} = \tfrac{1}{3}\left(I'_a - I'_b\right) \;\text{(cyclic)},
\qquad S_{ab} = V_{ab}\, \overline{I_{ab}} .
```

Because ``I_{ab} - I_{ca} = I'_a``, at the balanced reference the delta draws
exactly the wye load's line currents minus their zero sequence. The total
power is unchanged, since ``\sum_k V_k \overline{I_0} = \overline{I_0} \sum_k V_k = 0``
when the voltages are balanced. For a balanced load it reduces to `:equal`.

Be precise about what carries over to a solved case. For a constant-power load,
the specified total ``P + jQ`` of the pairs equals that of the wye load at every
operating point, because the pair powers are fixed numbers. The line-current
match holds only at the balanced reference: at the solved, unbalanced voltages
the currents differ, and the power imported at the source can differ too,
because losses change.

**Phase rotation is read in each load's own terminal order.** The allocation
depends on the rotation, not on the voltage magnitude, and `sequence` declares
it in the order of the load's phase terminals:

```julia
# Both loads are positive sequence (a → b → c), listed in different orders.
DeltaLoadEdit(load_ids = ["l_abc"])                         # terminal_map ["a","b","c","n"]
DeltaLoadEdit(load_ids = ["l_acb"], sequence = :negative)   # terminal_map ["a","c","b","n"]
```

A single `sequence` over `load_ids = :all` assumes every selected load lists its
phases in the same rotation. A case imported from several sources can mix
orders. In that case, split the selection into one edit per order.

Two consequences to expect:

- **Negative pair power.** Under strong unbalance a pair can get negative
  active power. `W.SCENARIO.DELTA_PAIR_NEGATIVE_POWER` reports it, and it is
  not repaired.
- **Reference voltage.** A constant-power load's `v_nom` becomes ``\sqrt{3}``
  times its phase value, the line-to-line value of the balanced arrangement
  (PSK-000004). A voltage-dependent load is refused unless
  `law_policy = :carry_coefficients`, because its coefficients would then act
  on pair voltages, which is a different physical response. Alternatively,
  reconnect first and apply [`LoadLawEdit`](@ref) afterwards.

### Neutral-grounding scenarios

In four-wire networks the earthing arrangement shapes neutral voltages,
neutral and earth currents, losses and therefore OPF results
([refs. 11–12](@ref augrefs)). Many feeders' earthing is only partly known, so
comparing arrangements is a common study. Three arrangements recur (IEC
60364-1 defines the system types):

- **TT.** Only the supply transformer's neutral is earthed. Customers have
  their own earth electrodes, which are not connected to the neutral.
- **TN-C-S / PME.** The neutral is also earthed at customer installations.
  Australia and New Zealand call this the *multiple earthed neutral* (MEN)
  system (AS/NZS 3000). The many earth paths hold the neutral close to earth
  potential.
- **Isolated.** No earth path at all. This is outside what an edit can add.

[`GroundingEdit`](@ref) adds earth connections to bus neutrals so that such
arrangements can be compared on the same feeder:

```julia
tt,  _ = apply_scenario(net, GroundingEdit(template = :transformer_secondaries, impedance = 5.0))
men, _ = apply_scenario(net, GroundingEdit(template = :load_buses, impedance = 10.0,
    assumptions = ["MEN earthing at every customer point, 10 Ω electrode"]))
```

- **Where.** Explicit `bus_ids`, or a `template`: `:load_buses` (every
  customer point), `:leaf_buses` (feeder ends: one incident branch, never a
  source bus) or
  `:transformer_secondaries`. `every = n` keeps every n-th eligible bus in
  breadth-first order from the sources, and keeps the same buses when the
  edit is applied again. The grounded terminal is the bus's
  neutral by declared role (PSK-000002). Buses without one, or not connected
  to a source, are skipped and reported.
- **What.** A finite impedance ``Z`` becomes a scalar shunt ``Y = 1/Z`` on the
  neutral; for example ``Z = 10 + 5j`` Ω gives ``Y = 0.08 - 0.04j`` S.
  `impedance = :ideal` adds the neutral to `perfectly_grounded_terminals`
  instead. A small impedance is never turned into an ideal ground, and
  `:ideal` is never turned into a large admittance.
- **Existing paths.** An earth path is a shunt through which the neutral's
  voltage drives current to earth, or transformer-internal grounding. A
  phase-to-neutral device, or a phase-to-earth shunt with no neutral entries,
  is not one. `:add` keeps existing
  paths, and reports the parallel path.
  `:replace` first removes single-terminal neutral-to-earth shunts at the
  point. `:skip_if_grounded` leaves grounded points alone. Grounding inside a
  transformer (`r/x_neutral_*`) blocks `:replace`. Re-applying an edit updates
  the shunts it created, recorded in `extras.scenario_provenance`, instead of
  adding parallel copies.

The templates are study assumptions, not a statement of what any standard or
installation requires; record the assumption with `assumptions`. Electrode,
soil, touch-voltage and protection behavior are outside the model. Adding
grounding also does not by itself establish the grounding precondition of a
Kron reduction (PSK-000008).

### Single-phase service scenarios

Which phase each single-phase customer is connected to drives unbalance,
neutral current and hosting capacity in low-voltage networks, and real
allocations are often unknown. Probabilistic LV impact studies sample, for
example, which houses adopt low-carbon technologies and their profiles, while
keeping each house's phase connection fixed ([ref. 13](@ref augrefs)).
Sampling the phase connection itself is a further study assumption, which
this edit makes reproducible. [`ServicePhaseEdit`](@ref) changes the
phase allocation of **radial end services**: lines whose far bus has no other
branch and no source.

- `operation = :rephase` moves a single-phase service (one phase conductor and
  a neutral) to another phase of its parent bus. Only the parent-side terminal
  of the phase conductor changes; the leaf bus keeps its own labels.
- `operation = :collapse` turns a multi-phase service into a single-phase one.
  The line keeps the chosen phase conductor and the neutral, and a WYE load at
  the leaf carries the sum of its phase powers. The line's impedance becomes
  the **principal** 2 × 2 submatrix of the kept conductors, in a cloned
  linecode. That is exact for the conductors that remain, because the removed
  ones carry no current. It is not a Kron reduction, which would assume the
  removed conductors were grounded (PSK-000008).

Say which phase each service gets, either explicitly or with an `assign` rule
applied in breadth-first order from the sources:

```julia
# Explicit: the Dict's keys are the selection; a typo is an error.
apply_scenario(net, ServicePhaseEdit(operation = :rephase,
                                     phase_by_line = Dict("svc12" => "b", "svc13" => "c")))

# By rule, over every supported service.
apply_scenario(net, ServicePhaseEdit(line_ids = :all, operation = :rephase,
                                     assign = :balance_greedy))
```

| `assign` | Chooses |
|---|---|
| `:round_robin` | the parent bus's phases in turn |
| `:balance_greedy` | the largest demand first, each onto the phase with the least demand assigned so far in its galvanic island, a simple greedy heuristic. It balances only the moved demand, not the existing loading, and need not give the most even split; optimal phase balancing is a separate optimization problem ([ref. 14](@ref augrefs)). |
| `:seeded_uniform` | a uniform draw per service from a SHA-256 hash of `seed` and the line id. A seed gives the same allocation on every Julia version and platform. |

Every choice is recorded in the manifest, under the edit's selection
(`manifest.edit_selections[i]["choices"]`, also in each `run_case_sweep` row's manifest), with the line, the phase, and the
draw or running totals. A phase-allocation Monte Carlo is then a sweep over
seeds:

```julia
using JuMP, Ipopt
specs = [CaseScenario(name = "alloc_$s",
             edits = [ServicePhaseEdit(line_ids = :all, operation = :rephase,
                                       assign = :seeded_uniform, seed = s)])
         for s in 1:20]
rows = run_case_sweep(net, specs; solve = n -> solve_pf(n; optimizer = Ipopt.Optimizer))
```

`line_ids` is required (or implied by the keys of `phase_by_line`), because
changing every service's phase is never a sensible default. Eligibility is
decided before any phase is assigned, so an ineligible service never takes a
slot in a rule's order or demand in the greedy totals; a collapse is offered
only the phases it can keep (equipment or a switch on the others rules them
out). Services with equipment that cannot follow a collapse (a
DELTA or phase-to-phase load, a generator or IBR on a removed phase, a
multi-terminal shunt), with a load law that differs between phases, or whose
linecode is compiled from a line geometry are skipped under a rule and
refused when named; the [reason codes](@ref "SCENARIO — scenario edits") say
which.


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
   Transactions on Power Systems* 10(3) (1995) 1302–1313,
   doi:10.1109/59.466523.
8. A. Arif, Z. Wang, J. Wang, B. Mather, H. Bashualdo, D. Zhao, "Load
   modeling—A review," *IEEE Transactions on Smart Grid* 9(6) (2018)
   5986–5999.
9. A. Bokhari, A. Alkan, R. Dogan, M. Diaz-Aguiló, F. de León,
   D. Czarkowski, Z. Zabar, L. Birenbaum, A. Noel, R. E. Uosef, "Experimental
   determination of the ZIP coefficients for modern residential, commercial,
   and industrial loads," *IEEE Transactions on Power Delivery* 29(3) (2014)
   1372–1381, doi:10.1109/TPWRD.2013.2285096.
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
14. J. Zhu, M.-Y. Chow, F. Zhang, "Phase balancing using mixed-integer
    programming," *IEEE Transactions on Power Systems* 13(4) (1998) 1487–1492.
