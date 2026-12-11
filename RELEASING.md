# Preparing and publishing releases

The first General registration is being prepared as **0.1.0**. No registration
has been requested. Do not tag or register until the remaining decisions below
are settled and the exact release commit has passed CI.

## Compatibility and support

The package supports Julia 1.10 and later compatible Julia 1.x versions. CI
uses a literal 1.10 job and latest stable. JuMP 1.29.4 is the conservative
first-release floor selected for validation; older releases are not promised.
The fresh-install matrix tests that exact version and latest JuMP on both
Julia versions. This is not an exhaustive test of every allowed transitive
version. Keep dependency bounds honest as new features are introduced.

The standard CI suite requires JuMP, Ipopt, MadNLP, and OpenDSSDirect to load.
An import failure must fail the job. Gurobi remains optional and license-gated.
The installation matrix separately tests core-only operation, both JuMP load
orders without Ipopt, and a small Ipopt power-flow solve. It creates temporary
environments instead of using developer manifests. Linux is the CI target;
other platforms require their own validation before making stronger claims.

Ipopt is a weak dependency that no extension is triggered by. That is
deliberate: the JuMP extension looks Ipopt up at run time as the default
optimizer, and listing it under `[weakdeps]` lets `[compat]` bound the Ipopt
version a user installs alongside the package without making it a hard
dependency. Test dependencies are declared only in `test/Project.toml`; the
legacy `[extras]`/`[targets]` test target was removed because `Pkg.test`
ignores it when a test project exists and the two lists had drifted apart.

Git history (about 250 MB packed) still contains data files that were later
moved to BMOPFDraftData. History is not rewritten. Registry installations
download a source tree, not the history, so this affects only clones.

## Local release gates

Use Python 3.11+ for the metadata generators. Python is not required by the
Julia package test suite. Generator checks run separately in CI.

```sh
python3 scripts/generate_finding_registry.py --check
python3 scripts/generate_executable_knowledge.py --check
python3 scripts/check_release_metadata.py
python3 scripts/check_llms_entrypoint.py
julia --project=test --startup-file=no -e 'using Test, BMOPFTools; include("test/scientific_contract_tests.jl"); include("test/executable_knowledge_tests.jl"); include("test/execution_interface_tests.jl")'
BMOPF_REQUIRE_TEST_DEPS=true julia --project=test --startup-file=no test/runtests.jl
julia --startup-file=no test/fresh_install.jl 1.29.4
julia --startup-file=no test/fresh_install.jl latest
julia --project=docs --startup-file=no docs/make.jl
```

Instantiate the test and docs environments first. CI additionally runs the
isolated DiffOpt and downstream-extension suites. Local existing manifests
are useful for development but are not evidence of a fresh installation.

External dataset checks remain opt-in through `BMOPF_RESTRICTED_DATA`; see
`test/RESTRICTED_DATA.md`. Restricted CSIRO MV/LV and ENWL data live in
BMOPFDraftData, with all original license notices preserved. Do not restore them
under the package tree or silently download them during package installation.

## Schema and public API baseline

`schemas/bundled-schema.toml` records the SHA-256 of the actual bundled schema
and the package commit that last changed it. The upstream draft is mutable;
its current contents differ from the bundled file. An identical upstream
revision has not been established, so the manifest explicitly does not claim
one. Review the bundled differences with the specification owner before the
first release. Do not replace the runtime schema just to match upstream main.

`schemas/README.md` records the PowerIO 0.11.3 archive comparison and the
remaining differences from a pinned upstream draft. The accepted archive URI
is a reviewed intake alias, not a replacement runtime schema.

Public contracts include exported APIs and supported qualified APIs, Finding
codes and meanings, result/report shapes, execution envelopes, and documented
OPF extension records. Deprecations retain working old entry points until a
breaking release. Explicitly internal or experimental interfaces are excluded.
Keep package SemVer, data-model migrations, execution schema versions, and
provenance schema identifiers distinct. Scientific claims/PSK identities remain
book-owned; package changes must preserve the ARCHITECTURE.md boundaries.

## First-release decisions still requiring maintainer review

- Review and understand the final code, including generated/AI-assisted changes.
  The General registry asks that a maintainer fully understand generated code
  and that substantial AI contributions be disclosed in the README. The README
  section "Use of generative AI" makes that disclosure and says the review is
  unfinished; remove that caveat only when the module-by-module review of
  `src/` and `ext/` is complete.
- Review the bundled schema's differences from upstream and record the agreed
  supported snapshot. The fingerprint is evidence of identity, not approval.
- Review the synthetic fixture provenance and CC BY 4.0 scope in
  `test/data/README.md` and `test/data/license.md`. Both the former IEEE/Kersting
  geometry inputs and inline analysis fixture have been replaced.
- Verify the Registrator app installation. The local General name/similarity
  check passed for `BMOPFTools`; the registration PR must pass it again.
