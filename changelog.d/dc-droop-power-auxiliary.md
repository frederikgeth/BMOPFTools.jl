- The DC converter droop row (`dc_control = "droop"`, spline and softplus
  encodings) now constrains the sum of the converter's per-phase power
  auxiliaries instead of the bilinear AC power `Σ v·i`, for the same reason as
  the IBR Volt-var and Volt-watt rows. A converter held at zero power in
  the droop deadband put entries near 1e26 on the constraint Hessian of a
  two-converter witness. The model is mathematically unchanged. The witness is
  `test/data/droop_flat_region/zero_output_dc_converter.json`.
