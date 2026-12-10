# Guards around inverter power priority and Volt-var capability:
# `priority` (only REACTIVE is modeled), W.DOM.VOLT_VAR_EXCEEDS_CAPABILITY,
# the refused Volt-var active-power gates, and the declared droop window
# shared by the OPF builder and the profiler.
#
# Expected values are closed forms from the AS/NZS 4777.2:2020 Australia A
# curve (207/220/240/258 V to +44/0/0/-60 % of the rating) and Pythagoras.

import JSON3

const PG_S = 5250.0                                   # VA
const PG_Q253 = -0.60PG_S * (253.0 - 240.0) / 18.0    # var at the 253 V limit

# A source and one PV bus with statutory phase-to-neutral limits.
function pg_net(; p=(0.0, PG_S), priority=nothing, gates=Dict{String,Any}(),
                topology="SINGLE_PHASE")
    vv = merge(Dict{String,Any}("breakpoints" => [207.0, 220.0, 240.0, 258.0],
        "q_limits" => [-0.6, 0.44], "q_unit" => "VA_FRACTION", "q_ref" => "VAR_MAX"), gates)
    cp = Dict{String,Any}("volt_var" => vv)
    priority === nothing || (cp["priority"] = priority)
    lc = Dict{String,Any}("R_series_1_1" => 4e-4, "R_series_2_2" => 4e-4, "R_series_1_2" => 0.0,
        "R_series_2_1" => 0.0, "X_series_1_1" => 3e-4, "X_series_2_2" => 3e-4,
        "X_series_1_2" => 0.0, "X_series_2_1" => 0.0)
    Dict{String,Any}(
        "bus" => Dict{String,Any}(
            "src" => Dict{String,Any}("terminal_names" => ["a", "n"],
                                      "perfectly_grounded_terminals" => ["n"]),
            "b" => Dict{String,Any}("terminal_names" => ["a", "n"], "vpn_min" => [216.2],
                                    "vpn_max" => [253.0], "v_min" => [200.0], "v_max" => [270.0])),
        "voltage_source" => Dict{String,Any}("s" => Dict{String,Any}("bus" => "src",
            "terminal_map" => ["a"], "v_magnitude" => [230.0], "v_angle" => [0.0])),
        "linecode" => Dict{String,Any}("lc" => lc),
        "line" => Dict{String,Any}("l" => Dict{String,Any}("bus_from" => "src", "bus_to" => "b",
            "terminal_map_from" => ["a", "n"], "terminal_map_to" => ["a", "n"],
            "linecode" => "lc", "length" => 100.0)),
        "control_profile" => Dict{String,Any}("vv" => cp),
        "ibr" => Dict{String,Any}("pv" => Dict{String,Any}("bus" => "b",
            "terminal_map" => ["a", "n"], "topology" => topology, "prime_mover" => "PV",
            "s_max" => [PG_S], "p_min" => [p[1]], "p_max" => [p[2]], "control_profile" => "vv")))
end
codes(f, code) = [x for x in f if x.code == code]
domain(net) = (f = Finding[]; domain_rules_check(net, f); f)
integrity(net) = (f = Finding[]; integrity_check(net, f); f)

@testset "Declared droop window" begin
    B = BMOPFTools
    net = pg_net()
    @test B._declared_droop_window(net, "b", "a", "n") == (216.2, 253.0)       # vpn
    @test B._declared_droop_window(net, "b", "a", nothing) == (200.0, 270.0)   # v (to ground)
    delete!(net["bus"]["b"], "vpn_min")
    @test B._declared_droop_window(net, "b", "a", "n") == (0.0, 253.0)         # no lower limit
    delete!(net["bus"]["b"], "vpn_max")
    @test B._declared_droop_window(net, "b", "a", "n") === nothing             # no upper limit
    # Phase pairs index (i < j) over the phases: ab, ac, bc.
    three = Dict{String,Any}("bus" => Dict{String,Any}("b" => Dict{String,Any}(
        "terminal_names" => ["a", "b", "c", "n"], "vpp_min" => [370.0, 371.0, 372.0],
        "vpp_max" => [440.0, 441.0, 442.0])))
    @test B._declared_droop_window(three, "b", "c", "b") == (372.0, 442.0)
    @test B._declared_droop_window(three, "b", "c", "a") == (371.0, 441.0)
    @test B._declared_droop_window(three, "b", "x", "a") === nothing
end

