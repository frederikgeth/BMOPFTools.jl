# roundtrip_helpers.jl
#
# Shared machinery for the BMOPF ↔ OpenDSS round-trip fidelity study
# (DSS → BMOPF → DSS). Both the standalone diagnostic script
# (scripts/roundtrip_fidelity.jl) and the committed regression testset in
# test/runtests.jl `include` this file so they diagnose fidelity identically.
#
# The file references `from_dss`/`to_dss` (BMOPFTools, must be `using`-ed by the
# includer) and, for the optional power-flow gate, `OpenDSSDirect` — resolved
# lazily at call time, so this file includes cleanly even when OpenDSSDirect is
# absent. PF functions must simply not be *called* in that case.
#
# Three signal sources, in priority order:
#   1. PowerIO warnings  — from_dss parse warnings + to_dss export warnings.
#   2. Semantic diff     — structural diff of net1 (from original) vs net2 (from
#                          regenerated DSS); both normalized by from_dss, so any
#                          difference is real round-trip information loss.
#   3. PF cross-check    — solve original vs regenerated DSS in OpenDSS, compare
#                          node voltages (isolates export fidelity).

# Load-once guard: several test files (`roundtrip_fidelity_tests.jl`,
# `projection_tests.jl`) include this helper, and re-evaluating the `struct`
# definitions in the same module would error. A top-level `if` introduces no new
# scope, so the definitions below still land in the enclosing module.
if !@isdefined(_ROUNDTRIP_HELPERS_LOADED)
const _ROUNDTRIP_HELPERS_LOADED = true

include(joinpath(@__DIR__, "voltage_comparison.jl"))
isdefined(@__MODULE__, :ORACLE_PF_ATOL_V) || include(joinpath(@__DIR__, "tolerances.jl"))

# Explicit reviewed correspondences apply only to the named checked-in fixtures.
# External cases keep identity correspondence unless their caller supplies a map.
const _ROUNDTRIP_NODE_MAPS = BMOPFTools.JSON3.read(
    read(joinpath(@__DIR__, "data", "roundtrip_node_maps.json"), String), Dict{String,Any})
function roundtrip_fixture_node_map(path)
    dirname(abspath(path)) == normpath(joinpath(@__DIR__, "data", "pf_comparison")) || return nothing
    get(_ROUNDTRIP_NODE_MAPS, first(splitext(basename(path))), nothing)
end

# ── Data structures ─────────────────────────────────────────────────────────

"""
A single structural difference between two `from_dss`-normalized network dicts.
`kind ∈ (:missing, :extra, :topology_mismatch, :numeric_mismatch, :type_mismatch)`.
`v1`/`v2` are the values in the original / regenerated net (`nothing` if absent).
"""
struct Diff
    path::String                       # e.g. "transformer.wye_delta.t1.r_series_to"
    component_type::Symbol             # :bus :line :transformer ...
    subtype::Union{Symbol,Nothing}    # transformer subtype, else nothing
    id::Union{String,Nothing}          # component id, nothing for collection-level miss
    field::Union{String,Nothing}       # leaf field, nothing for whole-component miss
    kind::Symbol
    v1::Any
    v2::Any
end

"Result of the OpenDSS power-flow cross-check for one case."
struct PFResult
    solved::Bool                       # regenerated DSS converged in OpenDSS
    matched::Bool                      # all compared nodes within tolerance
    skipped::Bool                      # OpenDSSDirect absent, or original didn't solve
    max_dV::Float64                    # max |V_orig - V_regen| over compared nodes (V)
    n_nodes_compared::Int
    over_tol_nodes::Vector{Tuple{String,Float64}}
    note::String
    missing_nodes::Vector{String}      # required nodes without an observation
    comparison::Union{Nothing,VoltageComparison}  # nothing when no comparison ran
end
PFResult(solved, matched, skipped, max_dV, n, over, note) =
    PFResult(solved, matched, skipped, max_dV, n, over, note, String[], nothing)

# A PF result is "clean" only with a solved, nonempty, complete comparison.
# Skipped results carry no numerical verdict.
pf_ok(pf::PFResult) = !pf.skipped && pf.solved && pf.matched && pf.n_nodes_compared > 0

"Full per-case diagnostic bundle across all three signal sources."
struct CaseReport
    case::String                       # stem, e.g. "pf_yd_xfmr"
    path::String                       # absolute source .dss path
    tier::Symbol                       # :A or :B
    parse_warnings::Vector{String}
    export_warnings::Vector{String}
    semantic_diffs::Vector{Diff}
    pf::PFResult
    errors::Vector{String}
end

# ── Field classification ────────────────────────────────────────────────────

# Top-level keys that are tool-private / non-semantic — never diffed.
const EXCLUDE_TOP_KEYS = Set(["_meta", "name", "meta"])

# Component collections walked by semantic_diff (transformer handled specially).
const COMPONENT_TYPES = [:bus, :linecode, :line, :transformer, :switch, :load,
                         :generator, :voltage_source, :shunt, :capacitor, :ibr]

