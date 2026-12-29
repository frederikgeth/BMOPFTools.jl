# `NetworkSolution` and `equation_residuals`: the engine contract.
#
# What the residual check is compared with:
#   * the closed-form two-bus feeder of solution_residual_tests.jl, where an error of
#     known size has a known residual. No solver is used there;
#   * `profile_solution`, which evaluates the same equations from the result dictionary,
#     on solved cases and on the same solutions with every value changed. The line blocks,
#     transformer equations, stamps and tolerances are shared code, so for them this shows
#     that the arrays are read correctly, not that the equations are right. The evidence for the
#     equations is the comparison of the engine's solutions with OpenDSS;
#   * one known solution repeated in every copy of a tiled network.

using LinearAlgebra: norm
using Random: MersenneTwister

@isdefined(tile) || include("network_tables_tiling.jl")
@isdefined(synthetic_feeder) || include("synthetic_feeder.jl")

const NSB = BMOPFTools

# Worst rows of the two checks are compared by their residual over tolerance. Near
# zero that ratio is rounding noise, so ratios below this count as equal.
const NS_RATIO_NOISE = 1e-3
# The same sums in another order: rounding of terms that cancel by up to 1e6.
const NS_RATIO_RTOL = 1e-6

# The two-bus feeder with a closed switch, an open one and a DC branch, and its
# closed-form solution. The DC branch carries 10 A through 0.1 Ω from 800 V.
function ns_case()
    net = sr_net(; switch=true)
    result = sr_result(net; switch=true)
    net["switch"]["s2"] = Dict{String,Any}("bus_from" => "src", "bus_to" => "load", "open_switch" => true,
        "terminal_map_from" => ["1"], "terminal_map_to" => ["1"])
    result["switch"]["s2"] = Dict{String,Any}("1" => Dict{String,Any}("cr" => 0.0, "ci" => 0.0))
    net["dc_bus"] = Dict{String,Any}(k => Dict{String,Any}("terminal_names" => ["p"]) for k in ("d1", "d2"))
    net["dc_branch"] = Dict{String,Any}("b" => Dict{String,Any}("dc_bus_from" => "d1", "dc_bus_to" => "d2",
        "terminal_map_from" => ["p"], "terminal_map_to" => ["p"], "r" => [0.1]))
    pole(v) = Dict{String,Any}("p" => Dict{String,Any}("v_dc" => v))
    result["dc_bus"] = Dict{String,Any}("d1" => pole(800.0), "d2" => pole(799.0))
    result["dc_branch"] = Dict{String,Any}("b" => Dict{String,Any}("1" => Dict{String,Any}("i_dc" => 10.0)))
    t = NSB.NetworkTables(net)
    return net, result, t, NSB.NetworkSolution(t, result)
end

ns_arrays(s) = [f => (x = getfield(s, f); x isa Vector ? x : x.val)
                for f in fieldnames(typeof(s)) if !(f in (:layout, :document))]
ns_failing(checks) = Set(k for (k, c) in pairs(checks) if NSB.check_status(c) === :failed)
ns_primal(result) = Dict(k => first(NSB._split_family(k, result[k]))
                         for k in NSB._PRIMAL_FAMILIES if !isempty(get(result, k, Dict())))

# The checks of `profile_solution` with the checks of this file that cover them.
const NS_COUNTERPARTS = ("nodal_balance" => (:nodal_balance,),
    "ideal_connections" => (:closed_switches, :ideal_lines, :regulator_bonds),
    "open_switches" => (:open_switches,), "line_currents" => (:line_currents,),
    "transformer_currents" => (:transformer_currents, :winding_currents))

