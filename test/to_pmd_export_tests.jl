# Fields that `to_pmd` writes for load voltage dependence, system frequency,
# voltage bases and the vector group. The expected values are the field
# definitions of PowerModelsDistribution's ENGINEERING model; whether PMD then
# solves to the right voltages is tested in to_pmd_solve_tests.jl.

_pmd_export_net(load; extra=Dict{String,Any}()) = merge(Dict{String,Any}(
    "bus" => Dict{String,Any}("b" => Dict{String,Any}(
        "terminal_names" => ["a", "b", "c", "n"], "perfectly_grounded_terminals" => ["n"])),
    "voltage_source" => Dict{String,Any}("vs" => Dict{String,Any}(
        "bus" => "b", "terminal_map" => ["a", "b", "c"],
        "v_magnitude" => [230.0, 231.0, 229.0], "v_angle" => [0.0, -2pi / 3, 2pi / 3])),
    "load" => Dict{String,Any}("l" => merge(Dict{String,Any}(
        "bus" => "b", "terminal_map" => ["a", "b", "c", "n"], "configuration" => "WYE",
        "p_nom" => [1e3, 2e3, 3e3], "q_nom" => [100.0, 200.0, 300.0]), load))), extra)

_pmd_export_load(; kw...) =
    to_pmd(_pmd_export_net(Dict{String,Any}(String(k) => v for (k, v) in kw)))["load"]["l"]

@testset "load model" begin
    absent = _pmd_export_load()
    @test absent["model"] == "POWER"
    @test absent["vm_nom"] == 1.0          # unused by PMD, which still reads it
    @test _pmd_export_load(model="constant_power", v_nom=240.0)["vm_nom"] == 240.0

    for (bmopf, pmd) in ("constant_current" => "CURRENT", "constant_impedance" => "IMPEDANCE")
        for v_nom in (240.0, [240.0], fill(240.0, 3))
            l = _pmd_export_load(model=bmopf, v_nom=v_nom)
            @test l["model"] == pmd
            @test l["vm_nom"] == 240.0
            @test l["pd_nom"] == [1e3, 2e3, 3e3]
        end
    end

    # PMD's order is impedance, current, power; active before reactive; cutoff last.
    zip = _pmd_export_load(model="zip", v_nom=240.0, alpha_z=fill(0.2, 3), alpha_i=fill(0.3, 3),
        alpha_p=fill(0.5, 3), beta_z=fill(0.6, 3), beta_i=fill(0.1, 3), beta_p=fill(0.3, 3))
    @test zip["model"] == "ZIP"
    @test zip["zipv"] == [0.2, 0.3, 0.5, 0.6, 0.1, 0.3, 0.0]

    exponent(p, q) = _pmd_export_load(model="exponential", v_nom=240.0, gamma_p=p, gamma_q=q)
    @test exponent(0.0, 0.0)["model"] == "POWER"
    @test exponent(1.0, 1.0)["model"] == "CURRENT"
    @test exponent(fill(2.0, 3), fill(2.0, 3))["model"] == "IMPEDANCE"
    @test exponent(0.0, 2.0)["zipv"] == [0, 0, 1, 1, 0, 0, 0]
    general = @test_logs (:warn, r"eng2math_passthrough") match_mode = :any exponent([0.8, 0.9, 1.0], 3.0)
    @test general["model"] == "EXPONENTIAL"
    @test general["pd_exp"] == general["alpha"] == [0.8, 0.9, 1.0]
    @test general["qd_exp"] == general["beta"] == fill(3.0, 3)

    # What one PMD load cannot hold is refused, never exported as constant power.
    @test_throws "`v_nom` differs" _pmd_export_load(model="constant_current", v_nom=[230.0, 240.0, 240.0])
    @test_throws "`alpha_z/i/p` differs" _pmd_export_load(model="zip", v_nom=240.0,
        alpha_z=[1.0, 0.0, 0.0], alpha_i=zeros(3), alpha_p=[0.0, 1.0, 1.0])
    @test_throws "negative exponent" exponent(-0.5, 1.0)
    @test_throws "requires v_nom" _pmd_export_load(model="constant_impedance")
    @test_throws "has model \"CONSTANT_POWER\"" _pmd_export_load(model="CONSTANT_POWER")
    # An unequal v_nom does not matter to a constant-power load.
    @test _pmd_export_load(model="constant_power", v_nom=[230.0, 240.0, 240.0])["model"] == "POWER"

    # A `_pmd` model stands only for a load that states none itself.
    extra = Dict{String,Any}("model" => "IMPEDANCE", "vm_nom" => 250.0)
    @test _pmd_export_load(_pmd=extra)["model"] == "IMPEDANCE"
    @test _pmd_export_load(_pmd=extra, model="constant_current", v_nom=240.0)["model"] == "CURRENT"
