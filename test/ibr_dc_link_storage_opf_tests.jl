using Test, BMOPFTools, JuMP, Ipopt

# What the default DC-link range lets a coupled battery do in the OPF. The case
# is one bus whose voltage the source fixes, with no branch, so the source's
# power is the load minus the battery's injection and the optimum follows from
# the prices and the limits.

isdefined(@__MODULE__, :SOLVER_TIGHT) || include("tolerances.jl")
isdefined(@__MODULE__, :_dcl_augment) || include("ibr_dc_link_fixture.jl")

# As in multiperiod_opf_tests.jl: Ipopt's default `compl_inf_tol` is absolute
# and stops short of an active energy bound.
const _DCL_OPT = optimizer_with_attributes(Ipopt.Optimizer, SOLVER_TIGHT...,
                                           "compl_inf_tol" => 1e-11)
# Powers and energies are thousands of W or Wh and closed-form; this catches any
# wrong bound, which would move them by kilowatts.
const _DCL_CLOSED_FORM_RTOL = 1e-6
const _DCL_ZERO_ATOL = 1e-2    # W or Wh, for a closed-form zero

_dcl_net_power(r) = sum(r["ibr"]["x"][t]["pg"] for t in ("a", "b", "c"))

@testset "DC-link default — a battery charges at a negative price" begin
    # Paid 0.1 per kWh drawn, the battery charges as fast as it may: 15 kW from
    # its ratings, so the source delivers 3 + 15 kW and the cost is −1.8 per h.
    # A declared p_dc_min of −6 kW, or per-leg limits summing to −6 kW, caps it
    # at 3 + 6 kW: −0.9 per h. Declared at zero, it cannot charge: −0.3 per h.
    for (extra, net_w) in (((;), -15000.0), ((; p_dc_min=-6000.0), -6000.0),
                           ((; p_min=[-1000.0, -2000.0, -3000.0]), -6000.0),
                           ((; p_dc_min=0.0), 0.0))
        _, _, net, _ = _dcl_augment(; prime_mover="BATTERY", price=[-0.1], extra...)
        r = solve_opf(get_snapshot(net, 1); optimizer=_DCL_OPT)
        @test r["termination_status"] in SOLVED_STATUSES
        @test isapprox(_dcl_net_power(r), net_w; rtol=_DCL_CLOSED_FORM_RTOL, atol=_DCL_ZERO_ATOL)
        @test isapprox(r["objective"], -0.1 * (3000.0 - net_w) / 1000;
                       rtol=_DCL_CLOSED_FORM_RTOL)
    end
end

@testset "DC-link default — a generic device takes no net power" begin
    # Paid to draw power, with each leg allowed to absorb 2 kW, it still has no
    # declared store: the source delivers the 3 kW load only, −0.3 per h.
    _, _, net, _ = _dcl_augment(; prime_mover="GENERIC", price=[-0.1], p_min=fill(-2000.0, 3))
    r = solve_opf(get_snapshot(net, 1); optimizer=_DCL_OPT)
    @test r["termination_status"] in SOLVED_STATUSES
    @test isapprox(_dcl_net_power(r), 0.0; atol=_DCL_ZERO_ATOL)
    @test isapprox(r["objective"], -0.3; rtol=_DCL_CLOSED_FORM_RTOL)
end

@testset "DC-link default — charge and discharge over two periods" begin
    # Prices 0.1 then 0.5 per kWh, one hour each, 20 kWh starting empty and
    # returning to empty: charge at the limit, then return the same energy.
    # The DC-link bound (−15 kW, or −6 kW declared) and the energy balance must
    # act on the same net power, with charging negative.
    for (extra, w) in (((;), 15000.0), ((; p_dc_min=-6000.0), 6000.0))
        _, _, net, _ = _dcl_augment(; prime_mover="BATTERY", price=[0.1, 0.5], extra...)
        r = solve_multiperiod_opf(net; duration_hours=1.0, optimizer=_DCL_OPT,
            storage=[MultiperiodStorage(ibr="x", energy_capacity_wh=20000,
                                        initial_energy_wh=0)])
        @test r["termination_status"] in SOLVED_STATUSES
        b = r["storage"]["x"]
        @test isapprox(b["power_w"], [-w, w]; rtol=_DCL_CLOSED_FORM_RTOL)
        @test isapprox(b["energy_wh"], [0.0, w, 0.0];
                       rtol=_DCL_CLOSED_FORM_RTOL, atol=_DCL_ZERO_ATOL)
        @test isapprox(_dcl_net_power.(r["periods"]), [-w, w]; rtol=_DCL_CLOSED_FORM_RTOL)
        @test isapprox(r["objective"], 0.1 * (3 + w / 1000) + 0.5 * (3 - w / 1000);
                       rtol=_DCL_CLOSED_FORM_RTOL)
    end
end
