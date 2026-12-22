# solve_pf on a network that went through to_dss and from_dss again. PowerIO
# writes a transformer's core shunt as a line of a few kilo-ohm from each phase
# to the neutral or to earth on the same bus. The voltage start must not read
# such a line as "phase at neutral voltage": the solve then reached a
# low-voltage solution, about 2300 V from OpenDSS's on a 2400 V node.
# Runs inside the OpenDSS block of runtests.jl, after opendss_oracle_helpers.jl.
using Test, BMOPFTools, OpenDSSDirect, Ipopt, JuMP

const _RWS_NODE = Dict("a" => "1", "b" => "2", "c" => "3", "n" => "4", "n_ref" => "0")

# The start against OpenDSS's solution of the same deck without load, relative.
# The start neglects the drop of the no-load current (0.5 % of rating) and, at
# the jumpered node, the weak prior shifts it by 3e-4. The faulty start was at a
# fifth of nominal, 0.8 away.
const RWS_START_RTOL = 2e-3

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

const _RWS_DECKS = [
    "two-winding, core shunt to earth" => _rws_deck(_RWS_TWO_WINDING,
        _rws_load("b", "mv.2", 2.4, 60, 20)),
    # The neutrals are conductors earthed through 0.05 ohm, so the core shunt
    # runs from each phase to a neutral that is not held at zero volts.
    "three-winding, core shunt to neutral" => _rws_deck(_RWS_THREE_WINDING, """
        New Reactor.gh bus1=hv.4 bus2=hv.0 phases=1 r=0.05 x=0
        New Reactor.gm bus1=mv.4 bus2=mv.0 phases=1 r=0.05 x=0
        New Reactor.gl bus1=lv.4 bus2=lv.0 phases=1 r=0.05 x=0
        $(_rws_load("b", "mv.2", 2.4, 60, 20))
        $(_rws_load("t", "lv.1", 0.277, 50, 10))"""),
    # The opposite case: a within-bus line that does carry the voltage. Node 2
    # of `far` is supplied only through a jumper from node 1, so its angle is
    # that of phase a, not the usual -120 degrees of a node 2.
    "jumper within a bus" => _rws_deck(_RWS_TWO_WINDING, """
        New Line.lateral bus1=mv.1 bus2=far.1 phases=1 length=1 units=km r1=0.3 x1=0.4 r0=0.3 x0=0.4 c1=0 c0=0
        New Line.jumper bus1=far.1 bus2=far.2 phases=1 length=1 units=m r1=0.0001 x1=0.0001 r0=0.0001 x0=0.0001 c1=0 c0=0
        $(_rws_load("b", "far.2", 2.4, 60, 20))"""),
]

@testset "Power flow after to_dss and from_dss against OpenDSS" begin
    for (label, deck) in _RWS_DECKS
        @testset "$label" begin
            mktempdir() do dir
                original = joinpath(dir, "original.dss"); write(original, deck)
                exported = joinpath(dir, "exported.dss")
                text, _ = to_dss(from_dss(original); allow_unverified_ratings=true)
                write(exported, text)
                reference = _ods_volts(original)
                unloaded = _ods_volts_loadmult(original, 0)
                # The export is right in OpenDSS itself.
                _cmp_volts(reference, _ods_volts(exported); label="$label, export: ")

                net = from_dss(exported)
                # The case must hold what it is about: the core shunt as lines
                # within the MV bus.
                @test count(l -> l["bus_from"] == l["bus_to"] == "mv", values(net["line"])) == 3

                for per_unit in (false, true)
                    ctx = build_opf_model(net; optimizer=Ipopt.Optimizer, per_unit)
                    start(v) = something(start_value(v), 0.0)
                    for ((bus, terminal), vr) in ctx.vars[:vr]
                        node = "$bus.$(get(_RWS_NODE, terminal, terminal))"
                        haskey(unloaded, node) && terminal in ("a", "b", "c") || continue
                        base = per_unit ? ctx.bases.v_base[bus] : 1.0
                        v0 = base * complex(start(vr), start(ctx.vars[:vi][(bus, terminal)]))
                        @test abs(v0 - unloaded[node]) <= RWS_START_RTOL * abs(unloaded[node])
                    end
                    evidence = opf_diagnostic_schema(ctx).initialization
                    @test evidence["equation_count_by_kind"]["within_bus_line"] >= 3
                    # A shunt's own drop is reported by kind, not as an error
                    # of the transport.
                    @test evidence["maximum_normalized_residual_by_kind"]["within_bus_line"] > 0.1
                    @test evidence["maximum_normalized_physics_residual"] < 1e-5

                    res = solve_pf(net; per_unit)
                    @test res["termination_status"] in SOLVED_STATUSES
                    volts = Dict("$b.$(get(_RWS_NODE, t, t))" => complex(v["vr"], v["vi"])
                                 for (b, ts) in res["bus"] for (t, v) in ts)
                    _cmp_volts(reference, volts; label="$label, pu=$per_unit: ")
                end
            end
        end
    end
end