@testset "Coil window follows the monitored magnitude" begin
    B = BMOPFTools
    spec(ref) = (voltage_reference=ref,)
    net = pg_net()
    inv = net["ibr"]["pv"]
    @test B._ibr_coil_droop_window(net, inv, 1, spec("PN_PER_PHASE")) == ((216.2, 253.0), true)
    @test B._ibr_coil_droop_window(net, inv, 1, spec("PG_PER_PHASE")) == ((200.0, 270.0), false)
    # Four-leg: per phase against the neutral, or the mean when averaged.
    net["bus"]["b"]["terminal_names"] = ["a", "b", "n"]
    net["bus"]["b"]["vpn_min"] = [216.2, 220.0]; net["bus"]["b"]["vpn_max"] = [253.0, 250.0]
    four = Dict{String,Any}("bus" => "b", "terminal_map" => ["a", "b", "n"], "topology" => "FOUR_LEG")
    @test B._ibr_coil_droop_window(net, four, 2, spec("PN_PER_PHASE")) == ((220.0, 250.0), true)
    w, applies = B._ibr_coil_droop_window(net, four, 1, spec("PN_AVERAGED"))
    @test w[1] ≈ (216.2 + 220.0) / 2 rtol=RTOL_IDENTITY
    @test w[2] ≈ (253.0 + 250.0) / 2 rtol=RTOL_IDENTITY
    @test applies === false
    # The IBR-level aggregation overrides the reference's.
    four["voltage_aggregation"] = "AVERAGE"
    @test last(B._ibr_coil_droop_window(net, four, 1, spec("PN_PER_PHASE"))) === false
end

@testset "W.DOM.VOLT_VAR_EXCEEDS_CAPABILITY" begin
    # P pinned at the rating: at 253 V the curve needs √(s² − Q²) of room
    # below s, so P is short by s − √(s² − Q²) W.
    f = codes(domain(pg_net(p=(PG_S, PG_S))), "W.DOM.VOLT_VAR_EXCEEDS_CAPABILITY")
    @test length(f) == 1
    coil = only(f[1].detail["coils"])
    @test coil["limit"] == "s_max" && coil["excess_unit"] == "W"
    @test coil["witness_V"] == 253.0
    @test coil["excess"] ≈ PG_S - sqrt(PG_S^2 - PG_Q253^2) rtol=RTOL_IDENTITY
    @test coil["window_V"] == [216.2, 253.0]
    # Serialization: the evidence survives JSON.
    @test JSON3.read(JSON3.write(f[1].detail), Dict{String,Any})["coils"][1]["limit"] == "s_max"
    # Reactive priority can drop P: no warning.
    @test isempty(codes(domain(pg_net()), "W.DOM.VOLT_VAR_EXCEEDS_CAPABILITY"))
    # Boundary: P pinned at 0.9 s against |Q| ≤ 0.433 s at 253 V:
    # 0.9² + 0.433² = 0.998 < 1, so the curve is still followable.
    @test isempty(codes(domain(pg_net(p=(0.9PG_S, 0.9PG_S))), "W.DOM.VOLT_VAR_EXCEEDS_CAPABILITY"))
    # A reactive box narrower than the curve (excess in var).
    net = pg_net(); net["ibr"]["pv"]["q_min"] = [-0.3PG_S]; net["ibr"]["pv"]["q_max"] = [0.3PG_S]
    coil = only(only(codes(domain(net), "W.DOM.VOLT_VAR_EXCEEDS_CAPABILITY")).detail["coils"])
    @test coil["limit"] == "q_min" && coil["excess_unit"] == "var"
    @test coil["excess"] ≈ abs(PG_Q253) - 0.3PG_S rtol=RTOL_IDENTITY
    # No declared limit for the monitored voltage: every voltage is assessed,
    # and the evidence and message say so.
    net = pg_net(p=(PG_S, PG_S))
    delete!(net["bus"]["b"], "vpn_min"); delete!(net["bus"]["b"], "vpn_max")
    f = only(codes(domain(net), "W.DOM.VOLT_VAR_EXCEEDS_CAPABILITY"))
    coil = only(f.detail["coils"])
    @test coil["window_declared"] === false && coil["window_V"] === nothing
    @test occursin("no limit is declared", f.message)
    # The worst point is at the curve's absorbing end, 258 V: Q = -0.6 s.
    @test coil["witness_V"] == 258.0
    @test coil["excess"] ≈ PG_S - sqrt(PG_S^2 - (0.6PG_S)^2) rtol=RTOL_IDENTITY
    # Indeterminate is not reported: a current limit, but the curve monitors
    # phase to ground, not the coil voltage.
    net = pg_net(p=(PG_S, PG_S)); net["ibr"]["pv"]["i_max"] = [PG_S / 230]
    net["control_profile"]["vv"]["volt_var"]["voltage_reference"] = "PG_PER_PHASE"
    @test isempty(codes(domain(net), "W.DOM.VOLT_VAR_EXCEEDS_CAPABILITY"))
