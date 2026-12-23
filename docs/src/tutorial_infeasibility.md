# [Diagnosing infeasibility](@id infeasibility-tutorial)

This tutorial is for anyone whose OPF has just come back `LOCALLY_INFEASIBLE`.
On one small feeder you locate the cause, estimate its size and fix it, using
three tools: [`infeasibility_preflight`](@ref) catches mistakes that are visible
in the data before any solve, [`solve_feasibility_opf`](@ref) relaxes Kirchhoff's
current law (KCL) with slack currents and shows where and by how much the
relaxed point uses them, and [`diagnose_infeasibility`](@ref) ranks and
classifies that slack pattern. It is the runnable companion to the
[Bounds, Branches, and Feasibility](bounds/index.md) chapter.

The status names no bus, no constraint and no magnitude. It is also not a
proof: Ipopt is a local solver, so its infeasibility status is a claim rather
than a certificate ([Trusting the solver](bounds/solver_trust.md),
[1](@ref refs-infeas)).

!!! note "Prerequisites"
    A Julia environment with `BMOPFTools`, `JuMP` and `Ipopt`, and familiarity
    with the JSON input format from the
    [bundled first-case walkthrough](first_case.md). Every block on this page
    runs when the documentation is built, in a few seconds.

## 1. A feeder that solves

A 230 V single-phase source feeds two load buses in series through resistive LV
cable (0.4 Ω per segment, ``R/X = 5``), 2 kW at each bus. The voltage window is a
builder argument so that you can tighten it in one place; 207 V is the
AS IEC 60038:2022 supply floor of ``0.90 \times 230`` V.

```@example infeas
using BMOPFTools, JuMP, Ipopt
const OPT = optimizer_with_attributes(Ipopt.Optimizer, "print_level" => 0)

feeder(v_min) = parse_bmopf("""
{"bus":{
    "src":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]},
    "b1": {"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"],
           "v_min":[$(v_min)],"v_max":[253.0]},
    "b2": {"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"],
           "v_min":[$(v_min)],"v_max":[253.0]}},
 "voltage_source":{"vs":{"bus":"src","terminal_map":["1"],
     "v_magnitude":[230.0],"v_angle":[0.0]}},
 "linecode":{"lc":{"R_series_1_1":0.4,"X_series_1_1":0.08}},
 "line":{"l1":{"bus_from":"src","bus_to":"b1",
     "terminal_map_from":["1"],"terminal_map_to":["1"],"linecode":"lc","length":1.0},
         "l2":{"bus_from":"b1","bus_to":"b2",
     "terminal_map_from":["1"],"terminal_map_to":["1"],"linecode":"lc","length":1.0}},
 "load":{"ld1":{"bus":"b1","terminal_map":["1","n"],"configuration":"SINGLE_PHASE",
     "p_nom":[2000.0],"q_nom":[0.0]},
         "ld2":{"bus":"b2","terminal_map":["1","n"],"configuration":"SINGLE_PHASE",
     "p_nom":[2000.0],"q_nom":[0.0]}}}
"""; from_string=true)

r_ok = solve_opf(feeder(207.0); optimizer = OPT)
@assert r_ok["termination_status"] == "LOCALLY_SOLVED" # hide
@assert 219.0 < r_ok["bus"]["b2"]["1"]["vm"] < 219.2 # hide
println("status : ", r_ok["termination_status"])
for b in ("b1", "b2")
    println("V(", b, ")  : ", round(r_ok["bus"][b]["1"]["vm"], digits=1), " V")
end
```

The feeder solves: the end of the line sags to about 219.1 V, above the
207 V floor. These solved voltages are the profile the feeder can achieve
under this load, and they explain the rest of the page.

## 2. Tighten a bound until the physics gives out

Now suppose a stricter planning rule arrives: no bus may drop below 222 V. The
feeder has no generator to dispatch, so the only power flow is the one above,
and bus `b2` sits at about 219.1 V in it. No operating point satisfies the new
bound: the instance is infeasible, not merely hard to solve.

```@example infeas
tight = feeder(222.0)
r_bad = solve_opf(tight; optimizer = OPT)
@assert r_bad["termination_status"] == "LOCALLY_INFEASIBLE" # hide
println("status : ", r_bad["termination_status"])
```

The result names the diagnostics to run next under `next_steps`, in order.
They are the three tools this page works through:

