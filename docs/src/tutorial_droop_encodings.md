# One curve, six encodings

This tutorial is for readers who run OPF studies with inverter volt-var and
volt-watt laws and want to choose how those laws reach the solver. Afterward
you can pick one of the six droop encodings, say what accuracy or guarantee
it gives, and check which of its results a global lower bound can confirm.

An inverter's volt-var and volt-watt laws are **piecewise-linear** curves:
straight segments joined at kinks. A gradient-based solver such as Ipopt
cannot use a kink directly: at a breakpoint the slope jumps and the curvature
is a spike, which upsets Newton's method. So every OPF with these laws
*encodes* them, and the encoding is a modeling choice with consequences.

This tutorial takes one curve, the AS/NZS 4777.2 volt-var law, through the
five encodings BMOPFTools offers on every nonlinear solver, then puts them to
work on a small feeder, and ends with a sixth, exact encoding for solvers that
accept complementarity constraints. The encodings fall into three families
with different promises:

| | **approximate** the curve | **relax** the curve | **keep** the curve |
|:--|:--|:--|:--|
| idea | replace each kink by a smooth corner | replace the curve by a convex set that contains it | write each kink as a complementarity pair |
| encodings | `:softplus` (default), `:quadratic_spline`, `:cubic_spline`, `:swish` | `:convex_hull` | `:complementarity` (POUNCE, CCOpt) |
| a solution satisfies the law | to a known error, always | only if it lands on the curve (reported) | exactly, to the solver's tolerance |
| the optimum is | close to the exact one | its global optimum is a lower bound on the exact one | a local optimum of the exact laws |
| use it for | solving | bounding, certifying | solving exactly; a feasible point to bound from above |

!!! note "Prerequisites"
    A Julia session with BMOPFTools plus **JuMP** and **Ipopt**, or
    `julia --project=docs` from a clone of the repository, and familiarity with
    [Optimal power flow](opf.md). Section 5 builds on
    [Is the local optimum global?](tutorial_global_bounds.md). Building the
    page runs nine Ipopt solves on a four-bus feeder. The derivations are
    in the tech note [Droop curve encodings](relu_softplus_encoding.md).

## 1. The law

The curve maps the monitored voltage ``U`` to reactive power, as a fraction of
rating: inject 44 % below 207 V, nothing between 220 V and 240 V (the
deadband), absorb 60 % above 258 V, with straight ramps in between.
[`piecewise_linear_value`](@ref) evaluates it exactly:

```@example droopenc
using BMOPFTools, JuMP, Ipopt, Printf

const VV_U = [207.0, 220.0, 240.0, 258.0]      # breakpoints (V)
const VV_Q = [0.44, 0.0, 0.0, -0.60]           # Q / rating

[(U = U, Q = round(piecewise_linear_value(U, VV_U, VV_Q); digits=4))
 for U in (200.0, 213.5, 230.0, 249.0, 260.0)]
```

## 2. Approximate: smooth corners

A smooth encoding replaces each kink by a corner of width set by the
smoothing ``\varepsilon`` (the `volt_var_watt_eps` keyword, relative to the
breakpoint voltages; here we pass an absolute ``\varepsilon`` in volts).

![The volt-var curve near its 240 V breakpoint under the four smooth encodings](assets/droop_encodings/encodings_at_a_knot.svg)

`ε` means the same for softplus and the two splines: all three have the same
worst-case error ``\varepsilon\ln 2`` at the breakpoint, so switching between
them keeps the stated accuracy. Where they differ is away from the
breakpoint. With ``\varepsilon`` = 1 V:

```@example droopenc
ε = 1.0
row(U) = (U = U,
          exact = piecewise_linear_value(U, VV_U, VV_Q),
          softplus = piecewise_linear_value(U, VV_U, VV_Q; epsilon=ε),
          spline = piecewise_linear_value(U, VV_U, VV_Q; epsilon=ε, encoding=:quadratic_spline),
          cubic = piecewise_linear_value(U, VV_U, VV_Q; epsilon=ε, encoding=:cubic_spline),
          swish = piecewise_linear_value(U, VV_U, VV_Q; epsilon=ε, encoding=:swish))
[row(U) for U in (230.0, 238.0, 240.0, 243.0, 249.0)]
```