end

@testset "base frequency and voltage bases" begin
    net = _pmd_export_net(Dict{String,Any}())
    base(net; kw...) = to_pmd(net; kw...)["settings"]["base_frequency"]
    @test base(net) == 50.0
    at60 = merge(net, Dict{String,Any}("meta" => Dict{String,Any}("frequency" => 60)))
    @test base(at60) === 60.0
    @test base(at60; frequency=50) === 50.0
    @test_throws "`meta.frequency` is 0" base(merge(net, Dict{String,Any}("meta" => Dict{String,Any}("frequency" => 0))))
    @test_throws "the `frequency` keyword" base(net; frequency=-50)

    # Phase to ground, at the source bus.
    @test to_pmd(net)["settings"]["vbases_default"] == Dict("b" => 231.0)
    delete!(net, "voltage_source")
    @test isempty(to_pmd(net)["settings"]["vbases_default"])
end

@testset "single coil between two phases keeps one tap" begin
    unit = Dict{String,Any}("bus_from" => "b", "bus_to" => "b", "terminal_map_from" => ["a", "b"],
        "terminal_map_to" => ["a", "n"], "v_nom_from" => 400.0, "v_nom_to" => 230.0,
        "s_rating" => 1e4, "tap" => 1.05)
    net = _pmd_export_net(Dict{String,Any}(); extra=Dict{String,Any}(
        "transformer" => Dict{String,Any}("single_phase" => Dict{String,Any}("t" => unit))))
    t = to_pmd(net)["transformer"]["t"]
    @test t["tm_set"] == [[1.05], [1.0]]
    @test t["vm_nom"] == [400.0, 230.0]
    @test t["polarity"] == [1, 1]
end

@testset "line shunts in PMD's units" begin
    # PMD's transform gives 2π f value length / 1e9 siemens, so a capacitance of
    # 300 nF/m must come out as 300 at any frequency, and B = 2π f C as well.
    nF, f = 300.0, 60
    B = 2pi * f * nF * 1e-9
    code = Dict{String,Any}("R_series_1_1" => 1e-3, "X_series_1_1" => 2e-3, "R_series_2_2" => 1e-3,
        "X_series_2_2" => 2e-3, "B_from_1_1" => B, "B_to_2_2" => 2B, "G_from_1_1" => B / 10)
    line(extra) = merge(Dict{String,Any}("bus_from" => "b", "bus_to" => "b",
        "terminal_map_from" => ["a", "b"], "terminal_map_to" => ["a", "b"]), extra)
    net = _pmd_export_net(Dict{String,Any}(); extra=Dict{String,Any}(
        "meta" => Dict{String,Any}("frequency" => f), "linecode" => Dict{String,Any}("c" => code),
        "line" => Dict{String,Any}("coded" => line(Dict{String,Any}("linecode" => "c", "length" => 50.0)),
                                   "inline" => line(code))))
    eng = to_pmd(net)
    for record in (eng["linecode"]["c"], eng["line"]["inline"])
        # Entries absent in BMOPF are zero, and every matrix has the size of the line.
        @test record["b_fr"] ≈ [nF 0; 0 0]
        @test record["b_to"] ≈ [0 0; 0 2nF]
        @test record["g_fr"] ≈ [nF/10 0; 0 0]
        @test iszero(record["g_to"]) && size(record["g_to"]) == (2, 2)
        @test record["rs"] == [1e-3 0; 0 1e-3]
    end
    @test !any(key -> haskey(eng["line"]["coded"], key), ("b_fr", "g_fr", "rs"))
    # The export holds at its own frequency: B is the given quantity, not C.
    @test to_pmd(net; frequency=50)["linecode"]["c"]["b_fr"][1, 1] ≈ nF * 60 / 50
