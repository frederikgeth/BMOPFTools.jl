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

# A 50 kVA split-phase unit, and a 300 kVA unit with a delta winding of either rotation.
function _pmd_wound_net(subtype, unit)
    bus(terminals) = Dict{String,Any}("terminal_names" => terminals)
    Dict{String,Any}(
        "bus" => Dict{String,Any}("hv" => bus(["a", "b", "c", "n"]), "lv" => bus(["a", "b", "c", "n"]),
            "tv" => bus(["a", "b", "c", "n"])),
        "transformer" => Dict{String,Any}(subtype => Dict{String,Any}("t" => unit)))
end
_pmd_split_phase(; kw...) = merge(Dict{String,Any}("bus_from" => "hv", "bus_to" => "lv", "s_rating" => 50e3,
    "terminal_map_from" => ["b", "n"], "terminal_map_to" => ["a", "n", "b"], "v_nom_from" => 2000.0, "v_nom_to" => 100.0,
    "r_series_from" => 0.8, "r_series_to" => 0.004, "r_series_to_2" => 0.006,
    "x_series_from" => 1.6, "x_series_to" => 0.002, "x_series_to_2" => 0.006),
    Dict{String,Any}(String(k) => v for (k, v) in kw))
_pmd_winding(bus, map, connection, v, r; kw...) = merge(Dict{String,Any}("bus" => bus, "terminal_map" => map,
    "configuration" => connection, "v_nom" => v, "r_winding" => r), Dict{String,Any}(String(k) => v for (k, v) in kw))
_pmd_windings(; windings=[_pmd_winding("hv", ["a", "b", "c"], "DELTA", 1000.0, 0.1; delta_roll=-1),
        _pmd_winding("lv", ["a", "b", "c", "n"], "WYE", 200.0, 0.004),
        _pmd_winding("tv", ["a", "b", "c"], "DELTA", 100.0, 0.002; delta_roll=1)],
    x_sc=Dict{String,Any}("1_2" => 1.0, "1_3" => 2.0, "2_3" => 1.5), kw...) =
    merge(Dict{String,Any}("s_rating" => 300e3, "windings" => windings, "x_sc" => x_sc),
          Dict{String,Any}(String(k) => v for (k, v) in kw))

