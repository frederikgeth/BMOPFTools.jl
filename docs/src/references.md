# [Bibliography](@id refs)

This is the numbered bibliography for pages that cite a reference as
"ref. N" with a link here, or as a bare "[N]" with a note pointing here.

Other pages keep their own numbered lists, so a number means a different
source on each of them. Those pages end with a References section; the
[specification references](spec/references.md) and the
[bounds & feasibility references](bounds/references.md) are separate pages.

1. M. Deakin, A. Pandey, F. Geth, *Mathematical Model and Data Model for
   Up-To-Four-Wire Distribution System OPF*, IEEE Task Force on
   Benchmarking Multiconductor OPF for Distribution Systems, draft V0.2, 2026.
2. F. Geth, A. C. Chapman, R. Heidari, J. Clark, "Considerations and design
   goals for unbalanced optimal power flow benchmarks," *Electric Power
   Systems Research* 235 (2024) 110646.
3. F. Geth, F. Pacaud, R. Heidari, "Solving Three-Phase Distribution OPF
   with Nonlinear Programming," *PSCC 2026*, Limassol.
4. J. R. Carson, "Wave propagation in overhead wires with ground return,"
   *Bell System Technical Journal* 5 (1926) 539–554.
5. W. H. Kersting, *Distribution System Modeling and Analysis*, CRC Press, 2002.
6. S. Claeys, F. Geth, G. Deconinck, "Optimal power flow in four-wire
   distribution networks: Formulation and benchmarking," *Electric Power
   Systems Research* 213 (2022) 108522.
7. F. Geth, R. Heidari, A. Koirala, "Computational analysis of impedance
   transformations for four-wire power networks with sparse neutral
   grounding," *Proc. ACM e-Energy '22*, 2022, 105–113.
8. R. Heidari, F. Geth, S. Claeys, *Four-wire low voltage power network
   dataset*, CSIRO Data Collection, 2024, doi:10.25919/jaae-vc35; original
   data: ENWL *Low Voltage Network Solutions* project (LCNF closedown
   report, 2014); cable impedances: A. J. Urquhart, M. Thomson, *Cable
   Impedance Data*, figshare, 2019.
9. R. C. Dugan, T. E. McDermott, "An open source platform for collaborating
   on smart grid research," *Proc. IEEE PES General Meeting*, 2011; EPRI
   OpenDSS documentation, incl. *Modeling Regulators as Autotransformers*.
10. F. Dörfler, F. Bullo, "Kron reduction of graphs with applications to
    electrical networks," *IEEE Trans. Circuits and Systems I* 60 (2013)
    150–163.
11. F. Zhang (ed.), *The Schur Complement and Its Applications*, Springer,
    2005 (incl. D. Carlson, T. L. Markham, "Schur complements of diagonally
    dominant matrices," *Czech. Math. J.* 29 (1979) for the M-matrix
    closure).
12. M. Bazrafshan, N. Gatsis, "Comprehensive modeling of three-phase
    distribution systems via the bus admittance matrix," *IEEE Trans. Power
    Systems* 33 (2018) 2015–2029.
13. S. Babaeinejadsarookolaee et al., "The power grid library for
    benchmarking AC optimal power flow algorithms," arXiv:1908.02788, 2019.
14. F. Geth, M. Vanin, D. Van Hertem, "Data quality challenges in existing
    distribution network datasets," *CIRED 2023*, Rome.
15. D. M. Fobes, S. Claeys, F. Geth, C. Coffrin, "PowerModelsDistribution.jl:
    An open-source framework for exploring distribution power flow
    formulations," *Electric Power Systems Research* 189 (2020) 106664;
    arXiv:2004.10081.
16. R. C. Dugan, "A Perspective on Transformer Modeling for Distribution
    System Analysis," *Proc. IEEE PES General Meeting*, 2003, pp. 114–119
    (the case for solving in actual values rather than per-unit; cites
    H. W. Dommel, *EMTP Theory Book*, 2nd ed., App. IV, on per-unit
    obsolescence for computer solution of unbalanced networks).
