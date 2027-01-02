# `E.INT.NO_RETURN_PATH`: `analyze` reports the devices that `solve_pf` refuses because their
# current has no way back, and no others. Whether a case has an operating point follows from
# Kirchhoff's current law on the few conductors of each case; the solver is asked as well.

using JSON3

const _RP_CODE = "E.INT.NO_RETURN_PATH"
_rp_fixture() = parse_bmopf(joinpath(@__DIR__, "fixtures", "negative", "no-return-path.json"))
_rp_load(bus, map, p=[1e3]; kw...) = Dict{String,Any}("bus" => bus, "terminal_map" => map,
    "configuration" => length(map) == 2 ? "SINGLE_PHASE" : "WYE", "p_nom" => p, "q_nom" => 0.3 .* p,
    (string(k) => v for (k, v) in kw)...)
# The fixture with other names, conductors of the line, earthed terminals and loads. The line
# joins s, the source bus, to m.
function _rp_case(names=["a", "b", "c", "n"]; line=names, grounded=String[], declared=false,
                  loads=[_rp_load("m", names[[1, 4]])])
    net = _rp_fixture()
    foreach(b -> b["terminal_names"] = names, values(net["bus"]))
    net["bus"]["s"]["perfectly_grounded_terminals"] = grounded
    net["voltage_source"]["v"]["terminal_map"] = names[1:3]
    foreach(k -> net["line"]["x"][k] = line, ("terminal_map_from", "terminal_map_to"))
    filter!(kv -> parse(Int, last(kv.first)) <= length(line), net["linecode"]["lc"])
    net["load"] = Dict{String,Any}("l$k" => l for (k, l) in enumerate(loads))
    declared && (net["terminal_conventions"] =
        Dict{String,Any}("phase" => names[1:3], "neutral" => names[4:4], "earth" => String[]))
    return net
end
const _RP_NUMBERS = ["1", "2", "3", "4"]
const _RP_PHASES = ["a", "b", "c"]
# A neutral that stops at m, and two loads there.
_rp_uncarried(loads...) = _rp_case(; line=_RP_PHASES, loads=collect(loads))
_rp_uncarried_one() = _rp_uncarried(_rp_load("m", ["a", "n"]))
# The neutral goes on from m to q, where nothing earths it.
function _rp_unearthed()
    net = _rp_uncarried_one()
    net["bus"]["q"] = deepcopy(net["bus"]["m"])
    net["switch"] = Dict{String,Any}("k" => Dict{String,Any}("bus_from" => "m", "bus_to" => "q",
        "terminal_map_from" => ["a", "b", "c", "n"], "terminal_map_to" => ["a", "b", "c", "n"]))
    return net
end
function _rp_generator(p_min, p_max)
    net = _rp_uncarried()
    net["generator"] = Dict{String,Any}("g" => Dict{String,Any}("bus" => "m", "terminal_map" => ["a", "n"],
        "configuration" => "SINGLE_PHASE", "p_min" => [p_min], "p_max" => [p_max], "q_min" => [0.0],
        "q_max" => [0.0], "cost" => [1.0]))
    return net
end
# A load behind a transformer whose primary returns to the neutral of m.
function _rp_transformer(; line)
    net = _rp_case(; line, loads=[_rp_load("d", ["a", "n"])])
    net["bus"]["d"] = Dict{String,Any}("terminal_names" => ["a", "n"], "perfectly_grounded_terminals" => ["n"])
    net["transformer"] = Dict{String,Any}("single_phase" => Dict{String,Any}("t" => Dict{String,Any}(
        "bus_from" => "m", "bus_to" => "d", "terminal_map_from" => ["a", "n"], "terminal_map_to" => ["a", "n"],
        "v_nom_from" => 230.0, "v_nom_to" => 230.0, "s_rating" => 1e4, "r_series_from" => 0.1, "x_series_from" => 0.1)))
    return net
end
function _rp_switched()
    net = _rp_case(; grounded=["n"], loads=[_rp_load("m", ["a", "n"])])
    net["switch"] = Dict{String,Any}("k" => merge!(delete!(delete!(pop!(net, "line")["x"], "linecode"), "length"),
        Dict{String,Any}("open_switch" => true)))
    return net
