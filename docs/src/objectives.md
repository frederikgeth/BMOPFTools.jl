# [Choosing an objective](@id objectives)

`solve_opf` minimizes generation cost. That is one choice among many, and for a
lot of distribution questions it is the wrong one: least-cost dispatch has no
opinion about losses, and no opinion at all about unbalance.

This page is the catalog of the objective terms BMOPFTools ships, what each
one *does to the answer*, and — as importantly — when not to use it.

## The shape of a composed objective

Build the model without its default objective, assemble terms, set them, then
enforce KCL and solve:

```julia
using JuMP, Ipopt

ctx = build_opf_model(net; add_objective = false)

terms = [
    opf_loss_term(ctx;              weight = 1.0),          # per W
    opf_sequence_term(ctx, ["b1"];  weight = 50.0,          # per V²
                      component = :negative, norm = :squared),
]
set_opf_objective!(ctx, terms)

optimize_opf!(ctx)        # finalize KCL and solve once
result = extract_result(ctx)
```

!!! danger "Finalize KCL before solving"
    `build_opf_model` defers KCL so a `model_hook!` can still contribute to the
    nodal accumulators. Until [`enforce_kcl!`](@ref) runs, **the network is
    electrically disconnected**: bus voltages are free variables and your
    objective is minimized without physics. An unbalance objective in particular
    reaches exactly zero with every compensator idle, which reads as a great
    result.

    The engine therefore refuses: `JuMP.optimize!` rejects a model holding any
    unstamped context, and [`extract_result`](@ref) rejects an unstamped
    context. Pass `kcl_guard=false` to `build_opf_model` if you deliberately
    want the optimize-time check off.

    [`optimize_opf!`](@ref) checks all supplied contexts, finalizes missing KCL,
    and solves their shared model once. Call it after custom injections,
    objectives, and solver attributes are configured. For several snapshots use
    `optimize_opf!(ctxs...)`; duplicate arguments and omitted unfinished
    registered contexts are errors. Already-finalized KCL is left intact.
    The manual `enforce_kcl!` followed by `JuMP.optimize!` workflow remains
    available. After supported parameter-value updates, use [`resolve_opf!`](@ref)
    to refresh the cached optimizer; structural changes require rebuilding.

## [The catalog](@id The-catalogue)

| Term | Physical unit | Smooth? | Convex? | What it does |
|---|---|---|---|---|
| [`opf_generation_cost_term`](@ref) | currency/hour | exact | linear in P; bilinear in (v, c), non-convex | The `solve_opf` default. Cheapest dispatch. |
| [`opf_loss_term`](@ref) | W | exact | bilinear, non-convex | Least-loss dispatch over AC lines, transformers, DC branches, and standalone shunts such as earth electrodes. |
| [`opf_sequence_term`](@ref) `norm=:squared` | V² | exact | quadratic | Reduces unbalance everywhere a little. |
| [`opf_sequence_term`](@ref) `norm=:magnitude` | V | to ε | group-lasso | Drives a few buses to balanced. |
| [`opf_sequence_term`](@ref) `norm=:max` | V² | exact | convex quadratic epigraph | Protects the worst bus. **Minimization only.** |
| [`opf_current_term`](@ref) `quantity=:neutral` | A² or A | exact / to ε | per `norm` | Reduces neutral conductor current. |
| [`opf_current_term`](@ref) `quantity=:sequence` | A² or A | exact / to ε | per `norm` | Reduces zero-/negative-sequence current. |
| [`opf_control_effort_term`](@ref) | A² or A | exact / to ε | per `norm` | Penalizes moving devices off a reference. `:magnitude` gives device-level sparsity. |
| [`opf_vuf_term`](@ref) | %² | exact | ratio, non-convex | **Squared** VUF penalty. Needs `vpos_min`. Not a drop-in for VUF — see Pitfalls. |

Anything not on this list you can build yourself from
[`opf_sequence_voltage`](@ref), [`opf_element_loss`](@ref),
[`opf_neutral_current`](@ref), [`opf_sequence_current`](@ref),
[`opf_reduce_norm`](@ref) and [`smooth_norm`](@ref), wrapped in an
[`OpfObjectiveTerm`](@ref).

### [Voltage unbalance and current unbalance](@id Voltage-unbalance-or-current-unbalance?)

They are different objectives and they do not have the same optimum.

