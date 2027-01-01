# Regulators whose galvanic bond repeats a voltage relation the case already
# states (issue #979): a bond between two earthed terminals, and the parallel
# bonds of a bank. Such a bond made the KKT matrix singular, and Ipopt solved or
# stopped in Restoration_Failed depending on rounding.
#
# A bond that closes a loop with a closed switch, a zero-impedance line or an
# ideal transformer has the same defect (issue #982). There the case holds an
# element it can change, so analysis reports it and the build refuses it, and
# `fix_case` takes the conductor out where it can carry no current.
#
# Requires opendss_oracle_helpers.jl, included by runtests.jl before this file.

using LinearAlgebra: rank, norm, pinv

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

# Only the loop repair, so that nothing else in the network changes.
const _LOOP_REPAIR = FixRecipe(apply_largest_component=false, apply_simplify_network=false,
    apply_remove_zero_loads=false, apply_source_bus_bounds=false)

# Voltages and currents of a repaired case against the same case with 1e-6 ohm in
# the conductor that was taken out. That conductor carries nothing, so only the
# stopping tolerance of the two solves separates them: at most 3e-6 V and 5e-6 A
# over 257 networks with up to 3 regulators, 3 links and 300 kW per phase
# (December 2026). A current that took another path would differ by amperes.
const REG_BOND_REPAIR_ATOL_V = 1e-4
const REG_BOND_REPAIR_ATOL_A = 1e-4

# Half a unit in the last digit of the 172.935 A the deck gives.
const REG_BOND_PRINTED_ATOL_A = 5e-4

# `net` with the given conductors, `(element, id, conductor) => ohm`, as separate
# one-wire lines of that resistance.
function _bond_with_resistance(net, conductors)
    net = deepcopy(net)
    for ((element, id, k), ohm) in conductors
        obj = net[element][id]
        from, to = obj["terminal_map_from"][k], obj["terminal_map_to"][k]
        net["line"]["z_$(id)_$k"] = merge(_bond_z(1, ohm, 0.0), Dict{String,Any}(
            "bus_from" => obj["bus_from"], "bus_to" => obj["bus_to"],
            "terminal_map_from" => [from], "terminal_map_to" => [to]))
        # Later conductors of the element keep their matrix entries only if `k`
        # is the last one, which is where these cases have the neutral.
        @assert k == length(obj["terminal_map_from"])
        obj["terminal_map_from"] = obj["terminal_map_from"][1:k-1]
        obj["terminal_map_to"] = obj["terminal_map_to"][1:k-1]
        filter!(kv -> !endswith(kv.first, "_$k"), obj)
    end
    return net
end

function _bond_quantities(net)
    r = solve_pf(net; optimizer=Ipopt.Optimizer)
    @test r["termination_status"] in SOLVED_STATUSES
    volts = Dict((b, t) => complex(v["vr"], v["vi"]) for (b, bus) in r["bus"]
                 for (t, v) in bus if v isa AbstractDict)
    amps = Dict{Any,ComplexF64}((b, t) => complex(g["cg_r"], g["cg_i"])
                                for (b, bus) in r["ground"] for (t, g) in bus)
    for (id, unit) in r["transformer"], side in ("fr", "to"), (t, c) in unit[side]
        amps[(id, side, t)] = complex(c["cr"], c["ci"])
    end
    return volts, amps
end
_largest_difference(a, b) = maximum(abs(a[k] - b[k]) for k in keys(a))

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
            ([("reg", "x", 0.0), ("x", "mid", :closed)], (;), "k2", 2),
            ([("reg", "x", 0.0), ("x", "y", 0.0), ("y", "mid", :closed)], (;), "k3", 2),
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
        @test finding.detail["removable_by_fix_case"]
        @test finding.detail["remedy"] == "remove_conductor_that_repeats_regulator_bond"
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
    @test phase.detail["removable_by_fix_case"]
    @test !_bond_builds(line_to_line(["2"]))
    # The switch has no other pole, so the repair removes it.
    opened, manifest = fix_case(line_to_line(["2"]); recipe=_LOOP_REPAIR)
    @test isempty(opened["switch"]) && only(manifest.entries).field == "(removed)"
    @test _dependent_equalities(opened; per_unit=true) == 0
    # Sources on both sides hold both ends of the bond.
    held = line_to_line(nothing)
    held["voltage_source"]["v2"] = Dict{String,Any}("bus" => "reg", "terminal_map" => ["1", "2"],
        "v_magnitude" => fill(2400.0, 2), "v_angle" => [0.0, -2pi / 3], "cost" => [1.0, 1.0])
    bond = only(_ideal_loop_findings(held))
    @test (bond.component_type, bond.component_id) == (:transformer, "R1")
    @test bond.detail["conductor"] == 2 && bond.detail["between_references"]
    @test !bond.detail["removable_by_fix_case"]
    @test bond.detail["remedy"] == "keep_one_voltage_reference_or_supply_impedance"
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