end

_rp_found(net) = [f for f in analyze(net).findings if f.code == _RP_CODE]
_rp_devices(f) = [(d["type"], d["id"]) for d in f.detail["devices"]]

const _RP_LOAD = ("load", "l1")
const _RP_REFUSED = (
    ("numbered, no roles", _rp_fixture, "roles_not_declared", [("load", "l")], ["m", "s"]),
    ("neutral not carried", _rp_uncarried_one, "neutral_not_carried", [_RP_LOAD], ["m"]),
    ("neutral carried, not earthed", () -> _rp_unearthed(), "neutral_not_earthed", [_RP_LOAD], ["m", "q"]),
    ("two loads on one stranded neutral", () -> _rp_uncarried(_rp_load("m", ["a", "n"]), _rp_load("m", ["a", "n"], [2e3])),
        "neutral_not_carried", [_RP_LOAD, ("load", "l2")], ["m"]),
    ("star with one active phase", () -> _rp_uncarried(_rp_load("m", ["a", "b", "c", "n"], [1e3, 0.0, 0.0])),
        "neutral_not_carried", [_RP_LOAD], ["m"]),
    ("fixed generator", () -> _rp_generator(2e3, 2e3), "neutral_not_carried", [("generator", "g")], ["m"]),
    ("behind a winding", () -> _rp_transformer(line=_RP_PHASES), "winding", [_RP_LOAD], ["d"]),
    ("behind an open switch", _rp_switched, "conductor_not_connected", [_RP_LOAD], ["m"]))
const _RP_SOLVED = (
    ("numbered, earthed at the source", () -> _rp_case(_RP_NUMBERS; grounded=["4"])),
    ("numbered, roles declared", () -> _rp_case(_RP_NUMBERS; declared=true)),
    ("neutral carried to the source", () -> _rp_case()),
    ("between two phases", () -> _rp_case(_RP_NUMBERS; loads=[_rp_load("m", ["1", "2"])])),
    ("no power", () -> _rp_uncarried(_rp_load("m", ["a", "n"], [0.0]))),
    ("constant impedance", () -> _rp_uncarried(_rp_load("m", ["a", "n"]; model="constant_impedance", v_nom=[230.0]))),
    ("two phases on an unearthed neutral", () -> _rp_uncarried(_rp_load("m", ["a", "n"]), _rp_load("m", ["b", "n"]))),
    ("behind a winding with a return", () -> _rp_transformer(line=["a", "b", "c", "n"])))