# Fields that must match EXACTLY (structure/topology). Everything else numeric
# is compared with isapprox.
const TOPOLOGY_FIELDS = Set([
    "bus_from", "bus_to", "bus", "terminal_map", "terminal_map_from",
    "terminal_map_to", "terminal_names", "neutral_terminal",
    "perfectly_grounded_terminals", "configuration", "linecode", "open_switch",
    "model", "delta_roll", "prime_mover", "topology"])

_isnumberish(x::Number) = true
_isnumberish(x::AbstractArray) = !isempty(x) && all(_isnumberish, x)
_isnumberish(::Any) = false

# ── Semantic diff ───────────────────────────────────────────────────────────

"""
    semantic_diff(net1, net2; rtol=1e-6, atol=0.0) -> Vector{Diff}

Structurally diff two BMOPF network dicts, both assumed `from_dss`-normalized.
Topology fields compare exactly; numeric fields with `isapprox`. Any difference
is round-trip information loss localized to a component/field.
"""
function semantic_diff(net1::AbstractDict, net2::AbstractDict; rtol=1e-6, atol=0.0)::Vector{Diff}
    diffs = Diff[]
    for ctype in COMPONENT_TYPES
        c1 = get(net1, string(ctype), nothing)
        c2 = get(net2, string(ctype), nothing)
        (c1 === nothing && c2 === nothing) && continue
        if ctype == :transformer
            _diff_transformers(c1, c2, diffs; rtol, atol)
        elseif ctype == :voltage_source
            _diff_voltage_sources(c1, c2, diffs; rtol, atol)
        else
            _diff_collection(ctype, nothing, _asdict(c1), _asdict(c2), diffs; rtol, atol)
        end
    end
    diffs
end

_asdict(::Nothing) = Dict{String,Any}()
_asdict(d::AbstractDict) = d

# Flat collection: {id => component-dict}.
function _diff_collection(ctype::Symbol, subtype, c1::AbstractDict, c2::AbstractDict,
                          diffs::Vector{Diff}; rtol, atol)
    pfx = subtype === nothing ? string(ctype) : "$(ctype).$(subtype)"
    for id in union(keys(c1), keys(c2))
        in1, in2 = haskey(c1, id), haskey(c2, id)
        if in1 && !in2
            push!(diffs, Diff("$pfx.$id", ctype, subtype, id, nothing, :missing, c1[id], nothing))
        elseif in2 && !in1
            push!(diffs, Diff("$pfx.$id", ctype, subtype, id, nothing, :extra, nothing, c2[id]))
        else
            _diff_component("$pfx.$id", ctype, subtype, id, c1[id], c2[id], diffs; rtol, atol)
        end
    end
end

# One component: {field => value}.
function _diff_component(path::String, ctype::Symbol, subtype, id::String,
                         a::AbstractDict, b::AbstractDict, diffs::Vector{Diff}; rtol, atol)
    for field in union(keys(a), keys(b))
        ina, inb = haskey(a, field), haskey(b, field)
        fpath = "$path.$field"
        if ina && !inb
            push!(diffs, Diff(fpath, ctype, subtype, id, field, :missing, a[field], nothing))
        elseif inb && !ina
            push!(diffs, Diff(fpath, ctype, subtype, id, field, :extra, nothing, b[field]))
        else
            d = _cmp_field(fpath, ctype, subtype, id, field, a[field], b[field]; rtol, atol)
            d === nothing || push!(diffs, d)
        end
    end
end

# Leaf comparison: topology → exact, numeric → isapprox, nested dict → recurse.
function _cmp_field(fpath, ctype, subtype, id, field, v1, v2; rtol, atol)
    if v1 isa AbstractDict && v2 isa AbstractDict
        # Nested sub-dict (e.g. load "cost" or n_winding windings): recurse and
        # fold child diffs up under this field's kind if any differ.
        child = Diff[]
        _diff_component(fpath, ctype, subtype, id, v1, v2, child; rtol, atol)
        isempty(child) && return nothing
        return Diff(fpath, ctype, subtype, id, field, :numeric_mismatch, v1, v2)
    end
    if field in TOPOLOGY_FIELDS
        return isequal(v1, v2) ? nothing :
               Diff(fpath, ctype, subtype, id, field, :topology_mismatch, v1, v2)
    end
    if _isnumberish(v1) && _isnumberish(v2)
        if v1 isa AbstractArray || v2 isa AbstractArray
            if size(v1) != size(v2)
                return Diff(fpath, ctype, subtype, id, field, :topology_mismatch, v1, v2)
            end
            return all(isapprox.(v1, v2; rtol, atol)) ? nothing :
                   Diff(fpath, ctype, subtype, id, field, :numeric_mismatch, v1, v2)
        end
        return isapprox(v1, v2; rtol, atol) ? nothing :
               Diff(fpath, ctype, subtype, id, field, :numeric_mismatch, v1, v2)
    end
    # Fallback: differing types or non-numeric scalars (strings/bools).
    isequal(v1, v2) && return nothing
    kind = (typeof(v1) == typeof(v2)) ? :topology_mismatch : :type_mismatch
    Diff(fpath, ctype, subtype, id, field, kind, v1, v2)
