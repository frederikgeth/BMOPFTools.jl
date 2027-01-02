"""
    BMOPFTools

A Julia library for parsing, validating, analyzing, and reporting on
BMOPF-format distribution network datasets.

The network data model is a plain `Dict{String,Any}` that mirrors the
BMOPF JSON schema exactly. No custom wrapper types are used for network
data, so data flows naturally to and from JSON without conversion.

# Public API

    net    = parse_bmopf(path)          # load from BMOPF JSON file
    net    = from_dss("Master.dss")     # parse OpenDSS (via PowerIO.jl)
    report = analyze(net)               # run all analyses
    render(report, stdout)              # terminal output
    render(report, "report.md")         # markdown file
    to_dss(net, "out/Master.dss"; allow_unverified_ratings=true)       # write OpenDSS (via PowerIO.jl)

See also: `write_bmopf`, `to_pmd`, `to_dss`.
"""
module BMOPFTools

# Imports are explicit: every name taken from another package is listed here,
# so a new export upstream cannot change what a name in this module means.
# test/package_quality_tests.jl checks that no implicit import remains.
using Dates: Dates, @dateformat_str, DateTime, UTC, now
using LinearAlgebra: LinearAlgebra, Diagonal, I, Symmetric, cholesky, cond, diag,
    eigen, eigvals, isposdef, issuccess, ldiv!, lu, norm, normalize!, nullspace, opnorm, qr, rank,
    svd, svdvals
using SparseArrays: SparseArrays, SparseMatrixCSC, findnz, nnz, sparse
using Logging: Logging, NullLogger, with_logger
using Statistics: Statistics, mean, median, std
using Graphs: Graphs, SimpleGraph, add_edge!, connected_components,
    degree, dst, edges, gdistances, neighbors, nv, src
import JSON3
import SHA
using StatsFuns: binomccdf, log1pexp, logistic
import PowerIO

# The published schema's own `$id`, stamped into `meta.$schema` on write. The
# path this used to stamp (`/schema/bmopf.json`) no longer exists upstream, so
# the URI resolved to nothing. `_SPEC_VERSIONS` still accepts it on read.
const _BMOPF_SCHEMA_URI =
    "https://raw.githubusercontent.com/frederikgeth/bmopf-report/main/" *
    "draft_schema_and_networks/draft_bmopf_schema.json"

# Package version, read once at load time from the Project.toml.
const _BMOPFTOOLS_VERSION = string(pkgversion(BMOPFTools))

"""
    COMPONENT_COLLECTIONS

Canonical tuple of top-level component collections — the keys of `net` that hold
a string-keyed dict of named component instances placed in the network
(`net["load"]["ld1"]`, `net["dc_bus"]["d1"]`, …).

This is the single source of truth for any function that must iterate every
component type. Generic loops should use it (as
`BMOPFTools.COMPONENT_COLLECTIONS`; it is module-internal, like
`TRANSFORMER_SUBTYPES`) rather than repeating the tuple inline, so a new
component type flows through IO, validation and analysis for free. Current
consumers: `each_terminal_array`, `_any_component_has_ts_ref` and `get_snapshot`
— which each used to keep their own inline list, and had already drifted apart.

**Adding a component type:** add its schema key here. Nothing else needs to
change. `test/registry_tests.jl` fails CI if a schema key is neither registered
here nor listed as a known non-component, and also if this tuple names a type the
schema no longer defines.

Deliberately *not* component collections:

| key | why |
|:--|:--|
| `transformer` | subtype-dispatched via `TRANSFORMER_SUBTYPES`; `net["transformer"]` is keyed by subtype, not by instance |
| `linecode`, `wire_data`, `line_geometry` | shared catalogs referenced *by* components; they define no terminals of their own |
| `time_series` | data store keyed by series id |
| `name`, `meta`, `extras`, `terminal_conventions` | scalars and document metadata |

See also `TS_COMPONENT_COLLECTIONS` for the time-series-capable subset.
"""
const COMPONENT_COLLECTIONS = (
    "bus", "line", "load", "generator", "voltage_source",
    "shunt", "switch", "ibr", "capacitor", "control_profile",
    "dc_bus", "dc_branch", "dc_grounding", "dc_load", "dc_source",
)

"""
    TS_COMPONENT_COLLECTIONS

Subset of `COMPONENT_COLLECTIONS` whose instances may carry a
`"time_series"` sub-dict that `get_snapshot` can actually materialize. Consumed
by `_any_component_has_ts_ref` (which decides whether a network counts as a
time-series network) and by `get_snapshot` (which resolves the references).

Currently this is every component collection except `control_profile`.

!!! note "Why control_profile is excluded"
    A control profile's scalable quantities (`volt_var.breakpoints`, `q_limits`,
    …) are nested *inside* control-law sub-objects, but `_resolve_component_ts!`
    only scales top-level numeric or vector params on a component. A
    `time_series` reference on a control profile therefore has no top-level value
    to scale, and resolving it would throw rather than materialize a snapshot.

    Including `control_profile` here is the natural fix once the resolver grows
    nested-path support (e.g. a `"volt_var.breakpoints"` key); until then it is
    held out deliberately, and a control-profile time-series reference is ignored
    exactly as it was before the registry existed.

`transformer` is absent for a different reason: it is not in
`COMPONENT_COLLECTIONS` at all. Its time-series references *are* resolved,
by a dedicated subtype-aware pass in `get_snapshot` and `_any_component_has_ts_ref`.
"""
const TS_COMPONENT_COLLECTIONS =
    Tuple(c for c in COMPONENT_COLLECTIONS if c != "control_profile")

# Canonical list of transformer subtype keys under `net["transformer"][subtype]`.
# Generic loops that iterate every subtype should use this constant (visible to
# the OPF extension as `BMOPFTools.TRANSFORMER_SUBTYPES`) rather than repeating
# the tuple inline, so new subtypes flow through analysis/validation/IO for free.
# Sites that are genuinely subtype-specific (constraint dispatch, terminal arity,
# allowed-field lists, per-unit base selection, vector-group notation, Yprim
# builders) must still be edited by hand when a subtype is added.
const TRANSFORMER_SUBTYPES =
    ("single_phase", "center_tap", "wye_delta", "delta_wye",
     "single_phase_autotransformer", "open_delta_regulator", "n_winding")

# Subtypes whose data is a winding-indexed list (`windings = [{bus, …}, …]`)
# rather than the two-bus `bus_from`/`bus_to` shape. These are handled by a
# fully independent code path (see `src/io/nwinding.jl` and
# `ext/BMOPFOpfExt/nwinding.jl`); generic loops over `TRANSFORMER_SUBTYPES` that
# assume the two-bus shape must branch on membership here and route to the
# n-winding helpers (or skip).
const WINDING_LIST_SUBTYPES = ("n_winding",)

# Transformer subtypes that do NOT galvanically isolate their two sides. The
# autotransformer ties from- and to-sides through a shared common winding/neutral
# and the open-delta regulator passes the shared phase straight through; both are
# tap-only, same-voltage-level devices, so their `bus_from`/`bus_to` stay in one
# galvanic zone. The remaining subtypes are true galvanic separations. Used by
# the galvanic-zone/island partitioning so regulators don't spuriously split a
# zone (and orphan it from its voltage reference).
const GALVANIC_CONTINUOUS_SUBTYPES =
    ("single_phase_autotransformer", "open_delta_regulator")

"""
    _xfmr_from_to_buses(subtype, t) -> (from::Vector{String}, to::Vector{String})

The "from" and "to" bus references of a transformer, unifying the two-bus and
winding-list (`n_winding`) shapes so generic downstream / connectivity loops can
handle both. Two-bus subtypes → `([bus_from], [bus_to])`; `n_winding` →
winding 1's bus as the from side and every other winding's bus as the to side.
Absent references drop out (empty vectors).
"""
function _xfmr_from_to_buses(subtype, t)::Tuple{Vector{String},Vector{String}}
    if subtype in WINDING_LIST_SUBTYPES
        ws = _nw_windings(t)
        isempty(ws) && return (String[], String[])
        return (isempty(ws[1].bus) ? String[] : String[ws[1].bus],
                String[w.bus for w in ws[2:end] if !isempty(w.bus)])
    end
    f  = get(t, "bus_from", nothing)
    tt = get(t, "bus_to",   nothing)
    (f  isa AbstractString ? String[f]  : String[],
     tt isa AbstractString ? String[tt] : String[])
end

# ---------------------------------------------------------------------------
# Finding — the one struct in the library.
# Everything network-related stays as Dict{String,Any}; findings are outputs
# that need stable structure for rendering and programmatic use.
# ---------------------------------------------------------------------------

"""
    Severity

Severity level for a [`Finding`](@ref).

- `ERROR`: the case, result, or relation is certainly wrong or undefined as
  stated; do not rely on the affected claim.
- `WARNING`: needs your judgment. A heuristic says something is likely wrong,
  the package changed or did not enforce part of the input, or a check that
  applies could not reach a conclusion.
- `INFO`: true and expected, such as context, provenance, or a check that does
  not apply to this case.

Severity does not stop a function by itself. The
[finding-code reference](@ref finding-severity) gives the rules for assigning
a severity.
"""
@enum Severity ERROR WARNING INFO

"""
    Finding

A single diagnostic finding produced by any analysis or validation pass.

# Fields
- `severity`       — `ERROR`, `WARNING`, or `INFO`
- `code`           — stable dot-separated identifier, e.g. `"E.VOLT.LINE_CROSSING"`.
                     Use these for programmatic filtering; do not match on `message`.
- `section`        — which report section produced this, e.g. `:voltage_levels`
- `component_type` — `:bus`, `:line`, `:load`, `:transformer`, `:network`, etc.
- `component_id`   — the dict key of the affected component, or `nothing` for
                     network-level findings
- `message`        — human-readable description
- `detail`         — optional machine-readable metadata (actual vs expected
                     values, timestamps, etc.) for renderer and downstream use
"""
struct Finding
    severity::Severity
    code::String
    section::Symbol
    component_type::Symbol
    component_id::Union{String,Nothing}
    message::String
    detail::Union{Dict{String,Any},Nothing}
end

# Convenience constructors — detail is optional
Finding(sev, code, section, ctype, cid, msg) =
    Finding(sev, code, section, ctype, cid, msg, nothing)

"""
    SummaryReport

Assembled output of [`analyze`](@ref). Holds all section result dicts and
the complete finding log. Passed to [`render`](@ref) for output.

`results` maps section name → analysis output dict. Renderers walk this
structure; the keys are stable across versions.
"""
struct SummaryReport
    network_name::Union{String,Nothing}
    generated_at::DateTime
    results::Dict{Symbol,Dict{String,Any}}
    findings::Vector{Finding}
end

"""
    SolutionReport

Output of [`profile_solution`](@ref). Holds the network name, result metadata,
per-check summary dicts, and the complete finding log for the solution profile.
Pass to [`render_solution`](@ref) for Markdown output.
"""
struct SolutionReport
    network_name::Union{String,Nothing}
    generated_at::DateTime
    result_meta::Dict{String,Any}   # termination_status, objective, solve_time
    results::Dict{Symbol,Dict{String,Any}}
    findings::Vector{Finding}
end

# The name a report shows for `net`: a non-empty top-level `name`, else a
# non-empty `meta.title`, else `nothing` (the renderers then say "Unnamed
# Network"). The result is stored as `network_name`.
function _network_display_name(net::AbstractDict)
    name = get(net, "name", nothing)
    name isa AbstractString && !isempty(strip(name)) && return String(name)
    meta = get(net, "meta", nothing)
    title = meta isa AbstractDict ? get(meta, "title", nothing) : nothing
    title isa AbstractString && !isempty(strip(title)) && return String(title)
    return nothing
end

errors(r::SolutionReport)   = errors(r.findings)
warnings(r::SolutionReport) = warnings(r.findings)
infos(r::SolutionReport)    = infos(r.findings)

# ---------------------------------------------------------------------------
# Accessors on Finding collections
# ---------------------------------------------------------------------------

"""
    errors(findings::Vector{Finding}) -> Vector{Finding}
    errors(report::SummaryReport) -> Vector{Finding}

The subset of findings with `ERROR` severity. See also [`warnings`](@ref),
[`infos`](@ref).
"""
errors(fs::Vector{Finding})   = filter(f -> f.severity == ERROR,   fs)

"""
    warnings(findings::Vector{Finding}) -> Vector{Finding}
    warnings(report::SummaryReport) -> Vector{Finding}

The subset of findings with `WARNING` severity. See also [`errors`](@ref),
[`infos`](@ref).
"""
warnings(fs::Vector{Finding}) = filter(f -> f.severity == WARNING, fs)

"""
    infos(findings::Vector{Finding}) -> Vector{Finding}
    infos(report::SummaryReport) -> Vector{Finding}

The subset of findings with `INFO` severity. See also [`errors`](@ref),
[`warnings`](@ref).
"""
infos(fs::Vector{Finding})    = filter(f -> f.severity == INFO,    fs)

errors(r::SummaryReport)   = errors(r.findings)
warnings(r::SummaryReport) = warnings(r.findings)
infos(r::SummaryReport)    = infos(r.findings)

@doc "Finding severity: certainly wrong or undefined as stated; do not rely on the affected claim. See [`Severity`](@ref)." ERROR
@doc "Finding severity: needs your judgment (likely wrong, input changed or not enforced, or check indeterminate). See [`Severity`](@ref)." WARNING
@doc "Finding severity: true and expected context, provenance, or a check that does not apply. See [`Severity`](@ref)." INFO

# ---------------------------------------------------------------------------
# Terminal-name conventions
# ---------------------------------------------------------------------------

"""
    TerminalRoles

Resolved case-wide classification of terminal-name labels into `phase`,
`neutral` and `earth` roles (see [`_terminal_roles`](@ref)). `inferred` is
`true` when the roles were derived from the naming convention because the case
carried no explicit `terminal_conventions` block, and `false` when they were
read from that block.
"""
struct TerminalRoles
    phase::Set{String}
    neutral::Set{String}
    earth::Set{String}
    inferred::Bool
end

# Terminal-name label treated as neutral by the fallback naming convention
# (case-insensitive `"n"`/`"N"`, plus reserved import return `"n_ref"`). This is the definition of the guess we
# make when a case declares no `terminal_conventions`.
_is_convention_neutral(name) = lowercase(string(name)) in ("n", _GROUNDED_REFERENCE_LABEL)

# Label from_dss gives a materialized OpenDSS node-0 return (PSK-000002). It is
# classified as a neutral-role label, but when it is also perfectly grounded at
# its bus it is the mathematical reference, not a conductor neutral.
const _GROUNDED_REFERENCE_LABEL = "n_ref"

"""True when terminal `t` of `bus` is the perfectly grounded node-0 return."""
_is_grounded_reference(bus, t) = bus isa AbstractDict &&
    string(t) == _GROUNDED_REFERENCE_LABEL &&
    (g = get(bus, "perfectly_grounded_terminals", nothing);
     g isa AbstractVector && any(x -> string(x) == string(t), g))

"""Neutral-role terminals of `bus` that are conductor neutrals (grounded node-0 returns excluded)."""
_conductor_neutrals(bus, neutral_labels) =
    [t for t in get(bus, "terminal_names", String[])
     if t in neutral_labels && !_is_grounded_reference(bus, t)]

# The neutral among `names` of `bus`: the first one that `is_neutral` accepts, but the
# grounded node-0 return only where the bus has no conductor neutral.
function _bus_neutral_label(is_neutral, bus, names)::Union{String,Nothing}
    reference = nothing
    for name in names
        is_neutral(name) || continue
        _is_grounded_reference(bus, name) || return string(name)
        reference = string(name)
    end
    return reference
end

"""
    _bus_phase_terminals(roles, bus, neutral) -> Vector{String}

The phase conductors of `bus`, in the order the bus lists them: every terminal
except `neutral`, those with an earth role, and the perfectly grounded node-0
return `n_ref` ([`_is_grounded_reference`](@ref)), unless the case declares that
label a phase. An `n_ref` that is not perfectly grounded is a conductor like any
other. The per-phase limit arrays have one entry for each of these terminals, and the
pair arrays one for each pair. Every place that needs the phases of a bus takes them
from here.
"""
function _bus_phase_terminals(roles::TerminalRoles, bus, neutral)
    names = get(bus, "terminal_names", String[])
    names isa AbstractVector || return String[]
    return String[t for t in Iterators.map(string, names) if t != neutral && !(t in roles.earth) &&
                  !(_is_grounded_reference(bus, t) && !(t in roles.phase))]
end

# The roles for `_bus_phase_terminals`, which reads declared ones only. Without a
# declaration, or with a malformed one, which validation reports, there are none: then
# only the neutral and the grounded return are not phases.
_roles_or_none(net) = something(haskey(net, "terminal_conventions") ? _terminal_roles_or_nothing(net) : nothing,
    TerminalRoles(Set{String}(), Set{String}(), Set{String}(), true))

"""True when terminal label `t` is classified only as a neutral or earth return."""
_return_only_label(t, roles) = t isa AbstractString && !(t in roles.phase) &&
    (t in roles.neutral || t in roles.earth)

"""
    _neutral_only_branch(branch, roles) -> Bool

True when a line or switch maps only neutral- or earth-role terminals at both
ends, for example a primary-to-secondary neutral bond `["4"] => ["4"]` under
`terminal_conventions.neutral = ["4"]`. Such a branch carries no phase
conductor between its buses. Pass roles from `_index_roles(net)`; `nothing`, malformed maps, and labels with
no role or with a phase role keep the branch phase-carrying.
"""
function _neutral_only_branch(branch, roles)::Bool
    (roles isa TerminalRoles && branch isa AbstractDict) || return false
    for key in ("terminal_map_from", "terminal_map_to")
        tm = get(branch, key, nothing)
        tm isa AbstractVector && !isempty(tm) || return false
        all(t -> _return_only_label(t, roles), tm) || return false
    end
    true
end

"""
    _terminal_roles(net) -> TerminalRoles

Resolve the case-wide terminal-role classification for an AC network.

If `net["terminal_conventions"]` is present it is authoritative: the `phase`,
`neutral` and `earth` label lists are taken verbatim (matched exactly, including
case). Otherwise the roles are **inferred** from every bus's `terminal_names`
using the naming convention (`"n"`/`"N"` → neutral, everything else → phase, no
earth) and the returned value is flagged `inferred=true` — which
`W.CONV.TERMINAL_ROLES_INFERRED` reports during validation.

`dc_bus` terminals are out of scope (DC carries its own pole roles) and are not
scanned.
Malformed explicit blocks or non-string-array role lists throw `ArgumentError`;
they are not an invitation to infer a different declaration. Read-only domain
validation reports `E.CONV.DECLARATION_INVALID` on the original input instead.
"""
function _terminal_roles(net::Dict{String,Any})::TerminalRoles
    tc = get(net, "terminal_conventions", nothing)
    if haskey(net,"terminal_conventions")
        tc isa AbstractDict || throw(ArgumentError("terminal_conventions must be an object"))
        for role in ("phase","neutral","earth")
            labels = get(tc,role,String[])
            labels isa AbstractVector && all(t -> t isa AbstractString,labels) ||
                throw(ArgumentError("terminal_conventions.$role must be an array of strings"))
        end
        strs(k) = Set{String}(get(tc, k, String[]))
        return TerminalRoles(strs("phase"), strs("neutral"), strs("earth"), false)
    end
    phase = Set{String}()
    neutral = Set{String}()
    for (_, bus) in get(net, "bus", Dict())
        bus isa Dict || continue
        for t in get(bus, "terminal_names", String[])
            s = string(t)
            push!(_is_convention_neutral(s) ? neutral : phase, s)
        end
    end
    TerminalRoles(phase, neutral, Set{String}(), true)
end

"""
    _declared_bus_neutral(roles, bus) -> Union{String,Nothing}

The neutral terminal of `bus` under the case's resolved terminal `roles`:

1. the bus's explicit `neutral_terminal` field, when it has one;
2. otherwise, when the case **declares** `terminal_conventions`, the bus
   terminal carrying a declared neutral label — and none if it has none. A
   conductor neutral goes before the grounded return `n_ref`. The
   declaration is authoritative: a conductor declared as a phase is not a
   neutral because of its name;
3. otherwise (roles inferred), the naming convention of
   [`_neutral_terminal`](@ref).
"""
function _declared_bus_neutral(roles::TerminalRoles, bus)
    bus isa Dict{String,Any} || return nothing
    explicit = get(bus, "neutral_terminal", nothing)
    explicit isa String && return explicit
    # An explicit `nothing` is the materialized "this bus has no neutral".
    haskey(bus, "neutral_terminal") && explicit === nothing && return nothing
    # A malformed terminal list (not a list of strings) is another check's
    # finding; here it simply yields no neutral.
    names = get(bus, "terminal_names", String[])
    (names isa AbstractVector && all(t -> t isa AbstractString, names)) || return nothing
    roles.inferred && return _neutral_terminal(bus)
    return _neutral_terminal(bus, roles.neutral)
end

"""
    _sequence_phase_terminals(roles, bus) -> Vector{String}

The terminals of `bus` that are PHASE conductors ([`_bus_phase_terminals`](@ref)), with
the neutral from [`_declared_bus_neutral`](@ref). Sequence and unbalance limits
are defined over exactly these when there are three of them. Preflight, the
OPF builder and the solution verifier all take the phase set from here, so a
limit cannot be applied by one and skipped by another. This is the set of phases;
the order in which the positive and negative sequence take them comes from
`_SequenceOrder`.
"""
function _sequence_phase_terminals(roles::TerminalRoles, bus)
    bus isa Dict{String,Any} || return String[]
    names = get(bus, "terminal_names", String[])
    (names isa AbstractVector && all(t -> t isa AbstractString, names)) || return String[]
    return _bus_phase_terminals(roles, bus, _declared_bus_neutral(roles, bus))
end

"""
    _line_angle_phase_test(net) -> (bus, terminal) -> Bool

A predicate, built once per case, for whether a line conductor's terminal is a
**phase** conductor whose angle a `va_diff_min`/`va_diff_max` window may bound.
Neutral and protective-earth conductors are not: a neutral voltage is a small
residual with no operating angle, and an earth conductor sits at or near zero
volts, where an angle is undefined. The OPF builder and the post-solve
validator share this test so they bound the same conductors.
"""
function _line_angle_phase_test(net)
    net isa Dict{String,Any} || return (bus, terminal) -> true
    roles = _terminal_roles(net)
    buses = get(net, "bus", Dict())
    bus_neutral = Dict{String,Union{String,Nothing}}()
    function is_phase(bus, terminal)
        t = string(terminal)
        (t in roles.neutral || t in roles.earth) && return false
        nt = get!(bus_neutral, string(bus)) do
            _declared_bus_neutral(roles, get(buses, bus, nothing))
        end
        return t != nt
    end
    return is_phase
end

"""
    _neutral_labels(net) -> Set{String}

The set of terminal-name labels that denote a neutral conductor for this case,
from the resolved [`TerminalRoles`](@ref). Pass this to the terminal-map helpers
(`_neutral_terminal`, `_neutral_pos`, `_phase_positions`, …) so they resolve the
neutral by the case's declared label(s) rather than the hard-wired `"n"` guess.
"""
_neutral_labels(net::Dict{String,Any})::Set{String} = _terminal_roles(net).neutral

"""
    _earth_labels(net) -> Set{String}

The terminal-name labels the case declares as protective earth (empty when the
case declares no `terminal_conventions`, or they cannot be resolved). A
protective-earth conductor is neither a phase nor the neutral, so it has no
entry in the per-phase bound arrays (`v_min`/`v_max`, `vpn_*`), forms no phase
pair (`vpp_*`, `va_diff_*`) and is not part of a symmetrical-component
transform. [`_bus_phase_terminals`](@ref) lists the phases of a bus.
"""
function _earth_labels(net)::Set{String}
    roles = try
        _terminal_roles(net)
    catch err
        err isa InterruptException && rethrow()
        nothing
    end
    roles === nothing ? Set{String}() : roles.earth
end

"""
    _return_label_predicate(net) -> (label, fallback_neutral) -> Bool

Classify a terminal-map label as a return (neutral or earth) conductor with the
case's resolved terminal roles; a label that also carries a phase role is not a
return. Without a declaration the naming convention also applies to map
labels. When the declaration is malformed (`_index_roles(net) === nothing`),
fall back to the naming convention: the map's first convention neutral
(`fallback_neutral`, from `_neutral_terminal(map)`) or any `"n"`/`"N"` label.
`fallback_neutral` is read only in that malformed-declaration case; with
resolved roles it is ignored.
"""
_return_label_predicate(net::Dict{String,Any}) = _return_label_predicate(_index_roles(net))
function _return_label_predicate(roles::Union{Nothing,TerminalRoles})
    roles === nothing && return (t, nt) -> t == nt || lowercase(t) == "n"
    returns = setdiff(union(roles.neutral, roles.earth), roles.phase)
    # Inferred roles only see bus labels; keep the naming convention for maps.
    roles.inferred ? (t, _) -> t in returns || _is_convention_neutral(t) : (t, _) -> t in returns
end

"""
    _terminal_conventions_dict(net) -> Dict{String,Any}

Build an exportable `terminal_conventions` block for `net`. If the case already
declares one it is returned verbatim (sorted for a stable serialization);
otherwise the roles are inferred from the naming convention and promoted to an
explicit block (`phase`/`neutral` populated from the bus terminal names, `earth`
empty). Used by `from_dss` to record the convention it knows at ingest and by
`write_bmopf` to guarantee the field is always exported.
"""
function _terminal_conventions_dict(net::Dict{String,Any})::Dict{String,Any}
    roles = _terminal_roles(net)
    Dict{String,Any}(
        "phase"   => sort!(collect(roles.phase)),
        "neutral" => sort!(collect(roles.neutral)),
        "earth"   => sort!(collect(roles.earth)),
    )
end

"""
    _materialize_terminal_roles!(net) -> net

Stamp each AC bus with a derived `neutral_terminal` field resolved from the
case's [`TerminalRoles`](@ref), so the per-bus `_neutral_terminal(bus)` accessor
returns the right terminal even when the case declares a non-`"n"` neutral label
via `terminal_conventions`. This is an in-memory convenience only — the field is
stripped on write (see `write_bmopf`) since it is re-derivable from the exported
`terminal_conventions`.

Under declared roles every bus is stamped: with its declared neutral terminal,
or with `nothing` when it has none, so the naming fallback (`"n"`) can never
turn a conductor the case declares a phase into the neutral. A bus that
resolves to more than one neutral terminal keeps only the first (the redundancy
is reported as `W.CONV.MULTIPLE_NEUTRALS` during validation). Buses that already
carry a string `neutral_terminal` are left as-is; a `nothing` marker is derived,
so it is recomputed (a bus edited to gain a neutral after parsing gets it).
"""
function _materialize_terminal_roles!(net::Dict{String,Any})
    roles = _terminal_roles(net)
    # Only stamp when the case declares its convention: with no declaration the
    # neutral label is the `"n"` naming convention, which `_neutral_terminal`
    # already resolves per-bus, so stamping would only pollute bus dicts.
    roles.inferred && return net
    for (_, bus) in get(net, "bus", Dict())
        bus isa Dict || continue
        get(bus, "neutral_terminal", nothing) isa String && continue
        names = get(bus, "terminal_names", nothing)
        names isa AbstractVector || continue
        bus["neutral_terminal"] = _neutral_terminal(bus, roles.neutral)
    end
    net
end

"""
    _materialize_roles_if_valid!(net) -> net

[`_materialize_terminal_roles!`](@ref) on a network the caller owns (a working
copy), leaving it unchanged when the declaration is malformed, which validation
reports instead of throwing.
"""
function _materialize_roles_if_valid!(net::Dict{String,Any})
    try
        _materialize_terminal_roles!(net)
    catch err
        err isa ArgumentError || rethrow()
    end
    net
end

"""
    _with_materialized_roles(net) -> Dict{String,Any}

`net` itself when its per-bus neutrals need no stamping (roles inferred, every
bus already carrying a string neutral, or a malformed declaration that validation
reports); otherwise a copy whose bus records are stamped (or re-derived) by
[`_materialize_terminal_roles!`](@ref). The input is never mutated. Used by entry
points that accept a network that did not pass through `parse_bmopf`.
"""
function _with_materialized_roles(net::Dict{String,Any})::Dict{String,Any}
    haskey(net, "terminal_conventions") || return net
    buses = get(net, "bus", nothing)
    buses isa AbstractDict || return net
    all(b -> !(b isa AbstractDict) || get(b, "neutral_terminal", nothing) isa String,
        values(buses)) && return net
    view = copy(net)
    view["bus"] = Dict{String,Any}(k => (b isa Dict ? copy(b) : b) for (k, b) in buses)
    try
        _materialize_terminal_roles!(view)
    catch err
        # A malformed declaration is reported by validation
        # (`E.CONV.DECLARATION_INVALID`) on the original input.
        err isa ArgumentError || rethrow()
        return net
    end
end

"""
    _neutral_terminal(bus[, neutral_labels]) -> Union{String,Nothing}
    _neutral_terminal(names[, neutral_labels]) -> Union{String,Nothing}

Identify the neutral terminal of a bus (or of a terminal-name/`terminal_map`
vector). For a bus without `neutral_labels`, the explicit `neutral_terminal` field is
checked first (materialized from `terminal_conventions` at ingest). A bus that has a
conductor neutral and the perfectly grounded return `n_ref` has the former as its
neutral, whatever their order; a name list alone does not show the grounding, so
there the first label wins. Otherwise, when a
`neutral_labels` set is supplied (typically `_neutral_labels(net)`), a terminal
whose label is in that set is the neutral; when it is omitted, the fallback
naming convention applies — a terminal named `"n"`/`"N"` or the reserved import return `"n_ref"` is a return.
Returns `nothing` if no neutral can be identified.

The OpenDSS numeric convention `["1","2","3","4"]` is resolved at import time by
`from_dss` (remapped to `["a","b","c","n"]`) rather than here.
"""
function _neutral_terminal(bus::Dict{String,Any})::Union{String,Nothing}
    nt = get(bus, "neutral_terminal", nothing)
    nt isa String && return nt
    # An explicit `nothing` is the materialized "this bus has no neutral" under
    # declared terminal roles; do not fall back to the naming convention.
    haskey(bus, "neutral_terminal") && return nothing
    _bus_neutral_label(_is_convention_neutral, bus, get(bus, "terminal_names", String[]))
end

_neutral_terminal(bus::AbstractDict, neutral_labels)::Union{String,Nothing} =
    _bus_neutral_label(t -> string(t) in neutral_labels, bus, get(bus, "terminal_names", String[]))

function _neutral_terminal(names::AbstractVector)::Union{String,Nothing}
    for nm in names
        _is_convention_neutral(nm) && return string(nm)
    end
    nothing
end

function _neutral_terminal(names::AbstractVector, neutral_labels)::Union{String,Nothing}
    for nm in names
        string(nm) in neutral_labels && return string(nm)
    end
    nothing
end

"""
    _neutral_pos(terminal_map[, neutral_labels]) -> Union{Int,Nothing}

Return the 1-based position of the neutral terminal in `terminal_map`,
or `nothing` if none is identified. See [`_neutral_terminal`](@ref) for how
`neutral_labels` selects the resolution strategy.
"""
function _neutral_pos(terminal_map::AbstractVector)::Union{Int,Nothing}
    nt = _neutral_terminal(terminal_map)
    nt === nothing && return nothing
    findfirst(==(nt), string.(terminal_map))
