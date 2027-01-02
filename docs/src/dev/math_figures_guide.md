# Mathematics and figures

This page is for anyone writing a documentation page that contains equations,
plots, or diagrams. It extends the [writing guide](writing_guide.md), which
says [when to use a figure or a table](writing_guide.md#Diagrams-and-tables).
These are conventions checked in review, except where a rule names a CI check.

## Mathematics

These rules follow the
[style guide of Boyd, Ryu and Parikh](https://web.stanford.edu/class/ee364b/latex_templates/template_notes.pdf)
for Stanford's EE 364b course. The symbols themselves come from the
[conventions page](../conventions.md) and the
[specification's notation page](../spec/notation.md), which take precedence.

**Write so that a reader can skip the formulas.** The text should still make
sense when every formula except the simplest is replaced by "blah". Before an
equation, say in one sentence what it means physically. Do not list equations
in a row without text that connects them.

| Rule | Avoid | Write |
|---|---|---|
| Do not start a sentence with a symbol | ``Y`` is singular. | The matrix ``Y`` is singular. |
| Put words between adjacent formulas | At bus ``i``, ``V_i = 0``. | At bus ``i``, the voltage ``V_i`` is zero. |
| Use words for logic in prose | ``\forall i``, ``\exists x``, ``\Rightarrow`` | for all ``i``, there is an ``x``, implies |
| Set words and abbreviations upright | ``V_{min}``, ``sin(\theta)`` | ``V_{\text{min}}``, ``\sin(\theta)`` |
| Tell a function from its value | the function ``f(x)`` is smooth | the function ``f`` is smooth |
| Keep commas of the sentence outside the math | ``a, b``, and ``c`` are positive | ``a``, ``b``, and ``c`` are positive |
| Use "the" only for what is unique | the solution of the OPF | a solution of the OPF |

- **Punctuate an equation as part of its sentence**, displayed or inline.
- **Define every symbol, with its unit, where it is first used**, or at least
  in the same paragraph. Use one symbol for one thing on a page, and the same
  index for the same set.
- **Introduce a symbol only if you use it again.** "The solution is unique"
  needs no ``x^\star``. Avoid subscripts that nothing depends on.
- **State an optimization problem completely:** the objective, the
  constraints, which symbols are variables, and which are data.
- **Separate the problem, the algorithm, and the result.** A problem is convex
  or infeasible and has an optimal value; a solver converges or stops. Present
  the formulation before the method that solves it.
- **Keep inline math to the height of a line of text.** Write ``P/V`` or
  ``\tfrac12 x`` rather than a full-size fraction. A short sum such as
  ``\sum_k I_k = 0`` can stay inline. Display a full-size fraction, a sum with
  an upper limit, a matrix, or any formula too long to read in passing. This
  rule is ours; the course guide only shows it by example.
- **Keep symbols out of headings.**

Write inline math as ``` ``x`` ``` and display math in a `math` code block, as
the style guide requires.

## Scientific figures

A figure is evidence, so the rules on
[claims](writing_guide.md#Claims-and-evidence) apply to it. Many readers look
at the figures first, so a figure should make sense to someone who has not yet
read the page.

- **Decide the message first.** One figure makes one point. Use the simplest
  plot type that shows it, and remove whatever does not help: background
  color, needless grid lines, 3-D effects, decoration.
- **Label every axis** with the quantity and its unit, as in "Voltage (V)" or
  "Distance from source (m)". For per-unit values, give the base in the text.
- **Explain labels on the figure.** Put a label next to the curve or component
  it names, so that the reader does not have to move between the figure and a
  legend or the text. Spell out abbreviations, or define them on the figure.
- **Label what the message needs.** With no labels, only an expert can read the
  figure; with too many, they hide the content. If a diagram needs many, show
  a plain version and a labeled version side by side.
- **Give each kind of arrow one meaning.** An arrow for the direction of a
  current or a power flow must look different from a line that points at a
  component. Do not let arrows or leader lines cross.
- **Show the reference.** Draw the limit, rating, or comparison curve that the
  reader should judge the data against.
- **Do not mislead.** Start bars at zero. Say so when an axis is logarithmic
  or does not start at zero and the reader could miss it.
- **Arrange panels in one reading direction**, in rows or in columns, separated
  by white space. Use the same scale on panels that are meant to be compared.
  Mark on the full plot the region that an inset enlarges.
- **Show the data behind a summary.** Mark the computed points if a line joins
  only a few. If a plot shows an average or a band, say of what, over how many
  cases, and what the band means.
- **Use color for a reason, never as the only cue.** Tell curves apart by line
  style, marker, or a label on the curve as well, so that the plot can be read
  in grayscale and by readers with color blindness. Do not pair red with
  green, and avoid rainbow color maps. In the text, do not identify a curve by
  its color alone: write "the dashed red curve". A simulator such as
  [Color Oracle](https://colororacle.org) shows what a reader with color
  blindness sees.
- **Set sizes deliberately.** Plotting defaults suit no plot in particular.
  Check that the labels can be read at the width of the page.
- **Write math in a figure as in the text.** Use the same symbols, with the
  typography of the [notation page](../spec/notation.md).
- **Write alt text that carries the content**: what is connected to what, or
  what the curve does.
- **Make it reproducible.** Plot results in an `@example` block. Draw diagrams
  with a script in `scripts/diagrams/`, using the shared style in
  `figstyle.py`. CI runs each script with `--check`, which fails when a
  committed figure does not match its generator.

## Sources

Where a source conflicts with a convention of this project, the project's
convention applies.

| Source | Used for |
|---|---|
| S. Boyd, E. K. Ryu, N. Parikh, [*LaTeX Style Guide for EE 364B*](https://web.stanford.edu/class/ee364b/latex_templates/template_notes.pdf), Stanford University, 2014 | Mathematics |
| N. P. Rougier, M. Droettboom, P. E. Bourne, ["Ten Simple Rules for Better Figures"](https://doi.org/10.1371/journal.pcbi.1003833), *PLOS Computational Biology*, 2014 | Message, color, defaults, misleading plots |
| H. Jambor et al., ["Creating clear and informative image-based figures for scientific publications"](https://doi.org/10.1371/journal.pbio.3001161), *PLOS Biology*, 2021 | Labels on the figure, annotation, arrows, panels and insets, color blindness |
| IEEE Author Center, [graphics guidance](https://journals.ieeeauthorcenter.ieee.org/create-your-ieee-journal-article/create-graphics-for-your-article/) | Grayscale, line styles and markers |

Jambor et al. studied photographs and microscope images in biology papers and
left graphs out of their survey. This page uses only their advice that carries
over to plots and diagrams.

## See also

- [Writing guide](writing_guide.md): page types, claims, worked examples, and
  the patterns to avoid.
- [Notation](../spec/notation.md): the symbols and their typography.
- [Style guide](style_guide.md): the Markdown rules that the docs build checks.
