# Regulators whose galvanic bond repeats a voltage relation the case already
# states (issue #979): a bond between two earthed terminals, and the parallel
# bonds of a bank. Such a bond made the KKT matrix singular, and Ipopt solved or
# stopped in Restoration_Failed depending on rounding.
#
# A bond that closes a loop with a closed switch, a zero-impedance line or an
# ideal transformer has the same defect (issue #982). There the case holds an
# element it can change, so analysis reports it and the build refuses it.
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
        bonds = BMOPFTools._regulator_bonds(net["transformer"], labels)
        return BMOPFTools._redundant_regulator_bonds(bonds, union(earthed, also))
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

# ── Loops that a bond closes with an ideal element (issue #982) ───────────────

_bond_bus(terminals; earthed=false) = Dict{String,Any}("terminal_names" => terminals,
    "neutral_terminal" => "n", "perfectly_grounded_terminals" => earthed ? ["n"] : String[])
_bond_branch(from, to, map; kw...) = Dict{String,Any}("bus_from" => from, "bus_to" => to,
    "terminal_map_from" => map, "terminal_map_to" => map, (string(k) => v for (k, v) in kw)...)
_bond_z(n, r, x) = Dict{String,Any}(("$(p)_series_$(k)_$(k)" => v
    for (p, v) in (("R", r), ("X", x)) for k in 1:n)...)
# 1 % resistance and 1 % reactance on 500 kVA, 2.4 kV, as in the decks.
_bond_unit(from, to, map; z=2400.0^2 / 500e3, kw...) = merge(
    _bond_branch(from, to, map; tap_ratio=1.05, regulator_type="B"),
    Dict{String,Any}("r_series_from" => 0.005z, "r_series_to" => 0.005z,
                     "x_series_from" => 0.01z),
    Dict{String,Any}(string(k) => v for (k, v) in kw))

# src =regulator(s)=> reg --links--> mid -> end, the network of regulator_switch.dss.
# Each link is (from, to, kind): a :closed or :open switch, or a line of the given
# resistance. Only the neutrals of `earthed` (and the source bus) are earthed.
function _bond_loop_case(links; phases=["1"], earthed=["mid"], loaded=true, type="B", tap=1.05)
    wires = [phases; "n"]
    n = length(wires)
    named = unique!([collect(Iterators.flatten((l[1], l[2]) for l in links)); "reg"; "mid"; "end"])
    net = Dict{String,Any}(
        "bus" => Dict{String,Any}(b => _bond_bus(wires; earthed=b in earthed)
                                  for b in named if b != "src"),
        "voltage_source" => Dict{String,Any}("vs" => Dict{String,Any}("bus" => "src",
            "terminal_map" => ["1", "2", "3"], "v_magnitude" => fill(2400.0, 3),
            "v_angle" => [0.0, -2pi / 3, 2pi / 3], "cost" => [1.0, 1.0, 1.0])),
        "line" => Dict{String,Any}("b" =>
            merge(_bond_branch("mid", "end", wires), _bond_z(n, 0.3, 0.1))),
        "switch" => Dict{String,Any}(),
        "transformer" => Dict{String,Any}("single_phase_autotransformer" => Dict{String,Any}(
            "R$p" => _bond_unit("src", "reg", [p, "n"]; tap_ratio=tap, regulator_type=type)
            for p in phases)))
    net["bus"]["src"] = _bond_bus(["1", "2", "3", "n"]; earthed=true)
    for (k, (from, to, kind)) in enumerate(links)
        if kind isa Symbol
            net["switch"]["k$k"] = _bond_branch(from, to, wires; open_switch=kind === :open)
        else
            net["line"]["k$k"] = merge(_bond_branch(from, to, wires), _bond_z(n, kind, 0.0))
        end
    end
    loaded && (net["load"] = Dict{String,Any}("l$p" => Dict{String,Any}("bus" => "end",
        "terminal_map" => [p, "n"], "configuration" => "SINGLE_PHASE",
        "p_nom" => [400e3], "q_nom" => [100e3]) for p in phases))
    return net
end

_ideal_loop_findings(net) = filter(f -> f.code == "E.INT.IDEAL_LOOP", analyze(net).findings)

