# Writing guide

This page describes how BMOPFTools prose is written: the documentation site,
docstrings, Finding messages, and pull request descriptions. It applies to
people and to coding agents alike. Agents in particular should read the
[patterns to avoid](#Patterns-to-avoid) before writing a page.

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
- **Public names need docstrings.** `checkdocs = :public` fails the build when
  an exported or `public` name has no docstring on an API page.
- **Cross-references must resolve.** A broken `@ref` link fails the build.
- **Executed examples must run.** An `@example` or `@repl` block that throws
  fails the build.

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

### Voice

- **Address the reader as "you"** in tutorials and how-to guides. Use "we"
  only for decisions the maintainers made ("we keep the network as a plain
  dictionary").
- **Use the present tense and the active voice.** "`analyze` returns a
  report", not "a report will be returned by `analyze`".
- **Write in paragraphs** in explanations and tutorials. Use a bulleted list
  for steps, options, or items the reader will scan, not to break up an
  argument.
- **Use bold rarely.** Bold a term where it is defined, the label of a list
  item (as on this page), or the one warning a reader must not miss. If every paragraph has bold text,
  none of it stands out.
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
- **Say "validated" only for what a test checks.** Name the reference (OpenDSS,
  a closed form, a published value) and the tolerance, or link to the entry in
  `knowledge/validation_matrix.toml`. Do not call solver output "exact".
- **Name an approximation, and give its size.** "The tap referral is
  approximate; against OpenDSS on the test decks the voltage error is below
  N %" is useful. "The model is highly accurate" is not.
- **Give the domain.** Say when a statement holds only for radial networks,
  for four-wire systems, or for one formulation.
- **Link scientific claims to the book.** Where a claim has a `PSK-*` identity
  in `multi-graph-book`, link to it rather than restating or revising it here
  (see `ARCHITECTURE.md`).
- **Mark what is not yet done.** "Not yet supported" or "tracked in issue N"
  is better than silence, and much better than an implied capability.

### Equations

- Before an equation, say in one sentence what it means physically. A reader
  who skips the equation should still follow the page.
- Define every symbol, with its unit, at first use. Use the notation of the
  [conventions page](../conventions.md) and the
  [specification](../spec/index.md).
- Write inline math as ``` ``x`` ``` and display math in a `math` code block,
  as the style guide requires.

### Exemplar pages

These pages show the conventions working. Read one before writing a page of
the same type.

- [Accept and track findings](../howto_accept_findings.md): a how-to guide. It
  opens with the reader's situation, states the design decision plainly, and
  goes straight to code.
- [SWER case study](../tutorial_swer.md): a tutorial. It defines the domain
  term for readers new to it, cites its sources, and uses only numbers that
  the page computes.
- [Test tolerances](style_guide.md#Test-tolerances): a policy. Every rule says
  what sets it, and the page is honest about what the check cannot see.

## Patterns to avoid

Generated text, and hurried human text, falls into recognizable habits.
Readers notice them and trust the page less. Agents writing for this
repository should check a draft against this table before submitting it.

| Pattern | Example | Write instead |
|---|---|---|
| Praise words | `robust`, `powerful`, `seamless`, `comprehensive`, `cutting-edge` | The property and its evidence: "converges from a flat start on N of M test decks" |
| Filler and minimizers | `simply`, `just`, `easily`, `it is worth noting that`, `importantly` | Delete the word; if the point matters, the sentence shows it |
| Inflated verbs | `leverage`, `utilize`, `delve into`, `facilitate`, `ensure` (when nothing is checked) | `use`, `look at`, `help`, `check` |
| "Not X, it is Y" | "The preference is not stylistic — it is a stance" | State Y directly |
| Groups of three adjectives | "smooth, exact, and numerically robust" | The one or two properties you can back with evidence |
| Bold mid-sentence | "there is **no surviving branch**, and it is dropped" | Plain text; let the sentence carry the emphasis |
| Chains of em dashes | Three asides in one paragraph | A period or a colon; at most one dash pair per paragraph |
| Stacked hedges | "This may potentially help in some cases" | One claim and its domain: "This helps when the feeder is radial" |
| Summary paragraph that repeats the page | "In summary, this page showed…" | End with the next step or a link |
| Headings as questions or slogans | "Why does this matter?" | A heading that names the content: "Effect on voltage limits" |

Words in this table are fine as technical terms. "Robust optimization",
"Robust Opti-KRON", and a publication title containing "comprehensive" stay as
they are.

### Before and after

These passages are adapted from current pages.

> **Before:** unlike a series line merge, there is **no surviving branch to
> project the limit onto**, and it is simply dropped (`SWITCH_LIMIT_DROPPED`,
> warning).
>
> **After:** A series line merge moves the limit onto the merged line. A
> collapsed switch leaves no branch to carry it, so the limit is dropped and
> the `SWITCH_LIMIT_DROPPED` warning is raised.

> **Before:** This note documents how BMOPFTools encodes the droop so that the
> OPF stays smooth, exact to a controllable tolerance, and numerically robust.
>
> **After:** This note shows how BMOPFTools encodes the droop so that the
> constraints stay twice continuously differentiable, with a worst-case error of
> ``\varepsilon \log 2`` at the kink, where ``\varepsilon`` is the smoothing
> parameter.

> **Before:** BMOPFTools accepts all three but **prefers them in that order**,
> and the preference is not stylistic — it is the same "data-quality leverage >
> encoding fidelity" stance, applied one level down.
>
> **After:** BMOPFTools accepts all three and prefers them in that order, for
> the same reason it prefers semantic data elsewhere: the higher forms can be
> checked for physical realizability, and the lower ones cannot.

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
- **Check word lists mechanically.** A prose linter such as
  [Vale](https://vale.sh) could flag the patterns above in CI. Until one is
  added, they are checked in review.

## See also

- [Style guide](style_guide.md): code, spelling, and the Markdown build checks.
- [Data model conventions](../conventions.md): units, identifiers, and the
  canonical names to use in prose.
- [Contributing](contributing.md): the workflow these pages fit into.