- Verify TagBot actually triggers tagged docs. A writable Documenter deploy key
  and the DOCUMENTER_KEY secret exist; their pairing and tag-triggered deployment
  still need an end-to-end check.
- Require green CI for the exact release commit and review coverage changes.

## Historical preparation evidence (2026-09-12)

- Clean-source `Pkg.test` passed on macOS ARM64 with Julia 1.10.11 and pinned
  JuMP 1.29.4, and Julia 1.13.0 with latest resolved JuMP: each reported 9,170
  passes and 39 explicitly skipped/broken checks, with no failures.
- Fresh core installation, both JuMP load orders, and an Ipopt solve passed on
  those two configurations. CI covers the other matrix combinations.
- Isolated DiffOpt and downstream extension tests passed on Julia 1.13.0.
- Scientific-contract, executable-export, JSON-interface, Python metadata, and
  documentation build gates passed. The updated CI YAML parses locally.
- OpenDSSDirect 0.9.9 emits a method-overwrite precompilation diagnostic on
  Julia 1.13 and falls back to loading; its live comparison tests passed. This
  upstream issue is not treated as permission to skip a failed backend import.

These local results do not replace Linux CI on the final release commit.

## Compatibility cleanup evidence (2026-09-26)

Scheduled CI on September 23 resolved PowerIO 0.11.3 and exposed a rejected
archived schema URI. The fix accepts that exact, reviewed historical-baseline
alias; schema validation and rejection of unreviewed revisions remain enabled.

- Clean-source `Pkg.test` with PowerIO pinned to 0.11.3 passed on Julia 1.10.11
  with JuMP pinned to 1.29.4, and Julia 1.13.0 with JuMP 1.31.2. Each reported
  12,938 passes and 36 skipped/broken checks, with no failures or errors.
- Fresh installation on Julia 1.13 passed core-only loading, both JuMP load
  orders, and an Ipopt solve (29 assertions).
- The documentation build and all four Python metadata gates passed.

Use clean checkouts for cross-version release testing: recipe subprocesses
activate the package root, so an ignored developer manifest from a newer Julia
can invalidate a direct run against the older compatibility floor. These local
results supplement, rather than replace, CI on the final release commit.

The subsequent fixture-licensing update replaced the three IEEE/Kersting
geometry decks and their inline geometry examples. The new synthetic inputs
passed 108 focused geometry assertions on Julia 1.10 (including 20 live
OpenDSS comparisons), the conversion regressions, and a clean-source full
suite on Julia 1.13: 12,946 passes, 36 skipped/broken checks, no failures/errors.
The rewritten tutorial/documentation build and all metadata gates also passed.

## Registering the approved release

1. Fold the changelog fragments into `CHANGELOG.md` with
   `python3 scripts/assemble_changelog.py --write`, then finalize `Project.toml`,
   changelog, migration notes, and docs. Stay at 0.1.0
   for the first registration; do not claim 1.0 stability prematurely.
2. Regenerate the executable export after any version change:
   `python3 scripts/generate_executable_knowledge.py --write`. Review the diff
   and rerun the gates above before committing.
3. Install Julia Registrator for the public package repository. Comment
   `@JuliaRegistrator register` on the exact approved commit, followed by
   `Release notes:` and the release summary. This creates a General PR.
4. Resolve registry checks and feedback. Retrigger on corrected source commits.
   A new package normally waits three days; later versions normally wait
   fifteen minutes plus checks/review. Use `[noblock]` for non-blocking comments.
5. After acceptance, let TagBot create the matching tag and GitHub release.
   Verify versioned docs and install the registered version in a new environment.
6. Update the README/installation page to lead with `Pkg.add("BMOPFTools")`
   once that command really works. Keep the Git URL instructions for development.

## Later releases and mistakes to avoid

While on 0.x, compatible fixes/features increment the patch; incompatible
changes increment the minor. After 1.0, use patch/minor/major in the usual way.
Review CompatHelper PRs rather than automatically trusting broadened bounds.
Never overwrite registered releases, retarget their tags, or remove historical
release trees. A bad release normally needs a new corrective version. Severe
failures or incorrect historical bounds may also require registry compatibility
corrections or yanking; yanking does not prevent existing manifests reinstating
the old code. Do not change a registered UUID to solve ordinary release issues.

After both repositories' scientific changes are reviewed, repin the generated
book pairing from the book workflow. Do not edit its generated pair manifest
from this repository. Choose a sustainable support policy; there is no need to
publish on a fixed schedule or maintain every old branch indefinitely.

Primary references: [General](https://github.com/JuliaRegistries/General),
[AutoMerge](https://juliaregistries.github.io/RegistryCI.jl/stable/guidelines/),
[Registrator](https://github.com/JuliaRegistries/Registrator.jl),
[TagBot](https://github.com/JuliaRegistries/TagBot), and
[Pkg compatibility](https://pkgdocs.julialang.org/v1/compatibility/).
