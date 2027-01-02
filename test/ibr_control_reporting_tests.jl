using Test, BMOPFTools

# IBR settings that the schema accepts and no solver uses are reported, never
# ignored without a word (#525, #885).

function _unused_net(; device...)
    net = Dict{String,Any}(
        "bus" => Dict{String,Any}("b" => Dict{String,Any}(
            "terminal_names" => ["a", "n"], "perfectly_grounded_terminals" => ["n"])),
        "voltage_source" => Dict{String,Any}("s" => Dict{String,Any}("bus" => "b",
            "terminal_map" => ["a"], "v_magnitude" => [230.0], "v_angle" => [0.0])),
        "ibr" => Dict{String,Any}("pv" => Dict{String,Any}("bus" => "b",
            "terminal_map" => ["a", "n"], "topology" => "SINGLE_PHASE",
            "prime_mover" => "PV", "s_max" => [5000.0], "p_max" => [4000.0])))
    for (field, value) in device
        net["ibr"]["pv"][String(field)] = value
    end
    net
end

function _unused_hits(code; device...)
    findings = Finding[]
    BMOPFTools.integrity_check(_unused_net(; device...), findings)
    filter(f -> f.code == code, findings)
end

@testset "IBR settings without effect are reported (#525, #885)" begin
    @testset "grid-forming data" begin
        code = "W.INT.GRID_FORMING_NOT_MODELED"
        for (device, fields) in (((grid_forming=true,), ["grid_forming"]),
                                 ((v_ref_internal=230.0,), ["v_ref_internal"]),
                                 ((grid_forming=true, v_ref_internal=230.0),
                                  ["grid_forming", "v_ref_internal"]))
            hit = only(_unused_hits(code; device...))
            @test hit.severity == BMOPFTools.WARNING
            @test hit.component_type == :ibr && hit.component_id == "pv"
            @test hit.detail == Dict{String,Any}("ibr" => "pv", "fields" => fields,
                                                 "voltage_source_connected" => true)
        end
        @test isempty(_unused_hits(code))
        @test isempty(_unused_hits(code; grid_forming=false))
        # `null` sets nothing; other codes report it.
        for (field, null_code) in ((:grid_forming, "E.INT.NON_BOOLEAN_VALUE"),
                                   (:v_ref_internal, "E.SCHEMA.TYPE"))
            net = _unused_net(; (field => nothing,)...)
            codes = [f.code for f in analyze(net).findings]
            @test !(code in codes) && null_code in codes
        end
    end

    @testset "grid-forming flag in a time series" begin
        # A profile multiplies the static flag, so it can only turn `true` off.
        function reported(static, values; t_index=1)
            net = _unused_net(grid_forming=static)
            net["time_series"] = Dict{String,Any}("ts" => Dict{String,Any}(
                "time" => collect(0.0:length(values)-1), "values" => values))
            net["ibr"]["pv"]["time_series"] = Dict{String,Any}("grid_forming" => "ts")
            any(f -> f.code == "W.INT.GRID_FORMING_NOT_MODELED", analyze(net; t_index).findings)
        end
        @test reported(true, [false, true]; t_index=1)
        @test reported(true, [false, true]; t_index=2)
        @test !reported(true, [false, false])
        @test !reported(false, [true, true])
    end

    @testset "filter data" begin
        code = "W.INT.IBR_FILTER_NOT_MODELED"
        hit = only(_unused_hits(code; r_filter=[0.0], x_filter=[0.1], b_filter_shunt=1e-4))
        @test hit.severity == BMOPFTools.WARNING
        # A zero field is the model as built; only the others are named.
        @test hit.detail["fields"] == ["x_filter", "b_filter_shunt"]
        @test isempty(_unused_hits(code))
        @test isempty(_unused_hits(code; r_filter=[0.0], x_filter=[0.0], b_filter_shunt=0.0))
        @test isempty(_unused_hits(code; r_filter=nothing, b_filter_shunt=nothing))
    end

    @testset "DC settings the configuration does not read" begin
        code = "W.INT.IBR_SETTING_WITHOUT_EFFECT"
        reasons(; device...) = (h = _unused_hits(code; device...);
                                isempty(h) ? Dict() : only(h).detail["reasons"])
        @test reasons(p_dc_min=-1.0, p_dc_max=1.0) ==
              Dict("p_dc_min" => "dc_link_not_coupled", "p_dc_max" => "dc_link_not_coupled")
        @test isempty(reasons(dc_link_coupled=true, p_dc_min=-1.0, p_dc_max=1.0))
        port = (dc_bus="d", dc_terminal_map=["p"])
        @test reasons(; port..., dc_link_coupled=true, p_dc_max=1.0) ==
              Dict("p_dc_max" => "dc_bus_sets_the_balance")
        @test reasons(dc_control="V", dc_v_set=700.0) ==
              Dict("dc_control" => "no_dc_bus", "dc_v_set" => "no_dc_bus")
        # Each DC control mode reads its own settings.
        all_settings = (dc_v_set=700.0, dc_p_ref=100.0, dc_droop=0.01, dc_deadband=5.0)
        unused = "not_used_by_dc_control"
        @test isempty(reasons(; port..., dc_control="droop", all_settings...))
        @test reasons(; port..., dc_control="V", all_settings...) ==
              Dict("dc_p_ref" => unused, "dc_droop" => unused, "dc_deadband" => unused)
        @test keys(reasons(; port..., all_settings...)) ==
              Set(["dc_v_set", "dc_p_ref", "dc_droop", "dc_deadband"])
        # A value equal to the default says nothing new.
        @test isempty(reasons(dc_control="P", dc_deadband=0.0))
    end

    @testset "available power no limit enforces" begin
        code = "W.INT.IBR_SETTING_WITHOUT_EFFECT"
        # p_max = 4000 W lets the unit produce more than 3000 W.
        hit = only(_unused_hits(code; p_avail=3000.0))
        @test hit.severity == BMOPFTools.WARNING
        @test hit.detail["fields"] == ["p_avail"]
        @test hit.detail["reasons"] == Dict("p_avail" => "no_limit_enforces_it")
        # Boundary: equal limits, and a rating or DC link that is the tighter one.
        @test isempty(_unused_hits(code; p_avail=4000.0))
        @test isempty(_unused_hits(code; p_avail=4500.0))
        @test isempty(_unused_hits(code; p_avail=3000.0, s_max=[3000.0]))
        @test isempty(_unused_hits(code; p_avail=3000.0, dc_link_coupled=true, p_dc_max=3000.0))
        # A Volt-watt law on the available power enforces it.
        net = _unused_net(p_avail=3000.0, control_profile="c")
        net["control_profile"] = Dict{String,Any}("c" => Dict{String,Any}("volt_watt" =>
            Dict{String,Any}("breakpoints" => [253.0, 260.0], "p_limits" => [0.2, 1.0],
                             "p_ref" => "P_AVAILABLE")))
        findings = Finding[]
        BMOPFTools.integrity_check(net, findings)
        @test !any(f -> f.code == code, findings)
        # Three equal shares add up to the available power only to rounding.
        thirds = (topology="FOUR_LEG", terminal_map=["a", "b", "c", "n"])
        @test isempty(_unused_hits(code; thirds..., s_max=fill(5000.0, 3),
                                   p_max=fill(1000.1 / 3, 3), p_avail=1000.1))
    end
end
