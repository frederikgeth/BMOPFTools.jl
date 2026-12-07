using Test, BMOPFTools, JSON3

# Volt-Watt inputs that used to be accepted without a check (issue #524):
#
# - a profile selecting a base (`P_MAX`, `P_AVAILABLE`) the device does not
#   declare: E.INT.VOLT_WATT_BASE_MISSING;
# - `p_limits` outside 0 ≤ p_low ≤ p_high ≤ 1: W.INT.VOLT_WATT_PLIMITS;
# - one rule for dividing `p_avail` over the coils (in proportion to `s_max`,
#   else equal shares), shared by augmentation, the builder and solution_check.
#
# Uses the network and helpers of ibr_spec_equations_tests.jl (`_ibr_net`,
# `_ibr`, `_ibr_opf`, `_ibr_u`, `_ibr_s`, `_ibr_fvw`, `_ibr_hinge`,
# `_ibr_hinge_gap`), which runtests.jl includes first.

const _VW_BPS = [253.0, 260.0]
# Active power, in W, that a solved point may sit from the smoothed curve: the
# solver residual at SOLVER_TIGHT_HINGE on a kW-scale device, as in the
# Volt-Watt cases of ibr_spec_equations_tests.jl.
const _VW_SOLVER_W = 1e-2

_vw_profile(; p_ref="S_MAX", p_limits=[0.2, 1.0]) = Dict{String,Any}(
    "voltage_reference" => "PN_PER_PHASE", "breakpoints" => copy(_VW_BPS),
    "p_limits" => p_limits, "p_ref" => p_ref)

function _vw_net(; p_ref="S_MAX", p_limits=[0.2, 1.0], topology="FOUR_LEG",
                 magnitude=fill(255.0, 3), kw...)
    net = _ibr_net(; magnitude)
    net["control_profile"] = Dict{String,Any}("cp" =>
        Dict{String,Any}("volt_watt" => _vw_profile(; p_ref, p_limits)))
    tm = topology == "THREE_LEG" ? ["a", "b", "c"] : ["a", "b", "c", "n"]
    net["ibr"]["pv"] = _ibr(tm, topology; s_max=[6000.0, 4000.0, 2000.0],
        control_profile="cp", kw...)
    net
end

_vw_integrity(net) = (f = Finding[]; integrity_check(net, f); f)
_vw_hits(f, code) = filter(x -> x.code == code, f)