@testset "Regulator bond: fix_case removes a conductor that repeats the bond" begin
    # Phase impedance with a zero neutral row.
    function neutral_free(; kw...)
        net = _bond_loop_case([("reg", "mid", 0.0)]; kw...)
        net["line"]["k1"]["R_series_1_1"] = 0.05
        net["line"]["k1"]["X_series_1_1"] = 0.04
        return net
    end
    # A second regulator behind the first, and one beside it.
    function chained()
        net = _bond_loop_case([("reg", "x", :closed), ("y", "mid", 0.1)])
        net["transformer"]["single_phase_autotransformer"]["R2"] = _bond_unit("x", "y", ["1", "n"])
        push!(net["bus"]["y"]["perfectly_grounded_terminals"], "n")
        return net
    end
    function beside()
        net = _bond_loop_case([("reg", "mid", 0.1), ("reg", "x", :closed)]; earthed=String[])
        net["transformer"]["single_phase_autotransformer"]["R2"] = _bond_unit("src", "x", ["1", "n"])
        return net
    end
    unequal(net) = (net["load"]["l2"]["p_nom"] = [150e3]; net)   # a return current to place
    for (net, element, id, conductor, regulators) in (
            (_bond_loop_case([("reg", "mid", :closed)]), "switch", "k1", 2, ["R1"]),
            (_bond_loop_case([("reg", "mid", :closed)]; loaded=false), "switch", "k1", 2, ["R1"]),
            (_bond_loop_case([("reg", "mid", :closed)]; type="A", tap=0.95), "switch", "k1", 2, ["R1"]),
            (_bond_loop_case([("reg", "mid", 0.0)]), "line", "k1", 2, ["R1"]),
            (neutral_free(), "line", "k1", 2, ["R1"]),
            # pass-through buses with nothing on them
            (_bond_loop_case([("reg", "x", 0.0), ("x", "y", 0.0), ("y", "mid", :closed)]),
                "switch", "k3", 2, ["R1"]),
            # a closed bypass, no earth behind the regulator
            (_bond_loop_case([("src", "reg", :closed), ("reg", "mid", 0.1)]; earthed=String[]),
                "switch", "k1", 2, ["R1"]),
            (unequal(_bond_loop_case([("reg", "mid", :closed)]; phases=["1", "2"])),
                "switch", "k1", 3, ["R1"]),
            (unequal(_bond_loop_case([("reg", "mid", :closed)]; phases=["1", "2", "3"])),
                "switch", "k1", 4, ["R1"]),
            # the loop closes through a second bond
            (chained(), "switch", "k1", 2, ["R1", "R2"]),
            (beside(), "switch", "k2", 2, ["R1", "R2"]))
        reported = only(_ideal_loop_findings(net))
        @test (reported.component_id, reported.detail["conductor"]) == (id, conductor)
        @test reported.detail["removable_by_fix_case"]
        before = deepcopy(net)
        repaired, manifest = fix_case(net; recipe=_LOOP_REPAIR)
        @test net == before
        entry = only(manifest.entries)
        @test (entry.component_type, entry.component_id) == (Symbol(element), id)
        @test entry.rule == "E.INT.IDEAL_LOOP"
        @test occursin("conductor $conductor ", entry.note)
        @test all(r -> occursin("'$r'", entry.note), regulators)
        @test length(repaired[element][id]["terminal_map_from"]) == conductor - 1
        # The repair is what the Finding promised, and it is complete.
        @test isempty(_ideal_loop_findings(repaired))
        @test _bond_builds(repaired)
        again, second = fix_case(repaired; recipe=_LOOP_REPAIR)
        @test isempty(second.entries) && again == repaired
        unloaded = delete!(deepcopy(repaired), "load")
        for per_unit in (true, false)
            @test _dependent_equalities(unloaded; per_unit) == 0
        end
        V, I = _bond_quantities(repaired)
        V_ref, I_ref = _bond_quantities(
            _bond_with_resistance(net, [(element, id, conductor) => 1e-6]))
        @test _largest_difference(V, V_ref) < REG_BOND_REPAIR_ATOL_V
        @test _largest_difference(I, I_ref) < REG_BOND_REPAIR_ATOL_A
    end
    # The default recipe repairs too, and the manifest survives JSON.
    repaired, manifest = fix_case(_bond_loop_case([("reg", "mid", :closed)]))
    @test _bond_builds(repaired)
    rows = JSON3.read(JSON3.write(manifest_to_dict(manifest)))
    @test any(e -> e["rule"] == "E.INT.IDEAL_LOOP" && e["component_id"] == "k1", rows["entries"])
    # Turned off, the pass changes nothing.
    off = FixRecipe(; (f => getfield(_LOOP_REPAIR, f) for f in fieldnames(FixRecipe)
                       if f != :apply_remove_earthed_ideal_conductors)...,
                    apply_remove_earthed_ideal_conductors=false)
    @test !_bond_builds(first(fix_case(_bond_loop_case([("reg", "mid", :closed)]); recipe=off)))
