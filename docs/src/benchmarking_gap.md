# Why benchmarks matter: the 80% problem

This page explains why distribution optimization needs shared benchmark cases
and problem specifications, and what goes wrong without them. It is for
researchers deciding which test cases to report results on, and for engineers
judging whether a published method will work on their own network.
[Positioning & ecosystem](positioning.md) describes where BMOPFTools sits
among other tools; this page makes the argument behind it.

The view taken here starts from the utility. A distribution utility needs
methods that are reliable, scale to its whole network, apply to every feeder
type it operates, and give results that someone else can reproduce. We think
that demand is reasonable, and that much of the research literature does not
yet meet it.

## The industry bar

A utility operating thousands of feeders cannot adopt a method that works for
most of them. Two failure modes recur.

- **Works for 80% of the networks.** A method developed and tested on
  balanced, three-wire, radial, wye-connected test cases excludes the feeders
  that do not fit that template: four-wire multi-grounded construction,
  delta-connected and split-phase (center-tapped) transformers, single-wire
  earth-return (SWER) lines, meshed and looped LV areas, mid-feeder voltage
  regulators, and secondary networks. Each of these is standard construction
  practice somewhere. For a utility, a tool that cannot import them means a
  second, parallel workflow, and that is a cost.

- **Works 80% of the time.** Linearizations and relaxations of the power-flow
  equations are usually most accurate near the nominal operating point, and
  their error grows under heavy loading and large voltage deviations.
  Taheri, Gupta and Molzahn [[8]](@ref refs-benchmarking), for example, report
  LinDistFlow voltage errors that grow when the load is doubled. Peak events
  are when the utility needs an accurate answer: hosting-capacity limits,
  operating envelopes, and thermal and voltage constraints bind at the
  extremes, not on average. An approximation that is accurate in the hours
  when nothing binds, and unreliable in the events that motivated the study,
  spends its accuracy in the wrong place.

A paper that reports results on a small, balanced, lightly loaded test case
shows neither failure mode. An engineer asked to deploy the method sees both.

## How the gap misleads research

**Datasets that leave out features favor the wrong algorithms.** If the shared
test cases lack neutrals, mutual coupling, a mix of transformer connections,
or realistic loading, methods are ranked on a problem that is easier than the
real one. Kron-reduced three-wire models introduce a measurable error relative
to explicit four-wire models; Claeys, Geth and Deconinck quantify it across
128 real low-voltage networks [[9]](@ref refs-benchmarking). Simplification
choices in LV modeling, such as cable impedances, neutral and grounding
connectivity, and time resolution, change results materially
[[11]](@ref refs-benchmarking).

The IEEE distribution test feeders were created to check that power-flow
software computes correct answers [[2]](@ref refs-benchmarking). The working
group later documented each feeder's design basis so that researchers could
judge whether a given use is appropriate [[3]](@ref refs-benchmarking). The
feeders were not designed as optimization benchmarks, yet much of the
optimization literature relies on them. A 2017 review of publicly available US
test feeders found a shortage of realistic public test systems for algorithm
development [[4]](@ref refs-benchmarking).

The same pattern has appeared in machine learning for OPF. Training and test
sets sampled narrowly around nominal load make learned methods look better
than they are, and "a lack of disciplined dataset creation and benchmarking
prohibits useful comparison among approaches in the literature"
[[13]](@ref refs-benchmarking). Results are also sensitive to how the training
environment and its sampling are designed [[14]](@ref refs-benchmarking).

**Problem specifications that are not written down break replication.** Two
papers that use "the same" feeder rarely solve the same problem. Bounds and
objectives differ, and so do the treatment of the neutral, the source, the
transformer model and the load model, usually without saying so. On the
transmission side, the IEEE PES task force behind PGLib-OPF formed for this
reason: small differences in the AC-OPF formulation and in the network,
generation and load data made published benchmarking studies hard to compare
[[1]](@ref refs-benchmarking). Distribution has a larger modeling space
(phases, wires, grounding, connections) and no counterpart to PGLib-OPF. A
result whose problem cannot be reconstructed from the paper cannot be checked
by anyone else.

**The result is a credibility problem.** The ARPA-E Grid Optimization (GO)
Competition gives this as its motivation: "The vast majority of reports only
test new algorithms on either relatively small-scale power network models,
which often must be heavily modified …, or on proprietary datasets that
inherently cannot be released for wide-spread performance testing"
[[6]](@ref refs-benchmarking). The companion GRID DATA program was funded
because openly available network models did not represent the conditions of
present and future grids, and its aim was to produce open models realistic
enough to test algorithms on [[5]](@ref refs-benchmarking). In both programs a
research funder identified evaluation practice as the bottleneck. FERC staff
papers on the AC optimal power flow (ACOPF) give the industry stakes: decades
after its formulation there was still no fast and reliable method for the full
ACOPF, and small gains in dispatch efficiency are worth billions of dollars
per year [[7]](@ref refs-benchmarking).

