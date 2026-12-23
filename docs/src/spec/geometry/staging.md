# Staging notes

The pages in this group are a **draft staged in BMOPFTools** for the
[Task Force specification](https://distribution-system-opt.github.io/math-and-data-model-specifications/),
which takes the per-meter matrices of a linecode as given. The 0.2.0 proposal
lists wire data and line geometry under "Other proposed equipment and
controls" as needing definitions for review. This page holds everything about
the draft that is **not** specification text. It stays behind when the pages
move.

## What is proposed and what is not

Three kinds of content are local to BMOPFTools and are not proposed for the
specification. Each is marked so it can be removed mechanically:

1. this page, `staging.md`;
2. every section headed `## Implementation in BMOPFTools`, always the last
   section of a page;
3. every admonition titled `!!! note "Staging note"`.

Everything else on the three pages is proposed specification text. It names no
BMOPFTools function, Finding code or test, and does not refer to this page. A
test in `test/geometry_spec_equations_tests.jl` checks that. The same test
re-implements every formula of the pages from the page text and compares it
with what the engine computes, and with matrices from OpenDSS.

These pages differ in kind from the other staged groups. They define no
variable and no constraint: they define a **derivation**, from construction
data to the matrices the line model uses. A case that carries its linecodes
does not need them.

Deliberately left out:

- frequency-dependent conductor resistance and internal inductance (skin and
  proximity effect); a wire has one AC resistance;
- bundled phase conductors, other than through a capacitance radius;
- sag, as a correction from support height to an effective height;
- layered earth, and buried conductors beyond what each earth model does with
  a negative height;
- multi-core cables with a common screen, pipe-type cables and armor;
- sequence impedances and transposition.

## Carving the pages out

1. Copy `docs/src/spec/geometry/` (pages and `assets/`) and
   `scripts/diagrams/generate_geometry_diagrams.py`. The script imports its
   drawing primitives from `generate_transformer_diagrams.py`, so the two
   travel together.
2. Delete the three kinds of content listed above.
3. Apply the specification's spelling (the pages use this repository's
   American spelling).
4. Merge the symbols below into the Notation page and add glossary entries for
   *wire data*, *line geometry*, *geometric mean radius*, *capacitance
   radius*, *primitive matrix*, *equivalent depth* and *potential
   coefficient*.
5. Add the references: Carson (1926), Deri, Tevan, Semlyen and Castanheira
   (1981), and Kersting's textbook for the modified form and the cable
   constructions.
6. Open an issue first: the pages add two top-level objects, which is a
   normative change under the contribution guide.

Where a page and the BMOPFTools engine disagree, that is a defect in one of
them to be resolved, not a rule that either wins.

## Relation to the published pages

