# Shared by `ibr_preset_voltage_tests.jl` and `ibr_preset_voltage_opf_tests.jl`.

const PVF_S = 5000.0                                         # VA per coil
const PVF_THREE = (["a", "b", "c"], [0.0, -2π / 3, 2π / 3])  # phases, source angles
const PVF_SPLIT = (["a", "b"], [0.0, Float64(π)])            # two legs of a split-phase supply
const PVF_VV = [207.0, 220.0, 240.0, 258.0]                  # Australia A, volts on 230 V
const PVF_VW = [253.0, 260.0]

# A PV unit across `map` at a source bus of `v` volts phase to neutral, under a
# profile with a blank Volt-var and a blank Volt-watt object. `law` is put in both
# objects, `bus` in the bus.
function _pvf_net(v, (phases, angles), map; topology="SINGLE_PHASE", law=Dict{String,Any}(),
                  bus=Dict{String,Any}(), ibr=Dict{String,Any}())
    n = topology == "SINGLE_PHASE" ? 1 : count(!=("n"), map)
    Dict{String,Any}(
        "bus" => Dict{String,Any}("b" => merge(Dict{String,Any}("terminal_names" => [phases; "n"],
            "perfectly_grounded_terminals" => ["n"]), bus)),
        "voltage_source" => Dict{String,Any}("s" => Dict{String,Any}("bus" => "b",
            "terminal_map" => phases, "v_magnitude" => fill(v, length(phases)),
            "v_angle" => angles, "cost" => fill(1.0, length(phases)))),
        "control_profile" => Dict{String,Any}("cp" => Dict{String,Any}(
            "volt_var" => deepcopy(law), "volt_watt" => deepcopy(law))),
        "ibr" => Dict{String,Any}("pv" => merge(Dict{String,Any}("bus" => "b", "terminal_map" => map,
            "topology" => topology, "prime_mover" => "PV", "s_max" => fill(PVF_S, n),
            "p_avail" => 0.4n * PVF_S, "control_profile" => "cp", "cost" => fill(0.0, n)), ibr)))
end

function _pvf_augment(net; other_voltage="refuse", region="Aus_A", regions=Dict{String,Any}())
    config = deepcopy(load_config())
    smart = config["augment"]["smart_ibr"]
    merge!(smart, Dict{String,Any}("enabled" => true, "region" => region, "other_voltage" => other_voltage))
    merge!(smart["regions"], regions)
    augment_case(net; config, recipe=AugmentationRecipe(; apply_v_bounds=false,
        apply_vpn_bounds=false, apply_vpp_bounds=false, apply_vneg_bounds=false,
        apply_slack_generator=false))
end