Voltage unbalance is what a *standard* limits. EN 50160:2010 requires 95 % of
the week's 10-minute mean voltage unbalance factors to be within 2%, and
IEC 61000-2-2:2002+A1:2017+A2:2018 gives the compatibility level; both define it as the **ratio** `|V₂|/|V₁|`.

Declare that with the bus field **`vuf_max`** (dimensionless: `0.02` = 2%),
which is enforced as the exact ratio, `|V₂| ≤ u·|V₁|`. `vneg_max` bounds `|V₂|`
**absolutely** and is only equivalent to a ratio limit if `|V₁|` is treated as
fixed at nominal — a reasonable approximation, but an approximation.

A standard's limit is also a *temporal* compliance criterion, as the EN 50160
wording shows. A snapshot OPF constrains one instant, so satisfying `vuf_max` is
neither necessary for compliance, since 5 % of the means may exceed the limit,
nor sufficient to demonstrate it. Use `vuf_max` as a design proxy: a limit on every
instant studied, where the standard limits a percentile of averages.

Two other definitions use voltage magnitudes only, with no phase angles. The
line voltage unbalance rate (LVUR, from NEMA MG 1) is the largest deviation of
the three line-to-line voltage magnitudes from their mean, divided by the mean.
The phase voltage unbalance rate (PVUR, from IEEE Std 141) is the same ratio
over the three phase voltage magnitudes. Other IEEE standards define unbalance
differently; IEEE Std 1159 uses the sequence ratio. P. Pillay and M. Manyage
compare the three definitions in "Definitions of voltage unbalance" (IEEE
Power Engineering Review, 2001).

Declare the limits with the bus fields `lvur_max` and `pvur_max`
(dimensionless: `0.02` = 2%). With the three magnitudes ``m_k`` (line-to-line
for LVUR, phase for PVUR, in volts), their mean ``\bar m``, and the field
value ``u``, a limit reads

```math
\max_k \lvert m_k - \bar m \rvert \le u\,\bar m ,
```

which the OPF enforces as six linear rows on the three magnitudes. Each
magnitude is a variable. An IBR volt-var or volt-watt monitor on the same
terminals uses the same variable, and so does a voltage-dependent load with a
constant-current part when a bus voltage bound gives its coil a positive
floor.

Both definitions cover three-phase voltages only, and so do the limits. On a
bus without exactly three phase terminals, such as a split-phase (120/240 V)
service bus, the OPF does not build the limit, `W.DOM.BUS_LIMIT_NOT_APPLICABLE`
reports the field, and the post-solve check reports
`W.SOL.LIMIT_UNASSESSED`. The phase count comes from the terminal roles. A
split-phase bus whose center tap is not labeled as a neutral counts as
three-phase, and the limit is then applied to voltages it was not defined
for; declare the roles as in [Terminal-role conventions](@ref).

PVUR uses phase-to-neutral voltages where the bus neutral floats and
phase-to-ground voltages otherwise, the same reference as the sequence limits.
On a three-wire bus with no neutral, PVUR is therefore taken against earth. In
a network without an earth reference on that side, such as an ungrounded
delta, the phase-to-ground voltages depend on the earth offset, which no
load connected between phases sees. Use `lvur_max` or `vuf_max` there.

The three ratios are not interchangeable. Three phases of equal magnitude
whose angles are not 120° apart have a PVUR of zero, but their line-to-line
magnitudes differ, so LVUR and VUF are positive. Adding the same phasor to all
three phase voltages (a zero-sequence component) changes the phase magnitudes
and so PVUR, but leaves the line-to-line voltages, and with them LVUR and VUF,
unchanged:

```@example unbalance-definitions
rate(m) = maximum(abs.(m .- sum(m) / 3)) / (sum(m) / 3)
a = cis(2π / 3)
pvur(U) = rate(abs.(U))
lvur(U) = rate(abs.([U[1] - U[2], U[2] - U[3], U[3] - U[1]]))
vuf(U) = abs(U[1] + a^2 * U[2] + a * U[3]) / abs(U[1] + a * U[2] + a^2 * U[3])
ratios(U) = (PVUR = round(pvur(U); digits=4), LVUR = round(lvur(U); digits=4),
             VUF = round(vuf(U); digits=4))

U = 230.0 .* cis.(deg2rad.([0.0, -110.0, 120.0]))   # phase voltages, V
@assert pvur(U) < 1e-12 && lvur(U) > 0.05 && vuf(U) > 0.05
ratios(U)
```

