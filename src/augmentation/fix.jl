"""
    FixRecipe

Parameters controlling which repair passes `fix_case` runs and their
thresholds.  Defaults perform structural preparation, which can remove disconnected assets.
Finite-impedance idealization and grounding changes are opt-in approximations.
Review the returned manifest against the intended study domain.
"""
Base.@kwdef struct FixRecipe
    # ── Pass enable flags (in execution order) ───────────────────────────────
    apply_largest_component       :: Bool    = true
    apply_simplify_network        :: Bool    = true
    apply_remove_zero_loads       :: Bool    = true
    apply_low_impedance_to_switch :: Bool    = false
    apply_source_bus_bounds       :: Bool    = true
    apply_adjacent_current_bounds :: Bool    = false  # opt-in: topology inference
    apply_perfect_grounding       :: Bool    = false  # opt-in: changes OPF physics
    apply_remove_earthed_ideal_conductors :: Bool = true  # exact; needed for a solvable model
    apply_shunt_to_capacitor      :: Bool    = false  # opt-in: re-represent capacitive shunts
    apply_snap_transformer_impedance :: Bool = false  # opt-in: tiny placeholder leakage → 0
    apply_generator_s_max         :: Bool    = false  # opt-in: infer generator s_max (#560)
    apply_fix_unloaded_taps       :: Bool    = false  # opt-in: hold free taps that feed nothing (#973)

    # What the adjacent-current-bound pass does with an inferred bound:
    # :enforce writes it as the element's i_max; :scale_only records it as a
    # current-scale hint (meta.provenance.current_scale_hints) and adds no limit.
    adjacent_current_bound_mode   :: Symbol  = :enforce

    # ── Thresholds ────────────────────────────────────────────────────────────
    # Absolute total series impedance (Ω) below which a line is replaced by a
    # closed switch.  Applied per conductor: norm of diagonal Z × length.
    # Defaults to the packaged `domain_rules.z_line_min_ohm`, the threshold of
    # W.DOM.LINE_LOW_IMPEDANCE, so the value is written once (config/default.toml).
    low_impedance_threshold_ohm     :: Float64 =
        Float64(_PACKAGED_DEFAULTS["domain_rules"]["z_line_min_ohm"])

    # Grounding resistance (Ω) below which a shunt is promoted to a
    # perfectly_grounded_terminal.  Only used when apply_perfect_grounding=true.
    perfect_grounding_threshold_ohm :: Float64 = 0.1

    # Per-unit total series impedance (on the from-side rating base) below which a
    # transformer's non-zero leakage is treated as a placeholder for zero and
    # snapped to exactly 0.  Only used when apply_snap_transformer_impedance=true.
    # Defaults to the packaged `domain_rules.xfmr_z_min_pu`, the threshold of
    # W.DOM.XFMR_LOW_IMPEDANCE, so the value is written once (config/default.toml).
    snap_transformer_z_min_pu       :: Float64 =
        Float64(_PACKAGED_DEFAULTS["domain_rules"]["xfmr_z_min_pu"])
end

# ── Public entry point ───────────────────────────────────────────────────────

