# Advanced formulations and numerics

This section is for readers who need more than the standard workflow: you want
to change how a study is built, understand how its equations are encoded, or
investigate a solve that behaves unexpectedly. Find your question in the tables
below and follow the link. Work through [First case](first_case.md) and the
[units tutorial](tutorial_units.md) first; every route here starts from that
workflow.

The reference OPF uses nonconvex rectangular current–voltage (IVR)
equations. The [bounds and feasibility](bounds/index.md) pages also discuss
relaxations and approximations from the literature. BMOPFTools does not ship
those formulations.

## Build a different study

The pages in this group run in the order listed: the tutorial first, then the
reference for each extension point.

| Your question | Start here | Continue with |
|:--|:--|:--|
| Can I change the objective or add a constraint? | [Custom formulations](tutorial_custom_formulations.md) (tutorial) | [Staged construction](differentiable_extensions.md#Current-extension-substrate). |
| Can I replace a device formulation and keep access to its results? | [Extending the OPF model](differentiable_extensions.md) | [Device replacement](differentiable_extensions.md#Replaceable-device-formulations) and [semantic solution access](differentiable_extensions.md#Semantic-solution-access). DiffOpt is not required. |
| Can several periods share constraints and one objective? | [Coupled snapshots](tutorial_custom_formulations.md#5.-Rung-3-—-two-snapshots,-one-model:-an-energy-budget) | [Several periods with storage](@ref howto-multiperiod) for batteries on IBRs; [multi-period construction](@ref staged-api) for other coupling. Both build one joint optimization. An independent time-series sweep does not couple the periods. |
| Can I update coefficients without rebuilding the model? | [Repeated solves, parameters and coefficient providers](repeated_solves.md) | [Updating parameters and resolving](@ref opf-parameter-resolves). |
| How does a solution respond to a small parameter change? | [Sensitivities with DiffOpt](@ref diffopt-sensitivities) | The [worked example](@ref diffopt-worked-example), then the conditions for local differentiability on the same page. |
| What should I record to reproduce an experiment? | [Experiment provenance](differentiable_extensions.md#Experiment-provenance) | Record the scaling, the parameter state and which package owns each device formulation, next to the study inputs and outputs. |

## Understand the equation encoding

These pages explain how the equations are written and which forms are equivalent.

| Your question | Start here | Continue with |
|:--|:--|:--|
| Which network matrix should I assemble? | [Nodal admittance builders](spec/nodal-admittance.md) | [Transformer primitive admittance](spec/transformer-admittance.md) for transformer stamps and conventions. |
| Can a variable or equation be eliminated? | [Exact substitutions and formulation boundaries](formulation_substitutions.md) | The device equations in the [OPF reference](opf.md). |
| How do objective and limit encodings affect the solve? | [Objective norms and smoothing](objectives.md#Which-norm?) | [Objective pitfalls](@ref objective-pitfalls) and the [formulation helpers](@ref opf-formulation-helpers), which are contributor interfaces, not public API. |
| How are IBR control curves encoded? | [Droop curve encodings](relu_softplus_encoding.md) | The [PV control study](tutorial_vvwo.md) for the engineering application. |

## Investigate numerical behavior and bounds

These pages cover what the solver works with and what its answer establishes.

| Your question | Start here | Continue with |
|:--|:--|:--|
| Which coordinates, bases and starting values are used? | [Scaling, initialization and diagnostics](numerical_workflows.md) | The [solver guide](solvers.md) for backend choices and settings. |
| How far from the global optimum can a local solution be? | [Global lower bounds](@ref global-bounds) | The tutorial [Is the local optimum global?](tutorial_global_bounds.md) and the [tech note](@ref global-bound-method). |
| What can bounds, initialization or a solver status establish? | [Bounds, branches and feasibility](bounds/index.md) | [Trusting the solver](bounds/solver_trust.md). |

For problems in the input data, use
[How network diagnostics work](methodology.md) in **Inspect & prepare cases**.
For a returned solution, start with
[Trust but verify](tutorial_trust_but_verify.md), then
[solution projection and power-flow comparison](solution_projection.md) in
**Verify & diagnose results**. The [verification evidence pages](validation.md)
describe what the implementation evidence covers.
