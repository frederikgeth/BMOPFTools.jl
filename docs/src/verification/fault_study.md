# Fault-detection study

The other pages of this section say what each test checks. This page asks the
converse question: given a wrong model, which tests notice, and how? Twelve
plausible modeling errors were seeded into the engine one at a time, and seven
groups of test files were run against each. It is a small mutation study in
the sense of the software-testing literature (Jia and Harman 2011), aimed at
errors specific to multiconductor networks rather than at random syntactic
changes. Whether detecting seeded faults predicts detecting real ones is an
empirical question; for general software, Just et al. (2014) found a
significant correlation between the two.

The result is descriptive: it says what one run of this suite reported for
twelve hand-chosen faults. The harness, the fault definitions and the
recorded results are in
[`scripts/fault_study/`](https://github.com/frederikgeth/BMOPFTools.jl/tree/main/scripts/fault_study).

## A worked example: the line shunt that the reported current hid

One fault removes a line's from-end shunt from the OPF constraints. At the
commit studied, only one group detected it: the bound-binding fixture W1,
whose rated line then carried 25.37 A at the end where 25 A was asserted.

The closed-form test T9 did not. T9 feeds an unloaded line whose only path is
its from-end shunt, and asserts that the reported from-end current is the
shunt's 100 A. With the shunt removed from the model the source supplied 0 W,
yet the reported current still read 100 A: result extraction rebuilds the
line's end currents from the shunt data and the solved voltage, so it put
back exactly what the model had left out. The OpenDSS comparisons did not
detect it either. Six of their decks carry line capacitance, but only a few
nF per unit length, too little to move a node voltage beyond the tolerance.

Two checks were added after the study, each against something the model
computes rather than something extraction reconstructs. T9 now also asserts
the source's active power, G·|V|² = 100 kW, which this fault turns into 0 W
(PR #575; repeated independently in review). A cable deck with a realistic
capacitance compares the source power with OpenDSS phase by phase (PR #563):
omitting only the sending-end shunt there leaves the worst node-voltage error
unchanged at 0.039 V but moves the source's reactive power by about 100 kvar.
The lesson generalizes: a reported quantity that the extraction recomputes
from the case data cannot detect an error in the constraints.

## Method

Each fault is one wrong reading of the model, written as the smallest edit to
the engine source that expresses it. The driver applies the edit in a separate
worktree and runs each test group in its own process, selecting its files by
exact name. Each process reports, from inside Julia, which package and OPF
extension source it loaded, and ends with a completion marker. A group that
loaded other source, or stopped before its summary, is recorded as such and
never counted as a detection. A baseline run without any fault must pass in
every group.

A group is a set of test files, not one kind of evidence: most files mix
closed-form targets, solve-status checks and comparisons with another tool.
The study therefore records which group failed and how. Each failure is
classified as a failing assertion (**A**), a failed solve-status check (**S**:
the solver did not report a solved point where the test expected one) or an
error (**E**), and the first failures of each group are listed below with
their test set and expression.

```@eval
import TOML, Markdown
using BMOPFTools
spec = TOML.parsefile(joinpath(pkgdir(BMOPFTools), "scripts", "fault_study", "faults.toml"))
order = ["opendss", "xfmr_ybus", "spec_equations", "opf_tests", "pmd_values", "bound_binding", "scaling"]
Set(order) == Set(keys(spec["groups"])) || error("update the group order on this page")
io = IOBuffer()
println(io, "| Group | Test files | Contents |")
println(io, "|---|---|---|")
for name in order
    g = spec["groups"][name]
    println(io, "| `", name, "` | ", join(("`" * f * "`" for f in g["files"]), ", "), " | ", g["description"], " |")
end
Markdown.parse(String(take!(io)))
```

Each fault records its origin, *historical* (a defect this package once had)
or *plausible*, and whether it is *targeted*: whether a fixture was written
for that kind of fault after it was known. A suite that detects the faults it
was built against shows less than one that detects faults nobody designed it
for, so the two are reported separately.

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
    println(io, "| `", f["id"], "` | ", replace(f["description"], "\n" => " "), " | ", f["origin"], " | ",
            f["targeted"] ? "yes" : "no", " | ", files, " |")
end
Markdown.parse(String(take!(io)))
```

## Results

A cell gives the failures in that group by kind (A assertion, S solve status,
E error). A dot means the group completed and passed with the fault in place;
a question mark means it did not complete.

```@eval
import TOML, Markdown
using BMOPFTools
root = joinpath(pkgdir(BMOPFTools), "scripts", "fault_study")
spec = TOML.parsefile(joinpath(root, "faults.toml"))
data = BMOPFTools.JSON3.read(read(joinpath(root, "results.json"), String), Dict{String,Any})
order = ["opendss", "xfmr_ybus", "spec_equations", "opf_tests", "pmd_values", "bound_binding", "scaling"]
Set(order) == Set(keys(data["meta"]["groups"])) || error("results.json groups differ from this page")
runs = data["runs"]
all(r["outcome"] == "passed" for r in values(runs["baseline"])) || error("baseline did not pass")
cell(r) = r["outcome"] == "passed" ? "·" : r["outcome"] != "detected" ? "?" :
    join((k * string(r["kinds"][key]) for (k, key) in (("A", "assertion"), ("S", "solve_status"), ("E", "error"))
          if haskey(r["kinds"], key)), " ")
io = IOBuffer()
println(io, "| Fault | Targeted | ", join(("`" * g * "`" for g in order), " | "), " | Verdict |")
println(io, "|---|---|", repeat("---|", length(order)), "---|")
for f in spec["fault"]
    r = runs[f["id"]]
    verdict = r["verdict"] == "survived" ? "**survived**" : r["verdict"]
    println(io, "| `", f["id"], "` | ", f["targeted"] ? "yes" : "no", " | ",
            join((cell(r[g]) for g in order), " | "), " | ", verdict, " |")
end
meta = data["meta"]; b = meta["backend"]
println(io)
println(io, "Recorded at commit `", first(meta["commit"], 9), "` with Julia ", b["julia"], ", Ipopt.jl ",
        b["Ipopt"], " (Ipopt_jll ", b["Ipopt_jll"], "), JuMP ", b["JuMP"], " and OpenDSSDirect.jl ",
        b["OpenDSSDirect"], " (", b["dss"], "). The baseline passes in every group.")
Markdown.parse(String(take!(io)))
```

### Failures by group

For each detected fault, and each group that detected it, the first two
failures recorded, with their test set, location, and the evaluated
expression or the exception.

```@eval
import TOML, Markdown
using BMOPFTools
root = joinpath(pkgdir(BMOPFTools), "scripts", "fault_study")
spec = TOML.parsefile(joinpath(root, "faults.toml"))
data = BMOPFTools.JSON3.read(read(joinpath(root, "results.json"), String), Dict{String,Any})
order = ["opendss", "xfmr_ybus", "spec_equations", "opf_tests", "pmd_values", "bound_binding", "scaling"]
code(text) = "`" * replace(string(text), "`" => "'") * "`"
kind = Dict("assertion" => "assertion", "solve_status" => "solve status", "error" => "error")
io = IOBuffer()
for f in spec["fault"]
    r = data["runs"][f["id"]]
    r["verdict"] == "detected" || continue
    println(io, "- **`", f["id"], "`**")
    for g in order
        r[g]["outcome"] == "detected" || continue
        failures = r[g]["failures"]
        for x in failures[1:min(2, length(failures))]
            detail = x["kind"] == "error" ? something(x["exception"], "") :
                     something(x["evaluated"], x["expression"], "")
            println(io, "  - `", g, "`, ", kind[x["kind"]], " in ", code(x["testset"]),
                    " (`", x["file"], ":", x["line"], "`): ", code(first(detail, 140)))
        end
        length(failures) > 2 && println(io, "  - `", g, "`: ", length(failures) - 2, " further failures")
    end
end
Markdown.parse(String(take!(io)))
```

## Findings

This run detected 11 of the 12 curated faults. The count describes these
faults and this suite at the commit recorded above; it is not an estimate of
how many real errors the suite would catch.

- **Targeted and untargeted.** All seven targeted faults were detected, and
  four of the five untargeted ones. Two of those four, the dropped shunt and
  the angle sign, were caught by fixtures built for a neighboring fault (W1
  for a rating with a shunt, L-B1 for the centered angle window).
- **The survivor.** Ignoring the lower bound on the positive-sequence voltage
  survived the selected tests: every group completed and passed. The [limit
  inventory](limits_dispatch.md#The-limit-inventory) recorded that bound as
  untested (issue #551); PR #564 adds tests on both sides of it and one that
  drives a decision onto it.
- **Limit encodings are seen only by fixtures that bind them.** The
  phase-to-neutral limit measured to earth, the rating on the series current,
  the zero sequence without its factor 1/3 and the angle-window sign were
  detected only by the bound-binding group; the negative-sequence rotation
  also by the closed-form sequence test T10. OpenDSS has no limits, so its
  comparisons cannot see these by construction.
- **Network physics is seen by the external comparisons.** The split-phase
  polarity, the reversed delta rotation, the delta load measured to earth and
  the dropped mutual coupling were all detected by the OpenDSS group. The
  first two were also detected numerically by the specification equations.
  The delta load was also detected by the PMD values (42.0 kW asserted,
  39.0 kW obtained) and, through solve-status failures, by the closed-form and
  scaling groups.
- **Mutual coupling.** Dropping the off-diagonal impedance of linecode-based
  lines failed 145 assertions in the OpenDSS group, across two files, and 7
  numerical assertions in the PMD values (the balanced three-bus case gives
  Σpg = 18.591 kW against 18.345 kW, within 0.01 kW). The specification
  equations registered it only as one solve that stopped at `SLOW_PROGRESS`,
  which is not a numerical detection.
- **The system admittance comparison detected none of the faults.** The
  matrix is assembled by code independent of the OPF constraint builders that
  the faults edit. That independence is what makes it a cross-check of the
  matrix against OpenDSS, and it also means it says nothing about the
  builders. The transformer file in the same group detected the shunt sign
  through its loaded imported states, where the no-load branch is a shunt.
- **Agreement between SI and per unit detected one fault,** the delta load,
  and its first failures are solve-status checks. An error that both unit
  systems share passes it, as expected.
- **Every group ran to completion under every fault,** with the same number
  of assertions as the baseline, so no detection or survival comes from a
  test set that stopped early.

## Limits of the study

- **Twelve faults, chosen by hand.** They are plausible readings of a
  multiconductor model, not a random sample, and the fixtures were not frozen
  before they were chosen. A later study should freeze the fixture set first,
  choose a held-out set of faults after that, and record one physical effect
  size per fault (for example, the change in a node voltage or a dispatch on
  a reference case).
- **Targeted faults inflate detection.** Seven of the twelve are kinds of
  error for which a fixture was written after the error was known.
- **Failure counts are not strength.** A group detects a fault when one of
  its checks fails. How many fail depends on how many checks the group makes
  near the fault, not on how far it misses.
- **A solve-status failure is weaker evidence than a numerical one.** It says
  the faulty model could not be solved where the test expected a solution; it
  does not compare an accepted solution with a reference.
- **"Survived" means survived the selected test groups,** not harmless: the
  fault may matter on a network the suite does not contain.
- **Edits are single-site.** Real defects are often a combination, or sit in
  the importer rather than the engine; neither is covered.

## Reproducing

`scripts/fault_study/README.md` gives the clean-checkout setup, the exact
command, and what each recorded field means. The published `results.json`
holds, for each fault and group, the outcome, the failures with their test
set, file, line, expression and value, and the assertion count relative to
the baseline, under metadata that names the commit, the hashes of the study's
inputs and the backend versions.

## References

- **Jia and Harman 2011.** Y. Jia, M. Harman, "An analysis and survey of the
  development of mutation testing," *IEEE Trans. Software Engineering* 37(5)
  (2011) 649–678, doi:10.1109/TSE.2010.62.
- **Just et al. 2014.** R. Just, D. Jalali, L. Inozemtseva, M. D. Ernst,
  R. Holmes, G. Fraser, "Are mutants a valid substitute for real faults in
  software testing?" *Proc. FSE 2014*, 654–665, doi:10.1145/2635868.2635929.
