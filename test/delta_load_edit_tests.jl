# DeltaLoadEdit (#415). Expected values come from circuit identities computed
# here independently: delta line currents I_a = I_ab − I_ca (cyclic), the
# Fortescue zero-sequence component I₀ = (I_a + I_b + I_c)/3, and conservation of
# total complex power at balanced phasors.
using Test, BMOPFTools, JSON3

_dl_net() = parse_bmopf(joinpath(@__DIR__, "data", "case_development", "feeder.json"))
_dl_S(l) = complex.(Float64.(l["p_nom"]), Float64.(l["q_nom"]))
const _DL_A = cis(2pi / 3)
_dl_phasors(seq) = seq === :positive ? [1.0 + 0im, _DL_A^2, _DL_A] : [1.0 + 0im, _DL_A, _DL_A^2]

# Line currents drawn by a delta with pair powers Spair at unit phasors V.
function _dl_line_currents(Spair, V)
    Vp = [V[1] - V[2], V[2] - V[3], V[3] - V[1]]
    Ip = conj.(Spair ./ Vp)
    [Ip[1] - Ip[3], Ip[2] - Ip[1], Ip[3] - Ip[2]]
end

@testset "Scenario edits: delta loads" begin
    @testset "sequence match keeps positive and negative sequence and total power" begin
        net = _dl_net()
        hash0 = BMOPFTools._case_hash(net)
        out, mf = apply_scenario(net, [DeltaLoadEdit(load_ids=:all)])
        @test BMOPFTools._case_hash(net) == hash0
        for lid in ("near", "far"), seq in (:positive,)
            S = _dl_S(net["load"][lid]); l = out["load"][lid]
            @test l["configuration"] == "DELTA" && l["terminal_map"] == ["1", "2", "3"]
            V = _dl_phasors(seq)
            Iwye = conj.(S ./ V)
            I0 = sum(Iwye) / 3
            Idelta = _dl_line_currents(_dl_S(l), V)
            @test Idelta ≈ Iwye .- I0 rtol=RTOL_IDENTITY
            @test abs(sum(Idelta)) <= RTOL_IDENTITY * sum(abs, Iwye)     # no neutral current
            @test sum(_dl_S(l)) ≈ sum(S) rtol=RTOL_IDENTITY
            @test l["v_nom"] ≈ fill(sqrt(3) * 230.0, 3) rtol=RTOL_IDENTITY
        end
        @test isempty(mf.edit_findings)
        @test check_load_voltage_base_consistency(out; load_ids=["near", "far"]).status in
              (:passed, :inapplicable)     # constant-power loads: no operative anchor
    end

    @testset "balanced load: sequence match equals equal thirds" begin
        net = _dl_net()
        net["load"]["near"]["p_nom"] = [1000.0, 1000.0, 1000.0]
        net["load"]["near"]["q_nom"] = [200.0, 200.0, 200.0]
        sm, _ = apply_scenario(net, [DeltaLoadEdit(load_ids=["near"])])
        eq, _ = apply_scenario(net, [DeltaLoadEdit(load_ids=["near"], allocation=:equal)])
        @test _dl_S(sm["load"]["near"]) ≈ fill(1000.0 + 200.0im, 3) rtol=RTOL_IDENTITY
        @test _dl_S(eq["load"]["near"]) == fill(1000.0 + 200.0im, 3)
    end

    @testset "equal and weighted allocation keep only the total" begin
        net = _dl_net()
        S = _dl_S(net["load"]["far"])
        eq, _ = apply_scenario(net, [DeltaLoadEdit(load_ids=["far"], allocation=:equal)])
        @test _dl_S(eq["load"]["far"]) ≈ fill(sum(S) / 3, 3) rtol=RTOL_IDENTITY
        w, _ = apply_scenario(net, [DeltaLoadEdit(load_ids=["far"], allocation=:weights,
                                                  weights=(0.5, 0.3, 0.2))])
        @test _dl_S(w["load"]["far"]) ≈ [0.5, 0.3, 0.2] .* sum(S) rtol=RTOL_IDENTITY
    end

    @testset "rotation and terminal permutation" begin
        net = _dl_net()
        S = _dl_S(net["load"]["far"])
        neg, _ = apply_scenario(net, [DeltaLoadEdit(load_ids=["far"], sequence=:negative)])
        V = _dl_phasors(:negative)
        Iwye = conj.(S ./ V)
        @test _dl_line_currents(_dl_S(neg["load"]["far"]), V) ≈ Iwye .- sum(Iwye) / 3 rtol=RTOL_IDENTITY
        pos, _ = apply_scenario(net, [DeltaLoadEdit(load_ids=["far"])])
        @test !(_dl_S(neg["load"]["far"]) ≈ _dl_S(pos["load"]["far"]))   # unbalanced: rotation matters
        # The same load listed from terminal 3 (a cyclic shift, same rotation):
        # the pairs are (3,1), (1,2), (2,3), the same physical allocation (PSK-000012).
        perm = _dl_net()
        perm["load"]["far"]["terminal_map"] = ["3", "1", "2", "n"]
        perm["load"]["far"]["p_nom"] = Float64.(net["load"]["far"]["p_nom"])[[3, 1, 2]]
        perm["load"]["far"]["q_nom"] = Float64.(net["load"]["far"]["q_nom"])[[3, 1, 2]]
        pp, _ = apply_scenario(perm, [DeltaLoadEdit(load_ids=["far"])])
        @test pp["load"]["far"]["terminal_map"] == ["3", "1", "2"]
        @test _dl_S(pp["load"]["far"]) ≈ _dl_S(pos["load"]["far"])[[3, 1, 2]] rtol=RTOL_IDENTITY
    end

    @testset "negative pair power is reported, not repaired" begin
        net = _dl_net()
        # Reactive power Q on phase 1 only: I₁₂ = −jQ/3 at V₁₂ = 1 − a², so pair 1-2
        # gets P = −(Q/3)·sin(60°) at the reference.
        net["load"]["near"]["p_nom"] = [0.0, 0.0, 0.0]
        net["load"]["near"]["q_nom"] = [1000.0, 0.0, 0.0]
        out, mf = apply_scenario(net, [DeltaLoadEdit(load_ids=["near"])])
        @test out["load"]["near"]["p_nom"][1] ≈ -1000.0 / 3 * sin(pi / 3) rtol=RTOL_IDENTITY
        f = only(mf.edit_findings)
        @test f.code == "W.SCENARIO.DELTA_PAIR_NEGATIVE_POWER" && 1 in f.detail["pairs"]
        @test sum(_dl_S(out["load"]["near"])) ≈ 1000.0im rtol=RTOL_IDENTITY
    end

    @testset "voltage-dependent laws" begin
        net = _dl_net()
        zipped, _ = apply_scenario(net, [LoadLawEdit(law=:zip, alpha=(0.4, 0.3, 0.3),
                                                     beta=(0.6, 0.2, 0.2))])
        @test_throws ArgumentError apply_scenario(zipped, [DeltaLoadEdit(load_ids=["near"])])
        _, mfx = apply_scenario(zipped, [DeltaLoadEdit(load_ids=:all)])
        @test all(f -> f.detail["reason"] == "voltage_dependent_law",
                  filter(f -> f.code == "I.SCENARIO.EXCLUDED", mfx.edit_findings))
        out, mf = apply_scenario(zipped, [DeltaLoadEdit(load_ids=["near"],
                                                        law_policy=:carry_coefficients)])
        l = out["load"]["near"]
        @test l["model"] == "zip" && l["alpha_z"] == [0.4, 0.4, 0.4]
        @test l["v_nom"] ≈ fill(sqrt(3) * 230.0, 3) rtol=RTOL_IDENTITY
        @test any(e -> e.rule == "scenario_delta_reference", mf.entries)
        @test check_load_voltage_base_consistency(out; load_ids=["near"]).status === :passed
        uneven, _ = apply_scenario(net, [LoadLawEdit(load_ids=["near"], law=:zip,
            alpha=[(1.0, 0.0, 0.0), (0.0, 1.0, 0.0), (0.0, 0.0, 1.0)], beta=(1.0, 0.0, 0.0))])
        @test_throws ArgumentError apply_scenario(uneven, [DeltaLoadEdit(load_ids=["near"],
                                                         law_policy=:carry_coefficients)])
    end

    @testset "ineligible loads and malformed edits" begin
        net = _dl_net()
        net["load"]["pn"] = Dict{String,Any}("bus" => "far", "terminal_map" => ["1", "n"],
            "configuration" => "WYE", "p_nom" => [100.0], "q_nom" => [10.0])
        net["load"]["dl"] = Dict{String,Any}("bus" => "far", "terminal_map" => ["1", "2", "3"],
            "configuration" => "DELTA", "p_nom" => [1.0, 1.0, 1.0], "q_nom" => [0.0, 0.0, 0.0])
        net["load"]["two"] = Dict{String,Any}("bus" => "far", "terminal_map" => ["1", "2", "n"],
            "configuration" => "WYE", "p_nom" => [1.0, 1.0], "q_nom" => [0.0, 0.0])
        net["load"]["ts"] = deepcopy(net["load"]["far"])
        net["load"]["ts"]["time_series"] = Dict{String,Any}("p_nom" => "profile")
        _, mf = apply_scenario(net, [DeltaLoadEdit(load_ids=:all)])
        reasons = Dict(f.component_id => f.detail["reason"] for f in mf.edit_findings
                       if f.code == "I.SCENARIO.EXCLUDED")
        @test reasons == Dict("pn" => "not_three_phase_wye", "dl" => "not_three_phase_wye",
                              "two" => "not_three_phase_wye", "ts" => "time_varying_load")
        for id in ("pn", "dl", "two", "ts")
            @test_throws ArgumentError apply_scenario(net, [DeltaLoadEdit(load_ids=[id])])
        end
        for e in (DeltaLoadEdit(load_ids=:all, allocation=:sequence), DeltaLoadEdit(load_ids=:all, sequence=:abc),
                  DeltaLoadEdit(load_ids=:all, law_policy=:convert), DeltaLoadEdit(load_ids=:all, allocation=:weights),
                  DeltaLoadEdit(load_ids=:all, allocation=:weights, weights=(0.5, 0.5, 0.5)),
                  DeltaLoadEdit(load_ids=:all, allocation=:weights, weights=(NaN, 0.5, 0.5)),
                  DeltaLoadEdit(load_ids=:all, weights=(1.0, 0.0, 0.0)),
                  DeltaLoadEdit(load_ids=String[]), DeltaLoadEdit(load_ids=["nope"]),
                  DeltaLoadEdit(load_ids=["far", "far"]))
            @test_throws ArgumentError apply_scenario(net, [e])
        end
    end

    @testset "preview, repeat, round trip" begin
        net = _dl_net()
        edits = [DeltaLoadEdit(load_ids=:all)]
        p = preview_scenario(net, edits)
        out, mf = apply_scenario(net, edits; name="delta")
        key(e) = (e.component_id, e.field, e.old_value, e.new_value)
        @test key.(p.entries) == key.(mf.entries)
        # A second application finds no WYE load left to convert.
        _, mf2 = apply_scenario(out, edits)
        @test isempty(mf2.entries)
        @test all(f -> f.detail["reason"] == "not_three_phase_wye",
                  filter(f -> f.code == "I.SCENARIO.EXCLUDED", mf2.edit_findings))
        @test "W.SCENARIO.EMPTY_SELECTION" in [f.code for f in mf2.edit_findings]
        path = tempname() * ".json"
        write_bmopf(out, path)
        @test parse_bmopf(path)["load"]["near"]["configuration"] == "DELTA"
        rm(path)
        d = JSON3.read(JSON3.write(manifest_to_dict(mf)))
        @test only(d["recipe"]["parameters"]["edits"])["parameters"]["allocation"] == "sequence_match"
    end

    @testset "usability: required selection, inputs, errors" begin
        net = _dl_net()
        @test_throws UndefKeywordError DeltaLoadEdit()            # never all loads by default
        w, _ = apply_scenario(net, DeltaLoadEdit(load_ids="far", allocation=:weights, weights=[1, 0, 0]))
        @test _dl_S(w["load"]["far"])[2:3] == [0.0im, 0.0im]
        @test_throws ArgumentError DeltaLoadEdit(load_ids=:all, allocation=:weights, weights=[0.5, 0.5])
        # A load without an explicit configuration is WYE and converts.
        nc = _dl_net(); delete!(nc["load"]["far"], "configuration")
        o, mf = apply_scenario(nc, DeltaLoadEdit(load_ids=["far"]))
        @test o["load"]["far"]["configuration"] == "DELTA"
        @test only(e for e in mf.entries if e.field == "configuration").old_value === nothing
        # Unequal per-phase anchors have no single line-to-line value.
        uv = _dl_net(); uv["load"]["far"]["v_nom"] = [230.0, 231.0, 230.0]
        err = try apply_scenario(uv, DeltaLoadEdit(load_ids=["far", "near"])); nothing catch ex; ex end
        @test err isa ArgumentError && occursin("unequal_reference", err.msg) && occursin("→", err.msg)
    end

    @testset "review 3: the manifest note says what is preserved" begin
        net = _dl_net()
        _, mf = apply_scenario(net, DeltaLoadEdit(load_ids=["far"]))
        note = first(e for e in mf.entries if e.field == "configuration").note
        @test occursin("kept at every operating point", note) && occursin("balanced reference only", note)
        _, mfe = apply_scenario(net, DeltaLoadEdit(load_ids=["far"], allocation=:equal))
        @test occursin("line currents are not matched", first(e for e in mfe.entries if e.field == "configuration").note)
        zipped, _ = apply_scenario(net, LoadLawEdit(load_ids=["far"], law=:zip, alpha=(0.4, 0.3, 0.3),
                                                    beta=(0.6, 0.2, 0.2)))
        _, mfz = apply_scenario(zipped, DeltaLoadEdit(load_ids=["far"], law_policy=:carry_coefficients))
        @test occursin("reference voltage only", first(e for e in mfz.entries if e.field == "configuration").note)
    end
end
