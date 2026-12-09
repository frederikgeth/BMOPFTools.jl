# Solution projection and power-flow comparison

This page is for anyone who has a solved OPF and wants to re-solve its dispatch
as a power flow, in BMOPFTools or in OpenDSS, to check the predicted voltages.
[`project_solution`](@ref) pins the supported dispatch and tap decisions onto a
copy of the network; you then solve that snapshot with [`solve_pf`](@ref) and,
where the export supports the case, with OpenDSS. Read
[Trust but verify](tutorial_trust_but_verify.md) first: it checks one solved
point by hand.

!!! note "Prerequisites"
    A solved case, `BMOPFTools`, `JuMP` and a nonlinear solver such as
    `Ipopt`. The BMOPFTools comparison below runs when the documentation is
    built, on a bundled case. The OpenDSS comparison needs OpenDSS and a case
    that [`to_dss`](@ref) can export; its code is a template and is not run
    during the build.

## Pin the solution and re-solve it as a power flow

An OPF chooses generator and IBR dispatch, IBR control setpoints and, when
they are free, transformer taps. Pinning those decisions to their solved
values leaves a power flow with nothing to choose. [`project_solution`](@ref)
does this and returns a deep copy of `net`; the input is not changed.

- **Generators and IBRs.** The per-phase active and reactive dispatch is fixed
  to the solved values (`p_min == p_max == pg`, `q_min == q_max == qg`). An
  IBR with a `control_profile` (power factor, Volt-var or Volt-watt) has the
  profile reference removed and the fixed bounds written instead, which
  freezes the control at its solved operating point.
- **Free transformer taps.** A tap that was an OPF decision variable (reported
  as `tap` or `tap_ratio` in the result) is written back onto the winding.
  Fixed-tap transformers are left as they are.

A device whose dispatch is missing or not finite in the result is left
unpinned. `net_projected["_meta"]["projection"]` records what was pinned
(`generators`, `ibrs`, `control_profiles_frozen`, `free_taps`), so check it
before you compare voltages. Pinning the dispatch does not make the power-flow
solution unique, and it does not cover custom controls added through a model
hook.

The case `radial3_vmax` has a source, two loads and two generators with a
cost. Solve the OPF, project it, and re-solve the snapshot as a power flow:

```@example projection
using BMOPFTools, JuMP, Ipopt
const OPT = optimizer_with_attributes(Ipopt.Optimizer, "print_level" => 0)

net = parse_bmopf(joinpath(pkgdir(BMOPFTools), "test", "data",
                           "global_optimality", "radial3_vmax.json"))
result = solve_opf(net; optimizer = OPT)          # A: the OPF's own voltages
snap   = project_solution(net, result)
res_B  = solve_pf(snap; optimizer = OPT)          # B: the snapshot as a power flow
snap["_meta"]["projection"]
```

Compare the complex voltage of every bus terminal:

```@example projection
max_dV(a, b) = maximum(abs(complex(a["bus"][i][t]["vr"], a["bus"][i][t]["vi"]) -
                           complex(b["bus"][i][t]["vr"], b["bus"][i][t]["vi"]))
                       for i in keys(a["bus"]) for t in keys(a["bus"][i]))
@assert res_B["termination_status"] == "LOCALLY_SOLVED" # hide
@assert sort(snap["_meta"]["projection"]["generators"]) == ["g2", "g3"] # hide
@assert max_dV(result, res_B) < 1e-6 # hide
(status_B = res_B["termination_status"], max_dV_A_B = max_dV(result, res_B))
```

The two agree to well under 1 µV on this case. Without the projection,
`solve_pf` refuses the case, because the generators have a dispatch range and a
power flow has no objective to choose within it:

```@example projection
msg = try
    solve_pf(net; optimizer = OPT); "solved"
catch err
    sprint(showerror, err)
end
@assert occursin("solve_pf requires fixed setpoints", msg) # hide
first(msg, 120)
```

## [Three routes to the same voltages](@id The-three-way-triangulation)

