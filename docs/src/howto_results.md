# [Tabulate, export and plot a result](@id howto-results)

This page is for readers who have a solved case and want to look at the
answer: which bus is closest to a voltage limit, which conductor is closest
to its rating, how the voltage falls along the feeder. It turns the result
dictionary of [`solve_opf`](@ref) or [`solve_pf`](@ref) into tables, sends
them to a data frame or a CSV file, and plots them.

!!! note "Prerequisites"
    JuMP and Ipopt for the solve. The plots need Plots.jl, or any other
    package that loads RecipesBase. The tables need no extra package. The
    examples solve a four-bus feeder twice; the first solve of a session takes
    a few seconds longer while Julia compiles (see
    [Installation](installation.md)).

The examples use the bundled first-case feeder: a 230 V four-wire cable of
three sections (80, 60 and 60 m) with a load at `near` and one at `far`. To
see the tables change, the second solve multiplies every load by six:

```@example results_howto
using BMOPFTools, JuMP, Ipopt

net = parse_bmopf(joinpath(pkgdir(BMOPFTools), "test", "data",
                           "case_development", "feeder.json"))
optimizer = optimizer_with_attributes(Ipopt.Optimizer, "print_level" => 0, "sb" => "yes")
result = solve_opf(net; optimizer)

heavy = deepcopy(net)
for load in values(heavy["load"])
    load["p_nom"] = 6 .* load["p_nom"]
    load["q_nom"] = 6 .* load["q_nom"]
end
heavy_result = solve_opf(heavy; optimizer)
@assert all(r -> string(r["termination_status"]) in ("OPTIMAL", "LOCALLY_SOLVED"), (result, heavy_result)) # hide
(result["termination_status"], heavy_result["termination_status"])
```

## Find the bus closest to a voltage limit

[`bus_voltage_table`](@ref) returns one row per bus terminal, with the voltage,
the bounds the case declares for it, and `margin`: the distance in volts to the
nearest of those bounds, negative when one is violated. Sort by `margin` to
find the tightest terminal:

```@example results_howto
function tightest(t)
    rows = findall(!ismissing, t.margin)
    i = rows[argmin(t.margin[rows])]
    (bus = t.bus[i], terminal = t.terminal[i], vpn = round(t.vpn[i]; digits = 1),
     vpn_min = t.vpn_min[i], margin = round(t.margin[i]; digits = 1))
end
light, loaded = tightest(bus_voltage_table(net, result)), tightest(bus_voltage_table(heavy, heavy_result))
@assert light.bus == "far" && loaded.bus == "far" && loaded.margin < light.margin # hide
(light, loaded)
```

In both solves the tightest terminal is at `far`, the end of the cable, and the
heavier load takes volts off its margin. The bus `joint` declares no voltage
bounds, so its rows have `margin = missing` and drop out of the search: a bound
the case does not declare is `missing` in every table, never 0 or `Inf`.

## Find the conductor closest to its rating

[`conductor_loading`](@ref) lists the line and switch conductor ends that have
a current rating, sorted by `loading` (current over rating), highest first. The
conductors without a rating are listed apart in `unrated`, so a missing rating
cannot pass for a light loading:

```@example results_howto
c = conductor_loading(heavy, heavy_result)
@assert isempty(c.unrated) && issorted(c.table.loading; rev = true) # hide
@assert c.table.id[1] == "l1" # hide
(id = c.table.id[1], terminal = c.table.terminal[1], side = c.table.side[1],
 cm = round(c.table.cm[1]; digits = 1), i_max = c.table.i_max[1],
 loading = round(c.table.loading[1]; digits = 2), unrated = c.unrated)
```

The first section, `l1`, carries both loads and is the most loaded. The ratings
come from the linecode (90 A per phase and 60 A on the neutral); a rating
declared on the line itself takes precedence, as in the OPF.
[`branch_current_table`](@ref) holds the same rows, unrated ones included and
unsorted.

## Check device power against the case

[`device_power_table`](@ref) gives one row per coil of every load, generator
and IBR, and names the sign convention of each row (`"consumed"` for loads,
`"produced"` for generators and IBRs). The feeder's loads are constant power,
so their solved power must equal what the case declares:

```@example results_howto
d = device_power_table(heavy, heavy_result)
solved = sum(d.p[d.type .== "load"])
declared = sum(sum(l["p_nom"]) for l in values(heavy["load"]))
@assert isapprox(solved, declared; rtol = 1e-6) # hide
(solved_W = round(solved), declared_W = declared)
```

## Export to a data frame or a CSV file

Each table is a NamedTuple of equal-length vectors, which is a Tables.jl column
table. Any Tables.jl sink accepts it without conversion:

```julia
using DataFrames, CSV
df = DataFrame(bus_voltage_table(net, result))
CSV.write("bus_voltages.csv", branch_current_table(net, result))
```

The columns are in SI units (V, A, W, var), as in the result dictionary.
Columns that can be undeclared hold `missing`, which CSV writes as an empty
field.

## Plot the voltage profile and the loading

[`voltage_profile`](@ref) places each phase voltage at its distance from the
source, and `plot` draws it with the declared bounds as grey markers. On a bus
with a neutral, the voltage is phase to neutral and the bounds are the
`vpn_min`/`vpn_max` bounds; the `basis` column of the profile's `table` says
which applies to each row.

```@example results_howto
using Plots
plot(voltage_profile(heavy, heavy_result); size = (640, 360))
savefig("results_voltage_profile.svg"); nothing # hide
```

![Phase-to-neutral voltage against distance from the source for the heavily loaded feeder](results_voltage_profile.svg)

The distance is the shortest sum of declared line lengths from a voltage-source
bus; switches and transformers count as zero length. On a meshed network it is
one of several possible distances. Buses with no path to a source are left
out.

```@example results_howto
plot(conductor_loading(heavy, heavy_result); size = (640, 380))
savefig("results_loading.svg"); nothing # hide
```

![Loading of each rated conductor end, highest first, with a dashed line at the rating](results_loading.svg)

Each bar is one row of the loading table, labeled with the conductor's
identifier, terminal and side, and the dashed line is the rating (1.0). The
paired bars are the two ends of one conductor, which carry almost the same
current. Past 40 bars the labels are left off, and the table gives the order. The recipes only arrange table columns, so to plot anything
else, such as phase-to-ground voltage or a subset of buses, filter the table
and plot its columns directly.

## What the tables leave out

The tables cover bus voltages, line and switch currents, and device power.
They do not include phase-to-phase, sequence or unbalance bounds,
apparent-power ratings (`s_max`) or transformer loading, whose result is
indexed by winding position. [`profile_solution`](@ref) checks all of these;
see [Trust but verify](tutorial_trust_but_verify.md). The full list of columns
is in [Tables and plots](@ref results-tables), and the result dictionary they
read is described in [OPF result dictionary](results.md).
