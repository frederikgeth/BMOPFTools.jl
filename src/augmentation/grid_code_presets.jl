# augmentation/grid_code_presets.jl
#
# Grid-code presets (data/grid_code_presets.toml): the steady-state voltage
# limits of supply standards and the default power-quality response settings of
# inverter standards, each value with its basis in the shared type-library
# format (augmentation/type_library.jl). Read-only: `voltage_limit_recipe`
# turns a voltage preset into an AugmentationRecipe; the smart-IBR pass keeps
# reading [augment.smart_ibr] from the configuration, whose defaults a test
# holds equal to these presets.

const _GRID_CODE_PRESETS_PATH =
    normpath(joinpath(@__DIR__, "..", "..", "data", "grid_code_presets.toml"))
const _GRID_CODE_SCHEMA = "bmopf-grid-code-presets/1"
const _GRID_CODE_KINDS = ("voltage_limits", "inverter_settings")
const _GRID_CODE_VOLTAGE_FIELDS = ("v_nominal_V", "lv_min_pu", "lv_max_pu", "mv_min_pu",
                                   "mv_max_pu", "statistic", "mv_statistic")
# A preset's nominal voltage is declared for LV buses within this fraction of it,
# the default tolerance of [augment.voltage_snap]. Buses of another nominal
# (277 V beside ANSI's 120 V base) keep their own.
const _GRID_CODE_NOMINAL_TOL = 0.10
const _GRID_CODE_INVERTER_FIELDS = ("v_nominal_V", "volt_var_breakpoints_V", "volt_var_q_limits",
                                    "volt_watt_breakpoints_V", "volt_watt_p_limits")
const _GRID_CODE_TABLES = Dict{String,Any}()

_gc_sorted(v) = all(i -> v[i] <= v[i + 1], 1:length(v) - 1)

function _grid_code_problems(raw)
    p = String[]
    for e in get(raw, "preset", Any[])
        id = get(e, "id", "<no id>")
        kind = get(e, "kind", nothing)
        if !(kind in _GRID_CODE_KINDS)
            push!(p, "preset '$id' has kind $(repr(kind)); one of $(join(_GRID_CODE_KINDS, ", "))")
            continue
        end
        if kind == "voltage_limits"
            for f in ("v_nominal_V", "lv_min_pu", "lv_max_pu", "statistic")
                haskey(e, f) || push!(p, "preset '$id' has no $f")
            end
            for lvl in ("lv", "mv")
                lo, hi = get(e, "$(lvl)_min_pu", nothing), get(e, "$(lvl)_max_pu", nothing)
                (lo === nothing) == (hi === nothing) ||
                    push!(p, "preset '$id' gives only one of $(lvl)_min_pu and $(lvl)_max_pu")
                lo isa Real && hi isa Real && !(0 < lo < 1 < hi < 2) &&
                    push!(p, "preset '$id': $(lvl) limits ($lo, $hi) must satisfy 0 < min < 1 < max < 2")
            end
        else
            for f in _GRID_CODE_INVERTER_FIELDS
                haskey(e, f) || push!(p, "preset '$id' has no $f")
            end
            vn = get(e, "v_nominal_V", 1)       # absence is reported above
            vn isa Real && vn > 0 || push!(p, "preset '$id': v_nominal_V must be a positive voltage")
            vv = get(e, "volt_var_breakpoints_V", [])
            length(vv) == 4 && _gc_sorted(vv) ||
                push!(p, "preset '$id': volt_var_breakpoints_V must be 4 increasing voltages")
            q = get(e, "volt_var_q_limits", [])
            length(q) == 2 && -1 <= q[1] <= 0 <= q[2] <= 1 ||
                push!(p, "preset '$id': volt_var_q_limits must be [absorbing ≤ 0, supplying ≥ 0] within ±1")
            vw = get(e, "volt_watt_breakpoints_V", [])
            length(vw) == 2 && vw[1] < vw[2] ||
                push!(p, "preset '$id': volt_watt_breakpoints_V must be 2 increasing voltages")
            pw = get(e, "volt_watt_p_limits", [])
            length(pw) == 2 && 0 <= pw[1] <= pw[2] <= 1 ||
                push!(p, "preset '$id': volt_watt_p_limits must be [low, high] within [0, 1]")
        end
    end
    p
end

function _grid_code_table(path::AbstractString = _GRID_CODE_PRESETS_PATH)
    key = "$(abspath(path))|$(mtime(path))"   # an edited file is read again
    haskey(_GRID_CODE_TABLES, key) && return _GRID_CODE_TABLES[key]
    lib = _read_type_library(path; schema = _GRID_CODE_SCHEMA, entry_key = "preset",
                             value_fields = (_GRID_CODE_VOLTAGE_FIELDS..., _GRID_CODE_INVERTER_FIELDS...),
                             extra_problems = _grid_code_problems)
    presets = Dict{String,Any}()
    for e in lib.entries
        s = lib.series[e["series"]]
        fl(f) = haskey(e, f) ? Float64.(e[f]) : nothing
        presets[e["id"]] = (
            id = e["id"], kind = Symbol(e["kind"]), series = e["series"], region = s["region"],
            description = get(s, "description", nothing), note = get(e, "note", nothing),
            v_nominal_V = fl("v_nominal_V"),
            lv_pu = haskey(e, "lv_min_pu") ? (Float64(e["lv_min_pu"]), Float64(e["lv_max_pu"])) : nothing,
            mv_pu = haskey(e, "mv_min_pu") ? (Float64(e["mv_min_pu"]), Float64(e["mv_max_pu"])) : nothing,
            statistic = get(e, "statistic", nothing),
            mv_statistic = get(e, "mv_statistic", nothing),
            config_region = get(e, "config_region", nothing),
            volt_var_breakpoints_V = fl("volt_var_breakpoints_V"),
            volt_var_q_limits = fl("volt_var_q_limits"),
            volt_watt_breakpoints_V = fl("volt_watt_breakpoints_V"),
            volt_watt_p_limits = fl("volt_watt_p_limits"),
            provenance = _type_provenance(lib, e),
            corroboration = [k for (k, c) in lib.corroboration
                             if any(r -> any(v -> endswith(v, ":" * r), values(e["provenance"])),
                                    get(c, "supports", String[]))])
    end
    _GRID_CODE_TABLES[key] = (presets = presets, library = lib)