```@setup droopenc
const ROUNDTOL = 1e-12  # Q/rating; hinge-sum rounding is of order eps(1.0) ≈ 2e-16
@assert abs(row(230.0).exact) < ROUNDTOL
@assert row(230.0).spline == row(230.0).exact
@assert row(249.0).spline == row(249.0).exact
@assert row(230.0).cubic == row(230.0).exact
@assert row(249.0).cubic == row(249.0).exact
@assert row(243.0).spline == row(243.0).exact     # 3 V out: outside ±2.77 V
@assert row(243.0).cubic != row(243.0).exact      # inside the cubic's ±4.16 V
const TAILTOL = 1e-6  # Q/rating; softplus tails of breakpoints ≥ 18 V away at ε = 1 V are ~exp(-18) ≈ 2e-8
@assert abs(row(240.0).softplus - row(240.0).spline) < TAILTOL
@assert abs(row(240.0).cubic - row(240.0).spline) < ROUNDTOL
```

Read the table column by column:

- At 240 V, the breakpoint, softplus and both splines are off by the same
  amount, ``\varepsilon\ln 2`` times the slope change. Swish is nearly exact at
  the knot itself, but errs on the other side just before it (238 V).
- At 230 V, in the deadband, the exact law says zero (any value of order
  ``10^{-16}`` is floating-point rounding of the hinge sum). Softplus leaks an
  exponentially small value and swish a slightly larger one. Both splines are
  exactly the kinked curve.
- At 243 and 249 V, on the ramp, the quadratic spline is again exactly the
  kinked curve: it differs only within ``4\varepsilon\ln 2`` of a breakpoint,
  about 2.8 V for this ``\varepsilon``. The cubic spline's band is wider,
  ``6\varepsilon\ln 2 \approx 4.2`` V, so at 243 V it still rounds the
  corner; at 249 V it is exact. Softplus keeps a tail everywhere.

The quadratic spline pays for its narrow band with a second derivative that
jumps at the band edges: it is ``C^1``. The cubic spline averages the corner
once more, which makes the second derivative continuous (``C^2``) at the cost
of the wider band. Softplus is ``C^\infty`` but never exact. The tech note
derives all three from one construction, the hinge averaged against a kernel
([§2.2](relu_softplus_encoding.md)):

![Second derivatives of the three convex smooth encodings at one ε](assets/droop_encodings/second_derivatives.svg)

Ipopt solves the feeder in Section 4 with each of them. Swish is mainly for solvers such as Gurobi that offer the `logistic`
function natively; it is not convex and can overshoot.

## 3. Relax: the convex hull

The fourth encoding does not round the corners. It replaces the curve by the
**convex hull** of its graph over a voltage window: the region between the
lowest concave function above the curve and the highest convex function below
it. Both are piecewise linear, so the relaxed law is a few linear
inequalities in ``(U, Q)``. [`piecewise_linear_hull`](@ref) computes them:

```@example droopenc
hull = piecewise_linear_hull(VV_U, VV_Q, 207.0, 258.0)
(upper = hull.upper_vertices, lower = hull.lower_vertices)
```

At 230 V the law says ``Q = 0``, but anything between the two envelopes is
allowed. How much freedom the relaxation adds depends entirely on the window:

![The convex hull of the volt-var curve over three voltage windows](assets/droop_encodings/hull_windows.svg)

```@example droopenc
function band(lo, hi, U)
    h = piecewise_linear_hull(VV_U, VV_Q, lo, hi)
    (window = (lo, hi),
     upper = minimum(a * U + b for (a, b) in h.upper),
     lower = maximum(a * U + b for (a, b) in h.lower))
end
[band(207.0, 258.0, 246.0), band(230.0, 250.0, 246.0), band(242.0, 250.0, 246.0)]
```

Inside one linear segment the hull *is* the segment, and the relaxation is
exact. The narrower the window, the tighter the relaxation. In the OPF the window
comes from the bus's own voltage limits (`vpn_min`/`vpn_max` for a
phase-to-neutral input), because it must hold at every feasible point.

The volt-watt law is a cap, ``P \le f(U)``, so it needs only the upper
envelope. Over a window that ends below its 260 V corner the curve is concave
and the hull is exact.

## 4. One feeder, four solvable encodings

