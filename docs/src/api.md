# API reference

This page lists every public name of BMOPFTools with its docstring, grouped by
the step of the workflow it belongs to. Use the task table to find an entry
point, then follow the link to its docstring or to the guide that explains it.
The [first-case walkthrough](first_case.md) shows inspection, solving, and
verification on a bundled feeder, and the
[utility-data end-to-end tutorial](tutorial_end_to_end.md) adds conversion and
preparation with an external dataset.

## [Find a function by task](@id Which-function-do-I-need?)

| I want to… | Reach for | Guide |
|---|---|---|
| Ingest a case | [`from_dss`](@ref), [`parse_bmopf`](@ref) | [Conversion guide](conversion.md) |
| Analyze & diagnose it | [`analyze`](@ref), [`render`](@ref), [`errors`](@ref)/[`warnings`](@ref)/[`infos`](@ref) | [Analysis & reports](analysis.md), [Findings](findings.md) |
| Explain one stable Finding code offline | [`explain_finding`](@ref), [`execute_finding_explanation`](@ref) | [Findings](findings.md), [JSON execution interface and recipes](execution_interface.md) |
| Repair structure | [`fix_case`](@ref) ([`FixRecipe`](@ref)) | [Case augmentation](augmentation.md) |
| Fill bounds, limits, costs | [`augment_case`](@ref) ([`AugmentationRecipe`](@ref)) | [Case augmentation](augmentation.md) |
| Place DERs | [`add_generators`](@ref), [`add_ibrs`](@ref) | [DER placement](tutorial_ders.md) |
| Audit every change | [`render_manifest`](@ref), [`manifest_to_dict`](@ref) | [Case augmentation](augmentation.md) |
| Develop operating scenarios | [`CaseScenario`](@ref), [`materialize_scenario`](@ref), [`run_case_sweep`](@ref) | [Case development](tutorial_case_development.md) |
| Edit the physics of a scenario | [`apply_scenario`](@ref), [`preview_scenario`](@ref), [`SourceVoltageEdit`](@ref), [`LoadLawEdit`](@ref), [`DeltaLoadEdit`](@ref), [`GroundingEdit`](@ref), [`ServicePhaseEdit`](@ref), [`TransformerSnapEdit`](@ref), [`SourceImpedanceEdit`](@ref), [`UpstreamSupplyEdit`](@ref), [`ConductorSnapEdit`](@ref) | [Scenario edits](@ref scenario-edits) |
| Save an optional author log | [`write_case_log`](@ref) | [Case development](tutorial_case_development.md) |
| Reduce a network | [`simplify_network`](@ref), [`kron_reduce_neutrals`](@ref), [`opti_kron_reduction`](@ref) + [`kron_reduce_buses`](@ref) | [Network reduction](network_reduction.md) |
| Solve the OPF | [`solve_opf`](@ref), [`solve_pf`](@ref), [`solve_feasibility_opf`](@ref) | [Optimal power flow](opf.md) |
| Inspect / profile a result | [`profile_solution`](@ref), [`render_solution`](@ref), [`check_operability`](@ref), [`diagnose_infeasibility`](@ref) | [OPF result dictionary](results.md) |
| Extend a staged OPF model | [`build_opf_model`](@ref), [`OpfModelKey`](@ref), [`add_terminal_injection!`](@ref) | [Extending the OPF model](differentiable_extensions.md) |
| Bind parameters, supply coefficients, re-solve | [`bind_opf_parameter!`](@ref), [`OpfCoefficientProvider`](@ref), [`resolve_opf!`](@ref) | [Repeated solves, parameters and coefficient providers](repeated_solves.md) |
| Compute a local solution sensitivity | [`opf_differentiability_report`](@ref), [`opf_kkt_diagnostic`](@ref) | [Sensitivities with DiffOpt](diffopt_sensitivities.md) |
| Price power at a device or terminal pair | [`opf_marginal_prices`](@ref), [`OpfMarginalPriceReport`](@ref) | [Marginal prices](marginal_prices.md) |
| Check that a transformation preserves a property | The fourteen `check_*` functions, for example [`check_kron_boundary_recovery`](@ref) | [Scientific contracts](scientific_contracts.md) |
| Get a stable JSON response for parsing, analysis, solution verification, or a contract | [`execute_case_parse`](@ref), [`execute_analysis`](@ref), [`execute_solution_verification`](@ref), [`execute_contract`](@ref) | [JSON execution interface and recipes](execution_interface.md) |
| Export | [`write_bmopf`](@ref), [`write_result`](@ref), [`to_pmd`](@ref), [`to_dss`](@ref) | [Conversion guide](conversion.md) |
| Store or exchange a solution for independent checking | [`write_solution`](@ref), [`read_solution`](@ref) | [OPF solution exchange file](solution_file_reference.md) |

