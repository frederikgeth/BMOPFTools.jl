# [Compare earthing with a design practice](@id howto-earthing-profiles)

The profiler judges the size of an earth tie by ratios that hold at any
voltage and in any country (see
[The size of an earth tie](@ref earth-tie-size)). It does not know which
earthing practice your network follows, and it does not guess. This page shows
how to tell it (a [region setting](@ref howto-regional-checks) does not): you select a design-practice profile, and electrode values
outside the bands of that practice are reported as
`I.PROV.EARTH_OUTSIDE_PROFILE`.

## Select a shipped profile

Set `provenance.earthing.profile` to the name of a profile and pass the
configuration to [`analyze`](@ref). The Australian multiple-earthed-neutral
fixture has a 10 Ω electrode at the transformer and 30 Ω electrodes at two
customers, about 6 Ω in parallel. One Australian distributor prescribes at
most 1 Ω for the combined HV and LV earth of a transformer site, and against
that figure the fixture's neutral stands out:

```@example profiles
using BMOPFTools

net = parse_bmopf(joinpath(pkgdir(BMOPFTools), "test", "data", "profiler_systems",
                           "au_men_four_wire.json"))
outside(report) = [f for f in report.findings if f.code == "I.PROV.EARTH_OUTSIDE_PROFILE"]

@assert isempty(outside(analyze(net)))            # hide
cfg = load_config()
cfg["provenance"]["earthing"]["profile"] = "western_power_2018"
v = only(only(outside(analyze(net; config = cfg))).detail["values"])
println(v["scope"], " ", v["section"], " (buses ", join(v["buses"], ", "), "): ",
        v["quantity"], " = ", round(v["value"]; digits = 1), " Ω, allowed ", v["allowed"])
@assert v["quantity"] == "parallel_earth_ohm" && 5.9 < v["value"] < 6.1 # hide
nothing # hide
```

With no profile selected, the default, the same case raises nothing (the
block asserts it). A value outside a band means "check this value, or the
choice of profile": the 1 Ω applies where the HV and LV earths of a site are
combined, which the model does not record. It is not a classification of the
earthing system.

## The shipped profiles