A two-wire LV feeder (phase and an explicit neutral, grounded at both ends)
runs four 100 m spans from a head held at 247 V. Each bus has a 600 W load and
an 8 kVA PV unit with the AS/NZS volt-var and volt-watt laws. The phase-to-neutral
limits are 207–258 V. The objective minimizes import at the head, so the PV
units export as much as their laws, ratings and the limits allow.

```@example droopenc
function feeder(; v_head=247.0, n=4, len=100.0, pv=8000.0, load=600.0)
    lc = Dict{String,Any}()
    for i in 1:2, j in 1:2
        lc["R_series_$(i)_$(j)"] = i == j ? 4.0e-4 : 0.0      # Ω/m
        lc["X_series_$(i)_$(j)"] = i == j ? 3.0e-4 : 1.2e-4
    end
    terminals() = Dict{String,Any}("terminal_names" => ["a", "n"])
    bus = Dict{String,Any}("src" => merge(terminals(),
        Dict{String,Any}("perfectly_grounded_terminals" => ["n"])))
    line, ibr, load_ = Dict{String,Any}(), Dict{String,Any}(), Dict{String,Any}()
    prev = "src"
    for k in 1:n
        b = "b$k"
        bus[b] = merge(terminals(), Dict{String,Any}(
            "vpn_min" => [207.0], "vpn_max" => [258.0], "vn_max" => 10.0))
        line["l$k"] = Dict{String,Any}("bus_from" => prev, "bus_to" => b,
            "terminal_map_from" => ["a", "n"], "terminal_map_to" => ["a", "n"],
            "linecode" => "lc", "length" => len)
        ibr["pv$k"] = Dict{String,Any}("bus" => b, "terminal_map" => ["a", "n"],
            "topology" => "SINGLE_PHASE", "prime_mover" => "PV", "s_max" => [pv],
            "p_min" => [0.0], "p_max" => [pv], "control_profile" => "asnzs")
        load_["d$k"] = Dict{String,Any}("bus" => b, "terminal_map" => ["a", "n"],
            "configuration" => "SINGLE_PHASE", "p_nom" => [load], "q_nom" => [0.3load])
        prev = b
    end
    bus["b$n"]["perfectly_grounded_terminals"] = ["n"]
    asnzs = Dict{String,Any}(
        "volt_var" => Dict{String,Any}("voltage_reference" => "PN_PER_PHASE",
            "breakpoints" => VV_U, "q_limits" => [-0.6, 0.44],
            "q_unit" => "VA_FRACTION", "q_ref" => "VAR_MAX"),
        "volt_watt" => Dict{String,Any}("voltage_reference" => "PN_PER_PHASE",
            "breakpoints" => [253.0, 260.0], "p_limits" => [0.2, 1.0],
            "p_unit" => "VA_FRACTION", "p_ref" => "S_MAX"))
    return Dict{String,Any}("bus" => bus, "line" => line, "ibr" => ibr, "load" => load_,
        "linecode" => Dict{String,Any}("lc" => lc),
        "voltage_source" => Dict{String,Any}("source" => Dict{String,Any}("bus" => "src",
            "terminal_map" => ["a"], "v_magnitude" => [v_head], "v_angle" => [0.0],
            "cost" => [1.0])),
        "control_profile" => Dict{String,Any}("asnzs" => asnzs))
end

const OPTIONS = ("tol" => 1e-9, "constr_viol_tol" => 1e-9,
                 "bound_relax_factor" => 0.0, "print_level" => 0)
net = feeder()
nothing # hide
```

You solve it under each encoding Ipopt accepts and measure, for every unit, how
far its reactive power is from the piecewise-linear volt-var law at its solved
voltage. (Swish emits the `logistic` function, which Ipopt does not provide;
it is for solvers such as Gurobi, and the engine refuses it on Ipopt with an
`ArgumentError` when the model is built.)

```@example droopenc
vpn(r, b) = abs(complex(r["bus"][b]["a"]["vr"] - r["bus"][b]["n"]["vr"],
                        r["bus"][b]["a"]["vi"] - r["bus"][b]["n"]["vi"]))
function summarize(encoding)
    r = solve_opf(net; droop_encoding=encoding, solver_options=OPTIONS)
    dev = maximum(abs(r["ibr"]["pv$k"]["a"]["qg"] -
                      8000 * piecewise_linear_value(vpn(r, "b$k"), VV_U, VV_Q)) for k in 1:4)
    (encoding = encoding, status = r["termination_status"],
     import_kW = round(r["objective"]; digits=4),
     U_far_V = round(vpn(r, "b4"); digits=2),
     max_deviation_var = round(dev; digits=2))
end
rows = [summarize(e) for e in (:softplus, :quadratic_spline, :cubic_spline, :convex_hull)]
```

