# Solved witness for LoadLawEdit (#416). Loads sit on the source bus, so every
# coil voltage is fixed by the source setpoint and the law has a closed form:
#   ZIP          P = p_nom·(α_Z r² + α_I r + α_P),  r = |V_coil| / v_nom
#   exponential  P = p_nom·r^γ_P
# (likewise Q). The coil voltages are computed here from the source phasors.
using Test, BMOPFTools, JuMP, Ipopt

# Same basis as RTOL_PINNED_LOAD_POWER in scenario_edit_opf_tests.jl: loads
# pinned by equality rows that SOLVER_TIGHT satisfies to 1e-11 (scaled), at kW
# scale; a law error of ≥ 1e-3 relative is still detected.
const RTOL_LAW_POWER = 1e-8

function _ll_bus_case()
    load(cfg, tm, p, q) = Dict{String,Any}("bus" => "s", "terminal_map" => tm,
        "configuration" => cfg, "model" => "constant_power", "p_nom" => p, "q_nom" => q)
    Dict{String,Any}("name" => "law_witness",
        "bus" => Dict{String,Any}("s" => Dict{String,Any}("terminal_names" => ["1", "2", "3", "n"],
            "perfectly_grounded_terminals" => ["n"])),
        "voltage_source" => Dict{String,Any}("grid" => Dict{String,Any}("bus" => "s",
            "terminal_map" => ["1", "2", "3"], "v_magnitude" => [230.0, 230.0, 230.0],
            "v_angle" => [0.0, -2pi/3, 2pi/3])),
        "load" => Dict{String,Any}(
            "wye" => load("WYE", ["1", "2", "3", "n"], [1000.0, 1500.0, 2000.0], [200.0, 300.0, 400.0]),
            "delta" => load("DELTA", ["1", "2", "3"], [900.0, 700.0, 500.0], [90.0, 70.0, 50.0]),
            "pp" => load("SINGLE_PHASE", ["2", "3"], [600.0], [60.0]),
            "pn" => load("SINGLE_PHASE", ["1", "n"], [400.0], [40.0])))
end

# Coil terminal pairs, in the order of each load's sub-loads.
const _LL_COILS = Dict("wye" => [("1", "n"), ("2", "n"), ("3", "n")],
                       "delta" => [("1", "2"), ("2", "3"), ("3", "1")],
                       "pp" => [("2", "3")], "pn" => [("1", "n")])

function _ll_expected(net, mags)
    vs = net["voltage_source"]["grid"]
    phasor = Dict("n" => 0.0im)
    for (k, t) in enumerate(vs["terminal_map"])
        phasor[t] = mags[k] * cis(vs["v_angle"][k])
    end
    out = Dict{Tuple{String,Int},NTuple{2,Float64}}()
    for (id, l) in net["load"], (k, (a, b)) in enumerate(_LL_COILS[id])
        r = abs(phasor[a] - phasor[b]) / l["v_nom"][k]
        fp, fq = if l["model"] == "zip"
            (l["alpha_z"][k] * r^2 + l["alpha_i"][k] * r + l["alpha_p"][k],
             l["beta_z"][k] * r^2 + l["beta_i"][k] * r + l["beta_p"][k])
        else
            (r^l["gamma_p"][k], r^l["gamma_q"][k])
        end
        out[(id, k)] = (l["p_nom"][k] * fp, l["q_nom"][k] * fq)
    end
    out
end

# Results are keyed by the first terminal of each coil.
_ll_result_key(id, k) = _LL_COILS[id][k][1]

@testset "LoadLawEdit solved load response" begin
    base = _ll_bus_case()
    laws = [("zip", LoadLawEdit(law=:zip, reference=:connection_nominal,
                 alpha=(0.45, 0.25, 0.30), beta=(0.40, 0.30, 0.30))),
            ("exponential", LoadLawEdit(law=:exponential, reference=:connection_nominal,
                 gamma_p=1.4, gamma_q=2.6))]
    sources = [("0.9", SourceVoltageEdit(factor=0.9), fill(230.0 * 0.9, 3)),
               ("1.0", SourceVoltageEdit(factor=1.0), fill(230.0, 3)),
               ("1.1", SourceVoltageEdit(factor=1.1), fill(230.0 * 1.1, 3)),
               ("unbalanced", SourceVoltageEdit(mode=:target, v_magnitude=[240.0, 225.0, 235.0]),
                [240.0, 225.0, 235.0])]
    for (lname, law) in laws, (sname, src, mags) in sources
        @testset "$lname at $sname" begin
            # The source edit comes first: the law's reference stays the nominal.
            net, _ = apply_scenario(base, [src, law])
            @test net["load"]["delta"]["v_nom"] == fill(sqrt(3) * 230.0, 3)
            res = solve_pf(net; optimizer=optimizer_with_attributes(Ipopt.Optimizer, SOLVER_TIGHT...))
            @test res["termination_status"] in SOLVED_STATUSES
            for ((id, k), (p, q)) in _ll_expected(net, mags)
                r = res["load"][id][_ll_result_key(id, k)]
                @test r["pd"] ≈ p rtol=RTOL_LAW_POWER
                @test r["qd"] ≈ q rtol=RTOL_LAW_POWER
            end
        end
    end
end
