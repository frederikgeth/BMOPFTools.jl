# io/from_dss.jl
#
# OpenDSS → BMOPF conversion via the PowerIO.jl package
# (eigenergy/PowerIO.jl, which binds the `powerio` Rust engine in-process).

# OpenDSS numeric terminal names → task-force phase labels.
# PSK-000002: a materialized node-0 reference must remain distinct from a
# conductor neutral. PowerIO names that reference max(4, highest node + 1),
# not necessarily 5. Its grounded-terminal declaration supplies the mapping.
const _DSS_TERMINAL_MAP = Dict(
    "1" => "a", "2" => "b", "3" => "c", "4" => "n")

# Source-only metadata is inspected through the public PowerIO IR contract.
# PowerIO 0.12 states the IR version as its release series ("0.12.z").
function _powerio_audit_input(module_::PowerIO.PioModule{PowerIO.MulticonductorNetwork})
    document = JSON3.read(PowerIO.serialize(module_).text)
    document.schema == "pio-ir" && document.version isa AbstractString &&
        startswith(document.version, "0.12.") ||
        throw(ArgumentError("source metadata audit requires a PowerIO 0.12 IR document"))
    document.value.type == "powerio.MulticonductorNetwork" ||
        throw(ArgumentError("source metadata audit requires a multiconductor network"))
    # The IR version is the release of the library that wrote it.
    return (module_ = module_, network = module_.value, data = document.value.data,
            release = VersionNumber(document.version))
end

# PowerIO 0.12 writes only the dsopt-schema BMOPF 0.2.0 proposal; this package
# reads the draft dialect. Translate the names in which the two differ for
# OpenDSS-derived output, so the rest of `from_dss` and every downstream pass
# see the dialect they were written for:
#   - two-winding transformers state `tap_ratio[_min|_max]`; the draft calls
#     these `tap[_min|_max]` (n-winding units keep `tap_ratio`);
#   - the autotransformer and open-delta regulator forms state
#     `voltage_ratio[_min|_max]`; the draft calls these `tap_ratio[_min|_max]`;
#   - priced components state `energy_cost_rate`; the draft calls it `cost`;
#   - a constant `power_factor.pf` has the OpenDSS sign in 0.2.0 (positive puts
#     Q on the same side as P) and the opposite sign in the draft (positive
#     absorbs Q while P is injected), so its sign is reversed;
#   - `meta.schema_version` replaces `meta.\$schema`. The translated document
#     follows the draft, so it is stamped with the draft URI and the 0.2.0
#     identity stays under `meta.provenance` and `_meta`.
const _POWERIO_REGULATOR_SUBTYPES = ("single_phase_autotransformer",
                                     "open_delta_regulator")
const _POWERIO_PRICED_COMPONENTS = ("generator", "voltage_source", "ibr")

# Control profiles with the sign of every constant power factor reversed: the
# conversion between the OpenDSS (and BMOPF 0.2.0) sign and the draft's, which is
# the same in both directions. Returns `(profiles, ids of the profiles changed)`
# and leaves the input as it is. Unity has no direction and is kept; a value that
# is not a power factor is left for validation to report.
function _reverse_power_factor_sign(profiles::AbstractDict)
    out = Dict{String,Any}(string(id) => profile for (id, profile) in profiles)
    changed = String[]
    for (id, profile) in out
        profile isa AbstractDict || continue
        law = get(profile, "power_factor", nothing)
        law isa AbstractDict || continue
        pf = get(law, "pf", nothing)
        _pf_finite(pf) && 0 < abs(pf) < 1 || continue
        out[id] = merge(Dict{String,Any}(profile), Dict{String,Any}(
            "power_factor" => merge(Dict{String,Any}(law), Dict{String,Any}("pf" => -pf))))
        push!(changed, id)
    end
    return out, sort!(changed)
end

function _powerio_bmopf_to_draft!(raw::Dict{String,Any})
    renamed = String[]
    transformers = get(raw, "transformer", nothing)
    if transformers isa AbstractDict
        for (subtype, table) in transformers
            subtype == "n_winding" && continue
            table isa AbstractDict || continue
            from, to = subtype in _POWERIO_REGULATOR_SUBTYPES ?
                ("voltage_ratio", "tap_ratio") : ("tap_ratio", "tap")
            for (id, record) in table
                record isa AbstractDict || continue
                for suffix in ("", "_min", "_max")
                    old, new = from * suffix, to * suffix
                    haskey(record, old) || continue
                    haskey(record, new) && throw(ArgumentError(
                        "PowerIO transformer.$subtype.$id states both $old and $new"))
                    record[new] = pop!(record, old)
                    push!(renamed, "transformer.$subtype.$id.$old")
                end
            end
        end
    end
    for component in _POWERIO_PRICED_COMPONENTS
        table = get(raw, component, nothing)
        table isa AbstractDict || continue
        for (id, record) in table
            record isa AbstractDict && haskey(record, "energy_cost_rate") || continue
            haskey(record, "cost") && throw(ArgumentError(
                "PowerIO $component.$id states both energy_cost_rate and cost"))
            record["cost"] = pop!(record, "energy_cost_rate")
            push!(renamed, "$component.$id.energy_cost_rate")
        end
    end
    reversed = String[]
    profiles = get(raw, "control_profile", nothing)
    if profiles isa AbstractDict
        raw["control_profile"], ids = _reverse_power_factor_sign(profiles)
        append!(reversed, ("control_profile.$id.power_factor.pf" for id in ids))
    end
    meta = get!(raw, "meta", Dict{String,Any}())
    schema_version = pop!(meta, "schema_version", nothing)
    haskey(meta, "\$schema") || (meta["\$schema"] = _BMOPF_SCHEMA_URI)
    internal = get!(raw, "_meta", Dict{String,Any}())
    internal["powerio_bmopf_dialect"] = Dict{String,Any}(
        "schema_version" => schema_version, "renamed_fields" => sort!(renamed),
        "sign_reversed_fields" => reversed)
    return raw
end

_powerio_diagnostic_line(d) = string(d.code, ": ", d.message)

function _powerio_extras(item)
    hasproperty(item, :extras) || return nothing
    extras = getproperty(item, :extras)
    return extras isa AbstractDict ? extras : nothing
end

# Scope keys join three independent `_meta` blocks (source metadata, field
# mapping, source semantics), and the mapping derives its names from PowerIO
# warning text rather than from the objects themselves. OpenDSS names are
# case-insensitive, so every producer has to fold case the same way or the join
# silently fails and a complete mapping reads as a partial one.
_powerio_scope(kind, name) = "$(kind):$(lowercase(strip(string(name))))"

function _powerio_item_name(item, position::Integer)
    hasproperty(item, :name) && return getproperty(item, :name)
    hasproperty(item, :id) && return getproperty(item, :id)
    return position
end

_powerio_collections(dn) = (
    ("bus", dn.data.buses),
    ("linecode", dn.data.linecodes),
    ("line", dn.data.lines),
    ("switch", dn.data.switches),
    ("transformer", dn.data.transformers),
    ("load", dn.data.loads),
    ("generator", dn.data.generators),
    ("shunt", dn.data.shunts),
    ("source", dn.data.sources),
)

"""Summarize source-only `extras` fields without copying raw source values."""
function _powerio_source_metadata(dn)
    groups = Dict{String,Any}()
    all_fields = String[]
    inspected = 0
    with_extras = 0
    for (kind, collection) in _powerio_collections(dn)
        for (position, item) in enumerate(collection)
            inspected += 1
            extras = _powerio_extras(item)
            extras === nothing && continue
            with_extras += 1
            fields = sort!(unique(String[string(key) for key in keys(extras)]))
            isempty(fields) && continue
            groups[_powerio_scope(kind, _powerio_item_name(item, position))] = fields
            append!(all_fields, fields)
        end
    end
    return Dict{String,Any}(
        "source_format" => something(dn.network.source_format, "unknown"),
        "field_count" => length(unique(all_fields)),
        "fields" => sort!(unique(all_fields)),
        "by_scope" => groups,
        # `no_extras_exposed` distinguishes "the source dropped nothing" from
        # "this build of PowerIO no longer reports what it dropped".
        "extras_status" => inspected == 0 ? "no_source_objects" :
            with_extras == 0 ? "no_extras_exposed" : "available",
        "objects_inspected" => inspected,
        "objects_with_extras" => with_extras,
    )
end

function _powerio_extra(item, field::AbstractString)
    extras = _powerio_extras(item)
    extras === nothing && return nothing
    return get(extras, field, get(extras, Symbol(field), nothing))
end

# Classification of a PowerIO "has no place in the BMOPF schema" warning.
# `blocking` means the drop moves the physics or the operating point, so a
# caller must not treat the converted case as physically ready.
#
# Some drops are benign only for one element kind: BMOPF models a switch as an
# ideal closure, so the `length` and `linecode` OpenDSS carries on a
# switch-as-line have nothing left to represent, while the same fields dropped
# from a *line* would change the series impedance. Keep those keyed by
# (kind, field) so the field name alone never decides.
#
# A field is non-blocking only if a snapshot power flow in OpenDSS does not
# depend on it, or if the converted record holds its effect.
# test/dss_import_gate_opendss_tests.jl checks both against OpenDSS.
const _POWERIO_LABEL_POLICY = (impact = "representational", blocking = false,
    reason = "label_that_OpenDSS_uses_in_reports_only")
const _POWERIO_HARMONICS_POLICY = (impact = "representational", blocking = false,
    reason = "read_by_OpenDSS_in_harmonic_studies_only")
const _POWERIO_RELIABILITY_POLICY = (impact = "representational", blocking = false,
    reason = "read_by_OpenDSS_in_reliability_studies_only")

const _POWERIO_KIND_FIELD_POLICY = Dict(
    ("switch", "length") => (impact = "representational", blocking = false,
        reason = "switch_is_an_ideal_closure_with_no_series_impedance"),
    ("switch", "linecode") => (impact = "representational", blocking = false,
        reason = "switch_is_an_ideal_closure_with_no_series_impedance"),
    ("line", "dss_original_element") => (impact = "representational", blocking = false,
        reason = "series_reactor_is_written_as_a_line_with_its_impedance"),
    ("load", "dss_original_element") => (impact = "device_semantics", blocking = true,
        reason = "storage_is_written_as_a_fixed_load_without_its_dispatch_and_energy_limits"),
    ("source", "basemva") => (impact = "representational", blocking = false,
        reason = "per_unit_base_of_the_source_impedance_which_is_written_in_ohm"),
    ("transformer", "ppm_antifloat") => (impact = "representational", blocking = false,
        reason = "numerical_regularization_of_the_OpenDSS_admittance_matrix"),
    ("transformer", "sub") => _POWERIO_LABEL_POLICY,
    ("transformer", "subname") => _POWERIO_LABEL_POLICY,
    ("transformer", "bank") => _POWERIO_LABEL_POLICY,
    ("load", "class") => _POWERIO_LABEL_POLICY,
    ("load", "numcust") => _POWERIO_RELIABILITY_POLICY,
    ("load", "relweight") => _POWERIO_RELIABILITY_POLICY,
    ("load", "%seriesrl") => _POWERIO_HARMONICS_POLICY,
    ("load", "puxharm") => _POWERIO_HARMONICS_POLICY,
    ("load", "xrharm") => _POWERIO_HARMONICS_POLICY,
)

# Fields that mean the same on every element kind. PowerIO names at most 100
# elements per field; the rest have no known kind, so only an entry here can
# classify them.
const _POWERIO_FIELD_POLICY = Dict(
    # Made up by PowerIO: what the deck wrote, next to the converted value.
    "dss_flattened_properties" => (impact = "representational", blocking = false,
        reason = "copy_of_the_source_text_of_a_converted_element"),
    "dss_source_length" => (impact = "representational", blocking = false,
        reason = "length_as_written_which_is_converted_with_the_series_impedance"),
    "dss_source_units" => (impact = "representational", blocking = false,
        reason = "unit_as_written_which_is_converted_with_the_series_impedance"),
    "dss_switch" => (impact = "representational", blocking = false,
        reason = "switch_flag_of_a_line_whose_resulting_impedance_is_converted"),
    "nominal_phase_kv" => (impact = "representational", blocking = false,
        reason = "derived_from_basekv_and_written_as_the_source_voltage"),
    # Read by OpenDSS only in harmonic or reliability studies.
    "spectrum" => _POWERIO_HARMONICS_POLICY,
    "faultrate" => _POWERIO_RELIABILITY_POLICY,
    "pctperm" => _POWERIO_RELIABILITY_POLICY,
    "repair" => _POWERIO_RELIABILITY_POLICY,
    # Losses that change the circuit.
    "enabled" => (impact = "physical_or_operating_point", blocking = true,
        reason = "the_state_of_the_element_was_not_read"),
    "cuf" => (impact = "physical_or_operating_point", blocking = true,
        reason = "capacitance_could_not_be_read_and_the_stated_or_default_kvar_is_used"),
    "numsteps" => (impact = "physical_or_operating_point", blocking = true,
        reason = "capacitor_steps_could_not_be_read_and_the_first_kvar_is_used"),
    "states" => (impact = "physical_or_operating_point", blocking = true,
        reason = "capacitor_steps_could_not_be_read_and_the_first_kvar_is_used"),
    "xfkva" => (impact = "physical_or_operating_point", blocking = true,
        reason = "load_allocation_could_not_be_read_and_the_stated_or_default_kw_is_used"),
    "allocationfactor" => (impact = "physical_or_operating_point", blocking = true,
        reason = "load_allocation_could_not_be_read_and_the_stated_or_default_kw_is_used"),
    "emergamps" => (impact = "operating_limit", blocking = false,
        reason = "emergency_rating_has_no_BMOPF_field_and_is_recorded_in_opendss_line_ratings"),
    "leadlag" => (impact = "physical_or_operating_point", blocking = true,
        reason = "source_leadlag_clock_not_verified_or_differs_from_converted_clock"),
    "units" => (impact = "representational", blocking = false,
        reason = "source_units_have_no_direct_BMOPF_field"),
    "model" => (impact = "device_semantics", blocking = true,
        reason = "source_device_model_requires_an_explicit_component_contract"),
    "vminpu" => (impact = "physical_or_operating_point", blocking = true,
        reason = "load_voltage_behavior_threshold_is_not_a_bus_voltage_bound"),
    "vmaxpu" => (impact = "physical_or_operating_point", blocking = true,
        reason = "load_voltage_behavior_threshold_is_not_a_bus_voltage_bound"),
    "angle" => (impact = "physical_or_operating_point", blocking = true,
        reason = "source_physical_metadata_requires_an_explicit_BMOPF_mapping"),
    "basekv" => (impact = "physical_or_operating_point", blocking = true,
        reason = "source_physical_metadata_requires_an_explicit_BMOPF_mapping"),
    "kv" => (impact = "physical_or_operating_point", blocking = true,
        reason = "source_physical_metadata_requires_an_explicit_BMOPF_mapping"),
    "phases" => (impact = "physical_or_operating_point", blocking = true,
        reason = "source_physical_metadata_requires_an_explicit_BMOPF_mapping"),
    "zipv" => (impact = "physical_or_operating_point", blocking = true,
        reason = "source_physical_metadata_requires_an_explicit_BMOPF_mapping"),
)