end

@testset "priority: only REACTIVE is modeled" begin
    @test isempty(codes(integrity(pg_net()), "E.INT.IBR_PRIORITY_UNSUPPORTED"))
    @test isempty(codes(integrity(pg_net(priority="REACTIVE")), "E.INT.IBR_PRIORITY_UNSUPPORTED"))
    # ACTIVE is refused. With p_max = 0.5 s every admissible P carries the
    # curve (0.5² + 0.6² < 1), so the evidence says REACTIVE is equivalent.
    f = only(codes(integrity(pg_net(p=(0.0, 0.5PG_S), priority="ACTIVE")),
                   "E.INT.IBR_PRIORITY_UNSUPPORTED"))
    @test f.detail["priority_neutral_per_coil"] == [true]
    @test f.detail["equivalent_under_reactive"] === true
    # At p_max = s it is not equivalent: at the rating any Q needs curtailment.
    f = only(codes(integrity(pg_net(priority="ACTIVE")), "E.INT.IBR_PRIORITY_UNSUPPORTED"))
    @test f.detail["equivalent_under_reactive"] === false
    # A minimum power factor of 0.9 makes P = 0 unable to carry the curve's
    # Q, so not every admissible P works: the priorities differ.
    minpf = pg_net(p=(0.0, 0.5PG_S), priority="ACTIVE")
    minpf["extras"] = Dict{String,Any}("bmopftools" => Dict{String,Any}("minimum_power_factor" =>
        Dict{String,Any}("schema" => "bmopftools.minimum_power_factor/v1",
            "ibr" => Dict{String,Any}("pv" => Dict{String,Any}(
                "pf_min" => 0.9, "direction" => "generation", "scope" => "per_coil")))))
    f = only(codes(integrity(minpf), "E.INT.IBR_PRIORITY_UNSUPPORTED"))
    @test f.detail["priority_neutral_per_coil"] == [false]
    @test f.detail["equivalent_under_reactive"] === false
    # The schema allows only the two values.
    uri = first(k for (k, v) in BMOPFTools._SPEC_VERSIONS if v === :draft)
    with_meta(net) = (net["meta"] = Dict{String,Any}("\$schema" => uri); net)
    sf = Finding[]; schema_check(with_meta(pg_net(priority="ACTIVE")), sf)
    @test !any(x -> x.severity == ERROR || x.code == "I.SCHEMA.UNKNOWN_FIELDS", sf)
    bogus = with_meta(pg_net()); bogus["control_profile"]["vv"]["priority"] = "VENDOR"
    sf = Finding[]; schema_check(bogus, sf)
    @test any(x -> x.code == "E.SCHEMA.ENUM", sf)
    @test BMOPFTools._control_priority(Dict("priority" => "VENDOR")) === nothing
    @test BMOPFTools._control_priority(Dict{String,Any}()) === :REACTIVE
end

@testset "Volt-var active-power gates are refused" begin
    net = pg_net(gates=Dict{String,Any}("p_min_for_q" => 0.1))
    f = codes(integrity(net), "E.INT.DROOP_UNSUPPORTED")
    @test any(x -> get(x.detail, "fields", nothing) == ["p_min_for_q"], f)
    @test BMOPFTools._volt_var_spec(net["control_profile"]["vv"]["volt_var"]) ==
          (nothing, :p_min_for_q)
    @test isempty(codes(integrity(pg_net()), "E.INT.DROOP_UNSUPPORTED"))
end

if isdefined(@__MODULE__, :JuMP)
    @testset "The OPF refuses ACTIVE priority and skips gated laws" begin
        @test_throws ArgumentError build_opf_model(pg_net(priority="ACTIVE"); kcl_guard=false)
        @test_throws ArgumentError solve_pf(pg_net(priority="ACTIVE"))
        ctx = build_opf_model(pg_net(priority="REACTIVE"); kcl_guard=false)
        @test opf_object(ctx, OpfModelKey(:constraint, :ibr_q_volt_var, ("pv", 1))) isa
              JuMP.ConstraintRef
        ctx = @test_logs (:warn, r"p_min_for_q") match_mode=:any build_opf_model(
            pg_net(gates=Dict{String,Any}("p_min_for_q_max" => 0.2)); kcl_guard=false)
        @test_throws Exception opf_object(ctx, OpfModelKey(:constraint, :ibr_q_volt_var, ("pv", 1)))
    end
end
