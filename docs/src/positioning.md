# Positioning & ecosystem

This page is for readers who want to know where BMOPFTools fits among
distribution-network tools: what the package does, what it leaves to other
software, and which tools it exchanges data with. The argument for why
distribution optimization needs shared benchmarks has its own page,
[Why benchmarks matter](benchmarking_gap.md).

## What BMOPFTools is

BMOPFTools builds, checks, converts and prepares conductor-level models of
distribution networks. Its network format is the BMOPF data model, which the
IEEE PES Task Force specifies; the [data model specification](spec/index.md)
page links to it and records where BMOPFTools extends it. The package covers:

- **Network representation:** each terminal's phases, neutral and grounding are
  stated in the case rather than implied by a phase count
  ([data model conventions](conventions.md)).
- **Import and export:** [`from_dss`](@ref) reads OpenDSS decks through PowerIO
  and maps them onto the data model ([conversion guide](conversion.md));
  [`to_pmd`](@ref) writes a PowerModelsDistribution ENGINEERING model for the
  elements and terminal-name conventions it supports.
- **Case checks:** [`analyze`](@ref) reports provenance, data-quality and
  specification-conformance problems as coded Findings
  ([analysis & reports](analysis.md), [finding-code reference](findings.md)).
- **Case preparation:** [`augment_case`](@ref) fills in the bounds, costs and
  capability limits an OPF needs, and tags each value as taken from a published
  standard, estimated, or chosen by design ([case augmentation](augmentation.md)).
- **Solution checks:** solver results are compared with the network model they
  were computed for ([verification](validation.md)).

BMOPFTools also ships one optimizer, a nonconvex four-wire rectangular
current–voltage OPF ([`solve_opf`](opf.md)), which it uses to check cases and
profile solutions. It is not a general OPF framework: the product is the model
and the tooling around it, not the solver, and the
[OPF engine design notes](dev/opf_engine.md) set out what the engine is for.
Downstream packages can still build on it. They can stage the JuMP model,
replace supported device formulations, bind parameters and compute local
sensitivities with DiffOpt, while their own study logic stays in their own
code ([Extending the OPF model](differentiable_extensions.md)).

## How it relates to existing tools

BMOPFTools sits between the tools that produce distribution network data and
the optimization frameworks that consume it. The table lists the tools it
exchanges data with or draws on. None of them is replaced by it.

| Project / tool | Focus | Relationship to BMOPFTools |
|---|---|---|
| [OpenDSS](https://www.epri.com/pages/sa/opendss) | Distribution system simulation | Decks are imported with `from_dss`, which reports normalization and conversion Findings. OpenDSS is also the external reference in the [verification](validation.md) cross-checks |
| [PowerIO](https://powerio.dev/) | Grid-data parsing and conversion in [Rust](https://github.com/eigenergy/powerio), with a [Julia wrapper](https://github.com/eigenergy/PowerIO.jl) | Supplies the OpenDSS reader behind `from_dss`; its other distribution readers and their limits are listed in the [conversion guide](@ref powerio-readers) |
| [PowerModelsDistribution.jl](https://github.com/lanl-ansi/PowerModelsDistribution.jl) | Unbalanced distribution OPF and power-flow formulations | `to_pmd` exports a case to it. Its explicit-neutral IVR formulation inspired the reference OPF ([formulation principles](opf.md#Formulation-principles)), and some verification targets are ported from it |
| PP-OPF, Open-DSOPF | Three-phase distribution OPF implementations in Python, built on pandapower ([PP-OPF](https://arxiv.org/abs/2211.11032)) and on OpenDSS models ([Open-DSOPF](https://github.com/MingzhiZhang/Open-DSOPF)) | No data exchange today. Shared benchmark cases are what would let their results be compared with other formulations |
| [Tellegen](https://tellegen.dev/) | Browser-based network visualization and power-flow studies | Opens a BMOPF JSON file by drag and drop; see [Visualizing a case](visualization.md) |
| [MATPOWER](https://matpower.org/), [PowerModels.jl](https://github.com/lanl-ansi/PowerModels.jl), [PGLib-OPF](https://github.com/power-grid-lib/pglib-opf) | Balanced (positive-sequence) power flow and OPF, and the shared transmission benchmark library | No data exchange. Their common case format and benchmark library are the model for what BMOPF aims to provide for distribution |
| GridLAB-D, Power Grid Model, PowerFactory, PSS®SINCAL, CYME, Synergi Electric | Simulation and engineering analysis | Possible data sources through supported exchange formats; reader coverage and conversion fidelity vary. See the [PowerIO reader overview](@ref powerio-readers) |

## The transmission/distribution maturity gap

```@raw html
<!-- Fragment target of a section that was merged into this one. Keep it: it
is a published anchor. -->
<span id="The-benchmarking-gap,-and-the-opportunity"></span>
```

Transmission optimization has shared conventions and benchmarks: the MATPOWER
case format and PGLib-OPF let researchers compare algorithms on the same test
systems with the same problem definitions. Distribution optimization has no
equivalent. Tools that solve overlapping problems, such as Volt/VAr
optimization, DER coordination and hosting-capacity analysis, each use their
own data model, feeder representation and conversion pipeline, so reproducing
a result or comparing two methods is hard.

BMOPFTools works on that missing layer: reusable benchmark cases, one network
representation, and model transformations that leave a record. The
[Why benchmarks matter](benchmarking_gap.md) page sets out the argument and
the literature behind it.