17. W. H. Kersting, "The Whys of Distribution System Analysis," *Proc. IEEE
    Rural Electric Power Conference (REPC)*, 2010 (why the transmission
    assumptions of transposed lines and balanced loading — and hence the
    positive-sequence/symmetrical-component model — do not transfer to
    distribution; worked IEEE 13-node examples of non-transposed-line and
    neutral/ground-current effects).
18. A. Wächter, L. T. Biegler, "On the implementation of an interior-point
    filter line-search algorithm for large-scale nonlinear programming,"
    *Mathematical Programming* 106 (2006) 25–57 (Ipopt; the solver's
    initialization, barrier updates and stopping tests are scale-sensitive,
    and it applies gradient-norm scaling because good scaling cannot be
    inferred in general).
19. J. D. Hogg, J. A. Scott, *On the effects of scaling on the performance
    of Ipopt*, STFC Rutherford Appleton Laboratory technical report
    RAL-TR-2013-P-001, 2013; arXiv:1301.7283 (the benefit of scaling a
    nonlinear program is problem-dependent, not universal).
20. S. A. Sadat, K. Kim, "Numerical Performance of Different Formulations for
    Alternating Current Optimal Power Flow," *Proc. IEEE PES ISGT*, 2021;
    arXiv:2107.07700 (IPM numerical performance on AC-OPF is strongly
    formulation-dependent).
21. M. D. Wilkinson et al., "The FAIR Guiding Principles for scientific data
    management and stewardship," *Scientific Data* 3 (2016) 160018 (Interoperable
    and Reusable data require shared vocabularies and recorded provenance, not
    raw dumps).
22. H. Wickham, "Tidy Data," *Journal of Statistical Software* 59 (10) (2014)
    1–23 (data is usually organized for ease of entry rather than analysis;
    standardizing the mapping of semantics to representation is what makes
    reliable, composable tooling possible).
23. IEC 61968-11:2013, *Application integration at electric utilities — System
    interfaces for distribution management — Part 11: Common Information Model
    (CIM) extensions for distribution*; the network "wires model" represents
    connectivity through explicit `Terminal` and `ConnectivityNode` objects (the
    structure OpenDSS leaves implicit). See also the OpenDSS CIM100 export of
    ref. 9 above.
24. F. Wiese et al., "Open Power System Data — Frictionless data for electricity
    system modelling," *Applied Energy* 236 (2019) 401–409 (a validated,
    schema-checked, reproducible path from raw data to results for energy-system
    modeling).
25. L. Moreau, P. Missier (eds.), *PROV-DM: The PROV Data Model*, W3C
    Recommendation, 2013 (provenance as the mechanism that makes a non-identity
    transformation trustworthy; validity is itself defined via a normalization
    process).
26. D. K. Molzahn, B. C. Lesieutre, C. L. DeMarco, "Approximate Representation of
    ZIP Loads in a Semidefinite Relaxation of the OPF Problem," *IEEE Trans.
    Power Syst.* 29 (4) (2014) 1864–1865 (a constant-impedance load is a shunt
    admittance `Sⱼ/|Vⱼ|²`; the load/shunt identity is a modeling choice, not a
    physical one).
27. H. J. Kim et al., "A Comprehensive Review of Practical Issues for
    Interoperability Using the Common Information Model in Smart Grids,"
    *Energies* 13 (6) (2020) 1435 (CIM as an asset-first, object-identity model
    for semantic interoperability and data exchange).
28. B. Bahrani et al., "Grid-Forming Inverter-Based Resource Research Landscape:
    Understanding the Key Assets for Renewable-Rich Power Systems," *IEEE Power &
    Energy Magazine* 22 (2) (2024) 18–29 (inverter-based resources as an asset class
    distinct from synchronous generators: capability-limited, without inertia,
    and defined by their controls).
29. R. Yan, Y. Li, T. K. Saha, L. Wang, M. I. Hossain, "Modeling and Analysis of
    Open-Delta Step Voltage Regulators for Unbalanced Distribution Network With
    Photovoltaic Power Generation," *IEEE Transactions on Smart Grid* 9 (3)
    (2018) 2224–2234, doi:10.1109/TSG.2016.2609440.
