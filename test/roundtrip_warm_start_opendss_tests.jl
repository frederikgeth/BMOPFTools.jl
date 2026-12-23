# solve_pf on a network that went through to_dss and from_dss again. PowerIO
# writes a transformer's core shunt as a line of a few kilo-ohm from each phase
# to the neutral or to earth on the same bus. The voltage start must not read
# such a line as "phase at neutral voltage": the solve then reached a
# low-voltage solution, about 2300 V from OpenDSS's on a 2400 V node.
# Runs inside the OpenDSS block of runtests.jl, after opendss_oracle_helpers.jl.
using Test, BMOPFTools, OpenDSSDirect, Ipopt, JuMP

# from_dss terminal labels as OpenDSS node numbers.
const _RWS_NODE = Dict("a" => "1", "b" => "2", "c" => "3", "n" => "4", "n_ref" => "0")
_rws_node(terminal) = get(_RWS_NODE, terminal, terminal)

# The start's winding and phase-to-phase voltages against OpenDSS's solution of
# the original deck without load, relative. The start neglects the drop of the
# no-load current: at most 1.5 % of rating through 6 % impedance. The faulty
# starts were off by 0.8 and more.
const RWS_START_RTOL = 5e-3

# The same against the loaded solution of the meshed deck: the start splits the
# 5 % ratio mismatch and leaves out the drop under load. A collapsed start is off
# by 1.
const RWS_MESH_START_RTOL = 0.05

# The loads are constant power at every voltage (vminpu=0 vmaxpu=2), so both
# tools solve the same load law. Two-winding and three-winding units differ in
# how from_dss represents them: three single_phase units against one n_winding.
_rws_deck(transformer, loads) = """
    Clear
    Set DefaultBaseFreq=60
    New Circuit.c basekv=12.47 pu=1.0 phases=3 bus1=src model=ideal
    New Line.l1 bus1=src bus2=hv length=1 units=km r1=0.3 x1=0.4 r0=0.6 x0=1.2 c1=0 c0=0
    $transformer %imag=0.5 %noloadloss=0.2 ppm_antifloat=0
    New Load.a bus1=mv.1 phases=1 kv=2.4 kw=200 kvar=50 vminpu=0 vmaxpu=2
    $loads
    Set voltagebases=[12.47 4.16 0.48]
    Calcvoltagebases
    Set tolerance=1e-10
    Solve
    """

const _RWS_TWO_WINDING = "New Transformer.t phases=3 windings=2 " *
    "buses=[hv.1.2.3.0 mv.1.2.3.0] conns=[wye wye] kvs=[12.47 4.16] " *
    "kvas=[1000 1000] xhl=6 %rs=[0.3 0.4]"
const _RWS_THREE_WINDING = "New Transformer.t phases=3 windings=3 " *
    "buses=[hv.1.2.3.4 mv.1.2.3.4 lv.1.2.3.4] conns=[wye wye wye] " *
    "kvs=[12.47 4.16 0.48] kvas=[1000 1000 1000] xhl=6 xht=8 xlt=3 %rs=[0.3 0.4 0.5]"
_rws_load(name, bus, kv, kw, kvar) =
    "New Load.$name bus1=$bus phases=1 kv=$kv kw=$kw kvar=$kvar vminpu=0 vmaxpu=2"

