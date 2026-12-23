# DER placement: deliberate, explainable addition of dispatchable generators.
#
# Unlike `augment_case` (which only gap-fills standards-grounded bounds and
# deliberately does NOT add generation), `add_generators` is an opt-in pass that
# *creates* dispatchable `generator` elements so the OPF problem becomes
# meaningful. Placement is driven by the semantic/topological knowledge the
# library already computes (voltage levels, connectivity degree/depth,
# transformer ratings, downstream load) — never random — and every generator is
# recorded in a `TransformationManifest` with a rule, confidence, and note.
#
# Reactive bounds are intentionally NOT written here: `add_generators` writes
# only p_min/p_max/cost, and `augment_case`'s generation pass fills q_min/q_max
# from p_max (EN 50549-1), keeping that logic in one place. The intended order is
#   fix_case → add_generators → augment_case → solve_opf

"""
    GeneratorRecipe

Declarative configuration for [`add_generators`](@ref). Every field is a
deliberate, explainable knob — no randomness.

Placement strategy
------------------
- `strategy` — `:load_following` (one DER per load bus), `:hosting_capacity`
  (one DER per load bus, sized by default to a fraction of the feeding
  transformer rating), or `:topology_targeted` (DERs at feeder leaves / near
  the source).
- `topology_mode` — `:leaves` or `:near_source` (only for `:topology_targeted`).
- `bus_ids` — explicit candidate buses; filters still apply and rejected explicit
  selections raise an error. `nothing` uses the strategy.
- `phase_by_bus` — bus-to-phase labels for explicit single-phase placement; the
  bus must declare that phase and a neutral. Other buses retain inferred phasing.
- `capacity_budget` — optional total W of active capacity across the new devices.
  Existing sizing supplies relative weights; zero places no devices.

Filters (composable over any strategy)
-------------------------------------
- `voltage_levels` — restrict placement to these voltage-level families
  (`:LV`, `:MV`, `:HV`, `:EHV`); `nothing` = all levels.
- `min_local_load_va` — skip buses whose aggregated local load is below this.
- `skip_source_buses` — never place at a voltage-source bus.

Sizing
------
- `size_basis` — `:fraction_of_local_load`, `:fraction_of_downstream_load`,
  `:fraction_of_transformer_rating`, or `:fixed_tiers`. The default `nothing`
  resolves per strategy: `:fraction_of_transformer_rating` for
  `:hosting_capacity`, `:fraction_of_local_load` otherwise.
  The transformer is the nearest rated one that has the bus on its downstream
  side, which is read from the network and not from `bus_from`/`bus_to`. A
  transformer with a parallel path, or whose sides reach a voltage source at no
  bus or at more than one bus, is not used; with no usable transformer the basis is the
  local load. Generators and IBRs never count as sources here, so units already
  placed do not change the basis. The manifest note says which applied.
- `der_p_fraction` — fraction applied for the `:fraction_of_*` bases.
- `fixed_tier_w` — voltage-level-family → fixed DER size (W) for `:fixed_tiers`.
- `p_min_fraction` — `p_min = p_min_fraction × p_max` (0 = curtailable).

Cost (declares the dispatch incentive)
----------------------------------------
- `cost_basis` — `:cheaper_than_slack`, `:uniform`, or `:tiered_by_level`.
- `slack_cost`, `der_cost_factor` — `cost = der_cost_factor × slack_cost`.
- `der_cost_uniform` — used when `cost_basis = :uniform`.
- `der_cost_tiers` — voltage-level-family → cost for `:tiered_by_level`.

Identity / safety
-----------------
- `configuration` — generator configuration; `nothing` inherits from the load.
- `id_prefix` — new generator ids are `\$(id_prefix)\$(bus)`.
- `overwrite_existing` — if `false`, buses that already host a generator are
  skipped (no duplicate / replacement).
- `apply_placement` — master enable; `false` makes `add_generators` a no-op copy.
"""
Base.@kwdef struct GeneratorRecipe
    strategy          :: Symbol = :load_following
    topology_mode     :: Symbol = :leaves
    # filters
    voltage_levels    :: Union{Vector{Symbol},Nothing} = [:LV]
    min_local_load_va :: Float64 = 0.0
    skip_source_buses :: Bool    = true
    # optional explicit selection; budget is W for generators, VA for IBRs
    bus_ids           :: Union{Vector{String},Nothing} = nothing
    phase_by_bus      :: Dict{String,String} = Dict{String,String}()
    capacity_budget   :: Union{Float64,Nothing} = nothing
    # sizing
    size_basis        :: Union{Symbol,Nothing} = nothing
    der_p_fraction    :: Float64 = 0.8
    fixed_tier_w      :: Dict{Symbol,Float64} = Dict(:LV => 30_000.0, :MV => 1_000_000.0)
    p_min_fraction    :: Float64 = 0.0
    # cost
    cost_basis        :: Symbol  = :cheaper_than_slack
    slack_cost        :: Float64 = 1.0
    der_cost_factor   :: Float64 = 0.5
    der_cost_uniform  :: Float64 = 0.5
    der_cost_tiers    :: Dict{Symbol,Float64} = Dict(:LV => 0.0, :MV => 0.8)
    # identity / safety
    configuration     :: Union{String,Nothing} = nothing
    id_prefix         :: String = "der_"
    overwrite_existing:: Bool   = false
    apply_placement   :: Bool   = true
