# Visualizing a case with Tellegen

This page is for anyone who wants to look at a BMOPF case in
[Tellegen](https://tellegen.dev/), a browser-based network viewer. You write
the case, open it on the page, and follow a flagged asset from its ID to its
terminals and calculated results. Tellegen provides the viewer and a
multiconductor power flow; BMOPFTools prepares, writes and checks the case. You
do not need to install Tellegen or run a Julia solver to inspect a file.

[![Harrow at network scale in Tellegen's geographic single-line diagram: blue 11 kV lines, gray 425 V networks, the source and transformer landmarks.](assets/tellegen-harrow-overview.jpg)](assets/tellegen-harrow-overview.jpg)

*The SAPN Harrow benchmark case (9,373 buses, 9,649 branches) before solving.
Blue is 11 kV, gray 425 V. Select any screenshot to open it at full resolution.*

Tellegen draws geographic and schematic single-line diagrams down to individual
terminals and conductors. For cases with prescribed loads it also solves a
multiconductor power flow in the browser. See its
[documentation](https://eigenergy.github.io/tellegen/) for current capabilities
and [Talkington et al. (2026)](@ref tellegen-paper) for the framework.

## Open your case

1. Write your network dictionary to a BMOPF **case** file:

   ```julia
   using BMOPFTools

   net = parse_bmopf("case.json")     # or net = from_dss("Master.dss")
   write_bmopf(net, "case_for_tellegen.json")
   ```

2. Open [tellegen.dev](https://tellegen.dev/) and drop the file onto the page,
   or use **Choose files**. Open the network case, not a solution-only JSON or
   a Markdown report. Tellegen also opens a ZIP archive, which keeps the upload
   small for a large case; it does not open a gzip file.
3. If Tellegen lists the file under **Choose cases from collection** without a
   format, which happened for the 18 MB case on this page, tick the file, type
   `bmopf-json` under **Format** and choose **Import selected cases**.
4. In the **Network** panel, choose **Show schematic**. The diagram opens in
   **Geographic** when the case has positions; switch to **Schematic** for a
   layout computed by Tellegen. If the case has no coordinates, follow the
   viewer's placement prompt first. You can open the diagram before running
   the power flow.

The **Log** panel lists import notes. A file written by [`write_bmopf`](@ref)
currently opens with `READ.BMOPF.SCHEMA_LEGACY`: Tellegen reads it as an older
BMOPF draft and continues.

Tellegen's [local-file workflow](https://eigenergy.github.io/tellegen/local-case-files.html)
parses opened cases in the browser using PowerIO and WebAssembly; local case
files are not uploaded to its solver service. The hosted site and map
resources still require network access.

## Latitude and longitude

For geographic rendering, Tellegen's PowerIO reader accepts `latitude` and
`longitude` subfields on each bus. For example, a bus entry can contain:

```json
{
  "terminal_names": ["1", "2", "3", "n"],
  "latitude": -27.5,
  "longitude": 153.0
}
```

Use geographic coordinates in decimal degrees from your source data.
[`write_bmopf`](@ref) preserves these fields by default, so existing bus
positions travel with the file you open in Tellegen. Coordinates are optional:
without them, the viewer can generate a topology layout for manual placement.
That layout is a drawing aid, not evidence of the network's geographic location.

[`sideload_coordinates!`](@ref) can attach positions from a headerless
`bus_id,x,y` CSV. It copies `x` to `longitude` and `y` to `latitude` without
checking or transforming the coordinate system. Use it for geographic placement
only when you know the source values are longitude/latitude; projected or
arbitrary drawing coordinates must not be relabeled as geography. For a
projected grid or a drawing in known length units, pass
`frame=:cartesian, units="m"` (or `"ft"`, …): the values are stored as `x` and
`y` with a Cartesian frame declaration that the package's spatial analysis
reads (see [Coordinate frames](spatial_diagnostics.md#Coordinate-frames)).
PowerIO-written cases keep their geometry in `extras.geojson`;
[`sideload_geolayer!`](@ref) applies a geographic WGS84 layer to these bus fields
and to line route geometry (see [PowerIO GeoLayer geometry](@ref)).
For companion geographic or drawing files, see Tellegen's
[display-data guide](https://eigenergy.github.io/tellegen/display-data.html).

!!! note "Strict BMOPF output"
    Bus `latitude` and `longitude` are viewer extensions outside the current
    bundled BMOPF bus schema. To omit them for a strict schema consumer, use
    `write_bmopf(net, "case_strict.json"; include_coordinates=false)`.
    This does not mutate `net`, but the omitted positions cannot be recovered
    from that file. The package's `schema_check` excludes these known extensions
    when checking the core model; it does not validate their coordinate system.

## Solve an OPF dispatch in Tellegen

Tellegen's power flow solves prescribed loads. A case with `generator` or `ibr`
entries opens for viewing only, and **Run power flow** is unavailable with the
reason "fixed-point MC PF does not yet support generator or IBR injections".
An OPF case is in this group, because its devices carry a dispatch range rather
than a setpoint.

To look at an OPF result in Tellegen, pin the dispatch first. Solve the OPF,
fix each device at its solved setpoint with [`project_solution`](@ref), and
rewrite the pinned devices as negative constant-power loads with
[`dispatch_as_loads`](@ref):

```julia
using BMOPFTools, JuMP, Ipopt

opt    = optimizer_with_attributes(Ipopt.Optimizer, "print_level" => 0)
result = solve_opf(net; optimizer = opt)
snap   = dispatch_as_loads(project_solution(net, result))
isempty(snap["_meta"]["dispatch_as_loads"]["skipped"]) || error("unpinned devices")
write_bmopf(snap, "dispatch_for_tellegen.json")
```

[Solution projection](solution_projection.md) explains both functions and
shows, on a bundled case, that the load-only snapshot reproduces the OPF
voltages under [`solve_pf`](@ref). Tellegen's power flow is a separate
implementation, so opening the snapshot in Tellegen and comparing its
totals with the OPF result is an independent comparison of the operating point.
Like the OpenDSS comparison on that page, agreement shows that two
implementations agree on this case; it does not validate the model.

Tellegen also refuses a component in which a load's `v_nom` disagrees with the
nominal voltage it derives from the transformer winding, with
`BUILD.INSTANCE.NOMINAL_VOLTAGE_UNRESOLVED`. The Harrow case declares its loads
at 230 V under a 425 V transformer secondary (245.4 V phase to neutral). A
constant-power load's current does not depend on `v_nom`, so the file opened
for the screenshots below has `v_nom` removed from its constant-power loads.
Do not remove it from a voltage-dependent load: those models divide by it.

## Inspect a flagged asset

A report Finding, a spatial review item or a Tellegen issue names an asset. This
section takes one such asset from its name to its terminals and calculated
results. The screenshots use the BMOPFDraftData ScalingOPF case
[`sapn_harrow__evening_peak_ev70`](https://github.com/frederikgeth/BMOPFDraftData/blob/336b5c1499432e7b8521d1e65a37a7a33cdaa2b5/benchmarks/ScalingOPF/sapn_harrow/sapn_harrow__evening_peak_ev70.json.gz):
an evening peak with 5,648 flexible 7.2 kW EV chargers, declared voltage limits
and line ratings, on a provisional study model with inferred equipment and
assumed demand placement. Its OPF solution was pinned as described above with
[`scripts/tellegen_dispatch_snapshot.jl`](https://github.com/frederikgeth/BMOPFTools.jl/blob/main/scripts/tellegen_dispatch_snapshot.jl).
The [small feeder below](@ref "Try a small four-wire case") is enough to try
the steps without utility-derived data.

### [Find the asset by its full ID](@id 2.-Follow-an-issue-to-its-neighbourhood)

Type the asset's **full ID** into **Find a bus or branch**, for example
`sapn:harrow:lv-line:f35d14f7db48a784b2af`. The shortened label in the drawing
is only a reading aid; full IDs are what reports, review items and result
exports share.

To start from Tellegen's own issues instead, choose **Run power flow** in the
**Network** panel. The **Saved** panel then shows an overview of the operating
point: violations, losses, voltage ranges per reference, the most heavily
loaded branch and the largest voltage unbalance, followed by the issue list.

[![The solved Harrow case: the Saved panel's overview reports 84 violations and 43 warnings, phase-to-neutral voltages from 216.0 to 250.6 V and a maximum loading of 100.0 percent; the map shades each LV network with a reported problem in red.](assets/tellegen-harrow-solved.jpg)](assets/tellegen-harrow-solved.jpg)

*Tellegen's power flow converged in 9 iterations with the original load model.
Its source power, 18,645 kW and 3,245 kvar, matches BMOPFTools' `solve_pf` on
the same file to the digits shown. Red shading marks a network with a reported
problem, not every line at its limit.*

The issues are the OPF's binding limits. In BMOPFTools' re-solve of the same
file, 89 line sections carry their rated current to within one part per
million and five phase-to-neutral voltages sit at the 216 V lower bound; the
largest excess over a rating is five parts per billion. Tellegen checks the
solution against the same declared limits, so a value a solver tolerance past
its bound is listed as a violation. The line from the search example,
the first LV section out of its transformer, carries 250.0000011 A against
an `i_max` of 250 A, which Tellegen reports as 100.0 % and over its rating. Read
such a list as "where the optimum is constrained", and look for values clearly
beyond a limit before treating an issue as a violation.

Select an issue to bring its asset into view. Coloring under
**Equipment and topology** identifies voltage level, not voltage compliance;
**Loading, % of rating** colors each branch by its largest conductor current
relative to its rating at either end. **Path to source** traces a display path;
in a mesh it is not how power divides between routes.

### Read the terminal and conductor view

Zoom toward the asset until equipment symbols, phase and neutral conductor marks,
attached loads and neutral earths appear. After a solve the drawing also shows
active-power arrows, loading labels and attachment P and Q values.

[![Close geographic view of the selected Harrow line, colored by loading: it is labeled 100.0 percent beside neighboring sections at 12 to 87 percent, with phase and neutral marks, load symbols, neutral earths and calculated power labels.](assets/tellegen-harrow-equipment.jpg)](assets/tellegen-harrow-equipment.jpg)

*Colored by **Loading, % of rating**. A pinned EV charger at its full rate
appears as a 7.200 kW load; at this optimum 841 of the 5,648 chargers run at
full rate and 4,235 are off.*

Check which terminals each load uses, whether a neutral is carried, and how
equipment connects at the bus. A neutral earth drawn through an impedance differs
from a perfectly grounded terminal; confirm the declaration in the component data.
Where buses or routes coincide, **Spread overlaps** in the key draws them apart
without changing their coordinates. Switch to **Schematic** to separate
electrical connection from geographic proximity; its layout comes from a display
tree and does not assert that a meshed case is radial.

### [Read the results](@id 5.-Inspect-the-evidence-behind-the-colour)

Scroll the **Saved** panel to the selected asset's conductor results. The
diagram, current bars and multi-wire view share the selection:

[![The selected Harrow line in the schematic layout, the first LV section out of its transformer at 100.0 percent, beside conductor-current bars: 250.0 amperes in each phase and 9.266 amperes in the neutral at both ends.](assets/tellegen-harrow-results.jpg)](assets/tellegen-harrow-results.jpg)

*Current bars at both ends share one scale; the neutral carries 3.7 % of the
largest phase current. The multi-wire view shows the four conductors between the
two buses.*

For a line, read the currents at both ends against its rating; for a
transformer, the aggregate loading against its declared rating and the
connected-bus apparent power; for a bus, its terminal-pair voltages and declared
reference. **Results table**, **Bus CSV** and **Branch CSV** keep full IDs and
numbers. A displayed voltage range is a compliance check only when the case
declares voltage limits, as this one does; the solver's **Load-model voltage
band** status describes its load-model domain, not engineering limits.

Here the line is at its rating because the OPF chose to charge EVs up to that
limit, so the next step is the study assumption behind it: the rating, the EV
fleet and the demand allocation, not an edit to the case.

*Screenshots: captured 21 December 2026 from a pinned OPF dispatch of one
public benchmark case; only the overview is unsolved. Geometry: SA Power
Networks via the Government of South Australia / Location SA; model
contributions CC BY-SA 4.0, subject to upstream rights; demand calibrated to
SAPN zone-substation telemetry. Basemap © CARTO © OpenStreetMap contributors.
No endorsement or individual customer reconstruction is implied. Hashes, the
preparation steps, capture steps and source notices:
[screenshot provenance](assets/tellegen-harrow-attribution.txt).*

## Close the loop: diagnose, inspect, correct, recheck

The [spatial cleanup tutorial](@ref spatial-cleanup) covers analysis, the review
queue, decision records, export and replay. Tellegen fits between export and
correction:

1. Export the review bundle with [`export_spatial_review`](@ref), and write the
   case with `write_bmopf(net, "case_for_tellegen.json")`. Open `review.md`
   beside Tellegen; the file you open in the viewer is the BMOPF case.
2. For each review item, search its full bus and branch IDs and inspect them as
   above. Compare what you see with the item's terminal maps, voltage tiers,
   switch states, intermediate loads or grounding, and the source records.
3. Correct the responsible source data or declaration, record the decision in the
   [ledger](@ref Sidecar-dispositions), re-analyze, and reopen the revised case
   in Tellegen. For a solved result, also run [`profile_solution`](@ref) as in
   [Trust but verify](tutorial_trust_but_verify.md).

## Try a small four-wire case

This synthetic feeder has four buses, three lines and two loads, with
an explicit neutral. It has no geographic coordinates and needs only
BMOPFTools to prepare. Its illustrative electrical parameters are not calibrated
to a utility network.

```@example tellegen
using BMOPFTools

fixture = joinpath(pkgdir(BMOPFTools), "test", "data", "case_development", "feeder.json")
net = parse_bmopf(fixture)
write_bmopf(net, "tellegen-example.json")
println(length(net["bus"]), " buses, ", length(net["line"]), " lines, ",
        length(net["load"]), " loads")
```

[Download the BMOPFTools-written example](tellegen-example.json), then open it
in [Tellegen](https://tellegen.dev/) and follow the placement prompt.
Use the same feeder in [Developing OPF case families](tutorial_case_development.md)
to prepare different operating conditions.

## What viewing does and does not imply

Opening, drawing and solving a case in Tellegen show what the file declares; they
do not establish schema validity, electrical fidelity or solver support, and a
tidy map or a converged power flow does not validate the model. Read the viewer's
import notes and calculation limitations for your case, run [`analyze`](@ref)
for the package's coded Findings, and use [`profile_solution`](@ref) for
compatible solver results.

## [Reference](@id tellegen-paper)

Samuel Talkington, Frederik Geth, Qian Zhang, Le Xie, and Skyler Liu.
*Interactive Power Flow in the Browser.* ACM DXConf 2026.
[doi:10.1145/3847238.3849038](https://doi.org/10.1145/3847238.3849038).
Preprint: [arXiv:2610.01922v1](https://arxiv.org/abs/2610.01922v1).
