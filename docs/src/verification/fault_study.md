# Fault-detection study

The other pages of this section say what each test checks. This page asks the
converse question: given a wrong model, which kinds of evidence notice? Twelve
plausible modeling errors were seeded into the engine one at a time, and the
test files of seven evidence classes were run against each. It is a small
mutation study in the sense of the software-testing literature, aimed at
errors specific to multiconductor networks rather than at random syntactic
changes.

The harness, the fault definitions and the recorded results are in
[`scripts/fault_study/`](https://github.com/frederikgeth/BMOPFTools.jl/tree/main/scripts/fault_study).

## Method

Each fault is one wrong reading of the model, written as the smallest edit to
the engine source that expresses it: a limit measured against the wrong
reference, a sign, a dropped term, a factor. The driver applies the edit in a
separate worktree, runs the test files of every evidence class in one process,
and reverts. A baseline run without any fault must pass first.

A failing assertion is attributed to the test file that called it, and the
file to its evidence class:

| Class | Test files | Kind of evidence |
|---|---|---|
| OpenDSS | `powerflow_comparison`, `opf_review_opendss` | node voltages, losses and primitive-against-solution gates compared with OpenDSS |
| Transformer & admittance | `transformer_opendss`, `ybus` | transformer excitation bases and loaded imported transformer states at a 2e-5 V tolerance, and the system admittance matrix, compared with OpenDSS |
| Spec equations | `transformer_spec_equations`, `ibr_spec_equations` | specification equations recomputed on solved points |
| Closed form | `opf_tests` | hand-derived targets, conservation, sequence and device-limit tests |
| PMD values | `pmd_opf_port` | dispatch totals asserted by PowerModelsDistribution's tests |
| Bound binding | `pmd_opf_bounds`, `network_limit` | limits driven onto their bound and recomputed |
| Invariance | `scaling_policy` | SI against per unit |

Each fault also records its origin, *historical* (a defect this package once
had) or *plausible*, and whether it is *targeted*: whether a fixture was
written for that kind of fault after it was known. A suite that detects the
faults it was built against shows less than one that detects faults nobody
designed it for, so the two groups are reported separately.

## Faults

```@eval
import TOML, Markdown
using BMOPFTools
spec = TOML.parsefile(joinpath(pkgdir(BMOPFTools), "scripts", "fault_study", "faults.toml"))
io = IOBuffer()
println(io, "| Fault | Wrong reading | Origin | Targeted | Edited file |")
println(io, "|---|---|---|---|---|")
for f in spec["fault"]
    files = join(unique("`" * basename(e["file"]) * "`" for e in f["edits"]), ", ")
    println(io, "| `", f["id"], "` | ", f["description"], " | ", f["origin"], " | ",
            f["targeted"] ? "yes" : "no", " | ", files, " |")
end
Markdown.parse(String(take!(io)))
```

## Results

A cell gives the number of failing or erroring assertions in that class; a
dot means the class passed with the fault in place.

```@eval
import TOML, Markdown
using BMOPFTools
root = joinpath(pkgdir(BMOPFTools), "scripts", "fault_study")
spec = TOML.parsefile(joinpath(root, "faults.toml"))
results = BMOPFTools.JSON3.read(read(joinpath(root, "results.json"), String), Dict{String,Any})
classes = collect(keys(spec["classes"]))
order = ["opendss", "primitive", "spec_equations", "closed_form", "pmd_values", "bound_binding", "invariance"]
classes = [c for c in order if c in classes]
label = Dict("opendss" => "OpenDSS", "primitive" => "Xfmr & Ybus", "spec_equations" => "Spec eq.",
             "closed_form" => "Closed form", "pmd_values" => "PMD values",
             "bound_binding" => "Bound binding", "invariance" => "Invariance")
io = IOBuffer()
println(io, "| Fault | Targeted | ", join((label[c] for c in classes), " | "), " | Detected |")
println(io, "|---|---|", repeat("---:|", length(classes)), "---|")
for f in spec["fault"]
    r = get(results, f["id"], nothing)
    r === nothing && continue
    hits = r["detected_by"]
    cells = [haskey(hits, c) ? string(hits[c]) : "·" for c in classes]
    verdict = r["aborted"] ? "run aborted" : isempty(hits) ? "**no**" : "yes"
    println(io, "| `", f["id"], "` | ", f["targeted"] ? "yes" : "no", " | ",
            join(cells, " | "), " | ", verdict, " |")
end
base = results["baseline"]
println(io)
println(io, "Baseline: ", isempty(base["files"]) ? "all assertions pass" : "failures", " (",
        base["summary"], "). Recorded at commit `", first(base["commit"], 9), "`.")
Markdown.parse(String(take!(io)))
```

## Findings

Eleven of the twelve faults fail at least one assertion. What matters more is
which classes detect which faults.

- **The undetected fault is a recorded gap.** Deleting the lower bound on the
  positive-sequence voltage from the engine leaves every test passing. The
  [limit inventory](limits_dispatch.md#The-limit-inventory) already lists that
  bound as having no test (issue #551); the study shows the gap is real, not
  nominal.
- **The classes are complementary, not redundant.** The four faults in how a
  limit is encoded (phase-to-neutral measured to earth, a line rating on the
  series current, the zero sequence without its factor 1/3, the bus angle
  sign) are detected only by the bound-binding tests. The OpenDSS comparisons
  cannot see them by construction: OpenDSS has no limits. Conversely, the
  faults in the network physics (mutual coupling dropped, the delta-winding
  rotation reversed, the split-phase polarity, the delta load's voltage) are
  all detected by the OpenDSS comparisons, three of the four also by the
  specification equations, and none by the bound-binding fixtures, which use
  diagonal impedances and grounded neutrals.
- **Several faults rest on a single fixture family.** Five faults are
  detected by one class only. The dropped from-side line shunt is detected
  only by the W1 fixtures: no OpenDSS comparison deck has line capacitance,
  and the closed-form π-line test checks the receiving-end voltage with the
  sending end fixed by the source, which a sending-end shunt does not affect.
  Dropped mutual coupling is detected only by the OpenDSS decks, because no
  closed-form or bound-binding fixture has an off-diagonal impedance.
- **The system admittance comparison detects none of the faults.** The matrix
  is assembled by code independent of the OPF constraint builders that the
  faults edit. That independence is what makes it a cross-check of the
  assembled matrix against OpenDSS, and it also means it says nothing about
  the builders. The transformer file in the same class detects one fault,
  the shunt sign, through its loaded imported states: an imported
  transformer carries its no-load branch as a shunt element, and a sign
  error there moves the node voltages far beyond its 2e-5 V tolerance. The
  link between the exported matrices and the OPF builders is the gate that
  compares an OPF solution with the exported primitive at a solved point,
  which sits in the OpenDSS class.
- **Agreement between SI and per unit detects one fault of twelve,** the delta
  load's voltage. As expected, an error that both unit systems share passes it.
- **Targeted faults are all detected; untargeted ones mostly are.** All seven
  targeted faults fail. Four of the five untargeted ones do. But two of those
  four, the dropped shunt and the angle sign, are caught by fixtures built
  for a neighboring fault (W1 for the rating with a shunt, L-B1 for the
  centered angle window), so the margin is thinner than the count suggests.

Two gaps follow directly: an OpenDSS comparison deck with line capacitance,
and a closed-form or bound-binding fixture with mutual coupling between
conductors. Each would turn a single point of detection into two.

The count of failing assertions is not a measure of strength: the 145
OpenDSS failures for dropped mutual coupling reflect how many decks have
coupled lines, not how far each one misses.

## Limits of the study

- **Twelve faults, chosen by hand.** They are plausible readings of a
  multiconductor model, not a random sample. A different choice could rank the
  classes differently.
- **Targeted faults inflate detection.** Seven of the twelve are kinds of
  error for which a fixture was written after the error was known. The
  untargeted faults are the fairer measure, and there are only five.
- **Detection is binary per class.** A class "detects" a fault when one
  assertion fails. The count of failing assertions depends on how many
  assertions the class happens to have near the fault, not on how strongly it
  rejects it.
- **A fault that changes nothing a test exercises is unobservable here,** not
  harmless. It may still matter on a network the suite does not contain.
- **Edits are single-site.** Real defects are often a combination, or sit in
  the importer rather than the engine; neither is covered.