end

"""
    grid_code_presets(; kind=nothing, region=nothing) -> Vector{String}

Ids of the grid-code presets in `data/grid_code_presets.toml`, sorted,
optionally filtered by `kind` (`:voltage_limits` or `:inverter_settings`) and
`region` (a preset for `"AU"` applies in `"AU-QLD"`). EN 50160 is filed
under `"EU"`, which no country code nests under: ask for `region = "EU"`. See
[`grid_code_preset`](@ref) for what a preset holds.
"""
function grid_code_presets(; kind = nothing, region = nothing)
    t = _grid_code_table().presets
    keep(p) = (kind === nothing || p.kind === Symbol(kind)) &&
              (region === nothing || _type_region_applies(p.region, String(region)))
    sort!([id for (id, p) in t if keep(p)])
end

"""
    grid_code_preset(id) -> NamedTuple

One grid-code preset. Every preset has `id`, `kind`, `series`, `region`,
`provenance` (field name → `(kind, key, grade, text, url)`: a source read, or
a labeled working assumption of grade `"C"`) and `corroboration` (keys of
documents that agree with a value but do not define it).

A `:voltage_limits` preset has `v_nominal_V`, `lv_pu` (low-voltage
`(min, max)` per unit of the nominal voltage), `mv_pu` (medium voltage, per
unit of the declared voltage, or `nothing`), `statistic` (what the standard
applies the low-voltage limits to, such as 95 % of the 10-minute means of a
week) and `mv_statistic` (the same for medium voltage, or `nothing`). The limits of a statistic are not hard limits on every instant; an
optimization that holds every bus within them at every period is stricter
than the standard. [`voltage_limit_recipe`](@ref) writes them into an
[`AugmentationRecipe`](@ref).

An `:inverter_settings` preset has `v_nominal_V`, the nominal phase-to-neutral
voltage of the supply its settings are for, the default volt-var curve
(`volt_var_breakpoints_V`, phase-to-neutral volts, and `volt_var_q_limits`,
`[absorbing ≤ 0, supplying ≥ 0]` as fractions of rated apparent power), the
volt-watt curve (`volt_watt_breakpoints_V` and `volt_watt_p_limits`) and
`config_region`, the `[augment.smart_ibr.regions]` entry that carries the
same values.
"""
function grid_code_preset(id::Union{AbstractString,Symbol})
    t = _grid_code_table().presets
    get(t, String(id)) do
        throw(ArgumentError("unknown grid-code preset '$id'; one of $(join(sort!(collect(keys(t))), ", "))"))
    end
end

"""
    voltage_limit_recipe(id; recipe=default_recipe()) -> AugmentationRecipe

`recipe` with the phase-to-neutral and phase-to-phase low-voltage bounds
(`vpn_lv_pu`, `vpp_lv_pu`) and, where the preset states them, the
medium-voltage bounds (`vpn_mv_pu`, `vpp_mv_pu`) of the `:voltage_limits`
preset `id` (see [`grid_code_presets`](@ref)). The low-voltage limits refer to
the preset's nominal voltage, so unless `recipe` sets `v_declared_lv` itself,
it becomes `v_nominal_V` for buses whose own nominal is within 10 % of it: a
bus fed by a 250 V transformer gets 207 V to 253 V from `"EN50160"`. Other
low-voltage buses take the per-unit limits on their own nominal, and a bus's
explicit `v_declared` always wins. The manifest names the preset as the rule of
the bounds it sets (`"grid_code:EN50160"`). Other fields are unchanged: bounds
the preset does not state, such as the high-voltage band `vpp_hv_pu`, keep the
rule `recipe` gives them.

# Example
```julia
net′, manifest = augment_case(net; recipe = voltage_limit_recipe("AS_IEC_60038_2022"))
```
"""
function voltage_limit_recipe(id::Union{AbstractString,Symbol}; recipe::AugmentationRecipe = default_recipe())
    p = grid_code_preset(id)
    p.kind === :voltage_limits || throw(ArgumentError(
        "grid-code preset '$id' is a $(p.kind) preset; voltage_limit_recipe needs a voltage_limits preset"))
    kw = Dict{Symbol,Any}(f => getfield(recipe, f) for f in fieldnames(AugmentationRecipe))
    rule = "grid_code:$(p.id)"
    kw[:vpn_lv_pu] = p.lv_pu; kw[:vpp_lv_pu] = p.lv_pu; kw[:lv_limit_rule] = rule
    if recipe.v_declared_lv === nothing
        kw[:v_declared_lv] = p.v_nominal_V; kw[:v_declared_lv_tol] = _GRID_CODE_NOMINAL_TOL
    end
    if p.mv_pu !== nothing
        kw[:vpn_mv_pu] = p.mv_pu; kw[:vpp_mv_pu] = p.mv_pu; kw[:mv_limit_rule] = rule
    end
    AugmentationRecipe(; kw...)
end