The objective is the source's import in kW at unit cost, negative when the
feeder exports. The solve uses the default `volt_var_watt_eps = 2e-3`, which
the engine scales by the mean breakpoint voltage of each curve, so the
smoothing ``\varepsilon`` in volts differs from the 1 V used in Section 2. The
next block computes it, the spline bands ``4\varepsilon\ln 2`` (quadratic) and
``6\varepsilon\ln 2`` (cubic), and where the units sit relative to the
breakpoints:

```@example droopenc
mean_(x) = sum(x) / length(x)
VW_U = [253.0, 260.0]                                  # volt-watt breakpoints (V)
ε_vv, ε_vw = 2e-3 * mean_(VV_U), 2e-3 * mean_(VW_U)    # V
band_vv, band_vw = 4log(2) * ε_vv, 4log(2) * ε_vw      # V, quadratic spline
cubic_vv, cubic_vw = 6log(2) * ε_vv, 6log(2) * ε_vw    # V, cubic spline
rs = solve_opf(net; droop_encoding=:quadratic_spline, solver_options=OPTIONS)
U = [vpn(rs, "b$k") for k in 1:4]
gap_vv = minimum(abs(u - b) for u in U for b in VV_U)
@printf("volt-var : ε = %.3f V, bands ±%.3f V / ±%.3f V, nearest unit %.2f V from a breakpoint\n",
        ε_vv, band_vv, cubic_vv, gap_vv)
@printf("volt-watt: ε = %.3f V, bands ±%.3f V / ±%.3f V, far unit %.2f V above 253 V\n",
        ε_vw, band_vw, cubic_vw, U[4] - 253.0)
@printf("smooth encodings differ by %.1f W (%.2f %% of the import)\n",
        1000abs(rows[1].import_kW - rows[2].import_kW),
        100abs(rows[1].import_kW - rows[2].import_kW) / abs(rows[2].import_kW))
@assert all(r.status == "LOCALLY_SOLVED" for r in rows)      # hide
@assert gap_vv > cubic_vv > band_vv                           # hide
@assert 0 < U[4] - 253.0 < min(band_vw, 0.5)                  # hide
@assert rows[2].max_deviation_var < 0.01  # var; the display rounds to 0.01 var  # hide
@assert rows[3].max_deviation_var < 0.01                      # hide
@assert abs(rows[3].import_kW - rows[2].import_kW) < 2e-3 * abs(rows[2].import_kW) # hide
@assert abs(rows[1].import_kW - rows[2].import_kW) < 2e-3 * abs(rows[2].import_kW) # "fraction of a percent"  # hide
@assert rows[4].import_kW < min(rows[1].import_kW, rows[2].import_kW, rows[3].import_kW) # hide
@assert rows[4].max_deviation_var > 1.0                       # hide
nothing # hide
```

What the rows say:

- The smooth encodings differ by a fraction of a percent of the import
  (printed above for softplus against the quadratic spline). The far unit
  sits less than half a volt above the 253 V volt-watt breakpoint, inside
  every smoothing band, where the corners have the same peak error but
  different shapes. The softplus volt-var deviation is a smoothing error too;
  the splines' are zero, because every unit is farther from a volt-var
  breakpoint than either spline band.
- The hull exports a little more. It is a relaxation: some unit's reactive
  power left its curve, within the hull, because absorbing a bit more lets it
  export more. Its result names the unit:

```@example droopenc
r = solve_opf(net; droop_encoding=:convex_hull, solver_options=OPTIONS)
[(unit = id, U_V = round(rows["1"]["volt_var"]["monitored_voltage_V"]; digits=2),
  law_var = round(rows["1"]["volt_var"]["law_q_var"]; digits=1),
  q_var = round(rows["1"]["volt_var"]["q_var"]; digits=1),
  deviation_var = round(rows["1"]["volt_var"]["deviation_var"]; digits=1))
 for (id, rows) in sort(collect(r["droop_relaxation"]); by=first)]
```

