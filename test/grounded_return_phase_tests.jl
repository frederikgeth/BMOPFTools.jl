# A bus with a conductor neutral `n` and the perfectly grounded return `n_ref` has three
# phases. Nothing connects to `n_ref` here, so the same feeder without it is the same
# circuit: it gives the expected termination, objective and voltages of every solve
# below. The limited quantity itself is computed from the solved phasors, here.

const GR_FOUR = ["a", "b", "c", "n"]
# As SOLVER_TIGHT, but with tolerances that a model in volts can reach: a squared voltage
# of 5e4 V² is rounded at about 1e-11, which is the tolerance of SOLVER_TIGHT.
const GR_SOLVER = (SOLVER_TIGHT..., "tol" => 1e-8, "constr_viol_tol" => 1e-8)
# Objectives and voltages of two solves of one circuit. Both converge to GR_SOLVER, so
# what is left is the solver's error at a limit that binds, scaled by its multiplier.
const GR_SAME_RTOL = 1e-6
# A limit that binds holds to the same accuracy.
const GR_AT_LIMIT_RTOL = 1e-6

function gr_feeder(names; gcost=2.0, p_max=8e3, limits=Dict{String,Any}(), grounded=intersect(names, ["n_ref"]))
    z = Dict{String,Any}("$(p)_series_$(i)_$i" => x for (p, x) in (("R", 0.3), ("X", 0.1)) for i in 1:4)
    wye = Dict{String,Any}("bus" => "r", "terminal_map" => GR_FOUR, "configuration" => "WYE")
    Dict{String,Any}(
        "bus" => Dict{String,Any}(
            "s" => Dict{String,Any}("terminal_names" => GR_FOUR, "perfectly_grounded_terminals" => ["n"]),
            "r" => merge(Dict{String,Any}("terminal_names" => names,
                "perfectly_grounded_terminals" => collect(String, grounded)), limits)),
        "voltage_source" => Dict{String,Any}("vs" => Dict{String,Any}("bus" => "s",
            "terminal_map" => ["a", "b", "c"], "v_magnitude" => fill(230.0, 3),
            "v_angle" => [0.0, -2pi / 3, 2pi / 3], "cost" => fill(1.0, 3))),
        "line" => Dict{String,Any}("l" => merge(z, Dict{String,Any}("bus_from" => "s", "bus_to" => "r",
            "terminal_map_from" => GR_FOUR, "terminal_map_to" => GR_FOUR))),
        "load" => Dict{String,Any}("d" => merge(wye, Dict{String,Any}(
            "p_nom" => [6e3, 3e3, 2e3], "q_nom" => [1e3, 5e2, 0.0]))),
        "generator" => Dict{String,Any}("g" => merge(wye, Dict{String,Any}("p_min" => zeros(3),
            "p_max" => fill(p_max, 3), "q_min" => zeros(3), "q_max" => zeros(3), "cost" => fill(gcost, 3)))))
end

gr_solve(net; kw...) = solve_opf(net;
    optimizer=optimizer_with_attributes(Ipopt.Optimizer, GR_SOLVER...), kw...)

# The limited quantities of bus `r`, from the solved phasors and their definitions. Phase
# and pair quantities are keyed by terminal, so no array order enters.
function gr_quantities(result)
    V = Dict(t => complex(v["vr"], v["vi"]) for (t, v) in result["bus"]["r"])
    U = Dict(t => V[t] - V["n"] for t in ("a", "b", "c"))
    a = cis(2pi / 3)
    zero_, pos, neg = (abs(U["a"] + k * U["b"] + k^2 * U["c"]) / 3 for k in (1, a, a^2))
    rate(m) = (mean = sum(m) / 3; maximum(abs.(m .- mean)) / mean)
    pairs = (("a", "b"), ("a", "c"), ("b", "c"))
    Dict{String,Any}("v" => Dict(t => abs(V[t]) for t in keys(U)), "vpn" => Dict(t => abs(U[t]) for t in keys(U)),
        "vpp" => Dict(Set(p) => abs(V[p[1]] - V[p[2]]) for p in pairs),
        "vpos" => pos, "vneg" => neg, "vzero" => zero_, "vuf" => neg / pos, "vn" => abs(V["n"]),
        "lvur" => rate([abs(V[i] - V[j]) for (i, j) in pairs]), "pvur" => rate([abs(U[t]) for t in ("a", "b", "c")]))
