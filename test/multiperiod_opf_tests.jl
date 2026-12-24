using Test, BMOPFTools, JuMP, Ipopt, JSON3

# solve_multiperiod_opf and MultiperiodStorage.
#
# Expected values come from evidence independent of the driver:
# - closed-form arbitrage on a single bus, where the source's power is the load
#   minus the battery's injection exactly (the bus voltage is fixed by the
#   source and there is no branch), so the optimal schedule and its cost follow
#   by hand from the prices, the efficiencies and the limits;
# - a storage-free horizon, which must reproduce independent solve_opf runs
#   period by period (the periods share nothing);
# - conservation: the energy trajectory must match the IBR powers that the
#   ordinary result extraction reports in SI units.

isdefined(@__MODULE__, :SOLVER_TIGHT) || include("tolerances.jl")

# SOLVER_TIGHT plus a tight absolute complementarity tolerance. Ipopt's default
# `compl_inf_tol` (1e-4) is absolute in model coordinates; with the storage
# energy bound active it let a SOLVER_TIGHT solve stop 0.17 Wh short of a 3 kWh
# capacity (complementarity gap 2.4e-4, measured December 2026), because the
# scaled test that `tol` controls divides by large multipliers.
const _MP_OPT = optimizer_with_attributes(Ipopt.Optimizer, SOLVER_TIGHT...,
                                          "compl_inf_tol" => 1e-11)

# Closed-form comparisons on SOLVER_TIGHT solves. The objective and energies
# below are exact rationals of the data; the solve agrees to 6e-11 relative
# or better (measured December 2026), so 1e-7 leaves three orders of margin and
# still catches any wrong coefficient (an efficiency or duration error moves
# the objective by percent).
const _MP_CLOSED_FORM_RTOL = 1e-7
# Absolute part for powers and energies whose closed-form value is zero
# (an idle battery, an empty state): watts or watt-hours. The solve leaves such
# quantities below 2e-6 W (measured); 1e-3 W is far below any rating used here (kW).
const _MP_ZERO_ATOL = 1e-3
# Equivalence of a storage-free joint solve with independent single-period
# solves: two different models (one T times the other's size) of the same
# optimum, each solved as _MP_OPT. Measured December 2026: 1.3e-11 relative on
# the period cost and 2e-9 V on voltage magnitudes.
const _MP_EQUIVALENCE_RTOL = 1e-6
const _MP_EQUIVALENCE_ATOL_V = 1e-6   # volts

# One bus, a stiff three-phase source with a time-varying energy price
# (currency/kWh, via a time_series on its `cost`), a 2 kW load and a
# single-phase battery inverter on phase a.
function _mp_bus(prices; p_min=-5000.0, s_max=5000.0)
    parse_bmopf("""
    {"bus":{"src":{"terminal_names":["a","b","c","n"],"perfectly_grounded_terminals":["n"]}},
     "voltage_source":{"grid":{"bus":"src","terminal_map":["a","b","c"],
       "v_magnitude":[230.0,230.0,230.0],"v_angle":[0.0,-2.0944,2.0944],
       "cost":[1.0,1.0,1.0],"time_series":{"cost":"price"}}},
     "load":{"ld":{"bus":"src","terminal_map":["a","n"],"configuration":"WYE",
       "p_nom":[2000.0],"q_nom":[0.0]}},
     "ibr":{"bess":{"bus":"src","terminal_map":["a","n"],"topology":"SINGLE_PHASE",
       "prime_mover":"BESS","s_max":[$s_max],"p_min":[$p_min],"p_max":[5000.0],
       "cost":[0.0]}},
     "time_series":{"price":{"values":$(prices)}}}
    """; from_string=true)
end

_mp_solve(net; kwargs...) = solve_multiperiod_opf(net; optimizer=_MP_OPT, kwargs...)
_mp_solved(r) = r["termination_status"] in SOLVED_STATUSES

@testset "MultiperiodStorage — constructor domain" begin
    s = MultiperiodStorage(ibr="b", energy_capacity_wh=1000)
    @test s.final_energy_wh === :cyclic && s.initial_energy_wh === nothing
    @test BMOPFTools._storage_is_lossless(s)
    @test !BMOPFTools._storage_is_lossless(
        MultiperiodStorage(ibr="b", energy_capacity_wh=1000, charge_efficiency=0.95))
    @test MultiperiodStorage(ibr="b", energy_capacity_wh=1000, initial_energy_wh=0,
                             final_energy_wh=nothing).final_energy_wh === nothing
    bad = [
        (ibr="", energy_capacity_wh=1000),
        (ibr="b", energy_capacity_wh=0),
        (ibr="b", energy_capacity_wh=Inf),
        (ibr="b", energy_capacity_wh=1000, min_energy_wh=1000),
        (ibr="b", energy_capacity_wh=1000, min_energy_wh=-1),
        (ibr="b", energy_capacity_wh=1000, charge_efficiency=0),
        (ibr="b", energy_capacity_wh=1000, discharge_efficiency=1.01),
        (ibr="b", energy_capacity_wh=1000, initial_energy_wh=1001),
        (ibr="b", energy_capacity_wh=1000, initial_energy_wh=0, final_energy_wh=2000),
        (ibr="b", energy_capacity_wh=1000, final_energy_wh=:free),
        # a free start needs a cyclic end, or the start is unanchored
        (ibr="b", energy_capacity_wh=1000, final_energy_wh=500),
    ]
    for kw in bad
        @test_throws ArgumentError MultiperiodStorage(; kw...)
    end
end

@testset "solve_multiperiod_opf — argument refusals" begin
    net = _mp_bus([0.1, 0.3])
    st(; kw...) = [MultiperiodStorage(; ibr="bess", energy_capacity_wh=3000,
                                      initial_energy_wh=0, kw...)]
    @test_throws UndefKeywordError solve_multiperiod_opf(net; optimizer=_MP_OPT)
    @test_throws ArgumentError _mp_solve(net; duration_hours=[1.0])          # 1 for 2
    @test_throws ArgumentError _mp_solve(net; duration_hours=[1.0, 0.0])
    @test_throws ArgumentError _mp_solve(net; duration_hours=1.0, periods=Int[])
    @test_throws ArgumentError _mp_solve(net; duration_hours=1.0, periods=[1, 3])
    @test_throws ArgumentError _mp_solve(net; duration_hours=1.0,
        storage=[MultiperiodStorage(ibr="nope", energy_capacity_wh=1)])
    @test_throws ArgumentError _mp_solve(net; duration_hours=1.0,
        storage=vcat(st(), st()))
    @test_throws ArgumentError _mp_solve(net; duration_hours=1.0, storage=["bess"])
    dc = deepcopy(net); dc["ibr"]["bess"]["dc_bus"] = "d1"
    @test_throws ArgumentError _mp_solve(dc; duration_hours=1.0, storage=st())
    # a static network has no steps; the vector form refuses time-series periods
    @test_throws ArgumentError _mp_solve(get_snapshot(net, 1); duration_hours=1.0)
    @test_throws ArgumentError _mp_solve([net, net]; duration_hours=1.0)
    @test_throws ArgumentError _mp_solve(Dict{String,Any}[]; duration_hours=1.0)
    # referenced profiles of different lengths leave "step t" ambiguous
    uneven = deepcopy(net)
    uneven["load"]["ld"]["time_series"] = Dict{String,Any}("p_nom" => "shape")
    uneven["time_series"]["shape"] = Dict{String,Any}("values" => [1.0, 1.0, 1.0])
    @test_throws ArgumentError _mp_solve(uneven; duration_hours=1.0)
end

