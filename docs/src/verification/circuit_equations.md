# Circuit equations and external comparisons

This page is for readers who want to check that the network physics is
implemented as intended, and for developers who want to reuse the comparison
decks. It holds the evidence: node voltages compared with OpenDSS on small fixtures that each
isolate one modeling concern, primitive and system admittance matrices
compared term by term, and the conventions the comparison aligns. How these
comparisons were designed, and what agreement can and cannot show, is on
[Verification design](design.md); which component each fixture covers is in
the [evidence matrix](@ref validation-matrix).

Source: [`test/powerflow_comparison_tests.jl`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/test/powerflow_comparison_tests.jl)
and the OpenDSS fixtures in
[`test/data/pf_comparison/`](https://github.com/frederikgeth/BMOPFTools.jl/tree/main/test/data/pf_comparison).


The current inventory is generated from the checked-out sources:

```@example validation_inventory
using BMOPFTools
root = pkgdir(BMOPFTools)
test_source = read(joinpath(root, "test", "powerflow_comparison_tests.jl"), String)
n_testsets = length(collect(eachmatch(r"@testset\b", test_source)))
case_dir = joinpath(root, "test", "data", "pf_comparison")
n_dss_cases = count(f -> endswith(lowercase(f), ".dss"), readdir(case_dir))
(testsets_in_file = n_testsets, dss_fixtures = n_dss_cases)
```

This is an implementation inventory, not a count of statistically independent
experiments: nested testsets and multiple operating points can exercise the same
fixture.

## The method: two ways to solve the power flow

The comparisons reach a BMOPF power-flow solution by two routes, and both are
used:

- [`solve_pf`](@ref), a determined power flow: Kirchhoff's current law holds
  exactly, there is no objective, and the operating limits are removed with
  two kinds of exception. A transformer that declares a nameplate `s_rating`
  keeps its per-coil apparent-power cap, so an overloaded unit can make the
  power flow infeasible; and supported controller equations stay in force
  (the Volt-var reactive-power equality and the Volt-watt active-power cap).
  A limit-free OpenDSS solve is comparable only where neither binds.
- [`solve_feasibility_opf`](../opf.md#Feasibility-relaxation), which relaxes
  Kirchhoff's current law with an **elastic slack current** at every bus
  terminal that is not perfectly grounded, ungrounded source-bus phases
  included. It keeps every other hard constraint of
  [`solve_opf`](@ref): voltage bounds, angle limits and device limits. Its
  objective is the sum of the squared slack currents in A², plus a
  documented tie-break term for the degenerate Yd/Dy transformer
  parametrization. The result reports `total_slack_magnitude_A`, the
  Euclidean norm of the slack currents. A converged solution with that norm
  near zero is a point at which the implemented equations hold with the
  hard constraints satisfied; it does not by itself show that the residuals
  of those equations, recomputed independently, are small. The comparison
  decks carry no operating limits, so the hard constraints are inactive
  there.

```julia
res     = solve_feasibility_opf(net; optimizer = Ipopt.Optimizer)
slack_A = res["total_slack_magnitude_A"]
@test slack_A < 1e-3          # amperes: the network balances with no injected slack
```

A third route, [projecting an OPF dispatch onto a power
flow](../solution_projection.md), pins the decisions of an optimal solution and
re-solves with `solve_pf`; it checks a solution rather than the component
models.

The same network is then solved in OpenDSS through OpenDSSDirect.jl, and the
complex node voltages are compared one-to-one. OpenDSS is solved live at test
time, so there are no stored reference voltages; the version-controlled `.dss` files
define the baseline for a given repository revision (see [Voltage sources: realization](../spec/source.md#Realisation)
for how the source/slack convention is matched).

On the BMOPF side the optimizer is Ipopt at its defaults (`tol = 1e-8`,
`max_iter = 3000`, the MUMPS linear solver), with output silenced. The one
change is in the feasibility variant, which sets `acceptable_iter = 0`, so
Ipopt cannot stop early at an "acceptable" iterate and report
`ALMOST_LOCALLY_SOLVED`, and `acceptable_tol = 1e-8`. That
removes one early exit, not every one: on a square problem Ipopt also stops
at `Feasible_Point_Found` once the constraint violation is below
`constr_viol_tol` (default `1e-4`), and Ipopt.jl reports that as
`LOCALLY_SOLVED`. The feasibility formulation is not square, because of its
slack variables, but a determined power flow is, and in per unit Ipopt's
default admits 1e-4 pu, 100 W at a 1 MVA base. `solve_pf`
therefore sets `constr_viol_tol = 1e-8` by default when `per_unit = true`
(in per-unit coordinates, so 0.01 W at 1 MVA and proportionally more at a
larger base);
`solve_opf` keeps Ipopt's default, so a square or fully pinned OPF should be
solved in SI or with an explicit tight `constr_viol_tol` (the specification
tests use `SOLVER_TIGHT`) wherever its residual matters. A solver status or tolerance setting is
therefore not by itself a bound on the error of the solution; the slack norm
and the voltage and loss assertions below are the observed checks. A residual difference can reflect an
implementation/model mismatch or incomplete convergence; the comparison helper
therefore refuses any OpenDSS solve that did not converge, including every
re-solve at another load level, source angle or tap, and it requires the
inverter-control loop to settle before its iteration limit. It also fails when
the BMOPF result lacks a node that OpenDSS reports, unless the test names that
node as one the network does not model, so a lost terminal cannot pass
unnoticed. Only the earth reference, node `0`, is excluded, by its name: a
neutral that OpenDSS holds at zero volts is compared like any other node, in
volts against the absolute tolerance.

The node-name mapping bridges the two conventions:

| OpenDSS node | BMOPF terminal |
|---|---|
| `bus.1` / `bus.2` / `bus.3` | `1` / `2` / `3` (phases) |
| `bus.4` | `n` (neutral) |
| `bus.0` | earth reference — skipped |

## Aligning the OpenDSS reference with the BMOPF model

The `.dss` cases deliberately depart from a default OpenDSS run. The point of
every deviation is the same: make OpenDSS evaluate the *same intended
mathematical model* that BMOPF solves. This removes known defaults and fallbacks
as confounds; a remaining mismatch must still be triaged among implementation
differences, conversion differences, and incomplete convergence.

| Setting (in every case `.dss`) | OpenDSS default | Why we override it |
|---|---|---|
| `New Circuit … model=ideal` | source has an internal (Thévenin) impedance from `MVAsc1`/`MVAsc3` | BMOPF fixes the source-bus voltage directly (the [current-slack convention](../opf.md)). A non-ideal source would sag under load, so the source bus itself would disagree on every case. |
| `Load`/`PVSystem … Vminpu=0 Vmaxpu=2` (and `Vcutoff=0` for ZIP/exponential) | ≈ `Vminpu=0.95`, `Vmaxpu=1.05` | Outside that band OpenDSS silently switches a constant-power load to constant-impedance — a convergence aid BMOPF has no equivalent for. |
| `Set Tolerance=1e-8` | `1e-4` (per-unit voltage-change convergence) | At the default, OpenDSS permits a voltage-change stopping threshold of ≈ `1e-4` pu — about `1.1 V` on an 11 kV base and comparable to the voltage-comparison `atol`. |
| `Set MaxIterations=100` | `15` | Headroom so the tighter tolerance is actually reached rather than silently capping out. |
| `Set DefaultBaseFreq=50` | `60` (or whatever a Windows GUI session persisted to the registry/environment) | Line and transformer reactances are interpreted *at the base frequency*, so an ambient default silently rescales every `X`. |

More on these settings:

- `New Circuit … model=ideal`: `model=ideal` reduces the internal impedance to
  a very small value rather than to zero: on the 0.415 kV `pf_3ph_line` deck
  about 1.7 µΩ of reactance per phase, read from the source's primitive
  admittance. The resulting source-bus sag is far below the comparison
  tolerance.
- `Load`/`PVSystem … Vminpu=0 Vmaxpu=2` (and `Vcutoff=0` for ZIP/exponential):
  Widening the band keeps `model=1` strictly constant-P/Q (and the
  ZIP/exponential models on their true curve) across the whole voltage sweep.
- `Set Tolerance=1e-8`: Tightening to `1e-8` reduces this convergence confound;
  the resulting voltage/residual assertions, not the setting alone, measure
  agreement.
- `Set DefaultBaseFreq=50`: BMOPF impedances are given in ohms, not at a
  frequency; the decks pin 50 Hz explicitly (also the frequency that
  [`to_pmd`](@ref) assumes for a case that states none) so OpenDSS interprets
  the reactances the same way. The absolute value matters less than locking it
  unambiguously: with the solve frequency tracking the base frequency, the
  ohmic reactances are used as written either way — but the lock removes the
  dependency on the host's configuration so the cases are portable and
  reproducible.

Two further points on what we deliberately do **not** touch, so the "match the
math, don't tune the answer" claim stays honest:

- **Regulators are fixed-tap transformers**, not `RegControl` objects: the tap
  (`tap=1.05`, …) is baked into the winding, so there is no automatic tap-changing
  control loop to disable and the comparison is at a known, deterministic tap.
  `VoltageBases`/`CalcVoltageBases` (reporting only) and the solution `Algorithm`
  (left at the default `Normal`) are likewise untouched — neither changes the
  physics.
- **The open-delta regulator fixture (`pf_open_delta_reg`) does not produce a
  converged OpenDSS reference** (it stops at the iteration limit, because the
  deck leaves out the phase that the two units share; with that wire it
  converges), so it is not compared with OpenDSS: its test checks the regulated line-to-line voltages
  against the taps only. The comparison helper refuses any non-converged OpenDSS
  solve. The converged open-delta decks in `test/data/opf_review_oracles/` carry
  the cross-engine check for this subtype.

## Tolerances and their rationale

The voltage comparison (`_cmp_volts`) uses the named tolerances
`ORACLE_PF_ATOL_V = 0.01 V` and `ORACLE_PF_RTOL = 2e-4`. They were set from a
measurement of every node of every OpenDSS comparison:

| Quantity | Largest observed error | Allowed | Margin |
|---|---:|---:|---:|
| Node below 300 V | 3.3 mV (single-phase transformer LV) | 0.01 V, or 0.048 V on a 240 V node | 3 |
| Relative, all nodes | 6.5e-5 (n-winding HV) | 2e-4 | 3 |
| Line and load decks | under 1 mV on phase nodes | as above | — |
| No-load-to-load magnitude change, transformer decks | well under 1 % of the change | 1 % of the change | — |
| Step-voltage regulator primitive admittance, taps 0.95–1.10 (`ORACLE_YPRIM_REGULATOR_RTOL`) | 1.4e-8 relative | 1e-6 relative | 70 |

`isapprox` passes a node when `|ΔV| ≤ max(atol, rtol·max(|V_ref|, |V|))`, so
the relative part binds on any node above 50 V and the absolute part, in
volts, below it: on the neutrals and other near-zero nodes. On the 233 V LV
nodes of the Dy deck the allowed error is about 0.8 % of the 6 V by which the
magnitude falls from no load to load. Because a node tolerance holds that
change only as tightly as the relative tolerance on the whole node voltage,
the transformer decks also compare the change itself, the no-load minus the
loaded voltage magnitude, against OpenDSS within 1 %. This is a difference of
magnitudes at two operating points, not the complex voltage across the series
impedance.

The single-phase step-voltage regulator meets the same tolerances, and its
primitive admittance is compared with OpenDSS's at taps 0.95, 1.0, 1.05 and
1.10. The comparison separates two conventions for the leakage. Referring the
regulated winding's impedance by $n_\text{eff}^2 = 1/a^2$ with its ohms held
fixed agrees with OpenDSS at tap 1.0 only: the primitives differ by 3.7 %,
3.4 % and 6.4 % at the other taps, and at tap 1.05 the regulated magnitude
falls 3.8 % less under load than OpenDSS's. OpenDSS holds a winding's per-unit leakage constant on its tapped
voltage base, and its equivalent of the regulator is tapped on the regulated
winding, so the source-referred impedance $Z_\text{from} + Z_\text{to}$ does not
change with the tap. The package adopts that convention for parity with
OpenDSS; a physical regulator's impedance varies slightly with the tap. With
it the primitives agree within 1.4e-8 at every tap, for Type B and for Type A
(the equivalent tapped at $1/a$), and the no-load-to-load change
within 1.0e-4 of the change. The evidence is agreement with OpenDSS's two-winding equivalent of a regulator, tapped on its regulated winding; it says nothing about OpenDSS's physical series/common-winding representation. The open-delta regulator shares the
regulating-winding equations, and its primitive (the two OpenDSS units summed)
agrees at four tap pairs, unequal pairs included; its comparison uses
the defaults, with a largest error of 15 mV on a 2.5 kV node.

Every other OpenDSS node-voltage comparison uses the defaults, the
center-tap, combined, `from_dss` transformer, four-winding, tap-optimization,
droop and unequal-kVA decks included; the measurements are recorded with the
constants in `test/tolerances.jl`. The three-phase PV droop decks bond both
neutrals solidly to earth, as the BMOPF network holds them at 0 V; the droop
cases agree within 7.0e-5 relative.

A tolerance states what the comparison accepts. Whether it would reject a
particular wrong model, such as a reversed vector-group rotation or the
impedance on the wrong side, is a separate question; the primitive-admittance
gates below address it.

**Two fixture mismatches would raise the floor.** Each is a difference
between the two circuits, not between the two solvers, and each leaves a
residual that tolerances of 0.3 V and 1e-3 would hide: 0.03–0.09 V on neutral
nodes and 7e-4 relative on transformer LV nodes.

- A four-wire deck that earths the source-bus neutral through a 1 mΩ reactor
  differs from a BMOPF voltage source, which
  [fixes its bus neutral at 0 V](../spec/source.md): OpenDSS reports the
  voltage across the reactor (0.047 V on `pf_3ph_line`). The decks earth that
  neutral solidly.
- A hand-built transformer network that computes the no-load branch on the HV
  base, while the engine reads it on the winding-2 base, has a magnetizing
  branch about 2,100 times too small. At no load BMOPF then sits exactly at
  nominal while OpenDSS shows the magnetizing current's drop. The networks
  carry the branch their decks declare.

Agreement between per-unit and SI solves (to ~1e-8 V) shows that variable
scaling does not limit the comparison; on its own it cannot find either
mismatch.

Two further checks back up the voltage match: the feasibility slack norm
(`< 1e-3 A`), and total transformer losses, copper and core, against OpenDSS
(`rtol = 1e-3`; observed 2e-4).

## What the cases isolate

Each `.dss` file is a minimal 2-bus-style fixture that isolates one modeling
concern, so a failure points straight at the responsible component:

| Case file | Isolates |
|---|---|
| `pf_1ph_line`, `pf_3ph_line` | single- and three-phase line series impedance, unbalanced 4-wire loads |
| `pf_1ph_freeneutral`, `pf_1ph_impedanceneutral`, `pf_1ph_perfectneutral` | neutral grounding: floating, grounding-reactor (Z = 0.2 Ω), and perfectly grounded |
| `pf_zip_1ph`, `pf_zip_3ph`, `pf_zip_delta`, `pf_exp_1ph`, `pf_delta_load` | voltage-dependent load models — ZIP (distinct P/Q fractions), exponential (γ), and delta (line-to-line) connection |
| `pf_1ph_xfmr`, `pf_yd_xfmr`, `pf_dy_xfmr` | transformer windings/vector groups: YY, Yd, Dy (the split-phase decks are listed below; `pf_center_tap_xfmr` is used by the round-trip harness only) |
| `pf_dy_xfmr_rneut`, `pf_dy_xfmr_tap` | a Dy unit whose **only earth path is its internal neutral impedance** (`rneut`/`xneut` → `r_neutral_to`/`x_neutral_to`, 2 + j1 Ω, with no external grounding reactor), and a Dy unit at a **fixed off-nominal tap** (`taps=` → `tap`) |
| `pf_3wdg_unequal_kva` | a three-winding unit with **unequal winding ratings**, which separates two readings of the per-winding `%R` base (winding 1's rating in OpenDSS, each winding's own rating otherwise) |
| `pf_combined_3ph_split` | **source-bus angle offset**: one MV source feeding a 3-phase Dy *and* a split-phase center-tap transformer, solved both at the baseline angle and at a non-zero (+17°) source angle (see [Source-angle convention](#Source-angle-convention) below) |
| `pf_3wdg_nwinding`, `pf_3wdg_nwinding_unbalanced`, `pf_4wdg_nwinding` | **general n-winding** transformer (all-wye), 3- and 4-winding, against OpenDSS's own multi-winding solve — exact ZB leakage (all pairwise reactances, no star approximation), balanced and unbalanced loading, SI and per-unit |
| `pf_3wdg_dyn`, `pf_3wdg_dyn_unbalanced`, `pf_4wdg_dyyn`, `pf_3wdg_dyn_zgnd` | **n-winding with a DELTA winding** (`Dyn`/`Dyyn`, delta primary): winding count (3/4), neutral grounding (solid vs 0.5 Ω-shunt MV neutral), unbalanced loading, the `solve_pf`/feasibility-OPF paths, and per-unit |
| `pf_center_tap_loaded`, `pf_center_tap_balanced_heavy`, `pf_center_tap_240`, `pf_center_tap_singleleg_pn`, `pf_center_tap_oneleg_extreme` | split-phase **coupled-coil** model under load — leg symmetry on a balanced heavy load, a 240 V phase-to-phase load, a single leg-to-neutral load, and an extreme one-leg load (see [Split-phase transformer depth](#Split-phase-transformer-depth)) |
| `pf_autotransformer` | a single-phase step-voltage regulator (Type B autotransformer) at a fixed tap |
| `pf_open_delta_reg` | an open-delta (ABBC) regulator bank. **Not an OpenDSS reference**: OpenDSS does not converge on this deck, so its test checks the regulated line-to-line voltages against the taps only (see the note above). The open-delta decks marked † carry the comparison with OpenDSS |
| `pf_mesh_unequal_ratio` † | a low-voltage **mesh closed across two transformers of unequal ratio**: the circulating current driven by the ratio mismatch, in SI and per-unit — the oracle for one voltage base per galvanic zone |
| `pf_4w_two_section` † | **neutral phasors along a two-section four-wire feeder** with single-phase loads on different phases: the neutral voltage rotates by tens of degrees between the two ends of a section while the phases barely move, so a line angle window must leave the solution unchanged |
| `pf_delta_gen_1ph` † | a **two-terminal line-to-line generator** (`DELTA`, one coil), against OpenDSS's single-phase `Generator` across two phases; also the reference coil current for the test that its two per-conductor ratings act as one limit, whichever terminal the tighter one is listed against |
| `pf_open_delta_neutral`, `pf_open_delta_neutral_jumper` † | an **open-delta regulator bank on a four-wire feeder whose downstream neutral is not earthed**. The bank does not connect its neutral terminals; the neutral is carried past it by an explicit jumper, ideal in the first deck and 0.5 Ω in the second |
| `lone_regulator`, `regulator_bank` ‡ | regulators whose **neutral bond is redundant**: one unit earthed on both sides, read with `from_dss` and compared in voltages, winding currents and the current from each side's earth, and two units that share a neutral earthed at the source only |
| `pf_cable_charging` † | **line capacitance**: an 11 kV, 15 km three-wire cable with a full nodal capacitance matrix, compared with OpenDSS in SI and per unit, in node voltages and in the source's active and reactive power per phase |
| `pf_cap_wye`, `pf_cap_delta` | fixed shunt **capacitor banks** (wye / delta) as a constant susceptance `B = q_rated/v_nom²`, compared with OpenDSS's own `Capacitor` solve in both SI and per-unit, and cross-checked against the equivalent `shunt` object |
| `pf_pv_1ph`, `pf_pv_4leg` | IBR current injection at a pinned dispatch — single-phase and FOUR_LEG |

More on these decks:

- `pf_dy_xfmr_rneut`, `pf_dy_xfmr_tap`: The first is also the oracle for the
  profiler: OpenDSS solves it, so `analyze` must not report its low-voltage
  island as unreferenced.
- `pf_3wdg_unequal_kva`: The importer follows OpenDSS: the imported primitive
  admittance agrees with the OpenDSS one to 1e-6 relative, and the node
  voltages within 0.7 mV, at the default tolerances; the other reading fails
  both comparisons (`test/powerio_numerical_tests.jl`, record
  [`unequal-kva-winding-base`](@ref record-unequal-kva-winding-base)).
- `pf_3wdg_dyn`, `pf_3wdg_dyn_unbalanced`, `pf_4wdg_dyyn`, `pf_3wdg_dyn_zgnd`:
  The delta coil is line-to-line (`delta_roll = -1` matches OpenDSS's 30°
  rotation; `r_winding`/`x_sc` on the delta coil base `n_ph·V_LL²/S`).
- `pf_mesh_unequal_ratio` †: `pf_autotransformer` is re-used the same way with
  a regulator nameplate voltage pair, which must not rescale the per-unit
  model.
- `pf_open_delta_neutral`, `pf_open_delta_neutral_jumper` †: The second is the
  oracle against an implicit neutral bond, which would short the jumper and
  report no neutral rise.
- `pf_cable_charging` †: The same network without its shunts misses OpenDSS by
  more than ten times the voltage tolerance and by more than 10 kvar per phase,
  so the deck does test the π-model shunts. Six `pf_comparison` decks also
  carry line capacitance, but too little to move any voltage beyond the
  tolerance.

† These decks live in
[`test/data/opf_review_oracles/`](https://github.com/frederikgeth/BMOPFTools.jl/tree/main/test/data/opf_review_oracles)
and are exercised by `test/opf_review_opendss_tests.jl`. They are kept apart from
`pf_comparison/` because that folder is also swept by the `from_dss` round-trip
harness, and so they are not counted in the generated inventory above.

‡ In
[`test/data/regulator_bonds/`](https://github.com/frederikgeth/BMOPFTools.jl/tree/main/test/data/regulator_bonds),
exercised by `test/regulator_bond_tests.jl`, for the same reasons.

The reason these cases use an external oracle, and the order of preference
for new tests, is set out in [Verification design](design.md#Prefer-an-independent-oracle).

The same decks hold the **profiler** to account. Every deck in
`pf_comparison/` (and the SWER feeder) is a case OpenDSS accepts, so `analyze` must
report no error on them and a bounded number of warnings: the noise-budget test
in `test/profiler_consolidation_tests.jl`. The profiler's
own system-type verdicts (voltage levels, high-leg banks, which island is
referenced) are checked against `solve_pf` on the JSON fixtures in
[`test/data/profiler_systems/`](https://github.com/frederikgeth/BMOPFTools.jl/tree/main/test/data/profiler_systems),
and its reading of inverter constraints against an independent linear program
(`test/ibr_rules_tests.jl`), because a single solve that returns zero current
shows zero is feasible, not that it is forced.

Single-phase, `FOUR_LEG` per-phase, and `FOUR_LEG` `AVERAGE`-reference **smart-IBR
droop** are also compared with OpenDSS `InvControl` (deadband, slope,
and saturation regimes) in `test/powerflow_comparison_tests.jl`.

**Each case must produce a meaningful voltage difference between its buses.** If
every terminal sat at about 1 pu there would be nothing for a model error to
perturb and agreement would be trivial, so each fixture is loaded to create a
real change. The loading of each kind of deck is given under [Build each
fixture against a named wrong answer](design.md#Build-each-fixture-against-a-named-wrong-answer);
the multi-winding transformer decks are the lightly loaded exception. The
autotransformer is loaded to about 82 % of its rating for this reason: at light
load it would exercise only the fixed tap, not the series impedance. A
load-scaling sweep solves `pf_3ph_line` at ×0.5, ×1.0 and ×1.5, and asserts
at each point that every node agrees with OpenDSS within the default
tolerances and that the most heavily loaded phase sags further than at the
previous point. According to the test's own notes, phase 3 then sits 5.0 %,
11.0 % and 19.4 % below nominal.

The sweep stops at ×1.5 by choice: OpenDSS stops converging on this deck
between ×1.6 and ×1.7. A solver failing to converge is not evidence of the
loadability limit, so where that limit lies on this deck is not established.
On a simple fold, two power-flow solutions exist below the limit loading, a
high-voltage and a low-voltage one; they merge at the limit, and beyond it
there is none.

## Source-angle convention

Every other fixture pins the slack reference at `New Circuit … angle=0`, so a
mistake in the source-angle convention would never surface: BMOPF's
`voltage_source.v_angle` is in radians, OpenDSS's `angle` in degrees. The
`pf_combined_3ph_split` case closes that gap. It is one MV source feeding two
branches at once: a three-phase `delta_wye` (the 30° vector-group shift) and a
split-phase `center_tap` (the leg-polarity model). It is solved twice:

- **baseline** (`angle=0`) confirms the *combined* model is correct, isolating any
  model error from a convention error;
- **offset** rotates the slack reference by +17°, not a multiple of 30°, so a
  wrong unit or a flipped sign would show as a tens-of-percent mismatch, not a
  small one. The OpenDSS reference is re-angled in place (`Edit Vsource.source
  angle=17; Solve`) and BMOPF's `v_angle` is shifted by the same amount in radians.

Because a single-source, generator-free network has the source as its only angle
anchor, the offset must rotate the whole solution rigidly; every transformer
phase shift is relative and survives the rotation. The feasibility solve
converging from the offset also exercises the angle-aware voltage initialization.
A companion analysis test asserts the corollary: **vector-group tagging**
(terminal-map topology) and **voltage-level tagging** (`v_magnitude` / `v_nom`
ratios) read no angle, so both are byte-identical with and without the offset.

## Split-phase transformer depth

The split-phase (`center_tap`) transformer gets extra scrutiny because its two
LV half-windings are tightly coupled on a shared core. A per-leg decoupled
drop omits that coupling and silently spreads the legs apart under load. The OPF
therefore imposes the OpenDSS-consistent 5×5 primitive admittance (see the
[OPF reference](../opf.md) and [Transformer primitive admittance](../spec/transformer-admittance.md)),
and a family of fixtures pins it down rather than a single light-load case:

- **Leg symmetry under a balanced heavy load** (`pf_center_tap_balanced_heavy`):
  a perfectly balanced load must keep the two legs equal; the fixture asserts
  `|V_leg1 − V_ctr| ≈ |V_ctr − V_leg2|` directly, which a decoupled per-leg
  model fails.
- **Phase-to-phase, single-leg, and extreme one-leg loads**
  (`pf_center_tap_240` / `_singleleg_pn` / `_oneleg_extreme`): the 240 V load
  exercises the series-aiding winding polarity with zero center-tap current;
  the unbalanced loads drive the legs apart and check the split against OpenDSS.
  Node voltages are asserted at the default tolerances, 0.01 V and 2e-4, and
  total losses within 3 %.
- **OPF ↔ Ybus agreement** (`center_tap OPF and Ybus models agree`): the OPF
  builder and the Ybus exporter implement the device independently, so a test
  asserts the center-tap KCL closes on the `_yprim_center_tap` admittance, so
  the two paths cannot drift apart unnoticed.
- **Continuous tap optimization under drop + unbalance** (*optimized tap vs
  OpenDSS (center_tap)*): a free HV tap on `pf_center_tap_loaded` (5 km feeder,
  heavy unequal legs) is optimized, then OpenDSS is solved with that tap set on
  winding 1. Node voltages are asserted at the default tolerances (they
  agree within 1.3 mV) and total losses within 1e-3 relative (they agree
  within 2.0e-4). A wide-band check re-solves with the tap fixed
  at ``t^\star`` and asserts that the free degree-2 T-model gives the same
  voltages within 1e-3 V, so promoting the ratio to a variable adds no
  modeling error at that tolerance.
- **Exact tap² referral for Yd/Dy** (*optimized tap vs OpenDSS (delta_wye Dy)*,
  and *Yd/Dy fixed tap across the schema band*): the coupled delta-arm leakage
  carries the exact ``tap²`` referral (matching OpenDSS's winding-1
  self-impedance scaling — verified directly against OpenDSS's short-circuit
  `Yprim`), applied identically in the OPF and the `Yprim` export. Validated at
  the ±10 % schema band edges at 4 fixed taps for both Yd and Dy against
  OpenDSS's turns-scaled `Yprim`, plus the Dy optimized free tap, asserted at
  the default tolerances at every tap, not only nominal. The largest error,
  0.032 V (5e-6 relative), is at the 11 kV source bus, where the hand-built
  networks omit OpenDSS's micro-ohm source impedance (see [Known
  discrepancies](coverage.md#Known-discrepancies)).

## Parse-path and primitive-admittance gates

Two further testsets validate the transformer modeling beyond the hand-built
fixtures above:

- **`from_dss` transformer import** (`single_phase`/`wye_delta`/`delta_wye`):
  the vector-group cases above are built as hand-authored BMOPF nets; this set
  runs the *parse* path (`from_dss` of the same `.dss`) through `solve_pf` and
  compares to OpenDSS, matching voltages and total losses. It guards the
  no-load shunt normalization — placed on **winding 2** (the OpenDSS
  convention), including the magnetizing susceptance (`%imag` → negative
  `b_no_load`) — and the `delta_wye` leakage carried by PowerIO's BMOPF
  export, plus the `phases=1` requirement on grounding reactors without which
  the Dy neutral floats and the solve diverges.
- **Transformer `Yprim` matches OpenDSS** (`single_phase`, `center_tap`,
  `wye_delta`, `delta_wye`): the correctness gate from
  [Transformer primitive admittance](../spec/transformer-admittance.md#7.-Validation-and-implementation) — the per-element primitive
  admittance is compared term-by-term against OpenDSS's own
  `CktElement.YPrim()`. This is the check that catches turns-ratio direction, √3
  scaling, shunt placement, and winding-polarity sign errors directly: it would
  have caught the original `center_tap` leg-split bug, and extending it to the
  delta subtypes exposed (and now guards) an inverted Yd/Dy export primitive
  that every symmetry/passivity oracle had passed. The Yd/Dy fixtures carry the
  wye neutral as an explicit bus terminal with external grounding, so the
  OpenDSS node set aligns directly with the BMOPF one.
- **OPF ↔ `Yprim` export at a solved setpoint** (`single_phase`, `wye_delta`,
  `delta_wye`, incl. off-nominal fixed taps; plus the `center_tap` variant
  above): the OPF builders and the `Yprim` export implement each subtype
  independently, so after a `solve_pf` the element current implied by the
  exported admittance (``I = Y_p V``) is compared node-by-node against the
  solved winding-current variables. This is the standing drift guard between
  the OPF engine and the exported primitive matrices.
- **Internal winding neutral grounding (`rneut`/`xneut`)**: OpenDSS grounds an
  impedance-grounded wye star point through a transformer-internal branch; the
  BMOPF `r/x_neutral_from`/`to` fields reproduce it. Validated three ways on an
  unbalanced Dy fixture whose ONLY LV earth path is that branch: full PF node
  voltages vs OpenDSS (the branch anchors the galvanically isolated LV island's
  reference; the grounded-wye star absorbs the zero-sequence load current
  metallically, so both engines agree at ≈0 V on the neutral), the
  `Yprim` neutral-node diagonal entry-wise vs `CktElement.YPrim()` (with a
  counterfactual check that omitting the stamp misses OpenDSS by ≈``|y_n|``),
  and the OPF↔`Yprim` setpoint gate.
- **PowerIO import fidelity** (`from_dss`): fixed off-nominal `taps=`, neutral
  grounding, and validated 3-phase 3-winding transformers arrive through
  PowerIO's BMOPF export and are checked end to end against OpenDSS.
  Unsupported winding sets refuse loudly.

## System nodal admittance gates

The gates above validate *per-element* primitives. Two further testsets validate
the *assembled* [system nodal admittance matrix](../spec/nodal-admittance.md) — the
whole-network ``\mathbf{Y}`` built by [`ybus_passive`](@ref) /
[`ybus_linearized`](@ref) — against OpenDSS's own system matrix and power flow.

- **Passive `Ybus` matches OpenDSS `getYsparse`** (`test/ybus_tests.jl`): on
  purpose-built **load-free** decks (`test/data/ybus/`), OpenDSS's system Y is
  exactly the passive-element `Yprim`s plus the `Vsource` primitive. Compared
  over the non-source buses, `ybus_passive` reproduces OpenDSS's
  `YMatrix.getYsparse()` term-by-term — to machine precision for the line-Π and
  capacitor case, and ``\sim 10^{-6}`` for the imported Yd transformer (the
  residual is `%r`/`%noloadloss` import rounding, not a model difference).
  Load-free is deliberate: OpenDSS folds a load's nominal-voltage
  admittance (``\overline{S}_\text{nom}/V_\text{nom}^2``) into its `getYsparse` diagonal, so a case with
  loads would not isolate the passive network.
- **Linearized `Ybus` power-flow residual** (`test/ybus_linearized_tests.jl`):
  at OpenDSS's converged voltage ``\mathbf{v}_0``, the fixed-point relation
  ``\mathbf{Y}\,\mathbf{v}_0 = \mathbf{i}_{\text{comp}}(\mathbf{v}_0)`` must hold,
  so the net current is ``\approx 0`` at every non-source node. This is
  asserted for both fold modes (`:constant_z` and `:all`) across the
  `pf_comparison` ZIP (single-phase and delta), exponential, and constant-power
  decks. It exercises the passive assembly and the load folding together
  against an independent OpenDSS power flow, with the load model's
  constant-Z / constant-I / constant-P split reconstructed from the load data. One
  deck, `pf_zip_3ph`, is excluded because of a line-import quirk, not for any
  Ybus reason.

The `Ybus` gates run without JuMP, needing only OpenDSSDirect.jl, so they
execute on any CI job that has the OpenDSS reference available, independently of
the solver stack.

To reuse these decks for your own engine, see [Reusing this for your own
tool](coverage.md#Reusing-this-for-your-own-tool).
