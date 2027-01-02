# `augment_case` with the default recipe must not turn a case that solves into one
# that does not (issue #960). Every fixture under test/data that the package reads
# and `solve_opf` solves as it is must still solve after augmentation. The solver's
# verdict on the unmodified fixture is the evidence, not a stored result.
#
# A solved run proves that a point within the bounds exists. "Locally infeasible"
# proves nothing: some fixtures have a terminal that nothing feeds, no equation
# fixes its voltage, and Ipopt's path then depends on rounding, so the same case
# solves on one platform and stalls on another. A case therefore counts as
# infeasible only when it fails with every linear-solver setting below. The first
# setting is the Ipopt default.
#
# One success in nine would also hide a case that has become hard to solve. The
# number of settings that solve is therefore compared with that of the unmodified
# fixture in the same process, so that what the platform's rounding does to a
# fixture by itself does not count. Augmentation may lose two of the nine.
const _VBF_MUMPS = [(pivtol, scaling) for scaling in (77, 0, 8) for pivtol in (1e-6, 1e-3, 1e-1)]

# Cases that solve only outside the voltage quality the default recipe asks for:
# their bounds are the right multiples of the right nominal voltages, and the case
# breaks them. Voltages are those of the unmodified case. The test fails when an
# entry is no longer needed.
const _VBF_OUTSIDE_LIMITS = Dict(
    "capacitor_star/floating_star.dss" => "a capacitor raises a phase pair to 13.78 kV on a 12.47 kV feeder, above +6 %",
    "capacitor_star/grounded_star.dss" => "a capacitor raises a phase pair to 13.78 kV on a 12.47 kV feeder, above +6 %",
    "load_placement/piled_100_load_buses.json" => "a layout fixture whose lines cannot carry its loads at 230 V; it solves only at up to 134 kV",
    "opf_review_oracles/pf_open_delta_neutral.dss" => "regulators hold 2572 V on a 2400 V bus, above +6 %",
    "opf_review_oracles/pf_open_delta_neutral_jumper.dss" => "regulators hold 2564 V on a 2400 V bus, above +6 %",
    "pf_comparison/pf_1ph_freeneutral.dss" => "a single-phase load pulls its phase to 200 V of 239.6 V, below -10 %",
    "pf_comparison/pf_1ph_impedanceneutral.dss" => "a single-phase load pulls its phase to 212 V of 239.6 V, below -10 %",
    "pf_comparison/pf_1ph_perfectneutral.dss" => "a single-phase load causes 2.6 % voltage unbalance, above 2 %",
    "pf_comparison/pf_3ph_line.dss" => "an unbalanced load pulls phase c to 203 V of 239.6 V, below -10 %",
    "pf_comparison/pf_zip_3ph.dss" => "an unbalanced load pulls phase c to 211 V of 239.6 V, below -10 %",
    "pmd_bounds/F_vn_max.json" => "the case declares its own 190 V minimum and needs 191 V of 230 V, below -10 %",
    "scenario_edits/pf_3ph_line_men.dss" => "an unbalanced load pulls phase c to 204 V of 239.6 V, below -10 %",
    "scenario_edits/pf_3ph_line_mvasc.dss" => "an unbalanced load pulls phase c to 201 V of 239.6 V, below -10 %",
    "scenario_edits/pf_3ph_line_thevenin.dss" => "an unbalanced load pulls phase c to 198 V of 239.6 V, below -10 %",
    "scenario_edits/pf_3ph_line_upstream.dss" => "an unbalanced load pulls phase c to 202 V of 244.4 V, below -10 %")

const _VBF_MARGIN = 2
# Decks with conductors that nothing ties to the voltage reference, so that their
# voltages can shift freely (`E.INT.NO_VOLTAGE_REFERENCE`, which the test checks). One
# success is enough for them. The number of settings that solve depends on the machine:
# with these bounds two Apple machines gave 6 of 9 in per unit and 4 to 6 in SI units for
# `synthetic_ts`, and 8 to 9 and 6 for `single_phase`; without bounds all solve. The
# names of the terminals do not matter (`model_order_tests.jl`).
#
# `solve_opf` with its default solver solves `synthetic_ts` as it is, and stops with
# OTHER_ERROR on the augmented deck in both units. With the bounds before issue #960 it
# solved in per unit and stopped in SI units. The unreferenced conductors have "no
# limit" already, and leaving out any one family, or the limits of any one bus, does not
# bring the default solve back: `v_min` or `v_max` alone on the fed conductor stops it.
const _VBF_FRAGILE = ("line_geometry/synthetic_ts.dss", "transformer_interoperability/single_phase.dss")

