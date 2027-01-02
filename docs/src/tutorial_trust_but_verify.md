# Trust but verify: validating one solved OPF

This tutorial is for anyone who reads OPF results and wants to know how far a
solver status can be trusted. You solve a feeder small enough to have a
closed-form answer, recompute its physics from the result dictionary alone,
and compare those checks with what [`profile_solution`](@ref) covers.

A nonlinear OPF solver ends with a status such as `LOCALLY_SOLVED`. That status
reports that the solver's termination tests for approximate first-order
optimality (KKT) conditions of the problem as posed passed at its internal
tolerances. It is not an independently checked certificate. It says nothing
about whether that problem is the one you meant, whether the optimum is
global, or whether the numbers are physically sensible. The checks below
recompute Kirchhoff's current law, Ohm's law, thermal loading, losses and the
objective without reading any solver internals.

!!! note "Prerequisites"
    A Julia environment with `BMOPFTools`, `JuMP` and `Ipopt`. Work through the
    [bundled first-case walkthrough](first_case.md) first. Every block on this
    page runs when the documentation is built, in a few seconds.

## 1. A feeder with a known answer

The feeder has one single-phase source (1000 V), a resistive line
(R = 0.5 Ω) and one constant-power load (100 kW) referred to a grounded
neutral. For a resistive line feeding a constant-power load, Kirchhoff's and
Ohm's laws give a quadratic in the load voltage ``V``:

```math
V^2 - V_s\,V + R\,P = 0,\qquad V = \tfrac{1}{2}\left(V_s + \sqrt{V_s^2 - 4RP}\right),
```

where ``V_s`` is the source voltage (V), ``R`` the line resistance (Ω) and
``P`` the load (W). You know the operating point before you solve. The line is
rated at `i_max = 250 A` so that there is a thermal limit to check against.

```@example trustverify
using BMOPFTools, JuMP, Ipopt
const OPT = optimizer_with_attributes(Ipopt.Optimizer, "print_level" => 0)

feeder() = parse_bmopf("""
{"bus":{
    "src": {"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]},
    "load":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"],
            "v_min":[900.0],"v_max":[999.0]}},
 "voltage_source":{"vs":{"bus":"src","terminal_map":["1"],
     "v_magnitude":[1000.0],"v_angle":[0.0]}},
 "linecode":{"lc":{"R_series_1_1":0.5,"X_series_1_1":0.0}},
 "line":{"l1":{"bus_from":"src","bus_to":"load",
     "terminal_map_from":["1"],"terminal_map_to":["1"],
     "linecode":"lc","length":1.0,"i_max":[250.0]}},
 "load":{"ld":{"bus":"load","terminal_map":["1","n"],"configuration":"SINGLE_PHASE",
     "p_nom":[100000.0],"q_nom":[0.0]}}}
"""; from_string=true)

r = solve_opf(feeder(); optimizer = OPT)
@assert r["termination_status"] == "LOCALLY_SOLVED" # hide
r["termination_status"]
```

The status is `LOCALLY_SOLVED`. The rest of this page checks the physics
without relying on it.

## 2. Five independent checks

Everything below reads only the result dictionary `r`. The
[result dictionary](results.md) page lists its full key layout.

The checks compare numbers that should agree up to the solver's convergence
tolerance. This page accepts a mismatch of 1 µV, 1 µA or 1 mW, far below any
engineering tolerance and far above the rounding error of a converged solve.

**Check 1: the voltage matches the closed form.** The solved load-bus
magnitude should equal the root of the quadratic.

```@example trustverify
Vs, R, P = 1000.0, 0.5, 100000.0
V_exact  = (Vs + sqrt(Vs^2 - 4R*P)) / 2
V_solved = r["bus"]["load"]["1"]["vm"]
const ACCEPT = 1e-6  # hide
@assert abs(V_exact - V_solved) < ACCEPT # hide
(exact = V_exact, solved = V_solved, mismatch = abs(V_exact - V_solved))
```

**Check 2: Ohm's law across the line.** Reconstruct the current from the
terminal voltage drop, `I = |V_from − V_to| / R`, and compare it to the current
the solver reports on the line (`cm_fr`, the magnitude leaving the from-bus).

