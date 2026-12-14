# Finding-code reference

This page lists every Finding code that BMOPFTools raises, grouped by
family, with its severity, trigger, and rationale. Look a code up here when a
report shows it. Codes are stable identifiers: filter on `f.code`, never on
message text. The prefix gives the severity: `E.` error, `W.` warning, `I.`
info. [Severity](@ref finding-severity) below says what each level means and
how a code is assigned one.
To go from a Finding to the guide that resolves it, use the routes in
[Inspect & prepare](inspect_prepare.md).

For deterministic offline lookup, use `explain_finding(code)` or
`bin/bmopf explain-finding CODE --pretty`. The checked machine-readable export
is `generated/finding-registry.json`, generated from this page. A catalog
entry explains the stable code class; a Finding instance's component, message,
and detail describe one observation. Neither should be treated as an inferred
root cause or an automatically safe repair.

[`analyze`](@ref) consolidates its report: an `I.` or `W.` code raised on more
than `config["report"]["rollup_threshold"]` components (default 25) appears as
one roll-up Finding whose `detail["components"]` lists them, and
[`expand_findings`](@ref) restores the per-component Findings. `E.` codes are
never rolled up.

The `EXPORT.` family comes from explicit `to_dss` admission. The
`CONTRACT.` codes at the end come from the explicit source-versus-target
[scientific contracts](scientific_contracts.md), which must be invoked directly
with a source, a target, and a mapping. And a case imported through
[`from_dss`](@ref) carries findings this package
did not author: PowerIO's conversion diagnostics, kept under their own codes
(`EMIT.`, `READ.`, `PARSE.`, `LOWER.`, …, one namespace per pipeline stage) and
cataloged by [powerio](https://powerio.dev) rather than here. They report what
the OpenDSS import could not carry into BMOPF, not the quality of what arrived,
and the leading namespace is what tells them apart from the codes below. See
[Ingest warnings](conversion.md#ingest-warnings).

## [Severity](@id finding-severity)

A Finding's severity says what it means for the claim you are about to rely
on: that a case is well posed, that a result is feasible, or that a target
model preserves a source model. Severity does not stop a function by itself.
Where a function refuses to proceed on a Finding, its docstring says so; for
example, [`to_dss`](@ref) refuses an export that raises
`W.EXPORT.DSS_RATING_UNVERIFIED` unless `allow_unverified_ratings=true`.

| Severity | Meaning | What to do |
|---|---|---|
| `ERROR`, prefix `E.` | The case, result, or relation is wrong or undefined as stated, and the check that found it is certain rather than heuristic. | Do not rely on the affected claim until the cause is fixed. |
| `WARNING`, prefix `W.` | The Finding needs your judgment. A heuristic or threshold says something is likely wrong; or the package changed, dropped, or did not enforce something the input states; or a check that applies could not reach a conclusion. | Decide whether it stands, and record the decision ([Accept and track findings](howto_accept_findings.md)). |
| `INFO`, prefix `I.` | The Finding is true and expected: context, provenance, or a check that does not apply to this case. | Nothing, if the case is as you intended. |

A code is assigned its severity by these rules:

1. A certain failure of a validity check is an error. A heuristic or a
   threshold on its own raises at most a warning. A recomputed power balance
   that does not close (`E.SOL.POWER_BALANCE`) is an error; negative coil
   headroom on a nominal-demand screen (`W.PRE.XFMR_COIL_HEADROOM`) is a
   warning, because the screen is an estimate.
2. A check that applies but could not reach a conclusion raises at least a
   warning, so that a missing conclusion does not read as a passing one. A
   case outside a check's declared domain, where no conclusion is needed, is
   info. The coil-headroom screen raises `W.PRE.XFMR_COIL_UNASSESSED` when a
   transformer it covers lacks a valid rating, and
   `I.PRE.XFMR_COIL_UNASSESSED` for a transformer type it does not cover.
3. When the package changes, drops, ignores, or does not enforce part of the
   input, and this can change a result, the Finding is at least a warning.
   This rule wins over rule 4 for `W.SOL.VOLTAGE_FLOOR_ACTIVE`: a voltage held
   at the optional study floor `v_floor_pu` is a binding bound, but the floor
   is not part of the case, so the result depends on a choice outside it.
4. A bound that is binding or nearly binding at a solution is info, because
   binding constraints are expected at an optimum: `I.SOL.VOLT_ACTIVE`
   reports a voltage within 1 % of its limit, and `E.SOL.VOLT_VIOLATION` one
   beyond it.
5. When a condition matters more as the evidence grows, it gets a pair of
   codes with the same name and different prefixes, each with its own row and
   threshold. `W.DOM.LINE_IMPEDANCE_SPREAD` and `I.DOM.LINE_IMPEDANCE_SPREAD`
   are split by the impedance ratio; `E.PROV.FLOATING_NEUTRAL` and
   `W.PROV.FLOATING_NEUTRAL` by whether loads or generators use the neutral.
6. The severity is part of the code, so changing it renames the code, which
   is a breaking change under the [versioning policy](dev/versioning.md).

For a solved result, these rules make severity and the
[`profile_solution`](@ref) verdict agree in one direction: every Finding that
fails the verdict is an error, but a check that could not conclude raises a
warning and leaves the verdict `indeterminate` rather than failed. Decide on
the verdict, not on the absence of errors; see
[The verdict](@ref results-verification).

Diagnostics imported from PowerIO keep the severity PowerIO recorded, and
default to warning when the record has none. Their codes carry no `E.`, `W.`
or `I.` prefix.

## EXPORT — explicit conversion admission

These Findings are emitted by `to_dss`, including on refusal, rather than by
`analyze`. See [OpenDSS export](conversion.md#to-dss-export).

| Code | Sev | Trigger & rationale |
|---|---|---|
| `W.EXPORT.DSS_RATING_UNVERIFIED` | W | DSS re-import changes component/terminal correspondence or declared bounds/ratings, fails, or lies outside the static AC domain. Evidence reports `indeterminate`, changed source/target declarations when available, PowerIO version, unassessed dimensions and the upstream issue link. Default export refuses; explicit `allow_unverified_ratings=true` permits power-flow verification and retains the warning. It makes no OPF preservation claim. |

## COMP — completeness

| Code | Sev | Trigger & rationale |
|---|---|---|
| `E.COMP.MISSING_REQUIRED` | E | A component lacks a field the data model marks required (incl. the seven transformer required fields per subtype). The case cannot be instantiated as an OPF without it. |

## SCHEMA — unknown fields & metadata validation

| Code | Sev | Trigger & rationale |
|---|---|---|
| `I.SCHEMA.UNKNOWN_FIELDS` | I | Fields present that the data model does not define (underscore-prefixed extension keys are exempt). Cataloged rather than rejected: they are either converter passthrough or schema-evolution candidates — but a spec-conformant consumer will ignore them, so nothing essential should live there. |
| `E.SCHEMA.REQUIRED` | E | JSON Schema validation: a required field is missing at the reported path. |
| `E.SCHEMA.TYPE` | E | JSON Schema validation: a field has the wrong JSON type (e.g. string where a number is expected) at the reported path. |
| `E.SCHEMA.ENUM` | E | JSON Schema validation: a value is not among the allowed enumerated values. |
| `E.SCHEMA.RANGE` | E | JSON Schema validation: a numeric value violates a minimum/maximum (or exclusive-bound) range constraint. |
| `E.SCHEMA.OTHER` | E | JSON Schema validation: a schema violation not covered by the specific codes above (catch-all, carrying the raw reason and path). |
| `I.SCHEMA.VERSION_UNKNOWN` | I | The declared spec version has no bundled JSON Schema document, so structural schema validation was skipped for this case. |
| `W.SCHEMA.META_SCHEMA_URI` | W | `meta.$schema` is present but does not look like an `https://` URI. The field is intended to point to the versioned BMOPF JSON Schema document. |
| `W.SCHEMA.META_DATE_FORMAT` | W | `meta.created` or `meta.modified` is not a recognizable ISO 8601 datetime string (expected `YYYY-MM-DD` or `YYYY-MM-DDTHH:MM:SSZ`). |
| `I.SCHEMA.META_LICENSE_URI` | I | `meta.license` is a long string that does not look like a URI. Short SPDX identifiers (e.g. `CC-BY-4.0`) are fine; longer values should be a `https://` URI pointing to the license text. |
| `W.SCHEMA.META_ORCID_FORMAT` | W | An entry in `meta.authors` has an `orcid` field that does not match the standard ORCID format `XXXX-XXXX-XXXX-XXXX`. |
| `W.SCHEMA.META_SOURCE_URL` | W | A `url` field in `meta.sources` is present but does not look like an `https://` URI. |

## MIGRATE — input migration notes

These notes record deterministic compatibility transformations applied while
loading older BMOPF documents. They describe what changed; they do not certify
that the migrated model preserves every intended scientific meaning.

| Code | Sev | Trigger & rationale |
|---|---|---|
| `W.MIGRATE.XFMR_SERIES_FIELDS` | W | Legacy lumped transformer `r_series`/`x_series` fields were assigned to the wye winding and zeroed on the delta winding. The transformation follows the legacy convention but should be checked against the source model. |
| `W.MIGRATE.FIELD_RENAMES` | W | One or more legacy component fields were renamed to their current schema names, including voltage, winding-configuration, or IBR voltage-aggregation fields. |
| `W.MIGRATE.XFMR_EXTRAS_FOLD` | W | Transformer fields temporarily relocated under `extras.transformer` by schema 0.1.0 were folded back onto their transformer record. |
| `W.MIGRATE.NWINDING_NOMINAL_TAP` | W | An exact unit n-winding winding `tap_ratio`, with no competing tap bounds or control declaration, was normalized to the implicit nominal ratio. The original value and winding index remain in migration evidence; this does not enable non-unit taps or tap optimization. |
| `W.MIGRATE.TOP_LEVEL_EXTRAS_FOLD` | W | Component tables temporarily relocated under top-level `extras` by schema 0.1.0 were folded back onto the network record. |
| `W.MIGRATE.LOAD_MODEL_CASE` | W | Uppercase legacy/upstream load-model enum values were lowercased to the values used by this package and its bundled schema. |

## CONN — connectivity & topology

| Code | Sev | Trigger & rationale |
|---|---|---|
| `E.CONN.DISCONNECTED` | E | More than one connected component (over lines, closed switches, transformers, and DC links between converters that share a DC island). Buses without a path to a source have no defined operating point. |
| `E.CONN.SELF_LOOP` | E | A line, switch, or transformer has identical `bus_from` and `bus_to` — a zero-length branch that creates a degenerate KVL constraint and is almost always a wiring error. A transformer whose sides share a bus on disjoint terminal sets (each leg of a zig-zag unit) couples conductors of that bus and is not a self-loop; a shared terminal keeps it one. |
| `W.CONN.MESHED` | W | Physical branch count exceeds the spanning-forest count — cycles exist. Counted over *branch elements*, so electrically parallel lines are correctly detected as meshes. Structured detail separates simple cycles, parallel excess, and transformer-mediated cycles and gives bounded closing-branch witnesses. Not an error (the spec supports meshes) but radial-only methods will fail. Single-phase transformer units that join the same two buses on different secondary phase conductors are one bank (`transformer_banks` in the result) and count as one branch; units on different primary buses are one bank only when closed switches carry every primary conductor of each winding between them (a full disconnect); a partial tie leaves them separate and lists the pair in `undetermined_transformer_banks`; a unit across conductors the bank already spans is parallel and does close a cycle (`transformer_bank_groups` lists legs, parallel units and whether the grouping is ambiguous, independently of component ids). DC links between converters on one DC island are branches; cycles they close are counted as `dc_mediated_cycle_rank`, separately from `transformer_mediated_cycle_rank`, and a closing DC link is identified by its DC island. The verdict and the cycle evidence in the detail are computed from one branch inventory, whose scope is stated in `structure.whole_network.branch_scope`. Radiality is assessed over phase-carrying branches: a line or closed switch that maps only neutral- or earth-role terminals at both ends (for example, a neutral bond beside a service transformer) closes no phase-conductor cycle. Such cycles are counted in `neutral_only_cycle_rank` (result and detail) and do not raise this warning. |
| `W.CONN.DANGLING` | W | Degree-1 buses with no load, generator or shunt attached — dead ends that contribute variables and constraints but no physics; often conversion artifacts (e.g. switch far-ends). |

## GEO — declared coordinate frames

See the [spatial diagnostics guide](spatial_diagnostics.md) for illustrated
interpretation, and the [spatial reference](@ref spatial-candidate-codes) for the
separate `S.*` candidate / `R.*` review catalog.
Coincident buses, shared routes and zero transformer extent alone emit no Finding.

These checks require a network-level frame declaration: a geographic
longitude/latitude frame (WGS84, or an equivalent national datum such as
GDA2020, JGD2011, NAD83 or ETRS89) or a local Cartesian frame with length
units. An absent, projected or otherwise uninterpreted CRS leaves metric
comparisons unassessed; field names alone do not establish a frame and nothing
is reprojected. The structured detail records the measured values, threshold,
and CRS evidence. The distances and fractions in the table are the defaults of
[`[spatial]` keys](@ref spatial-thresholds).

| Code | Sev | Trigger & rationale |
|---|---|---|
| `W.GEO.WGS84_RANGE` | W | A finite bus coordinate is outside the longitude ±180° or latitude ±90° range despite an explicit geographic frame declaration. This suggests a coordinate or CRS metadata error. `in_range_if_axes_exchanged` records whether the values would be a valid position with longitude and latitude exchanged; the fields are never swapped for the reader. |
| `W.GEO.LINE_SHORTER_THAN_CHORD` | W | A line's physical length (`meta.physical_length_m`, or declared `length` when no physical/regularization metadata prevents that interpretation) is more than `max(5 m, 10% of chord)` shorter than the distance between its bus positions in the declared frame (geodesic for a geographic frame, Euclidean for a local Cartesian one). An explicitly regularized electrical length without physical length, or invalid explicit physical metadata, makes this check indeterminate. A length of exactly 1 on a line whose impedance is given as inline totals (the OpenDSS default placeholder) is not compared. Structured evidence preserves both lengths and the comparison basis; inspect coordinates, units, and length provenance. |
| `W.GEO.LINE_LONGER_THAN_CHORD` | W | A line's physical length exceeds `max(5 × chord, chord + 100 m)` and no valid route polyline of matching length accounts for it. Routing along streets and conductor sag make a line somewhat longer than its chord; several times longer points at a length unit, a duplicated bus position, or a missing route. The same OpenDSS placeholder length is not compared. |
| `W.GEO.LENGTH_SCALE_SUSPECT` | W | Across at least ten lines with a chord of 10 m or more, the median ratio of physical length (the same per-line comparison basis as the chord checks: `meta.physical_length_m` when declared, never a regularized electrical length or an inline-impedance placeholder) to bus-to-bus distance sits within 5 % of a known unit factor (kilometers, feet, kilofeet or miles stored as meters; coordinates in feet or kilometers declared as meters) and at least 60 % of the lines agree. One network-level Finding: a consistent factor is a unit, not a route. |
| `W.GEO.COORDINATE_OUTLIER` | W | One network-level Finding listing buses at the geographic origin (0, 0), a common "no position" placeholder, or farther from the median bus position than `max(100 km, 20 × the 90th-percentile distance)`. Needs at least five positioned buses for the extent rule. |
| `W.GEO.ROUTE_ENDPOINT_GAP` | W | A declared WGS84 route polyline's endpoints differ from the connected bus positions by more than `max(20 m, 10% of chord)`, with reversed route direction allowed. Inspect the bus reference, route provenance, and snapping assumptions. |

## VOLT — voltage levels

| Code | Sev | Trigger & rationale |
|---|---|---|
| `E.VOLT.LEVEL_MISMATCH` | E | BFS voltage propagation reaches a bus with two inconsistent nominal voltages (beyond 5 %). The network's transformer ratios and topology contradict each other. Lines and closed switches that map only neutral- or earth-role terminals at both ends (for example, a primary-to-secondary neutral bond beside a service transformer) carry no phase conductor and do not propagate a level. In a high-leg (four-wire) delta, a phase-to-phase power unit that shares a secondary bus with a center-tapped unit is not a second level, provided the nominal phasors of the two primary windings actually close the delta (third conductor at √3 times the leg level; primaries on the same phase, or a line-to-line beside a line-to-neutral primary, do not and are ordinary conflicts): the bus is reported at the center-tapped leg voltage and listed in `mixed_phase_to_neutral_buses`. |
| `E.VOLT.LINE_CROSSING` | E | A line (not a transformer) connects buses assigned to different voltage levels. Only transformers may cross levels; this is almost always a wiring error in the data. A neutral-only line (neutral- or earth-role terminals at both ends) carries no phase voltage and is not a crossing. |
| `W.VOLT.UNASSIGNED` | W | Buses unreachable from any voltage source during propagation — likely islanded; their nominal voltage is unknown. A bus whose terminals are all neutral/earth-role and which is reached only through neutral-only branches (for example, a grounding-electrode bus) has no phase level; it is listed in `neutral_only_buses` instead. A bus with phase terminals that is reached only through neutral-only branches still raises this warning, although connectivity counts it as connected: it has no phase supply. |
| `W.VOLT.XFMR_RATIO` | W | A transformer's `v_nom` turns ratio disagrees (>10 %) with the voltage ratio of the levels it actually connects — ratio and placement are inconsistent. The power unit of a high-leg delta bank is checked against the bank's line-to-line voltage (twice the leg voltage of the center-tapped unit; `basis = high_leg_line_to_line`): its secondary amplitude, from the traced primary phasor and its declared turns ratio, must be within 10 % (`secondary_amplitude_ratio`), so both a wrong rating and a weak source phase are reported. |

## DIV — diversity & symmetry

These Findings describe repetition and balance in declared parameters. Network
location, connection and other constraints determine whether any optimization
symmetry follows; repeated values alone do not establish degeneracy.

| Code | Sev | Trigger & rationale |
|---|---|---|
| `W.DIV.LOAD_SYMMETRIC` | W | Retained threshold: at least `diversity.min_components` (default 3) assessed loads and fewer distinct ordered P/Q tuples than `n_total ÷ 2`. `n_duplicates = n_total - n_distinct` counts excess repetitions, not one identical group. Detail includes group/member counts and bounded examples. Review unexpected allocation patterns; repetition does not prove duplicate customers, interchangeable injections or solver degeneracy. |
| `I.DIV.LOAD_CV_LOW` | I | Load `p_nom` coefficient of variation below `diversity.load_cv_min` (default 0.05) across at least `diversity.min_components` (default 3) loads — essentially uniform loading. |
| `I.DIV.LOAD_PF_DSS_DEFAULT` | I | Load power factor mean is within `diversity.load_pf_default_window` (default 0.01) of `provenance.dss_defaults.pf` (default 0.88) with CV below `diversity.load_pf_cv_max` (default 0.05) — strongly suggests reactive power was never explicitly set and the OpenDSS default PF was inherited throughout. Compare with `I.PROV.DSS_DEFAULT_PF`, which detects the exact 0.88 value per load; this finding detects the statistical signature across all loads. |
| `I.DIV.LOAD_IMBALANCE` | I | Active-power setpoint spread: a multi-phase load whose `p_nom` entries differ by more than `diversity.load_imbalance_frac` (default 20 %) of their mean magnitude, `(max − min) / mean(|p|)`. It describes the declared setpoints, not voltage or current unbalance (often intended; this is context, not criticism). The mean of magnitudes keeps the ratio defined when phases mix import and export; `detail` carries the spread in watts, the setpoints and `mixed_sign`. Assessed per load, including on a case with a single load. |
| `I.DIV.LOAD_PHASE_BALANCED` | I | Aggregate active load is balanced within `diversity.phase_balance_frac` (default 2 %) across the observed phase labels in a galvanic zone. Spatial loading, impedances, connections and grounding remain unassessed; this does not establish single-phase-equivalent applicability. |
| `I.DIV.LOAD_UNIFORM_MODEL` | I | Across at least `diversity.min_components` (default 3) loads, every load uses the *same* load model. When that model is `constant_power` (the default), no load exercises voltage dependence (ZIP/exponential) — the case does not test voltage-dependent load behavior. Observational coverage signal, not a defect. |
| `I.DIV.LOAD_UNIFORM_CONFIG` | I | Across at least `diversity.min_components` (default 3) loads, every load shares the *same* `configuration` (e.g. all WYE) — no connection diversity. Observational; uniform connection is common and often legitimate. |
| `I.DIV.LINE_SYMMETRIC` | I | At least `diversity.line_symmetric_share` (default 80 %) of the lines sharing a linecode have lengths within `diversity.line_length_rel_tol` (default ±10 %) of the median — electrically near-identical sections. |
| `I.DIV.BUS_UNIFORM_VMIN` | I | Every bus that has `v_min` has the *same* value — no spatial differentiation of the lower voltage envelope. Phase-to-ground bounds only; `vpn_*`/`vpp_*` bounds are not compared. |
| `I.DIV.BUS_UNIFORM_VMAX` | I | Same for `v_max`. |

## OPS — operational loading

| Code | Sev | Trigger & rationale |
|---|---|---|
| `W.OPS.IMPORT_DEPENDENT` | W | The case declares generators or IBRs, but their active capacity is below 5 % of total load — the dispatch problem is loss minimization at best. A passive feeder that declares no generator and no IBR at all imports by construction and is not warned; `results[:operational]["import_dependent"]` and `["passive_feeder"]` carry the fact either way. |
| `W.OPS.XFMR_OVERLOADED` | W | Estimated downstream apparent load exceeds 90 % of a transformer's rating at nominal setpoints **and** removing that transformer separates its from and to bus sets. A parallel path makes the load sum an upper bound and suppresses this warning; a neutral-only branch, such as a neutral bond beside the transformer, is not a parallel path. On an applicable radial component this is a nominal-demand/nameplate review screen; it does not establish that a winding cap exists or that a solved limit is violated. Inspect load/rating bases and subtype-specific limits (see [methodology](methodology.md)). |
| `W.OPS.LINE_UNCONSTRAINED` | W | Lines without any thermal limit (`i_max`/`s_max` on the line or its linecode) — the OPF will have no flow constraints there. Dropped from an `analyze` report when `W.PROV.I_MAX_ABSENT` names the same lines. |
| `W.OPS.XFMR_UNCONSTRAINED` | W | An `n_winding` winding has no finite supported `i_max` or `s_max` cap. Fields may be absent or explicitly unbounded (`Inf`); zero is a real restriction. Unlike two-winding subtypes, an n-winding `s_rating` is only a nameplate. **Why it matters:** no thermal cap is imposed on that winding, so a solution may rely on unavailable capacity. **Check:** review the declared states and add finite per-winding caps from the datasheet when appropriate. **Alternative:** unlimited loading may be intentional. Evidence retains field paths, absent/unbounded counts, and malformed/unsupported coverage; direct neutral-current caps remain unassessed. |
| `I.OPS.UNLOADED_PHASE` | I | A phase terminal is present on buses in a galvanic zone (connected via lines and closed switches; transformers and neutral-only branches are boundaries) but no load connects to it anywhere in that zone. Reported per zone and per terminal, for zones that carry at least one load (a load-free backbone or source stub has nothing to be unbalanced). Common in partial-phase feeders; worth reviewing before interpreting unbalance results. |
| `I.OPS.FEEDER_LONG` | I | The farthest bus is further by declared line length from the nearest supply boundary than the configured threshold. **Likely meaning:** a genuinely long rural/SWER feeder, meter values interpreted as kilometers upstream, or a duplicated km-to-m conversion. **Why it matters:** length errors scale per-length linecode impedances and can distort voltages and losses; inline absolute section matrices do not scale with length. **Check:** spot-check lengths against maps and inspect per-km/per-m impedance units separately. **Alternative:** an equivalent electrical length. `impedance_basis_counts` records the declared sources. `boundary_reach_m` is compared; legacy `reach_m` remains anchor extent. Missing/conflicting boundary or length evidence leaves the comparison unassessed; several boundaries need an explicit `multi_boundary` policy. This is not a voltage-drop calculation. |
| `I.OPS.FEEDER_SHORT` | I | The farthest bus is closer by declared line length to the nearest supply boundary than the configured threshold. **Likely meaning:** a stub/service drop, the OpenDSS default `length=1`, or kilometer values copied into meter fields. **Why it matters:** too-short lengths shrink per-length linecode impedances and may hide voltage drops and losses; inline absolute matrices stay unchanged. **Check:** inspect lengths and their impedance source. **Alternative:** a genuinely compact site. `impedance_basis_counts` records the sources. Several boundaries need an explicit `multi_boundary` policy; invalid, missing or regularized lengths leave the comparison unassessed. |

## PRE — infeasibility pre-flight

| Code | Sev | Trigger & rationale |
|---|---|---|
| `W.PRE.XFMR_COIL_HEADROOM` | W | A supported radial, single-source, single-phase-bank nominal-demand estimate exceeds one coil’s nameplate VA share. Signed nominal P/Q are summed by explicit terminal mapping, without losses or voltage/coupling effects. Negative headroom is a screening warning, not an infeasibility certificate. |
| `I.PRE.XFMR_COIL_UNASSESSED` | I | Nominal per-coil transformer headroom is not assessed because the transformer is outside the screen's declared domain (`status` `inapplicable`): for example a meshed or reverse-fed supply, an unsupported component or load model, or a tap decision. Structured status, reason and component context explain why no allocation was estimated. Transformers outside the screen's domain by subtype or bank count (`unsupported_transformer_subtype`, `requires_one_transformer_bank`) share one network-level Finding per reason that lists them in `detail["transformers"]` as `subtype` and `id` pairs. It has the roll-up shape, keyed by `subtype/id` because two subtypes can reuse an id, so [`expand_findings`](@ref) restores one Finding per transformer with its `subtype` in `detail`. Missing or invalid data raises `W.PRE.XFMR_COIL_UNASSESSED` instead. |
| `W.PRE.XFMR_COIL_UNASSESSED` | W | Nominal per-coil transformer headroom applies to this transformer but could not be estimated, because required data or a mapping is missing, non-finite, invalid or ambiguous (`status` `indeterminate`): for example the rating, fixed tap, terminal roles, source or branch map, or a load's nominal demand or voltage. Reported per transformer, with the structured status, reason and component context. No headroom conclusion is drawn; fix the named data to assess it. |
| `E.PRE.VBOUND_CONFLICT` | E | A bus voltage bound pair with lower > upper (checked elementwise for all four flavors: `v`, `vpn`, `vpp`, `vpos`). The feasible set is empty before the solver starts. |
| `E.PRE.PBOUND_CONFLICT` | E | Generator `p_min > p_max` — infeasible by construction. |
| `E.PRE.QBOUND_CONFLICT` | E | Generator `q_min > q_max` — same. |
| `I.PRE.NO_VOLT_BOUNDS` | I | Buses with no voltage-magnitude bound of any kind (`v_min`/`v_max`, `vpn_min`/`vpn_max`, `vpp_min`/`vpp_max` or `vpos_min`/`vpos_max`) — voltages are unconstrained there (spec semantics for absent optional bounds). This is a coverage screen: a `vpp_*` bound leaves the common-mode (neutral-shift) component free, and a `vpos_*` bound alone does not bound each phase magnitude under unbalance, but both still count as declared coverage. Unbalance and neutral-shift limits (`vneg_max`, `vzero_max`, `vuf_max`, `vn_max`) do not bound the phase voltage magnitude and do not count. |
| `W.PRE.SOURCE_VOLTAGE_OOB` | W | A voltage source setpoint (`v_magnitude`) falls outside the bus's declared `v_min`/`v_max`. The source pins that voltage as a hard equality in the OPF, so the bound is trivially violated before the solver starts — a guaranteed infeasibility. Common cause: `v_magnitude` set in kV while bounds are in V, or an augmented bound tighter than the actual supply voltage. |
| `W.PRE.SOURCE_BUS_GENERATOR` | W | A generator without `p_max`/`q_max` sits at a voltage-source bus. The voltage source is itself the network's current slack, so two unbounded current injections share one fixed-voltage bus — the dispatch split is degenerate (non-unique). Remove the generator and express its role as flow bounds/cost on the voltage source instead. |
| `I.PRE.SOURCE_BUS_GENERATOR` | I | A *bounded* generator sits at a voltage-source bus. Well-posed (the generator is bounded, the source takes the remainder), but if its bounds/cost are meant to limit or price grid import, set them on the voltage source (`p_min`/`p_max`/`q_min`/`q_max`/`cost`) instead. |
| `W.PRE.GENERATOR_Q_BOUND_MISSING` | W | A generator, at any bus, has a phase with no `s_max` entry and a missing `q_min`, `q_max` or both, so its reactive power has no explicit bound on that side of that phase in the OPF: a missing `q_min` or `q_max` adds no constraint on that side; it does not mean zero. Current (`i_max`) and voltage limits may still limit it implicitly (a single-phase coil with a 30 A current limit and a 250 V voltage limit has \|Q\| ≤ 7.5 kvar); the screen does not try to prove such an implicit bound, and without one the OPF treats the unit as having unlimited reactive capability, which makes objectives optimistic. `detail` holds `generator`, `bus`, `phases`, `missing_q_min`, `missing_q_max` (the phases missing each side), `at_source_bus`, `has_i_max`, `suggested_s_max` (or `nothing` when no safe value exists) and `suggested_fix`. **Fix:** declare `q_min`/`q_max` or `s_max`, or run [`bound_generator_reactive_power`](@ref) (opt-in pass 11 of [`fix_case`](@ref)), which sets `s_max[k] = hypot(max(\|p_min[k]\|, \|p_max[k]\|), max(\|q_min[k]\|, \|q_max[k]\|))`; the circle contains the finite points used to size it but can remove feasible dispatches on the open Q side or make the case infeasible, so review it; `augment_case` instead fills `q_min`/`q_max` from a power factor. At a voltage-source bus it can fire alongside `W.PRE.SOURCE_BUS_GENERATOR`, which reports a different problem (a degenerate dispatch split). |

## DOM — domain plausibility

| Code | Sev | Trigger & rationale |
|---|---|---|
| `E.DOM.VMIN_NEGATIVE` | E | A negative per-phase entry in `v_min` — magnitudes are nonnegative by definition. (`v_min` is a per-phase array, phase-to-ground.) |
| `E.DOM.VMAX_NONPOSITIVE` | E | A per-phase `v_max` entry ≤ 0 — forces zero voltage; almost certainly a unit/typo error. |
| `E.DOM.VNMAX_NEGATIVE` | E | Negative `vn_max` (the optional, maximum-only neutral-to-ground cap). |
| `E.DOM.NEGATIVE_VALUE` | E | Negative value in an inherently nonnegative field (length, diagonal resistance). |
| `W.DOM.LOAD_PF_LOW` | W | Load power factor below `domain_rules.pf_min` (default 0.70) — plausible but unusual for aggregated demand; often a P/Q unit mix-up. |
| `W.DOM.GEN_COST_NEGATIVE` | W | Negative generation cost — the optimizer will dispatch it to its bound; verify it is intended (e.g. must-run subsidy). |
| `W.DOM.GEN_COST_HIGH` | W | Cost above `domain_rules.cost_max_per_kwh` (default 10 per kWh) — outside the plausibility threshold; check units and whether an extreme scarcity/subsidy scenario is intentional. |
| `E.DOM.GEN_SMAX_NONPOSITIVE` | E | Generator `s_max` (optional per-phase apparent-power rating) has a non-positive entry — the apparent-power circle is empty, so no operating point exists. |
| `E.DOM.GEN_IMAX_NONPOSITIVE` | E | Generator `i_max` (optional per-phase current limit) has a non-positive entry — the current circle is empty, so no operating point exists. |
| `W.DOM.COST_PHASE_NONUNIFORM` | W | A dispatchable element (`generator` or `voltage_source`) has a per-phase `cost` vector whose entries differ across phases. Costs are normally a single \$/kWh price applied symmetrically; a non-uniform vector is more often a data-entry slip than an intended per-phase price signal. Scalar costs are uniform by definition and never flag. |
| `W.DOM.LC_ZERO_R` | W | Self-resistance below `domain_rules.r_series_min` (default 1e-9 Ω/m), or negative, on **any** linecode diagonal — a superconducting conductor, usually a placeholder. |
| `E.DOM.XFMR_VREF_INVALID` | E | A transformer has `v_nom_from ≤ 0` or `v_nom_to ≤ 0`. The turns ratio N = v\_ref\_from / v\_ref\_to is undefined or infinite; the OPF cannot be built. Usually caused by a missing field defaulting to zero or a unit error (kV entered as 0.0). |
| `W.DOM.XFMR_RATIO_OOB` | W | Direction-agnostic transformer step ratio `max(r, 1/r)` above `domain_rules.xfmr_ratio_max` (default 1000:1). Calibrated so standard distribution step-downs (e.g. 11 kV/433 V ≈ 25:1) do **not** flag. |
| `W.DOM.XFMR_REVERSED` | W | An isolating two-bus transformer (`single_phase`/`center_tap`/`wye_delta`/`delta_wye`) has `bus_to` strictly closer (in hops) to a voltage source than `bus_from` **and** no alternate path joins its endpoints when the transformer is removed (neutral-only branches are not alternate paths). On that graph bridge, `bus_from` should be the source-side terminal; inspect swapped `bus_*` and `v_nom_*` fields. Equal-distance, unreachable, and non-bridge cases are unassessed. Requires at least one `voltage_source`. |
| `W.DOM.XFMR_STEP_UP` | W | An isolating two-bus transformer boosts voltage *away* from the source: its upstream-side `v_nom` is strictly below its downstream-side `v_nom` (using source-distance BFS). The transformer must be a graph bridge; alternate paths make the direction ambiguous. Distribution step transformers normally step down toward the load; inspect swapped `v_nom_from`/`v_nom_to` or a genuine boost transformer. Regulators/autotransformers and `n_winding` are excluded. A transformer whose downstream side is modeled as a single-wire zone consistent with SWER (`I.PROV.SWER_ZONE`) is not flagged: SWER isolating transformers commonly step up, for example from 11 kV line-to-line to a 12.7 kV or 19.1 kV earth-return line. The evidence is the modeled topology, one phase conductor and no neutral on any branch; a metallic neutral omitted from the data leaves the same signature. Swapped `v_nom` values on such a unit are not detected by this check. |
| `I.DOM.XFMR_IDEAL` | I | The sum of the magnitudes of the declared leakage reactances of an isolating transformer is at or below `domain_rules.xfmr_z_min_ohm` (default 1e-6 Ω). The current–voltage equations retain all supplied resistances and reactances. Exactly zero series impedance gives ideal coupling. Core loss, excitation and grounding are separate. Inspect the winding data if a measured leakage was expected. |
| `W.DOM.XFMR_LOW_IMPEDANCE` | W | A two-winding transformer has a **tiny non-zero** series impedance — `|Z| < domain_rules.xfmr_z_min_pu` (default 0.1 %) on its winding-local rating bases, where real units are 1–15 %. Delta–wye `r_series`/`x_series` is wye-side (to-side) ohms, so its secondary base must be used. Almost always a small placeholder for zero carried over from an admittance-based tool (which forbids exact zero). In this IVR engine a tiny leakage ill-conditions the winding voltage-drop equation, whereas **exact zero is better conditioned** (collapses to `V_fr = N·V_to`). The transformer analogue of `W.DOM.LINE_LOW_IMPEDANCE`. Fix: set it to exactly zero (`FixRecipe(apply_snap_transformer_impedance = true)`) or to a realistic %Z. |
| `W.DOM.XFMR_X_NONINDUCTIVE` | W | A pairwise `x_sc` entry of an `n_winding` transformer is negative, or the sum of the supplied series reactance fields for a `single_phase`, `wye_delta` or `delta_wye` transformer is negative. For the latter check, the sum uses the supplied ohms on each side. Refer both sides to a common coil base before interpreting it as a measured short-circuit reactance. Center-tap realizability is checked by `W.DOM.XFMR_X_NOT_PSD`. |
| `W.DOM.XFMR_X_NOT_PSD` | W | The leakage reactance matrix has a materially negative eigenvalue, which violates nonnegative magnetic energy. For `n_winding` the matrix is `imag(ZB)` on winding 1. For `center_tap` the two eigenvalues on the LV coil base are `X_to` and `X_to + 2 X_from/N₀²`. A fitted star arm can be negative while the matrix remains positive semidefinite. |
| `W.DOM.ZERO_LIMIT` | W | An `i_max`/`s_max` entry exactly 0. Read literally this forces zero flow; in source tools 0 usually means "no limit" — classic semantic abuse. Drop the field instead. |
| `W.DOM.POWER_LIMIT_NEUTRAL` | W | A line/switch sets a **positive `s_max` on its neutral conductor**. A ground-referenced apparent-power limit is degenerate there: the neutral-to-ground voltage is ≈ 0, so `S = V∘I* ≈ 0` and the cap never binds even as the neutral current overheats the conductor. Rate the neutral with `i_max` (a current limit) instead. See [current vs. apparent-power limits](opf.md#Current-vs-apparent-power-limits). |
| `W.DOM.BUS_LIMIT_NOT_APPLICABLE` | W | A bus carries a voltage limit that has no meaning on that bus, so the OPF does not enforce it. Two cases. (1) A **sequence or unbalance limit** (`vpos_min`/`vpos_max`, `vneg_max`, `vzero_max`, `vuf_max`) on a bus without exactly three phases: symmetrical components are a change of coordinates for three phasors, and are not defined for one or two. (2) A **phase-to-neutral limit** (`vpn_min`/`vpn_max`) on a bus with no neutral terminal: there is no neutral to measure against. The limit is therefore absent from the optimization although it is present in the data, and a solution can violate what the limit was meant to express. This usually arises when one set of limits is applied uniformly to every bus of a feeder that has single-phase laterals or three-wire sections. Either remove the limit from that bus, or state the requirement in a form the bus supports, such as a phase-to-earth limit (`v_min`/`v_max`) or a phase-to-phase limit (`vpp_min`/`vpp_max`). |
| `W.DOM.ZERO_LENGTH` | W | A zero-length line — degenerate impedance; the spec's lossless switch object is the right model for such sections ([ref. 2](references.md#refs)). |
| `W.DOM.ANGLE_UNITS` | W | A source `v_angle` entry with magnitude > 2π — angles are radians in the data model; this is almost certainly degrees. |
| `W.DOM.SOURCE_V_NEAR_BOUND` | W | A voltage source's fixed `v_magnitude` sits within `domain_rules.source_v_margin_frac` (default 5 %) of the `v_max − v_min` band from either bound, on its own bus or a same-voltage-base neighbor (reachable via lines/switches; transformers are not crossed). The source pins that voltage as a hard equality, so little headroom remains and the OPF risks infeasibility. The stricter sibling `W.PRE.SOURCE_VOLTAGE_OOB` fires when the setpoint is already *outside* the bounds; this one warns before it crosses. |
| `W.DOM.SHUNT_ON_GROUNDED` | W | A `shunt` connects to a terminal whose voltage is pinned to 0 V — either declared in the bus's `perfectly_grounded_terminals` or the neutral of a voltage-source bus (pinned to system ground). The shunt then draws `I = G·V = 0` current and is completely inert. Usually a redundant element, or a sign that impedance grounding was intended where a hard V=0 ground was actually declared. |
| `I.DOM.NEGATIVE_LOAD` | I | Loads with negative `p_nom` — embedded generation hiding as negative load; skews adequacy statistics and dodges the generator model. See [object identity](semantic_modeling.md#object-identity). |
| `I.DOM.NEGATIVE_GENERATION` | I | A generator whose entire active range is `p_max ≤ 0` (only ever absorbs) — a consumer modeled as a generator (the mirror of `I.DOM.NEGATIVE_LOAD`); model it as a `load`. |
| `I.DOM.GEN_LIKELY_IBR` | I | A `generator` sits on an LV bus (below 1 kV per conductor). Distribution-connected DERs are overwhelmingly inverter-interfaced; the `ibr` object models them faithfully (capability curve, no inertia, current limit, volt-var/volt-watt) where a synchronous-`generator` object does not. |
| `W.DOM.LINE_LOW_IMPEDANCE` | W | A line whose absolute series impedance ‖Z‖_F (linecode ‖(R+jX)‖_F × length, or the inline total matrices directly) is below `domain_rules.z_line_min_ohm` (default 10⁻⁴ Ω). Near-zero impedance makes the KVL constraint nearly rank-deficient; model the section as a switch instead. |
| `W.DOM.LINE_IMPEDANCE_SPREAD` | W | The worst adjacent-line ``‖Z‖_F`` ratio (two lines sharing an interior bus, excluding voltage-source, transformer, and switch buses) exceeds `domain_rules.z_spread_warn` (default 10⁵). At this contrast the NLP Jacobian loses roughly 5 decimal digits of precision; consider per-unit scaling or network reformulation. |
| `I.DOM.LINE_IMPEDANCE_SPREAD` | I | Same as above but the ratio is between `domain_rules.z_spread_info` and `domain_rules.z_spread_warn` (defaults 10³ and 10⁵) — common at MV/LV boundaries and usually benign, but worth reviewing if solvers struggle to converge. The result dict key `max_adjacent_impedance_ratio` always carries the worst observed value. |
| `E.DOM.INV_P_BOUNDS` | E | IBR `p_min > p_max` — the active-power box is empty; infeasible by construction. |
| `E.DOM.INV_Q_BOUNDS` | E | IBR `q_min > q_max` — the reactive-power box is empty. |
| `E.DOM.INV_SMAX_NONPOSITIVE` | E | IBR `s_max` has a non-positive entry — the apparent-power circle is empty, so no operating point exists. |
| `E.DOM.IBR_IMAX_NONPOSITIVE` | E | IBR `i_max` (optional per-phase current limit) has a non-positive entry — the current circle is empty, so no operating point exists. |
| `W.DOM.INV_BOUND_EXCEEDS_SMAX` | W | An IBR P or Q box-bound magnitude exceeds `s_max` — that box bound can never bind because the apparent-power circle dominates; usually a units or sizing mistake. |
| `W.DOM.INV_PV_ABSORBS` | W | A `prime_mover=PV` IBR has `p_min < 0`, i.e. it is allowed to absorb real power — physically implausible for PV; usually a sign error. |
| `W.DOM.DROOP_BREAKPOINT_OUTSIDE_BAND` | W | Every breakpoint voltage of an IBR's Volt-var/Volt-watt droop lies on one side of the bus's `[v_min, v_max]` band — the band sits wholly in a saturated tail of the curve, so the control is effectively inert over the feasible range. Breakpoints beyond the band on both sides are the normal grid-code shape (the sloped segments still cross the band) and are not flagged. |
| `W.DOM.VOLT_VAR_EXCEEDS_CAPABILITY` | W | Somewhere in the declared voltage window of the magnitude it monitors, an IBR coil's Volt-var curve asks for reactive power that reactive power priority cannot deliver: the reactive box, the apparent-power or current limit, a minimum power factor, or the Volt-watt cap leave no admissible active power. The OPF keeps reactive power on the curve and has no rule that clips it, so it can only keep the voltage away from that range, a limit the device itself does not have; it may also make the case infeasible. Typical causes: active power pinned at the rating, a reactive box narrower than the curve, a minimum power factor at night, a current limit at low voltage. Evidence per affected coil: `limit`, `witness_V`, `excess` with `excess_unit` (var when the reactive power alone is out of reach, W when the active-power bounds cross), `window_V` and `window_declared`. When the bus declares no limit for the monitored voltage (`window_declared = false`, `window_V = nothing`), every voltage is assessed, over the span of the curves' breakpoints, and the message says so. Coils whose status cannot be decided (no window where a current limit needs one, a current limit on another quantity, Volt-var and Volt-watt on different voltages) are not reported. |

### Wire / geometry realizability and model-assumption validity

Physical-realizability and validity-domain checks for the `wire_data` /
`line_geometry` libraries. E-class conditions also hard-error in
`compile_linecode`; W-class assumption checks are additionally emitted as
compile-time warnings. The plausibility windows of the W- and I-class value checks (not the
Carson truncation guard k ≤ 0.25) are the defaults of
`[domain_rules.wire_geometry]` in the
[configuration reference](@ref config-reference). References: Carson (1926) BSTJ 5(4); Pollaczek (1926);
Deri, Tevan, Semlyen & Castanheira (1981); Saad, Gaba & Giroux (1996);
Kersting & Green (2011); Kersting, *Distribution System Modeling and
Analysis*; Jensen et al. (2001); Urquhart & Thomson (2015); IEC 60228 /
IEC 60287.

| Code | Sev | Trigger & rationale |
|---|---|---|
| `E.DOM.WIRE_GMR_EXCEEDS_RADIUS` | E | `gmr > radius` — physically impossible: GMR ≤ radius for any current distribution inside the conductor (= e^(−μᵣ/4)·radius = 0.7788·radius for a solid round conductor; lower for stranded/ACSR). |
| `E.DOM.WIRE_CABLE_LAYERS` | E | Cable layer radii do not nest: core ≥ insulation outer radius, `t_insulation ≥ d_insulation/2`, concentric-neutral strand circle inside the insulation, or `d_shield` outside `d_cable` / inside `d_insulation`. The construction is unbuildable. Also raised for a `t_insulation` that is not positive: the coaxial capacitance then divides by ln 1 and the susceptance is infinite. |
| `W.DOM.WIRE_GMR_RATIO` | W | `gmr/radius < 0.2` — real conductors span ~0.35 (ACSR 6/1, steel core carries little flux) to 0.826 (61-strand, Kersting tables); usually a units or transcription slip. |
| `W.DOM.WIRE_RAC_BELOW_RDC` | W | `r_ac < r_dc` — skin and proximity effects can only increase resistance at any f > 0. |
| `W.DOM.WIRE_IMPLIED_RESISTIVITY` | W | Implied resistivity ρ = r_dc·π·radius² outside [8·10⁻⁹, 3·10⁻⁷] Ω·m — the metallic range (annealed Cu 1.724·10⁻⁸ per IEC 60228 … steel ~1.4·10⁻⁷, widened for stranding/fill and temperature). **The unit-error catcher**: an Ω/km value entered in the Ω/m field lands three decades outside. |
| `W.DOM.WIRE_EPS_R_RANGE` | W | Insulation `eps_r` outside [1.5, 10] — XLPE 2.3, EPR ~3, PVC 3–8; IEC 60287-1-1. |
| `I.DOM.WIRE_CURRENT_DENSITY` | I | `i_max` implies a current density outside [0.5, 10] A/mm² — typical continuous ratings are 1–6 A/mm². |
| `E.DOM.GEOM_CONDUCTOR_OVERLAP` | E | Two constructions overlap (center distance < sum of outside radii) — physically impossible cross-section. For a cable the outside radius is that of the whole assembly (`d_cable`, else `d_shield`, else `d_insulation`), not of its core. Also raised when a bare conductor above ground touches or intersects the earth surface, `0 < y ≤ cap_radius` (`detail["with"] == "earth"`): its capacitance against the earth plane is then undefined. |
| `W.DOM.GEOM_CLEARANCE` | W | An overhead conductor sits below 4 m (under distribution statutory clearances) or above 100 m — usually a feet-as-meters slip. |
| `W.DOM.GEOM_EARTH_RESISTIVITY` | W | `earth_resistivity` outside [1, 10⁴] Ω·m — practical soils span ~10–1000 Ω·m. |
| `W.DOM.GEOM_CARSON_VALIDITY` | W | The Carson series parameter k = √(ωμ₀/ρ)·S exceeds 0.25 for some conductor pair. The truncated series used by `modified_carson`/`full_carson` is accurate only for k ≪ 1 — which holds at distribution spacings and 50/60 Hz (Kersting & Green 2011 report < 1 % error) but degrades for very wide spacings, low earth resistivity, or high frequency. Consider `earth_model = "deri"`. |
| `W.DOM.GEOM_BURIED_EARTH_MODEL` | W | Buried conductors combined with `full_carson` (evaluated at the surface — the rigorous buried theory is Pollaczek 1926 / Saad et al. 1996; negligible at power frequency since burial depth ≪ earth skin depth, but the approximation is made explicit), or with `deri` when burial depth exceeds 10 % of the complex-depth magnitude p = √(ρ/jωμ₀) (Deri et al. 1981 assume \|y\| ≪ \|p\|). |
| `W.DOM.GEOM_THIN_WIRE` | W | Two overhead conductors of a `line_geometry` are close for their size: ``(r_i + r_j)/d > 0.5`` with the electrostatic radius, and `capacitance_model` is `thin_wire` (the default). The thin-wire kernel puts each conductor's charge at its center; at this ratio its mutual capacitance is off by about 5 %, and for touching insulated cores (about 0.7 and above, as in aerial bundled cable) it gives a small positive mutual between diagonally opposite cores, which then also raises `I.PROV.B_OFFDIAG`. Set `capacitance_model = "charge_simulation"` on the geometry. |
| `W.DOM.WIRE_SKIN_FREQUENCY` | W | The geometry's frequency exceeds a wire's critical skin frequency ``f_\mathrm{crit} = \rho_c/(\pi r^2 \mu_0)`` — above it, constant `r_ac` and GMR-based internal inductance degrade (Jensen et al. 2001; Urquhart & Thomson 2015 quantify error growth with frequency). The guard that keeps this fundamental-frequency library honest. |
| `W.DOM.FREQUENCY_MISMATCH` | W | `meta.frequency` is set and some `line_geometry.frequency` or linecode `derivation.frequency` differs. Frequencies are **never rescaled** (no OpenDSS-style base-frequency scaling exists in BMOPF) — recompile or fix the data. |
| `W.DOM.MIXED_FREQUENCY` | W | No `meta.frequency`, but geometry/derivation frequencies within one network disagree — impedances computed at different frequencies must not share a network. |
| `W.DOM.LINE_IMPLIED_PER_LENGTH` | W | A line with inline ABSOLUTE matrices also carries a descriptive `length`, and Z_self/length falls outside the plausible distribution per-meter range [10⁻⁶, 10⁻²] Ω/m — likely per-meter data mislabeled as section totals (or vice versa). Inline line matrices are totals and are never scaled by length. |

## LOAD — load model validation & analysis

Emitted by [`domain_rules_check`](@ref) (coefficient plausibility, `DOM` pass)
and [`load_model_analysis`](@ref) (`load_models` pass).

### Validation (domain rules)

| Code | Sev | Trigger & rationale |
|---|---|---|
| `E.LOAD.VNOM_MISSING` | E | A voltage-dependent load (`model` ≠ `constant_power`) has no `v_nom` field. The reference voltage is required to evaluate any voltage-dependent power expression; the OPF cannot be constructed without it. |
| `E.LOAD.VNOM_ARITY` | E | `v_nom` is an array whose length is neither 1 nor the number of sub-loads. Each entry must broadcast to exactly one sub-load. |
| `E.LOAD.VNOM_NONPOSITIVE` | E | One or more `v_nom` entries are ≤ 0. Voltages are strictly positive; a non-positive value is unphysical and would produce division by zero in the OPF. |
| `E.LOAD.ZIP_ARITY` | E | A ZIP coefficient array (`alpha_z/i/p` or `beta_z/i/p`) has length that is neither 1 nor the number of sub-loads. |
| `E.LOAD.EXP_ARITY` | E | `gamma_p` or `gamma_q` has length that is neither 1 nor the number of sub-loads. |
| `W.LOAD.ZIP_SUM` | W | For a ZIP load, the active ($\alpha^Z + \alpha^I + \alpha^P$) or reactive ($\beta^Z + \beta^I + \beta^P$) coefficients do not sum to 1. At nominal voltage the load will not consume its nominal power; usually a data entry error. |
| `W.LOAD.GAMMA_NEGATIVE` | W | An exponential exponent $\gamma < 0$ — power increases as voltage falls. Physically possible for some device classes but extremely unusual in distribution-network demand models; almost always a sign error. |
| `W.LOAD.MODEL_MIXED` | W | A `zip` load carries `gamma_p`/`gamma_q` fields, or an `exponential` load carries ZIP coefficient fields. The extra fields are ignored; this finding flags the likely copy-paste error. |
| `W.LOAD.VNOM_MISMATCH` | W | A load's `v_nom` lies outside [`domain_rules.load_vnom_ratio_min`, `load_vnom_ratio_max`] (default [0.8, 1.25]) × the BFS-inferred bus nominal voltage. For WYE loads `v_nom` is compared against the inferred phase-to-neutral voltage; for DELTA loads against phase-to-neutral × √3 (line-to-line). A large deviation means the power setpoint and voltage sensitivity are referenced to the wrong operating point — a common OpenDSS conversion error where the load `kV` field is left at a default or is set to the wrong voltage level. |
| `I.LOAD.GAMMA_RANGE` | I | An exponential exponent $\gamma \notin [0, 2]$ — outside the range typical of distribution loads (motors ≈ 0.08, constant-impedance = 2). Still valid; flagged as context. |
| `I.LOAD.MODEL_FIELDS_IGNORED` | I | A `constant_power`, `constant_current`, or `constant_impedance` load carries ZIP or exponential coefficient fields. These fields are redundant for named degenerate models and will be ignored by the OPF. |

### Analysis (load model pass)

| Code | Sev | Trigger & rationale |
|---|---|---|
| `I.LOAD.EXP_ZIP_EQUIVALENT` | I | One or more `exponential` loads have all exponents in $\{0, 1, 2\}$. These can be represented losslessly as `zip` (or the named `constant_power`/`constant_current`/`constant_impedance` models), keeping the OPF quadratic. The `loads` detail key lists the affected load IDs. |
| `W.LOAD.NL_NO_VMIN` | W | One or more voltage-dependent loads sit on buses without any lower voltage magnitude bound (`v_min`, `vpn_min`, or `vpp_min`). The OPF load model then has no voltage floor (a linear current law for pure constant-impedance loads, a log-magnitude form otherwise), so no engineering limit keeps the load in the voltage range where its model is valid. For loads with $\gamma < 2$ or $\alpha^I/\alpha^Z \neq 0$ the power expression grows unboundedly as voltage falls; an explicit lower bound is strongly recommended. |

## RED — redundancy

| Code | Sev | Trigger & rationale |
|---|---|---|
| `W.RED.ZERO_LOADS` | W | Loads with `p_nom = q_nom = 0` — electrically inert objects that still create variables/constraints. |
| `W.RED.DUAL_THERMAL_LIMIT` | W | An element (line/switch/generator/IBR) declares **both** a current limit (`i_max`) and an apparent-power limit (`s_max`). Both are enforced natively. The pair is not *mathematically* redundant — because `|S|=|V||I|`, the binding row can switch across the feasible voltage range, so the two together impose a composite envelope no datasheet specifies. It is usually redundant in *engineering* terms, which is the useful reading: a device has one thermal limit, and two declared rows normally mean one was derived from the other. Resolve it by identifying the source of truth, not by proving dominance — **current** for lines/cables/switches and regulators (conductor heating is specified in amperes); **apparent power** for power-transformer nameplates. Drop the derived row, or deliberately convert `s_max`→`i_max` at a documented reference voltage in augmentation (`apply_power_to_current`). See [current vs. apparent-power limits](opf.md#Current-vs-apparent-power-limits). |
| `W.REDUND.ZERO_LOAD` | W | The structural-repair pass (`fix_case`) analogue of `W.RED.ZERO_LOADS`: a load with `p_nom = q_nom = 0` on all phases is flagged as electrically inert during the fix workflow. |
| `I.RED.LOAD_SPARSE_PHASES` | I | WYE loads where at least one phase has `p≈0` and `q≈0` while another is active. Each dead phase still generates a current variable and two bilinear constraints in the OPF; splitting into per-phase `SINGLE_PHASE` loads eliminates them. SINGLE_PHASE and DELTA loads are excluded (no clean per-phase equivalent). |
| `I.RED.LOAD_MERGEABLE` | I | Groups of loads on the same bus sharing the same `configuration` and `terminal_map` (`WYE`/`SINGLE_PHASE` keys are phase-order-insensitive; `DELTA` keys are normalized to the smallest cyclic rotation). Each group can be collapsed into one load with summed `p_nom`/`q_nom`. Loads with `time_series` references are excluded (merging profiles is non-trivial). |
| `I.RED.ZERO_SHUNTS` | I | Shunts whose every G/B matrix entry is zero — same. |
| `I.RED.MERGEABLE_LINES` | I | Chains of series lines whose interior buses have line-degree 2 and **no** other attachment (loads, generators, shunts, switches, transformers all counted as blockers). Merging removes superfluous buses that slow solvers ([ref. 2](references.md#refs)). |
| `I.RED.PARALLEL_LINES` | I | Parallel line records grouped by bus pair, with ordered terminal-map and normalized declaration classes, multiplicity, member/excess counts and bounded witnesses. Matching declarations are inspection candidates, not verified duplicate assets. No deletion or aggregation follows. `n_identical_group_excess` counts `sum(m-1)` only over wholly matching groups; whole-network cycle excess has a different scope. |
| `I.RED.UNUSED_LINECODES` | I | Linecodes never referenced by a line — a cable library shipped with the case; harmless, but distinguishes library data from network data. |
| `I.RED.DUPLICATE_LINECODES` | I | Groups of linecodes with identical `R/X_series_1_1` fingerprints (codes lacking impedance data are excluded — absence is not evidence of duplication). |
## PROV — provenance & conventions

The largest family; full derivations in the
[methodology notes](methodology.md).

| Code | Sev | Trigger & rationale |
|---|---|---|
| `W.PROV.POWERIO_UNCODED` | W | A PowerIO conversion diagnostic arrived without a stable code. BMOPFTools retained it under this explicit fallback rather than silently dropping it or inventing a conversion-stage identity. |

### Impedance matrix structure

| Code | Sev | Trigger & rationale |
|---|---|---|
| `E.PROV.NONRECIPROCAL` | E | An impedance/admittance block (linecode R/X/G/B, inline line R/X/G/B, or bus-shunt G/B) is not symmetric — reciprocity is violated; passive RLC networks cannot do that. Catches, e.g., delta-bank admittances built from the incidence matrix instead of `Y·(M∆)ᵀM∆`. Reported with `component_type = :line` for inline absolute line matrices. |
| `E.PROV.NONPASSIVE` | E | The R block has a negative eigenvalue — the line would generate power. PSD of R is invariant under Kron reduction (Schur complements of accretive matrices stay accretive), so this is always an error. Applies to linecodes and inline line matrices alike. |
| `W.PROV.X_NONINDUCTIVE` | W | Non-positive series self-reactance — series compensation does not exist inside linecodes; almost always a sign flip or X/B confusion. |
| `W.PROV.X_NOT_PSD` | W | The X block has a negative eigenvalue — the implied inductance matrix is not realizable (energy argument; also Kron-invariant via sectorial Schur closure). |
| `I.PROV.NEGATIVE_MUTUAL_R` | I | Negative off-diagonal resistance. Carson's earth-return term makes mutual R positive for geometry-derived matrices; a negative entry signals processed/fitted provenance. |
| `E.PROV.NEGATIVE_G` | E | A conductance block (line shunt or bus shunt) that is not PSD / has negative diagonals — an active element. |
| `W.PROV.B_SIGN` | W | A susceptance block that is not PSD or has negative diagonals — not a physical capacitance matrix. |
| `I.PROV.B_OFFDIAG` | I | Positive mutual susceptance with PSD intact — deviates from the Maxwell sign pattern. Exact electrostatics and its reductions (grounding, floating elimination, bundling, transposition) preserve the pattern, so this marks how the matrix was computed or entered: typically a thin-wire calculation for closely spaced cable cores (a positive mutual between diagonally opposite cores), sequence data with C₀ > C₁, or a sign-convention mix-up. The matrix remains passive. |
| `I.PROV.SHUNT_LIKELY_CAPACITOR` | I | A `shunt` is purely capacitive — no conductance (G ≈ 0) and a strictly positive diagonal susceptance (`B = ωC > 0`; a reactor would be negative). It looks like a fixed capacitor bank carried as a generic admittance. Consider modeling it as a first-class `capacitor` (nameplate `q_rated`/`v_nom`); the [fix recipe](@ref fix) can convert phase-to-ground banks automatically with `FixRecipe(apply_shunt_to_capacitor = true)`. See [object identity](semantic_modeling.md#object-identity). |
| `I.PROV.SHUNT_LIKELY_REACTOR` | I | A `shunt` is purely inductive — no conductance (G ≈ 0) and a strictly **negative** diagonal susceptance (`B = −1/ωL < 0`). It looks like a shunt reactor, a distinct asset from a capacitor or a generic shunt; keep its identity explicit and verify the sign convention. |
| `W.PROV.LINE_BRIDGES_VOLTAGE_LEVELS` | W | A `line`'s two endpoint buses are assigned different nominal voltage levels (ratio beyond 5 %). A line cannot change voltage level — this is a transformer elided into the per-unit line model (the textbook "the transformer vanishes in per-unit"), or a data error. Model it as a `transformer`. Neutral-only lines, such as neutral bonds across a transformer, are excluded. |
| `W.PROV.GEOMETRY_MISMATCH` | W | A linecode carrying a `line_geometry` back-reference no longer matches a re-derivation from that geometry (beyond 10⁻⁶ relative). The stored matrices are stale or hand-edited — recompile with `compile_linecode(net, id; force=true)` or drop the back-reference. The geometry analogue of the transformer Yprim cross-check. The comparison covers the series and shunt-susceptance matrices, the `i_max` ratings carried from `wire_data` (when every wire has one), and shunt conductance, which the derivation never produces; `detail["fields"]` names what differs. |
| `W.PROV.GEOMETRY_UNCOMPILABLE` | W | A linecode references a `line_geometry` that fails to compile (broken wire data, invalid earth model, missing frequency, …) — the provenance link cannot be verified. |

### Line model topology

Every line and linecode stores a two-sided nominal-π: a series impedance with a
shunt admittance half-block at the from-end (`G_from`/`B_from`) and the to-end
(`G_to`/`B_to`). Which blocks are populated, and whether the two ends are equal,
determines the **model topology**. The taxonomy makes the modeling assumption
auditable and flags the parameterizations that are suspicious in distribution
networks.

| Topology | Meaning | Expected in distribution? |
|---|---|---|
| **series** | No shunt on either end — pure series `Z`. | Yes — the default for LV / short-cable feeders, where line charging is negligible. |
| **symmetric π** | Shunt on both ends with `Y_from ≈ Y_to`. | Yes — the canonical nominal-π; a uniform reciprocal line splits its charging equally. Expected once charging matters (longer MV/HV overhead, underground cable). |
| **asymmetric π** | Shunt on both ends but `Y_from ≠ Y_to`. | **Suspicious** — a uniform line is symmetric; unequal halves usually mean a reduction artifact or data error. |
| **Γ (gamma)** | Shunt on exactly one end. | **Review** — a valid deliberate lumping of charging at one terminal, but it breaks the physical from/to symmetry. |

| Code | Sev | Trigger & rationale |
|---|---|---|
| `I.PROV.LINE_MODEL_UNIFORM` | I | Every line-model definition (linecode or inline line) uses a single topology — series-only, symmetric-π, etc. The network is internally consistent; the message states which model and whether it is the expected one. |
| `I.PROV.LINE_MODEL_MIXED` | I | The case study mixes topologies (e.g. some branches series-only, others π). Legitimate when short spurs are modeled as series and long trunks as π, but flagged so the mix can be reviewed for consistency — especially any asymmetric-π or Γ members. |
| `W.PROV.ASYMMETRIC_PI` | W | A line/linecode has shunts on both ends but the from-side and to-side admittances differ. A uniform reciprocal line splits its charging equally; unequal halves indicate a network-reduction artifact or a data error. |
| `I.PROV.GAMMA_SECTION` | I | A line/linecode carries shunt admittance on exactly one end (a Γ-section). Valid as a deliberate lumping of charging at one terminal, but it breaks the from/to symmetry of a physical line — confirm it is intended. |
| `I.PROV.SHUNT_CONDUCTANCE` | I | A line/linecode π-shunt carries non-zero conductance (`G_from`/`G_to`) — dielectric loss / leakage is modeled. Unusual in distribution, where the line shunt is normally purely capacitive; confirm it is not an X/B or units confusion. |

### [Parameterization provenance](@id Parameterisation-provenance)

| Code | Sev | Trigger & rationale |
|---|---|---|
| `I.PROV.SEQ_DERIVED` | I | Equal self and equal mutual entries in the inspected three-conductor phase block; implied Z₁/Z₀ are reported for that block. **Likely meaning:** sequence values (`r1,x1,r0,x0`), transposition or physical symmetry. A larger matrix can be materialized from sequence input (including OpenDSS `nphases=4`), or combine a sequence-built phase block with separately supplied neutral parameters. Conductor count alone does not select an origin. **Why it matters:** omitted phase-pair asymmetry can matter to a study, while retained neutral coupling can still create unbalance. **Check:** source parameters, conductor count, coupling and grounding. Converter-generated source equivalents are not flagged. |
| `I.PROV.DECOUPLED_PHASES` | I | Negligible mutual series coupling in the inspected phase block (relative coupling below 10⁻⁶), whether or not self entries are uniform. **Likely meaning:** independently supplied phase impedances. For nearly uniform self terms, Z₀ ≈ Z₁; unequal diagonal terms can still couple the sequence networks. **Check:** phase versus sequence coordinates, return paths and retained conductor coupling. **Alternatives:** negligible physical coupling or a prior reduction whose Schur correction cancels mutual entries. Diagonal structure alone does not exclude Kron history; the per-phase hint takes priority and the transformation candidate remains unknown. Converter-generated source equivalents are not flagged. |
| `I.PROV.LINE_SWITCH_LIKE` | I | A line has near-zero series impedance (below `provenance.switch_like.z_per_m` on every linecode diagonal, or `z_total` after length scaling) and may be better represented by the spec's lossless `switch` object. Not repeated in an `analyze` report for a line that also raises `W.DOM.LINE_LOW_IMPEDANCE`, which states the same fact more strongly. |

### Bound & limit completeness

| Code | Sev | Trigger & rationale |
|---|---|---|
| `E.PROV.INCONSISTENT_BOUNDS` | E | A bus has a voltage-bound pair with min > max — the feasible set is empty (the provenance-pass counterpart of the pre-flight `E.PRE.VBOUND_CONFLICT`). |
| `I.PROV.OVERLAPPING_VOLTAGE_BOUNDS` | I | A bus has several voltage-bound *types* active at once (e.g. both `v` and `vpn`) — overlapping envelopes; confirm they are meant to co-apply. |
| `W.PROV.REDUNDANT_VOLTAGE_BOUNDS` | W | A bus declares both phase-to-ground (`v_min`/`v_max`) and phase-to-neutral (`vpn_*`) bounds that encode the same limit — redundant duplication. |
| `W.PROV.INAPPLICABLE_VOLTAGE_BOUNDS` | W | A bus carries voltage bounds that cannot be enforced for its terminal structure and will be ignored by the OPF (e.g. a phase-to-neutral bound on a bus with no neutral). |
| `W.PROV.I_MAX_INCOMPLETE` | W | One or more lines have fewer `i_max` entries than conductors — the thermal limit is only partially specified; the unspecified conductors are left unconstrained. |
| `W.PROV.I_MAX_INCOMPLETE_SWITCH` | W | Same as above for switches. |
| `W.PROV.I_MAX_INCOMPLETE_XFMR` | W | Same for transformers (`i_max_from`/`i_max_to` shorter than the winding conductor count). |
| `W.PROV.I_MAX_ABSENT` | W | One or more lines have **no** `i_max` on their linecode (or no linecode) — the series current is left entirely unconstrained in the OPF, so no thermal limit is enforced on the branch at all (distinct from `I_MAX_INCOMPLETE`, which is a partial limit). The branch also gives no current scale to `OpfScaling(:zonal_ampacity)` (see `W.SCALE.ZONE_CURRENT_BASE_FALLBACK`), and its current has no box bound for a global lower bound. |
| `W.PROV.I_MAX_ABSENT_SWITCH` | W | Same for **closed** switches with no `i_max`, with the same consequences for zonal scaling and global bounds. Open switches are excluded — their current is fixed to zero regardless. |

### Zone phase topology

Emitted by the `:connectivity` pass after classifying each galvanic zone. Informational tags, not defects.

| Code | Sev | Trigger & rationale |
|---|---|---|
| `I.PROV.SPLIT_PHASE_ZONE` | I | A galvanic zone is fed by a `center_tap` transformer — a split-phase section (NA 120-0-120, AU 230-0-230 downstream of SWER). The two legs are anti-phase about the center-tap neutral; the OPF warm-start initializes them 180° apart accordingly. `detail["legs"]` are the center-tapped winding's outer terminals; `detail["high_leg"]` lists conductors landed by an identified high-leg power unit (the units in `results[:voltage_levels]["high_leg_units"]`), and `detail["other_phases"]` any further phase conductor in the zone, without a claim about its voltage. |
| `I.PROV.SWER_ZONE` | I | A galvanic zone has one phase conductor across all its buses, is transformer-isolated, and a branch witnesses the earth return: at least one line or closed switch carries that phase alone and none carries a neutral. That modeled topology is consistent with a Single-Wire-Earth-Return section; it does not establish the physical return path, because a metallic neutral left out of the data gives the same signature (`detail["evidence"]` is `modeled_single_wire_topology`). A two-wire (phase + metallic neutral) section, or a branchless service bus behind a single-phase transformer, is reported as a `single_phase` zone instead. Distinguished from a single-phase lateral, which shares its three-phase feeder's zone. |

### Voltage-source sequence & supply consistency

Classify each polyphase voltage source's stored `v_angle` and check it against the phase counts of the buses it galvanically supplies. Phase count and separation are fixed inside a galvanic zone — only a transformer (Scott-T, center-tap, delta-wye) changes them. Phase conductors and source phase angles are identified with the case's resolved terminal roles (`terminal_conventions`, or the naming convention when none is declared): neutral- and earth-role labels, such as a declared neutral `"4"`, are not phases.

| Code | Sev | Trigger & rationale |
|---|---|---|
| `W.PROV.SOURCE_ZERO_SEQUENCE` | W | A voltage source's per-phase angles are all equal (zero-sequence / co-phasal) — not a valid positive-sequence supply. A degenerate input that also predicts convergence failure (cf. PSCC-2026 Table VI); fix the angles and use positive-sequence initialization. |
| `W.PROV.SOURCE_NEGATIVE_SEQUENCE` | W | A source's rotation is reversed relative to its a→b→c phase labels — a likely phase-labeling error. Match voltage initialization to the intended rotation. |
| `W.PROV.SOURCE_INCOHERENT_ROTATION` | W | A source's per-phase separations are not a consistent ±120°, 90°, or 180° set — malformed angle data. (Valid positive-sequence 120°, split-phase 180°, and two-phase 90° supplies are *not* flagged.) |
| `W.PROV.PHASE_COUNT_EXCEEDS_SUPPLY` | W | A bus declares more phase conductors than its galvanic feed (voltage source or feeding-transformer secondary) supplies — e.g. a 3-phase bus downstream of a single-phase or split-phase (180°) source within one zone. Phase count cannot increase without a transformer. A bank of single-phase units supplies the union of its legs: three line-to-neutral units, or an open-delta pair on (a,b) and (b,c), supply three phases. |
| `W.PROV.PHASE_ARRANGEMENT_MISMATCH` | W | A zone contains a 3-phase bus and enough conductors, but its source's angle arrangement is zero/quadrature/anti-phase/incoherent rather than a 120° rotation — it cannot establish a rotating 3-phase field; a true 3-phase supply or a phase-converting transformer (e.g. Scott-T) is required. |

### Grounding & reduction conventions

| Code | Sev | Trigger & rationale |
|---|---|---|
| `I.PROV.KRON_LIKELY` | I | Raised only for the branch-carrying sections of a level that are not delta-fed. A section is delta-fed when every transformer winding landing a secondary in it is delta-connected (a `wye_delta` unit or a `DELTA` `n_winding` secondary) and it holds no voltage source; it is then three-wire by construction. The test is per electrically connected section, not per nominal voltage. An LV level has no neutral carried by represented branches. **Likely meaning:** prior neutral elimination, including Kron reduction, in a network that may physically be four-wire. **Why it matters:** the usual Kron model assumes zero neutral voltage at line endpoints and cannot predict actual neutral rise if that assumption is inappropriate. Dissipation can remain in the reduced impedance; separate neutral quantities need source blocks or a recovery map. **Check:** original conductor/grounding data and the quantities needed for the study. **Alternative:** a genuine three-wire network or another equivalent. |
| `I.PROV.KRON_REDUCIBLE` | I | A 4-wire network whose every neutral is perfectly grounded — Kron reduction would be exact, so the explicit neutrals are numerically redundant. |

### Impedance transformation type (3-wire LV only)

When a 3-wire LV network is detected, the structure of each linecode's R and X
blocks is compared against three known impedance-transformation signatures from
Geth, Heidari & Koirala (ACM e-Energy 2022, doi:[10.1145/3538637.3538844](https://doi.org/10.1145/3538637.3538844)):

| Code | Sev | Trigger & rationale |
|---|---|---|
| `I.PROV.IMPEDANCE_TRANSFORM_KR` | I | A finite three-wire matrix with phase coupling matches neither PN/MPN pattern: a weak matrix-only hint of Kron reduction. LV use without a represented neutral strengthens it; positively known MV/HV-only, delta-fed LV or unused cases receive context-specific guidance. Delta-fed is decided per electrically connected section: every transformer winding landing a secondary in it is delta-connected (a `wye_delta` unit or a `DELTA` `n_winding` secondary) and it holds no voltage source, so it is three-wire by construction. A section with neither a landing winding nor a source is unresolved and counted as unassessed. Missing or mixed voltage/map evidence remains unassessed and retains conditional neutral-related implications. Diagonal cases use the per-phase simplification hint with origin unresolved; Schur corrections can cancel original mutuals. **Why it matters:** a zero-neutral-voltage approximation cannot show actual neutral rise, while dissipation remains represented under the exact boundary relation. Separate attribution needs source blocks or a recovery map. **Check:** original conductors and grounding. **Alternatives:** native three-wire construction or other equivalents. Converter source equivalents are not flagged. |
| `I.PROV.IMPEDANCE_TRANSFORM_PN` | I | Uniform R with mutual/self near one half and varying X suggest a phase-to-neutral equivalent: neutral resistance may have been folded into phase impedances. **Why it matters:** the phase-to-neutral transformation is exact with no conductor-to-earth shunts, no device injection into earth and one grounding point per continuous neutral section. It also applies to unequal conductors; similar resistances explain the fingerprint, not accuracy. Multiple earth-return paths can break these assumptions, and grounding impedance alone does not determine error. Source data can support neutral recovery. **Check:** source four-wire impedances and earth-current assumptions. **Alternative:** another parameterization sharing the pattern. |
| `I.PROV.IMPEDANCE_TRANSFORM_MPN` | I | Uniform R and X with R mutual/self near one half suggest a modified phase-to-neutral equivalent with reactance symmetrization. **Why it matters:** review the PN assumptions about earth shunts, device earth injection and single-point grounding; grounding impedance alone does not determine error. Reactance symmetrization adds an approximation that removes phase-pair reactance asymmetry. **Check:** source impedances, geometry and the asymmetry needed for the study. **Alternative:** a symmetric physical or authored equivalent sharing the pattern. |
| `W.PROV.IMPLICIT_GROUNDING` | W | Neutral terminals are referenced by components but no branch carries a neutral conductor, and some referenced neutrals lack represented grounding. The intended return/grounding convention is indeterminate; no every-bus ground constraint or Kron history is inferred. |
| `E.PROV.FLOATING_NEUTRAL` | E | A neutral section (continuity graph over lines/closed switches) with no path to ground (perfect grounding, a grounding shunt, a source that references the neutral, or a transformer neutral impedance) **and** loads/generators using it — the zero-sequence path is undefined; 4-wire analysis is ill-posed. |
| `W.PROV.FLOATING_NEUTRAL` | W | Same, but unused — latent rather than active. |
| `I.PROV.WYE_NEUTRAL_UNGROUNDED` | I | A three-phase wye winding brings out its star-point neutral at a bus that has no local grounding (no perfect ground and no grounding impedance). The wye star point is the natural earthing point; its zero-sequence potential is then set only by what the neutral conductor reaches elsewhere. Single-phase transformers (phase-to-neutral / phase-to-phase) are exempt. |

### OpenDSS default fingerprints

Values matching documented OpenDSS defaults indicate the source `.dss`
files likely **omitted** the field (see [methodology](methodology.md) for
the table).

| Code | Sev | Trigger & rationale |
|---|---|---|
| `W.PROV.DSS_DEFAULT_Z` | W | Recovered Z₁/Z₀ match the default line constants `provenance.dss_defaults.line_z1_ohm_per_kft` / `line_z0_ohm_per_kft` (default r1=0.058, x1=0.1206, r0=0.1784, x0=0.4047 Ω/kft) — a fictitious 60 Hz overhead line in your data. |
| `W.PROV.DSS_DEFAULT_SOURCE_Z` | W | Source Thévenin Z₁ matches `provenance.dss_defaults.source_mvasc3` with `source_x1r1` (default MVAsc3=2000, X1R1=4) — the fault level was never specified; arguably the most consequential default of all. |
| `I.PROV.DSS_DEFAULT_AMPS` | I | `i_max` exactly `provenance.dss_defaults.normamps` (default 400 A, the OpenDSS `normamps` default; 600 A is excluded as a common genuine rating). |
| `I.PROV.DSS_DEFAULT_XFMR` | I | Transformer per-unit impedance equal to `provenance.dss_defaults.xhl_pu` / `rw_pu` (defaults: the OpenDSS `xhl = 7 %` and `%r = 0.2` per winding). |
| `I.PROV.DSS_DEFAULT_PF` | I | Loads at power factor exactly `provenance.dss_defaults.pf` (default 0.88, the OpenDSS default) — reactive demand defaulted. |
| `I.PROV.DSS_DEFAULT_KV` | I | Components sitting exactly at `provenance.dss_defaults.basekv_v` or `kv_v` (defaults 115 kV and 12.47 kV, the OpenDSS `basekv`/`kv` defaults). Both are also real North American system voltages, so the value alone is not reported: the Finding requires that the case records an OpenDSS import or that another OpenDSS default fingerprint in this table matched (`detail["corroboration"]` says which). Unreported matches stay in the result as `default_voltage_matches`. Expected on a genuine 12.47 kV feeder; a strong sign of an unset `kv` where that voltage is not used. |
| `I.PROV.DSS_DEFAULT_LENGTH` | I | A *minority* of lines (at most `provenance.dss_defaults.length_leak_share_max`, default 50 %) with length exactly 1.0 among varied lengths. (Universal 1.0 is detected as a deliberate length-normalized convention and reported in the convention statement instead.) |

### Control devices

| Code | Sev | Trigger & rationale |
|---|---|---|
| `W.PROV.REGULATOR_PATTERN` | W | A transformer that looks like a voltage-regulator/autotransformer encoding: either both windings on one bus (the explicit EPRI autotransformer form) or a near-1:1 wye unit with same-level endpoints / very low impedance / non-unity tap. `from_dss` does not convert either form into a regulator subtype (`single_phase_autotransformer`, `open_delta_regulator`), so a control device has been frozen into a fixed-tap branch. |

## SCALE — zone-local scaling

| Code | Sev | Trigger & rationale |
|---|---|---|
| `W.SCALE.ZONE_CURRENT_BASE_FALLBACK` | W | One or more low-voltage zones of two or more buses behind an isolating transformer have no `i_max` or `s_max` on any line or closed switch, so [`OpfScaling(:zonal_ampacity)`](numerical_workflows.md#Ampacity-based-zone-bases) takes their current base from the transformer rating or the default power base. `detail["zones"]` lists each zone with its bus share and fallback; single-bus zones are counted in `detail["n_single_bus_fallback_zones"]` and do not raise it. Raised by `analyze` whatever scaling the solve uses; it does not affect thermal limits. |

## INT — structural integrity

Motivated by the benchmark-pitfall catalog of ([ref. 2](references.md#refs)).

| Code | Sev | Trigger & rationale |
|---|---|---|
| `E.INT.UNKNOWN_BUS` | E | A component references a bus id that does not exist. Branch and transformer evidence identifies the endpoint or original winding index. |
| `E.INT.UNKNOWN_LINECODE` | E | A line references a linecode that does not exist (distinct from *unused* linecodes). |
| `E.INT.UNKNOWN_WIRE_DATA` | E | A `line_geometry` conductor references a `wire_data` id that does not exist. |
| `E.INT.UNKNOWN_LINE_GEOMETRY` | E | A linecode's `line_geometry` back-reference points at a geometry that does not exist. |
| `E.INT.LINE_IMPEDANCE_SOURCE` | E | A line has both a `linecode` reference and inline absolute `R_series_`/`X_series_` matrices (ambiguous), or neither (no impedance). A line carries **exactly one** impedance source; units are unambiguous by location — linecode matrices are Ω/m and scale with `length`, inline line matrices are section totals in Ω and never scale. |
| `E.INT.LINE_DIM_MISMATCH` | E | A line's `terminal_map_from`/`terminal_map_to` length does not equal its impedance matrix dimension (from the referenced linecode, the compiled geometry, or its inline matrices). Matrix row *k* is the impedance seen by terminal-map entry *k*, so the counts must match exactly: an *n*-conductor linecode/geometry belongs on an *n*-terminal line. This is an **error, not a warning** — some tools (e.g. OpenDSS) silently map/truncate to the shorter length, which drops conductors and their mutual coupling, or misaligns matrix rows with terminal roles (e.g. applying the phase-*c* row to a neutral terminal), and solves to a plausible-but-wrong answer. `solve_opf`/`solve_pf` likewise refuse rather than truncate. |
| `E.INT.UNKNOWN_TERMINAL` | E | An AC terminal-map entry or `perfectly_grounded_terminals` reference is not a terminal of its bus. Evidence identifies the field; branch/winding evidence also identifies endpoint, original winding index and invalid map positions. This includes typos and attempts to connect nodal elements directly to ground (forbidden by spec Table 10). |
| `E.INT.UNKNOWN_CONTROL_PROFILE` | E | An IBR references a `control_profile` id that does not exist in the network's `control_profile` table. |
| `E.INT.VOLTAGE_AGGREGATION_INVALID` | E | An IBR's `voltage_aggregation` is neither `PER_PHASE` nor `AVERAGE` — the engine cannot resolve which voltage the droop/limits reference. |
| `E.INT.CONSTANT_PF_INVALID` | E | A declared constant `power_factor.pf` is missing, nonnumeric, Boolean, nonfinite, zero or outside −1…1. Native model construction rejects it instead of silently dropping the control or failing in trigonometry. |
| `E.INT.MINIMUM_PF_INVALID` | E | A versioned package minimum-PF request has invalid values, unknown IBRs, ambiguous mappings, unsupported directions/scope or unsupported control combinations. Structured reason codes explain the rejected request; no constraint is silently omitted. |
| `E.INT.CONTROL_PROFILE_CONFLICT` | E | A `control_profile` declares both `power_factor` and a Volt-var/Volt-watt droop. These are mutually exclusive reactive-control modes; only one may be active. |
| `E.INT.VOLT_VAR_SHAPE` | E | A `volt_var` droop does not have exactly 4 breakpoints and 2 `q_limits` — the piecewise curve is malformed and cannot be stamped. |
| `E.INT.VOLT_VAR_BREAKPOINTS` | E | A `volt_var` droop's voltage breakpoints are not strictly increasing — the piecewise-linear curve is non-monotone and ill-defined. |
| `W.INT.VOLT_VAR_QLIMITS` | W | A `volt_var` droop's `q_limits` are not in the expected `[absorb ≤ 0, inject ≥ 0]` order — usually a sign or ordering slip, though the curve still builds. |
| `E.INT.VOLT_WATT_SHAPE` | E | A `volt_watt` droop does not have exactly 2 breakpoints and 2 `p_limits` — the curtailment curve is malformed and cannot be stamped. |
| `E.INT.VOLT_WATT_BREAKPOINTS` | E | A `volt_watt` droop's voltage breakpoints are not strictly increasing — the curtailment curve is non-monotone and ill-defined. |
| `W.INT.VOLT_WATT_PLIMITS` | W | A `volt_watt` droop's `p_limits` are not `[p_low, p_high]` with `0 ≤ p_low ≤ p_high ≤ 1` (fractions of the base). Reversed entries give a ceiling that rises with the voltage; the curve still builds. Evidence carries `p_low` and `p_high`. The Volt-var counterpart is `W.INT.VOLT_VAR_QLIMITS`. |
| `E.INT.VOLT_WATT_BASE_MISSING` | E | An IBR whose active `volt_watt` law selects a base the IBR does not declare: `s_max` for `p_ref = "S_MAX"` (the default, including an empty `s_max`), `p_max` for `"P_MAX"`, `p_avail` for `"P_AVAILABLE"`. The base is then zero in the builder and in `solution_check`, so the cap is `P ≤ 0` and the device cannot generate. One Finding per IBR; evidence carries `ibr`, `control_profile`, `p_ref` and `missing_field`. A curve the builder does not act on is not checked: a `THREE_LEG` device (no droop), a profile that also declares a power factor (`E.INT.CONTROL_PROFILE_CONFLICT`), or a curve with an unsupported shape or option (`E.INT.VOLT_WATT_SHAPE`, `E.INT.DROOP_UNSUPPORTED`). |
| `E.INT.VOLT_WATT_BASE_NEGATIVE` | E | An IBR whose active `volt_watt` law selects a base (`s_max`, `p_max` or `p_avail`, per `p_ref`) with a negative entry. The curve caps generation, `P ≤ base·f(U)` with `f` nonincreasing in the voltage; a negative base inverts it into a ceiling that rises with the voltage, so a charging-only device (for example a battery with `p_max < 0`) has no meaningful Volt-Watt curtailment. A zero base is accepted (the cap is `P ≤ 0` by intent). Same domain as `E.INT.VOLT_WATT_BASE_MISSING`; evidence carries `ibr`, `control_profile`, `p_ref`, `field`, `value` and the 1-based `negative_entries`. The minimum-power-factor support check applies the same nonnegativity rule. |
| `E.INT.DROOP_UNSUPPORTED` | E | A Volt-var/Volt-watt droop uses an option the engine does not implement: a `voltage_reference` outside the six `voltage_reference_type` values, a `q_unit`/`p_unit`/`q_ref`/`p_ref` outside the supported set, or the Volt-var active-power gates `p_min_for_q`/`p_min_for_q_max` (OpenDSS `%PminNoVars`/`%PminkvarMax`), which make reactive output depend on active power discontinuously. The OPF skips such a law and uses the reactive box. Evidence names the unsupported `fields` where applicable. |
| `E.INT.IBR_PRIORITY_UNSUPPORTED` | E | An IBR's `control_profile` declares `priority = "ACTIVE"`: at the rating it would keep active power and clip reactive power. Only reactive power priority is modeled (the reactive law keeps its Q and the rating reduces P, as AS/NZS 4777.2:2020 and IEEE 1547-2018 require), and the OPF refuses the case. Evidence: `priority_neutral_per_coil` says, per coil, whether no admissible active power conflicts with the Volt-var curve over the declared voltage window, the device's minimum-power-factor policy included (then both priorities give the same law; `equivalent_under_reactive`), or `nothing` when that cannot be decided. |
| `W.INT.DIM_MISMATCH` | W | An indexed field has an incompatible shape for its device topology: powers/capabilities/costs, current limits, load setpoints, source reference prefixes, or bus phase/pair bounds. Device evidence identifies roles, map positions, indexing domain, allowed lengths and observed shape; see [device parameter indexing](device_indexing.md). No universal conductor-count rule applies. The line-matrix case remains the stricter `E.INT.LINE_DIM_MISMATCH`. |
| `W.INT.DEVICE_INDEXING_UNASSESSED` | W | Device/bus indexing is indeterminate because roles or references are unresolved, the map is malformed, earth-conductor behavior is unsupported, or a phase-to-neutral bound lacks its reference. Evidence carries `status="indeterminate"` and a reason; no expected count is guessed. Declaration and reference defects retain their existing Finding owners. |
| `W.INT.IMAX_NO_NEUTRAL` | W | A star generator/IBR with ≥2 phases rates only its phase conductors (`i_max` length = phases); add a trailing entry for the neutral conductor, which can carry more current than the phases under unbalance compensation. |
| `W.INT.PADDED_MATRIX` | W | All-zero row/column pairs in linecode impedances — padded conductors demonstrably wreck NLP performance (22 → 590 Ipopt iterations in ([ref. 2](references.md#refs)) Table 3); shrink the matrix and use terminal maps. |
| `E.INT.NO_VOLTAGE_REFERENCE` | E | A galvanic island (transformer windings are separations) with no source, perfect grounding, grounding shunt, line shunt admittance to earth as the admittance builders stamp it (modeled line capacitance: an unearthed delta or IT island is referenced through it; one impedance source per line — inline totals, else the linecode scaled by length — and only the block over the mapped conductors, with omitted entries of a sparsely declared matrix read as zero, so a shunt entry the engine never stamps is not a reference), or transformer neutral impedance (`r/x_neutral_from`/`to` on a side that has a neutral terminal — impedance and resonant earthing), or a coil written against earth (`WYE` or one-terminal `SINGLE_PHASE` with no neutral in its map) whose power is given: a load coil with nonzero demand, or a generator coil with fixed, nonzero output — voltages there are defined only up to a shift (the IEEE-123 "bus 610" rank deficiency ([ref. 2](references.md#refs))). A shunt counts only if its admittance has nonzero row sums, so a pure delta capacitor bank correctly does not anchor an island. A second form (`detail["scope"] = "conductor_group"`; the first has `"island"`) is raised when the island has a reference that does not reach every conductor: a group of terminals joined to each other by lines, windings and devices, but to no earthed conductor, can shift together. An earth shunt on a separately carried neutral does not reference delta-connected phases that nothing connects to that neutral. |
| `E.INT.IDEAL_LOOP` | E | Ideal AC elements whose **current nothing determines**: closed switches, line conductors whose entire impedance row is exactly zero (no self and no mutual impedance), and ideal transformers (zero leakage impedance, fixed tap). An ideal conductor carries a current that no impedance sets, so only Kirchhoff's current law can fix it. That works as long as the ideal conductors form a tree. Two closed switches in parallel, or a ring of them, have no impedance to share current by: any circulating current can be added without changing a single voltage. The same holds, less obviously, for one ideal conductor between two terminals that can each supply any current, namely perfect grounds and source terminals. The usual instance is the **neutral pole of a four-wire switch between two buses whose neutrals are both perfectly grounded**: both ends are at earth potential, the earth is a second ideal path between them, and how the return current divides between the switch pole and the earth is decided by nothing in the model. For the optimizer each of these is a redundant voltage equality plus a free direction, and the current reported for the conductor (and any thermal limit checked on it) would be an artifact of the starting point. The OPF refuses to build such a case; this is the same rule as `E.INT.DC_IDEAL_LOOP` on the DC side. Remedies depend on the kind of loop, and the detail says which applies. A conductor between two **earthed** terminals is redundant, not wrong: it does nothing electrically, so leave it out of the element's terminal maps (a three-pole switch on a four-wire feeder with grounded neutrals). `fix_case` does this automatically and exactly (`removable_by_fix_case` in the detail), and no other quantity in the solution changes. For parallel elements or a ring, represent them as one or give one its real impedance; a small but physical impedance makes the split unique. An ideal conductor that does not close a loop is fine, and is the recommended way to model a negligible impedance. **Ideal transformers** follow the same logic with a turns ratio in it. A single ideal two-coil transformer feeding a load can have a unique current. Two units with the same ratio and polarity in parallel impose the same voltage relation twice and can share the current in any proportion. A switch bridging a unity-ratio unit with matching polarity has the same effect. Unequal ratios in parallel force the common coil voltages to zero, which conflicts with an energized source. An ideal **grounded-wye/delta transformer connected directly to a voltage source** requires the three prescribed wye phase-to-neutral voltages to sum to zero. Compatible voltages leave a circulating delta current free, with a return path through the wye neutral. Incompatible voltages make the equations infeasible. Finite impedance in that zero-sequence path removes this ambiguity. An ideal **delta–delta** `n_winding` unit is undetermined without any source: the coil voltages sum to zero around each delta, so its three voltage rows are dependent and the current circulating in the two deltas is free. The same holds for any two delta windings of an `n_winding` unit that are coupled without leakage between them, even when the unit as a whole has leakage; the builder tests every real zero-leakage mode of the short-circuit matrix. A `center_tap` unit contributes its exact relations too (both star arms zero, the LV arm zero, or a star whose arm admittances sum to zero), so such units in parallel are reported. Formally, every ideal element contributes one voltage row, and its unknown current enters Kirchhoff's current law with that same row's coefficients, so "the voltage rows are linearly independent" and "KCL determines every ideal current" are one condition; for conductors alone it is the tree rule above. The rule is **sufficient, not necessary**: an ideal conductor between two terminals whose voltages are both fixed is always reported, because its voltage relation only repeats data, even in the special case where exact power setpoints on a second voltage source would pin the current. Keep one voltage reference instead of two. The check reads the case as written, so an impedance replaced through a coefficient provider at build time is judged by the builder instead, as are ideal wye–delta, `center_tap` and `n_winding` transformers and regulators, whose winding wiring the builder holds. |
| `W.INT.WYE_WITHOUT_NEUTRAL` | W | A wye-configured load/generator whose terminal map holds no neutral-role terminal. This is decided from the device map with the helper the solver uses, so it describes what is solved: each coil is applied between its phase terminal and the 0 V reference (`detail["modeled_reference"]`). That is the intended model for an earth-referenced or neutral-reduced wye, as in many North American primary models. It is not the model of a wye whose star point is a terminal, which must be in the map, nor of a delta device; the three respond differently to unbalance, so confirm which was intended. `detail["bus_neutral_terminals"]` lists the neutral terminals the bus does have: empty on a three-wire bus, non-empty when the device omits a neutral that is there. The usual three-entry map on a four-wire bus also raises `W.SPEC.CONFIG_ARITY`, and a four-entry map that names another terminal in place of the bus neutral raises `E.SPEC.WYE_MISSING_NEUTRAL`. A map that names one of several neutral terminals on a bus is not flagged here; see `W.CONV.MULTIPLE_NEUTRALS`. |
| `W.INT.UNDETERMINED_WINDING_NODE` | W | Terminals that only transformer windings, shunts and capacitors reach (no line, switch, load, generator, IBR or source, and not perfectly grounded) admit a voltage pattern that changes no current in any of those elements, so nothing in the case fixes their voltage. The usual instance is the midpoints of a zig-zag winding (internal nodes such as `5`–`7`) with no magnetizing branch: shifting all midpoints together leaves every coil current unchanged, and a solver returns arbitrary midpoint voltages, different between SI and per unit. The test is exact for the passive elements: the summed primitive admittance over the group's terminals is checked for a null vector, with a relative singular-value floor of 1e-9. A group that contains an ideal (bordered) unit is not judged. `detail` lists `terminals`, `buses` and `transformers`. Give one unit a magnetizing branch (`no_load_shunt`, OpenDSS `%imag`/`%noloadloss`), or connect the terminals. |
| `W.INT.FLOATING_LOAD_TERMINAL` | W | A load or generator references a phase terminal that no branch (line, switch, or transformer winding) uses on the same bus. The voltage at that terminal is decoupled from the rest of the network — KCL is trivially satisfied there and the power balance constraint is degenerate. Common cause: a 3-phase load connected to a 2-wire section, or a terminal number typo. Terminals at voltage-source buses and neutral terminals are excluded (sources pin voltages; neutrals are often grounded implicitly). |
| `W.INT.UNUSED_BUS_TERMINAL` | W | A bus declares a terminal in `terminal_names` that is not referenced by any component at that bus (no branch end, load, generator, shunt, capacitor, IBR, or voltage source uses it) and is not perfectly grounded — a grounded terminal is pinned, not free. The terminal adds a free voltage variable with no KCL constraint — pure numeric overhead. Almost always a conversion artifact or a missing connection. Voltage-source buses are excluded (the source pins every declared terminal regardless). |
| `W.INT.LOW_IMPEDANCE_LINE` | W | Lines whose total series impedance is below `integrity.low_impedance_rel_median` (default 10⁻³) × the network median — they degrade conditioning; the spec's lossless switch object is the intended model ([ref. 2](references.md#refs)). |
| `I.INT.UNIFORM_GEN_COST` | I | Groups of generators with identical cost vectors — any dispatch split among them is optimal (degeneracy); diversify costs for benchmark use. |
| `E.INT.CONNECTION_SHAPE` | E | A branch/transformer component or winding is not an object, a winding list is not an array, a bus identifier is missing/non-string, or an endpoint map is not a nonempty string array. Raw traversal preserves the original winding index and never converts numeric winding fields. |
| `E.INT.SWITCH_DIM_MISMATCH` | E | Switch endpoint maps have unequal lengths. Each position denotes one through conductor; no truncation or inferred mapping is allowed. Evidence includes both endpoints. |

## CONV — terminal-role conventions

Checks on the case-wide `terminal_conventions` block that classifies terminal
labels into phase/neutral/earth roles (see
[Terminal-role conventions](conventions.md#Terminal-role-conventions)).

| Code | Sev | Trigger & rationale |
|---|---|---|
| `W.CONV.TERMINAL_ROLES_INFERRED` | W | The case declares no `terminal_conventions` block, so phase/neutral/earth roles were inferred from the naming convention (a terminal `n`/`N` is neutral, all others phase). Declare the block to make the classification explicit and self-documenting; it is written for you on the next [`write_bmopf`](@ref). |
| `W.CONV.PHASE_NAMED_AS_NEUTRAL` | W | `terminal_conventions` declares a label as a **phase**, but the label (`n`, `N` or `n_ref`) is one the naming convention reads as a neutral. The declaration is what the case means, and the parts of the toolchain that resolve roles from it treat the conductor as a phase: line angle windows, source-bus grounding, and device terminal maps. Bus-level voltage limits, some objective terms and the bus checks of the solution verifier still fall back to the name and may treat the conductor as the bus neutral, which changes which voltages are bounded and how. Until every consumer follows the declaration, the robust choice is to rename the conductor so that its name and its role agree. This is a warning about tool coverage, not about the case being wrong. |
| `E.CONV.ROLE_OVERLAP` | E | A terminal label appears in more than one of the `phase`/`neutral`/`earth` role lists. Each label must have a single role. |
| `W.CONV.TERMINAL_UNCLASSIFIED` | W | An existing AC bus terminal is in none of the declared role lists. Legacy consumers treat it as a phase; the Finding includes bus declarations and resolved component/winding/grounding usage paths together. The `usage` and `buses` evidence is capped at `[domain_rules] terminal_usage_witness_limit` rows (in path order), with `n_usage`, `n_buses` and truncation flags, unless `terminal_usage_ledger = true`. Unknown bus/terminal references retain their integrity owner and do not add a role warning. |
| `W.CONV.MULTIPLE_NEUTRALS` | W | A single bus carries more than one terminal classified as neutral — a bus is expected to have at most one neutral conductor. |
| `E.CONV.DECLARATION_INVALID` | E | An explicit `terminal_conventions` block is not an object, or a role list is not an array of strings. Role classification is indeterminate; invalid declarations are not replaced by inferred roles. Evidence identifies the declaration path and expected shape. |
| `E.CONV.BUS_ROLE_CONFLICT` | E | With explicit case-wide roles, a bus's in-memory `neutral_terminal` metadata is malformed, names a nonexistent bus terminal, or disagrees with those roles. Evidence identifies the metadata path, matching role declarations, and expected neutral labels. Validation leaves the metadata unchanged; role overlap keeps its separate owner. |
| `I.CONV.UNUSED_LABEL` | I | A role label is declared but unused anywhere in the inventoried AC bus terminals, component maps, grounding references, or neutral metadata. This is informational hygiene, distinct from an unwired spare bus conductor. The Finding is suppressed when supported usage cannot be completely inventoried. |

## TMAP — terminal-map conventions

Checks on how component `terminal_map`s reference bus terminals.

| Code | Sev | Trigger & rationale |
|---|---|---|
| `E.TMAP.PHASE_TO_NEUTRAL` | E | A nodal device has all-neutral/repeated-neutral misuse or a `DELTA`/`THREE_LEG` device includes neutral; a line/switch position connects phase to neutral, or a branch repeats an all-neutral endpoint. Position comparisons require equal-length, distinct, resolved phase/neutral maps; different phase labels are valid. Reversed single-phase pairs and role-resolved WYE/FOUR_LEG neutral permutations are accepted, as are symmetric metallic N-only lines and switches. |
| `E.TMAP.DEVICE_ROLES` | E | A supported nodal device includes an explicit earth conductor outside its model, or a FOUR_LEG IBR lacks its identified neutral return. Structured map/role evidence describes the unsupported connection; this does not introduce an earth-conductor model. |
| `I.TMAP.CROSS_PHASE_LINE` | I | A line or switch has different from/to terminal maps — the conductors are cross-connected between phases across the branch. Valid (e.g. an intentional phase swap) but flagged as context. |
| `I.TMAP.PERMUTED_ORDER` | I | A component's `terminal_map` is a permutation of the bus's nodal terminal order — non-canonical ordering; verify the swap is deliberate rather than a data-entry slip. |
| `E.TMAP.WINDING_ROLES` | E | A transformer winding map violates the represented subtype's phase/neutral or positional rule, or coupled winding coil counts differ. This does not impose line continuity across independent windings. Evidence identifies the rule, side/winding and resolved roles; see [coverage table](connection_maps.md). |
| `W.TMAP.CONNECTION_UNASSESSED` | W | Branch/winding role comparison is indeterminate because role declarations are malformed, roles are ambiguous/unclassified, bus neutrals are multiple, or earth conductors are outside this supported domain. References and structural errors retain their integrity owners. No role count is guessed. |

## SPEC — TF-spec conformance

Rules the JSON Schema cannot express.

| Code | Sev | Trigger & rationale |
|---|---|---|
| `W.SPEC.N_SOURCES` | W | Voltage-source count ≠ 1 (spec Eq. 17 requires exactly one). |
| `W.SPEC.BAD_CONFIG` | W | A configuration outside `SINGLE_PHASE`/`WYE`/`DELTA` for a load/generator/capacitor, or outside `SINGLE_PHASE`/`WYE` for native voltage-source references. |
| `W.SPEC.CONFIG_ARITY` | W | Terminal-map arity inconsistent with the configuration (SINGLE_PHASE = 2, WYE = 4, DELTA = 3). |
| `E.SPEC.DUPLICATE_TERMINAL` | E | A component's `terminal_map` (or `terminal_map_from`/`terminal_map_to` for lines/switches) contains the same terminal label more than once — a degenerate connection that collapses two distinct conductors onto one. |
| `I.SPEC.LOAD_PHASE_TO_PHASE` | I | A `SINGLE_PHASE` load/generator whose two terminals are both phase conductors (neither is the bus neutral) — a phase-to-phase (delta-connected) single-phase element. Valid per spec; flagged as context because the modeling is distinct from the more common phase-to-neutral case. |
| `E.SPEC.WYE_MISSING_NEUTRAL` | E | A `WYE` load/generator omits the identified neutral of its bus. The neutral may appear anywhere in the map; phase-indexed fields follow map order with neutral removed. |
| `E.SPEC.WYE_DUPLICATE_PHASE` | E | A `WYE` load/generator has duplicate phase terminals in the non-neutral slots. |
| `E.SPEC.DELTA_HAS_NEUTRAL` | E | A `DELTA` load/generator includes the bus neutral in its terminal map — delta elements must be phase-to-phase only. |
| `E.SPEC.DELTA_DUPLICATE_PHASE` | E | A `DELTA` load/generator has duplicate phase terminals. |
| `W.SPEC.CAP_QRATED_LENGTH` | W | A capacitor's `q_rated` length is inconsistent with its configuration (SINGLE_PHASE → 1, WYE → #phases, DELTA → #pairs). |
| `E.SPEC.CAP_VRATED` | E | A capacitor has non-positive `v_nom` — the susceptance `B = q_rated/v_nom²` is undefined. |
| `E.SPEC.CAP_NEGATIVE_Q` | E | A capacitor has negative `q_rated` entries. A capacitor bank has non-negative susceptance (`Q = B·V²`, `B ≥ 0`); a negative value is an inductor/reactor and must be modeled as a `shunt` with negative `B`, not a capacitor. |
| `W.SPEC.CAP_WYE_NO_NEUTRAL` | W | A `WYE` capacitor has no resolvable neutral terminal in its `terminal_map`. Each phase is stamped against the neutral, so without one the bank assembles an all-zero susceptance and is **silently ignored** by the OPF. Name the return terminal `n`, or use `SINGLE_PHASE`/`DELTA`. |
| `W.SPEC.XFMR_TMAP_ARITY` | W | Transformer map lengths differ from the subtype data-model arity, a winding list has fewer than two entries, or an n-winding WYE lacks explicit neutral / DELTA lacks two terminals. Native boundary arities may retain this warning. See [connection-map rules](connection_maps.md). |
| `W.SPEC.INV_TOPOLOGY` | W | An IBR `topology` outside the spec-allowed set (`FOUR_LEG`/`THREE_LEG`/`SINGLE_PHASE`). |
| `W.SPEC.INV_TMAP_ARITY` | W | An IBR's `terminal_map` length does not match the arity its `topology` requires. |
| `W.SPEC.INV_PRIME_MOVER` | W | An IBR `prime_mover` is outside the spec-allowed set (`PV`, `BATTERY`, `GENERIC`, `STATCOM`, `DSTATCOM`). |
| `W.SPEC.TERMINAL_TYPES` | W | The source file used non-string terminal identifiers; they were coerced at parse (aliases or verbatim — the finding says which). |
| `I.SPEC.MATRIX_TRIANGULAR` | I | Impedance matrices stored upper-triangular; the spec defines full row-first storage. Read fine; normalize before publishing. |

## SOL — solution profiling

Produced by [`profile_solution`](@ref) when checking an OPF result dict against
its network. See [`SolutionReport`](@ref) and [`render_solution`](@ref).

| Code | Sev | Trigger & rationale |
|---|---|---|
| `E.SOL.INFEASIBLE` | E | Solver reports `INFEASIBLE` with no primal candidate. A time limit or local failure without a candidate is reported separately, not as a proof of infeasibility. |
| `W.SOL.NO_CANDIDATE` | W | No primal candidate is available to profile. Termination alone does not establish network infeasibility; inspect result count and primal status. |
| `I.SOL.CONTROLLER_COMPLIANCE` | I | Separate exact Volt-watt cap compliance and declared modeled smooth-cap feasibility in SI, with output, caps, excesses, smoothing width/mode, and approximation error. Missing or unsupported modeled-curve evidence is indeterminate; exact-cap violations retain their original errors. This does not authenticate the supplied model evidence. |
| `I.SOL.VOLT_VAR_ACTIVE_CURTAILMENT` | I | An IBR coil under a Volt-var law gives up active power at the solution to deliver its reactive power: at the solved voltage and reactive power, the apparent-power or current limit (or a minimum power factor) leaves less active power than the available power and the Volt-watt cap would. This is reactive power priority at work. Evidence is the coil's `reactive_priority` record (`binding`, `p_given_up_W`, `p_autonomous_W`). |
| `I.SOL.IBR_BELOW_AUTONOMOUS` | I | An IBR coil under a Volt-var law produces less active power than its modeled law allows at the solved voltage and reactive power (`dispatch_gap_W > 0` in its `reactive_priority` record). The OPF writes the autonomous law `P = min(available, Volt-watt cap, rating room)` as the inequality `P ≤ min(…)`, so this is a dispatch decision that a device acting on its own would not make. A gap that only the smoothing of the Volt-watt corner explains is reported as `smoothing_gap_W` and does not raise this Finding. |
| `W.SOL.VOLT_VAR_PRIORITY_NOT_APPLIED` | W | An IBR coil under a Volt-var law produces more active power than a device under reactive power priority could at the solved voltage and reactive power (`dispatch_gap_W < 0`); the device would reduce its active power to `p_autonomous_modeled_W`. A power flow, which omits the rating, can return such a point. Evidence is the coil's `reactive_priority` record. |
| `W.SOL.INCOMPLETE_RESULT` | W | Declared result data are missing. The profile is indeterminate; omitted terms must not be interpreted as zero or as checks passed. Structured detail lists missing paths. |
| `E.SOL.PHASOR_INCONSISTENT` | E | Supplied vm differs from hypot(vr, vi) beyond max(0.2% of the computed magnitude, 1 μV). All voltage-dependent checks use the rectangular phasor, without mutating the supplied result. |
| `E.SOL.REFERENCE_VIOLATION` | E | Rectangular bus voltage disagrees with an explicit perfect ground or supported ideal WYE/SINGLE_PHASE source reference beyond max(0.2% of reference magnitude, 1 μV). This checks references, not full network equations. |
| `W.SOL.LIMIT_UNASSESSED` | W | A declared limit cannot be assessed: a sequence limit outside the complete three-phase domain, or a line limit with incomplete terminal maps, unsupported angle bounds, or undefined endpoint angle. Structured detail identifies the reason; profiling reports indeterminate coverage. |
| `W.SOL.VUF_UNDEFINED` | W | A declared voltage-unbalance ratio cannot be assessed because the positive-sequence magnitude is at most 1 μV. The bus-limit contract returns indeterminate rather than inventing a ratio. |
| `E.SOL.NAN_IN_RESULT` | E | One or more numeric fields in the result dict contain `NaN` or `Inf`. Indicates a solver failure or extraction bug even when the termination status appears feasible. |
| `E.SOL.VOLT_VIOLATION` | E | A bus terminal voltage magnitude (vm, vpn, vpp, sequence component, or vuf ratio) lies outside its declared bound. |
| `I.SOL.VOLT_ACTIVE` | I | A voltage magnitude is within 1 % of its bound — the constraint is near-active (binding at the tolerance level). |
| `E.SOL.ANGLE_VIOLATION` | E | A line conductor's signed `theta_from - theta_to` angle lies outside its declared window, or a bus phase pair's *centered* angle difference `θⱼ − θₖ − (va_nom[j] − va_nom[k])` lies outside the bus's `va_diff_min`/`va_diff_max`. Recomputed from the primal solution via `atan2` per terminal, independent of the constraint's own bilinear expression. |
| `I.SOL.ANGLE_ACTIVE` | I | A signed line angle or centered bus phase-pair angle difference is near a `va_diff` bound (near-active). |
| `E.SOL.THERMAL_VIOLATION` | E | A thermal/loading limit is exceeded in the solved result: a **line** conductor current at either endpoint (including pi-shunts), or a **switch** conductor current, over `i_max` or its ground-referenced apparent power `\|S\|=v·cm` over `s_max` (element or linecode); a **transformer** per-winding current over `i_max_from`/`i_max_to`; or a **transformer** winding coil apparent power `\|S\|` over its nameplate cap (`s_max`, the per-winding share of `s_rating`; recorded in the result so no coil-voltage reconstruction is needed). |
| `I.SOL.THERMAL_ACTIVE` | I | The same current or apparent-power quantity is within 1 % of its limit — the thermal limit is near-active. |
| `E.SOL.GEN_VIOLATION` | E | A generator's solved operating point (per terminal) violates a declared limit: `pg`/`qg` outside `p_min`/`p_max`/`q_min`/`q_max`, the optional `s_max` apparent-power circle, or the optional `i_max` current-magnitude circle. Apparent-power checks use `max(1e-6 × abs(s_max), 1e-6 VA)` tolerance, recorded with the excess in structured evidence. |
| `I.SOL.GEN_ACTIVE` | I | Generator dispatch is within 1 % of a bound — the bound is near-active. |
| `E.SOL.IBR_VIOLATION` | E | An IBR's solved operating point (per phase) violates a declared limit: `pg` outside `p_min`/`p_max`, the `s_max` apparent-power circle, or the optional `i_max` current-magnitude circle. Apparent-power checks use `max(1e-6 × abs(s_max), 1e-6 VA)` tolerance, recorded with the excess in structured evidence. |
| `I.SOL.IBR_ACTIVE` | I | An IBR dispatch is within 1 % of a P bound — the bound is near-active. |
| `E.SOL.IBR_Q_VIOLATION` | E | An IBR's supplied `qg` violates a declared `q_min` or `q_max`, including under constant-PF or supported Volt-var control. Bounds index the modeled phase or pair according to topology. Evidence records the output index, terminal, topology, value and bounds in var. Uses the existing power-bound tolerance (1 var absolute floor). |
| `I.SOL.IBR_Q_ACTIVE` | I | An IBR's supplied `qg` is within 1 % of a declared reactive-power bound without violating it at the power-bound tolerance. Evidence records output identity, value and bounds in var. |
| `E.SOL.IBR_MINIMUM_PF` | E | Supplied per-coil P/Q violates the declared generation minimum-PF envelope, including negative P or reactive-only operation at P=0. Uses dispatched P, a bounded-coefficient residual and an explicit VA tolerance; does not authenticate the solver or case provenance. |
| `I.SOL.IBR_MINIMUM_PF_UNASSESSED` | I | Minimum-PF compliance is not assessed because there is no candidate solution to assess (`unassessed_reason` `no_candidate`). |
| `W.SOL.IBR_MINIMUM_PF_UNASSESSED` | W | Minimum-PF compliance applies but cannot be assessed, because the IBR's dispatch is absent or non-finite (`missing_or_nonfinite_dispatch`) or the policy is invalid (`invalid_policy`). Missing data are never treated as zero or a passing check. |
| `E.SOL.IBR_PF_DEVIATION` | E | A constant-power-factor IBR's solved operating point deviates from its commanded PF beyond tolerance — the PF-coupling constraint residual is non-trivial. |
| `E.SOL.LOAD_RESIDUAL` | E | For a `constant_power` load, solved `pd`/`qd` differs from `p_nom`/`q_nom` by more than 1 W / 1 var — the bilinear constant-power constraint has a non-trivial residual; the solver may not have converged tightly. Not emitted for voltage-dependent models (where `pd ≠ p_nom` is expected). |
| `E.SOL.LOAD_MODEL_RESIDUAL` | E | For a voltage-dependent load, the realized `pd`/`qd` is inconsistent with what the load model predicts at the solved terminal voltage by more than 1 W / 1 var. Indicates the load model constraint was not satisfied — a solver convergence or result extraction issue. |
| `I.SOL.LOAD_VD_SUMMARY` | I | Aggregate realized vs nominal P/Q across all voltage-dependent sub-loads. Quantifies the total demand shift due to voltage sensitivity at the solved operating point. |
| `E.SOL.POWER_BALANCE` | E | Network-wide active power balance error (generation minus load minus losses) exceeds the tolerance the larger of `power_balance_rtol` times the total load and `power_balance_abs` (by default 1 % of total load or 1 W) — a significant mismatch that may indicate a lossy model, a missing component, or a result extraction issue. |
| `E.SOL.DC_OHM_RESIDUAL` | E | Post-solve: on a `dc_branch` conductor the reported voltage drop does not equal r·i for the case resistance and the reported current. Ohm's law is the one equation a DC conductor must satisfy, and it ties together three numbers the result reports separately (two terminal voltages and a current). When they disagree the result is not a solution of this case: it may come from a different resistance, a different unit base, or a hand-edited file. The check matters beyond the branch itself, because the DC loss used in the network power balance is r·i²; a drop reported across a zero-resistance conductor dissipates nothing, whatever v·i suggests. Counted as a failed check. |
| `E.SOL.DC_LOSS_SHARE_MISMATCH` | E | Post-solve: the result's `losses.p_loss_dc` differs from the DC-branch loss recomputed as Σ r·i² from the case resistances and the reported branch currents. The reported share is a summary; the recomputed value is the evidence. The validator uses its own value when it closes the AC power balance, so a result cannot improve its balance by declaring a DC loss, least of all on a case with no DC branch. A mismatch means the summary and the detailed quantities in the same result do not describe the same solution. Counted as a failed check. |
| `I.SOL.BINDING_SUMMARY` | I | Summary count of violated and near-active bounds across all categories (voltage, thermal, generator). Always emitted for feasible solutions. |
| `I.SOL.LOSS_FRACTION` | I | Line losses exceed `solution.loss_fraction_max` (default 20 %) of total load — unusually high; may indicate a high-impedance feeder, a model issue, or an extreme operating point. |
| `E.SOL.NEG_LOSS` | E | A line or transformer dissipates **negative active power** (`p_loss < 0`) beyond numerical noise — non-physical for a passive branch, which cannot generate active power. Tolerance is throughput-relative (`p_loss < −max(1 W, 1e-4·\|S_through\|)`). Signals a non-converged / ill-conditioned solution, a sign error, or a negative-resistance input. Reactive loss is excluded, as line charging / capacitive shunts make `q_loss` legitimately negative. |
| `I.SOL.NEUTRAL_SHIFT` | I | Maximum neutral terminal voltage magnitude across all buses, with the bus identifier. Non-zero neutral shift indicates load unbalance or grounding impedance. |
| `W.SOL.INIT_LEVEL_MISMATCH` | W | One or more terminals have `vm_init / vm_solved` outside [1/`solution.init_ratio_max`, `solution.init_ratio_max`] (default [0.1, 10]) — the initialization used the wrong voltage level (e.g. source voltage applied to an LV bus via flat warm-start). Solver may still converge but local-minimum risk is elevated. Only emitted when `result["initialisation"]` is present. |
| `W.SOL.INIT_LARGE_ERROR` | W | One or more phase terminals have an initialization error exceeding `solution.init_rel_error_max` (default 20 %) of the solved voltage magnitude — the start point was a poor approximation of the solution. |
| `I.SOL.INIT_NEUTRAL_NONZERO` | I | One or more neutral terminals were initialized with non-zero voltage. Neutral start values should be zero; non-zero values indicate an initialization inconsistency. |
| `W.SOL.VOLTAGE_FLOOR_ACTIVE` | W | The caller passed the optional study floor `v_floor_pu` to `solve_pf` or `solve_feasibility_opf` (off by default), and a floored voltage magnitude lies within [−0.2 %, +0.1 %] of it: a phase-to-phase magnitude on a multi-phase bus, or the phase-to-neutral (phase-to-earth without a neutral) magnitude on a single-phase bus, of a bus that declares no lower voltage bound (`result["voltage_floor"]`). The floor is a study assumption that changes the feasible set; its base is a coordinate scale, not an operating limit. For a feasibility OPF the reported residual current then measures infeasibility within the floored window, not the distance to the nearest power flow; for a power flow the state is a solution only within that window. Evidence lists the floored magnitudes (kind and terminals) with value, floor and shortfall in volts, the floor in per unit, its recorded definition, its effective value on a three-phase wye bus (`v_floor_pu/√3` of the line-to-line nominal, about 0.29 pu at 0.5), the tolerances, and `measures`/`not_measured` fields. Solve without the floor, with a lower one, or declare the intended `v_min`. |
| `E.SOL.VOLTAGE_FLOOR_VIOLATION` | E | A floored voltage magnitude is more than 0.2 % below the study floor recorded in `result["voltage_floor"]` (the same relative acceptance as for declared voltage bounds). The result does not satisfy the problem it claims to solve, so the assessed checks fail (`verification_status = "failed"`, `feasible = false`). Evidence lists the violating magnitudes with value, floor and shortfall in volts, plus the floor's definition and tolerances. |
| `W.SOL.OBJECTIVE_NEGLIGIBLE` | W | The objective's largest start gradient entry divided by `objective_scale` (both from `result["opt_profile"]`) is below 1e-2: the objective is too small, in the units the solver saw, to be optimized reliably at an interior-point solver's absolute tolerances, so the solver can stop at a feasible point that is not optimal and report success. Raised when a fixed `objective_scale` is too large for the objective; `objective_scale=:auto` makes the ratio 1. Not assessed without a scaling record (`objective_scale=:off`, a third-party result) or when the start gradient is zero. Evidence records the gradient, the scale, their ratio and the threshold. |
| `W.SOL.COMPLEMENTARITY_WEAK` | W | Exact droop encoding (`droop_encoding = :complementarity`): the solver certified the returned point only weakly stationary (`result["complementarity"]["solver_certificate"]["certificate"] == "W"`). Every multiplier has the wrong sign on some biactive hinge pair, so a change of which side of a pair is zero may still lower the objective. The point satisfies the laws; whether it is a local minimum is open. Assessed feasibility checks are unaffected. |
| `W.SOL.COMPLEMENTARITY_UNCERTIFIED` | W | Exact droop encoding: stationarity of the returned point is unassessed, because the solver reported no complementarity certificate (a solver without one, or no completed solve) or a certificate that is `none` (not a stationary point of the model), `not_searched` (multiplier set too large to search) or `absent` (model not evaluable there). Evidence records the solver, certificate and reason. Assessed feasibility checks are unaffected. |
| `I.SOL.COMPLEMENTARITY_BIACTIVE` | I | Exact droop encoding: one or more hinge pairs have both sides within `biactive_tolerance` (1e-6 in the dimensionless knot scale, 0.24 mV at a 240 V knot) at the returned point: a monitored voltage sits on a curve knot. The multipliers are then not unique, so [`opf_physical_duals`](@ref) and [`opf_marginal_prices`](@ref) are refused (`inapplicable`). Evidence lists the pairs. |
| `E.SOL.KCL_RESIDUAL` | E | Kirchhoff's current law fails at one or more reported bus terminals. The lines, shunts, capacitors and transformers of the case are assembled into a nodal admittance matrix; at the reported voltages, the current it draws from a terminal differs from the reported device, switch and earth currents injected there by more than `kcl_abs + kcl_rtol ×` the numerical scale of the row (the sum of the admittance-voltage products and of the injected current magnitudes, a measure of cancellation rather than a physical current), capped by `current_residual_max_A` when that is positive. Switches are not merged: each side keeps its row. Perfectly grounded terminals keep a row, closed by the reported earth current; terminals bonded to them through a connection whose current is not reported (a regulator's shared neutral) share that row. Elastic slack currents of a feasibility OPF are not part of the physical balance; the balance with them added is reported as `relaxed_model`. One Finding lists the ten worst rows, each with its residual, scale and tolerance. Rows that cannot be assessed are counted in `equation_residuals` by reason; missing evidence makes the check indeterminate. |
| `E.SOL.BRANCH_CURRENT_RESIDUAL` | E | A reported line end current (`cr_fr`/`ci_fr`, `cr_to`/`ci_to`) differs from the current recomputed from the case's line impedance and shunt admittance at the reported end voltages by more than `branch_current_abs + branch_current_rtol ×` the sum of the magnitudes of the terms of that row. One Finding lists the ten worst line ends. |
| `E.SOL.DEVICE_POWER_RESIDUAL` | E | The reported active and reactive power of a load, generator, IBR or voltage-source coil (`pd`/`qd`, `pg`/`qg`, `ps`/`qs`) differs from `V · conj(I)` of the reported coil voltage and current by more than `load_residual_abs` plus `device_power_rtol` times the product of the voltage and current magnitudes. One Finding lists the ten worst coils. |
| `E.SOL.OPEN_SWITCH_CURRENT` | E | A current larger than `branch_current_abs` is reported through a switch the case declares open (`open_switch = true`). The nodal balance cannot see it, because both ends of the switch receive the same current with opposite signs. |
| `E.SOL.CONNECTION_VOLTAGE_RESIDUAL` | E | The voltages on the two sides of a closed switch, an autotransformer's reference bond, an open-delta bank's common phase or a line of exactly zero impedance differ by more than `connection_voltage_abs + connection_voltage_rtol ×` the larger magnitude. These connections carry no voltage drop in the model. One Finding lists the ten worst connections. |
| `E.SOL.CURRENT_MAGNITUDE_INCONSISTENT` | E | A reported current magnitude (`cm_fr`, `cm_to`, `cm`, `cgm`) of a line, switch, transformer, voltage source or earth connection differs from the magnitude of the rectangular current reported beside it by more than the larger of `bound_violation_rtol` times the current magnitude and `bound_violation_abs`. The limit checks then use the magnitude of the rectangular current, which the equation checks also read; a magnitude supplied without its rectangular parts is used as it is. |
| `W.SOL.GLOBAL_BOUND_REJECTED` | W | A supplied global lower bound is not used, because it fails or lacks a check the profiler can make against the result: the block names the result's case (`case_sha256`), its solver and candidate objectives equal the result's objective, and its gap equals its candidate objective minus its lower bound. The verdict lists each check's outcome under `reader_checks`. |
| `W.SOL.GLOBAL_BOUND_ABOVE_CANDIDATE` | W | A supplied global lower bound that passes the reader checks lies above the candidate's objective by more than `objective_abs + global_gap_rtol ×` its magnitude. If the bound is valid, no feasible point is as cheap as the candidate, so the candidate is not feasible for the stored model; the bound's rigor is as its producer reports it. The tier of optimality evidence is not raised. |
| `E.SOL.OBJECTIVE_MISMATCH` | E | The reported `objective` differs from the generation cost recomputed from the reported coil powers and the case's `cost` vectors (`Σ cost_k · P_k / 1000`) by more than `objective_abs + objective_rtol ×` the larger of the objective and the sum of the magnitudes of its terms. Assessed only when `result["provenance"]["objective"]` is `"generation_cost"`; a custom objective is not recomputed. |
| `W.SOL.CASE_MISMATCH` | W | The case fingerprint recorded in `result["provenance"]["case_sha256"]` differs from the fingerprint of the case passed to `profile_solution` ([`BMOPFTools.case_sha256`](@ref)), or the result was solved for another snapshot. The checks still run against the supplied case; the status of the assessed checks is unchanged. A case built in memory and its `write_bmopf` export have different fingerprints, because the export writes terminal roles out. |
| `W.SOL.MULTIPLIER_SIGN` | W | The solve's optimization profile counts one or more scalar inequality rows whose multiplier has the sign that contradicts the row (`n_dual_sign_violations`), above the weak-activity threshold. Such a point is not a Karush-Kuhn-Tucker point of the model with these multipliers. Supplied evidence, computed at solve time. |
| `I.SOL.MULTIPLIER_COMPLEMENTARITY` | I | The sum over the scalar inequality rows with a multiplier of the absolute products of multiplier and slack, the slack taken on the side the multiplier's sign selects, exceeds `complementarity_rtol` (default 1e-4) of the objective's magnitude. The Finding reports the statistic, its normalization and the number of rows screened. It measures complementarity only: stationarity is not checked, so it does not bound the error of the duals, of marginal prices or of a global lower bound read from them. Supplied evidence, computed at solve time. |
| `I.SOL.GLOBAL_BOUND` | I | The result carries a usable global lower bound (`solve_opf(...; global_bound=true)`, see [Global lower bounds](@ref global-bounds)) that passes the profiler's reader checks (same case, same objective, consistent gap arithmetic): its value, the rigor its producer reports (`estimate` or `verified`; the profiler does not re-derive the bound), the gap to the candidate's objective, and whether that gap is within `global_gap_rtol`. Not a certificate of optimality, because the candidate is not proved feasible. The bound's own `GLOBAL` Findings are copied into the report. |

## DER — distributed-energy-resource augmentation

| Code | Sev | Trigger & rationale |
|---|---|---|
| `W.DER.NO_CANDIDATES` | W | The selected DER placement strategy produced no placements because no candidate load buses passed its filters. |
| `I.DER.PLACED` | I | DER augmentation placed one or more generators; the Finding records the strategy, count, total active-power capacity, and generation/load ratio. |
| `W.DER.OVERSUPPLY` | W | Added DER active-power capacity exceeds `augment.placement.oversupply_ratio` (default 1.5, i.e. 150%) times the total load active power, so the resulting OPF may be trivially over-supplied. |

## IBR — inverter-based-resource augmentation

| Code | Sev | Trigger & rationale |
|---|---|---|
| `W.IBR.NO_CANDIDATES` | W | The selected IBR placement strategy produced no placements because no candidate load buses passed its filters. |
| `I.IBR.PLACED` | I | IBR augmentation placed one or more devices; the Finding records the strategy, count, total apparent-power rating, and rating/load ratio. |
| `W.IBR.OVERSUPPLY` | W | Added IBR apparent-power rating exceeds `augment.placement.oversupply_ratio` (default 1.5, i.e. 150%) times the total load active power, so the resulting OPF may be trivially over-supplied. |

## SCENARIO — scenario edits

Raised by [`apply_scenario`](@ref) and [`preview_scenario`](@ref) and stored in the manifest's `edit_findings`. A scenario edit deliberately changes the represented physics; these Findings report its selection and side effects, not the feasibility of the result.

| Code | Sev | Trigger & rationale |
|---|---|---|
| `I.SCENARIO.EXCLUDED` | I | A selection rule (such as `source_ids = :all`) reached a component that the edit does not support, so the component was left unchanged. Evidence: `edit`, `edit_index` and a stable `reason` code, listed with remedies in the table below. An explicitly selected ineligible component is an `ArgumentError` instead, listing every such component. |
| `W.SCENARIO.EMPTY_SELECTION` | W | An edit's selection rule reached no eligible component, so the edit changed nothing. Usually every candidate was excluded (see `I.SCENARIO.EXCLUDED`) or the case has no component of that kind. Evidence: `edit`, `edit_index`, `excluded`. |
| `W.SCENARIO.SOURCE_REFERENCE_CHANGED` | W | A [`SourceVoltageEdit`](@ref) changed the setpoint of one or more voltage sources that share an AC island (lines, closed switches, transformers) with sources it did not change. The other setpoints are not reconciled; check that the resulting combination of source voltages is the intended study. Evidence: `edited` and `unedited` source ids. |
| `E.SCENARIO.LOAD_REFERENCE_MISMATCH` | E | A [`LoadLawEdit`](@ref) left a load whose reference voltage `v_nom` lies outside 0.8–1.25 of its connection voltage (PSK-000004), and `allow_base_mismatch = true` let it through. The connection voltage uses the same geometry as `reference = :connection_nominal`: the propagated phase-to-neutral base, or the pair voltage of a declared `va_nom`, a split-phase bus or a balanced three-phase bus. Evidence: `v_nom`, `expected`, `ratio_band`. |
| `W.SCENARIO.LOAD_REFERENCE_UNCHECKED` | W | A [`LoadLawEdit`](@ref) could not determine an edited load's connection voltage (no propagated nominal voltage, or a phase arrangement that does not fix the pair voltage), so its reference was not checked. Evidence: `v_nom`, `reason`. |
| `W.SCENARIO.DELTA_PAIR_NEGATIVE_POWER` | W | A [`DeltaLoadEdit`](@ref) allocation gave a delta pair negative nominal active power: under strong unbalance the sequence-matched (or weighted) pair powers can have either sign, and the pair then supplies active power at the reference while the load as a whole still absorbs its total. The allocation is reported, not repaired. Evidence: `allocation`, `pairs` (1-based) and the resulting `p_nom`. |
| `I.SCENARIO.GROUNDING_PARALLEL_PATH` | I | A [`GroundingEdit`](@ref) with `policy = :add` placed a neutral-to-earth shunt where an earth path already exists (an authored shunt touching the neutral, or transformer-internal neutral grounding). Both are kept: parallel earth paths are legitimate, and equal impedances do not make them duplicates. Evidence: the new `shunt`, `existing_shunts`, and `transformer_internal_grounding`. |

Reason codes of `I.SCENARIO.EXCLUDED` (and of the `ArgumentError` for explicit selections):

| Edit | Reason | Meaning and remedy |
|---|---|---|
| [`SourceVoltageEdit`](@ref) | `unresolved_terminal_roles` | The source's terminals do not resolve to phase/neutral/earth roles; declare `terminal_conventions`. |
| | `malformed_setpoint` | `v_magnitude`/`v_angle` do not have one finite entry per terminal. |
| | `no_phase_terminal` | The source has no phase-role terminal to change. |
| | `time_varying_setpoint` | A time series scales `v_magnitude`; resolve a snapshot first (`materialize_scenario` with `t_index`). |
| [`LoadLawEdit`](@ref) | `unresolved_terminal_roles` | The load's terminals do not resolve to roles; declare `terminal_conventions`. |
| | `malformed_load` | `p_nom`/`q_nom` are missing, non-finite or do not match the sub-load count. |
| | `time_varying_load` | The load has a time series; resolve a snapshot first. |
| | `coefficient_count` | A per-sub-load coefficient vector does not match the load's sub-load count. |
| | `reference_count` | A per-sub-load `v_ref` vector does not match the load's sub-load count. |
| | `unresolved_reference` | No reference voltage could be resolved: no `v_nom` for `reference = :existing`, no propagated bus voltage (see the evidence `cause`), or a line-to-line coil on a bus without three phases. Pass `reference = :explicit` with `v_ref`. |
| | `reanchor_required` | The load already has a voltage-dependent law anchored at another voltage; pass `reanchor = :preserve_reference_power` or keep `reference = :existing`. |
| [`DeltaLoadEdit`](@ref) | `not_three_phase_wye` | Only WYE loads with exactly three phase terminals (and optionally a neutral) can be reconnected in delta. |
| | `unresolved_terminal_roles` | The load's terminals do not resolve to roles; declare `terminal_conventions`. |
| | `malformed_load` | `p_nom`/`q_nom` are missing, non-finite or not three entries long. |
| | `time_varying_load` | The load has a time series; resolve a snapshot first. |
| | `voltage_dependent_law` | The load has a voltage-dependent law; pass `law_policy = :carry_coefficients`, or reconnect first and apply [`LoadLawEdit`](@ref) afterwards. |
| | `unequal_coefficients` | The law's coefficients differ between phases, so there is no single pair law to carry. |
| | `unequal_reference` | `v_nom` differs between phases, so there is no single line-to-line anchor. |
| [`GroundingEdit`](@ref) | `no_neutral` | The bus has no terminal with the neutral role; nothing to ground. |
| | `no_source_connection` | The bus is not connected to a voltage source. |
| | `perfectly_grounded` | The neutral is already ideally grounded; it is never edited. |
| | `already_grounded` | The neutral already has an earth path (a shunt through which the neutral's voltage drives current to earth, or transformer-internal grounding) and `policy = :skip_if_grounded`. |
| | `internal_transformer_grounding` | The neutral is grounded inside a transformer (`r/x_neutral_*`), which `policy = :replace` cannot remove; use `:add`, or extract it first. |
| | `multi_terminal_shunt` | A shunt connects the neutral to other terminals and also to earth; `policy = :replace` cannot remove only its earth path. |
| | `thinned` | The bus was eligible but skipped by `every = n`. |
| [`ServicePhaseEdit`](@ref) | `not_leaf_service` | The line's far bus has another branch or a source; only radial end services are supported. |
| | `no_neutral_conductor` | The line has no conductor joining the neutral of both buses. |
| | `not_single_phase` | `:rephase` needs a service with one phase conductor and a neutral. |
| | `not_multi_phase` | `:collapse` needs a service with at least two phase conductors. |
| | `unresolved_terminal_roles` | A line conductor does not join two phase-role (or neutral) terminals; declare `terminal_conventions`. |
| | `leaf_has_other_phases` | The leaf bus has phase terminals that the service line does not feed. |
| | `multi_phase_equipment` | A DELTA or phase-to-phase load, or a generator, IBR, capacitor or multi-terminal shunt, uses a phase that the collapse removes. |
| | `unsupported_load_terminal` | A load at the leaf uses a terminal that is neither a phase nor the neutral. |
| | `malformed_load` | A load's `p_nom`/`q_nom` do not match its phase count. |
| | `unequal_load_law` | A load's law or `v_nom` differs between phases, so its phases cannot be merged into one. |
| | `missing_linecode` | The line refers to a linecode that does not exist. |
| | `terminal_referenced` | Another component at the leaf bus (for example an open tie switch, or a transformer) still refers to a terminal the collapse would remove. |
| | `geometry_linecode` | The linecode is compiled from a line geometry; slicing it would be undone by recompilation. |
| | `time_varying` | The line, leaf bus or a changed load has a time series. |

## BENCH — benchmark readiness

| Code | Sev | Trigger & rationale |
|---|---|---|
| `I.BENCH.AUGMENTATION` | I | The case is not yet a non-trivial OPF benchmark; the message lists the concrete augmentation steps: no costed generation (degenerate objective), slack-only generation (trivial dispatch), absent voltage bounds, absent vpn/vpos bounds (which also aid solver robustness ([ref. 3](references.md#refs))), missing thermal limits. The absent-voltage-bounds step is suggested only when no bus has a voltage-magnitude bound of any kind (`v_*`, `vpn_*`, `vpp_*` or `vpos_*`). |
| `W.BENCH.GEN_NO_DOF` | W | One or more generators have `p_min ≈ p_max` on every phase — fixed output, not dispatchable. These generators consume variables and constraints but cannot move in the optimal solution, and may mask the true binding constraints. |
| `W.BENCH.GEN_ZERO_COST` | W | Dispatchable generators have zero direct cost. This is a screening signal: network losses, upstream cost and constraints can still determine dispatch. Do not add arbitrary costs solely to silence it. |
| `W.BENCH.GEN_DEGENERATE_COST` | W | Dispatchable generators on the same bus or one hop apart share a representative cost coefficient. Check control interchangeability; equal costs alone do not establish primal non-uniqueness. |
| `I.BENCH.LOAD_ZERO_PNOM` | I | One or more loads have `p_nom = 0` on all phases — they impose no real power demand and are electrically inert. These loads may indicate missing data or placeholder entries that should be populated before benchmark use. |

## DC — MVDC/LVDC network

Checks for the DC side: `dc_bus` nodes (signed line-to-ground voltage, no angle), `dc_branch` lines, `dc_grounding` earth-return points, and `dc_load`/`dc_source`. A converter station / back-to-back SOP / MVDC tie is several IBRs sharing a `dc_bus` (see [semantic_modeling.md](semantic_modeling.md) and the [conventions](conventions.md) for DC terminal/pole/return recognition).

| Code | Sev | Trigger & rationale |
|---|---|---|
| `E.INT.UNKNOWN_DC_BUS` | E | An `ibr.dc_bus`, `dc_branch` endpoint, `dc_load`/`dc_source.dc_bus`, or `dc_grounding.dc_bus` references a `dc_bus` id that does not exist. |
| `E.INT.UNKNOWN_DC_TERMINAL` | E | A DC terminal-map entry (converter DC port, branch from/to, grounding, load/source) names a terminal not in the target `dc_bus.terminal_names`. |
| `E.INT.NO_DC_VOLTAGE_REFERENCE` | E | A group of DC terminals is **proved floating from topology alone**: it has no unconditional anchor and no device that could relate it to one at any operating point. Terminals are grouped by relations that tie their voltages whatever the currents: `dc_branch` conductors, exact voltage-pair bounds, and two-terminal ports of `V` converters. The unconditional anchors are a short list: a terminal in `perfectly_grounded_terminals`, a perfect or resistive `dc_grounding`, a terminal pinned by equal `v_dc_min` and `v_dc_max`, and a one-terminal `V` converter port. Every other relation is conditional and makes the group indeterminate instead (`W.INT.DC_VOLTAGE_REFERENCE_INDETERMINATE`): constant-power ports, droop converters, ports at zero power, finite `v_dc_min`/`v_dc_max` bounds on any terminal of the group (bounds confine the common mode and, with a fixed difference, can fix it), and a `dc_branch.p_max` (see below). The one exception is a zero-power port whose current Kirchhoff's current law forces to zero, because no other current path joins its two ends (earth counting as one node); it relates nothing. With no anchor and no conditional relation, every equation of the group contains only differences of its own voltages, so adding a constant to all of them changes nothing and their voltages to earth float (rank-deficient). The check is per terminal group, not per bus: a grounded return does not reference a conductor tied to nothing but itself. The anchors are the groundings and fixed terminals the OPF builder stamps, from the same helpers. Terminals that no conductor or port touches are not checked. The detail lists the `terminals` and their `dc_buses`. The DC analog of `E.INT.NO_VOLTAGE_REFERENCE`. |
| `W.INT.DC_VOLTAGE_REFERENCE_INDETERMINATE` | W | A group of DC terminals (grouped as for `E.INT.NO_DC_VOLTAGE_REFERENCE`) has no unconditional anchor, but has a device whose voltage relation **could** fix its voltage to earth at some operating point. Such a device sits on a one-terminal port to earth, or on a two-terminal port to a group that may be anchored. Five kinds of relation qualify:<br>• A `dc_branch.p_max`: the limit is stamped as \|v<sub>from,1</sub> · i<sub>1</sub>\|, the first conductor's from-end voltage to earth times its current, so a binding limit can fix the voltage to earth. In one tested case, two 600 W limits at 10 A hold a feeder at +60 V and −60 V. It does so only in a model that enforces the limit: `solve_opf`, not `solve_pf`, which drops branch limits. Only a finite limit counts; `p_max = Inf` is not stamped and relates nothing, the same as an omitted field. This relation follows from the current definition of `p_max`. If `p_max` becomes a transfer power, which depends only on voltage differences, the relation goes away.<br>• Finite voltage bounds: `v_dc_min`/`v_dc_max` on a terminal confine the common mode. With a fixed difference they can fix it: ``V_p - V_m = 800`` V with ``790 \le V_p \le 800`` and ``0 \le V_m \le 10`` leaves only ``V_p = 800`` V, ``V_m = 0``. Deciding this needs an interval computation, which the check does not do.<br>• A constant-power port: U·I = P fixes U only while a current flows.<br>• A zero-power port whose current is not forced to zero: U·I = 0 holds U = 0 when a current is forced through it, for example two earth-return ports on the return terminals of a feeder.<br>• A droop converter: its law is flat in its dead band and at its power limits, where it leaves the voltage free.<br>Whether the group is referenced therefore depends on the operating point and is not decidable from the data. For example, a 1200 W source and a 1000 W load on one-terminal ports, exchanging power through earth over a 2 Ω line, are referenced (10 A, 120 V and 100 V), while the same network at zero power is not. `detail["depends_on"]` names the devices the reference depends on. Ground the network or add a `V` converter if the reference is meant to be certain. |
| `E.INT.DC_IDEAL_LOOP` | E | Zero-resistance `dc_branch` conductors whose **current nothing determines**. An ideal conductor carries a current that no resistance sets, so only Kirchhoff's current law can fix it. That works as long as the ideal conductors form a tree. In a closed loop of them (a triangle, two in parallel) Kirchhoff's voltage law around the ring reads 0 = 0 and nothing opposes a current flowing round it: any circulating current can be added to a solution and it remains a solution. A **perfect ground** supplies whatever current is asked of it, so all perfectly grounded terminals are one node for this purpose, and a single ideal conductor between two grounds is already a loop: it closes through the earth, and how the return current divides between the conductor and the earth is undetermined. In optimization terms the model has a free direction, and a solver returns whichever circulation its starting point led to. This is a statement about currents only. A terminal pinned by equal voltage bounds has a known voltage but supplies no current, so it does not close a loop; whether a conductor's voltage relation is redundant or contradictory is the separate question behind `E.INT.DC_REFERENCE_CONFLICT`. The OPF refuses to build such a case. Remove the redundant conductor, or give one conductor of the loop its resistance: any positive value makes the current split unique. The finding names the conductor that closes the loop in sorted order; the defect belongs to the loop as a whole. |
| `E.INT.DC_REFERENCE_CONFLICT` | E | The case makes two **exact statements about the same DC voltage** and they disagree. Exact statements come from four sources: a terminal fixed at a potential (a perfect ground, or `v_dc_min == v_dc_max`), an ideal conductor (its two ends are at one voltage), an exact voltage-pair bound (`vdc_ln_min == vdc_ln_max`, or the line-to-line equivalent), and a voltage-master converter (`dc_control = "V"` holds its port at `dc_v_set`). Each is a line in a ledger of voltage differences. Following the ledger from one node to another must give one answer whichever path is taken; here two paths give different answers, for example two masters asking for 800 V and 790 V on one port, a master asking for 790 V across a pole already fixed at 800 V, a zero-ohm conductor between terminals held at 800 V and 700 V, or the three sides of a bipole that do not add up (p−m plus m−n must equal p−n). No operating point satisfies both, so this is a contradiction in the data, not an infeasibility for a solver to discover. Statements that *agree* are no problem: the OPF keeps one equation and drops the restatements. The detail gives the kind of statement, its value and the value already implied. Decide which statement is intended and remove or correct the other; if two converters are meant to share voltage control, one should be the master and the others on droop or power control. |
| `I.INT.DC_DEPENDENT_VOLTAGE_MASTER` | I | A `dc_control = "V"` converter holds a DC port at a voltage that other voltage masters already fix, and its active power is not a fixed setpoint (`p_min == p_max`). The masters agree (else `E.INT.DC_REFERENCE_CONFLICT`), so the OPF stamps the reference once, but a master takes whatever current the network asks of it, and masters whose ports form a cycle over the DC nodes (terminals joined by ideal conductors are one node, perfect grounds are earth) leave a current open. Two cases, in `detail["configuration"]`: **parallel** masters on the same two nodes (a shared port, the two ends of an ideal conductor, or a one-terminal master beside a master across a perfectly grounded return) have a determined net current and an undetermined split between them; a **ring** of masters through different nodes carries an undetermined circulating current. `solve_opf` lets the objective choose; `solve_pf` asks for a fixed active power on one master of the loop. The finding names the master that closes the cycle in sorted order. Fix one master's active power, or put the others on droop, if a definite dispatch is intended. |
| `W.INT.DC_FED_AC_ISLAND` | W | A converter feeds an AC bus whose AC island has no AC voltage reference (source/grounding) and no grid-forming converter — the bus is energized only through the MVDC link (a dangling converter, not embedded in a referenced AC system). Intentional DC-fed feeders should mark a converter `grid_forming`. |
| `W.INT.DC_NO_VOLTAGE_REGULATION` | W | A connected DC network has no converter on DC-voltage control (`dc_control = "V"` or `"droop"`), so **nothing regulates its voltage**. That is not the same as an undetermined voltage: with resistive conductors and constant-power devices the injected and drawn powers differ by the conductor loss, which fixes the currents and the voltages (1100 W injected and 1000 W drawn through 1 Ω give 10 A, 110 V and 100 V). The operating point then moves with every change of power, and there is none when the powers would need a negative loss. Designate a voltage master or a droop converter if the voltage is meant to be held. Limitation: the check reads converter modes only, so a `droop` converter inside its dead band or at a power limit, which does not regulate there, silences it. Replaces the error `E.INT.DC_NO_VOLTAGE_CONTROL`, which called the voltage underdetermined. |
| `E.DOM.DC_POLE_ROLE_REQUIRED` | E | A `dc_bus` carries a line-to-neutral or line-to-line voltage bound but lacks the `pole` role(s) needed to orient it (POSITIVE/NEGATIVE, and a return for L-N). The roles are the sign tag that keeps the bound linear; without them it cannot be applied. |
| `W.DOM.DC_DROOP_BOUNDS` | W | A `dc_control="droop"` converter's droop conflicts with its own capability: either `dc_p_ref` lies outside the net active-power box `[Σp_min, Σp_max]` (else ±Σ`s_max`), or the converter also runs a `power_factor` profile whose forced reactive power shrinks the `s_max`-circle active headroom below the droop's saturation. The droop equality then fights the P/Q/S limits and the OPF can turn infeasible. |
| `E.SPEC.DC_BUS_ARITY` | E | A `dc_bus` does not have 1 (monopole/earth return), 2 (pole+return), or 3 (bipole) terminals. |
| `E.SPEC.DC_BRANCH_ARITY` | E | A `dc_branch`'s `terminal_map_from` and `terminal_map_to` differ in length (conductor count must match end to end). |
| `E.SPEC.DC_BRANCH_R_DIM` | E | A `dc_branch`'s per-conductor `r` array length does not equal its conductor count. |
| `E.SPEC.DC_PORT_MISSING_MAP` | E | An IBR references a `dc_bus` but has no `dc_terminal_map`. |
| `E.SPEC.DC_PORT_ARITY` | E | An IBR's `dc_terminal_map` spans more terminals than its `dc_bus` has wires. |
| `E.SPEC.DUPLICATE_DC_TERMINAL` | E | A DC terminal map (branch or converter port) lists the same terminal twice. |
| `E.DOM.DC_R_NEGATIVE` | E | A `dc_branch.r` (or `dc_grounding.r`) has a negative entry — resistances are nonnegative. |
| `E.DOM.DC_GROUNDING_R_NEGATIVE` | E | A `dc_grounding.r` is negative. |
| `E.DOM.DC_VBOUND_INVALID` | E | Within a bound family (`v_dc`, `vdc_ln`, `vdc_ll`) a minimum exceeds its maximum, or a perfectly grounded terminal declares a `v_dc_min`/`v_dc_max` interval that excludes zero (`detail["grounded"] == true`). A grounded terminal is at 0 V by definition, so such an interval cannot be met; the OPF builder rejects the case instead of dropping the bound. An interval that contains zero is redundant and not reported. |
| `E.DOM.DC_LL_BOUND_NO_POLE` | E | A line-to-line bound is declared on a dc_bus with fewer than 3 wires (no positive+negative pole). |
| `E.DOM.DC_LN_BOUND_NO_NEUTRAL` | E | A line-to-neutral bound is declared on a dc_bus with no return/neutral conductor (fewer than 2 wires). |
| `E.DOM.DC_RATING_NONPOSITIVE` | E | A `dc_branch.i_max`/`p_max` is non-positive. |
| `W.DOM.DC_VBOUND_INCONSISTENT` | W | The line-to-ground / line-to-neutral / line-to-line bound families cannot hold simultaneously given the topology + grounding the line-to-ground bounds confine the pole-to-pole voltage to `[v_dc_min(+) − v_dc_max(−), v_dc_max(+) − v_dc_min(−)]`, and the `vdc_ll_min`/`vdc_ll_max` band does not overlap that interval. Needs exactly one POSITIVE and one NEGATIVE pole role; `detail` carries the reachable interval. |
| `W.DOM.DC_POLE_SIGN` | W | A terminal's bound sign contradicts its declared `pole` role (a POSITIVE pole with `v_dc_max ≤ 0`, or a NEGATIVE pole with `v_dc_min ≥ 0`). |
| `I.DOM.DC_MULTIPOINT_GROUNDING` | I | A group of DC terminals joined by current paths (conductors and device ports) is connected to earth at two or more terminals (groundings in either encoding, resistive groundings, one-terminal earth-return ports). This is a valid configuration, common for bipoles grounded at both ends and for earth-return monopoles. Earth is then a current path between those terminals: an earth current is possible, and its value depends on the operating point; it can be zero, for example in balanced operation. A terminal pinned by equal voltage bounds is not an earth connection. When a grounding is resistive the message adds that `losses.p_loss_dc` reports the conductor loss only, without the loss in the grounding resistances. The detail lists the earth connections. Replaces `W.DOM.DC_MULTIPOINT_GROUNDING`, which warned on this configuration as if it were a defect. |
| `W.DOM.DC_BUS_NO_CONVERTER` | W | A `dc_bus` has no converter (IBR) attached — an islanded DC node. |
| `W.RED.DC_BRANCH_SELF_LOOP` | W | A `dc_branch` connects a `dc_bus` to itself — it carries no transfer. |
| `I.RED.DC_PARALLEL_BRANCHES` | I | Two `dc_branch`es connect the same unordered `dc_bus` pair. Parallel **resistive** branches are well posed (the current divides by resistance). If the same conductor is zero-resistance in both, they form an ideal loop and `E.INT.DC_IDEAL_LOOP` is raised as well. |
| `W.RED.DC_REDUNDANT_GROUNDING` | W | A `dc_grounding` earths a terminal already in the `dc_bus`'s `perfectly_grounded_terminals`. |
| `E.SOL.DC_VOLT_VIOLATION` | E | Post-solve: a DC voltage is outside its bounds. Two families are checked: a signed node voltage against its `[v_dc_min, v_dc_max]` band, and a voltage **difference** against a pair bound (`vdc_ln_*` pole to return, `vdc_ll_*` pole to pole; `family` in the detail). The second matters because each terminal can sit inside its own band while the difference between them is wrong. An exact pair bound (minimum equal to maximum) is the band of zero width: it states the difference outright, and the detail marks it `exact`. |
| `E.SOL.DC_VSET_RESIDUAL` | E | Post-solve: a DC voltage master (`dc_control = "V"`) does not hold its port at its setpoint (`dc_v_set`, or the nominal port voltage). A master is the DC counterpart of an AC slack bus: it fixes the voltage and lets its power float. A result in which the port sits elsewhere, even inside every voltage band, is not a solution of the case as written: every DC current and loss in it belongs to a different operating point. Like the other residual checks this fails the verification (`verification_status = "failed"`). The detail gives the setpoint, the reported port voltage and their difference. |
| `E.SOL.DC_THERMAL_VIOLATION` | E | Post-solve: a DC branch conductor current exceeds its `i_max`, or the branch power exceeds its `p_max` (`detail["field"] == "p_max"`). The power is the quantity the OPF bounds: the current of the first conductor times its from-end voltage to earth. A power flow does not enforce either limit, so this check is where they are assessed. |
| `E.SOL.DC_CONVERTER_BALANCE` | E | Post-solve: for a converter on a `dc_bus`, the power drawn at its DC port (port voltage from the reported `dc_bus` terminal voltages, times the reported port current `dc_port.i_dc`) differs from the sum of the active powers of its AC coils by more than 1 W and 0.1 %. The converter model is lossless, so the two are one quantity seen from two sides; a result in which they differ, for example with the sign of the DC current reversed, creates or destroys power at the converter and is not a solution of the case. The port voltage is read from the bus, not from the converter's own `dc_port.v_dc`, so a result cannot pass by restating its own product. Counted as a failed check. |

## PRICE — marginal prices

These findings do **not** come from [`analyze`](@ref). They are produced by
[`opf_marginal_prices`](@ref), which reads the marginal prices of power from
the duals of a solved OPF, and they travel in the report's `findings` and in
`result["marginal_prices"]["findings"]`.

| Code | Sev | Trigger & rationale |
|---|---|---|
| `I.PRICE.NOT_APPLICABLE` | I | No prices were computed: the model is not solved to a locally optimal point, the solver returned no duals, the model has no objective, it has discrete variables, or an exact droop hinge pair is biactive (its multipliers are not unique). A multiplier is a marginal price only at an optimal point of a continuous problem where it is unique. |
| `W.PRICE.SOLUTION_NOT_CONVERGED` | W | The solver stopped at an almost-optimal point. Prices are reported, and the report is `indeterminate`, because the duals are not converged multipliers. |
| `W.PRICE.SENSITIVITY_UNCERTAIN` | W | An active inequality has a vanishing multiplier, or a blocking differentiability annotation is declared. The solution may sit where a limit starts or stops binding, where a price can change with the direction of the change in demand, so the report is `indeterminate`. This is a conservative warning: a vanishing multiplier can also accompany a well-defined price, and the check does not establish that the multipliers are nonunique. The detail lists the constraints. |
| `W.PRICE.SELF_CHECK_FAILED` | W | A port price computed from the KCL duals disagrees with the dual of the device's own power row by more than the self-check tolerance. The two are equal at a stationary point, so a disagreement means the duals are not those of a converged solution. The report is `indeterminate`. |
| `W.PRICE.PORT_VOLTAGE_TOO_SMALL` | W | The voltage across a port is below `min_port_voltage` times the largest terminal voltage at its bus. A price divides by the port voltage, so a neutral-to-earth port has no usable price. Only that port is `indeterminate`. |
| `W.PRICE.SETTLEMENT_INCOMPLETE` | W | A device port that has no price (its port voltage is below the cutoff of `W.PRICE.PORT_VOLTAGE_TOO_SMALL`) carries power above `settlement_tolerance` times the largest device power in the report. Its payment or revenue is missing from the settlement totals, so `settlement["status"]` is `"incomplete"` and a negative `surplus` is not evidence about the prices. The detail and `settlement["omitted_ports"]` list each such port with its power. A probe port carries no power and never makes the settlement incomplete. The prices themselves are unaffected. |
| `W.PRICE.DECOMPOSITION_INDETERMINATE` | W | A decomposition of the prices into parts was requested and could not be made: the objective is not a minimization, the model has a constraint the decomposition cannot differentiate or a legacy nonlinear constraint, the duals do not satisfy stationarity, or the equations and the held quantities do not determine every free variable (checked from the numerical rank). The prices themselves are unaffected; the detail gives the residuals. |
| `I.PRICE.OBJECTIVE_NOT_PURE_COST` | I | The objective is a composed or custom objective, or carries a declared regularization. Prices are marginal changes of the objective that was solved, in its unit, and are currency only for a cost objective. |

## GLOBAL — global lower bounds

These findings do **not** come from [`analyze`](@ref). They are produced by
the experimental [`BMOPFTools.bound_opf_global_optimum`](@ref), which estimates a
lower bound on the global optimum of a solved OPF from the local solution and its
multipliers; they travel in the result's `findings`. Each `W.GLOBAL.*` refusal
below stops the Lagrangian bound. The result is then `indeterminate`, unless the
lower bound the box alone gives on the objective is finite: that value is returned as
`bounded` with `diagnostics["bound_source"] = "objective_box"`, and the warning
is still reported, because such a bound is usually loose.

| Code | Sev | Trigger & rationale |
|---|---|---|
| `E.GLOBAL.PROVEN_INFEASIBLE` | E | The stored model is proved to have no feasible point: a row has impossible bounds (lower side +Inf, upper side −Inf, or lower above upper; only −Inf below and +Inf above mean an absent side), or the exact elimination of the verified path found contradictory affine equalities. The status is `infeasible`; the detail gives the rows, and for contradictory equalities the combination of rows whose variable terms cancel while its right-hand side does not, with each coefficient and the contradiction as an exact rational string (`"p/q"`, replayable against the stored rows) and a rounded approximation. |
| `I.GLOBAL.NOT_APPLICABLE` | I | No bound was computed: the model has content outside the supported domain (a nonlinear row, an integer variable, a parameter, a maximization, an unsupported objective or set, a stored coefficient that is not finite or that cannot be read without rounding, or a backend model attribute whose meaning is not read, such as an MOI `NLPBlock`). The detail lists each refused item with its reason. |
| `W.GLOBAL.UNBOXED_COORDINATE` | W | A coordinate left free by the affine elimination has no finite bound valid for every feasible point, and its block of the reduced Hessian could not be accepted without one, so the Lagrangian bound refuses (see above for the result). The verified method accepts such a block when it proves it positive semidefinite with the reduced gradient in its range; the estimate accepts it only when it is positive definite after its rounding allowance and the coordinate occurs in no retained affine row. The detail names the variables. Usually the data allows unlimited current, such as two generators on one bus without reactive-power limits. |
| `W.GLOBAL.BASIS_UNVERIFIED` | W | The basic block of the affine equalities failed its invertibility test or is singular, or the basic block or the estimated dense workspace exceeds `max_basic_size` / `max_workspace_bytes`; the result is `indeterminate`. When the proposed basic columns are dependent, the detail gives the size and numerical rank of the basic block, the equality rows left unselected, and the basic columns that entered on a small pivot (`small_pivot_columns`, also in the result's diagnostics whenever there are any). |
| `W.GLOBAL.BOUND_NOT_FINITE` | W | A term of the bound (the Lagrangian at the anchor, the curvature or the elimination margin) is not finite, typically from overflowing multipliers or a huge box radius, or the bound proved by the verified path lies below the Float64 range; no meaningless Lagrangian value is reported. The detail lists the terms. |
| `W.GLOBAL.VERIFIED_TOO_LARGE` | W | The verified path (`method = :verified`, exact rational arithmetic) was requested for a model with more variables than `max_variables`; no box is built, so the result is `indeterminate`. Use the estimate, or raise the limit if the runtime is acceptable. |
| `W.GLOBAL.CURVATURE_UNVERIFIED` | W | On some block of the reduced Lagrangian Hessian, the verified path proved neither a positive-definite shift (exact LDLᵀ with positive pivots) nor positive semidefiniteness with the reduced gradient in its range (exact LDLᵀ with zero pivots). A proposed shift that fails is doubled up to `shift_attempts` times, and then an exact Gershgorin shift is used, so this is expected only with `shift_attempts = 0`, which disables the shift but not the semidefinite proof. |
| `W.GLOBAL.NO_CANDIDATE` | W | The model has no usable candidate: no primal values (not solved, or modified after the solve), or non-finite ones (the detail counts them). |
| `W.GLOBAL.DUALS_UNAVAILABLE` | W | The solver returned no duals, so the bound used zero multipliers, or it returned non-finite duals for some rows, which were replaced by zero (the detail counts them). Zero multipliers are admissible (weak duality holds for any sign-valid multipliers), but the result is usually looser. |
| `I.GLOBAL.NEGATIVE_CURVATURE` | I | The Lagrangian of the multipliers has negative curvature on the affine feasible directions beyond rounding. The method still applies and the result loses tightness; this is expected where the problem is genuinely nonconvex. |
| `I.GLOBAL.CANDIDATE_NOT_CONVERGED` | I | The solver did not report a locally optimal status. The method does not need a converged candidate (weak duality holds for any sign-valid multipliers), but the multipliers of an unconverged point usually give a loose result. |

## CONTRACT — executable scientific contracts

These findings do **not** come from [`analyze`](@ref). They are produced only by
the explicit source-versus-target [scientific contracts](scientific_contracts.md),
which need a source, a target, and an explicit mapping — a reduced target cannot
reveal source information that has already been discarded. Ordinary single-case
analysis never emits them.

| Code | Sev | Trigger & rationale |
|---|---|---|
| `E.CONTRACT.PARALLEL_TERMINAL_RELATION_MISMATCH` | E | The declared scalar aggregate line's admittance differs from the sum of the explicitly mapped source-member admittances. The target therefore fails even the unconstrained terminal-current relation. |
| `W.CONTRACT.PARALLEL_MEMBER_LIMIT_LOSS` | W | The aggregate preserves the summed scalar terminal admittance but its current rating defines an inner restriction or outer relaxation of the source member-current-limit region. Detail includes the scientific reference, the classification, exact voltage-drop bounds, and a concrete current witness. |
| `I.CONTRACT.NOT_APPLICABLE` | I | A declared executable contract is outside its implemented domain, for example because the parallel-member check received a multiconductor or shunted line. No preservation conclusion is drawn. |
| `W.CONTRACT.INDETERMINATE` | W | Required source, target, mapping, impedance, or rating evidence is missing or unresolved. No preservation conclusion is drawn; detail names the missing evidence and recommended follow-up. |
| `E.CONTRACT.NEUTRAL_IDENTITY_LOSS` | E | A mapped target bus has no identifiable explicit neutral terminal. Omitting it does not establish that its voltage, current, limits, or grounding relation are represented by the mathematical reference. |
| `E.CONTRACT.NEUTRAL_CONTINUITY_MISMATCH` | E | The target changes whether mapped bus neutrals are connected through neutral-bearing lines, closed switches, or single-phase autotransformers. A matching simple bus graph is not sufficient. |
| `E.CONTRACT.GROUND_REFERENCE_RELATION_MISMATCH` | E | The target changes a mapped neutral's declared perfect-ground, scalar finite-grounding-shunt, or voltage-source-reference relation. Those declarations are not interchangeable. |
| `I.CONTRACT.NEUTRAL_GROUND_NOT_APPLICABLE` | I | The neutral/ground/reference check is outside its implemented domain, for example because the source lacks explicit neutrals or a grounding shunt couples multiple terminals. No preservation conclusion is drawn. |
| `W.CONTRACT.NEUTRAL_GROUND_INDETERMINATE` | W | A mapped bus or scalar grounding relation is missing or unresolved. No preservation conclusion is drawn; detail names the missing evidence and recommended follow-up. |
| `E.CONTRACT.CLAIMED_FEASIBLE_SOLUTION_INVALID` | E | A result labeled `LOCALLY_SOLVED`, `OPTIMAL`, or `ALMOST_LOCALLY_SOLVED` contains non-finite values or violates a declared bus voltage or angle limit when independently recomputed by `profile_solution`. The contract finding retains the underlying `E.SOL.*` evidence. |
| `I.CONTRACT.SOLUTION_STATUS_NOT_APPLICABLE` | I | The solver did not claim a feasible result, or the network has no declared bus terminals. The claimed-solution contract therefore makes no validity conclusion. |
| `W.CONTRACT.SOLUTION_VALIDATION_INDETERMINATE` | W | Termination status or required `vr`/`vi`/`vm` data for a declared bus terminal is missing. No validation conclusion is drawn; detail identifies the missing evidence. |
| `E.CONTRACT.LOAD_VOLTAGE_BASE_MISMATCH` | E | Scientific contract `load_voltage_base_consistency` found that a voltage-dependent load's `v_nom` lies outside the declared ratio band for its source-propagated connection-coordinate base. |
| `I.CONTRACT.LOAD_VOLTAGE_BASE_NOT_APPLICABLE` | I | The contract has no unique voltage-dependent WYE or DELTA load to check. |
| `W.CONTRACT.LOAD_VOLTAGE_BASE_INDETERMINATE` | W | A selected load, numeric `v_nom`, or source-reachable bus voltage base is unavailable, so connection-coordinate consistency cannot be decided. |
| `E.CONTRACT.TRANSFORMER_TAP_DOMAIN_LOSS` | E | The mapped target transformer has a different continuous tap interval from the adjustable source: an inner restriction, outer extension, shifted overlap, or disjoint decision domain. Detail includes both intervals, the classification, and a tap witness admitted by only one domain. |
| `I.CONTRACT.TRANSFORMER_TAP_NOT_APPLICABLE` | I | The source is not an adjustable continuous tap transformer in the implemented domain, the subtype is unsupported or changes, or mapped non-tap declarations differ. No domain-preservation conclusion is drawn. |
| `W.CONTRACT.TRANSFORMER_TAP_INDETERMINATE` | W | A mapped transformer, complete numeric tap interval, or admissible start is missing or invalid. No domain-preservation conclusion is drawn. |
| `E.CONTRACT.TRANSFORMER_WINDING_INCIDENCE_MISMATCH` | E | The target changes a mapped transformer winding side, stored orientation, or ordered terminal-to-coil incidence. A bare `bus_from`/`bus_to` swap is not a complete typed transformer reversal. |
| `E.CONTRACT.TRANSFORMER_WINDING_BASE_RATIO_MISMATCH` | E | The target changes a mapped `v_nom_from`/`v_nom_to` winding reference or the resulting fixed effective coil ratio under the subtype's connection convention. |
| `I.CONTRACT.TRANSFORMER_WINDING_NOT_APPLICABLE` | I | The winding-convention contract does not cover the subtype, adjustable tap, non-bijective mapping, or subtype-changing reversal. No preservation conclusion is drawn. |
| `W.CONTRACT.TRANSFORMER_WINDING_INDETERMINATE` | W | A mapped transformer, bus, terminal map, positive winding reference, fixed tap, or constructible incidence relation is missing. No preservation conclusion is drawn. |
| `E.CONTRACT.DECISION_MANIFEST_EVIDENCE_GAP` | E | A manifest claiming exact decision equivalence omits a required admissible-domain, terminal, observation, constraint, decision-variable, objective, or recovery disposition, or lacks the evidence reference or justification required by that disposition. Terminal evidence alone is insufficient. |
| `E.CONTRACT.DECISION_MANIFEST_UNRESOLVED_OBLIGATION` | E | A manifest claiming exact decision equivalence explicitly marks a required dimension as `unassessed` or `not_preserved`, contradicting the unqualified exactness claim. |
| `I.CONTRACT.DECISION_MANIFEST_NOT_APPLICABLE` | I | The manifest does not claim exact decision equivalence. A narrower terminal, inner, outer, or approximate claim lies outside this completeness gate and is not mislabeled as a failure. |
| `W.CONTRACT.DECISION_MANIFEST_INDETERMINATE` | W | The manifest schema, identity, claim, dimension object, or disposition is missing, malformed, or unsupported. No declaration-completeness conclusion is drawn. |
| `E.CONTRACT.KRON_BOUNDARY_RELATION_MISMATCH` | E | The target series impedance differs from the source Schur-complement boundary relation in the declared phase coordinate order. |
| `E.CONTRACT.KRON_GROUNDING_PRECONDITION` | E | The eliminated source neutral is not perfectly grounded at every source line endpoint, so the three-wire Kron target is not exact for the declared network boundary. |
| `I.CONTRACT.KRON_NOT_APPLICABLE` | I | The Kron contract does not cover the supplied conductor count, terminal order, endpoint mapping, line shunts, or self-loop shape. No reduction conclusion is drawn. |
| `W.CONTRACT.KRON_INDETERMINATE` | W | A mapped line, bus, conductor order, impedance matrix, or endpoint declaration is missing or unresolved, so the Kron boundary cannot be decided. |
| `W.CONTRACT.KRON_RECOVERY_INDETERMINATE` | W | The required eliminated-terminal recovery map is missing, malformed, or names a different terminal, so internal recovery obligations cannot be decided. |
| `E.CONTRACT.SEQUENCE_SYMMETRY_MISMATCH` | E | A source series or shunt factor is not circulant in the declared phase order and can mix positive, negative, and zero sequence components. |
| `E.CONTRACT.SEQUENCE_DOMAIN_MISMATCH` | E | The declared boundary, grounding, device, decision, or observation domain is not closed under the positive-sequence restriction. |
| `E.CONTRACT.SEQUENCE_RELATION_MISMATCH` | E | The scalar target relation differs from the source positive-sequence eigenvalue in the declared convention. |
| `I.CONTRACT.SEQUENCE_NOT_APPLICABLE` | I | The positive-sequence contract does not cover the supplied conductor count, terminal order, factor shape, or unsupported shunt structure. |
| `W.CONTRACT.SEQUENCE_INDETERMINATE` | W | A source or target factor, terminal map, or required collapse-domain declaration is missing or unresolved. |
| `E.CONTRACT.STATE_UPDATE_PROVENANCE_LOSS` | E | The target freezes or omits update provenance for a source equivalent that varies over a non-singleton state domain. |
| `E.CONTRACT.STATE_DOMAIN_MISMATCH` | E | The target state domain differs from the source domain, so the declared equivalent does not cover the same state range. |
| `E.CONTRACT.STATE_BASE_ALIGNMENT_MISMATCH` | E | The target calibration state differs from the source base state. |
| `I.CONTRACT.STATE_EQUIVALENT_NOT_APPLICABLE` | I | The state-dependent-equivalent contract does not cover the supplied domain declaration. |
| `W.CONTRACT.STATE_EQUIVALENT_INDETERMINATE` | W | A required state parameter, domain, base state, or update declaration is missing or malformed. |
| `E.CONTRACT.REFERENCE_LOSS` | E | A target island loses a voltage reference present in the source island. |
| `E.CONTRACT.SINGULARITY_CHANGE` | E | A target island becomes rank-deficient relative to a full-rank source island. |
| `I.CONTRACT.REFERENCE_SINGULARITY_NOT_APPLICABLE` | I | No connected-island reference evidence was supplied, so this check is not applicable. |
| `W.CONTRACT.REFERENCE_SINGULARITY_INDETERMINATE` | W | Reference-analysis island records or their mapping are missing or malformed. |
| `E.CONTRACT.TERMINAL_ORDER_MISMATCH` | E | Target endpoint terminal maps do not follow the declared permutation. |
| `E.CONTRACT.PERMUTATION_RELATION_MISMATCH` | E | The target series primitive is not the source primitive conjugated by the declared permutation. |
| `I.CONTRACT.PERMUTATION_NOT_APPLICABLE` | I | The explicit permutation contract does not apply because a bijection, line, or compatible matrix dimensions are unavailable. |
| `W.CONTRACT.PERMUTATION_INDETERMINATE` | W | A required source or target line primitive or terminal-map record is missing or malformed. |
| `E.CONTRACT.FEASIBILITY_RESIDUAL_VIOLATION` | E | An independently computed equation, KCL, power-balance, or recovery residual exceeds its declared tolerance. |
| `E.CONTRACT.FEASIBILITY_DEVICE_LIMIT_VIOLATION` | E | Independent device-limit validation reports one or more violations. |
| `I.CONTRACT.FEASIBILITY_NOT_APPLICABLE` | I | No solved/feasible solver status was supplied for the residual-witness contract. |
| `W.CONTRACT.FEASIBILITY_INDETERMINATE` | W | A solved result lacks finite, independently computed residual or device-limit witness fields. |
| `E.CONTRACT.UNIT_SYSTEM_MISMATCH` | E | Target serialization declares a different unit system. |
| `E.CONTRACT.BASE_MAP_MISMATCH` | E | Target serialization does not preserve the declared unit/base map. |
| `E.CONTRACT.SERIALIZED_PAYLOAD_MISMATCH` | E | Target serialization has a different canonical semantic payload hash. |
| `W.CONTRACT.UNIT_BASE_SERIALIZATION_INDETERMINATE` | W | Required unit/base or canonical semantic-hash metadata is missing or malformed. |
