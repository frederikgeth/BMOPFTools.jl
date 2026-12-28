# Regulators whose galvanic bond repeats a voltage relation the case already
# states (issue #979): a bond between two earthed terminals, and the parallel
# bonds of a bank. Such a bond made the KKT matrix singular, and Ipopt solved or
# stopped in Restoration_Failed depending on rounding.
#
# Requires opendss_oracle_helpers.jl, included by runtests.jl before this file.

using LinearAlgebra: rank, norm

const _REG_BOND_DIR = joinpath(@__DIR__, "data", "regulator_bonds")

# Winding and earth currents against OpenDSS, relative. The stopping tolerances of
# the two solvers set the difference: at most 7.6e-9 with the constant-power load
# and 3e-11 without it (December 2026), so the margin is 130. An earth current
# that included part of a circulating bond current would be off by that part.
const REG_BOND_CURRENT_RTOL = 1e-6

# Dependent equality rows of the model, over the variables that are not fixed,
# with each column scaled to unit norm. Reads affine rows only, so the case must
# have a fixed tap, no constant-power load and no power rating.
function _dependent_equalities(net; per_unit)
    ctx = build_opf_model(net; optimizer=Ipopt.Optimizer, per_unit)
    enforce_kcl!(ctx)
    free = [v for v in JuMP.all_variables(ctx.model) if !JuMP.is_fixed(v)]
    column = Dict(v => k for (k, v) in enumerate(free))
    rows = JuMP.all_constraints(ctx.model, JuMP.AffExpr, JuMP.MOI.EqualTo{Float64})
    @assert isempty(JuMP.all_constraints(ctx.model, JuMP.QuadExpr, JuMP.MOI.EqualTo{Float64}))
    J = zeros(length(rows), length(free))
    for (i, row) in enumerate(rows), (v, a) in JuMP.constraint_object(row).func.terms
        haskey(column, v) && (J[i, column[v]] += a)
    end
    for c in eachcol(J)
        iszero(norm(c)) || (c ./= norm(c))
    end
    return length(rows) - rank(J)
end

# The network of issue #979: regulators on the given phases of an 11 kV source
# with only a cable behind them.
function _reg_bond_case(; phases=[1], type="B", tap=1.0, charging=true, supply=true,
                        subtype="single_phase_autotransformer", earthed=true)
    wires = [string.(phases); "n"]
    bus(terminals; earthed=true) = Dict{String,Any}("terminal_names" => terminals,
        "neutral_terminal" => "n",
        "perfectly_grounded_terminals" => earthed ? ["n"] : String[])
    cable = Dict{String,Any}()
    for k in eachindex(wires)
        cable["R_series_$(k)_$(k)"] = 5e-4
        cable["X_series_$(k)_$(k)"] = 1e-4
        charging && k < length(wires) && for side in ("from", "to")
            cable["B_$(side)_$(k)_$(k)"] = _REG_BOND_B
        end
    end
    net = Dict{String,Any}(
        "bus" => Dict{String,Any}("src" => bus(["1", "2", "3", "n"]),
            "b1" => bus(wires; earthed), "b2" => bus(wires; earthed)),
        "voltage_source" => Dict{String,Any}("vs" => Dict{String,Any}("bus" => "src",
            "terminal_map" => ["1", "2", "3"], "v_magnitude" => fill(11000.0, 3),
            "v_angle" => [0.0, -2pi / 3, 2pi / 3], "cost" => [1.0, 1.0, 1.0])),
        "linecode" => Dict{String,Any}("cable" => cable),
        "line" => Dict{String,Any}("b" => Dict{String,Any}("bus_from" => "b1",
            "bus_to" => "b2", "length" => 1000.0, "linecode" => "cable",
            "terminal_map_from" => wires, "terminal_map_to" => wires)),
        "transformer" => Dict{String,Any}(subtype => Dict{String,Any}()))
    for p in phases
        unit = Dict{String,Any}("bus_from" => "src", "bus_to" => "b1",
            "terminal_map_from" => ["$p", "n"], "terminal_map_to" => ["$p", "n"],
            "v_nom_from" => 11000.0, "v_nom_to" => 11000.0, "s_rating" => 5e6,
            "r_series_from" => 0.1, "x_series_from" => 0.4)
        merge!(unit, subtype == "single_phase" ? Dict{String,Any}("tap" => tap) :
            Dict{String,Any}("tap_ratio" => tap, "regulator_type" => type))
        net["transformer"][subtype]["R$p"] = unit
    end
    if supply       # an unrelated loaded 11 kV/240 V transformer
        net["bus"]["a"] = bus(["1", "n"])
        net["load"] = Dict{String,Any}("ld" => Dict{String,Any}("bus" => "a",
            "terminal_map" => ["1", "n"], "configuration" => "SINGLE_PHASE",
            "p_nom" => [10e3], "q_nom" => [2e3]))
        get!(net["transformer"], "single_phase", Dict{String,Any}())["T1"] =
            Dict{String,Any}("bus_from" => "src", "bus_to" => "a",
                "terminal_map_from" => ["1", "n"], "terminal_map_to" => ["1", "n"],
                "v_nom_from" => 11000.0, "v_nom_to" => 240.0, "s_rating" => 50e3,
                "r_series_from" => 12.0, "x_series_from" => 48.0, "tap" => 1.0)
    end
    return net
