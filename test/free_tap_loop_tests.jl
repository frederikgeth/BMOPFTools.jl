# Ideal windings with a free tap in a loop with other ideal elements (issue #988).
# A closed bypass holds an ideal regulator at ratio one, where its voltage row repeats
# the bypass. Nothing reported the singular model.
#
# The expected ratios follow from the loop by hand: the product of the ratios around
# it is one. Ranks are those of the built Jacobian, which does not use the detector.
# Requires regulator_bond_tests.jl, included by runtests.jl before this file.

using LinearAlgebra: rank, norm

# Rounding of a reported ratio, which is the solution of a system of a few rows with
# coefficients of order one, with the relative margin 1e-9 of the detector.
const FREE_TAP_RATIO_RTOL = 1e-8

# An ideal regulator: the default impedances of `_bond_unit` set to zero.
_ideal_unit(from, to, map=["1", "n"]; kw...) = _bond_unit(from, to, map; z=0.0, tap_ratio=1.0, kw...)
_free(lo, hi) = (tap_ratio_min=lo, tap_ratio_max=hi)

# src --0.3 ohm--> a =units= b --0.3 ohm--> end. `units` are regulators by id and
# `bypass` the phases of a closed switch a–b. The neutral of b is earthed, so that no
# conductor floats, and each test names the phases its units supply for the same reason.
function _free_tap_case(units; bypass=["1"], phases=["1"], buses=("a", "b"))
    wires = [phases; "n"]; n = length(wires)
    net = Dict{String,Any}(
        "bus" => Dict{String,Any}(b => _bond_bus(wires; earthed=b == "b") for b in (buses..., "end")),
        "voltage_source" => Dict{String,Any}("vs" => Dict{String,Any}("bus" => "src",
            "terminal_map" => ["1", "2", "3"], "v_magnitude" => fill(2400.0, 3),
            "v_angle" => [0.0, -2pi / 3, 2pi / 3], "cost" => [1.0, 1.0, 1.0])),
        "line" => Dict{String,Any}(
            "in" => merge(_bond_branch("src", "a", wires), _bond_z(n, 0.3, 0.1)),
            "out" => merge(_bond_branch("b", "end", wires), _bond_z(n, 0.3, 0.1))),
        "switch" => Dict{String,Any}(),
        "transformer" => Dict{String,Any}(
            "single_phase_autotransformer" => Dict{String,Any}(units...)))
    net["bus"]["src"] = _bond_bus(["1", "2", "3", "n"]; earthed=true)
    isempty(bypass) ||
        (net["switch"]["bypass"] = _bond_branch("a", "b", bypass; open_switch=false))
    return net
end

# Equality rows minus rank of the Jacobian, over the variables that are not fixed. The
# taps are put at `ratios` and the other variables at a generic point, except that all
# voltages have one phase angle. The coils of one loop have that in any solution, since
# the ratios are real, and two tap columns cover both dependent rows elsewhere.
function _free_tap_deficiency(net, ratios; per_unit)
    ctx = build_opf_model(net; optimizer=Ipopt.Optimizer, per_unit)
    enforce_kcl!(ctx)
    variables = JuMP.all_variables(ctx.model)
    point = Dict(v => 0.3 + sin(k) for (k, v) in enumerate(variables))
    for (key, v) in ctx.vars[:vi]
        point[v] = 0.5 * point[ctx.vars[:vr][key]]
    end
    for (id, ratio) in ratios
        point[ctx.vars[:tap][id]] = ratio
    end
    free = filter(!JuMP.is_fixed, variables)
    column = Dict(v => k for (k, v) in enumerate(free))
    rows = [JuMP.constraint_object(c).func for F in (JuMP.AffExpr, JuMP.QuadExpr)
            for c in JuMP.all_constraints(ctx.model, F, JuMP.MOI.EqualTo{Float64})]
    J = zeros(length(rows), length(free))
    add!(i, v, a) = haskey(column, v) && (J[i, column[v]] += a)
    for (i, f) in enumerate(rows)
        affine = f isa JuMP.QuadExpr ? f.aff : f
        foreach(((v, a),) -> add!(i, v, a), affine.terms)
        f isa JuMP.QuadExpr || continue
        for (pair, a) in f.terms
            add!(i, pair.a, a * point[pair.b]); add!(i, pair.b, a * point[pair.a])
        end
    end
    for lines in (eachcol(J), eachrow(J)), line in lines
        iszero(norm(line)) || (line ./= norm(line))
    end
    return length(rows) - rank(J)
