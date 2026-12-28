# Scientific contracts

This page is the reference for the fourteen scientific-contract checks. Read it
when you have transformed a model (reduced it, re-encoded it, or serialized
it) or received a claimed solution, and want to test one named property of the
result. Each check takes explicitly mapped source and target models, or the
supplied solution evidence. It reports its supported domain, a status,
Findings, and the quantities it did not assess. A pass covers only the
dimensions the check names as checked.

The [companion book](https://github.com/frederikgeth/multi-graph-book) owns
the scientific claim behind each check, under a stable `PSK-*` identity. This
page documents the executable APIs: inputs, domain, statuses, and what a pass
does not establish.

## Overview

The sections below follow the order of this table.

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

The contracts that read a line's series impedance (Kron boundary,
positive-sequence collapse and terminal permutation) need a well-formed
primitive: the `R_series_*` and `X_series_*` blocks must have the same
dimension, on the line or on its linecode. A block that is absent altogether
is read as zero. Blocks of different sizes return `:indeterminate`.

## Result statuses

[`ScientificContractResult`](@ref) uses four statuses:

| Status | Meaning |
|---|---|
| `:passed` | Every declared checked dimension passed within tolerance |
| `:failed` | An in-domain preservation condition was disproved |
| `:inapplicable` | The case lies outside the declared model domain |
| `:indeterminate` | Required mapped components or ratings are unavailable |

Each contract names its checked and unassessed dimensions in the result and in
the executable registry. The parallel contract checks `terminal_behavior` and
`scalar_member_current_limits`; the neutral contract checks representation
relations only. A result says nothing about a dimension it does not name as
checked.

Use [`contract_result_to_dict`](@ref) for deterministic, JSON-ready
serialization. The Finding codes and their meanings are in the `CONTRACT`
family of the [Finding-code reference](findings.md).

## Running the examples

Most examples below run on the minimized failure witnesses under
`test/fixtures/negative/`. Each witness directory holds a failing target, a
`README.md` that explains the failure and, where one exists, an
`exact-target.json` companion that passes. The examples on this page run
when the documentation is built, and their stated outcomes are asserted.

```@example contracts
using BMOPFTools
using JSON3

negative_fixture(name) =
    joinpath(pkgdir(BMOPFTools), "test", "fixtures", "negative", name)
read_json(path) = JSON3.read(read(path, String), Dict{String,Any})
nothing # hide
```

## Parallel member-current limits

[`check_parallel_member_limit_preservation`](@ref) checks member-current
limits for scalar, fixed-linear, series-only parallel branches. It requires an
explicit mapping because a reduced aggregate cannot reveal which members it
replaced.

```@example contracts
fixture = negative_fixture("parallel-rating-outer-relaxation")
source = parse_bmopf(joinpath(fixture, "source.json"))
target = parse_bmopf(joinpath(fixture, "transformed.json"))

result = check_parallel_member_limit_preservation(
    source, target; member_ids = ["l1", "l2"], aggregate_id = "leq")

(result.status, [f.code for f in result.findings], result.knowledge_ids)
```

The check asks two questions. First, does the target aggregate admittance
reproduce the summed source terminal relation? Then, does the voltage-drop
region allowed by every member rating match the region allowed by the
aggregate rating?

The source fixture has two resistive members rated 100 A each: `l1` at
0.1 Ω and `l2` at 1 Ω. Member `l1` limits the voltage drop to
``100\,\text{A} \times 0.1\,\Omega = 10\,\text{V}``, at which the two members
carry 100 A and 10 A. The exact aggregate rating is therefore 110 A. The
transformed target sums the ratings to 200 A, which is an outer relaxation:
at a 15 V drop the target accepts an aggregate of 165 A, while `l1` would
carry 150 A, over its rating.

