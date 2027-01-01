# OPF engine: design and runtime contracts

This page is for contributors to the OPF engine and for authors of downstream
extensions. It sets the bar for a new constraint or element, records the
runtime contracts the engine enforces, and documents the private helpers that
engine code reuses.

BMOPFTools ships one reference optimizer: a nonconvex four-wire rectangular
current–voltage optimal power flow engine (see its
[formulation principles](../opf.md#Formulation-principles)), in a package
extension that activates when JuMP is loaded. Without an explicit optimizer
it takes the first loaded of Ipopt, MadNLP and POUNCE
(`_DEFAULT_OPTIMIZER_PACKAGES`); other JuMP-compatible solvers can be passed
explicitly for the formulations they support. The engine is not a general OPF framework.
As the [positioning page](../positioning.md) puts it, the product is the model
and the tooling around it, not the solver. The
[bounds & feasibility](../bounds/index.md) series is formulation-agnostic
because the benchmarks are meant to be solved by many engines.

## The correctness bar

The engine exists to validate cases and profile solutions, so its first
obligation is correctness, not features. The mathematical models and methods
are established, not exploratory:

- The formulation is derived in `docs/math-model.tex` and stated in the
  [specification](../spec/index.md).
- Feasibility / correctness is checked, not assumed: see
  [`solve_feasibility_opf`](@ref) and the relaxed power-flow
  cross-check against OpenDSSDirect in the test suite.
- The [bounds & feasibility](../bounds/index.md) series documents why a given
  combination of bounds and objective is well-posed or not, and
  [Verification methods & evidence](../validation.md) is the practical checklist.

The expectation for a new formulation, constraint, or element is therefore:

1. **It is mathematically established.** Cite the model (the math-model
   document, the spec, or the literature); do not invent physics in the solver.
2. **It is checked against an independent reference:** a power-flow
   comparison against OpenDSSDirect, an analytic case, or an existing
   benchmark with a known solution. A constraint that only looks right is not
   enough, because the correctness of the model is what is being benchmarked.
   Prefer the external reference where one can express the case:
   agreement between the per-unit and SI builds of this engine is a useful
   supplement, but it cannot detect an error both builds share (see the
   review oracles in [Circuit equations and external comparisons](../verification/circuit_equations.md)).

!!! warning "Not a model zoo"
    Collecting every state-of-the-art formulation here, so that they can be
    compared through BMOPFTools, is out of scope. The Task Force aims for a
    broad, workable spec: a common representation that serves as the basis for
    your own extensions and formulations, built in your own code or framework.
    If a piece of that work becomes accepted practice, it can be folded back in
    here through the spec and the [migration path](versioning.md). Until then,
    the engine stays small.

## Modeling preferences

New constraints should stay consistent with how the engine is built. A few
preferences in particular:

- **Current limits over power limits.** Branch and thermal ratings are
  already current-based (`i_max`). Device injection limits are still mostly
  power-based (`p_max`, `q_max`, `s_max`), with the IBR current limit `i_max`
  an optional addition, so this is a preferred direction, not a description
  of the whole engine. A current bound stays linear or quadratic in the
  rectangular IVR variables and avoids bilinear power expressions, so new
  injection constraints should prefer a current form where practical. This
  mirrors the Tier 3 note in the [style guide](style_guide.md).
- **Impedance over admittance, for series elements.** Series elements (lines,
  transformer windings) should keep impedance equations at their ideal
  limits, avoiding inversion of singular series impedance. The fixed-tap
  center-tap builder deliberately uses a coupled primitive-admittance stamp
  with nonzero leakage arms; its free-tap/zero-arm branch uses the T-model. Distinguish **lossless** (`R = 0`) from **zero impedance** (`Z = 0`):
  for scalar `X ≠ 0`, `1/(jX) = -j/X` is finite and purely imaginary. The
  singularity is at `Z = 0`, or a singular matrix `Z`, rather than at zero
  resistance alone. Shunts and the transformer no-load branch remain naturally
  represented by `G + jB`.
- **Put valid bounds on current variables where possible/reasonable.** The
  current variables are first-class in an IVR formulation, and giving them sound
  bounds tightens the feasible region and helps the solver. Where a defensible
  current bound exists (a conductor ampacity, a converter limit), prefer to state
  it on the current variable directly.
- **Bounds are largely optional; do not infer one from another.** Most bounds
  in the data model are optional, and different formulations activate
  different subsets (see [Optimal power flow](../opf.md)). So you cannot
  assume that the presence of, say, a power bound lets you derive a current
  bound: the case may carry one, both, or neither, by design. Stamp a
  constraint only from data that is actually present; never synthesize a missing
  bound from an unrelated one.

- **Build in a fixed order.** A `Dict` or a `Set` iterates in hash order, which
  depends on the spelling of its keys. Any loop that adds a variable, a
  constraint or a term of a sum goes through `_ordered` (elements by
  identifier) or `_ordered_terminals` (terminals as listed), both in
  `src/network/model_order.jl`. `test/model_order_tests.jl` renames the
  terminals of every fixture and compares the complete models.
  [Names and the order of the model](@ref model-order) states what users can
  rely on.

### [Zero impedance: represent it as is, don't approximate it](@id zero-impedance)

Represent a physically ideal branch by its exact zero impedance. The native
engine keeps branch currents and stamps voltage-equality or ideal-transformer
rows; it does not merge buses automatically. Network transformations such as
`fix_case` and `simplify_network` are separate operations with their own
preservation requirements.

Avoid inventing a small impedance solely to imitate an ideal connection. However,
there is no universal `κ ∝ 1/|Z|` law for the IVR KKT system, nor a guarantee that
`Z = 0` is well-conditioned. Scaling, topology, independent references, and
constraint rank matter. Ideal cycles can leave circulating currents undetermined
and voltage rows dependent; the native guard detects structural ideal-conductor
cycles, parallel edges, and self-loops after coefficient resolution. Symbolic
parameters are not classified from their current value, and general dependent
transformer-ratio relations are not covered. A physically small nonzero impedance should
remain in the model unless an explicit, justified transformation changes it.

## Runtime limits

- **Line angle convention:** `va_diff_*` bounds `θ_from − θ_to`. Both bounds
  must be supplied, finite, ordered, and strictly inside `(-π/2, π/2)`.
  One-sided windows are rejected rather than completed with an implicit bound.
  The encoding does not define an angle at zero voltage. Unsupported windows
  raise `ArgumentError`.
- **Bus angle convention:** bounds apply to `θ_j − θ_k − (va_nom[j] − va_nom[k])`
  in declared phase order. The same endpoint domain applies as for lines.
  Omitted `va_nom` means zero offsets; if supplied, it must have exactly one
  finite angle per phase. Source-fixed and grounded phase pairs are skipped.
- **Angle conditioning:** sine/cosine rows keep coefficients bounded near the
  supported endpoints. Exact angle targets use an `*_angle_equality` semantic
  row and an `*_angle_domain` half-plane guard, replacing opposing lower/upper
  inequalities. Interval rows retain their lower/upper keys. Their multipliers
  are for the cosine-scaled rows: multiply by the endpoint cosine to compare
  against a tangent-row multiplier at the same solution.
- **Line apparent power:** `s_max` applies at both ends, even without π-shunts.
  Equal current magnitudes alone do not imply equal apparent powers.
- **Open switches:** currents remain fixed at zero; vacuous thermal constraints
  and power auxiliaries are omitted.
- **Zero-radius limits:** use exact component equalities instead of a squared
  norm inequality with a vanishing gradient. A semantic constraint handle may
  return a vector value/dual in this case; inspect its MOI shape.
- **Ideal voltage references:** conflicting references at the same terminal,
  including a nonzero source on a perfectly grounded terminal, raise
  `ArgumentError`. Identical colocated sources can still have an undetermined
  current allocation unless other constraints or costs resolve it.
- **Voltage-dependent loads:** no implicit voltage band is added.
  Pure-P equivalents and pure-Z laws keep their direct formulations. Remaining
  laws use W/s lifts when fixed references or enforced bounds certify positive
  coil voltage, and a dimensionless logarithmic magnitude otherwise. See the
  [runtime load formulation](@ref load-voltage-domain) for supported
  domains, semantic keys, and numerical limitations.
- **Native applicability:** missing series impedance, inconsistent matrix sizes,
  nonfinite impedance, incomplete/nonfinite source references, unsupported
  source/load/generator configurations or load models, incomplete load powers,
  and n-winding tap requests raise errors. Exact zero impedance must be explicit.
  A source may omit a trailing reference already fixed to zero by grounding;
  a two-terminal DELTA load has one coil. Checks apply to native-owned device
  physics; custom builders own their domain. Magnitude domains, malformed
  transformer maps/subtypes, and unsupported neutral connections are also
  checked; see [magnitude-limit inputs](@ref opf-magnitude-domain).

- **Solver results:** a locally solved status does not certify every engineering
  limit or a global optimum. Independent residual and limit checks remain
  necessary, and their coverage is finite.

## [Formulation helpers: purpose, domain, and trade-offs](@id opf-formulation-helpers)

These are implementation contracts for this engine, with executable witnesses
linked to `PSK-000013`; they do not extend that scientific contract's scope.
Start with the physical equation and its supported domain, then choose a helper.
An exact reformulation, a redundant bound, a domain guard, and a smoothing
approximation serve different purposes:

| Role | What must be preserved or declared | Example |
|---|---|---|
| Exact reformulation | Same physical feasible set on the stated domain; recover auxiliary quantities and account for row scaling in duals | Normalized positive-radius cap, P/Q lift, sine/cosine angle rows |
| Redundant bound | Follows from constraints actually enforced for this variable | Rectangular current box implied by a current-magnitude cap |
| Domain guard | Justified by an enforced physical condition; must be revisited when that condition changes | W/s lower guards from a positive coil-voltage certificate |
| Smoothing approximation | Changes the represented function; declare its scale, approximation error, and effect on the study | `smooth_norm`, smooth droop hinges |
| Initialization | Selects a starting point; does not constrain the physical feasible set | `_magnitude_start` |

The underscore-prefixed helpers below are private implementation details, not
a supported downstream API. They live principally in
`ext/BMOPFOpfExt/data_utils.jl` and `load.jl`. Engine contributors should reuse
and test them; downstream authors should use the public staged/coefficient APIs
and own the algebra of custom builders. Public objective helpers are documented
in [Choosing an objective](../objectives.md), and
[`opf_piecewise_linear_expression`](@ref) in
[Smooth droop encoding](../relu_softplus_encoding.md).

### Exact limits and their return shapes

`_magnitude_limit` and `_check_square_scale` centralize static numeric domains.
Limits and expression components must already share the model's working units;
these helpers do not convert SI data or choose a physical base. Missing/+Inf
upper caps are omitted, zero is exact, and negative/NaN caps fail. Positive
scales must have representable squares and reciprocal squares. That check
prevents silent underflow/overflow in the chosen algebra; passing it is not a
conditioning guarantee. Nameplates and lower bounds have stricter domains; see
[the runtime input rules](@ref opf-magnitude-domain).

`_soc_norm!(model, a, b, limit)` stamps
`(a/limit)^2 + (b/limit)^2 ≤ 1` for a positive cap. Normalization makes an absolute
row tolerance relative to the cap, avoiding tiny unscaled squared residuals.
Despite the helper's name, this is a scalar quadratic inequality when the
components are affine; it does not select a conic solver. It returns a constraint
handle, or `nothing` for an absent cap or a zero cap whose components are all
structurally zero.

At a zero cap, `_zero_components!` uses exact component equalities. The squared
inequality would have a zero gradient at every feasible point. A single
nontrivial component produces a scalar equality; several produce a vector
equality, so callers must accept a vector-valued dual. Identically zero
polynomial components can be omitted; a JuMP parameter currently equal to zero
is still symbolic. Do not infer structural simplifications from today's
parameter values.

`_box_constraints!(model, expr, lo, hi; scale)` stamps a device's P/Q bounds
divided by one row scale σ, its largest static power rating: one σ per
generator, and one per coil of an IBR or voltage source, so that
the relaxation past a bound, zero bounds included, is `1e-8·σ`. The P and Q rows
of a coil share σ: the global bound's coil-current box checks an exact identity
between their stored coefficients. σ is recorded in `model.ext` (`_row_scale`)
and divided back out of the dual by `opf_physical_dual`. The scaled rows start
with gradients near 1/σ, about 100 for a kW device at a 1 MVA base, which is
Ipopt's own gradient-scaling threshold; per-unit `solve_opf` therefore runs
Ipopt with `mu_strategy = "adaptive"` (`_configure_ipopt_mu_strategy!`, whose
comment gives the evidence).

`_limit_current_box!` adds the implied component bounds only when the cap applies
to the supplied current variables themselves. If `I_total = I_series + Y_sh V`,
then `|I_total| ≤ Imax` does not imply `|I_series| ≤ Imax`: the shunt current
can oppose the series current. `_terminal_vmax_to_ground` and
`_line_shunt_row_bound` support a conservative shunt allowance when genuine
voltage bounds exist. They do not supply missing physical limits. The zero-cap
box is skipped because the component equalities already enforce it.

### Transformer current-rating coverage

The per-subtype table of which current each `i_max_from`/`i_max_to` entry caps,
and where a direct variable box is added, is in
[Transformers: current ratings per subtype](@ref transformer-current-ratings).

`_neutral_current_limit!` applies the cap to the sum of phase currents of a
supported star-connected device. It represents that device's neutral return,
not every current that may share a network neutral or earth path.

`_apparent_power_limit!` introduces P/Q variables and bilinear defining rows,
then applies the normalized cap to those variables. For affine V/I inputs this
avoids a quartic voltage-current inequality, at the cost of two variables and
two definitions. It returns `(p, q)` or `nothing` when skipped; optional callbacks
and a ledger preserve semantic constraint identity and reporting. The caller
must supply the intended voltage reference: terminal-to-ground for a conductor
cap, coil voltage for a winding cap. Even `Smax = 0` does not imply `I = 0` at
zero voltage. A power cap cannot replace neutral ampacity.

!!! note "Exact reformulation does not preserve raw multipliers"
    For a positive-radius squared cap, if `lambda_scaled` multiplies the
    normalized row, the multiplier on `a² + b² − limit²` is
    `lambda_scaled / limit²`, in the same working coordinates. Physical-unit
    conversion is a separate step. At zero radius the representation and dual
    shape change; there is no scalar multiplier conversion by taking that limit.
    Inspect semantic keys and constraint shapes instead of assuming each
    engineering limit always has one scalar dual.

### Angle windows and voltage-dependent loads

`_angle_window` validates static, two-sided, finite windows strictly inside
`(-π/2, π/2)`. `_angle_window_constraints!` uses sine/cosine coefficients instead
of tangent coefficients that diverge near those endpoints. An exact target uses
one equality and a half-plane guard to exclude the antipodal solution. The
origin remains feasible: these rows do not give zero voltage a defined angle.
Line and centered bus angle conventions differ; see the runtime limits above.

`_add_subload_power!` selects a load formulation from its structural law. Pure-Z
uses an affine current law for fixed coefficients, including zero voltage;
constant-P equivalents omit unused magnitude lifts. Remaining laws use W/s lifts
only where `_load_voltage_lower` certifies positive coil voltage from enforced
conditions. Otherwise a logarithmic variable represents positive voltage,
without inventing a physical epsilon floor. This avoids negative-base fractional
powers, but exponential trial values can still overflow or underflow.

`_magnitude_start` evaluates fixed/initialized terminal differences and uses a
positive nominal fallback at a zero or nonfinite magnitude. It initializes load
auxiliaries; it is not a general repair of infeasible/nonfinite starts and does
not certify positive voltage. The log definition is normalized by its fixed
start magnitude squared. Changing a start later does not change that scale.
The [load-domain warning](@ref load-voltage-domain) explains when
changing physical bounds requires rebuilding.

### [Dependent equality rows](@id opf-dependent-rows)

Several device rules can state the same equation. A reactive box pinned at zero
and a unity power factor both say $Q = 0$; twelve voltage masters on one DC
port all say $U = U^\text{set}$; a shared-DC-link balance restates the sum of
coil powers that are each already pinned. Stamped naively, the model then has
more equalities than unknowns for those coordinates. Ipopt counts before it
solves and rejects such a model as `Not_Enough_Degrees_Of_Freedom`
(`INVALID_MODEL` through JuMP), even though a perfectly good operating point
exists.

The engine removes a dependent row under one rule only:

> A hard constraint is omitted when rows already in the model imply it
> algebraically from static data. Otherwise it stays.

Three consequences follow, and each is tested as a pair (the consistent case
drops the row and solves; the conflicting or live case keeps it):

- **Static means a plain number in the resolved model.** A bound supplied
  through a coefficient provider is a live JuMP parameter. It may change on a
  re-solve, so it implies nothing, and the row it might have made redundant is
  kept. The check reads the resolved coefficients, never the input defaults.
- **Conflicting data keeps the row or raises.** A coil pinned off its
  power-factor line keeps the power-factor equality, so the conflict surfaces
  as infeasibility. Two voltage masters that disagree on one port, or an ideal
  DC conductor between terminals fixed at different potentials, raise an
  `ArgumentError`: those are contradictions in the data, not operating points.
- **Rank evidence is a diagnostic, not a license.** A Jacobian rank deficit at
  one point shows that rows are dependent *there*. It does not show which row
  is implied everywhere, so it never justifies deleting a constraint by itself.

Where the rule is applied today:

| Row | Omitted when |
|---|---|
| `ibr_minimum_pf_equality` ($Q=0$ at unity) | the reactive box is pinned at zero, or a unity constant power factor applies |
| `ibr_power_factor` | the reactive box is pinned at zero under a unity law, or both boxes are pinned on the power-factor line |
| `ibr_dc_power_equality` | every coil's active power is pinned and the pins sum to the balance |
| `ibr_q_volt_var` | the curve is flat (all slopes zero) and the reactive box is pinned at its constant value |
| `dc_converter_voltage_control` | the voltage references already recorded imply it. References form a graph over **electrical** DC nodes (terminals joined by zero-resistance conductors, or perfectly grounded, are one node), and only a spanning forest is independent: a second master on a port, a master across an ideal tie, and the third side of a triangle of ports (p−m, m−n, p−n) are all dependent. Terminals already fixed in the model (a perfect ground, equal voltage bounds) seed the graph, so a master that restates one is not stamped. A dependent reference that contradicts the others raises |
| `dc_branch_voltage_drop` (ideal conductor) | both terminals are fixed at the same potential |

Ideal conductors need two separate checks. An ideal conductor contributes
a voltage relation ("its two ends are at one voltage") and a current that no
impedance sets. These fail in different ways and are judged separately:

- *Is the voltage relation new information?* That is the dependent-row
  question above. On the DC side an ideal conductor is a reference with value
  zero in the same graph as fixed terminals, exact pair bounds and voltage
  masters: stamped when independent, omitted when implied, an error when
  contradictory. On the AC side the only such relations are those of ideal
  conductors themselves, and a dependent one always comes with an undetermined
  current, so it is handled by the second check.
- *Is the current determined?* Only Kirchhoff's current law can fix it, and it
  does so exactly when the ideal conductors form a forest over the nodes. A
  loop leaves a circulating current free, and dropping a row does not cure
  that, so loops are rejected, not reduced. On the DC side every perfectly
  grounded terminal is one node, because a ground supplies any current: a
  single ideal conductor between two grounds is a loop through the earth. A
  terminal pinned by equal voltage bounds supplies no current and is an
  ordinary node. The AC side follows the same rule, with perfect grounds and
  source terminals as the one node (see [zero impedance](@ref zero-impedance)):
  the neutral pole of a four-wire switch between two buses with grounded
  neutrals is a loop through the earth. That conductor is redundant rather
  than wrong (both ends are at earth potential), so `fix_case` removes it, and
  the two `fix_case` passes that can create the pattern (low-impedance lines
  to switches, grounding shunts to perfect grounds) are followed by that
  cleanup.

  The AC check is implemented as a rank test rather than a graph search, so
  that it also covers ideal transformers. Each ideal element contributes one
  voltage row: $V_p - V_q = 0$ for a conductor, and
  $(V_p - V_q) - N\,(V_{p'} - V_{q'}) = 0$ for a coil pair of a zero-leakage
  transformer with a fixed ratio. The element's one unknown current enters
  KCL with exactly those coefficients (the ampere-turn balance supplies the
  $N$), so the current columns are the transpose of the voltage rows: the rows
  are independent if and only if KCL determines every ideal current.
  Fixed-voltage terminals are dropped from a row before the test. The builders
  feed rows to an incremental sparse elimination (`_IdealRowBasis`) and reject
  the first dependent one. For conductors alone this reduces to the forest
  rule. Two ideal transformers in parallel, or one bridged by a closed switch,
  are dependent, and so is a single ideal grounded-wye/delta unit whose wye
  terminals and neutral are all fixed by a source (its three delta rows then
  sum to a statement about data; the free current is the zero-sequence
  current circulating in the delta). A ratio that is a decision variable (a free tap) is not a
  structural row and is not tested. The test is sufficient, not necessary: a
  row between two fixed voltages is rejected even if power setpoints elsewhere
  would happen to pin its current.

Both conditions, and contradictory DC voltage references, are properties of
the case and are reported by static validation before any model exists:
`E.INT.IDEAL_LOOP`, `E.INT.DC_IDEAL_LOOP` and `E.INT.DC_REFERENCE_CONFLICT`
(see the [finding-code reference](../findings.md)). The builders raise on
exactly what those detectors return (`src/validation/ideal_topology.jl`), so a
case that passes them is not rejected for these reasons at build time. Two
things only the builder can see: an AC impedance replaced through a
coefficient provider, and the winding wiring of ideal wye–delta, `center_tap`
and `n_winding` transformers (static validation covers ideal `single_phase`
units and regulators).

The built-in bond of a regulator is an ideal conductor too. The builder first
resolves the bonds that perfect grounds and other bonds make redundant
(`_redundant_regulator_bonds`): they get no voltage row and no current. The
remaining bonds enter the row test before the lines, so a loop through a bond is
reported on the switch, line or transformer that closes it. `fix_case` removes a
switch or line conductor reported there if it can carry no current for any positive
impedances around the loop (`_ac_bonded_ideal_conductors`).

Two known cases are not reduced, for different reasons.

- **Exact angle windows on all three phase pairs of a bus**
  (`va_diff_min == va_diff_max`). No reduction preserves the model: at nonzero voltage the three pairwise
  equalities carry only two independent angle differences. But the rows are
  homogeneous in voltage: with one phase at zero volts two of them hold
  trivially and the third still constrains the other two phases. Dropping any
  one would change the feasible set there.

- **Zero ampacity on every terminal of a `center_tap` transformer.** Here an
  exact reduction does exist: the winding equations give
  $I_\text{hv,neutral} = -I_\text{hv,phase}$ and
  $I_\text{center tap} = -(I_\text{leg 1} + I_\text{leg 2})$, so two of the
  five zero caps follow from the other three everywhere. It is not applied.
  The engine registers one thermal row per rated terminal as an inspectable
  contract (see [Transformer current-rating coverage](#Transformer-current-rating-coverage)),
  and a trial that dropped the two implied rows still did not solve reliably
  across the scaling policies. The no-load point is feasible and is checked
  directly in `test/transformer_current_rating_tests.jl`.

The first case has no reduction that preserves the model everywhere; the
second has one that is deliberately not taken.

The package has no systematic diagnostic for dependent rows.

### Smoothing, substitutions, and performance expectations

`smooth_norm` is a public expression helper for a declared approximation:
`sqrt(sum(c²) + epsilon²) − epsilon`. Size epsilon from a characteristic magnitude
in working units, not merely the SI conversion factor. It underestimates the
true norm, so do not use it as an exact hard cap or form ratios from shifted
norms. `opf_reduce_norm` selects different objective constructions; a `:max`
epigraph is tight only in its intended minimization use. The
[objective guide](../objectives.md) explains accuracy and scaling choices.

`opf_piecewise_linear_expression` constructs smoothed hinge expressions. Its
smoothing width is in input working units; changing it changes the represented
curve. The registered and built-in softplus modes have different numerical and
AD compatibility limits. See the [softplus warning](../relu_softplus_encoding.md)
and the [repeat-solve warning](@ref opf-parameter-resolves).

Do not assume that fewer variables, quadratic rows, or an exact substitution
makes Ipopt or MadNLP faster. Removing a lift can increase expression work or
Jacobian/Hessian fill; retaining it adds rows and unknowns. Preserving feasible
physical states also does not automatically preserve dual interpretation or KKT
regularity. Compare analytic/independent physical residuals and solution quality
first, then warmed build/solve time, iterations, and sparsity under matched solver
settings. The correctness tests are not a performance benchmark.

## Solver parity tests

`test/Project.toml` includes MadNLP alongside Ipopt; neither MadNLP nor its
compatibility requirement is added to the main package project. Run
`julia --project=test --startup-file=no test/runtests.jl` for the full suite.
`test/opf_domain_tests.jl` checks both solvers on floating-neutral loads in SI
and per-unit coordinates, at small and large voltages, and
checks the zero-radius vector-equality bridge.
`test/opf_final_hardening_tests.jl` adds magnitude/transformer rejection witnesses,
finite-difference Jacobian/Hessian checks, and parameter updates through zero
with the explicit optimizer-cache reset. These are numerical correctness
tests, not performance measurements. Solver-specific options remain separate;
see [MadNLP options](https://madsuite.org/MadNLP.jl/stable/options/).

Gurobi and ExaModels are opt-in engine checks, not declared package or main-test
dependencies. `test/runtests.jl` skips their focused files when the packages
are absent. ExaModels has an isolated test environment and CI job with
NLPModelsIpopt; its checks exercise both a public OPF solve and the staged
build/solve path. See the
[solver guide](../solvers.md) for the
optimizer factory and the temporary-environment test command. The engine
requests quiet output only when the chosen optimizer supports MOI's `Silent`
attribute.

## Extending the engine without forking it

The engine can stay small because it is extensible from outside. A downstream
package can add devices, swap the objective, couple time steps, or pose a
different problem, reusing the device physics, per-unit handling, and result
extraction, without a new constraint landing in `ext/BMOPFOpfExt/`. Three seams, in increasing order of
reach (full detail under
[extending the formulation](@ref extending-the-formulation)):

- **`model_hook!(ctx)` and `solution_hook!(ctx, result)`**: add custom variables,
  constraints, or objective terms to a single solve, then read their solved
  values. A hook device stamps its current with `add_terminal_injection!` and may
  register its net injection as `result["custom_injection"]` so the power-balance
  check in [`profile_solution`](@ref) accounts for it. This is how a
  battery, EV charger, or custom limit is added without changing the JSON
  spec.
- **The staged API** ([`build_opf_model`](@ref) → [`optimize_opf!`](@ref) →
  [`extract_result`](@ref), with [`generation_cost`](@ref) for the objective)
  separates build, solve, and extraction, so several snapshots share one JuMP
  model. This makes inter-temporal coupling (battery state of charge across a
  horizon) expressible, which the single-shot [`solve_opf`](@ref) cannot do; see
  [the staged API](@ref staged-api).
- **A different problem specification.** Because `build_opf_model` adds
  operational limits only where the net *declares* them, a bounds-free net yields
  a pure physics model with free voltages; with `add_objective=false` and a
  `model_hook!` objective this hosts state estimation, parameter estimation,
  and other model-fitting problems that are not dispatch optimization. See
  [Beyond OPF](@ref beyond-opf).

Internally the same seam is the `build!` *recipe* (`build_opf!`, `build_pf!`,
`build_feasibility!`): a fourth problem type is a fourth recipe over the
invariant `_build_and_solve` pipeline. Promoting that recipe entry point to a
public `build_custom_model` is the natural step if such a formulation
graduates from a downstream experiment to accepted practice, following the
same path through the spec as the model-zoo warning describes. Until then, the
public hooks and staged API let you build it in your own package.

### Authoring a `model_hook!`

A `model_hook!(ctx)` runs after the standard build (`_add_device_constraints!`
has already stamped every element in the net and populated the KCL
accumulators) and before [`enforce_kcl!`](@ref) turns those accumulators into
constraints. Two
conventions trip up first-time hook authors.

**Hooks are additive.** A hook may add current with `add_terminal_injection!`,
add variables and constraints, and set the objective. It cannot replace a
constraint already stamped for a network element: by the time the hook runs,
that element's Ohm's-law and KCL contribution is already in the model. There are therefore
two ways to make an element's parameter a decision variable:

- **Native free variable, preferred where it exists.** Some element parameters are
  already exposed as optional free variables when the case declares bounds. A
  transformer tap is the worked example: set `tap_min`/`tap_max` on the
  transformer, retrieve the effective from→to ratio with
  `opf_object(ctx, opf_transformer_tap_key(tid))`, and let the engine thread it
  through the per-unit-correct,
  base-referred winding constraints. The hook only reads (and, across a staged
  multi-snapshot build, couples) the handle; the engine keeps ownership of
  per-unit scaling, limits, and native loss and flow bookkeeping.

- **Use a coefficient provider, or omit-and-re-stamp when no native location
  exists.** Native scalar line `R_series`/`X_series` matrix entries can be
  supplied by typed coefficient providers without replacing the branch. If the
  quantity has no provider-aware native location (for example a line's length),
  omit that element from the net and re-stamp its constraint in the hook with
  your own variable, injecting its current into the KCL accumulators. The caveats
  are the reverse of the above: for that element you now own the per-unit
  scaling (`opf_bases(ctx)`), any current or power limit, and the loss and
  flow bookkeeping. None of it is applied for an element the engine never
  saw.

**Terminal injections are positive _into_ the terminal.** `enforce_kcl!` sets
the sum at each `(bus, terminal)` to zero. So a series element from
bus `f` to bus `g` carrying current `I = cr + j·ci` in the `f → g` direction
subtracts at its from-terminal (current leaves `f`) and adds at its
to-terminal (current enters `g`):

```julia
# series element f → g on conductor c, current I = cr + j·ci
add_terminal_injection!(ctx, f, c, -cr, -ci)
add_terminal_injection!(ctx, g, c,  cr,  ci)
```

A shunt or user injection `I` into `(bus, phase)`, referenced to the bus neutral,
adds at the phase terminal and subtracts the return at the neutral:

```julia
add_terminal_injection!(ctx, bus, phase,    cr,  ci)
add_terminal_injection!(ctx, bus, neutral, -cr, -ci)
```

The native flow/loss ledger uses the same "into bus" sign, so an element's complex loss is
`S_loss = −Σ V·conj(I_into_bus)`. In per-unit mode (`per_unit=true`, the default)
the accumulator currents are per-unit; a SI current/voltage literal in a hook must
be scaled by the matching `opf_bases(ctx)` base.

## Keep it behind the extension boundary

!!! warning "The OPF engine may be carved out into its own package"
    The reference optimizer may eventually be extracted into a separate package,
    leaving BMOPFTools focused on the data model, conversion, analysis, and
    profiling. To keep that option open:

    - Keep the engine behind the existing extension boundary: it lives in
      `ext/BMOPFOpfExt/`, with JuMP as the activation dependency and no
      solver dependency (see the `[weakdeps]` / `[extensions]` blocks in
      `Project.toml`; Ipopt is listed there only for its `[compat]` bound).
    - Do not couple core analysis to the engine. Parsing, validation,
      analysis, reporting, conversion, and augmentation must all work without
      JuMP loaded. Anything that needs the solver belongs in the extension,
      not in `src/`.

## See also

- [Optimal power flow](../opf.md): running the engine, and the formulation.
- [Parameterized and differentiable extensions](../differentiable_extensions.md):
  the stable downstream-extension contract, scientific scope, native coverage,
  and known limitations.
- [OPF result dictionary](../results.md): the result-dict shape, which is
  part of the public API (see [Versioning](versioning.md)).
- [Verification methods & evidence](../validation.md) and
  [Bounds & feasibility](../bounds/index.md): how correctness is checked.
