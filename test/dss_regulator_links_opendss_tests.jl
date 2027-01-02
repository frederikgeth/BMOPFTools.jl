# The conductor that a regulator carries straight through, from `to_dss` to OpenDSS and back.
#
# `solve_pf` holds the two ends of that conductor at one voltage. Without it the deck gives
# the right voltage across the load and another one from each terminal to earth. The
# voltages of every node are compared, so an offset common to a bus fails.
# Runs inside the OpenDSS block of runtests.jl; the cases are those of
# dss_regulator_links_tests.jl.

const _RL_CASES = [
    ("between two phases", 1, () -> _rl_single(["a", "b"])),
    ("between two phases, listed in reverse", 1, () -> _rl_single(["b", "a"])),
    ("to a neutral that only the regulator earths", 1, () -> _rl_single(["a", "n"])),
    ("to a neutral earthed on both sides", 0, () -> _rl_single(["a", "n"]; grounded=["n"])),
    ("two in series between phases", 2, () -> _rl_series(["a", "b"])),
    ("two in series to neutral", 2, () -> _rl_series(["a", "n"])),
    ("two units on one neutral bushing", 1, () -> _rl_bank(["b", "n"])),
    ("a wye bank with one bond", 1, () -> _rl_bank(["b"])),
    ("open delta ABBC", 1, () -> _rl_open_delta("ABBC")),
    ("open delta BCAC", 1, () -> _rl_open_delta("BCAC")),
    ("open delta CABA", 1, () -> _rl_open_delta("CABA")),
    # The case of pf_open_delta_reg.dss, with the wire that the deck leaves out.
    ("open delta with loads to neutral", 1, () -> _net_open_delta_reg()),
    ("beside a jumper", 0, () -> _rl_single(["a", "b"]; lines=["y" => _rl_line("s", "m", "b", 1e-3)])),
    ("open delta beside a conductor of 5 ohm", 1, () -> merge(_net_open_delta_reg(),
        _RL("line" => _RL("y" => _rl_line("src", "reg", "2", 5.0))))),
]

const _RL_NODES = Dict("a" => "1", "b" => "2", "c" => "3", "n" => "4", "1" => "1", "2" => "2", "3" => "3",
    "4" => "4", "w0" => "4", "n2" => "5")
# The voltages of `solve_pf` at the nodes of the buses `buses`, by OpenDSS name, without
# the earth terminal `n_ref` that `from_dss` gives node 0.
function _rl_native_volts(net, buses)
    result = solve_pf(net; optimizer=Ipopt.Optimizer)
    @test result["termination_status"] in SOLVED_STATUSES
    return Dict("$b.$(_RL_NODES[t])" => complex(v["vr"], v["vi"]) for b in buses for (t, v) in result["bus"][b] if t != "n_ref")
end
# `volts` at the nodes of `like`. A perfectly grounded terminal has none in a deck.
_rl_at(volts, like) = Dict(k => get(volts, k, 0.0im) for k in keys(like))
_rl_ods_volts(path, like) = _rl_at(_ods_volts(path), like)
_rl_errors(net) = Set(f.code for f in _quiet(() -> analyze(net)).findings if f.severity == ERROR)

@testset "Regulator link: solve_pf and OpenDSS on the deck of to_dss" begin
    @testset "$label" for (label, count, build) in _RL_CASES
        net = build()
        buses = collect(keys(net["bus"]))
        native = _rl_native_volts(deepcopy(net), buses)
        text, _, _ = _rl_export(net)
        links = _rl_links(text)
        @test length(links) == count
        mktempdir() do dir
            path = joinpath(dir, "exported.dss")
            write(path, text)
            @test _dr_same_volts(native, _rl_ods_volts(path, native))

            # Read back: the link is a line and the unit has isolated windings.
            back = _quiet(() -> from_dss(path))
            @test issubset(keys(links), keys(back["line"]))
            @test _dr_same_volts(native, _rl_at(_rl_native_volts(deepcopy(back), buses), native))
            @test issubset(_rl_errors(back), _rl_errors(net))
            again, _ = _quiet(() -> to_dss(back; allow_unverified_ratings=true))
            @test _rl_links(again) == links
            write(path, again)
            @test _dr_same_volts(native, _rl_ods_volts(path, native))
        end
    end
end

@testset "Regulator link: without it the comparison fails" begin
    @testset "$label" for (label, count, build) in filter(case -> case[2] > 0, _RL_CASES)
        net = build()
        native = _rl_native_volts(deepcopy(net), collect(keys(net["bus"])))
        text, _, _ = _rl_export(net)
        mktempdir() do dir
            path = joinpath(dir, "isolated.dss")
            write(path, replace(text, r"^New Line\.link_.*$"m => ""))
            # OpenDSS may find no solution either, as for the bank with loads to neutral.
            volts = try
                _rl_ods_volts(path, native)
            catch err
                err isa ErrorException && occursin("did not converge", err.msg) || rethrow()
                nothing
            end
            @test volts === nothing || !_dr_same_volts(native, volts)
            # With isolated windings the voltage across the load is right all the same.
            if length(net["load"]) == 1
                load = only(values(net["load"]))
                p, q = ("$(load["bus"]).$(_RL_NODES[t])" for t in load["terminal_map"])
                @test native[p] - native[q] ≈ volts[p] - volts[q] rtol=ORACLE_PF_RTOL
            end
        end
    end
end

@testset "pf_open_delta_reg.dss does not converge for want of the shared phase" begin
    deck = read(joinpath(_PF_CMP_DIR, "pf_open_delta_reg.dss"), String)
    mktempdir() do dir
        path = joinpath(dir, "deck.dss")
        write(path, deck)
        @test_throws ErrorException _ods_volts(path)
        write(path, replace(deck, "Set VoltageBases" =>
            "New Line.shared bus1=src.2 bus2=reg.2 phases=1 r1=1e-4 x1=0 r0=1e-4 x0=0 c1=0 c0=0 length=1\nSet VoltageBases"; count=1))
        net = _net_open_delta_reg()
        native = _rl_native_volts(net, ["src", "reg"])
        @test _dr_same_volts(native, _rl_ods_volts(path, native))
    end
end