# The cases of issue #960, and those with the same cause: they must be among the
# fixtures that solve, so that the gate cannot pass by skipping them.
const _VBF_WITNESSES = (
    "profiler_systems/na_high_leg_open_delta.json", "profiler_systems/jp_three_wire_v_connection.json",
    "pf_comparison/pf_yd_xfmr.dss", "transformer_interoperability/wye_delta.json",
    "ybus/passive_yd_xfmr.dss", "nwinding_bare_bus/wye_wye_delta.dss", "pf_comparison/pf_open_delta_reg.dss",
    ("numbered_neutral/$name.json" for name in ("one_unit_bonded", "three_units", "open_wye", "common_neutral", "two_wire", "open_delta_corner"))...)

@testset "augment_case keeps solvable fixtures solvable" begin
    root = joinpath(@__DIR__, "data")
    optimizers = [JuMP.optimizer_with_attributes(Ipopt.Optimizer, "print_level" => 0, "max_iter" => 1000,
                      "mumps_pivtol" => pivtol, "mumps_scaling" => scaling) for (pivtol, scaling) in _VBF_MUMPS]
    # Partial records and tool-specific decks among the fixtures do not read, build
    # or augment; that is what other tests use them for. Augmentation errors on a case
    # that solves are not caught.
    attempt(f) = try f() catch err; err isa InterruptException && rethrow(); nothing end
    solves(net, optimizer) = solve_opf(net; optimizer)["termination_status"] in SOLVED_STATUSES
    quiet(f) = Base.CoreLogging.with_logger(f, Base.CoreLogging.NullLogger())
    solved = String[]
    for (dir, _, files) in walkdir(root), file in files
        path = joinpath(dir, file)
        name = replace(relpath(path, root), '\\' => '/')
        json = endswith(file, ".json")
        json || endswith(lowercase(file), ".dss") || continue
        json && !occursin("\"bus\"", read(path, String)) && continue
        net = quiet(() -> attempt(() -> json ? parse_bmopf(path) : from_dss(path)))
        net === nothing && continue
        quiet(() -> attempt(() -> solves(net, first(optimizers)))) === true || continue
        push!(solved, name)
        prepared = quiet(() -> first(augment_case(net)))
        solve_count(case) = quiet(() -> count(optimizer -> solves(case, optimizer), optimizers))
        solved_with = solve_count(prepared)
        if haskey(_VBF_OUTSIDE_LIMITS, name)
            @test (name, solved_with) == (name, 0)
        else
            fragile = name in _VBF_FRAGILE
            fragile && @test any(f -> f.code == "E.INT.NO_VOLTAGE_REFERENCE", quiet(() -> analyze(net)).findings)
            needed = fragile ? 1 : max(1, solve_count(net) - _VBF_MARGIN)
            @test (name, solved_with) == (name, max(solved_with, needed))
        end
    end
    @test issubset(_VBF_WITNESSES, solved)
    @test issubset(keys(_VBF_OUTSIDE_LIMITS), solved)
end