@testset "Finding: no return path" begin
    @testset "refused: $name" for (name, build, cause, devices, buses) in _RP_REFUSED
        net = build()
        before = deepcopy(net)
        f = only(_rp_found(net))
        @test net == before
        @test f.severity == ERROR && f.section == :integrity
        @test f.detail["likely_cause"] == cause
        @test _rp_devices(f) == devices && f.detail["buses"] == buses
        @test all(((kind, id),) -> occursin("$kind '$id'", f.message), devices)
        @test integrity_check(net, Finding[])["n_without_return_path"] == length(devices)
        @test occursin("terminal_conventions", f.message) == (cause == "roles_not_declared")
        if _HAS_JUMP_IPOPT
            err = try solve_pf(net; optimizer=Ipopt.Optimizer); nothing catch e; e end
            @test err isa ArgumentError
            # A part without any supply is refused for that first.
            expected = cause == "winding" ? "carry no current" :
                cause == "conductor_not_connected" ? "but no supply" : "no way back"
            @test occursin(expected, err.msg)
            @test all(((kind, id),) -> occursin("$kind '$id'", err.msg), devices)
        end
    end

    @testset "solved: $name" for (name, build) in _RP_SOLVED
        net = build()
        @test isempty(_rp_found(net))
        _HAS_JUMP_IPOPT && @test solve_pf(net; optimizer=Ipopt.Optimizer)["termination_status"] in SOLVED_STATUSES
    end

    @testset "a generator with a range" begin
        # solve_opf can choose zero. solve_pf takes no range at all, which is another defect.
        net = _rp_generator(0.0, 2e3)
        net["load"] = Dict{String,Any}()
        @test isempty(_rp_found(net))
        _HAS_JUMP_IPOPT && @test solve_opf(net; optimizer=Ipopt.Optimizer)["termination_status"] in SOLVED_STATUSES
    end

    @testset "one finding per cause, with its parts" begin
        net = _rp_case(; line=_RP_PHASES, loads=[_rp_load("m", ["a", "n"]), _rp_load("q", ["b", "n"])])
        net["bus"]["q"] = deepcopy(net["bus"]["m"])
        net["line"]["y"] = merge(net["line"]["x"], Dict{String,Any}("bus_from" => "m", "bus_to" => "q"))
        f = only(_rp_found(net))
        @test [p["buses"] for p in f.detail["parts"]] == [["m"], ["q"]]
        @test [only(p["terminals"]) for p in f.detail["parts"]] ==
            [Dict("bus" => "m", "from" => "a", "to" => "n"), Dict("bus" => "q", "from" => "b", "to" => "n")]
    end

    @testset "beside the other codes" begin
        codes(net) = Set(f.code for f in analyze(net).findings)
        # These say what else holds and stay.
        @test "W.PROV.IMPLICIT_GROUNDING" in codes(_rp_uncarried_one())
        @test "E.PROV.FLOATING_NEUTRAL" in codes(_rp_unearthed())
        # A floating neutral with an operating point has only the other code.
        net = _rp_unearthed()
        net["load"]["l2"] = _rp_load("m", ["b", "n"])
        @test "E.PROV.FLOATING_NEUTRAL" in codes(net) && !(_RP_CODE in codes(net))
    end

    @testset "JSON and the check before a solve" begin
        f = only(_rp_found(_rp_fixture()))
        @test JSON3.read(JSON3.write(f.detail), Dict{String,Any}) == f.detail
        report = JSON3.read(sprint(io -> BMOPFTools.render_json(analyze(_rp_fixture()), io)), Dict{String,Any})
        @test _RP_CODE in [x["code"] for x in report["findings"]]
        @test explain_finding(_RP_CODE)["code"] == _RP_CODE
        if _HAS_JUMP_IPOPT
            err = try solve_pf(_rp_fixture(); optimizer=Ipopt.Optimizer, check=:error); nothing catch e; e end
            @test err isa CaseCheckError && _RP_CODE in [x.code for x in err.findings]
        end
    end

    @testset "damaged data" begin
        # No exception, whichever field of the device or the network around it is unreadable.
        for (kind, id, field) in (("load", "l", "p_nom"), ("load", "l", "terminal_map"), ("load", "l", "bus"),
                ("line", "x", "terminal_map_to"), ("line", "x", "linecode"), ("voltage_source", "v", "terminal_map"),
                ("bus", "s", "terminal_names")), value in (nothing, "x", Any[nothing])
            net = _rp_fixture()
            net[kind][id][field] = value
            @test integrity_check(net, Finding[])["n_without_return_path"] isa Int
        end
        net = _rp_fixture()
        net["terminal_conventions"] = Dict{String,Any}("neutral" => 4)
        @test only(_rp_found(net)).detail["likely_cause"] == "conductor_not_connected"
    end

    @testset "many stranded loads are one finding" begin
        # The work is counted in parts, not timed: every part lists its own bus once.
        n = 200
        net = _rp_case(; line=_RP_PHASES, loads=[_rp_load("m$k", ["a", "n"]) for k in 1:n])
        for k in 1:n
            net["bus"]["m$k"] = deepcopy(net["bus"]["m"])
            net["line"]["x$k"] = merge(net["line"]["x"], Dict{String,Any}("bus_from" => "m", "bus_to" => "m$k"))
        end
        f = only(_rp_found(net))
        @test length(f.detail["devices"]) == length(f.detail["buses"]) == sum(p -> length(p["buses"]), f.detail["parts"]) == n
        @test occursin("($n in total)", f.message)
    end
end
