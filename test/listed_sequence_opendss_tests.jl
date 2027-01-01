# Buses that list their phases in negative sequence, against OpenDSS (issue #993). The
# voltages that OpenDSS solves for the deck do not depend on the order in which a case lists
# the terminals of a bus. So they must lie inside the angle window of `augment_case` for
# every order, and the sequence voltages and currents of the OPF must be those that OpenDSS
# reports for its nodes 1, 2, 3. Included from runtests.jl when JuMP, Ipopt and
# OpenDSSDirect load.

# The voltage tolerance as a line current: the largest load here draws 90 A at 230 V, and
# ORACLE_PF_ATOL_V changes the current of a constant-power load by 0.004 A there.
const _LS_ATOL_A = 0.01

# An 11/0.4 kV delta-wye unit with an earthed neutral, a line, and unequal loads. `sequence`
# is the sequence of the source, `pos` or `neg`.
function _ls_deck(sequence)
    path = joinpath(mktempdir(), "listed_sequence.dss")
    write(path, """
    Clear
    Set DefaultBaseFreq=50
    New Circuit.ls phases=3 bus1=s.1.2.3 basekv=11 pu=1 angle=0 sequence=$sequence MVAsc3=1e6 MVAsc1=1e6
    New Transformer.tx phases=3 windings=2 XHL=4 ppm_antifloat=0 %noloadloss=0 %imag=0
    ~ wdg=1 bus=s.1.2.3 conn=delta kv=11 kva=100 %r=0.5
    ~ wdg=2 bus=t.1.2.3.0 conn=wye kv=0.4 kva=100 %r=0.5
    New Linecode.lc nphases=3 units=m basefreq=50
    ~ rmatrix=(3e-4 | 0 3e-4 | 0 0 3e-4) xmatrix=(1e-4 | 0 1e-4 | 0 0 1e-4) cmatrix=(0 | 0 0 | 0 0 0)
    New Line.l bus1=t.1.2.3 bus2=e.1.2.3 linecode=lc length=100 units=m
    New Load.a phases=1 bus1=e.1.0 kv=0.23094 kw=20 kvar=5 model=1 vminpu=0.5 vmaxpu=1.5
    New Load.b phases=1 bus1=e.2.0 kv=0.23094 kw=8 kvar=2 model=1 vminpu=0.5 vmaxpu=1.5
    New Load.c phases=1 bus1=e.3.0 kv=0.23094 kw=10 kvar=3 model=1 vminpu=0.5 vmaxpu=1.5
    Set Tolerance=1e-10
    Solve
    """)
    path
end

# The network with the phases of bus `id` listed in `order`.
function _ls_listed(net, id, order)
    net = deepcopy(net)
    names = net["bus"][id]["terminal_names"]
    net["bus"][id]["terminal_names"] = Any[order..., setdiff(names, order)...]
    net
end

@testset "angle window contains the OpenDSS voltages for every listing order" begin
    recipe = AugmentationRecipe(apply_va_diff_bounds=true)
    for sequence in ("pos", "neg")
        deck = _ls_deck(sequence)
        ref = _ods_volts(deck)
        base = from_dss(deck)
        node = Dict("a" => ref["e.1"], "b" => ref["e.2"], "c" => ref["e.3"])
        for order in (["a", "b", "c"], ["c", "a", "b"], ["b", "a", "c"])
            augmented, _ = augment_case(_ls_listed(base, "e", order); recipe)
            bus = augmented["bus"]["e"]
            offset(i, j) = angle(node[order[j]] / node[order[i]] * cis(bus["va_nom"][i] - bus["va_nom"][j]))
            @test all(bus["va_diff_min"] < offset(i, j) < bus["va_diff_max"] for i in 1:3 for j in i+1:3)
            res = redirect_stdout(() -> solve_opf(augmented; optimizer=Main.Ipopt.Optimizer), devnull)
            @test (sequence, order, string(res["termination_status"]) in SOLVED_STATUSES) == (sequence, order, true)
            for t in order
                v = res["bus"]["e"][t]
                @test isapprox(complex(v["vr"], v["vi"]), node[t]; atol=ORACLE_PF_ATOL_V, rtol=ORACLE_PF_RTOL)
            end
        end
    end
end

@testset "sequence limits and terms match OpenDSS for every listing order" begin
    OSeq = OpenDSSDirect
    for sequence in ("pos", "neg")
        deck = _ls_deck(sequence)
        _ods_volts(deck)
        # Magnitudes of the zero, positive and negative sequence, by OpenDSS.
        OSeq.Circuit.SetActiveBus("e")
        volts = collect(Float64, OSeq.Bus.SeqVoltages())
        OSeq.Circuit.SetActiveElement("Line.l")
        amps = collect(Float64, OSeq.CktElement.SeqCurrents())[1:3]
        base = from_dss(deck)
        line = only(id for (id, l) in base["line"] if l["bus_to"] == "e")
        # Positive sequence is a-b-c. With `sequence=neg` its voltage is of negative sequence.
        @test (volts[2] > volts[3]) == (sequence == "pos")
        for order in (["a", "b", "c"], ["c", "a", "b"], ["b", "a", "c"])
            net = _ls_listed(_ls_listed(base, "e", order), "t", order)
            ctx = build_opf_model(net; optimizer=Main.Ipopt.Optimizer)
            JuMP.set_silent(opf_model(ctx))
            optimize_opf!(ctx)
            for (k, component) in enumerate((:zero, :positive, :negative))
                @test isapprox(opf_report_sequence_voltage(ctx, "e"; component), volts[k];
                    atol=ORACLE_PF_ATOL_V, rtol=ORACLE_PF_RTOL)
                @test isapprox(opf_report_current(ctx, "line", line; quantity=:sequence, component), amps[k];
                    atol=_LS_ATOL_A, rtol=ORACLE_PF_RTOL)
            end
            # A limit at twice the factor of OpenDSS holds, one at half of it is violated.
            limit = sequence == "pos" ? volts[3] / volts[2] : 0.02
            status(u) = (n = deepcopy(net); n["bus"]["e"]["vuf_max"] = u;
                string(redirect_stdout(() -> solve_opf(n; optimizer=Main.Ipopt.Optimizer), devnull)["termination_status"]))
            @test (sequence, order, status(2limit) in SOLVED_STATUSES) == (sequence, order, sequence == "pos")
            @test (sequence, order, status(limit / 2) in SOLVED_STATUSES) == (sequence, order, false)
        end
    end
end