"""
    fix_case(net; recipe=FixRecipe()) -> (net′, TransformationManifest)

Apply structural repairs to a BMOPF network dict, returning an independent
deep copy together with a [`TransformationManifest`](@ref) recording every
change.

`net` is never mutated.  Passes run in order; each is independently
controlled by the corresponding `apply_*` flag in `recipe`.

# Passes (in order)

1. **Largest connected component** — drop buses, lines, loads, generators,
   and shunts that belong to components unreachable from any voltage source.
2. **Simplify network** — merge consecutive same-linecode series lines and
   remove dangling stub lines (wraps [`simplify_network`](@ref)).
3. **Remove zero loads** — delete loads with `p_nom = q_nom = 0` on all phases.
4. **Low-impedance lines → switches** *(opt-in, default off)* — replace lines whose total per-conductor
   series impedance is below `recipe.low_impedance_threshold_ohm` with closed
   switches.
5. **Source bus bounds** — remove only satisfied magnitude bounds whose
   terminal voltages are explicitly fixed. Inconsistent or unassessed bounds
   are retained; sequence and angle bounds are not simplified.
6. **Adjacent current bounds** *(opt-in, default off)* — for each line or
   switch lacking `i_max`, infer an upper bound from directly adjacent
   elements (lines, switches, transformers) at either endpoint bus.
7. **Perfect grounding** *(opt-in, default off)* — promote grounding shunts
   whose equivalent resistance is below `recipe.perfect_grounding_threshold_ohm`
   to `perfectly_grounded_terminals` entries and remove the shunt.
8. **Remove earthed ideal conductors** — drop every ideal conductor (a closed
   switch conductor, or a line conductor with zero self and mutual impedance)
   whose two ends are both perfectly grounded. Such a conductor closes a loop
   through the earth: nothing determines the current it carries, and the OPF
   rejects the case (`E.INT.IDEAL_LOOP`). Both ends are at zero volts and can
   sink any current, so removing it changes no other quantity; the pass is
   exact, not an approximation. The pass also drops an ideal conductor that
   only repeats the built-in bond of a regulator, such as the neutral pole of a
   closed four-wire switch from the regulator to a bus with a grounded neutral,
   and its entry names the regulators. It does so where the conductor can carry
   no current whatever its impedance, and leaves the case unchanged where a
   load, winding or line within the loop makes the division matter. The removal
   must hold in every switch state. The pass therefore leaves the conductor where
   opening or closing another switch would change the judgment, and the Finding
   names those switches (`deciding_switches`). To repair such a case, leave the
   conductor out yourself for the switch states you study. The removal assumes the
   present earths: to change them, edit the case
   as it was before this pass and run `fix_case` again. A current or power
   limit of a removed conductor is recorded in the entry. The pass runs after
   passes 4 and 7 because those two together create the pattern (a
   low-impedance four-wire line becomes a switch, and its neutral ends become
   perfect grounds). An element left with
   no conductor is removed.
9. **Capacitive shunts → capacitors** *(opt-in, default off)*.
10. **Snap placeholder transformer leakage** *(opt-in, default off)*.
11. **Generator apparent-power rating** *(opt-in, default off)* — for every
   generator with a phase that has no explicit reactive-power bound (no
   `s_max` and a missing `q_min`, `q_max` or both), set `s_max[k] = hypot(max(|p_min[k]|,
   |p_max[k]|), max(|q_min[k]|, |q_max[k]|))` over the declared entries, so
   the circle contains the finite points used to size it but can remove
   feasible dispatches on the open Q side, or make a case infeasible. This is a study
   assumption, not a repair. Declared bounds are never overwritten. See
   [`bound_generator_reactive_power`](@ref).
12. **Taps that feed nothing** *(opt-in, default off)* — for every transformer
   with a free tap whose secondary side feeds no load, generator or IBR
   (`I.DOM.XFMR_FREE_TAP_NO_CUSTOMERS`), set both tap bounds to the declared tap,
   or to the nearest value in the range. A unit is skipped, with an entry that
   says why, when the tap decides more than 1 % of its rating in the power that
   shunts, lines and cores behind it draw, when a voltage limit there does not
   hold at that tap or cannot be compared, or when its downstream side cannot be
   told. Every entry has the estimated power. Run the pass after `augment_case`
   when that adds the limits.

# Example
```julia
net  = parse_bmopf("feeder.json")
net′, fix_mf  = fix_case(net)
net″, aug_mf  = augment_case(net′)
render_manifest(fix_mf)
result = solve_opf(net″)
```
"""
function fix_case(net::Dict{String,Any};
                  recipe::FixRecipe = FixRecipe())::Tuple{Dict{String,Any},
                                                          TransformationManifest}
    _check_current_inference_mode(recipe.adjacent_current_bound_mode,
                                  "adjacent_current_bound_mode")
    net    = _checked_limits(net)
    net′   = deepcopy(net)
    _materialize_roles_if_valid!(net′)
    entries = TransformEntry[]

    fb = Finding[]
    benchmark_readiness_check(net, fb)

    # Pass 1 — largest connected component
    recipe.apply_largest_component &&
        _fix_largest_component!(net′, entries)

    # Pass 2 — simplify network (series merge + dangling removal)
    recipe.apply_simplify_network &&
        _fix_simplify!(net′, entries)

    # Pass 3 — remove zero loads
    recipe.apply_remove_zero_loads &&
        _fix_zero_loads!(net′, entries)

    # Pass 4 — low-impedance lines → switches
    recipe.apply_low_impedance_to_switch &&
        _fix_low_impedance!(net′, entries, recipe.low_impedance_threshold_ohm)

    # Pass 5 — remove redundant bounds on source buses
    recipe.apply_source_bus_bounds &&
        _fix_source_bus_bounds!(net′, entries)

    # Pass 6 — adjacent current bounds (opt-in)
    recipe.apply_adjacent_current_bounds &&
        _fix_adjacent_current_bounds!(net′, entries;
                                      mode=recipe.adjacent_current_bound_mode)

    # Pass 7 — perfect grounding (opt-in)
    recipe.apply_perfect_grounding &&
        _fix_perfect_grounding!(net′, entries,
                                recipe.perfect_grounding_threshold_ohm)

    # Pass 8 — remove ideal conductors between earthed terminals or repeating a regulator bond
    recipe.apply_remove_earthed_ideal_conductors &&
        _fix_earthed_ideal_conductors!(net′, entries)

    # Pass 9 — capacitive shunts → capacitor objects (opt-in)
    recipe.apply_shunt_to_capacitor &&
        _fix_shunt_to_capacitor!(net′, entries)

    # Pass 10 — snap placeholder transformer leakage to exactly zero (opt-in)
    recipe.apply_snap_transformer_impedance &&
        _fix_snap_transformer_impedance!(net′, entries,
                                         recipe.snap_transformer_z_min_pu)

    # Pass 11 — apparent-power rating for generators with unbounded Q
    recipe.apply_generator_s_max &&
        _fix_generator_apparent_power!(net′, entries)

    # Pass 12 — hold the free tap of a transformer that feeds nothing (opt-in)
    recipe.apply_fix_unloaded_taps &&
        _fix_unloaded_taps!(net′, entries)

    fa = Finding[]
    benchmark_readiness_check(net′, fa)

    manifest = TransformationManifest(
        string(Dates.now()),
        recipe,                 # the actual FixRecipe (manifest.recipe is ::Any)
        entries,
        fb,
        fa,
    )

    (net′, manifest)
end

"""
    bound_generator_reactive_power(net) -> (net′, TransformationManifest)

Give every generator that lacks an explicit reactive-power bound an
apparent-power rating, and nothing else. A generator coil `k` with no `s_max[k]`
and a missing `q_min[k]` or `q_max[k]` has no explicit bound on its reactive
power in the OPF (a missing bound adds no constraint; it does not mean zero).
Only current and voltage limits, where declared, can limit it implicitly.
Preflight reports it as `W.PRE.GENERATOR_Q_BOUND_MISSING`. For each such
generator this sets

    s_max[k] = hypot(p̂, q̂),  p̂ = max(|p_min[k]|, |p_max[k]|),  q̂ = max(|q_min[k]|, |q_max[k]|)

over the entries the generator declares for coil `k` (`s_max[k] = p̂` when the
coil declares no Q bound). The circle `P_k² + Q_k² ≤ s_max[k]²` then caps
`|Q_k|`. With only `p_min`/`p_max` declared, the unit's active-power rating
is read as its apparent-power rating: a study assumption, recorded with
confidence `:heuristic`.

What it preserves, precisely: the circle contains every finite point used to
size it, that is, every corner of the coil's declared P/Q box whose
coordinates are all declared. It does not preserve the open side of a missing
Q bound. Dispatches with `|Q_k|` beyond the circle, which were feasible
before, are removed, so the rating can change the optimum or make a case that
solved before infeasible (for example, a generator fixed at its `p_max` that
must supply reactive power the network cannot otherwise deliver). Review the
result before relying on it.

`s_max` has one entry per coil. A coil of an affected generator that already has
both Q bounds gets a filler entry `hypot(p̂, q̂)`, which does not bind on its
finite box. Declared `q_min`/`q_max`/`s_max` entries are never overwritten.
A generator is left unchanged, and keeps its warning, when no safe value
exists: an affected coil has no nonzero power bound (an `s_max` of zero would
also pin P), or a filler coil has no finite P box.

`net` is never mutated. This runs only pass 11 of [`fix_case`](@ref), which is
opt-in there (`FixRecipe(apply_generator_s_max = true)`); each change is a
`TransformEntry` with rule `"s_max_from_declared_power_bounds"`.
"""
function bound_generator_reactive_power(net::Dict{String,Any})::Tuple{Dict{String,Any},
                                                                       TransformationManifest}
    flags = Dict{Symbol,Any}(f => false for f in fieldnames(FixRecipe)
                             if startswith(String(f), "apply_"))
    flags[:apply_generator_s_max] = true
    fix_case(net; recipe = FixRecipe(; flags...))
end

