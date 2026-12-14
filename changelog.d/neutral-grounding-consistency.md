- Every transformer builder now applies the same rule to a winding-neutral
  grounding impedance (`r/x_neutral`, OpenDSS `rneut`/`xneut`):
  - **Imported three-winding units.** On an `n_winding` unit imported by
    `from_dss`, a winding `rneut` used to make the passive Ybus refuse the
    case, while the OPF ignored it and left that neutral floating. `from_dss`
    now writes it as an explicit grounding at the winding's neutral: a shunt
    `1/(R_n + jX_n)`, or a perfectly grounded terminal for a zero impedance.
    A single-phase wye winding (`lv.1.4`) is grounded at its second terminal,
    where OpenDSS stamps `rneut`; on a delta winding the fields are dropped.
    The repair is recorded in `_meta["powerio_intake_repairs"]`, and the
    result agrees with OpenDSS.
  - **Declared neutral labels.** The transformer admittance primitives now
    find the neutral from the case's declared terminal roles, as the OPF does.
    A neutral with a label other than `n` used to lose its grounding branch in
    the Ybus, and a wye–delta unit with such a neutral was refused there.
  - **A neutral impedance that has no neutral to ground.** This means a finite
    impedance on a delta side, on a side without a neutral terminal, or on a
    regulator or `n_winding` unit. The OPF refused these cases, while the Ybus
    warned and ignored them. Both now refuse them with the same message, and
    validation reports the new `E.DOM.XFMR_NEUTRAL_UNSUPPORTED` before either
    is built. `from_dss` drops such fields from two-winding units, as OpenDSS
    ignores them. A zero impedance on such a side grounds nothing and is still
    accepted.