end

function _neutral_pos(terminal_map::AbstractVector, neutral_labels)::Union{Int,Nothing}
    nt = _neutral_terminal(terminal_map, neutral_labels)
    nt === nothing && return nothing
    findfirst(==(nt), string.(terminal_map))
end

"""
    _phase_positions(terminal_map[, neutral_labels]) -> Vector{Int}

Return the 1-based positions of the non-neutral conductors in `terminal_map`.
"""
function _phase_positions(terminal_map::AbstractVector)::Vector{Int}
    [k for k in eachindex(terminal_map) if !_is_convention_neutral(terminal_map[k])]
end

function _phase_positions(terminal_map::AbstractVector, neutral_labels)::Vector{Int}
    [k for k in eachindex(terminal_map) if !(string(terminal_map[k]) in neutral_labels)]
end

"""
    _infer_ibr_topology(terminal_map) -> String

Infer an IBR/STATCOM topology from its terminal map by NEUTRAL PRESENCE and
phase count (not terminal count alone), matching the `_IBR_ARITY` contract:

  * a neutral terminal present → `SINGLE_PHASE` (2 terminals) or `FOUR_LEG` (≥3);
  * no neutral                 → `THREE_LEG` (≥3 terminals, a delta / 3-wire
    connection) or `SINGLE_PHASE` (a phase-to-phase pair).

Counting terminals alone mislabels a 3-wire delta `[a,b,c]` as `FOUR_LEG`.
"""
function _infer_ibr_topology(terminal_map::AbstractVector)::String
    _infer_ibr_topology(terminal_map, _neutral_terminal(terminal_map))
end

function _infer_ibr_topology(terminal_map::AbstractVector, neutral_labels)::String
    _infer_ibr_topology(terminal_map, _neutral_terminal(terminal_map, neutral_labels))
end

function _infer_ibr_topology(terminal_map::AbstractVector,
                             neutral::Union{String,Nothing})::String
    n = length(terminal_map)
    if neutral !== nothing
        return n <= 2 ? "SINGLE_PHASE" : "FOUR_LEG"
    end
    n >= 3 ? "THREE_LEG" : "SINGLE_PHASE"
end

"""
    _ibr_phase_count(topology, terminal_map) -> (n_phase::Int, has_neutral::Bool)

Number of coils (one P/Q bound entry each) and whether a neutral conductor is
present for an IBR, given its `topology` and terminal map. It matches the OPF
stamp (`ext/BMOPFOpfExt/ibr.jl`): `THREE_LEG` has one coil per cyclic terminal
pair and no neutral, so a two-terminal map is one coil
([`_three_leg_coil_pairs`](@ref)); `SINGLE_PHASE` one coil (with a return when
≥2 terminals); `FOUR_LEG` one per non-neutral phase plus a neutral.
"""
function _ibr_phase_count(topology, terminal_map::AbstractVector)::Tuple{Int,Bool}
    n = length(terminal_map)
    topology == "THREE_LEG"    && return (length(_three_leg_coil_pairs(n)), false)
    topology == "SINGLE_PHASE" && return (1, n >= 2)
    return (max(n - 1, 0), true)   # FOUR_LEG (and unknown → default)
end

"""
    _xfmr_winding_pairs(terminal_map) -> Vector{Tuple{Int,Union{Int,Nothing}}}

Winding terminal pairs `(p, q)` for one side of a single-phase transformer /
autotransformer, where each winding spans the terminal voltage `V_p − V_q`:

- **two terminals** (`["a","n"]`, `["a","b"]`, `["n","a"]`): a single winding
  across the pair, oriented by order, `p` = the first terminal and `q` = the
  second; `["n","a"]` is a polarity-reversed coil;
- **line-to-neutral** (more than two terminals, one named `"n"`): one
  phase→neutral winding per phase conductor, all sharing the neutral position `q`;
- otherwise (no neutral, ≠ 2 terminals): phase→ground windings (`q = nothing`,
  the implicit zero reference).

This lets the builders treat both `["1","n"]` (L-N) and `["1","2"]` (L-L) maps
uniformly — the return current always closes at `q`.
"""
function _xfmr_winding_pairs(terminal_map::AbstractVector)::Vector{Tuple{Int,Union{Int,Nothing}}}
    _xfmr_winding_pairs(terminal_map, _neutral_pos(terminal_map))
end

function _xfmr_winding_pairs(terminal_map::AbstractVector,
                             neutral_labels)::Vector{Tuple{Int,Union{Int,Nothing}}}
    _xfmr_winding_pairs(terminal_map, _neutral_pos(terminal_map, neutral_labels))
end

function _xfmr_winding_pairs(terminal_map::AbstractVector,
                             np::Union{Int,Nothing})::Vector{Tuple{Int,Union{Int,Nothing}}}
    phases = [k for k in eachindex(terminal_map) if k != np]
    # A two-terminal coil is oriented by terminal order: first minus second.
    # `["n","a"]` is a polarity-reversed coil (OpenDSS `bus.4.1`), dotted at n.
    length(terminal_map) == 2 && return [(1, 2)]
    if np !== nothing
        return [(p, np) for p in phases]
    elseif length(terminal_map) == 2
        return [(1, 2)]
    else
        return [(p, nothing) for p in phases]
    end
end

"""
    _xfmr_return_pos(terminal_map[, neutral_labels]) -> Union{Int,Nothing}

Position of the shared return terminal of one side of a `single_phase` unit,
where `r/x_neutral` grounds it. A two-terminal map with a neutral is one coil
oriented by terminal order, so its return is the second terminal: for a
polarity-reversed `["n","a"]` that is `a`, as OpenDSS's `rneut` grounds the
second conductor of `bus.4.1`. Otherwise it is the neutral position.
"""
function _xfmr_return_pos(terminal_map::AbstractVector, labels...)
    np = _neutral_pos(terminal_map, labels...)
    np !== nothing && length(terminal_map) == 2 ? 2 : np
end

"""
    _xfmr_neutral_grounding(xfmr, side) -> Union{Nothing,Symbol,ComplexF64}

Read the internal winding-neutral grounding of one side (`"from"` or `"to"`)
of a two-winding transformer record from `r_neutral_<side>` and
`x_neutral_<side>` (ohms, OpenDSS `rneut`/`xneut`):

- both fields absent: `nothing`, no grounding branch (the neutral floats
  unless the network grounds it);
- an explicit zero impedance, `R_n = X_n = 0` (a missing partner field reads
  as 0): `:solid`, a solid connection of the side's return terminal to earth.
  It is the limit of the branch as the impedance goes to zero: the terminal
  voltage goes to 0 while the earth current stays finite;
- otherwise the branch admittance `y_n = 1/(R_n + jX_n)`.

Every reader of the fields (OPF builders, Ybus primitives and assembly, result
writer, grounding analysis) calls this, so zero means the same everywhere.
"""
function _xfmr_neutral_grounding(xfmr, side::AbstractString)
    rk = "r_neutral_$side"; xk = "x_neutral_$side"
    (haskey(xfmr, rk) || haskey(xfmr, xk)) || return nothing
    rn = Float64(get(xfmr, rk, 0.0)); xn = Float64(get(xfmr, xk, 0.0))
    rn == 0.0 && xn == 0.0 && return :solid
    return inv(complex(rn, xn))
end

"""
    _xfmr_neutral_grounding_issues(xfmr, subtype[, neutral_labels]) -> Vector

The `r/x_neutral` fields of one transformer record that no builder can honor,
one entry `(side, reason, fields)` per side or winding. The OPF build, the
admittance primitives and validation (`E.DOM.XFMR_NEUTRAL_UNSUPPORTED`) all
read this, so a case is accepted or refused the same way everywhere:

- `:unsupported_subtype`: regulators and `n_winding` units have no internal
  grounding branch. Ground the neutral with an explicit shunt or a perfectly
  grounded terminal; `from_dss` does this for imported `n_winding` units.
- `:delta_side`: a finite impedance on the delta side of `wye_delta` or
  `delta_wye`, which has no neutral.
- `:no_neutral_terminal`: a finite impedance on a side whose map has no
  shared return terminal (`_xfmr_return_pos` for `single_phase`, the wye
  neutral otherwise).

An explicit zero (a solid ground) on a side without a neutral is accepted:
its coils already return to ground, so it changes nothing, as in OpenDSS.
`neutral_labels` are the case's neutral labels (`_neutral_labels(net)`);
without them the naming convention identifies the neutral.
"""
function _xfmr_neutral_grounding_issues(xfmr, subtype::AbstractString, labels...)
    out = NamedTuple{(:side, :reason, :fields),Tuple{String,Symbol,Vector{String}}}[]
    xfmr isa AbstractDict || return out
    present(side) = String[k for k in ("r_neutral_$side", "x_neutral_$side") if haskey(xfmr, k)]
    if subtype in ("single_phase_autotransformer", "open_delta_regulator", "n_winding")
        for side in ("from", "to")
            f = present(side)
            isempty(f) || push!(out, (side=side, reason=:unsupported_subtype, fields=f))
        end
        ws = subtype == "n_winding" ? get(xfmr, "windings", nothing) : nothing
        if ws isa AbstractVector
            for (k, w) in enumerate(ws)
                w isa AbstractDict || continue
                f = String["windings[$k].$key" for key in ("r_neutral", "x_neutral") if haskey(w, key)]
                isempty(f) || push!(out, (side="winding $k", reason=:unsupported_subtype, fields=f))
            end
        end
        return out
    end
    # A center_tap always has both returns (HV neutral, LV center tap).
    subtype in ("single_phase", "wye_delta", "delta_wye") || return out
    for side in ("from", "to")
        f = present(side)
        isempty(f) || all(k -> xfmr[k] isa Real, f) || continue   # schema reports the type
        _xfmr_neutral_grounding(xfmr, side) isa Complex || continue
        tm = get(xfmr, "terminal_map_$side", nothing)
        tm isa AbstractVector || continue
        reason = if subtype == "single_phase"
            _xfmr_return_pos(tm, labels...) === nothing ? :no_neutral_terminal : nothing
        elseif (subtype == "wye_delta") == (side == "to")
            :delta_side
        else
            _neutral_pos(tm, labels...) === nothing ? :no_neutral_terminal : nothing
        end
        reason === nothing || push!(out, (side=side, reason=reason, fields=f))
    end
    out
end

function _xfmr_neutral_issue_message(tid, subtype, issue)
    what = "Transformer '$tid' ($subtype): $(join(issue.fields, ", ")) on the $(issue.side)"
    issue.reason === :unsupported_subtype &&
        return "$what is not modeled: a $subtype unit has no internal neutral-grounding branch. " *
               "Ground the neutral with an explicit shunt or a perfectly grounded terminal."
    issue.reason === :delta_side &&
        return "$what side sets a neutral impedance on the delta winding, which has no neutral."
    "$what side sets a neutral impedance, but that side's terminal map has no shared neutral terminal."
end

"""
    _check_xfmr_neutral_grounding(tid, xfmr, subtype[, neutral_labels])

Throw `ArgumentError` for the first entry of
[`_xfmr_neutral_grounding_issues`](@ref). The OPF build and the admittance
primitives call this, so neither drops a grounding the other would build.
"""
function _check_xfmr_neutral_grounding(tid, xfmr, subtype::AbstractString, labels...)
    issues = _xfmr_neutral_grounding_issues(xfmr, subtype, labels...)
    isempty(issues) || throw(ArgumentError(_xfmr_neutral_issue_message(tid, subtype, first(issues))))
    nothing
end

"""
    _transformer_solid_neutral_terminals(net) -> Set{Tuple{String,String}}

`(bus, terminal)` pairs that a transformer grounds solidly through an explicit
zero neutral impedance (see [`_xfmr_neutral_grounding`](@ref)). The OPF and
the passive Ybus treat them as perfectly grounded terminals: `V = 0` with a
free current to earth.
"""
_transformer_solid_neutral_terminals(net) =
    Set{Tuple{String,String}}(k for (k, z) in _transformer_neutral_earthing(net) if z == 0.0)

"""
    _grounded_terminal_reasons(net[, roles]) -> Dict{Tuple{String,String},String}

The `(bus, terminal)` pairs held at 0 V by a connection to earth, each with what
holds it:

- `"perfectly_grounded_terminals"`: the bus lists the terminal there;
- `"source_bus_neutral"`: the declared neutral of a voltage-source bus, which the
  source pins to 0 V as the system reference;
- `"transformer_solid_neutral"`: a transformer neutral with an explicit zero
  grounding impedance ([`_transformer_solid_neutral_terminals`](@ref)).

This is the one definition of "grounded" for the OPF build, the validation and the
solution check. Without usable `roles` the source-bus neutrals are left out.
"""
function _grounded_terminal_reasons(net, roles=_terminal_roles_or_nothing(net))
    reasons = Dict{Tuple{String,String},String}()
    buses = get(net, "bus", Dict())
    for (bid, bus) in buses
        bus isa AbstractDict || continue
        listed = get(bus, "perfectly_grounded_terminals", nothing)
        listed isa AbstractVector || continue
        for t in listed
            reasons[(string(bid), string(t))] = "perfectly_grounded_terminals"
        end
    end
    if roles !== nothing
        for (_, vs) in get(net, "voltage_source", Dict())
            vs isa AbstractDict || continue
            bus = string(get(vs, "bus", ""))
            # A conductor that `terminal_conventions` declares a phase is never
            # grounded here because of its name.
            nt = _declared_bus_neutral(roles, get(buses, bus, nothing))
            nt === nothing || get!(reasons, (bus, string(nt)), "source_bus_neutral")
        end
    end
    for key in _transformer_solid_neutral_terminals(net)
        get!(reasons, key, "transformer_solid_neutral")
    end
    return reasons
end

"""
    _source_neutral_terminals(roles, bus) -> Vector{String}

The terminals of a voltage-source bus that the source holds at 0 V: its declared
neutral, and any other terminal whose label is a neutral of the case. The OPF build
fixes these, and `to_dss` grounds them in the deck.
"""
function _source_neutral_terminals(roles::TerminalRoles, bus)
    bus isa AbstractDict || return String[]
    neutral = _declared_bus_neutral(roles, bus)
    return String[t for t in Iterators.map(string, get(bus, "terminal_names", String[])) if t == neutral || t in roles.neutral]
end

"""The `(bus, terminal)` pairs held at 0 V; see [`_grounded_terminal_reasons`](@ref)."""
_grounded_terminals(net, roles...) =
    Set{Tuple{String,String}}(keys(_grounded_terminal_reasons(net, roles...)))

"""
    _held_by_grounding(grounded, bus, a[, b]) -> Bool

Whether the grounding alone holds at 0 V the voltage that a limit applies to: that
of terminal `a` to earth or, with `b`, the one between `a` and `b`. A magnitude
limit on such a voltage cannot influence a solution, so the OPF build adds no row
for it and the solution check does not judge it. With one grounded end the voltage
between `a` and `b` is that of the other end, and its limit applies.
"""
_held_by_grounding(grounded, bus, a, b=nothing) =
    (bus, a) in grounded && (b === nothing || (bus, b) in grounded)

"""
    _check_regulator_coil_orientation(tid, terminal_map[, neutral_labels])

Throw an `ArgumentError` when a `single_phase_autotransformer` side has a
neutral that is not its coil's return terminal. The series and common windings
share that return, so a polarity-reversed coil (`["n","a"]`) has no regulator
reading. The Ybus primitive and the OPF both call this check.
"""
function _check_regulator_coil_orientation(tid, terminal_map::AbstractVector, labels...)
    pairs = _xfmr_winding_pairs(terminal_map, labels...)
    length(pairs) == 1 || return nothing
    np = _neutral_pos(terminal_map, labels...)
    np === nothing || only(pairs)[2] == np || throw(ArgumentError(
        "single-phase regulator '$tid': coils must be oriented phase then neutral; " *
        "$(collect(terminal_map)) is a polarity-reversed coil"))
    nothing
end

"""
    _check_regulator_earth_reference(net, tid, x[, neutral_labels])

Check the shared reference of a `single_phase_autotransformer` whose coil on one
side has no reference terminal (a coil to earth), as the units without the bond
in a one-bond wye bank do. That coil's return closes at the other side's
reference terminal, so the two describe one circuit only if that terminal is at
earth potential: it must be a perfectly grounded terminal of its own bus. The
check does not follow closed switches or other units' bonds, so a terminal
earthed only through them is refused. Throws an `ArgumentError` otherwise; a
unit with a reference on both sides, or on neither, passes.
"""
function _check_regulator_earth_reference(net, tid, x, labels...)
    tmf = string.(get(x, "terminal_map_from", String[]))
    tmt = string.(get(x, "terminal_map_to", String[]))
    pf = _xfmr_winding_pairs(tmf, labels...); pt = _xfmr_winding_pairs(tmt, labels...)
    length(pf) == length(pt) == 1 || return nothing
    qf = only(pf)[2]; qt = only(pt)[2]
    (qf === nothing) == (qt === nothing) && return nothing
    side, terminal = qf === nothing ? ("to", tmt[qt]) : ("from", tmf[qf])
    bus = string(get(x, "bus_$side", ""))
    buses = get(net, "bus", Dict())
    record = buses isa AbstractDict ? get(buses, bus, Dict()) : Dict()
    grounded = string.(get(record, "perfectly_grounded_terminals", String[]))
    terminal in grounded || throw(ArgumentError(
        "single-phase regulator '$tid': the $(side == "from" ? "to" : "from") coil has no " *
        "reference terminal, so it returns through $bus.$terminal, which must be a " *
        "perfectly grounded terminal"))
    nothing
end

"""
    _xfmr_turns_ratio(xfmr) -> Float64

Return N = v_nom_from / v_nom_to, defaulting to 1.0 if either field is missing
or v_nom_to is zero.
"""
function _xfmr_turns_ratio(xfmr::Dict{String,Any})::Float64
    vf = Float64(get(xfmr, "v_nom_from", 1.0))
    vt = Float64(get(xfmr, "v_nom_to",   1.0))
    iszero(vt) ? 1.0 : vf / vt
end

"""
    _autotransformer_neff(a, regulator_type) -> Float64

Effective from→to turns ratio `n_eff` for a step voltage regulator at fixed tap
ratio `a` (regulated/source, e.g. `a ∈ [0.9, 1.1]`). The OPF uses the wye-wye
convention `V_fr = n_eff·V_to` (so `V_to = V_fr/n_eff`). To realize a regulated
voltage `V_to = a·V_fr` for the standard ANSI **Type B** regulator we therefore
need `n_eff = 1/a`; **Type A** (series winding on the regulated side) is the
reciprocal connection, `n_eff = a`. See `_add_autotransformer!`.
"""
function _autotransformer_neff(a::Real, regulator_type::AbstractString)::Float64
    _tap_value_is_valid(a) || throw(ArgumentError(
        "regulator tap_ratio must be a positive finite number with a finite " *
        "reciprocal, got $(repr(a))."))
    af = Float64(a)
    uppercase(strip(regulator_type)) == "A" ? af : 1.0 / af
end

# A tap divides one side's voltage relation and multiplies the other, so both it
# and its reciprocal must be finite. Zero, a negative value, NaN and Inf define
# no transformer; none of them is replaced by a nominal tap.
_tap_value_is_valid(v) = v isa Real && !(v isa Bool) && isfinite(v) && v > 0 &&
    isfinite(Float64(v)) && isfinite(inv(Float64(v)))

"""
    _xfmr_tap_value_issues(subtype, xfmr) -> Vector{NamedTuple}

The stored tap values (`tap`, or `tap_ratio` on a regulator) of `xfmr` that
define no turns ratio, each as `(field, regulator, value, reason)`. `reason` is
`:invalid_value` for an entry that is not a positive finite number with a finite
reciprocal, and `:malformed` for an open-delta vector with other than one or two
entries or a vector on any other subtype. An absent field is valid and means 1;
on an open-delta unit a number applies to both regulators (`_odr_entry`).

The rule holds whether or not the tap is free, since a power flow, which drops
the tap bounds, builds the same record at its stored tap. Validation
(`E.DOM.XFMR_TAP_INVALID`), the OPF build and the regulator admittance
(`_ybus_regulator_ratios`) all read this.
"""
function _xfmr_tap_value_issues(subtype::AbstractString, xfmr)
    out = NamedTuple{(:field, :regulator, :value, :reason),
                     Tuple{String,Union{Int,Nothing},Any,Symbol}}[]
    xfmr isa AbstractDict || return out
    field = subtype in ("single_phase", "center_tap", "wye_delta", "delta_wye") ? "tap" :
        subtype in ("single_phase_autotransformer", "open_delta_regulator") ? "tap_ratio" :
        return out
    haskey(xfmr, field) || return out
    v = xfmr[field]
    if subtype == "open_delta_regulator" && v isa AbstractVector
        length(v) in (1, 2) ||
            return push!(out, (field=field, regulator=nothing, value=v, reason=:malformed))
        for (k, a) in enumerate(v)
            _tap_value_is_valid(a) ||
                push!(out, (field=field, regulator=k, value=a, reason=:invalid_value))
        end
    elseif v isa AbstractVector
        push!(out, (field=field, regulator=nothing, value=v, reason=:malformed))
    elseif !_tap_value_is_valid(v)
        push!(out, (field=field, regulator=nothing, value=v, reason=:invalid_value))
    end
    out
end

function _xfmr_tap_value_message(tid, subtype, issue)
    which = issue.regulator === nothing ? "" : " (regulator $(issue.regulator))"
    what = issue.reason === :malformed ?
        "has the wrong shape: an open_delta_regulator takes one or two entries, " *
        "every other subtype a single number" :
        "does not define a turns ratio: a tap must be positive and finite, with a " *
        "finite reciprocal"
    "Transformer '$tid' ($subtype)$which: $(issue.field) = $(repr(issue.value)) " *
    "$what. Give the tap, or omit the field for the nominal tap 1."
end

"""
    _autotransformer_ratio(xfmr) -> Float64

Effective `n_eff` for an autotransformer/regulator object, reading `tap_ratio`
(default 1.0) and `regulator_type` (default "B"). For `open_delta_regulator`,
`tap_ratio` is a length-2 vector handled per regulator by the OPF; this scalar
helper is for the single-phase case.
"""
function _autotransformer_ratio(xfmr::Dict{String,Any})::Float64
    a  = Float64(get(xfmr, "tap_ratio", 1.0))
    rt = string(get(xfmr, "regulator_type", "B"))
    _autotransformer_neff(a, rt)
end

# ── Continuous tap (free-variable) support ─────────────────────────────────────
# A transformer's tap is OPTIMIZABLE when both bounds are present, positive and
# ordered (mirrors the implicit generator/IBR free-variable pattern). Equal
# bounds fix the tap at that value: it is built as a free tap whose bounds
# coincide, so the OPF reports the bound whatever the stored `tap`. Any other
# bound pair is malformed (`_xfmr_tap_bound_issues`): validation reports
# `E.DOM.XFMR_TAP_BOUNDS_INVALID` and the OPF build refuses it. Ordinary transformers
# (single_phase, wye_delta, delta_wye) use a dimensionless multiplier `tap` on the
# nominal from-side ratio N0 = v_nom_from/v_nom_to; the regulator subtypes use their
# native `tap_ratio`. The OPF declares ONE variable per free tap equal to the
# EFFECTIVE from→to ratio coefficient the winding constraints multiply (N for the
# single_phase form, n_eff otherwise), so the constraints stay degree-2.

"""
Fixed dimensionless tap multiplier for an ordinary transformer (`tap`, default
1.0). A `tap` that defines no turns ratio is refused (`_tap_value_is_valid`).
"""
function _xfmr_tap_mult(xfmr::Dict{String,Any})::Float64
    t = get(xfmr, "tap", 1.0)
    _tap_value_is_valid(t) || throw(ArgumentError(
        "transformer $(_ybus_xfmr_name(xfmr)): tap must be a positive finite " *
        "number with a finite reciprocal, got $(repr(t))."))
    Float64(t)
end

"""
    _yd_coil_ratio(subtype, N) -> Float64

Delta coil volts per wye coil volt of a `wye_delta` or `delta_wye` unit, from its
declared ratio `N = v_nom_from / v_nom_to` (times the tap multiplier, if any).

Both `v_nom` fields are phase-to-phase voltages. A delta coil spans two phases, so
its voltage is `v_nom`; a wye coil spans phase to neutral, so its voltage is
`v_nom/√3`. This is the only place that `√3` enters: the winding rows, the
initialization and the nodal admittance all take the ratio of coil voltages from
here, as an `n_winding` record declares it directly. Scaling does not add one,
because both sides are per-unitized on the same kind of bus base.
"""
function _yd_coil_ratio(subtype::AbstractString, N::Real)::Float64
    subtype == "delta_wye" && return sqrt(3.0) * N   # v_from / (v_to/√3)
    subtype == "wye_delta" && return sqrt(3.0) / N   # v_to / (v_from/√3)
    throw(ArgumentError("no wye-delta coil ratio for transformer subtype '$subtype'"))
end

"""
    _xfmr_ratio_coeff_fn(subtype, N0) -> Function

Effective from→to ratio coefficient as a function of the dimensionless tap `t`
(multiplier on the nominal ratio `N0 = v_nom_from/v_nom_to`).
"""
function _xfmr_ratio_coeff_fn(subtype::AbstractString, N0::Float64)
    subtype in ("delta_wye", "wye_delta") &&
        return t -> _yd_coil_ratio(subtype, N0 * t)             # Yd/Dy: n_eff
    return t -> N0 * t                                          # single_phase: N
end

# The build refuses any other range (`_xfmr_tap_bound_issues`) and names the unit.
_tap_range_is_valid(lo, hi) = _tap_value_is_valid(lo) && _tap_value_is_valid(hi) && lo <= hi

# Start value of a free tap inside its bounds. Validation reads the bounds of
# records it has not accepted yet, so an invalid stored tap (reported by
# `_xfmr_tap_value_issues`, refused by the build) starts from the nominal 1 here
# instead of throwing.
_tap_start(stored, lo, hi) =
    clamp(_tap_value_is_valid(stored) ? Float64(stored) : 1.0, lo, hi)

"""
    _xfmr_ratio_coeff_bounds(subtype, xfmr) -> Union{Nothing,NTuple{3,Float64}}

If `xfmr`'s tap is a free variable, return `(lo, hi, start)` bounds on the EFFECTIVE
from→to ratio coefficient used by the OPF (N for `single_phase`, n_eff for
`delta_wye`/`wye_delta`/`single_phase_autotransformer`), else `nothing`. The maps are
monotone, so the coefficient bounds are the sorted images of the tap bounds. For
`open_delta_regulator` use `_odr_ratio_coeff_bounds` (per regulator).
"""
function _xfmr_ratio_coeff_bounds(subtype::AbstractString, xfmr::Dict{String,Any})
    if subtype in ("single_phase", "center_tap", "wye_delta", "delta_wye")
        (haskey(xfmr, "tap_min") && haskey(xfmr, "tap_max")) || return nothing
        tlo = Float64(xfmr["tap_min"]); thi = Float64(xfmr["tap_max"])
        _tap_range_is_valid(tlo, thi) || return nothing
        tstart = _tap_start(get(xfmr, "tap", 1.0), tlo, thi)
        coeff  = _xfmr_ratio_coeff_fn(subtype, _xfmr_turns_ratio(xfmr))
        c1 = coeff(tlo); c2 = coeff(thi)
        return (min(c1, c2), max(c1, c2), coeff(tstart))
    elseif subtype == "single_phase_autotransformer"
        (haskey(xfmr, "tap_ratio_min") && haskey(xfmr, "tap_ratio_max")) || return nothing
        alo = Float64(xfmr["tap_ratio_min"]); ahi = Float64(xfmr["tap_ratio_max"])
        _tap_range_is_valid(alo, ahi) || return nothing
        rt = string(get(xfmr, "regulator_type", "B"))
        astart = _tap_start(get(xfmr, "tap_ratio", 1.0), alo, ahi)
        c1 = _autotransformer_neff(alo, rt); c2 = _autotransformer_neff(ahi, rt)
        return (min(c1, c2), max(c1, c2), _autotransformer_neff(astart, rt))
    end
    return nothing
end

"""
    _odr_ratio_coeff_bounds(xfmr, k) -> Union{Nothing,NTuple{3,Float64}}

Per-regulator (`k` = 1 or 2) effective `n_eff` bounds `(lo, hi, start)` for an
open-delta regulator, or `nothing` when that regulator's tap is fixed. The
bounds and the start broadcast like `tap_ratio` ([`_odr_entry`](@ref)).
"""
function _odr_ratio_coeff_bounds(xfmr::Dict{String,Any}, k::Int)
    mn = _odr_entry(get(xfmr, "tap_ratio_min", nothing), k, nothing)
    mx = _odr_entry(get(xfmr, "tap_ratio_max", nothing), k, nothing)
    mn isa Real && mx isa Real || return nothing
    alo = Float64(mn); ahi = Float64(mx); _tap_range_is_valid(alo, ahi) || return nothing
    a0 = _odr_entry(get(xfmr, "tap_ratio", nothing), k, 1.0)
    rt = string(get(xfmr, "regulator_type", "B"))
    astart = _tap_start(a0, alo, ahi)
    c1 = _autotransformer_neff(alo, rt); c2 = _autotransformer_neff(ahi, rt)
    return (min(c1, c2), max(c1, c2), _autotransformer_neff(astart, rt))
end

"""
    _odr_entry(value, k, default)

The value of a per-regulator open-delta field (`tap_ratio`, `tap_ratio_min`,
`tap_ratio_max`) for regulator `k`: a two-entry vector gives one value per
regulator, and a one-entry vector or a scalar applies to both. `default` when
the field is absent or empty.
"""
function _odr_entry(value, k::Int, default)
    value === nothing && return default
    value isa AbstractVector || return value
    isempty(value) && return default
    value[min(k, length(value))]
end

"""
    _xfmr_tap_bound_issues(subtype, xfmr) -> Vector

Tap bounds of one transformer record that do not form a valid range, one entry
`(regulator, reason, tap_min, tap_max)` per tap; `regulator` is 1 or 2 for an
open-delta regulator and `nothing` otherwise. Reasons:

- `:one_sided`: only one of the two bounds is given;
- `:inverted`: the lower bound exceeds the upper;
- `:nonpositive`: a bound is zero or negative (a free tap could reach zero,
  where a wye–delta ratio `1/tap` is undefined, or change sign);
- `:malformed`: a bound that is not a finite real number or has no finite
  reciprocal (`_tap_value_is_valid`, the rule of the stored tap), or an
  open-delta bound vector with other than one or two entries.

Equal positive bounds are valid and fix the tap at that value. Validation
(`E.DOM.XFMR_TAP_BOUNDS_INVALID`) and the OPF build both read this.
"""
function _xfmr_tap_bound_issues(subtype::AbstractString, xfmr)
    out = NamedTuple{(:regulator, :reason, :tap_min, :tap_max),
                     Tuple{Union{Int,Nothing},Symbol,Any,Any}}[]
    xfmr isa AbstractDict || return out
    lo_key, hi_key = subtype in ("single_phase", "center_tap", "wye_delta", "delta_wye") ?
        ("tap_min", "tap_max") :
        subtype in ("single_phase_autotransformer", "open_delta_regulator") ?
        ("tap_ratio_min", "tap_ratio_max") : (nothing, nothing)
    lo_key === nothing && return out
    lo = get(xfmr, lo_key, nothing); hi = get(xfmr, hi_key, nothing)
    lo === nothing && hi === nothing && return out
    okval(v) = v isa Real && !(v isa Bool) && isfinite(v)
    function judge(reg, l, h)
        reason = if (l === nothing) != (h === nothing)
            :one_sided
        elseif !(okval(l) && okval(h))
            :malformed
        elseif l <= 0 || h <= 0
            :nonpositive
        elseif !(_tap_value_is_valid(l) && _tap_value_is_valid(h))
            :malformed      # positive, but its reciprocal or its Float64 overflows
        elseif l > h
            :inverted
        else
            nothing
        end
        reason === nothing || push!(out, (regulator=reg, reason=reason, tap_min=l, tap_max=h))
    end
    if subtype == "open_delta_regulator"
        badvec(v) = v isa AbstractVector && !(length(v) in (1, 2))
        if badvec(lo) || badvec(hi)
            push!(out, (regulator=nothing, reason=:malformed, tap_min=lo, tap_max=hi))
            return out
        end
        for k in 1:2
            judge(k, _odr_entry(lo, k, nothing), _odr_entry(hi, k, nothing))
        end
    else
        (lo isa AbstractVector || hi isa AbstractVector) &&
            return push!(out, (regulator=nothing, reason=:malformed, tap_min=lo, tap_max=hi))
        judge(nothing, lo, hi)
    end
    out