## Exported and public names

Every name on this page is public API: its documented behavior follows the
[versioning policy](dev/versioning.md). Most names are exported and are in
scope after `using BMOPFTools`. A smaller set is public but **not exported**;
those entries are written with the `BMOPFTools.` prefix here. Reach them as
`BMOPFTools.name`, or import them explicitly:

```julia
using BMOPFTools: SIUnitsScaling, nwinding_yprim
```

Names that start with an underscore, and names that do not appear on this
page, are internal and may change in any release.

## Module

```@docs
BMOPFTools
```

## Findings and reports

The types and accessors of the reports that [`analyze`](@ref) and
[`profile_solution`](@ref) return. Finding codes are listed in the
[Finding-code reference](findings.md).

```@docs
Finding
SummaryReport
SolutionReport
MultiperiodSolutionReport
Severity
ERROR
WARNING
INFO
errors
warnings
infos
```

Lookup and consolidation of Finding codes:

```@docs
BMOPFTools.explain_finding
BMOPFTools.expand_findings
BMOPFTools.is_rolled_up
```

## Top-level analysis and rendering

```@docs
analyze
render
BMOPFTools.render_terminal
BMOPFTools.render_markdown
BMOPFTools.render_json
BMOPFTools.render_solution_markdown
render_ascii_tree
```

## Analysis passes

```@docs
transformer_phase_relation
inventory_analysis
voltage_level_analysis
connectivity_analysis
service_area_analysis
diversity_analysis
operational_analysis
load_model_analysis
provenance_analysis
infeasibility_preflight
```

## Validation passes

```@docs
schema_check
completeness_check
domain_rules_check
redundancy_check
integrity_check
spec_conformance_check
benchmark_readiness_check
```

## Solution profiling

```@docs
profile_solution
profile_multiperiod_solution
render_solution
solution_check
check_operability
BMOPFTools.voltage_zone_summary
BMOPFTools.case_sha256
```

## Spatial cleanup review

See the [illustrated spatial guide](spatial_diagnostics.md) for evidence interpretation
and applicability, and the [spatial reference](@ref spatial-reference) for
[review-ledger semantics](@ref Sidecar-dispositions) and the
[export bundle](@ref spatial-review-export).

```@docs
spatial_review_decision
apply_spatial_review
spatial_review_geojson
render_spatial_review
export_spatial_review
```

## Scientific contracts

See [Scientific contracts](scientific_contracts.md) for the domain and worked
example of each check.

```@docs
ScientificContractResult
BMOPFTools.check_parallel_member_limit_preservation
BMOPFTools.check_neutral_ground_reference_preservation
BMOPFTools.check_claimed_solution_validity
BMOPFTools.check_load_voltage_base_consistency
BMOPFTools.check_transformer_tap_domain_preservation
BMOPFTools.check_transformer_winding_convention_preservation
BMOPFTools.check_decision_preservation_manifest
BMOPFTools.check_kron_boundary_recovery
BMOPFTools.check_positive_sequence_collapse
BMOPFTools.check_state_dependent_equivalent
BMOPFTools.check_reference_singularity
BMOPFTools.check_terminal_permutation_invariance
BMOPFTools.check_solved_network_feasibility
BMOPFTools.check_unit_base_serialization_invariance
BMOPFTools.contract_result_to_dict
```

