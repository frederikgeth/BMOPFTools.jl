# Style guide

This page describes how BMOPFTools code is written. It is
split into **three tiers**:

1. **Enforced** — CI fails if you break it.
2. **Conventions we follow** — how the code is written today; match it.
3. **Preferred direction** — where we want new code to go; not yet universal, so
   stated as intent rather than as a description of the whole codebase.

When in doubt, read the surrounding code and match its idiom.

## Spelling

Use **American English** in repository-authored documentation, comments,
docstrings, diagnostic messages, report labels, and new identifiers. Prefer
`analyze`, `behavior`, `center`, `color`, `modeling`, `labeled`, `optimization`,
`initialization`, `serialization`, `parameterization`, `catalog`, `artifact`,
`meter`, and `license`. This convention also applies to examples, tests,
fixture descriptions, and metadata prose.

Preserve exact spelling where it identifies an existing interface or source:

- Existing API names, serialized keys and values, Finding codes, paths, URLs,
  and published documentation anchors. For example, `analysed`, `initialisation`,
  `flavour`, `transformer_utilisation`, `utilisation_pct`, `catalogue_section`,
  `sequence_parameterisation`, `other_parameterisation`, and
  `solver_regularisation` remain unchanged for compatibility. A spelling cleanup
  must not silently rename these; follow the [versioning policy](versioning.md)
  for any separately proposed migration.
- External protocol strings and third-party identifiers, such as MCP's
  `notifications/cancelled` and SVG's `aria-labelledby`.
- Accepted input aliases, including coordinate units `metre`, `metres`, and
  `kilometre`; choosing a prose spelling does not restrict valid input.
- Verbatim quotations, publication titles, proper names, exact external UI
  labels, and upstream license text. Keep the source's spelling, including
  Australian or British English where applicable.

Edit generated content at its source and regenerate the derived files. Review
spelling changes to headings together with their links; use an explicit `@id`
to retain a published anchor when changing its heading. Keep generated
registries and source hashes current. This is a review convention, not a CI
spellchecker; do not rewrite valid words such as the plural noun `analyses`.

## Julia style