@testset "solve_multiperiod_opf — closed-form lossless arbitrage" begin
    # Prices 0.1 then 0.3 per kWh, Δt = 1 h, a 3 kWh battery that starts
    # empty and must end where it started. It charges 3 kWh in the cheap hour
    # and returns it in the dear one (the 5 kW inverter is not limiting):
    # cost = 0.1·(2 + 3) + 0.3·(2 − 3) = 0.2.
    r = _mp_solve(_mp_bus([0.1, 0.3]); duration_hours=1.0,
        storage=[MultiperiodStorage(ibr="bess", energy_capacity_wh=3000,
                                    initial_energy_wh=0)])
    @test _mp_solved(r)
    @test isapprox(r["objective"], 0.2; rtol=_MP_CLOSED_FORM_RTOL)
    @test isapprox(r["period_cost"], [0.5, -0.3]; rtol=_MP_CLOSED_FORM_RTOL)
    b = r["storage"]["bess"]
    @test b["status"] == "lossless"
    @test isapprox(b["energy_wh"], [0.0, 3000.0, 0.0];
                   rtol=_MP_CLOSED_FORM_RTOL, atol=_MP_ZERO_ATOL)
    @test isapprox(b["power_w"], [-3000.0, 3000.0]; rtol=_MP_CLOSED_FORM_RTOL)
    @test r["t_index"] == [1, 2] && r["duration_hours"] == [1.0, 1.0]
    # a period result reads as a snapshot result: its objective is its rate
    @test isapprox([p["objective"] for p in r["periods"]], [0.5, -0.3];
                   rtol=_MP_CLOSED_FORM_RTOL)
    @test r["provenance"]["problem"] == "multiperiod_opf"
    @test r["provenance"]["objective"] == "duration_weighted_generation_cost"
    @test length(r["provenance"]["period_case_sha256"]) == 2

    # Power-limited: a 20 kWh battery meets the 5 kW inverter rating first,
    # cost = 0.1·(2 + 5) + 0.3·(2 − 5) = −0.2.
    r = _mp_solve(_mp_bus([0.1, 0.3]); duration_hours=1.0,
        storage=[MultiperiodStorage(ibr="bess", energy_capacity_wh=20000,
                                    initial_energy_wh=0)])
    @test isapprox(r["objective"], -0.2; rtol=_MP_CLOSED_FORM_RTOL)
    @test isapprox(r["storage"]["bess"]["power_w"], [-5000.0, 5000.0];
                   rtol=_MP_CLOSED_FORM_RTOL)

    # Unequal durations, 2 h then 0.5 h: discharging 5 kW for 0.5 h returns
    # 2.5 kWh, so the battery charges only 2.5 kWh at 1.25 kW over 2 h:
    # cost = 2·0.1·(2 + 1.25) + 0.5·0.3·(2 − 5) = 0.2.
    r = _mp_solve(_mp_bus([0.1, 0.3]); duration_hours=[2.0, 0.5],
        storage=[MultiperiodStorage(ibr="bess", energy_capacity_wh=3000,
                                    initial_energy_wh=0)])
    @test isapprox(r["objective"], 0.2; rtol=_MP_CLOSED_FORM_RTOL)
    @test isapprox(r["storage"]["bess"]["power_w"], [-1250.0, 5000.0];
                   rtol=_MP_CLOSED_FORM_RTOL)
    @test isapprox(r["period_cost"], [0.65, -0.45]; rtol=_MP_CLOSED_FORM_RTOL)

    # Free start with a cyclic end: the optimizer picks the start, and the
    # cost is the same as starting empty.
    r = _mp_solve(_mp_bus([0.1, 0.3]); duration_hours=1.0,
        storage=[MultiperiodStorage(ibr="bess", energy_capacity_wh=3000)])
    @test isapprox(r["objective"], 0.2; rtol=_MP_CLOSED_FORM_RTOL)
    e = r["storage"]["bess"]["energy_wh"]
    @test isapprox(e[1], e[3]; rtol=_MP_CLOSED_FORM_RTOL, atol=_MP_ZERO_ATOL)
    @test isapprox(e[2] - e[1], 3000.0; rtol=_MP_CLOSED_FORM_RTOL)

    # SI coordinates give the same schedule as the per-unit default.
    r = _mp_solve(_mp_bus([0.1, 0.3]); duration_hours=1.0, per_unit=false,
        storage=[MultiperiodStorage(ibr="bess", energy_capacity_wh=3000,
                                    initial_energy_wh=0)])
    @test isapprox(r["objective"], 0.2; rtol=_MP_CLOSED_FORM_RTOL)
    @test r["provenance"]["per_unit"] == false
end

@testset "solve_multiperiod_opf — closed-form lossy storage" begin
    st = [MultiperiodStorage(ibr="bess", energy_capacity_wh=3000, initial_energy_wh=0,
                             charge_efficiency=0.9, discharge_efficiency=0.9)]
    # Profitable round trip (0.3·0.81 > 0.1): fill 3 kWh by drawing
    # 3000/0.9 W for an hour, return 0.9·3000 W in the next:
    # cost = 0.1·(2 + 10/3) + 0.3·(2 − 2.7) = 0.32333…
    r = _mp_solve(_mp_bus([0.1, 0.3]); duration_hours=1.0, storage=st)
    @test _mp_solved(r)
    @test isapprox(r["objective"], 0.1 * (2 + 10 / 3) + 0.3 * (2 - 2.7);
                   rtol=_MP_CLOSED_FORM_RTOL)
    b = r["storage"]["bess"]
    @test b["status"] == "exact"
    @test isapprox(b["charge_w"], [3000 / 0.9, 0.0];
                   rtol=_MP_CLOSED_FORM_RTOL, atol=_MP_ZERO_ATOL)
    @test isapprox(b["discharge_w"], [0.0, 2700.0];
                   rtol=_MP_CLOSED_FORM_RTOL, atol=_MP_ZERO_ATOL)
    @test isapprox(b["energy_wh"], [0.0, 3000.0, 0.0];
                   rtol=_MP_CLOSED_FORM_RTOL, atol=_MP_ZERO_ATOL)

    # The same with an unlimited rating: the P limits bound the split powers (#897).
    net = _mp_bus([0.1, 0.3]); net["ibr"]["bess"]["s_max"] = [Inf]
    r = _mp_solve(net; duration_hours=1.0, storage=st)
    @test isapprox(r["objective"], 0.1 * (2 + 10 / 3) + 0.3 * (2 - 2.7);
                   rtol=_MP_CLOSED_FORM_RTOL)

    # Unprofitable (0.11·0.81 < 0.1): the battery stays idle,
    # cost = 0.1·2 + 0.11·2 = 0.42.
    r = _mp_solve(_mp_bus([0.1, 0.11]); duration_hours=1.0, storage=st)
    @test isapprox(r["objective"], 0.42; rtol=_MP_CLOSED_FORM_RTOL)
    @test isapprox(r["storage"]["bess"]["power_w"], [0.0, 0.0]; atol=_MP_ZERO_ATOL)
    @test r["storage"]["bess"]["status"] == "exact"

    # A negative price rewards wasting energy: the relaxation then charges and
    # discharges at once (here at the 5 kW bound in hour 1), which is not
    # realizable, and the result says so instead of hiding it.
    r = _mp_solve(_mp_bus([-0.2, 0.3]); duration_hours=1.0, storage=st)
    @test _mp_solved(r)
    @test r["storage"]["bess"]["status"] == "simultaneous"
    @test r["storage"]["bess"]["max_simultaneous_w"] > 1000.0
end

@testset "solve_multiperiod_opf — infeasible end condition" begin
    # The inverter cannot charge (p_min = 0), so an empty battery cannot end
    # with 3 kWh: no feasible schedule exists.
    r = _mp_solve(_mp_bus([0.1, 0.3]; p_min=0.0); duration_hours=1.0,
        storage=[MultiperiodStorage(ibr="bess", energy_capacity_wh=3000,
                                    initial_energy_wh=0, final_energy_wh=3000)])
    @test !_mp_solved(r)
    @test r["termination_status"] in ("LOCALLY_INFEASIBLE", "INFEASIBLE")
    # No energy value is read from a stop that is not a local optimum.
    @test !haskey(r["storage"]["bess"], "energy_value_per_kwh")
end

# A four-wire feeder (test/data/case_development/feeder.json) with a dispatchable
# DER, a three-step load profile and, for the storage cases, a battery inverter
# at the far bus.
function _mp_feeder(; battery=false)
    net = parse_bmopf(joinpath(@__DIR__, "data", "case_development", "feeder.json"))
    for load in values(net["load"])
        load["time_series"] = Dict{String,Any}("p_nom" => "shape", "q_nom" => "shape")
    end
    net["generator"] = Dict{String,Any}("der_far" => Dict{String,Any}(
        "bus" => "far", "terminal_map" => ["1", "2", "3", "n"],
        "configuration" => "WYE", "p_min" => zeros(3), "p_max" => fill(3000.0, 3),
        "q_min" => fill(-1000.0, 3), "q_max" => fill(1000.0, 3),
        "cost" => fill(0.10, 3), "time_series" => Dict{String,Any}("cost" => "der_price")))
    net["time_series"] = Dict{String,Any}(
        "shape" => Dict{String,Any}("values" => [0.5, 1.0, 0.8]),
        "der_price" => Dict{String,Any}("values" => [1.0, 4.0, 2.0]))
    if battery
        net["ibr"] = Dict{String,Any}("bess" => Dict{String,Any}(
            "bus" => "far", "terminal_map" => ["1", "n"], "topology" => "SINGLE_PHASE",
            "prime_mover" => "BESS", "s_max" => [4000.0], "p_min" => [-4000.0],
            "p_max" => [4000.0], "cost" => [0.0]))
    end
    return net
