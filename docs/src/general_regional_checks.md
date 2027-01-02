# [General and regional checks](@id general-regional-checks)

This page is for anyone who wants to know which statements of an
[`analyze`](@ref) report hold for any network, and which depend on where the
network is. It explains why the regional part is off until you ask for it, what the
general part still assumes, and what a region setting does not do. To set a region,
see [Check a case against your region](@ref howto-regional-checks).

## Three kinds of judgment

| Kind | Example | Rests on |
|---|---|---|
| Consistency | A neutral with no path to earth (`E.PROV.FLOATING_NEUTRAL`), a line that names a missing bus | Physics, or the definition of the data model. It holds everywhere |
| Screening norm | A load with a power factor below 0.70 (`W.DOM.LOAD_PF_LOW`), a low-voltage feeder longer than 1 km (`I.OPS.FEEDER_LONG`) | Experience, written down as a threshold you can change |
| Regional comparison | A transformer whose impedance lies outside the band of Western Australian units (`W.PROV.XFMR_Z_ATYPICAL`) | Documents of one region: purchase specifications, standards, utility manuals |

The first two kinds run on every case. The third runs only when you name a region or
an earthing profile, because the same value can be usual in one country and odd in
another. A case does not state where its network is, and its frequency, voltages or
wiring fit several countries, so `analyze` does not guess. The
report says what was left out instead.

Recognizing a wiring practice is not a regional comparison. Split-phase services,
single-wire earth-return lines and multiple-earthed neutrals are recognized from the
network itself, without a region
([System types and regional practice](@ref system-types)).

## What the regional checks compare

| Check | Compares | With | Setting |
|---|---|---|---|
| Transformer reference units | impedance, X/R, losses and rating of each `single_phase`, `center_tap`, `wye_delta` and `delta_wye` transformer; others are counted as not comparable | [reference units](@ref transformer-unit-reference) of the region | region |
| Standard conductors | the resistance of each linecode or wire whose name contains a conductor name | [standard conductors](@ref conductor-type-reference) of the region | region |
| Load placement | the share of load buses that hold several customers | the customers one service connection supplies there: two where looped services (one connection feeding two customers) are common, else one | region |
| Earthing practice | the ohm value of earth ties | the bands of one [earthing profile](@ref howto-earthing-profiles) | profile |

Load placement is the one that runs without a region too, with general limits.

The earthing profile is not chosen by the region. A profile encodes one document, and
practice differs between the utilities of one country, so you select the document.

## Which regions have data

A check that has no data for a region reports `not_covered`. It is then not
replaced by the data of a neighbor: a German transformer is not compared with the
units of `EU`, and a Victorian one is not compared with those of Queensland. The table
is made from the data of this version by running `analyze` with each region:

```@eval
using BMOPFTools, Markdown
net = parse_bmopf(joinpath(pkgdir(BMOPFTools), "test", "data", "profiler_systems", "au_men_four_wire.json"))
declared = Set(vcat([transformer_unit(id).region for id in transformer_units()],
                   [conductor_type(id).region for id in conductor_types()]))
rows = ["| Region | Transformer units | Standard conductors | Customers per connection |", "|---|---|---|---|"]
for region in sort!(collect(declared))
    report = analyze(net; region)
    status = Dict(c["check"] => c["status"] for c in report.results[:regional_checks]["checks"])
    mark(check) = status[check] == "not_covered" ? "not covered" : "yes"
    customers = report.results[:service_areas]["load_placement"]["customers_per_connection"]
    push!(rows, "| `$region` | $(mark("transformer_reference")) | $(mark("conductor_reference")) | $customers |")
end
Markdown.parse(join(rows, "\n"))
```

- A region with a suffix also uses the data of the region it lies in: `AU-VIC` has the
  conductors of `AU`.
- `AU` has no transformer units of its own. It stands for both Australian regions: each
  transformer is compared with the units of either that match its voltages. The
  Queensland three-phase units have a 433 V secondary and the Western Australian ones 415 V.
- `GB` and `UK` mean the same.

## General does not mean free of assumptions

The general checks need defaults, and some fit one kind of network better than
another. These are the ones to look at first when a Finding seems wrong for your network:

| Setting | What the default assumes | Who may want to change it |
|---|---|---|
| `operational.feeder_length` | Planning norms from mostly European low-voltage and 11 kV networks | Owners of long rural and single-wire feeders |
| `provenance.dss_defaults.kv_v`, `basekv_v` | 12.47 kV and 115 kV are values OpenDSS filled in. They are also real North American voltages | Users of a genuine 12.47 kV feeder imported from OpenDSS |
| `provenance.load_placement.reference_share` | One customer per service connection | Networks with looped services: set the region |
| `domain_rules.pf_min` and the other screens | Judgment, not a standard | Anyone with a house rule |

The voltage-level pass reads standard voltages too, those of 50 Hz or of 60 Hz systems according to
`meta.frequency`. It uses both lists when the case states no frequency, so state it.

[Configure thresholds](@ref howto-thresholds) shows how to change a setting and keep it with a project.

## What a region setting does not do

- **It is not a compliance check.** The reference units and conductors are typical
  equipment, not limits. A Finding asks you to look at a value, and a
  case without one may still break a local code.
- **It sets no voltage limits.** Those come from the case, or from the
  [grid-code presets](grid_code_reference.md) when you add them to a case.
- **It writes nothing.** Filling in transformer data or ratings is the work of
  [`augment_case`](@ref), whose passes have `region` settings of their own under `[augment]`.
  Comparing and writing are kept apart, so that setting a region for a report
  cannot change a case. They also read region codes more strictly: the
  transformer pass takes only the codes of the unit library, so `UK` and not `GB`, and it refuses `AU`.