Follow [ColPrac](https://github.com/SciML/ColPrac) and the Blue/Julia base
conventions:

- 4-space indentation, no tabs.
- `snake_case` for functions and variables, `CamelCase` for types.
- Roughly 92-column soft wrap; match the existing source.
- Internal helpers are prefixed `_` (e.g. `_migrate_draft_to_…`,
  `_lookup_ampacity`).

## Tier 1 — Enforced (CI fails otherwise)

These are checked on every pull request. Treat them as hard requirements, not
guidelines.

- **Exported and public names need docstrings.** `docs/make.jl` sets
  `checkdocs = :public`, so every exported name, and every name declared
  `public` without being exported, must carry a docstring and appear on an API
  page, or the docs build (and CI) fails. Adding either is therefore also a
  documentation task and an API-surface change (see
  [Versioning](versioning.md)); `test/public_api.toml` records the surface and
  a test compares it with the module.
- **Coverage is reported on every PR** by Codecov (`.github/workflows/ci.yml`).
  New code needs tests; explain any coverage drop in the PR.
- **Generated metadata must be current.** CI runs
  `python3 scripts/generate_finding_registry.py --check` and
  `python3 scripts/generate_executable_knowledge.py --check`; regenerate with
  `--write` after changing a Finding, fixture, or knowledge source.
- **Must pass on Julia `lts` and `1`.** The CI matrix runs the declared LTS
  (the compat floor, currently Julia 1.10) and the latest stable. Do not use
  syntax or stdlib APIs newer than the floor.
- **Finding codes are a stable API.** Consumers match on `f.code`, never on
  message text. A new code needs a row in the
  [finding-code reference](../findings.md) with its trigger and rationale, and
  the correct severity prefix (`E.` error, `W.` warning, `I.` info). Renaming or
  removing a code is a **breaking change** — see [Versioning](versioning.md).

### Test tolerances

A tolerance states what kind of evidence a test is. Named tolerances live in
`test/tolerances.jl`; use them, or name a local constant and say in a comment
what sets it. `test/tolerance_policy_tests.jl` counts, in the parsed code, the
`atol` and `rtol` arguments still given as a bare number, and fails when that
count rises. The count is a tripwire against drift, not a judgment: it does not
see a literal that is first bound to a local name, and it cannot tell whether
a tolerance is justified. That is decided in review, against the table below.

| Kind of evidence | Tolerance | What sets it |
|---|---|---|
| Algebraic identity on the same data | `RTOL_IDENTITY` (`1e-12`) | Floating-point rounding only |
| Specification equation on a solved point | Solve with `SOLVER_TIGHT`, or `SOLVER_TIGHT_HINGE` when the model has a smooth control law; then compare at a tolerance the residual supports | Solver convergence, not model error |
| Primitive admittance against OpenDSS's `YPrim` | `ORACLE_YPRIM_REGULATOR_RTOL` (`1e-6`) for the regulators | Measured agreement across taps, margin recorded next to the constant |
| Power-flow voltages against OpenDSS | `ORACLE_PF_ATOL_V`, `ORACLE_PF_RTOL` (0.01 V, `2e-4`) | Measured disagreement between the two tools on the comparison decks, with the margins recorded next to the constants; a known model difference gets its own named envelope, with the issue that tracks it |
| Agreement after a lossy round trip or a projection | `ORACLE_COARSE_ATOL_V`, `ORACLE_COARSE_RTOL` (2 V, 2 %) | The known floor between the tools; catches a wrong sign or a dropped injection |
| Stored regression value | As many digits as were written down | The precision of the stored number |

Rules:

- **Say where the expected value comes from.** OpenDSS, a closed form, a
  published value, or a conservation law; never the output of the code under
  test.
- **Give both parts for a physical quantity.** `isapprox` passes when the
  error is at most `max(atol, rtol * scale)`. A relative tolerance alone cannot
  pass against an expected value of zero; an absolute one alone means nothing
  without the unit and size of the quantity.
- **For an expected zero, give an absolute tolerance and its unit** in a
  comment (volts, watts, amperes, or per unit).
- **Assert the termination status** before comparing a solved value. Ipopt's
  `tol` bounds a scaled optimality residual. It is not a bound on the error of
  the solution, and an "acceptable" termination is a different status.
- **Do not loosen a tolerance to make a test pass** without recording what
  changed and the measured error, as the OpenDSS constants do.

The policy rests on a measurement of the suite (December 2026): of about
44,000 approximate comparisons in a full run, 71 % of the passing ones had an
error of exactly zero, and the rest had a median of more than seven orders of
magnitude between the error and the tolerance. Only a handful of sites, the
OpenDSS comparisons among them, used more than half of their tolerance. The
tolerances that matter are therefore few, and they are the ones named above.

## Tier 2 — Conventions we follow

These describe how the code is actually written. New code should match them.

- **No wrapper types over the network.** The network is a plain
  `Dict{String,Any}` that mirrors the BMOPF JSON exactly (see
  [the design rationale](../index.md#Design)). Data flows to and from JSON, and
  out to PowerModelsDistribution via [`to_pmd`](../conversion.md), with no
  conversion layer. Structs are used for outputs (`Finding`, `SummaryReport`,
  `SolutionReport`), keyword-constructed options (the `*Recipe` types,
  `OpfScaling`, `CaseScenario`), audit records (`TransformationManifest`), and
  engine/result objects (the `Opf*` keys and contexts, Ybus results). None of them
  wraps the network data itself; do not introduce a struct that does.
- **SI units everywhere.** All physical quantities are SI
  ([conventions, Table 8](../conventions.md#Units)) — V, A, m, W/var/VA, Ω, S,
  rad. Never introduce per-unit, kV, or kW at the data-model boundary.
- **Impedance for series elements.** Lines and transformers are modeled with
  impedance `R + jX`, so the lossless limit stays expressible. Shunts and the
  transformer no-load branch are naturally admittance `G + jB` (a lossless shunt
  is pure `B`, with no blow-up), and stay that way. The rationale is in the
  [OPF engine page](opf_engine.md).
- **Thermal/branch ratings are primarily current.** Line and switch limits are
  current magnitude limits (`i_max`) first; `s_max` is also supported (see
  [current vs. apparent-power limits](@ref Current-vs-apparent-power-limits)), and
  `augment_case` infers `i_max` from conductor ampacity. (Injection limits are a separate story — see
  Tier 3.)
- **Every transformation is auditable.** Anything that mutates a network records
  what it did: `fix_case` and `augment_case` return a `TransformationManifest`,
  and `migrate` appends `W.MIGRATE.*` notes (one code per transformation) to `_meta`. A new
  transformation must leave the same kind of trail; never mutate silently.
- **Terminology discipline.** Prefer the canonical component term. The recent
  `inverter` → `ibr` (inverter-based resource) rename is the worked example: the
  *component* is `ibr`, but the physical adjective ("inverter-interfaced") and
  the data-model field `inverter_topology` keep the hardware term where it is
  physically correct. Rename components consistently; leave physics nouns alone.

## Tier 3 — Preferred direction

This is where we want new code to go. It is **not** a description of the whole
codebase — call it out as intent, and do not retrofit claims that the codebase
already does this everywhere.

- **Current limits over power limits, for device injections.** Thermal/branch
  ratings are already current-based (Tier 2). Device *injection* limits, however,
  are still mostly power-based (`p_max` / `q_max` / `s_max`), with the IBR
  current limit `i_max` an optional add-on. A current bound stays linear or
  quadratic in the rectangular IVR variables and avoids bilinear power
  expressions, so **new injection constraints should prefer a current form where
  practical.** Existing power-based limits are not a bug to be rewritten en
  masse.
- **Doc examples should be runnable.** Executed `@example` / `@repl` blocks run on
  every docs build; plain ` ```julia ` fences do not. **If you add an `@example`,
  keep it runnable**, and do not claim that a page's plain code blocks execute
  (pages built on restricted data cannot).

## See also

- [Data model conventions](../conventions.md) — the authoritative reference for
  units, identifiers, and field shapes; the style guide does not duplicate it.
- [Versioning & the data model](versioning.md) — what counts as a breaking
  change and how data-model changes are governed.