end
const _REG_BOND_B = 2pi * 50 * 0.3e-6 / 1000 / 2     # S/m at each cable end

# Voltage ratio b1/src of that network by series-parallel reduction: the cable
# seen through the ideal ratio n behind the regulator's impedance.
function _reg_bond_ratio(; type, tap, charging)
    n = type == "B" ? 1 / tap : tap
    y = charging ? im * _REG_BOND_B * 1000 : 0.0im
    load = y + (iszero(y) ? 0.0im : 1 / (0.5 + 0.1im + 1 / y))
    return 1 / (n + (0.1 + 0.4im) * load / n)
end

_reg_bond_v(r, bus, t) = complex(r["bus"][bus][t]["vr"], r["bus"][bus][t]["vi"])

@testset "Regulator bond: the variants of issue #979 against the closed form" begin
    for (phases, type, tap, charging, supply) in (
            ([1], "B", 1.0, true, true), ([1], "B", 0.95, true, true),
            ([1], "B", 1.05, true, true), ([1], "B", 1.0, false, true),
            ([1], "B", 1.0, true, false), ([1], "A", 1.0, true, true),
            ([1], "A", 1.05, false, false), ([1, 2], "B", 1.05, true, true),
            ([1, 2, 3], "B", 0.95, true, true))
        net = _reg_bond_case(; phases, type, tap, charging, supply)
        ratio = _reg_bond_ratio(; type, tap, charging)
        for per_unit in (true, false), solver in (solve_opf, solve_pf)
            r = solver(net; optimizer=Ipopt.Optimizer, per_unit)
            @test r["termination_status"] in SOLVED_STATUSES
            for p in phases
                @test _reg_bond_v(r, "b1", "$p") ≈ ratio * _reg_bond_v(r, "src", "$p") rtol=RTOL_BASE_INVARIANCE
            end
        end
    end
    # The two-winding unit in the same place has no bond.
    twin = _reg_bond_case(; subtype="single_phase")
    for per_unit in (true, false)
        r = solve_opf(twin; optimizer=Ipopt.Optimizer, per_unit)
        @test r["termination_status"] in SOLVED_STATUSES
    end
end

@testset "Regulator bond: the equality rows are independent" begin
    # Independent of the solver, its version and the platform. Before the fix
    # each redundant bond left two dependent rows and two free currents.
    for per_unit in (true, false), phases in ([1], [1, 2], [1, 2, 3]), earthed in (true, false)
        net = _reg_bond_case(; phases, earthed, supply=false)
        for unit in values(net["transformer"]["single_phase_autotransformer"])
            delete!(unit, "s_rating")
        end
        @test _dependent_equalities(net; per_unit) == 0
    end
end

