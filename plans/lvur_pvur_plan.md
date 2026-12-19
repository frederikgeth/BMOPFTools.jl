# Plan: LVUR and PVUR bus limits next to VUF

Temporary planning note (branch `claude/lvur-pvur-vuf-bounds-d36ee7`). Delete
when the work merges.

## Goal

Add two dimensionless bus limits, enforced in the OPF and checked post-solve,
alongside the existing sequence limits (`vpos_min`/`vpos_max`, `vneg_max`,
`vzero_max`, `vuf_max`):

| Field | Definition | Voltages used |
|---|---|---|
| `lvur_max` | max_k \|m_k − avg\| / avg (NEMA MG 1 line-voltage unbalance rate) | the three line-to-line magnitudes \|U_ab\|, \|U_bc\|, \|U_ca\| |
| `pvur_max` | the same ratio over phase magnitudes (IEEE phase-voltage unbalance rate) | \|U_a\|, \|U_b\|, \|U_c\|, with the same reference as the sequence terms: phase-to-neutral on a floating-neutral bus, phase-to-ground otherwise |

Same domain as `vuf_max`: exactly three phase-role terminals
(`_sequence_phase_terminals`), else not stamped.

## Scope and decisions

- **Decided: fields now, schema later.** `lvur_max`/`pvur_max` are bus data
  fields from this branch on. The JSON data spec is not changed here
  (`src/validation/schemas/draft_bmopf_schema.json`, the field tables in
  `docs/src/spec/bus.md`). Because the bus object has
  `"additionalProperties": false`, a case carrying either field solves with
  `solve_opf` but fails `validate_schema`/`analyze` until the follow-up spec
  change. Say so in the changelog fragment and the field docstring.
- Out of scope: a PSK link from the book and `knowledge/executable.toml`.

## Formulation

The ratio uses unsquared magnitudes and their mean, so the squared form used
for VUF does not apply. Per bus and per limit:

- three magnitude variables m_k ≥ 0 with m_k² = |ΔU_k|², taken from the shared
  cache described below rather than created fresh;
- avg = (m_1 + m_2 + m_3)/3;
- six linear rows, (1 − u)·avg ≤ m_k ≤ (1 + u)·avg, registered under
  `:bus_line_voltage_unbalance` and `:bus_phase_voltage_unbalance`.

The ratio is invariant under uniform scaling, so `u` needs no per-unit
conversion (like `vuf_max`); m_k lives in the model's voltage units like every
other magnitude variable.

## Reusing magnitude variables

### What exists

| Where | What | Shared today? |
|---|---|---|
| `umag_var` (`ext/BMOPFOpfExt/control_curves.jl:477`) | the one constructor: u ≥ 0, u² == dvr² + dvi², start seeded from the warm start, never 0 | — |
| IBR volt-var/volt-watt monitors (`ext/BMOPFOpfExt/ibr.jl:250–320`, single-phase at `:611`) | per-phase `umag_var` for PG (\|U_t\|), PN (\|U_t − U_n\|), PP (\|U_k − U_k+1\|, cyclic: ab, bc, ca), plus an averaged expression | only within one IBR (cache key includes `inv_id`), via `ctx.extension_state[:BMOPFOpfExt_ibr_voltage_monitor_cache]` |
| Voltage-dependent loads (`ext/BMOPFOpfExt/load.jl:225–245`) | per-coil W = \|ΔU\|² with a floor bound v_lower/2, and s with s² == W only when the law has a constant-current part; a log-magnitude variable on another path | no |
| Bus bounds `v_min`/`v_max`, `vpn_*`, `vpp_*`, `vuf_max`, `vneg_max`, `vzero_max` (`bus.jl`) | squared expressions or cones; no variables | nothing to share |

The PP monitor's three pairs are exactly the LVUR pairs, and the PG/PN
monitors are exactly the PVUR magnitudes. So on a bus with a voltage-controlled
three-phase IBR, the LVUR or PVUR limit needs no new variables, provided both
draw from one cache.

### Approach: one per-context magnitude cache keyed by terminal pair

Add one memoized accessor, in a new `ext/BMOPFOpfExt/voltage_magnitude.jl`:

```julia
_terminal_voltage_magnitude!(ctx, bus, t, ref) -> VariableRef
```

- **Meaning:** |U_t − U_ref|, with `ref === nothing` for phase-to-ground.
- **Canonical key:** `(bus, minmax(t, ref)...)`, since |U_t − U_r| =
  |U_r − U_t|. When `ref` is perfectly grounded (fixed at 0), normalize it to
  `nothing`, so a PN monitor on a grounded-neutral bus shares with a PG one.
- **Storage:** `ctx.extension_state[:BMOPFOpfExt_terminal_voltage_magnitude]`.
  Each period of `solve_multiperiod_opf` builds its own context
  (`multiperiod.jl:92`), so the cache is per period automatically.
