# [Tune profiler thresholds](@id howto-thresholds)

Several checks compare a value with a threshold: a minimum power factor, a
feeder length that looks implausible, the impedance below which a line looks
like a switch. The defaults are order-of-magnitude norms, not standards. This
page shows how to change one, and lists every threshold with the finding it
drives.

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

Keep that file with the cases it was used on. A report is only reproducible
together with the thresholds that produced it.

## Every threshold

The packaged defaults are in
[`config/default.toml`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/config/default.toml),
with the reasoning for each value in the comments. All of the sections below
follow the `config` passed to `analyze`.

### `[report]`

| Key | Default | Effect |
|---|---|---|
| `rollup_threshold` | 25 | A code raised on more components is rolled up into one Finding ([Report consolidation](analysis.md#Report-consolidation)); `0` disables roll-up |

### `[domain_rules]`

| Key | Default | Finding |
|---|---|---|
| `pf_min` | 0.70 | `W.DOM.LOAD_PF_LOW` below this load power factor |
| `cost_max_per_kwh` | 10.0 | `W.DOM.GEN_COST_HIGH` above this generator cost |
| `r_series_min` | 1e-9 Ω/m | `W.DOM.LC_ZERO_R` when a linecode resistance diagonal is below this |
| `xfmr_ratio_max` | 1000 | `W.DOM.XFMR_RATIO_OOB` beyond this transformer step ratio |
| `xfmr_z_min_ohm` | 1e-6 Ω | at or below this a winding is exactly ideal (`I.DOM.XFMR_IDEAL`) |
| `xfmr_z_min_pu` | 1e-3 | tiny non-zero leakage, likely a placeholder (`W.DOM.XFMR_LOW_IMPEDANCE`) |
| `z_line_min_ohm` | 1e-4 Ω | `W.DOM.LINE_LOW_IMPEDANCE` below this total series impedance |
| `z_spread_info`, `z_spread_warn` | 1e3, 1e5 | `I.` / `W.DOM.LINE_IMPEDANCE_SPREAD` for adjacent-line impedance ratios |
| `source_v_margin_frac` | 0.05 | `W.DOM.SOURCE_V_NEAR_BOUND` when a source voltage is this close to a bus bound |
| `terminal_usage_witness_limit` | 20 | Example rows kept in `terminal_conventions.usage_witnesses` (no Finding) |
| `terminal_usage_ledger` | `false` | Include the full per-reference `terminal_conventions.usage` ledger in the results (no Finding); it has one row per authored terminal reference and can be hundreds of MB on a large feeder |

### `[solution]`

Acceptance tolerances of [`profile_solution`](@ref) and
[`solution_check`](@ref), which take the same `config` keyword. They are
screens on a supplied result, not solver tolerances. The values in force are
returned in `report.results[:verdict]["tolerances"]`.

| Key | Default | Check |
|---|---|---|
| `bound_violation_rtol`, `bound_violation_abs` | 2e-3, 1e-6 | A value past a bound by less than this fraction of the bound (or the absolute floor, in the bound's unit) sits on the bound; beyond it, `E.SOL.VOLT_VIOLATION`, `E.SOL.THERMAL_VIOLATION` and the other bound errors |
| `power_bound_abs` | 1 W | Absolute slack on active and reactive power bounds (`E.SOL.GEN_VIOLATION`, `E.SOL.IBR_VIOLATION`) |
| `apparent_power_rtol`, `apparent_power_abs` | 1e-6, 1e-6 VA | Apparent-power circles of generators and IBRs |
| `active_fraction` | 0.01 | A value within this fraction of a bound is reported as active (`W.SOL.VOLT_ACTIVE` and the other `_ACTIVE` codes) |
| `power_balance_rtol`, `power_balance_abs` | 0.01, 1 W | `W.SOL.POWER_BALANCE` above this fraction of total load |
| `load_residual_abs` | 1 W | `W.SOL.LOAD_RESIDUAL`, `W.SOL.LOAD_MODEL_RESIDUAL`; also the absolute floor of the device-power check |
| `pf_residual_rtol` | 1e-3 | `W.SOL.IBR_PF_DEVIATION` |
| `equation_residuals` | `true` | `false` skips the three recomputed circuit-equation checks below and reports them as not assessed |
| `kcl_rtol`, `kcl_abs` | 1e-6, 1e-6 A | `E.SOL.KCL_RESIDUAL`: residual above `kcl_abs + kcl_rtol ×` the sum of the magnitudes of the currents meeting at the node |
| `branch_current_rtol`, `branch_current_abs` | 1e-6, 1e-6 A | `E.SOL.BRANCH_CURRENT_RESIDUAL`, with the same normalization per line end |
| `device_power_rtol` | 1e-6 | `E.SOL.DEVICE_POWER_RESIDUAL`: above `load_residual_abs + device_power_rtol × |V|·|I|` |
| `objective_rtol`, `objective_abs` | 1e-6, 1e-9 | `E.SOL.OBJECTIVE_MISMATCH` |
| `complementarity_rtol` | 1e-4 | `I.SOL.MULTIPLIER_COMPLEMENTARITY` above this fraction of the objective |
| `global_gap_rtol` | 1e-4 | A supplied global lower bound within this fraction of the objective closes the gap (`I.SOL.GLOBAL_BOUND`) |

The current tolerances are relative to the currents that meet at a node, not
to the net current, which is zero at a junction. On a stiff branch a small
voltage error is a large current error: with the default `kcl_rtol`, a 0.5 Ω
line at 1 kV accepts a voltage error of about 2 mV. A negative, non-finite or
unknown key is rejected.

### `[operational.feeder_length.<band>]`

One table per voltage band (`LV` below 1 kV, `MV` 1–35 kV, `HV` 35–100 kV,
`EHV` above). The band is chosen from the per-conductor (phase-to-neutral)
nominal voltage, not the line-to-line rating: a 400 V feeder (230 V per
conductor) is `LV`, 11 kV and 33 kV feeders (6.35 kV and 19.1 kV) are `MV`, and
a 66 kV line (38.1 kV) is `HV`.

| Key | Defaults (LV / MV / HV / EHV) | Finding |
|---|---|---|
| `reach_short_m` | 30 / 200 / 0 / 0 | `I.OPS.FEEDER_SHORT` when a zone's reach (the farthest bus's declared line length to its nearest supply boundary) is below this; `0` disables |
| `reach_long_m` | 1000 / 20000 / 100000 / 300000 | `I.OPS.FEEDER_LONG` above this; `0` disables |

These are the thresholds most worth adapting to a region. A North American
rural 12.47 kV feeder, or an Australian SWER line, runs well beyond 20 km, and
a service drop is legitimately shorter than 30 m:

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

### `[provenance.dss_defaults]`

Values that OpenDSS substitutes when a field is missing. A match means the
value probably came from the tool, not from data.

| Key | Default | Finding |
|---|---|---|
| `normamps` | 400 A | `I.PROV.DSS_DEFAULT_AMPS` |
| `xhl_pu`, `rw_pu` | 0.07, 0.004 | `I.PROV.DSS_DEFAULT_XFMR` |
| `pf` | 0.88 | `I.PROV.DSS_DEFAULT_PF` |
| `basekv_v`, `kv_v` | 115 kV, 12.47 kV | `I.PROV.DSS_DEFAULT_KV` |
| `emergamps` | 600 A | none: `emergamps` does not reach `i_max`, so it is not matched |

`I.PROV.DSS_DEFAULT_KV` is reported only when the case records an OpenDSS
import or another fingerprint in this table matched, because 115 kV and
12.47 kV are also real North American system voltages. It is still expected on
a genuine 12.47 kV feeder imported from OpenDSS. Set `kv_v` to a value your
network does not use to silence it there.

### `[provenance.switch_like]`

| Key | Default | Finding |
|---|---|---|
| `z_per_m` | 1e-6 Ω/m | `I.PROV.LINE_SWITCH_LIKE` when every linecode diagonal is below this |
| `z_total` | 1e-4 Ω | `I.PROV.LINE_SWITCH_LIKE` when impedance × length is below this |

### `[spatial]`

| Key | Default | Effect |
|---|---|---|
| `enabled` | true | `false` skips the whole spatial pass |
| `proximity_enabled`, `discrepancy_enabled`, `review_enabled` | true | `false` turns off the proximity inventory, the discrepancy checks, or the capture of review candidates |
| `proximity_radius_m` | 1.0 | buses within this distance are proximity neighbors |
| `long_span_threshold_m` | 10000 | review candidate `S.LONG_BRANCH_SPAN` above this |
| `route_endpoint_tolerance_m` | 5.0 | tolerance for `S.ROUTE_ENDPOINT_DISAGREEMENT`, the alternative-bus search radius, and the floor of the series-detour rule |
| `max_candidate_pairs`, `max_topology_pairs` | 1e6, 1e5 | search budgets; exceeding one makes that check indeterminate |
| `max_series_hops` | 8 | longest line-only series path (in edges, 2–64) compared with a direct line |
| `witness_limit`, `max_review_candidates` | 20, 5000 | how much evidence is kept |

The length tolerances of the `W.GEO.*` Findings (`max(5 m, 10 %)` for a line
shorter than its chord, `max(5 × chord, chord + 100 m)` for one far longer) are
fixed. See the [spatial thresholds](@ref spatial-thresholds).

### Not used by `analyze`

`[thermal]` and `[augment.*]` configure [`augment_case`](@ref) and the IBR
presets. The two `[provenance.grounding]` keys are ignored by every report;
[`load_config`](@ref) warns when a file sets them.

## Thresholds that are fixed in the code

Some checks use a fixed value because changing it would change what the finding
means: the 5 % tolerance for a voltage-level mismatch, the 5 % of load below
which local generation is negligible, the 90 % transformer loading mark. They
are stated in the [finding-code reference](findings.md) entry of each code. If
one of them does not fit your network, the right response is to record a
decision about that finding, not to move the threshold:
see [Accept and track findings](howto_accept_findings.md).