@testset "units with a list of windings" begin
    unit(subtype, data) = to_pmd(_pmd_wound_net(subtype, data))["transformer"]["t"]
    # Bases 2000²/50e3 = 80 ohm and 100²/50e3 = 0.2 ohm; the star is 1.6, 0.8 and 2.4 ohm
    # on 2000 V, so the pairs are 2.4, 4.0 and 3.2 ohm.
    t = unit("center_tap", _pmd_split_phase(; tap=1.05, g_no_load=0.05, b_no_load=-0.2))
    @test t["bus"] == ["hv", "lv", "lv"]
    @test t["configuration"] == fill("WYE", 3)
    # The neutral last; the second half against the other two windings, whichever sign they have.
    @test t["connections"] == [[2, 4], [1, 4], [2, 4]]
    @test t["polarity"] == [-1, -1, 1]
    @test t["vm_nom"] == [2000.0, 100.0, 100.0]
    @test t["sm_nom"] == fill(50e3, 3)
    @test t["rw"] ≈ [0.01, 0.02, 0.03] rtol = RTOL_IDENTITY
    @test t["xsc"] ≈ [0.03, 0.05, 0.04] rtol = RTOL_IDENTITY
    @test t["noloadloss"] ≈ 0.01 rtol = RTOL_IDENTITY
    @test t["cmag"] ≈ 0.04 rtol = RTOL_IDENTITY
    @test t["tm_set"] == [[1.05], [1.0], [1.0]]
    @test t["tm_fix"] == fill([true], 3)
    # A capacitive branch keeps its sign.
    @test unit("center_tap", _pmd_split_phase(; b_no_load=0.2))["cmag"] ≈ -0.04 rtol = RTOL_IDENTITY
    shunt = only(values(to_pmd(_pmd_wound_net("center_tap", _pmd_split_phase(; r_neutral_to=4.0)))["shunt"]))
    @test (shunt["bus"], shunt["connections"], shunt["gs"]) == ("lv", [4], fill(0.25, 1, 1))

    # Three coils: bases 3·1000²/300e3 = 10 ohm, 0.4 ohm and 0.1 ohm.
    t = unit("n_winding", _pmd_windings(; g_no_load=0.05, b_no_load=-0.1))
    @test t["configuration"] == ["DELTA", "WYE", "DELTA"]
    # PMD's delta coil k runs from terminal k to k+1, and that of a roll of -1 to k-1.
    @test t["connections"] == [[3, 1, 2], [1, 2, 3, 4], [1, 2, 3]]
    @test t["polarity"] == [-1, 1, 1]
    @test t["vm_nom"] ≈ [1000.0, 200.0 * sqrt(3), 100.0] rtol = RTOL_IDENTITY
    @test t["rw"] ≈ [0.01, 0.01, 0.02] rtol = RTOL_IDENTITY
    @test t["xsc"] ≈ [0.1, 0.2, 0.15] rtol = RTOL_IDENTITY
    @test t["noloadloss"] ≈ 0.02 rtol = RTOL_IDENTITY
    @test t["cmag"] ≈ 0.04 rtol = RTOL_IDENTITY
    @test t["tm_set"] == fill(ones(3), 3)

    # A core branch that is still a field of an unparsed network becomes a shunt.
    net = _pmd_wound_net("center_tap", _pmd_split_phase(; no_load_shunt=Dict{String,Any}("winding" => 2, "g" => 0.05, "b" => 0.0)))
    @test only(values(to_pmd(net)["shunt"]))["gs"][1, 1] == 0.05
    @test haskey(net["transformer"]["center_tap"]["t"], "no_load_shunt")

    # One name in two subtypes would leave one unit out.
    net = _pmd_wound_net("center_tap", _pmd_split_phase())
    net["transformer"]["n_winding"] = Dict{String,Any}("t" => _pmd_windings())
    @test_throws "two transformers of different subtypes are named 't'" to_pmd(net)
end

@testset "a unit that PMD cannot represent is skipped with the reason" begin
    wye(map) = _pmd_winding("lv", map, "WYE", 200.0, 0.004)
    hv = _pmd_winding("hv", ["a", "b", "c"], "DELTA", 1000.0, 0.1)
    two(w; x=1.0) = _pmd_windings(; windings=[hv, w], x_sc=Dict{String,Any}("1_2" => x))
    for (subtype, unit, reason) in (
            ("center_tap", _pmd_split_phase(; s_rating=0.0), r"`s_rating` is not a positive number"),
            ("center_tap", _pmd_split_phase(; v_nom_to=0.0), r"no positive nominal voltage"),
            ("center_tap", _pmd_split_phase(; terminal_map_to=["a", "n"]), r"three on the to side"),
            ("center_tap", _pmd_split_phase(; x_series_to=NaN), r"finite real ohms"),
            ("n_winding", two(wye(["a", "b", "n"])), r"different numbers of coils"),
            ("n_winding", two(wye(["a", "b", "c", "x"])), r"supports the phase labels"),
            ("n_winding", _pmd_windings(; x_sc=Dict{String,Any}("1_2" => 1.0)), r"is missing \"1_3\", \"2_3\""),
            ("n_winding", _pmd_windings(; tap=1.05), r"tap of the whole unit"),
            ("n_winding", _pmd_windings(; r_neutral_to=1.0), r"neutral impedance"),
            # Windings 1 and 2 have no leakage between them, but each has to winding 3.
            ("n_winding", _pmd_windings(; x_sc=Dict{String,Any}("1_2" => 0.0, "1_3" => 1.0, "2_3" => 1.0)), r"without leakage"))
        net = _pmd_wound_net(subtype, unit)
        exported = @test_logs (:warn, r"skipping \w+ transformer 't'") (:warn, reason) match_mode = :any to_pmd(net)
        @test isempty(exported["transformer"])
    end
