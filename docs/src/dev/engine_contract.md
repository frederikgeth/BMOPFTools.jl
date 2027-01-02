# Engine contract: network tables and solution arrays

This page is a reference for people who write a power flow or OPF engine for
BMOPFTools that has to handle millions of buses. It lists the tables such an
engine reads, the arrays it returns, and the check that decides whether those
arrays solve the network.

The engine in this package does not use the contract. It reads and writes
dictionaries; see [OPF engine: design and runtime contracts](opf_engine.md).
Everything named here is internal: it is not exported, and it may change until
an engine has used it.

| Step | Call |
|---|---|
| Read a case | `t = BMOPFTools.NetworkTables(net)` |
| Number the coils and windings | `layout = BMOPFTools.SolutionLayout(t)` |
| Allocate the solution | `s = BMOPFTools.NetworkSolution(layout, t)`, every value `NaN` |
| Solve | the engine fills the arrays of `s` |
| Check | `BMOPFTools.equation_residuals(t, s)` |
| Hand over | `BMOPFTools.to_result(t, s)`, for [`profile_solution`](@ref) and [`write_solution`](@ref) |

## Example

A 230 V source feeds a load of 1 kW through a line of 0.1 Ω. The voltage ``V`` at
the load solves ``V (230 - V) / 0.1 = 1000``, so the solution can be written
down without a solver.

```@example contract
using BMOPFTools
const B = BMOPFTools
net = Dict{String,Any}(
    "bus" => Dict{String,Any}(
        "a" => Dict{String,Any}("terminal_names" => ["1", "n"], "perfectly_grounded_terminals" => ["n"]),
        "b" => Dict{String,Any}("terminal_names" => ["1", "n"], "perfectly_grounded_terminals" => ["n"])),
    "voltage_source" => Dict{String,Any}("grid" => Dict{String,Any}("bus" => "a",
        "terminal_map" => ["1", "n"], "v_magnitude" => [230.0, 0.0], "v_angle" => [0.0, 0.0])),
    "linecode" => Dict{String,Any}("lc" => Dict{String,Any}("R_series_1_1" => 0.1, "X_series_1_1" => 0.0)),
    "line" => Dict{String,Any}("ab" => Dict{String,Any}("bus_from" => "a", "bus_to" => "b",
        "linecode" => "lc", "length" => 1.0, "terminal_map_from" => ["1"], "terminal_map_to" => ["1"])),
    "load" => Dict{String,Any}("house" => Dict{String,Any}("bus" => "b", "configuration" => "SINGLE_PHASE",
        "terminal_map" => ["1", "n"], "p_nom" => [1000.0], "q_nom" => [0.0])))
t = B.NetworkTables(net)
s = B.NetworkSolution(B.SolutionLayout(t), t)

V = (230 + sqrt(230^2 - 4 * 0.1 * 1000)) / 2
I = 1000 / V
s.v .= [230, 0, V, 0]                 # nodes a.1, a.n, b.1, b.n
s.i_line_from[1] .= I                 # leaves bus a
s.i_line_to[1] .= -I                  # leaves bus b
s.i_load[1] .= I
s.i_voltage_source[1] .= I
s.i_earth[2] = I                      # returns from earth at the source
s.i_earth[4] = -I                     # and enters earth at the load
B.check_status(B.equation_residuals(t, s))
```

A load current that is 1 A too large breaks two equations: the power of the load
and the balance at both of its terminals.

```@example contract
s.i_load[1] .+= 1
checks = B.equation_residuals(t, s)
Dict(name => B.worst_rows(t, c; n=2) for (name, c) in pairs(checks) if B.check_status(c) === :failed)
```

## Conventions of the tables

- **Rows.** Each element kind is a table, and its rows are numbered from 1 in the
  order of the sorted ids. Transformers are sorted by subtype first. References
  between tables are row numbers (`Int32`), and 0 means no reference.
