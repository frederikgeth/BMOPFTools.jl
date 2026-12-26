# A source off its nominal keeps its impedance through from_dss and to_dss: OpenDSS
# solves the original deck and the exported one (issue #900). Writing the nominal as
# `basekv` without scaling `mvasc3` changes the ohms by 1/pu^2.
# The loads state a wide voltage band, so they stay constant-power in both decks.
# The tolerance is absolute alone: the default 2000 MVA source moves the far end by
# only 0.5 V when it is wrong, which 2e-4 relative (1.3 V) would accept.
# Requires opendss_oracle_helpers.jl.

@testset "OpenDSS solution of an exported source" begin
    for impedance in ("mvasc3=50 mvasc1=52.5", "mvasc3=200 mvasc1=210 x1r1=2 x0r0=1.5", "",
                      "isc3=3000 isc1=3100", "z1=[0.5,2.0] z0=[0.6,3.0]", "r1=0.5 x1=2 r0=0.6 x0=3"),
        pu in (0.95, 1.05)

        mktempdir() do dir
            original, exported = joinpath(dir, "original.dss"), joinpath(dir, "exported.dss")
            write(original, """
            Clear
            New Circuit.c basekv=11 pu=$pu phases=3 $impedance
            New Line.l bus1=sourcebus bus2=far r1=0.3 x1=0.3 r0=0.6 x0=1 c1=0 c0=0 length=1 units=km
            New Load.three bus1=far phases=3 kv=11 kw=3000 kvar=0 vminpu=0.5 vmaxpu=1.5
            New Load.one bus1=far.1 phases=1 kv=6.35 kw=600 kvar=0 vminpu=0.5 vmaxpu=1.5
            Set voltagebases=[11]
            Calcvoltagebases
            Solve
            """)
            to_dss(from_dss(original), exported; allow_unverified_ratings=true)
            # The export states the nominal, not the set-point: line to line on a
            # three-phase source, per phase where it writes one source per phase.
            deck = match(r"(?im)^New Circuit\.\S+ phases=([13]) .*basekv=(\S+) pu=(\S+)",
                         read(exported, String))
            @test parse(Float64, deck[2]) ≈ (deck[1] == "3" ? 11 : 11 / sqrt(3)) rtol=RTOL_IDENTITY
            @test parse(Float64, deck[3]) ≈ pu rtol=RTOL_IDENTITY
            expected, actual = _ods_volts(original), _ods_volts(exported)
            for node in ("sourcebus.1", "sourcebus.2", "sourcebus.3", "far.1", "far.2", "far.3")
                @test actual[node] ≈ expected[node] atol=ORACLE_PF_ATOL_V
            end
        end
    end
end
