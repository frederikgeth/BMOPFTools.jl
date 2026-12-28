using Test, BMOPFTools, JuMP, Ipopt

# An IBR whose Volt-var curve augmentation filled, at a source that holds its
# voltage. The expected reactive power is the preset's curve, evaluated by hand
# at that voltage. The device-level rules are in `ibr_volt_var_box_tests.jl`.

isdefined(@__MODULE__, :_vvb_net) || include("ibr_volt_var_box_fixture.jl")

# Largest gap in var between the solved Q and the kinked curve. The softplus
# tail of a hinge at distance d is slope·ε·exp(-d/ε) with ε = 2e-3 × the mean
# breakpoint, about 0.45 V. The steepest ramp here (New Zealand, 333 var/V) is
# read 4.5 V from its knots, which gives 7e-3 var.
const VVB_ATOL_VAR = 0.05

@testset "Volt-var default box — the OPF follows the curve" begin
    box = 0.4VVB_S * tan(acos(0.90))                  # 969 var
    for p in _vvb_inverter_presets(), per_unit in (true, false)
        v1, _, v3, v4 = p.volt_var_breakpoints_V
        absorb, inject = p.volt_var_q_limits .* VVB_S
        for (v, q) in ((v1 - 10, inject), (v4 + 10, absorb), ((v3 + v4) / 2, absorb / 2))
            net, _ = _vvb_augment(_vvb_net(; v); region=p.config_region)
            r = solve_opf(net; per_unit, solver_options=SOLVER_TIGHT_HINGE)
            @test r["termination_status"] in SOLVED_STATUSES
            r["termination_status"] in SOLVED_STATUSES || continue
            coil = r["ibr"]["pv"]["a"]
            @test coil["qg"] ≈ q atol=VVB_ATOL_VAR
            # The rating leaves room for all available power beside this Q
            # (0.4² + 0.6² < 1), so none is curtailed.
            @test coil["pg"] ≈ 0.4VVB_S atol=VVB_ATOL_VAR
            # With the power-factor box declared, the same point is infeasible:
            # the engine drops neither the box nor the curve.
            abs(q) > box || continue
            net, _ = _vvb_augment(_vvb_net(; v, q_min=[-box], q_max=[box]);
                                  region=p.config_region)
            r = solve_opf(net; per_unit, solver_options=SOLVER_TIGHT_HINGE)
            @test r["termination_status"] ∉ SOLVED_STATUSES
        end
    end
end

@testset "Volt-var default box — the rating curtails active power" begin
    # All of the rating available at 268 V: Q = -0.6 s leaves P = 0.8 s.
    net, _ = _vvb_augment(_vvb_net(v=268.0, p_avail=VVB_S))
    r = solve_opf(net; solver_options=SOLVER_TIGHT_HINGE)
    @test r["termination_status"] in SOLVED_STATUSES
    @test r["ibr"]["pv"]["a"]["qg"] ≈ -0.6VVB_S atol=VVB_ATOL_VAR
    @test r["ibr"]["pv"]["a"]["pg"] ≈ 0.8VVB_S atol=VVB_ATOL_VAR
end
