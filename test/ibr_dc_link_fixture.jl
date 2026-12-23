# Shared by `ibr_dc_link_default_tests.jl` and `ibr_dc_link_storage_opf_tests.jl`.

# A 1 kW per phase load and a four-leg IBR at the source bus; `price` is the
# energy price per period, in currency/kWh.
function _dcl_net(; price=[1.0], drop=String[], fields...)
    ibr = Dict{String,Any}("bus" => "b", "terminal_map" => ["a", "b", "c", "n"],
        "topology" => "FOUR_LEG", "s_max" => fill(5000.0, 3),
        "dc_link_coupled" => true, "cost" => zeros(3))
    for (k, v) in fields
        ibr[string(k)] = v
    end
    foreach(k -> delete!(ibr, k), drop)
    Dict{String,Any}(
        "bus" => Dict{String,Any}("b" => Dict{String,Any}(
            "terminal_names" => ["a", "b", "c", "n"],
            "perfectly_grounded_terminals" => ["n"])),
        "voltage_source" => Dict{String,Any}("s" => Dict{String,Any}("bus" => "b",
            "terminal_map" => ["a", "b", "c"], "v_magnitude" => fill(230.0, 3),
            "v_angle" => [0.0, -2π / 3, 2π / 3], "cost" => ones(3),
            "time_series" => Dict{String,Any}("cost" => "price"))),
        "load" => Dict{String,Any}("l" => Dict{String,Any}("bus" => "b",
            "terminal_map" => ["a", "b", "c", "n"], "configuration" => "WYE",
            "p_nom" => fill(1000.0, 3), "q_nom" => zeros(3))),
        "ibr" => Dict{String,Any}("x" => ibr),
        "time_series" => Dict{String,Any}("price" => Dict{String,Any}("values" => price)))
end

function _dcl_augment(; kwargs...)
    net, manifest = augment_case(_dcl_net(; kwargs...))
    entry(f) = (es = filter(e -> e.component_type === :ibr && e.field == f, manifest.entries);
                isempty(es) ? nothing : only(es))
    return net["ibr"]["x"], entry, net, manifest
end