# The three inputs below have conductors without a nominal voltage. The expected
# voltages come from the source voltages and the connection, and the verdicts from
# whether any point can meet the stated limits.
@testset "a stated voltage limit is enforced and checked on every conductor" begin
    quiet(f) = Base.CoreLogging.with_logger(f, Base.CoreLogging.NullLogger())
    # No record connects to terminals 2 and 3 of bus b.
    function case(v_min, v_max)
        net = parse_bmopf(joinpath(@__DIR__, "data", "neutral_only_link.json"))
        merge!(net["bus"]["b"], Dict{String,Any}("v_min" => v_min, "v_max" => v_max))
        net
    end
    codes(net, result) = [(f.code, f.detail["terminal"]) for f in quiet(() -> profile_solution(net, result)).findings
        if f.code in ("E.SOL.VOLT_VIOLATION", "I.SOL.VOLT_ACTIVE")]
    # Any voltage from 225 V to 226 V is a solution; the start value of 230 V is not.
    net = case([200.0, 225.0, 225.0], [250.0, 226.0, 226.0])
    for solve in (solve_opf, solve_feasibility_opf)
        result = quiet(() -> solve(net))
        @test result["termination_status"] in SOLVED_STATUSES
        @test all(t -> 225 * (1 - ORACLE_PF_RTOL) <= result["bus"]["b"][t]["vm"] <= 226 * (1 + ORACLE_PF_RTOL), ("2", "3"))
        @test !any(c -> first(c) == "E.SOL.VOLT_VIOLATION", codes(net, result))
    end
    # A relation added to the model holds b.2 at the 230 V of the source: 240 V cannot
    # be met, and "no limit" in the same place can.
    tie!(ctx) = for v in (ctx.vars[:vr], ctx.vars[:vi])
        @constraint(ctx.model, v[("b", "2")] == v[("a", "2")])
    end
    for per_unit in (true, false)
        solve(net) = quiet(() -> solve_opf(net; (model_hook!)=tie!, per_unit))
        @test !(solve(case([200.0, 240.0, 200.0], fill(250.0, 3)))["termination_status"] in SOLVED_STATUSES)
        net = case([200.0, -Inf, -Inf], [250.0, Inf, Inf])
        result = solve(net)
        @test result["termination_status"] in SOLVED_STATUSES
        @test isapprox(result["bus"]["b"]["2"]["vm"], 230.0; rtol=ORACLE_PF_RTOL)
        @test isempty(codes(net, result))
    end
    # The model has a row for every limit and none for "no limit", in each family, and
    # the reader that the solution check and the operability margins share agrees.
    net = case([200.0, -Inf, 210.0], [250.0, 251.0, Inf])
    merge!(net["bus"]["b"], Dict{String,Any}("vpn_min" => [-Inf, 200.0, -Inf], "vpn_max" => [Inf, Inf, 250.0],
        "vpp_min" => [-Inf, 1.0, -Inf], "vpp_max" => [Inf, 500.0, 500.0]))
    rows = Set((k.family, k.index[2]) for k in opf_object_keys(quiet(() -> build_opf_model(net; add_objective=false)); kind=:constraint)
        if startswith(string(k.family), "bus_v") && k.index[1] == "b")
    stated = Set([(:bus_voltage_lower, 1), (:bus_voltage_lower, 3), (:bus_voltage_upper, 1), (:bus_voltage_upper, 2),
        (:bus_vpn_lower, 2), (:bus_vpn_upper, 3), (:bus_vpp_lower, 2), (:bus_vpp_upper, 2), (:bus_vpp_upper, 3)])
    @test rows == stated
    read = [e for e in BMOPFTools._bus_voltage_limits(net) if e.bus == "b"]
    @test count(e -> e.lb !== nothing, read) + count(e -> e.ub !== nothing, read) == length(stated)
    @test all(e -> all(x -> x === nothing || isfinite(x), (e.lb, e.ub)), read)
end

