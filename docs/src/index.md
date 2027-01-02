# BMOPFTools.jl

![BMOPFTools.jl: import, inspect, prepare, optimize and verify unbalanced distribution networks](assets/logo/bmopftools-hero.svg)

BMOPFTools is a Julia package for working with unbalanced, multiconductor
distribution network models. You can import an OpenDSS deck or a BMOPF JSON
case, find out what the model declares and what it leaves out, prepare it for
a study with every change recorded, run power flow or optimal power flow (OPF),
and check the returned solution against the case.

The package supports the IEEE PES Task Force on *Benchmarking Multiconductor
OPF for Distribution Systems*. The Task Force
[specification](https://distribution-system-opt.github.io/math-and-data-model-specifications/)
defines the mathematical and data model. The
[data model specification](spec/index.md) pages here record what BMOPFTools
adds to it and how it implements it.

## Start here

If you are new to the package, follow these two pages in order:

1. [Installation & first steps](installation.md) installs Julia and
   BMOPFTools. You need Julia 1.10 or later. Power flow and OPF also need
   JuMP and a local NLP solver, such as Ipopt or MadNLP.
2. [First case: inspect, solve & verify](first_case.md) takes a bundled
   four-bus feeder from inspection to a checked OPF result. It needs no
   external data.

If you already know what you want to do, go to
[Choose your starting point](choose_tutorial.md), which lists pages by goal
and by type of network.

## How the documentation is organized

The sections in the sidebar follow the order of a study: understand the data,
inspect and prepare the case, run the study, and verify the result. When
verification raises a question about the input, you go back to the case.
Advanced formulations and automation are branches you take when a task needs
them. You do not need them for the first walkthrough. In the figure, solid
arrows are the learning route and dashed arrows the optional branches.

![Learning map: Getting started leads to network models, case inspection and preparation, studies, and verification. Verification can return to case review. Advanced formulations and automation are optional branches; reference supports every stage.](assets/overview/documentation_map.svg)

| Section | What you do there | Start with |
|---|---|---|
| Getting started | Install the package and complete one small workflow. | [First case](first_case.md) |
| Network models & data | Learn what terminals, units, grounding and the data model mean, and how cases are converted. | [Buses & terminals](terminals_primer.md), [Anatomy of a case](case_anatomy.md) |
| Inspect & prepare cases | Profile a case, decide what to change, record the assumptions, and profile again. | [Section overview](@ref inspect-prepare) |
| Power flow & OPF studies | Choose a solver and an objective, then compare operating scenarios and controls. | [OPF guide](opf.md), [Case families](tutorial_case_development.md) |
| Verify & diagnose results | Check a solution against its case and find out why a case does not solve. | [Trust but verify](tutorial_trust_but_verify.md), [Infeasibility diagnosis](tutorial_infeasibility.md) |
| Verification methods & evidence | See how the engine itself is tested, what each kind of evidence shows, and what is not covered. | [Overview & evidence matrix](validation.md) |
| Advanced formulations & numerics | Change the formulation, encode controls, and work with scaling and bounds. | [Choose an advanced route](advanced.md) |
| Automation & integration | Run established checks through JSON recipes, MCP, or an AI coding assistant. | [JSON execution](execution_interface.md) |
| About BMOPFTools | Read how the package is designed and how it relates to other tools. | [Design principles](design.md), [Positioning & ecosystem](positioning.md) |
| Reference & development | Look up the API, Finding codes and contract domains, or contribute. | [API](api.md), [Findings](findings.md), [Developer guide](dev/contributing.md) |

## Three kinds of checking

The documentation uses "check" and "verify" for three different questions.
Passing one does not answer the others.

- **Model checks** inspect the input: what it declares, whether the
  declarations agree with each other, and whether they fall in a supported
  domain. Start with [Analysis & reports](analysis.md).
- **Solution verification** checks one returned result against the case it
  was solved for. Start with [Trust but verify](tutorial_trust_but_verify.md).
- **Verification of the engine** records how the implementation is tested,
  including comparisons with OpenDSS and their limits. See
  [Verification methods & evidence](validation.md).

## Status, citation and help

The first registered release is being prepared, so BMOPFTools is installed
from its Git URL for now. Development on `main` can include breaking changes
that are not yet released; the [versioning policy](dev/versioning.md) says what
registered releases will promise.

To cite BMOPFTools, use the metadata in
[`CITATION.cff`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/CITATION.cff)
and give the package version. Cite the original source of any network case you
use; each case file names it.

If you use BMOPFTools, say hello in the
[Who's using BMOPFTools?](https://github.com/frederikgeth/BMOPFTools.jl/discussions/685) discussion, and post the reference there
when it appears in a publication so we can list it.

Ask usage questions in [Discussions Q&A](https://github.com/frederikgeth/BMOPFTools.jl/discussions/categories/q-a) and report
problems in the
[issue tracker](https://github.com/frederikgeth/BMOPFTools.jl/issues). A small
case that reproduces the problem, with the Finding codes it raises, makes an
issue faster to resolve. The [developer guide](dev/contributing.md) describes
how to contribute code, cases and documentation.