"""
Classify `field` against the scopes it was dropped from. A (kind, field) rule
applies only when *every* affected scope is of that kind; a mixed footprint
falls back to the field-level rule, and an unrecognized field stays blocking.
"""
function _powerio_mapping_policy(field::AbstractString,
                                 scopes::AbstractVector = String[])
    kinds = unique(String[first(split(scope, ":"; limit = 2)) for scope in scopes])
    policies = unique([_POWERIO_KIND_FIELD_POLICY[(kind, field)] for kind in kinds
                       if haskey(_POWERIO_KIND_FIELD_POLICY, (kind, field))])
    # One rule only if it covers every affected kind and they agree on it;
    # anything else is a mixed footprint that the field-level rule must judge.
    length(policies) == 1 && length(kinds) == 1 && return only(policies)
    haskey(_POWERIO_FIELD_POLICY, field) && return _POWERIO_FIELD_POLICY[field]
    return (impact = "unknown", blocking = true,
        reason = "source_field_has_no_classified_BMOPF_mapping")
end

# An absent entry is NaN, which equals no rating.
function _shunt_susceptance(record, i, j)
    value = get(record, "B_$(i)_$j", nothing)
    return value === nothing ? NaN : Float64(value)
end

# Relative rounding error of a susceptance computed twice from one rating.
const _DSS_RATED_SHUNT_RTOL = 1e-9

"""
    _dss_shunt_has_rated_admittance(item, record, restored=nothing) -> Bool

Whether the susceptances of a shunt `record` are those of the OpenDSS capacitor
or shunt reactor `item`, from its `kv`, `kvar`, `phases` and `conn`.
For an ungrounded star PowerIO keeps no `kvar`; the record then has to equal the
admittance PowerIO computed. A capacitor with several steps or given by `cuf` has
to have the coil susceptance `restored` from its steps
([`_restore_dss_capacitor_steps!`](@ref)). A delta bank of two phases is not
judged.
"""
function _dss_shunt_has_rated_admittance(item, record, restored=nothing)
    record isa AbstractDict || return false
    _dss_states_any(item, _DSS_CAPACITOR_STEP_FIELDS) &&
        return _dss_shunt_has_coil_susceptance(item, record, restored)
    kvar = _powerio_extra(item, "kvar")
    if kvar === nothing
        n = length(get(record, "terminal_map", []))
        close(a, b) = isapprox(a, b; rtol=_DSS_RATED_SHUNT_RTOL)
        return _powerio_extra(item, "kv") !== nothing && length(item.b) == n &&
            all(close(_shunt_susceptance(record, i, j), Float64(item.b[i][j])) for i in 1:n, j in 1:n)
    end
    b = _dss_rated_coil_susceptance(item, _powerio_float(kvar))
    # A capacitor and a reactor differ in the sign of the susceptance only.
    return b !== nothing && _dss_shunt_has_coil_susceptance(item, record,
        copysign(b, _shunt_susceptance(record, 1, 1)))
end

function _powerio_warning_scope(message)
    _, text = _split_powerio_line(strip(String(message)))
    tokens = split(text)
    length(tokens) >= 3 || return "unknown"
    if tokens[1] == "voltage" && tokens[2] == "source"
        return _powerio_scope("source", replace(tokens[3], ":" => ""))
    end
    return _powerio_scope(tokens[1], replace(tokens[2], ":" => ""))
end

function _powerio_float(value)
    value === nothing && return nothing
    value isa Real && return isfinite(Float64(value)) ? Float64(value) : nothing
    parsed = tryparse(Float64, strip(String(value)))
    parsed === nothing || !isfinite(parsed) ? nothing : parsed
end

# OpenDSS `LeadLag` (PSK-000006) states how the lower-voltage winding sits
# relative to the higher-voltage one: `lag`/`ansi` (the default) means it lags
# by 30°, `lead`/`euro` that it leads. Measured with OpenDSS for two-winding,
# three-phase units, the clock of winding 2 relative to winding 1 is therefore
# 1 for `lag` and 11 for `lead` when winding 1 has the higher (or an equal)
# rated voltage, and the reverse when winding 2 has the higher one. Equal
# connections give clock 0 for every value. Any other shape or value, or a
# mixed pair without rated voltages, has no source clock here.
function _dss_leadlag_source_clock(conns, leadlag, v_refs=nothing)
    length(conns) == 2 && all(in(("wye", "delta")), conns) || return nothing
    conns[1] == conns[2] && return 0
    clock = leadlag in ("lag", "ansi") ? 1 : leadlag in ("lead", "euro") ? 11 : nothing
    clock === nothing && return nothing
    v_refs isa AbstractVector && length(v_refs) == 2 &&
        all(v -> v isa Real && isfinite(v) && v > 0, v_refs) || return nothing
    v_refs[2] > v_refs[1] ? 12 - clock : clock
end

# Rated winding voltages of a PowerIO transformer item, or `nothing` entries
# where the source gives none.
_dss_winding_v_refs(item) = [let v = get(w, "v_ref", nothing)
    v isa Real ? Float64(v) : nothing end for w in item.windings]

"""
    _apply_dss_leadlag_clock!(net, dn)

Give a converted two-winding wye–delta unit the clock its OpenDSS `leadlag`
sets. PowerIO writes every such unit with the clock-1 coupling. OpenDSS
refers `leadlag` to the higher-voltage winding, so the clock from winding 1 to
winding 2 is 11 for `leadlag=lead` (or `euro`) on a step-down unit and for
`lag` (or `ansi`) on a step-up unit: wye phase `k` couples to the delta coil
between terminals `k` and `k−1`. That is the clock-1 coupling with
the second and third phase terminals exchanged on both sides, so this pass
exchanges them, together with each per-terminal `i_max` entry, and keeps the
change only if [`transformer_phase_relation`](@ref) then reports clock 11. A
unit whose deck gives no `leadlag` takes the OpenDSS default, `lag`, so a
step-up unit without it is repaired too. The repair is recorded in
`_meta["powerio_intake_repairs"]` with `leadlag_source` `authored` or
`opendss_default`, and for an authored value the leadlag check that follows
reports the unit as verified.
"""
function _apply_dss_leadlag_clock!(net, dn)
    xfmr = get(net, "transformer", nothing)
    xfmr isa AbstractDict || return net
    repairs = get!(get!(net, "_meta", Dict{String,Any}()), "powerio_intake_repairs", Dict{String,Any}[])
    labels = _neutral_labels(net)
    for item in dn.data.transformers
        raw = _powerio_extra(item, "leadlag")
        # PowerIO keeps leadlag only when the deck states it; OpenDSS's
        # default is lag, which sets clock 11 on a step-up unit.
        leadlag = raw === nothing ? "lag" : lowercase(strip(string(raw)))
        conns = [lowercase(string(get(w, "conn", ""))) for w in item.windings]
        phases = try Int(item.phases) catch; nothing end
        phases == 3 && _dss_leadlag_source_clock(conns, leadlag, _dss_winding_v_refs(item)) == 11 || continue
        name = lowercase(strip(string(item.name)))
        target = nothing
        for subtype in ("wye_delta", "delta_wye")
            x = get(get(xfmr, subtype, Dict()), name, nothing)
            x isa AbstractDict && (target = (subtype, x))
        end
        target === nothing && continue
        subtype, x = target
        transformer_phase_relation(net, subtype, x)["clock"] == 1 || continue
        before = Dict{String,Any}(k => deepcopy(x[k]) for k in
            ("terminal_map_from", "terminal_map_to", "i_max_from", "i_max_to") if haskey(x, k))
        for side in ("from", "to")
            tm = x["terminal_map_$side"]
            ph = _phase_positions(tm, labels)
            length(ph) == 3 || throw(ArgumentError(
                "transformer $name: leadlag=$leadlag needs three phase terminals on each side"))
            perm = collect(eachindex(tm)); perm[ph[2]], perm[ph[3]] = ph[3], ph[2]
            x["terminal_map_$side"] = tm[perm]
            lim = get(x, "i_max_$side", nothing)
            lim isa AbstractVector && length(lim) == length(tm) && (x["i_max_$side"] = lim[perm])
        end
        if transformer_phase_relation(net, subtype, x)["clock"] != 11
            merge!(x, before)
            continue
        end
        push!(repairs, Dict{String,Any}("component" => "transformer.$subtype.$name",
            "rule" => "dss_leadlag_clock_11_by_phase_exchange", "leadlag" => leadlag,
            "leadlag_source" => raw === nothing ? "opendss_default" : "authored",
            "before" => before,
            "after" => Dict{String,Any}(k => deepcopy(x[k]) for k in keys(before))))
    end
    isempty(repairs) && delete!(net["_meta"], "powerio_intake_repairs")
    net
end

"""
Compare each authored OpenDSS `leadlag` against the converted transformer's
ideal phase relation. The source clock comes from the source winding
connections and `leadlag`; the target clock comes from
[`transformer_phase_relation`](@ref) on the converted model, after
`_apply_dss_leadlag_clock!` has given clock-11 units their phase exchange. A
remaining disagreement is recorded as `known_mismatch`.
"""
function _dss_leadlag_records(dn, net)
    records = Dict{String,Any}[]
    for item in dn.data.transformers
        raw = _powerio_extra(item, "leadlag")
        raw === nothing && continue
        name = lowercase(strip(string(item.name)))
        leadlag = lowercase(strip(string(raw)))
        windings = collect(item.windings)
        conns = [lowercase(string(get(w, "conn", ""))) for w in windings]
        phases = try Int(item.phases) catch; nothing end
        source_clock = phases == 3 ? _dss_leadlag_source_clock(conns, leadlag, _dss_winding_v_refs(item)) : nothing
        record = Dict{String,Any}(
            "scope" => _powerio_scope("transformer", name),
            "leadlag" => leadlag, "source_connections" => conns,
            "source_clock" => source_clock, "target_clock" => nothing,
            "target_subtype" => nothing,
            "representation" => "retained_source_only",
            "knowledge_ids" => ["PSK-000006"])
        push!(records, record)
        if phases == 3 && length(conns) == 2 && conns[1] == conns[2] && source_clock == 0
            record["status"] = "not_applicable"
            record["reason"] = "leadlag_has_no_effect_on_equal_winding_connections"
            continue
        end
        if source_clock === nothing
            record["status"] = "indeterminate"
            record["reason"] = leadlag in ("lag", "ansi", "lead", "euro") ?
                "transformer_shape_outside_measured_leadlag_domain" : "unrecognized_leadlag_value"
            continue
        end
        target = nothing
        for (subtype, group) in get(net, "transformer", Dict())
            group isa AbstractDict && haskey(group, name) && (target = (subtype, group[name]))
        end
        source_bus1 = lowercase(string(get(windings[1], "bus", "")))
        if target === nothing || !(target[2] isa AbstractDict) ||
           lowercase(string(get(target[2], "bus_from", ""))) != source_bus1
            record["status"] = "indeterminate"
            record["reason"] = "converted_transformer_or_winding_order_not_identified"
            continue
        end
        record["target_subtype"] = target[1]
        relation = transformer_phase_relation(net, target[1], target[2])
        record["target_clock"] = relation["clock"]
        if relation["status"] != "known"
            record["status"] = "indeterminate"
            record["reason"] = "converted_phase_relation_" * string(relation["status"])
        elseif relation["clock"] == source_clock
            record["status"] = "verified"
            record["reason"] = "converted_clock_matches_source_leadlag"
        else
            record["status"] = "known_mismatch"
            record["reason"] = "converted_clock_differs_from_source_leadlag"
        end
    end
    records
end

"""Retain normalized source semantics that have no active BMOPF field."""
function _powerio_source_semantics(dn; leadlag_records=Dict{String,Any}[],
                                   second_coils=Dict{String,String}())
    transformer_phase = deepcopy(leadlag_records)
    load_thresholds = Dict{String,Any}[]
    for item in dn.data.loads
        law = hasproperty(item, :voltage_model) ? item.voltage_model : nothing
        typed = law isa AbstractDict && get(law, "model", "") in ("bounded_zip", "bounded_exponential")
        vmin = _powerio_float(typed ? get(law, "v_min_pu", nothing) : _powerio_extra(item, "vminpu"))
        vmax = _powerio_float(typed ? get(law, "v_max_pu", nothing) : _powerio_extra(item, "vmaxpu"))
        (vmin === nothing && vmax === nothing) && continue
        status = if vmin !== nothing && vmax !== nothing && vmin <= vmax
            "observed_ordered"
        elseif vmin === nothing || vmax === nothing
            "observed_incomplete"
        else
            "observed_inverted"
        end
        # One record per imported load: an open-delta load has two.
        name = lowercase(string(getproperty(item, :name)))
        ids = haskey(second_coils, name) ? (name, second_coils[name]) : (name,)
        for id in ids
            push!(load_thresholds, Dict{String,Any}(
                "scope" => _powerio_scope("load", id),
                "vminpu" => vmin,
                "vmaxpu" => vmax,
                "origin" => typed ? "powerio_typed_voltage_model" : "source_extras",
                "typed_voltage_model" => typed ? JSON3.read(JSON3.write(law), Dict{String,Any}) : nothing,
                "status" => status,
                "interpretation" => "load_voltage_behavior_threshold_not_bus_bound",
            ))
        end
    end
    source_models = Dict{String,Any}[]
    for item in dn.data.sources
        raw_model = _powerio_extra(item, "model")
        raw_model === nothing && continue
        model = lowercase(strip(string(raw_model)))
        push!(source_models, Dict{String,Any}(
            "scope" => _powerio_scope("source", getproperty(item, :name)),
            "model" => model,
            "status" => model == "ideal" ?
                "represented_as_fixed_voltage_boundary" : "unmapped_source_model",
            "target" => model == "ideal" ?
                "voltage_source.v_magnitude/v_angle" : "unmapped",
        ))
    end
    return Dict{String,Any}(
        "transformer_phase_relations" => transformer_phase,
        "load_voltage_thresholds" => load_thresholds,
        "voltage_source_models" => source_models,
    )
end