end

# Transformers: nested by subtype. Match ids ACROSS subtypes first so a subtype
# change is reported as such, not as a drop+add.
function _diff_transformers(t1, t2, diffs::Vector{Diff}; rtol, atol)
    t1 = _asdict(t1); t2 = _asdict(t2)
    loc1 = _xfmr_locations(t1)          # id => subtype
    loc2 = _xfmr_locations(t2)
    for id in union(keys(loc1), keys(loc2))
        s1 = get(loc1, id, nothing)
        s2 = get(loc2, id, nothing)
        if s1 === nothing
            push!(diffs, Diff("transformer.$s2.$id", :transformer, Symbol(s2), id, nothing,
                              :extra, nothing, t2[s2][id]))
        elseif s2 === nothing
            push!(diffs, Diff("transformer.$s1.$id", :transformer, Symbol(s1), id, nothing,
                              :missing, t1[s1][id], nothing))
        elseif s1 != s2
            push!(diffs, Diff("transformer.$id.subtype", :transformer, Symbol(s1), id,
                              "subtype", :topology_mismatch, s1, s2))
        else
            _diff_component("transformer.$s1.$id", :transformer, Symbol(s1), id,
                            t1[s1][id], t2[s2][id], diffs; rtol, atol)
        end
    end
end

# id => subtype map across all transformer subtypes.
function _xfmr_locations(t::AbstractDict)
    loc = Dict{String,String}()
    for (subtype, bank) in t
        bank isa AbstractDict || continue
        for id in keys(bank)
            loc[id] = subtype
        end
    end
    loc
end

# Voltage sources: the DSS writer may rename/re-split merged sources, so match
# id-agnostically on (bus, sorted terminal_map) before falling back to id.
function _diff_voltage_sources(v1, v2, diffs::Vector{Diff}; rtol, atol)
    v1 = _asdict(v1); v2 = _asdict(v2)
    key(vs) = (get(vs, "bus", nothing), sort(string.(get(vs, "terminal_map", String[]))))
    idx2 = Dict(key(vs) => id for (id, vs) in v2)
    matched2 = Set{String}()
    for (id1, vs1) in v1
        k = key(vs1)
        if haskey(idx2, k)
            id2 = idx2[k]
            push!(matched2, id2)
            _diff_component("voltage_source.$id1", :voltage_source, nothing, id1,
                            vs1, v2[id2], diffs; rtol, atol)
        else
            push!(diffs, Diff("voltage_source.$id1", :voltage_source, nothing, id1,
                              nothing, :missing, vs1, nothing))
        end
    end
    for (id2, vs2) in v2
        id2 in matched2 && continue
        push!(diffs, Diff("voltage_source.$id2", :voltage_source, nothing, id2,
                          nothing, :extra, nothing, vs2))
    end
end

# ── Failure-mode taxonomy ───────────────────────────────────────────────────

"""
    classify_diff(d::Diff) -> Symbol

Map a structural Diff to an actionable failure mode.
"""
function classify_diff(d::Diff)::Symbol
    f = d.field
    if d.field == "subtype"
        return :transformer_subtype_changed
    elseif d.kind == :missing && d.field === nothing
        return d.component_type in (:shunt,) ? :grounding_neutral_lost : :component_dropped
    elseif d.kind == :extra && d.field === nothing
        return d.component_type == :voltage_source ? :source_split_mismatch : :component_added
    elseif f !== nothing && (occursin("terminal_map", f) || f == "terminal_names")
        return :terminal_map_altered
    elseif f in ("neutral_terminal", "perfectly_grounded_terminals")
        return :grounding_neutral_lost
    elseif f in ("configuration", "delta_roll")
        return :configuration_changed
    elseif f == "linecode"
        return :linecode_ref_broken
    elseif f == "model"
        return :load_model_changed
    elseif f !== nothing && (occursin("r_series", f) || occursin("x_series", f) ||
                             occursin("R_series", f) || occursin("X_series", f) ||
                             occursin("x_sc", f) || occursin("r_winding", f))
        return :impedance_drifted
    elseif f !== nothing && (occursin("no_load", f) || startswith(f, "G_") ||
                             startswith(f, "B_") || occursin("shunt", f))
        return :admittance_drifted
    elseif d.component_type == :voltage_source
        return :source_split_mismatch
    elseif d.component_type == :load
        return :load_model_changed
    else
        return :other_mismatch
    end
end

