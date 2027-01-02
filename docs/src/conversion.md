# Conversion guide

This page documents both directions of format conversion:

- **Ingest** — OpenDSS `.dss` models are read by [`from_dss`](@ref) and emitted
  as a BMOPF data model.
- **Export** — a BMOPF data model is written to a PowerModelsDistribution
  ENGINEERING dict by [`to_pmd`](@ref), or back to an OpenDSS `.dss` model by
  [`to_dss`](@ref).

Each section records the deliberate decisions in those converters — the things
you would otherwise have to discover by diffing data.

## [PowerIO readers and distribution-tool data](@id powerio-readers)

[PowerIO](https://powerio.dev/) is a
[Rust project](https://github.com/eigenergy/powerio) for grid-data parsing and
conversion. BMOPFTools uses its
[Julia wrapper, PowerIO.jl](https://github.com/eigenergy/PowerIO.jl), which calls
the native Rust library in-process, and requires **0.12.6 or later within the
0.12 series**.
PowerIO reads several distribution formats into a typed
`PioModule{MulticonductorNetwork}`. BMOPFTools' tested import wrapper is
[`from_dss`](@ref) for OpenDSS; [`parse_bmopf`](@ref) reads BMOPF JSON.
Other PowerIO readers are available through PowerIO directly and do not gain
BMOPFTools' DSS-specific normalization and provenance audit automatically.

| Source data | PowerIO format token | Coverage and limits |
|---|---|---|
| OpenDSS circuit files | `dss` | Static circuit equipment and electrical data, and the load shapes that loads refer to (see the limits under [Load models](@ref dss-load-models)). Solve commands and monitors remain source instructions with diagnostics. Use `from_dss` for the BMOPFTools intake path below. |
| PowerModelsDistribution ENGINEERING JSON | `pmd` | A multiconductor reader in PowerIO. BMOPFTools' `to_pmd` is an export API; the former `from_pmd` import API has been removed. |
| BMOPF JSON | `bmopf-json` | PowerIO 0.12 writes one profile, the dsopt-schema 0.2.0 proposal. `from_dss` translates the names that differ from this package's draft dialect; a PowerIO release does not ratify a schema proposal. |
| Distribution CIM RDF/XML (GridAPPS-D / CIMHub profile) | `cim-dist` | Per-phase connectivity, impedances, loads, shunts, switches, transformers, and sources. Transformer tanks, DER, controls, geometry, and other unmapped classes produce diagnostics; unresolved line impedances block conversion. The writer has no independent CIMHub or profile-schema validation yet. |
| PSS®SINCAL distribution projects | `sincal-multiconductor` | Selected native SQLite/`.sinx` profiles and acquired Access tables paired with the original MDB, with explicit variant/snapshot selection. Unsupported required components reject parsing. Source echo, IR restoration, and PF preparation are supported; native SINCAL execution remains unverified. |

For the exact reader profiles and current limits, see PowerIO's
[distribution guide](https://eigenergy.github.io/powerio/guide/distribution.html),
[SINCAL guide](https://eigenergy.github.io/powerio/guide/sincal.html), and
[0.12.6 Julia release notes](https://github.com/eigenergy/PowerIO.jl/releases/tag/v0.12.6).
GridLAB-D, PowerFactory, CYME, and Synergi Electric are potential sources through
an appropriate supported exchange format; this is not a claim of direct native
readers for those tools.

PowerIO also reads pandapower JSON and several transmission exchange formats
into a **`BalancedNetwork`**. SINCAL has a separate `sincal-balanced` profile.
Those readers do not supply a conductor-level BMOPFTools model or reconstruct
missing phase and neutral data. The two network families remain distinct.

For example, inspect a distribution CIM input and its BMOPF emission directly:

```julia
import PowerIO

module_ = PowerIO.parse("feeder.xml"; format="cim-dist")
module_.diagnostics                      # source-reader evidence
emission = PowerIO.emit(module_, "bmopf-json")
emission.diagnostics                     # target conversion losses
```

Review both diagnostic lists before using the emitted data. A successful
PowerIO parse or emission does not establish BMOPFTools schema validity,
equipment applicability, or numerical agreement. Feeding an intermediate
OpenDSS export to `from_dss` also cannot recover information lost in that export.

SINCAL Access intake additionally requires explicitly acquired companion tables;
PowerIO does not run acquisition tools. It checks the original MDB's length and
hash, without independently attesting the companion table cells. Active daily
profiles require a snapshot. The distribution reader is strict by default;
`assume_inactive_source_controls=true` opts into an experimental schema-11.5
NULL-control assumption with diagnostics and provenance. Referenced voltage
sources currently block ordinary DSS/PMD/BMOPF emission, so a parsed SINCAL
network is not necessarily convertible to BMOPFTools.

## [Design philosophy: ingestion is a semantic projection](@id ingest-philosophy)

!!! note "This is one instance of a model-wide principle"
    Reconstructing the named real-world asset rather than a solver-convenient
    encoding is a stance that governs the whole data model — validation findings
    and [fix recipes](@ref fix) as much as ingest. The general
    statement, and the catalog of representational collisions it resolves
    (capacitor-vs-shunt, load-vs-generator, line-vs-transformer, …), live on the
    [Object identity & semantic projection](@ref object-identity) page. This
    section covers the OpenDSS-specific *lowering*.

`from_dss` does not aim to be a byte-faithful transcoder. It is closer to a
**compiler frontend**: PowerIO does the lexing and parsing, and `from_dss` then
performs *semantic analysis* — inferring phase and neutral identity, fingerprinting
voltage regulators, classifying grounding and galvanic zones — to lower a loosely
specified OpenDSS model onto a canonical, conductor-level data model. Just as a
compiler is not expected to round-trip back to the original source whitespace but
*is* expected to preserve program semantics and diagnose errors the source
obscured, BMOPFTools optimizes for a different goal than a faithful copy.

The goal hierarchy is explicit:

> **Semantic faithfulness + data-quality leverage  >  byte-level round-trip.**

A lossless transcode of an OpenDSS deck would preserve every quirk of its
encoding — implicit earth nodes, regulators expressed as control loops over
ordinary lines, phases identified only positionally — and in doing so would leave
the network *unanalysable*. You cannot run a semantic data-quality check (is this
star point grounded? which buses share a galvanic zone? is this a four-wire or
three-wire segment?) on a representation that never made those facts explicit. The
non-trivial mapping is therefore not incidental; it is the price of being able to
reason about the network at all.

Three pillars make a non-identity transformation safe to rely on:

1. **Canonicalize representation.** Normalize terminals, neutral/earth, regulator
   structure and grounding onto one explicit convention (the
   [ingest steps](@ref from-dss-ingest) below), so every downstream pass sees the
   same shape.
2. **Surface inferences as findings, never silent assumptions.** Every inferred
   fact is emitted as a provenance finding (`I.PROV.*`) with a confidence tag, so
   a heuristic that guesses wrong is *diagnosable*, not hidden. This is the
   correctness burden a pure transcoder never takes on, paid down openly.
3. **Record provenance.** The transformation manifest and `net["_meta"]` keep an
   auditable trail of what was normalized, so the projection is reproducible
   (same inputs + pinned versions ⇒ same canonical output) and any drift is
   visible.

The aim, then, is **reproducible compatibility with deliberate surgery** — not
losslessness. What is preserved is the physics and the semantics; what is
normalized away is redundant or ambiguous *encoding*, and even that is recorded.

### Background and precedents

This is a principled stance with a clear lineage, in power systems and beyond.

- **In this project's own design goals.** The Task Force benchmark architecture
  argues for *maintaining semantics in the data model* precisely to make data
  debugging tractable and to avoid benchmarking pitfalls
  ([ref. 2](references.md#refs)), building on a survey of the data-quality
  problems that pervade existing distribution datasets
  ([ref. 14](references.md#refs)).
- **A two-layer model is established practice.** PowerModelsDistribution
  deliberately separates a human-facing *engineering* model from a solver-facing
  *mathematical* model, connected by an explicit lowering step
  ([ref. 15](references.md#refs)); BMOPFTools pushes the same idea one stage
  upstream, from "engineering vs math" to "raw export vs benchmark-grade model."
- **Model the entities, not the coordinate transform.** The IEC Common
  Information Model represents a network through explicit terminals and
  connectivity nodes ([ref. 23](references.md#refs)) — the very structure
  OpenDSS leaves implicit and `from_dss` reconstructs. This runs against a
  long-standing reflex in power engineering to reason in *coordinate-transformed*
  models (symmetrical components, Kron reduction) that discard the
  conductor-level data a four-wire model — and a non-expert collecting it —
  actually needs ([ref. 10](references.md#refs), [ref. 17](references.md#refs));
  see the [buses & terminals primer](terminals_primer.md).
- **Good data modeling is a discipline in its own right.** Outside power systems
  the same lesson recurs: *tidy data* observes that data is usually organized for
  ease of entry rather than analysis, and that standardizing the mapping from
  semantics to representation is what makes reliable, composable tooling possible
  ([ref. 22](references.md#refs)); the **FAIR** principles make *provenance and
  shared vocabularies* — not raw dumps — the basis of reusable data
  ([ref. 21](references.md#refs)); **Open Power System Data** brings the same
  validated, reproducible raw-to-results discipline to energy-system modeling
  ([ref. 24](references.md#refs)); and **W3C PROV** formalizes provenance as the
  mechanism that makes a non-identity transformation trustworthy — notably
  defining validity itself through a normalization process
  ([ref. 25](references.md#refs)).

What is distinctive about BMOPFTools is not any one of these ideas but their
**synthesis**: semantic canonicalization, a stable and code-addressable
data-quality vocabulary ([findings](findings.md)), standards-grounded augmentation
([case augmentation](augmentation.md)), and a provenance manifest — assembled
specifically to make distribution-OPF benchmarks reproducible.

## [OpenDSS ingest (`from_dss`)](@id from-dss-ingest)

[`from_dss`](@ref) parses an OpenDSS model **in-process** via
[PowerIO.jl](https://github.com/eigenergy/PowerIO.jl) and emits BMOPF JSON
directly. PowerModelsDistribution.jl is not involved, and the earlier PMD-based
`from_pmd` parser has been removed. (To normalize transformer no-load shunts,
`from_dss` also asks PowerIO for its PMD-format output of the same module;
that is a PowerIO writer, not PowerModelsDistribution.jl.) Values arrive in **SI units**
already (line lengths in meters, impedances in Ω, powers in W/var/VA); PowerIO
normalizes the DSS unit declarations internally, so `from_dss` applies no further
scaling.

The pipeline is:

```
OpenDSS .dss ──PowerIO.jl──► raw BMOPF dict ──from_dss post-processing──► BMOPF data model
```

On top of what PowerIO emits, `from_dss` (and the `parse_bmopf`/`migrate` path it
shares) applies a handful of deliberate normalizations so the result lands on the
BMOPF conventions:

- **Identifier case-folding** — all ids and references lower-cased (below).
- **Terminal remap** — `1,2,3,4 → a,b,c,n`. The OpenDSS earth node `.0`
  becomes a separate, perfectly grounded return terminal `n_ref`; it is not
  merged with the conductor neutral `n` (below).
- **Transformer impedance normalization** — PowerIO's lumped single-impedance
  form is migrated onto the per-winding fields the OPF reads (below).
- **Transformer fidelity** — PowerIO retains BMOPF transformer neutral
  grounding, fixed taps, center-tap leakage, delta-wye leakage, and the validated
  `n_winding` cases. PowerIO 0.12 writes these, and the `ibr` and
  `control_profile` tables, as top-level schema 0.2.0 fields. `from_dss` renames
  the fields whose 0.2.0 name differs from the draft (`tap_ratio` → `tap` on
  two-winding transformers, `energy_cost_rate` → `cost`), reverses the sign of a
  constant `power_factor.pf`, and records both under
  `_meta.powerio_bmopf_dialect`. Files written by PowerIO 0.11 under
  schema 0.1.0 parked these fields under `extras`; `migrate` still folds them
  back (`W.MIGRATE.XFMR_EXTRAS_FOLD`, `W.MIGRATE.TOP_LEVEL_EXTRAS_FOLD`). This
  does not imply support for every field in the 0.2.0 schema. An explicit
  `no_load_shunt = {winding, g, b}` becomes an ordinary shunt on its declared
  winding, with provenance in `_meta.explicit_transformer_core_shunts`, and
  suppresses duplicate percentage-based core branches. Its losses stay assigned
  to the owning transformer and enter the network balance once. See
  [Transformer models](transformer_models.md) for the shunt conventions.
- **System frequency capture** — the OpenDSS base frequency (`Set
  DefaultBaseFreq`, itself defaulting to 60 Hz; European decks set it to 50)
  is otherwise absent from BMOPF impedance data, so `from_dss` reads
  the typed PowerIO network's `base_frequency` and records it on `net["meta"]["frequency"]`,
  keeping the case self-contained. It is metadata only — **never** used to
  rescale impedances (there is no OpenDSS-style base-frequency scaling in
  BMOPF) — and feeds the cross-object consistency check
  `W.DOM.FREQUENCY_MISMATCH`. Override it with `from_dss(path; frequency=…)`
  when the deck relied on a base frequency it never stated, or you know the
  intended value; the chosen source (`"powerio"` or `"override"`, plus the
  parsed value when overridden) is recorded on
  `net["_meta"]["frequency_source"]`. A PowerIO regression that dropped or
  hard-coded the base frequency would be caught by the ingest tests, which
  assert distinct 50 Hz and 60 Hz decks map to distinct `meta.frequency`.
- **Line ratings** — `i_max` is the normal rating `normamps`, not `emergamps`,
  and only where the deck states it. See [Line ratings](@ref dss-line-ratings).
- **PV systems become IBRs** — an OpenDSS `PVSystem` imports as an `ibr`
  (`prime_mover = "PV"`) together
  with a `control_profile` for its control law, for example a `power_factor`
  profile for a fixed-PF unit. [PV systems](@ref pvsystem-import) below states
  the sign, terminal and rating conventions, and what is not carried over.
- **The source keeps its nominal voltage and its set-point** — `v_magnitude` is
  `pu` times `basekv`, and `v_declared` on the bus of the source is `basekv`, per
  conductor. Levels, bases and augmented bounds use the second
  ([Set-point and nominal voltage](@ref source-nominal-voltage)).
- **No slack price** — the imported `voltage_source` is left without a `cost`;
  the [augmentation pass](augmentation.md) supplies one (below).

What is **faithful**: connectivity, phasing, linecode matrices,
[load models](@ref dss-load-models) inside their voltage band,
transformer neutral grounding, native 3-winding transformer data, and SI
impedances pass through unchanged. What is **lossy or not yet supported** —
dynamic regulator control, unsupported auto-transformer representations, and
source fields with no BMOPF counterpart — is cataloged under
[Known limitations](#Known-limitations); most are tracked as upstream PowerIO.jl
issues.

### [PV systems](@id pvsystem-import)

These rules apply to a `PVSystem` read by `from_dss`:

| OpenDSS | BMOPF `ibr` |
|---|---|
| `pf` | `power_factor.pf` with the opposite sign: a positive OpenDSS `pf` injects reactive power, and in BMOPF [a negative `pf` does](spec/ibr.md). Unity has no direction and is kept. |
| `phases=1` | `SINGLE_PHASE`, from phase to neutral, phase to phase, or phase to earth |
| `phases=3 conn=wye` | `FOUR_LEG`, with the return on the conductor neutral `n` or on earth |
| `phases=3 conn=delta` | `THREE_LEG` |
| node 0, written or implied | the bus's perfectly grounded terminal `n_ref`, separate from the conductor neutral `n` |
| `kVA` | `s_max`, in equal shares per coil |
| `Pmpp`, `%Pmpp`, `irradiance` | `p_avail` is the power at the deck's irradiance. `p_max` is the lower of the panel limit and `p_avail`, per coil. When the irradiance lowers it, `_meta.opendss_pv_available_power` keeps the panel limit. |

`to_dss` reverses the power-factor sign again when it writes a `PVSystem`.

OpenDSS runs a PV system at its available power, while the active power of an
`ibr` is a decision between `p_min = 0` and `p_max`. To reproduce the OpenDSS
snapshot, set `p_min` equal to `p_max`. With that setting, the solved terminal
power agrees with OpenDSS within 1 VA, and the voltages within 0.01 V or 2e-4
relative, for power factors 0.95, −0.95 and 1 on each connection in the table
(`test/pvsystem_import_tests.jl`, on a two-bus four-wire feeder).

Some settings are not carried over:

- A fixed `kvar` setpoint is dropped and leaves the reactive power free within
  `q_min` and `q_max`. `%cutin`, `%cutout` and `VarFollowInverter` are dropped
  too, so a unit that OpenDSS would switch off at low irradiance still
  produces. Each dropped field is reported as `EMIT.BMOPF.FIELD_DROPPED`.
- An `InvControl` volt-var curve arrives with `q_unit = "PU"`, which the solvers
  refuse with `E.INT.DROOP_UNSUPPORTED`.

### [Line ratings](@id dss-line-ratings)

OpenDSS gives a line a normal rating, `normamps`, and an emergency rating,
`emergamps`. BMOPF has one current limit, `i_max`, which an OPF enforces at
every solution, so `from_dss` imports the normal rating. PowerIO writes
`emergamps` to `i_max` and does not emit `normamps`; `from_dss` corrects this.

| The deck states | `i_max` | Recorded in `_meta["opendss_line_ratings"]` |
|---|---|---|
| `normamps` | `normamps` | — |
| `normamps` and `emergamps` | `normamps` | `emergency` |
| `emergamps` only | absent | `default_normamps`, `emergency` |
| neither | absent | `default_normamps` |
| `normamps=0` on the line, linecode or geometry | absent: OpenDSS reads 0 as no limit | `unlimited` |
| ratings on the wires of the line | `normamps` of each conductor's wire | `conductors`, if they differ from the one rating OpenDSS reports |

**A rating that the deck leaves out does not become a limit.** OpenDSS then
reports `normamps=400` and `emergamps=600`, whatever the conductor. For a series
`Reactor`, which imports as a line, it derives a rating from the reactor's kvar.
These defaults do not affect its power flow, but as an `i_max` they could bind
and change the dispatch. A line rated only for emergencies raises
`W.PROV.DSS_EMERGENCY_RATING_ONLY`.

The rules of OpenDSS decide between a line and its linecode: the last assignment
counts, so `linecode=lc normamps=99` rates the line at 99 A and
`normamps=99 linecode=lc` at the rating of the linecode. A rating taken from the
linecode goes on the BMOPF linecode, and one that the line sets itself, or takes
from a `geometry`, goes on the line and overrides the linecode. If a line with
`normamps=0` shares a rated linecode, the rating goes on the other lines instead,
because that line would inherit it.

`i_max` has one entry per conductor, and an OpenDSS rating is one number per
line. A rating that the line or its linecode states therefore applies to every
conductor, the neutral included. If the neutral is smaller, lower its entry.
Ratings are in amperes and do not depend on the length unit.

**A line built from wire data has a rating for each conductor.** OpenDSS reports
the rating of the first conductor for the whole line. A 90 A neutral beside 210 A
phases is then rated 210 A, or the phases 90 A if the neutral is listed first.
For a line with a `geometry`, or with a `spacing` and `wires`, `cncables` or
`tscables`, `from_dss` instead gives each conductor the `normamps` of its own
`WireData`, `CNData` or `TSData`:

- A `normamps` on the line after its geometry or wires, or on the `LineGeometry`,
  applies to every conductor, as in OpenDSS.
- A reduced line (`reduce=yes`, or a `spacing` with fewer phases than conductors)
  has no neutral row. Its entries are the ratings of the phase wires.
- A wire that states only `emergamps` is rated at two thirds of it, as in OpenDSS.
- A conductor whose wire has no rating, or `normamps=0`, keeps the one OpenDSS
  reports for the line.
- If that is the first conductor, OpenDSS reports no limit for the line. The
  import still rates the others from their wires, and gives each unrated conductor
  the largest of those ratings, because `i_max` cannot leave one conductor
  without a limit. If no wire has a rating, the line has no limit.
- If the deck does not show which wire a conductor has, as after `like=` with a
  `wire=` that names no `cond=`, every conductor keeps the OpenDSS rating.

A limit that a conductor gets from another one can be too high for it.
`W.PROV.DSS_CONDUCTOR_RATING_ASSUMED` names the lines and conductors.

`_meta["opendss_line_ratings"]["conductors"]` lists the lines on which the wires
say more than the OpenDSS rating. Each entry has that rating (`normamps`), the
imported `i_max`, the `unrated_conductors`, and `resolved`, which is `false` if
the wires could not be identified.

[`to_dss`](@ref) writes `i_max` as `normamps`. It writes back a recorded
`emergamps` if the line still has the normal rating it was imported with. All
other lines get the OpenDSS defaults, so OpenDSS reports 400 A for a line without
a limit, and an emergency rating of 600 A even for a line with a higher
`normamps`.

A deck cannot hold an `i_max` that differs between conductors: `to_dss` writes
its first entry, and importing that deck gives it to every conductor. `to_dss`
refuses such a case with `W.EXPORT.DSS_RATING_UNVERIFIED`. With
`allow_unverified_ratings=true` it writes the deck, returns that warning, and
passes on PowerIO's `EMIT.DSS.VALUE_COLLAPSED`.

`test/dss_line_ratings_opendss_tests.jl` compares the import and the export with
the ratings that OpenDSS reports, for each case above, and the rating of each
conductor with those that OpenDSS holds for its wire data.

### [Disabled equipment](@id disabled-equipment)

OpenDSS solves a circuit as if a disabled element were not in the deck, and
`from_dss` leaves such an element out of the network. The rest is the network
you would get by deleting the element: buses and terminals that only disabled
equipment reached are removed as well. A bus that enabled equipment reaches
stays, even when nothing supplies it any more.

| OpenDSS class | Left out when disabled |
|---|---|
| `Load`, `Generator`, `PVSystem`, `Capacitor`, shunt `Reactor`, `Transformer` | yes, from the `enabled` property and the `Enable`/`Disable` commands |
| `Line`, `Vsource`, `Storage` | yes, by PowerIO |
| `RegControl`, `InvControl`, `SwtControl` | from PowerIO 0.12.8, by PowerIO; before that their state is not read |
| other controls | no: their state is not read |

The import warns with `W.PROV.DSS_DISABLED_EXCLUDED`, which names the elements.
`net["_meta"]["opendss_equipment_state"]` lists them with the records, buses and
terminals left out, and is absent when nothing was disabled. The warning and the
list cover the classes in the first row of the table. The network
itself has no in-service flag, so [`to_dss`](@ref) writes the enabled equipment
only.

PowerIO 0.12.8 and later resolve the state in deck order and write no record for
a disabled element. The list then names a transformer without its subtype
(`transformer.x`). It also covers a disabled capacitor or reactor that is no
shunt, because it connects two buses or two phases, and gives no record name for it.
Earlier releases leave such a unit out without a warning.

Earlier PowerIO releases do not report the order of a property edit and a
command, or whether a property was copied by `like=`
([eigenergy/powerio#1066](https://github.com/eigenergy/powerio/issues/1066)).
With those, the state is sometimes an assumption, and updating PowerIO removes
the doubt:

| Deck | Assumed | Warning |
|---|---|---|
| `enabled=` and a command that names the element disagree | the command came last | `W.PROV.DSS_STATE_UNCERTAIN` |
| `Disable load.*` or `Enable load.*` decides the state | every element of the class was already defined | `W.PROV.DSS_STATE_UNCERTAIN` |
| an element is defined `like=` a disabled one | it is disabled too, whereas OpenDSS enables it | none of its own: it appears in the list of `W.PROV.DSS_DISABLED_EXCLUDED` |

`W.PROV.DSS_STATE_UNCERTAIN` also covers two elements that these releases give the
same record name, of which it keeps one: a capacitor and a reactor both called
`x`, or a wye–wye bank `x`, which becomes `x_1`, `x_2` and `x_3`, next to a
transformer called `x_1`. To avoid all of these, write `enabled=` once in the
definition of each element, also on a `like=` copy, and give elements distinct
names.

`test/disabled_equipment_tests.jl` compares the import with OpenDSS for each
class in the first row of the first table, disabled by property and by command:
the network equals that of the deck without the element, its buses are those of
OpenDSS, and with all of them disabled at once the voltages agree within 0.01 V.

### [Elements that are not imported](@id dropped-elements)

An element of the deck that BMOPF has no record for is missing from the network,
and so is any bus that only it reached. The network is then a different circuit
from the deck. `from_dss` raises `E.PROV.DSS_ELEMENT_DROPPED`, which names the
elements, and lists them with their class, name, buses and reason in
`net["_meta"]["opendss_dropped_elements"]`. [`analyze`](@ref) reports the same
Finding, also on a case you saved and read again.

| OpenDSS element | Result |
|---|---|
| Series `Capacitor`, one-phase delta `Capacitor` on one node | dropped |
| Series `Reactor` given by `kvar` and `kv` | dropped |
| `Isource`, `Fault`, `VCCS`, `AutoTrans`, and any other class without a BMOPF record | dropped |
| `Transformer` whose windings fit no BMOPF subtype | dropped |
| `Reactor` given by `R` and `X` without `bus2` | a [shunt](spec/shunt.md) to earth |
| `Storage` | a load with the power it has in the snapshot; its dispatch and energy limits are lost, so `dss_original_element` blocks in the [ledger](@ref source-field-ledger) |

OpenDSS connects the second end of a reactor without `bus2` to node 0 of its bus,
so each phase is the impedance ``R + jX``, in ohm, from its node to earth. The
import reads `bus1`, `phases`, `conn=wye`, `R`, `X` and `enabled`. A reactor with
any other property is dropped, and so is one without `X`: OpenDSS would derive `X`
from its default `kvar`, which gives 1555 Ω on one phase. The reactor is also
dropped if no other imported element reaches its node.
`test/dss_import_gate_opendss_tests.jl` compares the admittance of ten such
reactors with the one OpenDSS builds, and the node voltages of the imported
feeder with those of OpenDSS.

Data objects (line codes, wire data, load shapes), meters, controls and protection
devices carry no current and are not counted. A control can still change the
circuit that OpenDSS solves, for example the tap of a regulated transformer; see
the limitations at the end of this page. Disabled elements are not counted either,
because OpenDSS solves without them. PowerIO does not read the state of a class it
has no model for, so an `Isource` whose `enabled` property and `Disable` command
disagree is reported as dropped.

### [Ingest warnings: the full report](@id ingest-warnings)

`from_dss` is loud about fidelity loss: every piece of OpenDSS information
that could not be represented in BMOPF is collected during the parse. The
console `Warning` you see after a call is a **preview only** — one line per
diagnostic class. Nothing is lost, and nothing is written to disk: the
**received diagnostic records travel with the returned network dict**, so you can inspect
it whenever you like:

```julia
net = from_dss("Master.dss")

net["_meta"]["powerio_warnings"]      # Vector{String} — the warning list
println.(net["_meta"]["powerio_warnings"]);   # print them all, one per line
net["_meta"]["powerio_diagnostics"]   # the same list, one record per class
net["_meta"]["powerio_source"]        # absolute path of the parsed .dss file
```

PowerIO 0.11 aggregates dropped fields and retains at most 100 element locators
per field. The record includes the total count and an `elements_truncated` flag.
A shorter warning list does not establish fewer losses. Inspect
`net["_meta"]["powerio_diagnostic_details"]` for the structured records;
filtering rendered messages alone can miss elements named only in `details`.

The [source field ledger](@ref source-field-ledger) reports incomplete attribution
as `truncated_upstream`. This can occur on supported builds. Known element identities survive, but omitted identities
are not inferred. Reader diagnostics remain separate evidence: a complete
writer field mapping does not imply that every source command was understood.

The same diagnostics reach the [analysis framework](analysis.md) as
[`Finding`](@ref)s — [`powerio_findings`](@ref) reads them off the dict and
[`analyze`](@ref) reports them in the provenance section. They keep powerio's
own code (`EMIT.BMOPF.FIELD_DROPPED`), so an import loss stays distinguishable
from a validation finding in this package's `W.`/`E.`/`I.` grammar. The two
still answer different questions — what the conversion could not carry over,
against the quality of what arrived — and one report now carries both. A
`from_dss` call fills a caller's vector directly:

```julia
findings = Finding[]
net = from_dss("Master.dss"; findings=findings)
```

One `Finding` stands for one `(code, severity, component type)` class.
Its `detail` retains the element paths, bounded field `attributions`, and
`source_records` indexing the raw intake diagnostics. `count` counts source
records contributing to that class, not affected elements. An aggregate can
span several classes; the analysis summary counts the original diagnostics
once and sums all records for each code. Each attribution's
`source_element_count` is the upstream aggregate total, not a per-class count.
Incomplete lists carry `attribution_complete = false` and an unattributed
network record. PowerIO `remark` and `note` severities map to `INFO`.

### [The source field ledger](@id source-field-ledger)

Alongside the raw warnings, `from_dss` records **which OpenDSS fields it did and
did not carry over**, so a caller can gate on the answer instead of grepping
prose:

```julia
mapping = net["_meta"]["powerio_source_mapping"]

mapping["fields"]                     # source fields demonstrably represented in BMOPF
mapping["unmapped_fields"]            # source fields with no BMOPF representation
mapping["blocking_unmapped_fields"]   # …of those, the ones that move the physics
mapping["blocking_dropped_elements"]  # elements of the deck that are not in the network
mapping["by_field"]["kv"]             # per-field record (see below)
```

Every `by_field` record carries the same keys. `mapped_scopes` are the objects
where the mapping was demonstrated *on the converted output*; `warned_scopes`
are the objects whose source carried the field and where the parser dropped it;
`unmapped_scopes` is the difference — the actual fidelity gap — and `scopes` is
the union, i.e. the field's full footprint in the source. `impact`,
`reason` and `physical_readiness_blocking` classify the gap.

Classification is per `(element kind, field)` where the kind matters: dropping
a `length` from a **switch** is benign, because BMOPF models a switch as an
ideal closure with no series impedance, whereas dropping the same field from a
**line** would change its impedance. An unrecognized field stays blocking.

A field is non-blocking only if the converted record holds its effect, or if a
snapshot power flow in OpenDSS does not depend on it:

| Field | Of | Why it does not block |
|---|---|---|
| `dss_source_length`, `dss_source_units` | line | the length as written; the line holds the resulting series impedance |
| `dss_switch` | line | the line holds the impedance that the `switch` flag gives it |
| `dss_flattened_properties` | line | PowerIO's copy of the source text |
| `dss_original_element` | line | names the series reactor that the line replaces |
| `basemva` | source | base of a per-unit impedance, which is written in ohm |
| `nominal_phase_kv` | source | derived from `basekv` |
| `ppm_antifloat` | transformer | a numerical regularization, 1 ppm of the rating by default ([specification](spec/transformer-admittance.md)) |
| `spectrum`; `%seriesrl`, `puxharm`, `xrharm` | any; load | read in harmonic studies only |
| `faultrate`, `pctperm`, `repair`; `numcust`, `relweight` | any; load | read in reliability studies only |
| `class`; `sub`, `subname`, `bank` | load; transformer | labels in reports |
| `emergamps` | line | recorded under [Line ratings](@ref dss-line-ratings) |

`kv`, `kvar` and `phases` of a capacitor or shunt reactor are mapped if they give
the susceptances of the shunt. A capacitor's `cuf`, `numsteps` and `states`, and a
load's `xfkva` and `allocationfactor`, are mapped where the import reads them as
OpenDSS does ([below](@ref dss-ordered-properties)). Losses that change the circuit
block, each with its own `reason`: among them the forms of these fields that are
not read. `test/dss_import_gate_opendss_tests.jl` checks these classes against
OpenDSS, except `ppm_antifloat`, `emergamps` and the switch rule above.

Gate on both lists:

```julia
ready = isempty(mapping["blocking_unmapped_fields"]) &&
        isempty(mapping["blocking_dropped_elements"])
```

`blocking_unmapped_fields` is only as complete as the warning list it was built
from, so read it together with the status keys:

```julia
mapping["warning_status"]                # no_warnings | parsed | partially_classified |
                                         # truncated_upstream | unrecognized_warning_format
mapping["warnings_truncated_upstream"]   # true ⇒ unmapped_fields under-reports
mapping["unclassified_warnings"]         # fidelity losses not attributable to one field
```

| `warning_status` | Meaning |
|---|---|
| `no_warnings` | PowerIO reported no fidelity loss |
| `parsed` | every warning was attributed to a source field |
| `partially_classified` | some warnings name no single field; they are listed in `unclassified_warnings` |
| `truncated_upstream` | the upstream warning list was cut short |
| `unrecognized_warning_format` | no warning could be attributed |

An empty `blocking_unmapped_fields` is a fidelity statement **only** under
`no_warnings` or `parsed`. `partially_classified` is common on ordinary decks
and is reported through the status key alone, so check it explicitly. For
`truncated_upstream` and `unrecognized_warning_format` the ledger did not see
the whole input, and `from_dss` additionally emits a console warning.

Two source semantics have no BMOPF field but are preserved rather than dropped,
on `net["_meta"]["powerio_source_semantics"]`: an OpenDSS load's `vminpu` /
`vmaxpu` (the voltage domain over which its load law is valid — *not* a bus
voltage bound) and a voltage source's `model`. Read them through
[`powerio_source_behavior_contract`](@ref), which joins each threshold to the
converted load's bus, terminal map and nominal voltage. It is non-mutating:
with `plan_auxiliary_constraints=true` it returns the same records as *candidate*
terminal-voltage-ratio constraints, but nothing is ever added to a model.

Scope keys (`"load:ld1"`, `"source:source"`) are lower-cased for the same reason
identifiers are — see below — so records join across all three `_meta` blocks.

### [Capacitor steps, allocated loads and reactive limits](@id dss-ordered-properties)

OpenDSS applies the properties of an element in the order of the deck, and some of
them change what an earlier one meant. PowerIO keeps the last value of each.
`from_dss` recovers the order for the elements below, computes the value OpenDSS
uses, and records each change in `_meta.powerio_intake_repairs`. What it does not
read stays in `blocking_unmapped_fields`.

**Capacitor steps.** The shunt holds the steps that are on.

- The last of `kvar` and `cuf` defines the bank. `cuf` gives the susceptance
  ``2\pi f C`` at the base frequency of the deck.
- `numsteps` divides a `kvar` stated before it, and not one stated after it. With
  `kv=0.4`, `kvar=600 numsteps=2` is a bank of 600 kvar and
  `numsteps=2 kvar=600` one of 1200 kvar.
- Every step has the first entry of `kvar`, also if the entries differ. Each step has
  its own entry of `cuf`, and zero if there is none.
- `states` switches the steps that exist when OpenDSS reads it; a step without an
  entry is off. `numsteps` switches all steps on again.

These stay in the gate: a delta bank with more than one step on, for which OpenDSS
adds the earlier steps again (two equal steps give 1.5 times their sum); a capacitor
switched by a `CapControl`; `r`, `xl`, `harm`, `cmatrix` and `basefreq`; a second
`numsteps`; and a deck that solves off its base frequency. A star bank with a
floating star point (`bus2=b.4.4.4`) and steps or `cuf` is not imported, and is
reported as [dropped](@ref dropped-elements).

**Allocated loads.** `xfkva` and `allocationfactor` (0.5 by default) set ``P`` to
`xfkva · allocationfactor · |pf|` with the power factor stated so far (0.88 by
default). A `kw` after them replaces it. The value of ``Q`` follows the last `pf` or a `kvar`
after them. This needs PowerIO 0.12.8 or later; earlier versions do not give the
order, and the fields stay in the gate. They also do for a load that states `kva`,
`kwh` or `cfactor`, or a `kvar` before `xfkva`, for a load with a shape, and if the
deck has `Set allocationfactors` or `AllocateLoads`.

**Generator limits.** OpenDSS uses `maxkvar` and `minkvar` for a voltage-controlled
generator (`model=3`) only. A `model=1` generator keeps the ``Q`` of its `pf` or
`kvar`, also outside these limits. It imports with that ``Q`` as both bounds, and
the repair keeps the limits of the deck.

**Load neutral impedance.** `rneut` and `xneut` have no effect on a delta load, with a
negative `rneut` (the default), or if the last conductor is grounded already; they
are mapped in these cases. Otherwise they stay in the gate and are not imported.
OpenDSS has no single value for them: the impedance is in the primitive admittance
of the load, which `Set mode=direct` uses, but an iterated solution subtracts it
again. Where that solution converges, its voltages are those without the impedance.
Model a grounded neutral with a reactor.

`test/dss_ordered_properties_opendss_tests.jl` compares these rules with OpenDSS: the
susceptances with the primitive admittance, the powers with those of the load and
generator, and the node voltages.

### Identifier case-folding

OpenDSS identifiers are case-*insensitive* but case-*preserving*: `SourceBus`,
`sourcebus` and `SOURCEBUS` denote the same bus, and different statements in one
model may spell it differently. BMOPF keys are matched exactly, so `from_dss`
**case-folds OpenDSS identifiers and the references to them to lower case** on
ingest. Folded are the keys of `bus`, `linecode`, `line`, `switch`, `load`,
`generator`, `voltage_source`, `shunt`, `ibr`, `capacitor` and every
transformer subtype, and the reference fields `bus`, `bus_from`, `bus_to` and
`linecode`. `control_profile` ids and the `control_profile` reference on an
`ibr` keep the spelling PowerIO emitted. This is lossless — OpenDSS uniqueness up to case guarantees folding
only reunites references to the same object. If two ids in a collection ever fold
to the same value (which valid OpenDSS cannot produce) `from_dss` raises rather
than silently dropping one.

### [The earth terminal (OpenDSS `.0`)](@id earth-terminal)

`from_dss` preserves PowerIO's materialized node-0 terminal as a separate,
perfectly grounded return named `n_ref`. The conductor neutral (OpenDSS node 4)
remains `n`. PowerIO chooses the synthetic reference number from the bus's node
inventory; it is not always terminal 5. Intake uses the source IR's grounded
terminal list, not a fixed numeric substitution. Regression tests in
`test/opendss_semantics_tests.jl` check that the two returns remain distinct.

Nodes 1–3 become `a`/`b`/`c` and node 4 becomes `n`. A further node that is
neither grounded nor the materialized reference, such as the midpoint of a
zig-zag winding, is an internal conductor and keeps its number (`5`, `6`, …);
the terminal conventions classify it as a phase.

For example, a transformer with `bus=lv conn=wye` and a feeder carrying node 4
imports with winding map `[a,b,c,n_ref]`, feeder map `[a,b,c,n]`, and
`perfectly_grounded_terminals=[n_ref]`. A 0.3 Ω shunt on `n` remains finite and
does not become the transformer star's connection to ground. The explicitly
wired `bus=lv.1.2.3.4` instead imports with winding map `[a,b,c,n]`. Units of
three or more windings import, solve and assemble the same way
(`test/nwinding_bare_bus_opendss_tests.jl` compares them with OpenDSS). On a
bus named without node numbers, `rneut` has no effect: the winding neutral is
already at node 0.

The `neutral` role includes these device return terminals for existing winding
consumers; the reserved name `n_ref` and
`_meta.opendss_ground_references.by_bus` identify the mathematical reference.
It is not evidence of a physical fourth wire. A bus carrying both `n` and the
perfectly grounded `n_ref` retains `n` as its conductor-neutral metadata. The
case-wide role declaration and source mapping survive `write_bmopf`/`parse_bmopf`.
Other multiple-neutral declarations remain subject to the existing diagnostics.

#### [Limits on a bus with `n` and `n_ref`](@id grounded-return-limits)

A bus with the terminals `a`, `b`, `c`, `n` and a perfectly grounded `n_ref` has three
phases. Its `v_min`, `v_max`, `vpn_min`, `vpn_max` and `va_nom` take three entries, and its
`vpp_min` and `vpp_max` take the three pairs of `a`, `b` and `c`. The sequence and
unbalance limits apply to `a`, `b` and `c`. The position of `n_ref` in `terminal_names`
does not matter.

Earlier versions counted `n_ref` as a fourth phase, so older files can hold four entries,
or six pairs. Such an array is still read, provided that every entry which involves the
extra terminal sets no limit: `null`, `-Inf` or 0 for a lower limit, and `null` or `Inf`
for an upper limit. [`augment_case`](@ref) wrote it so. The extra terminal is the one that
earlier versions counted: of `n` and `n_ref`, the one listed second. An extra entry that
does set a limit is an error in the solves, and [`analyze`](@ref) reports it as
`W.INT.DIM_MISMATCH` with `detail["reason"] == "limit_on_grounded_return"`. To limit the
voltage of `n`, use `vn_max`.

An `n_ref` that is not perfectly grounded is not a return, and is counted as a phase as
before. If the bus has no other neutral, `n_ref` is its neutral.

Older imports that merged the two terminals cannot be repaired from the saved
target alone. Re-import the original DSS input; historical
`_meta.earth_terminal_routing` records describe the old lossy behavior.

### Source phase relation and report qualification

PowerIO 0.11.6 retains authored `leadlag` in transformer source extras but drops it
from its BMOPF transformer export, which always encodes the ANSI relation.
OpenDSS refers `leadlag` to the higher-voltage winding: `lag` means the
lower-voltage winding lags it by 30°, `lead` that it leads. On a step-down unit
(winding 1 the higher-voltage winding, or equal voltages) `lead` therefore gives
clock 11 from winding 1 to winding 2, and on a step-up unit `lag` does. In both
cases OpenDSS couples wye phase `k` to the delta coil between terminals `k` and
`k−1`. That is the clock-1 coupling with the
second and third phase terminals exchanged on both sides, so `from_dss`
exchanges them in `terminal_map_from` and `terminal_map_to`, together with any
per-terminal `i_max` entries. It keeps the exchange only if
[`transformer_phase_relation`](@ref) then reports clock 11, and records it in
`_meta.powerio_intake_repairs`. A unit whose deck gives no `leadlag` takes the
OpenDSS default, `lag`, so a step-up unit without it gets the exchange too; its
repair record has `leadlag_source = "opendss_default"`, and it has no ledger
row. It then **checks** each authored value: the
source clock follows from the source winding connections and `leadlag`, and
the target clock from [`transformer_phase_relation`](@ref) on the converted model.

| Source connections | `leadlag` | Source clock (winding 2 vs 1) | Ledger outcome |
|---|---|---|---|
| mixed wye/delta, 3-phase, 2 windings, `kv₁ ≥ kv₂` | `lag`, `ansi` (OpenDSS default) | 1 | `verified` if the target clock is 1 → mapped, not blocking |
| mixed wye/delta, 3-phase, 2 windings, `kv₁ ≥ kv₂` | `lead`, `euro` | 11 | `verified` after the phase exchange → mapped, not blocking |
| mixed wye/delta, 3-phase, 2 windings, `kv₁ < kv₂` | `lag`, `ansi` | 11 | `verified` after the phase exchange → mapped, not blocking |
| mixed wye/delta, 3-phase, 2 windings, `kv₁ < kv₂` | `lead`, `euro` | 1 | `verified` if the target clock is 1 → mapped, not blocking |
| equal connections (Yy, Dd) | any | 0 | `not_applicable` → mapped, not blocking |
| any other shape (including a mixed pair without rated winding voltages), or an unrecognized value | — | — | `indeterminate` → blocking |

The source clocks were measured against OpenDSS for both connection orders,
for step-down, step-up and equal-voltage units, and
are re-checked by the test suite whenever OpenDSSDirect is available, which also
checks that the imported model reports the clock OpenDSS measures and that its
primitive admittance matches OpenDSS's. A `known_mismatch`, a target clock that
still differs from the source after import, is a definite error in the converted
model's phase relation. It does not change magnitudes on a radial feeder fed
from one side, but it does matter for meshed or parallel transformers and for
any result compared by angle across the transformer.

`_meta.powerio_source_semantics.transformer_phase_relations` records the authored
value, `source_clock`, `target_clock` and `status` per transformer. The
structured phase relation describes the represented target and
carries this record in `source_preservation`. Markdown, terminal and tree views
append `source leadlag=… verified`, a `SOURCE MISMATCH` note, or `unverified`.
The existing upstream Finding `EMIT.BMOPF.TRANSFORMER_EXTRA_DROPPED` is kept.

### Earthing and nominal-voltage report semantics

Earthing zones describe represented connections, not TT/TN/IT installation
identity. `star_earthing` is `perfect` for an exact zero-voltage reference,
`impedance` for a positive finite local path, `none` for a represented infeed
return without a local path, and `indeterminate` when that return is absent.
A voltage source whose terminal map holds no neutral or earth terminal pins
terminal-to-ground voltages, so it is an ideal source referenced to ground by
construction. Its zone is `perfect`, and the `star_points` entry carries
`basis = "voltage_source_pins_phase_to_reference"` with no terminal. A source
terminal in none of the declared role lists does not change that: it is listed
in the entry's `unclassified_terminals` and reported by
`W.CONV.TERMINAL_UNCLASSIFIED`.
`star_points` records terminal identities; `neutral_earths` separately records
conductor-neutral paths, including the neutral of a voltage-source bus, which the
source holds at 0 V. `star_R_ohm` retains its legacy key but reports impedance
magnitude in ohms. Finite values remain finite on both sides of the old 1 Ω and
200 Ω cutoffs. Those configuration keys remain readable for compatibility but
no longer control this classification.

`n_downstream_earths` counts buses with a represented local neutral earth away
from infeed buses. It does not count electrodes within a bus, parallel paths,
or prove a protective-earth arrangement. `protective_system_status` remains
`indeterminate`. A `4-wire` tag requires a neutral carried by represented closed
branches at every bus in the zone; source reference terminals alone do not
qualify. Missing conductors do not establish Kron-reduction provenance.

Voltage-level results expose `voltage_basis=phase_to_reference` and explain the
basis in human-readable output. For the balanced three-phase domain, 6.35 kV and
250 V correspond to approximately 11 kV and 433 V line-to-line. These are nominal
propagated values, not solved voltages. Conversion summaries count diagnostic
records and classes, not asserted distinct fidelity losses; mapped source fields,
retained source-only properties and parsing diagnostics can all contribute.

OpenDSS execution still depends on source and solution frequency. A default
frequency set after circuit creation can leave a previously created source at a
different frequency. This static importer does not execute `solve` or reproduce
session initialization; specify frequency before circuit creation or explicitly
on the source when reproducible native solves are required.

### Transformer impedance on ingest

PowerIO emits `wye_delta`/`delta_wye` units with a **single lumped**
`r_series`/`x_series` rather than the per-winding leakage the OPF and Ybus
builders read. That lump is already referred to the **wye winding's** base
(powerio-dist's `referred_resistance`/`referred_ohms` both take the wye
winding's `v_wye2`/`zb`, whichever side it sits on).

Which side it lands on is therefore not a free choice. `_yprim_yd` and the OPF
builder re-refer whichever side is the **delta** winding down to the wye base
via `n_ph/n_eff0²`; routing an already-wye-referred lump through that path
would apply the referral **twice**. So `migrate` /
`_migrate_transformer_series_fields!` moves it onto the wye side and leaves the
delta side at zero, where it picks up no extra referral:

| Subtype | Wye winding | Lumped value lands on | Delta side |
|---|---|---|---|
| `wye_delta` (Yd) | `from` | `r_series_from` / `x_series_from` | `0.0` |
| `delta_wye` (Dy) | `to` | `r_series_to` / `x_series_to` | `0.0` |

A `W.MIGRATE.XFMR_SERIES_FIELDS` note is recorded on
`net["_meta"]["migration_notes"]`. The migration is unconditional and runs for
any lumped source. A transformer that carries both a lumped field and a
per-winding field for the same component (for example `r_series` and
`r_series_to`) is rejected with an `ArgumentError` rather than merged.

For example, the 500 kVA 11 kV delta / 415 V wye unit in
`test/data/pf_comparison/pf_dy_xfmr.dss` (`%r=1.0` per winding, `xhl=4.0`)
arrives as `r_series_to = 0.02 × 0.415² / 0.5 = 0.006889 Ω` and
`x_series_to = 0.013778 Ω`, with both `_from` fields zero. Its Yd counterpart
`pf_yd_xfmr.dss` (11 kV wye / 415 V delta) lands on the *from* side instead, at
`r_series_from = 0.02 × 11² / 0.5 = 4.84 Ω` and `x_series_from = 9.68 Ω`.

The percentage→ohm conversions PowerIO performs upstream — and that `to_pmd`
reverses — are tabulated under
[Transformer impedance bases](#Transformer-impedance-bases).

### [Capacitor banks](@id capacitor)

BMOPF models a fixed **shunt capacitor bank** as the top-level `capacitor`
object — a nameplate-faithful, connection-aware shunt:

```json
net["capacitor"]["c1"] = {
  "bus": "b035", "terminal_map": ["a","b","c","n"], "configuration": "WYE",
  "q_rated": [600000.0, 600000.0, 600000.0],   // var, per phase (WYE)/pair (DELTA)
  "v_nom": 14400.0                            // V (L-N for WYE, L-L for DELTA)
}
```

A capacitor is a **constant susceptance** `B = q_rated / v_nom²`, so it
delivers the voltage-dependent reactive power `Q = B·V²` (exact capacitor
physics — only equal to the nameplate kvar at the rated voltage). Connections:
`WYE` (phase-to-neutral), `SINGLE_PHASE` (two terminals), `DELTA`
(phase-to-phase). It compiles to a terminal-space susceptance matrix and reuses
the same KCL injection as a `shunt` (no decision variables — **fixed**). A
continuously-controllable / smooth capacitor (`B` a bounded decision variable)
is a documented future extension.

**Nameplate convention** (matches OpenDSS `Capacitor`): for a 3-phase bank of
total `kvar`, `q_rated` is the per-phase (WYE) or per-pair (DELTA) share
(`kvar_3ph/3`), and `v_nom` is phase-to-neutral for WYE/SINGLE_PHASE,
line-to-line for DELTA. Validated against OpenDSS's own Capacitor solve for WYE
and DELTA.

**Modeling a *fixed* bank in OpenDSS (replicable, no accidental switching).**
The toolbox models a **fixed** capacitor only. To produce a matching, constant
bank in OpenDSS (as the parity tests do):

- **no `New CapControl…` object** — a `Capacitor` without a `CapControl` never
  switches during a solve;
- **single step**, all states on — leave `Numsteps` at its default (1) and
  `states` at its default (all on), so the full nameplate kvar stays connected;
- **snapshot solve** (the default `Set Mode=Snapshot`) — no time series to drive
  a control;
- then `New Capacitor.x bus1=… phases=3 conn=wye|delta kv=<rated> kvar=<total>`
  is a constant susceptance `B = kvar/kv²` delivering `Q = B·V²`.

A multi-step `Capacitor` (`Numsteps>1`) or one driven by a `CapControl` is a
**switched** bank — discrete switching is **out of scope** here (planned later).

**Need a controllable/continuous source of reactive power today?** Use an
`ibr` (bounded `q_min`/`q_max`, or a Volt-VAr `control_profile`) or a
`generator` with reactive bounds — those already provide continuous, dispatchable
reactive support. The `capacitor` is specifically the *fixed* physical device.

Ingest status: `capacitor` is a hand-authored object. [`from_dss`](@ref) does
not produce it: PowerIO emits an OpenDSS `Capacitor` as a plain `shunt`
(B = kvar/kv²). The opt-in [`fix_case`](@ref) pass `apply_shunt_to_capacitor`
re-represents a capacitive shunt as a `capacitor`.

### [General n-winding transformers](@id n-winding)

BMOPF models a general **n-winding** (3+) transformer as the `n_winding`
transformer subtype: a winding-indexed list rather than the two-bus
`bus_from`/`bus_to` shape used by the other subtypes. This is the canonical
representation for substations with three (or more) galvanically isolated voltage
levels — e.g. an HV→MV→LV station, or a dual-secondary unit. It is implemented as
a **fully independent code path** (`src/io/nwinding.jl`,
`ext/BMOPFOpfExt/nwinding.jl`, and dedicated `n_winding` branches in the Ybus,
per-unit, results and analysis code) that shares no functions with the two-bus
transformer subtypes.

Data shape (`net["transformer"]["n_winding"][id]`):

```json
{
  "windings": [
    {"bus":"hv","terminal_map":["a","b","c","n"],"v_nom":66395.0,"configuration":"WYE","r_winding":0.21},
    {"bus":"mv","terminal_map":["a","b","c","n"],"v_nom":14376.0,"configuration":"WYE","r_winding":0.31},
    {"bus":"lv","terminal_map":["a","b","c","n"],"v_nom":2402.0, "configuration":"WYE","r_winding":0.32}
  ],
  "x_sc": {"1_2":5.0,"1_3":5.0,"2_3":3.0},
  "s_rating": 30.0e6,
  "g_no_load": 0.0, "b_no_load": 0.0
}
```

Conventions (mirroring OpenDSS, the n-winding reference data model):

- `windings` is ordered; **winding 1 is the reference** (`v_nom` is each
  winding's coil voltage; `N_k = v_nom[k]/v_nom[1]`). The winding's connection
  key is `configuration`; files that use the earlier names `connection` and
  `v_ref` are renamed by `migrate` on parse.
- Inter-winding leakage is stored as **pairwise short-circuit reactances**
  `x_sc["i_j"]` (i<j, Ω, all referred to **winding 1's** base) — the OpenDSS
  `XHL`/`XHT`/`XLT` / `Xscarray` form. Per-winding resistance `r_winding[k]` is in
  Ω on winding k's own base.
- The OPF/Ybus convert the pairwise reactances to the OpenDSS-style **ZB
  short-circuit matrix** referred to winding 1 — an `(n−1)×(n−1)` impedance matrix
  with winding 1 as the reference (`ZB[i,i] = Z_{1,i+1}`,
  `ZB[i,j] = ½(Z_{1,i+1}+Z_{1,j+1}−Z_{i+1,j+1})`). This is **exact for any `n`**:
  `ZB` has exactly `n(n−1)/2` independent entries and reconstructs every pairwise
  reactance (for `n≤3` it coincides with the star/T model). The OPF references
  winding 1 (`V_1ʳ − V_{i+1}ʳ = −Σⱼ ZB[i,j]·I_{j+1}ʳ`, ampere-turn `Σ N_k I_k = 0`)
  so no internal star node is needed; the Ybus uses `Yref = Cᵀ·ZB⁻¹·C` de-referred
  by the turns ratios. An off-diagonal/leg value **may be negative** for `n≥3` —
  physically correct, not an error. The OPF/PF is validated against OpenDSS's own
  3- and 4-winding solves.
- **`WYE` and `DELTA` windings** are both supported. A `WYE` winding's coil
  voltage is line-to-neutral (`v_nom` = L-N, terminal map carries a neutral); a
  `DELTA` winding's coil voltage is line-to-line (`v_nom` = L-L, no neutral, and
  `delta_roll = ±1` picks the vector-group rotation — the default is `+1`, and
  `-1` matches the delta OpenDSS builds for a delta-primary unit under its
  default lag; OpenDSS picks the direction per unit). The
  `√3`/coil-base factor lives in `v_nom`, so `r_winding`/`x_sc` are on the coil
  base `n_ph·v_nom²/s_rating` and per-unit needs no `√3` correction.

Ingest and export status: PowerIO 0.11 retains `n_winding` under the explicit
BMOPF 0.1 profile's `extras.transformer`; migration restores it for the validated
OpenDSS cases. Exact unit winding `tap_ratio` defaults without competing tap
bounds or controls normalize to the implicit nominal ratio, with
`W.MIGRATE.NWINDING_NOMINAL_TAP` evidence. Non-unit taps and tap bounds remain
unsupported by this numerical model and cause a solver-build rejection.
Per-winding `s_rating` is retained nameplate metadata, not an active constraint;
only an explicit supported `s_max` or `i_max` declares a winding limit. No rating
or missing pairwise reactance is inferred from the other windings. [`to_pmd`](@ref) exports
the unit as a PowerModelsDistribution transformer with the same windings; see
[Units with more than two windings](@ref to-pmd-windings).
The OPF/PF model is validated to match OpenDSS's own 3-winding solve.

### [Per-phase voltage source merge](@id source-merge)

OpenDSS commonly models a three-phase substation source as a `Circuit` element
plus per-phase `VSource` objects (`…_phB`, `…_phC`) — each a *single-phase*
source wired to one phase of a shared bus. PowerIO emits the BMOPF source data
directly; BMOPFTools keeps the phase arrangement classifier for provenance and
connectivity checks.

[`provenance_analysis`](@ref) classifies every polyphase source's stored angles
and raises `W.PROV.SOURCE_ZERO_SEQUENCE` /
`W.PROV.SOURCE_NEGATIVE_SEQUENCE` / `W.PROV.SOURCE_INCOHERENT_ROTATION` (see
[Findings](findings.md)). Connectivity analysis uses the same classifier to
flag a galvanic zone whose source arrangement cannot supply the phase count
declared by downstream buses.

### Pricing the slack source

The OpenDSS circuit object is simultaneously a voltage reference and an
implicit unbounded power injection. The BMOPF `voltage_source` captures **both**:
it is the network's current slack (see [Voltage sources: realization](spec/source.md#Realisation)).
What's missing for a well-posed cost objective on a raw utility dataset (no
generators at all) is a *price* on that imported power.

`from_dss` imports the source **without** a price (`from_dss` does not add a
`cost`). The [augmentation pass](augmentation.md) supplies one: it attaches a
per-phase **`cost`** to the source itself (default 1.0 \$/kWh, the
`slack_cost` field of [`AugmentationRecipe`](@ref)), so minimum-cost dispatch
equals loss minimization. No flow
bounds are added, so the source stays an unbounded slack, and no auxiliary
generator is created — the cost lives on the `voltage_source`.

## PMD field mapping (`to_pmd`)

[`to_pmd`](@ref) exports a BMOPF data model to a PowerModelsDistribution
ENGINEERING dict. It is an export-only path: BMOPFTools has no PMD reader, so
the mapping below is written in the BMOPF → PMD direction.

### Scaling and basic field mapping

- Units: the export sets `voltage_scale_factor = 1` and `power_scale_factor = 1`,
  so PMD voltages stay in volts and powers in W/var/VA.
- Angles: `v_angle` in **radians** → PMD `va` in degrees.
- Terminals: names → PMD integers, bus by bus; see
  [Terminal numbers in `to_pmd`](@ref to-pmd-terminals).
- Limits on voltages, currents, powers and line angles: see
  [Limits in `to_pmd`](@ref to-pmd-limits).
- `open_switch` → PMD `state` (`0` = OPEN, `1` = CLOSED).
- Load `model` → PMD `POWER`, `CURRENT`, `IMPEDANCE`, `ZIP` or `EXPONENTIAL`; see
  [Load models in `to_pmd`](@ref to-pmd-load-models).
- `settings.base_frequency`: the `frequency` keyword if given, otherwise
  `meta.frequency`, otherwise 50 Hz. A value that is not a positive number raises
  an `ArgumentError`.
- `settings.vbases_default`: for each voltage source, the largest phase-to-ground
  `v_magnitude`, at the source bus. PMD derives the base of every other bus from it.
- Pattern keys (`R_series_1_1`, `G_1_1`, …) → PMD matrices; line lengths stay in
  meters and linecode values in Ω per meter. A line with inline total matrices
  is written as a 1 m section carrying the totals. Matrices that the line or
  linecode does not state are written as zeros.
- Line and linecode shunts → PMD `g_fr`, `b_fr`, `g_to`, `b_to`; see
  [Line shunts in `to_pmd`](@ref to-pmd-line-shunts).
- Voltage source: the neutral is added to `connections`, last and at 0 V, and is grounded on the
  source bus (and added to the bus if it has none), since BMOPF
  [grounds the neutral of a source bus](spec/source.md) too. The terminals
  of that bus are listed in the order of the source's connections, which PMD relies on.
- A `_pmd` sub-dict on a component, if a caller supplies one, is merged into the
  exported PMD component verbatim. BMOPFTools itself never creates `_pmd`. Of a
  bus, `grounded` without `rg` or `xg` there is a solid ground.

### What `to_pmd` does not carry

| BMOPF content | Export behavior |
|---|---|
| `ibr`, the `dc_*` tables, and any table that is not in the schema | skipped with one warning for each table, which names up to five elements |
| `control_profile`, `line_geometry`, `wire_data`, `extras` | not exported, without a warning: they hold no equipment |
| `capacitor` | skipped with a warning |
| `n_winding` and `center_tap` transformers that PMD cannot represent | skipped with a warning that gives the reason; see [Units with more than two windings](@ref to-pmd-windings) |
| `open_delta_regulator` | skipped with a warning: PMD has no unit with two phase-to-phase coils and a phase that passes through |
| `single_phase_autotransformer` with both second terminals at 0 V | written as a plain two-winding transformer at nominal ratio; a non-unit `tap_ratio` is dropped with a warning |
| any other `single_phase_autotransformer`, such as one between two phases | skipped with a warning: the unit joins its second terminals, and PMD's transformer isolates them |
| a `wye_delta` or `delta_wye` unit whose delta side does not have three phases | skipped with a warning: PMD needs three |
| limits without a counterpart in PMD's optimization | not exported, with one warning for each limit field; see [Limits in `to_pmd`](@ref to-pmd-limits) |
| `r/x_neutral_*` of a winding without a neutral terminal, or of a regulator | dropped with a warning |
| a voltage-dependent load that one PMD load cannot represent | **rejected** with `ArgumentError` |
| a terminal name without a PMD number, or two terminals of a bus with the same number | **rejected** with `ArgumentError` |
| two transformers of different subtypes with one name | **rejected** with `ArgumentError`: PMD has one table for all |

### [Limits in `to_pmd`](@id to-pmd-limits)

`to_pmd` exports a limit where PMD 0.16 has a field with the same meaning that its
optimization reads:

| BMOPF limit | PMD field | Read by |
|---|---|---|
| bus `v_min`, `v_max` | `vm_lb`, `vm_ub`, one entry per terminal | all formulations |
| bus `vn_max` | the entry of terminal 4 in `vm_ub` | formulations with an explicit neutral |
| bus `vpn_min`, `vpn_max`, `vpp_min`, `vpp_max` | `vm_pair_lb`, `vm_pair_ub`: a list of `(terminal, terminal, limit)` | formulations with an explicit neutral |
| line, linecode and switch `i_max` | `cm_ub` | formulations with an explicit neutral, `ACRUPowerModel` and `ACPUPowerModel`. For a line, `IVRUPowerModel` only bounds the real and the imaginary part each, so up to √2 times the limit passes |
| line, linecode and switch `s_max` | `sm_ub` | see the warning below |
| line `va_diff_min`, `va_diff_max` | `vad_lb`, `vad_ub` in degrees | formulations without an explicit neutral |
| generator and voltage source `p_min`, `p_max`, `q_min`, `q_max` | `pg_lb`, `pg_ub`, `qg_lb`, `qg_ub` | all formulations |

A rating of the line takes the place of its linecode's, in PMD as in BMOPF. As in
[`solve_opf`](@ref), a voltage that a source sets has no limit from `vn_max`, `vpn_*`
or `vpp_*`.

These limits have no counterpart in PMD's optimization:

| BMOPF limit | Reason |
|---|---|
| bus `vpos_min`, `vpos_max`, `vneg_max`, `vzero_max`, `vuf_max`, `lvur_max`, `pvur_max` | PMD's optimization limits neither sequence voltages nor unbalance |
| bus `va_diff_min`, `va_diff_max` | PMD has no limit on the angle between the phases of a bus |
| generator `i_max`, `s_max` | PMD limits only the active and the reactive power |
| transformer `s_rating` | exported as the power base. BMOPF also limits the power of each coil by it. PMD's `sm_ub` limits the power of all coils together, at every winding |
| transformer `i_max_from`, `i_max_to`, and the `i_max` and `s_max` of a winding | PMD limits no winding current, and has one power limit for the whole unit |
| a range for a free tap | the export holds every tap at its stored value |

Each field that is set gives one warning, with the number of elements and up to five
names. A limit without effect, such as `Inf`, gives none.

!!! warning "Line power limits in PMD's `IVRENPowerModel`"
    PMD 0.16 computes the power of a line for `sm_ub` from the voltage of the bus whose
    index equals the index of the line. Use `ACRENPowerModel`, or a formulation without an
    explicit neutral, when `s_max` of a line matters. `to_pmd` warns when it exports one.

### [Terminal numbers in `to_pmd`](@id to-pmd-terminals)

PMD numbers the terminals of a bus. `to_pmd` derives the numbers for each bus:

| Terminal | PMD number |
|---|---|
| phases `1,2,3`, `a,b,c` or `L1,L2,L3`, in any case | 1, 2, 3 |
| the neutral of the bus: its `neutral_terminal`, else a neutral label of `terminal_conventions`, else `n` or `4` | 4 |
| `n_ref` on a bus without another neutral | 4 |
| a perfectly grounded `n_ref` on a bus with another neutral | 5, grounded |

[`from_dss`](@ref) writes `n_ref` for the OpenDSS node 0 (see
[the earth terminal](@ref earth-terminal)). Next to a neutral conductor it stays a
terminal of its own, because the conductor may float: joining the two would ground it.
A voltage source is the exception. BMOPF holds both terminals of its bus at 0 V, so
the source is connected to 4, and both are grounded.

`to_pmd` raises an `ArgumentError` for any other name, for an `n_ref` next to a neutral
that is not in `perfectly_grounded_terminals`, and for two terminals of a bus that would
get the same number.

!!! warning "A terminal 5 needs `kron_reduce=false`"
    PMD's default Kron reduction accepts only the terminals 1 to 4. On a bus with a
    terminal 5, `transform_data_model` stops with an `AssertionError` unless it is
    called with `kron_reduce=false`.

All 36 decks in `test/data/pf_comparison` can be exported after `from_dss`. PMD 0.16
solves 33 of them to the node voltages of OpenDSS, within 0.01 V or 2e-4 relative,
whichever is larger. Of the other three, two contain an `ibr`, which the export leaves
out. The last, `pf_open_delta_reg.dss`, has several solutions, since
only equal constant-power loads set the common-mode voltage behind its regulators.
With constant-impedance loads it has one, and PMD agrees with OpenDSS on it.

### [Line shunts in `to_pmd`](@id to-pmd-line-shunts)

BMOPF states the conductance and susceptance of a line shunt in siemens, and those
of a linecode in siemens per meter. PMD 0.16 computes the siemens of a branch as

```math
Y = 2\pi f \cdot \text{value} \cdot \text{length} / 10^{9},
```

with ``f`` the `base_frequency` of its settings. A susceptance field is therefore a
capacitance in nF per meter. This follows from `_admittance_conversion` in PMD's
source, and from its OpenDSS reader, which writes half of `cmatrix` at each end; PMD's
manual gives the unit as siemens/meter/Hz.

PMD applies the same factor to the conductance, so `to_pmd` exports both, each
divided by ``2\pi f / 10^{9}``, for either end and for inline matrices as well. The
export is exact at the exported frequency. Changing `base_frequency` afterwards
scales both, which is right for a capacitance and wrong for a conductance. To export
the case at another frequency, change its impedances and susceptances first.

PMD 0.16 solves an 11 kV, 30 km cable with a floating neutral at 50 Hz and at 60 Hz
to the node voltages of OpenDSS, within a relative tolerance of 2e-4. The
charging current moves the receiving end by about 2 %, and values left in siemens
give the voltages of a cable without charging.

### [Load models in `to_pmd`](@id to-pmd-load-models)

BMOPF and PMD scale the nominal power of each coil by the same functions of the
coil voltage over its nominal voltage. In both, that voltage is phase-to-neutral
for a wye coil and line-to-line for a delta coil, so `v_nom` becomes PMD's `vm_nom`
without a conversion.

| BMOPF `model` | PMD `model` | Coefficients |
|---|---|---|
| `constant_power` or absent | `POWER` | none |
| `constant_current` | `CURRENT` | none |
| `constant_impedance` | `IMPEDANCE` | none |
| `zip` | `ZIP` | `zipv`: impedance, current and power fractions, for active and then reactive power; cutoff voltage 0 |
| `exponential`, exponents 0, 1 or 2, equal on all coils | `POWER`, `CURRENT` or `IMPEDANCE` if both exponents agree, otherwise `ZIP` | `zipv` in the last case |
| `exponential`, other exponents | `EXPONENTIAL`, with a warning | `pd_exp`/`qd_exp` as PMD documents them, and the same values as `alpha`/`beta` |

PMD 0.16 solves with `alpha` and `beta`, but its `transform_data_model` passes them
on only when asked, with `eng2math_passthrough = Dict("load" => ["alpha", "beta"])`.
Without it, PMD stops with a `KeyError`.

A PMD load has one `vm_nom` and one set of ZIP fractions, and its exponents may
not be negative. `to_pmd` raises an `ArgumentError` for a voltage-dependent load
whose `v_nom` or fractions differ between coils, or that has a negative exponent.
Split a load with unequal coils into single-phase loads to export it.

### Before PMD can solve the export

BMOPFTools does not depend on PMD, so the exported dictionary holds enumerations
as strings. Replace them, including those in the transformer `configuration` vector,
and `data_model`, with PMD's enums. Do not use PMD's `correct_json_import!` for this
when the case has a transformer: it fails on connection lists of unequal length, and it
joins the per-winding lists of `tm_set` and `tm_fix` into a matrix. `_pmd_native` in
[`test/to_pmd_solve_tests.jl`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/test/to_pmd_solve_tests.jl)
shows the replacement.

The other fields that PMD 0.16 requires are in the export. Where the case states
nothing, they hold the neutral value: empty `grounded`, `rg` and `xg` for a bus;
`tm_set` 1, `tm_fix` true, and zero `rw`, `xsc`, `noloadloss` and `cmag` for a
transformer. The `vm_nom` of a constant-power load without one `v_nom` is 1, PMD's
own default, and has no effect.

Pass `kron_reduce=false` to `transform_data_model` for a network with neutral
conductors. By default PMD 0.16 eliminates them, as if every bus grounded its neutral,
and it reduces the resistance and the reactance matrix separately. That is not the Kron
reduction of the complex impedance when the neutral is coupled to the phases: on the
30 km cable above, with a grounded neutral, it moves the receiving end by about 0.5 %.
To export a three-wire equivalent, apply [`kron_reduce_neutrals`](@ref) first.

A wye winding needs two or more connections in PMD, the last being its neutral.
`to_pmd` does not add the neutral to a winding whose terminal map lists only a phase.

### [Load configuration](@id dss-load-configuration)

The spec distinguishes `SINGLE_PHASE` (any two nodes) from `WYE` (4-terminal
midpoint return). 2-terminal loads are `SINGLE_PHASE`; PMD has no such
configuration, so `to_pmd` writes a `SINGLE_PHASE` load as a PMD 2-terminal
"wye" load.

A two-phase delta load (`phases=2 conn=delta`) is an open delta: it has three
conductors, with one coil between the first and second and one between the second
and third. BMOPF has no such configuration. A `DELTA` load on three terminals has
a third coil, from the last terminal back to the first. `from_dss` therefore
writes two `SINGLE_PHASE` loads, each with half of the kW and kvar:

| OpenDSS | BMOPF load | Terminals |
|---|---|---|
| `New Load.x bus1=b.1.2.3 phases=2 conn=delta` | `x` | `a`, `b` |
| | `x__coil2` | `b`, `c` |

If the deck has another enabled load `x__coil2`, the second coil becomes `x__coil2_2`.
A deck that names only two nodes leaves the third conductor on node 0, so the
second coil goes to the grounded terminal `n_ref`. A load that repeats a node is
refused. The [ledger](@ref source-field-ledger) keeps the name of the OpenDSS
load and lists a field as mapped only if both coils carry it. The voltage-threshold
records under `_meta.powerio_source_semantics` name the two BMOPF loads instead.
[`to_dss`](@ref) writes the two loads as two single-phase loads, not as one
two-phase load. `I.PROV.DSS_OPEN_DELTA_SPLIT` lists the loads that were split.

OpenDSS solves the exported deck to the same voltages and powers if every coil
voltage lies within the load's [voltage band](@ref dss-load-models). A coil to
ground or neutral does not with the default band. It sees the phase-to-neutral
voltage, 0.577 of a phase-to-phase `kV`, and OpenDSS leaves the law of the model
below `vminpu=0.95`. A model-1 coil then draws 0.34 of its rated power in
OpenDSS and all of it in BMOPF. `from_dss` keeps the law of the model and
reports such a coil with `W.PROV.DSS_COIL_OUTSIDE_VOLTAGE_BAND`. A model-2 load
is a constant impedance at every voltage and is not affected.

Two-phase delta generators and PVSystems are not split. They import with two
entries on three terminals, which [`solve_pf`](@ref) refuses, and raise
`E.PROV.DSS_OPEN_DELTA_UNSUPPORTED`.

### [Load models](@id dss-load-models)

`from_dss` maps each OpenDSS load model number to a BMOPF load law. Here ``v`` is
the voltage across the load coil in per unit of the load's `kV`: the
phase-to-neutral value for a two- or three-phase wye load, and `kV` itself for a
delta or a single-phase load.

| OpenDSS `model` | Law | BMOPF `load.model` | Ledger |
|---|---|---|---|
| 1 | constant P and Q | `constant_power` | not listed: PowerIO reports no `model` field for the default |
| 2 | P and Q follow ``v^2`` | `constant_impedance` | mapped |
| 3 | constant P, Q follows ``v^2`` | `exponential`, exponents 0 and 2 | mapped |
| 4 | P follows ``v`` to the power `CVRwatts`, Q to the power `CVRvars` | `exponential` | mapped; a `CVRcurve` is refused |
| 5 | P and Q follow ``v`` | `constant_current` | mapped |
| 6 | constant P, fixed Q | `constant_power` | mapped |
| 7 | constant P, Q of a fixed impedance, so it follows ``v^2`` | `zip`, P = (0, 0, 1) and Q = (1, 0, 0) as (Z, I, P) fractions | mapped |
| 8 | ZIP with the `ZIPV` fractions | `zip` | mapped when the cutoff voltage in `ZIPV` is 0, otherwise unmapped and blocking |

The [ledger](@ref source-field-ledger) lists a load under `model` only if the
imported record has the law of its model number. PowerIO 0.12.7 emits model 7 as
constant power; `from_dss` replaces that with the ZIP law and records the repair
in `_meta.powerio_intake_repairs`.

The table holds within these limits:

- **Voltage band.** OpenDSS leaves most of these laws outside `vminpu` to
  `vmaxpu`. Between `vlowpu` and `vminpu` it interpolates the current, from that
  of a constant impedance to that of the law. The imported load keeps the law. The thresholds are
  kept as a [behavior contract](@ref source-field-ledger), except for a load of
  model 2, 6 or 7 whose deck does not state them. OpenDSS then uses 0.95 and
  1.05, and the import has no record of it. Below `vlowpu` (0.5 by default)
  every model is a constant impedance, even if the deck sets `vminpu` lower.
  [`profile_solution`](@ref) lists the loads that a solution puts outside their band
  (`I.SOL.DSS_LOAD_OUTSIDE_BAND`). OpenDSS gives these loads another power, so its
  voltages differ from those of BMOPF.
- **ZIPV cutoff.** OpenDSS disconnects a model-8 load when its voltage is between
  `vlowpu` (0.5 by default) and the cutoff. The imported load stays connected.
  The ledger reports every positive cutoff, whether or not the load reaches it.
- **Load shapes.** One `daily`, `yearly` or `duty` shape becomes a `time_series` on
  `p_nom` and `q_nom`. If these properties name different shapes, none is
  imported. The series is attached even to a load with `status=fixed`, for which
  OpenDSS ignores the shape. The ledger blocks in both cases. OpenDSS keeps the reactive power of models 6 and 7 fixed
  under a shape, so for those loads `from_dss` keeps the series on `p_nom` only
  and records the repair. A shape with `useactual=yes` is not imported as a
  series: its peak becomes `p_nom` and `q_nom`, as in an OpenDSS snapshot.
- **LoadMult.** The import ignores `Set LoadMult`.

Each model is compared with OpenDSS at source voltages of 0.97 and 1.07 per unit,
on wye, delta, phase-to-neutral and phase-to-phase loads. The coil voltages are
then below 0.97 and above 1.03 per unit. Node voltages agree within 0.01 V or
2e-4 relative, and the P and Q of each load within 6e-4 relative.
For models 1, 3, 6 and 7 the P and Q under a daily shape are compared as well,
within the same tolerance. [`to_dss`](@ref) writes the imported model-7 load as `model=8` with a zero
cutoff, and OpenDSS solves that deck to the same voltages and powers.

### Transformer impedance bases

PMD and OpenDSS give per-winding resistance `rw` (%) and pair-wise leakage
`xsc`/`xhl/xlt/xht` (%). OpenDSS states both on winding 1's kVA, with each
winding's own kV² for that winding's base. BMOPF stores ohms on each winding's
own voltage base. The formulas below are for hand-built cases and for checking
an import. [`from_dss`](@ref) receives ohms from PowerIO and, where the export
loses information, converts from the source percentages itself: it recovers
the center-tap leg arms and restores the resistances of `n_winding`, `delta_wye`
and `wye_delta` units on winding 1's power base. PowerIO refers them to the
winding's own kVA, which differs if the ratings do: for `kvas=[500 400]` its
wye-side share of a delta-wye unit is 1.25 times too large. OpenDSS uses winding 1
for every winding, connection and winding order. When the windings have different kVA ratings, data from an IEC
test report, which refers each pair's impedance to that pair's own reference
power, must be rescaled by `S₁/S_pair` before entry.

**`single_phase`** (2-winding, Γ-model):

```
Z_base,from = v_nom_from² / s_rating
Z_base,to   = v_nom_to²   / s_rating
r_series_from = rw₁ · Z_base,from
r_series_to   = rw₂ · Z_base,to
x_series_from + N² · x_series_to = xhl · Z_base,from     # only the sum is fixed
```

The short-circuit test fixes only the **series sum** `Z_from + N²·Z_to`; how
the leakage splits between the windings is a convention, not a measurement.
PowerIO's BMOPF export, and therefore `from_dss`, puts the **entire** `xhl` on
the from winding: the 50 kVA 11 kV / 240 V unit in
`test/data/pf_comparison/pf_1ph_xfmr.dss` imports with
`x_series_from = 96.8 Ω` and `x_series_to = 0`. An even split
(`xhl/2` on each side) describes the same device at nominal tap. When comparing
a hand conversion against an import, compare the from-referred sum, not the
split (see the [transformer test-data tutorial](tutorial_transformer_tests.md)).
The split is not observable at the terminals of a `single_phase`,
`wye_delta` or `delta_wye` unit at any tap: the tapped winding's share scales
as tap², but the leakage referred to the untapped side,
`x_series_to + x_series_from / N0²`, does not change, and the core shunt sits
at the terminals rather than between the two leakages
([transformer models](transformer_models.md)). The split matters for
`center_tap` and `n_winding` leakage stars and for per-coil loss reporting.

**`center_tap`** (coupled-coil 3-winding — star-network leakage conversion required):

OpenDSS specifies three pair-wise leakage values `XHL`, `XLT`, `XHT` (%).
These are **not** split evenly — they must be converted via the star (Steinmetz)
network formula before storing. PowerIO's BMOPF export already carries the star
values, so [`from_dss`](@ref) delivers them directly; the formulas below are for
hand-built nets:

```
x_series_from = (XHL + XHT − XLT) / 2  ×  Z_base,from / 100
x_series_to   = (XHL + XLT − XHT) / 2  ×  Z_base,to   / 100
```

The second leg (winding 3) has its own arm, stored in `x_series_to_2`:

```
x_series_to_2 = (XHT + XLT − XHL) / 2  ×  Z_base,to   / 100
```

[`from_dss`](@ref) computes all three arms from the source windings. When
`XHT ≠ XHL`, PowerIO exports the unit as an `n_winding` record, which cannot
dot winding 3 at the center tap; `from_dss` turns it back into a `center_tap`.
[`to_dss`](@ref) writes winding 3's `%r`, `XHT` and `XLT` from the leg-2 arm.

For the common symmetric case `XHT = XHL` (both legs same leakage to HV),
this simplifies to `x_series_from = (XHL − XLT/2) × Z_base,from / 100`
and `x_series_to = (XLT/2) × Z_base,to / 100`.

!!! warning
    Using `XHL/2` for both sides (copying a 2-winding even split) gives each
    LV arm the value `XHL/2` instead of `XLT/2`, so the leg-to-leg leakage, and
    with it the spread of the leg voltages under unbalanced load, is wrong. The
    size of the resulting leg-voltage error depends on the case and is not
    quantified here.

Resistance maps directly per winding:

```
r_series_from = rw₁ · Z_base,from      # wdg1 (HV)
r_series_to   = rw₂ · Z_base,to        # wdg2 (leg 1)
r_series_to_2 = rw₃ · Z_base,to        # wdg3 (leg 2); omit when rw₃ = rw₂
```

Note: `v_nom_to` is the **per-leg** voltage (e.g. 120 V), not the full
secondary span (240 V).

**`wye_delta` / `delta_wye`** (2-winding, leakage on each winding):

These use the same per-winding field set as `single_phase` — separate
`r/x_series_from` and `r/x_series_to` — matching the OpenDSS / PMD `eng2math`
reference loss network. The series impedance enters the OPF as a voltage drop
on the winding currents behind the ideal Yd/Dy transform; neither winding is
assumed ideal.

```
Z_base,from = v_nom_from² / s_rating
Z_base,to   = v_nom_to²   / s_rating
r_series_from = rw₁ · Z_base,from
r_series_to   = rw₂ · Z_base,to
```

with the leakage split subject to the same convention freedom as above. An
import does not arrive split per winding: PowerIO emits one lumped total that
is already referred to the **wye** winding's base, and `migrate` places it on
the wye side with the delta side zero. See
[Transformer impedance on ingest](#Transformer-impedance-on-ingest) for the
worked numbers. PMD's star conversion (`_sc2br_impedance`) instead lumps the
entire `xhl` on the winding-1 branch. BMOPFTools accepts any of these; the
physics (the series sum, and the exact tap² referral of the tapped winding's
share) is convention-independent.

**No-load branch.** OpenDSS places the exciting (no-load) branch across
**winding 2** — verified against its `Yprim` — on winding 2's coil voltage
`V_stamp`: the to-winding voltage for `single_phase`, the per-leg LV voltage for
`center_tap`, the full line-to-line `v_nom_to` for a delta winding 2
(`wye_delta`), and the line-to-neutral `v_nom_to/√3` for a wye winding 2
(`delta_wye`). The magnetizing branch is inductive, so the susceptance is
**negative**:

```
g =  (%noloadloss / 100) · s_rating / V_stamp²    (S, bank total)
b = -(%imag       / 100) · s_rating / V_stamp²    (S, bank total)
```

How that branch is stored depends on where the case came from:

- **Imported with `from_dss`.** The core branch arrives as an explicit
  `no_load_shunt` and is materialized as an ordinary `shunt` named
  `powerio_core_<subtype>_<id>` on winding 2's bus and terminals. The owning
  transformer, the shunt id and the per-coil source values are recorded in
  `_meta["explicit_transformer_core_shunts"]`, and the transformer itself
  carries no `g_no_load`/`b_no_load`. A transformer with no core branch gets
  `g_no_load = 0.0` and `b_no_load = 0.0` written explicitly.
- **Hand-built.** Either give `no_load_shunt = {winding, g, b}` with per-coil
  values, or the legacy `g_no_load`/`b_no_load` fields, whose bank-total or
  per-coil meaning depends on the subtype. Both forms on one transformer are
  rejected. See
  [Magnetizing-shunt placement](@ref Magnetising-shunt-placement).

### `to_pmd` transformer specifics

- **Nominal voltages**: PMD's `vm_nom` follows OpenDSS `kv`, as `v_nom_from` and
  `v_nom_to` do: line-to-line for a three-phase winding, wye or delta, and the coil
  voltage for a single coil. The export writes them unchanged, without a √3 for a
  wye winding. The exception is a `single_phase` unit with two coils, whose
  `vm_nom` is √(2/3) of the rating on both sides. The ratio is the same, and PMD's
  per-coil impedance base then agrees with the nameplate.
- **Vector group**: a `delta_wye` unit is written with its wye phases listed one
  place on and `polarity = [1, -1]`, as PMD's OpenDSS reader writes it. In PMD the
  wye side then lags by 30° for positive sequence, as in BMOPF. Other units keep
  their terminal order and `polarity = [1, 1]`.
- **Return of a wye side**: PMD takes the last connection of a wye winding as its return.
  `to_pmd` therefore lists the neutral last, wherever the terminal map has it. A map without a
  neutral means that the coils return to earth, except that a `single_phase` map of two
  terminals is one coil between them. The export adds the earth
  return: the neutral of the bus if that is at 0 V, and else a grounded `n_ref`, which gets
  [a terminal number](@ref to-pmd-terminals) like any other. An `n_winding` wye winding is treated the same way.
- **Evidence**: PMD 0.16 solves the export of an 11 kV/415 V delta-wye unit with
  unbalanced loads to the voltages of OpenDSS, for each load model, within 0.01 V
  or 2e-4 relative, whichever is larger. Dividing the wye `vm_nom` by √3, or
  leaving out the vector group, fails the same comparison. Wye-delta and
  `single_phase` units with one, two and three coils agree with
  [`solve_pf`](@ref) within the same tolerance. Units without a neutral terminal on one or
  both sides, or with the neutral first, agree with OpenDSS within it.
- **Core branch**: `noloadloss = g_no_load / Y_base` and `cmag = -b_no_load / Y_base`,
  with `Y_base` the rating over the square of the voltage of one coil of winding 2. An
  inductive branch has a negative `b_no_load` and a positive `cmag`. A capacitive one has a
  negative `cmag`, which PMD accepts. Core loss is not part of `cmag`.
- **Core branch as a shunt**: in three cases the branch becomes a PMD shunt across the
  excited coils, and `noloadloss` and `cmag` are 0. PMD 0.16 loses the branch of a unit
  without series impedance. It puts that of a regulator at the to side, where BMOPF has it at the from
  side. And without `s_rating` or `v_nom_to` there is no base. The shunt is the
  same circuit, since the branch is at the terminals of the unit in both models. A
  `no_load_shunt` and the separate `shunt` of an imported unit are exported as shunts too.
- **Neutral grounding**: a nonzero `r/x_neutral_*` (OpenDSS `rneut`/`xneut`) is
  written as a shunt `<id>_neutral_from` or `<id>_neutral_to` at the winding's neutral
  terminal, and an explicit zero as a grounded terminal. The `rg` and `xg` of a PMD
  bus are not used for it: PMD 0.16 turns nonzero values into a shunt without a
  `status`, on which building the optimization model stops with a `KeyError`.
- **Fixed tap**: a `tap ≠ 1` exports as PMD `tm_set = [fill(tap, n_ph), fill(1, n_ph)]`
  with `tm_fix = true` — the same `N_eff = (v_nom_from/v_nom_to)·tap`
  convention, so a fixed off-nominal tap round-trips exactly. A regulator
  `tap_ratio` is dropped **with a warning**.
- **Power base**: `to_pmd(net; sbase=...)` sets `settings.sbase_default`
  (default 1 MVA).

### [Units with more than two windings](@id to-pmd-windings)

A PMD transformer lists any number of windings, and PMD builds the same circuit as BMOPF
and OpenDSS: a resistance per winding, a leakage reactance for every pair, and the core
branch at winding 2. `to_pmd` writes `n_winding` units in this form, and `center_tap`
units as three single-coil windings. For a unit with rating ``S`` and ``n`` coils per
winding, where ``V_w`` is the coil voltage of winding ``w``:

| PMD field | Value |
|---|---|
| `vm_nom[w]` | ``\sqrt{n}\,V_w`` for a wye winding, ``V_w`` for a delta winding |
| `sm_nom[w]` | ``S`` for every winding: a base, not a limit |
| `rw[w]` | resistance of a coil, per unit of ``n V_w^2 / S`` |
| `xsc` | reactance of the pairs (1,2), (1,3), …, (2,3), …, per unit of ``n V_1^2 / S`` |
| `noloadloss`, `cmag` | conductance and negative susceptance of a coil of winding 2, per unit of ``S / (n t^2 V_2^2)`` for a tap ``t`` of that winding |
| `tm_set[w]` | the fixed `tap` of a `center_tap` unit on winding 1, or the `tap_ratio` of an `n_winding` winding |

PMD lists the neutral of a wye coil last, and its delta coil ``k`` runs from terminal
``k`` to ``k + 1``. The export reaches the other orientations through the order of
`connections` and the sign of `polarity`:

- the second half-winding of a `center_tap` unit, which runs from the center to its
  terminal, is written from its terminal to the center with the opposite polarity. PMD's
  own OpenDSS reader keeps the order of the deck, which is right only after
  Kron reduction;
- a delta winding with `delta_roll = -1` is written in the order 3, 1, 2 with the
  opposite polarity;
- if winding 3 would get the polarity −1, the signs of all windings are reversed,
  which changes no voltage or current. PMD 0.16 takes −1 there as the mark of a
  center-tapped unit. It then walks along the lines behind the unit, and does not stop if
  they form a cycle.

`to_pmd` leaves out a unit in these cases, with a warning that gives the reason:

- it has no positive `s_rating` or nominal voltage, or incomplete couplings;
- a wye winding has no neutral terminal, and its bus has an `n_ref` that is not grounded;
- an `n_winding` unit has a tap range, a tap of the whole unit, or a neutral impedance.
  The solvers of this package refuse these too;
- a combination of its windings has no leakage reactance, although others have. PMD 0.16
  inverts the matrix of these reactances, and then gives wrong voltages or stops with an
  error. A unit without any reactance is exported.

**Evidence.** The 15 decks of `test/data/pf_comparison` with such units are part of the
comparison with OpenDSS [above](@ref to-pmd-terminals). Further decks cover each
position of a delta winding, both values of `delta_roll`, taps, a zero and a negative arm of the
leakage star, core branches and an internal neutral impedance. Exchanging two
reactances, reversing one half-winding, or listing a delta winding in its natural order
fails the same comparison.

## [OpenDSS export (`to_dss`)](@id to-dss-export)

[`to_dss`](@ref) is the inverse of [`from_dss`](@ref): it serializes a BMOPF data
model to BMOPF JSON (via [`write_bmopf`](@ref)) and hands it to PowerIO's DSS
writer, which emits OpenDSS text.

```
BMOPF data model ──write_bmopf──► BMOPF JSON ──PowerIO.jl──► OpenDSS .dss text
```

`to_dss(net)` returns the generated text and PowerIO's fidelity-loss warnings;
`to_dss(net, path)` writes the text to `path` (creating parent directories) and
returns the warnings. A `name` keyword overrides the circuit name without
mutating the input dict.

A line that carries inline total matrices has no per-length linecode to hand to
the writer. Before export, on a copy of the case, each such line is given a
synthetic linecode `_inline_<id>` holding its totals and `length = 1.0`, which
is numerically exact because OpenDSS lines are per-length × length. The emitted
deck therefore contains linecodes that the source case did not name.

Merged polyphase sources are re-expanded by the writer as needed.

### [Node numbers](@id to-dss-nodes)

An OpenDSS node is a number. `to_dss` gives each terminal one number, which every
element on the bus uses:

| Terminal | Node |
|---|---|
| Phase a, b, c | `.1`, `.2`, `.3` |
| Neutral of the bus | `.4` |
| Perfectly grounded terminal, including `n_ref` | `.0` |
| Any other label that is a number, such as the `5` of a winding midpoint | that number |

A load on phase c of a bus `[c, n]` is thus written as `bus1=e.3.4`, and a bus `[b, c]`
has nodes `.2` and `.3`. The neutral is an ordinary node unless it is perfectly
grounded; otherwise it reaches ground through its grounding element, for example
`Reactor bus1=lv.4 bus2=lv.0`.

The neutral is the one that the case declares, or the naming convention gives. The
labels `a`, `1`, `r`, `u` and `L1` name phase a, and likewise for b and c. Three phases
that a source lists under other names are a, b and c in that order, and the names keep
that meaning in the whole case. A phase that still has no number takes the one of the
conductor that lines, closed switches and regulators join it to.

A terminal that none of this numbers gets a free node, so that no two conductors of a
bus are joined, and `W.EXPORT.DSS_NODE_ASSIGNED` lists it with the reason:

- `phase_not_shown`: for example the legs `x1` and `x2` of a split-phase service, since
  a transformer does not show which phase they are. The node is the lowest free one of
  1, 2 and 3, and the same on every bus with that label;
- `earth_conductor`: a protective-earth conductor, which has no usual node;
- `node_taken`: a second neutral, or a second name for the same phase on one bus.

OpenDSS takes the last node of a wye element as its neutral, where BMOPF goes by the
role. `to_dss` therefore moves the neutral to the end of the terminal map of loads,
generators, inverters, capacitors and three-phase wye windings. The phase powers keep
their phases.

A `Vsource` gets its [nominal voltage](@ref source-nominal-voltage), declared or
inferred, as `basekv` and the set-point as `pu` of it. `mvasc3` and `mvasc1` are
given for that `basekv`, so the source impedance in ohms is the same. A source that
shares its set-point with a source of another nominal gets the set-point as
`basekv` with `pu=1`: the voltage is the same, and the nominal is not in the deck.

### [Rated voltage of a regulator](@id to-dss-regulator-voltage)

An OpenDSS transformer winding has a rated voltage, `kv`. A
[`single_phase_autotransformer`](spec/transformers/single_phase_autotransformer.md) or
[`open_delta_regulator`](spec/transformers/open_delta_regulator.md) has none, because its
equations do not use one. `to_dss` writes the nominal voltage of the conductors that the
coil spans: the voltage to neutral for a coil from a phase to the neutral or earth, and the
voltage between the two phases otherwise. It is the nominal that [`augment_case`](@ref)
takes the voltage bounds from, traced from the [nominal of the
sources](@ref source-nominal-voltage) through the transformer ratings. It can differ from
the `kv` of an imported deck by the rounding of that rating, such as 2.4018 kV for 2.4 kV.
The impedances in ohms are the same.

The rating matters although the impedances do not depend on it: OpenDSS adds a small
admittance to earth to each winding (`ppm_antifloat`) in proportion to `kva`/`kv`², and
PowerIO takes the `kv` of a single-phase generator or inverter across the winding from it.

Where the case does not determine the voltage, `to_dss` does not choose one. It refuses
with `W.EXPORT.DSS_VOLTAGE_UNDETERMINED`, also with `allow_unverified_ratings=true`, and
gives the reason for each unit:

- `conflicting_levels`: the sources and the transformer ratings give the conductors
  different voltages;
- `floating_service`: a coil to the neutral or earth on a service that nothing refers to
  earth, such as one phase of an unearthed delta;
- `unsupported_connection`: the terminal maps do not say what the coil spans;
- `shared_bus_band`: two units on one bus need different voltages to neutral, or between
  phases, and PowerIO reads one of each per bus;
- a reason for which `augment_case` [writes no voltage bounds](augmentation_reference.md#Nominal-voltage-of-each-conductor).

A regulator that no source feeds (`no_supply`) is at 0 V whatever its rating. It is
exported, with the same Finding as a warning.

### [Neutral of a source bus](@id to-dss-source-neutral)

The solvers hold the neutral of a voltage-source bus at 0 V, whether or not the bus lists it
in `perfectly_grounded_terminals`. OpenDSS has no such rule. `to_dss` therefore writes that
neutral as node 0, so the deck of a case is the same with and without the entry. The network
that you pass is not changed. [`from_dss`](@ref) reads the neutral back as the perfectly
grounded terminal `n_ref`.

- The rule covers the neutral that the bus declares, and every other terminal of the bus whose
  label is a neutral in `terminal_conventions`.
- A shunt from that neutral to earth has no voltage across it, in the solvers and in the deck.
  `W.DOM.SHUNT_ON_GROUNDED` reports it. To give the source an earthing impedance, put the
  source on a bus of its own, as `from_dss` does for the source impedance.
- The neutral of a bus without a source stays a conductor, node 4.

There is no Finding for this, because the deck states what the solvers assume.

### [Straight-through conductor of a regulator](@id to-dss-regulator-link)

The two sides of a regulator share a bushing. The solvers hold its two terminals at one
voltage: the second terminal of the two maps of a `single_phase_autotransformer`, and the
phase common to both units of an `open_delta_regulator` (see
[Bond and terminal currents](spec/transformers/single_phase_autotransformer.md#Bond-and-terminal-currents)).
An OpenDSS transformer has isolated windings. Without that conductor, an output side with no
other path to earth keeps the right voltage across its load and gets wrong voltages to
earth.

`to_dss` writes the conductor as a line `link_<id>` of 0.1 mΩ. Its voltage drop is 50 mV at
500 A, where the solvers have none. A name that the case uses already gets a number. No
line is added

- between two perfectly grounded terminals, the neutral of a source bus included, where it would only carry part of the earth
  current;
- where another regulator already joins the same conductors, as in a wye bank;
- where a closed switch, or a line of at most 1.5 mΩ (the impedance of a closed switch in
  OpenDSS), joins the two terminals directly. A line of more is shorted by the bond in the
  solvers, so the link is written beside it.

[`from_dss`](@ref) reads the link as an ordinary line, and the unit as a transformer with
isolated windings. That case has the same voltages, and a second export adds no second link.

Where the terminal maps do not define the conductor, for example a coil given as
`[neutral, phase]`, which the solvers refuse, the deck is written without it and
`W.EXPORT.DSS_LINK_OMITTED` names the unit.

### Rating-preservation guard

By default, export re-imports the generated DSS and compares declared bounds and
ratings under **identity component and terminal correspondence**, resolving
linecode current ratings to each line. Terminals correspond through the
[node numbers](@ref to-dss-nodes) that the export wrote, so a case with other labels than
`a`, `b`, `c` and `n` can pass. The voltage limits of a bus are compared by terminal or
pair of phases, so the order in which the bus lists its terminals does not matter. A shunt without admittance, such as the core of a
transformer without no-load data, is not in the deck and is not compared.

Changed identities, added equivalent branches, missing bounds, changed ratings, dynamic controls/time series, DC
networks, or an unsuccessful re-import produce an `indeterminate` admission
Finding (`W.EXPORT.DSS_RATING_UNVERIFIED`) and an `ArgumentError`. The file-writing
overload refuses before creating directories or overwriting the destination.
This is a conservative declaration check; passing it certifies neither electrical
equivalence nor OPF feasibility or objectives.

For an independent **power-flow verification** deck, explicitly opt in:

```julia
findings = Finding[]
text, warnings = to_dss(net; allow_unverified_ratings=true, findings)
to_dss(net, "verification/Master.dss"; allow_unverified_ratings=true)
write_bmopf(net, "authoritative.bmopf.json")  # OPF and Tellegen input
```

Opt-in retains the warning and structured evidence in `findings`: status,
checked domain, source/target declaration changes, unassessed dimensions,
PowerIO version, and the upstream issue link. The input dict is unchanged.

[powerio#762](https://github.com/eigenergy/powerio/issues/762) records the concrete
missing-rating → **600 A** defect on a source-equivalent branch in PowerIO 0.11.9
and earlier. PowerIO 0.11.10 keeps an absent OpenDSS ampacity absent, so
unrated source-equivalent branches now return unrated. The guard still refuses
these exports by default: the synthesized ideal-source and shunt-equivalent lines
change component correspondence, and an explicit zero-A limit returns unrated
because OpenDSS reads `normamps=0` as no limit.
Power-flow agreement cannot certify these constraints. Keep **BMOPF JSON as the
authoritative model for OPF and Tellegen**, and do not strip every 600 A limit or
substitute zero: both may be real active constraints.

The 36 feature fixtures retain exact structural change inventories,
effective-line and shunt primitive checks, source +R/−R and tiny-impedance equivalent checks, grounding checks, physical feeder
rating checks, and an independent OpenDSS voltage comparison with unchanged node
names. The original open-delta fixture's
independent solve does not converge and remains an explicitly recorded skip.

### Conversion failures with source evidence

`from_dss` wraps a `PowerIO.PowerIOError` raised during parsing or BMOPF
emission in [`DSSConversionError`](@ref). The absolute input path and stage
are attached to the wrapper. The original exception remains available unchanged
as `err.cause`, and reader diagnostics captured before emission are retained
separately from its failure diagnostics.

```julia
using BMOPFTools, JSON3

findings = Finding[]
path = joinpath(pkgdir(BMOPFTools), "test", "data", "line_geometry",
                "unresolved_geometry.dss")
try
    from_dss(path; findings)
catch err
    err isa DSSConversionError || rethrow()
    @show err.source_path err.stage err.cause.code
    println(JSON3.write(dss_conversion_error_to_dict(err)))
end
```

Catch `DSSConversionError`, not `PowerIO.PowerIOError`, around `from_dss`, and
inspect `err.cause.code`. Direct PowerIO calls keep their upstream exception
type.
Missing files and unrelated package/audit errors propagate unchanged.

[`dss_conversion_error_to_dict`](@ref) provides JSON-safe copies of
`source_path`, `stage`, `reader_diagnostics`, and `upstream_error`.
Diagnostic codes, severities, details, targets, spans and related records are
preserved. Absent targets/spans stay absent; a component named only in a message
is not promoted to structured identity. The serializer includes no foreign
module handle, backtrace, partial network or scientific-contract status.

On a wrapped failure the optional `findings` vector receives the available
diagnostic classes once for that call, preserving prior entries. Their detail
includes `source_path`, `conversion_stage`, and `diagnostic_details` with
`reader`/`failure` origins. Grouping can put multiple upstream observations
in one Finding; the raw per-stage arrays remain intact in the serialized error.
No Finding is fabricated if neither stage supplies diagnostic records. Catch
the wrapper to inspect the failure code even in that case.

Successful conversions retain their existing warning/Findings views and
message-attribution conventions. Unresolved geometry still rejects the entire
conversion.

## Known limitations

**Geometry-defined OpenDSS lines:** PowerIO resolves supported geometry
into line-specific effective impedance snapshots. The synthetic overhead fixture
is checked against all entries of independent OpenDSS R/X/C matrices, including
equivalent meter/kilometer lengths and both IR and BMOPF serialization. Follow
`net["line"][id]["linecode"]` to find the effective matrix; an authored `LineCode`
name need not survive as an active electrical record.

A missing geometry or conductor still rejects canonical BMOPF conversion with
`BUILD.DIST.ELECTRICAL_INCOMPLETE`; `from_dss` preserves that code in
`DSSConversionError.cause`. It never fills unresolved lines with default sequence
impedances.

An effective electrical snapshot is not an editable `WireData`/`LineGeometry`
model. Retain the source DSS or PowerIO module for those definitions.
BMOPFTools can compile its own `wire_data`/`line_geometry` representation;
that separate capability does not imply that intake populates it.

Other known limitations of the OpenDSS round trip:

- **Transformer fidelity (from `from_dss`).** The BMOPF export carries fixed taps, center-tap
  leakage, delta-wye leakage, neutral grounding, and the validated `n_winding`
  cases directly. BMOPFTools normalizes no-load shunts to its OPF convention.
- **Grounding reactors.** A neutral-grounding reactor such as
  `New Reactor.grnd bus1=X.4 bus2=X.0` imports as a `shunt` on the bus neutral,
  with or without an explicit `phases=1`, on the supported PowerIO versions.
  Without `bus2` it imports as the same shunt if it is given by `R` and `X`; see
  [Elements that are not imported](@ref dropped-elements).
- **Ground references remain distinct from neutral conductors.** `from_dss`
  maps a materialized OpenDSS node-0 reference to `n_ref` using its grounded
  declaration. It does not merge that reference with conductor neutral `n`.
  See [The earth terminal](@ref earth-terminal).
- **Wye-wye three-phase transformers** have no spec type. PowerIO decomposes
  each into three `single_phase` units, one per phase (for example `t1_1` on
  `["a", "n_ref"]`), and reports `EMIT.BMOPF.TRANSFORMER_WYE_WYE_DECOMPOSED`.
- **RegControl / tap controllers:** PowerIO retains the written static taps
  and reports ignored voltage regulation; it does not reproduce the control loop.
  Pairable single-phase regulator legs marked by `RegControl` can be emitted as
  one `open_delta_regulator`. The writer regression checks that `from_dss`
  restores its connection and both taps from the 0.1.0 `extras` representation.
  This recognition does not establish general `AutoTrans`/`RegControl` support.
  `to_pmd` writes the regulator subtypes as plain two-winding transformers at
  nominal ratio and warns that a non-unit `tap_ratio` is dropped. See [conventions](conventions.md)
  and the [OPF reference](opf.md) for the numerical models and their domains.

### DSS intake compatibility

The minimum supported PowerIO version is 0.12.6. PowerIO carries static
DSS model-4 CVR exponents in its typed voltage model and emits them directly.
`from_dss` verifies aligned finite exponents instead of restoring defaults from
missing legacy extras. Explicit zero and negative exponents are preserved;
unsupported time-varying `CVRcurve` remains rejected.

Multi-winding `%R` conversion using winding 1's power base, also for a two-winding
delta-wye or wye-delta unit with unequal ratings, remains an intake repair, recorded in `_meta.powerio_intake_repairs`. Ordinary BMOPF JSON
intake is unchanged. Typed load voltage thresholds are retained separately in
`_meta.powerio_source_semantics`, with their typed-model origin distinguished
from legacy source extras. Each typed observation also retains the complete
`typed_voltage_model`, including the low-voltage transition and exponents.
They are behavior-domain observations, not bus
operating bounds. PowerIO's `EMIT.BMOPF.VALUE_SUBSTITUTED` diagnostics remain
visible: the nominal BMOPF load law does not reproduce bounded-law transitions,
current limits or dropout outside its supported domain.

DSS sources now include explicit series impedances and internal EMF buses.
Keep those branches when solving an imported case. Extra buses and branches,
linecode identities/provenance and canonical DSS source-equivalent circuits can
change dictionary structure across a round trip; compare physical bus voltages
with explicit correspondence and inspect conversion diagnostics.

`to_dss` also emits explicit model-4/CVR parameters and first-winding-base
multi-winding `%R` edits, preventing the repaired laws from disappearing again
on export. Exponential exponents must be uniform across the phases of one DSS
load; unsupported per-phase exponents are rejected. The PMD exporter is unchanged.