end

@testset "Regulator bond: fix_case leaves a loop whose division matters" begin
    links = [("reg", "x", :closed), ("x", "mid", :closed)]
    loaded = _bond_loop_case(links)
    loaded["load"]["mid_load"] = Dict{String,Any}("bus" => "x", "terminal_map" => ["1", "n"],
        "configuration" => "SINGLE_PHASE", "p_nom" => [50e3], "q_nom" => [10e3])
    # The load between the poles returns to the two earths in the ratio of the
    # poles' impedances, so the choice of pole decides an earth current. The return
    # current is 50 kW + 10 kvar at the regulated 2520 V, less a small drop: 20 A.
    earth(a, b) = _bond_quantities(_bond_with_resistance(loaded,
        [("switch", "k1", 2) => a, ("switch", "k2", 2) => b]))[2][("mid", "n")]
    @test abs(earth(1e-5, 1e-3) - earth(1e-3, 1e-5)) > 15
    # A shunt on the neutral, and a voltage that its current induces in the phase.
    shunted = _bond_loop_case([("reg", "mid", 0.0)])
    shunted["line"]["k1"]["B_from_2_2"] = 1e-4
    coupled = _bond_loop_case([("reg", "mid", 0.0)])
    merge!(coupled["line"]["k1"], Dict{String,Any}("R_series_1_1" => 0.05,
        "R_series_1_2" => 0.01, "R_series_2_1" => 0.0))
    # A second regulator on the pass-through bus: its coil returns there.
    winding = _bond_loop_case(links)
    winding["bus"]["w"] = _bond_bus(["1", "n"])
    winding["transformer"]["single_phase_autotransformer"]["R2"] =
        _bond_unit("x", "w", ["1", "n"])
    for net in (loaded, shunted, coupled, winding)
        finding = only(_ideal_loop_findings(net))
        @test finding.detail["regulator_bonds"] == ["R1"]
        @test !finding.detail["removable_by_fix_case"]
        @test finding.detail["remedy"] == "remove_redundant_ideal_conductor_or_supply_impedance"
        repaired, manifest = fix_case(net; recipe=_LOOP_REPAIR)
        @test isempty(manifest.entries) && !_bond_builds(repaired)
        @test repaired["switch"] == net["switch"] && repaired["line"] == net["line"]
    end
    # Two switches in parallel: the neutral poles both repeat the bond and go, the
    # phase poles are a loop of their own and stay reported.
    double = _bond_loop_case([("reg", "mid", :closed), ("reg", "mid", :closed)])
    marked = Set((f.component_id, f.detail["conductor"]) for f in _ideal_loop_findings(double)
                 if f.detail["removable_by_fix_case"])
    @test marked == Set([("k1", 2), ("k2", 2)])
    repaired, _ = fix_case(double; recipe=_LOOP_REPAIR)
    left = only(_ideal_loop_findings(repaired))
    @test (left.component_id, left.detail["conductor"]) == ("k2", 1)
    @test isempty(left.detail["regulator_bonds"]) && !left.detail["removable_by_fix_case"]
end

