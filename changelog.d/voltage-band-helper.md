- Voltage bands: every pass that sorts a voltage into LV/MV/HV/EHV now uses
  one helper with the documented convention (per-conductor nominal voltage,
  LV < 1 kV ≤ MV < 35 kV ≤ HV < 100 kV ≤ EHV). `augment_case` voltage bounds and
  declared-voltage fallbacks, and `I.DOM.GEN_LIKELY_IBR`, previously put a bus at
  exactly 1 kV in LV and one at exactly 35 kV in MV; they now agree with the
  feeder-reach bands and voltage-level labels.