end

# The refusal in both places, with the windings and ratios the Finding reports.
function _free_tap_loop(net)
    finding = only(_ideal_loop_findings(net))
    @test finding.severity == BMOPFTools.ERROR && finding.component_type == :transformer
    @test finding.detail["remedy"] == "supply_transformer_leakage_impedance"
    @test !finding.detail["removable_by_fix_case"]
    @test !_bond_builds(net)
    return finding.component_id,
        Dict((t["id"], t["winding"]) => t["dependent_ratio"] for t in finding.detail["free_taps"])
end
# Accepted in both places.
_free_tap_accepted(net) = isempty(_ideal_loop_findings(net)) && _bond_builds(net)

@testset "Free tap: an ideal regulator with a closed bypass" begin
    # Ratio one is inside the range, or on a limit. The limits are exact for both
    # types, and 1/a of a type B unit rounds elsewhere.
    for type in ("A", "B"), (lo, hi) in ((0.9, 1.1), (1.0, 1.1), (0.9, 1.0))
        net = _free_tap_case(["R1" => _ideal_unit("a", "b"; regulator_type=type, _free(lo, hi)...)])
        id, ratios = _free_tap_loop(net)
        @test id == "R1"
        @test only(ratios).second ≈ 1.0 rtol=FREE_TAP_RATIO_RTOL
    end
    net = _free_tap_case(["R1" => _ideal_unit("a", "b"; _free(0.9, 1.1)...)])
    for solver in (solve_opf, solve_pf)
        @test_throws "E.INT.IDEAL_LOOP" solver(net; optimizer=Ipopt.Optimizer)
    end
    # A tap fixed at one, by its value or by equal limits, is the same model.
    for tap in ((; tap_ratio=1.0), _free(1.0, 1.0))
        _, ratios = _free_tap_loop(_free_tap_case(["R1" => _ideal_unit("a", "b"; tap...)]))
        @test isempty(ratios)
    end
    # A zero-impedance line is the same path.
    line = _free_tap_case(["R1" => _ideal_unit("a", "b"; _free(0.9, 1.1)...)]; bypass=[])
    line["line"]["tie"] = merge(_bond_branch("a", "b", ["1"]), _bond_z(1, 0.0, 0.0))
    @test first(_free_tap_loop(line)) == "R1"
    # `fix_case` reports and does not repair.
    fixed, manifest = fix_case(net; recipe=_LOOP_REPAIR)
    @test isempty(manifest.entries) && length(_ideal_loop_findings(fixed)) == 1
    # The Finding survives JSON.
    detail = JSON3.read(JSON3.write(only(_ideal_loop_findings(net)).detail))
    @test only(detail["free_taps"])["id"] == "R1"
end

@testset "Free tap: arrangements that are built" begin
    ideal(; kw...) = _ideal_unit("a", "b"; _free(0.9, 1.1)..., kw...)
    open = _free_tap_case(["R1" => ideal()])
    open["switch"]["bypass"]["open_switch"] = true
    for net in (open,
                _free_tap_case(["R1" => ideal()]; bypass=[]),
                _free_tap_case(["R1" => ideal()]; bypass=["2"], phases=["1", "2"]),   # another phase
                _free_tap_case(["R1" => ideal(x_series_from=0.1)]),       # has leakage
                # A range without ratio one contradicts the bypass: infeasible, and
                # independent at every tap in it.
                _free_tap_case(["R1" => ideal(tap_ratio_min=1.001)]),
                _free_tap_case(["R1" => ideal(tap_ratio_max=0.999)]))
        @test _free_tap_accepted(net)
        unit = net["transformer"]["single_phase_autotransformer"]["R1"]
        for per_unit in (true, false), a in (unit["tap_ratio_min"], unit["tap_ratio_max"])
            @test _free_tap_deficiency(net, ["R1" => 1 / a]; per_unit) == 0
        end
    end
    r = solve_opf(_free_tap_case(["R1" => ideal(x_series_from=0.1)]); optimizer=Ipopt.Optimizer)
    @test r["termination_status"] in SOLVED_STATUSES
end