```@example unbalance-definitions
shifted = U .+ 10.0                                  # 10 V of zero sequence
@assert pvur(shifted) > 0.02
@assert isapprox(lvur(shifted), lvur(U); rtol=1e-12)
@assert isapprox(vuf(shifted), vuf(U); rtol=1e-12)
ratios(shifted)
```

A `pvur_max` limit alone does not bound the first kind of unbalance. Report
the solved values with [`opf_report_lvur`](@ref) and [`opf_report_pvur`](@ref).
`lvur_max` and `pvur_max` are not in the JSON data schema: a case that carries
them solves, but `validate_schema` and `analyze` report them as unknown bus
fields.

Current unbalance is what *heats things*. `opf_current_term` with
`quantity=:neutral` targets the neutral conductor current directly, which is the
quantity behind neutral heating (`|Iₙ|²R`) and 4-wire losses. Note that
**zero-sequence VOLTAGE is neither neutral displacement nor neutral heating**:
on a floating-neutral bus the transform's input is already phase-to-neutral, so
`V₀` has the common displacement subtracted out. Neutral displacement is `Vₙ`
itself (bound it with `vn_max`); neutral heating is a current quantity. On a 4-wire element with no
parallel earth path `I_n = −3·I₀`, so a neutral penalty and a zero-sequence
current penalty are the same objective up to a factor of three — but the neutral
form is in amps of real conductor current, which is easier to reason about
against a conductor rating.

A rough rule: if you are answering to a limit, penalize voltage; if you are
answering to a thermal or loss question, penalize current.

## [Weights carry units](@id Weights-carry-units-—-and-that-is-deliberate)

A weight is declared **per physical unit**: per W for losses, per V² for a
squared voltage penalty, per V for a magnitude one. Term expressions are
converted to physical units before weighting.

The consequence worth relying on: **the same specification gives the same
answer in `per_unit = true` and `per_unit = false`**, as generation cost already
does.

!!! warning "That invariance is over unit modes, not over target sets"
    Reductions **sum** over their targets, so a term's magnitude grows with how
    many buses or devices you list. A weight tuned against three buses does not
    mean the same thing against thirty. Re-tune when the target set changes, or
    compare only across studies with the same one.

What is *not* handled, and cannot be: **commensurability**. Summing
currency/hour with V² is only meaningful once your weight states the exchange
rate you intend. No check can infer that.

The scale of the objective also matters to a
[global lower bound](@ref global-bounds). Its gap counts as closed within
``10^{-6}`` in the units of the objective plus ``10^{-4}`` of its magnitude. The absolute
part suits a cost in \$/h. For an optimum near ``10^{-3}`` it amounts to
0.1 %, ten times the relative part, so a gap of that size is reported as
closed. For an objective this small, lower `solution.global_gap_abs`
([configuration reference](config_reference.md)), and pass the same value as
`gap_atol` to [`BMOPFTools.bound_opf_global_optimum`](@ref).

!!! warning "Switching `norm` changes what your weight means"
    `:squared` and `:max` are in the **square** of the quantity's unit;
    `:magnitude` is in the unit itself. A weight of 50 means "50 per V²" in one
    and "50 per V" in the other — a factor of ~230 apart on an LV feeder. The
    objective value looks perfectly reasonable either way. Re-tune when you
    switch, and read the recorded `units` on the term to check yourself.

Every term is registered as a regularization declaration carrying its weight,
units and purpose, so what you combined is recoverable afterwards from
[`opf_regularizations`](@ref) and fingerprinted by
[`opf_research_hashes`](@ref). A weighted objective whose weights are not
recorded is not a reproducible experiment.

## [Choosing the norm](@id Which-norm?)

Every penalty on a complex quantity has to reduce a phasor to a scalar. The
three reductions give **different answers**, and choosing between them is a
modeling decision:

- **`:squared`** — L2. Spreads the penalty. Improves every target a little.
  Cheapest and most reliable. Start here.
- **`:magnitude`** — the group-lasso norm, `Σ‖(re, im)‖₂`. Drives *individual*
  targets to (near) zero rather than shrinking all of them. Use it when you want
  "fix these few completely" rather than "improve everything slightly".