# ── Pass helpers ─────────────────────────────────────────────────────────────

# Pass 1: drop everything not reachable from a voltage source
# Return `base` if free in `existing`, else `base_2`, `base_3`, … — so a
# generated element id never silently overwrites a pre-existing one.
function _unique_id(existing, base::AbstractString)::String
    haskey(existing, base) || return String(base)
    k = 2
    while haskey(existing, "$(base)_$k"); k += 1; end
    "$(base)_$k"
end

function _fix_largest_component!(net′, entries)
    conn = connectivity_analysis(net′, Finding[])
    conn["is_connected"] && return   # nothing to do

    source_buses = Set{String}(get(conn, "source_buses", String[]))
    comps = get(conn, "components", Vector{Vector{String}}[])
    isempty(comps) && return

    # With no voltage source, EVERY component is unsourced and the pass below
    # would delete the entire network — never the intent. Bail with a finding so
    # a later source/generator augmentation can still act on the intact net.
    if isempty(source_buses)
        push!(entries, TransformEntry(
            :network, "(topology)", "no_source", nothing, nothing,
            "connectivity_analysis", :standard,
            "No voltage source in the network — largest-component pruning skipped " *
            "(dropping every unsourced component would delete the whole network)."))
        return
    end

    # Which components contain at least one source bus?
    keep_buses = Set{String}()
    dropped_comps = Vector{Vector{String}}()
    for comp in comps
        if any(b -> b in source_buses, comp)
            union!(keep_buses, comp)
        else
            push!(dropped_comps, comp)
        end
    end
    isempty(dropped_comps) && return

    drop_buses = Set{String}(b for comp in dropped_comps for b in comp)

    # Count loads/generators in dropped buses for the manifest note
    n_loads = count(((_, l),) -> get(l, "bus", nothing) in drop_buses,
                    get(net′, "load", Dict()))
    n_gens  = count(((_, g),) -> get(g, "bus", nothing) in drop_buses,
                    get(net′, "generator", Dict()))

    let d = get(net′, "bus", Dict())
        for bid in collect(keys(d))
            bid in drop_buses || continue
            delete!(d, bid)
        end
    end
    for ctype in ("line", "switch")
        d = get(net′, ctype, Dict())
        for (id, el) in collect(d)
            (get(el, "bus_from", nothing) in drop_buses ||
             get(el, "bus_to",   nothing) in drop_buses) && delete!(d, id)
        end
    end
    for ctype in ("load", "generator", "shunt", "voltage_source", "ibr", "capacitor")
        d = get(net′, ctype, Dict())
        for (id, el) in collect(d)
            get(el, "bus", nothing) in drop_buses && delete!(d, id)
        end
    end
    for (subtype, xfmr_sub) in get(net′, "transformer", Dict())
        xfmr_sub isa Dict || continue
        for (id, el) in collect(xfmr_sub)
            el isa Dict || continue
            # Use the subtype-aware bus accessor so a winding-list (n_winding)
            # transformer whose winding bus was dropped is pruned too, rather than
            # left dangling by a bus_from/bus_to-only check.
            fb, tb = _xfmr_from_to_buses(subtype, el)
            (any(in(drop_buses), fb) || any(in(drop_buses), tb)) && delete!(xfmr_sub, id)
        end
    end

    push!(entries, TransformEntry(
        :network, "(topology)", "disconnected_components",
        length(dropped_comps), nothing,
        "connectivity_analysis", :standard,
        "dropped $(length(dropped_comps)) component(s) containing " *
        "$(length(drop_buses)) bus(es), $n_loads load(s), $n_gens generator(s) — " *
        "none reachable from a voltage source; " *
        "buses: $(join(sort(collect(drop_buses)), ", "))"))
end

# Pass 2: wrap simplify_network and harvest its log
function _fix_simplify!(net′, entries)
    prev_log = get(net′, "_simplification_log", Any[])
    net_s = simplify_network(net′;
                             open_switches   = false,   # leave open switches alone
                             closed_switches = false,   # leave switch merging alone
                             dangling_lines  = true,
                             series_lines    = true)
    new_log = get(net_s, "_simplification_log", Any[])
    added   = new_log[length(prev_log)+1:end]

    # Copy all mutated keys back into net′ in-place
    for k in keys(net_s)
        k == "_simplification_log" && continue
        net′[k] = net_s[k]
    end
    delete!(net′, "_simplification_log")

    for entry in added
        code = get(entry, "code", "SIMPLIFY")
        msg  = get(entry, "message", "")
        eid  = get(entry, "element_id", "(unknown)")
        etype = Symbol(get(entry, "element_type", "network"))
        push!(entries, TransformEntry(
            etype, string(eid), code,
            nothing, nothing,
            "simplify_network", :standard, msg))
    end
end

# Pass 3: remove loads with all-zero p_nom and q_nom
function _fix_zero_loads!(net′, entries)
    loads = get(net′, "load", Dict())
    for id in collect(keys(loads))
        l = loads[id]
        l isa Dict || continue
        p = Float64.(get(l, "p_nom", Float64[]))
        q = Float64.(get(l, "q_nom", Float64[]))
        (isempty(p) || !all(iszero, p)) && continue
        (isempty(q) || !all(iszero, q)) && continue
        delete!(loads, id)
        push!(entries, TransformEntry(
            :load, id, "(removed)",
            Dict("p_nom" => p, "q_nom" => q), nothing,
            "W.REDUND.ZERO_LOAD", :standard,
            "load has p_nom=0 and q_nom=0 on all phases — electrically inert"))
    end
end