end

# The array of a per-phase or per-pair field for the phases in the order `phases`.
gr_array(x::Real, _) = x
gr_array(x::Dict{String,Float64}, phases) = [x[t] for t in phases]
gr_array(x::Dict{Set{String},Float64}, phases) =
    [x[Set((phases[i], phases[j]))] for i in eachindex(phases) for j in i+1:length(phases)]
gr_phases(names) = [t for t in names if t in ("a", "b", "c")]

gr_volts(result) = [complex(result["bus"][b][t]["vr"], result["bus"][b][t]["vi"]) for b in ("s", "r") for t in GR_FOUR]

# A limit 0.3 % to 2 % past the value without limits, different for each phase and pair.
gr_shift(x::Real, s) = x * (1 + s)
gr_shift(x::Dict, s) = Dict(k => v * (1 + s * i / 3) for (i, (k, v)) in enumerate(sort(collect(x); by=p -> join(sort(collect(p[1]))))))

@testset "limits are the same with and without n_ref" begin
    orders = (["a", "b", "c", "n", "n_ref"], ["a", "b", "c", "n_ref", "n"], ["c", "n_ref", "a", "n", "b"])
    # A dear generator at the far end leaves the voltages low; a cheap one raises them.
    fields = [("v_min", 2.0, 0.01), ("v_max", 0.5, -0.01), ("vpn_min", 2.0, 0.01), ("vpn_max", 0.5, -0.01),
        ("vpp_min", 2.0, 0.01), ("vpp_max", 0.5, -0.01), ("vpos_min", 2.0, 0.01), ("vpos_max", 0.5, -0.01),
        ("vneg_max", 2.0, -0.4), ("vzero_max", 2.0, -0.4), ("vuf_max", 2.0, -0.4),
        ("lvur_max", 2.0, -0.4), ("pvur_max", 2.0, -0.4), ("vn_max", 2.0, -0.4)]
    free = Dict(c => gr_solve(gr_feeder(GR_FOUR; gcost=c)) for c in (0.5, 2.0))
    fixed = gr_solve(gr_feeder(GR_FOUR; p_max=0.0))
    for (field, gcost, shift) in fields
        key = first(split(field, "_"))
        binding = gr_shift(gr_quantities(free[gcost])[key], shift)
        # Without a generator the voltages are those of the load alone, outside this limit.
        impossible = gr_shift(gr_quantities(fixed)[key], endswith(field, "_min") ? 0.01 : -0.01)
        @testset "$field, per_unit=$per_unit" for per_unit in (true, false)
            want = gr_solve(gr_feeder(GR_FOUR; gcost, limits=Dict{String,Any}(
                field => gr_array(binding, GR_FOUR[1:3]))); per_unit)
            @test want["termination_status"] in SOLVED_STATUSES
            # The limit matters: it costs something.
            @test want["objective"] > free[gcost]["objective"] + 1e-4 * abs(free[gcost]["objective"])
            for names in orders
                limits = Dict{String,Any}(field => gr_array(binding, gr_phases(names)))
                got = gr_solve(gr_feeder(names; gcost, limits); per_unit)
                @test got["termination_status"] == want["termination_status"]
                @test got["objective"] ≈ want["objective"] rtol = GR_SAME_RTOL
                @test gr_volts(got) ≈ gr_volts(want) rtol = GR_SAME_RTOL
                value = gr_quantities(got)[key]
                margins = value isa Real ? [binding - value] : [binding[k] - value[k] for k in keys(value)]
                endswith(field, "_min") || (margins = -margins)
                scale = value isa Real ? value : maximum(values(value))
                @test maximum(margins) ≈ 0.0 atol = GR_AT_LIMIT_RTOL * scale
                no = gr_solve(gr_feeder(names; p_max=0.0, limits=Dict{String,Any}(
                    field => gr_array(impossible, gr_phases(names)))); per_unit)
                @test no["termination_status"] == "LOCALLY_INFEASIBLE"
            end
        end
    end
    # The angle window, with the nominal angles listed per phase.
    angles = Dict("a" => 0.0, "b" => -2pi / 3, "c" => 2pi / 3)
    for per_unit in (true, false)
        window(names) = Dict{String,Any}("va_nom" => gr_array(angles, gr_phases(names)),
            "va_diff_min" => -1e-3, "va_diff_max" => 1e-3)
        want = gr_solve(gr_feeder(GR_FOUR; limits=window(GR_FOUR)); per_unit)
        @test want["termination_status"] in SOLVED_STATUSES
        @test want["objective"] > free[2.0]["objective"]
        for names in orders
            got = gr_solve(gr_feeder(names; limits=window(names)); per_unit)
            @test got["objective"] ≈ want["objective"] rtol = GR_SAME_RTOL
            @test gr_solve(gr_feeder(names; p_max=0.0, limits=window(names)); per_unit)["termination_status"] ==
                  "LOCALLY_INFEASIBLE"
        end
    end