@testset "Regulator bond: the repair records the limits it drops" begin
    limit_case(kind) = _bond_loop_case([("reg", "mid", kind)])
    switch = limit_case(:closed)
    switch["switch"]["k1"]["i_max"] = [400.0, 1.0]
    switch["switch"]["k1"]["s_max"] = [2e6, 500.0]
    own = limit_case(0.0)
    own["line"]["k1"]["i_max"] = [400.0, 1.0]
    # From a linecode, whose matrices the line uses, and beside its own matrices.
    coded = limit_case(0.0)
    foreach(k -> delete!(coded["line"]["k1"], k),
            filter(k -> occursin("_series_", k), collect(keys(coded["line"]["k1"]))))
    coded["linecode"] = Dict{String,Any}("lc" =>
        merge(_bond_z(2, 0.0, 0.0), Dict{String,Any}("i_max" => [400.0, 1.0])))
    merge!(coded["line"]["k1"], Dict{String,Any}("linecode" => "lc", "length" => 1.0))
    beside = limit_case(0.0)
    beside["linecode"] = deepcopy(coded["linecode"])
    beside["line"]["k1"]["linecode"] = "lc"
    for (net, element) in ((switch, "switch"), (own, "line"), (coded, "line"), (beside, "line"))
        repaired, manifest = fix_case(net; recipe=_LOOP_REPAIR)
        entry = only(manifest.entries)
        @test occursin("limit i_max = 1.0 A of conductor 2 is dropped", entry.note)
        @test entry.old_value["i_max"] == [400.0, 1.0]
        @test entry.new_value["i_max"] == [400.0]
        kept = repaired[element]["k1"]
        limits = haskey(kept, "i_max") ? kept : repaired["linecode"][kept["linecode"]]
        @test limits["i_max"] == [400.0]
        @test haskey(entry.old_value, "s_max") == (element == "switch")
        # The phase limit still holds, and the 1 A limit no longer stops the case.
        @test solve_opf(repaired; optimizer=Ipopt.Optimizer)["termination_status"] in SOLVED_STATUSES
    end
    # The first conductor goes: the inherited limits follow the ones that stay.
    turned = deepcopy(beside)
    for side in ("terminal_map_from", "terminal_map_to")
        turned["line"]["k1"][side] = ["n", "1"]
    end
    turned["linecode"]["lc"]["i_max"] = [1.0, 400.0]
    @test first(fix_case(turned; recipe=_LOOP_REPAIR))["line"]["k1"]["i_max"] == [400.0]
    # Two earthed ends: the same record. No finite limit: none.
    earthed = limit_case(:closed)
    push!(earthed["bus"]["reg"]["perfectly_grounded_terminals"], "n")
    earthed["switch"]["k1"]["i_max"] = [400.0, 1.0]
    entry = only(last(fix_case(earthed; recipe=_LOOP_REPAIR)).entries)
    @test occursin("limit i_max = 1.0 A of conductor 2", entry.note)
    @test !occursin("switch states", entry.note)
    unlimited = limit_case(:closed)
    unlimited["switch"]["k1"]["i_max"] = [400.0, Inf]
    entry = only(last(fix_case(unlimited; recipe=_LOOP_REPAIR)).entries)
    @test !haskey(entry.old_value, "i_max") && !occursin("limit", entry.note)
end

# ── Switch states after the repair (issue #991) ──────────────────────────────