```@example contracts
witness = result.evidence["witness"]
exact = parse_bmopf(joinpath(fixture, "exact-target.json"))
exact_result = check_parallel_member_limit_preservation(
    source, exact; member_ids = ["l1", "l2"], aggregate_id = "leq")
@assert result.status == :failed # hide
@assert result.evidence["target_rating_A"] == 200 # hide
@assert isapprox(witness["voltage_drop_V"], 15; rtol = 1e-9) # hide
@assert isapprox(witness["member_currents_A"]["l1"], 15 / 0.1; rtol = 1e-9) # hide
@assert isapprox(witness["member_currents_A"]["l2"], 15 / 1.0; rtol = 1e-9) # hide
@assert exact_result.status == :passed # hide
@assert isapprox(exact_result.evidence["target_rating_A"], 100 + 10 / 1.0; rtol = 1e-9) # hide
(witness["voltage_drop_V"], witness["member_currents_A"], exact_result.status)
```

## Neutral, ground, and reference relations

[`check_neutral_ground_reference_preservation`](@ref) compares represented
neutral continuity, grounding and reference relations. It requires an
explicit one-to-one bus mapping because a transformed model cannot recover a
discarded neutral identity or grounding declaration by inspection.

```@example contracts
fixture = negative_fixture("neutral-ground-reference-conflation")
source = parse_bmopf(joinpath(fixture, "source.json"))
target = parse_bmopf(joinpath(fixture, "transformed.json"))
mapping = Dict("source" => "source", "load" => "load")

result = check_neutral_ground_reference_preservation(
    source, target; bus_mapping = mapping)
exact_result = check_neutral_ground_reference_preservation(
    source, parse_bmopf(joinpath(fixture, "exact-target.json"));
    bus_mapping = mapping)
@assert result.status == :failed # hide
@assert [f.code for f in result.findings] == ["E.CONTRACT.NEUTRAL_CONTINUITY_MISMATCH", "E.CONTRACT.GROUND_REFERENCE_RELATION_MISMATCH"] # hide
@assert exact_result.status == :passed # hide
(result.status, [f.code for f in result.findings], exact_result.status)
```

The source fixture has an explicit phase and neutral feeder, a perfectly
grounded source neutral, and a finite 0.1 S grounding shunt at the load
neutral. The transformed target removes neutral continuity and replaces the
finite customer-end grounding with a perfect local ground. Both changes are
detected even though the two-bus graph and the label `n` are unchanged.

The check compares explicit neutral identity, pairwise neutral continuity, and
the incidence of perfect grounds, scalar neutral-only grounding shunts, and
voltage-source references. A pass is not a certificate of electrical
equivalence. Terminal equations, explicit-earth behavior, soil and electrode
models, grounding-asset identity and state, fault current, touch voltage, and
protection operation are not assessed. Coupled multiconductor grounding models
return `:inapplicable`; missing mapped evidence returns `:indeterminate`.

The `recipes/neutral_ground_reference/recipe.jl` example runs this fixture
through the versioned [JSON execution interface](execution_interface.md). The
[grounding tutorial](tutorial_grounding.md) develops the physical distinction
behind it.

## Claimed-feasible solution validity

[`check_claimed_solution_validity`](@ref) checks selected conditions in a
result that claims to be feasible. It treats an accepted solver termination
status as a precondition for inspecting the candidate solution, never as
proof that the returned values satisfy the study model.

```@example contracts
fixture = negative_fixture("claimed-feasible-invalid-solution")
network = parse_bmopf(joinpath(fixture, "network.json"))
claimed = read_json(joinpath(fixture, "claimed-solved-result.json"))

result = check_claimed_solution_validity(network, claimed)
blocking = result.evidence["blocking_solution_findings"][1]
validated = check_claimed_solution_validity(
    network, read_json(joinpath(fixture, "validated-result.json")))
@assert result.status == :failed # hide
@assert result.findings[1].code == "E.CONTRACT.CLAIMED_FEASIBLE_SOLUTION_INVALID" # hide
@assert blocking["code"] == "E.SOL.VOLT_VIOLATION" # hide
@assert blocking["detail"]["vm"] == 180.5 && blocking["detail"]["v_min"] == 200 && blocking["detail"]["v_max"] == 260 # hide
@assert validated.status == :passed # hide
(result.status, blocking["code"], blocking["detail"]["vm"], validated.status)
```

The claimed result is labeled `LOCALLY_SOLVED`, but its 180.5 V terminal
magnitude violates the declared 200–260 V range of the bus. The contract
reuses [`profile_solution`](@ref), keeps the underlying `E.SOL` evidence, and
rejects the inference from status alone. The companion
`validated-result.json` passes.