"""
    powerio_source_behavior_contract(net; plan_auxiliary_constraints = false)

Return the explicit, non-mutating contract for source-side voltage-behavior
metadata retained by `from_dss`. OpenDSS `vminpu`/`vmaxpu` values describe a
load law's voltage-behavior domain; they are not silently promoted to BMOPF
bus bounds. The returned records expose enough topology and nominal-voltage
context for a caller or domain plugin to construct an auxiliary diagnostic
problem deliberately.

When `plan_auxiliary_constraints=true`, the same records are returned as
candidate terminal-voltage-ratio constraints. This is a plan only: no JuMP or
BMOPF model is modified and no constraint is active in the original model.
"""
function powerio_source_behavior_contract(
    net::AbstractDict;
    plan_auxiliary_constraints::Bool = false,
)
    meta = get(net, "_meta", get(net, :_meta, Dict{Any,Any}()))
    meta isa AbstractDict || (meta = Dict{Any,Any}())
    semantics = get(meta, "powerio_source_semantics",
                    get(meta, :powerio_source_semantics, Dict{Any,Any}()))
    semantics isa AbstractDict || (semantics = Dict{Any,Any}())
    raw_thresholds = get(semantics, "load_voltage_thresholds",
                         get(semantics, :load_voltage_thresholds, Any[]))
    thresholds = raw_thresholds isa AbstractVector ? raw_thresholds : Any[]
    loads = get(net, "load", get(net, :load, Dict{Any,Any}()))
    loads isa AbstractDict || (loads = Dict{Any,Any}())
    observations = Dict{String,Any}[]
    candidates = Dict{String,Any}[]
    eligible_count = 0
    for raw in thresholds
        raw isa AbstractDict || continue
        scope = string(get(raw, "scope", get(raw, :scope, "")))
        parts = split(scope, ":"; limit = 2)
        load_id = length(parts) == 2 ? lowercase(strip(parts[2])) : ""
        load = get(loads, load_id, get(loads, Symbol(load_id), nothing))
        load = load isa AbstractDict ? load : Dict{Any,Any}()
        status = string(get(raw, "status", get(raw, :status, "unknown")))
        vmin = get(raw, "vminpu", get(raw, :vminpu, nothing))
        vmax = get(raw, "vmaxpu", get(raw, :vmaxpu, nothing))
        bus = get(load, "bus", get(load, :bus, nothing))
        terminal_map = get(load, "terminal_map", get(load, :terminal_map, Any[]))
        nominal_voltage = get(load, "v_nom", get(load, :v_nom, Any[]))
        ordered = status == "observed_ordered" && bus !== nothing &&
            terminal_map isa AbstractVector && !isempty(terminal_map) &&
            nominal_voltage isa AbstractVector && !isempty(nominal_voltage)
        ordered && (eligible_count += 1)
        observation = Dict{String,Any}(
            "scope" => scope,
            "load" => load_id,
            "bus" => bus,
            "terminal_map" => terminal_map,
            "nominal_voltage" => nominal_voltage,
            "vminpu" => vmin,
            "vmaxpu" => vmax,
            "status" => status,
            "interpretation" => "load_voltage_behavior_threshold_not_bus_bound",
            "constraint_candidate_status" => ordered ?
                "eligible_terminal_voltage_ratio_candidate" :
                "requires_load_and_terminal_alignment",
        )
        push!(observations, observation)
        plan_auxiliary_constraints || continue
        push!(candidates, Dict{String,Any}(
            "scope" => scope,
            "load" => load_id,
            "bus" => bus,
            "terminal_map" => terminal_map,
            "nominal_voltage" => nominal_voltage,
            "vminpu" => vmin,
            "vmaxpu" => vmax,
            "status" => ordered ? "candidate" : "not_ready",
            "constraint_family" => "load_terminal_voltage_ratio_bounds",
            "constraint_form" => "vminpu <= abs(V_terminal) / v_nom <= vmaxpu",
            "active_in_original_model" => false,
            "materialization" => "not_materialized",
        ))
    end
    source_models = get(semantics, "voltage_source_models",
                         get(semantics, :voltage_source_models, Any[]))
    source_models = source_models isa AbstractVector ? source_models : Any[]
    return Dict{String,Any}(
        "contract_version" => "powerio_source_behavior/v1",
        "mutation_policy" => "non_mutating",
        "constraint_policy" => plan_auxiliary_constraints ?
            "candidate_plan" : "observation_only",
        "source_semantics_available" => !isempty(observations) || !isempty(source_models),
        "active_constraints_added" => false,
        "load_voltage_behavior" => observations,
        "auxiliary_constraint_candidates" => candidates,
        "threshold_observation_count" => length(observations),
        "eligible_candidate_count" => eligible_count,
        "voltage_source_models" => source_models,
    )
end

"""
Demonstrate that an OpenDSS load `pf` actually reached the converted load, by
reproducing it: BMOPF carries no power factor, so the only evidence that `pf`
was honored is `q_nom` standing in the ratio `pf` prescribes to `p_nom`. A
weaker "both vectors are finite" test would be satisfied by every converted
load whether or not `pf` was read, which is exactly the silent fidelity gap the
ledger exists to rule out. Magnitudes only: the lead/lag sign convention is the
parser's, and a sign flip is not evidence that `pf` was ignored.
"""
function _powerio_pf_is_demonstrated(raw_pf, converted::AbstractDict)::Bool
    pf = _powerio_float(raw_pf)
    (pf === nothing || abs(pf) > 1.0) && return false
    p_nom = get(converted, "p_nom", nothing)
    q_nom = get(converted, "q_nom", nothing)
    (p_nom isa AbstractVector && q_nom isa AbstractVector) || return false
    (isempty(p_nom) || length(p_nom) != length(q_nom)) && return false
    tan_phi = tan(acos(abs(pf)))
    for (p_raw, q_raw) in zip(p_nom, q_nom)
        p = _powerio_float(p_raw)
        q = _powerio_float(q_raw)
        (p === nothing || q === nothing) && return false
        expected = abs(p) * tan_phi
        isapprox(abs(q), expected; rtol = 1e-6, atol = 1e-6 * (1.0 + abs(p))) ||
            return false
    end
    return true
end

# A load law as one component (active or reactive) of one coil sees it: either
# ZIP fractions `(Z, I, P)` or, for an exponent other than 0, 1 and 2, `(γ,)`.
# Equal laws have equal values here whichever BMOPF `model` spells them.
_exponent_law(γ) = γ == 0 ? (0.0, 0.0, 1.0) : γ == 1 ? (0.0, 1.0, 0.0) :
                   γ == 2 ? (1.0, 0.0, 0.0) : (Float64(γ),)

function _bmopf_component_law(load, component::Symbol, k::Int)
    model = get(load, "model", "constant_power")
    model == "constant_power" && return _exponent_law(0)
    model == "constant_current" && return _exponent_law(1)
    model == "constant_impedance" && return _exponent_law(2)
    function coefficient(field)
        value = get(load, field, nothing)
        value isa AbstractVector || return _powerio_float(value)
        k <= length(value) ? _powerio_float(value[k]) : nothing
    end
    if model == "zip"
        prefix = component === :p ? "alpha" : "beta"
        law = Tuple(coefficient("$(prefix)_$part") for part in ("z", "i", "p"))
        return any(isnothing, law) ? nothing : law
    elseif model == "exponential"
        γ = coefficient(component === :p ? "gamma_p" : "gamma_q")
        return γ === nothing ? nothing : _exponent_law(γ)
    end
    nothing
end

# OpenDSS load models whose law the model number fixes, as exponents of the coil
# voltage in per unit of the load's kV: P ∝ |v|^γ_p and Q ∝ |v|^γ_q, inside the
# vminpu/vmaxpu band. Checked against OpenDSS off nominal voltage in
# test/dss_load_models_opendss_tests.jl.
const _DSS_LOAD_MODEL_EXPONENTS = Dict(
    1 => (0, 0),   # constant P and Q
    2 => (2, 2),   # constant impedance
    3 => (0, 2),   # constant P, quadratic Q
    5 => (1, 1),   # constant current magnitude
    6 => (0, 0),   # constant P, fixed Q
    7 => (0, 2),   # constant P, fixed-impedance Q
)

# Inside the vminpu/vmaxpu band, OpenDSS models 6 and 7 differ from 1 and 3 only
# in that a load shape or LoadMult scales their P and leaves their Q alone.
_dss_load_has_fixed_q(item) = _powerio_float(_powerio_extra(item, "model")) in (6, 7)

function _load_shape_scales_q(load)
    series = get(load, "time_series", nothing)
    series isa AbstractDict && haskey(series, "q_nom")
end

"""
The seven numbers of an OpenDSS `ZIPV` array, or `nothing` if it cannot be read:
`(Z, I, P)` for P, then for Q, then the cutoff voltage in per unit. OpenDSS reads
an array of six numbers as one with no cutoff.
"""
function _dss_zipv(item)
    raw = _powerio_extra(item, "zipv")
    raw === nothing && return nothing
    values = raw isa AbstractVector ? _powerio_float.(raw) :
        _powerio_float.(split(string(raw), c -> isspace(c) || c in ",()[]{}\"'"; keepempty=false))
    length(values) in (6, 7) && !any(isnothing, values) || return nothing
    length(values) == 7 ? Float64.(values) : Float64[values; 0.0]
end

"""
The laws `(p, q)` an OpenDSS load follows on coil `k`, in the form of
[`_bmopf_component_law`](@ref), or `nothing` when no BMOPF law represents the
source load. That is the case for an unknown model number, and for model 8 with
any positive cutoff voltage: OpenDSS disconnects the load between `vlowpu` and
the cutoff.
"""
function _dss_load_laws(item, k::Int)
    model = _powerio_float(_powerio_extra(item, "model"))
    model === nothing && return nothing
    exponents = get(_DSS_LOAD_MODEL_EXPONENTS, model, nothing)
    exponents === nothing || return _exponent_law.(exponents)
    if model == 4   # CVRwatts/CVRvars, which PowerIO carries in its typed law
        law = hasproperty(item, :voltage_model) ? item.voltage_model : nothing
        law isa AbstractDict || return nothing
        gammas = map(("gamma_p", "gamma_q")) do field
            values = get(law, field, nothing)
            values isa AbstractVector && k <= length(values) ? _powerio_float(values[k]) : nothing
        end
        return any(isnothing, gammas) ? nothing : _exponent_law.(gammas)
    elseif model == 8
        zipv = _dss_zipv(item)
        (zipv === nothing || zipv[7] > 0) && return nothing
        return (Tuple(zipv[1:3]), Tuple(zipv[4:6]))
    end
    nothing
end

# Per-coil nominal powers and positive nominal voltages, aligned with each other.
function _load_has_aligned_nominals(load)
    p, q, v = (get(load, field, nothing) for field in ("p_nom", "q_nom", "v_nom"))
    all(x -> x isa AbstractVector, (p, q, v)) || return false
    !isempty(p) && length(p) == length(q) == length(v) &&
        all(x -> x isa Real && isfinite(x) && x > 0, v)
end

"""
Whether the converted `load` has the law of the OpenDSS load `item`, as that law
is inside the `vminpu`/`vmaxpu` band. The change of law outside the band is not
part of the comparison. A `ZIPV` cutoff voltage is: a load that has one is never
reproduced, even if the cutoff lies below `vminpu`. A load whose model keeps Q
fixed is not reproduced either if a load shape scales its Q. Coil 1 of `load`
is coil `first_coil` of `item`.
"""
function _reproduces_dss_load_model(item, load, first_coil::Int=1)
    _load_has_aligned_nominals(load) || return false
    _dss_load_has_fixed_q(item) && _load_shape_scales_q(load) && return false
    all(eachindex(load["p_nom"])) do k
        laws = _dss_load_laws(item, first_coil + k - 1)
        laws !== nothing && laws[1] == _bmopf_component_law(load, :p, k) &&
            laws[2] == _bmopf_component_law(load, :q, k)
    end
end

# PowerIO (checked with 0.12.7) applies a load shape to P and Q of every load.
# OpenDSS does not apply it to Q for models 6 and 7, with or without a `qmult`.
function _restore_dss_fixed_reactive_power!(net, dn, repairs, second_coils)
    for item in dn.data.loads, (name, load, _) in _dss_load_records(net, item, second_coils)
        _dss_load_has_fixed_q(item) && _load_shape_scales_q(load) || continue
        removed = pop!(load["time_series"], "q_nom")
        isempty(load["time_series"]) && delete!(load, "time_series")
        push!(repairs, Dict{String,Any}("component" => "load.$name",
            "rule" => "dss_load_shape_leaves_fixed_reactive_power",
            "removed_q_nom_series" => removed))
    end
    net
end

# PowerIO (checked with 0.12.7) emits OpenDSS load model 7 as constant power.
# The law is constant P with constant-impedance Q, which a ZIP load represents.
# A load already emitted with that law, in any spelling, is left alone.
function _restore_dss_load_model_7!(net, dn, repairs, second_coils)
    for item in dn.data.loads, (name, load, k) in _dss_load_records(net, item, second_coils)
        _powerio_float(_powerio_extra(item, "model")) == 7 || continue
        _reproduces_dss_load_model(item, load, k) && continue
        _load_has_aligned_nominals(load) || throw(ArgumentError(
            "DSS model-7 load $name lacks aligned powers and positive nominal coil voltages"))
        emitted = get(load, "model", "constant_power")
        delete!(load, "gamma_p"); delete!(load, "gamma_q")
        load["model"] = "zip"
        count = length(load["p_nom"])
        for (field, value) in (("alpha_z", 0.0), ("alpha_i", 0.0), ("alpha_p", 1.0),
                               ("beta_z", 1.0), ("beta_i", 0.0), ("beta_p", 0.0))
            load[field] = fill(value, count)
        end
        push!(repairs, Dict{String,Any}("component" => "load.$name",
            "rule" => "dss_load_model_7_constant_impedance_reactive_power",
            "emitted_model" => emitted, "restored_model" => "zip"))
    end
    net
end

# OpenDSS states the nominal (`basekv`) and the set-point (`pu`) of a Vsource
# separately; `v_magnitude` is their product. Keep the nominal as `v_declared` on
# the source's bus. PowerIO gives it per phase, whatever the number of phases.
# Sources that state different nominals for one bus declare none.
function _declare_dss_source_nominals!(net, dn)
    nominals = Dict{String,Vector{Float64}}()
    for item in dn.data.sources
        kv = _powerio_float(_powerio_extra(item, "nominal_phase_kv"))
        source = get(_table(net, "voltage_source"), lowercase(string(item.name)), nothing)
        source isa AbstractDict && kv !== nothing && isfinite(kv) && kv > 0 || continue
        setpoint = _source_setpoint(source)
        nominal = 1000 * kv
        # At pu = 1 the two are one number: keep the rounding of `v_magnitude`.
        setpoint !== nothing && isapprox(setpoint, nominal) && (nominal = setpoint)
        push!(get!(() -> Float64[], nominals, source["bus"]), nominal)
    end
    for (bus, values) in nominals
        all(isapprox(first(values)), values) || continue
        haskey(net["bus"], bus) && (net["bus"][bus]["v_declared"] = first(values))
    end
end

