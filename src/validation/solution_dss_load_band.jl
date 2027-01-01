# validation/solution_dss_load_band.jl
#
# OpenDSS keeps a load on the law of its model between `vminpu` and `vmaxpu` (and
# not below `vlowpu`) only. BMOPF has no such band, and a load that `from_dss`
# imported keeps its law at every voltage. The import records the band; this check
# says which loads a supplied solution puts outside it.

# At most this many coils are listed, largest excursion first; the counts cover all.
const _DSS_LOAD_BAND_EXAMPLES = 20

# The band a threshold record holds, with the OpenDSS defaults for what is missing.
function _dss_recorded_band(record)
    law = _record(record, "typed_voltage_model")
    value(x, default) = (v = _evidence(x); isfinite(v) ? v : default)
    low = value(get(record, "vminpu", nothing), _DSS_LOAD_VOLTAGE_DEFAULTS.vminpu)
    dropout = value(get(law, "v_low_pu", nothing), _DSS_LOAD_VOLTAGE_DEFAULTS.vlowpu)
    return max(low, dropout), value(get(record, "vmaxpu", nothing), _DSS_LOAD_VOLTAGE_DEFAULTS.vmaxpu)
end

"""
    _check_dss_load_band!(findings, net, bus_res) -> Nothing

Raise `I.SOL.DSS_LOAD_OUTSIDE_BAND` if the voltages `bus_res` put a coil of an
imported OpenDSS load outside the band in which OpenDSS applies the law of its
model. The bands come from `_meta["powerio_source_semantics"]`, so a case without
that record raises nothing. A constant-impedance load has the same law at every
voltage and is left out. A coil without a reported voltage or nominal voltage is
counted in `n_unassessed_coils`.
"""
function _check_dss_load_band!(findings::Vector{Finding}, net, bus_res)
    records = get(_record(_record(net, "_meta"), "powerio_source_semantics"),
                  "load_voltage_thresholds", nothing)
    records isa AbstractVector && !isempty(records) || return nothing
    labels = _neutral_labels(net); roles = _terminal_roles(net)
    outside = Dict{String,Any}[]; n_coils = 0; n_unassessed = 0
    for record in records
        record isa AbstractDict || continue
        id = last(split(string(get(record, "scope", "")), ":"; limit=2))
        load = _record(_record(net, "load"), id)
        isempty(load) && continue
        get(load, "model", "constant_power") == "constant_impedance" && continue
        coils = _resid_expected_coils(:load, load, _resid_coils(:load, load, net, labels, roles))
        coils === nothing && continue
        bus = string(get(load, "bus", "")); nominal = get(load, "v_nom", nothing)
        low, high = _dss_recorded_band(record)
        for (k, (coil, from, to)) in enumerate(coils)
            n_coils += 1
            v = _resid_voltage(bus_res, (bus, from)) -
                (to === nothing ? 0.0 : _resid_voltage(bus_res, (bus, to)))
            rated = nominal isa AbstractVector ? _evidence(get(nominal, k, nothing)) : _evidence(nominal)
            if !(isfinite(v) && rated > 0)
                n_unassessed += 1
                continue
            end
            ratio = abs(v) / rated
            low <= ratio <= high && continue
            push!(outside, Dict{String,Any}("load" => id, "bus" => bus, "coil" => coil,
                "v_pu" => ratio, "vminpu" => low, "vmaxpu" => high,
                "excursion_pu" => max(low - ratio, ratio - high)))
        end
    end
    isempty(outside) && return nothing
    sort!(outside; by=o -> (-o["excursion_pu"], o["load"], o["coil"]))
    n_loads = length(unique(o["load"] for o in outside))
    worst = first(outside)
    push!(findings, Finding(INFO, "I.SOL.DSS_LOAD_OUTSIDE_BAND", :solution, :network, nothing,
        "$n_loads load(s) operate outside the voltage band in which OpenDSS keeps them on the law " *
        "of their model; the largest excursion is at load '$(worst["load"])', coil '$(worst["coil"])', " *
        "at $(round(worst["v_pu"]; digits=4)) pu with a band of $(worst["vminpu"]) to $(worst["vmaxpu"]). " *
        "BMOPF keeps the law, so OpenDSS gives these loads another power.",
        Dict{String,Any}("n_loads" => n_loads, "n_coils_outside" => length(outside),
            "n_coils" => n_coils, "n_unassessed_coils" => n_unassessed,
            "coils" => first(outside, _DSS_LOAD_BAND_EXAMPLES))))
    return nothing
end