# `profile_solution` has one row for a whole line that it cannot assess, and
# `equation_residuals` one per end and conductor: leave those out with `except`.
function ns_test_agreement(net, t, result; except=())
    checks = NSB.equation_residuals(t, NSB.NetworkSolution(t, result))
    report = profile_solution(net, result)
    for (name, own) in NS_COUNTERPARTS
        name in except && continue
        theirs = report.results[:solution]["equation_residuals"][name]
        total(f) = sum(f(checks[k]) for k in own)
        @test total(c -> length(c.residual)) == theirs["n_rows"]
        @test total(NSB.n_failed) == theirs["n_failed"]
        @test total(NSB.n_unassessed) == theirs["n_unassessed"]
        ratios = sort!(filter!(!isnan, reduce(vcat, [checks[k].residual ./ checks[k].tolerance for k in own])); rev=true)
        worst = [row["tolerance_ratio"] for row in theirs["worst"]]
        @test all(isapprox(a, b; atol=NS_RATIO_NOISE, rtol=NS_RATIO_RTOL) for (a, b) in zip(ratios, worst))
    end
    found(codes...) = count(f -> f.code in codes, report.findings)
    @test NSB.n_failed(checks.load_power) == found("E.SOL.LOAD_RESIDUAL", "E.SOL.LOAD_MODEL_RESIDUAL")
    @test NSB.n_failed(checks.dc_ohm) == found("E.SOL.DC_OHM_RESIDUAL")
    # `profile_solution` leaves out the neutral of a source bus and a transformer
    # neutral with a zero grounding impedance, which are earthed as well.
    @test NSB.n_failed(checks.earthed_voltages) + NSB.n_failed(checks.source_voltages) >=
          found("E.SOL.REFERENCE_VIOLATION")
    return checks
end

