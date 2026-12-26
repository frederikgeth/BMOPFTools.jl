# I.PROV.SOURCE_AT_LV_BUSBAR: a three-phase voltage source pinned on a
# low-voltage bus whose section of lines and closed switches supplies loads.
# Expected outcomes follow from the rule on each fixture's topology: the
# shipped LV feeder is pinned at its busbar; the four-wire teaching fixture's
# source is at 10 kV; the scenario edits put impedance behind the source.
using Test, BMOPFTools

_salb_codes(net) = [f for f in analyze(net).findings if f.code == "I.PROV.SOURCE_AT_LV_BUSBAR"]
_salb_feeder() = parse_bmopf(joinpath(@__DIR__, "data", "case_development", "feeder.json"))

@testset "I.PROV.SOURCE_AT_LV_BUSBAR" begin
    @testset "a pinned LV busbar is reported" begin
        net = _salb_feeder()
        f = only(_salb_codes(net))
        @test f.severity == INFO && f.component_id == "grid"
        @test f.detail["bus"] == "source" && f.detail["n_loads"] == length(net["load"])
        @test f.detail["v_nom"] ≈ 230.0 rtol=RTOL_IDENTITY
        @test occursin("UpstreamSupplyEdit", f.message)
        r = analyze(net).results[:provenance]["source_at_lv_busbar"]
        @test r["ids"] == ["grid"] && r["n"] == 1
        # The record serializes with the report.
        @test occursin("source_at_lv_busbar", BMOPFTools.JSON3.write(analyze(net).results[:provenance]))
    end
    @testset "sources with something upstream are not reported" begin
        net = _salb_feeder()
        for edit in (SourceImpedanceEdit(s_sc=10e6),
                     UpstreamSupplyEdit(v_upstream=10_000.0, region="EU", series="EU-548-T1"))
            out, _ = apply_scenario(net, edit)
            @test isempty(_salb_codes(out))
        end
        # An OpenDSS import: the Vsource arrives behind its Thevenin line, which
        # is why the source is not reported (the edits refuse it for that reason).
        dss = from_dss(joinpath(@__DIR__, "data", "pf_comparison", "pf_3ph_line.dss"))
        @test isempty(_salb_codes(dss))
        _, mft = apply_scenario(dss, SourceImpedanceEdit(s_sc=1e6))
        @test only(f for f in mft.edit_findings if f.code == "I.SCENARIO.EXCLUDED").detail["reason"] ==
              "already_has_source_impedance"
        # A source at 10 kV feeding through its transformer.
        mv = parse_bmopf(joinpath(@__DIR__, "data", "profiler_systems", "eu_tn_four_wire.json"))
        @test isempty(_salb_codes(mv))
    end
    @testset "boundaries: no loads, open switch, single phase, 1 kV" begin
        net = _salb_feeder()
        noload = deepcopy(net); delete!(noload, "load")
        @test isempty(_salb_codes(noload))
        # Loads beyond an open switch are not supplied by the busbar section.
        sw = deepcopy(net)
        first_line = only(id for (id, l) in sw["line"] if l["bus_from"] == "source" || l["bus_to"] == "source")
        l = sw["line"][first_line]
        sw["switch"] = Dict{String,Any}("s1" => Dict{String,Any}("bus_from" => l["bus_from"],
            "bus_to" => l["bus_to"], "terminal_map_from" => l["terminal_map_from"],
            "terminal_map_to" => l["terminal_map_to"], "open_switch" => true))
        delete!(sw["line"], first_line)
        @test isempty(_salb_codes(sw))
        sw["switch"]["s1"]["open_switch"] = false
        @test length(_salb_codes(sw)) == 1
        # A single-phase source is outside the edits' domain.
        sp = deepcopy(net)
        sp["voltage_source"]["grid"]["terminal_map"] = ["1"]
        sp["voltage_source"]["grid"]["v_magnitude"] = [230.0]
        sp["voltage_source"]["grid"]["v_angle"] = [0.0]
        @test isempty(_salb_codes(sp))
        # 1 kV per conductor is the lower edge of MV; just below it is LV.
        for (v, n) in ((1000.0, 0), (999.0, 1))
            hv = deepcopy(net)
            hv["voltage_source"]["grid"]["v_magnitude"] = fill(v, 3)
            hv["bus"]["source"]["v_declared"] = v      # the nominal sets the band
            @test length(_salb_codes(hv)) == n
        end
    end
end
