using Test, BMOPFTools

# Helpers are prefixed `_fcd_` so this file can be included next to its siblings.

# Four-wire AC feeder: source bus b1, then l1 (b1-b2) and l2 (b2-b3); the
# transformer hangs off b1 to bt. Only b2 is an adjacency bus for the
# impedance-spread check (source and transformer buses are excluded).
function _fcd_ac_net()
    bus() = Dict{String,Any}("terminal_names" => ["a", "b", "c", "n"],
        "perfectly_grounded_terminals" => ["n"],
        "v_min" => [200.0, 200.0, 200.0], "v_max" => [260.0, 260.0, 260.0],
        "vn_max" => 10.0)
    Dict{String,Any}(
        "terminal_conventions" => Dict{String,Any}("phase" => ["a", "b", "c"],
            "neutral" => ["n"], "earth" => String[]),
        "bus" => Dict{String,Any}("b1" => bus(), "b2" => bus(), "b3" => bus(), "bt" => bus()),
        "voltage_source" => Dict{String,Any}("s" => Dict{String,Any}("bus" => "b1",
            "terminal_map" => ["a", "b", "c"],
            "v_magnitude" => [230.0, 230.0, 230.0], "v_angle" => [0.0, -2π / 3, 2π / 3])),
        "linecode" => Dict{String,Any}("lc" => Dict{String,Any}(
            "R_series_1_1" => 1.0, "X_series_1_1" => 0.0)),
        "line" => Dict{String,Any}(
            "l1" => Dict{String,Any}("bus_from" => "b1", "bus_to" => "b2",
                "linecode" => "lc", "length" => 1.0),
            "l2" => Dict{String,Any}("bus_from" => "b2", "bus_to" => "b3",
                "linecode" => "lc", "length" => 1.0)),
        "load" => Dict{String,Any}("ld" => Dict{String,Any}("bus" => "b3",
            "terminal_map" => ["a", "b", "c", "n"], "configuration" => "WYE",
            "model" => "constant_impedance", "v_nom" => 230.0,
            "p_nom" => [1e3, 1e3, 1e3], "q_nom" => [0.0, 0.0, 0.0])),
        "generator" => Dict{String,Any}("g" => Dict{String,Any}("bus" => "b3",
            "terminal_map" => ["a", "b", "c", "n"], "configuration" => "WYE",
            "cost" => [0.1, 0.1, 0.1], "i_max" => [50.0, 50.0, 50.0, 50.0])),
        "ibr" => Dict{String,Any}("inv" => Dict{String,Any}("bus" => "b3",
            "terminal_map" => ["a", "b", "c", "n"], "topology" => "FOUR_LEG",
            "s_max" => [5e3, 5e3, 5e3])),
        "transformer" => Dict{String,Any}(BMOPFTools.TRANSFORMER_SUBTYPES[1] =>
            Dict{String,Any}("t" => Dict{String,Any}("bus_from" => "b1", "bus_to" => "bt",
                "v_nom_from" => 11e3, "v_nom_to" => 400.0))),
        "wire_data" => Dict{String,Any}("w" => Dict{String,Any}(
            "gmr" => 0.0039, "radius" => 0.005, "eps_r" => 2.3)),
    )
end

# Three-wire bipole DC bus with one grounding on the metallic return.
function _fcd_dc_net()
    Dict{String,Any}(
        "dc_bus" => Dict{String,Any}("d" => Dict{String,Any}(
            "terminal_names" => ["p", "m", "q"],
            "pole" => Dict{String,Any}("p" => "POSITIVE", "m" => "METALLIC_RETURN",
                "q" => "NEGATIVE"),
            "v_dc_min" => [700.0, 0.0, -900.0], "v_dc_max" => [900.0, 0.0, -700.0],
            "vdc_ln_min" => 700.0, "vdc_ln_max" => 900.0,
            "vdc_ll_min" => 1400.0, "vdc_ll_max" => 1800.0)),
        "dc_branch" => Dict{String,Any}(),
        "dc_grounding" => Dict{String,Any}("g" => Dict{String,Any}(
            "dc_bus" => "d", "terminal" => "m", "r" => 0.0)),
    )
end

function _fcd_domain(net)
    f = Finding[]
    domain_rules_check(net, f)
    f