@testset "Free tap: an open-delta pair with two bypasses" begin
    pair(lo, hi) = _free_tap_case(["R$p" => _ideal_unit("a", "b", [p, "2"]; _free(lo, hi)...)
                                   for p in ("1", "3")]; bypass=["1", "3"], phases=["1", "2", "3"])
    findings = _ideal_loop_findings(pair(0.9, 1.1))
    @test [f.component_id for f in findings] == ["R1", "R3"]
    @test all(only(f.detail["free_taps"])["dependent_ratio"] ≈ 1.0 for f in findings)
    @test !_bond_builds(pair(0.9, 1.1))
    @test _free_tap_accepted(pair(1.01, 1.1))
    for per_unit in (true, false)
        # The same equations at ratio one have two dependent rows, one for each
        # unit: the tap column covers one of the two (real and imaginary) each has.
        @test _free_tap_deficiency(pair(1.01, 1.1), ["R1" => 1.0, "R3" => 1.0]; per_unit) == 2
        @test _free_tap_deficiency(pair(1.01, 1.1), ["R1" => 1 / 1.01, "R3" => 1 / 1.1]; per_unit) == 0
    end
    # The one-object bank, whose two windings have taps of their own.
    bank = _free_tap_case([]; bypass=["1", "3"], phases=["1", "2", "3"])
    bank["transformer"]["open_delta_regulator"] = Dict{String,Any}("O" =>
        _bond_branch("a", "b", ["1", "2", "3", "n"]; connection="ABBC", regulator_type="B",
                     tap_ratio_min=[0.9, 1.02], tap_ratio_max=[1.1, 1.1]))
    id, ratios = _free_tap_loop(bank)                     # winding 2 excludes one
    @test id == "O" && collect(keys(ratios)) == [("O", 1)]
    @test ratios[("O", 1)] ≈ 1.0 rtol=FREE_TAP_RATIO_RTOL
end

@testset "Free tap: the ratio a loop forces" begin
    # With an ideal transformer of ratio 1.05 in the loop: V_a = N·V_b and V_a = 1.05·V_b.
    function beside_transformer(lo, hi)
        net = _free_tap_case(["R1" => _ideal_unit("a", "b"; regulator_type="A", _free(lo, hi)...)];
                             bypass=[])
        net["transformer"]["single_phase"] = Dict{String,Any}("T" =>
            _bond_branch("a", "b", ["1", "n"]; v_nom_from=2520.0, v_nom_to=2400.0, s_rating=1e6))
        return net
    end
    _, ratios = _free_tap_loop(beside_transformer(0.9, 1.1))
    @test ratios[("R1", 1)] ≈ 2520 / 2400 rtol=FREE_TAP_RATIO_RTOL
    @test !_free_tap_accepted(beside_transformer(1.05, 1.1))       # a limit at the ratio
    @test _free_tap_accepted(beside_transformer(0.9, 1.04))        # contains one, not 1.05

    # Two free taps in series behind one bypass: the product of the ratios is one.
    function series(first_range, second_range)
        net = _free_tap_case(["R1" => _ideal_unit("a", "m"; regulator_type="A", first_range...),
                              "R2" => _ideal_unit("m", "b"; regulator_type="A", second_range...)];
                             buses=("a", "m", "b"))
        return net
    end
    _, ratios = _free_tap_loop(series(_free(1.02, 1.1), _free(0.9, 0.97)))
    @test length(ratios) == 2
    @test prod(values(ratios)) ≈ 1.0 rtol=FREE_TAP_RATIO_RTOL
    # Neither range contains one, and here the largest product is 0.99·1.01 < 1.
    apart = series(_free(0.9, 0.99), _free(0.95, 1.01))
    @test _free_tap_accepted(apart)
    for per_unit in (true, false)
        @test _free_tap_deficiency(apart, ["R1" => 0.99, "R2" => 1.01]; per_unit) == 0
        @test _free_tap_deficiency(apart, ["R1" => 0.8, "R2" => 1.25]; per_unit) == 1
    end
    # The limits meet: 0.8·1.25 = 1.
    @test !_free_tap_accepted(series(_free(0.7, 0.8), _free(1.1, 1.25)))

    # Two in parallel: dependent wherever the ratios are equal.
    parallel(a, b) = _free_tap_case(["R1" => _ideal_unit("a", "b"; a...),
                                     "R2" => _ideal_unit("a", "b"; b...)]; bypass=[])
    _, ratios = _free_tap_loop(parallel(_free(0.9, 1.0), _free(0.98, 1.1)))
    @test ratios[("R1", 1)] ≈ ratios[("R2", 1)] rtol=FREE_TAP_RATIO_RTOL
    @test _free_tap_accepted(parallel(_free(0.9, 0.98), _free(1.0, 1.1)))

    # At the source bus the bypass ties both coils to fixed voltages, so the row
    # repeats data at every ratio, as it does at a fixed tap.
    at_source(; kw...) = begin
        net = _free_tap_case(["R1" => _ideal_unit("src", "b"; kw...)]; bypass=[])
        net["switch"]["bypass"] = _bond_branch("src", "b", ["1"]; open_switch=false)
        net
    end
    id, ratios = _free_tap_loop(at_source(; _free(1.02, 1.1)...))
    @test id == "R1" && ratios[("R1", 1)] === nothing
    @test isempty(last(_free_tap_loop(at_source(; tap_ratio=1.05))))
