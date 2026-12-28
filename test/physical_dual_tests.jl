# opf_physical_dual: a constraint dual expressed as the sensitivity of the
# optimal objective to the row's right-hand side in SI units.
#
# Evidence, independent of the conversion under test:
#   * central finite differences of the SI objective under an SI perturbation
#     of the right-hand side (generator cap, load demand, DC load, voltage cap);
#   * closed-form limit sensitivities of a line exporting a real current, per
#     hour, in periods that are not one hour long;
#   * the same physical dual from SI, classic, custom and zone-local solves,
#     whose raw duals differ by orders of magnitude;
#   * minimizing f and maximizing −f describe one problem, so their
#     sensitivities differ only in sign.

using Test
using BMOPFTools
using JuMP
using Ipopt
using JSON3

isdefined(@__MODULE__, :SOLVER_TIGHT) || include("tolerances.jl")

# Tolerances.
# Duals of two solves in different coordinates are compared in a common
# reference scale: each row's physical dual times the classic per-unit base of
# that row, i.e. the objective change for a one-per-unit perturbation. In that
# scale every row is O(objective), so one absolute floor serves all units.
# Two Ipopt solves at tol = 1e-10 agree to about 3e-6 relative on active rows
# and to about 3e-6 of the objective on weakly active ones (a reactive bound at
# its limit by 5e-4 var); the tolerances leave margin across platforms.
const PDUAL_RTOL_MODE = 1e-4
const PDUAL_ATOL_OBJECTIVE_FRACTION = 1e-5
# One central difference of two solves: a sign and unit check, not a precision
# one (truncation of order δ² plus the error of two tol = 1e-10 solves).
const PDUAL_RTOL_DIFFERENCE = 1e-3
# A rating sensitivity summed over every row and bound the rating sets,
# against a central difference of ±0.01 A on 10 A: truncation (δ/I)² ~ 1e-6
# plus two solves at tol = 1e-10. Tight enough to reject the cone's
# contribution alone, which differs from the total by ~2e-4 relative here.
const PDUAL_RTOL_RATING = 1e-5
# A limit sensitivity against its closed form: only the error of one solve
# at tol = 1e-10 separates them, about 1e-8 relative where measured (December 2026).
const PDUAL_RTOL_CLOSED_FORM = 1e-6
# A limit part of a price that is present at all (objective per kWh): about 0.016
# for the sequence-voltage caps here, against exactly zero in the wrong group.
const PDUAL_PRICE_PART_MIN = 1e-3
# Exact identities that only rounding separates.
const PDUAL_RTOL_IDENTITY = 1e-9

function _pdual_solve(net; kwargs...)
    ctx = build_opf_model(net; kwargs...)
    model = BMOPFTools.opf_model(ctx)
    JuMP.set_silent(model)
    JuMP.set_attribute(model, "tol", 1e-10)
    optimize_opf!(ctx)
    @assert JuMP.termination_status(model) == MOI.LOCALLY_SOLVED
    return ctx
end

_pdual_key(ctx, family, index) = only(filter(
    k -> k.family == family && k.index == index,
    opf_object_keys(ctx; kind=:constraint)))

_pdual_objective(net) = JuMP.objective_value(
    BMOPFTools.opf_model(_pdual_solve(net; per_unit=false)))

function _pdual_central_difference(net, mutate!, delta)
    up = deepcopy(net); mutate!(up, delta)
    down = deepcopy(net); mutate!(down, -delta)
    return (_pdual_objective(up) - _pdual_objective(down)) / (2delta)
end

# An unbalanced load and a costed generator that can balance it, so that a tight
# limit on a sequence voltage at the load bus binds and has a price.
_pdual_vuf_net(vuf_max) = _pdual_sequence_net("vuf_max", vuf_max)
function _pdual_sequence_net(field, limit)
    return Dict{String,Any}(
        "bus" => Dict{String,Any}(
            "src" => Dict{String,Any}("terminal_names" => ["1", "2", "3", "n"],
                "perfectly_grounded_terminals" => ["n"]),
            "b1" => Dict{String,Any}("terminal_names" => ["1", "2", "3", "n"],
                "perfectly_grounded_terminals" => ["n"], field => limit)),
        "voltage_source" => Dict{String,Any}("vs" => Dict{String,Any}(
            "bus" => "src", "terminal_map" => ["1", "2", "3"],
            "v_magnitude" => fill(230.0, 3), "v_angle" => [0.0, -2pi/3, 2pi/3],
            "cost" => fill(1.0, 3))),
        "linecode" => Dict{String,Any}("lc" => Dict{String,Any}(
            ("R_series_$(k)_$(k)" => 0.2 for k in 1:3)...,
            ("X_series_$(k)_$(k)" => 0.08 for k in 1:3)...)),
        "line" => Dict{String,Any}("l1" => Dict{String,Any}(
            "bus_from" => "src", "bus_to" => "b1", "linecode" => "lc", "length" => 1.0,
            "terminal_map_from" => ["1", "2", "3"], "terminal_map_to" => ["1", "2", "3"])),
        "load" => Dict{String,Any}("ld" => Dict{String,Any}("bus" => "b1",
            "terminal_map" => ["1", "2", "3", "n"], "configuration" => "WYE",
            "p_nom" => [6000.0, 2000.0, 1000.0], "q_nom" => [600.0, 200.0, 100.0])),
        "generator" => Dict{String,Any}("g1" => Dict{String,Any}("bus" => "b1",
            "terminal_map" => ["1", "2", "3", "n"], "configuration" => "WYE",
            "p_min" => zeros(3), "p_max" => fill(8000.0, 3),
            "q_min" => fill(-8000.0, 3), "q_max" => fill(8000.0, 3),
            "cost" => fill(2.0, 3))))
end

# The same feeder without a voltage limit and with a generator cheaper than the
# source, whose fields `edits` replaces.
function _pdual_generator_net(edits)
    net = _pdual_sequence_net("vuf_max", 1.0)
    delete!(net["bus"]["b1"], "vuf_max")
    merge!(net["generator"]["g1"], Dict{String,Any}("cost" => fill(0.5, 3)), edits)
    return net
end

const _PDUAL_DELTA = Dict{String,Any}("configuration" => "DELTA",
                                      "terminal_map" => ["1", "2", "3"])
