# Scenario-augmentation PR series: plan and specifications

Status: planning note (temporary; delete when the series merges).
Date: 2026-12-09. Baseline: `origin/main` at a80eb21c4.
Issues covered: parent #135; children #414, #415, #416, #417, #418;
optional side issue #263. Related but out of scope: #119 (declared supply
voltage), #76 (in-service snapshots), #125 (compatibility simplification),
#407 (voltage-target objectives).

---

## 1. What exists today

| Piece | Where | Relevance |
|---|---|---|
| `augment_case`, `fix_case` | `src/augmentation/augment.jl`, `fix.jl` | Deep copy plus a `TransformationManifest`, with independent passes switched by `apply_*` flags. This is the pattern to follow. |
| `CaseScenario`, `materialize_scenario`, `run_case_sweep` | `src/augmentation/scenarios.jl` | Operating-point scaling, applied to the base case each time (never compounded), and a sweep runner with case hashes. The natural place to plug scenario edits in. |
| `TransformEntry` / `TransformationManifest` | `src/augmentation/manifest.jl` | Records field-level changes only. It has no slot for exclusions, selections, seeds or new objects. |
| Load laws | `ext/BMOPFOpfExt/load.jl` | `model ∈ {constant_power, constant_impedance, constant_current, zip, exponential}`; `alpha_{z,i,p}`, `beta_{z,i,p}`, `gamma_{p,q}`, per-subload `v_nom`. The runtime law is anchored on the coil voltage. |
| Delta coils | `src/io/load_geometry.jl::_delta_load_coils` | Takes 2 or 3 phase-role terminals. Pairs are `(t1,t2),(t2,t3),(t3,t1)`, with `p_nom`/`q_nom` indexed by pair. |
| Source setpoint | `ext/BMOPFOpfExt/source.jl` | `v_magnitude`, `v_angle` per `terminal_map` entry; reference/neutral entries are fixed at 0. |
| Shunt | `ext/BMOPFOpfExt/shunt.jl` | `G_k_j` / `B_k_j` indexed by `terminal_map`, in SI siemens. |
| Ideal grounding | `bus["perfectly_grounded_terminals"]`; `fix_case` pass 7 | Promotes existing low-R shunts to ideal ground; it does not place new grounding. |
| Load-voltage-base contract | `check_load_voltage_base_consistency`, contract `load_voltage_base_consistency` (PSK-000004) | The post-edit check for any recipe that sets or derives `v_nom`. |
| Placement philosophy | `der_placement.jl` header | Placement there is "never random". Any seeded rule we add must be opt-in and fully recorded. |

Applicable PSK identities (from `../multi-graph-book/knowledge/psk.toml`; link to
them, do not restate them): PSK-000002 (neutral/ground/earth/reference are distinct),
PSK-000004 (load nominal voltage must match its connection coordinate),
PSK-000007 (terminal equivalence ≠ decision equivalence), PSK-000011 (import/solve
success ≠ reference completeness), PSK-000012 (terminal ordering is an explicit
permutation).

## 2. Prioritization

Score = modeler interest (how often a study needs it, and how hard it is to do
correctly by hand) against implementation risk.

| Rank by interest | Issue | Why modelers care | Risk |
|---|---|---|---|
| 1 | #416 voltage-dependent load laws | CVR, hosting capacity, voltage-sensitivity and load-margin studies all depend on the load law, and getting the reference voltage wrong is the most common silent error (PSK-000004). | Low to medium |
| 2 | #414 single-phase service scenarios | LV realism. Phase allocation drives unbalance, neutral current and hosting capacity; Monte Carlo phase allocation is standard practice (Navarro-Espinosa & Ochoa 2016). | High |
| 3 | #417 neutral-grounding scenarios | Four-wire OPF results depend on grounding (MEN/TN-C-S vs TT); this is a live research topic (Claeys et al. 2022). | Medium |
| 4 | #415 delta-load scenarios | MV/industrial loads, and a check on how much the neutral matters. | Medium |
| 5 | #418 source-voltage setpoints | Substation OLTC sweeps and CVR baselines. Trivial for users, but a useful first consumer of the shared machinery. | Low |

