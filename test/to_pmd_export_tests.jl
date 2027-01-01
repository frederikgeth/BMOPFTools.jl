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