With a determined snapshot there are three ways to compute the same voltages.
Only route C uses an external engine; comparing all three still helps to
locate a disagreement.

| | Source | What it is |
|---|---|---|
| **A** | `result["bus"]` | the OPF's own voltages |
| **B** | `solve_pf(project_solution(net, result))` | BMOPFTools re-solving the pinned snapshot as a power flow: a self-consistency check, not an independent reference |
| **C** | OpenDSS solving `to_dss(...)` of the snapshot | an independent implementation: a comparison, not ground truth |

Reading the pattern:

- **A ≈ B** is self-consistency evidence for the projected case, within the
  quantities and tolerances you compared. A and B share the engine's
  equations, so this agreement cannot find an error in them. A discrepancy
  calls for a look at the projection record, the controls, the references,
  the residuals and the solution branch.
- **A ≈ B, but C differs** points at export fidelity and conventions, at
  numerical tolerances, or at a different solution branch. It does not by
  itself say which implementation or model assumption is responsible.

Route C must account for the
[`to_dss` fidelity warnings and coverage](conversion.md#to-dss-export). Check
the returned warnings, and check that the exported case represents the intended
controls, references and devices, before you compare voltages. The
[verification design](verification/design.md#What-the-evidence-establishes)
page sets out what agreement with OpenDSS can and cannot establish.

## Export the dispatch as negative loads with `dispatch_as_loads`

[`to_dss`](@ref) exports pinned generators and IBRs as OpenDSS `Generator`
objects, so the projected snapshot can be exported directly.
[`dispatch_as_loads`](@ref) builds an alternative, load-only case, for when you
want the comparison to rest on OpenDSS's load model alone. It rewrites every
pinned generator and IBR as an equivalent constant-power negative load
(`p_nom = -p_min`, `q_nom = -q_min`) with the device's terminal map and
connection. A fixed PQ injection is a negative constant-power load, so under a
determined power flow the two forms give the same voltages:

```@example projection
deck  = dispatch_as_loads(snap)
res_L = solve_pf(deck; optimizer = OPT)
@assert max_dV(result, res_L) < 1e-6 # hide
(converted = deck["_meta"]["dispatch_as_loads"]["converted"],
 max_dV_A_L = max_dV(result, res_L))
```

Two cases need care:

- Generation on a `voltage_source` bus is dropped, not converted. The source
  is the reference injector in a power flow, and its dispatch must not be
  imposed again as a load.
- A generator or IBR without fixed bounds is listed under `skipped` in
  `_meta["dispatch_as_loads"]`, and it is removed from the returned network
  together with the converted ones. Apply `dispatch_as_loads` only to the
  output of `project_solution`, and check that `skipped` is empty.

The negative-load form checks the pinned injection. It does not keep the
original device's control law or dispatch range.

## Compare with OpenDSS

This template is not run during the documentation build. Replace the file
name with your own case:

```julia
net    = from_dss("my_feeder.dss")
result = solve_opf(net; optimizer = OPT)   # A: the OPF solution

snap   = project_solution(net, result)     # pin the supported decisions
res_B  = solve_pf(snap; optimizer = OPT)   # B: BMOPFTools self-check (expect A ≈ B)

deck   = dispatch_as_loads(snap)           # optional: generators/IBRs → negative loads
# The deck is for a power-flow comparison, so ratings need not survive export;
# allow_unverified_ratings=true accepts that (OPF studies keep the BMOPF JSON).
export_warnings = to_dss(deck, "snap.dss"; allow_unverified_ratings=true)  # inspect before running OpenDSS
# Run the exported deck in OpenDSS and align terminal names, units and references
# before comparing its voltages with result and res_B.
```

[Circuit equations and external comparisons](verification/circuit_equations.md)
describes how terminal names are matched when the package compares voltages
with OpenDSS; use the same rules for your own comparison. Compare every node,
including a neutral at zero volts, and exclude only the earth reference and
the terminals your network declares bonded to earth.