const _RWS_INLINE = [
    # The neutrals are conductors earthed through 0.05 ohm, so the core shunt
    # runs from each phase to a neutral that is not held at zero volts.
    "three-winding, core shunt to neutral" => _rws_deck(_RWS_THREE_WINDING, """
        New Reactor.gh bus1=hv.4 bus2=hv.0 phases=1 r=0.05 x=0
        New Reactor.gm bus1=mv.4 bus2=mv.0 phases=1 r=0.05 x=0
        New Reactor.gl bus1=lv.4 bus2=lv.0 phases=1 r=0.05 x=0
        $(_rws_load("b", "mv.2", 2.4, 60, 20))
        $(_rws_load("t", "lv.1", 0.277, 50, 10))"""),
    "two-winding, core shunt to earth" => _rws_deck(_RWS_TWO_WINDING,
        _rws_load("b", "mv.2", 2.4, 60, 20)),
    # The opposite case: a within-bus line that does carry the voltage. Node 2
    # of `far` is supplied only through a micro-ohm jumper from node 1, so its
    # angle is that of phase a, not the usual -120 degrees of a node 2.
    "phase-to-phase jumper" => _rws_deck(_RWS_TWO_WINDING, """
        New Line.lateral bus1=mv.1 bus2=far.1 phases=1 length=1 units=km r1=0.3 x1=0.4 r0=0.3 x0=0.4 c1=0 c0=0
        New Line.jumper bus1=far.1 bus2=far.2 phases=1 length=1 units=m r1=1e-5 x1=1e-5 r0=1e-5 x0=1e-5 c1=0 c0=0
        $(_rws_load("b", "far.2", 2.4, 60, 20))"""),
    # The neutral of the MV winding is earthed by a line within the bus.
    "neutral-to-earth jumper" => replace(_rws_deck(_RWS_TWO_WINDING, """
        New Line.bond bus1=mv.4 bus2=mv.0 phases=1 length=1 units=m r1=1e-4 x1=1e-4 r0=1e-4 x0=1e-4 c1=0 c0=0
        $(_rws_load("b", "mv.2", 2.4, 60, 20))"""), "mv.1.2.3.0" => "mv.1.2.3.4"),
]

# Every deck under test/data that gains a within-bus line from the round trip:
# single-phase, center-tap (split-phase), Yd, Dy, three-winding and SWER units.
const _RWS_FILES = joinpath.(@__DIR__, "data", [
    "SWER/Master.dss",
    "nwinding_bare_bus/wye_wye_delta.dss",
    "nwinding_bare_bus/wye_wye_wye.dss",
    "pf_comparison/pf_1ph_xfmr.dss",
    "pf_comparison/pf_center_tap_240.dss",
    "pf_comparison/pf_center_tap_balanced_heavy.dss",
    "pf_comparison/pf_center_tap_loaded.dss",
    "pf_comparison/pf_center_tap_oneleg_extreme.dss",
    "pf_comparison/pf_center_tap_singleleg_pn.dss",
    "pf_comparison/pf_center_tap_xfmr.dss",
    "pf_comparison/pf_combined_3ph_split.dss",
    "pf_comparison/pf_dy_xfmr.dss",
    "pf_comparison/pf_dy_xfmr_rneut.dss",
    "pf_comparison/pf_dy_xfmr_tap.dss",
    "pf_comparison/pf_yd_xfmr.dss",
    "scenario_edits/pf_3ph_line_upstream.dss",
    "transformer_neutral_grounding/dy_rneut_zero.dss",
    "ybus/passive_yd_xfmr.dss",
])

# The loads of these decks exceed a transformer rating, which solve_opf always
# enforces: 190 kVA on a phase of a 500 kVA unit, 18.2 kVA on one 12.5 kVA half
# winding. Their OPF is infeasible before and after the round trip, which is
# asserted, and is then compared with OpenDSS with the rating raised. The rating
# enters no equation of the power flow.
const _RWS_OVERLOADED = ("pf_comparison/pf_center_tap_oneleg_extreme.dss",
    "pf_comparison/pf_dy_xfmr_rneut.dss", "transformer_neutral_grounding/dy_rneut_zero.dss")
function _rws_raise_ratings!(net)
    for units in values(net["transformer"]), unit in values(units)
        unit["s_rating"] *= 10
    end
    return net
end

# The DSS writer numbers the nodes of a bus by terminal position, so node 4 of a
# bus with nodes 1 and 4 comes back as node 2. Original node => exported node.
_rws_node_map(net) = Dict(
    "$(lowercase(bus)).$(_rws_node(t))" =>
        t == "n_ref" ? "$(lowercase(bus)).0" : "$(lowercase(bus)).$k"
    for (bus, record) in net["bus"] for (k, t) in enumerate(record["terminal_names"]))

_rws_within_bus(net) =
    count(l -> l["bus_from"] == l["bus_to"], values(get(net, "line", Dict())))

# Start voltages in V by OpenDSS node name, earth included.
function _rws_starts(net, per_unit)
    ctx = build_opf_model(net; optimizer=Ipopt.Optimizer, per_unit)
    start(v) = something(start_value(v), 0.0)
    out = Dict{String,ComplexF64}()
    for ((bus, t), vr) in ctx.vars[:vr]
        base = per_unit ? ctx.bases.v_base[bus] : 1.0
        out["$(lowercase(bus)).$(_rws_node(t))"] =
            base * complex(start(vr), start(ctx.vars[:vi][(bus, t)]))
    end
    return out