end

@testset "solve_multiperiod_opf — storage-free horizon equals independent solves" begin
    net = _mp_feeder()
    r = _mp_solve(net; duration_hours=[1.0, 2.0, 0.5])
    @test _mp_solved(r)
    @test isempty(r["storage"])
    for t in 1:3
        single = solve_opf(net; optimizer=_MP_OPT, t_index=t)
        @test single["termination_status"] in SOLVED_STATUSES
        p = r["periods"][t]
        @test isapprox(p["objective"], single["objective"]; rtol=_MP_EQUIVALENCE_RTOL)
        @test isapprox(r["period_cost"][t], r["duration_hours"][t] * single["objective"];
                       rtol=_MP_EQUIVALENCE_RTOL)
        for (bus, terms) in single["bus"], (term, v) in terms
            v isa Dict && haskey(v, "vm") || continue
            @test isapprox(p["bus"][bus][term]["vm"], v["vm"]; atol=_MP_EQUIVALENCE_ATOL_V)
        end
        # the period result is a full snapshot result: profile it as one
        @test isempty(errors(profile_solution(get_snapshot(net, t), p)))
    end
    @test isapprox(r["objective"], sum(r["period_cost"]); rtol=RTOL_IDENTITY)

    # A subset of steps, in the order given.
    sub = _mp_solve(net; duration_hours=1.0, periods=[3, 1])
    @test sub["t_index"] == [3, 1]
    @test isapprox(sub["periods"][1]["objective"], r["periods"][3]["objective"];
                   rtol=_MP_EQUIVALENCE_RTOL)

    # The vector form solves the same periods.
    vec = _mp_solve([get_snapshot(net, t) for t in 1:3]; duration_hours=[1.0, 2.0, 0.5])
    @test vec["t_index"] === nothing
    @test isapprox(vec["objective"], r["objective"]; rtol=_MP_EQUIVALENCE_RTOL)
end

@testset "solve_multiperiod_opf — storage on a feeder: conservation and value" begin
    net = _mp_feeder(battery=true)
    dur = [1.0, 2.0, 0.5]
    # Without storage the battery inverter would be a free zero-cost source,
    # so the comparison case removes it: an idle battery is then a feasible
    # schedule of the storage problem with exactly this cost.
    no_battery = deepcopy(net); delete!(no_battery, "ibr")
    base = _mp_solve(no_battery; duration_hours=dur)
    @test _mp_solved(base)
    for (η, status) in ((1.0, "lossless"), (0.92, "exact"))
        r = _mp_solve(net; duration_hours=dur,
            storage=[MultiperiodStorage(ibr="bess", energy_capacity_wh=5000,
                initial_energy_wh=1000, charge_efficiency=η, discharge_efficiency=η)])
        @test _mp_solved(r)
        b = r["storage"]["bess"]
        @test b["status"] == status
        # The battery idle is a feasible schedule of the same problem, so the
        # optimum with storage cannot cost more than without it.
        @test r["objective"] <= base["objective"] * (1 + _MP_EQUIVALENCE_RTOL)
        # Conservation against the ordinary SI extraction of the IBR power.
        pg = [sum(ph["pg"] for ph in values(p["ibr"]["bess"])) for p in r["periods"]]
        @test isapprox(b["power_w"], pg; rtol=_MP_CLOSED_FORM_RTOL, atol=_MP_ZERO_ATOL)
        ΔE = diff(b["energy_wh"])
        if η == 1.0
            @test isapprox(ΔE, -dur .* pg; rtol=_MP_CLOSED_FORM_RTOL, atol=_MP_ZERO_ATOL)
        else
            @test isapprox(pg, b["discharge_w"] .- b["charge_w"];
                           rtol=_MP_CLOSED_FORM_RTOL, atol=_MP_ZERO_ATOL)
            @test isapprox(ΔE, dur .* (η .* b["charge_w"] .- b["discharge_w"] ./ η);
                           rtol=_MP_CLOSED_FORM_RTOL, atol=_MP_ZERO_ATOL)
        end
        @test isapprox(b["energy_wh"][1], 1000.0; rtol=_MP_CLOSED_FORM_RTOL)
        @test isapprox(b["energy_wh"][end], b["energy_wh"][1];
                       rtol=_MP_CLOSED_FORM_RTOL, atol=_MP_ZERO_ATOL)
        @test all(e -> -_MP_ZERO_ATOL <= e <= 5000.0 + _MP_ZERO_ATOL, b["energy_wh"])
        for t in 1:3
            @test isempty(errors(profile_solution(get_snapshot(net, t), r["periods"][t])))
        end
    end
end

@testset "solve_multiperiod_opf — hooks" begin
    net = _mp_bus([0.1, 0.3])
    seen = Int[]
    # A coupling constraint caps the battery's charging energy at 1 kWh, and the
    # returned expression adds a fixed 0.05 to the objective. Closed form:
    # charge 1 kWh then return it, cost = 0.1·3 + 0.3·1 + 0.05 = 0.65.
    r = _mp_solve(net; duration_hours=1.0,
        storage=[MultiperiodStorage(ibr="bess", energy_capacity_wh=3000,
                                    initial_energy_wh=0)],
        model_hook! = (ctx, k) -> push!(seen, k),
        coupling_hook! = (model, ctxs) -> begin
            @test length(ctxs) == 2
            sb = opf_coordinate_bases(ctxs[1], "src").power
            p1 = opf_object(ctxs[1], opf_ibr_power_key("bess", 1))
            @constraint(model, -p1 <= 1000.0 / sb)
            JuMP.AffExpr(0.05)
        end)
    @test seen == [1, 2]
    @test isapprox(r["objective"], 0.65; rtol=_MP_CLOSED_FORM_RTOL)
    @test r["provenance"]["objective"] == "custom"
    @test isapprox(r["storage"]["bess"]["power_w"], [-1000.0, 1000.0];
                   rtol=_MP_CLOSED_FORM_RTOL)
end

@testset "solve_multiperiod_opf — result serializes" begin
    r = _mp_solve(_mp_bus([0.1, 0.3]); duration_hours=1.0,
        storage=[MultiperiodStorage(ibr="bess", energy_capacity_wh=3000,
                                    initial_energy_wh=0, charge_efficiency=0.9)])
    back = JSON3.read(JSON3.write(r), Dict{String,Any})
    @test back["termination_status"] == r["termination_status"]
    @test back["storage"]["bess"]["status"] == r["storage"]["bess"]["status"]
    @test Float64.(back["storage"]["bess"]["energy_wh"]) == r["storage"]["bess"]["energy_wh"]
    @test length(back["periods"]) == 2
end

# ── Ramp limits ──────────────────────────────────────────────────────────────

# One bus: a stiff source at 0.2/kWh, a constant 4 kW load on phase a, and a
# cheaper single-phase generator (0.1/kWh, up to 4 kW, ceiling scaled by the
# `avail` profile). Without a ramp limit the generator runs at its ceiling in
# every period, and the source supplies (or is credited for) the rest, so each
# ramp case below has a hand-computed optimum.
function _mp_gen_bus(avail; load=[1.0, 1.0], gen_cost=0.1)
    parse_bmopf("""
    {"bus":{"src":{"terminal_names":["a","b","c","n"],"perfectly_grounded_terminals":["n"]}},
     "voltage_source":{"grid":{"bus":"src","terminal_map":["a","b","c"],
       "v_magnitude":[230.0,230.0,230.0],"v_angle":[0.0,-2.0944,2.0944],
       "cost":[0.2,0.2,0.2]}},
     "load":{"ld":{"bus":"src","terminal_map":["a","n"],"configuration":"WYE",
       "p_nom":[4000.0],"q_nom":[0.0],"time_series":{"p_nom":"load"}}},
     "generator":{"g":{"bus":"src","terminal_map":["a","n"],"configuration":"WYE",
       "p_min":[0.0],"p_max":[4000.0],"q_min":[0.0],"q_max":[0.0],
       "cost":[$gen_cost],"time_series":{"p_max":"avail"}}},
     "time_series":{"avail":{"values":$(avail)},"load":{"values":$(load)}}}
    """; from_string=true)
end

_mp_gen_p(r) = [sum(ph["pg"] for ph in values(p["generator"]["g"])) for p in r["periods"]]

