using Test, BMOPFTools, JuMP, Ipopt

# The OPF on a preset scaled to another nominal voltage. The expected powers are the
# Australia A curve evaluated by hand at u, the voltage as a multiple of nominal
# times 230 V. The refusal rules are in `ibr_preset_voltage_tests.jl`.

isdefined(@__MODULE__, :_pvf_net) || include("ibr_preset_voltage_fixture.jl")

# As VVB_ATOL_VAR in `ibr_volt_var_box_opf_tests.jl`: the softplus tail of a hinge at
# distance d is slope·ε·exp(-d/ε), and ε scales with the breakpoints. The points
# below are read at least 4.5 V (on 230 V) from every Volt-var knot.
const PVF_ATOL_VAR = 0.05

@testset "Preset voltage — the OPF follows the scaled curve: $name" for (name, v, supply, map, kw) in (
        ("120 V leg", 120.0, PVF_SPLIT, ["a", "n"], (;)),
        ("400 V between phases", 230.0, PVF_THREE, ["a", "b"], (;)),
        ("400 V, three phases", 230.0, PVF_THREE, ["a", "b", "c", "n"],
         (topology="FOUR_LEG", law=Dict{String,Any}("voltage_reference" => "PP_PER_PHASE"))),
        ("11 kV", 11e3 / sqrt(3), PVF_THREE, ["a", "n"], (;)))
    # u = 230: deadband. u = 249: halfway from 240 V (0) to 258 V (-0.6).
    # u = 213.5: halfway from 207 V (0.44) to 220 V (0).
    for (u, q) in ((230.0, 0.0), (249.0, -0.3), (213.5, 0.22))
        net = _pvf_net(v * u / 230, supply, map; bus=Dict{String,Any}("v_declared" => v), kw...)
        net, _ = _pvf_augment(net; other_voltage="scale")
        r = solve_opf(net; solver_options=SOLVER_TIGHT_HINGE)
        @test r["termination_status"] in SOLVED_STATUSES
        r["termination_status"] in SOLVED_STATUSES || continue
        coils = [c for c in values(r["ibr"]["pv"]) if c isa AbstractDict && haskey(c, "qg")]
        @test length(coils) == length(net["ibr"]["pv"]["s_max"])
        @test all(c -> isapprox(c["qg"], q * PVF_S; atol=PVF_ATOL_VAR), coils)
        @test all(c -> isapprox(c["pg"], 0.4PVF_S; atol=PVF_ATOL_VAR), coils)  # no curtailment
    end
end
