### Changed

- The no-load-connected certificate of `check_operability` also tries
  shifted regions, centered at the no-load voltages, midway to the solved
  point, and at the solved point, with a shape from each coil's voltage drop.
  The fixed-point residual at the center is computed exactly with one solve,
  which keeps the cancellation between phases and between loads and
  generation that bounding the whole current through |K| loses. Only the
  variation of the currents over the region is bounded through |K|. The
  certified load-scale bound is the best over the regions
  (`region_at_bound`), and `regions` reports each one. On ScalingOPF feeders
  the bound rises from 1.06 to 2.22 (mvlvmeshed, 60 % PV export) and from
  0.23 to 0.68 (Harrow, 60 % PV export). All the regions share one pass of
  blocked sparse solves whose sums enter matrix products.