end

"""
    default_generator_recipe() -> GeneratorRecipe

The default DER placement recipe: load-following at LV buses, sized to 80 % of
local load, priced at half the slack cost.
"""
default_generator_recipe() = GeneratorRecipe()

# A resolved placement candidate (always tied to a load bus).
struct _Placement
    bus           :: String
    terminal_map  :: Vector{String}
    configuration :: String
    p_nom         :: Vector{Float64}   # per-phase local load shape
    basis_total_w :: Float64           # raw quantity for the chosen size_basis
    level         :: Symbol
    rule_tag      :: String            # strategy name, for the manifest rule
    note_basis    :: String            # human-readable driver of the sizing
end

# ── Public entry point ───────────────────────────────────────────────────────

"""
    add_generators(net; recipe=default_generator_recipe(), analysis=nothing,
                   config=_DEFAULT_CONFIG)
        -> (net′::Dict{String,Any}, manifest::TransformationManifest)

Place dispatchable DERs into `net` using an explainable, semantics-driven
recipe. `net` is never mutated; `net′` is an independent deep copy.

Writes only `bus`, `terminal_map`, `configuration`, `p_min`, `p_max`, `cost` on
each new generator — reactive bounds are intentionally left to
[`augment_case`](@ref). Every generator field written is recorded in the returned
[`TransformationManifest`](@ref).

`analysis` may be the [`SummaryReport`](@ref) returned by [`analyze`](@ref) on
this `net`, its `results`, or a dict carrying `"voltage_levels"` and/or
`"connectivity"`; a missing entry is computed internally, and an `analysis`
holding neither is an `ArgumentError`. If `nothing`, both are computed
internally.

`config` is a threshold configuration (see [`load_config`](@ref)). Its
`augment.placement.oversupply_ratio` (default 1.5) sets when the manifest
carries `W.DER.OVERSUPPLY`: the placed Σ `p_max` exceeds that multiple of the
total load active power. It changes the warning only, not the sizing.

# Example
```julia
net1, _    = fix_case(net)
net2, dmf  = add_generators(net1; recipe=GeneratorRecipe(strategy=:load_following))
net3, _    = augment_case(net2)   # fills q_min/q_max on the new DERs
result     = solve_opf(net3)
```
"""
function add_generators(net::Dict{String,Any};
                        recipe::GeneratorRecipe = default_generator_recipe(),
                        analysis = nothing,
                        config::AbstractDict = _DEFAULT_CONFIG)::Tuple{Dict{String,Any}, TransformationManifest}

    _check_config(config)
    oversupply_ratio = Float64(_placement_cfg(config)["oversupply_ratio"])
    analysis = _normalize_analysis(analysis, ("voltage_levels", "connectivity"),
                                   "add_generators")
    net′    = deepcopy(net)
    _materialize_roles_if_valid!(net′)
    entries = TransformEntry[]

    fb = Finding[]; benchmark_readiness_check(net,  fb)
    fa = Finding[]

    der_findings = Finding[]
    if recipe.apply_placement
        _apply_der_placement!(net′, entries, der_findings, recipe, analysis;
                              oversupply_ratio)
    end

    benchmark_readiness_check(net′, fa)
    append!(fa, der_findings)   # DER placement advisories (I.DER.* / W.DER.*)

    manifest = TransformationManifest(string(Dates.now()), recipe, entries, fb, fa)
    (net′, manifest)