@testset "conductors without a nominal voltage keep the case solvable" begin
    quiet(f) = Base.CoreLogging.with_logger(f, Base.CoreLogging.NullLogger())
    optimizers = [JuMP.optimizer_with_attributes(Ipopt.Optimizer, "print_level" => 0, "max_iter" => 1000,
                      "mumps_pivtol" => pivtol, "mumps_scaling" => scaling) for (pivtol, scaling) in _VBF_MUMPS]
    # Only a.1 is held, and a line carries the two unfed conductors to bus b.
    net = parse_bmopf(joinpath(@__DIR__, "data", "neutral_only_link.json"))
    merge!(net["voltage_source"]["source"], Dict{String,Any}("terminal_map" => ["1"], "v_magnitude" => [230.0], "v_angle" => [0.0]))
    net["line"]["unfed"] = merge(deepcopy(net["line"]["phase"]),
        Dict{String,Any}("terminal_map_from" => ["2", "3"], "terminal_map_to" => ["2", "3"]))
    prepared, manifest = augment_case(net)
    @test all(b -> prepared["bus"][b]["v_min"][2:3] == [-Inf, -Inf], ("a", "b"))
    @test only(f for f in manifest.edit_findings if f.code == "W.PROV.VOLTAGE_BOUND_UNDETERMINED").detail["by_bus"]["b"]["v"] ==
        Dict("2" => "no_supply", "3" => "no_supply")
    solves(per_unit) = count(o -> quiet(() -> solve_opf(prepared; optimizer=o, per_unit))["termination_status"] in SOLVED_STATUSES, optimizers)
    @test solves(true) >= length(optimizers) - _VBF_MARGIN
    # In SI units three of the settings fail when a phase has a limit on both sides, even
    # from 1 V to 10 kV. With `v_min`, `v_max`, `vpn_min` or `vpn_max` alone all nine solve.
    @test solves(false) >= 1

    # A 480 V delta with an earthed corner: 480 V, 0 V and 480 V to earth, whatever the
    # corner is called.
    for (labels, corner) in ((["a", "b", "c"], "b"), (["r", "s", "t"], "s"), (["1", "2", "4"], "4"))
        live = filter(!=(corner), labels)
        net = Dict{String,Any}(
            "bus" => Dict{String,Any}(
                "s" => Dict{String,Any}("terminal_names" => ["a", "b", "c", "n"], "perfectly_grounded_terminals" => ["n"]),
                "l" => Dict{String,Any}("terminal_names" => labels, "perfectly_grounded_terminals" => [corner])),
            "voltage_source" => Dict{String,Any}("vs" => Dict{String,Any}("bus" => "s", "terminal_map" => ["a", "b", "c"],
                "v_magnitude" => fill(11000 / sqrt(3), 3), "v_angle" => [0.0, -2π / 3, 2π / 3])),
            "transformer" => Dict{String,Any}("wye_delta" => Dict{String,Any}("t" => Dict{String,Any}(
                "bus_from" => "s", "bus_to" => "l", "terminal_map_from" => ["a", "b", "c", "n"], "terminal_map_to" => labels,
                "v_nom_from" => 11000.0, "v_nom_to" => 480.0, "s_rating" => 25e3, "r_series" => 0.1, "x_series" => 0.5))))
        prepared, manifest = augment_case(net)
        @test only(f for f in manifest.edit_findings if f.code == "W.PROV.VOLTAGE_BOUND_UNDETERMINED").detail["by_bus"]["l"]["v"] ==
            Dict(t => "earthed_phase" for t in labels)
        for case in (net, prepared)
            result = quiet(() -> solve_opf(case))
            @test result["termination_status"] in SOLVED_STATUSES
            @test all(t -> isapprox(result["bus"]["l"][t]["vm"], 480.0; rtol=ORACLE_PF_RTOL), live)
        end
    end
end

@testset "a neutral that only the circuit shows keeps the case solvable" begin
    quiet(f) = Base.CoreLogging.with_logger(f, Base.CoreLogging.NullLogger())
    solves(net, per_unit) = quiet(() -> solve_opf(net; per_unit))["termination_status"] in SOLVED_STATUSES
    # Neutral `4` is earthed at the source, and through 25 Ω at the service.
    names = ["1", "2", "3", "4"]
    dict(p...) = Dict{String,Any}(p...)
    pole = dict("bus" => dict("s" => dict("terminal_names" => names, "perfectly_grounded_terminals" => ["4"]),
            "p" => dict("terminal_names" => names), "l" => dict("terminal_names" => ["1", "4"])),
        "voltage_source" => dict("vs" => dict("bus" => "s", "terminal_map" => names[1:3], "v_magnitude" => fill(6350.0, 3),
            "v_angle" => [0.0, -2π / 3, 2π / 3])),
        "linecode" => dict("lc" => dict(("R_series_$(i)_$(i)" => 1e-3 for i in 1:4)..., ("X_series_$(i)_$(i)" => 1e-3 for i in 1:4)...)),
        "line" => dict("x" => dict("bus_from" => "s", "bus_to" => "p", "length" => 100.0, "linecode" => "lc",
            "terminal_map_from" => names, "terminal_map_to" => names)),
        "transformer" => dict("single_phase" => dict("t" => dict("bus_from" => "p", "bus_to" => "l", "terminal_map_from" => ["1", "4"],
            "terminal_map_to" => ["1", "4"], "v_nom_from" => 6350.0, "v_nom_to" => 230.0, "s_rating" => 25e3, "r_series" => 0.05, "x_series" => 0.1))),
        "shunt" => dict("e" => dict("bus" => "l", "terminal_map" => ["4"], "G_1_1" => 0.04, "B_1_1" => 0.0)),
        "load" => dict("d" => dict("bus" => "l", "terminal_map" => ["1", "4"], "configuration" => "SINGLE_PHASE",
            "p_nom" => [2000.0], "q_nom" => [0.0])))
    high_leg = parse_bmopf(joinpath(@__DIR__, "data", "profiler_systems", "na_high_leg_open_delta.json"))
    relabeled = map((names, ["r", "s", "t", "m"], ["a", "b", "c", "x"])) do to
        net = _vbn_relabel(high_leg, Dict(zip(["a", "b", "c", "n"], to)))
        delete!(net, "terminal_conventions"); net
    end
    # A 480 V delta whose earthed corner is called `n`.
    corner = dict("bus" => dict("s" => dict("terminal_names" => ["a", "b", "c", "n"], "perfectly_grounded_terminals" => ["n"]),
            "l" => dict("terminal_names" => ["a", "b", "n"], "perfectly_grounded_terminals" => ["n"])),
        "voltage_source" => dict("vs" => dict("bus" => "s", "terminal_map" => ["a", "b", "c"],
            "v_magnitude" => fill(11000 / sqrt(3), 3), "v_angle" => [0.0, -2π / 3, 2π / 3])),
        "transformer" => dict("wye_delta" => dict("t" => dict("bus_from" => "s", "bus_to" => "l",
            "terminal_map_from" => ["a", "b", "c", "n"], "terminal_map_to" => ["a", "b", "n"],
            "v_nom_from" => 11000.0, "v_nom_to" => 480.0, "s_rating" => 25e3, "r_series" => 0.1, "x_series" => 0.5))))
    for net in (pole, relabeled..., corner), per_unit in (true, false)
        @test solves(net, per_unit)
        @test solves(first(augment_case(net)), per_unit)
    end