```@example infeas
@assert [s["id"] for s in r_bad["next_steps"]] == ["preflight", "feasibility_opf", "diagnose"] # hide
@assert !haskey(r_ok, "next_steps") # hide
for step in r_bad["next_steps"]
    println(step["id"], ": ", step["text"])
end
```

A solve that succeeds, such as `r_ok` above, carries no `next_steps`.

`LOCALLY_INFEASIBLE` means Ipopt's restoration phase minimized the constraint
violation and could not drive it to zero ([1](@ref refs-infeas)). On a
nonconvex problem that is evidence, not proof: a different starting point could
in principle have succeeded ([2](@ref refs-infeas)). This is why
[Trusting the solver](bounds/solver_trust.md) asks you to corroborate the
status before acting on it. The tools below do that, and they answer the
question the status cannot: where, and by how much?

## 3. Pre-flight: catch what static analysis can catch

Before any solve, [`infeasibility_preflight`](@ref) inspects the data for
problems that are visible without a power flow: crossed bound pairs
(`v_min > v_max`, `p_min > p_max`), which make the OPF infeasible, generation
adequacy and topology. It also reports source setpoints outside their own bus's
voltage window. Those do not make the OPF infeasible: the OPF does not enforce a
bus bound at a terminal the source fixes, so the solver can return a solution
that violates the declared window there. Preflight appends structured
[`Finding`](@ref)s to a vector you supply. Here it flags a common editing slip,
a bus whose `v_min` and `v_max` were swapped:

```@example infeas
swapped = feeder(207.0)
swapped["bus"]["b2"]["v_min"], swapped["bus"]["b2"]["v_max"] = [253.0], [207.0]

findings = Finding[]
pf = infeasibility_preflight(swapped, findings)
@assert [(f.code, f.component_id) for f in errors(findings)] == [("E.PRE.VBOUND_CONFLICT", "b2")] # hide
println("conflicts found : ", pf["constraint_conflicts"]["n_conflicts"])
for f in errors(findings)
    println(f.code, " @ ", f.component_type, " '", f.component_id, "'")
end
```

The `E.PRE.VBOUND_CONFLICT` error on bus `b2` names a certain infeasibility and
the component that causes it, without a solve. Run the same check on the
physically infeasible case, and it finds nothing wrong:

```@example infeas
f2 = Finding[]
pf2 = infeasibility_preflight(tight, f2)
@assert pf2["constraint_conflicts"]["n_conflicts"] == 0 && isempty(errors(f2)) # hide
println("conflicts found : ", pf2["constraint_conflicts"]["n_conflicts"])
println("errors raised   : ", length(errors(f2)))
println("adequacy ratio  : ", pf2["generation_adequacy"]["adequacy_ratio"])
```

There are no conflicts and no errors: `222.0 < 253.0` is a consistent bound
pair. The adequacy ratio of 0.0 says that there is no local generation; this
feeder imports everything through the source, which is normal. Whether 222 V
can be reached through 0.8 Ω of cable under 4 kW of load is a power-flow
question that static analysis cannot answer. The feasibility-relaxed solver
answers it: it exposes KCL imbalance while keeping the other hard constraints.

To run these data checks as part of every solve, pass `check=:error`.
`solve_opf` then runs [`analyze`](@ref), which includes the pre-flight, and
refuses to call the solver when it reports an ERROR Finding. It throws a
[`CaseCheckError`](@ref) that carries the Findings. The swapped bounds are
refused before any solve, while the physically infeasible case passes the check
and goes to the solver as before:

```@example infeas
refused = try
    solve_opf(swapped; optimizer = OPT, check = :error)
    nothing
catch err
    err isa CaseCheckError || rethrow()
    err
end
@assert refused isa CaseCheckError # hide
@assert "E.PRE.VBOUND_CONFLICT" in [f.code for f in refused.findings] # hide
println("refused: ", unique(f.code for f in refused.findings))

r_checked = solve_opf(tight; optimizer = OPT, check = :error)
@assert isempty(r_checked["check"]["error_codes"]) # hide
@assert r_checked["termination_status"] == "LOCALLY_INFEASIBLE" # hide
println("checked: ", r_checked["check"]["error_codes"], " -> ", r_checked["termination_status"])
```

`check=:warn` solves in both cases, warns when there are ERROR Findings and
records them in `result["check"]`. The default, `check=:none`, runs no
analysis.