Each band records the source it was read from, and the finding repeats it in
`detail["values"][k]["source"]`. The figures are upper limits or typical
ranges; the sources are listed in the [bibliography](references.md#refs)
(refs. 81 to 88 and 90).

| Profile | What it compares | Allowed | Source |
|---|---|---|---|
| `nec_nesc_made_electrode` | impedance of every finite neutral earth tie up to 1 kV to ground | at most 25 Ω | NEC 250.53(A)(2) and NESC Rule 096D (United States) |
| `ena_g12_pme` | impedance of a low-voltage earth at a transformer; all earths of a low-voltage neutral section in parallel | at most 20 Ω, for each of the two quantities | ENA ER G12, as applied in ENWL ES333 (protective multiple earthing, United Kingdom) |
| `western_power_2018` | all earths of a low-voltage neutral section in parallel, as the combined HV and LV earth of its transformer site | at most 1 Ω | Western Power prescribed values of 2018 (one Western Australian distributor) |
| `stromnetz_berlin_vn37` | all earths of a low-voltage neutral section in parallel | at most 2 Ω | Stromnetz Berlin VN 37 of 2016 (one German operator's rule for networks with a combined neutral and protective conductor, TN-C) |
| `ieee_142_resistance` | nominal tie current of a resistive star-point earth above 1 kV line to line | 10 A or less up to the 5 kV class, or 100 A to 1000 A at any voltage | IEEE Std 142-2007 (industrial and commercial systems) |

Each profile is named after the document it encodes, not after a country:
none of them is a national requirement, and practice differs between the
utilities of one country. Five limits matter when you read a result.

- Current earthing standards (IEEE Std 80, EN 50522, AS 2067) design to the
  earth potential rise and touch voltage under a fault, not to an ohm value.
  This package computes no fault current, so a profile can only compare the
  ohm values and currents that older rules of practice state.

- The 25 Ω of the US codes is the value above which a second electrode is
  added, not a required resistance: a 30 Ω rod with a second rod beside it
  complies and is still reported. The figure concerns a service electrode or
  a single-grounded system. For a multigrounded neutral the NESC asks for a
  number of grounds per mile and gives no ohm value, so the band stops at
  1 kV to ground. Whether the figure binds your network is your call.
- The Western Power figure that the model can see is the 1 Ω for a combined
  HV and LV earth. Its limits for an HV electrode (30 Ω, or 10 Ω for larger
  ground-mounted transformers) concern an electrode that a model with a
  three-wire medium-voltage network does not hold, so they are not compared.
- No source gives a lower limit for an electrode, so a shipped profile does
  not report a value that is too small, such as a conductance entered as
  ohms. Define a band with a floor for that (next section).
- A customer electrode of a TT installation is not connected to the supply
  neutral, so it is not part of the network model and no profile can see it.

The nominal tie current of `ieee_142_resistance` is the nominal voltage to
ground divided by the resistance. The ranges are typical practice for
industrial and commercial systems: high-resistance grounding up to the 5 kV
class, low-resistance grounding at any voltage. Utility networks follow other
practice, and low-voltage star points are not compared:

```@example profiles
mv = deepcopy(net)
empty!(mv["shunt"])
xf = mv["transformer"]["delta_wye"]["sub"]
xf["v_nom_from"] = 33e3; xf["v_nom_to"] = 11e3
mv["voltage_source"]["grid"]["v_magnitude"] = fill(33e3 / sqrt(3), 3)
xf["r_neutral_to"] = 127.0                         # 11 kV / √3 / 127 Ω = 50 A
cfg["provenance"]["earthing"]["profile"] = "ieee_142_resistance"
v = only(only(outside(analyze(mv; config = cfg))).detail["values"])
println(v["quantity"], " = ", round(v["value"]; digits = 1), " A, allowed ", v["allowed"])
@assert isapprox(v["value"], 11e3 / sqrt(3) / 127; rtol = 1e-12) # hide
nothing # hide
```

At 11 kV only the low-resistance range (100 A to 1000 A) is typical, so a
50 A resistor deserves a look; it is unusual, not a violation. A 16 Ω
resistor, 400 A, is in the low-resistance range and raises nothing:

```@example profiles
xf["r_neutral_to"] = 16.0
println(length(outside(analyze(mv; config = cfg))), " values outside the profile")
@assert isempty(outside(analyze(mv; config = cfg))) # hide
nothing # hide
```

## Define your own practice

A profile is a table under `provenance.earthing.profiles`. Write the bands
your utility uses, with the document they come from, in the TOML file that
holds your other thresholds (see [Configure thresholds](@ref howto-thresholds)).
This one adds a floor, which catches the conductance-as-ohms slip:

```@example profiles
write("earthing_rules.toml", """
[provenance.earthing]
profile = "my_utility"

[provenance.earthing.profiles.my_utility]
description = "Distribution earthing manual, section 4"
bands = [
  { role = "customer",    quantity = "impedance_ohm", allowed = [[1.0, 100.0]], source = "earthing manual 4.2" },
  { role = "transformer", quantity = "impedance_ohm", allowed = [[0.0, 10.0]],  source = "earthing manual 4.1" },
]
""")
slip = deepcopy(net)
slip["shunt"]["men_1"]["G_1_1"] = 30.0              # meant 30 Ω, entered as 30 S
finding = only(outside(analyze(slip; config = load_config("earthing_rules.toml"))))
v = only(finding.detail["values"])
println(v["bus"], ": ", round(v["value"]; sigdigits = 3), " Ω, allowed ", v["allowed"],
        " (", v["source"], ")")
@assert v["bus"] == "lv1" # hide
@assert isempty(outside(analyze(net; config = load_config("earthing_rules.toml")))) # hide
nothing # hide
```

The unchanged fixture, with 10 Ω and 30 Ω electrodes, is inside both bands
(the block asserts it).

A band has these keys:

| Key | Meaning | Default |
|---|---|---|
| `scope` | `"point"` (one earth tie) or `"section"` (one conductor section with its earths) | `"point"` |
| `quantity` | point: `impedance_ohm`, `r_ohm`, `nominal_tie_current_a`, `nominal_tie_current_ratio`, `conductor_ratio`; section: `parallel_earth_ohm`, `earth_return_share` | required |
| `allowed` | one or more `[min, max]` intervals; a value in none of them is reported | required |
| `role` | `source`, `transformer`, `customer`, `network` or `any` (point bands) | `"any"` |
| `terminal_role` | `neutral`, `phase` or `any` (point bands) | `"neutral"` |
| `v_min`, `v_max` | nominal voltage to the reference, in volts, that the band applies to | 0, no limit |
| `resistive_only` | skip ties whose reactance exceeds their resistance | `false` |
| `source` | where the figure comes from; repeated in the finding | `""` |

The quantities are those of `results[:provenance]["earth_points"]`, described
in the [analysis result keys](analysis_results.md). An unknown profile name,
an unknown band key or a malformed interval stops `analyze` with an
`ArgumentError` that names the key.

## Related

- [The size of an earth tie](@ref earth-tie-size) explains the measures
  and the findings that need no profile.
- [Accept and track findings](howto_accept_findings.md) records a decision
  about a value you have checked.