end

# ── Core placement ───────────────────────────────────────────────────────────

function _apply_der_placement!(net′::Dict{String,Any},
                               entries::Vector{TransformEntry},
                               der_findings::Vector{Finding},
                               recipe::GeneratorRecipe,
                               analysis;
                               oversupply_ratio::Float64 =
                                   Float64(_placement_cfg()["oversupply_ratio"]))
    vl   = _resolve_voltage_levels(net′, analysis)
    conn = _resolve_connectivity(net′, analysis)
    bus_v = get(vl, "bus_voltage_map", Dict{String,Float64}())

    loads = _collect_load_aggregates(net′)
    xfmr  = _xfmr_downstream(net′, loads)

    # 1. strategy-specific candidate bus set
    candidate_buses = _strategy_buses(recipe, conn, loads)

    _validate_placement_selection(net′, loads, recipe)
    recipe.bus_ids !== nothing && (candidate_buses = copy(recipe.bus_ids))

    # 2. shared filters
    src_buses     = _source_buses(net′)
    dangling      = Set(get(conn, "dangling_buses", String[]))
    occupied      = _occupied_buses(net′, "generator")
    selected = String[]
    for bus in candidate_buses
        haskey(loads, bus)                       || continue          # only at load buses
        bus in dangling                          && continue
        recipe.skip_source_buses && bus in src_buses && continue
        lvl = _voltage_family(get(bus_v, bus, NaN))
        if recipe.voltage_levels !== nothing
            (lvl === nothing || !(lvl in recipe.voltage_levels)) && continue
        end
        agg = loads[bus]
        # min_local_load_va is a VA threshold — compare against apparent power
        # |S| = √(ΣP² + ΣQ²), not active power alone.
        hypot(sum(agg.p_nom), sum(agg.q_nom)) < recipe.min_local_load_va && continue
        # overwrite guard
        if !recipe.overwrite_existing && bus in occupied
            continue
        end
        push!(selected, bus)
    end
    sort!(unique!(selected))
    if recipe.bus_ids !== nothing && Set(selected) != Set(recipe.bus_ids)
        throw(ArgumentError("explicit bus_ids did not pass placement filters; check level, source, load and existing devices"))
    end
    all(b -> b in selected, keys(recipe.phase_by_bus)) ||
        throw(ArgumentError("phase_by_bus contains an unselected bus"))
    for bus in selected
        loads[bus] = _placement_phasing(net′, bus, loads[bus], recipe)
    end

    sizes = Dict(bus => _size_der(recipe, loads[bus].p_nom,
        first(_basis_total(recipe, bus, loads[bus], xfmr)),
        something(_voltage_family(get(bus_v, bus, NaN)), :LV)) for bus in selected)
    _apply_capacity_budget!(sizes, recipe.capacity_budget)

    # 3. build, size, cost, and write each generator
    gens = get!(net′, "generator", Dict{String,Any}())
    n_placed = 0
    total_p  = 0.0
    for bus in selected
        agg = loads[bus]
        lvl = something(_voltage_family(get(bus_v, bus, NaN)), :LV)
        basis, note_basis = _basis_total(recipe, bus, agg, xfmr)
        p_max = sizes[bus]
        all(iszero, p_max) && continue
        p_min = recipe.p_min_fraction .* p_max
        cost  = _cost_der(recipe, length(p_max), lvl)
        config = haskey(recipe.phase_by_bus, bus) ? "SINGLE_PHASE" :
            recipe.configuration === nothing ? agg.configuration : recipe.configuration

        gid = string(recipe.id_prefix, bus)
        rule = string("DER_PLACEMENT/", recipe.strategy)
        haskey(gens, gid) && !recipe.overwrite_existing &&
            throw(ArgumentError("generator ID '$gid' already exists"))
        gens[gid] = Dict{String,Any}(
            "bus" => bus, "terminal_map" => copy(agg.terminal_map),
            "configuration" => config,
            "p_min" => p_min, "p_max" => p_max, "cost" => cost)

        note = "DER at bus '$bus' (level $lvl); $note_basis; phasing from load or explicit phase_by_bus; capacity_budget=$(recipe.capacity_budget)"
        push!(entries, TransformEntry(:generator, gid, "bus", nothing, bus, rule, :synthetic, note))
        push!(entries, TransformEntry(:generator, gid, "terminal_map", nothing,
            agg.terminal_map, rule, :synthetic, "load terminals or explicit phase_by_bus at '$bus'"))
        push!(entries, TransformEntry(:generator, gid, "configuration", nothing,
            config, rule, :synthetic, "load terminals or explicit phase_by_bus at '$bus'"))
        push!(entries, TransformEntry(:generator, gid, "p_min", nothing, p_min, rule, :synthetic,
            "p_min = $(recipe.p_min_fraction) × p_max (curtailable)"))
        push!(entries, TransformEntry(:generator, gid, "p_max", nothing, p_max, rule, :synthetic, note))
        push!(entries, TransformEntry(:generator, gid, "cost", nothing, cost,
            string("DER_PLACEMENT/cost_", recipe.cost_basis), :synthetic,
            "cost basis $(recipe.cost_basis) → $(cost[1]) \$/kWh per phase (linear dispatch cost)"))

        n_placed += 1
        total_p  += sum(p_max)
    end

    _emit_der_findings!(der_findings, net′, recipe, n_placed, total_p; oversupply_ratio)
    return n_placed