@testset "IBR Volt-Watt inputs (#524)" begin
    @testset "E.INT.VOLT_WATT_BASE_MISSING" begin
        # P_MAX without p_max.
        f = _vw_integrity(_vw_net(p_ref="P_MAX", p_avail=6000.0))
        h = only(_vw_hits(f, "E.INT.VOLT_WATT_BASE_MISSING"))
        @test h.severity == BMOPFTools.ERROR
        @test h.component_type == :ibr && h.component_id == "pv"
        @test h.detail == Dict{String,Any}("ibr" => "pv", "control_profile" => "cp",
            "p_ref" => "P_MAX", "missing_field" => "p_max")
        # P_AVAILABLE without p_avail.
        f = _vw_integrity(_vw_net(p_ref="P_AVAILABLE", p_max=fill(5000.0, 3)))
        h = only(_vw_hits(f, "E.INT.VOLT_WATT_BASE_MISSING"))
        @test h.detail["p_ref"] == "P_AVAILABLE" && h.detail["missing_field"] == "p_avail"

        # S_MAX (the default) with an empty s_max: the cap is P ≤ 0 on every coil.
        net = _vw_net(p_ref="S_MAX", p_max=fill(3000.0, 3))
        net["ibr"]["pv"]["s_max"] = Float64[]
        h = only(_vw_hits(_vw_integrity(net), "E.INT.VOLT_WATT_BASE_MISSING"))
        @test h.detail["p_ref"] == "S_MAX" && h.detail["missing_field"] == "s_max"
        delete!(net["control_profile"]["cp"]["volt_watt"], "p_ref")     # default
        @test only(_vw_hits(_vw_integrity(net), "E.INT.VOLT_WATT_BASE_MISSING")).detail["p_ref"] == "S_MAX"
        # A curve the builder skips (unsupported p_unit) is not checked here;
        # E.INT.DROOP_UNSUPPORTED owns it.
        net = _vw_net(p_ref="P_MAX", p_avail=6000.0)
        net["control_profile"]["cp"]["volt_watt"]["p_unit"] = "W"
        f = _vw_integrity(net)
        @test isempty(_vw_hits(f, "E.INT.VOLT_WATT_BASE_MISSING"))
        @test !isempty(_vw_hits(f, "E.INT.DROOP_UNSUPPORTED"))

        # Negative: the selected base is declared.
        @test isempty(_vw_hits(_vw_integrity(_vw_net(p_ref="P_MAX", p_max=fill(5000.0, 3))),
                               "E.INT.VOLT_WATT_BASE_MISSING"))
        @test isempty(_vw_hits(_vw_integrity(_vw_net(p_ref="P_AVAILABLE", p_avail=6000.0)),
                               "E.INT.VOLT_WATT_BASE_MISSING"))
        @test isempty(_vw_hits(_vw_integrity(_vw_net(p_ref="S_MAX")),
                               "E.INT.VOLT_WATT_BASE_MISSING"))
        # Boundary: a declared zero is a declared base (the cap is P ≤ 0 by
        # intent), not a missing one.
        @test isempty(_vw_hits(_vw_integrity(_vw_net(p_ref="P_AVAILABLE", p_avail=0.0)),
                               "E.INT.VOLT_WATT_BASE_MISSING"))
        # Inactive law: THREE_LEG carries no droop, and a profile that also
        # declares a power factor is reported as a conflict instead.
        @test isempty(_vw_hits(_vw_integrity(_vw_net(p_ref="P_MAX", topology="THREE_LEG")),
                               "E.INT.VOLT_WATT_BASE_MISSING"))
        net = _vw_net(p_ref="P_MAX")
        net["control_profile"]["cp"]["power_factor"] = Dict{String,Any}("pf" => 0.95)
        f = _vw_integrity(net)
        @test isempty(_vw_hits(f, "E.INT.VOLT_WATT_BASE_MISSING"))
        @test !isempty(_vw_hits(f, "E.INT.CONTROL_PROFILE_CONFLICT"))
        # Augmentation derives p_max from s_max, which clears the Finding.
        aug, _ = augment_case(_vw_net(p_ref="P_MAX"))
        @test isempty(_vw_hits(_vw_integrity(aug), "E.INT.VOLT_WATT_BASE_MISSING"))
    end

    @testset "E.INT.VOLT_WATT_BASE_NEGATIVE" begin
        code = "E.INT.VOLT_WATT_BASE_NEGATIVE"
        # A charging-only battery: p_max = −1 kW per coil with ordered limits.
        # Its cap would rise from −1 kW to −0.2 kW with the voltage.
        net = _vw_net(p_ref="P_MAX", p_min=fill(-3000.0, 3), p_max=fill(-1000.0, 3))
        net["ibr"]["pv"]["prime_mover"] = "BATTERY"
        f = _vw_integrity(net)
        h = only(_vw_hits(f, code))
        @test h.severity == BMOPFTools.ERROR
        @test h.component_type == :ibr && h.component_id == "pv"
        @test h.detail["p_ref"] == "P_MAX" && h.detail["field"] == "p_max"
        @test h.detail["negative_entries"] == [1, 2, 3]
        @test JSON3.read(JSON3.write(h.detail), Dict{String,Any}) == h.detail
        @test isempty(_vw_hits(f, "E.INT.VOLT_WATT_BASE_MISSING"))
        @test isempty(_vw_hits(f, "W.INT.VOLT_WATT_PLIMITS"))
        # One negative coil is enough, and is named.
        h = only(_vw_hits(_vw_integrity(_vw_net(p_ref="P_MAX", p_max=[3000.0, -1000.0, 0.0])), code))
        @test h.detail["negative_entries"] == [2]
        # P_AVAILABLE: a negative device total makes every coil's share negative.
        h = only(_vw_hits(_vw_integrity(_vw_net(p_ref="P_AVAILABLE", p_avail=-500.0)), code))
        @test h.detail["field"] == "p_avail" && h.detail["negative_entries"] == [1]
        # Boundary: a zero base is accepted (the cap is P ≤ 0 by intent).
        @test isempty(_vw_hits(_vw_integrity(_vw_net(p_ref="P_MAX", p_max=zeros(3))), code))
        @test isempty(_vw_hits(_vw_integrity(_vw_net(p_ref="P_AVAILABLE", p_avail=0.0)), code))
        # Negative: a nonnegative base, and an inactive curve.
        @test isempty(_vw_hits(_vw_integrity(_vw_net(p_ref="P_MAX", p_max=fill(3000.0, 3))), code))
        @test isempty(_vw_hits(_vw_integrity(_vw_net(p_ref="P_MAX", topology="THREE_LEG",
                                                     p_max=fill(-1000.0, 3))), code))
    end

    @testset "W.INT.VOLT_WATT_PLIMITS" begin
        code = "W.INT.VOLT_WATT_PLIMITS"
        for bad in ([1.0, 0.2], [-0.1, 1.0], [0.2, 1.2], [-0.5, -0.1])
            f = _vw_integrity(_vw_net(p_limits=bad))
            h = only(_vw_hits(f, code))
            @test h.severity == BMOPFTools.WARNING
            @test h.component_type == :control_profile && h.component_id == "cp"
            @test h.detail == Dict{String,Any}("p_low" => bad[1], "p_high" => bad[2])
        end
        # Negative and boundary: p_low == p_high is valid, as are the ends 0 and 1.
        for good in ([0.2, 1.0], [0.5, 0.5], [0.0, 0.0], [1.0, 1.0], [0.0, 1.0])
            @test isempty(_vw_hits(_vw_integrity(_vw_net(p_limits=good)), code))
        end
        # A malformed shape is E.INT.VOLT_WATT_SHAPE alone.
        f = _vw_integrity(_vw_net(p_limits=[1.0]))
        @test isempty(_vw_hits(f, code))
        @test !isempty(_vw_hits(f, "E.INT.VOLT_WATT_SHAPE"))
    end

    @testset "serialization of the new Findings" begin
        net = _vw_net(p_ref="P_MAX", p_limits=[1.0, 0.2])
        f = _vw_integrity(net)
        new = filter(x -> x.code in ("E.INT.VOLT_WATT_BASE_MISSING", "W.INT.VOLT_WATT_PLIMITS"), f)
        @test length(new) == 2
        for x in new
            @test JSON3.read(JSON3.write(x.detail), Dict{String,Any}) == x.detail
        end
        # The case survives a JSON round trip with the same Findings.
        restored = parse_bmopf(JSON3.write(net); from_string=true)
        g = _vw_integrity(restored)
        key(x) = (x.code, x.severity, x.component_type, x.component_id, x.detail)
        @test sort(map(key, filter(x -> x.code in map(y -> y.code, new), g)); by=string) ==
              sort(map(key, new); by=string)
    end

    @testset "one rule for splitting p_avail over coils" begin
        # Closed form: 6 kW over ratings 6:4:2 kVA is 3, 2 and 1 kW.
        expected = [3000.0, 2000.0, 1000.0]
        net = _vw_net(p_ref="P_AVAILABLE", p_avail=6000.0)
        inv = net["ibr"]["pv"]
        # Builder and solution_check read this helper.
        @test BMOPFTools._ibr_p_avail_per_coil(inv, 3) ≈ expected rtol=RTOL_IDENTITY
        rules = BMOPFTools._ibr_control_rules(inv, net["control_profile"], ["n"], nothing)
        @test [BMOPFTools._ibr_droop_base(:P_AVAILABLE, k, rules.s_max, rules.p_max,
                                          rules.p_avail_per) for k in 1:3] ≈ expected rtol=RTOL_IDENTITY
        # Augmentation derives p_max from the same split.
        aug, _ = augment_case(deepcopy(net))
        @test aug["ibr"]["pv"]["p_max"] ≈ expected rtol=RTOL_IDENTITY
        # Fallback: no usable ratings gives equal shares.
        @test BMOPFTools._ibr_p_avail_per_coil(Dict{String,Any}("p_avail" => 6000.0), 3) ≈
              fill(2000.0, 3) rtol=RTOL_IDENTITY
        @test BMOPFTools._ibr_p_avail_per_coil(
            Dict{String,Any}("p_avail" => 6000.0, "s_max" => zeros(3)), 3) ≈
              fill(2000.0, 3) rtol=RTOL_IDENTITY
        @test BMOPFTools._ibr_p_avail_per_coil(
            Dict{String,Any}("p_avail" => 6000.0, "s_max" => [6000.0]), 3) ≈
              fill(2000.0, 3) rtol=RTOL_IDENTITY
        # Absent p_avail: a zero base on every coil.
        @test all(iszero, BMOPFTools._ibr_p_avail_per_coil(Dict{String,Any}(), 3))
    end

    @testset "solved Volt-Watt case with unequal coils passes solution_check" begin
        # The device is paid to inject, so each coil runs at its cap
        # share_k·f(U_k) with share = [3, 2, 1] kW (closed form above). The
        # 255 V source puts every coil voltage mid-slope, several smoothing
        # widths from either breakpoint, where the smoothed curve the engine
        # solves and the exact curve solution_check applies coincide.
        share = [3000.0, 2000.0, 1000.0]
        net = _vw_net(p_ref="P_AVAILABLE", p_avail=6000.0, p_min=zeros(3),
            p_max=fill(6000.0, 3), q_min=zeros(3), q_max=zeros(3), cost=fill(-2.0, 3))
        r = _ibr_opf(net)
        @test r["termination_status"] in SOLVED_STATUSES
        for (k, t) in enumerate(["a", "b", "c"])
            u = abs(_ibr_u(r, t) - _ibr_u(r, "n"))
            @test _VW_BPS[1] < u < _VW_BPS[2]                 # on the slope
            p = real(_ibr_s(r, "pv", t))
            exact = share[k] * _ibr_fvw(u, _VW_BPS, 0.2, 1.0)
            # The engine solves the smoothed hinge; its distance from the exact
            # curve is bounded by _ibr_hinge_gap, plus the solver's residual.
            @test abs(p - exact) ≤ share[k] * _ibr_hinge_gap(_VW_BPS, [1.0, 0.2]) + _VW_SOLVER_W
        end
        fs = Finding[]
        summary = BMOPFTools.solution_check(net, r, fs)
        @test !any(x -> startswith(x.code, "E.SOL"), fs)
        caps = Dict(row["terminal"] => row["exact_cap_W"] for row in summary["controller_compliance"]
                    if row["ibr"] == "pv")
        for (k, t) in enumerate(["a", "b", "c"])
            u = abs(_ibr_u(r, t) - _ibr_u(r, "n"))
            @test caps[t] ≈ share[k] * _ibr_fvw(u, _VW_BPS, 0.2, 1.0) rtol=RTOL_IDENTITY
        end
    end
end