# Pass 4: replace low-impedance lines with closed switches
function _fix_low_impedance!(net′, entries, threshold_ohm)
    lines     = get(net′, "line",     Dict{String,Any}())
    switches  = get!(net′, "switch",  Dict{String,Any}())
    linecodes = get(net′, "linecode", Dict{String,Any}())

    for id in collect(keys(lines))
        line = lines[id]
        line isa Dict || continue
        lcid = get(line, "linecode", nothing)
        lc   = lcid !== nothing ? get(linecodes, string(lcid), nothing) : nothing
        len  = _line_length_m(line)

        z_max = _line_z_max(lc, len)
        z_max === nothing && continue
        z_max >= threshold_ohm && continue

        # An ideal series switch cannot represent shunt admittance or extra
        # branch constraints. Retain unsupported cases, even when Z is tiny.
        shunted = any(obj -> obj isa Dict && any(k ->
            (startswith(k, "G_") || startswith(k, "B_")) &&
            (!(obj[k] isa Number) || !iszero(obj[k])), keys(obj)), (line, lc))
        extra_limits = any(obj -> obj isa Dict && any(k -> haskey(obj, k),
            ("s_max", "va_diff_min", "va_diff_max")), (line, lc))
        if shunted || extra_limits
            push!(entries, TransformEntry(:line, id, "(retained)", nothing, nothing,
                "low_impedance_unsupported", :low,
                "retained: ideal switch cannot preserve shunts or additional branch limits"))
            continue
        end

        # Build a switch from the line's topology, carrying the effective
        # current rating (line override, else linecode) so the thermal
        # constraint is not lost in the conversion.
        sw = Dict{String,Any}(
            "bus_from"         => get(line, "bus_from", ""),
            "bus_to"           => get(line, "bus_to",   ""),
            "terminal_map_from"=> get(line, "terminal_map_from", String[]),
            "terminal_map_to"  => get(line, "terminal_map_to",   String[]),
            "open_switch"      => false,
        )
        i_max = get(line, "i_max", nothing)
        i_max === nothing && lc isa Dict && (i_max = get(lc, "i_max", nothing))
        i_max !== nothing && (sw["i_max"] = deepcopy(i_max))
        sw_id = _unique_id(switches, "_sw_$(id)")
        switches[sw_id] = sw
        delete!(lines, id)

        push!(entries, TransformEntry(
            :line, id, "(converted_to_switch)",
            Dict("z_max_ohm" => z_max, "threshold_ohm" => threshold_ohm),
            sw_id,
            "W.DOM.LINE_LOW_IMPEDANCE", :heuristic,
            "total |Z|=$(round(z_max, sigdigits=3)) Ω < threshold " *
            "$(threshold_ohm) Ω — approximated by ideal closed switch '$(sw_id)'"))
    end
end

const _CONDUCTOR_MATRIX_PREFIXES =
    ("R_series_", "X_series_", "G_from_", "B_from_", "G_to_", "B_to_")

# Restrict the per-conductor data of `d` (impedance and shunt matrices, rating
# vectors) to the conductors `keep` of an `n`-conductor element.
function _keep_conductors!(d::AbstractDict, keep::Vector{Int}, n::Int)
    for prefix in _CONDUCTOR_MATRIX_PREFIXES
        M = _pattern_keys_to_matrix(d, prefix)
        M === nothing && continue
        (size(M, 1) > n || size(M, 2) > n) && continue   # malformed; reported elsewhere
        # A matrix smaller than the conductor count is legal: the entries it
        # omits are zero. Pad it to the full count before slicing, so every
        # entry that remains keeps its conductor.
        full = zeros(eltype(M), n, n)
        full[1:size(M, 1), 1:size(M, 2)] .= M
        _nk_write_matrix!(d, prefix, full[keep, keep])
    end
    for field in ("i_max", "s_max")
        v = get(d, field, nothing)
        v isa AbstractVector && length(v) == n && (d[field] = v[keep])
    end
    return d
end

# The finite limits that conductors `gone` of an element lose, as
# `field => vector`. An element's own vector overrides its linecode's.
function _limits_of(obj, lc, gone)
    limits = Pair{String,Vector}[]
    for field in ("i_max", "s_max")
        v = get(obj, field, nothing)
        v === nothing && lc isa AbstractDict && (v = get(lc, field, nothing))
        v isa AbstractVector || continue
        any(k -> k <= length(v) && v[k] isa Real && isfinite(v[k]), gone) &&
            push!(limits, field => deepcopy(v))
    end
    return limits
end

"""
    _fix_earthed_ideal_conductors!(net′, entries)

Remove every ideal conductor whose two ends are both earthed, or that only
repeats a regulator bond (`_ac_redundant_ideal_conductors`). See pass 8 of [`fix_case`](@ref) for why the
removal is exact. A limit of a removed conductor goes with it and is recorded in
the entry. A line that takes its matrices from a linecode gets a reduced
copy of that linecode, so other lines sharing the original are untouched.
"""
function _fix_earthed_ideal_conductors!(net′, entries)
    drop = Dict{Tuple{String,String},Vector{Int}}()
    bonds = Dict{Tuple{String,String,Int},Vector{String}}()
    for hit in _ac_redundant_ideal_conductors(net′)
        isempty(hit.switches) || continue       # exact only in the present switch states
        push!(get!(drop, (hit.element, hit.id), Int[]), hit.conductor)
        bonds[(hit.element, hit.id, hit.conductor)] = hit.bonds
    end
    isempty(drop) && return nothing
    linecodes = get!(net′, "linecode", Dict{String,Any}())
    reduced = Dict{Tuple{String,Vector{Int}},String}()   # (linecode, dropped) → reduced copy
    for (element, id) in sort!(collect(keys(drop)))
        collection = net′[element]
        obj = collection[id]
        gone = sort!(drop[(element, id)])
        tmf = collect(String, obj["terminal_map_from"]); tmt = collect(String, obj["terminal_map_to"])
        n = length(tmf)
        keep = setdiff(1:n, gone)
        names(ks) = join(["$(tmf[k])–$(tmt[k])" for k in ks], ", ")
        earthed = filter(k -> isempty(bonds[(element, id, k)]), gone)
        notes = isempty(earthed) ? String[] :
            ["ideal conductor(s) $(names(earthed)) join two " *
             "earthed terminals: the loop closes through the earth, the current is " *
             "undetermined, and removal changes no other quantity"]
        for k in setdiff(gone, earthed)
            regulators = join(("'$r'" for r in bonds[(element, id, k)]), ", ", " and ")
            push!(notes, "ideal conductor $k ($(names(k))) repeats the built-in bond of " *
                "regulator $regulators: the conductor can carry no current, and removal " *
                "changes no other quantity in any switch state, with the present earths. To " *
                "change the earths, edit the case as it was before this pass and run " *
                "fix_case again; the pass does not put a conductor back")
        end
        # A line with its own impedance still takes limits from a linecode it names.
        inherited = element == "line" ?
            get(linecodes, string(get(obj, "linecode", "")), nothing) : nothing
        limits = _limits_of(obj, inherited, gone)
        for (field, v) in limits, k in gone
            k <= length(v) && v[k] isa Real && isfinite(v[k]) || continue
            push!(notes, "limit $field = $(v[k]) $(field == "i_max" ? "A" : "VA") of " *
                "conductor $k is dropped with it, and could not bind because the conductor " *
                "carries no current" * (isempty(bonds[(element, id, k)]) ? "" :
                "; a return current in the regulator's bond has no limit"))
        end
        before = Dict{String,Any}("terminal_map_from" => tmf, "terminal_map_to" => tmt, limits...)
        note = join(notes, "; ")
        if isempty(keep)
            delete!(collection, id)
            push!(entries, TransformEntry(Symbol(element), id, "(removed)",
                before, nothing,
                "E.INT.IDEAL_LOOP", :standard, note * "; no conductor remains"))
            continue
        end
        if element == "line" && !_line_has_inline_z(obj)
            lcid = string(obj["linecode"])
            obj["linecode"] = get!(reduced, (lcid, gone)) do
                copy_id = _unique_id(linecodes, "$(lcid)_without_$(join(gone, "_"))")
                lc = deepcopy(linecodes[lcid])
                _keep_conductors!(lc, keep, n)
                # The copy no longer has the conductor order of the geometry it
                # was compiled from, so it must not claim to be geometry-backed.
                # (This is not a Kron reduction: the removed conductor was
                # decoupled, so the remaining entries are unchanged.)
                haskey(lc, "line_geometry") && delete!(lc, "line_geometry")
                get(lc, "source", nothing) == "geometry" && delete!(lc, "source")
                derivation = get(lc, "derivation", nothing)
                derivation isa AbstractDict || (derivation = Dict{String,Any}())
                derivation["conductor_removal"] =
                    "redundant ideal conductor(s) $(join(gone, ", ")) of '$lcid' removed"
                lc["derivation"] = derivation
                linecodes[copy_id] = lc
                copy_id
            end
            for field in ("i_max", "s_max")      # line-level overrides
                v = get(obj, field, nothing)
                v isa AbstractVector && length(v) == n && (obj[field] = v[keep])
            end
        else
            for field in ("i_max", "s_max")      # inherited, in the old conductor order
                v = inherited isa AbstractDict ? get(inherited, field, nothing) : nothing
                v isa AbstractVector && !haskey(obj, field) && (obj[field] = deepcopy(v))
            end
            _keep_conductors!(obj, keep, n)
        end
        obj["terminal_map_from"] = tmf[keep]
        obj["terminal_map_to"]   = tmt[keep]
        push!(entries, TransformEntry(Symbol(element), id, "terminal_map_from/terminal_map_to",
            before,
            Dict{String,Any}("terminal_map_from" => tmf[keep], "terminal_map_to" => tmt[keep],
                (field => v[filter(<=(length(v)), keep)] for (field, v) in limits)...),
            "E.INT.IDEAL_LOOP", :standard, note))
    end
    return nothing
