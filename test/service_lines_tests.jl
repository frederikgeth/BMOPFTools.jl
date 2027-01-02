# Service lines and their phases (src/analysis/service_lines.jl), and the edit that
# aligns them (ServicePhaseEdit with assign = :loaded_phase). Every expected value is
# read off the drawing of the network below.
using Test, BMOPFTools, JSON3

module ServiceLineFixtures
const ABCN = ["1", "2", "3", "n"]
function code(n)
    lc = Dict{String,Any}()
    for i in 1:n, j in 1:n
        lc["R_series_$(i)_$(j)"] = i == j ? 1e-3 : 1e-4
        lc["X_series_$(i)_$(j)"] = i == j ? 5e-4 : 1e-4
    end
    lc
end
bus!(net, b, tm) = get!(() -> Dict{String,Any}("terminal_names" => copy(tm)), net["bus"], b)
function line!(net, id, a, b; tm=ABCN, len=20.0, lc="c$(length(tm))")
    bus!(net, a, tm); bus!(net, b, tm)
    net["line"][id] = Dict{String,Any}("bus_from" => a, "bus_to" => b, "length" => len, "linecode" => lc,
        "terminal_map_from" => copy(tm), "terminal_map_to" => copy(tm))
end
load!(net, id, b, tm; config="SINGLE_PHASE", p=[1000.0], q=zero(p)) =
    net["load"][id] = Dict{String,Any}("bus" => b, "terminal_map" => tm, "configuration" => config,
        "p_nom" => p, "q_nom" => q)

"""
    s ── j1 ── j2 ── j3        three-phase main
         ├ a (phase 2)   ├ c (three-phase load)   ├ e (two flats, phases 1 and 2)
         └ b (phase 1, two-wire service)          └ f (no customer)
               └ d (phase 3)
"""
function network(; conventions=true)
    net = Dict{String,Any}(k => Dict{String,Any}() for k in ("bus", "line", "load", "switch", "ibr", "generator"))
    conventions && (net["terminal_conventions"] = Dict{String,Any}("phase" => ["1", "2", "3"], "neutral" => ["n"]))
    net["linecode"] = Dict{String,Any}("c$n" => code(n) for n in 2:4)
    bus!(net, "s", ABCN)["perfectly_grounded_terminals"] = ["n"]
    net["voltage_source"] = Dict{String,Any}("grid" => Dict{String,Any}("bus" => "s", "terminal_map" => ["1", "2", "3"],
        "v_magnitude" => fill(230.0, 3), "v_angle" => [0.0, -2pi/3, 2pi/3]))
    for (id, a, b) in (("m1", "s", "j1"), ("m2", "j1", "j2"), ("m3", "j2", "j3"))
        line!(net, id, a, b; len=100.0)
    end
    line!(net, "sa", "j1", "a"); load!(net, "la", "a", ["2", "n"])
    line!(net, "sb", "j1", "b"; tm=["1", "n"]); load!(net, "lb", "b", ["1", "n"])
    line!(net, "sc", "j2", "c"); load!(net, "lc", "c", copy(ABCN); config="WYE", p=fill(500.0, 3))
    line!(net, "sd", "j2", "d"); load!(net, "ld", "d", ["3", "n"])
    line!(net, "se", "j3", "e"); load!(net, "le1", "e", ["1", "n"]); load!(net, "le2", "e", ["2", "n"])
    line!(net, "sf", "j3", "f")
    net
end
end # module

