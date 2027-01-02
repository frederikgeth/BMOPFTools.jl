# Load whose current has no way back

`no-return-path.json` is the minimized witness of `E.INT.NO_RETURN_PATH`. It was written by
hand for this package, with round illustrative values, and derives from no published or
utility case.

A source on terminals 1 to 3 of bus `s` feeds bus `m` through a line of four conductors. The
one load sits between terminals 1 and 4 of `m`. Nothing says that terminal 4 is the neutral:
the case has no `terminal_conventions` and lists no grounded terminal. The solvers hold the
neutral of a source bus at 0 V, but they do not take terminal 4 for one, so conductor 4 ends
at both buses without a connection.

Kirchhoff's current law at `s`, terminal 4, sets the current of conductor 4 to zero. The load
current is the same current, and a constant-power load of 1 kW cannot have it. Either of two
statements repairs the case: terminal 4 listed in `perfectly_grounded_terminals` of `s`, or
declared as the neutral in `terminal_conventions`.

The file is not in a folder with `metadata.toml` because those describe executable contracts
with a `PSK-*` identity, and this data check has none. `test/return_path_finding_tests.jl`
uses it.