# Keyword → (component_type, failure_mode) for PowerIO warning strings.
const _WARN_RULES = [
    (r"reactor|phases\s*=\s*1|grounding|neutral"i, (:shunt, :grounding_neutral_lost)),
    (r"shunt admittance|susceptance|capacit"i,    (:shunt, :admittance_drifted)),
    (r"regcontrol|tap|regulator"i,                (:transformer, :unrepresentable_warned)),
    (r"loadshape|time.?series|profile"i,          (:load, :unrepresentable_warned)),
    (r"transformer|winding|leakage"i,             (:transformer, :impedance_drifted)),
]

"""
    classify_warning(w::String) -> Tuple{Symbol,Symbol}

Map a raw PowerIO warning string to (component_type, failure_mode). Falls back to
(:network, :unrepresentable_warned) for unmatched warnings.
"""
function classify_warning(w::AbstractString)::Tuple{Symbol,Symbol}
    for (re, tag) in _WARN_RULES
        occursin(re, w) && return tag
    end
    (:network, :unrepresentable_warned)
end

# ── OpenDSS power-flow gate ─────────────────────────────────────────────────
# References `OpenDSSDirect` (must be in the includer's scope when CALLED).

"""
    ods_solve_volts(dss_path) -> (converged::Bool, Dict{String,ComplexF64})

Clear, redirect and explicitly Solve the DSS file in OpenDSS. Returns whether the
solution converged and a dict of lowercased non-earth node name → complex volts.
Node names are lowercased so an original (mixed-case) and its regenerated
(case-folded) counterpart align.
"""
function ods_solve_volts(dss_path::String)
    absolute_path = abspath(dss_path)
    original_dir = pwd()
    try
        OpenDSSDirect.dss("Clear")
        # Keep any Export/Show output the deck emits out of the working directory.
        OpenDSSDirect.dss("Set DataPath=\"$(tempdir())\"")
        OpenDSSDirect.dss("Redirect \"$(absolute_path)\"")
        OpenDSSDirect.dss("Solve")
        conv = OpenDSSDirect.Solution.Converged()
        names = OpenDSSDirect.Circuit.AllNodeNames()
        volts = OpenDSSDirect.Circuit.AllBusVolts()
        d = node_voltages(names, volts; rename=lowercase)
        return conv, d
    finally
        cd(original_dir) # OpenDSS Set DataPath/Redirect can change the process cwd.
    end
end

"""
    export_auxiliary_nodes(volts) -> Vector{String}

The nodes of an exported deck that the PowerIO exporter adds as auxiliary
construction nodes: ideal-source equivalents, the internal EMF bus of a
source, current auxiliaries. The exporter names all of them with its reserved
prefix `_pio_`, so they have no counterpart in the original and need none. Any
other node without a counterpart is a defect in a like-for-like comparison.
"""
export_auxiliary_nodes(volts::AbstractDict) =
    sort!([String(node) for node in keys(volts) if startswith(String(node), "_pio_")])

"""
    pf_cross_check(orig_path, regen_path; atol=0.3, rtol=1e-3) -> PFResult

Solve original and regenerated DSS in OpenDSS and compare every energized
source node by its original name. Missing nodes make the comparison incomplete.
"""
function pf_cross_check(orig_path::String, regen_path::String; atol=0.3, rtol=1e-3, node_map=nothing)::PFResult
    conv1, V1 = ods_solve_volts(orig_path)
    if !conv1
        return PFResult(false, false, true, NaN, 0, Tuple{String,Float64}[],
                        "original DSS did not converge; PF gate skipped")
    end
    local conv2, V2
    try
        conv2, V2 = ods_solve_volts(regen_path)
    catch e
        return PFResult(false, false, false, NaN, 0, Tuple{String,Float64}[],
                        "regenerated DSS failed to load/solve: $(sprint(showerror, e))")
    end
    if !conv2
        return PFResult(false, false, false, NaN, 0, Tuple{String,Float64}[],
                        "regenerated DSS did not converge")
    end
    # Like for like: every node of the regenerated deck has a counterpart,
    # or is an auxiliary node of the exporter.
    compare_volts(V1, V2; atol, rtol, node_map, extra=export_auxiliary_nodes(V2))
end

# ── OPF-solution ↔ OpenDSS oracle ────────────────────────────────────────────
# Validates a *solved* OPF snapshot (not a DSS round trip): compares the OPF's own
# predicted bus voltages against an independent power flow. Three signal sources:
#   A = result_volts(result)                        — the OPF prediction
#   B = result_volts(solve_pf(projected))           — BMOPF's own determined re-solve
#   C = ods_solve_volts(to_dss(dispatch_as_loads))  — OpenDSS, via PowerIO export
# A≈B≈C ⇒ the OPF solution is feasible AND the export is faithful. See
# project_solution / dispatch_as_loads in BMOPFTools.

# BMOPF result terminals are a/b/c/n (from_dss-normalized); OpenDSS AllNodeNames
# uses .1/.2/.3/.4. Numeric terminals pass through (hand-built dicts use them).
const _RESULT_NODE_OF = Dict("a"=>"1","b"=>"2","c"=>"3","n"=>"4",
                             "1"=>"1","2"=>"2","3"=>"3","4"=>"4")

