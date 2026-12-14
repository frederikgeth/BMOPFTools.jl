# Design principles

This page explains three design decisions that shape how you use BMOPFTools:
how a network is represented in Julia, what importing an OpenDSS deck does to
it, and how diagnostics are reported. It is for readers who want to know why
the API looks the way it does, and for contributors who need to keep new code
consistent with it.

## The network is a plain dictionary

A network is a `Dict{String,Any}` with the same structure as the BMOPF JSON
file it came from. We keep no wrapper types around it. A case therefore moves
to and from JSON, and out to PowerModelsDistribution through `to_pmd`, without
a conversion layer, and you can inspect or edit it with ordinary dictionary
operations.

Structs are used for what the package produces and consumes around the
network: outputs such as [`Finding`](@ref), [`SummaryReport`](@ref) and
[`SolutionReport`](@ref), options, and engine objects. None of them wraps the
network data. The [style guide](dev/style_guide.md) lists the struct
categories that new code may add.

## Importing a deck projects it onto the data model

[`from_dss`](@ref) does not copy an OpenDSS deck byte for byte. It maps the
deck onto the BMOPF data model: it infers which conductors are phases and
which is the neutral, recognizes voltage-regulator patterns, and records each
of these transformations as provenance in the case. The result can be
analyzed and reproduced, and you can see which values the import inferred.

The cost is that an imported case is not a lossless copy of its source. We
accept that in exchange for a case whose meaning is explicit. The
[ingest design philosophy](@ref ingest-philosophy) in the conversion guide
gives the full rationale and the precedents for it in CIM,
PowerModelsDistribution, FAIR data and tidy data.

## Every diagnostic is a coded Finding

Validation, analysis and solution profiling all report their results as
[`Finding`](@ref) values. Each Finding has a dot-separated code. For the codes
BMOPFTools raises, the first part is the severity: `E.` for an error, `W.` for
a warning and `I.` for information. For example,
`W.CONV.TERMINAL_ROLES_INFERRED` is a warning from the convention checks. The
[severity rules](@ref finding-severity) say what each level means. A case
imported with `from_dss` also carries the importer's own diagnostics, which keep
their PowerIO namespaces such as `EMIT.` and `READ.`.

Under the [versioning policy](dev/versioning.md), renaming a code or changing
what triggers it is a breaking change; rewording its message is not. Match on
the code, never on the message text. The [finding-code reference](findings.md)
lists every code, and [`explain_finding`](@ref) returns the catalog entry for
one code.
