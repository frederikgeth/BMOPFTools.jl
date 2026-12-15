# Changelog

## 0.1.0 — unreleased

Initial General release candidate. Registration has not yet been requested.

- `solve_opf` sets `feral_refine = "no"` when the solver is POUNCE and the
  caller has not set it, turning off the linear solver's inner iterative
  refinement. On the 74 ScalingOPF cases all still solve, 71 with the same
  iteration count and three with 1, 2 and 5 more, and total solve time falls
  19 %. Pass `"feral_refine" => "yes"` on the optimizer or in `solver_options`
  to restore FERAL's default. See "POUNCE" in the solver guide.
- `profile_solution` recomputes the circuit equations of a result from its
  case: Kirchhoff's current law at every reported bus terminal (through the
  nodal admittance matrix, with each side of a closed switch and each
  perfectly grounded terminal on its own row, closed by the reported switch
  and earth currents), equal voltages across closed switches and internal
  bonds, the end currents of every line, and each device's power from its
  voltage and current (`E.SOL.KCL_RESIDUAL`,
  `E.SOL.CONNECTION_VOLTAGE_RESIDUAL`, `E.SOL.BRANCH_CURRENT_RESIDUAL`,
  `E.SOL.DEVICE_POWER_RESIDUAL`), and the default generation-cost objective
  (`E.SOL.OBJECTIVE_MISMATCH`). A result whose reported currents or voltages
  do not satisfy the case's equations now fails; before, only bounds, load
  powers and the aggregate balance were checked. Hand-written results that are
  not circuit solutions can switch the equation checks off with
  `config["solution"]["equation_residuals"] = false`.
- The current reported through an open switch must be zero
  (`E.SOL.OPEN_SWITCH_CURRENT`). Elastic slack currents of a feasibility OPF
  are left out of the physical nodal balance and reported beside it as the
  balance of the relaxed model. A regulator's bonded neutral shares the earth
  balance of the terminal it is bonded to.
- Current limits read the magnitude of the rectangular current. A supplied
  `cm`, `cm_fr` or `cm_to` that disagrees with it raises
  `E.SOL.CURRENT_MAGNITUDE_INCONSISTENT`; before, a line could pass its rating
  on a reported magnitude of zero.
- The report opens with a verdict, `report.results[:verdict]`, built from one
  record per check (outcome, rows assessed and expected, worst location with
  its residual and tolerance, failing codes). Primal feasibility, the
  objective and coverage have separate outcomes; missing input to an enabled
  check makes feasibility indeterminate. The Markdown report and the
  `verify_solution` response carry it; the response schema types it, as an
  optional field of the 0.7.0 envelope, and the MCP tools advertise the
  envelope as their `outputSchema`. Decide on the verdict, not on
  `isempty(errors(report))`: the residual warnings fail it.
- The aggregate power balance is not assessed when a device, capacitor or loss
  total is missing from the result; before, the missing term was read as zero
  and reported as an imbalance.
- The acceptance tolerances of the solution checks are configurable in the
  `[solution]` section of the threshold configuration
  (`profile_solution(net, result; config)`), and are echoed in the verdict.
  The defaults are the former hard-coded values. `current_residual_max_A`
  adds an optional engineering cap to the numerical current tolerances.
- Results carry `result["provenance"]`: the result layout version, a
  fingerprint of the solved case (`BMOPFTools.case_sha256`, taken of the case
  as `write_bmopf` stores it), the solver and its options, and which objective
  the value belongs to. `profile_solution` raises `W.SOL.CASE_MISMATCH` for a
  result profiled against another case.
- `solve_opf(...; global_bound=true)` stores the experimental global lower
  bound with the result. The verdict uses it only after checking that it names
  the case being profiled and the result's objective and that its gap arithmetic holds
  (`W.SOL.GLOBAL_BOUND_REJECTED` otherwise), reports a bound above the
  candidate's objective as such (`W.SOL.GLOBAL_BOUND_ABOVE_CANDIDATE`), and
  labels the rigor as the producer's (`I.SOL.GLOBAL_BOUND`). Off by default.
- `opt_profile` gains multiplier screens over the scalar inequality rows: the
  sum of the absolute products of multiplier and slack, with an interval row's slack taken on the side
  the multiplier selects, absolute and relative to the objective, and the
  number of duals with the wrong sign (`I.SOL.MULTIPLIER_COMPLEMENTARITY`,
  `W.SOL.MULTIPLIER_SIGN`). It measures complementarity, not stationarity.
- `verify_solution` responses are bounded by `max_list_items` (default 100)
  like analysis responses, in the Julia, CLI and MCP adapters.

- Global lower bound: a quadratic row whose radicand is beyond the Float64
  range while its root is not (for example `2^-600 * x^2 <= 2^600`) no longer
  makes `bound_opf_global_optimum` throw a `DivideError`; the box gets the
  finite radius. A row whose radius itself overflows bounds nothing and is
  counted as `radius_overflow` in the box statistics.
- Weak-activity screen: a binding limit at zero on a row whose terms all
  vanish (such as `p_min = 0` on a voltage source that carries no current) is
  no longer called weakly active when its multiplier is large. The multiplier
  elasticity scaled the multiplier by the row's magnitude, which there is only
  the barrier slack, so `opf_marginal_prices` reported `:indeterminate`, and
  `opt_profile` reported a weakly active row, at a strictly complementary point.
  The result also differed between SI and per unit. Such a row's right-hand
  side is now perturbed by one working unit, the floor the primal activity
  test already uses. The marginal-price kink test now solves with exact bounds
  (`bound_relax_factor = 0`). Before, its pinned `:assessed` status depended on
  Ipopt's bound relaxation.
- No solver is singled out any more. Without an explicit `optimizer`,
  `solve_opf`, `solve_pf`, `solve_feasibility_opf` and `build_opf_model` take
  the first loaded of Ipopt, MadNLP and POUNCE, in that order; before, they
  required Ipopt and refused otherwise. The solver guide gains a "Choosing a
  solver" section (relative strengths, which solver accepts which
  `droop_encoding`, and why the exact complementarity encoding is harder to
  scale) and a section on linear solvers (MUMPS, SPRAL, HSL, Pardiso). Docs that
  named Ipopt where any local NLP solver is meant now say so.
- CCOpt support for `droop_encoding = :complementarity`. CCOpt (a Scholtes
  relaxation solver on MadNLP, registered) accepts a complementarity pair only
  as two nonnegative variables. A new package extension,
  `BMOPFMathOptComplementsExt`, loads with JuMP and MathOptComplements and adds
  MathOptComplements' exact bridges when the attached solver accepts that form
  natively, so `optimizer = CCOpt.Optimizer` runs the exact Volt-var, Volt-watt
  and DC droop laws. Smoothing and SOS1 bridges are never added, so Ipopt and
  MadNLP are still refused. Each law holds to CCOpt's pair-product tolerance:
  next to a knot that is looser than POUNCE (0.11 var half a volt past the
  240 V Volt-var knot). CCOpt reports no certificate, so `profile_solution`
  raises `W.SOL.COMPLEMENTARITY_UNCERTIFIED`. The CCOpt engine tests run in CI.