end

# The open-delta corner with its three terminals listed in every order. `vuf_max` limits
# negative over positive sequence in the order of the supply, so every listing gets it and
# can meet it. Taken in the listed order, three of the six could not.
@testset "a balanced service keeps solving in every order of its terminals" begin
    quiet(f) = Base.CoreLogging.with_logger(f, Base.CoreLogging.NullLogger())
    for names in (Dict("1" => "1", "4" => "4", "2" => "2"), Dict("1" => "a", "4" => "b", "2" => "c")), shunt in (false, true)
        for order in (["1", "4", "2"], ["4", "2", "1"], ["2", "1", "4"], ["1", "2", "4"], ["2", "4", "1"], ["4", "1", "2"])
            net = parse_bmopf(joinpath(@__DIR__, "data", "numbered_neutral", "open_delta_corner.json"))
            label(t) = names[t]
            bus = net["bus"]["l"]
            bus["terminal_names"], bus["perfectly_grounded_terminals"] = label.(order), [label("4")]
            for unit in values(net["transformer"]["single_phase"])
                unit["terminal_map_to"] = label.(unit["terminal_map_to"])
            end
            net["load"]["d1"]["terminal_map"] = label.(net["load"]["d1"]["terminal_map"])
            if shunt
                delete!(bus, "perfectly_grounded_terminals")
                net["shunt"] = Dict{String,Any}("e" => Dict{String,Any}("bus" => "l", "terminal_map" => [label("4")], "G_1_1" => 0.04, "B_1_1" => 0.0))
            end
            prepared = first(augment_case(net))
            @test haskey(prepared["bus"]["l"], "vpp_max")
            @test haskey(prepared["bus"]["l"], "vuf_max")
            for per_unit in (true, false)
                solved = quiet(() -> solve_opf(net; per_unit))
                @test solved["termination_status"] in SOLVED_STATUSES
                @test quiet(() -> solve_opf(prepared; per_unit))["termination_status"] in SOLVED_STATUSES
            end
        end
    end
end