## JSON execution interface

See [JSON execution interface and recipes](execution_interface.md).

```@docs
BMOPFTools.execute_contract
BMOPFTools.execute_case_parse
BMOPFTools.execute_analysis
BMOPFTools.execute_solution_verification
BMOPFTools.execute_finding_explanation
BMOPFTools.execution_error_response
BMOPFTools.MCPServer
BMOPFTools.MCPServer.main
```

## IO

```@docs
parse_bmopf
write_bmopf
write_result
read_result
write_solution
read_solution
solution_document
read_solution_or_result
BMOPFTools.migrate
BMOPFTools.powerio_version
is_timeseries
get_snapshot
sideload_coordinates!
sideload_geolayer!
```

## Conversion

```@docs
to_pmd
from_dss
DSSConversionError
dss_conversion_error_to_dict
powerio_source_behavior_contract
to_dss
powerio_findings
project_solution
dispatch_as_loads
```

## Admittance export

```@docs
line_yprim
transformer_yprim
BMOPFTools.nwinding_yprim
export_yprim
write_yprim
ybus_passive
YbusResult
YbusCutoffs
ybus_linearized
LinearizedYbus
ybus_augmented
AugYbusResult
IdealCoupling
```

## Load decomposition

A read-only view of how the engine decomposes each load into coils, with the
terminal pair of each coil and the law that gives its power as a function of
voltage. [`ybus_linearized`](@ref) and the OPF load constraints are built from
the same decomposition. These names are public but not exported:

```@docs
BMOPFTools.load_components
BMOPFTools.LoadComponent
BMOPFTools.LoadVoltageLaw
BMOPFTools.load_power
BMOPFTools.load_admittance
BMOPFTools.load_law_terms
BMOPFTools.load_voltage
BMOPFTools.load_node_indices
BMOPFTools.stamp_load_admittance!
```

## Frozen-dispatch equilibrium

The circuit equations of a solved operating point with every generator, IBR
and free tap held at its solved value, as a residual in the free node voltages
and its Jacobian. Generators and IBRs become constant-power injections, loads
keep their voltage laws, and voltage-source terminals are fixed. The OPF
voltages are a candidate solution of these equations; their Jacobian there is
the input to [`check_operability`](@ref). These names are public but not
exported:

```@docs
BMOPFTools.frozen_dispatch_equilibrium
BMOPFTools.FrozenDispatchEquilibrium
BMOPFTools.frozen_dispatch_scope
BMOPFTools.equilibrium_voltages
BMOPFTools.equilibrium_residual
BMOPFTools.equilibrium_jacobian
```

## Line constants

```@docs
overhead_line_constants
compile_linecode
compile_linecodes!
```

## Network reduction

See [Network reduction: which tool, and what it preserves](@ref network-reduction).

### Topology simplification

```@docs
simplify_network
merge_series_lines
remove_dangling_lines
remove_open_switches
collapse_closed_switches
```

### Neutral (conductor) Kron reduction

```@docs
kron_reduce_neutrals
```

### Error-bounded bus reduction (Opti-KRON, prototype)

See [Error-bounded bus reduction (Opti-KRON)](@ref opti-kron).

```@docs
opti_kron_model
OptiKronModel
opti_kron_load_injections
OptiKronSet
OptiKronBox
OptiKronHull
OptiKronEllipsoid
OptiKronWasserstein
opti_kron_screen
OptiKronScreen
opti_kron_reduction
OptiKronResult
opti_kron_errors
opti_kron_worst_errors
opti_kron_required_buses
kron_reduce_buses
lift_solution
extract_downstream_network
downstream_bus_counts
opti_kron_noload
```

## Staged OPF extension interface

The entry points [`solve_opf`](@ref), [`build_opf_model`](@ref) and their
relatives are documented on [Optimal power flow](opf.md). This section lists
the keys, accessors, and registries for extending a staged model; see
[Extending the OPF model](differentiable_extensions.md).