## 4. The elastic problem: `solve_feasibility_opf`

[`solve_feasibility_opf`](@ref) builds the same model as `solve_opf`, with the
same hard voltage bounds, angle limits and device current limits, and relaxes
one thing. An elastic slack current ``c^s_k = c^s_{r,k} + j\,c^s_{i,k}`` (A) is
injected into KCL at every bus terminal ``k`` that is not perfectly grounded,
and the objective minimizes ``\sum_k |c^s_k|^2`` (A², in either unit mode)
instead of generation cost. The source-bus terminals also carry a slack
variable, but the source's own free current already balances KCL there, so
their slack is zero at the optimum. If the remaining hard constraints are
consistent and the relaxed solve converges, a terminal that uses slack shows
where that local relaxed solution could not close KCL. It plays the part of an
irreducible-infeasible-subsystem search for the four-wire model, run as a
single least-squares nonlinear program (see
[Diagnosing a formulation](bounds/diagnostics.md)).

```@example infeas
fres = solve_feasibility_opf(tight; optimizer = OPT)
@assert fres["termination_status"] == "LOCALLY_SOLVED" # hide
@assert 2.67 < fres["slack_injections"]["b2"]["1"]["cs_mag"] < 2.77 # hide
@assert 1.32 < fres["slack_injections"]["b1"]["1"]["cs_mag"] < 1.42 # hide
@assert fres["slack_injections"]["src"]["1"]["cs_mag"] < 1e-6 # hide
println("status               : ", fres["termination_status"])
println("total slack          : ",
        round(fres["total_slack_magnitude_A"], digits=2), " A")
for (bid, terms) in sort(collect(fres["slack_injections"]), by=first)
    for (t, s) in sort(collect(terms), by=first)
        s["cs_mag"] > 0.01 &&
            println("slack @ ", bid, " terminal ", t, " : ",
                    round(s["cs_mag"], digits=2), " A")
    end
end
```

The relaxed problem converges with `LOCALLY_SOLVED`, and the slack pattern is
the diagnosis. The residual concentrates at `b2` (about 2.7 A), with a smaller
share at `b1` (about 1.4 A). The least-squares objective spreads the residual
over electrically coupled nodes, so read the ranking of the slack, not only
its presence. To hold every voltage inside its window, about 3 A would have to
be injected from nowhere near the end of this feeder.

The slack is a current, not a voltage, because the voltages are held within
their hard bounds and the slack absorbs the resulting KCL imbalance:

```@example infeas
for b in ("b1", "b2")
    println("V(", b, ") : ", round(fres["bus"][b]["1"]["vm"], digits=2),
            " V   (v_min = 222.0 V)")
end
```

Bus `b2` sits on its 222 V floor. The bound binds, and the physical
impossibility shows up as the fictitious current needed to hold it there.

## 5. Reading the result: `diagnose_infeasibility`

[`diagnose_infeasibility`](@ref) turns the feasibility-OPF result into a ranked
and classified report: the aggregate slack per bus, each bus's failure mode
(`voltage_bound` if the solved voltage sits at a bound, `power_balance`
otherwise), and the local load and generation.

```@example infeas
d = diagnose_infeasibility(fres, tight)
println("is_feasible            : ", d["is_feasible"])
println("total infeasibility    : ", d["total_infeasibility_A"], " A")
println("failure modes          : ", d["failure_mode_summary"])
top = d["top_buses"][1]
println("worst bus              : ", top["bus"],
        "  (", top["slack_A"], " A, ",
        round(100 * top["fraction_of_total"], digits=1), " % of total)")
println("failure mode           : ", top["failure_mode"])
println("violations             : ", top["voltage_violations"])
println("load served there      : ", top["total_load_kW"], " kW from ",
        top["n_loads"], " load(s)")
@assert top["bus"] == "b2" && top["failure_mode"] == "voltage_bound" # hide
@assert 0.79 < top["fraction_of_total"] < 0.81 # hide
@assert d["failure_mode_summary"] == Dict("voltage_bound" => 1, "power_balance" => 1) # hide
```

