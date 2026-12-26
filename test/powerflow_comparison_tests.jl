# Power-flow comparison tests: BMOPF component models vs OpenDSS reference.
#
# Strategy: for each 2-bus test case the feasibility OPF is run with no
# operational bounds.  When the elastic slack injections are ≈ 0, the solution
# satisfies all KCL/KVL constraints and is therefore a valid power flow.
# The resulting bus-terminal complex voltages are then compared directly with
# those returned by OpenDSS (via OpenDSSDirect.jl) on the same network.
#
# Node-name mapping:
#   OpenDSS "bus.1" / ".2" / ".3" / ".4"  →  BMOPF terminal "1"/"2"/"3"/"n"
#   OpenDSS "bus.0" (earth reference)       →  not a BMOPF terminal (skipped)
#
# Comparison tolerances (empirically grounded — agreement is already close to the
# achievable floor, so these are deliberately modest):
#   · ORACLE_PF_ATOL_V = 0.01 V and ORACLE_PF_RTOL = 2e-4, each with a margin of
#     3 over the largest observed error (3.3 mV below 300 V; 6.5e-5 relative).
#     See test/tolerances.jl for the measurement and #555 for the two fixture
#     mismatches whose removal made this possible (the source-bus neutral
#     reactor, and the hand-built transformers' missing no-load branch).
#   · The step-voltage regulator (single_phase_autotransformer) meets the same
#     tolerances; its primitive admittance is also compared with OpenDSS's at
#     several taps (#559).
#   · Every OpenDSS comparison in this file uses the defaults. The ones that
#     used to pass looser tolerances of their own were re-measured under #569,
#     with the results recorded next to the constants.
#   · Per-unit and SI solves give identical voltages, so variable scaling does
#     not limit the comparison.
#
# Parser note: BMOPF network dicts are constructed directly here (no external
# parser dependency).  When PowerIO.jl is available, replace the hand-crafted
# dicts with `from_dss(path)` calls and delete the inline dicts.
using LinearAlgebra: Diagonal, diag, norm


# The readers, the comparison and the network builders used below live in
# `opendss_oracle_helpers.jl`, which `runtests.jl` includes first.

@testset "the voltage comparison rejects an incomplete or wrong result" begin
    reference = Dict("src.1" => 240.0 + 0im, "lb.1" => 236.0 - 2im,
                     "lb.4" => 1.5 + 0.5im, "lb.0" => 0.0 + 0im)
    result = Dict(node => v for (node, v) in reference if node != "lb.0")
    @test !_oracle_rejects(() -> _cmp_volts(reference, result))
    # A result that lost a terminal is rejected, whichever terminal it is.
    for lost in ("lb.1", "lb.4")
        partial = filter(((node, _),) -> node != lost, result)
        @test _oracle_rejects(() -> _cmp_volts(reference, partial))
        # ... unless the call says the network does not model that node.
        @test !_oracle_rejects(() -> _cmp_volts(reference, partial; absent=[lost]))
    end
    # An exclusion for a node the result does contain is stale, and rejected.
    @test _oracle_rejects(() -> _cmp_volts(reference, result; absent=["lb.4"]))
    # A node outside the tolerance is rejected; one inside it is not.
    off = merge(result, Dict("lb.1" => result["lb.1"] + 1.0))
    near = merge(result, Dict("lb.1" => result["lb.1"] + ORACLE_PF_RTOL * abs(result["lb.1"]) / 2))
    @test _oracle_rejects(() -> _cmp_volts(reference, off))
    @test !_oracle_rejects(() -> _cmp_volts(reference, near))
    # Nothing to compare is rejected.
    @test _oracle_rejects(() -> _cmp_volts(Dict("lb.0" => 0.0 + 0im), result))
end

@testset "PF comparison — single-phase 2-wire line" begin
    path = joinpath(_PF_CMP_DIR, "pf_1ph_line.dss")
    V_ods          = _ods_volts(path)
    V_bm, slack_A  = _bmopf_volts(_net_1ph_line())

    @test slack_A < 1e-3

    _cmp_volts(V_ods, V_bm; label="1ph-line: ")
end

@testset "PF comparison — three-phase 4-wire unbalanced line" begin
    path = joinpath(_PF_CMP_DIR, "pf_3ph_line.dss")
    V_ods          = _ods_volts(path)
    V_bm, slack_A  = _bmopf_volts(_net_3ph_line())

    @test slack_A < 1e-3

    _cmp_volts(V_ods, V_bm; label="3ph-line: ")
end

# A single network solved across a load sweep: agreement must hold from light to
# heavy loading, and the most loaded phase must sag further at each step (5.0,
# 11.0 and 19.4 % below nominal at ×0.5, ×1.0, ×1.5). OpenDSS LoadMult and
# BMOPF p_nom/q_nom scaling are applied identically. The range stops at ×1.5 by
# choice: OpenDSS stops converging on this deck between ×1.6 and ×1.7, and where
# the loadability limit lies has not been established.
@testset "PF comparison — 3-phase line, load-scaling sweep" begin
    path     = joinpath(_PF_CMP_DIR, "pf_3ph_line.dss")
    base_net = _net_3ph_line()
    v_nom    = 415.0 / sqrt(3)
    prev_vmag = Inf
    for mult in (0.5, 1.0, 1.5)
        V_ods         = _ods_volts_loadmult(path, mult)
        V_bm, slack_A = _bmopf_volts(_scale_loads(base_net, mult))
        @test slack_A < 1e-3
        _cmp_volts(V_ods, V_bm; label="3ph-load×$(mult): ")
        # phase 3 carries the largest load (20 kW): its magnitude must drop
        # further below nominal at every heavier step.
        vmag = abs(V_bm["lb.3"])
        @test vmag < prev_vmag
        @test vmag < v_nom
        prev_vmag = vmag
    end
end

@testset "PF comparison — three-phase delta load on a 4-wire branch" begin
    path = joinpath(_PF_CMP_DIR, "pf_delta_load.dss")
    net            = _net_delta_load()
    V_ods          = _ods_volts(path)
    res            = solve_feasibility_opf(net; optimizer=Ipopt.Optimizer)
    V_bm, slack_A  = _bmopf_volts(net)

    @test slack_A < 1e-3

    # Node voltages must match OpenDSS (phase terminals + neutral).
    _cmp_volts(V_ods, V_bm; label="delta-load: ")

    # Physics: a pure delta load draws no zero-sequence current, so the line
    # neutral stays at earth potential despite the phase imbalance.
    @test abs(V_bm["lb.4"]) < 1.0

    # Per-arm power must match the requested constant-power setpoints. This is the
    # direct check that the result extractor reports DELTA power line-to-line
    # (arm voltage), not phase-to-ground.
    ld = res["load"]["dl"]
    @test ld["1"]["pd"] ≈ 15_000.0  atol=1.0
    @test ld["1"]["qd"] ≈  5_000.0  atol=1.0
    @test ld["2"]["pd"] ≈ 10_000.0  atol=1.0
    @test ld["2"]["qd"] ≈  3_000.0  atol=1.0
    @test ld["3"]["pd"] ≈ 20_000.0  atol=1.0
    @test ld["3"]["qd"] ≈  7_000.0  atol=1.0
end

# ── Four-wire grounding study (single-phase load) ──────────────────────────────
# Three load-bus neutral conditions, each compared against OpenDSS. Together they
# regression-guard the ground-injection current variable at perfectly grounded and
# source-pinned neutral terminals: without it the determined power flow (solve_pf)
# of the impedance/perfect cases is infeasible (the neutral return current has no
# earth path) and the feasibility OPF needs non-zero slack. The neutral-rise
# ladder free > impedance > perfect = 0 distinguishes the three cases.

@testset "PF comparison — 1φ load, FREE load-bus neutral" begin
    path = joinpath(_PF_CMP_DIR, "pf_1ph_freeneutral.dss")
    net           = _net_1ph_freeneutral()
    V_ods         = _ods_volts(path)
    V_bm, slack_A = _bmopf_volts(net)
    @test slack_A < 1e-3
    _cmp_volts(V_ods, V_bm; label="1ph-free: ")
    # Free neutral: full single-phase return through the line neutral → ~20 V rise.
    @test abs(V_bm["lb.4"]) > 15.0
    # solve_pf (determined) must also solve and agree with the feasibility voltages.
    V_pf = _bmopf_volts_pf(net)
    @test isapprox(V_pf["lb.4"], V_bm["lb.4"]; atol=0.5)
    @test isapprox(V_pf["lb.1"], V_bm["lb.1"]; atol=0.5)
end

@testset "PF comparison — 1φ load, IMPEDANCE-grounded neutral (Z=0.2Ω)" begin
    path = joinpath(_PF_CMP_DIR, "pf_1ph_impedanceneutral.dss")
    net           = _net_1ph_impedanceneutral()
    V_ods         = _ods_volts(path)
    V_bm, slack_A = _bmopf_volts(net)
    @test slack_A < 1e-3
    _cmp_volts(V_ods, V_bm; label="1ph-impedance: ")
    # Impedance ground: neutral rise between the free and perfect cases (~8 V).
    @test 4.0 < abs(V_bm["lb.4"]) < 15.0
    # Determined power flow: previously INFEASIBLE; the ground-injection fix makes
    # it solve and match the feasibility solution.
    V_pf = _bmopf_volts_pf(net)
    @test isapprox(V_pf["lb.4"], V_bm["lb.4"]; atol=0.5)
    @test isapprox(V_pf["lb.1"], V_bm["lb.1"]; atol=0.5)
end

@testset "PF comparison — 1φ load, PERFECTLY grounded neutral" begin
    path = joinpath(_PF_CMP_DIR, "pf_1ph_perfectneutral.dss")
    net           = _net_1ph_perfectneutral()
    V_ods         = _ods_volts(path)
    V_bm, slack_A = _bmopf_volts(net)
    @test slack_A < 1e-3
    _cmp_volts(V_ods, V_bm; label="1ph-perfect: ")
    # Perfect ground pins the load-bus neutral to 0 V exactly.
    @test abs(V_bm["lb.4"]) < 1e-6
    # Determined power flow: previously INFEASIBLE; now solves and agrees.
    V_pf = _bmopf_volts_pf(net)
    @test abs(V_pf["lb.4"]) < 1e-6
    @test isapprox(V_pf["lb.1"], V_bm["lb.1"]; atol=0.5)
end

@testset "PF comparison — single-phase ZIP load (mixed Z/I/P, P and Q)" begin
    path = joinpath(_PF_CMP_DIR, "pf_zip_1ph.dss")
    net           = _net_zip_1ph()
    V_ods         = _ods_volts(path)
    res           = solve_feasibility_opf(net; optimizer=Ipopt.Optimizer)
    V_bm, slack_A = _bmopf_volts(net)

    @test slack_A < 1e-3
    _cmp_volts(V_ods, V_bm; label="zip-1ph: ")

    # Lock the ZIP evaluation (incl. the reactive beta path) against the solved V.
    v   = abs(V_bm["lb.1"]) / 240.0
    pd  = res["load"]["ld1"]["1"]["pd"]
    qd  = res["load"]["ld1"]["1"]["qd"]
    @test pd ≈ 15_000.0 * (0.5v^2 + 0.2v + 0.3)   rtol=1e-4
    @test qd ≈  5_000.0 * (0.4v^2 + 0.3v + 0.3)   rtol=1e-4
    @test !isapprox(qd, 5_000.0; rtol=1e-3)   # Q genuinely voltage-dependent
end

@testset "PF comparison — single-phase exponential load (gamma_p≠gamma_q)" begin
    path          = joinpath(_PF_CMP_DIR, "pf_exp_1ph.dss")
    net           = _net_exp_1ph()
    V_ods         = _ods_volts(path)
    res           = solve_feasibility_opf(net; optimizer=Ipopt.Optimizer)
    V_bm, slack_A = _bmopf_volts(net)

    @test slack_A < 1e-3
    _cmp_volts(V_ods, V_bm; label="exp-1ph: ")

    v  = abs(V_bm["lb.1"]) / 240.0
    pd = res["load"]["ld1"]["1"]["pd"]
    qd = res["load"]["ld1"]["1"]["qd"]
    @test pd ≈ 15_000.0 * v^1.4   rtol=1e-4
    @test qd ≈  5_000.0 * v^2.0   rtol=1e-4
    @test !isapprox(qd, 5_000.0; rtol=1e-3)
end

@testset "PF comparison — three-phase unbalanced ZIP loads (4-wire)" begin
    path          = joinpath(_PF_CMP_DIR, "pf_zip_3ph.dss")
    net           = _net_zip_3ph()
    V_ods         = _ods_volts(path)
    res           = solve_feasibility_opf(net; optimizer=Ipopt.Optimizer)
    V_bm, slack_A = _bmopf_volts(net)

    @test slack_A < 1e-3
    _cmp_volts(V_ods, V_bm; label="zip-3ph: ")

    # Per-phase ZIP evaluation (phase-to-neutral controlling voltage).
    for (lid, t, p0, q0) in (("ld1","1",15_000.0,5_000.0),
                             ("ld2","2",10_000.0,3_000.0),
                             ("ld3","3",20_000.0,7_000.0))
        vpn = abs(V_bm["lb.$t"] - V_bm["lb.4"]) / 240.0
        @test res["load"][lid][t]["pd"] ≈ p0*(0.45vpn^2 + 0.25vpn + 0.30)  rtol=1e-3
        @test res["load"][lid][t]["qd"] ≈ q0*(0.40vpn^2 + 0.30vpn + 0.30)  rtol=1e-3
    end
end

@testset "PF comparison — three-phase delta ZIP load (4-wire)" begin
    path          = joinpath(_PF_CMP_DIR, "pf_zip_delta.dss")
    net           = _net_zip_delta()
    V_ods         = _ods_volts(path)
    res           = solve_feasibility_opf(net; optimizer=Ipopt.Optimizer)
    V_bm, slack_A = _bmopf_volts(net)

    @test slack_A < 1e-3
    _cmp_volts(V_ods, V_bm; label="zip-delta: ")
    @test abs(V_bm["lb.4"]) < 1.0   # pure delta → no neutral current

    # Per-arm ZIP evaluation with line-to-line controlling voltage (arms 1-2/2-3/3-1).
    arms = (("1", "1", "2", 15_000.0, 5_000.0),
            ("2", "2", "3", 10_000.0, 3_000.0),
            ("3", "3", "1", 20_000.0, 7_000.0))
    for (key, a, b, p0, q0) in arms
        vll = abs(V_bm["lb.$a"] - V_bm["lb.$b"]) / 415.0
        @test res["load"]["dl"][key]["pd"] ≈ p0*(0.45vll^2 + 0.25vll + 0.30)  rtol=1e-3
        @test res["load"]["dl"][key]["qd"] ≈ q0*(0.40vll^2 + 0.30vll + 0.30)  rtol=1e-3
    end
end

# Regression for the per-unit scaling of voltage-dependent loads: the ZIP and
# exponential models reference v_nom, which must move to per-unit with the bus
# voltage base.  Before the fix the SI solve was LOCALLY_SOLVED but the per-unit
# solve went LOCALLY_INFEASIBLE (per-unit V≈1 compared against an SI v_nom≈240).
# Constant-power loads ignore v_nom, so only these cases exercised the bug.
@testset "per-unit ZIP/exponential loads agree with SI (regression)" begin
    for (label, net) in (("zip-1ph",   _net_zip_1ph()),
                         ("zip-3ph",   _net_zip_3ph()),
                         ("zip-delta", _net_zip_delta()),
                         ("exp-1ph",   _net_exp_1ph()))
        r_si = solve_pf(net; optimizer=Ipopt.Optimizer)
        r_pu = solve_pf(net; optimizer=Ipopt.Optimizer, per_unit=true)
        @test r_pu["termination_status"] == r_si["termination_status"]
        for (bid, td) in r_si["bus"], (t, tv) in td
            v_si = tv["vr"] + im * tv["vi"]
            pv   = r_pu["bus"][bid][t]
            v_pu = pv["vr"] + im * pv["vi"]
            isapprox(v_si, v_pu; atol=1e-4, rtol=1e-6) ||
                @warn "$label per-unit≠SI at $bid.$t: $v_pu vs $v_si"
            @test isapprox(v_si, v_pu; atol=1e-4, rtol=1e-6)
        end
    end
end

