# Roadmap to first General registration

Working tracker for getting BMOPFTools ready for its first registration in the
Julia General registry. Everything in phases 0–10 is preparation; the
registration itself (phase 11) happens only after those are closed and the
maintainer says go. `RELEASING.md` remains the authority for release gates and
registration mechanics; this file tracks the work that leads up to it and
should be deleted, or reduced to a pointer, once 0.1.0 is registered.

Drafted 2026-12-06. Repository facts below were collected by a grep-level
inventory on that date and should be rechecked when an item is picked up.

## How to use this file

- Tick a box only when its "done when" condition holds on `main`.
- Each item has a stable ID (for example `Q3`) for commit messages and PRs.
- **[B]** marks a registration blocker: a registry rule, or a stated General
  expectation. Unmarked items are quality work that should land before
  registration but would not cause a rejection on their own.
- **[M]** marks work only the maintainer can do (review, decisions, GitHub
  settings). Agents can prepare material but cannot close these.

## Sources consulted

| Key | Source | Notes |
|---|---|---|
| GEN | General registry README and naming guidelines | Includes the LLM policy |
| AM | RegistryCI AutoMerge guidelines | Page dated Feb 2025; may lag the live checks |
| PKG | Pkg docs: creating packages, compatibility | |
| COL | ColPrac | States it is not aimed at solo-maintainer projects |
| BLUE | BlueStyle | Already the declared style in `docs/src/dev/style_guide.md` |
| MJW | Modern Julia Workflows: sharing, testing, optimizing | |
| JL | Julia manual: style guide, documentation, public-API FAQ | |
| JUMP | JuMP style guide and extension-author guide | |
| AQUA | Aqua.jl docs | |
| DOC | Documenter hosting guide | |
| TPL | PkgTemplates README and user guide | Community defaults, not rules |
| JOSS | JOSS review criteria, submission rules, AI policy | Relevant after registration |
| PYOS | pyOpenSci author guide and generative-AI policy | Language-agnostic parts only |
| OSSF | OpenSSF Best Practices passing criteria | |
| GEP | Wilson et al. 2017, "Good enough practices in scientific computing" | |
| CMU | CMU 06-643, "Creating Scientific Software with AI Coding Agents" | Python course; principles only. Read in full: modules 00, 05, 11, scientific-computing pitfalls, human factors, case-study analysis. Digests only: the other modules and the release-lifecycle, profiling, ethics, and security lectures. Unread: uv, databases, CLI tools, web apps beyond a digest. |

Not yet read, and worth reading before closing the related items: the FAIR4RS
principles text (item `M6`), the CITATION.cff schema's required-field list
(`M3`), the current TagBot `example.yml` (`C6`), and the Dependabot-for-Julia
documentation (`C7`).

## Progress

As of 2026-12-06, 22 of the items below are closed, all in phases 0–3, 7,
and 9–10 and none needing a design decision. The registration blockers that
remain are the maintainer review (`H1`) and the release-time rechecks
(`K1`–`K5`, `R1`). The largest open areas are scientific validation depth
(phase 5), performance baselines (phase 6), and the public-API and
documentation pass (phase 8).

## Registration blockers at a glance

| ID | Blocker | Source |
|---|---|---|
| `H1` | Maintainer has "a full understanding of the generated code"; packages built "without reviewing the code" may be blocked | GEN |
| `M1` | README discloses substantial generative-AI contributions "with details" (done; the review caveat stays until `H1` closes) | GEN |
| `K1` | Every dependency and `julia` has an upper-bounded `[compat]` entry | AM |
| `K2` | All dependencies, at the versions required, are registered (PowerIO floor in particular) | GEN |
| `K3` | Name passes the similarity check and survives the acronym judgment call | AM, GEN |
| `K4` | Package installs and loads from a clean environment with no proprietary software | AM |
| `K5` | Version has no prerelease suffix at the release commit | AM |
| `R1` | Exact release commit is green in CI | `RELEASING.md` |

## Phase 0 — Repository hygiene and orphaned notes

- [x] `G1` Add `/build/` to `.gitignore`. **[M]** The local `build/`
  directory in the main checkout was left in place: besides coverage output
  it holds a copy of the `src/` tree of unknown origin. Delete it by hand
  once you have confirmed nothing in it is wanted.
- [x] `G2` Stray `*.cov` files under `src/` and `ext/` deleted locally.
  The ignored `docs/docs/` directory (one stale manifest) can go too.