- **Nodes.** A node is one terminal of one bus. Voltages and limits per terminal
  are found through the node table, and a terminal map is a list of node rows.
- **Units.** Values are in SI units: V, A, W, var, VA, Ω, S, m and radians. Prices
  (`cost`) are in currency per kWh.
- **Absent values.** An absent number is `NaN`, an absent list is empty and an absent
  label is `nothing`. Absent is not zero: an absent limit is no limit, and an
  absent neutral impedance is no connection to earth, while an explicit zero is a
  solid one. The tables do not fill in defaults. The defaults that an engine applies
  are in the tables below.
- **Infinite limits.** An entry of `Inf` in a limit such as `s_max` is no limit.
- **Read-only.** An engine does not change the tables.

A bad reference or a value of the wrong type is refused when the tables are built.
Other faults are not: `NetworkTables` does not check that limits are consistent or
that a matrix is physical. [`analyze`](@ref) does.

## Tables an engine reads

Every column has the name and the meaning of its field in the specification pages.
The columns that belong to the tables themselves are explained here.

### Network

| Table | Structure and equations | Limits and prices |
|---|---|---|
| `bus` ([spec](../spec/bus.md)) | `id`, `node_ptr`: bus `i` owns the nodes `node_ptr[i]:node_ptr[i+1]-1` | `v_min`, `v_max`, `vpn_min`, `vpn_max`, `vpp_min`, `vpp_max`, `vn_max`, `vpos_min`, `vpos_max`, `vneg_max`, `vzero_max`, `vuf_max`, `lvur_max`, `pvur_max`, `va_nom`, `va_diff_min`, `va_diff_max` |
| `node` ([grounding](../spec/grounding.md)) | `bus`, `terminal`, `role` (`PHASE`, `NEUTRAL` or `EARTH`), `grounded` | |
| `line` ([spec](../spec/line.md)) | `id`, `bus_from`, `bus_to`, `terminal_map_from`, `terminal_map_to`, `linecode`, `inline`, `length` | `i_max`, `s_max`, `va_diff_min`, `va_diff_max` |
| `impedance` ([spec](../spec/impedance.md)) | `id`, `R_series`, `X_series`, `G_from`, `B_from`, `G_to`, `B_to` | `i_max`, `s_max` |
| `switch` ([spec](../spec/switch.md)) | `id`, `bus_from`, `bus_to`, `terminal_map_from`, `terminal_map_to`, `open_switch` | `i_max`, `s_max` |
| `shunt` ([spec](../spec/shunt.md)) | `id`, `bus`, `terminal_map`, `G`, `B` | |
| `capacitor` ([spec](../spec/capacitor.md)) | `id`, `bus`, `terminal_map`, `configuration`, `q_rated`, `v_nom` | |

- The bus also has `v_declared`, `longitude` and `latitude`, which no equation uses.
- The entries of `v_min`, `v_max`, `vpn_min` and `vpn_max` belong to the phase nodes
  of the bus in node order (`phase_nodes(t, i)`).
- `linecode` and `inline` are rows of `impedance`. A line with an `inline` row that
  has a series matrix uses it as the total of the line. Otherwise it uses the
  `linecode` row, in Ω/m and S/m, times `length`; an absent `length` is 1 m.
- A limit on the line replaces the one of its line code.
- A switch is open only if `open_switch` is `true`.

### Transformers