@testset "MultiperiodRamp — constructor domain" begin
    r = MultiperiodRamp(device="g", kind=:generator, up_w_per_h=10)
    @test r.down_w_per_h === nothing && r.initial_power_w === nothing
    for kw in [(device="g", kind=:load, up_w_per_h=1),
               (device="", kind=:generator, up_w_per_h=1),
               (device="g", kind=:generator),
               (device="g", kind=:generator, up_w_per_h=-1),
               (device="g", kind=:generator, down_w_per_h=Inf),
               (device="g", kind=:generator, up_w_per_h=1, initial_power_w=NaN)]
        @test_throws ArgumentError MultiperiodRamp(; kw...)
    end
end

@testset "solve_multiperiod_opf — closed-form ramp limits" begin
    up = MultiperiodRamp(device="g", kind=:generator, up_w_per_h=1500)
    down = MultiperiodRamp(device="g", kind=:generator, down_w_per_h=1500)

    # Unconstrained reference: ceiling 1 kW then 4 kW, the generator follows it:
    # cost = (0.1·1 + 0.2·3) + (0.1·4 + 0.2·0) = 1.1.
    r = _mp_solve(_mp_gen_bus([0.25, 1.0]); duration_hours=1.0)
    @test isapprox(r["objective"], 1.1; rtol=_MP_CLOSED_FORM_RTOL)
    @test isempty(r["ramps"])

    # Up-ramp 1.5 kW/h over a 1 h step: 1 kW then 2.5 kW,
    # cost = (0.1·1 + 0.2·3) + (0.1·2.5 + 0.2·1.5) = 1.25.
    r = _mp_solve(_mp_gen_bus([0.25, 1.0]); duration_hours=1.0, ramps=[up])
    @test _mp_solved(r)
    @test isapprox(r["objective"], 1.25; rtol=_MP_CLOSED_FORM_RTOL)
    @test isapprox(_mp_gen_p(r), [1000.0, 2500.0]; rtol=_MP_CLOSED_FORM_RTOL)
    rr = only(r["ramps"])
    @test rr["kind"] == "generator" && rr["device"] == "g"
    @test isapprox(rr["power_w"], _mp_gen_p(r); rtol=_MP_CLOSED_FORM_RTOL)
    @test isapprox(rr["change_w"], [1500.0]; rtol=_MP_CLOSED_FORM_RTOL)
    @test rr["interval_hours"] == [1.0]

    # A rating written as unlimited must not weaken the ramp (#897).
    net = _mp_gen_bus([0.25, 1.0]); net["generator"]["g"]["s_max"] = [Inf]
    r = _mp_solve(net; duration_hours=1.0, ramps=[up])
    @test _mp_solved(r)
    @test isapprox(_mp_gen_p(r), [1000.0, 2500.0]; rtol=_MP_CLOSED_FORM_RTOL)
    @test isapprox(only(r["ramps"])["change_w"], [1500.0]; rtol=_MP_CLOSED_FORM_RTOL)

    # Down-ramp: the ceiling falls to 1 kW, so the first period may run at
    # most 2.5 kW: cost = (0.1·2.5 + 0.2·1.5) + (0.1·1 + 0.2·3) = 1.25.
    r = _mp_solve(_mp_gen_bus([1.0, 0.25]); duration_hours=1.0, ramps=[down])
    @test isapprox(r["objective"], 1.25; rtol=_MP_CLOSED_FORM_RTOL)
    @test isapprox(_mp_gen_p(r), [2500.0, 1000.0]; rtol=_MP_CLOSED_FORM_RTOL)
    # The up-only limit does not bind on a falling ceiling.
    r = _mp_solve(_mp_gen_bus([1.0, 0.25]); duration_hours=1.0, ramps=[up])
    @test isapprox(_mp_gen_p(r), [4000.0, 1000.0]; rtol=_MP_CLOSED_FORM_RTOL)

    # Unequal durations 0.5 h and 1.5 h: the step spans (0.5 + 1.5)/2 = 1 h
    # between period midpoints, so the generator again reaches 2.5 kW:
    # cost = 0.5·(0.1·1 + 0.2·3) + 1.5·(0.1·2.5 + 0.2·1.5) = 1.175.
    r = _mp_solve(_mp_gen_bus([0.25, 1.0]); duration_hours=[0.5, 1.5], ramps=[up])
    @test isapprox(r["objective"], 1.175; rtol=_MP_CLOSED_FORM_RTOL)
    @test isapprox(_mp_gen_p(r), [1000.0, 2500.0]; rtol=_MP_CLOSED_FORM_RTOL)
    @test only(r["ramps"])["interval_hours"] == [1.0]

    # Initial power 0 W with a full ceiling: 1.5 kW, then 3 kW:
    # cost = (0.1·1.5 + 0.2·2.5) + (0.1·3 + 0.2·1) = 1.15.
    r = _mp_solve(_mp_gen_bus([1.0, 1.0]); duration_hours=1.0,
        ramps=[MultiperiodRamp(device="g", kind=:generator, up_w_per_h=1500,
                               initial_power_w=0)])
    @test isapprox(r["objective"], 1.15; rtol=_MP_CLOSED_FORM_RTOL)
    @test isapprox(_mp_gen_p(r), [1500.0, 3000.0]; rtol=_MP_CLOSED_FORM_RTOL)
    rr = only(r["ramps"])
    @test isapprox(rr["change_w"], [1500.0, 1500.0]; rtol=_MP_CLOSED_FORM_RTOL)
    @test rr["interval_hours"] == [1.0, 1.0]

    # A voltage-source ramp. The generator now costs 0.5/kWh, so the source
    # (0.2) serves the load (1 kW then 4 kW) unless its import may rise only
    # 1.5 kW/h; the generator covers the remaining 1.5 kW:
    # cost = 0.2·1 + (0.2·2.5 + 0.5·1.5) = 1.45.
    r = _mp_solve(_mp_gen_bus([1.0, 1.0]; load=[0.25, 1.0], gen_cost=0.5);
        duration_hours=1.0,
        ramps=[MultiperiodRamp(device="grid", kind=:voltage_source, up_w_per_h=1500)])
    @test isapprox(r["objective"], 1.45; rtol=_MP_CLOSED_FORM_RTOL)
    ps = [sum(ph["ps"] for ph in values(p["voltage_source"]["grid"])) for p in r["periods"]]
    @test isapprox(only(r["ramps"])["power_w"], ps; rtol=_MP_CLOSED_FORM_RTOL)
    @test isapprox(ps, [1000.0, 2500.0]; rtol=_MP_CLOSED_FORM_RTOL)

    # An IBR ramp combined with storage on the same inverter: the arbitrage
    # case above (3 kWh, prices 0.1 then 0.3) with the inverter's power change
    # limited to 4 kW/h. Charging at −2 kW and discharging at +2 kW is the
    # largest symmetric swing; it moves 2 kWh:
    # cost = 0.1·(2 + 2) + 0.3·(2 − 2) = 0.4.
    r = _mp_solve(_mp_bus([0.1, 0.3]); duration_hours=1.0,
        storage=[MultiperiodStorage(ibr="bess", energy_capacity_wh=3000,
                                    initial_energy_wh=0)],
        ramps=[MultiperiodRamp(device="bess", kind=:ibr, up_w_per_h=4000)])
    @test isapprox(r["objective"], 0.4; rtol=_MP_CLOSED_FORM_RTOL)
    @test isapprox(r["storage"]["bess"]["power_w"], [-2000.0, 2000.0];
                   rtol=_MP_CLOSED_FORM_RTOL)
end

@testset "solve_multiperiod_opf — ramp refusals and accessor" begin
    net = _mp_gen_bus([0.25, 1.0])
    g = MultiperiodRamp(device="g", kind=:generator, up_w_per_h=1)
    @test_throws ArgumentError _mp_solve(net; duration_hours=1.0, ramps=[g, g])
    @test_throws ArgumentError _mp_solve(net; duration_hours=1.0,
        ramps=[MultiperiodRamp(device="nope", kind=:generator, up_w_per_h=1)])
    @test_throws ArgumentError _mp_solve(net; duration_hours=1.0,
        ramps=[MultiperiodRamp(device="g", kind=:ibr, up_w_per_h=1)])
    @test_throws ArgumentError _mp_solve(net; duration_hours=1.0, ramps=[1.0])
    dl = deepcopy(net); dl["voltage_source"]["grid"]["configuration"] = "DELTA"
    @test_throws ArgumentError _mp_solve(dl; duration_hours=1.0,
        ramps=[MultiperiodRamp(device="grid", kind=:voltage_source, up_w_per_h=1)])

    # The accessor's power times the local base equals the extracted SI power.
    ctx = build_opf_model(get_snapshot(net, 2); optimizer=_MP_OPT)
    P = opf_device_active_power(ctx, :generator, "g")
    sb = opf_coordinate_bases(ctx, "src").power
    optimize_opf!(ctx)
    res = extract_result(ctx)
    @test isapprox(JuMP.value(P) * sb, sum(ph["pg"] for ph in values(res["generator"]["g"]));
                   rtol=_MP_CLOSED_FORM_RTOL)
    @test_throws ArgumentError opf_device_active_power(ctx, :load, "ld")
    @test_throws ArgumentError opf_device_active_power(ctx, :generator, "nope")