```@docs
OpfModelKey
OpfParameterScope
OpfParameterBinding
OpfDifferentiabilityReport
OpfKKTDiagnostic
OpfDifferentiationError
OpfBuildManifest
OpfDeviceBuilder
OpfBuildSpec
OpfCoefficientKey
OpfCoefficientProvider
OpfScaling
OpfDiagnosticSchema
OpfRegularization
OpfDifferentiabilityAnnotation
opf_bus_voltage_key
opf_ground_current_key
opf_line_current_key
opf_switch_current_key
opf_load_current_key
opf_generator_current_key
opf_voltage_source_current_key
opf_transformer_current_key
opf_transformer_tap_key
opf_transformer_tap_reciprocal_key
opf_nwinding_current_key
opf_ibr_current_key
opf_ibr_power_key
opf_ibr_voltage_magnitude_key
opf_dc_voltage_key
opf_dc_ground_current_key
opf_dc_branch_current_key
opf_converter_dc_current_key
opf_dc_load_current_key
opf_dc_source_current_key
opf_dc_source_power_key
opf_model
opf_network
opf_bases
piecewise_linear_value
piecewise_linear_hull
droop_window_restriction
opf_piecewise_linear_expression
opf_coordinate_bases
opf_diagnostic_schema
opf_neutral_labels
opf_lifecycle
opf_build_manifest
opf_build_spec
opf_stage_completed
initialize_opf_model
set_opf_start_values!
add_opf_operational_limits!
add_opf_device_constraints!
set_opf_objective!
register_opf_result_extractor!
register_opf_object!
opf_object
opf_object_keys
register_opf_objective_term!
opf_primal
opf_constraint_value
opf_constraint_slack
opf_dual
opf_physical_dual
opf_physical_duals
opf_objective_value
opf_marginal_prices
OpfMarginalPriceReport
OpfPortPrice
register_opf_regularization!
opf_regularizations
register_opf_differentiability_annotation!
opf_differentiability_annotations
opf_research_hashes
bind_opf_parameter!
opf_parameter
opf_parameter_binding
opf_parameter_bindings
opf_coefficient
opf_coefficient_provider
opf_coefficient_providers
opf_coefficient_usage
opf_differentiability_report
opf_checked_kkt_factorization
opf_kkt_diagnostic
opf_research_provenance
extension_state!
add_terminal_injection!
```

## Objective building blocks

Composable, individually weighted objective terms — losses, sequence-component
unbalance, and the magnitude primitive behind them. See
[Choosing an objective](objectives.md) for what each one does to the answer and
when not to use it.

```@docs
OpfObjectiveTerm
opf_loss_term
opf_sequence_term
opf_generation_cost_term
opf_total_loss
opf_element_loss
opf_sequence_voltage
opf_current_term
opf_branch_currents
opf_neutral_current
opf_sequence_current
opf_reduce_norm
opf_control_effort_term
opf_vuf_term
opf_report_sequence_voltage
opf_report_vuf
opf_report_lvur
opf_report_pvur
opf_report_current
smooth_norm
opf_physical_scale
```

## OPF scaling policies

`build_opf_model`, `solve_opf` and `solve_pf` accept a typed scaling policy
through `scaling_policy`. The policy types and their accessors are public but
not exported:

```@docs
BMOPFTools.AbstractOpfScalingPolicy
BMOPFTools.SIUnitsScaling
BMOPFTools.ClassicPerUnitScaling
BMOPFTools.ConsistentPerUnitScaling
BMOPFTools.ZonePerUnitScaling
BMOPFTools.ZonalAmpacityScaling
BMOPFTools.zonal_ampacity_bases
BMOPFTools.opf_scaling_policy
BMOPFTools.opf_scaling_policy_data
BMOPFTools.opf_ac_coordinate_bases
BMOPFTools.opf_dc_coordinate_bases
```

A model hook or device extension that adds its own constraints registers them
in the OPF object registry with:

```@docs
BMOPFTools.register_opf_constraint!
```

## Advanced OPF semantic extension seam