# Validate static CVR emission (#333) and reconstruct source-declared winding
# resistance (#356) from PowerIO's public IR. Neither changes BMOPF JSON intake.
function _restore_dss_intake_fidelity!(net, dn, second_coils=Dict{String,String}())
    repairs = Dict{String,Any}[]
    _restore_dss_fixed_reactive_power!(net, dn, repairs, second_coils)
    _restore_dss_load_model_7!(net, dn, repairs, second_coils)
    for item in dn.data.loads
        _powerio_float(_powerio_extra(item, "model")) == 4.0 || continue
        name = lowercase(string(item.name))
        records = _dss_load_records(net, item, second_coils)
        isempty(records) && throw(ArgumentError("DSS CVR load $name has no explicit target"))
        curve = _powerio_extra(item, "cvrcurve")
        (curve === nothing || lowercase(strip(string(curve))) in ("", "none")) ||
            throw(ArgumentError("DSS CVR load $name has a time-varying CVRcurve; a static exponential import is inapplicable"))
        # PowerIO 0.11.7 carries CVR exponents in the typed voltage law and
        # emits them correctly. Validate the explicit source-to-load mapping;
        # never replace a typed exponent with a default from absent extras.
        law = hasproperty(item, :voltage_model) ? item.voltage_model : nothing
        law isa AbstractDict && get(law, "model", "") in ("exponential", "bounded_exponential") ||
            throw(ArgumentError("DSS CVR load $name lacks a typed static exponential law"))
        for (_, load, _) in records
            count = length(get(load, "p_nom", []))
            vnom = get(load, "v_nom", [])
            count > 0 && length(get(load, "q_nom", [])) == count &&
                vnom isa AbstractVector && length(vnom) == count &&
                all(v -> v isa Real && isfinite(v) && v > 0, vnom) ||
                throw(ArgumentError("DSS CVR load $name lacks aligned powers and positive nominal coil voltages"))
            get(load, "model", "") == "exponential" ||
                throw(ArgumentError("DSS CVR load $name was not emitted as exponential"))
        end
        count = sum(length(load["p_nom"]) for (_, load, _) in records)
        for field in ("gamma_p", "gamma_q")
            values = get(law, field, nothing)
            values isa AbstractVector && length(values) == count &&
                all(v -> v isa Real && isfinite(v), values) ||
                throw(ArgumentError("DSS CVR load $name has invalid typed $field"))
            reduce(vcat, [get(load, field, []) for (_, load, _) in records]) == values ||
                throw(ArgumentError("DSS CVR load $name lost its typed $field on emission"))
        end
    end
    targets = get(get(net, "transformer", Dict()), "n_winding", Dict())
    for item in dn.data.transformers
        name = lowercase(string(item.name))
        target = get(targets, name, nothing)
        target isa AbstractDict || continue
        source = item.windings; windings = get(target, "windings", [])
        length(source) == length(windings) ||
            throw(ArgumentError("DSS transformer $name winding correspondence is incomplete"))
        phases = Int(item.phases)
        phases in (1,3) || throw(ArgumentError("DSS transformer $name resistance recovery supports one or three phases"))
        base = Float64(source[1].s_rating)
        isfinite(base) && base > 0 || throw(ArgumentError("DSS transformer $name has no positive first-winding power base"))
        for (k, (sw, tw)) in enumerate(zip(source, windings))
            # Winding array order and bus identity are explicit source mappings.
            lowercase(string(sw.bus)) == tw["bus"] ||
                throw(ArgumentError("DSS transformer $name winding $k bus correspondence is ambiguous"))
            conn = lowercase(string(sw.conn))
            conn in ("wye", "delta") || throw(ArgumentError("Unsupported DSS winding connection $conn"))
            voltage = Float64(sw.v_ref)
            coil = phases == 3 && conn == "wye" ? voltage / sqrt(3) : voltage
            percent = Float64(sw.r_pct)
            isfinite(coil) && coil > 0 && isfinite(percent) && percent >= 0 ||
                throw(ArgumentError("Invalid DSS winding voltage or resistance on $name winding $k"))
            resistance = percent / 100 * phases * coil^2 / base
            isfinite(resistance) || throw(ArgumentError("DSS winding resistance overflows on $name winding $k"))
            old = get(tw, "r_winding", nothing)
            if old === nothing || !isapprox(old, resistance; rtol=1e-12, atol=0)
                tw["r_winding"] = resistance
                push!(repairs, Dict("component"=>"transformer.n_winding.$name", "winding"=>k,
                    "rule"=>"dss_resistance_first_winding_power_base", "source_r_pct"=>percent,
                    "source_coil_voltage_V"=>coil, "source_power_base_VA"=>base,
                    "emitted_ohm"=>old, "restored_ohm"=>resistance))
            end
        end
    end
    isempty(repairs) || append!(get!(get!(net, "_meta", Dict{String,Any}()),
        "powerio_intake_repairs", Dict{String,Any}[]), repairs)
    net
end

"""Record source fields that are demonstrably represented by BMOPF fields."""
function _powerio_bmopf_field_mapping(dn, net; diagnostics=nothing,
                                      leadlag_records=Dict{String,Any}[],
                                      enabled_scopes=String[],
                                      line_rating_scopes=String[],
                                      second_coils=Dict{String,String}(),
                                      ordered=(capacitors=Dict{String,Float64}(),
                                               loads=Set{String}(), neutrals=Set{String}()))
    by_field = Dict{String,Any}()
    # `enabled` decides whether an element is in the network at all.
    isempty(enabled_scopes) || (by_field["enabled"] = Dict{String,Any}(
        "status" => "mapped",
        "target" => "presence of the component",
        "transform" => "opendss_disabled_equipment_excluded",
        "mapped_scopes" => sort!(unique(enabled_scopes))))
    # A stated `normamps` is `i_max`; an OpenDSS default is recorded, not imported.
    isempty(line_rating_scopes) || (by_field["normamps"] = Dict{String,Any}(
        "status" => "mapped_with_contract",
        "target" => "line.i_max/linecode.i_max;_meta.opendss_line_ratings",
        "transform" => "opendss_stated_normal_rating_to_per_conductor_limit",
        "mapped_scopes" => sort!(unique(line_rating_scopes)),
        "reason" => "opendss_default_rating_is_recorded_and_not_imported_as_a_limit"))
    # leadlag counts as represented only where the converted clock was checked
    # against the source clock (or leadlag cannot act on the connection pair).
    leadlag_scopes = String[r["scope"] for r in leadlag_records
                            if r["status"] in ("verified", "not_applicable")]
    isempty(leadlag_scopes) || (by_field["leadlag"] = Dict{String,Any}(
        "status" => "mapped_with_verification",
        "target" => "transformer winding incidence (ideal clock)",
        "transform" => "opendss_leadlag_checked_against_converted_clock",
        "mapped_scopes" => sort!(unique(leadlag_scopes)),
        "knowledge_ids" => ["PSK-000006"]))
    # A field of an open-delta load is mapped if both of its records carry it.
    load_records(item) = _dss_load_records(net, item, second_coils)
    for (field, target, transform) in (
        ("kv", "load.v_nom", "kV_to_volts"),
        ("phases", "load.terminal_map/configuration", "source_phase_count_to_terminal_structure"),
        # PowerIO 0.9 drops `pf` from the BMOPF output (BMOPF has no power
        # factor field), so without a record here it would be classified by the
        # catch-all "unrecognized field stays blocking" rule — even though the
        # information is fully carried, as q_nom.
        ("pf", "load.p_nom/q_nom", "active_power_and_power_factor_to_reactive_power"),
    )
        scopes = String[]
        for item in dn.data.loads
            raw = _powerio_extra(item, field)
            raw === nothing && continue
            records = load_records(item)
            isempty(records) && continue
            all(records) do (_, converted, _)
                if field == "kv"
                    vals = get(converted, "v_nom", nothing)
                    vals isa AbstractVector && !isempty(vals) &&
                        all(value -> value isa Real && isfinite(Float64(value)), vals)
                elseif field == "phases"
                    haskey(converted, "terminal_map") && haskey(converted, "configuration")
                else
                    _powerio_pf_is_demonstrated(raw, converted)
                end
            end || continue
            push!(scopes, _powerio_scope("load", item.name))
        end
        isempty(scopes) || (by_field[field] = Dict{String,Any}(
            "status" => "mapped",
            "target" => target,
            "transform" => transform,
            "mapped_scopes" => sort!(unique(scopes)),
        ))
    end
    # OpenDSS vminpu/vmaxpu are load-law validity/behavior thresholds, not
    # network-wide voltage bounds. Preserve them through the explicit source
    # behavior contract instead of either dropping them or silently adding
    # constraints to the production BMOPF model.
    for field in ("vminpu", "vmaxpu")
        scopes = String[]
        for item in dn.data.loads
            _powerio_float(_powerio_extra(item, field)) === nothing && continue
            isempty(load_records(item)) && continue
            push!(scopes, _powerio_scope("load", item.name))
        end
        isempty(scopes) || (by_field[field] = Dict{String,Any}(
            "status" => "mapped_with_contract",
            "target" => "_meta.powerio_source_semantics.load_voltage_thresholds",
            "transform" => "source_load_voltage_behavior_threshold_contract",
            "mapped_scopes" => sort!(unique(scopes)),
            "impact" => "physical_or_operating_point",
            "physical_readiness_blocking" => false,
            "reason" => "preserved_as_load_behavior_contract_not_bus_voltage_bound",
            "active_in_original_model" => false,
        ))
    end
    for (field, target, transform) in (
        ("model", "load.model", "opendss_load_model_to_bmopf_model"),
        ("cvrwatts", "load.gamma_p", "dss_static_cvr_active_exponent"),
        ("cvrvars", "load.gamma_q", "dss_static_cvr_reactive_exponent"),
        ("zipv", "load.model/alpha_z/alpha_i/alpha_p/beta_z/beta_i/beta_p",
            "opendss_zipv_to_bmopf_zip_parameters"),
    )
        scopes = String[]
        for item in dn.data.loads
            _powerio_extra(item, field) === nothing && continue
            records = load_records(item)
            isempty(records) && continue
            all(records) do (_, converted, k)
                if field == "model"
                    _reproduces_dss_load_model(item, converted, k)
                elseif field in ("cvrwatts", "cvrvars")
                    key = field == "cvrwatts" ? "gamma_p" : "gamma_q"
                    get(converted, "model", "") == "exponential" &&
                        all(==(_powerio_float(_powerio_extra(item, field))), get(converted, key, []))
                else
                    # Only model 8 reads ZIPV; on any other load it has no
                    # effect, so nothing is lost.
                    _powerio_float(_powerio_extra(item, "model")) != 8 ||
                        _reproduces_dss_load_model(item, converted, k)
                end
            end || continue
            push!(scopes, _powerio_scope("load", item.name))
        end
        isempty(scopes) || (by_field[field] = Dict{String,Any}(
            "status" => "mapped",
            "target" => target,
            "transform" => transform,
            "mapped_scopes" => sort!(unique(scopes)),
        ))
    end
    shunt_net = Dict(lowercase(id) => record for (id, record) in get(net, "shunt", Dict{String,Any}()))
    rated_shunts = [item for item in dn.data.shunts
                    if _dss_shunt_has_rated_admittance(item, get(shunt_net, lowercase(string(item.name)), nothing),
                                                    get(ordered.capacitors, lowercase(string(item.name)), nothing))]
    for field in ("kv", "kvar", "phases", _DSS_CAPACITOR_STEP_FIELDS...)
        scopes = String[_powerio_scope("shunt", item.name) for item in rated_shunts
                        if _powerio_extra(item, field) !== nothing]
        isempty(scopes) && continue
        entry = get!(by_field, field, Dict{String,Any}("status" => "mapped",
            "target" => "", "transform" => "", "mapped_scopes" => String[]))
        join_text(old, new) = isempty(old) ? new : "$old;$new"
        entry["target"] = join_text(entry["target"], "shunt.B_i_j")
        entry["transform"] = join_text(entry["transform"], "rated_reactive_power_and_voltage_to_susceptance")
        entry["mapped_scopes"] = sort!(unique(vcat(entry["mapped_scopes"], scopes)))
    end
    for (fields, names, target, transform) in (
        (_DSS_LOAD_ALLOCATION_FIELDS, ordered.loads, "load.p_nom/q_nom",
            "transformer_rating_and_allocation_factor_to_power"),
        (_DSS_LOAD_NEUTRAL_FIELDS, ordered.neutrals, "load", "no_effect_on_this_load"))
        for field in fields
            scopes = String[_powerio_scope("load", item.name) for item in dn.data.loads
                            if lowercase(string(item.name)) in names &&
                               _powerio_extra(item, field) !== nothing]
            isempty(scopes) || (by_field[field] = Dict{String,Any}("status" => "mapped",
                "target" => target, "transform" => transform, "mapped_scopes" => sort!(unique(scopes))))
        end
    end
    source_net = get(net, "voltage_source", Dict{String,Any}())
    source_net isa AbstractDict || (source_net = Dict{String,Any}())
    source_model_scopes = String[]
    for item in dn.data.sources
        lowercase(string(_powerio_extra(item, "model"))) == "ideal" || continue
        name = lowercase(string(getproperty(item, :name)))
        converted = get(source_net, name, nothing)
        converted isa AbstractDict || continue
        values = (get(converted, "v_magnitude", nothing), get(converted, "v_angle", nothing))
        all(value -> value isa AbstractVector && !isempty(value) &&
            all(entry -> entry isa Real && isfinite(Float64(entry)), value), values) || continue
        push!(source_model_scopes, _powerio_scope("source", name))
    end
    if !isempty(source_model_scopes)
        if haskey(by_field, "model")
            entry = by_field["model"]
            entry["status"] = "mapped_with_contract"
            entry["target"] *= ";voltage_source.v_magnitude/v_angle"
            entry["transform"] *= ";source_model_ideal_to_fixed_voltage_boundary"
            entry["mapped_scopes"] =
                sort!(unique(vcat(entry["mapped_scopes"], source_model_scopes)))
        else
            by_field["model"] = Dict{String,Any}(
                "status" => "mapped_with_contract",
                "target" => "voltage_source.v_magnitude/v_angle",
                "transform" => "source_model_ideal_to_fixed_voltage_boundary",
                "mapped_scopes" => sort!(unique(source_model_scopes)),
            )
        end
    end
    for (field, target, transform) in (
        ("angle", "voltage_source.v_angle", "source_angle_with_phase_sequence"),
        ("basekv", "voltage_source.v_magnitude;bus.v_declared", "line_to_neutral_voltage_conversion"),
    )
        scopes = String[]
        for item in dn.data.sources
            _powerio_extra(item, field) === nothing && continue
            name = lowercase(string(getproperty(item, :name)))
            converted = get(source_net, name, nothing)
            converted isa AbstractDict || continue
            target_key = field == "angle" ? "v_angle" : "v_magnitude"
            values = get(converted, target_key, nothing)
            values isa AbstractVector && !isempty(values) || continue
            all(value -> value isa Real && isfinite(Float64(value)), values) || continue
            push!(scopes, _powerio_scope("source", name))
        end
        isempty(scopes) || (by_field[field] = Dict{String,Any}(
            "status" => "mapped_with_transform",
            "target" => target,
            "transform" => transform,
            "mapped_scopes" => sort!(unique(scopes)),
        ))
    end
    # Every conversion warning gets a ledger entry, including fields that are
    # intentionally not represented. This prevents the absence of a mapping
    # record from being mistaken for a completed mapping.
    meta = get(net, "_meta", Dict{String,Any}())
    warnings = meta isa AbstractDict ? get(meta, "powerio_warnings", Any[]) : Any[]
    warnings isa AbstractVector || (warnings = Any[warnings])
    warning_scopes = Dict{String,Vector{String}}()
    unclassified = String[]
    truncated = false
    for (position, message) in enumerate(warnings)
        text = String(message)
        diagnostic = diagnostics !== nothing && position <= length(diagnostics) ?
            diagnostics[position] : nothing
        details = diagnostic !== nothing && hasproperty(diagnostic, :details) ?
            diagnostic.details : nothing
        if diagnostic !== nothing && diagnostic.code == "EMIT.BMOPF.FIELD_DROPPED" &&
           details isa AbstractDict && haskey(details, "field")
            field = String(details["field"])
            elements = get(details, "elements", Any[])
            scopes = get!(warning_scopes, field, String[])
            for element in elements
                # Element locators precede the colon in single-element messages.
                push!(scopes, _powerio_warning_scope(string(element, ": field")))
            end
            incomplete = get(details, "elements_truncated", false) ||
                get(details, "count", length(elements)) != length(elements)
            if incomplete || isempty(elements)
                truncated = true
                push!(scopes, "unknown:unattributed")
            end
            continue
        end
        if diagnostic !== nothing && diagnostic.code == "EMIT.BMOPF.TRANSFORMER_EXTRA_DROPPED" &&
           details isa AbstractDict && haskey(details,"field")
            field = String(details["field"])
            scope = _powerio_warning_scope(text)
            push!(get!(warning_scopes,field,String[]),scope)
            continue
        end
        if diagnostic !== nothing && diagnostic.code != "EMIT.BMOPF.FIELD_DROPPED"
            push!(unclassified, text)
            continue
        end
        if occursin("warning list truncated at", text)
            truncated = true
            continue
        end
        match_result = match(r"`([^`]+)`", text)
        if isnothing(match_result)
            push!(unclassified, text)
            continue
        end
        field = String(match_result.captures[1])
        push!(get!(warning_scopes, field, String[]), _powerio_warning_scope(text))
    end
    # From 0.12.8 PowerIO splits open-delta loads and names the record it wrote;
    # the ledger names the source element. Before that a warning cannot name a
    # second coil, only a disabled load whose name the coil took over.
    source_scope = Dict(_powerio_scope("load", coil) => _powerio_scope("load", name)
                        for (name, coil) in second_coils if _dss_state_resolved(dn))
    for scopes in values(warning_scopes)
        replace!(scope -> get(source_scope, scope, scope), scopes)
    end
    # PowerIO does not report `emergamps`, which it writes to the limit that
    # `normamps` takes here.
    ratings = get(meta, "opendss_line_ratings", nothing)
    ratings isa AbstractDict && !isempty(ratings["emergency"]) &&
        (warning_scopes["emergamps"] =
            [_powerio_scope("line", id) for id in keys(ratings["emergency"])])
    # A field dropped from an element that is not in the network is no gap in
    # it. A scope an enabled element shares (a capacitor and a reactor of one
    # name) stays.
    excluded_scopes = _dss_excluded_scopes(net, dn)
    for (field, scopes) in warning_scopes
        field == "enabled" || filter!(!in(excluded_scopes), scopes)
    end
    filter!(p -> !isempty(p.second), warning_scopes)
    classified = length(warnings) - length(unclassified) -
        count(message -> occursin("warning list truncated at", String(message)), warnings)
    # A ledger that cannot read all of its own input must not present an empty
    # `unmapped_fields`: that is indistinguishable from a clean conversion. The
    # warning text comes from PowerIO, so both a truncated list and a reformatted
    # message have to surface as a status here, not as silently perfect fidelity.
    warning_status = truncated ? "truncated_upstream" :
        isempty(warnings) ? "no_warnings" :
        classified == 0 ? "unrecognized_warning_format" :
        isempty(unclassified) ? "parsed" : "partially_classified"
    if warning_status in ("truncated_upstream", "unrecognized_warning_format")
        @warn "from_dss: the source field ledger on " *
              "net[\"_meta\"][\"powerio_source_mapping\"] is incomplete " *
              "($(warning_status)); its unmapped_fields under-reports what the " *
              "conversion dropped and must not be read as a fidelity proof"
    end

    unmapped_fields = String[]
    blocking_unmapped_fields = String[]
    # Reconcile the demonstrated mapping against the source footprint. Every
    # record ends up with the same keys, so a consumer never has to know
    # whether a warning happened to fire for the field it is reading:
    #   mapped_scopes   where the mapping was demonstrated on the output
    #   warned_scopes   where the source carried the field and PowerIO dropped it
    #   unmapped_scopes warned minus mapped — the actual fidelity gap
    #   scopes          the union: the field's full source footprint
    for field in sort!(union(collect(keys(by_field)), collect(keys(warning_scopes))))
        entry = get!(by_field, field) do
            Dict{String,Any}(
                "status" => "unmapped",
                "target" => "unmapped",
                "transform" => "none",
                "mapped_scopes" => String[],
            )
        end
        mapped_scopes = sort!(unique(String[string(scope) for scope in
            get(entry, "mapped_scopes", String[])]))
        warned_scopes = sort!(unique(get(warning_scopes, field, String[])))
        missing_scopes = sort!(setdiff(warned_scopes, mapped_scopes))
        entry["mapped_scopes"] = mapped_scopes
        entry["warned_scopes"] = warned_scopes
        entry["unmapped_scopes"] = missing_scopes
        entry["scopes"] = sort!(union(mapped_scopes, warned_scopes))
        entry["scope_count"] = length(entry["scopes"])
        if isempty(missing_scopes)
            # Contract-backed records carry their own classification; only fill
            # in the ones that have none.
            get!(entry, "impact", "represented")
            get!(entry, "physical_readiness_blocking", false)
            get!(entry, "reason", "mapping_covers_every_source_scope")
            continue
        end
        policy = _powerio_mapping_policy(field, missing_scopes)
        entry["status"] = isempty(mapped_scopes) ? "unmapped" : "partially_mapped"
        entry["impact"] = policy.impact
        entry["physical_readiness_blocking"] = policy.blocking
        entry["reason"] = isempty(mapped_scopes) ? policy.reason :
            "mapping_covers_some_source_scopes_but_not_all"
        push!(unmapped_fields, field)
        policy.blocking && push!(blocking_unmapped_fields, field)
    end
    fields = sort!(collect(keys(by_field)))
    mapped_fields = sort!([field for field in fields if
        get(get(by_field, field, Dict()), "status", "unmapped") in
            ("mapped", "mapped_with_transform", "mapped_with_contract",
             "mapped_with_verification")])
    return Dict{String,Any}(
        "fields" => mapped_fields,
        "unmapped_fields" => unmapped_fields,
        "blocking_unmapped_fields" => blocking_unmapped_fields,
        # Whole elements the deck has and the network lacks (`class.name`).
        "blocking_dropped_elements" => _dss_dropped_names(net),
        # A caller gating on `blocking_unmapped_fields` must read these too:
        # they say whether the field ledger saw the whole warning list.
        "warning_status" => warning_status,
        "warnings_seen" => length(warnings),
        "warnings_classified" => classified,
        "warnings_truncated_upstream" => truncated,
        "unclassified_warnings" => unclassified,
        "by_field" => by_field,
    )
