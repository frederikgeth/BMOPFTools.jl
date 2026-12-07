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
Empirically grounded on the `pf_comparison` decks. The absolute part binds on
nodes below 300 V. There the largest observed errors, 0.03 to 0.09 V, are on
neutral nodes; they are the voltage OpenDSS develops across each deck's 1 mOhm
source grounding reactor, which a BMOPF voltage source does not have because
it fixes its bus neutral at 0 V. Phase nodes agree within 0.01 V. The relative
part binds above 300 V and on the transformer decks; the Yd low-voltage side
(about 7e-4, 0.28 V on 400 V) leaves only about 1.4 times of margin, so it is
not tightened.
"""
const ORACLE_PF_ATOL_V = 0.3
const ORACLE_PF_RTOL = 1e-3

"""
Coarse agreement with OpenDSS after a lossy round trip or a projected
operating point, in volts and relative. It absorbs the known floor between the
two tools (voltage-dependent load evaluation, and OpenDSS clamping
constant-power loads exported without `Vminpu`/`Vmaxpu`) while still catching
a wrong sign or a dropped injection.
"""
const ORACLE_COARSE_ATOL_V = 2.0
const ORACLE_COARSE_RTOL = 0.02

# --- Ratchet ----------------------------------------------------------------

"""
Number of `atol` and `rtol` arguments given as a bare number in the test
suite, counted from the parsed code by test/tolerance_policy_tests.jl. The
test fails when the count rises above this; lower it when literals are
replaced by named tolerances.
"""
const RAW_TOLERANCE_LITERALS = 1154