- [ ] `G3` **[M]** Prune stale worktrees (about 16 listed, several under
  `/private/tmp` on `codex/*` branches) and delete merged local branches.
- [x] `G4` The four unreferenced notes are deleted. Three held material found
  nowhere else; it is listed under "Follow-ups from deleted notes" below.
  **[M]** `docs/math-model.tex` and `docs/taskforce_feedback.md` are linked
  and were kept; decide separately whether to move them into the built site.
- [ ] `G5` Review `scripts/oneoff/` (two scripts, referenced from `README.md`
  and `docs/src/dev/contributing.md`): delete if their job is finished, and
  drop the references.
- [ ] `G6` Review `scripts/` for study scripts that no doc or test references
  (`opti_kron_*.jl`, `reduction_comparison.jl`, and similar); keep, move to
  `bench/`, or delete. `scripts/Project.toml` gets `[compat]` or a note that
  it is a developer-only environment.
- [x] `G7` Record in `RELEASING.md` that Git history (about 250 MB packed)
  still holds relocated data blobs and that history will not be rewritten;
  registry installs use tree tarballs, so this affects clones only.
  *Status:* recorded in `RELEASING.md`.

### Loose notes under `docs/`

`docs/src/` is clean: every page is listed in `docs/make.jl`. Four notes that
nothing linked to were deleted. Their last versions are retrievable with
`git show afc9eb655:<path>`.

| File | Outcome |
|---|---|
| `docs/powerio_tellegen_update_plan.md` | Deleted. Finished plan for the PowerIO 0.11.7 migration; its content is in `CHANGELOG.md`, `docs/src/conversion.md`, `docs/src/visualization.md`, and the tests. |
| `docs/ibr_model_extensions.md` | Deleted. Unimplemented draft design; see `F1`. |
| `docs/powerio_ibr_mapping.md` | Deleted. Partly acted on; see `F2`. |
| `docs/powerio_projection_feedback.md` | Deleted. Items 2, 3, 6–8 resolved; see `F3`–`F5`. |
| `docs/math-model.tex` | Kept; linked from `docs/src/opf.md` and `docs/src/dev/opf_engine.md`. |
| `docs/taskforce_feedback.md` | Kept; linked from `README.md`, `CONTRIBUTING.md`, and three developer pages; CC BY 4.0. |
| `docs/README.md` | Kept; documentation authoring conventions. |

### Follow-ups from deleted notes

Each item is content that existed only in a deleted note. **[M]** File the
ones still wanted as issues (here or upstream in PowerIO), then tick them.

- [ ] `F1` IBR model extensions (`docs/ibr_model_extensions.md`, 329 lines,
  status "Draft for review", never implemented). Proposed: output filter with
  an internal AC node, internal EMF with a DC-link modulation limit
  (`modulation_max`), grid-forming at 120° (`v_gfm`), converter losses
  (`p_loss_fixed`, `a_loss`, `c_loss`), and a double-frequency ripple limit
  (`p_ripple_max`). Includes a decision table (§3, §8), equations (§4), and a
  per-unit scaling risk note (§4.2). The staged IBR spec lists the filter and
  grid-forming fields as accepted but unused, so this is the only design for
  using them. File as one design issue if the work is still planned.
- [ ] `F2` BMOPF `ibr` to OpenDSS mapping (`docs/powerio_ibr_mapping.md`).
  Unique parts: field-by-field `ibr` → `PVSystem` table (§1), fields to drop
  on export with a warning, power-factor sign warning (§3),
  `InvControl`/`XYcurve` export recipe (§4), and the monitored-voltage caveat
  (§5: OpenDSS `InvControl` measures phase-to-ground only, so phase-to-neutral
  control maps exactly only with a grounded neutral and phase-to-phase not at
  all). Candidate upstream request: export `control_profile` as `InvControl`.
- [ ] `F3` `to_dss` wrote transformer `kvs=(NaN,NaN)`
  (`docs/powerio_projection_feedback.md` §1). Not recorded anywhere as fixed
  or open; the header comment of `scripts/projection_fidelity.jl` still calls
  it a blocker. Rerun that script against the current PowerIO floor, then
  either file upstream or correct the comment.
- [ ] `F4` Loads exported without `Vminpu`/`Vmaxpu` (same note, §4), with
  drift of 2.3 V (`pf_zip_1ph`) and 4.0 V (`pf_exp_1ph`). Recheck, then file
  upstream if it reproduces.
