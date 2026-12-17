# Plan: port the post-OPF operability checker from PowerOptLab

Temporary planning note for a multi-PR series. Delete it when the series
merges (see `AGENTS.md`).

Source: PowerOptLab `check_opf_operability` (`src/problems/operability.jl`,
`src/algorithms/operability_continuation.jl`, about 4k lines; docs page
`problems/operability.md`).

Constraints from the request: cheap, scalable, reliable; no dependency on HELM
(neither ported nor called through PowerOptLab).

## What to keep

- The single-point scope: one solved equilibrium, no envelope or contingency
  claim.
- The honest status vocabulary: a failed sufficient condition is
  inconclusive; local regularity does not identify the high-voltage branch;
  out-of-scope inputs are not applicable, never a pass.

## What to change

| PowerOptLab | BMOPFTools |
|---|---|
| Any generator or IBR makes the result `:not_applicable` | Frozen-dispatch closure: generators and IBRs are constant-PQ injections at the OPF setpoint; OPF tap values are used |
| Finite-difference Jacobian, O(n) residual evaluations, dense SVD O(n³) | Analytic sparse Jacobian (`Y_lin` plus 2×2 load-law blocks through the incidence), one sparse LU, σ_min by inverse iteration (Löf et al. 1992) |
| Grid search over 33 + 12 radii for four geometries | Closed-form radius (the condition is quadratic in the radius); homogeneity in s gives a certified load-margin lower bound |
| User supplies scaling policy and bases | Use the per-unit bases BMOPFTools derives; certificate conclusions are coordinate-free |
| Private imports (`_SubLoad`, `_load_subloads`, ...) plus an upstream audit | Public seam in BMOPFTools; PowerOptLab becomes a thin adapter |
| Legacy aliases, path `dP/dV` branch labels | Dropped; branch identity comes from the no-load-connected certificate |
| HELM reachability | Not ported; the no-load-connected certificate answers the same question |

Continuation, stress campaigns, ensembles and the HELM cross-check stay in
PowerOptLab.

## Literature

- Bernstein, Wang, Dall'Anese, Le Boudec, Zhao, IEEE TPWRS 33(6) 2018
  (arXiv 1702.03310): multiphase wye/delta ZIP existence, uniqueness,
  Jacobian nonsingularity, fixed-point convergence.
- Bazrafshan, Gatsis (arXiv 1605.08511): Z-bus contraction, three-phase ZIP,
  untransposed lines.
- Wang, Bernstein, Le Boudec, Paolone (arXiv 1602.08372); Bolognani,
  Zampieri (arXiv 1403.5031): single-phase forerunners.
- Löf, Smed, Andersson, Hill, IEEE TPWRS 7(1) 1992: sparse minimum singular
  value as a voltage stability index.
- Aolaritei, Bolognani, Dörfler, IEEE TPWRS 33(6) 2018: distributed
  determinant-based index for radial feeders.
- Lee, Nguyen, Dvijotham, Turitsyn, IEEE TCNS 6(3) 2019; Simpson-Porco,
  Dörfler, Bullo, Nat. Commun. 7 10790 2016: robust regions and closed-form
  collapse tests (later feature, not the single-point checker).
- Krawczyk / interval Newton (Alefeld 1994; IJEPES 2012 current-injection
  power flow): rounding-verified, optional for small cases.
- Chiang, Wang, Flueck, IEEE TPWRS 1997 look-ahead margin (estimate only;
  citation to verify).
- Book guardrail: misconception `iteration-failure-proves-infeasibility`,
  claim LOAD-CONTINUATION-001.

Expect the Bernstein-type certificate to be inconclusive at heavily loaded OPF
optima sitting on the voltage floor; measure the pass rate (PR 3) before
fixing tier wording.

## Evidence tiers

`none` → `local_regularity` (Jacobian nonsingular at the point, σ_min,
critical buses; one sparse LU) → `local_uniqueness` (Newton–Kantorovich or
contraction ball around the OPF point) → `no_load_connected` (region contains
the no-load solution and the point; load-margin lower bound). Never
"certified": "sufficient condition holds (Float64)".

## Integration

- `check_operability(net, result; config)` returns check records in the
  profiler schema (`id`, `category`, `applicability`, `outcome`, `worst`).
