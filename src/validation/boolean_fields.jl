# validation/boolean_fields.jl
#
# The fields that the schema declares Boolean must hold `true` or `false`, as a
# static value and in every period of a time-series profile. A number is not read
# as a state, 0 and 1 included: the same rule as `_require_switch_states` and
# `_ybus_switch_is_open`. `analyze` reports `E.INT.NON_BOOLEAN_VALUE`; a snapshot
# of an offending period and every OPF and power-flow build throw an
# `ArgumentError` that carries the code.

const _BOOLEAN_FIELDS = (("switch", ("open_switch",)), ("ibr", ("dc_link_coupled", "grid_forming")))
const _NON_BOOLEAN_CODE = "E.INT.NON_BOOLEAN_VALUE"
const _NON_BOOLEAN_MAX_ENTRIES = 10      # entries listed in the evidence

# One record per component, field and source of the value: the static value
# (`series === nothing`, one entry without a period) or a profile, with the
# entries that are not Boolean. `t_index` limits profiles to one period.
function _non_boolean_values(net; static::Bool=true, t_index::Union{Int,Nothing}=nothing)
    out = @NamedTuple{kind::String, id::String, field::String, series::Union{String,Nothing},
                      entries::Vector{Tuple{Union{Int,Nothing},Any}}}[]
    for (kind, fields) in _BOOLEAN_FIELDS, (id, component) in _record(net, kind), field in fields
        component isa AbstractDict || continue
        static && haskey(component, field) && !(component[field] isa Bool) &&
            push!(out, (; kind, id=string(id), field, series=nothing, entries=[(nothing, component[field])]))
        references = _record(component, "time_series")
        haskey(references, field) || continue
        series = string(references[field])
        values = get(_record(_record(net, "time_series"), series), "values", nothing)
        # A profile that is absent or not a list is refused by the snapshot.
        values isa AbstractVector || continue
        periods = t_index === nothing ? eachindex(values) : intersect(t_index:t_index, eachindex(values))
        entries = Tuple{Union{Int,Nothing},Any}[(t, values[t]) for t in periods if !(values[t] isa Bool)]
        isempty(entries) || push!(out, (; kind, id=string(id), field, series, entries))
    end
    return sort!(out; by=b -> (b.kind, b.id, b.field, something(b.series, "")))
end

_boolean_kind_name(kind) = kind == "ibr" ? "IBR" : kind

function _check_boolean_values!(findings::Vector{Finding}, net)
    for b in _non_boolean_values(net)
        period, value = first(b.entries)
        about = uppercasefirst(_boolean_kind_name(b.kind)) * " '$(b.id)'"
        detail = Dict{String,Any}("field" => b.field, "value" => value, "n_entries" => length(b.entries))
        message = if b.series === nothing
            "$about has `$(b.field)` = $(repr(value)), which is not true or false, so the power flow " *
            "and OPF refuse the case. The other checks read it as false. Write true or false."
        else
            detail["time_series"] = b.series
            detail["period"] = period
            detail["entries"] = [Dict{String,Any}("period" => t, "value" => v)
                                 for (t, v) in first(b.entries, _NON_BOOLEAN_MAX_ENTRIES)]
            "$about: $(length(b.entries)) period(s) of profile '$(b.series)' for `$(b.field)` are not true " *
            "or false (first: $(repr(value)) in period $period), so the power flow and OPF refuse those " *
            "periods. An analysis of such a period uses the static value. Write true or false in each period."
        end
        push!(findings, Finding(ERROR, _NON_BOOLEAN_CODE, :integrity, Symbol(b.kind), b.id, message, detail))
    end
    return findings
end

# Throws for the first value that is not Boolean.
function _refuse_non_boolean_values(net; kwargs...)
    bad = _non_boolean_values(net; kwargs...)
    isempty(bad) && return nothing
    b = first(bad); period, value = first(b.entries)
    throw(ArgumentError("$(_boolean_kind_name(b.kind)) '$(b.id)': `$(b.field)` must be true or false, not " *
        "$(repr(value))" * (b.series === nothing ? "" : ", in period $period of profile '$(b.series)'") *
        " ($_NON_BOOLEAN_CODE)"))
end

# `net` with values that the analysis passes can read, for a report that carries
# the Finding. A switch state that is not Boolean becomes `false`, as an absent one
# reads; a profile whose entry at `t_index` is not Boolean is left out, so the
# static value stands. Copies only what it changes.
function _with_readable_booleans(net::Dict{String,Any}, t_index::Union{Int,Nothing}=nothing)
    bad = _non_boolean_values(net; t_index)
    isempty(bad) && return net
    view = copy(net)
    for b in bad
        view[b.kind] === net[b.kind] && (view[b.kind] = Dict{String,Any}(string(k) => v for (k, v) in net[b.kind]))
        component = view[b.kind][b.id] = Dict{String,Any}(view[b.kind][b.id])
        if b.series === nothing
            # The readers of the IBR fields compare with `true`, and the schema
            # check reports the value as it is.
            b.kind == "switch" && (component[b.field] = false)
        else
            references = component["time_series"] = Dict{String,Any}(component["time_series"])
            delete!(references, b.field)
            isempty(references) && delete!(component, "time_series")
        end
    end
    return view
end