end

# ── Strategy candidate builders ──────────────────────────────────────────────

function _strategy_buses(recipe::GeneratorRecipe, conn, loads)
    if recipe.strategy == :load_following
        return collect(keys(loads))
    elseif recipe.strategy == :hosting_capacity
        # all load buses downstream of a transformer
        return collect(keys(loads))
    elseif recipe.strategy == :topology_targeted
        if recipe.topology_mode == :leaves
            return collect(get(conn, "degree_1_buses", String[]))
        else # :near_source — load buses on the source→leaf longest path
            path = collect(get(conn, "longest_path_buses", String[]))
            half = max(1, cld(length(path), 2))
            return path[1:min(half, length(path))]
        end
    else
        error("unknown GeneratorRecipe.strategy = $(recipe.strategy)")
    end
end

# ── Sizing ───────────────────────────────────────────────────────────────────

# A `size_basis` of `nothing` resolves per strategy, for GeneratorRecipe and
# IBRRecipe alike: `:hosting_capacity` sizes from the feeding transformer
# rating, every other strategy from the local load.
_default_size_basis(strategy::Symbol) =
    strategy == :hosting_capacity ? :fraction_of_transformer_rating : :fraction_of_local_load
_size_basis(recipe) = something(recipe.size_basis, _default_size_basis(recipe.strategy))

# Resolve the raw quantity for the chosen size_basis at a bus, plus a note.
function _basis_total(recipe::GeneratorRecipe, bus::String, agg, xfmr)
    local_total = sum(agg.p_nom)
    if _size_basis(recipe) == :fraction_of_local_load
        return local_total, "p_max = $(recipe.der_p_fraction) × local load $(round(local_total)) VA"
    elseif _size_basis(recipe) == :fixed_tiers
        return local_total, "p_max from fixed voltage-level tier"
    elseif _size_basis(recipe) == :fraction_of_transformer_rating
        info = get(xfmr.bus_info, bus, nothing)
        info === nothing && return local_total, "p_max = $(recipe.der_p_fraction) × local load (no feeding transformer found)$(_passed_over_note(xfmr, bus))"
        share = info.down_total > 0 ? local_total / info.down_total : 1.0
        basis = info.s_rating * share
        return basis, "p_max = $(recipe.der_p_fraction) × transformer '$(info.xfmr_id)' rating $(round(info.s_rating)) VA × load share $(round(share, digits=3))$(_passed_over_note(xfmr, bus))"
    elseif _size_basis(recipe) == :fraction_of_downstream_load
        info = get(xfmr.bus_info, bus, nothing)
        info === nothing && return local_total, "p_max = $(recipe.der_p_fraction) × local load (no downstream context)$(_passed_over_note(xfmr, bus))"
        # Size from the load DOWNSTREAM of the feeding transformer, not the local
        # bus load (which was returned before, making this identical to
        # :fraction_of_local_load).
        return info.down_total, "p_max = $(recipe.der_p_fraction) × downstream load $(round(info.down_total)) VA$(_passed_over_note(xfmr, bus))"
    else
        error("unknown GeneratorRecipe.size_basis = $(_size_basis(recipe))")
    end