end

gr_codes(net) = [(f.code, f.component_id) for f in analyze(net).findings]
gr_mismatched(net) = sort!([f.detail["field"] for f in analyze(net).findings if f.code == "W.INT.DIM_MISMATCH"])

@testset "arrays with an entry for n_ref" begin
    # As `solve_opf` read them before: every terminal but the first of `n` and `n_ref`.
    cases = ((["a", "b", "c", "n", "n_ref"], ["a", "b", "c", "x"]), (["a", "b", "c", "n_ref", "n"], ["a", "b", "c", "x"]),
        (["a", "x0", "b", "n_ref", "c"], ["a", "b", "x", "c"]))
    value = Dict("a" => 1.0, "b" => 2.0, "c" => 3.0)
    for (listed, old) in cases
        names = replace(listed, "x0" => "n")
        fill_(f, extra) = f === :pair ?
            [("x" in (old[i], old[j])) ? extra : 10value[old[i]] + value[old[j]] for i in 1:4 for j in i+1:4] :
            [t == "x" ? extra : value[t] for t in old]
        for (field, kind) in (("v_min", :phase), ("v_max", :phase), ("vpn_min", :phase), ("vpn_max", :phase),
                              ("vpp_min", :pair), ("vpp_max", :pair), ("va_nom", :phase))
            per_phase = kind === :pair ? [12.0, 13.0, 23.0] : [1.0, 2.0, 3.0]
            lower = endswith(field, "_min")
            none = field == "va_nom" ? (0.0, 7.0) : lower ? (-Inf, nothing, 0.0) : (Inf, nothing)
            for extra in none
                net = gr_feeder(names; limits=Dict{String,Any}(field => fill_(kind, extra)))
                kept = deepcopy(net)
                @test BMOPFTools._null_to_no_limit(net)["bus"]["r"][field] == per_phase
                @test isequal(net, kept)                         # the case itself is not changed
                @test !("W.INT.DIM_MISMATCH" in first.(gr_codes(net)))
            end
            field == "va_nom" && continue
            for extra in (lower ? (Inf, 5.0, NaN) : (-Inf, 0.0, 5.0, NaN))
                net = gr_feeder(names; limits=Dict{String,Any}(field => fill_(kind, extra)))
                @test isequal(BMOPFTools._null_to_no_limit(net), net)
            end
        end
    end

    # Both forms solve alike, and a limit for `n_ref` is refused by name.
    names = ["a", "b", "c", "n_ref", "n"]
    three = Dict{String,Any}("v_min" => fill(200.0, 3), "vpn_max" => fill(240.0, 3), "vpp_max" => fill(415.0, 3))
    four = Dict{String,Any}("v_min" => [200.0, 200, 200, -Inf], "vpn_max" => [240.0, 240, 240, Inf],
        "vpp_max" => [415.0, 415, Inf, 415, Inf, Inf])
    want = gr_solve(gr_feeder(names; limits=three))
    @test want["termination_status"] in SOLVED_STATUSES
    for solve in (gr_solve, solve_feasibility_opf)
        @test solve(gr_feeder(names; limits=four))["objective"] ≈ solve(gr_feeder(names; limits=three))["objective"] rtol = GR_SAME_RTOL
    end
    @test isempty(gr_mismatched(gr_feeder(names; limits=three))) && isempty(gr_mismatched(gr_feeder(names; limits=four)))
    for (field, v, named) in (("v_max", [250.0, 250, 250, 250], "n."), ("vpn_min", [200.0, 200, 200, 1], "n."),
                              ("vpp_max", [500.0, 500, Inf, 500, 200, Inf], "b-n."))
        net = gr_feeder(names; limits=Dict{String,Any}(field => v))
        for solve in (gr_solve, solve_feasibility_opf)
            err = try solve(net); nothing catch e; sprint(showerror, e) end
            @test err !== nothing && occursin("$field takes no limit for $named", err)
        end
        @test gr_mismatched(net) == [field]
        f = only(f for f in analyze(net).findings if f.code == "W.INT.DIM_MISMATCH")
        @test f.detail["reason"] == "limit_on_grounded_return" && f.detail["expected_lengths"] == [3]
    end
    # Any other length has the message it had.
    err = try gr_solve(gr_feeder(names; limits=Dict{String,Any}("v_max" => fill(250.0, 5)))) catch e; sprint(showerror, e) end
    @test occursin("length 3, got length 5", err) && !occursin("n_ref", err)

    # A file keeps its entries, so its fingerprint does not change when it is read.
    mktempdir() do dir
        path = joinpath(dir, "case.json")
        write_bmopf(gr_feeder(names; limits=four), path)
        @test length(parse_bmopf(path)["bus"]["r"]["vpp_max"]) == 6
        @test gr_solve(parse_bmopf(path))["objective"] ≈ want["objective"] rtol = GR_SAME_RTOL
    end
