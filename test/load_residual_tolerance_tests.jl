# The load setpoint and load-model residuals against their tolerance,
# load_residual_abs + load_residual_rtol · |P + jQ|. The expected tolerances are
# worked out by hand from the configured defaults, 1 W / 1 var and 1e-6, and each
# reported power is moved to just inside and just outside of them.

using OpenDSSDirect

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
        # The message gives both residuals and the tolerance, as for a setpoint.
        @test occursin("|Δp|=5.1 W, |Δq|=0.0 var, above the tolerance of 5.05 W / var", f.message)

        # Constant current at 0.9 V_nom draws 0.9 of nominal: 3.6 + j2.7 MVA,
        # |S| = 4.5 MVA, so the tolerance is 5.5.
        i = (p=4e6, q=3e6, v=0.9 * V, model="constant_current")
        for sign in (1, -1)
            @test isempty(codes(; i..., pd=3.6e6 + sign * 5.4, qd=2.7e6))
            @test isempty(codes(; i..., pd=3.6e6, qd=2.7e6 + sign * 5.4))
            @test flagged(; i..., pd=3.6e6 + sign * 5.6, qd=2.7e6) == ["E.SOL.LOAD_MODEL_RESIDUAL"]
            @test flagged(; i..., pd=3.6e6, qd=2.7e6 + sign * 5.6) == ["E.SOL.LOAD_MODEL_RESIDUAL"]
        end
    end

    @testset "delta load: each coil has its own tolerance" begin
        # Coils 1-2, 2-3 and 3-1 of 5 MVA, 0 and 1 MVA: tolerances 6, 1 and 2.
        S = [complex(4e6, 3e6), 0.0im, complex(0.8e6, 0.6e6)]
        expected = [6.0, 1.0, 2.0]
        a = cis(-2π / 3)
        net = Dict{String,Any}(
            "bus" => Dict{String,Any}("b" => Dict{String,Any}("terminal_names" => ["1", "2", "3"])),
            "voltage_source" => Dict{String,Any}("vs" => Dict{String,Any}("bus" => "b",
                "terminal_map" => ["1", "2", "3"], "v_magnitude" => fill(V, 3), "v_angle" => angle.([1, a, a^2]))),
            "load" => Dict{String,Any}("ld" => Dict{String,Any}("bus" => "b", "terminal_map" => ["1", "2", "3"],
                "configuration" => "DELTA", "p_nom" => real.(S), "q_nom" => imag.(S), "model" => "constant_power")))
        function found(Δ)
            result = Dict{String,Any}("termination_status" => "LOCALLY_SOLVED",
                "bus" => Dict{String,Any}("b" => Dict{String,Any}(string(k) =>
                    Dict{String,Any}("vr" => real(V * a^(k - 1)), "vi" => imag(V * a^(k - 1))) for k in 1:3)),
                "load" => Dict{String,Any}("ld" => Dict{String,Any}(string(k) =>
                    Dict{String,Any}("pd" => real(S[k]) + Δ[k], "qd" => imag(S[k])) for k in 1:3)))
            cfg = load_config()
            cfg["solution"]["equation_residuals"] = false
            findings = Finding[]
            solution_check(net, result, findings; config=cfg)
            sort([f for f in findings if f.code == "E.SOL.LOAD_RESIDUAL"]; by=f -> f.detail["terminal"])
        end
        @test isempty(found(expected .- 0.1))
        fs = found(expected .+ 0.1)
        @test [f.detail["terminal"] for f in fs] == ["1", "2", "3"]
        @test [f.detail["tolerance"] for f in fs] ≈ expected rtol=RTOL_IDENTITY
        # 5.9 W is inside the tolerance of the first coil only.
        @test [f.detail["terminal"] for f in found(fill(5.9, 3))] == ["2", "3"]
    end

    @testset "an OpenDSS solution of a 15 MW load" begin
        # 2 km at 11 kV, 5 MW + 1 Mvar per phase. OpenDSS stops on the change of its
        # voltages, so the power it reports is off by an amount set by its
        # `tolerance`: far above 6 W at its default 1e-4 and far below at 1e-8.
        dss = OpenDSSDirect
        for (tolerance, expected) in ((1e-4, setpoint), (1e-8, String[]))
            for c in ("Clear", "New Circuit.c basekv=11 pu=1 phases=3 bus1=s Isc3=20000 Isc1=20000",
                      "New Line.l bus1=s bus2=b r1=0.3 x1=0.3 r0=0.6 x0=1 length=2 units=km",
                      "New Load.d bus1=b phases=3 kv=11 kW=15000 kvar=3000 model=1 vminpu=0.5 vmaxpu=1.5",
                      "Set Tolerance=$tolerance", "Set VoltageBases=[11]", "CalcVoltageBases", "Solve")
                dss.Text.Command(c)
            end
            @test dss.Solution.Converged()
            dss.Circuit.SetActiveElement("Load.d")
            for s in 1e3 .* dss.CktElement.Powers()[1:3]
                @test flagged(; p=5e6, q=1e6, pd=real(s), qd=imag(s)) == expected
            end
        end
        dss.Text.Command("Clear")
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
        f = only(codes(; p=Inf, q=0.0, pd=1.0))
        @test f.code == only(setpoint)
        @test occursin("not finite", f.message) && !occursin("tolerance of Inf", f.message)
    end
end