Be careful about what this solve shows. It is a *local* optimum of the
relaxation, so it is neither a bound nor a certificate:

- If every deviation were zero, the point would satisfy the exact laws, and
  its import would be one that the exact laws can attain. It would be
  *optimal* for them only if it were also the *global* optimum of the
  relaxation, for instance with a valid lower bound matching its objective.
- Here one unit is off its curve, so the point does not satisfy the exact
  laws. Its import is not a bound either: only the relaxation's global
  optimum, or a valid lower bound on it, bounds the exact laws from below.
  Section 5 computes such a bound.

### The sixth encoding: exact, with complementarity pairs

`droop_encoding = :complementarity` keeps every kink. Each knot becomes a
hinge variable ``t \ge 0`` with the pair ``t - z \ge 0``, ``t\,(t - z) = 0``,
so ``t = \max(0, z)`` exactly (the derivation is in the tech note's
[section 2.6](@ref droop-complementarity)). Ipopt and MadNLP cannot take such
pairs, and the engine refuses the encoding there rather than smoothing
silently. POUNCE takes them natively and picks a formulation itself; CCOpt
takes them through MathOptComplements' bridges (see
[Choosing a solver](@ref solvers-choosing)). POUNCE is not a
dependency of this documentation, so the block below is not run when the
docs are built; its output is from a local run with POUNCE 0.20:

```julia
import Pounce
r = solve_opf(net; droop_encoding=:complementarity, optimizer=Pounce.Optimizer,
              solver_options=("tol" => 1e-9, "constr_viol_tol" => 1e-9))
r["termination_status"], round(r["objective"]; digits=4)
# ("LOCALLY_SOLVED", -25.0993)
c = r["complementarity"]
c["n_pairs"], c["n_biactive"], c["solver_certificate"]["certificate"]
# (20, 0, "S")
```