Implementation order differs from interest. #418 goes first because it is the
smallest consumer that exercises the shared foundation end to end. #416 follows
immediately because it carries the most value. #415 reuses #416's reference
resolution. #417 and #414 come last because they change topology and grounding.

## 3. PR series

```
main
 └─ PR A  scenario-edit foundation + #418 source setpoints     closes #418
     ├─ PR B  load-law edits + coefficient presets             closes #416
     │   └─ PR C  delta-load edits (sequence-matched)          closes #415
     ├─ PR E  neutral-grounding edits                          closes #417
     │   └─ PR F  single-phase service edits                   closes #414, #135
     └─ (PR D  #263 transformer-grounding extraction: independent, off main, optional)
```

Stacking rationale: B, E and F each need only A, but C needs B's
reference resolver, and F's neutral/grounding tests reuse E's grounding edit. PR D
is a representation-preserving normalization (one purpose of its own), so it does
not sit on the stack. E handles transformer-internal grounding by rejecting
`:replace` with a reason that points at D.

Each PR follows AGENTS.md. Each one:

- links its behavior to PSK IDs;
- adds Finding codes to `docs/src/findings.md` and regenerates the registry;
- updates `knowledge/executable.toml` and regenerates the export;
- carries positive, negative, boundary and serialization tests;
- takes expected values from closed forms or OpenDSS, not from the implementation's own output;
- takes tolerances from `test/tolerances.jl`;
- updates `knowledge/validation_matrix.toml` when it adds a new evidence kind;
- updates `docs/src/augmentation.md`, plus a tutorial section in PR B and PR F.

---

## 4. PR A — scenario-edit foundation + #418 source-voltage setpoints

### 4.1 Foundation (the shared requirements of #135)

New file `src/augmentation/scenario_edits.jl`.

```julia
abstract type ScenarioEdit end

apply_scenario(net, edits::AbstractVector{<:ScenarioEdit}; name="scenario")
    -> (net′, manifest::TransformationManifest)
preview_scenario(net, edits) -> ScenarioPreview   # no copy, no mutation
```

- **Copy semantics.** One `deepcopy` per call. Edits apply in the declared order, each
  to the result of the one before. The input is never mutated, and this is tested
  with `_case_hash` before and after.
- **Preview.** `ScenarioPreview` lists, for every edit, the selected IDs, planned
  `TransformEntry` values, new objects, and exclusions with reasons. `apply_scenario`
  runs the same planning code and then commits, so preview and apply cannot diverge.
  A test checks that preview entries equal manifest entries.
- **Selection.** Each edit takes either explicit `ids` or a `rule` plus its
  parameters. The two error policies:
  - An explicit selection of an ineligible object throws `ArgumentError`, matching
    the `GeneratorRecipe` convention.
  - A rule-based candidate that is ineligible is recorded as an exclusion with a
    stable reason code. It does not throw.
- **Seeded rules.** Seeded rules must not use `Random`: its default stream may change
  between Julia versions, and CI runs 1.13 while local runs use 1.12 (see memory). Use a
  version-stable deterministic draw instead: `u(seed, id) = SHA-256("$seed|$edit|$id")`
  mapped to [0,1). Record the seed, the canonical candidate ordering, and every draw.
  This needs no new dependency and is identical across Julia versions.
- **Manifest extension.** *(Done in PR A.)* `TransformationManifest` gains
  `edit_findings::Vector{Finding}` (exclusions are `I.SCENARIO.EXCLUDED` Findings
  with structured evidence), with an outer constructor that keeps the existing
  5-argument call sites. `objects_added` / `objects_removed` are deferred to PR E,
  the first edit that creates objects.
- **Repeat semantics, defined per edit:**
  - `:target` (set to a value) is idempotent.
  - `:scale` (multiply) is computed from a baseline. The baseline is the value in
    the case's `scenario_provenance` block if one exists, otherwise the current
    value. This stops a "+5 %" scenario from compounding when it is applied twice
    or applied to an already edited case. `compound=true` opts out explicitly.
  - Edits that add objects use ownership tags, so re-application replaces the edit's
    own object instead of adding a duplicate.
