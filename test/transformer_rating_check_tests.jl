using Test, BMOPFTools, LinearAlgebra

# The winding equations behind the transformer rating checks, against the
# primitive admittances (compared with OpenDSS in transformer_opendss_tests.jl)
# and against the ratings the case declares. No solver.

const _TRC_IMPEDANCE = Dict{String,Any}("r_series_from" => 0.11, "x_series_from" => 0.07,
    "r_series_to" => 0.023, "x_series_to" => 0.019, "g_no_load" => 2e-3, "b_no_load" => -3e-3)

function _trc_record(kind)
    kind == "n_winding" && return Dict{String,Any}(
        "windings" => [Dict{String,Any}("bus" => b, "terminal_map" => tm, "configuration" => c,
                "v_nom" => v, "r_winding" => r)
            for (b, tm, c, v, r) in (("f", ["a", "b", "c"], "DELTA", 400.0, 0.1),
                ("t", ["a", "b", "c", "n"], "WYE", 120.0, 0.02),
                ("u", ["a", "b", "c", "n"], "WYE", 60.0, 0.01))],
        "x_sc" => Dict{String,Any}("1_2" => 0.2, "1_3" => 0.25, "2_3" => 0.1))
    abc, abcn = ["a", "b", "c"], ["a", "b", "c", "n"]
    from, to = Dict("single_phase" => (abcn, abcn), "wye_delta" => (abcn, abc),
        "delta_wye" => (abc, abcn), "center_tap" => (["a", "n"], ["x1", "n", "x2"]),
        "single_phase_autotransformer" => (["a", "n"], ["a", "n"]),
        "open_delta_regulator" => (abc, abc))[kind]
    x = merge(_TRC_IMPEDANCE, Dict{String,Any}("bus_from" => "f", "bus_to" => "t",
        "terminal_map_from" => from, "terminal_map_to" => to,
        "v_nom_from" => 400.0, "v_nom_to" => 120.0, "tap" => 1.04))
    if kind in ("single_phase_autotransformer", "open_delta_regulator")
        x["regulator_type"] = "B"
        x["tap_ratio"] = kind == "open_delta_regulator" ? [1.05, 0.97] : 1.05
        x["connection"] = "ABBC"
    end
    x
end
const _TRC_KINDS = ("single_phase", "wye_delta", "delta_wye", "center_tap",
    "single_phase_autotransformer", "open_delta_regulator", "n_winding")