end

@testset "Free tap: ideal transformers" begin
    # A `single_phase` unit and a wye-delta unit at a source, whose grounded wye fixes
    # the sum of the delta voltages at every tap (edge_cases.md). Only the build holds
    # the winding wiring of the latter.
    net = _free_tap_case([])
    unit = _bond_branch("a", "b", ["1", "n"]; v_nom_from=2400.0, v_nom_to=2400.0, s_rating=1e6,
                        tap_min=0.9, tap_max=1.1)
    net["transformer"]["single_phase"] = Dict{String,Any}("T" => unit)
    # The unit has no bond, so a bypass of the phase alone leaves the ratio open.
    @test _free_tap_accepted(net)
    net["switch"]["bypass"] = _bond_branch("a", "b", ["1", "n"]; open_switch=false)
    id, ratios = _free_tap_loop(net)
    @test id == "T"
    @test ratios[("T", 1)] ≈ 1.0 rtol=FREE_TAP_RATIO_RTOL
    unit["tap_min"] = 1.01
    @test _free_tap_accepted(net)

    wye_delta = _free_tap_case([]; bypass=[], phases=["1", "2", "3"])
    unit = _bond_branch("src", "b", ["1", "2", "3", "n"]; v_nom_from=4160.0, v_nom_to=480.0,
                        s_rating=1e6, tap_min=0.9, tap_max=1.1)
    unit["terminal_map_to"] = ["1", "2", "3"]
    wye_delta["transformer"]["wye_delta"] = Dict{String,Any}("T" => unit)
    @test !_bond_builds(wye_delta)
    unit["x_series_from"] = 0.1
    @test _bond_builds(wye_delta)
end

@testset "Free tap: the decision against a search over the ranges" begin
    # Loops of one to four ratios, where the answer is an interval product: the row is
    # dependent when one lies between the products of the lower and upper limits.
    Row = BMOPFTools._IdealRatioRow{Int}
    limits = (0.9, 0.95, 1.0, 1.05, 1.1)
    for m in 1:4, seed in 1:40
        pick(k) = minmax(limits[1+(seed * (2k + 1))%5], limits[1+(seed ÷ 5 + 3k * seed)%5])
        ranges = [pick(k) for k in 1:m]
        rows = [Row([k => 1.0], [k % m + 1 => 1.0], ranges[k]...) for k in 1:m]
        loops = BMOPFTools._ideal_ratio_row_loops(BMOPFTools._IdealRowBasis{Int}(), rows)
        lo, hi = prod(first, ranges), prod(last, ranges)
        # Products of these limits are one, or differ from it by more than 1e-4.
        @test !isempty(loops) == (lo <= 1 + FREE_TAP_RATIO_RTOL && hi >= 1 - FREE_TAP_RATIO_RTOL)
        isempty(loops) && continue
        ratios = only(loops).ratios
        @test length(ratios) == m
        @test prod(last, ratios) ≈ 1.0 rtol=FREE_TAP_RATIO_RTOL
        @test all(ranges[k][1] <= ratio <= ranges[k][2] for (k, ratio) in ratios)
    end
end

