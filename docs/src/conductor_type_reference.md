# [Standard overhead conductors](@id conductor-type-reference)

This page lists the standard bare overhead conductors in `data/conductor_types.toml` and the functions that read them and derive their series parameters. Use it to look up a conductor by code name, find the published ratings for your region, or build a `wire_data` entry for [`compile_linecode`](@ref).

## Primitive data and derived parameters

The catalogue holds primitive data only: the stranding, the materials, the overall diameter, the DC resistance at 20 °C and its temperature coefficient, each with the source or labeled assumption behind it. It holds no impedance. A conductor is one construction of a conductor standard, such as AS/NZS 1531 AAC 1350 "Moon" (7/4.75 mm) or BS EN 50182 AAAC "Oak" (7/4.65 mm). Every maker builds a standard construction to the same dimensions, so a manufacturer's catalog may be the source of its values.

[`conductor_parameters`](@ref) derives the geometric mean radius (GMR) and the AC resistance from these data with [`stranded_conductor_parameters`](@ref), and [`compile_linecode`](@ref) then applies Carson's equations to a line geometry. The two layers are separate on purpose: a better conductor model (for example a finite-element cable model) can replace the calculation without touching the data. The models are:

- **GMR:** equal current in every conducting wire, from the exact geometric mean distance of the strands; a steel core carries no current.
- **AC resistance:** the exact skin effect of the equivalent tube (the conducting layers' annulus), from coupled concentric shells.

The models decline, returning `nothing` with the reason in `caveats`, where they do not hold:

| Case | `gmr` | `r_ac` | Why |
| :-- | :-- | :-- | :-- |
| Steel conducting wires (`AU-SC-GZ`, `AU-SC-AC`) | `nothing` | `nothing` | The internal impedance of magnetic wire is not modeled |
| A core sharing its layer with aluminium wires (3/4, 4/3) | `nothing` | `nothing` | Standards do not fix the wire arrangement |
| Steel core under one aluminium layer (6/1, 6/7) | `nothing` | `nothing` | The layer's net helical current magnetizes the core |
| Steel core under three aluminium layers (54/7) | derived | `nothing` | The core loss adds a few percent to the AC resistance |

`core_magnetization = :neglect` returns the nonmagnetic values for the last two rows with a caveat: the GMR is then an upper bound and the AC resistance a lower bound. Published values show the size of what is neglected: single-layer ACSR GMRs are 15 % to several times smaller than the nonmagnetic value, depending on the current at which the publisher measured them.

`test/conductor_types_tests.jl` checks the derived values against published ones kept as oracles in `test/data/conductor_types/published_impedances.toml`:

| Conductors | GMR | AC resistance |
| :-- | :-- | :-- |
| Homogeneous (AAC, AAAC, HDCU), AU and US | within 1 % | within 2.5 % |
| Two-layer ACSR | within 1.5 % | within 2.5 % |
| Three-layer ACSR | within 1 % | declined |

The closed-form checks, the skin effect of a solid rod (Kelvin functions) and two publishers' GMR factors for concentric stranding, are in `test/stranded_conductor_tests.jl`.

## Series

| Series | Region | Standard | Conductors | Sources |
| :-- | :-- | :-- | --: | :-- |
| `AU-AAC1350`, `AU-AAAC1120` | AU | AS/NZS 1531 | 36 | Prysmian Australia 2022; Ergon STNW3361 (temperature coefficients) |
| `AU-ACSR-GZ`, `AU-ACSR-AC` | AU | AS/NZS 3607 | 36 | Prysmian Australia 2022 |
| `AU-HDCU`, `AU-SC-GZ`, `AU-SC-AC` | AU | AS 1746, AS 1222.1, AS 1222.2 | 19 | Prysmian Australia 2022; Ergon STNW3361 |
| `US-ACSR`, `US-AAC` | US | ASTM B232, ASTM B231 | 100 | General Cable TransPowr catalogs |
| `GB-AAC`, `GB-AAAC-AL3`, `GB-ACSR` | GB | BS 215, BS EN 50182 | 33 | Caledonian Cables catalog |
| `GB-AAAC-AL5`, `GB-HDC`, `GB-CDCU` | GB | BS EN 50182, BS 125 | 14 | Northern Powergrid IMP/001/011 (resistance); NGED SD8A/3 (stranding) |
| `DE-AL1`, `DE-AL1ST1A`, `DE-CU` | DE | DIN EN 50182, DIN 48201-1 | 68 | BDK Freileitungsseile 2015 |

Where no source prints a conductor's overall diameter (`GB-AAAC-AL5`, `GB-HDC`, `GB-CDCU`), it is the diameter of the stranding's wires in contact, and `conductor_type(id).diameter_from_stranding` is `true`.

## Ratings

A conductor's ampacity is not one number. [`conductor_ratings`](@ref) returns every published rating of a conductor, each with the conditions its rating table states (ambient temperature, wind, solar radiation, surface emissivity and absorptivity, maximum conductor temperature, normal or emergency duty) and the region where the table applies. Choose the rating whose conditions describe the network.

| Table | Region | Conditions |
| :-- | :-- | :-- |
| `prysmian_au_bohc_2022` | AU | ESAA D(b)5 summer day and winter night |
| `ergon_stnw3361` | AU-QLD | Ergon climate zones, seasons and times of day |
| `energex_00302` | AU-QLD-SEQ | Energex design ratings |
| `prysmian_us_transpowr_2020` | US | TransPowr catalog conditions |
| `nged_sd8a3` | GB-NGED | ENA ER P27 probabilistic, four seasons, 50/65/75 °C, pre-fault 3 % and post-fault 9 % exceedance |
| `npg_imp001011` | GB-NPG | ENA ER P27 / ACE 104, three seasons, 50/65/75 °C, 0 % and 3 % excursion |
| `bdk_freileitungsseile_2015` | DE | 80 °C conductor, 35 °C ambient, 900 W/m², 0.6 m/s, from an assumption |
| `bdk_copper_guide` | DE | guide values; conditions not stated |

A table whose conditions the source does not print, but that an assumption supplies, names that assumption in `conditions_basis`. A table with no stated conditions gives `max_conductor_C = nothing`.

## Gaps and misprints

A value no source or assumption gives is `nothing`, not a guess. Values a source prints inconsistently are left out and the conductor's `note` says so; the data file lists each source's known misprints. `conductor_type(id).provenance` returns the basis of every field.

[`conductor_wire_data`](@ref) returns a `wire_data` entry for [`compile_linecode`](@ref) with the derived GMR and AC resistance, optionally with one chosen rating as `i_max`. Where the model declines a value, the entry leaves it out and the engine's recorded cross-default applies.

## Matching a case to standard conductors

[`match_conductor_type`](@ref) identifies the standard conductor a linecode or `wire_data` entry describes from the code its id or `name` carries (`"MOON_3ph"` names Moon). The resistance then confirms or contradicts the name: a resistance band holds conductors of several materials and constructions, so it never identifies a conductor alone. With `provenance.conductor_reference.region` set, [`analyze`](@ref) runs the comparison for every linecode and wire and raises `W.PROV.CONDUCTOR_NAME_MISMATCH` where a name and a resistance disagree (see the [Finding reference](@ref findings-standard-conductors)).

```@docs
conductor_types
conductor_type
conductor_ratings
conductor_parameters
stranded_conductor_parameters
conductor_wire_data
match_conductor_type
```