end

function _xfmr_tap_bound_message(tid, subtype, issue)
    which = issue.regulator === nothing ? "" : " (regulator $(issue.regulator))"
    what = Dict(:one_sided => "only one bound is given",
                :inverted => "the lower bound exceeds the upper",
                :nonpositive => "a bound is not positive",
                :malformed => "a bound is not a finite number with a finite reciprocal, or an open-delta bound vector has other than one or two entries")[issue.reason]
    "Transformer '$tid' ($subtype)$which: tap bounds min=$(issue.tap_min), " *
    "max=$(issue.tap_max) do not form a valid range: $what. Give both bounds, " *
    "positive and ordered (equal bounds fix the tap at that value), or neither " *
    "for a fixed tap."
end

"""
    _xfmr_tap_from_coeff(subtype, xfmr, coeff) -> Float64

Invert the solved effective ratio coefficient back to the user-facing dimensionless
tap (`tap` for ordinary transformers, `tap_ratio` for regulators) for reporting.
Scale-invariant: in per-unit `coeff = N0_pu·t`, so the recovered `t` is dimensionless.
"""
function _xfmr_tap_from_coeff(subtype::AbstractString, xfmr::Dict{String,Any}, coeff::Float64)
    if subtype in ("single_phase", "center_tap")
        N0 = _xfmr_turns_ratio(xfmr); return iszero(N0) ? coeff : coeff / N0
    elseif subtype == "delta_wye"
        N0 = _xfmr_turns_ratio(xfmr); return iszero(N0) ? coeff : coeff / _yd_coil_ratio(subtype, N0)
    elseif subtype == "wye_delta"
        N0 = _xfmr_turns_ratio(xfmr)
        return iszero(N0) || iszero(coeff) ? coeff : _yd_coil_ratio(subtype, N0) / coeff
    elseif subtype in ("single_phase_autotransformer", "open_delta_regulator")
        rt = string(get(xfmr, "regulator_type", "B"))
        return uppercase(strip(rt)) == "A" ? coeff : (iszero(coeff) ? coeff : 1.0 / coeff)
    end
    return coeff
end

"""
    _line_has_inline_z(line) -> Bool

Whether a line carries its own ABSOLUTE impedance matrices (`R_series_i_j`
[Ω], `X_series_i_j` [Ω], optional `G_*`/`B_*` [S]) instead of a `linecode`
reference. Units are unambiguous by location: linecode matrices are per
meter and scale with `length`; inline line matrices are section totals and
are **never** scaled by length (`length`, if present, is descriptive only).
A line must have exactly one impedance source (`E.INT.LINE_IMPEDANCE_SOURCE`).
"""
_line_has_inline_z(line::AbstractDict)::Bool =
    haskey(line, "R_series_1_1") || haskey(line, "X_series_1_1")

"""
    _line_length_m(line) -> Float64

The length (m) that scales a line's linecode matrices. An absent `length` is
1 m, not 0 m: zero would turn the line into an ideal connection.
"""
_line_length_m(line::AbstractDict)::Float64 = Float64(get(line, "length", 1.0))

# ---------------------------------------------------------------------------
# Submodule includes — order matters; IO first, then analysis, then report
# ---------------------------------------------------------------------------

include("config.jl")

include("io/migrate.jl")
include("io/unlimited_ratings.jl")
include("io/parse_bmopf.jl")
include("io/write_bmopf.jl")
include("io/result_io.jl")
include("io/to_pmd.jl")
include("io/powerio_findings.jl")
include("io/dss_conversion_error.jl")
include("io/dss_open_delta.jl")
include("io/dss_line_ratings.jl")
include("io/dss_element_state.jl")
include("io/dss_dropped_elements.jl")
include("io/dss_ordered_properties.jl")
include("io/from_dss.jl")
include("io/dss_nodes.jl")
include("io/dss_regulator_voltages.jl")
include("io/dss_regulator_links.jl")
include("io/to_dss.jl")
include("io/project_solution.jl")
include("io/sideload_coordinates.jl")
include("io/nwinding.jl")
include("io/capacitor.jl")
include("io/transformer_leakage.jl")
include("io/to_ybus.jl")
include("io/case_fingerprint.jl")
include("io/strict_json.jl")
include("io/solution_exchange.jl")
include("network_tables/columns.jl")
include("network_tables/tables.jl")
include("network_tables/from_dict.jl")
include("network_tables/to_dict.jl")
include("io/ybus.jl")
include("io/load_geometry.jl")
include("io/ybus_linearized.jl")
include("io/load_components.jl")
include("io/ybus_augmented.jl")
include("io/droop_law.jl")
include("io/frozen_dispatch.jl")

include("lineconstants/wire.jl")
include("lineconstants/stranded.jl")
include("lineconstants/earth.jl")
include("lineconstants/series.jl")
include("lineconstants/shunt.jl")
include("lineconstants/kron.jl")
include("lineconstants/overhead.jl")
include("lineconstants/compile.jl")

include("analysis/analysis_memo.jl")
include("report/finding_batch.jl")
include("report/packed_records.jl")
include("analysis/disjoint_sets.jl")
include("analysis/terminal_roles.jl")
include("analysis/transformer_phase.jl")
include("analysis/inventory.jl")
include("analysis/transformer_banks.jl")
include("analysis/topology.jl")
include("analysis/voltage_levels.jl")
include("analysis/spatial.jl")
include("analysis/coordinate_semantics.jl")
include("analysis/spatial_proximity.jl")
include("analysis/spatial_topology.jl")
include("analysis/spatial_routes.jl")
include("analysis/spatial_review_evidence.jl")
include("analysis/spatial_review.jl")
include("analysis/spatial_review_decisions.jl")
include("analysis/switch_scenarios.jl")
include("analysis/connectivity.jl")
include("analysis/diversity.jl")
include("analysis/finding_interpretation.jl")
include("analysis/winding_limit_coverage.jl")
include("analysis/feeder_reach.jl")
include("analysis/transformer_downstream.jl")
include("analysis/service_areas.jl")
include("analysis/load_placement.jl")
include("analysis/service_lines.jl")
include("analysis/unloaded_taps.jl")
include("analysis/operational.jl")
include("analysis/load_models.jl")
include("analysis/provenance.jl")
include("infeasibility/transformer_headroom.jl")
include("infeasibility/preflight.jl")

include("validation/ideal_topology.jl")
include("validation/schema.jl")
include("validation/completeness.jl")
include("validation/device_indexing.jl")
include("validation/connection_maps.jl")
include("validation/terminal_conventions.jl")
include("validation/domain_rules.jl")
include("validation/wire_geometry.jl")
include("validation/redundancy.jl")
include("validation/power_factor.jl")
include("validation/ibr_rules.jl")
include("validation/voltage_reference.jl")
include("validation/return_path.jl")
include("validation/node_use.jl")
include("validation/line_checks.jl")
include("validation/boolean_fields.jl")
include("validation/number_fields.jl")
include("validation/integrity.jl")
include("validation/spec_conformance.jl")
include("validation/transformer_windings.jl")
include("validation/solution_inputs.jl")
include("validation/solution.jl")
include("validation/solution_earth_ties.jl")
include("validation/solution_dss_load_band.jl")
include("validation/solution_residuals.jl")
include("network_tables/solution.jl")
include("network_tables/residuals.jl")
include("validation/solution_evidence.jl")
include("validation/operability_certificate.jl")
include("validation/operability_kantorovich.jl")
include("validation/operability_margins.jl")
include("validation/operability_reserve.jl")
include("validation/operability.jl")
include("analysis/transformer_loading.jl")

include("knowledge/contracts.jl")

include("network/model_order.jl")
include("network/simplify.jl")
include("network/opti_kron.jl")
include("network/kron_reduce.jl")
include("network/neutral_kron.jl")
include("network/winding_voltage.jl")
include("network/sequence_order.jl")
include("validation/connection_voltage.jl")
include("network/source_nominal.jl")
include("network/per_unit_bases.jl")

include("report/formatting.jl")
include("report/assessment_coverage.jl")
include("report/regional_checks.jl")
include("report/render_terminal.jl")
include("report/render_markdown.jl")
include("report/spatial_review_export.jl")
include("report/render_ascii_tree.jl")
include("report/render_solution_markdown.jl")
include("report/render_json.jl")
include("report/finding_registry.jl")
include("report/finding_consolidation.jl")
include("report/result_tables.jl")
include("execution/interface.jl")
include("execution/case_input.jl")

include("infeasibility/infeasibility.jl")
include("infeasibility/solve_guidance.jl")

include("augmentation.jl")
include("multiperiod.jl")
include("multiperiod_profile.jl")

# ---------------------------------------------------------------------------
# Top-level entry points
# ---------------------------------------------------------------------------

"""
    analyze(net::Dict{String,Any}; t_index::Int=1, region=nothing,
            config=BMOPFTools._DEFAULT_CONFIG) -> SummaryReport

Run all analysis and validation passes on a BMOPF network dict and return
a [`SummaryReport`](@ref).

Geospatial analysis runs automatically when buses contain coordinate fields.
Pass a configuration with `config["spatial"]["enabled"] = false` to skip the
entire spatial pass while retaining the other analysis and validation passes.

A code raised on more than `config["report"]["rollup_threshold"]` components
(default 25) is reported as one roll-up Finding that lists them, and a Finding
that a stronger one already states for the same component is dropped;
`results[:consolidation]` records both, and [`expand_findings`](@ref) restores
the per-component Findings. ERROR Findings are never consolidated. Set the
threshold to `0` to disable roll-up.

`config` is checked against the packaged defaults like a file passed to
[`load_config`](@ref): an unknown key or a value of the wrong kind throws an
`ArgumentError`. `results[:config]` records the settings that differ from the
packaged defaults (`"overrides"`, dotted key path => value) and the SHA-256 of
the full configuration (`"sha256"`), so a report states the thresholds behind it.

`region`, for example `"AU-QLD"`, `"GB"` or `"US"`, compares the case with the
reference data this package has for that region: transformer units, standard
conductors, and the customers one connection serves. It sets `provenance.region`
of the configuration; the two must not contradict each other. The region is never
inferred from the case. `results[:regional_checks]` and the reports say which of
these checks ran and which did not, for example because no data covers the region.
Without a region the transformer and conductor comparisons are skipped.

For snapshot networks, `t_index` is ignored. For networks with a
`"time_series"` key, the snapshot at `t_index` is materialized first.
"""
function analyze(net::Dict{String,Any}; t_index::Int=1, config::Dict=_DEFAULT_CONFIG,
                 region::Union{Nothing,AbstractString}=nothing)
    _check_config(config)
    region === nothing || (config = _config_with_region(config, region))
    # Whole-network indices are derived once per run, not once per component.
    _with_analysis_memo(() -> _with_finding_batches(() -> _analyze(net, t_index, config)))
end

function _analyze(net::Dict{String,Any}, t_index::Int, config::Dict)
    # Values that should be Boolean are reported from `net` by the integrity check.
    # Numbers that cannot be read are reported by the schema check.
    unreadable = _unreadable_numbers_of(net)
    readable = _mask_numbers(_with_readable_booleans(net, t_index), unreadable; periods=t_index)
    given = _null_to_no_limit(_with_materialized_roles(
        is_timeseries(readable) ? get_snapshot(readable, t_index) : readable))
    working = _with_listed_names(given, unreadable)
    findings = Finding[]
    results  = Dict{Symbol,Dict{String,Any}}()

    # Analysis passes — each appends to findings and returns a results dict
    results[:inventory]      = _pack_inventory!(inventory_analysis(working, findings))
    # The memo entry `_voltage_levels` reads, so no later pass repeats this one.
    results[:voltage_levels] = _memoized(:voltage_levels, working) do
        _pack_voltage_levels!(voltage_level_analysis(working, findings))
    end
    results[:connectivity]   = _pack_connectivity!(connectivity_analysis(working, findings;
        voltage_levels=results[:voltage_levels], config=config))
    results[:service_areas]  = service_area_analysis(working, findings;
        voltage_levels=results[:voltage_levels], config=config)
    results[:diversity]      = diversity_analysis(working, findings; config=config)
    results[:operational]    = operational_analysis(working, findings; config=config)
    results[:load_models]    = load_model_analysis(working, findings)
    results[:provenance]     = _pack_provenance!(provenance_analysis(working, findings; config=config))
    results[:preflight]      = infeasibility_preflight(working, findings; source=net)

    # Validation passes
    results[:schema]         = schema_check(working, findings; source=net, unreadable)
    results[:completeness]   = completeness_check(working, findings)
    results[:domain_rules]   = domain_rules_check(working, findings; thresholds=_domain_thresholds(config), source=net)
    results[:redundancy]     = redundancy_check(working, findings)
    results[:integrity]      = integrity_check(given, findings; config=config, source=net)
    results[:spec]           = spec_conformance_check(working, findings)
    results[:benchmark]      = benchmark_readiness_check(working, findings)

    results[:assessment] = _assessment_coverage(results)
    # After the coverage, which lists every section present as an analysis pass.
    results[:regional_checks] = _regional_checks(results, config)

    # Make the report proportional to distinct problems: drop a Finding a
    # stronger one already states and roll up a code raised on many components.
    findings, results[:consolidation] = _consolidate_findings(findings; config=config)
    results[:config] = _config_record(config)

    SummaryReport(
        _network_display_name(net),
        now(),
        results,
        findings
    )
end

"""
    analyze(path::AbstractString; kwargs...) -> SummaryReport

Parse a BMOPF JSON file and run [`analyze`](@ref).
"""
analyze(path::AbstractString; kwargs...) = analyze(parse_bmopf(path); kwargs...)

"""
    render(report::SummaryReport, dest; kwargs...)

Render a [`SummaryReport`](@ref) to `dest`.

- `dest::IO`            — writes terminal-formatted text (ANSI color if tty)
- `dest::AbstractString` — writes to file; format inferred from extension
  (`.json` → structured JSON via [`render_json`](@ref), `.md` → Markdown,
  anything else → plain text)

# Keyword arguments
- `color::Bool` — force-enable/disable ANSI color for IO dest (default: auto)
- `verbose::Bool` — include INFO-level findings (default: `true`)
- `pretty::Bool` — indent `.json` output (default: `false`, compact)
"""
function render(report::SummaryReport, dest::IO; color::Bool=get(dest, :color, false), verbose::Bool=true)
    render_terminal(report, dest; color=color, verbose=verbose)
end

function render(report::SummaryReport, path::AbstractString; verbose::Bool=true, pretty::Bool=false)
    if endswith(path, ".json")
        open(path, "w") do io
            render_json(report, io; pretty=pretty)
        end
    elseif endswith(path, ".md")
        open(path, "w") do io
            render_markdown(report, io; verbose=verbose)
        end
    else
        open(path, "w") do io
            render_terminal(report, io; color=false, verbose=verbose)
        end
    end
end

"""
    profile_solution(net, result; t_index::Int=1, config=BMOPFTools._DEFAULT_CONFIG) -> SolutionReport

Profile an OPF result dict against the BMOPF network that produced it.
Checks bound satisfaction (voltage, thermal, generator dispatch), constraint
residuals and power balance; recomputes Kirchhoff's current law at every bus
terminal, the end currents of every line, each device's power from its voltage
and current, and the default generation-cost objective; and produces
informational summaries (loss fraction, neutral shift).

Read `report.results[:verdict]` first. It states the assessed feasibility
(`status`: `checks_passed`, `failed` or `indeterminate`) with the Finding
codes that fail it, the tier of optimality evidence the result carries,
whether the result is bound to this case, what was and was not assessed, and
the tolerances in force. Every Finding that fails the verdict is an ERROR,
but an empty `errors(report)` is not a passing verdict: a check that could not
conclude raises at most a warning and leaves the verdict `indeterminate`. The
tolerances
come from the `[solution]` section of `config`
(see [Tune profiler thresholds](@ref howto-thresholds)).

No field certifies feasibility or optimality: the checks hold at the stated
tolerances, and the optimality evidence is supplied by the solve.

When `solution.operability.enabled` is `true`, or the result carries an
`operability` block (`solve_opf(...; operability=true)`), the profiler also
runs [`check_operability`](@ref) and reports it as `verdict["operability"]`,
with a check record of category `operability`. It never changes the
feasibility status.

`results[:transformer_loading]` reports supplied per-coil apparent powers/caps
and per-constrained-side aggregates, reusing the thermal Findings. It preserves
candidate and missing-data status; it does not authenticate case provenance,
reconstruct electrical loading, or estimate preflight demand.

`net` may be a snapshot or time-series network dict; `t_index` selects the
snapshot when time-series data is present. `result` is the dict returned by
[`solve_opf`](@ref) or any compatible solver, or the path of a file: an OPF
solution exchange file ([`write_solution`](@ref)) or a result written by
[`write_result`](@ref) (see [`read_solution_or_result`](@ref)).

A result may supply only the primal point (voltages and currents), as an
exchange file with only its `primal` block does. Device powers are then
computed from the reported voltages and currents for the setpoint, limit and
objective checks; the `device_power` check, which compares supplied powers
with V·conj(I), and the aggregate power balance, which compares supplied loss
totals with the flows, are reported as not assessed, not failed.

Returns a [`SolutionReport`](@ref) which can be rendered to Markdown with
[`render_solution`](@ref).
"""
function profile_solution(net::Dict{String,Any}, result::Dict{String,Any};
                           t_index::Int=1, config::Dict=_DEFAULT_CONFIG)
    _check_config(config)
    inputs = _solution_inputs(is_timeseries(net) ? get_snapshot(net, t_index) : net, result)
    tolerances = _solution_tolerances(config)
    findings = Finding[]
    results  = Dict{Symbol,Dict{String,Any}}()
    results[:solution] = _solution_check(inputs, findings; config)
    results[:transformer_loading] = _transformer_loading_summary(inputs.net, inputs.result, results[:solution], findings)
    results[:voltage_zones] = voltage_zone_summary(inputs.net, inputs.result; config)
    results[:optimization] = _optimization_summary(result)
    binding = _check_result_binding(net, result, t_index, findings)
    optimality = _optimality_evidence(result, results[:optimization], findings; tolerances,
                                      profiled_case=_bound_case_fingerprint(binding))
    operability = _operability_enabled(config) || haskey(result, "operability") ?
        _guarded_operability(net, result, findings; t_index, config) : nothing
    results[:verdict] = _solution_verdict(results[:solution], optimality, binding, findings;
                                          operability)
    meta = Dict{String,Any}(
        "termination_status" => get(result, "termination_status", "UNKNOWN"),
        "objective"          => get(result, "objective",          NaN),
        "solve_time"         => get(result, "solve_time",         NaN),
    )
    SolutionReport(_network_display_name(net), now(), meta, results, findings)
end

profile_solution(net::Dict{String,Any}, path::AbstractString; kwargs...) =
    profile_solution(net, read_solution_or_result(path); kwargs...)

"""
    render_solution(report::SolutionReport, dest; verbose::Bool=true)

Render a [`SolutionReport`](@ref) to `dest`.

- `dest::IO`             — writes Markdown text
- `dest::AbstractString` — writes to file (`.md` extension recommended)
"""
function render_solution(report::SolutionReport, dest::IO; verbose::Bool=true)
    render_solution_markdown(report, dest; verbose=verbose)
end

function render_solution(report::SolutionReport, path::AbstractString; verbose::Bool=true)
    open(path, "w") do io
        render_solution_markdown(report, io; verbose=verbose)
    end
end

# ---------------------------------------------------------------------------
# OPF entry point — implementation lives in ext/BMOPFOpfExt (loaded when
# JuMP and a compatible optimizer are available in the calling environment).
# ---------------------------------------------------------------------------

# ReLU-sum form `f(u) = baseline + Σ slope·max(0, u − knot)` of a clamped
# piecewise-linear curve. Each sloped segment turns its slope on at its start
# knot and off at its end knot. Where two sloped segments meet, both terms sit
# on the same knot and are merged into one hinge carrying the slope change, so
# every knot appears at most once; a hinge whose slope change is exactly zero
# (collinear neighbors) is dropped. The merge is exact: Σ aᵢ·h(u − x̄) =
# (Σ aᵢ)·h(u − x̄) for any surrogate h, so the smooth encodings are unchanged,
# and an exact-hinge encoding needs one hinge variable per distinct knot.
function _piecewise_linear_hinges(breakpoints::AbstractVector{<:Real},
                                   values::AbstractVector{<:Real})
    n = length(breakpoints)
    n == length(values) || throw(ArgumentError(
        "breakpoints and values must have equal length"))
    n >= 2 || throw(ArgumentError("need at least 2 breakpoints, got $n"))

    xs = Float64.(breakpoints)
    ys = Float64.(values)
    all(isfinite, xs) || throw(ArgumentError("breakpoints must be finite"))
    all(isfinite, ys) || throw(ArgumentError("values must be finite"))
    all(i -> xs[i + 1] > xs[i], 1:(n - 1)) || throw(ArgumentError(
        "breakpoints must be strictly increasing"))

    hinges = Tuple{Float64,Float64}[]
    for i in 1:(n - 1)
        slope = (ys[i + 1] - ys[i]) / (xs[i + 1] - xs[i])
        iszero(slope) && continue
        if !isempty(hinges) && hinges[end][2] == xs[i]
            # The previous segment ended on this knot: merge into one hinge.
            change = hinges[end][1] + slope
            if iszero(change)
                pop!(hinges)
            else
                hinges[end] = (change, xs[i])
            end
        else
            push!(hinges, (slope, xs[i]))
        end
        push!(hinges, (-slope, xs[i + 1]))
    end
    return (baseline=ys[1], hinges=hinges)
end

"""
    piecewise_linear_value(input, breakpoints, values;
                           epsilon=nothing, encoding=:softplus)

Evaluate the continuous piecewise-linear function through corresponding
`breakpoints` and `values`, clamped flat outside the breakpoint interval.
Breakpoints must be finite and strictly increasing and both vectors must have
the same length of at least two.

With the default `epsilon=nothing`, evaluation is exact and retains the PWL
kinks. Passing a finite `epsilon > 0` replaces every hinge
``\\max(0, z)`` with a smooth surrogate:

| `encoding` | hinge | error against ``\\max(0, z)`` |
|:--|:--|:--|
| `:softplus` | `epsilon * log1pexp(z / epsilon)` | ``0 \\le e \\le \\varepsilon \\ln 2``, peak at the knot |
| `:swish` | `z * logistic(z / epsilon)` | ``-0.2785\\varepsilon \\le e \\le 0``, signed |
| `:quadratic_spline` | ``(z + \\Delta)^2 / (4\\Delta)`` for ``\\lvert z\\rvert < \\Delta = 4\\varepsilon\\ln 2``, exact outside | ``0 \\le e \\le \\varepsilon \\ln 2``, zero for ``\\lvert z\\rvert \\ge \\Delta`` |
| `:cubic_spline` | ``(z + \\Delta)^3 / (6\\Delta^2)`` for ``-\\Delta < z \\le 0``, ``z + (\\Delta - z)^3 / (6\\Delta^2)`` for ``0 < z < \\Delta = 6\\varepsilon\\ln 2``, exact outside | ``0 \\le e \\le \\varepsilon \\ln 2``, zero for ``\\lvert z\\rvert \\ge \\Delta`` |

`:swish` is intended to match `softplus=:swish` in
[`opf_piecewise_linear_expression`](@ref).

`epsilon` is comparable across encodings: `:softplus`, `:quadratic_spline`
and `:cubic_spline` have the same worst-case hinge error
``\\varepsilon \\ln 2`` at a breakpoint, all erring upward, so switching
between them keeps the stated accuracy. (`:swish` errs downward, by at most
``0.2785\\varepsilon``.) The quadratic spline's transition band has
half-width ``\\Delta = 4\\varepsilon\\ln 2 \\approx 2.77\\varepsilon``. Its
curvature ``1/(2\\Delta)`` is gentler than softplus' peak
``1/(4\\varepsilon)``. Outside the bands the spline is identical
to the kinked curve, flats and saturation included, where softplus keeps an
exponentially small tail. The bands of neighboring hinges must not overlap:
``2\\Delta`` at most the shortest distance between two hinge breakpoints. The
spline is the quadratic Bézier corner of Mhanna et al., and equals the Moreau
envelope of the shifted hinge ``\\max(0, z + \\Delta)``.

`:cubic_spline` keeps the same peak error ``\\varepsilon \\ln 2`` at the knot,
with a wider band of half-width ``\\Delta = 6\\varepsilon\\ln 2 \\approx
4.16\\varepsilon``. It is the hinge convolved with a triangular kernel on
``[-\\Delta, \\Delta]``, where the quadratic spline uses a box: it is twice
continuously differentiable, with curvature ``\\max(0, \\Delta - \\lvert
z\\rvert)/\\Delta^2`` peaking at ``1/\\Delta``. It is exact outside its bands,
and they must not overlap: ``2\\Delta`` at most the shortest hinge spacing.
`input`, `breakpoints`, and `epsilon` must use the same units; `values`
determine the output units.

This numeric method is suitable as an exact control-law oracle outside an
optimization model and as a reference for quantifying smoothing error.
"""
function piecewise_linear_value(input::Real,
                                breakpoints::AbstractVector{<:Real},
                                values::AbstractVector{<:Real};
                                epsilon::Union{Nothing,Real}=nothing,
                                encoding::Symbol=:softplus)
    u = Float64(input)
    isfinite(u) || throw(ArgumentError("input must be finite"))
    encoding in _SMOOTH_RELU_ENCODINGS || throw(ArgumentError(
        "encoding must be one of $(join(repr.(_SMOOTH_RELU_ENCODINGS), ", ")), got :$encoding"))
    curve = _piecewise_linear_hinges(breakpoints, values)
    if isnothing(epsilon)
        return curve.baseline + sum(
            slope * max(0.0, u - knot) for (slope, knot) in curve.hinges;
            init=0.0)
    end

    eps = Float64(epsilon)
    isfinite(eps) && eps > 0 || throw(ArgumentError(
        "epsilon must be finite and positive, got $epsilon"))
    encoding in _SPLINE_ENCODINGS && _check_spline_width(curve.hinges, eps, encoding)
    return curve.baseline + sum(
        slope * _smooth_relu(u - knot, eps, encoding)
        for (slope, knot) in curve.hinges; init=0.0)
end
export piecewise_linear_value

const _SMOOTH_RELU_ENCODINGS = (:softplus, :swish, :quadratic_spline, :cubic_spline)

# Compact-support encodings: exact outside a transition band around each knot.
const _SPLINE_ENCODINGS = (:quadratic_spline, :cubic_spline)

# Half-width of the spline transition band for smoothing `eps`. Each spline is
# the hinge convolved with a symmetric kernel on [-Δ, Δ] (a box for the
# quadratic, a triangle for the cubic), so its peak error, at the knot, is
# E[Z⁺] for that kernel: Δ/4 for the box and Δ/6 for the triangle. Both are
# set equal to softplus' ε·ln 2, so one `epsilon` means one worst-case error.
function _spline_halfwidth(eps::Float64, encoding::Symbol)
    encoding === :quadratic_spline && return 4 * log(2.0) * eps
    encoding === :cubic_spline && return 6 * log(2.0) * eps
    throw(ArgumentError(
        "encoding must be :quadratic_spline or :cubic_spline, got :$encoding"))
end

# A spline is exact outside ±Δ of each hinge only if neighboring transition
# bands do not overlap.
function _check_spline_width(hinges, eps::Float64, encoding::Symbol)
    knots = sort!(unique!([knot for (_, knot) in hinges]))
    gap = length(knots) < 2 ? Inf : minimum(diff(knots))
    Δ = _spline_halfwidth(eps, encoding)
    factor = encoding === :quadratic_spline ? "4" : "6"
    2Δ <= gap || throw(ArgumentError(
        "$encoding epsilon = $eps gives transition half-width " *
        "$(factor)·ln2·epsilon = $Δ, whose bands overlap neighboring hinges: " *
        "2·$(factor)·ln2·epsilon must not exceed the shortest hinge spacing $gap"))
    return nothing
end

# The cubic-spline hinge of half-width Δ and its first two derivatives. The
# hinge is max(0, z) convolved with the triangular density on [-Δ, Δ], which
# equals the cubic B-spline combination
#     [(z+Δ)³₊ − 2z³₊ + (z−Δ)³₊] / (6Δ²).
# Its second derivative is that triangle, so the hinge is C²; the third
# derivative jumps at −Δ, 0 and Δ. Evaluation is a branch and a few
# multiplications: no transcendental functions.
function _cubic_hinge(z, Δ)
    z <= -Δ && return zero(z)
    z >= Δ && return z
    return z <= 0 ? (z + Δ)^3 / (6Δ^2) : z + (Δ - z)^3 / (6Δ^2)
end
function _cubic_hinge_d1(z, Δ)
    z <= -Δ && return zero(z)
    z >= Δ && return one(z)
    return z <= 0 ? (z + Δ)^2 / (2Δ^2) : 1 - (Δ - z)^2 / (2Δ^2)
end
_cubic_hinge_d2(z, Δ) = max(zero(z), Δ - abs(z)) / Δ^2

# Smooth ReLU surrogate shared by the numeric oracle and the OPF expression
# builders. A plain branch keeps this type-stable and allocation-free inside the
# per-hinge sums; dispatching on `Val(encoding)` would force a dynamic dispatch
# on every hinge and turn an unknown encoding into a `MethodError`.
function _smooth_relu(z::Float64, eps::Float64, encoding::Symbol)
    encoding === :softplus && return eps * log1pexp(z / eps)
    encoding === :swish && return z * logistic(z / eps)
    if encoding === :quadratic_spline
        Δ = _spline_halfwidth(eps, encoding)
        return z <= -Δ ? 0.0 : (z >= Δ ? z : (z + Δ)^2 / (4Δ))
    end
    encoding === :cubic_spline &&
        return _cubic_hinge(z, _spline_halfwidth(eps, encoding))
    throw(ArgumentError(
        "encoding must be one of $(join(repr.(_SMOOTH_RELU_ENCODINGS), ", ")), got :$encoding"))
end

