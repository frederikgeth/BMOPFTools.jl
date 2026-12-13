- `transformer_yprim` and the OPF now refuse a `wye_delta` or `delta_wye`
  unit that is not three-phase. Both accepted two delta conductors and
  stamped three-phase geometry on them, producing a meaningless matrix.
- The transformer `Yprim` comparison on the power-flow decks now holds the
  imported primitive, plus its core shunt, to 1e-11 of OpenDSS with
  `ppm_antifloat=0` (was 1e-2), and checks that OpenDSS's default anti-float
  term is a ppm-scale inductive diagonal.
- The admittance specification now states what the transformer blocks leave
  out (saturation, frequency-dependent resistance, capacitance, three-limb
  zero-sequence magnetizing) and why OpenDSS's anti-float term is not
  modeled. It gives the actual placement of a regulator's no-load shunt (from
  side, where OpenDSS uses winding 2) and documents that `no_load_shunt` with
  `winding = 2` reproduces OpenDSS, now tested against OpenDSS's `Yprim`.
