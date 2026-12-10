- Inverter power priority and Volt-var capability guards. A control profile
  may declare `priority`, `"REACTIVE"` (the default, and what the OPF
  models: a reactive law keeps its Q and the rating reduces P, as AS/NZS
  4777.2:2020 and IEEE 1547-2018 require) or `"ACTIVE"`. `"ACTIVE"` is refused:
  validation reports `E.INT.IBR_PRIORITY_UNSUPPORTED`, with evidence per coil
  of whether the two priorities would give the same law over the declared
  voltage window, and the OPF and power flow throw an `ArgumentError`. The
  new warning `W.DOM.VOLT_VAR_EXCEEDS_CAPABILITY` reports coils whose Volt-var
  curve asks, somewhere in the declared window, for reactive power that the
  reactive box, the apparent-power or current limit, a minimum power factor
  or the Volt-watt cap leave no active power for; the OPF would then keep the
  voltage away from that range. The Volt-var fields `p_min_for_q` and
  `p_min_for_q_max`, previously accepted and silently ignored, are now
  `E.INT.DROOP_UNSUPPORTED`, and the OPF skips such a law with a warning, as
  it does for other unsupported droop options. The declared droop window is
  read by one shared function in the package, used by the OPF builder (which
  narrows it to stamped limit rows and widens it by one ulp) and by the
  profiler. The `E.INT.DROOP_UNSUPPORTED` reference entry no longer claims
  that only `PN_PER_PHASE` is supported.
