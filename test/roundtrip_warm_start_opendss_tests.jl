# solve_pf on a network that went through to_dss and from_dss again. PowerIO
# writes a transformer's core shunt as a line of high impedance from each phase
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
# starts were off by 0.2 to 0.9.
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
    # In the exported deck, renumbered by `_rws_by_position`, the phase, b, is
    # terminal a and the neutral is terminal b, where the start expects the angle
    # that the phase has.
    "single-phase unit on phase b" => _rws_deck(_RWS_TWO_WINDING, """
        New Line.tee bus1=hv.2 bus2=h2.2 phases=1 length=1 units=km r1=0.3 x1=0.4 r0=0.3 x0=0.4 c1=0 c0=0
        New Reactor.gh bus1=h2.4 bus2=h2.0 phases=1 r=0.05 x=0
        New Reactor.gl bus1=lv.4 bus2=lv.0 phases=1 r=0.05 x=0
        New Transformer.s phases=1 windings=2 buses=[h2.2.4 lv.2.4] conns=[wye wye] kvs=[7.2 0.277] kvas=[50 50] xhl=2 %imag=0.5 %noloadloss=0.2 ppm_antifloat=0
        $(_rws_load("s", "lv.2.4", 0.277, 30, 7.5))"""),
    # The neutral of the MV winding is earthed by a line within the bus.
    "neutral-to-earth jumper" => replace(_rws_deck(_RWS_TWO_WINDING, """
        New Line.bond bus1=mv.4 bus2=mv.0 phases=1 length=1 units=m r1=1e-4 x1=1e-4 r0=1e-4 x0=1e-4 c1=0 c0=0
        $(_rws_load("b", "mv.2", 2.4, 60, 20))"""), "mv.1.2.3.0" => "mv.1.2.3.4"),
]

# Every deck under test/data that gains a within-bus line from the round trip,
# except SWER/Transformers.dss, an include file without a source:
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

# A deck from another tool can number the nodes of a bus by position, as `to_dss` did
# before it kept the phase (issue #899). Its neutral then has no label on a bus with
# fewer than three phases. Renumber the buses h2 and lv of the single-phase unit so.
const _RWS_BY_POSITION = Dict("2" => "1", "4" => "2", "0" => "0")
_rws_by_position(text) = replace(text, r"\b(?:h2|lv)(?:\.\d)+" => ref -> begin
    bus, nodes... = split(ref, '.')
    join([bus; [_RWS_BY_POSITION[k] for k in nodes]], '.')
end)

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
# phases.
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

function _rws_check(label, original; by_position=false)
    mktempdir() do dir
        exported = joinpath(dir, "exported.dss")
        source = from_dss(original)
        text, _ = to_dss(source; allow_unverified_ratings=true)
        write(exported, by_position ? _rws_by_position(text) : text)
        reference = _ods_volts(original)
        node_map = Dict(node => by_position ? _rws_by_position(node) : node for node in keys(reference))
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

# Start and solution of a deck as imported, without a round trip, against OpenDSS.
# `start_rtol=nothing` where the start cannot know the voltage of the neutral.
function _rws_check_original(path; start_rtol=RWS_START_RTOL)
    net = from_dss(path)
    @test _rws_within_bus(net) > 0
    reference = _ods_volts(path)
    unloaded = _ods_volts_loadmult(path, 0)
    for per_unit in (false, true)
        starts = _rws_starts(net, per_unit)
        for (node, v) in unloaded
            (start_rtol === nothing || !haskey(starts, node)) && continue
            @test abs(starts[node] - v) <= start_rtol * abs(v)
        end
        for solve in (solve_pf, solve_opf)
            res = solve(net; per_unit)
            @test res["termination_status"] in SOLVED_STATUSES
            volts = Dict("$(lowercase(b)).$(_rws_node(t))" => complex(v["vr"], v["vi"])
                         for (b, ts) in res["bus"] for (t, v) in ts)
            comparison = compare_node_voltages(reference, volts;
                atol=ORACLE_PF_ATOL_V, rtol=ORACLE_PF_RTOL)
            voltage_comparison_ok(comparison) ||
                @warn "$path, $solve, pu=$per_unit: $(describe(comparison))"
            @test voltage_comparison_ok(comparison)
            @test comparison.compared > 0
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
                _rws_check(label, path; by_position=label == "single-phase unit on phase b")
            end
        end
    end
end

# Node 2 of `far` is supplied only through a within-bus line of resistance `r`
# from node 1, so it takes the angle of phase a. `rest` hangs on far.2.
_rws_only_supply(r, rest) = _rws_deck(_RWS_TWO_WINDING, """
    New Line.lateral bus1=mv.1 bus2=far.1 phases=1 length=1 units=km r1=0.3 x1=0.4 r0=0.3 x0=0.4 c1=0 c0=0
    New Line.link bus1=far.1 bus2=far.2 phases=1 length=1 units=m r1=$r x1=0 r0=$r x0=0 c1=0 c0=0
    $rest""")
