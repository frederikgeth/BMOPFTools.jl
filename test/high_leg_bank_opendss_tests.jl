# High-leg (four-wire) delta banks composed from BMOPF transformer records
# against OpenDSS. Included from runtests.jl when JuMP, Ipopt and
# OpenDSSDirect load.
#
# BMOPF has no high-leg bank object: a bank is a center_tap lighting unit plus
# one (open delta) or two (closed delta) single_phase power units whose
# secondaries share the service bus. The oracle is OpenDSS solving the same
# bank written with its own conventions: the center-tapped unit as a
# three-winding single-phase transformer, each power unit as a two-winding
# single-phase transformer between two secondary phases.
#
# Every winding has 0.5 % resistance and 1.5 % reactance on its own base
# (the values of the na_high_leg_open_delta teaching fixture), so in OpenDSS
# %r = 0.5 per winding, XHL = 3.0 for a power unit, and XHL = XHT = 3.0 and
# XLT = 2·1.5 = 3.0 for the center-tapped unit (XHL = xh + xl, XLT = 2·xl).

using Test
using OpenDSSDirect
using BMOPFTools

const _HL_FIXTURE = joinpath(@__DIR__, "data", "profiler_systems", "na_high_leg_open_delta.json")
const _HL_VLL = 7200.0 * sqrt(3)
# The high leg sits at √3 times the leg voltage less the load-dependent drop
# across the transformer impedances: 0.03 to 0.08 % in these cases. One percent is the
# bound the system-types tutorial states for the same bank; a high leg on the
# wrong side of a lighting leg is 2.6 times the leg voltage, not √3.
const HIGH_LEG_RATIO_RTOL = 0.01

# The teaching fixture at the transformers: the primary line and the earth
# electrodes are removed and the secondary neutral is solidly grounded, so the
# comparison isolates the bank. A 240 V load across the power unit's phases
# (b–c) loads the high leg. `closed` adds the second power unit (c–a);
# `delta` connects the primaries line to line.
function _hl_net(; closed::Bool, delta::Bool=false)
    net = parse_bmopf(_HL_FIXTURE)
    foreach(k -> delete!(net, k), ("line", "linecode", "shunt"))
    delete!(net["bus"], "pole")
    net["bus"]["svc"]["perfectly_grounded_terminals"] = ["n"]
    for (_, xs) in net["transformer"], (_, t) in xs
        t["bus_from"] = "sub"
    end
    net["load"]["welder"] = Dict{String,Any}("bus" => "svc", "terminal_map" => ["b", "c"],
        "configuration" => "SINGLE_PHASE", "p_nom" => [2000.0], "q_nom" => [600.0], "v_nom" => [240.0])
    if closed
        p2 = deepcopy(net["transformer"]["single_phase"]["power"])
        p2["terminal_map_from"] = ["c", "n"]
        p2["terminal_map_to"] = ["c", "a"]
        net["transformer"]["single_phase"]["power2"] = p2
    end
    if delta
        closed || throw(ArgumentError("the delta-primary case is closed"))
        for (st, id, tm) in (("center_tap", "lighting", ["a", "b"]),
                             ("single_phase", "power", ["b", "c"]),
                             ("single_phase", "power2", ["c", "a"]))
            t = net["transformer"][st][id]
            t["terminal_map_from"] = tm
            t["v_nom_from"] = _HL_VLL
            # Same per-unit impedance on the √3-larger primary base: ohms × 3.
            t["r_series_from"] *= 3
            t["x_series_from"] *= 3
        end
    end
    net
end

function _hl_deck(; closed::Bool, delta::Bool=false)
    kv = delta ? _HL_VLL / 1000 : 7.2
    pri(ph) = delta ? "sub.$ph.$(ph % 3 + 1)" : "sub.$ph.0"
    """
    New Circuit.hl basekv=$(_HL_VLL / 1000) phases=3 bus1=sub.1.2.3 pu=1.0 angle=0 MVAsc3=1e10 MVAsc1=1e10
    New Transformer.lighting phases=1 windings=3 ppm_antifloat=0 %noloadloss=0 %imag=0
    ~ wdg=1 bus=$(pri(1)) kv=$kv kva=50 %r=0.5
    ~ wdg=2 bus=svc.1.0 kv=0.12 kva=50 %r=0.5
    ~ wdg=3 bus=svc.0.2 kv=0.12 kva=50 %r=0.5
    ~ XHL=3.0 XHT=3.0 XLT=3.0
    New Transformer.power phases=1 windings=2 ppm_antifloat=0 %noloadloss=0 %imag=0
    ~ wdg=1 bus=$(pri(2)) kv=$kv kva=25 %r=0.5
    ~ wdg=2 bus=svc.2.3 kv=0.24 kva=25 %r=0.5
    ~ XHL=3.0
    """ * (closed ? """
    New Transformer.power2 phases=1 windings=2 ppm_antifloat=0 %noloadloss=0 %imag=0
    ~ wdg=1 bus=$(pri(3)) kv=$kv kva=25 %r=0.5
    ~ wdg=2 bus=svc.3.1 kv=0.24 kva=25 %r=0.5
    ~ XHL=3.0
    """ : "") * """
    New Load.lights_a phases=1 bus1=svc.1.0 kv=0.12 kw=4 kvar=1.3147 model=1 vminpu=0.5 vmaxpu=1.5
    New Load.lights_b phases=1 bus1=svc.2.0 kv=0.12 kw=4 kvar=1.3147 model=1 vminpu=0.5 vmaxpu=1.5
    New Load.motor phases=3 bus1=svc.1.2.3 conn=delta kv=0.24 kw=9 kvar=2.9583 model=1 vminpu=0.5 vmaxpu=1.5
    New Load.welder phases=1 bus1=svc.2.3 kv=0.24 kw=2 kvar=0.6 model=1 vminpu=0.5 vmaxpu=1.5
    Set VoltageBases=[$(_HL_VLL / 1000), 0.24]
    CalcVoltageBases
    """
