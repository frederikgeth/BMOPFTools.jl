# Staging notes

The pages in this group are a **draft staged in BMOPFTools** for the
[Task Force specification](https://distribution-system-opt.github.io/math-and-data-model-specifications/),
which has no page for DC networks yet. The 0.2.0 proposal lists "DC network
tables" under "Other proposed equipment and controls": signed
terminal-to-ground voltages, conductor resistances, grounding and converter
coupling. This page holds everything about the draft that is **not**
specification text. It stays behind when the pages move.

## What is proposed and what is not

Three kinds of content are local to BMOPFTools and are not proposed for the
specification. Each is marked so it can be removed mechanically:

1. this page, `staging.md`;
2. every section headed `## Implementation in BMOPFTools`, always the last
   section of a page;
3. every admonition titled `!!! note "Staging note"`.

Everything else on the two pages is proposed specification text. It names no
BMOPFTools function, Finding code or test, and does not refer to this page. A
test in `test/dc_spec_equations_tests.jl` checks that, and evaluates the
equations of the pages on solved cases.

The proposed text is a steady-state resistive model. Deliberately left out:

- converter losses, which the engine does not model;
- storage on the DC side, and any cost on a DC source;
- DC loads other than constant power;
- conductor inductance and capacitance, which have no steady-state effect;
- DC/DC converters and DC circuit breakers or switches.

## Carving the pages out

1. Copy `docs/src/spec/dc/` (pages and `assets/`) and
   `scripts/diagrams/generate_dc_diagrams.py`. The script imports its drawing
   primitives from `generate_transformer_diagrams.py`, so the two travel
   together.
2. Delete the three kinds of content listed above.
3. Apply the specification's spelling (the pages use this repository's
   American spelling).
4. Merge the symbols below into the Notation page and add glossary entries for
   *DC bus*, *pole*, *metallic return*, *port*, *port voltage* and *droop*.
5. The converter page builds on the staged
   [inverter-based resource pages](../ibr/staging.md) and links to them; the
   two groups move together or the links are rewritten.
6. Open an issue first: the pages add five top-level objects and fields on
   `ibr`, which is a normative change under the contribution guide.

Where a page and the BMOPFTools engine disagree, that is a defect in one of
them to be resolved, not a rule that either wins.

## Relation to the published pages

