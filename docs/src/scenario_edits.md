# [Scenario edits](@id scenario-edits)

This page is for you if you have a prepared case and want to study what
happens when one physical assumption changes: the substation voltage, the
load model, a load connection, the earthing, which phase each customer is
on, which transformer unit is installed, or how strong the grid behind the
source is. Each [`ScenarioEdit`](@ref) makes one such change on purpose and records
it in a manifest. After reading the page you can choose an edit, preview what
it will touch, apply it, and read the record it leaves.

Scenario edits differ from the [preparation operations](augmentation.md).
[`augment_case`](@ref) fills in study assumptions that are missing, and
[`fix_case`](@ref) repairs structure; a few of its opt-in passes, such as
promoting low-resistance grounding to ideal grounding, also change the
represented physics, but as simplifications. A scenario edit makes a change
that is the point of the study.

!!! note "Prerequisites"
    The executed example uses the feeder in
    `test/data/case_development/feeder.json`, which ships with the package,
    and needs JuMP and Ipopt. Each power flow solves in well under a second.

## Choosing an edit

Start from the question; the edits combine when a question needs more than one.

| Study question | Edit(s) |
|---|---|
| How much demand does a lower substation voltage save (CVR)? How much PV fits before voltages rise too far? | [`SourceVoltageEdit`](@ref), with [`LoadLawEdit`](@ref) for the load response |
| How sensitive is my result to the load model? | [`LoadLawEdit`](@ref) |
| How much depends on loads being phase-to-neutral rather than phase-to-phase? | [`DeltaLoadEdit`](@ref) |
| How do a neutral earthed only at the supply and a multiple-earthed neutral compare? | [`GroundingEdit`](@ref) |
| What spread of unbalance and neutral current do unknown customer phases cause? | [`ServicePhaseEdit`](@ref), swept over seeds |
| Which three-phase service lines supply one phase only, and what if they are single-phase? | [`ServicePhaseEdit`](@ref) with `assign = :loaded_phase` |
| Does my conclusion depend on which plausible transformer unit is installed? | [`TransformerSnapEdit`](@ref), with the lowest- and highest-impedance units |
| How much does the grid behind the source (its fault level) change voltages and unbalance? | [`SourceImpedanceEdit`](@ref) |
| What changes when the feeder is supplied through its distribution transformer rather than from a pinned busbar? | [`UpstreamSupplyEdit`](@ref) |
| Does my conclusion depend on which rating set the lines have (summer or winter, normal or emergency)? | [`ConductorSnapEdit`](@ref), one scenario per rating column |

The keywords, defaults and eligibility rules of every edit are listed together
in the [reference table](@ref scenario-edits-reference).

## The workflow: preview, inspect, apply, verify

Take the case-development feeder that ships with the package and ask a CVR
question: how much does the demand drop when the substation voltage is
lowered, and what happens to the lowest customer voltage? CVR only pays off if
loads draw less power at lower voltage, so the study needs a voltage-dependent
load law as well as the source change. The ZIP coefficients here are
illustrative; [literature presets](@ref "Literature presets") are listed
below.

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

## What every edit guarantees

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
  baseline, not the current value. Suppose a script applies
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

## Combining edits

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

## Source-voltage setpoints