end

@testset "source neutral and bus grounding" begin
    net = _pmd_export_net(Dict{String,Any}())
    bus = net["bus"]["b"]
    source = net["voltage_source"]["vs"]
    @test to_pmd(net)["voltage_source"]["vs"]["connections"] == [1, 2, 3, 4]
    # A source that lists its neutral first, on a bus that does not ground it.
    delete!(bus, "perfectly_grounded_terminals")
    merge!(source, Dict{String,Any}("terminal_map" => ["n", "b", "c", "a"],
        "v_magnitude" => [0.0, 231.0, 229.0, 230.0], "v_angle" => [0.0, -2pi / 3, 2pi / 3, 0.0]))
    merge!(bus, Dict{String,Any}("v_min" => [200.0, nothing, 202.0], "v_max" => [250.0, 251.0, 252.0]))
    eng = to_pmd(net)
    @test eng["voltage_source"]["vs"]["connections"] == [2, 3, 1, 4]
    @test eng["voltage_source"]["vs"]["vm"] == [231.0, 229.0, 230.0, 0.0]
    @test eng["voltage_source"]["vs"]["va"] ≈ [-120.0, 120.0, 0.0, 0.0]
    # PMD matches the source to its bus by position.
    @test eng["bus"]["b"]["terminals"] == [2, 3, 1, 4]
    @test eng["bus"]["b"]["vm_lb"] == [0.0, 202.0, 200.0, 0.0]
    @test eng["bus"]["b"]["vm_ub"] == [251.0, 252.0, 250.0, Inf]
    @test eng["bus"]["b"]["grounded"] == [4]
    @test eng["bus"]["b"]["rg"] == eng["bus"]["b"]["xg"] == [0.0]
    source["v_magnitude"][1] = 5.0
    @test_throws "holds its neutral at 5.0 V" to_pmd(net)
    source["v_magnitude"][1] = 0.0

    # A bus without a source or ground gets the empty lists PMD reads.
    net["bus"]["far"] = Dict{String,Any}("terminal_names" => ["a", "n"])
    far = to_pmd(net)["bus"]["far"]
    @test far["terminals"] == [1, 4]
    @test isempty(far["grounded"]) && isempty(far["rg"]) && isempty(far["xg"])
end

