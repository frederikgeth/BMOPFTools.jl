# A 1,000 V source feeds a constant-power load P through a line of resistance R.
# A second line of the same resistance runs to bus `mid`, which the switch `s1`
# ties to the load, so the resistance between source and load is R with the
# switch open and R/2 with it closed. The load voltage is the high-voltage root
# of (V_s - V) / r = P / V.

const BF_VS = 1000.0     # V
const BF_R = 0.5         # ohm
const BF_P = 100e3       # W
bf_voltage(open) = (r = open ? BF_R : BF_R / 2; (BF_VS + sqrt(BF_VS^2 - 4 * r * BF_P)) / 2)

# `state` is the static `open_switch`; `profile` its time series, if any.
function bf_net(state=true; profile=nothing)
    earthed() = Dict{String,Any}("terminal_names" => ["1", "n"], "perfectly_grounded_terminals" => ["n"])
    line(to) = Dict{String,Any}("bus_from" => "src", "bus_to" => to, "terminal_map_from" => ["1"],
        "terminal_map_to" => ["1"], "linecode" => "lc", "length" => 1.0)
    net = Dict{String,Any}("name" => "boolean_field",
        "bus" => Dict{String,Any}("src" => earthed(), "mid" => earthed(), "load" => earthed()),
        "voltage_source" => Dict{String,Any}("vs" => Dict{String,Any}("bus" => "src", "terminal_map" => ["1", "n"],
            "v_magnitude" => [BF_VS, 0.0], "v_angle" => [0.0, 0.0], "cost" => [0.2])),
        "linecode" => Dict{String,Any}("lc" => Dict{String,Any}("R_series_1_1" => BF_R, "X_series_1_1" => 0.0)),
        "line" => Dict{String,Any}("l1" => line("load"), "l2" => line("mid")),
        "switch" => Dict{String,Any}("s1" => Dict{String,Any}("bus_from" => "mid", "bus_to" => "load",
            "terminal_map_from" => ["1"], "terminal_map_to" => ["1"], "open_switch" => state)),
        "load" => Dict{String,Any}("ld" => Dict{String,Any}("bus" => "load", "terminal_map" => ["1", "n"],
            "configuration" => "SINGLE_PHASE", "p_nom" => [BF_P], "q_nom" => [0.0])))
    profile === nothing || bf_profile!(net, "switch", "s1", "open_switch", profile)
    return net
end

function bf_profile!(net, kind, id, field, values)
    net[kind][id]["time_series"] = Dict{String,Any}(field => "states")
    net["time_series"] = Dict{String,Any}("states" => Dict{String,Any}("values" => values))
    return net
end

function bf_add_ibr!(net; fields...)
    net["ibr"] = Dict{String,Any}("pv" => Dict{String,Any}("bus" => "load", "terminal_map" => ["1", "n"],
        "topology" => "SINGLE_PHASE", "prime_mover" => "PV", "s_max" => [5000.0], "p_min" => [0.0],
        "p_max" => [4000.0], "q_min" => [0.0], "q_max" => [0.0], "cost" => [0.0],
        (string(k) => v for (k, v) in fields)...))
    return net
end

const BF_CODE = "E.INT.NON_BOOLEAN_VALUE"
# The error a call throws, or `nothing`.
bf_error(f) = try f(); nothing catch err; err end
# A refusal that names the code, which is what a caller can match.
bf_refused(f) = (err = bf_error(f); err isa ArgumentError && occursin(BF_CODE, err.msg))
