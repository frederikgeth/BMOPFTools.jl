# Tests for the regulation-reserve stage of `check_operability`.
#
# Evidence used:
#   * closed forms: the reactive reserve of an IBR coil is
#     min(q_max, √(s_max² − P²)) − Q to inject and Q − max(q_min, −√(s_max² − P²))
#     to absorb; a tap's position is (tap − tap_min)/(tap_max − tap_min);
#   * the declared curve: the region of a Volt-var law follows from its four
#     breakpoints and the monitored voltage set in the test;
#   * the engine's own tap_binding flag after an OPF solve agrees with the
#     at-limit verdict (frozen_dispatch_opf_tests.jl).
#
# Shares the fixtures of operability_tests.jl and operability_margins_tests.jl.

isdefined(@__MODULE__, :_op_two_bus) || include("operability_tests.jl")
isdefined(@__MODULE__, :_mg_ibr_two_bus) || include("operability_margins_tests.jl")

const _RS_DIR = abspath(joinpath(@__DIR__, "data", "pf_comparison"))
# The packaged reserve_rtol, against which "at a bound" is judged.
const _RS_RTOL = BMOPFTools.load_config()["solution"]["operability"]["reserve_rtol"]

# The single-phase unit of the margin tests with bounds and an optional
# Volt-var profile (PN reference, AS/NZS-style knots).
function _rs_net(; s_max=5000.0, qmin=-2000.0, qmax=2500.0, pmin=0.0, pmax=4000.0, volt_var=false)
    net = _mg_ibr_two_bus(; s_max)
    pv = net["ibr"]["pv"]
    pv["p_min"] = [pmin]; pv["p_max"] = [pmax]; pv["q_min"] = [qmin]; pv["q_max"] = [qmax]
    if volt_var
        net["control_profile"] = Dict{String,Any}("aus" => Dict{String,Any}(
            "volt_var" => Dict{String,Any}("voltage_reference" => "PN_PER_PHASE",
                "breakpoints" => [207.0, 220.0, 240.0, 258.0], "q_limits" => [-0.6, 0.44],
                "q_unit" => "VA_FRACTION", "q_ref" => "VAR_MAX")))
        pv["control_profile"] = "aus"
    end
    net
end

_rs_result(V, P, Q) = _mg_ibr_result(V, P, Q)
_rs_coil(op) = only(op["regulation_reserve"]["coils"])

