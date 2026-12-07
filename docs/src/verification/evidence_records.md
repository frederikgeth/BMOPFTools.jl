```@meta
EditURL = "../../../knowledge/validation_matrix.toml"
```

# [Evidence records](@id evidence-records-page)

A few checks of the [evidence matrix](@ref validation-matrix) carry a full
record: the question they answer, where the expected value comes from, the
plausible wrong interpretation the fixture is built against, whether the
cited assertions reject it, and the control that runs it. Each record answers
four review questions: what mistake does this catch, on which circuit, which
calculation produced the reference, and did the comparison run.

This page is generated from
[`knowledge/validation_matrix.toml`](https://github.com/frederikgeth/BMOPFTools.jl/blob/f6db115e28776ef32d1d4586b0fdf22ac610d67a/knowledge/validation_matrix.toml)
when the documentation is built. Test sets and fixtures are linked at commit
`f6db115e2`, the revision this page documents.

## [`unequal-kva-winding-base`](@id record-unequal-kva-winding-base)

*n-winding transformer, wye and delta windings*

- **Question.** On which kVA base is the %R of a winding with a smaller rating than winding 1 expressed?
- **Assertions.** `test/powerio_numerical_tests.jl`: [`Unequal winding rating discrepancy against OpenDSS (#356)`](https://github.com/frederikgeth/BMOPFTools.jl/blob/f6db115e28776ef32d1d4586b0fdf22ac610d67a/test/powerio_numerical_tests.jl#L5)
- **Fixtures.** [`pf_3wdg_unequal_kva.dss`](https://github.com/frederikgeth/BMOPFTools.jl/blob/f6db115e28776ef32d1d4586b0fdf22ac610d67a/test/data/pf_comparison/pf_3wdg_unequal_kva.dss)
- **Observable.** primitive admittance matrix; complex node voltages (S, V), within 1e-6 relative on the matrix; 2.0 V absolute or 3e-3 relative on node voltages
- **Expected value.** recomputed live by the reference tool at test time
- **Reference.** OpenDSS, through OpenDSSDirect.jl: CktElement.YPrim() and the solved node voltages
- **Data path.** The deck is imported with from_dss; OpenDSS solves the same deck. The primitive admittance is compared entry by entry after permuting to the same node order.
- **Shared by both sides.** Both sides read the same deck. The test also rebuilds winding 3's resistance by hand from the declared %R, voltage and winding 1's rating.
- **Alternative.** Each winding's %R on that winding's own rating (5 MVA for winding 3) instead of on winding 1's rating (20 MVA). Rejected by the cited assertions; run in [`Unequal winding rating discrepancy against OpenDSS (#356)`](https://github.com/frederikgeth/BMOPFTools.jl/blob/f6db115e28776ef32d1d4586b0fdf22ac610d67a/test/powerio_numerical_tests.jl#L5).
- **Controls observe.** The primitive admittance rejects the alternative by more than 1e-3 relative (the importer's reading agrees within 1e-6). The voltage comparison does not: run against the same OpenDSS voltages, the alternative passes the 2 V tolerance with a worst error of 0.14 V, while the importer's reading agrees within 0.7 mV.
- **Shows.** rejects the named alternative
- **Runs.** in CI
- **Open.** The voltage comparison fails to reject the alternative because its tolerance (2 V) is set far above the observed agreement (0.7 mV); a tolerance derived from the agreement would reject it. Which tolerance this import comparison should carry is open, and so is the physical question: the importer follows OpenDSS, and whether nameplate data from other sources mean each winding's own rating is not settled here.

## [`g1-phase-to-neutral-limit`](@id record-g1-phase-to-neutral-limit)

*Network limits: voltage, angle, sequence, current, power*

- **Question.** Does the phase-to-neutral limit measure the voltage across the customer connection, phase to neutral, rather than phase to ground?
- **Assertions.** `test/pmd_opf_bounds_tests.jl`: [`G1: vpn_max binds — der_m 27 kW (box), der_e 3.3943 kW, |Vpn|=240 V`](https://github.com/frederikgeth/BMOPFTools.jl/blob/f6db115e28776ef32d1d4586b0fdf22ac610d67a/test/pmd_opf_bounds_tests.jl#L268)
- **Fixtures.** [`G1_vpn_max.json`](https://github.com/frederikgeth/BMOPFTools.jl/blob/f6db115e28776ef32d1d4586b0fdf22ac610d67a/test/data/pmd_bounds/G1_vpn_max.json)
- **Observable.** phase-to-neutral voltage magnitude at the end bus, recomputed from the complex voltages (V), within 0.01 V absolute
- **Expected value.** derived (a closed form, or the limit or law itself)
- **Reference.** The expected value is the 240 V limit of the fixture itself.
- **Data path.** One JSON fixture, read by this package's parser.
- **Shared by both sides.** The neutral is earthed only at the source, so at the optimum the phase-to-neutral magnitude is 240 V, the phase-to-ground magnitude 229.77 V and the neutral 19.53 V. The control asserts only margins (5 V, 1 kW) beyond G1's values, not the values it lands on. The generator der_m sits at its dispatch box at the optimum, so the target limit is not the only active constraint.
- **Alternative.** The limit applied phase to ground, as a three-wire model or a fixture with a grounded neutral would impose it. Rejected by the cited assertions; run in [`G1 control: no limit, or a phase-to-ground cap, moves the optimum`](https://github.com/frederikgeth/BMOPFTools.jl/blob/f6db115e28776ef32d1d4586b0fdf22ac610d67a/test/pmd_opf_bounds_tests.jl#L304).
- **Shows.** rejects the named alternative
- **Runs.** in CI

## [`w1-shunted-line-current`](@id record-w1-shunted-line-current)

*Network limits: voltage, angle, sequence, current, power*

- **Question.** Does a line current rating apply to the total current at each end, shunt included?
- **Assertions.** `test/pmd_opf_bounds_tests.jl`: [`W1: line i_max with shunt binds — |I_fr|=25 A, der_m 24 kW, der_e 8.5463 kW`](https://github.com/frederikgeth/BMOPFTools.jl/blob/f6db115e28776ef32d1d4586b0fdf22ac610d67a/test/pmd_opf_bounds_tests.jl#L518), [`W1 reconstruction: end currents from voltages, impedance and shunt`](https://github.com/frederikgeth/BMOPFTools.jl/blob/f6db115e28776ef32d1d4586b0fdf22ac610d67a/test/pmd_opf_bounds_tests.jl#L555)
- **Fixtures.** [`W1_imax_shunt.json`](https://github.com/frederikgeth/BMOPFTools.jl/blob/f6db115e28776ef32d1d4586b0fdf22ac610d67a/test/data/pmd_bounds/W1_imax_shunt.json)
- **Observable.** current magnitude at each end of the rated line, rebuilt from the terminal voltages, the series impedance and the from-side shunt (A), within 0.01 A absolute
- **Expected value.** derived (a closed form, or the limit or law itself)
- **Reference.** The expected value is the 25 A rating of the fixture itself.
- **Data path.** One JSON fixture; the reconstruction reads the impedance and shunt from the same network dictionary the solver used. The control moves the from-side shunt to a bus shunt at the same bus, which leaves the network equations unchanged and makes the rating bound the series current alone.
- **Shared by both sides.** The reconstruction uses the fixture's own data, so an error in the data is not detected. With the rating as encoded the from-end current is 25 A and the series current 24.62 A. Under the alternative the series current reaches 25.00 A, the from-end current 25.37 A, and der_e generates 8.825 kW instead of 8.546 kW; the control asserts margins of 0.1 A and 0.1 kW.
- **Alternative.** The rating applied to the series current only, without the shunt current at that end. Rejected by the cited assertions; run in [`W1 control: rating on the series current only`](https://github.com/frederikgeth/BMOPFTools.jl/blob/f6db115e28776ef32d1d4586b0fdf22ac610d67a/test/pmd_opf_bounds_tests.jl#L592).
- **Not evidence.** The W1 test set also asserts the dispatch, 8.5463 kW for der_e. That is this package's own optimum; PowerModelsDistribution 0.16.0 gives 8.5491 kW. It is a regression value, not evidence of agreement.
- **Shows.** rejects the named alternative
- **Runs.** in CI

## [`opti-kron-eulv`](@id record-opti-kron-eulv)

*Network reduction: neutral Kron, bus reduction*

- **Script.** [`scripts/opti_kron_eulv.jl`](https://github.com/frederikgeth/BMOPFTools.jl/blob/f6db115e28776ef32d1d4586b0fdf22ac610d67a/scripts/opti_kron_eulv.jl)
- **Observable.** share of buses removed, per uncertainty set and error threshold (%), within no assertion; compared by reading, within 0.7 percentage points for the scenario baseline, convex hull and box sets
- **Expected value.** stored from another tool or a publication
- **Reference.** Mokhtari et al., arXiv:2611.21313, text and Fig. 2(a)
- **Shows.** agrees with the reference
- **Runs.** by hand; external value reproduced Gurobi, 1 h time limit per cell; see the network reduction evidence section