30. D. K. Molzahn, B. C. Lesieutre, C. L. DeMarco, "A Sufficient Condition for
    Global Optimality of Solutions to the Optimal Power Flow Problem," *IEEE
    Transactions on Power Systems* 29 (2) (2014) 978–979,
    doi:10.1109/TPWRS.2013.2288009. Implemented as `testGlobalOpt` in the
    MATPOWER Extras `sdp_pf` package (ref. 49).
31. D. K. Molzahn, B. C. Lesieutre, C. L. DeMarco, "A Sufficient Condition for
    Power Flow Insolvability With Applications to Voltage Stability Margins,"
    *IEEE Transactions on Power Systems* 28 (3) (2013) 2592–2601,
    doi:10.1109/TPWRS.2012.2233765.
32. A. Barzegar, D. K. Molzahn, R. Su, "A method for quickly bounding the
    optimal objective value of an OPF problem using a semidefinite relaxation
    and a local solution," *Electric Power Systems Research* 177 (2019) 105954,
    doi:10.1016/j.epsr.2019.105954.
33. S. Xu, R. Ma, D. K. Molzahn, H. Hijazi, C. Josz, "Verifying Global
    Optimality of Candidate Solutions to Polynomial Optimization Problems using
    a Determinant Relaxation Hierarchy," in *Proc. 60th IEEE Conference on
    Decision and Control (CDC)*, 2021, doi:10.1109/CDC45484.2021.9683608
    (preprint arXiv:2101.00621).
34. G. Qiu, M. Tanneau, P. Van Hentenryck, "Dual Conic Proxy for Semidefinite
    Relaxation of AC Optimal Power Flow," arXiv:2502.06978, 2025.
35. J. Lavaei, S. H. Low, "Zero Duality Gap in Optimal Power Flow Problem,"
    *IEEE Transactions on Power Systems* 27 (1) (2012) 92–107,
    doi:10.1109/TPWRS.2011.2160974.
36. W. A. Bukhsh, A. Grothey, K. I. M. McKinnon, P. A. Trodden, "Local
    Solutions of the Optimal Power Flow Problem," *IEEE Transactions on Power
    Systems* 28 (4) (2013) 4780–4788, doi:10.1109/TPWRS.2013.2274577.
37. F. Zhou, S. H. Low, "Conditions for Exact Convex Relaxation and No Spurious
    Local Optima," *IEEE Transactions on Control of Network Systems* 9 (3)
    (2022) 1468–1480, doi:10.1109/TCNS.2021.3112758.
38. A. Neumaier, O. Shcherbina, "Safe bounds in linear and mixed-integer linear
    programming," *Mathematical Programming* 99 (2) (2004) 283–296,
    doi:10.1007/s10107-003-0433-3.
39. C. Jansson, D. Chaykin, C. Keil, "Rigorous Error Bounds for the Optimal
    Value in Semidefinite Programming," *SIAM Journal on Numerical Analysis*
    46 (1) (2008) 180–200, doi:10.1137/050622870.
40. J. J. Moré, D. C. Sorensen, "Computing a Trust Region Step," *SIAM Journal
    on Scientific and Statistical Computing* 4 (3) (1983) 553–572,
    doi:10.1137/0904038.
41. I. Pólik, T. Terlaky, "A Survey of the S-Lemma," *SIAM Review* 49 (3)
    (2007) 371–418, doi:10.1137/S003614450444614X.
42. S. M. Rump, "Verification of Positive Definiteness," *BIT Numerical
    Mathematics* 46 (2) (2006) 433–452, doi:10.1007/s10543-006-0056-1.
43. N. J. Higham, *Accuracy and Stability of Numerical Algorithms*, 2nd ed.,
    SIAM, 2002, doi:10.1137/1.9780898718027.