| Table | Structure and equations | Limits and ratings |
|---|---|---|
| `transformer` ([spec](../spec/transformer.md)) | `id`, `subtype`, `bus_from`, `bus_to`, `terminal_map_from`, `terminal_map_to`, `v_nom_from`, `v_nom_to`, `r_series`, `x_series`, `r_series_from`, `x_series_from`, `r_series_to`, `x_series_to`, `r_series_to_2`, `x_series_to_2`, `r_neutral_from`, `x_neutral_from`, `r_neutral_to`, `x_neutral_to`, `g_no_load`, `b_no_load`, `tap`, `tap_ratio`, `connection`, `regulator_type` | `s_rating`, `i_max_from`, `i_max_to`, `tap_min`, `tap_max`, `tap_ratio_min`, `tap_ratio_max` |
| `n_winding` ([spec](../spec/transformers/n_winding.md)) | `id`, `winding_ptr`, `x_sc`, `g_no_load`, `b_no_load` | `s_rating` |
| `winding` | `bus`, `terminal_map`, `configuration`, `v_nom`, `r_winding`, `r_neutral`, `x_neutral`, `delta_roll` | `i_max`, `s_max` |

- `transformer` holds the subtypes with two buses. `n_winding` holds the others: unit
  `i` owns the rows `winding_ptr[i]:winding_ptr[i+1]-1` of `winding`.
- `x_sc[i]` lists the winding pairs in the order 1–2, 1–3, …, 2–3, ….
- The tap is an unknown where the case gives a range (`tap_min` and `tap_max`, or
  `tap_ratio_min` and `tap_ratio_max`).

### Devices

| Table | Structure and equations | Limits and prices |
|---|---|---|
| `voltage_source` ([spec](../spec/source.md)) | `id`, `bus`, `terminal_map`, `configuration`, `v_magnitude`, `v_angle` | `p_min`, `p_max`, `q_min`, `q_max`, `cost` |
| `load` ([spec](../spec/load.md)) | `id`, `bus`, `terminal_map`, `configuration`, `model`, `p_nom`, `q_nom`, `v_nom`, `alpha_z`, `alpha_i`, `alpha_p`, `beta_z`, `beta_i`, `beta_p`, `gamma_p`, `gamma_q` | |
| `generator` ([spec](../spec/generator.md)) | `id`, `bus`, `terminal_map`, `configuration` | `p_min`, `p_max`, `q_min`, `q_max`, `s_max`, `i_max`, `cost` |
| `ibr` ([spec](../spec/ibr.md)) | `id`, `bus`, `terminal_map`, `topology`, `prime_mover`, `control_profile`, `voltage_aggregation`, `grid_forming`, `r_filter`, `x_filter`, `b_filter_shunt`, `v_ref_internal`, `dc_link_coupled`, `dc_bus`, `dc_terminal_map`, `dc_control`, `dc_v_set`, `dc_p_ref`, `dc_droop`, `dc_deadband` | `s_max`, `i_max`, `p_min`, `p_max`, `q_min`, `q_max`, `p_avail`, `p_dc_min`, `p_dc_max`, `cost` |
| `control_profile` ([spec](../spec/control-profile.md)) | `id`, `priority`, `volt_var`, `volt_watt`, `power_factor` | |

- An IBR is an inverter-based resource. An absent `topology` is `FOUR_LEG`, an absent
  `configuration` is `WYE`, and an absent load `model` is `constant_power`.
- `volt_var`, `volt_watt` and `power_factor` are tables with one row per profile. Read
  a row only if its `declared` is `true`.

### Direct current

| Table | Structure and equations | Limits |
|---|---|---|
| `dc_bus` ([spec](../spec/dc/dc_network.md)) | `id`, `node_ptr`, `v_dc_nom` | `v_dc_min`, `v_dc_max`, `vdc_ln_min`, `vdc_ln_max`, `vdc_ll_min`, `vdc_ll_max` |
| `dc_node` | `dc_bus`, `terminal`, `pole`, `grounded` | |
| `dc_branch` | `id`, `dc_bus_from`, `dc_bus_to`, `terminal_map_from`, `terminal_map_to`, `r` (Ω, the total of each conductor) | `i_max`, `p_max` |
| `dc_grounding` | `id`, `dc_bus`, `terminal` (a row of `dc_node`), `r` | |
| `dc_load`, `dc_source` | `id`, `dc_bus`, `terminal_map`, `p` | `p_min`, `p_max` (source only) |