# name, row family, rating field, entry, SI step of the difference, edits. The
# neutral case holds two phases at 1 kW, so the neutral carries the unbalance.
const _PDUAL_GENERATOR_LIMITS = (
    ("star s_max", :generator_power_circle, "s_max", 1, 5.0,
     Dict{String,Any}("s_max" => fill(3000.0, 3))),
    ("star phase i_max", :generator_current_thermal, "i_max", 1, 0.02,
     Dict{String,Any}("i_max" => [12.0, 12.0, 12.0, 50.0])),
    ("star neutral i_max", :generator_neutral_current_thermal, "i_max", 4, 0.02,
     Dict{String,Any}("i_max" => [50.0, 50.0, 50.0, 8.0],
                      "p_max" => [6000.0, 1000.0, 1000.0])),
    ("delta s_max", :generator_power_circle, "s_max", 1, 5.0,
     merge(_PDUAL_DELTA, Dict{String,Any}("s_max" => fill(3000.0, 3)))),
    ("delta coil i_max", :generator_current_thermal, "i_max", 1, 0.02,
     merge(_PDUAL_DELTA, Dict{String,Any}("i_max" => fill(8.0, 3)))),
)

# The bundled 10 kV / 400 V feeder with a cheap three-phase DER at its
# active-power cap, as in the units tutorial.
function _pdual_der_feeder()
    net = parse_bmopf(joinpath(pkgdir(BMOPFTools), "test", "data",
                               "profiler_systems", "eu_tn_four_wire.json"))
    net, _ = augment_case(net; recipe = AugmentationRecipe())
    sid = first(keys(net["voltage_source"]))
    net["voltage_source"][sid]["cost"] = [0.25, 0.25, 0.25]
    net["generator"] = Dict{String,Any}("der1" => Dict{String,Any}(
        "bus" => "lv2", "terminal_map" => ["a", "b", "c", "n"],
        "configuration" => "WYE",
        "p_min" => zeros(3), "p_max" => fill(5000.0, 3),
        "q_min" => fill(-3000.0, 3), "q_max" => fill(3000.0, 3),
        "cost" => [0.10, 0.10, 0.10]))
    return net
end

# A cheap generator exporting through a resistive line until the receiving
# bus reaches its voltage cap, so `bus_voltage_upper` is active.
_pdual_voltage_cap_net(v_max=245.0) = parse_bmopf("""
    {"bus":{
        "src":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]},
        "b1": {"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"],
               "v_min":[200.0],"v_max":[$v_max]}},
     "voltage_source":{"vs":{"bus":"src","terminal_map":["1"],
         "v_magnitude":[240.0],"v_angle":[0.0],"cost":[0.30]}},
     "linecode":{"lc":{"R_series_1_1":0.2}},
     "line":{"l1":{"bus_from":"src","bus_to":"b1",
         "terminal_map_from":["1"],"terminal_map_to":["1"],
         "linecode":"lc","length":1.0}},
     "load":{"ld":{"bus":"b1","terminal_map":["1","n"],
         "configuration":"SINGLE_PHASE","p_nom":[2000.0],"q_nom":[0.0]}},
     "generator":{"g":{"bus":"b1","terminal_map":["1","n"],
         "configuration":"SINGLE_PHASE",
         "p_min":[0.0],"p_max":[20000.0],"q_min":[0.0],"q_max":[0.0],
         "cost":[0.05]}}}
    """; from_string=true)

# A cheap generator exports through a resistive line whose 10 A rating binds.
_pdual_line_rating_net(i_max=10.0) = parse_bmopf("""
    {"bus":{
        "src":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]},
        "b1": {"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]}},
     "voltage_source":{"vs":{"bus":"src","terminal_map":["1"],
         "v_magnitude":[240.0],"v_angle":[0.0],"cost":[0.30]}},
     "linecode":{"lc":{"R_series_1_1":0.2,"i_max":[$i_max]}},
     "line":{"l1":{"bus_from":"src","bus_to":"b1",
         "terminal_map_from":["1"],"terminal_map_to":["1"],
         "linecode":"lc","length":1.0}},
     "load":{"ld":{"bus":"b1","terminal_map":["1","n"],
         "configuration":"SINGLE_PHASE","p_nom":[2000.0],"q_nom":[0.0]}},
     "generator":{"g":{"bus":"b1","terminal_map":["1","n"],
         "configuration":"SINGLE_PHASE",
         "p_min":[0.0],"p_max":[20000.0],"q_min":[0.0],"q_max":[0.0],
         "cost":[0.05]}}}
    """; from_string=true)

# A converter at the AC source holds the DC bus voltage; a DC branch feeds a
# DC load (the marginal-price DC feeder).
_pdual_dc_feeder(p=20000.0) = parse_bmopf("""
    {"bus":{"ac":{"terminal_names":["a","n"],
        "perfectly_grounded_terminals":["n"]}},
     "voltage_source":{"grid":{"bus":"ac","terminal_map":["a","n"],
        "v_magnitude":[230.0,0.0],"v_angle":[0.0,0.0],"cost":[0.30]}},
     "ibr":{"vsc":{"bus":"ac","terminal_map":["a","n"],
        "topology":"SINGLE_PHASE","prime_mover":"GENERIC",
        "s_max":[100000.0],"dc_bus":"dcA","dc_terminal_map":["p","m"],
        "dc_control":"V","dc_v_set":800.0}},
     "dc_bus":{
        "dcA":{"terminal_names":["p","m"],
               "pole":{"p":"POSITIVE","m":"METALLIC_RETURN"},
               "v_dc_min":[600.0,0.0],"v_dc_max":[900.0,0.0]},
        "dcB":{"terminal_names":["p","m"],
               "pole":{"p":"POSITIVE","m":"METALLIC_RETURN"},
               "v_dc_min":[600.0,0.0],"v_dc_max":[900.0,0.0]}},
     "dc_grounding":{"gA":{"dc_bus":"dcA","terminal":"m","r":0.0},
                     "gB":{"dc_bus":"dcB","terminal":"m","r":0.0}},
     "dc_branch":{"line":{"dc_bus_from":"dcA","dc_bus_to":"dcB",
        "terminal_map_from":["p"],"terminal_map_to":["p"],"r":[0.5]}},
     "dc_load":{"dl":{"dc_bus":"dcB","terminal_map":["p","m"],"p":$p}}}
    """; from_string=true)

# The families of registered native rows that have no declared conversion.
function _pdual_unsupported(ctx)
    families = Set{Symbol}()
    for key in opf_object_keys(ctx; kind = :constraint)
        opf_object(ctx, key) isa JuMP.ConstraintRef || continue
        try
            opf_physical_dual(ctx, key)
        catch err
            err isa ArgumentError || rethrow()
            push!(families, key.family)
        end
    end
    return families
end

# The classic per-unit base of a row, from its physical-dual declaration.
function _pdual_reference_scale(classic, dual)
    dual.row_unit == :dimensionless && return 1.0
    if dual.domain == :dc
        bases = opf_coordinate_bases(classic, dual.bus; domain = :dc)
        return dual.row_unit == :A ? bases.current :
               dual.row_unit == :V ? bases.voltage : bases.power
    end
    return opf_physical_scale(classic, dual.row_unit; bus = dual.bus)