@testset "operability regulation reserve" begin
    V = 228.0 + 0im          # the reserve reads no voltage except a Volt-var monitor
    @testset "IBR reactive and active reserve against the closed form" begin
        for (P, Q) in ((3000.0, 500.0), (3000.0, -1200.0), (1000.0, 0.0))
            op = check_operability(_rs_net(), _rs_result(V, P, Q))
            r = _rs_coil(op)
            circle = sqrt(5000.0^2 - P^2)
            @test r["q_inject_reserve_var"] ≈ min(2500.0, circle) - Q rtol = RTOL_IDENTITY
            @test r["q_absorb_reserve_var"] ≈ Q - max(-2000.0, -circle) rtol = RTOL_IDENTITY
            @test r["p_shed_reserve_W"] ≈ P rtol = RTOL_IDENTITY
            @test r["p_add_reserve_W"] ≈ 4000.0 - P rtol = RTOL_IDENTITY
            @test isempty(r["binding"])
        end
    end

    @testset "binding limits: q_max, q_min, the rating, p_max" begin
        cases = (
            ((1000.0, 2500.0), ["q_max"], (true, false)),
            ((1000.0, -2000.0), ["q_min"], (false, true)),
            ((4000.0, 3000.0), ["q_max", "s_max", "p_max"], (true, false)),   # 4000² + 3000² = 5000²
            ((4000.0, 0.0), ["p_max"], (false, false)))
        for ((P, Q), binding, (inj, abs_)) in cases
            net = _rs_net(; qmax=Q > 2500 ? Q : 2500.0)
            r = _rs_coil(check_operability(net, _rs_result(V, P, Q)))
            @test sort(r["binding"]) == sort(binding)
            @test r["q_inject_exhausted"] == inj
            @test r["q_absorb_exhausted"] == abs_
        end
        # Just outside the tolerance, nothing binds.
        tol = _RS_RTOL * 5000.0
        r = _rs_coil(check_operability(_rs_net(), _rs_result(V, 1000.0, 2500.0 - 2tol)))
        @test isempty(r["binding"])
    end

    @testset "a binding Volt-watt cap leaves no active power to add" begin
        # The cap, as the profiler evaluates it: 5000 · f(U) with f falling from
        # 1 at 253 V to 0.2 at 260 V; at 256.5 V, f = 0.6 and the cap is 3000 W.
        net = _rs_net()
        net["control_profile"] = Dict{String,Any}("vw" => Dict{String,Any}("volt_watt" =>
            Dict{String,Any}("voltage_reference" => "PN_PER_PHASE", "breakpoints" => [253.0, 260.0],
                "p_limits" => [0.2, 1.0], "p_unit" => "VA_FRACTION", "p_ref" => "S_MAX")))
        net["ibr"]["pv"]["control_profile"] = "vw"
        cap = 5000.0 * (1 - 0.8 * (256.5 - 253) / 7)
        r = _rs_coil(check_operability(net, _rs_result(256.5 + 0im, cap, 0.0)))
        @test r["volt_watt_cap_W"] ≈ cap rtol = RTOL_IDENTITY
        @test r["p_add_reserve_W"] ≈ 0 atol = RTOL_IDENTITY * cap
        @test "volt_watt" in r["binding"]
        # Below the cap, the room is up to the cap, not up to p_max.
        r = _rs_coil(check_operability(net, _rs_result(256.5 + 0im, 1000.0, 0.0)))
        @test r["p_add_reserve_W"] ≈ cap - 1000.0 rtol = RTOL_IDENTITY
        @test !("volt_watt" in r["binding"])
    end

    @testset "generators: reactive reserve and binding limits" begin
        net = _op_two_bus()
        net["generator"] = Dict{String,Any}("g" => Dict{String,Any}("bus" => "l",
            "terminal_map" => ["a", "n"], "configuration" => "WYE", "s_max" => [3000.0],
            "p_min" => [0.0], "p_max" => [2000.0], "q_min" => [-1000.0], "q_max" => [1500.0]))
        res = _op_two_bus_result(V)
        res["generator"] = Dict{String,Any}("g" => Dict{String,Any}("a" =>
            Dict{String,Any}("pg" => 2000.0, "qg" => 1500.0)))
        r = only(check_operability(net, res)["regulation_reserve"]["coils"])
        @test r["component"] == "generator"
        @test r["q_inject_reserve_var"] ≈ 0 atol = RTOL_IDENTITY * 3000
        @test r["q_absorb_reserve_var"] ≈ 1500 + min(1000.0, sqrt(3000.0^2 - 2000.0^2)) rtol = RTOL_IDENTITY
        @test sort(r["binding"]) == ["p_max", "q_max"]
        @test r["volt_var_region"] === nothing
    end

    @testset "Volt-var region from the declared breakpoints" begin
        for (U, region) in ((200.0, "saturated_low_voltage"), (212.0, "responsive"),
                            (230.0, "deadband"), (250.0, "responsive"),
                            (262.0, "saturated_high_voltage"))
            op = check_operability(_rs_net(; volt_var=true), _rs_result(complex(U), 1000.0, 0.0))
            r = _rs_coil(op)
            @test r["volt_var_voltage_V"] ≈ U rtol = RTOL_IDENTITY
            @test r["volt_var_region"] == region
            saturated = startswith(region, "saturated")
            @test ("I.SOL.OPERABILITY_REGULATION_RESERVE" in _op_codes(op)) == saturated
        end
        @test _rs_coil(check_operability(_rs_net(), _rs_result(V, 1000.0, 0.0)))["volt_var_region"] === nothing
    end

    @testset "taps: position and bounds of a free tap" begin
        net = from_dss(joinpath(_RS_DIR, "pf_dy_xfmr_tap.dss"))
        tid = first(keys(net["transformer"]["delta_wye"]))
        net["transformer"]["delta_wye"][tid]["tap_min"] = 0.9
        net["transformer"]["delta_wye"][tid]["tap_max"] = 1.1
        tol = _RS_RTOL * 0.2
        for (tap, at) in ((0.95, nothing), (1.1, "tap_max"), (0.9 + tol / 2, "tap_min"),
                          (0.9 + 2tol, nothing))
            res = Dict{String,Any}("termination_status" => "LOCALLY_SOLVED",
                "bus" => Dict{String,Any}(),
                "transformer" => Dict{String,Any}(tid => Dict{String,Any}("tap" => tap)))
            op = check_operability(net, res)
            @test op["status"] == "indeterminate"        # no voltages: the reserve is still read
            row = only(op["regulation_reserve"]["taps"])
            @test row["position"] ≈ (tap - 0.9) / 0.2 rtol = RTOL_IDENTITY
            @test row["at_limit"] == at
            @test op["regulation_reserve"]["summary"]["n_taps_at_limit"] == (at === nothing ? 0 : 1)
            @test ("I.SOL.OPERABILITY_REGULATION_RESERVE" in _op_codes(op)) == (at !== nothing)
        end
        # A fixed tap (no interval) is not a regulating device.
        fixed = deepcopy(net); delete!(fixed["transformer"]["delta_wye"][tid], "tap_min")
        delete!(fixed["transformer"]["delta_wye"][tid], "tap_max")
        res = Dict{String,Any}("termination_status" => "LOCALLY_SOLVED", "bus" => Dict{String,Any}(),
            "transformer" => Dict{String,Any}(tid => Dict{String,Any}("tap" => 1.0)))
        rr = check_operability(fixed, res)["regulation_reserve"]
        @test rr["status"] == "not_assessed"
        @test rr["reason"] == "no_regulating_device"
    end

    @testset "taps: a regulator arm per entry, a fixed arm skipped" begin
        net = Dict{String,Any}("transformer" => Dict{String,Any}("open_delta_regulator" =>
            Dict{String,Any}("r1" => Dict{String,Any}("tap_ratio_min" => [0.9, 0.9],
                                                      "tap_ratio_max" => [1.1, 1.1]))))
        res = Dict{String,Any}("transformer" => Dict{String,Any}("r1" =>
            Dict{String,Any}("tap_ratio" => Any[missing, 1.1])))
        rows = BMOPFTools._reserve_taps(net, res, _RS_RTOL)
        @test length(rows) == 1
        @test only(rows)["arm"] == 2
        @test only(rows)["at_limit"] == "tap_ratio_max"
    end

    @testset "disabled, not applicable, configuration" begin
        cfg = BMOPFTools.load_config(); cfg["solution"]["operability"]["regulation_reserve"] = false
        @test check_operability(_rs_net(), _rs_result(V, 1000.0, 0.0); config=cfg)["regulation_reserve"] === nothing
        # A DC case is out of scope: no reserve either.
        dc = _rs_net(); dc["dc_bus"] = Dict{String,Any}("d" => Dict{String,Any}())
        op = check_operability(dc, _rs_result(V, 1000.0, 0.0))
        @test op["status"] == "not_applicable"
        @test op["regulation_reserve"] === nothing
        for (k, bad) in (("regulation_reserve", "on"), ("reserve_rtol", 0.0))
            cfg = BMOPFTools.load_config(); cfg["solution"]["operability"][k] = bad
            @test_throws ArgumentError check_operability(_rs_net(), _rs_result(V, 1000.0, 0.0); config=cfg)
        end
    end
end
