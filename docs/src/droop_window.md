# [Droop curves on the voltage window](@id droop-window)

This page is for readers who model inverter volt-var and volt-watt laws in an
OPF and want to know which parts of a curve can matter on their feeder.
Afterward you can tell which knots of a droop curve the voltage limits make
irrelevant, when a law is a convex set that needs no smoothing at all, and
when the curve asks an `ibr` for more than its limits allow.

A droop curve is piecewise linear, and every kink, or **knot**, costs the
solver something: a smoothing error under the smooth encodings, a
complementarity pair under the exact one, a looser relaxation under the hull
(see [Droop curve encodings](relu_softplus_encoding.md) and
[One curve, six encodings](tutorial_droop_encodings.md)). An OPF also keeps
every bus voltage inside limits. Inside those limits, some knots of a
grid-code curve are never reached, and some do not change the shape of the
feasible set. This page shows which, on the AS/NZS 4777.2:2020 Australia A
curves.

!!! note "Prerequisites"
    A Julia session with BMOPFTools. The page runs no solver.

!!! note "In the OPF"
    [`droop_window_restriction`](@ref) analyzes a curve. The OPF applies the
    same restriction when you pass `droop_pruning=true` to
    [`solve_opf`](@ref), [`build_opf_model`](@ref) or
    [`solve_feasibility_opf`](@ref); it is off by default. See
    [Pruning in the OPF](@ref droop-window-opf) below.

```@setup window
using BMOPFTools
# AS/NZS 4777.2:2020 Australia A, as fractions of the apparent-power rating.
VV_U = [207.0, 220.0, 240.0, 258.0]; VV_Q = [0.44, 0.0, 0.0, -0.60]
VW_U = [253.0, 260.0];               VW_P = [1.0, 0.2]
# Percentile limits of AS 61000.3.100, phase to neutral: 230 V +10 % / -6 %.
LO, HI = 216.2, 253.0
f(xs, ys, u) = piecewise_linear_value(u, xs, ys)   # the exact clamped curve
```

## What the window removes

