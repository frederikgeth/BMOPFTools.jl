- `I.DOM.XFMR_FREE_TAP_NO_CUSTOMERS` names each transformer or regulator whose
  tap the OPF may choose although no load, generator or IBR is downstream. It is
  not raised when the secondary is tied to another supply, or when a capacitor or
  a shunt with a susceptance on a phase is downstream. A bank of single-phase units
  is judged as one transformer. The opt-in recipe `FixRecipe(apply_fix_unloaded_taps = true)`, pass
  12 of `fix_case`, holds such taps at the declared value, logs each change, and
  skips a unit whose downstream voltage limits may not hold there (#973).