# The neutral network of a `_bond_loop_case`, solved as a linear circuit that does not
# use the package. Every ideal conductor has the resistance `ohm(key)`, a bond is an
# exact tie, and `injected` maps buses to the return current of what is connected
# there. Returns the number of undetermined unknowns and a Dict with the voltages and
# the currents of bonds, earths and resistive lines.
function _neutral_circuit(net, injected, ohm)
    buses = sort!(collect(keys(net["bus"])))
    at = Dict(b => k for (k, b) in enumerate(buses))
    n = length(buses)
    G = zeros(n, n)
    resistive = Pair{String,Tuple{Int,Int,Float64}}[]
    for kind in ("line", "switch"), (id, e) in net[kind]
        get(e, "open_switch", false) && continue
        k = findfirst(==("n"), e["terminal_map_from"])
        k === nothing && continue
        r = kind == "line" ? e["R_series_$(k)_$k"] : 0.0
        a, b = at[e["bus_from"]], at[e["bus_to"]]
        iszero(r) ? (r = ohm((kind, id))) : push!(resistive, id => (a, b, r))
        G[a, a] += 1 / r; G[b, b] += 1 / r; G[a, b] -= 1 / r; G[b, a] -= 1 / r
    end
    ties = [(id, [at[u["bus_from"]] => 1.0, at[u["bus_to"]] => -1.0])
            for (id, u) in net["transformer"]["single_phase_autotransformer"]]
    append!(ties, [("earth $b", [at[b] => 1.0]) for b in buses
                   if "n" in net["bus"][b]["perfectly_grounded_terminals"]])
    A = [G zeros(n, length(ties)); zeros(length(ties), n + length(ties))]
    for (j, (_, terms)) in enumerate(ties), (k, a) in terms
        A[k, n+j] = A[n+j, k] = a
    end
    rhs = [[get(injected, b, 0.0) for b in buses]; zeros(length(ties))]
    values = pinv(A) * rhs
    out = Dict{String,Float64}("V $b" => values[k] for (b, k) in at)
    foreach(((j, (id, _)),) -> out["I $id"] = values[n+j], enumerate(ties))
    foreach(((id, (a, b, r)),) -> out["I $id"] = (values[a] - values[b]) / r, resistive)
    return size(A, 1) - rank(A), out
end

# Resistances of the ideal conductors, between 1e-5 and 1e-4 ohm, and the return
# currents. A voltage then differs from the ideal one by at most the sum of the
# currents, 370 A, times a few 1e-4 ohm, and a resistive current by that over 0.2 ohm.
# A current that took another path would differ by tens of amperes.
const NEUTRAL_CIRCUIT_ATOL = 1.0
_neutral_ohm(key) = 1e-5 * (1 + 9 * (hash(key, UInt(991)) % 1000) / 1000)

# How `repaired` differs from `net` in any state of the switches of `net`:
# `:singular`, `:values` or nothing. Both are judged on the circuit above, so this is
# also defined where the package refuses the unrepaired case.
function _switch_state_difference(net, repaired, injected)
    ids = sort!(collect(keys(net["switch"])))
    found = Set{Symbol}()
    for states in Iterators.product(fill((true, false), length(ids))...)
        circuits = map((net, repaired)) do case
            case = deepcopy(case)
            for (id, state) in zip(ids, states)
                haskey(case["switch"], id) && (case["switch"][id]["open_switch"] = state)
            end
            _neutral_circuit(case, injected, _neutral_ohm)
        end
        (free, x), (free_repaired, y) = circuits
        free == free_repaired || (push!(found, :singular); continue)
        free == 0 || continue           # a part without any reference in both
        _largest_difference(x, y) < NEUTRAL_CIRCUIT_ATOL || push!(found, :values)
    end
    return found
end

# `net` without the conductors that the Findings call redundant in the present switch
# states, whether or not `fix_case` takes them out: the repair before issue #991.
function _leave_out_all_redundant(net)
    net = deepcopy(net)
    for c in BMOPFTools._ac_redundant_ideal_conductors(net), side in ("terminal_map_from", "terminal_map_to")
        element = net[c.element][c.id]
        element[side] = [k == c.conductor ? "gone" : t for (k, t) in enumerate(element[side])]
    end
    return net
end

