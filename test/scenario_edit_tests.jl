# Scenario edits (#135) and the source-voltage setpoint edit (#418).
# Expected values are set by the edit's definition (baseline × factor, or the
# explicit target), never by running the code under test.
using Test, BMOPFTools, JSON3

const _SV_FIXTURE = joinpath(@__DIR__, "data", "case_development", "feeder.json")

# The case-development feeder plus an explicit source neutral entry, so that the
# reference terminal of the source is exercised.
function _sv_net(; neutral_entry::Bool=true)
    net = parse_bmopf(_SV_FIXTURE)
    if neutral_entry
        vs = net["voltage_source"]["grid"]
        vs["terminal_map"] = ["1", "2", "3", "n"]
        vs["v_magnitude"] = [230.0, 230.0, 230.0, 0.0]
        vs["v_angle"] = [0.0, -2pi/3, 2pi/3, 0.0]
        vs["cost"] = [0.25, 0.25, 0.25, 0.0]
    end
    net
end

_sv_mag(net, id="grid") = Float64.(net["voltage_source"][id]["v_magnitude"])
_sv_codes(fs) = [f.code for f in fs]
# Field changes, without the provenance records that accompany them.
_sv_changes(mf) = [e for e in mf.entries if e.component_type != :extras]

# Every field except the edited setpoint and the provenance record.
function _sv_strip(net)
    n = deepcopy(net)
    for vs in values(n["voltage_source"])
        delete!(vs, "v_magnitude")
    end
    haskey(n, "extras") && delete!(n["extras"], "scenario_provenance")
    haskey(n, "extras") && isempty(n["extras"]) && delete!(n, "extras")
    n
end

# A second source, on its own bus, joined to the feeder by a line.
function _sv_two_sources(; joined::Bool=true)
    net = _sv_net(neutral_entry=false)
    net["bus"]["src2"] = Dict{String,Any}("terminal_names" => ["1", "2", "3", "n"],
        "perfectly_grounded_terminals" => ["n"], "v_declared" => 230.0)
    net["voltage_source"]["grid2"] = Dict{String,Any}("bus" => "src2",
        "terminal_map" => ["1", "2", "3"], "v_magnitude" => [230.0, 230.0, 230.0],
        "v_angle" => [0.0, -2pi/3, 2pi/3])
    joined && (net["line"]["tie"] = Dict{String,Any}("bus_from" => "far", "bus_to" => "src2",
        "terminal_map_from" => ["1", "2", "3", "n"], "terminal_map_to" => ["1", "2", "3", "n"],
        "linecode" => "cable", "length" => 50.0))
    net
end