end

# Compare every supported row of `ctx` with `reference` in the classic
# reference scale. Returns the number of rows compared.
function _pdual_compare_all(reference, ctx, classic)
    floor = PDUAL_ATOL_OBJECTIVE_FRACTION *
            abs(JuMP.objective_value(BMOPFTools.opf_model(reference)))
    compared = 0
    for key in opf_object_keys(reference; kind=:constraint)
        dual = try
            opf_physical_dual(reference, key)
        catch err
            err isa ArgumentError || rethrow()
            continue
        end
        scale = _pdual_reference_scale(classic, dual)
        other = opf_physical_dual(ctx, key).value
        @test isapprox(other * scale, dual.value * scale;
                       rtol = PDUAL_RTOL_MODE, atol = floor)
        compared += 1
    end
    return compared
end


# The bundled transformer fixtures hold only a transformer; give each a
# priced source on its primary, grounded neutrals, ratings and loads so the
# OPF has a nonzero objective and every transformer row has a dual.
function _pdual_transformer_case(file, edit!)
    net = JSON3.read(read(joinpath(pkgdir(BMOPFTools), "test", "data", file),
                          String), Dict{String,Any})
    for bus in values(net["bus"])
        "n" in bus["terminal_names"] && (bus["perfectly_grounded_terminals"] = ["n"])
    end
    edit!(net)
    return parse_bmopf(JSON3.write(net); from_string = true)
end

_pdual_source(bus, terms, v) = Dict{String,Any}("s" => Dict{String,Any}(
    "bus" => bus, "terminal_map" => terms,
    "v_magnitude" => fill(v, length(terms)),
    "v_angle" => [0.0, -120.0, 120.0][1:length(terms)],
    "cost" => fill(0.30, length(terms))))

_pdual_load(bus, terms, p) = Dict{String,Any}("bus" => bus,
    "terminal_map" => terms, "configuration" => "SINGLE_PHASE",
    "p_nom" => [p], "q_nom" => [0.3p])

const _PDUAL_TRANSFORMER_CASES = (
    "center_tap, T-model path" => ("ideal_center_tap.json", net -> begin
        net["voltage_source"] = _pdual_source("f", ["a"], 460.0)
        net["transformer"]["center_tap"]["x"]["s_rating"] = 50000.0
        net["load"] = Dict{String,Any}("l1" => _pdual_load("t", ["a", "n"], 2000.0),
            "l2" => _pdual_load("t", ["b", "n"], 1500.0),
            "l3" => _pdual_load("t", ["a", "b"], 3000.0))
    end),
    "center_tap, fixed-Yprim path" => ("ideal_center_tap.json", net -> begin
        net["voltage_source"] = _pdual_source("f", ["a"], 460.0)
        x = net["transformer"]["center_tap"]["x"]
        x["s_rating"] = 50000.0; x["r_series_to"] = 0.01; x["x_series_from"] = 0.04
        net["load"] = Dict{String,Any}("l1" => _pdual_load("t", ["a", "n"], 2000.0),
            "l2" => _pdual_load("t", ["b", "n"], 1500.0))
    end),
    "n_winding" => ("ideal_nwinding.json", net -> begin
        net["voltage_source"] = _pdual_source("w1", ["a"], 460.0)
        for w in net["transformer"]["n_winding"]["x"]["windings"]
            w["s_max"] = 50000.0; w["r_winding"] = 0.01
        end
        net["load"] = Dict{String,Any}("l2" => _pdual_load("w2", ["a", "n"], 2000.0),
            "l3" => _pdual_load("w3", ["a", "n"], 1000.0))
    end),
    "single_phase_autotransformer" => ("ideal_regulator.json", net -> begin
        net["voltage_source"] = _pdual_source("f", ["a"], 240.0)
        x = net["transformer"]["single_phase_autotransformer"]["x"]
        x["s_rating"] = 50000.0; x["r_series_from"] = 0.05
        net["load"] = Dict{String,Any}("l" => _pdual_load("t", ["a", "n"], 3000.0))
    end),
    "open_delta_regulator" => ("open_delta_shared_bond.json", net -> begin
        net["voltage_source"] = _pdual_source("h", ["a", "b", "c"], 230.0)
        net["transformer"]["open_delta_regulator"]["t"]["s_rating"] = 50000.0
        net["load"] = Dict{String,Any}(
            "la" => _pdual_load("l", ["a", "n"], 2000.0),
            "lb" => _pdual_load("l", ["b", "n"], 1500.0),
            "lc" => _pdual_load("l", ["c", "n"], 1000.0))
    end),
    "single_phase" => ("ideal_transformer_shunts.json", net -> begin
        net["voltage_source"] = _pdual_source("hv", ["a"], 400.0)
        x = net["transformer"]["single_phase"]["t"]
        x["v_nom_from"] = 400.0; x["s_rating"] = 50000.0
        x["r_series_from"] = 0.05; x["x_series_from"] = 0.1
        net["load"] = Dict{String,Any}("l" => _pdual_load("lv", ["a", "n"], 3000.0))
    end),
)

# SI, classic, custom and zone-local policies for a network: zone-local power
# bases follow the classic voltage bases, so they change exactly across the
# isolating transformers.
function _pdual_policies(net)
    classic = opf_bases(build_opf_model(net)).v_base
    levels = sort(unique(values(classic)); rev = true)
    power = Dict(v => 1e6 / 2.5^(i - 1) for (i, v) in enumerate(levels))
    return (
        si = OpfScaling(:si),
        classic = OpfScaling(:classic),
        custom = OpfScaling(voltage_bases = Dict(b => 0.5v for (b, v) in classic),
                            power_base = 2e5),
        zone = OpfScaling(voltage_bases = Dict(b => v for (b, v) in classic),
                          power_bases = Dict(b => power[v] for (b, v) in classic)),
    )
end