@testset "Regulator bond: a repair holds in every switch state (enumeration)" begin
    pairs = [("reg", "x"), ("x", "mid"), ("reg", "mid"), ("x", "y"), ("src", "reg")]
    kinds = (:closed, :open, 0.0, 0.2)
    counts = Dict(:repaired => 0, :refused => 0, :refused_and_wrong => 0)
    bad = Any[]
    for i in 1:5, j in i:5, k in j:5, kind in Iterators.product(kinds, kinds, kinds)
        # Two equal links give the same network in either order.
        (i == j && string(kind[1]) > string(kind[2])) || (j == k && string(kind[2]) > string(kind[3])) && continue
        links = [(pairs[l]..., t) for (l, t) in zip((i, j, k), kind)]
        for earthed in (["mid"], String[]), loaded in ("none", "x", "y")
            any(l -> loaded in l, links) || loaded == "none" || continue
            net = _bond_loop_case(links; earthed, loaded=false)
            injected = Dict("src" => 70.0, "reg" => 110.0, "end" => 130.0)
            if loaded != "none"
                injected[loaded] = 60.0
                net["load"] = Dict{String,Any}("l" => Dict{String,Any}("bus" => loaded,
                    "terminal_map" => ["1", "n"], "configuration" => "SINGLE_PHASE",
                    "p_nom" => [50e3], "q_nom" => [10e3]))
            end
            redundant = [c for c in BMOPFTools._ac_redundant_ideal_conductors(net) if !isempty(c.bonds)]
            isempty(redundant) && continue
            repaired, _ = fix_case(net; recipe=_LOOP_REPAIR)
            if any(c -> isempty(c.switches), redundant)
                counts[:repaired] += 1
                isempty(_switch_state_difference(net, repaired, injected)) || push!(bad, (links, earthed, loaded))
            end
            if any(c -> !isempty(c.switches), redundant)
                counts[:refused] += 1
                isempty(_switch_state_difference(net, _leave_out_all_redundant(net), injected)) ||
                    (counts[:refused_and_wrong] += 1)
            end
        end
    end
    @test isempty(bad)
    @test counts[:repaired] > 100
    # The refusal is not idle: the same removal changes another state in each of them.
    # (With more links a few refusals are only cautious: about 3 % of random networks
    # with three to six links, January 2027.)
    @test counts[:refused] >= 10
    @test counts[:refused_and_wrong] == counts[:refused]
end

@testset "Regulator bond: fix_case leaves a conductor that a switch state decides" begin
    set_state(net, id, open) = (net = deepcopy(net); net["switch"][id]["open_switch"] = open; net)
    unloaded(net) = delete!(deepcopy(net), "load")
    # Opening: k1 holds x's neutral once the pole of k2 is gone.
    opening = _bond_loop_case([("reg", "x", :closed), ("x", "mid", :closed), ("reg", "mid", 0.2)])
    # Closing: k3 connects a load between the poles of k1 and k2. k1 and k2 are
    # a zero-impedance line and a switch, so that only k3 decides.
    closing = _bond_loop_case([("reg", "x", 0.0), ("x", "mid", :closed), ("x", "y", :open)])
    closing["load"]["y"] = Dict{String,Any}("bus" => "y", "terminal_map" => ["1", "n"],
        "configuration" => "SINGLE_PHASE", "p_nom" => [50e3], "q_nom" => [10e3])
    for (net, deciding) in ((opening, "k1"), (closing, "k3"))
        finding = only(_ideal_loop_findings(net))
        @test finding.component_id == "k2"
        @test !finding.detail["removable_by_fix_case"]
        @test finding.detail["deciding_switches"] == [deciding]
        @test JSON3.read(JSON3.write(finding.detail))["deciding_switches"] == [deciding]
        @test finding.detail["remedy"] == "remove_redundant_ideal_conductor_or_supply_impedance"
        repaired, manifest = fix_case(net; recipe=_LOOP_REPAIR)
        @test isempty(manifest.entries) && repaired["switch"] == net["switch"]
        @test !_bond_builds(repaired)
    end
    # What the repair would have led to. Without the pole, opening k1 leaves x.n on
    # nothing: two dependent equations (both parts of KCL there), none with the pole.
    function without(net)
        net = deepcopy(net)
        net["switch"]["k2"]["terminal_map_from"] = net["switch"]["k2"]["terminal_map_to"] = ["1"]
        return net
    end
    for per_unit in (true, false)
        @test _dependent_equalities(unloaded(set_state(without(opening), "k1", true)); per_unit) == 2
        @test _dependent_equalities(unloaded(set_state(opening, "k1", true)); per_unit) == 0
    end
    # Closing k3 is refused with the pole, and builds without it and without a Finding.
    @test !_bond_builds(set_state(closing, "k3", false))
    @test _bond_builds(set_state(without(closing), "k3", false))
    @test isempty(_ideal_loop_findings(set_state(without(closing), "k3", false)))

    # Switches that do not count: the conductor's own, one in parallel with a
    # zero-impedance line, one behind the loop, and one on a part with its own tie.
    for links in ([("reg", "mid", :closed)],
                  [("reg", "x", 0.0), ("x", "mid", :closed)],
                  [("reg", "x", 0.0), ("reg", "x", :open), ("x", "mid", :closed)],
                  [("reg", "mid", :closed), ("mid", "x", :open), ("reg", "x", :open)])
        net = _bond_loop_case(links)
        finding = only(_ideal_loop_findings(net))
        @test finding.detail["removable_by_fix_case"]
        @test isempty(finding.detail["deciding_switches"])
        repaired, manifest = fix_case(net; recipe=_LOOP_REPAIR)
        @test occursin("in any switch state", only(manifest.entries).note)
        @test _bond_builds(repaired)
    end
    # Two earthed ends repeat the earth in every state.
    earthed = _bond_loop_case([("reg", "mid", :closed), ("mid", "x", :open)]; earthed=["reg", "mid"])
    @test only(_ideal_loop_findings(earthed)).detail["removable_by_fix_case"]
