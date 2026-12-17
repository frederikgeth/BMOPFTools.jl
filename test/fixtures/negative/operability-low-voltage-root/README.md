# A regular root that is not connected to no load

One source, one line (Z = 0.5 + 0.3j Ω) and a constant-power load of
10 kW + 4 kvar at 230 V. The load-flow equations have two roots, both in
closed form. `result-low-root.json` holds the low-voltage root: it solves the
equations, its Jacobian is regular, and the Newton–Kantorovich test finds it
locally unique. Yet the fixed-point certificate around the no-load voltage
excludes it, so it is not the solution connected to no load
(`W.SOL.OPERABILITY_OUTSIDE_CERTIFIED_REGION`). `result-high-root.json`, the
other root, is certified (`I.SOL.OPERABILITY_NO_LOAD_CONNECTED`).

The case and both results were written from the closed-form roots
m² = ((V0² − 2c) ± √((V0² − 2c)² − 4|Z|²|S|²))/2, c = Re(Z S̄), and
V = (m² + Z̄ S)/V0, with the test helpers of `test/operability_tests.jl`.