end

# Maximum per-conductor total impedance magnitude for a line (Ω).
# Returns nothing if the linecode is missing or has no R/X data.
function _line_z_max(lc, length_m::Float64)
    lc isa Dict || return nothing
    n = _count_conductors(lc)
    n == 0 && return nothing
    z_max = 0.0
    for k in 1:n
        r = Float64(get(lc, "R_series_$(k)_$(k)", 0.0))
        x = Float64(get(lc, "X_series_$(k)_$(k)", 0.0))
        z_max = max(z_max, sqrt(r^2 + x^2) * length_m)
    end
    z_max
end

# Pass 5: remove only bounds satisfied by explicit fixed source voltages.
function _fix_source_bus_bounds!(net′, entries)
    earth = _earth_labels(net′)
    for (bid, bus) in get(net′, "bus", Dict())
        sources = [vs for vs in values(get(net′, "voltage_source", Dict()))
                   if get(vs, "bus", nothing) == bid]
        length(sources) == 1 || continue  # conflicting references need validation
        vs = only(sources)
        get(vs, "configuration", "WYE") in ("WYE", "SINGLE_PHASE") || continue
        tm = string.(get(vs, "terminal_map", String[]))
        length(unique(tm)) == length(tm) || continue
        all(t -> t in get(bus, "terminal_names", String[]), tm) || continue
        mags = get(vs, "v_magnitude", [])
        angles = get(vs, "v_angle", [])
        length(mags) == length(angles) <= length(tm) || continue
        all(x -> x isa Real && isfinite(x), vcat(mags, angles)) || continue
        all(>=(0), mags) || continue
        fixed = Dict{String,ComplexF64}(string(t) => 0im
            for t in get(bus, "perfectly_grounded_terminals", String[]))
        conflict = false
        for k in eachindex(mags)
            v = mags[k] * cis(angles[k])
            haskey(fixed, tm[k]) && fixed[tm[k]] != v && (conflict = true)
            fixed[tm[k]] = v
        end
        conflict && continue
        nt = _neutral_terminal(bus)
        phases = [string(t) for t in get(bus, "terminal_names", String[])
                  if t != nt && !(string(t) in earth)]
        isempty(phases) && continue
        all(t -> haskey(fixed, t), phases) || continue
        values_by_family = Dict("v" => abs.([fixed[t] for t in phases]))
        if nt !== nothing && haskey(fixed, nt)
            values_by_family["vpn"] = [abs(fixed[t] - fixed[nt]) for t in phases]
        end
        values_by_family["vpp"] = [abs(fixed[phases[i]] - fixed[phases[j]])
            for i in eachindex(phases) for j in i+1:length(phases)]
        for (family, vals) in values_by_family, suffix in ("min", "max")
            field = family * "_" * suffix
            haskey(bus, field) && !isempty(vals) || continue
            bound = bus[field]
            bounds = bound isa AbstractVector ? bound : fill(bound, length(vals))
            length(bounds) == length(vals) || continue
            all(x -> x isa Real && isfinite(x), bounds) || continue
            satisfied = all(suffix == "min" ? vals .>= bounds : vals .<= bounds)
            if satisfied
                delete!(bus, field)
            end
            push!(entries, TransformEntry(:bus, bid, field, deepcopy(bound),
                satisfied ? nothing : deepcopy(bound),
                "source_bound_evaluation", :standard,
                satisfied ? "removed: explicit fixed voltages satisfy this bound" :
                            "retained: explicit fixed voltages violate this bound"))
        end
    end
end