@testset "Regulator bond: which bonds are redundant" begin
    function redundant(net; also=Tuple{String,String}[])
        labels = BMOPFTools._neutral_labels(net)
        earthed = Set((b, t) for (b, bus) in net["bus"]
                      for t in bus["perfectly_grounded_terminals"])
        ext = Base.get_extension(BMOPFTools, :BMOPFOpfExt)
        return ext._redundant_regulator_bonds(net["transformer"], labels, union(earthed, also))
    end
    # Two earthed neutrals: every bond. One earthed neutral: one unit keeps it.
    @test redundant(_reg_bond_case()) == Set(["R1"])
    @test redundant(_reg_bond_case(; phases=[1, 2, 3])) == Set(["R1", "R2", "R3"])
    @test redundant(_reg_bond_case(; earthed=false)) == Set{String}()
    @test redundant(_reg_bond_case(; phases=[1, 2, 3], earthed=false)) == Set(["R2", "R3"])
    # The two-winding subtype has no bond.
    @test redundant(_reg_bond_case(; subtype="single_phase")) == Set{String}()
    # Units in series do not repeat a bond, until the far end is earthed.
    series = _reg_bond_case(; earthed=false)
    units = series["transformer"]["single_phase_autotransformer"]
    units["R2"] = merge(units["R1"], Dict{String,Any}("bus_from" => "b1", "bus_to" => "b2"))
    delete!(series, "line")
    @test redundant(series) == Set{String}()
    @test redundant(series; also=[("b2", "n")]) == Set(["R2"])

    # Open-delta banks bond a phase: two line-to-line units share it, and it is
    # earthed on both sides of a corner-earthed delta.
    terminals = ["1", "2", "3"]
    buses = Dict{String,Any}(b => Dict{String,Any}("terminal_names" => terminals,
        "perfectly_grounded_terminals" => String[]) for b in ("f", "t"))
    unit(map) = Dict{String,Any}("bus_from" => "f", "bus_to" => "t",
        "terminal_map_from" => map, "terminal_map_to" => map)
    pair = Dict{String,Any}("bus" => buses, "transformer" => Dict{String,Any}(
        "single_phase_autotransformer" =>
            Dict{String,Any}("A" => unit(["1", "2"]), "C" => unit(["3", "2"]))))
    @test redundant(pair) == Set(["C"])
    bank = Dict{String,Any}("bus" => buses, "transformer" => Dict{String,Any}(
        "open_delta_regulator" => Dict{String,Any}("OD" =>
            merge(unit(terminals), Dict{String,Any}("connection" => "ABBC")))))
    @test redundant(bank) == Set{String}()
    @test redundant(bank; also=[("f", "2")]) == Set{String}()
    @test redundant(bank; also=[("f", "2"), ("t", "2")]) == Set(["OD"])
end

@testset "OpenDSS oracle: regulator earthed on both sides, through from_dss" begin
    deck = joinpath(_REG_BOND_DIR, "lone_regulator.dss")
    imported = _quiet(() -> from_dss(deck))
    record = imported["transformer"]["single_phase_autotransformer"]["reg"]
    neutral = record["terminal_map_from"][2]
    # The deck earths both windings, so the bond joins two earthed terminals.
    @test all(b -> neutral in imported["bus"][b]["perfectly_grounded_terminals"], ("src", "reg"))
    phase = record["terminal_map_from"][1]
    for tap in (0.95, 1.0, 1.05), loading in (0.0, 1.0)
        OpenDSSDirect.dss("Redirect \"$(normpath(deck))\"")
        OpenDSSDirect.dss("Edit Transformer.reg wdg=2 tap=$tap")
        OpenDSSDirect.dss("Set LoadMult=$loading")
        OpenDSSDirect.dss("Solve")
        _ods_require_converged("lone_regulator.dss at tap $tap, load $loading")
        V_ods = _ods_node_voltages()
        OpenDSSDirect.Circuit.SetActiveElement("Transformer.reg")
        # Into the element: phase and return of the source winding, then of the
        # regulated winding. OpenDSS isolates the windings, so each return
        # current goes to the earth of its own side.
        I = ComplexF64.(OpenDSSDirect.CktElement.Currents())
        for type in ("A", "B")
            net = deepcopy(imported)
            unit = net["transformer"]["single_phase_autotransformer"]["reg"]
            unit["regulator_type"] = type
            unit["tap_ratio"] = type == "B" ? tap : 1 / tap
            for load in values(net["load"])
                load["p_nom"] = loading .* load["p_nom"]
                load["q_nom"] = loading .* load["q_nom"]
            end
            for solver in (solve_opf, solve_pf), per_unit in (true, false)
                r = solver(net; optimizer=Ipopt.Optimizer, per_unit)
                @test r["termination_status"] in SOLVED_STATUSES
                V = Dict("$b.1" => _reg_bond_v(r, b, phase) for b in ("src", "reg", "end"))
                _cmp_volts(V_ods, V; label="lone regulator $type $tap: ")
                winding = r["transformer"]["reg"]
                current(side) = complex(winding[side]["1"]["cr"], winding[side]["1"]["ci"])
                earth(b) = complex(r["ground"][b][neutral]["cg_r"], r["ground"][b][neutral]["cg_i"])
                for (value, reference) in ((current("fr"), I[1]), (current("to"), I[3]),
                                           (earth("src"), I[2]), (earth("reg"), I[4]))
                    @test value ≈ reference rtol=REG_BOND_CURRENT_RTOL
                end
            end
        end
    end