44. P. Belotti, S. Cafieri, J. Lee, L. Liberti, "Feasibility-Based Bounds
    Tightening via Fixed Points," in *Combinatorial Optimization and
    Applications (COCOA 2010)*, Lecture Notes in Computer Science, Springer,
    2010, 65–76, doi:10.1007/978-3-642-17458-2_7.
45. R. B. Kearfott, "On proving existence of feasible points in equality
    constrained optimization problems," *Mathematical Programming* 83 (1998)
    89–100, doi:10.1007/BF02680551.
46. S. Elloumi, A. Lambert, B. Neveu, G. Trombettoni, "Global solution of
    quadratic problems using interval methods and convex relaxations,"
    *Journal of Global Optimization* 91 (2) (2025) 331–353,
    doi:10.1007/s10898-024-01370-8.
47. T. A. Davis, "Algorithm 915, SuiteSparseQR: Multifrontal multithreaded
    rank-revealing sparse QR factorization," *ACM Transactions on Mathematical
    Software* 38 (1) (2011), doi:10.1145/2049662.2049670.
48. S. Boyd, L. Vandenberghe, *Convex Optimization*, Cambridge University
    Press, 2004 (Chapter 5, duality).
49. R. D. Zimmerman, C. E. Murillo-Sánchez, R. J. Thomas, "MATPOWER:
    Steady-State Operations, Planning, and Analysis Tools for Power Systems
    Research and Education," *IEEE Transactions on Power Systems* 26 (1) (2011)
    12–19, doi:10.1109/TPWRS.2010.2051168; the `sdp_pf` Extras package by
    D. K. Molzahn provides `testGlobalOpt` (ref. 30) and `insolvablepf`
    (ref. 31); source at <https://github.com/MATPOWER/mx-sdp_pf> (3-clause
    BSD license).
50. D. K. Molzahn, I. A. Hiskens, "A Survey of Relaxations and Approximations
    of the Power Flow Equations," *Foundations and Trends in Electric Energy
    Systems* 4 (1–2) (2019) 1–221, doi:10.1561/3100000012.
51. D. K. Molzahn, I. A. Hiskens, "Moment-Based Relaxation of the Optimal
    Power Flow Problem," in *Proc. Power Systems Computation Conference
    (PSCC)*, 2014 (preprint arXiv:1312.1992).
52. C. Coffrin, H. L. Hijazi, P. Van Hentenryck, "The QC Relaxation: A
    Theoretical and Computational Study on Optimal Power Flow," *IEEE
    Transactions on Power Systems* 31 (4) (2016) 3008–3018,
    doi:10.1109/TPWRS.2015.2463111.
53. D. T. Phan, "Lagrangian Duality and Branch-and-Bound Algorithms for
    Optimal Power Flow," *Operations Research* 60 (2) (2012) 275–285,
    doi:10.1287/opre.1110.1036.
54. H. Nagarajan, M. Lu, S. Wang, R. Bent, K. Sundar, "An adaptive,
    multivariate partitioning algorithm for global optimization of nonconvex
    programs," *Journal of Global Optimization* 74 (2019) 639–675,
    doi:10.1007/s10898-018-00734-1 (the Alpine.jl solver).
55. S. Gopinath, H. L. Hijazi, T. Weisser, H. Nagarajan, M. Yetkin, K. Sundar,
    R. W. Bent, "Proving global optimality of ACOPF solutions," *Electric
    Power Systems Research* 189 (2020) 106688,
    doi:10.1016/j.epsr.2020.106688.
56. J. J. Moré, "Generalizations of the trust region problem," *Optimization
    Methods and Software* 2 (3–4) (1993) 189–209,
    doi:10.1080/10556789308805542.
57. V. Jeyakumar, A. M. Rubinov, Z. Y. Wu, "Non-convex quadratic minimization
    problems with quadratic constraints: global optimality conditions,"
    *Mathematical Programming* 110 (3) (2007) 521–541,
    doi:10.1007/s10107-006-0012-5.
58. C. Jansson et al., *VSDP: Verified SemiDefinite-quadratic-linear
    Programming*, a MATLAB/GNU Octave toolbox implementing the bounds of
    ref. 39 (requires the INTLAB interval toolbox),
    <https://vsdp.github.io>.