"""
    piecewise_linear_hull(breakpoints, values, lo, hi)
        -> (; upper, lower, upper_vertices, lower_vertices)

Convex hull of the graph of the continuous piecewise-linear function through
`breakpoints` and `values` (clamped flat outside the breakpoint interval) over
the input interval `[lo, hi]`:

```math
\\operatorname{conv}\\{(x, f(x)) : x \\in [\\ell, h]\\}
  = \\{(x, y) : x \\in [\\ell, h],\\; \\check f(x) \\le y \\le \\hat f(x)\\},
```

where ``\\hat f`` is the concave envelope (upper hull) and ``\\check f`` the
convex envelope (lower hull) of ``f`` on ``[\\ell, h]``. Both are
piecewise linear. `upper` and `lower` are vectors of affine pieces
`(slope, intercept)`, so that ``\\hat f(x) = \\min_k (a_k x + b_k)`` and
``\\check f(x) = \\max_k (a_k x + b_k)`` on the interval. The hull is therefore
described by the linear inequalities `y <= a*x + b` for each `upper` piece and
`y >= a*x + b` for each `lower` piece.

The hull is computed in exact rational arithmetic from the Float64 data. Each
returned intercept is then rounded outward (up for `upper`, down for `lower`)
until the piece lies on the correct side of every hull vertex, checked
exactly. The described set therefore contains the exact hull and exceeds it
by rounding only. `upper_vertices` and `lower_vertices` are the hull vertices
`(x, y)` from left to right, rounded to nearest, for plotting and reporting.

A volt-watt cap `P <= f(U)` needs only the `upper` pieces, and is exact when
`f` is concave on the interval. A volt-var law `Q == f(U)` relaxes to both
families. The narrower the interval, the closer the hull is to the curve;
on an interval inside one linear segment it is that segment. A degenerate
interval (`lo == hi`) returns the single point as one flat piece per side,
the upper intercept rounded up and the lower one rounded down.
"""
function piecewise_linear_hull(breakpoints::AbstractVector{<:Real},
                               values::AbstractVector{<:Real},
                               lo::Real, hi::Real)
    _piecewise_linear_hinges(breakpoints, values)       # validates the curve
    (isfinite(lo) && isfinite(hi)) || throw(ArgumentError(
        "hull interval must be finite, got [$lo, $hi]"))
    lo <= hi || throw(ArgumentError("hull interval needs lo <= hi, got [$lo, $hi]"))
    Rq = Rational{BigInt}
    xs = Rq.(Float64.(breakpoints))
    ys = Rq.(Float64.(values))
    l, h = Rq(Float64(lo)), Rq(Float64(hi))
    # Exact value of the clamped PWL function at a rational point.
    function f(x)
        x <= xs[1] && return ys[1]
        x >= xs[end] && return ys[end]
        k = searchsortedlast(xs, x)
        return ys[k] + (ys[k+1] - ys[k]) * (x - xs[k]) / (xs[k+1] - xs[k])
    end
    pts = [(x, f(x)) for x in sort!(unique!(vcat(l, h, filter(x -> l < x < h, xs))))]
    rnd(V) = [(Float64(x), Float64(y)) for (x, y) in V]
    if length(pts) == 1
        # A single point: each side is the flat piece through it, rounded
        # outward on its own (an interpolated ordinate need not be a Float64).
        y = pts[1][2]
        v = rnd(pts)
        return (upper=[(0.0, _round_outward(y, :upper))],
                lower=[(0.0, _round_outward(y, :lower))],
                upper_vertices=v, lower_vertices=copy(v))
    end
    upper_v = _exact_hull_chain(pts, :upper)
    lower_v = _exact_hull_chain(pts, :lower)
    return (upper=_outward_pieces(upper_v, :upper), lower=_outward_pieces(lower_v, :lower),
            upper_vertices=rnd(upper_v), lower_vertices=rnd(lower_v))
end

# ── Exact hull machinery (shared with the convex-hull droop encoding) ─────────

# The Float64 nearest to `q` on the outward side: ≥ q for :upper, ≤ q for :lower.
function _round_outward(q::Rational{BigInt}, side::Symbol)
    b = Float64(q)
    if side === :upper
        while Rational{BigInt}(b) < q; b = nextfloat(b); end
    else
        while Rational{BigInt}(b) > q; b = prevfloat(b); end
    end
    return b
end

# Upper (:upper) or lower (:lower) hull of points sorted by strictly increasing
# x, by a monotone chain in exact arithmetic; collinear points are dropped.
function _exact_hull_chain(pts::AbstractVector{<:Tuple{Rational{BigInt},Rational{BigInt}}},
                           side::Symbol)
    cross(o, a, b) = (a[1] - o[1]) * (b[2] - o[2]) - (a[2] - o[2]) * (b[1] - o[1])
    keep(c) = side === :upper ? c < 0 : c > 0
    H = Tuple{Rational{BigInt},Rational{BigInt}}[]
    for p in pts
        while length(H) >= 2 && !keep(cross(H[end-1], H[end], p))
            pop!(H)
        end
        push!(H, p)
    end
    return H
end

# Affine pieces (slope, intercept) in Float64, one per hull edge, each on the
# correct side of EVERY vertex of V in exact arithmetic (y ≤ a·x + b for :upper,
# ≥ for :lower). Then (piece − envelope) is piecewise linear with the same
# vertices, has its extremum at a vertex and keeps its sign, so the pieces
# contain the exact envelope on the whole interval.
function _outward_pieces(V::AbstractVector{<:Tuple{Rational{BigInt},Rational{BigInt}}},
                         side::Symbol)
    out = Tuple{Float64,Float64}[]
    for k in 1:length(V)-1
        (x1, y1), (x2, y2) = V[k], V[k+1]
        a = Float64((y2 - y1) / (x2 - x1))
        aq = Rational{BigInt}(a)
        need = side === :upper ? maximum(y - aq * x for (x, y) in V) :
                                 minimum(y - aq * x for (x, y) in V)
        push!(out, (a, _round_outward(need, side)))
    end
    return out
end
export piecewise_linear_hull

const _DROOP_LAW_KINDS = (:cap, :floor, :equality)

"""
    droop_window_restriction(breakpoints, values, lo, hi; law=:cap, margin=0.0)
        -> (; kept, pruned, class, pieces)

Restrict the continuous piecewise-linear function through `breakpoints` and
`values` (clamped flat outside the breakpoint interval) to the input window
`[lo, hi]`, and say which of its knots still matter for a control law of kind
`law`.

A knot is a breakpoint where the slope changes; a breakpoint between collinear
segments is not one. On the window, a knot at or outside it does not bend the
function: there the function equals the affine extension of the neighboring
segment, so the knot's hinge is constant or affine. `class` and `pieces`
describe this exact law on `[lo, hi]`, whatever the `margin`.

`margin` decides only which knots an encoding keeps: a knot `x̄` is pruned
when `x̄ ≤ lo - margin` or `x̄ ≥ hi + margin`, and kept otherwise, including a
knot just outside the window whose smoothing reaches into it. Set `margin` to
the half-width of an encoding's transition band (``\\Delta`` of the quadratic
or cubic spline) so that pruning leaves the encoded curve on the window
unchanged; `margin = 0` keeps exactly the knots inside the window.

Each knot is classified from the exact slope change (rational arithmetic on
the Float64 data): `:convex` where the slope increases, `:concave` where it
decreases. Whether a kept knot needs a nonconvex encoding depends on `law`:

| `law` | meaning | knots representable by linear rows |
|:--|:--|:--|
| `:cap` | ``y \\le f(u)`` (Volt-watt) | `:concave` |
| `:floor` | ``y \\ge f(u)`` | `:convex` |
| `:equality` | ``y = f(u)`` (Volt-var) | none |

Returns:

- `kept`: the knots the encoding keeps under `margin`, in increasing order,
  as `(; knot, kink, needs_encoding)`;
- `pruned`: the others, as `(; knot, kink, side, distance)` with `side` one
  of `:below` or `:above` and `distance ≥ margin` the gap to the window;
- `class`, of the exact law on `[lo, hi]`: `:affine` when no knot lies
  strictly inside the window, `:convex` when every such knot is representable
  for `law`, `:nonconvex` otherwise;
- `pieces`: for `:affine` and `:convex`, the linear rows that describe the
  law on the window exactly up to outward rounding, as
  `(; upper, lower)` vectors of `(slope, intercept)`: `y ≤ a*u + b` for each
  `upper` piece and `y ≥ a*u + b` for each `lower` piece (`upper` for a cap,
  `lower` for a floor, one of each for an affine equality). These are the
  envelopes of [`piecewise_linear_hull`](@ref), which coincide with the
  function on the window in these classes. `nothing` for `:nonconvex`.

The window must be finite with `lo ≤ hi`, and `margin` finite and
nonnegative. The restriction is exact only where the window holds at every
feasible point, for example where it is read from voltage limits that the
optimization enforces as hard constraints. The page
[Droop curves on the voltage window](@ref droop-window) explains the method.
"""
function droop_window_restriction(breakpoints::AbstractVector{<:Real},
                                  values::AbstractVector{<:Real},
                                  lo::Real, hi::Real;
                                  law::Symbol=:cap, margin::Real=0.0)
    _piecewise_linear_hinges(breakpoints, values)       # validates the curve
    law in _DROOP_LAW_KINDS || throw(ArgumentError(
        "law must be one of $(join(repr.(_DROOP_LAW_KINDS), ", ")), got :$law"))
    (isfinite(lo) && isfinite(hi)) || throw(ArgumentError(
        "window must be finite, got [$lo, $hi]"))
    lo <= hi || throw(ArgumentError("window needs lo <= hi, got [$lo, $hi]"))
    (isfinite(margin) && margin >= 0) || throw(ArgumentError(
        "margin must be finite and nonnegative, got $margin"))
    Rq = Rational{BigInt}
    xs = Rq.(Float64.(breakpoints))
    ys = Rq.(Float64.(values))
    l, h, m = Rq(Float64(lo)), Rq(Float64(hi)), Rq(Float64(margin))
    # Slopes of the flat left tail, the segments, and the flat right tail.
    slopes = vcat(zero(Rq), [(ys[i+1] - ys[i]) / (xs[i+1] - xs[i])
                             for i in 1:length(xs)-1], zero(Rq))
    representable(kink) = law === :cap ? kink === :concave :
                          law === :floor ? kink === :convex : false
    kept = NamedTuple{(:knot, :kink, :needs_encoding),Tuple{Float64,Symbol,Bool}}[]
    pruned = NamedTuple{(:knot, :kink, :side, :distance),Tuple{Float64,Symbol,Symbol,Float64}}[]
    for i in eachindex(xs)
        change = slopes[i+1] - slopes[i]
        iszero(change) && continue
        kink = change > 0 ? :convex : :concave
        x = xs[i]
        if x <= l - m
            push!(pruned, (knot=Float64(x), kink=kink, side=:below,
                           distance=_round_outward(l - x, :lower)))
        elseif x >= h + m
            push!(pruned, (knot=Float64(x), kink=kink, side=:above,
                           distance=_round_outward(x - h, :lower)))
        else
            push!(kept, (knot=Float64(x), kink=kink, needs_encoding=!representable(kink)))
        end
    end
    # The class describes the exact law on [lo, hi], whatever the margin: only
    # knots strictly inside the window bend it there.
    inside = [k for k in kept if l < Rq(k.knot) < h]
    class = isempty(inside) ? :affine :
            any(k -> k.needs_encoding, inside) ? :nonconvex : :convex
    pieces = if class === :nonconvex
        nothing
    else
        H = piecewise_linear_hull(breakpoints, values, lo, hi)
        empty = Tuple{Float64,Float64}[]
        law === :cap ? (upper=H.upper, lower=empty) :
        law === :floor ? (upper=empty, lower=H.lower) :
        (upper=H.upper, lower=H.lower)
    end
    return (kept=kept, pruned=pruned, class=class, pieces=pieces)
end
export droop_window_restriction

"""
    opf_piecewise_linear_expression(ctx, input, breakpoints, values;
                                    epsilon) -> expression

Build a smooth JuMP expression for the continuous PWL function through
`breakpoints` and `values`, clamped flat outside the breakpoint interval. The
method is implemented by the OPF extension and requires JuMP plus a compatible
optimizer to be loaded.

`input` may be a JuMP variable or scalar expression. All curve data are fixed,
finite real numbers; `breakpoints` must be strictly increasing. The finite,
positive `epsilon` is the absolute softplus width in the same working units as
`input` and `breakpoints`. `values` determine the expression's output units.

Operator registration is cached by `epsilon` in `ctx`, so any number of curves
in one staged OPF context can share the same analytic smooth-ReLU operator. The
expression follows the context's `softplus` build mode: the numerically stable
registered softplus operator by default, the native `log1p(exp(⋅))` expression
selected with `softplus=:builtin`, or the native `logistic` primitive selected
with `softplus=:swish`. The Swish mode is intended for solvers that expose a
native logistic operator, such as Gurobi. Under `droop_encoding=:quadratic_spline`
or `:cubic_spline` the expression uses that spline (with the same `epsilon`
meaning, see [`piecewise_linear_value`](@ref)) and refuses an `epsilon` whose
transition bands would overlap. Curve construction does not add
constraints or modify the staged OPF lifecycle.

Use [`opf_bases`](@ref) to convert physical breakpoints and values to model
working units before calling this function. Use [`piecewise_linear_value`](@ref)
for exact numeric evaluation or for the corresponding smooth numeric oracle.
"""
function opf_piecewise_linear_expression end

# Functions that can make a JuMP model accept the `MOI.Complements` pairs of
# `droop_encoding = :complementarity` when its solver does not accept them as
# written but does accept a reformulated pair natively. Each takes the model,
# adds bridges if it applies, and returns whether it did. Package extensions
# register here (`BMOPFMathOptComplementsExt`, for CCOpt) so that the OPF
# extension needs no dependency on them.
const _COMPLEMENTARITY_BRIDGE_PROVIDERS = Function[]
export opf_piecewise_linear_expression

"""
    solve_opf(net::Dict{String,Any}; optimizer=<default>, t_index::Int=1,
              per_unit::Bool=true, s_base::Float64=1e6, scaling_policy=nothing,
              volt_var_watt_eps::Float64=2e-3,
              softplus::Symbol=:user_defined, build_spec=OpfBuildSpec(),
              verbose::Bool=false, solver_options=(),
              model_hook!=nothing, solution_hook!=nothing,
              marginal_prices=false, duals=false,
              global_bound=false, objective_scale=:auto,
              operability=false) -> Dict{String,Any}

Solve the four-wire rectangular current-voltage (IVR-EN) optimal power flow
on a BMOPF network dict. Requires JuMP and a compatible optimizer to be loaded
in the calling environment before calling this function. Without an explicit
`optimizer`, the first loaded of Ipopt, MadNLP and POUNCE (`Pounce.jl`) is used,
in that order; see the [solver guide](@ref solvers-choosing).

When `per_unit=true` (the default) the model is built and solved in per-unit
(``V_{base}`` propagated from the source bus through transformers; ``S_{base}`` = `s_base`
VA, default 1 MVA; a DC network is scaled against its fixed-voltage anchor).
All results are returned in SI units regardless. Per-unit conditioning is
particularly important for DC networks, whose converter ports couple voltage
and current bilinearly; pass `per_unit=false` only to reproduce a raw-SI solve.

For controlled nondimensionalization experiments, pass [`OpfScaling`](@ref).
An explicit `scaling_policy` is authoritative over the legacy `per_unit` and
`s_base` keywords. `OpfScaling(:classic)` selects the legacy convention,
`OpfScaling(:si)` selects raw SI coordinates, and the custom form accepts
explicit per-bus voltage bases plus system-wide or zone-local power bases while
enforcing the dimensional identities assumed by the IVR equations. The
effective coordinate system is recorded by [`opf_diagnostic_schema`](@ref) and
`opf_research_provenance(ctx)`.

Solver tolerances are absolute in the model's coordinates. In per-unit, Ipopt's
default `constr_viol_tol = 1e-4` is 100 W at a 1 MVA base, and `solve_opf` does
not tighten it. A square problem, such as an OPF with every decision pinned,
can stop at that residual and still report `LOCALLY_SOLVED`; for such a solve,
pass a tight `constr_viol_tol` or solve in SI, and check the physical residual.
[Choosing a scaling mode](@ref scaling-modes) compares the modes and their
risks.

An objective whose largest gradient entry at the start is below 1 is divided by
that entry before the solver sees it (`objective_scale = :auto`), so that small
prices do not fall below the solver's absolute tolerances. Results,
duals and `JuMP.objective_value` are those of the unscaled problem. Pass a
positive number to fix the scale, or `:off` to hand the solver the objective as
written; see [Objective scaling](@ref objective-scaling).

## Solver control and formulation extension

- `verbose=true` streams the solver log (by default the model is silenced).
- `solver_options` is an iterable of `name => value` pairs applied as raw
  solver attributes, e.g. `solver_options = ["max_iter" => 3000, "tol" => 1e-9]`
  for Ipopt. Applied after the problem's own defaults, so user options win.
- `build_spec` assigns typed native/custom device ownership and coefficient
  providers. See [`OpfBuildSpec`](@ref) and the differentiable-extensions guide.
- `softplus=:user_defined` uses the stable registered nonlinear operator.
  Pass `softplus=:builtin` explicitly for wrappers such as DiffOpt that reject
  `MOI.UserDefinedFunction`; the native expression has a narrower safe range.
  Pass `softplus=:swish` to emit `z * logistic(z / epsilon)` using a native
  logistic primitive. This mode is solver-specific and does not retain the
  softplus surrogate's monotonicity or convexity.
- A load or a fixed injection on a part of the network that nothing supplies is
  refused with an `ArgumentError` that names the buses and devices, unless
  `model_hook!` or `build_spec` changes the model
  (see [Parts of the network without a supply](@ref howto-unsupplied-islands)).
- `model_hook!` is the formulation extension point: a function `hook!(ctx)`
  called after the standard model is built and **before** KCL is enforced and
  the model is solved. Use [`opf_model`](@ref), [`opf_network`](@ref),
  [`opf_bases`](@ref), semantic key constructors plus [`opf_object`](@ref), and
  [`add_terminal_injection!`](@ref). The concrete context fields are internal.

  **Units.** With `per_unit=true` (the default) the model — and therefore every
  native model variable is in per-unit, so any physical-unit literal in a hook
  must be scaled by the matching base. `opf_bases(ctx)` returns the raw
  per-unit metadata as a NamedTuple with `s_base` (a compatibility/reference
  value), per-bus `v_base`/`i_base`/`z_base`/`y_base` Dicts and the DC
  `v_dc_base`/`i_dc_base`/`z_dc_base`, or `nothing` in SI mode
  (`per_unit=false`). Under a zone-local or otherwise nonuniform policy,
  use `opf_coordinate_bases(ctx, bus).power` for a hook literal at a
  particular bus; this returns `1.0` in SI mode. A watt cap at `bus1`, for
  instance, becomes
  `expr <= P_watts / opf_coordinate_bases(ctx, "bus1").power`.

  Example — cap one generator's phase-a active power at 5 kW:

  ```julia
  result = solve_opf(net; model_hook! = ctx -> begin
      model = opf_model(ctx)
      vr = opf_object(ctx, opf_bus_voltage_key("bus1", "a"))
      vi = opf_object(ctx,
          opf_bus_voltage_key("bus1", "a"; component=:imag))
      crg = opf_object(ctx, opf_generator_current_key("g1", 1))
      cig = opf_object(ctx,
          opf_generator_current_key("g1", 1; component=:imag))
      sb = opf_coordinate_bases(ctx, "bus1").power
      JuMP.@constraint(model, vr*crg + vi*cig <= 5_000.0 / sb)
  end)
  ```

- `solution_hook!` is the companion post-solve extraction point: a function
  `hook!(ctx, result)` called after the solve and the engine's own result
  extraction, but **before** per-unit unwrapping. The model is still live, so a
  hook can read `JuMP.value` of the custom variables it declared in a
  `model_hook!` (capture them in a shared closure) and append its own keys to
  the `result` dict. Because it runs in the model's units (per-unit by default),
  the hook must scale its outputs to SI via the matching
  `opf_coordinate_bases(ctx, bus).power` (or another local coordinate base) so
  they sit alongside the engine's SI results; the standard per-unit keys are
  unwrapped automatically but custom keys are not.

  A hook device that wants to be counted in `profile_solution`'s network
  power-balance check writes its **net terminal power** (SI, generator sign:
  positive = into the network) to `result["custom_injection"] =
  Dict("p"=>…, "q"=>…)`. Without this, a correct solve with a custom device
  trips a spurious `E.SOL.POWER_BALANCE` because the balance can't see the
  device's injection. The device's terminal currents are not reported, so the
  nodal balance is not assessed and the verdict is `indeterminate`
  (`W.SOL.CHECK_UNASSESSED`), never `checks_passed`.

  Example — extract a battery's dispatch (declared in `model_hook!` and captured
  in `bat`) and register it for power balance:

  ```julia
  bat = Dict{Symbol,Any}()   # shared between the two hooks
  result = solve_opf(net;
      model_hook! = ctx -> begin
          # … declare crb/cib, add P/Q constraints, stamp KCL … then:
          bat[:P] = P_expr; bat[:Q] = Q_expr        # JuMP expressions
      end,
      solution_hook! = (ctx, result) -> begin
          sb = opf_coordinate_bases(ctx, "bus1").power
          p_W  = JuMP.value(bat[:P]) * sb           # per-unit → SI watts
          q_var = JuMP.value(bat[:Q]) * sb
          result["battery"] = Dict("bat1" => Dict("p"=>p_W, "q"=>q_var))
          result["custom_injection"] = Dict("p"=>p_W, "q"=>q_var)
      end)
  ```

## Smart-IBR Volt-var / Volt-watt

An IBR whose `control_profile` declares a `volt_var` and/or `volt_watt`
sub-object follows a voltage-dependent droop: Volt-watt caps active power,
`P_k ≤ p_base · f^VW(|U_k|)`, and Volt-var pins reactive power to the curve,
`Q_k = q_base · f^VV(|U_k|)`. Each piecewise-linear characteristic is encoded as
a sum of shifted/scaled smooth-ReLU terms so the model stays differentiable for
Ipopt; the default softplus encoding is monotone and convex. Set
`softplus=:swish` to emit a native `logistic` primitive as
`z * logistic(z / ε)` for compatible solver backends such as Gurobi. Swish is
solver-specific and is not monotone or convex near each hinge, so validate its
signed smoothing error and physical bounds. `volt_var_watt_eps` is the relative
corner-smoothing (smaller → sharper kinks, larger → smoother). Breakpoint voltages are SI volts
of the quantity the law's `voltage_reference` names, regardless of `per_unit`.
Supported for `SINGLE_PHASE` and `FOUR_LEG` IBRs; a curve on a `THREE_LEG` IBR
is refused (`E.INT.DROOP_UNSUPPORTED`). A Volt-watt cap can stand beside a
constant power factor; a Volt-var curve cannot. Default characteristics for a region (e.g. AS/NZS
4777.2:2020 "Australia A" for Queensland) can be injected by `augment_case`
via the `[augment.smart_ibr]` config section.

Returns a results dict with keys:
- `"termination_status"` — JuMP termination status string
- `"objective"` — optimal default-objective cost rate (currency/hour); custom
  `model_hook!` objectives retain whatever units the caller defines
- `"solve_time"` — wall-clock solve time (s)
- `"bus"` — per-bus voltage results: `"vr"`, `"vi"`, `"vm"`, `"va"` per terminal
- `"line"` — per-line from/to current results per conductor
- `"generator"` — per-generator P/Q dispatch results
- `"voltage_source"` — per-source current injection results
- `"initialisation"` — per-bus, per-terminal Ipopt start values:
  `"vr_init"`, `"vi_init"`, `"vm_init"`, `"va_init"` (SI, same units as `"bus"`).
  Always present. Pass to [`profile_solution`](@ref) to diagnose convergence issues.
- `"next_steps"` — present only when the termination status is not a success:
  ordered `id`/`text`/`page`/`url` records naming the diagnostics to run next
- `"check"` — present only with `check=:warn` or `check=:error`: the ERROR
  Findings `analyze` reported before the solve
"""
function solve_opf end
export solve_opf

"""
    solve_feasibility_opf(net::Dict{String,Any}; optimizer=nothing, t_index::Int=1,
                          softplus::Symbol=:user_defined,
                          build_spec=OpfBuildSpec(), objective_scale=:auto)
        -> Dict{String,Any}

Feasibility-relaxed variant of [`solve_opf`](@ref). Adds elastic slack current
injections at every non-source bus terminal so that KCL can always be satisfied,
then minimizes the L2² norm of those slacks.

The added variables can absorb KCL residuals at the terminals where they are
present, but they do not relax contradictory hard bounds or guarantee convergence
of the nonconvex NLP. For a converged solve, non-zero slacks identify where that
relaxed solution paid to violate KCL; they are diagnostic evidence rather than a
global infeasibility certificate. Use [`diagnose_infeasibility`](@ref) to
interpret the result.

Requires JuMP and a compatible optimizer (same as `solve_opf`).
`objective_scale` scales the slack objective as in `solve_opf`
([Objective scaling](@ref objective-scaling)).
For cases with Volt-var/Volt-watt profiles, pass `softplus=:builtin` explicitly
when using a DiffOpt nonlinear wrapper; its current backend rejects the stable
default's user-defined nonlinear operator. Pass `softplus=:swish` for a native
`logistic`-based encoding on a solver that supports that primitive.

Additional result keys beyond `solve_opf`:
- `"objective"`                  — squared-slack metric in solver working
  coordinates (plus the transformer tie-break); use the SI slack fields below
  for physical interpretation
- `"slack_injections"`        — per-bus, per-terminal `cs_r`, `cs_i`, `cs_mag` (A)
- `"total_slack_magnitude_A"` — L2 norm of all slack injections (A)
- `"is_feasibility_opf"`      — always `true`, used by `diagnose_infeasibility`
"""
function solve_feasibility_opf end
export solve_feasibility_opf

"""
    solve_pf(net::Dict{String,Any}; optimizer=<default>, t_index::Int=1,
             per_unit::Bool=true, s_base::Float64=1e6, scaling_policy=nothing,
             volt_var_watt_eps::Float64=2e-3, softplus::Symbol=:user_defined,
             build_spec=OpfBuildSpec(), objective_scale=:auto,
             check::Symbol=:none, check_config) -> Dict{String,Any}

Determined four-wire rectangular current-voltage (IVR-EN) power flow on a BMOPF
network dict. Same device models as [`solve_opf`](@ref), with **no objective**
and operational bounds removed: fixed source voltages, constant-power injections, and
exact KCL fully determine the nodal state.

Device current/thermal limits, AC voltage bounds, line angle-difference windows
and voltage-source P/Q bounds are ignored. An IBR's P/Q bounds, DC-link power
range and control laws, and `dc_bus` voltage bounds, are kept. A transformer's
nameplate (`s_rating`, or an `n_winding` winding's `s_max`) is reported, not
imposed: each capped coil's apparent power `s` and its share `s_max` are in the
result, and [`solution_check`](@ref) reports a coil above its share as
`E.SOL.THERMAL_VIOLATION`. A lightly loaded bank can have one overloaded coil.
Use `solve_opf` when operational limits must hold.

Generators must be **fixed setpoints** (`p_min == p_max` and `q_min == q_max`); a
non-degenerate range is rejected, since a power flow has no objective to choose a
dispatch within the range. IBRs under a `control_profile` are voltage-
dependent and remain determined.

Requires JuMP and a compatible optimizer (same as `solve_opf`). The result dict matches
`solve_opf`'s structure plus `"is_power_flow" => true`, including
`"next_steps"` after a solve that did not succeed. The `check` keyword
(`:none`, `:warn`, `:error`) runs [`analyze`](@ref) before the solve, with
`check_config` as its configuration, as for `solve_opf`, and `:error` throws a [`CaseCheckError`](@ref) on ERROR Findings.
`volt_var_watt_eps` is the relative smoothing width of the droop curves, as for
`solve_opf`. For cases with Volt-var/Volt-watt profiles, pass `softplus=:builtin` explicitly
when using a DiffOpt nonlinear wrapper; its current backend rejects the stable
default's user-defined nonlinear operator. Pass `softplus=:swish` for a native
`logistic`-based encoding on a solver that supports that primitive.
"""
function solve_pf end
export solve_pf

"""
    OpfModelKey(kind, family, index=nothing)

Stable semantic identifier for an object in a staged OPF model. `kind` is
typically `:variable`, `:expression`, or `:constraint`; `family` identifies the
physical/model quantity (for example `:vr`, `:tap`, or a downstream package's
own symbol); and `index` identifies the component/terminal/phase.

Keys are intentionally independent of JuMP and extensible by downstream
packages. Use [`register_opf_object!`](@ref) and [`opf_object`](@ref) rather than
depending on the internal layout of `ctx.vars`.
"""
struct OpfModelKey
    kind::Symbol
    family::Symbol
    index
end

OpfModelKey(kind::Symbol, family::Symbol) = OpfModelKey(kind, family, nothing)

Base.:(==)(a::OpfModelKey, b::OpfModelKey) =
    a.kind == b.kind && a.family == b.family && a.index == b.index
Base.isequal(a::OpfModelKey, b::OpfModelKey) =
    isequal(a.kind, b.kind) && isequal(a.family, b.family) &&
    isequal(a.index, b.index)
Base.hash(key::OpfModelKey, h::UInt) =
    hash(key.index, hash(key.family, hash(key.kind, h)))

"""
    OpfSemanticBlock(id, kind, members, components, quantity, physical_unit;
                     set_contract=:none, model_to_canonical=I,
                     reference_physical_scale=nothing,
                     reference_scale_source=nothing, owner=:BMOPFTools,
                     metadata=Dict())

Authoritative declaration that registered OPF objects form one semantic
coordinate or residual block. `members` are ordered model coordinates;
`components` name the corresponding canonical outputs (for example
`[:real, :imag]` or `[:active, :reactive]`). `model_to_canonical` maps the
ordered model components into that canonical component basis before physical
unit scaling is applied.

`reference_physical_scale` is an optional positive device or operating scale
for nondimensionalization experiments. It is not the model-to-SI coordinate
conversion and its provenance must be stated in `reference_scale_source`.
The declaration is metadata only: registering a block never changes the model.
"""
struct OpfSemanticBlock
    id::String
    kind::Symbol
    members::Vector{OpfModelKey}
    components::Vector{Symbol}
    quantity::Symbol
    physical_unit::Symbol
    set_contract::Symbol
    model_to_canonical::Matrix{Float64}
    reference_physical_scale::Union{Nothing,Float64}
    reference_scale_source::Union{Nothing,String}
    owner::Symbol
    metadata::Dict{String,Any}
end

