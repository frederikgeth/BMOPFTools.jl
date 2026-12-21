# Choose your starting point

This page is for readers who know what they want to do and need to find the
page that starts it. It lists pages by goal, by type of network, and, at the
end, in a reading order for learning to run a study you can defend. If you are
new to the package, do [First case: inspect, solve & verify](first_case.md)
first; it needs no external data.

Some tutorials use a utility dataset that is not bundled with the package.
Each of those pages says so at the top; you can read them without the data.

## By goal

The groups follow the sections in the sidebar.

### Understand the network data

| I want to… | Start here | Then |
|---|---|---|
| Read a case file block by block | [Anatomy of a case](case_anatomy.md) | [Data model conventions](conventions.md), [Device parameter indexing](device_indexing.md) |
| Understand four-wire modeling: terminals, neutrals and impedance matrices | [Buses & terminals primer](terminals_primer.md) | [Impedance models & OPF decisions](tutorial_impedance_models.md), [Line geometry](tutorial_line_geometry.md) |
| Get grounding, neutrals and sequence coordinates right | [Ground, neutral & earth return](tutorial_grounding.md) | [Grounding spec](spec/grounding.md), [SWER case study](tutorial_swer.md) |
| Get units, per-unit bases and costs right | [Units, bases & economics](tutorial_units.md) | [Choosing a scaling mode](@ref scaling-modes), [Objective spec](spec/objective.md) |
| Choose a load model for a study such as conservation voltage reduction or hosting capacity | [Choosing & identifying a load model](tutorial_load_models.md) | [Load spec](spec/load.md) |
| Convert between OpenDSS and BMOPF | [Conversion guide](conversion.md) | [Porting an OpenDSS feeder](tutorial_opendss_port.md) |

### Inspect and prepare a case