- **`scenario_provenance` block.** *(Resolved in PR A.)* Lives at
  `net["extras"]["scenario_provenance"]`, keyed by `"<family>/<id>/<field>"`, holding
  the baseline value and the edit that first touched it. `extras` is the schema's
  free-form case-level object (precedent: `extras.kron_reduction`), so no schema
  change is needed and the block round-trips through `write_bmopf`/`parse_bmopf`.
- **Sweep integration.** Add `CaseScenario(…; edits=ScenarioEdit[])`.
  `materialize_scenario` applies the edits after scaling, and `run_case_sweep` can
  then cross source-voltage × load-law × allocation scenarios. The
  existing hash and log machinery covers this unchanged.
- **Findings.** A new `SCENARIO` family in `docs/src/findings.md`:
  - `I.SCENARIO.EXCLUDED`: a rule candidate was skipped. Evidence:
    `reason`, `component`.
  - `W.SCENARIO.SOURCE_REFERENCE_CHANGED`: see 4.2.
  - Later PRs add their own codes. Tests match codes, never message text.

### 4.2 #418 `SourceVoltageEdit`

```julia
SourceVoltageEdit(; source_ids, mode=:scale, factor=nothing,
                    v_magnitude=nothing, terminals=:phases, compound=false)
```

- **Semantics.** `mode=:scale` multiplies the baseline `v_magnitude[k]` for every
  phase-role terminal `k` of each selected source. Terminal roles come from the
  terminal-convention resolver, not from label spelling. Entries whose baseline is 0
  (neutral or reference) are untouched. `v_angle` is never touched. `mode=:target`
  sets `v_magnitude` to the supplied per-terminal vector, in volts, with the
  same reference as the source's own `v_magnitude`: the terminal-to-reference
  potential, as `source.jl` reads it. This is the OpenDSS `Vsource.pu` convenience,
  except that it is relative to the authored baseline and not to `basekv`.
  The docs state this difference.
- **Validation.** `factor` must be finite and > 0. Target vectors must have
  length equal to `terminal_map` length, be finite, be ≥ 0, and keep 0 at every
  reference terminal. Unknown or duplicate IDs throw. A time-series source setpoint
  (if present) is rejected in this slice.
- **Separation.** Edit only `v_magnitude`, with nothing recomputed from it. A test
  asserts that every other field of the case (bus `v_declared` and bounds,
  transformer ratings, load `v_nom`, per-unit bases) is byte-identical after the
  edit.
- **Multiple sources.** If two sources share an AC island and only some are edited,
  emit `W.SCENARIO.SOURCE_REFERENCE_CHANGED` with the island's source IDs. Do not
  touch the others.
- **Witness tests**, all from closed forms on a stiff source and a single load:
  - Constant-impedance load: P scales by factor².
  - Constant-current load: P scales by factor.
  - Constant-power load: unchanged.
  - Unbalanced per-phase targets give the per-phase P = |V_k|²·G.
  - The same solve with `per_unit=true` and `false` gives SI-equal results.
  - Repeat: applying scale 1.05 twice gives 1.05, not 1.1025 (and 1.1025 with
    `compound=true`).
  - Round trip: JSON write and parse of the edited case and its manifest.
- **Literature context (docs only):**
  - ANSI C84.1 service-voltage ranges A and B.
  - EN 50160 (±10 % of nominal).
  - Substation voltage setpoint as the CVR control knob (Wang & Wang 2014).
  - OpenDSS `Vsource` `pu`/`basekv` semantics.

PSK links: PSK-000002 (a source's reference terminal is not an earth
path, so zero entries stay fixed).

---

## 5. PR B — #416 `LoadLawEdit` plus coefficient presets

### 5.1 Law definitions, matching the runtime exactly

For sub-load k with coil voltage magnitude V (WYE: phase-to-neutral, or phase-to-earth
where the bus has no neutral; DELTA: pair; SINGLE_PHASE: its terminal pair) and
reference V₀ = `v_nom[k]`:

- ZIP: P = P₀[α_Z (V/V₀)² + α_I (V/V₀) + α_P], and Q likewise with β.
- Exponential: P = P₀ (V/V₀)^{γ_P}, Q = Q₀ (V/V₀)^{γ_Q}.
- Constant Z, I and P are ZIP with (1,0,0), (0,1,0) and (0,0,1).