end

"""
    from_dss(path::AbstractString; name=nothing) -> Dict{String,Any}

Parse an OpenDSS Master file directly to a BMOPF network dict using
[PowerIO.jl](https://github.com/eigenergy/PowerIO.jl).

This is the recommended path for reading OpenDSS networks: the Rust parser
(bound in-process by PowerIO.jl) parses a typed module and explicitly emits the
BMOPF 0.1.0 profile with diagnosed extension relocations. Conversion diagnostics remain separate from
schema validation and numerical validation against OpenDSS. Source metadata
is read through a generation-2 PowerIO IR snapshot for the conversion audit.

OpenDSS identifiers are case-insensitive but case-preserving, whereas BMOPF
keys are matched exactly. To reconcile the two, every identifier and every
reference to one (bus names, linecodes, component ids) is **case-folded to
lower case** on ingest, so references resolve regardless of the casing each
OpenDSS statement happened to use.

OpenDSS numeric terminal names (`"1"`, `"2"`, `"3"`, `"4"`) are remapped to
the task-force convention (`"a"`, `"b"`, `"c"`, `"n"`). Materialized node-0
returns remain distinct as perfectly grounded `"n_ref"` terminals; per-bus
`neutral_terminal` prefers the conductor neutral `"n"` when both are present.

# Arguments
- `path`: path to the OpenDSS Master.dss file (or any .dss entry point)
- `name`: optional network name string set on `net["name"]` after parsing.
  Defaults to the relative path of the Master file from the working directory.
- `frequency`: optional system frequency [Hz] override. By default the base
  frequency PowerIO parsed from the DSS circuit (`Set DefaultBaseFreq`, which
  itself defaults to 60 Hz in OpenDSS) is captured into `net["meta"]["frequency"]`.
  Pass this to override it — e.g. when the source file relied on a base
  frequency the deck never stated, or you know the intended value. The chosen
  value and its source (`"powerio"` or `"override"`) are recorded on
  `net["_meta"]["frequency_source"]`. The frequency is **never** used to
  rescale impedances (there is no OpenDSS-style base-frequency scaling in
  BMOPF); it is metadata that makes the case self-contained and feeds the
  cross-object consistency checks (`W.DOM.FREQUENCY_MISMATCH`).

- `findings`: optional `Vector{Finding}` to append the conversion's findings to
  (the same pattern the analysis passes follow). The findings are recorded on
  the network on success. A wrapped PowerIO failure appends available reader
  and failure diagnostic classes once before throwing, preserving existing
  entries. Failure Findings include the source path, conversion stage, and
  ungrouped upstream evidence; missing component targets are not inferred from
  message text. No entries are fabricated when PowerIO supplies no diagnostics.

# Two-phase delta loads
A load with `phases=2 conn=delta` has two coils on three conductors, which no
BMOPF load configuration represents. It becomes two `SINGLE_PHASE` loads, `x` and
`x__coil2`, reported by `I.PROV.DSS_OPEN_DELTA_SPLIT`. A coil connected outside
the load's voltage band raises `W.PROV.DSS_COIL_OUTSIDE_VOLTAGE_BAND`. Two-phase
delta generators and PVSystems raise `E.PROV.DSS_OPEN_DELTA_UNSUPPORTED`.

# Line ratings
`i_max` is the continuous rating `normamps`, per conductor. A line built from
wire data (`geometry`, or `spacing` with `wires`) gets the rating of each
conductor's own wire, where OpenDSS reports that of the first conductor;
`_meta["opendss_line_ratings"]["conductors"]` records both. A line without a
stated `normamps` gets no `i_max`: the OpenDSS default (400 A) is not imported.
The emergency rating `emergamps` is recorded in `_meta["opendss_line_ratings"]`
and not enforced. A line that states only `emergamps` raises
`W.PROV.DSS_EMERGENCY_RATING_ONLY`. A conductor whose wire has no rating gets
one from another conductor and raises `W.PROV.DSS_CONDUCTOR_RATING_ASSUMED`.

# Elements that are not imported
An element of the deck that BMOPF has no record for, such as a series capacitor or
an `Isource`, is missing from the network and raises `E.PROV.DSS_ELEMENT_DROPPED`.
`_meta["opendss_dropped_elements"]` lists these elements. A reactor given by `R`
and `X` without `bus2` is an impedance to earth and imports as a shunt. See
[Elements that are not imported](@ref dropped-elements).

# Disabled equipment
An element the deck disables is left out, as OpenDSS leaves it out of its
solution. The import warns, records the elements in
`_meta["opendss_equipment_state"]`, and reports `W.PROV.DSS_DISABLED_EXCLUDED`.
When the output of a PowerIO release before 0.12.8 does not settle an element's
state, the import assumes one and reports `W.PROV.DSS_STATE_UNCERTAIN`. See
[Disabled equipment](@ref disabled-equipment).

# Conversion findings
PowerIO reports every piece of information that cannot be represented in BMOPF
JSON (e.g. shunt admittance, load shape time series, RegControl OLTC taps).
Two views of the same list are recorded on the returned dict:

- `_meta["powerio_warnings"]` — every diagnostic verbatim, as its
  `CODE: message` line, untruncated and ungrouped.
- `_meta["powerio_diagnostics"]` — the same diagnostics folded into one record
  per `(code, severity, component type)` class, which
  [`powerio_findings`](@ref) reads back as [`Finding`](@ref)s and
  [`analyze`](@ref) reports alongside every other finding.

# Errors
- [`DSSConversionError`](@ref) if PowerIO raises `PowerIOError` during parsing
  or BMOPF emission. The original exception is `err.cause`; its stable code,
  message and failure diagnostics are unchanged. Reader diagnostics captured
  before emission are retained separately. For unresolved geometry,
  `err.cause.code == "BUILD.DIST.ELECTRICAL_INCOMPLETE"`. No partial or
  substituted-impedance network is returned. A two-phase delta load that repeats
  a node fails with `err.cause.code == "EMIT.BMOPF.OPEN_DELTA_INVALID"`; with
  PowerIO 0.12.7 and earlier this package raises that error itself.
- `ArgumentError` if the DSS file does not exist.
- `ErrorException` if PowerIO produces no output (parse failure or schema error).
Other exceptions, including package audit/normalization errors, propagate
unchanged; the wrapper is limited to the named PowerIO parse/emit boundaries.

# Example
```julia
net = from_dss(joinpath(pkgdir(BMOPFTools), "test", "data", "pf_comparison", "pf_1ph_line.dss"))
report = analyze(net)
render(report, stdout)
```
"""
function from_dss(path::AbstractString;
                  name::Union{AbstractString,Nothing}=nothing,
                  frequency::Union{Real,Nothing}=nothing,
                  findings::Union{Vector{Finding},Nothing}=nothing)::Dict{String,Any}

    abspath_dss = abspath(path)
    isfile(abspath_dss) || throw(ArgumentError("DSS file not found: $abspath_dss"))

    # PowerIO parses to a MulticonductorNetwork handle, then emits BMOPF JSON
    # plus a list of fidelity-loss warnings.
    module_ = _with_dss_conversion_evidence(
        () -> PowerIO.parse(abspath_dss), abspath_dss, :parse; findings)
    module_ isa PowerIO.PioModule{PowerIO.MulticonductorNetwork} ||
        throw(ArgumentError("OpenDSS input must contain a multiconductor network"))
    dn = _powerio_audit_input(module_)
    emission = _with_dss_conversion_evidence(
        () -> PowerIO.emit(module_, "bmopf-json"), abspath_dss, :emit,
        module_.diagnostics; findings)
    json_raw = emission.text
    diagnostics = vcat(module_.diagnostics, emission.diagnostics)
    warnings_list = _powerio_diagnostic_line.(diagnostics)

    if isempty(json_raw)
        throw(ErrorException("PowerIO produced no output for $path"))
    end

    raw = JSON3.read(json_raw, Dict{String,Any})
    _powerio_bmopf_to_draft!(raw)
    source_metadata = _powerio_source_metadata(dn)
    enabled_scopes = _dss_enabled_scopes(dn)
    # From here on `dn` holds the enabled elements only.
    dn = _exclude_disabled_dss_equipment!(raw, dn)
    _import_dss_untyped_elements!(raw, dn, diagnostics)
    # After the exclusion: a disabled load need not be a valid open delta, and
    # does not take the name of a second coil.
    second_coils = _with_dss_conversion_evidence(
        () -> _split_dss_open_delta_loads!(raw, dn), abspath_dss, :emit,
        module_.diagnostics; findings)
    net = _postprocess(raw, _DEFAULT_TERMINAL_ALIASES)
    _canonicalize_identifiers!(net)
    grounded_references = Dict(
        lowercase(string(b.id)) => String.(b.grounded) for b in dn.data.buses)
    _resolve_ibr_node_zero!(net, grounded_references)
    _remap_opendss_terminals!(net; grounded_references)
    _limit_pv_to_available_power!(net)
    _recover_center_tap_legs!(net, dn)
    _normalize_transformer_no_load_shunts!(net, dn)
    _restore_dss_two_winding_resistance!(net, dn)
    _normalize_transformer_secondary_taps!(net, dn)
    _restore_dss_intake_fidelity!(net, dn, second_coils)
    ordered = _restore_dss_ordered_properties!(net, dn, abspath_dss, second_coils)
    _declare_dss_source_nominals!(net, dn)

    # n_ref is a perfectly grounded winding/source return, not a physical
    # earth wire. It remains separate from the conductor neutral n.
    # from_dss knows the mapping it just applied, so this is declared
    # rather than left to be inferred downstream (W.CONV.TERMINAL_ROLES_INFERRED).
    # PowerIO's own BMOPF export already carries a `terminal_conventions` block
    # keyed to ITS pre-remap numeric terminal names (e.g. phase=["1","2","4"],
    # neutral=[]) — stale the instant `_remap_opendss_terminals!` renames every
    # terminal to a/b/c/n. Discard it before recomputing, or `_terminal_roles`
    # treats the stale numeric block as authoritative (`get!` never overwrites an
    # existing key) and every a/b/c/n bus resolves to an empty neutral set.
    delete!(net, "terminal_conventions")
    net["terminal_conventions"] = _terminal_conventions_dict(net)
    _lift_transformer_neutral_grounding!(net)

    # Record the conversion's fidelity losses both ways: verbatim lines for
    # provenance, and the diagnostic records that `powerio_findings` reads back
    # as Findings. Identifiers are folded to lower case above, so the records
    # name their components the way the rest of the dict does.
    net["_meta"] = get(net, "_meta", Dict{String,Any}())
    net["_meta"]["powerio_warnings"] = collect(String, warnings_list)
    net["_meta"]["powerio_diagnostic_details"] =
        _powerio_diagnostic_to_dict.(diagnostics)
    net["_meta"]["powerio_diagnostics"] =
        _powerio_diagnostic_records(diagnostics; fold_ids=true)
    net["_meta"]["powerio_source"]   = abspath_dss
    net["_meta"]["powerio_source_metadata"] = source_metadata
    _apply_dss_leadlag_clock!(net, dn)
    leadlag_records = _dss_leadlag_records(dn, net)
    line_rating_scopes = _import_dss_line_ratings!(net, dn)
    source_mapping = _powerio_bmopf_field_mapping(dn, net; diagnostics=diagnostics,
                                                  leadlag_records=leadlag_records,
                                                  enabled_scopes=enabled_scopes,
                                                  line_rating_scopes=line_rating_scopes,
                                                  second_coils=second_coils,
                                                  ordered=ordered)
    net["_meta"]["powerio_source_mapped_fields"] = source_mapping["fields"]
    net["_meta"]["powerio_source_mapping"] = source_mapping
    net["_meta"]["powerio_source_semantics"] = _powerio_source_semantics(
        dn; leadlag_records=leadlag_records, second_coils=second_coils)
    _record_dss_open_deltas!(net, dn, second_coils)
    findings === nothing || append!(findings, powerio_findings(net))
    state_findings = _dss_equipment_state_findings(net)
    findings === nothing || append!(findings, state_findings)
    dropped_findings = _dss_dropped_element_findings(net)
    findings === nothing || append!(findings, dropped_findings)
    open_delta_findings = _dss_open_delta_findings(net)
    findings === nothing || append!(findings, open_delta_findings)
    line_rating_findings = _dss_line_rating_findings(net)
    findings === nothing || append!(findings, line_rating_findings)
    for f in vcat(state_findings, dropped_findings, open_delta_findings, line_rating_findings)
        f.severity == INFO || @warn "from_dss: $(f.code): $(f.message)"
    end

    # Capture the system frequency PowerIO parsed from the DSS circuit
    # (OpenDSS `Set DefaultBaseFreq`, itself defaulting to 60 Hz), or the
    # caller's override. OpenDSS files carry no explicit frequency very
    # often, so preserving it here keeps the case self-contained. Never used
    # to rescale — it is metadata that also feeds the frequency-consistency
    # checks. If PowerIO cannot report a base frequency, fall back silently
    # to the override or leave meta.frequency unset.
    f_powerio = try
        Float64(dn.network.base_frequency)
    catch
        nothing
    end
    f_chosen = frequency !== nothing ? Float64(frequency) : f_powerio
    if f_chosen !== nothing && f_chosen > 0
        meta = get!(net, "meta", Dict{String,Any}())
        meta["frequency"] = f_chosen
        net["_meta"]["frequency_source"] =
            frequency !== nothing ? "override" : "powerio"
        if frequency !== nothing && f_powerio !== nothing &&
           !isapprox(f_chosen, f_powerio; rtol=1e-9)
            net["_meta"]["frequency_powerio"] = f_powerio
            @warn "from_dss: overriding the parsed base frequency " *
                  "($(f_powerio) Hz) with $(f_chosen) Hz. Impedances are NOT " *
                  "rescaled — ensure the source matrices correspond to " *
                  "$(f_chosen) Hz."
        end
    end
    if !isempty(warnings_list)
        # One preview line per diagnostic class rather than the first five of a
        # list whose head is often five near-identical dropped fields.
        records = net["_meta"]["powerio_diagnostics"]
        preview = join(("$(r["code"]): $(r["message"])" for r in records), "\n  ")
        @warn "from_dss: $(length(warnings_list)) parsing and conversion diagnostic record(s) " *
              "in $(length(records)) class(es) " *
              "(full list on net[\"_meta\"][\"powerio_warnings\"]):\n  " * preview
    end
    if !isnothing(name)
        net["name"] = name
    elseif !haskey(net, "name") || isempty(get(net, "name", ""))
        net["name"] = relpath(abspath_dss)
    end

    net