@testset "the network is not changed" begin
    # `_pmd` extras reach the fields that the export completes afterwards.
    net = _pmd_export_net(Dict{String,Any}())
    bus = net["bus"]["b"]
    bus["terminal_names"] = ["a", "b", "c"]
    delete!(bus, "perfectly_grounded_terminals")
    bus["_pmd"] = Dict{String,Any}("grounded" => Int[], "rg" => Int[], "xg" => Int[],
        "vm_lb" => [200.0, 200.0, 200.0], "vm_ub" => [250.0, 250.0, 250.0])
    source = net["voltage_source"]["vs"]
    source["_pmd"] = Dict{String,Any}("vm" => Any[230, 230, 230], "va" => Any[0, -120, 120], "connections" => [1, 2, 3])
    delete!(source, "v_magnitude"); delete!(source, "v_angle")
    net["load"]["l"]["terminal_map"] = ["a", "b", "c"]
    net["load"]["l"]["configuration"] = "DELTA"
    net["linecode"] = Dict{String,Any}("c" => Dict{String,Any}("R_series_1_1" => 1e-3, "R_series_2_2" => 1e-3,
        "_pmd" => Dict{String,Any}("xs" => fill(2e-3, 1, 1), "b_fr" => fill(3.0, 1, 1))))
    net["transformer"] = Dict{String,Any}("wye_delta" => Dict{String,Any}("t" => Dict{String,Any}(
        "bus_from" => "b", "bus_to" => "b", "terminal_map_from" => ["a", "b", "c", "n"],
        "terminal_map_to" => ["a", "b", "c"], "v_nom_from" => 400.0, "v_nom_to" => 400.0, "s_rating" => 1e4,
        "_pmd" => Dict{String,Any}("tm_set" => [[1.0, 1.0, 1.0], [1.0, 1.0, 1.0]]))))
    before = deepcopy(net)
    eng = to_pmd(net)
    @test isequal(net, before)
    @test eng["bus"]["b"]["terminals"] == [1, 2, 3, 4]
    @test eng["bus"]["b"]["grounded"] == [4]
    @test eng["bus"]["b"]["rg"] == eng["bus"]["b"]["xg"] == [0.0]
    @test eng["bus"]["b"]["vm_lb"] == [200, 200, 200, 0]
    @test eng["bus"]["b"]["vm_ub"] == [250, 250, 250, Inf]
    @test eng["voltage_source"]["vs"]["vm"] == [230, 230, 230, 0]
    @test eng["voltage_source"]["vs"]["connections"] == [1, 2, 3, 4]
    @test eng["linecode"]["c"]["b_fr"] == [3.0 0.0; 0.0 0.0]
    # Changing the extras of the export does not reach the network either.
    eng["transformer"]["t"]["tm_set"][1][1] = 2.0
    @test isequal(net, before)

    # `grounded` alone is a solid ground; an impedance list must match it.
    bus["_pmd"] = Dict{String,Any}("grounded" => [3])
    eng = to_pmd(net)
    @test eng["bus"]["b"]["grounded"] == [3, 4]
    @test eng["bus"]["b"]["rg"] == eng["bus"]["b"]["xg"] == [0.0, 0.0]
    bus["_pmd"] = Dict{String,Any}("grounded" => [3], "rg" => [5.0])
    @test to_pmd(net)["bus"]["b"]["rg"] == [5.0, 0.0]
    bus["_pmd"]["xg"] = [1.0, 2.0]
    @test_throws "has 1 entries in `grounded` of `_pmd`, but 2 in `xg`" to_pmd(net)
end