# Whether the OPF builds, with the refusal checked to be this one. Analysis and
# build must agree, so every case goes through both.
function _bond_builds(net)
    outcomes = map((true, false)) do per_unit
        try
            build_opf_model(net; optimizer=Ipopt.Optimizer, per_unit)
            true
        catch err
            err isa ArgumentError && occursin("E.INT.IDEAL_LOOP", sprint(showerror, err)) ||
                rethrow()
            false
        end
    end
    return only(unique(outcomes))
end

@testset "Regulator bond: a loop with a switch or zero-impedance line is refused" begin
    # (links, options, the element reported, its conductor)
    for (links, options, element, conductor) in (
            # earthed supply side, load side tied to an earthed neutral
            ([("reg", "mid", :closed)], (;), "k1", 2),
            ([("reg", "mid", :closed)], (; loaded=false), "k1", 2),
            ([("reg", "mid", :closed)], (; type="A", tap=0.95), "k1", 2),
            ([("reg", "mid", 0.0)], (;), "k1", 2),
            ([("reg", "mid", 0.0)], (; loaded=false), "k1", 2),
            # through one and two buses in between
            ([("reg", "x", :closed), ("x", "mid", :closed)], (;), "k2", 2),
            ([("reg", "x", 0.0), ("x", "y", :closed), ("y", "mid", :closed)], (;), "k3", 2),
            # a closed bypass switch, with no earth on the load side
            ([("src", "reg", :closed), ("reg", "mid", 0.1)], (; earthed=String[]), "k1", 2),
            # a bank of two and of three: one bond is left, and the loop closes once
            ([("reg", "mid", :closed)], (; phases=["1", "2"]), "k1", 3),
            ([("reg", "mid", :closed)], (; phases=["1", "2", "3"]), "k1", 4))
        net = _bond_loop_case(links; options...)
        finding = only(_ideal_loop_findings(net))
        @test finding.severity == BMOPFTools.ERROR
        @test finding.component_id == element
        @test finding.detail["conductor"] == conductor
        @test finding.detail["regulator_bonds"] == ["R1"]
        @test !finding.detail["removable_by_fix_case"]
        @test !_bond_builds(net)
        for solver in (solve_opf, solve_pf)
            @test_throws "E.INT.IDEAL_LOOP" solver(net; optimizer=Ipopt.Optimizer)
        end
        # A bond does not depend on the tap, so a free one changes nothing.
        free = deepcopy(net)
        unit = free["transformer"]["single_phase_autotransformer"]["R1"]
        unit["tap_ratio_min"], unit["tap_ratio_max"] = 0.9, 1.1
        @test length(_ideal_loop_findings(free)) == 1
        @test !_bond_builds(free)
    end
    # Analysis runs on unvalidated input: a map that is not a list of strings, or
    # no map, is another check's finding and must not throw here.
    for map in ([1, "n"], nothing, "1")
        malformed = _bond_loop_case([("reg", "mid", :closed)])
        malformed["transformer"]["single_phase_autotransformer"]["R1"]["terminal_map_from"] = map
        @test BMOPFTools._ac_ideal_loops(malformed) isa AbstractVector
    end
    # The Finding survives JSON.
    finding = only(_ideal_loop_findings(_bond_loop_case([("reg", "mid", :closed)])))
    detail = JSON3.read(JSON3.write(finding.detail))
    @test detail["regulator_bonds"] == ["R1"] && detail["element"] == "switch"
end

@testset "Regulator bond: arrangements without a loop keep every equation" begin
    for (links, options) in (
            # nothing earthed behind the regulator
            ([("reg", "mid", :closed)], (; earthed=String[])),
            ([("reg", "mid", 0.0)], (; earthed=String[])),
            # an open switch beside a line, and an open bypass
            ([("reg", "mid", :open), ("reg", "mid", 0.1)], (;)),
            ([("src", "reg", :open), ("reg", "mid", 0.1)], (;)),
            # a very small impedance is still an impedance
            ([("reg", "mid", 1e-6)], (;)),
            ([("reg", "mid", 1e-6)], (; phases=["1", "2", "3"])))
        net = _bond_loop_case(links; loaded=false, options...)
        @test isempty(_ideal_loop_findings(net))
        for per_unit in (true, false)
            @test _dependent_equalities(net; per_unit) == 0
        end
        # The tie between the neutrals is still in the model.
        ctx = build_opf_model(net; optimizer=Ipopt.Optimizer, per_unit=false)
        @test haskey(ctx.objects,
            BMOPFTools.OpfModelKey(:constraint, :transformer_galvanic_bond_real, ("R1", 1)))
    end
