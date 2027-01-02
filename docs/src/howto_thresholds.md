# [Configure thresholds](@id howto-thresholds)

Several checks compare a value with a threshold: a minimum power factor, a
feeder length that looks implausible, the impedance below which a line looks
like a switch. The defaults are order-of-magnitude norms, not standards. This
page shows how to change one and which are worth adapting first. The
[configuration reference](config_reference.md) lists every setting with the
Findings it drives.

## Change a threshold for one study

Load the defaults, change what you need, and pass the result to
[`analyze`](@ref):

```@example thresholds
using BMOPFTools

fixture = joinpath(pkgdir(BMOPFTools), "test", "data", "profiler_systems",
                   "eu_tn_four_wire.json")
net = parse_bmopf(fixture)
net["load"]["h3"]["q_nom"] = [3000.0]          # 4 kW at power factor 0.8

cfg = load_config()
println("default pf_min: ", cfg["domain_rules"]["pf_min"])
default_codes = [f.code for f in warnings(analyze(net))]
println("default : ", default_codes)

cfg["domain_rules"]["pf_min"] = 0.85           # a stricter house rule
stricter_codes = [f.code for f in warnings(analyze(net; config = cfg))]
println("stricter: ", stricter_codes)
@assert !("W.DOM.LOAD_PF_LOW" in default_codes)   # hide
@assert "W.DOM.LOAD_PF_LOW" in stricter_codes     # hide
nothing # hide
```

The same load passes at the default `pf_min = 0.70` and is reported as
`W.DOM.LOAD_PF_LOW` under the stricter rule, because its power factor of 0.8
lies between the two thresholds.

## Keep the thresholds in a file

For a rule that applies to every case of a utility or a project, write a TOML
file that contains only the keys you change. It is merged over the packaged
defaults:

```@example thresholds
write("house_rules.toml", """
[domain_rules]
pf_min = 0.85

[operational.feeder_length.LV]
reach_long_m = 600.0
""")
cfg = load_config("house_rules.toml")
println(cfg["domain_rules"]["pf_min"], "  ", cfg["operational"]["feeder_length"]["LV"]["reach_long_m"],
        "  ", cfg["domain_rules"]["xfmr_ratio_max"], " (unchanged default)")
@assert cfg["domain_rules"]["xfmr_ratio_max"] == load_config()["domain_rules"]["xfmr_ratio_max"] # hide
nothing # hide
```

A key that the packaged defaults do not declare, or a value of a different
kind, is an error rather than a silent no-op. [`load_config`](@ref) names every
such key by its dotted path, and `analyze` applies the same check to a config
you edit in code:

```@example thresholds
write("typo.toml", "[domain_rules]\npf_mn = 0.85\n")
try
    load_config("typo.toml")
catch err
    println(err.msg)
end
```

A dictionary built in code may also hold only the keys you change; every other
key keeps its packaged default:

```@example thresholds
cfg = Dict("domain_rules" => Dict("pf_min" => 0.85))
partial = analyze(net; config = cfg)
println(partial.results[:config]["overrides"])
@assert [f.code for f in warnings(partial)] == stricter_codes # hide
nothing # hide
```

An integer is accepted where the default is a float, so `reach_long_m = 600`
is fine, and `rollup_threshold = 25.0` is read as the integer 25.

## See which thresholds a report used

`analyze` records the configuration in `results[:config]`. `"overrides"` lists
every setting that differs from the packaged defaults, by dotted key path, and
`"sha256"` is a hash of the full configuration. Two reports with the same hash
and package version used the same thresholds:

```@example thresholds
report = analyze(net; config = cfg)
println(report.results[:config]["overrides"])
println(report.results[:config]["sha256"] == report.results[:config]["defaults_sha256"])
```

The record is part of the JSON report and of the execution-interface response.

## Every threshold

The [configuration reference](@ref config-reference) lists every key with its
default, kind, unit, what it controls and the Findings it decides, and shows the
complete packaged `config/default.toml` of this version, with the reasoning for
each value in its comments. It is generated from that file, so it cannot drift
from it. The same information is published as a JSON Schema that editors use to
complete and check a configuration file.

## Thresholds worth adapting

The feeder-length bands are the thresholds most worth adapting to a region. A
North American rural 12.47 kV feeder, or an Australian SWER line, runs well
beyond 20 km, and a service drop is legitimately shorter than 30 m:

```toml
[operational.feeder_length.MV]
reach_long_m = 60000.0      # long rural feeders are normal here

[operational.feeder_length.LV]
reach_short_m = 0.0         # do not report service drops
```

These thresholds apply to zones with at most one qualified supply-boundary
bus. A zone with more than one uses the `multi_boundary` subtable of its band
instead. It is absent from the defaults, so `I.OPS.FEEDER_LONG` and `I.OPS.FEEDER_SHORT`
are not raised for such zones unless you configure it:

```toml
[operational.feeder_length.LV.multi_boundary]
reach_short_m = 0.0
reach_long_m = 500.0
```

The [feeder-length reference](analysis_results.md#Feeder-length-and-supply-boundaries)
explains how reach is measured.

The load-placement check assumes one customer per connection unless the region is
one where looped services are common. Declare the region in either
case, so that the message no longer says that general limits were assumed:

```toml
[provenance]
region = "GB"               # two customers per connection; "AU" and others allow one
```

The same key compares transformers and conductors with the reference data of the region
([Check a case against your region](@ref howto-regional-checks)).

`GB` counts only buses with more than two customers and therefore misses most
smaller errors. The [load-placement reference](analysis_results.md#Load-placement)
says what the limits rest on.

`I.PROV.DSS_DEFAULT_KV` is reported only when the case records an OpenDSS
import or another OpenDSS-default fingerprint matched, because 115 kV and
12.47 kV are also real North American system voltages. It is still expected on
a genuine 12.47 kV feeder imported from OpenDSS. Set
`provenance.dss_defaults.kv_v` to a value your network does not use to silence
it there.

The length tolerances of the `W.GEO.*` Findings are keys of `[spatial]`:
`length_tolerance_floor_m` and `length_tolerance_fraction` set
`max(5 m, 10 %)` for a line shorter than its chord, and `chord_excess_factor`
and `chord_excess_margin_m` set `max(5 × chord, chord + 100 m)` for one far
longer. A survey with coarse bus positions may need a larger floor:

```toml
[spatial]
length_tolerance_floor_m = 20.0
```

The route-gap, length-unit and coordinate-outlier rules have keys of their
own. See the [spatial thresholds](@ref spatial-thresholds).

## Thresholds that are fixed in the code

Some checks use a fixed value because changing it would change what the finding
means: the 5 % tolerance for a voltage-level mismatch, the 5 % of load below
which local generation is negligible, the 90 % transformer loading mark. They
are stated in the [finding-code reference](findings.md) entry of each code. If
one of them does not fit your network, the right response is to record a
decision about that finding, not to move the threshold:
see [Accept and track findings](howto_accept_findings.md).