Sources: IEEE Task Force 1993 and 1995; Arif et al. 2018. These are the
formulas in `ext/BMOPFOpfExt/load.jl` (W = V²).

### 5.2 API

```julia
LoadLawEdit(; load_ids, law, alpha=nothing, beta=nothing, gamma_p=nothing,
              gamma_q=nothing, preset=nothing, reference=:existing,
              v_ref=nothing, reanchor=:reject)
```

- **Coefficients.** Accepted as a 3-tuple (same for every sub-load) or a vector of
  3-tuples (one per sub-load).
  - Require finite values and α_Z+α_I+α_P = 1 within `TOL_ZIP_SUM`, a named
    constant in `test/tolerances.jl` justified by coefficient rounding in the
    published tables. Then P(V₀) = P₀ holds by construction. Individual coefficients
    may be negative: measured ZIP coefficients often are (Bokhari et al. 2014).
  - Exponents must be finite. Negative exponents are allowed; a warning finding
    notes that they are outside the usual published ranges.
  - Nothing is defaulted: a missing family for `law=:zip` throws.
- **Reference resolution (`reference`)**, recorded per sub-load with a
  provenance tag:
  1. `:explicit`: the `v_ref` the caller supplied.
  2. `:existing`: the load's existing finite positive `v_nom`.
  3. `:connection_nominal`: derived from the source-propagated bus voltage base
     through the same code path as `check_load_voltage_base_consistency`. WYE uses
     phase-to-neutral; DELTA uses |V_i − V_j| under the declared nominal phasors,
     and only for a resolved 3-phase sequence with a known rotation.
     Anything else is unresolved, and the load is rejected or excluded. There is
     never a blanket √3.
- **Re-anchoring an existing voltage-dependent law.** With `reanchor=:reject` (the
  default), changing the law on a load whose current model is not constant-power, or
  whose resolved V₀ differs from its existing `v_nom`, throws.
  `reanchor=:preserve_reference_power` evaluates the old law at the new V₀ and sets
  P₀_new = P_old(V₀_new), and likewise Q. That keeps the
  power at the reference voltage, and only there. The manifest note says so.
- **Field reconciliation.** Write `model`, the new coefficient family and `v_nom`.
  Coefficient fields that the new model makes obsolete (for example `gamma_*` when
  switching to `zip`) are deleted, each with an audit entry whose `new_value` is
  `nothing`.
- **Time series.** A load with a power profile is rejected in this slice (Finding
  `E.SCENARIO.LOAD_PROFILE_UNSUPPORTED`). A later extension can compose the
  law multiplicatively with P₀(t).
- **Post-check.** Run `check_load_voltage_base_consistency` on the edited loads and
  put the results in `findings_after`. A PSK-000004 mismatch blocks with an error
  unless the caller passes `allow_base_mismatch=true`.

### 5.3 Presets and aggregation (most of the value to modelers)

*(Status: `mix_zip` landed in PR B. Presets landed in a follow-up PR from the
primary PDF of Bokhari et al. (Tables VI and VII), cross-checked against
Table V. PNNL-19596 is still unavailable (404). The IEEE Task Force paper has
no static coefficient tables, and Arif et al.'s Table I is a secondary copy,
so neither was used for values.)*

- `load_law_preset(name) -> (law, coefficients, citation)`, backed by a data file
  `data/load_law_presets.toml`.
  - Each entry records the source, table or page, load class, and whether the values
    are measured or assumed.
  - Initial sources:
    - PNNL-19596 (Schneider et al. 2010): appliance and class ZIP tables used in
      the CVR literature.
    - Bokhari et al. 2014: measured residential, commercial and industrial ZIP.
    - IEEE Task Force 1995: typical static exponent ranges.
  - **The numbers are transcribed from the PDFs during the PR and reviewed; none are
    written from memory.** A test checks that every entry sums to 1 and that every
    citation resolves in `docs/src/references.md`.
- `mix_zip(components::Vector{Pair{preset_or_coeffs, share}})` combines classes with
  power shares w_i = P₀,i / ΣP₀. ZIP is closed under this aggregation:
  α_mix = Σ w_i α_i exactly, because each term is linear in P₀,i at a common V₀.
  The exponential law is **not** closed under aggregation, so a mix of exponentials
  is rejected with that stated reason.