end
function _fcd_integrity(net)
    f = Finding[]
    integrity_check(net, f)
    f
end
_fcd_hits(f, code) = [x for x in f if x.code == code]
_fcd_has(f, code) = any(x -> x.code == code, f)

# Apply `mutate!` to a fresh copy of the network and run the domain pass.
function _fcd_mut(mutate!::Function, base::Dict)
    net = deepcopy(base)
    mutate!(net)
    _fcd_domain(net)
end
_fcd_mut(base::Dict, mutate!::Function) = _fcd_mut(mutate!, base)

@testset "Finding coverage: domain rules, wire geometry, device indexing" begin
    ac = _fcd_ac_net()
    dc = _fcd_dc_net()
    ac_base = _fcd_domain(ac)
    dc_base = _fcd_domain(dc)

    @testset "bus voltage bound signs" begin
        for code in ("E.DOM.VMIN_NEGATIVE", "E.DOM.VMAX_NONPOSITIVE", "E.DOM.VNMAX_NEGATIVE")
            @test !_fcd_has(ac_base, code)
        end
        f = _fcd_mut(ac, n -> n["bus"]["b2"]["v_min"] = [200.0, -1.0, 200.0])
        h = only(_fcd_hits(f, "E.DOM.VMIN_NEGATIVE"))
        @test h.component_id == "b2"
        @test h.detail["v_min"] == [200.0, -1.0, 200.0]
        # Zero is a valid lower bound.
        @test !_fcd_has(_fcd_mut(ac, n -> n["bus"]["b2"]["v_min"] = [0.0, 0.0, 0.0]),
            "E.DOM.VMIN_NEGATIVE")

        f = _fcd_mut(ac, n -> n["bus"]["b2"]["v_max"] = [260.0, 0.0, 260.0])
        h = only(_fcd_hits(f, "E.DOM.VMAX_NONPOSITIVE"))
        @test h.component_id == "b2"
        @test h.detail["v_max"] == [260.0, 0.0, 260.0]
        @test _fcd_has(_fcd_mut(ac, n -> n["bus"]["b2"]["v_max"] = -5.0),
            "E.DOM.VMAX_NONPOSITIVE")

        f = _fcd_mut(ac, n -> n["bus"]["b2"]["vn_max"] = -1.0)
        h = only(_fcd_hits(f, "E.DOM.VNMAX_NEGATIVE"))
        @test h.detail["vn_max"] == -1.0
        @test !_fcd_has(_fcd_mut(ac, n -> n["bus"]["b2"]["vn_max"] = 0.0),
            "E.DOM.VNMAX_NEGATIVE")
    end

    @testset "E.DOM.DC_VBOUND_INVALID" begin
        @test !_fcd_has(dc_base, "E.DOM.DC_VBOUND_INVALID")
        # Line-to-ground pair out of order.
        f = _fcd_mut(dc, n -> n["dc_bus"]["d"]["v_dc_min"] = [950.0, 0.0, -900.0])
        h = only(_fcd_hits(f, "E.DOM.DC_VBOUND_INVALID"))
        @test h.component_type == :dc_bus
        @test h.detail["v_dc_min"] == [950.0, 0.0, -900.0]
        # Line-to-neutral and line-to-line pairs out of order.
        @test length(_fcd_hits(_fcd_mut(dc, n -> n["dc_bus"]["d"]["vdc_ln_min"] = 901.0),
            "E.DOM.DC_VBOUND_INVALID")) == 1
        @test length(_fcd_hits(_fcd_mut(dc, n -> n["dc_bus"]["d"]["vdc_ll_min"] = 1801.0),
            "E.DOM.DC_VBOUND_INVALID")) == 1
        # Equal bounds are ordered.
        f = _fcd_mut(dc) do n
            b = n["dc_bus"]["d"]
            b["v_dc_min"] = copy(b["v_dc_max"])
            b["vdc_ln_min"] = b["vdc_ln_max"]
            b["vdc_ll_min"] = b["vdc_ll_max"]
        end
        @test !_fcd_has(f, "E.DOM.DC_VBOUND_INVALID")
    end

    @testset "W.DOM.DC_POLE_SIGN" begin
        @test !_fcd_has(dc_base, "W.DOM.DC_POLE_SIGN")
        # POSITIVE pole whose upper bound is not above zero (zero included).
        f = _fcd_mut(dc) do n
            n["dc_bus"]["d"]["v_dc_min"][1] = -10.0
            n["dc_bus"]["d"]["v_dc_max"][1] = 0.0
        end
        @test only(_fcd_hits(f, "W.DOM.DC_POLE_SIGN")).component_id == "d"
        # NEGATIVE pole whose lower bound is not below zero (zero included).
        f = _fcd_mut(dc) do n
            n["dc_bus"]["d"]["v_dc_min"][3] = 0.0
            n["dc_bus"]["d"]["v_dc_max"][3] = 10.0
        end
        @test length(_fcd_hits(f, "W.DOM.DC_POLE_SIGN")) == 1
        # Bounds that merely reach zero from the correct side are accepted.
        f = _fcd_mut(dc) do n
            n["dc_bus"]["d"]["v_dc_min"][1] = 0.0
            n["dc_bus"]["d"]["v_dc_max"][3] = 0.0
        end
        @test !_fcd_has(f, "W.DOM.DC_POLE_SIGN")
    end

    @testset "DC bound families need the wires they refer to" begin
        @test !_fcd_has(dc_base, "E.DOM.DC_LL_BOUND_NO_POLE")
        @test !_fcd_has(dc_base, "E.DOM.DC_LN_BOUND_NO_NEUTRAL")
        two_wire!(n) = begin
            b = n["dc_bus"]["d"]
            b["terminal_names"] = ["p", "m"]
            b["pole"] = Dict{String,Any}("p" => "POSITIVE", "m" => "METALLIC_RETURN")
            b["v_dc_min"] = [700.0, 0.0]; b["v_dc_max"] = [900.0, 0.0]
        end
        f = _fcd_mut(dc, two_wire!)
        h = only(_fcd_hits(f, "E.DOM.DC_LL_BOUND_NO_POLE"))
        @test h.detail["wires"] == 2
        # Two wires are enough for a line-to-neutral bound.
        @test !_fcd_has(f, "E.DOM.DC_LN_BOUND_NO_NEUTRAL")

        f = _fcd_mut(dc) do n
            b = n["dc_bus"]["d"]
            b["terminal_names"] = ["p"]
            b["pole"] = Dict{String,Any}("p" => "POSITIVE")
            b["v_dc_min"] = [700.0]; b["v_dc_max"] = [900.0]
            delete!(b, "vdc_ll_min"); delete!(b, "vdc_ll_max")
        end
        h = only(_fcd_hits(f, "E.DOM.DC_LN_BOUND_NO_NEUTRAL"))
        @test h.detail["wires"] == 1
        @test !_fcd_has(f, "E.DOM.DC_LL_BOUND_NO_POLE")
    end

    @testset "W.DOM.DC_VBOUND_INCONSISTENT" begin
        # Base: the line-to-line band covers what the pole bounds can reach.
        @test !_fcd_has(dc_base, "W.DOM.DC_VBOUND_INCONSISTENT")
        # A ceiling below the smallest reachable pole-to-pole voltage
        # (700 V - (-700 V)) cannot hold.
        f = _fcd_mut(dc) do n
            n["dc_bus"]["d"]["vdc_ll_min"] = 1200.0
            n["dc_bus"]["d"]["vdc_ll_max"] = 1300.0
        end
        h = only(_fcd_hits(f, "W.DOM.DC_VBOUND_INCONSISTENT"))
        @test h.detail["vdc_ll_max"] == 1300.0
    end

    @testset "E.DOM.DC_RATING_NONPOSITIVE" begin
        # Second bus `e`, joined to `d` by one rated branch.
        branch!(n) = begin
            n["dc_bus"]["e"] = deepcopy(n["dc_bus"]["d"])
            n["dc_branch"]["br"] = Dict{String,Any}("dc_bus_from" => "d", "dc_bus_to" => "e",
                "r" => [0.1, 0.1, 0.1], "i_max" => [100.0, 100.0, 100.0], "p_max" => 1e5)
        end
        @test !_fcd_has(_fcd_mut(dc, branch!), "E.DOM.DC_RATING_NONPOSITIVE")
        f = _fcd_mut(dc, n -> (branch!(n); n["dc_branch"]["br"]["i_max"] = [100.0, -1.0, 100.0]))
        h = only(_fcd_hits(f, "E.DOM.DC_RATING_NONPOSITIVE"))
        @test h.component_type == :dc_branch
        @test h.detail["i_max"] == [100.0, -1.0, 100.0]
        f = _fcd_mut(dc, n -> (branch!(n); n["dc_branch"]["br"]["p_max"] = -1.0))
        h = only(_fcd_hits(f, "E.DOM.DC_RATING_NONPOSITIVE"))
        @test h.detail["p_max"] == -1.0
        # Boundary: zero is a valid off rating (the OPF pins the conductor
        # current or the power), reported as W.DOM.ZERO_LIMIT, not an error.
        for (field, v) in (("i_max", [100.0, 0.0, 100.0]), ("p_max", 0.0))
            f = _fcd_mut(dc, n -> (branch!(n); n["dc_branch"]["br"][field] = v))
            @test !_fcd_has(f, "E.DOM.DC_RATING_NONPOSITIVE")
            h = only(_fcd_hits(f, "W.DOM.ZERO_LIMIT"))
            @test h.component_type == :dc_branch && h.detail["field"] == field
        end
    end

    @testset "W.DOM.DC_GROUNDING_R_NEGATIVE" begin
        # Base grounding has r = 0 (boundary).
        @test !_fcd_has(dc_base, "W.DOM.DC_GROUNDING_R_NEGATIVE")
        f = _fcd_mut(dc, n -> n["dc_grounding"]["g"]["r"] = -0.5)
        h = only(_fcd_hits(f, "W.DOM.DC_GROUNDING_R_NEGATIVE"))
        @test h.component_id == "g"
        @test h.detail["r"] == -0.5
        @test h.severity == WARNING
    end

    @testset "W.DOM.DC_R_NEGATIVE, W.DOM.DC_R_ZERO" begin
        branch!(n, r) = (n["dc_branch"]["br"] = Dict{String,Any}("dc_bus_from" => "d",
            "dc_bus_to" => "d", "terminal_map_from" => ["p", "q", "m"],
            "terminal_map_to" => ["p", "q", "m"], "r" => r))
        f = _fcd_mut(dc, n -> branch!(n, [0.1, 1e-9, 0.1]))
        @test !_fcd_has(f, "W.DOM.DC_R_NEGATIVE") && !_fcd_has(f, "W.DOM.DC_R_ZERO")
        # A null entry is neither: the OPF build refuses it.
        f = _fcd_mut(dc, n -> branch!(n, Any[0.1, nothing, 0.1]))
        @test !_fcd_has(f, "W.DOM.DC_R_NEGATIVE") && !_fcd_has(f, "W.DOM.DC_R_ZERO")
        f = _fcd_mut(dc, n -> branch!(n, [0.1, -0.2, 0.0]))
        for (code, position) in (("W.DOM.DC_R_NEGATIVE", 2), ("W.DOM.DC_R_ZERO", 3))
            h = only(_fcd_hits(f, code))
            @test h.component_type == :dc_branch && h.component_id == "br"
            @test h.severity == WARNING
            @test h.detail["conductors"] == [position]
        end
    end

    @testset "I.DOM.DC_MULTIPOINT_GROUNDING" begin
        @test !_fcd_has(dc_base, "I.DOM.DC_MULTIPOINT_GROUNDING")
        # Two encodings of one perfect grounding on one terminal: one earth
        # connection point, so no earth current path (boundary).
        @test !_fcd_has(_fcd_mut(dc, n -> n["dc_bus"]["d"]["perfectly_grounded_terminals"] = ["m"]),
            "I.DOM.DC_MULTIPOINT_GROUNDING")
        second!(n) = begin
            n["dc_bus"]["e"] = deepcopy(n["dc_bus"]["d"])
            n["dc_grounding"]["g2"] = Dict{String,Any}("dc_bus" => "e", "terminal" => "m", "r" => 0.5)
        end
        # Two buses, one grounding each, not joined: two separate networks.
        @test !_fcd_has(_fcd_mut(dc, second!), "I.DOM.DC_MULTIPOINT_GROUNDING")
        # A branch joins them into one network with two earth connections.
        # A load across d's pole and return ties its grounded return to the
        # conductors, so the two groundings close a path through earth.
        load!(n) = n["dc_load"] = Dict{String,Any}("ld" => Dict{String,Any}(
            "dc_bus" => "d", "terminal_map" => ["p", "m"], "p" => 1000.0))
        f = _fcd_mut(dc) do n
            second!(n)
            load!(n)
            n["dc_branch"]["br"] = Dict{String,Any}("dc_bus_from" => "d", "dc_bus_to" => "e",
                "terminal_map_from" => ["p", "m", "q"], "terminal_map_to" => ["p", "m", "q"],
                "r" => [0.1, 0.1, 0.1])
        end
        @test !_fcd_has(f, "W.DOM.DC_MULTIPOINT_GROUNDING")
        h = only(_fcd_hits(f, "I.DOM.DC_MULTIPOINT_GROUNDING"))
        @test h.severity == INFO
        @test h.detail["n_earth_terminals"] == 2
        @test h.detail["dc_buses"] == ["d", "e"]
        @test sort([c["kind"] for c in h.detail["earth_connections"]]) ==
            ["perfect_grounding", "resistive_grounding"]
        # An earth-return port is an earth connection too: a one-terminal
        # load on the far bus, with no grounding there.
        f = _fcd_mut(dc) do n
            n["dc_bus"]["e"] = deepcopy(n["dc_bus"]["d"])
            n["dc_branch"]["br"] = Dict{String,Any}("dc_bus_from" => "d", "dc_bus_to" => "e",
                "terminal_map_from" => ["p"], "terminal_map_to" => ["p"], "r" => [0.1])
            load!(n)
            n["dc_load"]["l"] = Dict{String,Any}("dc_bus" => "e",
                "terminal_map" => ["p"], "p" => 1000.0)
        end
        h = only(_fcd_hits(f, "I.DOM.DC_MULTIPOINT_GROUNDING"))
        @test sort([c["kind"] for c in h.detail["earth_connections"]]) ==
            ["earth_return_port", "perfect_grounding"]
    end

    @testset "generator cost range" begin
        @test !_fcd_has(ac_base, "W.DOM.GEN_COST_NEGATIVE")
        @test !_fcd_has(ac_base, "W.DOM.GEN_COST_HIGH")
        cost_max = Float64(BMOPFTools._DEFAULT_THRESHOLDS["cost_max_per_kwh"])
        f = _fcd_mut(ac, n -> n["generator"]["g"]["cost"] = [0.1, -0.1, 0.1])
        h = only(_fcd_hits(f, "W.DOM.GEN_COST_NEGATIVE"))
        @test h.detail["cost"] == [0.1, -0.1, 0.1]
        @test !_fcd_has(f, "W.DOM.GEN_COST_HIGH")
        @test !_fcd_has(_fcd_mut(ac, n -> n["generator"]["g"]["cost"] = [0.0, 0.0, 0.0]),
            "W.DOM.GEN_COST_NEGATIVE")

        f = _fcd_mut(ac, n -> n["generator"]["g"]["cost"] = fill(2 * cost_max, 3))
        h = only(_fcd_hits(f, "W.DOM.GEN_COST_HIGH"))
        @test h.detail["threshold"] == cost_max
        # A cost exactly at the threshold is accepted.
        @test !_fcd_has(_fcd_mut(ac, n -> n["generator"]["g"]["cost"] = fill(cost_max, 3)),
            "W.DOM.GEN_COST_HIGH")
    end

    @testset "W.DOM.LC_ZERO_R and E.DOM.NEGATIVE_VALUE" begin
        @test !_fcd_has(ac_base, "W.DOM.LC_ZERO_R")
        @test !_fcd_has(ac_base, "E.DOM.NEGATIVE_VALUE")
        r_min = Float64(BMOPFTools._DEFAULT_THRESHOLDS["r_series_min"])
        f = _fcd_mut(ac, n -> n["linecode"]["lc"]["R_series_1_1"] = 0.0)
        h = only(_fcd_hits(f, "W.DOM.LC_ZERO_R"))
        @test h.component_id == "lc"
        @test h.detail["entries"] == [1]
        @test h.detail["threshold"] == r_min
        @test !_fcd_has(f, "E.DOM.NEGATIVE_VALUE")
        # A self-resistance exactly at the threshold is accepted.
        @test !_fcd_has(_fcd_mut(ac, n -> n["linecode"]["lc"]["R_series_1_1"] = r_min),
            "W.DOM.LC_ZERO_R")

        f = _fcd_mut(ac, n -> n["linecode"]["lc"]["X_series_1_1"] = -1.0)
        # Negative series values are solved as given: warnings from the
        # provenance pass, not a domain error.
        @test !_fcd_has(f, "E.DOM.NEGATIVE_VALUE")
        f = _fcd_mut(ac, n -> n["linecode"]["lc"]["R_series_1_1"] = -1.0)
        @test !_fcd_has(f, "E.DOM.NEGATIVE_VALUE")
        f = _fcd_mut(ac, n -> n["line"]["l2"]["length"] = -1.0)
        h = only(_fcd_hits(f, "E.DOM.NEGATIVE_VALUE"))
        @test h.component_type == :line
        @test h.detail["field"] == "length"
    end

    @testset "E.LOAD.VNOM_NONPOSITIVE" begin
        @test !_fcd_has(ac_base, "E.LOAD.VNOM_NONPOSITIVE")
        f = _fcd_mut(ac, n -> n["load"]["ld"]["v_nom"] = 0.0)
        @test only(_fcd_hits(f, "E.LOAD.VNOM_NONPOSITIVE")).component_id == "ld"
        # Vector form with one non-positive entry.
        f = _fcd_mut(ac, n -> n["load"]["ld"]["v_nom"] = [230.0, -230.0, 230.0])
        @test length(_fcd_hits(f, "E.LOAD.VNOM_NONPOSITIVE")) == 1
        # Constant-power loads do not use v_nom.
        f = _fcd_mut(ac) do n
            n["load"]["ld"]["model"] = "constant_power"
            n["load"]["ld"]["v_nom"] = 0.0
        end
        @test !_fcd_has(f, "E.LOAD.VNOM_NONPOSITIVE")
    end

    @testset "E.DOM.INV_SMAX_NONPOSITIVE" begin
        @test !_fcd_has(ac_base, "E.DOM.INV_SMAX_NONPOSITIVE")
        f = _fcd_mut(ac, n -> n["ibr"]["inv"]["s_max"] = [5e3, -1.0, 5e3])
        h = only(_fcd_hits(f, "E.DOM.INV_SMAX_NONPOSITIVE"))
        @test h.component_id == "inv"
        @test h.detail["s_max"] == [5e3, -1.0, 5e3]
        # A zero is a valid "off" rating (#751): a warning, not this error.
        f = _fcd_mut(ac, n -> n["ibr"]["inv"]["s_max"] = [5e3, 0.0, 5e3])
        @test !_fcd_has(f, "E.DOM.INV_SMAX_NONPOSITIVE")
        @test _fcd_has(f, "W.DOM.ZERO_LIMIT")
    end

    @testset "E.DOM.XFMR_VREF_INVALID" begin
        @test !_fcd_has(ac_base, "E.DOM.XFMR_VREF_INVALID")
        sub = BMOPFTools.TRANSFORMER_SUBTYPES[1]
        f = _fcd_mut(ac, n -> n["transformer"][sub]["t"]["v_nom_to"] = 0.0)
        h = only(_fcd_hits(f, "E.DOM.XFMR_VREF_INVALID"))
        @test h.component_id == "t"
        @test h.detail["v_nom_to"] == 0.0
        f = _fcd_mut(ac, n -> n["transformer"][sub]["t"]["v_nom_from"] = -11e3)
        @test only(_fcd_hits(f, "E.DOM.XFMR_VREF_INVALID")).detail["v_nom_from"] == -11e3
    end

    @testset "adjacent line impedance spread (INFO and WARNING bands)" begin
        z_info = Float64(BMOPFTools._DEFAULT_THRESHOLDS["z_spread_info"])
        z_warn = Float64(BMOPFTools._DEFAULT_THRESHOLDS["z_spread_warn"])
        icode, wcode = "I.DOM.LINE_IMPEDANCE_SPREAD", "W.DOM.LINE_IMPEDANCE_SPREAD"
        # l1 and l2 share linecode `lc` (R = 1 Ω/m, X = 0), so the ratio at b2
        # equals the length ratio exactly.
        spread(ratio) = _fcd_mut(ac, n -> n["line"]["l2"]["length"] = ratio)
        @test !_fcd_has(ac_base, icode) && !_fcd_has(ac_base, wcode)
        f = spread(z_info / 2)
        @test !_fcd_has(f, icode) && !_fcd_has(f, wcode)
        # Exactly at the INFO threshold.
        f = spread(z_info)
        h = only(_fcd_hits(f, icode))
        @test h.severity == BMOPFTools.INFO
        @test h.detail["ratio"] == z_info
        @test h.detail["bus"] == "b2"
        @test Set((h.detail["line_a"], h.detail["line_b"])) == Set(("l1", "l2"))
        @test !_fcd_has(f, wcode)
        # Inside the INFO band.
        f = spread(z_warn / 2)
        @test _fcd_has(f, icode) && !_fcd_has(f, wcode)
        # Exactly at the WARNING threshold, and beyond it.
        for ratio in (z_warn, 10 * z_warn)
            f = spread(ratio)
            h = only(_fcd_hits(f, wcode))
            @test h.severity == BMOPFTools.WARNING
            @test h.detail["threshold_warn"] == z_warn
            @test !_fcd_has(f, icode)
        end
    end

    @testset "W.DOM.WIRE_GMR_RATIO" begin
        @test !_fcd_has(ac_base, "W.DOM.WIRE_GMR_RATIO")
        f = _fcd_mut(ac, n -> n["wire_data"]["w"]["gmr"] = 0.0005)
        h = only(_fcd_hits(f, "W.DOM.WIRE_GMR_RATIO"))
        @test h.component_type == :wire_data
        @test h.detail["gmr_ratio"] ≈ 0.1
        # A ratio exactly at the 0.2 minimum is accepted.
        f = _fcd_mut(ac, n -> (n["wire_data"]["w"]["gmr"] = 0.002; n["wire_data"]["w"]["radius"] = 0.01))
        @test !_fcd_has(f, "W.DOM.WIRE_GMR_RATIO")
    end

    @testset "W.DOM.WIRE_EPS_R_RANGE" begin
        @test !_fcd_has(ac_base, "W.DOM.WIRE_EPS_R_RANGE")
        for eps_r in (1.0, 12.0)
            f = _fcd_mut(ac, n -> n["wire_data"]["w"]["eps_r"] = eps_r)
            @test only(_fcd_hits(f, "W.DOM.WIRE_EPS_R_RANGE")).detail["eps_r"] == eps_r
        end
        # Both range ends are inclusive.
        for eps_r in load_config()["domain_rules"]["wire_geometry"]["eps_r_range"]
            f = _fcd_mut(ac, n -> n["wire_data"]["w"]["eps_r"] = eps_r)
            @test !_fcd_has(f, "W.DOM.WIRE_EPS_R_RANGE")
        end
    end

    @testset "W.INT.IMAX_NO_NEUTRAL" begin
        # Base generator rates all four conductors (three phases plus neutral).
        @test !_fcd_has(_fcd_integrity(ac), "W.INT.IMAX_NO_NEUTRAL")
        net = deepcopy(ac)
        net["generator"]["g"]["i_max"] = [50.0, 50.0, 50.0]
        net["ibr"]["inv"]["i_max"] = [20.0, 20.0, 20.0]
        hits = _fcd_hits(_fcd_integrity(net), "W.INT.IMAX_NO_NEUTRAL")
        @test Set((h.component_type, h.component_id) for h in hits) ==
            Set(((:generator, "g"), (:ibr, "inv")))
        for h in hits
            @test h.detail["field"] == "i_max"
            @test h.detail["expected_lengths"] == [3, 4]
            @test h.detail["indexing_domain"] == "phases_then_neutral"
        end
        # A single-phase WYE unit (one phase plus neutral) is exempt.
        net = deepcopy(ac)
        net["generator"]["g"]["terminal_map"] = ["a", "n"]
        net["generator"]["g"]["cost"] = [0.1]
        net["generator"]["g"]["i_max"] = [50.0]
        @test !_fcd_has(_fcd_integrity(net), "W.INT.IMAX_NO_NEUTRAL")
        # No neutral in the map: a phase-only rating is complete.
        net = deepcopy(ac)
        net["generator"]["g"]["terminal_map"] = ["a", "b", "c"]
        net["generator"]["g"]["i_max"] = [50.0, 50.0, 50.0]
        @test !_fcd_has(_fcd_integrity(net), "W.INT.IMAX_NO_NEUTRAL")
    end
end
