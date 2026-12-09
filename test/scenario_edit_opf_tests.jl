# Solved witness for SourceVoltageEdit (#418): loads on the source bus see the
# source setpoint directly, so each law's power has a closed form,
#   constant impedance  P_k = p_nom_k · (V_k / v_nom)²
#   constant current    P_k = p_nom_k · (V_k / v_nom)
#   constant power      P_k = p_nom_k,
# and likewise for Q. These follow from the load law's definition, not from the
# code under test.
using Test, BMOPFTools, JuMP, Ipopt

# The loads' currents are pinned by equality rows that SOLVER_TIGHT satisfies to
# 1e-11 in the scaled model; at kW scale a relative 1e-8 leaves three orders of
# magnitude of margin and still detects any law or setpoint error (≥ 1e-3).
const RTOL_PINNED_LOAD_POWER = 1e-8

function _sv_bus_case()
    phases = ["1", "2", "3"]
    load(model, p, q) = Dict{String,Any}("bus" => "s", "terminal_map" => ["1", "2", "3", "n"],
        "configuration" => "WYE", "model" => model, "p_nom" => p, "q_nom" => q,
        "v_nom" => [230.0, 230.0, 230.0])
    Dict{String,Any}("name" => "source_bus_loads",
        "bus" => Dict{String,Any}("s" => Dict{String,Any}("terminal_names" => [phases; "n"],
            "perfectly_grounded_terminals" => ["n"])),
        "voltage_source" => Dict{String,Any}("grid" => Dict{String,Any}("bus" => "s",
            "terminal_map" => phases, "v_magnitude" => [230.0, 230.0, 230.0],
            "v_angle" => [0.0, -2pi/3, 2pi/3])),
        "load" => Dict{String,Any}(
            "z" => load("constant_impedance", [1000.0, 1500.0, 2000.0], [200.0, 300.0, 400.0]),
            "i" => load("constant_current", [800.0, 600.0, 400.0], [100.0, 50.0, 25.0]),
            "p" => load("constant_power", [500.0, 500.0, 500.0], [0.0, 50.0, 100.0])))
end

function _sv_expected(net, v)
    out = Dict{Tuple{String,String},NTuple{2,Float64}}()
    for (id, l) in net["load"], (k, t) in enumerate(("1", "2", "3"))
        r = v[k] / l["v_nom"][k]
        m = l["model"] == "constant_impedance" ? r^2 : l["model"] == "constant_current" ? r : 1.0
        out[(id, t)] = (l["p_nom"][k] * m, l["q_nom"][k] * m)
    end
    out
end

@testset "SourceVoltageEdit solved load response" begin
    base = _sv_bus_case()
    cases = [("scale 1.05", [SourceVoltageEdit(factor=1.05)], fill(230.0 * 1.05, 3)),
             ("scale 0.9", [SourceVoltageEdit(factor=0.9)], fill(230.0 * 0.9, 3)),
             ("unbalanced target", [SourceVoltageEdit(mode=:target,
                 v_magnitude=[240.0, 225.0, 235.0])], [240.0, 225.0, 235.0])]
    for (label, edits, v) in cases, per_unit in (true, false)
        @testset "$label, per_unit=$per_unit" begin
            net, _ = apply_scenario(base, edits)
            res = solve_pf(net; optimizer=optimizer_with_attributes(Ipopt.Optimizer, SOLVER_TIGHT...),
                           per_unit)
            @test res["termination_status"] in SOLVED_STATUSES
            for ((id, t), (p, q)) in _sv_expected(net, v)
                @test res["load"][id][t]["pd"] ≈ p rtol=RTOL_PINNED_LOAD_POWER
                @test res["load"][id][t]["qd"] ≈ q rtol=RTOL_PINNED_LOAD_POWER
            end
        end
    end
end