end

@testset "n_ref that is not a separate grounded return" begin
    # Not grounded: a second neutral conductor. It is not taken for a grounded return, so
    # the bus has no three phases and its limits need the fourth entry, as before.
    names = ["a", "b", "c", "n", "n_ref"]
    floating = gr_feeder(names; grounded=String[], limits=Dict{String,Any}("vuf_max" => 0.01))
    roles = BMOPFTools._terminal_roles(floating)
    @test BMOPFTools._sequence_phase_terminals(roles, floating["bus"]["r"]) == ["a", "b", "c", "n_ref"]
    floating["terminal_conventions"] = Dict{String,Any}("phase" => ["a", "b", "c"], "neutral" => ["n", "n_ref"],
        "earth" => String[])
    codes = gr_codes(floating)
    @test ("W.CONV.MULTIPLE_NEUTRALS", "r") in codes && ("W.DOM.BUS_LIMIT_NOT_APPLICABLE", "r") in codes
    # The control for the first test set: with four phases the OPF skips the limit, so this
    # one, infeasible on a three-phase bus, does not stop the solve.
    unmet(grounded) = gr_solve(gr_feeder(names; grounded, p_max=0.0, limits=Dict{String,Any}("vuf_max" => 1e-4)))
    @test unmet(String[])["termination_status"] in SOLVED_STATUSES
    @test unmet(["n_ref"])["termination_status"] == "LOCALLY_INFEASIBLE"
    err = try gr_solve(gr_feeder(names; grounded=String[], limits=Dict{String,Any}("v_max" => fill(250.0, 3)))) catch e; sprint(showerror, e) end
    @test occursin("length 4, got length 3", err)

    # The only neutral of the bus: it stays the neutral.
    only_ref = Dict{String,Any}("terminal_names" => ["a", "b", "c", "n_ref"], "perfectly_grounded_terminals" => ["n_ref"])
    @test BMOPFTools._neutral_terminal(only_ref) == "n_ref"
    @test BMOPFTools._bus_phase_terminals(roles, only_ref, "n_ref") == ["a", "b", "c"]

    # Declared a phase: it stays one.
    phase = BMOPFTools.TerminalRoles(Set(["a", "b", "c", "n_ref"]), Set(["n"]), Set{String}(), false)
    bus = gr_feeder(names)["bus"]["r"]
    @test BMOPFTools._sequence_phase_terminals(phase, bus) == ["a", "b", "c", "n_ref"]
end