Energy research more broadly has reached the same conclusion about itself.
Open data and open software are preconditions for reproducible research, and
the field has been slow to adopt them [[15]](@ref refs-benchmarking), with
little formal guidance on how modeling studies should be carried out and
reported [[16]](@ref refs-benchmarking).

## What aligning would take

The transmission community converged on an open benchmark library (PGLib-OPF
[[1]](@ref refs-benchmarking)), on synthetic cases validated against the
statistics of real grids [[10]](@ref refs-benchmarking), and on competition
problem specifications with the full set of operating constraints
[[6]](@ref refs-benchmarking). The GO Competition overview documents how much
engineering it took for academic methods to solve realistic, fully
constrained cases [[6]](@ref refs-benchmarking).

Distribution needs the same three ingredients, and each is harder to supply.

1. **Open datasets that cover real construction.** Real or realistic feeders
   with four-wire, SWER, split-phase, delta and meshed construction, not only
   the subset that is convenient to model. The datasets that exist each cover
   part of this: ENWL's 128 real UK LV feeders [[12]](@ref refs-benchmarking),
   the CIGRE benchmarks for DER integration [[17]](@ref refs-benchmarking),
   SimBench [[18]](@ref refs-benchmarking), and NREL's SMART-DS synthetic
   distribution systems [[19]](@ref refs-benchmarking). None of them is a
   conductor-level case set prepared for optimization.

2. **Problem specifications stored with the case.** A case must state which
   bounds are active, what the grounding and terminal conventions are, what
   the source model is, and what was assumed where data was missing. If two
   groups can load the same file and solve different problems without
   noticing, the file is not yet a benchmark.

3. **Independent checks.** A published solution should be checkable without
   the author's code: against a simulator, against closed-form results, and
   against constraint residuals recomputed from the network data.

The BMOPF data model and this package work toward these. The
[specification](spec/index.md) states bounds, grounding and terminal
conventions explicitly, in a form that code can check. [`analyze`](analysis.md)
reports a case's modeling convention and the assumptions it can detect, as
coded Findings. The [verification](validation.md) pages check the reference
OPF against OpenDSS, closed-form cases and results reproduced in
PowerModelsDistribution. The [methodology](methodology.md) page describes how
the profiler checks where a case's impedances, defaults and limits came from,
and [case augmentation](augmentation.md) records the basis of every value it
fills in.

## An assumption ledger: context a benchmark must declare

The sections above concern the network representation: wires, connections
and impedances. A second family of assumptions concerns how the problem
around the network is set up: how the input data was acquired, where the
electrical boundary is drawn, and how devices are assumed to behave. These
rarely appear in a paper's list of assumptions, because they enter through the
dataset and the study design rather than through the equations.

For most of them nobody has measured the error they introduce. This section
therefore makes a weaker claim: whether an assumption is acceptable depends on
the study, but it must always be declared. A case whose context is stated can
be replicated even where its data is crude. A case whose context is implicit
is not yet a benchmark.

| Category | Commonly implicit assumption | What a benchmark must declare | Status in BMOPF |
|---|---|---|---|
| Measurement & time | Load snapshots are instantaneous and time-synchronized (smart-meter data is typically 15- or 30-minute *averages*, not synchronized instants) | Acquisition source, averaging window, and synchronization of the demand data | Time-series steps carry optional [time stamps](spec/timeseries.md) |
| Measurement & time | Unbalance is static (IEEE123-style frozen phase allocations, vs. real stochastic per-phase load dynamics) | Whether phase allocation and unbalance are measured, assumed, or synthesized, and over what horizon | Per-phase time-series profiles can be expressed; realistic unbalanced time-series *data* remains scarce |
| Boundary conditions | The upstream grid is an infinite bus (short-circuit ratio and X/R neglected), and the slack is placed at the LV busbar or at the MV side of the transformer without justification | The Thévenin equivalent (or fault level) at the boundary, and *where* the boundary is drawn | Not yet declarable. The spec [source](spec/source.md) is an ideal voltage source with no Thévenin impedance field. [`analyze`](findings.md) has a check for the OpenDSS default fault level (`W.PROV.DSS_DEFAULT_SOURCE_Z`), but it reads a source impedance that current `from_dss` imports do not carry |
| Device behavior | Loads and DERs operate at unity or fixed power factor | The reactive-power model and capability limits of every load and DER | Declarable: loads carry Q setpoints, [IBRs](spec/ibr.md) carry apparent-power and per-conductor current limits |
| Device behavior | Demand has no voltage sensitivity (constant power everywhere, even in MV studies) | The load model (constant power, constant impedance, ZIP, or exponential) for each load | Declarable: the [load spec](spec/load.md) carries ZIP fractions and voltage exponents |
| Problem class | Distributed control coordinates over a perfect, lossless, latency-free communication network | Which problem class the case targets (snapshot OPF, time-series OPF, state estimation, distributed control) and, for distributed control, the communication model | Out of scope for a snapshot OPF model: this is a different problem class that needs its own specification |

