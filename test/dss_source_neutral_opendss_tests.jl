# `solve_pf` against OpenDSS on the deck of `to_dss`, for source neutrals that the case does
# not list as grounded. The cases are in dss_source_neutral_tests.jl, and the `_rl_*`
# helpers in dss_regulator_links_opendss_tests.jl.

const _SN_CASES = [
    "wye load at the source bus" => () -> _sn_case(_SN_NAMES, ["s" => _rl_bus(_SN_NAMES)],
        ["v" => _sn_source("s", ["a", "b", "c"])], _RL("load" => _RL("l" => _sn_load("s", _SN_NAMES)))),
    "four-wire line" => () -> _sn_four_wire(),
    "four-wire line, listed" => () -> _sn_four_wire(listed=["n"]),
    "four-wire line, load end earthed" => () -> _sn_four_wire(load_end=["n"]),
    "neutral set by the source" => () -> _sn_neutral_in_source(),
    "numbered neutral" => () -> _sn_four_wire(["1", "2", "3", "4"]),
    "neutral with another name" => () -> _sn_four_wire(["a", "b", "c", "w0"]),
    "two sources" => () -> _sn_two_sources(),
    "two sources on one bus" => () -> _sn_two_on_one_bus(),
    "earthing shunt of 5 ohm" => () -> _sn_four_wire(records=_sn_shunt(5.0)),
    "regulator to neutral" => () -> _sn_regulator(),
    "regulator to neutral, load end earthed" => () -> _sn_regulator(["n"]),
    "no neutral" => () -> _sn_no_neutral(),
]

@testset "Source neutral: solve_pf and OpenDSS on the deck of to_dss" begin
    @testset "$label" for (label, build) in _SN_CASES
        net = build()
        buses = collect(keys(net["bus"]))
        native = _rl_native_volts(deepcopy(net), buses)
        text, _, _ = _rl_export(net)
        mktempdir() do dir
            path = joinpath(dir, "exported.dss")
            write(path, text)
            @test _dr_same_volts(native, _rl_ods_volts(path, native))
            # Read back: the neutral is the grounded terminal `n_ref` of the source bus.
            back = _quiet(() -> from_dss(path))
            @test back["bus"]["s"]["perfectly_grounded_terminals"] == ["n_ref"]
            @test !("n" in back["bus"]["s"]["terminal_names"])
            @test _dr_same_volts(native, _rl_at(_rl_native_volts(deepcopy(back), buses), native))
            @test issubset(_rl_errors(back), _rl_errors(net))
        end
    end
end

@testset "Source neutral: every neutral of the bus is grounded" begin
    # Not read back: from_dss has no role for a second neutral, listed or not.
    net = _sn_four_wire([_SN_NAMES; "n2"])
    native = _rl_native_volts(deepcopy(net), ["s", "m"])
    text, _, _ = _rl_export(net)
    mktempdir() do dir
        path = joinpath(dir, "exported.dss")
        write(path, text)
        @test _dr_same_volts(native, _rl_ods_volts(path, native))
    end
end

@testset "Source neutral: left floating, the comparison fails" begin
    # The load end is earthed, so that OpenDSS converges.
    net = _sn_four_wire(load_end=["n"])
    native = _rl_native_volts(deepcopy(net), ["s", "m"])
    text, _, _ = _rl_export(net)
    @test occursin("bus1=s.1.2.3.0 ", text)
    mktempdir() do dir
        path = joinpath(dir, "floating.dss")
        write(path, replace(text, "bus1=s.1.2.3.0 " => "bus1=s.1.2.3.4 "))
        @test !_dr_same_volts(native, _rl_ods_volts(path, native))
    end
end