function OpfSemanticBlock(
    id::AbstractString,
    kind::Symbol,
    members,
    components,
    quantity::Symbol,
    physical_unit::Symbol;
    set_contract::Symbol = :none,
    model_to_canonical = nothing,
    reference_physical_scale::Union{Nothing,Real} = nothing,
    reference_scale_source::Union{Nothing,AbstractString} = nothing,
    owner::Symbol = :BMOPFTools,
    metadata = Dict{String,Any}(),
)
    normalized_id = String(id)
    isempty(strip(normalized_id)) &&
        throw(ArgumentError("semantic-block id must not be empty"))
    kind in (:variable, :constraint) || throw(ArgumentError(
        "semantic-block kind must be :variable or :constraint",
    ))
    normalized_members = OpfModelKey[member for member in members]
    normalized_components = Symbol.(collect(components))
    dimension = length(normalized_members)
    dimension > 0 ||
        throw(ArgumentError("semantic block must contain at least one member"))
    length(normalized_components) == dimension || throw(DimensionMismatch(
        "semantic-block member and component lengths differ",
    ))
    length(unique(normalized_members)) == dimension ||
        throw(ArgumentError("semantic-block members must be unique"))
    length(unique(normalized_components)) == dimension ||
        throw(ArgumentError("semantic-block components must be unique"))
    all(member -> member.kind == kind, normalized_members) ||
        throw(ArgumentError("every semantic-block member must match block kind"))
    set_contract in (:none, :zero_equality, :scalar_bounds, :euclidean_ball) ||
        throw(ArgumentError(
            "unsupported semantic-block set contract; use :none, " *
            ":zero_equality, :scalar_bounds, or :euclidean_ball"))
    kind == :variable && set_contract != :none && throw(ArgumentError(
        "variable semantic blocks must use set_contract=:none",
    ))
    transform = isnothing(model_to_canonical) ?
        Matrix{Float64}(I, dimension, dimension) :
        Matrix{Float64}(model_to_canonical)
    size(transform) == (dimension, dimension) || throw(DimensionMismatch(
        "semantic-block canonical transform must be $dimension-by-$dimension",
    ))
    all(isfinite, transform) || throw(ArgumentError(
        "semantic-block canonical transform must be finite",
    ))
    inverse = try
        inv(transform)
    catch exception
        throw(ArgumentError(
            "semantic-block canonical transform must be nonsingular: " *
            sprint(showerror, exception),
        ))
    end
    all(isfinite, inverse) || throw(ArgumentError(
        "semantic-block canonical transform has a non-finite inverse",
    ))
    scale = isnothing(reference_physical_scale) ? nothing :
        Float64(reference_physical_scale)
    !isnothing(scale) && (!isfinite(scale) || scale <= 0) &&
        throw(ArgumentError(
            "reference_physical_scale must be finite and positive",
        ))
    source = isnothing(reference_scale_source) ? nothing :
        String(reference_scale_source)
    !isnothing(scale) && (isnothing(source) || isempty(strip(source))) &&
        throw(ArgumentError(
            "a reference physical scale requires nonempty provenance",
        ))
    return OpfSemanticBlock(
        normalized_id,
        kind,
        normalized_members,
        normalized_components,
        quantity,
        physical_unit,
        set_contract,
        transform,
        scale,
        source,
        owner,
        Dict{String,Any}(string(key) => value for (key, value) in metadata),
    )
end

function _opf_rectangular_family(component::Symbol, real_family::Symbol,
                                 imaginary_family::Symbol)
    component == :real && return real_family
    component == :imag && return imaginary_family
    throw(ArgumentError("component must be :real or :imag"))
end

function _opf_positive_position(position::Integer, label::AbstractString)
    position isa Bool && throw(ArgumentError(
        "$label must be a positive integer, not Bool"))
    position >= 1 || throw(ArgumentError("$label must be a positive integer"))
    return Int(position)
end

"""Return the native real/imaginary bus-terminal voltage key."""
function opf_bus_voltage_key(bus::AbstractString, terminal::AbstractString;
                             component::Symbol=:real)
    family = _opf_rectangular_family(component, :vr, :vi)
    return OpfModelKey(:variable, family, (String(bus), String(terminal)))
end

"""Return the native real/imaginary perfect-ground current key."""
function opf_ground_current_key(bus::AbstractString, terminal::AbstractString;
                                component::Symbol=:real)
    family = _opf_rectangular_family(component, :cr_gnd, :ci_gnd)
    return OpfModelKey(:variable, family, (String(bus), String(terminal)))
end

"""Return the native line-current key for a conductor and branch side."""
function opf_line_current_key(line::AbstractString, conductor::Integer;
                              side::Symbol=:from, component::Symbol=:real)
    side in (:from, :to) || throw(ArgumentError("side must be :from or :to"))
    families = side == :from ? (:cr_fr, :ci_fr) : (:cr_to, :ci_to)
    family = _opf_rectangular_family(component, families...)
    index = (String(line), _opf_positive_position(conductor, "conductor"))
    return OpfModelKey(:variable, family, index)
end

"""Return the native switch-current key for a conductor."""
function opf_switch_current_key(switch_id::AbstractString, conductor::Integer;
                                component::Symbol=:real)
    family = _opf_rectangular_family(component, :cr_sw, :ci_sw)
    index = (String(switch_id), _opf_positive_position(conductor, "conductor"))
    return OpfModelKey(:variable, family, index)
end

"""Return the native load-current key for a phase/conductor position."""
function opf_load_current_key(load::AbstractString, conductor::Integer;
                              component::Symbol=:real)
    family = _opf_rectangular_family(component, :crd, :cid)
    index = (String(load), _opf_positive_position(conductor, "conductor"))
    return OpfModelKey(:variable, family, index)
end

"""Return the native generator-current key for a phase/conductor position."""
function opf_generator_current_key(generator::AbstractString,
                                   conductor::Integer;
                                   component::Symbol=:real)
    family = _opf_rectangular_family(component, :crg, :cig)
    index = (String(generator), _opf_positive_position(conductor, "conductor"))
    return OpfModelKey(:variable, family, index)
end

"""Return the native voltage-source current key for a conductor position."""
function opf_voltage_source_current_key(source::AbstractString,
                                        conductor::Integer;
                                        component::Symbol=:real)
    family = _opf_rectangular_family(component, :cr_src, :ci_src)
    index = (String(source), _opf_positive_position(conductor, "conductor"))
    return OpfModelKey(:variable, family, index)
end

"""Return the native two-winding transformer-current key."""
function opf_transformer_current_key(transformer::AbstractString, side::Symbol,
                                     conductor::Integer;
                                     component::Symbol=:real)
    side in (:from, :to) || throw(ArgumentError("side must be :from or :to"))
    family = _opf_rectangular_family(component, :cr_xf, :ci_xf)
    side_index = side == :from ? "fr" : "to"
    index = (String(transformer), side_index,
             _opf_positive_position(conductor, "conductor"))
    return OpfModelKey(:variable, family, index)
end

"""Return the native scalar transformer-tap key."""
opf_transformer_tap_key(transformer::AbstractString) =
    OpfModelKey(:variable, :tap, String(transformer))

"""Return the native per-regulator transformer-tap key."""
function opf_transformer_tap_key(transformer::AbstractString,
                                 regulator::Integer)
    index = (String(transformer),
             _opf_positive_position(regulator, "regulator"))
    return OpfModelKey(:variable, :tap, index)
end

"""
    opf_transformer_tap_reciprocal_key(transformer)

Return the key of the reciprocal-ratio auxiliary `inv_neff` of a `wye_delta`
or `delta_wye` transformer with a free tap. The model pins it by
`n_eff * inv_neff == 1` (constraint family `:transformer_tap_reciprocal`), and
its bound rows are `:inv_neff_lower_bound` and `:inv_neff_upper_bound`. A fixed
tap has no such variable.
"""
opf_transformer_tap_reciprocal_key(transformer::AbstractString) =
    OpfModelKey(:variable, :inv_neff, String(transformer))

"""Return the native n-winding transformer-current key."""
function opf_nwinding_current_key(transformer::AbstractString,
                                  winding::Integer, conductor::Integer;
                                  component::Symbol=:real)
    family = _opf_rectangular_family(component, :cr_nw, :ci_nw)
    index = (String(transformer),
             _opf_positive_position(winding, "winding"),
             _opf_positive_position(conductor, "conductor"))
    return OpfModelKey(:variable, family, index)
end

"""Return the native inverter/IBR current key for a phase position."""
function opf_ibr_current_key(ibr::AbstractString, conductor::Integer;
                             component::Symbol=:real)
    family = _opf_rectangular_family(component, :cri, :cii)
    index = (String(ibr), _opf_positive_position(conductor, "conductor"))
    return OpfModelKey(:variable, family, index)
end

"""Return the native active/reactive power auxiliary key for one IBR phase."""
function opf_ibr_power_key(ibr::AbstractString, phase::Integer;
                           component::Symbol=:active)
    family = component == :active ? :p_ibr :
             component == :reactive ? :q_ibr :
             throw(ArgumentError("component must be :active or :reactive"))
    return OpfModelKey(:variable, family,
                       (String(ibr), _opf_positive_position(phase, "phase")))
end

"""Return the native monitored-voltage-magnitude auxiliary key for one IBR phase.

`reference` may be `:pg`, `:pn`, or `:pp` for the per-phase monitored
magnitude, or the corresponding `:_averaged` form for the actual shared
controller input when phase magnitudes are averaged. The averaged key refers
to a registered expression rather than a per-phase voltage variable.

A magnitude exists in the model only when a Volt-var or Volt-watt curve of
the IBR monitors it. For a `SINGLE_PHASE` IBR (`controller = :single`),
`:single_pg` is registered when a curve reads the phase-to-ground voltage and
`:single_diff` when a curve reads the terminal-pair voltage; an IBR without a
control curve registers neither.
"""
function opf_ibr_voltage_magnitude_key(
    ibr::AbstractString,
    phase::Integer;
    reference::Symbol,
    controller::Symbol,
)
    reference in (:pg, :pn, :pp, :pg_averaged, :pn_averaged, :pp_averaged,
                  :single_pg, :single_diff) ||
        throw(ArgumentError("unsupported voltage-magnitude reference '$reference'"))
    kind = reference in (:pg_averaged, :pn_averaged, :pp_averaged) ?
           :expression : :variable
    return OpfModelKey(kind, :u_ibr,
                       (String(ibr), _opf_positive_position(phase, "phase"),
                        String(reference), String(controller)))
end

"""Return the native signed DC bus-terminal voltage key."""
opf_dc_voltage_key(bus::AbstractString, terminal::AbstractString) =
    OpfModelKey(:variable, :v_dc, (String(bus), String(terminal)))

"""Return the native perfect-ground DC-current key."""
opf_dc_ground_current_key(bus::AbstractString, terminal::AbstractString) =
    OpfModelKey(:variable, :idc_gnd, (String(bus), String(terminal)))

"""Return the native DC branch-current key for a conductor."""
function opf_dc_branch_current_key(branch::AbstractString, conductor::Integer)
    index = (String(branch), _opf_positive_position(conductor, "conductor"))
    return OpfModelKey(:variable, :idc_br, index)
end

"""Return the native AC/DC converter DC-port current key."""
opf_converter_dc_current_key(ibr::AbstractString) =
    OpfModelKey(:variable, :idc_conv, String(ibr))

"""Return the native constant-power DC-load current key."""
opf_dc_load_current_key(load::AbstractString) =
    OpfModelKey(:variable, :idc_load, String(load))

"""Return the native DC-source current key."""
opf_dc_source_current_key(source::AbstractString) =
    OpfModelKey(:variable, :idc_src, String(source))

"""Return the native dispatched DC-source power key."""
opf_dc_source_power_key(source::AbstractString) =
    OpfModelKey(:variable, :pdc_src, String(source))

"""
    OpfParameterScope(kind, id=nothing)

Research-facing scope attached to an [`OpfParameterBinding`](@ref). `kind` is
one of `:global`, `:snapshot`, or `:scenario`. `id` is deliberately untyped so
an extension can use its own stable time/scenario identifier without BMOPFTools
prescribing a multi-period data model.
"""
struct OpfParameterScope
    kind::Symbol
    id
    function OpfParameterScope(kind::Symbol, id=nothing)
        kind in (:global, :snapshot, :scenario) || throw(ArgumentError(
            "OPF parameter scope must be :global, :snapshot, or :scenario"))
        kind == :global && id !== nothing && throw(ArgumentError(
            "a global OPF parameter scope cannot have an id"))
        return new(kind, id)
    end
end

"""
    OpfParameterBinding

Immutable metadata for a caller-owned JuMP parameter linked to one or more
semantic OPF decision variables. The link convention is
`target = to_working_scale * parameter`; consequently a reverse derivative
with respect to the input parameter includes this scale by the ordinary chain
rule. `input_unit` and `working_unit` are descriptive symbols, not an implicit
unit-conversion system.

The vectors contain live JuMP constraint references and are defensively copied
by [`opf_parameter_binding`](@ref) and [`opf_parameter_bindings`](@ref).
"""
struct OpfParameterBinding
    key::OpfModelKey
    parameter
    targets::Vector{OpfModelKey}
    links::Vector{Any}
    scope::OpfParameterScope
    aliases::Vector{Symbol}
    input_unit::Symbol
    working_unit::Symbol
    to_working_scale::Float64
    owner::Symbol
end

"""
    OpfRegularization

Explicit downstream declaration that a registered semantic objective term is a
regularization. `weight` and `units` describe its reported coefficient;
`term_key` identifies the objective contribution, `targets` identify the
regularized model quantities, and `purpose` records why the mathematical
problem was changed. BMOPFTools records this declaration but does not infer it
from arbitrary JuMP expressions or verify that the term is included in the
current model objective.
"""
struct OpfRegularization
    name::Symbol
    method::Symbol
    weight::Float64
    units::Symbol
    term_key::OpfModelKey
    targets::Vector{OpfModelKey}
    purpose::String
    owner::Symbol
    metadata::Dict{String,Any}
end

"""
    AbstractOpfScalingPolicy

Typed description of the coordinate system used to build an OPF model. Scaling
policies change coordinates only; they must not change the physical problem.
"""
abstract type AbstractOpfScalingPolicy end

"""
    SIUnitsScaling()

Build the model in its input SI units. This is the typed equivalent of the
legacy keyword `per_unit=false`.
"""
struct SIUnitsScaling <: AbstractOpfScalingPolicy end

"""
    ClassicPerUnitScaling(s_base=1e6)

The historical BMOPFTools per-unit convention: one system power base, voltage
bases propagated from the source through the network, and dimensionally
consistent current, impedance, and admittance bases derived from them.
"""
struct ClassicPerUnitScaling <: AbstractOpfScalingPolicy
    s_base::Float64
    function ClassicPerUnitScaling(s_base::Real=1e6)
        value = Float64(s_base)
        isfinite(value) && value > 0 || throw(ArgumentError(
            "s_base must be finite and positive, got $s_base"))
        return new(value)
    end
end

"""
    ConsistentPerUnitScaling(; s_base, voltage_bases,
                               dc_voltage_base=nothing, name=:custom)

An explicit, physically consistent nondimensionalization policy. A positive
voltage base must be supplied for every AC bus. Connected lines and switches
must share a voltage base and transformer-side bases must respect the declared
turns ratio; BMOPFTools validates these invariants before building a model.

Current, impedance, and admittance bases remain derived as `S/V`, `V^2/S`, and
`S/V^2`. This policy deliberately does not accept an independently chosen
current base: the present IVR equations assume those identities. A future
coordinate-transformation layer may relax that restriction by stamping the
required coefficients explicitly.
"""
struct ConsistentPerUnitScaling <: AbstractOpfScalingPolicy
    name::Symbol
    s_base::Float64
    voltage_bases::Dict{String,Float64}
    dc_voltage_base::Union{Nothing,Float64}
    function ConsistentPerUnitScaling(;
            s_base::Real,
            voltage_bases,
            dc_voltage_base::Union{Nothing,Real}=nothing,
            name::Symbol=:custom)
        sb = Float64(s_base)
        isfinite(sb) && sb > 0 || throw(ArgumentError(
            "s_base must be finite and positive, got $s_base"))
        isempty(String(name)) && throw(ArgumentError("scaling policy name cannot be empty"))
        vb = Dict{String,Float64}()
        for (bus, value) in voltage_bases
            base = Float64(value)
            isfinite(base) && base > 0 || throw(ArgumentError(
                "voltage base for bus $(repr(bus)) must be finite and positive, got $value"))
            vb[String(bus)] = base
        end
        dcb = dc_voltage_base === nothing ? nothing : Float64(dc_voltage_base)
        dcb === nothing || (isfinite(dcb) && dcb > 0) || throw(ArgumentError(
            "dc_voltage_base must be finite and positive, got $dc_voltage_base"))
        return new(name, sb, vb, dcb)
    end
end

"""
    ZonePerUnitScaling(; voltage_bases, power_bases,
                         dc_voltage_base=nothing, dc_power_base=nothing,
                         name=:zone_local, derivation=nothing)

Experimental coordinate policy with a voltage and power base for every AC bus.
Power bases must be constant inside each galvanically continuous zone (buses
joined by lines, closed switches or regulators, including neutral-only bonds);
they may change only across an isolating transformer. The corresponding current,
impedance, and admittance bases are derived locally as `S/V`, `V^2/S`, and
`S/V^2`.

Voltage bases must likewise be identical across directly shared conductors,
including `single_phase_autotransformer` common bushings and
`open_delta_regulator` straight-through phases. A dimensionless tap changes a
winding relation; it is not a coordinate boundary. Both regulator families are
qualified under this one-voltage-base, one-power-base invariant.

This policy changes coordinates, never the physical model. BMOPFTools validates
the complete network before constructing the working copy and rejects device
families whose cross-zone stamping has not yet been qualified. In particular,
the qualified implementation supports isolated `single_phase`, `center_tap`,
`wye_delta`, `delta_wye`, and `n_winding` transformers. Native lossless AC/DC
converters using `P`, `V`, or `droop` control are qualified with independent
AC-bus and DC power bases. Other isolating transformer subtypes and custom or
lossy converter builders remain unavailable until their covariance tests are
in place.

`derivation` is an optional record of how the bases were chosen. A policy that
derives its bases from the network, such as
[`OpfScaling(:zonal_ampacity)`](@ref OpfScaling), resolves to this type and
stores its zone table there; [`opf_scaling_policy_data`](@ref) reports it.
"""
struct ZonePerUnitScaling <: AbstractOpfScalingPolicy
    name::Symbol
    voltage_bases::Dict{String,Float64}
    power_bases::Dict{String,Float64}
    dc_voltage_base::Union{Nothing,Float64}
    dc_power_base::Union{Nothing,Float64}
    derivation::Union{Nothing,Dict{String,Any}}
    function ZonePerUnitScaling(;
            voltage_bases,
            power_bases,
            dc_voltage_base::Union{Nothing,Real}=nothing,
            dc_power_base::Union{Nothing,Real}=nothing,
            name::Symbol=:zone_local,
            derivation::Union{Nothing,AbstractDict}=nothing)
        isempty(String(name)) && throw(ArgumentError(
            "scaling policy name cannot be empty"))
        normalize_bases(values, label) = begin
            result = Dict{String,Float64}()
            for (bus, raw) in values
                value = Float64(raw)
                isfinite(value) && value > 0 || throw(ArgumentError(
                    "$label for bus $(repr(bus)) must be finite and positive, got $raw"))
                result[String(bus)] = value
            end
            result
        end
        vb = normalize_bases(voltage_bases, "voltage base")
        sb = normalize_bases(power_bases, "power base")
        dcv = dc_voltage_base === nothing ? nothing : Float64(dc_voltage_base)
        dcs = dc_power_base === nothing ? nothing : Float64(dc_power_base)
        dcv === nothing || (isfinite(dcv) && dcv > 0) || throw(ArgumentError(
            "dc_voltage_base must be finite and positive, got $dc_voltage_base"))
        dcs === nothing || (isfinite(dcs) && dcs > 0) || throw(ArgumentError(
            "dc_power_base must be finite and positive, got $dc_power_base"))
        der = derivation === nothing ? nothing :
            Dict{String,Any}(String(k) => deepcopy(v) for (k, v) in derivation)
        return new(name, vb, sb, dcv, dcs, der)
    end
end

"""
    ZonalAmpacityScaling(; mv_power_base=1e6, fallback_power_base=1e6,
                           lv_threshold=1000.0, name=:zonal_ampacity)

Zone-local per-unit coordinates whose power bases are derived from the network
when the model is built: low-voltage zones fed by an isolating transformer get
`S_base = V_base × (largest line or switch i_max in the zone)`, and source
zones, zones above `lv_threshold` volts line-to-line and zones that touch no
isolating transformer get `mv_power_base`. Construct it with
[`OpfScaling(:zonal_ampacity)`](@ref OpfScaling); the rule, its fallbacks and
its zone table are described in [`zonal_ampacity_bases`](@ref).

At build time the policy resolves to a [`ZonePerUnitScaling`](@ref
BMOPFTools.ZonePerUnitScaling) whose `derivation` records the zone table, so
[`opf_scaling_policy`](@ref) on a built model returns that resolved policy.
"""
struct ZonalAmpacityScaling <: AbstractOpfScalingPolicy
    name::Symbol
    mv_power_base::Float64
    fallback_power_base::Float64
    lv_threshold::Float64
    function ZonalAmpacityScaling(;
            mv_power_base::Real=1.0e6,
            fallback_power_base::Real=1.0e6,
            lv_threshold::Real=1000.0,
            name::Symbol=:zonal_ampacity)
        isempty(String(name)) && throw(ArgumentError(
            "scaling policy name cannot be empty"))
        check(x, label) = begin
            v = Float64(x)
            isfinite(v) && v > 0 || throw(ArgumentError(
                "$label must be finite and positive, got $x"))
            v
        end
        return new(name, check(mv_power_base, "mv_power_base"),
                   check(fallback_power_base, "fallback_power_base"),
                   check(lv_threshold, "lv_threshold"))
    end
end

"""
    OpfScaling(mode=:custom; kwargs...)

Construct the coordinate-scaling specification accepted by the staged OPF
builders. This is the preferred scaling entry point: it validates the
combination of arguments, while the policy types it returns are public but
not exported, and their fields may evolve.

Supported forms are:

  * `OpfScaling(:classic; power_base=1e6)` — the default system-base per-unit
    convention (`per_unit=true`), with voltage bases propagated from the source.
    Returns `ClassicPerUnitScaling`.
  * `OpfScaling(:si)` — raw SI coordinates (`per_unit=false`), for reproducing
    or benchmarking a raw-SI solve. Returns `SIUnitsScaling`.
  * `OpfScaling(; voltage_bases, power_base=...)` — explicit voltage bases for
    every AC bus with one system-wide power base, for conditioning
    experiments. Returns `ConsistentPerUnitScaling`.
  * `OpfScaling(; voltage_bases, power_bases=...)` — **experimental**: explicit
    voltage bases with a power base per galvanic zone, which may change only
    across an isolating transformer. Returns `ZonePerUnitScaling`.
  * `OpfScaling(:zonal_ampacity; mv_power_base=1e6, fallback_power_base=1e6,
    lv_threshold=1000.0)` — zone-local bases derived from the network when the
    model is built: low-voltage zones fed by an isolating transformer get
    `V_base × (largest i_max in the zone)`, so their enforced branch currents
    stay at or below about 1 per unit, and source and medium-voltage zones get
    `mv_power_base`. **Experimental**, as for the zone-local form. See
    [`zonal_ampacity_bases`](@ref) for the rule and its fallbacks. Returns
    `ZonalAmpacityScaling`.

Current, impedance, and admittance bases are always derived from voltage and
power bases. Supplying both `power_base` and `power_bases` is rejected.
`mv_power_base`, `fallback_power_base` and `lv_threshold` are accepted only by
`:zonal_ampacity`.

In every per-unit form, solver tolerances are measured in base units, and a
physical literal in a `model_hook!` must be divided by
`opf_coordinate_bases(ctx, bus).power`. See
[Choosing a scaling mode](@ref scaling-modes) for when to use each form and
its risks.
"""
function OpfScaling(
    mode::Symbol = :custom;
    name::Union{Nothing,Symbol} = nothing,
    power_base::Union{Nothing,Real} = nothing,
    voltage_bases = nothing,
    power_bases = nothing,
    dc_voltage_base::Union{Nothing,Real} = nothing,
    dc_power_base::Union{Nothing,Real} = nothing,
    mv_power_base::Union{Nothing,Real} = nothing,
    fallback_power_base::Union{Nothing,Real} = nothing,
    lv_threshold::Union{Nothing,Real} = nothing,
)
    mode in (:si, :classic, :custom, :zonal_ampacity) || throw(ArgumentError(
        "OPF scaling mode must be :si, :classic, :custom, or :zonal_ampacity, " *
        "got :$mode",
    ))
    zonal_kwargs = (mv_power_base, fallback_power_base, lv_threshold)
    if mode == :zonal_ampacity
        any(value -> !isnothing(value), (
            power_base, voltage_bases, power_bases,
            dc_voltage_base, dc_power_base,
        )) && throw(ArgumentError(
            "OpfScaling(:zonal_ampacity) derives its voltage and power bases " *
            "from the network; use mv_power_base, fallback_power_base and " *
            "lv_threshold to tune it",
        ))
        return ZonalAmpacityScaling(;
            name=something(name, :zonal_ampacity),
            mv_power_base=something(mv_power_base, 1.0e6),
            fallback_power_base=something(fallback_power_base, 1.0e6),
            lv_threshold=something(lv_threshold, 1000.0),
        )
    end
    any(value -> !isnothing(value), zonal_kwargs) && throw(ArgumentError(
        "mv_power_base, fallback_power_base and lv_threshold are only " *
        "accepted by OpfScaling(:zonal_ampacity)",
    ))
    if mode == :si
        name === nothing || throw(ArgumentError(
            "OpfScaling(:si) does not accept a policy name",
        ))
        any(value -> !isnothing(value), (
            power_base, voltage_bases, power_bases,
            dc_voltage_base, dc_power_base,
        )) && throw(ArgumentError("OpfScaling(:si) does not accept base data"))
        return SIUnitsScaling()
    elseif mode == :classic
        name === nothing || throw(ArgumentError(
            "OpfScaling(:classic) does not accept a policy name",
        ))
        voltage_bases === nothing || throw(ArgumentError(
            "OpfScaling(:classic) propagates voltage bases from the network",
        ))
        power_bases === nothing || throw(ArgumentError(
            "OpfScaling(:classic) accepts one power_base, not power_bases",
        ))
        dc_voltage_base === nothing && dc_power_base === nothing ||
            throw(ArgumentError(
                "OpfScaling(:classic) derives AC and DC bases from power_base",
            ))
        return ClassicPerUnitScaling(something(power_base, 1.0e6))
    end

    voltage_bases === nothing && throw(ArgumentError(
        "custom OPF scaling requires voltage_bases",
    ))
    power_base === nothing || power_bases === nothing || throw(ArgumentError(
        "supply either power_base or power_bases, not both",
    ))
    if power_bases === nothing
        power_base === nothing && throw(ArgumentError(
            "custom OPF scaling requires power_base or power_bases",
        ))
        dc_power_base === nothing || throw(ArgumentError(
            "dc_power_base is only meaningful with per-zone power_bases",
        ))
        return ConsistentPerUnitScaling(
            name=something(name, :custom),
            s_base=power_base,
            voltage_bases=voltage_bases,
            dc_voltage_base=dc_voltage_base,
        )
    end
    return ZonePerUnitScaling(
        name=something(name, :zone_local),
        voltage_bases=voltage_bases,
        power_bases=power_bases,
        dc_voltage_base=dc_voltage_base,
        dc_power_base=dc_power_base,
    )
end

"""Return a serializable, defensive description of an OPF scaling policy."""
function opf_scaling_policy_data(policy::AbstractOpfScalingPolicy)
    if policy isa SIUnitsScaling
        return Dict{String,Any}(
            "kind" => "si_units",
            "dimensionless" => false,
        )
    elseif policy isa ClassicPerUnitScaling
        return Dict{String,Any}(
            "kind" => "classic_per_unit",
            "dimensionless" => true,
            "s_base" => policy.s_base,
            "voltage_base_source" => "network_propagation",
            "derived_base_identities" => ["I=S/V", "Z=V^2/S", "Y=S/V^2"],
        )
    end
    if policy isa ConsistentPerUnitScaling
        custom = policy
        return Dict{String,Any}(
            "kind" => "consistent_per_unit",
            "name" => string(custom.name),
            "dimensionless" => true,
            "s_base" => custom.s_base,
            "voltage_bases" => Dict(custom.voltage_bases),
            "dc_voltage_base" => custom.dc_voltage_base,
            "derived_base_identities" => ["I=S/V", "Z=V^2/S", "Y=S/V^2"],
        )
    end
    if policy isa ZonalAmpacityScaling
        return Dict{String,Any}(
            "kind" => "zonal_ampacity",
            "name" => string(policy.name),
            "dimensionless" => true,
            "resolved" => false,
            "mv_power_base" => policy.mv_power_base,
            "fallback_power_base" => policy.fallback_power_base,
            "lv_threshold" => policy.lv_threshold,
            "voltage_base_source" => "network_propagation",
            "derived_base_identities" => ["I(bus)=S(bus)/V(bus)",
                                          "Z(bus)=V(bus)^2/S(bus)",
                                          "Y(bus)=S(bus)/V(bus)^2"],
        )
    end
    zone = policy::ZonePerUnitScaling
    data = Dict{String,Any}(
        "kind" => "zone_per_unit",
        "name" => string(zone.name),
        "dimensionless" => true,
        "voltage_bases" => Dict(zone.voltage_bases),
        "power_bases" => Dict(zone.power_bases),
        "dc_voltage_base" => zone.dc_voltage_base,
        "dc_power_base" => zone.dc_power_base,
        "derived_base_identities" => ["I(bus)=S(bus)/V(bus)",
                                      "Z(bus)=V(bus)^2/S(bus)",
                                      "Y(bus)=S(bus)/V(bus)^2"],
        "qualification" =>
            "experimental_single_phase_center_tap_yd_dy_and_n_winding_transformer_slice",
    )
    zone.derivation === nothing || (data["derivation"] = deepcopy(zone.derivation))
    return data
end

include("network/zonal_ampacity.jl")

"""
    OpfDiagnosticSchema

Immutable, versioned description of the numerical coordinate system and
semantic structure of one staged OPF model. The contained dictionaries and
semantic-block records are defensive copies. BMOPFTools reports what it built;
diagnostic interpretation remains the responsibility of downstream tools.
"""
struct OpfDiagnosticSchema
    schema_version::VersionNumber
    scaling::Dict{String,Any}
    coordinate_bases::Dict{String,Any}
    semantic_blocks::Vector{OpfSemanticBlock}
    initialization::Dict{String,Any}
    transformer_scaling::Dict{String,Any}
    acdc_scaling::Dict{String,Any}
    capabilities::Dict{String,Any}
end

"""
    OpfBuildManifest

Provenance for a staged OPF construction. `problem` identifies the recipe,
`formulation` the network formulation, `per_unit` and `s_base` record the
working-unit choice, `stages` records completed construction stages in order,
and `component_owners` records which package owns each stamped device family.

[`opf_build_manifest`](@ref) returns a defensive snapshot: mutating the returned
vector or dictionary does not alter the context's internal construction record.
"""
struct OpfBuildManifest
    problem::Symbol
    formulation::Symbol
    per_unit::Bool
    s_base::Float64
    stages::Vector{Symbol}
    component_owners::Dict{Any,Symbol}
end

"""
    OpfDeviceBuilder(owner, build!)

A downstream device-formulation callback and its provenance owner. `owner` is a
stable package/research-code symbol. BMOPFTools calls `build!(ctx, ids)`, where
`ids` is the deterministically ordered vector of component identifiers assigned
to this builder. The callback must use public context, registry, and KCL helpers.
"""
struct OpfDeviceBuilder
    owner::Symbol
    build!::Function
