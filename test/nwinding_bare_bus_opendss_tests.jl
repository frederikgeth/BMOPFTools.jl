# Three-winding wye units whose deck names the buses without node numbers
# (`bus=hv`, not `hv.1.2.3.0`). OpenDSS returns such a wye neutral to node 0;
# from_dss writes it as the grounded return `n_ref`. The import, the power flow
# and the Ybus are compared with OpenDSS on the same deck (issue #899).
# Runs inside the OpenDSS block of runtests.jl, after opendss_oracle_helpers.jl
# and transformer_opendss_tests.jl (`_interop_record_primitive`).
using Test, BMOPFTools, OpenDSSDirect, Ipopt, JuMP
using LinearAlgebra: norm

const _BARE_DIR = joinpath(@__DIR__, "data", "nwinding_bare_bus")
const _BARE_NODE = Dict("a" => "1", "b" => "2", "c" => "3", "n" => "4", "n_ref" => "0")

# Terminal currents and nodal power, relative. OpenDSS stops at 1e-10 and the
# solves here at SOLVER_TIGHT, and the primitives agree to rounding, so those
# stopping tolerances are the limit. The currents were measured at 9e-12
# against OpenDSS (December 2026), a margin of 100.
const BARE_CURRENT_RTOL = 1e-9

_bare_deck(name; buses="hv mv lv", neutral="") = replace(
    read(joinpath(_BARE_DIR, name), String),
    "buses=[hv mv lv]" => "buses=[$buses]",
    "ppm_antifloat=0\n" => "ppm_antifloat=0\n$neutral")

# Solve a deck with OpenDSS and import it. Returns the network, the OpenDSS
# node voltages, and the unit's primitive and terminal currents by (bus, node).
function _bare_case(deck)
    mktempdir() do dir
        path = joinpath(dir, "case.dss"); write(path, deck)
        volts = _ods_volts(path)
        OpenDSSDirect.Circuit.SetActiveElement("Transformer.t")
        ce = OpenDSSDirect.CktElement
        order = ce.NodeOrder(); ncond = ce.NumConductors()
        buses = first.(split.(lowercase.(ce.BusNames()), '.'))
        conductors = [(buses[cld(i, ncond)], string(order[i])) for i in eachindex(order)]
        (; net=from_dss(path), volts, conductors, currents=ComplexF64.(ce.Currents()),
           yprim=reshape(ComplexF64.(ce.YPrim()), length(order), length(order)))
    end
end

_bare_unit(net) = only(values(net["transformer"]["n_winding"]))
_bare_maps(net) = [w["terminal_map"] for w in _bare_unit(net)["windings"]]
_bare_options(opt=Ipopt.Optimizer) = JuMP.optimizer_with_attributes(opt, SOLVER_TIGHT...)
_bare_volt(res, (b, t)) = complex(res["bus"][b][t]["vr"], res["bus"][b][t]["vi"])

# Currents into the winding terminals from the coil currents of the solve,
# through the coil incidence written out here: a wye coil runs from its phase
# to the neutral, a delta coil from its phase to the neighbor given by the roll.
function _bare_coil_injection(res, unit, nodes)
    out = zeros(ComplexF64, length(nodes))
    for (k, w) in enumerate(unit["windings"]), p in 1:3
        c = only(values(res["transformer"]))["w$k"][string(p)]
        i = complex(c["cr"], c["ci"]); tm = w["terminal_map"]
        far = w["configuration"] == "DELTA" ? tm[mod1(p + w["delta_roll"], 3)] : tm[4]
        out[findfirst(==((w["bus"], tm[p])), nodes)] += i
        out[findfirst(==((w["bus"], far)), nodes)] -= i
    end
    out
end

