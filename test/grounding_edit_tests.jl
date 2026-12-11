# GroundingEdit (#417). Expected admittances are hand-computed from Y = 1/Z;
# expected selections follow from the rule definitions on the fixture topology.
using Test, BMOPFTools, JSON3

_gr_net() = parse_bmopf(joinpath(@__DIR__, "data", "case_development", "feeder.json"))
_gr_changes(mf) = [e for e in mf.entries if e.component_type != :extras]
_gr_shunts_at(net, bus) = sort!([id for (id, s) in get(net, "shunt", Dict()) if s["bus"] == bus])

@testset "Scenario edits: neutral grounding" begin
    @testset "finite impedance: Y = 1/Z on the neutral" begin
        net = _gr_net()
        hash0 = BMOPFTools._case_hash(net)
        out, mf = apply_scenario(net, [GroundingEdit(bus_ids=["far"], impedance=10 + 5im,
            assumptions=["MEN at the customer point"])])
        @test BMOPFTools._case_hash(net) == hash0
        sh = out["shunt"]["gnd_far_n"]
        # 1/(10 + 5j) = (10 − 5j)/125 = 0.08 − 0.04j S.
        @test sh["terminal_map"] == ["n"] && sh["bus"] == "far"
        @test sh["G_1_1"] ≈ 0.08 rtol=RTOL_IDENTITY
        @test sh["B_1_1"] ≈ -0.04 rtol=RTOL_IDENTITY
        # Prescribed neutral voltage: I = Y·V and S = V·conj(I) from the record.
        Vn = 3.0 - 4.0im
        Y = complex(sh["G_1_1"], sh["B_1_1"])
        @test Y * Vn ≈ Vn / (10 + 5im) rtol=RTOL_IDENTITY
        @test Vn * conj(Y * Vn) ≈ abs2(Vn) / conj(10 + 5im) rtol=RTOL_IDENTITY
        e = only(_gr_changes(mf))
        @test (e.component_type, e.component_id, e.field, e.old_value) == (:shunt, "gnd_far_n", "*", nothing)
        @test only(x for x in mf.entries if x.component_type == :extras).field == "shunt/gnd_far_n/owner"
        @test occursin("MEN at the customer point", e.note)
        rec = out["extras"]["scenario_provenance"]["shunt/gnd_far_n/owner"]
        @test rec["bus"] == "far" && rec["terminal"] == "n"
        # Pure resistance and pure reactance.
        r, _ = apply_scenario(net, [GroundingEdit(bus_ids=["far"], impedance=4.0)])
        @test (r["shunt"]["gnd_far_n"]["G_1_1"], r["shunt"]["gnd_far_n"]["B_1_1"]) == (0.25, 0.0)
        x, _ = apply_scenario(net, [GroundingEdit(bus_ids=["far"], impedance=2.0im)])
        @test x["shunt"]["gnd_far_n"]["B_1_1"] ≈ -0.5 rtol=RTOL_IDENTITY
    end

    @testset "repeat application updates, never duplicates" begin
        net = _gr_net()
        e = GroundingEdit(template=:load_buses, impedance=10.0)
        once, _ = apply_scenario(net, [e])
        twice, mf2 = apply_scenario(once, [e])
        @test twice["shunt"] == once["shunt"] && isempty(mf2.entries)
        changed, mfc = apply_scenario(once, [GroundingEdit(template=:load_buses, impedance=2.0)])
        @test sort!(collect(keys(changed["shunt"]))) == ["gnd_far_n", "gnd_near_n"]
        @test changed["shunt"]["gnd_far_n"]["G_1_1"] == 0.5
        @test all(e -> e.rule == "scenario_grounding_update", _gr_changes(mfc))
        # Survives a JSON round trip: the owner record travels in extras.
        path = tempname() * ".json"
        write_bmopf(once, path)
        back = parse_bmopf(path)
        again, mfa = apply_scenario(back, [e])
        @test length(again["shunt"]) == 2 && isempty(mfa.entries)
        rm(path)
        # Ideal ground replaces the edit's own shunt and is idempotent.
        ideal, mfi = apply_scenario(once, [GroundingEdit(bus_ids=["far"], impedance=:ideal)])
        @test !haskey(ideal["shunt"], "gnd_far_n") && haskey(ideal["shunt"], "gnd_near_n")
        @test "n" in ideal["bus"]["far"]["perfectly_grounded_terminals"]
        ideal2, mfi2 = apply_scenario(ideal, [GroundingEdit(bus_ids=["far"], impedance=:ideal)])
        @test isempty(mfi2.entries)
        @test count(==("n"), ideal2["bus"]["far"]["perfectly_grounded_terminals"]) == 1
    end

    @testset "existing earth paths" begin
        net = _gr_net()
        net["shunt"] = Dict{String,Any}("authored" => Dict{String,Any}("bus" => "far",
            "terminal_map" => ["n"], "G_1_1" => 0.1, "B_1_1" => 0.0))
        added, mfa = apply_scenario(net, [GroundingEdit(bus_ids=["far"], impedance=10.0)])
        @test _gr_shunts_at(added, "far") == ["authored", "gnd_far_n"]
        f = only(mfa.edit_findings)
        @test f.code == "I.SCENARIO.GROUNDING_PARALLEL_PATH" && f.detail["existing_shunts"] == ["authored"]
        # Equal impedance is still a second path, not a duplicate.
        same, _ = apply_scenario(net, [GroundingEdit(bus_ids=["far"], impedance=10.0)])
        @test length(_gr_shunts_at(same, "far")) == 2
        repl, mfr = apply_scenario(net, [GroundingEdit(bus_ids=["far"], impedance=10.0, policy=:replace)])
        @test _gr_shunts_at(repl, "far") == ["gnd_far_n"]
        removed = only(e for e in _gr_changes(mfr) if e.rule == "scenario_grounding_replace")
        @test removed.component_id == "authored" && removed.new_value === nothing
        skip, mfs = apply_scenario(net, [GroundingEdit(template=:load_buses, impedance=10.0,
                                                       policy=:skip_if_grounded)])
        @test _gr_shunts_at(skip, "far") == ["authored"] && haskey(skip["shunt"], "gnd_near_n")
        @test only(f for f in mfs.edit_findings if f.code == "I.SCENARIO.EXCLUDED").detail["reason"] ==
              "already_grounded"
        # A multi-terminal shunt touching the neutral blocks :replace.
        multi = _gr_net()
        multi["shunt"] = Dict{String,Any}("cap" => Dict{String,Any}("bus" => "far",
            "terminal_map" => ["1", "n"], "G_1_1" => 0.0, "B_1_1" => 1e-3, "G_1_2" => 0.0,
            "B_1_2" => -1e-3, "G_2_1" => 0.0, "B_2_1" => -1e-3, "G_2_2" => 0.0, "B_2_2" => 2e-3))  # neutral column carries earth current
        @test_throws ArgumentError apply_scenario(multi, [GroundingEdit(bus_ids=["far"],
            impedance=10.0, policy=:replace)])
        # A perfectly grounded neutral is never edited.
        @test_throws ArgumentError apply_scenario(net, [GroundingEdit(bus_ids=["source"], impedance=10.0)])
        # Generated ids avoid collisions with authored ones.
        clash = _gr_net()
        clash["shunt"] = Dict{String,Any}("gnd_far_n" => Dict{String,Any}("bus" => "near",
            "terminal_map" => ["n"], "G_1_1" => 0.1, "B_1_1" => 0.0))
        c, _ = apply_scenario(clash, [GroundingEdit(bus_ids=["far"], impedance=10.0)])
        @test c["shunt"]["gnd_far_n"]["bus"] == "near" && c["shunt"]["gnd_far_n_2"]["bus"] == "far"
    end

    @testset "placement rules" begin
        net = _gr_net()
        @test sort!(collect(keys(apply_scenario(net, [GroundingEdit(template=:load_buses,
            impedance=10.0)])[1]["shunt"]))) == ["gnd_far_n", "gnd_near_n"]
        @test collect(keys(apply_scenario(net, [GroundingEdit(template=:leaf_buses,
            impedance=10.0)])[1]["shunt"])) == ["gnd_far_n"]
        # Breadth-first order from the source: near (depth 1), far (depth 3).
        p = preview_scenario(net, [GroundingEdit(template=:load_buses, impedance=10.0, every=2)])
        @test only(p.selections)["selected"] == ["near"]
        _, mf = apply_scenario(net, [GroundingEdit(template=:transformer_secondaries, impedance=10.0)])
        @test isempty(mf.entries)          # the fixture has no transformer
        @test "W.SCENARIO.EMPTY_SELECTION" in [f.code for f in mf.edit_findings]
    end

    @testset "eligibility" begin
        net = _gr_net()
        net["bus"]["island"] = Dict{String,Any}("terminal_names" => ["1", "n"])
        net["load"]["isl"] = Dict{String,Any}("bus" => "island", "terminal_map" => ["1", "n"],
            "configuration" => "WYE", "p_nom" => [1.0], "q_nom" => [0.0])
        net["bus"]["threewire"] = Dict{String,Any}("terminal_names" => ["1", "2", "3"])
        net["line"]["l4"] = Dict{String,Any}("bus_from" => "far", "bus_to" => "threewire",
            "terminal_map_from" => ["1", "2", "3"], "terminal_map_to" => ["1", "2", "3"],
            "linecode" => "cable", "length" => 10.0)
        net["load"]["tw"] = Dict{String,Any}("bus" => "threewire", "terminal_map" => ["1", "2", "3"],
            "configuration" => "DELTA", "p_nom" => [1.0, 1.0, 1.0], "q_nom" => [0.0, 0.0, 0.0])
        _, mf = apply_scenario(net, [GroundingEdit(template=:load_buses, impedance=10.0)])
        reasons = Dict(f.component_id => f.detail["reason"] for f in mf.edit_findings
                       if f.code == "I.SCENARIO.EXCLUDED")
        @test reasons == Dict("island" => "no_source_connection", "threewire" => "no_neutral")
        @test_throws ArgumentError apply_scenario(net, [GroundingEdit(bus_ids=["island"], impedance=10.0)])
        @test_throws ArgumentError apply_scenario(net, [GroundingEdit(bus_ids=["threewire"], impedance=10.0)])
        # Custom neutral label resolved from declared conventions.
        custom = _gr_net()
        for b in values(custom["bus"])
            b["terminal_names"] = replace(b["terminal_names"], "n" => "PEN")
            haskey(b, "perfectly_grounded_terminals") &&
                (b["perfectly_grounded_terminals"] = replace(b["perfectly_grounded_terminals"], "n" => "PEN"))
        end
        for l in values(custom["load"]); l["terminal_map"] = replace(l["terminal_map"], "n" => "PEN"); end
        for l in values(custom["line"])
            l["terminal_map_from"] = replace(l["terminal_map_from"], "n" => "PEN")
            l["terminal_map_to"] = replace(l["terminal_map_to"], "n" => "PEN")
        end
        custom["terminal_conventions"] = Dict{String,Any}("phase" => ["1", "2", "3"],
            "neutral" => ["PEN"], "earth" => String[])
        out, _ = apply_scenario(custom, [GroundingEdit(bus_ids=["far"], impedance=10.0)])
        @test out["shunt"]["gnd_far_PEN"]["terminal_map"] == ["PEN"]
    end

    @testset "transformer-internal grounding blocks :replace" begin
        net = from_dss(joinpath(@__DIR__, "data", "pf_comparison", "pf_dy_xfmr_rneut.dss"))
        @test_throws ArgumentError apply_scenario(net, [GroundingEdit(bus_ids=["lv"],
            impedance=10.0, policy=:replace)])
        out, mf = apply_scenario(net, [GroundingEdit(bus_ids=["lv"], impedance=10.0)])
        f = only(mf.edit_findings)
        @test f.code == "I.SCENARIO.GROUNDING_PARALLEL_PATH" && f.detail["transformer_internal_grounding"]
        @test_throws ArgumentError apply_scenario(net, [GroundingEdit(bus_ids=["lv"],
            impedance=10.0, policy=:skip_if_grounded)])
    end

    @testset "malformed edits" begin
        net = _gr_net()
        for kw in ((bus_ids=["far"], impedance=0.0), (bus_ids=["far"], impedance=-1.0),
                   (bus_ids=["far"], impedance=-1.0 + 1im), (bus_ids=["far"], impedance=Inf),
                   (bus_ids=["far"], impedance=NaN + 0im), (bus_ids=["far"], impedance=:solid),
                   (template=:everywhere, impedance=1.0), (bus_ids=String[], impedance=1.0),
                   (bus_ids=["far", "far"], impedance=1.0), (bus_ids=["nope"], impedance=1.0),
                   (bus_ids=["far"], impedance=1.0, every=2), (template=:load_buses, impedance=1.0, every=0),
                   (bus_ids=["far"], impedance=1.0, policy=:merge),
                   (bus_ids=["far"], impedance=1.0, id_prefix=" "))
            @test_throws ArgumentError apply_scenario(net, [GroundingEdit(; kw...)])
        end
        @test_throws ArgumentError GroundingEdit(bus_ids=["far"], impedance="10 ohm")
    end

    @testset "preview and manifest serialization" begin
        net = _gr_net()
        edits = [GroundingEdit(template=:load_buses, impedance=10 + 5im)]
        p = preview_scenario(net, edits; name="men")
        out, mf = apply_scenario(net, edits; name="men")
        key(e) = (e.component_id, e.field, e.old_value, e.new_value)
        @test key.(p.entries) == key.(mf.entries)
        @test !haskey(net, "shunt")
        d = JSON3.read(JSON3.write(manifest_to_dict(mf)))
        edit = only(d["recipe"]["parameters"]["edits"])
        @test edit["type"] == "GroundingEdit" && edit["parameters"]["template"] == "load_buses"
        @test d["entries"][1]["new_value"]["terminal_map"] == ["n"]
    end

    @testset "usability: leaves, thinning, errors" begin
        net = _gr_net()
        # A radial source bus is not a feeder end, even when its neutral is not grounded.
        open_src = _gr_net(); delete!(open_src["bus"]["source"], "perfectly_grounded_terminals")
        p = preview_scenario(open_src, GroundingEdit(template=:leaf_buses, impedance=10.0))
        @test only(p.selections)["selected"] == ["far"]
        # `every` counts eligible buses only: an ineligible bus does not use a slot.
        thin = _gr_net()
        thin["bus"]["three"] = Dict{String,Any}("terminal_names" => ["1", "2", "3"])
        thin["line"]["l0"] = Dict{String,Any}("bus_from" => "source", "bus_to" => "three",
            "terminal_map_from" => ["1", "2", "3"], "terminal_map_to" => ["1", "2", "3"],
            "linecode" => "cable", "length" => 5.0)
        thin["load"]["t"] = Dict{String,Any}("bus" => "three", "terminal_map" => ["1", "2", "3"],
            "configuration" => "DELTA", "p_nom" => [1.0, 1.0, 1.0], "q_nom" => [0.0, 0.0, 0.0])
        pt = preview_scenario(thin, GroundingEdit(template=:load_buses, impedance=10.0, every=2))
        @test only(pt.selections)["selected"] == ["near"]
        reasons = Dict(f.component_id => f.detail["reason"] for f in pt.findings)
        @test reasons == Dict("three" => "no_neutral", "far" => "thinned")
        # A single id, and all explicit failures at once.
        one, _ = apply_scenario(net, GroundingEdit(bus_ids="far", impedance=10))
        @test haskey(one["shunt"], "gnd_far_n")
        err = try apply_scenario(thin, GroundingEdit(bus_ids=["three", "source", "far"], impedance=1.0)); nothing
        catch ex; ex end
        @test err isa ArgumentError && occursin("'three'", err.msg) && occursin("'source'", err.msg)
        @test !occursin("'far'", err.msg)
    end

    @testset "review: stable thinning, true earth paths, selectors" begin
        # Re-applying an ideal-ground template with thinning grounds the same buses.
        chain = _gr_net()
        for (k, (from, to)) in enumerate((("far", "c1"), ("c1", "c2"), ("c2", "c3")))
            chain["bus"][to] = Dict{String,Any}("terminal_names" => ["1", "2", "3", "n"])
            chain["line"]["x$k"] = Dict{String,Any}("bus_from" => from, "bus_to" => to,
                "terminal_map_from" => ["1", "2", "3", "n"], "terminal_map_to" => ["1", "2", "3", "n"],
                "linecode" => "cable", "length" => 10.0)
            chain["load"][to] = Dict{String,Any}("bus" => to, "terminal_map" => ["1", "n"],
                "configuration" => "WYE", "p_nom" => [100.0], "q_nom" => [0.0])
        end
        e = GroundingEdit(template=:load_buses, impedance=:ideal, every=2)
        once, mf1 = apply_scenario(chain, e)
        twice, mf2 = apply_scenario(once, e)
        grounded(n) = sort!([b for (b, bus) in n["bus"] if "n" in get(bus, "perfectly_grounded_terminals", String[])])
        @test grounded(twice) == grounded(once)
        @test only(mf1.edit_selections)["selected"] == only(mf2.edit_selections)["selected"]
        @test isempty(mf2.entries)
        # A phase-to-neutral shunt (columns summing to zero) is not an earth path.
        g = 0.01
        pn = _gr_net()
        pn["shunt"] = Dict{String,Any}("pnload" => Dict{String,Any}("bus" => "far",
            "terminal_map" => ["1", "n"], "G_1_1" => g, "G_1_2" => -g, "G_2_1" => -g, "G_2_2" => g,
            "B_1_1" => 0.0, "B_1_2" => 0.0, "B_2_1" => 0.0, "B_2_2" => 0.0))
        s1, mfs = apply_scenario(pn, GroundingEdit(bus_ids=["far"], impedance=10.0, policy=:skip_if_grounded))
        @test haskey(s1["shunt"], "gnd_far_n") && isempty(mfs.edit_findings)
        r1, _ = apply_scenario(pn, GroundingEdit(bus_ids=["far"], impedance=10.0, policy=:replace))
        @test haskey(r1["shunt"], "pnload")          # not an earth path: neither blocks nor is removed
        # A multi-terminal shunt that does carry earth current is one.
        pe = deepcopy(pn); pe["shunt"]["pnload"]["G_2_2"] = 2g
        @test_throws ArgumentError apply_scenario(pe, GroundingEdit(bus_ids=["far"], impedance=10.0,
                                                                    policy=:skip_if_grounded))
        # Selectors: exactly one of bus_ids and template.
        @test_throws ArgumentError GroundingEdit(impedance=10.0)
        @test_throws ArgumentError GroundingEdit(bus_ids=["far"], template=:load_buses, impedance=10.0)
        @test_throws ArgumentError GroundingEdit(bus_ids=:load_buses, impedance=10.0)
    end

    @testset "review 3: native shunt assembly, neutral earth paths, parallel feeds" begin
        g = 0.02
        skip = GroundingEdit(bus_ids=["far"], impedance=10.0, policy=:skip_if_grounded)
        # Phase-to-neutral shunt in the supported upper-triangle form: g[1 -1; -1 1].
        ut = _gr_net()
        ut["shunt"] = Dict{String,Any}("pn" => Dict{String,Any}("bus" => "far", "terminal_map" => ["1", "n"],
            "G_1_1" => g, "G_1_2" => -g, "G_2_2" => g, "B_1_1" => 0.0))
        o1, m1 = apply_scenario(ut, skip)
        @test haskey(o1["shunt"], "gnd_far_n") && isempty(m1.edit_findings)
        # Phase-to-earth shunt whose neutral row and column are zero.
        pe = _gr_net()
        pe["shunt"] = Dict{String,Any}("pe" => Dict{String,Any}("bus" => "far", "terminal_map" => ["1", "n"],
            "G_1_1" => g, "B_1_1" => 0.0))
        o2, _ = apply_scenario(pe, skip)
        @test haskey(o2["shunt"], "gnd_far_n")
        # A genuine neutral-to-earth shunt is an earth path.
        ne = _gr_net()
        ne["shunt"] = Dict{String,Any}("ne" => Dict{String,Any}("bus" => "far", "terminal_map" => ["n"],
            "G_1_1" => g, "B_1_1" => 0.0))
        @test_throws ArgumentError apply_scenario(ne, skip)
        # Two parallel lines to the same parent: not a feeder end.
        par = _gr_net()
        par["line"]["l3b"] = deepcopy(par["line"]["l3"])
        p = preview_scenario(par, GroundingEdit(template=:leaf_buses, impedance=10.0))
        @test isempty(only(p.selections)["selected"])
    end
end
