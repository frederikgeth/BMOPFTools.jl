# Versioning & the data model

This page is for contributors whose change could break a downstream user or
an existing case file. It sets out what the package promises to keep stable,
how data-model changes are migrated, and who decides on them.

BMOPFTools has two independent version axes:

1. The **package version**: the Julia package SemVer in `Project.toml`. It
   governs the code API. The version is `0.1.0`, which is being prepared as
   the first registered release; no version has been registered yet (see
   [`RELEASING.md`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/RELEASING.md)).
2. The **data-model (spec) version**: the BMOPF JSON schema version, declared
   in `meta.$schema` and handled by [`BMOPFTools.migrate`](@ref). It governs
   the data.

A change can touch one axis, the other, or both. They are released on
different cadences and have different compatibility promises.

## Package SemVer

The package follows [semantic versioning](https://semver.org/) under the
[ColPrac](https://github.com/SciML/ColPrac) pre-1.0 conventions. While the
package is `0.x`:

- Breaking changes bump the minor version: `0.y.z` → `0.(y+1).0`.
- New features and fixes bump the patch version: `0.y.z` → `0.y.(z+1)`.

Development on `main` may contain unreleased breaking changes. Registered
patch releases must keep the documented contracts of their minor series. Use
a released version and commit your application's `Manifest.toml` for
reproducibility. Until the first registration, and for unregistered
development snapshots, pin a commit:

```julia
Pkg.add(url = "https://github.com/frederikgeth/BMOPFTools.jl", rev = "<commit-sha>")
```

### What counts as a breaking change

The public API is larger than the exported functions. A change to any of the
following is breaking and must bump the minor version:

- **Public names.** `test/public_api.toml` records the exported names and the
  names declared `public` without being exported (reached as
  `BMOPFTools.name`, for example `BMOPFTools.migrate`). Both carry the same
  promise. Removing or renaming a name, changing a signature, or moving a name
  from exported to public-only is breaking; `test/public_api_tests.jl` fails
  until the file is updated on purpose. Every public name is on the
  [API reference](../api.md).
- **Finding codes.** Renaming or removing a code, or changing what triggers
  it, is breaking. Adding a code is not breaking, but it needs a row in the
  [Finding-code reference](../findings.md).
- **Result-dict shape.** The structure of the dict returned by
  [`solve_opf`](@ref) and read by [`profile_solution`](@ref); see the
  [OPF result dictionary](../results.md).
- **Report shape.** The fields of [`Finding`](@ref), [`SummaryReport`](@ref),
  and [`SolutionReport`](@ref).
- **Execution envelopes and provenance records.** The JSON execution
  responses, semantic keys, and the build-manifest, parameter-binding,
  differentiability-report, and KKT-diagnostic records are research-facing
  API. Before 1.0 they may change in a minor release. Each provenance record
  carries an explicit `/vN` schema identifier, and consumers must reject or
  migrate an unknown version.

A deprecation is compatible only while the old call keeps working; removing
it needs a breaking release. Interfaces marked internal or experimental, and
names that start with an underscore, are outside this promise.

## Data-model (spec) version

The BMOPF data model is versioned separately from the package. A case file
declares its spec version in `meta.$schema`. [`parse_bmopf`](@ref) calls
[`BMOPFTools.migrate`](@ref), so analysis, OPF, and augmentation code only
sees the current shape. You can also call `BMOPFTools.migrate` on a dict you
built yourself.

The machinery lives in `src/io/migrate.jl`:

- `_SPEC_VERSIONS` maps each accepted `meta.$schema` URI to an internal
  version tag. Today every accepted URI maps to one tag, `:draft`, which is
  also `_CURRENT_SPEC`. The version-to-version migration chain is therefore
  empty.
- A `$schema` URI that is not in `_SPEC_VERSIONS` raises an `ArgumentError`,
  because it probably means a newer spec. A dict without `meta.$schema` is
  accepted as is.
- Field-level migrations run on every input, whatever its declared version.
  Each one appends a `W.MIGRATE.*` note to `_meta`, one code per kind of
  transformation, so the change is auditable. The codes are listed in the
  [MIGRATE family](../findings.md#MIGRATE-—-input-migration-notes).

### What the spec does *not* track: derived reductions

Not everything a case dict can carry is part of the versioned spec. Keys with
a leading underscore, such as `_simplification_log` and the per-line
`_merged_from` written by the [simplification passes](../tutorial_simplify.md),
are package-level provenance conventions, not schema fields. They are not
validated, not migrated, and carry no compatibility promise.

The data model is meant for exchanging benchmark cases, and this has a
consequence. A network run through `simplify_network` (merged corridors,
pruned stubs, collapsed switches) is a lossy, derived compile target. The
spec records neither that it was reduced nor how to undo it. A tool that
reads a simplified case sees only the reduced topology, with no schema signal
that intermediate buses, per-segment impedances, or shunt-bearing stubs were
removed.

So exchange the source case and simplify at solve time, as
[`fix_case`](@ref) does, rather than distributing the reduced form as the
artifact of record. The design rationale, which keeps the fuller
representation canonical and treats the dense form as derived, is in
[Object identity: derived reductions](../semantic_modeling.md#derived-reductions).
Making the dense compiled form a spec-tracked companion of the full model is
a candidate for a future schema revision.

### Adding a new spec version

When the data model advances, add a migration step. The recipe is mirrored
from the header of `src/io/migrate.jl`:

1. Bundle the new schema under `src/validation/schemas/<tag>.json`, and
   record its path and SHA-256 fingerprint in `schemas/bundled-schema.toml`.
2. Add an entry to `_SPEC_VERSIONS` that maps the canonical `$schema` URI to
   a new version tag.
3. Write a `_migrate_<old>_to_<new>(net) -> net` function.
4. Add that step to the chain in `migrate`.

### The migration-path requirement

Every data-model change ships a migration step, so that old case files keep
parsing. In practice, legacy forms are accepted as shorthand and migrated
forward. Two examples in the codebase:

- `wye_delta` and `delta_wye` accept the legacy single
  `r_series`/`x_series` and place it on the wye winding (`r_series_from` for
  Yd, `r_series_to` for Dy), with zero on the delta winding
  (`W.MIGRATE.XFMR_SERIES_FIELDS`).
- Renamed component fields such as `v_rated` and `v_ref_*` are migrated to
  their `v_nom*` names (`W.MIGRATE.FIELD_RENAMES`).

One legacy shape is rejected instead of migrated: a scalar bus `v_min` or
`v_max`. The bounds are per-phase arrays, and a scalar raises an
`ArgumentError` that asks you to write one entry per phase terminal.

See items 20 and 21 of the
[Task Force feedback](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/docs/taskforce_feedback.md)
for the modeling background of the transformer migrations.

### Data-model changes go through the Task Force

The BMOPF data model is owned by the IEEE PES Task Force, not by this
repository. BMOPFTools tracks the spec; it does not extend it on its own.
A proposed model change follows this path:

1. Propose it through `docs/taskforce_feedback.md` and the Task Force
   process. That document is the implementation-feedback channel into the
   spec.
2. Once the Task Force accepts it into the spec, implement it here behind a
   migration step, as above.

The only local additions are informal extension fields whose names start with
`_` (for example `_meta`, `_pmd`, `_slack`). They are never reported as schema
violations, and they are the place for converter passthrough and provisional
fields that the Task Force has not adopted. Anything that should be portable
across compliant tools belongs in the spec, not in an extension field.

## Case fingerprint method

A result records the case it was solved on as a SHA-256 fingerprint and the
method that made it, `BMOPFTools.case_sha256/N`. The rules are at the top of
`src/io/case_fingerprint.jl`, and [Case binding](../solution_file_reference.md#Case-binding)
says how readers treat each method.

The fingerprint is taken after the migrations that `parse_bmopf` applies
(`migrate` and `_materialize_transformer_core_shunts!`). An edit there that
changes what an existing case parses to therefore changes its fingerprint, even
when `case_fingerprint.jl` is untouched. When the hash of any existing case
changes:

1. Raise the number in `_CASE_FINGERPRINT_METHOD`.
2. Decide what readers do with files of the previous method, in
   `_compare_fingerprint`, and update the table in Case binding.
3. Write the new expected text by hand in the test set "the hashed text belongs
   to the method string" of `test/case_fingerprint_tests.jl`. It has a
   case for each migration and terminal alias, and for the kinds of
   transformer core shunt. Add one with each new migration: an edit that no
   case covers goes unnoticed.

The check of `/2` files also calls `_strip_derived_bus_fields` and
`_terminal_conventions_dict`. If their output changes, keep the old behavior in
the `/2` section of `case_fingerprint.jl`; otherwise older files become
`unbound`.

## Other guard-rails tied to releases

- **Julia versions.** The `[compat]` floor in `Project.toml` is Julia 1.10.
  The CI test job runs a literal `1.10` and the latest stable release (`1`).
  Fresh-installation jobs run both Julia versions against JuMP 1.29.4 and
  the latest JuMP (`.github/workflows/ci.yml`).
- **PowerIO versions.** The `[compat]` bound is the oldest version on which the
  OpenDSS import tests pass. The last step of the integration job runs those
  tests with that version pinned (`test/minimum_powerio.jl`); every other step
  resolves the newest one. When the step fails, raise the bound in `Project.toml` and
  `test/Project.toml` and the version named in [PowerIO readers](@ref
  powerio-readers), or repair the import for that version.
- **Other dependency versions.** The Julia 1.10 fresh-installation job loads the
  package and runs one analysis with every direct dependency at the oldest
  version that `[compat]` allows (`test/minimum_dependencies.jl`). When the step
  fails, raise the bound of the dependency named in the error. Passing it does
  not show that the test suite passes with those versions.
- **Coverage.** Codecov reports on every pull request; explain a drop in the
  pull request.

The JSON execution envelope and the OPF provenance records have their own
schema identifiers, which package SemVer does not replace. The bundled
validation schema is fingerprinted in `schemas/bundled-schema.toml`.
`RELEASING.md` describes the regeneration and release gates and the
decisions still open before the first registration.
