# Verification methods & evidence

This section is for readers who want to know how far to trust a BMOPFTools
result, and for developers who want to reuse its test fixtures for another
tool. BMOPFTools ships a nonlinear four-wire OPF in rectangular current and
voltage variables ([`solve_opf`](opf.md)), and uses it to check cases and
profile solutions. A solver used that way is only as useful as the evidence
that it computes what it claims. The pages of this section say how the engine
is tested, what each test can show, and what is not covered.

The aim is consistency with generally accepted circuit-modeling practice,
including nonlinear elements such as constant-power loads. OpenDSS serves as
an external reference implementation, not as ground truth: agreement shows
that two implementations of deliberately aligned equations agree, and cannot
decide which modeling assumptions suit a real network.

!!! warning "What this evidence does and does not establish"
    Agreement with OpenDSS shows that two implementations of deliberately
    aligned equations agree. Closed-form fixtures show correctness on those
    restricted cases. Neither is empirical validation against field
    measurements, nor proof that a chosen load, source or grounding model
    suits a particular real feeder; no component here has evidence of that
    kind. A successful local solve is not a certificate of global optimality.
    [Verification design](verification/design.md#What-the-evidence-establishes)
    sets out what each kind of evidence can and cannot show.

```@raw html
<!-- Fragment targets of this page's sections from before the split into the
verification pages. Old deep links land here, at the list of pages that now
hold that content. Keep them: they are published anchors. -->
<span id="Feasibility-—-agreement-with-OpenDSS"></span><span id="The-method:-a-power-flow-expressed-as-a-feasibility-OPF"></span><span id="Aligning-the-OpenDSS-reference-with-the-BMOPF-model"></span><span id="Tolerances-and-their-rationale"></span><span id="What-the-cases-isolate"></span><span id="Source-angle-convention"></span><span id="Split-phase-transformer-depth"></span><span id="Parse-path-and-primitive-admittance-gates"></span><span id="System-nodal-admittance-gates"></span><span id="Reusing-the-feasibility-setup"></span><span id="Dispatch-evidence-—-analytic-targets-and-cross-tool-regressions"></span><span id="Tier-1-—-closed-form-analytic-targets"></span><span id="Tier-2-—-regression-targets-ported-from-PowerModelsDistribution"></span><span id="Tier-3-—-droop-optimization-correctness"></span><span id="Tier-4-—-bound-constrained-optima"></span><span id="Limit-encoding-evidence-and-coverage"></span><span id="The-method:-bind,-then-recompute-from-the-primal"></span><span id="The-limit-inventory-—-test-backlog-and-discussion"></span><span id="Reusing-this-for-your-own-tool"></span><span id="Running-the-suite"></span>
```

The section has seven pages:

| Page | What it holds |
|---|---|
| This page | two worked examples and the evidence matrix |
| [Evidence records](@ref evidence-records-page) | the full record of each check that carries one: its question, the alternative it is built against, and the control |
| [Verification design](verification/design.md) | the questions the suite asks, the kinds of evidence and what each can show, and the rules a fixture follows |
| [Circuit equations and external comparisons](verification/circuit_equations.md) | node voltages and admittance matrices against OpenDSS, fixture by fixture, with tolerances |
| [Operating limits and dispatch](verification/limits_dispatch.md) | dispatch targets, and the evidence that each limit encodes the quantity it is named for |
| [Coverage, discrepancies and reproduction](verification/coverage.md) | gaps, open questions, known discrepancies, reuse, and how to run the suite |
| [Fault-detection study](verification/fault_study.md) | twelve modeling errors seeded into the engine, and which tests noticed each |

How to check one solved case of your own is a different question, answered
under *Verify & diagnose results*: [Trust but verify](tutorial_trust_but_verify.md)
and [Solution projection](solution_projection.md).

## A worked example: which voltage does the limit bind?

A customer's appliance sees the voltage between its phase and the neutral,
``V_{an} = V_a - V_n``, where ``V_a`` and ``V_n`` are the phase and neutral
voltages to earth. On a four-wire network whose neutral is earthed only at the
substation, ``V_n`` is not zero, because current in the neutral conductor
raises its potential, so ``|V_{an}|`` differs from ``|V_a|``. An explicit
neutral is what four-wire OPF formulations add over three-wire ones (Claeys,
Geth and Deconinck 2022). A limit called `vpn_max` is meant to bound
``|V_{an}|``. A model that bounded ``|V_a|`` instead would still solve, and
would still produce a plausible optimum.

The fixture G1 is built to tell the two apart.

![A 230 V source feeds bus busm and then bus buse over two four-wire lines. The neutral is earthed only at the source bus. A three-phase generator der_m sits at busm; a single-phase generator der_e is connected between phase a and the neutral at buse. At buse the limit bounds the phase-a-to-neutral voltage, which differs from the phase-a-to-earth voltage.](assets/verification-g1-feeder.svg)

`der_e` is paid to generate (cost −1 per kWh), so the optimizer raises its
output until something stops it. Raising it raises ``|V_{an}|`` at `buse`. The
voltages there are already high: upstream, `der_m` exports 27 kW at `busm`, and
the unbalanced loads displace the neutral. `der_e`'s output is not the same as
export from the bus: phase a at `buse` carries a 5 kW load, so while `der_e`
generates less than that, the phase still draws net power from the feeder.

*Before reading on:* which constraint stops `der_e`? And if the fixture earthed
the neutral at every bus, as many test cases do, what could it no longer show?

!!! details "What the solves show"
    With the limit as encoded, `der_e` stops at 3.39 kW, below the 5 kW load
    on its phase, so phase a at `buse` still draws 1.6 kW net. At that point
    ``|V_{an}|`` at `buse` is exactly 240 V, recomputed from the complex
    voltages, while ``|V_a|`` is 229.77 V and ``|V_n|`` is 19.53 V. The binding
    quantity is the phase-to-neutral one; the phase-to-earth voltage is 10 V
    away from the cap.

    A control test runs the two alternatives on the same feeder:

    | Limit at `buse` | `der_e` output | ``V_{an}`` magnitude | ``V_a`` magnitude |
    |---|---:|---:|---:|
    | `vpn_max` = 240 V (G1) | 3.39 kW | 240.0 V | 229.8 V |
    | `vpn_max` removed | 15.5 kW | 303 V | 260.0 V (the bus `v_max` binds) |
    | 240 V cap on phase a to earth instead | 6.8 kW | 260.7 V | 240.0 V |

    The bus keeps its 260 V phase-to-earth guard `v_max` in every row; with
    `vpn_max` removed, that guard is what stops `der_e`. A model that measured
    the limit phase to earth would land on the third row and fail G1 by more
    than 3 kW. The control asserts only that its results
    lie beyond 5 V and 1 kW of G1's; the other numbers in the table are
    observations.

    With the neutral earthed at every bus, the neutral would sit at 0 V,
    phase-to-neutral and phase-to-earth would be the same quantity, and both
    readings would give the same answer. Such a fixture would pass either
    model. The dispatch of G1 was also reproduced in PowerModelsDistribution's
    explicit-neutral formulation, which agrees to the stated digits; the full
    record is [`g1-phase-to-neutral-limit`](@ref record-g1-phase-to-neutral-limit).

The three solves of the table run when this page is built, on the fixture the
test suite uses (`test/data/pmd_bounds/G1_vpn_max.json`). Each row gives
`der_e`'s output in kW and the magnitudes at `buse` in V:

```@example g1_control
using BMOPFTools, JuMP, Ipopt
optimizer = optimizer_with_attributes(Ipopt.Optimizer, "print_level" => 0, "sb" => "yes")
fixture = joinpath(pkgdir(BMOPFTools), "test", "data", "pmd_bounds", "G1_vpn_max.json")

function solve_g1(edit!)
    net = parse_bmopf(fixture)
    edit!(net["bus"]["buse"])
    res = solve_opf(net; optimizer)
    @assert res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL") # hide
    bus = res["bus"]["buse"]
    v(t) = bus[t]["vr"] + im * bus[t]["vi"]
    return (der_e = res["generator"]["der_e"]["1"]["pg"] / 1000,
            v_an = abs(v("1") - v("n")), v_a = abs(v("1")), v_n = abs(v("n")))
end

g1 = solve_g1(bus -> nothing)
no_limit = solve_g1(bus -> delete!(bus, "vpn_max"))
to_earth = solve_g1(bus -> (delete!(bus, "vpn_max"); bus["v_max"] = fill(240.0, 3)))
@assert isapprox(g1.v_an, 240.0; atol = 0.01) && isapprox(g1.der_e, 3.39; atol = 0.005) # hide
@assert isapprox(g1.v_a, 229.77; atol = 0.005) && isapprox(g1.v_n, 19.53; atol = 0.005) # hide
@assert isapprox(5.0 - g1.der_e, 1.6; atol = 0.05) # hide
@assert isapprox(no_limit.der_e, 15.5; atol = 0.05) && isapprox(no_limit.v_an, 303; atol = 0.5) # hide
@assert isapprox(no_limit.v_a, 260.0; atol = 0.05) # hide
@assert isapprox(to_earth.der_e, 6.8; atol = 0.05) && isapprox(to_earth.v_an, 260.7; atol = 0.05) # hide
@assert isapprox(to_earth.v_a, 240.0; atol = 0.05) # hide
[name => map(x -> round(x; digits = 2), row) for (name, row) in
    (("vpn_max = 240 V", g1), ("vpn_max removed", no_limit), ("240 V cap to earth", to_earth))]
```

## A second example: a comparison too loose to tell

A three-winding transformer with ratings of 20, 20 and 5 MVA gives each
winding's resistance as a percentage. On which rating? OpenDSS expresses every
winding's `%R` on winding 1's rating; reading the 5 MVA winding's `%R` on its
own rating is just as plausible, and gives that winding four times the
resistance.

The suite compares the imported transformer with OpenDSS in two ways. Its
primitive admittance matrix agrees with OpenDSS's to 1e-6 relative, and the
other reading misses it by more than 1e-3. Its node voltages agree within
0.7 mV. Against the same OpenDSS voltages, the other reading misses by 0.14 V
on the low-voltage phase nodes, 6.2e-4 relative, which is three times the
relative tolerance of 2e-4 that every OpenDSS voltage comparison now uses. So
both comparisons reject the other reading.

Until December 2026 this voltage comparison carried a tolerance of its own,
2 V, and at that tolerance the other reading passed. The voltages differed
between the readings all along, but by less than the tolerance allowed. A
tolerance set loose lets a voltage match on a loaded feeder coexist with the
wrong model of a device; one set from the observed agreement, as the current
one is ([Tolerances and their
rationale](verification/circuit_equations.md#Tolerances-and-their-rationale)),
does not. Even so, a voltage comparison only rejects a wrong model whose
effect on the voltages exceeds the tolerance, which is why the transformer
gates also compare the primitive matrices term by term. The record is
[`unequal-kva-winding-base`](@ref record-unequal-kva-winding-base); which
reading a nameplate from another source means is listed as an open
question.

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
# A dollar sign would open math, and an underscore outside a code span would
# open emphasis (`vpos_min ... s_max` swallows the text between them).
function plain(text)
    parts = String.(split(replace(text, "\$" => "\\\$"), '`'))
    parts[1:2:end] .= replace.(parts[1:2:end], "_" => "\\_")
    return join(parts, '`')
end
# Generated Markdown is not cross-referenced, so links are written as URLs
# relative to this page, for the layout docs/make.jl builds (pretty URLs on CI).
pretty = get(ENV, "CI", nothing) == "true"
page(path, anchor) = (pretty ? "../" * path * "/" : path * ".html") * "#" * anchor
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
    println(io, "| ", plain(row["component"]), " | ", join(cells, " | "), " |")
end
println(io)
println(io, "*Empirical.* ", plain(matrix["empirical_note"]))
println(io)
println(io, "Test sets, observables, and thresholds per component:")
println(io)
for row in matrix["row"]
    println(io, "- **", plain(row["component"]), "**")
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
            haskey(check, "id") && push!(parts, "Evidence record: [`" * check["id"] * "`](" *
                page("verification/evidence_records", "record-" * check["id"]) * ").")
            println(io, "    - ", join(parts, " "))
        end
    end
end
println(io)
println(io, "The reasons for each gap and each inapplicable kind are listed on ",
        "[Coverage, discrepancies and reproduction](",
        page("verification/coverage", "Gaps,-open-questions-and-manual-comparisons"), ").")
Markdown.parse(String(take!(io)))
```

A threshold is the one in the assertion. Solver settings such as the Ipopt
tolerance are not thresholds and are not listed here. The named tolerances are
defined, with what sets each of them, in `test/tolerances.jl`; see
[Test tolerances](dev/style_guide.md#Test-tolerances).

### [Evidence records](@id evidence-records)

Some checks carry a full record: the question they answer, where the expected
value comes from, the plausible wrong interpretation the fixture is built
against, whether the cited assertions reject it, and the control that runs it.
The records, each with its own anchor and with its test sets and fixtures
linked at the documented revision, are on the [Evidence records](@ref
evidence-records-page) page. The three records written first, as pilots of the
format, are:

- [`g1-phase-to-neutral-limit`](@ref record-g1-phase-to-neutral-limit): a
  binding limit on a four-wire feeder, the example above;
- [`w1-shunted-line-current`](@ref record-w1-shunted-line-current): a line
  rating with a shunt at the rated end;
- [`unequal-kva-winding-base`](@ref record-unequal-kva-winding-base): two
  readings of the same transformer nameplate, the second example above.

## [Checking one solved case: projecting the OPF onto a power flow](@id opf-projection)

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
5. S. Claeys, F. Geth, G. Deconinck, "Optimal power flow in four-wire
   distribution networks: Formulation and benchmarking," *Electric Power
   Systems Research* 213 (2022) 108522.
