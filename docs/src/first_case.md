# First case: inspect, solve & verify

This tutorial takes one small network from inspection to a checked OPF result.
You will read an analysis report, solve the case, and check the solution
against the case. The network is a bundled synthetic four-wire low-voltage
feeder with four buses, three lines and two loads. Its impedances, ratings and
bounds are illustrative study inputs, not measurements from a utility.

!!! note "Prerequisites"
    Install BMOPFTools as described in
    [Installation & first steps](installation.md). Steps 1 and 2 need only
    BMOPFTools. Steps 3 and 4 also need JuMP and a solver; the blocks use
    Ipopt (`using Pkg; Pkg.add(["JuMP", "Ipopt"])`), and MadNLP works the same
    way. No external data is needed.
    Run the blocks in order in one Julia session. The Julia blocks run when
    the documentation is built, so the output shown is what the current code
    produces.

## 1. Inspect the case before changing it

Load the case and analyze it. [`analyze`](@ref) runs the profiler and returns
a report of coded Findings; [`render`](@ref) writes it as Markdown.

```@example first_case
using BMOPFTools

fixture = joinpath(pkgdir(BMOPFTools), "test", "data",
                   "case_development", "feeder.json")
net = parse_bmopf(fixture)
case_report = analyze(net)
render(case_report, "first-case-report.md")
println(length(net["bus"]), " buses; ", length(net["line"]), " lines; ",
        length(net["load"]), " loads")
println("Analysis: ", length(errors(case_report)), " errors; ",
        length(warnings(case_report)), " warnings")
```

```@raw html
<p><a href="first-case-report.md">Read the generated analysis report</a>.</p>
```

To print the report in your own session, run `render(case_report, stdout)`.
Each Finding has a severity and a code. Informational Findings describe
context or a deliberate assumption; they are not all instructions to change
the model. Three of them are worth reading on this feeder:

```@example first_case
for code in ("W.CONV.TERMINAL_ROLES_INFERRED", "I.PRE.NO_VOLT_BOUNDS",
             "I.BENCH.AUGMENTATION")
    f = only(filter(f -> f.code == code, case_report.findings))
    println(f.code, ": ", f.message)
end
```

- `W.CONV.TERMINAL_ROLES_INFERRED`: the case has no `terminal_conventions`
  block, so the profiler infers which terminals are phases and which is the
  neutral from their names. Decide whether that inference suits your study.
  A successful solve later does not settle this question about the input.
- `I.PRE.NO_VOLT_BOUNDS`: the bus `joint`, an unloaded junction between the
  two customer buses, has no voltage bounds, so the OPF does not limit its
  voltage. The other three buses declare 207 V to 253 V phase to neutral.
- `I.BENCH.AUGMENTATION`: the only power source is the grid connection, so
  there is nothing to dispatch and the OPF reduces to a loss minimization.

The analysis also records facts that raise no Finding. The feeder has no
generator and no `ibr` (inverter-based resource), so it imports all of its
power, and `case_report.results[:operational]["passive_feeder"]` records that:

```@example first_case
case_report.results[:operational]["passive_feeder"]
```

```@example first_case
@assert isempty(errors(case_report)) # hide
@assert [f.code for f in warnings(case_report)] == ["W.CONV.TERMINAL_ROLES_INFERRED"] # hide
@assert case_report.results[:operational]["passive_feeder"] # hide
nothing # hide
```

To analyze your own BMOPF file, replace `fixture` with its path. To start from
an OpenDSS deck, see the [conversion guide](conversion.md).

## 2. Look at the network in a browser

Write the case to a file:

```@example first_case
write_bmopf(net, "first-case.json")
reloaded = parse_bmopf("first-case.json")
@assert !any(f -> f.code == "W.CONV.TERMINAL_ROLES_INFERRED", analyze(reloaded).findings) # hide
haskey(reloaded, "terminal_conventions")
```

[`write_bmopf`](@ref) adds a `terminal_conventions` block that states the
inferred terminal roles, so the written file no longer raises
`W.CONV.TERMINAL_ROLES_INFERRED`. Writing the file records the inference; it
does not check it.