The report names `b2` as the main contributor, with about 80 % of the squared
residual (the quantity the relaxation minimizes). It classifies `b2` as
`voltage_bound` and lists the terminal held there: terminal 1, at its 222 V
lower bound. The upstream bus `b1` is classified `power_balance`. Its voltage
is inside its window, and its smaller slack comes from spreading `b2`'s deficit.
The fix therefore belongs at `b2`'s voltage bound, not at `b1`.

## 6. From amps to volts: fix the right bound by the right amount

The slack is a current, but the bound at fault is a voltage. Ohm's law through
the upstream path gives a first-order link: the missing current, pushed through
the 0.8 Ω of series resistance between the source and `b2`, corresponds to
roughly

```@example infeas
slack_A    = top["slack_A"]
R_upstream = 0.4 + 0.4          # Ω, src → b1 → b2 series resistance
println("estimated voltage relief needed ≈ ",
        round(slack_A * R_upstream, digits=1), " V")
@assert 2.1 < slack_A * R_upstream < 2.3 # hide
```

about 2.2 V of relief. This is a scale estimate: it ignores the `b1` share of
the residual and the voltage dependence of the load current. Here it
underestimates the actual gap of 222 − 219.1 ≈ 2.9 V. Both numbers say the
same thing: the 222 V floor asks for a few volts more than this feeder can
deliver, so the bound is the thing to renegotiate, not the feeder. Restoring
the 207 V supply floor leaves about 12 V of margin:

```@example infeas
fixed = feeder(207.0)
r_fix = solve_opf(fixed; optimizer = OPT)
println("status : ", r_fix["termination_status"])
println("V(b2)  : ", round(r_fix["bus"]["b2"]["1"]["vm"], digits=1),
        " V  ≥ 207 V floor")

d_fix = diagnose_infeasibility(
    solve_feasibility_opf(fixed; optimizer = OPT), fixed)
println("is_feasible : ", d_fix["is_feasible"],
        "   residual : ", d_fix["total_infeasibility_A"], " A")
@assert r_fix["termination_status"] == "LOCALLY_SOLVED" # hide
@assert d_fix["is_feasible"] && d_fix["total_infeasibility_A"] < 1e-6 # hide
```

The OPF returns `LOCALLY_SOLVED`, and the feasibility OPF's residual falls
below 1 µA. Together with an independent residual check such as the ones in
[Trust but verify](tutorial_trust_but_verify.md), this supplies a numerically
feasible point that satisfies the represented KCL, KVL and device equations
([Diagnosing a formulation](bounds/diagnostics.md)).

## When to trust `LOCALLY_INFEASIBLE`

- **The status is evidence, not proof.** With sensible bounds, a loss- or
  cost-minimizing objective and the numerical traps excluded, repeated
  `LOCALLY_INFEASIBLE` outcomes are evidence of physical infeasibility. Work
  through the [trust checklist](@ref "7. A trust checklist") before concluding,
  and remember that restoration depends on the start ([2](@ref refs-infeas)).
- **Slacks are fictitious nodal currents.** A nonzero `cs_mag` at a terminal is
  the current a hypothetical device would have to inject at that node to make
  the bounds hold. Its location says where; its magnitude times the upstream
  impedance says roughly how far from feasible the case is.
- **Run the preflight first.** It costs no solve, and it finds crossed bounds
  faster than any solver. It also reports out-of-window source setpoints, which
  an OPF termination status does not show, because the OPF does not enforce a bus
  bound at a terminal the source fixes.
  It cannot see impedance, so reachability questions need the feasibility OPF
  of Section 4.
- **A converged feasibility OPF with independently checked near-zero slack
  gives a feasible point.** A converged one with structured slack is a local
  diagnosis, not an infeasibility certificate. When even the elastic problem
  fails to converge (flagged by `solver_infeasible` in the diagnosis), the
  cause can be a remaining hard-constraint conflict, poor conditioning or a
  failed local trajectory. Inspect the status, residuals and source and bound
  consistency before classifying it.
- The failure modes behind stubborn cases (collapse proximity, multiple
  branches, degenerate duals) are collected in the
  [Known traps](bounds/known_traps.md) gallery.

## [References](@id refs-infeas)

1. A. Wächter, L. T. Biegler, *On the implementation of an interior-point filter
   line-search algorithm for large-scale nonlinear programming*, Mathematical
   Programming **106**:25–57, 2006.
2. O. Hinder, Y. Ye, *A one-phase interior point method for nonconvex
   optimization*, arXiv:1801.03072, 2018.