end

# A 300 kVA unit from "hv" to "lv", and whether the neutral of each of these buses is grounded.
function _pmd_two_winding_net(subtype, from, to; hv=["a", "b", "c", "n"], lv=["a", "b", "c", "n"],
                              hv_grounded=String[], lv_grounded=String[], kw...)
    net = _pmd_wound_net(subtype, merge(Dict{String,Any}("bus_from" => "hv", "bus_to" => "lv", "s_rating" => 300e3,
        "terminal_map_from" => from, "terminal_map_to" => to, "v_nom_from" => 1000.0, "v_nom_to" => 200.0),
        Dict{String,Any}(String(k) => v for (k, v) in kw)))
    net["bus"]["hv"] = Dict{String,Any}("terminal_names" => hv, "perfectly_grounded_terminals" => hv_grounded)
    net["bus"]["lv"] = Dict{String,Any}("terminal_names" => lv, "perfectly_grounded_terminals" => lv_grounded)
    return net
end

@testset "earth return of a wye side without a neutral terminal" begin
    abc, abcn = ["a", "b", "c"], ["a", "b", "c", "n"]
    function exported(net)
        before = deepcopy(net)
        eng = to_pmd(net)
        @test net == before
        return eng, eng["transformer"]["t"]["connections"]
    end
    # A bus without a neutral gets a grounded terminal 4. Its limits stay those of the phases.
    net = _pmd_two_winding_net("single_phase", abc, abc; hv=abc, lv=abc, lv_grounded=["c"])
    merge!(net["bus"]["hv"], Dict{String,Any}("v_max" => [1.0, 2.0, 3.0], "vpn_max" => [4.0, 5.0, 6.0]))
    eng, connections = exported(net)
    @test connections == [[1, 2, 3, 4], [1, 2, 3, 4]]
    @test (eng["bus"]["hv"]["terminals"], eng["bus"]["hv"]["grounded"]) == ([1, 2, 3, 4], [4])
    @test eng["bus"]["lv"]["grounded"] == [3, 4]
    @test eng["bus"]["hv"]["vm_ub"] .* eng["settings"]["voltage_scale_factor"] == [1.0, 2.0, 3.0, Inf]
    @test !haskey(eng["bus"]["hv"], "vm_pair_ub")
    # A neutral at 0 V is that terminal. A neutral that may float is not.
    eng, connections = exported(_pmd_two_winding_net("single_phase", abc, abc; lv_grounded=["n"]))
    @test connections == [[1, 2, 3, 5], [1, 2, 3, 4]]
    @test eng["bus"]["hv"]["grounded"] == [5]
    @test eng["bus"]["lv"]["terminals"] == [1, 2, 3, 4]
    net = _pmd_two_winding_net("wye_delta", abc, abc)
    net["voltage_source"] = Dict{String,Any}("vs" => Dict{String,Any}("bus" => "hv", "terminal_map" => abc,
        "v_magnitude" => fill(577.0, 3), "v_angle" => [0.0, -2pi / 3, 2pi / 3]))
    @test last(exported(net)) == [[1, 2, 3, 4], [1, 2, 3]]
    # A stated impedance to earth of a neutral that the winding does not have is still reported.
    net = _pmd_two_winding_net("delta_wye", abc, abc; r_neutral_to=3.0)
    eng = @test_logs (:warn, r"r_neutral_to.*dropped") match_mode = :any to_pmd(net)
    @test !haskey(eng, "shunt")
    # Two terminals are one coil between them, whatever they are.
    @test last(exported(_pmd_two_winding_net("single_phase", ["a", "b"], ["n", "a"]))) == [[1, 2], [4, 1]]
    # A wye of several coils lists its neutral last in PMD.
    @test last(exported(_pmd_two_winding_net("single_phase", ["n", "a", "b"], ["a", "n", "b"]))) == [[1, 2, 4], [1, 2, 4]]
