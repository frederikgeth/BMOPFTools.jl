# Scientific contracts

Scientific contracts check specific relations between explicitly mapped source
and target models or inspect supplied solution evidence. Each check reports its
supported domain, status, Findings and unassessed quantities. A pass covers only
the documented checks. The [companion book](https://github.com/frederikgeth/multi-graph-book)
explains the scientific background; this page documents the executable APIs.

## Overview

Each check links to a stable `PSK-*` statement in the companion book, which owns
the scientific claim; the check is the executable test of that claim on supplied
models.

| Check | Function | Contract id | Book statement |
|---|---|---|---|
| [Parallel member-current limits](#Parallel-member-current-limits) | [`check_parallel_member_limit_preservation`](@ref) | `parallel_member_limit_preservation` | PSK-000001 |
| [Neutral, ground, and reference relations](#Neutral,-ground,-and-reference-relations) | [`check_neutral_ground_reference_preservation`](@ref) | `neutral_ground_reference_preservation` | PSK-000002 |
| [Claimed-feasible solution validity](#Claimed-feasible-solution-validity) | [`check_claimed_solution_validity`](@ref) | `claimed_solution_validity` | PSK-000003 |
| [Load connection voltage bases](#Load-connection-voltage-bases) | [`check_load_voltage_base_consistency`](@ref) | `load_voltage_base_consistency` | PSK-000004 |
| [Adjustable transformer tap domains](#Adjustable-transformer-tap-domains) | [`check_transformer_tap_domain_preservation`](@ref) | `transformer_tap_domain_preservation` | PSK-000005 |
| [Transformer winding conventions](#Transformer-winding-conventions) | [`check_transformer_winding_convention_preservation`](@ref) | `transformer_winding_convention_preservation` | PSK-000006 |
| [Decision-preservation manifests](#Decision-preservation-manifests) | [`check_decision_preservation_manifest`](@ref) | `decision_preservation_manifest_completeness` | PSK-000007 |
| [Kron boundary and recovery](#Kron-boundary-and-recovery) | [`check_kron_boundary_recovery`](@ref) | `kron_boundary_recovery_preservation` | PSK-000008 |
| [Positive-sequence collapse applicability](#Positive-sequence-collapse-applicability) | [`check_positive_sequence_collapse`](@ref) | `positive_sequence_collapse_applicability` | PSK-000009 |
| [Fixed versus state-dependent equivalents](#Fixed-versus-state-dependent-equivalents) | [`check_state_dependent_equivalent`](@ref) | `state_dependent_equivalent_provenance` | PSK-000010 |
| [Floating references and singularity](#Floating-references-and-singularity) | [`check_reference_singularity`](@ref) | `reference_singularity_validation` | PSK-000011 |
| [Terminal and conductor permutation invariance](#Terminal-and-conductor-permutation-invariance) | [`check_terminal_permutation_invariance`](@ref) | `terminal_permutation_invariance` | PSK-000012 |
| [Complete solved-network feasibility witness](#Complete-solved-network-feasibility-witness) | [`check_solved_network_feasibility`](@ref) | `solved_network_feasibility_validation` | PSK-000013 |
| [Unit/base and serialization invariance](#Unit/base-and-serialization-invariance) | [`check_unit_base_serialization_invariance`](@ref) | `unit_base_serialization_invariance` | PSK-000014 |

The contracts that read a line's series impedance (Kron boundary, positive-
sequence collapse and terminal permutation) need a well-formed primitive: the
`R_series_*` and `X_series_*` blocks must have the same dimension, on the line
or on its linecode. A block that is absent altogether is read as zero. Blocks
of different sizes return `:indeterminate`.

## Result statuses

[`ScientificContractResult`](@ref) uses four statuses:

| Status | Meaning |
|---|---|
| `:passed` | Every declared checked dimension passed within tolerance |
| `:failed` | An in-domain preservation condition was disproved |
| `:inapplicable` | The case lies outside the declared model domain |
| `:indeterminate` | Required mapped components or ratings are unavailable |

A pass is deliberately narrow. Each contract names its checked and unassessed
dimensions in the result and the executable registry. The parallel contract
checks `terminal_behavior` and `scalar_member_current_limits`; the neutral
contract checks representation relations only. Neither result licenses an
inference about a dimension it does not name as checked.

Use [`contract_result_to_dict`](@ref) for deterministic JSON-ready serialization. Finding codes and their meanings are listed in the [Finding-code reference](findings.md).

## Floating references and singularity

[`check_reference_singularity`](@ref) compares mapped connected-island
reference incidence and declared rank evidence. It rejects a
target that loses a source voltage reference or becomes rank-deficient, while
leaving physical reference assets and solver-specific rank details
unassessed.

```julia
source = Dict("reference_analysis" => Dict("islands" => [
    Dict("id" => "i1", "has_voltage_reference" => true, "dimension" => 4, "rank" => 4)]))
target = Dict("reference_analysis" => Dict("islands" => [
    Dict("id" => "i1", "has_voltage_reference" => false, "dimension" => 4, "rank" => 3)]))
result = check_reference_singularity(source, target;
    source_model_id="source", target_model_id="target")
[f.code for f in result.findings]
# ["E.CONTRACT.REFERENCE_LOSS", "E.CONTRACT.SINGULARITY_CHANGE"]
```

## Fixed versus state-dependent equivalents

[`check_state_dependent_equivalent`](@ref) checks whether a target preserves a
source equivalent's declared state parameter, non-singleton domain, calibration
state, and update-rule provenance. It rejects a base-state map
that is silently presented as reusable over a wider domain.

```julia
source = Dict("state_dependent" => Dict(
    "parameter" => "load_scale", "domain" => [0.8, 1.2],
    "base_state" => 1.0))
target = Dict("state_dependent" => Dict(
    "parameter" => "load_scale", "domain" => [1.0, 1.0],
    "base_state" => 1.0, "is_state_dependent" => false))
result = check_state_dependent_equivalent(
    source, target; source_model_id="source", target_model_id="target")
result.findings[1].code # "E.CONTRACT.STATE_UPDATE_PROVENANCE_LOSS"
```

A passing declaration does not authenticate the nonlinear update rule or prove
feasible-set, objective, or solver equivalence. Those remain unassessed.

## Positive-sequence collapse applicability

[`check_positive_sequence_collapse`](@ref) checks a three-phase series factor and scalar positive-sequence target
only when the source factors are circulant in the declared phase order and the
study explicitly closes the balanced boundary, grounding, device, decision,
and observation domains.

```julia
using BMOPFTools

fixture = joinpath(pkgdir(BMOPFTools), "test", "fixtures", "negative",
                   "positive-sequence-collapse")
source = parse_bmopf(joinpath(fixture, "source.json"))
target = parse_bmopf(joinpath(fixture, "target.json"))
result = check_positive_sequence_collapse(
    source, target; source_line_id="l3", target_line_id="l1",
    declarations=Dict(
        "balanced_boundary_data" => true,
        "sequence_compatible_grounding" => true,
        "two_terminal_closure" => true,
        "phase_symmetric_decisions" => true,
        "positive_sequence_observations" => true,
    ),
)
result.status                 # :passed
result.evidence["relation_error"]
```

The pass is a restricted positive-sequence relation, not a generic balanced
model certificate. A non-circulant factor produces
`E.CONTRACT.SEQUENCE_SYMMETRY_MISMATCH`; an unbalanced or phase-specific study
produces `E.CONTRACT.SEQUENCE_DOMAIN_MISMATCH`; missing declarations are
`W.CONTRACT.SEQUENCE_INDETERMINATE`. Neutral/earth, negative- or zero-sequence,
phase-specific limits, protection, internal-device quantities, complete
feasible sets, objectives, and solver results remain unassessed.

## Parallel member-current limits

[`check_parallel_member_limit_preservation`](@ref) checks member-current limits for scalar, fixed-linear, series-only parallel branches. It requires an explicit mapping because a reduced aggregate cannot reveal discarded member identity.

```julia
using BMOPFTools

fixture = joinpath(
    pkgdir(BMOPFTools), "test", "fixtures", "negative",
    "parallel-rating-outer-relaxation",
)
source = parse_bmopf(joinpath(fixture, "source.json"))
target = parse_bmopf(joinpath(fixture, "transformed.json"))

result = check_parallel_member_limit_preservation(
    source,
    target;
    member_ids = ["l1", "l2"],
    aggregate_id = "leq",
)

result.status                 # :failed
result.knowledge_ids          # machine-readable scientific references
result.findings[1].code       # "W.CONTRACT.PARALLEL_MEMBER_LIMIT_LOSS"
result.evidence["witness"]   # 15 V; member currents 150 A and 15 A
```

The check separates two questions. First it tests whether the target aggregate admittance preserves the summed source terminal relation. Then it compares the scalar voltage-drop region implied by every member rating with the target aggregate-rating region. In the negative fixture, a naïve 200 A aggregate is an outer relaxation; the exact scalar target rating is 110 A.

## Neutral, ground, and reference relations

[`check_neutral_ground_reference_preservation`](@ref) compares represented neutral continuity, grounding and reference relations. It requires an explicit one-to-one
bus mapping because a transformed model cannot recover discarded neutral identity
or grounding declarations by inspection.

```julia
using BMOPFTools

fixture = joinpath(
    pkgdir(BMOPFTools), "test", "fixtures", "negative",
    "neutral-ground-reference-conflation",
)
source = parse_bmopf(joinpath(fixture, "source.json"))
target = parse_bmopf(joinpath(fixture, "transformed.json"))

result = check_neutral_ground_reference_preservation(
    source,
    target;
    bus_mapping = Dict("source" => "source", "load" => "load"),
)

result.status                    # :failed
[finding.code for finding in result.findings]
# ["E.CONTRACT.NEUTRAL_CONTINUITY_MISMATCH",
#  "E.CONTRACT.GROUND_REFERENCE_RELATION_MISMATCH"]
```

The source fixture has an explicit phase/neutral feeder, a perfectly grounded
source neutral, and a finite 0.1 S grounding shunt at the load neutral. The
unsafe target removes neutral continuity and replaces the finite customer-end
grounding relation with a perfect local ground. Those changes are distinct even
though the simple two-bus graph and the label `n` remain.

The check compares explicit neutral identity, pairwise neutral continuity, and
the incidence of perfect grounds, scalar neutral-only grounding shunts, and
voltage-source references. A pass is not an electrical-equivalence certificate:
terminal equations, explicit-earth behavior, soil and electrode models,
grounding-asset identity and state, fault current, touch voltage, and protection
operation remain explicitly unassessed. Coupled multiconductor grounding models
return `:inapplicable`; missing mapped evidence returns `:indeterminate`.

The compact `recipes/neutral_ground_reference/recipe.jl` example runs this
fixture through the versioned JSON execution interface. It complements the
[grounding tutorial](tutorial_grounding.md), which develops the physical and
modeling distinction pedagogically.

## Claimed-feasible solution validity

[`check_claimed_solution_validity`](@ref) checks selected conditions in a claimed-feasible result. It treats an accepted solver termination status as a
precondition for inspecting a candidate solution, never as proof that the
returned values satisfy the study model.

```julia
using BMOPFTools
using JSON3

fixture = joinpath(
    pkgdir(BMOPFTools), "test", "fixtures", "negative",
    "claimed-feasible-invalid-solution",
)
network = parse_bmopf(joinpath(fixture, "network.json"))
solver_result = JSON3.read(
    read(joinpath(fixture, "claimed-solved-result.json"), String),
    Dict{String,Any},
)

result = check_claimed_solution_validity(network, solver_result)

result.status              # :failed
result.findings[1].code    # "E.CONTRACT.CLAIMED_FEASIBLE_SOLUTION_INVALID"
result.evidence["blocking_solution_findings"][1]["code"]
# "E.SOL.VOLT_VIOLATION"
```

The fixture result is labeled `LOCALLY_SOLVED`, but its reported 180.5 V
terminal magnitude violates the network's declared 200--260 V range. The
contract reuses [`profile_solution`](@ref), retains the underlying `E.SOL`
evidence, and rejects the tempting inference from status alone.

The contract requires numeric `vr`, `vi`, and `vm` values for every
declared bus terminal. It checks the complete result tree for non-finite values
and recomputes declared bus magnitude, sequence, and angle-difference limits.
Missing status or terminal data is `:indeterminate`; a status that does not
claim feasibility is `:inapplicable`.

A pass remains deliberately incomplete. Network-equation residuals, branch and
device limits, load-model residuals, power balance, objective optimality,
local/global guarantees, and solver derivative quality are unassessed by this
contract; [`profile_solution`](@ref) covers parts of that larger validation
problem.

## Load connection voltage bases

[`check_load_voltage_base_consistency`](@ref) checks voltage-dependent WYE and DELTA load anchors
against the nominal phase-to-neutral bus base propagated by BMOPFTools from
declared voltage sources. WYE uses that base directly; DELTA uses the
line-to-line base, `sqrt(3)` times larger.

```julia
using BMOPFTools

fixture = joinpath(
    pkgdir(BMOPFTools), "test", "fixtures", "negative",
    "load-voltage-base-mismatch",
)
network = parse_bmopf(joinpath(fixture, "wrong-base-network.json"))
result = check_load_voltage_base_consistency(network; load_ids=["delta_zip"])

result.status                                      # :failed
result.findings[1].code                            # "E.CONTRACT.LOAD_VOLTAGE_BASE_MISMATCH"
result.evidence["loads"]["delta_zip"]["ratios"] # [1 / sqrt(3)]
```

The fixture source is 230 V phase-to-neutral. Its DELTA ZIP load incorrectly
uses 230 V as `v_nom`, instead of the 398.37 V line-to-line anchor. The contract
uses the same connection-coordinate conversion and default 0.8--1.25 ratio
band as ordinary `W.LOAD.VNOM_MISMATCH` validation.

A pass is deliberately declaration-relative. It does not validate the source
or transformer values used during propagation, the terminal map, load-law
coefficients, units, solved operating voltage, network equations, or equipment
limits. Missing required evidence is `:indeterminate`; constant-power or
unsupported connection cases are `:inapplicable`.

## Adjustable transformer tap domains

[`check_transformer_tap_domain_preservation`](@ref) compares the complete continuous scalar tap decision
interval on one explicitly mapped two-winding isolating transformer. In the
BMOPFTools data model, omitting `tap_min` and `tap_max` leaves a fixed tap at
`tap` (default `1.0`); it does not retain an implicit adjustable decision.

```julia
using BMOPFTools

fixture = joinpath(
    pkgdir(BMOPFTools), "test", "fixtures", "negative",
    "transformer-tap-domain-loss",
)
source = parse_bmopf(joinpath(fixture, "source.json"))
frozen = parse_bmopf(joinpath(fixture, "transformed.json"))

result = check_transformer_tap_domain_preservation(
    source,
    frozen;
    source_subtype = "single_phase",
    source_id = "tx",
)

result.status                                  # :failed
result.findings[1].code                        # "E.CONTRACT.TRANSFORMER_TAP_DOMAIN_LOSS"
result.evidence["classification"]             # "inner_restriction"
result.evidence["source_domain"]              # [0.95, 1.05] plus start
result.evidence["target_domain"]              # singleton 1.0
```

The exact target fixture retains `[0.95, 1.05]` and passes even though its
admissible start differs from the source. This distinguishes a decision domain
from an initial guess. The check classifies narrower, wider, partially
overlapping, and disjoint target intervals and supplies a tap admitted by only
one side as its mismatch witness.

Applicability is intentionally strict: source and target must have the same
supported subtype and identical non-tap declarations. A pass establishes only
mapped base-factor identity, start admissibility, and equality of the continuous
tap interval. It does not establish pointwise transformer equations,
tap-dependent losses, discrete positions, coupling, automatic-control behavior,
network feasible-set or objective equality, the optimal tap, or solver
guarantees.

## Transformer winding conventions

[`check_transformer_winding_convention_preservation`](@ref) checks whether one
fixed-tap `single_phase`, `wye_delta`, or `delta_wye` transformer retains its
mapped winding sides, ordered terminal-to-coil incidence, positive winding
reference voltages, and fixed effective coil ratio.

```julia
using BMOPFTools

fixture = joinpath(
    pkgdir(BMOPFTools), "test", "fixtures", "negative",
    "transformer-winding-role-swap",
)
source = parse_bmopf(joinpath(fixture, "source.json"))
swapped = parse_bmopf(joinpath(fixture, "transformed.json"))

result = check_transformer_winding_convention_preservation(
    source,
    swapped;
    source_subtype = "wye_delta",
    source_id = "tx",
    target_id = "tx_equiv",
    bus_mapping = Dict("primary" => "primary", "secondary" => "secondary"),
)

result.status                      # :failed
result.findings[1].code
# "E.CONTRACT.TRANSFORMER_WINDING_INCIDENCE_MISMATCH"
result.evidence["classification"] # "winding_incidence_mismatch"
```

The negative fixture swaps only `bus_from` and `bus_to`. That operation would
be harmless for the reference arrow of a symmetric ordinary edge, but not for
a transformer record: the subtype assigns WYE and DELTA winding roles, and the
ordered terminal maps define which bus-terminal differences form each coil.
The fixture therefore attaches the same compact winding relations to the wrong
mapped buses. Its exact companion target changes only the transformer ID.

The bus mapping is mandatory because a target cannot recover source identity
after a transformation. Terminal labels are stable by default; pass
`terminal_mapping=Dict("a"=>"1", ...)` for a bijective relabeling. Adjustable
taps return `:inapplicable` and belong to the tap-domain contract. Subtype-
changing or fully reversed transformer encodings are also outside this
contract: they require a complete typed transformation, not a guessed
field swap.

A pass is narrow. Leakage, excitation-shunt placement and value, grounding,
tap domains, ratings, the complete terminal factor, controls, network feasible
sets, objectives, and solver evidence remain unassessed. In particular, this
check complements the package's `transformer_yprim` and OPF/Yprim consistency
tests; it does not replace them.

## Terminal and conductor permutation invariance

[`check_terminal_permutation_invariance`](@ref) checks a fixed linear series primitive under relabeling. It requires an explicit one-based bijection, endpoint terminal maps that
follow it, and a target matrix formed by the corresponding source row/column
permutation. Each endpoint map is first resolved against its own bus: one
distinct terminal per matrix coordinate, each declared in that bus's
`terminal_names`. A map that is missing, repeats a label or names an
undeclared terminal returns `W.CONTRACT.PERMUTATION_INDETERMINATE` on either
side, so two maps malformed in the same way cannot certify an alignment; valid
maps in the wrong order return `E.CONTRACT.TERMINAL_ORDER_MISMATCH`.

```julia
fixture = joinpath(pkgdir(BMOPFTools), "test", "fixtures", "negative",
                   "terminal-permutation")
source = parse_bmopf(joinpath(fixture, "source.json"))
target = parse_bmopf(joinpath(fixture, "target.json"))
result = check_terminal_permutation_invariance(
    source, target;
    source_line_id = "l3", target_line_id = "l3",
    permutation = [2, 3, 1],
)
result.status                 # :failed
[f.code for f in result.findings]
# ["E.CONTRACT.PERMUTATION_RELATION_MISMATCH"]
result.evidence["relation_error"]
```

The check distinguishes a terminal-order mismatch from a matrix-relation
mismatch. It is intentionally smaller than a coordinate-action theorem: a
pass does not establish asset identity, nonlinear or state-dependent factors,
limits, complete-network feasible sets, decisions, objectives, or solver
equivalence. Matching conductor counts or labels alone is not evidence of
permutation invariance.

### Seeded property suite

The contract also has a deterministic property suite at
`test/property_based_contract_tests.jl`. Its committed seed record declares a
SplitMix64 stream of 64 reciprocal, strictly diagonally dominant complex
series matrices with one through six conductors and explicit terminal
bijections. For every generated case, the exact coordinate action must pass;
adding a fixed error to one target matrix entry must fail with
`E.CONTRACT.PERMUTATION_RELATION_MISMATCH`. The failing example is then
projected to a one-conductor witness and checked again.

Run it directly with:

```sh
julia --project=test --startup-file=no --compiled-modules=no -e \
  'using Test, BMOPFTools; include("test/property_based_contract_tests.jl")'
```

The seed, generator domain, case count, minimization rule, and failure
classification are exported as the `terminal_permutation_seeded_properties`
property-suite record. These generated failures are expected contract
rejections, not newly discovered scientific counterexamples. The suite tests
implemented behavior over its declared finite sample; it does not prove the
general permutation theorem or widen the contract's applicability domain.

## Complete solved-network feasibility witness

[`check_solved_network_feasibility`](@ref) checks a supplied residual bundle for a claimed solved network. A claimed solved status must be accompanied by
finite equation, KCL, power-balance, and recovery residual norms plus a device-
limit violation count. Each residual is compared with its declared tolerance;
solver termination is recorded but never substitutes for the witness.

```julia
result = Dict("termination_status" => "OPTIMAL",
    "feasibility_validation" => Dict(
        "equation_residual_norm" => 1e-10,
        "kcl_residual_norm" => 2e-10,
        "power_balance_residual_norm" => 3e-10,
        "device_limit_violations" => 0,
        "recovery_residual_norm" => 1e-10))
check_solved_network_feasibility(result).status # :passed
```

This is an evidence gate for independently computed residuals, not a residual
calculator or a global-optimality certificate. The source model equations,
complete feasible set, objective/optimizer equivalence, and solver guarantees
remain outside the checked dimensions.

## Unit/base and serialization invariance

[`check_unit_base_serialization_invariance`](@ref) checks that a serialization
round trip preserves explicit unit-system metadata, the declared base map, and
a canonical semantic payload hash. It distinguishes unit-system
drift, base-map drift, and payload mutation; missing metadata is indeterminate.

The contract does not infer units from magnitudes, authenticate how a hash was
computed, or prove complete physical or decision equivalence. It complements
`write_bmopf`/`parse_bmopf` round-trip tests and source-hash provenance.

### Seeded property suite

The `unit_base_serialization_seeded_properties` suite generates 64 positive,
finite SI base maps from a committed SplitMix64 seed. Voltage and power bases
are sampled in the declared range; current, impedance, and admittance bases are
derived consistently. Each source is encoded and decoded with JSON3, and the
target base-map keys are inserted in reverse order to ensure that map ordering
is not mistaken for semantic drift.

Every exact round trip must pass. Three independent fault injections then
change only the unit-system declaration, one voltage-base value, or the final
semantic-hash digit. They must fail with
`E.CONTRACT.UNIT_SYSTEM_MISMATCH`, `E.CONTRACT.BASE_MAP_MISMATCH`, and
`E.CONTRACT.SERIALIZED_PAYLOAD_MISMATCH`, respectively. Each failure is also
reduced to a one-base witness and rechecked.

Run both committed property suites with:

```sh
julia --project=test --startup-file=no --compiled-modules=no -e \
  'using Test, BMOPFTools; include("test/property_based_contract_tests.jl")'
```

This suite checks declared serialization identity. It does not compute an
SI-to-per-unit transformation, authenticate the declared hash, or establish
physical, equation, limit, decision, objective, or solver equivalence. For the
separate scaling semantics and numerical demonstrations, see the pedagogical
[Units, per-unit scaling, and cost arithmetic](tutorial_units.md) tutorial.

## Decision-preservation manifests

[`check_decision_preservation_manifest`](@ref) checks the completeness of a decision-preservation declaration. It applies only to version `0.1.0`
manifests that explicitly claim exact `decision_equivalence`; narrower
terminal, inner, outer, or approximate claims return `:inapplicable` instead
of being mislabeled as failures.

```julia
using BMOPFTools
using JSON3

fixture = joinpath(
    pkgdir(BMOPFTools), "test", "fixtures", "negative",
    "decision-manifest-terminal-only",
)
manifest = JSON3.read(
    read(joinpath(fixture, "transformed.json"), String),
    Dict{String,Any},
)

result = check_decision_preservation_manifest(manifest)
result.status                      # :failed
result.findings[1].code
# "E.CONTRACT.DECISION_MANIFEST_EVIDENCE_GAP"
result.evidence["missing_dimensions"]
# admissible domain, observations, constraints, decisions, objective, recovery
```

An exact decision-equivalence manifest must name its source and target and
close seven dimensions: admissible domain, terminal behavior, observations,
constraints, decision variables, objective, and recovery. Each dimension is
either `verified` with one or more `evidence_ids`, `not_required` with a
justification, `not_preserved`, or `unassessed`. The last two dispositions
contradict an exact decision-equivalence claim; omitted dimensions and missing
supporting references create an evidence gap.

The negative fixture deliberately supplies a verified terminal-relation
reference and nothing else. Its evidence-complete companion declares every
required disposition and passes. That pass is administrative, not scientific:
BMOPFTools has checked the manifest's completeness and internal claim boundary,
but has not authenticated the evidence IDs, proved the maps correct, compared
source and target feasible sets or objectives, or established optimization or
solver equivalence. Use narrower case-specific contracts—such as the parallel
member-limit or transformer tap-domain checks—to produce actual evidence for
individual dimensions.

## Kron boundary and recovery

[`check_kron_boundary_recovery`](@ref) checks a fixed-series boundary relation and its recovery declaration. It follows the grounding tutorial's
pedagogical guardrail: eliminating a neutral is exact only when that neutral is
perfectly grounded at every source line endpoint. The check accepts one mapped
four-conductor source line and three-conductor target, computes the source
neutral Schur complement, compares the target matrix in the declared phase
order, and requires an explicit recovery-map declaration.

```julia
using BMOPFTools

fixture = joinpath(pkgdir(BMOPFTools), "test", "fixtures", "negative",
                   "kron-boundary-grounding")
source = parse_bmopf(joinpath(fixture, "source.json"))      # neutral grounded at one end only
target = parse_bmopf(joinpath(fixture, "transformed.json"))
result = check_kron_boundary_recovery(
    source,
    target;
    source_line_id = "l4",
    target_line_id = "l3",
    bus_mapping = Dict("src" => "src", "load" => "load"),
    recovery_map = Dict(
        "eliminated_terminal" => "n",
        "voltage_constraint" => "V_n = 0 at both endpoints",
        "current_recovery" => "recover the source neutral current",
    ),
)
result.status                 # :failed
[f.code for f in result.findings]
# ["E.CONTRACT.KRON_GROUNDING_PRECONDITION"]
```

A floating or finite-grounded neutral returns `:failed` with
`E.CONTRACT.KRON_GROUNDING_PRECONDITION`, even when the target matrix is the
exact algebraic Schur complement. Unsupported conductor counts, shunts, or
coordinate mappings return `:inapplicable`; missing matrices or recovery
fields return `:indeterminate`. A pass establishes only the fixed series
boundary relation under perfect endpoint grounding and the presence of a
recovery declaration. Internal asset identity, equipment limits, protection
quantities, state-dependent factors, complete network feasible sets, objectives,
and solver results remain unassessed.

Registering a new contract and its generated metadata is covered in the
[contributor guide](@ref contributing-guardrails).