"""
    result_volts(result) -> Dict{String,ComplexF64}

Map an OPF/PF result dict to `"busid.node" => complex volts`, using the a/b/c/n →
1/2/3/4 terminal bridge and lowercasing bus ids to align with `ods_solve_volts`.
"""
function result_volts(result::AbstractDict)::Dict{String,ComplexF64}
    pairs = Pair{String,ComplexF64}[]
    for (bid, td) in get(result, "bus", Dict())
        td isa AbstractDict || continue
        for (t, vv) in td
            vv isa AbstractDict && haskey(vv, "vr") && haskey(vv, "vi") || continue
            node = get(_RESULT_NODE_OF, string(t), string(t))
            push!(pairs, lowercase(string(bid)) * "." * node => ComplexF64(vv["vr"], vv["vi"]))
        end
    end
    return collect_node_voltages(pairs)
end

"""
    network_nodes(net) -> Vector{String}

Every bus terminal the network declares, as the node names `result_volts`
gives them. This is what a result of the network must report: the set comes
from the fixture, not from the result under test.
"""
function network_nodes(net::AbstractDict)::Vector{String}
    nodes = String[]
    for (bid, bus) in get(net, "bus", Dict())
        bus isa AbstractDict || continue
        for t in get(bus, "terminal_names", String[])
            push!(nodes, lowercase(string(bid)) * "." * get(_RESULT_NODE_OF, string(t), string(t)))
        end
    end
    return sort!(nodes)
end

"""
    grounded_nodes(net) -> Vector{String}

The bus terminals the network declares bonded to earth without impedance
(`perfectly_grounded_terminals`), as node names. An exported OpenDSS deck
connects such a terminal to node 0 and reports no node for it.
"""
function grounded_nodes(net::AbstractDict)::Vector{String}
    nodes = String[]
    for (bid, bus) in get(net, "bus", Dict())
        bus isa AbstractDict || continue
        for t in get(bus, "perfectly_grounded_terminals", String[])
            push!(nodes, lowercase(string(bid)) * "." * get(_RESULT_NODE_OF, string(t), string(t)))
        end
    end
    return sort!(nodes)
end

"""
    compare_volts(V1, V2; atol=ORACLE_PF_ATOL_V, rtol=ORACLE_PF_RTOL,
                  node_map=nothing, earth=String[]) -> PFResult

Compare the node voltages `V2` with the reference `V1`, both
`"node" => complex volts`, through `compare_node_voltages`
(voltage_comparison.jl). Every node of `V1` must be observed in `V2`, under
its own name or under `node_map[node]`, whatever its voltage; only the earth
reference, node `0`, is excluded, by its name. A missing node, a node without
a target in the map, a target claimed by two reference nodes, and a value that
is not finite each fail the comparison. `earth` names the nodes of `V1` that
the fixture declares bonded to earth (see `grounded_nodes`); one that `V2`
does not report is excluded, and must itself be at zero volts. `extra` is the
disposition of nodes of `V2` that no node of `V1` is compared with (see
`compare_node_voltages`; `export_auxiliary_nodes` gives the usual one). `solved` is `true` (no solve is
performed here); `matched` requires at least one compared node and no defect.
The full outcome is in the `comparison` field.
"""
function compare_volts(V1::AbstractDict, V2::AbstractDict;
                       atol=ORACLE_PF_ATOL_V, rtol=ORACLE_PF_RTOL,
                       node_map=nothing, earth=String[], extra=nothing)::PFResult
    c = compare_node_voltages(V1, V2; atol, rtol, node_map, earth, extra)
    absent = sort!(vcat(c.missing_nodes, c.unmapped))
    PFResult(true, voltage_comparison_ok(c), false,
             isnan(c.worst_error) ? 0.0 : c.worst_error, c.compared, c.over,
             voltage_comparison_ok(c) ? "" : describe(c), absent, c)
end

_pf_skipped(note) = PFResult(false, false, true, NaN, 0, Tuple{String,Float64}[], note)
_pf_unsolved(note) = PFResult(false, false, false, NaN, 0, Tuple{String,Float64}[], note)
# A comparison that cannot be judged: a side lacks required terminals.
_pf_incomplete(note, nodes) =
    PFResult(true, false, false, NaN, 0, Tuple{String,Float64}[], note, sort!(collect(String, nodes)), nothing)
# A comparison deliberately not made, because its two sides are different
# circuits. Not a pass, and not a numerical failure either.
_pf_withheld(note) = PFResult(true, false, true, NaN, 0, Tuple{String,Float64}[], note)

