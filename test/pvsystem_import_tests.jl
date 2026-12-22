# pvsystem_import_tests.jl
#
# An OpenDSS PVSystem, imported with from_dss, solved, and compared with what
# OpenDSS reports for the same deck. The imported record is used as it is: only
# p_min is raised to the imported p_max, because the active power of an IBR is a
# decision and OpenDSS runs the unit at its available power. Its terminal map,
# ratings and power-factor profile are never edited, so a conversion error
# cannot be repaired by the test.

const _PVI_ATOL_VA = 1.0   # as the hand-built PVSystem comparisons (1 W, 1 var)
const _PVI_KVA = 20.0
const _PVI_PMPP_KW = 9.0

# name => (OpenDSS connection, IBR topology, terminal map after import)
const _PVI_CONNECTIONS = [
    "one phase to earth (node 0 implied)" =>
        ("phases=1 bus1=lb.1 kv=0.24", "SINGLE_PHASE", ["a", "n_ref"]),
    "one phase to earth (node 0 written)" =>
        ("phases=1 bus1=lb.2.0 kv=0.24", "SINGLE_PHASE", ["b", "n_ref"]),
    "one phase to neutral" =>
        ("phases=1 bus1=lb.1.4 kv=0.24", "SINGLE_PHASE", ["a", "n"]),
    "phase to phase" =>
        ("phases=1 bus1=lb.1.2 kv=0.415", "SINGLE_PHASE", ["a", "b"]),
    "wye to earth" =>
        ("phases=3 conn=wye bus1=lb.1.2.3 kv=0.415", "FOUR_LEG", ["a", "b", "c", "n_ref"]),
    "wye to neutral" =>
        ("phases=3 conn=wye bus1=lb.1.2.3.4 kv=0.415", "FOUR_LEG", ["a", "b", "c", "n"]),
    "delta" =>
        ("phases=3 conn=delta bus1=lb.1.2.3 kv=0.415", "THREE_LEG", ["a", "b", "c"]),
]

function _pvi_deck(path, connection, pf; irradiance=1.0)
    write(path, """
    Clear
    Set DefaultBaseFrequency=50
    New Circuit.c basekv=0.415 pu=1.0 phases=3 bus1=src.1.2.3 model=ideal
    New Reactor.earth phases=1 bus1=src.4 bus2=src.0 R=0.001 X=0
    New Linecode.lc nphases=4 basefreq=50 units=km
    ~ rmatrix=(0.40 | 0.05 0.40 | 0.05 0.05 0.40 | 0.05 0.05 0.05 0.40)
    ~ xmatrix=(0.30 | 0.10 0.30 | 0.10 0.10 0.30 | 0.10 0.10 0.10 0.30)
    ~ cmatrix=(0 | 0 0 | 0 0 0 | 0 0 0 0)
    New Line.l bus1=src.1.2.3.4 bus2=lb.1.2.3.4 linecode=lc length=0.3 units=km
    New PVSystem.pv $connection kVA=$_PVI_KVA Pmpp=$_PVI_PMPP_KW pf=$pf
    ~ irradiance=$irradiance %cutin=0 %cutout=0 VarFollowInverter=yes Vminpu=0.5 Vmaxpu=1.5
    Set VoltageBases=[0.415]
    CalcVoltageBases
    Set tolerance=1e-10
    Solve
    """)
    return path
end

_pvi_import(path) = redirect_stderr(() -> from_dss(path), devnull)

# Power the unit injects, summed over its coils [VA].
_pvi_injected(result) = sum(complex(c["pg"], c["qg"])
                            for c in values(result["ibr"]["pv"]) if haskey(c, "pg"))

@testset "PVSystem import — connection and ratings" begin
    mktempdir() do dir
        for (name, (connection, topology, terminals)) in _PVI_CONNECTIONS
            net = _pvi_import(_pvi_deck(joinpath(dir, "pv.dss"), connection, 0.95))
            pv = net["ibr"]["pv"]
            n = topology == "SINGLE_PHASE" ? 1 : 3
            @testset "$name" begin
                @test pv["topology"] == topology
                @test pv["terminal_map"] == terminals
                @test issubset(terminals, net["bus"]["lb"]["terminal_names"])
                @test sum(pv["s_max"]) ≈ 1e3 * _PVI_KVA rtol=RTOL_IDENTITY
                @test sum(pv["p_max"]) ≈ 1e3 * _PVI_PMPP_KW rtol=RTOL_IDENTITY
                @test length(pv["s_max"]) == length(pv["p_max"]) == n
                @test !any(f -> f.code == "E.INT.UNKNOWN_TERMINAL",
                           analyze(net).findings)
            end
        end
    end