@testset "readers of a bus with n and n_ref" begin
    limits = Dict{String,Any}("v_min" => [200.0, 201, 202], "v_max" => [250.0, 251, 252], "vpn_max" => [240.0, 241, 242],
        "vpp_max" => [412.0, 413, 423], "vuf_max" => 0.03)
    for names in (["a", "b", "c", "n", "n_ref"], ["a", "b", "c", "n_ref", "n"])
        net = gr_feeder(names; limits)
        bus = net["bus"]["r"]
        @test BMOPFTools._neutral_terminal(bus) == "n"
        result = gr_solve(net)
        table = bus_voltage_table(net, result)
        rows = [k for k in eachindex(table.bus) if table.bus[k] == "r"]
        @test isequal([(table.terminal[k], table.v_min[k], table.vpn_max[k]) for k in rows if table.role[k] == "phase"],
            [("a", 200.0, 240.0), ("b", 201.0, 241.0), ("c", 202.0, 242.0)])
        @test [(e.flavour, e.label, e.ub) for e in BMOPFTools._bus_voltage_limits(net)] ==
            [("v", "a", 250.0), ("v", "b", 251.0), ("v", "c", 252.0), ("vpn", "a", 240.0), ("vpn", "b", 241.0),
             ("vpn", "c", 242.0), ("vpp", "a-b", 412.0), ("vpp", "a-c", 413.0), ("vpp", "b-c", 423.0)]
        @test BMOPFTools._declared_droop_window(net, "r", "c", "a") == (0.0, 413.0)
        @test BMOPFTools._declared_droop_window(net, "r", "c", nothing) == (202.0, 252.0)
        tables = BMOPFTools.NetworkTables(net)
        r = findfirst(==("r"), tables.bus.id)
        @test [tables.node.terminal[k] for k in BMOPFTools.phase_nodes(tables, r)] == ["a", "b", "c"]
        report = analyze(net)
        @test report.results[:inventory]["bus"]["by_n_phases"] == Dict(3 => 2)
        # None of the Findings that took `n_ref` for a phase.
        @test isempty(intersect(first.(gr_codes(net)), ["W.DOM.BUS_LIMIT_NOT_APPLICABLE", "W.INT.DIM_MISMATCH",
            "I.OPS.UNLOADED_PHASE", "W.PROV.INAPPLICABLE_VOLTAGE_BOUNDS"]))
        # The solution check judges the sequence limit: a limit below the solved ratio is violated.
        ratio = gr_quantities(result)["vuf"]
        codes(u) = [f.code for f in profile_solution(merge(net, Dict("bus" => merge(net["bus"],
            Dict("r" => merge(bus, Dict("vuf_max" => u)))))), result).findings if f.component_id == "r"]
        @test "E.SOL.VOLT_VIOLATION" in codes(ratio / 2) && !("E.SOL.VOLT_VIOLATION" in codes(2ratio))
        @test !("W.SOL.LIMIT_UNASSESSED" in codes(ratio / 2))
    end
end

@testset "imported and augmented cases" begin
    dir = joinpath(@__DIR__, "data", "pf_comparison")
    for (deck, bus) in (("pf_yd_xfmr.dss", "hv"), ("pf_3ph_line.dss", "src"))
        net = from_dss(joinpath(dir, deck))
        @test issubset(["n", "n_ref"], net["bus"][bus]["terminal_names"])
        plain = gr_solve(net)
        # Wide limits, so the solution is that of the deck.
        merge!(net["bus"][bus], Dict{String,Any}("v_max" => fill(9e5, 3), "vpn_max" => fill(9e5, 3), "vpp_max" => fill(9e5, 3)))
        limited = gr_solve(net)
        @test limited["termination_status"] in SOLVED_STATUSES
        @test limited["bus"][bus]["a"]["vm"] ≈ plain["bus"][bus]["a"]["vm"] rtol = GR_SAME_RTOL
        @test isempty(gr_mismatched(net))
    end

    augmented, _ = augment_case(from_dss(joinpath(dir, "pf_yd_xfmr.dss")))
    with_both = [id for (id, b) in augmented["bus"] if issubset(["n", "n_ref"], b["terminal_names"])]
    @test !isempty(with_both)
    for id in with_both, (field, _) in BMOPFTools._BUS_VOLTAGE_LIMIT_ARRAYS
        @test length(get(augmented["bus"][id], field, zeros(3))) == 3
    end
    mktempdir() do dir
        path = joinpath(dir, "augmented.json")
        write_bmopf(augmented, path)
        read_back = parse_bmopf(path)
        @test isempty(gr_mismatched(read_back))
        @test gr_solve(read_back)["termination_status"] == gr_solve(augmented)["termination_status"]
    end
end