```@example trustverify
Vfr = r["bus"]["src"]["1"]["vr"]  + im*r["bus"]["src"]["1"]["vi"]
Vto = r["bus"]["load"]["1"]["vr"] + im*r["bus"]["load"]["1"]["vi"]
I_ohm    = abs(Vfr - Vto) / R
I_solved = r["line"]["l1"]["1"]["cm_fr"]
@assert abs(I_ohm - I_solved) < ACCEPT # hide
(ohm = I_ohm, solved = I_solved)
```

**Check 3: Kirchhoff's current law at the load bus.** The current the line
delivers into the bus (`cm_to`) must equal what the load draws (`crd`, real
here because the load has unity power factor). The OPF enforces KCL at every
terminal; this check confirms that it closes.

```@example trustverify
I_line_in = r["line"]["l1"]["1"]["cm_to"]
I_load    = r["load"]["ld"]["1"]["crd"]
@assert abs(I_line_in - I_load) < ACCEPT # hide
(line_into_bus = I_line_in, load_draw = I_load, residual = abs(I_line_in - I_load))
```

**Check 4: thermal loading.** Compare the conductor current with its rating.
The OPF could have bound this limit; at about 42 % of the rating it is slack,
so `i_max` is not an active constraint.

```@example trustverify
imax = feeder()["line"]["l1"]["i_max"][1]
loading_percent = I_solved / imax * 100
@assert 41.5 < loading_percent < 42.5 # hide
loading_percent
```

**Check 5: losses and the objective.** The line dissipates ``I^2 R``, which
must equal the reported network loss. The objective is zero because the case
has no generator with a cost: it is a power flow written as an OPF, and the
objective has nothing to minimize.

```@example trustverify
@assert abs(I_solved^2 * R - r["losses"]["p_loss"]) < 1e3 * ACCEPT # hide
@assert r["objective"] == 0.0 # hide
(loss_hand = I_solved^2 * R,
 loss_reported = r["losses"]["p_loss"],
 objective = r["objective"])
```

All five agree within the stated acceptance. Without relying on the solver's
status, you have confirmed that the returned point satisfies the circuit
equations of this feeder and matches its closed-form operating point.

## 3. What `profile_solution` checks

Recomputing by hand builds intuition once. In practice you call
[`profile_solution`](@ref), which checks the supplied result against bounds,
source and ground references, load-model powers and the aggregate power
balance, and returns a report of `Finding`s. It derives bus magnitudes from
the rectangular voltages and flags redundant fields that disagree. It also
recomputes three of the checks above from the case: Kirchhoff's current law
at every reported bus terminal (earthed neutrals and both sides of closed
switches included), the end currents of every line, and each device's power
from its voltage and current. Transformer winding currents are recomputed in
the same way. For the default generation-cost objective
it recomputes the objective from the reported dispatch. It does not recompute
the losses, so keep checks like those above when they matter.

```@example trustverify
report = profile_solution(feeder(), r)
verdict = report.results[:verdict]
@assert verdict["status"] == "checks_passed" # hide
@assert only(filter(c -> c["id"] == "terminal_kcl", verdict["checks"]))["outcome"] == "passed" # hide
@assert isempty(errors(report)) && isempty(warnings(report)) # hide
println(verdict["summary"])
[(c["id"], c["outcome"]) for c in verdict["checks"]]
```

Read the verdict first. It has one record per check, with its outcome, the
rows it assessed and its worst row; `feasibility`, `objective` and `status`
are derived from those records, `coverage` lists what was and was not
assessed, and `tolerances` gives the acceptance tolerances in force
([Verification report fields](@ref results-verification)).

The underlying [`solution_check`](@ref) returns the raw quantities, among them
the network-wide power-balance residual (W) and the loss fraction (losses
divided by total load):

```@example trustverify
f = BMOPFTools.Finding[]
summary = solution_check(feeder(), r, f)
@assert [x.code for x in f] == ["I.SOL.BINDING_SUMMARY"] # hide
(codes = [x.code for x in f],
 power_balance_err = summary["power_balance_err"],
 loss_fraction = summary["loss_fraction"])
```