- **`:max`** — L∞. Minimizes the worst target. A fairness objective. Exact
  through an epigraph over **squared** magnitudes, because `max` is monotone
  under squaring, so no square root is needed. The epigraph variable enters
  linearly but each constraint is a convex quadratic. It is exact **only while
  being minimized with a non-negative weight** — the constraints bound it from
  below only, so maximizing it is unbounded. `set_opf_objective!` refuses that
  combination rather than handing the solver an unbounded problem.

!!! danger "Never reduce a phasor componentwise"
    `|re| + |im|` is **not rotation-invariant**: the answer would depend on your
    phase reference. That is a bug, not a modeling choice. `:magnitude` sums
    per-element 2-norms precisely to avoid it. If you build a custom term, use
    [`smooth_norm`](@ref) rather than summing absolute values of real and
    imaginary parts.

## [Losses and cost are different objectives](@id Losses-are-not-cost,-and-cost-is-not-losses)

With heterogeneous generation prices these two objectives actively disagree.
Least-loss dispatch will happily source from an expensive nearby unit rather
than transport cheap distant power; least-cost dispatch will push power across
the network to reach a cheap generator and pay for it in `I²R`. Combining them
is a deliberate act with a weight that states your exchange rate — not a
formality.

### [What the loss term counts](@id What-the-loss-term-counts)

On an AC network without storage, [`opf_loss_term`](@ref) equals the power
injected by sources, generators and IBRs less the power the loads draw. It adds
up:

| Element | Counted as |
|---|---|
| Line | Series loss and line-shunt loss |
| Transformer | Copper and core loss, neutral-grounding impedance included |
| DC branch | Ohmic loss of its conductors |
| `shunt` element | ``\operatorname{Re}(V^{\mathsf H} Y V)`` with the whole admittance matrix: earth electrodes, neutral-grounding resistors, filters |
| Capacitor bank, switch | Zero: the model has no loss there |

`result["losses"]["p_loss"]` holds the first three. The solution summary of
[`profile_solution`](@ref) reports the shunt part as `p_shunt`, so the term is
their sum. The exception is a shunt that names a terminal its bus does not
declare, which [`analyze`](@ref) reports as `E.INT.UNKNOWN_TERMINAL`: the term
drops that terminal, and `p_shunt` is `NaN` (not assessed). The conversion loss of
storage and the loss in a resistive `dc_grounding` are in none of these.

Leaving electrodes out makes the current through them free, and a device that
can choose between a metallic return and the earth then uses the earth. Pass
`blocks=("line","transformer","dc_branch")` only to study the branch losses by
themselves.

A shunt with a negative conductance at a terminal can supply active power. So can
one whose admittance matrix has a Hermitian part with a negative eigenvalue. In
both cases a loss objective would reward it for that, so the term throws an
`ArgumentError` that names the shunt.

Rounding alone can make an eigenvalue slightly negative: a delta of 60 Ω
resistors written as 0.03333 S and −0.01667 S has row sums of −1e-5 S. The check
bounds this effect entry by entry, for each terminal separately, and accepts any
passive matrix written with three or more significant digits. A large entry at
one terminal does not widen what is accepted at another.

## [Terms that need a square root](@id What-needs-a-square-root,-and-what-does-not)

A recurring mistake is reaching for a magnitude when a squared quantity would
do. Squared quantities avoid square-root evaluation and are smooth at zero.
They still need appropriate scaling, and a zero-radius squared constraint has
a vanishing gradient. Neither smoothness nor a lower expression degree
guarantees good NLP conditioning.

| Quantity | Needs `smooth_norm`? | Why |
|---|---|---|
| Network loss `Σ V·conj(I)` | **No** | Bilinear in (V, I) — an exact smooth quadratic. |
| `\|V₂\|²`, `\|I₀\|²` | **No** | The Fortescue transform is linear, so the square is a plain quadratic. |
| Current/apparent-power **limits** | **No** | Normalize a positive-radius squared cap; use component equalities at zero radius. |
| Worst-case (L∞) of a magnitude | **No** | `max` is monotone under squaring. |
| `Σ\|V₂\|` (group-lasso) | **Yes** | A genuine 2-norm sum. |
| VUF = `\|V₂\|/\|V₁\|` | **No** | `opf_vuf_term` uses the squared ratio; shifted smooth norms distort ratios. |
| Conduction loss `a·\|I\|` | **Yes** | Linear in current, and an idle leg sits at exactly zero. |