"""
    export_warning_class(warning) -> Symbol

Classify a `to_dss` warning by whether it can change the circuit OpenDSS
solves. `:naming` (terminal labels written as node numbers), `:metadata`
(provenance with no DSS field), `:rating` (ratings, which a power flow does not
use) and `:exact_equivalent` (a construction the exporter declares exact) leave
the compared voltages unchanged. Anything else is `:physical`, including any
warning this function does not recognize: an unknown substitution is assumed
to matter until someone shows otherwise.
"""
function export_warning_class(warning::AbstractString)::Symbol
    startswith(warning, "EMIT.DSS.VALUE_SUBSTITUTED:") &&
        occursin("is not a dss node number", warning) && return :naming
    startswith(warning, "EMIT.DSS.EXTRAS_DROPPED:") &&
        occursin("provenance", warning) && return :metadata
    startswith(warning, "W.EXPORT.DSS_RATING_UNVERIFIED:") && return :rating
    (startswith(warning, "EMIT.DSS.SOURCE_EQUIVALENT:") ||
     startswith(warning, "EMIT.DSS.IMPEDANCE_EQUIVALENT:")) && return :exact_equivalent
    return :physical
end

"""
    oracle_cross_check(result, dss_path; atol=0.3, rtol=1e-3) -> PFResult

Solve `dss_path` in OpenDSS and compare its node voltages to the OPF prediction in
`result` (via `result_volts`). Non-convergence is a *failure* (a projected snapshot
should solve), not a skip. References `OpenDSSDirect` (must be in scope).
"""
function oracle_cross_check(result::AbstractDict, dss_path::String;
                            atol=0.3, rtol=1e-3)::PFResult
    local conv, V
    try
        conv, V = ods_solve_volts(dss_path)
    catch e
        return _pf_unsolved("OpenDSS failed to load/solve: $(sprint(showerror, e))")
    end
    conv || return _pf_unsolved("OpenDSS did not converge")
    compare_volts(result_volts(result), V; atol, rtol)
end

# Recover a native OpenDSS source's internal EMF from its own primitive and
# solved terminal currents. Callers supply every node identity explicitly.
# Supported domain: two-terminal sources whose return terminal is grounded.
function ods_source_emfs!(volts, source_emf_nodes)
    for (element, nodes) in source_emf_nodes
        OpenDSSDirect.Circuit.SetActiveElement(element)
        ce = OpenDSSDirect.CktElement
        lowercase(ce.Name()) == lowercase(element) ||
            throw(ArgumentError("missing explicitly mapped source $element"))
        n = ce.NumConductors()
        ce.NumTerminals() == 2 && length(nodes) == n ||
            throw(ArgumentError("source EMF mapping has incompatible terminal dimensions"))
        v = ce.Voltages(); current = ce.Currents()
        all(iszero, v[n+1:2n]) || throw(ArgumentError("source EMF oracle requires a grounded return"))
        y = reshape(ce.YPrim(), 2n, 2n)[1:n, 1:n]
        emf = v[1:n] - y \ current[1:n]
        for (node, value) in zip(nodes, emf)
            haskey(volts, node) && throw(ArgumentError("source EMF mapping collides with physical node $node"))
            volts[node] = value
        end
    end
    volts
end

"Three-way projection/feasibility report for one solved OPF case."
struct ProjectionReport
    case::String
    projected_ok::Bool                 # project_solution succeeded
    n_pinned::Int                      # generators + IBRs pinned
    ab::PFResult                       # A (result) vs B (solve_pf(projected))
    ac::PFResult                       # A (result) vs C (OpenDSS(export))
    bc::PFResult                       # B vs C
    export_warnings::Vector{String}    # to_dss fidelity-loss warnings
    projection_meta::Dict{String,Any}  # what was pinned / converted
    errors::Vector{String}
end