end

@testset "PVSystem import — power-factor sign conversion" begin
    profile(pf) = Dict{String,Any}("power_factor" => Dict{String,Any}("pf" => pf))
    doc(pf) = Dict{String,Any}("control_profile" => Dict{String,Any}("p" => profile(pf)))
    converted(pf) = BMOPFTools._powerio_bmopf_to_draft!(doc(pf))
    read_pf(net) = net["control_profile"]["p"]["power_factor"]["pf"]
    record(net) = net["_meta"]["powerio_bmopf_dialect"]["sign_reversed_fields"]
    for pf in (0.95, -0.95)
        net = converted(pf)
        @test read_pf(net) == -pf
        @test record(net) == ["control_profile.p.power_factor.pf"]
    end
    # Unity has no direction. A value that is no power factor is not touched.
    for pf in (1, -1, 0, 1.2, NaN, "0.95")
        net = converted(pf)
        @test isequal(read_pf(net), pf)
        @test isempty(record(net))
    end
    # A profile without a power factor passes through, and the input is kept.
    curves = Dict{String,Any}("v" => Dict{String,Any}("volt_var" => Dict{String,Any}()),
                              "p" => profile(0.9))
    out, ids = BMOPFTools._reverse_power_factor_sign(curves)
    @test ids == ["p"]
    @test out["v"] == curves["v"]
    @test curves["p"]["power_factor"]["pf"] == 0.9
end

@testset "PVSystem import — node 0 without a declared reference" begin
    ibr(tm) = Dict{String,Any}("ibr" => Dict{String,Any}("pv" =>
        Dict{String,Any}("bus" => "b", "terminal_map" => tm)))
    resolve(tm, refs) = BMOPFTools._resolve_ibr_node_zero!(ibr(tm), refs)["ibr"]["pv"]["terminal_map"]
    @test resolve(["1", "0"], Dict("b" => ["5"])) == ["1", "5"]
    @test resolve(["1", "4"], Dict("b" => ["5"])) == ["1", "4"]
    # No reference, or more than one: nothing is guessed.
    @test resolve(["1", "0"], Dict{String,Vector{String}}()) == ["1", "0"]
    @test resolve(["1", "0"], Dict("b" => ["5", "6"])) == ["1", "0"]
end

@testset "PVSystem import — controls that are not carried over are reported" begin
    mktempdir() do dir
        path = joinpath(dir, "pv.dss")
        connection = "phases=1 bus1=lb.1.4 kv=0.24"
        # A fixed reactive setpoint has no BMOPF counterpart.
        deck = read(_pvi_deck(path, connection, 0.95), String)
        write(path, replace(deck, "pf=0.95" => "kvar=2"))
        net = _pvi_import(path)
        @test !haskey(net["ibr"]["pv"], "control_profile")
        # `kv` is dropped from every unit under the same code, and the record names
        # the field only in its message, so look for the quoted field name.
        drops_kvar(case) = any(d -> d["code"] == "EMIT.BMOPF.FIELD_DROPPED" &&
                                    occursin("`kvar`", d["message"]),
                               case["_meta"]["powerio_diagnostic_details"])
        @test drops_kvar(net)
        write(path, deck)
        @test !drops_kvar(_pvi_import(path))
        io = IOBuffer(); write_bmopf(net, io)
        restored = parse_bmopf(String(take!(io)); from_string=true)
        for case in (net, restored)
            @test any(f -> f.code == "EMIT.BMOPF.FIELD_DROPPED" &&
                           f.component_type == :ibr && f.component_id == "pv",
                      analyze(case).findings)
        end
        # A volt-var curve is imported in a unit the solvers refuse.
        write(path, replace(deck, "Set VoltageBases" => """
            New XYCurve.vv npts=4 xarray=[0.5 0.9 1.1 1.5] yarray=[1 1 -1 -1]
            New InvControl.ic DERList=[PVSystem.pv] mode=VOLTVAR vvc_curve1=vv
            Set VoltageBases"""))
        net = _pvi_import(path)
        @test any(f -> f.code == "E.INT.DROOP_UNSUPPORTED", analyze(net).findings)
        @test_throws ArgumentError solve_pf(net; optimizer=Ipopt.Optimizer)
    end
end