!!! warning "A smoothed penalty is not an exact magnitude limit"
    `smooth_norm` underestimates the true norm. A constraint
    `smooth_norm(...) ≤ limit` can admit a true magnitude above `limit`.
    Use the exact positive-radius cap or zero-component formulation for hard
    limits; reserve this helper for an explicitly chosen smoothing approximation.
    Smoothing can also change a weighted objective's trade-off point. Report its
    scale and epsilon, and compute final engineering metrics from the unsmoothed
    quantities. The [formulation helper guide](@ref opf-formulation-helpers)
    distinguishes these roles.

## [Sizing ε in two regimes](@id Sizing-ε)

[`smooth_norm`](@ref) approximates `‖·‖₂` by `√(x² + y² + ε²) − ε`, which
underestimates the exact norm by at most `ε` and is C^∞ everywhere including the
origin (where the exact norm's AD gradient is `0/0` and Ipopt rejects the model
outright).

`ε = eps_rel × scale`, where `scale` is a reference magnitude chosen by the
engine, the same in either unit mode:

| Quantity | `scale` |
|---|---|
| voltage at a bus | that bus's declared voltage bound (`v_max`, else `v_min`), else its voltage base |
| current at a bus | `s_base` divided by that voltage scale |
| power | `s_base` |

One `eps_rel` therefore means the same *relative* smoothing for a voltage
penalty and a current penalty.

!!! warning "The current scale follows `s_base`, not a conductor rating"
    The current scale is a **base** current, not the magnitude of the currents
    in your network. At the default `s_base = 1 MVA` on a 230 V bus it is about
    4.3 kA, so `ε ≈ 4 A` at `eps_rel = 1e-3`. Neutral and control-effort
    currents on a low-voltage feeder are typically 5–30 A. A `:magnitude`
    (group-lasso) current term is then smoothed over much of its working range
    and behaves almost quadratically, and its optimum moves if `s_base` is
    changed. For a current-magnitude objective on a small feeder, choose
    `s_base` near the feeder rating (for example `1e5` or `1e4`), or lower
    `eps_rel` accordingly, and report both.

**The safe range for `eps_rel` depends on how the norm is used, and guidance
that is right in one regime is wrong in the other.**

**Regime 1 — the norm is being minimized** (every `:magnitude` term here). The
solver's endgame happens *inside* the smoothed region, so ε controls
conditioning directly. Measured over 40 configurations
(`bench/sequence_objective_norms.jl`):

| formulation | converged | median iters | max iters |
|---|---:|---:|---:|
| `:squared` (reference) | 40/40 | 21 | 28 |
| `:magnitude`, ε_rel = 1e-3 | 40/40 | 19 | 59 |
| `:magnitude`, ε_rel = 1e-6 | 39/40 | 71 | 1184 |
| `:magnitude`, ε_rel = 1e-9 | **27/40** | 116 | 3000 |

**Keep ε large** — the `1e-3` default. (Scope: one case family, Ipopt at its
default tolerance. Enough to pick between the alternatives tried; re-run
`bench/sequence_objective_norms.jl`, which prints its own environment, before
relying on it elsewhere.) The accuracy price is irrelevant: even
ε_rel = 1e-2 resolves `|V₂|` to ~1e-7 V against an EN 50160 VUF limit of ~4.6 V
on a 230 V base.

**Regime 2 — the norm is a coefficient** in a term whose optimum is *away* from
zero, such as a conduction loss `a·|I|`. The solver never enters the smoothed
region, ε is invisible to conditioning, and it can be as small as your accuracy
target wants. How the iteration count depends on ε in this regime has not
been measured in this repository.

!!! warning "Do not carry an ε policy across that boundary"
    Anchoring ε just under the solver tolerance is correct in regime 2 and
    fails a third of the time in regime 1.

!!! warning "ε shifts the trade-off in a weighted objective"
    For a *pure* norm objective ε does not move the minimizer — `√(x²+ε²) − ε`
    is still minimized at `x = 0` — it only flattens the gradient near zero, so
    the solver stops a little earlier and looser. In a **weighted** objective
    like `cost + λ·unbalance` that flattened gradient competes against the other
    term, so ε *does* move the answer. Treat it as part of the model there, and
    report it alongside λ.

## [Smoothed norm instead of a second-order cone](@id Why-not-an-exact-cone?)

