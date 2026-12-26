# The load setpoint and load-model residuals against their tolerance,
# load_residual_abs + load_residual_rtol · |P + jQ|. The expected tolerances are
# worked out by hand from the configured defaults, 1 W / 1 var and 1e-6, and each
# reported power is moved to just inside and just outside of them.

@testset "load residual tolerance" begin
    V = 1000.0
    # One load P + jQ between phase and neutral at V volts, and a result that
    # reports the power `pd + j·qd` at `v` volts. The result is not a circuit
    # solution, so the recomputed circuit equations are switched off.
    function codes(; p, q, pd=p, qd=q, v=V, model="constant_power", solution=Dict())
        net = Dict{String,Any}(
            "bus" => Dict{String,Any}("b" => Dict{String,Any}("terminal_names" => ["1", "n"],
                "perfectly_grounded_terminals" => ["n"])),
            "voltage_source" => Dict{String,Any}("vs" => Dict{String,Any}("bus" => "b",
                "terminal_map" => ["1"], "v_magnitude" => [v], "v_angle" => [0.0])),
            "load" => Dict{String,Any}("ld" => Dict{String,Any}("bus" => "b", "terminal_map" => ["1", "n"],
                "configuration" => "SINGLE_PHASE", "p_nom" => [p], "q_nom" => [q],
                "model" => model, "v_nom" => [V])))
        result = Dict{String,Any}("termination_status" => "LOCALLY_SOLVED",
            "bus" => Dict{String,Any}("b" => Dict{String,Any}(
                "1" => Dict{String,Any}("vr" => v, "vi" => 0.0),
                "n" => Dict{String,Any}("vr" => 0.0, "vi" => 0.0))),
            "load" => Dict{String,Any}("ld" => Dict{String,Any}("1" => Dict{String,Any}("pd" => pd, "qd" => qd))))
        cfg = load_config()
        merge!(cfg["solution"], Dict{String,Any}("equation_residuals" => false), solution)
        findings = Finding[]
        solution_check(net, result, findings; config=cfg)
        [f for f in findings if f.code in ("E.SOL.LOAD_RESIDUAL", "E.SOL.LOAD_MODEL_RESIDUAL")]
    end
    flagged(; kw...) = [f.code for f in codes(; kw...)]
    setpoint = ["E.SOL.LOAD_RESIDUAL"]

    tol = BMOPFTools._solution_tolerances()
    @test (tol["load_residual_abs"], tol["load_residual_rtol"]) == (1.0, 1e-6)

    @testset "large load: the relative part decides" begin
        # |4 + j3| MVA = 5 MVA, so the tolerance is 1 + 1e-6 · 5e6 = 6 W / 6 var,
        # for the active and the reactive power alike.
        large = (p=4e6, q=3e6)
        @test isempty(codes(; large...))
        for sign in (1, -1)
            @test isempty(codes(; large..., pd=4e6 + sign * 5.9))
            @test isempty(codes(; large..., qd=3e6 + sign * 5.9))
            @test flagged(; large..., pd=4e6 + sign * 6.1) == setpoint
            @test flagged(; large..., qd=3e6 + sign * 6.1) == setpoint
        end
        f = only(codes(; large..., pd=4e6 + 6.1))
        @test f.severity == ERROR
        @test f.detail["tolerance"] ≈ 6.0 rtol=RTOL_IDENTITY
        # A unity-power-factor load has reactive setpoint 0, but its reactive
        # residual is still measured against the 5 MVA the coil carries.
        @test isempty(codes(; p=5e6, q=0.0, qd=5.9))
        @test flagged(; p=5e6, q=0.0, qd=6.1) == setpoint
        # A mistake of 0.1 % is caught.
        @test flagged(; large..., pd=4e6 * 1.001) == setpoint
    end

    @testset "small and zero loads: the absolute part decides" begin
        for (p, q) in ((4.0, 3.0), (0.0, 0.0)), sign in (1, -1)
            @test isempty(codes(; p, q, pd=p + sign * 0.99))
            @test isempty(codes(; p, q, qd=q + sign * 0.99))
            @test flagged(; p, q, pd=p + sign * 1.01) == setpoint
            @test flagged(; p, q, qd=q + sign * 1.01) == setpoint
        end
    end

    @testset "voltage-dependent load: scaled by the model's prediction" begin
        # Constant impedance at 0.9 V_nom draws 0.81 of nominal: 3.24 + j2.43 MVA,
        # |S| = 4.05 MVA, so the tolerance is 5.05, not the 6 of the setpoint.
        z = (p=4e6, q=3e6, v=0.9 * V, model="constant_impedance")
        @test isempty(codes(; z..., pd=3.24e6 + 5.0, qd=2.43e6))
        @test isempty(codes(; z..., pd=3.24e6, qd=2.43e6 - 5.0))
        f = only(codes(; z..., pd=3.24e6 + 5.1, qd=2.43e6))
        @test f.code == "E.SOL.LOAD_MODEL_RESIDUAL"
        @test f.detail["tolerance"] ≈ 5.05 rtol=RTOL_IDENTITY
    end

    @testset "configuration" begin
        large = (p=4e6, q=3e6, pd=4e6 + 5.9)
        # 0 leaves the absolute part alone: 5.9 W above 1 W.
        @test flagged(; large..., solution=Dict("load_residual_rtol" => 0.0)) == setpoint
        # Without the absolute part, 1e-6 · 5 MVA = 5 W.
        @test flagged(; large..., solution=Dict("load_residual_abs" => 0.0)) == setpoint
        @test isempty(codes(; large..., pd=4e6 + 4.9, solution=Dict("load_residual_abs" => 0.0)))
        for bad in (-1e-6, Inf, NaN)
            @test_throws ArgumentError codes(; large..., solution=Dict("load_residual_rtol" => bad))
        end
    end

    @testset "an infinite setpoint is not met by any result" begin
        # Its tolerance would be infinite as well.
        @test flagged(; p=Inf, q=0.0, pd=1.0) == setpoint
    end
end