@testset "a voltage limit entry of `nothing` reads as no limit everywhere" begin
    quiet(f) = Base.CoreLogging.with_logger(f, Base.CoreLogging.NullLogger())
    fields = ("v_min", "v_max", "vpn_min", "vpn_max", "vpp_min", "vpp_max")
    base = first(augment_case(parse_bmopf(joinpath(@__DIR__, "data", "profiler_systems", "na_high_leg_open_delta.json"))))
    # The last entry of every limit array of every bus, or all of them, unlimited.
    function variant(null; all_entries=false)
        net = deepcopy(base)
        for bus in values(net["bus"]), f in fields
            haskey(bus, f) || continue
            v = bus[f]
            none = null ? nothing : endswith(f, "min") ? -Inf : Inf
            bus[f] = Any[all_entries || k == lastindex(v) ? none : x for (k, x) in enumerate(v)]
        end
        net
    end
    @test count(bus -> haskey(bus, "vpn_min"), values(base["bus"])) > 0
    result = quiet(() -> solve_opf(variant(false)))
    codes(found) = sort([(f.code, string(f.component_type), string(f.component_id)) for f in found])
    # The outcome of a reader, without its infinities, which the two inputs spell differently.
    plain(x::AbstractDict) = Dict(string(k) => plain(v) for (k, v) in x)
    plain(x::Union{AbstractVector,Tuple}) = Any[plain(v) for v in x]
    plain(x) = x === nothing || x isa Real && isinf(x) ? "none" : x
    check(f) = net -> (found = BMOPFTools.Finding[]; r = f(net, found); (plain(r), codes(found)))
    readers = Any[check(f) for f in (infeasibility_preflight, domain_rules_check, integrity_check, provenance_analysis,
        diversity_analysis, schema_check, completeness_check, spec_conformance_check, load_model_analysis,
        voltage_level_analysis, benchmark_readiness_check, (n, found) -> solution_check(n, result, found))]
    append!(readers, Any[net -> codes(analyze(net).findings), net -> codes(profile_solution(net, result).findings),
        net -> plain(first(augment_case(net))["bus"]), net -> plain(first(fix_case(net))["bus"]),
        net -> plain(kron_reduce_neutrals(net)["bus"]), net -> plain(simplify_network(net)["bus"]),
        net -> plain(merge_series_lines(net)["bus"]), net -> plain(collapse_closed_switches(net)["bus"]),
        net -> plain(remove_dangling_lines(net)["bus"]), net -> plain(remove_open_switches(net)["bus"]),
        net -> isequal(bus_voltage_table(net, result).v_max, bus_voltage_table(variant(false), result).v_max),
        net -> plain(check_operability(net, result)), net -> to_dss(net; allow_unverified_ratings=true),
        net -> BMOPFTools.case_sha256(net), net -> (io = IOBuffer(); write_bmopf(net, io); plain(parse_bmopf(String(take!(io)); from_string=true)["bus"])),
        net -> length(opf_object_keys(build_opf_model(net; add_objective=false); kind=:constraint)),
        net -> solve_opf(net)["termination_status"], net -> solve_pf(net)["termination_status"],
        net -> solve_feasibility_opf(net)["termination_status"]])
    for (i, read) in enumerate(readers)
        @testset "reader $i" begin
            @test isequal(quiet(() -> read(variant(true))), quiet(() -> read(variant(false))))
        end
    end
    # `to_pmd` writes no limit when no entry limits anything, and otherwise 0 or Inf
    # for an entry without a limit.
    pmd = to_pmd(variant(true; all_entries=true))
    @test !any(haskey(bus, k) for bus in values(pmd["bus"]) for k in ("vm_lb", "vm_ub", "vm_pair_lb", "vm_pair_ub"))
    @test any(haskey(bus, "vm_pair_lb") for bus in values(quiet(() -> to_pmd(variant(true)))["bus"]))
    @test isequal(quiet(() -> to_pmd(variant(true)))["bus"], quiet(() -> to_pmd(variant(false)))["bus"])
end

