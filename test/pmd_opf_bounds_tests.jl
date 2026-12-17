# OPF bound-binding optimality tests — validated against PowerModelsDistribution.
#
# Provenance
# ----------
# Companion to pmd_opf_port_tests.jl. Those fixtures pin PMD's published OPF
# objectives for cases whose only active constraints are the power-flow
# equations themselves — the operating bounds (voltage, thermal/current and
# reactive limits) are left slack. These fixtures close that gap (issue #138):
# each is a small DER-hosting network engineered so that the target operating
# bound is active at the optimum — the "non-obvious binding constraints, line
# current limits or voltage restrictions" the issue asks to lock in. Other
# constraints may be active at the same point (a generator dispatch box, or in
# S1 the zero-sequence cap); no case claims a unique or non-degenerate optimum.
#
# The locked-in targets were reproduced independently by exporting the same
# network with `to_pmd` and solving it in PMD's explicit-neutral IVR formulation
# (IVRENPowerModel) — the PMD model whose wye nodal equations,
#   pg = (vr_p - vr_n)·crg + (vi_p - vi_n)·cig,
#   qg = (vi_p - vi_n)·crg - (vr_p - vr_n)·cig,
# are identical to BMOPF's own IVR-EN engine. Agreement between the two
# solvers is digit-exact except where a case comment records a small documented
# convention residual (W1, X1), always within the 1e-2 kW / 1e-2 V lock
# tolerances. As in pmd_opf_port_tests.jl the numbers are hardcoded, so the
# suite needs no PMD/PowerIO dependency at test time.
#
# Modeling notes
# ---------------
#   · Source: a stiff 230 V phase-to-ground wye source at 0/-120/+120°, modeled
#     as an ideal BMOPF voltage source; perfectly-grounded "n" terminal at every
#     bus (ideal return), so phase-to-ground = phase-to-neutral.
#   · A DER is a `generator` at the feeder end. A per-phase linear `cost` ($/kWh;
#     the objective is cost·P/1000 in $/h, see `_add_objective!`)
#     sets the objective direction: cost < 0 maximizes export (A, B, D), cost > 0
#     minimizes local injection (C); pricing the source while the DER is reactive
#     -only drives reactive support to its ceiling (E). The binding-bound optimum
#     is a boundary point, independent of the cost magnitude.
#   · Lines use diagonal R/X linecodes (Ω, length = 1). The bus `v_min`/`v_max`
#     are phase-to-ground magnitude bounds; `i_max` on a linecode/switch is the
#     per-conductor current rating (A); generator `p_min/p_max`, `q_min/q_max`
#     are the per-phase dispatch box (W/var).

