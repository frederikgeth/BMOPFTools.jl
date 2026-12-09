# Verification design

This page is for readers who want to judge what a passing test in this
suite means, and for anyone designing tests of their own. It explains which
questions the suite asks of the engine, where expected values come from, and
the rules a fixture follows so that a passing test means something. The evidence itself is on
[Circuit equations and external comparisons](circuit_equations.md) and
[Operating limits and dispatch](limits_dispatch.md); what is missing is on
[Coverage, discrepancies and reproduction](coverage.md).

## Three questions

Every distribution-OPF engine has to answer three questions. The suite treats
them separately, because evidence for one says nothing about the others.

1. **Is the solution a power flow of the implemented equations?** Do the solved
   voltages and currents satisfy Kirchhoff's laws and the component models?
   The suite compares node voltages and primitive admittances with OpenDSS on
   small fixtures. The same check is available for your own solved cases by
   [projecting an OPF dispatch onto a determined power
   flow](../solution_projection.md).
2. **Does the optimizer reach a known or external dispatch?** Given the
   objective and the bounds, does it reach a hand-derived optimum, the values
   PowerModelsDistribution's own tests assert, or a reproduction in
   PowerModelsDistribution? Agreement with another implementation is
   comparative evidence, not a certificate of global optimality.
3. **Does each limit encode the quantity it is named for?** The engine's
   variables are rectangular, so most limits are not bounds on a variable, and
   OpenDSS, which has no limits, cannot exercise them. Each limit is driven
   onto its bound and the limited quantity recomputed independently.

The accuracy of the network physics matters more than any single objective,
as stated in [the OPF formulation](../opf.md). The suite therefore samples
component models across isolated fixtures, checks a smaller set of optima, and
records what it does not cover. It does not claim exhaustive coverage of every
parameter combination.

## Kinds of evidence and where the expected value comes from

The [evidence matrix](@ref validation-matrix) classifies evidence by kind. The
kinds correspond to categories that the verification-and-validation literature
uses, and the correspondence says what each kind can and cannot show.

| Kind in the matrix | Established term | What it can show | What it cannot |
|---|---|---|---|
| Closed form | analytical verification (ASHRAE Standard 140); a specified oracle | correctness on the fixture | anything beyond the fixture's simplifications |
| Equation | a derived oracle: an equation or conservation law recomputed by another route | the solution satisfies what the specification says | that the specification is right |
| OpenDSS | comparative testing; a pseudo-oracle, as in differential testing | that two implementations of deliberately aligned equations agree | which of the two is right, or that the equations suit a real feeder |
| Other tool | comparative testing against stored results | agreement with that tool's version and formulation | the same as above, and nothing about later versions |
| Invariance | a metamorphic relation (Segura et al. 2016) | consistency under a transformation with known effect | an error both sides of the transformation share |
| Published | comparison with a published value | reproduction of a reported result | more than the publication specifies |
| Empirical | empirical validation against measurements | that the model represents the physical system | — no component has such evidence here |

In the terms of Oberkampf and Roy (2010), nearly all of
this suite is **code verification** (is the implementation faithful to the
mathematical model?) and **code-to-code comparison**. **Validation** in their
sense, comparison with measurements of the physical system, is the empirical
column, and it is empty. "Validation" in this documentation is therefore used
in its looser sense; the evidence matrix states the distinction cell by cell.

An entry in the empirical column would have to state four things to mean
anything: the **intended use** the model is validated for (for example,
voltage-limit screening of LV feeders), the **operating domain** the
measurements cover (loading, unbalance, earthing arrangement), the
**measured observable** (which voltages or currents, at which terminals, with
which reference), and the **uncertainty** of the measurement and of the model
inputs it was compared against. A match without these is an anecdote.

Each check can also record **where its expected value comes from**: derived
(a closed form, or the limit itself), recomputed live by a reference tool at
test time, stored from another tool or a publication, or this package's own
earlier output. The last is a regression, not evidence of correctness, and the
repository rules forbid pasting the code under test's output in as an expected
value.

## Design rules

### [Choose the reference by the claim](@id Prefer-an-independent-oracle)

No kind of reference is strongest for every claim. The choice follows from what
the test is meant to establish:

1. **A closed-form circuit** is the strongest reference when it isolates the
   behavior exactly: the expected value is derived, not borrowed, and no
   second implementation can share the error. The two-bus resistive feeder,
   the binding limit recomputed from the primal, and the reconstructed line
   currents of W1 are of this kind.
