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
The autotransformer is the one exception; see ORACLE_AUTOTRANSFORMER_RTOL.
"""
const ORACLE_PF_ATOL_V = 0.01
const ORACLE_PF_RTOL = 2e-4

"""
Relative envelope for the single-phase step-voltage regulator (Type B
autotransformer at tap 1.05) against OpenDSS. It is not a floor of agreement
but an observed difference: the two tools agree exactly at no load, and from
no load to load this package's regulated magnitude falls 3.8 % less than
OpenDSS's (24.55 V against 25.51 V; losses 4.7 % lower), which is 3.9e-4 of
the 2.5 kV node voltage. The cause is not established; the referral of the
series impedance at an off-nominal tap is a hypothesis (issue #559).
"""
const ORACLE_AUTOTRANSFORMER_RTOL = 5e-4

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

# --- Ratchet ----------------------------------------------------------------

"""
Number of `atol` and `rtol` arguments given as a bare number in the test
suite, counted from the parsed code by test/tolerance_policy_tests.jl. The
test fails when the count rises above this; lower it when literals are
replaced by named tolerances.
"""
const RAW_TOLERANCE_LITERALS = 1150
