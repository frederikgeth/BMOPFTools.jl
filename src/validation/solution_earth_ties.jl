# validation/solution_earth_ties.jl
#
# What each finite earth tie carries in a supplied solution: the voltage across
# it is the reported magnitude of its terminal (earth is the reference), and
# its current follows from Ohm's law. This is the direct reading that the
# case-only measures in `analysis/provenance/earth_points.jl` estimate.

# At most this many ties are listed, largest current first; the totals cover all.
const _EARTH_TIE_SOLUTION_EXAMPLES = 50

"""
    _check_earth_tie_solution!(findings, net, bus_res; rise_max_v, rise_max_fraction) -> Dict

Report the voltage across, the current through and the power dissipated in
every finite earth tie of `net` at the voltages in `bus_res`. Raises
`W.SOL.EARTH_VOLTAGE_RISE` when the voltage across a tie exceeds `rise_max_v`
volts, or `rise_max_fraction` of the nominal voltage of its bus. Either test
is off when its threshold is 0, the default for the fraction. The absolute test is the default because the voltage a
person or animal can tolerate does not scale with the voltage level. Ties
whose terminal has no reported voltage are counted and not assessed; a tie
whose bus has no nominal voltage is judged by the absolute test only.

A one-terminal shunt on a phase conductor (a single-phase capacitor, the
insulation monitor of an unearthed system) carries the phase voltage by
design. It is counted in `n_phase_terminal_ties` and left out.
"""
function _check_earth_tie_solution!(findings::Vector{Finding}, net::Dict{String,Any},
                                    bus_res::AbstractDict; rise_max_v::Real,
                                    rise_max_fraction::Real=0.0)
    out = Dict{String,Any}("status" => "not_assessed", "n_ties" => 0, "n_unassessed" => 0,
        "n_phase_terminal_ties" => 0,
        "ties" => Dict{String,Any}[], "max_current_a" => nothing, "max_voltage_v" => nothing,
        "max_voltage_ratio" => nothing, "dissipated_w" => nothing)
    ep = _with_analysis_memo() do
        _earth_points(net, voltage_level_analysis(net, Finding[]))
    end
    ep["status"] == "assessed" || return out
    out["status"] = "assessed"
    ties = Dict{String,Any}[]
    for p in ep["points"]
        p["kind"] == "finite" || continue
        if p["terminal_role"] == "phase"
            out["n_phase_terminal_ties"] += 1
            continue
        end
        t_res = get(bus_res, p["bus"], nothing)
        rec = t_res isa AbstractDict ? get(t_res, p["terminal"], nothing) : nothing
        vm = rec isa AbstractDict ? get(rec, "vm", nothing) : nothing
        if !(vm isa Real && isfinite(vm))
            out["n_unassessed"] += 1
            continue
        end
        z = p["impedance_ohm"]
        current = vm / z
        # P = |V|² · Re(1/Z) = |V|² · R / |Z|².
        loss = vm^2 * p["r_ohm"] / z^2
        u0 = p["nominal_v"]
        push!(ties, Dict{String,Any}("bus" => p["bus"], "terminal" => p["terminal"],
            "terminal_role" => p["terminal_role"], "role" => p["role"], "impedance_ohm" => z, "voltage_v" => Float64(vm),
            "current_a" => current, "dissipated_w" => loss, "nominal_v" => u0,
            "voltage_ratio" => u0 === nothing ? nothing : vm / u0))
    end
    out["n_ties"] = length(ties)
    isempty(ties) && return out
    sort!(ties; by=t -> (-t["current_a"], t["bus"], t["terminal"]))
    out["ties"] = first(ties, _EARTH_TIE_SOLUTION_EXAMPLES)
    out["max_current_a"] = maximum(t -> t["current_a"], ties)
    out["max_voltage_v"] = maximum(t -> t["voltage_v"], ties)
    out["dissipated_w"] = sum(t -> t["dissipated_w"], ties)
    ratios = [t["voltage_ratio"] for t in ties if t["voltage_ratio"] !== nothing]
    isempty(ratios) || (out["max_voltage_ratio"] = maximum(ratios))
    above_fraction(t) = rise_max_fraction > 0 && t["voltage_ratio"] !== nothing &&
                        t["voltage_ratio"] > rise_max_fraction
    above_volts(t) = rise_max_v > 0 && t["voltage_v"] > rise_max_v
    high = [t for t in ties if above_volts(t) || above_fraction(t)]
    if !isempty(high)
        sort!(high; by=t -> -t["voltage_v"])
        w = first(high)
        limit = join(vcat(rise_max_v > 0 ? [_fmt_v(rise_max_v)] : String[],
            rise_max_fraction > 0 ? ["$(round(100 * rise_max_fraction; digits=1)) % of the " *
                "nominal voltage of their bus"] : String[]), " or ")
        push!(findings, Finding(WARNING, "W.SOL.EARTH_VOLTAGE_RISE", :solution, :network, nothing,
            "$(length(high)) finite earth tie(s) carry a voltage above $limit; the " *
            "largest is $(_fmt_v(w["voltage_v"])) across $(round(w["impedance_ohm"]; sigdigits=4)) Ω " *
            "at bus '$(w["bus"])' terminal '$(w["terminal"])' " *
            "($(round(w["current_a"]; sigdigits=3)) A). The electrode carries load or unbalance " *
            "current that the conductors do not return: by design in a single-wire " *
            "earth-return system, otherwise check the electrode value and whether the model " *
            "is missing a return conductor. This is a screen on the model, not a " *
            "touch-voltage assessment.",
            Dict{String,Any}("n" => length(high),
                "ties" => first(high, _EARTH_TIE_SOLUTION_EXAMPLES),
                "thresholds" => Dict("earth_voltage_rise_max_v" => Float64(rise_max_v),
                                     "earth_voltage_rise_max_fraction" => Float64(rise_max_fraction)))))
    end
    out
end