The textbook exact form of a minimized magnitude is the epigraph
`min t s.t. x² + y² ≤ t²`. It is not used here, and the reason is measured
rather than argued: on the same 40 configurations it reported
`LOCALLY_INFEASIBLE` on **3/40**, all high-compensator-authority cases, while
the smoothed norm at a sensible ε never failed. This project ranks convergence
reliability above wall clock.

That is a result for one case family on one solver at its default tolerance —
enough to choose between the alternatives tried, not a general claim. The
benchmark records its own Julia/Ipopt/platform versions and tolerance.

The exception is `:max`. Its epigraph bounds **squared** magnitudes, so each
row is a smooth convex quadratic with no square root; there it is exact, cheap,
and reliable, and it is what `:max` uses.

## [Pitfalls](@id objective-pitfalls)

The first four entries change your *answer* without changing anything that
looks wrong.

### Do not put a smoothed norm inside a ratio

The `ε` that makes a vanishing norm well-conditioned is the same `ε` that
destroys a ratio built on that norm. `smooth_norm` subtracts `ε` from its
result, so a ratio of two smoothed norms is

```
(|V₂| − ε) / (|V₁| − ε)     rather than     |V₂| / |V₁|
```

With `ε` sized for conditioning (`1e-3` of a 260 V scale, so `ε = 0.26 V`) and a
true `|V₂|` of 0.6 V, that mis-states VUF by **more than 40%**. The objective
value looks entirely plausible.

This is why [`opf_vuf_term`](@ref) is the *squared* ratio, which needs no `ε` at
all. Whenever a magnitude appears in a denominator, or anywhere its small
absolute value matters rather than just its ordering, use squared quantities.

### Squared VUF is not a drop-in replacement for VUF

`x ↦ x²` is monotone, so minimizing `VUF²` and minimizing `VUF` agree **for one
bus as the sole objective**. Neither generalization preserves that, and both are
implemented:

- **Summed over buses**, `Σ VUFᵢ²` and `Σ VUFᵢ` rank differently. VUFs of
  `(0, 2)` give sum `2`, sum-of-squares `4`; `(1.1, 1.1)` give `2.2` and `2.42`.
  Unsquared prefers the first, squared the second — squaring is an implicit
  preference for evenness. If you mean the worst bus, use `norm=:max`, which
  *is* order-equivalent to worst-bus VUF.
- **Combined with another term**, squaring changes the scalarization, so the
  trade-off point against cost or losses moves.

Report the unsquared number with [`opf_report_vuf`](@ref) rather than reading
the objective value.

### `vneg_max` is not a VUF limit

`vneg_max` bounds `|V₂|` absolutely; a standard's unbalance limit is the ratio
`|V₂|/|V₁|`. They coincide only if `|V₁|` is fixed at nominal. Use `vuf_max` for
the exact ratio bound.

### How closely a ratio bound is held

`vuf_max` is a ratio, so per-unit conversion deliberately leaves it unscaled:
the same number means the same limit in per-unit and in SI. The same holds
for `lvur_max` and `pvur_max`, whose rows have a residual in volts.

How closely the solver holds the limit is a separate question, because Ipopt's
bound relaxation and `constr_viol_tol` are **absolute** amounts on the row as it
is stamped. The `vuf_max` row is therefore divided by `u²`:

```math
\left|V_2/u\right|^2 \le |V_1|^2 .
```

With a relaxation δ this admits a ratio of `u·√(1 + δ/|V₁|²)`, so the error is
relative to the limit, however small `u` is. The undivided row
`|V₂|² ≤ u²|V₁|²` would admit `√(u² + δ/|V₁|²)`: near nominal voltage in per
unit, about `1e-4` or more for `δ = 1e-8`. `test/objective_tests.jl` solves binding limits of `1e-3`
and `1e-4` in both unit modes at the default solver settings and asserts that
the ratio equals the limit to `1e-4` relative. A limit of zero is stamped as
`V₂ = 0`.

### A feasibility solve cannot tell you whether a bound works

Checking a constraint by minimizing a constant (`@objective(m, Min, 0.0)`) looks
like the neutral way to ask "is this bound respected?". It is not, for two
reasons.