end

@testset "a two-winding unit that PMD cannot represent is skipped with the reason" begin
    abc, abcn = ["a", "b", "c"], ["a", "b", "c", "n"]
    grounded = (hv_grounded=["n"], lv_grounded=["n"])
    regulator(from, to; kw...) = _pmd_two_winding_net("single_phase_autotransformer", from, to; v_nom_to=1000.0, kw...)
    for (net, reason) in (
            (_pmd_two_winding_net("open_delta_regulator", abc, abc; connection="ABBC"), r"third phase passes straight through"),
            (_pmd_two_winding_net("open_delta_regulator", abcn, abcn; connection="ABBC", grounded...), r"straight through"),
            (regulator(["a", "b"], ["a", "b"]; grounded...), r"here \"b\" and \"b\""),
            (regulator(["a", "n"], ["a", "n"]), r"Only a regulator with both at 0 V"),
            (regulator(["a", "n"], ["a", "n"]; hv_grounded=["n"]), r"Only a regulator with both at 0 V"),
            (_pmd_two_winding_net("wye_delta", ["a", "b", "n"], ["a", "b"]), r"delta side does not have three phases"),
            # An `n_ref` that is not grounded is no earth.
            (_pmd_two_winding_net("single_phase", abcn, abc; lv=[abc; "n_ref"]), r"to side return to earth"),
            (_pmd_wound_net("n_winding", _pmd_windings(; windings=[_pmd_winding("hv", abc, "WYE", 577.0, 0.1),
                _pmd_winding("lv", abcn, "WYE", 200.0, 0.004)], x_sc=Dict{String,Any}("1_2" => 1.0))), nothing))
        if reason === nothing
            # A neutral that floats next to the winding is no obstacle.
            @test to_pmd(net)["transformer"]["t"]["connections"] == [[1, 2, 3, 5], [1, 2, 3, 4]]
            net["bus"]["hv"]["terminal_names"] = [abc; "n_ref"]
            reason = r"winding 1 has no neutral"
        end
        eng = @test_logs (:warn, r"skipping \w+ transformer 't'") (:warn, reason) match_mode = :any to_pmd(net)
        @test isempty(eng["transformer"])
    end
    for (from, to) in ((["a", "n"], ["a", "n"]), (["a"], ["a"]))
        @test to_pmd(regulator(from, to; grounded...))["transformer"]["t"]["connections"] == [[1, 4], [1, 4]]
    end
end