end

# Compare the start voltages between conductors of each bus with OpenDSS's
# unloaded circuit: phase to neutral where the bus has a node 4, else between
# phases. The round trip renames the neutral of a bus with fewer than three
# phases, so after it the neutral is an ordinary terminal there.
function _rws_check_starts(starts, unloaded, node_map)
    checked = 0
    for (node, v) in unloaded
        bus, k = rsplit(node, '.'; limit=2)
        k in ("1", "2", "3") || continue
        other = haskey(unloaded, "$bus.4") ? "$bus.4" : "$bus.$(mod1(parse(Int, k) + 1, 3))"
        haskey(unloaded, other) || continue
        expected = v - unloaded[other]
        actual = starts[node_map[node]] - starts[node_map[other]]
        @test abs(actual - expected) <= RWS_START_RTOL * max(abs(expected), abs(v))
        checked += 1
    end
    return checked
end

function _rws_check(label, original)
    mktempdir() do dir
        exported = joinpath(dir, "exported.dss")
        source = from_dss(original)
        text, _ = to_dss(source; allow_unverified_ratings=true)
        write(exported, text)
        node_map = _rws_node_map(source)
        reference = _ods_volts(original)
        unloaded = _ods_volts_loadmult(original, 0)
        net = from_dss(exported)
        if label in _RWS_OVERLOADED
            for case in (source, net), per_unit in (false, true)
                @test solve_opf(case; per_unit)["termination_status"] == "LOCALLY_INFEASIBLE"
            end
            _rws_raise_ratings!(net)
        end
        # The case must hold what it is about.
        @test _rws_within_bus(net) > _rws_within_bus(source)
        for per_unit in (false, true)
            @test _rws_check_starts(_rws_starts(net, per_unit), unloaded, node_map) > 0
            for solve in (solve_pf, solve_opf)
                res = solve(net; per_unit)
                @test res["termination_status"] in SOLVED_STATUSES
                volts = Dict("$(lowercase(b)).$(_rws_node(t))" => complex(v["vr"], v["vi"])
                             for (b, ts) in res["bus"] for (t, v) in ts)
                comparison = compare_node_voltages(reference, volts; node_map,
                    atol=ORACLE_PF_ATOL_V, rtol=ORACLE_PF_RTOL)
                voltage_comparison_ok(comparison) ||
                    @warn "$label, $solve, pu=$per_unit: $(describe(comparison))"
                @test voltage_comparison_ok(comparison)
                @test comparison.compared > 0
            end
        end
    end
end

@testset "Round trip through to_dss and from_dss against OpenDSS" begin
    for file in _RWS_FILES
        label = relpath(file, joinpath(@__DIR__, "data"))
        @testset "$label" begin _rws_check(label, file) end
    end
    for (label, deck) in _RWS_INLINE
        @testset "$label" begin
            mktempdir() do dir
                path = joinpath(dir, "original.dss"); write(path, deck)
                _rws_check(label, path)
            end
        end
    end
end