# Pass 6: adjacent current bounds (opt-in)
function _fix_adjacent_current_bounds!(net′, entries; mode::Symbol=:enforce)
    _check_current_inference_mode(mode, "adjacent_current_bound_mode")
    lines    = get(net′, "line",     Dict())
    switches = get(net′, "switch",   Dict())

    # Build bus → set of (element_type, element_id, i_max_or_nothing) adjacency
    adj = Dict{String, Vector{Tuple{Symbol,String,Union{Float64,Nothing}}}}()

    function _add_adj!(bus, etype, eid, imax)
        push!(get!(adj, bus, []), (etype, eid, imax))
    end

    # Lines
    linecodes = get(net′, "linecode", Dict())
    for (lid, l) in lines
        l isa Dict || continue
        lc    = get(linecodes, string(get(l, "linecode", "")), Dict())
        imax  = _element_i_max(l, lc)
        bf    = get(l, "bus_from", nothing)
        bt    = get(l, "bus_to",   nothing)
        bf isa String && _add_adj!(bf, :line, lid, imax)
        bt isa String && _add_adj!(bt, :line, lid, imax)
    end

    # Switches
    for (sid, sw) in switches
        sw isa Dict || continue
        imax = _element_i_max(sw, Dict())
        bf   = get(sw, "bus_from", nothing)
        bt   = get(sw, "bus_to",   nothing)
        bf isa String && _add_adj!(bf, :switch, sid, imax)
        bt isa String && _add_adj!(bt, :switch, sid, imax)
    end

    # Transformers — derive i_max from s_rating and v_nom
    for (_, xfmr_sub) in get(net′, "transformer", Dict())
        xfmr_sub isa Dict || continue
        for (tid, xfmr) in xfmr_sub
            xfmr isa Dict || continue
            s_rating = get(xfmr, "s_rating", nothing)
            s_rating isa Number || continue
            for (side, vref_key, bus_key) in (
                    ("from", "v_nom_from", "bus_from"),
                    ("to",   "v_nom_to",   "bus_to"))
                vref = get(xfmr, vref_key, nothing)
                bus  = get(xfmr, bus_key, nothing)
                (vref isa Number && bus isa String) || continue
                # i_max = S / (√3 × V_ref) for 3-phase; S / V_ref for 1-phase
                tm = get(xfmr, "terminal_map_$(side)", String[])
                n_phases = length(tm)  # includes neutral for wye
                denom = n_phases >= 3 ? sqrt(3.0) * Float64(vref) : Float64(vref)
                imax  = Float64(s_rating) / denom
                _add_adj!(bus, :transformer, tid, imax)
            end
        end
    end

    # For each line/switch without an effective i_max, find the minimum
    # adjacent bound. A line rated through its linecode already has one; a
    # line-level i_max (or scale hint) written here would override, and could
    # tighten, it.
    for (lid, l) in lines
        l isa Dict || continue
        lc = get(linecodes, string(get(l, "linecode", "")), Dict())
        _element_i_max(l, lc) === nothing || continue
        _infer_and_write_i_max!(l, :line, lid, adj, entries; net=net′, mode)
    end
    for (sid, sw) in switches
        sw isa Dict || continue
        _element_i_max(sw, Dict()) === nothing || continue
        _infer_and_write_i_max!(sw, :switch, sid, adj, entries; net=net′, mode)
    end
end

function _element_i_max(el::Dict, lc::Dict)::Union{Float64,Nothing}
    # Per-element override takes priority
    v = get(el, "i_max", nothing)
    v !== nothing && return Float64(minimum(Float64.(v isa AbstractVector ? v : [v])))
    # Fall back to linecode
    v = get(lc, "i_max", nothing)
    v !== nothing && return Float64(minimum(Float64.(v isa AbstractVector ? v : [v])))
    nothing
end

function _infer_and_write_i_max!(el, etype, eid, adj, entries;
                                 net=nothing, mode::Symbol=:enforce)
    bf = get(el, "bus_from", nothing)
    bt = get(el, "bus_to",   nothing)
    neighbors = vcat(
        get(adj, bf isa String ? bf : "", []),
        get(adj, bt isa String ? bt : "", []),
    )
    # Collect bounds from adjacent elements, excluding self
    bounds = Float64[]
    sources = String[]
    for (ntype, nid, nimax) in neighbors
        (ntype == etype && nid == eid) && continue   # skip self
        nimax === nothing && continue
        push!(bounds, nimax)
        push!(sources, "$(ntype)/$(nid)")
    end

    # Nothing was written when no neighbor carries a bound — do not record a
    # change entry for a no-op (it would over-count changes in the manifest).
    isempty(bounds) && return

    derived = minimum(bounds)
    # i_max is per-conductor in the data model (and the solution checker only
    # honors vectors) — apply the bound uniformly across the conductors.
    n_cond = length(get(el, "terminal_map_from", String[]))
    values = fill(derived, max(n_cond, 1))
    note = "min of adjacent bounds $(round.(bounds, sigdigits=4)) A " *
           "from [$(join(sources, ", "))]"
    rule = "adjacent_current_bound+IEC60076-7"
    if mode == :scale_only
        _write_current_scale_hint!(net, string(etype), eid, values, rule, note)
        push!(entries, TransformEntry(etype, eid, "current_scale_hint", nothing,
            values, rule, :medium, note * "; recorded as a scale hint, not enforced"))
        return
    end
    el["i_max"] = values
    push!(entries, TransformEntry(
        etype, eid, "i_max", nothing, derived, rule, :medium, note))
end

# Pass 7: high-admittance grounding shunts → perfectly_grounded_terminals
function _fix_perfect_grounding!(net′, entries, threshold_ohm)
    shunts = get(net′, "shunt", Dict())
    buses  = get(net′, "bus",   Dict())

    for id in collect(keys(shunts))
        shunt = shunts[id]
        shunt isa Dict || continue
        bus_id = get(shunt, "bus", nothing)
        bus_id isa String || continue
        tm = string.(get(shunt, "terminal_map", String[]))
        isempty(tm) && continue

        # Accept only 1-terminal shunts for safety.
        length(tm) == 1 || continue
        g11 = get(shunt, "G_1_1", nothing)
        g11 isa Number || continue
        b11 = Float64(get(shunt, "B_1_1", 0.0))
        y_mag = sqrt(Float64(g11)^2 + b11^2)
        y_mag <= 0 && continue

        r_eq = 1.0 / y_mag
        r_eq >= threshold_ohm && continue

        # Promote terminal to perfectly_grounded_terminals
        bus = get(buses, bus_id, nothing)
        bus isa Dict || continue
        grounded = string.(get(bus, "perfectly_grounded_terminals", String[]))
        t = tm[1]
        if t ∉ grounded
            bus["perfectly_grounded_terminals"] = vcat(grounded, [t])
        end
        delete!(shunts, id)

        push!(entries, TransformEntry(
            :shunt, id, "(promoted_to_perfect_grounding)",
            Dict("G_1_1" => g11, "B_1_1" => b11, "|Z_eq|_ohm" => r_eq,
                 "terminal" => t, "bus" => bus_id),
            nothing,
            "perfect_grounding_promotion", :low,
            "|Z_eq| = 1/|Y_11| = $(round(r_eq, sigdigits=3)) Ω < " *
            "threshold $(threshold_ohm) Ω — terminal '$t' on bus '$bus_id' " *
            "promoted to perfectly_grounded_terminals; shunt '$id' removed"))
    end