@testset "Transformer rating checks: winding equations and limits" begin
    @testset "winding currents add up to the primitive's terminal currents: $kind" for kind in _TRC_KINDS
        x = _trc_record(kind)
        nodes, Y = kind == "n_winding" ? BMOPFTools.nwinding_yprim(x) : transformer_yprim(x, kind)
        V = Dict(node => 200.0 * cis(0.9k) + 3k for (k, node) in enumerate(nodes))
        at(row) = sum((c * V[node] for (node, c) in row); init=0.0im)
        expected = Dict(zip(nodes, Y * [V[node] for node in nodes]))
        total = Dict(node => 0.0im for node in nodes)
        for w in BMOPFTools._xfmr_windings(x, kind)
            current = at(w.current) + at(w.excitation)
            if kind in ("wye_delta", "delta_wye", "center_tap")
                # Reported per terminal of the map.
                total[(x[w.side == "fr" ? "bus_from" : "bus_to"], w.terminal)] += current
            else
                # Reported per coil: it enters one end and leaves the other.
                for (node, c) in w.coil
                    total[node] += c * current
                end
            end
        end
        # The wye_delta and delta_wye currents leave the no-load shunt out, as
        # the OPF's do, and so do the open-delta ones; compare those without it.
        if kind in ("wye_delta", "delta_wye", "open_delta_regulator")
            bare = merge(x, Dict{String,Any}("g_no_load" => 0.0, "b_no_load" => 0.0))
            nodes, Y = transformer_yprim(bare, kind)
            expected = Dict(zip(nodes, Y * [V[node] for node in nodes]))
        end
        scale = maximum(abs, values(expected))
        for node in nodes
            @test total[node] ≈ expected[node] atol = 100 * RTOL_IDENTITY * scale
        end
    end

    @testset "the share of the rating on each winding" begin
        # (side, k) => VA for a 9 kVA rating, from the OPF's rule per subtype.
        expected = Dict(
            "single_phase" => Dict(("fr", k) => 3000.0 for k in 1:3),
            "wye_delta" => Dict(("fr", k) => 3000.0 for k in 1:3),
            "delta_wye" => Dict(("to", k) => 3000.0 for k in 1:3),
            "center_tap" => Dict(("fr", 1) => 9000.0, ("to", 1) => 4500.0, ("to", 3) => 4500.0),
            "single_phase_autotransformer" => Dict(("fr", 1) => 9000.0),
            "open_delta_regulator" => Dict(("fr", 1) => 9000.0, ("fr", 2) => 9000.0),
            "n_winding" => Dict{Tuple{String,Int},Float64}())
        caps_of(x, kind) = BMOPFTools._xfmr_winding_caps(x, kind, BMOPFTools._xfmr_windings(x, kind))
        for kind in _TRC_KINDS
            x = _trc_record(kind)
            @test isempty(caps_of(x, kind))
            for absent in (0.0, Inf, nothing, true, -1.0)
                x["s_rating"] = absent
                @test isempty(caps_of(x, kind))
            end
            x["s_rating"] = 9000.0
            caps = caps_of(x, kind)
            @test all(c -> c.quantity === :power, caps)
            @test Dict((c.winding.side, c.winding.k) => c.limit for c in caps) == expected[kind]
        end
        # An n-winding unit is rated winding by winding, per leg.
        x = _trc_record("n_winding")
        x["windings"][2]["s_max"] = 6000.0
        x["windings"][3]["i_max"] = 7.0
        caps = caps_of(x, "n_winding")
        @test Dict((c.winding.side, c.winding.k, c.quantity) => c.limit for c in caps) ==
            merge(Dict(("w2", k, :power) => 2000.0 for k in 1:3), Dict(("w3", k, :current) => 7.0 for k in 1:3))
        # A scalar current rating is winding 1's, as the OPF reads it.
        x = _trc_record("single_phase"); x["i_max_from"] = 5.0
        c = only(caps_of(x, "single_phase"))
        @test (c.winding.side, c.winding.k, c.limit) == ("fr", 1, 5.0)
        # A value that cannot be a rating is listed, an absent one is not.
        for (value, invalid) in ((-1.0, true), (NaN, true), ("5000", true), (true, true),
                                 (0.0, true), (Inf, false), (nothing, false))
            x = _trc_record("single_phase"); x["s_rating"] = value
            @test BMOPFTools._xfmr_invalid_ratings(x, "single_phase") == (invalid ? ["s_rating"] : String[])
        end
        # `s_rating` caps nothing on an `n_winding` unit, but must still be valid.
        for (value, invalid) in ((0.0, true), (-5.0, true), (nothing, false), (9000.0, false))
            x = Dict{String,Any}("windings" => Any[], "s_rating" => value)
            @test BMOPFTools._xfmr_invalid_ratings(x, "n_winding") == (invalid ? ["s_rating"] : String[])
        end
        # A zero current rating is a limit; a null entry of a list is invalid.
        for (value, invalid) in (([0.0], false), ([nothing], true), (nothing, false))
            x = _trc_record("single_phase"); x["i_max_from"] = value
            @test BMOPFTools._xfmr_invalid_ratings(x, "single_phase") == (invalid ? ["i_max_from"] : String[])
        end
        # Current ratings are positional and an infinite one is no limit.
        x = _trc_record("center_tap")
        x["i_max_from"] = [10.0, Inf]; x["i_max_to"] = [20.0, 0.0, 30.0]
        @test Set((c.winding.side, c.winding.k, c.limit) for c in caps_of(x, "center_tap")) ==
            Set([("fr", 1, 10.0), ("to", 1, 20.0), ("to", 2, 0.0), ("to", 3, 30.0)])
    end

    @testset "an ideal unit has no winding current" begin
        for kind in _TRC_KINDS
            x = _trc_record(kind)
            for key in keys(x)
                startswith(key, "r_series") || startswith(key, "x_series") || continue
                x[key] = 0.0
            end
            if kind == "n_winding"
                foreach(w -> (w["r_winding"] = 0.0), x["windings"])
                x["x_sc"] = Dict{String,Any}(k => 0.0 for k in keys(x["x_sc"]))
            end
            @test all(w -> w.current === nothing, BMOPFTools._xfmr_windings(x, kind))
        end
    end

    @testset "a center tap with one zero star arm" begin
        # The arms zh, z1, z2 couple the LV ports as [zh+z1 -zh; -zh zh+z2]
        # up to sign, invertible with any one arm zero: with zh = 0 each leg
        # is its own circuit, i = (u_hv/n - u_leg)/z_leg.
        x = _trc_record("center_tap")
        x["r_series_from"] = 0.0; x["x_series_from"] = 0.0
        x["g_no_load"] = 0.0; x["b_no_load"] = 0.0
        V = Dict(("f", "a") => 402.0 + 3im, ("f", "n") => 0.0im,
                 ("t", "x1") => 114.0 - 2im, ("t", "n") => 1.0 + 0im, ("t", "x2") => -113.0 + 1im)
        at(row) = sum((c * V[node] for (node, c) in row); init=0.0im)
        w = Dict((w.side, w.k) => w for w in BMOPFTools._xfmr_windings(x, "center_tap"))
        u = V[("f", "a")] / (400.0 / 120.0 * 1.04)
        z = complex(0.023, 0.019)
        leg1 = (u - (V[("t", "x1")] - V[("t", "n")])) / z
        leg2 = (u - (V[("t", "n")] - V[("t", "x2")])) / z
        @test at(w[("to", 1)].current) ≈ -leg1 rtol = 100 * RTOL_IDENTITY
        @test at(w[("to", 3)].current) ≈ leg2 rtol = 100 * RTOL_IDENTITY
    end

    @testset "an unreadable record is unassessed, not an error" begin
        x = _trc_record("delta_wye"); x["terminal_map_from"] = ["a", "b"]; x["s_rating"] = 9000.0
        net = Dict{String,Any}("bus" => Dict{String,Any}(
                "f" => Dict{String,Any}("terminal_names" => ["a", "b"]),
                "t" => Dict{String,Any}("terminal_names" => ["a", "b", "c", "n"])),
            "transformer" => Dict{String,Any}("delta_wye" => Dict{String,Any}("t1" => x)))
        unit = only(BMOPFTools._transformer_winding_states(net, Dict{String,Any}()))
        @test unit.reason == "transformer_record_unreadable"
        checks = BMOPFTools._transformer_rating_checks([unit], BMOPFTools._solution_tolerances(),
                                                       (v, lb, ub) -> (false, false))
        @test only(checks).status === :unassessed
    end
end