end

"""
    OpfCoefficientKey(category, family, component, field, index=nothing)

Stable identifier for a non-structural coefficient consumed while a device
builder stamps equations. `category` is normally `:load`, `:availability`,
`:setpoint`, `:cost`, `:limit`, `:controller`, or `:physics`; downstream
packages may introduce additional semantic categories. Values returned for a
key are in the model's working units.
"""
struct OpfCoefficientKey
    category::Symbol
    family::Symbol
    component::String
    field::Symbol
    index
    function OpfCoefficientKey(category::Symbol, family::Symbol,
                               component::AbstractString, field::Symbol,
                               index=nothing)
        category == :structural && throw(ArgumentError(
            "structural data cannot be an OPF coefficient; rebuild the model"))
        return new(category, family, String(component), field, index)
    end
end

"""
    OpfCoefficientProvider(owner, provide)

Typed coefficient callback with package provenance. A custom device builder
calls [`opf_coefficient`](@ref) with a semantic key and native/default value;
when registered, `provide(ctx, key, default)` returns the number, JuMP
parameter, or scalar expression to stamp instead. Providers must return values
in model working units.
"""
struct OpfCoefficientProvider
    owner::Symbol
    provide::Function
end

"""
    OpfDifferentiabilityAnnotation

Explicit audit declaration for a differentiability hazard that cannot be
reliably inferred from a completed JuMP graph. `kind` is one of
`:nonsmooth_operator`, `:dynamic_branch`, or
`:unsupported_parameter_location`; `key` optionally identifies the affected
semantic object or coefficient. A blocking annotation makes
[`opf_differentiability_report`](@ref) return `ready=false`. Nonblocking
annotations remain visible as qualifications and in research provenance.
"""
struct OpfDifferentiabilityAnnotation
    name::Symbol
    kind::Symbol
    description::String
    owner::Symbol
    key::Union{Nothing,OpfModelKey,OpfCoefficientKey}
    blocking::Bool
    metadata::Dict{String,Any}
end

"""
    OpfKKTDiagnostic

Result recorded by [`opf_checked_kkt_factorization`](@ref). `pivot_ratio` is a
global-scale-invariant LU pivot proxy, not a condition-number certificate. A
`:rejected` status means differentiation was stopped before a regularized or
zero sensitivity could be mistaken for a valid implicit derivative.
"""
struct OpfKKTDiagnostic
    status::Symbol
    dimension::Int
    pivot_ratio::Union{Nothing,Float64}
    tolerance::Float64
    message::String
end

"""Error thrown when the checked KKT factorization rejects a derivative."""
struct OpfDifferentiationError <: Exception
    message::String
end

Base.showerror(io::IO, error::OpfDifferentiationError) =
    print(io, error.message)

"""
    OpfDifferentiabilityReport

Conservative diagnostic snapshot for a staged OPF model. `ready` requires
finalized construction, a successful solve, no discrete variables or unused
providers, and no detected near-active, weakly-active, violated, or rejected-KKT
conditions or blocking differentiability annotations. The three annotation
vectors disclose extension-declared nonsmooth operators, parameter-dependent
construction branches, and unsupported parameter locations. Active-set fields
use caller-configurable numerical tolerances. This remains a diagnostic rather
than a proof of LICQ, second-order sufficiency, or global solution-branch
stability.
"""
struct OpfDifferentiabilityReport
    ready::Bool
    lifecycle::Symbol
    termination_status::String
    parameter_keys::Vector{OpfModelKey}
    coefficient_keys::Vector{OpfCoefficientKey}
    unused_coefficient_keys::Vector{OpfCoefficientKey}
    discrete_variables::Vector{String}
    inequality_constraints::Int
    active_constraints::Vector{String}
    near_active_constraints::Vector{String}
    weakly_active_constraints::Vector{String}
    violated_constraints::Vector{String}
    nonsmooth_operators::Vector{OpfDifferentiabilityAnnotation}
    dynamic_branches::Vector{OpfDifferentiabilityAnnotation}
    unsupported_parameter_locations::Vector{OpfDifferentiabilityAnnotation}
    minimum_inactive_slack::Union{Nothing,Float64}
    kkt_diagnostic::Union{Nothing,OpfKKTDiagnostic}
    qualifications::Vector{String}
end

"""
    OpfBuildSpec(; family_builders, component_builders, coefficient_providers)

Typed ownership specification for staged device construction. A
`family_builders` entry replaces the native formulation for the complete family.
A `component_builders[(family, id)]` entry replaces one component while leaving
unassigned components native. Mixed per-component ownership is currently
supported for flat device collections such as `:ibr`; unsupported combinations
are rejected before the device-physics stage mutates the model. In particular,
`:line`, `:transformer`, and `:dc_network` family replacement is rejected until
their branch-result or DC-KCL ledgers have public extension seams;
per-component `:line` replacement is rejected for the same reason.
"""
struct OpfBuildSpec
    family_builders::Dict{Symbol,OpfDeviceBuilder}
    component_builders::Dict{Tuple{Symbol,String},OpfDeviceBuilder}
    coefficient_providers::Dict{OpfCoefficientKey,OpfCoefficientProvider}
    function OpfBuildSpec(
            family_builders::Dict{Symbol,OpfDeviceBuilder},
            component_builders::Dict{Tuple{Symbol,String},OpfDeviceBuilder},
            coefficient_providers::Dict{OpfCoefficientKey,OpfCoefficientProvider})
        overlap = intersect(Set(keys(family_builders)),
                            Set(family for (family, _) in keys(component_builders)))
        isempty(overlap) || throw(ArgumentError(
            "a device family cannot have both a family builder and component " *
            "builders: $(sort!(collect(overlap)))"))
        return new(family_builders, component_builders, coefficient_providers)
    end
end

function OpfBuildSpec(; family_builders=Dict(), component_builders=Dict(),
                      coefficient_providers=Dict())
    families = Dict{Symbol,OpfDeviceBuilder}(family_builders)
    components = Dict{Tuple{Symbol,String},OpfDeviceBuilder}(
        (Symbol(family), String(id)) => builder
        for ((family, id), builder) in component_builders)
    providers = Dict{OpfCoefficientKey,OpfCoefficientProvider}(
        coefficient_providers)
    return OpfBuildSpec(families, components, providers)
end

"""
    opf_model(ctx)
    opf_network(ctx)
    opf_bases(ctx)
    opf_coordinate_bases(ctx, location; domain=:ac)
    opf_diagnostic_schema(ctx; voltage_bases, power_bases)
    opf_lifecycle(ctx)

Stable accessors for a context returned by [`build_opf_model`](@ref). They
provide the live JuMP model, prepared working network, raw per-unit metadata,
public coordinate bases, versioned diagnostic evidence, and construction
lifecycle state. Prefer the latter two interfaces for cross-package tooling.
"""
function opf_model end

"""Return the prepared working network owned by a staged OPF context."""
function opf_network end

"""Return per-unit base metadata, or `nothing` for an SI staged model.

For zone-local policies, `s_base` is a compatibility/reference value rather
than a universal local power base. Use [`opf_coordinate_bases`](@ref) for
bus-local hook literals and residual interpretation. `v_base_assumptions`
lists the transformer windings on the path to a base for which the case does not
decide the relation between nominal voltage and per-conductor base; the plain
nominal-voltage ratio was used there. `v_base_source` states the voltage source the
bases start from, its `nominal_v` and `setpoint_v`, and in `basis` where the nominal
came from; it is `nothing` when the policy declares the bases or the case has no source.
"""
function opf_bases end

"""
    opf_coordinate_bases(ctx, location; domain=:ac)

Return the physical coordinate bases at one AC or DC bus. AC records contain
`voltage`, `current`, `power`, `impedance`, and `admittance`; DC records contain
`voltage`, `current`, `power`, and `impedance`. SI-coordinate models return
unity bases.
"""
function opf_coordinate_bases end

"""
Return the working-coordinate bases for one AC bus as a named tuple with
`voltage`, `current`, `power`, `impedance`, and `admittance` fields. SI contexts
return unity bases. This is the stable scaling seam for model hooks.
"""
function opf_ac_coordinate_bases end

"""
Return the working-coordinate bases for one DC bus as a named tuple with
`voltage`, `current`, `power`, and `impedance` fields. SI contexts return unity
bases. The DC network currently uses one common voltage and power coordinate.
"""
function opf_dc_coordinate_bases end

"""Return the typed coordinate-scaling policy owned by a staged OPF context."""
function opf_scaling_policy end

"""Return defensive, serializable evidence about the generated OPF start."""
function opf_initialization_data end

"""
Return a serializable, non-mutating transformer scaling contract.

Optional physical `voltage_bases` and `power_bases` are keyed by bus and
describe a proposed coordinate system. The report validates that power bases
are constant inside galvanically continuous zones, that directly shared
regulator conductors retain one voltage base, and exposes the exact
voltage/current/power conversion ratios required at every transformer winding
interface. It does not apply the proposed scaling to the model.
"""
function opf_transformer_scaling_contract_data end

"""Return non-mutating evidence for every native AC/DC converter base crossing."""
function opf_acdc_scaling_contract_data end

"""
    opf_diagnostic_schema(ctx; voltage_bases=nothing, power_bases=nothing)

Return a defensive, versioned description of a staged model's scaling,
semantic blocks, initialization provenance, and qualified coordinate
interfaces. Optional proposed AC bases affect only the transformer-interface
audit; this function never modifies the model. Native semantic blocks are
materialized lazily after KCL finalization; inspect `capabilities` for
`semantic_blocks_available` and `semantic_blocks_registered` before relying on
their completeness. Bind the returned schema once when several fields are
needed; each call rebuilds its defensive evidence dictionaries.
"""
function opf_diagnostic_schema end

"""Return the declared neutral terminal labels for one staged OPF context."""
function opf_neutral_labels end

"""Return the staged OPF construction lifecycle (`:building` or `:kcl_finalized`)."""
function opf_lifecycle end

"""Return the construction provenance for a staged OPF context."""
function opf_build_manifest end

"""Return a defensive copy of the typed build specification owned by a context."""
function opf_build_spec end

"""Return whether construction stage `stage` has completed for this context."""
function opf_stage_completed end

"""
    initialize_opf_model(net; kwargs...) -> ctx

Prepare one OPF snapshot, create its native variables, and return a context
without adding start values, operational limits, device equations, an objective,
or KCL. This is the low-level entry point for composing the public construction
stages. [`build_opf_model`](@ref) remains the standard all-stage recipe.
"""
function initialize_opf_model end

"""Apply the standard IVR-EN voltage start-value stage."""
function set_opf_start_values! end

"""Add the standard OPF voltage and bus operational-limit stage."""
function add_opf_operational_limits! end

"""Add build-spec-selected native/custom device physics and terminal currents."""
function add_opf_device_constraints! end

"""Set the standard generation-cost objective on a staged OPF model."""
function set_opf_objective! end

"""
    register_opf_result_extractor!(ctx, owner, extract!; replace=false)

Register a deterministic post-solve callback `extract!(ctx, result)`. It runs
before a caller-supplied `solution_hook!` and before native per-unit results are
unwrapped. The callback must place physical-unit downstream outputs in `result`.
Duplicate owners are rejected unless `replace=true`.
"""
function register_opf_result_extractor! end

"""
    register_opf_object!(ctx, key::OpfModelKey, object; replace=false)
    opf_object(ctx, key::OpfModelKey)
    opf_object_keys(ctx; kind=nothing)

Register and retrieve stable semantic references to JuMP variables,
expressions, constraints, or downstream objects. Duplicate keys are rejected
unless `replace=true`. Native JuMP variables are registered automatically using
their existing variable-family symbol and raw index.
"""
function register_opf_object! end

"""
    register_opf_constraint!(ctx, family, index, constraint; replace=false)

Convenience wrapper for model hooks and device extensions. Registers a JuMP
constraint under `OpfModelKey(:constraint, family, index)` while preserving the
same collision and model-ownership checks as `register_opf_object!`.
"""
function register_opf_constraint! end

"""
    register_opf_semantic_block!(ctx, block; replace=false)

Register a non-mutating semantic coordinate/residual block whose members are
already present in the public OPF object registry. A model object may belong to
at most one registered block of its kind. Duplicate ids and overlapping members
are rejected unless replacing the same block id explicitly. Register custom
blocks after `enforce_kcl!` when possible: post-KCL registration materializes
native blocks and reports conflicts at the registration call. If an overlapping
custom block is registered before KCL, native materialization can fail later
when a schema or provenance report is requested; the context must then be
rebuilt because there is no unregister operation.
"""
function register_opf_semantic_block! end

"""
    opf_semantic_blocks(ctx; kind=nothing)

Return defensive copies of registered semantic blocks in deterministic id
order. `kind` may be `:variable`, `:constraint`, or `nothing`.
"""
function opf_semantic_blocks end

"""Retrieve a JuMP/downstream object registered under an [`OpfModelKey`](@ref)."""
function opf_object end

"""List registered [`OpfModelKey`](@ref)s, optionally filtered by `kind`."""
function opf_object_keys end

"""
    register_opf_objective_term!(ctx, key::OpfModelKey, term; replace=false)

Register a scalar objective contribution under a stable semantic key. `key`
must have `kind == :objective`; `term` may be a real constant or a scalar JuMP
variable/expression belonging to the context model. Registration identifies a
contribution but does not change the model's objective.
"""
function register_opf_objective_term! end

"""
    opf_primal(ctx, key::OpfModelKey; result=1)

Return the solved value of a registered variable, parameter, expression, or
objective term. Constraint keys are deliberately rejected; use
[`opf_constraint_value`](@ref) for the function value of a constraint.
"""
function opf_primal end

"""
    opf_constraint_value(ctx, key::OpfModelKey; result=1)

Return the solved function value on the left-hand side of a registered
constraint. This is not a residual: interpret it together with the constraint's
JuMP set, or use [`opf_constraint_slack`](@ref) for scalar inequalities.
"""
function opf_constraint_value end

"""
    opf_constraint_slack(ctx, key::OpfModelKey; result=1)

Return signed slack for a registered scalar `LessThan`, `GreaterThan`, or
`Interval` constraint. Positive values are feasible, zero is active, and
negative values indicate violation. Returns `nothing` for equality and
non-scalar/conic sets.
"""
function opf_constraint_slack end

"""
    opf_dual(ctx, key::OpfModelKey; result=1, units=:physical)

Return the dual of a registered constraint.

With `units=:physical` (the default) the dual is the same physical quantity in
every scaling mode: the sensitivity of the optimal objective to the row's
right-hand side in SI units, positive when raising the right-hand side raises
the objective. It is the `value` field of [`opf_physical_dual`](@ref), which
also reports the unit and owning bus and lists the supported families; a
family without a declared conversion raises an `ArgumentError`.

With `units=:model` the solver's raw dual is returned unchanged: JuMP/MOI's
sign convention, scalar or vector shape, and the model's working coordinates
of the row as stamped, so it generally differs between scaling modes by the
row's base. A device's P/Q bound rows are stamped divided by the device's
largest power rating; see [`opf_physical_dual`](@ref). Use it for rows without
a physical conversion, or to pair duals with the model's own rows (for
example to assemble a Lagrangian over the per-unit model).
"""
function opf_dual end

"""
    opf_physical_dual(ctx, key::OpfModelKey; result=1)

Return the dual of a registered constraint as the same physical quantity in
every scaling mode: the sensitivity ``\\partial f^*/\\partial b`` of the
optimal objective to the row's right-hand side ``b`` expressed in SI units.
The objective keeps its own units (currency/h for the native cost objective),
so a KCL dual is in objective units per ampere, a voltage-drop dual per volt
and a load-power dual per watt or var. A positive value means that raising the
right-hand side raises the objective; this holds for minimization and
maximization alike, unlike `opf_dual(ctx, key; units=:model)`, which keeps
JuMP's convention and model units. `opf_dual(ctx, key)` returns this record's
`value`.

The conversion is ``\\mathrm{sign} \\cdot \\lambda / c``, where ``\\lambda`` is
the solver dual of the row as the family describes it, ``c`` is the SI size of
one model unit of the row (the current, voltage or power base of the bus that
owns it), and the sign is ``+1`` for a minimization and ``-1`` for a
maximization. A generator, IBR or voltage-source P/Q bound row is stamped
divided by the device's largest power rating ``\\sigma`` in model units, and
``\\lambda = \\lambda_{stamped}/\\sigma`` undoes it, as it does for the voltage
unbalance factor row, where ``\\sigma`` is `vuf_max` squared. It assumes the
objective has the same physical units in every scaling mode, which holds for
the native objectives and for terms built with the `opf_*_term` constructors,
but not for a hand-written objective in model units.

Returns a NamedTuple with fields

- `value` — the sensitivity described above; a vector, one entry per
  component, for a zero-radius cap or a zero `vuf_max`, stamped as a vector
  equality;
- `unit` — e.g. `"objective_per_A"`; `row_unit` — `:A`, `:V`, `:V2`, `:W`,
  `:var`, `:VA` or `:dimensionless`;
- `family`, `domain` (`:ac`, `:dc` or `:none`) and `bus` — the bus whose base
  converts the row; for a normalized cone, the bus whose base its limit is in;
- `row_limit_sensitivity`, `row_limit_unit` — **this row's contribution** to
  the sensitivity of the objective to the limit written into it, `nothing`
  where a row has none:
  - for a squared voltage-magnitude bound ``|\\Delta V|^2 \\gtrless v_{lim}^2``,
    per volt of ``v_{lim}``: ``2 v_{lim}`` times `value`;
  - for a normalized magnitude cone ``(a/\\text{lim})^2 + (b/\\text{lim})^2 \\le 1``,
    per ampere, volt-ampere, volt or watt of ``\\text{lim}``: ``2/\\text{lim}``
    times `value`.

  This is not, in general, the sensitivity to a device rating. One rating
  usually enters several rows and variable bounds: both ends of a line, every
  phase of a transformer rating divided per phase, and the box bounds
  ``\\pm i_{max}`` on the rectangular components of a current. Where several of
  them are active together their gradients are dependent, the multipliers are
  not unique, and the solver may split the sensitivity among them in any
  proportion, differently in different scaling modes. Only the sum over every
  row and bound the rating sets, each weighted by how its limit moves with the
  rating, is the rating sensitivity. A component box bound contributes the
  physical dual of its `*_upper_bound` row minus that of its `*_lower_bound`
  row (both reported per ampere).

Supported families:

- KCL rows (`kcl_r`, `kcl_i`, `kcl_dc`), ground and source voltage rows, line
  voltage-drop and switch voltage-coupling rows;
- load power rows, source and generator active/reactive power bounds, the
  power-link rows of lines, switches, IBRs, transformers and n-winding
  transformers, and DC load power;
- every transformer row (voltage, current coupling, neutral balance, current
  return and pin, galvanic bond, tap reciprocal) of every subtype, and the
  n-winding ampere-turn and voltage-drop rows. Each is converted by the base
  of the side its residual is written in, which is not always the side its
  index names: a centre-tap voltage row labelled by leg is in primary volts,
  a Yd voltage row labelled by the wye side is in delta-bus volts, and a Yd
  current-coupling row labelled by the delta side is in wye amperes;
- the bus voltage-magnitude bounds (in V²) and the voltage unbalance factor
  row ``|V_2|^2 \\le u^2 |V_1|^2`` (in V², whatever scale it is stamped with;
  for ``u = 0`` the two component rows ``V_2 = 0``, in V);
- normalized magnitude cones (current, apparent-power, and neutral,
  negative-sequence and zero-sequence voltage limits; dimensionless, so their
  `value` needs no conversion) and their zero-radius caps;
- bounds on `vr`/`vi`;
- the auxiliary rows of voltage-dependent loads: impedance currents (A),
  squared-voltage and magnitude definitions and floors (V², V), and the
  log-voltage definition (dimensionless);
- bounds and fixings on line, switch, transformer, n-winding, source, ground,
  load, generator and IBR currents (A) — the box bounds that current ratings
  set;
- DC rows: the DC branch voltage drop (amperes for a resistive conductor,
  volts for an ideal one), DC bus voltage bounds and fixings, DC source and
  load power, the converter power balance, voltage control and droop rows, and
  bounds on DC currents and source power; and the IBR voltage-magnitude
  definition (V²) and its lower bound.

Not covered: bounds on tap ratios (the model ratio of an isolating
transformer depends on its side voltage bases) and on other auxiliary
variables, and rows a hook registers under its own family.

Other families, such as rows a hook registers under its own family, raise an
`ArgumentError`; use `opf_dual(ctx, key; units=:model)` for their raw value.
Also raises if the model has no objective or the solver returned no duals.

A dual is a local sensitivity. It is unique only when the active constraints
are linearly independent, and an interior-point solver returns one particular
choice when it is not. See
[Choosing a scaling mode](@ref scaling-modes) for the coordinate modes.
"""
function opf_physical_dual end

"""
    opf_physical_duals(ctx; result=1) -> Dict{String,Any}

Every supported constraint dual of a solved OPF in physical units, as
[`opf_physical_dual`](@ref) defines them, in a JSON-compatible table. This is
what `solve_opf(...; duals=true)` and `extract_result(ctx; duals=true)` write
to `result["duals"]`.

Fields:

- `schema` — `"bmopftools.physical_duals/v1"`;
- `status` — `"assessed"`, or `"inapplicable"` with a `reason` when the model
  is not solved to a locally optimal point, has no objective, or the solver
  returned no duals; `families` is then empty;
- `convention` — the definition and sign of every value;
- `families` — constraint family name ⇒ `rows`, each with the row's `index`
  (always a JSON array: a tuple's elements, a scalar key as one element, no
  index as an empty array), `unit`, `row_unit`, `domain`, owning `bus`,
  `value` (a number, or an array for a zero-radius cap) and, where the row has
  one, `row_limit_sensitivity` and `row_limit_unit`. Units are given per row
  because one family can mix forms (a zero-radius cap among normalized cones);
- `unsupported_families` — family name ⇒ number of registered rows that have
  no declared physical conversion and are left out.

The values are the same in every scaling mode, except where a multiplier is not
unique. In a zone with no voltage reference the `kcl_r` and `kcl_i` values are
defined only up to a common constant. This table does not mark them;
`indeterminate_node_duals` of [`opf_marginal_prices`](@ref) does.
"""
function opf_physical_duals end

"""Return the solved value of the model's current objective."""
function opf_objective_value end

"""
    OpfPortPrice

Marginal price of power across one terminal pair (a port) of a solved OPF.

- `component_type`, `component_id`, `coil` — owning device coil, or `:probe`
  for a caller-requested port. `:dc_load`, `:dc_source` and `:dc_converter`
  are ports of the DC network, and `bus` is then a `dc_bus`.
- `bus`, `terminal_from`, `terminal_to` — the port; `terminal_to === nothing`
  is earth.
- `status` — `:assessed` or `:indeterminate`; `reason` says why when it is not
  `:assessed`: the port voltage is too small, or the port ends at earth or in
  another zone and its zone has no voltage reference.
- `active_price`, `reactive_price` — marginal objective change per kWh and per
  kvarh of power delivered across the port; `nothing` when indeterminate. A DC
  port has no `reactive_price`.
- `nominal_active_price`, `nominal_reactive_price` — for a load coil, the
  marginal objective change per kWh and per kvarh of **nominal** demand
  (`p_nom`, `q_nom`). It equals the delivered-power price for a constant-power
  load, and that price times the share of the nominal power drawn at the solved
  voltage for a voltage-dependent load. `nothing` for any other port.
- `voltage` — port voltage magnitude in volts. It is the solver's value and not
  a determined quantity when `reason` names a zone without a voltage reference.
- `active_power`, `reactive_power` — solved power withdrawn across the port in
  W and var (negative for an injecting device; zero for a probe).
- `row_mismatch` — absolute difference between the price and the dual of the
  device's own registered power row, where one exists; otherwise `nothing`.
- `components` — the parts of the price when a decomposition was requested and
  succeeded, otherwise empty. The real part of an entry is its share of
  `active_price` and the imaginary part its share of `reactive_price`. The keys
  are `:energy`, `:loss` and `:demand` (or `:objective` when the energy split
  is not made), `:voltage`, `:congestion`, `:device`, and `:other`. Every key
  is present, zero-valued where nothing contributes, and the entries sum to
  the price.
- `reason` — why the port is `:indeterminate`; empty when it is `:assessed`.
"""
struct OpfPortPrice
    component_type::Symbol
    component_id::String
    coil::Int
    bus::String
    terminal_from::String
    terminal_to::Union{String,Nothing}
    status::Symbol
    active_price::Union{Float64,Nothing}
    reactive_price::Union{Float64,Nothing}
    nominal_active_price::Union{Float64,Nothing}
    nominal_reactive_price::Union{Float64,Nothing}
    voltage::Float64
    active_power::Float64
    reactive_power::Float64
    row_mismatch::Union{Float64,Nothing}
    components::Dict{Symbol,ComplexF64}
    reason::String
end

"""
    OpfMarginalPriceReport

Result of [`opf_marginal_prices`](@ref).

- `status` — `:assessed`, `:inapplicable`, or `:indeterminate`; `reason` says
  why when it is not `:assessed`. `:assessed` means that the implemented checks
  passed; it does not establish that a price is a two-sided derivative (see
  Applicability in [`opf_marginal_prices`](@ref)).
- `termination_status` — solver status the prices were read at.
- `objective_kind` — `:generation_cost` when the solved objective is the
  registered generation cost itself, else `:composed` or `:custom`. Prices are
  in the objective's own unit per kWh; they are currency only for a cost
  objective.
- `node_duals` — `(bus, terminal) => μ`, the complex KCL dual in objective
  units per hour per ampere withdrawn. This is the primitive; port prices are
  derived from it.
- `dc_node_duals` — `(dc_bus, terminal) => μ`, the real KCL dual of the DC
  network in the same unit.
- `port_prices` — one [`OpfPortPrice`](@ref) per device coil, DC port and
  probe port.
- `settlement` — in objective units per hour over assessed device ports (a
  device port that is `:indeterminate` is left out, so check `"status"` before
  reading the surplus):
  `"payments"` by loads, `"revenues"` of sources, generators and IBRs, and
  their difference `"surplus"`. A converter on the DC network has a port on
  each side, both inside the network; their net is `"converter_net"` and is in
  neither total. `"status"` is `"complete"` when every device port that
  carries power is in the totals, and `"incomplete"` otherwise, with
  `W.PRICE.SETTLEMENT_INCOMPLETE`; `"omitted_ports"` lists the device ports
  left out for want of a price whose power exceeds `"settlement_tolerance"`
  times the largest device power. Read a negative surplus as economic only
  when the settlement is complete. Empty for an `:inapplicable` report.
- `self_checks` — numerical evidence: largest device-row mismatch, largest
  dual on a grounded terminal, and counts. In a network with a zone without a
  voltage reference, `"stationarity_residual"` is the largest entry of the
  gradient of the Lagrangian over the largest entry of the objective gradient;
  it is `nothing` in any other network and in a model that cannot be
  differentiated.
- `decomposition` — `"status"` (`"not_requested"`, `"assessed"`, or
  `"indeterminate"` with a `"reason"`), what was held, the reference energy
  price, and the residuals of the decomposition.
- `findings` — stable `PRICE` Finding codes.
- `indeterminate_node_duals` — `(bus, terminal) => reason` for every entry of
  `node_duals` whose value is not established on its own, because the terminal's
  zone has no voltage reference or only a weak one. Differences between such duals
  of one zone are.

A report that is `:inapplicable` carries no prices. A report that is
`:indeterminate` carries the prices that were read together with the Finding
that explains why they should not be relied on.
"""
struct OpfMarginalPriceReport
    status::Symbol
    reason::String
    termination_status::String
    objective_kind::Symbol
    node_duals::Dict{Tuple{String,String},ComplexF64}
    dc_node_duals::Dict{Tuple{String,String},Float64}
    port_prices::Vector{OpfPortPrice}
    settlement::Dict{String,Any}
    self_checks::Dict{String,Any}
    decomposition::Dict{String,Any}
    findings::Vector{Finding}
    indeterminate_node_duals::Dict{Tuple{String,String},String}
end

