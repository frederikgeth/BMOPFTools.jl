# Global-optimality cases (issue #574)

Two original synthetic dispatch cases, written for this check. In each, a
generator cheaper than the source's import price exports until a
phase-to-ground voltage cap binds, so the optimum is not at a dispatch box.

| Case | Network | Binding limit at the optimum |
|---|---|---|
| `radial3_vmax.json` | single phase, 1 kV source, three buses in a chain, R + jX lines; g2 at b2, g3 at b3 | `v_max` = 1030 V at b3; g3's active power is interior, its reactive power at `q_min` |
| `fourwire2_vmax.json` | three phase, four wire, 230 V source, one 200 m line with a full 4 x 4 coupled impedance; unbalanced wye load and two single-phase generators at b2, neutral earthed at both ends | `v_max` = 245 V on phase 1 of b2; g1's reactive power is interior |

The neutral of every device is perfectly grounded and every device bus has a
voltage floor. That is the domain of the hand-written formulation in
`scripts/global_optimality/hand_opf.jl`, which rejects other input at
intake: it is what bounds
the device currents, so Gurobi's branch-and-bound is finite and its bound
valid. The script computes the global lower bounds that
`test/global_optimality_tests.jl` stores; rerun it after changing a case.