None of the first five rows needs new mathematics. Each needs a field in the
data model, which is why a data-model effort can address them. The last row
marks the limit of that approach: some assumptions define a different family
of benchmark, and adding fields to a snapshot network model does not cover
them. Stating which problem classes a case is fit for, and which it says
nothing about, is part of declaring its context.

## A showcase: where the 80% assumptions break

Several tutorials and topic pages in this documentation take a simplification
that holds on standard test feeders and show where it fails on construction
that utilities operate. The table says what each page shows; follow the link
for the numbers and their evidence.

| Simplifying assumption | What the page shows | Page |
|---|---|---|
| Three wires suffice (Kron reduction) | Neutral shift and unbalance are absent from a reduced model, so limits involving them are not seen. The page cites published measurements of the four-wire error rather than computing it | [Line impedance models](tutorial_impedance_models.md) |
| Balanced (transposed) line impedances | On a single-phase PV hosting-capacity case, the balanced and geometry-based models disagree by about one percent, and the page discusses what that size of gap does and does not mean | [Line impedance models](tutorial_impedance_models.md), [Line geometry](tutorial_line_geometry.md) |
| SWER is too unusual to model | A fixed reactor cannot hold the voltage window at both peak demand and light load with PV; an optimally dispatched compensator can | [SWER case study](tutorial_swer.md) |
| One fixed tap suits every load level | The loss-minimizing tap changes with load, which gives a tap schedule | [Tap optimization](tutorial_tap.md) |
| Reactive power is enough to correct unbalance | Reactive-only dispatch cannot balance the case feeder; active power circulation through the converter's DC link can | [D-STATCOM unbalance study](tutorial_statcom.md) |
| A `LOCALLY_SOLVED` status means the result is usable | A solved status does not show that the solution satisfies the network model or that the case is sensible; the page runs independent checks | [Trust but verify](tutorial_trust_but_verify.md), [Bounds & feasibility](bounds/index.md) |
| One operating point represents the day | Over 24 hourly OPFs the power-flow direction reverses at midday and the voltage maximum moves to the PV buses | [Time series on an LV feeder](tutorial_timeseries.md) |

A benchmark suite without these features cannot tell a method that
generalizes from one that only fits its test set.

## [References](@id refs-benchmarking)