- `[solution.operability]` config section; `profile_solution` runs it;
  `local_regularity` on by default once benchmarked, certificates opt-in;
  `solve_opf(...; operability=true)` like `global_bound=true`.
- `verdict["operability"]` beside `optimality`; never changes feasibility
  status; coverage entries; summary phrase.
- The OPF voltages are the candidate; no power flow is solved.
- Closure recorded as `frozen_dispatch`; volt-var later as a
  voltage-dependent injection; unsupported elements → not applicable with
  reasons.
- Finding codes in `docs/src/findings.md`; `bmopf_verify_solution` section
  `operability`; `knowledge/executable.toml` entries; recipe when exposed.

## Docs

Split by page type: `operability_explained.md` (explanation),
`howto_operability.md` (how-to), fields in `solution_file_reference.md` /
`results.md`, codes in `findings.md`, keys in `config_reference.md`; later a
SWER tutorial section with asserted `@example` conclusions.

## Tests

- Two-bus constant-PQ closed form (nose and both roots); low-voltage root as
  a negative fixture that never reaches `no_load_connected`.
- Singular Jacobian at the nose (boundary).
- Analytic Jacobian vs finite differences of the residual (consistency).
- Residual agrees with the KCL recheck in `solution_residuals.jl`.
- Benchmarks: Texas substation case, ENWL feeders.

## PR series

| PR | Repo | Content |
|---|---|---|
| 0 | multi-graph-book | PSK claims for tier semantics, branch identity, inconclusive sufficient certificates |
| 1 | BMOPFTools | Public seam: frozen-dispatch residual + analytic sparse Jacobian |
| 2 | BMOPFTools | `check_operability`: LU regularity, σ_min, critical buses, load-scale tangent; Findings, config, verdict, MCP, `solve_opf(...; operability=true)` |
| 3 | BMOPFTools | No-load-connected certificate, closed-form radius, margin lower bound; radial tree-path \|Z\| bound, meshed exact solves under a budget |
| 4 | BMOPFTools | Candidate-centered Newton–Kantorovich; Newton correction distance; optional Krawczyk |
| 5 | BMOPFTools | Explanation, how-to, tutorial section |
| 6 | BMOPFTools | Controller closures (volt-var Q(V), PV) |
| 7 | PowerOptLab | Adapter onto the public seam; keep HELM, continuation, stress there |

Research risk: transformers (ratios, shunts, delta) break the tree-path
\|Z\| bound; PR 3 may need block bounds or the exact fallback.

## PR 1 status

Branch `claude/operability-checker-port-ef1829`. Public, unexported:
`frozen_dispatch_equilibrium`, `FrozenDispatchEquilibrium`,
`frozen_dispatch_scope`, `equilibrium_voltages`, `equilibrium_residual`,
`equilibrium_jacobian` (`src/io/frozen_dispatch.jl`). Composition of
`project_solution` → `dispatch_as_loads` → `ybus_linearized` +
`load_components`; source terminals and the source-bus neutral fixed.
Tests: `test/frozen_dispatch_tests.jl` (closed form, identity, FD
consistency, scope, serialization), `test/frozen_dispatch_opf_tests.jl`
(KCL at OPF points, pinned tap discriminates). Validation-matrix row
`frozen_dispatch`. No Finding, contract or PSK link yet: those come with
PR 2, which needs the book's PSK claims (PR 0).

Notes for PR 2:
- Jacobian is in SI; scale rows/columns by the per-unit bases before σ_min.
- Generators/IBRs on a voltage-source bus are dropped (provenance
  `dropped_on_source_bus`).
- Out-of-scope reasons are stable strings; map them to `not_applicable`.

## PR 0 status

multi-graph-book#13 (branch `feature/operability-psk`): PSK-000020 (regular
Jacobian is local uniqueness, not branch identity; σ_min depends on the
base) and PSK-000021 (failed sufficient certificate is inconclusive), claims
LOAD-REGULARITY-001 / LOAD-CERTIFICATE-001, closed-form witness. Both PSKs
are `not_applicable` on the executable side; repin after both sides merge.

## PR 2 status

