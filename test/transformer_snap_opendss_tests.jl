# The primitive admittance of transformers snapped to reference units against
# OpenDSS's Transformer YPrim. Included from runtests.jl when OpenDSSDirect
# loads; transformer_snap_tests.jl defines the helpers and unit ids.

using Test
using LinearAlgebra
using OpenDSSDirect
using BMOPFTools

@testset "Snapped transformer Yprim matches OpenDSS" begin
    # Decks written from the published values with OpenDSS's own conventions:
    # per-winding %r on the winding's kVA, xhl the full reactance, %noloadloss
    # = 100·P0/S, %imag the reactive part of the no-load current,
    # √(i0² − (P0/S)²); the center-tap unit in OpenDSS's three-winding
    # form with the interlaced split (XHL = XHT = 1.2x, XLT = 0.8x).
    odsnode = Dict(0 => "0", 1 => "1", 2 => "2", 3 => "3", 4 => "n")
    function ods_yprim(deck, idb, bases)
        OpenDSSDirect.dss("Clear")
        OpenDSSDirect.dss(deck * "\nSet VoltageBases=$bases\nCalcVoltageBases\nSolve")
        OpenDSSDirect.Circuit.SetActiveElement("Transformer.t1")
        ce = OpenDSSDirect.CktElement
        buses = ce.BusNames(); no = ce.NodeOrder(); nc = ce.NumConductors()
        np = nc * ce.NumTerminals()
        Y = reshape(ce.YPrim(), np, np)
        ids = [(lowercase(split(buses[cld(i, nc)], '.')[1]), odsnode[no[i]]) for i in 1:np]
        uids = [u for u in unique(ids) if u[2] != "0"]
        pos = Dict(u => i for (i, u) in enumerate(uids))
        M = zeros(ComplexF64, length(uids), length(uids))
        for i in 1:np, j in 1:np
            (ids[i][2] == "0" || ids[j][2] == "0") && continue
            M[pos[ids[i]], pos[ids[j]]] += Y[i, j]
        end
        @test Set(uids) == Set(idb)
        perm = [findfirst(==(d), uids) for d in idb]
        M[perm, perm]
    end
    cases = (
        (EU400, "delta_wye", _ts_dy(), 4600 / 400e3, 0.04, """
New Circuit.c basekv=10 phases=3 bus1=hv.1.2.3
New Transformer.t1 phases=3 windings=2 ppm_antifloat=0
~ wdg=1 bus=hv.1.2.3 conn=delta kv=10 kva=400 %r=R2
~ wdg=2 bus=lv.1.2.3.4 conn=wye kv=0.4 kva=400 %r=R2
~ xhl=XHL %noloadloss=$(100 * 430 / 400e3) %imag=0
""", "[10, 0.4]"),
        (QLD315, "delta_wye", _ts_dy(S=315e3, vf=11000.0, vt=433.0), 4460 / 315e3, 0.04, """
New Circuit.c basekv=11 phases=3 bus1=hv.1.2.3
New Transformer.t1 phases=3 windings=2 ppm_antifloat=0
~ wdg=1 bus=hv.1.2.3 conn=delta kv=11 kva=315 %r=R2
~ wdg=2 bus=lv.1.2.3.4 conn=wye kv=0.433 kva=315 %r=R2
~ xhl=XHL %noloadloss=$(100 * 412 / 315e3) %imag=$(100 * sqrt(0.008^2 - (412 / 315e3)^2))
""", "[11, 0.433]"))
    for (id, sub, t, r, uk, deck, bases) in cases
        merge!(t, transformer_unit_parameters(id, t, sub).fields)
        x = sqrt(uk^2 - r^2)
        deck = replace(deck, "R2" => string(100r / 2), "XHL" => string(100x))
        nb, Yb = _TS.transformer_yprim(t, sub)
        M = ods_yprim(deck, nb, bases)
        @test norm(Yb - M, Inf) <= ORACLE_YPRIM_TRANSFORMER_RTOL * norm(M, Inf)
    end
    r = 227 / 25e3; x = sqrt(0.014^2 - r^2)
    ct = _ts_ct()
    merge!(ct, transformer_unit_parameters(NA25, ct, "center_tap";
                                           half_winding_rule="kersting_interlaced").fields)
    deck = """
New Circuit.c basekv=7.2 phases=1 bus1=hv.1.4
New Transformer.t1 phases=1 windings=3 ppm_antifloat=0
~ wdg=1 bus=hv.1.4 conn=wye kv=7.2 kva=25 %r=$(100 * 0.5r)
~ wdg=2 bus=lv.1.4 conn=wye kv=0.120 kva=25 %r=$(100r)
~ wdg=3 bus=lv.4.2 conn=wye kv=0.120 kva=25 %r=$(100r)
~ XHL=$(120x) XHT=$(120x) XLT=$(80x) %noloadloss=$(100 * 76 / 25e3) %imag=0
"""
    nb, Yb = _TS.transformer_yprim(ct, "center_tap")
    M = ods_yprim(deck, nb, "[7.2, 0.120]")
    @test norm(Yb - M, Inf) <= ORACLE_YPRIM_TRANSFORMER_RTOL * norm(M, Inf)

    # The default rule, from the two published impedances: the half-winding
    # reactance is s·x with s = √(1.92 %² − (1.5r)²)/x, so the primary-to-leg
    # reactance is XHL = XHT = s·x and the leg-to-leg reactance, twice the leg
    # arm 2(s − 1)x, is XLT = 4(s − 1)x.
    s = sqrt(0.0192^2 - (1.5r)^2) / x
    ct = _ts_ct()
    merge!(ct, transformer_unit_parameters(NA25, ct, "center_tap").fields)
    deck = """
New Circuit.c basekv=7.2 phases=1 bus1=hv.1.4
New Transformer.t1 phases=1 windings=3 ppm_antifloat=0
~ wdg=1 bus=hv.1.4 conn=wye kv=7.2 kva=25 %r=$(100 * 0.5r)
~ wdg=2 bus=lv.1.4 conn=wye kv=0.120 kva=25 %r=$(100r)
~ wdg=3 bus=lv.4.2 conn=wye kv=0.120 kva=25 %r=$(100r)
~ XHL=$(100s * x) XHT=$(100s * x) XLT=$(400 * (s - 1) * x) %noloadloss=$(100 * 76 / 25e3) %imag=0
"""
    nb, Yb = _TS.transformer_yprim(ct, "center_tap")
    M = ods_yprim(deck, nb, "[7.2, 0.120]")
    @test norm(Yb - M, Inf) <= ORACLE_YPRIM_TRANSFORMER_RTOL * norm(M, Inf)
end
