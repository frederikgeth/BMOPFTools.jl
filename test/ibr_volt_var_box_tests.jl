using Test, BMOPFTools, JSON3

# The default reactive box of an IBR and a Volt-var law. Under the law the
# reactive power is the curve's fraction of s_max, so augmentation adds no box
# from a power factor. Expected values are hand arithmetic on the preset data.
# What the OPF then does is in `ibr_volt_var_box_opf_tests.jl`.

isdefined(@__MODULE__, :_vvb_net) || include("ibr_volt_var_box_fixture.jl")

function _vvb_capability_findings(net)
    fs = Finding[]
    domain_rules_check(net, fs)
    filter(f -> f.code == "W.DOM.VOLT_VAR_EXCEEDS_CAPABILITY", fs)
end

@testset "Volt-var default box — every preset is within the capability" begin
    presets = _vvb_inverter_presets()
    @test Set(p.config_region for p in presets) ==
        Set(keys(load_config()["augment"]["smart_ibr"]["regions"]))
    tan_phi = tan(acos(0.90))
    for p in presets, p_avail in (0.0, 0.4VVB_S, VVB_S)
        # The rating carries each end of the curve ...
        @test all(q -> abs(q) <= 1, p.volt_var_q_limits)
        # ... but at 40 % available power a cos φ = 0.90 box does not.
        if p_avail <= 0.4VVB_S
            @test all(q -> abs(q) * VVB_S > p_avail * tan_phi, p.volt_var_q_limits)
        end
        profile = Dict{String,Any}("volt_var" => Dict{String,Any}(),
                                   "volt_watt" => Dict{String,Any}())
        net, manifest = _vvb_augment(_vvb_net(; p_avail, profile); region=p.config_region)
        inv = net["ibr"]["pv"]
        @test net["control_profile"]["cp"]["volt_var"]["q_limits"] == p.volt_var_q_limits
        @test inv["p_max"] == [p_avail] && inv["p_min"] == [0.0]
        @test !haskey(inv, "q_min") && !haskey(inv, "q_max")
        @test [e.rule for e in _vvb_entries(manifest)] == [VVB_RULE, VVB_RULE]
        # No voltage limit is declared, so the check covers every voltage.
        @test isempty(_vvb_capability_findings(net))
    end
end

@testset "Volt-var default box — a declared box is kept and a conflict reported" begin
    box = 0.4VVB_S * tan(acos(0.90))
    net, manifest = _vvb_augment(_vvb_net(q_min=[-box], q_max=[box]))
    @test net["ibr"]["pv"]["q_min"] == [-box] && net["ibr"]["pv"]["q_max"] == [box]
    @test isempty(_vvb_entries(manifest))
    coil = only(only(_vvb_capability_findings(net)).detail["coils"])
    # Worst at saturation: Australia A absorbs 60 % of the rating from 258 V.
    @test coil["limit"] == "q_min" && coil["witness_V"] == 258.0
    @test coil["excess"] ≈ 0.60VVB_S - box rtol=RTOL_IDENTITY
    # One declared side is a declared box: the other stays open, as before.
    net, manifest = _vvb_augment(_vvb_net(q_max=[box]))
    @test net["ibr"]["pv"]["q_max"] == [box] && !haskey(net["ibr"]["pv"], "q_min")
    @test isempty(_vvb_entries(manifest))
    @test only(only(_vvb_capability_findings(net)).detail["coils"])["limit"] == "q_max"
    # A declared box the curve fits is kept without a warning.
    net, _ = _vvb_augment(_vvb_net(q_min=[-VVB_S], q_max=[VVB_S]))
    @test net["ibr"]["pv"]["q_min"] == [-VVB_S]
    @test isempty(_vvb_capability_findings(net))
end

@testset "Volt-var default box — which devices keep the power-factor box" begin
    q = 0.4VVB_S * tan(acos(0.90))
    # No Volt-var law: the box and its rule are the ones without a profile.
    for (profile, id) in ((Dict{String,Any}(), nothing), (Dict{String,Any}(), "cp"),
                          (Dict{String,Any}("volt_watt" => Dict{String,Any}()), "cp"),
                          (Dict{String,Any}("volt_var" => nothing), "cp"))
        net, manifest = _vvb_augment(_vvb_net(; profile, control_profile=id))
        inv = net["ibr"]["pv"]
        @test only(inv["q_max"]) ≈ q rtol=RTOL_IDENTITY
        @test inv["q_min"] == -inv["q_max"]
        @test [e.rule for e in _vvb_entries(manifest)] == [VVB_PF_RULE, VVB_PF_RULE]
    end
    # A constant power factor has neither a box nor a record.
    net, manifest = _vvb_augment(_vvb_net(
        profile=Dict{String,Any}("power_factor" => Dict{String,Any}("pf" => 0.95))))
    @test !haskey(net["ibr"]["pv"], "q_max") && isempty(_vvb_entries(manifest))
    # The law decides, not where the curve came from: a curve in the case, with
    # the smart-IBR pass off.
    curve = Dict{String,Any}("volt_var" => Dict{String,Any}(
        "breakpoints" => [207.0, 220.0, 240.0, 258.0], "q_limits" => [-0.6, 0.44]))
    net, manifest = _vvb_augment(_vvb_net(profile=curve); region=nothing)
    @test !haskey(net["ibr"]["pv"], "q_max")
    @test [e.rule for e in _vvb_entries(manifest)] == [VVB_RULE, VVB_RULE]
    # The recipe's power factor does not enter, and a second pass adds nothing.
    again, _ = _vvb_augment(net; region=nothing, ibr_default_pf=0.8)
    @test again["ibr"]["pv"] == net["ibr"]["pv"]
    # Devices are treated one by one.
    net = _vvb_net()
    net["ibr"]["free"] = merge(net["ibr"]["pv"], Dict{String,Any}("prime_mover" => "GENERIC"))
    delete!(net["ibr"]["free"], "control_profile")
    net, manifest = _vvb_augment(net)
    @test !haskey(net["ibr"]["pv"], "q_max")
    @test only(net["ibr"]["free"]["q_max"]) ≈ q rtol=RTOL_IDENTITY
    @test unique(e.rule for e in _vvb_entries(manifest, "free")) == [VVB_PF_RULE]
    # A STATCOM's box is its rating, with or without a curve.
    net, manifest = _vvb_augment(_vvb_net(prime_mover="STATCOM", p_avail=nothing))
    @test net["ibr"]["pv"]["q_max"] == [VVB_S] && net["ibr"]["pv"]["q_min"] == [-VVB_S]
    @test unique(e.rule for e in _vvb_entries(manifest)) == ["STATCOM_full_reactive_rating"]
    @test isempty(_vvb_capability_findings(net))
end

@testset "Volt-var default box — manifest serialization" begin
    _, manifest = _vvb_augment(_vvb_net())
    d = JSON3.read(JSON3.write(manifest_to_dict(manifest)))
    for field in ("q_min", "q_max")
        e = only(filter(e -> e["component_type"] == "ibr" && e["field"] == field,
                        collect(d["entries"])))
        @test e["component_id"] == "pv" && e["rule"] == VVB_RULE
        @test e["old_value"] === nothing && e["new_value"] === nothing
        @test e["confidence"] == "standard"
        @test occursin("s_max", e["note"]) && !occursin("arccos", e["note"])
    end
    @test occursin(VVB_RULE, sprint(io -> render_manifest(manifest; io)))
end