@testset "core branch" begin
    # What the export says of the core branch of unit "t": its fields, and the shunt, if any.
    function core(subtype, unit; grounded=String[])
        net = _pmd_wound_net(subtype, unit)
        foreach(bus -> bus["perfectly_grounded_terminals"] = grounded, values(net["bus"]))
        before = deepcopy(net)
        pmd = to_pmd(net)
        @test net == before
        shunts = collect(values(get(pmd, "shunt", Dict())))
        return [pmd["transformer"]["t"][k] for k in ("noloadloss", "cmag")], isempty(shunts) ? nothing : only(shunts)
    end
    impedance = Dict{String,Any}("r_series_to" => 0.004)
    unit(from, to; kw...) = merge(Dict{String,Any}("bus_from" => "hv", "bus_to" => "lv", "s_rating" => 300e3,
        "terminal_map_from" => from, "terminal_map_to" => to, "v_nom_from" => 1000.0, "v_nom_to" => 200.0),
        Dict{String,Any}(String(k) => v for (k, v) in kw))
    abc, abcn = ["a", "b", "c"], ["a", "b", "c", "n"]
    star, ring = [1 0 0 -1; 0 1 0 -1; 0 0 1 -1; -1 -1 -1 3], [2 -1 -1; -1 2 -1; -1 -1 2]
    # The branch of each coil is 0.02 + j0.05 S, so the total of n coils is n times that.
    # Its base is 300e3/200² = 7.5 S on the line voltage, and three times that on l-n voltage.
    for (subtype, from, to, coils, base, matrix) in (
            ("wye_delta", abcn, abc, 3, 7.5, ring), ("delta_wye", abc, abcn, 3, 22.5, star),
            ("single_phase", abcn, abcn, 3, 22.5, star), ("single_phase", ["a", "b", "n"], ["a", "b", "n"], 2, 22.5, star[[1, 2, 4], [1, 2, 4]] .- [0 0 0; 0 0 0; 0 0 1]),
            ("single_phase", ["a", "n"], ["a", "n"], 1, 7.5, [1 -1; -1 1]), ("single_phase", ["a", "n"], ["a", "b"], 1, 7.5, [1 -1; -1 1]))
        @testset "$subtype $(join(to))" begin
            data = unit(from, to; g_no_load=0.02coils, b_no_load=0.05coils)
            fields, shunt = core(subtype, merge(data, impedance))
            @test fields ≈ [0.02coils, -0.05coils] ./ base rtol = RTOL_IDENTITY
            @test shunt === nothing
            fields, shunt = core(subtype, data)
            @test fields == [0.0, 0.0]
            @test shunt["bus"] == "lv"
            @test shunt["connections"] == [Dict("a" => 1, "b" => 2, "c" => 3, "n" => 4)[t] for t in to]
            @test shunt["gs"] ≈ 0.02 .* matrix rtol = RTOL_IDENTITY
            @test shunt["bs"] ≈ 0.05 .* matrix rtol = RTOL_IDENTITY
        end
    end
    # A unit that is skipped leaves no branch behind.
    skipped = _pmd_wound_net("center_tap", _pmd_split_phase(; s_rating=0.0, no_load_shunt=Dict{String,Any}("winding" => 2, "g" => 0.05, "b" => 0.0)))
    @test isempty(get(@test_logs((:warn, r"skipping center_tap"), match_mode = :any, to_pmd(skipped)), "shunt", Dict()))
    # A unit without a core branch gets no shunt.
    @test core("delta_wye", unit(abc, abcn; g_no_load=0.0)) == ([0.0, 0.0], nothing)
    # A regulator has the branch at the from side, also with impedance and without a rating.
    regulator = delete!(unit(["a", "n"], ["a", "n"]; g_no_load=0.02, r_series_from=0.1), "s_rating")
    fields, shunt = core("single_phase_autotransformer", regulator; grounded=["n"])
    @test fields == [0.0, 0.0] && shunt["bus"] == "hv"
    @test shunt["gs"] ≈ 0.02 .* [1 -1; -1 1] rtol = RTOL_IDENTITY

    # Units with a list of windings have the branch of one coil in their fields.
    lossless = [merge(w, Dict{String,Any}("r_winding" => 0.0)) for w in _pmd_windings()["windings"]]
    ideal = _pmd_windings(; windings=lossless, x_sc=Dict{String,Any}("1_2" => 0.0, "1_3" => 0.0, "2_3" => 0.0))
    fields, shunt = core("n_winding", merge(ideal, Dict{String,Any}("g_no_load" => 0.02)))
    @test fields == [0.0, 0.0] && shunt["bus"] == "lv"
    @test shunt["gs"] ≈ 0.02 .* star rtol = RTOL_IDENTITY
    @test core("n_winding", ideal) == ([0.0, 0.0], nothing)
    zero_series = Dict{Symbol,Any}(Symbol(q, "_series_", side) => 0.0 for q in ("r", "x") for side in ("from", "to", "to_2"))
    fields, shunt = core("center_tap", _pmd_split_phase(; zero_series..., g_no_load=0.02))
    # Across the first half-winding, from leg "a" to the center.
    at = [findfirst(==(t), shunt["connections"]) for t in (1, 4, 2)]
    @test fields == [0.0, 0.0]
    @test shunt["gs"][at, at] ≈ 0.02 .* [1 -1 0; -1 1 0; 0 0 0] rtol = RTOL_IDENTITY
end