@testset "terminal numbers per bus" begin
    # One element of every kind between buses whose neutrals have different names.
    names = Dict("s" => ["a", "b", "c", "n_ref"],           # the return is the only neutral
                 "m" => ["a", "b", "c", "n", "n_ref"],      # next to a conductor neutral
                 "d" => ["a", "b", "c", "star"])            # a declared name
    map3(bus, neutral) = Dict{String,Any}("bus" => bus, "terminal_map" => ["a", "b", "c", neutral])
    branch(from, nf, to, nt) = Dict{String,Any}("bus_from" => from, "bus_to" => to,
        "terminal_map_from" => ["a", "b", "c", nf], "terminal_map_to" => ["a", "b", "c", nt])
    net = Dict{String,Any}(
        "terminal_conventions" => Dict{String,Any}("phase" => ["a", "b", "c"],
            "neutral" => ["n", "n_ref", "star"], "earth" => String[]),
        "bus" => Dict{String,Any}(id => Dict{String,Any}("terminal_names" => t,
            "perfectly_grounded_terminals" => intersect(t, ["n_ref"])) for (id, t) in names),
        "voltage_source" => Dict{String,Any}("vs" => merge(map3("s", "n_ref"),
            Dict{String,Any}("v_magnitude" => [230.0, 230.0, 230.0, 0.0], "v_angle" => zeros(4)))),
        "line" => Dict{String,Any}("l" => merge(branch("s", "n_ref", "m", "n"), Dict{String,Any}("R_series_1_1" => 1.0))),
        "switch" => Dict{String,Any}("w" => branch("m", "n", "d", "star")),
        "load" => Dict{String,Any}("n" => map3("m", "n"), "ref" => map3("m", "n_ref"), "star" => map3("d", "star")),
        "generator" => Dict{String,Any}("g" => map3("m", "n_ref")),
        "shunt" => Dict{String,Any}("y" => merge(map3("m", "n_ref"), Dict{String,Any}("G_1_1" => 1.0))),
        "transformer" => Dict{String,Any}("single_phase" => Dict{String,Any}("t" => merge(
            branch("m", "n_ref", "d", "star"), Dict{String,Any}("v_nom_from" => 400.0, "v_nom_to" => 400.0, "s_rating" => 1e4)))))
    eng = to_pmd(net)
    @test eng["bus"]["s"]["terminals"] == [1, 2, 3, 4]
    @test eng["bus"]["s"]["grounded"] == [4]
    @test eng["bus"]["m"]["terminals"] == [1, 2, 3, 4, 5]
    @test eng["bus"]["m"]["grounded"] == [5]
    @test eng["bus"]["d"]["terminals"] == [1, 2, 3, 4]
    @test isempty(eng["bus"]["d"]["grounded"])
    @test eng["voltage_source"]["vs"]["connections"] == [1, 2, 3, 4]
    @test eng["line"]["l"]["f_connections"] == eng["line"]["l"]["t_connections"] == [1, 2, 3, 4]
    @test eng["switch"]["w"]["f_connections"] == eng["switch"]["w"]["t_connections"] == [1, 2, 3, 4]
    @test eng["load"]["n"]["connections"] == eng["load"]["star"]["connections"] == [1, 2, 3, 4]
    for element in (eng["load"]["ref"], eng["generator"]["g"], eng["shunt"]["y"])
        @test element["connections"] == [1, 2, 3, 5]
    end
    @test eng["transformer"]["t"]["connections"] == [[1, 2, 3, 5], [1, 2, 3, 4]]

    # The source bus: BMOPF holds both the neutral and the return at 0 V.
    source = deepcopy(net)
    source["voltage_source"]["vs"]["bus"] = "m"
    eng = to_pmd(source)
    @test eng["voltage_source"]["vs"]["connections"] == [1, 2, 3, 4]
    @test eng["voltage_source"]["vs"]["vm"] == [230.0, 230.0, 230.0, 0.0]
    @test sort(eng["bus"]["m"]["grounded"]) == [4, 5]

    # The names decide the same without a declaration, in any listing order, and a
    # bus can declare its own neutral.
    undeclared = Dict{String,Any}("bus" => Dict{String,Any}("x" => Dict{String,Any}(
        "terminal_names" => ["n_ref", "n", "a"], "perfectly_grounded_terminals" => ["n_ref"])))
    @test to_pmd(undeclared)["bus"]["x"]["terminals"] == [5, 4, 1]
    own(names; kw...) = to_pmd(Dict{String,Any}("bus" => Dict{String,Any}("x" => merge(
        Dict{String,Any}("terminal_names" => names), Dict{String,Any}(String(k) => v for (k, v) in kw)))))["bus"]["x"]
    @test own(["a", "N1"]; neutral_terminal="N1")["terminals"] == [1, 4]
    # Limits: one per phase, or as the OPF reads them, with one for the return.
    for v_max in ([250.0, 260.0], [250.0, 260.0, 270.0])
        limited = own(["a", "b", "n", "n_ref"]; perfectly_grounded_terminals=["n_ref"], v_max)
        @test limited["vm_ub"] == [250.0, 260.0, Inf, Inf]
    end

    # Unknown and ambiguous names are refused.
    @test_throws "Unsupported terminal name 'N1'" own(["a", "N1"])
    @test_throws "Unsupported terminal name 'pe'" own(["a", "n", "pe"])
    @test_throws "not in `perfectly_grounded_terminals`" own(["a", "n", "n_ref"])
    @test_throws "would share a PMD terminal number" own(["a", "4", "n"])
    @test_throws "would share a PMD terminal number" own(["a", "4", "N1"]; neutral_terminal="N1")