@testset "Free tap: the work is bounded" begin
    Row, Basis = BMOPFTools._IdealRatioRow{Int}, BMOPFTools._IdealRowBasis{Int}
    limit = BMOPFTools._IDEAL_RATIO_MAX_WINDINGS
    function search(rows; fixed=())
        basis, work = Basis(), Ref(0)
        foreach(row -> BMOPFTools._ideal_row_add!(basis, row), fixed)
        return BMOPFTools._ideal_ratio_row_loops(basis, rows; work), work[]
    end
    # Units that share a free neutral (node 0), each with a bypass of its own, are separate
    # loops: one vector each, whatever their number.
    star(m, lo, hi) = search([Row([k => 1.0, 0 => -1.0], [m + k => 1.0, 0 => -1.0], lo, hi) for k in 1:m];
                             fixed=[(k => 1.0, m + k => -1.0) for k in 1:m])
    for m in (2, 40)
        loops, work = star(m, 1.01, 1.1)
        @test isempty(loops) && work == m
        loops, work = star(m, 0.9, 1.1)
        @test [loop.row for loop in loops] == 1:m && work == m
        @test all(loop -> loop.decided && length(loop.ratios) == 1, loops)
    end
    # An open chain has no loop and is not searched.
    chain(m) = [Row([k => 1.0], [k + 1 => 1.0], 0.9, 1.1) for k in 1:m]
    @test search(chain(400)) == (BMOPFTools._IdealRatioLoop[], 0)
    # A ring at the limit is searched, and one beyond it is refused without a search.
    ring(m, lo, hi) = search([Row([k => 1.0], [k % m + 1 => 1.0], lo, hi) for k in 1:m])
    loops, work = ring(limit, 1.01, 1.1)
    # At most three choices (two forms or the winding) per winding.
    @test isempty(loops) && 0 < work <= 3^limit
    for range in ((1.01, 1.1), (0.9, 1.1))
        loops, work = ring(limit + 1, range...)
        @test work == 0 && !only(loops).decided
        @test all(pair -> pair.second === nothing, only(loops).ratios)
    end
    # Through both `analyze` and the build, which say that nothing was established.
    buses = ["a"; ["m$k" for k in 1:limit]; "b"]
    net = _free_tap_case(["R$k" => _ideal_unit(buses[k], buses[k+1]; _free(1.01, 1.1)...)
                          for k in 1:limit+1]; buses)
    finding = only(_ideal_loop_findings(net))
    @test finding.detail["decided"] === false && length(finding.detail["free_taps"]) == limit + 1
    @test occursin("not established", finding.message)
    @test_throws "not established" build_opf_model(net; optimizer=Ipopt.Optimizer)
    # No ideal winding at all, and none with a free tap.
    for units in ([], ["R1" => _ideal_unit("a", "b"; tap_ratio=1.05)])
        case = _free_tap_case(units; bypass=[], phases=["1"])
        @test isempty(_ideal_loop_findings(case))
        isempty(units) || @test _bond_builds(case)
    end
    @test _bond_builds(_bond_loop_case([("reg", "mid", 0.1)]))
end

# `JuMP.copy_model` replaces every entry of `model.ext` by `missing`. A context built
# into the copy has its own voltage variables, so its ideal rows are judged as in a new
# model, whatever rows the original had recorded.
@testset "Free tap: a context in a copied model" begin
    unit(; kw...) = ["R1" => _ideal_unit("a", "b"; kw...)]
    free = _free(0.9, 1.1)
    plain = _free_tap_case([]; bypass=[])   # no ideal element: a line in place of the unit
    plain["line"]["tie"] = merge(_bond_branch("a", "b", ["1"]), _bond_z(1, 0.3, 0.1))
    switch = _free_tap_case([])
    winding = _free_tap_case(unit(tap_ratio=1.05); bypass=[])
    free_open = _free_tap_case(unit(; free...); bypass=[])
    originals = (plain, switch, winding, free_open)
    function copied(original)
        ctx = build_opf_model(original; optimizer=Ipopt.Optimizer)
        # JuMP warns about each entry it does not copy; the warnings are not the subject.
        return first(@test_logs match_mode=:any JuMP.copy_model(opf_model(ctx)))
    end
    for original in originals
        for net in originals
            model = copied(original)
            @test opf_model(build_opf_model(net; model)) === model
        end
        # The fixed unit has ratio 1, so each of these repeats the row of the switch.
        for net in (_free_tap_case(unit(; free...)), _free_tap_case(unit(tap_ratio=1.0)))
            @test_throws "E.INT.IDEAL_LOOP" build_opf_model(net; model=copied(original))
        end
    end
    # A second context in the same copy has variables of its own as well.
    model = copied(switch)
    for _ in 1:2
        @test opf_model(build_opf_model(free_open; model)) === model
    end
end