end

# Distribute the sized active power across phases, mirroring the local load shape.
function _size_der(recipe::GeneratorRecipe, p_nom::Vector{Float64},
                   basis_total::Float64, level::Symbol)::Vector{Float64}
    n = length(p_nom)
    n == 0 && return Float64[]
    total = _size_basis(recipe) == :fixed_tiers ?
        get(recipe.fixed_tier_w, level, 0.0) :
        recipe.der_p_fraction * basis_total
    # Distribute by per-phase load MAGNITUDE and keep the result non-negative:
    # a phase with negative p_nom (embedded generation) or a negative basis must
    # not produce a negative p_max (an inverted/unphysical bound).
    w  = abs.(p_nom)
    sw = sum(w)
    weights = sw > 0 ? w ./ sw : fill(1.0 / n, n)
    abs(total) .* weights
end

# ── Cost ─────────────────────────────────────────────────────────────────────

# The OPF objective reads `cost` as a per-phase vector of linear coefficients
# ($/kWh per phase). We emit one identical coefficient per phase so dispatch is
# priced linearly across all phases.
function _cost_der(recipe::GeneratorRecipe, n_phases::Int, level::Symbol)::Vector{Float64}
    c = if recipe.cost_basis == :cheaper_than_slack
        recipe.der_cost_factor * recipe.slack_cost
    elseif recipe.cost_basis == :uniform
        recipe.der_cost_uniform
    elseif recipe.cost_basis == :tiered_by_level
        get(recipe.der_cost_tiers, level, recipe.der_cost_factor * recipe.slack_cost)
    else
        error("unknown GeneratorRecipe.cost_basis = $(recipe.cost_basis)")
    end
    fill(Float64(c), n_phases)
end

# ── Findings ─────────────────────────────────────────────────────────────────

function _emit_der_findings!(der_findings::Vector{Finding}, net′, recipe, n_placed, total_p;
                             oversupply_ratio::Float64)
    if n_placed == 0
        push!(der_findings, Finding(WARNING, "W.DER.NO_CANDIDATES", :augmentation,
            :network, nothing,
            "DER placement strategy '$(recipe.strategy)' produced no placements " *
            "(no candidate load buses passed the filters).",
            Dict{String,Any}("strategy" => string(recipe.strategy))))
        return
    end
    total_load = _total_load_w(net′)
    ratio = total_load > 0 ? total_p / total_load : Inf
    push!(der_findings, Finding(INFO, "I.DER.PLACED", :augmentation, :generator, nothing,
        "Placed $n_placed DER(s) (strategy=$(recipe.strategy), total p_max=" *
        "$(round(total_p)) W); generation/load ≈ $(round(ratio*100, digits=1))%.",
        Dict{String,Any}("n_placed" => n_placed, "total_p_max_w" => total_p,
                         "generation_load_ratio" => ratio,
                         "strategy" => string(recipe.strategy))))
    if ratio > oversupply_ratio
        push!(der_findings, Finding(WARNING, "W.DER.OVERSUPPLY", :augmentation,
            :generator, nothing,
            "Generation/load ratio $(round(ratio*100, digits=1))% exceeds " *
            "$(round(oversupply_ratio*100, digits=1))% (augment.placement.oversupply_ratio) — " *
            "the OPF may be trivially over-supplied; consider lowering der_p_fraction.",
            Dict{String,Any}("generation_load_ratio" => ratio,
                             "threshold" => oversupply_ratio)))
    end
end

# ── Helpers ──────────────────────────────────────────────────────────────────

# Voltage-level family from a nominal voltage (V), the band of _voltage_band.
function _voltage_family(v_volts)::Union{Symbol,Nothing}
    (v_volts isa Real && isfinite(v_volts)) || return nothing
    Symbol(_voltage_band(v_volts))
end

function _resolve_connectivity(net, analysis)
    if analysis isa Dict
        for k in ("connectivity", "connectivity_analysis")
            haskey(analysis, k) && return analysis[k]
        end
    end
    connectivity_analysis(net, Finding[])