"""
    opf_marginal_prices(ctx; ports=:devices, min_port_voltage=0.1,
        active_tolerance=1e-7, dual_tolerance=1e-7,
        self_check_tolerance=1e-6, decompose=false,
        decomposition_tolerance=1e-7,
        settlement_tolerance=1e-6,
        earth_price_tolerance=1e-3) -> OpfMarginalPriceReport

Marginal prices of active and reactive power for a solved multiconductor OPF,
read from the duals of the Kirchhoff current law rows. No extra solve is made.

The price of power withdrawn across a port between terminals `a` and `b` of one
bus is

    π_P + j π_Q = 1000 · conj((μ_a − μ_b) / (U_a − U_b))

in objective units per kWh and per kvarh, with `μ` the complex KCL dual in
objective units per hour per ampere (`node_duals`) and `U` the terminal
voltage in volts; the factor 1000 converts per Wh to per kWh. Earth has `μ = 0`
and `U = 0`. The same expression covers phase-to-neutral, phase-to-phase,
delta, and phase-to-earth connections. A DC port uses the real form
`π = 1000 · (μ_a − μ_b) / (U_a − U_b)`.

# Keywords
- `ports` — `:devices` prices every load, generator, IBR, and voltage-source
  coil, and every load, source, and converter port of the DC network. A vector of `(bus, terminal_a, terminal_b)` tuples adds probe ports;
  `terminal_b = nothing` is earth.
- `min_port_voltage` — a port whose voltage magnitude is below this fraction of
  the largest terminal voltage at its bus is `:indeterminate`. The threshold
  applies to every port. A price divides by the port voltage, so a
  neutral-to-earth port usually falls below it; one with a large enough
  neutral voltage is assessed. For terminals in a zone without a voltage
  reference, the largest voltage between two of them counts instead of their
  voltages to earth. A device port below the threshold is not counted in `settlement`.
- `active_tolerance`, `dual_tolerance` — active-set scan tolerances, as in
  [`opf_differentiability_report`](@ref).
- `self_check_tolerance` — relative tolerance on the device-row cross-check and
  on `self_checks["stationarity_residual"]`.
- `decompose` — also split every price into parts (see below).
- `decomposition_tolerance` — relative tolerance on the residuals of the
  decomposition.
- `settlement_tolerance` — a device port without a price makes the settlement
  `"incomplete"` when its apparent power exceeds this fraction of the largest
  device power in the report.
- `earth_price_tolerance` — largest estimated relative error of a price between two
  terminals, or a terminal and earth, that no series path of at most 10 Ω ties:
  only an admittance, a load, a coil of fixed power or a higher impedance does.
  Above it the port is `:indeterminate`. The error is that of the complex price
  `π_P + j π_Q` relative to its magnitude.

# Decomposition
With `decompose=true` each port price is split into the part owed to the
objective and one part per kind of active limit: `:voltage` (bus voltage
limits), `:congestion` (line, switch, transformer and DC-branch limits),
`:device` (generator, IBR, source and tap limits, an inverter's current limit
included) and `:other`. The parts sum to the price.

The objective part is given as `:energy` (the tariff), `:loss` (the tariff
times the change in the line, transformer and DC-branch loss) and `:demand` (the tariff times
the change in what the loads and the standalone shunts draw) only when that
split can be justified: the solved objective is the generation cost itself,
every voltage-source coil has the same tariff in physical units, and the
inventory closes, meaning that at every node the objective part equals the
tariff plus the loss and demand shares. Every terminal is checked, a terminal
near earth included, on the objective part less the shares against the tariff
times the terminal voltage, before any division by that voltage;
`decomposition["inventory_mismatch"]` is the largest difference divided by the
largest voltage at the bus. It does not close when a priced power moves under
the holds, such as the cost of a converter that controls its DC voltage, or
when something draws power that the inventory does not list, such as a current
added with [`add_terminal_injection!`](@ref). Otherwise the objective part is
given whole as `:objective`.
`decomposition["energy_split"]` says which. `:loss` and `:demand` can cancel.

A part is the multiplier of its source times the response of the network to a
marginal withdrawal at the port **with the dispatch held**: every generator and
IBR coil keeps its active and reactive power, every DC source its power, every
free tap its position, and the voltage sources balance. A quantity an equation
already determines is not held twice; `decomposition["dropped_holds"]` lists
those. This held-dispatch convention reproduces the implicit-function
decomposition of Papavasiliou (2018) on that paper's 15-bus case. A different
choice of what is held shares the same total differently, so the parts are a
description, not a set of prices.

The decomposition differentiates the model once and makes a bounded number of
sparse solves per model. It is `"indeterminate"`, with
`W.PRICE.DECOMPOSITION_INDETERMINATE`, when the objective is not a
minimization, the model has a constraint it cannot differentiate or a legacy
nonlinear constraint, the duals do not satisfy stationarity, or the equations
and the held quantities do not determine every free variable, which is decided
from the numerical rank of the system after its rows are scaled, in the
model's working coordinates. The prices themselves are unaffected,
and `decomposition["price_status"]` repeats their status.

# Applicability
The report is `:inapplicable` when the model is not solved to a locally optimal
point, has no duals, has no objective, or has discrete variables. It is
`:indeterminate` when the status is only almost-optimal, an active inequality
has a vanishing multiplier, a blocking differentiability annotation is
declared, or a self-check fails. Prices describe the selected local solution
of a nonconvex problem.

A single port is `:indeterminate`, with the report unaffected, when its voltage
is too small, or when it ends at earth or in another zone and no equation fixes
the KCL duals of its zone relative to earth, as in an unearthed delta island.
The duals of such a zone can carry a common constant that the solution does not
determine. `I.PRICE.UNREFERENCED_ZONE` names each zone, and
`indeterminate_node_duals` lists its duals. Ports between two terminals of the
zone are assessed. A generator or IBR coil with free power between the zone and
earth is not, and leaves the settlement incomplete when it delivers power. The
zones are found from the network data, the KCL rows, and the solved powers of
the coils that join them, without a factorization of the model.

A port that ends at earth or in another zone is also `:indeterminate`, and so is
the report, when the zone is tied to earth so weakly that the residual the solver
leaves can move the price by more than `earth_price_tolerance`.
`W.PRICE.WEAK_EARTH_REFERENCE` names the zone and gives the estimated error, and
the zone's duals are listed in `indeterminate_node_duals`. The error is computed
from the linearized optimality conditions, which are factorized once, and only in
a network with a zone whose tie to earth is not shown to be firm from its
shunt admittance or its series impedance. The verdict depends on the solver's `tol`: a smaller one leaves a
smaller error.

`:assessed` means these checks passed; it does not
prove that a price is a two-sided derivative. Where a limit starts or stops
binding, the returned multiplier can lie strictly between the left and right
slopes of the optimal cost.

`:assessed` means that these checks passed. It does not mean that the price is
a two-sided derivative of the optimal cost. Where two limits bind at once with
nonzero multipliers, for example a cheap generator at its upper limit and a
dearer source at its lower limit, the cost rises at one rate with more demand
and falls at another with less. The report then returns one supporting
multiplier between those two rates, and no check flags it.

Call after `enforce_kcl!` and a solve. `solve_opf(...; marginal_prices=true)`
writes the same content to `result["marginal_prices"]`.
"""
function opf_marginal_prices end

# ── Gap between a candidate's objective and a lower bound ────────────────────
#
# One definition for every decision on such a gap: the Findings and the
# penalty-route acceptance of `bound_opf_global_optimum`, and the outcome
# `profile_solution` reports. With f the candidate's objective and LB the bound,
#
#     closed  ⇔  f − LB ≤ atol + rtol·max(|f|, |LB|).
#
# An objective may be zero or change sign (net import, a cost with export), so
# no multiple of |f| alone can decide: at f = 0 it would call any solver residue
# an open gap. `atol`, in objective units, is what decides there. The larger of
# the two magnitudes cannot close a gap by itself: with atol = 0 and
# rtol < 1 the inequality implies that f and LB have the same sign and that
# their magnitudes agree to within a factor 1/(1 − rtol).
const GLOBAL_GAP_RTOL = 1e-4        # default of `solution.global_gap_rtol`
const GLOBAL_GAP_ATOL = 1e-6        # default of `solution.global_gap_abs`

_global_gap_scale(f, lb) = max(abs(f), abs(lb))
_global_gap_tolerance(f, lb; atol, rtol) = atol + rtol * _global_gap_scale(f, lb)

# The gap as a fraction of max(|f|, |LB|), at most 2 in magnitude. `nothing` where
# both magnitudes are within `atol` of zero: the ratio would compare residue
# with residue, and neither 0 nor Inf would describe it.
function _global_gap_relative(gap, f, lb; atol)
    scale = _global_gap_scale(f, lb)
    return scale > atol ? gap / scale : nothing
end

"""
    OpfGlobalBound

Result of [`BMOPFTools.bound_opf_global_optimum`](@ref): a numerical
estimate of a lower bound on the global optimum of the solved OPF model, read
from the local solution and its multipliers without another optimization
solve.

!!! warning "Experimental, not exported"
    Not part of the public API. Reach it as `BMOPFTools.OpfGlobalBound`; its contract may
    change.

- `status` — `:bounded` (finite `lower_bound`), `:infeasible` (the stored
  model is proved to have no feasible point: contradictory affine equalities,
  found by the exact elimination, or a row with impossible bounds; the
  certificate is in `diagnostics["infeasibility"]` and `lower_bound` is
  `nothing`), `:inapplicable` (the model is
  outside the supported domain; `reason` and the findings say why) or
  `:indeterminate` (the domain applies but a step of the bound failed, e.g. a
  coordinate without a finite bound).
- `rigor` — `:estimate` for the default Float64 path: the derivation is a
  valid lower bound in exact arithmetic for the stored coefficients, but the
  computation is not an outward-rounded enclosure (the eigensolver allowance is
  heuristic), so the value is an estimate. `:verified` for `method = :verified`:
  every step is exact rational arithmetic on the stored coefficients or
  rounded outward, so the value is a lower bound on the optimum of the stored
  model.
- `lower_bound` — in the model's objective units (currency/h for the default
  generation cost, in SI and per-unit builds alike); `nothing` unless
  `:bounded`.
- `candidate_objective` — the objective of the solver's point, recomputed from
  the stored coefficients. `solver_objective` is the solver's own value.
- `candidate_gap` — `candidate_objective − lower_bound`, in objective units.
  `candidate_gap_relative` divides it by the larger of
  `|candidate_objective|` and `|lower_bound|`, so its magnitude is at most 2;
  it is `nothing` where both are at most `gap_atol`, because an objective that
  cannot be told from zero has no relative gap. The candidate
  is not verified feasible, so this is **not** a verified optimality gap: a
  small gap means no feasible point is much better than the candidate's
  objective, not that the candidate is feasible.
- `min_reduced_eigenvalue` — smallest eigenvalue of the matrix whose curvature
  the bound pays for. `diagnostics["min_reduced_eigenvalue_matrix"]` names it:
  - `"reduced_hessian"` (basis elimination and `method = :verified`): the
    Lagrangian Hessian on the affine feasible directions, in the free
    coordinates of the basis the route chose.
  - `"kept_block"` (penalty route, `diagnostics["elimination"]` is
    `"full_space"`): the block of the penalized Lagrangian Hessian left on the
    kept coordinates after the others are minimized out. It covers only those
    coordinates and depends on the penalty weight, so it is not comparable
    with the reduced Hessian's value.
  - `"none"`: no coordinate is left in the matrix, and the value is exactly
    `0.0` by convention, not a computed eigenvalue.

  On a verified result the value is `nothing` where the matrix has no `Float64`
  copy (overflow); the matrix is named all the same.

  The basis elimination leaves inert coordinates (in no kept row and no term
  of the Lagrangian) out of the matrix; the other two count each as an
  eigenvalue 0.

  The value has units of objective per squared model coordinate, so its size
  means nothing by itself: `I.GLOBAL.NEGATIVE_CURVATURE` says when negative
  curvature, or the method's own allowance, alone keeps the gap
  open, and its detail gives both amounts in objective units.
- `terms` — the margins that separate the bound from the candidate's
  objective, in objective units. `"complementarity"` is `f(x) − L(x)` at the
  solver's candidate (the multipliers times the row residuals there);
  `"anchor_projection"` is what moving the anchor from the candidate onto the
  affine equalities changed in the Lagrangian, which reflects the candidate's
  equality residuals, not the multipliers.
- `diagnostics` — sizes, radius, box coverage, relaxed rows, the largest
  normalized row violation of the candidate and, with negative curvature, the
  variables that dominate the most negative direction
  (`"negative_curvature_direction"`) and, for `method = :estimate`, the share
  of that curvature each kind of row carries
  (`"negative_curvature_sources"`). `"curvature_allowance"` is
  what the method's own allowance takes off the Lagrangian bound in the
  curvature step, in objective units: rounding for `:estimate`, and the
  cost of the proof's margin for `:verified`. It is present when the gap to
  that bound is open and the whole charge exceeds the threshold.
  `"gap_box_fraction"` is the gap divided by the distance from the
  candidate's objective down to the objective's bound over the box: the
  part of the range known beforehand that the bound leaves open. Adding a
  constant to the objective or rescaling it does not change this ratio, but
  a wider box lowers it, so it decides nothing. It is absent where the box
  does not bound the objective, or where that distance is at most `gap_atol`.
- `findings` — stable `GLOBAL` Finding codes.
- `provenance` — solver statuses, a hash of every stored coefficient, the
  coordinate system and the multipliers used.
- `runtime` — stage times in seconds (not deterministic): `"snapshot"`,
  `"box"`, `"bound"` (every bounding stage that ran, including one whose
  result was not used) and `"total"`.
"""
struct OpfGlobalBound
    status::Symbol
    rigor::Symbol
    reason::String
    lower_bound::Union{Float64,Nothing}
    candidate_objective::Union{Float64,Nothing}
    solver_objective::Union{Float64,Nothing}
    candidate_gap::Union{Float64,Nothing}
    candidate_gap_relative::Union{Float64,Nothing}
    min_reduced_eigenvalue::Union{Float64,Nothing}
    terms::Dict{String,Float64}
    diagnostics::Dict{String,Any}
    findings::Vector{Finding}
    provenance::Dict{String,Any}
    runtime::Dict{String,Float64}
end

"""
    BMOPFTools.GLOBAL_BOUND_IPOPT_OPTIONS

Ipopt options for a solve whose result will be bounded with
[`BMOPFTools.bound_opf_global_optimum`](@ref) or `global_bound=true`:
`tol = 1e-10`, `constr_viol_tol = 1e-10`, `bound_relax_factor = 0` and
`acceptable_iter = 0`, as a tuple of pairs for the `solver_options` keyword.
Add your own options after it: `(GLOBAL_BOUND_IPOPT_OPTIONS..., "max_iter" => 5000)`.

They make the multipliers complementary and keep the candidate inside its
bounds, which the bound needs to be tight
([Solver tolerances](@ref global-bounds-tolerances)). They are for Ipopt;
another solver needs its own equivalents. Not exported, and experimental with
the bound itself.
"""
const GLOBAL_BOUND_IPOPT_OPTIONS = ("tol" => 1e-10, "constr_viol_tol" => 1e-10,
                                    "bound_relax_factor" => 0.0, "acceptable_iter" => 0)

"""
    BMOPFTools.bound_opf_global_optimum(ctx; method=:estimate, multipliers=:solver,
        dense_limit=4000, max_basic_size=typemax(Int), max_workspace_bytes=8 * 2.0^30,
        max_variables=200, shift_attempts=20,
        full_space=:auto, threads=1, shift_factorizations=200, gap_rtol=1e-4, gap_atol=1e-6) -> OpfGlobalBound

Return a lower bound on the **global** optimum of a solved OPF, computed
from the local solution and its multipliers, in the objective's units. No
extra optimization solve is made. Use it to judge how much better than the
solver's point any feasible point could be. The default result is a
numerical estimate (`rigor = :estimate`); `method = :verified` proves the
bound in exact arithmetic on small models (`rigor = :verified`).

The bound is only as tight as the multipliers: solve with Ipopt at the
options of [`BMOPFTools.GLOBAL_BOUND_IPOPT_OPTIONS`](@ref) before calling it. How to read the
result and what to do when the gap does not close is in
[Global lower bounds](@ref global-bounds); the derivation is in the
[tech note](@ref global-bound-method).

!!! warning "Experimental, not exported"
    Not part of the public API. Reach it as `BMOPFTools.bound_opf_global_optimum`; its contract may
    change.

The bound is the Lagrangian of the solver's multipliers, minimized over the
affine equalities of the model and over a box that holds for every feasible
point. The box comes from explicit bounds, from quadratic limit rows proved to
be sums of squares on their stored coefficients, from the power rows of device
coils (``|I| ≤ S_{max}/|V|_{min}``, proved on the stored rows), and from interval
propagation through the affine rows. Weak duality makes the exact bound valid
for any sign-valid multipliers; the Float64 evaluation adds rounding and
underflow allowances but is not a verified enclosure. Where the reduced
Lagrangian Hessian is positive semidefinite and the solver converged, it is
tight against the candidate's objective. The box alone also gives a lower
bound on the objective (each variable's own terms minimized exactly, each
cross term bounded by its corners; exact for an affine or separable
objective, possibly below the true minimum over the box otherwise); the
larger of the two is returned, and
`diagnostics["bound_source"]` (`"lagrangian"` or `"objective_box"`) says
which, with both values in `terms["lagrangian_bound"]` and
`terms["objective_box_bound"]`. When the Lagrangian bound refuses
(`:indeterminate`) but the box bound is finite, the box bound is returned as
`:bounded`, with the refusal's reason in `diagnostics["lagrangian_refusal"]`.

# Methods
- `method = :estimate` (default): the Float64 path above, scaling to feeder
  models; `rigor = :estimate`.
- `method = :verified`: an exact reference path for small models. The box is
  built in rational arithmetic with outward rounding, the affine equalities are
  eliminated exactly (row reduction over the rationals, so inconsistent rows
  prove infeasibility and there is no elimination error), and the curvature is
  handled per decoupled block by a diagonal shift ``S ⪰ 0`` proved exactly: an
  LDLᵀ of ``M + S`` with positive pivots, then the bound
  ``c − ½ gᵀ(M+S)⁻¹g − ½ Σᵢ Sᵢρᵢ²`` (``ρᵢ`` the box radius of coordinate
  ``i``) evaluated exactly and rounded down once. Floating point only proposes
  ``S``. `rigor = :verified`. Limited to
  `max_variables` variables (`W.GLOBAL.VERIFIED_TOO_LARGE` above it).

# Keywords
- `multipliers` — `:solver` (the duals JuMP reports) or `:zero`. With
  `:zero`, the bound is the minimum of the objective over the box and affine
  set, which is usually loose. A vector with one entry per row of the internal model
  snapshot supplies arbitrary finite multipliers (advanced; wrong-signed
  entries are projected to zero).
- `dense_limit` — largest basic block (number of independent affine
  equalities) handled with a dense approximate inverse, which gives
  componentwise error bounds. Larger blocks use the sparse LU with a
  comparison-matrix bound on the elimination error and, where that bound
  refuses, a norm estimate from solves with the factors
  (`diagnostics["error_test"]` names the one used).
- `full_space` — when the estimate tries the penalty route before the basis
  elimination: `:auto` (default) on a model with more affine equalities than
  `dense_limit`, `:always`, or `:never`. The route replaces the affine
  equalities by a penalty that is zero on them, and needs sparse
  factorizations and no basis. It closes the gap where the Lagrangian is
  convex on the affine set apart from flat boxed coordinates; under negative
  curvature it optimizes an added curvature for each boxed variable
  (`shift_factorizations`), which reduces the gap. The basis elimination runs
  too when the route refuses or leaves a gap above `gap_atol` plus 10⁻⁴ of the
  larger magnitude, and the larger bound is returned, except that a model
  above `dense_limit` keeps the bound of the optimized shifts without it.
  `diagnostics["elimination"]` is `"full_space"` when the route gave the
  result, and `diagnostics["full_space"]` describes the attempt. The steps
  and their order are in [Large models](@ref global-bounds-large). Ignored
  with `method = :verified`.
- `max_basic_size` — refuse (`:indeterminate`) models whose basic block is
  larger, to cap time and memory.
- `max_workspace_bytes` — refuse models whose estimated dense workspace
  (T and |T|, the reduced Hessian and its rounding bound, the dense inverse,
  block temporaries) is larger, before anything large is allocated.
- `threads` — most Julia tasks that form the kept block of the penalty route
  at the same time, also capped by `Threads.nthreads()`. The default 1
  runs no extra task. The result is the same for any value. Each task holds
  its own dense arrays, so fewer run when more would exceed
  `max_workspace_bytes`; `diagnostics["full_space"]["threads"]` is the number
  used. Ignored by the basis elimination and with `method = :verified`.
- `shift_factorizations` — most sparse factorizations spent on optimizing the
  shifts (default 200; a few more compute the bound itself). 0 switches the
  optimization off. It runs only in the penalty route, so pass
  `full_space = :always` to use it on a model below `dense_limit`.
- `max_variables`, `shift_attempts` — size limit of the verified path, and how
  many times it doubles a rejected proposed shift before it falls back to an
  exact Gershgorin shift. `shift_attempts = 0` disables only the shift; the
  zero-pivot proof of a positive semidefinite block (with the reduced
  gradient in its range) is still tried, so a boxed `min (x − y)²` still
  gives a verified 0. `W.GLOBAL.CURVATURE_UNVERIFIED` is reported only when
  neither proof succeeds on some block.
- `gap_rtol`, `gap_atol` — a gap is closed when
  `gap ≤ gap_atol + gap_rtol · max(|candidate_objective|, |lower_bound|)`.
  `gap_atol` is in objective units and decides where the objective is near
  zero. `I.GLOBAL.GAP_FROM_COMPLEMENTARITY` and
  `I.GLOBAL.NEGATIVE_CURVATURE` are reported only for an open gap to the
  Lagrangian bound, the second only when the cost of negative curvature, or of
  the method's own allowance, exceeds that tolerance and `gap_rtol` of the gap;
  an objective that is zero to within the candidate's convergence is there
  replaced by the objective's range over the box. The defaults are those of
  `solution.global_gap_rtol` and `solution.global_gap_abs`, with which
  [`profile_solution`](@ref) counts a gap as closed; pass your values if you
  configured others. For an objective in small units, lower `gap_atol` with
  it, or set it to zero. `solve_opf(...; global_bound=true)` uses the defaults.

# Applicability
Supported: a continuous minimization with an affine or quadratic objective,
scalar affine and quadratic rows (equal-to, less-than, greater-than, interval),
variable bounds and fixings, and affine vector rows in `Zeros`: the default
OPF model. Nonlinear rows (smooth Volt-var/Volt-watt droop), integer
variables, parameters and maximization are refused (`:inapplicable`). A
coordinate the box cannot bound, such as the current of a generator with no
reactive-power limit, makes the result `:indeterminate`, with the variables in
`diagnostics["unboxed_nonbasic"]`, unless its block of the reduced Hessian
needs no radius: the verified method accepts it when it proves the block
positive semidefinite with the reduced gradient in its range (bound
``-\tfrac12 g_b^\top M_b^{+} g_b``); the estimate when the block is positive
definite after its allowance and the coordinate occurs in no retained affine
equality. Accepted coordinates are listed in
`diagnostics["unboxed_nonbasic_accepted"]`.

# Findings
`E.GLOBAL.PROVEN_INFEASIBLE`, `I.GLOBAL.NOT_APPLICABLE`,
`W.GLOBAL.UNBOXED_COORDINATE`, `W.GLOBAL.BASIS_UNVERIFIED`,
`W.GLOBAL.BOUND_NOT_FINITE`, `W.GLOBAL.VERIFIED_TOO_LARGE`,
`W.GLOBAL.CURVATURE_UNVERIFIED`, `W.GLOBAL.NO_CANDIDATE`,
`W.GLOBAL.DUALS_UNAVAILABLE`, `I.GLOBAL.GAP_FROM_COMPLEMENTARITY`,
`I.GLOBAL.NEGATIVE_CURVATURE` and
`I.GLOBAL.CANDIDATE_NOT_CONVERGED`, in the result's `findings`; see the
[Finding-code reference](@ref "GLOBAL — global lower bounds").

Call after `enforce_kcl!` (or `optimize_opf!`) and a solve, while the model is
live: the result dictionary of `solve_opf` does not retain the model.
Implemented in the `BMOPFOpfExt` extension.
"""
function bound_opf_global_optimum end

# JSON has no Inf or NaN: non-finite numbers become `nothing` (null).
_json_safe(x::AbstractFloat) = isfinite(x) ? x : nothing
_json_safe(d::AbstractDict) = Dict{String,Any}(string(k) => _json_safe(v) for (k, v) in d)
_json_safe(v::AbstractVector) = Any[_json_safe(x) for x in v]
_json_safe(x) = x

"""
    global_bound_to_dict(b::OpfGlobalBound) -> Dict{String,Any}

JSON-ready dictionary of a [`BMOPFTools.OpfGlobalBound`](@ref). Unavailable and
non-finite numbers are `nothing` (JSON `null`); findings are dictionaries with their code, severity
and message.
"""
function global_bound_to_dict(b::OpfGlobalBound)
    return _json_safe(Dict{String,Any}(
        "status" => string(b.status),
        "rigor" => string(b.rigor),
        "reason" => b.reason,
        "lower_bound" => b.lower_bound,
        "candidate_objective" => b.candidate_objective,
        "solver_objective" => b.solver_objective,
        "candidate_gap" => b.candidate_gap,
        "candidate_gap_relative" => b.candidate_gap_relative,
        "min_reduced_eigenvalue" => b.min_reduced_eigenvalue,
        "terms" => copy(b.terms),
        "diagnostics" => copy(b.diagnostics),
        "findings" => [Dict{String,Any}("code" => f.code,
                                        "severity" => string(f.severity),
                                        "message" => f.message,
                                        "detail" => f.detail) for f in b.findings],
        "provenance" => copy(b.provenance),
        "runtime" => copy(b.runtime),
    ))
end

"""
    OpfObjectiveTerm(name, expr; weight=1.0, units=:dimensionless, purpose="")

One named, weighted contribution to a composed OPF objective.

`expr` must be in the PHYSICAL unit named by `units` — watts, volts, V², or
currency/hour — not in the model's working (per-unit) coordinates. That is what
makes a composed objective mean the same thing in `per_unit=true` and
`per_unit=false`: the term constructors ([`opf_loss_term`](@ref),
[`opf_sequence_term`](@ref), [`opf_generation_cost_term`](@ref)) convert for you
via [`opf_physical_scale`](@ref), and a hand-built term should do the same.

`weight` is then in objective-units per physical-unit, so a weight tuned once
stays correct across unit modes and under a future nondimensionalization.

`units` is recorded rather than checked: it reaches the regularization
declaration and [`opf_research_hashes`](@ref), so what was combined — and in
what units — is auditable after the fact.

`valid_sense` records whether the term's expression means what it says under
either optimization direction (`:any`) or only when pushed DOWN (`:min`). An
epigraph reduction such as `norm=:max` is `:min`: its variable is bounded from
below by the targets and from above by nothing, so it equals the maximum only
while it is being minimized with a non-negative weight. Maximizing it, or giving
it a negative weight, is unbounded rather than wrong-by-a-little.
[`set_opf_objective!`](@ref) rejects those combinations instead of handing the
solver an unbounded problem.
"""
struct OpfObjectiveTerm
    name::Symbol
    expr
    weight::Float64
    units::Symbol
    purpose::String
    valid_sense::Symbol
end

function OpfObjectiveTerm(name::Symbol, expr; weight::Real=1.0,
                          units::Symbol=:dimensionless,
                          purpose::AbstractString="",
                          valid_sense::Symbol=:any)
    isfinite(Float64(weight)) || throw(ArgumentError(
        "objective term '$name': weight must be finite, got $weight"))
    valid_sense in (:any, :min) || throw(ArgumentError(
        "objective term '$name': valid_sense must be :any or :min, got " *
        "$valid_sense"))
    return OpfObjectiveTerm(name, expr, Float64(weight), units, String(purpose),
                            valid_sense)
end
export OpfObjectiveTerm

"""
    opf_physical_scale(ctx, unit; bus=nothing) -> Float64

Physical value of one working unit of `unit` — the factor converting an
expression in the model's working coordinates into SI. Returns `1.0` throughout
when the model was built in SI, so a term written against it needs no branch.

`unit` is `:W`, `:var`, `:VA`, `:V`, `:V2`, `:A`, `:A2`, or `:dimensionless`.
Voltage and current bases are PER BUS, so `bus` is required for those and
omitting it throws — a system-wide voltage scale would be wrong on any network
with more than one voltage level.

Implemented in the `BMOPFOpfExt` extension.
"""
function opf_physical_scale end
export opf_physical_scale

"""
    opf_reduce_norm(ctx, pairs; norm=:squared, scale=1.0, eps_rel=1e-3, name="")

Reduce complex quantities `pairs` (a vector of `(re, im)` expression pairs) to
one scalar, by `:squared` (L2), `:magnitude` (group-lasso, via
[`smooth_norm`](@ref)) or `:max` (L∞ through a convex-quadratic epigraph, minimization only).

The choice changes the answer, not just the arithmetic: `:squared` improves
every target a little, `:magnitude` drives a few to zero, `:max` protects the
worst one. `:squared` and `:max` return the SQUARE of the input unit;
`:magnitude` returns the input unit.

Implemented in the `BMOPFOpfExt` extension.
"""
function opf_reduce_norm end
export opf_reduce_norm

"""
    opf_loss_term(ctx; blocks, weight=1.0, name=:losses)
    opf_sequence_term(ctx, buses; component=:negative, norm=:squared, weight=1.0)
    opf_generation_cost_term(ctx; weight=1.0)

Ready-made [`OpfObjectiveTerm`](@ref)s, in physical units (W, V²/V,
currency/hour respectively), for [`set_opf_objective!`](@ref).

Implemented in the `BMOPFOpfExt` extension.
"""
function opf_loss_term end
export opf_loss_term

@doc (@doc opf_loss_term)
function opf_sequence_term end
export opf_sequence_term

@doc (@doc opf_loss_term)
function opf_generation_cost_term end
export opf_generation_cost_term

"""
    opf_branch_currents(ctx, block, id; side=:from) -> Vector{(terminal, re, im)}
    opf_neutral_current(ctx, block, id; side=:from) -> (re, im)
    opf_sequence_current(ctx, block, id; side=:from, component=:zero) -> (re, im)

Conductor currents at one end of a two-port element, in the model's working
units. The sign is the current flowing INTO the element (out of the bus) — the
conductor current, not the ledger's "into bus" convention.

`opf_neutral_current` is the current in the neutral terminal: the quantity that
physically heats a neutral conductor, and usually what a 4-wire unbalance study
wants to reduce. For a 4-wire element with no parallel earth path it equals
`−3·I₀`, so it and a zero-sequence penalty are the same objective up to a
factor of three — but this one is in amps of real conductor current. It throws
on a three-wire element rather than returning a zero that would silently make
the penalty vanish.

`opf_sequence_current` uses the same Fortescue convention as
[`opf_sequence_voltage`](@ref), with the phases in the same order, and requires
exactly three phase terminals.

Implemented in the `BMOPFOpfExt` extension.
"""
function opf_branch_currents end
export opf_branch_currents

@doc (@doc opf_branch_currents)
function opf_neutral_current end
export opf_neutral_current

@doc (@doc opf_branch_currents)
function opf_sequence_current end
export opf_sequence_current

"""
    opf_current_term(ctx, elements; quantity=:neutral, component=:zero,
                     norm=:squared, weight=1.0)

An [`OpfObjectiveTerm`](@ref) penalizing branch currents over `elements`, each
`(block, id)` or `(block, id, side)`. `quantity` is `:neutral` or `:sequence`.

Converted to amps before reduction, so elements at different voltage levels are
weighted on one physical footing and the weight is unit-mode independent.

Implemented in the `BMOPFOpfExt` extension.
"""
function opf_current_term end
export opf_current_term

"""
    opf_report_sequence_voltage(ctx, bus; component=:negative) -> Float64
    opf_report_vuf(ctx, bus; percent=true) -> Float64
    opf_report_lvur(ctx, bus; percent=true) -> Float64
    opf_report_pvur(ctx, bus; percent=true) -> Float64
    opf_report_current(ctx, block, id; side=:from, quantity=:neutral) -> Float64

Post-solve reporting for the objective building blocks: solved magnitudes in
PHYSICAL units (volts, percent, amps) in either unit mode. Call after
`JuMP.optimize!`.

`opf_report_vuf` is the counterpart to [`opf_vuf_term`](@ref), which minimizes
the SQUARED ratio — this returns the unsquared, directly comparable percentage.
Reading a squared-VUF objective value as if it were a VUF is the mistake these
helpers exist to prevent.

`opf_report_lvur` and `opf_report_pvur` return the line and phase voltage
unbalance rates, the quantities that the `lvur_max` and `pvur_max` bus limits
bound: the largest deviation of the three line-to-line or phase voltage
magnitudes from their mean, divided by the mean. Both are computed from the
solved phasors, so they work on any three-phase bus.

Implemented in the `BMOPFOpfExt` extension.
"""
function opf_report_sequence_voltage end
export opf_report_sequence_voltage

@doc (@doc opf_report_sequence_voltage)
function opf_report_vuf end
export opf_report_vuf

@doc (@doc opf_report_sequence_voltage)
function opf_report_lvur end
export opf_report_lvur

@doc (@doc opf_report_sequence_voltage)
function opf_report_pvur end
export opf_report_pvur

@doc (@doc opf_report_sequence_voltage)
function opf_report_current end
export opf_report_current

"""
    opf_control_effort_term(ctx, devices; reference=nothing, norm=:magnitude,
                            weight=1.0)

An [`OpfObjectiveTerm`](@ref) penalizing how far dispatchable devices move from
a reference operating point, as injected-current deviation in amps. `devices` is
a collection of `(block, id)` with `block` `"ibr"` or `"generator"`.

Current rather than P/Q deliberately: injected current is LINEAR in the decision
variables, so the penalty is a norm of affine expressions.

With the default `norm=:magnitude` each device contributes ONE grouped norm over
all its phases, making the penalty a group-lasso over devices: it drives whole
devices to their reference rather than nudging every device slightly. That is
the difference between "re-dispatch these two units" and "re-dispatch all forty
by 3% each", which `:squared` cannot express.

Implemented in the `BMOPFOpfExt` extension.
"""
function opf_control_effort_term end
export opf_control_effort_term

