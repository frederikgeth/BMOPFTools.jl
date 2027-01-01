# Data input formatting

This page covers how physical quantities are represented in the JSON data model:
units, the encoding of complex numbers and matrices, unit conversion, required and
optional fields, and permissible strings.

The foundational model is in the [Data input formatting page of the BMOPF specification](https://distribution-system-opt.github.io/math-and-data-model-specifications/stable/spec/data-format/). This page records where BMOPFTools extends it.

## BMOPFTools notes

- **Temperature.** The BMOPFTools `wire_data` and `line_geometry` objects (see the
  [line-geometry tutorial](../tutorial_line_geometry.md)) carry temperatures in °C, a
  second non-SI exception next to the specification's cost rate in \$/kWh.
- **Cost field name.** BMOPFTools reads per-phase energy prices (currency/kWh) from an
  element's `cost` field rather than the specification's `energy_cost_rate`; see
  [Objective](objective.md).
- **Numbers.** A number must be a JSON number. A `null`, a string or a Boolean in its
  place is not read as zero or one, or as an absent field: `analyze` reports it
  (`E.SCHEMA.TYPE`) and skips the checks that need the value, and the power flow and OPF
  refuse the case. They also refuse a list where one number belongs, as for `p_avail` of an IBR.
  The `null` entries below are the exception.
- **Unlimited `s_max` entry.** JSON has no infinity. In the `s_max` array of a line,
  linecode, generator or IBR, a `null` entry means that this coil or
  conductor has no apparent-power limit, as in `"s_max": [3000.0, 3000.0, null]`. `parse_bmopf` reads it
  as `Inf` and `write_bmopf` writes `Inf` as `null`. The array still has one entry per
  coil or conductor. A `null` in place of the whole array is refused.
- **Unlimited voltage entry.** The same holds for one conductor or pair in the bus arrays
  `v_min`, `v_max`, `vpn_min`, `vpn_max`, `vpp_min` and `vpp_max`: a `null` entry sets no
  limit there, as in `"v_min": [195.5, null, null]`. In memory it is `-Inf` in a minimum and
  `Inf` in a maximum. An entry of 0 is a stated limit, so the OPF has a row for it,
  except on a terminal that is perfectly grounded or whose voltage a source sets. A `null`
  in place of the whole array is refused by `parse_bmopf`, the functions that solve, and
  those that change, reduce or convert a case. `schema_check` and `analyze` report it, and
  `profile_solution` lists the limit as not assessed. Leave the field out instead.