59. W. Cook, T. Koch, D. E. Steffy, K. Wolter, "A hybrid branch-and-bound
    approach for exact rational mixed-integer programming," *Mathematical
    Programming Computation* 5 (2013) 305–344, doi:10.1007/s12532-013-0055-6.
60. C. S. Adjiman, S. Dallwig, C. A. Floudas, A. Neumaier, "A global
    optimization method, αBB, for general twice-differentiable constrained
    NLPs — I. Theoretical advances," *Computers & Chemical Engineering*
    22 (9) (1998) 1137–1158.
61. W. Zhang, K. Kim, V. M. Zavala, "On the Tightness of the Lagrangian Dual
    Bound for Alternating Current Optimal Power Flow," *2022 IEEE Power &
    Energy Society General Meeting (PESGM)*, 2022, pp. 1–5,
    doi:10.1109/PESGM48719.2022.9917169.
62. IEC 60076-1:2011, *Power transformers — Part 1: General*.
63. IEC 60076-8:1997, *Power transformers — Part 8: Application guide*.
64. IEC 60076-5:2006, *Power transformers — Part 5: Ability to withstand
    short circuit*.
65. IEC 60076-7:2005, *Power transformers — Part 7: Loading guide for
    oil-immersed power transformers*.
66. IEC/IEEE 60076-21:2011 (IEEE Std C57.15-2009), *Power transformers —
    Part 21: Standard requirements, terminology, and test code for
    step-voltage regulators*.
67. IEEE Std C57.12.00-2021, *IEEE Standard for General Requirements for
    Liquid-Immersed Distribution, Power, and Regulating Transformers*.
68. IEEE Std C57.12.70-2020, *IEEE Standard for Standard Terminal Markings and
    Connections for Distribution and Power Transformers*.
69. J. H. Harlow (ed.), *Electric Power Transformer Engineering*, 3rd ed., CRC
    Press, 2012.
70. C. Álvarez-Mariño, F. de León, X. M. López-Fernández, "Equivalent circuit
    for the leakage inductance of multiwinding transformers: unification of
    terminal and duality models," *IEEE Transactions on Power Delivery* 27 (1)
    (2012) 353–361.
71. ENTSO-E, *Phase Shift Transformers Modelling*, 2014.
72. F. Geth, *Transformer Modeling from Tests: What Measurements Can and
    Cannot Identify*, review draft 0.1.0-rc1, 2026,
    <https://frederikgeth.github.io/transformer-testing-tutorial/>.
73. C. C. Lin, L. A. Segel, *Mathematics Applied to Deterministic Problems in
    the Natural Sciences*, SIAM Classics in Applied Mathematics 1, 1988,
    ch. 6 (scaling: nondimensionalize with reference magnitudes chosen from
    what is known about the problem, so that the scaled unknowns are of order
    one).
74. P. E. Gill, W. Murray, M. H. Wright, *Practical Optimization*, Academic
    Press, 1981, Sec. 8.7 (scaling of variables by a diagonal transformation
    built from their expected magnitudes or bounds; scaling of constraints).
75. J. D. Glover, T. J. Overbye, M. S. Sarma, *Power System Analysis and
    Design*, 6th ed., Cengage, 2017, ch. 3 (the per-unit system with one
    power base on both sides of a transformer and voltage bases in the turns
    ratio, so that per-unit quantities do not change when referred across
    it).
76. D. Ruiz, *A scaling algorithm to equilibrate both rows and columns norms
    in matrices*, Rutherford Appleton Laboratory technical report
    RAL-TR-2001-034, 2001.
77. B. Stellato, G. Banjac, P. Goulart, A. Bemporad, S. Boyd, "OSQP: an
    operator splitting solver for quadratic programs," *Mathematical
    Programming Computation* 12 (2020) 637–672; arXiv:1711.08013 (a variant
    of Ruiz equilibration on the problem data before the solve).