end

# Fingerprint a purely-capacitive shunt's susceptance matrix `B` (over terminals
# `tm`) into one of the model's capacitor configurations and recover the
# nameplate, or return `nothing` to decline. A capacitor `B` is a sum of
# reciprocal 2-node stamps b·[[1,−1],[−1,1]] (weighted Laplacian / M∆ᵀM∆ form):
# symmetric, diagonal ≥ 0, off-diagonal ≤ 0. Row sums tell the return path —
# zero for an in-map pair stamp, positive (a diagonal residual) for a
# phase-to-ground stamp whose other node is the reference. The physical `B` is
# preserved for any `v_nom`, so the config-appropriate nominal (P-N for WYE /
# SINGLE_PHASE, √3·P-N = L-L for DELTA) is chosen only for nameplate readability.
# Returns `(configuration, terminal_map, q_rated, v_nom)`.
function _fingerprint_capacitor_shunt(tm::Vector{String}, B::AbstractMatrix,
                                      bus::Dict, bus_id::String, vmap)
    nb = size(B, 1)
    (nb == length(tm) && nb >= 1) || return nothing
    bscale = max(maximum(abs, B), 1e-30)
    tol = 1e-9  * bscale          # "zero"
    pos = 1e-12 * bscale          # strictly positive
    # capacitor sign pattern: symmetric, diag ≥ 0, off-diag ≤ 0
    maximum(abs.(B .- transpose(B))) <= tol || return nothing
    all(B[i, i] >= -tol for i in 1:nb) || return nothing
    all(B[i, j] <= tol for i in 1:nb, j in 1:nb if i != j) || return nothing

    vpn = get(vmap, bus_id, nothing)
    (vpn isa Number && vpn > 0) || return nothing
    vpn = Float64(vpn); vll = sqrt(3.0) * vpn

    offmax  = nb <= 1 ? 0.0 : maximum(abs(B[i, j]) for i in 1:nb, j in 1:nb if i != j)
    rowsums = [sum(@view B[i, :]) for i in 1:nb]
    diag    = [B[i, i] for i in 1:nb]
    isneutral(t) = lowercase(t) == "n"

    # ── (A) phase-to-ground: diagonal, positive, no internal coupling ──────────
    if offmax <= tol && all(d -> d > pos, diag)
        any(isneutral, tm) && return nothing          # phases only
        nt = _neutral_terminal(bus)
        grounded = Set(string.(get(bus, "perfectly_grounded_terminals", String[])))
        (nt !== nothing && nt in grounded && !(nt in tm)) || return nothing
        nb == 3 && return ("WYE", vcat(tm, nt), [diag[k] * vpn^2 for k in 1:3], vpn)
        nb == 1 && return ("SINGLE_PHASE", [tm[1], nt], [diag[1] * vpn^2], vpn)
        return nothing                                  # 2- or >3-phase ground bank
    end

    # ── internal returns: zero row sums ───────────────────────────────────────
    all(r -> abs(r) <= tol, rowsums) || return nothing

    if nb == 2
        b = -B[1, 2]
        b > pos || return nothing
        vr = (isneutral(tm[1]) || isneutral(tm[2])) ? vpn : vll
        return ("SINGLE_PHASE", copy(tm), [b * vr^2], vr)

    elseif nb == 4
        # star with a single hub coupling to all others (WYE), hub = neutral
        hub = nothing
        for h in 1:4
            others = [i for i in 1:4 if i != h]
            if all(abs(B[i, j]) <= tol for i in others, j in others if i != j) &&
               all(-B[o, h] > pos for o in others)
                hub = h; break
            end
        end
        (hub !== nothing && isneutral(tm[hub])) || return nothing
        phs = [i for i in 1:4 if i != hub]              # _phase_positions order
        return ("WYE", copy(tm), [(-B[p, hub]) * vpn^2 for p in phs], vpn)

    elseif nb == 3
        # 3-cycle with every phase pair coupled (DELTA); phases only
        any(isneutral, tm) && return nothing
        (-B[1, 2] > pos && -B[2, 3] > pos && -B[1, 3] > pos) || return nothing
        # q_rated[k] ↔ pair (k, k%3+1): (1,2),(2,3),(3,1)
        return ("DELTA", copy(tm),
                [(-B[1, 2]) * vll^2, (-B[2, 3]) * vll^2, (-B[1, 3]) * vll^2], vll)
    end
    return nothing
end

# Pass 8: convert purely-capacitive shunts into first-class `capacitor` objects.
# The shunt's susceptance matrix is fingerprinted into a SINGLE_PHASE / WYE /
# DELTA bank (or a phase-to-ground bank on a grounded neutral); the conversion is
# committed only when the emitted capacitor's `_cap_bmatrix` reproduces the
# shunt's `B` exactly (restricted to the shunt's own terminals — an appended
# grounded neutral is pinned to 0 V and inert), guaranteeing faithfulness. Shunts
# with conductance, a non-capacitor sign pattern, an unsupported structure, or an
# undeterminable nominal are left untouched.
function _fix_shunt_to_capacitor!(net′, entries)
    shunts = get(net′, "shunt", nothing)
    (shunts isa Dict && !isempty(shunts)) || return
    buses = get(net′, "bus", Dict())
    vmap  = get(voltage_level_analysis(net′, Finding[]), "bus_voltage_map",
                Dict{String,Float64}())
    caps  = get!(net′, "capacitor", Dict{String,Any}())
    # The round-trip guard reads the candidate as the engine will.
    nlabels = _cap_neutral_labels(net′)

    for (id, s) in collect(shunts)
        s isa Dict || continue
        bus_id = string(get(s, "bus", ""))
        bus = get(buses, bus_id, nothing)
        bus isa Dict || continue
        tm = Vector{String}(string.(get(s, "terminal_map", String[])))
        isempty(tm) && continue

        B = _pattern_keys_to_matrix(s, "B_")
        B isa AbstractMatrix || continue
        size(B, 1) == length(tm) || continue
        G = _pattern_keys_to_matrix(s, "G_")
        bscale = max(maximum(abs, B), 1e-30)
        # purely capacitive: negligible conductance
        (G isa AbstractMatrix ? maximum(abs, G) : 0.0) <= 1e-9 * bscale || continue

        fp = _fingerprint_capacitor_shunt(tm, B, bus, bus_id, vmap)
        fp === nothing && continue
        cfg, cap_tm, q, v_nom = fp

        # The pattern finds the star point by name; the builders use the declared
        # roles. Where these differ, the bank would be earthed or refused.
        cfg == "WYE" && (nlabels === nothing ? _neutral_pos(cap_tm) :
                         _neutral_pos(cap_tm, nlabels)) === nothing && continue

        # Round-trip guard: the candidate must reproduce B on the shunt's terminals.
        cand = Dict{String,Any}("bus" => bus_id, "terminal_map" => cap_tm,
                                "configuration" => cfg, "v_nom" => v_nom,
                                "q_rated" => q)
        tm2, B2 = _cap_bmatrix(cand; neutral_labels=nlabels)
        idx = [findfirst(==(t), tm2) for t in tm]
        any(isnothing, idx) && continue
        maximum(abs.(B2[idx, idx] .- B)) <= 1e-7 * bscale || continue

        new_id = _unique_id(caps, "cap_$(id)")
        caps[new_id] = cand
        delete!(shunts, id)
        push!(entries, TransformEntry(
            :shunt, id, "(converted_to_capacitor)",
            Dict("bus" => bus_id, "terminal_map" => tm),
            Dict("capacitor" => new_id, "configuration" => cfg,
                 "q_rated" => q, "v_nom" => v_nom),
            "shunt_to_capacitor", :heuristic,
            "purely-capacitive shunt '$id' → $cfg capacitor '$new_id' " *
            "(q_rated = B·v_nom², v_nom = $(round(v_nom, digits=1)) V); " *
            "B reproduced exactly; shunt removed"))
    end
    isempty(caps) && delete!(net′, "capacitor")