@testset "PF comparison — PVSystem IBR, FOUR_LEG (pinned & PF profile)" begin
    path = joinpath(_PF_CMP_DIR, "pf_pv_4leg.dss")
    V_ods, pw = _ods_pv(path)
    # Injected per-phase P/Q (balanced); element power is into the element, so negate.
    P = -real(pw[1]) * 1e3
    Q = -imag(pw[1]) * 1e3
    @test P ≈ 10_000.0 atol=50.0    # Pmpp 30 kW / 3 phases — clean operating point
    @test Q > 0                     # pf=0.95 in OpenDSS injects vars

    # Pinned P/Q and the equivalent PF profile, in both coordinate systems.
    # OpenDSS pf=+0.95 injects vars, so the BMOPF profile is pf=-0.95.
    for pu in (false, true), pf in (nothing, -0.95)
        net = _net_pv_4leg(P, pf === nothing ? Q : nothing, pf)
        # The regression also exercises serialized input and result records.
        restored = JSON3.read(JSON3.write(net), Dict{String,Any})
        volts, raw = _bmopf_volts_opf(restored; per_unit=pu)
        result = JSON3.read(JSON3.write(raw), Dict{String,Any})
        @test result["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
        _cmp_volts(V_ods, volts; label="pv-4leg pf=$pf pu=$pu: ")
        for phase in ("1", "2", "3")
            @test result["ibr"]["pv"][phase]["pg"] ≈ P atol=1.0
            @test result["ibr"]["pv"][phase]["qg"] ≈ Q atol=1.0
        end
    end
end

# The pinned/PF-profile cases above once landed intermittently (Julia 1.10 CI)
# on a root with phase 2 near 0.48 pu: pinned P/Q was a zero-width inequality
# pair, which made the per-unit interior-point path ill-conditioned. Small start
# perturbations stand in for platform rounding; every solve must still reach the
# OpenDSS operating point.
@testset "PF comparison — PVSystem IBR, FOUR_LEG robust to start perturbations" begin
    V_ods, pw = _ods_pv(joinpath(_PF_CMP_DIR, "pf_pv_4leg.dss"))
    P = -real(pw[1]) * 1e3
    Q = -imag(pw[1]) * 1e3
    for pu in (false, true), pf in (nothing, -0.95), trial in 1:25
        net = _net_pv_4leg(P, pf === nothing ? Q : nothing, pf)
        ctx = build_opf_model(net; per_unit=pu,
            optimizer=JuMP.optimizer_with_attributes(Ipopt.Optimizer, "print_level" => 0))
        for (j, v) in enumerate(JuMP.all_variables(ctx.model))
            s = JuMP.start_value(v)
            s === nothing || JuMP.set_start_value(v, s * (1 + 1e-9 * sin(trial * j)))
        end
        optimize_opf!(ctx)
        result = extract_result(ctx)
        @test result["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
        volts = Dict{String,ComplexF64}(
            bid * "." * (t == "n" ? "4" : t) => tv["vr"] + im * tv["vi"]
            for (bid, td) in result["bus"] for (t, tv) in td)
        _cmp_volts(V_ods, volts; label="pv-4leg perturbed pf=$pf pu=$pu trial=$trial: ")
    end
end

@testset "PF comparison — PVSystem IBR, SINGLE_PHASE (pinned & PF profile)" begin
    path = joinpath(_PF_CMP_DIR, "pf_pv_1ph.dss")
    V_ods, pw = _ods_pv(path)
    P = -real(pw[1]) * 1e3
    Q = -imag(pw[1]) * 1e3
    @test P ≈ 8_000.0 atol=50.0
    @test Q > 0

    Vp, rp = _bmopf_volts_opf(_net_pv_1ph(P, Q, nothing))
    @test rp["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
    _cmp_volts(V_ods, Vp; label="pv-1ph-pin: ")
    @test rp["ibr"]["pv"]["1"]["pg"] ≈ P  atol=1.0
    @test rp["ibr"]["pv"]["1"]["qg"] ≈ Q  atol=1.0

    Vf, rf = _bmopf_volts_opf(_net_pv_1ph(P, nothing, -0.95))
    @test rf["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
    _cmp_volts(V_ods, Vf; label="pv-1ph-pf: ")
    @test rf["ibr"]["pv"]["1"]["qg"] ≈ Q  atol=1.0
end

# ── Smart-IBR droop: BMOPF smooth-ReLU vs OpenDSS InvControl ───────────────
# For each scenario: OpenDSS solves its InvControl to a fixed point; BMOPF
# solve_opf with the matching droop must reproduce the node voltages and the
# injected P/Q, and the operating point must sit in the intended regime.
# A small smoothing ε keeps the BMOPF kinks close to OpenDSS's exact piecewise
# curve; scenarios target regime interiors so the softplus rounding is negligible.

# Shared assertions: node voltages match, and BMOPF reproduces OpenDSS P/Q.
function _check_pv_droop(params, label; atolV=ORACLE_PF_ATOL_V, atolPQ=60.0)
    V_ods, P, Q = _ods_pv_droop(; params...)
    Vbm, res = _bmopf_volts_opf(_net_pv_1ph_droop(; params...))
    @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
    _cmp_volts(V_ods, Vbm; label=label, atol=atolV)
    @test res["ibr"]["pv"]["1"]["pg"] ≈ P   atol=atolPQ
    @test res["ibr"]["pv"]["1"]["qg"] ≈ Q   atol=atolPQ
    return res, P, Q
end

@testset "PV droop vs OpenDSS — Volt-var only" begin
    # Deadband (220–240 V): Q ≈ 0.
    res, _, Q = _check_pv_droop((vsrc=235.0, kVA=20.0, Pmpp=5.0, load_kw=3.0,
                                 load_kvar=1.0, mode=:vv), "vv-deadband: ")
    @test abs(Q) < 50.0
    @test abs(res["ibr"]["pv"]["1"]["qg"]) < 50.0

    # Slope (240–258 V): partial absorption, strictly inside (0, Q_sat).
    res, _, Q = _check_pv_droop((vsrc=252.0, kVA=20.0, Pmpp=5.0, load_kw=3.0,
                                 load_kvar=1.0, mode=:vv), "vv-slope: ")
    @test -12_000.0 < Q < -2_000.0   # on the ramp, not saturated

    # Saturation (> 258 V): Q clamped at -0.60·s_max = -12 kvar.
    res, _, Q = _check_pv_droop((vsrc=275.0, kVA=20.0, Pmpp=5.0, load_kw=3.0,
                                 load_kvar=1.0, mode=:vv), "vv-saturation: ")
    @test Q ≈ -12_000.0   atol=150.0
end

@testset "PV droop vs OpenDSS — VARMAX with unequal kvar limits" begin
    # RefReactivePower=VARMAX scales the injecting side of the curve (0.44) by
    # kvarMax and the absorbing side (−0.60) by kvarMaxAbs. q_ref = "VAR_MAX"
    # scales both by s_max, so the curve is carried over by the two ratios
    # (docs/src/spec/ibr/control_profile.md, "Base of VAR_MAX").
    kVA, kvar_max, kvar_max_abs = 10.0, 4.4, 6.0
    # InvControl stops within VarChangeTolerance = 0.0005 of its base; 5 var is
    # that fraction of the 10 kVA rating.
    atol_var = 0.0005 * kVA * 1e3
    for (vsrc, Q_expected, Q_unscaled) in ((200.0, 0.44 * kvar_max * 1e3, 0.44 * kVA * 1e3),
                                           (275.0, -0.60 * kvar_max_abs * 1e3, -0.60 * kVA * 1e3))
        params = (; vsrc, kVA, Pmpp=5.0, load_kw=3.0, load_kvar=1.0, mode=:vv)
        V_ods, P_ods, Q_ods = _ods_pv_droop(; params..., kvar_max, kvar_max_abs)
        @test Q_ods ≈ Q_expected atol=atol_var
        net = _net_pv_1ph_droop(; params...)
        volt_var = net["control_profile"]["cp"]["volt_var"]
        absorb, inject = volt_var["q_limits"]
        _, res = _bmopf_volts_opf(net)
        @test res["ibr"]["pv"]["1"]["qg"] ≈ Q_unscaled atol=atol_var
        volt_var["q_limits"] = [absorb * kvar_max_abs / kVA, inject * kvar_max / kVA]
        V_bm, res = _bmopf_volts_opf(net)
        @test res["termination_status"] in SOLVED_STATUSES
        @test res["ibr"]["pv"]["1"]["qg"] ≈ Q_ods atol=atol_var
        @test res["ibr"]["pv"]["1"]["pg"] ≈ P_ods atol=atol_var
        _cmp_volts(V_ods, V_bm; label="varmax-base: ", atol=ORACLE_PF_ATOL_V)
    end
end

@testset "PV droop vs OpenDSS — Volt-watt only" begin
    # Below threshold (converged V < 253 V): uncurtailed, P ≈ Pmpp.
    res, P, _ = _check_pv_droop((vsrc=242.0, kVA=14.0, Pmpp=10.0, load_kw=3.0,
                                 load_kvar=1.0, mode=:vw), "vw-uncurtailed: ")
    @test P ≈ 10_000.0   atol=100.0

    # Slope (253–260 V): partial curtailment, strictly inside (P_floor, Pmpp).
    res, P, _ = _check_pv_droop((vsrc=258.0, kVA=14.0, Pmpp=10.0, load_kw=3.0,
                                 load_kvar=1.0, mode=:vw), "vw-slope: ")
    @test 2_000.0 < P < 10_000.0

    # Saturation (> 260 V): P clamped at 0.20·Pmpp = 2 kW.
    res, P, _ = _check_pv_droop((vsrc=272.0, kVA=14.0, Pmpp=10.0, load_kw=3.0,
                                 load_kvar=1.0, mode=:vw), "vw-saturation: ")
    @test P ≈ 2_000.0   atol=150.0
end

@testset "PV droop vs OpenDSS — S_MAX volt-watt respects available power" begin
    # Regression for the available-power bug: with volt-watt p_ref=S_MAX the
    # curtailment cap is a fraction of *rated* (kVA), NOT of available solar, so it
    # must NOT be the only P upper bound — the p_max (Pmpp) box has to still bind.
    # Operate BELOW the volt-watt threshold (uncurtailed) with rated ≫ available:
    # a correct model dispatches P ≈ Pmpp; the buggy one ran up to ≈ s_max.
    # OpenDSS PVSystem can never exceed Pmpp·irradiance, so it is the truth source.
    params = (vsrc=242.0, kVA=20.0, Pmpp=5.0, load_kw=3.0, load_kvar=1.0, mode=:vw)
    V_ods, P_ods, _ = _ods_pv_droop(; params...)
    Vbm, res = _bmopf_volts_opf(_net_pv_1ph_droop(; params..., p_ref="S_MAX"))
    @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")

    P_bm = res["ibr"]["pv"]["1"]["pg"]
    @test P_ods ≈ 5_000.0   atol=100.0            # OpenDSS: available-limited
    @test P_bm  ≈ 5_000.0   atol=100.0            # BMOPF must match (was ≈ s_max)
    @test P_bm  ≤ 5_000.0 * (1 + 1e-3)            # never exceeds available power
    @test P_bm  < 0.9 * 20_000.0                  # and is nowhere near rated kVA
    _cmp_volts(V_ods, Vbm; label="vw-Smax-available: ")
end

@testset "PV droop vs OpenDSS — combined VV+VW (var priority)" begin
    # Both active, kVA circle slack: VV and VW satisfied independently.
    res, P, Q = _check_pv_droop((vsrc=255.0, kVA=14.0, Pmpp=10.0, load_kw=3.0,
                                 load_kvar=1.0, mode=:vvvw), "vvvw-slack: ")
    @test sqrt(P^2 + Q^2) < 14_000.0 - 100.0   # circle not binding
    @test Q < -2_000.0 && P < 10_000.0          # both curves engaged

    # kVA circle binds: var priority holds Q on the curve and curtails P below
    # the volt-watt cap (P² + Q² = s_max²).
    res, P, Q = _check_pv_droop((vsrc=250.0, kVA=6.0, Pmpp=10.0, load_kw=3.0,
                                 load_kvar=1.0, mode=:vvvw), "vvvw-varpriority: ")
    @test sqrt(P^2 + Q^2) ≈ 6_000.0   atol=80.0   # on the apparent-power circle
    @test Q < -1_000.0                            # vars held (priority)
    @test P < 5_900.0                             # watts curtailed below kVA
end

# Per-phase comparison for the 3φ FOUR_LEG droop: every phase's node voltage and
# injected P/Q must match the corresponding single-phase OpenDSS InvControl.
function _check_pv_3ph_droop(params, label; atolPQ=60.0)
    Vods, Pods, Qods = _ods_pv_3ph_droop(; params...)
    res = solve_opf(_net_pv_3ph_droop(; params...))
    @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
    @test abs(Vods["lb.4"]) < 0.1          # grounded neutral ≈ 0
    b = res["bus"]["lb"]
    @test sqrt(b["n"]["vr"]^2 + b["n"]["vi"]^2) < 1e-6
    Pbm = Float64[]; Qbm = Float64[]
    for k in 1:3
        iv = res["ibr"]["pv"]["$k"]
        push!(Pbm, iv["pg"]); push!(Qbm, iv["qg"])
        # phase-to-neutral node voltage matches OpenDSS phase-to-ground
        Vbm_k = abs((b["$k"]["vr"] - b["n"]["vr"]) + im * (b["$k"]["vi"] - b["n"]["vi"]))
        Vods_k = abs(Vods["lb.$k"] - Vods["lb.4"])
        isapprox(Vbm_k, Vods_k; atol=ORACLE_PF_ATOL_V, rtol=ORACLE_PF_RTOL) ||
            @warn "$(label)phase $k: V BMOPF=$(round(Vbm_k,digits=4)) ODS=$(round(Vods_k,digits=4))"
        @test isapprox(Vbm_k, Vods_k; atol=ORACLE_PF_ATOL_V, rtol=ORACLE_PF_RTOL)
        @test iv["pg"] ≈ Pods[k]   atol=atolPQ
        @test iv["qg"] ≈ Qods[k]   atol=atolPQ
    end
    return Pbm, Qbm
end

@testset "PV 3φ FOUR_LEG droop vs OpenDSS — Volt-var under unbalance" begin
    # Unbalanced loads (0 / 5 / 14 kW) spread the phase voltages so each lands at a
    # different point on the curve: phase 1 saturates, phases 2 and 3 sit on the
    # slope. Matches OpenDSS's three per-phase single-phase InvControls.
    Pbm, Qbm = _check_pv_3ph_droop((vsrc=255.0, kVA=10.0, Pmpp=7.0,
                                    loads=[0.0, 5.0, 14.0], mode=:vv), "3ph-vv: ")
    @test Qbm[1] ≈ -6_000.0   atol=120.0       # phase 1 saturated at -0.6·s_max
    @test Qbm[1] < Qbm[2] < Qbm[3] < 0.0       # monotone: higher V → more absorption
    # volt-var only → P uncurtailed at Pmpp (p_max binds; allow per-unit slack).
    @test all(p -> isapprox(p, 7_000.0; atol=1.0), Pbm)
end

@testset "PV 3φ FOUR_LEG droop vs OpenDSS — combined VV+VW under unbalance" begin
    # Both laws active per phase: the high-voltage phase curtails P (volt-watt) and
    # absorbs vars (volt-var) simultaneously; the low-voltage phase does neither.
    Pbm, Qbm = _check_pv_3ph_droop((vsrc=255.0, kVA=12.0, Pmpp=9.0,
                                    loads=[0.0, 5.0, 14.0], mode=:vvvw), "3ph-vvvw: ")
    @test Qbm[1] < Qbm[3] < 0.0                # phase 1 absorbs more (higher V)
    @test Pbm[1] < Pbm[3]                       # phase 1 curtailed more than phase 3
end

@testset "PV 3φ FOUR_LEG droop vs OpenDSS — AVERAGE reference (Volt-var)" begin
    # Same unbalanced loads as the per-phase case, but voltage_aggregation=AVERAGE: every
    # phase responds to the mean magnitude, so BMOPF injects balanced vars and
    # matches a single 3φ OpenDSS PVSystem with an averaging InvControl.
    Pbm, Qbm = _check_pv_3ph_avg_droop((vsrc=255.0, kVA=10.0, Pmpp=7.0,
                                        loads=[0.0, 5.0, 14.0], mode=:vv), "3ph-avg-vv: ")
    # volt-var only → P uncurtailed at Pmpp (p_max binds; allow per-unit slack).
    @test all(p -> isapprox(p, 7_000.0; atol=1.0), Pbm)
    @test all(q -> q < 0.0, Qbm)               # mean voltage is high → all absorb
end

@testset "PV 3φ FOUR_LEG droop vs OpenDSS — AVERAGE reference (combined VV+VW)" begin
    Pbm, Qbm = _check_pv_3ph_avg_droop((vsrc=255.0, kVA=12.0, Pmpp=9.0,
                                        loads=[0.0, 5.0, 14.0], mode=:vvvw), "3ph-avg-vvvw: ")
    @test all(q -> q < 0.0, Qbm)               # absorbing on the mean
    @test all(p -> p < 9_000.0, Pbm)           # curtailed below Pmpp on the mean
end

@testset "feasibility OPF honors IBRs (regression)" begin
    # Before the fix, solve_feasibility_opf never called _add_ibr_constraints!,
    # so the IBR was ignored and its ~30 kW was absorbed by the elastic KCL
    # slack. With the fix the IBR balances KCL and the slack is ~0.
    path = joinpath(_PF_CMP_DIR, "pf_pv_4leg.dss")
    V_ods, pw = _ods_pv(path)
    P = -real(pw[1]) * 1e3
    Q = -imag(pw[1]) * 1e3

    res = solve_feasibility_opf(_net_pv_4leg(P, Q, nothing); optimizer=Ipopt.Optimizer)
    @test res["total_slack_magnitude_A"] < 1e-3       # IBR (not slack) closes KCL
    @test res["ibr"]["pv"]["1"]["pg"] ≈ P  atol=1.0
    @test res["ibr"]["pv"]["1"]["qg"] ≈ Q  atol=1.0

    V_bm = Dict{String,ComplexF64}()
    for (bid, td) in res["bus"], (t, tv) in td
        V_bm[bid * "." * (t == "n" ? "4" : t)] = tv["vr"] + im * tv["vi"]
    end
    _cmp_volts(V_ods, V_bm; label="pv-4leg-feas: ")
end

@testset "PF comparison — single-phase transformer (single_phase YY)" begin
    path = joinpath(_PF_CMP_DIR, "pf_1ph_xfmr.dss")
    net            = _net_1ph_xfmr()
    V_ods          = _ods_volts(path)
    V_bm, slack_A  = _bmopf_volts(net)

    @test slack_A < 1e-3
    @test haskey(get(net, "transformer", Dict()), "single_phase")

    _cmp_volts(V_ods, V_bm; label="1ph-xfmr: ")
end

# Yd/Dy transformer PF comparison vs OpenDSS. The delta-winding leakage is
# referred to the wye side with the delta-COIL (line-to-line) base, matching
# OpenDSS Transformer.pas: Y_term[i,j] = Y_1volt[i,j]/(VBase_i·VBase_j), with
# VBase_delta = kVLL (not kVLL/√3). In _add_yd_transformer! this is the n_ph
# factor (Zd_scale) on the delta-arm series drop — without it the delta arm
# under-refers by 1:n_ph, giving the historical 3/4 effective-Z deficit.
@testset "PF comparison — wye-delta transformer (wye_delta Yd)" begin
    path = joinpath(_PF_CMP_DIR, "pf_yd_xfmr.dss")
    net   = _strip_xfmr_ratings!(_net_yd_xfmr())   # limit-free PF comparison vs OpenDSS
    V_ods = _ods_volts(path)

    res     = solve_feasibility_opf(net; optimizer=Ipopt.Optimizer)
    V_bm    = Dict(bid * "." * (t == "n" ? "4" : t) => tv["vr"] + im*tv["vi"]
                   for (bid, td) in res["bus"] for (t, tv) in td)
    slack_A = res["total_slack_magnitude_A"]

    @test slack_A < 1e-3
    @test haskey(get(net, "transformer", Dict()), "wye_delta")
    # The ungrounded delta has no defined voltage to earth (a corner solves at
    # 0 V), so an optional study floor (#562) bounds its phase-to-phase
    # magnitudes, and a 0.5 pu floor leaves this solution feasible (zero slack).
    res_fl = solve_feasibility_opf(net; optimizer=Ipopt.Optimizer, v_floor_pu=0.5)
    lv_floors = [e for e in res_fl["voltage_floor"]["floors"] if e["bus"] == "lv"]
    @test length(lv_floors) == 3
    @test all(e -> e["kind"] == "phase_to_phase", lv_floors)
    @test res_fl["total_slack_magnitude_A"] < 1e-3

    _cmp_volts(V_ods, V_bm; label="Yd-xfmr: ")

    P_ods = _ods_losses_W(path)
    P_bm  = _bmopf_losses_W(res, net)
    # Total losses, copper and core, match OpenDSS. The hand-built network
    # carries the no-load branch the deck declares (#555); the two agree to
    # about 2e-4, so 1e-3 leaves a margin of about 5.
    @test isapprox(P_bm, P_ods; rtol=1e-3)
end

@testset "PF comparison — delta-wye transformer (delta_wye Dy)" begin
    path = joinpath(_PF_CMP_DIR, "pf_dy_xfmr.dss")
    net   = _net_dy_xfmr()
    V_ods = _ods_volts(path)

    res     = solve_feasibility_opf(net; optimizer=Ipopt.Optimizer)
    V_bm    = Dict(bid * "." * (t == "n" ? "4" : t) => tv["vr"] + im*tv["vi"]
                   for (bid, td) in res["bus"] for (t, tv) in td)
    slack_A = res["total_slack_magnitude_A"]

    @test slack_A < 1e-3
    @test haskey(get(net, "transformer", Dict()), "delta_wye")

    _cmp_volts(V_ods, V_bm; label="Dy-xfmr: ")

    P_ods = _ods_losses_W(path)
    P_bm  = _bmopf_losses_W(res, net)
    # Total losses, copper and core, match OpenDSS; see the Yd testset above.
    @test isapprox(P_bm, P_ods; rtol=1e-3)
end

# Step voltage regulator (single_phase_autotransformer) vs OpenDSS. A fixed-tap
# regulator is a low-impedance two-winding transformer with the secondary turns
# scaled by Tap; the BMOPF autotransformer reproduces V_reg = a·V_src (Type B,
# n_eff = 1/a) plus the series drop. Defined neutral both sides → node voltages
# compare directly.
@testset "PF comparison — single-phase autotransformer (Type B regulator)" begin
    path  = joinpath(_PF_CMP_DIR, "pf_autotransformer.dss")
    net   = _net_autotransformer()
    V_ods = _ods_volts(path)
    V_bm, slack_A = _bmopf_volts(net)

    @test slack_A < 1e-3
    @test haskey(get(net, "transformer", Dict()), "single_phase_autotransformer")

    _cmp_volts(V_ods, V_bm; label="autotrafo: ")
end

# Primitive admittance of the step-voltage regulator against OpenDSS's
# `CktElement.YPrim()` at several taps, tap 1.0 included (#559). OpenDSS holds a
# winding's per-unit leakage constant on its tapped voltage base. The
# regulator's two-winding equivalent carries the tap on the regulated winding:
# tap a for Type B (n_eff = 1/a) and tap 1/a for Type A (n_eff = a). Either way
# the series impedance referred to the source side is Z_from + Z_to at every
# tap. Referring the to-winding impedance by n_eff² instead left the Type B
# primitive 3.4 % off at tap 1.05 and 6.4 % at 1.10 while agreeing at 1.0; this
# test fails on that error.
@testset "Yprim — single-phase autotransformer against OpenDSS across taps" begin
    YPRIM_RTOL = ORACLE_YPRIM_REGULATOR_RTOL  # basis in test/tolerances.jl
    deck = read(joinpath(_PF_CMP_DIR, "pf_autotransformer.dss"), String)
    @test occursin("tap=1.05", deck)
    order = [("src", "1"), ("src", "n"), ("reg", "1"), ("reg", "n")]
    for rt in ("B", "A"), tap in (0.95, 1.0, 1.05, 1.10)
        # The equivalent's winding-2 tap: a for Type B, 1/a for Type A.
        deck_tap = rt == "B" ? tap : 1 / tap
        mktempdir() do dir
            path = joinpath(dir, "pf_autotransformer.dss")
            write(path, replace(deck, "tap=1.05" => "tap=$deck_tap"))
            OpenDSSDirect.dss("Clear")
            OpenDSSDirect.dss("Redirect \"$(normpath(path))\"")
            OpenDSSDirect.Circuit.SetActiveElement("Transformer.reg")
            ce = OpenDSSDirect.CktElement
            # OpenDSS orders the nodes src.1, src.4, reg.1, reg.4.
            @test ce.NodeOrder() == [1, 4, 1, 4]
            @test lowercase.(first.(split.(ce.BusNames(), '.'))) == ["src", "reg"]
            Y_ods = reshape(ce.YPrim(), 4, 4)
            x = _net_autotransformer()["transformer"]["single_phase_autotransformer"]["reg"]
            x["tap_ratio"] = tap
            x["regulator_type"] = rt
            nodes, Y = BMOPFTools.transformer_yprim(x, "single_phase_autotransformer")
            perm = [findfirst(==(o), nodes) for o in order]
            @test !any(isnothing, perm)
            Y_bm = Y[perm, perm]
            err = maximum(abs.(Y_bm .- Y_ods)) / maximum(abs.(Y_ods))
            err <= YPRIM_RTOL || @warn "autotransformer Yprim, type $rt at tap $tap: relative error $err"
            @test err <= YPRIM_RTOL
            # Control: the alternative referral, to-winding impedance referred by
            # n_eff², built by hand on the same coil incidence. It coincides with
            # OpenDSS at tap 1.0 and is rejected at every other tap.
            n = rt == "B" ? 1 / tap : tap
            Z_alt = complex(x["r_series_from"] + n^2 * x["r_series_to"],
                            x["x_series_from"] + n^2 * get(x, "x_series_to", 0.0))
            c = ComplexF64[1, -1, -n, n]   # src.1, src.n, reg.1, reg.n
            Y_alt = (c * transpose(c)) / Z_alt
            err_alt = maximum(abs.(Y_alt .- Y_ods)) / maximum(abs.(Y_ods))
            if tap == 1.0
                @test err_alt <= YPRIM_RTOL
            else
                @test err_alt > 1e3 * YPRIM_RTOL
            end
        end
    end
end

# Excitation placement on a regulator. OpenDSS's two-winding equivalent puts the
# exciting branch on winding 2 (the regulated side), on that winding's tapped
# base. A native `g/b_no_load` sits on the from side instead; an explicit
# `no_load_shunt` with winding 2 reproduces the OpenDSS placement. The two
# differ by a factor a² in the core admittance, which the control detects.
@testset "Yprim — regulator excitation on winding 2 against OpenDSS" begin
    deck = read(joinpath(_PF_CMP_DIR, "pf_autotransformer.dss"), String)
    @test occursin("tap=1.05", deck)
    order = [("src", "1"), ("src", "n"), ("reg", "1"), ("reg", "n")]
    s_rated, v_nom = 500_000.0, 2400.0
    pct_nll, pct_imag = 0.2, 2.0
    for tap in (0.95, 1.10)
        mktempdir() do dir
            path = joinpath(dir, "pf_autotransformer.dss")
            write(path, replace(deck, "tap=1.05" => "tap=$tap") *
                "\nedit transformer.reg %noloadloss=$pct_nll %imag=$pct_imag\nsolve\n")
            OpenDSSDirect.dss("Clear")
            OpenDSSDirect.dss("Redirect \"$(normpath(path))\"")
            OpenDSSDirect.Circuit.SetActiveElement("Transformer.reg")
            Y_ods = reshape(OpenDSSDirect.CktElement.YPrim(), 4, 4)
            # Winding 2 carries tap a (Type B); its tapped base is v_nom·a.
            y_base = s_rated / (v_nom * tap)^2
            g, b = pct_nll / 100 * y_base, -pct_imag / 100 * y_base
            function primitive(record)
                net = _net_autotransformer()
                x = net["transformer"]["single_phase_autotransformer"]["reg"]
                x["tap_ratio"] = tap
                merge!(x, record)
                io = IOBuffer(); write_bmopf(net, io)
                parsed = parse_bmopf(String(take!(io)); from_string=true)
                px = parsed["transformer"]["single_phase_autotransformer"]["reg"]
                nodes, Y = BMOPFTools.transformer_yprim(px, "single_phase_autotransformer")
                for (id, sh) in parsed["shunt"]
                    startswith(id, "powerio_core_") || continue
                    for (i, ti) in enumerate(sh["terminal_map"]), (j, tj) in enumerate(sh["terminal_map"])
                        a = findfirst(==((sh["bus"], ti)), nodes)
                        c = findfirst(==((sh["bus"], tj)), nodes)
                        Y[a, c] += complex(sh["G_$(i)_$(j)"], sh["B_$(i)_$(j)"])
                    end
                end
                perm = [findfirst(==(o), nodes) for o in order]
                @test !any(isnothing, perm)
                Y[perm, perm]
            end
            scale = maximum(abs.(Y_ods))
            Y_w2 = primitive(Dict{String,Any}("no_load_shunt" =>
                Dict{String,Any}("winding" => 2, "g" => g, "b" => b)))
            @test maximum(abs.(Y_w2 .- Y_ods)) <= ORACLE_YPRIM_REGULATOR_RTOL * scale
            # Control: the same admittance as a from-side g/b_no_load.
            Y_fr = primitive(Dict{String,Any}("g_no_load" => g, "b_no_load" => b))
            @test maximum(abs.(Y_fr .- Y_ods)) > 10 * ORACLE_YPRIM_REGULATOR_RTOL * scale
        end
    end
end

# Primitive admittance of the open-delta regulator against OpenDSS (#559). The
# deck models the bank as two single-phase transformers, each tapped on its
# regulated winding; their YPrim matrices summed on the six phase nodes are the
# bank's primitive. The two taps are varied together, unequal pairs included.
@testset "Yprim — open-delta regulator against OpenDSS across taps" begin
    deck = read(joinpath(@__DIR__, "data", "opf_review_oracles",
                         "pf_open_delta_neutral.dss"), String)
    @test occursin("tap=1.05", deck) && occursin("tap=1.025", deck)
    order = [("src", "1"), ("src", "2"), ("src", "3"), ("reg", "1"), ("reg", "2"), ("reg", "3")]
    pos = Dict(o => k for (k, o) in enumerate(order))
    # Ohms from the deck's own kv=4.1569, %r=0.5 and xhl=1.0 on 500 kVA. The
    # power-flow fixture uses 2400·√3 V, which differs by 1.1e-5 in z_base.
    zb = 4156.9^2 / 500_000
    for (a1, a2) in ((0.95, 1.10), (1.0, 1.0), (1.05, 1.025), (1.10, 0.95))
        mktempdir() do dir
            path = joinpath(dir, "pf_open_delta_neutral.dss")
            write(path, replace(deck, "tap=1.05" => "tap=$a1", "tap=1.025" => "tap=$a2"))
            OpenDSSDirect.dss("Clear")
            OpenDSSDirect.dss("Redirect \"$(normpath(path))\"")
            Y_ods = zeros(ComplexF64, 6, 6)
            for name in ("reg1", "reg2")
                OpenDSSDirect.Circuit.SetActiveElement("Transformer.$name")
                ce = OpenDSSDirect.CktElement
                buses = lowercase.(first.(split.(ce.BusNames(), '.')))
                no = ce.NodeOrder(); nc = ce.NumConductors()
                ids = [(buses[cld(i, nc)], string(no[i])) for i in eachindex(no)]
                @test all(in(keys(pos)), ids)
                Y = reshape(ce.YPrim(), length(no), length(no))
                for i in eachindex(ids), j in eachindex(ids)
                    Y_ods[pos[ids[i]], pos[ids[j]]] += Y[i, j]
                end
            end
            x = first(values(_net_open_delta_reg()["transformer"]["open_delta_regulator"]))
            x["tap_ratio"] = [a1, a2]
            x["r_series_from"] = x["r_series_to"] = 0.005 * zb
            x["x_series_from"] = 0.01 * zb
            nodes, Y = BMOPFTools.transformer_yprim(x, "open_delta_regulator")
            perm = [findfirst(==(o), nodes) for o in order]
            @test !any(isnothing, perm)
            rest = setdiff(eachindex(nodes), perm)   # the neutrals carry no bank current
            @test isempty(rest) || iszero(Y[rest, :])
            err = maximum(abs.(Y[perm, perm] .- Y_ods)) / maximum(abs.(Y_ods))
            err <= ORACLE_YPRIM_REGULATOR_RTOL ||
                @warn "open-delta Yprim at taps ($a1, $a2): relative error $err"
            @test err <= ORACLE_YPRIM_REGULATOR_RTOL
            # Control: the n_eff² referral, built by hand on the ABBC cores.
            Y_alt = zeros(ComplexF64, 6, 6)
            for (a, (p, q)) in ((a1, (1, 2)), (a2, (2, 3)))
                n = 1 / a
                c = zeros(ComplexF64, 6)
                c[p] = 1; c[q] = -1; c[3 + p] = -n; c[3 + q] = n
                Y_alt .+= (c * transpose(c)) / complex(0.005 * zb * (1 + n^2), 0.01 * zb)
            end
            err_alt = maximum(abs.(Y_alt .- Y_ods)) / maximum(abs.(Y_ods))
            if a1 == a2 == 1.0
                @test err_alt <= ORACLE_YPRIM_REGULATOR_RTOL
            else
                @test err_alt > 1e3 * ORACLE_YPRIM_REGULATOR_RTOL
            end
        end
    end
end

# Open-delta regulator (open_delta_regulator). OpenDSS does not converge on the
# `pf_open_delta_reg.dss` deck (it stops at its iteration limit), so there is no
# OpenDSS reference here; the regulated line-to-line magnitudes are checked
# against the taps instead. The open-delta cases in test/data/opf_review_oracles do converge
# and are compared with OpenDSS in opf_review_opendss_tests.jl.
# How far each transformer deck's voltage magnitude falls from no load to
# load, against OpenDSS (#555). A node voltage comparison holds this change
# only as well as its relative tolerance allows on the full node voltage; this
# compares the change itself, the no-load minus the loaded magnitude, with both
# operating points solved by both tools. It is a difference of magnitudes, not
# the complex voltage across the series impedance.
@testset "PF comparison — transformer magnitude change from no load to load against OpenDSS" begin
    DROP_RTOL = 0.01                  # of the OpenDSS change; observed agreement is far closer
    DROP_MIN_V = 1.0                  # V: the deck must load the unit enough to test the change
    cases = (
        ("pf_1ph_xfmr", _net_1ph_xfmr, ["lv.1"], DROP_RTOL),
        ("pf_dy_xfmr", _net_dy_xfmr, ["lv.1", "lv.2", "lv.3"], DROP_RTOL),
        # lv.1 of the Yd deck is earthed, so lv.2 and lv.3 carry line voltages.
        ("pf_yd_xfmr", _net_yd_xfmr, ["lv.2", "lv.3"], DROP_RTOL),
        # Agrees to 1.0e-4 of the change at every tap from 0.95 to 1.10 (#559).
        ("pf_autotransformer", _net_autotransformer, ["reg.1"], DROP_RTOL),
    )
    for (deck, build, nodes, rel) in cases
        path = joinpath(_PF_CMP_DIR, deck * ".dss")
        ods_noload = _ods_volts_loadmult(path, 0.0)
        ods_loaded = _ods_volts_loadmult(path, 1.0)
        bm_noload, slack0 = _bmopf_volts(_scale_loads(build(), 0.0))
        bm_loaded, slack1 = _bmopf_volts(build())
        @test slack0 < 1e-3 && slack1 < 1e-3   # A
        for node in nodes
            drop_ods = abs(ods_noload[node]) - abs(ods_loaded[node])
            drop_bm = abs(bm_noload[node]) - abs(bm_loaded[node])
            @test drop_ods > DROP_MIN_V
            ok = abs(drop_bm - drop_ods) <= rel * drop_ods
            ok || @warn "$deck $node: no-load-to-load change $(round(drop_bm; digits=4)) V against OpenDSS $(round(drop_ods; digits=4)) V"
            @test ok
        end
    end
end

@testset "PF comparison — open-delta regulator (ABBC)" begin
    net   = _net_open_delta_reg()
    res     = solve_feasibility_opf(net; optimizer=Ipopt.Optimizer)
    slack_A = res["total_slack_magnitude_A"]
    @test slack_A < 1e-3
    @test haskey(get(net, "transformer", Dict()), "open_delta_regulator")

    rv = res["bus"]["reg"]
    Vll_bm(p, q) = abs((rv[p]["vr"] - rv[q]["vr"]) + im*(rv[p]["vi"] - rv[q]["vi"]))

    # reg1 across A-B (tap 1.05), reg2 across B-C (tap 1.025); source LL ≈ 4156.9 V.
    @test Vll_bm("1", "2") / (2400*sqrt(3)) ≈ 1.05   rtol=5e-3
    @test Vll_bm("2", "3") / (2400*sqrt(3)) ≈ 1.025  rtol=5e-3
end

# Galvanic straight-through (common-neutral model, Yan et al. 2018 Eq. 14/15).
# The open-delta SVR is two single-phase autotransformers sharing the middle
# phase (B in the ABBC arrangement), which is a copper wire straight through the
# bank — NOT galvanically isolated. The physically-correct "common neutral" model
# requires V_shared,from = V_shared,to, while the two regulated phases are boosted
# by their taps. (The line-to-line voltages alone cannot detect this — they are
# identical for the unspecified-neutral, neutral-shift, and common-neutral models;
# this test exercises the per-phase reference that the galvanic tie pins.)
@testset "open-delta regulator — galvanic straight-through (common neutral)" begin
    net = _net_open_delta_reg()
    res = solve_feasibility_opf(net; optimizer=Ipopt.Optimizer)
    @test res["total_slack_magnitude_A"] < 1e-3

    sv = res["bus"]["src"]; rv = res["bus"]["reg"]
    vm(d, t) = sqrt(d[t]["vr"]^2 + d[t]["vi"]^2)
    # ABBC → shared phase is "2" (in both regulator pairs (1,2) and (2,3)).
    # Common-neutral: the shared phase passes straight through unchanged.
    @test rv["2"]["vr"] ≈ sv["2"]["vr"]   atol=1e-3
    @test rv["2"]["vi"] ≈ sv["2"]["vi"]   atol=1e-3
    @test vm(rv, "2") ≈ vm(sv, "2")       rtol=1e-4
    # The two regulated phases are boosted above the (preserved) shared phase —
    # the hallmark of the common-neutral model (paper Fig. 6, Table III), not the
    # balanced result of the neutral-shift model.
    @test vm(rv, "1") > vm(rv, "2") + 1.0
    @test vm(rv, "3") > vm(rv, "2") + 1.0
end

# ── solve_pf cross-checks vs OpenDSS ────────────────────────────────────────────
# The determined power flow (solve_pf) must reproduce the same node voltages as
# OpenDSS on the same networks the feasibility OPF validates above. solve_pf
# enforces KCL exactly (no elastic slack) and imposes no bounds, so for these
# generator-free fixtures it is the canonical power flow. Each case mirrors its
# feasibility-OPF counterpart, swapping _bmopf_volts → _bmopf_volts_pf.

@testset "PF (solve_pf) comparison — single-phase 2-wire line" begin
    path  = joinpath(_PF_CMP_DIR, "pf_1ph_line.dss")
    V_ods = _ods_volts(path)
    V_bm  = _bmopf_volts_pf(_net_1ph_line())
    _cmp_volts(V_ods, V_bm; label="pf-1ph-line: ")
end

@testset "PF (solve_pf) comparison — three-phase 4-wire unbalanced line" begin
    path  = joinpath(_PF_CMP_DIR, "pf_3ph_line.dss")
    V_ods = _ods_volts(path)
    V_bm  = _bmopf_volts_pf(_net_3ph_line())
    _cmp_volts(V_ods, V_bm; label="pf-3ph-line: ")
end

@testset "PF (solve_pf) comparison — three-phase delta load on a 4-wire branch" begin
    path  = joinpath(_PF_CMP_DIR, "pf_delta_load.dss")
    net   = _net_delta_load()
    V_ods = _ods_volts(path)
    V_bm  = _bmopf_volts_pf(net)
    _cmp_volts(V_ods, V_bm; label="pf-delta-load: ")
    # Pure delta load draws no zero-sequence current → neutral stays at earth.
    @test abs(V_bm["lb.4"]) < 1.0
end

@testset "PF (solve_pf) comparison — single-phase transformer (single_phase YY)" begin
    path  = joinpath(_PF_CMP_DIR, "pf_1ph_xfmr.dss")
    net   = _net_1ph_xfmr()
    V_ods = _ods_volts(path)
    V_bm  = _bmopf_volts_pf(net)
    @test haskey(get(net, "transformer", Dict()), "single_phase")
    _cmp_volts(V_ods, V_bm; label="pf-1ph-xfmr: ")
end

@testset "PF (solve_pf) comparison — 3-winding transformer (n_winding, all-wye)" begin
    # General n-winding transformer (HV 115 / MV 24.9 / LV 4.16 kV) validated
    # against OpenDSS's own 3-winding solve. The BMOPF net is hand-authored from
    # the same nameplate. Phase terminals
    # a/b/c map to OpenDSS node numbers 1/2/3 for the voltage comparison.
    path  = joinpath(_PF_CMP_DIR, "pf_3wdg_nwinding.dss")
    net   = _net_3wdg_nwinding()
    V_ods = _ods_volts(path)

    res = solve_pf(net; optimizer=Ipopt.Optimizer)
    phmap = Dict("a"=>"1", "b"=>"2", "c"=>"3", "n"=>"4")
    V_bm  = Dict(bid * "." * phmap[t] => tv["vr"] + im*tv["vi"]
                 for (bid, td) in res["bus"] for (t, tv) in td if haskey(phmap, t))

    @test haskey(get(net, "transformer", Dict()), "n_winding")
    _cmp_volts(V_ods, V_bm; label="pf-3wdg-nwinding: ")
end

@testset "n_winding tap fields reject unsupported requested physics" begin
    @test build_opf_model(_net_3wdg_nwinding()) !== nothing
    nettap = _net_3wdg_nwinding()
    w = first(values(nettap["transformer"]["n_winding"]))
    w["tap_min"] = 0.9; w["tap_max"] = 1.1
    @test_throws ArgumentError build_opf_model(nettap)

    for value in (0.99, nextfloat(1.0), prevfloat(1.0), NaN, Inf, true, "1")
        net = _net_3wdg_nwinding()
        transformer = first(values(net["transformer"]["n_winding"]))
        transformer["windings"][1]["tap_ratio"] = value
        BMOPFTools.migrate(net)
        @test_throws ArgumentError build_opf_model(net)
    end
    for key in ("tap_min", "tap_max", "tap_ratio_min", "tap_ratio_max")
        net = _net_3wdg_nwinding()
        transformer = first(values(net["transformer"]["n_winding"]))
        transformer["windings"][1]["tap_ratio"] = 1.0
        transformer["windings"][1][key] = 1.0
        BMOPFTools.migrate(net)
        @test_throws ArgumentError build_opf_model(net)
    end
end

@testset "PF (solve_pf) comparison — 3-winding transformer, unbalanced loads" begin
    # Per-phase star independence: single-phase loads on different phases must
    # still match OpenDSS's 3-winding solve (the n≤3 star is exact).
    path  = joinpath(_PF_CMP_DIR, "pf_3wdg_nwinding_unbalanced.dss")
    net   = _net_3wdg_nwinding_unbalanced()
    V_ods = _ods_volts(path)

    res = solve_pf(net; optimizer=Ipopt.Optimizer)
    phmap = Dict("a"=>"1", "b"=>"2", "c"=>"3", "n"=>"4")
    V_bm  = Dict(bid * "." * phmap[t] => tv["vr"] + im*tv["vi"]
                 for (bid, td) in res["bus"] for (t, tv) in td if haskey(phmap, t))
    _cmp_volts(V_ods, V_bm; label="pf-3wdg-unbalanced: ")
end

@testset "PF (solve_pf) comparison — 4-winding transformer (n_winding, per-unit)" begin
    # Four galvanically isolated levels (115/24.9/4.16/2.4 kV). Solved in per-unit
    # so the wide voltage spread stays well-conditioned. The OpenDSS-style ZB
    # leakage is EXACT for any n (it reconstructs all six pairwise reactances), so
    # the match is exact even though the Xscarray is not star-consistent.
    path  = joinpath(_PF_CMP_DIR, "pf_4wdg_nwinding.dss")
    net   = _net_4wdg_nwinding()
    V_ods = _ods_volts(path)

    res = solve_pf(net; optimizer=Ipopt.Optimizer, per_unit=true)
    @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
    phmap = Dict("a"=>"1", "b"=>"2", "c"=>"3", "n"=>"4")
    V_bm  = Dict(bid * "." * phmap[t] => tv["vr"] + im*tv["vi"]
                 for (bid, td) in res["bus"] for (t, tv) in td if haskey(phmap, t))
    _cmp_volts(V_ods, V_bm; label="pf-4wdg-nwinding: ")
end

# ── n-winding transformers with DELTA windings (matrix vs OpenDSS) ───────────────
# Validates delta-winding support across the chosen dimensions: winding count
# (3- and 4-winding), neutral grounding (solid / impedance / delta-no-neutral),
# and unbalanced loading. The delta coil is line-to-line (delta_roll = -1 matches
# OpenDSS's standard 30° rotation; r_winding/x_sc on the delta coil base).

@testset "PF (solve_pf) comparison — 3-winding Dyn (delta primary)" begin
    path  = joinpath(_PF_CMP_DIR, "pf_3wdg_dyn.dss")
    net   = _net_3wdg_dyn()
    V_ods = _ods_volts(path)
    res   = solve_pf(net; optimizer=Ipopt.Optimizer)
    @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
    @test net["transformer"]["n_winding"]["t1"]["windings"][1]["configuration"] == "DELTA"
    _cmp_volts(V_ods, _nwd_bm_volts(res); label="pf-3wdg-dyn: ")
end

@testset "PF (solve_pf) comparison — 3-winding Dyn, unbalanced loads" begin
    # Delta primary blocks zero-sequence; single-phase MV/LV loads still match.
    path  = joinpath(_PF_CMP_DIR, "pf_3wdg_dyn_unbalanced.dss")
    V_ods = _ods_volts(path)
    res   = solve_pf(_net_3wdg_dyn_unbalanced(); optimizer=Ipopt.Optimizer)
    _cmp_volts(V_ods, _nwd_bm_volts(res); label="pf-3wdg-dyn-unb: ")
end

@testset "PF (solve_pf) comparison — 4-winding Dyyn (delta primary)" begin
    # Winding-count dimension: n=4 with a delta winding 1; the ZB leakage still
    # reproduces all six pairwise reactances exactly on the delta coil base.
    path  = joinpath(_PF_CMP_DIR, "pf_4wdg_dyyn.dss")
    V_ods = _ods_volts(path)
    res   = solve_pf(_net_4wdg_dyyn(); optimizer=Ipopt.Optimizer)
    @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
    _cmp_volts(V_ods, _nwd_bm_volts(res); label="pf-4wdg-dyyn: ")
end

@testset "feasibility OPF comparison — 3-winding Dyn (delta primary)" begin
    # Exercises the OTHER solver path for a delta n-winding: the feasibility OPF
    # (elastic KCL slack) must drive the slack to ≈0 and reproduce the same delta
    # voltages as OpenDSS — mirroring the Yd/Dy 2-winding feasibility tests.
    path  = joinpath(_PF_CMP_DIR, "pf_3wdg_dyn.dss")
    net   = _net_3wdg_dyn()
    V_ods = _ods_volts(path)
    res   = solve_feasibility_opf(net; optimizer=Ipopt.Optimizer)
    @test res["total_slack_magnitude_A"] < 1e-3
    _cmp_volts(V_ods, _nwd_bm_volts(res); label="feas-3wdg-dyn: ")
end

@testset "PF (solve_pf) comparison — 3-winding Dyn, impedance-grounded MV neutral" begin
    # Neutral-grounding dimension: the MV neutral is grounded through a 0.5 Ω shunt
    # (not solidly) under unbalanced load. The bus-neutral shunt and the per-winding
    # neutral KCL must agree with OpenDSS's grounding reactor on every node.
    path  = joinpath(_PF_CMP_DIR, "pf_3wdg_dyn_zgnd.dss")
    net   = _net_3wdg_dyn_zgnd()
    V_ods = _ods_volts(path)
    res   = solve_pf(net; optimizer=Ipopt.Optimizer)
    @test haskey(net, "shunt")             # MV neutral grounded via shunt, not solid
    _cmp_volts(V_ods, _nwd_bm_volts(res); label="pf-3wdg-dyn-zgnd: ")
end

@testset "PF (solve_pf) comparison — 3-winding Dyn in per-unit (√3 cancellation)" begin
    # Same Dyn net solved in per-unit. The delta v_nom is line-to-line while the bus
    # base is line-to-neutral, so the √3 cancels and the per-unit solve must agree
    # with both OpenDSS and the SI solve.
    path  = joinpath(_PF_CMP_DIR, "pf_3wdg_dyn.dss")
    V_ods = _ods_volts(path)
    res_pu = solve_pf(_net_3wdg_dyn(); optimizer=Ipopt.Optimizer, per_unit=true)
    @test res_pu["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
    V_pu = _nwd_bm_volts(res_pu)
    _cmp_volts(V_ods, V_pu; label="pf-3wdg-dyn-pu: ")
    # Per-unit ≡ SI (same delta net): voltages agree to solver precision.
    V_si = _nwd_bm_volts(solve_pf(_net_3wdg_dyn(); optimizer=Ipopt.Optimizer))
    for (k, v) in V_pu
        @test isapprox(v, V_si[k]; atol=1e-4, rtol=1e-7)
    end
end

@testset "PF (solve_pf) vs feasibility OPF — voltages agree on 3-phase line" begin
    # Internal consistency: on a feasible, generator-free network the determined
    # power flow and the (slack≈0) feasibility OPF must return the same voltages.
    net   = _net_3ph_line()
    V_pf  = _bmopf_volts_pf(net)
    V_fe, slack_A = _bmopf_volts(net)
    @test slack_A < 1e-3
    _cmp_volts(V_fe, V_pf; label="pf-vs-feas: ", atol=0.05)
end

# ── Ideal (zero-impedance) transformers ─────────────────────────────────────
# Because the transformer constraints are IVR voltage/current EQUALITIES (not a
# nodal admittance Y = Z⁻¹), they degrade gracefully to the ideal-transformer
# relation when all winding resistance and leakage reactance are zero — no
# inversion, no singularity. (The `transformer_yprim`/`nwinding_yprim` admittance
# export is the one place that IS singular at Z=0, by construction.)

# Zero every series-impedance field on every transformer in `net` (two-bus
# subtypes and n_winding), leaving the ideal ratio behavior only.
function _zero_all_xfmr_impedance!(net)
    for (_, sub) in get(net, "transformer", Dict())
        sub isa Dict || continue
        for (_, xf) in sub
            xf isa Dict || continue
            for k in ("r_series_from","x_series_from","r_series_to","x_series_to",
                      "r_series","x_series","g_no_load","b_no_load")
                haskey(xf, k) && (xf[k] = 0.0)
            end
            if haskey(xf, "windings")                 # n_winding
                for w in xf["windings"]; w["r_winding"] = 0.0; end
                if haskey(xf, "x_sc")
                    for kk in keys(xf["x_sc"]); xf["x_sc"][kk] = 0.0; end
                end
                delete!(xf, "_zb_re"); delete!(xf, "_zb_im")
            end
        end
    end
    net
end

_net_center_tap_ideal() = parse_bmopf("""
{"bus":{"mv":{"terminal_names":["1","n"],"perfectly_grounded_terminals":["n"]},
        "lv":{"terminal_names":["1","2","n"],"perfectly_grounded_terminals":["n"]}},
 "voltage_source":{"src":{"bus":"mv","terminal_map":["1"],"v_magnitude":[2400.0],"v_angle":[0.0]}},
 "transformer":{"center_tap":{"ct":{"bus_from":"mv","bus_to":"lv",
     "terminal_map_from":["1","n"],"terminal_map_to":["1","n","2"],
     "v_nom_from":2400.0,"v_nom_to":120.0,"s_rating":25000.0,
     "r_series_from":0.1,"x_series_from":0.4,"r_series_to":0.001,"x_series_to":0.004}}},
 "load":{"l1":{"bus":"lv","terminal_map":["1","n"],"configuration":"SINGLE_PHASE","p_nom":[2000.0],"q_nom":[0.0]},
         "l2":{"bus":"lv","terminal_map":["2","n"],"configuration":"SINGLE_PHASE","p_nom":[2000.0],"q_nom":[0.0]}}}
"""; from_string=true)

# Move the voltage source of `net` to a new bus and feed its old bus through a
# short resistive line (phases only).
function _feed_through_line!(net; r=0.05)
    vs = only(values(net["voltage_source"]))
    bus = vs["bus"]; tm = collect(String, vs["terminal_map"])
    net["bus"]["grid"] = Dict{String,Any}("terminal_names" => copy(tm))
    vs["bus"] = "grid"
    net["line"] = merge(get(net, "line", Dict{String,Any}()), Dict{String,Any}(
        "feed" => merge(Dict{String,Any}("bus_from" => "grid", "bus_to" => bus,
            "terminal_map_from" => tm, "terminal_map_to" => tm),
            Dict{String,Any}("R_series_$(k)_$(k)" => r for k in eachindex(tm)))))
    net
end

@testset "Ideal (zero-impedance) transformers solve — every subtype" begin
    # An ideal grounded-wye/delta transformer DIRECTLY on a stiff source is the
    # one ideal unit that is not well posed: with the wye voltages and neutral
    # all fixed, its three delta rows sum to a statement about data, and the
    # zero-sequence current that circulates in the delta and returns through
    # the grounded neutral is determined by nothing (0 V across 0 Ω). The
    # engine rejects it (E.INT.IDEAL_LOOP). Behind any feeder impedance the
    # same transformer is well posed.
    stiff = _zero_all_xfmr_impedance!(_net_yd_xfmr())
    @test_throws ArgumentError solve_pf(stiff; optimizer=Ipopt.Optimizer)
    cases = [
        ("single_phase",                 _net_1ph_xfmr()),
        ("center_tap",                   _net_center_tap_ideal()),
        ("wye_delta",                    _feed_through_line!(_net_yd_xfmr())),
        ("delta_wye",                    _net_dy_xfmr()),
        ("single_phase_autotransformer", _net_autotransformer()),
        ("open_delta_regulator",         _net_open_delta_reg()),
        ("n_winding (3-winding)",        _net_3wdg_nwinding()),
        ("n_winding (4-winding)",        _net_4wdg_nwinding()),
        ("n_winding Dyn (delta)",        _net_3wdg_dyn()),
        ("n_winding Dyyn (4w, delta)",   _net_4wdg_dyyn()),
    ]
    for (lbl, net) in cases
        _zero_all_xfmr_impedance!(net)
        res = solve_pf(net; optimizer=Ipopt.Optimizer)
        @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
    end

    # Ideal voltage ratios are exact where the ratio is a clean scalar.
    vmag(r, b, t) = sqrt(r["bus"][b][t]["vr"]^2 + r["bus"][b][t]["vi"]^2)

    yy = _zero_all_xfmr_impedance!(_net_1ph_xfmr())
    ryy = solve_pf(yy; optimizer=Ipopt.Optimizer)
    N_yy = yy["transformer"]["single_phase"]["t1"]["v_nom_from"] /
           yy["transformer"]["single_phase"]["t1"]["v_nom_to"]
    @test isapprox(vmag(ryy, "hv", "1") / vmag(ryy, "lv", "1"), N_yy; rtol=1e-6)

    nw = _zero_all_xfmr_impedance!(_net_3wdg_nwinding())
    rnw = solve_pf(nw; optimizer=Ipopt.Optimizer)
    ws  = nw["transformer"]["n_winding"]["t1"]["windings"]
    @test isapprox(vmag(rnw, "hv", "a") / vmag(rnw, "mv", "a"),
                   ws[1]["v_nom"] / ws[2]["v_nom"]; rtol=1e-6)
    @test isapprox(vmag(rnw, "hv", "a") / vmag(rnw, "lv", "a"),
                   ws[1]["v_nom"] / ws[3]["v_nom"]; rtol=1e-6)

    # Lossless DELTA: the delta winding-1 coil voltage is line-to-line, so the
    # ideal ratio is V_hv(L-L) / V_mv(L-N) = v_nom_delta / v_nom_wye (the √3 is in
    # v_nom). A wrong coil-base / v_nom convention would break this exact ratio.
    vll(r, b, p, q) = sqrt((r["bus"][b][p]["vr"] - r["bus"][b][q]["vr"])^2 +
                           (r["bus"][b][p]["vi"] - r["bus"][b][q]["vi"])^2)
    dyn  = _zero_all_xfmr_impedance!(_net_3wdg_dyn())
    rdyn = solve_pf(dyn; optimizer=Ipopt.Optimizer)
    wsd  = dyn["transformer"]["n_winding"]["t1"]["windings"]
    @test isapprox(vll(rdyn, "hv", "a", "b") / vmag(rdyn, "mv", "a"),
                   wsd[1]["v_nom"] / wsd[2]["v_nom"]; rtol=1e-6)
end

# ── Fixed capacitor banks ───────────────────────────────────────────────────
# A capacitor is a constant susceptance B = q_rated/v_nom² delivering Q = B·V².
# Validate (1) it compiles to the same physics as an equivalent shunt and
# (2) WYE and DELTA banks match OpenDSS's own Capacitor solve. Nameplate
# convention: q_rated per phase (WYE) / per pair (DELTA) = kvar_3ph/3;
# v_nom = line-to-neutral (WYE) / line-to-line (DELTA).

function _net_cap_base()
    vpn(kv) = kv * 1e3 / sqrt(3)
    g() = Dict{String,Any}("terminal_names"=>["a","b","c","n"],
        "neutral_terminal"=>"n", "perfectly_grounded_terminals"=>["n"])
    Dict{String,Any}(
        "name" => "pf_cap",
        "bus"  => Dict{String,Any}("src"=>g(), "b1"=>g()),
        "voltage_source" => Dict{String,Any}("s"=>Dict{String,Any}(
            "bus"=>"src", "terminal_map"=>["a","b","c","n"],
            "v_magnitude"=>[vpn(12.47),vpn(12.47),vpn(12.47),0.0],
            "v_angle"=>[0.0,-2.0943951023931953,2.0943951023931953,0.0])),
        "line" => Dict{String,Any}("l"=>Dict{String,Any}(
            "bus_from"=>"src","bus_to"=>"b1","linecode"=>"lc","length"=>1.0,
            "terminal_map_from"=>["a","b","c","n"],"terminal_map_to"=>["a","b","c","n"])),
        "linecode" => Dict{String,Any}("lc"=>Dict{String,Any}(
            "R_series_1_1"=>0.5,"X_series_1_1"=>1.0,"R_series_2_2"=>0.5,"X_series_2_2"=>1.0,
            "R_series_3_3"=>0.5,"X_series_3_3"=>1.0,"R_series_4_4"=>0.5,"X_series_4_4"=>1.0)),
        "load" => Dict{String,Any}("ld"=>Dict{String,Any}(
            "bus"=>"b1","terminal_map"=>["a","b","c","n"],"configuration"=>"WYE",
            "model"=>"constant_power","p_nom"=>[3e5,3e5,3e5],"q_nom"=>[1.5e5,1.5e5,1.5e5])))
end

function _net_cap_wye()
    net = _net_cap_base(); vpn = 12.47e3/sqrt(3)
    net["capacitor"] = Dict{String,Any}("c1"=>Dict{String,Any}(
        "bus"=>"b1","terminal_map"=>["a","b","c","n"],"configuration"=>"WYE",
        "q_rated"=>[3e5,3e5,3e5],"v_nom"=>vpn))
    net
end

function _net_cap_delta()
    net = _net_cap_base()
    net["capacitor"] = Dict{String,Any}("c1"=>Dict{String,Any}(
        "bus"=>"b1","terminal_map"=>["a","b","c"],"configuration"=>"DELTA",
        "q_rated"=>[3e5,3e5,3e5],"v_nom"=>12.47e3))
    net
end

@testset "capacitor ≡ equivalent shunt (identical voltages)" begin
    capnet = _net_cap_wye()
    vpn = 12.47e3/sqrt(3); b = 3e5 / vpn^2
    shnet = _net_cap_base()
    shnet["shunt"] = Dict{String,Any}("s1"=>Dict{String,Any}(
        "bus"=>"b1","terminal_map"=>["a","b","c","n"],
        "G_1_1"=>0.0,"B_1_1"=>b,"G_2_2"=>0.0,"B_2_2"=>b,"G_3_3"=>0.0,"B_3_3"=>b))
    Vc = _bmopf_volts_pf(capnet)
    Vs = _bmopf_volts_pf(shnet)
    _cmp_volts(Vs, Vc; label="cap≡shunt: ", atol=1e-4)
end

# Validate against OpenDSS's own `Capacitor` solve in BOTH solver modes (SI and
# per-unit); the result must match OpenDSS either way.
@testset "PF (solve_pf) comparison — fixed WYE capacitor (SI & p.u.)" begin
    path  = joinpath(_PF_CMP_DIR, "pf_cap_wye.dss")
    V_ods = _ods_volts(path)
    phmap = Dict("a"=>"1","b"=>"2","c"=>"3","n"=>"4")
    for pu in (false, true)
        res  = solve_pf(_net_cap_wye(); optimizer=Ipopt.Optimizer, per_unit=pu)
        V_bm = Dict(bid * "." * phmap[t] => tv["vr"] + im*tv["vi"]
                    for (bid, td) in res["bus"] for (t, tv) in td if haskey(phmap, t))
        _cmp_volts(V_ods, V_bm; label="cap-wye (pu=$pu): ")
    end
end

# The star point of a WYE bank on a three-wire bus: earth when the map holds no
# neutral (OpenDSS's default bus2 for conn=wye), or a floating node when the map
# names one. One load on phase 1 gives the bus a zero-sequence voltage, without
# which the two stars would draw the same currents. The unloaded bank changes
# each deck's voltages by far more than the tolerance, which the last test checks
# with the bank removed: that is what a neutral-less map used to solve (#897).
@testset "PF comparison — WYE capacitor star point: earth and floating" begin
    dir = joinpath(@__DIR__, "data", "capacitor_star")
    kv = 12.47e3; vpn = kv / sqrt(3)
    function star_net(; floating)
        src = Dict{String,Any}("terminal_names" => ["a", "b", "c"])
        b1 = Dict{String,Any}("terminal_names" => floating ? ["a", "b", "c", "n"] : ["a", "b", "c"])
        lc = Dict{String,Any}()
        for k in 1:3
            lc["R_series_$(k)_$(k)"] = 0.5; lc["X_series_$(k)_$(k)"] = 1.0
        end
        Dict{String,Any}("bus" => Dict{String,Any}("src" => src, "b1" => b1),
            "voltage_source" => Dict{String,Any}("s" => Dict{String,Any}("bus" => "src",
                "terminal_map" => ["a", "b", "c"], "v_magnitude" => fill(vpn, 3),
                "v_angle" => [0.0, -2pi / 3, 2pi / 3])),
            "linecode" => Dict{String,Any}("lc" => lc),
            "line" => Dict{String,Any}("l" => Dict{String,Any}("bus_from" => "src",
                "bus_to" => "b1", "linecode" => "lc", "length" => 5.0,
                "terminal_map_from" => ["a", "b", "c"], "terminal_map_to" => ["a", "b", "c"])),
            "load" => Dict{String,Any}("ld" => Dict{String,Any}("bus" => "b1",
                "terminal_map" => ["a"], "configuration" => "WYE",
                "p_nom" => [1.5e6], "q_nom" => [0.5e6])),
            "capacitor" => Dict{String,Any}("c1" => Dict{String,Any}("bus" => "b1",
                "terminal_map" => b1["terminal_names"], "configuration" => "WYE",
                "q_rated" => fill(1.0e6, 3), "v_nom" => vpn)))
    end
    node = Dict("a" => "1", "b" => "2", "c" => "3", "n" => "4")
    volts(res) = Dict(bid * "." * node[t] => tv["vr"] + im * tv["vi"]
                      for (bid, td) in res["bus"] for (t, tv) in td)
    # Q ∝ V², so twice the relative voltage tolerance.
    q_rtol = 2 * ORACLE_PF_RTOL
    for floating in (false, true)
        V_ods = _ods_volts(joinpath(dir, floating ? "floating_star.dss" : "grounded_star.dss"))
        OpenDSSDirect.Circuit.SetActiveElement("Capacitor.c1")
        q_ods = -1e3 * sum(imag, OpenDSSDirect.CktElement.Powers())   # delivered, var
        for pu in (false, true)
            res = solve_pf(star_net(; floating); optimizer=Ipopt.Optimizer, per_unit=pu)
            _cmp_volts(V_ods, volts(res); label="cap-star floating=$floating pu=$pu: ")
            @test isapprox(res["capacitor"]["c1"]["q"], q_ods; rtol=q_rtol)
        end
        inert = star_net(; floating); delete!(inert, "capacitor")
        floating && (inert["bus"]["b1"]["terminal_names"] = ["a", "b", "c"])
        V0 = volts(solve_pf(inert; optimizer=Ipopt.Optimizer))
        @test all(abs(V0["b1.$k"] - V_ods["b1.$k"]) > 5 * ORACLE_PF_RTOL * vpn for k in 1:3)
    end
end

@testset "PF (solve_pf) comparison — fixed DELTA capacitor (SI & p.u.)" begin
    path  = joinpath(_PF_CMP_DIR, "pf_cap_delta.dss")
    V_ods = _ods_volts(path)
    phmap = Dict("a"=>"1","b"=>"2","c"=>"3","n"=>"4")
    for pu in (false, true)
        res  = solve_pf(_net_cap_delta(); optimizer=Ipopt.Optimizer, per_unit=pu)
        V_bm = Dict(bid * "." * phmap[t] => tv["vr"] + im*tv["vi"]
                    for (bid, td) in res["bus"] for (t, tv) in td if haskey(phmap, t))
        _cmp_volts(V_ods, V_bm; label="cap-delta (pu=$pu): ")
    end
end

@testset "PF comparison — Queensland isolated SWER feeder (from_dss)" begin
    # End-to-end isolated-SWER feeder loaded through PowerIO (from_dss): a 22 kV
    # three-phase source, a phase-to-phase isolating transformer to a 12.7 kV
    # single-wire earth-return backbone, a single-ended N-0 distribution
    # transformer (dx1) and a split-phase center-tapped N-0-N transformer (dx2).
    # Exercises the full parse→power-flow path and validates the center_tap
    # normalization in from_dss against OpenDSS's own solve.
    path = joinpath(@__DIR__, "data", "SWER", "Master.dss")
    net  = from_dss(path)

    # Structure: one isolating + one single-ended dist xfmr (single_phase), one
    # split-phase (center_tap); the SWER backbone parsed as single-wire.
    @test Set(keys(net["transformer"]["single_phase"])) == Set(["iso", "dx1"])
    @test haskey(net["transformer"]["center_tap"], "dx2")

    # from_dss center_tap normalization: center tap "n" sits in the MIDDLE of
    # terminal_map_to and v_nom_to is the per-leg (half-winding) voltage. Without
    # this the OPF connection matrix wires the wrong nodes and the turns ratio is
    # 2× off (leg voltages 2–4× too high).
    dx2 = net["transformer"]["center_tap"]["dx2"]
    @test dx2["terminal_map_to"][2] == "n"
    @test isapprox(dx2["v_nom_to"], 240.0; rtol=1e-6)   # 0.48 kV split → 240 V/leg

    V_ods = _ods_volts(path)
    res   = solve_pf(net; optimizer=Ipopt.Optimizer)
    phmap = Dict("a"=>"1", "b"=>"2", "c"=>"3", "n"=>"4")
    V_bm  = Dict(bid * "." * phmap[t] => tv["vr"] + im*tv["vi"]
                 for (bid, td) in res["bus"] for (t, tv) in td if haskey(phmap, t))

    # The coupled-coil center-tap model (primitive admittance reconstructed from
    # the full XHL/XLT/XHT short-circuit set carried by the BMOPF import path)
    # matches OpenDSS across the whole feeder, including the split-phase legs.
    # Measured agreement: 5e-4 V on the 12.7 kV backbone, under 2e-5 V on LV
    # (#554), well inside the default tolerances.
    _cmp_volts(V_ods, V_bm; label="swer: ")
end

# The same feeder, compared branch by branch (#554). Node voltages alone can
# agree while currents are misallocated between parallel paths, windings or
# the earth return. OpenDSS's conductors are the reference: every conductor of
# terminal 1 of each line and transformer, and of terminal 2 of each line, is
# identified by element, terminal, bus and node, and must have a BMOPF
# counterpart, so no conductor can drop out of the comparison unnoticed. Both
# tools orient a terminal current into the element.
#
# For a single-phase or single-phase-to-phase winding the result reports one
# series current, the coil's: it enters at the coil's first terminal and
# leaves at its second, so the second conductor carries its negative. The
# return conductor of dx1 and phase b of the isolating transformer are
# compared that way.
#
# Not compared: transformer terminals 2 and 3. There the result reports the
# winding's coil current, before the no-load branch, not the terminal current
# (0.459 A against OpenDSS's 0.418 A on the isolating transformer).
const FEEDER_CURRENT_RTOL = 1e-4     # 4 times the worst observed (2.5e-5, phase b of the isolating transformer)
const FEEDER_CURRENT_ATOL_A = 1e-4   # A, for currents near zero
@testset "PF comparison — Queensland SWER feeder, branch currents" begin
    path = joinpath(@__DIR__, "data", "SWER", "Master.dss")
    net = from_dss(path)
    res = solve_pf(net; optimizer=Ipopt.Optimizer)
    @test res["termination_status"] in SOLVED_STATUSES
    OpenDSSDirect.dss("Clear")
    OpenDSSDirect.dss("Redirect \"$(normpath(path))\"")
    _ods_require_converged("the SWER feeder")
    # from_dss names a bus's nodes 1, 2, 3, 4 as a, b, c, n.
    node_name = Dict(1 => "a", 2 => "b", 3 => "c", 4 => "n")
    units = Dict(tid => (family, unit) for (family, us) in net["transformer"] for (tid, unit) in us)

    # The BMOPF current into `element` at `terminal`, on `bus`, conductor `name`.
    function bmopf_current(kind, id, terminal, bus, name)
        if kind == "line"
            line = net["line"][id]
            side = terminal == 1 ? "fr" : "to"
            @test line["bus_" * (terminal == 1 ? "from" : "to")] == bus
            r = res["line"][id][name]
            return complex(r["cr_" * side], r["ci_" * side])
        end
        family, unit = units[id]
        @test terminal == 1 && unit["bus_from"] == bus
        tmap = unit["terminal_map_from"]
        k = findfirst(==(name), tmap)
        @test k !== nothing
        fr = res["transformer"][id]["fr"]
        if family in ("single_phase", "single_phase_autotransformer")
            @test length(tmap) == 2 && length(fr) == 1    # one coil across two terminals
            coil = complex(fr["1"]["cr"], fr["1"]["ci"])
            return k == 1 ? coil : -coil
        end
        return complex(fr[string(k)]["cr"], fr[string(k)]["ci"])
    end

    compared = Tuple{String,Int,String,Int}[]
    for element in OpenDSSDirect.Circuit.AllElementNames()
        kind = startswith(element, "Line.") ? "line" :
               startswith(element, "Transformer.") ? "transformer" : continue
        id = lowercase(split(element, '.'; limit=2)[2])
        OpenDSSDirect.Circuit.SetActiveElement(element)
        nc = OpenDSSDirect.CktElement.NumConductors()
        currents = OpenDSSDirect.CktElement.Currents()
        nodes = OpenDSSDirect.CktElement.NodeOrder()
        buses = [lowercase(split(b, '.')[1]) for b in OpenDSSDirect.CktElement.BusNames()]
        for terminal in (kind == "line" ? (1, 2) : (1,)), c in 1:nc
            k = (terminal - 1) * nc + c
            node = nodes[k]
            name = node_name[node]
            I_bm = bmopf_current(kind, id, terminal, buses[terminal], name)
            ok = isapprox(I_bm, currents[k]; rtol=FEEDER_CURRENT_RTOL, atol=FEEDER_CURRENT_ATOL_A)
            ok || @warn "$element terminal $terminal $(buses[terminal]).$node: $I_bm against OpenDSS $(currents[k])"
            @test ok
            push!(compared, (element, terminal, buses[terminal], node))
        end
    end
    # Two lines at both ends, and terminal 1 of the isolating transformer, dx1
    # and dx2, two conductors each: ten conductors, each once.
    @test length(compared) == 10
    @test allunique(compared)
end

@testset "PF comparison — loaded center_tap (power-conservation regression)" begin
    # Regression guard for the center_tap ideal-core current-coupling sign. With the
    # wrong sign (N·Is + Il1 + Il2 = 0) the transformer SOURCES spurious active power
    # ∝ load, inflating the load-sensitive HV-side voltage and driving total losses
    # negative. The correct coupling (N·Is + Il1 − Il2 = 0, reversed winding-3)
    # conserves power and matches OpenDSS. The 5 km line makes the bug observable —
    # on a stiff bus the source pins the voltages and hides it (which is why the
    # other center_tap tests, all on stiff/short networks, missed it).
    path = joinpath(_PF_CMP_DIR, "pf_center_tap_loaded.dss")
    net  = from_dss(path)
    V_ods = _ods_volts(path)
    res   = solve_pf(net; optimizer=Ipopt.Optimizer, per_unit=true)
    phmap = Dict("a"=>"1", "b"=>"2", "c"=>"3", "n"=>"4")
    V_bm  = Dict(bid * "." * phmap[t] => tv["vr"] + im*tv["vi"]
                 for (bid, td) in res["bus"] for (t, tv) in td if haskey(phmap, t))

    # Load-sensitive HV bus must match OpenDSS (spurious power would inflate it; the
    # pre-fix model put it hundreds of volts high on a long feeder). Held tighter
    # than the whole-network comparison below, whose relative part allows 1.4 V on
    # this 7.19 kV node: the magnitudes agree within 1.39e-5 V, the same in SI and
    # per unit and with SOLVER_TIGHT, so this is a margin of 3.6 (#569).
    CT_LOADED_HV_ATOL_V = 5e-5
    @test isapprox(abs(V_bm["hv.1"]), abs(V_ods["hv.1"]); atol=CT_LOADED_HV_ATOL_V)
    # Power must be conserved: a passive transformer cannot generate active power.
    @test res["losses"]["p_loss"] > 0
    # Coupled-coil model: every node matches OpenDSS at the default tolerances.
    _cmp_volts(V_ods, V_bm; label="ct-loaded: ")
end

# Shared driver for the split-phase center_tap cases below: solve via from_dss +
# OpenDSS, compare all node voltages and the network loss, and return the BMOPF
# leg/center voltages for case-specific symmetry assertions.
function _run_center_tap_case(fname; atol=ORACLE_PF_ATOL_V, rtol=ORACLE_PF_RTOL,
                              ploss_rtol=0.03, label="")
    path  = joinpath(_PF_CMP_DIR, fname)
    net   = from_dss(path)
    V_ods = _ods_volts(path)
    P_ods = _ods_losses_W(path)
    res   = solve_pf(net; optimizer=Ipopt.Optimizer, per_unit=true)
    phmap = Dict("a"=>"1", "b"=>"2", "c"=>"3", "n"=>"4")
    V_bm  = Dict(bid * "." * phmap[t] => tv["vr"] + im*tv["vi"]
                 for (bid, td) in res["bus"] for (t, tv) in td if haskey(phmap, t))
    _cmp_volts(V_ods, V_bm; label=label, atol=atol, rtol=rtol)
    # Losses: passive (positive) and matching OpenDSS.
    @test res["losses"]["p_loss"] > 0
    @test isapprox(res["losses"]["p_loss"], P_ods; rtol=ploss_rtol)
    bt = res["bus"]["lv"]
    leg(t) = (v = bt[t]; v["vr"] + im*v["vi"])
    (leg1 = leg("a"), ctr = leg("n"), leg2 = leg("b"))
end

@testset "PF comparison — center_tap balanced heavy load (leg symmetry)" begin
    # Perfectly balanced heavy 120 V leg loads through a long line. The two
    # half-windings are tightly coupled; the old per-leg decoupled model spread
    # the legs apart under load even for balanced loads. The coupled-coil model
    # keeps them symmetric, matching OpenDSS.
    L = _run_center_tap_case("pf_center_tap_balanced_heavy.dss"; label="ct-bal: ")
    # Leg-symmetry regression guard: |V_leg1 − V_ctr| ≈ |V_ctr − V_leg2|.
    @test isapprox(abs(L.leg1 - L.ctr), abs(L.ctr - L.leg2); rtol=1e-3)
end

@testset "PF comparison — center_tap 240 V phase-to-phase load" begin
    # Pure 240 V load across both legs (no leg-to-neutral load): equal through
    # current in both half-windings, zero center-tap current → symmetric legs.
    # Exercises the series-aiding winding polarity and the L-L load path.
    L = _run_center_tap_case("pf_center_tap_240.dss"; label="ct-240: ")
    @test isapprox(abs(L.leg1 - L.ctr), abs(L.ctr - L.leg2); rtol=1e-3)
end

@testset "PF comparison — center_tap single-leg phase-to-neutral load" begin
    # One 120 V leg-to-neutral load only → heavy center-tap (unbalance) current
    # and asymmetric legs. Cross-checks the unbalanced split against OpenDSS.
    _run_center_tap_case("pf_center_tap_singleleg_pn.dss"; label="ct-pn: ")
end

@testset "PF comparison — center_tap extreme single-leg load" begin
    # Large load on one leg with the other open, through a long line → strongly
    # unequal leg voltages (the case the old decoupled model got most wrong).
    _run_center_tap_case("pf_center_tap_oneleg_extreme.dss"; label="ct-ext: ")
end

@testset "center_tap OPF and Ybus models agree (guards against drift)" begin
    # The OPF builder and the Ybus exporter implement the split-phase transformer
    # independently; both must reproduce the same OpenDSS-consistent primitive
    # admittance. Solve a small loaded case via solve_pf, then confirm the
    # node currents implied by `_yprim_center_tap` satisfy the same solution.
    path = joinpath(_PF_CMP_DIR, "pf_center_tap_loaded.dss")
    net  = from_dss(path)
    res  = solve_pf(net; optimizer=Ipopt.Optimizer)
    ct   = first(values(net["transformer"]["center_tap"]))
    nodes, Yp = BMOPFTools._yprim_center_tap(ct)
    V = ComplexF64[(d = res["bus"][b]; tv = d[t]; tv["vr"] + im*tv["vi"])
                   for (b, t) in nodes]
    I = Yp * V                         # element currents into each of the 5 nodes
    # LV side carries no shunt, so its three winding currents close exactly:
    # I_leg1 + I_ctr + I_leg2 ≈ 0 (center-tap KCL).
    @test isapprox(I[3] + I[4] + I[5], 0.0 + 0.0im; atol=1e-3)
    # HV phase + neutral leave only the no-load shunt current (≈ 0 here).
    @test abs(I[1] + I[2]) < 1e-2
end

# ── Generic OPF ↔ Yprim-export drift gate ────────────────────────────────────
# The OPF builders (ext/BMOPFOpfExt/transformer.jl) and the Yprim export
# (src/io/to_ybus.jl) implement each subtype independently. At a solved PF
# setpoint the element current implied by the exported Yprim (I = Yp·V) must
# equal, node by node, the injection reconstructed from the solved OPF
# winding-current variables (series/winding current + the magnetizing-shunt
# share the OPF folds into the from-side terminal current). The center_tap
# variant of this gate is above; these helpers cover the other two-bus
# subtypes, including off-nominal fixed taps (which is where the export
# historically diverged: un-tap-scaled single_phase leakage, inverted Yd/Dy
# primitive).

# single_phase: per winding pair k, the from terminal current is pure series;
# the TO terminal current is series + Y0/n_c·(V_p_to−V_q_to) — the magnetizing
# branch sits on winding 2. Injected +I at p and −I at q on each side.
function _sp_node_injections(xf, nodes, V, res_t)
    b_fr = xf["bus_from"]; b_to = xf["bus_to"]
    tm_fr = Vector{String}(xf["terminal_map_from"])
    tm_to = Vector{String}(xf["terminal_map_to"])
    pairs_fr = BMOPFTools._xfmr_winding_pairs(tm_fr)
    pairs_to = BMOPFTools._xfmr_winding_pairs(tm_to)
    n_c = min(length(pairs_fr), length(pairs_to))
    Y0per = n_c > 0 ?
        (Float64(get(xf, "g_no_load", 0.0)) + im*Float64(get(xf, "b_no_load", 0.0))) / n_c :
        0.0 + 0.0im
    idx = Dict(n => i for (i, n) in enumerate(nodes))
    inj = zeros(ComplexF64, length(nodes))
    for k in 1:n_c
        (p_fr, q_fr) = pairs_fr[k]; (p_to, q_to) = pairs_to[k]
        Is  = res_t["fr"][string(k)]["cr"] + im*res_t["fr"][string(k)]["ci"]
        Ito = res_t["to"][string(k)]["cr"] + im*res_t["to"][string(k)]["ci"]
        inj[idx[(b_fr, tm_fr[p_fr])]] += Is
        q_fr === nothing || (inj[idx[(b_fr, tm_fr[q_fr])]] -= Is)
        v_to = V[idx[(b_to, tm_to[p_to])]] -
               (q_to === nothing ? 0.0im : V[idx[(b_to, tm_to[q_to])]])
        Ito_t = Ito + Y0per * v_to
        inj[idx[(b_to, tm_to[p_to])]] += Ito_t
        q_to === nothing || (inj[idx[(b_to, tm_to[q_to])]] -= Ito_t)
    end
    inj
end

# wye_delta / delta_wye: wye node k carries the wye winding current, the delta
# node k the delta LINE current. The magnetizing branch is on WINDING 2 (the to
# side): a delta of Y0/n_ph branches across the LV delta coils (Yd), or Y0/n_ph
# phase-to-neutral on the LV wye (Dy). Plus the rneut branch at the wye neutral.
function _yd_node_injections(xf, sub, nodes, V, res_t)
    wye_is_from = sub == "wye_delta"
    b_wye = wye_is_from ? xf["bus_from"] : xf["bus_to"]
    b_del = wye_is_from ? xf["bus_to"]   : xf["bus_from"]
    tm_wye = Vector{String}(wye_is_from ? xf["terminal_map_from"] : xf["terminal_map_to"])
    tm_del = Vector{String}(wye_is_from ? xf["terminal_map_to"]   : xf["terminal_map_from"])
    side_wye = wye_is_from ? "fr" : "to"
    side_del = wye_is_from ? "to" : "fr"
    ph_idx = BMOPFTools._phase_positions(tm_wye)
    n_ph = length(tm_del)
    Y0p = n_ph > 0 ?
        (Float64(get(xf, "g_no_load", 0.0)) + im*Float64(get(xf, "b_no_load", 0.0))) / n_ph :
        0.0 + 0.0im
    # Internal neutral-grounding branch (rneut/xneut) at the wye neutral node.
    rn = Float64(get(xf, wye_is_from ? "r_neutral_from" : "r_neutral_to", 0.0))
    xn = Float64(get(xf, wye_is_from ? "x_neutral_from" : "x_neutral_to", 0.0))
    yn = (rn == 0.0 && xn == 0.0) ? 0.0im : 1.0 / (rn + im*xn)
    n_pos = BMOPFTools._neutral_pos(tm_wye)
    idx = Dict(n => i for (i, n) in enumerate(nodes))
    inj = zeros(ComplexF64, length(nodes))
    for k in eachindex(tm_wye)
        Iw = res_t[side_wye][string(k)]["cr"] + im*res_t[side_wye][string(k)]["ci"]
        i = idx[(b_wye, tm_wye[k])]
        inj[i] += Iw + (k == n_pos ? yn * V[i] : 0.0im)
    end
    for k in eachindex(tm_del)
        Id = res_t[side_del][string(k)]["cr"] + im*res_t[side_del][string(k)]["ci"]
        inj[idx[(b_del, tm_del[k])]] += Id
    end
    # Magnetizing shunt on winding 2 (the to side).
    if !iszero(Y0p)
        if wye_is_from   # to = delta: branch across each delta coil (k, k_next)
            for k in 1:n_ph
                ia = idx[(b_del, tm_del[k])]; ib = idx[(b_del, tm_del[(k % n_ph) + 1])]
                im_c = Y0p * (V[ia] - V[ib])
                inj[ia] += im_c; inj[ib] -= im_c
            end
        else             # to = wye: phase-to-neutral branch
            for p in ph_idx
                iph = idx[(b_wye, tm_wye[p])]
                vpn = n_pos === nothing ? V[iph] : V[iph] - V[idx[(b_wye, tm_wye[n_pos])]]
                im_c = Y0p * vpn
                inj[iph] += im_c
                n_pos === nothing || (inj[idx[(b_wye, tm_wye[n_pos])]] -= im_c)
            end
        end
    end
    inj
end

@testset "OPF and Yprim export agree at a solved setpoint (single_phase/Yd/Dy)" begin
    cases = (
        ("pf_1ph_xfmr.dss", "single_phase", 1.0),
        ("pf_1ph_xfmr.dss", "single_phase", 0.96),   # off-nominal fixed tap
        ("pf_yd_xfmr.dss",  "wye_delta",    1.0),
        ("pf_yd_xfmr.dss",  "wye_delta",    1.04),
        ("pf_dy_xfmr.dss",  "delta_wye",    1.0),
        ("pf_dy_xfmr.dss",  "delta_wye",    0.97),
        # rneut/xneut fixture: unbalanced load + internal neutral grounding
        # carried through by PowerIO v0.7.
        ("pf_dy_xfmr_rneut.dss", "delta_wye", 1.0),
    )
    for (fname, sub, tapm) in cases
        net = from_dss(joinpath(_PF_CMP_DIR, fname))
        tid, xf = first(net["transformer"][sub])
        tapm != 1.0 && (xf["tap"] = tapm)
        if fname == "pf_dy_xfmr_rneut.dss"
            xf["r_neutral_to"] = 2.0; xf["x_neutral_to"] = 1.0
        end
        _strip_xfmr_ratings!(net)   # determined PF: no operational loading limit
        res = solve_pf(net; optimizer=Ipopt.Optimizer)
        @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
        nodes, Yp = BMOPFTools.transformer_yprim(xf, sub)
        V = ComplexF64[(tv = res["bus"][b][t]; tv["vr"] + im*tv["vi"]) for (b, t) in nodes]
        I = Yp * V
        inj = sub == "single_phase" ?
            _sp_node_injections(xf, nodes, V, res["transformer"][tid]) :
            _yd_node_injections(xf, sub, nodes, V, res["transformer"][tid])
        rel = maximum(abs.(I .- inj)) / max(1.0, maximum(abs.(I)))
        @test rel < 1e-5
    end
end

@testset "center_tap OPF solve with one zero star arm (NaN regression)" begin
    # XHT = XHL + XLT gives an exactly-zero LV star arm — legitimate data. The
    # fixed-Yprim OPF path previously computed y2 = 1/0 = Inf and NaN-poisoned
    # the stamp; any zero arm must route to the (exact) T-model branch.
    net = from_dss(joinpath(_PF_CMP_DIR, "pf_center_tap_loaded.dss"))
    _, ct = first(net["transformer"]["center_tap"])
    ct["r_series_to"] = 0.0
    ct["x_series_to"] = 0.0
    res = solve_pf(net; optimizer=Ipopt.Optimizer)
    @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
    hv = res["transformer"][first(keys(net["transformer"]["center_tap"]))]["fr"]["1"]
    @test isfinite(hv["cr"]) && isfinite(hv["ci"]) && hv["cm"] > 0
end

@testset "PF comparison — from_dss transformer fidelity (single_phase/Yd/Dy)" begin
    # The single_phase/Yd/Dy models are validated above with hand-built nets;
    # this guards the from_dss PARSE path. PowerIO v0.7 carries the delta_wye
    # leakage in the BMOPF export; BMOPFTools normalizes no-load shunts to its
    # OPF convention. The grounding reactors also need an explicit `phases=1` in
    # the .dss to survive PowerIO's parser (without it the LV neutral floats and
    # the delta_wye solve diverges).
    phmap = Dict("a"=>"1", "b"=>"2", "c"=>"3", "n"=>"4")
    for (fname, sub) in (("pf_1ph_xfmr.dss", "single_phase"),
                         ("pf_yd_xfmr.dss",  "wye_delta"),
                         ("pf_dy_xfmr.dss",  "delta_wye"))
        path  = joinpath(_PF_CMP_DIR, fname)
        net   = from_dss(path)
        @test haskey(get(net, "transformer", Dict()), sub)
        V_ods = _ods_volts(path)
        P_ods = _ods_losses_W(path)
        res   = solve_pf(net; optimizer=Ipopt.Optimizer)
        V_bm  = Dict(bid * "." * phmap[t] => tv["vr"] + im*tv["vi"]
                     for (bid, td) in res["bus"] for (t, tv) in td if haskey(phmap, t))
        _cmp_volts(V_ods, V_bm; label="$sub from_dss: ")
        @test res["losses"]["p_loss"] > 0                       # passive
        @test isapprox(res["losses"]["p_loss"], P_ods; rtol=0.03)
    end
end

@testset "PF comparison — from_dss fixed off-nominal tap import (Dy)" begin
    # PowerIO v0.7 carries OpenDSS `taps=` through the BMOPF export.
    # End-to-end: parse → `tap` present → solve_pf matches the OpenDSS solve of
    # the same tapped unit (which also validates the OPF's fixed off-nominal
    # Dy tap referral against OpenDSS — previously only exercised at nominal).
    path = joinpath(_PF_CMP_DIR, "pf_dy_xfmr_tap.dss")
    net  = from_dss(path)
    xf   = first(values(net["transformer"]["delta_wye"]))
    @test isapprox(Float64(get(xf, "tap", 1.0)), 1.02; atol=1e-9)
    V_ods = _ods_volts(path)
    res   = solve_pf(net; optimizer=Ipopt.Optimizer)
    @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
    phmap = Dict("a"=>"1", "b"=>"2", "c"=>"3", "n"=>"4")
    V_bm  = Dict(bid * "." * phmap[t] => tv["vr"] + im*tv["vi"]
                 for (bid, td) in res["bus"] for (t, tv) in td if haskey(phmap, t))
    _cmp_volts(V_ods, V_bm; label="dy-tap from_dss: ")
    @test isapprox(res["losses"]["p_loss"], _ods_losses_W(path); rtol=0.03)
end

@testset "PF comparison — internal winding neutral grounding (rneut/xneut, Dy)" begin
    # OpenDSS rneut/xneut is a transformer-INTERNAL grounding branch from the
    # wye winding's neutral terminal to earth (verified: the OpenDSS Yprim's
    # neutral-node diagonal gains exactly 1/(rneut+jxneut); the star point
    # stays solid on the neutral node). The fixture has NO external LV
    # grounding — the internal branch is the ONLY absolute reference of the
    # galvanically isolated LV island. In healthy power flow the grounded-wye
    # star absorbs the (unbalanced) neutral current metallically, so both
    # engines put lv.4 at ≈0 V — the PF-level assertions are convergence of
    # the otherwise-floating island and node-for-node agreement with OpenDSS;
    # the branch's numerical sensitivity is carried by the entry-wise Yprim
    # gate below. PowerIO v0.7 emits the BMOPF neutral grounding fields
    # directly.
    path = joinpath(_PF_CMP_DIR, "pf_dy_xfmr_rneut.dss")
    net  = from_dss(path)
    xf   = first(values(net["transformer"]["delta_wye"]))
    @test xf["r_neutral_to"] == 2.0
    @test xf["x_neutral_to"] == 1.0
    V_ods = _ods_volts(path)
    _strip_xfmr_ratings!(net)   # determined PF: no operational loading limit
    res   = solve_pf(net; optimizer=Ipopt.Optimizer)
    @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
    phmap = Dict("a"=>"1", "b"=>"2", "c"=>"3", "n"=>"4")
    V_bm  = Dict(bid * "." * phmap[t] => tv["vr"] + im*tv["vi"]
                 for (bid, td) in res["bus"] for (t, tv) in td if haskey(phmap, t))
    _cmp_volts(V_ods, V_bm; label="dy-rneut: ")
    # The island reference is anchored by the internal branch: lv.4 agrees with
    # OpenDSS at ≈0 V (the star absorbs the zero-sequence load current
    # metallically, so the grounding branch carries only the residual). The
    # comparison above requires lv.4, and near 0 V its bound is ORACLE_PF_ATOL_V.
    @test "lv.4" in keys(V_ods) && abs(V_ods["lv.4"]) < 0.5
    @test isapprox(res["losses"]["p_loss"], _ods_losses_W(path); rtol=0.03)
end

@testset "PF comparison — from_dss n_winding (native PowerIO export)" begin
    # PowerIO v0.7 exports the validated 3-phase 3+-winding transformers
    # directly as BMOPF `n_winding` units. End-to-end agreement with OpenDSS on
    # the same fixtures the hand-built n_winding nets above validate (YYY, Dyn,
    # Dyn-unbalanced) means the native import is equivalent in effect to the
    # validated hand mapping.
    @testset "native import $f" for f in ("pf_3wdg_nwinding.dss", "pf_3wdg_dyn.dss", "pf_3wdg_dyn_unbalanced.dss")
        path = joinpath(_PF_CMP_DIR, f)
        net  = from_dss(path)
        @test haskey(get(net, "transformer", Dict()), "n_winding")
        V_ods = _ods_volts(path)
        res   = solve_pf(net; optimizer=Ipopt.Optimizer)
        @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
        _cmp_volts(V_ods, _nwd_bm_volts(res); label="nwd-$(f): ")
    end

    # All six pairs use the first winding's per-coil impedance base.
    @testset "native four-winding reactances and voltages" begin
        net4 = from_dss(joinpath(_PF_CMP_DIR, "pf_4wdg_dyyn.dss"))
        @test haskey(get(net4, "transformer", Dict()), "n_winding")
        xsc4 = first(values(net4["transformer"]["n_winding"]))["x_sc"]
        for (pair, percent) in zip(("1_2", "1_3", "1_4", "2_3", "2_4", "3_4"), (8, 8, 8, 6, 6, 4))
            @test xsc4[pair] ≈ percent / 100 * (115000^2 / (30000000 / 3))
        end
        res4 = solve_pf(net4; optimizer=Ipopt.Optimizer)
        @test res4["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
        V_ods4 = _ods_volts(joinpath(_PF_CMP_DIR, "pf_4wdg_dyyn.dss"))
        V_bm4  = _nwd_bm_volts(res4)
        required_nodes = [node for (node, voltage) in V_ods4 if abs(voltage) >= 1e-4]
        @test !isempty(required_nodes)
        @test all(haskey(V_bm4, node) for node in required_nodes)
        _cmp_volts(V_ods4, V_bm4; label="native four-winding: ")
    end
end

@testset "Transformer Yprim matches OpenDSS (single_phase, center_tap, Yd, Dy)" begin
    # Correctness gate from docs/src/spec/transformer-admittance.md §7: the
    # per-element primitive admittance must equal OpenDSS's own Transformer
    # `Yprim`. This is the check that directly catches turns-ratio direction,
    # √3 scaling, shunt placement, and winding-polarity sign errors (the
    # original center_tap leg-split bug, and the inverted Yd/Dy primitive that
    # survived while the delta subtypes were excluded from this gate). The
    # Yd/Dy fixtures declare the wye neutral as an explicit bus terminal with
    # EXTERNAL grounding reactors, so the OpenDSS element node set matches the
    # BMOPF one directly; the padded delta ground conductor (node 0) is dropped
    # by the merge below. from_dss imports the core branch as a separate
    # `powerio_core_*` shunt, so it is added back before comparing. OpenDSS's
    # anti-float term (`ppm_antifloat`) is deliberately not modeled: the exact
    # comparison is against OpenDSS with it set to zero, and a second check
    # confirms the default term is a ppm-scale inductive diagonal and nothing
    # else.
    odsnode = Dict(0=>"0", 1=>"a", 2=>"b", 3=>"c", 4=>"n", 5=>"n")
    function ods_yprim(path; antifloat=true)
        OpenDSSDirect.dss("Clear")
        OpenDSSDirect.dss("Redirect \"$(normpath(path))\"")
        if !antifloat
            OpenDSSDirect.dss("edit transformer.t1 ppm_antifloat=0")
            OpenDSSDirect.dss("solve")
        end
        OpenDSSDirect.Circuit.SetActiveElement("Transformer.t1")
        ce      = OpenDSSDirect.CktElement
        buses   = ce.BusNames(); nodeord = ce.NodeOrder()
        ncond   = ce.NumConductors(); nterm = ce.NumTerminals(); np = ncond * nterm
        Y       = reshape(ce.YPrim(), np, np)
        rowbus  = String[]
        for t in 1:nterm, _ in 1:ncond
            push!(rowbus, lowercase(split(buses[t], '.')[1]))
        end
        ids = [(rowbus[i], odsnode[nodeord[i]]) for i in 1:np]
        Y, ids
    end
    # Merge ODS rows sharing a (bus, terminal) identity (e.g. the center tap's
    # two `.4` nodes), drop the ground node, and align to the BMOPF order.
    function ods_aligned(path, idb; antifloat=true)
        Yo, ido = ods_yprim(path; antifloat)
        uids = [u for u in unique(ido) if u[2] != "0"]
        pos  = Dict(u => i for (i, u) in enumerate(uids))
        M    = zeros(ComplexF64, length(uids), length(uids))
        for i in eachindex(ido), j in eachindex(ido)
            (ido[i][2] == "0" || ido[j][2] == "0") && continue
            M[pos[ido[i]], pos[ido[j]]] += Yo[i, j]
        end
        @test length(uids) == length(idb)
        perm = [findfirst(==(d), uids) for d in idb]
        @test !any(isnothing, perm)
        M[perm, perm]
    end
    for (fname, sub) in (("pf_1ph_xfmr.dss", "single_phase"),
                         ("pf_center_tap_loaded.dss", "center_tap"),
                         ("pf_yd_xfmr.dss", "wye_delta"),
                         ("pf_dy_xfmr.dss", "delta_wye"))
        path = joinpath(_PF_CMP_DIR, fname)
        net  = from_dss(path)
        xf   = first(values(net["transformer"][sub]))
        nb, Yb = BMOPFTools.transformer_yprim(xf, sub)
        idb  = [(b, t) for (b, t) in nb]
        cores = [sh for (id, sh) in net["shunt"] if startswith(id, "powerio_core_")]
        @test length(cores) == 1
        Yc = copy(Yb)
        for sh in cores, (i, ti) in enumerate(sh["terminal_map"]),
                (j, tj) in enumerate(sh["terminal_map"])
            a = findfirst(==((sh["bus"], ti)), idb)
            c = findfirst(==((sh["bus"], tj)), idb)
            Yc[a, c] += complex(sh["G_$(i)_$(j)"], sh["B_$(i)_$(j)"])
        end
        M0 = ods_aligned(path, idb; antifloat=false)
        scale = norm(M0, Inf)
        @test norm(Yc - M0, Inf) <= ORACLE_YPRIM_TRANSFORMER_RTOL * scale
        # Counterfactual: without the materialized core shunt the primitive
        # misses OpenDSS by the core branch, far outside the bound.
        @test norm(Yb - M0, Inf) > 1e3 * ORACLE_YPRIM_TRANSFORMER_RTOL * scale
        # The default anti-float term: diagonal, purely inductive, ppm-sized.
        D = ods_aligned(path, idb) - M0
        offdiag = D - Diagonal(diag(D))
        @test norm(offdiag, Inf) <= ORACLE_YPRIM_TRANSFORMER_RTOL * scale
        @test maximum(abs.(real.(diag(D)))) <= ORACLE_YPRIM_TRANSFORMER_RTOL * scale
        @test all(<(0.0), imag.(diag(D)))
        @test maximum(abs.(diag(D))) <= ORACLE_ANTIFLOAT_REL_BOUND * scale
    end

    # Internal winding neutral grounding (rneut/xneut): OpenDSS adds exactly
    # y_n = 1/(rneut+jxneut) to the neutral-node DIAGONAL of the Yprim. The
    # matrix-wide rel gate above is not sensitive to it (y_n ≪ max|Y|), so the
    # neutral diagonal is compared entry-wise, with a counterfactual check that
    # omitting the stamp would miss OpenDSS by ≈|y_n|.
    let path = joinpath(_PF_CMP_DIR, "pf_dy_xfmr_rneut.dss")
        net = from_dss(path)
        xf  = first(values(net["transformer"]["delta_wye"]))
        @test xf["r_neutral_to"] == 2.0
        @test xf["x_neutral_to"] == 1.0
        xf0 = deepcopy(xf)
        delete!(xf0, "r_neutral_to")
        delete!(xf0, "x_neutral_to")
        nb0, Yb0 = BMOPFTools.transformer_yprim(xf0, "delta_wye")
        nb, Yb = BMOPFTools.transformer_yprim(xf, "delta_wye")
        Yo, ido = ods_yprim(path)
        uids = [u for u in unique(ido) if u[2] != "0"]
        pos  = Dict(u => i for (i, u) in enumerate(uids))
        M    = zeros(ComplexF64, length(uids), length(uids))
        for i in eachindex(ido), j in eachindex(ido)
            (ido[i][2] == "0" || ido[j][2] == "0") && continue
            M[pos[ido[i]], pos[ido[j]]] += Yo[i, j]
        end
        perm = [findfirst(==(d), uids) for d in nb]
        @test !any(isnothing, perm)
        Mp  = M[perm, perm]
        i_n = findfirst(==(("lv", "n")), nb)
        yn  = 1.0 / (2.0 + 1.0im)
        # 0.1·|y_n| clears the ≈1.3e-4-relative leakage-recovery floor on the
        # 3y part of the diagonal (~0.026 S here) while staying 5× under the
        # counterfactual miss.
        @test abs(Mp[i_n, i_n] - Yb[i_n, i_n])  < 0.1 * abs(yn)    # with the stamp
        @test abs(Mp[i_n, i_n] - Yb0[i_n, i_n]) > 0.5  * abs(yn)   # counterfactual
        rel = maximum(abs.(Mp .- Yb)) / max(1.0, maximum(abs.(Yb)))
        @test rel < 1e-2
    end
end

# ── Source-bus angle offset: convention + tagging invariance ─────────────────────
# One MV source feeds a 3-phase delta-wye (Dy, 30° shift) AND a split-phase
# center-tap transformer. A non-zero source angle rigidly rotates the whole
# solution, so (B) BMOPF (radians) must match OpenDSS (degrees) under the offset,
# and (C) vector-group / voltage-level tagging — which read topology / magnitude
# only — must be unchanged by it. `from_dss` builds the net from the same fixture
# (self-validating: the angle-0 baseline isolates any parse/model error).

_net_combined_3ph_split() =
    _strip_xfmr_ratings!(from_dss(joinpath(_PF_CMP_DIR, "pf_combined_3ph_split.dss")))

@testset "PF (feasibility) — combined 3φ Dy + split-phase, source angle 0 (baseline)" begin
    path  = joinpath(_PF_CMP_DIR, "pf_combined_3ph_split.dss")
    net   = _net_combined_3ph_split()
    @test haskey(net["transformer"], "delta_wye")    # three-phase branch
    @test haskey(net["transformer"], "center_tap")   # split-phase branch
    V_ods = _ods_volts(path)
    res   = solve_feasibility_opf(net; optimizer=Ipopt.Optimizer)
    @test res["total_slack_magnitude_A"] < 1e-3
    phmap = Dict("a"=>"1", "b"=>"2", "c"=>"3", "n"=>"4")
    V_bm  = Dict(bid * "." * phmap[t] => tv["vr"] + im*tv["vi"]
                 for (bid, td) in res["bus"] for (t, tv) in td if haskey(phmap, t))
    _cmp_volts(V_ods, V_bm; label="combined-a0: ")
end

@testset "PF (feasibility) — combined 3φ Dy + split-phase, source angle 17° (convention)" begin
    # The slack reference is offset by a non-30°-multiple so a wrong radians↔degrees
    # unit or a sign flip would show as a tens-of-percent mismatch (not a small one).
    path  = joinpath(_PF_CMP_DIR, "pf_combined_3ph_split.dss")
    deg   = 17.0
    net   = _reangle_source(_net_combined_3ph_split(), deg2rad(deg))
    V_ods = _ods_volts_angle(path, deg)
    res   = solve_feasibility_opf(net; optimizer=Ipopt.Optimizer)
    @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
    @test res["total_slack_magnitude_A"] < 1e-3   # init + solve converge under the offset
    phmap = Dict("a"=>"1", "b"=>"2", "c"=>"3", "n"=>"4")
    V_bm  = Dict(bid * "." * phmap[t] => tv["vr"] + im*tv["vi"]
                 for (bid, td) in res["bus"] for (t, tv) in td if haskey(phmap, t))
    _cmp_volts(V_ods, V_bm; label="combined-a17: ")
end

@testset "Tagging invariance under source angle offset (vector group, voltage levels)" begin
    # Vector-group tagging reads terminal-map topology; voltage-level tagging reads
    # v_magnitude and v_nom ratios. Neither depends on the source angle — so both
    # must be byte-identical whether or not the slack reference is rotated.
    net0 = _net_combined_3ph_split()
    netθ = _reangle_source(net0, 0.7)            # arbitrary non-trivial offset (rad)

    dy0 = first(values(net0["transformer"]["delta_wye"]))
    ct0 = first(values(net0["transformer"]["center_tap"]))
    dyθ = first(values(netθ["transformer"]["delta_wye"]))
    ctθ = first(values(netθ["transformer"]["center_tap"]))

    # Context-aware effective relation; center-tap has no supported three-phase clock.
    vg_dy0 = BMOPFTools._derive_vector_group(net0, "delta_wye", dy0)
    vg_ct0 = BMOPFTools._derive_vector_group(net0, "center_tap", ct0)
    @test startswith(vg_dy0, "D")                # delta primary → "Dyn…"
    @test vg_ct0 == "Ii?"
    @test transformer_phase_relation(net0,"center_tap",ct0)["status"] == "unsupported"
    @test BMOPFTools._derive_vector_group(netθ, "delta_wye", dyθ) == vg_dy0   # invariant
    @test BMOPFTools._derive_vector_group(netθ, "center_tap", ctθ) == vg_ct0  # invariant

    # Inventory vector-group tallies unchanged across the offset.
    inv0 = inventory_analysis(net0, Finding[])
    invθ = inventory_analysis(netθ, Finding[])
    @test inv0["transformer"] == invθ["transformer"]

    # Voltage-level tagging unchanged across the offset.
    vl0 = voltage_level_analysis(net0, Finding[])
    vlθ = voltage_level_analysis(netθ, Finding[])
    @test vl0["bus_voltage_map"] == vlθ["bus_voltage_map"]
    @test vl0["n_levels"] == vlθ["n_levels"]
    @test vl0["n_levels"] >= 2                   # MV + LV levels resolved
end

# ── Continuous tap optimization: OPF-chosen tap validated against OpenDSS ───────
#
# Strategy (mirrors the fixed-tap comparisons): make a transformer's tap a FREE
# continuous OPF variable, give the source a cost and the LV bus a voltage window
# so the optimizer drives the tap to an interior value t*, then set the SAME tap on
# the OpenDSS winding and confirm the OpenDSS power flow reproduces the OPF voltages.
# Because the variable-tap model is exactly the fixed-tap model with the ratio
# promoted to a variable, agreement at t* is the OpenDSS validation of the feature.

"""
    _ods_volts_tap(dss_path, xfname, wdg, tapval) -> Dict{String, ComplexF64}

Like `_ods_volts` but sets transformer `xfname` winding `wdg` tap to `tapval`
before solving — the OpenDSS oracle at the OPF-optimized tap.
"""
function _ods_volts_tap(dss_path::String, xfname::String, wdg::Int, tapval::Real)
    OpenDSSDirect.dss("Clear")
    OpenDSSDirect.dss("Redirect \"$(normpath(dss_path))\"")
    OpenDSSDirect.dss("Edit Transformer.$xfname wdg=$wdg tap=$tapval")
    OpenDSSDirect.dss("Solve")
    _ods_require_converged("$(basename(dss_path)) at tap $tapval")
    names = Circuit.AllNodeNames()
    volts = Circuit.AllBusVolts()
    return node_voltages(names, volts)
end

"""
    _ods_losses_tap(dss_path, xfname, wdg, tapval) -> Float64

Like `_ods_losses_W` but sets transformer `xfname` winding `wdg` tap to `tapval`
before solving — the OpenDSS loss oracle at the OPF-optimized tap.
"""
function _ods_losses_tap(dss_path::String, xfname::String, wdg::Int, tapval::Real)::Float64
    OpenDSSDirect.dss("Clear")
    OpenDSSDirect.dss("Redirect \"$(normpath(dss_path))\"")
    OpenDSSDirect.dss("Edit Transformer.$xfname wdg=$wdg tap=$tapval")
    OpenDSSDirect.dss("Solve")
    _ods_require_converged("$(basename(dss_path)) at tap $tapval")
    return real(Circuit.Losses())
end

@testset "PF comparison — optimized tap vs OpenDSS (single_phase)" begin
    path = joinpath(_PF_CMP_DIR, "pf_1ph_xfmr.dss")
    net  = _net_1ph_xfmr()
    # Free tap + objective lever (source cost) + an LV voltage window so t* is interior.
    net["voltage_source"]["source"]["cost"] = [1.0]
    net["bus"]["lv"]["v_min"] = [238.0]
    net["bus"]["lv"]["v_max"] = [244.0]
    t1 = net["transformer"]["single_phase"]["t1"]
    t1["tap"] = 1.0; t1["tap_min"] = 0.9; t1["tap_max"] = 1.1

    res = solve_opf(net; optimizer=Ipopt.Optimizer)
    @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
    tstar = res["transformer"]["t1"]["tap"]
    @test 0.9 < tstar < 0.99                      # interior tap, genuinely moved

    V_bm  = Dict(bid * "." * (t == "n" ? "4" : t) => tv["vr"] + im*tv["vi"]
                 for (bid, td) in res["bus"] for (t, tv) in td)
    V_ods = _ods_volts_tap(path, "t1", 1, tstar)  # winding 1 = HV (from)
    # The YY tap uses the exact tap²-scaled (to-referred) leakage, so it matches the
    # OpenDSS turns-scaled Yprim at the optimized tap within the default tolerances.
    _cmp_volts(V_ods, V_bm; label="1ph-tap-opt: ")
end

@testset "PF comparison — optimized tap vs OpenDSS (delta_wye Dy)" begin
    path = joinpath(_PF_CMP_DIR, "pf_dy_xfmr.dss")
    net  = _net_dy_xfmr()
    net["voltage_source"]["source"]["cost"] = [1.0, 1.0, 1.0]
    net["bus"]["lv"]["v_min"] = [232.0, 232.0, 232.0]
    net["bus"]["lv"]["v_max"] = [238.0, 238.0, 238.0]
    t1 = net["transformer"]["delta_wye"]["t1"]
    t1["tap"] = 1.0; t1["tap_min"] = 0.95; t1["tap_max"] = 1.05

    res = solve_opf(net; optimizer=Ipopt.Optimizer)
    @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
    tstar = res["transformer"]["t1"]["tap"]
    @test 0.95 <= tstar < 0.99                    # tap genuinely moved (boost)

    V_bm  = Dict(bid * "." * (t == "n" ? "4" : t) => tv["vr"] + im*tv["vi"]
                 for (bid, td) in res["bus"] for (t, tv) in td)
    V_ods = _ods_volts_tap(path, "t1", 1, tstar)  # winding 1 = delta HV (from)
    # The Dy delta-arm referral uses the EXACT tap² scaling (OpenDSS's winding-1
    # self-impedance scaling), so it agrees with the OpenDSS turns-scaled Yprim
    # at the optimized tap within the default tolerances.
    _cmp_volts(V_ods, V_bm; label="Dy-tap-opt: ")
end

@testset "PF comparison — Yd/Dy fixed tap across the schema band vs OpenDSS" begin
    # The Dy/Yd leakage referral uses the EXACT tap² scaling: OpenDSS scales
    # winding 1's self-impedance by tap², so the short-circuit impedance referred
    # to the tapped (from) side goes as tap² and the non-tapped side is held at
    # nominal (verified directly against OpenDSS's short-circuit Yprim). This is
    # applied identically in the OPF builder and the Yprim export, so it holds at
    # every tap AND keeps the two paths consistent (see the setpoint gate above).
    #
    # Validated at the ±10 % schema band EDGES directly against OpenDSS's
    # turns-scaled Yprim (fixed tap → no optimizer variance). Agreement is within
    # the default tolerances, as at nominal (worst 0.032 V at the 11 kV source
    # bus, the omitted source impedance; #569). Before the exact referral this
    # was ≈1.1 V/2.0 V off for Yd at ±5 %/±10 %.
    cases = ((_net_yd_xfmr, "pf_yd_xfmr.dss", "wye_delta"),
             (_net_dy_xfmr, "pf_dy_xfmr.dss", "delta_wye"))
    for (netf, fname, sub) in cases, tapv in (0.90, 0.95, 1.05, 1.10)
        path = joinpath(_PF_CMP_DIR, fname)
        net  = netf()
        net["transformer"][sub]["t1"]["tap"] = tapv
        res  = solve_pf(net; optimizer=Ipopt.Optimizer)
        @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
        V_bm  = Dict(bid * "." * (t == "n" ? "4" : t) => tv["vr"] + im*tv["vi"]
                     for (bid, td) in res["bus"] for (t, tv) in td)
        V_ods = _ods_volts_tap(path, "t1", 1, tapv)   # winding 1 = HV (from)
        _cmp_volts(V_ods, V_bm; label="$(sub)-tap$(tapv): ")
    end
end

"""
Relative tolerance on the total losses of `pf_center_tap_loaded.dss` at the
optimized tap (about 0.914) against OpenDSS solved at that tap. Measured
2.0e-4 (235.212 W against 235.164 W, December 2026), so the margin is 5. It
replaces a tolerance of 8 % that was set for a center-tap leakage deviation
which the coupled-coil model no longer has.
"""
const CT_TAP_OPT_LOSS_RTOL = 1e-3

@testset "PF comparison — optimized tap vs OpenDSS (center_tap: drop + unbalance + losses)" begin
    # Split-phase OLTC on the HV winding. The loaded fixture is a 5 km feeder with
    # heavy, UNEQUAL 120 V leg loads → strong voltage drop and leg unbalance, plus
    # copper (%r), leakage (XHL/XLT/XHT) and core (%noloadloss) losses. The free
    # tap is the coupled-coil Yprim model with the HV ratio promoted to a degree-2
    # variable; agreement with the OpenDSS turns-scaled Yprim at the optimized tap,
    # in BOTH node voltages AND total losses, is the validation. A narrow LV-leg
    # window forces an interior boost so the tap genuinely moves.
    path = joinpath(_PF_CMP_DIR, "pf_center_tap_loaded.dss")
    net  = from_dss(path)
    net["voltage_source"]["source"]["cost"] = [1.0]
    ct = net["transformer"]["center_tap"]["t1"]
    ct["tap"] = 1.0; ct["tap_min"] = 0.9; ct["tap_max"] = 1.1
    # LV legs are phase terminals (a, b); lift them into a narrow window.
    net["bus"]["lv"]["v_min"] = [120.0, 120.0]
    net["bus"]["lv"]["v_max"] = [130.0, 130.0]

    res = solve_opf(net; optimizer=Ipopt.Optimizer)
    @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
    tstar = res["transformer"]["t1"]["tap"]
    @test 0.9 < tstar < 0.99                 # interior boost (lower ratio raises LV)
    @test haskey(res["transformer"]["t1"], "tap_binding")

    # Node voltages vs the OpenDSS oracle at the optimized tap (winding 1 = HV).
    phmap = Dict("a"=>"1", "b"=>"2", "n"=>"4")
    V_bm  = Dict(bid * "." * phmap[t] => tv["vr"] + im*tv["vi"]
                 for (bid, td) in res["bus"] for (t, tv) in td if haskey(phmap, t))
    _cmp_volts(_ods_volts_tap(path, "t1", 1, tstar), V_bm; label="ct-tap-opt: ")

    # Losses must be passive and match OpenDSS at the optimized tap: correct
    # losses under high drop and unbalance. The core loss sits across winding 2
    # (LV leg 1, on the boosted LV), as in OpenDSS's Yprim.
    @test res["losses"]["p_loss"] > 0
    @test isapprox(res["losses"]["p_loss"], _ods_losses_tap(path, "t1", 1, tstar);
                   rtol=CT_TAP_OPT_LOSS_RTOL)
end

@testset "center_tap free tap — internal exactness (T-model ≡ fixed Yprim at t*)" begin
    # The degree-2 free-tap T-model and the fixed coupled-coil Yprim are the same
    # network; re-solving with the tap FIXED to t* must reproduce the free solution
    # to solver tolerance (and drop the tap variable). This links the new free path
    # to the OpenDSS-validated fixed model. A WIDE tap band stresses the referral.
    path = joinpath(_PF_CMP_DIR, "pf_center_tap_loaded.dss")
    nf = from_dss(path); nf["voltage_source"]["source"]["cost"] = [1.0]
    ctf = nf["transformer"]["center_tap"]["t1"]
    ctf["tap"] = 1.0; ctf["tap_min"] = 0.85; ctf["tap_max"] = 1.15
    nf["bus"]["lv"]["v_min"] = [120.0, 120.0]; nf["bus"]["lv"]["v_max"] = [130.0, 130.0]
    rf = solve_opf(nf; optimizer=Ipopt.Optimizer)
    @test rf["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
    tstar = rf["transformer"]["t1"]["tap"]
    @test 0.85 - 1e-6 <= tstar <= 1.15 + 1e-6

    nfix = from_dss(path)
    nfix["transformer"]["center_tap"]["t1"]["tap"] = tstar
    rfix = solve_opf(nfix; optimizer=Ipopt.Optimizer)
    @test !haskey(rfix["transformer"]["t1"], "tap")        # fixed ⇒ no variable
    vm(r, b, t) = (v = r["bus"][b][t]; sqrt(v["vr"]^2 + v["vi"]^2))
    for b in keys(rf["bus"]), t in keys(rf["bus"][b])
        @test vm(rf, b, t) ≈ vm(rfix, b, t) atol = 1e-3
    end

    # The OpenDSS oracle at the wide-band optimum still agrees → the N-referral of
    # the leakage holds at this tap excursion (≈8-9 % off nominal).
    phmap = Dict("a"=>"1", "b"=>"2", "n"=>"4")
    V_bm  = Dict(bid * "." * phmap[t] => tv["vr"] + im*tv["vi"]
                 for (bid, td) in rf["bus"] for (t, tv) in td if haskey(phmap, t))
    _cmp_volts(_ods_volts_tap(path, "t1", 1, tstar), V_bm; label="ct-tap-wide: ")
end

@testset "PF comparison — free regulator taps (internal exactness)" begin
    # Regulators are already OpenDSS-validated at fixed taps; here we confirm the
    # free tap solves and that fixing the tap to the optimizer's value reproduces
    # the free solution exactly (the link to the OpenDSS-validated fixed model).
    vm(r, b, t) = sqrt(r["bus"][b][t]["vr"]^2 + r["bus"][b][t]["vi"]^2)

    # Single-phase autotransformer (Type B regulator).
    na = _net_autotransformer()
    na["voltage_source"]["vs"]["cost"] = [1.0]
    na["transformer"]["single_phase_autotransformer"]["reg"]["tap_ratio_min"] = 0.9
    na["transformer"]["single_phase_autotransformer"]["reg"]["tap_ratio_max"] = 1.1
    ra = solve_opf(na; optimizer=Ipopt.Optimizer)
    @test ra["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
    astar = ra["transformer"]["reg"]["tap_ratio"]
    @test 0.9 - 1e-6 <= astar <= 1.1 + 1e-6
    nafix = _net_autotransformer()
    nafix["transformer"]["single_phase_autotransformer"]["reg"]["tap_ratio"] = astar
    rafix = solve_opf(nafix; optimizer=Ipopt.Optimizer)
    @test !haskey(rafix["transformer"]["reg"], "tap_ratio")   # fixed ⇒ no variable
    @test vm(rafix, "reg", "1") ≈ vm(ra, "reg", "1") atol=1e-4

    # Open-delta regulator (two free per-regulator taps).
    no = _net_open_delta_reg()
    haskey(no["voltage_source"], "vs") && (no["voltage_source"]["vs"]["cost"] = [1.0, 1.0, 1.0])
    od = first(values(no["transformer"]["open_delta_regulator"]))
    od["tap_ratio_min"] = [0.9, 0.9]
    od["tap_ratio_max"] = [1.1, 1.1]
    ro = solve_opf(no; optimizer=Ipopt.Optimizer)
    @test ro["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
    oid = first(keys(no["transformer"]["open_delta_regulator"]))
    aopt = ro["transformer"][oid]["tap_ratio"]
    @test all(0.9 - 1e-6 .<= aopt .<= 1.1 + 1e-6)
end

# ── Passive Ybus decks reused as OPF/PF cases ─────────────────────────────────
# The load-free decks under test/data/ybus/ (authored for the ybus_passive vs
# OpenDSS getYsparse cross-check) also make clean end-to-end solver cases: with
# no PC elements the only flow is the shunt/capacitor and transformer
# magnetizing current, so the feasibility OPF (slack ≈ 0 ⇒ valid power flow) and
# solve_pf must both reproduce OpenDSS's node voltages. These exercise the same
# line-Π / transformer / shunt models the Ybus assembly does, but through the
# full nonlinear solver rather than the linear admittance stamp.
const _YBUS_DIR = joinpath(@__DIR__, "data", "ybus")

# from_dss yields terminals a/b/c/n; OpenDSS AllNodeNames uses .1/.2/.3/.4.
const _FD_NODE = Dict("a" => "1", "b" => "2", "c" => "3", "n" => "4",
                      "n_ref" => "0",
                      "1" => "1", "2" => "2", "3" => "3", "4" => "4")

"""
    _bmopf_volts_fd(net) -> (Dict{String,ComplexF64}, Float64)

Feasibility-OPF voltages for a from_dss network, mapping a/b/c/n → 1/2/3/4 so the
node keys align with OpenDSS `AllNodeNames`. Returns `(volts, slack_A)`.
"""
function _bmopf_volts_fd(net::Dict{String,Any})
    res = solve_feasibility_opf(net; optimizer=Ipopt.Optimizer)
    volts = Dict{String,ComplexF64}()
    for (bid, t_dict) in res["bus"], (t, tv) in t_dict
        volts[bid * "." * _FD_NODE[t]] = tv["vr"] + im * tv["vi"]
    end
    return volts, res["total_slack_magnitude_A"]
end

function _bmopf_volts_pf_fd(net::Dict{String,Any})
    res = solve_pf(net; optimizer=Ipopt.Optimizer)
    volts = Dict{String,ComplexF64}()
    for (bid, t_dict) in res["bus"], (t, tv) in t_dict
        volts[bid * "." * _FD_NODE[t]] = tv["vr"] + im * tv["vi"]
    end
    return volts
end

@testset "PF comparison — passive 3φ line + shunt capacitor (no load)" begin
    path = joinpath(_YBUS_DIR, "passive_line3ph.dss")
    net  = from_dss(path)
    V_ods         = _ods_volts(path)
    V_bm, slack_A = _bmopf_volts_fd(net)

    # No PC elements → the source supplies only the (small) shunt current, so
    # the feasibility slack must still vanish for a valid power flow.
    @test slack_A < 1e-3
    _cmp_volts(V_ods, V_bm; label="passive-line3ph: ")

    # Determined power flow agrees with the feasibility OPF.
    V_pf = _bmopf_volts_pf_fd(net)
    for k in ("lb.1", "lb.2", "lb.3")
        @test isapprox(V_pf[k], V_bm[k]; atol=0.5)
    end
end

@testset "PF comparison — passive Yd transformer (no load)" begin
    path = joinpath(_YBUS_DIR, "passive_yd_xfmr.dss")
    net  = from_dss(path)
    V_ods         = _ods_volts(path)
    V_bm, slack_A = _bmopf_volts_fd(net)

    @test slack_A < 1e-3
    _cmp_volts(V_ods, V_bm; label="passive-yd-xfmr: ")

    # HV wye neutral is grounded through a near-solid reactor (imported as a
    # shunt): its voltage is pinned near zero in both tools.
    @test abs(V_bm["hv.4"]) < 1.0
end