end

# ── Multiperiod verification ─────────────────────────────────────────────────

_mp_codes(rep) = Set(f.code for f in rep.findings)

@testset "profile_multiperiod_solution — positive" begin
    net = _mp_bus([0.1, 0.3])
    st = [MultiperiodStorage(ibr="bess", energy_capacity_wh=3000, initial_energy_wh=0)]
    r = _mp_solve(net; duration_hours=1.0, storage=st)
    rep = profile_multiperiod_solution(net, r; storage=st)
    @test rep isa MultiperiodSolutionReport
    @test rep.results["verdict"]["status"] == "checks_passed"
    @test rep.results["verdict"]["period_status"] == ["checks_passed", "checks_passed"]
    @test isempty(errors(rep))
    b = rep.results["storage"]["bess"]
    @test b["assessed"]
    # The recomputed trajectory is the hand-computed one.
    @test isapprox(b["energy_wh"], [0.0, 3000.0, 0.0];
                   rtol=_MP_CLOSED_FORM_RTOL, atol=_MP_ZERO_ATOL)
    # The vector form profiles the same periods.
    rv = profile_multiperiod_solution([get_snapshot(net, t) for t in 1:2], r; storage=st)
    @test rv.results["verdict"]["status"] == "checks_passed"

    # A binding ramp limit is reported active, not violated.
    up = MultiperiodRamp(device="g", kind=:generator, up_w_per_h=1500)
    gnet = _mp_gen_bus([0.25, 1.0])
    rg = _mp_solve(gnet; duration_hours=1.0, ramps=[up])
    rep = profile_multiperiod_solution(gnet, rg; ramps=[up])
    @test rep.results["verdict"]["status"] == "checks_passed"
    @test "I.MP.RAMP_ACTIVE" in _mp_codes(rep)
    @test !("E.MP.RAMP_VIOLATION" in _mp_codes(rep))
    @test isapprox(only(rep.results["ramps"])["change_w"], [1500.0];
                   rtol=_MP_CLOSED_FORM_RTOL)

    # Lossy storage: the recomputation uses the efficiencies and the split.
    lossy = [MultiperiodStorage(ibr="bess", energy_capacity_wh=3000, initial_energy_wh=0,
                                charge_efficiency=0.9, discharge_efficiency=0.9)]
    r = _mp_solve(net; duration_hours=1.0, storage=lossy)
    rep = profile_multiperiod_solution(net, r; storage=lossy)
    @test rep.results["verdict"]["status"] == "checks_passed"
    @test !("W.MP.SIMULTANEOUS_CHARGE" in _mp_codes(rep))
end

@testset "profile_multiperiod_solution — negative" begin
    net = _mp_bus([0.1, 0.3])
    st = [MultiperiodStorage(ibr="bess", energy_capacity_wh=3000, initial_energy_wh=0)]
    r = _mp_solve(net; duration_hours=1.0, storage=st)
    failed(rep) = rep.results["verdict"]["status"] == "failed"

    # The same schedule checked against a smaller battery: 3 kWh stored
    # exceeds a 2 kWh capacity.
    small = [MultiperiodStorage(ibr="bess", energy_capacity_wh=2000, initial_energy_wh=0)]
    rep = profile_multiperiod_solution(net, r; storage=small)
    @test "E.MP.ENERGY_BOUND" in _mp_codes(rep) && failed(rep)
    @test "E.MP.ENERGY_BOUND" in rep.results["verdict"]["failing_codes"]

    # A declared start of 500 Wh that the result does not honor.
    start = [MultiperiodStorage(ibr="bess", energy_capacity_wh=3000, initial_energy_wh=500)]
    rep = profile_multiperiod_solution(net, r; storage=start)
    @test "E.MP.ENERGY_END_CONDITION" in _mp_codes(rep) && failed(rep)

    # A required end energy of 3 kWh: the cyclic schedule ends empty.
    full = [MultiperiodStorage(ibr="bess", energy_capacity_wh=3000, initial_energy_wh=0,
                               final_energy_wh=3000)]
    rep = profile_multiperiod_solution(net, r; storage=full)
    @test "E.MP.ENERGY_END_CONDITION" in _mp_codes(rep)

    # A reported trajectory that does not follow from the dispatch.
    bad = deepcopy(r); bad["storage"]["bess"]["energy_wh"][2] += 100.0
    rep = profile_multiperiod_solution(net, bad; storage=st)
    @test "E.MP.ENERGY_RECURSION" in _mp_codes(rep) && failed(rep)

    # A ramp tighter than the one the schedule was solved with.
    gnet = _mp_gen_bus([0.25, 1.0])
    rg = _mp_solve(gnet; duration_hours=1.0,
        ramps=[MultiperiodRamp(device="g", kind=:generator, up_w_per_h=1500)])
    tight = MultiperiodRamp(device="g", kind=:generator, up_w_per_h=1000)
    rep = profile_multiperiod_solution(gnet, rg; ramps=[tight])
    @test "E.MP.RAMP_VIOLATION" in _mp_codes(rep) && failed(rep)
    f = only(x for x in rep.findings if x.code == "E.MP.RAMP_VIOLATION")
    @test f.detail["direction"] == "up" && f.detail["period"] == 2
    @test isapprox(f.detail["change_w"], 1500.0; rtol=_MP_CLOSED_FORM_RTOL)
    # An initial power the first period departs from too fast.
    init = MultiperiodRamp(device="g", kind=:generator, down_w_per_h=100,
                           initial_power_w=3000)
    rep = profile_multiperiod_solution(gnet, rg; ramps=[init])
    @test any(x -> x.code == "E.MP.RAMP_VIOLATION" && x.detail["period"] == 1,
              rep.findings)

    # Negative price: the relaxation charges and discharges at once. The
    # schedule follows the recursion, so the verdict stands, with a warning.
    lossy = [MultiperiodStorage(ibr="bess", energy_capacity_wh=3000, initial_energy_wh=0,
                                charge_efficiency=0.9, discharge_efficiency=0.9)]
    rn = _mp_solve(_mp_bus([-0.2, 0.3]); duration_hours=1.0, storage=lossy)
    rep = profile_multiperiod_solution(_mp_bus([-0.2, 0.3]), rn; storage=lossy)
    @test "W.MP.SIMULTANEOUS_CHARGE" in _mp_codes(rep)
    @test !failed(rep)
    # A split that does not add up to the IBR's power.
    bad = deepcopy(rn); bad["storage"]["bess"]["charge_w"][1] += 50.0
    rep = profile_multiperiod_solution(_mp_bus([-0.2, 0.3]), bad; storage=lossy)
    @test any(x -> x.code == "E.MP.ENERGY_RECURSION" && x.detail["kind"] == "power_split",
              rep.findings)
end

@testset "profile_multiperiod_solution — boundaries and missing data" begin
    net = _mp_bus([0.1, 0.3])
    st = [MultiperiodStorage(ibr="bess", energy_capacity_wh=3000, initial_energy_wh=0)]
    r = _mp_solve(net; duration_hours=1.0, storage=st)
    # The energy tolerance is bound_violation_rtol of the capacity (default
    # 2e-3 · 3000 Wh = 6 Wh): a 5 Wh disagreement passes, 7 Wh fails.
    cfg = BMOPFTools._DEFAULT_CONFIG["solution"]
    etol = max(cfg["bound_violation_abs"], cfg["bound_violation_rtol"] * 3000)
    for (δ, flagged) in ((etol - 1.0, false), (etol + 1.0, true))
        bad = deepcopy(r); bad["storage"]["bess"]["energy_wh"][2] += δ
        rep = profile_multiperiod_solution(net, bad; storage=st)
        @test ("E.MP.ENERGY_RECURSION" in _mp_codes(rep)) == flagged
    end

    indeterminate(rep) = rep.results["verdict"]["status"] == "indeterminate"
    nodur = deepcopy(r); delete!(nodur, "duration_hours")
    rep = profile_multiperiod_solution(net, nodur; storage=st)
    @test "W.MP.UNASSESSED" in _mp_codes(rep) && indeterminate(rep)
    nostore = deepcopy(r); empty!(nostore["storage"])
    rep = profile_multiperiod_solution(net, nostore; storage=st)
    @test any(f -> f.code == "W.MP.UNASSESSED" && f.detail["reason"] == "energy_missing",
              rep.findings) && indeterminate(rep)
    rep = profile_multiperiod_solution(net, r;
        ramps=[MultiperiodRamp(device="nope", kind=:generator, up_w_per_h=1)])
    @test any(f -> f.code == "W.MP.UNASSESSED" && f.detail["reason"] == "device_missing",
              rep.findings)

    # Refusals: no steps for the time-series form, mismatched period count,
    # entries of the wrong type.
    vec = _mp_solve([get_snapshot(net, t) for t in 1:2]; duration_hours=1.0, storage=st)
    @test_throws ArgumentError profile_multiperiod_solution(net, vec; storage=st)
    @test_throws ArgumentError profile_multiperiod_solution([get_snapshot(net, 1)], r)
    @test_throws ArgumentError profile_multiperiod_solution(net, r; storage=["bess"])

    # The report's results serialize.
    rep = profile_multiperiod_solution(net, r; storage=st)
    back = JSON3.read(JSON3.write(rep.results), Dict{String,Any})
    @test back["verdict"]["status"] == "checks_passed"
