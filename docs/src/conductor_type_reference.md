# [Standard overhead conductors](@id conductor-type-reference)

The standard bare overhead conductors in `data/conductor_types.toml`, with the source or labeled assumption behind every value. A conductor is one construction of a conductor standard, such as AS/NZS 1531 AAC 1350 "Moon" (7/4.75 mm) or ASTM B232 ACSR "Linnet" (26/7). Every maker builds a standard construction to the same dimensions, so a manufacturer's catalog may be the source of its electrical values.

| Series | Region | Standard | Conductors | Sources |
| :-- | :-- | :-- | --: | :-- |
| `AU-AAC1350`, `AU-AAAC1120` | AU | AS/NZS 1531 | 36 | Prysmian Australia 2022; Ergon STNW3361 (temperature coefficients) |
| `AU-ACSR-GZ`, `AU-ACSR-AC` | AU | AS/NZS 3607 | 36 | Prysmian Australia 2022 |
| `AU-HDCU`, `AU-SC-GZ`, `AU-SC-AC` | AU | AS 1746, AS 1222.1, AS 1222.2 | 19 | Prysmian Australia 2022; Ergon STNW3361 |
| `US-ACSR`, `US-AAC` | US | ASTM B232, ASTM B231 | 100 | General Cable TransPowr catalogs |
| `US-IEEE` | US | IEEE PES radial test feeders | 15 | Kersting 2000, Table 3 |

A conductor's ampacity is not one number. [`conductor_ratings`](@ref) returns every published rating of a conductor, each with the conditions its rating table states (ambient temperature, wind, solar radiation, surface emissivity and absorptivity, maximum conductor temperature, normal or emergency duty) and the region where the table applies. Choose the rating whose conditions describe the network. [`conductor_wire_data`](@ref) returns a `wire_data` entry for [`compile_linecode`](@ref), optionally with one chosen rating as `i_max`.

A value no source or assumption gives is `nothing`, not a guess. Values a source prints inconsistently are left out and the conductor's `note` says so. `conductor_type(id).provenance` returns the basis of every field; the data file lists each source's known misprints.

```@docs
conductor_types
conductor_type
conductor_ratings
conductor_wire_data
```