- Documented OpenDSS caveat for oracle cross-checks: OpenDSS load models revert to
  constant impedance below `Vminpu` (default 0.95). The BMOPF law has no such
  switch, so OpenDSS comparisons set `Vminpu` below the tested range. ZIPV
  (`model=8`) is the counterpart to BMOPF's ZIP.

### 5.4 Tests

- **Closed form.** A single load on a stiff source at V/V₀ ∈ {0.9, 1.0, 1.1}, via a
  source setpoint edit from PR A. Check P and Q separately with nonuniform
  coefficients, against hand-evaluated polynomials and powers.
- **OpenDSS oracle.** A 3-load LV deck with `model=8` ZIPV and `model=1/2/5`, with
  `Vminpu` lowered. The deck goes under `test/data/scenario_edits/`, not
  `pf_comparison/`.
- **Connection types.** WYE, DELTA, SINGLE_PHASE, plus per-subload `v_nom`.
- **Negative cases.** Coefficients that do not sum to 1, NaN values, a missing
  family, an unresolved reference, a profile load, an unknown ID, and an
  exponential mix.
- **Repeat.** Applying the same law twice is idempotent. Re-anchoring twice gives
  the same result as once.
- **Equivalence and round trip.** SI and per-unit solves agree; JSON round trip.

PSK links: PSK-000004. Contract metadata: add a `load_law_scenario_reference`
contract (scope: the reference-resolution domain above) to `knowledge/executable.toml`.

---

## 6. PR C — #415 `DeltaLoadEdit`

### 6.1 The physics that sets the contract

A delta load carries no zero-sequence line current. A 3-wire delta's line currents
sum to zero (Kersting, ch. 8–9; Fortescue). So no allocation reproduces an
unbalanced wye load's line currents: the neutral current disappears. What can be
preserved, exactly, at the nominal balanced reference V_a, V_b = a²V_a, V_c = aV_a:

- the positive- and negative-sequence line currents, and
- the total complex power. The zero-sequence current I₀ contributes
  Σ V_k·conj(I₀) = conj(I₀)·Σ V_k = 0 under balanced voltages.

### 6.2 Allocation options (`allocation`)

1. **`:sequence_match` (the default).** From the wye reference currents
   I_k = conj(S_k / V_k), remove the zero sequence (I′_k = I_k − I₀) and take
   minimum-norm delta currents with zero circulating component:
   I_ab = (I′_a − I′_b)/3, and cyclically. Then S_ab = V_ab·conj(I_ab).
   Properties, each checked by its own test: ΣS_pair = ΣS_k exactly; the
   positive and negative sequence line currents equal the wye case's; the neutral
   current is 0. For a balanced wye load this reduces to equal allocation.
   Pairs can come out with negative P under strong unbalance. That is allowed and
   reported as `W.SCENARIO.DELTA_PAIR_NEGATIVE_POWER`, not repaired.
2. **`:equal`.** S_pair = S_tot / 3. This preserves only the total.
3. **`:weights`.** Explicit pair weights summing to 1.

### 6.3 Contract

- **Supported sources (first slice).** A 3-phase WYE load with 3 phase-role
  terminals (with or without a neutral) on a bus whose nominal phase sequence is
  resolved. Explicit `pairs` must name phase-role terminals; a neutral can never
  become a delta phase (role check, PSK-000012 ordering checked as an explicit
  permutation). 1- and 2-phase loads are rejected in this slice.
- **Pair `v_nom`.** |V_i − V_j| at the declared nominal phasors, computed through
  PR B's resolver. An ABC versus ACB rotation changes which pair is which, so it is
  resolved and never assumed.
- **Laws.** Constant-power is the default. A voltage-dependent source law requires
  `law_policy=:carry_coefficients` (same dimensionless coefficients, now anchored on
  the pair voltage; the manifest records that this changes the physical response)
  or a following `LoadLawEdit`. Otherwise the load is rejected. Connection
  changes and law changes are separate manifest entries.
- **Rejected:** profiles, conductor-indexed limit arrays without a defined
  pair mapping, and ambiguous references.

### 6.4 Tests