[Download the case](first-case.json) and drag it onto
[Tellegen](https://tellegen.dev/), a browser viewer for BMOPF cases. This step
is optional and is not run by the documentation build. The feeder has no
geographic coordinates, so follow the viewer's prompt to lay out the topology.
Select buses and lines and compare their names and attributes with the report.
The drawing shows connectivity only, not geography.

Spatial analysis is skipped for this feeder because it has no coordinates. For
a case with coordinates, see
[Visualizing a case with Tellegen](visualization.md#Close-the-loop:-diagnose,-inspect,-correct,-recheck).

## 3. Solve the case as supplied

The case already declares what an OPF needs here: voltage bounds at three of
the four buses, current ratings on the cable, and a price on power from the
grid connection. Keep those declarations unchanged for the first solve.

```@example first_case
using JuMP, Ipopt

optimizer = optimizer_with_attributes(Ipopt.Optimizer,
    "print_level" => 0, "sb" => "yes")
result = solve_opf(net; optimizer=optimizer)
println("Solver termination: ", result["termination_status"])
@assert string(result["termination_status"]) in ("OPTIMAL", "LOCALLY_SOLVED") # hide
```

The termination status describes what the solver reports for the problem as
posed. `LOCALLY_SOLVED` means that the solver found a point that satisfies its
local optimality conditions within its tolerances. It does not show that the
point is globally optimal, or that the model represents the physical network
you intended.

A status other than `OPTIMAL` or `LOCALLY_SOLVED` (or their `ALMOST_` forms)
means that the solve did not succeed. The result then carries
`result["next_steps"]`, the diagnostics to run next; see
[When a solve does not succeed](@ref howto-opf-failed).

## 4. Verify the result against its case

[`profile_solution`](@ref) recomputes checks from the case and the returned
result, without access to the solver's internals:

```@example first_case
solution_report = profile_solution(net, result)
render_solution(solution_report, "first-case-solution.md")
println("Verification: ", length(errors(solution_report)), " errors; ",
        length(warnings(solution_report)), " warnings")
@assert isempty(errors(solution_report)) # hide
```

```@raw html
<p><a href="first-case-solution.md">Read the generated solution report</a>.</p>
```

Read the checks, residuals, limit violations and any quantities the report
could not assess. A report without errors does not certify that the result is
valid in general: it says that the checks it ran passed for this case and this
result. Keep the case and the result together when you interpret it.

## 5. Find where the network is closest to its limits

The result is a nested dictionary, keyed by component and terminal.
[`bus_voltage_table`](@ref) flattens the voltages into one row per bus
terminal, with the bounds the case declares and the margin to the nearest one:

```@example first_case
voltages = bus_voltage_table(net, result)
rows = findall(!ismissing, voltages.margin)
i = rows[argmin(voltages.margin[rows])]
@assert voltages.bus[i] == "far" # hide
println("Tightest terminal: bus ", voltages.bus[i], ", terminal ", voltages.terminal[i],
        ", ", round(voltages.margin[i]; digits = 1), " V from its nearest bound")
```

The far end of the cable is closest to a voltage bound, as you would expect on
a radial feeder fed from one end. The table works with `DataFrame` and
`CSV.write`, and there are matching tables for conductor currents and device
power, and plots of the voltage profile and conductor loading: see
[Tabulate, export and plot a result](howto_results.md).

## Next steps

- To learn what the declarations in a case mean, read
  [Buses & terminals](terminals_primer.md) and
  [Anatomy of a case](case_anatomy.md).
- To add PV to this feeder and compare demand and PV scenarios,
  continue with [Developing OPF case families](tutorial_case_development.md),
  which uses the same file.
- To learn how independent solution checks work, read
  [Trust but verify](tutorial_trust_but_verify.md). If your own case does not
  solve, use [Infeasibility diagnosis](tutorial_infeasibility.md).
- For everything else, [Choose your starting point](choose_tutorial.md) lists
  pages by goal.