@testset "OPF bound-binding — validated against PowerModelsDistribution" begin

    # Stiff source phase-to-ground magnitude.
    V_PH = 230.0

    "Σ over phases of the voltage-source injection, returned in kW and kvar."
    function _source_kw_kvar(res, sid="source")
        vs = res["voltage_source"][sid]
        p = sum(vs[ph]["ps"] for ph in keys(vs))
        q = sum(vs[ph]["qs"] for ph in keys(vs))
        return p / 1000.0, q / 1000.0
    end

    "Σ over phases of a generator's dispatch, returned in kW and kvar."
    function _gen_kw_kvar(res, gid="der")
        g = res["generator"][gid]
        p = sum(g[ph]["pg"] for ph in keys(g))
        q = sum(g[ph]["qg"] for ph in keys(g))
        return p / 1000.0, q / 1000.0
    end

    # ─────────────────────────────────────────────────────────────────────────
    # Case A — voltage UPPER bound binds (PV/DER export hosting limit).
    # A unity-PF DER (q fixed to 0) is paid to export (cost = -1 ⇒ maximize pg).
    # Injecting real power up an R/X = 0.3/0.1 Ω line raises the local voltage;
    # with p_max slack at 100 kW the export is capped by v_max = 235 V, binding
    # on every phase.
    # PMD IVREN target: Σpg = 11.7642 kW, load-bus |U| = v_max, Σps = -11.5136 kW.
    # The fixture lives in test/data/pmd_bounds/A_vmax.json because it doubles
    # as the reproduction pipeline's gate case (ivren_cases.jl refuses to
    # derive new targets unless it reproduces this dispatch) — a single copy
    # keeps the gate and the testset validating the same network.
    # ─────────────────────────────────────────────────────────────────────────
    @testset "A: v_max binds — Σpg=11.7642 kW, |U|=235 V" begin
        net = parse_bmopf(joinpath(@__DIR__, "data", "pmd_bounds", "A_vmax.json"))
        res = solve_opf(net)
        @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
        # binding bound: every load-bus phase sits exactly on v_max
        for ph in ("1","2","3")
            @test res["bus"]["loadbus"][ph]["vm"] ≈ 235.0  atol=1e-2
        end
        pg, qg = _gen_kw_kvar(res)
        @test pg ≈ 11.7642  atol=1e-2
        @test qg ≈ 0.0      atol=1e-2     # unity power factor
        ps, _ = _source_kw_kvar(res)
        @test ps ≈ -11.5136 atol=1e-2     # net export to the grid
    end

    # ─────────────────────────────────────────────────────────────────────────
    # Case B — line CURRENT (thermal) limit binds.
    # Same export incentive, voltage band widened (v_max = 255 V, never reached);
    # the conductor carries a thermal rating i_max = 25 A. The export is capped by
    # ampacity (linecode i_max → PMD branch cm_ub), binding on every phase.
    # PMD IVREN target: Σpg = 17.6243 kW, |I_line| = 25 A.
    # ─────────────────────────────────────────────────────────────────────────
    @testset "B: line i_max binds — Σpg=17.6243 kW, |I|=25 A" begin
        net = parse_bmopf("""
        {"bus":{
            "sourcebus":{"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"]},
            "loadbus":  {"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"],
                         "v_min":[215.0,215.0,215.0],"v_max":[255.0,255.0,255.0]}},
         "voltage_source":{"source":{"bus":"sourcebus","terminal_map":["1","2","3"],
             "v_magnitude":[$(V_PH),$(V_PH),$(V_PH)],"v_angle":[0.0,-2.0943951,2.0943951]}},
         "linecode":{"lc":{"R_series_1_1":0.2,"R_series_2_2":0.2,"R_series_3_3":0.2,
                           "X_series_1_1":0.08,"X_series_2_2":0.08,"X_series_3_3":0.08,
                           "i_max":[25.0,25.0,25.0]}},
         "line":{"l1":{"bus_from":"sourcebus","bus_to":"loadbus",
             "terminal_map_from":["1","2","3"],"terminal_map_to":["1","2","3"],"linecode":"lc","length":1.0}},
         "generator":{"der":{"bus":"loadbus","terminal_map":["1","2","3","n"],"configuration":"WYE",
             "p_min":[0.0,0.0,0.0],"p_max":[100000.0,100000.0,100000.0],
             "q_min":[0.0,0.0,0.0],"q_max":[0.0,0.0,0.0],"cost":[-1.0,-1.0,-1.0]}}}
        """; from_string=true)

        res = solve_opf(net)
        @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
        # binding bound: line current at the thermal rating on every phase
        for ph in ("1","2","3")
            @test res["line"]["l1"][ph]["cm_fr"] ≈ 25.0  atol=1e-2
            @test res["line"]["l1"][ph]["cm_to"] ≈ 25.0  atol=1e-2
        end
        @test res["bus"]["loadbus"]["1"]["vm"] < 255.0   # voltage limit is NOT active
        pg, _ = _gen_kw_kvar(res)
        @test pg ≈ 17.6243  atol=1e-2
    end

    # ─────────────────────────────────────────────────────────────────────────
    # Case C — voltage LOWER bound binds (undervoltage support).
    # A heavy 40 kW/phase load down a high-impedance R/X = 0.6/0.2 Ω feeder would
    # collapse the load-bus voltage below v_min = 218 V if served from the grid
    # alone. A DER with a positive cost (+1 ⇒ minimize own output) injects only as
    # much real power as the floor requires, so |U| rests exactly on v_min.
    # PMD IVREN target: Σpg = 106.958 kW, load-bus |U| = v_min.
    # ─────────────────────────────────────────────────────────────────────────
    @testset "C: v_min binds — Σpg=106.958 kW, |U|=218 V" begin
        net = parse_bmopf("""
        {"bus":{
            "sourcebus":{"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"]},
            "loadbus":  {"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"],
                         "v_min":[218.0,218.0,218.0],"v_max":[245.0,245.0,245.0]}},
         "voltage_source":{"source":{"bus":"sourcebus","terminal_map":["1","2","3"],
             "v_magnitude":[$(V_PH),$(V_PH),$(V_PH)],"v_angle":[0.0,-2.0943951,2.0943951]}},
         "linecode":{"lc":{"R_series_1_1":0.6,"R_series_2_2":0.6,"R_series_3_3":0.6,
                           "X_series_1_1":0.2,"X_series_2_2":0.2,"X_series_3_3":0.2}},
         "line":{"l1":{"bus_from":"sourcebus","bus_to":"loadbus",
             "terminal_map_from":["1","2","3"],"terminal_map_to":["1","2","3"],"linecode":"lc","length":1.0}},
         "load":{"ld":{"bus":"loadbus","terminal_map":["1","2","3","n"],"configuration":"WYE",
             "p_nom":[40000.0,40000.0,40000.0],"q_nom":[0.0,0.0,0.0]}},
         "generator":{"der":{"bus":"loadbus","terminal_map":["1","2","3","n"],"configuration":"WYE",
             "p_min":[0.0,0.0,0.0],"p_max":[100000.0,100000.0,100000.0],
             "q_min":[0.0,0.0,0.0],"q_max":[0.0,0.0,0.0],"cost":[1.0,1.0,1.0]}}}
        """; from_string=true)

        res = solve_opf(net)
        @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
        # binding bound: load-bus voltage held exactly at the v_min floor
        for ph in ("1","2","3")
            @test res["bus"]["loadbus"][ph]["vm"] ≈ 218.0  atol=1e-2
        end
        pg, _ = _gen_kw_kvar(res)
        @test pg ≈ 106.958  atol=1e-2
        @test res["objective"] ≈ 106.957697  atol=1e-3   # cost(+1 /kWh)·Σpg/1000, currency/h
    end

    # ─────────────────────────────────────────────────────────────────────────
    # Case D — SWITCH current limit binds.
    # As Case B, but the rating lives on a closed switch (i_max = 18 A) one bus
    # downstream of the DER. The export is throttled by the switch ampacity
    # (switch i_max → PMD cm_ub), and the zero-impedance closed-switch coupling
    # ties the two bus voltages (U_swbus = U_derbus).
    # PMD IVREN target: Σpg = 12.6142 kW, |I_switch| = 18 A.
    # ─────────────────────────────────────────────────────────────────────────
    @testset "D: switch i_max binds — Σpg=12.6142 kW, |I|=18 A" begin
        net = parse_bmopf("""
        {"bus":{
            "sourcebus":{"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"]},
            "swbus":    {"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"]},
            "derbus":   {"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"],
                         "v_min":[215.0,215.0,215.0],"v_max":[255.0,255.0,255.0]}},
         "voltage_source":{"source":{"bus":"sourcebus","terminal_map":["1","2","3"],
             "v_magnitude":[$(V_PH),$(V_PH),$(V_PH)],"v_angle":[0.0,-2.0943951,2.0943951]}},
         "linecode":{"lc":{"R_series_1_1":0.2,"R_series_2_2":0.2,"R_series_3_3":0.2,
                           "X_series_1_1":0.08,"X_series_2_2":0.08,"X_series_3_3":0.08}},
         "line":{"l1":{"bus_from":"sourcebus","bus_to":"swbus",
             "terminal_map_from":["1","2","3"],"terminal_map_to":["1","2","3"],"linecode":"lc","length":1.0}},
         "switch":{"sw":{"bus_from":"swbus","bus_to":"derbus",
             "terminal_map_from":["1","2","3"],"terminal_map_to":["1","2","3"],
             "open_switch":false,"i_max":[18.0,18.0,18.0]}},
         "generator":{"der":{"bus":"derbus","terminal_map":["1","2","3","n"],"configuration":"WYE",
             "p_min":[0.0,0.0,0.0],"p_max":[100000.0,100000.0,100000.0],
             "q_min":[0.0,0.0,0.0],"q_max":[0.0,0.0,0.0],"cost":[-1.0,-1.0,-1.0]}}}
        """; from_string=true)

        res = solve_opf(net)
        @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
        # binding bound: switch current at its rating on every phase
        for ph in ("1","2","3")
            @test res["switch"]["sw"][ph]["cm"] ≈ 18.0  atol=1e-2
        end
        # closed switch couples the two bus voltages
        for ph in ("1","2","3")
            @test res["bus"]["swbus"][ph]["vm"] ≈ res["bus"]["derbus"][ph]["vm"]  atol=1e-6
        end
        pg, _ = _gen_kw_kvar(res)
        @test pg ≈ 12.6142  atol=1e-2
    end

    # ─────────────────────────────────────────────────────────────────────────
    # Case E — generator REACTIVE bound binds (reactive voltage support).
    # An inductive 18 kW + 15 kvar/phase load pulls the load-bus voltage down a
    # symmetric R/X = 0.2/0.2 Ω feeder. The DER injects no real power (p_max = 0)
    # and provides reactive support; because the priced grid source (+1 $/W)
    # rewards cutting the real losses that reactive injection removes, the DER is
    # driven to its reactive ceiling q_max = 8 kvar/phase.
    # PMD IVREN target: Σqg = 24.0 kvar (8 kvar/phase = q_max), pg ≈ 0,
    # source imports Σps = 59.304 kW.
    # ─────────────────────────────────────────────────────────────────────────
    @testset "E: gen q_max binds — Qg=8 kvar/ph, pg≈0" begin
        net = parse_bmopf("""
        {"bus":{
            "sourcebus":{"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"]},
            "loadbus":  {"terminal_names":["1","2","3","n"],"perfectly_grounded_terminals":["n"],
                         "v_min":[205.0,205.0,205.0],"v_max":[245.0,245.0,245.0]}},
         "voltage_source":{"source":{"bus":"sourcebus","terminal_map":["1","2","3"],
             "v_magnitude":[$(V_PH),$(V_PH),$(V_PH)],"v_angle":[0.0,-2.0943951,2.0943951],
             "cost":[1.0,1.0,1.0]}},
         "linecode":{"lc":{"R_series_1_1":0.2,"R_series_2_2":0.2,"R_series_3_3":0.2,
                           "X_series_1_1":0.2,"X_series_2_2":0.2,"X_series_3_3":0.2}},
         "line":{"l1":{"bus_from":"sourcebus","bus_to":"loadbus",
             "terminal_map_from":["1","2","3"],"terminal_map_to":["1","2","3"],"linecode":"lc","length":1.0}},
         "load":{"ld":{"bus":"loadbus","terminal_map":["1","2","3","n"],"configuration":"WYE",
             "p_nom":[18000.0,18000.0,18000.0],"q_nom":[15000.0,15000.0,15000.0]}},
         "generator":{"der":{"bus":"loadbus","terminal_map":["1","2","3","n"],"configuration":"WYE",
             "p_min":[0.0,0.0,0.0],"p_max":[0.0,0.0,0.0],
             "q_min":[0.0,0.0,0.0],"q_max":[8000.0,8000.0,8000.0]}}}
        """; from_string=true)

        res = solve_opf(net)
        @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
        # binding bound: DER reactive output pinned at q_max on every phase
        for ph in ("1","2","3")
            @test res["generator"]["der"][ph]["qg"] ≈ 8000.0  atol=1.0
            @test res["generator"]["der"][ph]["pg"] ≈ 0.0     atol=1e-2
        end
        pg, qg = _gen_kw_kvar(res)
        @test qg ≈ 24.0  atol=1e-2
        @test pg ≈ 0.0   atol=1e-2
        ps, _ = _source_kw_kvar(res)
        @test ps ≈ 59.304  atol=1e-2     # grid supplies all real power
    end

    # ─────────────────────────────────────────────────────────────────────────
    # Case G1 — phase-to-neutral UPPER bound (vpn_max) binds (#157).
    # Four-wire feeder (explicit neutral conductor, grounded ONLY at the
    # source), two DERs: a three-phase der_m at the mid bus whose reward
    # (cost −3) saturates its 9 kW/phase box, and a SINGLE-PHASE der_e (1–n)
    # at the end bus (cost −1) whose export displaces the neutral until the
    # phase-1 PHASE-TO-NEUTRAL magnitude hits vpn_max = 240 V. The displaced
    # neutral (|Vₙ| ≈ 19.5 V) keeps the phase-to-ground magnitude ~10 V away
    # from the cap, so a phase-to-ground mis-encoding cannot pass.
    # Fixture: test/data/pmd_bounds/G1_vpn_max.json (shared with the
    # reproduction script). PMD IVREN target (flat start, identical digits):
    # der_m Σpg = 27.0 kW, der_e Σpg = 3.3943 kW, |V_pn(buse)| =
    # [240.0, 188.6497, 233.4057] V. Cost-ratio perturbations move the split
    # (der_e at −9 pulls der_m phase 1 off its box): the split responds to the
    # cost under that perturbation. Reproduce with test/scripts/pmd_reproduction/ivren_cases.jl.
    # ─────────────────────────────────────────────────────────────────────────
    @testset "G1: vpn_max binds — der_m 27 kW (box), der_e 3.3943 kW, |Vpn|=240 V" begin
        net = parse_bmopf(joinpath(@__DIR__, "data", "pmd_bounds", "G1_vpn_max.json"))
        res = solve_opf(net)
        @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
        # binding bound: phase-1 pn magnitude at vpn_max, recomputed from the
        # primal (vr/vi differences), never from the constraint expression
        b  = res["bus"]["buse"]
        vn = b["n"]["vr"] + im * b["n"]["vi"]
        vpn = [abs(b[ph]["vr"] + im * b[ph]["vi"] - vn) for ph in ("1", "2", "3")]
        @test vpn[1] ≈ 240.0    atol=1e-2
        @test vpn[2] ≈ 188.6497 atol=1e-2    # strictly inside the cap
        @test vpn[3] ≈ 233.4057 atol=1e-2
        # it is the pn quantity that binds, NOT phase-to-ground
        @test abs(b["1"]["vr"] + im * b["1"]["vi"]) ≈ 229.7744 atol=1e-2
        @test abs(vn) ≈ 19.5308 atol=1e-2
        # two-generator arbitration: der_m saturated, der_e interior
        for ph in ("1", "2", "3")
            @test res["generator"]["der_m"][ph]["pg"] ≈ 9000.0 atol=1.0
        end
        @test res["generator"]["der_e"]["1"]["pg"] ≈ 3394.3 atol=10.0
        @test res["objective"] ≈ -84.3943 atol=1e-3   # (−3·27 − 1·3.3943) $/h
    end

    # ─────────────────────────────────────────────────────────────────────────
    # Controls for G1: what the fixture rejects. The plausible wrong reading
    # of vpn_max is a phase-to-ground cap, which is what a three-wire model or
    # a grounded-neutral fixture would impose. Two re-solves of the same
    # feeder show that the reading matters here:
    #   · without the limit, der_e exports more and the phase-to-neutral
    #     voltage rises past 240 V, so the limit is active, not merely met;
    #   · with a 240 V phase-to-ground cap in its place, phase-to-ground binds
    #     and the phase-to-neutral voltage ends far above 240 V, at a different
    #     dispatch, so an encoding that measured phase-to-ground would fail G1.
    # The margins are chosen far outside the 0.01 V / 0.01 kW lock tolerance
    # of G1; the control asserts only directions and margins, not values.
    # ─────────────────────────────────────────────────────────────────────────
    @testset "G1 control: no limit, or a phase-to-ground cap, moves the optimum" begin
        G1_LOCK_V = 1e-2         # V: the lock tolerance of G1
        G1_MARGIN_V = 5.0        # far outside the 0.01 V lock tolerance
        G1_MARGIN_W = 1000.0     # far outside the 10 W lock tolerance
        target_der_e_W = 3394.3  # the G1 target, reproduced in PMD
        vpn_max = 240.0
        load(case) = parse_bmopf(joinpath(@__DIR__, "data", "pmd_bounds", "$case.json"))
        function measure(res)
            b = res["bus"]["buse"]
            vn = b["n"]["vr"] + im * b["n"]["vi"]
            v1 = b["1"]["vr"] + im * b["1"]["vi"]
            return (vpn=abs(v1 - vn), vpg=abs(v1), der_e=res["generator"]["der_e"]["1"]["pg"])
        end

        free = load("G1_vpn_max")
        delete!(free["bus"]["buse"], "vpn_max")
        res = solve_opf(free)
        @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
        m = measure(res)
        @test m.vpn > vpn_max + G1_MARGIN_V
        @test m.der_e > target_der_e_W + G1_MARGIN_W

        to_ground = load("G1_vpn_max")
        delete!(to_ground["bus"]["buse"], "vpn_max")
        to_ground["bus"]["buse"]["v_max"] = fill(vpn_max, 3)
        res = solve_opf(to_ground)
        @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
        m = measure(res)
        @test m.vpg ≈ vpn_max atol = G1_LOCK_V   # the substituted cap binds
        @test m.vpn > vpn_max + G1_MARGIN_V
        @test abs(m.der_e - target_der_e_W) > G1_MARGIN_W
    end

    # ─────────────────────────────────────────────────────────────────────────
    # Case G2 — phase-to-neutral LOWER bound (vpn_min) binds (#157).
    # Mirror of Case C in the pn quantity: the same four-wire two-DER feeder,
    # phase-2-heavy loads (busm [5,9,4] kW, buse [2,12,2] kW) sag the end-bus
    # pn voltages; positive costs make generation a last resort, so the
    # vpn_min = 218 V floor is what forces support. The cheap SINGLE-PHASE
    # der_e (2–n, +1) saturates its 4 kW box; the dear three-phase der_m (+3)
    # covers the remainder — dispatching per phase until every pn magnitude
    # lands exactly on the floor (no overshoot: floors bind on all three).
    # The displaced neutral keeps |V_pg| up to 0.30 V off the floor (30× the
    # assert tolerance), so a phase-to-ground mis-encoding cannot pass.
    # Fixture: test/data/pmd_bounds/G2_vpn_min.json. PMD IVREN target (flat
    # start, identical digits): der_m Σpg = 23.7793 kW ([2.3358, 19.8182,
    # 1.6253]), der_e Σpg = 4.0 kW. A der_e ×9 cost perturbation flips the
    # split (der_m → 34.03 kW): the split responds to the cost.
    # Reproduce with test/scripts/pmd_reproduction/ivren_cases.jl.
    # ─────────────────────────────────────────────────────────────────────────
    @testset "G2: vpn_min binds — der_e 4 kW (box), der_m 23.7793 kW, |Vpn|=218 V" begin
        net = parse_bmopf(joinpath(@__DIR__, "data", "pmd_bounds", "G2_vpn_min.json"))
        res = solve_opf(net)
        @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
        b  = res["bus"]["buse"]
        vn = b["n"]["vr"] + im * b["n"]["vi"]
        # binding bound: every pn magnitude held exactly at the vpn_min floor,
        # recomputed from the primal
        for (k, ph) in enumerate(("1", "2", "3"))
            @test abs(b[ph]["vr"] + im * b[ph]["vi"] - vn) ≈ 218.0 atol=1e-2
        end
        # the pn quantity binds, NOT phase-to-ground
        @test abs(b["1"]["vr"] + im * b["1"]["vi"]) ≈ 217.6962 atol=1e-2
        @test abs(vn) ≈ 0.3131 atol=1e-2
        # two-generator arbitration: cheap der_e saturated, dear der_m interior
        @test res["generator"]["der_e"]["2"]["pg"] ≈ 4000.0 atol=1.0
        for (ph, pg) in (("1", 2335.8), ("2", 19818.2), ("3", 1625.3))
            @test res["generator"]["der_m"][ph]["pg"] ≈ pg atol=10.0
        end
        @test res["objective"] ≈ 75.3379 atol=1e-3   # (3·23.7793 + 1·4) $/h
    end

    # ─────────────────────────────────────────────────────────────────────────
    # Case F — NEUTRAL voltage upper bound (vn_max) binds (#157).
    # Same four-wire feeder, near-balanced loads (so the baseline neutral
    # displacement stays well under the cap). Two SINGLE-PHASE exporters sit on
    # different phases of the end bus (der_e on 1–n at −1, der_m on 3–n at −3):
    # each unit's export displaces the ungrounded end-bus neutral in a
    # different complex direction, so |Vₙ| ≤ vn_max = 6 V is a shared 2-D disc
    # budget whose curved boundary arbitrates the two units continuously —
    # both land interior with the cap exactly active. Cost-ratio perturbations
    # slide the split along the boundary (×9 on either unit moves both
    # dispatches): the split responds to the cost.
    # Fixture: test/data/pmd_bounds/F_vn_max.json. PMD IVREN target (flat
    # start, identical digits): der_e = 0.4008 kW, der_m = 0.5809 kW,
    # |Vₙ(buse)| = 6.0 V, |Vₙ(busm)| = 3.577 V (strictly inside — the bound is
    # per-bus). Reproduce with test/scripts/pmd_reproduction/ivren_cases.jl.
    # ─────────────────────────────────────────────────────────────────────────
    @testset "F: vn_max binds — |Vn|=6 V, der_e 0.4008 kW, der_m 0.5809 kW" begin
        net = parse_bmopf(joinpath(@__DIR__, "data", "pmd_bounds", "F_vn_max.json"))
        res = solve_opf(net)
        @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
        # binding bound: the neutral-to-ground magnitude at the cap, recomputed
        # from the primal as √(vrₙ² + viₙ²)
        bn = res["bus"]["buse"]["n"]
        @test abs(bn["vr"] + im * bn["vi"]) ≈ 6.0 atol=1e-2
        # the un-capped mid-bus neutral sits strictly inside
        mn = res["bus"]["busm"]["n"]
        @test abs(mn["vr"] + im * mn["vi"]) ≈ 3.577 atol=1e-2
        # phase-to-ground magnitudes are nowhere near the cap or the guards
        for (ph, vm) in (("1", 200.0687), ("2", 195.2269), ("3", 203.0483))
            b = res["bus"]["buse"][ph]
            @test abs(b["vr"] + im * b["vi"]) ≈ vm atol=1e-2
        end
        # two-generator arbitration on the shared disc budget
        @test res["generator"]["der_e"]["1"]["pg"] ≈ 400.8 atol=10.0
        @test res["generator"]["der_m"]["3"]["pg"] ≈ 580.9 atol=10.0
        @test res["objective"] ≈ -2.1435 atol=1e-3   # (−3·0.5809 − 1·0.4008) $/h
    end

    # ─────────────────────────────────────────────────────────────────────────
    # Case H1 — phase-to-phase UPPER bound (vpp_max) binds (#157).
    # Three-wire grounded feeder (A–E style), vpp_max = 405 V on the end bus
    # only. The three-phase der_m (−3) saturates its 9 kW/phase box; the
    # SINGLE-PHASE der_e (1–n, −1) raises phase 1 until the (1,2) pair spread
    # hits the cap. Because only one unit phase is free, the pairs cannot
    # equalize: (1,2) binds at exactly 405 V while (1,3)/(2,3) stay strictly
    # inside (403.2 / 373.1 V) and the phase magnitudes are wildly unequal
    # (248.6 / 210.7 / 222.5 V — far from 405/√3 ≈ 233.8), so a √3-scaled
    # per-phase mis-encoding cannot pass. The unbounded MID bus even carries
    # pair spreads above 405 V (406.05), proving the bound is per-bus.
    # Fixture: test/data/pmd_bounds/H1_vpp_max.json. PMD IVREN target (flat
    # start, identical digits): der_m Σpg = 27.0 kW, der_e = 9.2675 kW. A
    # der_e ×9 cost perturbation pulls der_m off its box (15.59 / 15.06 kW).
    # Reproduce with test/scripts/pmd_reproduction/ivren_cases.jl.
    # ─────────────────────────────────────────────────────────────────────────
    @testset "H1: vpp_max binds — pair (1,2) at 405 V, der_m 27 kW, der_e 9.2675 kW" begin
        net = parse_bmopf(joinpath(@__DIR__, "data", "pmd_bounds", "H1_vpp_max.json"))
        res = solve_opf(net)
        @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
        b = res["bus"]["buse"]
        v = [b[ph]["vr"] + im * b[ph]["vi"] for ph in ("1", "2", "3")]
        # binding bound: pair (1,2) spread at vpp_max, recomputed from the
        # primal; the other pairs strictly inside
        @test abs(v[1] - v[2]) ≈ 405.0    atol=1e-2
        @test abs(v[1] - v[3]) ≈ 403.2167 atol=1e-2
        @test abs(v[2] - v[3]) ≈ 373.1262 atol=1e-2
        # phase magnitudes are far from 405/√3 — a per-phase mis-encoding fails
        for (ph, vm) in (("1", 248.6102), ("2", 210.6816), ("3", 222.5378))
            @test abs(b[ph]["vr"] + im * b[ph]["vi"]) ≈ vm atol=1e-2
        end
        # the unbounded mid bus carries a pair spread ABOVE the cap
        bm = res["bus"]["busm"]
        vm13 = abs(bm["1"]["vr"] + im * bm["1"]["vi"] - bm["3"]["vr"] - im * bm["3"]["vi"])
        @test vm13 ≈ 406.0473 atol=1e-2
        @test vm13 > 405.0
        # two-generator arbitration: der_m saturated, der_e interior
        for ph in ("1", "2", "3")
            @test res["generator"]["der_m"][ph]["pg"] ≈ 9000.0 atol=1.0
        end
        @test res["generator"]["der_e"]["1"]["pg"] ≈ 9267.5 atol=10.0
        @test res["objective"] ≈ -90.2675 atol=1e-3   # (−3·27 − 1·9.2675) $/h
    end

    # ─────────────────────────────────────────────────────────────────────────
    # Case H2 — phase-to-phase LOWER bound (vpp_min) binds (#157).
    # Same three-wire feeder, per-pair floors [395, 375, 375] V on the end bus
    # (BMOPF's vpp_min is per-pair — the non-uniform floors travel to PMD as
    # explicit vm_pair_lb tuples, the exact per-pair semantics). Heavy loads
    # sag the spreads; positive costs make support a last resort. The cheap
    # der_e (+1) saturates phases 1–2 of its 5 kW box, the dear der_m (+3)
    # covers the remainder: pairs (1,2) and (2,3) land exactly on their
    # different floors while (1,3) stays slack at 385.86 V, and the phase
    # magnitudes are visibly unequal — a √3-scaled per-phase mis-encoding
    # cannot produce two different binding pair values at once.
    # Fixture: test/data/pmd_bounds/H2_vpp_min.json. PMD IVREN target (flat
    # start, identical digits): der_e Σpg = 12.4209 kW, der_m Σpg = 11.0412 kW.
    # A der_e ×9 perturbation flips the order (der_m → 33.62 kW, der_e → 0).
    # Reproduce with test/scripts/pmd_reproduction/ivren_cases.jl.
    # ─────────────────────────────────────────────────────────────────────────
    @testset "H2: vpp_min binds — pairs at 395/375 V, der_e 12.4209 kW, der_m 11.0412 kW" begin
        net = parse_bmopf(joinpath(@__DIR__, "data", "pmd_bounds", "H2_vpp_min.json"))
        res = solve_opf(net)
        @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
        b = res["bus"]["buse"]
        v = [b[ph]["vr"] + im * b[ph]["vi"] for ph in ("1", "2", "3")]
        # binding bounds: two pairs on their (different) floors, one slack —
        # recomputed from the primal
        @test abs(v[1] - v[2]) ≈ 395.0    atol=1e-2
        @test abs(v[1] - v[3]) ≈ 385.8594 atol=1e-2   # strictly inside
        @test abs(v[2] - v[3]) ≈ 375.0    atol=1e-2
        # unequal phase magnitudes — not a per-phase bound in disguise
        for (ph, vm) in (("1", 234.7999), ("2", 217.5709), ("3", 214.8865))
            @test abs(b[ph]["vr"] + im * b[ph]["vi"]) ≈ vm atol=1e-2
        end
        # two-generator arbitration: der_e box-saturated on phases 1–2,
        # der_m interior (phase 3 at its 0 floor)
        @test res["generator"]["der_e"]["1"]["pg"] ≈ 5000.0 atol=1.0
        @test res["generator"]["der_e"]["2"]["pg"] ≈ 5000.0 atol=1.0
        @test res["generator"]["der_e"]["3"]["pg"] ≈ 2420.8 atol=10.0
        @test res["generator"]["der_m"]["1"]["pg"] ≈ 8821.7 atol=10.0
        @test res["generator"]["der_m"]["2"]["pg"] ≈ 2219.6 atol=10.0
        @test res["generator"]["der_m"]["3"]["pg"] ≈ 0.0    atol=1.0
        @test res["objective"] ≈ 45.5445 atol=1e-3   # (3·11.0412 + 1·12.4209) $/h
    end

    # ─────────────────────────────────────────────────────────────────────────
    # Case W1 — line current limit WITH a line shunt binds (#138).
    # Case-B companion: the bounded line l1 carries a FROM-side-only capacitive
    # π-shunt (B_from = 0.02 S/phase on the linecode, which also carries the
    # i_max = 25 A rating). Both engines bound the TOTAL current at each end,
    # so the shunt asymmetry shows in the primal: the from-side magnitude sits
    # exactly at 25 A while the to-side (= series current here, b_to = 0) is
    # strictly below at 24.6235 A — a series-current-only mis-encoding would
    # push the from-side total above the cap and fail. Both DERs export
    # through l1: der_m (−3) saturates its 8 kW/phase box, der_e (−1) takes
    # the remaining line headroom.
    # Fixture: test/data/pmd_bounds/W1_imax_shunt.json. PMD IVREN target (flat
    # start; eng shunts are nF-style, see the reproduction helper): der_m
    # Σpg = 24.0 kW, der_e Σpg = 8.5463 kW (PMD 8.5491, within the 1e-2 kW
    # lock tolerance). A der_e ×9 perturbation flips the order completely
    # (der_e 33.87 kW, der_m 0). Reproduce with
    # test/scripts/pmd_reproduction/ivren_cases.jl.
    # ─────────────────────────────────────────────────────────────────────────
    @testset "W1: line i_max with shunt binds — |I_fr|=25 A, der_m 24 kW, der_e 8.5463 kW" begin
        net = parse_bmopf(joinpath(@__DIR__, "data", "pmd_bounds", "W1_imax_shunt.json"))
        res = solve_opf(net)
        @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
        # binding bound: TOTAL from-side current at the rating on every
        # conductor, recomputed from the primal cr/ci; the to-side strictly
        # below — the from-side shunt's contribution
        for c in ("1", "2", "3")
            ln = res["line"]["l1"][c]
            @test hypot(ln["cr_fr"], ln["ci_fr"]) ≈ 25.0     atol=1e-2
            @test hypot(ln["cr_to"], ln["ci_to"]) ≈ 24.6235  atol=1e-2
        end
        # voltages nowhere near their guards
        for bid_vm in (("busm", 237.3733), ("buse", 238.4409))
            bid, vm = bid_vm
            for ph in ("1", "2", "3")
                b = res["bus"][bid][ph]
                @test abs(b["vr"] + im * b["vi"]) ≈ vm atol=1e-2
            end
        end
        # two-generator arbitration on the shared line headroom
        for ph in ("1", "2", "3")
            @test res["generator"]["der_m"][ph]["pg"] ≈ 8000.0 atol=1.0
            @test res["generator"]["der_e"][ph]["pg"] ≈ 2848.8 atol=10.0
        end
        @test res["objective"] ≈ -80.5463 atol=1e-3   # (−3·24 − 1·8.5463) $/h
    end

    # ─────────────────────────────────────────────────────────────────────────
    # W1 reconstruction: the current at each end of l1, rebuilt from the solved
    # terminal voltages and the fixture's own impedance and shunt data, by a
    # route independent of the line constraints. The from-end current,
    # series current plus the from-side shunt current, sits at the 25 A
    # rating; the series current alone is below it. A limit applied to the
    # series current, or at the end without the shunt, would therefore not
    # bind here, and the optimum would differ.
    # ─────────────────────────────────────────────────────────────────────────
    @testset "W1 reconstruction: end currents from voltages, impedance and shunt" begin
        W1_LOCK_A = 1e-2           # A: the lock tolerance of W1
        W1_SEPARATION_A = 0.1      # A: ten times the lock tolerance
        net = parse_bmopf(joinpath(@__DIR__, "data", "pmd_bounds", "W1_imax_shunt.json"))
        res = solve_opf(net)
        @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
        line = net["line"]["l1"]
        code = net["linecode"][line["linecode"]]
        len = line["length"]
        voltage(bus, t) = res["bus"][bus][t]["vr"] + im * res["bus"][bus][t]["vi"]
        for (k, t) in enumerate(line["terminal_map_from"])
            z = (code["R_series_$(k)_$(k)"] + im * code["X_series_$(k)_$(k)"]) * len
            y_from = im * code["B_from_$(k)_$(k)"] * len
            v_from = voltage(line["bus_from"], t)
            v_to = voltage(line["bus_to"], line["terminal_map_to"][k])
            i_series = (v_from - v_to) / z
            i_from = i_series + y_from * v_from
            # the rating binds on the total from-end current
            @test abs(i_from) ≈ code["i_max"][k] atol = W1_LOCK_A
            # the series current, the to-end current here, is clearly below it
            @test abs(i_series) < code["i_max"][k] - W1_SEPARATION_A
            # the engine reports the same currents as the reconstruction
            reported = res["line"]["l1"][t]
            @test hypot(reported["cr_fr"], reported["ci_fr"]) ≈ abs(i_from) atol = W1_LOCK_A
            @test hypot(reported["cr_to"], reported["ci_to"]) ≈ abs(i_series) atol = W1_LOCK_A
        end
    end

    # ─────────────────────────────────────────────────────────────────────────
    # W1 control: the rating applied to the series current only. The same
    # physical network is built with the from-side line shunt moved to a bus
    # shunt at the same bus, so the network equations are unchanged but the
    # line's i_max now bounds the series current alone. That is the wrong
    # reading W1 is built against, and it lands elsewhere: the series current
    # rises to the rating, the total from-end current exceeds it, and der_e
    # exports more. Margins are ten times the W1 lock tolerances.
    # ─────────────────────────────────────────────────────────────────────────
    @testset "W1 control: rating on the series current only" begin
        W1_LOCK_A = 1e-2          # A: the lock tolerance of W1
        W1_SEPARATION_A = 0.1     # A: ten times the lock tolerance
        W1_SEPARATION_KW = 0.1    # kW: ten times the 0.01 kW dispatch lock
        target_der_e_kW = 8.5463  # the W1 target
        net = parse_bmopf(joinpath(@__DIR__, "data", "pmd_bounds", "W1_imax_shunt.json"))
        line = net["line"]["l1"]
        code = net["linecode"][line["linecode"]]
        b_from = [code["B_from_$(k)_$(k)"] for k in 1:3]
        for k in 1:3
            delete!(code, "B_from_$(k)_$(k)")
        end
        shunt = Dict{String,Any}("bus" => line["bus_from"], "terminal_map" => line["terminal_map_from"])
        for k in 1:3
            shunt["G_$(k)_$(k)"] = 0.0
            shunt["B_$(k)_$(k)"] = b_from[k] * line["length"]
        end
        net["shunt"] = Dict{String,Any}("l1_from_shunt" => shunt)
        res = solve_opf(net)
        @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
        voltage(bus, t) = res["bus"][bus][t]["vr"] + im * res["bus"][bus][t]["vi"]
        for (k, t) in enumerate(line["terminal_map_from"])
            series = res["line"]["l1"][t]
            i_series = series["cr_fr"] + im * series["ci_fr"]
            i_total = i_series + im * b_from[k] * line["length"] * voltage(line["bus_from"], t)
            @test abs(i_series) ≈ code["i_max"][k] atol = W1_LOCK_A
            @test abs(i_total) > code["i_max"][k] + W1_SEPARATION_A
        end
        der_e_kW = sum(res["generator"]["der_e"][ph]["pg"] for ph in ("1", "2", "3")) / 1000
        @test der_e_kW > target_der_e_kW + W1_SEPARATION_KW
    end

    # ─────────────────────────────────────────────────────────────────────────
    # Case X1 — transformer nameplate power (s_rating) binds (#138).
    # Three single-phase 1:1 isolation transformers (10 kVA each) connect the
    # mid and end buses — the single-phase subtype makes BMOPF's per-coil cap
    # and PMD's per-transformer total cap the SAME quantity, so the encodings
    # align for any dispatch. Both DERs sit behind the transformers: the
    # single-phase der_e (−3) outbids der_m (−1) for phase 1's nameplate
    # headroom (der_m phase 1 lands on its 0 floor), and der_m fills phases
    # 2–3 to their nameplates. r_series is kept small (0.002 Ω/winding) so the
    # coil-vs-terminal measurement conventions of the two engines agree well
    # inside the lock tolerance.
    # Fixture: test/data/pmd_bounds/X1_srating.json. PMD IVREN target via a
    # custom builder that restores the constraint_mc_transformer_thermal_limit
    # call PMD ships commented out (flat start): der_e = 12.0005 kW, der_m =
    # 24.0010 kW, |V(buse)| = 239.9965 V — within 5 W / 5 mV of the BMOPF
    # values asserted below. Reproduce with
    # test/scripts/pmd_reproduction/ivren_cases.jl.
    # ─────────────────────────────────────────────────────────────────────────
    @testset "X1: s_rating binds — 10 kVA/phase, der_e 12.0048 kW, der_m 24.0095 kW" begin
        net = parse_bmopf(joinpath(@__DIR__, "data", "pmd_bounds", "X1_srating.json"))
        res = solve_opf(net)
        @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
        # binding bound: every transformer's from-winding coil |S| at the
        # nameplate — independently recomputed as |V_bus|·|I_winding| (coarse:
        # the series drop separates coil and terminal by a few VA), and the
        # reported coil s at s_max exactly
        for t in ("tx1", "tx2", "tx3")
            fr = res["transformer"][t]["fr"]["1"]
            ph = t == "tx1" ? "1" : t == "tx2" ? "2" : "3"
            bm = res["bus"]["busm"][ph]
            vm = abs(bm["vr"] + im * bm["vi"])
            @test vm * hypot(fr["cr"], fr["ci"]) ≈ 10000.0 atol=10.0
            @test fr["s"] ≈ 10000.0 atol=1e-2
            @test fr["s_max"] == 10000.0
        end
        # end-bus voltage well inside its guards
        for ph in ("1", "2", "3")
            b = res["bus"]["buse"][ph]
            @test abs(b["vr"] + im * b["vi"]) ≈ 240.0016 atol=1e-2
        end
        # two-generator arbitration on phase 1's nameplate headroom
        @test res["generator"]["der_e"]["1"]["pg"] ≈ 12004.8 atol=10.0
        @test res["generator"]["der_m"]["1"]["pg"] ≈ 0.0     atol=1.0
        @test res["generator"]["der_m"]["2"]["pg"] ≈ 12004.8 atol=10.0
        @test res["generator"]["der_m"]["3"]["pg"] ≈ 12004.8 atol=10.0
        @test res["objective"] ≈ -60.0239 atol=1e-3   # (−3·12.0048 − 1·24.0095) $/h
    end

    # ─────────────────────────────────────────────────────────────────────────
    # Case D1 — branch ANGLE-DIFFERENCE bound (va_diff_*) binds (#138, and
    # closes the branch-angle row of the limit inventory).
    # Three-wire grounded feeder with reactive lines (X/R = 7); export swings
    # the source-line angle until Δθ = θ_from − θ_to hits va_diff_min =
    # −0.03 rad (−1.7189°) on every phase — the export direction makes the
    # LOWER bound the active side, pinning the sign convention. der_m (−3)
    # saturates its 6 kW/phase box; der_e (−1) takes the remaining angle
    # budget. The mid line's angle (−0.207°) sits far inside its own default
    # band, showing the bound is per-branch. The recompute uses atan2 of the
    # complex voltage ratio — independent of the cross/dot-product encoding.
    # Fixture: test/data/pmd_bounds/D1_va_diff.json. PMD reference is the
    # THREE-WIRE IVRUPowerModel (stock build; PMD's explicit-neutral models
    # implement no angle-difference constraint), Kron-reduced — the grounded
    # fixture makes the models coincide. Targets (flat start, identical
    # digits): der_m Σpg = 18.0 kW, der_e Σpg = 7.6528 kW. A der_e ×9
    # perturbation flips the split completely (25.63 / 0 kW). Reproduce with
    # test/scripts/pmd_reproduction/ivru_angle.jl.
    # ─────────────────────────────────────────────────────────────────────────
    @testset "D1: branch va_diff binds — Δθ(l1) = −1.7189°, der_m 18 kW, der_e 7.6528 kW" begin
        net = parse_bmopf(joinpath(@__DIR__, "data", "pmd_bounds", "D1_va_diff.json"))
        res = solve_opf(net)
        @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
        dtheta(b1, b2, ph) = angle(
            (res["bus"][b1][ph]["vr"] + im * res["bus"][b1][ph]["vi"]) /
            (res["bus"][b2][ph]["vr"] + im * res["bus"][b2][ph]["vi"]))
        for ph in ("1", "2", "3")
            # binding bound: the l1 angle difference at va_diff_min, recomputed
            # from the primal via atan2 — the export direction makes it the
            # LOWER side (θ_from − θ_to < 0)
            @test dtheta("sourcebus", "busm", ph) ≈ -0.03 atol=1e-4
            # the unbounded mid line sits far inside
            @test dtheta("busm", "buse", ph) ≈ deg2rad(-0.2072) atol=1e-4
        end
        # two-generator arbitration on the shared angle budget
        for ph in ("1", "2", "3")
            @test res["generator"]["der_m"][ph]["pg"] ≈ 6000.0 atol=1.0
        end
        pg_e = sum(res["generator"]["der_e"][ph]["pg"] for ph in ("1", "2", "3"))
        @test pg_e ≈ 7652.8 atol=10.0
        @test res["objective"] ≈ -61.6528 atol=1e-3   # (−3·18 − 1·7.6528) $/h
    end

    # Independent Fortescue expansion shared by the sequence cases S1–S3 —
    # the same /3-normalized convention PMD's ACP constraints use.
    _seq(vs) = ((vs[1] + vs[2] + vs[3]) / 3,
                (vs[1] + cis(2π/3) * vs[2] + cis(-2π/3) * vs[3]) / 3,
                (vs[1] + cis(-2π/3) * vs[2] + cis(2π/3) * vs[3]) / 3)
    _phasors(res, bid) = [res["bus"][bid][ph]["vr"] + im * res["bus"][bid][ph]["vi"]
                          for ph in ("1", "2", "3")]

    # ─────────────────────────────────────────────────────────────────────────
    # Case S1 — POSITIVE-sequence upper bound (vpos_max) binds (#157).
    # Cross-validated against PMD's ACP sequence constraints — which exist
    # only for the three-wire ACP formulation and are wired into no shipped
    # PMD problem (their template is additionally stale in v0.16), so the
    # reference is ACPUPowerModel plus a custom builder calling the
    # constraint functions directly. Definitions align (/3 Fortescue,
    # squared magnitudes). Two three-phase DERs export until the collective
    # voltage rise hits |V₊| = vpos_max = 236 V; tight vneg/vzero side-caps
    # (4 V) stop the optimizer exploiting per-phase freedom, T10-style —
    # vzero also binds, vneg stays strictly inside (3.9685 V), and the phase
    # magnitudes are unequal (238.3/241.1/228.6 V), so |V₊| is genuinely the
    # constrained quantity, not a per-phase cap.
    # Fixture: test/data/pmd_bounds/S1_vpos_max.json. PMD ACP target (flat
    # start, identical digits): der_m Σpg = 18.0 kW (box), der_e Σpg =
    # 13.2433 kW. A der_e ×9 perturbation flips the split completely.
    # Reproduce with test/scripts/pmd_reproduction/acp_sequence.jl.
    # ─────────────────────────────────────────────────────────────────────────
    @testset "S1: vpos_max binds — |V₊|=236 V, der_m 18 kW, der_e 13.2433 kW" begin
        # A spread well below the observed 12.5 V and well above solver noise.
        S1_PHASE_SPREAD_MIN = 5.0
        net = parse_bmopf(joinpath(@__DIR__, "data", "pmd_bounds", "S1_vpos_max.json"))
        res = solve_opf(net)
        @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
        v0, vp, vn = _seq(_phasors(res, "buse"))
        @test abs(vp) ≈ 236.0   atol=1e-2    # binding
        @test abs(v0) ≈ 4.0     atol=1e-2    # side-cap binding
        @test abs(vn) ≈ 3.9685  atol=1e-2    # strictly inside its 4 V cap
        # Unequal phase magnitudes: |V₊| is not a per-phase bound in disguise.
        # With |V₊| and |V₀| at their caps, the magnitudes are only weakly
        # determined (they move by about 0.01 V with the barrier strategy at an
        # unchanged objective), so the test bounds their spread, about 12.5 V,
        # instead of pinning values: three magnitudes within 1 V of each other
        # would make |V₊| ≈ the common phase magnitude.
        vms = [abs(res["bus"]["buse"][ph]["vr"] + im * res["bus"]["buse"][ph]["vi"])
               for ph in ("1", "2", "3")]
        @test maximum(vms) - minimum(vms) > S1_PHASE_SPREAD_MIN
        for ph in ("1", "2", "3")
            @test res["generator"]["der_m"][ph]["pg"] ≈ 6000.0 atol=1.0
        end
        pg_e = sum(res["generator"]["der_e"][ph]["pg"] for ph in ("1", "2", "3"))
        @test pg_e ≈ 13243.3 atol=10.0
        @test res["objective"] ≈ -67.2433 atol=1e-3   # (−3·18 − 1·13.2433) $/h
    end

    # ─────────────────────────────────────────────────────────────────────────
    # Case S2 — NEGATIVE-sequence upper bound (vneg_max) binds (#157).
    # Two SINGLE-PHASE exporters on different phases (der_e on 1, der_m on 3)
    # of the end bus create negative-sequence voltage in different complex
    # directions: |V₋| ≤ 3 V is a shared 2-D disc budget (the F-case pattern
    # in sequence space) whose curved boundary arbitrates both units. The
    # un-capped |V₀| lands nearby but free (2.9818 V), the mid-bus |V₋|
    # (1.5185 V) shows the bound is per-bus.
    # Fixture: test/data/pmd_bounds/S2_vneg_max.json. PMD ACP target (flat
    # start, identical digits — phase_project off so the units keep their
    # phase identity): der_m = 3.4101 kW, der_e = 2.4158 kW; a der_e ×9
    # perturbation mirrors the split. Reproduce with
    # test/scripts/pmd_reproduction/acp_sequence.jl.
    # ─────────────────────────────────────────────────────────────────────────
    @testset "S2: vneg_max binds — |V₋|=3 V, der_m 3.4101 kW, der_e 2.4158 kW" begin
        net = parse_bmopf(joinpath(@__DIR__, "data", "pmd_bounds", "S2_vneg_max.json"))
        res = solve_opf(net)
        @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
        v0, vp, vn = _seq(_phasors(res, "buse"))
        @test abs(vn) ≈ 3.0     atol=1e-2    # binding
        @test abs(v0) ≈ 2.9818  atol=1e-2    # un-capped, strictly off 3.0
        @test abs(vp) ≈ 221.6653 atol=1e-2
        # the un-capped mid bus sits well inside
        v0m, vpm, vnm = _seq(_phasors(res, "busm"))
        @test abs(vnm) ≈ 1.5185 atol=1e-2
        @test res["generator"]["der_m"]["3"]["pg"] ≈ 3410.1 atol=10.0
        @test res["generator"]["der_e"]["1"]["pg"] ≈ 2415.8 atol=10.0
        @test res["objective"] ≈ -12.6461 atol=1e-3   # (−3·3.4101 − 1·2.4158) $/h
    end

    # ─────────────────────────────────────────────────────────────────────────
    # Case S3 — ZERO-sequence upper bound (vzero_max) binds (#157).
    # Mirror of S2 with the cap on |V₀| ≤ 3 V instead: the same two
    # single-phase exporters drive the common-mode component onto its disc
    # boundary. The un-capped |V₋| (3.0193 V) lands ABOVE the |V₀| cap —
    # direct evidence the two components are distinct quantities and the
    # right one is constrained.
    # Fixture: test/data/pmd_bounds/S3_vzero_max.json. PMD ACP target (flat
    # start, identical digits): der_m = 3.4467 kW, der_e = 2.3883 kW.
    # Reproduce with test/scripts/pmd_reproduction/acp_sequence.jl.
    # ─────────────────────────────────────────────────────────────────────────
    @testset "S3: vzero_max binds — |V₀|=3 V, der_m 3.4467 kW, der_e 2.3883 kW" begin
        net = parse_bmopf(joinpath(@__DIR__, "data", "pmd_bounds", "S3_vzero_max.json"))
        res = solve_opf(net)
        @test res["termination_status"] in ("LOCALLY_SOLVED", "OPTIMAL")
        v0, vp, vn = _seq(_phasors(res, "buse"))
        @test abs(v0) ≈ 3.0     atol=1e-2    # binding
        @test abs(vn) ≈ 3.0193  atol=1e-2    # un-capped — sits ABOVE the V₀ cap
        @test abs(vn) > 3.0
        @test abs(vp) ≈ 221.6728 atol=1e-2
        @test res["generator"]["der_m"]["3"]["pg"] ≈ 3446.7 atol=10.0
        @test res["generator"]["der_e"]["1"]["pg"] ≈ 2388.3 atol=10.0
        @test res["objective"] ≈ -12.7284 atol=1e-3   # (−3·3.4467 − 1·2.3883) $/h
    end
end