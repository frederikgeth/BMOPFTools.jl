# opf_physical_dual: a constraint dual expressed as the sensitivity of the
# optimal objective to the row's right-hand side in SI units.
#
# Evidence, independent of the conversion under test:
#   * central finite differences of the SI objective under an SI perturbation
#     of the right-hand side (generator cap, load demand, DC load, voltage cap);
#   * the same physical dual from SI, classic, custom and zone-local solves,
#     whose raw duals differ by orders of magnitude;
#   * minimizing f and maximizing −f describe one problem, so their
#     sensitivities differ only in sign.

using Test
using BMOPFTools
using JuMP
using Ipopt
using JSON3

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

        # The raw duals differ by the row base; the physical ones do not.
        key = _pdual_key(si, :generator_p_upper, ("der1", 1))
        @test opf_dual(si, key; units = :model) == opf_physical_dual(si, key).value
        @test isapprox(opf_dual(classic, key; units = :model),
                       opf_physical_dual(classic, key).value *
                       opf_physical_scale(classic, :W; bus = "lv2");
                       rtol = PDUAL_RTOL_IDENTITY)
        @test abs(opf_dual(classic, key; units = :model) / opf_dual(si, key; units = :model)) > 1e5

        # The default of opf_dual is the physical value; :model is the raw one.
        @test opf_dual(classic, key) == opf_physical_dual(classic, key).value
        @test opf_dual(classic, key; units = :model) ==
              JuMP.dual(opf_object(classic, key))
        @test_throws ArgumentError opf_dual(classic, key; units = :si)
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
        @test dual.limit_unit == "objective_per_V"
        @test dual.limit_sensitivity < 0   # a higher cap admits more cheap export
        @test isapprox(dual.limit_sensitivity, 2 * 245.0 * dual.value;
                       rtol = PDUAL_RTOL_IDENTITY)
        fd = _pdual_central_difference(net,
            (n, d) -> n["bus"]["b1"]["v_max"][1] += d, 0.05)
        @test isapprox(dual.limit_sensitivity, fd; rtol = PDUAL_RTOL_DIFFERENCE)

        si = _pdual_solve(net; per_unit = false)
        @test isapprox(opf_physical_dual(si,
                           _pdual_key(si, :bus_voltage_upper, ("b1", 1))).value,
                       dual.value; rtol = PDUAL_RTOL_MODE)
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
        kcl = opf_physical_dual(pu, _pdual_key(pu, :kcl_dc, ("dcB", "p")))
        @test kcl.unit == "objective_per_A" && kcl.domain == :dc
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
        @test dual.row_unit == :dimensionless && dual.bus === nothing
        sign = JuMP.objective_sense(BMOPFTools.opf_model(ctx)) == MOI.MIN_SENSE ? 1 : -1
        @test dual.value == sign * opf_dual(ctx, key; units = :model)
        @test dual.limit_sensitivity === nothing
    end

    @testset "explicit rejection outside the supported domain" begin
        net = _pdual_der_feeder()
        ctx = _pdual_solve(net)
        transformer = first(filter(k -> k.family == :transformer_voltage_real,
                                   opf_object_keys(ctx; kind=:constraint)))
        @test_throws ArgumentError opf_physical_dual(ctx, transformer)
        @test_throws ArgumentError opf_dual(ctx, transformer)
        @test isfinite(opf_dual(ctx, transformer; units = :model))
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

    @testset "serialization" begin
        net = _pdual_voltage_cap_net()
        ctx = _pdual_solve(net)
        dual = opf_physical_dual(ctx, _pdual_key(ctx, :bus_voltage_upper, ("b1", 1)))
        back = JSON3.read(JSON3.write(dual))
        @test back.value == dual.value
        @test back.unit == dual.unit
        @test back.row_unit == String(dual.row_unit)
        @test back.limit_sensitivity == dual.limit_sensitivity
        @test back.bus == "b1"
    end
end