2. **A second engine** is the right reference when the claim concerns a richer
   circuit than a closed form can hold (a transformer bank with a delta
   winding, a four-wire feeder with unbalanced loads), or concerns an
   interchange convention, such as how a nameplate or a deck is read.
   OpenDSS plays this part here.
3. **Internal consistency** (per unit against SI, a conservation law) is a
   supplement. It is blind to an error that both sides share: a wrong coil
   count, a missing conductor, a constraint applied to the wrong terminal.

Several fixtures were written for a defect of the last kind found in a review
of the engine, and are held against OpenDSS for that reason (the daggered decks
in the [fixture table](circuit_equations.md#What-the-cases-isolate)). Fixes with
no OpenDSS counterpart at snapshot level (the DC network, `ibr` control
laws, the feasibility-slack metric) rest on closed-form and power-balance
oracles in `test/opf_review_regression_tests.jl`.

A single external oracle has a known weakness: when two programs disagree, the
comparison alone does not say which is right, and independently written
programs can share a convention or a misreading of the same input. Where a
comparison runs through this package's importer, an error in the importer can
reach both sides. The evidence records state what the two sides of each
comparison share.

### Build each fixture against a named wrong answer

A fixture earns its place by giving two plausible interpretations of an
engineering quantity different answers. A generic feeder solve can converge,
balance its power, and still hide such an error. Each fixture therefore
isolates one modeling concern, so that a failure points at the responsible
component, and is loaded hard enough that the concern matters. A network that
sits at 1 pu has nothing for a model error to perturb. In OpenDSS's solution
of the committed decks, the lowest phase voltage of the line and load decks
is 5–11 % below the source voltage. After the turns ratio, it is 2–5 % below
nominal on the single-phase and Dy transformer decks, and about 1–2 % on the
split-phase decks. The multi-winding transformer decks are loaded lightly,
under 1 %, so their voltage comparison constrains the winding impedances
less than a primitive-admittance comparison does.

Where the fixture's purpose is to tell two readings apart, the suite runs the
wrong reading as a control and asserts that it lands elsewhere. The [evidence
records](@ref evidence-records) give examples. One of them shows why the
control is needed: on the unequal-kVA three-winding transformer the importer's
reading agrees with OpenDSS within 0.7 mV and the other reading within
0.14 V. At the 2 V tolerance this comparison carried until December 2026,
both passed; the voltages could tell the readings apart, but the tolerance
did not. The control is what showed it. At the current tolerance the voltage
comparison rejects the other reading too, and the primitive-admittance
comparison misses it by more than 1e-3 relative, against 1e-6 for the
importer's reading.

### Recompute by another route

A test that reads back the expression of the constraint it tests cannot find
an error in that expression. Limit tests therefore rebuild the limited
quantity from the primal solution by an independent route: magnitudes from
`vr` and `vi`, angles with `atan2`, sequence components with an explicit
Fortescue matrix, line currents from terminal voltages, impedance and shunt.
The same applies to equation evidence: a specification equation is evaluated
on the solved point, not taken from the model that produced it. See [the
method](limits_dispatch.md#The-method:-bind,-then-recompute-from-the-primal).

### Align the reference, not the answer

OpenDSS defaults differ from the mathematical model this package solves: its
source has an internal impedance, its constant-power loads change law outside
a voltage band, and its convergence tolerance is loose. The comparison decks
override these so that both tools evaluate the same intended equations
([the settings](circuit_equations.md#Aligning-the-OpenDSS-reference-with-the-BMOPF-model)).
Nothing is changed to make a result agree. A remaining mismatch is triaged as
an implementation difference, a conversion difference or incomplete
convergence, and the reference solve must itself have converged, including
after every re-solve at a new operating point.

### State what a tolerance accepts

A tolerance says what the comparison accepts, not what it would reject. The
named tolerances, and what sets each of them, are in `test/tolerances.jl` and
[Test tolerances](../dev/style_guide.md#Test-tolerances). Two consequences
matter here:

- `isapprox` passes when the error is at most
  `max(atol, rtol · max(|V_ref|, |V|))`, so the relative part binds on every
  node above `atol/rtol`, and the absolute part, in volts, binds near zero.
  The [tolerance table](circuit_equations.md#Tolerances-and-their-rationale)
  gives the observed and allowed error per class of fixture.
- Whether a tolerance would reject a particular wrong model is a separate
  question. The suite answers it with controls and with comparisons of
  primitive matrices, not with the size of the tolerance.

### Compare every node

A comparison is only as strong as the set of nodes it requires. The reference
decides which nodes must be observed. Every node is required whatever its
voltage, a neutral at 0 V included, and only the earth reference and terminals
the network declares bonded to earth are excluded, by name. A node map must be
complete and one-to-one: two values that agree do not establish that they
belong to the same terminal.

## What the evidence establishes

Agreement with OpenDSS shows that two implementations of deliberately aligned
equations agree. Closed-form fixtures show correctness on those restricted
cases. Neither is empirical validation against field
measurements, nor proof that a chosen load, source or grounding model suits a
particular real feeder; for transformer modeling assumptions see Dugan
(2003). A successful local solve of a nonconvex problem is
not a certificate of global optimality.

## Related practice

- **Building simulation.** ASHRAE Standard 140 combines analytical tests with
  closed-form solutions, comparative tests between programs, and empirical
  tests against measured data, and leans on the first two because
  validation-grade measurements are scarce (ASHRAE Standard 140). The
  evidence kinds above follow the same division.
- **Nuclear thermal-hydraulics.** The OECD/NEA CSNI code validation matrices
  organize test data by phenomenon and separate *separate-effects* tests from
  *integral* tests (OECD/NEA CSNI). The small single-concern fixtures here
  play the part of separate-effects tests; a whole-feeder comparison would be
  an integral test.
- **Testing without an oracle.** Software testing calls the difficulty of
  knowing the right output the oracle problem (Weyuker 1982; Barr et al. 2015). A second implementation is a pseudo-oracle, and a
  relation that must hold under a transformation is a metamorphic relation
  (Segura et al. 2016).
- **Power-system software.** The IEEE distribution test feeders were designed
  with stated intended uses (Schneider et al. 2018).
  PowerModelsDistribution compared its AC power flow with OpenDSS on whole
  feeders (Fobes et al. 2020). Power Grid Model documents its
  per-component comparisons with stated tolerances and known modeling
  differences (Power Grid Model).

## [References](@id refs-verification-design)

- **ASHRAE Standard 140.** ANSI/ASHRAE Standard 140-2023, *Method of Test for Evaluating
  Building Performance Simulation Software*. R. Judkoff, J. Neymark, "Model
  validation and testing: the methodological foundation of ASHRAE Standard
  140," *ASHRAE Transactions* 112(2) (2006) 367–376,
  [OSTI 942081](https://www.osti.gov/biblio/942081).
- **Barr et al. 2015.** E. T. Barr, M. Harman, P. McMinn, M. Shahbaz, S. Yoo, "The oracle
  problem in software testing: a survey," *IEEE Trans. Software Engineering*
  41(5) (2015) 507–525, doi:10.1109/TSE.2014.2372785.
- **OECD/NEA CSNI.** OECD Nuclear Energy Agency, *CSNI Code Validation Matrix*,
  <https://www.oecd-nea.org/jcms/pl_25369/csni-code-validation-matrix>.
- **Dugan 2003.** R. C. Dugan, "A perspective on transformer modeling for
  distribution system analysis," *IEEE PES General Meeting*, 2003, 114–119,
  doi:10.1109/PES.2003.1267146.
- **Fobes et al. 2020.** D. M. Fobes, S. Claeys, F. Geth, C. Coffrin,
  "PowerModelsDistribution.jl: An open-source framework for exploring
  distribution power flow formulations," *Electric Power Systems Research*
  189 (2020) 106664, doi:10.1016/j.epsr.2020.106664.
- **Oberkampf and Roy 2010.** W. L. Oberkampf, C. J. Roy, *Verification and Validation
  in Scientific Computing*, Cambridge University Press, 2010.
- **Power Grid Model.** Power Grid Model, *Model validation*,
  <https://power-grid-model.readthedocs.io/en/stable/user_manual/model-validation.html>.
- **Schneider et al. 2018.** K. P. Schneider et al., "Analytic considerations and design
  basis for the IEEE distribution test feeders," *IEEE Trans. Power Systems*
  33(3) (2018) 3181–3188, doi:10.1109/TPWRS.2017.2760011.
- **Segura et al. 2016.** S. Segura, G. Fraser, A. B. Sánchez, A. Ruiz-Cortés, "A survey
  on metamorphic testing," *IEEE Trans. Software Engineering* 42(9) (2016)
  805–824, doi:10.1109/TSE.2016.2532875.
- **Weyuker 1982.** E. J. Weyuker, "On testing non-testable programs," *The
  Computer Journal* 25(4) (1982) 465–470, doi:10.1093/comjnl/25.4.465.