end

@testset "transformer neutral grounding" begin
    unit(extra) = Dict{String,Any}(
        "bus" => Dict{String,Any}(id => Dict{String,Any}("terminal_names" => ["a", "b", "c", "n"]) for id in ("p", "q")),
        "transformer" => Dict{String,Any}("delta_wye" => Dict{String,Any}("t" => merge(Dict{String,Any}(
            "bus_from" => "p", "bus_to" => "q", "terminal_map_from" => ["a", "b", "c"],
            "terminal_map_to" => ["a", "b", "c", "n"], "v_nom_from" => 11e3, "v_nom_to" => 400.0, "s_rating" => 1e5), extra))))
    eng = to_pmd(unit(Dict{String,Any}("r_neutral_to" => 3.0, "x_neutral_to" => 4.0)))
    branch = eng["shunt"]["t_neutral_to"]       # 1 / (3 + 4im) = 0.12 - 0.16im
    @test (branch["bus"], branch["connections"]) == ("q", [4])
    @test branch["gs"] ≈ fill(0.12, 1, 1)
    @test branch["bs"] ≈ fill(-0.16, 1, 1)
    @test isempty(eng["bus"]["q"]["grounded"])
    eng = to_pmd(unit(Dict{String,Any}("r_neutral_to" => 0.0)))
    @test eng["bus"]["q"]["grounded"] == [4]
    @test !haskey(eng, "shunt")
    # A delta winding has no neutral: still dropped with a warning.
    delta = @test_logs (:warn, r"r_neutral_from.*dropped") match_mode = :any to_pmd(unit(Dict{String,Any}("r_neutral_from" => 3.0)))
    @test !haskey(delta, "shunt")
    taken = unit(Dict{String,Any}("r_neutral_to" => 3.0))
    taken["shunt"] = Dict{String,Any}("t_neutral_to" => Dict{String,Any}("bus" => "q", "terminal_map" => ["n"], "G_1_1" => 1.0))
    @test_throws "Rename the shunt" to_pmd(taken)
end

@testset "warning for equipment that is not exported" begin
    table(ids...) = Dict{String,Any}(id => Dict{String,Any}() for id in ids)
    warned(extra) = begin
        logger = Test.TestLogger(min_level=Base.CoreLogging.Warn)
        Base.CoreLogging.with_logger(() -> to_pmd(_pmd_export_net(Dict{String,Any}(); extra)), logger)
        sort([String(record.message) for record in logger.logs])
    end
    # Nothing is dropped: no warning, whatever data without equipment the case has.
    @test isempty(warned(Dict{String,Any}()))
    @test isempty(warned(Dict{String,Any}("name" => "case", "extras" => table("x"), "control_profile" => table("vv"),
        "wire_data" => table("w"), "line_geometry" => table("g"), "_meta" => table("m"),
        "meta" => Dict{String,Any}("frequency" => 50.0), "ibr" => table(), "dc_bus" => table())))
    # Every collection of components is exported or gives a warning.
    exported = ("bus", "line", "load", "generator", "voltage_source", "shunt", "switch")
    for name in setdiff(BMOPFTools.COMPONENT_COLLECTIONS, exported, ("control_profile",))
        message = only(warned(Dict{String,Any}(name => table("x1"))))
        @test occursin("skipping", message) && occursin(name, message) && occursin("x1", message)
    end
    # One warning for each table, also for one that the schema does not have.
    messages = warned(Dict{String,Any}("ibr" => table(("pv$k" for k in 1:7)...), "battery" => table("b")))
    @test length(messages) == 2
    @test occursin("1 element(s) of table 'battery' (b)", messages[1])
    @test occursin("7 element(s) of table 'ibr' (pv1, pv2, pv3, pv4, pv5, …)", messages[2])
end
