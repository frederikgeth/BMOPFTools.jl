# OPF solution exchange file

This page is a reference for the OPF solution exchange file, format
`BMOPFTools.opf_solution/1`: a strict JSON file that stores one solution of a
multiconductor OPF case so that it can be exchanged between tools and checked
against its case. It plays the role that the `.sol` files of the QPLIB
library play for quadratic programs. Read it if you write solutions from your
own solver for BMOPFTools to check, or if you store and exchange solutions.

The file holds what a solver claims, bound to the case by a fingerprint.
[`profile_solution`](@ref) checks it against the case at stated tolerances.
A file that passes those checks is evidence that the reported point satisfies
the checked equations and limits at those tolerances; it is not a certificate
of feasibility or optimality.

The JSON Schema is `schemas/opf-solution.schema.json` in the package.
[`write_solution`](@ref) and [`read_solution`](@ref) validate every file
against it.

## Writing and reading a file

[`write_solution`](@ref) converts the result dictionary of
[`solve_opf`](@ref) (see [OPF result dictionary](results.md)) to an exchange
file, and [`read_solution`](@ref) reads it back. The round trip is exact:
every float reads back to the same Float64.

```@example solution_file
using BMOPFTools, JuMP, Ipopt
net = parse_bmopf(joinpath(pkgdir(BMOPFTools), "test", "data",
                           "case_development", "feeder.json"))
result = solve_opf(net; optimizer = optimizer_with_attributes(Ipopt.Optimizer,
                                                              "print_level" => 0))
path = joinpath(mktempdir(), "feeder.sol.json")
write_solution(result, path)
back = read_solution(path)
@assert isequal(back, result)
sort(collect(keys(solution_document(result))))
```

A result that carries no `provenance` block, such as one from another solver
read with [`read_result`](@ref), is bound to its case when you pass the case:
`write_solution(result, path; case = net)`. Pass `tolerances` (a dictionary
of the tolerances the producer states) and `solver_version` to record them.
[`solution_document`](@ref) returns the document as a dictionary instead of
writing it.

## File layout

The top-level object has these fields:

| Field | Required | Content |
|---|---|---|
| `format` | yes | `"BMOPFTools.opf_solution/1"`: the format and its major version |
| `case` | yes | `sha256`, `hash_method` and `t_index`: the fingerprint of the solved snapshot ([`BMOPFTools.case_sha256`](@ref)), its method (`"BMOPFTools.case_sha256/3"`) and the snapshot of a time-series case |
| `problem` | yes | `"opf"`, `"power_flow"`, `"feasibility_opf"`, or a producer-defined name |
| `objective` | yes | `kind` and `value`: the claimed objective value and which objective it is. `"generation_cost"` is the default cost rate, ``\sum_k c_k P_k / 1000`` over the priced coils, which the profiler recomputes; any other kind is reported and not recomputed |
| `producer` | yes | `package` (`name`, `version`), `solver` (`name`, `version`, `options`), and optionally `tolerances`, `solve_time_s` and `settings` (such as the scaling mode) |
| `claim` | yes | `termination_status`, `primal_status`, `result_count` and `feasible`, as the solver reported them |
| `primal` | yes | The minimal primal point (below) |
| `derived` | no | Derived and solver-reported quantities, in the layout of the result dictionary |
| `duals` | no | Constraint duals in the layout of [`opf_physical_duals`](@ref), with their sign convention in `convention` |
| `evidence` | no | `global_bound`: a lower bound on the global optimum, in the layout of [`BMOPFTools.global_bound_to_dict`](@ref) |
| `writer` | no | `name` and `version` of the package that wrote the file |

`claim` is what the solver reported, not what was verified. `feasible` is
`true` when the solver reported a feasible or nearly feasible primal point.

### The primal block

