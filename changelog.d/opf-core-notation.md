- The OPF model page's network, variables, objective and limits sections now
  use the notation of the specification pages (U, I, J) instead of their own
  real-part symbols (v^r, c^r). A new table on the notation page maps each
  quantity to the variable dictionary that holds it (`vr`, `cr_fr`, `cri`, …),
  for readers of `ctx.vars` and `model_hook!`. The per-element constraint
  sections are unchanged; they move to the element pages in later changes.