end

# ── Shared-model extraction ──────────────────────────────────────────────────

@testset "solve_multiperiod_opf — period results equal extract_result" begin
    # The driver reads the primal values and the optimization profile of the
    # joint model once and shares them across periods. The public
    # extract_result reads both per context; the period results must agree.
    captured = Ref{Any}(nothing)
    net = _mp_feeder(battery=true)
    bat = [MultiperiodStorage(ibr="bess", energy_capacity_wh=5000, initial_energy_wh=1000)]
    r = _mp_solve(net; duration_hours=1.0, storage=bat,
                  coupling_hook! = (model, ctxs) -> (captured[] = ctxs; nothing))
    @test _mp_solved(r)
    ctxs = captured[]
    @test length(ctxs) == 3
    for k in 1:3
        ref = BMOPFTools.extract_result(ctxs[k])
        got = r["periods"][k]
        @test got["opt_profile"] == ref["opt_profile"]
        @test got["bus"] == ref["bus"]
        @test got["generator"] == ref["generator"]
        @test got["ibr"] == ref["ibr"]
        @test got["line"] == ref["line"]
    end
    # One profile describes the joint model: every period reports the same.
    @test allequal(p["opt_profile"] for p in r["periods"])
end

# ── Prices and the value of stored energy ────────────────────────────────────

# Active price of one device coil in a period's marginal-price block.
function _mp_port_price(period, kind, id; coil=1, field="active_price")
    ports = [p for p in period["marginal_prices"]["port"]
             if p["component_type"] == kind && p["component_id"] == id && p["coil"] == coil]
    return only(ports)[field]
end

@testset "solve_multiperiod_opf — per-period prices, closed form" begin
    # One bus, no network: the price of the load's power in period k is the
    # source's energy price in that period, per kWh, whatever the period's
    # duration. Raw duals of the joint objective would be duration × price.
    net = _mp_bus([0.3, 0.1])
    delete!(net, "ibr")
    for dur in ([1.0, 1.0], [2.0, 0.5])
        r = _mp_solve(net; duration_hours=dur, marginal_prices=true)
        @test _mp_solved(r)
        for (k, price) in enumerate([0.3, 0.1])
            mp = r["periods"][k]["marginal_prices"]
            @test mp["status"] == "assessed"
            @test isapprox(_mp_port_price(r["periods"][k], "load", "ld"), price;
                           rtol=_MP_CLOSED_FORM_RTOL)
        end
    end
    @test !haskey(_mp_solve(net; duration_hours=1.0)["periods"][1], "marginal_prices")
    @test_throws ArgumentError _mp_solve(net; duration_hours=1.0, marginal_prices=:decomposed)
    @test_throws ArgumentError _mp_solve(net; duration_hours=1.0, marginal_prices=:yes)
end

@testset "solve_multiperiod_opf — prices equal the single-snapshot prices" begin
    # Without storage the periods are independent, so each period's prices
    # must be the prices solve_opf reports for that snapshot alone.
    net = _mp_feeder()
    r = _mp_solve(net; duration_hours=[1.0, 2.0, 0.5], marginal_prices=true)
    @test _mp_solved(r)
    for t in 1:3
        single = solve_opf(net; optimizer=_MP_OPT, t_index=t, marginal_prices=true)
        ref = Dict((p["component_type"], p["component_id"], p["coil"]) => p["active_price"]
                   for p in single["marginal_prices"]["port"] if p["status"] == "assessed")
        got = Dict((p["component_type"], p["component_id"], p["coil"]) => p["active_price"]
                   for p in r["periods"][t]["marginal_prices"]["port"] if p["status"] == "assessed")
        @test keys(got) == keys(ref)
        scale = maximum(abs, values(ref))
        @test all(isapprox(got[k], ref[k]; atol=_MP_EQUIVALENCE_RTOL * scale) for k in keys(ref))
    end
end

@testset "solve_multiperiod_opf — value of stored energy, closed form" begin
    # One bus, prices 0.3 then 0.1 per kWh, 1 kWh stored at the start, no end
    # condition. The battery empties in period 1. A kWh added in period 1 is
    # discharged in period 1 and saves 0.3; a kWh added in period 2 saves 0.1.
    # With discharge efficiency η it delivers η kWh, so it is worth η times as much.
    for dur in ([1.0, 1.0], [2.0, 0.5])
        st = [MultiperiodStorage(ibr="bess", energy_capacity_wh=3000, initial_energy_wh=1000,
                                 final_energy_wh=nothing)]
        r = _mp_solve(_mp_bus([0.3, 0.1]); duration_hours=dur, storage=st)
        @test _mp_solved(r)
        value = r["storage"]["bess"]["energy_value_per_kwh"]
        @test length(value) == 2
        @test isapprox(value, [0.3, 0.1]; rtol=_MP_CLOSED_FORM_RTOL)
    end
    # Boundary: with losses, the empty battery idles in period 2. A kWh added
    # then saves η·0.1; a kWh taken away must be charged back at 0.1/ηc. The
    # optimum has a kink there, and any value between the two is a valid
    # multiplier. Period 1 has no kink: η·0.3.
    η = 0.9
    st = [MultiperiodStorage(ibr="bess", energy_capacity_wh=3000, initial_energy_wh=1000,
                             final_energy_wh=nothing, discharge_efficiency=η)]
    r = _mp_solve(_mp_bus([0.3, 0.1]); duration_hours=[2.0, 0.5], storage=st)
    @test _mp_solved(r)
    value = r["storage"]["bess"]["energy_value_per_kwh"]
    @test isapprox(value[1], η * 0.3; rtol=_MP_CLOSED_FORM_RTOL)
    @test η * 0.1 * (1 - _MP_CLOSED_FORM_RTOL) <= value[2] <= 0.1 * (1 + _MP_CLOSED_FORM_RTOL)
end

# Central differences of the joint optimum. The step is small against the
# battery's energy and the loads (kWh and kW) and large against the optimum's
# accuracy under _MP_OPT (objective to ~1e-10 relative), so the truncation and
# solver errors are both far below the tolerance.
const _MP_FD_STEP_WH = 5.0
const _MP_FD_STEP_W = 5.0
# Measured agreement of the finite differences with the duals: ≤ 5e-10
# relative (energy value 6e-11, load prices 4e-10 to 5e-10).
const _MP_FD_RTOL = 1e-7

@testset "solve_multiperiod_opf — prices and energy value against finite differences" begin
    net = _mp_feeder(battery=true)
    dur = [1.0, 2.0, 0.5]
    storage(e0) = [MultiperiodStorage(ibr="bess", energy_capacity_wh=5000,
        initial_energy_wh=e0, final_energy_wh=nothing,
        charge_efficiency=0.92, discharge_efficiency=0.92)]
    r = _mp_solve(net; duration_hours=dur, storage=storage(1000.0), marginal_prices=true)
    @test _mp_solved(r)

    # Stored energy at the start: the first balance row adds energy in
    # period 1, which is what a higher initial energy does.
    up = _mp_solve(net; duration_hours=dur, storage=storage(1000.0 + _MP_FD_STEP_WH))
    dn = _mp_solve(net; duration_hours=dur, storage=storage(1000.0 - _MP_FD_STEP_WH))
    fd_value = -(up["objective"] - dn["objective"]) / (2 * _MP_FD_STEP_WH) * 1000
    value = r["storage"]["bess"]["energy_value_per_kwh"][1]
    @test value > 0
    @test isapprox(value, fd_value; rtol=_MP_FD_RTOL)

    # A load coil's price in each period: the joint cost per extra kWh drawn in
    # that period, divided by the period's duration.
    snaps = [get_snapshot(net, t) for t in 1:3]
    load_id = first(sort!(collect(keys(net["load"]))))
    for k in 1:3
        shift(δ) = begin
            nets = deepcopy(snaps)
            nets[k]["load"][load_id]["p_nom"][1] += δ
            _mp_solve(nets; duration_hours=dur, storage=storage(1000.0))["objective"]
        end
        fd_price = (shift(_MP_FD_STEP_W) - shift(-_MP_FD_STEP_W)) /
                   (2 * _MP_FD_STEP_W) / dur[k] * 1000
        price = _mp_port_price(r["periods"][k], "load", load_id;
                               field="nominal_active_price")
        @test isapprox(price, fd_price; rtol=_MP_FD_RTOL)
    end