@testset "Service lines and their phases" begin
    F = ServiceLineFixtures
    CODE = "I.PROV.SERVICE_PHASE_MISMATCH"
    report(net) = analyze(net)
    block(r) = r.results[:service_areas]["service_lines"]
    service(r, line) = only(s for s in block(r)["services"] if line in s["lines"])
    match(net, line) = service(report(net), line)["phase_match"]
    flagged(r) = [f for f in r.findings if f.code == CODE]
    align(; kw...) = ServicePhaseEdit(; line_ids=:all, operation=:collapse, assign=:loaded_phase, kw...)
    reasons(mf) = Dict(f.component_id => f.detail["reason"] for f in mf.edit_findings if f.code == "I.SCENARIO.EXCLUDED")

    @testset "the drawing" begin
        r = report(F.network()); d = block(r)
        @test d["status"] == "assessed"
        @test sort([only(s["lines"]) for s in d["services"]]) == ["sa", "sb", "sc", "sd", "se", "sf"]
        @test (d["n_services"], d["n_compared"], d["n_three_phase"], d["n_fewer_phases"]) == (6, 5, 4, 1)
        @test d["by_phase_match"] == Dict("one_phase_used" => 2, "consistent" => 3)
        @test d["by_reason_not_compared"] == Dict("no_customer" => 1)
        a = service(r, "sa")
        @test (a["buses"], a["attached_to"], a["attached_position"]) == (["a"], ["j1"], "junction")
        @test (a["phase_conductors"], a["phases_used"], a["n_customers"]) == (["1", "2", "3"], ["2"], 1)
        @test a["line_length_m"] == 20.0 && a["linecodes"] == ["c4"]
        f = only(flagged(r))
        @test f.severity == BMOPFTools.INFO && f.section == :provenance
        @test f.detail["n_mismatched"] == 2 && f.detail["n_three_phase_services"] == 4
        @test f.detail["all_services_three_phase"] === false
        @test f.detail["by_linecode"] == Dict("c4" => 2)
        @test sort([only(s["lines"]) for s in f.detail["services"]]) == ["sa", "sd"]
        @test JSON3.read(JSON3.write(f.detail))["n_mismatched"] == 2
        @test JSON3.read(JSON3.write(d))["n_services"] == 6
    end

    @testset "silent on matching services" begin
        net = F.network()
        for (l, b) in (("la", "a"), ("ld", "d"))
            F.load!(net, l, b, copy(F.ABCN); config="WYE", p=fill(300.0, 3))
        end
        @test isempty(flagged(report(net)))
    end

    @testset "every service three-phase" begin
        net = F.network()
        F.line!(net, "sb", "j1", "b"); net["bus"]["b"]["terminal_names"] = copy(F.ABCN)
        f = only(flagged(report(net)))
        @test f.detail["all_services_three_phase"] === true && f.detail["n_mismatched"] == 3
    end

    @testset "what counts as a used phase" begin
        zeros_ = F.network()       # a WYE record with power on one phase only
        F.load!(zeros_, "lc", "c", copy(F.ABCN); config="WYE", p=[0.0, 700.0, 0.0])
        @test match(zeros_, "sc") == "one_phase_used"
        empty_ = F.network()       # no power on any phase says nothing about the customer
        F.load!(empty_, "lc", "c", copy(F.ABCN); config="WYE", p=zeros(3))
        @test match(empty_, "sc") == "consistent"
        series = F.network()
        F.load!(series, "lc", "c", copy(F.ABCN); config="WYE", p=[0.0, 700.0, 0.0])
        series["load"]["lc"]["time_series"] = Dict{String,Any}("p_nom" => "profile")
        @test BMOPFTools._used_phases("load", series["load"]["lc"], BMOPFTools._index_roles(series),
                                      series["bus"]["c"]) == ["1", "2", "3"]
        pv = F.network()           # a three-phase inverter needs the three-phase service
        pv["ibr"]["pv"] = Dict{String,Any}("bus" => "a", "topology" => "FOUR_LEG", "terminal_map" => copy(F.ABCN),
            "s_max" => fill(2000.0, 4), "p_max" => 5000.0, "p_min" => 0.0)
        @test match(pv, "sa") == "consistent"
        pair = F.network()         # a single-phase load between two phases
        F.load!(pair, "la", "a", ["1", "2"])
        @test match(pair, "sa") == "one_phase_pair_used"
        two = F.network()          # two phases and the neutral need three conductors
        F.load!(two, "la", "a", ["1", "2", "n"]; config="WYE", p=[500.0, 500.0])
        @test match(two, "sa") == "consistent"
        split = F.network()        # two conductors with one in use are not a three-phase service
        F.line!(split, "sb", "j1", "b"; tm=["1", "2", "n"]); split["bus"]["b"]["terminal_names"] = ["1", "2", "n"]
        @test match(split, "sb") == "consistent"
        unfed = F.network()        # the load is on a phase the service does not have
        F.load!(unfed, "lb", "b", ["2", "n"])
        r = report(unfed)
        @test service(r, "sb")["phase_match"] == "phase_not_on_line"
        @test any(f -> f.code == "W.INT.FLOATING_LOAD_TERMINAL", r.findings)
    end

    @testset "where a service begins" begin
        net = F.network()          # drawn in two pieces
        F.line!(net, "sa", "x", "a"; len=5.0); F.line!(net, "sa0", "j1", "x"; len=15.0)
        s = service(report(net), "sa")
        @test s["lines"] == ["sa", "sa0"] && s["attached_to"] == ["j1"] && s["line_length_m"] == 20.0
        main = F.network()         # a customer on the way: the last span belongs to the main
        F.line!(main, "sa", "x", "a"); F.line!(main, "sa0", "j1", "x"); F.load!(main, "lx", "x", ["1", "n"])
        s = service(report(main), "sa")
        @test s["phase_match"] === nothing && s["reason"] == "end_of_main"
        mv = F.network()           # not low voltage
        mv["voltage_source"]["grid"]["v_magnitude"] = fill(6350.0, 3)
        d = block(report(mv))
        @test (d["status"], d["n_services"]) == ("inapplicable", 0)
        sw = F.network()           # a closed meter switch at the customer
        F.line!(sw, "sa", "j1", "meter"); F.bus!(sw, "a", F.ABCN)
        sw["switch"]["sw"] = Dict{String,Any}("bus_from" => "meter", "bus_to" => "a", "open_switch" => false,
            "terminal_map_from" => copy(F.ABCN), "terminal_map_to" => copy(F.ABCN))
        @test match(sw, "sa") == "one_phase_used"
        sw["switch"]["sw"]["terminal_map_to"] = ["2", "1", "3", "n"]
        @test service(report(sw), "sa")["reason"] == "relabeled_at_end"
    end

    @testset "terminal roles" begin
        @test match(F.network(conventions=false), "sa") == "one_phase_used"     # inferred from "n"
        skipped = service_area_analysis(F.network(), BMOPFTools.Finding[])
        @test skipped["service_lines"]["status"] == "skipped"
        # Terminals 1 to 4 without a declaration: the neutral is unknown, so nothing is compared.
        net = JSON3.read(replace(JSON3.write(F.network(conventions=false)), "\"n\"" => "\"4\""), Dict{String,Any})
        r = report(net)
        @test isempty(flagged(r))
        @test service(r, "sa")["reason"] == "unresolved_phase_conductors"
    end

    @testset "independent of record order" begin
        net = F.network()
        back = Dict{String,Any}(k => v isa Dict ? Dict{String,Any}(reverse(collect(v))) : v for (k, v) in net)
        @test JSON3.write(block(report(net))["services"]) == JSON3.write(block(report(back))["services"])
    end

    @testset "aligning the services clears the Finding" begin
        net = F.network()
        out, mf = apply_scenario(net, align())
        sel = only(mf.edit_selections)
        @test sort(sel["selected"]) == ["sa", "sd"]
        @test Dict(c["line"] => c["phase"] for c in sel["choices"]) == Dict("sa" => "2", "sd" => "3")
        @test out["line"]["sa"]["terminal_map_from"] == ["2", "n"] == out["bus"]["a"]["terminal_names"]
        # No load moves, and the other services stay as they are.
        @test out["load"] == net["load"]
        @test all(out["line"][l] == net["line"][l] for l in ("m1", "m2", "m3", "sb", "sc", "se", "sf"))
        @test isempty(flagged(report(out)))
        again, mf2 = apply_scenario(out, align())
        @test isempty(only(mf2.edit_selections)["selected"])
    end

    @testset "the kept phase is the parent's label" begin
        net = F.network()          # leaf phase 2 hangs on parent phase 3
        net["line"]["sa"]["terminal_map_from"] = ["1", "3", "2", "n"]
        out, _ = apply_scenario(net, align(line_ids=["sa"]))
        @test out["line"]["sa"]["terminal_map_from"] == ["3", "n"]
        @test out["line"]["sa"]["terminal_map_to"] == ["2", "n"]
    end

    @testset "services that cannot be aligned" begin
        net = F.network()
        for id in ("sc", "se", "sf")       # three phases, two phases, no customer
            err = try apply_scenario(net, align(line_ids=[id])); nothing catch e; e end
            @test err isa ArgumentError && occursin("no_single_loaded_phase", err.msg)
        end
        @test_throws ArgumentError apply_scenario(net,
            ServicePhaseEdit(line_ids=:all, operation=:rephase, assign=:loaded_phase))
        F.line!(net, "sa", "x", "a"; len=5.0); F.line!(net, "sa0", "j1", "x"; len=15.0)
        out, mf = apply_scenario(net, align())
        @test only(mf.edit_selections)["selected"] == ["sd"]
        @test reasons(mf) == Dict("sa" => "service_in_segments")
        # Another linecode marks another line: only the last one is the service.
        net["linecode"]["main"] = F.code(4); net["line"]["sa0"]["linecode"] = "main"
        last_, mfl = apply_scenario(net, align())
        @test only(mfl.edit_selections)["selected"] |> sort == ["sa", "sd"]
        @test last_["line"]["sa0"] == net["line"]["sa0"]
        net["line"]["sa0"]["linecode"] = "c4"
        merged = simplify_network(net)
        done, _ = apply_scenario(merged, align())
        @test isempty(flagged(report(done)))
    end
end