| I want to… | Start here | Then |
|---|---|---|
| Look at a network in the browser | [Visualizing a case with Tellegen](visualization.md) | [Analysis & reports](analysis.md) |
| Learn to read a profiler report on a small case | [Profile your first messy case](tutorial_profile_messy_case.md) | [Accept and track findings](howto_accept_findings.md) |
| Triage a large import with many Findings | [Case study: findings triage at scale](tutorial_triage.md) | [Finding-code reference](findings.md) |
| Check line lengths against bus coordinates | [Spatial cleanup](tutorial_spatial_cleanup.md) | [Spatial diagnostics](spatial_diagnostics.md) |
| See which model inputs were derived, assumed or left unknown | [Reading augmentation provenance](tutorial_nameplate.md) | [Case augmentation guide](augmentation.md) |
| Turn transformer test data into model fields | [From test report to transformer model](tutorial_transformer_tests.md) | [Transformer models](transformer_models.md) |
| Build a benchmark case that an OPF can use | [From OpenDSS to a solved OPF benchmark](tutorial_end_to_end.md) | [Case augmentation guide](augmentation.md), [Placing DERs](tutorial_ders.md) |
| Study customers whose phase connection is unknown | [Phase-allocation Monte Carlo](tutorial_phase_allocation.md) | [Single-phase service scenarios](scenario_edits.md#Single-phase-service-scenarios) |
| Make a network smaller | [Network reduction: which tool?](network_reduction.md) | [Reducing a four-wire feeder](tutorial_network_reduction.md), [Simplifying a network](tutorial_simplify.md) |

To look up a Finding you do not recognize, see
[Find the page for a Finding](@ref finding-routes) in the section overview.

### Run a study

| I want to… | Start here | Then |
|---|---|---|
| Compare operating scenarios on one feeder | [Developing OPF case families](tutorial_case_development.md) | [Scenario edits](scenario_edits.md) |
| Add the distribution transformer and grid behind an LV feeder pinned at its busbar | [Busbar, transformer or grid](tutorial_upstream_supply.md) | [Scenario edits](scenario_edits.md#Supplying-a-feeder-through-its-transformer) |
| Run a day of operation in hourly snapshots | [Time series: a day on an LV feeder](tutorial_timeseries.md) | [Time series spec](spec/timeseries.md) |
| Choose or compare objectives such as losses, unbalance or cost | [Objectives tutorial](tutorial_objectives.md) | [Choosing an objective](objectives.md) |
| Pick a solver and its settings | [Solver guide](solvers.md) | [Scaling, initialization & diagnostics](numerical_workflows.md) |
| Study a device: STATCOM, MVDC link, tap changer or PV volt-var control | [D-STATCOM study](tutorial_statcom.md) | [MVDC](tutorial_mvdc.md), [Tap optimization](tutorial_tap.md), [Volt-var / volt-watt](tutorial_vvwo.md) |
| Choose how inverter droop curves enter the OPF: smooth, relaxed or exact | [One curve, six encodings](tutorial_droop_encodings.md) | [Droop curve encodings](relu_softplus_encoding.md) |
| Compute marginal prices at network ports | [Marginal prices at electrical ports](dlmp_explained.md) | [Marginal prices reference](marginal_prices.md) |

### Verify and diagnose a result

| I want to… | Start here | Then |
|---|---|---|
| Tabulate, export or plot a result: tightest voltage, most loaded conductor, voltage profile | [Tabulate, export and plot a result](howto_results.md) | [Tables and plots](@ref results-tables) |
| Check a solved OPF that I do not yet trust | [Trust but verify](tutorial_trust_but_verify.md) | [Solution projection](solution_projection.md) |
| Find out why a case does not solve | [Infeasibility diagnosis](tutorial_infeasibility.md) | [Trusting the solver](bounds/solver_trust.md) |
| Check whether a local optimum is global (experimental) | [Is the local optimum global?](tutorial_global_bounds.md) | [Global lower bounds](global_bounds.md) |
| Know how the engine itself is tested | [Verification methods & evidence](validation.md) | [Coverage & gaps](verification/coverage.md) |

### Change or extend the formulation

| I want to… | Start here | Then |
|---|---|---|
| Add objectives, constraints or multi-period coupling | [Custom formulations](tutorial_custom_formulations.md) | [OPF guide](opf.md) |
| Assemble a nodal admittance matrix | [Nodal admittance builders](spec/nodal-admittance.md) | [Exact substitutions](formulation_substitutions.md) |
| Update coefficients and solve again | [Repeated solves](repeated_solves.md) | [Extending the OPF model](differentiable_extensions.md) |
| Build a differentiable or bilevel extension | [Extending the OPF model](differentiable_extensions.md) | [Sensitivities with DiffOpt](diffopt_sensitivities.md) |
| Extend or debug the OPF engine | [OPF engine: design & runtime contracts](dev/opf_engine.md) | [Contributing](dev/contributing.md) |

## By type of network

The profiler describes each of these practices without reporting it as a
defect. [System types & regional practice](tutorial_system_types.md) runs one
small case of each. The fixtures are in `test/data/profiler_systems` unless
another folder is given.

| My network is… | Read | Fixture |
|---|---|---|
| European three-phase four-wire LV, neutral earthed at the substation | [System types: Europe](@ref systems-europe) | `eu_tn_four_wire.json` |
| North American multi-grounded-neutral primary with split-phase services | [System types: North America](@ref systems-north-america), [Porting an OpenDSS feeder](tutorial_opendss_port.md) | `na_mgn_split_phase.json` |
| North American open-wye/open-delta or high-leg delta service | [System types: high-leg delta](@ref systems-high-leg) | `na_high_leg_open_delta.json` |
| Japanese three-wire primary, 100/200 V, with V-connected transformers | [System types: Japan](@ref systems-japan) | `jp_three_wire_v_connection.json` |
| Australian LV with multiple earthed neutral (MEN) | [System types: Australia](@ref systems-australia) | `au_men_four_wire.json` |
| Australian single-wire earth return (SWER) | [SWER case study](tutorial_swer.md) | `test/data/SWER` |
| An unearthed delta or IT island | [An island with no reference](grounding_findings.md#An-island-with-no-reference) | `it_delta_island_*.json` |

## A reading order for defensible studies

These pages, read in order, teach when to trust a result as well as how to
produce one:

1. **Triage:** [Case study: findings triage at scale](tutorial_triage.md). A
   raw import arrives with dozens of Findings. Sort them into defects to fix,
   judgment calls to decide and document, and disclosures to keep as the
   case's provenance record.
2. **Assumptions:** [Reading augmentation provenance](tutorial_nameplate.md).
   From incomplete datasheets to a model: what can be derived, what needs an
   assumption, and what must stay unknown.
3. **Solve:** [First case](first_case.md), then
   [Developing OPF case families](tutorial_case_development.md). Solve a
   supplied operating case, then compare explicit scenarios.
4. **Verify:** [Trust but verify](tutorial_trust_but_verify.md). Recompute
   current balance, voltage bounds, thermal loading, losses and the objective
   for one solved OPF, and see what a `LOCALLY_SOLVED` status does and does
   not tell you.
5. **Consequences:** [Impedance models & OPF decisions](tutorial_impedance_models.md)
   and [Trusting the solver](bounds/solver_trust.md). How the modeling choices
   from step 2 change the answer, and the solver behaviors that can mislead.
6. **Formulation:** [Custom formulations](tutorial_custom_formulations.md).
   When least-cost dispatch is not your question: hooks, replaced objectives
   and multi-period coupling.

### [Modeling choices](@id The-modelling-choices-track)

Step 2 depends on several modeling choices. Each of these tutorials takes one
choice and shows, with executed examples, how it changes the result:

- [Units, bases & economics](tutorial_units.md): the unit systems that every
  result depends on.
- [Impedance models & OPF decisions](tutorial_impedance_models.md): network
  fidelity, symmetry, and what balanced models hide.
- [Choosing & identifying a load model](tutorial_load_models.md): when a
  constant-power, constant-current, constant-impedance, ZIP or exponential
  model is defensible.
- [From test report to transformer model](tutorial_transformer_tests.md):
  transformer test data turned into checked model fields.
- [Ground, neutral & earth return](tutorial_grounding.md): grounding
  assumptions, Kron reduction and sequence coordinates.