- **Balanced.** Wye versus equal-allocation delta on a stiff source: identical line
  currents and identical total P/Q, from the closed form.
- **Unbalanced.** `:sequence_match` line currents equal Fortescue-filtered wye
  currents, computed independently. Total S matches at the reference. The neutral
  current is 0 after the edit, nonzero before.
- **OpenDSS oracle.** A `conn=delta` load at `kV = V_LL` with the allocated pair
  powers, using the deck from PR B.
- **Negative and boundary cases.** Permuted labels, ACB rotation, a neutral
  supplied as a pair terminal, a 2-phase load, a profile, an untouched
  unselected load, and a JSON round trip.

PSK links: PSK-000004, PSK-000007, PSK-000012.

---

## 7. PR E — #417 `GroundingEdit`

### 7.1 API

```julia
GroundingEdit(; points=nothing, rule=nothing, impedance, policy=:add,
                id_prefix="gnd_", seed=nothing, assumptions=String[])
```

- **`points`.** An explicit list of `(bus, terminal)`. The terminal must resolve to
  the **neutral role** under the case's terminal conventions; label spelling alone
  never qualifies it (PSK-000002). A bus must be galvanically connected to a
  source.
- **`rule`** (reproducible placement templates; each candidate set is
  inspectable through `preview_scenario`):
  - `:customer_points`: every bus hosting a load (an MEN/TN-C-S-style study
    template).
  - `:every_nth_customer`: every n-th load bus in feeder DFS order from the source.
  - `:feeder_ends`: leaf buses.
  - `:transformer_secondary`: the LV neutral of each distribution transformer (a
    TT-style study template).

  These are **study templates** that cite IEC 60364-1 (TN-C-S, TT and IT earthing
  systems) and AS/NZS 3000 (MEN). They are recorded as assumptions, not as
  compliance claims.
