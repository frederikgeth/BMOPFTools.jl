using Test, BMOPFTools, JuMP, Ipopt

# solve_pf solves the case as it is and leaves limit violations to
# solution_check. The evidence for "the limit was not applied" is the same case
# with the limit fields absent: both solves must give the same state.

"""
Relative agreement of two power flows of the same case, one with a limit field
and one without. Both use `SOLVER_TIGHT` (1e-11 constraint violation on the
scaled problem); 1e-8 leaves room for the solver, while the limits below would
move the state by orders of magnitude more.
"""
const PF_LIMIT_FREE_RTOL = 1e-8

# Two-bus, four-wire, 500 m feeder. The 60 kW load exceeds what the limits below
# allow, and the generator is a fixed 5 kW per phase setpoint.
function _pf_bounds_feeder(; line=Dict(), source=Dict())
    lc = Dict{String,Any}()
    for i in 1:4, j in 1:4
        lc["R_series_$(i)_$(j)"] = i == j ? 0.4e-3 : 0.0
        lc["X_series_$(i)_$(j)"] = i == j ? 0.3e-3 : 0.1e-3
    end
    terminals = ["a", "b", "c", "n"]
    return BMOPFTools._deep_convert(Dict{String,Any}(
        "bus" => Dict(b => Dict("terminal_names" => terminals) for b in ("s", "b")),
        "voltage_source" => Dict("vs" => merge(Dict{String,Any}("bus" => "s",
            "terminal_map" => ["a", "b", "c"], "v_magnitude" => fill(230.0, 3),
            "v_angle" => [0.0, -2pi / 3, 2pi / 3]), source)),
        "linecode" => Dict("lc" => lc),
        "line" => Dict("l1" => merge(Dict{String,Any}("bus_from" => "s", "bus_to" => "b",
            "length" => 500.0, "linecode" => "lc", "terminal_map_from" => terminals,
            "terminal_map_to" => terminals), line)),
        "generator" => Dict("g" => Dict("bus" => "b", "terminal_map" => terminals,
            "configuration" => "WYE", "p_min" => fill(5e3, 3), "p_max" => fill(5e3, 3),
            "q_min" => zeros(3), "q_max" => zeros(3), "cost" => zeros(3))),
        "load" => Dict("ld" => Dict("bus" => "b", "terminal_map" => terminals,
            "configuration" => "WYE", "p_nom" => [30e3, 20e3, 10e3], "q_nom" => zeros(3)))))
end

_pf_bounds_solve(f, net; per_unit) =
    f(net; optimizer=Ipopt.Optimizer, per_unit, solver_options=SOLVER_TIGHT)
_pf_bounds_solved(r) = r["termination_status"] in SOLVED_STATUSES
_pf_bounds_voltages(r) = [complex(r["bus"][b][t]["vr"], r["bus"][b][t]["vi"])
    for b in ("s", "b") for t in ("a", "b", "c", "n")]
_pf_bounds_source(r) = [complex(r["voltage_source"]["vs"][t]["ps"],
    r["voltage_source"]["vs"][t]["qs"]) for t in ("a", "b", "c")]

# (name, limit the 60 kW load cannot meet, the same field with room to spare,
# whether a power-flow result violates the first)
const PF_BOUNDS_CASES = (
    ("a line angle window",
        (line=Dict("va_diff_min" => -1e-4, "va_diff_max" => 1e-4),),
        (line=Dict("va_diff_min" => -0.5, "va_diff_max" => 0.5),),
        r -> abs(angle(_pf_bounds_voltages(r)[1] / _pf_bounds_voltages(r)[5])) > 1e-4),
    ("an equal-endpoint line angle window",
        (line=Dict("va_diff_min" => 0.0, "va_diff_max" => 0.0),),
        (line=Dict("va_diff_min" => -0.5, "va_diff_max" => 0.5),),
        r -> abs(angle(_pf_bounds_voltages(r)[1] / _pf_bounds_voltages(r)[5])) > 1e-4),
    ("a voltage-source p_max",
        (source=Dict("p_max" => fill(5e3, 3)),),
        (source=Dict("p_max" => fill(100e3, 3)),),
        r -> any(real.(_pf_bounds_source(r)) .> 5e3)),
    ("a voltage-source p_min",
        (source=Dict("p_min" => fill(50e3, 3)),),
        (source=Dict("p_min" => fill(-100e3, 3)),),
        r -> any(real.(_pf_bounds_source(r)) .< 50e3)),
    ("a voltage-source q box",
        (source=Dict("q_min" => fill(-1.0, 3), "q_max" => fill(1.0, 3)),),
        (source=Dict("q_min" => fill(-100e3, 3), "q_max" => fill(100e3, 3)),),
        r -> any(abs.(imag.(_pf_bounds_source(r))) .> 1.0)))

@testset "solve_pf leaves out line angle windows and source P/Q bounds" begin
    @testset "$name, per_unit=$per_unit" for (name, tight, _, violated) in PF_BOUNDS_CASES,
            per_unit in (false, true)
        net = _pf_bounds_feeder(; tight...)
        before = deepcopy(net)
        limited = _pf_bounds_solve(solve_pf, net; per_unit)
        free = _pf_bounds_solve(solve_pf, _pf_bounds_feeder(); per_unit)
        @test _pf_bounds_solved(limited)
        @test _pf_bounds_solved(free)
        @test _pf_bounds_voltages(limited) ≈ _pf_bounds_voltages(free) rtol=PF_LIMIT_FREE_RTOL
        @test _pf_bounds_source(limited) ≈ _pf_bounds_source(free) rtol=PF_LIMIT_FREE_RTOL
        # The limit is violated at that state, so the agreement is not vacuous.
        @test violated(limited)
        # The generator's equal bounds are its setpoint and still hold.
        @test [limited["generator"]["g"][t]["pg"] for t in ("a", "b", "c")] ≈
            fill(5e3, 3) rtol=PF_LIMIT_FREE_RTOL
        # The caller's case keeps its limits.
        @test net == before
    end
end

@testset "solve_opf rejects a violated line angle window or source P/Q bound" begin
    # The generator's setpoint is fixed, so the OPF has no dispatch that meets
    # the tight limit; the same field with room to spare leaves the case feasible.
    @testset "$name, per_unit=$per_unit" for (name, tight, loose, _) in PF_BOUNDS_CASES,
            per_unit in (false, true)
        opf(case) = _pf_bounds_solve(solve_opf, _pf_bounds_feeder(; case...); per_unit)
        @test opf(tight)["termination_status"] == "LOCALLY_INFEASIBLE"
        @test _pf_bounds_solved(opf(loose))
    end
end

@testset "solution_check reports the angle window a power flow leaves violated" begin
    window = Dict("va_diff_min" => -1e-4, "va_diff_max" => 1e-4)
    net = _pf_bounds_feeder(line=window)
    result = _pf_bounds_solve(solve_pf, net; per_unit=true)
    codes(case) = (f = Finding[]; solution_check(case, result, f); [x.code for x in f])
    @test "E.SOL.ANGLE_VIOLATION" in codes(net)
    @test !("E.SOL.ANGLE_VIOLATION" in codes(_pf_bounds_feeder()))
end
