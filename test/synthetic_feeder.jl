# Deterministic synthetic radial feeder for scaling checks.
#
# The shape mirrors the large SMART-DS/Texas7k cases that exposed superlinear
# profiler cost: a four-wire MV backbone with one distribution transformer per
# backbone bus, each feeding a short LV lateral of loaded buses. Most
# transformers are single-phase (phase rotates along the backbone); every
# `delta_wye_every`-th one is a three-phase delta-wye unit. Buses carry WGS84
# coordinates so the spatial pass runs too.
#
# With `parallel=true` every single-phase transformer gets an identical twin
# (id suffixed "b") on the same buses, so each has a parallel supply path:
# the case that exercises the downstream-load shortcut.
#
# Size: n_transformers * (lv_buses + 1) + 1 buses, so doubling
# `n_transformers` doubles every component count. That is what the scaling
# guard in `profiler_scaling_tests.jl` relies on.

function synthetic_feeder(n_transformers::Integer; lv_buses::Integer=4,
                          delta_wye_every::Integer=10, parallel::Bool=false)
    n_transformers >= 1 || throw(ArgumentError("n_transformers must be at least 1"))
    lv_buses >= 1 || throw(ArgumentError("lv_buses must be at least 1"))
    phases = ["1", "2", "3"]
    bus = Dict{String,Any}()
    line = Dict{String,Any}()
    load = Dict{String,Any}()
    single = Dict{String,Any}()
    dy = Dict{String,Any}()

    # Geographic layout: backbone runs east, laterals run north. Spacing of
    # ~10 m keeps every bus outside the default 1 m proximity radius.
    lon0, lat0, step = 153.0, -27.0, 1e-4
    put!(id, terms, x, y; grounded=false) = (bus[id] = Dict{String,Any}(
        "terminal_names" => terms, "longitude" => lon0 + step * x, "latitude" => lat0 + step * y);
        grounded && (bus[id]["perfectly_grounded_terminals"] = ["4"]); bus[id])

    put!("mv0", ["1", "2", "3", "4"], 0, 0; grounded=true)
    for k in 1:n_transformers
        mv, prev = "mv$k", "mv$(k - 1)"
        put!(mv, ["1", "2", "3", "4"], k, 0)
        line["mvl$k"] = Dict{String,Any}("bus_from" => prev, "bus_to" => mv, "length" => 10.0,
            "linecode" => "mv4", "terminal_map_from" => ["1", "2", "3", "4"],
            "terminal_map_to" => ["1", "2", "3", "4"])
        three_phase = k % delta_wye_every == 0
        lv_terms = three_phase ? ["1", "2", "3", "4"] : ["1", "4"]
        code = three_phase ? "lv4" : "lv2"
        for j in 0:lv_buses - 1
            id = "lv$(k)_$j"
            put!(id, lv_terms, k, j + 1; grounded=(j == 0))
            if j > 0
                line["lvl$(k)_$j"] = Dict{String,Any}("bus_from" => "lv$(k)_$(j - 1)",
                    "bus_to" => id, "length" => 10.0, "linecode" => code,
                    "terminal_map_from" => lv_terms, "terminal_map_to" => lv_terms)
            end
            load["ld$(k)_$j"] = three_phase ?
                Dict{String,Any}("bus" => id, "configuration" => "WYE", "model" => "CONSTANT_POWER",
                    "p_nom" => fill(2000.0, 3), "q_nom" => fill(500.0, 3),
                    "terminal_map" => ["1", "2", "3", "4"], "v_nom" => fill(230.0, 3)) :
                Dict{String,Any}("bus" => id, "configuration" => "SINGLE_PHASE", "model" => "CONSTANT_POWER",
                    "p_nom" => [2000.0], "q_nom" => [500.0],
                    "terminal_map" => ["1", "4"], "v_nom" => [230.0])
        end
        if three_phase
            dy["dy$k"] = Dict{String,Any}("bus_from" => mv, "bus_to" => "lv$(k)_0",
                "terminal_map_from" => phases, "terminal_map_to" => ["1", "2", "3", "4"],
                "v_nom_from" => 11000.0, "v_nom_to" => 400.0, "s_rating" => 100_000.0,
                "r_series" => 0.01, "x_series" => 0.04)
        else
            ph = phases[mod1(k, 3)]
            single["sp$k"] = Dict{String,Any}("bus_from" => mv, "bus_to" => "lv$(k)_0",
                "terminal_map_from" => [ph, "4"], "terminal_map_to" => ["1", "4"],
                "v_nom_from" => 11000.0 / sqrt(3), "v_nom_to" => 230.0, "s_rating" => 25_000.0,
                "r_series_from" => 2.0, "r_series_to" => 0.0, "x_series_from" => 6.0, "x_series_to" => 0.0)
            parallel && (single["sp$(k)b"] = deepcopy(single["sp$k"]))
        end
    end

    linecode(n, r, x) = merge(Dict{String,Any}(), Dict{String,Any}(
        string(p, "_", i, "_", j) => (i == j ? v : v / 4)
        for (p, v) in (("R_series", r), ("X_series", x)) for i in 1:n for j in 1:n))
    Dict{String,Any}(
        "name" => "synthetic_feeder_$(n_transformers)x$(lv_buses)",
        "meta" => Dict{String,Any}("coordinate_reference_system" => "EPSG:4326", "frequency" => 50.0),
        "terminal_conventions" => Dict{String,Any}("phase" => phases, "neutral" => ["4"]),
        "bus" => bus, "line" => line, "load" => load,
        "linecode" => Dict{String,Any}("mv4" => linecode(4, 4e-4, 8e-4),
            "lv4" => linecode(4, 8e-4, 4e-4), "lv2" => linecode(2, 8e-4, 4e-4)),
        "transformer" => Dict{String,Any}("single_phase" => single, "delta_wye" => dy),
        "voltage_source" => Dict{String,Any}("src" => Dict{String,Any}("bus" => "mv0",
            "terminal_map" => phases, "v_magnitude" => fill(11000.0 / sqrt(3), 3),
            "v_angle" => [0.0, -2pi / 3, 2pi / 3])),
    )
end