@testset "Which within-bus lines set the start" begin
    ext = Base.get_extension(BMOPFTools, :BMOPFOpfExt)
    line(z...) = Dict{String,Any}("R_series_$(i)_$(j)" => i == j ? z[i] : 0.0
                                  for i in eachindex(z), j in eachindex(z))
    codes = Dict{String,Any}()
    # At 2000 V the threshold of 1 MVA is at 4 ohm.
    limit = 2000.0^2 / ext.CONNECTION_MIN_VA
    @test ext._within_bus_jumper(line(limit), codes, 2000.0, 1.0, 1) == [true]
    @test ext._within_bus_jumper(line(limit * 1.01), codes, 2000.0, 1.0, 1) == [false]
    # Far from the threshold: a micro-ohm jumper and a core shunt.
    @test ext._within_bus_jumper(line(1e-6), codes, 2000.0, 1.0, 1) == [true]
    @test ext._within_bus_jumper(line(3000.0), codes, 2000.0, 1.0, 1) == [false]
    @test ext._within_bus_jumper(line(0.0), codes, 2000.0, 1.0, 1) == [true]
    # Conductor by conductor.
    @test ext._within_bus_jumper(line(1e-6, 3000.0), codes, 2000.0, 1.0, 2) == [true, false]
    # The same line in per unit, on any power base.
    for s_base in (1e3, 1e8), (z, answer) in ((limit * 0.99, true), (limit * 1.01, false))
        z_pu = z * s_base / 2000.0^2
        @test ext._within_bus_jumper(line(z_pu), codes, 1.0, s_base, 1) == [answer]
    end
    # A linecode counts with the line's length.
    coded = Dict{String,Any}("linecode" => "lc", "length" => 1000.0)
    lc = Dict{String,Any}("lc" => Dict{String,Any}("X_series_1_1" => limit / 999))
    @test ext._within_bus_jumper(coded, lc, 2000.0, 1.0, 1) == [false]
    @test ext._within_bus_jumper(merge(coded, Dict("length" => 1.0)), lc, 2000.0, 1.0, 1) == [true]

    mktempdir() do dir
        path = joinpath(dir, "case.dss"); write(path, last(_RWS_INLINE[2]))
        net = from_dss(path)
        @test _rws_within_bus(net) == 0
        for per_unit in (false, true)
            base = _rws_starts(net, per_unit)
            # Impedance is read only for a line within one bus: any impedance
            # of the line between two buses leaves the start as it was.
            long = deepcopy(net)
            long["line"]["l1"]["length"] = 1e6 * get(long["line"]["l1"], "length", 1.0)
            @test _rws_starts(long, per_unit) == base
            # A shunt written as a line adds nothing to the start, bit for bit.
            shunted = deepcopy(net)
            shunted["line"]["core"] = merge(line(3000.0), Dict{String,Any}(
                "bus_from" => "mv", "bus_to" => "mv",
                "terminal_map_from" => ["a"], "terminal_map_to" => ["n_ref"]))
            @test _rws_starts(shunted, per_unit) == base
        end
    end
end