- **Construction:** delegate to `umag_var` (start seeding and the bounded
  Jacobian come with it). Register the definition and the lower bound once,
  under new families `:bus_voltage_magnitude_definition` /
  `:bus_voltage_magnitude_lower_bound` with index `(bus, t, ref)`. The
  variable itself is registered as an OPF object under a new bus-level key, so
  hooks and reports can find it.
- **Fallback:** when `ctx === nothing` (callers without a context), build an
  unshared `umag_var`.
- **Build order:** bus limits are built before the devices
  (`build_opf!`: operational limits, then device physics); memoization makes
  the order irrelevant. `_add_bus_limit_constraints!` already receives the
  context as `constraint_context`.

Changes:

1. **IBR monitors draw from the cache.** Replace the `umag_var` calls in the
   PG/PN/PP and single-phase branches with the accessor. Keep the IBR monitor
   cache only for the averaged expression and the controller-specific object
   keys (`opf_ibr_voltage_magnitude_key` still points at the same, now shared,
   variable). Effect: two IBRs at one bus monitoring the same quantity now
   share their magnitudes too.
2. **Semantic families move.** The definition and lower-bound rows are
   registered once under the bus families, not under
   `:ibr_voltage_magnitude_definition`/`_lower_bound`. A semantic block allows
   an object to belong to at most one block of its kind, so registering the
   same row under both is not an option. Update the two families in
   `physical_duals.jl:264` to map to `ac(:V2, bus)` / `ac(:V, bus)` (index[1]
   is the bus now, not the IBR) and update
   `test/global_bound_snapshot_tests.jl`; nothing else references the old
   names.
3. **LVUR/PVUR request their magnitudes from the cache.** LVUR asks for
   (a, b), (b, c), (c, a); PVUR asks for (t, neutral) on a floating-neutral bus
   and (t, nothing) otherwise.

