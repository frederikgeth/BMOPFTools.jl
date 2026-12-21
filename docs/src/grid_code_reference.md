# [Grid-code presets](@id grid-code-reference)

This page lists the grid-code presets in `data/grid_code_presets.toml`: the
steady-state voltage limits of supply standards, and the default
power-quality response settings of inverter standards. Use it to set a case's
voltage bounds from a named standard, or to see where the smart-IBR defaults
of [`augment_case`](@ref) come from and how firm they are.

## What each value rests on

Every value names its basis, in the format all equipment type libraries share:
a document that was read (grade A: a regulation or published standard; grade
B: any other document, such as a utility's statement of a standard or a
report that reproduces its table), or a labeled working assumption (grade C).
A corroborating document agrees with a value but does not define it.
[`grid_code_preset`](@ref) returns the basis of every field.

| Preset | Kind | Values | Basis |
| :-- | :-- | :-- | :-- |
| `EN50160` | voltage limits | LV and MV ±10 % of 230 V / the declared voltage | EN 50160:2010 (A) |
| `ANSI_C84.1_RANGE_A` | voltage limits | 114 V to 126 V on 120 V | ANSI C84.1 as cited by USDA RUS Bulletin 1724D-113 (B) |
| `ANSI_C84.1_RANGE_B` | voltage limits | 110 V to 127 V on 120 V | the same (B) |
| `AS61000.3.100` | voltage limits | 216 V to 253 V (−6 %/+10 % of 230 V) | assumption (C) |
| `AS4777.2_AUS_A` | inverter settings | Australia A volt-var and volt-watt | Jemena's settings summary (B); SA Power Networks agrees |
| `AS4777.2_AUS_B` | inverter settings | Australia B | assumption (C); Western Power's settings agree |
| `AS4777.2_AUS_C` | inverter settings | Australia C | assumption (C) |
| `AS4777.2_NZ` | inverter settings | New Zealand | assumption (C) |

The AS 61000.3.100 limits and the Australia C and New Zealand settings were
not read from the standards, which are sold by Standards Australia and
Standards New Zealand. Treat them as the package's working values until a
utility document or the standard confirms them.

## Voltage limits are statistics

Supply standards apply their limits to a statistic of measured values: EN 50160
to 95 % of the 10-minute means of each week, AS 61000.3.100 to the 1st and
99th percentiles. ANSI C84.1 Range A is a design range and Range B a range for
infrequent excursions. An OPF that holds every bus within the limits at every
period is therefore stricter than the standard, which is the usual planning
choice but not what the standard requires.

[`voltage_limit_recipe`](@ref) writes a preset's low-voltage limits as the
recipe's `vpn_lv_pu` and `vpp_lv_pu`, and its medium-voltage limits, where it
states them, as `vpn_mv_pu` and `vpp_mv_pu`:

```julia
net′, manifest = augment_case(net; recipe = voltage_limit_recipe("AS61000.3.100"))
```

## Inverter settings and the smart-IBR pass

The `[augment.smart_ibr.regions]` defaults in `config/default.toml` hold the
same values as the `AS4777.2_*` presets (`config_region` names the entry); a
test fails if the two copies differ. Pass 5 of [`augment_case`](@ref) reads
the configuration, so a study can still change a region's curve there.
IEEE 1547 categories are not in the catalog.

```@docs
grid_code_presets
grid_code_preset
voltage_limit_recipe
```
