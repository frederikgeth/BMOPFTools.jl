# Three component-data Findings that close gaps listed on the component pages:
#
# - E.DOM.SOURCE_ON_GROUNDED: a voltage source sets a nonzero reference on a
#   terminal the OPF holds at 0 V: perfectly grounded, the source-bus neutral,
#   or a solidly grounded transformer neutral. The OPF build refuses that
#   case, so each positive case also checks that `build_opf_model` throws, and
#   the Finding stays quiet on the usual zero reference on a grounded neutral.
# - W.SPEC.SHUNT_ENTRY_OUTSIDE_MAP: a nonzero G/B entry indexed beyond the
#   shunt's terminal map, which the model drops. The expected effect is set by
#   circuit: both neutrals are grounded, so the shunt (G_11) and the capacitor
#   (Q/V_nom²) are two admittances from b2.a to earth, and the line is a
#   series Z. With the entries beyond the map dropped, the solved voltage is
#   U_2 = 230 / (1 + Z·Y) with Y = G_11 + jQ/V_nom².
# - I.RED.ZERO_CAPACITORS: every q_rated entry zero, so b_k = Q_k / V_nom² = 0.
#
# Each case also round-trips through write_bmopf/parse_bmopf and still raises
# its Finding, and the Finding's detail serializes to JSON.

using Test, BMOPFTools, JuMP, Ipopt

if !@isdefined(SOLVER_TIGHT)
    include("tolerances.jl")
end

# The solve uses SOLVER_TIGHT (tol 1e-11) on a 230 V circuit; 1e-6 V is far
# above the solver's residual and far below the 0.26 V effect of the dropped
# B_2_2 entry if it were stamped on terminal a instead.
const COMPONENT_DATA_ATOL_V = 1e-6

function _cdf_net()
    Dict{String,Any}(
        "bus" => Dict{String,Any}(
            "b1" => Dict{String,Any}("terminal_names" => ["a", "n"],
                "perfectly_grounded_terminals" => ["n"]),
            "b2" => Dict{String,Any}("terminal_names" => ["a", "n"],
                "perfectly_grounded_terminals" => ["n"])),
        "voltage_source" => Dict{String,Any}("s" => Dict{String,Any}("bus" => "b1",
            "terminal_map" => ["a", "n"], "v_magnitude" => [230.0, 0.0],
            "v_angle" => [0.0, 0.0])),
        "linecode" => Dict{String,Any}("lc" => Dict{String,Any}(
            "R_series_1_1" => 0.1, "X_series_1_1" => 0.05)),
        "line" => Dict{String,Any}("l" => Dict{String,Any}("bus_from" => "b1",
            "bus_to" => "b2", "terminal_map_from" => ["a"], "terminal_map_to" => ["a"],
            "linecode" => "lc", "length" => 1.0)),
        "shunt" => Dict{String,Any}("sh" => Dict{String,Any}("bus" => "b2",
            "terminal_map" => ["a"], "G_1_1" => 1e-3, "B_1_1" => 0.0)),
        "capacitor" => Dict{String,Any}("c" => Dict{String,Any}("bus" => "b2",
            "terminal_map" => ["a", "n"], "configuration" => "SINGLE_PHASE",
            "q_rated" => [1000.0], "v_nom" => 230.0)),
    )
end

function _cdf_run(pass, net)
    f = Finding[]
    pass(net, f)
    f
end
_cdf_hits(f, code) = [x for x in f if x.code == code]
_cdf_roundtrip(net) = parse_bmopf(BMOPFTools.JSON3.write(net); from_string=true)

