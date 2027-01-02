# Which voltage to_dss states for a regulator winding (src/io/dss_regulator_voltages.jl).
# The comparison with OpenDSS is in dss_regulator_voltages_opendss_tests.jl.

# A 4.16 kV three-phase source and a line to bus `m`, where the regulators are.
function _rv_case(units; source_bus=Dict{String,Any}())
    bus(terminals=["a", "b", "c", "n"]) = Dict{String,Any}("terminal_names" => terminals,
        "neutral_terminal" => "n", "perfectly_grounded_terminals" => ["n"])
    wires = ["a", "b", "c"]
    code = Dict{String,Any}("$(x)_series_$(i)_$(i)" => 1e-4 for x in ("R", "X") for i in 1:3)
    net = Dict{String,Any}(
        "bus" => Dict{String,Any}("s" => merge(bus(), source_bus), "m" => bus(), "r" => bus()),
        "voltage_source" => Dict{String,Any}("v" => Dict{String,Any}("bus" => "s", "terminal_map" => wires,
            "v_magnitude" => fill(2400.0, 3), "v_angle" => [0.0, -2pi / 3, 2pi / 3])),
        "linecode" => Dict{String,Any}("k" => code),
        "line" => Dict{String,Any}("l" => Dict{String,Any}("bus_from" => "s", "bus_to" => "m", "linecode" => "k",
            "length" => 100.0, "terminal_map_from" => wires, "terminal_map_to" => wires)),
        "transformer" => Dict{String,Any}())
    for (subtype, id, map, extra) in units
        get!(() -> Dict{String,Any}(), net["transformer"], subtype)[id] = merge(Dict{String,Any}(
            "bus_from" => "m", "bus_to" => "r", "terminal_map_from" => map, "terminal_map_to" => map,
            "s_rating" => 5e5, "r_series_from" => 0.05, "x_series_from" => 0.1, "regulator_type" => "B",
            "tap_ratio" => 1.05), extra)
    end
    return net
end
_rv_unit(id, map; kw...) = ("single_phase_autotransformer", id, map, Dict{String,Any}(string(k) => v for (k, v) in kw))
# `kvs` of each exported transformer, in volts.
function _rv_written(net)
    findings = Finding[]
    text, warnings = to_dss(net; allow_unverified_ratings=true, findings)
    written = Dict(m[1] => 1000 .* parse.(Float64, split(m[2], ", "))
        for m in eachmatch(r"^New Transformer\.(\S+) .*?kvs=\(([^)]*)\)"m, text))
    lost = filter(w -> startswith(w, "EMIT.DSS.FIELD_DROPPED: bus "), warnings)
    return written, findings, lost
end

@testset "to_dss states the nominal voltage of a regulator coil" begin
    # A coil to neutral and one between two phases on the same buses: 2400 V and √3 × 2400 V.
    net = _rv_case([_rv_unit("ln", ["a", "n"]), _rv_unit("ll", ["b", "c"])])
    before = deepcopy(net)
    written, findings, lost = _rv_written(net)
    @test isempty(lost) && net == before
    @test written["ln"] ≈ fill(2400.0, 2)
    @test written["ll"] ≈ fill(2400.0 * sqrt(3), 2)
    @test !any(f -> f.code in ("READ.BMOPF.VALUE_DEFAULTED", "READ.BMOPF.SEMANTIC_INVALID"), findings)

    # Both legs of an open-delta unit are between two phases.
    for connection in ("ABBC", "BCAC", "CABA")
        bank = ("open_delta_regulator", "od", ["a", "b", "c", "n"],
            Dict{String,Any}("connection" => connection, "tap_ratio" => [1.05, 1.025]))
        written, findings, lost = _rv_written(_rv_case([bank]))
        @test length(written) == 2
        @test all(v -> v ≈ fill(2400.0 * sqrt(3), 2), values(written))
        @test isempty(lost) && !any(f -> f.code == "READ.BMOPF.VALUE_DEFAULTED", findings)
    end

    # The nominal of the case, not the set-point and not the middle of a band. The loss of
    # a band that the case itself declares is still reported.
    net = _rv_case([_rv_unit("ln", ["a", "n"])]; source_bus=Dict{String,Any}("v_declared" => 2300.0))
    merge!(net["bus"]["m"], Dict{String,Any}("vpn_min" => zeros(3), "vpn_max" => fill(2600.0, 3)))
    written, _, lost = _rv_written(net)
    @test written["ln"] ≈ fill(2300.0, 2)
    @test length(lost) == 2 && all(contains("bus m: `vpn_"), lost)
end

@testset "a regulator voltage that the case does not state is not guessed" begin
    function refusal(net)
        findings = Finding[]
        @test_throws "W.EXPORT.DSS_VOLTAGE_UNDETERMINED" to_dss(net; allow_unverified_ratings=true, findings)
        finding = only(findings)
        @test finding.severity == WARNING && finding.code == "W.EXPORT.DSS_VOLTAGE_UNDETERMINED"
        @test JSON3.read(JSON3.write(finding.detail), Dict{String,Any}) == finding.detail
        return Dict(u["id"] => u["reason"] for u in finding.detail["units"])
    end
    # Both ends of the coil at the neutral.
    @test refusal(_rv_case([_rv_unit("x", ["n", "n"]), _rv_unit("ok", ["a", "n"])])) == Dict("x" => "unsupported_connection")
    # Two sources on one bus that state different voltages.
    net = _rv_case([_rv_unit("ln", ["a", "n"])])
    net["voltage_source"]["w"] = merge(net["voltage_source"]["v"], Dict("bus" => "r", "v_magnitude" => fill(7200.0, 3)))
    @test refusal(net) == Dict("ln" => "conflicting_levels")

    # Two coils to neutral on one bus at different voltages: a leg and the high leg of a
    # delta bank. PowerIO reads one voltage per bus, so neither can be written.
    net = parse_bmopf(joinpath(@__DIR__, "data", "profiler_systems", "na_high_leg_open_delta.json"))
    net["bus"]["r"] = deepcopy(net["bus"]["svc"])
    net["transformer"]["single_phase_autotransformer"] = Dict{String,Any}(id => Dict{String,Any}(
        "bus_from" => "svc", "bus_to" => "r", "terminal_map_from" => [t, "n"], "terminal_map_to" => [t, "n"],
        "s_rating" => 1e4, "r_series_from" => 0.01, "x_series_from" => 0.02, "regulator_type" => "B", "tap_ratio" => 1.0)
        for (id, t) in ("leg" => "a", "high" => "c"))
    @test refusal(net) == Dict("leg" => "shared_bus_band", "high" => "shared_bus_band")
end