- The result is a
  [linecode](https://distribution-system-opt.github.io/math-and-data-model-specifications/stable/spec/line/#Linecode)
  as the published line page defines it: series resistance and reactance and
  shunt susceptance per meter, one row per terminal of the line. Nothing about
  the line model changes.
- The pages keep every conductor that carries a terminal, in line with the
  specification's four-wire model and its rule that grounding is explicit.
- New: the two objects, the three earth-return models, the two cable
  constructions and the two capacitance models.

## Symbols introduced by this draft

| Symbol | Type | Meaning |
|:--:|---|---|
| $\textcolor{red}{R_i}$, $\textcolor{red}{g_i}$, $\textcolor{red}{a_i}$, $\textcolor{red}{a^{\text{c}}_i}$ | real parameter | resistance, geometric mean radius, radius and capacitance radius of conductor $i$ |
| $\textcolor{red}{x_i}$, $\textcolor{red}{y_i}$ | real parameter | coordinates of conductor $i$ |
| $\textcolor{red}{D_{ij}}$, $\textcolor{red}{S_{ij}}$ | real parameter | distance between conductors, and to an image |
| $\textcolor{red}{f}$, $\omega$, $\textcolor{red}{\rho}$ | real parameter | frequency, angular frequency, earth resistivity |
| $\textcolor{red}{D_{\text{e}}}$, $\textcolor{brown}{p}$ | real, complex parameter | equivalent return depth, complex depth |
| $k_{ij}$, $\theta_{ij}$, $P$, $Q$ | real | Carson's parameter, angle and correction terms |
| $\textcolor{brown}{z_{ij}}$, $\textcolor{brown}{\mathbf{Z}^{\text{s}}}$ | complex parameter | primitive and resulting series impedance per meter |
| $\textcolor{red}{R^{\text{cn}}}$, $\textcolor{red}{g^{\text{cn}}}$, $\textcolor{red}{g^{\text{ts}}}$, $\textcolor{red}{R^{\text{sc}}}$ | real parameter | screen radius, geometric mean radii and resistance of the equivalent screen conductor |
| $\textcolor{red}{\mathbf{P}}$, $\textcolor{red}{\mathbf{C}}$ | real parameter | potential coefficients and capacitance per meter |
| $\textcolor{red}{C_{w}}$ | real parameter | insulation capacitance of a cable |

## Open points for Task Force review

1. **Is a derivation normative?** A specification can define the two objects
   and leave the formulas to references, or fix the formulas so that two
   implementations produce the same linecode from the same data. The draft
   fixes them.
2. **Default earth model.** The draft defaults to modified Carson. OpenDSS
   defaults to Deri. The two differ by less than 1 % for distribution
   geometry, which is still more than the agreement expected between tools.
3. **Full Carson is truncated at second order**, with rounded constants
   (0.6728, 0.0386), and clamps heights at 0.01 m. A specification could
   instead state the series and a tolerance.
4. **Cable screens are always grounded along their length** and carry no
   terminal. Single-point bonding, cross-bonding and a screen used as the
   neutral of the circuit cannot be expressed. Giving the screen a terminal
   would let the bus decide.
5. **Tape-shield resistance** uses copper at 50 °C whatever the material and
   whatever the `temperature` of the geometry, and a lap correction taken from
   OpenDSS. A shield resistivity field would remove both.
6. **Only the core resistance is corrected for temperature.** The strand
   resistance of a concentric neutral is not. The compile warns, but the
   impedance is that of a cable with a cold screen.
7. **The 2 % rule** for a missing AC resistance, and 0.7788 for a missing
   radius, are defaults taken from OpenDSS. They are wrong for large and for
   stranded conductors. A specification could require the values.
8. **`r_ac` has no stated frequency.** A wire entry used at 50 and at 60 Hz
   has the same resistance.
9. **One height per conductor.** Whether `y` is the height at the support or
   an effective height is left to the data. Sag is not a field.
10. **Covered conductors and unscreened bundled cables** have no permittivity
    in the model; their capacitance is that of bare conductors of the given
    radius.
11. **No capacitance between a cable and anything else, and none for a bare
    conductor at or below the surface.** A buried bare neutral next to a cable
    has zero shunt admittance.
12. **`charge_simulation` names a method**, where the page defines the problem
    it solves. A name such as `equipotential` would describe the model.
13. **One conductor per terminal.** Two parallel conductors on one terminal (a
    bundle, or two cables per phase) need separate terminals or a pre-reduced
    wire entry.
14. **No shunt conductance**, and no dielectric loss for cables.
15. **`i_max_emergency`** is in the schema and has no meaning in the line
    model, which has one rating.
16. **Cable dimension fields are diameters, conductor fields are radii**
    (`d_insulation`, `d_shield`, `d_cable` against `radius`, `cap_radius`).
17. **Insulation dimensions are optional for a cable**, in which case it has
    no capacitance. BMOPFTools warns and records it; a specification could
    require the dimensions.
18. **Distance from a concentric neutral to another cable's core.** The draft
    takes the center distance, as BMOPFTools does. The geometric mean distance
    from a ring of $k$ strands is $(D^k-R^k)^{1/k}$, which OpenDSS applies to
    that pair (and the center distance between two neutrals). The two differ
    by up to about 0.5 % for few strands at close spacing and negligibly for a
    realistic strand count. Two tools agree only if they use the same rule.
19. **The bonding condition is fixed.** Screens are eliminated under zero
    voltage drop across the section and held at earth potential for the
    electric field. Both are assumptions about the installation that the data
    model cannot state or relax (see point 4).
20. **Buried conductors.** None of the three earth models is derived for them,
    and Pollaczek's formulation is not offered. Each model's treatment of a
    negative height is an approximation of a different kind.
21. **Accuracy of the capacitance models near the earth and near each other.**
    The draft asks an implementation to state its range and tolerance. A
    specification could fix both, for example $10^{-6}$ for
    $y/a\ge1.05$.
22. **Outside radius of a construction.** The overlap rule needs it, and for a
    cable it is inferred from whichever of `d_cable`, `d_shield` and
    `d_insulation` is present. An explicit overall diameter for every
    construction would be simpler.