- POUNCE support: `Pounce.Optimizer` is an optional JuMP backend, tested in
  the isolated environment `test/pounce/` (POUNCE is not yet registered).
  Solvers with Ipopt's option names are now recognized by exact solver name
  (Ipopt, POUNCE), so POUNCE gets the per-unit `solve_pf` feasibility
  tolerance (#561), the disabled acceptable termination of
  `solve_feasibility_opf`, and the `resolve_opf!` warm-start options, which
  were skipped before. Provenance finds the solver package when its solver
  name differs from the package name ("POUNCE" from `Pounce`).
  The solver guide notes that POUNCE 0.20 needs `mu_min` set to at most
  `tol/11` when `tol` is below about 1e-10 (POUNCE issue 1336).
- `build_opf_model` and `initialize_opf_model` no longer need Ipopt loaded
  when a `model` is passed: the default `optimizer` resolves to Ipopt only
  when a new model is created.
- DER and IBR placement: `strategy = :hosting_capacity` now sizes units from
  the feeding transformer rating by default, as its documentation said. It
  used to share the `:load_following` default, `:fraction_of_local_load`, so
  without an explicit `size_basis` the two strategies placed and sized the
  same units. `GeneratorRecipe.size_basis` and `IBRRecipe.size_basis` now
  default to `nothing`, which resolves to `:fraction_of_transformer_rating`
  for `:hosting_capacity` and `:fraction_of_local_load` for the other
  strategies; an explicit `size_basis` is used as given. A manifest records
  the default as `"size_basis": null`. To keep the old `:hosting_capacity`
  sizing, pass `size_basis = :fraction_of_local_load`.

- Global lower bound (`BMOPFTools.bound_opf_global_optimum`, experimental):
  three improvements from the review of the method note. (1) A lower bound
  on the objective from the box alone (exact per-variable minima, corner
  bounds on cross terms, in rational arithmetic; exact for an affine or
  separable objective) is now an independent lower bound, and
  both methods return the larger of it and the Lagrangian bound. Multipliers
  from a genuine local optimum can be weaker than the box: on the two-solution
  line example, the low-voltage point's multipliers give −1.5 and the box 0.
  `diagnostics["bound_source"]` and `terms["lagrangian_bound"]` /
  `terms["objective_box_bound"]` record both. (2) A free coordinate without a
  finite box no longer makes the result `:indeterminate` by itself: its block
  of the reduced Hessian is accepted when it needs no radius. The verified
  method proves `M_b ⪰ 0` with the reduced gradient in its range by an exact
  LDLᵀ that allows zero pivots, with contribution `−½ g_bᵀM_b⁺g_b`; the
  estimate accepts a block that is positive definite after its allowance and
  whose unboxed coordinates occur in no retained affine row, and otherwise
  still refuses (`W.GLOBAL.UNBOXED_COORDINATE`). `min x²` over a free `x` now
  gives 0 in both. Accepted coordinates are listed in
  `diagnostics["unboxed_nonbasic_accepted"]`; `diagnostics["radius"]` of the
  estimate covers the boxed coordinates only. When the Lagrangian bound
  refuses but the box bound is finite, the box bound is returned as
  `:bounded` (`diagnostics["lagrangian_refusal"]` keeps the reason); a proved
  infeasibility keeps precedence. Cross terms of the box bound use
  sign-aware interval products, so `min xy` over `x, y ≥ 0` gives 0.
  (3) The verified method also
  tries the zero-pivot proof on fully boxed blocks and keeps the larger of
  the unconstrained minimum `−½ g_bᵀM_b⁺g_b` and the proved shift bound, so a
  singular positive semidefinite block no longer pays `½ Σ Sᵢρᵢ²`: `min
  (x − y)²` over `[−10⁸, 10⁸]²` gives 0 instead of about −40,000.
  `diagnostics["boxed_block_treatment"]` records, per boxed block, which
  treatment won (`"diagonal_shift"` or `"semidefinite_minimum"`), and
  `diagnostics["semidefinite_boxed_blocks"]` counts the latter.

- Marginal prices: the inventory check behind the `:energy`/`:loss`/`:demand`
  split now covers every terminal. It used to skip terminals below 10% of the
  largest voltage at their bus, so a consumption there that the inventory does
  not list (for example a current added with `add_terminal_injection!`) was
  reported as `:energy` with `energy_split = true`. The identity is now
  checked before dividing by the terminal voltage, and
  `decomposition["inventory_mismatch"]` is that residual divided by the
  largest voltage at the bus.

- Tutorial "Phase-allocation Monte Carlo" (#135): an executed sweep of 20
  seeded `ServicePhaseEdit` allocations on a synthetic LV feeder with 12
  single-phase services, with and without MEN earthing via `GroundingEdit`,
  compared against `:balance_greedy` and `:round_robin`. Plots the spread of
  the maximum neutral voltage, maximum VUF and line losses (each solve is
  required to terminate with a feasible point) with a dependency-free
  SVG helper (`docs/strip_plot.jl`).
- Literature load-law presets: `load_law_presets()` / `load_law_preset(name)`
  provide ZIP laws transcribed from Bokhari et al. (2014) in three fit
  families: 29 devices with the 100 V cut-off used for CVR (`bokhari2014_cvr_*`),
  the same devices with their actual cut-off (`bokhari2014_device_*`), and 13
  customer-class aggregates (`bokhari2014_class_*`), each with table, page,
  printed values and only the fitted endpoints the paper establishes.
  `LoadLawEdit(preset = ...)` applies them. The transcription is checked
  against the paper's own redundancy.
- `ServicePhaseEdit` (#414): change the phase allocation of radial end
  services. `:rephase` moves a single-phase service to another parent phase;
  `:collapse` turns a multi-phase service into a single-phase one, keeping
  the principal submatrix of the retained conductors (not Kron) in a cloned
  linecode and summing leaf load phase powers. Services are selected with `line_ids`;
  phases are explicit (`phase_by_line = Dict(...)`) or chosen by an `assign` rule (round-robin, greedy
  balancing, or a version-stable seeded draw), recorded as structured choices; `run_case_sweep` over seeds gives a phase-allocation Monte Carlo.
- `GroundingEdit` (#417): earth bus neutrals through a finite impedance
  (a `1/Z` shunt) or ideally, at explicit buses or by template (customer
  points, feeder ends, transformer secondaries). `:add`, `:replace` and
  `:skip_if_grounded` control existing earth paths; re-applying updates the
  edit's own shunts. Checked against OpenDSS and by current conservation.
- `DeltaLoadEdit` (#415): reconnect three-phase WYE loads as DELTA loads.
  The default sequence-matched allocation keeps the positive- and
  negative-sequence line currents and the total complex power at the balanced
  reference (the zero sequence, and with it the neutral current, cannot be
  kept); `:equal` and `:weights` keep the total only. Negative pair power is
  reported (`W.SCENARIO.DELTA_PAIR_NEGATIVE_POWER`).
- `LoadLawEdit` (#416): assign a constant-power/current/impedance, ZIP or
  exponential law to selected loads at an explicitly resolved reference
  voltage (`:explicit`, `:existing`, or `:connection_nominal` from the
  sources' baseline setpoints), keeping `p_nom`/`q_nom` as the power at that
  reference. Re-anchoring an existing law is opt-in; the PSK-000004
  voltage-base contract runs on the edited loads. `mix_zip` aggregates ZIP
  classes exactly. Checked against OpenDSS ZIPV and exponential loads.
- Scenario edits (#135, #418): `apply_scenario(net, edits)` applies opt-in,
  previewable physical changes to an independent copy of a case and records
  them in a manifest; `preview_scenario` reports the same plan without
  changing anything. Explicitly selected components must be eligible; rule
  selections skip and report the rest (`I.SCENARIO.EXCLUDED`). Scale edits
  multiply a baseline kept in `extras.scenario_provenance`, so they do not
  compound on repeat or after a JSON round trip. First edit:
  `SourceVoltageEdit` scales or sets voltage-source magnitudes on phase
  terminals only (`W.SCENARIO.SOURCE_REFERENCE_CHANGED` when an AC island's
  sources are edited in part). `CaseScenario` gains `edits`, and
  `TransformationManifest` gains `edit_findings`. The manifest records each
  edit's selections and choices and the input/output case hashes;
  `render_scenario` prints a summary (also the REPL display of a preview),
  and `clear_scenario_provenance` adopts an edited case as a new base.
- Marginal prices: the settlement now reports whether it is complete.
  A device port below the `min_port_voltage` cutoff has no price, and its
  payment or revenue used to be dropped silently, which could show a negative
  `surplus` in an `:assessed` report. `settlement["status"]` is `"complete"`
  or `"incomplete"`, `settlement["omitted_ports"]` lists the device ports with
  power and no price, and `W.PRICE.SETTLEMENT_INCOMPLETE` is raised (new
  keyword `settlement_tolerance`). `OpfMarginalPriceReport.settlement` is now
  a `Dict{String,Any}`. The documentation states that `:assessed` means the
  implemented checks passed, not that a price is a two-sided derivative.
- `droop_encoding = :swish` (and its legacy spelling `softplus = :swish`) is
  refused with an `ArgumentError` when the model is built on a solver whose
  `MOI.ListOfSupportedNonlinearOperators` omits `:logistic` (Ipopt, POUNCE,
  MadNLP), instead of failing later with MOI's
  `UnsupportedNonlinearOperator`. A model with no optimizer attached, or a
  backend that does not list its operators, is built as before.
- Global lower bounds (#590), **experimental and not exported** (held out of
  the public API while the method is under review):
  `BMOPFTools.bound_opf_global_optimum(ctx)` estimates a lower bound on the
  global optimum of a solved OPF from the local solution's multipliers (weak
  duality), with no extra solve, and returns an `OpfGlobalBound` with the
  candidate's gap, the reduced-Hessian curvature and a margin breakdown. The
  Float64 evaluation carries rounding and underflow allowances but is not a
  verified enclosure (`rigor = :estimate`). Large models use a sparse LU with a
  comparison-matrix error bound (`dense_limit`, `max_basic_size`,
  `max_workspace_bytes`); `scripts/global_bound/benchmark_enwl.jl` benchmarks
  ENWL feeders outside CI. Impossible row bounds are reported as proved
  infeasibility (`:infeasible`); backend nonlinear blocks are refused at
  intake; results serialize without non-finite numbers. New `GLOBAL` Finding
  codes.
- `method = :verified` (#590, experimental) adds an exact rational reference
  path for small models (exact elimination, a diagonal curvature shift proved
  by exact LDLᵀ, one outward rounding; `rigor = :verified`), against which the
  estimate is checked. Contradictory affine equalities are reported as proved
  infeasibility with an exact, replayable certificate.
- `droop_encoding = :complementarity` (in `solve_opf`, `solve_pf`,
  `solve_feasibility_opf` and `build_opf_model`) writes each Volt-var,
  Volt-watt and DC droop law exactly, as one `MOI.Complements` pair per
  distinct knot (`t = max(0, z)` for a dimensionless hinge argument `z`). A
  Volt-watt cap pairs only its convex knots; concave ones are exact epigraph
  rows. It needs a solver that accepts complementarity pairs natively, such as
  POUNCE, and is refused with an `ArgumentError` on Ipopt and MadNLP. The new
  result block `droop_law_residual` recomputes each law's residual at the
  returned point; `modeled_volt_watt` reports mode `complementarity` with no
  smoothing width, and the post-solve controller check evaluates it with exact
  kinks. Provenance records the number of pairs and epigraph hinges.
  `result["complementarity"]` reports the pair count, the pairs biactive at the
  returned point and the solver's certificate (POUNCE: S/W/none, the stage that
  answered, lowered solves); `profile_solution` raises
  `W.SOL.COMPLEMENTARITY_WEAK`, `W.SOL.COMPLEMENTARITY_UNCERTIFIED` and
  `I.SOL.COMPLEMENTARITY_BIACTIVE`. At a biactive pair the multipliers are not
  unique, so `opf_physical_duals` and `opf_marginal_prices` are `inapplicable`
  and `opf_physical_dual` throws. Hinge variables and pairs are registered
  under model keys (`:ibr_volt_var_hinge`, `:ibr_q_volt_var_hinge`,
  `:ibr_p_volt_watt_hinge`, `:ibr_p_volt_watt_hinge_epigraph`,
  `:dc_converter_droop_hinge`). The tutorial "One curve, four encodings" gains
  the exact encoding as a fifth panel. DC converter droop under this encoding
  is tested on POUNCE against the saturated droop line, at both knots, on the
  slope and in both saturations. The solver guide reports the encoding's cost
  from a 150-snapshot ENWL benchmark (about 25 times slower than softplus on
  Ipopt, objective within 0.05 %) and notes that near a knot the law holds
  only to about the square root of `tol`.
- DC converter droop without a deadband no longer lists the set point as a
  breakpoint: the line through it is straight, and the extra knot left a
  rounding-sized hinge there.
- Piecewise-linear curves (Volt-var, Volt-watt, DC droop,
  `piecewise_linear_value`, `opf_piecewise_linear_expression`): where two
  sloped segments meet, their two ReLU terms are merged into one hinge carrying
  the slope change, and a hinge whose slope change is exactly zero is dropped.
  The curve and every smooth surrogate are unchanged; a curve without a
  deadband now emits one smooth term per knot instead of two per segment, and
  the modeled Volt-watt `hinges` evidence lists one entry per knot. Curves with
  live (parameterized) points keep the unmerged per-segment form.
- `droop_encoding = :convex_hull` now covers phase-to-phase inputs, with the
  window read from the bus's `vpp_min`/`vpp_max` at the monitored pair, and DC
  converter droop (`dc_control = "droop"`): the V–P characteristic is relaxed
  to its exact hull over the port's voltage window from the DC terminal
  bounds, built from the declared SI data so it is the same in every scaling,
  and reported under `droop_relaxation[id]["dc"]`. Previously the first fell
  back to the curve's range and the second was refused. A window inside one
  segment of a volt-var or DC droop law, where the two hull lines coincide,
  is stamped as one equality (`ibr_q_volt_var_hull_equality`,
  `dc_converter_droop_hull_equality`), and every stored hull row is checked
  against the law's vertices in exact arithmetic when it is built.
- Tutorial "One curve, four encodings": the AS/NZS volt-var law under
  softplus, quadratic spline, swish and convex hull, on one curve and on a
  four-bus feeder, and what the global lower bound can prove under each.
  Figures from `scripts/diagrams/generate_droop_encoding_diagrams.py`.
- `droop_encoding = :convex_hull` (OPF only): each Volt-var / Volt-watt law is
  relaxed to the convex hull of its curve over the voltage window that the
  bus's own limit rows impose on the monitored voltage (`vpn_min`/`vpn_max`,
  `v_min`/`v_max`): linear rows, so the model stays a QCQP and the global
  lower bound applies; its global optimum, or any valid lower bound on it,
  bounds the exact laws from below. The rows are built in exact arithmetic
  from the declared breakpoints and ordinates and rounded outward, so they
  contain the declared law for the stored coefficients.
  Volt-watt is exact on a window where its curve is concave. Results report
  each unit's distance from its law under `droop_relaxation`. `solve_pf`, DC
  droop and custom curve expressions refuse it.
- `droop_encoding = :quadratic_spline` (in `solve_opf`, `solve_pf`,
  `solve_feasibility_opf`, `build_opf_model`): Volt-var, Volt-watt and DC
  droop kinks smoothed by the quadratic spline instead of softplus, identical
  to the kinked curve outside a band of half-width `4 ln2·ε` and with the same
  peak error at the same `volt_var_watt_eps`. `softplus = :builtin` emits it
  with native `ifelse` expressions. `droop_encoding = :swish` is the new
  spelling of `softplus = :swish`, which remains accepted. Provenance reports
  the encoding, and the solution check reconstructs a spline volt-watt cap.
- Global lower bounds (#590): the box also bounds monitored voltage
  magnitudes (`u² = |V_a − V_b|²`) from a matching voltage cap or from the boxes
  of the voltages, so the bound applies to cases with inverter-based resources
  instead of reporting their magnitude variables as unboxed.
- `piecewise_linear_value(...; encoding = :quadratic_spline)` evaluates the
  quadratic-spline (quadratic Bézier, Moreau-envelope) smoothing of a
  piecewise-linear control curve. `epsilon` means the same as for softplus:
  the worst-case hinge error is `epsilon·ln 2` for both. The spline is exact
  outside ±`4 ln2·epsilon` of each breakpoint. New
  `piecewise_linear_hull(breakpoints, values, lo, hi)` returns the convex hull
  of the curve's graph over an input interval as linear pieces (concave upper
  and convex lower envelopes), computed exactly and rounded outward. These are
  the numeric building blocks of the planned droop encodings.
- Global lower bounds (#590): the method page "Global lower bounds" gives
  the derivation and how to read a result, and a tutorial, "Is the local optimum
  global?", works through it.
- The feeder-length boundary check (`operational.feeder_length`) finds,
  for each zone and transformer port, whether the far side holds an
  independent source, in linear time instead of one search per zone. Per-zone
  voltage potentials and a depth-first cut-vertex decomposition give each
  zone's answer in time proportional to its degree. Zone groups with
  inconsistent voltage ratios keep the original search. Qualifications and
  reasons are unchanged; `source_side_voltage_range` values agree with the
  previous ones to floating-point rounding (relative 1e-12), because ratios
  are multiplied along a different path. 8,001 zones now take 0.5 s
  instead of 22 s.

- Analysis responses from `execute_analysis`, the CLI (`analyze-case`) and
  the MCP `bmopf_analyze` tool are bounded. Every array, and every object
  with more than `max_list_items` keys (default 100), keeps its first
  entries (objects in sorted key order). `result.truncations` lists each
  shortened collection with its JSON Pointer, kind, full length and the
  number kept. The top-level Finding list is never shortened. The value is
  recorded in the request parameters, and `max_list_items=0` (`--max-list-items
  0`, `"max_list_items": 0`) returns everything. The Julia `analyze` result
  and `render_json` are unchanged. SAPN campbelltown's response drops from
  31 MB to 3.3 MB. The response schema gains the optional
  `analysisResult.truncations` property.

- `collapse_closed_switches` and `remove_open_switches` (and so
  `simplify_network`) no longer scan the whole network per switch. The
  collapse redirects references through a bus index and re-evaluates only
  the switches at the two merged buses, in the same walk order. It keeps
  the same log, including the conflict entries repeated on every walk. The
  open-switch pass keeps a reference count per bus instead of scanning for
  each endpoint. Output is unchanged. 8,000 switches now collapse in 0.28 s
  instead of 6.4 s, and SAPN campbelltown simplifies in 0.5 s instead of
  3.4 s.

- The public analysis and validation passes (`operational_analysis`,
  `domain_rules_check`, `connectivity_analysis`, `voltage_level_analysis`,
  `provenance_analysis` and the other passes `analyze` runs) open the
  per-run memo themselves when called directly, so a direct call also
  builds whole-network indices once instead of once per transformer or
  zone. Results are unchanged; inside `analyze` the existing memo is reused.

- Case-log hashing (`write_case_log`, scenario sweeps) hashes the canonical
  network's UTF-8 bytes instead of the `String`. SHA.jl's `String` method
  takes time proportional to the square of the length, so a large network
  could take hours to hash (2 MB took 8 s, 4 MB took 32 s). Digests are
  unchanged.
- The terminal-usage result is capped. `results[:domain_rules]["terminal_conventions"]`
  no longer carries the per-reference `usage` ledger by default. It reports
  `usage_summary` (counts by reference status and component type) and up to
  `[domain_rules] terminal_usage_witness_limit` (default 20) example rows in
  `usage_witnesses`, problem references first. `W.CONV.TERMINAL_UNCLASSIFIED`
  caps its `usage` and `buses` evidence to the same limit and adds
  `n_usage`, `n_buses`, `usage_truncated`, `buses_truncated` and
  `witness_limit`. Set `terminal_usage_ledger = true` to restore the full
  ledger and the full Finding evidence. The CLI (`analyze-case
  --terminal-usage-ledger`), the MCP `bmopf_analyze` argument
  `"terminal_usage_ledger": true` and `execute_analysis(net;
  terminal_usage_ledger=true)` expose the same opt-in and record it in the
  request parameters. On large feeders the ledger was about 90% of the JSON
  report and of the `analyze-case` response (55 MB for SAPN harrow, 168 MB
  for campbelltown). Other per-component result lists are not capped, so a
  large case still yields a large report. `render_json` and
  `render(report, "x.json")` write compact JSON by default; pass
  `pretty=true` to indent. Finding codes and severities are unchanged.

- `simplify_network`, `merge_series_lines` and `remove_dangling_lines` no
  longer rebuild the whole connectivity and rescan every bus after each
  edit. The two bus-elimination passes update connectivity in place and
  re-evaluate only the buses an edit touches. They still pick the same bus
  in the same order and write the same `_simplification_log` entries in the
  same order, so the output is unchanged; this includes the existing
  repetition of an inline-shunt `PI_SHUNT_PRESENT` entry once per rescan. A
  3,200-segment chain now merges in 0.07 s instead of 2.9 s. The
  closed-switch and open-switch passes still scan the network per switch.

- DC reference and grounding checks follow the OPF builder (#521). Finding-code
  changes: `E.INT.NO_DC_VOLTAGE_REFERENCE` is assessed per group of tied
  terminals and counts every voltage anchor the builder stamps
  (`perfectly_grounded_terminals`, perfect and resistive `dc_grounding`,
  terminals fixed by equal bounds, one-terminal ports of `V` converters) and
  fires only where topology proves floating, so it no longer fires on networks
  referenced without a `dc_grounding` object, and now fires on a conductor
  that only shares buses with a grounded one. New
  `W.INT.DC_VOLTAGE_REFERENCE_INDETERMINATE` reports groups whose reference
  depends on the operating point (constant-power ports, droop converters,
  zero-power ports carrying a forced current).
  `W.DOM.DC_MULTIPOINT_GROUNDING` is replaced by
  `I.DOM.DC_MULTIPOINT_GROUNDING` (a valid configuration with earth current),
  and `E.INT.DC_NO_VOLTAGE_CONTROL` by `W.INT.DC_NO_VOLTAGE_REGULATION` (a
  network without a `V` or `droop` converter can still have a determined
  operating point). New `I.INT.DC_DEPENDENT_VOLTAGE_MASTER` reports voltage
  masters whose power split the DC network leaves open. Code that matched the
  two retired codes must match the new ones.
- `analyze` is much faster on networks with many transformers. Whole-network
  indices (terminal roles, connection records, source phase relations, the
  downstream-load graph) were rebuilt once per transformer, winding or zone.
  They are now built once per run in a task-local memo that `analyze` opens.
  Per-zone and per-island rescans in the earthing-zone, diversity,
  unloaded-phase and feeder-reach checks are now single passes, and the
  downstream load of a transformer with a parallel supply path reuses a
  cached component total. Findings and results are unchanged. On the 22k-bus,
  7.8k-transformer Texas7k substation, `analyze` takes 18 s instead of 18 min.
  On synthetic feeders, doubling the network doubles each pass's allocation
  and the downstream-load work (`test/profiler_scaling_tests.jl` guards
  both). Two terms are still superlinear in the worst case: the feeder-reach
  boundary search is quadratic in the number of zones, and the parallel-path
  downstream load rescans a component once per distinct from bus that itself
  carries load. A record in `_meta.powerio_source_semantics` that is not an
  object is now skipped by both the analysis and the direct
  `transformer_phase_relation` lookup; a malformed record before the match
  previously made the direct lookup throw. `scripts/bench/profile_scaling.jl`
  times cases and checks two runs for identical findings and results.

- IBR Volt-Watt inputs (#524): the integrity check reports a device whose
  active Volt-Watt law selects a base it does not declare (`s_max` for
  `S_MAX`, `p_max` for `P_MAX`, `p_avail` for `P_AVAILABLE`;
  `E.INT.VOLT_WATT_BASE_MISSING`; the base was
  silently zero, so the cap was `P ≤ 0`), and `p_limits` outside
  `0 ≤ p_low ≤ p_high ≤ 1` (`W.INT.VOLT_WATT_PLIMITS`), and a negative selected
  base, which inverts the curve (`E.INT.VOLT_WATT_BASE_NEGATIVE`; a
  charging-only device has no meaningful Volt-Watt curtailment). The `P_AVAILABLE` base
  now splits `p_avail` over the coils in proportion to `s_max` (equal shares
  when the ratings sum to zero), the rule augmentation already used to derive
  `p_max`; the builder, `solution_check`, augmentation and the PV scenario
  pass share one helper. A device with unequal coil ratings and a
  `P_AVAILABLE` profile gets a different per-coil cap than before.
- Step-voltage regulators (`single_phase_autotransformer`,
  `open_delta_regulator`) refer their series impedance as OpenDSS does at an
  off-nominal tap. OpenDSS holds each winding's per-unit leakage constant on
  its tapped voltage base; a regulator's two-winding equivalent is tapped on
  the regulated winding (`a` for Type B, `1/a` for Type A), so the
  source-referred impedance `Z_from + Z_to` does not change with the tap. This
  is a convention for OpenDSS parity in the absence of per-tap impedance data;
  a physical regulator's impedance varies slightly with the tap.
  The regulated-winding impedance was previously referred by `n_eff² = 1/tap²`,
  which left a Type B regulator at tap 1.05 with a 3.8 % smaller no-load-to-load
  voltage change than OpenDSS. The OPF builder, the `transformer_yprim` export
  and network Ybus assembly change together; the primitive now agrees with
  OpenDSS's within 1.4e-8 at taps 0.95 to 1.10, Type B and Type A, and both regulator comparisons
  meet the default OpenDSS tolerances (#559). The reference is OpenDSS's
  two-winding equivalent of a regulator, tapped on its regulated winding, not
  its physical series/common-winding representation. The schema descriptions
  of the regulator series fields now state their base.
- Marginal prices: `opf_marginal_prices(ctx)` reads the marginal price of
  active and reactive power across every load, generator, IBR and
  voltage-source coil of a solved OPF, and across any terminal pair named as a
  probe port, from the duals of the Kirchhoff current law rows. The price of a
  port between terminals `a` and `b` is `conj((μ_a − μ_b)/(U_a − U_b))`, which
  covers phase-to-neutral, phase-to-phase, delta and phase-to-earth
  connections with one expression and needs no extra solve.
  `solve_opf(net; marginal_prices=true)` and
  `extract_result(ctx; marginal_prices=true)` write the same content to
  `result["marginal_prices"]`. The report is `inapplicable` without a locally
  optimal solution, duals, an objective, or with discrete variables, and
  `indeterminate` when multipliers are not unique or a self-check against the
  device power rows fails; a port whose voltage is near zero has no price. New
  `PRICE` Finding codes. Load, source and converter ports of the DC network
  are priced from the DC KCL duals (`dc_node_duals`; `component_type`
  `:dc_load`, `:dc_source`, `:dc_converter`). Each load coil also carries the
  price of its nominal demand (`nominal_active_price`,
  `nominal_reactive_price`), which for a voltage-dependent load is the
  delivered-power price times the share of the nominal power drawn at the
  solved voltage. `opf_marginal_prices(ctx; decompose=true)` and
  `solve_opf(net; marginal_prices=:decomposed)` split every price into
  `:energy`, `:loss`, `:demand`, `:voltage`, `:congestion`, `:device` and
  `:other` parts
  that sum to it, by the response of the network to a withdrawal with the
  dispatch held; the parts of the published 15-bus case agree with the paper's
  decomposition. The energy, loss and demand parts are given only when the
  solved objective is the generation cost, the sources share one tariff, and
  an inventory of losses and consumption accounts for the objective part;
  otherwise that part is given whole as `:objective`. New code `W.PRICE.DECOMPOSITION_INDETERMINATE`. The prices reproduce the published 15-bus case of Papavasiliou
  (2018), with and without a binding line limit, to the last printed digit.
- Load decomposition: `BMOPFTools.load_components(net)` returns the coils of
  every load as `LoadComponent` values, each with its terminal pair, nominal
  power and voltage, and a `LoadVoltageLaw` for active and reactive power
  (constant, linear and quadratic terms in the voltage magnitude, or an
  exponential term). `load_power(component, voltage)` evaluates the power and
  `load_admittance(component)` gives the constant-impedance part as an
  admittance; `load_law_terms(law)` reads any law as a list of power-law
  terms; `load_voltage` gives the voltage across a component from a
  dictionary of node voltages; `load_node_indices` and `stamp_load_admittance!` place a component
  in a nodal matrix. These are the components `ybus_linearized` and
  the OPF load constraints already use; downstream tools no longer need the
  internal sub-load helpers. The nine names are public and not exported.
- Public API surface: 21 documented names that are supported but not exported
  are now declared `public` (Julia 1.11 and later) and listed on the API
  reference with the `BMOPFTools.` prefix: the OPF scaling policies
  (`SIUnitsScaling`, `ClassicPerUnitScaling`, `ConsistentPerUnitScaling`,
  `ZonePerUnitScaling`, `AbstractOpfScalingPolicy`) and their accessors
  (`opf_scaling_policy`, `opf_scaling_policy_data`, `opf_ac_coordinate_bases`,
  `opf_dc_coordinate_bases`), `register_opf_constraint!`, the semantic-block
  registry, `nwinding_yprim` (which gains a docstring), `migrate`,
  `powerio_version`, `voltage_zone_summary`, and the `render_*` backends. No
  export was added or removed. `test/public_api.toml` records the exported and
  public names and a test compares it with the module; the documentation build
  now requires every public name, not only every export, to be in the manual.
- Line geometry, realizability and provenance: `compile_linecode` and
  validation now judge overlap by the outside radius of a construction, so
  two cables whose assemblies interpenetrate are rejected although their
  cores do not touch (`E.DOM.GEOM_CONDUCTOR_OVERLAP`). A cable with
  `t_insulation = 0` is rejected (`E.DOM.WIRE_CABLE_LAYERS`); it used to
  compile to an infinite `B_from`, and matrices that are not finite are no
  longer written. A bare conductor that touches or cuts the earth surface
  (`0 < y ≤ cap_radius`) is rejected by the compiler, by
  `overhead_line_constants` and by validation (the thin-wire capacitance was
  negative below `y = radius/2`), and `charge_simulation` refuses a conductor
  closer to the plane than `y/radius = 1.05`, below which its resolution fails
  (27 % error at 1.001). The equivalent radius of a concentric neutral is
  computed without the power `R^(k−1)`, which underflowed for a dense strand
  ring. The geometry provenance check (`W.PROV.GEOMETRY_MISMATCH`) also
  compares the `i_max` ratings carried from `wire_data` and reports a shunt
  conductance the derivation never produces; `detail["fields"]` names what
  differs.
- DC networks, post-solve checks and grounded bounds: `solution_check` now
  assesses a `dc_branch` `p_max` (`E.SOL.DC_THERMAL_VIOLATION` with
  `detail["field"] == "p_max"`), which a power flow does not enforce, and the
  lossless converter coupling: the DC port power, from the reported `dc_bus`
  voltages and the port current, against the sum of the AC coil powers (new
  `W.SOL.DC_CONVERTER_BALANCE`, a failed check). A perfectly grounded DC
  terminal whose `v_dc_min`/`v_dc_max` interval excludes zero is reported as
  `E.DOM.DC_VBOUND_INVALID` (`detail["grounded"]`) and rejected when the OPF
  model is built; the builder used to fix the terminal at 0 V and drop the
  bound, returning a point outside the case's own limits.
- Solution check, IBR and generator ratings: `solution_check` now reads a
  solved point the way the OPF builds it. The Volt-Watt cap of a
  `SINGLE_PHASE` IBR is evaluated on its coil voltage for a phase-to-neutral
  or phase-to-phase reference (a phase-to-phase unit was read at its
  phase-to-earth magnitude, so a dispatch far above the cap passed), and a
  Volt-Watt base the device does not declare is a zero base, as in the solve.
  The smaller `i_max` entry bounds the one current of a single-coil unit, and
  the trailing `i_max` entry bounds the neutral return current of a
  `FOUR_LEG` IBR or `WYE` generator (`E.SOL.IBR_VIOLATION` /
  `E.SOL.GEN_VIOLATION` with `detail["field"] == "neutral_current"`); both
  limits were unchecked. The schema description of `ibr.i_max` states that a
  `THREE_LEG` entry bounds a coil current, not a conductor current.
- Findings, regional practice: three triggers no longer report a standard
  practice as suspect. `I.PROV.DSS_DEFAULT_KV` needs a recorded OpenDSS import
  or another OpenDSS default fingerprint, because 115 kV and 12.47 kV are also
  real North American system voltages (`detail["corroboration"]`; unreported
  matches stay in `opendss_defaults["default_voltage_matches"]`), and its
  message and `detail["matched_voltage_v"]` give the configured fingerprint
  voltage that matched. `W.DOM.XFMR_STEP_UP` skips a transformer whose
  downstream side is modeled as a single-wire zone consistent with SWER.
  `I.PROV.IMPEDANCE_TRANSFORM_KR` reads LV use in a delta-fed section as
  three-wire by construction (`delta_fed_three_wire_context`,
  `n_lv_delta_fed_lines`) instead of advising a neutral-rise review.
  Delta-fed is now decided per electrically connected section from the
  connection of the winding that lands there, including `n_winding`
  secondaries, for this hint and for `I.PROV.KRON_LIKELY`; it was decided per
  nominal voltage from `wye_delta` units only, so a separately sourced feeder
  could inherit a neighbor's delta supply. The `W.INT.WYE_WITHOUT_NEUTRAL`
  message states the reference the solver uses and asks which connection was
  intended, and `detail` carries `modeled_reference`.
- Findings, second review of the regional, noise and contract changes:
  - The supply side of an isolating transformer is the side nearer a voltage
    source, not winding 1 or `bus_from`, so reordering an `n_winding` record
    no longer changes whether a section is delta-fed. `I.PROV.KRON_LIKELY`
    uses the same section evidence as `I.PROV.IMPEDANCE_TRANSFORM_KR` and is
    worded conditionally when the supply is unresolved
    (`detail["supply_status"]`).
  - `W.INT.WYE_WITHOUT_NEUTRAL` is decided from the device's terminal map with
    the helper the solver uses. It now also covers a three-entry map on a
    four-wire bus, and no longer fires for a map that names one of several
    neutral terminals. `detail["bus_neutral_terminals"]` lists what the bus
    has.
  - The Kron, positive-sequence and permutation contracts return
    indeterminate for a line or linecode whose series resistance and reactance
    blocks differ in size; a 1×1 block was broadcast and passed, a 2×2 block
    threw.
  - The aggregated `I.PRE.XFMR_COIL_UNASSESSED` Finding keys its records by
    `subtype/id` and lists `detail["transformers"]` as subtype and id pairs, so
    two subtypes reusing an id stay distinct through `expand_findings`. The
    per-transformer headroom Findings carry `subtype` in `detail`.
  - `I.PROV.SWER_ZONE` says the modeled topology is consistent with SWER; a
    metallic neutral left out of the data gives the same signature.
- Findings, report noise: `I.PRE.SINGLE_SOURCE` is removed. It fired on the
  one-source condition the specification requires; the fact stays in
  `results[:preflight]["topological_risk"]`, and any other source count is
  `W.SPEC.N_SOURCES`. `I.PRE.XFMR_COIL_UNASSESSED` is raised once per reason,
  listing the transformers in `detail["transformers"]`, when they are outside
  the coil-headroom screen's domain by subtype or bank count, instead of once
  per transformer; it has the roll-up shape, so `expand_findings` restores the
  per-transformer Findings. Missing or invalid data is still reported per
  transformer. The reports show the modeled voltage-source count instead of a
  "Single point of failure" row; the `single_point_of_failure` result key
  stays as a count predicate.
- Terminal roles: with declared `terminal_conventions`, a conductor declared as
  a phase is no longer treated as a bus neutral because it is named `n` (#494).
  Ingest now stamps every bus with its declared neutral, or with an explicit
  "no neutral", and the bus-level lookup honors it everywhere: OPF voltage and
  sequence limits, objective terms, start values, the post-solve validator,
  analysis, case preparation and infeasibility diagnostics. Entry points that
  accept a network not read through `parse_bmopf` resolve it the same way on a
  copy. Previously such a conductor lost its phase-to-ground bound, gained a
  phase-to-neutral reference, and could be grounded at a source bus.
- Infeasibility diagnosis:
  - `solve_feasibility_opf` in per-unit (the default) penalized per-unit slack
    variables weighted by `(I_base/I_ref)²`, which made a milliampere residual
    far smaller than the solver tolerance: feasible cases stopped with ~2 mA of
    slack that an SI solve drives to ~1e-10 A, and `diagnose_infeasibility`
    reported them as infeasible. The slack variables are now amperes in both
    unit modes (entering per-unit KCL as `cs / I_base`), so the objective and
    the converged slack match the SI solve.
  - `diagnose_infeasibility`: `fraction_of_total` is each bus's share of the
    squared total slack, so the shares sum to one (it divided by the L2 norm
    before). Near-bound phases in a bus's `voltage_violations` are labeled
    `at_lower_bound:`/`at_upper_bound:` with the bound, instead of
    `undervoltage:`/`overvoltage:` with a `<`/`>` that held at equality.
- Finding checks, four defects found by new code-coverage tests:
  - JSON Schema Findings (`E.SCHEMA.*`, `I.SCHEMA.OTHER`) carried the path
    brackets in `component_type` and `component_id` (`Symbol("[load]")`,
    `"[l]"`); they are now `:load` and `"l"`. For a transformer the id is the
    unit, with its subtype in `detail["subtype"]`, not the subtype itself.
  - `I.DIV.LOAD_IMBALANCE` was never raised on a case with a single load, and
    diverged when a load's phases mixed import and export. The spread is now
    referred to the mean setpoint magnitude, `(max − min) / mean(|p|)`, which
    equals the previous value for setpoints of one sign; `detail` adds
    `spread_w`, `mean_abs_setpoint_w`, `p_nom` and `mixed_sign`.
  - `W.DOM.DC_VBOUND_INCONSISTENT` compared `vdc_ll_max` with twice the largest
    `|v_dc_min|`, which is the negative pole's ceiling, and so reported
    feasible bipoles. It now compares the line-to-line band with the
    pole-to-pole interval the line-to-ground bounds allow, in both directions,
    and `detail` carries `ll_reachable_min`/`ll_reachable_max` in place of
    `lg_floor`.
  - `check_terminal_permutation_invariance` threw a `BoundsError` when a source
    line's terminal map was missing or shorter than its matrix, reported a
    missing target map as `E.CONTRACT.TERMINAL_ORDER_MISMATCH`, and returned
    `:passed` when both sides repeated a label or named a terminal their bus
    does not declare. Each endpoint map is now resolved against its own bus
    (one distinct, declared terminal per matrix coordinate); anything else
    returns `W.CONTRACT.PERMUTATION_INDETERMINATE`. Inputs therefore need a
    `bus` table with `terminal_names`.
- Objectives: the smoothing scale of a `:magnitude` voltage or current term at
  a bus with no `v_max`/`v_min` was 1 V in an SI model (`per_unit=false`) but
  the bus voltage base in per-unit, so one `eps_rel` smoothed differently in
  the two unit modes. SI models now fall back to the bus's classic per-unit
  voltage base, matching per-unit and the documented contract.
- Line constants: `line_geometry` gains `capacitance_model` (`"thin_wire"`
  default, `"charge_simulation"`), also a keyword of `overhead_line_constants`
  and recorded in the compiled linecode's `derivation`. The thin-wire kernel
  (OpenDSS LineConstants parity) is inaccurate for thick, closely spaced
  conductors and gives a positive opposite-core mutual for touching insulated
  cores; `compile_linecode` now warns and `analyze` reports
  `W.DOM.GEOM_THIN_WIRE` when (r_i + r_j)/d > 0.5 for a pair under
  `thin_wire`. The charge-simulation kernel resolves each conductor's surface
  charge and keeps the Maxwell sign pattern (#503).
- Augmentation and DER placement:
  - `augment_case`, `add_generators` and `add_ibrs` accept the `SummaryReport`
    returned by `analyze` (or its Symbol-keyed `results`) as `analysis`. An
    `analysis` holding none of the sub-results a function uses is an
    `ArgumentError` instead of being silently recomputed (#499).
  - The reactive-capability rule for `q_capability_pf = 0.95` was labeled
    `IEEE1547-2018_cos_phi_0.95` and tagged `:standard`, but IEEE 1547-2018
    sets reactive capability from nameplate kVA. Any pf other than 0.90 is now
    recorded as `cos_phi_<pf>_P_based` (IBRs: `…_ibr_default`) with confidence
    `:heuristic`; the EN 50549-1 labels for pf = 0.90 are unchanged. Manifests
    that match the old label must be updated (#500).
  - `add_ibrs` rejects a `prime_mover` outside the data-model values (`PV`,
    `BATTERY`, `GENERIC`, `STATCOM`, `DSTATCOM`), and the augment pass writes
    `p_min = -p_max` for a `BATTERY` without one (rule
    `BATTERY_symmetric_charge`, `:heuristic`) (#501).

- Network models & data documentation review (November 2026): the section is
  checked against the implementation and regrouped into concepts, component
  guides, data model reference, and import & export.
  - The units, grounding and load-model tutorials use bundled fixtures and
    every block runs at documentation build.
  - Corrected statements that contradicted the code, among them the transformer
    no-load shunt placement, terminal-role inference, `_meta` persistence,
    `n_winding` key names, leakage placement on OpenDSS import, the `n_ref`
    return, what `to_pmd` drops, and the `transformer_yprim` behavior for an
    ideal transformer.
  - The device-indexing, connection-map and transformer phase-relation
    references state their rules in the present tense; no rule changed.
  - New "Anatomy of a case" page.
  - `W.LOAD.NL_NO_VMIN` no longer describes a fixed 0.5 V_nom load-voltage
    floor; without a lower voltage bound the load model has no floor.
- Profiler review (November 2026): the electrical and geospatial profiler was
  checked against wiring and earthing practice in North America, Europe, Japan
  and Australia, and against 220 networks for false flags. Each fix is pinned
  by a regression test; where OpenDSS or the power-flow engine can express the
  case, by that oracle too.
  - **Voltage reference.** A transformer's internal neutral impedance
    (`r/x_neutral_*`) and a line's shunt admittance to earth are finite
    references. Impedance- and resonant-earthed islands, and unearthed delta
    islands with modeled capacitance, no longer raise
    `E.INT.NO_VOLTAGE_REFERENCE` or `E.PROV.FLOATING_NEUTRAL`.
  - **Transformer banks.** Single-phase units that join the same two buses on
    different conductors (wye bank, open-wye/open-delta, V-connection) are one
    branch (`results[:connectivity]["transformer_banks"]`) supplying the union
    of their legs: no `W.CONN.MESHED` or `W.PROV.PHASE_COUNT_EXCEEDS_SUPPLY`.
  - **High-leg delta.** Power units beside a center-tapped unit are not a second
    voltage level (`E.VOLT.LEVEL_MISMATCH`, `W.VOLT.XFMR_RATIO`); the bus is
    reported at the leg voltage and listed in `mixed_phase_to_neutral_buses`.
  - **SWER zones** need a branch that witnesses the earth return. A two-wire or
    branchless single-phase section behind a transformer is now `single_phase`;
    `n_swer_zones` on the bundled SWER deck is 1, not 2.
  - **`n_winding` DELTA windings** propagate a per-conductor bus nominal (it was
    √3 too low).
  - **AC sections joined over a DC link** are one network
    (`results[:connectivity]["dc_links"]`).
  - **Declared terminal roles** are honored by the grounding analysis and the
    neutral power-limit check on a hand-built case, not only the name `n`.
  - **Report consolidation.** `analyze` reports an `I.`/`W.` code raised on
    more than `[report] rollup_threshold` components (default 25) as one
    roll-up Finding; `expand_findings` restores the per-component Findings and
    `is_rolled_up` identifies a roll-up. `I.PROV.LINE_SWITCH_LIKE` is dropped
    for a line that raises `W.DOM.LINE_LOW_IMPEDANCE`, and
    `W.OPS.LINE_UNCONSTRAINED` when `W.PROV.I_MAX_ABSENT` names the same lines.
    `E.` Findings are never consolidated. **Behavior change:** code that counts
    per-line Findings in `report.findings` should call `expand_findings`.
  - **Narrower triggers.** `W.OPS.IMPORT_DEPENDENT` is not raised for a passive
    feeder that declares no generator and no IBR (see
    `results[:operational]["passive_feeder"]`); `W.INT.UNUSED_BUS_TERMINAL`
    ignores perfectly grounded terminals and counts capacitors as users;
    `I.OPS.UNLOADED_PHASE` needs a zone that carries load;
    `W.DOM.DROOP_BREAKPOINT_OUTSIDE_BAND` needs every breakpoint on one side of
    the band; `I.PROV.KRON_LIKELY` needs branches at the level and a non-delta
    supply.
  - **Configuration.** `[provenance.dss_defaults]` and
    `[provenance.switch_like]` now follow the `config` passed to `analyze`.
  - **Coordinate frames.** GDA94/GDA2020, JGD2000/JGD2011, NAD83, ETRS89 and
    NZGD2000 are accepted geographic frames. Local Cartesian frames accept US
    survey feet, kilofeet and miles and raise the length Findings.
    `sideload_coordinates!(...; frame=:cartesian, units=...)` loads OpenDSS
    `Buscoords` as a plane.
  - **New Findings.** `W.GEO.LINE_LONGER_THAN_CHORD`,
    `W.GEO.LENGTH_SCALE_SUSPECT` (a network-wide unit factor) and
    `W.GEO.COORDINATE_OUTLIER` (null-island placeholders, positions far outside
    the network). `W.GEO.WGS84_RANGE` records whether the values are valid with
    the axes exchanged.
  - **One graph for the mesh verdict and its evidence.** Banks and DC links are
    part of the shared branch inventory (`branch_scope` states it), bank
    grouping is resolved per bus pair independently of component ids
    (`transformer_bank_groups`), and the power unit of a high-leg bank keeps a
    ratio check against the bank's line-to-line voltage.
  - **Conductor-level reference.** `E.INT.NO_VOLTAGE_REFERENCE` is also raised
    for a group of conductors that no element ties to the earthed ones, even
    when its island has a reference elsewhere (`detail["scope"]`).
  - **One reading of an inverter.** The control rules of an IBR (coil
    terminals, precedence between power factor and droop, droop bases, DC
    coupling) live in `src/validation/ibr_rules.jl` and are used by both the
    OPF/PF builder and the reference check. An inverter coil is left out of
    the reference graph only when those constraints force both its powers to
    zero, which an independent LP test checks by minimizing and maximizing
    each coil's P and Q.
  - **Banks across primary buses.** Units on different primary buses are one
    bank only when closed switches carry every primary conductor of each
    winding between them. Partial ties are listed in
    `undetermined_transformer_banks` and give a high-leg status of
    `undetermined`; the verdicts are tested for invariance under bus renaming,
    switch reversal and terminal relabeling.
  - **Fixtures.** `test/data/profiler_systems`: North American MGN with
    split-phase service, high-leg open delta, European TN four-wire, unearthed
    delta island (referenced and not), Japanese three-wire with V-connection,
    Australian MEN.
  - **Documentation.** A "Profile a case" section ordered tutorial, how-to,
    explanation, reference, with four executed tutorials (first messy case,
    system types, OpenDSS port, spatial cleanup), two how-tos (thresholds,
    accepting findings), a grounding-findings explanation, and the analysis
    page split into an overview and a result-key reference.

- OPF engine review (November 2026): correctness fixes found by a
  line-by-line audit of the unbalanced IVR engine, each pinned by a regression
  test and, where OpenDSS can express the case, by an OpenDSS oracle.
  - **Per-unit voltage bases** are now assigned per galvanic zone. Buses joined
    by lines, switches, regulators or autotransformers share one base; only an
    isolating transformer changes it. Previously a regulator's `v_nom_*`
    nameplate rescaled the downstream coordinates on top of its tap (a 5 %
    boost solved as 10 %), and a line closing a loop between transformers of
    unequal ratio joined buses with different bases, removing the circulating
    current. SI solves were unaffected.
  - **Line angle windows** (`va_diff_min`/`va_diff_max`) bound phase
    conductors only. They were also stamped on the neutral, whose phasor
    routinely rotates by tens of degrees along a healthy four-wire line, so
    feasible cases were reported infeasible.
  - **DELTA generators** follow the load geometry: two or three distinct
    phase terminals, a two-terminal map is one coil (it was two anti-parallel
    coils, doubling the unit), and a neutral terminal is rejected. Supplied
    `p_min`/`p_max`/`q_min`/`q_max` vectors must have one entry per coil; a
    short vector used to leave the remaining coils unbounded.
  - **Losses include DC branches.** `result["losses"]["p_loss"]`,
    `opf_total_loss` and `opf_element_loss` (new block `"dc_branch"`) count
    DC-conductor I²R, and each `dc_branch` result carries `loss.p_loss`. A
    loss objective could previously route current through a resistive DC tie
    at no apparent cost.
  - **DC voltage droop** acts on the pole-voltage magnitude, so a negative
    pole sags under load like a positive one instead of rising.
  - **Volt-watt with `p_ref = "P_AVAILABLE"`** divides the available power by
    the number of coils, not phase terminals; a phase-to-phase single-phase
    unit was capped at half its available power.
  - **`solve_pf` requires a determined problem.** Generators and AC-only IBRs
    need fixed active power, and reactive power that is fixed or set by a
    constant power factor or Volt-var law; missing and one-sided bounds are
    rejected instead of returning a start-point-dependent answer.
  - **Feasibility OPF** penalizes slack in amperes in either unit system, so
    the reported slack location no longer depends on `per_unit`.
  - A capacitor without `v_nom` is rejected (the 1.0 fallback meant one volt
    in SI and one per-unit voltage in per-unit). An IBR with an unsupported
    topology is rejected instead of being left out of the network with a
    warning. A shared-DC-link balance with `p_dc_min == p_dc_max` is one
    equality row, `:ibr_dc_power_equality`. Apparent-power auxiliaries start
    on their defining equalities.
  - A **minimum power factor of exactly one** stamps the single equality
    `:ibr_minimum_pf_equality` (`Q = 0`) instead of the opposing pair
    `Q <= 0`, `-Q <= 0`, unless a pinned reactive box or a unity constant
    power factor already states `Q = 0` for that coil. Limits below one keep
    their two wedge rows. Likewise a shared-DC-link balance is not restated
    when every coil's active power is pinned and already sums to it.
  - A **two-terminal DELTA generator** applies the tighter of its
    per-conductor `i_max` entries to its one coil current, whichever terminal
    it is listed against.
  - **IBR `p_min`/`p_max`/`q_min`/`q_max` vectors** must have one entry per
    coil, as for generators; a short vector used to leave coils unbounded.
    `solve_pf` checks determinacy coil by coil and counts a reactive control
    law only where the engine stamps it (not Volt-var on `THREE_LEG`, not a
    malformed curve). A multi-coil DC-coupled unit needs each coil's active
    power fixed, since its DC side determines only their sum.
  - **Open switches** no longer join voltage-base zones, and no longer trip
    the same-base check of a custom scaling policy.
  - **Dependent equality rows** are omitted only when static rows already
    in the model imply them: a constant-power-factor equality over boxes that
    pin it, and repeated DC voltage masters on one port (one reference row;
    masters that disagree raise). Bounds supplied as live parameters never
    count as pins, so a shared-DC-link balance stays in force when `p_max`
    is a parameter. An ideal DC conductor between terminals fixed at
    different voltages is rejected instead of carrying a spurious current.
    `solve_pf` waives the active-power setpoint of a single-coil DC-coupled
    unit only when its DC side supplies the determining equation (zero-width
    private balance, droop, or one voltage master per port).
  - **`solution_check` agrees with the engine again** on the semantics
    changed here: line angle windows are assessed on phase conductors only;
    the AC power balance no longer counts DC-branch loss twice (the result
    reports that share as `losses.p_loss_dc`); a two-terminal DELTA
    generator is checked as one coil against its tighter rating; and the
    Volt-watt `P_AVAILABLE` cap is per coil.
  - A flat Volt-var curve over a pinned reactive box is not restated. DC
    voltage masters are grouped by electrical port, so masters joined by
    zero-resistance conductors share one reference row.
  - `solve_pf` confirms determinacy on the rows actually stamped, so a
    coefficient provider that widens a fixed bound is rejected.
  - `solution_check` derives the DC-branch loss share from the case and the
    solved DC quantities (a reported `losses.p_loss_dc` is only
    cross-checked), expects one power record per coil for line-to-line
    devices, identifies neutrals by the case's declared labels, and skips
    neutral and protective-earth conductors in line angle checks, resolving
    terminal roles once per case. Integrity accepts one-entry bounds on a
    two-terminal DELTA generator.
  - DC voltage references are treated as a graph over electrical nodes: a
    reference the others already imply (including the third side of a
    triangle of ports on a bipolar bus) is not stamped, and one that
    contradicts them raises. `solve_pf` rejects free voltage masters whose
    ports close a loop, reading "free" from the built model, and requires a
    standalone `dc_source` to be a fixed injection. Its resolved-row check
    skips devices owned by a custom builder.
  - Line angle windows honor declared phase labels: with
    `terminal_conventions` present, a phase conductor named `n` is bounded;
    the naming convention applies only to cases that declare no roles.
  - `solution_check` reports missing DC voltages or branch currents as
    `W.SOL.INCOMPLETE_RESULT` instead of passing the DC checks vacuously.
  - A loop of ideal (zero-resistance) `dc_branch` conductors is rejected, as
    ideal AC loops already are: its current could circulate undetermined.
    Fixed DC terminal voltages seed the voltage-reference graph, so a master
    that restates one is not stamped and one that contradicts it raises.
  - Source-bus neutral grounding follows declared terminal roles: a source
    phase named `n` is no longer grounded when `terminal_conventions`
    declares it a phase.
  - `solution_check` computes DC-branch loss as r·i² from the case
    resistance and checks each reported drop against r·i, so a claimed drop
    across a zero-ohm conductor cannot offset an AC imbalance. Malformed DC
    evidence (absent or JSON null) is read as unavailable; the active-power
    balance is then not assessed and the verification is indeterminate.
  - New finding codes, so that what the builders reject is reported by
    validation first, from shared detectors: `E.INT.IDEAL_LOOP` and
    `E.INT.DC_IDEAL_LOOP` (loops of ideal conductors) and
    `E.INT.DC_REFERENCE_CONFLICT` (contradictory exact DC voltages).
    `W.DOM.BUS_LIMIT_NOT_APPLICABLE` reports sequence or phase-to-neutral
    limits on a bus where the OPF cannot define them, and
    `W.CONV.PHASE_NAMED_AS_NEUTRAL` a declared phase whose name reads as a
    neutral. `solution_check` reports `W.SOL.DC_OHM_RESIDUAL` and
    `W.SOL.DC_LOSS_SHARE_MISMATCH` under their own codes.
  - **Breaking: ideal AC conductors must have a determined current.** The
    OPF now rejects an ideal conductor (a closed switch pole, or a line
    conductor with an all-zero impedance row) between two terminals that can
    each supply any current — perfect grounds and source terminals — as it
    already rejected parallel ideal conductors and rings. The usual instance
    is the neutral pole of a four-wire switch between two buses with
    perfectly grounded neutrals: it closes a loop through the earth and its
    current was arbitrary. Validation reports it as `E.INT.IDEAL_LOOP`. The
    conductor is redundant, so leave it out of the terminal maps, or run
    `fix_case`: the new pass `apply_remove_earthed_ideal_conductors` (on by
    default) removes it exactly and records the change in the manifest. It
    runs after the two passes that can create the pattern. A radial feeder
    of ideal neutral conductors between grounded buses, which failed in both
    `solve_pf` and `solve_opf`, is now reported and repaired this way.
  - Ideal transformers are part of the same rule. Two zero-leakage
    transformers in parallel, or one bridged by a closed switch, state one
    voltage relation twice and could share a load in any proportion; the
    builders now reject them, and validation reports ideal `single_phase`
    units as `E.INT.IDEAL_LOOP`. One ideal transformer on its path is
    unaffected, with one exception that is now rejected too: an ideal
    grounded-wye/delta unit connected directly to a voltage source, whose
    zero-sequence current nothing determines. The rule is sufficient, not necessary: an ideal tie between
    two voltage sources is rejected even when power setpoints on the second
    source would pin its current.
  - `fix_case` pads a line shunt matrix that is smaller than the conductor
    count before removing a conductor, so each remaining shunt entry stays on
    its conductor.
  - A terminal declared as protective earth is not a phase in any per-phase
    quantity: `v_min`/`v_max` and `vpn_*` take one entry per phase conductor,
    `vpp_*` and `va_diff_*` one per pair of phase conductors, and the
    sequence objective and reporting functions (`opf_sequence_voltage`,
    `opf_vuf_term`, `opf_report_vuf`) transform the three phases of a bus
    that also carries a neutral and a protective earth. The bound producers
    and `solution_check` index the arrays the same way. **Breaking** for a
    case that declares a protective-earth label and sized these arrays to
    include it.
  - `solution_check` verifies DC voltage-pair bounds (`vdc_ln_*`,
    `vdc_ll_*`, reported as `E.SOL.DC_VOLT_VIOLATION`) and voltage-master
    setpoints (new `W.SOL.DC_VSET_RESIDUAL`), which a result could miss while
    every terminal stayed inside its own band.
  - On the DC side ideal conductors, exact voltage-pair bounds
    (`vdc_ln_min == vdc_ln_max`) and voltage masters share one reference
    graph, so restatements are dropped and contradictions raise; a loop is
    defined by current determinacy, so pinning the poles of an ideal
    triangle no longer hides it and an ideal conductor between two perfect
    grounds is a loop through the earth.
  - Sequence and unbalance limits take their three phases from one
    selection shared by preflight, builder and verifier, excluding a
    declared protective-earth terminal; a three-phase bus with a `pe`
    terminal used to skip the limit silently.
  - `solution_check` tolerates null `dc_bus`/`dc_branch` result blocks, and
    the solution report prints "not assessed" instead of a balance error
    when DC evidence is missing.
  - Open-delta regulators are unchanged: the bank does not connect its neutral
    terminals, and neutral continuity past it stays an explicit line or
    switch. Two OpenDSS cases (ideal and 0.5 ohm jumper) now pin this.

- Add network-reduction tools: explicit-neutral Kron reduction
  (`kron_reduce_neutrals`, ported from PowerOptLab with its tests and
  cross-checked against the PSK-000008 boundary contract), and a prototype of
  robust Opti-KRON error-bounded bus reduction (`opti_kron_model`, uncertainty
  sets, screening, `opti_kron_reduction` with adversarial constraint
  generation, `kron_reduce_buses` to build a solvable reduced case, and
  `lift_solution`). Validated against the IEEE European LV results of
  arXiv:2611.21313; new pages compare all reductions on real feeders. The
  reducers refuse rather than approximate: `kron_reduce_neutrals` rejects
  `FOUR_LEG` IBRs whose neutral return would be removed, and
  `kron_reduce_buses` rejects time-varying eliminated elements, mesh fill-in
  on the physical graph, and slack-represented buses whose limits the fixed
  slack voltage cannot certify.
- An IBR whose static `p_min` equals `p_max` (or `q_min` equals `q_max`) now
  stamps one equality row, registered as `:ibr_p_equality` (`:ibr_q_equality`),
  instead of a zero-width `:ibr_p_lower`/`:ibr_p_upper` pair. The pair has no
  strictly feasible interior, so Ipopt's per-unit path became ill-conditioned
  and, depending on platform rounding, about 1–3% of pinned or constant-PF
  solves landed on a low-voltage root (an intermittent Julia 1.10 CI failure
  in the FOUR_LEG PVSystem comparison). Pinned per-unit solves now take 2
  iterations instead of about 16. Bounds supplied as parameters keep both rows.
  Generators follow the same rule (`:generator_p_equality`,
  `:generator_q_equality`); pinned generators take 2–3 iterations instead of
  5–17.
- Add `sideload_geolayer!`, which explicitly applies the geographic WGS84
  GeoLayer that PowerIO stores in `extras.geojson` to bus `longitude`/`latitude`,
  line `meta.route_geometry` and `meta.crs`, and returns match counts.
  Projected, diagram and unknown spaces, other CRSs and conflicting
  declarations are reported and left unapplied. A coordinate-free case that
  carries such a layer reports spatial status `indeterminate` /
  `unapplied_geolayer` instead of omitting the spatial result.
  A layer from which nothing could be applied reports `indeterminate` /
  `no_features_applied`.
- Voltage-bound coverage counts phase-to-neutral, phase-to-phase and
  positive-sequence magnitude bounds as well as `v_min`/`v_max`.
  `I.PRE.NO_VOLT_BOUNDS`, the preflight lower/upper counts (now with
  `n_with_bounds_by_kind`), diversity `pct_with_voltage_bounds` and the
  benchmark-readiness suggestion no longer report `vpn_*`-bounded buses as
  unconstrained. Benchmark readiness adds `pct_voltage_magnitude_bounds`;
  `pct_v_bounds` remains the phase-to-ground share.
- Supply phase counts (`W.PROV.PHASE_COUNT_EXCEEDS_SUPPLY`) and voltage-source
  rotation classes use the case's resolved terminal roles, so a declared
  neutral such as `"4"` is no longer counted as a phase and a single-phase
  source no longer reads as a zero-sequence profile.
- Galvanic zones, radiality and downstream-load traversal exclude lines and
  closed switches that map only neutral- or earth-role terminals at both ends.
  A neutral bond beside a service transformer no longer merges the secondary
  zone into the primary zone (split-phase classification and solution
  voltage-zone bases), raises `W.CONN.MESHED`, or turns the transformer loading
  estimate into an upper bound. Connectivity results add
  `n_neutral_only_branches` and `neutral_only_cycle_rank`; the physical
  `structure` counts and the earthing islands are unchanged.
  `ZonePerUnitScaling` still requires one power base across a neutral-only
  bond, which carries return current, and the solution voltage-zone summary
  leaves out zones that have only neutral/earth terminals.
- Voltage-level analysis no longer propagates a nominal voltage through lines
  and closed switches that map only neutral- or earth-role terminals at both
  ends, such as primary-to-secondary neutral bonds beside service transformers.
  These bonds no longer raise `E.VOLT.LEVEL_MISMATCH`, `E.VOLT.LINE_CROSSING` or
  `W.PROV.LINE_BRIDGES_VOLTAGE_LEVELS`; return-only buses reached only through
  them are listed in `neutral_only_buses` instead of `unassigned_buses`.
- Speed up OPF solves. Constant-power load currents start at I = conj(S/V) from the voltage
  start, and generator currents from their power-box midpoints, instead of
  zero. On the 498-bus French feeder 84_MVFeeder2628 this cut Ipopt
  iterations from 38 to 22. `resolve_opf!` now warm-starts from the previous
  feasible solution by default (`warm_start=false` restores a cold re-solve).
  Result extraction and the optimization profile read solver values in batches.
  Per-unit scaling no longer deep-copies the private working network, and
  time-series snapshots no longer copy every series step.

- Adopt American English for repository-authored text and new identifiers,
  with contributor and agent guidance. Preserve existing interfaces, accepted
  input aliases, published anchors, citations, and upstream license text (#464).
- Raise the PowerIO.jl dependency floor to 0.11.7.
  Validate typed CVR exponents without replacing them with legacy defaults;
  retain the typed bounded load law and its threshold provenance. Geometry
  regression tests now check resolved overhead matrices and genuinely missing
  geometry separately.
- **Breaking:** `to_dss` refuses exports whose static AC re-import cannot
  establish unchanged component/terminal correspondence and declared ratings
  and bounds. Use `allow_unverified_ratings=true` for independent power-flow
  verification; the warning and structured evidence remain. Keep BMOPF JSON
  authoritative for OPF and Tellegen. This contained powerio#762 (unrated
  equivalent branches acquire 600 A) without removing legitimate constraints.
- Raise the PowerIO.jl dependency floor to 0.11.11. PowerIO 0.11.10 repaired
  powerio#762: absent OpenDSS line ampacity stays absent on import and
  round trip instead of becoming 600 A. The round-trip evidence drops its 22
  source-branch rating entries (601 differences remain), and the regression
  test now asserts that the missing rating survives. `to_dss` still refuses
  equivalent-circuit exports by default because component correspondence
  changes.
- Review the 36 round-trip fixtures individually. Check effective line
  primitives, source and shunt equivalent circuits, grounding, and physical
  feeder ratings; isolate rating and neutral-role defects in focused expected
  failures instead of whole-case structural expected failures.
- Expand the Tellegen guide with five new Norwood screenshots following one
  transformer from geographic overview to schematic and conductor results,
  including capture provenance and case-study qualifications.
- Make the SWER tutorial follow each backbone span's effective linecode and
  exclude source-equivalent branches from feeder-length edits.

- `from_dss` keeps OpenDSS node 0 (an implicit wye star or source return) as a
  distinct, perfectly grounded terminal `n_ref`, separate from the conductor
  neutral `n` (node 4). It was previously merged into `n` and earthed through
  `n`'s grounding impedance. **Breaking:** imported terminal maps can now
  contain `n_ref`; `_meta.earth_terminal_routing` is replaced by
  `_meta.opendss_ground_references`. Re-import the original DSS source to fix
  previously saved imports.
- `from_dss` checks authored transformer `leadlag` against the converted
  phase relation: `lag`/`ansi` are verified and no longer blocking;
  `lead`/`euro` are recorded as a known 60° mismatch and stay blocking.
- Earthing reports describe represented connections and no longer classify
  TN-C-S/TN-S/TT/IT. **Breaking:** `star_earthing` takes `perfect`, `impedance`,
  `none` or `indeterminate` (was `solid`/`impedance`/`none`); `tag` text changed;
  zones gain `star_points`, `neutral_earths` and `protective_system_status`.
  Parallel earth paths combine as admittances. A phase-only voltage source
  counts as a ground-referenced (perfect) infeed. Wire descriptions count
  represented branch conductors, e.g. `mixed (2/4 conductors)`.
- `[provenance.grounding] earth_solid_ohm`/`earth_isolated_ohm` are kept for
  compatibility but ignored; `load_config` warns when a user file sets them.
  The internal `_EARTH_SOLID_OHM` constant is removed.
- Add the BMOPFTools.jl logo: hero banner in the README and docs home, sidebar
  logo, favicon, GitHub social preview, and light, dark, one-color and icon
  variants as SVG/PNG/PDF, generated by `scripts/logo/generate_logo_assets.py`.
  Update the tagline to "Inspect, prepare, and optimize unbalanced distribution
  networks."

- Preserve bus `longitude`/`latitude` in `write_bmopf` by default for Tellegen
  visualization; use `include_coordinates=false` to retain the previous
  omission behavior for strict BMOPF schema consumers. Add a drag-and-drop guide.

- Fix `ybus_passive`, `ybus_linearized` and `ybus_augmented` modeling switches
  with `open_switch = true` as closed; read the schema field instead of a
  non-schema `status` key and reject a non-boolean `open_switch`.

- Fix pilot-discovered verification false positives for zero-rated generator/IBR
  phases and native switch current fields; accept integer-valued JSON powers.
- Add independent demand/PV scenarios, callback-based sweeps retaining failures,
  explicit DER bus/phase selections and new-capacity budgets, and optional
  JSON/Markdown author logs with resolved recipes and structured Findings.
- Add self-contained, tested case-development examples and a progressive tutorial.
- Correct diagnostic overclaims about phase balance, costs, active constraints
  and dimension counts; retain legacy profile keys as descriptive aliases.
- Change low-impedance switch replacement to opt-in; retain shunts/additional
  branch limits and inconsistent or unassessed source-voltage bounds.
- Synthetic thermal inference in `augment_case` defaults to off; request
  `AugmentationRecipe(apply_thermal=true)` to reproduce the earlier synthetic
  rating policy and retain its provenance. `apply_vneg_bounds`/`vneg_max_pu`
  control injection of the `vuf_max` ratio on three-phase buses; existing
  absolute `vneg_max` values are preserved, so remove an old synthetic absolute
  cap explicitly if the ratio is the intended policy. Augmentation never
  overwrites previously generated bounds: rebuild split-phase bounds from the
  source case.

- Replace the IEEE-inspired inline analysis fixture with an original CC BY 4.0
  synthetic workshop feeder and migrate its diagnostic and serialization tests.
- Parse, validate, analyze, and report BMOPF networks, with PowerIO ingestion.
- Provide optional JuMP-based OPF/power-flow and structured solution validation.
- Expose scientific contracts with explicit applicability and stable Findings.
- Provide curated JSON/CLI/MCP execution and reproducible executable metadata.
- Keep restricted MV/LV and ENWL datasets outside the package; retain optional
  external-data integration tests and self-contained synthetic recipes.
- Define a conservative JuMP floor, explicit Julia-floor CI, mandatory backend
  imports in release tests, and fresh-environment extension/solver smoke tests.
- Accept PowerIO 0.11.3's exact archived BMOPF 0.1.0 schema URI; retain strict
  rejection of unreviewed schema revisions and profiles.
- Normalize transformer tap/excitation exchange fields and preserve DSS CVR
  and winding resistance through PowerIO 0.11.1 and later compatible releases.
- Refresh optimizer state after parameter updates before re-solving.
- Verify line limits at both endpoints and signed branch-angle bounds; document
  and test the power-flow nameplate exception.
- Separate exact and modeled Volt-watt controller compliance evidence.
- Accept single-conductor metallic neutral-to-neutral lines and switches; retain
  rejection of asymmetric neutral maps and neutral-only nodal devices.

- Record the copyright holder's CC BY 4.0 grant for bundled fixtures; replace
  IEEE/Kersting geometry data with original synthetic overhead/CN/TS cases,
  independently captured OpenDSS matrices, and live comparisons.

Known release decisions and validation steps are tracked in `RELEASING.md`.