"""
    opf_vuf_term(ctx, buses; weight=1.0, percent=true)

An [`OpfObjectiveTerm`](@ref) penalizing the SQUARED voltage unbalance factor,
`Σ (|V2|/|V1|)^2`, in percent-squared by default (EN 50160 and
IEC 61000-2-2 state their limit as 2%, i.e. 4.0 here).

Squared deliberately. VUF looks like the one objective that must contain a
square root, and building it from [`smooth_norm`](@ref) is actively wrong: the
shift subtracts `eps` from numerator and denominator alike, and an `eps` sized
to condition a norm heading to zero is comparable to the numerator itself — a
true `|V2|` of 0.6 V against `eps = 0.26 V` mis-states the ratio by over 40%.
The squared ratio needs no `eps`, is exact and smooth, and is strictly monotone
in VUF so it orders solutions identically. Take `sqrt` post-solve.

The voltage base cancels in the ratio, so the term is identical in per-unit and
SI by construction.

!!! warning "Requires `vpos_min` on every listed bus"
    A ratio is well posed only while its denominator is bounded away from zero,
    and `|V1|` is decision-dependent. Every listed bus must declare `vpos_min`,
    which `bus.jl` enforces as an actual constraint; this throws otherwise
    rather than handing the solver a term it can drive to `0/0`.

    Prefer [`opf_sequence_term`](@ref) unless you specifically need the ratio:
    with `|V1|` near nominal the two order solutions almost identically, and the
    plain magnitude is exact, convex, cheaper, and has no denominator to guard.

Implemented in the `BMOPFOpfExt` extension.
"""
function opf_vuf_term end
export opf_vuf_term

"""
    opf_element_loss(ctx, block, id) -> JuMP expression
    opf_total_loss(ctx; blocks=("line","transformer","dc_branch","shunt")) -> JuMP expression

Active-power loss of one element, or of every element in `blocks`, as a JuMP
expression in the model's WORKING units (per-unit when `per_unit=true`).

- `"line"`, `"transformer"`: series and shunt losses of the element, built from
  the terminal-injection ledger the post-solve result uses.
- `"dc_branch"`: the ohmic loss of the conductors.
- `"shunt"`: the power `Re(Vᴴ Y V)` dissipated in the standalone `shunt`
  elements, such as earth electrodes and neutral-grounding resistors, with the
  whole admittance matrix. A shunt with no conductance and a symmetric
  susceptance matrix adds nothing. A shunt that represents a transformer core is
  counted with its transformer.

The first three blocks sum to `result["losses"]["p_loss"]`. The shunt block is
the `p_shunt` of [`profile_solution`](@ref), except for a shunt that names a
terminal its bus does not declare (`E.INT.UNKNOWN_TERMINAL`): this function drops
that terminal, and `p_shunt` is `NaN` (not assessed). On an AC network without
storage the total is the power injected by sources, generators and IBRs less the
power the loads draw. The conversion loss of storage and the loss in a resistive
`dc_grounding` are not in the total.
Capacitor banks and switches are lossless in the model; `"switch"` is rejected
rather than answered with a zero.

`opf_total_loss` throws an `ArgumentError` for a shunt that can supply active
power, because minimizing the total would reward it. Such a shunt has a negative
conductance at a terminal, or an admittance matrix whose Hermitian part (the
symmetric part of G and the antisymmetric part of B) has a negative eigenvalue. A
passive matrix written with three or more significant digits is always accepted,
although rounding can make an eigenvalue slightly negative. `opf_element_loss` still gives its value, and
`blocks=("line","transformer","dc_branch")` leaves shunts out.

`S_loss = Σ V · conj(I_into_element)` is BILINEAR in voltage and current, hence
an exact smooth quadratic. A loss objective needs no smoothing and no magnitude
— [`smooth_norm`](@ref) has no business here. (Semiconductor CONDUCTION loss is
a different quantity: it is linear in `|I|` and does need the norm, but that is
a device model rather than a network loss.)

!!! note "Losses are not generation cost"
    Minimizing loss is not minimizing [`generation_cost`](@ref). With
    heterogeneous generation prices the two disagree: least-loss dispatch will
    source from an expensive nearby unit rather than transport cheap distant
    power. Combine them deliberately with explicit weights.

Implemented in the `BMOPFOpfExt` extension (requires JuMP and a compatible
optimizer loaded).
"""
function opf_element_loss end
export opf_element_loss

@doc (@doc opf_element_loss)
function opf_total_loss end
export opf_total_loss

"""
    opf_sequence_voltage(ctx, bus; component=:negative) -> (re, im)

Symmetrical-component voltage at `bus` as a pair of affine JuMP expressions in
the model's working units. `component` is `:zero`, `:positive`, or `:negative`.

These are the same expressions the bus sequence BOUNDS are built from
(`vneg_max`, `vzero_max`, `vpos_min`/`vpos_max`), so a penalty and a limit on
the same quantity cannot drift apart.

The reference is phase-to-neutral where the bus neutral floats and
phase-to-ground otherwise; using phase-to-ground on a floating-neutral bus would
fold the neutral displacement into the zero-sequence component. Requires a
three-phase bus and throws otherwise, rather than reporting the unbalance of an
imagined one.

Positive sequence is phase a leading b leading c, by the labels at the voltage
source, followed through the network to the bus. The order in which the bus lists
its terminals does not matter. Where the network does not show that order
(`W.DOM.SEQUENCE_ORDER_UNTRACED`), the listed order is used. See
[Phase order of the sequence components](@ref phase-sequence-order).

The Fortescue transform is linear in the rectangular voltage variables, so both
returned expressions are affine. `re^2 + im^2` is therefore an exact smooth
quadratic needing no smoothing; only a MAGNITUDE penalty needs
[`smooth_norm`](@ref).

Implemented in the `BMOPFOpfExt` extension (requires JuMP and a compatible
optimizer loaded).
"""
function opf_sequence_voltage end
export opf_sequence_voltage

"""
    smooth_norm(ctx, x, y; scale, eps_rel=1e-3, annotate=true, name="")

Smooth 2-norm `sqrt(x^2 + y^2 + eps^2) - eps` of a complex quantity `(x, y)`, as
a JuMP expression on `ctx`'s model, with `eps = eps_rel * scale`.

The building block for any objective or constraint that needs the MAGNITUDE of a
phasor where the exact norm's gradient would be singular. It is C-infinity
everywhere including the origin (the exact norm's AD gradient there is 0/0, which
Ipopt rejects outright), and it underestimates the exact norm by at most `eps` —
a closed-form one-sided error budget rather than a tuning knob.

`scale` is the quantity's characteristic magnitude in the model's WORKING units
(a conductor rating for a current, a nominal voltage for a voltage), so the
relative smoothing is the same for every device in a heterogeneous fleet and the
same in SI and per-unit. See `ctx.bases` for the conversion.

`eps_rel`'s safe range depends on how the norm is used, and guidance correct in
one regime is wrong in the other:

  * The norm is being **minimized** (it is the objective, or a penalty term). The
    solve's endgame happens inside the smoothed region, so `eps` controls
    conditioning: keep it large, around the `1e-3` default. Shrinking it to
    solver-tolerance scale is measurably unreliable.
  * The norm is a **coefficient** in a term whose optimum is away from zero (a
    current-linear conduction loss, say). The solver never enters the smoothed
    region, `eps` costs nothing, and it can be as small as the accuracy target
    wants.

Implemented in the `BMOPFOpfExt` extension (requires JuMP and a compatible
optimizer loaded).
See also [`register_opf_differentiability_annotation!`](@ref), which this
records by default so the approximation is never silent.
"""
function smooth_norm end
export smooth_norm

"""
    register_opf_regularization!(ctx, name; method, weight, term_key,
        targets=[], purpose, units=:dimensionless, owner=:downstream,
        metadata=Dict(), replace=false)

Declare a downstream regularization without modifying the JuMP model. The
objective `term_key` and every target must already be registered semantic
objects. Duplicate names are rejected unless `replace=true`.
"""
function register_opf_regularization! end

"""Return defensive copies of all explicit regularization declarations."""
function opf_regularizations end

"""
    register_opf_differentiability_annotation!(ctx, name; kind, description,
        owner=:downstream, key=nothing, blocking=true, metadata=Dict(),
        replace=false)

Declare a differentiability hazard without changing the JuMP model. Use this
for extension-defined nonsmooth operators, Julia control flow that depends on a
parameter value, or formulation-specific locations that cannot safely accept a
parameter. Duplicate names are rejected unless `replace=true`.
"""
function register_opf_differentiability_annotation! end

"""Return defensive copies of all explicit differentiability annotations."""
function opf_differentiability_annotations end

"""
    opf_research_hashes(ctx) -> Dict{String,Any}

Return versioned SHA-256 fingerprints for the prepared working network, JuMP
model structure, current parameter state, regularization declarations, and
differentiability annotations.
These are construction/reproduction fingerprints, not certificates of
algebraic equivalence between independently formulated models.
"""
function opf_research_hashes end

"""
    bind_opf_parameter!(ctx, key, parameter, targets; kwargs...)

Bind a caller-created JuMP `Parameter` to one or more registered native or
downstream decision variables. `key` must have `kind == :parameter`; every
target must be a registered `OpfModelKey(:variable, ...)` in the same model.
The generated equality is `target = to_working_scale * parameter`.

Bindings may only be added before KCL finalization. `role=:structural` is
rejected because topology, terminal maps, and dimensions require rebuilding
the model. Supported roles are `:decision` and `:coefficient`.
"""
function bind_opf_parameter! end

"""Return the live JuMP parameter identified by its canonical key or alias."""
function opf_parameter end

"""Return a defensive metadata copy for one canonical parameter key or alias."""
function opf_parameter_binding end

"""Return defensive metadata copies for all registered parameter bindings."""
function opf_parameter_bindings end

"""
    opf_coefficient(ctx, key::OpfCoefficientKey, default)

Resolve a coefficient for a custom device builder. Returns `default` when no
provider is registered; otherwise calls the typed provider with
`(ctx, key, default)`. The returned scalar is in model working units.
"""
function opf_coefficient end

"""Return the registered coefficient provider, or `nothing` when absent."""
function opf_coefficient_provider end

"""Return a defensive copy of the coefficient-provider registry."""
function opf_coefficient_providers end

"""Return provider-consumption counts keyed by [`OpfCoefficientKey`](@ref)."""
function opf_coefficient_usage end

"""
    opf_differentiability_report(ctx; active_tolerance=1e-7,
        transition_tolerance=1e-5, dual_tolerance=1e-7)
        -> OpfDifferentiabilityReport

Return a conservative readiness and qualification report for downstream
implicit differentiation. Scalar inequalities are classified as active,
near-active, weakly active, or violated using normalized primal slack and the
multiplier's size. An active inequality is weakly active when its multiplier
elasticity ``|\\lambda| \\, s_{row} / s_{obj}`` is at most `dual_tolerance`: the
dual times the row's magnitude at the solution (the larger of its summed
absolute term values and its bound), divided by the objective's magnitude. The
measure is dimensionless, so the classification is the same in SI and in every
per-unit scaling mode; it is the relative change of the objective for a
relative change of the row's right-hand side of order one. An objective that
is numerically zero at the solution (magnitude at most `sqrt(eps())`, an
optimum at zero) has no relative scale; the raw multiplier is then compared
with `dual_tolerance`. A binding row whose magnitude is itself within
`active_tolerance` of zero (a limit at zero on a device that carries no
current) has no relative scale either; its right-hand side is then perturbed
by one working unit, the floor the primal activity test uses.
Explicit extension annotations classify graph-invisible nonsmooth
operators, dynamic branches, and unsupported parameter locations. This function
computes diagnostics only; JVP/VJP operations remain the responsibility of
DiffOpt or another downstream package.
"""
function opf_differentiability_report end

"""
    opf_checked_kkt_factorization(ctx; pivot_tolerance=1e-10)

Return a factorization callback suitable for DiffOpt's nonlinear KKT
factorization attribute. It records an [`OpfKKTDiagnostic`](@ref) on `ctx` and
throws [`OpfDifferentiationError`](@ref) when LU fails or its pivot-ratio proxy
is at or below `pivot_tolerance`. This API has no DiffOpt dependency; the
downstream package remains responsible for installing and invoking the callback.
"""
function opf_checked_kkt_factorization end

"""Return the most recent checked KKT diagnostic, or `nothing`."""
function opf_kkt_diagnostic end

"""
    opf_research_provenance(ctx; kwargs...) -> Dict{String,Any}

Return a defensive, JSON-compatible experiment snapshot for a staged OPF
context. The record includes software and solver versions, formulation and
construction choices, statuses, objective and residual summaries, parameter
and coefficient maps, initialization/smoothing metadata, active-set diagnostics,
regularizations, differentiability annotations, reproducibility hashes, and the
latest checked-KKT result. Active-set tolerance keywords are forwarded to
[`opf_differentiability_report`](@ref).
"""
function opf_research_provenance end

"""
    extension_state!(ctx, owner[, init])

Return the state namespace owned by `owner`, creating it from the zero-argument
function `init` when absent (`Dict{Symbol,Any}` by default). `owner` should
normally be the downstream package module or a package-specific singleton type;
namespaces prevent independent extensions from colliding in one OPF context.
"""
function extension_state! end

"""
    add_terminal_injection!(ctx, bus, terminal, cr, ci) -> ctx

Add a real/imaginary current expression injected **into** a bus terminal to the
staged model's KCL accumulator. This is the supported low-level seam for custom
devices. It must be called before [`enforce_kcl!`](@ref); unknown buses or
terminals and post-finalization mutation are rejected.

Currents use the model's working units (per-unit by default). A WYE device must
also add the negative return current at its neutral terminal.
"""
function add_terminal_injection! end

export OpfModelKey, OpfParameterScope, OpfParameterBinding, OpfRegularization
export OpfDifferentiabilityAnnotation
export opf_bus_voltage_key, opf_ground_current_key, opf_line_current_key
export opf_switch_current_key, opf_load_current_key
export opf_generator_current_key, opf_voltage_source_current_key
export opf_transformer_current_key, opf_transformer_tap_key
export opf_transformer_tap_reciprocal_key
export opf_nwinding_current_key, opf_ibr_current_key
export opf_ibr_power_key
export opf_ibr_voltage_magnitude_key
export opf_dc_voltage_key, opf_dc_ground_current_key
export opf_dc_branch_current_key, opf_converter_dc_current_key
export opf_dc_load_current_key, opf_dc_source_current_key
export opf_dc_source_power_key
export OpfDifferentiabilityReport, OpfKKTDiagnostic, OpfDifferentiationError
export CaseCheckError
export OpfScaling, OpfDiagnosticSchema
export OpfBuildManifest, OpfDeviceBuilder, OpfBuildSpec
export OpfCoefficientKey, OpfCoefficientProvider
export opf_model, opf_network, opf_bases, opf_coordinate_bases
export opf_diagnostic_schema
export opf_lifecycle
export opf_neutral_labels
export opf_build_manifest, opf_build_spec, opf_stage_completed
export initialize_opf_model, set_opf_start_values!
export add_opf_operational_limits!, add_opf_device_constraints!
export set_opf_objective!
export register_opf_object!, opf_object, opf_object_keys
export register_opf_objective_term!, opf_primal, opf_constraint_value
export opf_constraint_slack, opf_dual, opf_physical_dual, opf_physical_duals,
    opf_objective_value
export OpfPortPrice, OpfMarginalPriceReport, opf_marginal_prices
# Global lower bounds (issue #590) are held out of the public API: not exported.
export register_opf_regularization!, opf_regularizations, opf_research_hashes
export register_opf_differentiability_annotation!
export opf_differentiability_annotations
export bind_opf_parameter!, opf_parameter, opf_parameter_binding
export opf_parameter_bindings
export opf_coefficient, opf_coefficient_provider, opf_coefficient_providers
export opf_coefficient_usage, opf_differentiability_report
export opf_checked_kkt_factorization, opf_kkt_diagnostic
export opf_research_provenance
export extension_state!, add_terminal_injection!, register_opf_result_extractor!

"""
    build_opf_model(net; kwargs...) -> ctx
    enforce_kcl!(ctx) -> ctx
    optimize_opf!(ctx, other_contexts...; kwargs...) -> JuMP.Model
    generation_cost(ctx) -> JuMP.QuadExpr
    extract_result(ctx; solution_hook!=nothing) -> Dict{String,Any}

Staged build/solve/extract API — the composable form of [`solve_opf`](@ref).
Implemented in the `BMOPFOpfExt` extension (requires JuMP and a compatible
optimizer loaded).

`solve_opf` fuses model construction, KCL, the solve, and result extraction into
one call. The staged functions expose the same pipeline as discrete steps so a
caller can build **several OPF snapshots into one JuMP model**, couple them with
its own cross-snapshot constraints (e.g. battery state-of-charge dynamics linking
period `t` to `t+1`), set a single combined objective, [`optimize_opf!`](@ref) once, and
extract each snapshot's result. This is the supported path for multi-period
formulations that the single-snapshot `solve_opf` cannot express;
[`solve_multiperiod_opf`](@ref) packages it for batteries on IBRs.

Typical multi-period skeleton:

```julia
using JuMP, Ipopt
model = JuMP.Model(with_objective_scaling(Ipopt.Optimizer))
duration_hours = fill(1.0, T)  # replace with each period's actual duration
ctxs  = [build_opf_model(net; t_index=t, model=model, add_objective=false,
                         model_hook! = storage_ports!) for t in 1:T]
# couple snapshots: SOC[t+1] = SOC[t] + Δt·(charge − discharge) …
link_soc!(model, ctxs)
JuMP.@objective(model, Min,
    sum(duration_hours[t] * generation_cost(ctxs[t]) for t in 1:T) + storage_cost)
optimize_opf!(ctxs...)
results = [extract_result(c) for c in ctxs]
```

!!! warning "`enforce_kcl!` is not optional"
    `build_opf_model` deliberately does not stamp KCL, so that a `model_hook!`
    can still contribute to the nodal accumulators. Until `enforce_kcl!` runs,
    the network is electrically disconnected and bus voltages are free
    variables, so any objective over them is minimized without physics — the
    solve can return a successful-looking status and a physically meaningless
    answer. `solve_opf` handles this for you; [`optimize_opf!`](@ref) explicitly
    finalizes all supplied ready contexts before solving. The manual alternative
    is `foreach(enforce_kcl!, ctxs)` followed by `JuMP.optimize!(model)`.

    This is guarded by default. `JuMP.optimize!` raises on a model holding any
    context whose KCL stage never ran, and `extract_result` raises on such a
    context. Two limits are worth knowing: the optimize-time check is a JuMP
    optimize hook, so a hook installed *after* `build_opf_model` supersedes it
    (the `extract_result` check still applies), and a `JuMP.copy_model` of a
    guarded model is refused outright because the copy carries the hook but not
    the guard's state. Pass `kcl_guard=false` to `build_opf_model` /
    `initialize_opf_model` to opt out of the optimize-time check.

The full per-argument contract for each function is documented on its own entry
below.
"""
function build_opf_model end
export build_opf_model

"""
    with_objective_scaling(optimizer; objective_scale=:auto)

Wrap a JuMP optimizer so that the objective is divided by a scale before the
solver sees it, and objective values, objective bounds and duals are multiplied
back. Pass the result to `JuMP.Model`:

```julia
model = JuMP.Model(with_objective_scaling(Ipopt.Optimizer))
```

[`solve_opf`](@ref), [`solve_pf`](@ref), [`solve_feasibility_opf`](@ref) and
[`build_opf_model`](@ref) do this for the models they create; use it for a model
you create yourself, such as one shared by several snapshots. `objective_scale`
is `:auto` (the largest entry of the objective's gradient at the start values
when it is below 1, otherwise 1; computed each time the model is solved), a
positive number used as given, or
`:off`, which returns `optimizer` unchanged. A solver without MathOptInterface's
incremental interface is returned unwrapped. See
[Objective scaling](@ref objective-scaling).

Implemented in the `BMOPFOpfExt` extension (requires JuMP).
"""
function with_objective_scaling end
export with_objective_scaling

"""
    enforce_kcl!(ctx) -> ctx

Enforce Kirchhoff's current law for one snapshot's accumulators (AC nodal balance
+ DC network), after every device constraint and `model_hook!` injection for that
snapshot has contributed. Second step of the staged API (see
[`build_opf_model`](@ref)); call once per snapshot `ctx` before `JuMP.optimize!`.
Implemented in the `BMOPFOpfExt` extension.
"""
function enforce_kcl! end
export enforce_kcl!

"""
    optimize_opf!(ctx, other_contexts...; kwargs...) -> JuMP.Model

Finalize the supplied staged OPF contexts and optimize their shared JuMP model
once. Call after all device/extension contributions, coupling constraints,
objective choices, and optimizer configuration are complete. Returns the same
model; extract each snapshot with [`extract_result`](@ref).

Preflight rejects empty input, duplicate contexts, mixed models, invalid KCL
stage/lifecycle state, and omitted unfinished contexts registered with the
model's KCL guard before constructing any KCL. Supplied contexts are checked
even if they were built with `kcl_guard=false`; omitted unregistered contexts
cannot be discovered by the helper. KCL requires the existing device-physics
stage, not a default objective or every optional construction stage. Callers
must finish their custom contributions before requesting finalization.

Already-finalized contexts retain their KCL constraints and handles. Repeated
calls request another solve but never stamp KCL twice. The helper runs the
model-wide KCL check and preserves the existing optimize-hook chain, including
copied-model safeguards. Arbitrary hook or optimizer failures do not roll back
successful finalization.

Keywords are forwarded to `JuMP.optimize!` and its installed hook; acceptance
of hook-specific keywords belongs to that hook. `ignore_optimize_hook` is
rejected whenever supplied, including `false`. Set solver attributes on the
model before calling. Cached and direct JuMP models are supported subject to
their optimizer's formulation support.

This is an initial-build finalization convenience, not a parameter refresh.
After supported parameter-value changes use [`resolve_opf!`](@ref), which
refreshes a cached optimizer. Structural/domain changes require rebuilding.
Implemented in the `BMOPFOpfExt` extension.
"""
function optimize_opf! end
export optimize_opf!

"""
    generation_cost(ctx) -> JuMP.QuadExpr

The snapshot's total active-power generation-cost-rate expression (currency/hour) — the
quantity [`solve_opf`](@ref) minimizes — returned WITHOUT setting it on the
model. For a multi-period monetary objective, multiply each expression by that
period's duration in hours before summing it with any custom cost terms; a bare
sum is only valid when all periods have the same duration and only the optimizer,
not the reported currency total, matters. Pairs with
`build_opf_model(...; add_objective=false)`.
Implemented in the `BMOPFOpfExt` extension.
"""
function generation_cost end
export generation_cost

"""
    extract_result(ctx; solution_hook!=nothing) -> Dict{String,Any}

Extract one snapshot's SI result dict from the solved model (call
`JuMP.optimize!(opf_model(ctx))` first). Mirrors [`solve_opf`](@ref)'s output for that
snapshot: runs the optional `solution_hook!(ctx, result)`, attaches `opt_profile`,
and unwraps per-unit back to SI. Final step of the staged API (see
[`build_opf_model`](@ref)). Implemented in the `BMOPFOpfExt` extension.
"""
function extract_result end
export extract_result

# ---------------------------------------------------------------------------
# Exports
# ---------------------------------------------------------------------------

export Severity, ERROR, WARNING, INFO
export Finding, SummaryReport, SolutionReport
export ScientificContractResult, contract_result_to_dict
export explain_finding
export expand_findings, is_rolled_up
export execute_contract, execute_case_parse, execute_analysis, execute_solution_verification
export execute_finding_explanation, execution_error_response
export check_parallel_member_limit_preservation
export check_neutral_ground_reference_preservation
export check_claimed_solution_validity
export check_load_voltage_base_consistency
export check_transformer_tap_domain_preservation
export check_transformer_winding_convention_preservation
export check_decision_preservation_manifest
export check_kron_boundary_recovery
export check_positive_sequence_collapse
export check_state_dependent_equivalent
export check_reference_singularity
export check_terminal_permutation_invariance
export check_solved_network_feasibility
export check_unit_base_serialization_invariance
export check_operability
export errors, warnings, infos
export profile_solution, render_solution, solution_check
export bus_voltage_table, branch_current_table, device_power_table
export voltage_profile, conductor_loading, VoltageProfile, ConductorLoading
export parse_bmopf, write_bmopf
export write_result, read_result
export write_solution, read_solution, solution_document, read_solution_or_result
export to_pmd
export from_dss, to_dss, powerio_source_behavior_contract
export powerio_findings
export DSSConversionError, dss_conversion_error_to_dict
export project_solution, dispatch_as_loads
export sideload_coordinates!, sideload_geolayer!
export analyze, render
export load_config                      # tunable thresholds (config/default.toml)
export is_timeseries, get_snapshot      # useful for interactive use

# NOT exported (call qualified; stable in behavior, not committed by name):
#   migrate               — runs automatically inside parse_bmopf
#   render_markdown/render_terminal — backends of the `render` verb
#   voltage_zone_summary  — internal aggregation behind profile_solution

# Per-pass analysis and validation entry points. These are deliberate public
# API (documented in analysis.md and toured by the walkthrough example):
# each pass is callable standalone for targeted checks, and its finding codes
# are covered by the stability contract in dev/versioning.md.
export transformer_phase_relation
export inventory_analysis
export voltage_level_analysis
export connectivity_analysis
export service_area_analysis
export diversity_analysis
export operational_analysis
export load_model_analysis
export provenance_analysis
export infeasibility_preflight
export schema_check
export completeness_check
export domain_rules_check
export redundancy_check
export integrity_check
export spec_conformance_check
export benchmark_readiness_check
export spatial_review_decision, apply_spatial_review, spatial_review_geojson
export render_spatial_review, export_spatial_review
export render_ascii_tree
export augment_case, AugmentationRecipe, default_recipe
export fix_case, FixRecipe, bound_generator_reactive_power
export add_generators, GeneratorRecipe, default_generator_recipe
export add_ibrs, IBRRecipe, default_ibr_recipe
export add_statcom!
export TransformationManifest, TransformEntry, manifest_to_dict, render_manifest
export CaseScenario, materialize_scenario, run_case_sweep, write_case_log
export ScenarioEdit, ScenarioPreview, SourceVoltageEdit, apply_scenario, preview_scenario
export LoadLawEdit, mix_zip, DeltaLoadEdit, GroundingEdit, ServicePhaseEdit
export load_law_preset, load_law_presets
export transformer_unit, transformer_units, match_transformer_unit, transformer_unit_parameters,
       TransformerSnapEdit
export SourceImpedanceEdit, UpstreamSupplyEdit
export conductor_type, conductor_types, conductor_ratings, conductor_wire_data,
       conductor_parameters, stranded_conductor_parameters, match_conductor_type,
       ConductorSnapEdit
export grid_code_presets, grid_code_preset, voltage_limit_recipe
export render_scenario, clear_scenario_provenance
export diagnose_infeasibility
export merge_series_lines, remove_dangling_lines
export remove_open_switches, collapse_closed_switches
export simplify_network
export opti_kron_model, OptiKronModel, opti_kron_load_injections, extract_downstream_network
export downstream_bus_counts, opti_kron_noload
export OptiKronSet, OptiKronBox, OptiKronHull, OptiKronEllipsoid, OptiKronWasserstein
export opti_kron_screen, OptiKronScreen, opti_kron_errors, opti_kron_worst_errors
export opti_kron_reduction, OptiKronResult, opti_kron_required_buses
export kron_reduce_buses, lift_solution, kron_reduce_neutrals
export transformer_yprim, export_yprim, write_yprim
export ybus_passive, YbusResult, line_yprim, YbusCutoffs
export ybus_linearized, LinearizedYbus
export ybus_augmented, AugYbusResult, IdealCoupling
export overhead_line_constants, compile_linecode, compile_linecodes!

# ---------------------------------------------------------------------------
# Error hints
# ---------------------------------------------------------------------------

function __init__()
    # The OPF entry points are stubs whose methods live in the BMOPFOpfExt
    # package extension; without it a call raises a bare MethodError. Point
    # the user at the missing extension instead.
    Base.Experimental.register_error_hint(MethodError) do io, exc, _argtypes, _kwargs
        if exc.f in (solve_opf, solve_pf, solve_feasibility_opf)
            print(io, "\n\n`$(nameof(exc.f))` is provided by the BMOPFOpfExt " *
                      "package extension, which activates when JuMP is loaded. " *
                      "Add JuMP and a local NLP solver once, for example " *
                      "`import Pkg; Pkg.add([\"JuMP\", \"Ipopt\"])` (or \"MadNLP\"), " *
                      "and load both; or pass another JuMP optimizer explicitly.")
        end
    end
end


"""
    resolve_opf!(ctx, other_contexts...; warm_start=true, kwargs...) -> JuMP.Model

Reload a cached optimizer after supported parameter-value updates, then solve
its shared model once. All supplied contexts must belong to that model and
already have KCL enforced. Existing optimize hooks are honored. Direct models
are unsupported: rebuild those explicitly. JuMP handles and attributes survive;
solver factorizations do not. Topology, dimensions and voltage-domain changes
require rebuilding. Check physical residuals independently after solving.

With `warm_start=true` (the default), the most recent feasible primal point
from `optimize_opf!` or `resolve_opf!` (or a still-valid solution from a plain
`JuMP.optimize!`) replaces the variable start values, and its duals become dual
starts wherever the optimizer supports them. It is captured right after each
solve, so changing parameter values before calling `resolve_opf!` keeps it. For Ipopt
and POUNCE, which share Ipopt's option names, `warm_start_init_point="yes"`, `mu_init=1e-6`, `warm_start_bound_push=1e-6` and
`warm_start_mult_bound_push=1e-6` are set unless the caller already set those
options. A warm start steers the solver toward the previous operating point; it
does not certify which local solution is found. `warm_start=false` restores the
build's original start values and the options this function set, giving a
cold re-solve. Remaining keywords are passed to `JuMP.optimize!`.
"""
function resolve_opf! end
export resolve_opf!

# Public names that are deliberately not exported: supported API, reached as
# `BMOPFTools.name` or imported explicitly. Julia 1.11 introduced the `public`
# keyword; on the Julia 1.10 floor this statement does not parse, so it is
# evaluated from a string there and skipped. The list is checked against
# `test/public_api.toml`.
VERSION >= v"1.11.0-DEV.469" && eval(Meta.parse("""
    public AbstractOpfScalingPolicy, SIUnitsScaling, ClassicPerUnitScaling,
        ConsistentPerUnitScaling, ZonePerUnitScaling, ZonalAmpacityScaling,
        zonal_ampacity_bases, opf_scaling_policy, opf_scaling_policy_data,
        opf_ac_coordinate_bases, opf_dc_coordinate_bases,
        register_opf_constraint!,
        OpfSemanticBlock, register_opf_semantic_block!, opf_semantic_blocks,
        nwinding_yprim, migrate, powerio_version, voltage_zone_summary,
        LoadComponent, LoadVoltageLaw, load_components, load_power, load_admittance,
        load_law_terms, load_voltage, load_node_indices, stamp_load_admittance!,
        FrozenDispatchEquilibrium, frozen_dispatch_equilibrium, frozen_dispatch_scope,
        equilibrium_voltages, equilibrium_residual, equilibrium_jacobian,
        render_terminal, render_markdown, render_json, render_solution_markdown
    """))

include("mcp/server.jl")
include("precompile.jl")

end # module BMOPFTools