Measured as in the table above, every unit is on its exact volt-var curve
(largest deviation below 0.01 var) and under its exact volt-watt cap
(`r["droop_law_residual"]` reports each law's residual). The import,
−25.0993 kW, lies between the two smooth encodings' and the hull's: the
smooth corners cost a little, the hull's relaxation gains a little.

- **20 pairs:** each unit has four volt-var knots and one volt-watt pair. The
  volt-watt cap pairs only its convex knot (260 V); its concave knot (253 V)
  is exact as a linear row.
- **Certificate S:** POUNCE certifies the point *strongly stationary*, a
  local-minimum candidate in the usual sense. A weaker certificate (W) or
  none is reported as `W.SOL.COMPLEMENTARITY_WEAK` or
  `W.SOL.COMPLEMENTARITY_UNCERTIFIED` by [`profile_solution`](@ref).
- **No biactive pair:** no monitored voltage sits exactly on a knot. Where one
  does, the multipliers are not unique, and duals and marginal prices are
  refused rather than reported as one arbitrary choice.
- **Cost:** POUNCE ran seven lowered NLP solves for this answer, so the exact
  encoding costs a multiple of a smooth solve.

## [5. Global lower bounds](@id 5.-What-can-be-proved?)

The [global lower bound](global_bounds.md) turns one local solve into a number
that no feasible point of the solved model can beat, but only for models whose
rows are linear or quadratic. It can tell you whether any of the local
solutions above is globally optimal. This feeder is small, so you can ask for
the `:verified` bound, proved in exact arithmetic:

```@example droopenc
num_variables(opf_model(build_opf_model(net; droop_encoding=:convex_hull)))
```

The table below keeps three things apart: the local objective (what Ipopt
found), the lower bound (what is proved), and its rigor. The table keeps three
things apart: the local objective (what Ipopt found), the lower bound (what is
proved), and its rigor.

```@example droopenc
TIGHT = ("tol" => 1e-10, "constr_viol_tol" => 1e-10, "bound_relax_factor" => 0.0,
         "acceptable_iter" => 0, "print_level" => 0)
function bound(n; encoding=:softplus)
    ctx = build_opf_model(n; optimizer=Ipopt.Optimizer, droop_encoding=encoding)
    for (k, v) in TIGHT
        set_attribute(opf_model(ctx), k, v)
    end
    optimize_opf!(ctx)
    b = BMOPFTools.bound_opf_global_optimum(ctx; method=:verified)
    (encoding = encoding,
     local_objective = round(objective_value(opf_model(ctx)); digits=5),
     status = b.status, rigor = b.lower_bound === nothing ? missing : b.rigor,
     lower_bound = b.lower_bound === nothing ? missing : round(b.lower_bound; digits=5))
end
nodroop = deepcopy(net)
for inv in values(nodroop["ibr"])
    delete!(inv, "control_profile")
    inv["q_min"] = [-8000.0]; inv["q_max"] = [8000.0]
end
bounds = [bound(net; encoding=:quadratic_spline), bound(net; encoding=:convex_hull),
          (bound(nodroop)..., encoding = :none)]
const BOUNDTOL = 1e-3  # kW; local objectives are rounded to 1e-5 and solved to tol 1e-10  # hide
@assert bounds[1].status == :inapplicable                                  # hide
@assert bounds[2].status == :bounded && bounds[2].rigor == :verified       # hide
@assert bounds[2].lower_bound < bounds[2].local_objective                  # hide
@assert bounds[3].rigor == :verified                                       # hide
@assert abs(bounds[3].lower_bound - bounds[3].local_objective) < BOUNDTOL  # hide
@assert bounds[3].lower_bound > bounds[2].lower_bound                      # hide
bounds
```

Three different answers, each a valid statement:

- The smooth model is refused (`:inapplicable`): its rows are not
  quadratic, so this method cannot say anything about it.
- The hull model is accepted, and its verified lower bound is far below its
  local objective. No point of the hull model imports
  less than the bound, and because the stored hull rows contain the declared
  curves exactly, no point satisfying the exact laws does either. The gap
  between the two numbers is what the calculation does *not* settle: the
  voltage magnitudes that feed the laws add curvature that the single-solve
  bound pays for over the whole 51 V window.
- Dropping the laws is also a relaxation. Here the verified bound matches
  the local objective, which proves that the no-droop point is globally
  optimal for the no-droop model, and gives a valid, if weak, lower bound for
  the exact laws: with them the feeder cannot import less than the no-droop
  bound in the table. How close the exact optimum comes to that is not settled here.

Together: the exact optimum lies between the best valid lower bound (here the
no-droop one) and the import of any point shown to satisfy
the exact laws and the rest of the model. The complementarity solve of
Section 4 is such a point, at −25.0993 kW, so the exact optimum lies between
the no-droop bound in the table and −25.10 kW. Narrowing that bracket means
narrowing the voltage windows, which is where a branch and bound on monitored
voltages would continue. Within one curve segment the convex hull is exactly
the segment, so the hull model then carries the piecewise-linear law without
relaxation. That removes the droop's own nonconvexity, not that of the AC
equations, so the bound can still be loose. (The spline is also exactly affine there,
outside its bands, quadratic or cubic; softplus and swish keep their tails.)

## 6. Choosing an encoding

The choice follows from the task and the solver.

| Task | Encoding | Why |
|:--|:--|:--|
| Solve an OPF or a power flow (default) | `:softplus` | ``C^\infty``; one smoothing parameter |
| Follow deadbands and saturation exactly; gentler curvature at the same accuracy | `:quadratic_spline` | exact outside ``\pm 4\varepsilon\ln 2`` of each breakpoint; ``C^1`` |
| Follow deadbands and saturation exactly with a continuous second derivative | `:cubic_spline` | exact outside ``\pm 6\varepsilon\ln 2`` of each breakpoint; ``C^2``, as Ipopt's Newton steps assume |
| Solve on Gurobi with smooth laws | `:swish` | uses Gurobi's native `logistic` |
| Bound the exact laws; check whether the laws are what limits the optimum | `:convex_hull` | linear rows that contain the exact laws, so its valid lower bounds carry over (OPF only) |
| Satisfy the laws exactly; a feasible point for an upper bound | `:complementarity` | one complementarity pair per knot; needs a solver that accepts complementarity pairs (POUNCE, or CCOpt with MathOptComplements) |
| Differentiate with DiffOpt | any smooth encoding with `softplus = :builtin` | native expressions only |

All six take the same case data: the law lives in the `control_profile`, and
the encoding is a keyword of the solve.