@testset "physical duals" begin
    @testset "same physical dual in every scaling mode" begin
        net = _pdual_der_feeder()
        si = _pdual_solve(net; scaling_policy = OpfScaling(:si))
        classic_bases = opf_bases(build_opf_model(net)).v_base
        policies = (
            classic = OpfScaling(:classic),
            custom = OpfScaling(
                voltage_bases = Dict(b => 0.5v for (b, v) in classic_bases),
                power_base = 2e5),
            zone = OpfScaling(
                voltage_bases = Dict(b => v for (b, v) in classic_bases),
                power_bases = Dict(b => (b == "mv" ? 1e6 : 4e5)
                                   for b in keys(classic_bases))),
        )
        classic = _pdual_solve(net; scaling_policy = policies.classic)
        for (name, policy) in pairs(policies)
            ctx = _pdual_solve(net; scaling_policy = policy)
            @test _pdual_compare_all(si, ctx, classic) > 0
        end

        # A power-bound row is stamped divided by its own bound σ (in the
        # model's power unit), so its raw dual is σ times the dual of the
        # unscaled row, and it is the same in every coordinate system up to
        # solver tolerance. The physical dual divides σ and the base back out.
        key = _pdual_key(si, :generator_p_upper, ("der1", 1))
        ext = Base.get_extension(BMOPFTools, :BMOPFOpfExt)
        σ(ctx) = ext._row_scale(BMOPFTools.opf_model(ctx), opf_object(ctx, key))
        p_max = net["generator"]["der1"]["p_max"][1]
        @test σ(si) == p_max
        @test σ(classic) ≈ p_max / opf_physical_scale(classic, :W; bus = "lv2") rtol = PDUAL_RTOL_IDENTITY
        @test isapprox(opf_dual(si, key; units = :model) / σ(si),
                       opf_physical_dual(si, key).value; rtol = PDUAL_RTOL_IDENTITY)
        @test isapprox(opf_dual(classic, key; units = :model) / σ(classic),
                       opf_physical_dual(classic, key).value *
                       opf_physical_scale(classic, :W; bus = "lv2");
                       rtol = PDUAL_RTOL_IDENTITY)
        @test isapprox(opf_dual(classic, key; units = :model),
                       opf_dual(si, key; units = :model); rtol = PDUAL_RTOL_MODE)

        # The default of opf_dual is the physical value; :model is the raw one.
        @test opf_dual(classic, key) == opf_physical_dual(classic, key).value
        @test opf_dual(classic, key; units = :model) ==
              JuMP.dual(opf_object(classic, key))
        @test_throws ArgumentError opf_dual(classic, key; units = :si)
    end

    @testset "transformer rows of every subtype" begin
        @testset "$name" for (name, (file, edit!)) in _PDUAL_TRANSFORMER_CASES
            net = _pdual_transformer_case(file, edit!)
            policies = _pdual_policies(net)
            si = _pdual_solve(net; scaling_policy = policies.si)
            classic = _pdual_solve(net; scaling_policy = policies.classic)
            @test JuMP.objective_value(BMOPFTools.opf_model(si)) > 0
            # Every transformer and n-winding row has a declared conversion.
            xf = filter(k -> occursin(r"^(transformer|nwind)_", String(k.family)),
                        opf_object_keys(si; kind = :constraint))
            @test !isempty(xf)
            @test all(k -> (opf_physical_dual(si, k); true), xf)
            for policy in (policies.classic, policies.custom, policies.zone)
                ctx = _pdual_solve(net; scaling_policy = policy)
                @test _pdual_compare_all(si, ctx, classic) > 0
            end
        end
    end

    @testset "central differences of the SI objective" begin
        net = _pdual_der_feeder()
        ctx = _pdual_solve(net)                 # classic per-unit

        cap = opf_physical_dual(ctx, _pdual_key(ctx, :generator_p_upper, ("der1", 1)))
        @test cap.unit == "objective_per_W" && cap.bus == "lv2"
        @test cap.value < 0            # a higher cap admits more cheap energy
        fd = _pdual_central_difference(net,
            (n, d) -> n["generator"]["der1"]["p_max"][1] += d, 10.0)
        @test isapprox(cap.value, fd; rtol = PDUAL_RTOL_DIFFERENCE)

        demand = opf_physical_dual(ctx, _pdual_key(ctx, :load_power_real, ("h1", 1)))
        @test demand.value > 0         # more demand costs more
        fd = _pdual_central_difference(net,
            (n, d) -> n["load"]["h1"]["p_nom"][1] += d, 10.0)
        @test isapprox(demand.value, fd; rtol = PDUAL_RTOL_DIFFERENCE)
    end

    @testset "voltage-magnitude bound: V² row and limit sensitivity" begin
        net = _pdual_voltage_cap_net()
        ctx = _pdual_solve(net)
        dual = opf_physical_dual(ctx, _pdual_key(ctx, :bus_voltage_upper, ("b1", 1)))
        @test dual.row_unit == :V2 && dual.unit == "objective_per_V2"
        @test dual.row_limit_unit == "objective_per_V"
        @test dual.row_limit_sensitivity < 0   # a higher cap admits more cheap export
        @test isapprox(dual.row_limit_sensitivity, 2 * 245.0 * dual.value;
                       rtol = PDUAL_RTOL_IDENTITY)
        fd = _pdual_central_difference(net,
            (n, d) -> n["bus"]["b1"]["v_max"][1] += d, 0.05)
        @test isapprox(dual.row_limit_sensitivity, fd; rtol = PDUAL_RTOL_DIFFERENCE)

        si = _pdual_solve(net; per_unit = false)
        @test isapprox(opf_physical_dual(si,
                           _pdual_key(si, :bus_voltage_upper, ("b1", 1))).value,
                       dual.value; rtol = PDUAL_RTOL_MODE)
    end

    @testset "a binding limit beside entries that mean no limit" begin
        # Three uncoupled phases: phase 1 is the case above, 2 and 3 carry a load only.
        # So phase 1 has the dual and the price of the single-phase case. Its generator
        # is between its limits, which makes the price its cost, 0.05.
        single = _pdual_voltage_cap_net()
        net = deepcopy(single)
        for b in values(net["bus"]); b["terminal_names"] = ["1", "2", "3", "n"]; end
        merge!(net["bus"]["b1"], Dict{String,Any}("v_min" => [-Inf, 200.0, -Inf], "v_max" => [245.0, Inf, Inf]))
        merge!(net["voltage_source"]["vs"], Dict{String,Any}("terminal_map" => ["1", "2", "3"],
            "v_magnitude" => fill(240.0, 3), "v_angle" => [0.0, -2π / 3, 2π / 3], "cost" => fill(0.30, 3)))
        net["linecode"]["lc"] = Dict{String,Any}("R_series_$(i)_$(j)" => i == j ? 0.2 : 0.0 for i in 1:3 for j in 1:3)
        merge!(net["line"]["l1"], Dict{String,Any}("terminal_map_from" => ["1", "2", "3"], "terminal_map_to" => ["1", "2", "3"]))
        for t in ("2", "3")
            net["load"]["ld$t"] = merge(deepcopy(net["load"]["ld"]), Dict{String,Any}("terminal_map" => [t, "n"]))
        end
        want = _pdual_solve(single)
        cap(ctx) = opf_physical_dual(ctx, _pdual_key(ctx, :bus_voltage_upper, ("b1", 1))).value
        for per_unit in (true, false)
            ctx = _pdual_solve(net; per_unit)
            rows = sort([(string(k.family), k.index) for k in opf_object_keys(ctx; kind = :constraint)
                         if startswith(string(k.family), "bus_v")])
            @test rows == [("bus_voltage_lower", ("b1", 2)), ("bus_voltage_upper", ("b1", 1))]
            @test isapprox(cap(ctx), cap(want); rtol = PDUAL_RTOL_MODE)
            report = opf_marginal_prices(ctx)
            @test report.status == :assessed
            price(id) = only(p for p in report.port_prices if p.component_id == id).active_price
            @test isapprox(price("ld"), 0.05; rtol = PDUAL_RTOL_DIFFERENCE)
            @test price("ld2") > 0.30       # imported, with losses
        end
    end

    @testset "limit sensitivities per hour when a period is not one hour long" begin
        # Both feeders export a real current I = (v - 240)/0.2 over 0.2 Ω at
        # unity power factor, so the period's cost rate (currency/h) is
        #   f = [0.30·(-240·I) + 0.05·(2000 + v·I)]/1000,  v = 240 + 0.2·I.
        # Differentiating by the one binding limit gives, per hour,
        #   ∂f/∂v = [-0.30·240 + 0.05·(2v - 240)]/(0.2·1000)   (voltage cap)
        #   ∂f/∂I = [-0.30·240 + 0.05·(240 + 0.4·I)]/1000      (line rating)
        # whatever the durations. The two unequal durations, both different
        # from 1 h, reject any power of the duration left in a sensitivity.
        durations = [2.0, 0.25]
        optimizer = optimizer_with_attributes(Ipopt.Optimizer,
                                              "print_level" => 0, "tol" => 1e-10)
        solve(nets; kw...) = solve_multiperiod_opf(nets; duration_hours = durations,
                                                   optimizer, kw...)
        row(period, family, index) = only(filter(r -> r["index"] == index,
            period["duals"]["families"][family]["rows"]))

        caps = [245.0, 246.0]
        rating = 10.0
        for per_unit in (false, true)
            r = solve(_pdual_voltage_cap_net.(caps); duals = true, per_unit)
            @test r["termination_status"] in SOLVED_STATUSES
            for (k, v) in enumerate(caps)
                cap = row(r["periods"][k], "bus_voltage_upper", ["b1", 1])
                per_volt = (-0.30 * 240 + 0.05 * (2v - 240)) / (0.2 * 1000)
                @test cap["row_limit_unit"] == "objective_per_V"
                @test isapprox(cap["row_limit_sensitivity"], per_volt;
                               rtol = PDUAL_RTOL_CLOSED_FORM)
                @test isapprox(cap["row_limit_sensitivity"], 2v * cap["value"];
                               rtol = PDUAL_RTOL_IDENTITY)

                # Moving one period's cap moves the joint objective by that
                # period's duration times its sensitivity per hour.
                δ = 0.05
                moved(d) = solve(_pdual_voltage_cap_net.(
                    [j == k ? c + d : c for (j, c) in enumerate(caps)]);
                    per_unit)["objective"]
                fd = (moved(δ) - moved(-δ)) / (2δ)
                @test isapprox(durations[k] * cap["row_limit_sensitivity"], fd;
                               rtol = PDUAL_RTOL_DIFFERENCE)
            end

            # The normalized cone: its contribution plus that of the box
            # bounds the same rating sets on the current components.
            r = solve([_pdual_line_rating_net(rating) for _ in durations];
                      duals = true, per_unit)
            @test r["termination_status"] in SOLVED_STATUSES
            for period in r["periods"]
                cone = row(period, "line_current_thermal", ["l1", "from", 1])
                box = sum(sign * row(period, "$(c)_fr_$(side)_bound", ["l1", 1])["value"]
                          for c in ("cr", "ci"), (side, sign) in (("upper", 1), ("lower", -1)))
                per_ampere = (-0.30 * 240 + 0.05 * (240 + 0.4 * rating)) / 1000
                @test isapprox(cone["row_limit_sensitivity"] + box, per_ampere;
                               rtol = PDUAL_RTOL_CLOSED_FORM)
            end
        end
    end

    @testset "voltage unbalance factor: the dual of the row before its division by u²" begin
        # |V2|² ≤ u²|V1|² + b: moving u moves the right-hand side by 2u|V1|², so
        # ∂f*/∂u = 2u|V1|²·(∂f*/∂b), checked against re-solves at u ± δ.
        net = _pdual_vuf_net(0.002)
        pu = _pdual_solve(net)
        si = _pdual_solve(net; per_unit = false)
        key = _pdual_key(pu, :bus_voltage_unbalance_factor, "b1")
        dual = opf_physical_dual(pu, key)
        @test dual.row_unit == :V2 && dual.unit == "objective_per_V2"
        @test dual.value < 0               # a looser limit costs less
        @test isapprox(opf_physical_dual(si, key).value, dual.value;
                       rtol = PDUAL_RTOL_MODE)
        v1 = BMOPFTools.opf_report_sequence_voltage(pu, "b1"; component = :positive)
        fd = _pdual_central_difference(net,
            (n, d) -> n["bus"]["b1"]["vuf_max"] += d, 2e-5)
        @test isapprox(2 * 0.002 * abs(v1)^2 * dual.value, fd;
                       rtol = PDUAL_RTOL_DIFFERENCE)

        # A zero limit is V2 = 0: two component rows, with duals per volt.
        zero_net = _pdual_vuf_net(0.0)
        zpu = opf_physical_dual(_pdual_solve(zero_net), key)
        zsi = opf_physical_dual(_pdual_solve(zero_net; per_unit = false), key)
        @test zpu.row_unit == :V && length(zpu.value) == 2
        @test isapprox(zpu.value, zsi.value; rtol = PDUAL_RTOL_MODE)
    end

    @testset "$field: the dual of its cone and the sensitivity to the cap" for
            (field, family, component) in (
                ("vneg_max", :bus_negative_sequence_upper, :negative),
                ("vzero_max", :bus_zero_sequence_upper, :zero))
        # The cap enters one row, so the row's limit sensitivity is ∂f*/∂cap,
        # checked against re-solves at cap ± δ.
        cap = 0.5
        net = _pdual_sequence_net(field, cap)
        fd = _pdual_central_difference(net, (n, d) -> n["bus"]["b1"][field] += d, 5e-3)
        for per_unit in (true, false)
            ctx = _pdual_solve(net; per_unit)
            @test isapprox(abs(BMOPFTools.opf_report_sequence_voltage(ctx, "b1"; component)),
                           cap; rtol = PDUAL_RTOL_MODE)     # the cap binds
            dual = opf_physical_dual(ctx, _pdual_key(ctx, family, "b1"))
            @test dual.row_unit == :dimensionless && dual.bus == "b1"
            @test dual.row_limit_unit == "objective_per_V"
            @test dual.row_limit_sensitivity < 0             # a looser cap costs less
            @test isapprox(dual.row_limit_sensitivity, fd; rtol = PDUAL_RTOL_DIFFERENCE)
            table = opf_physical_duals(ctx)
            @test haskey(table["families"], String(family))
            @test !haskey(table["unsupported_families"], String(family))
            # The price decomposition reads the row's name: a binding cap on a
            # sequence voltage is a voltage limit, not an unclassified one.
            prices = opf_marginal_prices(ctx; decompose=true)
            @test prices.decomposition["status"] == "assessed"
            for port in prices.port_prices
                port.component_type == :generator || continue
                @test abs(port.components[:voltage]) > PDUAL_PRICE_PART_MIN
                @test iszero(port.components[:other])
            end
        end

        # A zero cap is two component rows, with duals per volt.
        zero_net = _pdual_sequence_net(field, 0.0)
        zpu, zsi = (opf_physical_dual(ctx, _pdual_key(ctx, family, "b1")) for
                    ctx in (_pdual_solve(zero_net), _pdual_solve(zero_net; per_unit = false)))
        @test zpu.row_unit == :V && zpu.bus == "b1" && length(zpu.value) == 2
        @test zpu.row_limit_sensitivity === nothing
        @test isapprox(zpu.value, zsi.value; rtol = PDUAL_RTOL_MODE)
    end

    @testset "$name: generator rating against a central difference" for
            (name, family, field, entry, delta, edits) in _PDUAL_GENERATOR_LIMITS
        # A cheap generator exports until the rating binds. A phase current
        # rating also sets the box ±i_max on the current's components, so its
        # sensitivity is the sum over the circle and that box.
        net = _pdual_generator_net(edits)
        fd = _pdual_central_difference(net,
            (n, d) -> n["generator"]["g1"][field][entry] += d, delta)
        @test fd < 0                                  # a larger rating costs less
        unit = field == "s_max" ? "objective_per_VA" : "objective_per_A"
        for per_unit in (true, false)
            ctx = _pdual_solve(net; per_unit)
            circle = opf_physical_dual(ctx, _pdual_key(ctx, family, ("g1", entry)))
            @test circle.row_unit == :dimensionless && circle.bus == "b1"
            @test circle.row_limit_unit == unit
            box = family != :generator_current_thermal ? 0.0 :
                sum(opf_physical_dual(ctx, _pdual_key(ctx, bound, ("g1", entry))).value *
                    (endswith(String(bound), "upper_bound") ? 1 : -1)
                    for bound in (:crg_upper_bound, :crg_lower_bound,
                                  :cig_upper_bound, :cig_lower_bound))
            @test isapprox(circle.row_limit_sensitivity + box, fd;
                           rtol = PDUAL_RTOL_DIFFERENCE)
            table = opf_physical_duals(ctx)
            @test haskey(table["families"], String(family))
            @test !haskey(table["unsupported_families"], String(family))
        end
    end

    @testset "a binding generator current rating is priced as a device limit" begin
        ctx = _pdual_solve(_pdual_generator_net(Dict("i_max" => [12.0, 12.0, 12.0, 50.0])))
        prices = opf_marginal_prices(ctx; decompose=true)
        @test prices.decomposition["status"] == "assessed"
        ports = [p for p in prices.port_prices if p.component_type == :generator]
        @test length(ports) == 3
        @test all(p -> abs(p.components[:device]) > PDUAL_PRICE_PART_MIN, ports)
        @test all(p -> iszero(p.components[:other]), ports)
    end

    @testset "a zero generator rating: two component duals" begin
        for (family, field, value, index, unit) in (
                (:generator_neutral_current_thermal, "i_max", [50.0, 50.0, 50.0, 0.0], 4, :A),
                (:generator_power_circle, "s_max", zeros(3), 1, :VA))
            net = _pdual_generator_net(Dict(field => value, "p_min" => fill(-8000.0, 3)))
            pu, si = (opf_physical_dual(ctx, _pdual_key(ctx, family, ("g1", index))) for
                      ctx in (_pdual_solve(net), _pdual_solve(net; per_unit = false)))
            @test pu.row_unit == unit && pu.bus == "b1" && length(pu.value) == 2
            @test pu.row_limit_sensitivity === nothing
            @test isapprox(pu.value, si.value; rtol = PDUAL_RTOL_MODE)
        end
    end

    @testset "DC rows" begin
        net = _pdual_dc_feeder()
        pu = _pdual_solve(net)
        si = _pdual_solve(net; per_unit = false)
        @test _pdual_compare_all(si, pu, pu) > 0
        load = opf_physical_dual(pu, _pdual_key(pu, :dc_load_power, "dl"))
        @test load.domain == :dc && load.bus == "dcB" && load.value > 0
        fd = _pdual_central_difference(net,
            (n, d) -> n["dc_load"]["dl"]["p"] += d, 10.0)
        @test isapprox(load.value, fd; rtol = PDUAL_RTOL_DIFFERENCE)
        # Every native row of the AC/DC case has a declared conversion.
        @test isempty(_pdual_unsupported(pu))
        kcl = opf_physical_dual(pu, _pdual_key(pu, :kcl_dc, ("dcB", "p")))
        @test kcl.unit == "objective_per_A" && kcl.domain == :dc
        # Ohm's law on a negative resistance is a current row, as on a positive.
        net["dc_branch"]["line"]["r"] = [-0.5]
        pu = _pdual_solve(net)
        si = _pdual_solve(net; per_unit = false)
        @test _pdual_compare_all(si, pu, pu) > 0
        ohm = opf_physical_dual(pu, _pdual_key(pu, :dc_branch_voltage_drop, ("line", 1)))
        @test ohm.row_unit == :A && ohm.domain == :dc
    end

    @testset "maximizing −f flips the sensitivity" begin
        net = _pdual_der_feeder()
        ctx_min = _pdual_solve(net)
        ctx_max = build_opf_model(net)
        model = BMOPFTools.opf_model(ctx_max)
        JuMP.set_silent(model)
        JuMP.set_attribute(model, "tol", 1e-10)
        JuMP.@objective(model, Max, -JuMP.objective_function(model))
        optimize_opf!(ctx_max)
        @test JuMP.termination_status(model) == MOI.LOCALLY_SOLVED
        for (family, index) in ((:generator_p_upper, ("der1", 1)),
                                (:load_power_real, ("h1", 1)))
            lo = opf_physical_dual(ctx_min, _pdual_key(ctx_min, family, index))
            hi = opf_physical_dual(ctx_max, _pdual_key(ctx_max, family, index))
            @test isapprox(hi.value, -lo.value; rtol = PDUAL_RTOL_MODE)
        end
    end

    @testset "normalized cones need no conversion" begin
        net = _pdual_der_feeder()
        ctx = _pdual_solve(net)
        key = first(filter(k -> k.family == :line_current_thermal,
                           opf_object_keys(ctx; kind=:constraint)))
        dual = opf_physical_dual(ctx, key)
        @test dual.row_unit == :dimensionless
        @test dual.bus == net["line"][key.index[1]]["bus_from"]
        sign = JuMP.objective_sense(BMOPFTools.opf_model(ctx)) == MOI.MIN_SENSE ? 1 : -1
        @test dual.value == sign * opf_dual(ctx, key; units = :model)
        @test dual.row_limit_unit == "objective_per_A"
    end

    @testset "rating sensitivity sums every row and bound the rating sets" begin
        # The 10 A rating sets the line's magnitude cone and the box bounds
        # ±10 A on its rectangular series-current components. With the
        # current real at the optimum the cone and the real-component bound
        # are active together, so the multiplier may be split between them.
        fd = _pdual_central_difference(_pdual_line_rating_net(10.0),
            (n, d) -> n["linecode"]["lc"]["i_max"][1] += d, 0.01)
        for per_unit in (false, true)
            ctx = _pdual_solve(_pdual_line_rating_net(10.0); per_unit)
            cone = opf_physical_dual(ctx, _pdual_key(ctx, :line_current_thermal,
                                                     ("l1", :from, 1)))
            @test cone.row_limit_unit == "objective_per_A"
            box = sum(opf_physical_dual(ctx, _pdual_key(ctx, family, ("l1", 1))).value *
                      (endswith(String(family), "upper_bound") ? 1 : -1)
                      for family in (:cr_fr_upper_bound, :cr_fr_lower_bound,
                                     :ci_fr_upper_bound, :ci_fr_lower_bound))
            @test isapprox(cone.row_limit_sensitivity + box, fd;
                           rtol = PDUAL_RTOL_RATING)
        end
    end

    @testset "rating sensitivity of a binding transformer limit" begin
        # The DER exports through the 10 kV / 400 V transformer until its
        # rating binds; each phase's circle is limited to s_rating / 3.
        net = _pdual_der_feeder()
        der = net["generator"]["der1"]
        der["p_max"] = fill(40000.0, 3)
        der["q_min"] = fill(-20000.0, 3); der["q_max"] = fill(20000.0, 3)
        net["transformer"]["delta_wye"]["sub"]["s_rating"] = 60000.0
        fd = _pdual_central_difference(net,
            (n, d) -> n["transformer"]["delta_wye"]["sub"]["s_rating"] += d, 30.0)
        classic_bases = opf_bases(build_opf_model(net)).v_base
        zone = OpfScaling(
            voltage_bases = Dict(b => v for (b, v) in classic_bases),
            power_bases = Dict(b => (b == "mv" ? 1e6 : 4e5) for b in keys(classic_bases)))
        for policy in (OpfScaling(:si), OpfScaling(:classic), zone)
            ctx = _pdual_solve(net; scaling_policy = policy)
            circles = [opf_physical_dual(ctx, _pdual_key(ctx,
                           :transformer_apparent_power_circle, ("sub", "to", k)))
                       for k in 1:3]
            @test all(c -> c.row_limit_unit == "objective_per_VA" && c.bus == "lv0", circles)
            @test all(c -> c.row_limit_sensitivity < 0, circles)
            @test isapprox(sum(c.row_limit_sensitivity for c in circles) / 3, fd;
                           rtol = PDUAL_RTOL_DIFFERENCE)
        end
    end

    @testset "native coverage: current boxes and voltage-dependent loads" begin
        # Ratings on a generator and a transformer add box bounds on their
        # current components; three load models add their auxiliary rows.
        der = _pdual_der_feeder()
        der["generator"]["der1"]["i_max"] = fill(30.0, 4)
        der["transformer"]["delta_wye"]["sub"]["i_max_to"] = fill(800.0, 4)
        loads = Dict(
            "constant_impedance" => Dict{String,Any}("model" => "constant_impedance",
                                                     "v_nom" => [230.0]),
            "zip" => Dict{String,Any}("model" => "zip", "v_nom" => [230.0],
                "alpha_z" => [0.3], "alpha_i" => [0.3], "alpha_p" => [0.4],
                "beta_z" => [0.5], "beta_i" => [0.2], "beta_p" => [0.3]),
            "exponential" => Dict{String,Any}("model" => "exponential",
                "v_nom" => [230.0], "gamma_p" => [1.5], "gamma_q" => [2.0]),
        )
        cases = Any[der]
        for fields in values(loads)
            net = _pdual_voltage_cap_net()
            merge!(net["load"]["ld"], fields)
            push!(cases, net)
        end
        for net in cases
            policies = _pdual_policies(net)
            si = _pdual_solve(net; scaling_policy = policies.si)
            classic = _pdual_solve(net; scaling_policy = policies.classic)
            @test isempty(_pdual_unsupported(si))
            for policy in (policies.classic, policies.zone)
                @test _pdual_compare_all(si,
                    _pdual_solve(net; scaling_policy = policy), classic) > 0
            end
        end
    end

    @testset "zero-radius cap: a vector dual in amperes" begin
        # A zero neutral rating is stamped as component equalities on the
        # neutral current instead of a normalized cone.
        net = _pdual_der_feeder()
        line = net["line"]["f2"]
        line["i_max"] = Float64.(net["linecode"][line["linecode"]]["i_max"])
        line["i_max"][end] = 0.0
        policies = _pdual_policies(net)
        si = _pdual_solve(net; scaling_policy = policies.si)
        key = _pdual_key(si, :line_current_thermal, ("f2", :from, 4))
        ref = opf_physical_dual(si, key)
        @test ref.row_unit == :A && ref.unit == "objective_per_A" && ref.bus == "lv1"
        @test ref.value isa Vector{Float64} && length(ref.value) == 2
        @test ref.row_limit_sensitivity === nothing
        @test opf_dual(si, key) == ref.value
        for policy in (policies.classic, policies.zone)
            ctx = _pdual_solve(net; scaling_policy = policy)
            @test isapprox(opf_physical_dual(ctx, key).value, ref.value;
                           rtol = PDUAL_RTOL_MODE)
        end
    end

    @testset "explicit rejection outside the supported domain" begin
        net = _pdual_der_feeder()
        ctx = _pdual_solve(net)
        # A row a hook registers under its own family has no declared unit.
        hooked = build_opf_model(net; model_hook! = c -> BMOPFTools.register_opf_constraint!(
            c, :custom_cap, "g1", JuMP.@constraint(BMOPFTools.opf_model(c),
                opf_object(c, OpfModelKey(:variable, :vr, ("lv2", "a"))) <= 10.0)))
        JuMP.set_silent(BMOPFTools.opf_model(hooked))
        optimize_opf!(hooked)
        custom = OpfModelKey(:constraint, :custom_cap, "g1")
        @test_throws ArgumentError opf_physical_dual(hooked, custom)
        @test_throws ArgumentError opf_dual(hooked, custom)
        @test isfinite(opf_dual(hooked, custom; units = :model))
        # A hook family that only looks like a transformer row, with no index.
        lookalike = build_opf_model(net; model_hook! = c -> BMOPFTools.register_opf_object!(
            c, OpfModelKey(:constraint, :transformer_custom_cap),
            JuMP.@constraint(BMOPFTools.opf_model(c),
                opf_object(c, OpfModelKey(:variable, :vr, ("lv2", "a"))) <= 10.0)))
        JuMP.set_silent(BMOPFTools.opf_model(lookalike))
        optimize_opf!(lookalike)
        @test_throws ArgumentError opf_physical_dual(lookalike,
            OpfModelKey(:constraint, :transformer_custom_cap))
        variable = first(opf_object_keys(ctx; kind=:variable))
        @test_throws ArgumentError opf_physical_dual(ctx, variable)

        unsolved = build_opf_model(net)
        @test_throws ArgumentError opf_physical_dual(unsolved,
            _pdual_key(unsolved, :load_power_real, ("h1", 1)))

        no_objective = build_opf_model(net; add_objective = false)
        JuMP.set_silent(BMOPFTools.opf_model(no_objective))
        optimize_opf!(no_objective)
        @test_throws ArgumentError opf_physical_dual(no_objective,
            _pdual_key(no_objective, :load_power_real, ("h1", 1)))
    end

    @testset "result export" begin
        net = _pdual_der_feeder()
        optimizer = optimizer_with_attributes(Ipopt.Optimizer,
            "print_level" => 0, "tol" => 1e-10)
        exports = Dict(per_unit => solve_opf(net; optimizer, per_unit,
                                              duals = true)["duals"]
                       for per_unit in (false, true))
        si, pu = exports[false], exports[true]
        @test si["status"] == pu["status"] == "assessed"
        @test si["schema"] == "bmopftools.physical_duals/v1"
        @test keys(si["families"]) == keys(pu["families"])
        @test si["unsupported_families"] == pu["unsupported_families"]
        cap = pu["families"]["generator_p_upper"]
        @test all(r -> r["unit"] == "objective_per_W" && r["row_unit"] == "W",
                  cap["rows"])
        rows = Dict(Tuple(r["index"]) => r["value"] for r in cap["rows"])
        ref = Dict(Tuple(r["index"]) => r["value"]
                   for r in si["families"]["generator_p_upper"]["rows"])
        @test isapprox(rows[("der1", 1)], ref[("der1", 1)]; rtol = PDUAL_RTOL_MODE)

        # The table holds exactly what opf_physical_dual returns, and counts
        # every registered row it leaves out.
        ctx = _pdual_solve(net)
        table = opf_physical_duals(ctx)
        n_rows = sum(length(f["rows"]) for f in values(table["families"]))
        n_out = sum(values(table["unsupported_families"]); init = 0)
        n_constraints = count(k -> opf_object(ctx, k) isa JuMP.ConstraintRef,
                              opf_object_keys(ctx; kind = :constraint))
        @test n_rows + n_out == n_constraints
        # Rows within a family are in the order of their printed index.
        for (family, entry) in table["families"]
            @test issorted(entry["rows"]; by = r -> repr(Tuple(r["index"])))
        end
        first_row = first(table["families"]["load_power_real"]["rows"])
        key = _pdual_key(ctx, :load_power_real, Tuple(first_row["index"]))
        @test first_row["value"] == opf_dual(ctx, key)
        @test extract_result(ctx; duals = true)["duals"]["families"] ==
              table["families"]

        back = JSON3.read(JSON3.write(table), Dict{String,Any})
        @test back["families"]["load_power_real"]["rows"][1]["value"] ==
              first_row["value"]

        no_objective = build_opf_model(net; add_objective = false)
        JuMP.set_silent(BMOPFTools.opf_model(no_objective))
        optimize_opf!(no_objective)
        empty = opf_physical_duals(no_objective)
        @test empty["status"] == "inapplicable" && isempty(empty["families"])
        @test !isempty(empty["reason"])
    end

    @testset "result export: per-row units, index arrays, hook families" begin
        # A zero-rated neutral among positive-rated phases: one family, two
        # row forms (normalized cones and a vector equality in amperes).
        net = _pdual_der_feeder()
        line = net["line"]["f2"]
        line["i_max"] = Float64.(net["linecode"][line["linecode"]]["i_max"])
        line["i_max"][end] = 0.0
        table = opf_physical_duals(_pdual_solve(net))
        rows = table["families"]["line_current_thermal"]["rows"]
        neutral = only(filter(r -> r["index"] == Any["f2", "from", 4], rows))
        phase = first(filter(r -> r["index"] == Any["f2", "from", 1], rows))
        @test neutral["unit"] == "objective_per_A" && neutral["row_unit"] == "A"
        @test neutral["value"] isa Vector && length(neutral["value"]) == 2
        @test phase["row_unit"] == "dimensionless"
        @test phase["row_limit_unit"] == "objective_per_A"
        @test !haskey(table["families"]["line_current_thermal"], "unit")

        # A scalar index is a one-element array.
        dc = opf_physical_duals(_pdual_solve(_pdual_dc_feeder()))
        @test only(dc["families"]["dc_load_power"]["rows"])["index"] == Any["dl"]

        # A hook family that looks like a transformer row, with no index, is
        # counted as unsupported; the solve and the export complete.
        hook = c -> BMOPFTools.register_opf_object!(c,
            OpfModelKey(:constraint, :transformer_custom_cap),
            JuMP.@constraint(BMOPFTools.opf_model(c),
                opf_object(c, OpfModelKey(:variable, :vr, ("lv2", "a"))) <= 10.0))
        result = solve_opf(_pdual_der_feeder(); model_hook! = hook, duals = true,
            optimizer = optimizer_with_attributes(Ipopt.Optimizer, "print_level" => 0))
        @test result["duals"]["status"] == "assessed"
        @test result["duals"]["unsupported_families"] ==
              Dict{String,Any}("transformer_custom_cap" => 1)
    end

    @testset "serialization" begin
        net = _pdual_voltage_cap_net()
        ctx = _pdual_solve(net)
        dual = opf_physical_dual(ctx, _pdual_key(ctx, :bus_voltage_upper, ("b1", 1)))
        back = JSON3.read(JSON3.write(dual))
        @test back.value == dual.value
        @test back.unit == dual.unit
        @test back.row_unit == String(dual.row_unit)
        @test back.row_limit_sensitivity == dual.row_limit_sensitivity
        @test back.bus == "b1"
    end
end