A feasibility problem has **no unique solution**: the interior-point method stops
wherever the barrier happens to land, so the answer is not determinate, two unit
modes will not agree on it, and a bound that is nowhere near active still
"passes" a `≤ limit` check. And an unreachable bound tends to surface as
`ITERATION_LIMIT` rather than `LOCALLY_INFEASIBLE` — the solver grinds instead of
proving infeasibility, so you cannot distinguish "too tight" from "too slow".

Exercise a bound under a **real objective** that pushes against it. Then the
constrained optimum is determinate, the bound is genuinely active, and both unit
modes converge to the same point.

### [An epigraph term is only exact when minimized](@id An-epigraph-term-is-only-exact-when-minimised)

`norm=:max` builds `t` with `re² + im² ≤ t`, which bounds `t` from **below**
only. It equals the maximum while being pushed down, and is **unbounded** if
maximized or given a negative weight. `set_opf_objective!` rejects those, but the
underlying asymmetry is worth knowing before writing a custom epigraph term.

### Do not carry an ε policy between regimes

Anchoring `ε` just under the solver tolerance is correct when the norm is a
coefficient, and fails **13 times out of 40** when the norm is what you are
minimizing. See [Sizing ε](@ref) above. One `eps_rel` is not a global constant.

### Do not size ε from a unit-conversion factor

`ε = eps_rel × scale` needs `scale` to be the quantity's **characteristic
magnitude** (≈230 V for an LV phase voltage), not the working→physical
conversion factor. They differ: in per-unit the conversion factor *is* about
230, but in SI it is `1.0`. Using the conversion factor gives `ε = 0.23 V` in
one mode and `1e-3 V` in the other — different smoothing, different answers,
from one specification. [`opf_physical_scale`](@ref) is the conversion factor
and is deliberately *not* what sizes `ε`.

### An exact reformulation is not automatically the reliable one

The textbook epigraph for a minimized magnitude is exact and looks obviously
correct. Measured, it fails 3/40 where the smoothed form fails none. Reach for
measurement before intuition on solver behavior; `bench/sequence_objective_norms.jl`
is there to be re-run.

### Do not reduce a phasor componentwise

`|re| + |im|` is not rotation-invariant — the answer depends on your phase
reference. Always a bug. Use [`smooth_norm`](@ref).

### Expect ~1e-4, not ~1e-8, when comparing unit modes

The engine's physics agrees between `per_unit=true` and `per_unit=false` to
~1e-8 on voltages. But losses, `|V₂|` and VUF are all **small differences of
large numbers**, such as a loss of tens of watts out of kilowatts of terminal
power, or a `V₂` of under a volt out of 230 V phase voltages, so the relative
disagreement grows by the same ratio in any of them. This follows from the
quantity, not from the engine. Writing a `1e-8`
tolerance against one of these asserts something arithmetic cannot deliver.

### `smooth_norm` is not exactly zero at zero, and its bound is not exact in Float64

Two floating-point consequences worth knowing before you assert on them:

- At an exactly-zero argument the result can be a tiny **negative** number
  (~`-1e-19 × scale`), because `sqrt(ε²)` need not round-trip to `ε`. Do not
  assert strict non-negativity.
- The `≤ ε` accuracy bound is exact in real arithmetic but holds only to
  rounding in `Float64`: the achievable resolution is the ulp of the *result*,
  not of `ε`. At `(1e6, 1e6)` with `ε = 1e-6` one ulp is ~2.3e-10, five orders
  above `ε`.

### Two objectives that sound alike and are not

- **Cost and losses.** With heterogeneous prices these actively disagree — see
  above, and the [tutorial](@ref tutorial-objectives), where least-loss
  dispatch costs more and least-cost dispatch loses more; the tutorial prints
  both ratios.
- **Voltage unbalance and current unbalance.** Minimizing neutral current can
  make `|V₂|` *worse than doing nothing about unbalance at all*. If someone says
  "we minimize unbalance", ask which one.

### `:magnitude` only differs from `:squared` when targets compete

Group-lasso sparsity needs **independently controllable** targets. On a radial
path with one compensator the targets are coupled — one degree of freedom — and
both norms find the same point. Prefer `:squared` there: exact, cheaper, no `ε`.

## Reproducibility

```julia
opf_regularizations(ctx)     # every term: weight, units, purpose
opf_differentiability_annotations(ctx)   # every smoothing and its ε
opf_research_hashes(ctx)     # fingerprints over both
```

Any `smooth_norm` you stamp records itself, so an approximation in your model is
never silent.
