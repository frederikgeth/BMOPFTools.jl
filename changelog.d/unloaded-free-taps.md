- `I.DOM.XFMR_FREE_TAP_NO_CUSTOMERS` names each transformer or regulator whose
  tap the OPF may choose although no load, generator or IBR is downstream and the
  tap decides next to no power. The no-load power of shunts, capacitors, line
  charging and transformer cores downstream is estimated; the Finding is raised
  when the range of the tap changes it by at most 1 % of the rating. It is not
  raised when the secondary is tied to another supply. A bank of single-phase units or
  regulators is judged as one transformer, and each of its units is named. `results[:domain_rules]["unloaded_free_taps"]` lists
  all buses behind each named unit. The opt-in recipe
  `FixRecipe(apply_fix_unloaded_taps = true)`, pass 12 of `fix_case`, holds such
  taps at the declared value, logs each change with the estimate, and skips, with
  the reason, a unit whose tap matters or behind which a voltage limit, a rating
  or a current limit may not hold there (#973).
