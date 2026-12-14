# Staging notes

The pages in this group are a **draft staged in BMOPFTools** for the
[Task Force specification](https://distribution-system-opt.github.io/math-and-data-model-specifications/stable/spec/transformer/).
This page holds everything about the draft that is **not** specification text:
how to carve the pages out, how they relate to the published page, the symbols
they add, and the points that need a Task Force decision. It stays behind when
the pages move.

## What is proposed and what is not

Three kinds of content are local to BMOPFTools and are not proposed for the
specification. Each is marked so it can be removed mechanically:

1. this page, `staging.md`;
2. every section headed `## Implementation in BMOPFTools`, always the last
   section of a page;
3. every admonition titled `!!! note "Staging note"`.

Everything else on the pages is proposed specification text. It names no
BMOPFTools function, Finding code or test, and does not refer to this page. A
test in `test/transformer_spec_equations_tests.jl` checks that.

## Carving the pages out

1. Copy `docs/src/spec/transformers/` (pages and `assets/`) and
   `scripts/diagrams/generate_transformer_diagrams.py`.
2. Delete the three kinds of content listed above.
3. Apply the specification's spelling (the pages use this repository's
   American spelling).
4. Merge the symbols below into the Notation page and add the glossary
   entries.
5. Open an issue first: the pages change fields, equations and supported
   subtypes, which is a normative change under the contribution guide.

Where a page and the BMOPFTools engine disagree, that is a defect in one of
them to be resolved, not a rule that either wins.

## Relation to the published transformer page

- The idealized winding pair of [Foundations §3](index.md#3.-The-ideal-core)
  is the published
  [idealized winding pair](https://distribution-system-opt.github.io/math-and-data-model-specifications/stable/spec/transformer/#The-idealised-winding-pair).
- At unit tap the `single_phase` equations reduce to the published
  short-circuit form, and `wye_delta`/`delta_wye` with zero delta leakage
  reduce to the published lumped model with all leakage on the wye coils.
- `n_winding` and the two regulator subtypes are not on the published page.
  `n_winding` is proposed in the 0.2.0 proposal; the regulator pages record
  the BMOPFTools model.
- The no-load shunt, internal neutral grounding and the tap are additions to
  the published model.

## Symbols introduced by this draft

These symbols are not yet on the specification's [Notation](../notation.md)
page and would be added there, with glossary entries for *coil*, *leg*,
*excited winding*, *tapped winding*, *lossless* and *ideal*.

| Symbol | Type | Meaning |
|:--:|---|---|
| $\mathcal{C}_x$, $\mathcal{C}_\ell$ | set | coils of transformer $x$; coils on leg $\ell$ |
| $\textcolor{blue}{J_{x,c}}$ | complex variable | coil current into the dotted end |
| $\textcolor{blue}{V_{x,c}}$, $\textcolor{blue}{E_{x,c}}$ | complex variable | coil terminal voltage; coil EMF |
| $\textcolor{blue}{e_{x,\ell}}$ | complex variable | leg EMF per nominal volt |
| $\textcolor{red}{\mathbf{A}_x}$ | real parameter | coil–terminal incidence matrix |
| $\textcolor{red}{U^{\text{nom}}_{x,c}}$ | real parameter | nominal coil voltage |
| $\textcolor{red}{N_0}$, $\textcolor{red}{N}$, $\textcolor{red}{n^{\text{eff}}}$ | real parameter | nominal ratio; tapped ratio; effective coil ratio |
| $\textcolor{red}{\tau_x}$ / $\tau_x$ | real parameter / variable | tap multiplier, fixed or free |
| $\textcolor{brown}{Z_{x,c}}$, $\textcolor{brown}{\mathbf{Z}_B}$ | complex parameter | coil leakage; short-circuit matrix |
| $\textcolor{brown}{Y_{0,x,c}}$ | complex parameter | no-load admittance of coil $c$ |
| $\textcolor{brown}{y^{\text{n}}_x}$ | complex parameter | internal neutral-grounding admittance |

## Open points for Task Force review

These pages change the specification's contract (fields, equations, supported
subtypes), so upstreaming starts as an issue, not as a pull request. The points
below are where this draft differs from the current specification or the 0.2.0
proposal, or where it records a choice that has not been reviewed.

1. **Side of `g_no_load`/`b_no_load`.** The draft excites winding 2 (the to
   side) of the isolating subtypes, as OpenDSS does. The 0.2.0 proposal reads
   the same fields as a **from-side** shunt. Both agree on the explicit
   `no_load_shunt` object, which BMOPFTools implements. One reading of the
   plain fields has to be chosen, or the plain fields retired in favor of the
   object.
2. **Meaning of the plain no-load field value.** Sum over coils for the
   two-winding subtypes, per coil for `n_winding`, one leg for `center_tap`
   (table in [Foundations §4](index.md#4.-Loss-elements)), while `no_load_shunt` is per coil
   everywhere.
3. **Zero versus absent neutral impedance.** The 0.2.0 proposal reads a zero
   neutral impedance as a solid internal earth and an absent one as no branch,
   and maps OpenDSS's negative-resistance open-neutral marker to absent (see
   [Lossless and degenerate cases §2](edge_cases.md#2.-Absent-versus-zero)).
   BMOPFTools implements this reading: an explicit zero is a solid ground and an
   absent value is no branch.
4. **Implicit ground.** A wye coil whose terminal map lists no neutral returns
   to ground. The specification has the same rule, but its modeling principles
   ask for grounding to be explicit. An alternative is to require a neutral
   terminal on every wye winding.
5. **Tap conventions.** For regulators, `tap_ratio` is the regulated-to-source
   ratio for type B and its reciprocal for type A (see the
   [regulator page](single_phase_autotransformer.md#From-the-two-coils)). For
   the isolating subtypes BMOPFTools names the multiplier `tap`, with
   `tap_min`/`tap_max`; the 0.2.0 proposal names it `tap_ratio`, with
   `tap_ratio_min`/`tap_ratio_max`. The same word would then mean a nameplate
   multiplier on one subtype and a regulation ratio on another.
6. **Subtype name.** `single_phase_autotransformer` names a step-voltage
   regulator. A general autotransformer (for example a 132/66 kV unit with a
   tertiary) is a different device and is not covered.
7. **Correction to the published wye–delta current equation.** The published
   page uses the same cyclic neighbor $k'$ in the delta voltage difference and
   in the wye current difference. Power conservation requires the current map
   to be the transpose of the voltage map, which pairs leg $k$ with the
   **opposite** neighbor in the current row (see
   [`wye_delta`](wye_delta.md#Terminal-currents)). The draft uses the
   transpose; the published equation needs the correction.
8. **Nameplate bound.** The published page bounds the EMF power
   $|\textcolor{blue}{E^{\text{fr}}}\textcolor{blue}{I^{\text{fr}}}^{*}|$ of
   the from winding. The draft bounds the **terminal** coil power
   $|\textcolor{blue}{V}\textcolor{blue}{J}^{*}|$, on the from coil for
   `single_phase` and `center_tap` and on the **wye** coil for `wye_delta` and
   `delta_wye` (the to side of `delta_wye`). With leakage these are different
   feasible sets: the two powers differ by the leakage drop, and by the
   leakage loss between the two sides.
9. **Shapes without a page.** Closed-delta regulator banks, to-side taps, and taps or internal neutral impedance on
   `n_winding` are not covered. The 0.2.0 proposal gives `n_winding` windings
   a tap and a neutral impedance. Delta–delta, open wye–open delta and
   three-winding units need no new subtype; see
   [Banks and composed connections](compositions.md).