const _RWS_SUPPLIED = [
    "a load" => _rws_load("b", "far.2", 2.4, 60, 20),
    # Terminals that have a further relation of their own without being supplied.
    "a line to another bus" => """
        New Line.on bus1=far.2 bus2=end.2 phases=1 length=1 units=km r1=0.3 x1=0.4 r0=0.3 x0=0.4 c1=0 c0=0
        $(_rws_load("b", "end.2", 2.4, 60, 20))""",
    "a transformer" => """
        New Transformer.s phases=1 windings=2 buses=[far.2.0 lv.2.0] conns=[wye wye] kvs=[2.4 0.277] kvas=[100 100] xhl=2 ppm_antifloat=0
        $(_rws_load("b", "lv.2", 0.277, 60, 20))""",
    # The core shunt of a unit at the end: it must not halve the voltage of far.2.
    "a load and a shunt line to earth" => """
        New Line.shunt bus1=far.2 bus2=far.0 phases=1 length=1 units=m r1=0.1 x1=3000 r0=0.1 x0=3000 c1=0 c0=0
        $(_rws_load("b", "far.2", 2.4, 60, 20))""",
]

# Impedances between those of a jumper and of a load. A within-bus line of 5.77 ohm
# draws 1 MVA here.
@testset "Within-bus line as the only supply, against OpenDSS" begin
    for (what, rest) in _RWS_SUPPLIED, r in (1e-4, 0.1, 5.7, 5.9, 6.5, 8.0)
        @testset "$what, $r ohm" begin
            mktempdir() do dir
                path = joinpath(dir, "case.dss"); write(path, _rws_only_supply(r, rest))
                _rws_check_original(path)
            end
        end
    end
end

# The start neglects the drop of the reactor current in the line that feeds it:
# 278 A through 0.5 ohm at 2 MVA per phase, 1.9 % of 7.2 kV.
const RWS_REACTOR_START_RTOL = 3e-2
# 500 A at 2.4 kV through a 10 MVA unit and the 12.47 kV line behind it: 0.16 ohm, 3.3 %.
const RWS_LARGE_REACTOR_START_RTOL = 5e-2

# The opposite case: the winding fixes the voltage across the line, from a core
# shunt of 1 kVA up to a reactor of 2 MVA per phase (7.2 kV, 25.9 ohm).
@testset "Within-bus line across a winding, against OpenDSS" begin
    for kva in (1, 80, 900, 1100, 2000)
        x = 7.2^2 * 1000 / kva
        shunts = join(("New Line.shunt$k bus1=hv.$k bus2=hv.0 phases=1 length=1 units=m " *
                       "r1=0.1 x1=$x r0=0.1 x0=$x c1=0 c0=0" for k in 1:3), "\n")
        @testset "$kva kVA" begin
            mktempdir() do dir
                path = joinpath(dir, "case.dss")
                write(path, _rws_deck(_RWS_TWO_WINDING,
                    shunts * "\n" * _rws_load("b", "mv.2", 2.4, 60, 20)))
                _rws_check_original(path; start_rtol=RWS_REACTOR_START_RTOL)
            end
        end
    end
end

# A two-wire MV winding whose neutral, node 2, has no neutral label and is earthed
# through 2.5 ohm. Nothing in the start fixes its common mode, so a phase-to-earth
# line taken for a jumper would put the phase at 0 V and the neutral at 2400 V.
# The import gives the bus a nominal voltage of 2400/√3 V, which puts the threshold
# of 1 MVA at 1.92 ohm.
_rws_two_wire(extra) = _rws_deck(_RWS_TWO_WINDING, """
    New Transformer.s phases=1 windings=2 buses=[hv.1.0 two.1.2] conns=[wye wye] kvs=[7.2 2.4] kvas=[2000 2000] xhl=2 ppm_antifloat=0
    New Load.s bus1=two.1.2 phases=1 kv=2.4 kw=100 kvar=20 vminpu=0 vmaxpu=2
    $extra""")