@testset "limits" begin
    terminals = ["a", "b", "c", "n"]
    line(kw) = merge(Dict{String,Any}("bus_from" => "b", "bus_to" => "far", "linecode" => "code", "length" => 1.0,
        "terminal_map_from" => terminals, "terminal_map_to" => terminals), kw)
    case(; bus=(), l=(), gen=(), source=()) = begin
        net = _pmd_export_net(Dict{String,Any}(); extra=Dict{String,Any}(
            "linecode" => Dict{String,Any}("code" => Dict{String,Any}("R_series_$(i)_$i" => 1.0 for i in 1:4)),
            "line" => Dict{String,Any}("l" => line(Dict{String,Any}(l...))),
            "generator" => Dict{String,Any}("g" => merge(Dict{String,Any}("bus" => "far", "terminal_map" => terminals,
                "configuration" => "WYE"), Dict{String,Any}(gen...)))))
        net["bus"]["far"] = merge(Dict{String,Any}("terminal_names" => terminals), Dict{String,Any}(bus...))
        merge!(net["voltage_source"]["vs"], Dict{String,Any}(source...))
        net
    end
    quiet(net) = @test_logs min_level = Base.CoreLogging.Warn to_pmd(net)

    far(bus...) = quiet(case(; bus))["bus"]["far"]
    @test !any(haskey(far(), k) for k in ("vm_lb", "vm_ub", "vm_pair_lb", "vm_pair_ub"))
    @test far("vn_max" => 10.0)["vm_ub"] == [Inf, Inf, Inf, 10.0]
    @test far("vn_max" => 10.0, "v_max" => [250.0, 251.0, 252.0])["vm_ub"] == [250.0, 251.0, 252.0, 10.0]
    @test far("vpn_min" => [1.0, 2.0, 3.0])["vm_pair_lb"] == [(1, 4, 1.0), (2, 4, 2.0), (3, 4, 3.0)]
    # Pairs follow the order of `terminal_names`, and an unlimited entry has none.
    @test far("terminal_names" => ["n", "c", "a", "b"], "vpp_max" => [1.0, 2.0, Inf], "vpn_max" => [3.0, nothing, 4.0])["vm_pair_ub"] ==
        [(3, 4, 3.0), (2, 4, 4.0), (3, 1, 1.0), (3, 2, 2.0)]
    # An array that counts a grounded return next to the neutral.
    returns = ("terminal_names" => [terminals; "n_ref"], "perfectly_grounded_terminals" => ["n_ref"])
    @test far(returns..., "vpn_max" => [1.0, 2.0, 3.0, 4.0])["vm_pair_ub"][4] == (5, 4, 4.0)
    @test far(returns..., "vpp_max" => [1.0, 2.0, 3.0])["vm_pair_ub"] == [(1, 2, 1.0), (1, 3, 2.0), (2, 3, 3.0)]
    @test_throws "2 entries in `vpp_max` for 3 pair(s)" to_pmd(case(; bus=("vpp_max" => [1.0, 2.0],)))
    # BMOPF puts no limit on a voltage that a source or the ground sets.
    held = case()
    merge!(held["bus"]["b"], Dict{String,Any}("vn_max" => 1.0, "vpn_max" => fill(1.0, 3), "vpp_max" => fill(1.0, 3)))
    @test !any(haskey(quiet(held)["bus"]["b"], k) for k in ("vm_ub", "vm_pair_ub"))

    # A conductor of the line without an entry is unlimited, whatever its linecode says.
    rated = quiet(case(; l=("i_max" => [1.0, 2.0, 3.0],)))["line"]["l"]
    @test rated["cm_ub"] == [1.0, 2.0, 3.0, Inf]
    @test !haskey(rated, "sm_ub")
    net = case()
    net["linecode"]["code"]["s_max"] = fill(5.0, 4)
    powered = @test_logs (:warn, r"power limit `s_max` of 1 line\(s\) \(l\)") to_pmd(net)
    @test !haskey(powered["line"]["l"], "sm_ub")
    net["line"]["l"]["s_max"] = [1.0, 2.0, 3.0, nothing]
    @test (@test_logs (:warn, r"power limit") to_pmd(net))["line"]["l"]["sm_ub"] == [1.0, 2.0, 3.0, Inf]
    # Its own unlimited rating replaces that of the linecode, so nothing is left to warn about.
    net["line"]["l"]["s_max"] = fill(Inf, 4)
    @test quiet(net)["line"]["l"]["sm_ub"] == fill(Inf, 4)
    angles = @test_logs (:warn, r"angle limits .* of 1 line\(s\) \(l\)") to_pmd(case(; l=("va_diff_min" => -pi / 6, "va_diff_max" => pi / 4)))
    @test angles["line"]["l"]["vad_lb"] ≈ fill(-30.0, 4) rtol = RTOL_IDENTITY
    @test angles["line"]["l"]["vad_ub"] ≈ fill(45.0, 4) rtol = RTOL_IDENTITY
    @test quiet(case(; source=("p_max" => [1.0, 2.0, 3.0], "q_min" => [-1.0],)))["voltage_source"]["vs"]["pg_ub"] == [1.0, 2.0, 3.0]
    @test quiet(case(; source=("q_min" => [-1.0],)))["voltage_source"]["vs"]["qg_lb"] == [-1.0, -Inf, -Inf]

    # Each limit that the export leaves out has one warning with the elements, and none
    # if it limits nothing.
    for field in ("vpos_min", "vpos_max", "vneg_max", "vzero_max", "vuf_max", "lvur_max", "pvur_max", "va_diff_min", "va_diff_max")
        @test_logs (:warn, Regex("limit `$field` not exported for 1 bus\\(s\\) \\(far\\)")) to_pmd(case(; bus=(field => 0.1,)))
    end
    quiet(case(; bus=("vneg_max" => Inf, "vuf_max" => nothing)))
    @test_logs (:warn, r"limit `i_max` not exported for 1 generator\(s\) \(g\)") (:warn, r"limit `s_max` not exported for 1 generator") to_pmd(
        case(; gen=("i_max" => [1.0, 2.0, 3.0], "s_max" => [1.0, Inf, Inf])))
    quiet(case(; gen=("s_max" => fill(Inf, 3),)))

    # Seven buses are one warning with five names.
    net = case()
    for k in 1:7
        net["bus"]["x$k"] = Dict{String,Any}("terminal_names" => terminals, "vuf_max" => 0.02)
    end
    @test_logs (:warn, r"`vuf_max` not exported for 7 bus\(s\) \(x1, x2, x3, x4, x5, …\)") to_pmd(net)

    # `s_rating` is a limit of a split-phase unit, but not of one with a list of windings.
    @test_logs (:warn, r"limit `s_rating` not exported for 1 transformer\(s\) \(t\)") (:warn, r"limit `i_max_to` not exported") to_pmd(
        _pmd_wound_net("center_tap", _pmd_split_phase(; i_max_to=[1.0, 1.0, 1.0])))
    quiet(_pmd_wound_net("n_winding", _pmd_windings()))
    windings = _pmd_windings()
    windings["windings"][2]["s_max"], windings["windings"][3]["i_max"] = 1e5, 10.0
    @test_logs (:warn, r"limit `i_max` not exported for 1 transformer\(s\) \(t\)") (:warn, r"limit `s_max` not exported for 1 transformer") to_pmd(
        _pmd_wound_net("n_winding", windings))
    # A tap range is lost only where the tap is free to move within it.
    fixed = _pmd_wound_net("center_tap", _pmd_split_phase(; tap=1.0, tap_min=1.0, tap_max=1.0))
    @test_logs (:warn, r"s_rating") to_pmd(fixed)
    merge!(fixed["transformer"]["center_tap"]["t"], Dict{String,Any}("tap_max" => 1.1))
    @test_logs (:warn, r"s_rating") (:warn, r"`tap_min`") (:warn, r"`tap_max`") to_pmd(fixed)
end