The healthy case raises only `I.SOL.BINDING_SUMMARY`, which counts the active
and violated limits. `E.SOL.POWER_BALANCE` is raised when generation minus
load, shunts and losses does not net to zero, and `E.SOL.NEG_LOSS` when a
passive branch appears to source active power. These complement the five
checks above and do not replace them; the codes are listed in the
[finding-code reference](findings.md#SOL-—-solution-profiling).

## 4. A clean status on a poor operating point

A clean status does not mean a good case. Take the same feeder with a line
four times as resistive and a lower voltage floor. The solver still returns
`LOCALLY_SOLVED`, but the line now dissipates about 38 % of the power the load
receives:

```@example trustverify
badfeeder() = parse_bmopf("""
{"bus":{"src":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]},
        "load":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"],
                "v_min":[600.0],"v_max":[1050.0]}},
 "voltage_source":{"vs":{"bus":"src","terminal_map":["1"],"v_magnitude":[1000.0],"v_angle":[0.0]}},
 "linecode":{"lc":{"R_series_1_1":2.0,"X_series_1_1":0.0}},
 "line":{"l1":{"bus_from":"src","bus_to":"load","terminal_map_from":["1"],"terminal_map_to":["1"],
     "linecode":"lc","length":1.0,"i_max":[250.0]}},
 "load":{"ld":{"bus":"load","terminal_map":["1","n"],"configuration":"SINGLE_PHASE",
     "p_nom":[100000.0],"q_nom":[0.0]}}}
"""; from_string=true)

rbad = solve_opf(badfeeder(); optimizer = OPT)
fbad = BMOPFTools.Finding[]
sbad = solution_check(badfeeder(), rbad, fbad)
@assert rbad["termination_status"] == "LOCALLY_SOLVED" # hide
@assert 0.375 < sbad["loss_fraction"] < 0.385 # hide
@assert 723 < rbad["bus"]["load"]["1"]["vm"] < 724 # hide
@assert issubset(["I.SOL.LOSS_FRACTION", "W.SOL.INIT_LARGE_ERROR"], [x.code for x in fbad]) # hide
(status = rbad["termination_status"],
 load_voltage = round(rbad["bus"]["load"]["1"]["vm"], digits=1),
 loss_fraction = round(sbad["loss_fraction"], digits=3),
 flags = [x.code for x in fbad])
```

The status is identical to the healthy case; the loss fraction tells them
apart. `solution_check` reports it as information (`I.SOL.LOSS_FRACTION`,
raised when losses exceed 20 % of total load), because a lossy feeder is
unusual rather than wrong. The warning `W.SOL.INIT_LARGE_ERROR` concerns the
solver's path, not the answer: the start placed the load bus at the 1000 V
source voltage, more than 20 % away from the solved voltage of about 724 V.

The general lesson is that a `LOCALLY_SOLVED` status reports an approximate KKT
point of the model you gave the solver. Independent residual checks decide
whether the returned point meets your acceptance tolerance. The status does
not guarantee that:

- the optimum is global. A nonconvex OPF can have several local optima, and
  the start decides which one the solver reaches.
  [Is the local optimum global?](tutorial_global_bounds.md) computes a lower
  bound that can answer this, and [Trusting the solver](bounds/solver_trust.md)
  explains why the high-voltage branch is usually reached and which traps
  remain;
- the point is operationally sensible. A 38 %-loss or a collapsed-voltage
  solution can be a valid KKT point;
- the model is the one you meant. The solver checks the equations you wrote,
  not your modeling assumptions;
  [Reading augmentation provenance](tutorial_nameplate.md) covers that gap.

!!! tip "The habit"
    After every solve, run `profile_solution` and read the verdict and the
    findings. Treat the
    solver status, the profiler report and the independent checks your study
    needs as separate evidence. A clean profiler report covers only its stated
    checks.

## Next steps

- [Solution projection and power-flow comparison](solution_projection.md)
  re-solves the dispatch as a power flow and compares it with another engine.
- [Is the local optimum global?](tutorial_global_bounds.md) asks whether a
  cheaper feasible point could exist.
- [Verification methods & evidence](validation.md) describes how the engine
  itself is tested against OpenDSS and closed-form cases.
