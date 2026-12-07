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

The study was run at two commits with the same harness: before and after the
tests it led to. Its results are descriptive: they say what this suite reported
for twelve hand-chosen faults at those commits. The harness, the fault
definitions and the recorded results are in
[`scripts/fault_study/`](https://github.com/frederikgeth/BMOPFTools.jl/tree/main/scripts/fault_study).

## A worked example: the line shunt that the reported current hid

One fault removes a line's from-end shunt from the OPF constraints. Before,
only one group detected it: the bound-binding fixture W1, whose rated line then
carried 25.37 A at the end where 25 A was asserted.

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
the source's active power, G·|V|² = 100 kW (PR #575), and a cable deck with a
realistic capacitance compares the source power with OpenDSS phase by phase
(PR #563). After, the same fault fails both: T9 reads 0 W against 100 kW, and
the cable deck's source power misses OpenDSS's in SI and in per unit, while
its worst node-voltage error is unchanged at 0.039 V. The lesson generalizes:
a reported quantity that the extraction recomputes from the case data cannot
detect an error in the constraints.

## Method

Each fault is one wrong reading of the model, written as the smallest edit to
the engine source that expresses it. The driver applies the edit in a separate
worktree and runs each test group in its own process, selecting its files by
exact name. A group run counts only if its process reports, from inside Julia,
that it loaded the package and its OPF extension from the worktree and that
every requested test file exists, and prints the pass, fail, error and broken
totals Julia recorded for the whole run. The totals must equal the failures
printed; the number of tests must equal the baseline's, unless an error
explains the difference. A run that fails any of these is recorded as such and
never counted as a detection or a survival. A baseline run without any fault
must pass in every group.

The study was run twice with the same harness: at commit `78873ada4`, where it
was first run, and at a later `main` that includes the tests it led to. A test
file that does not yet exist at the earlier commit is recorded as absent there.

A group is a set of test files, not one kind of evidence: most files mix
closed-form targets, solve-status checks and comparisons with another tool. The
study therefore records which group failed and how. Each failure is classified
as

- **A**, a failing comparison of a solved quantity: the numerical evidence;
- **S**, a failed solve-status check, recognized by the termination status in
  its expression or by solver status strings in its value (a rejection test
  that expects an infeasible status counts here);
- **D**, a failing comparison in a test set whose solve had already failed: it
  may read values of a rejected point, so it is not credited as numerical
  evidence;
- **E**, an error, inside or outside a test.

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

## Before and after

For each fault, the groups that detected it with numerical evidence (an **A**
failure), and the groups whose detection rests only on solve-status checks,
failures downstream of them, or errors.

```@eval
import TOML, Markdown
using BMOPFTools
root = joinpath(pkgdir(BMOPFTools), "scripts", "fault_study")
spec = TOML.parsefile(joinpath(root, "faults.toml"))
load(name) = BMOPFTools.JSON3.read(read(joinpath(root, name), String), Dict{String,Any})
before, after = load("results_before.json"), load("results_after.json")
order = ["opendss", "xfmr_ybus", "spec_equations", "opf_tests", "pmd_values", "bound_binding", "scaling"]
numerical(r, g) = r[g]["outcome"] == "detected" && get(r[g]["kinds"], "assertion", 0) > 0
other(r, g) = r[g]["outcome"] == "detected" && !numerical(r, g)
names(r, test) = (gs = [g for g in order if test(r, g)]; isempty(gs) ? "—" : join(("`" * g * "`" for g in gs), ", "))
verdict(r) = r["verdict"] == "survived" ? "**survived**" : r["verdict"]
io = IOBuffer()
println(io, "| Fault | Before | Numerical, before | Other, before | After | Numerical, after | Other, after |")
println(io, "|---|---|---|---|---|---|---|")
for f in spec["fault"]
    b, a = before["runs"][f["id"]], after["runs"][f["id"]]
    println(io, "| `", f["id"], "` | ", verdict(b), " | ", names(b, numerical), " | ", names(b, other),
            " | ", verdict(a), " | ", names(a, numerical), " | ", names(a, other), " |")
end
Markdown.parse(String(take!(io)))
```

## Results after

A cell gives the failures in that group by kind. A dot means the group ran in
full and passed with the fault in place; any other outcome is named.

```@eval
import TOML, Markdown
using BMOPFTools
root = joinpath(pkgdir(BMOPFTools), "scripts", "fault_study")
spec = TOML.parsefile(joinpath(root, "faults.toml"))
load(name) = BMOPFTools.JSON3.read(read(joinpath(root, name), String), Dict{String,Any})
before, after = load("results_before.json"), load("results_after.json")
order = ["opendss", "xfmr_ybus", "spec_equations", "opf_tests", "pmd_values", "bound_binding", "scaling"]
for data in (before, after)
    Set(order) == Set(keys(data["meta"]["groups"])) || error("results groups differ from this page")
    all(r["outcome"] == "passed" for r in values(data["runs"]["baseline"])) || error("a baseline did not pass")
end
labels = (("A", "assertion"), ("S", "solve_status"), ("D", "after_failed_solve"), ("E", "error"))
cell(r) = r["outcome"] == "passed" ? "·" : r["outcome"] != "detected" ? r["outcome"] :
    join((k * string(r["kinds"][key]) for (k, key) in labels if haskey(r["kinds"], key)), " ")
io = IOBuffer()
println(io, "| Fault | Targeted | ", join(("`" * g * "`" for g in order), " | "), " | Verdict |")
println(io, "|---|---|", repeat("---|", length(order)), "---|")
for f in spec["fault"]
    r = after["runs"][f["id"]]
    verdict = r["verdict"] == "survived" ? "**survived**" : r["verdict"]
    println(io, "| `", f["id"], "` | ", f["targeted"] ? "yes" : "no", " | ",
            join((cell(r[g]) for g in order), " | "), " | ", verdict, " |")
end
println(io)
for (label, data) in (("Before", before), ("After", after))
    meta = data["meta"]; b = meta["backend"]; env = meta["environment"]
    absent = [f for fs in values(meta["absent_files"]) for f in fs]
    println(io, label, ": commit `", first(meta["commit"], 9), "`; Julia ", b["julia"], ", Ipopt.jl ", b["Ipopt"],
            " (`Ipopt_jll` ", b["Ipopt_jll"], "), JuMP ", b["JuMP"], ", OpenDSSDirect.jl ", b["OpenDSSDirect"],
            " (", b["dss"], "); resolved environment `", first(env["manifest_sha256"], 12), "` (",
            length(env["packages"]), " packages)",
            isempty(absent) ? "." : "; absent at this commit: " * join(("`" * f * "`" for f in absent), ", ") * ".")
    println(io)
end
Markdown.parse(String(take!(io)))
```

### Failures by group, after

For each detected fault, and each group that detected it, the first two
failures recorded, with their kind, test set, location, and the evaluated
expression or the exception.

```@eval
import TOML, Markdown
using BMOPFTools
root = joinpath(pkgdir(BMOPFTools), "scripts", "fault_study")
spec = TOML.parsefile(joinpath(root, "faults.toml"))
data = BMOPFTools.JSON3.read(read(joinpath(root, "results_after.json"), String), Dict{String,Any})
order = ["opendss", "xfmr_ybus", "spec_equations", "opf_tests", "pmd_values", "bound_binding", "scaling"]
code(text) = "`" * replace(string(text), "`" => "'") * "`"
kind = Dict("assertion" => "A", "solve_status" => "S", "after_failed_solve" => "D", "error" => "E")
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

Before, the suite detected 11 of the 12 curated faults; after, all 12. These
counts describe these faults and this suite at the two commits; they are not
an estimate of how many real errors the suite would catch.

- **What the study led to.** Three faults gained detections from tests added
  because of it:
  - the dropped from-end shunt, now also failing T9's source injection and the
    cable deck's source power (the worked example above);
  - ignoring the positive-sequence lower bound, which survived before. After,
    the rejection test of PR #564 reports the case solved where it must be
    infeasible, and its binding test leaves V₁ at 216.12 V against a 220 V
    floor;
  - dropped mutual coupling, now also failing the closed-form fixture of
    PR #576: the induced voltage on the open conductor is 0 V where 125 V is
    asserted.
- **Targeted and untargeted.** All seven targeted faults were detected at
  both commits. Before, four of the five untargeted ones were, and two of
  those four were caught by fixtures built for a neighboring fault (W1 for a
  rating with a shunt, L-B1 for the centered angle window).
- **Numerical evidence and solve-status evidence.** A detection resting only
  on a failed solve, and on comparisons read from that rejected point, is
  weaker than one that compares an accepted solution with a reference. The
  angle-window sign is detected only that way: L-B1's solve is infeasible
  under the fault, and the angle comparisons that follow read the rejected
  point. The negative-sequence rotation fails T10, S1, the negative-sequence
  binding case and L-C2 only through failed solves; its numerical failures
  come from one test set with an accepted solve, the STATCOM DC-link case in
  `opf_tests.jl`.
- **Which tests saw the limit encodings.** In these results the
  phase-to-neutral limit measured to earth, the rating on the series current,
  the zero sequence without its factor 1/3 and the angle-window sign were
  detected only by tests that drive a limit onto its bound or beyond it. This
  is an observation about these faults, not a rule: a rejection test 1 % beyond
  an operating point exposed the missing positive-sequence bound, and an
  OpenDSS comparison can verify the electrical quantity a limit is computed
  from even though OpenDSS has no limits.
- **Network physics was seen by the external comparisons.** The split-phase
  polarity, the reversed delta rotation, the delta load measured to earth and
  the dropped mutual coupling were all detected numerically by the OpenDSS
  group. The first two were also detected numerically by the specification
  equations. The delta load was also detected by the PMD values (42.0 kW
  asserted, 39.0 kW obtained); its failures in the closed-form and scaling
  groups follow failed solves.
- **Mutual coupling.** Before, dropping the off-diagonal impedance of
  linecode-based lines failed 145 assertions in the OpenDSS group, across two
  files, and 7 numerical assertions in the PMD values (the balanced three-bus
  case gives Σpg = 18.591 kW against 18.345 kW, within 0.01 kW). The
  specification equations registered it only as one solve that stopped at
  `SLOW_PROGRESS`, which is not a numerical detection.
- **The system admittance comparison detected none of the faults.** The
  matrix is assembled by code independent of the OPF constraint builders that
  the faults edit. That independence is what makes it a cross-check of the
  matrix against OpenDSS, and it also means it says nothing about the
  builders. The transformer file in the same group detected the shunt sign
  through its loaded imported states, where the no-load branch is a shunt.
- **Agreement between SI and per unit detected one fault,** the delta load,
  and only through failed solves and the comparisons after them. An error
  that both unit systems share passes it, as expected.
- **Every group run reconciled.** In both studies every group reported totals
  that match its printed failures and ran as many tests as its baseline, so no
  detection or survival comes from a test set that stopped early.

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
  does not compare an accepted solution with a reference. The classification
  separates the two by the text of each failure, and by whether a solve in
  the same test set had already failed; it cannot tell which of several
  solves in one test set a comparison read.
- **The evidence for mutation testing is from general software.** Just et al.
  studied five software applications; the electrical conclusions here rest on
  the individual failures listed above, not on that correlation.
- **"Survived" means survived the selected test groups,** not harmless: the
  fault may matter on a network the suite does not contain.
- **Edits are single-site.** Real defects are often a combination, or sit in
  the importer rather than the engine; neither is covered.

## Reproducing

`scripts/fault_study/README.md` gives the clean-checkout setup, the exact
commands for both published runs, and what each recorded field means. The
published `results_before.json` and `results_after.json` hold, for each fault
and group, the outcome, the totals, the failures with their kind, test set,
file, line, expression and value, and the assertion count relative to the
baseline. Their metadata names the studied commit, the hashes of the study's
inputs, the backend versions, the test files absent at that commit, and every
package version of the resolved environment with its hash. Both runs used the
same resolved environment. `scripts/fault_study/test_harness.py` checks the
classifier and the group runner.

## References

- **Jia and Harman 2011.** Y. Jia, M. Harman, "An analysis and survey of the
  development of mutation testing," *IEEE Trans. Software Engineering* 37(5)
  (2011) 649–678, doi:10.1109/TSE.2010.62.
- **Just et al. 2014.** R. Just, D. Jalali, L. Inozemtseva, M. D. Ernst,
  R. Holmes, G. Fraser, "Are mutants a valid substitute for real faults in
  software testing?" *Proc. FSE 2014*, 654–665, doi:10.1145/2635868.2635929.
