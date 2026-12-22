- `merge_series_lines` and `simplify_network` read a line without `length` as
  1 m, as the rest of the package does, instead of 0 m. Two such lines used to
  merge into a line of length zero, which `ybus_passive` treats as a dead short;
  they now merge into 2 m. For inline-impedance lines, whose `length` is only
  descriptive, the merged line has a `length` only when both segments declare
  one. Checked against the series impedance worked out from the linecode by hand.
