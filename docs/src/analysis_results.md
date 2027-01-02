# Analysis result keys

Reference for the structured results in `analyze(net).results`. For what the
passes are and how to read the report, start with
[Analysis & reports](analysis.md); for the meaning of a finding code, use the
[finding-code reference](findings.md). This page documents selected keys, not
every key a pass emits; keys not documented here may change in any release.
See [Versioning](dev/versioning.md) for the package's compatibility policy.

Keys are written `results[:pass]["key"]`, where `results = analyze(net).results`;
a nested key continues the chain, as in
`results[:connectivity]["structure"]["whole_network"]`. Each section opens with
a table of the pass's top-level keys. "Conditional" marks a key that is present
only when the stated condition holds.

"Compact" marks a list or table whose records are built anew each time you read one.
It reads like any other list, but an edit to a record is lost: edit a `copy`.
[Read, copy and edit analysis results](@ref howto-analysis-results) shows how.

## Inventory

`results[:inventory]` counts components and totals declared quantities.

| Key | Type | Meaning |
|---|---|---|
| `bus` | Dict | `total` and `by_n_phases` (bus count by number of terminals other than the neutral) |
| `line` | Dict | `total` and `with_linecode` |
| `load` | Dict | `total`, `total_p_w`, `total_q_var` (sums of `p_nom`/`q_nom`) and `by_configuration` |
| `generator` | Dict | `total` and `total_p_cap_w` (sum of `p_max`) |
| `ibr` | Dict | `total`, `by_topology`, `by_prime_mover` and `total_s_max_va` |
| `capacitor` | Dict | `total` and `q_rated_total` |
| `transformer` | Dict | `total`, `by_type` (per subtype), `by_vector_group` and `phase_relations` (per subtype and id, each subtype a compact table; see [Transformer phase evidence](#Transformer-phase-evidence)) |
| `linecode`, `voltage_source`, `shunt`, `switch`, `control_profile` | Dict | `total` |
| `dc_network` | Dict | Conditional on DC buses or branches: counts of `dc_bus`, `dc_branch`, `dc_grounding`, `dc_load`, `dc_source`, `converters` and `converter_stations` (DC buses shared by two or more converters) |

## Voltage levels

`results[:voltage_levels]` propagates the
[nominal voltages of the sources](@ref source-nominal-voltage) through
transformer ratios and clusters buses into levels.

| Key | Type | Meaning |
|---|---|---|
| `bus_voltage_map` | Dict | Bus id → per-conductor (phase-to-reference) nominal voltage in V |
| `levels` | Dict | Level label (e.g. `LV_231V`) → `nominal_v`, `nominal_kv`, and the `buses`, `lines`, `loads` and `generators` at that level with their counts |
| `n_levels` | Int | Number of levels |
| `source_nominals` | Vector | One record per voltage source: `source`, `bus`, `nominal_v`, `setpoint_v`, `basis` (where the nominal came from) and `n_evidence` (how many ratings agree on it, a load counting once per phase) |
| `voltage_basis`, `voltage_basis_note` | String | Always `phase_to_reference`; the note states that balanced line-to-line values are √3 times these |
| `unassigned_buses` | Vector | Buses no voltage source reaches |
| `neutral_only_buses` | Vector | Buses that carry only a neutral or earth conductor |
| `transformer_transitions` | AbstractVector, compact | One record per transformer (per winding pair for `n_winding`): `id`, `subtype`, `vector_group`, `phase_relation`, `bus_from`, `bus_to`, `v_from`, `v_to`, `level_from`, `level_to` |
| `high_leg_banks` | Vector | One record per power unit paired with a center-tapped lighting unit ([below](#High-leg-delta-banks)) |
| `high_leg_units` | Vector | Power-unit ids from `high_leg_banks` of every status except `undetermined` |
| `mixed_phase_to_neutral_buses` | Vector | Secondary buses of `verified` high-leg banks |

The map holds one per-conductor value per bus. Three cases need care:

- A coil between two phase terminals, in a `single_phase`, `center_tap` or
  two-terminal `n_winding` winding, carries the voltage between them as `v_nom`.
  The map holds the per-conductor value of a three-phase system, `v_nom/√3`. For
  `single_phase` and `center_tap` it does so unconditionally, also across the
  legs of a split-phase service or beside an earthed phase. A two-terminal
  `n_winding` coil counts with `v_nom` instead when it or the other coil of the
  pair is one of the undecided cases listed in
  [Units and scaling](opf.md#Units-and-scaling). The same unit can
  therefore get two levels: fed from a phase and the neutral, with one end of its
  480 V secondary earthed, 277 V as `single_phase` and 480 V as `n_winding`.
  Neither record recognizes a two-phase supply made by transformers. Between the
  phases of an open-wye supply with one unit of reversed polarity, which are 60°
  apart, a 120/24 V unit gives a level of 41.6 V instead of 24 V.
- An `n_winding` DELTA winding's `v_nom` is its line-to-line coil voltage; the map
  again holds the per-conductor value of the bus it lands on.
- On a high-leg (four-wire) delta bus no single value describes every conductor.
  The map holds the center-tapped leg voltage and the bus is listed in
  `mixed_phase_to_neutral_buses`.

### High-leg delta banks

Each entry of `results[:voltage_levels]["high_leg_banks"]`:

| Field | Meaning |
|---|---|
| `power_unit` | Id of the `single_phase` unit that creates the high leg |
| `lighting_unit` | Id of the `center_tap` unit whose legs it joins |
| `bus_from`, `bus_to` | Primary and secondary bus of the power unit |
| `high_leg` | Secondary conductor of the power unit that is not on a lighting leg |
| `status` | Verdict, below |
| `secondary_amplitude_ratio` | Power-unit secondary voltage over the bank's line-to-line voltage (twice the leg voltage); `0` when the power winding has no voltage across it; `nothing` when the phasors are not established or the bank is undetermined |
| `secondary_amplitude_range` | `[low, high]` of that ratio over all tap positions when a unit has a free tap (`tap_min < tap_max`); `nothing` otherwise |

| `status` | Meaning |
|---|---|
| `verified` | The primaries close the delta and the power unit's secondary is the bank's line-to-line amplitude within 10 % at every tap position. The high leg sits at √3 times the leg voltage to neutral. |
| `amplitude_mismatch` | The primaries' directions close the delta, but the amplitude is off by more than 10 % at every tap position (a wrong rating, or a weak source phase), or the power winding's two primary terminals trace to one source conductor (ratio 0). Not a high leg; reported as `W.VOLT.XFMR_RATIO`. |
| `unverified` | The primary phasors are not established (no source declares the angle of a winding's conductors, as behind another transformer), or free tap positions disagree. Not a high leg; the unit is kept out of level propagation; no Finding. |
| `undetermined` | The power unit's primary is tied to the lighting unit's on some but not all conductors. Not a high leg; kept out of level propagation; the pair is listed in `results[:connectivity]["undetermined_transformer_banks"]`. |

Entries of `results[:connectivity]["undetermined_transformer_banks"]` carry
`bus_to`, `units`, `primary_buses` and a `reason`:

| `reason` | Meaning |
|---|---|
| `partial_primary_tie` | A tie carries some but not all of the conductors a winding's primary uses; the units stay separate branches |
| `no_common_supply_point` | Each unit shares a supply bus with the next, but no single bus holds them all |

Two units are one bank when their supply points share a bus: a winding's supply
point is the set of buses, reached by following conductors terminal by terminal
through closed switches, at which every primary terminal, the neutral included,
is present (`supply_buses` in `transformer_bank_groups`). A full primary
disconnect between the units does not split the bank; a tie on a conductor
neither winding uses, or a neutral bond alone, is no evidence. Verification
traces each primary terminal's conductor through the terminal maps of lines and
closed switches to the magnitude and angle a voltage source declares for it,
then takes each secondary voltage as that phasor times the unit's effective
turns ratio, nameplate ratio and `tap`, as the solver builds it. A conductor no
source declares is at zero only when one of its terminals is a perfectly
grounded return terminal or sits on a source bus; a shunt to earth is a path,
not a voltage. Phase labels are never evidence of an angle, and nothing depends
on bus names or switch direction. In-phase primaries, primaries on the same
phase, a line-to-line beside a line-to-neutral primary, or one reversed winding
do not form a bank and are reported as ordinary level conflicts. A power unit's
own ratio is still checked against twice the leg level.

### Transformer phase evidence

[Transformer phase reporting](transformer_phase.md) separates authored winding
connections and nameplate declarations from the derived ideal effective relation.
Inventory and voltage transitions retain string labels and add structured status,
phase correspondence, orientation and coil evidence. A `?` suffix never means
clock zero. Use `transformer_phase_relation` for a directed winding pair or pass
`phase_order` to the standalone inventory/voltage passes for custom labels.

## Connectivity

`results[:connectivity]` describes the bus graph and the galvanic zones.

| Key | Type | Meaning |
|---|---|---|
| `n_components`, `is_connected` | Int, Bool | Connected components of the closed-branch bus graph |
| `components` | Vector | Conditional on more than one component: the bus list of each (`E.CONN.DISCONNECTED`) |
| `is_radial` | Bool | No cycle among phase-carrying branches (physical branch count, so parallel branches count) |
| `n_extra_edges` | Int | Phase-carrying branches beyond a spanning forest (0 when radial) |
| `n_neutral_only_branches`, `neutral_only_cycle_rank` | Int | Neutral-only branches, and the cycles they alone close |
| `degree_min`, `degree_max`, `degree_mean`, `degree_median` | Number | Bus degree statistics |
| `degree_1_buses`, `degree_2_buses`, `n_degree_1`, `n_degree_2` | Vector, Int | End buses and pass-through buses |
| `dangling_buses` | Vector | Degree-1 buses with no load, generator, shunt, capacitor, IBR, source or transformer-bank leg, separate earth rods excepted (`W.CONN.DANGLING`) |
| `dangling_earthed_buses` | Vector | Line ends that hold nothing but a neutral earth (`W.CONN.DANGLING_EARTHED`) |
| `open_switch_isolated_buses` | Vector | Open-switch endpoints with no closed path to a source |
| `source_buses` | Vector | Conditional on a voltage source: buses that hold one |
| `tree_depth_max`, `longest_path_buses`, `longest_path_vertices` | Int, Vector | Conditional on a voltage source: hop depth from the sources, and the longest walk ([DC links](#Transformer-banks-and-DC-links)) |
| `zones`, `n_split_phase_zones`, `n_swer_zones` | Vector, Int | Galvanic-zone phase topology ([Zone topology](#Zone-topology)) |
| `supply_phase_consistency` | Dict | `n` and `ids` (zone anchors) of zones flagged `W.PROV.PHASE_COUNT_EXCEEDS_SUPPLY` or `W.PROV.PHASE_ARRANGEMENT_MISMATCH` |
| `transformer_banks`, `transformer_bank_groups`, `undetermined_transformer_banks` | Vector | Single-phase transformer banks ([below](#Transformer-banks-and-DC-links)) |
| `dc_links`, `dc_link_islands` | Vector | AC buses coupled through one DC island |
| `structure` | Dict | Cycle-rank decomposition and parallel-line evidence ([Topology structure](#Topology-structure)) |
| `switch_scenarios` | Dict | Declared, fixed-backbone and all-closed switch views ([below](#Switch-state-bus-graph-scenarios)) |
| `spatial` | Dict | Conditional on bus coordinates, a disabled or misconfigured `[spatial]` section, or an unapplied GeoLayer: the geospatial analysis ([Geographic evidence](#Geographic-evidence)) |

### Topology structure

`results[:connectivity]["structure"]` groups graph counts. Every graph count
includes declared buses, including isolated buses. Closed switches, lines,
and transformer winding branches are physical edges; open switches are absent.
Invalid or self-loop branches are excluded and counted in
`n_skipped_branches`. A zone is a connected component formed by lines, closed
switches, and galvanically continuous transformers; isolating transformers
connect zones.

| Key | Contents |
|---|---|
| `whole_network` | Bus/component/edge counts; physical and simple cycle ranks, parallel excess, transformer- and DC-mediated cycle ranks, and `branch_scope` |
| `voltage_tiers` | One count record per source-propagated voltage label, including `unassigned` where needed |
| `galvanic_zones` | One record per zone with its minimum-bus `anchor`, voltage labels, cycle counts, and number of incident isolating transformers |
| `parallel_lines` | Parallel-line evidence ([Redundancy](#Redundancy)), restricted to declared buses |
| `cycle_closing_branches` | Up to ten deterministic spanning-forest closing branches, with member IDs and endpoints; these are graph witnesses, not defect assignments |
| `conductor_paths` | Terminal-level components through mapped lines and closed switches, with voltage-tier counts and bounded load-terminal witnesses. Transformer winding terminals and voltage-source terminals act as boundary ports; transformer conversion is not inferred |
| `n_cross_tier_edges`, `n_skipped_branches` | Edges omitted from within-tier graphs, and invalid/self-loop branches omitted from graph counts |

For each graph, `cycle_rank = n_physical_edges - n_buses + n_components` and
`cycle_rank = simple_cycle_rank + parallel_excess`. The simple graph retains
one edge per bus pair. `transformer_mediated_cycle_rank` is the whole-network
cycle rank without DC links, less the sum of within-zone cycle ranks;
`dc_mediated_cycle_rank` counts the cycles that DC links add. A tier contains
only edges whose endpoints have the same source-propagated voltage-level label;
`n_cross_tier_edges` counts the excluded branches. Unassigned buses form an
explicit `unassigned` tier.

`whole_network["branch_scope"]` states what one physical branch is in the cycle
counts and witnesses; the mesh verdict uses the same branches, so
`n_extra_edges + neutral_only_cycle_rank` equals `whole_network["cycle_rank"]`.
Cycles and parallel lines are descriptive evidence, not automatic data-quality
Findings.

### Switch-state bus graph scenarios

| Key | Contents |
|---|---|
| `status` | `assessed`, `inapplicable` (no switches) or `indeterminate` (invalid switch records) |
| `switch_counts` | `n_records`, `n_valid`, `n_invalid`, `n_assessed`, `n_declared_open`, `n_declared_closed` |
| `assessment` | `scope`, `reason`, `invalid_switch_ids`, `skipped_branch_ids`, `conductor_status`, `conductor_reason` |
| `declared`, `fixed_backbone`, `all_closed_envelope` | Conditional on `assessed`: graph counts of each view |
| `transition_counts`, `witnesses`, `witnesses_per_class_limit` | Conditional on `assessed`: per-switch classification counts and bounded witnesses |
| `conductor` | The mapped-conductor layer, with its own `status` |

`results[:connectivity]["switch_scenarios"]` compares the supplied
switch-state snapshot with a fixed backbone (all switch edges removed) and an
all-closed envelope (all valid switch edges included). Every view retains all
declared buses, including isolated buses, and counts each physical parallel
branch separately. The three views report bus, component, physical and simple
edge, physical and simple cycle-rank, parallel-excess, source-containing
component, and bus/load-without-source-path counts. The all-closed envelope is
a graph bound; it may combine mutually exclusive switch positions.

`transition_counts["classifications"]` counts all individually assessed switches:
`component_join` for an open switch between declared components,
`cycle_closure` or `parallel_closure` for an open switch within one
component, `bridge` for a closed switch whose opening splits a component,
and `alternate_path` for a closed switch whose opening leaves the component
connected. Each transition's component and physical cycle-rank deltas are
reported in `witnesses`, with at most five witnesses per class, sorted by
switch ID. Counts cover every assessed switch. For ties to a component
without a source path and bridges that remove such a path, witnesses include
affected bus and load counts. The result also counts ties between
source-containing components.

The result is `inapplicable` when there are no switches. It is
`indeterminate` if any switch lacks a Boolean `open_switch`, has a missing
endpoint, references an undeclared bus, or is a self-loop; the invalid IDs
appear in `switch_scenarios["assessment"]["invalid_switch_ids"]`.
Counterfactual counts are omitted in that case. Incomplete terminal maps do not
prevent a bus-graph assessment. `switch_scenarios["assessment"]["skipped_branch_ids"]`
lists invalid or self-loop declared branches excluded from graph counts;
`switch_scenarios["switch_counts"]["n_assessed"]` is zero when switch state
comparison is indeterminate.

`switch_scenarios["conductor"]` separately compares mapped terminal paths
for the declared, fixed-backbone, and all-closed views. Its counts include
mapped conductor edges, path components, components containing a declared
voltage-source or transformer winding port, and bus/load terminals without a
path to such a boundary. Each switch transition reports its change in path
components and the number of load terminals gaining or losing a boundary path.
This can expose a missing phase or neutral path even when the bus graph stays
connected. The `path_merge`, `path_split`, and `no_path_change` class
counts cover every assessed switch; JSON carries up to five sorted witnesses
per class. A multi-conductor switch changes all mapped terminal pairs
together. `cross_layer_counts` counts combinations such as
`cycle_closure|path_merge`, which show when the bus and mapped-conductor
graphs respond differently to the same switch. The implementation uses
bridge precomputation when pairs occupy different path components and an exact
group-removal calculation otherwise; `switch_scenarios["conductor"]["assessment"]["n_group_cut_fallbacks"]`
reports how many switches needed that calculation.

The conductor layer is `inapplicable` if bus terminal names or any required
line/switch, load, or boundary-port map is incomplete; its assessment lists
the affected record IDs. It is `indeterminate` if no source or transformer
boundary port exists. These statuses do not discard an applicable bus-graph
result. Transformer ports mark path boundaries on each winding side; the
analysis does not infer electrical continuity or phase conversion through
the transformer.

Source-path counts use only declared voltage-source and load bus incidence.
A graph path does not prove energization, switch operability, protection
compatibility, phase or voltage compatibility, capacity, or synchronization.
The `W.CONN.MESHED` and `E.CONN.DISCONNECTED` Findings describe only the
declared snapshot; switch scenarios introduce no Findings.

### Transformer banks and DC links

`results[:connectivity]["transformer_banks"]` lists single-phase units that join
the same two buses on different conductors (three line-to-neutral units, an
open-wye/open-delta pair, a center-tapped lighting unit with a power unit). Each
entry gives `bus_from`, `bus_to` and the sorted `units`. A bank is one branch of
the bus graph for radiality, and supplies the union of its legs' phases. A unit
whose secondary phase conductors another unit already spans (the same pair, or
the two legs of a center-tapped winding) is a parallel transformer: it is not
a leg and closes a cycle.

`results[:connectivity]["transformer_bank_groups"]` gives the full resolution
for every secondary bus with more than one single-phase unit: `supply_buses`
(the shared supply point, [defined above](#High-leg-delta-banks)), `bus_from`
(its first bus), `bus_to`, `units` (the legs), `parallel_units`,
`unassessed_units` (maps that cannot be read), `n_branches`, and `ambiguous`,
true when a unit partly overlaps the legs, as `a–b` beside `a–n` and `b–n`
does. A center-tapped unit anchors its bank: a unit across one of its legs is
the parallel one. The grouping is resolved for the whole pair before anything
is counted and does not depend on component ids. Unit pairs whose grouping
cannot be decided are listed in `undetermined_transformer_banks`
([reasons](#High-leg-delta-banks)).

`results[:connectivity]["dc_links"]` lists groups of AC buses whose converters
share one DC island; the buses of a group are connected through it. In the
degree and path metrics each DC island is a vertex of its own, joined to every
AC bus it couples, so a hop over a DC island counts as two and the metrics do
not depend on how the AC buses are named. `longest_path_buses` lists AC buses
only; `longest_path_vertices` is the same walk with each DC island shown as
`dc_island:<label>`. `dc_link_islands` gives the same groups with the
`dc_island` label (its smallest `dc_bus` id), so two islands that link the same
AC buses stay distinct. Cycles closed through a DC island are counted in
`results[:connectivity]["structure"]["whole_network"]["dc_mediated_cycle_rank"]`,
not as transformer-mediated, and the closing-branch witness is the DC link, with
an id of the form `<dc_island>:<bus>|<bus>`.

### Zone topology

Each entry of `results[:connectivity]["zones"]` has `label` (the zone's source
bus, or else its minimum bus id), `topology`, `phases` and `n_buses`.
`topology` is `three_phase`, `single_phase`, `split_phase`, `swer` or `other`.
A zone is `swer` only when a line or closed switch carries its one phase
conductor alone and no branch in the zone carries a neutral: the earth return
has to be witnessed by a branch. A two-wire section, or a branchless service bus
behind a single-phase transformer, is `single_phase`. `n_swer_zones` and
`n_split_phase_zones` count the tagged zones.

### Geographic evidence

`results[:connectivity]["spatial"]` is present when buses carry coordinate
fields, when the `[spatial]` section disables the pass or is invalid, or when
`extras.geojson` holds a GeoLayer that has not been applied. It describes coordinate quality, shared infrastructure,
geometry/topology candidates and an evidence-bound cleanup queue; coincidence
alone is not an error. Its keys and settings are in
[Spatial analysis settings & result keys](spatial_reference.md); the reasoning
is in [Spatial diagnostics](spatial_diagnostics.md).

## Service areas

`results[:service_areas]` says which buses carry no equipment, which branches of
the network serve nobody, and what lies on each side of each transformer. Two
buses are connected when a line or a closed switch joins them. An open switch, a
transformer, and a branch that maps only neutral or earth terminals at both ends
do not connect. The DC network is not traversed: a converter is equipment at its
AC bus.

Equipment is a load, generator, IBR, voltage source, capacitor, transformer
winding, shunt, or the end of a neutral-only branch. A shunt that only earths a
neutral is not equipment. That is decided from the terminals the shunt acts on,
those with a nonzero entry in its conductance or susceptance matrix: all of them
must have the neutral or earth role and none the phase role, and the susceptance
entries must sum to no more than the conductance entries, in magnitude. A neutral
reactor is therefore equipment, while a resistive neutral earth of any size is
not: a neutral earthing resistor at a substation counts as an earth. A bus joined
to one other bus by neutral conductors alone that holds nothing but an earth is an earth rod, and
counts as a neutral earth of the bus it hangs from. The earth, a shunt or an entry in
`perfectly_grounded_terminals`, must be on the terminal that the neutral conductor
reaches, and the bus must have no phase terminal.

The roles are the declared `terminal_conventions`. Without them they are the
naming convention (`n`) and the `neutral_terminal` of the bus. A case that has
neither, such as one with terminals `1` to `4` and no declaration, does not say
which conductor is the neutral. A conductance on a single terminal then counts as
equipment, and the bus is listed in `undetermined_shunt_buses`: whether it is an
empty end was not assessed. Declare `terminal_conventions` to settle it. The loading
and rating checks of transformers do not read `neutral_terminal`. Without
`terminal_conventions`, a bond between two neutrals that only `neutral_terminal`
names is therefore a connection to them, and they can find no downstream side where
this section finds one. A
three-wire or Kron-reduced case has no neutral terminal, so all its shunts are
equipment.

| Key | Type | Meaning |
|---|---|---|
| `n_buses` | Int | Number of AC buses |
| `equipment_free_buses` | Dict | `n`, `share_of_buses` (a fraction), the split `n_dead_end`, `n_pass_through`, `n_junction`, and the bus ids `pass_through` and `junction` |
| `dead_end_branches` | Dict | `n_branches`, `n_buses`, `share_of_buses`, `line_length_m`, `share_of_line_length` (of the lines with a declared length), `n_lines_without_length`, and `branches`, the largest first (`I.CONN.DEAD_END_BRANCHES`) |
| `line_length_m`, `n_lines_without_length` | Number | Declared length of all lines, and the number of lines without one |
| `undetermined_shunt_buses` | Vector | Buses with a shunt that may be a neutral earth, but the case does not say which terminal is the neutral; it counts as equipment |
| `areas` | Vector | One record per area ([below](#Areas-and-transformer-sides)) |
| `transformers` | Vector | One record per transformer ([below](#Areas-and-transformer-sides)) |
| `load_placement` | Dict | Whether loads share buses while service ends nearby are empty ([below](#Load-placement)) |
| `service_lines` | Dict | The likely service lines, and whether their phases match the equipment behind them ([below](#Service-lines)) |

Dead ends are found by repeated removal: a bus without equipment that has at most
one neighbor left is removed, until none remains. A chain or a small tree without
equipment is thus found whole. Neighbors are counted, not lines, so an end fed by
two parallel lines is still an end. The remaining buses without equipment are
pass-through points (two neighbors left) or junctions (three or more). A ring of
lines between different buses that carries no equipment is not removed, and neither
is a branch that ends at a transformer without customers, because a transformer is
equipment; `n_customers_downstream` of that transformer is then 0.

Lengths are sums over line records, so each of two parallel lines counts. They are
neither a route length nor a conductor length.

Each entry of `branches` has `buses`, `n_buses`, `n_ends` (buses with at most one
neighbor in the whole network), `attached_to` (the remaining buses it hangs from;
empty when the whole part has no equipment), `n_lines`, `line_length_m`,
`n_lines_without_length`, `n_neutral_earths`, `nominal_v` and `nominal_v_reason`.

### Areas and transformer sides

An area is a set of buses that lines and closed switches join without crossing a
transformer. Each entry of `areas` has:

| Key | Meaning |
|---|---|
| `anchor` | Smallest bus id of the area; other records refer to the area by it |
| `n_buses`, `n_nodes` | Buses, and points after closed switches and zero-impedance lines are collapsed |
| `nominal_v`, `nominal_v_reason` | Nominal voltage per conductor from `results[:voltage_levels]`, or `nothing` with the reason `voltage_levels_not_supplied`, `no_voltage_level` or `conflicting_voltage_levels` (values more than 5 % apart). Where the buses differ by less, it is the middle of their range, which does not depend on the number of buses |
| `equipment` | Count of each kind of equipment in the area |
| `n_dead_end_buses` | Buses of the area that are dead ends |
| `n_service_ends`, `n_service_ends_without_customer` | Line ends that look like service connections, and those without a load, generator or IBR |
| `transformer_sides` | The transformer sides connected to the area: `subtype`, `id`, `side` |

A service end is a point with one neighbor in an area below 1 kV per conductor
that a transformer or a voltage source is connected to, with nothing attached but loads, generators, IBRs and
neutral earths. The rule reads only the graph: it does not look at line length or
line code, and a mains cable that ends without a joint counts as well.

Each entry of `transformers` has `subtype`, `id`, `bank`, `sides`, `status`,
`reason` and `n_customers_downstream`. `bank` lists the units of the bank of
single-phase units it belongs to, and is empty for a unit on its own. A bank is
one transformer in all that follows, when each unit serves its own secondary
conductors; with a parallel unit in it, every unit stands alone. Units that share
their supply and secondary buses are one bank even when each feeds a circuit of its
own, so an idle unit then reports the customers of the others. A unit with a `bank`
can still be `undetermined`, as when a line or a jumper around it is a second path.
Single-phase regulators between the same two buses are a bank here, although
`results[:connectivity]["transformer_bank_groups"]` lists transformers only. Each side has `side`, `bus`, the `area` it is in,
`reaches` (which of `load`, `generator`, `ibr` and `voltage_source` are in that
area, and `transformer` when another unit is connected to it),
`shares_area_with_other_side`, and `downstream`.

A side is downstream when removing the transformer cuts it off from every source.
`n_customers_downstream` counts the loads, generators and IBRs there, also beyond
further transformers. Use this count to ask whether a transformer serves
anybody: `reaches` stops at the next transformer, so upstream of an in-line
regulator it shows `transformer` and no `load`. Where no side can be called downstream, `status` is
`undetermined`, `downstream` and `n_customers_downstream` are `nothing`, and
`reason` says why:

| `reason` | Meaning |
|---|---|
| `no_source` | No side reaches a source |
| `same_bus` | Every side is on one bus |
| `multiple_sources` | Without the transformer, sources remain in more than one part |
| `parallel_path` | Another path joins the two sides: a line, a closed tie between secondaries, or a second transformer |
| `no_side_with_a_bus` | The record names no bus |

### Service lines

`results[:service_areas]["service_lines"]` lists the lines that look like service
lines and compares their phase conductors with the phases of the equipment behind
them. Three-phase customers usually have a three-phase service and single-phase
customers a single-phase one.

The data model does not mark service lines, so they are inferred from the graph. A
service leads from a [service end](#Areas-and-transformer-sides) back through points
without equipment to the first junction or to a busbar, a point where a transformer or source is
connected. An end behind a point with equipment of its own and no other branch is
taken as the last span of a main (`end_of_main`) and is not compared. Looped services,
and services with several customers along them, are not found. Line length and line
code are not read.

The phase conductors are those of the last line before the customer. The phases used
are those that the loads, generators and IBRs at the end connect to. A phase of a WYE
load with zero power does not count when another phase has power and the load has no time series.

| Key | Meaning |
|---|---|
| `status`, `reason` | `assessed`; `inapplicable` (`no_low_voltage_service_end`, `no_service_with_a_customer`); `indeterminate` (`unresolved_terminal_roles`, `unresolved_phase_conductors`); or `skipped` (`voltage_levels_not_supplied`) |
| `n_services`, `n_compared` | Services found, and those whose phases were compared |
| `n_three_phase`, `n_fewer_phases` | Compared services with three phase conductors, and with one or two |
| `by_phase_match` | Compared services per `phase_match` |
| `by_reason_not_compared` | The other services per `reason` |
| `services` | One record per service |

Each entry of `services` has `lines` (from the customer to the network), `buses` (at
the customer), `attached_to` and `attached_position` (`junction`, `busbar`, or
`pass_through` for the end of a main), `line_length_m` (`nothing` when a length is
missing), `linecodes` and `n_lines_at_customer` (of the last span, which can be
parallel lines), `phase_conductors`, `phases_used`, `n_customers` (the number of
load, generator and IBR records), `phase_match` and `reason`.

| `phase_match` | Meaning |
|---|---|
| `consistent` | None of the cases below |
| `one_phase_used` | Three phase conductors, and all equipment is on one phase (`I.PROV.SERVICE_PHASE_MISMATCH`) |
| `one_phase_pair_used` | Three phase conductors, and all equipment is between the same two phases (`I.PROV.SERVICE_PHASE_MISMATCH`) |
| `phase_not_on_line` | Equipment uses a phase that the service does not have. `W.INT.FLOATING_LOAD_TERMINAL` reports it for a load |
| `nothing` | Not compared; `reason` is `no_customer`, `end_of_main`, `relabeled_at_end` (a switch or zero-impedance line at the customer joins differently named terminals), `unresolved_phase_conductors` (none, or more than three, as with terminals `1` to `4` and no declared neutral) or `unresolved_terminal_roles` |

### Load placement

`results[:service_areas]["load_placement"]` compares where the loads of the
low-voltage areas sit with the service ends that have none. A conversion that
places customers at the nearest known point, such as an address matched to the
nearest line, piles several on one bus and leaves the ends beside it empty. The
check counts such pairs over the whole network and gives one verdict, because
most areas are too small to be judged alone.

A customer is one load record. Two cases differ: single-phase records on three
different sets of terminals with equal powers are one three-phase customer per
three records, and where at least half of the load buses hold the same number of
records, that many count as one customer (`records_per_customer`). A record with
negative power on the same terminals as one with positive power is the production
of that customer and is not counted. The data model has no
customer count on a load, so a load that stands for many houses counts as one.

The counts are made on a reduced graph of each area below 1 kV per conductor, which
includes systems such as 1140 V between phases.
Closed switches and zero-impedance lines are collapsed, points without equipment
that a line passes through are removed, and chains of at most 0.5 m are joined to
one point. How a line is cut into pieces therefore does not matter.

- A **service end** is a point with one neighbor and no transformer or source that
  has a load, or that has no equipment and looks like a service. It does when its line is at
  least 2 m long, no shorter than the shortest 5 % of the ends with a load, and of
  a line code that at least 2 % of those use. With fewer than 20 loaded ends only the 2 m apply.
- A **shared bus** holds more customers than one connection normally serves: more
  than one, or more than two when `region` is `GB` or `UK`.
- A shared bus is **paired** when an empty service end lies within the search
  radius along the network and no other bus needs it. Two customers at a service
  end are paired only with an empty end that leaves the same point, which is the same
  neighbor in the reduced graph. Points joined by a closed switch, a zero-length line
  or a chain of at most 0.5 m are one point. A pole that only passes a line on to one service is
  removed, so the end of a last pole with one service leaves the previous junction. Without such an end
  they are taken as a looped service, which serves two customers through one end
  (`n_buses_taken_as_looped`). The radius is three times the
  median distance from a service end to the next, kept between 10 m and 1000 m.
  The number of pairs is the largest possible.
- A **mains bus** has a load and at least two neighbors.

Areas are sorted by `kind`: `customer`; `every_bus`, where at least 90 % of the
points between the ends have a load and hold 20 % or more of the load buses;
`aggregate`, with all load at the busbar or fewer than one customer per four service ends;
`no_service_ends`; and `no_load`. The first two are assessed when they have a
service end, and mains buses count only in the first.

Two counts are compared with a limit, as shares of the load buses: paired shared
buses (6 %), and paired shared or mains buses (9 %). `I.PROV.LOAD_PLACEMENT` is raised when
one of them is at least five and a binomial distribution at the limit gives that
many or more with a probability of at most 1 %. The test takes buses as
independent. Errors within one area are not, and there are two counts, so the 1 %
is nominal.

| Key | Meaning |
|---|---|
| `status`, `reason` | `assessed`; `inapplicable` (`no_low_voltage_load`, `no_area_with_individual_customers`, `too_few_load_buses` below 100); `indeterminate` (`implausible_line_lengths`, `loads_left_out`, `undetermined_shunts`, `search_limit_reached`); or `skipped` (`voltage_levels_not_supplied`) |
| `exceeds_reference` | `true` when a count is above its limit, `false` when not, `nothing` unless assessed |
| `tests` | One record per count: `statistic`, `n`, `n_load_buses`, `share`, `reference_share`, `p_value`, `exceeded`. `n_at_most` and `may_exceed` differ from `n` and `exceeded` only where a search stopped at 500 points |
| `region`, `profile`, `general_limits_assumed`, `customers_per_connection` | The declared region and what follows from it |
| `n_load_buses`, `n_customers`, `n_service_ends`, `n_empty_service_ends` | Totals of the assessed areas |
| `n_shared_buses`, `share_shared_buses`, `n_paired_buses`, `n_shared_buses_without_free_end` | Shared buses, and how many could be paired |
| `n_two_customer_ends`, `n_buses_taken_as_looped` | Service ends with two customers, and the shared buses left out as looped although an empty end lies within the radius |
| `line_length_per_load_point_m` | Line length per gap between load points. Below 0.5 m, with at least 100 gaps, the points collapse and the result is `indeterminate`: the lengths are in another unit, or the case is a compact installation such as a meter board |
| `search_radius_m`, `end_spacing_m`, `n_truncated_searches` | The search radius, the median spacing it follows, and searches that stopped at 500 points |
| `n_areas`, `n_areas_assessed`, `share_of_ends_in_aggregate_areas` | Areas by `kind`, and the ends in `aggregate` areas |
| `n_loads_above_low_voltage` | Loads that are not judged because their area is at 1 kV per conductor or above |
| `n_loads_left_out`, `share_of_loads_left_out`, `loads_left_out` | Loads in areas without a single nominal voltage or with a line without a valid length |
| `n_ends_with_undetermined_shunt` | Line ends whose shunt may be a neutral earth. The verdict is formed with and without them, and is `indeterminate` when the two differ |
| `significance_level`, `min_load_buses`, `min_paired_buses`, `records_per_customer` | Settings and the record count described above |
| `areas` | One record per low-voltage area, with `anchor`, `kind`, `assessed` and the same counts |

`I.PROV.LOAD_PLACEMENT` is informational, because the limit is one fixed share. It
does not adapt to the number of services per junction, or to the local rates of
flats, vacant ends and street lights, and correct placements exceed it where these
are high. Read it as a pattern worth checking.

**Correct placements that raise it.** These rates were measured with this check on
synthetic streets with a correct placement. The ordinary mix has 5 % flats, 10 %
vacant ends, 10 % street-light stubs and 10 % looped pairs, and the heavy mix twice
that. All four rates are assumptions.

| Layout | Services per junction, distance between junctions | Raised, ordinary mix | Raised, heavy mix |
|---|---|---:|---:|
| `suburb` | 2 to 4, 25 to 50 m | 0 of 100 | 50 of 50 |
| `dense` | 2, 6 to 10 m | 0 of 100 | 50 of 50 |
| `dense3` | 3, 6 to 10 m | 0 of 100 | 50 of 50 |
| `dense_long` | 2, 15 to 25 m | 0 of 100 | 46 of 50 |
| `rural` | 1 to 2, 80 to 200 m | 0 of 100 | 19 of 50 |
| `small` | 3 to 4, 25 to 50 m, few areas | 0 of 99 | 27 of 37 |
| `one_per_pole` | 1, 25 to 40 m | 0 of 100 | 17 of 50 |
| `terrace` | 4 to 6, 20 to 30 m | 0 of 100 | 50 of 50 |
| five services | 5, 20 to 30 m | 0 of 100 | |
| six services | 6, 20 to 30 m | 7 of 100 | |
| seven services | 7, 20 to 30 m | 10 of 100 | |
| eight services | 8, 20 to 30 m | 89 of 100 | |
| mixed | 4 to 8, 20 to 30 m | 5 of 100 | |
| six per pole | 6, 35 to 50 m | 23 of 100 | |
| eight per pillar | 8, 60 to 90 m | 25 of 100 | |

With more services at a junction, a looped pair is more likely to have a vacant or
street-light end beside it, and then it counts. Flats matter as much. With the
other rates ordinary, correct placements that raise it out of 100:

| Flats | `terrace` | `dense3` | `suburb` | `dense` |
|---:|---:|---:|---:|---:|
| 5 % | 0 | 0 | 0 | 0 |
| 10 % | 100 | 98 | 59 | 35 |
| 15 % | 100 | 100 | 100 | 100 |

In `terrace` with the ordinary mix the paired share averages 5.9 %, about half of
the networks are above 6 %, and only the binomial test keeps them silent.

**Wrong placements that do not raise it.** A network without this Finding is not
shown to be right:

- Customers piled in pairs, so that most load buses hold two, are read as two
  records per customer. A network with a load on every bus is not found either.
- Two customers moved to one service end are missed when the end left empty leaves
  another point. That is the usual result where each pole has one service: in
  `one_per_pole`, moving 30 % of the customers was rarely found (0 of 100 to a
  random end, 4 of 100 to the next end).
- All customers moved to their junction were not found in `dense`, `dense3`,
  `dense_long` and `one_per_pole` (0 of 100 each), because every junction then
  holds the same number.
- Piling so heavy that fewer than 100 load buses remain gives `inapplicable`
  (`too_few_load_buses`), whatever the number of customers.
- A customer whose only load record is negative is taken as the production of
  another customer on the same bus and terminals. In `suburb` with 30 % of the
  customers moved, 20 of 40 networks were found with 30 % net exporters and 12 with
  60 %, against 40 without.
- `length` in kilometers is recognized only when the lines as read are shorter than
  0.5 m per load point, so below 500 m per load point in reality.
- [`simplify_network`](@ref) removes empty line ends that have no shunt by default.
  Run the check before it.

Share of misplaced networks found, over the first eight layouts with ten trials each,
without flats, vacant ends, lights or looped services:

| Customers moved | To the junction | To a random end | To the next end | To the nearest bus after a 20 m position error |
|---:|---:|---:|---:|---:|
| 10 % | 0.01 | 0.00 | 0.64 | 0.00 |
| 20 % | 0.94 | 0.10 | 0.86 | 0.12 |
| 30 % | 1.00 | 0.50 | 0.85 | 0.52 |
| 50 % | 0.96 | 0.90 | 0.91 | 0.86 |

**Placement by address.** All customers within one square cell are put on the bus
nearest to their center. Networks found of 100, on the same clean streets:

| Cell, share placed this way | `suburb`, `terrace`, `dense_long` | `dense` | `dense3` | `one_per_pole` | `rural` |
|---|---:|---:|---:|---:|---:|
| 30 m, 50 % | 100 | 100 | 100 | 0 | 0 |
| 30 m, 100 % | 100 | 100 | 100 | 0 | 0 |
| 60 m, 50 % | 100 | 100 | 100 | 24 | 0 |
| 60 m, 100 % | 100 | 100 | 100 | 82 | 0 |
| 120 m, 50 % | 100 | 81 | 0 | 100 | 1 |
| 120 m, 70 % | 100 | 100 | 100 | 100 | 49 |
| 120 m, 100 % | 100 | 100 | 100 | 100 | 100 |

Gross errors are therefore found where a cell holds several customers. In `small`
most of these networks fall below 100 load buses.

The limit of 6 % comes from a design study of 190 networks, ten of them placed by
address, all from one utility and one conversion method. The study used a rule
that counted looped services. Its networks were not measured again with this check.

## Diversity

`results[:diversity]` measures parameter spread per category. Uniform values
across many components suggest synthetic or allocated data.

| Key | Type | Meaning |
|---|---|---|
| `load` | Dict | P, Q and power-factor statistics, phase imbalance, configurations, models, and load repetition (below) |
| `generator` | Dict | Generator spread |
| `line` | Dict | Length statistics |
| `linecode` | Dict | Series-resistance statistics and the share with mutual coupling |
| `transformer` | Dict | Distinct ratings and turns ratios |
| `bus` | Dict | Voltage-bound coverage |
| `symmetry_score` | String | `LOW` when no category is flagged, `MODERATE` when at most half the analyzed categories are, `HIGH` otherwise |
| `n_flagged_categories` | Int | Categories whose `symmetry_flag` is true |

Each category Dict carries `analysed` (whether it had data to assess) and, when
assessed, `symmetry_flag`.

`load["phase_imbalance"]` summarizes the active-power setpoint spread of each
multi-phase load, `(max − min) / mean(|p|)`. It is a per-load quantity, so it
is present whenever at least one such load has a nonzero setpoint, including on
a case with a single load, where `analysed` is `false` because there is nothing
to compare between loads. A load whose `p_nom` entries are all zero has no
defined spread and is left out; if every multi-phase load is like that, the key
is absent.

Load repetition counts identical ordered `(p_nom, q_nom)` declarations in
`results[:diversity]["load"]`: `n_total_loads`, `n_distinct_pq_tuples`,
`n_excess_repetitions`, `n_repeated_groups`, `n_members_of_repeated_groups`,
`largest_group_count`, and up to five `witnesses`. Group sizes 4, 3 and 1 give
8 loads, 3 distinct tuples, 5 excess repetitions and 2 repeated groups with 7
members. Values are grouped before conversion to Float64, so rounding cannot
create false matches. Loads with missing or misaligned P/Q are counted in
`n_excluded_loads`. Repetition does not establish duplicate customers.

## Operational

`results[:operational]` summarizes declared load, generation and limit coverage
at nominal setpoints.

| Key | Type | Meaning |
|---|---|---|
| `total_load` | Dict | `p_w`, `q_var`, `s_va`, `pf` and `pf_lag_lead` |
| `total_generation_capacity` | Dict | `p_max_w` (generators plus IBRs), `generator_p_w`, `ibr_p_w`, `q_max_var` |
| `generation_load_ratio` | Float or `nothing` | Local active capacity as a percentage of load; `nothing` without load |
| `import_dependent` | Bool | Local active capacity below 5 % of load |
| `passive_feeder` | Bool | The case declares no generator and no IBR |
| `load_by_configuration` | Dict | Load P per `configuration` |
| `transformer_utilisation` | Vector | Nominal downstream demand against nameplate ([below](#Transformer-utilization)) |
| `winding_limit_coverage` | Dict | Per-winding caps of `n_winding` transformers ([below](#Transformer-winding-caps)) |
| `line_thermal_coverage` | Dict | `n_lines`, `n_with_thermal_limit`, `n_unconstrained`, `pct_constrained` |
| `unloaded_phase_findings` | Int | Number of `I.OPS.UNLOADED_PHASE` Findings |
| `feeder_length` | Vector | One record per galvanic zone ([below](#Feeder-length-and-supply-boundaries)) |

`W.OPS.IMPORT_DEPENDENT` is raised only for a case that declares local
resources with negligible capacity; a passive feeder imports by construction.

### Transformer utilization

Each `transformer_utilisation` entry compares the nominal demand downstream of
a transformer with its nameplate. Which side is downstream comes from the
network, because `bus_from` and winding 1 are only the first side listed: with
the transformer removed, a side that no longer reaches a source is downstream.
A source is a voltage source. A connected part of the network without one, such
as an islanded microgrid, uses instead the generators and IBRs whose power is
not fixed by their data; `source_kinds` says which applied. An IBR's
`grid_forming` flag plays no part, because the solvers do not model it.

| Key | Type | Meaning |
|---|---|---|
| `id`, `subtype`, `s_rating_va` | | The transformer and its nameplate |
| `estimate_status` | String | `radial_component`: exactly one side reaches a source, and the figures below apply. `indeterminate`: they are `nothing` |
| `indeterminate_reason` | String or `nothing` | `parallel_path`: another path joins the source side to a further side, such as a parallel unit or a mesh. `multiple_sources`: without the transformer, separate parts each hold a source. `no_source`: no side reaches one. `same_bus`: every side is on one bus |
| `source_kinds` | Vector | What oriented the estimate: `voltage_source`, or `generator` and `ibr` where there is no voltage source; empty when nothing supplies the transformer |
| `downstream_sides` | Vector | `from` or `to`; `winding_k` for an `n_winding` unit, which can have several |
| `downstream_buses` | Vector | The transformer's own buses on those sides |
| `s_load_va` | Float or `nothing` | Sum of the nominal apparent powers of the loads downstream |
| `utilisation_pct` | Float or `nothing` | `s_load_va` as a percentage of the nameplate; above 90 raises `W.OPS.XFMR_OVERLOADED` |
| `downstream_generation_capacity_w` | Float or `nothing` | Declared active capacity of the generators and IBRs downstream |
| `comparison_basis` | String | Always `nominal_demand_to_nameplate` |
| `modeled_limit_compliance` | String | Always `unassessed` |

Generators and IBRs beside a voltage source do not count as sources, so the network side of a PV
step-up unit is its source side. Such a unit usually shows 0 % utilization: its
nominal demand is zero, and its generation capacity is reported but not
compared with the nameplate. Overload by export is therefore not assessed. The
demand of all downstream windings of an `n_winding` unit is added and compared
with its single `s_rating`.

`results[:assessment]` counts the estimated and indeterminate transformers, with
the reasons, under the check `nominal_transformer_demand`.

This is an aggregate nameplate screen; the per-coil estimate is the
[coil headroom](#Qualified-nominal-transformer-coil-headroom) in pre-flight.

### Transformer winding caps

For two-winding subtypes the OPF turns `s_rating` into a per-coil cap. An
`n_winding` transformer is different: only per-winding `i_max` (coil current)
and `s_max` (coil apparent power, shared equally among phase legs) limit it.
`results[:operational]["winding_limit_coverage"]` lists each winding's caps
with field paths, and `W.OPS.XFMR_UNCONSTRAINED` flags windings with no finite
supported cap. A cap can be absent or explicitly `Inf`; observations count both
states, so an intentional unbounded declaration stays visible. Zero is a real
restriction. Direct neutral-current caps are not assessed, and this is declared
data, not a built or solved model. Other subtypes are reported as not
applicable.

### Feeder length and supply boundaries

`results[:operational]["feeder_length"]` reports, per galvanic zone, how far (by
declared line length) the farthest bus is from the nearest *supply boundary*: a
voltage source, or a transformer port with a source beyond it. For a chain of
four 100 m lines fed from both ends this is 200 m (`boundary_reach_m`), while
`reach_m` / `anchor_extent_m` measures 400 m from one end.
`I.OPS.FEEDER_LONG` and `I.OPS.FEEDER_SHORT` compare `boundary_reach_m` with
per-band thresholds ([thresholds](howto_thresholds.md); likely causes are in the
[finding-code reference](findings.md)).

`observations.impedance_basis_counts` separates per-length `length_scaled`
linecodes, inline `absolute_section` matrices and `unresolved` declarations.
As in the model, inline matrices win when a line also names a linecode;
`inline_overrides_linecode` counts those lines.
Length errors scale linecode impedances; inline matrices are absolute section
totals and do not change with length.

Each transformer port records a `port_role`: `source_beyond_port` (a possible
supply into the zone), `no_source_beyond_port` (load side) or `unresolved`. Two
or more ports with a source beyond them mean parallel supply, which the report
lists for review. Supported boundaries are voltage sources and untapped two-port
`n_winding`, `single_phase`, `center_tap`, `wye_delta` and `delta_wye`
transformers whose voltage bases agree (source magnitudes within 5%, cycle
ratios within 10⁻⁹). A port's `v_nom` is on the bus basis, phase to reference:
a `single_phase` or `center_tap` winding across two phases with no neutral is
line-to-line, so its `v_nom` is divided by √3, which assumes the two phases
are 120° apart, as in a three-phase system. A `center_tap` secondary keeps its
per-leg `v_nom_to`, the leg-to-center-tap voltage. Anything else leaves the
distance unassessed with a stated reason rather than a guess. A zone of one
bus has no line to measure, so its `status` and `threshold_status` are
`inapplicable` with reason `single_bus_zone`, and `boundary_reach_m` is
`nothing`. The metric is graph distance; it does not compute voltage drop,
flow or energization. Missing or invalid lengths leave it indeterminate; regularized
electrical lengths suppress the threshold comparison.

A zone with more than one qualified supply-boundary bus is compared only
against the band's `multi_boundary` thresholds, which are absent by default
([configuration](howto_thresholds.md)).

## Load models

`results[:load_models]` classifies load models.

| Key | Type | Meaning |
|---|---|---|
| `by_model` | Dict | Load count per model (`constant_power`, `constant_current`, `constant_impedance`, `zip`, `exponential`) |
| `n_voltage_dependent` | Int | Loads whose demand depends on voltage |
| `zip_equivalent` | Vector | Exponential loads with integer exponents in {0, 1, 2}, representable losslessly as ZIP (`I.LOAD.EXP_ZIP_EQUIVALENT`) |
| `nonlinear_no_vmin` | Vector | Voltage-dependent loads on buses without a lower voltage bound (`W.LOAD.NL_NO_VMIN`) |

## Provenance

`results[:provenance]` records where the data most likely came from and which
modeling conventions it encodes. The physics is in
[How network diagnostics work](methodology.md).

| Key | Type | Meaning |
|---|---|---|
| `convention` | String | The convention statement repeated in the report header: wires per level, grounding, length normalization, line-model mix |
| `linecodes` | Dict | `by_linecode` (per-linecode matrix classification, including the balance tier) and `verdict_counts` |
| `impedance_transform` | Dict | Phase-to-neutral, modified phase-to-neutral and Kron classification per linecode: `by_linecode`, `by_type`, `evidence_by_linecode`, `classification_version`, `legacy_projection` ([interpretation fields](#Provenance-interpretation-fields)) |
| `inline_line_matrices` | Dict | Invariant checks on lines that carry their own matrices: `checked`, `n_checked` |
| `line_models` | Dict | Line model per element (series, symmetric π, asymmetric π, Γ): `counts`, `by_element`, and the `asymmetric_pi`, `gamma` and `shunt_conductance` lists |
| `geometry_crosscheck` | Dict | Linecodes compared with their compiled conductor geometry: `checked`, `mismatched`, `n_checked` |
| `wires_by_level` | Dict | Level label → wire count (`wires`), `nominal_v`, `n_with_neutral_terminal` (buses whose terminals include a neutral) and `n_with_neutral` (buses on a branch that carries a neutral conductor), among others |
| `grounding` | Dict | Neutral grounding structure: `convention`, `n_grounding_points`, `n_floating`, `floating_components`, `all_perfectly_grounded`, `n_buses_with_neutral`, `n_neutral_branches`, `n_neutral_components`, and `earth_return_only_sections` (the sections flagged by `W.PROV.NEUTRAL_EARTH_RETURN_ONLY`, empty when none) |
| `earthing_zones` | Vector | One record per galvanic zone (phase-conductor continuity, as in the topology section): earthing `tag`, `status`, star-point earthing, downstream neutral earths, `protective_system_status`, and `neutral_system`, the id of the shared neutral system when return-only (neutral or earth) lines tie the zone's neutral to other zones, else `nothing`. Star points are the zone's infeeds: voltage sources and the transformer windings whose other side is nearer a source; a winding whose other side is farther from the source is listed in `load_side_windings`, and its neutral earth counts as a downstream earth. A `single_phase_autotransformer` or `open_delta_regulator` joins its buses into one zone and supplies no star point. For a zone reported as `I.PROV.SWER_ZONE`, `earth_return` is `true` and `n_return_electrodes` counts every electrode on the earth-return terminal, perfect grounds included |
| `neutral_systems` | Vector | One record per shared neutral system (`id`, `n_zones`, `zone_anchors`, `n_buses`), referenced by `earthing_zones[*]["neutral_system"]` |
| `earth_points` | Dict | One record per terminal tied to the ground reference (`points`, compact), per conductor section that reaches an earth (`sections`), and the spread of finite impedances per role (`by_role`, ties on phase conductors left out). The neutral of a voltage-source bus is a perfect point: the solver holds it at the reference. A one-terminal shunt on a phase conductor, such as a single-phase capacitor, is a point with `terminal_role` `phase`. A point carries its complex impedance, `role` (`source`, `transformer`, `customer`, `network`), `regime` (`multi` when its conductor section reaches another earth, `earth_return` when only another section of its galvanic island does, otherwise `single`), nominal voltage, the nominal tie current `nominal_tie_current_a` (nominal voltage to ground over the tie impedance: a scale for the tie, not a fault current) and its ratio `nominal_tie_current_ratio` to the rated current of the island's infeed transformer, `conductor_ratio` (impedance over the conductor path to the nearest other earth), `charging_ratio` (island charging current over nominal tie current) and `unit_return_current_share`. A section carries `parallel_earth_ohm` (all its earths in parallel) and `earth_return_share`: the fraction of a unit return current, injected by the connected devices in proportion to their ratings, that leaves the conductor through earth. `profile` is `nothing` unless `provenance.earthing.profile` selects a design-practice profile; it then holds the profile's `name`, its `status` (`applied`, or `not_assessed` when the earth points could not be read) and `n_outside`. Conductors are represented by their self-impedance, so the share is that of a power-flow solve on an uncoupled line and overstates it on a coupled one, for a single load by the factor ``|z_{nn}| / |z_{nn} - z_{pn}|`` (1.07 on a cable-like test line, 1.45 on a synthetic overhead line compiled with modified Carson; `test/earth_return_share_pf_tests.jl`); a metric that cannot be computed is `nothing` |
| `opendss_defaults` | Dict | `n_default_hits`, `default_z_linecodes`, `length_normalized` |
| `transformer_reference` | Dict | `status` (`skipped` without a region, `not_covered` with `available_regions` when the package has no units for it, else `checked`), `region`, `n_checked`, and `by_transformer`: per `subtype/id`, the match `status`, `unit`, `reason`, `band_units`, and the values compared with their bands (`z_full_pu`, `z_full_band_pu`, `z_half_pu`, `z_half_band_pu`, `xr`, `xr_band`, `load_loss_W`, `no_load_loss_W` and their limits) |
| `conductor_reference` | Dict | Names compared with the standard conductors of a region: `status` (`skipped`, `not_covered` with `available_regions`, or `checked`), `region`, `n_matched`, and `by_element`: per `linecode/id` or `wire_data/id`, the `status` (`matched`, `inconsistent`, `ambiguous`, `inapplicable`, `unnamed`), `conductor`, `reason` and `named` |
| `zone_current_bases` | Dict | Low-voltage zones whose current base for `OpfScaling(:zonal_ampacity)` cannot come from a branch rating (`W.SCALE.ZONE_CURRENT_BASE_FALLBACK`): `status` (`complete`, `fallback`, or `indeterminate` with a `reason`), `n_zones`, `base_source_counts`, `n_fallback_zones`, `n_single_bus_fallback_zones`, `fallback_bus_share` |
| `capacitor_like_shunts`, `reactor_like_shunts` | Dict | `n`, `ids` of shunts that look like capacitor or reactor banks |
| `switch_like_lines` | Dict | `n`, `ids` of lines below the switch-like impedance thresholds |
| `line_voltage_level_bridges` | Dict | `n`, `ids` of lines whose endpoints sit at different voltage levels |
| `redundant_voltage_bounds`, `inconsistent_bounds`, `inapplicable_voltage_bounds`, `overlapping_voltage_bounds` | Dict | `n`, `ids` of buses with voltage-bound declarations of that kind |
| `voltage_source_sequence` | Dict | `n`, `ids` and `arrangements`: voltage sources whose angle arrangement is not a positive-sequence rotation |
| `source_at_lv_busbar` | Dict | `n` and `ids`: three-phase voltage sources pinned on a low-voltage bus that supplies loads, with no Thevenin line behind them (`I.PROV.SOURCE_AT_LV_BUSBAR`) |
| `i_max_incomplete` | Dict | Lines, switches and transformers with partial or absent current ratings |
| `powerio_conversion` | Dict | What the OpenDSS import could not carry: `n_classes`, `n_diagnostics`, `by_code`, `source` |

### Impedance hint evidence

The impedance provenance hints (`I.PROV.SEQ_DERIVED`,
`I.PROV.DECOUPLED_PHASES`, `I.PROV.IMPEDANCE_TRANSFORM_*`) keep their evidence
in `detail["interpretation"]`; how to read each pattern is in
[Impedance provenance hints](methodology.md#Impedance-provenance-hints).

- `observations["by_linecode"][id]` records `n_conductors`, `phase_block_only`
  (a conductor lies outside the inspected phase block) and
  `additional_conductor_coupling_ratio` (the relative coupling to it). The
  decoupled-phases hint adds `phase_self_uniform`, which separates uniform from
  unequal diagonal terms; the sequence hint adds the implied `z1` and `z0`.
- `observations["pattern_comparison"]` compares matrix statistics with the
  reference patterns.
- The Kron hint's `supporting_context` counts the uses of each linecode:
  `n_mv_hv_lines`, `n_lv_with_neutral_lines`, `n_lv_delta_fed_lines` and
  `n_unassessed_lines` sum to `n_other_or_unassessed_lines`, each with bounded
  line-ID examples. Its `implications` carry the id `known_mv_hv_context` when
  every referenced use is a positively identified MV/HV line,
  `delta_fed_three_wire_context` when the LV uses are all in electrically
  connected sections that only delta secondary windings supply, `unused_linecode_context` when no line
  uses the linecode, and `unassessed_use_context` when some uses have
  incomplete or mixed voltage or map evidence.

Converter-generated source equivalents (linecodes whose `source` names a
Thevenin or source impedance, e.g. from `from_dss`) are classified but never
flagged; the report counts them. The interpretation fields are described in
[Provenance interpretation fields](#Provenance-interpretation-fields) below.

## Pre-flight

`results[:preflight]` screens for infeasibility before a solve.

| Key | Type | Meaning |
|---|---|---|
| `generation_adequacy` | Dict | `total_load_w`, `total_gen_cap_w`, `total_ibr_cap_w`, `adequacy_ratio` (local active capacity over load, as a fraction; `nothing` without load) and `import_dependent` (ratio below 0.5, or no load). This threshold differs from the 5 % of `results[:operational]["import_dependent"]` |
| `voltage_bound_tightness` | Dict | Bound coverage: `n_buses`, `n_with_lower_bound`, `n_with_upper_bound`, `n_with_bounds_by_kind`, `n_without_bounds`, `buses_without_bounds` |
| `constraint_conflicts` | Dict | `n_conflicts` and `conflicts`: lower bounds above upper bounds (v/vpn/vpp/vpos, p, q) |
| `source_setpoints` | Dict | `n_source_oob` and `violations`: source magnitudes outside the `v_min`/`v_max` of the terminal they fix. `n_unassessed` and `unassessed`: setpoints and bounds that could not be read or assigned to a bus terminal, as `source`, `bus` and `reason`; the terminal and Markdown reports list them. `sources` has one row per source (`status`, first `reason`) for the assessment coverage. `status` is `"assessed"` when every setpoint with a bound was compared, `"indeterminate"` when `unassessed` has an entry, and `"not_assessed"` when terminal roles cannot be resolved |
| `source_bus_generators` | Dict | Generators on a source bus, counted as bounded and unbounded, with `generators` |
| `generator_reactive_bounds` | Dict | `status`, `n_generators_without_q_bound` and `generators`: generators with a phase that has no `s_max` entry and lacks `q_min`, `q_max` or both (`W.PRE.GENERATOR_Q_BOUND_MISSING`); `status = "not_assessed"` when terminal roles cannot be resolved |
| `topological_risk` | Dict | `n_voltage_sources`, `single_point_of_failure` and switch counts. The reports show the source count. `single_point_of_failure` is a legacy count predicate, true when at most one source is modeled (including none); it is the normal case, raises no Finding, and says nothing about physical redundancy, since one modeled source often stands for an upstream equivalent |
| `transformer_coil_headroom` | Dict | Nominal per-coil headroom of a single-phase bank ([below](#Qualified-nominal-transformer-coil-headroom)) |
| `tpia_status` | String | Always `not_run`; reserved |

### Qualified nominal transformer coil headroom

`results[:preflight]["transformer_coil_headroom"]` exposes a
nominal-demand estimate, separate from the supplied-result
`profile_solution(net, result).results[:transformer_loading]` report.
The same block is carried by `execute_analysis`, JSON analysis reports and the
`analyze_case` recipe. Markdown includes the coil table and unassessed
reasons; terminal reports show the stable preflight Findings.

The supported domain is one `single_phase` transformer bank in a connected radial
network with exactly one upstream voltage source, explicit ordered branch maps,
and phase-neutral `SINGLE_PHASE` or `WYE` loads. A case may use its documented
`n`/`N` neutral naming convention or declared terminal roles; the report records
which was used. Endpoint labels are never matched as a substitute for an absent
map. Lines may be oriented either way and may explicitly permute phase labels.
Fixed open switches are omitted from the supply graph; isolated buses make this
whole-network screen inapplicable. Reverse-fed transformers, multiple
banks or supplies, meshes (including parallel paths), phase-to-phase/delta loads,
ZIP/exponential models, local generation, IBRs, separate shunts/capacitors,
DC devices, control profiles and authored tap bounds/decisions are unassessed.
The screen does not allocate the unsupported cases by phase count or bank
totals.

For each mapped downstream coil, sum signed `p_nom` and `q_nom` and calculate
`S_nom = hypot(sum(P_nom), sum(Q_nom))`. P must be nonnegative; signed Q permits
nominal reactive cancellation. Constant-power, constant-current and
constant-impedance loads are evaluated at their own nominal voltages; the latter
two require finite positive `v_nom`. This assumes nominal voltage everywhere,
without calculating voltage drops, neutral displacement or mutual coupling.
Line/transformer losses, charging and magnetizing demand are omitted. Upstream
loads are outside the transformer sum. Local sources and compensation are
excluded rather than credited against demand. Source, voltage and current
limits are unassessed. A fixed positive tap does not change this ideal nominal
power accounting; tap bounds or control declarations receive no estimate.

Only this native `single_phase` phase-neutral bank uses
`s_rating / mapped_coil_count` as the from-side nameplate cap. Missing, zero,
negative or nonfinite ratings give an indeterminate result, never a zero cap.
The estimator does not infer other subtypes' caps or touch solver constraints.
Each estimated row records from/to terminals, source terminal, nominal P/Q/S,
cap, utilization, headroom and individual load contributions with ordered
source paths. The bank summary sums coil apparent magnitudes. Missing or
ambiguous data yield no partial numeric allocation and a stable reason.

For example, a 100 kVA three-coil bank has a 33.3 kVA cap per coil. With 40 kW
on coil 1 alone, nominal bank utilization is 40 %, but coil 1 is at 120 % with
headroom −6.667 kVA.
`W.PRE.XFMR_COIL_HEADROOM` flags negative nominal headroom;
`I.PRE.XFMR_COIL_UNASSESSED` explains transformers outside the screen's domain,
once per reason, and `W.PRE.XFMR_COIL_UNASSESSED` reports per transformer
missing or invalid data that keeps the screen from concluding.
`W.OPS.XFMR_OVERLOADED` is the separate aggregate nominal-load warning above
90 %.

Positive headroom does not prove feasibility and negative headroom does not
prove infeasibility. The result records both limitations (`proves_feasibility`,
`proves_infeasibility`), its `assumptions` and `solver_run = false`. It neither retries a solve nor edits the network.
This is a nominal-demand screen. Assessing a solved network also requires
checking its equations, operating limits and recovered quantities.

## Schema

`results[:schema]` validates the document against the bundled JSON Schema and
catalogs fields outside the data model.

| Key | Type | Meaning |
|---|---|---|
| `jsonschema_ran` | Bool | A JSON Schema exists for the case's spec version and was applied |
| `jsonschema_valid` | Bool | Conditional on `jsonschema_ran`: the document passed |
| `spec_version` | String | Conditional on `jsonschema_ran`: the version validated against |
| `unknown_fields_by_type` | Dict | Component type → fields not in the data model (cataloged, not rejected) |
| `n_component_types_with_unknown` | Int | Number of entries in `unknown_fields_by_type` |

## Completeness

`results[:completeness]` has one Dict per component type present in the case
(`bus`, `line`, `linecode`, `load`, `shunt`, `voltage_source`, `transformer`,
…), with `n_components` and `n_with_missing` (components missing a required
field, `E.COMP.MISSING_REQUIRED`). Every type except `transformer` also has
`optional_coverage`: optional field → number of components that declare it.
Transformer requirements are checked per subtype.

## Domain rules

`results[:domain_rules]` checks numerical plausibility; the Findings carry the
detail.

| Key | Type | Meaning |
|---|---|---|
| `n_checks_run` | Int | Individual plausibility checks evaluated |
| `load_voltage_base` | Dict | How many voltage-dependent loads had their `v_nom` compared with the nominal voltage across their terminals (`n_compared`), how many had not because the case does not determine that voltage (`n_indeterminate`), and `indeterminate`: reason → `count` and up to 20 example `loads`. See [below](#Load-voltage-base) |
| `max_adjacent_impedance_ratio` | Float | Largest series-impedance ratio between lines sharing a bus (buses with a source, transformer or switch excluded) |
| `terminal_conventions` | Dict | Resolution of the case's terminal-role labels: `status`, `role_source`, `resolved_roles`, `declarations`, `invalid_declarations`, `unclassified_labels`, `unused_labels`, `unassessed_paths`, and the bounded usage view `usage_summary` (`n_references`, counts `by_reference_status` and `by_component_type`), `usage_witnesses` (up to `usage_witness_limit` rows, problem statuses first), `usage_witnesses_truncated`, `usage_ledger_included`; the full `usage` ledger only when `[domain_rules] terminal_usage_ledger = true` |
| `unloaded_free_taps` | Vector | For each unit that `I.DOM.XFMR_FREE_TAP_NO_CUSTOMERS` names: `subtype`, `id` and all `downstream_buses` |
| `free_taps_not_named` | Vector | For each unit with a free tap that the check found no customers behind and did not name: `subtype`, `id` and `reason`, for example that the tap decides too much power. In a case with a record that cannot be read, every unit with a free tap |

### Load voltage base

`W.LOAD.VNOM_MISMATCH` compares `v_nom` with the nominal voltage of each coil. A
load is not compared for one of these reasons:

| Reason | The case does not determine the coil voltage because |
|---|---|
| `no_bus_level` | no voltage source reaches the bus |
| `unresolved_roles` | a terminal has no single role in `terminal_conventions` |
| `inferred_roles` | the case declares no `terminal_conventions`, and a label of the pair may name a return conductor |
| `unsupported_connection` | the `configuration` and `terminal_map` do not describe coils |
| `floating_two_wire` | the coil goes to a neutral or earth, and only a winding between two phases feeds the service, so nothing sets the voltage to earth |
| `earthed_phase` | a phase conductor of the service is held at earth, and no winding is across the two terminals |
| `split_phase` | a terminal is on a split-phase service, and neither a winding, a verified high-leg bank nor the source angles give the voltage |
| `pair_in_phase` | the case declares no voltage between the two terminals |

Two phases of any other service count as 120° apart. This is wrong behind an
open-wye bank with one unit of reversed polarity, whose two phases are 60° apart
with the phase-to-neutral voltage between them. On such a 230 V bank a
`SINGLE_PHASE` load between the phases with the correct `v_nom` of 230 V gets
the warning, with 398.4 V expected, and one with a wrong 400 V gets none. This is
a regression for that topology: the check gave the right answer there when it
compared every `SINGLE_PHASE` load with the phase-to-neutral voltage. Declare the
angles in the bus's `va_nom` to have such loads compared correctly.

## Redundancy

`results[:redundancy]` lists components that can be removed or merged.

| Key | Type | Meaning |
|---|---|---|
| `zero_loads`, `zero_shunts`, `zero_capacitors`, `unused_linecodes` | Dict | `n`, `ids` |
| `sparse_phase_loads` | Dict | `n` and `loads`: WYE loads with zero phases, load id → dead phase indices |
| `mergeable_loads` | Dict | `n_groups`, `groups`: loads on one bus with the same configuration and terminal map (time-series loads excluded) |
| `mergeable_lines` | Dict | `n_groups`, `groups`: series lines that can be merged (junction-aware) |
| `parallel_lines` | Dict | Parallel line records per bus pair (below) |
| `duplicate_linecodes` | Dict | `n_duplicate_groups`, `groups` |
| `dual_thermal_limits` | Dict | `n`: components that declare both `i_max` and `s_max` (`W.RED.DUAL_THERMAL_LIMIT`) |
| `dc_redundancies` | Int | DC-network redundancies such as self-loop DC branches |

Parallel line records are grouped by bus pair and compared after endpoint
normalization: a reversed record has its from/to fields swapped and its angle
bounds negated, then terminal maps are compared in order, with no inferred
permutation, followed by every other declared field except `meta`. Classes are
`incomplete_terminal_map`, `terminal_map_disagreement`,
`unsupported_orientation`, `same_declared_fields` and
`different_declared_fields`; `classification_counts`,
`member_counts_by_class`, `excess_counts_by_class`, `n_parallel_excess` and
`n_identical_group_excess` count them, and `witnesses` keeps up to five per
class. Matching records are inspection candidates, not proven duplicate assets
(`asset_identity = "unassessed"`). The same evidence appears in
`results[:connectivity]["structure"]["parallel_lines"]`.

## Integrity

`results[:integrity]` checks referential and structural integrity.

| Key | Type | Meaning |
|---|---|---|
| `n_reference_issues` | Int | References to undeclared buses or terminals |
| `n_dimension_issues` | Int | Arity and matrix-dimension mismatches |
| `n_galvanic_islands`, `n_without_reference` | Int | Galvanic islands, and those without a voltage reference (`E.INT.NO_VOLTAGE_REFERENCE`) |
| `n_unreferenced_conductor_groups` | Int | Conductor groups in a referenced island that the reference does not reach |
| `n_floating_load_terminals` | Int | Loads, generators and IBRs with a phase terminal no branch wires (`W.INT.FLOATING_LOAD_TERMINAL`) |
| `n_unused_bus_terminals` | Int | Buses that declare a terminal no component references (`W.INT.UNUSED_BUS_TERMINAL`) |
| `impedance_spread`, `n_low_impedance_lines` | Float, Int | Conditional on at least three lines with a series impedance: max/min impedance ratio, and lines below 10⁻³ of the median (`W.INT.LOW_IMPEDANCE_LINE`) |

## Spec conformance

`results[:spec]` checks Task Force specification rules that the JSON Schema
cannot express.

| Key | Type | Meaning |
|---|---|---|
| `n_voltage_sources` | Int | Declared voltage sources (the specification expects one) |
| `n_ibr_issues` | Int | IBR prime-mover, topology and terminal-map arity issues |
| `n_triangular_linecodes` | Int | Linecodes stored upper-triangular instead of full row-first |
| `n_conformance_issues` | Int | Total conformance issues |
| `n_phase_to_neutral` | Int | `E.TMAP.PHASE_TO_NEUTRAL` Findings |
| `n_cross_phase_lines` | Int | Lines and switches whose from and to maps differ |
| `n_permuted_terminal_maps` | Int | Branch ends whose map is not in the bus's terminal order |

## Benchmark readiness

`results[:benchmark]` assesses whether the case is a well-posed OPF benchmark
([rationale](methodology.md#Benchmark-readiness)).

| Key | Type | Meaning |
|---|---|---|
| `objective_wellposed` | Bool | A generator or voltage source carries a cost |
| `only_slack_generation` | Bool | The only priced element is the slack and no dispatchable DER exists |
| `n_generators`, `n_ibrs`, `n_with_cost` | Int | Generators, IBRs and costed generators |
| `pct_v_bounds` | Float | Buses with `v_min`/`v_max`, in % |
| `pct_voltage_magnitude_bounds` | Float | Buses with any voltage-magnitude bound, in % |
| `n_vpn_bounds`, `n_vpp_bounds`, `n_vpos_bounds` | Int | Buses with phase-to-neutral, phase-to-phase and positive-sequence bounds |
| `pct_thermal_limits` | Float | Lines with a thermal limit, in % |
| `n_gen_no_dof`, `n_gen_zero_cost`, `n_same_cost_gen_pairs`, `n_loads_zero_pnom` | Int | Counts behind `W.BENCH.GEN_NO_DOF`, `W.BENCH.GEN_ZERO_COST`, `W.BENCH.GEN_DEGENERATE_COST` and `I.BENCH.LOAD_ZERO_PNOM` |
| `suggestions` | Vector | Augmentation suggestions as text (`I.BENCH.AUGMENTATION`) |

## Report-level blocks

### Assessment coverage

`results[:assessment]` records which tracked checks could be assessed.

| Key | Type | Meaning |
|---|---|---|
| `checks` | Vector | One record per tracked check |
| `check_status_counts` | Dict | Checks per status |
| `scope` | String | `explicit_producer_status_with_legacy_coverage_unknown` |
| `comprehensive_validation` | Bool | Always `false`: coverage is not a validation score |

Each check record has `check`, `entity_unit`, `n_entities`, `status`,
`status_counts`, `reason_counts`, `reason_counts_by_status`, `reason` and
`outcome`. A status is one of `assessed`, `skipped`, `inapplicable`,
`indeterminate` or `unknown`; it is separate from severity. A check's status
ignores the entities it does not apply to: a check whose entities are all
`assessed` or `inapplicable` is `assessed`. Reports show a one-line summary
plus the checks you can act on.
Passes without a complete coverage ledger appear only in JSON, as
`<pass>_remaining_coverage` checks with status `unknown`.

### Regional checks

`results[:regional_checks]` records which comparisons with one region's reference
data or practice were made.

| Key | Type | Meaning |
|---|---|---|
| `region` | String or `nothing` | The shared region: `analyze(net; region)` or `provenance.region` |
| `checks` | Vector | One record each for `transformer_reference`, `conductor_reference`, `load_placement` and `earthing_profile` |

Each record has `check`, `status`, `region` (the one the check used), `source`,
`setting` (the check's own configuration key), `n_checked`, `n_entities`,
`entity_unit` and `reason`. `n_checked` counts the transformers that a reference
unit could be compared with, the conductor records whose name identifies a standard
conductor, or the load buses judged. `n_entities` counts all transformers of the case, also those of subtypes
without reference units (only `single_phase`, `center_tap`, `wye_delta` and `delta_wye`
have them), or all conductor records; it is `nothing` for load placement. `available_regions` lists the regions with data
when the status is `not_covered`, and `profile` names the earthing profile. Except for
`check`, `status`, `setting`, `source` and `entity_unit`, a value that does not apply is `nothing`.

| `status` | Meaning |
|---|---|
| `checked` | The comparison was made; `n_checked` may be 0 |
| `general_limits` | Load placement was judged without a region |
| `not_covered` | A region is set, but the package has no data for it |
| `skipped` | No region or profile is set, or the check is turned off |
| `inapplicable`, `indeterminate` | As the check itself reports, with the `reason` |

`source` is `check` (the check's own key), `shared` (the shared region), `off` (the
check's own key is `"none"`) or `unset`.

### Consolidation

`results[:consolidation]` records what report consolidation changed
([how consolidation works](analysis.md#Report-consolidation)).

| Key | Type | Meaning |
|---|---|---|
| `rolled_up` | Vector | One entry per roll-up: `code`, `n` |
| `subsumed` | Vector | One entry per dropped code: `code`, the covering code `by`, `n`, and `components` for per-component subsumption |
| `rollup_threshold` | Int | The threshold in effect |
| `n_findings_before`, `n_findings_after` | Int | Finding counts before and after consolidation |

### Configuration

`results[:config]` records the settings behind the report.

| Key | Type | Meaning |
|---|---|---|
| `overrides` | Dict | Dotted key path → value of every setting that differs from the packaged defaults, such as `"provenance.region"`; empty with the defaults. A non-finite number is the text `"Inf"`, `"-Inf"` or `"NaN"` |
| `sha256` | String | SHA-256 hash of the full configuration |
| `defaults_sha256` | String | The same for the packaged defaults, so that two reports can be compared without their files |

## Provenance interpretation fields

`provenance.impedance_transform.classification_version = "2"` separates
PN/MPN/Kron heuristic candidates from declared, unverified history. The
`by_linecode` and `by_type` projections retain the candidate names, including
`kron_reduced`; missing/invalid matrices and a zero series matrix remain
`unknown`. Use `evidence_by_linecode` for observations, history status and
actual linecode-use context. A candidate name is a hypothesis, even when its
history status remains `unknown`.

`I.PROV.IMPEDANCE_TRANSFORM_KR` is an exploratory candidate. `I.PROV.SEQ_DERIVED`
carries a sequence/transposition interpretation, with physical symmetry as an
alternative.
The six sequence, decoupling, PN/MPN and Kron hints add structured interpretation
in Finding detail. `explain_finding(finding::Finding)` returns the catalog
fields plus `instance` and `interpretation`; the latter is `nothing` when no
interpretation was recorded. The string-code lookup and its CLI/MCP envelope
return the catalog entry only.

Interpretation lists (`possible_explanations`, `implications`, `alternatives`,
`suggested_checks`) are ordered arrays of `{"id", "text"}` records, and
`learn_more` holds documentation links. Linecodes marked as source (Thevenin)
equivalents keep their classification but carry
`finding_suppressed = "source_thevenin_equivalent"` instead of producing
provenance Findings. The feeder-length hints (`I.OPS.FEEDER_LONG`,
`I.OPS.FEEDER_SHORT`) also carry an interpretation.

Implications depend on the instance: balance signatures record retained
conductors and phase-block scope; feeder hints record the declared
impedance-source counts. Match the returned guidance IDs; two instances of one
code can carry different implication lists.

Three-wire matrices with negligible phase coupling use the per-phase
simplification hint and retain an unknown transformation candidate. Evidence
records `reason = "negligible_phase_coupling_origin_unresolved"`: a Schur
correction can cancel original mutuals, so this is no proof against Kron history.
`I.PROV.DECOUPLED_PHASES` also covers unequal self terms; `phase_self_uniform`
scopes the sequence implications.

The linecode-use counts and implication IDs are listed under
[Impedance hint evidence](#Impedance-hint-evidence); missing voltage or map
evidence does not select MV/HV-only guidance.
