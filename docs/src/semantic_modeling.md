# [Object identity & semantic projection](@id object-identity)

This page explains why the BMOPF data model keeps named assets (a capacitor,
a transformer, an IBR) instead of the generic encodings other tools reduce
them to, and what that choice means for validation, the fix recipes and
network reduction. It is for readers deciding how to represent a device, and
for anyone wondering why a finding asks them to convert one object into
another.

## The label test

BMOPFTools models a network as a set of objects that pass one test:

> **Could two engineers, shown the thing in the real world, agree on its label?**

A capacitor bank, a generator, a transformer, an IBR (inverter-based resource)
and a shunt reactor are real assets with stable identities. The data model
aims to carry those objects, not whichever encoding a particular solver found
convenient. The same rule applies at ingest (ingestion is a
[semantic projection](conversion.md#ingest-philosophy), not a transcode). We
state it here as a model-wide principle because it governs the validation
findings and the [fix recipes](@ref fix) as much as `from_dss`.

The goal hierarchy is the same one stated for ingest:

> **Semantic faithfulness + data-quality leverage  >  encoding fidelity.**

Some data-quality checks need the asset: is this DER inverter-interfaced, is
this a capacitor or a reactor, does this branch change voltage level? They
cannot be run on a model that has dissolved the asset into a generic
admittance, a negative load or a per-unit line. Reconstructing the named
object makes those checks possible, and it is what makes the benchmark data
model more than a re-encoding of the source
([ref. 2](references.md#refs), [ref. 14](references.md#refs)).

## Why tools abuse representation

Most representational collisions are encoding conveniences of a particular
solver, frozen into the data, rather than modeling errors:

- **Admittance solvers forbid exact zero.** A `Ybus`/Newton tool inverts
  impedance, so a zero-impedance branch is singular. Practitioners insert a
  tiny placeholder, and missing data ends up encoded the same way. The IVR
  formulation here treats impedance as a coefficient, so exact zero is
  well-posed, and the placeholder becomes the problem (the next section traces
  this through to the solver numerics).
- **Backward-forward sweep wants negative loads.** Embedding a DER as a negative
  `PQ` load lets an unmodified distribution load-flow handle generation
  ([ref. 5](references.md#refs)), at the cost of erasing that it is a
  generator or IBR with its own bounds and controls
  ([ref. 28](references.md#refs)).
- **`Ybus` embeds a constant-impedance load as a shunt.** A constant-`Z` load is
  `Sⱼ/|Vⱼ|²` on the bus admittance diagonal ([ref. 26](references.md#refs)); once
  there it is indistinguishable from a real shunt or capacitor.
- **Per-unit "eliminates" the transformer.** Textbooks choose voltage bases on the
  turns ratio so the ideal transformer disappears and only a series impedance
  remains: a line. This is sound for a balanced single-line study and wrong
  for a four-wire model, where the transformer is a galvanic boundary carrying
  the vector group, the grounding and the voltage-level change
  ([ref. 16](references.md#refs), [ref. 17](references.md#refs)).
- **Coordinate transforms discard conductor identity.** Symmetrical components and
  Kron reduction are projections that throw away the per-conductor, per-terminal
  data a four-wire model and a non-expert data collector actually need
  ([ref. 10](references.md#refs), [ref. 17](references.md#refs)); see the
  [buses & terminals primer](terminals_primer.md).

The IEC Common Information Model takes the opposite, asset-first approach,
with explicit objects, terminals and connectivity nodes as the unit of
exchange ([ref. 23](references.md#refs), [ref. 27](references.md#refs)). It is
the closest external precedent for what this data model reconstructs.

## [From representation to data artifacts to weak numerics](@id From-representation-to-data-artefacts-to-weak-numerics)

Representational limits do not stop at mislabeling an asset. They also change
its parameter values, and the changed values can then degrade the
optimization solver. The chain is:

> encoding limit → data artifact → ill-conditioned nonlinear program.

The clearest case is missing data. An admittance-based power-flow tool
inverts impedance, so it cannot accept an exactly zero series impedance. When
a transformer's leakage is unknown or physically negligible, the value is
therefore not recorded as absent; it is written as a small placeholder that
keeps the solver's `Y = Z⁻¹` finite. "This parameter is missing" has become
"this parameter is small but present", and nothing in the file then
distinguishes a genuine tiny leakage from "unknown". The artifact comes from
the source representation, not from the network.

Carried into a nonlinear program, the value the source tool was forced to
write is a poor one for the optimizer. In the current-voltage (IVR)
formulation the series impedance is a coefficient in the winding voltage-drop
equation `V_fr − N·V_to = R·I − X·jI`, not an inverted admittance. A tiny `Z`
leaves the series current almost unconstrained by that equation. That is a
near-flat direction, which can ill-condition the Jacobian and the reduced
Hessian and force inertia corrections in the solver. Exact zero instead
reduces to the well-posed ideal-transformer constraint `V_fr = N·V_to`
([ref. 3](references.md#refs), [ref. 19](references.md#refs),
[ref. 20](references.md#refs)). The size of the effect on convergence has not
been measured across the test cases here; the argument is about the structure
of the equations.

The remedy follows from the object-identity rule: let the canonical model say
what the source tool could not. Represent missing or negligible impedance as
exactly zero (well-posed here), and have the data-quality layer detect the
placeholder and offer to replace it (`W.DOM.XFMR_LOW_IMPEDANCE` and the
`apply_snap_transformer_impedance` fix; the near-zero-impedance line to
`switch` fix).

## [The line-impedance fidelity ladder](@id impedance-ladder)

The object-identity principle also applies within one asset. A line's
electrical behavior can be recorded at three fidelity levels, and they are not
interchangeable: each higher level expresses, and lets you verify, more than
the ones below:

1. **Geometry** (`wire_data` + `line_geometry`): the physical construction,
   meaning which conductor, of what material, at which coordinates, over what
   earth. The asset as an engineer would describe it.
2. **Per-length matrices** (`linecode` + `length`): the series and shunt
   matrices the geometry compiles to at one frequency, shared across every
   line of that type and scaled by length.
3. **Total matrices** (inline `R_series_`/`X_series_` on the line): the
   impedance of one specific section, fixed; nothing is shared and nothing
   scales.

BMOPFTools accepts all three and prefers them in that order, because each
supports different checks:

- **Geometry can be checked directly against physical construction.** Given
  geometry, "is this physically realizable?" is a set of forward checks on
  the construction data: the GMR is within the radius, conductors do not
  overlap, and cable layers nest (`E.DOM.WIRE_GMR_EXCEEDS_RADIUS`,
  `E.DOM.GEOM_CONDUCTOR_OVERLAP`, `E.DOM.WIRE_CABLE_LAYERS`). Given only a
  matrix, the same question is the inverse Carson problem: recover a geometry
  that could have produced it, of which there may be none or many.
  Per-length and total matrices therefore support only weaker checks, such as
  reciprocity and passivity (`E.PROV.NONRECIPROCAL`, `W.PROV.NONPASSIVE`) and
  the per-meter plausibility check `W.DOM.LINE_IMPLIED_PER_LENGTH`.
- **A matrix holds at one frequency; geometry does not.** Compiled matrices
  are valid only at the frequency they were computed for, which is why
  `line_geometry.frequency` is required and stamped into every linecode's
  `derivation`. The same `wire_data`/`line_geometry` recompiles at 50 or
  60 Hz, and it retains the physical description that a frequency-dependent
  (harmonic) impedance method would need (per-frequency skin effect and earth
  return). The present `compile_linecode` engine is fundamental-frequency
  (constant-`r_ac` modified Carson, with a warning above the critical skin
  frequency). A harmonic-capable model is future work, and only the geometry
  can be re-derived at harmonics.
- **Geometry is a better feature for learning problems.** Physical parameters
  (spacings, GMRs, heights, soil resistivity) are low-dimensional, bounded and
  interpretable. The impedance matrix is their nonlinear, over-parameterized
  image, whose entries must jointly satisfy Carson to be meaningful.
  Estimation, sensitivity and identifiability are naturally posed on the
  geometry, not on the 16 correlated entries of a 4×4 matrix.
- **Provenance stays checkable.** A geometry-compiled linecode keeps a
  `line_geometry` back-reference, so the analysis layer can re-derive and
  cross-check it (`W.PROV.GEOMETRY_MISMATCH`) and catch a hand-edited or stale
  matrix. A bare matrix has no such reference.

The lower levels remain first-class where they are needed: a finite-element
or measured impedance for one specific section (inline totals), or an
imported linecode whose geometry was never recorded (`source="import"`). When
the construction data exists, recording it as geometry, with the matrices as
a derived, provenance-linked artifact, keeps the case checkable, recompilable
at other frequencies, and usable for estimation. See the [line-geometry workflow](tutorial_line_geometry.md) and the
[impedance conventions](conventions.md#Lines,-linecodes-and-matrices).

## Catalog of representational collisions

Each row is a place where one real asset is commonly encoded as another. The data
model projects back onto the canonical object; where a detector exists it emits a
finding (see the [finding-code reference](findings.md)), and some collisions also
have an opt-in [fix-recipe](@ref fix) conversion.

| Encoded as | Real asset | Why it happens | Detector / fix |
|---|---|---|---|
| generic `shunt` (G≈0, +B) | **capacitor** bank | `Ybus` shunt embedding; OpenDSS `Capacitor` lowered to admittance | `I.PROV.SHUNT_LIKELY_CAPACITOR` + `apply_shunt_to_capacitor` conversion |
| generic `shunt` (G≈0, −B) | **reactor** | same admittance embedding | `I.PROV.SHUNT_LIKELY_REACTOR` |
| constant-impedance `load` | load **model**, or a shunt | `Sⱼ/\|V\|²` on the `Ybus` diagonal | kept as a load model (ZIP); not silently a shunt |
| negative `load` | **generator** / IBR | negative-`PQ` sweep convention | `I.DOM.NEGATIVE_LOAD` |
| `generator` that only absorbs | **load** | sign / object-class mix-up | `I.DOM.NEGATIVE_GENERATION` |
| `generator` at LV | **IBR** (DER) | no IBR object in source tool | `I.DOM.GEN_LIKELY_IBR` |
| `line` between voltage levels | **transformer** | per-unit elision of the ideal transformer | `W.PROV.LINE_BRIDGES_VOLTAGE_LEVELS` |
| near-zero-`Z` `line` | **switch** | admittance-solver placeholder | `apply_low_impedance_to_switch` fix |
| tiny placeholder leakage | exact-zero / real `%Z` | admittance solver forbids zero | `W.DOM.XFMR_LOW_IMPEDANCE` + `apply_snap_transformer_impedance` |
| 3 × single-phase `voltage_source` | one polyphase **source** | OpenDSS `Circuit` + per-phase `VSource` | imported as one source; its phase arrangement is classified by `W.PROV.SOURCE_*` |
| grounding `shunt` (tiny Z) | a **perfect ground** | impedance placeholder for a bonded neutral | `apply_perfect_grounding` fix |

Two rules, the same ones that govern ingest, keep these projections
reviewable: every inference is reported as a finding with a confidence tag
(never a silent assumption), and every applied change is recorded in the
transformation manifest. A heuristic that guesses wrong is therefore
diagnosable, and the conversion is reproducible.

## [Derived reductions are compile targets, not the model of record](@id derived-reductions)

The rule that governs ingest (keep the named object, do not dissolve it into
a solver-convenient encoding) also governs what happens downstream when you
simplify a case for speed. Collapsing closed switches, pruning dangling stubs
and [merging series lines](@ref tutorial-simplify) all trade information for
fewer variables. That trade is worth making at solve time, but the reduced
network is a derived artifact, not the canonical case:

- **It is one-way and lossy.** A merged corridor no longer carries its
  intermediate bus or its per-segment impedance, and a pruned stub no longer
  exists at all. You cannot reconstruct them, and you cannot later attach
  anything (a grounding electrode, a load, a tap) at a bus the reduction
  deleted. A model that has to support both "add a ground here later" and
  "solve this fast" cannot let the fast form overwrite the full one.
- **The loss is not tracked in the spec.** Reductions are recorded in the
  package-level `_simplification_log` and `_merged_from` keys, a convention
  that is not part of the versioned data-model schema (see
  [Versioning & the data model](dev/versioning.md)). A tool that receives a
  reduced case therefore has no schema-level signal that it was reduced, which
  is the wrong property for a benchmark-exchange format.

The practical rule mirrors the ingest rule: the exchanged, canonical case
keeps the fuller representation, and simplification is applied as a compile
step before optimization (as [`fix_case`](@ref) does), never baked into the
file you hand to someone else. Where a reduction would change physics rather
than only the variable count (a grounded pass-through bus, a stub that is
really a shunt to earth), the [simplification passes](@ref tutorial-simplify)
refuse or flag it in the simplification log (`GROUNDED_BUS`, `SHUNT_DROPPED`)
instead of proceeding silently. A future schema revision may carry the dense
compiled form alongside the full model rather than in place of it; until then,
keep the source.

## References

See the [Bibliography](references.md#refs). The central citations for
this page are [ref. 14](references.md#refs) (data-quality challenges in existing
distribution datasets — the catalog of real abuses), [ref. 2](references.md#refs)
(maintaining semantics in the benchmark data model), [ref. 16](references.md#refs)
and [ref. 17](references.md#refs) (why the transformer and the conductor-level
model cannot be dissolved), and [ref. 23](references.md#refs)/[ref. 27](references.md#refs)
(the CIM asset-first precedent), with [ref. 26](references.md#refs) (constant-`Z`
load ≡ shunt admittance) and [ref. 28](references.md#refs) (inverter-based
resources as a distinct asset class) grounding specific rows.