@testset "Component data Findings" begin
    @testset "base case raises none of the three" begin
        net = _cdf_net()
        @test isempty(_cdf_hits(_cdf_run(domain_rules_check, net), "E.DOM.SOURCE_ON_GROUNDED"))
        @test isempty(_cdf_hits(_cdf_run(spec_conformance_check, net),
                                "W.SPEC.SHUNT_ENTRY_OUTSIDE_MAP"))
        @test isempty(_cdf_hits(_cdf_run(redundancy_check, net), "I.RED.ZERO_CAPACITORS"))
    end

    @testset "E.DOM.SOURCE_ON_GROUNDED" begin
        # Negative: a zero reference on the grounded neutral is consistent, and
        # the OPF builds.
        net = _cdf_net()
        @test isempty(_cdf_hits(_cdf_run(domain_rules_check, net), "E.DOM.SOURCE_ON_GROUNDED"))
        E = Base.get_extension(BMOPFTools, :BMOPFOpfExt)
        @test build_opf_model(net; per_unit=false) isa E.OpfContext

        # Positive: a nonzero reference on the grounded neutral.
        net["voltage_source"]["s"]["v_magnitude"] = [230.0, 5.0]
        h = only(_cdf_hits(_cdf_run(domain_rules_check, net), "E.DOM.SOURCE_ON_GROUNDED"))
        @test h.severity == ERROR
        @test h.component_id == "s"
        @test h.detail["bus"] == "b1"
        @test h.detail["terminal"] == "n"
        @test h.detail["v_magnitude"] == 5.0
        @test h.detail["grounded_by"] == "perfectly_grounded_terminals"
        # The engine refuses the same case, in SI and per unit.
        for pu in (false, true)
            @test_throws ArgumentError build_opf_model(net; per_unit=pu)
        end
        # Serialization: the case round-trips and still raises it.
        @test length(_cdf_hits(_cdf_run(domain_rules_check, _cdf_roundtrip(net)),
                               "E.DOM.SOURCE_ON_GROUNDED")) == 1
        @test BMOPFTools.JSON3.read(BMOPFTools.JSON3.write(h.detail))[:terminal] == "n"

        # Positive on a phase terminal: grounding phase a under a 230 V source.
        net = _cdf_net()
        net["bus"]["b1"]["perfectly_grounded_terminals"] = ["a", "n"]
        h = only(_cdf_hits(_cdf_run(domain_rules_check, net), "E.DOM.SOURCE_ON_GROUNDED"))
        @test h.detail["terminal"] == "a"
        @test_throws ArgumentError build_opf_model(net; per_unit=false)

        # Positive without perfect grounding: the OPF pins the source bus's
        # neutral to 0 V on its own, so a nonzero neutral reference conflicts.
        net = _cdf_net()
        net["bus"]["b1"]["perfectly_grounded_terminals"] = String[]
        net["voltage_source"]["s"]["v_magnitude"] = [230.0, 5.0]
        h = only(_cdf_hits(_cdf_run(domain_rules_check, net), "E.DOM.SOURCE_ON_GROUNDED"))
        @test h.detail["terminal"] == "n"
        @test h.detail["grounded_by"] == "source_bus_neutral"
        @test_throws ArgumentError build_opf_model(net; per_unit=false)

        # Boundary: a prefix v_magnitude that stops before the grounded
        # terminal sets no reference there.
        net = _cdf_net()
        net["voltage_source"]["s"]["v_magnitude"] = [230.0]
        net["voltage_source"]["s"]["v_angle"] = [0.0]
        @test isempty(_cdf_hits(_cdf_run(domain_rules_check, net), "E.DOM.SOURCE_ON_GROUNDED"))
    end

    @testset "W.SPEC.SHUNT_ENTRY_OUTSIDE_MAP" begin
        # Positive: a one-terminal shunt with a 2×2 entry.
        net = _cdf_net()
        net["shunt"]["sh"]["B_2_2"] = 0.01
        net["shunt"]["sh"]["G_1_2"] = 1e-4
        h = only(_cdf_hits(_cdf_run(spec_conformance_check, net),
                           "W.SPEC.SHUNT_ENTRY_OUTSIDE_MAP"))
        @test h.severity == WARNING
        @test h.component_id == "sh"
        @test h.detail["n_terminals"] == 1
        @test h.detail["entries"] == ["B_2_2", "G_1_2"]
        @test length(_cdf_hits(_cdf_run(spec_conformance_check, _cdf_roundtrip(net)),
                               "W.SPEC.SHUNT_ENTRY_OUTSIDE_MAP")) == 1
        @test BMOPFTools.JSON3.read(BMOPFTools.JSON3.write(h.detail))[:n_terminals] == 1

        # The model drops the entries: the solved voltage at b2.a matches the
        # closed form with the shunt's G_11 alone.
        r = solve_opf(net; per_unit=false, solver_options=SOLVER_TIGHT)
        @test r["termination_status"] in SOLVED_STATUSES
        Z = 0.1 + 0.05im
        Y = 1e-3 + 1im * 1000.0 / 230.0^2
        U2 = 230.0 / (1 + Z * Y)
        ua = r["bus"]["b2"]["a"]
        @test isapprox(complex(ua["vr"], ua["vi"]), U2; atol=COMPONENT_DATA_ATOL_V)

        # Positive: a non-canonical or zero index is never read, whatever the
        # map size.
        for key in ("G_01_1", "B_0_1")
            net = _cdf_net()
            net["shunt"]["sh"][key] = 0.5
            h = only(_cdf_hits(_cdf_run(spec_conformance_check, net),
                               "W.SPEC.SHUNT_ENTRY_OUTSIDE_MAP"))
            @test h.detail["entries"] == [key]
        end

        # Boundary: a zero entry beyond the map carries nothing and is not
        # reported; entries inside a two-terminal map are not reported.
        net = _cdf_net()
        net["shunt"]["sh"]["B_2_2"] = 0.0
        @test isempty(_cdf_hits(_cdf_run(spec_conformance_check, net),
                                "W.SPEC.SHUNT_ENTRY_OUTSIDE_MAP"))
        net["shunt"]["sh"]["terminal_map"] = ["a", "n"]
        net["shunt"]["sh"]["B_2_2"] = 0.01
        @test isempty(_cdf_hits(_cdf_run(spec_conformance_check, net),
                                "W.SPEC.SHUNT_ENTRY_OUTSIDE_MAP"))
    end

    @testset "I.RED.ZERO_CAPACITORS" begin
        # Positive: every q_rated entry zero.
        net = _cdf_net()
        net["capacitor"]["c"]["q_rated"] = [0.0]
        h = only(_cdf_hits(_cdf_run(redundancy_check, net), "I.RED.ZERO_CAPACITORS"))
        @test h.severity == INFO
        @test h.detail["capacitors"] == ["c"]
        @test length(_cdf_hits(_cdf_run(redundancy_check, _cdf_roundtrip(net)),
                               "I.RED.ZERO_CAPACITORS")) == 1
        @test collect(BMOPFTools.JSON3.read(BMOPFTools.JSON3.write(h.detail))[:capacitors]) == ["c"]

        # Negative: a WYE bank with one nonzero element is active.
        net = _cdf_net()
        net["bus"]["b2"]["terminal_names"] = ["a", "b", "c", "n"]
        net["capacitor"]["c"] = Dict{String,Any}("bus" => "b2",
            "terminal_map" => ["a", "b", "c", "n"], "configuration" => "WYE",
            "q_rated" => [0.0, 500.0, 0.0], "v_nom" => 230.0)
        @test isempty(_cdf_hits(_cdf_run(redundancy_check, net), "I.RED.ZERO_CAPACITORS"))

        # Positive: SINGLE_PHASE stamps only q_rated[1], so [0, 500] is inert;
        # an empty q_rated stamps zero on every element.
        for q in ([0.0, 500.0], Float64[])
            net = _cdf_net()
            net["capacitor"]["c"]["q_rated"] = q
            @test length(_cdf_hits(_cdf_run(redundancy_check, net),
                                   "I.RED.ZERO_CAPACITORS")) == 1
        end
        # Negative: a scalar q_rated, which the model refuses, and a WYE bank
        # without a neutral (W.SPEC.CAP_WYE_NO_NEUTRAL) are other checks'
        # defects, not this notice.
        net = _cdf_net()
        net["capacitor"]["c"]["q_rated"] = 0.0
        @test isempty(_cdf_hits(_cdf_run(redundancy_check, net), "I.RED.ZERO_CAPACITORS"))
        net = _cdf_net()
        net["bus"]["b2"]["terminal_names"] = ["a", "b", "c", "d", "n"]
        net["capacitor"]["c"] = Dict{String,Any}("bus" => "b2",
            "terminal_map" => ["a", "b", "c", "d"], "configuration" => "WYE",
            "q_rated" => [0.0, 0.0, 0.0], "v_nom" => 230.0)
        @test any(x -> x.code == "W.SPEC.CAP_WYE_NO_NEUTRAL",
                  _cdf_run(spec_conformance_check, net))
        @test isempty(_cdf_hits(_cdf_run(redundancy_check, net), "I.RED.ZERO_CAPACITORS"))

        # Boundary: a capacitor without q_rated is a completeness error, not
        # this notice, and the pass does not fail on it.
        delete!(net["capacitor"]["c"], "q_rated")
        @test isempty(_cdf_hits(_cdf_run(redundancy_check, net), "I.RED.ZERO_CAPACITORS"))
    end
end