end

"""
    powerio_version() -> String

Return the version of the PowerIO.jl package backing [`from_dss`](@ref),
e.g. `"PowerIO.jl 0.7.2"`. Useful for pinning test expectations and bug reports.
"""
function powerio_version()::String
    string("PowerIO.jl ", pkgversion(PowerIO))
end

# ---------------------------------------------------------------------------
# Internal helpers
# ---------------------------------------------------------------------------

# Top-level component collections whose KEYS are OpenDSS identifiers.
const _ID_COLLECTIONS = ("bus", "linecode", "line", "switch", "load",
                         "generator", "voltage_source", "shunt", "ibr",
                         "capacitor")

"""
    _canonicalize_identifiers!(net)

Case-fold every OpenDSS-sourced identifier (and every reference to one) to lower
case, so that references resolve under BMOPF's exact-match keys regardless of the
casing each OpenDSS statement used. OpenDSS identifiers are unique up to case, so
folding only reunites references to the same object — it never merges distinct
objects. If two keys in a collection do fold to the same value (which valid
OpenDSS cannot produce), an `ErrorException` is raised rather than silently
dropping one.

Folded: the keys of the component collections in `_ID_COLLECTIONS` and the
transformer subtype entries; the reference fields `bus`, `bus_from`, `bus_to`,
and `linecode`. Terminal names/maps are handled separately by
[`_remap_opendss_terminals!`](@ref).
"""
function _canonicalize_identifiers!(net::Dict{String,Any})
    fold = lowercase
    collisions = String[]

    foldkeys! = (parent, key) -> begin
        coll = get(parent, key, nothing)
        coll isa Dict || return
        folded = Dict{String,Any}()
        for (id, v) in coll
            fid = fold(string(id))
            haskey(folded, fid) &&
                push!(collisions, "$key: '$id' collides with another id as '$fid'")
            folded[fid] = v
        end
        parent[key] = folded
    end

    foldref! = (comp, k) ->
        (v = get(comp, k, nothing); v isa AbstractString && (comp[k] = fold(v)))

    # 1. Collection keys
    for k in _ID_COLLECTIONS
        foldkeys!(net, k)
    end
    xfmr = get(net, "transformer", nothing)
    if xfmr isa Dict
        for (subtype, sub) in xfmr
            sub isa Dict && foldkeys!(xfmr, subtype)
        end
    end

    # 2. Reference fields
    for ct in ("load", "generator", "voltage_source", "shunt", "ibr", "capacitor")
        for (_, c) in get(net, ct, Dict())
            c isa Dict && foldref!(c, "bus")
        end
    end
    for (_, c) in get(net, "line", Dict())
        c isa Dict || continue
        foldref!(c, "bus_from"); foldref!(c, "bus_to"); foldref!(c, "linecode")
    end
    for (_, c) in get(net, "switch", Dict())
        c isa Dict || continue
        foldref!(c, "bus_from"); foldref!(c, "bus_to")
    end
    if xfmr isa Dict
        for (subtype, sub) in xfmr
            sub isa Dict || continue
            for (_, c) in sub
                c isa Dict || continue
                foldref!(c, "bus_from"); foldref!(c, "bus_to")
                # Winding-list (n_winding) transformers reference their buses via
                # windings[i].bus, which the bus_from/bus_to fold does not reach.
                if subtype in WINDING_LIST_SUBTYPES
                    for w in (ws = get(c, "windings", nothing); ws isa AbstractVector ? ws : ())
                        w isa AbstractDict && foldref!(w, "bus")
                    end
                end
            end
        end
    end

    isempty(collisions) || throw(ErrorException(
        "from_dss: case-folding identifiers produced collisions (OpenDSS " *
        "identifiers must be unique up to case):\n  " * join(collisions, "\n  ")))
    return net
end

"""
    _resolve_ibr_node_zero!(net, grounded_references)

Replace node `"0"` in an IBR's `terminal_map` with the terminal PowerIO
materialized for node 0 at that bus. PowerIO does this for loads, generators and
windings, but leaves `"0"`, which no bus declares, in the map of a `PVSystem`.
`grounded_references` maps each bus id to the source IR's grounded terminal
names. A bus without exactly one such terminal is left alone, and integrity
reports the unknown terminal.
"""
function _resolve_ibr_node_zero!(net::Dict{String,Any}, grounded_references)
    for (_, ibr) in get(net, "ibr", Dict())
        ibr isa AbstractDict || continue
        tm = get(ibr, "terminal_map", nothing)
        tm isa AbstractVector && any(t -> string(t) == "0", tm) || continue
        refs = get(grounded_references, string(get(ibr, "bus", "")), String[])
        length(refs) == 1 || continue
        ibr["terminal_map"] = [string(t) == "0" ? only(refs) : string(t) for t in tm]
    end
    return net
end

"""
    _limit_pv_to_available_power!(net)

Lower the `p_max` of each imported PV IBR to its share of `p_avail`. PowerIO
writes the panel rating (`Pmpp`, less any `%Pmpp` limit) to `p_max` and the
power at the deck's irradiance to `p_avail`. The solvers enforce `p_max` only, so
without this a unit at half irradiance could be dispatched at its full rating.
A `p_max` already below the available power is kept. The coil shares are those of
[`_ibr_p_avail_per_coil`](@ref), and `_meta.opendss_pv_available_power` records
the original bound of every unit changed.
"""
function _limit_pv_to_available_power!(net::Dict{String,Any})
    changed = Dict{String,Any}()
    for (id, ibr) in get(net, "ibr", Dict())
        ibr isa AbstractDict && get(ibr, "prime_mover", nothing) == "PV" || continue
        available, p_max = get(ibr, "p_avail", nothing), get(ibr, "p_max", nothing)
        _pf_finite(available) && available >= 0 || continue
        p_max isa AbstractVector && !isempty(p_max) && all(_pf_finite, p_max) || continue
        limited = min.(p_max, _ibr_p_avail_per_coil(ibr, length(p_max)))
        # Shares that differ from the bound by rounding only are not a change.
        all(isapprox.(limited, p_max)) && continue
        changed[id] = Dict{String,Any}("p_max_source" => copy(p_max))
        ibr["p_max"] = limited
    end
    isempty(changed) ||
        (get!(net, "_meta", Dict{String,Any}())["opendss_pv_available_power"] = changed)
    return net
end

"""
    _remap_opendss_terminals!(net)

Remap the supported OpenDSS phase/neutral labels (`1/2/3 → a/b/c`, `4 → n`).
PowerIO's materialized node-0 terminal is obtained from the source IR grounded
terminal list and becomes a distinct `n_ref`, with its perfect grounding intact.
`n_ref` is a winding/source return to the mathematical reference, not a transported
neutral or earth wire. Maps, including n-winding maps, keep that
identity. `_meta.opendss_ground_references` records the explicit source mapping.
A grounded reference may be named 4, 5, or another number in the source IR; it
must never be identified by a fixed global `5 → n` substitution.

`grounded_references` maps each bus id to the source IR's grounded terminal
names. A further numbered node that is neither listed there nor perfectly
grounded, and that only transformer windings reach (the midpoint of a zig-zag
winding, for example), is an internal conductor: it keeps its node number, and
the rest of the bus is mapped as usual. A node another component also reaches
leaves the bus unmapped. When `grounded_references` is omitted, no `n_ref` is created: a
perfectly grounded `"4"` stays the conductor neutral `n`, and a bus carrying an
unexplained terminal (such as `"5"`) is left unmapped rather than guessed.
"""
function _remap_opendss_terminals!(net::Dict{String,Any}; grounded_references=nothing)
    rename_maps = Dict{String,Dict{String,String}}()
    reference_records = Dict{String,Any}()
    winding_only = _dss_winding_only_terminals(net)

    for (bus_id, bus) in get(net, "bus", Dict())
        bus isa Dict || continue
        names = get(bus, "terminal_names", nothing)
        names isa Vector || continue
        str_names = string.(names)

        # This adapter's phase/neutral naming domain remains 1/2/3/4. The
        # synthetic reference label is supplied by PowerIO, never guessed as 5.
        # Without the source IR there is no evidence of node 0, so no terminal
        # becomes n_ref (a grounded "4" is a grounded conductor neutral).
        refs = grounded_references === nothing ? String[] :
            String.(get(grounded_references,bus_id,String[]))
        # With the source IR, a further ungrounded node (5, 6, ...) that only
        # transformer windings touch (the midpoint of a zig-zag winding) is no
        # reference candidate: it is an internal conductor and keeps its node
        # number. A node a load, source, shunt, line or switch also reaches
        # (a second neutral, a separate earth wire) is not guessed: as without
        # the source IR, it leaves the bus unmapped.
        internal(n) = grounded_references !== nothing && !(n in refs) &&
            !(n in string.(get(bus,"perfectly_grounded_terminals",String[]))) &&
            all(isdigit, n) && n != "0" &&
            (bus_id, n) in winding_only
        all(n -> haskey(_DSS_TERMINAL_MAP,n) || n in refs || internal(n), str_names) || continue
        any(n -> n in ("1", "2", "3"), str_names) || continue
        length(refs) <= 1 || throw(ArgumentError("OpenDSS bus '$bus_id' has ambiguous materialized ground references"))

        rmap = Dict(n => n in refs ? _GROUNDED_REFERENCE_LABEL : get(_DSS_TERMINAL_MAP, n, n) for n in str_names)
        bus["terminal_names"] = unique(rmap[n] for n in str_names)
        delete!(bus,"neutral_terminal")
        "n" in values(rmap) ? (bus["neutral_terminal"]="n") :
            _GROUNDED_REFERENCE_LABEL in values(rmap) && (bus["neutral_terminal"]=_GROUNDED_REFERENCE_LABEL)
        g = get(bus,"perfectly_grounded_terminals",nothing)
        g isa AbstractVector && (bus["perfectly_grounded_terminals"] =
            unique(get(rmap,string(t),string(t)) for t in g))
        rename_maps[bus_id] = rmap
        isempty(refs) || (reference_records[bus_id] = Dict{String,Any}(
            "source_terminal"=>only(refs), "target_terminal"=>_GROUNDED_REFERENCE_LABEL,
            "source_node"=>"0", "perfectly_grounded"=>true,
            "physical_neutral_conductor"=>false))
    end

    isempty(rename_maps) && return

    _remap_terminal_maps!(net, rename_maps)

    if !isempty(reference_records)
        meta = get!(net, "_meta", Dict{String,Any}())
        meta["opendss_ground_references"] = Dict{String,Any}(
            "knowledge_ids"=>["PSK-000002"], "by_bus"=>reference_records,
            "status"=>"preserved_as_distinct_perfectly_grounded_returns")
    end