end

# Pass 9: snap a transformer's tiny placeholder leakage to exactly zero. A small
# non-zero series impedance (typically carried over from an admittance-based tool
# that forbids exact zero) ill-conditions the IVR winding voltage-drop equation,
# whereas exact zero collapses to the well-posed ideal constraint V_fr = N·V_to.
# Only acts when the per-unit |Z| on winding-local rating bases is non-zero and
# below `z_min_pu` (real units are 1–15 %, so genuine values are never touched),
# and only on the two-winding subtypes where the rating base is well-defined.
const _XFMR_2WINDING_SUBTYPES = ("single_phase", "center_tap", "wye_delta", "delta_wye")

function _fix_snap_transformer_impedance!(net′, entries, z_min_pu)
    xfmr = get(net′, "transformer", Dict())
    zkeys = ("r_series_from", "x_series_from", "r_series_to", "x_series_to",
             "r_series_to_2", "x_series_to_2", "r_series", "x_series")
    for subtype in _XFMR_2WINDING_SUBTYPES
        sub = get(xfmr, subtype, nothing)
        sub isa Dict || continue
        for (id, t) in sub
            t isa Dict || continue
            xvals = Float64[Float64(t[k]) for k in
                            ("x_series_from", "x_series_to", "x_series") if haskey(t, k)]
            isempty(xvals) && continue
            zpu = _xfmr_z_pu(t, subtype)
            (zpu !== nothing && 0 < zpu < z_min_pu) || continue

            old = Dict{String,Any}(k => t[k] for k in zkeys if haskey(t, k))
            for k in zkeys
                haskey(t, k) && (t[k] = 0.0)
            end
            push!(entries, TransformEntry(
                :transformer, id, "(series_impedance_zeroed)",
                old, Dict(k => 0.0 for k in keys(old)),
                "snap_transformer_impedance", :heuristic,
                "$subtype transformer '$id' had placeholder leakage |Z|≈" *
                "$(round(zpu, sigdigits=2)) pu < $(z_min_pu) pu — snapped to exactly " *
                "zero (well-posed ideal transformer in the IVR formulation)"))
        end
    end
end

# Pass 12. `_unloaded_free_taps` judges the units. Those of a bank are held together
# or not at all.
function _fix_unloaded_taps!(net′, entries)
    units = _unloaded_free_taps(net′)
    by_node = Dict{Int,Vector{eltype(units)}}()
    foreach(u -> push!(get!(() -> eltype(units)[], by_node, u.node), u), units)
    bank_of = _transformer_bank_units(net′); banks = Dict{Any,Vector{Vector{Float64}}}()
    for ((subtype, id), bank) in bank_of
        push!(get!(() -> Vector{Float64}[], banks, bank), _target_taps(subtype, net′["transformer"][subtype][id]))
    end
    for u in units
        t = net′["transformer"][u.subtype][u.id]
        key, lo_key, hi_key = _tap_keys(u.subtype)
        bank = get(banks, get(bank_of, (u.subtype, u.id), nothing), Vector{Float64}[])
        invalid = any(v -> any(x -> !_tap_value_is_valid(x.stored), v.taps), by_node[u.node])
        at = "at $key = $(join(u.held, ", ")) "
        problem = u.reason !== nothing ? u.reason :
            invalid ? "a stored $key is not a valid tap" :
            !allequal(bank) ? "the units of its bank would be held at different taps, which can drive a current around the bank" :
            u.limit !== nothing ? at * u.limit : nothing
        power = isnan(u.no_load_va) ? "" :
            " Estimated no-load power behind it: $(_fmt_va(u.no_load_va)), of which $(round(u.no_load_w; sigdigits=3)) W " *
            "active; the range of the tap changes it by $(_fmt_va(u.tap_dependent_va))."
        if problem !== nothing
            push!(entries, TransformEntry(:transformer, u.id, "$lo_key, $hi_key", nothing, nothing,
                "fix_unloaded_taps", :heuristic,
                "skipped: $(u.subtype) transformer '$(u.id)' has a free tap" *
                (isempty(u.sides) ? "; " : " and feeds no load, generator or IBR, but ") * problem * "." * power))
            continue
        end
        old = Dict{String,Any}(lo_key => t[lo_key], hi_key => t[hi_key])
        two = u.subtype == "open_delta_regulator"
        t[lo_key] = two ? copy(u.held) : only(u.held)
        t[hi_key] = two ? copy(u.held) : only(u.held)
        why = any(x -> !(x.lo <= x.stored <= x.hi), u.taps) ? "the value in range nearest to its $key" : "its declared $key"
        all(x -> x.declared, u.taps) || (why = "$(join(u.held, ", ")), because it declares no $key and the OPF reads that as 1")
        push!(entries, TransformEntry(:transformer, u.id, "$lo_key, $hi_key", old,
            Dict{String,Any}(lo_key => t[lo_key], hi_key => t[hi_key]), "fix_unloaded_taps", :heuristic,
            "$(u.subtype) transformer '$(u.id)' feeds no load, generator or IBR; its tap is held at $why." * power))
    end
end