# There is no one entry point to normalize at: the analyses, checks and reductions are
# public and take the caller's dictionary. So each function in the package that names one of
# the six arrays is listed here with what turns `nothing` into an infinity before it, or
# why it needs nothing of the kind. A new one fails this test until it is added, and its
# public function belongs in the readers of the test above.
#
# This is a reminder, not a proof. It does not see a name that is computed
# (`"v_" * "min"`), nor a new read inside a function that is already listed.
@testset "every function that names a voltage limit array is known to handle `nothing`" begin
    solve = "`_normalize_bmopf!` on the copy that a solve is built from"
    checks = "`_solution_inputs`"
    known = Dict(
        "src/analysis/diversity.jl" => ["_bus_diversity" => "diversity_analysis"],
        "src/analysis/load_models.jl" => ["_bus_has_lower_voltage_bound" => "`_limits_something`"],
        "src/analysis/provenance/data_quality.jl" => ["_check_bus_voltage_bound_$x" => "provenance_analysis"
            for x in ("redundancy", "consistency", "applicability", "overlap")],
        "src/analysis/provenance/earth_points.jl" => ["_earthing_profile" => "keys of an earthing profile, not of a bus"],
        "src/analysis/topology.jl" => ["_TOPOLOGY_FIELDS" => "field names only"],
        "src/augmentation/service_phase_edit.jl" => ["_service_collapse" => "tests for presence only"],
        "src/augmentation/voltage_bounds.jl" => ["_apply_voltage_bounds!" => "augment_case"],
        "src/infeasibility/infeasibility.jl" => ["_phase_vbounds" => "`_is_unlimited_entry`"],
        "src/infeasibility/preflight.jl" => [x => "infeasibility_preflight" for x in ("_BUS_VOLTAGE_MAGNITUDE_BOUNDS",
            "_has_voltage_magnitude_bound", "_check_constraint_conflicts", "_check_source_setpoints")],
        "src/io/dss_regulator_voltages.jl" => [x => "field names only; written on the exported copy" for x in ("_DSS_PAIR_BAND", "_DSS_PHASE_BAND")],
        "src/io/migrate.jl" => ["_reject_scalar_v_bounds!" => "looks at the shape only"],
        "src/io/parse_bmopf.jl" => ["_resolve_component_ts!" => "`_is_unlimited_entry`"],
        "src/io/to_dss.jl" => [x => "compares entries with `isequal`, no arithmetic" for x in ("_BUS_PHASE_LIMITS", "_BUS_PAIR_LIMITS")],
        "src/io/to_pmd.jl" => [[x => "`_checked_limits` in to_pmd" for x in ("_bus_to_pmd", "_pair_voltage_limits_to_pmd!")];
            "_earth_terminal!" => "deletes two of them, no arithmetic"],
        "src/io/unlimited_ratings.jl" => [x => "the conversion itself" for x in ("_BUS_VOLTAGE_LIMIT_ARRAYS", "_NO_LIMIT_ENTRIES",
            "_NO_LIMIT_VALUE", "_is_unlimited_entry", "_limits_something", "_null_limit_arrays",
            "_limits_nothing", "_PER_PHASE_BUS_ARRAYS")],
        "src/network/kron_reduce.jl" => [x => "kron_reduce_neutrals" for x in ("_kr_preflight_time_series", "_kr_row_limit_fields")],
        "src/network/neutral_kron.jl" => [x => "kron_reduce_neutrals" for x in ("_nk_preflight_ts!", "_nk_adapt_bus_bounds!", "kron_reduce_neutrals")],
        "src/network/simplify.jl" => [x => "each public function of the file" for x in ("_series_decision", "_collapse_switch!")],
        "src/report/render_solution_markdown.jl" => ["_sol_md_voltage" => "reads a finished profile"],
        "src/report/result_tables.jl" => ["bus_voltage_table" => "is a reader of the test above"],
        "src/validation/completeness.jl" => ["_OPTIONAL_FIELDS" => "tests for presence only"],
        "src/validation/device_indexing.jl" => [x => "looks at lengths only" for x in ("_check_device_dimension!",
            "_has_sized_bounds", "_integrity_reports_setpoint_reason")],
        "src/validation/domain_rules.jl" => [x => "domain_rules_check" for x in ("_check_bus_voltage_bounds",
            "_PHASE_NEUTRAL_LIMIT_FIELDS", "_droop_limit_band", "_check_source_voltage_margin")],
        "src/validation/ibr_rules.jl" => ["_declared_droop_window" => solve],
        "src/validation/schema.jl" => ["_KNOWN_FIELDS" => "field names only"],
        "src/validation/solution.jl" => [x => checks for x in ("_bus_voltage_limits", "_solution_checks!", "voltage_zone_summary")],
        "src/validation/solution_inputs.jl" => ["_CASE_LIMITS" => checks],
        "src/validation/spec_conformance.jl" => ["benchmark_readiness_check" => "is a reader of the test above"],
        "ext/BMOPFRecipesBaseExt.jl" => ["f" => "plots a finished table"],
        "ext/BMOPFOpfExt/bus.jl" => [x => solve for x in ("_voltage_limit", "_add_voltage_bounds!", "_add_bus_limit_constraints!")],
        "ext/BMOPFOpfExt/data_utils.jl" => [x => solve for x in ("_MAGNITUDE_CAP_FIELDS", "_MAGNITUDE_LOWER_FIELDS", "_terminal_vmax_to_ground")],
        "ext/BMOPFOpfExt/objectives.jl" => ["_quantity_scale" => solve],
        "ext/BMOPFOpfExt/per_unit.jl" => ["_pu_scale_buses!" => solve],
        "ext/BMOPFOpfExt/unsupplied_islands.jl" => ["_voltage_limited" => solve],
        "ext/BMOPFOpfExt/voltage_floor.jl" => ["_declares_lower_voltage_bound" => solve])
    fields = ("v_min", "v_max", "vpn_min", "vpn_max", "vpp_min", "vpp_max")
    helpers = (:_BUS_VOLTAGE_LIMIT_ARRAYS, :_is_unlimited_entry, :_limits_something)
    mentions(x) = x isa String ? x in fields : x isa Symbol ? x in helpers :
        x isa QuoteNode ? mentions(x.value) : x isa Expr && any(mentions, x.args)
    # The name that a top-level definition binds.
    bound(x) = x isa Symbol ? string(x) : x isa QuoteNode ? bound(x.value) :
        x isa Expr ? bound(x.head === :. ? last(x.args) : first(x.args)) : "?"
    function definitions!(out, x)
        x isa Expr || return out
        if x.head in (:module, :block, :toplevel, :macrocall)
            foreach(y -> definitions!(out, y), x.args)
        elseif mentions(x)
            push!(out, bound(x))
        end
        out
    end
    root = pkgdir(BMOPFTools)
    found = Dict{String,Set{String}}()
    for top in ("src", "ext"), (dir, _, files) in walkdir(joinpath(root, top)), file in files
        endswith(file, ".jl") || continue
        path = joinpath(dir, file)
        names = definitions!(Set{String}(), Meta.parseall(read(path, String)))
        isempty(names) || (found[replace(relpath(path, root), '\\' => '/')] = names)
    end
    @test found == Dict(file => Set(first.(names)) for (file, names) in known)