end

"""
    _dss_winding_only_terminals(net) -> Set{Tuple{String,String}}

The `(bus, terminal)` pairs that transformer windings reach and no other
component does: the candidates for an internal winding node such as a zig-zag
midpoint.
"""
function _dss_winding_only_terminals(net::Dict{String,Any})
    winding = Set{Tuple{String,String}}(); other = Set{Tuple{String,String}}()
    touch!(set, bus, tm) = tm isa AbstractVector &&
        foreach(t -> push!(set, (string(bus), string(t))), tm)
    for comp_type in ("load", "generator", "voltage_source", "shunt", "ibr", "capacitor")
        for (id, c) in get(net, comp_type, Dict())
            c isa AbstractDict || continue
            # PowerIO emits a unit's core branch as a `powerio_core_*` shunt
            # across its coil: part of the winding, not another component.
            core = comp_type == "shunt" && startswith(string(id), "powerio_core_")
            touch!(core ? winding : other, get(c, "bus", ""), get(c, "terminal_map", nothing))
        end
    end
    for comp_type in ("line", "switch"), (_, c) in get(net, comp_type, Dict())
        c isa AbstractDict || continue
        touch!(other, get(c, "bus_from", ""), get(c, "terminal_map_from", nothing))
        touch!(other, get(c, "bus_to", ""), get(c, "terminal_map_to", nothing))
    end
    for (_, sub) in get(net, "transformer", Dict())
        sub isa AbstractDict || continue
        for (_, c) in sub
            c isa AbstractDict || continue
            touch!(winding, get(c, "bus_from", ""), get(c, "terminal_map_from", nothing))
            touch!(winding, get(c, "bus_to", ""), get(c, "terminal_map_to", nothing))
            for w in (ws = get(c, "windings", nothing); ws isa AbstractVector ? ws : ())
                w isa AbstractDict && touch!(winding, get(w, "bus", ""), get(w, "terminal_map", nothing))
            end
        end
    end
    setdiff(winding, other)
end

function _remap_terminal_maps!(net::Dict{String,Any},
                               rename_maps::Dict{String,Dict{String,String}})
    # Single-bus components: load, generator, voltage_source, shunt, ibr, capacitor
    for comp_type in ("load", "generator", "voltage_source", "shunt", "ibr", "capacitor")
        for (_, comp) in get(net, comp_type, Dict())
            comp isa Dict || continue
            rmap = get(rename_maps, get(comp, "bus", ""), nothing)
            rmap === nothing && continue
            tmap = get(comp, "terminal_map", nothing)
            tmap isa Vector &&
                (comp["terminal_map"] = [get(rmap, string(t), string(t)) for t in tmap])
        end
    end

    # Two-bus components: line, switch
    for comp_type in ("line", "switch")
        for (_, comp) in get(net, comp_type, Dict())
            comp isa Dict || continue
            for (tmap_key, bus_key) in (("terminal_map_from", "bus_from"),
                                        ("terminal_map_to",   "bus_to"))
                rmap = get(rename_maps, get(comp, bus_key, ""), nothing)
                rmap === nothing && continue
                tmap = get(comp, tmap_key, nothing)
                tmap isa Vector &&
                    (comp[tmap_key] = [get(rmap, string(t), string(t)) for t in tmap])
            end
        end
    end

    # Transformers — nested by subtype
    xfmr = get(net, "transformer", nothing)
    xfmr isa Dict || return
    for (_, subdict) in xfmr
        subdict isa Dict || continue
        for (_, comp) in subdict
            comp isa Dict || continue
            # Two-bus subtypes: terminal_map_from / terminal_map_to.
            for (tmap_key, bus_key) in (("terminal_map_from", "bus_from"),
                                        ("terminal_map_to",   "bus_to"))
                rmap = get(rename_maps, get(comp, bus_key, ""), nothing)
                rmap === nothing && continue
                tmap = get(comp, tmap_key, nothing)
                tmap isa Vector &&
                    (comp[tmap_key] = [get(rmap, string(t), string(t)) for t in tmap])
            end
            # n_winding subtype: each winding carries its own `bus` + `terminal_map`.
            windings = get(comp, "windings", nothing)
            windings isa Vector || continue
            for w in windings
                w isa Dict || continue
                rmap = get(rename_maps, get(w, "bus", ""), nothing)
                rmap === nothing && continue
                tmap = get(w, "terminal_map", nothing)
                tmap isa Vector &&
                    (w["terminal_map"] = [get(rmap, string(t), string(t)) for t in tmap])
            end
        end
    end
end

const _NO_LOAD_SHUNT_SUBTYPES = ("center_tap", "single_phase", "wye_delta", "delta_wye")

# Source windings of each OpenDSS transformer, keyed by lower-case name.
function _dss_transformer_windings(dn)
    out = Dict{String,Vector{Any}}()
    for t in get(dn.data, :transformers, [])
        out[lowercase(string(t.name))] = collect(Any, get(t, :windings, []))
    end
    out
end

# PowerIO splits an OpenDSS multi-phase wye bank into records named `<name>_<k>`.
function _dss_source_windings(windings, id)
    w = get(windings, lowercase(id), nothing)
    w === nothing || return w
    m = match(r"^(.*)_\d+$", lowercase(id))
    m === nothing ? nothing : get(windings, m.captures[1], nothing)
end

_dss_winding_tap(w) = Float64(something(get(w, :tap, nothing), 1.0))

"""
    _recover_center_tap_legs!(net, dn)

Give each imported OpenDSS center-tap transformer its own second-leg impedance.

An OpenDSS split-phase unit is a single-phase, three-winding transformer whose
windings 2 and 3 share a bus and a center terminal (`t.1.4` and `t.4.2`). Its
leakage is the star equivalent of the pairwise short-circuit reactances,
`x₁ = (x₁₂ + x₁₃ − x₂₃)/2`, `x₂ = (x₁₂ + x₂₃ − x₁₃)/2` and
`x₃ = (x₁₃ + x₂₃ − x₁₂)/2`. These and the winding `%r` values are percentages
on the winding-1 power base, so the arm of winding `k` is
`(r_k + j·x_k)/100 · V_k²/S₁` ohms. The legs differ when `XHT ≠ XHL` or when
the two half-windings carry different `%r`.

PowerIO exports such a unit as a `center_tap` with the winding-2 impedance on
both legs, or, when `XHT ≠ XHL`, as an `n_winding` record. An `n_winding` coil
cannot be dotted at its second terminal, which winding 3 needs, so that record
is not the same transformer. This pass recomputes the star arms from the
source windings. It sets `r/x_series_to_2` when leg 2 differs from leg 1, and
turns the `n_winding` record back into a `center_tap` that uses PowerIO's
`center_tap` field mapping: neutral grounding from windings 1 and 2, tap
`t₁/t₂`, and the winding-2 core shunt, stamped across leg 1 and owned by the
`center_tap`.

It throws `ArgumentError` when a value PowerIO exported disagrees with the
source-derived one, because that would mean the conventions above have changed.
Units of any other shape are left alone.
"""
function _recover_center_tap_legs!(net::Dict{String,Any}, dn)
    xfmr = get(net, "transformer", nothing)
    xfmr isa Dict || return net
    for item in dn.data.transformers
        src = collect(get(item, :windings, []))
        length(src) == 3 && Int(get(item, :phases, 0)) == 1 || continue
        all(w -> lowercase(string(get(w, :conn, ""))) == "wye", src) || continue
        tm = [string.(collect(get(w, :terminal_map, []))) for w in src]
        all(t -> length(t) == 2, tm) || continue
        buses = [lowercase(string(get(w, :bus, ""))) for w in src]
        buses[2] == buses[3] && buses[1] != buses[2] || continue
        tm[2][2] == tm[3][1] && tm[2][1] != tm[3][2] || continue
        v = [Float64(get(w, :v_ref, NaN)) for w in src]
        v[2] == v[3] || continue
        xsc = Float64.(collect(get(item, :xsc_pct, [])))
        length(xsc) == 3 || continue
        name = lowercase(string(item.name))
        s1 = Float64(get(src[1], :s_rating, NaN))
        rp = [Float64(get(w, :r_pct, NaN)) for w in src]
        all(isfinite, vcat(v, xsc, rp, s1)) && s1 > 0 && all(>(0), v) || throw(ArgumentError(
            "DSS center-tap transformer $name has nonfinite or nonpositive winding data"))
        x12, x13, x23 = xsc
        xs = ((x12 + x13 - x23) / 2, (x12 + x23 - x13) / 2, (x13 + x23 - x12) / 2)
        arm(k) = complex(rp[k], xs[k]) / 100 * v[k]^2 / s1
        zh, z2, z3 = arm(1), arm(2), arm(3)
        agree(a, b) = isapprox(a, b; rtol=_CENTER_TAP_RECOVERY_RTOL)

        ct = get(get(xfmr, "center_tap", Dict()), name, nothing)
        nw = get(get(xfmr, "n_winding", Dict()), name, nothing)
        if ct isa Dict
            for (key, val) in (("r_series_from", real(zh)), ("x_series_from", imag(zh)),
                               ("r_series_to", real(z2)), ("x_series_to", imag(z2)))
                agree(Float64(get(ct, key, 0.0)), val) || throw(ArgumentError(
                    "transformer $name: exported $key $(get(ct, key, 0.0)) differs from the " *
                    "source-derived $val; the center-tap leg recovery assumptions no longer hold"))
            end
            z3 == z2 && continue
            ct["r_series_to_2"] = real(z3)
            ct["x_series_to_2"] = imag(z3)
        elseif nw isa Dict
            ws = get(nw, "windings", [])
            length(ws) == 3 && all(w -> w isa AbstractDict, ws) || continue
            wt = [string.(get(w, "terminal_map", String[])) for w in ws]
            all(t -> length(t) == 2, wt) && wt[2][2] == wt[3][1] || throw(ArgumentError(
                "transformer $name: exported n_winding terminals do not match its center-tap windings"))
            xsc_out = get(nw, "x_sc", Dict())
            agree(Float64(get(xsc_out, "1_2", NaN)), x12 / 100 * v[1]^2 / s1) || throw(ArgumentError(
                "transformer $name: exported x_sc 1_2 differs from the source-derived value; " *
                "the center-tap leg recovery assumptions no longer hold"))
            taps = _dss_winding_tap.(src)
            rec = Dict{String,Any}(
                "bus_from" => string(ws[1]["bus"]), "bus_to" => string(ws[2]["bus"]),
                "terminal_map_from" => wt[1], "terminal_map_to" => [wt[2][1], wt[2][2], wt[3][2]],
                "v_nom_from" => ws[1]["v_nom"], "v_nom_to" => ws[2]["v_nom"],
                "r_series_from" => real(zh), "x_series_from" => imag(zh),
                "r_series_to" => real(z2), "x_series_to" => imag(z2))
            z3 == z2 || (rec["r_series_to_2"] = real(z3); rec["x_series_to_2"] = imag(z3))
            haskey(nw, "s_rating") && (rec["s_rating"] = nw["s_rating"])
            taps[1] / taps[2] == 1.0 || (rec["tap"] = taps[1] / taps[2])
            for (k, side) in ((1, "from"), (2, "to")), f in ("r", "x")
                haskey(ws[k], "$(f)_neutral") && (rec["$(f)_neutral_$side"] = ws[k]["$(f)_neutral"])
            end
            delete!(xfmr["n_winding"], name)
            isempty(xfmr["n_winding"]) && delete!(xfmr, "n_winding")
            get!(xfmr, "center_tap", Dict{String,Any}())[name] = rec
            # Re-own the winding-2 core shunt. It was materialized before the
            # terminal remap, when the n_winding neutral was not yet
            # recognizable, so it grounds each terminal instead of spanning the
            # coil. Stamp it across leg 1, where a center_tap places it.
            records = get(get(net, "_meta", Dict()), "explicit_transformer_core_shunts", nothing)
            old = records isa AbstractDict ? pop!(records, "n_winding/$name", nothing) : nothing
            if old isa AbstractDict
                source = old["source"]
                get(source, "winding", 0) == 2 || throw(ArgumentError(
                    "transformer $name: center-tap core shunt is not on winding 2"))
                shunts = get!(net, "shunt", Dict{String,Any}())
                delete!(shunts, string(old["shunt_id"]))
                sid = "powerio_core_center_tap_$name"
                haskey(shunts, sid) && throw(ArgumentError("shunt $sid already exists"))
                g, b = Float64(source["g"]), Float64(source["b"])
                shunts[sid] = Dict{String,Any}("bus" => rec["bus_to"], "terminal_map" => copy(wt[2]),
                    "G_1_1" => g, "G_2_2" => g, "G_1_2" => -g, "G_2_1" => -g,
                    "B_1_1" => b, "B_2_2" => b, "B_1_2" => -b, "B_2_1" => -b)
                old["shunt_id"] = sid; old["subtype"] = "center_tap"
                records["center_tap/$name"] = old
            end
        end
    end
    net
end

# Source-derived and exported impedances come from the same percentages through
# different floating-point paths; agreement to a few ulps is expected.
const _CENTER_TAP_RECOVERY_RTOL = 1e-12

# The terminal OpenDSS grounds through a winding's `rneut`: the last conductor
# of a wye winding. A two-terminal wye winding is one coil whose return is its
# second terminal; a delta winding has no neutral, so `nothing`.
function _nw_rneut_terminal(w, tm::Vector{String})
    uppercase(string(get(w, "configuration", "WYE"))) == "WYE" || return nothing
    length(tm) == 2 && return tm[2]
    return last(_nw_phase_terminals(tm))
end