The contract requires numeric `vr`, `vi`, and `vm` values for every declared
bus terminal. It checks the complete result tree for non-finite values and
recomputes declared bus magnitude, sequence, and angle-difference limits.
Missing status or terminal data is `:indeterminate`; a status that does not
claim feasibility is `:inapplicable`.

Network-equation residuals, branch and device limits, load-model residuals,
power balance, objective optimality, local or global guarantees, and solver
derivative quality are not assessed by this contract.
[`profile_solution`](@ref) covers parts of that larger validation problem, and
the [solved-network feasibility witness](#Complete-solved-network-feasibility-witness)
checks supplied residuals.

## Load connection voltage bases

[`check_load_voltage_base_consistency`](@ref) checks the `v_nom` anchors of
voltage-dependent WYE and DELTA loads against the nominal phase-to-neutral bus
base that BMOPFTools propagates from the declared voltage sources. WYE uses
that base directly; DELTA uses the voltage between the two phases of each coil,
``\sqrt{3}`` times larger on a three-phase bus. On a split-phase service or a
two-wire secondary it is the voltage of the winding across the two terminals.

```@example contracts
fixture = negative_fixture("load-voltage-base-mismatch")
network = parse_bmopf(joinpath(fixture, "wrong-base-network.json"))

result = check_load_voltage_base_consistency(network; load_ids = ["delta_zip"])
load = result.evidence["loads"]["delta_zip"]
validated = check_load_voltage_base_consistency(
    parse_bmopf(joinpath(fixture, "validated-network.json"));
    load_ids = ["delta_zip"])
@assert result.status == :failed # hide
@assert result.findings[1].code == "E.CONTRACT.LOAD_VOLTAGE_BASE_MISMATCH" # hide
@assert isapprox(load["expected_v_nom_V"], 230 * sqrt(3); rtol = 1e-12) # hide
@assert isapprox(only(load["ratios"]), 1 / sqrt(3); rtol = 1e-12) # hide
@assert validated.status == :passed # hide
(result.status, load["declared_v_nom_V"], load["expected_v_nom_V"], validated.status)
```

The fixture source is 230 V phase-to-neutral. Its DELTA ZIP load uses 230 V as
`v_nom` instead of the line-to-line anchor
``230\sqrt{3} \approx 398.37\,\text{V}``, a ratio of ``1/\sqrt{3}``. The
contract uses the same connection-coordinate conversion as ordinary
`W.LOAD.VNOM_MISMATCH` validation, and the same default ratio band, 0.8 to
1.25 (keywords `ratio_min` and `ratio_max`).

A pass is relative to the declarations. It does not validate the source or
transformer values used during propagation, the terminal map, load-law
coefficients, units, the solved operating voltage, network equations, or
equipment limits. Missing required evidence, including a coil voltage that the
case does not determine
([reasons](analysis_results.md#Load-voltage-base)), is `:indeterminate`;
constant-power and unsupported connection cases are `:inapplicable`.

## Adjustable transformer tap domains

[`check_transformer_tap_domain_preservation`](@ref) compares the continuous
scalar tap interval of one explicitly mapped two-winding isolating
transformer. In the BMOPFTools data model, omitting `tap_min` and `tap_max`
leaves a fixed tap at `tap` (default `1.0`); it does not keep an implicit
adjustable decision.

```@example contracts
fixture = negative_fixture("transformer-tap-domain-loss")
source = parse_bmopf(joinpath(fixture, "source.json"))
frozen = parse_bmopf(joinpath(fixture, "transformed.json"))
exact = parse_bmopf(joinpath(fixture, "exact-target.json"))
tap_check(target) = check_transformer_tap_domain_preservation(
    source, target; source_subtype = "single_phase", source_id = "tx")

result = tap_check(frozen)
exact_result = tap_check(exact)
@assert result.status == :failed # hide
@assert result.findings[1].code == "E.CONTRACT.TRANSFORMER_TAP_DOMAIN_LOSS" # hide
@assert result.evidence["classification"] == "inner_restriction" # hide
@assert result.evidence["source_domain"]["minimum"] == 0.95 && result.evidence["source_domain"]["maximum"] == 1.05 # hide
@assert result.evidence["target_domain"]["minimum"] == result.evidence["target_domain"]["maximum"] == 1.0 # hide
@assert exact_result.status == :passed # hide
@assert exact_result.evidence["target_domain"]["start"] != result.evidence["source_domain"]["start"] # hide
(result.evidence["classification"], result.evidence["target_domain"],
 exact_result.status, exact_result.evidence["target_domain"])
```

The source declares the interval `[0.95, 1.05]`; the frozen target keeps only
the singleton 1.0. The exact target keeps `[0.95, 1.05]` and passes even
though its start value differs from the source: a decision domain is not an
initial guess. The check classifies narrower, wider, partially overlapping,
and disjoint target intervals, and supplies a tap admitted by only one side
as its mismatch witness.

Source and target must have the same supported subtype and identical non-tap
declarations. A pass establishes only mapped base-factor identity, start
admissibility, and equality of the continuous tap interval. It does not
establish pointwise transformer equations, tap-dependent losses, discrete
positions, coupling, automatic-control behavior, equality of network feasible
sets or objectives, the optimal tap, or solver guarantees.

## Transformer winding conventions

[`check_transformer_winding_convention_preservation`](@ref) checks whether one
fixed-tap `single_phase`, `wye_delta`, or `delta_wye` transformer keeps its
mapped winding sides, ordered terminal-to-coil incidence, positive winding
reference voltages, and fixed effective coil ratio.

```@example contracts
fixture = negative_fixture("transformer-winding-role-swap")
source = parse_bmopf(joinpath(fixture, "source.json"))
winding_check(target) = check_transformer_winding_convention_preservation(
    source, target;
    source_subtype = "wye_delta",
    source_id = "tx",
    target_id = "tx_equiv",
    bus_mapping = Dict("primary" => "primary", "secondary" => "secondary"),
)

result = winding_check(parse_bmopf(joinpath(fixture, "transformed.json")))
exact_result = winding_check(parse_bmopf(joinpath(fixture, "exact-target.json")))
@assert result.status == :failed # hide
@assert result.findings[1].code == "E.CONTRACT.TRANSFORMER_WINDING_INCIDENCE_MISMATCH" # hide
@assert exact_result.status == :passed # hide
(result.findings[1].code, result.evidence["classification"], exact_result.status)
```

The transformed fixture swaps only `bus_from` and `bus_to`. That would be
harmless for the reference direction of an ordinary symmetric edge, but not
for a transformer record: the subtype assigns WYE and DELTA winding roles,
and the ordered terminal maps define which bus-terminal differences form each
coil. The swap attaches the same winding relations to the wrong mapped buses.
The exact companion target changes only the transformer identifier.

The bus mapping is mandatory because a target cannot recover source identity
after a transformation. Terminal labels are kept by default; pass
`terminal_mapping=Dict("a"=>"1", ...)` for a bijective relabeling. Adjustable
taps return `:inapplicable` and belong to the tap-domain contract. Encodings
that change the subtype or fully reverse the transformer are also outside this
contract: they need a complete typed transformation, not a guessed field
swap.

Leakage, excitation-shunt placement and value, grounding, tap domains,
ratings, the complete terminal factor, controls, network feasible sets,
objectives, and solver evidence are not assessed. The check complements the
`transformer_yprim` and OPF/Yprim consistency tests; it does not replace them.

## Decision-preservation manifests

[`check_decision_preservation_manifest`](@ref) checks the completeness of a
decision-preservation declaration. It applies only to version `0.1.0`
manifests that claim exact `decision_equivalence`. Terminal, inner, outer, or
approximate claims return `:inapplicable` rather than a failure.

```@example contracts
fixture = negative_fixture("decision-manifest-terminal-only")

result = check_decision_preservation_manifest(
    read_json(joinpath(fixture, "transformed.json")))
exact_result = check_decision_preservation_manifest(
    read_json(joinpath(fixture, "exact-target.json")))
@assert result.status == :failed # hide
@assert result.findings[1].code == "E.CONTRACT.DECISION_MANIFEST_EVIDENCE_GAP" # hide
@assert result.evidence["missing_dimensions"] == ["admissible_domain", "observations", "constraints", "decision_variables", "objective", "recovery"] # hide
@assert exact_result.status == :passed # hide
(result.evidence["missing_dimensions"], exact_result.status)
```

An exact decision-equivalence manifest names its source and target and closes
seven dimensions: admissible domain, terminal behavior, observations,
constraints, decision variables, objective, and recovery. Each dimension is
`verified` with one or more `evidence_ids`, `not_required` with a
justification, `not_preserved`, or `unassessed`. The last two contradict an
exact decision-equivalence claim; omitted dimensions and missing supporting
references are an evidence gap.

The transformed fixture supplies a verified terminal-relation reference and
nothing else, so six dimensions are missing. The exact companion declares
every required disposition and passes. That pass is administrative, not
scientific: BMOPFTools has checked the manifest's completeness and its
internal claim boundary. It has not authenticated the evidence identifiers,
proved the maps correct, compared feasible sets or objectives, or established
optimization or solver equivalence. Use the case-specific contracts, such as
the parallel member-limit or tap-domain checks, to produce evidence for
individual dimensions.

## Kron boundary and recovery

[`check_kron_boundary_recovery`](@ref) checks a fixed-series boundary relation
and its recovery declaration. Eliminating a neutral is exact only when that
neutral is perfectly grounded at every source line endpoint, as the
[grounding tutorial](tutorial_grounding.md) shows. The check accepts one
mapped four-conductor source line and a three-conductor target, computes the
Schur complement that eliminates the source neutral, compares the target
matrix in the declared phase order, and requires an explicit recovery-map
declaration.

```@example contracts
fixture = negative_fixture("kron-boundary-grounding")
source = parse_bmopf(joinpath(fixture, "source.json")) # neutral grounded at one end only
target = parse_bmopf(joinpath(fixture, "transformed.json"))

result = check_kron_boundary_recovery(
    source, target;
    source_line_id = "l4",
    target_line_id = "l3",
    bus_mapping = Dict("src" => "src", "load" => "load"),
    recovery_map = Dict(
        "eliminated_terminal" => "n",
        "voltage_constraint" => "V_n = 0 at both endpoints",
        "current_recovery" => "recover the source neutral current",
    ),
)
@assert result.status == :failed # hide
@assert [f.code for f in result.findings] == ["E.CONTRACT.KRON_GROUNDING_PRECONDITION"] # hide
(result.status, [f.code for f in result.findings])
```

A floating or finite-grounded neutral returns `:failed` with
`E.CONTRACT.KRON_GROUNDING_PRECONDITION`, even when the target matrix is the
exact algebraic Schur complement, as it is here. The fixture's
`exact-target.json` passes against a source whose load neutral is also
perfectly grounded; see the fixture's `README.md`. Unsupported conductor
counts, shunts, or coordinate mappings return `:inapplicable`; missing
matrices or recovery fields return `:indeterminate`.

A pass establishes only the fixed series boundary relation under perfect
endpoint grounding and the presence of a recovery declaration. Internal asset
identity, equipment limits, protection quantities, state-dependent factors,
complete network feasible sets, objectives, and solver results are not
assessed.

## Positive-sequence collapse applicability

[`check_positive_sequence_collapse`](@ref) checks a three-phase series factor
against a scalar positive-sequence target. It applies only when the source
factor is circulant in the declared phase order and the study explicitly
closes the balanced boundary, grounding, device, decision, and observation
domains.

```@example contracts
fixture = negative_fixture("positive-sequence-collapse")
source = parse_bmopf(joinpath(fixture, "source.json"))
target = parse_bmopf(joinpath(fixture, "target.json"))

result = check_positive_sequence_collapse(
    source, target; source_line_id = "l3", target_line_id = "l1",
    declarations = Dict(
        "balanced_boundary_data" => true,
        "sequence_compatible_grounding" => true,
        "two_terminal_closure" => true,
        "phase_symmetric_decisions" => true,
        "positive_sequence_observations" => true,
    ),
)
@assert result.status == :passed # hide
(result.status, result.evidence["relation_error"])
```

The pass is a restricted positive-sequence relation, not a general certificate
for a balanced model. A non-circulant factor produces
`E.CONTRACT.SEQUENCE_SYMMETRY_MISMATCH`; an unbalanced or phase-specific study
produces `E.CONTRACT.SEQUENCE_DOMAIN_MISMATCH`; missing declarations produce
`W.CONTRACT.SEQUENCE_INDETERMINATE`. Neutral and earth quantities, negative-
and zero-sequence behavior, phase-specific limits, protection, internal-device
quantities, complete feasible sets, objectives, and solver results are not
assessed.

## Fixed versus state-dependent equivalents

[`check_state_dependent_equivalent`](@ref) checks whether a target keeps a
source equivalent's declared state parameter, non-singleton domain,
calibration state, and update-rule provenance. It rejects a map built at one
base state that is presented as valid over a wider domain.

```@example contracts
source = Dict("state_dependent" => Dict(
    "parameter" => "load_scale", "domain" => [0.8, 1.2],
    "base_state" => 1.0))
target = Dict("state_dependent" => Dict(
    "parameter" => "load_scale", "domain" => [1.0, 1.0],
    "base_state" => 1.0, "is_state_dependent" => false))

result = check_state_dependent_equivalent(
    source, target; source_model_id = "source", target_model_id = "target")
@assert result.status == :failed # hide
@assert [f.code for f in result.findings] == ["E.CONTRACT.STATE_UPDATE_PROVENANCE_LOSS"] # hide
(result.status, [f.code for f in result.findings])
```

A passing declaration does not authenticate the nonlinear update rule or
prove equivalence of feasible sets, objectives, or solvers.

## Floating references and singularity

[`check_reference_singularity`](@ref) compares the reference incidence and
declared rank evidence of mapped connected islands. It rejects a target that
loses a source voltage reference or becomes rank-deficient. Physical
reference assets and solver-specific rank details are not assessed.

```@example contracts
source = Dict("reference_analysis" => Dict("islands" => [
    Dict("id" => "i1", "has_voltage_reference" => true, "dimension" => 4, "rank" => 4)]))
target = Dict("reference_analysis" => Dict("islands" => [
    Dict("id" => "i1", "has_voltage_reference" => false, "dimension" => 4, "rank" => 3)]))

result = check_reference_singularity(
    source, target; source_model_id = "source", target_model_id = "target")
@assert result.status == :failed # hide
@assert [f.code for f in result.findings] == ["E.CONTRACT.REFERENCE_LOSS", "E.CONTRACT.SINGULARITY_CHANGE"] # hide
(result.status, [f.code for f in result.findings])
```

## Terminal and conductor permutation invariance

[`check_terminal_permutation_invariance`](@ref) checks a fixed linear series
primitive under relabeling. It requires an explicit one-based bijection,
endpoint terminal maps that follow it, and a target matrix formed by the
corresponding row and column permutation of the source.

Each endpoint map is first resolved against its own bus: one distinct
terminal per matrix coordinate, each declared in that bus's `terminal_names`.
A map that is missing, repeats a label, or names an undeclared terminal
returns `W.CONTRACT.PERMUTATION_INDETERMINATE`, on either side, so two maps
malformed in the same way cannot certify an alignment. Valid maps in the
wrong order return `E.CONTRACT.TERMINAL_ORDER_MISMATCH`.

```@example contracts
fixture = negative_fixture("terminal-permutation")
source = parse_bmopf(joinpath(fixture, "source.json"))
target = parse_bmopf(joinpath(fixture, "target.json"))

result = check_terminal_permutation_invariance(
    source, target;
    source_line_id = "l3", target_line_id = "l3",
    permutation = [2, 3, 1],
)
@assert result.status == :failed # hide
@assert [f.code for f in result.findings] == ["E.CONTRACT.PERMUTATION_RELATION_MISMATCH"] # hide
(result.status, [f.code for f in result.findings], result.evidence["relation_error"])
```

The check tells a terminal-order mismatch apart from a matrix-relation
mismatch. It is narrower than a coordinate-action theorem: a pass does not
establish asset identity, nonlinear or state-dependent factors, limits,
complete-network feasible sets, decisions, objectives, or solver equivalence.
Matching conductor counts or labels alone is not evidence of permutation
invariance. The [seeded property suite](#Seeded-property-suites) exercises
this contract on generated matrices.

## Complete solved-network feasibility witness

[`check_solved_network_feasibility`](@ref) checks a supplied residual bundle
for a claimed solved network. A claimed solved status must come with finite
equation, KCL, power-balance, and recovery residual norms, and a device-limit
violation count. Each residual is compared with its declared tolerance. The
solver termination status is recorded but never substitutes for the witness.

```@example contracts
claimed = Dict("termination_status" => "OPTIMAL",
    "feasibility_validation" => Dict(
        "equation_residual_norm" => 1e-10,
        "kcl_residual_norm" => 2e-10,
        "power_balance_residual_norm" => 3e-10,
        "device_limit_violations" => 0,
        "recovery_residual_norm" => 1e-10))

result = check_solved_network_feasibility(claimed)
@assert result.status == :passed # hide
result.status
```

This is an evidence gate for residuals computed elsewhere, not a residual
calculator or a global-optimality certificate. The source model equations,
the complete feasible set, objective and optimizer equivalence, and solver
guarantees are outside the checked dimensions.

## Unit/base and serialization invariance

[`check_unit_base_serialization_invariance`](@ref) checks that a
serialization round trip keeps the explicit unit-system metadata, the
declared base map, and a canonical semantic payload hash. It distinguishes
unit-system drift, base-map drift, and payload mutation; missing metadata is
`:indeterminate`.

```@example contracts
fixture = negative_fixture("unit-base-serialization")
source = read_json(joinpath(fixture, "source.json"))
unit_check(target) = check_unit_base_serialization_invariance(
    source, target; source_model_id = "source", target_model_id = "target")

result = unit_check(read_json(joinpath(fixture, "target.json")))
exact_result = unit_check(read_json(joinpath(fixture, "exact-target.json")))
@assert result.status == :failed # hide
@assert [f.code for f in result.findings] == ["E.CONTRACT.SERIALIZED_PAYLOAD_MISMATCH"] # hide
@assert exact_result.status == :passed # hide
(result.status, [f.code for f in result.findings], exact_result.status)
```

The failing target keeps the units and bases but carries a different
semantic hash. The contract does not infer units from magnitudes,
authenticate how a hash was computed, or prove physical or decision
equivalence. It complements the `write_bmopf`/`parse_bmopf` round-trip tests
and source-hash provenance. For the scaling semantics themselves, see
[Solver coordinates explained](@ref scaling-explained).

## Seeded property suites

Two contracts also have deterministic property suites in
`test/property_based_contract_tests.jl`. Each draws its cases from a committed
SplitMix64 seed, and each failing case is reduced to a one-coordinate witness
and checked again. Run both with:

```sh
julia --project=test --startup-file=no --compiled-modules=no -e \
  'using Test, BMOPFTools; include("test/property_based_contract_tests.jl")'
```

- **Terminal permutation** (`terminal_permutation_seeded_properties`): 64
  reciprocal, strictly diagonally dominant complex series matrices with one
  to six conductors, each with an explicit terminal bijection. The exact
  coordinate action must pass; adding a fixed error to one target entry must
  fail with `E.CONTRACT.PERMUTATION_RELATION_MISMATCH`.
- **Unit/base serialization** (`unit_base_serialization_seeded_properties`):
  64 positive, finite SI base maps. Voltage and power bases are sampled in the
  declared range; current, impedance, and admittance bases are derived from
  them. Each source is encoded and decoded with JSON3, and the target keys are
  inserted in reverse order, so that key order is not mistaken for drift.
  Every exact round trip must pass. Changing only the unit-system
  declaration, one voltage base, or the last digit of the semantic hash must
  fail with `E.CONTRACT.UNIT_SYSTEM_MISMATCH`,
  `E.CONTRACT.BASE_MAP_MISMATCH`, or `E.CONTRACT.SERIALIZED_PAYLOAD_MISMATCH`,
  respectively.

The seed, generator domain, case count, minimization rule, and failure
classification of each suite are exported as a property-suite record in the
executable-knowledge export. The generated failures are expected contract
rejections, not new scientific counterexamples. A suite tests implemented
behavior on its finite sample; it does not prove the general theorem or widen
the contract's domain.

## Adding a contract

Registering a new contract and its generated metadata is covered in the
[contributor guide](@ref contributing-guardrails).