1. S. Babaeinejadsarookolaee et al. (IEEE PES Task Force on Benchmarks for
   Validation of Emerging Power System Algorithms), "The Power Grid Library
   for Benchmarking AC Optimal Power Flow Algorithms,"
   [arXiv:1908.02788](https://arxiv.org/abs/1908.02788), 2019/2021.
2. IEEE Distribution Planning Working Group (W. H. Kersting), "Radial
   Distribution Test Feeders," *IEEE Trans. Power Systems* 6(3):975–985, 1991.
   [DOI:10.1109/59.119237](https://doi.org/10.1109/59.119237).
3. K. P. Schneider et al., "Analytic Considerations and Design Basis for the
   IEEE Distribution Test Feeders," *IEEE Trans. Power Systems*
   33(3):3181–3188, 2018.
   [DOI:10.1109/TPWRS.2017.2760011](https://doi.org/10.1109/TPWRS.2017.2760011).
4. F. E. Postigo Marcos et al., "A Review of Power Distribution Test Feeders
   in the United States and the Need for Synthetic Representative Networks,"
   *Energies* 10(11):1896, 2017.
   [DOI:10.3390/en10111896](https://doi.org/10.3390/en10111896).
5. ARPA-E, "GRID DATA: Generating Realistic Information for the Development
   of Distribution and Transmission Algorithms,"
   [program page](https://arpa-e.energy.gov/programs-and-initiatives/view-all-programs/grid-data), 2016;
   Pacific Northwest National Laboratory,
   ["Realistic data needed to evolve 21st century power grid"](https://www.pnnl.gov/news-media/realistic-data-needed-evolve-21st-century-power-grid),
   news release, 25 January 2016.
6. ARPA-E Grid Optimization Competition,
   ["About the Competition"](https://gocompetition.energy.gov/about-competition);
   I. Aravena et al., "Recent Developments in Security-Constrained AC Optimal
   Power Flow: Overview of Challenge 1 in the ARPA-E Grid Optimization
   Competition," *Operations Research* 71(6):1997–2014, 2023.
   [DOI:10.1287/opre.2022.0315](https://doi.org/10.1287/opre.2022.0315)
   ([arXiv:2206.07843](https://arxiv.org/abs/2206.07843)).
7. M. B. Cain, R. P. O'Neill, A. Castillo, "History of Optimal Power Flow and
   Formulations," FERC Staff Technical Paper, 2012 (revised 2013).
   [PDF](https://www.ferc.gov/sites/default/files/2020-05/acopf-1-history-formulation-testing.pdf).
8. B. Taheri, R. K. Gupta, D. K. Molzahn, "Optimizing Parameters of the
   LinDistFlow Power Flow Approximation for Distribution Systems," 2024
   (revised 2025). [arXiv:2404.05125](https://arxiv.org/abs/2404.05125).
9. S. Claeys, F. Geth, G. Deconinck, "Optimal power flow in four-wire
   distribution networks: Formulation and benchmarking," *Electric Power
   Systems Research* 213:108522, 2022.
   [DOI:10.1016/j.epsr.2022.108522](https://doi.org/10.1016/j.epsr.2022.108522)
   ([arXiv:2204.08126](https://arxiv.org/abs/2204.08126)).
10. A. B. Birchfield et al., "Grid Structural Characteristics as Validation
    Criteria for Synthetic Networks," *IEEE Trans. Power Systems*
    32(4):3258–3265, 2017.
    [DOI:10.1109/TPWRS.2016.2616385](https://doi.org/10.1109/TPWRS.2016.2616385).
11. A. J. Urquhart, "Accuracy of Low Voltage Electricity Distribution Network
    Modelling," PhD thesis, Loughborough University, 2016.
    [hdl:2134/21799](https://hdl.handle.net/2134/21799).
12. Electricity North West / University of Manchester, "Low Voltage Network
    Solutions" (Low Carbon Networks Fund project; 128 real UK LV feeders in
    25 networks, published as OpenDSS models), 2012–2014.
    [Project page](https://www.enwl.co.uk/lvns).
13. T. Joswig-Jones, K. Baker, A. S. Zamzam, "OPF-Learn: An Open-Source
    Framework for Creating Representative AC Optimal Power Flow Datasets,"
    IEEE ISGT 2022. [arXiv:2111.01228](https://arxiv.org/abs/2111.01228).
14. T. Wolgast, A. Nieße, "Learning the Optimal Power Flow: Environment
    Design Matters," *Energy and AI* 17:100410, 2024.
    [DOI:10.1016/j.egyai.2024.100410](https://doi.org/10.1016/j.egyai.2024.100410)
    ([arXiv:2403.17831](https://arxiv.org/abs/2403.17831)).
15. S. Pfenninger, J. DeCarolis, L. Hirth, S. Quoilin, I. Staffell, "The
    importance of open data and software: Is energy research lagging
    behind?" *Energy Policy* 101:211–215, 2017.
    [DOI:10.1016/j.enpol.2016.11.046](https://doi.org/10.1016/j.enpol.2016.11.046).
16. J. DeCarolis et al., "Formalizing best practice for energy system
    optimization modelling," *Applied Energy* 194:184–198, 2017.
    [DOI:10.1016/j.apenergy.2017.03.001](https://doi.org/10.1016/j.apenergy.2017.03.001).
17. CIGRE Task Force C6.04.02, "Benchmark Systems for Network Integration of
    Renewable and Distributed Energy Resources," Technical Brochure 575,
    CIGRE, 2014.
18. S. Meinecke et al., "SimBench — A Benchmark Dataset of Electric Power
    Systems to Compare Innovative Solutions Based on Power Flow Analysis,"
    *Energies* 13(12):3290, 2020.
    [DOI:10.3390/en13123290](https://doi.org/10.3390/en13123290).
19. V. Krishnan, B. Palmintier et al., "SMART-DS: Synthetic Models for
    Advanced, Realistic Testing: Distribution Systems and Scenarios,"
    presentation NREL/PR-5D00-68764, FERC technical conference, 2017.
    [OSTI:1375108](https://www.osti.gov/biblio/1375108).

## Further reading

D. K. Molzahn and I. A. Hiskens's survey of power-flow relaxations and
approximations ([open PDF](https://molzahn.github.io/pubs/molzahn_hiskens-fnt2019.pdf))
describes where and why approximations of the power-flow equations lose
accuracy. It is a good starting point for choosing a formulation deliberately,
the theme of [Line impedance models](tutorial_impedance_models.md).