- [ ] `F5` Three-phase four-wire line snapshot drift (same note, §5): 135 V
  (`pf_3ph_line`) and 63 V (`pf_zip_3ph`), suspected neutral or earth-return
  handling in the writer. Recheck, then file upstream if it reproduces.

## Phase 1 — Disclosure, licensing, and metadata

- [x] `M1` **[B]** Rewrite the README AI statement to name every tool that
  made substantial contributions (Codex and Claude; about 227 commits carry
  Claude co-author trailers), which parts they touched (source, tests, docs,
  fixtures), and how output is reviewed. Remove the sentence saying the
  human review is incomplete only once `H1` is closed.
  *Status:* README section "Use of generative AI" names Claude and Codex, the
  scope, and how results are verified. It still says the maintainer review is
  unfinished; that sentence goes when `H1` closes.
- [ ] `M2` **[M]** Provenance check for ported or closely followed algorithms
  (line-constants engine, Opti-KRON prototype, HELM, OpenDSS-matching
  transformer models): confirm each source is cited and license-compatible
  with BSD-3-Clause. Record the result in `docs/src/` (bibliography or
  validation-evidence page).
- [x] `M3` Add `CITATION.cff` at the root (GitHub renders "Cite this
  repository" from it and Zenodo reads it). Add `CITATION.bib` as well if a
  preferred paper exists. Update the README citation section to point to it.
  *Status:* `CITATION.cff` added. No ORCID or DOI yet; add both with `M6`.
- [x] `M4` Add `SECURITY.md` with a private reporting route and a response
  target (OSSF asks for 14 days). Mention the MCP adapter's allowed-roots
  boundary as the main attack surface.
  *Status:* `SECURITY.md` added. **[M]** Private vulnerability reporting is
  currently disabled in the repository settings; enable it (Settings →
  Security) or the link in the file leads nowhere.
- [x] `M5` Add `CODE_OF_CONDUCT.md` (Julia Community Standards or Contributor
  Covenant) and link it from `CONTRIBUTING.md`.
  *Status:* adopts the Julia Community Standards. **[M]** Reports go to the
  maintainer through their GitHub profile; replace with a dedicated contact if
  you prefer.
- [ ] `M6` **[M]** Enable the Zenodo–GitHub integration so the first tagged
  release gets a DOI; put the concept DOI in `CITATION.cff` afterward.
- [ ] `M7` **[M]** Set GitHub repository topics (for example `julia`,
  `power-systems`, `optimal-power-flow`, `distribution-networks`).
- [ ] `M8` Resolve or explicitly carry the ENWL notice discrepancy recorded in
  the README licensing table.
- [ ] `M9` Add a short dependency-license note (all runtime dependencies and
  their licenses) to the README licensing section.

## Phase 2 — Packaging and registry conformance

- [ ] `K1` **[B]** Confirm upper-bounded compat for every `[deps]`,
  `[weakdeps]`, and `[extras]` entry and for `julia`. Present today;
  `scripts/check_release_metadata.py` asserts it. Recheck at release.
- [ ] `K2` **[B]** Confirm the PowerIO floor (`0.11.11` today) is a registered
  version at release time, and that no dependency resolves from a URL.
- [ ] `K3` **[B]** Rerun the AutoMerge name-similarity check for `BMOPFTools`
  against the current registry. Prepare a two-sentence justification of the
  acronym for the registration thread (GEN: avoid acronyms "unless there is
  minimal possibility of confusion"). **[M]** Decide now whether to keep the
  name; a rename is cheap only before registration.
- [ ] `K4` **[B]** Fresh-install check passes on the release commit
  (`test/fresh_install.jl`, both JuMP bounds, both Julia versions).
- [ ] `K5` **[B]** Version handling: either keep `0.1.0` until registration,
  or adopt ColPrac's `-DEV` suffix now and strip it in the release commit.
  Regenerate the executable export after any version change.
- [x] `K6` Resolve the Ipopt weak dependency: it is declared but the only
  extension triggers on JuMP alone. Either remove it from `[weakdeps]`, or
  give it an extension that needs it. Aqua's stale-dependency check will
  flag it otherwise.
  *Status:* kept as a weak dependency on purpose: it lets `[compat]` bound the
  Ipopt version that the extension looks up at run time. Rationale recorded in
  `RELEASING.md`; Aqua raises no stale-dependency finding.
- [x] `K7` Test dependencies are declared only in `test/Project.toml`. The
  legacy `[extras]`/`[targets]` test target is removed: `Pkg.test` ignores it
  when a test project exists, and the two lists had drifted apart (the legacy
  one lacked MadNLP). Workspaces need Julia 1.12 and stay out of reach with a
  1.10 floor.
- [x] `K8` Complete `[compat]` in `test/Project.toml` (JSON3, JSONSchema, and
  others are unbounded) and in `docs/Project.toml`.
  *Status:* `test/Project.toml` done. `docs/Project.toml` already bounds
  everything except the package itself. `scripts/Project.toml` is still
  unbounded (`G6`).
- [ ] `K9` Add a `julia-downgrade-compat` CI job to test declared lower
  bounds for all dependencies, extending what the JuMP-floor install matrix
  already does (MJW).
- [ ] `K10` Check that tests and docs builds do not write into the package
  directory (PKG); recipe subprocesses that activate the package root are the
  known risk noted in `RELEASING.md`.

## Phase 3 — Automated quality checks

- [x] `Q1` Add Aqua.jl to the test environment and run `Aqua.test_all`.
  Expect findings on stale dependencies (`K6`), `project_extras` (`K7`),
  ambiguities, and piracy; fix or record each exclusion with a reason.
  *Status:* every Aqua check passes with no exclusions, including undocumented
  names; asserted in `test/package_quality_tests.jl` on Julia 1.10 and
  current.
- [ ] `Q2` Add ExplicitImports.jl checks (no implicit imports, no use of
  other packages' non-public names).
  *Status:* four checks pass and are asserted (no stale explicit imports,
  imports and qualified accesses via owners, no self-qualified accesses).
  Still open: 48 implicitly imported names in the package and 18 in the
  extension; non-public names used from JSON3 (`read`, `write`, `pretty`,
  `AlignmentContext`), `Base.Experimental.register_error_hint`, and
  MathOptInterface status codes; and the extension importing `_`-prefixed
  internals of the package.
- [ ] `Q3` Trial JET.jl (`JET.test_package` in error-analysis mode) on Julia
  latest only. The plain-`Dict` network model limits what it can prove;
  adopt as a non-blocking CI job first and promote if the signal is good.
- [ ] `Q4` Adopt a formatter. The style guide already declares BlueStyle, so
  JuliaFormatter with `style = "blue"` is the consistent choice; Runic is the
  no-configuration alternative. Land the reformat as one isolated commit,
  add a `.git-blame-ignore-revs` entry, and add a CI format check.
- [ ] `Q5` Add a spell checker (`typos`) in CI with an allowlist for the
  style guide's compatibility exceptions. This turns the American-English
  policy from a review convention into a gate.
- [ ] `Q6` Add `.pre-commit-config.yaml` running the formatter, `typos`, the
  two generator `--check` gates, and a secret scanner (gitleaks).
- [x] `Q7` Add `.editorconfig` (4 spaces, LF, final newline, 92 columns).

## Phase 4 — Test-suite structure

- [ ] `T1` Split `test/runtests.jl` (about 4,270 lines, about 143 inline test
  sets) into topic files; keep `runtests.jl` as an index.
- [ ] `T2` Add a selective-run mechanism: `Pkg.test(test_args=[...])` with a
  name filter in `runtests.jl`, or move to TestItems/ReTestItems. Done when
  one topic can be run with a single documented command, and `AGENTS.md`
  lists that command.
- [ ] `T3` Isolate test files so each runs alone (SafeTestsets or one module
  per file, as JuMP's style guide recommends).
- [ ] `T4` Audit the 23 `@test_skip` and 2 `@test_broken` uses: each gets an
  issue link or is removed.
- [x] `T5` Add `timeout-minutes` to CI jobs and record the expected suite
  runtime in `CONTRIBUTING.md`.
  *Status:* timeouts set from observed run times (tests 13–18 min, docs 7 min,
  others under 5 min).
- [x] `T6` Add `codecov.yml` so coverage is reported with an informational
  status. Do not adopt a coverage target as a gate; oracle and contract
  tests remain the standard.

## Phase 5 — Scientific validation depth

- [ ] `V1` Tolerance policy: add a short section to the style guide and a
  shared test helper with named tolerances by purpose (identity, solver
  residual, oracle comparison, projection). Replace loose inline values where
  they are not justified; each remaining loose tolerance (for example
  `_PROJ_ATOL = 2.0`) gets a comment stating why.
- [ ] `V2` Validation matrix: one table in `docs/src/` listing, per component
  and formulation, which evidence exists — analytical case, conservation
  check, external oracle, property suite, published value. Empty cells are
  the backlog.
- [ ] `V3` Conservation checks as reusable assertions: nodal current balance,
  power balance including losses, and Tellegen-style checks on every solved
  fixture.
- [ ] `V4` Add analytical small cases (two-bus closed forms, single-phase
  equivalents) for each element type that lacks one in the matrix.
- [ ] `V5` Extend seeded property suites beyond the current two: terminal
  permutation invariance, per-unit versus SI equivalence, scaling
  invariance, round-trip idempotence.
- [x] `V6` Rule for expected values in new tests: they come from OpenDSS, a
  closed form, a published number, or a conservation law — never from running
  the implementation under test. Add this to `AGENTS.md` and
  `CONTRIBUTING.md`.
  *Status:* in `AGENTS.md`, `CONTRIBUTING.md`, the developer guide, and the
  pull-request template.
- [ ] `V7` Unit-boundary audit: confirm every import path (DSS, JSON, PMD)
  and export path has a test that would fail on a kV/V, kW/W, or
  per-unit-base slip.
- [ ] `V8` Seed audit: every randomized test passes an explicit seeded
  generator (the property suites already declare seeds).
- [ ] `V9` Exact-zero comparison audit: `src/` and `ext/` contain about 122
  uses of `== 0.0`, `!= 0.0`, or `iszero(` (most in `src/io/to_ybus.jl` and
  `ext/BMOPFOpfExt/transformer.jl`). Classify each as an intended sentinel
  ("field absent or exactly zero by construction") or a computed quantity
  that needs a tolerance. Sentinels get a one-line comment; the rest get a
  named tolerance from `V1`.
- [ ] `V10` Conditioning tests: for each element model, a test at the edges
  of its declared domain — very short and very long lines, impedance ratios
  of many orders of magnitude, near-zero load, taps at their limits. Outside
  the domain the result must be an explicit inapplicable or indeterminate
  status, never a silently wrong number.
- [ ] `V11` Cancellation review of hand-written numerical kernels (line
  constants, sequence transforms, admittance assembly, loss calculations):
  look for subtraction of nearly equal quantities and division by small
  differences, and ask of each formula whether there are inputs where it is
  unstable.
- [ ] `V12` Known-answer optimization cases: construct small cases from a
  chosen feasible operating point so the optimum is known in advance (the
  optimization analog of a manufactured solution), and check that tightening
  solver tolerance moves the result toward it rather than away.
- [ ] `V13` Provenance on stored evidence: every committed expected-value
  file and benchmark result records the Git commit, Julia and dependency
  versions, solver options, and seed that produced it. The negative fixtures
  already carry `metadata.toml`; extend the habit to oracle expectations.

## Phase 6 — Performance

- [ ] `P1` Add a `benchmark/` suite (BenchmarkTools or Chairmarks) on three
  to five fixed cases covering: parse and validate, analysis pipeline, model
  build, and solve (time, iterations, allocations).
- [ ] `P2` Store a baseline and compare against it with AirspeedVelocity or
  PkgBenchmark; start as a manual pre-release gate, then a CI job on demand.
- [ ] `P3` Add solver-iteration-count regression assertions to a few tests;
  iteration counts are stable where wall time is not.
- [ ] `P4` Measure load time and time to first solve; add a PrecompileTools
  workload if it pays for itself.
- [ ] `P5` Fold the existing `bench/` scripts into the new suite, or document
  them as study scripts.

## Phase 7 — Continuous integration

- [x] `C1` Add `concurrency` with cancel-in-progress for pull requests.
- [x] `C2` Replace `@latest` action pins (`julia-buildpkg`, `julia-runtest`)
  with major-version pins.
- [x] `C3` Add Dependabot for GitHub Actions.
  *Status:* monthly, grouped.
- [ ] `C4` Add macOS and Windows jobs on Julia latest (at least load and a
  smoke subset), or keep the explicit Linux-only statement in the README.
- [x] `C5` Add `julia-actions/cache` to the documentation workflow.
- [ ] `C6` **[M]** Compare `TagBot.yml` with the current upstream example
  (TagBot's README advises against explicit `permissions:`; ours sets them)
  and verify end to end that TagBot's SSH key triggers a tagged docs deploy.
  *Status:* compared. The current upstream example has no `permissions:` block
  and pins the action to a commit hash; ours carries the older explicit block
  and `@v1`. Not changed, because whether the default token can create
  releases depends on a repository setting only the maintainer can see. The
  end-to-end check is still open.
- [ ] `C7` Decide between CompatHelper and Dependabot for Julia compat
  updates. PkgTemplates reportedly now defaults to Dependabot and marks
  CompatHelper deprecated; verify before switching.
- [ ] `C8` Add a `pre` Julia job, allowed to fail, to see breakage early.
- [ ] `C9` Add a docs link check (`linkcheck = true`, on a schedule rather
  than every PR).
- [ ] `C10` Reduce `permissions` in `ci.yml` to the minimum each job needs.

## Phase 8 — Documentation and public API

- [ ] `D1` **[M]** Public-API audit of the roughly 143 exports: confirm each
  is meant to be stable. Mark supported-but-unexported names with `public`
  (guarded for Julia 1.10) and list them in the API reference. Everything
  else is internal by Julia's definition.
- [ ] `D2` State in `docs/src/dev/versioning.md` what counts as breaking,
  using Julia's rule: only the documented behavior of exported or public
  names is API. Finding codes and result shapes are already declared stable.
- [ ] `D3` Convert a first batch of docstring examples to `jldoctest` and
  enable doctests in `docs/make.jl`. The 195 executed `@example` blocks cover
  the guides; docstrings currently have no executed examples.
- [ ] `D4` Docstring pass against the Julia manual's format: signature first,
  one-line imperative summary, `# Examples`, `# Extended help` for long ones.
- [ ] `D5` README trim: orient rather than teach. Move the long sections into
  the docs and keep description, install, one quick example, links, license,
  citation, and the AI statement.
- [ ] `D6` Per-PR changelog entries from now on, in Keep a Changelog
  categories. Before release, compress the 601-line "0.1.0 — unreleased"
  section into release notes a new user can read.
  *Status:* the pull-request template and `CONTRIBUTING.md` now ask for a
  changelog entry per change. Compressing the existing section is still open.
- [ ] `D7` Promote or clearly label the three "staged draft" spec groups
  (IBR, DC, transformers) so the first registered docs do not present drafts
  as settled.
- [ ] `D8` Trim LLM-generated documentation for concision (a stated General
  expectation) while doing `D4` and `D5`.
- [ ] `D9` Follow JuMP's extension guidance in `BMOPFOpfExt`: public names
  documented, `_`-prefixed internals, errors raised at the public entry
  point rather than as a `MethodError` from an internal call.

## Phase 9 — Human comprehension review

This is the gate General cares most about and the one no agent can close.

- [ ] `H1` **[B] [M]** Module-by-module review of `src/` and `ext/`: for each
  module, the maintainer can explain what it does and why, and has read the
  code rather than only its tests. Track progress in the table below.
- [ ] `H2` **[M]** For each module, apply the simplification question: is
  this the simplest design that meets the contract? Record removals.
- [ ] `H3` **[M]** Dead-code and duplication pass informed by coverage data
  and Aqua/ExplicitImports results.
- [x] `H4` Working rules going forward, added to `CONTRIBUTING.md`: one
  purpose per PR, the maintainer reads every diff before merge, and no merge
  on the strength of an agent's summary alone.
- [ ] `H5` **[M]** Seek at least one outside reader for the OPF engine and
  the transformer models before registration.
- [ ] `H6` **[M]** Run the review as the course's "dependency audit": read
  each module line by line with no agent running, write a short note on
  what it does, and rewrite by hand any function that cannot be explained.
  Differences between the hand version and the existing one are findings.
- [ ] `H7` **[M]** Sustainable-pace rules for the remaining work: one major
  design decision per agent session, a break before committing to a design
  an agent proposed, time-boxed sessions, a ten-minute debrief after large
  ones, and asking the agent to explain rather than only to produce. The
  cited studies found experienced developers slower on their own familiar
  code with AI while believing they were faster, so measure rather than
  assume.
- [x] `H8` Expect registry reviewers to do "repository archaeology": share of
  AI co-authored commits, commit bursts, test-to-source ratio, CI status.
  The README statement (`M1`) should answer those questions before they are
  asked.
  *Status:* covered by the README statement (`M1`).

| Module group | Reviewed | Notes |
|---|---|---|
| Parsing, validation, schema | ☐ | |
| Analysis and reporting, Findings | ☐ | |
| Transformations and manifests | ☐ | |
| Line constants | ☐ | |
| Nodal admittance, HELM | ☐ | |
| OPF and PF engine (`ext/BMOPFOpfExt`) | ☐ | |
| Transformer models | ☐ | |
| IBR, DC, control profiles | ☐ | |
| Solution verification and projection | ☐ | |
| I/O adapters (DSS, PMD, JSON, CLI, MCP) | ☐ | |

## Phase 10 — Agent configuration

- [ ] `A1` Extend `AGENTS.md` with: a source-tree map, the selective-test
  command (`T2`), the tolerance policy (`V1`), the expected-value rule
  (`V6`), and a Git guard list (no force-push, no history rewrite, no
  commits to `main`).
  *Status:* test rules, Git rules, and a source map added. The selective-test
  command and the tolerance policy wait on `T2` and `V1`.
- [ ] `A2` Add project commands or skills for the repeat workflows: add a
  Finding code, add an OpenDSS oracle test, run the release gates.
- [ ] `A3` Add a hook or pre-commit entry that runs the two generator
  `--check` gates so stale generated files cannot be committed.
- [ ] `A4` Keep plans in files for multi-session work and delete them when
  the work merges, so they do not become the next orphaned notes. A plan
  states the goal, design decisions with their trade-offs, anticipated
  problems, and milestones with checkpoint criteria (tests pass, code read,
  plan updated, maintainer can explain it).
- [ ] `A5` Keep commands single-purpose ("run the gates and report", not
  "run, fix, update docs, and push"), and revise `AGENTS.md` whenever an
  agent gets a convention wrong rather than correcting it in chat.

## Phase 11 — Release rehearsal and registration (deferred)

Do not start until phases 0–10 are closed and the maintainer approves.

- [ ] `R1` **[B]** All `RELEASING.md` gates pass on the exact release commit.
- [ ] `R2` Close the open decisions in `RELEASING.md` (bundled-schema review,
  fixture provenance, Registrator installation).
- [ ] `R3` Dry run: install from the release commit by URL into a clean
  depot on Julia 1.10 and latest; run the README quick example.
- [ ] `R4` Register with `@JuliaRegistrator register` and release notes; be
  present for the three-day waiting period and answer in the maintainer's
  own words.
- [ ] `R5` Verify the TagBot tag, GitHub release, versioned docs, and Zenodo
  DOI; switch the README to `Pkg.add("BMOPFTools")`.
- [ ] `R6` Delete this file or reduce it to a pointer, and remove the links
  to it from `README.md` and `RELEASING.md`.

## After registration

- JOSS submission. Requirements beyond this roadmap: six months of public
  history (the repository became public on 2026-06-12), tagged releases,
  evidence of research use, and an AI usage disclosure section. Commit
  history is bursty (260 commits in June 2026), which JOSS screens for; a
  steady cadence from here helps.
- OpenSSF Best Practices passing badge, once `M4`, `Q1`–`Q5`, and per-release
  notes exist.
- FAIR4RS self-assessment after the DOI and citation metadata are in place.

## Decisions needed from the maintainer

1. Keep the name `BMOPFTools`, or rename before registration (`K3`).
2. Formatter: JuliaFormatter with BlueStyle, or Runic (`Q4`).
3. Fate of each file in the orphaned-notes table (`G4`).
4. Ipopt: drop the weak dependency or add an extension that uses it (`K6`).
5. Platform claim: add macOS/Windows CI or stay Linux-only (`C4`).
6. Whether staged draft spec pages ship in the first registered docs (`D7`).
7. Whether a JOSS paper is planned, since it shapes `M3` and the cadence.

## Deliberately not adopted

- A coverage percentage as a merge gate (the course suggests 90 percent).
  Oracle, contract, and property evidence is the stronger standard here.
- Committed manifests for the library itself. Julia libraries are tested
  against compat ranges; a committed manifest belongs only in `benchmark/`.
- ColPrac's one-approval rule, which presupposes several maintainers. `H4`
  and `H5` are the single-maintainer substitute.