The semantic-block registry is intentionally an advanced, qualified API rather
than an exported convenience layer. Downstream builders that need to publish
custom coordinate or residual semantics may call these names explicitly:

```@docs
BMOPFTools.OpfSemanticBlock
BMOPFTools.register_opf_semantic_block!
BMOPFTools.opf_semantic_blocks
```

Native semantic blocks become available after KCL finalization; before that the
schema reports `semantic_blocks_available=false`.

## Configuration

```@docs
load_config
```

## Documented on other pages

These public names have their docstrings next to the guide that explains
them. Every public name is listed either above or here.

- **OPF** ([Optimal power flow](opf.md)): [`solve_opf`](@ref), [`solve_pf`](@ref),
  [`solve_feasibility_opf`](@ref), [`diagnose_infeasibility`](@ref),
  [`build_opf_model`](@ref), [`enforce_kcl!`](@ref), [`optimize_opf!`](@ref),
  [`generation_cost`](@ref), [`extract_result`](@ref).
- **Objective scaling** ([Scaling, initialization and diagnostics](@ref objective-scaling)):
  [`with_objective_scaling`](@ref).
- **Re-solving** ([Repeated solves](repeated_solves.md)): [`resolve_opf!`](@ref).
- **Case families** ([Case development](tutorial_case_development.md)):
  [`CaseScenario`](@ref), [`materialize_scenario`](@ref), [`run_case_sweep`](@ref),
  [`write_case_log`](@ref).
- **Structural repair** ([Augmentation reference](@ref fix)): [`fix_case`](@ref),
  [`FixRecipe`](@ref), [`bound_generator_reactive_power`](@ref).
- **Gap-filling** ([Augmentation reference](augmentation_reference.md)):
  [`augment_case`](@ref), [`AugmentationRecipe`](@ref), [`default_recipe`](@ref).
- **Audit trail** ([Augmentation reference](augmentation_reference.md)):
  [`TransformationManifest`](@ref), [`TransformEntry`](@ref),
  [`manifest_to_dict`](@ref), [`render_manifest`](@ref).
- **DER placement** ([Augmentation reference](@ref adding-IBRs-der-placement)):
  [`add_generators`](@ref), [`add_ibrs`](@ref), [`add_statcom!`](@ref),
  [`GeneratorRecipe`](@ref), [`IBRRecipe`](@ref),
  [`default_generator_recipe`](@ref), [`default_ibr_recipe`](@ref).
- **Scenario edits** ([Augmentation reference](@ref scenario-edits-reference)):
  [`ScenarioEdit`](@ref), [`SourceVoltageEdit`](@ref), [`LoadLawEdit`](@ref),
  [`load_law_preset`](@ref), [`load_law_presets`](@ref), [`mix_zip`](@ref),
  [`DeltaLoadEdit`](@ref), [`GroundingEdit`](@ref), [`ServicePhaseEdit`](@ref),
  [`TransformerSnapEdit`](@ref), [`SourceImpedanceEdit`](@ref), [`UpstreamSupplyEdit`](@ref), [`ConductorSnapEdit`](@ref), [`apply_scenario`](@ref), [`preview_scenario`](@ref), [`ScenarioPreview`](@ref),
  [`render_scenario`](@ref), [`clear_scenario_provenance`](@ref).
- **Reference transformer units** ([Reference transformer units](@ref transformer-unit-reference)):
  [`transformer_unit`](@ref), [`transformer_units`](@ref), [`match_transformer_unit`](@ref),
  [`transformer_unit_parameters`](@ref).
- **Standard overhead conductors** ([Standard overhead conductors](@ref conductor-type-reference)):
  [`conductor_types`](@ref), [`conductor_type`](@ref), [`conductor_ratings`](@ref),
  [`conductor_parameters`](@ref), [`stranded_conductor_parameters`](@ref),
  [`conductor_wire_data`](@ref), [`match_conductor_type`](@ref).
- **Grid-code presets** ([Grid-code presets](@ref grid-code-reference)):
  [`grid_code_presets`](@ref), [`grid_code_preset`](@ref), [`voltage_limit_recipe`](@ref).
