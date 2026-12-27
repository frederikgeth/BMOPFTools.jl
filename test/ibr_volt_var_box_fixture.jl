# Shared by `ibr_volt_var_box_tests.jl` and `ibr_volt_var_box_opf_tests.jl`.

const VVB_S = 5000.0                                  # VA per coil
const VVB_RULE = "ibr_volt_var_curve_on_s_max_no_q_box"
const VVB_PF_RULE = "EN50549-1:2019_cos_phi_0.9_ibr_default"

# A PV unit at a source bus that holds the coil voltage at `v` volts, with a
# blank Volt-var object for the smart-IBR pass to fill. `fields` overrides the
# IBR's fields; a `nothing` value removes the field. `v` is an operating voltage
# anywhere on the curve, so the bus declares the 230 V nominal the presets are for.
function _vvb_net(; v=230.0, profile=Dict{String,Any}("volt_var" => Dict{String,Any}()), fields...)
    ibr = Dict{String,Any}("bus" => "b", "terminal_map" => ["a", "n"],
        "topology" => "SINGLE_PHASE", "prime_mover" => "PV", "s_max" => [VVB_S],
        "p_avail" => 0.4VVB_S, "control_profile" => "cp", "cost" => [0.0])
    for (k, x) in fields
        x === nothing ? delete!(ibr, string(k)) : (ibr[string(k)] = x)
    end
    Dict{String,Any}(
        "bus" => Dict{String,Any}("b" => Dict{String,Any}("terminal_names" => ["a", "n"],
            "perfectly_grounded_terminals" => ["n"], "v_declared" => 230.0)),
        "voltage_source" => Dict{String,Any}("s" => Dict{String,Any}("bus" => "b",
            "terminal_map" => ["a"], "v_magnitude" => [v], "v_angle" => [0.0], "cost" => [1.0])),
        "control_profile" => Dict{String,Any}("cp" => deepcopy(profile)),
        "ibr" => Dict{String,Any}("pv" => ibr))
end

# Augment with a region's preset, or with the smart-IBR pass off. The voltage
# bounds pass is off so that the source voltage may lie anywhere on the curve.
function _vvb_augment(net; region="Aus_A", kwargs...)
    config = deepcopy(load_config())
    config["augment"]["smart_ibr"]["enabled"] = region !== nothing
    region === nothing || (config["augment"]["smart_ibr"]["region"] = region)
    augment_case(net; config, recipe=AugmentationRecipe(; apply_v_bounds=false,
        apply_vpn_bounds=false, apply_vpp_bounds=false, apply_vneg_bounds=false,
        apply_slack_generator=false, kwargs...))
end

_vvb_entries(manifest, id="pv") = [e for e in manifest.entries
    if e.component_type === :ibr && e.component_id == id && e.field in ("q_min", "q_max")]
_vvb_inverter_presets() = grid_code_preset.(grid_code_presets(kind=:inverter_settings))