- **`impedance`.** A finite complex Z in Ω with Re Z ≥ 0 and Z ≠ 0, so that Y = 1/Z.
  The only alternative is the explicit symbol `:ideal`, which appends the terminal
  to `perfectly_grounded_terminals`. There is no implicit conversion from small Z to
  ideal, and no fallback "large admittance" (both rules come from #263).
- **Representation.** A new scalar shunt with `terminal_map=[n]`,
  `G_1_1=real(1/Z)`, `B_1_1=imag(1/Z)`, and an ownership tag
  `"scenario_owner" => {"edit"=>"grounding", "bus", "terminal"}`.
  New IDs are collision-checked and deterministic: `id_prefix*bus*"_"*terminal`,
  suffixed if taken.
- **Policies:**
  - `:add` preserves every authored earth path. Parallel paths are legitimate, and
    equal impedances do not imply a duplicate.
  - `:replace` replaces only single-terminal neutral-to-earth shunts at the point,
    and records each removed shunt. It rejects multi-terminal shunts and
    transformer-internal grounding at that bus, with reason
    `internal_transformer_grounding` (see #263 / PR D).
  - `:skip_if_grounded` excludes a point that already has any earth path.
  - Re-applying the same edit replaces the edit's own owned shunts and never adds
    parallel copies.
- **Out of scope:** removing grounding (it can make an island reference-less,
  PSK-000011, and needs its own design); soil, electrode, touch-voltage and
  protection modeling.

### 7.2 Tests

- **Prescribed-phasor witness.** At a nonzero neutral voltage V_n, the shunt
  current is I = Y·V_n and S = V_n·conj(Y V_n). This is independent of any solve.
- **Solved unbalanced LV feeder,** checked by conservation laws:
  - the transformer neutral current equals Σ phase currents − Σ earth currents;
  - the far-end neutral voltage magnitude drops monotonically as MEN points are
    added (MEN → TT ordering).
- **OpenDSS oracle.** The same feeder with `Reactor`/`R` neutral-to-earth
  elements at the chosen points (deck under `test/data/scenario_edits/`).
- **Edge cases.** Existing parallel shunt, custom neutral label, a terminal that
  resolves to a phase (rejected), two islands, repeat application, `:ideal` versus
  finite, SI/per-unit equivalence, JSON round trip.
- **Literature:** Ciric, Feltrin & Ochoa 2003 (explicit neutral and ground in
  four-wire power flow); Claeys, Geth & Deconinck 2022 (four-wire OPF
  sensitivity to grounding); Kersting (neutral-to-earth voltage); IEEE Std 142.

PSK links: PSK-000002, PSK-000011. Do not claim the Kron precondition (PSK-000008)
is met merely because grounding was added; that remains the job of the reduction
contract.

---

## 8. PR F — #414 `ServicePhaseEdit` (closes #135)

### 8.1 Domain

A **service** is a line L from parent bus B_p to bus B_s such that B_s has degree 1
in the line/switch graph (a radial end service). B_s may host loads, IBRs,
generators and single-terminal neutral shunts. A non-leaf or meshed B_s, any switch
or transformer downstream, DELTA or 3-phase devices at B_s, and multi-terminal
shunts are all rejected or excluded, with reason codes. Later slices may extend this
to chains of degree-2 buses.

### 8.2 Operations

- **`:collapse`.** Turns a multi-phase service into a single-phase-plus-neutral one
  on a chosen phase.
  - **Line.** `terminal_map`s on both ends become `[φ, n]`.
  - **Linecode.** Replaced by the 2×2 **principal submatrix** of R, X and the shunt
    B over (φ, n). This is physical removal of the open conductors, which is exact
    for the conductors that remain because removed conductors carry no current.
    It is **not** a Kron reduction, which would assume the removed conductors are
    grounded (PSK-000008). The submatrix comes from a cloned linecode when another
    line still uses the original (`<lc>__svc_<φ>n`). `i_max` is sliced, and length
    and units are preserved.
  - **B_s.** `terminal_names` shrink to the retained conductors.
  - **Loads.** A WYE load becomes a single-phase load on φ with
    S = Σ S_k. Per-subload laws must be identical, otherwise the load is rejected.
    `v_nom` stays phase-to-neutral. The manifest records this as a physical change
    in phase allocation, not as an equivalence.
- **`:rephase`.** Moves an existing single-phase service from phase φ to φ′. The
  service line and its devices keep their own labels. Only the parent-side
  terminal mapping changes, so the linecode is untouched. This is the operation
  phase-allocation studies use most.
- **Assignment** (`phase_by_service`, explicit, or a `rule`):
  - `:round_robin`: a, b, c, … in DFS order from the source per feeder.
  - `:balance_greedy`: longest-processing-time heuristic. Sort services by |S|
    descending and give each to the currently least-loaded phase of its feeder
    section. It is the standard greedy baseline to the MILP phase-balancing
    formulation (Zhu, Chow & Zhang 1998).
  - `:seeded_uniform`: the SHA-based draw from PR A. This mirrors Monte Carlo
    phase allocation (Navarro-Espinosa & Ochoa 2016) and the single-phase
    customer structure of the ENWL feeders (Rigoni et al. 2016).

  Every rule records its candidate order, per-phase running totals, and choices.

### 8.3 Tests

- **Closed form (collapse).** A balanced 3-phase load collapsed to phase a on a
  stiff parent: I_a = conj(S/V_a) and the neutral current equals I_a. Losses come
  from |I|²·(R_aa + R_nn − 2R_an) for the 2×2 slice, computed by hand.
- **Permutation (PSK-000012).** Renaming and permuting terminal labels gives the same
  physical result.
- **Shared linecode.** It is cloned, and the original is byte-identical.
- **Rejections.** Non-leaf service, delta device, 3-phase IBR, multi-terminal shunt.
- **Neutral and grounding interaction.** A collapse with a PR E MEN shunt at B_s
  keeps the shunt on the neutral.
- **Determinism.** Same seed gives an identical manifest; a different seed gives a
  different one; the result is identical across Julia 1.10, 1.12 and 1.13 (run in CI).
- **OpenDSS oracle.** A rephase study deck with single-phase `Load` and `Line`
  elements on different phases.
- **Round trip and equivalence.** JSON round trip; SI/per-unit.
- **Tutorial:** "Phase-allocation Monte Carlo". `run_case_sweep` over 20 seeds,
  plotting the neutral-current and voltage-unbalance distributions.
  *(PR F: a sweep example is in the docs section; the executed tutorial with
  plots is a follow-up.)*

PSK links: PSK-000008 (why this is not Kron), PSK-000012, PSK-000007.
Merging this PR closes #135 once A to F are in.

---

## 9. PR D (optional, independent) — #263 transformer-grounding extraction

This follows the transformation contract already written in #263. In short:

- `extract_transformer_grounding(net) -> (net′, manifest)`, plus an opt-in
  `FixRecipe.apply_extract_transformer_grounding` (default `false` in this PR; the
  default flip is a separate later PR).
- Shunt Y = 1/(R + jX) on the actual neutral, with an ownership tag
  `{"type"=>"transformer","id","side","origin_fields"}`. The internal fields are
  cleared only after the shunt is materialized. Repeating the extraction is a
  no-op.
- **Equivalence evidence.**
  - Entrywise Y_before = Y_xfmr_after + Y_shunt, via `ybus_passive`. This is a
    structural identity, not output pasting.
  - A **new** OpenDSS deck with an unbalanced load, so that the neutral grounding
    current is clearly nonzero (the existing Dy fixture's current is ~0).

It becomes the "fix" that PR E's `:replace` rejection points to.

---

## 10. Cross-cutting decisions for the user

1. *(Resolved: `extras.scenario_provenance`, no schema change.)*
2. *(Resolved in PR C: `:sequence_match` is the default.)*
3. Should PR D (#263) be in this series or left for a separate transformer-track
   session?

## 11. References (add to `docs/src/references.md` as PRs land)

- IEEE Task Force on Load Representation for Dynamic Performance, "Load
  representation for dynamic performance analysis," IEEE Trans. Power Syst.
  8(2), 1993; and "Standard load models for power flow and dynamic performance
  simulation," IEEE Trans. Power Syst. 10(3), 1995.
- M. Arif, Z. Wang, et al., "Load modeling—A review," IEEE Trans. Smart Grid
  9(6), 2018.
- A. Bokhari et al., "Experimental determination of the ZIP coefficients for
  modern residential, commercial, and industrial loads," IEEE Trans. Power Del.
  29(3), 2014.
- J. V. Milanović et al., "International industry practice on power system load
  modeling," IEEE Trans. Power Syst. 28(3), 2013.
- K. P. Schneider, J. C. Fuller, F. K. Tuffner, R. Singh, "Evaluation of
  conservation voltage reduction (CVR) on a national level," PNNL-19596, 2010.
- Z. Wang, J. Wang, "Review on implementation and assessment of conservation
  voltage reduction," IEEE Trans. Power Syst. 29(3), 2014.
- W. H. Kersting, *Distribution System Modeling and Analysis*, 4th ed., CRC, 2017.
- R. M. Ciric, A. P. Feltrin, L. F. Ochoa, "Power flow in four-wire distribution
  networks—general approach," IEEE Trans. Power Syst. 18(4), 2003.
- S. Claeys, F. Geth, G. Deconinck, "Optimal power flow in four-wire distribution
  networks: Formulation and benchmarking," Electr. Power Syst. Res. 213, 2022.
- D. M. Fobes, S. Claeys, F. Geth, C. Coffrin, "PowerModelsDistribution.jl: An
  open-source framework for exploring distribution power flow formulations,"
  Electr. Power Syst. Res. 189, 2020.
- A. Navarro-Espinosa, L. F. Ochoa, "Probabilistic impact assessment of low
  carbon technologies in LV distribution systems," IEEE Trans. Power Syst.
  31(3), 2016.
- V. Rigoni, L. F. Ochoa, G. Chicco, A. Navarro-Espinosa, T. Gruber,
  "Representative residential LV feeders: A case study for the North West of
  England," IEEE Trans. Power Syst. 31(1), 2016.
- J. Zhu, M.-Y. Chow, F. Zhang, "Phase balancing using mixed-integer linear
  programming," IEEE Trans. Power Syst. 13(4), 1998.
- IEC 60364-1 (earthing system types); AS/NZS 3000 (MEN); IEEE Std 142
  (grounding); ANSI C84.1; EN 50160; OpenDSS reference manual (Vsource, Load
  models, Vminpu).

Check every citation's volume and pages against the publisher record when it is
added to `references.md`. Transcribe preset numbers only from the primary PDFs.