end

# Solved service-bus voltages a, b, c from OpenDSS (nodes 1, 2, 3).
function _hl_ods(deck)
    OpenDSSDirect.dss("Clear")
    OpenDSSDirect.dss(deck * "Set tolerance=1e-10\nSet maxiterations=100\nSolve\n")
    OpenDSSDirect.Solution.Converged() || error("OpenDSS did not converge; not a valid oracle")
    names = lowercase.(OpenDSSDirect.Circuit.AllNodeNames())
    v = OpenDSSDirect.Circuit.AllBusVolts()
    node = Dict(names .=> v)
    Dict(t => node["svc.$k"] for (t, k) in (("a", 1), ("b", 2), ("c", 3)))
end
function _hl_bmopf(net)
    res = redirect_stdout(devnull) do
        solve_pf(net; optimizer=Main.Ipopt.Optimizer)
    end
    @test string(res["termination_status"]) in SOLVED_STATUSES
    Dict(t => complex(res["bus"]["svc"][t]["vr"], res["bus"]["svc"][t]["vi"]) for t in ("a", "b", "c"))
end
_hl_close(v, ref) = all(isapprox(v[t], ref[t]; atol=ORACLE_PF_ATOL_V, rtol=ORACLE_PF_RTOL)
                        for t in ("a", "b", "c"))

@testset "High-leg delta banks match OpenDSS" begin
    cases = ((closed=false, delta=false), (closed=true, delta=false), (closed=true, delta=true))
    refs = Dict{Any,Dict{String,ComplexF64}}()
    for c in cases
        @testset "closed=$(c.closed) delta=$(c.delta)" begin
            ref = refs[c] = _hl_ods(_hl_deck(; c...))
            net = _hl_net(; c...)
            @test _hl_close(_hl_bmopf(net), ref)
            # The high leg is the third conductor at about √3 times the legs.
            @test abs(ref["c"]) / abs(ref["a"]) ≈ sqrt(3) rtol = HIGH_LEG_RATIO_RTOL
            # analyze recognizes the bank: every power unit is verified, with c
            # as its high leg, and the service bus is a mixed-level bus.
            report = analyze(net)
            @test isempty(errors(report)) && isempty(warnings(report))
            vl = report.results[:voltage_levels]
            banks = vl["high_leg_banks"]
            @test sort([b["power_unit"] for b in banks]) == (c.closed ? ["power", "power2"] : ["power"])
            @test all(b -> b["status"] == "verified" && b["high_leg"] == ["c"] &&
                           b["lighting_unit"] == "lighting", banks)
            @test vl["mixed_phase_to_neutral_buses"] == ["svc"]
            # The voltages of the OpenDSS solution are within the bounds that
            # `augment_case` writes, and within the ratio tolerance of the nominals
            # they are fractions of (issue #960).
            recipe = AugmentationRecipe()
            bus = first(augment_case(net; recipe))["bus"]["svc"]
            neutral = [abs(ref[t]) for t in ("a", "b", "c")]
            pairs = [abs(ref[t] - ref[u]) for (t, u) in (("a", "b"), ("a", "c"), ("b", "c"))]
            for (family, volts, upper) in (("vpn", neutral, last(recipe.vpn_lv_pu)), ("vpp", pairs, last(recipe.vpp_lv_pu)))
                lo, hi = bus[family * "_min"], bus[family * "_max"]
                @test all(lo .< volts .< hi)
                @test all(isapprox.(volts, hi ./ upper; rtol=HIGH_LEG_RATIO_RTOL))
            end
            # The same deck through from_dss gives the same solution.
            path = tempname() * ".dss"
            write(path, _hl_deck(; c...) * "Solve\n")
            imported = redirect_stderr(devnull) do
                from_dss(path)
            end
            @test _hl_close(_hl_bmopf(imported), ref)
            rm(path; force=true)
        end
    end
    # Negative control: the tolerance resolves the second power unit. The open
    # bank's solution does not pass for the closed bank's reference.
    @test !_hl_close(_hl_bmopf(_hl_net(closed=false)), refs[(closed=true, delta=false)])
    # A reversed power-unit secondary does not close the delta: OpenDSS and
    # BMOPF then solve a different circuit, and analyze no longer verifies it.
    bad = _hl_net(closed=false)
    bad["transformer"]["single_phase"]["power"]["terminal_map_to"] = ["c", "b"]
    @test !_hl_close(_hl_bmopf(bad), refs[(closed=false, delta=false)])
    @test !any(b -> b["status"] == "verified",
               analyze(bad).results[:voltage_levels]["high_leg_banks"])
end