78. D. Applegate, M. Díaz, O. Hinder, H. Lu, M. Lubin, B. O'Donoghue,
    W. Schudy, "Practical large-scale linear programming using primal-dual
    hybrid gradient," *Advances in Neural Information Processing Systems* 34
    (2021); arXiv:2106.04756 (PDLP: Ruiz iterations followed by the
    Pock–Chambolle diagonal preconditioner).
79. PowerSystems.jl documentation, "Per-unit conventions,"
    <https://nrel-sienna.github.io/PowerSystems.jl/dev/explanation/per_unit>,
    accessed December 2026 (device data stored on the device base; the system
    base is the default and is recommended for optimization).
80. M. R. Narimani, D. K. Molzahn, M. L. Crow, "Tightening QC relaxations of
    AC optimal power flow problems via complex per unit normalization,"
    *IEEE Transactions on Power Systems* 36 (1) (2021) 281–291;
    arXiv:1912.05061.
81. NFPA 70, *National Electrical Code*, 2023 edition, 250.53(A)(2) Exception
    (a single rod, pipe or plate electrode with a resistance to earth of
    25 ohms or less needs no supplemental electrode). Read as quoted in
    EC&M, "Code Quiz: Single Electrode Resistance."
82. IEEE Std C2, *National Electrical Safety Code*, 2007 edition, Rule 096
    (096C: not less than four grounds in each mile of a multi-grounded line,
    not counting grounds at individual services; 096D: an individual made
    electrode of a single-grounded system not more than 25 ohms where
    practical). Read in IEEE interpretation request IR532 (2003) and in
    *IAEI Magazine*, "The 2007 NESC, Part 3," July 2006.
83. IEEE Std 142-2007, *IEEE Recommended Practice for Grounding of Industrial
    and Commercial Power Systems*, 1.2.1 (effectively grounded: X0/X1 not
    greater than 3 and R0/X1 not greater than 1), 1.4.3.1 (high-resistance
    grounding: resistor current equal to or slightly greater than the total
    charging current, typically 10 A or less) and 1.4.3.2 (low-resistance
    grounding: between 100 A and 1000 A, 400 A typical). The limit of
    high-resistance grounding to systems of the 5 kV class and below, set by
    their charging current, is not read in the standard but in ref. 90.
84. Electricity North West, ES333 *Earthing Design for 6.6/11 kV Substations*,
    issue 2, December 2018, 6.2, 6.4 and 11.5.1 (a separate low-voltage earth
    of 20 ohms or less in accordance with ENA ER G12; combined HV and LV
    earths where the earth potential rise is limited to 430 V; the design is
    no longer based on a 1 ohm rule).
85. IET, *Wiring Matters* 84, "Broken PEN conductors," March 2021 (ENA ER
    G12/4 states 20 ohms for the resistance to earth of the combined neutral
    and earth conductor).
86. Western Power, *FAQ on Earthing Standards*, August 2018 (prescribed
    electrode values: combined HV and LV earths at most 1 ohm; HV electrode
    at most 30 ohms for pole-top transformers up to 315 kVA and pad-mounts up
    to 160 kVA, 10 ohms for larger pad-mounts; to be replaced by risk-based
    design under AS/NZS 7000 and AS 2067). The `western_power_2018` profile
    compares only the 1 ohm combined value.
87. Stromnetz Berlin, Richtlinie VN 37 *Erdung*, February 2016 (the total
    earthing impedance of TN-C low-voltage networks does not exceed 2 ohms;
    an operator rule, not a current DIN VDE requirement).
88. IEEE Std 80-2013, *IEEE Guide for Safety in AC Substation Grounding*, and
    EN 50522:2010, *Earthing of power installations exceeding 1 kV a.c.*
    (earthing designed to tolerable touch and step voltages under a fault,
    not to a resistance value).
89. IEC 60364-4-41:2005, *Low-voltage electrical installations, Part 4-41:
    Protection for safety, Protection against electric shock* (50 V a.c. as
    the conventional touch-voltage limit; the default of
    `solution.earth_voltage_rise_max_v`, used as a screen and not as a
    touch-voltage assessment).