@testset "NetworkSolution and equation residuals" begin
    V = sr_root(); I = SR_P / V
    all_checks = (:nodal_balance, :closed_switches, :open_switches, :ideal_lines, :regulator_bonds,
        :line_currents, :transformer_currents, :winding_currents, :load_power, :earthed_voltages,
        :source_voltages, :dc_ohm)

    @testset "arrays of the closed-form point" begin
        _, result, t, s = ns_case()
        # Nodes in order: load 1, load n, mid 1, src 1, src n.
        @test s.v == [V, 0, V, SR_VS, 0]
        @test s.layout.earthed == [false, true, false, false, true]
        @test s.i_earth[[2, 5]] == [-I, I]
        @test s.i_line_from[1] == [I] && s.i_line_to[1] == [-I]
        @test s.i_switch[1] == [I] && s.i_switch[2] == [0]
        @test (s.layout.load.positive, s.layout.load.negative) == ([1], [2])
        # The source map has no neutral, so its coil returns through the bus neutral.
        @test (s.layout.voltage_source.positive, s.layout.voltage_source.negative) == ([4], [5])
        @test ns_primal(NSB.to_result(t, s)) == ns_primal(result)
        @test NSB.to_result(t, s)["termination_status"] == "LOCALLY_SOLVED"

        checks = NSB.equation_residuals(t, s)
        @test keys(checks) == all_checks
        @test NSB.check_status(checks) === :passed
        @test Set(k for (k, c) in pairs(checks) if NSB.check_status(c) === :not_applicable) ==
              Set((:ideal_lines, :regulator_bonds, :transformer_currents, :winding_currents))
    end

    @testset "an error of known size: $name" for (name, change!, check, id, residual, failing) in (
            # 1 A at the from end of the line is missing at the source as well as wrong
            # against the voltages; the balance uses the voltages, so only the line fails.
            ("line current", s -> s.i_line_from.val[1] += 1, :line_currents, "l1", 1.0, (:line_currents,)),
            ("load current", s -> s.i_load.val[1] += 1, :load_power, "ld", V, (:load_power, :nodal_balance)),
            ("switch current", s -> s.i_switch.val[1] += 1, :nodal_balance, nothing, 1.0, (:nodal_balance,)),
            ("open switch", s -> s.i_switch.val[2] += 1, :open_switches, "s2", 1.0,
                (:open_switches, :nodal_balance)),
            ("earth current", s -> s.i_earth[2] += 1, :nodal_balance, nothing, 1.0, (:nodal_balance,)),
            ("voltage across a closed switch", s -> s.v[3] += 1, :closed_switches, "s1", 1.0,
                (:closed_switches, :nodal_balance, :line_currents)),
            ("voltage at the line", s -> s.v[3] += 1, :line_currents, "l1", 1 / SR_R,
                (:closed_switches, :nodal_balance, :line_currents)),
            ("voltage of an earthed neutral", s -> s.v[2] += 1, :earthed_voltages, nothing, 1.0,
                (:earthed_voltages, :load_power)),
            ("source voltage", s -> s.v[4] += 10, :source_voltages, "vs", 10.0,
                (:source_voltages, :nodal_balance, :line_currents)),
            ("DC current", s -> s.i_dc_branch.val[1] += 100, :dc_ohm, "b", 10.0, (:dc_ohm,)))
        _, _, t, s = ns_case()
        change!(s)
        checks = NSB.equation_residuals(t, s)
        @test NSB.check_status(checks) === :failed
        @test ns_failing(checks) == Set(failing)
        row = first(NSB.worst_rows(t, checks[check]))
        @test row.id == id
        @test isapprox(row.residual, residual; rtol=SR_RESIDUAL_RTOL)
    end

    @testset "a missing value is not a pass: $f" for f in (:v, :i_line_from, :i_line_to, :i_switch,
            :i_load, :i_voltage_source, :v_dc, :i_dc_branch)
        _, _, t, s = ns_case()
        for k in eachindex(Dict(ns_arrays(s))[f])
            _, _, t, s = ns_case()
            array = Dict(ns_arrays(s))[f]
            array[k] = NaN
            @test NSB.check_status(NSB.equation_residuals(t, s)) === :indeterminate
            array[k] = Inf
            @test NSB.check_status(NSB.equation_residuals(t, s)) !== :passed
        end
        @test NSB.check_status(NSB.equation_residuals(t, NSB.NetworkSolution(s.layout, t))) === :indeterminate
    end

    @testset "load models" begin
        # 0.95 of the nominal voltage; P = 1000 W and Q = 500 var at nominal.
        u = 0.95
        fields(; kw...) = Dict{String,Any}(string(k) => v for (k, v) in kw)
        for (model, p, q) in (
                (fields(), 1000.0, 500.0),
                (fields(model="constant_impedance"), 1000u^2, 500u^2),
                (fields(model="constant_current"), 1000u, 500u),
                (fields(model="exponential", gamma_p=[1.5], gamma_q=[3.0]), 1000u^1.5, 500u^3),
                (fields(model="zip", alpha_z=[0.2], alpha_i=[0.3], alpha_p=[0.5], beta_z=[1.0]),
                 1000 * (0.2u^2 + 0.3u + 0.5), 500u^2))
            net = sr_net()
            merge!(net["load"]["ld"], fields(p_nom=[1000.0], q_nom=[500.0], v_nom=[230.0]), model)
            t = NSB.NetworkTables(net)
            s = NSB.NetworkSolution(NSB.SolutionLayout(t), t)
            s.v[1:2] .= (230u * cis(0.3), 0)
            s.i_load.val[1] = conj(complex(p, q) / s.v[1])
            check = NSB.equation_residuals(t, s).load_power
            @test NSB.check_status(check) === :passed
            @test check.residual[1] <= RTOL_IDENTITY * hypot(p, q)
            s.i_load.val[1] *= 1.01
            @test NSB.check_status(NSB.equation_residuals(t, s).load_power) === :failed
        end
    end

    @testset "a line without impedance" begin
        # Its current is not a function of the voltages, so its rows stay unassessed.
        net = sr_net()
        net["linecode"]["zero"] = Dict{String,Any}("R_series_1_1" => 0.0, "X_series_1_1" => 0.0)
        net["bus"]["end"] = Dict{String,Any}("terminal_names" => ["1"])
        net["line"]["l2"] = Dict{String,Any}("bus_from" => "load", "bus_to" => "end", "linecode" => "zero",
            "length" => 1.0, "terminal_map_from" => ["1"], "terminal_map_to" => ["1"])
        result = sr_result(net)
        result["bus"]["end"] = Dict{String,Any}("1" => Dict{String,Any}("vr" => V, "vi" => 0.0))
        result["line"]["l2"] = Dict{String,Any}("1" => Dict{String,Any}(
            "cr_fr" => 0.0, "ci_fr" => 0.0, "cr_to" => 0.0, "ci_to" => 0.0))
        t = NSB.NetworkTables(net)
        checks = ns_test_agreement(net, t, result; except=("line_currents",))
        @test NSB.check_status(checks) === :indeterminate
        @test NSB.n_unassessed(checks.line_currents) == 2
        @test NSB.check_status(checks.ideal_lines) === :passed
        result["bus"]["end"]["1"]["vr"] += 1
        @test :ideal_lines in ns_failing(ns_test_agreement(net, t, result; except=("line_currents",)))
    end

    @testset "a line of zero length with short terminal maps is refused" begin
        net = sr_net()
        net["linecode"]["two"] = Dict{String,Any}("R_series_1_1" => 1.0, "R_series_2_2" => 1.0)
        merge!(first(values(net["line"])), Dict{String,Any}("linecode" => "two", "length" => 0.0,
            "terminal_map_from" => ["1"], "terminal_map_to" => ["1"]))
        t = NSB.NetworkTables(net)
        @test_throws ArgumentError NSB.equation_residuals(t, NSB.NetworkSolution(NSB.SolutionLayout(t), t))
    end

    @testset "what the arrays cannot hold is refused" begin
        net, result, t, s = ns_case()
        result["custom_injection"] = Dict{String,Any}("p" => 0.0)
        @test_throws ArgumentError NSB.NetworkSolution(t, result)
        push!(s.i_load.val, 0)
        @test_throws DimensionMismatch NSB.equation_residuals(t, s)
        net["load"]["ld"]["p_nom"] = [1.0, 2.0]
        @test_throws ArgumentError NSB.SolutionLayout(NSB.NetworkTables(net))
    end

    @testset "the contract names every array and column" begin
        page = read(joinpath(pkgdir(BMOPFTools), "docs", "src", "dev", "engine_contract.md"), String)
        named(x) = occursin(Regex("`(layout\\.)?$x(\\[[ij]\\])?`"), page)
        for T in (NSB.NetworkSolution, NSB.SolutionLayout, NSB.NetworkTables)
            # The layout is described as `layout.…`.
            @test filter(!named, setdiff(fieldnames(T), (:layout,))) == []
        end
        for (f, T) in zip(fieldnames(NSB.NetworkTables), fieldtypes(NSB.NetworkTables))
            T <: Union{NSB.ElementTable,NSB.NodeTable,NSB.DCNodeTable} || continue
            @test (f => filter(!named, collect(fieldnames(T)))) == (f => Symbol[])
        end
        @test filter(!named, collect(all_checks)) == []
    end

    if _HAS_JUMP_IPOPT
        @testset "agreement with profile_solution on solved cases" begin
            data = joinpath(pkgdir(BMOPFTools), "test", "data")
            decks = joinpath.(data, "pf_comparison",
                filter(endswith(".dss"), readdir(joinpath(data, "pf_comparison"))))
            n_solved = 0
            for path in decks
                net = from_dss(path)
                # A power flow refuses the PV systems, whose output has a range.
                solve = haskey(net, "ibr") ? solve_opf : solve_pf
                result = solve(net; solver_options=SOLVER_TIGHT)
                result["termination_status"] in SOLVED_STATUSES || continue
                n_solved += 1
                @testset "$(basename(path))" begin
                    t = NSB.NetworkTables(net)
                    @test NSB.check_status(ns_test_agreement(net, t, result)) === :passed
                    s = NSB.NetworkSolution(t, result)
                    @test ns_primal(NSB.to_result(t, s)) == ns_primal(result)
                    # The same solution with every value about 0.1 % wrong.
                    rng = MersenneTwister(1)
                    foreach(((_, x),) -> x .*= 1 .+ 1e-3 .* randn(rng, length(x)), ns_arrays(s))
                    @test NSB.check_status(ns_test_agreement(net, t, NSB.to_result(t, s))) === :failed
                end
            end
            @test n_solved == length(decks)
        end

        @testset "a tiled network with a known solution" begin
            net = parse_bmopf(BMOPFTools.JSON3.write(synthetic_feeder(12)); from_string=true)
            t = NSB.NetworkTables(net)
            result = solve_pf(net; solver_options=SOLVER_TIGHT)
            @test result["termination_status"] in SOLVED_STATUSES
            s = NSB.NetworkSolution(t, result)
            @test NSB.check_status(NSB.equation_residuals(t, s)) === :passed
            joined = tile(t, 5; ties=2)
            tiled = tile_solution(s, t, joined, 5)
            @test NSB.check_status(NSB.equation_residuals(joined, tiled)) === :passed
            # One wrong load current in the fourth copy is found there and nowhere else.
            c = 3 * length(s.i_load.val) + 1
            tiled.i_load.val[c] *= 1.1
            checks = NSB.equation_residuals(joined, tiled)
            @test ns_failing(checks) == Set((:load_power, :nodal_balance))
            row = only(filter(r -> r.residual > r.tolerance, NSB.worst_rows(joined, checks.load_power)))
            @test startswith(row.id, "0000004~")
        end
    end
end