@testset "PVSystem import — terminal power and voltages against OpenDSS" begin
    mktempdir() do dir
        for (name, (connection, _, _)) in _PVI_CONNECTIONS, pf in (0.95, -0.95, 1.0)
            @testset "$name, pf=$pf" begin
                path = _pvi_deck(joinpath(dir, "pv.dss"), connection, pf)
                volts, powers = _ods_pv(path)
                S = -1e3 * sum(powers)
                # The deck does what its power factor says: OpenDSS injects
                # reactive power for pf > 0 and absorbs it for pf < 0.
                q = pf == 1.0 ? 0.0 : sign(pf) * 1e3 * _PVI_PMPP_KW * tan(acos(abs(pf)))
                @test S ≈ complex(1e3 * _PVI_PMPP_KW, q) atol=_PVI_ATOL_VA

                net = _pvi_import(path)
                net["ibr"]["pv"]["p_min"] = copy(net["ibr"]["pv"]["p_max"])
                # The record also has to survive serialization.
                io = IOBuffer(); write_bmopf(net, io)
                net = parse_bmopf(String(take!(io)); from_string=true)
                for per_unit in (true, false)
                    res = solve_pf(net; optimizer=Ipopt.Optimizer, per_unit,
                                   solver_options=("print_level" => 0,))
                    @test res["termination_status"] in SOLVED_STATUSES
                    @test _pvi_injected(res) ≈ S atol=_PVI_ATOL_VA
                    solved = Dict{String,ComplexF64}(
                        "lb.$node" => complex(res["bus"]["lb"][t]["vr"], res["bus"]["lb"][t]["vi"])
                        for (t, node) in ("a" => 1, "b" => 2, "c" => 3, "n" => 4))
                    _cmp_volts(filter(kv -> haskey(solved, first(kv)), volts), solved;
                               label="pv import $name pf=$pf pu=$per_unit: ")
                end
            end
        end
    end
end

@testset "PVSystem import — available power limits the dispatch" begin
    mktempdir() do dir
        path = joinpath(dir, "pv.dss")
        # 0.5: below the panel rating. 1.2: OpenDSS holds the unit at Pmpp.
        for (name, irradiance, limited) in (("wye to neutral", 0.5, true),
                                           ("one phase to neutral", 0.5, true),
                                           ("one phase to neutral", 1.2, false))
            connection = first(Dict(_PVI_CONNECTIONS)[name])
            _pvi_deck(path, connection, 0.95; irradiance)
            _, powers = _ods_pv(path)
            produced = -1e3 * real(sum(powers))
            @test produced ≈ 1e3 * _PVI_PMPP_KW * min(irradiance, 1.0) atol=_PVI_ATOL_VA
            net = _pvi_import(path)
            pv = net["ibr"]["pv"]
            @test sum(pv["p_max"]) ≈ produced atol=_PVI_ATOL_VA
            @test pv["p_avail"] ≈ 1e3 * _PVI_PMPP_KW * irradiance rtol=RTOL_IDENTITY
            @test haskey(net["_meta"], "opendss_pv_available_power") == limited
            # With a price on grid energy the OPF takes all the power there is.
            for source in values(net["voltage_source"])
                source["cost"] = fill(0.3, length(source["v_magnitude"]))
            end
            res = solve_opf(net; optimizer=Ipopt.Optimizer,
                            solver_options=("print_level" => 0,))
            @test res["termination_status"] in SOLVED_STATUSES
            @test real(_pvi_injected(res)) ≈ produced atol=_PVI_ATOL_VA
        end
    end
end

# An import error and an export error of opposite sign cancel in a DSS round
# trip, so the export is also checked from a case written in this package's
# own convention (pf < 0 injects).
@testset "PVSystem export — power-factor direction in OpenDSS" begin
    mktempdir() do dir
        path = _pvi_deck(joinpath(dir, "pv.dss"), "phases=3 conn=wye bus1=lb.1.2.3.4 kv=0.415", 1.0)
        out = joinpath(dir, "out.dss")
        for pf in (-0.95, 0.95)
            net = _pvi_import(path)
            net["control_profile"]["pv_pf"]["power_factor"]["pf"] = pf
            before = deepcopy(net)
            redirect_stderr(() -> to_dss(net, out; allow_unverified_ratings=true), devnull)
            @test net == before
            _, powers = _ods_pv(out)
            @test -1e3 * sum(imag, powers) ≈
                  -sign(pf) * 1e3 * _PVI_PMPP_KW * tan(acos(abs(pf))) atol=_PVI_ATOL_VA
        end
    end
end