"""
    run_projection_case(case, net, result; optimizer, has_ods=false, workdir,
                        atol=0.5, rtol=2e-3) -> ProjectionReport

Run the full 3-way check for one solved OPF case: pin setpoints
(`project_solution`), re-solve as a determined power flow (`solve_pf` → B), export
the negative-load form (`dispatch_as_loads` → `to_dss`) and solve it in OpenDSS
(→ C). Each stage is isolated so one failure degrades into `errors`.

`optimizer` is the JuMP optimizer factory for the B re-solve (e.g.
`optimizer_with_attributes(Ipopt.Optimizer, "print_level"=>0)`). The OpenDSS leg
(C, and B-vs-C) runs only when `has_ods` is true. `source_emf_nodes` optionally
maps named native DSS sources to explicit internal observation-node IDs; their
EMFs are recovered from the independent primitive and solved currents.

A verdict has prerequisites, checked before any voltage is compared:

- the result to project, and the `solve_pf` re-solve, end with a status in
  `SOLVED_STATUSES`; otherwise the comparison is unsolved;
- every terminal the network declares has a voltage in the result and in the
  re-solve (`network_nodes`); otherwise the comparison is incomplete;
- no export warning changes the circuit OpenDSS solves
  (`export_warning_class`); otherwise the OpenDSS verdicts are withheld.
  `accepted_export_warnings` maps a substring of a warning to the reason it is
  accepted anyway.
"""
function run_projection_case(case::String, net::AbstractDict, result::AbstractDict;
                             optimizer, has_ods::Bool=false,
                             workdir::String=mktempdir(), atol=0.5, rtol=2e-3,
                             source_emf_nodes=Dict{String,Vector{String}}(),
                             accepted_export_warnings=Dict{String,String}())::ProjectionReport
    errors = String[]
    # A verdict needs a solved reference: an unsolved result is not an
    # operating point, however close its voltages happen to be.
    status_A = string(get(result, "termination_status", "missing"))
    if !(status_A in SOLVED_STATUSES)
        note = "the result to project ended with status $status_A"
        return ProjectionReport(case, false, 0, _pf_unsolved(note), _pf_unsolved(note),
            _pf_unsolved(note), String[], Dict{String,Any}(), [note])
    end
    local projected
    try
        projected = BMOPFTools.project_solution(Dict{String,Any}(net), Dict{String,Any}(result))
    catch e
        return ProjectionReport(case, false, 0, _pf_skipped("no projection"),
            _pf_skipped("no projection"), _pf_skipped("no projection"),
            String[], Dict{String,Any}(), ["project_solution: $(sprint(showerror, e))"])
    end
    pmeta = get(get(projected, "_meta", Dict()), "projection", Dict{String,Any}())
    n_pinned = length(get(pmeta, "generators", [])) + length(get(pmeta, "ibrs", []))

    # The result is the reference of the comparisons below, so it cannot also
    # decide what has to be observed: the network does. A result that omits a
    # terminal of the network gets no verdict.
    required = network_nodes(net)
    V_A = result_volts(result)
    unreported_A = setdiff(required, keys(V_A))
    isempty(unreported_A) ||
        push!(errors, "the result reports no voltage for: " * join(unreported_A, ", "))
    earth = grounded_nodes(net)
    incomplete_A = isempty(unreported_A) ? nothing :
        _pf_incomplete("the result reports no voltage for: " * join(unreported_A, ", "), unreported_A)

    # ── B: solve_pf on the pinned net ────────────────────────────────────────
    ab = _pf_skipped("solve_pf not run")
    V_B = nothing
    try
        resB = BMOPFTools.solve_pf(projected; optimizer=optimizer)
        status_B = string(get(resB, "termination_status", "missing"))
        if !(status_B in SOLVED_STATUSES)
            ab = _pf_unsolved("solve_pf ended with status $status_B")
            push!(errors, "solve_pf ended with status $status_B")
        else
            V_B = result_volts(resB)
            unreported_B = setdiff(network_nodes(projected), keys(V_B))
            if !isempty(unreported_B)
                ab = _pf_incomplete("the re-solve reports no voltage for: " *
                                    join(unreported_B, ", "), unreported_B)
                push!(errors, ab.note)
                V_B = nothing
            else
                # The same network on both sides: no node may lack a counterpart.
                ab = incomplete_A === nothing ?
                     compare_volts(V_A, V_B; atol, rtol, extra=String[]) : incomplete_A
            end
        end
    catch e
        push!(errors, "solve_pf: $(sprint(showerror, e))")
    end

    # ── Export the negative-load form ────────────────────────────────────────
    snapL = BMOPFTools.dispatch_as_loads(projected)
    dsspath = joinpath(workdir, "$(case).dss")
    export_warnings = String[]
    exported = false
    try
        export_warnings = BMOPFTools.to_dss(snapL, dsspath; allow_unverified_ratings=true)
        exported = true
    catch e
        push!(errors, "to_dss: $(sprint(showerror, e))")
    end
    # An export warning that changes the circuit OpenDSS solves withholds the
    # OpenDSS verdict, unless the caller accepts it by name with a reason.
    physical = filter(w -> export_warning_class(w) === :physical &&
                           !any(key -> occursin(key, w), keys(accepted_export_warnings)),
                      export_warnings)

    # ── C: OpenDSS on the exported deck ──────────────────────────────────────
    ac = _pf_skipped("OpenDSS gate off")
    bc = _pf_skipped("OpenDSS gate off")
    if has_ods && exported && !isempty(physical)
        note = "export changes the compared circuit: " * join(unique(physical), "; ")
        ac = _pf_withheld(note); bc = _pf_withheld(note)
    elseif has_ods && exported
        local conv, V_C
        ok = false
        try
            conv, V_C = ods_solve_volts(dsspath)
            conv && ods_source_emfs!(V_C, source_emf_nodes)
            ok = conv
            ok || (ac = _pf_unsolved("OpenDSS did not converge"))
        catch e
            ac = _pf_unsolved("OpenDSS failed to load/solve: $(sprint(showerror, e))")
        end
        if ok
            extra = vcat(export_auxiliary_nodes(V_C),
                         [node for nodes in values(source_emf_nodes) for node in nodes])
            ac = incomplete_A === nothing ? compare_volts(V_A, V_C; atol, rtol, earth, extra) : incomplete_A
            bc = V_B === nothing ? _pf_unsolved("no solved re-solve to compare") :
                 compare_volts(V_B, V_C; atol, rtol, earth, extra)
        else
            bc = _pf_unsolved(ac.note)
        end
    end

    ProjectionReport(case, true, n_pinned, ab, ac, bc, export_warnings, Dict{String,Any}(pmeta), errors)