@testset "n_winding with bare bus names against OpenDSS" begin
    star = ["a", "b", "c", "n_ref"]; delta = ["a", "b", "c"]
    for (name, tertiary, explicit) in (
            ("wye_wye_delta.dss", delta, "hv.1.2.3.0 mv.1.2.3.0 lv"),
            ("wye_wye_wye.dss", star, "hv.1.2.3.0 mv.1.2.3.0 lv.1.2.3.0"))
        @testset "$name" begin
            bare = _bare_case(_bare_deck(name))
            variants = (
                "bare" => bare,
                "explicit node 0" => _bare_case(_bare_deck(name; buses=explicit)),
                # The neutral conductor is node 0 itself, so rneut has nothing
                # to act on: OpenDSS gives the voltages of the bare deck.
                "bare, rneut = 5 ohm" => _bare_case(_bare_deck(name; neutral="~ wdg=2 rneut=5 xneut=1\n")),
                "bare, rneut = 0" => _bare_case(_bare_deck(name; neutral="~ wdg=2 rneut=0 xneut=0\n")))
            for (label, case) in variants
                @testset "$label" begin
                    net = case.net
                    @test _bare_maps(net) == [star, star, tertiary]
                    @test net["transformer"] == bare.net["transformer"]
                    # The four decks are one circuit in OpenDSS too.
                    @test voltage_comparison_ok(compare_node_voltages(bare.volts, case.volts;
                        atol=ORACLE_PF_ATOL_V, rtol=ORACLE_PF_RTOL, extra=String[]))

                    # Primitive: the series part and the core shunt from_dss
                    # writes separately, against OpenDSS's Yprim with its
                    # coincident node-0 conductors summed.
                    unit = _bare_unit(net)
                    record_nodes, Yseries = BMOPFTools.nwinding_yprim(unit)
                    nodes = [(b, _BARE_NODE[t]) for (b, t) in record_nodes]
                    core = filter(p -> startswith(first(p), "powerio_core_"), net["shunt"])
                    Y = _interop_add_shunts!(copy(Yseries), nodes, Dict("shunt" => core);
                                             aliases=_BARE_NODE)
                    A = [a == b ? 1.0 : 0.0 for a in case.conductors, b in nodes]
                    # OpenDSS gives a delta winding a fourth, unconnected
                    # conductor; every other conductor has its terminal here.
                    unmatched = findall(iszero, vec(sum(A; dims=2)))
                    @test length(unmatched) == count(==(delta), _bare_maps(net))
                    @test all(iszero, case.yprim[unmatched, :])
                    # The rneut branch joins node 0 to node 0: only the
                    # earth-to-earth entries hold it.
                    live = findall(n -> n[2] != "0", nodes)
                    keep = startswith(label, "bare, rneut") ? live : eachindex(nodes)
                    reference = transpose(A) * case.yprim * A
                    @test norm((Y - reference)[keep, keep], Inf) <=
                        ORACLE_YPRIM_TRANSFORMER_RTOL * norm(reference[live, live], Inf)
                    # The Ybus coil blocks give the same primitive.
                    port_nodes, Yport = _interop_record_primitive(unit, "n_winding")
                    order = [findfirst(==(n), port_nodes) for n in record_nodes]
                    @test Yport[order, order] ≈ Yseries rtol=ORACLE_YPRIM_TRANSFORMER_RTOL

                    ybus = ybus_passive(net)
                    for per_unit in (false, true)
                        res = solve_pf(net; optimizer=_bare_options(), per_unit)
                        @test res["termination_status"] in SOLVED_STATUSES
                        volts = Dict("$b.$(_BARE_NODE[t])" => _bare_volt(res, (b, t))
                                     for (b, ts) in res["bus"] for t in keys(ts))
                        _cmp_volts(case.volts, volts; label="$name, $label, pu=$per_unit: ")

                        # Terminal currents of the unit, neutral returns
                        # included, against OpenDSS.
                        V = [_bare_volt(res, n) for n in record_nodes]
                        coils = _bare_coil_injection(res, unit, record_nodes)
                        excitation = (Y - Yseries) * V
                        native = transpose(A) * case.currents
                        @test abs(native[findfirst(==(("mv", "0")), nodes)]) > 50.0
                        @test norm((coils + excitation - native)[keep], Inf) <=
                            BARE_CURRENT_RTOL * norm(native, Inf)
                        # The solve and the Ybus primitive describe one unit.
                        @test norm(coils - Yseries * V, Inf) <=
                            BARE_CURRENT_RTOL * norm(coils, Inf)
                        # And the assembled Ybus injects exactly the deck's
                        # 200 kW + 50 kvar load at mv.1.
                        Vbus = [_bare_volt(res, n) for n in ybus.nodes]
                        i = ybus.index[("mv", "a")]
                        @test Vbus[i] * conj((ybus.Y * Vbus)[i]) ≈ -complex(200e3, 50e3) rtol=BARE_CURRENT_RTOL
                    end
                end
            end
        end
    end

    # A numbered neutral node stays a conductor `n` beside bare windings: open
    # on the HV side, or earthed through rneut on the MV side, whose bus then
    # carries both `n` and the loads' node-0 return.
    wired = ["a", "b", "c", "n"]
    for (label, buses, neutral, node, maps) in (
            ("open HV neutral", "hv.1.2.3.4 mv lv", "", "hv.4", [wired, star, delta]),
            ("MV neutral earthed through rneut", "hv mv.1.2.3.4 lv", "~ wdg=2 rneut=1 xneut=0.5\n",
             "mv.4", [star, wired, delta]))
        @testset "$label" begin
            case = _bare_case(_bare_deck("wye_wye_delta.dss"; buses, neutral))
            @test _bare_maps(case.net) == maps
            bus = first(split(node, '.'))
            @test !("n" in get(case.net["bus"][bus], "perfectly_grounded_terminals", String[]))
            # The unbalanced load moves this neutral off earth.
            @test abs(case.volts[node]) > 100 * ORACLE_PF_ATOL_V
            for per_unit in (false, true)
                res = solve_pf(case.net; optimizer=_bare_options(), per_unit)
                volts = Dict("$b.$(_BARE_NODE[t])" => _bare_volt(res, (b, t))
                             for (b, ts) in res["bus"] for t in keys(ts))
                _cmp_volts(case.volts, volts; label="$label, pu=$per_unit: ")
            end
        end
    end

    @testset "OPF, augmented Ybus and profiler" begin
        case = _bare_case(_bare_deck("wye_wye_delta.dss"))
        res = solve_opf(case.net; optimizer=_bare_options())
        @test res["termination_status"] in SOLVED_STATUSES
        volts = Dict("$b.$(_BARE_NODE[t])" => _bare_volt(res, (b, t))
                     for (b, ts) in res["bus"] for t in keys(ts))
        _cmp_volts(case.volts, volts; label="bare, OPF: ")
        # No operational limit is active, so the OPF point is the power flow.

        # With finite leakage the augmented system has no coupling rows and is
        # the passive Ybus.
        passive, augmented = ybus_passive(case.net), ybus_augmented(case.net)
        order = [augmented.index[n] for n in passive.nodes]
        @test isempty(augmented.couplings)
        @test augmented.K[order, order] ≈ passive.Y rtol=RTOL_IDENTITY

        # 310 kW of load is above 90 % of a 300 kVA nameplate, and no winding
        # has a cap.
        case.net["transformer"]["n_winding"]["t"]["s_rating"] = 300e3
        findings = Finding[]
        BMOPFTools.operational_analysis(case.net, findings)
        codes = [f.code for f in findings]
        @test "W.OPS.XFMR_OVERLOADED" in codes && "W.OPS.XFMR_UNCONSTRAINED" in codes
    end

    # Four windings, bare bus names, with all six pairwise reactances given.
    @testset "four windings" begin
        deck = replace(_bare_deck("wye_wye_wye.dss"; buses="hv mv lv tv"),
            "windings=3" => "windings=4", "conns=[wye wye wye]" => "conns=[wye wye wye wye]",
            "kvs=[12.47 4.16 0.48]" => "kvs=[12.47 4.16 0.48 2.4]",
            "kvas=[1000 1000 1000]" => "kvas=[1000 1000 1000 1000]",
            "xhl=6 xht=8 xlt=3 %rs=[0.3 0.4 0.5]" => "xscarray=[6 8 9 3 4 5] %rs=[0.3 0.4 0.5 0.4]",
            "Set voltagebases" => "New Load.v bus1=tv.2 phases=1 kv=1.386 kw=60 kvar=20 vminpu=0 vmaxpu=2\nSet voltagebases")
        case = _bare_case(deck)
        @test _bare_maps(case.net) == fill(star, 4)
        for per_unit in (false, true)
            res = solve_pf(case.net; optimizer=_bare_options(), per_unit)
            volts = Dict("$b.$(_BARE_NODE[t])" => _bare_volt(res, (b, t))
                         for (b, ts) in res["bus"] for t in keys(ts))
            _cmp_volts(case.volts, volts; label="four windings, pu=$per_unit: ")
        end
    end
end
