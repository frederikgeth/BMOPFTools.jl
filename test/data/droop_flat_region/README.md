# Zero-output IBR in a flat droop region

`zero_output_ibr.json` is a hand-written four-wire feeder: a 230 V source,
one 100 m line and one bus with two single-phase loads and two PV units under
the AS/NZS 4777.2 Volt-var and Volt-watt profile. `pv_live` has 1 kW
available. `pv_dark` has none (`p_min = p_max = 0`), as every PV unit has in an
evening snapshot. Its terminal voltage lies inside the Volt-var deadband, so a
spline encoding pins its reactive power at exactly zero. Ipopt then drives
its current to values near zero but not equal to it (1e-25 A to 1e-46 A).

It is the minimized witness for a numerical failure seen on two 538-bus ENWL
evening snapshots (`538bus_LN_t25_2000`, `538bus_LG_t25_2000`): with
`droop_encoding = :quadratic_spline` or `:cubic_spline`, Ipopt stopped with
"Error in step computation" after it had reached the primal solution.

The cause was the Hessian of the Volt-var and Volt-watt rows. They were
written on the bilinear power expression, so a term such as `-vr·ci` reached
MOI's ReverseAD as a product of three factors. For such a product, the
forward-over-reverse Hessian divides by each factor and cancels the result.
With a current near 1e-46 the cancellation error is about eps/|i|, about 1e30
on the Hessian diagonal. On this small case the same error appears at a
smaller scale. Before the fix, the SI-unit solve had a largest Hessian entry
of 2.7e4 against a true scale of 1e-3.

The rows now constrain the IBR's power auxiliaries `p_aux` and `q_aux`, which
are tied to the bilinear expressions by quadratic rows with exact second
derivatives. `droop_encoding_tests.jl` checks the invariant that follows from
bilinearity: the Hessian of the constraints does not change when the
current of `pv_dark` is moved from 1e-3 to 1e-40.

The line impedances and loads are chosen by hand and have no measured source.
Licensed CC BY 4.0 with the rest of `test/data` (see `../license.md`).