end

@testset "Regulator bond: the documented remedy values" begin
    documented = explain_finding("E.INT.IDEAL_LOOP")["meaning"]
    remedies(net) = Set(f.detail["remedy"] for f in _ideal_loop_findings(net))
    earthed = _bond_loop_case([("reg", "mid", :closed)]; earthed=["reg", "mid"])
    @test remedies(earthed) == Set(["remove_earthed_ideal_conductor"])
    double = _bond_loop_case([("reg", "mid", :closed), ("reg", "mid", :closed)])
    @test remedies(double) == Set(["remove_conductor_that_repeats_regulator_bond",
                                   "remove_redundant_ideal_conductor_or_supply_impedance"])
    # The other two are asserted with the ideal unit and the two sources above.
    for remedy in (remedies(earthed)..., remedies(double)...,
                   "supply_transformer_leakage_impedance",
                   "keep_one_voltage_reference_or_supply_impedance")
        @test occursin("`$remedy`", documented)
    end
end

@testset "Regulator bond: merging the buses resolves a loop through a switch" begin
    looped = _bond_loop_case([("reg", "mid", :closed)])
    V_ref, _ = _bond_quantities(_bond_with_resistance(looped, [("switch", "k1", 2) => 1e-6]))
    for simplify in (collapse_closed_switches, simplify_network)
        merged = _quiet(() -> simplify(looped))
        @test isempty(merged["switch"]) && isempty(_ideal_loop_findings(merged))
        V, I = _bond_quantities(merged)
        # Merged, the bond joins two earths and the return closes at one bus.
        @test all(abs(I[(b, "n")]) < REG_BOND_REPAIR_ATOL_A for b in ("src", "reg"))
        @test Set(keys(V)) == setdiff(keys(V_ref), [("mid", "1"), ("mid", "n")])
        @test _largest_difference(V, V_ref) < REG_BOND_REPAIR_ATOL_V
        unloaded = delete!(deepcopy(merged), "load")
        for per_unit in (true, false)
            @test _dependent_equalities(unloaded; per_unit) == 0
        end
    end
    # It has nothing to merge for a line, and does not merge across a regulator.
    for links in ([("reg", "mid", 0.0)], [("src", "reg", :closed), ("reg", "mid", 0.1)])
        merged = _quiet(() -> simplify_network(_bond_loop_case(links)))
        @test only(_ideal_loop_findings(merged)).detail["removable_by_fix_case"]
    end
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