end

function _source_buses(net)::Set{String}
    Set(string(get(vs, "bus", ""))
        for (_, vs) in get(net, "voltage_source", Dict()) if vs isa Dict)
end

# Buses that already carry a device of `kind` ("generator" or "ibr").
function _occupied_buses(net, kind::String)::Set{String}
    Set{String}(string(get(d, "bus", ""))
        for d in values(get(net, kind, Dict())) if d isa Dict)
end

function _total_load_w(net)::Float64
    s = 0.0
    for (_, l) in get(net, "load", Dict())
        l isa Dict || continue
        s += sum(Float64.(get(l, "p_nom", Float64[])))
    end
    s
end

# Aggregate loads per bus: terminal_map/configuration from the first load,
# p_nom summed elementwise over loads with matching phase count.
function _collect_load_aggregates(net)::Dict{String,NamedTuple}
    out = Dict{String,NamedTuple}()
    # Iterate loads in a deterministic (sorted-id) order so the phasing and
    # configuration a multi-load bus inherits from its "first" load is stable
    # rather than dependent on Dict iteration order.
    loaddict = get(net, "load", Dict())
    for lid in sort!(collect(keys(loaddict)))
        l = loaddict[lid]
        l isa Dict || continue
        bus = string(get(l, "bus", ""))
        isempty(bus) && continue
        tm  = string.(get(l, "terminal_map", String[]))
        cfg = string(get(l, "configuration", "WYE"))
        pn  = Float64.(get(l, "p_nom", Float64[]))
        isempty(pn) && continue
        qn  = Float64.(get(l, "q_nom", Float64[]))
        length(qn) == length(pn) || (qn = zeros(length(pn)))
        if haskey(out, bus)
            prev = out[bus]
            if length(prev.p_nom) == length(pn)
                out[bus] = (terminal_map = prev.terminal_map,
                            configuration = prev.configuration,
                            p_nom = prev.p_nom .+ pn,
                            q_nom = prev.q_nom .+ qn)
            end
        else
            out[bus] = (terminal_map = tm, configuration = cfg, p_nom = pn, q_nom = qn)
        end
    end
    out
end

# Map each load bus to its feeding transformer: the nearest rated transformer
# that has the bus on its downstream side. That side is read from the network
# (`_transformer_downstream`), not from `bus_from`/`bus_to` or winding order.
#
# `bus_info[bus]` gives the transformer's ID, its rating and the active load of
# its whole downstream side, summed over the bus aggregates in `loads`. A rated transformer without a downstream side is
# never a basis. `passed_over[bus]` names, with the reason for each, those that
# have the same feeding transformer as the bus, or that are in the same
# connected component when there is no feeding transformer.
#
# Only voltage sources orient a transformer here. The overload screen lets
# generators and IBRs stand in for a missing one; placement adds such units, so
# with that rule each call would change the basis of the next.
#
# One depth-first index serves every transformer. Downstream parts are subtrees
# of it, either nested or disjoint, so the nearest transformer is the last one
# met on the way down and one sweep in visiting order assigns every bus.
function _xfmr_downstream(net, loads)
    ix = _transformer_downstream_index(net; stand_in_sources=false)
    n = length(ix.pre)
    units = @NamedTuple{id::String, s_rating::Float64, parts::Vector{Int}}[]
    unit_at = zeros(Int, n)                       # top node of a part => unit
    indeterminate = Tuple{Int,String,String}[]    # (node, id, reason)
    xfmr = get(net, "transformer", Dict())
    for (subtype, id) in sort!(collect(keys(ix.units)))
        s_rating = Float64(get(xfmr[subtype][id], "s_rating", 0.0))
        s_rating > 0 || continue
        node, sides = ix.units[(subtype, id)]
        down = _transformer_downstream(ix, subtype, id)
        if length(sides) < 2
            push!(indeterminate, (node, id, "missing_bus"))
        elseif down.reason === nothing
            push!(units, (; id, s_rating, down.parts))
            unit_at[down.parts] .= length(units)
        else
            push!(indeterminate, (node, id, down.reason))
        end
    end

    feeding = zeros(Int, n)
    for v in ix.order
        feeding[v] = unit_at[v] != 0 ? unit_at[v] :
                     ix.parent[v] == 0 ? 0 : feeding[ix.parent[v]]
    end
    load_w = zeros(n)
    for (b, agg) in loads
        haskey(ix.node_of, b) && (load_w[ix.node_of[b]] = sum(agg.p_nom))
    end
    for v in Iterators.reverse(ix.order)
        ix.parent[v] == 0 || (load_w[ix.parent[v]] += load_w[v])
    end

    # What feeds a node; without a feeding transformer, its component.
    region(v) = (feeding[v], feeding[v] == 0 ? ix.root[v] : 0)
    skipped = Dict{Tuple{Int,Int},Vector{Tuple{String,String}}}()
    for (v, id, reason) in indeterminate
        push!(get!(() -> Tuple{String,String}[], skipped, region(v)), (id, reason))
    end
    text = Dict(r => _passed_over_text(list) for (r, list) in skipped)

    bus_info = Dict{String,@NamedTuple{xfmr_id::String, s_rating::Float64, down_total::Float64}}()
    passed_over = Dict{String,String}()
    for b in keys(loads)
        v = get(ix.node_of, b, 0)
        v == 0 && continue
        haskey(text, region(v)) && (passed_over[b] = text[region(v)])
        feeding[v] == 0 && continue
        u = units[feeding[v]]
        bus_info[b] = (xfmr_id = u.id, s_rating = u.s_rating,
                       down_total = sum(load_w[c] for c in u.parts))
    end
    (; bus_info, passed_over)
