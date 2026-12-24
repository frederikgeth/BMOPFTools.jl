# Named tolerances for the test suite.
#
# A tolerance says what kind of evidence a test is: an algebraic identity, the
# output of a solver, agreement with another tool. Naming the kind keeps the
# number honest and lets it be changed in one place. The policy, and the
# measurements behind it, are in docs/src/dev/style_guide.md ("Test
# tolerances").
#
# `isapprox(x, y; atol, rtol)` passes when
# `norm(x - y) <= max(atol, rtol * max(norm(x), norm(y)))`. A relative tolerance
# alone can never pass against an expected value of exactly zero, and an
# absolute tolerance alone means nothing without the unit and scale of the
# quantity. Give both for a physical quantity; give an absolute one, with its
# unit, when the expected value is zero.

# --- Solver settings --------------------------------------------------------

"Termination statuses that count as solved."
const SOLVED_STATUSES = ("LOCALLY_SOLVED", "OPTIMAL")

"""
Ipopt options for tests that check an equation of the specification on a solved
point. The convergence tolerances are tightened far below the defaults, bounds
are not relaxed, and "acceptable" early termination is switched off, so a
solved status means the tight tolerances were met. Ipopt's `tol` bounds a
scaled optimality residual; it is not a bound on the error of the solution.
"""
const SOLVER_TIGHT = ("tol" => 1e-11, "constr_viol_tol" => 1e-11,
    "bound_relax_factor" => 0.0, "acceptable_iter" => 0, "print_level" => 0)

"""
As `SOLVER_TIGHT`, for cases whose model contains a smooth hinge (a
voltage-dependent control law or droop). The rounding of the hinge limits how
far the solver can drive its convergence measure.
"""
const SOLVER_TIGHT_HINGE = ("tol" => 1e-9, "constr_viol_tol" => 1e-9,
    "bound_relax_factor" => 0.0, "acceptable_iter" => 0, "print_level" => 0)

# --- Comparison tolerances --------------------------------------------------

"""
Relative tolerance for an algebraic identity evaluated twice on the same data:
only floating-point rounding separates the two sides.
"""
const RTOL_IDENTITY = 1e-12

"""
Power-flow voltages against OpenDSS on the same network, in volts and relative.
Measured on every OpenDSS comparison in `powerflow_comparison_tests.jl` and
`opf_review_opendss_tests.jl` (December 2026, issue #555), after two fixture
mismatches were removed: the decks now earth the source-bus neutral solidly, as
a BMOPF voltage source does, and the hand-built transformer networks carry the
no-load branch their decks declare. The largest error on a node below 300 V is
3.3 mV (single-phase transformer LV), so the absolute part, which binds below
50 V, has a margin of 3. The largest relative error is 6.5e-5 (n-winding HV
nodes), so the relative part, which binds above 50 V, has a margin of 3; on a
240 V node it allows 0.048 V, about 0.8 % of the Dy deck's no-load-to-load change.

Re-measured in December 2026 (issue #569) on the comparisons that used to pass
looser tolerances of their own. The center-tap, combined, `from_dss`
transformer, four-winding, center-tap tap-optimization and unequal-kVA
comparisons agree within 1.3 mV, or 1.2e-7 relative. The PV droop cases agree
within 0.017 V, or 7.0e-5 relative, a margin of 2.9, once the three-phase
droop decks earth both neutrals solidly as the BMOPF network does (their 1 mΩ
bonds had put 0.04 V, 1.7e-4 relative, between the tools). What sets that
remainder is not separated: the smoothed control curve and the InvControl
stopping tolerances both act at this scale.
The hand-built Yd and Dy networks at fixed and optimized taps agree within
1.5e-5 relative; their largest absolute error, 0.032 V (5e-6 relative), is at
the 11 kV source bus. That one is the micro-ohm source impedance OpenDSS keeps
under `model=ideal`, which the hand-built networks omit on purpose: they are
written from the specification, not from OpenDSS's internals, and it is forty
times below the relative tolerance there.
The step-voltage regulator and the open-delta bank meet the same tolerance
since their series impedance is referred as OpenDSS refers it at an
off-nominal tap (issue #559): the 2.5 kV regulated node agrees to about 1e-6
relative, the open-delta bank to 6e-6.
High-leg delta banks composed of a center-tap lighting unit and one or two
single-phase power units (wye and delta primaries) agree within 3.4e-10
relative when built by hand and 6.2e-9 when read with `from_dss`
(`high_leg_bank_opendss_tests.jl`, December 2026); leaving out the second
power unit of the closed bank moves the legs by 1.9e-3, nine times the
tolerance at 120 V.
"""
const ORACLE_PF_ATOL_V = 0.01
const ORACLE_PF_RTOL = 2e-4

"""
Relative tolerance on a step-voltage regulator's primitive admittance against
OpenDSS's `CktElement.YPrim()`: the largest entry difference over the largest
entry. Measured 1.4e-8 at taps 0.95, 1.0, 1.05 and 1.10 on
`pf_autotransformer.dss` (December 2026, issue #559), so the margin is 70; the
referral error it guards against was 3.4e-2 at tap 1.05.
"""
const ORACLE_YPRIM_REGULATOR_RTOL = 1e-6