The primal block holds what a checker needs to recompute the circuit
equations of the case: the voltage of every terminal and every current that
the network admittance matrix does not determine. It is keyed by component id
and then by terminal, coil or conductor, exactly as the
[result dictionary](results.md) is, with the same units (V, A) and sign
conventions. Every record has exactly the fields below; a record with a
missing or an extra field is refused.

| Family | Keys | Fields |
|---|---|---|
| `bus` (required) | bus id, terminal | `vr`, `vi`: voltage to earth |
| `line` | line id, from-side terminal | `cr_fr`, `ci_fr`, `cr_to`, `ci_to`: total end currents, series plus shunt half-section, leaving each bus |
| `switch` | switch id, from-side terminal | `cr`, `ci`: current leaving the from-bus |
| `ground` | bus id, terminal | `cg_r`, `cg_i`: current from earth into a perfectly grounded terminal |
| `load` | load id, coil | `crd`, `cid`: coil current drawn |
| `generator` | generator id, coil | `crg`, `cig`: coil current injected |
| `ibr` | IBR id, coil | `cri`, `cii`: coil current injected (pair current for `THREE_LEG`) |
| `voltage_source` | source id, coil | `cr`, `ci`: coil current injected |
| `transformer` | transformer id, side (`fr`, `to`, or `w1` to `wN`), position | `cr`, `ci`: winding current; and at the transformer level `tap` or `tap_ratio` where the tap was a decision variable |
| `dc_bus` | DC bus id, terminal | `v_dc`: pole voltage to earth |
| `dc_branch` | DC branch id, conductor | `i_dc`: conductor current |

Coil keys follow the device's configuration as in the result dictionary: the
phase terminal of a wye coil, the first terminal of a delta pair.

### Derived quantities

`derived` holds everything else a result dictionary carries: voltage and
current magnitudes, device powers (`pd`, `qd`, `pg`, `qg`, `ps`, `qs`),
`losses`, `capacitor` records, transformer coil apparent powers, the
optimization profile and the start values. It uses the layout of the result
dictionary, and a reader merges it over the primal block. It is optional: a
third-party solver may write only the primal block.

## Strict JSON

