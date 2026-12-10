# Closed-form droop cases for the exact complementarity encoding, shared by the
# solver tests that accept complementarity pairs (POUNCE, CCOpt). Expected
# values are the AS/NZS 4777.2 curves and the saturated DC droop line, evaluated
# here with exact kinks.

# A stiff single-bus case: source at `voltage`, one 6 kVA PV unit behind it.
function _cc_droop_net(; voltage, topology="SINGLE_PHASE", vv=true, vw=true)
    net = parse_bmopf(joinpath(@__DIR__, "data", "pf_ibr_droop", "rating_base.json"))
    phases = topology == "SINGLE_PHASE" ? ["a"] : ["a", "b", "c"]
    net["bus"]["b"]["terminal_names"] = vcat(phases, ["n"])
    source = net["voltage_source"]["source"]
    source["terminal_map"] = phases
    source["v_magnitude"] = fill(voltage, length(phases))
    source["v_angle"] = length(phases) == 1 ? [0.0] : [0.0, -2pi/3, 2pi/3]
    inv = net["ibr"]["pv"]
    inv["topology"] = topology
    inv["terminal_map"] = vcat(phases, ["n"])
    for (field, value) in (("p_min", 0.0), ("p_max", 0.0), ("s_max", 6000.0))
        inv[field] = fill(value, length(phases))
    end
    delete!(inv, "i_max")
    vv || delete!(net["control_profile"]["aus_a"], "volt_var")
    vw || delete!(net["control_profile"]["aus_a"], "volt_watt")
    return net
end

_cc_relu(z) = max(z, 0.0)
# Volt-var 207/220/240/258 V: +44 % to 0, deadband, 0 to −60 % of 6 kVA.
_cc_vv(U) = 6000 * (0.44 - 0.44/13 * (_cc_relu(U - 207) - _cc_relu(U - 220)) -
                                0.6/18 * (_cc_relu(U - 240) - _cc_relu(U - 258)))
# Volt-watt 253/260 V: 100 % falling to 20 % of 6 kVA.
_cc_vw(U) = 6000 * (1 - 0.8/7 * (_cc_relu(U - 253) - _cc_relu(U - 260)))

# DC converter droop. vM holds the DC bus at `v_master`; vD runs droop around
# 800 V at 0.001 V/W from p_ref = 3 kW, saturating at ±8 kW (its s_max). Both
# converters are lossless and hold Q at zero, so vD's power is the saturated
# law at `v_master`: knots at 789 V (−8 kW) and 805 V (+8 kW).
function _cc_dc_droop_net(v_master)
    parse_bmopf("""
    {"bus":{
        "f1":{"terminal_names":["a","n"],"perfectly_grounded_terminals":["n"]},
        "f2":{"terminal_names":["a","n"],"perfectly_grounded_terminals":["n"]}},
     "voltage_source":{
        "s1":{"bus":"f1","terminal_map":["a","n"],"v_magnitude":[230.0,0.0],"v_angle":[0.0,0.0]},
        "s2":{"bus":"f2","terminal_map":["a","n"],"v_magnitude":[230.0,0.0],"v_angle":[0.0,0.0]}},
     "ibr":{
        "vM":{"bus":"f1","terminal_map":["a","n"],"topology":"SINGLE_PHASE","prime_mover":"GENERIC",
              "s_max":[20000.0],"q_min":[0.0],"q_max":[0.0],
              "dc_bus":"dcA","dc_terminal_map":["p","m"],"dc_control":"V","dc_v_set":$(v_master)},
        "vD":{"bus":"f2","terminal_map":["a","n"],"topology":"SINGLE_PHASE","prime_mover":"GENERIC",
              "s_max":[8000.0],"q_min":[0.0],"q_max":[0.0],
              "dc_bus":"dcA","dc_terminal_map":["p","m"],"dc_control":"droop",
              "dc_v_set":800.0,"dc_droop":0.001,"dc_p_ref":3000.0}},
     "dc_bus":{"dcA":{"terminal_names":["p","m"],"pole":{"p":"POSITIVE","m":"METALLIC_RETURN"},
                      "v_dc_min":[600.0,0.0],"v_dc_max":[1000.0,0.0]}},
     "dc_grounding":{"g":{"dc_bus":"dcA","terminal":"m","r":0.0}}}
    """; from_string=true)
end
_cc_dc_law(U) = clamp(3000 + (U - 800) / 0.001, -8000.0, 8000.0)
