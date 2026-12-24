# The per-unit voltage bases against OpenDSS (issue #900). At no load a unit's
# two sides stand in the open-circuit ratio of its windings, so correct bases
# read 1.0 on every phase conductor on both sides, and their ratio is the ratio
# of the phase voltages OpenDSS solves for the same deck with its loads
# disabled. Before the fix, the far side read √3 or 1/√3. Requires
# opendss_oracle_helpers.jl.

# At no load only the excitation current and the grounding impedances move a
# phase from nominal, and the SWER units' declared 22/12.7 kV and 12.7 kV round
# √3. Half a percent admits both and is 80 times below the error of 0.42 to 0.73.
const NO_LOAD_NOMINAL_RTOL = 5e-3

@testset "Voltage bases against the OpenDSS open-circuit ratio" begin
    data(parts...) = joinpath(@__DIR__, "data", parts...)
    mktempdir() do dir
        # An 11 kV rural service: a single_phase unit across two phases, with a
        # 10 MΩ leakage to earth, which does not hold a phase at earth.
        rural = joinpath(dir, "rural.dss")
        write(rural, """
            Clear
            Set DefaultBaseFreq=50
            New Circuit.c phases=3 bus1=hv.1.2.3 basekv=11 pu=1 model=ideal
            New Transformer.t phases=1 windings=2 buses=(hv.1.2, lv.1.4) conns=(delta,wye) kvs=(11,0.24) kvas=(25,25) %Rs=(0.5,0.5) xhl=4
            New Reactor.g phases=1 bus1=lv.4 bus2=lv.0 r=0.001 x=0
            New Reactor.leak phases=1 bus1=hv.1 bus2=hv.0 r=1e7 x=0
            New Load.l phases=1 bus1=lv.1.4 kv=0.24 kw=5 kvar=1 model=1 vminpu=0 vmaxpu=2
            Set VoltageBases=[11, 0.4]
            CalcVoltageBases
            Solve
            """)
        # A 480 V secondary with one end earthed through a reactor: undecided by
        # the terminal roles, and the raw ratio is the right one.
        # The impedance may be a resistor, a reactor or a line, beside a leakage.
        earthings = ("New Reactor.g phases=1 bus1=w.2 bus2=w.0 r=0.001 x=0",
                     "New Reactor.g phases=1 bus1=w.2 bus2=w.0 r=0 x=0.001",
                     "New Reactor.g phases=1 bus1=w.2 bus2=w.0 r=0.001 x=0\nNew Reactor.leak phases=1 bus1=w.1 bus2=w.0 r=1e6 x=0",
                     "New Line.g phases=1 bus1=w.2 bus2=w.0 r1=0.001 x1=0 r0=0.001 x0=0 c1=0 c0=0 length=1")
        earthed = [joinpath(dir, "earthed$i.dss") for i in eachindex(earthings)]
        foreach((path, earthing) -> write(path, """
            Clear
            Set DefaultBaseFreq=50
            New Circuit.c phases=3 bus1=hv.1.2.3 basekv=0.4 pu=1 model=ideal
            New Transformer.up phases=1 windings=2 buses=(hv.1.0, w.1.2) conns=(wye,delta) kvs=(0.23094,0.48) kvas=(5,5) %Rs=(0.5,0.5) xhl=4
            $earthing
            New Load.l phases=1 bus1=w.1.2 kv=0.48 kw=1 kvar=0.2 model=1 vminpu=0 vmaxpu=2
            Set VoltageBases=[0.4, 0.8314]
            CalcVoltageBases
            Solve
            """), earthed, earthings)
        for path in (rural, earthed..., data("pf_comparison", "pf_3wdg_dyn.dss"), data("pf_comparison", "pf_4wdg_dyyn.dss"),
                     data("pf_comparison", "pf_3wdg_unequal_kva.dss"), data("SWER", "Master.dss"),
                     data("transformer_neutral_grounding", "single_phase_nwinding_rneut.dss"),
                     data("transformer_neutral_grounding", "three_winding_rneut.dss"))
            net = from_dss(path)
            delete!(net, "load")
            v_base = BMOPFTools._compute_classic_bases(net, 1e6).v_base
            result = solve_pf(net; optimizer=Ipopt.Optimizer)
            @test result["termination_status"] in SOLVED_STATUSES

            OpenDSSDirect.dss("Clear")
            OpenDSSDirect.dss("Redirect \"$path\"")
            OpenDSSDirect.dss("BatchEdit Load..* enabled=no")
            OpenDSSDirect.dss("Solve")
            _ods_require_converged("$(basename(path)) at no load")
            open_circuit = _ods_node_voltages()

            phases = Dict("a" => "1", "b" => "2", "c" => "3")
            vm(b, t) = abs(open_circuit["$b.$(phases[t])"])
            source = only(bus for (_, vs) in net["voltage_source"] for bus in (vs["bus"],))
            checked = 0
            for (bus, terminals) in result["bus"], (t, v) in terminals
                haskey(phases, t) && haskey(open_circuit, "$bus.$(phases[t])") || continue
                path in earthed && bus == "w" && t == "b" && continue   # the earthed end
                @test v["vm"] / v_base[bus] ≈ 1 rtol=NO_LOAD_NOMINAL_RTOL
                @test vm(bus, t) / v_base[bus] ≈ 1 rtol=NO_LOAD_NOMINAL_RTOL
                checked += 1
            end
            # Both sides of the unit were compared, not only the source.
            @test checked >= 4
            @test haskey(v_base, source)
        end

        # Coils between two phases that are not 120° apart, and one that is beside
        # an earthing transformer. `per_nominal` is the ratio of the open-circuit
        # voltage OpenDSS solves to the base of the 24 V side: 1 where the
        # factor is decided, 2 where the raw ratio is kept on split-phase legs
        # (a coil across them has twice their voltage to the center tap).
        high_leg = """
            Clear
            Set DefaultBaseFreq=60
            New Circuit.c phases=3 bus1=hv.1.2.3 basekv=12.47 pu=1 model=ideal
            New Transformer.light phases=1 windings=3 buses=(hv.1.0, lv.1.0, lv.0.2) conns=(wye,wye,wye) kvs=(7.2,0.12,0.12) kvas=(50,50,50) %Rs=(0.5,1,1) xhl=2 xht=2 xlt=1.3
            """
        control = """
            New Transformer.ctl phases=1 windings=2 buses=(lv.1.2, ctl.1.0) conns=(delta,wye) kvs=(0.24,0.024) kvas=(5,5) %Rs=(0.5,0.5) xhl=4
            Set VoltageBases=[12.47, 0.208, 0.0416]
            CalcVoltageBases
            Solve
            """
        power = "New Transformer.power phases=1 windings=2 buses=(hv.2.0, lv.2.3) conns=(wye,delta) kvs=(7.2,0.24) kvas=(25,25) %Rs=(0.5,0.5) xhl=2\n"
        # A wye-delta unit whose secondary is earthed through a ZN transformer of
        # three single-phase units, with magnetizing branches.
        zn_legs = join("New Transformer.z$k phases=1 windings=2 buses=(lv.$k.$(k + 4), lv.4.$(mod1(k - 1, 3) + 4)) " *
            "conns=(wye,wye) kvs=(0.133333,0.133333) kvas=(50,50) %Rs=(0.4,0.4) xhl=3 ppm_antifloat=0 %imag=0.5 %noloadloss=0.2\n" for k in 1:3)
        zn = """
            Clear
            Set DefaultBaseFreq=50
            New Circuit.c phases=3 bus1=hv.1.2.3 basekv=11 pu=1 model=ideal
            New Transformer.t phases=3 windings=2 buses=(hv.1.2.3, lv.1.2.3) conns=(wye,delta) kvs=(11,0.4) kvas=(500,500) %Rs=(0.5,0.5) xhl=4 ppm_antifloat=0 %imag=0.5 %noloadloss=0.2
            $(zn_legs)New Reactor.g phases=1 bus1=lv.4 bus2=lv.0 r=0.5 x=0.2
            New Transformer.ctl phases=1 windings=2 buses=(lv.1.2, ctl.1.0) conns=(delta,wye) kvs=(0.4,0.024) kvas=(1,1) %Rs=(0.5,0.5) xhl=3
            Set VoltageBases=[11, 0.4, 0.0416]
            CalcVoltageBases
            Solve
            """
        for (name, deck, per_nominal, reasons) in (
                ("zn", zn, 1, []),
                ("split", high_leg * control, 2, [("ctl", "split_phase")]),
                # The base of `lv` is 240 V here, twice the voltage of a leg.
                ("high_leg", high_leg * power * control, 1, [("ctl", "split_phase"), ("power", "split_phase")]))
            path = joinpath(dir, "$name.dss")
            write(path, deck)
            bases = BMOPFTools._compute_classic_bases(from_dss(path), 1e6)
            @test sort!([(r["id"], r["reason"]) for r in bases.v_base_assumptions]) == reasons
            OpenDSSDirect.dss("Clear")
            OpenDSSDirect.dss("Redirect \"$path\"")
            _ods_require_converged(name)
            volts = _ods_node_voltages()
            @test abs(volts["ctl.1"]) / bases.v_base["ctl"] ≈ per_nominal rtol=NO_LOAD_NOMINAL_RTOL
            @test abs(volts["lv.1"]) / bases.v_base["lv"] ≈ (name == "high_leg" ? 0.5 : 1) rtol=NO_LOAD_NOMINAL_RTOL
        end
    end
end