end

@testset "Regulator bond: loops through other bonds, sources and ideal units" begin
    # Two regulators in series with a switch between them. Earthed on the supply
    # side only, both bonds are needed. An earth at the far end closes the loop
    # through both bonds and the switch.
    function series(; far_earth, between=:closed)
        net = _bond_loop_case([("reg", "x", between)]; loaded=false,
                              earthed=far_earth ? ["mid"] : String[])
        net["transformer"]["single_phase_autotransformer"]["R2"] =
            _bond_unit("x", "mid", ["1", "n"])
        return net
    end
    @test isempty(_ideal_loop_findings(series(far_earth=false)))
    @test _dependent_equalities(series(far_earth=false); per_unit=true) == 0
    chain = only(_ideal_loop_findings(series(far_earth=true)))
    @test chain.component_id == "k1"
    @test chain.detail["regulator_bonds"] == ["R1", "R2"]
    @test !_bond_builds(series(far_earth=true))
    # A resistance between them determines the current.
    @test isempty(_ideal_loop_findings(series(far_earth=true, between=0.1)))
    @test _dependent_equalities(series(far_earth=true, between=0.1); per_unit=true) == 0

    # Two regulators side by side whose load sides are tied by a switch: the loop
    # runs through both bonds and needs no earth behind them.
    tied = _bond_loop_case([("reg", "mid", 0.1), ("reg", "x", :closed)];
                           loaded=false, earthed=String[])
    tied["transformer"]["single_phase_autotransformer"]["R2"] =
        _bond_unit("src", "x", ["1", "n"])
    # The phase poles tie through the leakages; only the neutral pole is redundant.
    pair = only(_ideal_loop_findings(tied))
    @test (pair.component_id, pair.detail["conductor"]) == ("k2", 2)
    @test pair.detail["regulator_bonds"] == ["R1", "R2"]
    @test !_bond_builds(tied)

    # A line-to-line unit bonds a phase. Where a source holds that phase on one
    # side, a switch from the other side back to the source closes a loop.
    function line_to_line(map)
        net = _bond_loop_case([("reg", "mid", 0.1)]; phases=["1", "2"], loaded=false)
        net["transformer"]["single_phase_autotransformer"] =
            Dict{String,Any}("R1" => _bond_unit("src", "reg", ["1", "2"]))
        # The neutral of the zone behind the unit, which has no bond of its own.
        net["bus"]["reg"]["perfectly_grounded_terminals"] = ["n"]
        map === nothing || (net["switch"]["back"] = _bond_branch("src", "reg", map; open_switch=false))
        return net
    end
    @test isempty(_ideal_loop_findings(line_to_line(nothing)))
    @test _bond_builds(line_to_line(nothing))
    phase = only(_ideal_loop_findings(line_to_line(["2"])))
    @test (phase.component_id, phase.detail["conductor"]) == ("back", 1)
    @test phase.detail["regulator_bonds"] == ["R1"]
    @test !_bond_builds(line_to_line(["2"]))
    # Sources on both sides hold both ends of the bond.
    held = line_to_line(nothing)
    held["voltage_source"]["v2"] = Dict{String,Any}("bus" => "reg", "terminal_map" => ["1", "2"],
        "v_magnitude" => fill(2400.0, 2), "v_angle" => [0.0, -2pi / 3], "cost" => [1.0, 1.0])
    bond = only(_ideal_loop_findings(held))
    @test (bond.component_type, bond.component_id) == (:transformer, "R1")
    @test bond.detail["conductor"] == 2 && bond.detail["between_references"]
    @test !_bond_builds(held)

    # An ideal regulator bypassed on its phase only: the bond supplies the neutral.
    ideal = _bond_loop_case([("src", "reg", :closed), ("reg", "mid", 0.1)];
                            loaded=false, earthed=String[], tap=1.0)
    ideal["switch"]["k1"]["terminal_map_from"] = ideal["switch"]["k1"]["terminal_map_to"] = ["1"]
    @test isempty(_ideal_loop_findings(ideal))      # its leakage sets the current
    @test _dependent_equalities(ideal; per_unit=true) == 0
    unit = ideal["transformer"]["single_phase_autotransformer"]["R1"]
    for field in ("r_series_from", "r_series_to", "x_series_from")
        unit[field] = 0.0
    end
    winding = only(_ideal_loop_findings(ideal))
    @test (winding.component_id, winding.detail["conductor"]) == ("R1", 1)
    @test winding.detail["remedy"] == "supply_transformer_leakage_impedance"
    @test !_bond_builds(ideal)

    # A transformer neutral with an explicit zero grounding impedance is earthed
    # in the model, so it closes the loop like a perfect ground.
    solid = _bond_loop_case([("reg", "mid", :closed)]; loaded=false, earthed=String[])
    solid["bus"]["lv"] = _bond_bus(["1", "n"]; earthed=true)
    solid["transformer"]["single_phase"] = Dict{String,Any}("T" => merge(
        _bond_branch("mid", "lv", ["1", "n"]), Dict{String,Any}("v_nom_from" => 2400.0,
        "v_nom_to" => 240.0, "s_rating" => 50e3, "r_series_from" => 1.0, "x_series_from" => 2.0)))
    @test isempty(_ideal_loop_findings(solid)) && _bond_builds(solid)
    unit = solid["transformer"]["single_phase"]["T"]
    unit["r_neutral_from"] = unit["x_neutral_from"] = 0.0
    @test only(_ideal_loop_findings(solid)).component_id == "k1"
    @test !_bond_builds(solid)