Branch `claude/operability-regularity-check`, stacked on PR 1. Exported
`check_operability` (`src/validation/operability.jl`); `[solution.operability]`
config; `verdict["operability"]` plus a check record of category
`operability` (never feasibility); `solve_opf(...; operability=true)`;
`execute_solution_verification(...; operability=true)` and the MCP flag.
PSK-000020 is linked through `[[finding_knowledge]]`, not a `[[contract]]`:
contract Finding codes must live in `src/knowledge/contracts.jl`.

Decisions to revisit:
- The load-scale tangent moved to PR 3: the constant-impedance share of each
  load is folded into Y, so scaling the demand needs that share split out,
  and it belongs with the margin lower bound.
- `near_singular_ratio = 0.1` is chosen on the two-bus case (fires within
  about 0.1 % of the nose there); measure on ENWL/Texas in PR 3.
- Off by default in `profile_solution` until benchmarked.
- `write_solution` drops the `operability` block (recomputable); the
  execution-response schema gained an optional `verdict.operability` and the
  `operability` check category without a `schema_version` bump.

## PR 3 status

Certificate and tangent built on `claude/operability-certificate`, stacked on PR 2.

- Certificate in coil space (`src/validation/operability_certificate.jl`):
  one complex sparse LU of Y_ff, one solve per coil, term-wise bounds of
  each load law on the annulus, a radius grid plus the candidate radius.
  On by default (`certificate = true`), budget `certificate_max_coils = 2000`.
- Spare terminals are left out of Y_ff as they are of the Jacobian.
- Tier ordering: `no_load_connected` is reported only on a regular point;
  on a singular point the certificate Findings are still raised but the tier
  stays `none`.
- Open: measure the coverage and cost of the certificate on ENWL and the Texas
  substation; the norm is a weighted infinity norm with |K| entrywise, which
  can be loose on meshed or long feeders (block bounds are a fallback).

## PR 6 status

Droop closure on `claude/operability-droop-closure`, stacked on PR 5 (#780).

- User decision (2026-12-17): close on the smoothed law the OPF solved with;
  the exact piecewise-linear curve is too slow (and would fail the residual).
- The OPF records `modeled_volt_var` (and `modeled_volt_watt` already);
  `src/io/droop_law.jl` evaluates a record and bounds |f|, |f'|, |f''|.
- `controllers = "droop"` default in `check_operability`;
  `frozen_dispatch_equilibrium` keeps `:frozen` as its default.
- Closed only where the monitored voltage is the coil's own; Volt-watt only
  when the cap binds alone. Others listed under
  `I.SOL.OPERABILITY_CONTROLLERS_FROZEN` with a reason.
- Open: power-factor closure is unnecessary (tied to held P); PV-bus
  (voltage-setpoint) generators are not modeled by the OPF and stay frozen.

## PR 7 status

Limit margins and grid strength on `claude/operability-margins`, stacked on PR 6 (#782).

- `limit_margins`: first limit along `load` and `ibr_active_power` directions,
  first-order from the factorized Jacobian (one solve per direction);
  bus v/vpn/vpp and line i_max. Not yet: sequence, transformer, switch limits.
- `grid_strength`: Thevenin impedance of the passive network (Z-share of loads
  subtracted from eq.Y) seen by each IBR in its own voltage pattern; SCR with
  `W.SOL.OPERABILITY_WEAK_GRID` below `scr_min = 3`.
- Next candidates: regulation reserve summary (taps/IBRs at limits),
  dV/dP and dV/dQ sensitivities behind a budget.

## PR 8 status

Regulation reserve on `claude/operability-reserve`, stacked on PR 7 (#783).
Taps at bounds, IBR reactive/active reserve and binding limits, Volt-var
region from the declared breakpoints; reported for every applicable status.
PR #784.

## PR 9 status

Review fixes on `claude/operability-review-fixes`, stacked on PR 8 (#784):
`summary` block and Markdown headline; margin `scale`/`beyond_horizon` and no
reversal limits; generators and the Volt-watt cap in the reserve; shared
voltage-limit/i_max helpers with the profiler; tangent derived from the
margins' load direction; field reference page; explanation reordered.
Benchmark of the new stages on ScalingOPF follows (local only).