The examples use a window of 230 V +10 %/−6 %, phase to neutral. Its ends are the
AS 61000.3.100 limits of the [grid-code presets](@ref grid-code-reference): 216 V
for the 1st percentile of measured voltages and 253 V for the 99th. The standard
therefore lets a small share of measurements lie outside; holding every voltage
inside the window is a study choice and stricter. AS IEC 60038:2022 is reported to
have a lower minimum, 207 V (±10 %). Both ranges are taken from
[Elphick et al.](https://www.mdpi.com/1996-1073/17/22/5590), not checked against
the standards themselves. The page calls the first the 216–253 V window.

For the AS/NZS 4777.2 Australia A curves on it, the table counts the knots that
still bend each law, and the complementarity pairs an exact encoding needs for
them (one per knot that needs an encoding; a concave volt-watt knot is a linear
row and needs none). The left column keeps every
knot; the right column is [`droop_window_restriction`](@ref) on the exact
window 216.2–253 V with margin zero.

| Per coil | every knot | exact window, margin 0 |
|:--|--:|--:|
| volt-var knots | 4 | 2 |
| volt-watt knots | 2 | 0 |
| complementarity pairs, volt-var | 4 | 2 |
| complementarity pairs, volt-watt | 1 | 0 |
| volt-watt law on the window | a curve | ``P \le`` rating |

The 253 V volt-watt knot sits exactly on the window's edge, which is why the
right column drops it. Two conventions keep it. A smoothing margin keeps it,
because a smooth corner at 253 V reaches into the window. A window widened
by one unit in the last place, as an OPF reads it from its stored limit rows,
also keeps it, just inside. It is concave, so either way the cap stays a convex
set: two linear rows, no complementarity pair.

```@example window
everything = (0.0, 1000.0)                 # a window that contains every knot
count_knots(r) = length(r.kept)
count_pairs(r) = count(k -> k.needs_encoding, r.kept)
vv_all = droop_window_restriction(VV_U, VV_Q, everything...; law=:equality)
vw_all = droop_window_restriction(VW_U, VW_P, everything...; law=:cap)
vv_win = droop_window_restriction(VV_U, VV_Q, LO, HI; law=:equality)
vw_win = droop_window_restriction(VW_U, VW_P, LO, HI; law=:cap)
counts = (vv_knots = (count_knots(vv_all), count_knots(vv_win)),
          vw_knots = (count_knots(vw_all), count_knots(vw_win)),
          vv_pairs = (count_pairs(vv_all), count_pairs(vv_win)),
          vw_pairs = (count_pairs(vw_all), count_pairs(vw_win)))
@assert counts == (vv_knots = (4, 2), vw_knots = (2, 0), vv_pairs = (4, 2), vw_pairs = (1, 0))
counts
```

The rest of the page explains each row.

## The voltage window

The droop input ``U`` is a voltage magnitude: phase to neutral, phase to
ground, or phase to phase, per phase or averaged over the phases. The
**window** ``[U_\ell, U_h]`` is the range that the OPF's own limit rows allow
for that same quantity: `vpn_min` and `vpn_max` for a phase-to-neutral input,
`v_min` and `v_max` for phase to ground, `vpp_min` and `vpp_max` for phase to
phase. The convex-hull encoding reads its window the same way.

Everything on this page holds only where the window holds at every feasible
point. That is true in an OPF with hard voltage limits. It is not true in a
power flow, which enforces no limits, nor where voltage limits are softened
with slack variables.

## Knots outside the window

A piecewise-linear curve is a sum of hinges, one per knot ``\bar u``, each
switching a slope change on at its knot (§1 of
[Droop curve encodings](relu_softplus_encoding.md)). On the window, a hinge
whose knot lies outside it does not bend anything:

```math
\max(0, U - \bar u) =
\begin{cases}
0, & \bar u \ge U_h,\\
U - \bar u, & \bar u \le U_\ell,
\end{cases}
\qquad U \in [U_\ell, U_h].
```

So the curve on the window equals the straight extension of its neighboring
segment, and that knot can be dropped without changing the law. The
216–253 V window keeps two of the four volt-var knots:

![The volt-var curve with the 216–253 V window; two knots inside, two outside](assets/droop_window/pruned_knots.svg)

[`droop_window_restriction`](@ref) makes the same classification from the
data:

```@example window
vv = droop_window_restriction(VV_U, VV_Q, LO, HI; law=:equality)
@assert [k.knot for k in vv.kept] == [220.0, 240.0]
@assert [k.knot for k in vv.pruned] == [207.0, 258.0]
(kept = [(k.knot, k.kink) for k in vv.kept],
 pruned = [(k.knot, k.side, k.distance) for k in vv.pruned])
```

The two kept knots bound the deadband, where the curve is zero. A window
that reaches into both ramps contains them, so on such a window these two
knots still need an encoding.

## Caps, floors and convexity

A volt-var law is an equality, ``Q = f(U)``: a curve, never a convex set
unless it is a straight line. A volt-watt law is a **cap**, ``P \le f(U)``:
the device may produce less than the curve allows, not more. A cap describes
the region under the curve, and that region is convex exactly where ``f`` is
concave. A knot where the slope decreases (**concave** knot) keeps the region
convex; a knot where it increases (**convex** knot) puts a dent in it:

| Law | Knots that need an encoding | Knots that are linear inequalities |
|:--|:--|:--|
| cap ``y \le f(U)`` (volt-watt) | convex | concave |
| floor ``y \ge f(U)`` (a charging limit) | concave | convex |
| equality ``y = f(U)`` (volt-var) | all | none |

The AS/NZS volt-watt curve is flat to 253 V, falls to 20 % at 260 V, and is
flat again above. Its 253 V knot is concave and its 260 V knot convex. With
the window ending below 260 V, the region under the cap is the intersection
of two half-planes: two linear inequalities, exactly. With the 260 V knot
inside, a chord between two feasible points leaves the region:

![The region under the volt-watt cap over a window to 258 V (convex) and to 265 V (not convex)](assets/droop_window/volt_watt_hypograph.svg)

```@example window
two_rows = droop_window_restriction(VW_U, VW_P, LO, 258.0; law=:cap)
dented = droop_window_restriction(VW_U, VW_P, LO, 265.0; law=:cap)
supply = droop_window_restriction(VW_U, VW_P, LO, HI; law=:cap)
@assert two_rows.class === :convex && length(two_rows.pieces.upper) == 2
@assert dented.class === :nonconvex
@assert supply.class === :affine && supply.pieces.upper == [(0.0, 1.0)]
(window_258 = (two_rows.class, two_rows.pieces.upper),
 window_265 = dented.class,
 window_253 = (supply.class, supply.pieces.upper))
```

Each piece `(a, b)` is the inequality ``P / \text{rating} \le a\,U + b``. On
the 216–253 V window both volt-watt knots sit at or above 253 V, so the cap is
the single row ``P \le`` rating: on this window the volt-watt law adds
nothing to the rating. A feeder whose limit is set higher, or whose window is
read from a different quantity, can still reach the 253 V knot; it then
costs two linear rows, and only a window past 260 V brings back a knot that
needs smoothing.

The same reasoning applies to a floor. AS/NZS 4777.2:2020 limits *charging*
to 20 % of the charging rating at 207 V, rising to 100 % at 215 V. Written as
``P \ge -g(U)`` on the charging rating, both knots lie below 216.2 V, so on
the 216–253 V window the limit is the constant floor ``P \ge -1``:

```@example window
charging = droop_window_restriction([207.0, 215.0], [-0.2, -1.0], LO, HI; law=:floor)
@assert charging.class === :affine
(charging.class, charging.pieces.lower)
```

BMOPFTools does not model a charging curve: a volt-watt base must be
nonnegative (`E.INT.VOLT_WATT_BASE_NEGATIVE`).

## [Smoothing margins](@id droop-window-margins)

An exact encoding (`:complementarity`) and the convex hull see the law only
on the window, so a knot on the window's edge or beyond it can go. A smooth
encoding bends the curve near each knot as well, so a knot just outside the
window still changes the encoded curve inside it. The `margin` keyword keeps
such knots:

| Encoding | Smallest distance from the window at which pruning leaves the encoded curve unchanged |
|:--|:--|
| `:complementarity`, `:convex_hull` | 0 |
| `:quadratic_spline` | ``\Delta = 4\varepsilon\ln 2`` |
| `:cubic_spline` | ``\Delta = 6\varepsilon\ln 2`` |
| `:softplus` | none: a knot at distance ``d`` changes the curve by at most ``\lvert a\rvert\,\varepsilon \ln(1 + e^{-d/\varepsilon})`` |
| `:swish` | none: at most ``0.2785\,\lvert a\rvert\varepsilon`` while ``d \le 1.2785\,\varepsilon``, and ``\lvert a\rvert\, d / (1 + e^{d/\varepsilon})`` beyond |

Here ``a`` is the slope change at the knot, and each bound is the largest
change anywhere on the window. The spline rows follow from the splines being
exact for ``\lvert z \rvert \ge \Delta``. The softplus error
``\varepsilon \ln(1 + e^{-\lvert z\rvert/\varepsilon})`` decreases with the
distance ``\lvert z\rvert`` from the knot, so its largest value on the window
is at the nearest point, ``\lvert z\rvert = d``. The swish error
``\lvert z\rvert / (1 + e^{\lvert z\rvert/\varepsilon})`` peaks at
``\lvert z\rvert = 1.2785\,\varepsilon``, so a window that reaches that
distance sees the peak ([§2.1 of the encodings note](relu_softplus_encoding.md)).

The 258 V knot lies 5 V above the 216–253 V window. A cubic spline with
``\varepsilon = 1`` V has ``\Delta = 4.16`` V, so its band around 258 V ends
at 253.84 V, above the window, and the knot can go. With
``\varepsilon = 1.5`` V, ``\Delta = 6.24`` V and the band reaches 251.76 V,
inside the window, so the knot stays:

![The cubic-spline smoothing band around the 258 V knot for two smoothing widths](assets/droop_window/smoothing_margin.svg)

```@example window
margin(ε) = 6ε * log(2)                  # cubic spline half-width, V
kept(ε) = [k.knot for k in droop_window_restriction(VV_U, VV_Q, LO, HI;
                                                    law=:equality, margin=margin(ε)).kept]
@assert kept(1.0) == [220.0, 240.0]
@assert kept(1.5) == [220.0, 240.0, 258.0]
(ε_1V = kept(1.0), ε_1_5V = kept(1.5))
```

## [Pruning in the OPF](@id droop-window-opf)

With `droop_pruning=true`, the OPF builder reads each IBR curve's window from
the bus limit rows of its monitored quantity, widened by one unit in the last
place so that it holds at every feasible point, and stamps:

| Law and class on the window | What the builder writes |
|:--|:--|
| any knot at or outside the window | its exact value there: a constant, or an affine term in ``U`` |
| volt-watt cap, affine or convex | the exact linear rows of its hull, with no hinge |
| volt-watt cap, nonconvex | the encoded hinges of the kept knots only |
| volt-var equality | one equality row with the encoded hinges of the kept knots only; linear when none is kept |

The builder prunes with margin zero under every encoding: a pruned knot's
term is its exact value on the window. Under the exact encoding and the
hull, the law on the window is unchanged. Under a smooth encoding the
effect on the whole curve depends on the encoding:

- **Quadratic and cubic splines.** Neighboring transition bands may not
  overlap, so at any voltage at most one hinge is smoothed. Pruning a knot
  makes its band exact and leaves the others alone. The encoded curve on the
  window can only move toward the exact law.
- **Softplus and swish.** Every hinge's error reaches every voltage, and
  errors of hinges with opposite slope changes can cancel. Pruning one of
  them removes its error but can undo a cancellation, so the encoded curve
  can move either way, by at most the bound in the
  [margin table](@ref droop-window-margins) for that knot.

On a 255–265 V window with softplus at ``\varepsilon = 2`` V, the two
volt-watt hinge errors cancel exactly at 256.5 V, midway between the knots.
Pruning the 253 V knot, which lies below the window, leaves only the 260 V
error:

```@example window
ε = 2.0                                       # V
a = 0.8 / 7                                   # slope change at each knot
softplus_hinge(z) = max(z, 0) + ε * log1p(exp(-abs(z) / ε))
U = 256.5
exact = f(VW_U, VW_P, U)
smoothed = piecewise_linear_value(U, VW_U, VW_P; epsilon=ε)
pruned = 1 - a * (U - 253) + a * softplus_hinge(U - 260)
@assert isapprox(smoothed, exact; atol=1e-12) && isapprox(exact, 0.6; atol=1e-12)
@assert isapprox(pruned, 0.6366; atol=1e-4)
(exact = exact, smoothed = round(smoothed; digits=4), pruned = round(pruned; digits=4))
```

Here pruning loosens the cap by 3.7 % of the rating at 256.5 V. Against the
exact law, the fully smoothed cap is tighter below 256.5 V and looser above
it; the pruned cap keeps only the 260 V hinge's upward error, so it is looser
everywhere on this window. Use a spline encoding, or the exact encoding, when
pruning must not move the encoded law away from the declared one.

The builder does not prune a curve whose window is unknown (no voltage
limit on the quantity, or a staged build that has not stamped the operational
limits), whose knots or ordinates are live parameters, or in a power flow,
which enforces no voltage limits. A coefficient provider that returns
numbers is honored: the knots it returns are the curve that is classified,
written and reported.

The feeder below has four PV units with the Australia A curves and the
216.2–253 V phase-to-neutral limits. Building it without an optimizer counts the
complementarity pairs without solving:

```@example window
using JuMP
function window_feeder()
    lc = Dict{String,Any}("R_series_1_1" => 4e-4, "R_series_2_2" => 4e-4,
        "R_series_1_2" => 0.0, "R_series_2_1" => 0.0, "X_series_1_1" => 3e-4,
        "X_series_2_2" => 3e-4, "X_series_1_2" => 1.2e-4, "X_series_2_1" => 1.2e-4)
    bus = Dict{String,Any}("src" => Dict{String,Any}("terminal_names" => ["a", "n"],
        "perfectly_grounded_terminals" => ["n"]))
    line, ibr = Dict{String,Any}(), Dict{String,Any}()
    for k in 1:4
        bus["b$k"] = Dict{String,Any}("terminal_names" => ["a", "n"],
            "vpn_min" => [LO], "vpn_max" => [HI], "vn_max" => 10.0)
        line["l$k"] = Dict{String,Any}("bus_from" => k == 1 ? "src" : "b$(k-1)",
            "bus_to" => "b$k", "terminal_map_from" => ["a", "n"],
            "terminal_map_to" => ["a", "n"], "linecode" => "lc", "length" => 100.0)
        ibr["pv$k"] = Dict{String,Any}("bus" => "b$k", "terminal_map" => ["a", "n"],
            "topology" => "SINGLE_PHASE", "prime_mover" => "PV", "s_max" => [8000.0],
            "p_min" => [0.0], "p_max" => [8000.0], "control_profile" => "asnzs")
    end
    bus["b4"]["perfectly_grounded_terminals"] = ["n"]
    profile = Dict{String,Any}(
        "volt_var" => Dict{String,Any}("voltage_reference" => "PN_PER_PHASE",
            "breakpoints" => VV_U, "q_limits" => [-0.6, 0.44],
            "q_unit" => "VA_FRACTION", "q_ref" => "VAR_MAX"),
        "volt_watt" => Dict{String,Any}("voltage_reference" => "PN_PER_PHASE",
            "breakpoints" => VW_U, "p_limits" => [0.2, 1.0],
            "p_unit" => "VA_FRACTION", "p_ref" => "S_MAX"))
    return Dict{String,Any}("bus" => bus, "line" => line, "ibr" => ibr,
        "linecode" => Dict{String,Any}("lc" => lc),
        "voltage_source" => Dict{String,Any}("source" => Dict{String,Any}(
            "bus" => "src", "terminal_map" => ["a"], "v_magnitude" => [247.0],
            "v_angle" => [0.0], "cost" => [1.0])),
        "control_profile" => Dict{String,Any}("asnzs" => profile))
end
function smoothing(prune)
    ctx = build_opf_model(window_feeder(); model=JuMP.Model(), kcl_guard=false,
                          droop_encoding=:complementarity, droop_pruning=prune)
    # The provenance also reads residuals, which JuMP warns about on a model
    # that was never solved; only the counts are wanted here.
    Base.CoreLogging.with_logger(Base.CoreLogging.NullLogger()) do
        opf_research_provenance(ctx)["smoothing"]
    end
end
full, pruned = smoothing(false), smoothing(true)
@assert full["complementarity_pairs"] == 4 * 5
@assert pruned["complementarity_pairs"] == 4 * 2
(pairs = (full["complementarity_pairs"], pruned["complementarity_pairs"]),
 compilation = pruned["droop_compilation"])
```

On the 150 ENWL low-voltage snapshots of the volt-var/volt-watt benchmark,
given 216.2–253 V limits, pruning cuts the complementarity pairs
from 5 to 2 per unit (1510 to 604 on the 538-bus feeder) and leaves Ipopt's
smooth-encoding solves unchanged: per feeder and encoding, the geometric-mean
solve-time ratio was 0.96–1.06 and the iteration ratio 0.97–1.04, with the
objectives within 3e-4 \$/s. The three snapshots at 20:00 that the limits
make infeasible were infeasible with and without pruning. These are local
measurements on one machine (`scripts/bench/droop_pruning_enwl.jl`); the
complementarity solves were counted, not timed. That is why pruning stays off
by default.

The 253 V volt-watt knot counts as kept: the window is widened by one unit in
the last place, so the knot lies just inside it. It is concave, so the cap is
still two exact linear rows (`laws_as_linear_rows` counts the four caps). The
volt-var laws keep 220 V and 240 V, and the pairs fall from five per unit to
two. `test/droop_pruning_tests.jl` also solves the feeder: where the dropped
knots' smoothing misses the window the pruned and unpruned optima agree, and
on a window reaching the volt-watt ramp each unit exports the exact cap at its
solved voltage.

## Active power under reactive power priority

When a unit at its apparent-power rating is asked for reactive power, it must
give up something. Under **reactive power priority** it keeps the volt-var
reactive power and lowers its active power until the pair fits inside the
rating circle. Under **active power priority** it keeps the active power and
delivers only the reactive power that still fits. In the P-Q plane the first
moves the operating point horizontally to the circle, the second vertically:

![Reactive and active power priority in the P-Q plane at 253 V](assets/droop_window/priority_pq.svg)

The grid codes that define the rule mostly choose reactive priority:

| Source | Rule when the rating binds | Volt-watt is |
|:--|:--|:--|
| AS/NZS 4777.2:2020 | reactive priority, required (clause 3.3.2.3) | a cap on active power |
| IEEE 1547-2018 | reactive priority, required (as summarized in NREL/TP-5D00-77156) | a cap ("on or below the curve") |
| California Rule 21 | reactive priority, the default since CPUC Resolution E-4920 (2018) | a cap |
| CEI 0-21 | reactive priority, stated in the definitions | a limitation near 110 % voltage |
| EN 50549-1:2019 | not defined (clause 4.7.2.2, note 6) | an optional reduction |
| SunSpec model 705, IEC TR 61850-90-7 | a setting: active, reactive or vendor-defined | a cap |
| OpenDSS `PVSystem` and `Storage` under `InvControl` | reactive priority by default (the element's `WattPriority=No`) | a cap |

After a solve, `profile_solution` reports for each such unit which limit bound
its active power, how much it gave up for reactive power, and whether the
dispatch stayed below what the device would deliver on its own
([`reactive_priority`](results.md)).

BMOPFTools models reactive priority and does not model active priority. A
control profile may say so with `priority = "REACTIVE"` (the default); a profile
that declares `"ACTIVE"` is refused (`E.INT.IBR_PRIORITY_UNSUPPORTED`). The
OPF builder writes, per coil,

```math
Q = b_Q\, f_{VV}(U), \qquad
P \le \min\bigl(p_\text{max},\; b_P\, f_{VW}(U)\bigr), \qquad
P^2 + Q^2 \le s_\text{max}^2,
```

with ``b_Q`` and ``b_P`` the curve bases (here the rating ``s_\text{max}``).
That is reactive priority with the active power left to the optimizer: the
largest active power the unit can deliver at voltage ``U`` is

```math
h(U) = \min\Bigl(p_\text{max},\; b_P\, f_{VW}(U),\;
\sqrt{s_\text{max}^2 - b_Q^2 f_{VV}(U)^2}\Bigr).
```

The combined volt-var and volt-watt test of AS/NZS 4777.2:2020 (Appendix
G.2.2) expects exactly this at three voltages, with ``p_\text{max}`` equal to
the rating:

![Active-power capability under reactive power priority, with the AS/NZS 4777.2 combined test points](assets/droop_window/var_priority_capability.svg)

```@example window
f(xs, ys, u) = piecewise_linear_value(u, xs, ys)
h(u) = min(1.0, f(VW_U, VW_P, u), sqrt(1 - f(VV_U, VV_Q, u)^2))
test_points = [(207.0, 0.90), (254.4, 0.84), (258.0, 0.43)]   # AS/NZS G.2.2
@assert all(abs(h(u) - p) < 0.005 for (u, p) in test_points)   # stated to the nearest %
[(u, p, round(h(u); digits=4)) for (u, p) in test_points]
```

On the window ``h`` is concave, so the active-power side of the unit is a
convex set in ``(U, P)``:

- ``\sqrt{s^2 - q^2}`` is concave and decreasing in ``\lvert q\rvert``. On
  each straight piece of ``f_{VV}`` the composition is concave.
- Where ``f_{VV}`` reaches zero at the deadband edges, the derivative of the
  square root, ``-q\,q'/\sqrt{s^2 - q^2}``, goes to zero from both sides. So
  ``h`` has no corner at 220 V or 240 V.
- The corners where the slope of ``h`` increases are at 207 V (the lower
  volt-var knot) and at 260 V (the convex volt-watt knot). The square-root
  term has a third at 258 V, where the volt-watt cap is already lower. All lie
  outside the 216–253 V window.
- A minimum of concave functions is concave.

A current limit adds the term ``\sqrt{U^2 i_\text{max}^2 - b_Q^2 f_{VV}(U)^2}``.
On a straight piece of the curve, ``b_Q f_{VV} = c + mU``, the set of
``(U, P)`` that the current limit allows,

```math
\bigl\lVert (P,\; c + mU) \bigr\rVert_2 \le i_\text{max}\, U,
```

is a second-order cone: a norm of an affine function of ``(U, P)`` bounded by
a linear one. It is convex for every slope ``m``, so the largest admissible
``P``, the square root above, is concave on each piece. Across a knot,
concavity needs the slope not to increase. At the deadband edges the
derivative ``(U i_\text{max}^2 - q\,q')/\sqrt{\cdot}`` equals ``i_\text{max}``
from both sides because ``q = 0`` there, so there is no corner; at 207 V and
258 V the slope increases, as for the apparent-power term, outside the window.

```@example window
s = 5250.0                                 # VA, a 5.25 kVA unit
i_max = s / 230.0                          # A, rated at 230 V
room(U) = sqrt((U * i_max)^2 - (s * f(VV_U, VV_Q, U))^2)  # W the current limit leaves
# Concave on the window: no sampled point lies above a chord.
Us = range(LO, HI; length=401)
@assert all(room(Us[k]) >= (room(Us[k-1]) + room(Us[k+1])) / 2 - 1e-9 * s
            for k in 2:length(Us)-1)
(room_216 = round(room(LO); digits=1), room_253 = round(room(HI); digits=1))
```

This derivation is ours; it has no `PSK-*` identity in the book yet. It
concerns the device's law in ``(U, P, Q)``. The power-flow equations that tie
``P`` and ``Q`` to the voltages remain nonconvex.

## When the curve asks for more than the device can give

Reactive priority has a second stage that the builder lacks. If the curve
asks for more reactive power than the unit can deliver even after dropping
its active power as far as its limits allow, a real inverter delivers what it
can. The builder keeps ``Q`` on the curve, so the only feasible response is a
voltage outside that range: the OPF behaves as if the unit imposed an extra
voltage limit. The profiler reports it as `W.DOM.VOLT_VAR_EXCEEDS_CAPABILITY`,
over the declared voltage window, with the limit, the voltage where it happens
and how far the device falls short. It happens, for example:

- when ``P`` is pinned (`p_min == p_max`), as in a snapshot that fixes PV
  output: the horizontal move in the P-Q figure above is not allowed. At the
  rating and 253 V the curve asks for 43 % of the rating, which needs
  ``\lvert S\rvert = 1.09`` times the rating (below);
- when `q_min`/`q_max` are narrower than the curve's range;
- under a minimum power factor at night, where ``P = 0`` allows no reactive
  power at all, so ``U`` is held inside the deadband;
- with a current limit, at voltages low enough that ``U\,i_\text{max}`` falls
  below the curve's reactive power;
- when two laws disagree: at 258 V the curve asks for 60 % reactive power, a
  minimum power factor of 0.8 then needs at least 80 % active power, and the
  volt-watt cap allows 43 %.

```@example window
q253 = f(VV_U, VV_Q, 253.0)               # fraction of the rating
@assert isapprox(hypot(1.0, q253), 1.0899; atol=1e-4)
(q = round(q253; digits=4), S_needed = round(hypot(1.0, q253); digits=4))
```

## See also

- [Droop curve encodings](relu_softplus_encoding.md): the hinge sum, the smooth
  encodings and the hull, with derivations.
- [One curve, six encodings](tutorial_droop_encodings.md): the encodings on a
  solved feeder.
- [`piecewise_linear_hull`](@ref): the envelopes that `pieces` reuses.

Standards cited: AS/NZS 4777.2:2020, clauses 3.3.2.2, 3.3.2.3, 3.4.3 and
Appendix G.2.2 (Australia A settings); IEEE 1547-2018 clauses 5.3 and 5.4;
EN 50549-1:2019 clause 4.7.2; CEI 0-21:2026.