4. **Voltage-dependent loads draw their magnitude from the cache.** The
   constant-current part of a load law uses s = |ΔU| of the coil. With a build
   context, s is the shared magnitude of the coil's terminal pair; its
   definition is the bus-family row (equivalent to the old s² == W, since
   W == |ΔU|²). The load keeps its floor as a linear row s ≥ floor under
   `:load_voltage_magnitude_lower_bound` (implied by W ≥ floor², kept so the
   load's domain guard reads as before), and W and the log-magnitude path are
   unchanged.

Not reused, on purpose:

- **Load W and the log-magnitude variable.** W is a squared quantity with a
  floor bound, and the log path is a different variable; neither is a
  magnitude.
- **Squared bus bounds.** They add no variables. Rewriting them on magnitude
  variables would change their dual families and conditioning for no saving.

## Pull-request sequence

Stacked: each branch is cut from the one before and retargeted to `main` as
its parent merges. Each pull request has one purpose and its own
`changelog.d/` fragment.

| PR | Purpose | Steps | Depends on |
|---|---|---|---|
| 1 | Shared terminal-voltage magnitude cache; IBR monitors and voltage-dependent loads moved onto it; constraint-family rename | 1 | `main` |
| 2 | `lvur_max`/`pvur_max` enforced in the OPF **and** checked by the post-solve verifier | 2, 3, 4, 6, 7 | PR 1 |
| 3 | `opf_report_lvur`/`opf_report_pvur` and the docs section comparing VUF, LVUR and PVUR | 5, 8 | PR 2 |
| later | Schema/spec fields, PSK link, `knowledge/executable.toml` (out of scope here) | — | PR 2 |

- PR 1 is a pure refactor apart from IBRs and loads at one bus now sharing
  magnitudes.
  It is reviewable on its own, and its tests show that nothing moved.
- PR 2 keeps the constraint and the verifier together, so no released state
  has a limit that is enforced but silently left unchecked. Its tests compute
  ratios from the result phasors directly, so they do not need PR 3's reports.
- PR 3 is small and user-facing. The docs carry the schema caveat until the
  later spec PR removes it.

## Steps

1. **Magnitude cache** (`voltage_magnitude.jl`), the new families, and the
   `physical_duals.jl` mapping. Move the IBR monitors and the load-law s onto
   it with no other behavior change; existing IBR, volt-var/volt-watt, physical-dual and
   global-bound tests must pass unchanged (apart from the family rename in the
   snapshot test).
2. **Constraints.** In block e of `_add_bus_limit_constraints!`
   (`ext/BMOPFOpfExt/bus.jl:225`), add `lvur_max`/`pvur_max` beside `vuf_max`
   using the cache. Throw on a negative value; skip infinite values.
3. **Field lists.** Add both fields to:
   - `_SEQUENCE_LIMIT_FIELDS` (`src/validation/domain_rules.jl:114`), so
     `W.DOM.BUS_LIMIT_NOT_APPLICABLE` covers them;
   - `_SEQUENCE_BOUND_FIELDS` (`src/augmentation/service_phase_edit.jl:13`),
     so the service-phase edit strips them;
   - `_MAGNITUDE_UPPER_FIELDS` (`ext/BMOPFOpfExt/data_utils.jl:253`) if
     feasibility OPF should relax them (decide; `vuf_max` is listed);
   - the simplify merge and keep rules (`src/network/simplify.jl:505` and
     `:1033`; merge with `min`);
   - the preflight comment and logic (`src/infeasibility/preflight.jl:63`).
   Confirm that `ext/BMOPFOpfExt/per_unit.jl:317` leaves the ratio unscaled.
4. **Post-solve verifier.** In `src/validation/solution.jl` (around line 1070),
   compute both ratios from the result phasors with the same terminal
   selection. Reuse existing codes, so the Finding registry needs no new
   entries:
   - `E.SOL.VOLT_VIOLATION` / `I.SOL.VOLT_ACTIVE` with `flavour` set to
     `"lvur"` or `"pvur"`;
   - `W.SOL.LIMIT_UNASSESSED` when avg is vanishing or the bus lacks three
     phases.
   Widen the indeterminate branch of `check_claimed_solution_validity`
   (`src/knowledge/contracts.jl:2397`) to these cases, and update its reason
   string.
5. **Reports.** Add `opf_report_lvur(ctx, bus; percent=true)` and
   `opf_report_pvur(...)`, declared and documented in `src/BMOPFTools.jl` next
   to `opf_report_vuf`; add both to `test/public_api.toml` and
   `docs/src/api.md`. An objective term is optional: leave it out unless a use
   case asks for it, because a max of absolute values needs epigraph variables.
6. **Augmentation.** Default: `voltage_bounds.jl` never writes these limits;
   they come from motor standards, not from the supply-standard VUF.
7. **Global bound and certification.** Check that the global-bound path
   handles the new bus families and linear rows, or refuses the case
   explicitly, rather than dropping them silently.
8. **Docs.** Add a short section where VUF is explained
   (`docs/src/conventions.md` or the objectives page) on how VUF, LVUR and PVUR
   differ, with a worked three-phasor example and the schema caveat. Leave the
   spec field tables alone.
9. **Changelog.** Add `changelog.d/lvur-pvur-bounds.md`.

## Tests

Expected values come from closed-form phasors, not from the code.
Tolerances come from `test/tolerances.jl`; no raw `atol=` literals.

- **Positive:** phasors with known ratios, for example |U| = 230, 230, 207 V:
  avg 222.33, PVUR = 15.33/222.33 = 6.90 %. An OPF with `pvur_max` below the
  unconstrained value makes the limit bind, and the reported ratio equals `u`.
- **Negative:** a limit looser than the unconstrained ratio leaves the
  objective unchanged.
- **Boundary:**
  - a two-phase bus gets `W.DOM.BUS_LIMIT_NOT_APPLICABLE` and no stamped rows;
  - `u = 0` forces equal magnitudes;
  - on a floating-neutral bus, PVUR uses phase-to-neutral and LVUR is
    unaffected by neutral shift.
- **Cross-definition:** equal phase magnitudes with unequal angles (230 V at
  0°, −110°, 120°) give PVUR = 0 while LVUR and VUF are positive, all three
  computed by hand.
- **Per unit:** the same ratio with `per_unit=true` and `false`.
- **Verifier:** a hand-made result that violates `lvur_max` gives
  `E.SOL.VOLT_VIOLATION` with `flavour="lvur"`. Match codes, not messages.
- **Reuse (structural):**
  - a bus with a three-phase PP-monitoring IBR plus `lvur_max` has exactly 3
    `umag` variables and 3 definition rows, not 6;
  - the same holds for PN plus `pvur_max` on a floating-neutral bus;
  - on a grounded-neutral bus, PN and PG monitors share;
  - two IBRs at one bus with the same monitor share;
  - with no IBR, `lvur_max` adds exactly 3.
  Count via the registered semantic families. Also check that sharing changes
  no solution: an IBR volt-var case solves to the same objective before and
  after step 1, within the solver tolerance.
- Record the new evidence in `knowledge/validation_matrix.toml`.

## Gates

```bash
python3 scripts/generate_finding_registry.py --check
python3 scripts/generate_executable_knowledge.py --check
julia --project=test --startup-file=no test/run_selected.jl objective "IBR element" physical_duals global_bound_snapshot
julia --project=test --startup-file=no test/runtests.jl
```

Leaving `knowledge/executable.toml` alone may make the executable-knowledge
check fail if it tracks the touched source paths or the new exports. If it
does, stop and decide then; do not edit the file silently.