end

# ── Per-case runner ─────────────────────────────────────────────────────────

"""
    diagnose_case(dss_path; tier=:A, has_ods=false, workdir,
                  rtol_num=1e-6, atol_v=0.3, rtol_v=1e-3) -> CaseReport

Run the full DSS → BMOPF → DSS pipeline for one case, collecting all three signal
sources. Each stage is isolated so one failure degrades gracefully into `errors`.
"""
function diagnose_case(dss_path::String; tier::Symbol=:A, has_ods::Bool=false,
                       workdir::String=mktempdir(),
                       rtol_num=1e-6, atol_v=0.3, rtol_v=1e-3)::CaseReport
    stem = _case_stem(dss_path)
    errors = String[]
    parse_warnings = String[]
    export_warnings = String[]
    diffs = Diff[]
    pf = PFResult(false, false, true, NaN, 0, Tuple{String,Float64}[], "not run")

    net1 = nothing
    regen_path = joinpath(workdir, "$stem.dss")
    try
        net1 = from_dss(dss_path)
        append!(parse_warnings, _meta_warnings(net1))
    catch e
        push!(errors, "from_dss(original): $(sprint(showerror, e))")
        return CaseReport(stem, dss_path, tier, parse_warnings, export_warnings, diffs, pf, errors)
    end

    try
        export_warnings = to_dss(net1, regen_path; allow_unverified_ratings=true)   # path form returns just warnings
    catch e
        push!(errors, "to_dss: $(sprint(showerror, e))")
        return CaseReport(stem, dss_path, tier, parse_warnings, export_warnings, diffs, pf, errors)
    end

    net2 = nothing
    try
        net2 = from_dss(regen_path)
        append!(parse_warnings, _meta_warnings(net2))
    catch e
        push!(errors, "from_dss(regenerated): $(sprint(showerror, e))")
    end

    if net2 !== nothing
        try
            diffs = semantic_diff(net1, net2; rtol=rtol_num)
        catch e
            push!(errors, "semantic_diff: $(sprint(showerror, e))")
        end
    end

    if has_ods
        # Tighten transformer cases to atol=0.1 V, mirroring powerflow_comparison_tests.
        atol = occursin(r"_(dy|yd)_", stem) ? 0.1 : atol_v
        try
            pf = pf_cross_check(dss_path, regen_path; atol, rtol=rtol_v,
                node_map=roundtrip_fixture_node_map(dss_path))
        catch e
            push!(errors, "pf_cross_check: $(sprint(showerror, e))")
            pf = PFResult(false, false, false, NaN, 0, Tuple{String,Float64}[],
                          "PF gate errored")
        end
    end

    CaseReport(stem, dss_path, tier, parse_warnings, export_warnings, diffs, pf, errors)
end

_meta_warnings(net) = collect(String, get(get(net, "_meta", Dict{String,Any}()),
                                          "powerio_warnings", String[]))

# Case id from a DSS path. Generic entry-point names (Master.dss, master_scaled)
# are disambiguated by the parent directory so real networks don't all collapse
# to "Master".
function _case_stem(dss_path::String)::String
    stem = first(splitext(basename(dss_path)))
    if lowercase(stem) in ("master", "master_scaled")
        return "$(basename(dirname(dss_path)))/$stem"
    end
    stem
end

# ── Corpus driver ───────────────────────────────────────────────────────────

"""
    run_corpus(paths; has_ods=false, workdir, verbose=true, kwargs...) -> Vector{CaseReport}

`paths` is a vector of `(abspath, tier)` tuples. Runs `diagnose_case` over each,
isolating per-case exceptions so one bad case never aborts the run.
"""
function run_corpus(paths; has_ods::Bool=false, workdir::String=mktempdir(),
                    verbose::Bool=true, kwargs...)::Vector{CaseReport}
    reports = CaseReport[]
    for (path, tier) in paths
        r = try
            diagnose_case(path; tier, has_ods, workdir, kwargs...)
        catch e
            stem = _case_stem(path)
            CaseReport(stem, path, tier, String[], String[], Diff[],
                       PFResult(false, false, true, NaN, 0, Tuple{String,Float64}[], "harness error"),
                       ["diagnose_case threw: $(sprint(showerror, e))"])
        end
        push!(reports, r)
        if verbose
            pfstr = r.pf.skipped ? "–" : (pf_ok(r.pf) ? "✓" : "✗")
            @info "roundtrip" case=r.case tier=r.tier diffs=length(r.semantic_diffs) pf=pfstr max_dV=round(r.pf.max_dV, digits=3) warns=(length(r.parse_warnings)+length(r.export_warnings)) errs=length(r.errors)
        end
    end
    reports
end

end # _ROUNDTRIP_HELPERS_LOADED guard
