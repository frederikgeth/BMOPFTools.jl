- Transformer and regulator tap bounds follow one documented rule (#752).
  - **Both bounds, positive and ordered:** the tap is a free OPF variable, as
    before.
  - **Equal bounds:** the tap is now fixed at the bound, even when the stored
    `tap`/`tap_ratio` differs. Before, it was fixed at the stored tap.
    Validation notes this as `I.DOM.XFMR_TAP_FIXED_AT_BOUND`.
  - **Malformed bounds:** one bound only, inverted bounds, a bound ≤ 0, or a
    non-finite bound used to fix the tap silently. The OPF build now refuses
    such a case, and validation reports `E.DOM.XFMR_TAP_BOUNDS_INVALID`.
  - **Open-delta regulators:** a one-entry or scalar `tap_ratio_min`/
    `tap_ratio_max` now applies to both regulators, as `tap_ratio` does. It
    used to free only regulator 1, or neither. The warm start and the topology
    start values now also broadcast a one-entry `tap_ratio` to regulator 2.
    `project_solution` fixes each regulator at its own solved ratio for these
    bound forms, and the bundled schema accepts them.
  - Editing the bundled JSON schema now recompiles the package, so a cached
    build no longer validates against the previous schema.
