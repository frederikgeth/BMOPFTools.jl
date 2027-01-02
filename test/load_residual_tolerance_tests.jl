# The load setpoint and load-model residuals against their two limits. A residual
# fails above load_residual_abs + load_residual_rtol · |P + jQ| and passes up to
# power_resolution_W + load_residual_rtol · |P + jQ|; between them the coil is not
# assessed. The expected limits are worked out by hand from the configured
# defaults, 1 W / 1 var, 0.05 W / 0.05 var and 5e-4, and each reported power is
# moved to just inside and just outside of them.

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
        [f for f in findings if f.code in ("E.SOL.LOAD_RESIDUAL", "E.SOL.LOAD_MODEL_RESIDUAL") ||
                                (f.code == "W.SOL.CHECK_UNASSESSED" && f.detail["reason"] == "power_not_resolved")]
    end
    flagged(; kw...) = [f.code for f in codes(; kw...)]
    setpoint = ["E.SOL.LOAD_RESIDUAL"]
    unresolved = ["W.SOL.CHECK_UNASSESSED"]

    tol = BMOPFTools._solution_tolerances()
    @test (tol["load_residual_abs"], tol["load_residual_rtol"], tol["power_resolution_W"]) == (1.0, 5e-4, 0.05)

    @testset "large load: the relative part decides" begin
        # |4 + j3| MVA = 5 MVA, and 5e-4 · 5e6 = 2500 W: a residual fails above 2501 W
        # and passes up to 2500.05 W, for the active and the reactive power alike.
        large = (p=4e6, q=3e6)
        @test isempty(codes(; large...))
        for sign in (1, -1)
            @test isempty(codes(; large..., pd=4e6 + sign * 2499.9))
            @test isempty(codes(; large..., qd=3e6 + sign * 2499.9))
            @test flagged(; large..., pd=4e6 + sign * 2500.9) == unresolved
            @test flagged(; large..., pd=4e6 + sign * 2501.1) == setpoint
            @test flagged(; large..., qd=3e6 + sign * 2501.1) == setpoint
        end
        f = only(codes(; large..., pd=4e6 + 2501.1))
        @test f.severity == ERROR
        @test f.detail["tolerance"] ≈ 2501.0 rtol=RTOL_IDENTITY
        # A unity-power-factor load has reactive setpoint 0, but its reactive
        # residual is still measured against the 5 MVA the coil carries.
        @test isempty(codes(; p=5e6, q=0.0, qd=2499.9))
        @test flagged(; p=5e6, q=0.0, qd=2501.1) == setpoint
        # A mistake of 0.1 % is caught.
        @test flagged(; large..., pd=4e6 * 1.001) == setpoint
    end

    @testset "small and zero loads: the absolute parts decide" begin
        # |4 + j3| VA = 5 VA adds 0.0025 W to both limits.
        for (p, q) in ((4.0, 3.0), (0.0, 0.0)), sign in (1, -1)
            for (error, expected) in ((0.049, String[]), (0.053, unresolved), (0.99, unresolved), (1.01, setpoint))
                @test flagged(; p, q, pd=p + sign * error) == expected
                @test flagged(; p, q, qd=q + sign * error) == expected
            end
        end
        # An error of 3 % on a 5 W load is 0.15 W.
        @test flagged(; p=5.0, q=0.0, pd=1.03 * 5.0) == unresolved
    end

    @testset "voltage-dependent load: scaled by the model's prediction" begin
        # Constant impedance at 0.9 V_nom draws 0.81 of nominal: 3.24 + j2.43 MVA,
        # |S| = 4.05 MVA, so the limit is 2026, not the 2501 of the setpoint.
        z = (p=4e6, q=3e6, v=0.9 * V, model="constant_impedance")
        @test isempty(codes(; z..., pd=3.24e6 + 2024.9, qd=2.43e6))
        @test isempty(codes(; z..., pd=3.24e6, qd=2.43e6 - 2024.9))
        @test flagged(; z..., pd=3.24e6 + 2025.9, qd=2.43e6) == unresolved
        f = only(codes(; z..., pd=3.24e6 + 2026.1, qd=2.43e6))
        @test f.code == "E.SOL.LOAD_MODEL_RESIDUAL"
        @test f.detail["tolerance"] ≈ 2026.0 rtol=RTOL_IDENTITY
        # The message gives both residuals and the tolerance, as for a setpoint.
        @test occursin("|Δp|=2026.1 W, |Δq|=0.0 var, above the tolerance of 2030.0 W / var", f.message)

        # Constant current at 0.9 V_nom draws 0.9 of nominal: 3.6 + j2.7 MVA,
        # |S| = 4.5 MVA, so the limit is 2251.
        i = (p=4e6, q=3e6, v=0.9 * V, model="constant_current")
        for sign in (1, -1)
            @test isempty(codes(; i..., pd=3.6e6 + sign * 2249.9, qd=2.7e6))
            @test isempty(codes(; i..., pd=3.6e6, qd=2.7e6 + sign * 2249.9))
            @test flagged(; i..., pd=3.6e6 + sign * 2251.1, qd=2.7e6) == ["E.SOL.LOAD_MODEL_RESIDUAL"]
            @test flagged(; i..., pd=3.6e6, qd=2.7e6 + sign * 2251.1) == ["E.SOL.LOAD_MODEL_RESIDUAL"]
        end
    end

    @testset "delta load: each coil has its own tolerance" begin
        # Coils 1-2, 2-3 and 3-1 of 5 MVA, 0 and 1 MVA: limits 2501, 1 and 501.
        S = [complex(4e6, 3e6), 0.0im, complex(0.8e6, 0.6e6)]
        expected = [2501.0, 1.0, 501.0]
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
        # 600 W is inside the limit of the first coil only.
        @test [f.detail["terminal"] for f in found(fill(600.0, 3))] == ["2", "3"]
    end

    @testset "configuration" begin
        large = (p=4e6, q=3e6, pd=4e6 + 2000.0)
        # 0 leaves the absolute part alone.
        @test flagged(; large..., solution=Dict("load_residual_rtol" => 0.0)) == setpoint
        # The values before this default: 1 + 1e-6 · 5 MVA = 6 W.
        tight = Dict("load_residual_rtol" => 1e-6)
        @test flagged(; large..., pd=4e6 + 6.1, solution=tight) == setpoint
        @test isempty(codes(; large..., pd=4e6 + 5.04, solution=tight))
        # Without the absolute part nothing is left open: 2500 W decides.
        for (error, expected) in ((2499.9, String[]), (2500.1, setpoint))
            @test flagged(; large..., pd=4e6 + error, solution=Dict("load_residual_abs" => 0.0)) == expected
        end
        # A resolution above load_residual_abs leaves nothing open either.
        small = (p=5.0, q=0.0, pd=5.9)
        @test flagged(; small...) == unresolved
        @test isempty(codes(; small..., solution=Dict("power_resolution_W" => 10.0)))
        @test flagged(; small..., pd=6.1, solution=Dict("power_resolution_W" => 10.0)) == setpoint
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

    # A source, a resistive three-phase line and a star load with earthed neutrals, as
    # a case and as a result with the voltages `vs` and `vl`, the line current `il`
    # and the current `id` the load draws, each per phase. The result is a circuit
    # solution if these are. Every equation check is on.
    function circuit(; R, p, q, v_nom, vs, vl, il, id, model="constant_power")
        net = Dict{String,Any}(
            "bus" => Dict{String,Any}(b => Dict{String,Any}("terminal_names" => ["1", "2", "3", "n"],
                "perfectly_grounded_terminals" => ["n"]) for b in ("s", "b")),
            "voltage_source" => Dict{String,Any}("vs" => Dict{String,Any}("bus" => "s",
                "terminal_map" => ["1", "2", "3"], "v_magnitude" => fill(v_nom, 3), "v_angle" => [0.0, -2π / 3, 2π / 3])),
            "linecode" => Dict{String,Any}("lc" => merge!(
                Dict{String,Any}("R_series_$(a)_$b" => a == b ? R : 0.0 for a in 1:3 for b in 1:3),
                Dict{String,Any}("X_series_$(a)_$b" => 0.0 for a in 1:3 for b in 1:3))),
            "line" => Dict{String,Any}("l" => Dict{String,Any}("bus_from" => "s", "bus_to" => "b", "linecode" => "lc",
                "length" => 1.0, "terminal_map_from" => ["1", "2", "3"], "terminal_map_to" => ["1", "2", "3"])),
            "load" => Dict{String,Any}("ld" => Dict{String,Any}("bus" => "b", "terminal_map" => ["1", "2", "3", "n"],
                "configuration" => "WYE", "p_nom" => fill(p, 3), "q_nom" => fill(q, 3),
                "model" => model, "v_nom" => fill(v_nom, 3))))
        per_phase(f) = Dict{String,Any}(string(k) => Dict{String,Any}(f(k)) for k in 1:3)
        parts(a, b, x) = [a => real(x), b => imag(x)]
        volts(v) = merge!(per_phase(k -> parts("vr", "vi", v[k])), Dict("n" => Dict{String,Any}("vr" => 0.0, "vi" => 0.0)))
        earth(x) = Dict{String,Any}("n" => Dict{String,Any}(parts("cg_r", "cg_i", x)))
        result = Dict{String,Any}("termination_status" => "LOCALLY_SOLVED", "primal_status" => "FEASIBLE_POINT",
            "result_count" => 1, "feasible" => true,
            "bus" => Dict{String,Any}("s" => volts(vs), "b" => volts(vl)),
            "line" => Dict{String,Any}("l" => per_phase(k -> [parts("cr_fr", "ci_fr", il[k]); parts("cr_to", "ci_to", -il[k])])),
            "voltage_source" => Dict{String,Any}("vs" => per_phase(k ->
                [parts("cr", "ci", il[k]); parts("ps", "qs", vs[k] * conj(il[k]))])),
            "load" => Dict{String,Any}("ld" => per_phase(k ->
                [parts("crd", "cid", id[k]); parts("pd", "qd", vl[k] * conj(id[k]))])),
            "ground" => Dict{String,Any}("s" => earth(sum(il)), "b" => earth(-sum(id))))
        return net, result
    end
    function verdict(net, result)
        report = profile_solution(net, result)
        status = report.results[:verdict]["status"]
        return status, [f for f in report.findings if f.code in ("E.SOL.LOAD_RESIDUAL",
            "E.SOL.LOAD_MODEL_RESIDUAL", "E.SOL.DEVICE_POWER_RESIDUAL", "W.SOL.CHECK_UNASSESSED")]
    end

    @testset "a wrong setpoint of a few percent, $P W per phase" for (P, Vn) in ((5.0, 230.0), (5e3, 230.0), (5e6, 6350.0))
        # The line drops about 2 %. The exact solution for a load of `f` times the
        # setpoint is the root of V² − V_s V + R f P = 0, or for a constant impedance
        # Z = V_n²/(f P) the voltage V_s Z/(Z + R).
        R = 0.02 * Vn^2 / P
        turns = cis.([0.0, -2π / 3, 2π / 3])
        solved(f, model) = begin
            v = model == "constant_power" ? (Vn + sqrt(Vn^2 - 4R * f * P)) / 2 : Vn / (1 + R * f * P / Vn^2)
            i = (Vn - v) / R
            circuit(; R, p=P, q=0.0, v_nom=Vn, vs=Vn * turns, vl=v * turns, il=i * turns, id=i * turns, model)
        end
        for model in ("constant_power", "constant_impedance")
            @test verdict(solved(1.0, model)...) == ("checks_passed", [])
            for f in (0.97, 1.03)
                status, findings = verdict(solved(f, model)...)
                # 3 % of 5 W is 0.15 W: the result does not pass, and no check fails.
                @test status == (P < 10 ? "indeterminate" : "failed")
                expected = P < 10 ? "W.SOL.CHECK_UNASSESSED" :
                           model == "constant_power" ? "E.SOL.LOAD_RESIDUAL" : "E.SOL.LOAD_MODEL_RESIDUAL"
                @test unique(f.code for f in findings) == [expected]
                P < 10 && @test only(findings).detail["reason"] == "power_not_resolved"
            end
            # The same wrong load, reported with the power it should have.
            net, result = solved(1.03, model)
            right = solved(1.0, model)[2]["load"]["ld"]
            for k in ("1", "2", "3"), field in ("pd", "qd")
                result["load"]["ld"][k][field] = right[k][field]
            end
            status, findings = verdict(net, result)
            @test status == (P < 10 ? "indeterminate" : "failed")
            @test (P < 10 ? "W.SOL.CHECK_UNASSESSED" : "E.SOL.DEVICE_POWER_RESIDUAL") in [f.code for f in findings]
        end
    end

    @testset "an OpenDSS solution of a 15 MW load" begin
        # 11 kV, 5 MW + 1.5 Mvar per phase. OpenDSS stops on the change of its
        # voltages, so the power it reports is off by an amount set by its
        # `tolerance`. Its default of 1e-4 passes, and 1e-2 does not.
        dss = OpenDSSDirect
        Vn = 11e3 / sqrt(3)
        for (tolerance, R, expected) in ((1e-4, 0.08, "checks_passed"), (1e-8, 0.08, "checks_passed"),
                                         (1e-8, 1.0, "checks_passed"), (1e-2, 1.0, "failed"))
            for c in ("Clear", "New Circuit.c basekv=11 pu=1 phases=3 bus1=s R1=1e-7 X1=1e-7 R0=1e-7 X0=1e-7",
                      "New Line.l bus1=s bus2=b phases=3 r1=$R x1=0 r0=$R x0=0 c1=0 c0=0 length=1",
                      "New Load.d bus1=b phases=3 kv=11 kW=15000 kvar=4500 model=1 vminpu=0.5 vmaxpu=1.5",
                      "Set Tolerance=$tolerance", "Set VoltageBases=[11]", "CalcVoltageBases", "Solve")
                dss.Text.Command(c)
            end
            @test dss.Solution.Converged()
            volts = Dict(zip(dss.Circuit.AllNodeNames(), dss.Circuit.AllBusVolts()))
            currents(element) = (dss.Circuit.SetActiveElement(element); dss.CktElement.Currents()[1:3])
            net, result = circuit(; R, p=5e6, q=1.5e6, v_nom=Vn, vs=[volts["s.$k"] for k in 1:3],
                                  vl=[volts["b.$k"] for k in 1:3], il=currents("Line.l"), id=currents("Load.d"))
            status, findings = verdict(net, result)
            @test status == expected
            @test ("E.SOL.LOAD_RESIDUAL" in [f.code for f in findings]) == (expected == "failed")
        end
        dss.Text.Command("Clear")
    end
end
