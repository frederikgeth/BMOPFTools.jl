# Neutrals and corners that no label declares

Original synthetic cases for the roles that `augment_case` gives to conductors
(issue #960). None has `terminal_conventions`, and the neutral is called `4` (or
`2`), so only the circuit shows what it is. Each has a 7200 V source per phase
and 7200/240 V single-phase units, 12470/240 V in the last.

| File | Connection | Role of the earthed low-voltage terminal |
|---|---|---|
| `one_unit_bonded.json` | One unit, both neutrals earthed and joined by a line | neutral |
| `three_units.json` | Wye-wye bank of three units, both neutrals earthed | neutral |
| `open_wye.json` | Two of those units | neutral |
| `common_neutral.json` | One unit behind a four-wire line; the low-voltage neutral is earthed only through its bond to the line's | neutral |
| `two_wire.json` | One unit; terminals `1` and `2`, `2` earthed | neutral, although `2` is a phase name |
| `open_delta_corner.json` | Two units across phases, `4` earthed where they meet | delta corner, a phase |

`test/voltage_bound_nominals_tests.jl` checks the bounds against the nameplate
voltages, and `test/voltage_bound_feasibility_tests.jl` solves each case with them.
