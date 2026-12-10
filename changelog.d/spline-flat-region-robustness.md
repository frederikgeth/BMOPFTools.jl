- IBR Volt-var and Volt-watt rows now constrain the unit's power auxiliaries
  (`opf_ibr_power_key`) instead of the bilinear `v·i` power expression. Inside
  a nonlinear row, MOI's Hessian of a product of three or more factors divides
  by each factor. A unit with no available power, held in a flat curve region
  by a spline encoding, converges to a current near 1e-46 A, and the division
  put entries near 1e30 on the Hessian. Ipopt then stopped with "Error in step
  computation" on two 538-bus ENWL evening snapshots that softplus solved.
  The model is mathematically unchanged. Both snapshots now solve under every
  encoding. The minimized witness is `test/data/droop_flat_region/`.