@testset "Regulator bond: a repair holds in every period (issue #991)" begin
    solve(nets) = solve_multiperiod_opf(nets; duration_hours=1.0, optimizer=Ipopt.Optimizer)
    # A profile multiplies the static state, so a switch that changes is statically open.
    function with_profile(net, id, states)
        net = deepcopy(net)
        net["switch"][id]["open_switch"] = true
        net["switch"][id]["time_series"] = Dict{String,Any}("open_switch" => "states")
        net["time_series"] = Dict{String,Any}("states" => Dict{String,Any}("values" => states))
        return net
    end
    repair(net) = first(fix_case(net; recipe=_LOOP_REPAIR))
    # The repaired conductor's own switch opens in one period.
    opened(net, id) = (net = deepcopy(net); net["switch"][id]["open_switch"] = true; net)
    own = _bond_loop_case([("reg", "mid", :closed), ("reg", "mid", 0.1)])
    @test_throws "E.INT.IDEAL_LOOP" solve([own, opened(own, "k1")])
    repaired = repair(own)
    @test repaired["switch"]["k1"]["terminal_map_from"] == ["1"]
    r = solve(with_profile(repaired, "k1", [false, true]))
    @test r["termination_status"] in SOLVED_STATUSES
    # With the switch open there is no loop, so the unrepaired case is the reference.
    alone = solve_opf(opened(own, "k1"); optimizer=Ipopt.Optimizer)
    for (b, bus) in alone["bus"], t in ("1", "n")
        @test _reg_bond_v(r["periods"][2], b, t) ≈ _reg_bond_v(alone, b, t) atol=REG_BOND_REPAIR_ATOL_V
    end
    # Another switch opens: the conductor stays, in both forms of the input.
    opening = _bond_loop_case([("reg", "x", :closed), ("x", "mid", :closed), ("reg", "mid", 0.2)])
    @test_throws "E.INT.IDEAL_LOOP" solve(with_profile(repair(opening), "k1", [false, true]))
    @test_throws "E.INT.IDEAL_LOOP" solve([repair(opening), repair(opened(opening, "k1"))])
    # A switch that is statically open closes in the second period, and connects a load.
    closing = _bond_loop_case([("reg", "x", 0.0), ("x", "mid", :closed), ("x", "y", :open)])
    closing["load"]["y"] = Dict{String,Any}("bus" => "y", "terminal_map" => ["1", "n"],
        "configuration" => "SINGLE_PHASE", "p_nom" => [50e3], "q_nom" => [10e3])
    @test_throws "E.INT.IDEAL_LOOP" solve(repair(with_profile(closing, "k3", [true, false])))
    # A hand-made repair that leaves the load at x without a return is refused, in the
    # period where it does.
    loaded = deepcopy(opening)
    loaded["load"]["x"] = Dict{String,Any}("bus" => "x", "terminal_map" => ["1", "n"],
        "configuration" => "SINGLE_PHASE", "p_nom" => [50e3], "q_nom" => [10e3])
    loaded["switch"]["k2"]["terminal_map_from"] = loaded["switch"]["k2"]["terminal_map_to"] = ["1"]
    @test solve_pf(loaded; optimizer=Ipopt.Optimizer)["termination_status"] in SOLVED_STATUSES
    switched = with_profile(loaded, "k1", [false, true])
    @test_throws "period 2: the current of 1 load(s)" solve(switched)
    late = get_snapshot(switched, 2)
    @test any(f -> f.code == "E.PROV.FLOATING_NEUTRAL", analyze(late).findings)
    for solver in (solve_pf, solve_opf, solve_feasibility_opf), per_unit in (true, false)
        @test_throws "load 'x' (x.1–n)" solver(late; optimizer=Ipopt.Optimizer, per_unit)
    end
end

@testset "OpenDSS oracle: the remedies for a loop through a regulator bond" begin
    deck = joinpath(_REG_BOND_DIR, "regulator_switch.dss")
    looped = _bond_loop_case([("reg", "mid", :closed)])
    @test !_bond_builds(looped)
    # Leave out the neutral pole, or give the tie its impedance.
    one_pole = deepcopy(looped)
    one_pole["switch"]["k1"]["terminal_map_from"] = ["1"]
    one_pole["switch"]["k1"]["terminal_map_to"] = ["1"]
    # `fix_case` applies the first remedy.
    @test first(fix_case(looped; recipe=_LOOP_REPAIR))["switch"] == one_pole["switch"]
    resistive = _bond_loop_case([("reg", "mid", 1e-7)])
    # The import keeps the deck's isolated windings, so it has no bond and no loop.
    imported = _quiet(() -> from_dss(deck))
    @test isempty(_ideal_loop_findings(imported))
    for mult in (0.0, 1.0)
        V_ods = _ods_volts_loadmult(deck, mult)
        OpenDSSDirect.Circuit.SetActiveElement("Transformer.reg")
        I = ComplexF64.(OpenDSSDirect.CktElement.Currents())
        OpenDSSDirect.Circuit.SetActiveElement("Line.sw")
        I_sw = ComplexF64.(OpenDSSDirect.CktElement.Currents())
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
                # Without the pole the return passes through both earths and the bond.
                # The deck's isolated winding returns it through the switch instead.
                label == "one pole" || continue
                @test abs(I_sw[2]) ≈ 172.935 atol=REG_BOND_PRINTED_ATOL_A
                for b in ("src", "mid")
                    g = r["ground"][b]["n"]
                    @test hypot(g["cg_r"], g["cg_i"]) ≈ abs(I_sw[2]) rtol=REG_BOND_CURRENT_RTOL
                end
            end
        end
    end
end