@testset "Which shunts hold a terminal at earth in the start" begin
    ext = Base.get_extension(BMOPFTools, :BMOPFOpfExt)
    shunt(terminals; g=nothing, b=nothing) = Dict{String,Any}("terminal_map" => terminals,
        ("G_$(i)_$(j)" => g[i, j] for i in axes(something(g, zeros(0, 0)), 1),
                                      j in axes(something(g, zeros(0, 0)), 2))...,
        ("B_$(i)_$(j)" => b[i, j] for i in axes(something(b, zeros(0, 0)), 1),
                                      j in axes(something(b, zeros(0, 0)), 2))...)
    earthed(sh; v=2000.0, s=1.0) = ext._earthed_shunt_terminals(sh, v, s)
    one(y) = fill(y, 1, 1)
    # At 2000 V the threshold of 1 MVA is at 0.25 S.
    limit = ext.CONNECTION_MIN_VA / 2000.0^2
    @test earthed(shunt(["b"]; g=one(limit * 1.01))) == ["b"]
    @test isempty(earthed(shunt(["b"]; g=one(limit * 0.99))))
    # A shunt reactor or a capacitor of that size can be on an energized phase.
    @test isempty(earthed(shunt(["b"]; b=one(-2 * limit))))
    @test isempty(earthed(shunt(["b"]; b=one(2 * limit))))
    # A bond between two terminals has no admittance to earth.
    bond = 1e3 * [1.0 -1.0; -1.0 1.0]
    @test isempty(earthed(shunt(["a", "b"]; g=bond)))
    @test earthed(shunt(["a", "b"]; g=bond + [0.0 0.0; 0.0 1.0])) == ["b"]
    # The same shunt in per unit, on any power base.
    for s_base in (1e3, 1e8), (y, answer) in ((limit * 1.01, ["b"]), (limit * 0.99, String[]))
        @test earthed(shunt(["b"]; g=one(y * 2000.0^2 / s_base)); v=1.0, s=s_base) == answer
    end

    # Two parallel transformers whose ratios differ by 5 %: their ideal winding
    # equations agree only at zero winding voltage. The earthed HV neutral must
    # hold against them, or the start collapses and the power flow can reach a
    # wrong solution.
    path = joinpath(@__DIR__, "data", "opf_review_oracles", "pf_mesh_unequal_ratio.dss")
    net = from_dss(path)
    reference = _ods_volts(path)
    for per_unit in (false, true)
        start = _rws_starts(net, per_unit)
        for bus in ("hv", "lv1", "lv2")
            coil(v) = v["$bus.1"] - v["$bus.4"]
            @test abs(coil(start) - coil(reference)) <= RWS_MESH_START_RTOL * abs(coil(reference))
        end
        res = solve_pf(net; per_unit)
        @test res["termination_status"] in SOLVED_STATUSES
        _cmp_volts(reference, Dict("$b.$(_rws_node(t))" => complex(v["vr"], v["vi"])
            for (b, ts) in res["bus"] for (t, v) in ts); label="unequal ratios, pu=$per_unit: ")
    end

    # A 1.2 MW resistive-inductive load per phase, written as a shunt between the
    # source and a constant-power load. It passes the admittance test, but its
    # terminals are phases. Taken for an earth, it lowered the start to a fifth
    # and the power flow converged to 382 V. In the other feeders a transformer
    # connection feeds the terminals, so no conductor joins them to the source.
    feeder(head) = """
        Clear
        Set DefaultBaseFreq=60
        New Circuit.c basekv=11 pu=1.0 phases=3 bus1=src model=ideal
        $head
        New Line.l2 bus1=b1 bus2=b2 length=1 units=km r1=0.3 x1=0.35 r0=0.3 x0=0.35 c1=0 c0=0
        New Line.l3 bus1=b2 bus2=b3 length=1 units=km r1=0.3 x1=0.35 r0=0.3 x0=0.35 c1=0 c0=0
        New Reactor.z bus1=b2.1.2.3 bus2=b2.0.0.0 phases=3 r=30.3 x=10
        New Load.d bus1=b3 phases=3 conn=wye kv=11 kw=4800 kvar=1200 vminpu=0 vmaxpu=2
        Set voltagebases=[11]
        Calcvoltagebases
        Set tolerance=1e-10 maxiterations=200
        Solve
        """
    heads = (
        "line" => "New Line.l1 bus1=src bus2=b1 length=1 units=km r1=0.3 x1=0.35 r0=0.3 x0=0.35 c1=0 c0=0",
        "transformer" => "New Transformer.t phases=3 windings=2 buses=[src.1.2.3.0 b1.1.2.3.0] " *
            "conns=[wye wye] kvs=[11 11] kvas=[20000 20000] xhl=6 %rs=[0.3 0.3] ppm_antifloat=0",
        # Two single-phase units in open delta, in each order of their terminals:
        # two return ends on a bus, or one return end shared like a neutral.
        ("open delta $u $w" => join(("New Transformer.t$k phases=1 windings=2 buses=[src.$x b1.$x] " *
            "conns=[delta delta] kvs=[11 11] kvas=[20000 20000] xhl=6 %rs=[0.3 0.3] ppm_antifloat=0"
            for (k, x) in enumerate((u, w))), "\n        ")
            for (u, w) in (("1.2", "2.3"), ("1.2", "1.3"), ("2.1", "2.3"), ("1.2", "3.2")))...,
        # Windings named neutral first.
        "reversed" => join(("New Transformer.t$k phases=1 windings=2 buses=[src.4.$k b1.4.$k] " *
            "conns=[wye wye] kvs=[6.35085 6.35085] kvas=[7000 7000] xhl=6 %rs=[0.3 0.3] ppm_antifloat=0"
            for k in 1:3), "\n        ") *
            "\n        New Reactor.gs bus1=src.4 bus2=src.0 phases=1 r=1e-3 x=0" *
            "\n        New Reactor.gb bus1=b1.4 bus2=b1.0 phases=1 r=1e-3 x=0")
    for (label, head) in heads
        mktempdir() do dir
            path = joinpath(dir, "feeder.dss"); write(path, feeder(head))
            net = from_dss(path)
            reference = _ods_volts(path)
            load = net["shunt"]["z"]
            @test ext._earthed_shunt_terminals(load, 11e3 / sqrt(3), 1.0) == ["a", "b", "c"]
            without = deepcopy(net); delete!(without["shunt"], "z")
            for per_unit in (false, true)
                @test _rws_starts(net, per_unit) == _rws_starts(without, per_unit)
                res = solve_pf(net; per_unit)
                @test res["termination_status"] in SOLVED_STATUSES
                _cmp_volts(reference, Dict("$b.$(_rws_node(t))" => complex(v["vr"], v["vi"])
                    for (b, ts) in res["bus"] for (t, v) in ts); label="$label, pu=$per_unit: ")
            end
        end
    end

    # A large shunt on terminal b alone, the second terminal of a coil from a to b.
    # It earths a neutral that has lost its label, unless the bus shows otherwise.
    function anchors(windings, terminals; loaded=["b"])
        unit(map) = Dict{String,Any}("bus_from" => "x", "terminal_map_from" => map,
            "bus_to" => "y", "terminal_map_to" => map, "v_nom_from" => 240.0, "v_nom_to" => 240.0)
        names = Dict("x" => ["a", "b", "c", "n"], "y" => terminals)
        net = Dict{String,Any}(
            "bus" => Dict{String,Any}(b => Dict{String,Any}("terminal_names" => ts) for (b, ts) in names),
            "voltage_source" => Dict{String,Any}("s" => Dict{String,Any}("bus" => "x",
                "terminal_map" => names["x"], "v_magnitude" => [240.0, 240.0, 240.0, 0.0],
                "v_angle" => [0.0, -2pi / 3, 2pi / 3, 0.0])),
            "transformer" => Dict{String,Any}("single_phase" =>
                Dict{String,Any}("t$k" => unit(m) for (k, m) in enumerate(windings))),
            "shunt" => Dict{String,Any}("z" => merge(
                shunt(loaded; g=[i == j ? 1e3 : 0.0 for i in loaded, j in loaded]), Dict("bus" => "y"))))
        model = JuMP.Model()
        vars = Dict(part => Dict((b, t) => JuMP.@variable(model) for (b, ts) in names for t in ts)
                    for part in (:vr, :vi))
        info = ext._set_topology_aware_voltage_start_values!(
            vars, net, names, Set{Tuple{String,String}}())
        return get(info.equation_count_by_kind, "earthed_shunt", 0)
    end
    @test anchors([["a", "b"]], ["a", "b"]) == 1
    # A labeled neutral, or a second return end, on the bus makes b a phase.
    @test anchors([["a", "b"], ["c", "n"]], ["a", "b", "c", "n"]) == 0
    @test anchors([["a", "b"], ["a", "c"]], ["a", "b", "c"]) == 0
    @test anchors([["a", "b"], ["b", "c"]], ["a", "b", "c"]) == 0
    # So does an equal shunt on the phase end: together they are a load. Here the
    # return end b is shared, as a neutral would be.
    shared = [["a", "b"], ["c", "b"]]
    @test anchors(shared, ["a", "b", "c"]) == 1
    @test anchors(shared, ["a", "b", "c"]; loaded=["a", "b", "c"]) == 0

    # The same feeders behind single-phase units that DSS does not carry into the
    # model in this form: the terminals behind them are phases as well.
    phases(net) = first(ext._phase_terminals(net, Set(["n"])))
    unit(from, to) = Dict{String,Any}("bus_from" => "x", "terminal_map_from" => from,
        "bus_to" => "y", "terminal_map_to" => to)
    network(subtype, u) = Dict{String,Any}("transformer" =>
        Dict{String,Any}(subtype => Dict{String,Any}("t" => u)))
    @test phases(network("single_phase_autotransformer", unit(["a", "n"], ["a", "n"]))) ==
        Set([("x", "a"), ("y", "a")])
    @test phases(network("center_tap", unit(["a", "b"], ["a", "c", "b"]))) ==
        Set([("x", "a"), ("y", "a"), ("y", "b")])
    @test phases(network("future_subtype", unit(["a", "b"], ["n", "a"]))) ==
        Set([("x", "a"), ("x", "b"), ("y", "a")])
    winding(bus, map, connection) = Dict{String,Any}("bus" => bus, "terminal_map" => map,
        "configuration" => connection)
    @test phases(network("n_winding", Dict{String,Any}("windings" =>
        [winding("x", ["n", "a"], "WYE"), winding("y", ["a", "b"], "DELTA")]))) ==
        Set([("x", "a"), ("y", "a"), ("y", "b")])
end