end

@testset "Regulator bond: switch states per period" begin
    # Each period is built from its own network, so its loops are its own.
    period(state) = _bond_loop_case([("reg", "mid", state), ("reg", "mid", 0.1)])
    r = solve_multiperiod_opf([period(:open), period(:open)]; duration_hours=1.0,
                              optimizer=Ipopt.Optimizer)
    @test r["termination_status"] in SOLVED_STATUSES
    @test_throws "E.INT.IDEAL_LOOP" solve_multiperiod_opf([period(:open), period(:closed)];
        duration_hours=1.0, optimizer=Ipopt.Optimizer)
end

@testset "OpenDSS oracle: the remedies for a loop through a regulator bond" begin
    deck = joinpath(_REG_BOND_DIR, "regulator_switch.dss")
    looped = _bond_loop_case([("reg", "mid", :closed)])
    @test !_bond_builds(looped)
    # Leave out the neutral pole, or give the tie its impedance.
    one_pole = deepcopy(looped)
    one_pole["switch"]["k1"]["terminal_map_from"] = ["1"]
    one_pole["switch"]["k1"]["terminal_map_to"] = ["1"]
    resistive = _bond_loop_case([("reg", "mid", 1e-7)])
    # The import keeps the deck's isolated windings, so it has no bond and no loop.
    imported = _quiet(() -> from_dss(deck))
    @test isempty(_ideal_loop_findings(imported))
    for mult in (0.0, 1.0)
        V_ods = _ods_volts_loadmult(deck, mult)
        OpenDSSDirect.Circuit.SetActiveElement("Transformer.reg")
        I = ComplexF64.(OpenDSSDirect.CktElement.Currents())
        for (label, net) in (("one pole", one_pole), ("resistive", resistive))
            net = deepcopy(net)
            net["load"]["l1"]["p_nom"] .*= mult
            net["load"]["l1"]["q_nom"] .*= mult
            # OpenDSS keeps a small source impedance under model=ideal, whose drop
            # is 4e-6 of the voltage here. Start from the voltage behind it.
            source = net["voltage_source"]["vs"]
            source["v_magnitude"][1] = abs(V_ods["src.1"])
            source["v_angle"][1] = angle(V_ods["src.1"])
            @test isempty(_ideal_loop_findings(net))
            for solver in (solve_opf, solve_pf), per_unit in (true, false)
                r = solver(net; optimizer=Ipopt.Optimizer, per_unit)
                @test r["termination_status"] in SOLVED_STATUSES
                V = Dict("$b.$k" => _reg_bond_v(r, b, t) for b in ("reg", "end")
                         for (k, t) in ((1, "1"), (4, "n")))
                V["src.1"], V["mid.1"] = _reg_bond_v(r, "src", "1"), _reg_bond_v(r, "mid", "1")
                _cmp_volts(V_ods, V; label="$label pu=$per_unit: ")
                winding = r["transformer"]["R1"]
                current(side) = complex(winding[side]["1"]["cr"], winding[side]["1"]["ci"])
                iszero(mult) && continue
                @test current("fr") ≈ I[1] rtol=REG_BOND_CURRENT_RTOL
                @test current("to") ≈ I[3] rtol=REG_BOND_CURRENT_RTOL
            end
        end
    end
end