@testset "Threshold for a within-bus line to earth, against OpenDSS" begin
    bond(z) = "New Line.bond bus1=two.2 bus2=two.0 phases=1 length=1 units=m r1=$z x1=0 r0=$z x0=0 c1=0 c0=0"
    # 2.5 ohm is above the 1.92 ohm at which the start takes an earthing shunt for
    # an earth, so the reactor does not fix the common mode either.
    earthing = "New Reactor.g bus1=two.2 bus2=two.0 phases=1 r=2.5 x=0"
    shunt(z) = "New Line.shunt bus1=two.1 bus2=two.0 phases=1 length=1 units=m r1=0 x1=$z r0=0 x0=$z c1=0 c0=0"
    function start_and_solution(deck)
        mktempdir() do dir
            path = joinpath(dir, "case.dss"); write(path, deck)
            net = from_dss(path)
            @test !("n" in net["bus"]["two"]["terminal_names"])
            reference = _ods_volts(path)
            for per_unit in (false, true)
                res = solve_pf(net; per_unit)
                @test res["termination_status"] in SOLVED_STATUSES
                volts = Dict("$(lowercase(b)).$(_rws_node(t))" => complex(v["vr"], v["vi"])
                             for (b, ts) in res["bus"] for (t, v) in ts)
                @test voltage_comparison_ok(compare_node_voltages(reference, volts;
                    atol=ORACLE_PF_ATOL_V, rtol=ORACLE_PF_RTOL))
            end
            # Earth is a terminal of a bus only where an element connects to it.
            [filter(node -> !endswith(first(node), ".0"), _rws_starts(net, per_unit))
             for per_unit in (false, true)]
        end
    end
    v_two = 7200 / 3
    # Far below the threshold and just below it: the line earths the neutral.
    for z in (0.01, 1.7)
        for start in start_and_solution(_rws_two_wire(bond(z)))
            @test abs(start["two.2"]) <= RWS_START_RTOL * v_two
            @test abs(abs(start["two.1"]) - v_two) <= RWS_START_RTOL * v_two
        end
    end
    # Just above it and far above it: the line is a shunt and leaves no trace.
    without = start_and_solution(_rws_two_wire(earthing))
    for z in (2.2, 3000.0)
        @test start_and_solution(_rws_two_wire(earthing * "\n" * shunt(z))) == without
    end
    # Below 1.92 ohm the reactor alone is taken for an earth: the neutral starts
    # at zero and the phase at the winding voltage.
    solid = "New Reactor.g bus1=two.2 bus2=two.0 phases=1 r=1 x=0"
    for start in start_and_solution(_rws_two_wire(solid))
        @test abs(start["two.2"]) <= RWS_START_RTOL * v_two
        @test abs(abs(start["two.1"]) - v_two) <= RWS_START_RTOL * v_two
    end
    # A known limit: an element to earth gives the bus an earth terminal, the
    # start then takes the unlabeled neutral for a phase, and it no longer starts
    # at zero. The power flow still reaches the OpenDSS solution.
    for start in start_and_solution(_rws_two_wire(solid * "\n" * shunt(3000.0)))
        @test abs(start["two.2"]) > RWS_START_RTOL * v_two
    end
end

# A single-phase unit whose neutrals have no neutral label and are earthed through
# 0.1 ohm on both sides, as after a round trip. The start does not know the voltage
# across its windings, so a shunt line across one must not count.
_rws_unlabeled_unit(windings, rest) = _rws_deck(_RWS_TWO_WINDING, """
    New Line.tee bus1=hv.1 bus2=h2.1 phases=1 length=1 units=km r1=0.3 x1=0.4 r0=0.3 x0=0.4 c1=0 c0=0
    New Reactor.gh bus1=h2.2 bus2=h2.0 phases=1 r=0.1 x=0
    New Transformer.s phases=1 $windings ppm_antifloat=0
    $rest""")
const _RWS_ACROSS = [
    "beyond a jumper" => _rws_unlabeled_unit(
        "windings=2 buses=[h2.1.2 lv.1.2] conns=[wye wye] kvs=[7.2 0.277] kvas=[50 50] xhl=2", """
        New Reactor.gl bus1=lv.2 bus2=lv.0 phases=1 r=0.1 x=0
        New Line.jumper bus1=lv.2 bus2=lv.3 phases=1 length=1 units=m r1=1e-5 x1=1e-5 r0=1e-5 x0=1e-5 c1=0 c0=0
        New Line.shunt bus1=lv.1 bus2=lv.3 phases=1 length=1 units=m r1=100 x1=0 r0=100 x0=0 c1=0 c0=0
        New Load.s bus1=lv.1.2 phases=1 kv=0.277 kw=10 kvar=2 vminpu=0 vmaxpu=2"""),
    "outer legs of a center-tap unit" => _rws_unlabeled_unit(
        "windings=3 buses=[h2.1.2 lv.1.3 lv.3.2] conns=[wye wye wye] kvs=[7.2 0.12 0.12] kvas=[50 50 50] xhl=2 xht=2 xlt=1.3", """
        New Reactor.gl bus1=lv.3 bus2=lv.0 phases=1 r=0.1 x=0
        New Line.shunt bus1=lv.1 bus2=lv.2 phases=1 length=1 units=m r1=100 x1=0 r0=100 x0=0 c1=0 c0=0
        New Load.s bus1=lv.1.3 phases=1 kv=0.12 kw=5 kvar=1 vminpu=0 vmaxpu=2"""),
]
@testset "Shunt line across an unlabeled winding, against OpenDSS" begin
    for (what, deck) in _RWS_ACROSS
        @testset "$what" begin
            mktempdir() do dir
                path = joinpath(dir, "case.dss"); write(path, deck)
                _rws_check_original(path; start_rtol=nothing)
                net = from_dss(path)
                without = deepcopy(net); delete!(without["line"], "shunt")
                for per_unit in (false, true)
                    @test _rws_starts(net, per_unit) == _rws_starts(without, per_unit)
                end
            end
        end
    end
