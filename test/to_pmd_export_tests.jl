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
    @test !haskey(absent, "vm_nom")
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