"""
    _lift_transformer_neutral_grounding!(net)

Give every imported winding-neutral grounding (OpenDSS `rneut`/`xneut`) a
form the builders model ([`_xfmr_neutral_grounding_issues`](@ref)):

- On an `n_winding` unit, a winding's `r/x_neutral` becomes an explicit
  network grounding at the winding's neutral terminal: a one-terminal shunt
  `y_n = 1/(R_n + jX_n)`, or for a zero impedance a perfectly grounded
  terminal. This is the same admittance OpenDSS adds to the neutral node, so
  the network is unchanged. A two-terminal wye winding is one coil, and
  OpenDSS stamps `rneut` on its second conductor, the coil's return (for
  `lv.1.4`, the neutral). On a delta winding, or a wye winding of three or
  more terminals without a neutral terminal, OpenDSS ignores `rneut`, and the
  fields are dropped.
- On a two-winding unit, fields on a side that cannot be grounded (the delta
  side, or a side without a shared neutral) are dropped, as OpenDSS ignores
  them there.

Each change is recorded in `_meta["powerio_intake_repairs"]`.
"""
function _lift_transformer_neutral_grounding!(net)
    xfmr = get(net, "transformer", nothing)
    xfmr isa AbstractDict || return net
    largs = _nlabel_args(_xfmr_neutral_labels(net))
    repairs = Dict{String,Any}[]
    for (subtype, sub) in xfmr
        sub isa AbstractDict || continue
        for (tid, x) in sub
            x isa AbstractDict || continue
            if subtype == "n_winding"
                for (k, w) in enumerate(get(x, "windings", []))
                    w isa AbstractDict && any(f -> haskey(w, f), ("r_neutral", "x_neutral")) || continue
                    before = Dict{String,Any}(f => w[f] for f in ("r_neutral", "x_neutral") if haskey(w, f))
                    rn = Float64(get(w, "r_neutral", 0.0)); xn = Float64(get(w, "x_neutral", 0.0))
                    delete!(w, "r_neutral"); delete!(w, "x_neutral")
                    tm = string.(get(w, "terminal_map", String[]))
                    nt = _nw_rneut_terminal(w, tm)
                    rec = Dict{String,Any}("component" => "transformer.n_winding.$tid",
                        "winding" => k, "before" => before)
                    if nt === nothing
                        rec["rule"] = "dss_rneut_dropped_no_neutral"
                    elseif rn == 0.0 && xn == 0.0
                        bus = net["bus"][string(w["bus"])]
                        pg = get!(bus, "perfectly_grounded_terminals", String[])
                        nt in pg || push!(pg, nt)
                        rec["rule"] = "dss_rneut_to_perfect_ground"
                        rec["after"] = Dict{String,Any}("bus" => string(w["bus"]), "terminal" => nt)
                    else
                        y = inv(complex(rn, xn))
                        shunts = get!(net, "shunt", Dict{String,Any}())
                        sid = "powerio_neutral_$(tid)_w$(k)"
                        haskey(shunts, sid) && throw(ArgumentError("shunt $sid already exists"))
                        shunts[sid] = Dict{String,Any}("bus" => string(w["bus"]),
                            "terminal_map" => [nt], "G_1_1" => real(y), "B_1_1" => imag(y))
                        rec["rule"] = "dss_rneut_to_grounding_shunt"
                        rec["after"] = Dict{String,Any}("shunt" => sid)
                    end
                    push!(repairs, rec)
                end
            else
                for issue in _xfmr_neutral_grounding_issues(x, subtype, largs...)
                    issue.reason === :unsupported_subtype && continue   # validation reports it
                    before = Dict{String,Any}(f => x[f] for f in issue.fields)
                    foreach(f -> delete!(x, f), issue.fields)
                    push!(repairs, Dict{String,Any}("component" => "transformer.$subtype.$tid",
                        "rule" => "dss_rneut_dropped_no_neutral", "side" => issue.side,
                        "before" => before))
                end
            end
        end
    end
    isempty(repairs) || append!(get!(get!(net, "_meta", Dict{String,Any}()),
                                     "powerio_intake_repairs", Dict{String,Any}[]), repairs)
    net
end

"""
    _restore_dss_two_winding_resistance!(net, dn)

Refer the winding resistances of each imported `delta_wye` and `wye_delta` unit to
the rating of winding 1.

OpenDSS takes `%r` of every winding, like `xhl`, in percent on the `kva` of
winding 1. The lumped resistance at the wye winding, of rated line-to-line voltage
`V`, is therefore `(r₁ + r₂)/100 · V²/S₁`. PowerIO (checked with 0.12.10) takes
each `%r` on the winding's own `kva` for these two subtypes, which differs if the
ratings do. It uses winding 1 for the others, and for the reactance of all.

Runs before [`_normalize_transformer_secondary_taps!`](@ref), which scales the
nominal-base values of both. Each change is recorded in
`_meta["powerio_intake_repairs"]`. Throws `ArgumentError` if the exported
resistance follows neither convention or is not lumped at the wye winding, because
then the conventions above have changed.
"""
function _restore_dss_two_winding_resistance!(net::Dict{String,Any}, dn)
    windings = _dss_transformer_windings(dn)
    repairs = Dict{String,Any}[]
    for (subtype, wye, delta) in (("delta_wye", "to", "from"), ("wye_delta", "from", "to")),
        (id, x) in get(get(net, "transformer", Dict()), subtype, Dict())
        source = _dss_source_windings(windings, string(id))
        source !== nothing && length(source) == 2 || continue
        ratings = [Float64(get(w, :s_rating, NaN)) for w in source]
        ratings[1] == ratings[2] && continue
        percent = [Float64(get(w, :r_pct, NaN)) for w in source]
        star = only(w for w in source if lowercase(string(w.conn)) == "wye")
        v = Float64(star.v_ref)
        resistance = sum(percent) / 100 * v^2 / ratings[1]
        own_bases = sum(percent ./ ratings) / 100 * v^2
        old = Float64(get(x, "r_series_$wye", NaN))
        agrees(value) = isapprox(old, value; rtol=_CENTER_TAP_RECOVERY_RTOL)
        at_delta = get(x, "r_series_$delta", nothing)
        (at_delta === nothing || iszero(at_delta)) && (agrees(resistance) || agrees(own_bases)) ||
            throw(ArgumentError("transformer $id: exported winding resistance $old is not the " *
                "source-derived $resistance or $own_bases at the wye winding; the resistance " *
                "recovery assumptions no longer hold"))
        agrees(resistance) && continue
        x["r_series_$wye"] = resistance
        push!(repairs, Dict{String,Any}("component" => "transformer.$subtype.$id",
            "rule" => "dss_resistance_first_winding_power_base", "source_r_pct" => percent,
            "source_power_base_VA" => ratings[1], "emitted_ohm" => old, "restored_ohm" => resistance))
    end
    isempty(repairs) || append!(get!(get!(net, "_meta", Dict{String,Any}()),
        "powerio_intake_repairs", Dict{String,Any}[]), repairs)
    return net
end

"""
    _normalize_transformer_secondary_taps!(net, dn)

Correct the leakage of two-bus transformers tapped on a secondary winding.

OpenDSS holds each winding's per-unit leakage constant on that winding's tapped
voltage base, so winding `k` carries `t_k²` times its nominal-base ohms. The
BMOPF two-bus subtypes have one `tap`, applied to the from winding, and PowerIO
folds the winding taps into it as `tap = t₁/t₂` with nominal-base ohms. With
that folding the from-referred leakage is `(t₁/t₂)²·(z₁ + N₀²z₂)`, while
OpenDSS's is `t₁²·(z₁ + N₀²z₂)`. Multiplying both stored series impedances by
`t₂²` makes the two equal for `single_phase`, `wye_delta`, `delta_wye` and
`center_tap` (where both secondary half-windings must carry the same tap).
The excitation is left alone: both of its import paths already use the tapped
winding-2 voltage, and the OpenDSS primitive comparison in
`test/transformer_opendss_tests.jl` covers it at winding-2 taps.

Throws `ArgumentError` for unequal secondary taps on a center-tap unit, which
the single-tap schema cannot represent, and when the folded tap disagrees with
the source taps (the folding assumption no longer holds).
"""
function _normalize_transformer_secondary_taps!(net::Dict{String,Any}, dn)
    xfmr = get(net, "transformer", nothing)
    xfmr isa Dict || return net
    windings = _dss_transformer_windings(dn)
    for subtype in _NO_LOAD_SHUNT_SUBTYPES
        coll = get(xfmr, subtype, nothing)
        coll isa Dict || continue
        for (tid, x) in coll
            x isa Dict || continue
            src = _dss_source_windings(windings, string(tid))
            src === nothing && continue
            nw = subtype == "center_tap" ? 3 : 2
            length(src) == nw || continue
            taps = _dss_winding_tap.(src)
            if subtype == "center_tap" && taps[3] != taps[2]
                throw(ArgumentError("transformer $tid: center-tap half-windings carry unequal " *
                    "taps ($(taps[2]), $(taps[3])); the single-tap center_tap model cannot represent them"))
            end
            # The from side is the source winding on bus_from (DSS winding 1
            # unless the exporter reoriented the unit).
            buses = lowercase.(string.(get.(src, :bus, "")))
            swapped = nw == 2 && buses[1] != buses[2] &&
                lowercase(string(get(x, "bus_from", ""))) == buses[2]
            tf, t2 = swapped ? (taps[2], taps[1]) : (taps[1], taps[2])
            t2 == 1.0 && continue
            folded = Float64(get(x, "tap", 1.0))
            isapprox(folded, tf / t2; rtol=_SECONDARY_TAP_FOLD_RTOL) || throw(ArgumentError(
                "transformer $tid: imported tap $folded is not the folded winding-tap ratio " *
                "$tf/$t2; cannot correct the secondary-tap leakage"))
            for key in ("r_series_from", "x_series_from", "r_series_to", "x_series_to",
                        "r_series_to_2", "x_series_to_2")
                haskey(x, key) && (x[key] = Float64(x[key]) * t2^2)
            end
        end
    end
    net
end

# The folded tap is t₁/t₂ computed in floating point by PowerIO; agreement to
# a few ulps is expected. A looser match would hide a change of convention.
const _SECONDARY_TAP_FOLD_RTOL = 1e-12

# PMD exchange supports numeric terminal 4 as the conventional neutral. A
# declared case convention or per-bus neutral takes precedence over that default.
function _pmd_winding_neutral_labels(net, bus_id)
    bus = get(get(net, "bus", Dict()), bus_id, Dict{String,Any}())
    neutral = get(bus, "neutral_terminal", nothing)
    neutral isa String && return Set([neutral])
    haskey(net, "terminal_conventions") && return _neutral_labels(net)
    Set(["n", "N", "4"])
end

function _legacy_excitation_voltage_divisor(xfmr, subtype, neutral_labels)
    subtype == "delta_wye" && return sqrt(3.0)
    if subtype == "single_phase"
        pairs = _xfmr_winding_pairs(get(xfmr, "terminal_map_to", String[]), neutral_labels)
        # A single L-N or L-L coil uses its rated coil voltage. Multi-coil wye
        # banks (including two coils and implicit ground returns) use V_LL/√3.
        length(pairs) > 1 && return sqrt(3.0)
    end
    1.0
end

function _normalize_transformer_no_load_shunts!(net::Dict{String,Any}, dn)
    xfmr = get(net, "transformer", nothing)
    xfmr isa Dict || return net
    any(get(xfmr, subtype, nothing) isa Dict for subtype in _NO_LOAD_SHUNT_SUBTYPES) ||
        return net

    local pmd
    try
        pmd_raw = PowerIO.emit(dn.module_, "pmd").text
        pmd = JSON3.read(pmd_raw)
    catch err
        @warn "from_dss: could not fetch PowerIO `pmd` export to normalize " *
              "transformer no-load shunts; core losses may differ from OpenDSS." err
        return net
    end

    _normalize_transformer_no_load_shunts_from_pmd!(net, pmd)
end

function _normalize_transformer_no_load_shunts_from_pmd!(net::Dict{String,Any}, pmd)
    xfmr = get(net, "transformer", Dict())
    pmd_tr = get(pmd, :transformer, nothing)
    pmd_tr === nothing && return net

    by_id = Dict{String,Any}()
    for (k, t) in pairs(pmd_tr)
        by_id[lowercase(String(k))] = t
        nm = get(t, :name, nothing)
        nm === nothing || (by_id[lowercase(String(nm))] = t)
    end

    for subtype in _NO_LOAD_SHUNT_SUBTYPES
        coll = get(xfmr, subtype, nothing)
        coll isa Dict || continue
        for (tid, c) in coll
            c isa Dict || continue
            materialized = get(get(net, "_meta", Dict()), "explicit_transformer_core_shunts", Dict())
            haskey(materialized, "$(lowercase(subtype))/$(lowercase(String(tid)))") && continue
            t = get(by_id, lowercase(String(tid)), nothing)
            t === nothing && continue
            noloadloss = Float64(get(t, :noloadloss, 0.0))
            cmag = Float64(get(t, :cmag, 0.0))
            if iszero(noloadloss) && iszero(cmag)
                # No voltage/tap base is needed to represent a zero shunt.
                c["g_no_load"] = 0.0
                c["b_no_load"] = 0.0
                continue
            end
            vmn = get(t, :vm_nom, nothing)
            smn = get(t, :sm_nom, nothing)
            (vmn isa AbstractVector && smn isa AbstractVector &&
             length(vmn) >= 2 && length(smn) >= 1) || continue

            s1 = Float64(smn[1]) * 1e3
            labels = _pmd_winding_neutral_labels(net, get(c, "bus_to", ""))
            divisor = _legacy_excitation_voltage_divisor(c, subtype, labels)
            tm = get(t, :tm_set, nothing)
            to_taps = tm isa AbstractVector && length(tm) >= 2 ? tm[2] : [1.0]
            to_taps isa AbstractVector || (to_taps = [to_taps])
            isempty(to_taps) && throw(ArgumentError("transformer $tid: missing winding-2 tap for excitation base"))
            all(==(first(to_taps)), to_taps) || throw(ArgumentError(
                "transformer $tid: unequal winding-2 coil taps cannot use a scalar legacy excitation; supply explicit coil shunts"))
            vstamp = Float64(vmn[2]) * 1e3 * Float64(first(to_taps)) /
                divisor
            vstamp > 0 || continue
            c["g_no_load"] = noloadloss * s1 / vstamp^2
            c["b_no_load"] = -cmag * s1 / vstamp^2
        end
    end
    return net
end

# Per-phase voltage angles must sit within this tolerance of a balanced +/-120
# degree rotation or 0 degrees to count as a coherent polyphase arrangement.
const _PHASE_BALANCE_TOL_RAD = deg2rad(30)

# Tighter tolerance for 90 degree and 180 degree separation classes.
const _PHASE_SEPARATION_TOL_RAD = deg2rad(15)

_wrap_pi(x::Real) = (y = mod(x + pi, 2pi) - pi; y == -pi ? pi : y)

function _separation_of_diff(d::Real)::Symbol
    a = abs(d)
    if a <= _PHASE_BALANCE_TOL_RAD
        return :zero
    elseif abs(a - pi / 2) <= _PHASE_SEPARATION_TOL_RAD
        return :quadrature
    elseif abs(a - 2pi / 3) <= _PHASE_BALANCE_TOL_RAD
        return d < 0 ? :positive : :negative
    elseif abs(a - pi) <= _PHASE_SEPARATION_TOL_RAD
        return :anti_phase
    else
        return :incoherent
    end
end

function _phase_separation_class(angles::AbstractVector{<:Real})::Symbol
    length(angles) >= 2 || return :incoherent
    diffs = [_wrap_pi(angles[i + 1] - angles[i]) for i in 1:length(angles)-1]
    classes = map(_separation_of_diff, diffs)
    all(==(first(classes)), classes) ? first(classes) : :incoherent
end