end

@testset "solve_multiperiod_opf — prices read from shared scans" begin
    # The driver scans the joint model once for weakly active limits and
    # passes the result to every period's price pass. The public
    # opf_marginal_prices scans per call; on the same contexts both must give
    # the same report.
    captured = Ref{Any}(nothing)
    net = _mp_feeder(battery=true)
    bat = [MultiperiodStorage(ibr="bess", energy_capacity_wh=5000, initial_energy_wh=1000,
                              charge_efficiency=0.92, discharge_efficiency=0.92)]
    hook = (model, ctxs) -> (captured[] = ctxs; nothing)
    r = _mp_solve(net; duration_hours=[1.0, 2.0, 0.5], storage=bat, marginal_prices=true,
                  coupling_hook! = hook)
    @test _mp_solved(r)
    for (k, ctx) in enumerate(captured[])
        ref = opf_marginal_prices(ctx)
        got = r["periods"][k]["marginal_prices"]
        @test got["status"] == string(ref.status)
        @test got["self_checks"]["n_weakly_active"] == ref.self_checks["n_weakly_active"]
        @test sort([f["code"] for f in got["findings"]]) == sort([f.code for f in ref.findings])
        @test [p["active_price"] for p in got["port"]] ==
              [p.active_price for p in ref.port_prices]
    end
    # A coupling hook may add to the objective, so the periods are priced on
    # a custom objective there; with the default objective, on generation cost.
    @test all(p["marginal_prices"]["objective_kind"] == "custom" for p in r["periods"])
    plain = _mp_solve(net; duration_hours=[1.0, 2.0, 0.5], storage=bat, marginal_prices=true)
    for p in plain["periods"]
        @test p["marginal_prices"]["objective_kind"] == "generation_cost"
        @test !any(f -> f["code"] == "I.PRICE.OBJECTIVE_NOT_PURE_COST",
                   p["marginal_prices"]["findings"])
    end
end

# ── Validation across scalings, ports, duals, steps and the global bound ─────

# The feeder with a battery that charges and discharges: the source price
# follows the same profile as the DER (1, 4, 2 × the static cost).
function _mp_active_feeder()
    net = _mp_feeder(battery=true)
    src = first(keys(net["voltage_source"]))
    net["voltage_source"][src]["time_series"] = Dict{String,Any}("cost" => "der_price")
    return net
end
const _MP_ACTIVE_DUR = [1.0, 2.0, 0.5]
_mp_active_storage(e0=1000.0) = [MultiperiodStorage(ibr="bess", energy_capacity_wh=5000,
    initial_energy_wh=e0, final_energy_wh=nothing,
    charge_efficiency=0.92, discharge_efficiency=0.92)]

# A constant-power probe load of `δ` W across (t, "n") of `bus` in period k.
function _mp_with_probe(nets, k, bus, terminal, δ)
    nets = deepcopy(nets)
    get!(nets[k], "load", Dict{String,Any}())["probe"] = Dict{String,Any}(
        "bus" => bus, "terminal_map" => [terminal, "n"], "configuration" => "SINGLE_PHASE",
        "p_nom" => [δ], "q_nom" => [0.0])
    return nets
end

# Optimality conditions the duals must satisfy, independent of how they are
# read: KKT of the storage rows. Measured agreement ≤ 2e-11 relative.
const _MP_KKT_RTOL = 1e-8

@testset "multiperiod validation — scaling policies, prices, energy value" begin
    snaps = [get_snapshot(_mp_active_feeder(), t) for t in 1:3]
    solve(nets, e0=1000.0; kw...) = _mp_solve(nets; duration_hours=_MP_ACTIVE_DUR,
        storage=_mp_active_storage(e0), kw...)
    ref = solve(snaps; marginal_prices=true)
    @test _mp_solved(ref)
    # The schedule both charges and discharges, so the check is not vacuous.
    @test minimum(ref["storage"]["bess"]["power_w"]) < -1000 &&
          maximum(ref["storage"]["bess"]["power_w"]) > 1000
    ports(r, k) = Dict((p["component_type"], p["component_id"], p["coil"]) => p["active_price"]
                       for p in r["periods"][k]["marginal_prices"]["port"]
                       if p["status"] == "assessed")
    policies = (BMOPFTools.SIUnitsScaling(), BMOPFTools.ClassicPerUnitScaling(1e4),
                BMOPFTools.ZonalAmpacityScaling())
    for policy in policies
        @testset "$(nameof(typeof(policy)))" begin
            r = solve(snaps; marginal_prices=true, scaling_policy=policy)
            @test _mp_solved(r)
            @test isapprox(r["objective"], ref["objective"]; rtol=_MP_EQUIVALENCE_RTOL)
            @test isapprox(r["storage"]["bess"]["energy_wh"], ref["storage"]["bess"]["energy_wh"];
                           rtol=_MP_EQUIVALENCE_RTOL, atol=_MP_ZERO_ATOL)
            @test isapprox(r["storage"]["bess"]["energy_value_per_kwh"],
                           ref["storage"]["bess"]["energy_value_per_kwh"]; rtol=_MP_EQUIVALENCE_RTOL)
            for k in 1:3
                a, b = ports(r, k), ports(ref, k)
                @test keys(a) == keys(b)
                @test all(isapprox(a[x], b[x]; rtol=_MP_EQUIVALENCE_RTOL) for x in keys(b))
            end
            # Energy value against a finite difference of the start energy.
            up = solve(snaps, 1000.0 + _MP_FD_STEP_WH; scaling_policy=policy)["objective"]
            dn = solve(snaps, 1000.0 - _MP_FD_STEP_WH; scaling_policy=policy)["objective"]
            @test isapprox(r["storage"]["bess"]["energy_value_per_kwh"][1],
                           -(up - dn) / (2 * _MP_FD_STEP_WH) * 1000; rtol=_MP_FD_RTOL)
        end
    end

    # Generator and battery (IBR) port prices against a probe load across the
    # same terminals; measured agreement ≤ 1e-9 relative.
    for k in 1:3, (kind, id) in (("generator", "der_far"), ("ibr", "bess"))
        fd = (solve(_mp_with_probe(snaps, k, "far", "1", _MP_FD_STEP_W))["objective"] -
              solve(_mp_with_probe(snaps, k, "far", "1", -_MP_FD_STEP_W))["objective"]) /
             (2 * _MP_FD_STEP_W) / _MP_ACTIVE_DUR[k] * 1000
        @test isapprox(_mp_port_price(ref["periods"][k], kind, id), fd; rtol=_MP_FD_RTOL)
    end

    # KKT of the storage rows. Interior discharge: injecting one kWh saves the
    # port price and uses 1/ηd kWh worth the energy value, so price = value/ηd;
    # interior charge: price = ηc·value. Interior stored energy between two
    # periods: equal values on both sides.
    b = ref["storage"]["bess"]
    v = b["energy_value_per_kwh"]
    η = 0.92
    checked = 0
    for k in 1:3
        p = _mp_port_price(ref["periods"][k], "ibr", "bess")
        if 1.0 < b["discharge_w"][k] < 3999.0
            @test isapprox(p, v[k] / η; rtol=_MP_KKT_RTOL); checked += 1
        end
        if 1.0 < b["charge_w"][k] < 3999.0
            @test isapprox(p, η * v[k]; rtol=_MP_KKT_RTOL); checked += 1
        end
        if k < 3 && 1.0 < b["energy_wh"][k+1] < 4999.0
            @test isapprox(v[k], v[k+1]; rtol=_MP_KKT_RTOL); checked += 1
        end
    end
    @test checked >= 2
end