end

@testset "OpenDSS oracle: two regulators that share an unearthed neutral bushing" begin
    V_ods = _ods_volts(joinpath(_REG_BOND_DIR, "regulator_bank.dss"))
    z = 2400.0^2 / 500e3
    bus(terminals, earthed) = Dict{String,Any}("terminal_names" => terminals,
        "neutral_terminal" => "n", "perfectly_grounded_terminals" => earthed)
    unit(p, tap) = Dict{String,Any}("bus_from" => "src", "bus_to" => "reg",
        "terminal_map_from" => [p, "n"], "terminal_map_to" => [p, "n"],
        "tap_ratio" => tap, "regulator_type" => "B", "s_rating" => 500e3,
        "r_series_from" => 0.005z, "r_series_to" => 0.005z, "x_series_from" => 0.01z)
    load(p, P, Q) = Dict{String,Any}("bus" => "end", "terminal_map" => [p, "n"],
        "configuration" => "SINGLE_PHASE", "p_nom" => [P], "q_nom" => [Q])
    wires = ["1", "2", "n"]
    net = Dict{String,Any}(
        "bus" => Dict{String,Any}("src" => bus(["1", "2", "3", "n"], ["n"]),
            "reg" => bus(wires, String[]), "end" => bus(wires, String[])),
        "voltage_source" => Dict{String,Any}("vs" => Dict{String,Any}("bus" => "src",
            "terminal_map" => ["1", "2", "3"], "v_magnitude" => fill(2400.0, 3),
            "v_angle" => [0.0, -2pi / 3, 2pi / 3], "cost" => [1.0, 1.0, 1.0])),
        "line" => Dict{String,Any}("b" => Dict{String,Any}("bus_from" => "reg",
            "bus_to" => "end", "terminal_map_from" => wires, "terminal_map_to" => wires,
            "R_series_1_1" => 0.3, "R_series_2_2" => 0.3, "R_series_3_3" => 0.6,
            "X_series_1_1" => 0.1, "X_series_2_2" => 0.1, "X_series_3_3" => 0.2)),
        "transformer" => Dict{String,Any}("single_phase_autotransformer" =>
            Dict{String,Any}("reg1" => unit("1", 1.05), "reg2" => unit("2", 0.975))),
        "load" => Dict{String,Any}("l1" => load("1", 400e3, 100e3), "l2" => load("2", 150e3, 30e3)))
    # The neutral conductor carries the return of unequal loads, so its far end
    # is well away from earth and the comparison sees the neutral path.
    @test abs(V_ods["end.4"]) > 1000 * ORACLE_PF_ATOL_V
    for solver in (solve_opf, solve_pf), per_unit in (true, false)
        r = solver(net; optimizer=Ipopt.Optimizer, per_unit)
        @test r["termination_status"] in SOLVED_STATUSES
        _cmp_volts(V_ods, _result_node_volts(r); label="regulator bank pu=$per_unit: ")
    end
end
