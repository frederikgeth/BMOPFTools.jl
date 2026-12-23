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

# Whether every neutral conductor is still labeled as one. The round trip renames
# the neutral of a bus with fewer than three phases, and the start then takes it
# for a phase: the windings of such a unit can start off nominal (120 V legs
# at 106 V to 197 V). The starts of those decks are therefore not checked; their solved
# voltages are.
_rws_neutrals_kept(source, net) = all(source["bus"]) do (bus, record)
    !("n" in record["terminal_names"]) || "n" in net["bus"][bus]["terminal_names"]
end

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
# phases. The neutral is an ordinary terminal after the round trip.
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
            if _rws_neutrals_kept(source, net)
                @test _rws_check_starts(_rws_starts(net, per_unit), unloaded, node_map) > 0
            end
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
    limit = 2000.0^2 / ext.WITHIN_BUS_JUMPER_MIN_VA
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