- The structure follows the AC pages: a
  [bus](https://distribution-system-opt.github.io/math-and-data-model-specifications/stable/spec/bus/)
  with named terminals and perfectly grounded terminals, a branch with
  per-end terminal maps, and a current balance per terminal.
- The current balance counts currents leaving a terminal as positive, as the
  published bus page does.
- New relative to the AC pages: real signed quantities, pole roles, ports with
  earth as an implicit second terminal, a separate grounding object, and the
  converter coupling.

## Symbols introduced by this draft

| Symbol | Type | Meaning |
|:--:|---|---|
| $\textcolor{blue}{U_{d,t}}$ | real variable | voltage of terminal $t$ of DC bus $d$ to earth |
| $\textcolor{blue}{I_{\ell,k}}$ | real variable | current of conductor $k$ of DC branch $\ell$, `from` to `to` |
| $\textcolor{blue}{I_{x}}$, $\textcolor{blue}{U_{x}}$ | real variable, expression | port current and port voltage of DC load or source $x$ |
| $\textcolor{blue}{P_{x}}$ | real variable | power of a dispatchable DC source |
| $\textcolor{blue}{I^{\text{e}}_{d,t}}$, $\textcolor{blue}{I^{\text{e}}_{g}}$ | real variable, expression | current into earth at a perfect grounding, and through a grounding resistance |
| $\textcolor{blue}{I^{\text{dc}}_{r}}$, $\textcolor{blue}{U^{\text{dc}}_{r}}$ | real variable, expression | DC port current and port voltage of converter $r$ |
| $\sigma_{x,t}$ | sign | incidence of a port current on a terminal |
| $\textcolor{red}{R_{\ell,k}}$, $\textcolor{red}{R^{\text{g}}_{g}}$ | real parameter | conductor and grounding resistance |
| $\textcolor{red}{U^{\text{ln},\cdot}_{d}}$, $\textcolor{red}{U^{\text{ll},\cdot}_{d}}$ | real parameter | pole-to-return and pole-to-pole voltage bounds |
| $\textcolor{red}{U^{\text{set}}_{r}}$, $\textcolor{red}{P^{\text{ref}}_{r}}$, $\textcolor{red}{k_{r}}$, $\textcolor{red}{\delta_{r}}$ | real parameter | setpoint, reference power, droop coefficient and dead band |
| $f^{\text{dr}}_{r}$, $s_r$ | function, sign | droop law, and the sign of its setpoint |

## Open points for Task Force review

1. **Color of real variables.** The Notation page defines blue for complex
   variables. The pages use it for the real DC variables too; the AC pages
   leave real expressions such as $P$ uncolored.
2. **Two encodings of a perfect grounding**: `perfectly_grounded_terminals` on
   the bus, as on an AC bus, and a `dc_grounding` object with `r` zero or
   absent. One would do. BMOPFTools treats both alike, in the builder and in
   its reference check (#521).
3. **Is a grounding required?** A network of one-terminal ports is referenced
   to earth without any grounding object if one of them holds its voltage at
   any current, as a `V` converter does. Other ports reference it only at some
   operating points:
   - A constant-power port fixes its voltage only while it carries current.
     Two such ports exchanging power through earth are referenced; the same
     pair at zero power is not.
   - A zero-power port holds zero voltage only while a current is forced
     through it.
   - A droop converter has flat sections in its dead band and at its power
     limits.
   - Finite voltage bounds confine the common mode; with a fixed difference
     they can fix it. So can a binding branch `p_max`, which bounds a voltage
     to earth times a current (open point 5), in a model that enforces it:
     the optimal power flow, not BMOPFTools' power flow, which drops branch
     limits.

   BMOPFTools' integrity check therefore uses a strict rule per group of tied
   terminals (#521):
   - *anchored* only by groundings, terminals fixed by equal bounds and
     one-terminal `V` ports;
   - *floating* (an error) only where topology alone proves it;
   - *indeterminate* (a warning) wherever the answer depends on the operating
     point.

   The question for the text is which of these to state normatively.
4. **Multipoint grounding** is a valid configuration with an earth current
   path; the current itself depends on the operating point and can be
   zero. BMOPFTools reports it for information
   (`I.DOM.DC_MULTIPOINT_GROUNDING`, replacing a warning, #521).
5. **Branch `p_max`** bounds the product of the first conductor's current and
   its `from`-end voltage to earth. It depends on which conductor is listed
   first, it is not the power transferred by a bipole, and for a first
   conductor that is a grounded return it is vacuous. A limit on the power
   transferred across the branch would be
   $\lvert\sum_k U_{i,s_k}I_{\ell,k}\rvert$.
6. **The converter is lossless.** A loss term, constant plus linear and
   quadratic in the AC current as is usual for voltage-source converters,
   would enter the coupling equation. It is not proposed.
7. **Droop is defined on the AC active power**, which equals the DC power only
   because the converter is lossless. With losses the two differ and the law
   needs to name one.
8. **Droop coefficient in V/W.** Practice also states droop as a percentage of
   rated voltage per rated power, which makes a value portable across ratings.
9. **Droop limits come from the AC bounds**, independently for each side:
   `p_max` if declared, else the sum of `s_max`. A profile that ties reactive
   to active power can make the limit unreachable.
10. **Mode names.** `P`, `V` and `droop` mix cases; the other enumerations of
    the format are upper case.
11. **Several voltage masters.** The proposed text says consistent statements
    are one statement and leaves the power split between such converters
    undetermined. BMOPFTools' power flow rejects such a loop of masters
    without fixed power; its optimal power flow accepts it and lets the
    objective choose, and validation reports it for information
    (`I.INT.DC_DEPENDENT_VOLTAGE_MASTER`, #521): masters in parallel on one
    port have a determined net current and an open split; a ring of masters
    through different nodes has an undetermined circulating current.
12. **Constant-power DC loads only.** A resistive load and a constant-current
    load are natural DC models and are not in the schema.
13. **A DC source has no cost and no curtailment price**, so it cannot be
    dispatched against the AC sources on cost; only its bounds matter.
14. **Pole roles are optional** and needed only by the pole-to-return and
    pole-to-pole bounds. A two-terminal bus with two poles and no return has
    no pole-to-return bound.
15. **At most three terminals.** Nothing in the equations depends on the
    count; the limit is in the schema.
16. **`v_dc_nom` affects no equation** except as the default of `dc_v_set`.
    Whether nominal values belong in the normative data model is open, as for
    the AC bus.
17. **Field names.** `vdc_ln_*` and `vdc_ll_*` have no underscore after `v`
    where `v_dc_*` has one, and "line-to-neutral" is used for the
    pole-to-return voltage.
18. **Is a regulating converter required?** The proposed text separates the
    reference to earth, the existence of an operating point and the regulation
    of the voltage, and does not require a `V` or `droop` converter: a
    resistive network of constant-power devices can have a determined
    operating point. BMOPFTools reports the absence of one as a warning
    (`W.INT.DC_NO_VOLTAGE_REGULATION`, replacing an error, #521). Its check
    reads converter modes only, so a `droop` converter in its dead band or at
    a power limit silences the warning although it regulates nothing there; a
    check that sees this needs the operating point. A specification could
    instead require regulation as a modeling rule.
19. **Droop under polarity reversal.** The law is written on the port voltage
    in the direction of its setpoint, which is what BMOPFTools implements. A
    port whose voltage has the opposite sign to its setpoint is then held at
    the lower limit. The alternatives are to read the magnitude, or to
    require the operating polarity by a bound.
20. **Grounding loss.** The power balance includes the loss in grounding
    resistances. BMOPFTools reports the conductor loss only.
21. **Smoothing of the droop law**, as for the AC control laws: BMOPFTools
    solves a smoothed version.
