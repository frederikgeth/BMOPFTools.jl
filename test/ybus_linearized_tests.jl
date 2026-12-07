# Tests for the linearized nodal admittance matrix (ybus_linearized).
#
#   1. analytic folding checks — always run;
#   2. OpenDSS power-flow-residual cross-check (gated on OpenDSSDirect): at
#      OpenDSS's converged voltage v0, the fixed-point relation
#      `Y_lin·v0 = i_comp(v0)` must hold (net current ≈ 0 at every non-source
#      node) for BOTH fold modes — the strongest end-to-end validation of the
#      passive Y *and* the load folding against an independent power flow.

include(joinpath(@__DIR__, "voltage_comparison.jl"))

@testset "ybus_linearized" begin
    using LinearAlgebra, SparseArrays

    _TN = Dict("a" => "1", "b" => "2", "c" => "3", "n" => "4")

    # One WYE load, phase a to a grounded neutral, on a single bus.
    _wye_net(; model, extra=Dict{String,Any}()) = Dict{String,Any}(
        "bus" => Dict{String,Any}(
            "b" => Dict{String,Any}("terminal_names" => ["a", "n"],
                                    "perfectly_grounded_terminals" => ["n"]),
        ),
        "load" => Dict{String,Any}(
            "ld" => merge(Dict{String,Any}(
                "bus" => "b", "terminal_map" => ["a", "n"],
                "configuration" => "WYE", "model" => model,
                "p_nom" => [15_000.0], "q_nom" => [5_000.0]), extra),
        ),
    )

    # ── layer 1: analytic ──────────────────────────────────────────────────────

    @testset "constant-impedance load folds to a shunt admittance" begin
        V = 240.0
        lin = ybus_linearized(_wye_net(model="constant_impedance",
                                       extra=Dict{String,Any}("v_nom" => [V])))
        ia = lin.index[("b", "a")]
        # y_z = (P − jQ)/V²  (phase-to-ground: stamped on the a-diagonal)
        @test Matrix(lin.Y)[ia, ia] ≈ (15_000.0 - 5_000.0im) / V^2
        # constant-Z has no compensation current
        @test all(iszero, lin.i_comp(zeros(ComplexF64, length(lin.nodes))))
    end

    @testset "constant-power load: no fold, current in i_comp" begin
        lin = ybus_linearized(_wye_net(model="constant_power"))
        ia = lin.index[("b", "a")]
        @test nnz(lin.Y) == 0                     # nothing folded into Y
        # i_comp at a test voltage = −conj(S)/conj(V)  (injection = −drawn)
        Vv = zeros(ComplexF64, length(lin.nodes))
        Vv[ia] = 230.0 + 10.0im
        S = 15_000.0 + 5_000.0im
        @test lin.i_comp(Vv)[ia] ≈ -conj(S) / conj(Vv[ia])
    end

    @testset "ZIP split: Z-part folds, I+P-part in i_comp" begin
        V = 240.0
        # αz=0.5 αi=0.2 αp=0.3 ; βz=0.4 βi=0.3 βp=0.3
        extra = Dict{String,Any}("v_nom" => [V],
            "alpha_z" => [0.5], "alpha_i" => [0.2], "alpha_p" => [0.3],
            "beta_z"  => [0.4], "beta_i"  => [0.3], "beta_p"  => [0.3])
        lin = ybus_linearized(_wye_net(model="zip", extra=extra))
        ia = lin.index[("b", "a")]
        P = 15_000.0; Q = 5_000.0
        # y_z = (P·αz − j·Q·βz)/V²
        @test Matrix(lin.Y)[ia, ia] ≈ (P * 0.5 - im * Q * 0.4) / V^2
        # i_comp at V0: S_nz = (P·αi·u + P·αp) + j(Q·βi·u + Q·βp), u = |V|/Vnom
        Vv = zeros(ComplexF64, length(lin.nodes)); Vv[ia] = V + 0im
        u = 1.0
        Snz = (P*0.2*u + P*0.3) + im*(Q*0.3*u + Q*0.3)
        @test lin.i_comp(Vv)[ia] ≈ -conj(Snz) / conj(Vv[ia])
    end

    @testset "exponential (non-integer γ) lives entirely in i_comp" begin
        V = 240.0
        extra = Dict{String,Any}("v_nom" => [V], "gamma_p" => [1.4], "gamma_q" => [1.4])
        lin = ybus_linearized(_wye_net(model="exponential", extra=extra))
        ia = lin.index[("b", "a")]
        @test nnz(lin.Y) == 0                     # γ≠0,2 ⇒ no constant-Z part
        Vv = zeros(ComplexF64, length(lin.nodes)); Vv[ia] = 216.0 + 0im
        u = abs(Vv[ia]) / V
        S = 15_000.0 * u^1.4 + im * 5_000.0 * u^1.4
        @test lin.i_comp(Vv)[ia] ≈ -conj(S) / conj(Vv[ia])
    end

    @testset "fold=:all folds the whole load at v0; i_comp ≡ 0" begin
        V = 230.0 + 0im
        v0 = Dict((("b", "a")) => V)
        lin = ybus_linearized(_wye_net(model="constant_power"); fold=:all, v0=v0)
        ia = lin.index[("b", "a")]
        # equivalent admittance conj(S)/|V|² reproduces S at v0
        @test Matrix(lin.Y)[ia, ia] ≈ conj(15_000.0 + 5_000.0im) / abs(V)^2
        @test all(iszero, lin.i_comp(zeros(ComplexF64, length(lin.nodes))))
        @test lin.i0 !== nothing && all(iszero, lin.i0)
    end

    @testset "open switch keeps the load on its own node (both fold modes)" begin
        V = 240.0
        mk(open) = Dict{String,Any}(
            "bus" => Dict{String,Any}(
                "s" => Dict{String,Any}("terminal_names" => ["a", "n"],
                                        "perfectly_grounded_terminals" => ["n"]),
                "b" => Dict{String,Any}("terminal_names" => ["a", "n"],
                                        "perfectly_grounded_terminals" => ["n"]),
            ),
            "switch" => Dict{String,Any}(
                "sw" => Dict{String,Any}("bus_from" => "s", "bus_to" => "b",
                    "terminal_map_from" => ["a"], "terminal_map_to" => ["a"],
                    "open_switch" => open),
            ),
            "load" => Dict{String,Any}(
                "ld" => Dict{String,Any}(
                    "bus" => "b", "terminal_map" => ["a", "n"],
                    "configuration" => "WYE", "model" => "constant_impedance",
                    "p_nom" => [15_000.0], "q_nom" => [5_000.0], "v_nom" => [V]),
            ),
        )
        yz = (15_000.0 - 5_000.0im) / V^2
        v0 = Dict(("s", "a") => V + 0im, ("b", "a") => V + 0im)
        for kw in ((; fold=:constant_z), (; fold=:all, v0))
            lo = ybus_linearized(mk(true); kw...)
            @test length(lo.nodes) == 2
            is, ib = lo.index[("s", "a")], lo.index[("b", "a")]
            @test is != ib
            @test Matrix(lo.Y)[ib, ib] ≈ yz
            @test iszero(Matrix(lo.Y)[is, :])         # nothing reaches the source side
            lc = ybus_linearized(mk(false); kw...)
            @test length(lc.nodes) == 1               # closed: s.a ≡ b.a
            @test Matrix(lc.Y)[1, 1] ≈ yz
        end
    end

    @testset "argument validation" begin
        @test_throws ArgumentError ybus_linearized(_wye_net(model="constant_power"); fold=:bogus)
        @test_throws ArgumentError ybus_linearized(_wye_net(model="constant_power"); fold=:all)
        lin = ybus_linearized(_wye_net(model="constant_power"))
        @test_throws DimensionMismatch lin.i_comp(ComplexF64[1.0, 2.0])  # wrong length
    end

    # ── layer 2: OpenDSS power-flow residual (gated) ───────────────────────────

    @testset "power-flow residual at OpenDSS solution" begin
        if !_HAS_ODS
            @test_skip "Requires OpenDSSDirect"
        else
            # Decks from_dss imports faithfully (WYE / DELTA / SINGLE_PHASE, ZIP
            # and constant-power), plus CVR import restored from public source IR.
            # pf_zip_3ph remains excluded for its separate line import quirk.
            function residual(deck::String, srcbus::String; atol)
                path = normpath(abspath(joinpath(@__DIR__, "data", "pf_comparison", deck)))
                OpenDSSDirect.dss("Clear")
                OpenDSSDirect.dss("Redirect \"$path\"")
                OpenDSSDirect.dss("Solve")
                # The residual is evaluated at the OpenDSS voltages, so they
                # must be a converged solution.
                @test OpenDSSDirect.Solution.Converged()
                odsv = node_voltages(OpenDSSDirect.Circuit.AllNodeNames(),
                                     OpenDSSDirect.Circuit.AllBusVolts(); rename=lowercase)
                net = from_dss(path)
                # Node identity between OpenDSS and the imported network. Each
                # network terminal names one OpenDSS node, no two terminals
                # name the same node, and every OpenDSS node other than earth
                # (node 0, identified by name) is a network terminal. Terminals
                # OpenDSS does not report are the PowerIO source EMF nodes,
                # filled with their prescribed phasors below; any other is
                # caught there, where every linearized node needs a voltage.
                terminal_nodes = ["$(bid).$(get(_TN, t, t))"
                                  for (bid, b) in net["bus"] for t in b["terminal_names"]]
                @test allunique(terminal_nodes)
                ods_nodes = Set(node for node in keys(odsv) if !is_earth_node(node))
                @test isempty(setdiff(ods_nodes, terminal_nodes))
                # The residual is evaluated at these values, so they must be finite.
                @test all(isfinite, values(odsv))
                v0 = Dict{Tuple{String,String},ComplexF64}()
                for (bid, b) in net["bus"], t in b["terminal_names"]
                    k = "$(bid).$(get(_TN, t, t))"
                    haskey(odsv, k) && (v0[(bid, t)] = odsv[k])
                end
                # The source-equivalent EMF nodes are internal to PowerIO.
                # Fill their prescribed phasors explicitly; never substitute zero
                # for a missing physical-bus voltage from the independent oracle.
                source_nodes = Set{Tuple{String,String}}()
                for source in values(net["voltage_source"])
                    for (t, magnitude, angle) in zip(source["terminal_map"], source["v_magnitude"], source["v_angle"])
                        nd = (source["bus"], t)
                        push!(source_nodes, nd)
                        v0[nd] = magnitude * cis(angle)
                    end
                end
                for fold in (:constant_z, :all)
                    lin = ybus_linearized(net; fold=fold, v0=v0)
                    n = length(lin.nodes)
                    Vv = zeros(ComplexF64, n)
                    for (nd, i) in lin.index
                        i == 0 && continue
                        @test haskey(v0, nd)
                        Vv[i] = v0[nd]
                    end
                    resid = lin.Y * Vv .- lin.i_comp(Vv)
                    maxr = 0.0
                    for (i, nd) in enumerate(lin.nodes)
                        nd in source_nodes && continue  # only prescribed EMF nodes inject
                        maxr = max(maxr, abs(resid[i]))
                    end
                    @test maxr < atol
                end
            end
            residual("pf_exp_1ph.dss", "src"; atol=1e-4)
            residual("pf_zip_1ph.dss",   "src"; atol=1e-3)   # ZIP single-phase
            residual("pf_zip_delta.dss", "src"; atol=1e-3)   # ZIP delta
            residual("pf_delta_load.dss","src"; atol=1e-3)   # const-power delta
            residual("pf_1ph_line.dss",  "src"; atol=1e-3)   # const-power 1φ
            residual("pf_yd_xfmr.dss",   "hv";  atol=1e-2)   # delta loads + Yd xfmr
        end
    end
end