### What is not a column

- `extras` holds, by `(table, row)`, the fields that no column has. No equation or
  limit in the schema needs it, so an engine that finds a field there it does not
  know can ignore it.
- `document` holds the top-level blocks that are not elements. An engine needs one of
  them: `terminal_conventions`, which `node.role` and `SolutionLayout` already apply.

## The solution arrays

`NetworkSolution` holds the primal point of the
[solution exchange file](../solution_file_reference.md#The-primal-block) and nothing
that can be derived from it. Voltages are in V to earth, currents in A. AC values are
`ComplexF64`; DC values and taps are `Float64`. `NaN` means not reported.

`a[i]` is the list of entry `i` of an array with lists, and `a.val` holds all lists
end to end.

| Array | One value per | Meaning |
|---|---|---|
| `v` | node | voltage |
| `i_earth` | node | current from earth into the node; read only where `layout.earthed` |
| `i_line_from[i]`, `i_line_to[i]` | conductor of line `i` | total current that leaves the bus into that end, shunt part included |
| `i_switch[i]` | conductor of switch `i` | current that leaves the from-bus |
| `i_load[i]` | coil of load `i` | current drawn at the positive node and returned at the negative one |
| `i_generator[i]`, `i_ibr[i]`, `i_voltage_source[i]` | coil of device `i` | current injected at the positive node and taken from the negative one |
| `i_transformer_from[i]`, `i_transformer_to[i]` | winding current of transformer `i` | current into the winding, see below |
| `i_winding[j]` | winding current of row `j` of `winding` | the same |
| `tap[i]` | tap of transformer `i` | the solved `tap`, or `tap_ratio` of a regulator (two for `open_delta_regulator`); `NaN` where the case fixes it |
| `v_dc` | DC node | voltage |
| `i_dc_branch[i]` | conductor of DC branch `i` | current from the from-bus to the to-bus |
| `document` | – | a dictionary with `termination_status`, `primal_status`, `objective`, `solve_time` and the other scalar entries of the [result dictionary](../results.md) |

### Numbering

`SolutionLayout` fixes the numbering, so an engine does not work it out again.

**Coils.** `layout.load`, `layout.generator`, `layout.ibr` and
`layout.voltage_source` each have `ptr`, `positive` and `negative`. Device `i` owns the
coils `ptr[i]:ptr[i+1]-1`; coil `c` lies between node `positive[c]` and node
`negative[c]`, where 0 is earth.

| Device | Coils |
|---|---|
| `WYE` load or generator, `FOUR_LEG` IBR, voltage source | each phase terminal to the neutral of the terminal map; to earth without one |
| `SINGLE_PHASE`, or `DELTA` with two terminals | first terminal to second |
| `DELTA` or `THREE_LEG` with three terminals | each terminal to the next, the last to the first |

A voltage source without a neutral in its map returns through the neutral of its bus, if
that has one. A load has a coil for each entry of `p_nom`.

**Windings.** `transformer_from_ptr`, `transformer_to_ptr` and `winding_ptr` give the
number of winding currents of each side, and `tap_ptr` the number of taps. The order
and the exact quantity follow the subtype:

| Subtype | Reported current |
|---|---|
| `single_phase`, `single_phase_autotransformer`, `open_delta_regulator`, `n_winding` | coil current without excitation |
| `wye_delta`, `delta_wye` | terminal current without excitation |
| `center_tap` | terminal current with excitation |

Excitation is the no-load current of `g_no_load` and `b_no_load`. The current is
positive into the dotted end of the winding and never includes the earth branch of
the neutral impedance.

**Earthed nodes.** `earthed` marks the nodes at zero voltage that exchange current with
earth: terminals that are perfectly grounded, transformer neutrals with a neutral
impedance of zero, and the neutral of every bus with a voltage source. An engine
reports `i_earth` at each of them.

### What the arrays do not hold

- Magnitudes, powers, losses and loadings. They follow from the arrays, and
  [`profile_solution`](@ref) computes the ones it checks.
- Dual values and prices.
- The currents of DC converters, loads, sources and groundings.
- Slack currents of a feasibility problem and the injections of a custom formulation.
  A result with `custom_injection` is refused. The nodal balance fails for a result
  with nonzero slack currents, because they are not part of the network.

`SolutionLayout` refuses two transformers of different subtypes with one id, because
the result dictionary cannot tell them apart.

## The residual check

`equation_residuals(t, s)` evaluates the equations of the network at the reported
values. Each check has one row per equation with a residual and a tolerance:

| Check | Equation | Unit | Tolerance settings |
|---|---|---|---|
| `nodal_balance` | currents of lines, shunts, capacitors and transformers at the reported voltages, against the reported device, switch and earth currents | A | `kcl_abs`, `kcl_rtol`, `current_resolution_rtol`, `current_resolution_A` |
| `line_currents` | reported end currents against the line equations | A | `branch_current_abs`, `branch_current_rtol`, `current_resolution_rtol`, `current_resolution_A` |
| `transformer_currents`, `winding_currents` | reported winding currents against the transformer equations at the reported tap | A | the same |
| `closed_switches`, `ideal_lines`, `regulator_bonds` | equal voltages at both ends of a closed switch, a line conductor without impedance, and the common terminals of a regulator | V | `connection_voltage_abs`, `connection_voltage_rtol` |
| `open_switches` | no current | A | `branch_current_abs` |
| `load_power` | active and reactive power of each load coil against its load model at the reported voltage | VA | `load_residual_abs`, `load_residual_rtol`, `power_resolution_W` |
| `earthed_voltages` | zero voltage at the earthed nodes | V | `bound_violation_abs` |
| `source_voltages` | voltage of the source terminals against `v_magnitude` and `v_angle` | V | `bound_violation_abs`, `bound_violation_rtol` |
| `dc_ohm` | voltage drop of each DC branch conductor | V | 0.1 % of the voltage, not a setting |

The settings are in the `[solution]` section of the configuration
([reference](../config_reference.md)). A relative tolerance applies to the sum of the
magnitudes of the terms in a current equation, to the larger voltage in a voltage
equation, and to the apparent power of the load coil. A current row that is within that
tolerance passes only if its residual is also small against the physical current
([how a current row is judged](../results.md)); otherwise its tolerance is `NaN` and it
is not assessed. The same holds for a load row whose residual exceeds the relative part
by more than `power_resolution_W`. [`profile_solution`](@ref) uses the same
settings.

`check_status` returns `:failed` if a residual exceeds its tolerance, else
`:indeterminate` if a row could not be assessed, else `:passed`. A row is not assessed
when a value it needs is `NaN`, or when the voltages do not determine the current, as
for a line without impedance, or do not resolve it, as for rounded voltages across a
very low impedance. An engine that reports every value can therefore still get
`:indeterminate` on a network with such a line.

### What a pass means

A pass says that the arrays satisfy the listed equations at the stated tolerances. It
does not cover:

- operating limits, device limits and the control laws of IBRs;
- the objective, and whether the point is optimal;
- the current balance of the DC network and the power balance of its converters.

[`profile_solution`](@ref) checks limits, laws and the objective from the dictionary of
`to_result`. The balance of a DC node with a converter, load or source needs currents
that the arrays do not hold.

### Evidence

`test/network_solution_tests.jl` compares the check with a closed-form feeder, in which
an error of known size has a known residual, and with `profile_solution`: on every
network of `test/data/pf_comparison`, solved and then with every value changed by about
0.1 %, both give the same number of failed rows and the same worst residuals. The line
stamps, transformer equations and tolerances are shared code, so that comparison shows
that the arrays are read correctly and not that the equations are right. The evidence
for the equations is the comparison with OpenDSS in
[Verification methods & evidence](../validation.md).