The file is strict JSON ([RFC 8259](https://www.rfc-editor.org/rfc/rfc8259)):

- A value that is not available is `null`. `NaN` and `Infinity` tokens are
  refused, and the writer turns a non-finite value into `null`.
- A file whose `claim.feasible` is `true` must give every primal value as a
  finite number. The writer refuses to write a claimed-feasible result with a
  non-finite primal value, and the reader refuses such a file.
- A float is written as the shortest decimal that reads back to the same
  Float64, with a fraction or an exponent (`1.0`, `-0.0`, `2.5e-7`), and
  [`read_solution`](@ref) reads a number with a fraction or exponent as a
  Float64 and one without as an integer. A duplicated object key is refused.
- Object keys are written sorted, so the same solution gives the same bytes.

## Checking a file

[`profile_solution`](@ref) accepts the path of an exchange file, as do
[`execute_solution_verification`](@ref), the `verify-solution` command of
`bin/bmopf` and the `bmopf_verify_solution` tool of `bin/bmopf-mcp`
([JSON execution & recipes](execution_interface.md)). They read the file with
[`read_solution_or_result`](@ref), which also accepts a result written by
[`write_result`](@ref).

A file with only the primal block is checked as follows:

- The recomputed circuit equations (Kirchhoff's current law per terminal,
  line end and transformer winding currents, ideal connections, open switches) read only primal
  values and are assessed in full.
- Device powers are computed from the reported voltages and currents,
  ``P + jQ = \Delta V \cdot \overline{I}``, so the setpoint, limit and
  objective checks are assessed on the primal point. The `device_power`
  check, which compares a supplied power with ``\Delta V \cdot \overline{I}``,
  has nothing to compare and is reported as not assessed.
- The aggregate power balance compares supplied loss totals and capacitor
  powers with the flows. Without them it is reported as not assessed, and the
  missing totals are listed in its reason and under
  `report.results[:solution]["derived_not_supplied"]`.
- Transformer apparent-power limits read the coil apparent powers `s` and
  caps `s_max` of the derived block. Without them those limits are not
  assessed, which leaves the declared-bounds check indeterminate on a case
  with capped transformers.

A not-assessed check reduces the coverage that the verdict reports; it is
never counted as passed. These two have nothing to compare, so they leave the
verdict alone; a row that applies and cannot be assessed makes it
[`indeterminate`](@ref results-unassessed-rows). The two-bus feeder below has a 1,000 V source, a
0.5 Ω line and a 100 kW load. Its operating point has a closed form: the load
voltage is the high root of ``(V_s - V)/R = P/V``. A file with only the
primal block passes every assessed check:

```@example solution_file
two_bus = parse_bmopf("""
{"bus":{"src":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]},
        "load":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]}},
 "voltage_source":{"vs":{"bus":"src","terminal_map":["1"],"v_magnitude":[1000.0],
     "v_angle":[0.0],"cost":[0.2]}},
 "linecode":{"lc":{"R_series_1_1":0.5,"X_series_1_1":0.0}},
 "line":{"l1":{"bus_from":"src","bus_to":"load","terminal_map_from":["1"],
     "terminal_map_to":["1"],"linecode":"lc","length":1.0}},
 "load":{"ld":{"bus":"load","terminal_map":["1","n"],"configuration":"SINGLE_PHASE",
     "p_nom":[100000.0],"q_nom":[0.0]}}}
"""; from_string = true)

V = (1000 + sqrt(1000^2 - 4 * 0.5 * 100e3)) / 2   # load voltage (V)
I = 100e3 / V                                     # load current (A)
minimal(v_load) = """
{"format": "BMOPFTools.opf_solution/1",
 "case": {"sha256": "$(BMOPFTools.case_sha256(two_bus))",
          "hash_method": "BMOPFTools.case_sha256/3", "t_index": 1},
 "problem": "opf",
 "objective": {"kind": "generation_cost", "value": $(0.2 * 1000 * I / 1000)},
 "producer": {"package": {"name": "my_solver", "version": "1.0"},
              "solver": {"name": "my_solver", "version": "1.0", "options": {}}},
 "claim": {"termination_status": "LOCALLY_SOLVED", "primal_status": "FEASIBLE_POINT",
           "feasible": true},
 "primal": {
   "bus": {"src": {"1": {"vr": 1000.0, "vi": 0.0}, "n": {"vr": 0.0, "vi": 0.0}},
           "load": {"1": {"vr": $(v_load), "vi": 0.0}, "n": {"vr": 0.0, "vi": 0.0}}},
   "line": {"l1": {"1": {"cr_fr": $(I), "ci_fr": 0.0, "cr_to": $(-I), "ci_to": 0.0}}},
   "load": {"ld": {"1": {"crd": $(I), "cid": 0.0}}},
   "voltage_source": {"vs": {"1": {"cr": $(I), "ci": 0.0}}},
   "ground": {"src": {"n": {"cg_r": $(I), "cg_i": 0.0}},
              "load": {"n": {"cg_r": $(-I), "cg_i": 0.0}}}}}
"""
report = profile_solution(two_bus, read_solution(minimal(V); from_string = true))
verdict = report.results[:verdict]
outcome(id) = only(filter(c -> c["id"] == id, verdict["checks"]))["outcome"]
@assert verdict["status"] == "checks_passed"
@assert outcome("terminal_kcl") == "passed" && outcome("device_power") == "not_assessed"
[(id, outcome(id)) for id in ("terminal_kcl", "line_end_currents",
    "load_setpoints_and_models", "device_power", "aggregate_power_balance",
    "objective_value")]
```

The same file with the load voltage 0.5 V off fails. The line now draws
0.5 V / 0.5 Ω = 1 A more than the reported currents, at the load terminal and
at the line's end, and the load's power, computed from the reported voltage
and current, misses its setpoint:

```@example solution_file
bad = profile_solution(two_bus, read_solution(minimal(V + 0.5); from_string = true))
@assert bad.results[:verdict]["status"] == "failed"
bad.results[:verdict]["feasibility"]["failing_codes"]
```

## Case binding

The file names its case by fingerprint. [`profile_solution`](@ref) compares
it with the case it is given and reports `case_binding` as `matched` or
`mismatch`, with `W.SOL.CASE_MISMATCH` for a mismatch.
`read_solution(path; case = net)` refuses a file whose fingerprint differs
from that of `net`, with an `ArgumentError`.

The fingerprint covers the case content without its `meta` block. A case from
[`parse_bmopf`](@ref) or [`from_dss`](@ref) keeps its fingerprint when it is
written with [`write_bmopf`](@ref) and read again: key order, number types (`1`
and `1.0`) and the sign of zero do not count, and terminal roles that the case
leaves out are filled in first, as `write_bmopf` does. Writing with
`include_coordinates = false` removes content and changes the fingerprint.
[`BMOPFTools.case_sha256`](@ref) lists the exceptions: cases that `write_bmopf`
stores as another case, such as a bus whose `neutral_terminal` is not the
neutral its terminal names and roles give.

`hash_method` names the rule that made the fingerprint, and its number changes
whenever the same case can hash differently. New files use
`BMOPFTools.case_sha256/3`. A file made with another method is treated as follows:

| Method in the file | Supplied case | `profile_solution` | `read_solution(path; case)` and `solution_document(result; case)` |
|---|---|---|---|
| `/3` | same fingerprint | `matched` | accepted |
| `/3` | other fingerprint | `mismatch`, `W.SOL.CASE_MISMATCH` | `ArgumentError` |
| `/2` | same fingerprint under `/2` | `matched`; `reason` names the older method | accepted; `solution_document` records the `/3` fingerprint |
| `/2` | other fingerprint under `/2` | `unbound`, `W.SOL.CASE_UNCONFIRMED` | `ArgumentError` that names both methods |
| any other, or none | not compared | `unbound`, `W.SOL.CASE_UNCONFIRMED` | `ArgumentError` |

A different `/2` fingerprint does not show that the case is another one.
Method `/2` hashed the sign of zero, which [`parse_bmopf`](@ref) drops, so a case
with a negative zero got another fingerprint after it was written and read.
[`from_dss`](@ref) produces such zeros in the core shunts of transformers.

A `/2` match has one gap: the method did not hash a bus's `neutral_terminal`.
Two cases that differ only in a `neutral_terminal` that overrides the derived
neutral match the same `/2` file, although they are different circuits.
`solution_document(result; case)` then records the `/3` fingerprint of the case
it is given, so the new file shows a plain match. Before you rebind an older
solution of a case that uses `neutral_terminal` this way, check that the case is
the one that was solved, or solve it again.

A global bound in the file is used only when the result is bound to the case.
A file reads without `case` whatever its method. To bind a solution that cannot
be confirmed, solve the case again.

## What a checked file establishes

A file that passes [`profile_solution`](@ref) at its stated tolerances
shows that the reported primal point satisfies the checked circuit equations,
declared limits and setpoints of the bound case within those tolerances, and
that the claimed generation-cost objective is the cost of the reported
dispatch. It does not show that the point is optimal, locally or globally:
duals and a global bound in the file are supplied evidence, read and
cross-checked but not re-derived (see
[Verification report fields](@ref results-verification) and
[Global lower bounds](@ref global-bounds)). Checks that are not assessed are
listed in the verdict's `coverage`.

The format is versioned by the major version in `format`. A reader refuses a
major version it does not know. The format is defined by this package; it is
not part of the BMOPF data specification.
