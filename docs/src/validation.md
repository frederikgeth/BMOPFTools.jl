# Verification methods & evidence

BMOPFTools ships a reference nonlinear four-wire rectangular current–voltage
OPF ([`solve_opf`](opf.md)) used to check cases and profile solutions. A
reference solver is only as useful as the evidence that it computes what it
claims, so this section documents **how the engine is tested**: so that you can
judge its results, and so that you can **reuse the fixtures and methods for
your own tool**.

The aim is consistency with generally accepted circuit-modeling practice,
including nonlinear elements such as constant-power loads. OpenDSS serves as
an external reference implementation, not as ground truth: agreement shows
that two implementations of deliberately aligned equations agree, and cannot
decide which modeling assumptions suit a real network.

!!! warning "What this evidence does and does not establish"
    Agreement with OpenDSS establishes **cross-implementation consistency for
    deliberately aligned equations**. Closed-form fixtures establish
    correctness on those restricted cases. Neither is empirical validation
    against field measurements, nor proof that a chosen load, source or
    grounding model suits a particular real feeder; no component here has
    evidence of that kind. A successful local solve is not a certificate of
    global optimality. Read the results as implementation evidence within the
    documented model scope.

The section has five pages:

| Page | What it holds |
|---|---|
| This page | two worked examples, the evidence matrix, and the evidence records |
| [Verification design](verification/design.md) | the questions the suite asks, the kinds of evidence and what each can show, and the rules a fixture follows |
| [Circuit equations and external comparisons](verification/circuit_equations.md) | node voltages and admittance matrices against OpenDSS, fixture by fixture, with tolerances |
| [Operating limits and dispatch](verification/limits_dispatch.md) | dispatch targets, and the evidence that each limit encodes the quantity it is named for |
| [Coverage, discrepancies and reproduction](verification/coverage.md) | gaps, open questions, known discrepancies, reuse, and how to run the suite |

How to check one solved case of your own is a different question, answered
under *Verify & diagnose results*: [Trust but verify](tutorial_trust_but_verify.md)
and [Solution projection](solution_projection.md).

## A worked example: which voltage does the limit bind?

A customer's appliance sees the voltage between its phase and the neutral. On
a four-wire network whose neutral is earthed only at the substation, that
voltage differs from the phase-to-earth voltage, because current in the
neutral conductor raises its potential. A limit called `vpn_max` is meant to
bound the first. A model that bounded the second instead would still solve,
and would still produce a plausible optimum.

The fixture G1 is built to tell the two apart.

![A 230 V source feeds bus busm and then bus buse over two four-wire lines. The neutral is earthed only at the source bus. A three-phase generator der_m sits at busm; a single-phase generator der_e is connected between phase a and the neutral at buse. At buse the limit bounds the phase-a-to-neutral voltage, which differs from the phase-a-to-earth voltage.](assets/verification-g1-feeder.svg)

`der_e` is paid to export (cost −1 per kWh), so the optimizer pushes its output
up until something stops it. Exporting on phase a raises phase a at `buse`, and
the current returning on the neutral shifts the neutral away from earth.

*Before reading on:* which constraint stops `der_e`? And if the fixture earthed
the neutral at every bus, as many test cases do, what could it no longer show?

!!! details "What the solves show"
    With the limit as encoded, `der_e` stops at 3.39 kW. At that point the
    phase-a-to-neutral voltage at `buse` is exactly 240 V, recomputed from the
    complex voltages, while phase a sits at 229.77 V to earth and the neutral
    at 19.53 V. The binding quantity is the phase-to-neutral one; the
    phase-to-earth voltage is 10 V away from the cap.

    A control test runs the two alternatives on the same feeder:

    | Limit at `buse` | `der_e` export | phase a to neutral | phase a to earth |
    |---|---:|---:|---:|
    | `vpn_max` = 240 V (G1) | 3.39 kW | 240.0 V | 229.8 V |
    | no limit | 15.5 kW | 303 V | 260.0 V (the bus `v_max`) |
    | 240 V cap on phase a to earth | 6.8 kW | 260.7 V | 240.0 V |

    A model that measured the limit phase to earth would land on the third row
    and fail G1 by more than 3 kW. The control asserts only that its results
    lie beyond 5 V and 1 kW of G1's; the other numbers in the table are
    observations.

    With the neutral earthed at every bus, the neutral would sit at 0 V,
    phase-to-neutral and phase-to-earth would be the same quantity, and both
    readings would give the same answer. Such a fixture would pass either
    model. The dispatch of G1 was also reproduced in PowerModelsDistribution's
    explicit-neutral formulation, which agrees to the stated digits; the full
    record is [`g1-phase-to-neutral-limit`](@ref evidence-records).

