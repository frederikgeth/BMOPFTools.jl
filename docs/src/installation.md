# Installation & first steps

This page takes you from a machine without Julia to a Julia session in which
the [first-case walkthrough](first_case.md) runs. If you already use Julia,
go straight to [Installing BMOPFTools](@ref installing-bmopftools).

## Install Julia

BMOPFTools is a [Julia](https://julialang.org) package and needs Julia 1.10 or
later. Install Julia with [juliaup](https://github.com/JuliaLang/juliaup), the
official version manager, which installs the current release and keeps it up
to date.

On Windows, install juliaup from the
[Microsoft Store](https://apps.microsoft.com/detail/9NJNWW8PVKMN), or run this
in Command Prompt or PowerShell:

```sh
winget install julia -s msstore
```

On macOS or Linux, run this in a terminal:

```sh
curl -fsSL https://install.julialang.org | sh
```

Installers are also available from the
[Julia downloads page](https://julialang.org/downloads/). Either route puts a
`julia` command on your `PATH`. Open a new terminal window afterward so that the
change takes effect.

If Julia is new to you, the
[Getting Started](https://docs.julialang.org/en/v1/manual/getting-started/)
chapter of the Julia manual and the
[Julia learning page](https://julialang.org/learning/) cover the basics. The
[Pkg documentation](https://pkgdocs.julialang.org/v1/getting-started/)
explains the package manager used below.

## Where Julia code runs

Typing `julia` in a terminal, or starting Julia from the Start menu, opens the
REPL, Julia's interactive prompt:

```
julia>
```

Julia code runs at this prompt, not in Command Prompt, PowerShell or a Unix
shell. The documentation says before each code block where it runs. Most
blocks are Julia code: type or paste them at the `julia>` prompt, or put them
in a `.jl` script. A few, such as the installer commands above and the `git`
commands below, are terminal commands that you run outside Julia.

Pressing `]` at the `julia>` prompt switches the REPL to package mode, shown as
`pkg>`. Press backspace to return to `julia>`. This documentation calls the
package manager as functions instead (`using Pkg; Pkg.add(...)`), because that
form also works in scripts. `pkg> add Foo` and `Pkg.add("Foo")` do the same
thing.

## [Installing BMOPFTools](@id installing-bmopftools)

BMOPFTools is not yet in Julia's General registry, the catalog that
`Pkg.add("Foo")` searches, so you install it from its Git URL. At the `julia>`
prompt:

```julia
using Pkg
Pkg.add(url = "https://github.com/frederikgeth/BMOPFTools.jl")
```

The first install downloads and compiles the dependencies, which takes a few
minutes. Later sessions start faster. Check that the package loads:

```julia
using BMOPFTools
```

Reading and writing cases, validation, analysis, reports and OpenDSS import
with [`from_dss`](@ref) now work.

Development on `main` can include breaking changes that are not yet released.
When you need a reproducible environment, pin a commit and keep the
environment's `Manifest.toml` with your study:

```julia
Pkg.add(url = "https://github.com/frederikgeth/BMOPFTools.jl", rev = "<commit-sha>")
```

The [versioning policy](dev/versioning.md) describes what registered releases
will promise.

## Add a solver for power flow and OPF

[`solve_opf`](@ref), [`solve_pf`](@ref) and [`solve_feasibility_opf`](@ref)
live in a package extension: code that loads automatically once JuMP, the
optimization modeling package, is loaded in the same session. To solve, you
also need a solver. Ipopt and MadNLP both solve every model the engine
builds; the tutorials use Ipopt:

```julia
Pkg.add(["JuMP", "Ipopt"])
using BMOPFTools, JuMP, Ipopt
```

The first solve in a session takes longer than later ones, because Julia
compiles code on first use. With JuMP and Ipopt loaded, BMOPFTools precompiles
a small OPF when the packages are installed, so that most of this happens
once. On the four-bus feeder of the [first-case walkthrough](first_case.md),
the first `solve_opf` took about 6.5 s and later calls about 0.01 s (Apple M4
Max, Julia 1.12.6, December 2026). Expect more on slower machines and when
you use another solver, whose code is not precompiled. The cost moves to
installation: precompiling the OPF and Ipopt extensions takes about 22 s
longer on the same machine, once after each install or update.

If you call a solve function before loading JuMP, the `MethodError` you get
includes a hint naming the missing extension. Without an explicit
`optimizer`, the engine takes the first loaded of Ipopt, MadNLP and POUNCE.
Gurobi, CCOpt and an ExaModels path are also supported, and POUNCE works from
a source checkout until it is released; the [solver guide](@ref solvers-choosing)
compares them.
Gurobi needs a commercial or academic license. The
[solver guide](solvers.md) covers installing and configuring each one.

## Run the examples from a clone

You can follow every tutorial by pasting its code blocks into your own session.
To run against the bundled test networks with the same package versions the
documentation is built with, clone the repository instead. In a terminal:

```sh
git clone https://github.com/frederikgeth/BMOPFTools.jl
cd BMOPFTools.jl
julia --project=docs
```

The `--project=docs` flag starts Julia in the environment defined by
`docs/Project.toml`, which lists BMOPFTools, JuMP, Ipopt and the other packages
the documentation uses. The first time, set up that environment at the
`julia>` prompt:

```julia
using Pkg
Pkg.develop(path = ".")   # use the cloned BMOPFTools source
Pkg.instantiate()         # install the other packages
```

After that, `julia --project=docs` from the repository folder is all you need.
Some tutorials use utility datasets that are not bundled. Each of those pages
says so at the top and explains how to get the data.

## Next step

Continue with [First case: inspect, solve & verify](first_case.md), which uses
a bundled feeder and needs no external data.