"""
Largest Newton step from OpenDSS's solved voltages to the solution of the
frozen-dispatch equations check_operability builds (only exactly-zero
impedances merged), at each node over the largest phase voltage OpenDSS
reports at that node's bus, on every deck in `test/data/pf_comparison/`
(`operability_opendss_tests.jl`). Measured (December 2026): at most 1.4e-7
(`pf_3wdg_unequal_kva.dss`), so the margin is 7. Scaling every load, or every
pinned PV injection, by 1.01 moves the step by 7.3e-5 or more, depending on
the deck, 73 times this bound: each deck's test checks that it exceeds 5
times it. Tightening OpenDSS's convergence tolerance to 1e-12 does not move
the measured steps, so the solver's stopping rule does not set them. With
the default merge cutoffs the step reached 4.2e-6 (relative to the deck's
largest voltage) on `pf_autotransformer.dss`, from merging the source's
micro-ohm impedance.
"""
const OPERABILITY_OPENDSS_STEP_RTOL = 1e-6

"""
Relative tolerance on an imported two-bus transformer's primitive admittance
(series primitive plus its materialized core shunt) against OpenDSS's
`CktElement.YPrim()` at off-nominal winding-2 taps: the largest entry
difference over the largest entry. Measured 5.9e-16 (roundoff) on the
`transformer_interoperability` fixtures in December 2026; the bound matches the
1e-11 the nominal-tap primitive comparison in the same file uses. The error it
guards against, nominal-base ohms on a tapped secondary, was 4.7e-2 to 1.1e-1
at taps 0.95 and 1.05.
"""
const ORACLE_YPRIM_TRANSFORMER_RTOL = 1e-11

"""
Upper bound on OpenDSS's anti-float term (`ppm_antifloat`, default 1 ppm)
relative to the largest entry of a transformer's `Yprim`. OpenDSS adds a small
inductive susceptance on the diagonal at each terminal conductor; BMOPFTools
deliberately omits it. Measured 1.0e-8 to 4.5e-8 on the `pf_comparison`
transformer decks in December 2026. The bound keeps the term at parts-per-million
scale while staying 700 times below the core branch (7e-4 of the largest entry),
so a missing core shunt still fails the comparison.
"""
const ORACLE_ANTIFLOAT_REL_BOUND = 1e-6

"""
Coarse agreement with OpenDSS after a lossy round trip or a projected
operating point, in volts and relative. It absorbs the known floor between the
two tools (voltage-dependent load evaluation, and OpenDSS clamping
constant-power loads exported without `Vminpu`/`Vmaxpu`) while still catching
a wrong sign or a dropped injection.
"""
const ORACLE_COARSE_ATOL_V = 2.0
const ORACLE_COARSE_RTOL = 0.02

"""
Optimality gap between a global lower bound on the OPF objective and the
objective of a checked feasible point, relative to the magnitude of the
objective, with an absolute floor in \$/h (issue #574). The lower bound is
Gurobi's, run with a relative MIPGap of 1e-7; this is ten times that. The
other terms, Ipopt's SOLVER_TIGHT residuals and Gurobi's constraint
feasibility tolerance of 1e-9 (kV, kW), move the objective by less than 1e-8
relative on the cases of `test/data/global_optimality/`.
"""
const GLOBAL_OPTIMALITY_GAP_RTOL = 1e-6
const GLOBAL_OPTIMALITY_GAP_ATOL = 1e-6

"""
How far a candidate operating point may violate a limit and still count as
satisfying it, in the global-optimality check (issue #574): in V for a
voltage limit and in W or var for a generator box. The point comes from a
power flow solved with SOLVER_TIGHT, whose constraint residual (1e-11 on the
scaled problem) times the voltage and power scales of the cases is far below
these.
"""
const GLOBAL_OPTIMALITY_LIMIT_TOL_V = 1e-6
const GLOBAL_OPTIMALITY_LIMIT_TOL_W = 1e-3

"""
Relative agreement of a solution between SI and per-unit coordinates: node
voltages over the bus's nominal voltage, and the objective, with Ipopt's `tol`
at 1e-10. Measured December 2026 on the four cases of
`winding_voltage_base_opf_tests.jl`: at most 6.3e-10
(`single_phase_nwinding_rneut.dss`), so the margin is 15. It holds where no
voltage limit binds, or with Ipopt's `bound_relax_factor` at 0.
"""
const RTOL_BASE_INVARIANCE = 1e-8

"""
The same agreement, for the objective, the dispatch and the prices, where a
voltage limit binds and Ipopt relaxes limits by default. The relaxation is
`min(constr_viol_tol, 1e-8 * max(1, |limit|))` in the units of the row, here the
squared voltage, so it depends on the base: a 229 V limit moves by 1e-4 V²
(2.2e-7 V) in SI and by 1e-8 per unit (1.2e-6 V) on a 230 V base. The dispatch
that the limit sets moves with it. Measured December 2026: 8.9e-6 on the power of
the generator held back by the limit, 1.2e-6 on the objective, 6e-8 on prices; at
most 4e-11 with `bound_relax_factor` at 0.
"""
const RTOL_BASE_INVARIANCE_AT_LIMIT = 5e-5

# --- Ratchet ----------------------------------------------------------------

"""
Number of `atol` and `rtol` arguments given as a bare number in the test
suite, counted from the parsed code by test/tolerance_policy_tests.jl. The
test fails when the count rises above this; lower it when literals are
replaced by named tolerances.
"""
const RAW_TOLERANCE_LITERALS = 1115