@testset "Scenario edits: source-voltage setpoints" begin
    @testset "scale multiplies phase terminals only" begin
        net = _sv_net()
        hash0 = BMOPFTools._case_hash(net)
        out, mf = apply_scenario(net, [SourceVoltageEdit(factor=1.05)]; name="high")
        @test _sv_mag(out) == [230.0 * 1.05, 230.0 * 1.05, 230.0 * 1.05, 0.0]
        @test out["voltage_source"]["grid"]["v_angle"] == net["voltage_source"]["grid"]["v_angle"]
        # Nothing else changes: declarations, bounds, loads, lines, angles.
        @test _sv_strip(out) == _sv_strip(net)
        # The input is not mutated.
        @test BMOPFTools._case_hash(net) == hash0
        @test _sv_mag(net) == [230.0, 230.0, 230.0, 0.0]
        @test length(_sv_changes(mf)) == 1
        e = only(_sv_changes(mf))
        prov = only(e for e in mf.entries if e.component_type == :extras)
        @test prov.field == "voltage_source/grid/v_magnitude" && prov.rule == "scenario_provenance_record"
        @test (e.component_type, e.component_id, e.field) == (:voltage_source, "grid", "v_magnitude")
        @test e.old_value == [230.0, 230.0, 230.0, 0.0]
        @test e.rule == "scenario_source_voltage_scale"
        @test isempty(mf.edit_findings)
        rec = out["extras"]["scenario_provenance"]["voltage_source/grid/v_magnitude"]
        @test rec["baseline"] == [230.0, 230.0, 230.0, 0.0]
        @test rec["edit"] == "SourceVoltageEdit" && rec["scenario"] == "high"
    end

    @testset "repeat semantics" begin
        net = _sv_net()
        once, _ = apply_scenario(net, [SourceVoltageEdit(factor=1.05)])
        twice, mf2 = apply_scenario(once, [SourceVoltageEdit(factor=1.05)])
        @test _sv_mag(twice) == _sv_mag(once)            # baseline × 1.05, not × 1.05²
        @test only(_sv_changes(mf2)).old_value == _sv_mag(once)
        @test !any(e -> e.component_type == :extras, mf2.entries)   # baseline already recorded
        compound, _ = apply_scenario(once, [SourceVoltageEdit(factor=1.05, compound=true)])
        @test _sv_mag(compound)[1:3] == fill(230.0 * 1.05 * 1.05, 3)
        # A later scale refers to the first recorded baseline, here 230 V.
        lower, _ = apply_scenario(twice, [SourceVoltageEdit(factor=0.95)])
        @test _sv_mag(lower)[1:3] == fill(230.0 * 0.95, 3)
        # Two edits of the same source in one scenario: the second sees the first's
        # baseline record and does not compound either.
        both, mfb = apply_scenario(net, [SourceVoltageEdit(factor=1.05),
                                         SourceVoltageEdit(factor=1.02)])
        @test _sv_mag(both)[1:3] == fill(230.0 * 1.02, 3)
        @test length(_sv_changes(mfb)) == 2
        # A target is idempotent and records the baseline for later scales.
        tgt = SourceVoltageEdit(mode=:target, v_magnitude=[240.0, 225.0, 235.0, 0.0])
        t1, _ = apply_scenario(net, [tgt]); t2, _ = apply_scenario(t1, [tgt])
        @test _sv_mag(t1) == _sv_mag(t2) == [240.0, 225.0, 235.0, 0.0]
        scaled, _ = apply_scenario(t1, [SourceVoltageEdit(factor=1.1)])
        @test _sv_mag(scaled)[1:3] == fill(230.0 * 1.1, 3)
    end

    @testset "target" begin
        net = _sv_net()
        out, mf = apply_scenario(net, [SourceVoltageEdit(mode=:target,
            v_magnitude=[240.0, 225.0, 235.0, 0.0])])
        @test _sv_mag(out) == [240.0, 225.0, 235.0, 0.0]
        @test only(_sv_changes(mf)).rule == "scenario_source_voltage_target"
        by_id, _ = apply_scenario(net, [SourceVoltageEdit(source_ids=["grid"], mode=:target,
            v_magnitude=Dict("grid" => [231.0, 232.0, 233.0, 0.0]))])
        @test _sv_mag(by_id) == [231.0, 232.0, 233.0, 0.0]
        # Reference entries are not edited, and the length must match.
        @test_throws ArgumentError apply_scenario(net, [SourceVoltageEdit(mode=:target,
            v_magnitude=[240.0, 225.0, 235.0, 1.0])])
        @test_throws ArgumentError apply_scenario(net, [SourceVoltageEdit(mode=:target,
            v_magnitude=[240.0, 225.0, 235.0])])
        @test_throws ArgumentError apply_scenario(net, [SourceVoltageEdit(source_ids=["grid"],
            mode=:target, v_magnitude=Dict("other" => [1.0, 1.0, 1.0, 0.0]))])
    end

    @testset "custom terminal labels resolve by declared role" begin
        net = _sv_net()
        rename = Dict("1" => "A", "2" => "B", "3" => "C", "n" => "N")
        for b in values(net["bus"])
            b["terminal_names"] = [rename[t] for t in b["terminal_names"]]
            haskey(b, "perfectly_grounded_terminals") &&
                (b["perfectly_grounded_terminals"] = [rename[t] for t in b["perfectly_grounded_terminals"]])
        end
        for kind in ("load", "voltage_source"), c in values(net[kind])
            c["terminal_map"] = [rename[t] for t in c["terminal_map"]]
        end
        for l in values(net["line"])
            l["terminal_map_from"] = [rename[t] for t in l["terminal_map_from"]]
            l["terminal_map_to"] = [rename[t] for t in l["terminal_map_to"]]
        end
        net["terminal_conventions"] = Dict{String,Any}("phase" => ["A", "B", "C"],
            "neutral" => ["N"], "earth" => String[])
        # A permuted terminal order: the neutral entry first.
        vs = net["voltage_source"]["grid"]
        vs["terminal_map"] = ["N", "C", "A", "B"]
        vs["v_magnitude"] = [0.0, 230.0, 230.0, 230.0]
        vs["v_angle"] = [0.0, 2pi/3, 0.0, -2pi/3]
        out, _ = apply_scenario(net, [SourceVoltageEdit(factor=0.9)])
        @test _sv_mag(out) == [0.0, 230.0 * 0.9, 230.0 * 0.9, 230.0 * 0.9]
    end

    @testset "malformed edits are rejected" begin
        net = _sv_net()
        for e in (SourceVoltageEdit(factor=0.0), SourceVoltageEdit(factor=-1.0),
                  SourceVoltageEdit(factor=NaN), SourceVoltageEdit(factor=Inf),
                  SourceVoltageEdit(), SourceVoltageEdit(mode=:pu, factor=1.0),
                  SourceVoltageEdit(factor=1.0, v_magnitude=[1.0, 1.0, 1.0, 0.0]),
                  SourceVoltageEdit(mode=:target), SourceVoltageEdit(mode=:target,
                      factor=1.0, v_magnitude=[1.0, 1.0, 1.0, 0.0]),
                  SourceVoltageEdit(mode=:target, compound=true, v_magnitude=[1.0, 1.0, 1.0, 0.0]),
                  SourceVoltageEdit(mode=:target, v_magnitude=[NaN, 1.0, 1.0, 0.0]),
                  SourceVoltageEdit(mode=:target, v_magnitude=[-1.0, 1.0, 1.0, 0.0]),
                  SourceVoltageEdit(source_ids=String[], factor=1.0),
                  SourceVoltageEdit(source_ids=["grid", "grid"], factor=1.0),
                  SourceVoltageEdit(source_ids=["nope"], factor=1.0),
                  SourceVoltageEdit(source_ids=:some, factor=1.0))
            @test_throws ArgumentError apply_scenario(net, [e])
            @test_throws ArgumentError preview_scenario(net, [e])
        end
        @test_throws ArgumentError apply_scenario(net, [SourceVoltageEdit(factor=1.0)]; name=" ")
        @test_throws ArgumentError apply_scenario(net, [1.0])
        bad = deepcopy(net)
        bad["extras"] = Dict{String,Any}("scenario_provenance" =>
            Dict{String,Any}("voltage_source/grid/v_magnitude" => [230.0]))
        @test_throws ArgumentError apply_scenario(bad, [SourceVoltageEdit(factor=1.0)])
        bad["extras"]["scenario_provenance"]["voltage_source/grid/v_magnitude"] =
            Dict{String,Any}("baseline" => [230.0])
        @test_throws ArgumentError apply_scenario(bad, [SourceVoltageEdit(factor=1.0)])
    end

    @testset "eligibility: rule exclusions and explicit rejections" begin
        net = _sv_two_sources(joined=false)
        net["voltage_source"]["grid2"]["time_series"] = Dict{String,Any}("v_magnitude" => "profile")
        out, mf = apply_scenario(net, [SourceVoltageEdit(factor=1.05)])
        @test _sv_mag(out, "grid") == fill(230.0 * 1.05, 3)
        @test _sv_mag(out, "grid2") == fill(230.0, 3)
        f = only(mf.edit_findings)
        @test f.code == "I.SCENARIO.EXCLUDED"
        @test f.component_id == "grid2" && f.detail["reason"] == "time_varying_setpoint"
        @test_throws ArgumentError apply_scenario(net, [SourceVoltageEdit(source_ids=["grid2"], factor=1.05)])

        net = _sv_two_sources(joined=false)
        net["voltage_source"]["grid2"]["v_magnitude"] = [230.0, 230.0]
        _, mf = apply_scenario(net, [SourceVoltageEdit(factor=1.05)])
        @test only(mf.edit_findings).detail["reason"] == "malformed_setpoint"

        net = _sv_two_sources(joined=false)
        net["voltage_source"]["grid2"]["terminal_map"] = ["1", "2", "x"]
        _, mf = apply_scenario(net, [SourceVoltageEdit(factor=1.05)])
        @test only(mf.edit_findings).detail["reason"] == "unresolved_terminal_roles"
    end

    @testset "sources sharing an AC island" begin
        net = _sv_two_sources(joined=true)
        _, mf = apply_scenario(net, [SourceVoltageEdit(source_ids=["grid"], factor=1.05)])
        f = only(mf.edit_findings)
        @test f.code == "W.SCENARIO.SOURCE_REFERENCE_CHANGED"
        @test f.detail["edited"] == ["grid"] && f.detail["unedited"] == ["grid2"]
        out, mf = apply_scenario(net, [SourceVoltageEdit(factor=1.05)])
        @test isempty(mf.edit_findings)
        @test _sv_mag(out, "grid2") == fill(230.0 * 1.05, 3)   # the other source is not reconciled, it is edited
        _, mf = apply_scenario(_sv_two_sources(joined=false),
            [SourceVoltageEdit(source_ids=["grid"], factor=1.05)])
        @test isempty(mf.edit_findings)
    end

    @testset "preview matches apply" begin
        net = _sv_net()
        hash0 = BMOPFTools._case_hash(net)
        edits = [SourceVoltageEdit(factor=1.05)]
        p = preview_scenario(net, edits; name="p")
        @test BMOPFTools._case_hash(net) == hash0
        _, mf = apply_scenario(net, edits; name="p")
        strip_entry(e) = (e.component_type, e.component_id, e.field, e.old_value, e.new_value, e.rule)
        @test strip_entry.(p.entries) == strip_entry.(mf.entries)
        sel = only(p.selections)
        @test sel["edit"] == "SourceVoltageEdit" && sel["selected"] == ["grid"]
        @test sel["edit_index"] == 1 && sel["entries"] == [1, 2] && sel["excluded"] == 0
        multi = [SourceVoltageEdit(factor=1.05), SourceVoltageEdit(mode=:target,
            v_magnitude=[240.0, 240.0, 240.0, 0.0])]
        p2 = preview_scenario(net, multi)
        _, mf2 = apply_scenario(net, multi)
        @test strip_entry.(p2.entries) == strip_entry.(mf2.entries)
        @test BMOPFTools._case_hash(net) == hash0
    end

    @testset "JSON round trip keeps the baseline" begin
        net = _sv_net()
        out, mf = apply_scenario(net, [SourceVoltageEdit(factor=1.05)]; name="rt")
        path = tempname() * ".json"
        write_bmopf(out, path)
        back = parse_bmopf(path)
        @test _sv_mag(back) == _sv_mag(out)
        again, _ = apply_scenario(back, [SourceVoltageEdit(factor=1.05)])
        @test _sv_mag(again) == _sv_mag(out)
        d = JSON3.read(JSON3.write(manifest_to_dict(mf)))
        @test d["recipe"]["type"] == "ScenarioEditRecord"
        @test d["recipe"]["parameters"]["name"] == "rt"
        edit = only(d["recipe"]["parameters"]["edits"])
        @test edit["type"] == "SourceVoltageEdit"
        @test edit["parameters"]["factor"] == 1.05 && edit["parameters"]["mode"] == "scale"
        @test d["entries"][1]["new_value"][1:3] == fill(230.0 * 1.05, 3)
        params = d["recipe"]["parameters"]
        @test params["source_sha256"] == BMOPFTools._case_hash(net)
        @test params["case_sha256"] == BMOPFTools._case_hash(out)
        @test params["package_version"] == string(Base.pkgversion(BMOPFTools))
        @test only(d["edit_selections"])["selected"] == ["grid"]
        @test haskey(d, "edit_findings")
        io = IOBuffer(); render_manifest(mf; io)
        @test occursin("VOLTAGE_SOURCE", String(take!(io)))
        rm(path)
    end

    @testset "CaseScenario edits" begin
        net = _sv_net()
        s = CaseScenario(name="low_v", demand_scale=0.5, edits=[SourceVoltageEdit(factor=0.95)])
        out, mf = materialize_scenario(net, s)
        @test _sv_mag(out)[1:3] == fill(230.0 * 0.95, 3)
        @test out["load"]["near"]["p_nom"] == 0.5 .* net["load"]["near"]["p_nom"]
        @test any(e -> e.component_type == :voltage_source, mf.entries)
        d = manifest_to_dict(mf)
        @test only(d["recipe"]["parameters"]["edits"])["type"] == "SourceVoltageEdit"
        # A scenario without edits keeps its earlier manifest content.
        _, mf0 = materialize_scenario(net, CaseScenario(name="base"))
        @test isempty(mf0.edit_findings)
        @test !any(e -> e.component_type == :voltage_source, mf0.entries)
    end

    @testset "usability: inputs, errors, feedback" begin
        net = _sv_net()
        # Natural literals: integer vectors, a single id, symbols, tuples, a bare edit.
        a, _ = apply_scenario(net, SourceVoltageEdit(source_ids="grid", mode=:target,
                                                     v_magnitude=[240, 225, 235, 0]))
        @test _sv_mag(a) == [240.0, 225.0, 235.0, 0.0]
        b, _ = apply_scenario(net, (SourceVoltageEdit(source_ids=(:grid,), factor=1),))
        @test _sv_mag(b) == _sv_mag(net)
        @test_throws ArgumentError SourceVoltageEdit(source_ids=1, factor=1.0)
        @test_throws ArgumentError SourceVoltageEdit(factor="1.05")
        @test_throws ArgumentError apply_scenario(net, "not an edit")
        # Every ineligible explicit id is reported at once, with a remedy.
        two = _sv_two_sources(joined=false)
        two["voltage_source"]["grid"]["time_series"] = Dict{String,Any}("v_magnitude" => "p")
        two["voltage_source"]["grid2"]["time_series"] = Dict{String,Any}("v_magnitude" => "p")
        err = try
            apply_scenario(two, [SourceVoltageEdit(source_ids=["grid", "grid2"], factor=1.05)]); nothing
        catch ex
            ex
        end
        @test err isa ArgumentError
        @test occursin("'grid'", err.msg) && occursin("'grid2'", err.msg)
        @test occursin("time_varying_setpoint", err.msg) && occursin("→", err.msg)
        # A rule that selects nothing says so.
        _, mf = apply_scenario(two, [SourceVoltageEdit(factor=1.05)])
        @test "W.SCENARIO.EMPTY_SELECTION" in _sv_codes(mf.edit_findings)
        @test all(f -> f.detail["edit_index"] == 1, mf.edit_findings)
        # Readable summaries.
        p = preview_scenario(two, [SourceVoltageEdit(factor=1.05)]; name="lo")
        txt = sprint(show, MIME"text/plain"(), p)
        @test occursin("Scenario 'lo' (preview)", txt)
        @test occursin("excluded (time_varying_setpoint): grid, grid2", txt)
        out, mf = apply_scenario(net, [SourceVoltageEdit(factor=1.05)]; name="hi")
        io = IOBuffer(); render_scenario(mf; io)
        @test occursin("1. SourceVoltageEdit(", String(take!(io)))
        io = IOBuffer(); render_manifest(mf; io)
        @test occursin("Scenario 'hi' (applied)", String(take!(io)))
        @test_throws ArgumentError render_scenario(TransformationManifest("t", nothing,
            TransformEntry[], Finding[], Finding[]))
        # Adopting an edited case as the new base.
        rebased = clear_scenario_provenance(out)
        @test !haskey(rebased, "extras") && haskey(out, "extras")
        again, _ = apply_scenario(rebased, [SourceVoltageEdit(factor=1.05)])
        @test _sv_mag(again)[1:3] == fill(230.0 * 1.05 * 1.05, 3)
    end

    @testset "review: grounded trailing neutral, Dict keys, sweep records" begin
        # A four-wire source with three phasors and a perfectly grounded trailing
        # neutral is valid for the solver, so the edit must change it.
        net = _sv_net(neutral_entry=false)
        vs = net["voltage_source"]["grid"]
        vs["terminal_map"] = ["1", "2", "3", "n"]          # bus "source" grounds "n"
        out, mf = apply_scenario(net, SourceVoltageEdit(factor=0.95))
        @test _sv_mag(out) == fill(230.0 * 0.95, 3)
        @test isempty(mf.edit_findings)
        t, _ = apply_scenario(net, SourceVoltageEdit(mode=:target, v_magnitude=[231, 232, 233]))
        @test _sv_mag(t) == [231.0, 232.0, 233.0]
        # Omitting a terminal that is not grounded is still malformed.
        ungrounded = deepcopy(net); ungrounded["bus"]["source"]["perfectly_grounded_terminals"] = String[]
        @test_throws ArgumentError apply_scenario(ungrounded, SourceVoltageEdit(source_ids="grid", factor=0.95))
        # Dict keys are an explicit selection: an ineligible key is an error.
        tv = _sv_net()
        tv["voltage_source"]["grid"]["time_series"] = Dict{String,Any}("v_magnitude" => "p")
        @test_throws ArgumentError apply_scenario(tv, SourceVoltageEdit(mode=:target,
            v_magnitude=Dict("grid" => [240.0, 240.0, 240.0, 0.0])))
        @test_throws ArgumentError apply_scenario(_sv_net(), SourceVoltageEdit(mode=:target,
            v_magnitude=Dict("nope" => [240.0, 240.0, 240.0, 0.0])))
        # materialize_scenario keeps the selection records, with entry ranges
        # shifted past the demand-scaling entries.
        base = _sv_net()
        c, mfc = materialize_scenario(base, CaseScenario(name="s", demand_scale=0.9,
                                                          edits=[SourceVoltageEdit(factor=1.02)]))
        sel = only(mfc.edit_selections)
        @test sel["selected"] == ["grid"]
        r = sel["entries"]
        @test all(e -> e.component_type in (:voltage_source, :extras), mfc.entries[r[1]:r[2]])
        @test all(e -> e.component_type == :load, mfc.entries[1:r[1]-1])
        @test only(manifest_to_dict(mfc)["edit_selections"])["selected"] == ["grid"]
        io = IOBuffer(); render_scenario(mfc; io)
        @test occursin("Scenario 's' (applied)", String(take!(io)))
    end
end