end

# A 1.2 Mvar reactor written as a line passes for a jumper. The phase it hangs on
# is not earthed by it, so a line from that phase can still be a supply.
@testset "Only supply next to a large reactor, against OpenDSS" begin
    deck = _rws_only_supply(5.9, """
        New Line.reactor bus1=mv.1 bus2=mv.0 phases=1 length=1 units=m r1=0 x1=4.8 r0=0 x0=4.8 c1=0 c0=0
        $(_rws_load("b", "far.2", 2.4, 60, 20))""")
    mktempdir() do dir
        path = joinpath(dir, "case.dss")
        write(path, replace(deck, "kvas=[1000 1000]" => "kvas=[10000 10000]"))
        _rws_check_original(path; start_rtol=RWS_LARGE_REACTOR_START_RTOL)
    end
end

@testset "Power drawn by a within-bus line" begin
    ext = Base.get_extension(BMOPFTools, :BMOPFOpfExt)
    line(z...) = Dict{String,Any}("R_series_$(i)_$(j)" => i == j ? z[i] : 0.0
                                  for i in eachindex(z), j in eachindex(z))
    draw(l, v=2000.0, s=1.0, n=1; codes=Dict{String,Any}()) =
        ext._within_bus_draw(l, codes, v, s, n)
    # 2000 V across 4 ohm is 1 MVA; conductor by conductor.
    @test draw(line(4.0, 4000.0), 2000.0, 1.0, 2) ≈ [1e6, 1e3]
    @test draw(line(0.0)) == [Inf]
    # The same line in per unit, on any power base.
    for s_base in (1e3, 1e8), z in (0.01, 4.0, 3000.0)
        @test draw(line(z * s_base / 2000.0^2), 1.0, s_base) ≈ draw(line(z))
    end
    # A linecode counts with the line's length.
    coded = Dict{String,Any}("linecode" => "lc", "length" => 1000.0)
    lc = Dict{String,Any}("lc" => Dict{String,Any}("X_series_1_1" => 0.004))
    @test draw(coded; codes=lc) ≈ [1e6]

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
            # A shunt written as a line to earth adds nothing to the start, bit for bit.
            shunted = deepcopy(net)
            shunted["line"]["core"] = merge(line(3000.0), Dict{String,Any}(
                "bus_from" => "mv", "bus_to" => "mv",
                "terminal_map_from" => ["a"], "terminal_map_to" => ["n_ref"]))
            @test _rws_starts(shunted, per_unit) == base
        end
    end

    # The neutral of a two-wire bus has no neutral label. A jumper to earth sets
    # its start to zero volts.
    deck = replace(_rws_deck(_RWS_TWO_WINDING, """
        New Transformer.s phases=1 windings=2 buses=[mv.1.0 lv.1.2] conns=[wye wye] kvs=[2.4 0.24] kvas=[50 50] xhl=2 ppm_antifloat=0
        New Line.bond bus1=lv.2 bus2=lv.0 phases=1 length=1 units=m r1=1e-6 x1=1e-6 r0=1e-6 x0=1e-6 c1=0 c0=0
        New Load.s bus1=lv.1.2 phases=1 kv=0.24 kw=10 kvar=2 vminpu=0 vmaxpu=2"""), "0.48]" => "0.416]")
    mktempdir() do dir
        path = joinpath(dir, "case.dss"); write(path, deck)
        net = from_dss(path)
        @test !("n" in net["bus"]["lv"]["terminal_names"])
        for per_unit in (false, true)
            start = _rws_starts(net, per_unit)
            @test abs(start["lv.2"]) <= RWS_START_RTOL * 240
            @test abs(abs(start["lv.1"]) - 240) <= RWS_START_RTOL * 240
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
    limit = ext.WITHIN_BUS_JUMPER_MIN_VA / 2000.0^2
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