90. "Power System Grounding and Resistance Grounding," presentation, IEEE
    PES meeting, Northern Canada Section, 14 April 2005 (high-resistance
    grounding used mainly on 480 V and 600 V systems, and safe on 2.4 kV and
    5 kV systems where the charging current is 5.5 A or less). A slide deck,
    not a standard: it supports the 5 kV-class limit of the
    `ieee_142_resistance` profile as common practice only.
91. A. Oustry, C. D'Ambrosio, L. Liberti, M. Ruiz, "Certified and accurate
    SDP bounds for the ACOPF problem," *Electric Power Systems Research* 212
    (2022) 108278, doi:10.1016/j.epsr.2022.108278.
92. Commission Regulation (EU) No 548/2014 of 21 May 2014 on ecodesign
    requirements for small, medium and large power transformers,
    consolidated text as amended by Regulation (EU) 2019/1783, Annex I
    (maximum load and no-load losses of medium power transformers, Tier 1
    and Tier 2).
93. 10 CFR 431.196, *Energy conservation standards and their compliance
    dates* (distribution transformers), paragraph (a)(2): minimum
    efficiencies of liquid-immersed units manufactured on or after
    1 January 2016, at 50 % load.
94. Greenhouse and Energy Minimum Standards (Power Transformers)
    Determination 2012 (Cth), referencing AS 2374.1.2 for minimum energy
    performance.
95. Electricity North West, ES322 *Ground Mounted Distribution
    Transformers*, Issue 12, September 2021 (impedance 4.75 % for every
    rating, Table B1).
96. Energex, *Fault levels*, section "Low voltage network fault levels"
    (transformer impedances from 3.3 % to 6.25 % by rating).
97. Snohomish County PUD No. 1, *Distribution Transformer Impedance and
    Fault Currents* (full-winding and half-winding impedances of
    single-phase 120/240 V units).
98. Equipment Energy Efficiency Program, *Consultation Regulatory Impact
    Statement: Review of Minimum Energy Performance Standards for
    Distribution Transformers*, May 2011, Table 1 (reproduces the
    AS 2374.1.2-2003 minimum efficiencies at 50 % load).
    <https://www.energyrating.gov.au/sites/default/files/2023-05/201107-draft-consult-ris-transformers_0.pdf>
99. Two catalogs that reproduce the class 2 table of IEC 60228 (maximum conductor
    resistance at 20 °C); the standard itself was not read. (a) Cembre, *General
    Catalogue 16*, p. 205, "IEC 60228:2004 conductor tables" (copper and
    aluminum). (b) LAPP, Technical table T11, "Conductor resistances and
    conductor stranding (metric)" (copper, citing DIN EN 60228 (VDE 0295),
    table 2).
100. N. Hosseinzadeh, J. E. Mayer, P. J. Wolfs, "Rural Single Wire Earth
     Return distribution networks – Associated problems and cost-effective
     solutions," *International Journal of Electrical Power & Energy Systems*
     33 (2) (2011) 159–170, doi:10.1016/j.ijepes.2010.08.009.
101. P. J. Wolfs, "Capacity improvements for rural single wire earth return
     systems," in *Proc. 2005 International Power Engineering Conference
     (IPEC)*, Singapore, 2005, doi:10.1109/IPEC.2005.206925.
102. S. J. Benson, Y. Ye, X. Zhang, "Solving Large-Scale Sparse Semidefinite
     Programs for Combinatorial Optimization," *SIAM Journal on Optimization*
     10 (2) (2000) 443–461, doi:10.1137/S1052623497328008.
103. D. C. Liu, J. Nocedal, "On the limited memory BFGS method for large scale
     optimization," *Mathematical Programming* 45 (1–3) (1989) 503–528,
     doi:10.1007/BF01589116.
104. A. M. Erisman, W. F. Tinney, "On computing certain elements of the
     inverse of a sparse matrix," *Communications of the ACM* 18 (3) (1975)
     177–179, doi:10.1145/360680.360704.