end

# Manifest text for rated transformers that could not be a sizing basis.
function _passed_over_text(list; shown=3)
    named = join(("'$id' ($reason)" for (id, reason) in first(list, shown)), ", ")
    more = length(list) > shown ? " and $(length(list) - shown) more" : ""
    "; no downstream side, so not used as basis: $named$more"
end

_passed_over_note(xfmr, bus) = get(xfmr.passed_over, bus, "")

# Shared by generator and IBR recipes. Explicit requests fail rather than
# silently substituting another location or an unsupported connection.
function _validate_placement_selection(net, loads, recipe)
    if recipe.bus_ids !== nothing
        length(unique(recipe.bus_ids)) == length(recipe.bus_ids) ||
            throw(ArgumentError("duplicate bus_ids"))
        all(b -> haskey(loads, b), recipe.bus_ids) ||
            throw(ArgumentError("bus_ids must identify load buses"))
    end
    budget = recipe.capacity_budget
    budget === nothing || (isfinite(budget) && budget >= 0) ||
        throw(ArgumentError("capacity_budget must be finite and nonnegative"))
end

function _placement_phasing(net, bus, agg, recipe)
    haskey(recipe.phase_by_bus, bus) || return agg
    phase = recipe.phase_by_bus[bus]
    b = net["bus"][bus]
    nt = _neutral_terminal(b)
    nt !== nothing && phase != nt && phase in get(b, "terminal_names", []) ||
        throw(ArgumentError("phase override at '$bus' requires a declared phase and explicit neutral"))
    if recipe isa GeneratorRecipe
        recipe.configuration in (nothing, "SINGLE_PHASE") ||
            throw(ArgumentError("phase override requires SINGLE_PHASE generator configuration"))
    else
        recipe.inverter_topology in (:infer, :SINGLE_PHASE, :single_phase) ||
            throw(ArgumentError("phase override requires SINGLE_PHASE inverter topology"))
    end
    (terminal_map=[phase, nt], configuration="SINGLE_PHASE",
     p_nom=[sum(abs, agg.p_nom)], q_nom=[sum(agg.q_nom)])
end

function _apply_capacity_budget!(sizes, budget)
    budget === nothing && return
    all(v -> all(x -> isfinite(x) && x >= 0, v), values(sizes)) ||
        throw(ArgumentError("capacity_budget requires finite nonnegative sizing weights"))
    total = sum(sum(v) for v in values(sizes); init=0.0)
    isfinite(total) || throw(ArgumentError("placement sizing weights overflowed"))
    total > 0 || (budget == 0 ? (return) : throw(ArgumentError(
        "positive capacity_budget requires eligible candidates with positive sizing weights")))
    total == 0 && return
    for v in values(sizes); v .= (v ./ total) .* budget; end
end