## A second example: a comparison that cannot tell

A three-winding transformer with ratings of 20, 20 and 5 MVA gives each
winding's resistance as a percentage. On which rating? OpenDSS expresses every
winding's `%R` on winding 1's rating; reading the 5 MVA winding's `%R` on its
own rating is just as plausible, and gives that winding four times the
resistance.

The suite compares the imported transformer with OpenDSS in two ways. Its
primitive admittance matrix agrees with OpenDSS's to 1e-6 relative, and the
other reading misses it by more than 1e-3. The node voltages agree within the
2 V tolerance; but the other reading moves them by only 0.14 V, so the voltage
comparison would have passed it too. A voltage match on a loaded feeder can
coexist with the wrong model of a device, which is why the transformer gates
compare the primitive matrices term by term. The record is
[`unequal-kva-winding-base`](@ref evidence-records); which reading a
nameplate from another source means is listed as an open question.

## [Evidence matrix](@id validation-matrix)

The matrix gives one row per model component and one column per kind of
evidence. A cell names the test files that carry the evidence. It says what
kind of evidence exists, not how much; the list below the table names the test
sets, and the section pages give the detail. What each kind can and cannot
show is set out in [Verification design](verification/design.md#Kinds-of-evidence-and-where-the-expected-value-comes-from).

| Kind | What it is |
|---|---|
| Closed form | An expected value derived by hand for a small case. |
| Equation | An equation of the specification, or a conservation law, recomputed on a solved point by a route independent of the model that produced it. |
| OpenDSS | Agreement with OpenDSS on the same network. This is comparative evidence between two implementations, not validation against measurements. |
| Other tool | Agreement with stored results of another tool. |
| Invariance | A result that must not change under a transformation with a known effect: SI against per unit, a terminal permutation. |
| Published | Agreement with a value from a paper or a standard. |
| Empirical | Agreement with field or laboratory measurements. |

A cell that names test files holds evidence. Any other cell is one of three
things, each with its own mark:

- **gap**: the evidence is missing for a stated reason, given in the list below
  the table;
- **n/a**: the kind cannot apply to the component, for a stated reason;
- **·**: not attempted.

A cited comparison that is run by hand rather than in CI is marked *(manual)*.

The matrix is generated from
[`knowledge/validation_matrix.toml`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/knowledge/validation_matrix.toml).
`test/validation_matrix_tests.jl` is a reference-integrity check on that file.
It verifies that every cited test file contains a test set of the cited name,
that every cited fixture exists and is named in the code of a cited test set,
that a test set cited as an OpenDSS comparison refers to OpenDSS, and, for the
entries marked *checked* below, that the stated absolute and relative
tolerances equal the loosest ones the cited test sets pass to the
voltage-comparison helpers. It also checks that each kind is classified once,
that the evidence records below name test sets that exist, and that no cited
test set is a skipped scaffold. It does not verify the scientific claim:
whether an assertion is the right one, and whether its expected value is
independent of the code under test, is established by review.

```@eval
import TOML, Markdown
using BMOPFTools
matrix = TOML.parsefile(joinpath(pkgdir(BMOPFTools), "knowledge", "validation_matrix.toml"))
labels = Dict("closed_form" => "Closed form", "equation" => "Equation",
    "opendss" => "OpenDSS", "cross_tool" => "Other tool",
    "invariance" => "Invariance", "published" => "Published", "empirical" => "Empirical")
kinds = matrix["kinds"]
short(path) = "`" * replace(basename(path), "_tests.jl" => "", ".jl" => "") * "`"
source(check) = haskey(check, "script") ? short(check["script"]) * " *(manual)*" : short(check["test"])
plain(text) = replace(text, "\$" => "\\\$")     # a dollar sign would open math
io = IOBuffer()
println(io, "| Component | ", join((labels[k] for k in kinds), " | "), " |")
println(io, "|---|", repeat("---|", length(kinds)))
for row in matrix["row"]
    cells = String[]
    for kind in kinds
        found = filter(cell -> cell["kind"] == kind, get(row, "evidence", []))
        if !isempty(found)
            push!(cells, join(unique(source(check) for check in only(found)["check"]), ", "))
        elseif haskey(get(row, "gaps", Dict()), kind)
            push!(cells, "**gap**")
        elseif haskey(get(row, "not_applicable", Dict()), kind)
            push!(cells, "n/a")
        else
            push!(cells, "·")
        end
    end
    println(io, "| ", row["component"], " | ", join(cells, " | "), " |")
end
println(io)
println(io, "*Empirical.* ", plain(matrix["empirical_note"]))
println(io)
println(io, "Test sets, observables, and thresholds per component:")
println(io)
for row in matrix["row"]
    println(io, "- **", row["component"], "**")
    for cell in get(row, "evidence", [])
        println(io, "  - *", labels[cell["kind"]], ".* ", plain(get(cell, "note", "")))
        for check in cell["check"]
            cited = haskey(check, "script") ? source(check) * "." :
                short(check["test"]) * ": " * join(("`" * name * "`" for name in check["testsets"]), ", ") * "."
            parts = [cited,
                     "Compares " * plain(check["observable"]) * " (" * plain(check["unit"]) * ").",
                     "Threshold: " * plain(check["threshold"]) * (haskey(check, "atol") ? " (checked)." : ".")]
            fixtures = get(check, "fixtures", String[])
            isempty(fixtures) || push!(parts, "Fixtures: " *
                join(("`" * first(splitext(basename(f))) * "`" for f in fixtures), ", ") * ".")
            haskey(check, "id") && push!(parts, "Evidence record: `" * check["id"] * "`, below.")
            println(io, "    - ", join(parts, " "))
        end
    end
    for (kind, reason) in sort!(collect(get(row, "gaps", Dict())))
        println(io, "  - *", labels[kind], ", gap.* ", plain(reason))
    end
    for (kind, reason) in sort!(collect(get(row, "not_applicable", Dict())))
        println(io, "  - *", labels[kind], ", not applicable.* ", plain(reason))
    end
end
Markdown.parse(String(take!(io)))
```

A threshold is the one in the assertion. Solver settings such as the Ipopt
tolerance are not thresholds and are not listed here. The named tolerances are
defined, with what sets each of them, in `test/tolerances.jl`; see
[Test tolerances](dev/style_guide.md#Test-tolerances).

### [Evidence records](@id evidence-records)

A few checks carry a full record: the question they answer, where the expected
value comes from, the plausible wrong interpretation the fixture is built
against, and whether the cited assertions reject it. They answer four review
questions: what mistake does this catch, on which circuit, which calculation
produced the reference, and did the comparison run. The three below are
pilots: one binding limit in a four-wire network, one line rating with a
shunt, and one transformer where two readings of the same nameplate are
told apart by one comparison and not by another.

```@eval
import TOML, Markdown
using BMOPFTools
matrix = TOML.parsefile(joinpath(pkgdir(BMOPFTools), "knowledge", "validation_matrix.toml"))
plain(text) = replace(text, "\$" => "\\\$")
origin = Dict("derived" => "derived (a closed form, or the limit or law itself)",
    "recomputed_live" => "recomputed live by the reference tool at test time",
    "stored_external" => "stored from another tool or a publication",
    "self_regression" => "this package's own earlier value")
claim = Dict("agrees" => "agrees with the reference",
    "binding" => "the limited quantity is at its bound, recomputed independently",
    "distinguishes" => "rejects the named alternative",
    "satisfied" => "the quantity is shown within its bound")
execution = Dict("ci" => "in CI", "manual" => "by hand", "skipped" => "skipped")
io = IOBuffer()
for row in matrix["row"], cell in get(row, "evidence", []), check in cell["check"]
    haskey(check, "id") || continue
    println(io, "**`", check["id"], "`** — ", row["component"])
    println(io)
    fields = Pair{String,String}[]
    haskey(check, "question") && push!(fields, "Question" => check["question"])
    haskey(check, "test") && push!(fields, "Assertions" => "`" * check["test"] * "`: " *
        join(("`" * name * "`" for name in check["testsets"]), ", "))
    haskey(check, "script") && push!(fields, "Script" => "`" * check["script"] * "`")
    push!(fields, "Observable" => check["observable"] * " (" * check["unit"] * "), within " * check["threshold"])
    haskey(check, "origin") && push!(fields, "Expected value" => origin[check["origin"]])
    haskey(check, "reference") && push!(fields, "Reference" => check["reference"])
    haskey(check, "data_path") && push!(fields, "Data path" => check["data_path"])
    haskey(check, "shared") && push!(fields, "Shared by both sides" => check["shared"])
    if haskey(check, "alternative")
        push!(fields, "Alternative" => check["alternative"] *
            (check["rejects_alternative"] ? " Rejected" : " Not rejected") *
            " by the cited assertions; run in " *
            join(("`" * name * "`" for name in check["controls"]), ", ") * ".")
        haskey(check, "alternative_detail") && push!(fields, "Controls observe" => check["alternative_detail"])
    end
    haskey(check, "regression_only") && push!(fields, "Not evidence" => check["regression_only"])
    haskey(check, "claim") && push!(fields, "Shows" => claim[check["claim"]])
    run = execution[get(check, "execution", "ci")]
    haskey(check, "reproduced") && (run *= "; external value reproduced " * check["reproduced"])
    push!(fields, "Runs" => run)
    haskey(check, "open_question") && push!(fields, "Open" => check["open_question"])
    for (name, value) in fields
        println(io, "- *", name, ".* ", plain(value))
    end
    println(io)
end
Markdown.parse(String(take!(io)))
```


## [Validating a solution end-to-end — projecting the OPF onto a power flow](@id opf-projection)

The practical workflow lives in
[Solution projection and power-flow comparison](solution_projection.md), under
**Verify & diagnose results**. It covers pinning a dispatch, BMOPF
self-consistency checks, external-engine comparisons and export qualifications.

## [Network reduction evidence — Opti-KRON against the published results](@id opti-kron-validation)

Error-bounded bus reduction reproduces the candidate count and structural
maximum of the Opti-KRON paper on the IEEE European LV feeder, and agrees with
its reductions within 0.7 percentage points for the three uncertainty sets
without tuning parameters. The comparison runs by hand with a commercial
solver. The full table, the AC check and the reproduction scripts are under
[Validation against the paper](@ref opti-kron-replication) on the Opti-KRON
page.

## [References](@id refs-validation)

1. D. M. Fobes, S. Claeys, F. Geth, C. Coffrin, *PowerModelsDistribution.jl: An
   open-source framework for exploring distribution power flow formulations*,
   Electric Power Systems Research, 2020. (Source of the ported optimality
   fixtures.)
2. R. C. Dugan, T. E. McDermott, *An open source platform for collaborating on
   smart grid research* (OpenDSS), IEEE PES General Meeting, 2011; the
   OpenDSSDirect.jl interface is used for the live reference solves.
3. M. Deakin, A. Pandey, F. Geth, *Mathematical Model and Data Model for
   Up-To-Four-Wire Distribution System OPF*, IEEE Task Force on Benchmarking
   Multiconductor OPF for Distribution Systems, draft V0.2, 2026.
4. R. C. Dugan, "A perspective on transformer modeling for distribution system analysis," 
   2003 IEEE Power Engineering Society General Meeting (IEEE Cat. No.03CH37491), Toronto, 
   ON, Canada, 2003, pp. 114-119 Vol. 1, doi: 10.1109/PES.2003.1267146.