[`SourceVoltageEdit`](@ref) changes `v_magnitude` of selected voltage sources:
`mode = :scale` multiplies the phase-terminal magnitudes by `factor`, and
`mode = :target` sets an explicit per-terminal vector in volts. Phase terminals are
identified by their resolved role (the case's terminal conventions), so neutral and
earth entries and every `v_angle` stay as they are. This is the substation-voltage
knob of conservation-voltage-reduction (CVR) and hosting-capacity studies
([ref. 1](@ref scenario-refs)). For a load on the source bus, a constant-impedance load's
power scales with the square of the factor, a constant-current load's linearly,
and a constant-power load does not respond; further down a feeder the load
terminal voltage, not the factor, is what counts. Compare the results with your study's service-voltage
range (for example ANSI C84.1 ranges A and B, or EN 50160's ±10 %); the edit
does not check or move voltage bounds.

The factor resembles the OpenDSS `Vsource` `pu` property, but it is relative to
the case's own baseline setpoint, not to the
[nominal voltage](@ref source-nominal-voltage). Voltage levels and per-unit bases
stay at the nominal, unless nothing in the case states it. Editing
one source in an AC island that has other sources raises
`W.SCENARIO.SOURCE_REFERENCE_CHANGED`; the other sources are not adjusted. A
source whose `time_series` scales `v_magnitude` is not supported yet.

## Source impedance and grid strength

A voltage source pins the voltages of its bus and supplies any current, so
that bus behaves as an infinite bus: no voltage drop, no unbalance and no
limit on short-circuit power. When the source sits on the busbar you study,
the busbar voltage is an input rather than a result.
[`SourceImpedanceEdit`](@ref) puts a Thevenin impedance behind the source. It
moves the source to a new internal bus and joins that bus to the original one
through a three-phase branch, so the original bus becomes a result of the
power flow.

Give the impedance as the three-phase short-circuit power at the bus, the
figure a network operator publishes for a substation, and the edit applies
the IEC 60909-0 network-feeder relation ``|Z_1| = c\,U^2/S''_k``
([ref. 10](@ref scenario-refs)). Here ``U`` is the line-to-line voltage, by
default √3 times the source's [nominal voltage](@ref source-nominal-voltage), and ``c`` is the voltage factor,
1 by default. The magnitude is split by `x_over_r`, which defaults to 10, the
standard's ``R = 0.1\,X`` for an unknown ratio. The zero-sequence impedance
is `z0_over_z1` times ``|Z_1|``. You can give `z1` and `z0` in ohms instead,
for example the `Z1`/`Z0` of an OpenDSS `Vsource`. The edit grounds the
original bus's neutral ideally, because the source held it at 0 V. Afterward
only the series impedance differs from the original case. The source's
bounds and cost stay on the source and now apply behind the impedance, which
`W.SCENARIO.SOURCE_BOUNDS_REFERRED` reports.

On the shipped feeder, a weaker grid lowers the busbar voltage and the
lowest customer voltage:

```@example scenario_strength
using BMOPFTools, JuMP, Ipopt
base = parse_bmopf(joinpath(pkgdir(BMOPFTools), "test", "data", "case_development", "feeder.json"))
quiet = optimizer_with_attributes(Ipopt.Optimizer, "print_level" => 0, "sb" => "yes")
function strength_point(net)
    res = solve_pf(net; optimizer = quiet)
    res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL") || return (NaN, NaN)
    v(b, t) = abs(complex(res["bus"][b][t]["vr"], res["bus"][b][t]["vi"]) -
                  complex(res["bus"][b]["n"]["vr"], res["bus"][b]["n"]["vi"]))
    (minimum(v("source", t) for t in ("1", "2", "3")),
     minimum(v(b, t) for b in ("source", "near", "joint", "far") for t in ("1", "2", "3")))
end
println(rpad("fault level", 14), rpad("busbar V_pn [V]", 17), "lowest V_pn [V]")
ideal = strength_point(base)
println(rpad("ideal", 14), rpad(round(ideal[1]; digits = 2), 17), round(ideal[2]; digits = 2))
rows = Dict{Float64,Any}()
for s_sc in (10e6, 2e6)
    net, _ = apply_scenario(base, SourceImpedanceEdit(s_sc = s_sc); name = "s_sc_$s_sc")
    rows[s_sc] = strength_point(net)
    println(rpad("$(s_sc / 1e6) MVA", 14), rpad(round(rows[s_sc][1]; digits = 2), 17),
            round(rows[s_sc][2]; digits = 2))
end
@assert ideal[1] ≈ 230.0                     # the ideal source pins the busbar
@assert rows[2e6][2] < rows[10e6][2] < ideal[2]   # a weaker grid, a lower minimum
```

The busbar voltage moves only once there is impedance behind it. A
short-circuit ratio or unbalance study needs that impedance too: the
grid-strength report of [`check_operability`](@ref) counts only impedance
that the case models. The edit does not model what lies between the
upstream grid and the bus, such as a distribution transformer and its tap;
[`UpstreamSupplyEdit`](@ref) does.

## Supplying a feeder through its transformer

Many low-voltage cases start at the secondary busbar of the distribution
transformer, with the voltage source pinned there; [`analyze`](@ref) reports
such a source as `I.PROV.SOURCE_AT_LV_BUSBAR`. The transformer is then
missing from the study. Its leakage drop is missing too, a few percent of
voltage at full load and a similar rise under reverse power flow, together
with its tap, its rating, its losses and the path it gives unbalanced
currents. [`UpstreamSupplyEdit`](@ref) moves the source up one voltage level
and supplies the old busbar through a new three-phase `delta_wye`
transformer. The transformer comes from the
[reference-unit library](@ref transformer-unit-reference) (`unit`, or
`region` with an optional `series` and minimum `s_rating`) or from nameplate
`parameters`, and its star point grounds the busbar neutral that the source
used to hold at 0 V.

By default the edit keeps the original case as its no-load limit, up to
the magnetizing current's drop across the leakage impedance. The source's
angles are advanced by 30° for a positive-sequence source, and set back by 30°
for a negative-sequence one, to compensate the delta–wye phase shift, and the
tap is calibrated so that the ideal no-load ratio returns the old setpoint
(its balanced mean, if the setpoint was unbalanced). The edit cannot return an
unbalanced setpoint: a delta winding does not return angles that are not
balanced, and the magnitudes are replaced by their mean. It therefore skips a
source that is far from balanced, in its angles (`source_angles_unbalanced`) or
in its magnitudes (`source_magnitudes_unbalanced`). For an accepted source,
`I.SCENARIO.SUPPLY_TAP_CALIBRATED` gives the no-load voltage of each phase;
with another `tap`, `I.SCENARIO.SUPPLY_SOURCE_UNBALANCED` does so when the
source is not balanced.
Under load, the busbar voltage is then a result of the transformer drop.
`tap = :free` makes the tap an OPF decision in the unit's range, and `s_sc`
adds the [`SourceImpedanceEdit`](@ref) impedance of the upstream grid.

```@example scenario_strength
function supply_point(net)
    res = solve_pf(net; optimizer = quiet)
    res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL") || return (NaN, NaN)
    v(b, t) = abs(complex(res["bus"][b][t]["vr"], res["bus"][b][t]["vi"]) -
                  complex(res["bus"][b]["n"]["vr"], res["bus"][b]["n"]["vi"]))
    (minimum(v("source", t) for t in ("1", "2", "3")),
     minimum(v(b, t) for b in ("source", "near", "joint", "far") for t in ("1", "2", "3")))
end
supplied, manifest = apply_scenario(base, UpstreamSupplyEdit(v_upstream = 10_000.0,
    region = "EU", series = "EU-548-T1"); name = "supplied")
choice = only(manifest.edit_selections[1]["choices"])
println("unit: ", choice["unit"], ", tap ", round(choice["tap"]; digits = 4))
println(rpad("case", 24), rpad("busbar V_pn [V]", 17), "lowest V_pn [V]")
for (label, net) in (("pinned busbar", base), ("through transformer", supplied))
    bb, low = supply_point(net)
    println(rpad(label, 24), rpad(round(bb; digits = 2), 17), round(low; digits = 2))
end
@assert supply_point(supplied)[2] < supply_point(base)[2]
```

The pinned case holds the busbar at 230 V. Through the transformer, the
busbar voltage falls with the load, and the lowest customer voltage falls
with it. Check `manifest.edit_findings` as well. `W.SCENARIO.SOURCE_BOUNDS_REFERRED`
says that the source's cost now prices power at 10 kV, transformer losses
included, and `W.SCENARIO.SUPPLY_UNIT_UNDERSIZED` flags a unit rated below
the summed nominal load. The edit chooses the smallest unit that carries the
nominal load; the installed unit may be larger.

The edit adds assumptions as well as physics. A reference unit is a plausible
unit of its region, not the installed one, and the upstream voltage is an
assumption too. When the busbar voltage is known from measurement, a pinned
source at that voltage can be the better boundary condition. The edit
records the clock number of a reference unit but does not reproduce it: with
the terminal maps it writes, the secondary lags by 30° for a source whose
angles are positive sequence in `terminal_map` order, and leads by 30° for a
negative-sequence one. This matters only when the upstream bus has other
sources.

The [upstream-supply tutorial](@ref tutorial-upstream-supply) compares the
pinned busbar with the supplied feeder on PV hosting capacity, unbalance,
transformer loading and fault level, and sweeps the tap against the MV voltage.

## Voltage-dependent load laws

[`LoadLawEdit`](@ref) assigns one of the engine's load laws to selected loads:
constant power, current or impedance, ZIP, or exponential
([refs. 2–3](@ref scenario-refs)). For sub-load ``k`` with coil voltage magnitude
``V`` and reference ``V_0 =`` `v_nom[k]`,

```math
P = p_\text{nom}\left(\alpha_Z \Big(\frac{V}{V_0}\Big)^2 + \alpha_I \frac{V}{V_0} + \alpha_P\right),
\qquad
P = p_\text{nom}\Big(\frac{V}{V_0}\Big)^{\gamma_P},
```

and likewise for ``Q`` with ``\beta`` or ``\gamma_Q``. The edit keeps `p_nom`
and `q_nom` as the power at the reference voltage, so each ZIP triple must
sum to one; individual coefficients may be negative, as measured fits often
are ([ref. 4](@ref scenario-refs)).

The reference voltage is where most load-model mistakes hide (PSK-000004), so
the edit resolves it explicitly, per sub-load, and records the source:

| `reference` | ``V_0`` |
|---|---|
| `:explicit` | `v_ref`, in the coil's own coordinate (phase-to-neutral for WYE coils, line-to-line for DELTA and phase-to-phase coils) |
| `:existing` | the load's current `v_nom` |
| `:connection_nominal` | the nominal bus voltage propagated from the [nominal voltages of the sources](@ref source-nominal-voltage) of the baseline; for a phase-to-phase coil, the pair voltage of the bus's nominal arrangement, computed as for voltage bounds: from a declared `va_nom`, else 2× on a recognized split-phase bus or ``\sqrt{3}``× on a three-phase bus (two undeclared terminals are ambiguous and the load is skipped) |

Because `:connection_nominal` uses the baseline, the law stays
anchored at the nominal voltage after a [`SourceVoltageEdit`](@ref), in either
order ([Combining edits](@ref "Combining edits")).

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

### Literature presets

[`load_law_presets`](@ref) lists ZIP laws transcribed from Bokhari et al.
(2014) ([ref. 4](@ref scenario-refs)), in three fit families:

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
  simulation ([ref. 2](@ref scenario-refs)).

The review by Arif et al. ([ref. 3](@ref scenario-refs)) collects appliance ZIP
coefficients from several studies in its Table I. Its first block repeats
Bokhari et al.'s actual-cut-off fits with further rounding, and some of its
other rows do not sum to one, which is why the presets come from the primary
source.

When cross-checking against OpenDSS, set `Vminpu=0` on the loads: OpenDSS load
models switch to constant impedance below `Vminpu` (0.95 by default), and
BMOPF's laws do not. BMOPF's ZIP corresponds to OpenDSS `model=8` (ZIPV) with
a zero cut-off voltage, and its exponential law to `model=4`.

## Delta-load scenarios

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
always disappears ([ref. 5](@ref scenario-refs)). The allocation decides what is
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

## Neutral-grounding scenarios

In four-wire networks the earthing arrangement shapes neutral voltages,
neutral and earth currents, losses and therefore OPF results
([refs. 6–7](@ref scenario-refs)). Many feeders' earthing is only partly known, so
comparing arrangements is a common study. Three arrangements of the neutral
recur:

- **Earthed at the supply only.** The supply transformer's neutral is the
  only earthed point of the neutral. TT and TN-S systems have this in common.
- **Multiple earthed.** The neutral is also earthed downstream, for example
  at customer installations, as in the *multiple earthed neutral* (MEN)
  system of Australia and New Zealand (AS/NZS 3000). The many earth paths
  hold the neutral close to earth potential.
- **Isolated.** No earth path at all. This is outside what an edit can add.

These describe where the neutral is earthed, not the protective-earthing
system (TN-S, TN-C-S, TT or IT, defined in IEC 60364-1). That depends on how
the exposed conductive parts of installations are earthed, which the data
model does not represent, so it cannot tell TT from TN-S (PSK-000002).

[`GroundingEdit`](@ref) adds earth connections to bus neutrals so that such
arrangements can be compared on the same feeder:

```julia
tt,  _ = apply_scenario(net, GroundingEdit(template = :transformer_secondaries, impedance = 5.0))
men, _ = apply_scenario(net, GroundingEdit(template = :load_buses, impedance = 10.0,
    assumptions = ["MEN earthing at every customer point, 10 Ω electrode"]))
```

The result named `tt` has a neutral earth added at the supply transformer, and
would represent a TN-S system equally well; `men` has one added at every
customer point. Earths already in the case stay in both.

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

## Single-phase service scenarios

Which phase each single-phase customer is connected to drives unbalance,
neutral current and hosting capacity in low-voltage networks, and real
allocations are often unknown. Probabilistic LV impact studies sample, for
example, which houses adopt low-carbon technologies and their profiles, while
keeping each house's phase connection fixed ([ref. 8](@ref scenario-refs)).
Sampling the phase connection itself is a further study assumption, which
this edit makes reproducible. [`ServicePhaseEdit`](@ref) changes the
phase allocation of radial end services: lines whose far bus has no other
branch and no source.

- `operation = :rephase` moves a single-phase service (one phase conductor and
  a neutral) to another phase of its parent bus. Only the parent-side terminal
  of the phase conductor changes; the leaf bus keeps its own labels.
- `operation = :collapse` turns a multi-phase service into a single-phase one.
  The line keeps the chosen phase conductor and the neutral, and a WYE load at
  the leaf carries the sum of its phase powers. The line's impedance becomes
  the principal 2 × 2 submatrix of the kept conductors, in a cloned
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
| `:balance_greedy` | the largest demand first, each onto the phase with the least demand assigned so far in its galvanic island, a simple greedy heuristic. It balances only the moved demand, not the existing loading, and need not give the most even split; optimal phase balancing is a separate optimization problem ([ref. 9](@ref scenario-refs)). |
| `:seeded_uniform` | a uniform draw per service from a SHA-256 hash of `seed` and the line id. A seed gives the same allocation on every Julia version and platform. |
| `:loaded_phase` | for `:collapse`, the one phase that the equipment at the leaf bus uses ([below](#Aligning-services-with-their-customers)). |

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

### Aligning services with their customers

[`analyze`](@ref) raises `I.PROV.SERVICE_PHASE_MISMATCH` when three-phase service
lines supply equipment on one phase only. If you decide that the lines are wrong and
the customers right, collapse those services onto the phase in use:

```julia
net2, manifest = apply_scenario(net, ServicePhaseEdit(line_ids = :all,
                                    operation = :collapse, assign = :loaded_phase))
```

With `:loaded_phase`, `:all` means the services that the Finding reports as having one
phase in use. No load changes phase. The removed conductors carry no load
current, so without line shunt admittance the voltages of the kept conductors do not
change; a test compares the two power flows. The edit therefore corrects which conductors the case has,
and with them the bounds and variables of an OPF, but not the impedance of the kept
ones: if the real service is another cable, assign its linecode yourself.

If instead the customers are three-phase and were recorded on one phase, correct the
load records. The case does not say which of the two is wrong. A service drawn as several
lines of one linecode is skipped as `service_in_segments`; run
[`simplify_network`](@ref) first. Where the linecode changes on the way, only the line
at the customer is taken as the service and the lines before it keep all their
phases. A service without a neutral conductor is reported by the Finding but
cannot be collapsed (`no_neutral_conductor`).

## Transformer reference-unit scenarios

A case built from a utility's GIS often gives a transformer's rating and
voltages but not its impedance or losses. [`augment_case`](@ref) can fill the
gaps from a [reference unit](@ref transformer-unit-reference) of the region
([how-to](@ref howto-transformer-units)), but several units of one region may
fit the same nameplate: the EU Tier 1 and Tier 2 classes, or pole- and
pad-mounted North American units. [`TransformerSnapEdit`](@ref) replaces the
data of selected transformers with one chosen unit, so a sweep can test
whether a result depends on that choice.

- `pick = :lowest_uk` and `pick = :highest_uk` choose, among the units of
  `region` that are compatible with each transformer (subtype, frequency,
  voltages within `voltage_rtol`, and the rating), the one with the smallest
  or largest impedance ``u_k``. Equal impedances are ordered by load loss.
- `pick = :match` takes the unit that [`match_transformer_unit`](@ref) returns;
  a transformer it finds ambiguous is skipped under a rule.
- `unit` names the unit, for all selected transformers or per transformer.

The edit always replaces: every field in `fields` (by default `"leakage"`
and `"no_load"`; `"taps"` makes the tap an OPF decision) takes the unit's
value, and fields the unit set supersedes, such as a lumped `r_series`, are
removed; an explicit `no_load_shunt` is replaced only when the unit states
both its no-load loss and its no-load current. The old values stay in the
manifest. A transformer on which the chosen unit would change nothing is
skipped (`unit_states_no_values`), so an unchanged case is never mistaken for
an insensitive one.

```julia
using JuMP, Ipopt
low  = CaseScenario(name = "lowest uk",
                    edits = [TransformerSnapEdit(region = "EU", pick = :lowest_uk)])
high = CaseScenario(name = "highest uk",
                    edits = [TransformerSnapEdit(region = "EU", pick = :highest_uk)])
rows = run_case_sweep(net, [low, high]; solve = n -> solve_pf(n; optimizer = Ipopt.Optimizer))
[r["manifest"]["edit_selections"][1]["choices"] for r in rows]
```

Each choice (the transformer as `"<subtype>/<id>"`, the unit, its ``u_k`` and
whether its per-unit values were moved to another rating) is in the
selection's `"choices"`, and the edited case records it under
`meta.provenance.transformer_snap`. The two picks bound the impedance and, at
equal impedance, the load loss among the candidates. They do not bound every
quantity derived from them: at a low power factor the voltage drop follows
the reactance, which is smaller in a unit with a larger resistance at the same
``u_k``. A spread between the two rows is the spread over the library's units
of the region, not over the units installed in the field.

## Standard-conductor rating scenarios

A conductor's ampacity is not one number: a rating table gives one per season,
time of day, wind assumption or design temperature, and utilities publish
different tables for the same conductor. [`ConductorSnapEdit`](@ref) writes
the rating of one table column as the `i_max` of every linecode (or
`wire_data` entry) whose name identifies a
[standard conductor](@ref conductor-type-reference), so a sweep can show
whether a thermal conclusion depends on the rating set.

- With `region`, each element's conductor is the one its name identifies
  ([`match_conductor_type`](@ref)); an element whose name identifies none, or
  whose resistance contradicts its name, is skipped under `ids = :all`.
- `conductor` names the conductor instead, for all selected elements or per
  element.
- `rating = (table, column)` picks the rating; [`conductor_ratings`](@ref)
  lists a conductor's tables and columns with their stated conditions.

The edit always replaces, so a sweep over columns compares like with like.
A conductor whose resistance lies outside the named conductor's band, usually
a reduced neutral, keeps its own `i_max` entry; a linecode that has none for it
is skipped (`mixed_conductors`). A line's own `i_max` overrides its linecode's
in the OPF, so `W.SCENARIO.LINE_RATING_OVERRIDES` lists the lines the sweep does
not affect.
With `kind = "wire_data"` and `fields = ["impedance"]` the edit also writes a
wire's resistance and geometry. Those values reach a linecode only when
[`compile_linecodes!`](@ref) recompiles it (`force = true`).

```julia
summer = CaseScenario(name = "summer",
    edits = [ConductorSnapEdit(region = "GB-NGED",
                               rating = ("nged_sd8a3", "pre_fault_summer_50C"))])
winter = CaseScenario(name = "winter",
    edits = [ConductorSnapEdit(region = "GB-NGED",
                               rating = ("nged_sd8a3", "pre_fault_winter_50C"))])
rows = run_case_sweep(net, [summer, winter]; solve = n -> solve_opf(n; optimizer = Ipopt.Optimizer))
```

The edited case records each element's conductor, the table, the column, its
stated conditions and their basis under `meta.provenance.conductor_snap`.
A published rating describes the named conductor under the table's
conditions; it is not a rating of the installed line, whose sag clearances,
joints and terminations may limit it further.

## [References](@id scenario-refs)

Numbered citations on this page refer to this list.

1. Z. Wang, J. Wang, "Review on implementation and assessment of conservation
   voltage reduction," *IEEE Transactions on Power Systems* 29(3) (2014)
   1306–1315.
2. IEEE Task Force on Load Representation for Dynamic Performance, "Standard
   load models for power flow and dynamic performance simulation," *IEEE
   Transactions on Power Systems* 10(3) (1995) 1302–1313,
   doi:10.1109/59.466523.
3. A. Arif, Z. Wang, J. Wang, B. Mather, H. Bashualdo, D. Zhao, "Load
   modeling—A review," *IEEE Transactions on Smart Grid* 9(6) (2018)
   5986–5999.
4. A. Bokhari, A. Alkan, R. Dogan, M. Diaz-Aguiló, F. de León,
   D. Czarkowski, Z. Zabar, L. Birenbaum, A. Noel, R. E. Uosef, "Experimental
   determination of the ZIP coefficients for modern residential, commercial,
   and industrial loads," *IEEE Transactions on Power Delivery* 29(3) (2014)
   1372–1381, doi:10.1109/TPWRD.2013.2285096.
5. W. H. Kersting, *Distribution System Modeling and Analysis*, 4th ed., CRC
   Press, 2017 (wye and delta load models, sequence components).
6. R. M. Ciric, A. P. Feltrin, L. F. Ochoa, "Power flow in four-wire
   distribution networks—general approach," *IEEE Transactions on Power
   Systems* 18(4) (2003) 1283–1290.
7. S. Claeys, F. Geth, G. Deconinck, "Optimal power flow in four-wire
   distribution networks: Formulation and benchmarking," *Electric Power
   Systems Research* 213 (2022) 108522.
8. A. Navarro-Espinosa, L. F. Ochoa, "Probabilistic impact assessment of low
   carbon technologies in LV distribution systems," *IEEE Transactions on
   Power Systems* 31(3) (2016) 2192–2203.
9. J. Zhu, M.-Y. Chow, F. Zhang, "Phase balancing using mixed-integer
   programming," *IEEE Transactions on Power Systems* 13(4) (1998) 1487–1492.
10. IEC 60909-0:2016, *Short-circuit currents in three-phase a.c. systems —
    Part 0: Calculation of currents*, §6.2 (network feeders).