@testset "multiperiod validation — DC port prices" begin
    # A converter holds a DC bus that feeds a DC load over a resistive branch;
    # an AC battery couples the periods.
    dcnet(price, p) = parse_bmopf("""
    {"bus":{"ac":{"terminal_names":["a","n"],"perfectly_grounded_terminals":["n"]}},
     "voltage_source":{"grid":{"bus":"ac","terminal_map":["a","n"],
        "v_magnitude":[230.0,0.0],"v_angle":[0.0,0.0],"cost":[$price]}},
     "ibr":{"vsc":{"bus":"ac","terminal_map":["a","n"],"topology":"SINGLE_PHASE",
        "prime_mover":"GENERIC","s_max":[100000.0],"dc_bus":"dcA",
        "dc_terminal_map":["p","m"],"dc_control":"V","dc_v_set":750.0},
            "bess":{"bus":"ac","terminal_map":["a","n"],"topology":"SINGLE_PHASE",
        "prime_mover":"BESS","s_max":[5000.0],"p_min":[-5000.0],"p_max":[5000.0],
        "cost":[0.0]}},
     "dc_bus":{"dcA":{"terminal_names":["p","m"],"pole":{"p":"POSITIVE","m":"METALLIC_RETURN"},
                 "v_dc_min":[600.0,0.0],"v_dc_max":[900.0,0.0]},
               "dcB":{"terminal_names":["p","m"],"pole":{"p":"POSITIVE","m":"METALLIC_RETURN"},
                 "v_dc_min":[600.0,0.0],"v_dc_max":[900.0,0.0]}},
     "dc_grounding":{"gA":{"dc_bus":"dcA","terminal":"m","r":0.0},
                     "gB":{"dc_bus":"dcB","terminal":"m","r":0.0}},
     "dc_branch":{"line":{"dc_bus_from":"dcA","dc_bus_to":"dcB",
        "terminal_map_from":["p"],"terminal_map_to":["p"],"r":[0.5]}},
     "dc_load":{"dl":{"dc_bus":"dcB","terminal_map":["p","m"],"p":$p}}}
    """; from_string=true)
    prices = [0.1, 0.3, 0.2]; loads = [3000.0, 4000.0, 2000.0]
    nets(k=0, δ=0.0) = [dcnet(prices[j], loads[j] + (j == k ? δ : 0.0)) for j in 1:3]
    st = [MultiperiodStorage(ibr="bess", energy_capacity_wh=4000, initial_energy_wh=1000,
          final_energy_wh=nothing, charge_efficiency=0.95, discharge_efficiency=0.95)]
    solve(n; kw...) = _mp_solve(n; duration_hours=_MP_ACTIVE_DUR, storage=st, kw...)
    r = solve(nets(); marginal_prices=true)
    @test _mp_solved(r)
    @test maximum(abs, r["storage"]["bess"]["power_w"]) > 1000
    # Measured agreement with the finite difference: 4e-11 relative.
    for k in 1:3
        @test r["periods"][k]["marginal_prices"]["status"] == "assessed"
        fd = (solve(nets(k, _MP_FD_STEP_W))["objective"] -
              solve(nets(k, -_MP_FD_STEP_W))["objective"]) /
             (2 * _MP_FD_STEP_W) / _MP_ACTIVE_DUR[k] * 1000
        @test isapprox(_mp_port_price(r["periods"][k], "dc_load", "dl"), fd; rtol=_MP_FD_RTOL)
    end
end

@testset "multiperiod validation — physical duals agree with the price duals" begin
    r = _mp_solve(_mp_active_feeder(); duration_hours=_MP_ACTIVE_DUR,
                  storage=_mp_active_storage(), marginal_prices=true, duals=true)
    @test _mp_solved(r)
    @test !haskey(_mp_solve(_mp_active_feeder(); duration_hours=1.0)["periods"][1], "duals")
    for k in 1:3
        d = r["periods"][k]["duals"]
        @test d["status"] == "assessed"
        node = r["periods"][k]["marginal_prices"]["node_dual"]
        n = 0
        for (family, part) in (("kcl_r", "re"), ("kcl_i", "im"))
            for row in d["families"][family]["rows"]
                bus, terminal = row["index"]
                haskey(get(node, bus, Dict()), terminal) || continue
                # Both are the period's sensitivity per hour, per ampere; the
                # price pass and the duals table read them independently.
                @test isapprox(row["value"], node[bus][terminal][part];
                               atol=_MP_EQUIVALENCE_RTOL * max(1.0, abs(row["value"])))
                n += 1
            end
        end
        @test n > 0
    end
end

@testset "multiperiod validation — non-uniform steps are refinement invariant" begin
    # Splitting a 2 h period into two 1 h periods with the same data does not
    # change the problem: same total cost, same stored energy at the shared
    # boundaries, the coarse period's power and prices in both halves.
    s = [get_snapshot(_mp_active_feeder(), t) for t in 1:3]
    st = _mp_active_storage()
    coarse = _mp_solve(s; duration_hours=[1.0, 2.0, 0.5], storage=st, marginal_prices=true)
    fine = _mp_solve([s[1], s[2], deepcopy(s[2]), s[3]]; duration_hours=[1.0, 1.0, 1.0, 0.5],
                     storage=st, marginal_prices=true)
    @test _mp_solved(coarse) && _mp_solved(fine)
    @test isapprox(fine["objective"], coarse["objective"]; rtol=_MP_EQUIVALENCE_RTOL)
    ec, ef = coarse["storage"]["bess"]["energy_wh"], fine["storage"]["bess"]["energy_wh"]
    @test isapprox(ef[[1, 2, 4, 5]], ec; rtol=_MP_EQUIVALENCE_RTOL, atol=_MP_ZERO_ATOL)
    @test isapprox(ef[3], (ec[2] + ec[3]) / 2; rtol=_MP_EQUIVALENCE_RTOL, atol=_MP_ZERO_ATOL)
    pc, pf = coarse["storage"]["bess"]["power_w"], fine["storage"]["bess"]["power_w"]
    @test isapprox(pf, pc[[1, 2, 2, 3]]; rtol=_MP_EQUIVALENCE_RTOL, atol=_MP_ZERO_ATOL)
    load = first(sort!(collect(keys(s[1]["load"]))))
    for (kf, kc) in ((1, 1), (2, 2), (3, 2), (4, 3))
        @test isapprox(_mp_port_price(fine["periods"][kf], "load", load),
                       _mp_port_price(coarse["periods"][kc], "load", load);
                       rtol=_MP_EQUIVALENCE_RTOL)
    end
    # Energy values where they are unique (the battery is not idle at a bound).
    vc, vf = coarse["storage"]["bess"]["energy_value_per_kwh"],
             fine["storage"]["bess"]["energy_value_per_kwh"]
    @test isapprox(vf[1:3], vc[[1, 2, 2]]; rtol=_MP_EQUIVALENCE_RTOL)
end

# Measured gap between the estimated bound and the local objective: 4e-10
# relative below it on the active feeder. On larger joint models the estimate
# has come out up to 4e-8 relative *above* an objective that Ipopt reached
# only to its feasibility tolerance (issue #809), so the bound is compared with
# the objective to within this tolerance on both sides.
const _MP_BOUND_CLOSURE_RTOL = 1e-6

@testset "multiperiod validation — global bound on the joint problem" begin
    captured = Ref{Any}(nothing)
    r = _mp_solve(_mp_active_feeder(); duration_hours=_MP_ACTIVE_DUR,
                  storage=_mp_active_storage(), global_bound=true,
                  coupling_hook! = (m, c) -> (captured[] = c; nothing))
    @test _mp_solved(r)
    gb = r["global_bound"]
    @test gb["status"] == "bounded"
    @test gb["scope"] == "joint"
    @test length(gb["period_case_sha256"]) == 3
    lb = gb["lower_bound"]
    @test isapprox(lb, r["objective"]; rtol=_MP_BOUND_CLOSURE_RTOL)
    # The bound reads the whole shared model: every period's context gives the
    # same bound, on the joint objective.
    for ctx in captured[]
        b = BMOPFTools.bound_opf_global_optimum(ctx)
        @test b.status == :bounded
        @test b.lower_bound == lb
        @test isapprox(b.candidate_objective, r["objective"]; rtol=_MP_EQUIVALENCE_RTOL)
    end
    @test !haskey(_mp_solve(_mp_active_feeder(); duration_hours=1.0,
                            storage=_mp_active_storage()), "global_bound")
    # The verified path has a variable limit that a joint model exceeds.
    v = _mp_solve(_mp_active_feeder(); duration_hours=_MP_ACTIVE_DUR,
                  storage=_mp_active_storage(), global_bound=:verified)
    @test v["global_bound"]["status"] == "indeterminate"
    @test_throws ArgumentError _mp_solve(_mp_active_feeder(); duration_hours=1.0,
                                         global_bound=:certified)
end
