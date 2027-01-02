# Writing guide

This page describes how BMOPFTools prose is written: the documentation site,
docstrings, Finding messages, and pull request descriptions. It applies to
people and to coding agents alike. Before writing, decide the
[page type](#Page-types), read the rules on
[claims and evidence](#Claims-and-evidence), and open one
[exemplar page](#Exemplar-pages) of the same type. Use the
[patterns to avoid](#Patterns-to-avoid) as a last editing pass. They catch
surface habits; they do not catch a sentence that has quietly changed what a
claim says. If the page has equations or figures, also read
[Mathematics and figures](math_figures_guide.md).

The [style guide](style_guide.md) covers code, spelling, and the Markdown rules
that the docs build checks. This page does not repeat them. It uses the same
three tiers:

1. **Enforced:** CI fails if you break it.
2. **Conventions we follow:** how good pages here are written; match them.
3. **Preferred direction:** where new writing should go; not yet true of every
   page.

When in doubt, read one of the [exemplar pages](#Exemplar-pages) and match it.

## Who reads these pages

Two groups read the docs, and they arrive with different questions.

- **Researchers**, often early in their careers, want to know what the model
  is, why it is formulated that way, and how far they can trust a result.
  They read equations and follow citations. Many are new to distribution
  network data and to utility terms such as SWER, OLTC, or ampacity.
- **Industry engineers** want to finish a task on a real feeder: import a
  case, fix what the profiler reports, run a study, and explain the result to
  someone else. They know the network well and may be new to optimization
  terms such as dual, relaxation, or termination status.

Each group is expert in what the other is new to. Write so that neither has to
guess: define utility terms and optimization terms the first time a page uses
them, or link to where they are defined.

Most of the gap between the two audiences is closed by giving them different
pages, not by changing the voice.

## Tier 1: Enforced

These checks run on every pull request. They are mechanical; everything else
on this page is decided in review.

- **Markdown must render.** The docs build scans the built pages for leaked
  Markdown. The rules for underscores, HTML comments, backticks, and `@eval`
  output are in the [style guide](style_guide.md).
- **Public names need docstrings.** The test suite checks this:
  `Aqua.test_undocumented_names` fails on an exported or `public` name without
  a docstring, and `test/public_api_tests.jl` compares the public surface with
  `test/public_api.toml`. In the docs build, `checkdocs = :public` then fails
  when an existing public docstring is missing from the manual.
- **Cross-references must resolve.** A broken `@ref` link fails the build.
- **`@example` blocks must run.** An `@example` block that throws fails the
  build. An `@repl` block does not: the error is printed in the published
  transcript and the build passes. When the conclusion of a worked example
  matters, put it in an `@example` block and assert it, so that a change
  that breaks the conclusion breaks the build.

## Tier 2: Conventions we follow

### Page types

Every page has one job. Use the four types of the
[Diátaxis](https://diataxis.fr) framework, which the file names already
follow.

| Type | File name | Main reader | The page |
|---|---|---|---|
| Tutorial | `tutorial_*.md` | Someone learning the package | Follows one path from start to result, with executed examples and no detours |
| How-to guide | `howto_*.md` | Someone with a task | Starts from the reader's goal and gives the steps; theory is a link, not a section |
| Reference | `*_reference.md`, API pages, `conventions.md`, `findings.md` | Both | Is complete and terse, and is organized for lookup rather than reading |
| Explanation | Topic pages such as `transformer_models.md` | Mostly researchers | Gives the formulation, the reasons for it, and its limits |

When a page starts doing two jobs, split it and link the halves. A tutorial
that stops to derive an equation loses the reader who came to learn the
workflow. A reference page that tells a story is hard to search.

List every new page in `docs/make.jl`. An unlisted page is still built, but
no reader finds it from the navigation.

### Opening a page

The first paragraph says who the page is for and what they will be able to do
afterward. A reader should know within two sentences whether they are on the
right page. List prerequisites (packages, data, solve time) in a
`!!! note "Prerequisites"` admonition before the first code block, as
[the SWER case study](../tutorial_swer.md) does.

### Selection and length

A page is finished when its reader can do the job named in the first
paragraph, not when everything known about the topic is on it.

- **Put the result first.** Give the answer, the command, or the rule, then
  the reasons and the special cases.
- **Cut what does not serve the page's job.** For each paragraph, ask what the
  reader could not do without it. If the answer is nothing, delete it, or move
  it to the page whose job it serves and link there.
- **Know what each type leaves out.** A how-to guide omits teaching, background
  and the options most readers do not need. An explanation omits instructions
  and field-by-field description. Link to the page that has them.
- **State a fact once.** Keep it on the page that owns it and link from the
  others. Two copies drift apart.
- **Never shorten a claim by dropping its domain, tolerance, or exception.**
  Cut repetition, background, and asides instead.

### Diagrams and tables

Prefer a diagram or a table to a long passage of text. Before writing more
than a paragraph of description, check whether the content has one of these
shapes:

| Content | Form | Instead of |
|---|---|---|
| A network, a connection, or where a quantity is measured | Circuit or one-line diagram | Listing what connects to what |
| Steps with branches, or data passing between functions | Flow diagram | "If…, otherwise…" paragraphs |
| Items compared on two or more attributes | Table | One paragraph per item |
| A quantity that varies with another | Plot | Quoting values along the curve |
| A reason, a derivation, or a qualification | Prose | A diagram of boxes with sentences in them |

Introduce each figure or table with a sentence that says what it is for, and
place it directly after the text that discusses it. On a reference page, a
heading that names the contents of a table can take the place of the sentence.

The Markdown pages have no numbered captions, so the text next to a figure does
the caption's work: it says how to read the figure, names the case and settings
that produced it, explains any symbol the figure itself does not, and states
what follows.

Keep table cells to a phrase or a sentence. Put a longer qualification
directly below the table.

Before drawing a figure or writing an equation, read
[Mathematics and figures](math_figures_guide.md). It covers axes, color, and
alt text, and how to write inline and displayed math.

### Worked examples

A worked example has three parts: what is about to be computed, the code, and
what the output means.

- **Use the smallest case that shows the effect**, and say which fixture it is
  and which of its features matters here.
- **Introduce one new idea per code block.** Hide checks and plotting
  boilerplate with `# hide`, unless the check is what the page teaches.
- **Print only what the text discusses.** Select and round the values, with
  units in the names or the text, instead of printing a whole result
  dictionary.
- **Interpret the output.** Say which value to look at, what it is compared
  with (a limit, a rating, or another solve), and what it means for the
  network or for the reader's next step. To call a value large, small, or
  typical, give the reference that makes it so.

For example, "The minimum voltage is 0.91 pu" leaves the reader to judge. "The
lowest voltage is at the end of the feeder and is below the 0.94 pu limit
declared in this case, so this operating point is not acceptable" tells them
what was found.

### Voice

- **Address the reader as "you"** in tutorials and how-to guides. Use "we"
  only for decisions the maintainers made ("we keep the network as a plain
  dictionary").
- **Use the present tense and the active voice.** "`analyze` returns a
  report", not "a report will be returned by `analyze`".
- **Write reasoning in paragraphs.** An argument needs connected sentences; a
  bulleted list hides how its steps follow from each other. Use a list for
  steps or items the reader will scan, and a
  [diagram or table](#Diagrams-and-tables) for structure and comparison.
- **Use bold rarely.** Bold a term where it is defined, the label of a list
  item (as on this page), or the one warning a reader must not miss. If every
  paragraph has bold text, none of it stands out.
- **Keep sentences short and put the subject and its verb close together.**
  Start a sentence with what the reader already knows and end it with what is
  new.
- **Use one term for one thing.** Use the canonical component name from the
  [data model conventions](../conventions.md) (for example `ibr`, not
  "inverter", for the component). Do not switch between synonyms for variety.

### Claims and evidence

The docs make claims about physics and numerics, and readers act on them.

- **State where a number comes from.** A voltage, error, or speedup in prose
  comes from an executed example on the same page, a test, or a cited source.
  Say which, and give the unit.
- **Claim only what the evidence supports.** Agreement with OpenDSS supports
  a claim that the two tools agree on deliberately aligned cases. A
  closed-form fixture supports a claim about the checked observable, in the
  fixture's stated domain. Neither is validation against field measurements,
  which answer a different question. Name the reference and the tolerance, or
  link to the entry in `knowledge/validation_matrix.toml`. The
  [verification design](../verification/design.md#What-the-evidence-establishes)
  page sets out what each kind of evidence can and cannot show. Do not call
  solver output "exact".
- **Name an approximation, and give its size if it is known.** "The tap
  referral is approximate; against OpenDSS on the test decks the voltage error
  is below N %" is useful. "The model is highly accurate" is not. When nobody
  has measured the error, say so: "the error has not been quantified" is an
  honest statement. The approximate series merge in `simplify_network` says
  this of itself in its Finding message.
- **Give the domain.** Say when a statement holds only for radial networks,
  for four-wire systems, or for one formulation.
- **Link scientific claims to the book.** Where a claim has a `PSK-*` identity
  in `multi-graph-book`, link to it rather than restating or revising it here
  (see `ARCHITECTURE.md`).
- **Show both sides of a decision.** When a how-to guide teaches a check or
  a decision, run one case that passes and one that fails, and assert both
  outcomes. A check demonstrated only on the passing side can be wrong
  without anyone noticing.
- **Mark what is not done.** "Not supported" is better than silence, and much
  better than an implied capability.
- **Describe the package as it is.** A page is read long after it is written,
  by someone who has not followed the repository. Do not cite this
  repository's issues or pull requests, and do not narrate how the code used
  to behave or what is planned: state what the package does and does not do.
  History belongs in the changelog and the pull request. A dated measurement
  ("recorded in November 2026 with PowerIO 0.11.12") is provenance and stays,
  as does a link to an upstream issue next to the affected version.
  `scripts/check_docs_markdown.py` rejects the references.

### Exemplar pages

These pages show the conventions working. Read the one for your page type
before you start.

| Page type | Exemplar |
|---|---|
| Tutorial | [SWER case study](../tutorial_swer.md) |
| How-to guide | [Tabulate, export and plot a result](../howto_results.md) |
| Reference | [OPF solution exchange file](../solution_file_reference.md) |
| Explanation | [Marginal prices at electrical ports](../dlmp_explained.md) |
| Developer policy | [Test tolerances](style_guide.md#Test-tolerances) |

What to notice in each:

- **Marginal prices** opens with a question an engineer would ask, what one more
  kilowatt costs, and shows that the answer depends on which withdrawal is
  meant: phase to neutral, phase to earth, or balanced. A researcher can then
  follow the derivation, and each worked case is pinned by a test against
  evidence that does not read the engine's duals.
- **SWER case study** defines the domain
  term for readers new to it, cites its sources, and uses only numbers that
  the page computes.
- **Tabulate, export and plot a result** names each section after a task. It
  solves the same feeder at two load levels so that the tables change, says
  after each output what it shows, and ends with what the tables leave out.
- **OPF solution exchange file** puts the file layout in tables, checks one
  file that passes and one that fails, and closes with what a passing file
  does and does not establish.
- **Test tolerances** says what sets every rule, and is honest about what the
  check cannot see.

## Patterns to avoid

Generated text, and hurried human text, falls into recognizable habits.
Readers notice them and trust the page less. Check a finished draft against
this table as a last pass. It is a list of surface habits, and passing it
says nothing about whether the claims are right: a fluent sentence that drops
a qualification does more harm than any pattern below.

| Pattern | Example | Write instead |
|---|---|---|
| Praise words | `robust`, `powerful`, `seamless`, `comprehensive`, `cutting-edge` | The property and its evidence: "converges from a flat start on N of M test decks" |
| Filler and minimizers | `simply`, `just`, `easily`, `it is worth noting that`, `importantly` | Delete the word; if the point matters, the sentence shows it |
| Inflated verbs | `leverage`, `utilize`, `delve into`, `facilitate`, `ensure` (when nothing is checked) | `use`, `look at`, `help`, `check` |
| "Not X, it is Y" | "The preference is not stylistic — it is a stance" | State Y directly |
| Groups of three adjectives | "smooth, exact, and numerically robust" | The one or two properties you can back with evidence |
| Bold mid-sentence | "there is **no surviving branch**, and it is dropped" | Plain text; let the sentence carry the emphasis |
| Chains of em dashes | Three asides in one paragraph | A period or a colon; at most one dash pair per paragraph |
| Comparison written as prose | Three sentences that each describe one case by the same attributes | A table with one row per case |
| Output without interpretation | A printed result followed by the next heading | Which value matters, compared with what, and what follows from it |
| Stacked hedges | "This may potentially help in some cases" | One claim and its domain: "This helps when the feeder is radial" |
| Summary paragraph that repeats the page | "In summary, this page showed…" | End with the next step or a link |
| Headings as questions or slogans | "Why does this matter?" | A heading that names the content: "Effect on voltage limits" |

Words in this table are fine as technical terms. "Robust optimization",
"Robust Opti-KRON", and a publication title containing "comprehensive" stay as
they are.

### Before and after

These passages are adapted from current pages. Each rewrite keeps every
qualification of the source: the scope of a bound, the cases a rule covers,
and which check applies where. Smoother prose is the easy part; check the
scope of the claim against the source before checking the style.

> **Before:** unlike a series line merge, there is **no surviving branch to
> project the limit onto**, and it is simply dropped (`SWITCH_LIMIT_DROPPED`,
> warning).
>
> **After:** What happens to a current limit depends on what is merged:
>
> | Operation | Current limit afterward |
> |---|---|
> | Merge of series-only segments | The tighter effective rating of the segments, per conductor |
> | Approximate merge of π sections | No promise about segment current limits |
> | Collapse of a switch | Dropped, because no branch is left; the `SWITCH_LIMIT_DROPPED` warning is raised |

> **Before:** This note documents how BMOPFTools encodes the droop so that the
> OPF stays smooth, exact to a controllable tolerance, and numerically robust.
>
> **After:** This note shows how BMOPFTools encodes the droop so that the
> constraints stay twice continuously differentiable. Each softplus hinge
> differs from its kink by at most ``\varepsilon \log 2``, where
> ``\varepsilon`` is the smoothing parameter. For a droop curve built from
> hinges with slopes ``a_i``, the error is at most
> ``\bigl(\sum_i \lvert a_i \rvert\bigr)\, \varepsilon \log 2``, in the
> units of the curve's output.

> **Before:** BMOPFTools accepts all three but **prefers them in that order**,
> and the preference is not stylistic — it is the same "data-quality leverage >
> encoding fidelity" stance, applied one level down.
>
> **After:** BMOPFTools accepts all three and prefers them in that order,
> because each supports different checks. Geometry can be checked directly
> against physical construction: the GMR is within the radius, conductors do
> not overlap, and cable layers nest. Per-length and total matrices support
> only weaker checks, such as reciprocity and passivity.

## Beyond the docs site

### Docstrings

Start with one line that says what the function does, in the imperative
("Return the nodal admittance matrix of `net`."). Then give the arguments,
the return value with units, the domain, and the Finding codes it can raise.
Link to the page that explains the method instead of explaining it in the
docstring.

### Finding messages

Industry users read Finding messages more often than any page. A message
states:

1. the fact, with the element identifier ("Line `l12` has neither `i_max` nor `s_max`");
2. the consequence, if it is not obvious ("so the OPF does not limit its
   current");
3. what the user can do, when there is a clear action.

Do not apologize, do not say "please", and do not repeat the code in the
text. Consumers match the code, not the message, so a message can
be reworded freely; the rationale belongs in the
[finding-code reference](../findings.md).

### Pull requests and the changelog

Say what changed for a user of the package, then why, then how it was checked.
Give measured numbers with their source. A reviewer should not need to read
the diff to learn whether a public behavior changed.

## Tier 3: Preferred direction

- **Apply this guide to the pages you touch.** Many existing pages predate it.
  Do not rewrite a page only for style in a pull request that has another
  purpose; propose a separate one.
- **Split pages that do two jobs.** Some topic pages mix reference tables with
  explanation; new pages should not.
- **Keep word lists out of CI for now.** A prose linter such as
  [Vale](https://vale.sh) could flag the patterns above, but it would make the
  surface habits the most visible sign of compliance. The patterns are
  checked in review, after the claims.

## Sources

These rules draw on the following guides. Where one conflicts with a
convention of this project, the project's convention applies.

| Source | Used for |
|---|---|
| Google, developer documentation style guide: [tables](https://developers.google.com/style/tables), [images](https://developers.google.com/style/images) | Introducing tables and figures |
| [Diátaxis](https://diataxis.fr) | Page types and what each leaves out |

## See also

- [Mathematics and figures](math_figures_guide.md): the rules for pages with
  equations, plots, or diagrams.
- [Style guide](style_guide.md): code, spelling, and the Markdown build checks.
- [Data model conventions](../conventions.md): units, identifiers, and the
  canonical names to use in prose.
- [Contributing](contributing.md): the workflow these pages fit into.