end

@testset "null in place of a whole voltage limit array is refused everywhere" begin
    # A solved case whose limit is null does not pass its profile.
    solved = parse_bmopf(joinpath(@__DIR__, "data", "numbered_neutral", "two_wire.json"))
    point = Base.CoreLogging.with_logger(() -> solve_opf(solved), Base.CoreLogging.NullLogger())
    @test profile_solution(solved, point).results[:verdict]["status"] == "checks_passed"
    solved["bus"]["l"]["v_max"] = nothing
    @test profile_solution(solved, point).results[:verdict]["status"] == "indeterminate"

    path = joinpath(@__DIR__, "data", "powerio_v08_bmopf.json")
    result = Dict{String,Any}("termination_status" => "LOCALLY_SOLVED", "bus" => Dict{String,Any}(
        id => Dict{String,Any}(string(t) => Dict{String,Any}("vr" => 1.0, "vi" => 0.0, "vm" => 1.0, "va" => 0.0) for t in bus["terminal_names"])
        for (id, bus) in parse_bmopf(path)["bus"]))
    for field in ("v_min", "v_max", "vpn_min", "vpn_max", "vpp_min", "vpp_max"), declares_schema in (true, false)
        net = parse_bmopf(path)
        net["bus"]["secbus"][field] = nothing
        declares_schema || delete!(net, "meta")
        why = "field `$field` is null as a whole. Leave the field out"
        @test_throws why solve_opf(net)
        @test_throws why augment_case(net)
        @test_throws why parse_bmopf(JSON3.write(net); from_string=true)
        for f in (fix_case, to_pmd, kron_reduce_neutrals, simplify_network, merge_series_lines, collapse_closed_switches,
                  remove_dangling_lines, remove_open_switches, n -> bus_voltage_table(n, result))
            @test_throws why f(net)
        end
        found = BMOPFTools.Finding[]
        schema_check(net, found)
        # A check does not throw: `analyze` reports the same Finding, and `profile_solution`
        # says that the limit was not assessed, so its verdict is not a pass.
        append!(found, analyze(net).findings)
        profile = profile_solution(net, result)
        @test any(f -> f.code == "W.SOL.CHECK_UNASSESSED" && occursin("bus 'secbus' $field", string(f.message, f.detail)), profile.findings)
        issues = filter(f -> f.code == "E.SCHEMA.TYPE", found)
        @test length(issues) == 2 && allequal(f.message for f in issues)
        issue = first(issues)
        @test issue.severity == BMOPFTools.ERROR && issue.component_id == "secbus" && occursin(why, issue.message)
    end
end
